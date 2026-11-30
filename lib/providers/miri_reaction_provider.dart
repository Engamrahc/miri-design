// lib/providers/miri_reaction_provider.dart
//
// PILOT-FX-01 - short reactions to things the student DID.
//
// The face still belongs to the four ML classes (via BuddyEmotion). A
// reaction is a 2-4 second pulse played over that face when an EVENT happens:
// a session starts or ends, a Pomodoro break begins, the buddy connects or
// drops. It then expires on its own and the class face is back. It holds no
// state, drives no nudge, and never changes what the classifier or the
// state engine decided. Idle-over-content precedence is untouched.
//
// On the robot, a few positive reactions briefly borrow an EXISTING firmware
// face (robotIndex below, 0..5 wire table, TC-U31 unchanged). ALERT (4) is
// never used as a pulse: the firmware holds its buzz until the touch pad is
// pressed.

import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../services/miri_state_engine.dart';
import 'focus_synthesis_providers.dart';

// PILOT-HW-02: the ORDER of these values is a wire contract. index is the
// reaction id sent to the robot (opcode 0x06) and must match RX_* in
// MIRI_Buddy_v2_9_pilot.ino. Append new values at the end only.
enum MiriReaction {
  sessionStarted,
  sessionCompleted,
  sessionEndedEarly,
  breakStarted,
  focusResumed,
  buddyConnected,
  buddyDisconnected,
  // PILOT-FX-04: after 10+ minutes away. Appended last (index 7 = robot
  // RX_WELCOME in firmware 3.0).
  welcomeBack,
  // MIRI-SYNC-01: appended so robot ids 0-7 never move.
  petted, // the app face was tapped (robot RX_PET = 10)
  buddyTouched, // the physical Buddy's head was touched (app only)
  appHello; // MIRI says hi when the app opens (robot RX_HELLO = 5)

  Duration get duration => switch (this) {
    MiriReaction.sessionCompleted => const Duration(seconds: 4),
    MiriReaction.sessionEndedEarly => const Duration(seconds: 4),
    MiriReaction.buddyDisconnected => const Duration(seconds: 4),
    _ => const Duration(seconds: 3),
  };

  /// Two or three words under the face.
  String get caption => switch (this) {
    MiriReaction.sessionStarted => "Let's go!",
    MiriReaction.sessionCompleted => 'Nailed it!',
    MiriReaction.sessionEndedEarly => 'Stopped early',
    MiriReaction.breakStarted => 'Break time',
    MiriReaction.focusResumed => 'Back to it',
    MiriReaction.buddyConnected => 'Buddy here',
    MiriReaction.buddyDisconnected => 'Buddy lost',
    MiriReaction.welcomeBack => 'Welcome back!',
    MiriReaction.petted => 'Hehe!',
    MiriReaction.buddyTouched => 'You patted me!',
    MiriReaction.appHello => "Hi, I'm MIRI!",
  };

  /// Eye colour during the pulse (eye-colour feedback).
  Color get eyeColor => switch (this) {
    MiriReaction.sessionStarted => const Color(0xFF16A34A),
    MiriReaction.sessionCompleted => const Color(0xFFFACC15),
    MiriReaction.sessionEndedEarly => const Color(0xFF60A5FA),
    MiriReaction.breakStarted => const Color(0xFF2DD4BF),
    MiriReaction.focusResumed => const Color(0xFF16A34A),
    MiriReaction.buddyConnected => const Color(0xFF38BDF8),
    MiriReaction.buddyDisconnected => const Color(0xFF94A3B8),
    MiriReaction.welcomeBack => const Color(0xFF38BDF8),
    MiriReaction.petted => const Color(0xFFFACC15),
    MiriReaction.buddyTouched => const Color(0xFFFACC15),
    MiriReaction.appHello => const Color(0xFF38BDF8),
  };

  /// Existing firmware face to flash on the robot, or null for none.
  int? get robotIndex => switch (this) {
    MiriReaction.sessionStarted => 1, // FOCUSED
    MiriReaction.sessionCompleted => 0, // PROUD
    MiriReaction.breakStarted => 2, // NEUTRAL
    MiriReaction.focusResumed => 1, // FOCUSED
    _ => null,
  };
}

@immutable
class MiriReactionEvent {
  const MiriReactionEvent(this.reaction, this.at);
  final MiriReaction reaction;
  final DateTime at;
}

class MiriReactionNotifier extends StateNotifier<MiriReactionEvent?> {
  MiriReactionNotifier() : super(null);

  Timer? _clear;

  void fire(MiriReaction reaction) {
    if (!mounted) return;
    _clear?.cancel();
    state = MiriReactionEvent(reaction, DateTime.now());
    debugPrint('[Reaction] ${reaction.name}');
    _clear = Timer(reaction.duration, () {
      if (mounted) state = null;
    });
  }

  @override
  void dispose() {
    _clear?.cancel();
    super.dispose();
  }
}

final miriReactionProvider =
    StateNotifierProvider<MiriReactionNotifier, MiriReactionEvent?>(
      (ref) => MiriReactionNotifier(),
    );

// -----------------------------------------------------------------------------
// PILOT-FX-02 - how long the current face has held.
//
// Drives expression INTENSITY inside a class (grin after long Deep Work,
// worried brows after sustained At-Risk, crying after sustained Distracted in
// a planned block). Resets whenever the BuddyEmotion changes.
// -----------------------------------------------------------------------------

class BuddyEmotionSinceNotifier extends StateNotifier<DateTime> {
  BuddyEmotionSinceNotifier() : super(DateTime.now());
  BuddyEmotion? _last;

  void offer(BuddyEmotion? e) {
    if (!mounted) return;
    if (e != _last) {
      _last = e;
      state = DateTime.now();
    }
  }
}

final buddyEmotionSinceProvider =
    StateNotifierProvider<BuddyEmotionSinceNotifier, DateTime>((ref) {
      final n = BuddyEmotionSinceNotifier();
      ref.listen<MiriSynthesis?>(miriSynthesisProvider, (previous, next) {
        n.offer(next?.buddyEmotion);
      }, fireImmediately: true);
      return n;
    });
