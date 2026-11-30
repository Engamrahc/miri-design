// lib/services/demo_focus_engine.dart
//
// MIRI-DEMO-01 / MIRI-BOOTH-01 - Exhibit "Booth Demo Mode".
//
// WHY THIS EXISTS
// The production pipeline (MLService's 5-min window + LiveFocusNotifier's
// EMA/hysteresis) needs real time to pass before it commits to a class -
// exactly right for genuine use, exactly wrong for a booth where a visitor
// gives you two minutes. This engine bypasses the classifier entirely and
// derives the verdict from the one signal a live audience can watch happen:
// which app is in the foreground, and how long it has been there.
//
// BOOTH SCRIPT (Intention-Action Gap), fixed rules, no ML / EMA / hysteresis:
//   Step 1  Study block active (real high-cognitive block, OR the forced
//           demo block "Philippine History Review")
//             -> Deep Work -> PROUD (byte 0, green)
//   Step 2  Switch to a distraction app (Facebook, TikTok, games, ...)
//             -> At-Risk IMMEDIATELY (0 s) -> CONCERNED (byte 3, orange)
//             headline "At-Risk - notice a little focus drift."
//   Step 3  Still in the distraction app after kDemoEscalateAfter (60 s)
//             -> Distracted -> ALERT (byte 4, red) + forced nudge bubble
//             headline "Distracted - off-plan for a while."
//   Step 4  Back to the study app (or back into MIRI itself)
//             -> timer reset, Deep Work -> PROUD (byte 0) on the spot.
//   Outside any study block MIRI stays informational (Shallow Work, neutral
//   face), the same no-nag rule as the production engine.
//
// MIRI ITSELF COUNTS AS THE STUDY SCREEN
// MiriAccessibilityService ignores MIRI's own package, so when a presenter
// goes Facebook -> MIRI the native layer still reports Facebook. Without the
// lifecycle check below the Buddy would stay red while the presenter is
// looking at MIRI. While MIRI is resumed, the foreground is MIRI.
//
// Output is a MiriSynthesis through the same miriSynthesisProvider every
// other part of the app watches, so main.dart's BLE / nudge / voice dispatch
// and every tab work unchanged.
//
// Toggle: Settings > Demo Mode (exhibit), or the Booth Demo Mode card on the
// Buddy tab. Both drive demoModeEnabledProvider and are persisted.
// -----------------------------------------------------------------------------

import 'dart:async';

import 'package:flutter/widgets.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../models/alignment_record.dart' show UsageCategory;
import '../models/schedule_model.dart'; // ScheduleBlock, ScheduleBlockTypeExtension
import '../providers/ble_provider.dart'; // TriggerEmotionCommandDirect
import '../providers/providers.dart'; // currentScheduleBlockProvider, usageServiceProvider
import '../ui/session_start_screen.dart'
    show kPrefWhitelistedApps, kPrefSessionWhitelistedApps;
import 'ml_service.dart'; // MiriFocusClass, FocusState
import 'miri_state_engine.dart'; // MiriSynthesis, BuddyEmotion, FocusForecast, ForecastBasis, HeuristicOverride
import 'system_bridge.dart'; // SystemBridge, AmbientContext, AppSwitchEvent
import 'usage_service.dart'; // UsageService

// -----------------------------------------------------------------------------
// DemoExhibitMode - the one clean flag non-Riverpod code can read
// (main.dart dispatch, LiveFocusNotifier). Mirrors demoModeEnabledProvider.
// -----------------------------------------------------------------------------

abstract final class DemoExhibitMode {
  static bool _active = false;

  /// True while Booth Demo Mode is on.
  static bool get isActive => _active;
}

const String kPrefDemoModeEnabled = 'miri_demo_mode_enabled';

final demoModeEnabledProvider = StateNotifierProvider<DemoModeNotifier, bool>(
  (ref) => DemoModeNotifier(),
);

class DemoModeNotifier extends StateNotifier<bool> {
  DemoModeNotifier() : super(false) {
    _load();
  }

