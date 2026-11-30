<#
===============================================================================
 MIRI - apply_fixes.ps1
 Capstone defense patch set:
   MIRI-RT-01  Instant overlay reactivity (accessibility broadcast -> EventChannel
               -> Dart -> refresh(resetStability: true))
   MIRI-IDLE-02 Idle-in-productive-app heuristic override (no ML retraining)
   MIRI-CTX-03 Content-aware override placeholder (disabled, privacy-scoped)

 Files touched:
   android/app/src/main/kotlin/ph/edu/uc/miri/MiriAccessibilityService.kt
   android/app/src/main/kotlin/ph/edu/uc/miri/MainActivity.kt
   lib/services/system_bridge.dart
   lib/providers/focus_synthesis_providers.dart
   lib/services/miri_state_engine.dart

 Usage (from the repo root, the folder containing pubspec.yaml):
   .\apply_fixes.ps1
   .\apply_fixes.ps1 -DryRun          # show what would change, write nothing
   .\apply_fixes.ps1 -Force           # re-apply even if markers are present
   .\apply_fixes.ps1 -Root C:\Users\Charmagne\ecm

 Safety: every touched file is copied to .miri_backup_<timestamp>\ first.
 Each file is patched in memory and only written if EVERY anchor for that file
 matched exactly once. A file that fails is left byte-for-byte untouched.
===============================================================================
#>

[CmdletBinding()]
param(
    [string] $Root = (Get-Location).Path,
    [switch] $DryRun,
    [switch] $Force
)

$ErrorActionPreference = 'Stop'
Set-StrictMode -Version Latest

# ----------------------------------------------------------------------
# Infrastructure
# ----------------------------------------------------------------------

$script:Results  = New-Object System.Collections.ArrayList
$script:BackupIn = $null

function Write-Step   { param($m) Write-Host "  -> $m" -ForegroundColor DarkGray }
function Write-Ok     { param($m) Write-Host "  OK   $m" -ForegroundColor Green }
function Write-Skip   { param($m) Write-Host "  SKIP $m" -ForegroundColor Yellow }
function Write-Fail   { param($m) Write-Host "  FAIL $m" -ForegroundColor Red }

function Get-SourceFile {
    param([string] $RelPath)

    $full = Join-Path $Root $RelPath
    if (-not (Test-Path -LiteralPath $full)) {
        throw "File not found: $full"
    }
    $raw = [System.IO.File]::ReadAllText($full)
    [pscustomobject]@{
        Path = $full
        Rel  = $RelPath
        Eol  = if ($raw.Contains("`r`n")) { "CRLF" } else { "LF" }
        Text = $raw.Replace("`r`n", "`n")   # normalise; restored on save
    }
}

function Save-SourceFile {
    param($File, [string] $Text)

    $out = if ($File.Eol -eq 'CRLF') { $Text.Replace("`n", "`r`n") } else { $Text }
    # UTF-8 *without* BOM - a BOM in a .dart file breaks `dart format` diffs.
    $enc = New-Object System.Text.UTF8Encoding($false)
    [System.IO.File]::WriteAllText($File.Path, $out, $enc)
}

function Backup-SourceFile {
    param($File)

    if ($DryRun) { return }
    if (-not $script:BackupIn) {
        $stamp = Get-Date -Format 'yyyyMMdd_HHmmss'
        $script:BackupIn = Join-Path $Root ".miri_backup_$stamp"
        New-Item -ItemType Directory -Path $script:BackupIn -Force | Out-Null
    }
    $dest = Join-Path $script:BackupIn $File.Rel
    New-Item -ItemType Directory -Path (Split-Path $dest -Parent) -Force | Out-Null
    Copy-Item -LiteralPath $File.Path -Destination $dest -Force
}

<#
 Ordinal, non-regex, exactly-once replacement.
 Kotlin and Dart are full of regex metacharacters ($ { } ( ) [ ] . ? * |), so
 -replace is the wrong tool here: one stray brace silently matches nothing or
 the wrong span. IndexOf/Substring is literal and countable.
#>
function Edit-Once {
    param(
        [ref]    $Buffer,
        [string] $Anchor,
        [string] $Replacement,
        [string] $Label
    )

    $text  = $Buffer.Value
    $count = 0
    $i     = $text.IndexOf($Anchor, [System.StringComparison]::Ordinal)
    $first = $i
    while ($i -ge 0) {
        $count++
        $i = $text.IndexOf($Anchor, $i + 1, [System.StringComparison]::Ordinal)
    }

    if ($count -eq 0) { throw "anchor NOT FOUND for '$Label'. File left untouched." }
    if ($count -gt 1) { throw "anchor AMBIGUOUS ($count matches) for '$Label'. File left untouched." }

    $Buffer.Value = $text.Substring(0, $first) + $Replacement +
                    $text.Substring($first + $Anchor.Length)
    Write-Step "patched: $Label"
}

function Invoke-FilePatch {
    param(
        [string]      $RelPath,
        [string]      $Marker,      # idempotency sentinel
        [scriptblock] $Body         # receives [ref]$text
    )

    Write-Host ""
    Write-Host "[$RelPath]" -ForegroundColor Cyan
    try {
        $file = Get-SourceFile -RelPath $RelPath

        if ($file.Text.Contains($Marker) -and -not $Force) {
            Write-Skip "already patched (marker '$Marker' present). Use -Force to re-apply."
            [void]$script:Results.Add([pscustomobject]@{ File = $RelPath; Status = 'SKIPPED' })
            return
        }

        $text = $file.Text
        & $Body ([ref]$text)

        if ($DryRun) {
            Write-Ok "dry run - all anchors matched, nothing written."
        } else {
            Backup-SourceFile -File $file
            Save-SourceFile -File $file -Text $text
            Write-Ok "written ($($file.Eol) preserved, UTF-8 no BOM)."
        }
        [void]$script:Results.Add([pscustomobject]@{ File = $RelPath; Status = 'PATCHED' })
    }
    catch {
        Write-Fail $_.Exception.Message
        [void]$script:Results.Add([pscustomobject]@{ File = $RelPath; Status = 'FAILED' })
    }
}

# ----------------------------------------------------------------------
# Preflight
# ----------------------------------------------------------------------

Write-Host ""
Write-Host "===============================================================" -ForegroundColor White
Write-Host " MIRI defense patch  -  RT-01 / IDLE-02 / CTX-03" -ForegroundColor White
Write-Host "===============================================================" -ForegroundColor White
Write-Host " Root   : $Root"
Write-Host " Mode   : $(if ($DryRun) { 'DRY RUN' } else { 'APPLY' })$(if ($Force) { ' (forced)' } else { '' })"

