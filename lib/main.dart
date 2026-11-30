import 'dart:async';

import 'package:firebase_app_check/firebase_app_check.dart';
import 'package:firebase_core/firebase_core.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import 'auth_router.dart';
import 'core/theme/app_theme.dart';
import 'core/widgets/content_context_card.dart' show kScreenContextUserToggle;
import 'firebase_options.dart';
import 'providers/providers.dart';
import 'providers/ble_provider.dart'; // bleTransportProvider, bleStateProvider
import 'providers/focus_synthesis_providers.dart';
import 'providers/content_providers.dart' show contentSignalProvider; // MIRI-DEFENSE-T5
import 'core/session_timer.dart'; // PILOT-TMR-02: PomodoroPhase
import 'providers/active_session_provider.dart'; // PILOT-FX-01
import 'providers/miri_reaction_provider.dart'; // PILOT-FX-01
import 'providers/session_timer_providers.dart'; // PILOT-TMR-02
import 'providers/robot_sync.dart'; // PILOT-HW-01
import 'services/miri_voice.dart'; // PILOT-VOICE-01
import 'core/widgets/miri_expressive_face.dart'; // PILOT-VOICE-01: faceIntensityFor
import 'services/alignment_orchestrator.dart';
import 'services/background_worker.dart';
import 'services/ble/flutter_blue_plus_transport.dart';
import 'services/app_inventory_service.dart';
import 'services/system_bridge_content.dart';
import 'services/miri_nudge.dart';
import 'services/notification_service.dart';
import 'services/system_bridge.dart';
import 'core/miri_face.dart' show MiriFace; // MIRI-BOOTH-01
import 'services/demo_focus_engine.dart' show DemoExhibitMode; // MIRI-BOOTH-01
import 'services/miri_state_engine.dart'
    show
        BuddyEmotion,
        BuddyEmotionLabel,
        MiriSynthesis; // MIRI-BOOTH-01, MIRI-LADDER-01
import 'services/focus_state_log.dart'; // MIRI-DEFENSE-C1
import 'services/miri_time_scale.dart'; // MIRI-DEFENSE-D1
import 'services/ml_service.dart' show FocusSnapshot; // MIRI-DEFENSE-A1

const _kSuppressedPatterns = <String>[
  'SecurityException',
  'Unknown calling package',
  'DEVELOPER_ERROR',
  'ConnectionResult',
  'GoogleSignIn',
];

bool _isSuppressedError(Object error) {
  final msg = error.toString();
  return _kSuppressedPatterns.any(msg.contains);
}

void _installErrorHandlers() {
  final originalFlutterError = FlutterError.onError;
  FlutterError.onError = (FlutterErrorDetails details) {
    if (_isSuppressedError(details.exception)) {
      return;
    }
    originalFlutterError?.call(details);
  };

  PlatformDispatcher.instance.onError = (error, stack) {
    if (_isSuppressedError(error)) return true;
    return false;
  };
}

// PILOT-P1: the MIRI-CTX-04c debug harness (_startContentDebugHarness) was
// removed for the pilot build. It was the ONLY code that set
// ContentEvaluator.cloudEnabled = true, and it sent on-screen titles to Gemini
// every 15 s against a hard-coded goal in debug builds. With it gone,
// cloudEnabled keeps its default (false) in every build type.

/// MIRI-DEFENSE-T5 - which defense patch this build carries. The demo script
/// reads it from the heartbeat to catch "patched but not reinstalled".
const String kMiriDefenseBuild = '5.6';

/// MIRI-DEFENSE-T3 - throttle for the "[MIRI] showing" heartbeat line.
DateTime _miriLastHeartbeat = DateTime.fromMillisecondsSinceEpoch(0);

