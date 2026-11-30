# apply_pilot_patch.ps1 - MIRI pilot patch (2026-09-19)
# Backs up every file it replaces into .miri_backup_<timestamp>\ (same layout),
# copies the patch in, then shows the Kotlin diffs so you can check that the
# only changes are the PILOT- blocks (those two files were rebuilt from the dump).

$ErrorActionPreference = 'Stop'
$root   = 'C:\Users\Charmagne\ecm'
$zip    = Join-Path $root 'docs\MIRI_pilot_patch_20260919.zip'
$stamp  = Get-Date -Format 'yyyyMMdd_HHmmss'
$backup = Join-Path $root ".miri_backup_$stamp"
$tmp    = Join-Path $env:TEMP "miri_patch_$stamp"

if (-not (Test-Path $zip)) { throw "Patch zip not found: $zip" }
Expand-Archive -Path $zip -DestinationPath $tmp -Force

$files = Get-ChildItem $tmp -Recurse -File | Where-Object { $_.Name -ne 'PATCH_NOTES.md' }
foreach ($f in $files) {
    $rel = $f.FullName.Substring($tmp.Length + 1)
    $dst = Join-Path $root $rel
    if (Test-Path $dst) {
        $bk = Join-Path $backup $rel
        New-Item -ItemType Directory -Force -Path (Split-Path $bk) | Out-Null
        Copy-Item $dst $bk -Force
    }
    New-Item -ItemType Directory -Force -Path (Split-Path $dst) | Out-Null
    Copy-Item $f.FullName $dst -Force
    Write-Host "patched  $rel"
}
Write-Host "`nOriginals backed up to $backup`n"

# Kotlin check: expect ONLY the PILOT-A1 / PILOT-A3 blocks (whitespace ignored).
$kt = 'android\app\src\main\kotlin\ph\edu\uc\miri'
foreach ($name in 'MiriContentExtractor.kt', 'MiriForegroundService.kt') {
    Write-Host "===== diff $name (backup -> patched) ====="
    git diff --no-index -w --stat -- (Join-Path $backup "$kt\$name") (Join-Path $root "$kt\$name")
    git diff --no-index -w -- (Join-Path $backup "$kt\$name") (Join-Path $root "$kt\$name") |
        Select-String -Pattern '^[+-][^+-]' | Select-Object -First 60
}

Remove-Item $tmp -Recurse -Force
Write-Host "`nNext: cd $root; flutter analyze; flutter test; flutter build apk --release"
Write-Host "Undo: Copy-Item '$backup\*' '$root' -Recurse -Force"
