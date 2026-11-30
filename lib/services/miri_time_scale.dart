// lib/services/miri_time_scale.dart
//
// MIRI-DEFENSE-D1 - one time scale for every timing constant in the live
// pipeline.
//
// WHY THIS EXISTS
// The production pipeline is tuned for real study sessions: a 5-minute
// observation window (matched to the ~315 s training windows), a 20 s poll,
// hysteresis dwells, a 60 s escalation ladder and a step-by-step recovery
// ladder. A natural Deep Work -> Distracted -> Deep Work cycle therefore takes
// several minutes, which is right for a student and wrong for a 2-minute
// panel demo.
//
// Accelerated Demo Mode divides WALL-CLOCK time, not the feature space:
//   * the observation window shrinks from 300 s to 300 / factor seconds,
//   * the duration features are multiplied back by the same factor, so the
//     vector the TFLite model receives still lives on the 0-300 s support it
//     was trained on (whitelisted + non-whitelisted always <= ~300 s),
//   * the poll, the hysteresis dwells and both ladders are divided by the
//     same factor.
// The model, the scaler and the softmax are untouched. Every state shown in
// Accelerated mode is a REAL inference on REAL usage events, only on a
// compressed clock. That is the honest answer to "is the demo faked?".
//
// factor == 1.0 is production. Nothing in the app changes behaviour unless
// the presenter turns Accelerated mode on.

import 'package:flutter/foundation.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:shared_preferences/shared_preferences.dart';

/// Pure static holder so non-Riverpod code (MLService, notifiers built
/// outside a ref) can read the factor without a dependency.
abstract final class MiriTimeScale {
  /// 1.0 = production. kAcceleratedFactor while the demo mode is on.
  static double _factor = 1.0;

  /// The default compression. 5x maps the 300 s window to 60 s, the 60 s
  /// escalation ladder to 12 s, and a ~4-minute natural recovery to under a
  /// minute: the whole four-state cycle fits inside a 2-minute demo slot.
  static const double kAcceleratedFactor = 5.0;

  static double get factor => _factor;
  static bool get isAccelerated => _factor > 1.0;

  /// Divides a production duration by the current factor. Never returns
  /// less than [floor] so a timer cannot collapse to zero.
  static Duration scale(
    Duration production, {
    Duration floor = const Duration(milliseconds: 500),
  }) {
    if (_factor <= 1.0) return production;
    final ms = (production.inMilliseconds / _factor).round();
    return Duration(milliseconds: ms < floor.inMilliseconds
        ? floor.inMilliseconds
        : ms);
  }

  /// Visible for tests only.
  @visibleForTesting
  static void debugSetFactor(double f) => _factor = f < 1.0 ? 1.0 : f;

  static void _set(double f) {
    _factor = f < 1.0 ? 1.0 : f;
    debugPrint('[MiriTimeScale] factor=${_factor.toStringAsFixed(1)}x');
  }
}

const String kPrefAcceleratedDemo = 'miri_accelerated_demo_v1';

/// UI-facing toggle. Persisted so a phone that is rebooted between the
/// rehearsal and the defense keeps the same setting.
final acceleratedDemoProvider =
    StateNotifierProvider<AcceleratedDemoNotifier, bool>(
      (ref) => AcceleratedDemoNotifier(),
    );

class AcceleratedDemoNotifier extends StateNotifier<bool> {
  AcceleratedDemoNotifier() : super(false) {
    _load();
  }

  Future<void> _load() async {
    try {
      final prefs = await SharedPreferences.getInstance();
      final on = prefs.getBool(kPrefAcceleratedDemo) ?? false;
      if (!mounted) return;
      MiriTimeScale._set(on ? MiriTimeScale.kAcceleratedFactor : 1.0);
      state = on;
    } catch (e) {
      debugPrint('[MiriTimeScale] load failed: $e');
    }
  }

  Future<void> set(bool on) async {
    MiriTimeScale._set(on ? MiriTimeScale.kAcceleratedFactor : 1.0);
    state = on;
    try {
      final prefs = await SharedPreferences.getInstance();
      await prefs.setBool(kPrefAcceleratedDemo, on);
    } catch (e) {
      debugPrint('[MiriTimeScale] persist failed: $e');
    }
  }
}
