<#
===============================================================================
 MIRI  -  VERIFY
 One question: does the content override rescue a Distracted verdict?

   powershell -ExecutionPolicy Bypass -File .\MIRI-Verify.ps1

 WHAT YOU DO
   Three prompts. Open an app when told. That is all.

 WHAT IT DOES
   Waits on EVENTS, not timers. It reads logcat and moves on the instant the
   thing it is waiting for happens, so there is no five-minute countdown you
   have to sit through wondering whether it is working.
===============================================================================
#>

[CmdletBinding()]
param([string] $Package = 'ph.edu.uc.miri')

$ErrorActionPreference = 'Continue'

function Head($t) {
    Write-Host ""
    Write-Host ("=" * 70) -ForegroundColor DarkCyan
    Write-Host "  $t" -ForegroundColor Cyan
    Write-Host ("=" * 70) -ForegroundColor DarkCyan
}
function Ok($t)   { Write-Host "  [PASS] $t" -ForegroundColor Green }
function Bad($t)  { Write-Host "  [FAIL] $t" -ForegroundColor Red }
function Warn($t) { Write-Host "  [....] $t" -ForegroundColor Yellow }
function Note($t) { Write-Host "         $t" -ForegroundColor DarkGray }
function Sh($c)   { (& cmd /c "adb shell $c 2>&1") -join "`n" }

# ---------------------------------------------------------------------------

Head "PREFLIGHT"

if (@((& cmd /c "adb devices 2>&1") | Where-Object { $_ -match '^\S+\s+device\s*$' }).Count -eq 0) {
    Bad "no device"; return
}
Ok "device"

$fails = 0
if ((Sh "settings get secure enabled_accessibility_services") -match 'MiriAccessibilityService') { Ok "accessibility" }
else { Bad "accessibility NOT granted - flutter run drops it on ColorOS"; $fails++ }
if ((Sh "appops get $Package SYSTEM_ALERT_WINDOW") -match 'allow') { Ok "overlay" }
else { Bad "overlay NOT granted"; $fails++ }
if ((Sh "appops get $Package GET_USAGE_STATS") -match 'allow') { Ok "usage access" }
else { Bad "usage access NOT granted"; $fails++ }
if ($fails -gt 0) { Note "Fix the above first - nothing below can pass."; return }

Write-Host ""
Write-Host @"
  BEFORE YOU START - two things only you can check:

    [ ] A block covers RIGHT NOW, type Study (or Deep Work), TITLED with the
        subject of the video you will play. "Calculus review", not "Deep Work".
    [ ] Your calculus video is queued and AD-FREE. An ad makes MIRI correctly
        refuse to judge, and it looks like a failure.
"@ -ForegroundColor Gray
if ((Read-Host "`n  Ready? Y") -notmatch '^[Yy]') { return }

# ---------------------------------------------------------------------------

$LogFile = Join-Path (Get-Location) ("miri_verify_" + (Get-Date -Format 'HHmmss') + ".log")
& cmd /c "adb logcat -c" | Out-Null
$proc = Start-Process -FilePath 'adb' `
    -ArgumentList 'logcat -v time flutter:I MiriContent:I *:S' `
    -RedirectStandardOutput $LogFile -NoNewWindow -PassThru
Start-Sleep 1

function Log-Text {
    # The log contains U+2192 ('->' arrow). Windows PowerShell defaults to ANSI
    # on Get-Content, which turns that one char into three bytes of garbage and
    # silently breaks every pattern that spans it. Read as UTF8, and match on
    # ASCII-only substrings below regardless.
    try { return (Get-Content $LogFile -Raw -Encoding UTF8 -ErrorAction SilentlyContinue) } catch { return '' }
}

# Poll the log until $Pattern appears. Returns $true on hit, $false on timeout.
function Wait-For {
    param([string]$Pattern, [int]$TimeoutSec, [string]$Doing)
    $t0 = Get-Date
    while (((Get-Date) - $t0).TotalSeconds -lt $TimeoutSec) {
        $txt = Log-Text
        if ($txt -and [regex]::IsMatch($txt, $Pattern)) {
            Write-Host ("`r  " + (" " * 66)) -NoNewline
            Write-Host ("`r  -> " + $Doing + " after " + [int]((Get-Date) - $t0).TotalSeconds + "s") -ForegroundColor Green
            return $true
        }
        $el = [int]((Get-Date) - $t0).TotalSeconds
        Write-Host ("`r  waiting: $Doing  (${el}s / ${TimeoutSec}s)   ") -NoNewline -ForegroundColor DarkGray
        Start-Sleep 2
    }
    Write-Host ("`r  " + (" " * 66)) -NoNewline
    Write-Host ("`r  -> TIMED OUT waiting for: " + $Doing) -ForegroundColor Red
    return $false
}

