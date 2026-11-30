# apply_miri_patch_15.ps1
#
# MIRI - Patch 15: the four defense-blocking fixes.
#
#   1. MIRI-PERF-02  extraction moved off the main thread (+ STATE_FLOOR 1500 ms)
#   2. MIRI-FACE-02  nudge emotion derived from the status, not hardcoded
#   3. MIRI-ISO-04   audit doc id bucketed to 3 min to match _auditInterval
#   4. MIRI-LOG-01   Kotlin Log.i/v/w silenced in release builds
#
# Run from the repo root (C:\Users\Charmagne\ecm):
#     powershell -ExecutionPolicy Bypass -File .\apply_miri_patch_15.ps1
#
# Every edit asserts EXACTLY ONE match before writing. If any anchor has moved,
# the script stops and NOTHING is written - it never half-applies.

$ErrorActionPreference = 'Stop'

# --- paths -------------------------------------------------------------------

$A11Y      = 'android\app\src\main\kotlin\ph\edu\uc\miri\MiriAccessibilityService.kt'
$EXTRACTOR = 'android\app\src\main\kotlin\ph\edu\uc\miri\MiriContentExtractor.kt'
$ALIGN     = 'lib\services\alignment_service.dart'

foreach ($p in @($A11Y, $EXTRACTOR, $ALIGN)) {
    if (-not (Test-Path $p)) {
        throw "Not found: $p`nRun this from the repo root."
    }
}

# --- helpers -----------------------------------------------------------------

$script:Docs  = @{}   # path -> in-memory text
$script:Edits = 0

function Load-Doc([string]$path) {
    if (-not $script:Docs.ContainsKey($path)) {
        $script:Docs[$path] = [System.IO.File]::ReadAllText($path)
    }
}

function Edit-Once([string]$path, [string]$old, [string]$new, [string]$label) {
    Load-Doc $path
    $text  = $script:Docs[$path]
    $count = ([regex]::Matches($text, [regex]::Escape($old))).Count
    if ($count -ne 1) {
        throw "[$label] expected 1 match in $path, found $count.`nAnchor:`n$old"
    }
    $script:Docs[$path] = $text.Replace($old, $new)
    $script:Edits++
    Write-Host "  ok  $label" -ForegroundColor DarkGreen
}

function Edit-All([string]$path, [string]$old, [string]$new, [int]$expect, [string]$label) {
    Load-Doc $path
    $text  = $script:Docs[$path]
    $count = ([regex]::Matches($text, [regex]::Escape($old))).Count
    if ($count -ne $expect) {
        throw "[$label] expected $expect matches in $path, found $count.`nAnchor:`n$old"
    }
    $script:Docs[$path] = $text.Replace($old, $new)
    $script:Edits += $expect
    Write-Host "  ok  $label ($expect sites)" -ForegroundColor DarkGreen
}

function Append-Doc([string]$path, [string]$text, [string]$label) {
    Load-Doc $path
    $script:Docs[$path] = $script:Docs[$path] + $text
    $script:Edits++
    Write-Host "  ok  $label" -ForegroundColor DarkGreen
}

# =============================================================================
# 1. MIRI-PERF-02 - extraction off the main thread
# =============================================================================

Write-Host "`n[1/4] MIRI-PERF-02 - extraction off the main thread" -ForegroundColor Cyan

Edit-Once $A11Y `
    'import java.util.concurrent.ConcurrentHashMap' `
@'
import java.util.concurrent.ConcurrentHashMap
import java.util.concurrent.ExecutorService
import java.util.concurrent.Executors
import java.util.concurrent.atomic.AtomicBoolean
'@ `
    'a11y: concurrency imports'

Edit-Once $A11Y `
    '    // -- MIRI-DIAG-01 --------------------------------------------------------' `
@'
    // -- MIRI-PERF-02 --------------------------------------------------------
    // A full extraction is 433-658 ms of AccessibilityNodeInfo traversal
    // (fastRecords + a 500-node BFS). onAccessibilityEvent runs on the PROCESS
    // MAIN THREAD - the same thread that services every Flutter MethodChannel
    // call - so running it inline stalled getAmbientContext, getUsageEvents and
    // getContentSignal behind it. That is the "UI freezes when the class shifts
    // to Distracted" report: nothing was frozen, the classifier was starved.
    //
    // AccessibilityNodeInfo reads are safe off the main thread. One worker, one
    // job at a time: a second signal arriving mid-walk is dropped rather than
    // queued, because a stale extraction is worth less than a fast one.
    private val extractorExecutor: ExecutorService =
        Executors.newSingleThreadExecutor { r -> Thread(r, "miri-ctx") }

    private val extracting = AtomicBoolean(false)

    private fun dispatchExtraction(pkgName: String, reason: String) {
        if (!extracting.compareAndSet(false, true)) return
        val service = this
        try {
            extractorExecutor.execute {
                try {
                    MiriContentExtractor.onWindowSignal(service, pkgName, reason)
                } catch (e: Exception) {
                    Log.w("MiriA11y", "extraction failed off-thread: " + e.message)
                } finally {
                    extracting.set(false)
                }
            }
        } catch (e: Exception) {
            // Executor already shut down (service tearing down). Release the latch.
            extracting.set(false)
        }
    }

    // -- MIRI-DIAG-01 --------------------------------------------------------