void main() async {
  WidgetsFlutterBinding.ensureInitialized();
  _installErrorHandlers();

  try {
    await Firebase.initializeApp(
      options: DefaultFirebaseOptions.currentPlatform,
    );
  } catch (e) {
    debugPrint('[MIRI] Firebase init error: $e');
  }

  // ── MIRI-CTX-04d: App Check ────────────────────────────────────────────────
  // MUST run after Firebase.initializeApp() and BEFORE anything touches
  // Firebase AI Logic. The console showed 41/41 requests as "Unverified:
  // outdated client", which means requests were arriving with NO App Check
  // token at all - the symptom of this call never running, running too late,
  // or throwing.
  //
  // Play Integrity cannot attest a `flutter run` build (the APK is not
  // Play-signed), so debug builds use the debug provider. Its one-time token
  // must be registered in Firebase console > App Check > Apps > Manage debug
  // tokens. Release builds keep Play Integrity, which is the real enforcement.
  //
  // Deliberately NOT wrapped in a silent catch: if this fails, every Gemini
  // call fails downstream with a misleading error, and that is worth shouting
  // about rather than swallowing.
  try {
    await FirebaseAppCheck.instance.activate(
      androidProvider: kDebugMode
          ? AndroidProvider.debug
          : AndroidProvider.playIntegrity,
    );
    debugPrint(
      '[AppCheck] activated, '
      'provider=${kDebugMode ? "debug" : "playIntegrity"}',
    );
  } catch (e) {
    debugPrint('[AppCheck] ACTIVATION FAILED: $e');
    debugPrint('[AppCheck] Gemini calls will be rejected until this is fixed.');
  }

  try {
    await NotificationService.instance.initialize();
  } catch (e) {
    debugPrint('[MIRI] NotificationService init failed: $e');
  }

  try {
    await BackgroundWorker.instance.initialize();
  } catch (e) {
    debugPrint('[MIRI] BackgroundWorker init failed: $e');
  }

  try {
    await AppInventoryService().hydrateRegistry();
    // MIRI-UX-15 - "It depends" apps are always readable (app set only;
    // the reading switch itself is left as the student set it).
    final inv = AppInventoryService();
    await inv.syncTitleReading(await inv.loadAssignments());
  } catch (e) {
    debugPrint('[MIRI] hydrateRegistry failed: $e');
  }

  // PILOT-04: Screen Context is off in this version. The opt-in is persisted
  // natively, so force it off at every launch in case a phone carries it on
  // from development. Same call site pattern the removed harness used for
  // setContentProbeEnabled (SystemBridgeContent extension).
  if (!kScreenContextUserToggle) {
    try {
      await SystemBridge.instance.setContentAwarenessEnabled(false);
      await SystemBridge.instance.setContentProbeEnabled(false);
    } catch (e) {
      debugPrint('[CTX] could not force screen context off: $e');
    }
  }

  // PILOT-06: load on-device nudge provenance counters.
  await MiriNudge.loadStats();

  runApp(
    ProviderScope(
      overrides: [
        bleTransportProvider.overrideWithValue(FlutterBluePlusTransport()),
      ],
      child: const MiriApp(),
    ),
  );
}

class MiriApp extends ConsumerStatefulWidget {
  const MiriApp({super.key});

  @override
  ConsumerState<MiriApp> createState() => _MiriAppState();
}

class _MiriAppState extends ConsumerState<MiriApp> with WidgetsBindingObserver {
  // MIRI-NUDGE-05: the heartbeat that makes the nudge actually automatic.
  Timer? _nudgeTicker;

  // PILOT-FX-04: when MIRI went to the background (for "Welcome back!").
  DateTime? _pausedAt;

  // PILOT-VOICE-01: last known 'stronger face' state, for its sound.
  bool _lastStrong = false;

  // MIRI-SYNC-01: head touches reported by the Buddy.
  StreamSubscription<DateTime>? _touchSub;

  // -- MIRI-DEFENSE-A1: background pipeline pump ------------------------------
  //
  // ROOT CAUSE of "the Buddy only reacts after I reopen MIRI":
  // flutter_riverpod's ProviderScope schedules the rebuild of every DERIVED
  // provider (engineSynthesisProvider -> driftLadderProvider ->
  // miriSynthesisProvider) on the next Flutter FRAME. When MIRI is
  // minimised, Android stops sending frames (AppLifecycleState.paused /
  // hidden disables them), so:
  //   * the classifier keeps polling and LiveFocusNotifier keeps publishing
  //     (timers and platform channels still run in the background), BUT
  //   * the derived providers stay dirty, the ref.listen(miriSynthesisProvider)
  //     below never fires, and no BLE command leaves the phone,
  //   * until the app is resumed, frames restart, everything flushes at once
  //     and the newest verdict (often Deep Work) lands in a single jump.
  //
  // FIX: reading a dirty provider flushes it synchronously, frames or not.
  // So we read the chain (a) the moment the classifier publishes, (b) the
  // moment the ladder steps, and (c) once a second as a safety net. Reading a
  // provider that is not dirty is a cached lookup, so the cost is nil, and in
  // the foreground this only makes updates land a frame earlier.
  Timer? _pipelinePump;
  ProviderSubscription<FocusSnapshot?>? _snapPumpSub;
  ProviderSubscription<MiriSynthesis?>? _ladderPumpSub;
  bool _pumpQueued = false;