# ---------------------------------------------------------------------------

Head "STEP 1 of 3  -  Put MIRI in the background"
Write-Host @"
  Open MIRI, press HOME. Every nudge is suppressed while MIRI is on screen,
  and the context card goes blank because the foreground app is MIRI itself.
"@ -ForegroundColor Gray
Read-Host "`n  Press Enter when MIRI is backgrounded"

Head "STEP 2 of 3  -  Drift"
Write-Host @"
  Open Facebook or Messenger and scroll. Keep scrolling until I say stop.

  The classifier needs a 300 s window dominated by social/entertainment before
  it will say Distracted. I am watching for that, so just scroll.
"@ -ForegroundColor Gray
Write-Host ""

$warm = Wait-For 'window\(300s\) total=(1[5-9]\d|[2-9]\d\d)s' 420 "the 300s window to fill"
if (-not $warm) {
    Bad "window never filled - was the phone idle, or usage access missing?"
}
# 'live -> Distracted p=1.00' - match the ASCII tail only, never the arrow.
$drift = Wait-For 'Distracted p=' 300 "the model to reach Distracted"
if (-not $drift) {
    Bad "never reached Distracted. Without a drift state the override has nothing to rescue."
    Stop-Process -Id $proc.Id -Force -ErrorAction SilentlyContinue
    Note "Raw log: $LogFile"
    return
}
Ok "Distracted reached - the override now has something to correct"

Head "STEP 3 of 3  -  The moment that matters"
Write-Host @"
  NOW switch to YouTube and play your calculus video. Tap the player so it is
  FULLY EXPANDED - not the mini player, not the feed. Then leave it alone and
  do not touch the phone.
"@ -ForegroundColor Gray
Read-Host "`n  Press Enter once the video is playing and expanded"
Write-Host ""

$extracted = Wait-For 'extracted surface=WATCH_EXPANDED' 120 "a watch-page title"
$verdict   = if ($extracted) { Wait-For 'verdict -> on-plan' 90 "an on-plan verdict" } else { $false }
$override  = if ($verdict)   { Wait-For 'source=heuristic'   90 "the override to fire" } else { $false }

Start-Sleep 2
Stop-Process -Id $proc.Id -Force -ErrorAction SilentlyContinue
$log = Log-Text

# ---------------------------------------------------------------------------

Head "RESULT"

if ($extracted) { Ok "title extracted from the watch page" }
else { Bad "no WATCH_EXPANDED - still on the feed, an ad, or the mini player" }

if ($verdict) {
    $m = [regex]::Match($log, 'verdict -> on-plan[^\r\n]*')
    Ok "on-plan verdict"
    Note $m.Value
} elseif ($log -match 'quota|rate.?limit') {
    Bad "Gemini is QUOTA BLOCKED - free tier is 15 req/min"
    Note "Enable billing on the Firebase project. This will happen on stage."
} elseif ($log -match 'verdict -> off-plan') {
    Bad "off-plan - your block TITLE does not match the video subject"
    Note ([regex]::Match($log, 'verdict -> off-plan[^\r\n]*').Value)
} elseif ($log -match 'verdict -> no signal') {
    Bad "no signal - no title reached the evaluator (ad, or stale capture)"
} else {
    Bad "no verdict at all"
}

if ($override) {
    Ok "OVERRIDE FIRED - source=heuristic"
    Note ([regex]::Match($log, 'dispatch[^\r\n]*heuristic[^\r\n]*').Value)
    Write-Host ""
    Write-Host "  This is your demo. The model said drift; the content check" -ForegroundColor Green
    Write-Host "  overruled it. Buddy face should be CYAN and no bubble fired." -ForegroundColor Green
} else {
    Bad "override did not fire"
    if ($log -match 'source=model') {
        Note "Still source=model. If the class had already recovered to Deep/Shallow"
        Note "Work on its own, the override correctly declines - it only rescues drift."
    }
}

Write-Host ""
if ($log -match '\[Nudge\] shown \[\w+\] \((deepWork|shallowWork)\)') {
    Bad "a positive state raised the bubble - patch 18b regression"
} else {
    Ok "no bubble on a positive state"
}

Write-Host ""
Note "Raw log: $LogFile"
Note "Check the Buddy tab now: the face should be CYAN, not green."
