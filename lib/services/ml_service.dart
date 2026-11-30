// TARGET PATH:  lib/services/ml_service.dart   (REPLACES the previous version)
//
// MIRI - On-device behavioural focus classifier (TensorFlow Lite, Edge AI).
//
// What changed in this revision (saturation safeguards + train/serve skew fix):
//   * getCurrentFocusState builds features from a rolling ~5-minute UsageEvents
//     window (UsageService.fetchEventWindow) so live features land in the same
//     distribution the model was fitted on.
//   * TRAIN/SERVE SKEW FIX: session_duration (Feature 0) is held at the training
//     median (_scaler.center[0] ≈ 314.85s) during live feature extraction.
//     In training, Feature 0 had an IQR of 38.7s around 314.85s because the logger
//     wrote fixed 5-min windows. Live accumulators max out at 300s, forcing scaled[0]
//     to always be negative (-0.38 to -3.48), pushing live inferences off-manifold
//     and making Shallow Work and At-Risk unreachable. Holding the median removes
//     this train/serve skew completely.
//   * OOD / low-signal guard ([_isLowSignalOrOod]): windows with <157s foreground
//     time or feature magnitudes outside 4 IQRs honestly return "Observing"
//     (FocusState.insufficient) instead of force-classifying.
//   * Diagnostics: per-package window dump and raw/scaled feature vectors logged
//     on every live inference in debug mode.
//
// Public surface unchanged: initialise(), getCurrentFocusState(), classifyRaw(),
// dispose(), MlModelInfo, FocusSnapshot all behave as before. All inference runs
// locally; no behavioural data leaves the handset.
// -----------------------------------------------------------------------------

import 'dart:async';
import 'dart:convert';
import 'dart:math' as math;

import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart' show rootBundle;
import 'package:shared_preferences/shared_preferences.dart';
import 'package:tflite_flutter/tflite_flutter.dart';

import '../models/alignment_record.dart';
import 'usage_service.dart';
import 'content_models.dart'; // GRAY-01 - ContentVerdict
import 'miri_time_scale.dart'; // MIRI-DEFENSE-D1
import 'dual_purpose_apps.dart'; // MIRI-DEFENSE-B1

// SharedPreferences keys - mirror the literals written by SessionStartScreen.
const String _kPrefWhitelistedApps = 'whitelisted_apps';

/// GRAY-01 - written by AppInventoryService.saveAssignments.
const String _kPrefFlexibleApps = 'flexible_apps';

/// MIRI-DEFENSE-B1 - AppInventoryService._kOverridesKey (explicit choices).
const String _kPrefAppOverrides = 'miri_app_overrides_v1';
const String _kPrefSessionWhitelistedApps = 'session_whitelisted_apps';
const String _kPrefSessionStartTime = 'session_start_time';
const String _kPrefSessionDurationMin = 'session_duration_min';

// -----------------------------------------------------------------------------
// MiriFocusClass - the model's native four-class taxonomy
// -----------------------------------------------------------------------------

/// The four behavioural states the trained MIRI model predicts. [outputIndex]
/// is the neuron position in the [1,4] softmax output, taken from the bundled
/// scaler JSON's `label_map`.
enum MiriFocusClass {
  atRisk(0, 'At-Risk'),
  deepWork(1, 'Deep Work'),
  distracted(2, 'Distracted'),
  shallowWork(3, 'Shallow Work');

  const MiriFocusClass(this.outputIndex, this.label);
  final int outputIndex;
  final String label;

  static MiriFocusClass fromIndex(int index) =>
      MiriFocusClass.values.firstWhere(
        (c) => c.outputIndex == index,
        orElse: () => MiriFocusClass.shallowWork,
      );

  /// Maps the 4-class verdict onto the legacy 3-state [FocusState] used by the
  /// current UI / nudge logic.
  FocusState get asFocusState {
    switch (this) {
      case MiriFocusClass.deepWork:
        return FocusState.attentive;
      case MiriFocusClass.shallowWork:
        return FocusState.drifting;
      case MiriFocusClass.distracted:
      case MiriFocusClass.atRisk:
        return FocusState.offTrack;
    }
  }
}

// -----------------------------------------------------------------------------
// FocusState - legacy three-state verdict (kept for UI compatibility)
// -----------------------------------------------------------------------------

enum FocusState { attentive, drifting, offTrack, insufficient }

extension FocusStateExtension on FocusState {
  String get label {
    switch (this) {
      case FocusState.attentive:
        return 'Attentive';
      case FocusState.drifting:
        return 'Drifting';
      case FocusState.offTrack:
        return 'Off-Track';
      case FocusState.insufficient:
        return 'Observing';
    }
  }

  bool get isPositive => this == FocusState.attentive;
  bool get isWarning => this == FocusState.drifting;
  bool get isNegative => this == FocusState.offTrack;
}

enum DevicePosture { upright, landscape, faceDown, unknown }

// -----------------------------------------------------------------------------
// MlModelInfo - metadata surfaced by the ModelStatusCard
// -----------------------------------------------------------------------------

