# apply_miri_patch_16d.ps1
#
# MIRI - Patch 16d. Supersedes 16, 16b and 16c.
#
# History of my own mistakes in this script, so nobody repeats them:
#   16   passed a ScriptBlock to [regex]::Replace as a MatchEvaluator. The
#        replacement did not survive the delegate conversion, and the script
#        printed "ok" for an edit that never happened.
#   16b  fixed that, then tripped its own guard: the guard searched the whole
#        file for Permission.bluetoothScan and the new comment contains it.
#   16c  made the guards read code lines only - then died in the commit loop,
#        because PowerShell variable names are CASE-INSENSITIVE. $BLE held the
#        path and $ble held the file contents; they are the same variable. The
#        path was destroyed by the read, so the backup key became 300 lines of
#        Dart. Every variable below is now unambiguously named.
#
# Both steps are resumable: each detects work already applied and skips it, so
# it is safe to run after a partial failure.
#
#   MIRI-PERM-01  _onStartScan blocked on the Android 12 scan/connect grants
#                 unconditionally. Below API 31 those runtime permissions do
#                 not exist - the BLE gate is ACCESS_FINE_LOCATION. On the
#                 CPH2037 (SDK 30) they return not-granted forever, no dialog
#                 is ever shown, and the code read that absence as a refusal.
#   MIRI-PERM-02  The resulting snackbar named a four-level Settings path and
#                 gave the user no way to get there.
#   MIRI-COPY-01  accessibility_service_description was written for the panel,
#                 not for the person granting it.
#
# PREREQUISITES:
#     lib\core\widgets\access_center.dart                (new)
#     lib\screens\onboarding\usage_access_screen.dart    (replaces existing)
#     android\app\src\main\kotlin\ph\edu\uc\miri\MiriPermissionBridge.kt (new)
#
# Run from the repo root:
#     powershell -ExecutionPolicy Bypass -File .\apply_miri_patch_16d.ps1

$ErrorActionPreference = 'Stop'

$blePath     = 'lib\screens\onboarding\ble_pairing_screen.dart'
$centerPath  = 'lib\core\widgets\access_center.dart'
$stringsPath = 'android\app\src\main\res\values\strings.xml'

foreach ($required in @($blePath, $stringsPath)) {
    if (-not (Test-Path $required)) {
        throw "Not found: $required`nRun this from the repo root."
    }
}
if (-not (Test-Path $centerPath)) {
    throw "Missing prerequisite: $centerPath`nCopy access_center.dart into the repo first."
}

$utf8NoBom = New-Object System.Text.UTF8Encoding($false)
$pending   = @{}   # path -> new text. Written only after every step succeeds.
$skipped   = 0

# =============================================================================
# 1. ble_pairing_screen.dart
# =============================================================================

Write-Host "`n[1/2] ble_pairing_screen.dart" -ForegroundColor Cyan

$bleText = [System.IO.File]::ReadAllText($blePath)

