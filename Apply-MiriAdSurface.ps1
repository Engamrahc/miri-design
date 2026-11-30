<#
================================================================================
  MIRI  -  AD SURFACE DETECTION  (MIRI-CTX-04e)
================================================================================

  WHAT WENT WRONG
    EXTRACTED via=band+38px text="Head & Shoulders Philippines"

    A pre-roll ad was playing. YouTube renders an ad companion card directly
    below the player, so the title band landed inside it and captured the
    advertiser instead of the video. From the 13:48 probe:

      watch_player                  top=110  h=608   -> bottom = 718
      main_companion_container      top=718  h=195   -> 718..913, the band
      "Head & Shoulders Philippines" top=756          -> captured
      "Jude York - Slipping Through..." top=961       -> the real title, missed

    Sending an advertiser's name to Gemini as "what the student is watching"
    is worse than sending nothing at all.

  THE FIX
    YtSurface.AD already exists in the enum and has never been wired up.
    AD.isEvaluable is already false, so returning it stops extraction cleanly
    and MIRI stays silent through pre-rolls - which is the correct behaviour.

    Detection uses three ad-only view IDs observed in the probe:
      ad_progress_text            ("Sponsored - 1 of 2 - 0:11")
      ad_details_container_layout
      player_learn_more_button    ("Visit advertiser")

    Any one of them with a non-zero height means an ad is on screen. The
    check runs before the geometry tests, since an ad plays inside a normal
    16:9 player and would otherwise classify as WATCH_EXPANDED.

  USAGE
    cd C:\Users\Charmagne\ecm
    powershell -ExecutionPolicy Bypass -File .\Apply-MiriAdSurface.ps1
    powershell -ExecutionPolicy Bypass -File .\Apply-MiriAdSurface.ps1 -WhatIfOnly

================================================================================
#>

[CmdletBinding()]
param(
    [string] $ProjectRoot = (Get-Location).Path,
    [switch] $WhatIfOnly
)

$ErrorActionPreference = 'Stop'

function Write-Head($text) {
    Write-Host ""
    Write-Host ("=" * 74) -ForegroundColor DarkCyan
    Write-Host "  $text" -ForegroundColor Cyan
    Write-Host ("=" * 74) -ForegroundColor DarkCyan
}
function Write-Ok($text)   { Write-Host "  [ OK ]  $text" -ForegroundColor Green }
function Write-Skip($text) { Write-Host "  [SKIP]  $text" -ForegroundColor DarkGray }
function Write-Fail($text) { Write-Host "  [FAIL]  $text" -ForegroundColor Red }

$KotlinDir   = Join-Path $ProjectRoot 'android\app\src\main\kotlin\ph\edu\uc\miri'
$ExtractPath = Join-Path $KotlinDir 'MiriContentExtractor.kt'

Write-Head "MIRI  -  AD surface detection  (MIRI-CTX-04e)"
Write-Host "  Target : $ExtractPath"
Write-Host "  Mode   : $(if ($WhatIfOnly) { 'DRY RUN - nothing will be written' } else { 'APPLY' })"

if (-not (Test-Path $ExtractPath)) {
    Write-Fail "MiriContentExtractor.kt not found. Run this from the ecm project root."
    exit 1
}

# ------------------------------------------------------------------- read --

$raw     = [System.IO.File]::ReadAllText($ExtractPath)
$wasCrlf = $raw.Contains("`r`n")
$text    = $raw -replace "`r`n", "`n"

# ------------------------------------------------------------------ backup --

Write-Head "STEP 0  -  Backup"