@immutable
class MlModelInfo {
  const MlModelInfo({
    required this.loaded,
    required this.version,
    required this.inputShape,
    required this.outputShape,
    required this.cvAccuracy,
    required this.classNames,
  });

  final bool loaded;
  final String version;
  final List<int> inputShape; // e.g. [1, 7]
  final List<int> outputShape; // e.g. [1, 4]
  final double? cvAccuracy; // 0.0-1.0, from training cross-validation
  final List<String> classNames;

  static const MlModelInfo unloaded = MlModelInfo(
    loaded: false,
    version: '\u2014',
    inputShape: <int>[],
    outputShape: <int>[],
    cvAccuracy: null,
    classNames: <String>[],
  );
}

// -----------------------------------------------------------------------------
// FocusSnapshot
// -----------------------------------------------------------------------------

class FocusSnapshot {
  const FocusSnapshot({
    required this.state,
    required this.confidence,
    required this.timestamp,
    required this.usageStats,
    this.posture = DevicePosture.unknown,
    this.dominantCategory = UsageCategory.unknown,
    this.distractionMinutes = 0,
    this.productiveMinutes = 0,
    this.modelVersion = '0.0.0',
    this.isStubInference = false,
    this.focusClass,
    this.classProbabilities = const {},
    this.featureVector = const [],
  });

  final FocusState state;
  final double confidence;
  final DateTime timestamp;
  final UsageStats usageStats;
  final DevicePosture posture;
  final UsageCategory dominantCategory;
  final int distractionMinutes;
  final int productiveMinutes;
  final String modelVersion;
  final bool isStubInference;

  /// The model's native four-class prediction; null for the empty snapshot.
  final MiriFocusClass? focusClass;

  /// Full softmax distribution keyed by class.
  final Map<MiriFocusClass, double> classProbabilities;

  /// The seven raw (pre-scaling) features fed to the model, for debugging and
  /// thesis appendices.
  final List<double> featureVector;

  static FocusSnapshot empty() => FocusSnapshot(
    state: FocusState.insufficient,
    confidence: 0,
    timestamp: DateTime.now(),
    usageStats: UsageStats(
      timestamp: DateTime.now(),
      totalScreenMinutes: 0,
      topApps: const [],
      category: UsageCategory.unknown,
    ),
  );
}

// -----------------------------------------------------------------------------
// _RobustScaler - reproduces sklearn.preprocessing.RobustScaler
//   normalised[i] = (raw[i] - center_[i]) / scale_[i]
// -----------------------------------------------------------------------------

@immutable
class _RobustScaler {
  const _RobustScaler({
    required this.featureColumns,
    required this.center,
    required this.scale,
    required this.indexToClass,
  });

  final List<String> featureColumns;
  final List<double> center;
  final List<double> scale;
  final Map<int, MiriFocusClass> indexToClass;

  int get featureCount => featureColumns.length;

  factory _RobustScaler.fromJson(Map<String, dynamic> json) {
    final cols = (json['feature_columns'] as List).cast<String>();
    final center = (json['center_'] as List)
        .map((e) => (e as num).toDouble())
        .toList(growable: false);
    final scale = (json['scale_'] as List)
        .map((e) => (e as num).toDouble())
        .toList(growable: false);

    final labelMap = (json['label_map'] as Map).cast<String, dynamic>();
    final indexToClass = <int, MiriFocusClass>{};
    labelMap.forEach((name, index) {
      final cls = MiriFocusClass.values.firstWhere(
        (c) => c.label == name,
        orElse: () => MiriFocusClass.shallowWork,
      );
      indexToClass[(index as num).toInt()] = cls;
    });

    return _RobustScaler(
      featureColumns: cols,
      center: center,
      scale: scale,
      indexToClass: indexToClass,
    );
  }

  List<double> transform(List<double> raw) {
    assert(
      raw.length == featureCount,
      'Expected $featureCount features, got ${raw.length}.',
    );
    return List<double>.generate(featureCount, (i) {
      final s = scale[i] == 0 ? 1.0 : scale[i];
      return (raw[i] - center[i]) / s;
    }, growable: false);
  }
}

// -----------------------------------------------------------------------------
// MLService
// -----------------------------------------------------------------------------

class MLService {
  MLService({required UsageService usageService})
    : _usageService = usageService;

  final UsageService _usageService;

  // Asset keys - MUST match the entries under `flutter.assets` in pubspec.yaml.
  static const String _modelAsset = 'assets/miri_model.tflite';
  static const String _scalerAsset = 'assets/scaler_params.json';

  static const int _inputFeatureCount = 7;
  static const int _outputClassCount = 4;
  static const String _modelVersion = 'ethoscore-v2 (1.0.0-tflite)';

  // Rolling observation window. Matched to the training session length
  // (session_duration median ≈ 315 s ≈ 5 min) so live features land in the
  // same distribution the model was fitted on.
  static const Duration _kObservationWindowProduction = Duration(minutes: 5);

