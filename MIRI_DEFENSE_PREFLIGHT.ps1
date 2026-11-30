# MIRI_DEFENSE_PREFLIGHT.ps1
# One command that checks the phone, the app and (optionally) the code before
# the defense demo. It changes nothing on the phone; it only reads settings and
# logs, and opens MIRI once to watch it start.
#
# Usage (phone plugged in by USB, USB debugging on):
#   powershell -ExecutionPolicy Bypass -File .\MIRI_DEFENSE_PREFLIGHT.ps1
#   powershell -ExecutionPolicy Bypass -File .\MIRI_DEFENSE_PREFLIGHT.ps1 -ProjectRoot C:\Users\Charmagne\ecm -RunTests
#   powershell -ExecutionPolicy Bypass -File .\MIRI_DEFENSE_PREFLIGHT.ps1 -SkipLive   (skip the 35 s app check)
#   powershell -ExecutionPolicy Bypass -File .\MIRI_DEFENSE_PREFLIGHT.ps1 -Watch      (live log view during rehearsal)
param(
  [string]$ProjectRoot = '',
  [string]$Package = 'ph.edu.uc.miri',
  [switch]$RunTests,
  [switch]$Watch,
  [switch]$SkipLive
)

$script:pass = 0; $script:warn = 0; $script:fail = 0
function Ok($m)   { $script:pass++; Write-Host "  PASS  $m" -ForegroundColor Green }
function Wn($m,$fix) { $script:warn++; Write-Host "  WARN  $m" -ForegroundColor Yellow; if ($fix) { Write-Host "        fix: $fix" -ForegroundColor DarkYellow } }
function Bad($m,$fix){ $script:fail++; Write-Host "  FAIL  $m" -ForegroundColor Red; if ($fix) { Write-Host "        fix: $fix" -ForegroundColor DarkYellow } }
function Head($m) { Write-Host ""; Write-Host "== $m" -ForegroundColor Cyan }

# ---------------------------------------------------------------- adb
$adb = (Get-Command adb -ErrorAction SilentlyContinue).Source
if (-not $adb) {
  $cand = Join-Path $env:LOCALAPPDATA 'Android\Sdk\platform-tools\adb.exe'
  if (Test-Path $cand) { $adb = $cand }
}
if (-not $adb) { Write-Host "adb not found. Install Android platform-tools or run from a terminal where 'adb' works." -ForegroundColor Red; exit 1 }
function A { param([Parameter(ValueFromRemainingArguments=$true)]$rest) (& $adb @rest 2>&1 | Out-String).Trim() }

if ($Watch) {
  Write-Host "Watching MIRI's live log. Ctrl+C to stop." -ForegroundColor Cyan
  & $adb logcat -c
  & $adb logcat -s flutter | Select-String -SimpleMatch -Pattern '[MLService] live','[DriftLadder]','[MIRI] dispatch','[CTX]','[MiriVoice]','[BleNotifier]','verdict for'
  exit 0
}

