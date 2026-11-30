// lib/providers/focus_synthesis_providers.dart
//
// Wiring ONLY. All synthesis types (MiriSynthesis, BuddyEmotion, FocusForecast)
// and all decision logic live in services/miri_state_engine.dart - this file
// must not redefine them, or the tabs see duplicate definitions.
//
// Exposes three providers the UI consumes:
//   * liveFocusSnapshotProvider - polls the on-device classifier (FocusSnapshot?)
//   * miriStateEngineProvider   - the stateless MiriStateEngine instance
//   * miriSynthesisProvider     - the fused verdict (MiriSynthesis?), null until
//                                 the first inference resolves ("Calibrating...")
//
// HYSTERESIS (ML-01 fix) - the raw classifier is untouched (train/serve
// parity preserved); stabilisation happens at the PUBLISH layer:
//   1. An exponential moving average is kept over the full 4-class softmax
//      distribution across polls (alpha = 0.45 -> ~2-poll memory).
//   2. The COMMITTED class only switches when the EMA of the challenger
//      leads the incumbent by >= _switchMargin (0.12) AND at least _minDwell
//      (60 s = 2 polls) has elapsed since the last switch.
//   3. "Observing" (guard-tripped / empty) snapshots pass through unmodified
//      and do not update the EMA - no signal is not evidence of a switch.
// Defense framing: this is standard debounce/hysteresis on a classifier
// output stream; the model's per-window verdict is unchanged and still
// logged raw in debug output.
// -----------------------------------------------------------------------------

import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../services/system_bridge.dart'; // SystemBridge, AppSwitchEvent
import '../services/system_bridge_content.dart'; // ContentChannel
import '../providers/ble_provider.dart'; // BUDDY-TEST-01: TriggerEmotionCommandDirect
import '../ui/session_start_screen.dart'
    show
        kPrefWhitelistedApps,
        kPrefSessionWhitelistedApps,
        kPrefSessionStartTime,
        kPrefSessionDurationMin;

import '../services/miri_state_engine.dart'; // MiriStateEngine, MiriSynthesis
import '../services/ml_service.dart'; // MLService, FocusSnapshot, MiriFocusClass
import '../services/content_evaluator.dart'; // ContentEvaluator
import '../services/content_models.dart'; // ContentVerdict
import '../providers/content_providers.dart'; // contentSignalProvider
import '../models/content_signal.dart' show MiriContentSignal; // MIRI-DEFENSE-B4
import '../services/demo_focus_engine.dart'; // MIRI-DEMO-01: demoModeEnabledProvider, demoSynthesisProvider, DemoExhibitMode
import 'providers.dart'; // mlServiceProvider, authStateProvider,
//   currentScheduleBlockProvider, chronotypeProvider, recentRecordsProvider
import 'session_timer_providers.dart'; // PILOT-TMR-02
import '../services/miri_time_scale.dart'; // MIRI-DEFENSE-D1
import 'package:flutter/material.dart' show TimeOfDay; // MIRI-DEFENSE-T1
import '../models/schedule_model.dart'; // MIRI-DEFENSE-T1: ScheduleBlock
import 'active_session_provider.dart'; // MIRI-DEFENSE-T1: activeSessionProvider

// =============================================================================
// focusContextBlockProvider (MIRI-DEFENSE-T1) - the plan MIRI judges against.
//
// A study block and a focus timer are two ways of saying "I am studying now":
// the block is planned ahead, the timer is started on the spot. Before this,
// only the block counted. A focus timer outside any block was treated as free
// time, so drift showed the grey "Free time" face instead of At-Risk and
// Distracted, and Chrome / YouTube titles were never judged ("not judging: no
// schedule block right now"). On-device test, Nov 30: the timer run of
// MIRI_DEMO_RUN.ps1 never showed At-Risk or Distracted for exactly this reason.
//
// Rules, in order:
//   1. Pomodoro break        -> null (a break is not study; no-nag rule).
//   2. A study-type block    -> that block (unchanged behaviour).
//   3. A focus timer running -> a study block named after the timer's task.
//   4. Otherwise             -> whatever block covers now (may be null).
// =============================================================================
final focusContextBlockProvider = Provider<ScheduleBlock?>((ref) {
  if (ref.watch(pomodoroOnBreakProvider)) return null;
  final block = ref.watch(currentScheduleBlockProvider);
  if (block != null && block.type.isHighCognitive) return block;
  final session = ref.watch(activeSessionProvider);
  if (session == null) return block;
  return miriTimerAsBlock(session);
});

/// MIRI-DEFENSE-T1 - a running focus timer, expressed as the study block it
/// stands for. Pure, so the unit suite can check it directly.
ScheduleBlock miriTimerAsBlock(ActiveSession s) {
  final label = s.taskLabel.trim();
  return ScheduleBlock(
    id: 'timer-${s.activityId}',
    type: ScheduleBlockType.study,
    startTime: TimeOfDay.fromDateTime(s.startTime),
    endTime: TimeOfDay.fromDateTime(s.plannedEnd),
    label: label.isEmpty ? null : label,
  );
}