  /// MIRI-DEFENSE-D1 - 5 min in production, 5 min / factor in Accelerated
  /// Demo Mode. The duration features are multiplied back by the factor in
  /// [_buildRawFeatures], so the model always sees a 300 s-equivalent window.
  static Duration get _kObservationWindow =>
      MiriTimeScale.scale(_kObservationWindowProduction);

  /// Seconds of real foreground time expressed on the 300 s training scale.
  static int _scaledSeconds(int realSeconds) =>
      (realSeconds * MiriTimeScale.factor).round();

  // Below this much recent foreground time we decline to classify and report
  // "observing" - mirrors the training pipeline dropping < 30 s phantom rows.
  static const int _kMinForegroundSeconds = 30;

  // OOD guard tuning. A scaled magnitude feature beyond this many IQRs from the
  // median is treated as outside the model's training support.
  static const double _kOodBoundIqr = 4.0;

  // OOD guard tuning. A window with less than this fraction of the training
  // median session length (center[0]) hasn't accumulated enough sustained
  // behaviour to resemble a training session.
  static const double _kMinSessionFraction = 0.5;

  Interpreter? _interpreter;
  _RobustScaler? _scaler;
  bool _isModelLoaded = false;

  // Metadata for the status card.
  List<int> _inputShape = const <int>[];
  List<int> _outputShape = const <int>[];
  double? _cvAccuracy;
  List<String> _classNames = const <String>[];

  int _lastInferenceMicros = 0;

  // -- GRAY-01: live content verdict ----------------------------------------
  //
  // Pushed in from contentVerdictProvider (see liveFocusSnapshotProvider).
  // MLService is not Riverpod-aware and reads SharedPreferences directly, so
  // a setter is the seam rather than reaching across into a provider.
  ContentVerdict? _contentVerdict;
  DateTime? _contentVerdictAt;
  String _flexibleNote = '';

  /// GRAY-03 - a verdict must outlive the WINDOW it describes, not the UI's
  /// hold on it. The observation window is 5 minutes, and YouTube seconds sit
  /// in it for that whole time, so a verdict that expires sooner leaves real
  /// study seconds with nothing to attribute them by.
  ///
  /// 60 s was wrong for the same reason contentVerdictProvider's 45 s hold is
  /// wrong as a source of truth here: both are tuned to how long a READING
  /// stays believable on screen, not to how long the SECONDS stay in the
  /// window. Matched to MiriContentSignal.freshnessMs / the extractor's
  /// TITLE_TTL_MS, which is the same 5 minutes.
  // MIRI-DEFENSE-B4: scaled with the window it describes (60 s at 5x).
  static Duration get _kContentVerdictTtl =>
      MiriTimeScale.scale(const Duration(minutes: 5));

  /// Accepts the latest content verdict.
  ///
  /// GRAY-03 - a null push is IGNORED rather than clearing the held verdict.
  ///
  /// contentVerdictProvider publishes null as soon as its own 45 s hold lapses,
  /// and that happens the moment the student leaves the app being evaluated:
  /// MiriContentSignal._movedOn goes true as soon as the extractor processes a
  /// signal for any other package - including MIRI itself when they open it to
  /// look at the reading. So the null says 'nothing is on screen to judge right
  /// now', which is NOT the same as 'the seconds already in the window were not
  /// study'. Treating it as the latter is what made a Flexible YouTube read
  /// Distracted about 45 s after a genuine lecture.
  ///
  /// Ageing out via [_kContentVerdictTtl] is the only way a verdict is dropped.
  /// Safe because contentSaysOnTask() still requires an exact packageName match,
  /// so a held verdict can only ever attribute seconds belonging to the very app
  /// it was captured on.
  void setContentVerdict(ContentVerdict? verdict) {
    if (verdict == null) return;
    _contentVerdict = verdict;
    _contentVerdictAt = DateTime.now();
  }

  /// MIRI-DEFENSE-B4 - the student LEFT the content the held verdict judged.
  ///
  /// GRAY-03 deliberately keeps a verdict when the student switches to a
  /// different app. But within the SAME app the old verdict must not survive
  /// a change of content: on-device test, Nov 28 - a calculus lecture's
  /// "academic" verdict kept every YouTube second counted as study for 5 min
  /// after the student moved to the feed and Shorts. Dropped when the same
  /// package now shows its browsing FEED, or a different title/host.
  /// Fails closed: with no verdict those seconds count as distraction.
  void noteContentChange({
    required String packageName,
    required String surface,
    required int titleHash,
  }) {
    final v = _contentVerdict;
    if (v == null || packageName.isEmpty || v.packageName != packageName) {
      return;
    }
    final leftWatch = surface.toUpperCase() == 'FEED';
    final newContent = titleHash != 0 && titleHash != v.titleHash;
    if (!leftWatch && !newContent) return;
    _contentVerdict = null;
    _contentVerdictAt = null;
    debugPrint(
      '[MLService] content verdict for $packageName dropped '
      '(${leftWatch ? "back on the feed" : "new title/host"})',
    );
  }

  /// Why the last flexible-app bucketing decision went the way it did, in
  /// plain words, for the AI Decision Trail. Empty when no flexible app was
  /// in the last window.
  String get lastFlexibleResolution => _flexibleNote;

