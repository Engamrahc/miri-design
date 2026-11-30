<#
===============================================================================
 MIRI  -  TEST HARNESS
 Guided capture + automated pass/fail for patches 17 and 18.

   .\MIRI-Test.ps1              # preflight, then guided 6-stage capture
   .\MIRI-Test.ps1 -PreflightOnly
   .\MIRI-Test.ps1 -Analyze .\miri_test_20260825_143000.log

 WHY A HARNESS AND NOT "just run it and look"
 Your last three captures each failed to test something, for a different
 reason: MIRI was in the foreground (every nudge suppressed), or the 300 s
 window was empty (total=0s, no class produced), or the active block was
 Leisure (MIRI silent by design). None of those are bugs and all three look
 like bugs in a log. This script checks each precondition BEFORE you spend
 fifteen minutes, then walks the stages in an order that actually exercises
 the code paths.
===============================================================================
#>

[CmdletBinding()]
param(
    [switch] $PreflightOnly,
    [string] $Analyze,
    [string] $Package = 'ph.edu.uc.miri'
)

$ErrorActionPreference = 'Continue'

function Write-Head($t) {
    Write-Host ""
    Write-Host ("=" * 74) -ForegroundColor DarkCyan
    Write-Host "  $t" -ForegroundColor Cyan
    Write-Host ("=" * 74) -ForegroundColor DarkCyan
}
function Write-Ok  ($t) { Write-Host "  [PASS] $t" -ForegroundColor Green }
function Write-Bad ($t) { Write-Host "  [FAIL] $t" -ForegroundColor Red }
function Write-Warn($t) { Write-Host "  [WARN] $t" -ForegroundColor Yellow }
function Write-Note($t) { Write-Host "         $t" -ForegroundColor DarkGray }
function Sh($c) { (& cmd /c "adb shell $c 2>&1") -join "`n" }

# ---------------------------------------------------------------------------
# ANALYSIS  (also runs at the end of a capture)
# ---------------------------------------------------------------------------