if ($bleText -match 'AccessBridge\.requestBluetooth') {
    Write-Host "  -   already patched, skipping" -ForegroundColor DarkYellow
    $skipped++
} else {

    # --- 1a. import ----------------------------------------------------------

    $oldImport = "import 'package:permission_handler/permission_handler.dart';"
    $importHits = ([regex]::Matches($bleText, [regex]::Escape($oldImport))).Count
    if ($importHits -ne 1) { throw "[import] expected 1 match, found $importHits." }
    $bleText = $bleText.Replace($oldImport, "import '../../core/widgets/access_center.dart';")
    Write-Host "  ok  import swapped to access_center" -ForegroundColor DarkGreen

    # --- 1b. _onStartScan body -----------------------------------------------

    $scanPattern = '(?s)  Future<void> _onStartScan\(\) async \{.*?await ref\.read\(bleStateProvider\.notifier\)\.startScan\(\);\r?\n  \}'
    $scanHits = [regex]::Matches($bleText, $scanPattern)
    if ($scanHits.Count -ne 1) { throw "[_onStartScan] expected 1 match, found $($scanHits.Count)." }
    $oldScanBody = $scanHits[0].Value

    $newScanBody = @'
  Future<void> _onStartScan() async {
    HapticFeedback.lightImpact();

    // MIRI-PERM-01: the OS-version branch lives in AccessBridge so this screen
    // and the Access Center can never disagree about what "granted" means.
    //
    // The old code requested the Android 12 scan/connect grants on every
    // device. Below API 31 those runtime permissions DO NOT EXIST, so they
    // came back not-granted with no dialog ever shown, and this screen refused
    // to scan forever on the CPH2037 and on Louie's handset. The comment that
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

    $beforeScan = $bleText
    $bleText = $bleText.Replace($oldScanBody, $newScanBody)
    if ($bleText -eq $beforeScan) { throw "[_onStartScan] Replace() was a no-op - aborting." }
    Write-Host "  ok  _onStartScan rewritten" -ForegroundColor DarkGreen

    # --- 1c. guards, against code lines only ---------------------------------

    $codeOnly = ($bleText -split "`r?`n" |
        Where-Object { $_.TrimStart() -notlike '//*' }) -join "`n"

    if ($codeOnly -match 'Permission\.bluetooth(Scan|Connect)') {
        $offender = ($codeOnly -split "`n" |
            Select-String 'Permission\.bluetooth' | Select-Object -First 1)
        throw "Live code still references the scan/connect permissions:`n$offender"
    }
    if ($codeOnly -match 'Permission\.locationWhenInUse') {
        throw 'Live code still references Permission.locationWhenInUse.'
    }
    if ($codeOnly -match 'Settings\s*.{0,3}\s*Apps\s*.{0,3}\s*MIRI') {
        throw 'The manual Settings-path snackbar copy is still in live code.'
    }
    if ($bleText -notmatch "import 'package:flutter/services\.dart';") {
        Write-Host "  !!  HapticFeedback needs flutter/services.dart - check imports." -ForegroundColor Yellow
    }
    Write-Host "  ok  guards passed" -ForegroundColor DarkGreen

    $pending[$blePath] = $bleText
}

# =============================================================================
# 2. strings.xml - accessibility service description
# =============================================================================

Write-Host "`n[2/2] strings.xml" -ForegroundColor Cyan

$stringsText = [System.IO.File]::ReadAllText($stringsPath)

# Built from a char code so the em dash cannot be mangled by whatever encoding
# PowerShell decides this .ps1 is in.
$emDash = [char]0x2014
$newDescription =
    "MIRI notices when you switch apps and when the screen has gone " +
    "untouched, so your companion can tell focused work from drifting. " +
    "If you separately turn on content awareness, it also reads the " +
    "title of what you\'re watching in YouTube, TikTok or Chrome " +
    "$emDash nothing more. It never reads what you type, your messages, " +
    "or your passwords."

# The \' is an XML resource escape. An unescaped apostrophe is a hard build
# error in Android string resources, so verify before writing, not after.
if ($newDescription -match "(?<!\\)'") {
    throw '[strings] unescaped apostrophe in the new description.'
}

$newElement = '<string name="accessibility_service_description">' +
              $newDescription + '</string>'

if ($stringsText.Contains($newElement)) {
    Write-Host "  -   already patched, skipping" -ForegroundColor DarkYellow
    $skipped++
} else {
    $descPattern = '(?s)<string name="accessibility_service_description">.*?</string>'
    $descHits = [regex]::Matches($stringsText, $descPattern)
    if ($descHits.Count -ne 1) {
        throw "[strings] expected 1 accessibility_service_description, found $($descHits.Count)."
    }

    $beforeDesc = $stringsText
    $stringsText = $stringsText.Replace($descHits[0].Value, $newElement)
    if ($stringsText -eq $beforeDesc) { throw '[strings] Replace() was a no-op - aborting.' }
    if ($stringsText -match 'interaction telemetry') {
        throw '[strings] the old description is still present.'
    }
    Write-Host "  ok  description rewritten, apostrophe escaped" -ForegroundColor DarkGreen

    $pending[$stringsPath] = $stringsText
}

# =============================================================================
# Commit
# =============================================================================

if ($pending.Count -eq 0) {
    Write-Host "`nNothing to do - both steps were already applied." -ForegroundColor Green
    exit 0
}

$backupDir = ".miri_backup_" + (Get-Date -Format 'yyyyMMdd_HHmmss')
New-Item -ItemType Directory -Path $backupDir -Force | Out-Null

# Snapshot the keys before iterating, and sanity-check each one really is a
# path. This loop is where 16c died.
$targets = @($pending.Keys)
foreach ($target in $targets) {
    if ($target.Length -gt 260 -or $target -match "[`r`n]") {
        throw "Refusing to write: '$($target.Substring(0, [Math]::Min(60, $target.Length)))...' is not a file path."
    }
    $flatName = $target -replace '[\\/]', '__'
    Copy-Item -LiteralPath $target -Destination (Join-Path $backupDir $flatName) -Force
    [System.IO.File]::WriteAllText((Resolve-Path -LiteralPath $target), $pending[$target], $utf8NoBom)
    Write-Host "  wrote $target" -ForegroundColor DarkGreen
}

Write-Host "`nPatch 16d complete - $($pending.Count) written, $skipped already applied." -ForegroundColor Green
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