  Future<void> _load() async {
    try {
      // MIRI-UX-05 - Exhibit (booth) Demo Mode is retired after the
      // exhibit. Its switches are gone from the UI and any stored ON is
      // cleared at start-up, so the scripted states can never show again.
      // The defense uses Accelerated Demo Mode instead (real model, 5x clock).
      final prefs = await SharedPreferences.getInstance();
      if (!mounted) return;
      // A set() that raced ahead of this load wins (tests drive the engine).
      if (_touched) return;
      if (prefs.getBool(kPrefDemoModeEnabled) ?? false) {
        await prefs.remove(kPrefDemoModeEnabled);
        debugPrint('[DemoMode] retired - stored ON cleared');
      }
      if (_touched || !mounted) return;
      DemoExhibitMode._active = false;
      state = false;
    } catch (e) {
      debugPrint('[DemoMode] load failed: $e');
    }
  }

  bool _touched = false;

  Future<void> set(bool value) async {
    _touched = true;
    DemoExhibitMode._active = value;
    state = value;
    try {
      final prefs = await SharedPreferences.getInstance();
      await prefs.setBool(kPrefDemoModeEnabled, value);
    } catch (e) {
      debugPrint('[DemoMode] persist failed: $e');
    }
    debugPrint('[DemoMode] ${value ? "ON" : "OFF"}');
  }
}

// -----------------------------------------------------------------------------
// Tunable booth numbers - all in one place.
// -----------------------------------------------------------------------------

/// Default dwell inside a distraction app before At-Risk escalates to
/// Distracted. The Booth sheet can switch to [kDemoEscalateFast] for
/// impatient visitors.
const Duration kDemoEscalateAfter = Duration(seconds: 60);
const Duration kDemoEscalateFast = Duration(seconds: 15);

/// Safety re-check. App switches are pushed natively and the escalation is a
/// one-shot timer, so this only catches anything those two miss.
const Duration kDemoTick = Duration(seconds: 3);

/// After MIRI leaves the screen, wait this long for the native app-switch
/// push before reading the foreground package (avoids a one-frame flash of a
/// stale package on the hardware).
const Duration kDemoBackgroundSettle = Duration(milliseconds: 700);

/// Title used when no real study block is scheduled and the presenter has
/// "Use demo study block" on.
///
/// MIRI-SYNC-02 (ghost block fix): this used to be a realistic subject name
/// ("Philippine History Review") AND the switch defaulted to ON, so with an
/// empty Schedule tab the app still announced "Deep Work - on plan:
/// Philippine History Review" everywhere. The switch now defaults to OFF and
/// the fallback name says plainly that it is a demo.
const String kDemoBlockTitle = 'Demo study block';

/// Sentinel package while MIRI itself is on screen.
const String kDemoSelfPackage = 'miri.self';

/// Booth safety net: these always count as distraction apps, even if the
/// category registry has not resolved them (games especially).
const Set<String> kDemoDistractionPackages = {
  'com.facebook.katana',
  'com.facebook.lite',
  'com.zhiliaoapp.musically',
  'com.ss.android.ugc.trill',
  'com.instagram.android',
  'com.twitter.android',
  'com.snapchat.android',
  'com.google.android.youtube',
  'com.netflix.mediaclient',
  'com.mobile.legends',
  'com.tencent.ig',
  'com.dts.freefireth',
  'com.dts.freefiremax',
  'com.roblox.client',
  'com.supercell.clashofclans',
  'com.supercell.clashroyale',
  'com.miHoYo.GenshinImpact',
  'com.kiloo.subwaysurf',
  'com.king.candycrushsaga',
  'com.activision.callofduty.shooter',
};

/// What the booth engine currently believes, for the Booth sheet.
enum DemoPhase { outOfBlock, study, atRisk, distracted }

// -----------------------------------------------------------------------------
// demoSynthesisProvider
// -----------------------------------------------------------------------------

