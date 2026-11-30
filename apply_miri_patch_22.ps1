# apply_miri_patch_22.ps1
#
# MIRI - Patch 22: Bluetooth stops pretending to be a settings grant.
#
#   MIRI-PERM-09  The Settings section now lists four grants: usage access,
#                 accessibility, overlay, notifications. Those stay granted
#                 once given, and each has a system screen worth opening.
#
#                 Bluetooth is neither. It is a radio the user toggles daily,
#                 and on this OS the scan permission is location-backed with an
#                 unreliable dialog - so a permanent row with an Enable button
#                 that may do nothing is worse than no row at all. It has been
#                 removed from the section (see the updated access_section.dart)
#                 and the pairing screen now just says the true thing: turn
#                 Bluetooth on. One sentence, one button, straight to the
#                 Bluetooth screen.
#
# PREREQUISITE - copy in the updated file first (Bluetooth row removed):
#     lib\core\widgets\access_section.dart
#
# Run from the repo root:
#     powershell -ExecutionPolicy Bypass -File .\apply_miri_patch_22.ps1

$ErrorActionPreference = 'Stop'

$blePath     = 'lib\screens\onboarding\ble_pairing_screen.dart'
$sectionPath = 'lib\core\widgets\access_section.dart'

foreach ($required in @($blePath, $sectionPath)) {
    if (-not (Test-Path $required)) { throw "Not found: $required`nRun from the repo root." }
}

$sectionText = [System.IO.File]::ReadAllText($sectionPath)
if ($sectionText -match 'label:\s*''Bluetooth''') {
    throw "$sectionPath still lists a Bluetooth row.`nCopy in the updated access_section.dart first."
}

$bleText = [System.IO.File]::ReadAllText($blePath)

if ($bleText -match 'MIRI-PERM-09') {
    Write-Host "Already patched - nothing to do." -ForegroundColor Green
    exit 0
}

# --- replace the whole _onStartScan body -------------------------------------
#
# Ends on the 4-space-indented startScan call, so an 8-space one nested inside
# an earlier branch cannot terminate the match early.

$scanPattern = '(?s)  Future<void> _onStartScan\(\) async \{.*?\r?\n    await ref\.read\(bleStateProvider\.notifier\)\.startScan\(\);\r?\n  \}'
$scanHits = [regex]::Matches($bleText, $scanPattern)
if ($scanHits.Count -ne 1) {
    throw "[_onStartScan] expected 1 match, found $($scanHits.Count)."
}

$newScan = @'
  Future<void> _onStartScan() async {
    HapticFeedback.lightImpact();

    // MIRI-PERM-09: no settings tour for Bluetooth.
    //
    // The permission still has to be requested - below API 31 that is
    // ACCESS_FINE_LOCATION, at 31+ it is BLUETOOTH_SCAN/CONNECT, and
    // AccessBridge owns that branch. But whichever way it fails, the thing a
    // student needs to hear is the same and it is not "open Settings, find
    // MIRI, find Permissions": it is turn Bluetooth on. The button goes
    // straight to the Bluetooth screen, which is where anyone would look for
    // a Bluetooth problem anyway.
    final granted = await AccessBridge.requestBluetooth();
    if (!mounted) return;

    final ready = granted && await AccessBridge.bluetoothAdapterOn();
    if (!mounted) return;

    if (!ready) {
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(
          duration: const Duration(seconds: 5),
          content: const Text('Turn on Bluetooth to find your Buddy.'),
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

$bleText = $bleText.Replace($scanHits[0].Value, $newScan)
if ($bleText -notmatch 'MIRI-PERM-09') { throw '[ble] Replace() was a no-op - aborting.' }
Write-Host "  ok  _onStartScan simplified" -ForegroundColor DarkGreen

# --- drop imports the file no longer uses ------------------------------------

if ($bleText -notmatch 'AccessSectionPage') {
    $sectionImport = "import '../../core/widgets/access_section.dart';"
    if ($bleText.Contains($sectionImport)) {
        $bleText = $bleText.Replace("$sectionImport`n", '')
        $bleText = $bleText.Replace("$sectionImport`r`n", '')
        Write-Host "  ok  unused access_section import removed" -ForegroundColor DarkGreen
    }
}

# --- guards ------------------------------------------------------------------

if ($bleText -notmatch "import '\.\./\.\./core/widgets/access_center\.dart';") {
    throw '[ble] the access_center import is gone but AccessBridge is still needed.'
}
if ($bleText -match 'AccessCenterPage|AccessTile|AccessSectionPage') {
    throw '[ble] a permissions page reference survives - it should be a snackbar now.'
}
$codeOnly = ($bleText -split "`r?`n" |
    Where-Object { $_.TrimStart() -notlike '//*' }) -join "`n"
if ($codeOnly -match 'Permission\.') {
    throw '[ble] a raw permission_handler reference survives in live code.'
}
Write-Host "  ok  guards passed" -ForegroundColor DarkGreen

# --- commit ------------------------------------------------------------------

$backupDir = ".miri_backup_" + (Get-Date -Format 'yyyyMMdd_HHmmss')
New-Item -ItemType Directory -Path $backupDir -Force | Out-Null
Copy-Item -LiteralPath $blePath `
    -Destination (Join-Path $backupDir ($blePath -replace '[\\/]', '__')) -Force

[System.IO.File]::WriteAllText(
    (Resolve-Path -LiteralPath $blePath),
    $bleText,
    (New-Object System.Text.UTF8Encoding($false)))

Write-Host "`nPatch 22 applied." -ForegroundColor Green
Write-Host "Backup: $backupDir"
Write-Host ""
Write-Host "Next:" -ForegroundColor Yellow
Write-Host "  flutter analyze"
Write-Host "  flutter run"
Write-Host ""
Write-Host "Check:"
Write-Host "  1. Settings > Permissions now reads x/4, no Bluetooth row."
Write-Host "  2. Bluetooth OFF, tap Start scan - 'Turn on Bluetooth to find"
Write-Host "     your Buddy.' with a Turn on button that opens the Bluetooth"
Write-Host "     screen."
Write-Host "  3. Bluetooth ON, tap Start scan - it scans."
