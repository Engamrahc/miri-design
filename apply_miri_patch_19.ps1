# apply_miri_patch_19.ps1
#
# MIRI - Patch 19: the permission was never declared, and the tile now
#                  redirects like the others.
#
#   MIRI-PERM-05  THE ROOT CAUSE. The runtime log repeats:
#                     D/permissions_handler: No permissions found in manifest for: []5
#                 Index 5 is locationWhenInUse. "No permissions found in
#                 manifest" means ACCESS_FINE_LOCATION is not declared in
#                 AndroidManifest.xml. An undeclared permission can never be
#                 requested: Android returns denied immediately, with no
#                 dialog, permanently. No Dart change can fix that - the
#                 SDK-version branch in patch 16d was necessary but not
#                 sufficient. This adds the declarations.
#
#   MIRI-PERM-04  Behaviour change requested: tapping Allow Bluetooth now
#                 redirects to MIRI's permission page whenever the grant does
#                 not land, exactly as the usage-access and overlay tiles do.
#                 No snackbar dead ends, no "find it yourself" instructions.
#
# Run from the repo root:
#     powershell -ExecutionPolicy Bypass -File .\apply_miri_patch_19.ps1

$ErrorActionPreference = 'Stop'

$manifestPath = 'android\app\src\main\AndroidManifest.xml'
$centerPath   = 'lib\core\widgets\access_center.dart'
$blePath      = 'lib\screens\onboarding\ble_pairing_screen.dart'

foreach ($required in @($manifestPath, $centerPath, $blePath)) {
    if (-not (Test-Path $required)) { throw "Not found: $required`nRun from the repo root." }
}

$utf8NoBom = New-Object System.Text.UTF8Encoding($false)
$pending   = @{}

# =============================================================================
# 1. AndroidManifest.xml - declare what was never declared
# =============================================================================

Write-Host "`n[1/3] AndroidManifest.xml" -ForegroundColor Cyan

$manifestText = [System.IO.File]::ReadAllText($manifestPath)

# Ordered so the block reads sensibly. maxSdkVersion on the legacy entries
# keeps Play Console from flagging permissions the app no longer needs on 12+.
$wanted = [ordered]@{
    'android.permission.BLUETOOTH_SCAN' =
        '    <uses-permission android:name="android.permission.BLUETOOTH_SCAN" android:usesPermissionFlags="neverForLocation" />'
    'android.permission.BLUETOOTH_CONNECT' =
        '    <uses-permission android:name="android.permission.BLUETOOTH_CONNECT" />'
    'android.permission.BLUETOOTH' =
        '    <uses-permission android:name="android.permission.BLUETOOTH" android:maxSdkVersion="30" />'
    'android.permission.BLUETOOTH_ADMIN' =
        '    <uses-permission android:name="android.permission.BLUETOOTH_ADMIN" android:maxSdkVersion="30" />'
    'android.permission.ACCESS_FINE_LOCATION' =
        '    <uses-permission android:name="android.permission.ACCESS_FINE_LOCATION" android:maxSdkVersion="30" />'
    'android.permission.ACCESS_COARSE_LOCATION' =
        '    <uses-permission android:name="android.permission.ACCESS_COARSE_LOCATION" android:maxSdkVersion="30" />'
}

$toAdd = @()
foreach ($name in $wanted.Keys) {
    # Match the exact attribute so ACCESS_FINE_LOCATION does not satisfy
    # a check for ACCESS_COARSE_LOCATION, and BLUETOOTH does not satisfy
    # BLUETOOTH_SCAN.
    if ($manifestText -notmatch [regex]::Escape('android:name="' + $name + '"')) {
        $toAdd += $wanted[$name]
        Write-Host "  +   $name" -ForegroundColor DarkGreen
    } else {
        Write-Host "  -   $name already declared" -ForegroundColor DarkYellow
    }
}

if ($toAdd.Count -eq 0) {
    Write-Host "  nothing to add" -ForegroundColor DarkYellow
} else {
    $openTag = [regex]::Match($manifestText, '<manifest[^>]*>')
    if (-not $openTag.Success) { throw '[manifest] could not find the <manifest> opening tag.' }

    $block = "`n" + ($toAdd -join "`n") +
             "`n    <!-- MIRI-PERM-05: BLE scanning is gated on ACCESS_FINE_LOCATION" +
             "`n         at API 30 and below, and on BLUETOOTH_SCAN/CONNECT at 31+." +
             "`n         These were undeclared, so permission_handler logged" +
             "`n         'No permissions found in manifest' and the OS denied" +
             "`n         instantly without ever showing a dialog. -->"

    $manifestText = $manifestText.Insert($openTag.Index + $openTag.Length, $block)
    $pending[$manifestPath] = $manifestText
}

# =============================================================================
# 2. access_center.dart - Bluetooth tile redirects like the others
# =============================================================================

Write-Host "`n[2/3] access_center.dart" -ForegroundColor Cyan

