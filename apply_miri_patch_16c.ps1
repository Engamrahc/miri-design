# apply_miri_patch_16c.ps1
#
# MIRI - Patch 16c. Supersedes 16 and 16b.
#
# Patch 16 reported success but did not substitute: it passed a PowerShell
# ScriptBlock to [regex]::Replace as a MatchEvaluator and the replacement text
# did not survive the delegate conversion. 16b fixed that with a plain string
# Replace, then tripped its own guard - the guard searched the whole file for
# Permission.bluetoothScan, and the new explanatory comment contains that name.
# 16c reads the guards against code lines only, and the comment now uses the
# manifest names instead of the Dart symbols.
#
#   MIRI-PERM-01  _onStartScan blocked on BLUETOOTH_SCAN / BLUETOOTH_CONNECT
#                 unconditionally. Below Android 12 (API 31) those runtime
#                 permissions do not exist - the BLE gate is
#                 ACCESS_FINE_LOCATION. On the CPH2037 (SDK 30) they return
#                 not-granted forever, no dialog is ever shown, and the code
#                 read that absence as a refusal.
#   MIRI-PERM-02  The resulting snackbar named a four-level Settings path and
#                 gave the user no way to get there.
#   MIRI-COPY-01  accessibility_service_description was written for the panel,
#                 not for the person granting it.
#
# PREREQUISITES - copy these in first or the script will refuse to run:
#     lib\core\widgets\access_center.dart                (new)
#     lib\screens\onboarding\usage_access_screen.dart    (replaces existing)
#     android\app\src\main\kotlin\ph\edu\uc\miri\MiriPermissionBridge.kt (new)
#
# Run from the repo root:
#     powershell -ExecutionPolicy Bypass -File .\apply_miri_patch_16c.ps1

$ErrorActionPreference = 'Stop'

$BLE     = 'lib\screens\onboarding\ble_pairing_screen.dart'
$CENTER  = 'lib\core\widgets\access_center.dart'
$STRINGS = 'android\app\src\main\res\values\strings.xml'

foreach ($p in @($BLE, $STRINGS)) {
    if (-not (Test-Path $p)) { throw "Not found: $p`nRun this from the repo root." }
}
if (-not (Test-Path $CENTER)) {
    throw "Missing prerequisite: $CENTER`nCopy access_center.dart into the repo first."
}

$utf8NoBom = New-Object System.Text.UTF8Encoding($false)
$pending   = @{}   # path -> new text, written only if every edit succeeds

# =============================================================================
# 1. ble_pairing_screen.dart
# =============================================================================

Write-Host "`n[1/2] ble_pairing_screen.dart" -ForegroundColor Cyan

$ble = [System.IO.File]::ReadAllText($BLE)

# --- 1a. import --------------------------------------------------------------

$oldImport = "import 'package:permission_handler/permission_handler.dart';"
$n = ([regex]::Matches($ble, [regex]::Escape($oldImport))).Count
if ($n -ne 1) { throw "[import] expected 1 match, found $n." }
$ble = $ble.Replace($oldImport, "import '../../core/widgets/access_center.dart';")
Write-Host "  ok  import swapped to access_center" -ForegroundColor DarkGreen

# --- 1b. _onStartScan body ---------------------------------------------------

$scanPattern = '(?s)  Future<void> _onStartScan\(\) async \{.*?await ref\.read\(bleStateProvider\.notifier\)\.startScan\(\);\r?\n  \}'
$matches = [regex]::Matches($ble, $scanPattern)
if ($matches.Count -ne 1) { throw "[_onStartScan] expected 1 match, found $($matches.Count)." }
$oldScan = $matches[0].Value

$newScan = @'
  Future<void> _onStartScan() async {
    HapticFeedback.lightImpact();

    // MIRI-PERM-01: the OS-version branch lives in AccessBridge so this screen
    // and the Access Center can never disagree about what "granted" means.
    //
    // The old code requested the Android 12 scan/connect grants on every
    // device. Below API 31 those permissions DO NOT EXIST, so they came
    // back not-granted with no dialog ever shown, and this screen refused to
    // scan forever on the CPH2037 and on Louie's handset. The comment that
    // used to sit here claimed they "resolve as granted without showing a
    // dialog" on Android <= 11. They do not. Absence is not refusal.
    final granted = await AccessBridge.requestBluetooth();
    if (!mounted) return;

    if (!granted) {
      final permanent = await AccessBridge.bluetoothPermanentlyDenied();
      if (!mounted) return;

      // MIRI-PERM-02: always leave a way forward. A first refusal can simply
      // be asked again; a permanent one needs Settings, and we open it rather
      // than reciting the path and hoping.
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(
          duration: const Duration(seconds: 6),
          content: Text(
            permanent
                ? 'MIRI needs Bluetooth access to find your Buddy. It has been '
                    'turned off for good, so it has to be re-enabled in '
                    'Settings.'
                : 'MIRI needs Bluetooth access to find your Buddy.',
          ),
          action: SnackBarAction(
            label: permanent ? 'Settings' : 'Fix',
            onPressed: () {
              if (permanent) {
                AccessBridge.openAppSettings();
              } else {
                Navigator.of(context).push(
                  MaterialPageRoute<void>(
                    builder: (_) => const AccessCenterPage(
                      highlight: AccessTile.bluetooth,
                    ),
                  ),
                );
              }
            },
          ),
        ),
      );
      return;
    }

    // Permission is fine but the radio is off - a different problem with a
    // different fix. Saying "permission denied" here would send someone
    // hunting for a setting that is already correct.
    if (!await AccessBridge.bluetoothAdapterOn()) {
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(
          duration: const Duration(seconds: 6),
          content: const Text('Bluetooth is switched off on your phone.'),
          action: SnackBarAction(
            label: 'Turn on',
            onPressed: AccessBridge.openBluetoothSettings,
          ),
        ),
      );
      return;
    }

    await ref.read(bleStateProvider.notifier).startScan();
  }
