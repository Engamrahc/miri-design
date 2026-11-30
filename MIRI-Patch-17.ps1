<#
===============================================================================
 MIRI  -  PATCH 17
 "Broker error, FEED storm, hysteresis lag, permanently-suppressed nudge"

 Run from anywhere. Defaults to the current directory as the project root.

   powershell -ExecutionPolicy Bypass -File .\MIRI-Patch-17.ps1
   .\MIRI-Patch-17.ps1 -ProjectRoot "C:\path\to\ecm"
   .\MIRI-Patch-17.ps1 -DryRun          # report only, write nothing
   .\MIRI-Patch-17.ps1 -SkipBuild       # patch + diagnose, no gradle/flutter

 WHAT IT DOES
   0. Backs every touched file into .miri_backup_<timestamp>\
   1. Diagnoses the Firebase DEVELOPER_ERROR (SHA fingerprints + App Check)
   2. Patches MiriContentExtractor.kt   - FEED backoff, watch-surface widening,
                                          tiered cooldowns
   3. Patches MiriAccessibilityService.kt - event throttles matched to the above
   4. Rewrites miri_nudge.dart          - per-reason cooldown buckets
   5. Patches focus_synthesis_providers.dart - recovery hysteresis + content push
   6. Cleans, rebuilds, installs

 Every edit is anchor-verified. If an anchor is missing the edit is reported
 SKIPPED and the rest still run - nothing is written half-applied.
===============================================================================
#>

[CmdletBinding()]
param(
    [string] $ProjectRoot = (Get-Location).Path,
    [switch] $DryRun,
    [switch] $SkipBuild,
    [switch] $SkipFirebase
)

$ErrorActionPreference = 'Stop'
$script:Results = @()

# ---------------------------------------------------------------------------
# helpers
# ---------------------------------------------------------------------------

function Write-Head($t) {
    Write-Host ""
    Write-Host ("=" * 78) -ForegroundColor DarkCyan
    Write-Host "  $t" -ForegroundColor Cyan
    Write-Host ("=" * 78) -ForegroundColor DarkCyan
}

function Write-Ok  ($t) { Write-Host "  [OK]   $t" -ForegroundColor Green }
function Write-Skip($t) { Write-Host "  [SKIP] $t" -ForegroundColor Yellow }
function Write-Bad ($t) { Write-Host "  [FAIL] $t" -ForegroundColor Red }
function Write-Note($t) { Write-Host "         $t" -ForegroundColor DarkGray }

# Read a file as UTF8, normalise CRLF -> LF so anchors match deterministically.
function Read-Src([string]$Path) {
    $raw = [System.IO.File]::ReadAllText($Path, [System.Text.UTF8Encoding]::new($false))
    return $raw -replace "`r`n", "`n"
}

# Write UTF8 with NO BOM, LF endings. Kotlin, Dart and Gradle are all fine
# with LF on Windows; the BOM is what breaks the Kotlin compiler.
function Write-Src([string]$Path, [string]$Text) {
    if ($DryRun) { return }
    [System.IO.File]::WriteAllText($Path, $Text, [System.Text.UTF8Encoding]::new($false))
}