  void _pumpPipeline() {
    if (!mounted) return;
    try {
      ref.read(engineSynthesisProvider);
      ref.read(miriSynthesisProvider);
    } catch (e) {
      debugPrint('[MIRI] pipeline pump error: $e');
    }
  }

  void _queuePump() {
    if (_pumpQueued) return;
    _pumpQueued = true;
    scheduleMicrotask(() {
      _pumpQueued = false;
      _pumpPipeline();
    });
  }

  // MIRI-DEFENSE-C1 - record what the AI decided, on-device only.
  void _recordAiDecision(MiriSynthesis s) {
    final snap = ref.read(liveFocusSnapshotProvider);
    FocusStateLog.instance.record(
      FocusStateEvent(
        at: DateTime.now(),
        shown: s.isScheduledCognitiveBlock ? s.focusClass : null,
        model: s.modelFocusClass ?? snap?.focusClass,
        confidence: s.confidence,
        source: s.isHeuristicOverride ? s.heuristicOverride.name : 'model',
        inBlock: s.isScheduledCognitiveBlock,
        features: snap?.featureVector ?? const <double>[],
        category: snap?.dominantCategory.name ?? '',
        // MIRI-UX-11 - which app was in front (on this phone only).
        app: ref.read(ambientSignalProvider)?.foregroundPackage ?? '',
      ),
    );
  }

  /// The Buddy was patted. It has already calmed itself to FOCUSED and
  /// giggled; the app answers so the two stay one character:
  ///   * the app face giggles too (buddyTouched reaction + sound)
  ///   * during a drift, the app follows the Buddy to FOCUSED for 60 s
  ///   * otherwise the app re-sends its own state so the Buddy matches it
  void _onBuddyTouched() {
    if (!mounted) return;
    ref.read(miriReactionProvider.notifier).fire(MiriReaction.buddyTouched);
    final test = ref.read(testEmotionOverrideProvider);
    final now = ref.read(miriSynthesisProvider);
    if (test != null && test.isIntervention) {
      ref.read(testEmotionOverrideProvider.notifier).state =
          BuddyEmotion.focused;
      return;
    }
    if (now != null && now.buddyEmotion.isIntervention) {
      ref.read(buddyAckProvider.notifier).acknowledge();
      return;
    }
    Future.delayed(const Duration(milliseconds: 1500), () {
      if (!mounted) return;
      final s = ref.read(miriSynthesisProvider);
      if (s != null) {
        ref.read(bleStateProvider.notifier).sendCommand(s.buddyCommand);
      }
    });
  }

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    MiriNudge.appInForeground = true;

    // MIRI-DEFENSE-A1 - keep the derived providers flowing without frames.
    _snapPumpSub = ref.listenManual<FocusSnapshot?>(
      liveFocusSnapshotProvider,
      (_, __) => _queuePump(),
    );
    _ladderPumpSub = ref.listenManual<MiriSynthesis?>(
      driftLadderProvider,
      (_, __) => _queuePump(),
    );
    _pipelinePump = Timer.periodic(
      const Duration(seconds: 1),
      (_) => _pumpPipeline(),
    );
    FocusStateLog.instance.load();
    // PILOT-VOICE-01 + MIRI-SYNC-01: MIRI says hi when the app opens.
    MiriVoice.init().then((_) {
      if (mounted) {
        ref.read(miriReactionProvider.notifier).fire(MiriReaction.appHello);
      }
    });
    // MIRI-SYNC-01: the physical Buddy's head touch reaches the app.
    _touchSub = ref
        .read(bleStateProvider.notifier)
        .touchEvents
        .listen((_) => _onBuddyTouched());

