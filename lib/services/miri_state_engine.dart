// ===========================================================================
// miri_state_engine.dart
//
// MIRIStateEngine - the decision-synthesis layer ("the brain") that sits on
// top of the trained TFLite classifier and unifies four already-existing
// signals into a single, coherent verdict for the whole app.
// ===========================================================================

import '../models/alignment_record.dart'; // AlignmentRecord, AlignmentStatus
import '../models/schedule_model.dart'; // ScheduleBlock, ScheduleBlockType
import '../models/user_model.dart'; // Chronotype (+ goldHourWindow)
import '../core/ui/focus_copy.dart'; // UX-COPY-02: MiriFocusClass.displayLabel
import '../providers/ble_provider.dart'; // BuddyCommand, TriggerEmotionCommandDirect
import 'content_models.dart'; // ContentVerdict, VerdictSource
// ContentVerdict, VerdictSource
import 'ml_service.dart'; // MiriFocusClass, FocusSnapshot, FocusState

// ===========================================================================
// BuddyEmotion - firmware-facing vocabulary
//
// The index on each entry is the byte MIRI-HW-007 decodes (esp32Index below);
// it is a wire contract and must not be reordered without reflashing.
//
// These are EMOTIONS, not classes. Since UX-02 the class -> emotion map is
// context-dependent: see MiriStateEngine._deriveEmotion() for the full
// class x cognitive-block matrix. The colours below are what the firmware
// renders, not a claim about which class produced them.
// ===========================================================================
// MIRI-5STATE-01 - exactly FIVE states. The old IDLE (gray, "warming up")
// and NEUTRAL (calm, "free time") were two faces for the same fact: MIRI has
// nothing to react to right now. They are one state now, NEUTRAL, drawn as a
// gray sleeping MIRI. Wire bytes 0-4 are unchanged; byte 5 is retired (the
// firmware maps it to NEUTRAL for old builds).
enum BuddyEmotion {
  /// 1. Green - Deep Work. MIRI is proud.
  proud,

  /// 2. Cyan - Shallow Work / steady light tasks. MIRI is focused with you.
  focused,

  /// 3. Orange - At-Risk inside a planned study block. MIRI is concerned.
  concerned,

  /// 4. Red - Distracted inside a planned study block. MIRI speaks up.
  alert,

  /// 5. Gray - Neutral / sleeping. No reading yet, no session, or free time
  /// where MIRI reports but never nags. Passive and low-power.
  neutral,
}

extension BuddyEmotionLabel on BuddyEmotion {
  String get label => switch (this) {
    BuddyEmotion.proud => 'Proud',
    BuddyEmotion.focused => 'Focused',
    BuddyEmotion.concerned => 'Concerned',
    BuddyEmotion.alert => 'Alert',
    BuddyEmotion.neutral => 'Neutral',
  };

  bool get isIntervention =>
      this == BuddyEmotion.concerned || this == BuddyEmotion.alert;

  /// ESP32 firmware emotion index (MIRI-5STATE-01):
  ///   0 = PROUD, 1 = FOCUSED, 2 = NEUTRAL (gray sleep), 3 = CONCERNED,
  ///   4 = ALERT. Byte 5 (old IDLE) is never sent any more.
  int get esp32Index => switch (this) {
    BuddyEmotion.proud => 0,
    BuddyEmotion.focused => 1,
    BuddyEmotion.neutral => 2,
    BuddyEmotion.concerned => 3,
    BuddyEmotion.alert => 4,
  };
}

// ===========================================================================
// FocusForecast
// ===========================================================================
enum ForecastBasis { chronotypePrior, blended, observedHistory }

class FocusForecast {
  const FocusForecast({
    required this.predictedDriftRiskByHour,
    required this.peakDriftHour,
    required this.peakFocusHour,
    required this.basis,
    required this.confidence,
    required this.sampleSize,
    required this.distinctDays,
  });

  final List<double> predictedDriftRiskByHour;
  final int? peakDriftHour;
  final int? peakFocusHour;
  final ForecastBasis basis;
  final double confidence;
  final int sampleSize;
  final int distinctDays;