Head "1. Phone connection"
$devs = (A devices) -split "`n" | Where-Object { $_ -match "`tdevice" }
if ($devs.Count -eq 1) { Ok "one phone connected ($(($devs[0] -split "`t")[0]))" }
elseif ($devs.Count -eq 0) { Bad "no phone found" "plug in the phone, unlock it, allow USB debugging"; exit 1 }
else { Bad "$($devs.Count) devices connected" "unplug the others (or close emulators)"; exit 1 }

$model = A shell getprop ro.product.model
$sdk = [int](A shell getprop ro.build.version.sdk)
Write-Host "        phone: $model, Android SDK $sdk"

Head "2. MIRI installed"
$pk = A shell pm list packages $Package
if ($pk -match [regex]::Escape("package:$Package")) { Ok "MIRI installed ($Package)" }
else {
  $any = A shell pm list packages miri
  Bad "package $Package not found" "run: flutter run --release   (found: $any)"; exit 1
}
$ver = (A shell dumpsys package $Package) -split "`n" | Where-Object { $_ -match 'versionName=|lastUpdateTime=' } | Select-Object -First 2
Write-Host "        $($ver -join ' | ')"

Head "3. Permissions MIRI needs"
$usage = A shell appops get $Package GET_USAGE_STATS
if ($usage -match 'allow') { Ok "Usage access (reads which app is open)" }
else { Bad "Usage access is OFF ($usage)" "Settings > Apps > Special app access > Usage access > MIRI > Allow" }

$a11yOn = A shell settings get secure accessibility_enabled
$a11y = A shell settings get secure enabled_accessibility_services
if ($a11yOn -eq '1' -and $a11y -match [regex]::Escape($Package)) { Ok "Accessibility service listed as ON (page and video titles)" }
else { Wn "Accessibility service is OFF" "Settings > Accessibility > Installed apps > MIRI > On. Without it, Chrome and YouTube are judged by app type only (the Shorts demo needs it)." }

if ($sdk -ge 33) {
  $notif = (A shell dumpsys package $Package) -split "`n" | Where-Object { $_ -match 'POST_NOTIFICATIONS' } | Select-Object -First 1
  if ($notif -match 'granted=true') { Ok "Notifications allowed (nudges)" }
  else { Wn "Notifications not granted" "Settings > Apps > MIRI > Notifications > Allow" }
}

$idle = A shell dumpsys deviceidle whitelist
if ($idle -match [regex]::Escape($Package)) { Ok "Battery optimisation OFF for MIRI (keeps running in background)" }
else { Wn "Battery optimisation is ON for MIRI" "Settings > Battery > MIRI > Don't optimise / Allow background activity. On OPPO also lock MIRI in Recents." }

Head "4. Phone state for the demo"
$bt = A shell settings get global bluetooth_on
if ($bt -ne '1') {
  # some OEM builds do not update the setting; ask the Bluetooth service too
  $btm = A shell dumpsys bluetooth_manager
  if ($btm -match 'enabled:\s*true') { $bt = '1' }
}
if ($bt -eq '1') { Ok "Bluetooth on" } else { Bad "Bluetooth off" "turn Bluetooth on" }
$loc = A shell settings get secure location_mode
if ($loc -and $loc -ne '0') { Ok "Location on (needed for Bluetooth scanning)" } else { Wn "Location is off" "turn Location on before pairing the Buddy" }
$zen = A shell settings get global zen_mode
if ($zen -eq '0') { Ok "Do Not Disturb off" } else { Wn "Do Not Disturb is on" "turn it off so nudges show" }
$bat = (A shell dumpsys battery) -split "`n" | Where-Object { $_ -match '^\s*level:' } | Select-Object -First 1
$lvl = [int](($bat -replace '[^0-9]', ''))
if ($lvl -ge 60) { Ok "Battery $lvl%" } else { Wn "Battery $lvl%" "charge to 60% or more, keep the charger at the table" }
$ring = ((A shell dumpsys audio) -split "`n" | Where-Object { $_ -match 'mode \((external|internal)\)\s*=' } | Select-Object -First 1)
$rmode = if ($ring -match 'NORMAL') { 'NORMAL' } elseif ($ring -match 'VIBRATE') { 'VIBRATE' } elseif ($ring -match 'SILENT') { 'SILENT' } else { 'unknown' }
if ($rmode -eq 'NORMAL') { Ok "Ringer on (MIRI's automatic sounds will play)" }
else { Wn "Ringer mode is $rmode" "set the ringer to normal; taps (Pet, Say hi) play anyway, automatic sounds do not" }

Head "5. The AI runs on real use (about 1 minute)"
if ($SkipLive) { Write-Host "        skipped (-SkipLive)"; $log = '' } else {
Write-Host "        On the phone, do these 2 things now:" -ForegroundColor White
Write-Host "          a) open MIRI > Profile > For the defense > Accelerated Demo Mode ON"
Write-Host "          b) leave MIRI open on any tab"
Write-Host "        (MIRI needs about 2.5 min of use before its first read at normal speed;"
Write-Host "         Accelerated makes that about 30 s, which is what this check waits for.)"
[void](Read-Host "        Press Enter when both are done")
& $adb logcat -c 2>$null
# MIRI never judges the time spent looking at MIRI itself, so open a study
# page in the browser: that is what the AI reads.
A shell am start -a android.intent.action.VIEW -d 'https://en.wikipedia.org/wiki/Calculus' | Out-Null
Write-Host "        opened a Calculus page in the browser. Do not touch the phone."
for ($i = 55; $i -gt 0; $i -= 5) { Write-Host "        $i s left..."; Start-Sleep -Seconds 5 }
# Read the log into a file with a hard 20 s limit, so this step can never hang.
$tmp = Join-Path $env:TEMP 'miri_preflight_log.txt'
Remove-Item $tmp -ErrorAction SilentlyContinue
$pr = Start-Process -FilePath $adb -ArgumentList 'logcat','-d','-s','flutter' -RedirectStandardOutput $tmp -NoNewWindow -PassThru
if (-not $pr.WaitForExit(20000)) { try { $pr.Kill() } catch {} ; Wn "reading the phone log timed out" "run by hand: adb logcat -d -s flutter > miri_log.txt  and look for [MLService] live" }
$log = if (Test-Path $tmp) { Get-Content $tmp -Raw } else { '' }
if (-not $log) { $log = '' }
Write-Host "        log saved: $tmp"
}
$live = ([regex]::Matches($log, '\[MLService\] live')).Count
if ($SkipLive) { } elseif ($live -gt 0) { Ok "on-device AI ran $live time(s) in 55 s" } else { Bad "no AI reads in 55 s" "check Accelerated is ON and the browser stayed in front, then rerun; if still none, send $tmp to the team" }
$lastRaw = ($log -split "`n" | Where-Object { $_ -match 'raw=\[' } | Select-Object -Last 1)
if ($lastRaw) { Write-Host "        last read: $($lastRaw.Trim())" }
$ctx = ($log -split "`n" | Where-Object { $_ -match '\[CTX\] (\w+)' } | Select-Object -Last 1)
if ($ctx -match '\[CTX\] live') { Ok "content reading live" }
elseif ($ctx -match '\[CTX\] serviceOff') { Wn "content reading: Accessibility service not running" "toggle MIRI off and on in Settings > Accessibility" }
elseif ($ctx -match '\[CTX\] disabled') { Wn "content reading switched off in MIRI" "turn on the context reading switch in MIRI" }
elseif ($ctx) { Write-Host "        content reading: $($ctx.Trim()) (open Chrome or YouTube to see it go live)" }
else { Write-Host "        content reading: no [CTX] line yet (normal until you open Chrome or YouTube)" }
if ($log -match '\[MIRI\] dispatch') { Ok "MIRI is sending states to the Buddy" }
elseif ($log -match 'sendCommand suppressed') { Wn "Buddy not connected" "Buddy tab > Connect. Buddy must show its face and be within 2 m." }
else { Write-Host "        Buddy: no state sent in 55 s (normal if the Buddy is not connected yet)" }
if (-not $SkipLive) {
if ($log -match 'Unhandled Exception|FlutterError') { Bad "errors in the log" "send the log to the team: adb logcat -d -s flutter > miri_log.txt" } else { Ok "no Flutter errors in the log" }
}

if ($RunTests) {
  Head "6. Code checks (2 to 5 minutes)"
  if (-not $ProjectRoot -or -not (Test-Path (Join-Path $ProjectRoot 'pubspec.yaml'))) { Bad "ProjectRoot not set or no pubspec.yaml" "add -ProjectRoot C:\Users\Charmagne\ecm" }
  else {
    Push-Location $ProjectRoot
    Write-Host "        running flutter analyze (about 3 min, no output until it ends)..."
    $an = (flutter analyze 2>&1 | Out-String)
    if ($an -match 'error -' -or $an -match 'warning -') { Bad "flutter analyze has errors/warnings" "scroll up for the file and line" ; Write-Host $an }
    else { Ok "flutter analyze: no errors or warnings" }
    Write-Host "        running the 8 demo-critical test files (1 to 2 min)..."
    $t = (flutter test test/recovery_ladder_test.dart test/background_pump_test.dart test/drift_ladder_test.dart test/flexible_fallback_test.dart test/focus_analytics_test.dart test/reflect_personal_test.dart test/buddy_sync_test.dart test/voice_contract_test.dart 2>&1 | Out-String)
    if ($t -match 'All tests passed') { Ok "demo-critical tests pass" } else { Bad "a demo-critical test failed" "see output below"; Write-Host ($t -split "`n" | Select-Object -Last 25 | Out-String) }
    Pop-Location
  }
}

Write-Host ""
$col = if ($script:fail -gt 0) { 'Red' } elseif ($script:warn -gt 0) { 'Yellow' } else { 'Green' }
Write-Host ("RESULT: {0} pass, {1} warn, {2} fail" -f $script:pass, $script:warn, $script:fail) -ForegroundColor $col
if ($script:fail -eq 0) { Write-Host "Next: do the manual tests in MIRI_Defense_Day_Test_Script.docx, Part C." -ForegroundColor Cyan }
