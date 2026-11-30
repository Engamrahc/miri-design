# apply_miri_patch_18.ps1
#
# MIRI - Patch 18: fix the MIRI-LOG-01 shim that will not compile.
#
# WHAT PATCH 15 GOT WRONG
# It appended an identical `private object Log` to both MiriAccessibilityService.kt
# and MiriContentExtractor.kt, on the assumption that top-level `private` scopes a
# declaration to its file completely. It does not: Kotlin still registers private
# top-level declarations in the PACKAGE namespace for redeclaration checking, so
# two files in ph.edu.uc.miri both declaring `object Log` collide. K2 reports
# "Redeclaration: object Log" in one file and then denies the other file access
# to the object it declared itself - which is the wall of
# "Cannot access 'object Log': it is private in file" errors.
#
# THE FIX
# Delete both per-file shims and declare ONE `internal object Log` in
# MiriLogging.kt. Same package, so every call site in both files resolves to it
# with no import and no call-site changes. Files that still `import android.util.Log`
# (MainActivity, MiriOverlayService) are unaffected - an explicit import outranks
# a package-level declaration.
#
# Run from the repo root:
#     powershell -ExecutionPolicy Bypass -File .\apply_miri_patch_18.ps1

$ErrorActionPreference = 'Stop'

$a11yPath      = 'android\app\src\main\kotlin\ph\edu\uc\miri\MiriAccessibilityService.kt'
$extractorPath = 'android\app\src\main\kotlin\ph\edu\uc\miri\MiriContentExtractor.kt'
$loggingPath   = 'android\app\src\main\kotlin\ph\edu\uc\miri\MiriLogging.kt'

foreach ($required in @($a11yPath, $extractorPath, $loggingPath)) {
    if (-not (Test-Path $required)) {
        throw "Not found: $required`nRun this from the repo root. Patch 15 must have been applied."
    }
}

$utf8NoBom = New-Object System.Text.UTF8Encoding($false)
$pending   = @{}

# The trailing shim block appended by patch 15, from its banner to end of file.
$shimPattern = '(?s)\s*// -- MIRI-LOG-01 -+\r?\n.*\z'

# =============================================================================
# 1. Strip the per-file shims
# =============================================================================

Write-Host "`n[1/2] removing the colliding shims" -ForegroundColor Cyan

foreach ($entry in @(
    @{ Name = 'MiriAccessibilityService'; Path = $a11yPath },
    @{ Name = 'MiriContentExtractor';     Path = $extractorPath }
)) {
    $text = [System.IO.File]::ReadAllText($entry.Path)

    if ($text -notmatch 'private object Log') {
        Write-Host "  -   $($entry.Name): no shim present, skipping" -ForegroundColor DarkYellow
        continue
    }

    $hits = [regex]::Matches($text, $shimPattern)
    if ($hits.Count -ne 1) {
        throw "[$($entry.Name)] expected 1 trailing shim block, found $($hits.Count). Remove it by hand."
    }

    $before = $text
    $text = $text.Replace($hits[0].Value, "`n")
    if ($text -eq $before) { throw "[$($entry.Name)] Replace() was a no-op - aborting." }

    if ($text -match 'private object Log') {
        throw "[$($entry.Name)] a private object Log survives after the strip."
    }
    # The import must stay gone - that is what routes call sites to the shared object.
    if ($text -match 'import android\.util\.Log') {
        throw "[$($entry.Name)] android.util.Log is imported again; the shared object would be shadowed."
    }

    Write-Host "  ok  $($entry.Name): shim removed" -ForegroundColor DarkGreen
    $pending[$entry.Path] = $text
}

# =============================================================================
# 2. Declare the shared object in MiriLogging.kt
# =============================================================================

Write-Host "`n[2/2] MiriLogging.kt" -ForegroundColor Cyan

$loggingText = [System.IO.File]::ReadAllText($loggingPath)

if ($loggingText -match 'internal object Log') {
    Write-Host "  -   shared Log object already present, skipping" -ForegroundColor DarkYellow
} else {
    $sharedLog = @'


/**
 * MIRI-LOG-01 - the single logging entry point for MIRI's Kotlin layer.
 *
 * Named `Log` on purpose. Files that drop `import android.util.Log` resolve
 * every existing Log.i / Log.v / Log.w call site to this object instead, with
 * no call-site edits and no import. Files that keep the android import are
 * untouched, because an explicit import outranks a package-level declaration.
 *
 * Patch 15 tried this as a `private object Log` in each file. That does not
 * compile: top-level `private` does not remove a declaration from the package
 * namespace, so two files declaring it in ph.edu.uc.miri is a redeclaration.
 * One shared internal object is the version that works.
 *
 * Warnings and errors are gated too. The whole point is that a release build
 * emits nothing: MiriSurface logged every foreground package and MiriContent
 * logged every extraction, which on a privacy-first thesis meant anyone
 * running `adb logcat` during the demo saw a live browsing trail.
 */
internal object Log {

    fun v(tag: String, msg: String) {
        if (MiriLogging.verbose) android.util.Log.v(tag, msg)
    }

    fun d(tag: String, msg: String) {
        if (MiriLogging.verbose) android.util.Log.d(tag, msg)
    }

    fun i(tag: String, msg: String) {
        if (MiriLogging.verbose) android.util.Log.i(tag, msg)
    }

    fun w(tag: String, msg: String) {
        if (MiriLogging.verbose) android.util.Log.w(tag, msg)
    }

    fun w(tag: String, msg: String, tr: Throwable) {
        if (MiriLogging.verbose) android.util.Log.w(tag, msg, tr)
    }

    fun e(tag: String, msg: String) {
        if (MiriLogging.verbose) android.util.Log.e(tag, msg)
    }

    fun e(tag: String, msg: String, tr: Throwable) {
        if (MiriLogging.verbose) android.util.Log.e(tag, msg, tr)
    }
}
'@

    $loggingText = $loggingText.TrimEnd() + "`n" + $sharedLog
    Write-Host "  ok  shared internal object Log added" -ForegroundColor DarkGreen
    $pending[$loggingPath] = $loggingText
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
        throw "Refusing to write: target is not a file path."
    }
    $flatName = $target -replace '[\\/]', '__'
    Copy-Item -LiteralPath $target -Destination (Join-Path $backupDir $flatName) -Force
    [System.IO.File]::WriteAllText((Resolve-Path -LiteralPath $target), $pending[$target], $utf8NoBom)
    Write-Host "  wrote $target" -ForegroundColor DarkGreen
}

Write-Host "`nPatch 18 complete - $($pending.Count) files written." -ForegroundColor Green
Write-Host "Backup: $backupDir"
Write-Host ""
Write-Host "Next:" -ForegroundColor Yellow
Write-Host "  flutter run"
Write-Host ""
Write-Host "If the Kotlin compiler still objects, the daemon may be holding stale"
Write-Host "output. Clear it with:  flutter clean; flutter pub get; flutter run"