// =============================================================================
// contentVerdictProvider (MIRI-CTX-06) - live content-aware verdict, feeding
// MiriStateEngine.contentAwareOverride() the same way ambientSignalProvider
// feeds the idle heuristic. Null whenever there is nothing actionable to say
// -- resolveOverride already treats null as "no override".
//
// Uses the REAL current schedule block's goal (ScheduleBlock.displayLabel),
// not a hardcoded string -- this is the production caller ContentEvaluator
// was missing; main.dart's debug harness is a separate, independent log line.
// =============================================================================
final contentVerdictProvider = StreamProvider<ContentVerdict?>((ref) {
  final controller = StreamController<ContentVerdict?>();
  var closed = false;

  // MIRI-CTX-10 -- hold the last actionable verdict across a transient miss.
  //
  // refresh() runs every 5 s. It used to emit null on EVERY pass where the
  // signal was momentarily not evaluable: a YouTube mid-roll ad frame, a
  // dup-hash skip, MIRI itself in the foreground. Each null dropped the
  // content override for one synthesis pass, so the face snapped from cyan
  // back to red and the next pass put it back -- a flap every few seconds
  // while the student sat still, studying. The verdict had not expired; this
  // provider had merely stopped mentioning it.
  //
  // Same rule HeldFocusNotifier already applies to the ML snapshot, for the
  // same reason, in the same words: no signal is not evidence of a change.
  //
  // TTL is deliberately short and there is NO title-hash check. If the student
  // switches to different content and the new title cannot be evaluated, the
  // old verdict can survive for up to holdTtl. That is the cost of the fix and
  // it is bounded; the flap it removes was continuous.
  ContentVerdict? held;
  var loggedNoGoal = false; // MIRI-DEFENSE-B5
  var heldAt = DateTime.fromMillisecondsSinceEpoch(0);
  // MIRI-DEFENSE-B4: scaled; 45 s production, 9 s at 5x.
  final holdTtl = MiriTimeScale.scale(const Duration(seconds: 45));

  void publish(ContentVerdict v) {
    // MIRI-DEFENSE-B5 - one release-visible line per new judgement.
    final h = held;
    if (h == null ||
        h.packageName != v.packageName ||
        h.titleHash != v.titleHash ||
        h.category != v.category) {
      debugPrint(
        '[CTX] verdict ${v.packageName}: ${v.category} '
        '${(v.confidence * 100).round()}% related=${v.related} '
        'via ${v.source.name}',
      );
    }
    held = v;
    heldAt = DateTime.now();
    if (!closed) controller.add(v);
  }

  /// This pass produced nothing. Re-state the held verdict if it is still
  /// inside its TTL, otherwise admit there is no signal.
  void publishHeldOrNull() {
    if (closed) return;
    final h = held;
    if (h != null && DateTime.now().difference(heldAt) <= holdTtl) {
      controller.add(h);
      return;
    }
    held = null;
    controller.add(null);
  }

  Future<void> refresh() async {
    if (closed) return;
    final signal = ref.read(contentSignalProvider).valueOrNull;
    // MIRI-DEFENSE-B4 - same app, different content (feed, new title/host):
    // the held verdict described something the student has left. Drop it so
    // it is not re-published every 5 s for the rest of its hold.
    final h = held;
    if (signal != null &&
        h != null &&
        signal.packageName == h.packageName &&
        (signal.surface.toUpperCase() == 'FEED' ||
            (signal.titleHash != 0 && signal.titleHash != h.titleHash))) {
      held = null;
    }
    if (signal == null || !signal.worthEvaluating) {
      publishHeldOrNull();
      return;
    }
    // MIRI-DEFENSE-T1 - a focus timer's task is a goal too.
    final goal = ref.read(focusContextBlockProvider)?.displayLabel ?? '';
    if (goal.isEmpty) {
      if (!loggedNoGoal) {
        loggedNoGoal = true;
        debugPrint('[CTX] not judging: no study block or focus timer right now');
      }
      publishHeldOrNull();
      return;
    }
    loggedNoGoal = false;
    final verdict = await ContentEvaluator.instance.evaluate(
      signal: signal.toContentSignal(),
      blockGoal: goal,
    );
    if (verdict.isActionable) {
      publish(verdict);
    } else {
      publishHeldOrNull();
    }
  }

  refresh();
  final timer = Timer.periodic(const Duration(seconds: 5), (_) => refresh());

  ref.onDispose(() {
    closed = true;
    timer.cancel();
    controller.close();
  });

  return controller.stream;
});

// =============================================================================
// liveFocusSnapshotProvider - the SINGLE canonical poller of the classifier.
// =============================================================================

final liveFocusSnapshotProvider =
    StateNotifierProvider<LiveFocusNotifier, FocusSnapshot?>((ref) {
      final ml = ref.watch(mlServiceProvider);
      final notifier = LiveFocusNotifier(ml: ml);

      // GRAY-01 - feed the live content verdict into the classifier's feature
      // builder. listen(), not watch(): a new verdict must NOT rebuild this
      // provider, or every title change would tear down the notifier and
      // reset the hysteresis EMA.
      ref.listen<AsyncValue<ContentVerdict?>>(
        contentVerdictProvider,
        (_, next) => ml.setContentVerdict(next.valueOrNull),
        fireImmediately: true,
      );
      // MIRI-DEFENSE-B4 - the student left the judged content in the same app.
      ref.listen<AsyncValue<MiriContentSignal>>(contentSignalProvider, (_, next) {
        final s = next.valueOrNull;
        if (s == null) return;
        ml.noteContentChange(
          packageName: s.packageName,
          surface: s.surface,
          titleHash: s.titleHash,
        );
      });
      final signedIn =
          ref.watch(authStateProvider).value?.uid.isNotEmpty ?? false;
      if (signedIn) notifier.start();
      // DOUBLE-DISPOSE FIX - StateNotifierProvider disposes the notifier it
      // returns automatically on every rebuild/teardown; no manual hook.
      return notifier;
    });

