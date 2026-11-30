<#
================================================================================
  MIRI  -  PHASE 2c PATCH  (MIRI-CTX-04c)
  1. Debug CTX harness in main.dart   <- unblocks the Gemini round trip
  2. Playlist now-playing title fix   <- stops extracting the playlist name
================================================================================

  PATCH 1  main.dart - the missing caller.
           ContentEvaluator.evaluate() is never invoked anywhere in the app,
           which is why no [CTX] line has ever appeared in logcat. This adds a
           15-second debug timer with a hardcoded blockGoal so the cloud path
           can be exercised without a live schedule block.
           DEBUG ONLY. Remove before the defense build.

  PATCH 2  MiriContentExtractor.kt - now-playing detection.
           The 12:38 probe proved the band rule captures id=playlist_name
           ("Mix - LeAnn Rimes - How Do I Live (Lyrics)"), not the video.
           The playing item is identifiable: only one playlist_panel_video_item
           contains an `equalizer` node. Matched geometrically, since NodeRec
           is a flat list with no parent links.

           CAVEAT, UNRESOLVED: in the 12:26 Hercules capture the equalizer sat
           at top=1550, inside item TWO's range, while the header named item
           one. Either that capture was mid-transition or the marker is not
           purely positional. The new code logs which item it matched -
           VERIFY ON 2-3 PLAYLISTS before trusting it. It falls back to the
           band rule whenever no equalizer is present, so a miss is safe.

  SAFETY
    * Timestamped backup before any write.
    * Idempotent - re-running is a no-op.
    * A failed anchor aborts that edit and leaves the file untouched.
    * main.dart was never in the code dump, so PATCH 1 anchors on the standard
      Flutter boilerplate. If it fails, the script prints the block to paste.

  USAGE
    cd C:\Users\Charmagne\ecm
    powershell -ExecutionPolicy Bypass -File .\Apply-MiriPhase2c.ps1
    powershell -ExecutionPolicy Bypass -File .\Apply-MiriPhase2c.ps1 -WhatIfOnly

================================================================================
#>

[CmdletBinding()]
param(
    [string] $ProjectRoot = (Get-Location).Path,
    [switch] $WhatIfOnly
)

$ErrorActionPreference = 'Stop'
$script:Failures = @()
$script:Changed  = @()
$script:Skipped  = @()

# ------------------------------------------------------------------ helpers --

function Write-Head($text) {
    Write-Host ""
    Write-Host ("=" * 74) -ForegroundColor DarkCyan
    Write-Host "  $text" -ForegroundColor Cyan
    Write-Host ("=" * 74) -ForegroundColor DarkCyan
}

function Write-Ok($text)   { Write-Host "  [ OK ]  $text" -ForegroundColor Green }
function Write-Skip($text) { Write-Host "  [SKIP]  $text" -ForegroundColor DarkGray }
function Write-Warn2($text){ Write-Host "  [WARN]  $text" -ForegroundColor Yellow }
function Write-Fail($text) { Write-Host "  [FAIL]  $text" -ForegroundColor Red }

function Read-Normalized($path) {
    $raw = [System.IO.File]::ReadAllText($path)
    return @{
        Text    = $raw -replace "`r`n", "`n"
        WasCrlf = $raw.Contains("`r`n")
    }
}

function Write-Denormalized($path, $text, $wasCrlf) {
    if ($WhatIfOnly) { return }
    $out = if ($wasCrlf) { $text -replace "`n", "`r`n" } else { $text }
    [System.IO.File]::WriteAllText($path, $out, (New-Object System.Text.UTF8Encoding $false))
}

function Invoke-Patch {
    param(
        [string] $Path,
        [string] $Label,
        [string] $Marker,
        [string] $Anchor,
        [string] $Replace
    )

    if (-not (Test-Path $Path)) {
        Write-Fail "$Label - file not found: $Path"
        $script:Failures += $Label
        return
    }

    $f = Read-Normalized $Path

    if ($f.Text.Contains($Marker)) {
        Write-Skip "$Label - already applied"
        $script:Skipped += $Label
        return
    }

    $anchorLf = $Anchor -replace "`r`n", "`n"
    $count = ([regex]::Matches($f.Text, [regex]::Escape($anchorLf))).Count

    if ($count -eq 0) {
        Write-Fail "$Label - anchor not found. File left untouched."
        Write-Host "          Expected to find:" -ForegroundColor DarkGray
        ($anchorLf -split "`n") | Select-Object -First 3 | ForEach-Object {
            Write-Host "            $_" -ForegroundColor DarkGray
        }
        $script:Failures += $Label
        return
    }
    if ($count -gt 1) {
        Write-Fail "$Label - anchor matched $count times (must be unique). File left untouched."
        $script:Failures += $Label
        return
    }

    $new = $f.Text.Replace($anchorLf, ($Replace -replace "`r`n", "`n"))
    Write-Denormalized $Path $new $f.WasCrlf
    Write-Ok "$Label"
    $script:Changed += $Label
}

# ------------------------------------------------------------------- paths --

Set-Location $ProjectRoot