if (-not (Test-Path -LiteralPath (Join-Path $Root 'pubspec.yaml'))) {
    Write-Host ""
    Write-Fail "No pubspec.yaml in '$Root'. cd into the Flutter project root, or pass -Root."
    exit 1
}

$required = @(
    'android\app\src\main\kotlin\ph\edu\uc\miri\MiriAccessibilityService.kt',
    'android\app\src\main\kotlin\ph\edu\uc\miri\MainActivity.kt',
    'lib\services\system_bridge.dart',
    'lib\providers\focus_synthesis_providers.dart',
    'lib\services\miri_state_engine.dart'
)
$missing = $required | Where-Object { -not (Test-Path -LiteralPath (Join-Path $Root $_)) }
if ($missing) {
    Write-Host ""
    Write-Fail "Missing expected files:"
    $missing | ForEach-Object { Write-Host "         $_" -ForegroundColor Red }
    exit 1
}

# ===========================================================================
# 1. MiriAccessibilityService.kt - broadcast the foreground app change
# ===========================================================================

Invoke-FilePatch -RelPath 'android\app\src\main\kotlin\ph\edu\uc\miri\MiriAccessibilityService.kt' `
                 -Marker 'ACTION_FOREGROUND_APP_CHANGED' -Body {
    param([ref] $t)

    # -- imports ----------------------------------------------------------------------
    Edit-Once -Buffer $t -Label 'import Intent' `
        -Anchor 'import android.accessibilityservice.AccessibilityService' `
        -Replacement @'
import android.accessibilityservice.AccessibilityService
import android.content.Intent
import android.util.Log
'@

    # -- companion contract ----------------------------------------------------------------------
    Edit-Once -Buffer $t -Label 'companion: broadcast contract + idle helpers' `
        -Anchor '        var currentActivePackage: String = ""' `
        -Replacement @'
        @Volatile
        var currentActivePackage: String = ""

        // -- MIRI-RT-01 ----------------------------------------------------------------------
        // Push, do not poll. LiveFocusNotifier still ticks every 30 s as a
        // safety net, but the instant the user leaves (or enters) an app this
        // broadcast fires and MainActivity relays it to Dart, so the overlay
        // reacts in one frame instead of up to 30 s later.
        //
        // The intent is package-scoped (setPackage) and delivered only to a
        // runtime receiver inside our own process - no exported component, no
        // new manifest permission, and no telemetry leaves the device. The
        // payload is a package name already visible to us via UsageStats.
        const val ACTION_FOREGROUND_APP_CHANGED =
            "ph.edu.uc.miri.ACTION_FOREGROUND_APP_CHANGED"
        const val EXTRA_PACKAGE          = "packageName"
        const val EXTRA_PREVIOUS_PACKAGE = "previousPackage"
        const val EXTRA_TIMESTAMP        = "timestamp"

        @Volatile
        var lastForegroundChangeAt: Long = 0L

        // Idle time of whatever is on screen right now, in ms; -1 if unknown.
        fun getCurrentIdleTimeMs(): Long = getIdleTimeMs(currentActivePackage)
'@

    # -- window-state-changed handler --------------------------------------
    Edit-Once -Buffer $t -Label 'onAccessibilityEvent: emit app-change broadcast' `
        -Anchor @'
        if (event.eventType == AccessibilityEvent.TYPE_WINDOW_STATE_CHANGED) {
            currentActivePackage = pkgName
        }
'@ `
        -Replacement @'
        if (event.eventType == AccessibilityEvent.TYPE_WINDOW_STATE_CHANGED) {
            if (pkgName != currentActivePackage && !isIgnoredPackage(pkgName)) {
                val now      = System.currentTimeMillis()
                val previous = currentActivePackage

                currentActivePackage   = pkgName
                lastForegroundChangeAt = now

                // Entering an app IS an interaction: the idle clock for the new
                // foreground app starts now, not at whenever the user last
                // touched it. Without this seed, reopening an app that was last
                // touched 20 min ago would read as instantly idle and trip the
                // MIRI-IDLE-02 override on arrival.
                lastInteractionMap[pkgName] = now

                broadcastAppChange(previous, pkgName, now)
            }
        }
'@

    # -- helpers ----------------------------------------------------------------------
    Edit-Once -Buffer $t -Label 'helpers: isIgnoredPackage + broadcastAppChange' `
        -Anchor '    override fun onInterrupt() {}' `
        -Replacement @'
    // Window events from our own overlay and from the system chrome are not
    // "the user switched apps". Without this filter, MIRI's own floating buddy
    // would retrigger classification every time it redraws.
    private fun isIgnoredPackage(pkg: String): Boolean =
        pkg.isBlank() ||
        pkg == packageName ||
        pkg == "com.android.systemui"

    private fun broadcastAppChange(previous: String, current: String, at: Long) {
        try {
            val intent = Intent(ACTION_FOREGROUND_APP_CHANGED).apply {
                setPackage(packageName)
                putExtra(EXTRA_PACKAGE, current)
                putExtra(EXTRA_PREVIOUS_PACKAGE, previous)
                putExtra(EXTRA_TIMESTAMP, at)
            }
            sendBroadcast(intent)
        } catch (e: Exception) {
            Log.w("MiriA11y", "app-change broadcast failed: " + e.message)
        }
    }

    override fun onInterrupt() {}
'@
}

# ===========================================================================
# 2. MainActivity.kt - relay the broadcast to Dart over an EventChannel
# ===========================================================================

Invoke-FilePatch -RelPath 'android\app\src\main\kotlin\ph\edu\uc\miri\MainActivity.kt' `
                 -Marker 'APP_EVENTS_CHANNEL' -Body {
    param([ref] $t)

    Edit-Once -Buffer $t -Label 'imports: BroadcastReceiver / IntentFilter / Handler / EventChannel' `
        -Anchor 'import android.provider.Settings' `
        -Replacement @'
import android.content.BroadcastReceiver
import android.content.IntentFilter
import android.os.Handler
import android.os.Looper
import android.provider.Settings
'@

    Edit-Once -Buffer $t -Label 'import EventChannel' `
        -Anchor 'import io.flutter.plugin.common.MethodChannel' `
        -Replacement @'
import io.flutter.plugin.common.EventChannel
import io.flutter.plugin.common.MethodChannel
'@

    Edit-Once -Buffer $t -Label 'fields: app-events channel + sink + receiver' `
        -Anchor '    private val ACCESSIBILITY_CHANNEL = "com.example.ecm/accessibility"' `
        -Replacement @'
    private val ACCESSIBILITY_CHANNEL = "com.example.ecm/accessibility"

    // MIRI-RT-01 - push channel for foreground-app changes.
    private val APP_EVENTS_CHANNEL = "com.example.ecm/app_events"

    private var appEventSink: EventChannel.EventSink? = null
    private var appChangeReceiver: BroadcastReceiver? = null
    private val mainHandler = Handler(Looper.getMainLooper())
'@

    Edit-Once -Buffer $t -Label 'configureFlutterEngine: register app-events channel' `
        -Anchor '        setupAccessibilityChannel(flutterEngine)
    }' `
        -Replacement @'
        setupAccessibilityChannel(flutterEngine)
        setupAppEventsChannel(flutterEngine)
    }