class LiveFocusNotifier extends StateNotifier<FocusSnapshot?> {
  LiveFocusNotifier({required MLService ml}) : _ml = ml, super(null);

  final MLService _ml;

  // MIRI-RT-03 - 30 s of dead time sat on top of every hysteresis gate below.
  // MIRI-DEFENSE-D1 - every timing below is divided by MiriTimeScale.factor
  // in Accelerated Demo Mode (factor 1.0 = production, unchanged).
  static Duration get _pollInterval =>
      MiriTimeScale.scale(const Duration(seconds: 20));
  static Duration get _firstPollDelay =>
      MiriTimeScale.scale(const Duration(seconds: 5));

  // -- Hysteresis tuning (ML-01) ---------------------------------------------
  static const double _emaAlpha = 0.45; // weight of the newest poll

  // MIRI-RT-02 — ASYMMETRIC hysteresis.
  //
  // Escalation (any class -> At-Risk / Distracted) and recovery (drift -> work)
  // are not the same decision and must not share a threshold. Holding a stale
  // "Deep Work" for two minutes while the student is on TikTok is the failure
  // the panel saw; holding "Distracted" for an extra minute costs nothing.
  static const double _switchMargin = 0.09; // recovery: EMA lead required
  // Still ~2.5x the escalation dwell, so recovery stays the conservative
  // direction - it is no longer two whole polls of dead time as well.
  static Duration get _minDwell =>
      MiriTimeScale.scale(const Duration(seconds: 25)); // recovery
  static const double _escalateMargin = 0.04; // escalation into drift
  static Duration get _escalateDwell =>
      MiriTimeScale.scale(const Duration(seconds: 10)); // escalation dwell

  /// The two classes that mean "attention is going / gone". Escalating into
  /// either one is what the overlay, the nudge and the ESP32 all react to.
  static bool _isDriftClass(MiriFocusClass c) =>
      c == MiriFocusClass.distracted || c == MiriFocusClass.atRisk;

  final Map<MiriFocusClass, double> _ema = <MiriFocusClass, double>{};
  MiriFocusClass? _committed;
  DateTime _lastSwitchAt = DateTime.fromMillisecondsSinceEpoch(0);

  // -- Instant reactivity (MIRI-RT-01) ---------------------------------------
  // A 30 s poll means the buddy can be up to 30 s late to a deviation, which is
  // exactly what the panel flagged. The native app-switch push collapses that
  // to one frame. The throttle below fires on the LEADING edge (instant), then
  // coalesces any burst of switches inside the window into one trailing pass,
  // so app-hopping cannot spam the interpreter.
  static const Duration _switchThrottle = Duration(milliseconds: 1500);

  StreamSubscription<AppSwitchEvent>? _switchSub;

  // MIRI-RT-03 - the second push path. A new YouTube/Chrome title is new
  // evidence about what the student is doing, exactly like an app switch, and
  // it used to wait for the next 30 s poll to be noticed.
  StreamSubscription<int>? _contentSub;

  Timer? _switchDebounce;
  DateTime _lastSwitchRefreshAt = DateTime.fromMillisecondsSinceEpoch(0);
  bool _queuedResetRefresh = false;