  // -- Public metadata --------------------------------------------------------

  bool get isLoaded => _isModelLoaded;

  /// Microseconds taken by the most recent [classifyRaw] call.
  int get lastInferenceMicros => _lastInferenceMicros;

  MlModelInfo get info => MlModelInfo(
    loaded: _isModelLoaded,
    version: _modelVersion,
    inputShape: _inputShape,
    outputShape: _outputShape,
    cvAccuracy: _cvAccuracy,
    classNames: _classNames,
  );

  /// Read-only view of the loaded RobustScaler statistics.
  List<double> get scalerCenter => _scaler?.center ?? const <double>[];
  List<double> get scalerScale => _scaler?.scale ?? const <double>[];

  List<double> get sampleFeatureVector => _scaler != null
      ? List<double>.of(_scaler!.center)
      : const [314.8, 177.3, 139.6, 4.0, 1.59, 0.04, 0.72];

  // -- Initialisation ---------------------------------------------------------

  /// Loads the interpreter and scaler. Idempotent; degrades gracefully (sets
  /// loaded=false and lets inference return an empty snapshot) on any failure.
  Future<void> initialise() async {
    if (_isModelLoaded) return;
    try {
      // 1. RobustScaler statistics from the bundled JSON.
      final scalerRaw = await rootBundle.loadString(_scalerAsset);
      final scalerJson = jsonDecode(scalerRaw) as Map<String, dynamic>;
      _scaler = _RobustScaler.fromJson(scalerJson);

      _classNames =
          (scalerJson['class_names'] as List?)?.cast<String>() ?? const [];
      final cv = scalerJson['cv_performance'];
      _cvAccuracy = cv is Map
          ? (cv['mean_accuracy'] as num?)?.toDouble()
          : null;

      if (_scaler!.featureCount != _inputFeatureCount) {
        throw StateError(
          'Scaler feature count (${_scaler!.featureCount}) != model input '
          '($_inputFeatureCount).',
        );
      }

      // 2. TFLite interpreter.
      _interpreter = await Interpreter.fromAsset(_modelAsset);
      _interpreter!.allocateTensors();

      _inputShape = _interpreter!.getInputTensor(0).shape;
      _outputShape = _interpreter!.getOutputTensor(0).shape;

      if (_inputShape.last != _inputFeatureCount ||
          _outputShape.last != _outputClassCount) {
        throw StateError(
          'Unexpected model signature: input $_inputShape, output $_outputShape.',
        );
      }

      _isModelLoaded = true;
      if (kDebugMode) _runSelfTest();
      debugPrint(
        '[MLService] TFLite model loaded ($_modelVersion) \u2014 '
        'input $_inputShape, output $_outputShape, '
        'CV acc ${_cvAccuracy != null ? (_cvAccuracy! * 100).toStringAsFixed(1) : "?"}%.',
      );
    } catch (e, st) {
      _isModelLoaded = false;
      _interpreter?.close();
      _interpreter = null;
      debugPrint('[MLService] Initialisation FAILED: $e\n$st');
    }
  }

  // -- Load-time reachability probe -------------------------------------------

  /// Load-time reachability probe.
  ///
  /// Two questions, both answered in-band (session_duration at the training
  /// median rather than the old 1800 s, which sat 38 IQRs outside the data):
  ///   1. Can all four classes be reached from realistic feature vectors?
  ///   2. Is session_duration discriminative at all?
  void _runSelfTest() {
    final n = _scaler!.featureCount;
    final med = _scaler!.center;

    List<double> probe({
      required double whitelisted,
      required double nonWhitelisted,
      required double appCount,
      required double switchRate,
    }) {
      final f = List<double>.filled(n, 0.0);
      f[0] = med[0]; // held, exactly as the live path now does
      f[1] = whitelisted;
      f[2] = nonWhitelisted;
      f[3] = appCount;
      f[4] = switchRate;
      f[5] = med[5];
      f[6] = med[6];
      return f;
    }

    final probes = <String, List<double>>{
      'sustained study   ': probe(
        whitelisted: 300,
        nonWhitelisted: 15,
        appCount: 2,
        switchRate: 0.3,
      ),
      'fragmented study  ': probe(
        whitelisted: 250,
        nonWhitelisted: 65,
        appCount: 6,
        switchRate: 3.0,
      ),
      'mixed study/social': probe(
        whitelisted: 160,
        nonWhitelisted: 155,
        appCount: 5,
        switchRate: 2.5,
      ),
      'social dominant   ': probe(
        whitelisted: 30,
        nonWhitelisted: 285,
        appCount: 7,
        switchRate: 4.0,
      ),
    };

    final reached = <MiriFocusClass>{};
    probes.forEach((name, f) {
      final snap = classifyRaw(f);
      if (snap.focusClass != null) reached.add(snap.focusClass!);
      debugPrint(
        '[MLService] probe $name \u2192 ${snap.focusClass?.label} '
        'p=${snap.confidence.toStringAsFixed(2)}',
      );
    });

    final missing = MiriFocusClass.values
        .where((c) => !reached.contains(c))
        .toList();
    debugPrint(
      missing.isEmpty
          ? '[MLService] self-test: all four classes reachable in-band \u2713'
          : '[MLService] self-test: NOT reachable in-band \u2192 '
                '${missing.map((c) => c.label).join(", ")}',
    );

    // Is feature 0 discriminative? Sweep it across the training range with
    // everything else at the median.
    final sweep = <String>[];
    for (final sd in <double>[240, 280, 315, 350, 390]) {
      final f = List<double>.of(med)..[0] = sd;
      sweep.add(
        '${sd.toStringAsFixed(0)}s=${classifyRaw(f).focusClass?.label}',
      );
    }
    debugPrint('[MLService] feature0 sweep: ${sweep.join("  ")}');
  }