final demoSynthesisProvider =
    StateNotifierProvider<DemoFocusNotifier, MiriSynthesis>((ref) {
      final notifier = DemoFocusNotifier(
        usage: ref.watch(usageServiceProvider),
      );
      ref.listen<ScheduleBlock?>(
        currentScheduleBlockProvider,
        (_, next) => notifier.setBlock(next),
        fireImmediately: true,
      );
      // Re-evaluate the moment the mode is switched on, so the first frame
      // after the toggle is current rather than whatever was last computed.
      ref.listen<bool>(demoModeEnabledProvider, (_, on) {
        if (on) notifier.kick();
      });
      notifier.start();
      return notifier;
    });

class DemoFocusNotifier extends StateNotifier<MiriSynthesis>
    with WidgetsBindingObserver {
  DemoFocusNotifier({required this.usage}) : super(_initial()) {
    WidgetsBinding.instance.addObserver(this);
    final ls = WidgetsBinding.instance.lifecycleState;
    _miriOnScreen = ls == null || _isOnScreen(ls);
  }

  final UsageService usage;

  static MiriSynthesis _initial() => MiriSynthesis(
    focusClass: null,
    focusState: FocusState.insufficient,
    confidence: 0,
    buddyEmotion: BuddyEmotion.neutral,
    buddyCommand: TriggerEmotionCommandDirect(BuddyEmotion.neutral.esp32Index),
    headline: 'Booth demo armed \u2014 open an app to begin.',
    isScheduledCognitiveBlock: false,
    forecast: _flatForecast,
    generatedAt: DateTime.now(),
  );

  static final FocusForecast _flatForecast = FocusForecast(
    predictedDriftRiskByHour: List<double>.filled(24, 0.0),
    peakDriftHour: null,
    peakFocusHour: null,
    basis: ForecastBasis.chronotypePrior,
    confidence: 0,
    sampleSize: 0,
    distinctDays: 0,
  );

  // -- inputs ----------------------------------------------------------------
  ScheduleBlock? _block;
  bool _miriOnScreen = true;
  bool _forceStudyBlock = false; // MIRI-SYNC-02: real schedule first
  Duration _escalateAfter = kDemoEscalateAfter;

  /// Presenter-driven distraction (Booth sheet). Null when not simulating.
  DateTime? _simulatedSince;

  // -- tracking --------------------------------------------------------------
  String _currentPackage = '';
  DateTime _switchedAt = DateTime.now();
  DateTime? _distractionSince;
  DemoPhase _phase = DemoPhase.outOfBlock;

  Timer? _escalateTimer;
  Timer? _ticker;
  Timer? _settleTimer;
  StreamSubscription<AppSwitchEvent>? _switchSub;
  bool _busy = false;
  bool _pending = false;

  Set<String> _whitelistCache = const <String>{};
  DateTime _whitelistLoadedAt = DateTime.fromMillisecondsSinceEpoch(0);

  // -- read-only view for the Booth sheet --------------------------------------
  DemoPhase get phase => _phase;
  bool get forceStudyBlock => _forceStudyBlock;
  Duration get escalateAfter => _escalateAfter;
  bool get isSimulating => _simulatedSince != null;
  String get currentPackage => _currentPackage;
  bool get hasRealStudyBlock => _block?.type.isHighCognitive ?? false;
  String get blockLabel =>
      hasRealStudyBlock ? _block!.displayLabel : kDemoBlockTitle;

  /// Time left before At-Risk escalates, or null when not At-Risk.
  Duration? get timeToEscalation {
    final since = _distractionSince;
    if (since == null || _phase != DemoPhase.atRisk) return null;
    final left = _escalateAfter - DateTime.now().difference(since);
    return left.isNegative ? Duration.zero : left;
  }

  // -- lifecycle -------------------------------------------------------------
  static bool _isOnScreen(AppLifecycleState s) =>
      s == AppLifecycleState.resumed || s == AppLifecycleState.inactive;

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    final onScreen = _isOnScreen(state);
    if (onScreen == _miriOnScreen) return;
    _miriOnScreen = onScreen;
    _settleTimer?.cancel();
    if (onScreen) {
      // Back in MIRI = back on the study screen. Immediate.
      kick();
    } else {
      // Leaving MIRI ends any presenter simulation; the real app takes over.
      _simulatedSince = null;
      _settleTimer = Timer(kDemoBackgroundSettle, kick);
    }
  }

  // -- inputs from providers / Booth sheet -----------------------------------
  void setBlock(ScheduleBlock? block) {
    _block = block;
    kick();
  }

  void start() {
    _ticker ??= Timer.periodic(kDemoTick, (_) => kick());
    _switchSub ??= SystemBridge.instance.appSwitchStream.listen(
      (e) {
        debugPrint('[DemoFocusEngine] native switch -> ${e.packageName}');
        kick();
      },
      onError: (Object e) =>
          debugPrint('[DemoFocusEngine] app-switch stream error: $e'),
    );
    kick();
  }

  void setForceStudyBlock(bool on) {
    _forceStudyBlock = on;
    kick();
  }

  void setEscalateAfter(Duration d) {
    _escalateAfter = d;
    kick();
  }

  /// Booth button: "Simulate distraction" - At-Risk now, Distracted after
  /// [escalateAfter], without leaving MIRI.
  void simulateDistraction() {
    _simulatedSince = DateTime.now();
    kick();
  }

  /// Booth button: jump straight to Distracted.
  void forceDistractedNow() {
    _simulatedSince = DateTime.now().subtract(_escalateAfter);
    kick();
  }

  /// Booth button: back to study. Clears the simulation and the timer.
  void recover() {
    _simulatedSince = null;
    _distractionSince = null;
    _escalateTimer?.cancel();
    _escalateTimer = null;
    kick();
  }

  /// Re-evaluate now. Never drops a request: if a pass is in flight, one more
  /// pass runs the moment it lands.
  void kick() {
    if (!mounted) return;
    if (_busy) {
      _pending = true;
      return;
    }
    unawaited(_recompute());
  }

  Future<Set<String>> _whitelist() async {
    final now = DateTime.now();
    if (now.difference(_whitelistLoadedAt) < const Duration(seconds: 15)) {
      return _whitelistCache;
    }
    try {
      final prefs = await SharedPreferences.getInstance();
      final standing =
          prefs.getStringList(kPrefWhitelistedApps)?.toSet() ?? <String>{};
      final sessionPicks =
          prefs.getStringList(kPrefSessionWhitelistedApps)?.toSet() ??
          <String>{};
      _whitelistCache = standing.union(sessionPicks);
      _whitelistLoadedAt = now;
    } catch (e) {
      debugPrint('[DemoFocusEngine] whitelist load failed: $e');
    }
    return _whitelistCache;
  }

  bool _isDistractionApp(String pkg, Set<String> whitelist) {
    if (pkg.isEmpty || pkg == kDemoSelfPackage) return false;
    if (whitelist.contains(pkg)) return false;
    if (kDemoDistractionPackages.contains(pkg)) return true;
    final category = usage.categoryFor(pkg);
    return category == UsageCategory.social ||
        category == UsageCategory.entertainment;
  }

  Future<void> _recompute() async {
    if (!mounted) return;
    // Not on: keep timers cheap, publish nothing.
    if (!DemoExhibitMode.isActive) return;
    _busy = true;
    try {
      // 1. Where is the student right now?
      String pkg;
      if (_miriOnScreen) {
        pkg = kDemoSelfPackage;
      } else {
        AmbientContext ctx;
        try {
          ctx = await SystemBridge.instance.getAmbientContext();
        } catch (e) {
          debugPrint('[DemoFocusEngine] getAmbientContext failed: $e');
          ctx = AmbientContext.unknown();
        }
        if (!mounted) return;
        pkg = ctx.packageName;
      }

      if (pkg != _currentPackage) {
        _currentPackage = pkg;
        _switchedAt = DateTime.now();
        debugPrint('[DemoFocusEngine] foreground -> $pkg');
      }

      final whitelist = await _whitelist();
      if (!mounted) return;

      // 2. Is a study block on?
      final inBlock = hasRealStudyBlock || _forceStudyBlock;

      // 3. Distraction start time: simulation first, then the real app.
      DateTime? since;
      String source = pkg;
      if (_simulatedSince != null) {
        since = _simulatedSince;
        source = 'Facebook (simulated)';
      } else if (_isDistractionApp(pkg, whitelist)) {
        since = _switchedAt;
      }
      _distractionSince = since;

      _escalateTimer?.cancel();
      _escalateTimer = null;

      MiriFocusClass cls;
      String headline;
      final DemoPhase phase;

      if (!inBlock) {
        cls = MiriFocusClass.shallowWork;
        headline = 'No active block planned, so MIRI is resting.';
        phase = DemoPhase.outOfBlock;
      } else if (since == null) {
        cls = MiriFocusClass.deepWork;
        headline = 'Deep Work \u2014 on plan: $blockLabel.';
        phase = DemoPhase.study;
      } else {
        final dwell = DateTime.now().difference(since);
        if (dwell >= _escalateAfter) {
          cls = MiriFocusClass.distracted;
          headline = 'Distracted \u2014 off-plan for a while.';
          phase = DemoPhase.distracted;
        } else {
          cls = MiriFocusClass.atRisk;
          headline = 'At-Risk \u2014 notice a little focus drift.';
          phase = DemoPhase.atRisk;
          // One-shot, lands exactly on the escalation second.
          _escalateTimer = Timer(_escalateAfter - dwell, kick);
        }
      }
      _phase = phase;

      final emotion = _emotionFor(cls, inBlock);
      final dwellS = since == null
          ? 0
          : DateTime.now().difference(since).inSeconds;
      state = MiriSynthesis(
        focusClass: cls,
        focusState: cls.asFocusState,
        confidence: 1.0,
        buddyEmotion: emotion,
        buddyCommand: TriggerEmotionCommandDirect(emotion.esp32Index),
        headline: headline,
        isScheduledCognitiveBlock: inBlock,
        forecast: _flatForecast,
        generatedAt: DateTime.now(),
        heuristicOverride: HeuristicOverride.demoOverride,
        overrideReason: !inBlock
            ? 'Booth demo: no study block planned.'
            : 'Booth demo: ${source == kDemoSelfPackage ? "MIRI on screen" : source}, '
                  '${dwellS}s off-plan, block "$blockLabel".',
        modelFocusClass: cls,
      );
      debugPrint(
        '[DemoFocusEngine] $source -> ${cls.label} '
        '(emotion=${emotion.label}, byte=${emotion.esp32Index}, '
        'dwell=${dwellS}s, inBlock=$inBlock)',
      );
    } finally {
      _busy = false;
      if (_pending && mounted) {
        _pending = false;
        scheduleMicrotask(kick);
      }
    }
  }

  /// Same class x block matrix as MiriStateEngine._deriveEmotion():
  ///   in block:  Deep Work -> PROUD 0, Shallow -> FOCUSED 1,
  ///              At-Risk -> CONCERNED 3, Distracted -> ALERT 4
  ///   no block:  NEUTRAL 2 ("Free time" - the booth only reaches this when
  ///              no study block is on, and then MIRI stays calm)
  BuddyEmotion _emotionFor(MiriFocusClass cls, bool inBlock) {
    if (!inBlock) return BuddyEmotion.neutral;
    return switch (cls) {
      MiriFocusClass.deepWork => BuddyEmotion.proud,
      MiriFocusClass.shallowWork => BuddyEmotion.focused,
      MiriFocusClass.atRisk => BuddyEmotion.concerned,
      MiriFocusClass.distracted => BuddyEmotion.alert,
    };
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    _ticker?.cancel();
    _escalateTimer?.cancel();
    _settleTimer?.cancel();
    _switchSub?.cancel();
    super.dispose();
  }
}