  String get basisLabel => switch (basis) {
    ForecastBasis.chronotypePrior =>
      'Based on your chronotype (no history yet)',
    ForecastBasis.blended =>
      'Based on your chronotype + $distinctDays day(s) of activity',
    ForecastBasis.observedHistory =>
      'Based on $distinctDays day(s) of your activity',
  };
}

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

  /// MIRI-CTX-06: emitted when contentAwareOverride() fires -- see that method.
  contentAware,

  /// MIRI-CTX-11: emitted when contentAwareOverride() steps a POSITIVE
  /// class down because on-screen content is off-plan entertainment or
  /// social. The mirror of [contentAware].
  contentAwareDrift,

  /// MIRI-DEMO-01: emitted by the exhibit/demo deterministic engine
  /// (demo_focus_engine.dart) instead of the ML pipeline. Lets provenance
  /// tagging and any debug surface say plainly "this was the demo script,
  /// not the model" rather than silently mislabel it as `none`.
  demoOverride,

  /// MIRI-LADDER-01: the model said Distracted inside a study block, but the
  /// drift is younger than kDriftEscalateAfter (60 s), so MIRI shows At-Risk
  /// first. Emitted by driftLadderProvider (focus_synthesis_providers.dart).
  /// It only ever softens a verdict for one minute; it never hardens one.
  driftGrace,

  /// MIRI-SYNC-01: the student touched the physical Buddy's head during a
  /// drift. The Buddy calms to FOCUSED on its own, so the app follows for
  /// kBuddyAckFor (60 s) - the two act as one - then re-checks.
  buddyAck,

  /// MIRI-DEFENSE-A2: the model already reads a better state than the one
  /// shown, and the recovery ladder is holding the climb to one rung per
  /// kRecoveryStep (Distracted -> At-Risk -> Shallow Work -> Deep Work).
  /// Emitted by driftLadderProvider. Like driftGrace it can only delay a
  /// class the model produced; it never invents one.
  recoveryRamp,
}

extension HeuristicOverrideLabel on HeuristicOverride {
  bool get isActive => this != HeuristicOverride.none;