  Timer? _timer;
  bool _started = false;
  bool _inFlight = false;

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
    // MIRI-DEFENSE-D1 - one-shot, self-re-arming poll instead of a fixed
    // Timer.periodic, so switching Accelerated Demo Mode on or off changes
    // the cadence on the very next tick without restarting the notifier.
    _timer = Timer(_firstPollDelay, _pollTick);
  }

  void _pollTick() {
    if (!mounted) return;
    refresh();
    _timer = Timer(_pollInterval, _pollTick);
  }

  /// Number of interpreter runs since start - shown by the AI Inspector so a
  /// panelist can watch the count climb while the app is in the background.
  int inferenceCount = 0;

  /// Re-arm the poll immediately (used when the time scale changes).
  void retime() {
    if (!mounted || !_started) return;
    _timer?.cancel();
    _timer = Timer(const Duration(milliseconds: 200), _pollTick);
  }

  /// Public so a just-started/ended focus session (or pull-to-refresh) can
  /// force an immediate re-classification instead of waiting for the next
  /// tick. Context changes (session start/end) also reset the hysteresis so
  /// the buddy reacts promptly to the mode switch.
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
    try {
      if (resetStability) _resetHysteresis();
      final snap = await _ml.getCurrentFocusState();
      inferenceCount++;
      if (mounted) state = _stabilize(snap);
    } catch (e) {
      debugPrint('[LiveFocusNotifier] refresh error: $e');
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

  void _resetHysteresis() {
    _ema.clear();
    _committed = null;
    _lastSwitchAt = DateTime.fromMillisecondsSinceEpoch(0);
  }

  /// Debounces class transitions. The raw snapshot is passed through when
  /// (a) it carries no class (Observing), or (b) its class already matches
  /// the committed class. Otherwise a copy is emitted with the committed
  /// class substituted, so downstream emotion/BLE dispatch sees a stable
  /// stream while the raw softmax remains available in classProbabilities.
  FocusSnapshot _stabilize(FocusSnapshot raw) {
    // MIRI-BOOTH-01 - Booth Demo Mode: no smoothing at all. The booth verdict
    // comes from demo_focus_engine.dart, but anything still reading the live
    // classifier (LiveModelCard) must show the raw window in real time, and
    // the EMA must not carry stale booth-time evidence back into live mode.
    if (DemoExhibitMode.isActive) {
      _resetHysteresis();
      return raw;
    }
    final cls = raw.focusClass;
    if (cls == null) return raw; // Observing - no evidence, no EMA update.

    // 1. EMA over the full distribution.
    for (final c in MiriFocusClass.values) {
      final p = raw.classProbabilities[c] ?? 0.0;
      final prev = _ema[c];
      _ema[c] = prev == null ? p : _emaAlpha * p + (1 - _emaAlpha) * prev;
    }

    // 2. Candidate = argmax of the smoothed distribution.
    MiriFocusClass candidate = cls;
    double best = -1;
    _ema.forEach((c, v) {
      if (v > best) {
        best = v;
        candidate = c;
      }
    });

    // 3. Commit rules: first verdict commits immediately; thereafter a
    //    challenger needs both a margin lead and elapsed dwell.
    final now = DateTime.now();
    if (_committed == null) {
      _committed = candidate;
      _lastSwitchAt = now;
    } else if (candidate != _committed) {
      final lead = (_ema[candidate] ?? 0) - (_ema[_committed] ?? 0);
      // Escalating = moving from a working class into a drift class. Cheap.
      // Anything else (including drift -> drift) keeps the strict gate.
      final escalating =
          _isDriftClass(candidate) && !_isDriftClass(_committed!);
      final margin = escalating ? _escalateMargin : _switchMargin;
      final dwellFloor = escalating ? _escalateDwell : _minDwell;
      final dwellOk = now.difference(_lastSwitchAt) >= dwellFloor;
      if (lead >= margin && dwellOk) {
        if (kDebugMode) {
          debugPrint(
            '[LiveFocusNotifier] hysteresis SWITCH '
            '${_committed!.label} \u2192 ${candidate.label} '
            '(lead=${lead.toStringAsFixed(3)})',
          );
        }
        _committed = candidate;
        _lastSwitchAt = now;
      } else if (kDebugMode) {
        debugPrint(
          '[LiveFocusNotifier] hysteresis HOLD ${_committed!.label} '
          '(raw=${cls.label}, lead=${((_ema[candidate] ?? 0) - (_ema[_committed] ?? 0)).toStringAsFixed(3)}, '
          'dwell=${now.difference(_lastSwitchAt).inSeconds}s)',
        );
      }
    }

    final committed = _committed!;
    if (committed == raw.focusClass) return raw;

    // Re-emit with the committed class; everything else stays raw so debug
    // surfaces (ModelStatusCard) still see the true softmax.
    return FocusSnapshot(
      state: committed.asFocusState,
      confidence: (_ema[committed] ?? raw.confidence).clamp(0.0, 1.0),
      timestamp: raw.timestamp,
      usageStats: raw.usageStats,
      posture: raw.posture,
      dominantCategory: raw.dominantCategory,
      distractionMinutes: raw.distractionMinutes,
      productiveMinutes: raw.productiveMinutes,
      modelVersion: raw.modelVersion,
      isStubInference: raw.isStubInference,
      focusClass: committed,
      classProbabilities: raw.classProbabilities,
      featureVector: raw.featureVector,
    );
  }

  @override
  void dispose() {
    _timer?.cancel();
    _switchDebounce?.cancel();
    _switchSub?.cancel();
    _switchSub = null;
    _contentSub?.cancel();
    _contentSub = null;
    super.dispose();
  }
}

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

final miriStateEngineProvider = Provider<MiriStateEngine>(
  (ref) => const MiriStateEngine(),
);

// =============================================================================
// miriSynthesisProvider - the fused verdict every tab watches.
// =============================================================================

// =============================================================================
// heldFocusSnapshotProvider (MIRI-HOLD-01) - the last snapshot that carried a
// real class.
//
// WHY THIS EXISTS
// The OOD guard in MLService returns Observing when the 5-minute window holds
// less than ~157 s of foreground time. That is the right call for the model.
// But the window is starved by things that say nothing about focus - most
// obviously, MIRI itself is in _kExcludedFromWindow, so a student who opens
// MIRI and reads the Buddy tab watches their own evidence drain away:
//
//   total=126s -> Observing    (face reverts to grey idle)
//   total=156s -> Observing
//   total=186s -> Distracted   (three minutes later)
//
// Nothing here masks that. LiveFocusNotifier still publishes Observing, the
// raw softmax is still logged, TC-U29 is untouched. This layer only refuses to
// let the COMPANION forget what it last knew, and it stamps the age on every
// held verdict so nothing is ever presented as fresher than it is.
// =============================================================================

final heldFocusSnapshotProvider =
    StateNotifierProvider<HeldFocusNotifier, FocusSnapshot?>((ref) {
      final notifier = HeldFocusNotifier();
      ref.listen<FocusSnapshot?>(liveFocusSnapshotProvider, (previous, next) {
        notifier.offer(next);
      }, fireImmediately: true);
      return notifier;
    });

class HeldFocusNotifier extends StateNotifier<FocusSnapshot?> {
  HeldFocusNotifier() : super(null);

  /// How long a verdict stays usable after the window that produced it.
  /// Matched to the observation window itself: beyond one full window of no
  /// evidence, MIRI genuinely does not know, and should say so.
  static Duration get holdTtl =>
      MiriTimeScale.scale(const Duration(minutes: 5)); // MIRI-DEFENSE-D1