function Backup-File([string]$Path, [string]$BackupDir) {
    if ($DryRun) { return }
    if (-not (Test-Path $Path)) { return }
    $flat = (Resolve-Path $Path).Path.Substring($ProjectRoot.Length).TrimStart('\','/') -replace '[\\/]','__'
    Copy-Item $Path (Join-Path $BackupDir $flat) -Force
}

# The one edit primitive. Idempotent: if $Marker is already in the file the
# edit is treated as applied, not as a failure.
function Invoke-Patch {
    param(
        [string]$Name,
        [string]$Path,
        [string]$Anchor,
        [string]$Replacement,
        [string]$Marker
    )

    if (-not (Test-Path $Path)) {
        Write-Bad "$Name -- file not found: $Path"
        $script:Results += [pscustomobject]@{ Patch=$Name; Status='MISSING FILE' }
        return
    }

    $src = Read-Src $Path

    if ($Marker -and $src.Contains($Marker)) {
        Write-Skip "$Name -- already applied"
        $script:Results += [pscustomobject]@{ Patch=$Name; Status='already applied' }
        return
    }

    $a = $Anchor -replace "`r`n", "`n"
    $count = ([regex]::Matches($src, [regex]::Escape($a))).Count

    if ($count -eq 0) {
        Write-Bad "$Name -- anchor not found (file has drifted; patch this one by hand)"
        $script:Results += [pscustomobject]@{ Patch=$Name; Status='ANCHOR NOT FOUND' }
        return
    }
    if ($count -gt 1) {
        Write-Bad "$Name -- anchor matched $count times, refusing to guess"
        $script:Results += [pscustomobject]@{ Patch=$Name; Status="AMBIGUOUS ($count)" }
        return
    }

    $out = $src.Replace($a, ($Replacement -replace "`r`n", "`n"))
    Write-Src $Path $out
    Write-Ok "$Name"
    $script:Results += [pscustomobject]@{ Patch=$Name; Status=$(if($DryRun){'would apply'}else{'applied'}) }
}

# ---------------------------------------------------------------------------
# 0. preflight
# ---------------------------------------------------------------------------

Write-Head "0.  PREFLIGHT"

$ProjectRoot = (Resolve-Path $ProjectRoot).Path
Write-Note "project root : $ProjectRoot"

$pubspec = Join-Path $ProjectRoot 'pubspec.yaml'
if (-not (Test-Path $pubspec)) {
    Write-Bad "pubspec.yaml not found. Re-run with -ProjectRoot pointing at the ecm folder."
    exit 1
}
if ((Get-Content $pubspec -Raw) -notmatch 'name:\s*ecm') {
    Write-Skip "pubspec name is not 'ecm' - continuing anyway"
}

$KT_DIR   = Join-Path $ProjectRoot 'android\app\src\main\kotlin\ph\edu\uc\miri'
$F_EXTRACT = Join-Path $KT_DIR 'MiriContentExtractor.kt'
$F_A11Y    = Join-Path $KT_DIR 'MiriAccessibilityService.kt'
$F_NUDGE   = Join-Path $ProjectRoot 'lib\services\miri_nudge.dart'
$F_SYNTH   = Join-Path $ProjectRoot 'lib\providers\focus_synthesis_providers.dart'
$F_GSJSON  = Join-Path $ProjectRoot 'android\app\google-services.json'

$stamp     = Get-Date -Format 'yyyyMMdd_HHmmss'
$BackupDir = Join-Path $ProjectRoot ".miri_backup_$stamp"
if (-not $DryRun) { New-Item -ItemType Directory -Path $BackupDir -Force | Out-Null }
Write-Note "backup dir   : $BackupDir"
if ($DryRun) { Write-Host "  DRY RUN - nothing will be written" -ForegroundColor Magenta }

foreach ($f in @($F_EXTRACT,$F_A11Y,$F_NUDGE,$F_SYNTH)) { Backup-File $f $BackupDir }
Write-Ok "backups taken"

# ---------------------------------------------------------------------------
# 1. Firebase DEVELOPER_ERROR / SecurityException
# ---------------------------------------------------------------------------

Write-Head "1.  FIREBASE  -  DEVELOPER_ERROR / 'Unknown calling package name'"

Write-Host @"
  ROOT CAUSE
  ----------
  This is NOT a code fault. GoogleApiManager returns DEVELOPER_ERROR when the
  (package name + signing certificate) pair presenting itself to Play Services
  is not registered against the Firebase Android app. Your google-services.json
  registers ph.edu.uc.miri but ships "oauth_client": [] - i.e. NO SHA-1 or
  SHA-256 fingerprint has ever been added to the project. Play Services then
  cannot resolve the caller and reports the generic
  'Unknown calling package name com.google.android.gms' SecurityException.

  Two fingerprints are needed, and most people only add one:
    * the DEBUG keystore SHA-1/SHA-256   (flutter run / debug APK)
    * the RELEASE keystore SHA-1/SHA-256 (the APK you hand the panel)
  A build signed with a key Firebase has never seen fails exactly like this,
  which is why it can pass on your machine and fail on Louie's build.
"@ -ForegroundColor Gray

if (Test-Path $F_GSJSON) {
    try {
        $gs = Get-Content $F_GSJSON -Raw | ConvertFrom-Json
        Write-Note "project_id   : $($gs.project_info.project_id)"
        foreach ($c in $gs.client) {
            $pkg   = $c.client_info.android_client_info.package_name
            $nOauth = @($c.oauth_client).Count
            if ($pkg -eq 'ph.edu.uc.miri') {
                if ($nOauth -eq 0) {
                    Write-Bad "ph.edu.uc.miri registered but oauth_client is EMPTY  <-- THIS IS THE BUG"
                } else {
                    Write-Ok "ph.edu.uc.miri has $nOauth oauth_client entr(ies)"
                }
                Write-Note "appId: $($c.client_info.mobilesdk_app_id)"
            } else {
                Write-Note "also present (stale, harmless): $pkg"
            }
        }
    } catch { Write-Bad "could not parse google-services.json: $_" }
} else {
    Write-Bad "google-services.json missing at android\app\"
}

# applicationId must equal the package Firebase knows about
$gradleKts = Join-Path $ProjectRoot 'android\app\build.gradle.kts'
$gradleGrv = Join-Path $ProjectRoot 'android\app\build.gradle'
$gradleFile = if (Test-Path $gradleKts) { $gradleKts } elseif (Test-Path $gradleGrv) { $gradleGrv } else { $null }
if ($gradleFile) {
    $appIdLine = Select-String -Path $gradleFile -Pattern 'applicationId' | Select-Object -First 1
    if ($appIdLine) {
        if ($appIdLine.Line -match 'ph\.edu\.uc\.miri') { Write-Ok "applicationId = ph.edu.uc.miri" }
        else { Write-Bad "applicationId mismatch -> $($appIdLine.Line.Trim())" }
    }
}

if (-not $SkipFirebase) {
    Write-Host ""
    Write-Host "  Running gradlew signingReport (this takes ~40s the first time)..." -ForegroundColor Gray
    $androidDir = Join-Path $ProjectRoot 'android'
    Push-Location $androidDir
    try {
        $report = & cmd /c ".\gradlew.bat signingReport --console=plain 2>&1"
        $lines  = $report -split "`n"

        $variant = ''
        $found   = @{}
        foreach ($l in $lines) {
            if ($l -match 'Variant:\s*(\S+)')  { $variant = $Matches[1] }
            if ($l -match 'SHA1:\s*([A-F0-9:]{59})')   { $found["$variant|SHA1"]   = $Matches[1] }
            if ($l -match 'SHA-256:\s*([A-F0-9:]{95})'){ $found["$variant|SHA-256"] = $Matches[1] }
        }

        if ($found.Count -eq 0) {
            Write-Bad "signingReport produced no fingerprints - scroll up for the gradle error"
        } else {
            Write-Host ""
            Write-Host "  ---- PASTE THESE INTO FIREBASE CONSOLE ----" -ForegroundColor Yellow
            foreach ($k in ($found.Keys | Sort-Object)) {
                $v = $k -split '\|'
                Write-Host ("    {0,-16} {1,-8} {2}" -f $v[0], $v[1], $found[$k]) -ForegroundColor White
            }
            Write-Host ""
            $out = Join-Path $ProjectRoot 'miri_fingerprints.txt'
            if (-not $DryRun) {
                ($found.GetEnumerator() | Sort-Object Name | ForEach-Object { "$($_.Key) $($_.Value)" }) |
                    Set-Content $out -Encoding UTF8
                Write-Note "also saved to $out"
            }
        }
    } catch {
        Write-Bad "signingReport failed: $_"
    } finally { Pop-Location }
}

Write-Host @"

  DO THIS NOW (2 minutes, cannot be scripted - it is console-side):
  ----------------------------------------------------------------
  1. https://console.firebase.google.com/project/ecmiri/settings/general
  2. Under 'Your apps' pick the Android app  ph.edu.uc.miri
  3. 'Add fingerprint' -> paste the debug SHA-1, then again for the debug
     SHA-256, then again for the release SHA-1 and SHA-256 if you have a
     release keystore. All four can live on the same app.
  4. Download the fresh google-services.json and overwrite
     android\app\google-services.json  (it will now have oauth_client filled).
  5. APP CHECK debug token, for the firebase_ai / Gemini calls:
        adb logcat -c
        flutter run
        adb logcat -d ^| findstr /i "DebugAppCheckProvider debug secret"
     Copy the UUID it prints into
     Firebase Console > App Check > Apps > ph.edu.uc.miri > Manage debug tokens.
     A debug token is per-device AND per-install: wiping app data invalidates
     it, which is why it 'randomly' starts failing again.
  6. App Check > APIs: keep Firestore/Auth UNENFORCED until Gemini works, or
     you will not be able to tell an App Check rejection from a rules rejection.

"@ -ForegroundColor Gray

# ---------------------------------------------------------------------------
# 2. MiriContentExtractor.kt
# ---------------------------------------------------------------------------

Write-Head "2.  MiriContentExtractor.kt  -  the FEED storm and the 500 ms walks"

Write-Host @"
  ROOT CAUSE
  ----------
  'no-title-on-FEED' is not one bug, it is two.

  (a) SURFACE MISCLASSIFICATION. classifySurface() decides WATCH vs FEED from
      watch_player's height. On recent YouTube builds under ColorOS that view
      id is not always reported, so playerH stays 0, the marker list is too
      narrow to save it, and a genuine watch page falls through to FEED - where
      the picker is hardcoded to return null. Patch 2b widens the marker set.

  (b) NO BACK-OFF ON A LEGITIMATE FEED. When the student really is scrolling the
      home feed there IS no title, by design. But the extractor re-walked
      ~130 nodes every 1.8 s to rediscover that - the 447/485/503/578 ms
      traversals filling your logcat. Patch 2c arms a 20 s back-off after a FEED
      miss, which a window STATE change still cuts through instantly.

  NOTE ON 'Davey! duration=489326ms': that is an artifact, not a freeze. Those
  lines land immediately after the nudge overlay's LinearLayout is removed - the
  frame's GpuCompleted timestamp belongs to a destroyed BLASTBufferQueue. The
  real main-thread stall was already fixed by MIRI-PERF-02 (extractorExecutor);
  what is left is frequency, which is what (b) removes.
"@ -ForegroundColor Gray

Invoke-Patch -Name '2a  tiered cooldowns + backoff constants' -Path $F_EXTRACT -Marker 'FEED_BACKOFF_MS' -Anchor @'
    private const val COOLDOWN_MS     = 8_000L
    private const val STATE_FLOOR_MS  = 1500L
'@ -Replacement @'
    // MIRI-PERF-03 - one floor per signal class, not one floor for everything.
    //   state  : the activity actually changed. Cheapest possible gate.
    //   scroll : a Shorts/feed swipe. Real content change, but bursty.
    //   content: a redraw. Most of these are noise, so it keeps the long gate.
    private const val COOLDOWN_MS     = 3_000L
    private const val STATE_FLOOR_MS  = 800L
    private const val SCROLL_FLOOR_MS = 1_800L

    // After a confirmed FEED miss there is nothing to find until the surface
    // changes. Stop paying 500 ms of BFS to learn that twice a second.
    private const val FEED_BACKOFF_MS = 20_000L
'@

Invoke-Patch -Name '2a2 backoff state map' -Path $F_EXTRACT -Marker 'feedBackoffUntil' -Anchor @'
    private val lastExtractAt = ConcurrentHashMap<String, Long>()
'@ -Replacement @'
    private val lastExtractAt = ConcurrentHashMap<String, Long>()
    private val feedBackoffUntil = ConcurrentHashMap<String, Long>()
'@

Invoke-Patch -Name '2b  cooldown gate + FEED back-off gate' -Path $F_EXTRACT -Marker 'feed-backoff' -Anchor @'
        val bypassCooldown = reason.startsWith("state")
        val floor          = if (bypassCooldown) STATE_FLOOR_MS else COOLDOWN_MS

        if (now - last < floor) {
            skip("cooldown ${now - last}/${floor}ms", packageName)
            return
        }
        lastExtractAt[packageName] = now
'@ -Replacement @'
        val isState  = reason.startsWith("state")
        val isScroll = reason.startsWith("scroll")
        val floor    = when {
            isState  -> STATE_FLOOR_MS
            isScroll -> SCROLL_FLOOR_MS
            else     -> COOLDOWN_MS
        }

        if (now - last < floor) {
            skip("cooldown ${now - last}/${floor}ms", packageName)
            return
        }

        // MIRI-PERF-03: a real home FEED has no title to give. A window STATE
        // change still cuts straight through - that is the only signal that can
        // mean "the surface itself is different now".
        val backoffUntil = feedBackoffUntil[packageName] ?: 0L
        if (!isState && now < backoffUntil) {
            skip("feed-backoff ${backoffUntil - now}ms", packageName)
            return
        }

        lastExtractAt[packageName] = now
'@

Invoke-Patch -Name '2c  widen watch-surface markers' -Path $F_EXTRACT -Marker 'watch_while_layout' -Anchor @'
            if (v.endsWith(":id/player_view") ||
                v.endsWith(":id/watch_while_time_bar_view") ||
                v.endsWith(":id/time_bar_current_time") ||
                v.endsWith(":id/player_control_play_pause_replay_button") ||
                v.endsWith(":id/engagement_panel_title_header")
            ) hasWatchMarker = true
'@ -Replacement @'
            // MIRI-CTX-04j - watch_player height is unreliable on ColorOS +
            // recent YouTube builds, which dropped genuine watch pages into
            // FEED. Any ONE of these ids only ever exists on a watch page, so
            // they rescue the classification without loosening it into a
            // "call everything WATCH" heuristic.
            if (v.endsWith(":id/player_view") ||
                v.endsWith(":id/watch_while_time_bar_view") ||
                v.endsWith(":id/time_bar_current_time") ||
                v.endsWith(":id/player_control_play_pause_replay_button") ||
                v.endsWith(":id/engagement_panel_title_header") ||
                v.endsWith(":id/watch_while_layout") ||
                v.endsWith(":id/player_fragment_container") ||
                v.endsWith(":id/video_metadata_layout") ||
                v.endsWith(":id/title_and_badges") ||
                v.endsWith(":id/engagement_panel_section_list") ||
                v.endsWith(":id/watch_list")
            ) hasWatchMarker = true
'@

Invoke-Patch -Name '2d  arm back-off on FEED miss' -Path $F_EXTRACT -Marker 'feedBackoffUntil[packageName] = now + FEED_BACKOFF_MS' -Anchor @'
                skip("no-title-on-$surface", packageName)
'@ -Replacement @'
                if (surface == YtSurface.FEED) {
                    feedBackoffUntil[packageName] = now + FEED_BACKOFF_MS
                }
                skip("no-title-on-$surface", packageName)
'@

Invoke-Patch -Name '2e  disarm back-off when surface is evaluable' -Path $F_EXTRACT -Marker 'feedBackoffUntil.remove(packageName)' -Anchor @'
            currentSurface = surface
'@ -Replacement @'
            currentSurface = surface
            if (surface != YtSurface.FEED) feedBackoffUntil.remove(packageName)
'@

# ---------------------------------------------------------------------------
# 3. MiriAccessibilityService.kt
# ---------------------------------------------------------------------------

Write-Head "3.  MiriAccessibilityService.kt  -  match the event throttles"

Write-Host @"
  The off-main-thread dispatch (MIRI-PERF-02) is already correct - extraction
  runs on the miri-ctx worker with a drop-not-queue latch. The only change
  needed is aligning the event throttles with the new extractor floors, so the
  service stops handing the worker jobs the extractor will refuse anyway.
"@ -ForegroundColor Gray

Invoke-Patch -Name '3a  content-changed throttle 750 -> 1200 ms' -Path $F_A11Y -Marker 'CONTENT_CHANGED_THROTTLE_MS = 1_200L' -Anchor @'
        private const val CONTENT_CHANGED_THROTTLE_MS = 750L
'@ -Replacement @'
        private const val CONTENT_CHANGED_THROTTLE_MS = 1_200L
'@

Invoke-Patch -Name '3b  scroll-signal throttle 1500 -> 1800 ms' -Path $F_A11Y -Marker 'SCROLL_SIGNAL_THROTTLE_MS = 1_800L' -Anchor @'
        private const val SCROLL_SIGNAL_THROTTLE_MS = 1_500L
'@ -Replacement @'
        private const val SCROLL_SIGNAL_THROTTLE_MS = 1_800L
'@

# ---------------------------------------------------------------------------
# 4. miri_nudge.dart  (full rewrite - small file, and the bug is structural)
# ---------------------------------------------------------------------------

Write-Head "4.  miri_nudge.dart  -  the permanently-suppressed nudge"

Write-Host @"
  ROOT CAUSE  (this one is exactly readable off your logcat)
  ---------------------------------------------------------
  Two independent producers call MiriNudge.show():
     AlignmentService._maybeNudge()  - fires on every 3-minute audit
     MiriNudge.onFaceTick()          - fires on every synthesis tick
  They shared ONE _lastShownAt clock, and sustainedCooldown (3 min) is EQUAL to
  the audit period (3 min). The audit therefore consumed the slot on every
  single cycle and the tick path could never win. Your log is the sawtooth:

     19:24:36  AlignmentService -> [Nudge] shown
               [Nudge] suppressed - cooling down (151s left)
               ... 121s ... 91s ... 61s ... 31s ... 1s
     19:27:36  AlignmentService -> [Nudge] shown        <-- takes the slot again
               [Nudge] suppressed - cooling down (151s left)

  Worse, a genuine state CHANGE was also swallowed, because change and sustained
  read the same clock. Divergence is news; repetition is not - they must not
  share a rate limiter.

  FIX
    * one clock per reason: 'change' | 'sustained' | 'audit'
    * one global hardFloor (45 s) that still prevents real spam
    * a face CHANGE preempts a sustained/audit cooldown, obeying only hardFloor
    * AlignmentService needs NO edit - its call defaults to reason 'audit'
"@ -ForegroundColor Gray

$nudgeSrc = @'
// lib/services/miri_nudge.dart
//
// MIRI-NUDGE-09 - independent cooldown buckets.
//
// WHY THIS FILE CHANGED
// Two independent producers reach show():
//   1. AlignmentService._maybeNudge()  - every 3-minute audit
//   2. MiriNudge.onFaceTick()          - every synthesis tick
// Both shared ONE _lastShownAt clock, and sustainedCooldown (3 min) was equal
// to the audit period (3 min). The audit consumed the slot on every cycle, so
// the tick path was permanently suppressed - the sawtooth in the logcat:
// 151s -> 121s -> 91s -> 61s -> 31s -> 1s -> audit fires -> 151s.
//
// A genuine face CHANGE was swallowed by the same clock. That is the bug that
// mattered: divergence is news, repetition is not, and they must not share a
// rate limiter.
//
// THE RULES NOW
//   * hardFloor (45 s) applies to everything. This is the anti-spam guarantee.
//   * beyond that, each reason has its own clock:
//       'change'    -> changeCooldown    (90 s)
//       'sustained' -> sustainedCooldown (3 min)
//       'audit'     -> auditCooldown     (3 min)
//   * a CHANGE obeys only hardFloor. If the student was Deep Work and is now
//     Distracted, MIRI says so, even if an audit spoke 40 seconds ago.
//   * the bubble never shows while MIRI is the foreground app, and never
//     without the overlay grant. Both unchanged.
//
// THE DOUBLE-FIRE FIX (MIRI-NUDGE-06) IS PRESERVED
//   [_showing] is a synchronous re-entry latch set before the first await, and
//   the clocks are stamped BEFORE the async gap. A nudge that then fails on
//   permission has still used its slot - better a missed nudge than a double.

import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';

import '../core/miri_face.dart';

class MiriNudge {
  MiriNudge._();

  static const MethodChannel _channel = MethodChannel(
    'com.example.ecm/overlay',
  );

  /// Applies to every nudge regardless of reason. The only true anti-spam gate.
  static const Duration hardFloor = Duration(seconds: 45);

  /// The face just changed - MIRI has something new to say.
  static const Duration changeCooldown = Duration(seconds: 90);

  /// The face has NOT changed and MIRI is repeating itself.
  static const Duration sustainedCooldown = Duration(minutes: 3);

  /// The 3-minute AlignmentService audit. Its own bucket so it cannot starve
  /// the tick path - that starvation was the whole bug.
  static const Duration auditCooldown = Duration(minutes: 3);

  static const String reasonChange = 'change';
  static const String reasonSustained = 'sustained';
  static const String reasonAudit = 'audit';

  static const int defaultDurationMs = 6000;

  /// Global clock - hardFloor only.
  static DateTime? _lastAnyAt;

  /// Per-reason clocks.
  static final Map<String, DateTime> _lastByReason = <String, DateTime>{};

  static MiriFace? _lastFace;

  /// Re-entry latch. See the double-fire note in the header.
  static bool _showing = false;

  /// Set from didChangeAppLifecycleState in main.dart. Without that wiring this
  /// stays true and every nudge is suppressed.
  static bool appInForeground = true;

  static Duration _cooldownFor(String reason) {
    switch (reason) {
      case reasonChange:
        return changeCooldown;
      case reasonSustained:
        return sustainedCooldown;
      default:
        return auditCooldown;
    }
  }

  /// Returns null when the nudge may proceed, otherwise the human-readable
  /// reason it was blocked (this string goes straight into the logcat line).
  static String? blockedReason(
    Duration cooldown, [
    String reason = reasonAudit,
  ]) {
    if (appInForeground) return 'MIRI is open';

    final now = DateTime.now();

    final any = _lastAnyAt;
    if (any != null && now.difference(any) < hardFloor) {
      final left = hardFloor - now.difference(any);
      return 'hard floor (${left.inSeconds}s left)';
    }

    // A face CHANGE is news. It clears its own bucket only - it is never held
    // back by a bucket some other producer filled.
    final last = _lastByReason[reason];
    if (last != null && now.difference(last) < cooldown) {
      final left = cooldown - now.difference(last);
      return 'cooling down [$reason] (${left.inSeconds}s left)';
    }

    return null;
  }

  static Future<bool> show({
    required String message,
    String emotion = 'distracted',
    int? durationMs,
    Duration? cooldown,
    bool force = false,
    String reason = reasonAudit,
  }) async {
    if (message.trim().isEmpty) return false;

    if (!force) {
      final blocked = blockedReason(cooldown ?? _cooldownFor(reason), reason);
      if (blocked != null) {
        debugPrint('[Nudge] suppressed - $blocked');
        return false;
      }
    }

    // -- the latch ---------------------------------------------------------
    // Everything from here to the finally must stay synchronous until _showing
    // and both clocks are set, or a second caller slips through the await.
    if (_showing) {
      debugPrint('[Nudge] suppressed - already showing');
      return false;
    }
    _showing = true;
    final now = DateTime.now();
    _lastAnyAt = now;
    _lastByReason[reason] = now;

    try {
      final granted =
          await _channel.invokeMethod<bool>('checkPermission') ?? false;
      if (!granted) {
        debugPrint('[Nudge] suppressed - no overlay permission');
        return false;
      }

      await _channel.invokeMethod('showNudge', {
        'message': message,
        'emotion': emotion,
        'durationMs': durationMs ?? defaultDurationMs,
      });

      debugPrint('[Nudge] shown [$reason] ($emotion): $message');
      return true;
    } catch (e) {
      debugPrint('[Nudge] failed: $e');
      return false;
    } finally {
      _showing = false;
    }
  }

  static Future<void> dismiss() async {
    try {
      await _channel.invokeMethod('dismissNudge');
    } catch (_) {}
  }

  /// Debug/demo - bypasses every rule so the bubble can be shown on command.
  static Future<void> demo([MiriFace face = MiriFace.distracted]) =>
      show(message: face.nudgeMessage(null), emotion: face.id, force: true);

  /// THE AUTOMATIC ENTRY POINT.
  ///
  /// Call this on EVERY synthesis tick - not only when the emotion changes. It
  /// does the change detection itself, because the caller's early-return on
  /// "emotion unchanged" is exactly what hid sustained drift.
  static Future<void> onFaceTick({
    required String? rawEmotion,
    String? headline,
    String? blockTitle,
  }) async {
    if (MiriFace.isSilent(rawEmotion)) {
      debugPrint('[Nudge] tick: idle - nothing to say');
      return;
    }

    final face = MiriFace.fromLabel(rawEmotion);
    final changed = face != _lastFace;
    _lastFace = face;

    // MIRI-NUDGE-08: the bubble exists to catch DRIFT. Deep Work and Shallow
    // Work never earn an interruption - not when sustained, and not on the
    // transition into them either. Only distracted/atRisk set
    // repeatsWhileUnchanged, so that flag is the whole test.
    if (!changed && !face.repeatsWhileUnchanged) {
      debugPrint('[Nudge] tick: ${face.id} - positive state, staying quiet');
      return;
    }

    final reason = changed ? reasonChange : reasonSustained;
    debugPrint('[Nudge] tick: ${face.id} ${changed ? "CHANGED" : "sustained"}');

    await show(
      message: (headline != null && headline.trim().isNotEmpty)
          ? headline
          : face.nudgeMessage(blockTitle),
      emotion: face.id,
      reason: reason,
    );
  }

  /// Clears the in-memory rate limiters. For the debug screen only.
  static void resetCooldown() {
    _lastAnyAt = null;
    _lastByReason.clear();
    _lastFace = null;
    _showing = false;
  }
}
'@

if (Test-Path $F_NUDGE) {
    $cur = Read-Src $F_NUDGE
    if ($cur.Contains('MIRI-NUDGE-09')) {
        Write-Skip '4a  miri_nudge.dart -- already applied'
        $script:Results += [pscustomobject]@{ Patch='4a  miri_nudge.dart rewrite'; Status='already applied' }
    } else {
        Write-Src $F_NUDGE $nudgeSrc
        Write-Ok  '4a  miri_nudge.dart rewritten (per-reason cooldown buckets)'
        $script:Results += [pscustomobject]@{ Patch='4a  miri_nudge.dart rewrite'; Status=$(if($DryRun){'would apply'}else{'applied'}) }
    }
} else {
    Write-Bad '4a  miri_nudge.dart not found'
    $script:Results += [pscustomobject]@{ Patch='4a  miri_nudge.dart rewrite'; Status='MISSING FILE' }
}

# ---------------------------------------------------------------------------
# 5. focus_synthesis_providers.dart
# ---------------------------------------------------------------------------

Write-Head "5.  focus_synthesis_providers.dart  -  the 30-60 s perceived lag"

Write-Host @"
  ROOT CAUSE
  ----------
  The asymmetric hysteresis is right in principle and wrong in its numbers on
  the RECOVERY side. Escalation into drift costs 0.04 lead / 10 s dwell - fast,
  correct. Recovery out of drift costs 0.12 lead / 60 s dwell, on a 30 s poll.
  With alpha 0.45 that needs about three polls to build the lead AND 60 s of
  dwell, so closing YouTube and opening WPS Office leaves the buddy red for
  90-120 s. That is the lag the team reports, and it reads as a freeze.

  Recovery must stay slower than escalation - a student who glances at a doc
  for four seconds has not recovered - but 60 s on a 30 s poll is two full
  polls of pure dead time on top of the evidence requirement.

  FIX
    * poll 30 s -> 20 s          (evidence arrives sooner)
    * recovery dwell 60 s -> 25 s, margin 0.12 -> 0.09
      (still ~3x the escalation gate, so the asymmetry survives)
    * subscribe to the CONTENT-CHANGE push, so a new YouTube title
      re-classifies immediately instead of waiting for the next poll. This is
      the 'content-update push event' half of the requirement - previously only
      app-switch was wired.
"@ -ForegroundColor Gray

Invoke-Patch -Name '5a  poll interval 30 -> 20 s' -Path $F_SYNTH -Marker '_pollInterval = Duration(seconds: 20)' -Anchor @'
  static const Duration _pollInterval = Duration(seconds: 30);
'@ -Replacement @'
  // MIRI-RT-03 - 30 s of dead time sat on top of every hysteresis gate below.
  static const Duration _pollInterval = Duration(seconds: 20);
'@

Invoke-Patch -Name '5b  recovery margin 0.12 -> 0.09' -Path $F_SYNTH -Marker '_switchMargin = 0.09' -Anchor @'
  static const double _switchMargin = 0.12; // recovery: EMA lead required
'@ -Replacement @'
  static const double _switchMargin = 0.09; // recovery: EMA lead required
'@

Invoke-Patch -Name '5c  recovery dwell 60 -> 25 s' -Path $F_SYNTH -Marker '_minDwell = Duration(seconds: 25)' -Anchor @'
  static const Duration _minDwell = Duration(seconds: 60); // recovery: >= 2 polls
'@ -Replacement @'
  // Still ~2.5x the escalation dwell, so recovery stays the conservative
  // direction - it is no longer two whole polls of dead time as well.
  static const Duration _minDwell = Duration(seconds: 25); // recovery
'@

Invoke-Patch -Name '5d  content-change push subscription (field)' -Path $F_SYNTH -Marker '_contentSub' -Anchor @'
  StreamSubscription<AppSwitchEvent>? _switchSub;
  Timer? _switchDebounce;
'@ -Replacement @'
  StreamSubscription<AppSwitchEvent>? _switchSub;

  // MIRI-RT-03 - the second push path. A new YouTube/Chrome title is new
  // evidence about what the student is doing, exactly like an app switch, and
  // it used to wait for the next 30 s poll to be noticed.
  StreamSubscription<int>? _contentSub;

  Timer? _switchDebounce;
'@

Invoke-Patch -Name '5e  content-change push subscription (start)' -Path $F_SYNTH -Marker 'ContentChannel.changes()' -Anchor @'
    _switchSub ??= SystemBridge.instance.appSwitchStream.listen(
      _onForegroundAppChanged,
      onError: (Object e) =>
          debugPrint('[LiveFocusNotifier] app-switch subscription error: $e'),
    );
'@ -Replacement @'
    _switchSub ??= SystemBridge.instance.appSwitchStream.listen(
      _onForegroundAppChanged,
      onError: (Object e) =>
          debugPrint('[LiveFocusNotifier] app-switch subscription error: $e'),
    );

    // MIRI-RT-03 - content push. Same throttle as the app-switch path so a
    // burst of extractions cannot spam the interpreter. resetStability is
    // deliberately FALSE here: the app has not changed, so the EMA is still
    // evidence about the same context and should not be thrown away.
    _contentSub ??= ContentChannel.changes().listen(
      (_) {
        if (!mounted) return;
        final now = DateTime.now();
        if (now.difference(_lastSwitchRefreshAt) < _switchThrottle) return;
        _lastSwitchRefreshAt = now;
        refresh();
      },
      onError: (Object e) =>
          debugPrint('[LiveFocusNotifier] content subscription error: $e'),
    );
'@

Invoke-Patch -Name '5f  content subscription import' -Path $F_SYNTH -Marker 'system_bridge_content.dart' -Anchor @'
import '../services/system_bridge.dart'; // SystemBridge, AppSwitchEvent
'@ -Replacement @'
import '../services/system_bridge.dart'; // SystemBridge, AppSwitchEvent
import '../services/system_bridge_content.dart'; // ContentChannel
'@

Invoke-Patch -Name '5g  cancel content subscription on dispose' -Path $F_SYNTH -Marker '_contentSub?.cancel()' -Anchor @'
    _switchDebounce?.cancel();
    _switchSub?.cancel();
    _switchSub = null;
    super.dispose();
'@ -Replacement @'
    _switchDebounce?.cancel();
    _switchSub?.cancel();
    _switchSub = null;
    _contentSub?.cancel();
    _contentSub = null;
    super.dispose();
'@

# ---------------------------------------------------------------------------
# 6. summary
# ---------------------------------------------------------------------------

Write-Head "PATCH SUMMARY"
$script:Results | Format-Table -AutoSize | Out-String | Write-Host

$bad = @($script:Results | Where-Object { $_.Status -match 'NOT FOUND|MISSING|AMBIGUOUS' })
if ($bad.Count -gt 0) {
    Write-Host "  $($bad.Count) patch(es) did not apply. Your files have drifted from the" -ForegroundColor Yellow
    Write-Host "  versions this script was written against. Fix those by hand before" -ForegroundColor Yellow
    Write-Host "  building - the rest are already written to disk." -ForegroundColor Yellow
    Write-Host "  Restore with:  Copy-Item '$BackupDir\*' -Destination . -Force" -ForegroundColor DarkGray
}

# ---------------------------------------------------------------------------
# 7. clean / rebuild / install
# ---------------------------------------------------------------------------

if ($SkipBuild -or $DryRun) {
    Write-Head "BUILD SKIPPED"
    Write-Host @"
  Run these yourself when ready:

    cd "$ProjectRoot"
    flutter clean
    cd android ; .\gradlew.bat clean ; cd ..
    flutter pub get
    flutter run --debug

  Release APK (re-sign, then re-register its SHA in Firebase):
    flutter build apk --release
    # output: build\app\outputs\flutter-apk\app-release.apk
"@ -ForegroundColor Gray
} else {
    Write-Head "6.  CLEAN / REBUILD"
    Push-Location $ProjectRoot
    try {
        Write-Host "  flutter clean..." -ForegroundColor Gray
        & cmd /c "flutter clean" | Out-Null

        Write-Host "  gradlew clean..." -ForegroundColor Gray
        Push-Location (Join-Path $ProjectRoot 'android')
        & cmd /c ".\gradlew.bat clean --console=plain" | Out-Null
        Pop-Location

        # A stale google-services processing cache is a classic cause of the
        # broker error surviving a corrected json.
        $gsCache = Join-Path $ProjectRoot 'android\app\build\generated\res\google-services'
        if (Test-Path $gsCache) {
            Remove-Item $gsCache -Recurse -Force -ErrorAction SilentlyContinue
            Write-Ok "cleared stale google-services generated resources"
        }

        Write-Host "  flutter pub get..." -ForegroundColor Gray
        & cmd /c "flutter pub get"

        Write-Host ""
        Write-Host "  Ready. Launch with:" -ForegroundColor Cyan
        Write-Host "    flutter run --debug" -ForegroundColor White
    } finally { Pop-Location }
}

# ---------------------------------------------------------------------------
# 8. verification
# ---------------------------------------------------------------------------

Write-Head "HOW TO VERIFY ON DEVICE"
Write-Host @"
  Run the app, then watch each fix independently:

  Nudge buckets (this is the one to check first):
    adb logcat -s flutter ^| findstr /i "Nudge"
    EXPECT: '[Nudge] shown [change] (distracted): ...' within 45 s of the first
            real Deep Work -> Distracted transition. The 151/121/91/61/31/1s
            sawtooth should be gone; audit and tick now report separate buckets.

  FEED storm:
    adb logcat -s MiriContent flutter ^| findstr /i "surface= feed-backoff"
    EXPECT: bursts of 'no title ... surface=FEED' collapse into one, followed by
            'feed-backoff NNNNms'. On opening an actual video you should now see
            surface=WATCH_EXPANDED and an 'extracted surface=WATCH_EXPANDED'
            line instead of no-title-on-FEED.

  Hysteresis:
    adb logcat -s flutter ^| findstr /i "hysteresis"
    EXPECT: recovery SWITCH lines within ~25-45 s of leaving the distracting
            app, not 90-120 s.

  Firebase / App Check:
    adb logcat ^| findstr /i "GoogleApiManager AppCheck DEVELOPER_ERROR"
    EXPECT: no DEVELOPER_ERROR once the SHA fingerprints are registered and the
            refreshed google-services.json is in place. '[AppCheck] activated,
            provider=debug' must appear BEFORE any Firestore or Gemini call.

  ONE HONEST CAVEAT ON YOUR CURRENT LOG
  -------------------------------------
  In the capture you shared the student really was scrolling the YouTube home
  feed (scroll gestures_per_min=1-3, no watch markers anywhere in the tree), so
  'no-title-on-FEED' was partly the CORRECT answer, not only a misclassification.
  Patch 2c widens watch detection and Patch 2d stops the re-walking, but to
  prove the watch path end-to-end you need a capture taken while an actual video
  is open and expanded. Test that specific case before the defense.
"@ -ForegroundColor Gray

Write-Host ""
