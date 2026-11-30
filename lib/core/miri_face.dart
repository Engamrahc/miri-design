// lib/core/miri_face.dart
//
// MIRI-FACE-01 — the four states, defined once.
//
// THE PROBLEM THIS SOLVES
// MIRI had six emotions (proud, focused, neutral, concerned, alert, idle), four
// ML classes, and three separate places deciding what to show: the Buddy tab
// painter, the overlay bubble, and the ESP32 index map. Nothing forced them to
// agree, so "the AI says Distracted" could mean an amber face in the app, an
// emoji in the bubble, and a different index on the hardware.
//
// Now there are four states, one per ML class, and every surface reads them
/// from here:
///
///   esp32Index  state          class          colour   face
///   0           deepWork       Deep Work      green    arc eyes, smile
///   1           shallowWork    Shallow Work   cyan     dot eyes, flat mouth
///   3           atRisk         At-Risk        amber    dot eyes, frown
///   4           distracted     Distracted     red      wide eyes, open mouth
///
/// MIRI-FACE-02: this table previously listed distracted=amber/2 and
/// atRisk=red/3. That never matched esp32Index or color below. Verified
/// against BuddyEmotion in miri_state_engine.dart (distracted == old alert,
/// red, "strongest intervention"; atRisk == old concerned, amber) and
/// against the equivalence already coded in fromLabel() below. The CODE was
/// correct; only this table was backwards -- do not "fix" esp32Index or
/// color to match the old table, they already match BuddyEmotion.
///
/// esp32Index is the wire contract with the ESP32. Changing IT means
/// reflashing firmware -- coordinate with Jhon before touching those
/// numbers.
library;


import 'package:flutter/material.dart';

enum MiriFace {
  deepWork,
  shallowWork,
  distracted,
  atRisk;

  /// ESP32 emotion index. THE WIRE CONTRACT — do not renumber casually.
  int get esp32Index => switch (this) {
    MiriFace.deepWork => 0, // PROUD
    MiriFace.shallowWork => 1, // FOCUSED
    MiriFace.atRisk => 3, // CONCERNED
    MiriFace.distracted => 4, // ALERT
  };

  /// Matches MiriFaceView.State.from() in Kotlin.
  String get id => name;

  String get label => switch (this) {
    MiriFace.deepWork => 'Deep Work',
    MiriFace.shallowWork => 'Shallow Work',
    MiriFace.distracted => 'Distracted',
    MiriFace.atRisk => 'At-Risk',
  };

  // Colours follow BuddyEmotion severity, not enum declaration order:
  // distracted == old alert (red, strongest intervention); atRisk == old
  // concerned (amber). See the header note above before "fixing" this.
  Color get color => switch (this) {
    MiriFace.deepWork => const Color(0xFF16A34A), // green
    MiriFace.shallowWork => const Color(0xFF0891B2), // cyan
    MiriFace.distracted => const Color(0xFFDC2626), // red (was BuddyEmotion.alert)
    MiriFace.atRisk => const Color(0xFFD97706), // amber (was BuddyEmotion.concerned)
  };

  /// Shown under the face in the Buddy tab.
  String get blurb => switch (this) {
    MiriFace.deepWork => 'Locked in. Proud of you.',
    MiriFace.shallowWork => 'Working, but lightly.',
    MiriFace.atRisk => 'Drifting from your plan.',
    MiriFace.distracted => "You've been off-plan a while.",
  };

  /// What the nudge bubble says. Kept short — two lines maximum on screen.
  String nudgeMessage(String? blockTitle) {
    final block = (blockTitle == null || blockTitle.trim().isEmpty)
        ? 'Deep Work'
        : blockTitle.trim();
    return switch (this) {
      MiriFace.deepWork => "Good job — you're right on $block. Proud of you!",
      MiriFace.shallowWork => 'Ticking along. Still on $block?',
      MiriFace.distracted => 'Hey — you scheduled $block right now.',
      MiriFace.atRisk => "You've been off $block for a while.",
    };
  }

  /// MIRI-NUDGE-04: all four states speak now, including the good ones — the
  /// companion should notice effort, not only failure.
  ///
  /// The protection against nagging is no longer WHICH state nudges, it is HOW
  /// OFTEN: a face CHANGE may nudge every [changeCooldown], while an unchanged
  /// drift state repeats only every [sustainedCooldown]. Positive states never
  /// repeat — praise on a timer stops meaning anything.
  bool get repeatsWhileUnchanged =>
      this == MiriFace.distracted || this == MiriFace.atRisk;

  /// Map from the model's class label. Accepts the ML label, the enum name,
  /// or the index as text, so callers don't need to normalise first.
  static MiriFace fromLabel(String? raw) {
    final s = (raw ?? '')
        .trim()
        .toLowerCase()
        .replaceAll('-', '')
        .replaceAll('_', '')
        .replaceAll(' ', '');
    return switch (s) {
      'deepwork' || '0' || 'proud' || 'focused' => MiriFace.deepWork,
      'shallowwork' || '1' || 'neutral' => MiriFace.shallowWork,
      'distracted' || 'alert' => MiriFace.distracted,
      'atrisk' || 'concerned' => MiriFace.atRisk,
      _ => MiriFace.shallowWork,
    };
  }

  /// 'idle' carries no judgement — MIRI is still working out what you are
  /// doing. Nudging on it would mean interrupting to say nothing.
  static bool isSilent(String? raw) {
    final s = (raw ?? '').trim().toLowerCase();
    return s == 'idle' || s == 'sleepy' || s.isEmpty || s == 'none';
  }
}

// ═══════════════════════════════════════════════════════════════════════════
// MIGRATION — what to change, in order
// ═══════════════════════════════════════════════════════════════════════════
//
// 1. miri_state_engine.dart — wherever BuddyEmotion is produced from the focus
//    class, return MiriFace.fromLabel(focusClass.label) instead. The six-value
//    BuddyEmotion enum can stay for now; map it at the boundary:
//
//       MiriFace.fromLabel(next.focusClass?.label)
//
// 2. buddy_tab.dart — replace _emotionSpecs (6 entries) and _specFor() with
//    MiriFace. _BuddyFacePainter keeps its geometry; switch its `emotion`
//    parameter to MiriFace and collapse the switch arms to four. The Kotlin
//    MiriFaceView already draws these four — keep the two in step.
//
// 3. The BLE dispatch in main.dart sends next.buddyCommand. Change it to
//    TriggerEmotionCommandDirect(face.esp32Index) so hardware and screen
//    always leave from the same value.
//
// 4. alignment_service.dart — replace the hardcoded nudge string:
//
//       final face = MiriFace.fromLabel(currentClassLabel);
//       if (face.shouldNudge) {
//         final shown = await MiriNudge.show(
//           message: face.nudgeMessage(block?.title),
//           emotion: face.id,          // Kotlin parses this with State.from()
//         );
//         if (!shown) { /* existing NotificationService fallback */ }
//       }
//
// ⚠ FIRMWARE: the ESP32 currently expects indices 0–5 (PROUD, FOCUSED, NEUTRAL,
// CONCERNED, ALERT, IDLE). Under four states it receives 0–3 only, and the
// meanings shift: old index 1 was FOCUSED, new index 1 is Shallow Work. Either
// reflash the ESP32 with the four-state table, or add a translation in
// BleNotifier (deepWork→0, shallowWork→1, distracted→3, atRisk→4) so the
// existing firmware still lights the right colour. Decide this with Jhon before
// the defense — a mismatch here is visible on stage.