$centerText = [System.IO.File]::ReadAllText($centerPath)

$oldGate = @'
              // Only send them to Settings when the OS will genuinely never
              // ask again. A first refusal just means ask again later.
              if (!granted && await AccessBridge.bluetoothPermanentlyDenied()) {
                await AccessBridge.openAppSettings();
              }
'@
$newGate = @'
              // MIRI-PERM-04: if the grant did not land - refused, or no
              // dialog could be shown at all - go straight to MIRI's
              // permission page, the same redirect the usage-access and
              // overlay tiles perform. A tile that does nothing when tapped
              // is worse than one that asks for a second step.
              if (!granted) {
                await AccessBridge.openAppSettings();
              }
'@

if ($centerText.Contains('MIRI-PERM-04')) {
    Write-Host "  -   already patched, skipping" -ForegroundColor DarkYellow
} else {
    $normalised = $oldGate -replace "`r`n", "`n"
    if (-not $centerText.Contains($normalised)) {
        # Fall back to a line-ending-agnostic regex.
        $pattern = '(?s)\s*// Only send them to Settings.*?\n(\s*)\}\n'
        $hit = [regex]::Match($centerText, $pattern)
        if (-not $hit.Success) { throw '[access_center] could not locate the Bluetooth gate block.' }
        $centerText = $centerText.Replace($hit.Value, "`n" + $newGate + "`n")
    } else {
        $centerText = $centerText.Replace($normalised, $newGate)
    }
    Write-Host "  ok  Bluetooth tile now redirects on any failure" -ForegroundColor DarkGreen
    $pending[$centerPath] = $centerText
}

# =============================================================================
# 3. ble_pairing_screen.dart - same redirect, no snackbar dead end
# =============================================================================

Write-Host "`n[3/3] ble_pairing_screen.dart" -ForegroundColor Cyan

$bleText = [System.IO.File]::ReadAllText($blePath)

if ($bleText.Contains('MIRI-PERM-04')) {
    Write-Host "  -   already patched, skipping" -ForegroundColor DarkYellow
} else {
    # From `if (!granted) {` to its closing brace. The inner
    # `if (!mounted) return;` does not match `\n      return;`.
    $blockPattern = '(?s)    if \(!granted\) \{.*?\r?\n      return;\r?\n    \}'
    $blockHits = [regex]::Matches($bleText, $blockPattern)
    if ($blockHits.Count -ne 1) {
        throw "[ble] expected 1 !granted block, found $($blockHits.Count)."
    }

    $newBlock = @'
    if (!granted) {
      if (!mounted) return;

      // MIRI-PERM-04: no dead ends. Whether the student refused or the OS
      // never offered a dialog, the recovery is the same - open MIRI's
      // permission page directly, the way the Access Center tiles do.
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(
          duration: Duration(seconds: 5),
          content: Text(
            'Opening settings. Allow the Location or Nearby devices '
            'permission so MIRI can find your Buddy.',
          ),
        ),
      );
      await AccessBridge.openAppSettings();
      return;
    }
'@

    $bleText = $bleText.Replace($blockHits[0].Value, $newBlock)
    if ($bleText -notmatch 'MIRI-PERM-04') { throw '[ble] Replace() was a no-op - aborting.' }
    Write-Host "  ok  snackbar replaced with a settings redirect" -ForegroundColor DarkGreen
    $pending[$blePath] = $bleText
}

# =============================================================================
# Commit
# =============================================================================

if ($pending.Count -eq 0) {
    Write-Host "`nNothing to do - already applied." -ForegroundColor Green
    exit 0
}

$backupDir = ".miri_backup_" + (Get-Date -Format 'yyyyMMdd_HHmmss')
New-Item -ItemType Directory -Path $backupDir -Force | Out-Null

foreach ($target in @($pending.Keys)) {
    if ($target.Length -gt 260 -or $target -match "[`r`n]") {
        throw 'Refusing to write: target is not a file path.'
    }
    Copy-Item -LiteralPath $target `
        -Destination (Join-Path $backupDir ($target -replace '[\\/]', '__')) -Force
    [System.IO.File]::WriteAllText((Resolve-Path -LiteralPath $target), $pending[$target], $utf8NoBom)
    Write-Host "  wrote $target" -ForegroundColor DarkGreen
}

Write-Host "`nPatch 19 complete - $($pending.Count) files written." -ForegroundColor Green
Write-Host "Backup: $backupDir"
Write-Host ""
Write-Host "IMPORTANT - manifest changes need a full reinstall, not hot reload:" -ForegroundColor Yellow
Write-Host "  flutter clean"
Write-Host "  flutter pub get"
Write-Host "  flutter run"
Write-Host ""
Write-Host "Then watch logcat. The line"
Write-Host "  D/permissions_handler: No permissions found in manifest for: []5"
Write-Host "must be GONE. If it is still there, the manifest edit did not take"
Write-Host "effect and the dialog will still never appear."
