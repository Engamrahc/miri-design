// lib/core/session_timer.dart
//
// PILOT-TMR-01 - timer modes for a focus session (pilot feedback, Sept 2026).
//
// A session is still the SharedPreferences contract written by
// SessionStartScreen / AdHocSessionSheet. This file adds ONE key,
// kPrefSessionTimerMode, and never changes what the classifier reads:
//
//   countdown  - planned length = what the student picked (2..180 min).
//   countUp    - planned length = kCountUpCapMinutes. The expiry rule
//                (planned + 5 min) is unchanged, so MLService, the ambient
//                whitelist and ActiveSessionNotifier still agree to the
//                second about whether a session is live.
//   pomodoro   - planned length = PomodoroPlan.standard.totalMinutes.
//                Breaks are derived from elapsed time, so every isolate
//                (UI, audit, nudge) can tell a break apart with no extra
//                state.
//
// During a Pomodoro break the synthesis treats the moment as OUTSIDE a
// cognitive block. That reuses the existing no-nag rule (drift outside a
// planned block -> neutral, never nudged). No new state, no new class.

import 'package:shared_preferences/shared_preferences.dart';

/// The one new prefs key. Absent means countdown (every session before this
/// patch).
const String kPrefSessionTimerMode = 'current_session_timer_mode';

/// Pilot feedback: minimum session 5 -> 2 minutes.
const int kMinSessionMinutes = 2;

/// The classifier needs about 158 s of foreground use in its 5-minute window
/// before it will classify (MLService: 315 s median x 0.5). Shorter than this
/// and the whole session reads "Observing". Shown to the student as a hint,
/// never enforced.
const int kModelWarmupMinutes = 3;

/// Count-up sessions are open-ended for the student but still need a planned
/// length for the expiry contract. 3 hours.
const int kCountUpCapMinutes = 180;

/// PILOT-TEST-01 - bench-test switch. true = the face thresholds (grin,
/// worried, crying) count in SECONDS instead of minutes, and Pomodoro runs
/// 1 min focus / 1 min break. MUST be false for the defense and for
/// `flutter test` (the tests assume real timings).
const bool kPilotFastTest = false;

enum SessionTimerMode {
  countdown,
  countUp,
  pomodoro;

  String get prefValue => switch (this) {
    SessionTimerMode.countdown => 'countdown',
    SessionTimerMode.countUp => 'countup',
    SessionTimerMode.pomodoro => 'pomodoro',
  };

  String get label => switch (this) {
    SessionTimerMode.countdown => 'Timer',
    SessionTimerMode.countUp => 'Stopwatch',
    SessionTimerMode.pomodoro => 'Pomodoro',
  };

  static SessionTimerMode fromPref(String? raw) => switch (raw) {
    'countup' => SessionTimerMode.countUp,
    'pomodoro' => SessionTimerMode.pomodoro,
    _ => SessionTimerMode.countdown,
  };
}

/// One point on the Pomodoro clock.
class PomodoroPhase {
  const PomodoroPhase({
    required this.round,
    required this.isBreak,
    required this.remaining,
    required this.phaseLength,
  });

  /// 1-based focus round this phase belongs to.
  final int round;
  final bool isBreak;
  final Duration remaining;
  final Duration phaseLength;

  double get progress {
    final total = phaseLength.inSeconds;
    if (total <= 0) return 1;
    return ((total - remaining.inSeconds) / total).clamp(0.0, 1.0);
  }

  // Equality ignores [remaining] on purpose: providers that expose a phase
  // should only notify when the student moves to a new phase.
  @override
  bool operator ==(Object other) =>
      other is PomodoroPhase && other.round == round && other.isBreak == isBreak;

  @override
  int get hashCode => Object.hash(round, isBreak);
}

class PomodoroPlan {
  const PomodoroPlan({
    required this.focusMinutes,
    required this.breakMinutes,
    required this.rounds,
    required this.longBreakMinutes,
  });

  /// 4 x 25 min focus with 5 min breaks between. The 15 min long break is
  /// suggested at the end rather than timed, so the session closes on work.
  static const PomodoroPlan standard = kPilotFastTest
      ? PomodoroPlan(
          focusMinutes: 1,
          breakMinutes: 1,
          rounds: 4,
          longBreakMinutes: 1,
        )
      : PomodoroPlan(
          focusMinutes: 25,
          breakMinutes: 5,
          rounds: 4,
          longBreakMinutes: 15,
        );

  final int focusMinutes;
  final int breakMinutes;
  final int rounds;
  final int longBreakMinutes;

  int get totalMinutes => rounds * focusMinutes + (rounds - 1) * breakMinutes;

  PomodoroPhase phaseAt(Duration elapsed) {
    var t = elapsed.inSeconds;
    if (t < 0) t = 0;
    final focus = focusMinutes * 60;
    final brk = breakMinutes * 60;
    for (var r = 1; r <= rounds; r++) {
      if (t < focus) {
        return PomodoroPhase(
          round: r,
          isBreak: false,
          remaining: Duration(seconds: focus - t),
          phaseLength: Duration(seconds: focus),
        );
      }
      t -= focus;
      if (r == rounds) break;
      if (t < brk) {
        return PomodoroPhase(
          round: r,
          isBreak: true,
          remaining: Duration(seconds: brk - t),
          phaseLength: Duration(seconds: brk),
        );
      }
      t -= brk;
    }
    return PomodoroPhase(
      round: rounds,
      isBreak: false,
      remaining: Duration.zero,
      phaseLength: Duration(seconds: focus),
    );
  }
}

/// Isolate-safe break check for code that has no Riverpod (MiriNudge's audit
/// path). Reads the same keys MLService reads.
Future<bool> isPomodoroBreakNow() async {
  try {
    final prefs = await SharedPreferences.getInstance();
    if (SessionTimerMode.fromPref(prefs.getString(kPrefSessionTimerMode)) !=
        SessionTimerMode.pomodoro) {
      return false;
    }
    final startMs = prefs.getInt('session_start_time');
    if (startMs == null) return false;
    final start = DateTime.fromMillisecondsSinceEpoch(startMs);
    return PomodoroPlan.standard
        .phaseAt(DateTime.now().difference(start))
        .isBreak;
  } catch (_) {
    return false;
  }
}