'@ `
    'a11y: executor + dispatchExtraction()'

Edit-Once $A11Y `
    'MiriContentExtractor.onWindowSignal(this, pkgName, "state")' `
    'dispatchExtraction(pkgName, "state")' `
    'a11y: state call site'

Edit-Once $A11Y `
    'MiriContentExtractor.onWindowSignal(this, pkgName, "content")' `
    'dispatchExtraction(pkgName, "content")' `
    'a11y: content call site'

Edit-Once $A11Y `
    'MiriContentExtractor.onWindowSignal(this, pkgName, "scroll")' `
    'dispatchExtraction(pkgName, "scroll")' `
    'a11y: scroll call site'

Edit-Once $A11Y `
    '        super.onDestroy()' `
@'
        extractorExecutor.shutdownNow()
        super.onDestroy()
'@ `
    'a11y: executor shutdown'

# The 400 ms floor was tuned when extraction was inline and therefore
# self-limiting. Off-thread it is not, so the floor has to do the work.
Edit-Once $EXTRACTOR `
    '    private const val STATE_FLOOR_MS  = 400L' `
    '    private const val STATE_FLOOR_MS  = 1500L' `
    'extractor: STATE_FLOOR_MS 400 -> 1500'

# =============================================================================
# 2. MIRI-FACE-02 - nudge emotion derived from the status
# =============================================================================

Write-Host "`n[2/4] MIRI-FACE-02 - nudge emotion" -ForegroundColor Cyan

Edit-Once $ALIGN `
    "import '../models/alignment_record.dart';" `
@"
import '../core/miri_face.dart';
import '../models/alignment_record.dart';
"@ `
    'align: MiriFace import'

Edit-Once $ALIGN `
    '      final shown = await MiriNudge.show(' `
