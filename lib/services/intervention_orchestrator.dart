import 'package:flutter_riverpod/flutter_riverpod.dart';

// -----------------------------------------------------------------------------
// Models
// -----------------------------------------------------------------------------

class InterventionEvent {
  final DateTime firedAt;
  final String reason;
  final List<String> actions;

  InterventionEvent({
    required this.firedAt,
    required this.reason,
    required this.actions,
  });
}

// -----------------------------------------------------------------------------
// Providers
// -----------------------------------------------------------------------------

/// Stores the most recent intervention so the Dashboard card can display it.
final lastInterventionProvider = StateProvider<InterventionEvent?>(
  (ref) => null,
);

/// Provides the orchestrator to the UI (used by the Test Nudge button).
final interventionOrchestratorProvider =
    StateNotifierProvider<InterventionOrchestrator, AsyncValue<void>>((ref) {
      return InterventionOrchestrator(ref);
    });

// -----------------------------------------------------------------------------
// Service (Mock Hardware Brain)
// -----------------------------------------------------------------------------

class InterventionOrchestrator extends StateNotifier<AsyncValue<void>> {
  final Ref _ref;

  InterventionOrchestrator(this._ref) : super(const AsyncValue.data(null));

  /// Called when the user presses "Send test nudge" on the BLE Pairing Screen
  Future<void> previewIntervention() async {
    state = const AsyncValue.loading();

    // 1. Simulate a short Bluetooth communication delay
    await Future.delayed(const Duration(milliseconds: 600));

    // 2. Create a mock intervention event
    final testEvent = InterventionEvent(
      firedAt: DateTime.now(),
      reason: 'Manual test nudge triggered from buddy setup.',
      actions: ['Gentle Pulse', 'Green LED Blink'],
    );

    // 3. Save it to the state provider so the Dashboard UI updates instantly!
    _ref.read(lastInterventionProvider.notifier).state = testEvent;

    state = const AsyncValue.data(null);
  }

  /// This will eventually be called by your ML/UsageStats worker
  /// when it detects the user is distracted.
  Future<void> triggerDistractionIntervention(String distractionSource) async {
    final event = InterventionEvent(
      firedAt: DateTime.now(),
      reason: 'Intention Gap detected: opened $distractionSource',
      actions: ['Moderate Servo Movement', 'Red LED Pulse'],
    );

    _ref.read(lastInterventionProvider.notifier).state = event;
  }
}
