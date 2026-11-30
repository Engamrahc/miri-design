# apply_miri_patch_20.ps1
#
# MIRI - Patch 20: permissions live in the Settings tab.
#
#   MIRI-PERM-06  The Access Center existed only in onboarding, which a user
#                 sees once. Every grant it manages can be revoked afterwards,
#                 and on ColorOS the accessibility service is killed by battery
#                 management on its own - the logs return to
#                 "a11y=false skip=never-ran" with nothing on screen saying so.
#                 This puts a live status row in Settings, above Re-calibrate
#                 and Re-categorize, as the one place that can report MIRI has
#                 stopped working and fix it in a tap.
#
# PREREQUISITE - copy this in first:
#     lib\core\widgets\access_section.dart
#
# Run from the repo root:
#     powershell -ExecutionPolicy Bypass -File .\apply_miri_patch_20.ps1

$ErrorActionPreference = 'Stop'

$settingsPath = 'lib\screens\tabs\settings_tab.dart'
$sectionPath  = 'lib\core\widgets\access_section.dart'
$centerPath   = 'lib\core\widgets\access_center.dart'

if (-not (Test-Path $settingsPath)) { throw "Not found: $settingsPath`nRun from the repo root." }
if (-not (Test-Path $sectionPath))  { throw "Missing prerequisite: $sectionPath`nCopy access_section.dart in first." }
if (-not (Test-Path $centerPath))   { throw "Missing prerequisite: $centerPath" }

$text = [System.IO.File]::ReadAllText($settingsPath)

if ($text -match 'AccessSection') {
    Write-Host "Already patched - nothing to do." -ForegroundColor Green
    exit 0
}

# --- import ------------------------------------------------------------------

$anchorImport = "import '../../core/widgets/glass_card.dart';"
$importHits = ([regex]::Matches($text, [regex]::Escape($anchorImport))).Count
if ($importHits -ne 1) { throw "[import] expected 1 glass_card import, found $importHits." }

$text = $text.Replace(
    $anchorImport,
    "import '../../core/widgets/access_section.dart';`n$anchorImport")
Write-Host "  ok  import added" -ForegroundColor DarkGreen

# --- sliver ------------------------------------------------------------------

# Insert before the Re-take audit sliver, so Permissions reads first.
$anchorPattern = '(?m)^(\s*)// Re-take audit\r?\n\s*SliverToBoxAdapter\('
$anchorHits = [regex]::Matches($text, $anchorPattern)
if ($anchorHits.Count -ne 1) {
    throw "[sliver] expected 1 '// Re-take audit' sliver, found $($anchorHits.Count)."
}
$indent = $anchorHits[0].Groups[1].Value

$sliver = @"
$indent// -- Access (MIRI-PERM-06) ------------------------------------------
$indent// Deliberately above Re-calibrate and Re-categorize. Those two are
$indent// navigations the user chooses to make; this one reports whether MIRI
$indent// is functioning at all, and is the only row here that can turn red.
${indent}const SliverToBoxAdapter(
$indent  child: Padding(
$indent    padding: EdgeInsets.symmetric(
$indent      horizontal: AppSpacing.lg,
$indent      vertical: AppSpacing.md,
$indent    ),
$indent    child: AccessSection(),
$indent  ),
$indent),

"@

$text = $text.Insert($anchorHits[0].Index, $sliver)
Write-Host "  ok  sliver inserted above Re-take audit" -ForegroundColor DarkGreen

# --- guards ------------------------------------------------------------------

if ($text -notmatch 'child: AccessSection\(\),') { throw 'Insert did not take - aborting.' }

$reCalibrate = $text.IndexOf('Re-calibrate your profile')
$accessAt    = $text.IndexOf('child: AccessSection(),')
if ($accessAt -lt 0 -or $reCalibrate -lt 0 -or $accessAt -gt $reCalibrate) {
    throw 'Access section did not land above Re-calibrate - aborting.'
}
Write-Host "  ok  ordering verified" -ForegroundColor DarkGreen

# --- commit ------------------------------------------------------------------

$backupDir = ".miri_backup_" + (Get-Date -Format 'yyyyMMdd_HHmmss')
New-Item -ItemType Directory -Path $backupDir -Force | Out-Null
Copy-Item -LiteralPath $settingsPath `
    -Destination (Join-Path $backupDir ($settingsPath -replace '[\\/]', '__')) -Force

[System.IO.File]::WriteAllText(
    (Resolve-Path -LiteralPath $settingsPath),
    $text,
    (New-Object System.Text.UTF8Encoding($false)))

Write-Host "`nPatch 20 applied." -ForegroundColor Green
Write-Host "Backup: $backupDir"
Write-Host ""
Write-Host "Next:" -ForegroundColor Yellow
Write-Host "  flutter analyze"
Write-Host "  flutter run"
Write-Host ""
Write-Host "In the Settings tab you should now see, above Re-calibrate:"
Write-Host "  Permissions MIRI needs        3/5  v"
Write-Host "Tap to expand. Each row's Enable button opens the exact system"
Write-Host "screen. Turn the accessibility service off from Android settings,"
Write-Host "come back, and the row must go red on its own."