'@

    Edit-Once -Buffer $t -Label 'onDestroy: unregister receiver' `
        -Anchor '    override fun onDestroy() {
        activityScope.cancel()
        super.onDestroy()
    }' `
        -Replacement @'
    override fun onDestroy() {
        unregisterAppChangeReceiver()
        appEventSink = null
        activityScope.cancel()
        super.onDestroy()
    }
'@

    Edit-Once -Buffer $t -Label 'setupAppEventsChannel + receiver lifecycle' `
        -Anchor '    private fun setupAccessibilityChannel(flutterEngine: FlutterEngine) {' `
        -Replacement @'
    // ----------------------------------------------------------------------
    // MIRI-RT-01 - foreground-app changes are pushed to Dart, not polled.
    //
    // MiriAccessibilityService fires an in-process broadcast the millisecond
    // TYPE_WINDOW_STATE_CHANGED names a different package. We relay it over an
    // EventChannel so LiveFocusNotifier can re-classify immediately instead of
    // waiting out the remainder of its 30 s tick.
    //
    // The receiver is bound to the stream lifecycle (onListen/onCancel), so it
    // exists only while Dart is actually listening - no leak when the engine is
    // detached, and no work done while nothing consumes it.
    // ----------------------------------------------------------------------
    private fun setupAppEventsChannel(flutterEngine: FlutterEngine) {
        EventChannel(flutterEngine.dartExecutor.binaryMessenger, APP_EVENTS_CHANNEL)
            .setStreamHandler(object : EventChannel.StreamHandler {
                override fun onListen(arguments: Any?, events: EventChannel.EventSink?) {
                    appEventSink = events
                    registerAppChangeReceiver()
                }

                override fun onCancel(arguments: Any?) {
                    unregisterAppChangeReceiver()
                    appEventSink = null
                }
            })
    }

    private fun registerAppChangeReceiver() {
        if (appChangeReceiver != null) return

        val receiver = object : BroadcastReceiver() {
            override fun onReceive(context: Context?, intent: Intent?) {
                if (intent?.action != MiriAccessibilityService.ACTION_FOREGROUND_APP_CHANGED) return

                val pkg = intent.getStringExtra(MiriAccessibilityService.EXTRA_PACKAGE) ?: return
                val previous =
                    intent.getStringExtra(MiriAccessibilityService.EXTRA_PREVIOUS_PACKAGE) ?: ""
                val at = intent.getLongExtra(
                    MiriAccessibilityService.EXTRA_TIMESTAMP, System.currentTimeMillis()
                )

                val payload = mapOf(
                    "packageName"     to pkg,
                    "previousPackage" to previous,
                    "timestamp"       to at,
                    "idleMs"          to MiriAccessibilityService.getIdleTimeMs(pkg)
                )

                // EventSink is not thread-safe: it must be touched on the main
                // thread or the Flutter engine will assert in debug builds.
                mainHandler.post { appEventSink?.success(payload) }
            }
        }

        val filter = IntentFilter(MiriAccessibilityService.ACTION_FOREGROUND_APP_CHANGED)
        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.TIRAMISU) {
            registerReceiver(receiver, filter, Context.RECEIVER_NOT_EXPORTED)
        } else {
            @Suppress("UnspecifiedRegisterReceiverFlag")
            registerReceiver(receiver, filter)
        }
        appChangeReceiver = receiver
    }

    private fun unregisterAppChangeReceiver() {
        appChangeReceiver?.let {
            try {
                unregisterReceiver(it)
            } catch (e: IllegalArgumentException) {
                // Already gone (activity torn down twice) - nothing to do.
            }
        }
        appChangeReceiver = null
    }

    private fun setupAccessibilityChannel(flutterEngine: FlutterEngine) {
'@

    Edit-Once -Buffer $t -Label 'accessibility channel: getAmbientContext' `
        -Anchor '                "getCurrentPackage" -> {
                    result.success(MiriAccessibilityService.currentActivePackage)
                }' `
        -Replacement @'
                "getCurrentPackage" -> {
                    result.success(MiriAccessibilityService.currentActivePackage)
                }
                // MIRI-IDLE-02 - one round trip instead of three. Dart needs the
                // foreground package AND its idle time as a single consistent
                // reading; fetching them separately can straddle an app switch
                // and attribute app A's idle time to app B.
                "getAmbientContext" -> {
                    val pkg = MiriAccessibilityService.currentActivePackage
                    result.success(
                        mapOf(
                            "packageName"            to pkg,
                            "idleMs"                 to MiriAccessibilityService.getCurrentIdleTimeMs(),
                            "lastForegroundChangeAt" to MiriAccessibilityService.lastForegroundChangeAt,
                            "capturedAt"             to System.currentTimeMillis()
                        )
                    )
                }
'@
}

# ===========================================================================
# 3. system_bridge.dart - expose the stream + ambient reading to Dart
# ===========================================================================

