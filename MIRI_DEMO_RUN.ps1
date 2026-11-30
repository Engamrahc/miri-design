# MIRI_DEMO_RUN.ps1  (v4, Nov 30)
# Drives a real MIRI demo on the phone and checks that all 4 focus states
# appear: Deep Work -> At-Risk -> Distracted -> Shallow Work -> Deep Work.
# It opens the apps for you and reads what MIRI shows from MIRI's own log.
# Nothing is faked: the real on-device AI makes every call. No Buddy needed.
#
# Needs MIRI patch v5.6 or later (MIRI prints a "[MIRI] showing" line every 4 s).
#
# Run ONE of these at a time (do not paste them together):
#   powershell -ExecutionPolicy Bypass -File .\MIRI_DEMO_RUN.ps1
#   powershell -ExecutionPolicy Bypass -File .\MIRI_DEMO_RUN.ps1 -Mode Timer
#   powershell -ExecutionPolicy Bypass -File .\MIRI_DEMO_RUN.ps1 -StudyApp YouTube -DriftApp Facebook
#
#   -Mode      Block | Timer       Block = a study block in Schedule covers right now.
#                                  Timer = you start a focus timer.
#   -StudyApp  Chrome | YouTube
#   -DriftApp  TikTok | Facebook | Instagram | YouTube   (falls back to an installed one)
param(
  [ValidateSet('Block','Timer')][string]$Mode = 'Block',
  [ValidateSet('Chrome','YouTube')][string]$StudyApp = 'Chrome',
  [ValidateSet('TikTok','Facebook','Instagram','YouTube')][string]$DriftApp = 'TikTok',
  [string]$StudyUrl = 'https://en.wikipedia.org/wiki/Calculus',
  [string]$Package = 'ph.edu.uc.miri',
  [int]$PhaseTimeoutSec = 200
)

# ------------------------------------------------------------------ helpers
$adb = (Get-Command adb -ErrorAction SilentlyContinue).Source
if (-not $adb) {
  $cand = Join-Path $env:LOCALAPPDATA 'Android\Sdk\platform-tools\adb.exe'
  if (Test-Path $cand) { $adb = $cand }
}
if (-not $adb) { Write-Host "adb not found. Install Android platform-tools or open this from the Flutter project terminal." -ForegroundColor Red; exit 1 }
function A { param([Parameter(ValueFromRemainingArguments=$true)]$rest) (& $adb @rest 2>&1 | Out-String).Trim() }
function Say($m, $c = 'White') { Write-Host $m -ForegroundColor $c }

$pkgs = @{
  Chrome    = @('com.android.chrome')
  YouTube   = @('com.google.android.youtube')
  Facebook  = @('com.facebook.katana','com.facebook.lite')
  Instagram = @('com.instagram.android')
  TikTok    = @('com.zhiliaoapp.musically','com.ss.android.ugc.trill')
}
function Installed($p) { (A shell pm list packages $p) -match ('package:' + [regex]::Escape($p) + '(\r|\n|$)') }
function FirstInstalled($name) { foreach ($p in $pkgs[$name]) { if (Installed $p) { return $p } }; return $null }

function LaunchPkg($p) {
  $comp = ((A shell cmd package resolve-activity --brief -c android.intent.category.LAUNCHER $p) -split "`n" | Where-Object { $_ -match '/' } | Select-Object -Last 1)
  if ($comp) { A shell am start -n $comp.Trim() | Out-Null; return $true }
  return $false
}

$logFile = Join-Path $env:TEMP 'miri_demo_run_log.txt'
function ClearLog { & $adb logcat -c 2>$null }
function ReadLog { (& $adb logcat -d -s flutter -v time 2>$null | Out-String) }

# Last "[MIRI] showing" heartbeat in a piece of log, parsed.
function LastBeat($text) {
  $ms = [regex]::Matches($text, '\[MIRI\] showing (\w+) \(class=([^,]*), model=([^,]*), context=(\w+), speed=(\d+)x(?:, a11y=([^,]*), build=([^,]*))?, app=([^\)]*)\)')
  if ($ms.Count -eq 0) { return $null }
  $m = $ms[$ms.Count - 1]
  return @{ emotion = $m.Groups[1].Value; cls = $m.Groups[2].Value; model = $m.Groups[3].Value;
            ctx = $m.Groups[4].Value; speed = [int]$m.Groups[5].Value;
            a11y = $m.Groups[6].Value; build = $m.Groups[7].Value; app = $m.Groups[8].Value.Trim() }
}

