<#
================================================================================
  MIRI  -  PHASE 2 HARDENING PATCH  (MIRI-CTX-04b)
  Post-first-extraction fixes to MiriContentExtractor.kt
================================================================================

  APPLIED AFTER the first successful live extraction on OPPO CPH2037:
    EXTRACTED surface=WATCH_EXPANDED via=band+48px ms=340

  FIX 1  Duplicate-title skip is silent.
         The recentHashes guard returns before any Log call, so repeated
         probes on the same video print PROBE END and nothing else - which
         reads like a failure when it is correct behaviour. Adds a log line.

  FIX 2  Off-screen nodes can win the title band.
         The OPPO tree contains nodes with negative heights (h=-626, h=-770)
         for recycled/off-screen list items. The band filter tested only
         `top`, so such a node could be selected. Adds a height guard.

  FIX 3  Two coordinate systems were being compared.
         displayMetrics.heightPixels reports 2158 (system bars excluded)
         while AccessibilityNodeInfo bounds run to 2400 (full screen). The
         surface thresholds compare player height - a bounds value - against
         screenH. Root bounds become primary; metrics become the fallback.

  SAFETY
    * Timestamped backup before any write.
    * Every patch is idempotent - re-running is a no-op.
    * A failed anchor aborts that edit and leaves the file untouched.

  USAGE
    cd C:\Users\Charmagne\ecm
    powershell -ExecutionPolicy Bypass -File .\Apply-MiriPhase2b.ps1

    Preview only, writes nothing:
    powershell -ExecutionPolicy Bypass -File .\Apply-MiriPhase2b.ps1 -WhatIfOnly

================================================================================
#>

[CmdletBinding()]
param(
    [string] $ProjectRoot = (Get-Location).Path,
    [switch] $WhatIfOnly
)

$ErrorActionPreference = 'Stop'
$script:Failures = @()
$script:Changed  = @()
$script:Skipped  = @()

# ------------------------------------------------------------------ helpers --

function Write-Head($text) {
    Write-Host ""
    Write-Host ("=" * 74) -ForegroundColor DarkCyan
    Write-Host "  $text" -ForegroundColor Cyan
    Write-Host ("=" * 74) -ForegroundColor DarkCyan
}

function Write-Ok($text)   { Write-Host "  [ OK ]  $text" -ForegroundColor Green }
function Write-Skip($text) { Write-Host "  [SKIP]  $text" -ForegroundColor DarkGray }
function Write-Fail($text) { Write-Host "  [FAIL]  $text" -ForegroundColor Red }

# Normalise CRLF -> LF so anchors match however the file was last saved,
# then write back in the original style to keep the git diff clean.
function Read-Normalized($path) {
    $raw = [System.IO.File]::ReadAllText($path)
    return @{
        Text    = $raw -replace "`r`n", "`n"
        WasCrlf = $raw.Contains("`r`n")
    }
}

function Write-Denormalized($path, $text, $wasCrlf) {
    if ($WhatIfOnly) { return }
    $out = if ($wasCrlf) { $text -replace "`n", "`r`n" } else { $text }
    [System.IO.File]::WriteAllText($path, $out, (New-Object System.Text.UTF8Encoding $false))
}

function Invoke-Patch {
    param(
        [string] $Path,
        [string] $Label,
        [string] $Marker,   # already present => patch applied
        [string] $Anchor,   # exact text to find, must be unique
        [string] $Replace
    )

    if (-not (Test-Path $Path)) {
        Write-Fail "$Label - file not found: $Path"
        $script:Failures += $Label
        return
    }

    $f = Read-Normalized $Path

    if ($f.Text.Contains($Marker)) {
        Write-Skip "$Label - already applied"
        $script:Skipped += $Label
        return
    }

    $anchorLf = $Anchor -replace "`r`n", "`n"
    $count = ([regex]::Matches($f.Text, [regex]::Escape($anchorLf))).Count

    if ($count -eq 0) {
        Write-Fail "$Label - anchor not found. File left untouched."
        Write-Host "          Expected to find:" -ForegroundColor DarkGray
        ($anchorLf -split "`n") | Select-Object -First 3 | ForEach-Object {
            Write-Host "            $_" -ForegroundColor DarkGray
        }
        $script:Failures += $Label
        return
    }
    if ($count -gt 1) {
        Write-Fail "$Label - anchor matched $count times (must be unique). File left untouched."
        $script:Failures += $Label
        return
    }

    $new = $f.Text.Replace($anchorLf, ($Replace -replace "`r`n", "`n"))
    Write-Denormalized $Path $new $f.WasCrlf
    Write-Ok "$Label"
    $script:Changed += $Label
}

