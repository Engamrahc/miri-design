// lib/providers/robot_sync.dart
//
// PILOT-HW-01 - what the robot's timer view should show right now.
//
// Pure function so the unit suite can check it. main.dart sends the result
// as SessionTimerCommand (opcode 0x05, firmware 2.9+) on session start/end,
// on every Pomodoro phase change, on BLE connect, and every 30 s while a
// session runs. The robot counts locally between syncs. Firmware older than
// 2.9 ignores the opcode.

import '../core/session_timer.dart';
import 'active_session_provider.dart';
import 'ble_provider.dart';

/// Robot clock modes. Must match tMode in MIRI_Buddy_v2_9_pilot.ino.
abstract class RobotClockMode {
  static const int none = 0;
  static const int countdown = 1;
  static const int countUp = 2;
  static const int pomodoroFocus = 3;
  static const int pomodoroBreak = 4;
  static const int done = 5;
}

SessionTimerCommand robotClockFor(ActiveSession? s, DateTime now) {
  if (s == null) return const SessionTimerCommand(mode: RobotClockMode.none);
  final planned = s.plannedDurationMinutes * 60;
  switch (s.timerMode) {
    case SessionTimerMode.countUp:
      return SessionTimerCommand(
        mode: RobotClockMode.countUp,
        seconds: s.elapsed(now).inSeconds,
        lengthSeconds: 3600,
      );
    case SessionTimerMode.pomodoro:
      const plan = PomodoroPlan.standard;
      if (s.isOvertime(now)) {
        return SessionTimerCommand(
          mode: RobotClockMode.done,
          round: plan.rounds,
          rounds: plan.rounds,
          lengthSeconds: planned,
        );
      }
      final p = plan.phaseAt(s.elapsed(now));
      return SessionTimerCommand(
        mode: p.isBreak
            ? RobotClockMode.pomodoroBreak
            : RobotClockMode.pomodoroFocus,
        round: p.round,
        rounds: plan.rounds,
        seconds: p.remaining.inSeconds,
        lengthSeconds: p.phaseLength.inSeconds,
      );
    case SessionTimerMode.countdown:
      if (s.isOvertime(now)) {
        return SessionTimerCommand(
          mode: RobotClockMode.done,
          lengthSeconds: planned,
        );
      }
      return SessionTimerCommand(
        mode: RobotClockMode.countdown,
        seconds: s.remaining(now).inSeconds,
        lengthSeconds: planned,
      );
  }
}
