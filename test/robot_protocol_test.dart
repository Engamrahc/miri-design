// test/robot_protocol_test.dart
//
// PILOT-HW - app side of firmware 2.9 opcodes 0x05 (clock) and 0x06 (reaction).

import 'package:flutter_test/flutter_test.dart';

import 'package:ecm/core/session_timer.dart';
import 'package:ecm/providers/active_session_provider.dart';
import 'package:ecm/providers/miri_reaction_provider.dart';
import 'package:ecm/providers/robot_sync.dart';

ActiveSession _s(SessionTimerMode mode, int minutes, DateTime start) =>
    ActiveSession(
      activityId: 'studying',
      taskLabel: 't',
      startTime: start,
      plannedDurationMinutes: minutes,
      timerMode: mode,
    );

void main() {
  final start = DateTime(2026, 9, 29, 9);

  test('no session -> clock off', () {
    expect(robotClockFor(null, start).mode, RobotClockMode.none);
  });

  test('countdown sends remaining seconds, then done', () {
    final s = _s(SessionTimerMode.countdown, 25, start);
    final c = robotClockFor(s, start.add(const Duration(minutes: 10)));
    expect(c.mode, RobotClockMode.countdown);
    expect(c.seconds, 15 * 60);
    expect(c.lengthSeconds, 25 * 60);
    expect(
      robotClockFor(s, start.add(const Duration(minutes: 26))).mode,
      RobotClockMode.done,
    );
  });

  test('stopwatch sends elapsed seconds', () {
    final s = _s(SessionTimerMode.countUp, kCountUpCapMinutes, start);
    final c = robotClockFor(s, start.add(const Duration(seconds: 125)));
    expect(c.mode, RobotClockMode.countUp);
    expect(c.seconds, 125);
  });

  test('pomodoro focus and break phases', () {
    final s = _s(
      SessionTimerMode.pomodoro,
      PomodoroPlan.standard.totalMinutes,
      start,
    );
    final focus = robotClockFor(s, start.add(const Duration(minutes: 31)));
    expect(focus.mode, RobotClockMode.pomodoroFocus);
    expect(focus.round, 2);
    expect(focus.rounds, 4);
    expect(focus.seconds, 24 * 60);
    final brk = robotClockFor(s, start.add(const Duration(minutes: 26)));
    expect(brk.mode, RobotClockMode.pomodoroBreak);
    expect(brk.seconds, 4 * 60);
  });

  test('reaction ids match the firmware RX_* table', () {
    expect(MiriReaction.sessionStarted.index, 0);
    expect(MiriReaction.sessionCompleted.index, 1);
    expect(MiriReaction.sessionEndedEarly.index, 2);
    expect(MiriReaction.breakStarted.index, 3);
    expect(MiriReaction.focusResumed.index, 4);
    expect(MiriReaction.buddyConnected.index, 5);
    expect(MiriReaction.buddyDisconnected.index, 6);
  });
}