  String get label => switch (this) {
    HeuristicOverride.none => 'Model',
    HeuristicOverride.idleInProductiveApp => 'Idle (heuristic)',
    HeuristicOverride.idleProlongedInProductiveApp =>
      'Prolonged idle (heuristic)',
    HeuristicOverride.contentAware => 'Content-aware (heuristic)',
    HeuristicOverride.contentAwareDrift => 'Content-aware drift (heuristic)',
    HeuristicOverride.demoOverride => 'Demo mode',
    HeuristicOverride.driftGrace => 'Escalation grace (60 s)',
    HeuristicOverride.buddyAck => 'Buddy touched (60 s)',
    HeuristicOverride.recoveryRamp => 'Recovery ladder (step-by-step)',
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
class MiriSynthesis {
  const MiriSynthesis({
    required this.focusClass,
    required this.focusState,
    required this.confidence,
    required this.buddyEmotion,
    required this.buddyCommand,
    required this.headline,
    required this.isScheduledCognitiveBlock,
    required this.forecast,
    required this.generatedAt,
    this.heuristicOverride = HeuristicOverride.none,
    this.overrideReason,
    this.modelFocusClass,
    this.isHeldVerdict = false,
    this.observedAt,
  });

  final MiriFocusClass? focusClass;
  final FocusState focusState;
  final double confidence;
  final BuddyEmotion buddyEmotion;
  final BuddyCommand buddyCommand;
  final String headline;
  final bool isScheduledCognitiveBlock;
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

  // -- MIRI-HOLD-01 provenance ----------------------------------------------
  // The 5-minute observation window can fall below the OOD guard's 157 s floor
  // for a reason that has nothing to do with the student's focus: MIRI's own
  // foreground time is excluded from the window, so simply HOLDING THE APP OPEN
  // drains it. The classifier correctly declines to classify a 126 s window.
  // The companion, though, should not conclude it has no opinion — the last
  // confident reading is still the best available answer, and the engine's own
  // rule already says so: no signal is not evidence of a switch.
  //
  // [isHeldVerdict] true means this verdict came from an earlier window.
  // [observedAt] is when that window was actually classified. Always shown.
  final bool isHeldVerdict;
  final DateTime? observedAt;

  /// How stale the underlying reading is. Zero for a live verdict.
  Duration get verdictAge => observedAt == null
      ? Duration.zero
      : generatedAt.difference(observedAt!);

  String get heldAgeLabel {
    final m = verdictAge.inMinutes;
    if (m < 1) return 'moments ago';
    return m == 1 ? '1 min ago' : '$m min ago';
  }

  /// What the UI prints. A held verdict never pretends to be current.
  String get displayHeadline =>
      isHeldVerdict ? '$headline \u00B7 as of $heldAgeLabel' : headline;

  bool get isHeuristicOverride => heuristicOverride.isActive;

  /// Confidence is left as the MODEL reported it even when overridden - it
  /// describes the softmax, not the heuristic. Read it together with
  /// [isHeuristicOverride] rather than on its own.
  double get modelConfidence => confidence;
}

// ===========================================================================
// MIRIStateEngine
// ===========================================================================
class MiriStateEngine {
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

  final double priorSmoothingK;
  final int minRecordsForBlend;
  final double observedDominantThreshold;
  final double driftConcernThreshold;

  MiriSynthesis synthesize({
    required FocusSnapshot snapshot,
    ScheduleBlock? currentBlock,
    Chronotype? chronotype,
    required List<AlignmentRecord> history,
    AmbientSignal? ambient,
    ContentVerdict? contentVerdict,
    DateTime? now,
    bool isHeldVerdict = false,
  }) {
    final clock = now ?? DateTime.now();
    final inCognitiveBlock = currentBlock?.type.isHighCognitive ?? false;

    // -- HEURISTIC OVERRIDE LAYER (MIRI-IDLE-02) ---------------------------
    // Runs BEFORE emotion derivation so the override propagates through the
    // whole chain: emotion -> BLE command -> overlay face -> headline. If it
    // ran after, the ESP32 would keep showing the green PROUD face while the
    // UI text said the student was idle.
    final override = resolveOverride(
      snapshot: snapshot,
      ambient: ambient,
      contentVerdict: contentVerdict,
      inCognitiveBlock: inCognitiveBlock,
    );
    final effectiveClass = override.classOverride ?? snapshot.focusClass;
    final effectiveState =
        override.classOverride?.asFocusState ?? snapshot.state;

    final emotion = _deriveEmotion(
      focusClass: effectiveClass,
      focusState: effectiveState,
      inCognitiveBlock: inCognitiveBlock,
    );

    final forecast = forecastDriftRisk(
      history: history,
      chronotype: chronotype,
    );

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
      isHeldVerdict: isHeldVerdict,
      observedAt: snapshot.timestamp,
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
    ContentVerdict? contentVerdict,
    bool inCognitiveBlock = false,
  }) {
    // MIRI-CTX-06 content-aware pass gets first refusal, then the idle rules.
    final contentAware = contentAwareOverride(
      snapshot,
      contentVerdict,
      inCognitiveBlock: inCognitiveBlock,
      foregroundPackage: ambient?.foregroundPackage ?? '',
    );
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
  // MIRI-CTX-06 -- CONTENT-AWARE OVERRIDE (LIVE)
  // ----------------------------------------------------------------------
  //
  // MIRI-CTX-03 (this replaces) argued content reading crossed the
  // ethics/consent scope of the study and shipped this as a disabled
  // placeholder. The panel overruled that at defense: the AI must visibly
  // react to what is actually on screen, not just which package is in the
  // foreground. Phase 2 (native title extraction + the Gemini/local
  // evaluator in content_evaluator.dart) was built in response; this is
  // Phase 3, wiring that verdict in here.
  //
  // Deliberately conservative, per the team decision on scope:
  //   * Only runs inside a scheduled cognitive block. Outside one MIRI stays
  //     informational regardless of class (see EMOTION DERIVATION below), so
  //     there is nothing for this override to usefully change there.
  //   * Only ever LIFTS a drift verdict (At-Risk / Distracted) to Shallow
  //     Work. It never claims Deep Work from content alone -- Deep Work still
  //     requires the model's own behavioural signal -- and it never touches
  //     a class that is already Deep Work or Shallow Work, so a good reading
  //     is never downgraded by a shaky content read.
  //   * Only fires on an ACTIONABLE verdict (confidence >= 0.60, see
  //     ContentVerdict.isActionable) that is [related] AND categorised
  //     academic or reference. Entertainment/social/unclear content is left
  //     for the model to judge on its own -- this override corrects false
  //     negatives (studying content the ML class mis-reads as drift via its
  //     app-category features), never manufactures a positive.
  //
  // MIRI-CTX-11 adds the mirror of the above: it also LOWERS Deep Work or
  // Shallow Work to At-Risk when content is off-plan entertainment or
  // social. That is the false-POSITIVE direction - a study-marked container
  // app (Chrome above all) being used for leisure, where every second still
  // counts toward whitelisted_app_duration. The two branches together are
  // one claim: app identity is not intent, and where the two come apart the
  // content verdict is the only signal that can tell them apart.
  static const bool kContentAwareOverridesEnabled = true;

  HeuristicVerdict contentAwareOverride(
    FocusSnapshot snapshot,
    ContentVerdict? verdict, {
    required bool inCognitiveBlock,
    String foregroundPackage = '',
  }) {
    if (!kContentAwareOverridesEnabled) return HeuristicVerdict.none;
    if (!inCognitiveBlock) return HeuristicVerdict.none;
    if (verdict == null || !verdict.isActionable) {
      return HeuristicVerdict.none;
    }
    // MIRI-DEFENSE-T2 - a verdict only speaks for the app it was read in.
    // On-device test, Nov 30: a calculus lecture's "academic" verdict from
    // YouTube was still held after the student switched to Facebook, and it
    // lifted the Distracted reading to Shallow Work for about a minute. A
    // YouTube title cannot excuse time spent in Facebook. When the
    // foreground app is known and is not the verdict's app, no override.
    if (foregroundPackage.isNotEmpty &&
        verdict.packageName.isNotEmpty &&
        verdict.packageName != foregroundPackage) {
      return HeuristicVerdict.none;
    }

    final current = snapshot.focusClass;
    if (current == null) return HeuristicVerdict.none;

    // MIRI-CTX-11 - the DOWNGRADE direction. Same conservatism as the lift
    // below, mirrored:
    //   * only an ACTIONABLE verdict (confidence >= 0.60)
    //   * only when content is NOT related to the block AND categorised
    //     entertainment or social. 'unclear' never reaches here (the cloud
    //     path maps it to ContentVerdict.none) and academic/reference are
    //     the lift's business.
    //   * only from a POSITIVE class. A reading that is already At-Risk or
    //     Distracted is left alone - there is nothing to correct.
    //   * steps down exactly ONE level, to At-Risk, never straight to
    //     Distracted. One ambiguous title must not produce the harshest
    //     verdict MIRI has.
    if (!verdict.related &&
        (verdict.category == 'entertainment' ||
            verdict.category == 'social')) {
      if (current != MiriFocusClass.deepWork &&
          current != MiriFocusClass.shallowWork) {
        return HeuristicVerdict.none;
      }
      return HeuristicVerdict(
        classOverride: MiriFocusClass.atRisk,
        kind: HeuristicOverride.contentAwareDrift,
        reason:
            'Content-aware drift: on-screen content judged '
            '"${verdict.category}" and NOT related to the current block '
            '(confidence ${(verdict.confidence * 100).round()}%, source '
            '${verdict.source.name}). Model said ${current.label} -> '
            'At-Risk. The app is whitelisted but what is on screen is not '
            'the plan. Steps down one level only; content alone never '
            'claims Distracted.',
      );
    }

    if (!verdict.related) return HeuristicVerdict.none;

    if (verdict.category != 'academic' && verdict.category != 'reference') {
      return HeuristicVerdict.none;
    }
    if (current == MiriFocusClass.deepWork ||
        current == MiriFocusClass.shallowWork) {
      return HeuristicVerdict.none;
    }

    return HeuristicVerdict(
      classOverride: MiriFocusClass.shallowWork,
      kind: HeuristicOverride.contentAware,
      reason:
          'Content-aware override: on-screen content judged '
          '"${verdict.category}" and related to the current block '
          '(confidence ${(verdict.confidence * 100).round()}%, source '
          '${verdict.source.name}). Model said ${current.label} -> Shallow '
          'Work. Conservative: content alone never claims Deep Work, and '
          'never overrides an already-good reading.',
    );
  }

  // -----------------------------------------------------------------------
  // EMOTION DERIVATION - class x cognitive-block context (UX-02)
  // -----------------------------------------------------------------------
  //
  // Previously this was a strict 1-to-1 class -> emotion map that ignored the
  // schedule entirely. `inCognitiveBlock` was computed in synthesize(), stored
  // on MiriSynthesis.isScheduledCognitiveBlock, and never consulted here - so
  // being Distracted during a Meal block drove the same red ALERT face and
  // vibration as being Distracted during Deep Work.
  //
  // That contradicts the study's own premise (ambient feedback that supports
  // rather than competes with the user's primary task; see Ch.1 "peripheral
  // interaction"), and it was internally inconsistent: the *notification* path
  // in AlignmentService._maybeNudge() already early-returns when there is no
  // block, while the *BLE* path did not. A nag while eating lunch is precisely
  // the habituation failure the paper positions MIRI against.
  //
  // The rule is now: drift is only treated as a problem inside a planned
  // high-cognitive block (deepWork / study / creative, per
  // ScheduleBlockTypeExtension.isHighCognitive). Outside one, the buddy stays
  // informational and never escalates.
  //
  //   Class          | in cognitive block | outside / non-cognitive
  //   ---------------+--------------------+------------------------
  //   Deep Work      | proud              | focused
  //   Shallow Work   | focused            | neutral
  //   At-Risk        | concerned          | neutral
  //   Distracted     | alert              | neutral
  //   (no inference) | neutral            | neutral   (MIRI-5STATE-01)
  //
  // Severity ordering is UNCHANGED and deliberately so: At-Risk -> concerned
  // (esp32Index 3, Orange) and Distracted -> alert (esp32Index 4, Red). The
  // unit suite briefly asserted the inverse; that would have sent At-Risk to
  // index 4, which MIRI-HW-007 renders as the red Distracted face, breaking
  // the app<->firmware colour contract without a reflash. The test was
  // corrected instead. Only interventions (concerned / alert) are gated -
  // BuddyEmotion.isIntervention is now true if and only if the user is inside
  // a cognitive block.
  BuddyEmotion _deriveEmotion({
    required MiriFocusClass? focusClass,
    required FocusState focusState,
    required bool inCognitiveBlock,
  }) {
    if (focusClass == null || focusState == FocusState.insufficient) {
      return BuddyEmotion.neutral; // MIRI-5STATE-01: was idle
    }

    if (!inCognitiveBlock) {
      // MIRI-UX-STATES-01 - one colour per state, in or out of a block:
      // green ALWAYS means Deep Work, blue ALWAYS means Shallow Work. Only
      // drift is flattened to NEUTRAL ("Free time") outside a study block,
      // so the no-nag rule is unchanged.
      return switch (focusClass) {
        MiriFocusClass.deepWork => BuddyEmotion.proud,
        MiriFocusClass.shallowWork => BuddyEmotion.focused,
        MiriFocusClass.atRisk ||
        MiriFocusClass.distracted =>
          BuddyEmotion.neutral, // ← everything flattens
      };
    }

    return switch (focusClass) {
      MiriFocusClass.deepWork =>
        BuddyEmotion.proud, // Deep Work -> PROUD (Green, index 0)
      MiriFocusClass.shallowWork =>
        BuddyEmotion.focused, // UX-03 - Shallow Work -> FOCUSED (Cyan, index 1)
      MiriFocusClass.atRisk =>
        BuddyEmotion.concerned, // At-Risk -> CONCERNED (Orange, index 3)
      MiriFocusClass.distracted =>
        BuddyEmotion.alert, // Distracted -> ALERT (Red, index 4)
    };
  }

  BuddyCommand buddyCommandFor(BuddyEmotion emotion) =>
      TriggerEmotionCommandDirect(emotion.esp32Index);

  FocusForecast forecastDriftRisk({
    required List<AlignmentRecord> history,
    Chronotype? chronotype,
  }) {
    final ct = chronotype ?? Chronotype.intermediate;
    final (goldStart, goldEnd) = ct.goldHourWindow;

    final total = List<int>.filled(24, 0);
    final drift = List<int>.filled(24, 0);
    final days = <int>{};
    for (final r in history) {
      // ISO-02 - an unscoreable window is not evidence that the hour was
      // drift-free. Counting it in total[h] without ever counting it in
      // drift[h] would pull the observed risk for that hour toward zero.
      if (r.status == AlignmentStatus.lowSignal) continue;
      final h = r.hour.clamp(0, 23);
      total[h] += 1;
      if (_isDriftStatus(r.status)) drift[h] += 1;
      days.add(r.recordedAt.year * 1000 + _dayOfYear(r.recordedAt));
    }

    final risk = List<double>.filled(24, 0.0);
    var weightedW = 0.0;
    var weightTotal = 0;

    for (var h = 0; h < 24; h++) {
      final inGold = _hourInWindow(h, goldStart, goldEnd);
      final prior = inGold ? 0.15 : 0.40;

      final n = total[h];
      final observed = (drift[h] + 1.0) / (n + 2.0);

      final w = n / (n + priorSmoothingK);
      risk[h] = (w * observed + (1 - w) * prior).clamp(0.0, 1.0);

      if (n > 0) {
        weightedW += w * n;
        weightTotal += n;
      }
    }

    final sampleSize = total.fold<int>(0, (a, b) => a + b);
    final confidence = weightTotal == 0 ? 0.0 : weightedW / weightTotal;

    int? peakDrift;
    int? peakFocus;
    var maxRisk = -1.0;
    var minRisk = 2.0;
    for (var h = 0; h < 24; h++) {
      if (risk[h] > maxRisk) {
        maxRisk = risk[h];
        peakDrift = h;
      }
      if (risk[h] < minRisk) {
        minRisk = risk[h];
        peakFocus = h;
      }
    }

    final basis = sampleSize < minRecordsForBlend
        ? ForecastBasis.chronotypePrior
        : (confidence >= observedDominantThreshold
              ? ForecastBasis.observedHistory
              : ForecastBasis.blended);

    return FocusForecast(
      predictedDriftRiskByHour: risk,
      peakDriftHour: peakDrift,
      peakFocusHour: peakFocus,
      basis: basis,
      confidence: confidence,
      sampleSize: sampleSize,
      distinctDays: days.length,
    );
  }

  // UX-02 - headlines are now derived from the CLASS, not the emotion.
  //
  // Under the old 1-to-1 map, `emotion` uniquely identified the class, so
  // switching on it was equivalent. With context gating it no longer is:
  // `focused` now means "Deep Work outside a block" and `neutral` covers
  // Shallow Work plus every drift class outside a cognitive block. Switching
  // on emotion would have printed "Shallow Work - making steady progress"
  // over a Deep Work verdict, and silently dropped the class entirely for
  // anything neutral.
  //
  // Drift classes outside a cognitive block deliberately fall through to the
  // forecast line rather than naming the drift: during free time there is no
  // plan to be off, so calling it out would be the nag this change removes.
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
          // PILOT-05 - this override only ever UPGRADES At-Risk/Distracted to
          // Shallow Work (see contentAwareOverride), so the old copy
          // "this looks off-plan" contradicted the state it accompanied.
          return 'Content check \u2014 this looks like study material.';
        case HeuristicOverride.contentAwareDrift:
          // MIRI-CTX-11 - the mirror of the case above. This one only ever
          // steps Deep Work / Shallow Work DOWN to At-Risk because what is
          // on screen is off-plan, so the copy has to say that. Per
          // core/ui/focus_copy.dart it must not name a raw class, and per
          // the note at the top of this switch it must not quote the class
          // the model produced either - the point is the model was wrong.
          return 'Content check \u2014 this does not look like the plan.';
        case HeuristicOverride.demoOverride:
          // MIRI-DEMO-01 - the demo engine builds its own headline directly
          // and never calls this function, so this branch is unreached in
          // practice. It exists only so this switch stays exhaustive.
          break;
        case HeuristicOverride.driftGrace:
          // MIRI-LADDER-01 - applied after synthesize(), never reaches here.
          break;
        case HeuristicOverride.buddyAck:
          // MIRI-SYNC-01 - applied after synthesize(), never reaches here.
          break;
        case HeuristicOverride.recoveryRamp:
          // MIRI-DEFENSE-A2 - applied after synthesize(), never reaches here.
          break;
        case HeuristicOverride.none:
          break;
      }
    }

