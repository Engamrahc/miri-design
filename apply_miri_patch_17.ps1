# apply_miri_patch_17.ps1
#
# MIRI - Patch 17: AccessBridge must survive an unregistered channel.
#
#   MIRI-PERM-03  Every catch in access_center.dart was `on PlatformException`.
#                 If MiriPermissionBridge.register() has not been called in
#                 MainActivity.configureFlutterEngine, the channel does not
#                 exist and Flutter throws MissingPluginException - which is
#                 NOT a PlatformException. It would escape sdkInt(), propagate
#                 out of requestBluetooth(), and take down the pairing screen
#                 on tap instead of degrading.
#
#                 Widened to catch-all. The Access Center then shows every tile
#                 as not-granted rather than crashing, which is the honest
#                 failure mode: without the bridge it genuinely cannot tell.
#
# Run from the repo root:
#     powershell -ExecutionPolicy Bypass -File .\apply_miri_patch_17.ps1

$ErrorActionPreference = 'Stop'

$centerPath = 'lib\core\widgets\access_center.dart'
if (-not (Test-Path $centerPath)) {
    throw "Not found: $centerPath`nRun this from the repo root."
}

$centerText = [System.IO.File]::ReadAllText($centerPath)

if ($centerText -notmatch 'on PlatformException') {
    Write-Host "Already patched - nothing to do." -ForegroundColor Green
    exit 0
}

$hits = ([regex]::Matches($centerText, 'on PlatformException \{')).Count
if ($hits -ne 3) {
    throw "Expected 3 'on PlatformException {' blocks (sdkInt, nativeStatus, _open), found $hits."
}

$before = $centerText
$centerText = $centerText -replace 'on PlatformException \{', 'catch (_) {'
if ($centerText -eq $before) { throw 'Replace was a no-op - aborting.' }

# `catch (_)` swallows the type, so the import is only still needed for
# MethodChannel itself. Confirm it is, rather than removing it blindly.
if ($centerText -notmatch "import 'package:flutter/services\.dart';") {
    throw 'services.dart import is missing - MethodChannel will not resolve.'
}
if ($centerText -match 'PlatformException') {
    throw 'A PlatformException reference survives - check it by hand.'
}

$backupDir = ".miri_backup_" + (Get-Date -Format 'yyyyMMdd_HHmmss')
New-Item -ItemType Directory -Path $backupDir -Force | Out-Null
Copy-Item -LiteralPath $centerPath `
    -Destination (Join-Path $backupDir ($centerPath -replace '[\\/]', '__')) -Force

[System.IO.File]::WriteAllText(
    (Resolve-Path -LiteralPath $centerPath),
    $centerText,
    (New-Object System.Text.UTF8Encoding($false)))

Write-Host "Patch 17 applied - 3 catch blocks widened." -ForegroundColor Green
Write-Host "Backup: $backupDir"