Invoke-FilePatch -RelPath 'lib\services\system_bridge.dart' `
                 -Marker 'appSwitchStream' -Body {
    param([ref] $t)

    Edit-Once -Buffer $t -Label 'EventChannel + appSwitchStream + getAmbientContext' `
        -Anchor "  static const MethodChannel _accessibilityChannel = MethodChannel('com.example.ecm/accessibility');" `
        -Replacement @'
  static const MethodChannel _accessibilityChannel = MethodChannel('com.example.ecm/accessibility');

  // MIRI-RT-01 - native push channel for foreground-app changes.
  static const EventChannel _appEventsChannel = EventChannel(
    'com.example.ecm/app_events',
  );

  Stream<AppSwitchEvent>? _appSwitches;

  /// Fires the instant MiriAccessibilityService sees a new foreground package.
  ///
  /// Broadcast so several listeners (the classifier notifier and the ambient
  /// sampler) can share one native subscription; the receiver on the Kotlin
  /// side is registered on first listen and torn down on last cancel.
  ///
  /// Errors are swallowed to a debug line rather than surfaced: if the
  /// accessibility service is not enabled yet the stream simply never emits,
  /// and the 30 s poll continues to carry the app on its own.
  Stream<AppSwitchEvent> get appSwitchStream {
    _appSwitches ??= _appEventsChannel
        .receiveBroadcastStream()
        .map((dynamic e) => AppSwitchEvent.fromMap(e))
        .handleError((Object e) {
          debugPrint('[SystemBridge] app-switch stream error: $e');
        })
        .asBroadcastStream();
    return _appSwitches!;
  }

  /// A single consistent reading of "what is on screen and how long has it sat
  /// untouched". Returns [AmbientContext.unknown] when the accessibility
  /// service is off or has not seen a window event yet.
  Future<AmbientContext> getAmbientContext() async {
    try {
      final result = await _accessibilityChannel
          .invokeMethod<Map<Object?, Object?>>('getAmbientContext');
      if (result == null) return AmbientContext.unknown();
      return AmbientContext.fromMap(result);
    } catch (e) {
      debugPrint('[SystemBridge] Error reading ambient context: $e');
      return AmbientContext.unknown();
    }
  }
'@

    # Value types appended at end of file.
    $t.Value = $t.Value.TrimEnd() + @'


// =============================================================================
// MIRI-RT-01 / MIRI-IDLE-02 - native ambient value types
//
// Both carry package names and elapsed milliseconds only. No window titles, no
// text content, no URLs: nothing here can identify WHAT the student is reading,
// only THAT the screen has not been touched. That boundary is the thesis's
// privacy-first claim expressed in the type system.
// =============================================================================

class AppSwitchEvent {
  const AppSwitchEvent({
    required this.packageName,
    required this.previousPackage,
    required this.at,
    required this.idleMs,
  });

  final String packageName;
  final String previousPackage;
  final DateTime at;
  final int idleMs;

  factory AppSwitchEvent.fromMap(dynamic raw) {
    final map = (raw as Map).cast<Object?, Object?>();
    final ts = (map['timestamp'] as num?)?.toInt();
    return AppSwitchEvent(
      packageName: (map['packageName'] as String?) ?? '',
      previousPackage: (map['previousPackage'] as String?) ?? '',
      at: ts == null
          ? DateTime.now()
          : DateTime.fromMillisecondsSinceEpoch(ts),
      idleMs: (map['idleMs'] as num?)?.toInt() ?? -1,
    );
  }

  @override
  String toString() =>
      'AppSwitchEvent($previousPackage -> $packageName, idle=${idleMs}ms)';
}

class AmbientContext {
  const AmbientContext({
    required this.packageName,
    required this.idleMs,
    required this.capturedAt,
  });

  final String packageName;

  /// Milliseconds since the last click / scroll / text change in
  /// [packageName]. -1 when the accessibility service has never seen an
  /// interaction for it.
  final int idleMs;
  final DateTime capturedAt;

  factory AmbientContext.unknown() =>
      AmbientContext(packageName: '', idleMs: -1, capturedAt: DateTime.now());

  factory AmbientContext.fromMap(Map<Object?, Object?> map) {
    final captured = (map['capturedAt'] as num?)?.toInt();
    return AmbientContext(
      packageName: (map['packageName'] as String?) ?? '',
      idleMs: (map['idleMs'] as num?)?.toInt() ?? -1,
      capturedAt: captured == null
          ? DateTime.now()
          : DateTime.fromMillisecondsSinceEpoch(captured),
    );
  }

  bool get isKnown => packageName.isNotEmpty && idleMs >= 0;

  Duration get idle => Duration(milliseconds: idleMs < 0 ? 0 : idleMs);

  @override
  String toString() => 'AmbientContext($packageName, idle=${idleMs}ms)';
}
'@ + "`n"
}

# ===========================================================================
# 4. focus_synthesis_providers.dart - react to the push, sample ambient state
# ===========================================================================

Invoke-FilePatch -RelPath 'lib\providers\focus_synthesis_providers.dart' `
                 -Marker 'ambientSignalProvider' -Body {
    param([ref] $t)

    Edit-Once -Buffer $t -Label 'imports' `
        -Anchor "import 'package:flutter_riverpod/flutter_riverpod.dart';" `
        -Replacement @'
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../services/system_bridge.dart'; // SystemBridge, AppSwitchEvent
import '../ui/session_start_screen.dart'
    show
        kPrefWhitelistedApps,
        kPrefSessionWhitelistedApps,
        kPrefSessionStartTime,
        kPrefSessionDurationMin;
'@

    Edit-Once -Buffer $t -Label 'LiveFocusNotifier: switch-trigger fields' `
        -Anchor '  Timer? _timer;
  bool _started = false;
  bool _inFlight = false;' `
        -Replacement @'
  // -- Instant reactivity (MIRI-RT-01) ---------------------------------------
  // A 30 s poll means the buddy can be up to 30 s late to a deviation, which is
  // exactly what the panel flagged. The native app-switch push collapses that
  // to one frame. The throttle below fires on the LEADING edge (instant), then
  // coalesces any burst of switches inside the window into one trailing pass,
  // so app-hopping cannot spam the interpreter.
  static const Duration _switchThrottle = Duration(milliseconds: 1500);

  StreamSubscription<AppSwitchEvent>? _switchSub;
  Timer? _switchDebounce;
  DateTime _lastSwitchRefreshAt = DateTime.fromMillisecondsSinceEpoch(0);
  bool _queuedResetRefresh = false;

  Timer? _timer;
  bool _started = false;
  bool _inFlight = false;