@'
      // MIRI-FACE-02: 'concerned' is the LEGACY six-state name, and
      // MiriFaceView.State.from() maps it to AT_RISK (amber). A Distracted
      // verdict was therefore drawing the At-Risk face and colour while the
      // copy read "you're getting distracted" - the buddy/ESP32 desync Louie
      // reported. Derive the face from the status the audit actually produced.
      final face = record.status == AlignmentStatus.distracted
          ? MiriFace.distracted
          : MiriFace.atRisk;

      final shown = await MiriNudge.show(
'@ `
    'align: derive MiriFace from status'

Edit-Once $ALIGN `
    "        emotion: 'concerned'," `
    '        emotion: face.id,' `
    'align: pass face.id to the bubble'

# =============================================================================
# 3. MIRI-ISO-04 - audit doc id bucket matches the audit interval
# =============================================================================

Write-Host "`n[3/4] MIRI-ISO-04 - audit doc id bucket" -ForegroundColor Cyan

Edit-Once $ALIGN `
    '    final bucket = (dt.minute ~/ 10) * 10;' `
@'
    // MIRI-ISO-04: the bucket MUST match _auditInterval. It was 10 min while
    // the loop ran every 3, so two of every three audits merge-wrote onto the
    // previous one and were silently lost - starving the Reflect tab's band
    // statistics and both honesty gates (minPerBand 4, minScoredForPattern 8).
    final bucket = (dt.minute ~/ 3) * 3;
'@ `
    'align: bucket 10 -> 3 min'

Edit-Once $ALIGN `
    '  /// Such records MUST NEVER be written. Doc ids are bucketed to 10 minutes' `
    '  /// Such records MUST NEVER be written. Doc ids are bucketed to 3 minutes' `
    'align: ISO-01 comment now says 3 minutes'

# =============================================================================
# 4. MIRI-LOG-01 - Kotlin logs silent in release
# =============================================================================

Write-Host "`n[4/4] MIRI-LOG-01 - release log gating" -ForegroundColor Cyan

$loggingPath = 'android\app\src\main\kotlin\ph\edu\uc\miri\MiriLogging.kt'
$loggingSrc = @'
package ph.edu.uc.miri

import android.content.Context
import android.content.pm.ApplicationInfo

/**
 * MIRI-LOG-01 - one switch for every Kotlin log line MIRI emits.
 *
 * WHY THIS EXISTS
 * MiriSurface logged every foreground package and MiriContent logged every
 * extraction, at Log.i, unconditionally. On a privacy-first thesis, anyone
 * running `adb logcat` during the demo saw a live browsing trail. Dart is
 * already safe (debugPrint compiles out in release); Kotlin was not.
 *
 * Derived from the manifest debuggable flag rather than BuildConfig, because
 * BuildConfig generation is off by default under AGP 8 and this must not
 * depend on a gradle setting to compile.
 */
object MiriLogging {

    @Volatile
    var verbose: Boolean = false
        private set

    fun initFrom(context: Context) {
        verbose = try {
            (context.applicationInfo.flags and ApplicationInfo.FLAG_DEBUGGABLE) != 0
        } catch (e: Exception) {
            false
        }
    }
}
'@

# Set the flag from the one place both entry points already funnel through.
Edit-Once $EXTRACTOR `
    '        if (prefsLoaded) return' `
@'
        MiriLogging.initFrom(ctx)
        if (prefsLoaded) return
'@ `
    'extractor: initialise MiriLogging'

# File-private `Log` shims. Dropping the android.util.Log import lets every
# existing Log.i / Log.v / Log.w call site in the file resolve to these instead,
# so no call site has to change.
$shim = @'


// -- MIRI-LOG-01 --------------------------------------------------------------
// File-private shim. `import android.util.Log` is deliberately absent above, so
// every Log.i / Log.v / Log.w in this file routes through here and goes quiet in
// a release build. Flip nothing to debug: an installable debug APK is verbose,
// a signed release APK is silent.
private object Log {
    fun i(tag: String, msg: String) {
        if (MiriLogging.verbose) android.util.Log.i(tag, msg)
    }

    fun v(tag: String, msg: String) {
        if (MiriLogging.verbose) android.util.Log.v(tag, msg)
    }

    fun w(tag: String, msg: String) {
        if (MiriLogging.verbose) android.util.Log.w(tag, msg)
    }
}
'@

Edit-Once $A11Y `
    'import android.util.Log' `
    '// MIRI-LOG-01: android.util.Log is shimmed at the foot of this file.' `
    'a11y: drop android.util.Log import'
Append-Doc $A11Y $shim 'a11y: Log shim'

Edit-Once $EXTRACTOR `
    'import android.util.Log' `
    '// MIRI-LOG-01: android.util.Log is shimmed at the foot of this file.' `
    'extractor: drop android.util.Log import'
Append-Doc $EXTRACTOR $shim 'extractor: Log shim'

# =============================================================================
# Commit - backup, then write
# =============================================================================

$stamp     = Get-Date -Format 'yyyyMMdd_HHmmss'
$backupDir = ".miri_backup_$stamp"
New-Item -ItemType Directory -Path $backupDir -Force | Out-Null

$utf8NoBom = New-Object System.Text.UTF8Encoding($false)

foreach ($path in $script:Docs.Keys) {
    $flat = $path -replace '[\\/]', '__'
    Copy-Item -Path $path -Destination (Join-Path $backupDir $flat) -Force
    [System.IO.File]::WriteAllText((Resolve-Path $path), $script:Docs[$path], $utf8NoBom)
}

[System.IO.File]::WriteAllText(
    (Join-Path (Get-Location) $loggingPath), $loggingSrc, $utf8NoBom)

Write-Host "`nPatch 15 applied - $($script:Edits) edits across $($script:Docs.Count) files." -ForegroundColor Green
Write-Host "New file:  $loggingPath"
Write-Host "Backup:    $backupDir"
Write-Host ""
Write-Host "Next:" -ForegroundColor Yellow
Write-Host "  flutter analyze"
Write-Host "  flutter test"
Write-Host "  flutter run"
Write-Host ""
Write-Host "Verify on device:"
Write-Host "  1. Open YouTube, scroll a feed - the Buddy face must keep updating"
Write-Host "     (MIRI-PERF-02). Watch for CTX lines >= 1.5 s apart."
Write-Host "  2. Drift during a Deep Work block - the bubble must be RED with the"
Write-Host "     Distracted face, not amber (MIRI-FACE-02)."
Write-Host "  3. Firestore focusRecords: doc ids must now end _00 / _03 / _06 ..."
Write-Host "     and you should see ~3x as many rows per hour (MIRI-ISO-04)."
Write-Host "  4. Build a release APK and confirm MiriSurface / MiriContent emit"
Write-Host "     nothing to logcat (MIRI-LOG-01)."