  // -- Core inference (no guards) ---------------------------------------------

  /// Scales [rawFeatures], runs the interpreter, and decodes the softmax output.
  /// Returns [FocusSnapshot.empty] if the model is not loaded. Measures latency
  /// into [lastInferenceMicros].
  FocusSnapshot classifyRaw(
    List<double> rawFeatures, {
    UsageStats? usage,
    DevicePosture posture = DevicePosture.unknown,
  }) {
    if (!_isModelLoaded || _interpreter == null || _scaler == null) {
      return FocusSnapshot.empty();
    }

    final sw = Stopwatch()..start();

    final scaled = _scaler!.transform(rawFeatures);
    final input = [Float32List.fromList(scaled)]; // shape [1, 7]
    final output = List.generate(
      1,
      (_) => List<double>.filled(_outputClassCount, 0.0),
    ); // shape [1, 4]

    _interpreter!.run(input, output);
    sw.stop();
    _lastInferenceMicros = sw.elapsedMicroseconds;

    final probs = output[0];

    var bestIndex = 0;
    var bestProb = probs[0];
    for (var i = 1; i < probs.length; i++) {
      if (probs[i] > bestProb) {
        bestProb = probs[i];
        bestIndex = i;
      }
    }
    final cls =
        _scaler!.indexToClass[bestIndex] ?? MiriFocusClass.fromIndex(bestIndex);

    final distribution = <MiriFocusClass, double>{};
    for (var i = 0; i < probs.length; i++) {
      final c = _scaler!.indexToClass[i] ?? MiriFocusClass.fromIndex(i);
      distribution[c] = probs[i];
    }

    if (kDebugMode) {
      final pSum = probs.fold<double>(0, (a, b) => a + b);
      debugPrint(
        '[MLService] infer \u2192 ${cls.label} argmax=$bestIndex '
        'p=${bestProb.toStringAsFixed(3)} \u03A3p=${pSum.toStringAsFixed(3)}'
        '${bestProb > 0.999 ? "  \u26A0 SATURATED" : ""}',
      );
      debugPrint(
        '[MLService]   probs='
        '${distribution.map((k, v) => MapEntry(k.label, v.toStringAsFixed(3)))}',
      );
      debugPrint(
        '[MLService]   raw='
        '${rawFeatures.map((v) => v.toStringAsFixed(2)).toList()}',
      );
      debugPrint(
        '[MLService]   scaled='
        '${scaled.map((v) => v.toStringAsFixed(2)).toList()}',
      );
    }

    final stats =
        usage ??
        UsageStats(
          timestamp: DateTime.now(),
          totalScreenMinutes: 0,
          topApps: const [],
          category: UsageCategory.unknown,
        );

    return FocusSnapshot(
      state: cls.asFocusState,
      confidence: bestProb.clamp(0.0, 1.0),
      timestamp: DateTime.now(),
      usageStats: stats,
      posture: posture,
      dominantCategory: stats.category,
      modelVersion: _modelVersion,
      isStubInference: false,
      focusClass: cls,
      classProbabilities: distribution,
      featureVector: rawFeatures,
    );
  }

  // -- Live path (builds real, window-scoped features from device usage) -------