function Invoke-Analysis([string]$LogPath) {

    Write-Head "RESULTS  -  $(Split-Path $LogPath -Leaf)"

    if (-not (Test-Path $LogPath)) { Write-Bad "log not found"; return }
    $log = Get-Content $LogPath -Raw
    if ([string]::IsNullOrWhiteSpace($log)) { Write-Bad "log is empty"; return }

    $script:rows = @()
    function Check($id, $what, $pattern, $mustExist, $hint) {
        $hit = [regex]::IsMatch($log, $pattern)
        $pass = if ($mustExist) { $hit } else { -not $hit }
        $script:rows += [pscustomobject]@{
            ID = $id; Check = $what
            Result = $(if ($pass) { 'PASS' } else { 'FAIL' })
        }
        if ($pass) { Write-Ok "$id  $what" }
        else { Write-Bad "$id  $what"; if ($hint) { Write-Note $hint } }
    }

    Write-Host "  -- preconditions -------------------------------------------" -ForegroundColor DarkGray

    # The classifier needs foreground time. total=0s means nothing was classified
    # and every downstream check below is meaningless.
    $warm = [regex]::Matches($log, 'window\(300s\) total=(\d+)s') |
            ForEach-Object { [int]$_.Groups[1].Value } |
            Measure-Object -Maximum
    if ($warm.Maximum -ge 120) {
        Write-Ok "P0  classifier warm (peak window $($warm.Maximum)s)"
    } else {
        Write-Bad "P0  classifier NEVER WARMED (peak window $($warm.Maximum)s)"
        Write-Note "Everything below is untested, not passing. Redo stage 2 and"
        Write-Note "give it a full 5 minutes of real app use before stage 3."
    }

    Check 'P1' 'accessibility service connected' 'SERVICE CONNECTED' $true `
        'MiriA11y never connected - re-grant the accessibility permission.'

    Check 'P2' 'a cognitive block was active' 'block: .*\(deepWork\)' $true `
        'No deepWork block covered the test window. MIRI is silent by design outside one.'

    Write-Host "  -- patch 17 -------------------------------------------------" -ForegroundColor DarkGray

    Check '17a' 'watch-page title extracted' 'extracted surface=WATCH_EXPANDED' $true `
        'Never classified a watch page. Open a video and EXPAND it (not minimised).'

    Check '17b' 'FEED back-off armed'        'skip=feed-backoff' $true `
        'Scroll the YouTube home feed for ~20s during stage 4.'

    Check '17c' 'no FEED traversal storm'    '(?s)(no title.*surface=FEED.*){6,}' $false `
        'Six or more consecutive FEED walks - the back-off is not holding.'

    Check '17d' 'cooldown buckets separated' 'cooling down \[(change|sustained|audit)\]' $true `
        'Still on the single shared clock - patch 17 section 4 did not apply.'

    Write-Host "  -- patch 18 -------------------------------------------------" -ForegroundColor DarkGray

    Check '18a' 'no green/positive bubble'   '\[Nudge\] shown \[\w+\] \((deepWork|shallowWork)\)' $false `
        'A positive state raised the bubble - 18b did not apply.'

    Check '18b' 'positive states stay quiet' 'positive state, staying quiet' $true `
        'Never reached a positive state. Needs an on-plan stretch (stage 3).'

    Check '18c' "'focused' maps to shallowWork" 'tick: shallowWork' $true `
        "If you see 'tick: deepWork' right after 'dispatch focused', 18c/18d did not apply."

    Check '18d' 'trailLine renders fields'   'verdict -> (on-plan|off-plan)' $true `
        'Still logging the broken literal - 18e did not apply.'

    Write-Host "  -- the cloud path -------------------------------------------" -ForegroundColor DarkGray

    $gem = [regex]::Matches($log, 'verdict -> .*, (\d+)ms, gemini\)')
    if ($gem.Count -gt 0) {
        $ms = $gem | ForEach-Object { [int]$_.Groups[1].Value }
        $max = ($ms | Measure-Object -Maximum).Maximum
        $avg = [math]::Round(($ms | Measure-Object -Average).Average)
        Write-Ok "C1  Gemini answered $($gem.Count)x  (avg ${avg}ms, worst ${max}ms)"
        if ($max -gt 4500) {
            Write-Warn "worst call ${max}ms - only $(6000-$max)ms of headroom under kTimeout"
            Write-Note 'Time this on the actual defense network before you rely on it.'
        }
    } else {
        Write-Bad "C1  Gemini never answered"
        if ($log -match 'gemini timeout') { Write-Note 'Timed out. Raise kTimeout or check the network.' }
        elseif ($log -match 'localLexicon') { Write-Note 'Fell to the lexicon. Is Cloud AI Context toggled ON?' }
        else { Write-Note 'No verdict at all - no evaluable content was captured.' }
    }

    Check 'C2' 'no Firebase DEVELOPER_ERROR' 'DEVELOPER_ERROR' $false `
        'SHA-1/SHA-256 still not registered for ph.edu.uc.miri. See Patch 17 section 1.'

    Write-Host "  -- drift path -----------------------------------------------" -ForegroundColor DarkGray

    Check 'D1' 'drift bubble fired'          '\[Nudge\] shown \[change\] \(distracted' $true `
        'No drift nudge. Stage 5 needs 3+ min in a social app inside a deepWork block.'

    Check 'D2' 'not permanently suppressed'  '(?s)(suppressed - cooling down.*){20,}' $false `
        'Twenty-plus consecutive suppressions - the sawtooth is back.'

    Write-Host ""
    $fails = @($script:rows | Where-Object { $_.Result -eq 'FAIL' }).Count
    if ($fails -eq 0) { Write-Host "  ALL CHECKS PASSED" -ForegroundColor Green }
    else { Write-Host "  $fails check(s) failed - see hints above" -ForegroundColor Yellow }
    Write-Host ""
    Write-Note "Raw log: $LogPath"
}

if ($Analyze) { Invoke-Analysis $Analyze; return }

# ---------------------------------------------------------------------------
# PREFLIGHT
# ---------------------------------------------------------------------------

Write-Head "PREFLIGHT"

$devices = & cmd /c "adb devices 2>&1"
$online  = @($devices | Where-Object { $_ -match '^\S+\s+device\s*$' })
if ($online.Count -eq 0) {
    Write-Bad "no device attached"
    Write-Note "Plug in the OPPO, unlock it, accept the USB debugging prompt."
    return
}
Write-Ok "device attached"

if ((Sh "pm list packages $Package") -notmatch [regex]::Escape($Package)) {
    Write-Bad "$Package is not installed - run flutter run --debug first"
    return
}
Write-Ok "$Package installed"

$a11y = Sh "settings get secure enabled_accessibility_services"
if ($a11y -match 'MiriAccessibilityService') { Write-Ok "accessibility granted" }
else { Write-Bad "accessibility NOT granted"; Write-Note "Settings > Accessibility > MIRI. Nothing works without this." }

$overlay = Sh "appops get $Package SYSTEM_ALERT_WINDOW"
if ($overlay -match 'allow') { Write-Ok "overlay granted" }
else { Write-Bad "overlay NOT granted"; Write-Note "No bubble can be drawn. Settings > Apps > MIRI > Display over other apps." }

$usage = Sh "appops get $Package GET_USAGE_STATS"
if ($usage -match 'allow') { Write-Ok "usage access granted" }
else { Write-Bad "usage access NOT granted"; Write-Note "The classifier has no features without this - you will see total=0s forever." }

$prefs = Sh "run-as $Package sh -c 'cat shared_prefs/miri_prefs.xml'"
if ($prefs -match 'content_awareness_enabled.*true') { Write-Ok "content awareness opted in" }
else { Write-Warn "content awareness looks OFF - toggle it in MIRI settings" }

Write-Host ""
Write-Host "  MANUAL - I cannot check these over adb:" -ForegroundColor Yellow
Write-Host @"
    [ ] A DEEP WORK block covers RIGHT NOW in the active schedule.
        Your template (2026-06-01) has Leisure in the evening, so after
        ~6 PM MIRI is silent BY DESIGN and the whole run tells you nothing.
        Edit the block to cover the next 30 minutes before continuing.

    [ ] The block's TITLE is the goal Gemini is judging against. Set it to
        something you can test both ways - e.g. "Calculus review", so a
        calculus video is on-plan and a gaming video is off-plan.

    [ ] "Cloud AI Context (Experimental)" is ON in MIRI settings.

    [ ] Phone is on wifi or data with a working connection.
"@ -ForegroundColor Gray

if ($PreflightOnly) { return }

Write-Host ""
$go = Read-Host "  All of the above true? Type Y to start the capture"
if ($go -notmatch '^[Yy]') { Write-Note "Stopped. Nothing captured."; return }

# ---------------------------------------------------------------------------
# CAPTURE
# ---------------------------------------------------------------------------

$stamp   = Get-Date -Format 'yyyyMMdd_HHmmss'
$LogFile = Join-Path (Get-Location) "miri_test_$stamp.log"

& cmd /c "adb logcat -c" | Out-Null

$filter = 'MIRITEST:I flutter:I MiriContent:V MiriSurface:I MiriA11y:I GoogleApiManager:E *:S'
$proc = Start-Process -FilePath 'adb' `
    -ArgumentList "logcat -v time $filter" `
    -RedirectStandardOutput $LogFile `
    -NoNewWindow -PassThru

Start-Sleep -Seconds 1
Write-Ok "recording to $LogFile"

function Stage($n, $title, $seconds, $what) {
    Write-Head "STAGE $n  -  $title"
    Write-Host $what -ForegroundColor Gray
    & cmd /c "adb shell log -t MIRITEST 'STAGE $n START: $title'" | Out-Null
    if ($seconds -gt 0) {
        Write-Host ""
        for ($i = $seconds; $i -gt 0; $i--) {
            Write-Host "`r  $i s remaining...   " -NoNewline -ForegroundColor DarkGray
            Start-Sleep -Seconds 1
        }
        Write-Host "`r  done.                " -ForegroundColor DarkGray
    } else {
        Read-Host "`n  Press Enter when done"
    }
    & cmd /c "adb shell log -t MIRITEST 'STAGE $n END'" | Out-Null
}

Stage 1 "Background MIRI" 0 @"
  Open MIRI, then press HOME. Leave it running in the background.

  WHY: MiriNudge.appInForeground suppresses every single nudge while MIRI is
  on screen. 'suppressed - MIRI is open' filled your last two logs. The
  bubble is for when you are somewhere else - so be somewhere else.
"@

Stage 2 "Warm the classifier" 300 @"
  Use your phone normally for the next 5 minutes. Anything real - messages,
  browsing, whatever. Do not just let it sit.

  WHY: the ML window is 300 s wide. With an empty window the service reports
  'Observing (guard)' and never produces a class, which means the face never
  changes and nothing downstream can be tested. This is exactly what went
  wrong in your last capture (total=0s, apps=[]).
"@

Stage 3 "On-plan content" 90 @"
  Open YouTube. Play a video that MATCHES your block title, and EXPAND it to
  full watch view. Leave it playing.

  TESTS: 17a watch extraction, 18c the 'focused' alias, 18b positive silence.
  EXPECT ON SCREEN: cyan buddy face, and NO bubble at all.
"@

Stage 4 "The feed" 40 @"
  Back out to the YouTube home feed and scroll it for ~30 seconds.

  TESTS: 17b/17c. The FEED walks should collapse into one, followed by
  'skip=feed-backoff'.
"@

Stage 5 "Drift" 210 @"
  Open Facebook or Messenger and use it for the next 3 minutes.

  TESTS: D1 the drift bubble, 17d the cooldown buckets.
  EXPECT ON SCREEN: within ~45 s, a RED bubble with the open-mouth face.
  Do not tap it - let it time out on its own.
"@

Stage 6 "Recovery" 90 @"
  Switch to WPS Office (or whatever your block actually calls for) and stay
  there.

  TESTS: the recovery hysteresis. The face should leave red within about
  25-45 s, not the 90-120 s it took before patch 17.
"@

& cmd /c "adb shell log -t MIRITEST 'CAPTURE END'" | Out-Null
Start-Sleep -Seconds 2
try { Stop-Process -Id $proc.Id -Force -ErrorAction SilentlyContinue } catch {}
Start-Sleep -Seconds 1

Write-Ok "capture stopped"
Invoke-Analysis $LogFile

Write-Host @"
  WHAT THIS HARNESS CANNOT TELL YOU
  ---------------------------------
  Three things are eyes-only. Watch for them during stages 3 and 5:

    * bubble COLOUR matches the face state (cyan on-plan, red on drift)
    * the bubble's TEXT agrees with its colour - the patch-18a bug was a
      green face reading "off-plan", and no log line would have caught it
    * the ESP32 colour matches the phone, if Jhon has it connected

  AND ONE KNOWN GAP, not a test failure:
  If Gemini returns off-plan, nothing happens. contentAwareOverride only
  acts on related==true and only ever upgrades a class. The "flag gaming
  videos" half of your professor's ask has no code path yet. Decide that
  one with the team before the defense - it is a real design change, not
  a patch.
"@ -ForegroundColor Gray
