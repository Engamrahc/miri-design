// lib/providers/content_providers.dart
//
// MIRI-CTX-04f — content state as a first-class provider.
//
// Refresh policy (rule-based, no magic):
//   • immediately on subscribe
//   • on every native "new title" push          (sub-second reaction)
//   • every 3 s while any widget is watching    (catches skip-reason changes,
//                                                ageing, service death)
// Native is the single source of truth; the push only triggers a re-read.
//
// Depends on ContentChannel in services/system_bridge_content.dart — the same
// code path SystemBridge and ContentEvaluator use. One implementation, three
// callers.

import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../models/content_signal.dart';
import '../services/system_bridge_content.dart';

const Duration kContentPollInterval = Duration(seconds: 3);

/// The live content signal. Always emits — never leaves the UI with nothing.
final contentSignalProvider = StreamProvider<MiriContentSignal>((ref) {
  final controller = StreamController<MiriContentSignal>();

  MiriContentSignal? last;
  var lastKey = '';
  var closed = false;

  Future<void> refresh() async {
    if (closed) return;
    final signal = await ContentChannel.signal();
    if (closed) return;
    // MIRI-DEFENSE-B5 - printed in release builds too, but only when the
    // reading state changes (ageMs alone moves every tick).
    final key =
        '${signal.health.name}|${signal.displayPackage}|${signal.surface}|'
        '${signal.worthEvaluating}|${signal.skipReason}';
    if (key != lastKey) {
      lastKey = key;
      debugPrint(signal.debugLine);
    } else if (kDebugMode && signal != last) {
      debugPrint(signal.debugLine);
    }
    last = signal;
    // Emitted every tick even when identity is unchanged: ageMs moves.
    controller.add(signal);
  }

  refresh();

  final timer = Timer.periodic(kContentPollInterval, (_) => refresh());
  final sub = ContentChannel.changes().listen((_) => refresh());

  ref.onDispose(() {
    closed = true;
    timer.cancel();
    sub.cancel();
    controller.close();
  });

  return controller.stream;
});

/// Just the title, for anything that only needs the string (state engine,
/// LLM evaluator, decision trail). Empty unless the capture is opted-in,
/// fresh, and on an evaluable surface.
final currentContentTitleProvider = Provider<String>((ref) {
  final s = ref.watch(contentSignalProvider).valueOrNull;
  if (s == null) return '';
  return s.worthEvaluating ? s.title : '';
});

/// True only when the extracted title is safe and current enough to evaluate.
final contentWorthEvaluatingProvider = Provider<bool>((ref) {
  return ref.watch(contentSignalProvider).valueOrNull?.worthEvaluating ?? false;
});

/// Toggle controller for the Settings switch and the inline switch on the card.
class ContentAwarenessController extends StateNotifier<bool> {
  ContentAwarenessController(this._ref) : super(false) {
    _load();
  }

  final Ref _ref;

  Future<void> _load() async {
    state = await ContentChannel.isAwarenessEnabled();
  }

  Future<void> set(bool enabled) async {
    state = await ContentChannel.setAwareness(enabled);
    // Force an immediate re-read so the card flips without waiting 3 s.
    _ref.invalidate(contentSignalProvider);
  }
}

final contentAwarenessProvider =
    StateNotifierProvider<ContentAwarenessController, bool>((ref) {
      return ContentAwarenessController(ref);
    });