'@

    Edit-Once -Buffer $t -Label 'start(): subscribe to native app-switch stream' `
        -Anchor '  void start() {
    if (_started || !mounted) return;
    _started = true;' `
        -Replacement @'
  void start() {
    if (_started || !mounted) return;
    _started = true;

    // Push path. Independent of the timer below: it survives a missed tick and
    // the timer survives an accessibility service that is switched off.
    _switchSub ??= SystemBridge.instance.appSwitchStream.listen(
      _onForegroundAppChanged,
      onError: (Object e) =>
          debugPrint('[LiveFocusNotifier] app-switch subscription error: $e'),
    );
'@

    Edit-Once -Buffer $t -Label 'refresh(): queue app-switch triggers hit mid-inference' `
        -Anchor '  Future<void> refresh({bool resetStability = false}) async {
    if (_inFlight || !mounted) return;
    _inFlight = true;' `
        -Replacement @'
  Future<void> refresh({bool resetStability = false}) async {
    if (!mounted) return;
    if (_inFlight) {
      // MIRI-RT-01 - an in-flight 30 s poll must not swallow an app-switch
      // trigger. Queue it and re-run the instant the current pass lands;
      // dropping it is what made the overlay look frozen after a fast switch.
      if (resetStability) _queuedResetRefresh = true;
      return;
    }
    _inFlight = true;
'@

    Edit-Once -Buffer $t -Label 'refresh(): drain queued trigger' `
        -Anchor '    } finally {
      _inFlight = false;
    }
  }' `
        -Replacement @'
    } finally {
      _inFlight = false;
      if (_queuedResetRefresh && mounted) {
        _queuedResetRefresh = false;
        scheduleMicrotask(() {
          if (mounted) refresh(resetStability: true);
        });
      }
    }
  }

  /// Native push handler - the foreground app just changed.
  ///
  /// resetStability: true is deliberate. The hysteresis EMA was accumulated
  /// against the PREVIOUS app's behaviour; carrying it across a context switch
  /// is what made MIRI hold "Deep Work" for a minute after the student opened
  /// TikTok. A new app is new evidence, not more of the old evidence.
  void _onForegroundAppChanged(AppSwitchEvent event) {
    if (!mounted) return;
    if (kDebugMode) {
      debugPrint('[LiveFocusNotifier] app-switch push: $event');
    }

    final now = DateTime.now();
    if (now.difference(_lastSwitchRefreshAt) >= _switchThrottle) {
      _lastSwitchRefreshAt = now;
      _switchDebounce?.cancel();
      refresh(resetStability: true); // leading edge - immediate
    } else {
      // Trailing edge - whatever app the student settles on gets classified.
      _switchDebounce?.cancel();
      _switchDebounce = Timer(_switchThrottle, () {
        if (!mounted) return;
        _lastSwitchRefreshAt = DateTime.now();
        refresh(resetStability: true);
      });
    }
  }
'@

    Edit-Once -Buffer $t -Label 'dispose(): tear down subscription' `
        -Anchor '  @override
  void dispose() {
    _timer?.cancel();
    super.dispose();
  }' `
        -Replacement @'
  @override
  void dispose() {
    _timer?.cancel();
    _switchDebounce?.cancel();
    _switchSub?.cancel();
    _switchSub = null;
    super.dispose();
  }
'@

    Edit-Once -Buffer $t -Label 'ambientSignalProvider + notifier' `
        -Anchor '// =============================================================================
// The engine instance - stateless, const-constructed, reused.
// =============================================================================' `
        -Replacement @'
// =============================================================================
// ambientSignalProvider (MIRI-IDLE-02) - "is the screen open but the student
// gone?"
//
// The ANN only sees aggregate usage over the window: time in whitelisted apps,
// app count, switch rate, time of day. A student who opens WPS Office and then
// stares out the window looks IDENTICAL to a student deep in a document -
// whitelisted duration climbs, switch rate is zero. That is not a model defect
// and it is not fixable by retraining on the same seven features; the signal
// simply is not in the feature vector.
//
// So it is supplied here, out of band, from AccessibilityService interaction
// timestamps, and applied as a documented heuristic override in
// MiriStateEngine. The model is untouched - train/serve parity is preserved and
// the raw softmax is still logged.
//
// Sampled every 20 s (and on every app switch) because idle time GROWS without
// any event to announce it: crossing the 3-minute threshold generates nothing
// to listen for, so it has to be observed.
// =============================================================================

final ambientSignalProvider =
    StateNotifierProvider<AmbientSignalNotifier, AmbientSignal?>((ref) {
      final notifier = AmbientSignalNotifier();
      final signedIn =
          ref.watch(authStateProvider).value?.uid.isNotEmpty ?? false;
      if (signedIn) notifier.start();
      return notifier;
    });

class AmbientSignalNotifier extends StateNotifier<AmbientSignal?> {
  AmbientSignalNotifier() : super(null);

  static const Duration _sampleInterval = Duration(seconds: 20);
  static const Duration _whitelistTtl = Duration(seconds: 60);

  Timer? _timer;
  StreamSubscription<AppSwitchEvent>? _switchSub;
  bool _started = false;
  bool _sampling = false;

  Set<String> _whitelistCache = const <String>{};
  DateTime _whitelistLoadedAt = DateTime.fromMillisecondsSinceEpoch(0);

  void start() {
    if (_started || !mounted) return;
    _started = true;

    _sample();
    _timer = Timer.periodic(_sampleInterval, (_) => _sample());
    _switchSub ??= SystemBridge.instance.appSwitchStream.listen(
      (_) => _sample(),
      onError: (Object e) =>
          debugPrint('[AmbientSignal] switch subscription error: $e'),
    );
  }

  Future<void> _sample() async {
    if (_sampling || !mounted) return;
    _sampling = true;
    try {
      final ctx = await SystemBridge.instance.getAmbientContext();
      if (!mounted) return;

      if (!ctx.isKnown) {
        state = null; // accessibility off / nothing observed yet
        return;
      }

      final whitelist = await _whitelist();
      if (!mounted) return;

      state = AmbientSignal(
        foregroundPackage: ctx.packageName,
        idleMs: ctx.idleMs,
        isWhitelistedApp: whitelist.contains(ctx.packageName),
        capturedAt: ctx.capturedAt,
      );
    } catch (e) {
      debugPrint('[AmbientSignal] sample error: $e');
    } finally {
      _sampling = false;
    }
  }

  /// Standing whitelist, plus the session picks while a session is live.
  ///
  /// MUST mirror MLService._SessionContext.load() - same keys, same expiry
  /// rule - or the override would call an app "productive" that the classifier
  /// counted as non-whitelisted. Cached for 60 s: this runs every 20 s and
  /// SharedPreferences is a platform round trip.
  Future<Set<String>> _whitelist() async {
    final now = DateTime.now();
    if (now.difference(_whitelistLoadedAt) < _whitelistTtl) {
      return _whitelistCache;
    }
    try {
      final prefs = await SharedPreferences.getInstance();
      final standing =
          prefs.getStringList(kPrefWhitelistedApps)?.toSet() ?? <String>{};
      final sessionPicks =
          prefs.getStringList(kPrefSessionWhitelistedApps)?.toSet() ??
          <String>{};

      final startMs = prefs.getInt(kPrefSessionStartTime);
      final durationMin = prefs.getInt(kPrefSessionDurationMin) ?? 0;

      var sessionLive = false;
      if (startMs != null) {
        final start = DateTime.fromMillisecondsSinceEpoch(startMs);
        final expiry = start.add(
          Duration(minutes: durationMin == 0 ? 60 : durationMin + 5),
        );
        sessionLive = DateTime.now().isBefore(expiry);
      }

      _whitelistCache = sessionLive ? standing.union(sessionPicks) : standing;
      _whitelistLoadedAt = now;
    } catch (e) {
      debugPrint('[AmbientSignal] whitelist load error: $e');
    }
    return _whitelistCache;
  }