if (-not $WhatIfOnly) {
    $stamp     = Get-Date -Format 'yyyyMMdd_HHmmss'
    $backupDir = Join-Path $ProjectRoot ".miri_backup_$stamp"
    $rel       = $ExtractPath.Substring($ProjectRoot.Length).TrimStart('\')
    $dest      = Join-Path $backupDir $rel
    New-Item -ItemType Directory -Force -Path (Split-Path -Parent $dest) | Out-Null
    Copy-Item $ExtractPath $dest -Force
    Write-Ok "backed up $rel"
    Write-Host "  Restore with: Copy-Item '$backupDir\*' -Destination . -Recurse -Force" -ForegroundColor DarkGray
} else {
    Write-Skip "dry run - no backup taken"
}

# ============================================================================
#  PATCH  -  ad detection at the top of classifySurface
# ============================================================================

Write-Head "PATCH  -  classifySurface ad guard"

$anchor = @'
    private fun classifySurface(records: List<NodeRec>, screenH: Int): YtSurface {
        var playerH = 0
'@

$replace = @'
    private fun classifySurface(records: List<NodeRec>, screenH: Int): YtSurface {
        // MIRI-CTX-04e: an ad plays inside a normal 16:9 player, so without
        // this guard it classifies as WATCH_EXPANDED and the title band lands
        // in the ad's companion card - capturing the advertiser's name instead
        // of the video. Observed live: player bottom 718, companion card
        // 718..913, "Head & Shoulders Philippines" at 756, while the real
        // title sat at 961 and was never reached.
        //
        // AD.isEvaluable is false, so this stops extraction cleanly and MIRI
        // stays quiet through pre-rolls. Silence is the right answer here:
        // an advertiser's name is not what the student chose to watch.
        val adNode = records.firstOrNull {
            val v = it.viewId ?: return@firstOrNull false
            it.height > 0 && (
                v.endsWith(":id/ad_progress_text") ||
                v.endsWith(":id/ad_details_container_layout") ||
                v.endsWith(":id/player_learn_more_button")
            )
        }
        if (adNode != null) {
            Log.i(TAG, "surface=AD via=${adNode.viewId?.substringAfterLast('/')}")
            return YtSurface.AD
        }

        var playerH = 0
'@

if ($text.Contains('MIRI-CTX-04e')) {
    Write-Skip "already applied"
}
else {
    $anchorLf = $anchor -replace "`r`n", "`n"
    $count = ([regex]::Matches($text, [regex]::Escape($anchorLf))).Count

    if ($count -eq 0) {
        Write-Fail "anchor not found. File left untouched."
        Write-Host "          Expected to find:" -ForegroundColor DarkGray
        ($anchorLf -split "`n") | ForEach-Object {
            Write-Host "            $_" -ForegroundColor DarkGray
        }
        Write-Host ""
        Write-Host "  Paste the guard by hand at the top of classifySurface, before" -ForegroundColor Yellow
        Write-Host "  the playerH/floatyH scan." -ForegroundColor Yellow
        exit 1
    }
    elseif ($count -gt 1) {
        Write-Fail "anchor matched $count times (must be unique). File left untouched."
        exit 1
    }
    else {
        $text = $text.Replace($anchorLf, ($replace -replace "`r`n", "`n"))
        if (-not $WhatIfOnly) {
            $out = if ($wasCrlf) { $text -replace "`n", "`r`n" } else { $text }
            [System.IO.File]::WriteAllText($ExtractPath, $out, (New-Object System.Text.UTF8Encoding $false))
        }
        Write-Ok "ad guard inserted at the top of classifySurface"
    }
}

# ============================================================================
#  NEXT
# ============================================================================

Write-Head "NEXT"

Write-Host @"

  1. flutter run

  2. adb logcat -c
     adb logcat MiriContent:I flutter:I *:S

  3. Open a YouTube video that starts with a pre-roll ad and watch the
     transition from ad to content.

  EXPECTED SEQUENCE

     During the ad:
       surface=AD via=ad_progress_text
       no title  pkg=com.google.android.youtube  surface=AD

     After the ad ends:
       EXTRACTED surface=WATCH_EXPANDED via=band+NNpx  text="<real title>"

     No "Head & Shoulders" style advertiser capture at any point.

  IF AD IS NEVER DETECTED

     The three view IDs came from one OPPO capture on one ad format. Other
     ad types (bumper, overlay, skippable vs not) may expose different IDs.
     Turn the probe on, play an ad, and look for anything containing "ad_" -
     then add it to the list. The guard fails open, so a missed ad type just
     reverts to the old wrong behaviour rather than breaking anything.

  STILL OUTSTANDING - not fixed by this patch

     * App Check still rejecting. Confirm Firebase console > App Check >
       APIs > Firebase AI Logic is set to Unenforced.

     * trailLine renders empty: "verdict -> : (academic, %, ms)". Send me
       that getter and I will fix it - right now the log cannot tell you
       whether a verdict came from Gemini or the local lexicon.

     * ContentFallback substring bug: blockGoal "Philippine History review"
       matched "Head & Shoulders Philippines" as academic, because
       "philippine" is a substring of "philippines". Word-boundary matching
       fixes that class of collision.

     * resolved packageNames=ALL - something calls setServiceInfo() and
       wipes the XML allowlist. This one contradicts a claim in Ch.3.

"@ -ForegroundColor Gray

if ($WhatIfOnly) {
    Write-Host "  DRY RUN COMPLETE - no files were modified." -ForegroundColor Yellow
}