  Future<FocusSnapshot> getCurrentFocusState({
    DevicePosture posture = DevicePosture.unknown,
  }) async {
    if (!_isModelLoaded) await initialise();
    if (!_isModelLoaded) return FocusSnapshot.empty();

    final session = await _SessionContext.load();
    final window = await _usageService.fetchEventWindow(_kObservationWindow);

    if (kDebugMode) {
      final dump = window.foregroundSecondsByPackage.entries
          .map(
            (e) =>
                '${e.key}=${e.value}s(${_usageService.categoryFor(e.key).name})',
          )
          .join(', ');
      debugPrint(
        '[MLService] window(${window.windowSeconds}s) '
        'total=${window.totalForegroundSeconds}s switches=${window.switchCount}\n'
        '[MLService]   apps=[$dump]\n'
        '[MLService]   sessionActive=${session.isActive} '
        'whitelist=${session.whitelist}',
      );
    }

    if (_scaledSeconds(window.totalForegroundSeconds) <
        _kMinForegroundSeconds) {
      _logObserving('too little app time', window);
      return FocusSnapshot.empty();
    }

    final usage = _usageService.windowToUsageStats(window);
    final features = _buildRawFeatures(window, session);

    final scaled = _scaler!.transform(features);
    if (_isLowSignalOrOod(window, scaled)) {
      _logObserving('outside the training range', window);
      if (kDebugMode) {
        debugPrint(
          '[MLService] live \u2192 Observing (guard) '
          'total=${window.totalForegroundSeconds}s '
          'scaled=${scaled.map((v) => v.toStringAsFixed(2)).toList()}',
        );
      }
      return FocusSnapshot.empty();
    }

    final snap = classifyRaw(features, usage: usage, posture: posture);

    int distractionSeconds = 0, productiveSeconds = 0;
    window.foregroundSecondsByPackage.forEach((pkg, secs) {
      final cat = _usageService.categoryFor(pkg);
      if (cat == UsageCategory.social || cat == UsageCategory.entertainment) {
        distractionSeconds += secs;
      } else if (cat == UsageCategory.productive) {
        productiveSeconds += secs;
      }
    });

    debugPrint(
      '[MLService] live \u2192 ${snap.focusClass?.label} '
      'p=${snap.confidence.toStringAsFixed(2)} '
      '(${_lastInferenceMicros / 1000} ms) | raw=$features '
      'session=${session.isActive}'
      '${_flexibleNote.isEmpty ? "" : " | ctx: $_flexibleNote"}',
    );

    return FocusSnapshot(
      state: snap.state,
      confidence: snap.confidence,
      timestamp: snap.timestamp,
      usageStats: usage,
      posture: posture,
      dominantCategory: usage.category,
      distractionMinutes: (distractionSeconds / 60).round(),
      productiveMinutes: (productiveSeconds / 60).round(),
      modelVersion: _modelVersion,
      isStubInference: false,
      focusClass: snap.focusClass,
      classProbabilities: snap.classProbabilities,
      featureVector: snap.featureVector,
    );
  }

  // MIRI-DEFENSE-T5 - release-visible reason for a "no reading" pass, at
  // most once per 8 s. Before, the grey face had no log line at all, so a
  // demo run could not tell "MIRI is in front" from "the study app was not
  // counted".
  DateTime _lastObservingLog = DateTime.fromMillisecondsSinceEpoch(0);
  void _logObserving(String why, WindowUsage window) {
    final now = DateTime.now();
    if (now.difference(_lastObservingLog) < const Duration(seconds: 8)) return;
    _lastObservingLog = now;
    final apps = window.foregroundSecondsByPackage.entries
        .map((e) => '${e.key}=${e.value}s')
        .join(', ');
    debugPrint(
      '[MLService] no reading ($why): '
      '${window.totalForegroundSeconds}s of app time in the last '
      '${window.windowSeconds}s [${apps.isEmpty ? "none" : apps}]',
    );
  }

  // -- OOD / low-signal guard --------------------------------------------------

  bool _isLowSignalOrOod(WindowUsage window, List<double> scaled) {
    final center0 = (_scaler?.center.isNotEmpty ?? false)
        ? _scaler!.center[0]
        : 315.0;

    if (_scaledSeconds(window.totalForegroundSeconds) <
        center0 * _kMinSessionFraction) {
      return true;
    }

    for (var i = 0; i <= 4 && i < scaled.length; i++) {
      if (scaled[i].abs() > _kOodBoundIqr) return true;
    }
    return false;
  }

  // -- Feature engineering (canonical feature_columns order) -------------------