    // ── MIRI-NUDGE-05 ────────────────────────────────────────────────────
    // WHY A TIMER AND NOT ONLY ref.listen
    //
    // ref.listen fires when the provider EMITS. miriSynthesisProvider holds
    // its state while the focus class is unchanged — that is what the
    // hysteresis in LiveFocusNotifier is for. So a student parked on
    // Distracted for twenty minutes produces no emission, the listener body
    // never runs, and the nudge never fires: precisely the case the feature
    // exists to catch.
    //
    // The listener below still calls onFaceTick for the instant reaction on a
    // real change. This timer covers the sustained case. Both go through
    // MiriNudge, which enforces the 90 s / 10 min cooldowns, so the two
    // callers cannot double-fire.
    _nudgeTicker = Timer.periodic(const Duration(seconds: 30), (_) {
      if (!mounted) return;
      // PILOT-HW-01: keep the robot's local clock honest while a session runs.
      _syncRobotClock(evenIfIdle: false);
      // PILOT-VOICE-01: a face turning into its stronger version (grin,
      // worried, crying) gets its own sound.
      final faceNow = ref.read(miriSynthesisProvider)?.buddyEmotion;
      if (faceNow != null) {
        final strong =
            faceIntensityFor(
              faceNow,
              DateTime.now().difference(ref.read(buddyEmotionSinceProvider)),
            ) ==
            FaceIntensity.strong;
        if (strong && !_lastStrong) {
          final snd = MiriVoice.forStronger(faceNow);
          if (snd != null) MiriVoice.play(snd);
        }
        _lastStrong = strong;
      }
      final s = ref.read(miriSynthesisProvider);
      if (s == null) return;
      // MIRI-HOLD-01: the face may show a held verdict; the bubble may not
      // raise a NEW interruption from one. Hold the display, not the action.
      if (s.isHeldVerdict) return;
      // PILOT-06: tag who decided the class this nudge would report.
      MiriNudge.provenance = s.isHeuristicOverride
          ? s.heuristicOverride.name
          : 'model';
      MiriNudge.onFaceTick(
        rawEmotion: s.buddyEmotion.name,
        headline: s.headline,
      );
    });
  }

  // PILOT-HW-01: pushes the session clock to the robot (opcode 0x05, 8 bytes).
  // Idempotent. Sends 'clock off' when the session ends.
  void _syncRobotClock({bool evenIfIdle = true}) {
    if (!mounted) return;
    if (ref.read(bleStateProvider) is! BleConnected) return;
    final session = ref.read(activeSessionProvider);
    if (session == null && !evenIfIdle) return;
    ref
        .read(bleStateProvider.notifier)
        .sendCommand(robotClockFor(session, DateTime.now()));
  }

  @override
  void dispose() {
    _nudgeTicker?.cancel();
    _touchSub?.cancel();
    _pipelinePump?.cancel();
    _snapPumpSub?.close();
    _ladderPumpSub?.close();
    WidgetsBinding.instance.removeObserver(this);
    super.dispose();
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    super.didChangeAppLifecycleState(state);

    // MIRI-NUDGE-01: the bubble only shows when MIRI is NOT on screen.
    MiriNudge.appInForeground = state == AppLifecycleState.resumed;

    // PILOT-FX-04: "Welcome back!" after 10+ minutes away.
    if (state == AppLifecycleState.paused) _pausedAt = DateTime.now();
    if (state == AppLifecycleState.resumed) {
      final away = _pausedAt;
      _pausedAt = null;
      if (away != null &&
          DateTime.now().difference(away) >= const Duration(minutes: 10)) {
        ref.read(miriReactionProvider.notifier).fire(MiriReaction.welcomeBack);
      }
    }

    // Only launch overlay if a user is actively signed in
    final user = ref.read(authStateProvider).value;
    if (user == null) return;

    // OVERLAY-REMOVED
    // The floating buddy window is gone. It fired on paused AND inactive AND
    // hidden, and the overlay window itself re-triggered the callback, so a
    // single app switch produced five startOverlay() calls and a visible
    // flicker. Feedback now goes to the BLE companion (the channel the study
    // actually argues for) and to the in-app AI panel.
    //
    // stopOverlay() is kept deliberately: it tears down any overlay window left
    // running by a previous build of the app.
    if (state == AppLifecycleState.resumed) {
      SystemBridge.instance.stopOverlay();
    }
  }

  Future<void> _initAmbientAgent() async {
    final hasPermission = await SystemBridge.instance.checkOverlayPermission();
    if (hasPermission) {
      // Intentionally DO NOT start the overlay here anymore.
      // We only start the invisible Background Service.
      await SystemBridge.instance.startAgentService();
      debugPrint(
        '[MIRI SystemBridge] Foreground tracking active. Overlay waiting for background.',
      );
    } else {
      debugPrint('[MIRI SystemBridge] SYSTEM_ALERT_WINDOW permission missing!');
    }
  }

  @override
  Widget build(BuildContext context) {
    ref.listen(authStateProvider, (previous, next) {
      final user = next.value;

      if (user != null) {
        _initAmbientAgent();

        BackgroundWorker.instance.registerAuditTask().catchError((e) {
          debugPrint('[MIRI] registerAuditTask failed: $e');
        });

        AlignmentOrchestrator.instance
            .startForUser(
              uid: user.uid,
              usageService: ref.read(usageServiceProvider),
              notificationService: ref.read(notificationServiceProvider),
              firestore: ref.read(firestoreProvider),
            )
            .catchError((e) {
              debugPrint('[MIRI] startForUser failed: $e');
            });
      } else {
        SystemBridge.instance.stopOverlay();
        SystemBridge.instance.stopAgentService();

        BackgroundWorker.instance.cancelAuditTask().catchError((e) {
          debugPrint('[MIRI] cancelAuditTask failed: $e');
        });

        AlignmentOrchestrator.instance.stopCurrent().catchError((e) {
          debugPrint('[MIRI] stopCurrent failed: $e');
        });
      }
    });

    // SIMULTANEOUS-DISPATCH
    // The hardware command used to be sent from DashboardScreen.build() while
    // the software update was sent from here. Two listeners in two widgets
    // meant the buddy only reacted while that particular screen happened to be
    // mounted - so "software and hardware react together" was not guaranteed.
    // Both now leave from this listener, which lives on the root widget and is
    // always mounted, so the ESP32 and the app change state on the same frame.
    // MIRI-DEFENSE-D1 - a time-scale change re-arms the poll and the ladder
    // at once instead of waiting out the old interval.
    ref.listen<bool>(acceleratedDemoProvider, (_, __) {
      ref.read(liveFocusSnapshotProvider.notifier).retime();
      ref.read(driftLadderProvider.notifier).reevaluate();
    });

    ref.listen(miriSynthesisProvider, (previous, next) {
      if (next == null) return;

      // MIRI-DEFENSE-C1 - on-device AI decision log (runs in background too).
      _recordAiDecision(next);

      // MIRI-NUDGE-04: the INSTANT path — a real class change reaches the
      // bubble on the same frame the face changes. Deliberately above the
      // guard below, which returns early when the emotion is unchanged.
      // The 30 s ticker in initState covers everything this misses.
      // MIRI-HOLD-01: same rule as the 30 s ticker - hold the DISPLAY, never
      // raise a new interruption from a reading MIRI no longer has. The BLE
      // and overlay dispatch below still runs: the hardware should keep
      // showing the last known state, it just must not buzz about it.
      // MIRI-BOOTH-01 - Booth Demo Mode: every escalation (At-Risk at 0 s,
      // Distracted at 60 s) shows the bubble, even inside MIRI. Without force
      // the 90 s 'change' cooldown swallows the Distracted bubble because the
      // At-Risk one fired only 60 s earlier. onFaceTick below still runs so
      // its face tracking stays in step (its own show() is then held off by
      // the hard floor, so the bubble never double-fires).
      if (DemoExhibitMode.isActive &&
          !next.isHeldVerdict &&
          next.buddyEmotion != previous?.buddyEmotion &&
          next.buddyEmotion.isIntervention) {
        MiriNudge.provenance = next.heuristicOverride.name;
        MiriNudge.show(
          message: next.displayHeadline,
          emotion: MiriFace.fromLabel(next.buddyEmotion.name).id,
          force: true,
          reason: MiriNudge.reasonChange,
        );
      } else if (!next.isHeldVerdict &&
          previous?.buddyEmotion == BuddyEmotion.concerned &&
          next.buddyEmotion == BuddyEmotion.alert) {
        // MIRI-LADDER-01 - live escalation At-Risk -> Distracted at 60 s.
        // The 90 s 'change' cooldown would swallow it (the At-Risk bubble
        // fired 60 s ago), so this one bypasses that bucket only. It still
        // respects "MIRI is open" and the 45 s hard floor.
        MiriNudge.provenance = next.isHeuristicOverride
            ? next.heuristicOverride.name
            : 'model';
        MiriNudge.show(
          message: next.displayHeadline,
          emotion: 'distracted',
          cooldown: Duration.zero,
          reason: MiriNudge.reasonChange,
        );
      }

      if (!next.isHeldVerdict) {
        // PILOT-06: tag who decided the class this nudge would report.
        MiriNudge.provenance = next.isHeuristicOverride
            ? next.heuristicOverride.name
            : 'model';
        MiriNudge.onFaceTick(
          rawEmotion: next.buddyEmotion.name,
          headline: next.displayHeadline,
        );
      }

      // MIRI-DEFENSE-T3 - one release-visible heartbeat every 4 s saying what
      // MIRI is showing right now and in which context. The dispatch line
      // below only fires on a CHANGE, so a test that starts while MIRI is
      // already green had nothing to read. MIRI_DEMO_RUN.ps1 reads this.
      final hbNow = DateTime.now();
      if (hbNow.difference(_miriLastHeartbeat) >= const Duration(seconds: 4)) {
        _miriLastHeartbeat = hbNow;
        final hbTimer = ref.read(activeSessionProvider) != null;
        final hbCtx = hbTimer
            ? 'timer'
            : (next.isScheduledCognitiveBlock ? 'block' : 'none');
        final hbFg = ref.read(ambientSignalProvider)?.foregroundPackage ?? '';
        // MIRI-DEFENSE-T5 - accessibility state and build tag, so the demo
        // script can say "Accessibility is off" or "old build installed".
        final hbSig = ref.read(contentSignalProvider).valueOrNull;
        final hbA11y = hbSig == null ? '?' : (hbSig.a11yConnected ? 'on' : 'off');
        debugPrint(
          '[MIRI] showing ${next.buddyEmotion.name} '
          '(class=${next.focusClass?.label ?? "none"}, '
          'model=${next.modelFocusClass?.label ?? "none"}, '
          'context=$hbCtx, speed=${MiriTimeScale.factor.toStringAsFixed(0)}x, '
          'a11y=$hbA11y, build=$kMiriDefenseBuild, '
          'app=${hbFg.isEmpty ? "-" : hbFg})',
        );
      }

      if (next.buddyEmotion == previous?.buddyEmotion) return;

      // Hardware: ambient physical cue (no-ops safely when not connected).
      ref.read(bleStateProvider.notifier).sendCommand(next.buddyCommand);

      // Software: native surface state.
      SystemBridge.instance.updateOverlayEmotion(next.buddyEmotion.name);

      debugPrint(
        '[MIRI] dispatch ${next.buddyEmotion.name} '
        '(class=${next.focusClass?.label ?? "none"}, '
        'source=${next.isHeuristicOverride ? "heuristic" : "model"})',
      );
    });

    // -- PILOT-FX-01: MIRI reacts to what the student did ---------------------
    // Reactions are 2-4 s pulses over the class face (miri_reaction_provider).
    ref.listen<ActiveSession?>(activeSessionProvider, (previous, next) {
      if (previous != null || next == null) return;
      // Only a session that JUST started. reload() on launch also moves
      // null -> session for a session that has been running a while.
      if (DateTime.now().difference(next.startTime) >
          const Duration(seconds: 90)) {
        return;
      }
      ref.read(miriReactionProvider.notifier).fire(MiriReaction.sessionStarted);
    });

    ref.listen<PomodoroPhase?>(pomodoroPhaseProvider, (previous, next) {
      if (previous == null || next == null) return;
      if (previous.isBreak == next.isBreak) return;
      ref
          .read(miriReactionProvider.notifier)
          .fire(
            next.isBreak ? MiriReaction.breakStarted : MiriReaction.focusResumed,
          );
    });

    // -- PILOT-CONN-02: connection feedback -----------------------------------
    ref.listen<BleState>(bleStateProvider, (previous, next) {
      final wasConnected = previous is BleConnected;
      if (!wasConnected && next is BleConnected) {
        ref
            .read(miriReactionProvider.notifier)
            .fire(MiriReaction.buddyConnected);
        return;
      }
      // Unsolicited drop only: a tap on Disconnect leaves lastError null.
      // MIRI-SYNC-01: a tapped Disconnect also gets MIRI's "bye-bye".
      if (wasConnected && next is BleDisconnected && next.lastError == null) {
        ref
            .read(miriReactionProvider.notifier)
            .fire(MiriReaction.buddyDisconnected);
      }
      if (wasConnected && next is BleDisconnected && next.lastError != null) {
        ref
            .read(miriReactionProvider.notifier)
            .fire(MiriReaction.buddyDisconnected);
        NotificationService.instance.showBuddyDisconnected().catchError((e) {
          debugPrint('[MIRI] disconnect notification failed: $e');
        });
      }
    });

    // PILOT-HW-02: the robot plays the reaction itself (opcode 0x06,
    // firmware 2.9+) and returns to its own face; nothing to restore here.
    // Connect / disconnect (ids 5, 6) are detected on the robot, so only
    // 0-4 are sent. Firmware older than 2.9 ignores the opcode.
    ref.listen<MiriReactionEvent?>(miriReactionProvider, (previous, next) {
      if (next == null) return;
      // MIRI-SYNC-01: app-face tap -> robot HEHE (id 10, firmware 3.1);
      // app opening -> robot HELLO (id 5). Older firmware ignores id 10.
      final id = switch (next.reaction) {
        MiriReaction.petted => 10,
        MiriReaction.appHello => 5,
        _ => next.reaction.index,
      };
      if (next.reaction.index > MiriReaction.focusResumed.index &&
          next.reaction != MiriReaction.welcomeBack &&
          next.reaction != MiriReaction.petted &&
          next.reaction != MiriReaction.appHello) {
        return;
      }
      ref.read(bleStateProvider.notifier).sendCommand(ReactionCommand(id));
    });

    // PILOT-VOICE-01: MIRI speaks on reactions and on face changes (only
    // while MIRI is on screen; see MiriVoice).
    ref.listen<MiriReactionEvent?>(miriReactionProvider, (previous, next) {
      if (next != null) {
        // MIRI-UX-07 - a touch the student made plays even on silent.
        final r = next.reaction;
        MiriVoice.play(
          MiriVoice.forReaction(r),
          force: true,
          tap:
              r == MiriReaction.petted ||
              r == MiriReaction.appHello ||
              r == MiriReaction.buddyTouched,
        );
      }
    });
    ref.listen(miriSynthesisProvider, (previous, next) {
      final to = next?.buddyEmotion;
      if (to == null || to == previous?.buddyEmotion) return;
      final snd = MiriVoice.forFaceChange(previous?.buddyEmotion, to);
      if (snd != null) MiriVoice.play(snd);
    });

    // PILOT-HW-01: robot timer view. Start / end, Pomodoro phase change,
    // and every (re)connect. The 30 s ticker covers drift.
    ref.listen<ActiveSession?>(activeSessionProvider, (_, __) {
      _syncRobotClock();
    });
    ref.listen<PomodoroPhase?>(pomodoroPhaseProvider, (_, __) {
      _syncRobotClock();
    });
    ref.listen<BleState>(bleStateProvider, (previous, next) {
      if (next is BleConnected && previous is! BleConnected) {
        _syncRobotClock();
        // MIRI-BOOTH-01 - a (re)connected Buddy shows the CURRENT state at
        // once instead of waiting for the next emotion change.
        final s = ref.read(miriSynthesisProvider);
        if (s != null) {
          ref.read(bleStateProvider.notifier).sendCommand(s.buddyCommand);
        }
      }
    });

    return MaterialApp(
      title: 'MIRI',
      debugShowCheckedModeBanner: false,
      theme: AppTheme.dark,
      home: const AuthRouter(),
    );
  }
}