  /// Remembers only snapshots that actually carry a class. Observing windows
  /// are ignored rather than overwriting a good reading with an empty one.
  void offer(FocusSnapshot? snap) {
    if (!mounted) return;
    if (snap == null || snap.focusClass == null) return;
    state = snap;
  }
}

// =============================================================================
// miriSynthesisProvider - the fused verdict every tab watches.
// =============================================================================

// =============================================================================
// testEmotionOverrideProvider (BUDDY-TEST-01) - manual "Test Reactions" panel
// on the Buddy tab (debug builds only). When set, miriSynthesisProvider shows
// and dispatches exactly this emotion - to the app's own face AND to the
// physical Buddy over BLE - instead of whatever the live/demo engine would
// say, so clicking "Proud" on the Buddy tab moves the in-app face and the
// hardware together, on the same frame. Cleared back to null ("Resume live")
// from the same panel.
// =============================================================================
final testEmotionOverrideProvider = StateProvider<BuddyEmotion?>((ref) => null);

MiriFocusClass? _focusClassForTestEmotion(BuddyEmotion e) => switch (e) {
  BuddyEmotion.proud => MiriFocusClass.deepWork,
  BuddyEmotion.focused => MiriFocusClass.shallowWork,
  BuddyEmotion.concerned => MiriFocusClass.atRisk,
  BuddyEmotion.alert => MiriFocusClass.distracted,
  BuddyEmotion.neutral => null, // MIRI-5STATE-01
};

final FocusForecast _testOverrideForecast = FocusForecast(
  predictedDriftRiskByHour: List<double>.filled(24, 0.0),
  peakDriftHour: null,
  peakFocusHour: null,
  basis: ForecastBasis.chronotypePrior,
  confidence: 0,
  sampleSize: 0,
  distinctDays: 0,
);

final miriSynthesisProvider = Provider<MiriSynthesis?>((ref) {
  // BUDDY-TEST-01 - manual override from the Buddy tab's Test Reactions
  // panel wins over everything else, including Demo Mode: an explicit click
  // is the most specific signal there is. The app's own face and the
  // physical Buddy both come from this same provider, so this one check
  // keeps them in lock-step automatically.
  final testOverride = ref.watch(testEmotionOverrideProvider);
  if (testOverride != null) {
    return MiriSynthesis(
      focusClass: _focusClassForTestEmotion(testOverride),
      focusState: FocusState.insufficient,
      confidence: 0,
      buddyEmotion: testOverride,
      buddyCommand: TriggerEmotionCommandDirect(testOverride.esp32Index),
      headline: 'Manual test \u2014 ${testOverride.label}.',
      isScheduledCognitiveBlock: false,
      forecast: _testOverrideForecast,
      generatedAt: DateTime.now(),
    );
  }

  // MIRI-DEMO-01 - exhibit/demo deterministic override. Checked first and
  // watched, so flipping Settings > Demo Mode swaps the whole pipeline on
  // the next frame; the ML classifier below is simply not consulted while
  // this is on.
  // MIRI-LADDER-01 - the live verdict, with the Intention-Action Gap timing
  // (At-Risk first, Distracted after 60 s). See driftLadderProvider below.
  final base = ref.watch(demoModeEnabledProvider)
      ? ref.watch(demoSynthesisProvider)
      : ref.watch(driftLadderProvider);

  // MIRI-SYNC-01 - the Buddy's head was touched during a drift. The Buddy
  // has already calmed itself to FOCUSED, so the app follows it for a
  // minute instead of disagreeing with the robot on the desk.
  if (base != null &&
      base.buddyEmotion.isIntervention &&
      ref.watch(buddyAckProvider)) {
    return _acknowledged(base);
  }
  return base;
});

// =============================================================================
// buddyAckProvider (MIRI-SYNC-01) - true for kBuddyAckFor after a head touch.
// =============================================================================

// MIRI-DEFENSE-D1: scaled like every other live timer, so a head touch in
// Accelerated Demo Mode holds FOCUSED for 12 s, not a whole minute.
Duration get kBuddyAckFor => MiriTimeScale.scale(const Duration(seconds: 60));

final buddyAckProvider = StateNotifierProvider<BuddyAckNotifier, bool>(
  (ref) => BuddyAckNotifier(),
);

class BuddyAckNotifier extends StateNotifier<bool> {
  BuddyAckNotifier() : super(false);
  Timer? _t;

  void acknowledge() {
    _t?.cancel();
    state = true;
    _t = Timer(kBuddyAckFor, () {
      if (mounted) state = false;
    });
    debugPrint('[BuddySync] touch acknowledged for ${kBuddyAckFor.inSeconds}s');
  }

  @override
  void dispose() {
    _t?.cancel();
    super.dispose();
  }
}

MiriSynthesis _acknowledged(MiriSynthesis s) => MiriSynthesis(
  focusClass: MiriFocusClass.shallowWork,
  focusState: MiriFocusClass.shallowWork.asFocusState,
  confidence: s.confidence,
  buddyEmotion: BuddyEmotion.focused,
  buddyCommand: TriggerEmotionCommandDirect(BuddyEmotion.focused.esp32Index),
  headline: 'You patted MIRI \u2014 back to it. MIRI checks again in a minute.',
  isScheduledCognitiveBlock: s.isScheduledCognitiveBlock,
  forecast: s.forecast,
  generatedAt: s.generatedAt,
  heuristicOverride: HeuristicOverride.buddyAck,
  overrideReason:
      'Buddy head touched: drift acknowledged for ${kBuddyAckFor.inSeconds} s. '
      'Before the touch MIRI showed ${s.buddyEmotion.label}.',
  modelFocusClass: s.modelFocusClass,
  isHeldVerdict: s.isHeldVerdict,
  observedAt: s.observedAt,
);

