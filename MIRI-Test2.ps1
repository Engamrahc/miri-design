<#
===============================================================================
 MIRI  -  TEST HARNESS v2

   powershell -ExecutionPolicy Bypass -File .\MIRI-Test2.ps1 -Watch
   powershell -ExecutionPolicy Bypass -File .\MIRI-Test2.ps1
   powershell -ExecutionPolicy Bypass -File .\MIRI-Test2.ps1 -Analyze .\some.log

 WHAT CHANGED FROM v1  (three of the six failures it reported were MY bugs)

   P1   grepped for '=== SERVICE CONNECTED ===', which only prints when the
        service BINDS. Yours bound before `adb logcat -c` wiped the buffer, so
        a working service scored FAIL. Now reads a11y=true off the CTX lines.

   17c  the regex used (?s) DOTALL with .* between terms, so it matched six
        FEED lines ANYWHERE in a ten-minute log instead of six in a row. Your
        five back-off-terminated walks were graded as a storm. Now it counts
        FEED walks against feed-backoff events.

   S6   stage 6 ran 90 s. Recovery needs ~3 min because the 300 s ML window
        has to age out (see below). The capture ended ~30 s before your
        'staying quiet' lines. Now 240 s.

   S3   stage 3 now gates on you CONFIRMING the player is expanded, and waits
        until a WATCH_EXPANDED extraction actually appears before moving on.
        Every content check in v1 failed because stage 3 never left the feed.

 NEW: -Watch is a live colour-coded view of the four things that decide the
      face. Use it to see the lag instead of guessing at it.
===============================================================================
#>

