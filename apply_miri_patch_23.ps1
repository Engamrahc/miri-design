# apply_miri_patch_23.ps1
#
# MIRI - Patch 23: declare the Android 12+ Bluetooth permissions.
#
#   MIRI-PERM-10  The runtime log now reads:
#                     D/permissions_handler: No permissions found in manifest for: []28
#                     D/permissions_handler: No permissions found in manifest for: []30
#                 28 is bluetoothScan, 30 is bluetoothConnect. Neither is
#                 declared, so Android denies both instantly with no dialog -
#                 the same failure as before, one permission over.
#
#                 NOTE ON A WRONG ASSUMPTION. Earlier work here assumed this
#                 device was Android 11 (SDK 30), because the log requested
#                 index 5 (locationWhenInUse). That was an artefact: the
#                 permissions channel was not registered, sdkInt() threw,
#                 defaulted to 0, and took the pre-31 branch. With the bridge
#                 registered it reports 31+, and the real gate is
#                 BLUETOOTH_SCAN / BLUETOOTH_CONNECT. ACCESS_FINE_LOCATION was
#                 never the blocker on this handset.
#
# Run from the repo root:
#     powershell -ExecutionPolicy Bypass -File .\apply_miri_patch_23.ps1

$ErrorActionPreference = 'Stop'

$manifestPath = 'android\app\src\main\AndroidManifest.xml'
if (-not (Test-Path $manifestPath)) { throw "Not found: $manifestPath`nRun from the repo root." }

$manifestText = [System.IO.File]::ReadAllText($manifestPath)

# --- report what is actually there -------------------------------------------

Write-Host "`nDeclared permissions:" -ForegroundColor Cyan
$declared = [regex]::Matches($manifestText, 'android:name="android\.permission\.([A-Z_]+)"')
if ($declared.Count -eq 0) {
    Write-Host "  (none found - is this the right manifest?)" -ForegroundColor Yellow
} else {
    foreach ($d in $declared) { Write-Host "  $($d.Groups[1].Value)" }
}

# --- what Android 12+ BLE scanning needs -------------------------------------

$wanted = [ordered]@{
    'BLUETOOTH_SCAN' =
        '    <uses-permission android:name="android.permission.BLUETOOTH_SCAN" android:usesPermissionFlags="neverForLocation" />'
    'BLUETOOTH_CONNECT' =
        '    <uses-permission android:name="android.permission.BLUETOOTH_CONNECT" />'
    'BLUETOOTH' =
        '    <uses-permission android:name="android.permission.BLUETOOTH" android:maxSdkVersion="30" />'
    'BLUETOOTH_ADMIN' =
        '    <uses-permission android:name="android.permission.BLUETOOTH_ADMIN" android:maxSdkVersion="30" />'
    'ACCESS_FINE_LOCATION' =
        '    <uses-permission android:name="android.permission.ACCESS_FINE_LOCATION" android:maxSdkVersion="30" />'
}

Write-Host "`nChecking:" -ForegroundColor Cyan
$toAdd = @()
foreach ($name in $wanted.Keys) {
    $needle = 'android:name="android.permission.' + $name + '"'
    if ($manifestText.Contains($needle)) {
        Write-Host "  ok  $name already declared" -ForegroundColor DarkYellow
    } else {
        $toAdd += $wanted[$name]
        Write-Host "  +   $name MISSING - will add" -ForegroundColor DarkGreen
    }
}

if ($toAdd.Count -eq 0) {
    Write-Host "`nAll five already declared." -ForegroundColor Green
    Write-Host "If the scan still fails, the running APK is stale - the manifest"
    Write-Host "is baked in at build time and survives a hot restart. Do:"
    Write-Host "  flutter clean; flutter pub get; flutter run"
    exit 0
}

# --- insert ------------------------------------------------------------------

$openTag = [regex]::Match($manifestText, '<manifest[^>]*>')
if (-not $openTag.Success) { throw '[manifest] could not find the <manifest> opening tag.' }

$block = "`n" + ($toAdd -join "`n") +
         "`n    <!-- MIRI-PERM-10: BLE scanning is gated on BLUETOOTH_SCAN +" +
         "`n         BLUETOOTH_CONNECT at API 31+, and on ACCESS_FINE_LOCATION at" +
         "`n         30 and below. Undeclared permissions are denied instantly" +
         "`n         with no dialog, which is what permissions_handler was" +
         "`n         reporting as 'No permissions found in manifest for: []28'." +
         "`n         neverForLocation tells Android 12+ that MIRI does not derive" +
         "`n         location from BLE, so no location grant is required. -->"

$manifestText = $manifestText.Insert($openTag.Index + $openTag.Length, $block)

foreach ($name in @('BLUETOOTH_SCAN', 'BLUETOOTH_CONNECT')) {
    if (-not $manifestText.Contains('android:name="android.permission.' + $name + '"')) {
        throw "[manifest] $name still missing after insert - aborting."
    }
}

# --- commit ------------------------------------------------------------------

$backupDir = ".miri_backup_" + (Get-Date -Format 'yyyyMMdd_HHmmss')
New-Item -ItemType Directory -Path $backupDir -Force | Out-Null
Copy-Item -LiteralPath $manifestPath `
    -Destination (Join-Path $backupDir ($manifestPath -replace '[\\/]', '__')) -Force

[System.IO.File]::WriteAllText(
    (Resolve-Path -LiteralPath $manifestPath),
    $manifestText,
    (New-Object System.Text.UTF8Encoding($false)))

Write-Host "`nPatch 23 applied - $($toAdd.Count) permissions added." -ForegroundColor Green
Write-Host "Backup: $backupDir"
Write-Host ""
Write-Host "MANIFEST CHANGES NEED A FULL REBUILD:" -ForegroundColor Yellow
Write-Host "  flutter clean"
Write-Host "  flutter pub get"
Write-Host "  flutter run"
Write-Host ""
Write-Host "Then tap Start scan. Expect a 'Nearby devices' dialog. In logcat:"
Write-Host "  'No permissions found in manifest for: []28' must be GONE."