  List<double> _buildRawFeatures(WindowUsage window, _SessionContext session) {
    final now = DateTime.now();
    _flexibleNote = '';

    // GRAY-01 - the bucket for a flexible app comes from what is on screen.
    //
    // Fails CLOSED: every path that cannot positively establish on-task
    // content returns false, so a flexible app defaults to
    // non_whitelisted_app_duration. That is the same answer the student gets
    // today from marking the app Hobby, so this can only ever improve on the
    // status quo - it can never invent study time out of silence.
    bool contentSaysOnTask(String pkg) {
      final v = _contentVerdict;
      final at = _contentVerdictAt;
      if (v == null || at == null) {
        _flexibleNote = 'no content verdict held - counted as distraction';
        return false;
      }
      if (now.difference(at) > _kContentVerdictTtl) {
        _flexibleNote =
            'content verdict older than '
            '${_kContentVerdictTtl.inMinutes} min - counted as distraction';
        return false;
      }
      if (v.packageName != pkg) {
        _flexibleNote =
            'held verdict describes ${v.packageName.isEmpty ? "an unknown app" : v.packageName}, '
            'not $pkg - counted as distraction';
        return false;
      }
      if (!v.isActionable) {
        _flexibleNote =
            'content verdict below the confidence floor '
            '(${(v.confidence * 100).round()}% < '
            '${(ContentVerdict.kMinConfidence * 100).round()}%) '
            '- counted as distraction';
        return false;
      }
      final onTask =
          v.related &&
          (v.category == 'academic' || v.category == 'reference');
      _flexibleNote =
          'on-screen content judged "${v.category}" '
          '(${(v.confidence * 100).round()}%, ${v.source.name}) '
          '- counted as ${onTask ? "study" : "distraction"}';
      return onTask;
    }

    // MIRI-DEFENSE-B5 - a usable verdict is one that is fresh, about THIS
    // package and above the confidence floor. Same tests contentSaysOnTask
    // applies, without writing the note.
    bool hasUsableVerdict(String pkg) {
      final v = _contentVerdict;
      final at = _contentVerdictAt;
      return v != null &&
          at != null &&
          now.difference(at) <= _kContentVerdictTtl &&
          v.packageName == pkg &&
          v.isActionable;
    }

    bool isStudyApp(String pkg) {
      final study = miriIsStudyApp(
        pkg: pkg,
        sessionActive: session.isActive,
        sessionPicks: session.sessionPicks,
        flexible: session.flexible,
        autoFlexible: session.autoFlexible,
        whitelist: session.whitelist,
        hasUsableVerdict: hasUsableVerdict,
        contentSaysOnTask: contentSaysOnTask,
        categoryIsProductive: (p) =>
            _usageService.categoryFor(p) == UsageCategory.productive,
      );
      if (session.autoFlexible.contains(pkg) && !hasUsableVerdict(pkg)) {
        _flexibleNote =
            'no content reading for $pkg - used its app category '
            '(${study ? "study" : "distraction"})';
      }
      return study;
    }

    int whitelistedSeconds = 0;
    window.foregroundSecondsByPackage.forEach((pkg, secs) {
      if (isStudyApp(pkg)) whitelistedSeconds += secs;
    });
    // MIRI-DEFENSE-D1 - express both duration features on the 300 s training
    // scale. factor == 1.0 in production, so this is a no-op there.
    whitelistedSeconds = _scaledSeconds(whitelistedSeconds);
    final int totalSeconds = _scaledSeconds(window.totalForegroundSeconds);
    final int nonWhitelistedSeconds = (totalSeconds - whitelistedSeconds).clamp(
      0,
      totalSeconds,
    );

    // [0] session_duration - HELD AT THE TRAINING MEDIAN, deliberately.
    //
    // In training this column had an IQR of 38.7 s around a median of 314.85 s
    // because the data logger wrote fixed ~5-minute windows: it encodes "the
    // logger completed its window", not a behavioural signal. Live, the same
    // slot was receiving ACCUMULATED FOREGROUND TIME over a 300 s window - a
    // different quantity, with a hard ceiling BELOW the training median. So
    // scaled[0] was always negative (-0.38 at 100% occupancy, -2.97 at 200 s),
    // every live inference sat 2-4 IQRs off the manifold on this axis, and the
    // softmax extrapolated to the nearest extreme archetype. Deep Work and
    // Distracted stayed reachable; Shallow Work and At-Risk did not.
    //
    // Holding the median REMOVES a train/serve skew rather than adding one.
    // The measured value is still logged, and the low-signal gate in
    // _isLowSignalOrOod still rejects thin windows, so nothing is
    // force-classified.
    final double measuredForegroundSeconds = totalSeconds.toDouble();
    final double sessionDuration = (_scaler?.center.isNotEmpty ?? false)
        ? _scaler!.center[0]
        : 314.847;

    if (kDebugMode) {
      debugPrint(
        '[MLService]   session_duration held at '
        '${sessionDuration.toStringAsFixed(0)}s '
        '(measured ${measuredForegroundSeconds.toStringAsFixed(0)}s foreground)',
      );
    }

    // [3] distinct foreground apps in the window.
    final int appCount = window.distinctApps.length;

    // [4] real switches per minute over the window length.
    final double windowMinutes = (window.windowSeconds / 60.0).clamp(1.0, 60.0);
    final double appSwitchRate = (window.switchCount / windowMinutes).clamp(
      0.0,
      10.0,
    );

    // [5]/[6] cyclic time-of-day encoding.
    final secondsSinceMidnight =
        (now.hour * 3600 + now.minute * 60 + now.second).toDouble();
    final fraction = secondsSinceMidnight / 86400.0;
    final double todSin = math.sin(2 * math.pi * fraction);
    final double todCos = math.cos(2 * math.pi * fraction);

    return <double>[
      sessionDuration,
      whitelistedSeconds.toDouble(),
      nonWhitelistedSeconds.toDouble(),
      appCount.toDouble(),
      appSwitchRate,
      todSin,
      todCos,
    ];
  }

  void dispose() {
    _interpreter?.close();
    _interpreter = null;
    _scaler = null;
    _isModelLoaded = false;
  }
}

// -----------------------------------------------------------------------------
// _SessionContext - active focus session read from SharedPreferences
// -----------------------------------------------------------------------------

@immutable
class _SessionContext {
  const _SessionContext({
    required this.whitelist,
    required this.startTime,
    required this.plannedDurationMinutes,
    // GRAY-01 - both defaulted so the catch-block fallback is unchanged.
    this.flexible = const <String>{},
    this.sessionPicks = const <String>{},
    this.autoFlexible = const <String>{},
  });