  @override
  void dispose() {
    _timer?.cancel();
    _switchSub?.cancel();
    _switchSub = null;
    super.dispose();
  }
}

// =============================================================================
// The engine instance - stateless, const-constructed, reused.
// =============================================================================
'@

    Edit-Once -Buffer $t -Label 'miriSynthesisProvider: feed ambient signal to engine' `
        -Anchor '    history: ref.watch(recentRecordsProvider).value ?? const [],
  );' `
        -Replacement @'
    history: ref.watch(recentRecordsProvider).value ?? const [],
    ambient: ref.watch(ambientSignalProvider),
  );
'@
}

# ===========================================================================
# 5. miri_state_engine.dart - heuristic override layer
# ===========================================================================

Invoke-FilePatch -RelPath 'lib\services\miri_state_engine.dart' `
                 -Marker 'HeuristicOverride' -Body {
    param([ref] $t)

    Edit-Once -Buffer $t -Label 'AmbientSignal + HeuristicOverride types' `
        -Anchor '// ===========================================================================
// MiriSynthesis
// ===========================================================================' `
        -Replacement @'
// ===========================================================================
// AmbientSignal (MIRI-IDLE-02) - out-of-band evidence the ANN cannot see
//
// Seven features go into the model: session_duration,
// whitelisted_app_duration, non_whitelisted_app_duration, app_count,
// app_switch_rate, tod_sin, tod_cos. None of them can distinguish "writing in
// WPS Office" from "WPS Office is open and untouched" - both show rising
// whitelisted duration and a flat switch rate. The distinguishing evidence is
// the interaction timestamp, which lives in AccessibilityService, not in the
// feature vector.
//
// Carrying it here (rather than adding an eighth feature) keeps train/serve
// parity intact: the deployed model is byte-identical to the one the CV
// numbers were computed on.
// ===========================================================================
class AmbientSignal {
  const AmbientSignal({
    required this.foregroundPackage,
    required this.idleMs,
    required this.isWhitelistedApp,
    required this.capturedAt,
  });

  /// Package on screen at [capturedAt].
  final String foregroundPackage;

  /// Milliseconds since the last click / scroll / text change in that package.
  /// Negative when unknown - treated as "no evidence", never as "idle".
  final int idleMs;

  /// True when the package is on the standing or session whitelist, i.e. the
  /// classifier is counting this time as whitelisted_app_duration.
  final bool isWhitelistedApp;

  final DateTime capturedAt;

  Duration get idle => Duration(milliseconds: idleMs < 0 ? 0 : idleMs);

  bool get hasIdleEvidence => foregroundPackage.isNotEmpty && idleMs >= 0;
}

// ===========================================================================
// HeuristicOverride - which rule (if any) outranked the model this pass
// ===========================================================================
enum HeuristicOverride {
  /// The model's verdict stands.
  none,

  /// Whitelisted app, no interaction past the warn threshold -> At-Risk.
  idleInProductiveApp,

  /// Whitelisted app, no interaction past the escalation threshold ->
  /// Distracted.
  idleProlongedInProductiveApp,

  /// Reserved for MIRI-CTX-03. Never emitted while the feature flag is off.
  contentAware,
}

extension HeuristicOverrideLabel on HeuristicOverride {
  bool get isActive => this != HeuristicOverride.none;

  String get label => switch (this) {
    HeuristicOverride.none => 'Model',
    HeuristicOverride.idleInProductiveApp => 'Idle (heuristic)',
    HeuristicOverride.idleProlongedInProductiveApp =>
      'Prolonged idle (heuristic)',
    HeuristicOverride.contentAware => 'Content-aware (heuristic)',
  };
}

/// Result of the override pass. [classOverride] is null when the model wins.
class HeuristicVerdict {
  const HeuristicVerdict({
    this.classOverride,
    this.kind = HeuristicOverride.none,
    this.reason,
    this.idleMinutes = 0,
  });

  static const HeuristicVerdict none = HeuristicVerdict();

  final MiriFocusClass? classOverride;
  final HeuristicOverride kind;
  final String? reason;
  final int idleMinutes;

  bool get isActive => kind.isActive && classOverride != null;
}

// ===========================================================================
// MiriSynthesis
// ===========================================================================
'@

    Edit-Once -Buffer $t -Label 'MiriSynthesis: override fields' `
        -Anchor '    required this.forecast,
    required this.generatedAt,
  });' `
        -Replacement @'
    required this.forecast,
    required this.generatedAt,
    this.heuristicOverride = HeuristicOverride.none,
    this.overrideReason,
    this.modelFocusClass,
  });
'@

    Edit-Once -Buffer $t -Label 'MiriSynthesis: override accessors' `
        -Anchor '  final FocusForecast forecast;
  final DateTime generatedAt;
}' `
        -Replacement @'
  final FocusForecast forecast;
  final DateTime generatedAt;

  // -- MIRI-IDLE-02 provenance ----------------------------------------------------------------------
  // The UI and the debug card must be able to say WHY a verdict was reached.
  // [focusClass] is what MIRI acted on; [modelFocusClass] is what the ANN
  // actually predicted. When they differ, a heuristic outranked it, and
  // [overrideReason] carries the human-readable justification for the panel.
  final HeuristicOverride heuristicOverride;
  final String? overrideReason;
  final MiriFocusClass? modelFocusClass;

  bool get isHeuristicOverride => heuristicOverride.isActive;

  /// Confidence is left as the MODEL reported it even when overridden - it
  /// describes the softmax, not the heuristic. Read it together with
  /// [isHeuristicOverride] rather than on its own.
  double get modelConfidence => confidence;
}
'@

    Edit-Once -Buffer $t -Label 'engine: idle thresholds + content-aware flag' `
        -Anchor '  const MiriStateEngine({
    this.priorSmoothingK = 5.0,
    this.minRecordsForBlend = 3,
    this.observedDominantThreshold = 0.7,
    this.driftConcernThreshold = 0.45,
  });' `
        -Replacement @'
  const MiriStateEngine({
    this.priorSmoothingK = 5.0,
    this.minRecordsForBlend = 3,
    this.observedDominantThreshold = 0.7,
    this.driftConcernThreshold = 0.45,
    this.idleWarnThreshold = const Duration(minutes: 3),
    this.idleEscalationThreshold = const Duration(minutes: 8),
  });

  // -- MIRI-IDLE-02 thresholds ----------------------------------------------------------------------
  // 3 min: long enough to clear normal reading pauses (a student reading a
  // page of a PDF scrolls well inside 3 min), short enough that the nudge
  // still lands while the session is recoverable.
  // 8 min: at this point the student has almost certainly left the desk, so
  // the verdict escalates from At-Risk (orange, "notice a drift") to
  // Distracted (red). Both are exposed as constructor parameters so the unit
  // suite can compress them without waiting out real minutes.
  final Duration idleWarnThreshold;
  final Duration idleEscalationThreshold;