[CmdletBinding()]
param(
    [switch] $Watch,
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
# WATCH  -  live view of what actually decides the face
# ---------------------------------------------------------------------------

if ($Watch) {
    Write-Head "LIVE  -  what MIRI is deciding, right now"
    Write-Host @"
  Four lines matter. Everything else is noise.

    WINDOW   what the classifier can see (the 300 s aggregate)
    CLASS    what it concluded
    CONTENT  what Gemini said about the screen
    FACE     what you are being shown

  Ctrl+C to stop.
"@ -ForegroundColor Gray
    Write-Host ""

    & cmd /c "adb logcat -c" | Out-Null
    & adb logcat -v time flutter:I MiriContent:I "*:S" | ForEach-Object {
        $l = $_
        if ($l -match 'apps=\[(.*)\]') {
            Write-Host ("  WINDOW   " + $Matches[1]) -ForegroundColor DarkGray
        }
        elseif ($l -match 'live . (\w[\w ]*) p=([\d.]+)') {
            Write-Host ("  CLASS    {0}  p={1}" -f $Matches[1], $Matches[2]) -ForegroundColor White
        }
        elseif ($l -match 'live . Observing \(guard\)') {
            Write-Host "  CLASS    Observing (window too thin to judge)" -ForegroundColor DarkYellow
        }
        elseif ($l -match 'verdict -> (.+)$') {
            $v = $Matches[1]
            $c = if ($v -match '^on-plan') { 'Green' } elseif ($v -match '^off-plan') { 'Red' } else { 'DarkGray' }
            Write-Host ("  CONTENT  " + $v) -ForegroundColor $c
        }
        elseif ($l -match 'extracted surface=(\w+)') {
            Write-Host ("  EXTRACT  " + $Matches[1]) -ForegroundColor DarkCyan
        }
        elseif ($l -match 'dispatch (\w+) \(class=([^,]+), source=(\w+)\)') {
            Write-Host ("  FACE     {0}   class={1}   via={2}" -f $Matches[1], $Matches[2], $Matches[3]) -ForegroundColor Magenta
        }
        elseif ($l -match 'hysteresis SWITCH (.+)$') {
            Write-Host ("  SWITCH   " + $Matches[1]) -ForegroundColor Yellow
        }
        elseif ($l -match '\[Nudge\] shown (.+)$') {
            Write-Host ("  BUBBLE   " + $Matches[1]) -ForegroundColor Yellow
        }
    }
    return
}

# ---------------------------------------------------------------------------
# ANALYSIS
# ---------------------------------------------------------------------------

function Invoke-Analysis([string]$LogPath) {

    Write-Head "RESULTS  -  $(Split-Path $LogPath -Leaf)"
    if (-not (Test-Path $LogPath)) { Write-Bad "log not found"; return }
    $log = Get-Content $LogPath -Raw
    if ([string]::IsNullOrWhiteSpace($log)) { Write-Bad "log is empty"; return }

    $script:fails = 0
    function Check($id, $what, $pattern, $mustExist, $hint) {
        $hit  = [regex]::IsMatch($log, $pattern)
        $pass = if ($mustExist) { $hit } else { -not $hit }
        if ($pass) { Write-Ok "$id  $what" }
        else { Write-Bad "$id  $what"; if ($hint) { Write-Note $hint }; $script:fails++ }
    }

    Write-Host "  -- preconditions --------------------------------------------" -ForegroundColor DarkGray

    $warm = [regex]::Matches($log, 'window\(300s\) total=(\d+)s') |
            ForEach-Object { [int]$_.Groups[1].Value } | Measure-Object -Maximum
    if ($warm.Maximum -ge 120) { Write-Ok "P0  classifier warm (peak $($warm.Maximum)s)" }
    else { Write-Bad "P0  classifier never warmed (peak $($warm.Maximum)s)"; $script:fails++
           Write-Note "Everything below is untested, not passing." }

    # v2 FIX: a11y=true on the CTX lines, not the bind-time banner.
    Check 'P1' 'accessibility live' 'a11y=true' $true `
        'Every CTX line says a11y=false - re-grant accessibility.'

    Check 'P2' 'cognitive block active' 'block: .*\(deepWork\)' $true `
        'No deepWork block covered the window. MIRI is silent outside one by design.'

    Write-Host "  -- patch 17 --------------------------------------------------" -ForegroundColor DarkGray

    Check '17a' 'watch title extracted' 'extracted surface=WATCH_EXPANDED' $true `
        'Stage 3 never left the feed. Expand the player fully.'
    Check '17b' 'FEED back-off armed' 'skip=feed-backoff' $true ''

    # v2 FIX: count, do not DOTALL-match.
    $feedWalks = ([regex]::Matches($log, 'no title.*surface=FEED')).Count
    $backoffs  = ([regex]::Matches($log, 'skip=feed-backoff')).Count
    if ($feedWalks -le 12 -or $backoffs -gt 0) {
        Write-Ok "17c  no FEED storm ($feedWalks walks, $backoffs back-offs)"
    } else {
        Write-Bad "17c  FEED storm ($feedWalks walks, no back-off)"; $script:fails++
    }

    Check '17d' 'cooldown buckets separate' 'cooling down \[(change|sustained|audit)\]' $true ''

    Write-Host "  -- patch 18 --------------------------------------------------" -ForegroundColor DarkGray

    Check '18a' 'no positive bubble' '\[Nudge\] shown \[\w+\] \((deepWork|shallowWork)\)' $false `
        'A positive state raised the bubble - 18b did not apply.'
    Check '18b' 'positive states quiet' 'positive state, staying quiet' $true `
        'Never reached a positive state - needs a longer productive stretch.'
    Check '18d' 'trailLine renders' 'verdict -> (on-plan|off-plan|no signal)' $true `
        'Still the broken literal - 18e did not apply.'

    Write-Host "  -- content path ----------------------------------------------" -ForegroundColor DarkGray

    $gem = [regex]::Matches($log, 'verdict -> .*, (\d+)ms, gemini\)')
    if ($gem.Count -gt 0) {
        $ms  = $gem | ForEach-Object { [int]$_.Groups[1].Value }
        $max = ($ms | Measure-Object -Maximum).Maximum
        Write-Ok "C1  Gemini answered $($gem.Count)x (worst ${max}ms of 6000ms)"
        if ($max -gt 4500) { Write-Warn "only $(6000-$max)ms headroom - time it on the defense network" }
    } else { Write-Bad "C1  Gemini never answered"; $script:fails++ }

    # THE check that explains a stuck face.
    $onPlan  = ([regex]::Matches($log, 'verdict -> on-plan')).Count
    $offPlan = ([regex]::Matches($log, 'verdict -> off-plan')).Count
    if ($onPlan -gt 0) {
        Write-Ok "C2  an on-plan verdict was produced ($onPlan)"
        Check 'C3' 'content override fired' 'source=heuristic' $true `
            'on-plan verdict but no override - check confidence >= 0.60 and inCognitiveBlock.'
    } elseif ($offPlan -gt 0) {
        Write-Warn "C2  only OFF-plan verdicts ($offPlan) - the override CANNOT fire"
        Write-Note "contentAwareOverride requires related==true. If you were watching"
        Write-Note "material that does not match the BLOCK TITLE, MIRI is correct to"
        Write-Note "leave the face alone. Check the block title before calling this a bug."
    } else {
        Write-Warn "C2  no verdict either way - nothing evaluable was captured"
    }

    Check 'C4' 'no DEVELOPER_ERROR' 'DEVELOPER_ERROR' $false ''

    Write-Host "  -- drift path ------------------------------------------------" -ForegroundColor DarkGray

    Check 'D1' 'drift bubble fired' '\[Nudge\] shown \[\w+\] \(distracted' $true ''
    Check 'D2' 'recovery switch seen' 'hysteresis SWITCH \w[\w ]* . Deep Work' $true `
        'Recovery needs ~3 min of sustained productive use - the 300s window must age out.'

    Write-Host ""
    if ($script:fails -eq 0) { Write-Host "  ALL CHECKS PASSED" -ForegroundColor Green }
    else { Write-Host "  $script:fails check(s) failed" -ForegroundColor Yellow }
    Write-Note "Raw log: $LogPath"
}

if ($Analyze) { Invoke-Analysis $Analyze; return }

# ---------------------------------------------------------------------------
# PREFLIGHT
# ---------------------------------------------------------------------------

Write-Head "PREFLIGHT"

$devices = & cmd /c "adb devices 2>&1"
if (@($devices | Where-Object { $_ -match '^\S+\s+device\s*$' }).Count -eq 0) {
    Write-Bad "no device attached"; return
}
Write-Ok "device attached"

if ((Sh "pm list packages $Package") -notmatch [regex]::Escape($Package)) {
    Write-Bad "$Package not installed"; return
}
Write-Ok "$Package installed"

if ((Sh "settings get secure enabled_accessibility_services") -match 'MiriAccessibilityService') {
    Write-Ok "accessibility granted"
} else { Write-Bad "accessibility NOT granted - re-grant it, flutter run drops it on ColorOS" }

if ((Sh "appops get $Package SYSTEM_ALERT_WINDOW") -match 'allow') { Write-Ok "overlay granted" }
else { Write-Bad "overlay NOT granted - no bubble can be drawn" }

if ((Sh "appops get $Package GET_USAGE_STATS") -match 'allow') { Write-Ok "usage access granted" }
else { Write-Bad "usage access NOT granted - you will see total=0s forever" }

Write-Host ""
Write-Host "  MANUAL - and the first one is the one that bites:" -ForegroundColor Yellow
Write-Host @"
    [ ] The active block's TITLE matches what you will watch.
        This is the goal string Gemini judges against. If the block says
        "Philippine History" and you watch calculus, the verdict is off-plan,
        contentAwareOverride refuses to fire, and the face stays Distracted.
        That is CORRECT behaviour and it looks exactly like a bug.

    [ ] That block covers RIGHT NOW and is type Deep Work.
    [ ] "Cloud AI Context (Experimental)" is ON.
    [ ] MIRI will be BACKGROUNDED for the whole run.
"@ -ForegroundColor Gray

if ($PreflightOnly) { return }
Write-Host ""
if ((Read-Host "  All true? Y to start") -notmatch '^[Yy]') { return }

# ---------------------------------------------------------------------------
# CAPTURE
# ---------------------------------------------------------------------------

$LogFile = Join-Path (Get-Location) ("miri_test_" + (Get-Date -Format 'yyyyMMdd_HHmmss') + ".log")
& cmd /c "adb logcat -c" | Out-Null
$proc = Start-Process -FilePath 'adb' `
    -ArgumentList 'logcat -v time MIRITEST:I flutter:I MiriContent:V MiriSurface:I MiriA11y:I GoogleApiManager:E *:S' `
    -RedirectStandardOutput $LogFile -NoNewWindow -PassThru
Start-Sleep 1
Write-Ok "recording to $LogFile"

function Stage($n, $title, $seconds, $what) {
    Write-Head "STAGE $n  -  $title"
    Write-Host $what -ForegroundColor Gray
    & cmd /c "adb shell log -t MIRITEST 'STAGE $n : $title'" | Out-Null
    if ($seconds -gt 0) {
        Write-Host ""
        for ($i = $seconds; $i -gt 0; $i--) {
            Write-Host ("`r  {0}:{1:d2} remaining   " -f [int]($i/60), ($i%60)) -NoNewline -ForegroundColor DarkGray
            Start-Sleep 1
        }
        Write-Host "`r  done.                    " -ForegroundColor DarkGray
    } else { Read-Host "`n  Press Enter when done" }
}

Stage 1 "Background MIRI" 0 @"
  Open MIRI, then press HOME. Leave it running behind everything else.
  Every nudge is suppressed while MIRI is the foreground app.
"@

Stage 2 "Warm the classifier" 300 @"
  Use the phone normally for 5 minutes. The ML window is 300 s wide and an
  empty window produces no class at all.
"@

# v2 FIX: gate on the extraction actually happening.
Write-Head "STAGE 3  -  On-plan content"
Write-Host @"
  Open YouTube. Play a video matching your BLOCK TITLE. Tap the player so it
  is FULLY EXPANDED - not the mini-player, not the feed.
"@ -ForegroundColor Gray
& cmd /c "adb shell log -t MIRITEST 'STAGE 3 : on-plan content'" | Out-Null
Read-Host "`n  Press Enter once the video is playing and expanded"

Write-Host "  Waiting for a WATCH_EXPANDED extraction (up to 90s)..." -ForegroundColor DarkGray
$seen = $false
for ($i = 0; $i -lt 90; $i++) {
    Start-Sleep 1
    if ((Get-Content $LogFile -Raw -ErrorAction SilentlyContinue) -match 'extracted surface=WATCH_EXPANDED') {
        $seen = $true; break
    }
}
if ($seen) { Write-Ok "watch page captured after ${i}s" }
else {
    Write-Warn "no WATCH_EXPANDED in 90s - still on FEED or the player is minimised"
    Read-Host "  Fix it and press Enter, or Enter to continue anyway"
}
Write-Host "  Holding 90s so a verdict and a face update can land..." -ForegroundColor DarkGray
Start-Sleep 90

Stage 4 "The feed" 40 @"
  Back out to the YouTube home feed and scroll for ~30 s.
"@

Stage 5 "Drift" 210 @"
  Open Facebook or Messenger for 3 minutes.
  EXPECT: a RED bubble within ~45 s. Let it time out; do not tap it.
"@

Stage 6 "Recovery" 240 @"
  Switch to WPS Office and STAY there for the full 4 minutes.

  Four, not one. The 300 s feature window has to age the distracting app out
  before the input vector changes shape. In your last run recovery landed at
  about 3 minutes and v1 stopped recording 30 s before it.
"@

& cmd /c "adb shell log -t MIRITEST 'CAPTURE END'" | Out-Null
Start-Sleep 2
try { Stop-Process -Id $proc.Id -Force -ErrorAction SilentlyContinue } catch {}
Start-Sleep 1
Write-Ok "capture stopped"
Invoke-Analysis $LogFile