  final Set<String> whitelist;
  final DateTime? startTime;
  final int plannedDurationMinutes;

  /// GRAY-01 - packages the student marked Flexible. Their bucket is resolved
  /// per window from the content verdict rather than read from a list.
  final Set<String> flexible;

  /// GRAY-01 - the apps picked for THIS session at session start, kept apart
  /// from [whitelist] (which unions them with the standing list) so an
  /// explicit pick can outrank content resolution. Empty outside a session.
  final Set<String> sessionPicks;

  /// MIRI-DEFENSE-B5 - Chrome / YouTube treated as "It depends" only because
  /// the student never assigned them. Unlike [flexible] (the student's own
  /// choice, fails closed), these use the content verdict when one exists and
  /// otherwise fall back to the pre-patch whitelist / category rule, so a
  /// phone with content reading off is never scored worse than before.
  final Set<String> autoFlexible;

  bool get isActive => startTime != null;
  int elapsedSeconds(DateTime now) =>
      startTime == null ? 0 : now.difference(startTime!).inSeconds;

  static Future<_SessionContext> load() async {
    try {
      final prefs = await SharedPreferences.getInstance();
      final standing =
          prefs.getStringList(_kPrefWhitelistedApps)?.toSet() ?? <String>{};
      final sessionPicks =
          prefs.getStringList(_kPrefSessionWhitelistedApps)?.toSet() ??
          <String>{};
      final startMs = prefs.getInt(_kPrefSessionStartTime);
      final durationMin = prefs.getInt(_kPrefSessionDurationMin) ?? 0;

      DateTime? start;
      if (startMs != null) {
        final candidate = DateTime.fromMillisecondsSinceEpoch(startMs);
        final expiry = candidate.add(
          Duration(minutes: durationMin == 0 ? 60 : durationMin + 5),
        );
        if (DateTime.now().isBefore(expiry)) start = candidate;
      }

      final whitelist = start != null ? standing.union(sessionPicks) : standing;

      // GRAY-01 - `whitelist` is left exactly as it was. Precedence is
      // decided in isStudyApp(), not by subtracting sets here: removing
      // flexible packages from the union would also delete an explicit
      // per-session pick, which is the student's manual override.
      final savedFlexible =
          prefs.getStringList(_kPrefFlexibleApps)?.toSet() ?? <String>{};

      // MIRI-DEFENSE-B1 - Chrome / YouTube default to "It depends" until the
      // student assigns them explicitly in the app inventory.
      var explicitlyAssigned = const <String>{};
      try {
        final raw = prefs.getString(_kPrefAppOverrides);
        if (raw != null && raw.isNotEmpty) {
          final m = jsonDecode(raw);
          if (m is Map) explicitlyAssigned = m.keys.cast<String>().toSet();
        }
      } catch (_) {}
      // MIRI-DEFENSE-B5 - auto defaults kept apart from the student's picks.
      final flexible = savedFlexible;
      final autoFlexible = kDualPurposePackages
          .where(
            (p) => !explicitlyAssigned.contains(p) && !savedFlexible.contains(p),
          )
          .toSet();

      return _SessionContext(
        whitelist: whitelist,
        startTime: start,
        plannedDurationMinutes: durationMin,
        flexible: flexible,
        sessionPicks: start != null ? sessionPicks : const <String>{},
        autoFlexible: autoFlexible,
      );
    } catch (_) {
      return const _SessionContext(
        whitelist: <String>{},
        startTime: null,
        plannedDurationMinutes: 0,
      );
    }
  }
}


// -----------------------------------------------------------------------------
// MIRI-DEFENSE-B5 - which bucket an app's foreground seconds go in.
// Pure so it can be unit-tested (test/flexible_fallback_test.dart).
//
// Precedence, highest first:
//   1. An explicit per-session pick (the student chose it for THIS session).
//   2. Student-chosen "It depends": the content verdict decides, fails closed.
//   3. Auto "It depends" (Chrome / YouTube never assigned): the content verdict
//      decides WHEN ONE EXISTS for this app; otherwise fall through to 4-5.
//   4. During a session: the session list.
//   5. Outside a session: the standing whitelist, then the app category.
// -----------------------------------------------------------------------------
@visibleForTesting
bool miriIsStudyApp({
  required String pkg,
  required bool sessionActive,
  required Set<String> sessionPicks,
  required Set<String> flexible,
  required Set<String> autoFlexible,
  required Set<String> whitelist,
  required bool Function(String pkg) hasUsableVerdict,
  required bool Function(String pkg) contentSaysOnTask,
  required bool Function(String pkg) categoryIsProductive,
}) {
  if (sessionActive && sessionPicks.contains(pkg)) return true;
  if (flexible.contains(pkg)) return contentSaysOnTask(pkg);
  if (autoFlexible.contains(pkg) && hasUsableVerdict(pkg)) {
    return contentSaysOnTask(pkg);
  }
  if (sessionActive) return whitelist.contains(pkg);
  if (whitelist.contains(pkg)) return true;
  return categoryIsProductive(pkg);
}