'@

# Plain string Replace on the captured text. This is the line that broke in
# patch 16: a ScriptBlock passed as a MatchEvaluator did not substitute.
$before = $ble
$ble = $ble.Replace($oldScan, $newScan)
if ($ble -eq $before) { throw "[_onStartScan] Replace() was a no-op - aborting." }
Write-Host "  ok  _onStartScan rewritten" -ForegroundColor DarkGreen

# --- 1c. guards --------------------------------------------------------------

$code = ($ble -split "`r?`n" | Where-Object { $_.TrimStart() -notlike '//*' }) -join "`n"

if ($code -match 'Permission\.bluetooth(Scan|Connect)') {
    $line = ($code -split "`n" | Select-String 'Permission\.bluetooth' | Select-Object -First 1)
    throw "A raw Permission.bluetoothScan/Connect reference survives in live code:`n$line"
}
if ($code -match 'Permission\.locationWhenInUse') {
    throw 'A raw Permission.locationWhenInUse reference survives in live code.'
}
if ($code -match 'Settings\s*.{0,3}\s*Apps\s*.{0,3}\s*MIRI') {
    throw 'The manual Settings-path snackbar copy is still present in live code.'
}
if ($ble -notmatch "import 'package:flutter/services\.dart';") {
    Write-Host "  !!  HapticFeedback needs flutter/services.dart - check imports." -ForegroundColor Yellow
}
Write-Host "  ok  guards passed" -ForegroundColor DarkGreen

$pending[$BLE] = $ble

# =============================================================================
# 2. strings.xml - accessibility service description
# =============================================================================

Write-Host "`n[2/2] strings.xml" -ForegroundColor Cyan

$xml = [System.IO.File]::ReadAllText($STRINGS)

$strPattern = '(?s)<string name="accessibility_service_description">.*?</string>'
$m = [regex]::Matches($xml, $strPattern)
if ($m.Count -ne 1) { throw "[strings] expected 1 accessibility_service_description, found $($m.Count)." }

# Built from a char code so the em dash cannot be mangled by whatever encoding
# PowerShell decides this .ps1 is in. The \' is an XML resource escape - an
# unescaped apostrophe is a hard build error in Android string resources.
$em = [char]0x2014
$desc = "MIRI notices when you switch apps and when the screen has gone " +
        "untouched, so your companion can tell focused work from drifting. " +
        "If you separately turn on content awareness, it also reads the " +
        "title of what you\'re watching in YouTube, TikTok or Chrome " +
        "$em nothing more. It never reads what you type, your messages, or " +
        "your passwords."

$newElem = '<string name="accessibility_service_description">' + $desc + '</string>'

$before = $xml
$xml = $xml.Replace($m[0].Value, $newElem)
if ($xml -eq $before) { throw '[strings] Replace() was a no-op - aborting.' }

if ($xml -match 'interaction telemetry') { throw '[strings] old description still present.' }
# Catch an apostrophe that is not preceded by a backslash - Android will not build.
if ($newElem -match "(?<!\\)'") { throw '[strings] unescaped apostrophe in the new description.' }
Write-Host "  ok  description rewritten, apostrophe escaped" -ForegroundColor DarkGreen

$pending[$STRINGS] = $xml

# =============================================================================
# Commit
# =============================================================================

$stamp     = Get-Date -Format 'yyyyMMdd_HHmmss'
$backupDir = ".miri_backup_$stamp"
New-Item -ItemType Directory -Path $backupDir -Force | Out-Null

foreach ($path in $pending.Keys) {
    $flat = $path -replace '[\\/]', '__'
    Copy-Item -Path $path -Destination (Join-Path $backupDir $flat) -Force
    [System.IO.File]::WriteAllText((Resolve-Path $path), $pending[$path], $utf8NoBom)
}

Write-Host "`nPatch 16c applied to $($pending.Count) files." -ForegroundColor Green
Write-Host "Backup: $backupDir"
Write-Host ""
Write-Host "Next:" -ForegroundColor Yellow
Write-Host "  flutter analyze"
Write-Host "  flutter run"
Write-Host ""
Write-Host "Verify on the CPH2037 (Android 11):"
Write-Host "  1. Tap Start scan on Pair Your Buddy. A LOCATION prompt must"
Write-Host "     appear - not silence. That is the bug Louie hit."
Write-Host "  2. Refuse once. The snackbar offers 'Fix' and opens the Access"
Write-Host "     screen with the Bluetooth tile outlined."
Write-Host "  3. Refuse with 'Don't ask again'. The action becomes 'Settings'"
Write-Host "     and opens MIRI's app page directly."
Write-Host "  4. Grant, switch Bluetooth OFF, scan again - the message must say"
Write-Host "     the radio is off, NOT that permission was denied."
Write-Host "  5. Settings > Accessibility > MIRI - the description must be the"
Write-Host "     new plain-language one. It is cached; toggle the service off"
Write-Host "     and on, or reinstall, if the old text persists."
