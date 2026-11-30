// lib/providers/session_timer_providers.dart
//
// PILOT-TMR-02 - live Pomodoro phase for the UI and the synthesis.

import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../core/session_timer.dart';
import 'active_session_provider.dart';

/// 10 s heartbeat. A phase boundary is picked up within 10 s; the on-screen
/// countdown has its own 1 s ticker.
final _pomodoroTickProvider = StreamProvider<int>(
  (ref) => Stream<int>.periodic(const Duration(seconds: 10), (i) => i),
);

/// Current Pomodoro phase, or null when no Pomodoro session is running.
/// PomodoroPhase equality ignores the countdown, so listeners only hear
/// about real phase changes.
final pomodoroPhaseProvider = Provider<PomodoroPhase?>((ref) {
  ref.watch(_pomodoroTickProvider);
  final session = ref.watch(activeSessionProvider);
  if (session == null || session.timerMode != SessionTimerMode.pomodoro) {
    return null;
  }
  return PomodoroPlan.standard.phaseAt(
    DateTime.now().difference(session.startTime),
  );
});

final pomodoroOnBreakProvider = Provider<bool>(
  (ref) => ref.watch(pomodoroPhaseProvider)?.isBreak ?? false,
);