# Plain-words reason for a FAIL, from the log since $from.
function Diagnose($from) {
  $log = ReadLog
  $tail = if ($log.Length -gt $from) { $log.Substring($from) } else { $log }
  $b = LastBeat $log
  $notes = [regex]::Matches($tail, '\[MLService\] live[^\r\n]*\| ctx: ([^\r\n]*)')
  $none = [regex]::Matches($tail, '\[MLService\] no reading \(([^\)]*)\): ([^\r\n]*)')
  $lives = [regex]::Matches($tail, '\[MLService\] live')
  if (-not $b) { Say "        why: MIRI stopped sending updates. Is MIRI still open in the background (not swiped away)?" 'Yellow'; return }
  if ($b.speed -lt 5) { Say "        why: Accelerated Demo Mode is OFF, so every step takes 5 times longer." 'Yellow' }
  if ($b.ctx -eq 'none') { Say "        why: no study block or focus timer covers right now, so MIRI treats this as free time (grey face, no warnings)." 'Yellow' }
  if ($b.a11y -eq 'off') { Say "        why: Accessibility for MIRI is OFF, so MIRI cannot read titles or see which app is open. Turn it back on (see the start of this run)." 'Yellow' }
  if ($none.Count -gt 0) {
    $n0 = $none[$none.Count - 1]
    Say ("        why: MIRI had no reading ({0}). App time it saw: {1}" -f $n0.Groups[1].Value, $n0.Groups[2].Value) 'Yellow'
  } elseif ($lives.Count -eq 0) {
    Say "        why: MIRI's AI made no reading in this phase. Keep the study app in front; MIRI itself does not count." 'Yellow'
  }
  if ($notes.Count -gt 0) {
    $n = $notes[$notes.Count - 1].Groups[1].Value
    if ($n -match 'no content verdict|older than|no content reading') {
      Say "        why: MIRI could not read the page or video title, so it counted $StudyApp as distraction." 'Yellow'
      Say "             fix for the demo: Profile > Re-categorize your apps > $StudyApp = Study. Or check Accessibility is ON for MIRI." 'Yellow'
    } elseif ($n -match 'describes') {
      Say "        why: the last title MIRI read was from another app ($n)." 'Yellow'
    }
  }
  Say ("        MIRI was showing {0} (model said {1}) in {2}, context {3}." -f $b.emotion, $b.model, $b.app, $b.ctx) 'DarkGray'
}

# Wait until every emotion in $want shows up in the log after $from.
# Returns a hashtable emotion -> seconds (or -1).
function WaitAll($want, $labels, $from, $t0, $timeout, $appPkg = '') {
  $found = @{}
  foreach ($w in $want) { $found[$w] = -1 }
  $deadline = (Get-Date).AddSeconds($timeout)
  $lastTick = -1
  while ((Get-Date) -lt $deadline) {
    Start-Sleep -Milliseconds 1000
    $log = ReadLog
    if ($log.Length -le $from) { continue }
    $tail = $log.Substring($from)
    foreach ($w in $want) {
      if ($found[$w] -ge 0) { continue }
      $hit = [regex]::IsMatch($tail, "\[MIRI\] dispatch $w\b")
      if (-not $hit) {
        # The heartbeat counts only once the right app is in front, so a state
        # left over from before this phase cannot pass it.
        $appRx = if ($appPkg) { [regex]::Escape($appPkg) } else { '[^\)]*' }
        $hit = [regex]::IsMatch($tail, "\[MIRI\] showing $w \([^\r\n]*app=$appRx\)")
      }
      if ($hit) {
        $found[$w] = [int]((Get-Date) - $t0).TotalSeconds
        Say ("  PASS  {0,-13} after {1,3} s" -f $labels[$w], $found[$w]) 'Green'
      }
    }
    if (($found.Values | Where-Object { $_ -lt 0 }).Count -eq 0) { return $found }
    $left = [math]::Max(0, [int]($deadline - (Get-Date)).TotalSeconds)
    $tick = [int]($left / 20)
    if ($tick -ne $lastTick) {
      $lastTick = $tick
      $b = LastBeat $log
      $now = if ($b) { "$($b.emotion) (model $($b.model))" } else { 'no update yet' }
      $miss = ($want | Where-Object { $found[$_] -lt 0 } | ForEach-Object { $labels[$_] }) -join ', '
      Write-Host ("        waiting for {0}... MIRI shows {1}, {2} s left" -f $miss, $now, $left) -ForegroundColor DarkGray
    }
  }
  foreach ($w in $want) {
    if ($found[$w] -lt 0) { Say ("  FAIL  {0,-13} not seen in {1} s" -f $labels[$w], $timeout) 'Red' }
  }
  return $found
}

$labels = @{ proud = 'Deep Work'; focused = 'Shallow Work'; concerned = 'At-Risk'; alert = 'Distracted' }