$KotlinDir   = Join-Path $ProjectRoot 'android\app\src\main\kotlin\ph\edu\uc\miri'
$ExtractPath = Join-Path $KotlinDir 'MiriContentExtractor.kt'
$MainDart    = Join-Path $ProjectRoot 'lib\main.dart'

Write-Head "MIRI Phase 2c  (MIRI-CTX-04c)"
Write-Host "  Project root : $ProjectRoot"
Write-Host "  Mode         : $(if ($WhatIfOnly) { 'DRY RUN - nothing will be written' } else { 'APPLY' })"

if (-not (Test-Path $ExtractPath)) {
    Write-Fail "Not found: $ExtractPath"
    exit 1
}

# ------------------------------------------------------------------ backup --

Write-Head "STEP 0  -  Backup"

if (-not $WhatIfOnly) {
    $stamp     = Get-Date -Format 'yyyyMMdd_HHmmss'
    $backupDir = Join-Path $ProjectRoot ".miri_backup_$stamp"
    foreach ($f in @($ExtractPath, $MainDart)) {
        if (Test-Path $f) {
            $rel  = $f.Substring($ProjectRoot.Length).TrimStart('\')
            $dest = Join-Path $backupDir $rel
            New-Item -ItemType Directory -Force -Path (Split-Path -Parent $dest) | Out-Null
            Copy-Item $f $dest -Force
            Write-Ok "backed up $rel"
        }
    }
    Write-Host "  Restore with: Copy-Item '$backupDir\*' -Destination . -Recurse -Force" -ForegroundColor DarkGray
} else {
    Write-Skip "dry run - no backup taken"
}

# ============================================================================
#  PATCH 1a  -  main.dart imports
# ============================================================================

Write-Head "PATCH 1a  -  main.dart imports"

Invoke-Patch `
    -Path   $MainDart `
    -Label  "main.dart: CTX imports" `
    -Marker "// MIRI-CTX-04c imports" `
    -Anchor "import 'package:flutter/material.dart';" `
    -Replace @'
import 'package:flutter/material.dart';

// MIRI-CTX-04c imports - DEBUG HARNESS, remove with the timer block below.
import 'dart:async';
import 'package:flutter/foundation.dart';
import 'services/content_bridge.dart';
import 'services/content_evaluator.dart';
import 'services/system_bridge.dart';
'@

# ============================================================================
#  PATCH 1b  -  main.dart CTX timer
# ============================================================================

Write-Head "PATCH 1b  -  main.dart CTX debug timer"

Invoke-Patch `
    -Path   $MainDart `
    -Label  "main.dart: CTX debug timer" `
    -Marker "MIRI-CTX-04c debug harness" `
    -Anchor "WidgetsFlutterBinding.ensureInitialized();" `
    -Replace @'
WidgetsFlutterBinding.ensureInitialized();

  // ── MIRI-CTX-04c debug harness ────────────────────────────────────────────
  // ContentEvaluator has no production caller yet - this is why no [CTX] line
  // has ever reached logcat. Fires every 15s with a hardcoded goal so the
  // cloud path can be exercised without an active schedule block.
  //
  // DELETE THIS BLOCK BEFORE THE DEFENSE BUILD.
  if (kDebugMode) {
    await SystemBridge.instance.setContentProbeEnabled(true);
    await SystemBridge.instance.setContentAwarenessEnabled(true);
    ContentEvaluator.instance.cloudEnabled = true;

    Timer.periodic(const Duration(seconds: 15), (_) async {
      final signal = await SystemBridge.instance.getContentSignal();
      debugPrint('[CTX] ${signal.debugLine} '
          'worth=${signal.isWorthEvaluating} age=${signal.ageMs}ms');
      if (!signal.isWorthEvaluating) return;
      final verdict = await ContentEvaluator.instance.evaluate(
        signal: signal,
        blockGoal: 'Philippine History review',
      );
      debugPrint('[CTX] verdict → ${verdict.trailLine}');
    });
  }
  // ── end debug harness ─────────────────────────────────────────────────────
'@

# ============================================================================
#  PATCH 2  -  Kotlin: now-playing detection inside a playlist
# ============================================================================

Write-Head "PATCH 2  -  MiriContentExtractor.kt now-playing detection"

Invoke-Patch `
    -Path   $ExtractPath `
    -Label  "Kotlin: pickNowPlayingFromPlaylist" `
    -Marker "MIRI-CTX-04c: now-playing detection" `
    -Anchor @'
    private fun pickWatchTitle(records: List<NodeRec>): Pair<String, String>? {
        var playerBottom = -1
'@ `
    -Replace @'
    /**
     * MIRI-CTX-04c: now-playing detection inside a playlist / Mix.
     *
     * THE PROBLEM THIS SOLVES
     * The title band immediately below the player does NOT hold the video
     * title when a playlist panel is open - it holds the PLAYLIST name. The
     * OPPO probe proved this directly: the extracted string matched the node
     * with id=playlist_name exactly. A student could work through forty
     * minutes of a lecture playlist and MIRI would report the same content
     * identity throughout, missing every transition.
     *
     * THE SIGNAL
     * Exactly one playlist_panel_video_item carries an `equalizer` node - the
     * animated bars YouTube draws on the currently playing row. Observed:
     *
     *   equalizer                 top=1252 h=48
     *   playlist_panel_video_item top=1054 h=294   -> 1054..1348 contains 1252
     *   title                     top=1078 h=57    -> in range
     *                             txt="LeAnn Rimes - How Do I Live (Lyrics)"
     *
     * Matching is geometric because NodeRec is a flat list with no parent
     * links - containment by screen bounds is the only relation available.
     *
     * NOT YET VERIFIED
     * In an earlier capture the equalizer sat at top=1550, which falls inside
     * the SECOND item's range while the header named the first. That was
     * either a mid-transition frame or evidence the marker is not purely
     * positional. This method logs the matched row so the discrepancy can be
     * checked across several playlists. Returns null when there is no
     * equalizer, so the band rule still covers every non-playlist case.
     */
    private fun pickNowPlayingFromPlaylist(records: List<NodeRec>): Pair<String, String>? {
        val eq = records.firstOrNull {
            it.viewId?.endsWith(":id/equalizer") == true && it.height > 0
        } ?: return null

        val eqCentre = eq.top + eq.height / 2

        val row = records.firstOrNull {
            it.viewId?.endsWith(":id/playlist_panel_video_item") == true &&
                it.height > 0 &&
                eqCentre >= it.top &&
                eqCentre <= it.top + it.height
        } ?: return null

        val title = records.firstOrNull {
            it.viewId?.endsWith(":id/title") == true &&
                it.height > 0 &&
                it.top >= row.top &&
                it.top <= row.top + row.height &&
                !it.text.isNullOrBlank() &&
                !isNoiseRecord(it)
        } ?: return null

        Log.i(
            TAG,
            "now-playing matched  eq=${eq.top}  row=${row.top}..${row.top + row.height}" +
                "  titleTop=${title.top}"
        )
        return Pair(title.text!!, "playlist-equalizer")
    }

    private fun pickWatchTitle(records: List<NodeRec>): Pair<String, String>? {
        // Playlist panel open -> the band holds the playlist name, not the
        // video. Prefer the row marked as playing; fall back to the band.
        pickNowPlayingFromPlaylist(records)?.let { return it }

        var playerBottom = -1
'@

# ============================================================================
#  SUMMARY
# ============================================================================

Write-Head "SUMMARY"

Write-Host "  Applied : $($script:Changed.Count)" -ForegroundColor Green
$script:Changed | ForEach-Object { Write-Host "            $_" -ForegroundColor Green }

if ($script:Skipped.Count -gt 0) {
    Write-Host "  Skipped : $($script:Skipped.Count)  (already applied)" -ForegroundColor DarkGray
    $script:Skipped | ForEach-Object { Write-Host "            $_" -ForegroundColor DarkGray }
}

if ($script:Failures.Count -gt 0) {
    Write-Host ""
    Write-Host "  NEEDS ATTENTION : $($script:Failures.Count)" -ForegroundColor Red
    $script:Failures | ForEach-Object { Write-Host "            $_" -ForegroundColor Red }
    Write-Host ""
    Write-Warn2 "main.dart was never in the code dump, so its anchors are guesses at"
    Write-Warn2 "standard Flutter boilerplate. If either main.dart patch failed, paste"
    Write-Warn2 "the block manually - it goes inside main(), right after"
    Write-Warn2 "WidgetsFlutterBinding.ensureInitialized() and after Firebase init."
    Write-Warn2 ""
    Write-Warn2 "main() must be declared 'void main() async {' for the awaits to compile."
}

Write-Host ""
Write-Host ("-" * 74) -ForegroundColor DarkCyan
Write-Host "  NEXT" -ForegroundColor Cyan
Write-Host ("-" * 74) -ForegroundColor DarkCyan
Write-Host @"

  1. flutter run

  2. adb logcat -c
     adb logcat MiriContent:V flutter:I *:S

  3. Open a YouTube video and wait ~20 seconds.

  WHAT TO LOOK FOR, IN ORDER

    a) "now-playing matched eq=... row=... titleTop=..." in MiriContent
       -> the equalizer heuristic fired. Check the EXTRACTED text that
          follows is the VIDEO title, not the Mix name.

    b) "[CTX] ... worth=true age=NNNNms"
       -> the evaluator is being called at last. If worth=false, the reason
          is in that line: age over 45000 means the signal went stale.

    c) "[CTX] verdict → gemini: aligned (academic, 87%, 640ms)"
       -> the round trip works. Record that latency.
       If it says localLexicon instead, Gemini was tried and fell back;
       the reason is in the ContentEvaluator error line just above it.
       Watch specifically for UnsupportedUserLocation - that would mean
       the Philippines is not a supported region and every verdict will
       silently be local from now on.

"@ -ForegroundColor Gray

if ($WhatIfOnly) {
    Write-Host "  DRY RUN COMPLETE - no files were modified." -ForegroundColor Yellow
}