# ------------------------------------------------------------------- paths --

Set-Location $ProjectRoot

$KotlinDir   = Join-Path $ProjectRoot 'android\app\src\main\kotlin\ph\edu\uc\miri'
$ExtractPath = Join-Path $KotlinDir 'MiriContentExtractor.kt'

Write-Head "MIRI Phase 2b  (MIRI-CTX-04b)  -  extractor hardening"
Write-Host "  Project root : $ProjectRoot"
Write-Host "  Target       : MiriContentExtractor.kt"
Write-Host "  Mode         : $(if ($WhatIfOnly) { 'DRY RUN - nothing will be written' } else { 'APPLY' })"

if (-not (Test-Path $ExtractPath)) {
    Write-Fail "Not found: $ExtractPath"
    Write-Host "  Are you running this from the ecm project root?" -ForegroundColor Red
    exit 1
}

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
#  FIX 1  -  log the duplicate-title skip
# ============================================================================

Write-Head "FIX 1  -  Duplicate-title skip is silent"

Invoke-Patch `
    -Path   $ExtractPath `
    -Label  "log dup-hash skip" `
    -Marker 'skip(dup hash=' `
    -Anchor @'
            val hash = cleaned.hashCode()
            synchronized(recentHashes) {
                if (recentHashes.contains(hash)) return
                recentHashes.addLast(hash)
'@ `
    -Replace @'
            val hash = cleaned.hashCode()
            synchronized(recentHashes) {
                if (recentHashes.contains(hash)) {
                    // MIRI-CTX-04b: this return is correct - same video, already
                    // reported - but without a line here the caller sees PROBE END
                    // followed by nothing and reads a working dedup as a failure.
                    Log.v(TAG, "skip(dup hash=$hash) surface=$currentSurface")
                    return
                }
                recentHashes.addLast(hash)
'@

# ============================================================================
#  FIX 2  -  reject off-screen nodes in the title band
# ============================================================================

Write-Head "FIX 2  -  Off-screen nodes can win the title band"

Invoke-Patch `
    -Path   $ExtractPath `
    -Label  "height guard in pickWatchTitle" `
    -Marker 'MIRI-CTX-04b: the OPPO tree carries recycled' `
    -Anchor @'
            val t = r.text ?: continue
            if (r.top < playerBottom || r.top > playerBottom + TITLE_BAND_PX) continue
'@ `
    -Replace @'
            val t = r.text ?: continue
            // MIRI-CTX-04b: the OPPO tree carries recycled list items with
            // negative heights (h=-626, h=-770 observed). Their `top` can still
            // land inside the band, so height must be checked independently.
            if (r.height <= 0) continue
            if (r.top < playerBottom || r.top > playerBottom + TITLE_BAND_PX) continue
'@

# ============================================================================
#  FIX 3  -  one coordinate system for screen height
# ============================================================================

Write-Head "FIX 3  -  Two coordinate systems were being compared"

Invoke-Patch `
    -Path   $ExtractPath `
    -Label  "screenHeightOf uses root bounds first" `
    -Marker 'MIRI-CTX-04b: root bounds are primary' `
    -Anchor @'
    private fun screenHeightOf(service: AccessibilityService, root: AccessibilityNodeInfo): Int {
        val fromMetrics = try {
            service.resources.displayMetrics.heightPixels
        } catch (e: Exception) { 0 }
        if (fromMetrics > 0) return fromMetrics

        val r = Rect()
        return try {
            root.getBoundsInScreen(r)
            if (r.height() > 0) r.height() else 2400
        } catch (e: Exception) { 2400 }
    }
'@ `
    -Replace @'
    /**
     * MIRI-CTX-04b: root bounds are primary, displayMetrics is the fallback.
     *
     * The two disagree. On the OPPO CPH2037, displayMetrics.heightPixels
     * reports 2158 because it excludes the system bars, while
     * AccessibilityNodeInfo bounds run to 2400 for the full screen.
     * classifySurface compares playerH - a bounds value - against screenH, so
     * both sides of that comparison must come from the same coordinate space
     * or the SHORTS and WATCH_EXPANDED thresholds drift by ~10%.
     *
     * The observed values (player 608, Short ~2400) sit far from either
     * threshold, so this was not producing wrong answers - but a device with
     * a taller status bar or a different aspect ratio would narrow that gap.
     */
    private fun screenHeightOf(service: AccessibilityService, root: AccessibilityNodeInfo): Int {
        val r = Rect()
        val fromBounds = try {
            root.getBoundsInScreen(r)
            r.height()
        } catch (e: Exception) { 0 }
        if (fromBounds > 0) return fromBounds

        val fromMetrics = try {
            service.resources.displayMetrics.heightPixels
        } catch (e: Exception) { 0 }
        return if (fromMetrics > 0) fromMetrics else 2400
    }
'@

# ============================================================================
#  SUMMARY
# ============================================================================

Write-Head "SUMMARY"

Write-Host "  Applied : $($script:Changed.Count)" -ForegroundColor Green
$script:Changed | ForEach-Object { Write-Host "            $_" -ForegroundColor Green }

if ($script:Skipped.Count -gt 0) {
    Write-Host "  Skipped : $($script:Skipped.Count)  (already applied)" -ForegroundColor DarkGray
    $script:Skipped | ForEach-Object { Write-Host "            $_" -ForegroundColor DarkGray }
}

if ($script:Failures.Count -gt 0) {
    Write-Host ""
    Write-Host "  NEEDS ATTENTION : $($script:Failures.Count)" -ForegroundColor Red
    $script:Failures | ForEach-Object { Write-Host "            $_" -ForegroundColor Red }
    Write-Host ""
    Write-Host "  Nothing was half-written - each failure left its edit unapplied." -ForegroundColor Yellow
    Write-Host "  Most likely cause: the file was hand-edited after Phase 2, so the" -ForegroundColor Yellow
    Write-Host "  anchor text no longer matches. Apply that one by hand." -ForegroundColor Yellow
}

Write-Host ""
Write-Host ("-" * 74) -ForegroundColor DarkCyan
Write-Host "  NEXT  -  first cloud round trip" -ForegroundColor Cyan
Write-Host ("-" * 74) -ForegroundColor DarkCyan
Write-Host @"

  1. Rebuild:
         flutter run

  2. Both toggles must be on. probeEnabled alone is not enough -
     getTitleForEvaluation() returns "" unless contentAwarenessEnabled is true:

         await SystemBridge.instance.setContentAwarenessEnabled(true);
         ContentEvaluator.instance.cloudEnabled = true;

  3. Call evaluate() with a real blockGoal, then watch:

         adb logcat MiriContent:V *:S

     plus the Flutter console for the ContentEvaluator lines.

  WHAT TO REPORT BACK
     * Gemini round-trip latency vs the 2,000 ms timeout.
     * Whether UnsupportedUserLocation fires from the Philippines. If it does,
       every verdict silently falls back to the local lexicon - it fails safe,
       but permanently, and you want to know that now rather than in October.
     * One EXTRACTED line and one verdict line, so Phase 3 timeout behaviour
       can be written against measured numbers instead of assumed ones.

"@ -ForegroundColor Gray

if ($WhatIfOnly) {
    Write-Host "  DRY RUN COMPLETE - no files were modified." -ForegroundColor Yellow
}
