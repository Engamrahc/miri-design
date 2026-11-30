<#
  MIRI-Apply.ps1 - one command to apply a patch zip and verify the build.

  USAGE (from any folder):
    powershell -ExecutionPolicy Bypass -File C:\Users\Charmagne\ecm\docs\MIRI-Apply.ps1 -Zip docs\SOME_PATCH.zip
    powershell -ExecutionPolicy Bypass -File C:\Users\Charmagne\ecm\docs\MIRI-Apply.ps1                 # no patch: just analyze + test + build
    ... -Zip docs\X.zip -Install      # also install the release APK on the plugged-in phone and run the R-1 log check
    ... -SkipBuild                     # analyze + test only (fast)
    ... -Yes                           # don't ask for confirmation before copying files
    ... -Force                         # allow re-applying a zip that was already applied
    ... -AllowUnusual                  # allow files outside lib/test/android/assets (off by default)

  WHAT IT DOES
    1. Refuses to apply the same zip twice (ledger in .miri_backups\applied.txt).
    2. Shows which files will be REPLACED and which are NEW, then asks y/N.
    3. Backs up originals to .miri_backups\<timestamp>\ and writes undo.ps1 there
       (restores replaced files AND deletes the new ones).
    4. Copies files byte-for-byte, then flags: lost BOM, garbled characters (mojibake),
       and prints a whitespace-ignoring diff summary per file.
    5. flutter analyze (lib + test only, so stray folders can't pollute it),
       flutter test, flutter build apk --release. Stops at the first failure.
    6. Optional -Install: adb install + R-1 check (no Gemini/[CTX] lines at launch).
    Everything is logged to docs\logs\miri_<timestamp>.log - paste that one file to Claude.
#>
param(
    [string]$Zip,
    [switch]$Install,
    [switch]$SkipBuild,
    [switch]$Yes,
    [switch]$Force,
    [switch]$AllowUnusual   # FIX 2026-09-20: copy files outside lib/test/android/assets
)

$ErrorActionPreference = 'Stop'
$root    = 'C:\Users\Charmagne\ecm'
$stamp   = Get-Date -Format 'yyyyMMdd_HHmmss'
$bkRoot  = Join-Path $root '.miri_backups'
$logDir  = Join-Path $root 'docs\logs'
$log     = Join-Path $logDir "miri_$stamp.log"
$ledger  = Join-Path $bkRoot 'applied.txt'
$pkg     = 'ph.edu.uc.miri'
$apk     = Join-Path $root 'build\app\outputs\flutter-apk\app-release.apk'

New-Item -ItemType Directory -Force -Path $bkRoot, $logDir | Out-Null
Start-Transcript -Path $log | Out-Null
Set-Location $root

# Runs a native command (flutter, git, adb) without PowerShell 5.1 turning its
# stderr warnings into terminating errors. Returns the exit code.
function Invoke-Native([string]$Label, [string]$Exe, [string[]]$ArgList) {
    Write-Host "`n>>> $Label" -ForegroundColor Cyan
    $prev = $ErrorActionPreference
    $ErrorActionPreference = 'Continue'
    & $Exe @ArgList 2>&1 | ForEach-Object { Write-Host "$_" }
    $code = $LASTEXITCODE
    $ErrorActionPreference = $prev
    return $code
}

function Stop-Run([string]$Msg) {
    Write-Host "`nSTOPPED: $Msg" -ForegroundColor Red
    Write-Host "Log: $log"
    Stop-Transcript | Out-Null
    exit 1
}

function Test-Bom([string]$Path) {
    $b = [IO.File]::ReadAllBytes($Path)
    return ($b.Length -ge 3 -and $b[0] -eq 0xEF -and $b[1] -eq 0xBB -and $b[2] -eq 0xBF)
}

# ─────────────────────────────────────────────────────────────────────────────
# 1-4. APPLY PATCH (only when -Zip is given)
# ─────────────────────────────────────────────────────────────────────────────
if ($Zip) {
    if (-not [IO.Path]::IsPathRooted($Zip)) { $Zip = Join-Path $root $Zip }
    if (-not (Test-Path $Zip)) { Stop-Run "Patch zip not found: $Zip" }

    # Ledger: the same zip (by content hash) is never applied twice by accident.
    $hash = (Get-FileHash $Zip -Algorithm SHA256).Hash
    if ((Test-Path $ledger) -and -not $Force) {
        $hit = Select-String -Path $ledger -Pattern $hash -SimpleMatch | Select-Object -First 1
        if ($hit) { Stop-Run "This zip was already applied ($($hit.Line)). Use -Force to apply it again." }
    }

    # Unzip OUTSIDE ecm so no stray copy can reach flutter analyze or the code dump.
    # FIX 2026-09-20: $env:TEMP can be an 8.3 short path (C:\Users\CHARMA~1\...)
    # while Get-ChildItem returns long paths, so Substring($tmp.Length) cut the
    # relative paths one character early ("2\lib\..."). Unzip under
    # LOCALAPPDATA (long form) and re-read the folder's own FullName so the
    # prefix and the children always use the same spelling.
    $tmp = Join-Path $env:LOCALAPPDATA "miri_patch_$stamp"
    Expand-Archive -Path $Zip -DestinationPath $tmp -Force
    $tmp = (Get-ChildItem -LiteralPath (Split-Path $tmp -Parent) -Directory |
        Where-Object { $_.Name -eq (Split-Path $tmp -Leaf) }).FullName

    # If the zip wraps everything in one top folder, step into it.
    $known = 'lib', 'test', 'android', 'assets', 'ios', 'pubspec.yaml', 'analysis_options.yaml'
    $top = Get-ChildItem $tmp
    if (-not ($top | Where-Object { $known -contains $_.Name }) -and $top.Count -eq 1 -and $top[0].PSIsContainer) {
        $tmp = $top[0].FullName
    }

    # Skip notes/readmes sitting at the zip root; everything else is a project file.
    $files = Get-ChildItem $tmp -Recurse -File | Where-Object {
        -not ($_.DirectoryName -eq $tmp -and $_.Extension -eq '.md')
    }
    if (-not $files) { Stop-Run 'The zip contains no project files.' }

    $plan = foreach ($f in $files) {
        $rel = $f.FullName.Substring($tmp.Length).TrimStart('\')
        $firstPart = $rel.Split('\')[0]
        [pscustomobject]@{
            Rel     = $rel
            Src     = $f.FullName
            Dst     = Join-Path $root $rel
            Exists  = Test-Path (Join-Path $root $rel)
            Unusual = -not ($known -contains $firstPart)
        }
    }

    Write-Host "`nPatch: $Zip" -ForegroundColor Cyan
    foreach ($p in $plan) {
        $tag = if ($p.Exists) { 'REPLACE' } else { 'NEW    ' }
        $warn = if ($p.Unusual) { '   <-- outside lib/test/android/assets, check this' } else { '' }
        Write-Host "  $tag $($p.Rel)$warn"
    }
    # FIX 2026-09-20: an unusual path is now a hard stop (it was only a warning,
    # and a y answer copied the whole patch into ecm\2\ instead of lib\).
    if (($plan | Where-Object Unusual) -and -not $AllowUnusual) {
        Stop-Run 'Some paths are outside lib/test/android/assets (see above). Nothing was copied. Re-run with -AllowUnusual only if that is intended.'
    }
    if (-not $Yes) {
        $ans = Read-Host "`nApply these $($plan.Count) files? (y/N)"
        if ($ans -notmatch '^[yY]') { Stop-Run 'Cancelled, nothing changed.' }
    }

    # Backup originals, then copy byte-for-byte.
    $backup = Join-Path $bkRoot $stamp
    foreach ($p in $plan) {
        if ($p.Exists) {
            $bk = Join-Path $backup $p.Rel
            New-Item -ItemType Directory -Force -Path (Split-Path $bk) | Out-Null
            Copy-Item $p.Dst $bk -Force
        }
    }
    foreach ($p in $plan) {
        New-Item -ItemType Directory -Force -Path (Split-Path $p.Dst) | Out-Null
        Copy-Item $p.Src $p.Dst -Force
    }

    # Undo script that also removes files the patch ADDED.
    $replaced = ($plan | Where-Object Exists     | ForEach-Object { "'$($_.Rel)'" }) -join ",`n  "
    $added    = ($plan | Where-Object { -not $_.Exists } | ForEach-Object { "'$($_.Rel)'" }) -join ",`n  "
    New-Item -ItemType Directory -Force -Path $backup | Out-Null
    @"
# undo.ps1 - restores the files replaced by the patch applied at $stamp
# and deletes the files it added. Run:
#   powershell -ExecutionPolicy Bypass -File "$backup\undo.ps1"
`$root = '$root'
`$bk   = '$backup'
`$replaced = @(
  $replaced
)
`$added = @(
  $added
)
foreach (`$r in `$replaced) { if (`$r) { Copy-Item (Join-Path `$bk `$r) (Join-Path `$root `$r) -Force; Write-Host "restored `$r" } }
foreach (`$a in `$added)    { if (`$a) { Remove-Item (Join-Path `$root `$a) -Force -ErrorAction SilentlyContinue; Write-Host "removed  `$a" } }
"@ | Set-Content -Path (Join-Path $backup 'undo.ps1') -Encoding UTF8

    Add-Content -Path $ledger -Value "$hash|$(Split-Path $Zip -Leaf)|$stamp"

    # Post-copy checks: BOM changes, mojibake, and a diff summary per replaced file.
    Write-Host "`n>>> Post-copy checks" -ForegroundColor Cyan
    $gitOk = [bool](Get-Command git -ErrorAction SilentlyContinue)
    $mojibake = 'Γò|Γö|â€|â•|Ã©|Ã¢|ΓÇ'
    foreach ($p in $plan) {
        $notes = @()
        if ($p.Exists) {
            $bk = Join-Path $backup $p.Rel
            if ((Test-Bom $bk) -and -not (Test-Bom $p.Dst)) { $notes += 'lost BOM (harmless for Dart/Kotlin)' }
        }
        $text = [IO.File]::ReadAllText($p.Dst, [Text.Encoding]::UTF8)
        $bad  = ([regex]::Matches($text, $mojibake)).Count
        if ($bad -gt 0) { $notes += "GARBLED CHARACTERS x$bad - check comments/strings" }
        if ($notes) { Write-Host "  $($p.Rel): $($notes -join '; ')" -ForegroundColor Yellow }

        if ($p.Exists -and $gitOk) {
            $prev = $ErrorActionPreference; $ErrorActionPreference = 'Continue'
            $stat = & git -c core.autocrlf=false -c core.safecrlf=false diff --no-index -w --shortstat -- $bk $p.Dst 2>$null
            $ErrorActionPreference = $prev
            $shown = if ($stat) { "$stat".Trim() } else { 'no changes (whitespace ignored)' }
            Write-Host "  diff $($p.Rel): $shown"
        }
    }
    Write-Host "`nBackup + undo script: $backup\undo.ps1" -ForegroundColor Green
}

# ─────────────────────────────────────────────────────────────────────────────
# 5. VERIFY: analyze (lib + test only), test, release build
# ─────────────────────────────────────────────────────────────────────────────
# --no-fatal-infos: info-level lints (prefer_const, deprecations) don't block;
# warnings and errors do.
if ((Invoke-Native 'flutter analyze lib test' 'flutter' @('analyze', '--no-fatal-infos', 'lib', 'test')) -ne 0) {
    Stop-Run 'flutter analyze reported warnings or errors (see above). Nothing was built.'
}
if ((Invoke-Native 'flutter test' 'flutter' @('test')) -ne 0) {
    Stop-Run 'flutter test failed (see above). Nothing was built.'
}
if ($SkipBuild) {
    Write-Host "`nAnalyze + tests passed. Build skipped (-SkipBuild)." -ForegroundColor Green
    Stop-Transcript | Out-Null; exit 0
}
if ((Invoke-Native 'flutter build apk --release' 'flutter' @('build', 'apk', '--release')) -ne 0 -or -not (Test-Path $apk)) {
    Stop-Run 'Release build failed (see above).'
}
$apkInfo = Get-Item $apk
$apkHash = (Get-FileHash $apk -Algorithm SHA256).Hash.Substring(0, 12)
Write-Host ("`nBUILT: {0}  ({1:N1} MB, sha256 {2}..., {3})" -f $apk, ($apkInfo.Length / 1MB), $apkHash, $apkInfo.LastWriteTime) -ForegroundColor Green

# ─────────────────────────────────────────────────────────────────────────────
# 6. OPTIONAL: install on the plugged-in phone + R-1 launch check
# ─────────────────────────────────────────────────────────────────────────────
if ($Install) {
    if (-not (Get-Command adb -ErrorAction SilentlyContinue)) { Stop-Run 'adb not found on PATH.' }
    $devices = (& adb devices) | Where-Object { $_ -match '\tdevice$' }
    if (-not $devices) { Stop-Run 'No phone connected (adb devices shows none). Plug in + allow USB debugging.' }
    if (@($devices).Count -gt 1) { Stop-Run 'More than one phone connected. Unplug all but one.' }

    if ((Invoke-Native 'adb install -r' 'adb' @('install', '-r', $apk)) -ne 0) {
        Stop-Run 'Install failed. If it says signatures do not match, uninstall MIRI on the phone first (this wipes its local data).'
    }

    # R-1: clear the log, launch MIRI, wait, then read what it printed at startup.
    & adb logcat -c
    & adb shell monkey -p $pkg -c android.intent.category.LAUNCHER 1 | Out-Null
    Write-Host "`nLaunched MIRI. Waiting 25 s for startup logs..." -ForegroundColor Cyan
    Start-Sleep -Seconds 25
    $lines = (& adb logcat -d -s flutter) | Where-Object { $_ -match 'AppCheck|\[CTX\]|ContentEvaluator|Gemini|MLService|AlignmentService' }
    Write-Host "`n>>> R-1 startup lines" -ForegroundColor Cyan
    $lines | ForEach-Object { Write-Host "  $_" }

    $gemini = $lines | Where-Object { $_ -match '\[CTX\]|Gemini' }
    if ($gemini) {
        Write-Host "`nR-1 FAIL: Gemini/[CTX] lines at startup - this is not a clean release build." -ForegroundColor Red
    } else {
        Write-Host "`nR-1 PASS (no Gemini/[CTX] lines). Check the AppCheck line above says playIntegrity." -ForegroundColor Green
    }
}

Write-Host "`nDone. Log: $log" -ForegroundColor Green
Stop-Transcript | Out-Null