'@

    Edit-Once -Buffer $t -Label 'synthesize(): apply override before emotion derivation' `
        -Anchor '  MiriSynthesis synthesize({
    required FocusSnapshot snapshot,
    ScheduleBlock? currentBlock,
    Chronotype? chronotype,
    required List<AlignmentRecord> history,
    DateTime? now,
  }) {
    final clock = now ?? DateTime.now();
    final inCognitiveBlock = currentBlock?.type.isHighCognitive ?? false;

    final emotion = _deriveEmotion(
      focusClass: snapshot.focusClass,
      focusState: snapshot.state,
      inCognitiveBlock: inCognitiveBlock,
    );' `
        -Replacement @'
  MiriSynthesis synthesize({
    required FocusSnapshot snapshot,
    ScheduleBlock? currentBlock,
    Chronotype? chronotype,
    required List<AlignmentRecord> history,
    AmbientSignal? ambient,
    DateTime? now,
  }) {
    final clock = now ?? DateTime.now();
    final inCognitiveBlock = currentBlock?.type.isHighCognitive ?? false;

    // -- HEURISTIC OVERRIDE LAYER (MIRI-IDLE-02) ---------------------------
    // Runs BEFORE emotion derivation so the override propagates through the
    // whole chain: emotion -> BLE command -> overlay face -> headline. If it
    // ran after, the ESP32 would keep showing the green PROUD face while the
    // UI text said the student was idle.
    final override = resolveOverride(snapshot: snapshot, ambient: ambient);
    final effectiveClass = override.classOverride ?? snapshot.focusClass;
    final effectiveState =
        override.classOverride?.asFocusState ?? snapshot.state;

    final emotion = _deriveEmotion(
      focusClass: effectiveClass,
      focusState: effectiveState,
      inCognitiveBlock: inCognitiveBlock,
    );
'@

    Edit-Once -Buffer $t -Label 'synthesize(): emit override-aware synthesis' `
        -Anchor '    return MiriSynthesis(
      focusClass: snapshot.focusClass,
      focusState: snapshot.state,
      confidence: snapshot.confidence,
      buddyEmotion: emotion,
      buddyCommand: buddyCommandFor(emotion),
      headline: _headlineFor(
        emotion: emotion,
        focusClass: snapshot.focusClass,
        currentBlock: currentBlock,
        forecast: forecast,
        clock: clock,
      ),
      isScheduledCognitiveBlock: inCognitiveBlock,
      forecast: forecast,
      generatedAt: clock,
    );
  }' `
        -Replacement @'
    return MiriSynthesis(
      focusClass: effectiveClass,
      focusState: effectiveState,
      confidence: snapshot.confidence,
      buddyEmotion: emotion,
      buddyCommand: buddyCommandFor(emotion),
      headline: _headlineFor(
        emotion: emotion,
        focusClass: effectiveClass,
        currentBlock: currentBlock,
        forecast: forecast,
        clock: clock,
        override: override,
      ),
      isScheduledCognitiveBlock: inCognitiveBlock,
      forecast: forecast,
      generatedAt: clock,
      heuristicOverride: override.kind,
      overrideReason: override.reason,
      modelFocusClass: snapshot.focusClass,
    );
  }

  // ----------------------------------------------------------------------
  // HEURISTIC OVERRIDE RESOLUTION (MIRI-IDLE-02 / MIRI-CTX-03)
  // ----------------------------------------------------------------------
  //
  // Deliberately public and pure: the unit suite drives it directly, and the
  // defense panel can be walked through it line by line. Rules, in order:
  //
  //   1. No model verdict yet          -> no override (nothing to override).
  //   2. No idle evidence              -> no override (unknown != idle).
  //   3. Non-whitelisted foreground    -> no override. The model already
  //      handles distraction apps correctly; overriding there would be
  //      double-counting, and idling inside TikTok is still not studying.
  //   4. Whitelisted + idle >= escalation -> Distracted.
  //   5. Whitelisted + idle >= warn       -> At-Risk.
  //   6. Whitelisted + already Distracted/At-Risk -> leave the model's verdict
  //      alone; the override only ever makes the reading more conservative, it
  //      never upgrades a drift class back to Deep Work.
  //
  // Rule 6 is the honest framing for the defense: this layer can only lower a
  // verdict, so it cannot inflate the reported accuracy of the system.
  HeuristicVerdict resolveOverride({
    required FocusSnapshot snapshot,
    AmbientSignal? ambient,
  }) {
    // MIRI-CTX-03 placeholder gets first refusal, then the idle rules.
    final contentAware = contentAwareOverride(ambient);
    if (contentAware.isActive) return contentAware;

    if (snapshot.focusClass == null) return HeuristicVerdict.none;
    if (ambient == null || !ambient.hasIdleEvidence) {
      return HeuristicVerdict.none;
    }
    if (!ambient.isWhitelistedApp) return HeuristicVerdict.none;

    final idle = ambient.idle;
    if (idle < idleWarnThreshold) return HeuristicVerdict.none;

    // Never override a verdict that is already at or below the target.
    final current = snapshot.focusClass!;
    if (current == MiriFocusClass.distracted) return HeuristicVerdict.none;

    final minutes = idle.inMinutes;

    if (idle >= idleEscalationThreshold) {
      return HeuristicVerdict(
        classOverride: MiriFocusClass.distracted,
        kind: HeuristicOverride.idleProlongedInProductiveApp,
        idleMinutes: minutes,
        reason:
            'Heuristic override: ${ambient.foregroundPackage} is whitelisted '
            'and in the foreground, but there has been no interaction for '
            '$minutes min (>= ${idleEscalationThreshold.inMinutes} min). '
            'Model said ${current.label}.',
      );
    }

    if (current == MiriFocusClass.atRisk) return HeuristicVerdict.none;

    return HeuristicVerdict(
      classOverride: MiriFocusClass.atRisk,
      kind: HeuristicOverride.idleInProductiveApp,
      idleMinutes: minutes,
      reason:
          'Heuristic override: ${ambient.foregroundPackage} is whitelisted and '
          'in the foreground, but there has been no interaction for $minutes '
          'min (>= ${idleWarnThreshold.inMinutes} min). '
          'Model said ${current.label}.',
    );
  }

  // ----------------------------------------------------------------------
  // MIRI-CTX-03 - CONTENT-AWARE OVERRIDE (PLACEHOLDER, DISABLED BY DESIGN)
  // ----------------------------------------------------------------------
  //
  // The scenario the panel raised: a student on YouTube watching a recorded
  // lecture is doing academic work, while the same student on YouTube watching
  // short-form entertainment is not. The package name is identical in both
  // cases, so neither the feature vector nor this engine can tell them apart.
  //
  // WHY THIS IS A STUB AND NOT AN IMPLEMENTATION
  //
  // Resolving that ambiguity requires reading WHAT is on screen - the video
  // title, the channel, or the URL - via AccessibilityNodeInfo traversal or a
  // browser accessibility hook. That crosses the line this study is built on.
  // MIRI's privacy claim (Ch.1; Findings #1) is that behavioural inference runs
  // entirely on-device on METADATA: which package, for how long, how often
  // switched. Content extraction changes the data class from "usage metadata"
  // to "the substance of what the student reads and watches", which:
  //
  //   * breaks the stated scope of the ethics clearance and the consent form
  //     the participants signed, which cover usage telemetry only;
  //   * would require capturing text from arbitrary apps, including messaging
  //     and banking, since an accessibility traversal cannot be scoped to one
  //     domain by intent alone;
  //   * survives no honest defense of "privacy-first" even with on-device
  //     processing, because the capture itself is the exposure - local storage
  //     is a mitigation, not an exemption.
  //
  // So the hook exists, the rule table is written, and the flag stays false.
  // Flipping it is a scope decision for a future study with its own ethics
  // review, not a code change. That is the answer to give the panel.
  //
  // To demonstrate the mechanism live, set [kContentAwareOverridesEnabled] to
  // true and feed a hint through [debugContentHint]; nothing in the shipping
  // path ever populates it.
  static const bool kContentAwareOverridesEnabled = false;

  /// Injected only by tests / the defense demo. Always null in production -
  /// there is no code path that reads content to fill it.
  static String? debugContentHint;

  /// What the rules WOULD look like, kept concrete so the design is reviewable.
  static const Map<String, Map<String, MiriFocusClass>> kContentAwareRules =
      <String, Map<String, MiriFocusClass>>{
        'com.google.android.youtube': <String, MiriFocusClass>{
          'lecture': MiriFocusClass.shallowWork,
          'tutorial': MiriFocusClass.shallowWork,
          'entertainment': MiriFocusClass.distracted,
          'shorts': MiriFocusClass.distracted,
        },
      };

  HeuristicVerdict contentAwareOverride(AmbientSignal? ambient) {
    if (!kContentAwareOverridesEnabled) return HeuristicVerdict.none;
    if (ambient == null) return HeuristicVerdict.none;

    final hint = debugContentHint;
    if (hint == null || hint.isEmpty) return HeuristicVerdict.none;

    final rules = kContentAwareRules[ambient.foregroundPackage];
    final target = rules?[hint.toLowerCase()];
    if (target == null) return HeuristicVerdict.none;

    return HeuristicVerdict(
      classOverride: target,
      kind: HeuristicOverride.contentAware,
      reason:
          'Content-aware override (DEMO ONLY): ${ambient.foregroundPackage} '
          'tagged "$hint" -> ${target.label}. Disabled in shipping builds; see '
          'MIRI-CTX-03 notes on privacy scope.',
    );
  }
