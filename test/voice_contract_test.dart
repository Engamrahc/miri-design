// test/voice_contract_test.dart
//
// PILOT-VOICE-01 - every sound has an asset, every reaction has a sound, and
// the reaction ids the robot relies on did not move.

import 'dart:io';

import 'package:flutter_test/flutter_test.dart';

import 'package:ecm/providers/miri_reaction_provider.dart';
import 'package:ecm/services/miri_state_engine.dart';
import 'package:ecm/services/miri_voice.dart';

void main() {
  test('every MiriSound has a WAV file in assets/voice', () {
    for (final s in MiriSound.values) {
      expect(File('assets/${s.asset}').existsSync(), isTrue, reason: s.name);
    }
  });

  test('every reaction maps to a sound', () {
    for (final r in MiriReaction.values) {
      expect(MiriVoice.forReaction(r), isA<MiriSound>());
    }
  });

  test('welcomeBack is appended at index 7 (robot RX_WELCOME)', () {
    expect(MiriReaction.welcomeBack.index, 7);
  });

  test('yawn when falling asleep, wake when waking up', () {
    expect(
      MiriVoice.forFaceChange(BuddyEmotion.focused, BuddyEmotion.neutral),
      MiriSound.yawn,
    );
    expect(
      MiriVoice.forFaceChange(BuddyEmotion.neutral, BuddyEmotion.proud),
      MiriSound.wake,
    );
    expect(MiriVoice.forStronger(BuddyEmotion.alert), MiriSound.sob);
  });
}
