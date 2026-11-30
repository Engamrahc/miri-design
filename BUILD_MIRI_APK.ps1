# BUILD_MIRI_APK.ps1
# Builds the MIRI release APK and puts a copy on your Desktop, ready to upload
# to Google Drive. It does NOT touch the phone (no reinstall), so Accessibility
# and your settings on the defense phone stay as they are.
#
# Run from the project folder:
#   powershell -ExecutionPolicy Bypass -File .\BUILD_MIRI_APK.ps1
param([string]$ProjectRoot = (Get-Location).Path)

if (-not (Test-Path (Join-Path $ProjectRoot 'pubspec.yaml'))) {
  Write-Host "Run this inside the MIRI project folder (the one with pubspec.yaml)." -ForegroundColor Red; exit 1
}
Push-Location $ProjectRoot
try {
  Write-Host "Building the release APK. This takes 2 to 6 minutes the first time..." -ForegroundColor Cyan
  flutter build apk --release
  if ($LASTEXITCODE -ne 0) { Write-Host "Build failed. Copy the red text above and send it." -ForegroundColor Red; exit 1 }

  $apk = Join-Path $ProjectRoot 'build\app\outputs\flutter-apk\app-release.apk'
  if (-not (Test-Path $apk)) { Write-Host "Build finished but the APK was not found at $apk" -ForegroundColor Red; exit 1 }

  $desk = [Environment]::GetFolderPath('Desktop')
  $dest = Join-Path $desk 'MIRI-defense-v5.6.apk'
  Copy-Item -LiteralPath $apk -Destination $dest -Force
  $mb = [math]::Round((Get-Item $dest).Length / 1MB, 1)
  Write-Host ""
  Write-Host "DONE  $dest  ($mb MB)" -ForegroundColor Green
  Write-Host "Next: upload that file to Google Drive, Share > Anyone with the link > Viewer, and post the link in the GC."
  Start-Process explorer.exe "/select,`"$dest`""
} finally {
  Pop-Location
}