/// MIRI-LADDER-01 - the live pipeline's verdict BEFORE the escalation ladder:
/// classifier (held if starved) -> MiriStateEngine.synthesize(). This is what
/// miriSynthesisProvider returned before the ladder existed.
final engineSynthesisProvider = Provider<MiriSynthesis?>((ref) {
  final live = ref.watch(liveFocusSnapshotProvider);
  final held = ref.watch(heldFocusSnapshotProvider);

  // Live wins whenever it has an opinion. The hold is a fallback, never a
  // replacement, and it expires.
  var snapshot = live;
  var isHeld = false;

  if (live == null || live.focusClass == null) {
    if (held != null &&
        DateTime.now().difference(held.timestamp) <= HeldFocusNotifier.holdTtl) {
      snapshot = held;
      isHeld = true;
      if (kDebugMode) {
        final age = DateTime.now().difference(held.timestamp).inSeconds;
        debugPrint(
          '[MiriSynthesis] holding ${held.focusClass?.label} '
          '(${age}s old) - live window is below the guard floor',
        );
      }
    }
  }

  if (snapshot == null) return null;

  final engine = ref.watch(miriStateEngineProvider);
  return engine.synthesize(
    snapshot: snapshot,
    // PILOT-TMR-02: a Pomodoro break is not a planned cognitive block, so
    // the existing no-nag rule applies (drift -> neutral, never nudged).
    // MIRI-DEFENSE-T1: a running focus timer counts as a study block.
    currentBlock: ref.watch(focusContextBlockProvider),
    chronotype: ref.watch(chronotypeProvider),
    history: ref.watch(recentRecordsProvider).value ?? const [],
    ambient: ref.watch(ambientSignalProvider),
    contentVerdict: ref.watch(contentVerdictProvider).valueOrNull,
    isHeldVerdict: isHeld,
  );
});

// =============================================================================
// driftLadderProvider (MIRI-LADDER-01 + MIRI-DEFENSE-A2) - the 4-tier focus
// hierarchy, enforced in BOTH directions for the live pipeline.
//
//   Rungs, worst to best:  Distracted(0) < At-Risk(1) < Shallow Work(2) < Deep Work(3)
//
//   DOWN (fast - the cost of a late warning is high):
//     drift starts inside a study block (from Deep Work OR Shallow Work)
//       -> At-Risk (CONCERNED, byte 3) at once
//     the model still says Distracted kDriftEscalateAfter (60 s) later
//       -> Distracted (ALERT, byte 4)
//     model says Shallow Work while Deep Work is shown -> Shallow Work at once
//
//   UP (earned - the cost of a premature "all clear" is a lost warning):
//     one rung per kRecoveryStep (20 s) of the model staying better:
//       Distracted -> At-Risk -> Shallow Work -> Deep Work
//     a regression during the climb drops straight back (the DOWN rules).
//
//   Outside a study block the ladder never touches the verdict.
//
// This is classic asymmetric hysteresis (a Schmitt trigger on the state
// stream): escalate on thin evidence, de-escalate only on sustained evidence.
// It is the post-processing layer of the framework (Ch. 4, Fig. 5), not a
// second classifier: it can delay a class, never invent one. The model's own
// argmax is carried in modelFocusClass and shown raw on the AI Inspector and
// the Live model card, so a panelist can always see "model says X, MIRI shows
// Y because rung Z has to hold for N more seconds".
//
// Every duration is divided by MiriTimeScale.factor in Accelerated Demo Mode.
// =============================================================================

const Duration kDriftEscalateAfterProduction = Duration(seconds: 60);
const Duration kRecoveryStepProduction = Duration(seconds: 20);

/// After this long without any classified reading, the remembered rung is
/// forgotten and the next reading starts a fresh ladder.
const Duration kLadderMemoryProduction = Duration(minutes: 5);

Duration get kDriftEscalateAfter =>
    MiriTimeScale.scale(kDriftEscalateAfterProduction);
/// MIRI-DEFENSE-A3 - never shorter than the Buddy's slowest state reaction.
///
/// Firmware 3.1 plays each state change as a BLOCKING sequence (vibration,
/// ring, babble, then servos one at a time): about 5.2 s for At-Risk and
/// Deep Work, 2.3 s for Shallow Work. It keeps ONE pending emotion slot, so a
/// second command that arrives mid-sequence overwrites the first. If rungs
/// were 4 s apart (5x of 20 s), the physical Buddy could skip a rung the app
/// is showing. 6 s keeps every rung visible on the hardware; production
/// (20 s) is unaffected.
const Duration kBuddyReactionFloor = Duration(seconds: 6);

Duration get kRecoveryStep =>
    MiriTimeScale.scale(kRecoveryStepProduction, floor: kBuddyReactionFloor);
Duration get kLadderMemory => MiriTimeScale.scale(kLadderMemoryProduction);

