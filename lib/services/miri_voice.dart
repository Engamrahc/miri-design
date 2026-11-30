// lib/services/miri_voice.dart
//
// PILOT-VOICE-01 - MIRI's own voice.
//
// Pilot feedback asked for MIRI to "have its own language", like the
// babbling characters in animated films. The clips in assets/voice/ are
// ORIGINAL: synthesized syllables (no samples, no copyrighted voices), each
// under about one second.
//
// Rules:
//   * plays only while MIRI is on screen (never inside other apps);
//   * mixes with other audio and respects the phone's silent mode;
//   * at most one clip every 1.2 s, so a burst of events stays quiet;
//   * the student can turn it off (tap the MIRI logo > MIRI's voice).

import 'package:audioplayers/audioplayers.dart';
import 'package:flutter/foundation.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../providers/miri_reaction_provider.dart';
import 'miri_nudge.dart';
import 'miri_state_engine.dart';

enum MiriSound {
  hello,
  letsgo,
  nailedit,
  stopped,
  breaktime,
  backtoit,
  buddylost,
  welcome,
  yawn,
  wake,
  proud,
  focused,
  concerned,
  alert,
  grin,
  worried,
  sob,
  giggle, // MIRI-SYNC-01: same melody as firmware 3.1 PH_GIGGLE
  byebye; // MIRI-SYNC-01: same melody as firmware 3.1 PH_BYE

  String get asset => 'voice/$name.wav';
}

class MiriVoice {
  MiriVoice._();

  static const String prefKey = 'miri_voice_enabled';
  static const Duration _minGap = Duration(milliseconds: 1200);

  static bool enabled = true;
  static bool _ready = false;
  static AudioPlayer? _player;

  /// MIRI-UX-07 - a second player for sounds the student asked for by
  /// touching MIRI (pet, say hi). It plays as media, so it is heard even when
  /// the ringer is on silent; automatic sounds (face changes) stay on the
  /// first player, which respects silent mode.
  static AudioPlayer? _tapPlayer;
  static DateTime _last = DateTime.fromMillisecondsSinceEpoch(0);

  static Future<void> init() async {
    try {
      final prefs = await SharedPreferences.getInstance();
      enabled = prefs.getBool(prefKey) ?? true;
      final p = AudioPlayer(playerId: 'miri_voice');
      await p.setAudioContext(
        AudioContextConfig(
          focus: AudioContextConfigFocus.mixWithOthers,
          respectSilence: true,
        ).build(),
      );
      await p.setReleaseMode(ReleaseMode.stop);
      await p.setVolume(0.8);
      _player = p;
      final tp = AudioPlayer(playerId: 'miri_voice_tap');
      await tp.setAudioContext(
        AudioContextConfig(
          focus: AudioContextConfigFocus.mixWithOthers,
          respectSilence: false,
        ).build(),
      );
      await tp.setReleaseMode(ReleaseMode.stop);
      await tp.setVolume(0.9);
      _tapPlayer = tp;
      _ready = true;
    } catch (e) {
      debugPrint('[MiriVoice] init failed: $e');
    }
  }

  static Future<void> setEnabled(bool value) async {
    enabled = value;
    try {
      final prefs = await SharedPreferences.getInstance();
      await prefs.setBool(prefKey, value);
    } catch (_) {}
  }

  static Future<void> play(
    MiriSound sound, {
    bool force = false,
    bool tap = false,
  }) async {
    final p = tap ? (_tapPlayer ?? _player) : _player;
    if (!enabled || !_ready || p == null) return;
    if (!MiriNudge.appInForeground) return;
    final now = DateTime.now();
    if (!force && now.difference(_last) < _minGap) return;
    _last = now;
    try {
      await p.stop();
      await p.play(AssetSource(sound.asset));
      debugPrint('[MiriVoice] ${sound.name}${tap ? " (tap)" : ""}');
    } catch (e) {
      debugPrint('[MiriVoice] play failed: $e');
    }
  }

  /// Sound for a reaction pulse.
  static MiriSound forReaction(MiriReaction r) => switch (r) {
    MiriReaction.sessionStarted => MiriSound.letsgo,
    MiriReaction.sessionCompleted => MiriSound.nailedit,
    MiriReaction.sessionEndedEarly => MiriSound.stopped,
    MiriReaction.breakStarted => MiriSound.breaktime,
    MiriReaction.focusResumed => MiriSound.backtoit,
    MiriReaction.buddyConnected => MiriSound.hello,
    MiriReaction.buddyDisconnected => MiriSound.byebye,
    MiriReaction.welcomeBack => MiriSound.welcome,
    MiriReaction.petted => MiriSound.giggle,
    MiriReaction.buddyTouched => MiriSound.giggle,
    MiriReaction.appHello => MiriSound.hello,
  };

  /// Sound for a face change, or null for none.
  static MiriSound? forFaceChange(BuddyEmotion? from, BuddyEmotion to) {
    // MIRI-5STATE-01: neutral is the gray sleeping state now (was idle).
    if (to == BuddyEmotion.neutral &&
        from != null &&
        from != BuddyEmotion.neutral) {
      return MiriSound.yawn;
    }
    if (from == BuddyEmotion.neutral && to != BuddyEmotion.neutral) {
      return MiriSound.wake;
    }
    return switch (to) {
      BuddyEmotion.proud => MiriSound.proud,
      BuddyEmotion.focused => MiriSound.focused,
      BuddyEmotion.concerned => MiriSound.concerned,
      BuddyEmotion.alert => MiriSound.alert,
      _ => null,
    };
  }

  /// Sound when a face moves to its stronger version (grin, worried, crying).
  static MiriSound? forStronger(BuddyEmotion e) => switch (e) {
    BuddyEmotion.proud => MiriSound.grin,
    BuddyEmotion.concerned => MiriSound.worried,
    BuddyEmotion.alert => MiriSound.sob,
    _ => null,
  };
}

