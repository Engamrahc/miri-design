// test/background_pump_test.dart
//
// MIRI-DEFENSE-A1 - reproduces the "Buddy only reacts after reopening MIRI"
// bug at the framework level, and proves the fix.
//
// In the app, ProviderScope hands Riverpod a vsync that only runs on the next
// Flutter frame. Android sends no frames while MIRI is minimised. Here a
// vsync that never runs stands in for "no frames".

// ignore_for_file: invalid_use_of_internal_member

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';

class _Live extends StateNotifier<int> {
  _Live() : super(0);
  void publish(int v) => state = v;
}

final _liveProvider = StateNotifierProvider<_Live, int>((ref) => _Live());

/// Stands in for engineSynthesisProvider (a derived Provider).
final _engineProvider = Provider<int>((ref) => ref.watch(_liveProvider) * 10);

/// Stands in for driftLadderProvider (listens to the derived provider).
class _Ladder extends StateNotifier<int> {
  _Ladder() : super(-1);
  void offer(int v) => state = v;
}

final _ladderProvider = StateNotifierProvider<_Ladder, int>((ref) {
  final n = _Ladder();
  ref.listen<int>(_engineProvider, (_, v) => n.offer(v), fireImmediately: true);
  return n;
});

/// Stands in for miriSynthesisProvider.
final _synthProvider = Provider<int>((ref) => ref.watch(_ladderProvider));

void main() {
  test('without frames the BLE listener never fires; the pump fixes it', () async {
    final c = ProviderContainer();
    addTearDown(c.dispose);
    // "App minimised": scheduled provider refreshes never run.
    c.scheduler.flutterVsyncs.add((_) {});

    final sent = <int>[];
    c.listen<int>(_synthProvider, (_, v) => sent.add(v)); // = BLE dispatch

    c.read(_liveProvider.notifier).publish(1); // classifier publishes
    await Future<void>.delayed(const Duration(milliseconds: 50));
    expect(sent, isEmpty, reason: 'bug: nothing leaves the phone');

    // MIRI-DEFENSE-A1 pump: read the chain.
    c.read(_engineProvider);
    c.read(_synthProvider);
    expect(sent, [10], reason: 'fix: command dispatched without a frame');
  });
}