const String kHeadlineAtRisk = 'At-Risk \u2014 notice a little focus drift.';
const String kHeadlineDistracted = 'Distracted \u2014 off-plan for a while.';
const String kHeadlineRecoverFromDistracted =
    'Coming back \u2014 MIRI wants to see it hold a little longer.';
const String kHeadlineRecoverToAtRisk =
    'Recovering \u2014 heading back toward the plan.';
const String kHeadlineRecoverToShallow =
    'Back on plan \u2014 settling in before Deep Work.';

/// Rung of a class on the 4-tier ladder (0 = worst).
int focusRung(MiriFocusClass c) => switch (c) {
  MiriFocusClass.distracted => 0,
  MiriFocusClass.atRisk => 1,
  MiriFocusClass.shallowWork => 2,
  MiriFocusClass.deepWork => 3,
};

const List<MiriFocusClass> kFocusLadder = <MiriFocusClass>[
  MiriFocusClass.distracted,
  MiriFocusClass.atRisk,
  MiriFocusClass.shallowWork,
  MiriFocusClass.deepWork,
];

final driftLadderProvider =
    StateNotifierProvider<DriftLadderNotifier, MiriSynthesis?>((ref) {
      final n = DriftLadderNotifier(ref.read(miriStateEngineProvider));
      ref.listen<MiriSynthesis?>(
        engineSynthesisProvider,
        (_, next) => n.offer(next),
        fireImmediately: true,
      );
      return n;
    });

class DriftLadderNotifier extends StateNotifier<MiriSynthesis?> {
  DriftLadderNotifier(this._engine, {DateTime Function()? clock})
    : _clock = clock ?? DateTime.now,
      super(null);

  final MiriStateEngine _engine;
  final DateTime Function() _clock;

  DateTime? _driftSince;
  MiriSynthesis? _last;
  Timer? _promote;

  /// The rung currently SHOWN (null = no ladder history in this block).
  int? _shown;
  DateTime _shownSince = DateTime.fromMillisecondsSinceEpoch(0);
  DateTime _lastClassifiedAt = DateTime.fromMillisecondsSinceEpoch(0);
  Duration? _nextStepIn;

  /// When the current drift began, or null when not drifting.
  DateTime? get driftSince => _driftSince;

  /// The class currently shown on the ladder, or null.
  MiriFocusClass? get shownClass => _shown == null ? null : kFocusLadder[_shown!];

  /// When the shown rung was entered.
  DateTime get shownSince => _shownSince;

  /// Time until the next automatic rung change, or null when none is due.
  Duration? get nextStepIn => _nextStepIn;

  static bool _isDrift(MiriFocusClass? c) =>
      c == MiriFocusClass.atRisk || c == MiriFocusClass.distracted;

  /// Re-run the ladder on the last engine verdict (timer / tests).
  void reevaluate() => offer(_last);

  void _resetLadder() {
    if (_driftSince != null || _shown != null) {
      debugPrint('[DriftLadder] reset');
    }
    _driftSince = null;
    _shown = null;
    _nextStepIn = null;
  }

  void offer(MiriSynthesis? s) {
    if (!mounted) return;
    _last = s;
    _promote?.cancel();
    _promote = null;
    _nextStepIn = null;
    final now = _clock();

    // Outside a study block: the ladder is off and forgets everything.
    if (s != null && !s.isScheduledCognitiveBlock) {
      _resetLadder();
      state = s;
      return;
    }

    // No classified reading this pass: pass it through but REMEMBER the rung,
    // so a brief Observing gap cannot let Distracted jump straight to Deep
    // Work when the next reading arrives. Forgotten after kLadderMemory.
    final cls = s?.focusClass;
    if (s == null || cls == null) {
      if (now.difference(_lastClassifiedAt) > kLadderMemory) _resetLadder();
      state = s;
      return;
    }
    if (_shown != null && now.difference(_lastClassifiedAt) > kLadderMemory) {
      _resetLadder();
    }
    _lastClassifiedAt = now;

    // 1. The rung the model is asking for, after the escalation grace.
    if (_isDrift(cls)) {
      if (_driftSince == null) {
        _driftSince = now;
        debugPrint('[DriftLadder] drift started (${cls.label})');
      }
    }
    var desired = focusRung(cls);
    Duration? escalateIn;
    if (cls == MiriFocusClass.distracted) {
      final age = now.difference(_driftSince!);
      if (age < kDriftEscalateAfter) {
        desired = focusRung(MiriFocusClass.atRisk);
        escalateIn = kDriftEscalateAfter - age;
      }
    }

    // 2. Step limiting.
    final prev = _shown;
    if (prev == null) {
      _shown = desired; // first reading in this block: nothing to ramp from
      _shownSince = now;
    } else if (desired < prev) {
      _shown = desired; // DOWN: immediate (Distracted is already graded)
      _shownSince = now;
    } else if (desired > prev) {
      final held = now.difference(_shownSince);
      if (held >= kRecoveryStep) {
        _shown = prev + 1; // UP: exactly one rung
        _shownSince = now;
      }
    }
    final shown = _shown!;

    // A drift episode ends once a WORKING rung is shown again, so the next
    // drift restarts the 60 s escalation from zero.
    if (shown >= focusRung(MiriFocusClass.shallowWork)) _driftSince = null;

    if (prev != shown) {
      debugPrint(
        '[DriftLadder] ${prev == null ? "start" : kFocusLadder[prev].label} '
        '-> ${kFocusLadder[shown].label} (model=${cls.label})',
      );
    }

    // 3. Timers: whichever comes first - the escalation second, or the
    //    moment the current rung has held long enough to climb.
    Duration? next = escalateIn;
    if (desired > shown) {
      final left = kRecoveryStep - now.difference(_shownSince);
      final stepIn = left.isNegative ? Duration.zero : left;
      next = (next == null || stepIn < next) ? stepIn : next;
    }
    if (next != null) {
      _nextStepIn = next;
      _promote = Timer(
        next + const Duration(milliseconds: 50),
        reevaluate,
      );
    }

    // 4. Publish.
    final shownCls = kFocusLadder[shown];
    if (shownCls == cls) {
      state = _isDrift(cls) ? _relabel(s) : s;
    } else if (escalateIn != null && shownCls == MiriFocusClass.atRisk) {
      state = _graded(s, escalateIn);
      debugPrint(
        '[DriftLadder] model=Distracted -> showing At-Risk '
        '(${escalateIn.inSeconds}s to escalate)',
      );
    } else {
      state = _ramped(s, shownCls);
    }
  }

