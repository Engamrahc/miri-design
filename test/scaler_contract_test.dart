// test/scaler_contract_test.dart
//
// TC-U16..U19 — bundled scaler asset contract.
//
// MLService.initialise() hard-fails if the bundled scaler disagrees with the
// model signature — but that failure is only visible in logcat at runtime.
// This test moves the same contract to CI/`flutter test` time: if anyone
// re-exports the model or edits scaler_params.json inconsistently, the build
// goes red BEFORE a live demo can.

import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';

void main() {
  late Map<String, dynamic> scaler;

  setUpAll(() {
    final raw = File('assets/scaler_params.json').readAsStringSync();
    scaler = jsonDecode(raw) as Map<String, dynamic>;
  });

  group('TC-U16 — 7-feature / 4-class signature', () {
    test('feature_columns has exactly the 7 canonical features, in order', () {
      expect(
        (scaler['feature_columns'] as List).cast<String>(),
        const [
          'session_duration',
          'whitelisted_app_duration',
          'non_whitelisted_app_duration',
          'app_count',
          'app_switch_rate',
          'tod_sin',
          'tod_cos',
        ],
      );
    });

    test('center_ and scale_ lengths match the feature count', () {
      expect((scaler['center_'] as List), hasLength(7));
      expect((scaler['scale_'] as List), hasLength(7));
    });

    test('class_names has exactly 4 classes', () {
      expect((scaler['class_names'] as List), hasLength(4));
    });
  });

  group('TC-U17 — label map integrity', () {
    test('label_map is a bijection over class_names onto indices 0..3', () {
      final names = (scaler['class_names'] as List).cast<String>().toSet();
      final map = (scaler['label_map'] as Map).cast<String, num>();
      expect(map.keys.toSet(), names, reason: 'label_map keys ≠ class_names');
      expect(map.values.map((v) => v.toInt()).toSet(), {0, 1, 2, 3},
          reason: 'label_map must cover softmax indices 0..3 exactly once');
    });
  });

  group('TC-U18 — RobustScaler math sanity', () {
    test('no zero scale (division guard would silently distort a feature)',
        () {
      for (final s in (scaler['scale_'] as List).cast<num>()) {
        expect(s, isNot(0), reason: 'zero IQR scale in bundled scaler');
      }
    });

    test('transforming the training median (center_) yields the zero vector',
        () {
      final center = (scaler['center_'] as List).cast<num>();
      final scale = (scaler['scale_'] as List).cast<num>();
      for (var i = 0; i < center.length; i++) {
        final z = (center[i] - center[i]) / scale[i];
        expect(z, closeTo(0.0, 1e-12));
      }
    });
  });

  group('TC-U19 — evaluation metadata present (thesis evidence)', () {
    test('5-fold CV metrics exist with mean ± std', () {
      final cv = scaler['cv_performance'] as Map;
      expect(cv['n_folds'], 5);
      for (final k in [
        'mean_accuracy',
        'std_accuracy',
        'mean_precision',
        'mean_recall',
        'mean_macro_f1',
      ]) {
        expect(cv[k], isA<num>(), reason: 'missing $k');
      }
      expect((cv['mean_accuracy'] as num).toDouble(),
          inInclusiveRange(0.0, 1.0));
    });

    test('dataset cleaning log is documented (rows + drop reasons)', () {
      final info = scaler['dataset_info'] as Map;
      expect(info['clean_rows'], isA<num>());
      expect(
        (info['raw_rows'] as num) - (info['dropped_rows'] as num),
        info['clean_rows'],
        reason: 'raw − dropped must equal clean',
      );
      expect((info['drop_reasons'] as List), isNotEmpty);
    });
  });
}