'@

    Edit-Once -Buffer $t -Label '_headlineFor: override-aware copy' `
        -Anchor '  String _headlineFor({
    required BuddyEmotion emotion,
    required MiriFocusClass? focusClass,
    required ScheduleBlock? currentBlock,
    required FocusForecast forecast,
    required DateTime clock,
  }) {
    final inCognitiveBlock = currentBlock?.type.isHighCognitive ?? false;' `
        -Replacement @'
  String _headlineFor({
    required BuddyEmotion emotion,
    required MiriFocusClass? focusClass,
    required ScheduleBlock? currentBlock,
    required FocusForecast forecast,
    required DateTime clock,
    HeuristicVerdict override = HeuristicVerdict.none,
  }) {
    final inCognitiveBlock = currentBlock?.type.isHighCognitive ?? false;

    // An override headline must not quote the class the model produced - the
    // whole point is that the model was wrong about this window.
    if (override.isActive) {
      switch (override.kind) {
        case HeuristicOverride.idleInProductiveApp:
          return 'Still there? \u2014 ${override.idleMinutes} min without a tap.';
        case HeuristicOverride.idleProlongedInProductiveApp:
          return 'Screen open, nothing moving \u2014 ${override.idleMinutes} min idle.';
        case HeuristicOverride.contentAware:
          return 'Content check \u2014 this looks off-plan.';
        case HeuristicOverride.none:
          break;
      }
    }
'@
}

# ----------------------------------------------------------------------
# Summary
# ----------------------------------------------------------------------

Write-Host ""
Write-Host "===============================================================" -ForegroundColor White
Write-Host " SUMMARY" -ForegroundColor White
Write-Host "===============================================================" -ForegroundColor White
$script:Results | ForEach-Object {
    $colour = switch ($_.Status) {
        'PATCHED' { 'Green' }
        'SKIPPED' { 'Yellow' }
        default   { 'Red' }
    }
    Write-Host ("  {0,-8} {1}" -f $_.Status, $_.File) -ForegroundColor $colour
}

$failed = @($script:Results | Where-Object { $_.Status -eq 'FAILED' })

if ($script:BackupIn) {
    Write-Host ""
    Write-Host " Backups: $script:BackupIn" -ForegroundColor DarkGray
    Write-Host " Rollback: Copy-Item '$script:BackupIn\*' -Destination '$Root' -Recurse -Force" -ForegroundColor DarkGray
}

Write-Host ""
if ($failed.Count -gt 0) {
    Write-Host " $($failed.Count) file(s) FAILED - those files were not modified." -ForegroundColor Red
    Write-Host " Most likely cause: that section was hand-edited since the dump." -ForegroundColor Red
    exit 1
}

Write-Host " Next:" -ForegroundColor White
Write-Host "   flutter analyze"
Write-Host "   flutter test"
Write-Host "   flutter run          # full rebuild - Kotlin changed, hot reload will not pick it up"
Write-Host ""
Write-Host " No new packages and no new manifest permissions were introduced." -ForegroundColor DarkGray
exit 0