  BuddyEmotion _emotionFor(MiriFocusClass c) => switch (c) {
    MiriFocusClass.deepWork => BuddyEmotion.proud,
    MiriFocusClass.shallowWork => BuddyEmotion.focused,
    MiriFocusClass.atRisk => BuddyEmotion.concerned,
    MiriFocusClass.distracted => BuddyEmotion.alert,
  };

  /// Distracted inside the first minute -> At-Risk, provenance kept.
  MiriSynthesis _graded(MiriSynthesis s, Duration left) {
    final from = s.heuristicOverride.isActive
        ? s.heuristicOverride.label
        : 'Model';
    return MiriSynthesis(
      focusClass: MiriFocusClass.atRisk,
      focusState: MiriFocusClass.atRisk.asFocusState,
      confidence: s.confidence,
      buddyEmotion: BuddyEmotion.concerned,
      buddyCommand: _engine.buddyCommandFor(BuddyEmotion.concerned),
      headline: kHeadlineAtRisk,
      isScheduledCognitiveBlock: true,
      forecast: s.forecast,
      generatedAt: s.generatedAt,
      heuristicOverride: HeuristicOverride.driftGrace,
      overrideReason:
          'Escalation ladder: $from said Distracted; shown as At-Risk for '
          'the first ${kDriftEscalateAfter.inSeconds} s of drift '
          '(${left.inSeconds} s left).'
          '${s.overrideReason == null ? '' : ' ${s.overrideReason}'}',
      modelFocusClass: s.modelFocusClass,
      isHeldVerdict: s.isHeldVerdict,
      observedAt: s.observedAt,
    );
  }

  /// MIRI-DEFENSE-A2 - the model is already better than the shown rung; the
  /// ladder is holding the climb to one rung per kRecoveryStep.
  MiriSynthesis _ramped(MiriSynthesis s, MiriFocusClass shown) {
    final emotion = _emotionFor(shown);
    final from = s.heuristicOverride.isActive
        ? s.heuristicOverride.label
        : 'Model';
    final headline = switch (shown) {
      MiriFocusClass.distracted => kHeadlineRecoverFromDistracted,
      MiriFocusClass.atRisk => kHeadlineRecoverToAtRisk,
      _ => kHeadlineRecoverToShallow,
    };
    final wait = _nextStepIn?.inSeconds ?? kRecoveryStep.inSeconds;
    return MiriSynthesis(
      focusClass: shown,
      focusState: shown.asFocusState,
      confidence: s.confidence,
      buddyEmotion: emotion,
      buddyCommand: _engine.buddyCommandFor(emotion),
      headline: headline,
      isScheduledCognitiveBlock: true,
      forecast: s.forecast,
      generatedAt: s.generatedAt,
      heuristicOverride: HeuristicOverride.recoveryRamp,
      overrideReason:
          'Recovery ladder: $from says ${s.focusClass?.label}; MIRI shows '
          '${shown.label} and climbs one rung every '
          '${kRecoveryStep.inSeconds} s (next in $wait s): Distracted -> '
          'At-Risk -> Shallow Work -> Deep Work.'
          '${s.overrideReason == null ? '' : ' ${s.overrideReason}'}',
      modelFocusClass: s.modelFocusClass ?? s.focusClass,
      isHeldVerdict: s.isHeldVerdict,
      observedAt: s.observedAt,
    );
  }

  /// Same wording as the booth for model-driven drift inside a block. A
  /// heuristic headline (idle, content) is more specific and is kept.
  MiriSynthesis _relabel(MiriSynthesis s) {
    if (s.heuristicOverride.isActive) return s;
    final headline = s.focusClass == MiriFocusClass.distracted
        ? kHeadlineDistracted
        : kHeadlineAtRisk;
    return MiriSynthesis(
      focusClass: s.focusClass,
      focusState: s.focusState,
      confidence: s.confidence,
      buddyEmotion: s.buddyEmotion,
      buddyCommand: s.buddyCommand,
      headline: headline,
      isScheduledCognitiveBlock: s.isScheduledCognitiveBlock,
      forecast: s.forecast,
      generatedAt: s.generatedAt,
      heuristicOverride: s.heuristicOverride,
      overrideReason: s.overrideReason,
      modelFocusClass: s.modelFocusClass,
      isHeldVerdict: s.isHeldVerdict,
      observedAt: s.observedAt,
    );
  }

  @override
  void dispose() {
    _promote?.cancel();
    super.dispose();
  }
}