# ------------------------------------------------------------------ setup
Say ""
Say "MIRI 4-state demo run  |  $Mode  |  study $StudyApp  |  drift $DriftApp" 'Cyan'
$dev = (A devices) -split "`n" | Where-Object { $_ -match "`tdevice" }
if (-not $dev) { Say "No phone connected. Plug in USB and allow debugging." 'Red'; exit 1 }
if (-not (Installed $Package)) { Say "MIRI ($Package) is not installed." 'Red'; exit 1 }

$studyPkg = FirstInstalled $StudyApp
if (-not $studyPkg) { Say "$StudyApp is not installed on the phone." 'Red'; exit 1 }

$driftPkg = $null
if ($DriftApp -ne 'YouTube') { $driftPkg = FirstInstalled $DriftApp }
if ($DriftApp -ne 'YouTube' -and -not $driftPkg) {
  foreach ($alt in @('Facebook','Instagram','TikTok')) {
    $p = FirstInstalled $alt
    if ($p) { Say "$DriftApp is not installed, using $alt instead." 'Yellow'; $DriftApp = $alt; $driftPkg = $p; break }
  }
  if (-not $driftPkg) { Say "No TikTok, Facebook or Instagram found, using YouTube Shorts." 'Yellow'; $DriftApp = 'YouTube' }
}
if ($DriftApp -eq 'YouTube' -and $StudyApp -eq 'YouTube') {
  Say "Study and drift are both YouTube. MIRI will tell them apart by the title (lecture vs Shorts)." 'Yellow'
}

Say ""
Say "On the phone, before we start" 'White'
Say "  1. MIRI > Profile > For the defense > Accelerated Demo Mode ON."
if ($Mode -eq 'Block') {
  Say "  2. Schedule > add a Study block from now until at least 30 min from now."
  Say "     (No focus timer running for this test.)"
} else {
  Say "  2. Schedule > Start a focus timer, 30 min. Pick $StudyApp as a study app if it asks."
}
Say "  3. Profile > Re-categorize your apps > $StudyApp = Study, $DriftApp = Hobby or Entertainment."
Say "     (It depends also works, but only while Accessibility for MIRI is ON, because MIRI must read the title.)"
Say "  4. Leave MIRI open in the background. Do not swipe it away."
[void](Read-Host "Press Enter when that is done")

# ------------------------------------------------------------------ live check
ClearLog
Say ""; Say "Checking MIRI is running and set up..." 'Cyan'
$b = $null
for ($try = 0; $try -lt 3 -and -not $b; $try++) {
  if ($try -eq 1) { Say "        no update yet, opening MIRI once" 'DarkGray'; [void](LaunchPkg $Package) }
  for ($i = 0; $i -lt 25 -and -not $b; $i++) { Start-Sleep -Seconds 1; $b = LastBeat (ReadLog) }
}
if (-not $b) {
  Say "MIRI is not sending updates. Either the app is closed, or this build is older than patch v5.6." 'Red'
  Say "Apply MIRI_defense_patch_v5_6, run 'flutter run --release', then try again." 'Red'
  exit 1
}
if (-not $b.build -or [double]::Parse($b.build, [Globalization.CultureInfo]::InvariantCulture) -lt 5.6) {
  Say "The phone is still running an OLDER MIRI build (patch applied, app not reinstalled)." 'Red'
  Say "Run 'flutter run --release' in the project (a full run, not hot reload), wait for MIRI to open, then run this again." 'Red'
  exit 1
}
Say ("  OK  MIRI build {0} is installed" -f $b.build) 'Green'
while ($true) {
  $ok = $true
  $a11yList = A shell settings get secure enabled_accessibility_services
  if ($b.a11y -eq 'off' -or ($a11yList -notmatch [regex]::Escape($Package))) {
    Say "  Accessibility for MIRI is OFF (Android often turns it off after a reinstall)." 'Yellow'
    Say "    Phone Settings > Accessibility (Additional settings > Accessibility on OPPO) > Downloaded apps > MIRI > turn ON." 'Yellow'
    Say "    If it already shows ON, turn it OFF and ON again." 'Yellow'
    $ok = $false
  }
  if ($b.speed -lt 5) { Say "  Accelerated Demo Mode is OFF. Turn it on (Profile > For the defense)." 'Yellow'; $ok = $false }
  if ($b.ctx -eq 'none') {
    if ($Mode -eq 'Block') { Say "  No study block covers right now. Add one from now to 30 min from now." 'Yellow' }
    else { Say "  No focus timer is running. Start one (Schedule > Start a focus timer)." 'Yellow' }
    $ok = $false
  } elseif ($Mode -eq 'Block' -and $b.ctx -eq 'timer') {
    Say "  A focus timer is running. That works too, but this is the block test. Stop the timer for a clean block test." 'Yellow'
  } elseif ($Mode -eq 'Timer' -and $b.ctx -eq 'block') {
    Say "  A study block covers now, so this run tests the block, not the timer." 'Yellow'
  }
  if ($ok) { Say ("  OK  MIRI is running, Accelerated ON, context {0}" -f $b.ctx) 'Green'; break }
  $ans = Read-Host "  Fix that on the phone, then press Enter to check again (or type skip)"
  if ($ans -match '^s') { break }
  Start-Sleep -Seconds 6
  $nb = LastBeat (ReadLog); if ($nb) { $b = $nb }
}