    // MIRI-5STATE-01: "no reading yet" is now neutral, which also covers
    // free-time drift, so test the class itself rather than the face.
    if (focusClass != null) {
      switch (focusClass) {
        // UX-COPY-02 - use the STUDENT-FACING names, not the model's.
        //
        // core/ui/focus_copy.dart exists precisely to keep the raw class names
        // out of the UI ("Never show the raw class name in the UI"), and maps
        // deepWork/shallowWork/atRisk/distracted to Locked in / Ticking along /
        // Starting to drift / Off plan. This function had always ignored it,
        // and UX-COPY-01 made that visible: _StateCard shows displayLabel as
        // its title, so the Buddy tab read "Off plan" with "Distracted - free
        // time, so no plan to drift from." underneath. Title and subtitle
        // disagreed on the name AND on whether a plan existed.
        //
        // Every line below now opens with the same words the title uses, so
        // the card reads as one sentence, and Home - which shows the headline
        // with no title above it - still names the state.
        case MiriFocusClass.deepWork:
          return inCognitiveBlock
              ? '${MiriFocusClass.deepWork.displayLabel} \u2014 nice one.'
              : '${MiriFocusClass.deepWork.displayLabel} \u2014 even with '
                    'nothing scheduled.';
        case MiriFocusClass.shallowWork:
          return '${MiriFocusClass.shallowWork.displayLabel} \u2014 steady '
              'progress.';
        case MiriFocusClass.atRisk:
          // UI-FREEZE FIX: both branches must return. Falling through to the
          // forecast line made the headline identical across polls, so the
          // student saw stale text and read it as a frozen app.
          // Out of block the emotion is deliberately neutral (cyan), so the
          // copy must not announce a drift verdict the face is not showing.
          // Still returns - the fall-through to the forecast line was the
          // original freeze. It just no longer contradicts the avatar.
          // UX-COPY-01 - name the class, drop the judgement.
          //
          // The old out-of-block line ("Nothing scheduled right now") hid the
          // verdict entirely, so the Buddy tab showed an At-Risk bar at 90%
          // directly above a headline that mentioned no drift at all. The
          // no-nag intent is preserved - it still does not tell the student off
          // - but the copy no longer contradicts the model's own output two
          // cards below it.
          return inCognitiveBlock
              ? '${MiriFocusClass.atRisk.displayLabel} \u2014 worth a look.'
              : '${MiriFocusClass.atRisk.displayLabel} \u2014 but nothing is '
                    'scheduled, so it\u2019s your call.';
        case MiriFocusClass.distracted:
          // "Off plan" is the student-facing name for this class whether or
          // not a block exists, so the out-of-block line must not claim there
          // IS a plan. It says the class, then why MIRI is letting it go.
          return inCognitiveBlock
              ? '${MiriFocusClass.distracted.displayLabel} \u2014 for a while '
                    'now.'
              : '${MiriFocusClass.distracted.displayLabel} \u2014 but this is '
                    'free time, so there is nothing to drift from.';
      }
    }

    final drift = forecast.peakDriftHour;
    if (drift != null &&
        forecast.predictedDriftRiskByHour[drift] >= driftConcernThreshold) {
      return 'Heads up \u2014 you tend to drift around ${_fmtHour(drift)}.';
    }
    final focus = forecast.peakFocusHour;
    if (focus != null) {
      return 'Your focus window looks strongest around ${_fmtHour(focus)}.';
    }
    return 'All clear.';
  }

  bool _isDriftStatus(AlignmentStatus s) =>
      s == AlignmentStatus.distracted || s == AlignmentStatus.misaligned;

  bool _hourInWindow(int hour, int start, int end) {
    if (start <= end) return hour >= start && hour < end;
    return hour >= start || hour < end;
  }

  int _dayOfYear(DateTime d) => d.difference(DateTime(d.year)).inDays + 1;

  String _fmtHour(int hour) {
    final period = hour < 12 ? 'AM' : 'PM';
    final display = hour % 12 == 0 ? 12 : hour % 12;
    return '$display $period';
  }
}