$results = [ordered]@{}

# ------------------------------------------------------------------ phase 1
Say ""; Say "Phase 1 - studying in $StudyApp (expect Deep Work, green)" 'Cyan'
$from = (ReadLog).Length
if ($StudyApp -eq 'Chrome') {
  A shell am start -a android.intent.action.VIEW -d $StudyUrl $studyPkg | Out-Null
  Say "        opened Chrome on $StudyUrl. Scroll the page a little now and then."
} else {
  A shell am start -a android.intent.action.VIEW -d 'https://www.youtube.com/results?search_query=calculus+lecture' $studyPkg | Out-Null
  [void](Read-Host "        YouTube shows calculus lectures. Tap one so it plays, then press Enter")
}
$t = Get-Date
$f = WaitAll @('proud') $labels $from $t $PhaseTimeoutSec $studyPkg
$results['Deep Work'] = $f['proud']
if ($f['proud'] -lt 0) { Diagnose $from }

# ------------------------------------------------------------------ phase 2
Say ""; Say "Phase 2 - drifting to $DriftApp (expect At-Risk, then Distracted)" 'Cyan'
$from = (ReadLog).Length
if ($DriftApp -eq 'YouTube') {
  A shell am start -a android.intent.action.VIEW -d 'https://www.youtube.com/shorts' com.google.android.youtube | Out-Null
  Say "        opened YouTube Shorts. Swipe a few."
} elseif (LaunchPkg $driftPkg) {
  Say "        opened $DriftApp. Scroll it a little."
} else {
  [void](Read-Host "        Could not open $DriftApp. Open it by hand, then press Enter")
}
$t = Get-Date
$driftSeen = if ($DriftApp -eq 'YouTube') { 'com.google.android.youtube' } else { $driftPkg }
$f = WaitAll @('concerned','alert') $labels $from $t $PhaseTimeoutSec $driftSeen
$results['At-Risk'] = $f['concerned']
$results['Distracted'] = $f['alert']
if ($f['concerned'] -lt 0 -or $f['alert'] -lt 0) { Diagnose $from }

# ------------------------------------------------------------------ phase 3
Say ""; Say "Phase 3 - back to $StudyApp (expect Shallow Work, then Deep Work)" 'Cyan'
$from = (ReadLog).Length
if ($StudyApp -eq 'Chrome') {
  A shell am start -a android.intent.action.VIEW -d $StudyUrl $studyPkg | Out-Null
  Say "        opened Chrome on $StudyUrl again. Scroll a little."
} else {
  A shell am start -a android.intent.action.VIEW -d 'https://www.youtube.com/results?search_query=calculus+lecture' $studyPkg | Out-Null
  [void](Read-Host "        Tap a calculus lecture again so it plays, then press Enter")
}
$t = Get-Date
$f = WaitAll @('focused','proud') $labels $from $t ($PhaseTimeoutSec + 60) $studyPkg
$results['Shallow Work'] = $f['focused']
$results['Deep Work again'] = $f['proud']
if ($f['focused'] -lt 0 -or $f['proud'] -lt 0) { Diagnose $from }

# ------------------------------------------------------------------ report
$log = ReadLog
Set-Content -Path $logFile -Value $log -Encoding UTF8
$verdicts = ($log -split "`n" | Where-Object { $_ -match '\[CTX\] verdict' } | Select-Object -Last 3)

Say ""; Say "Result ($Mode, $StudyApp then $DriftApp)" 'Cyan'
$okCount = 0
foreach ($k in $results.Keys) {
  $v = $results[$k]
  if ($v -ge 0) { $okCount++; Say ("  {0,-16} PASS  {1} s" -f $k, $v) 'Green' } else { Say ("  {0,-16} FAIL" -f $k) 'Red' }
}
if ($verdicts) { Say "  Titles MIRI judged"; $verdicts | ForEach-Object { Say "    $($_.Trim())" 'DarkGray' } }
Say "  Saved log  $logFile"
Say ""
if ($okCount -eq 5) {
  Say "ALL 4 STATES SHOWN (5 of 5). Write these times into Part C of the test script." 'Green'
} else {
  Say "$okCount of 5 seen. The yellow 'why' lines above say what to fix. Send the saved log if it is not clear." 'Yellow'
}
