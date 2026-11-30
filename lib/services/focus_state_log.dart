// lib/services/focus_state_log.dart
//
// MIRI-DEFENSE-C1 - an on-device log of what the AI decided, so the four
// analytics layers are computed from the MODEL'S OWN OUTPUT instead of only
// from the rule-based alignment check-ins.
//
// WHAT IS STORED (and only this)
//   * time of the change
//   * the class MIRI showed (one of the 4) and the class the ANN predicted
//   * softmax confidence of the ANN
//   * who decided (model / ladder / idle rule / content rule)
//   * the seven numeric features of that window (aggregate seconds, counts,
//     rates, time-of-day) and the dominant app CATEGORY name
//   * whether a study block was active
//   * MIRI-UX-11: the package of the app in front at that moment, so
//     Reflect can say "most drifts started in Facebook" instead of "in
//     entertainment apps". Package id only, on this phone only.
// NOT stored: titles, URLs, anything typed or read on screen.
//
// WHERE: SharedPreferences on this phone only. Never written to Firestore,
// never sent over BLE (the Buddy only ever receives a 1-byte state), never
// leaves the handset. Ring buffer capped at [kMaxEvents]; "Clear AI history"
// in Settings (or uninstalling) deletes it.
//
// WHEN: one event per change of the shown state (plus a heartbeat every
// [kHeartbeat] while a state holds), from the always-mounted root listener in
// main.dart, so it keeps recording while MIRI is in the background.

import 'dart:async';
import 'dart:convert';

import 'package:flutter/foundation.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'ml_service.dart' show MiriFocusClass;

const String kPrefFocusStateLog = 'miri_focus_state_log_v1';

@immutable
class FocusStateEvent {
  const FocusStateEvent({
    required this.at,
    required this.shown,
    required this.model,
    required this.confidence,
    required this.source,
    required this.inBlock,
    this.features = const <double>[],
    this.category = '',
    this.app = '',
  });

  final DateTime at;

  /// The class MIRI showed (null = Neutral / no reading / outside a block).
  final MiriFocusClass? shown;

  /// The ANN's own argmax for that window (null when none).
  final MiriFocusClass? model;
  final double confidence;

  /// 'model' or the HeuristicOverride name that decided.
  final String source;
  final bool inBlock;
  final List<double> features;
  final String category;

  /// MIRI-UX-11 - package in front when this decision was made ('' = unknown).
  final String app;

  double feature(int i) => i < features.length ? features[i] : double.nan;

  Map<String, dynamic> toJson() => {
    't': at.millisecondsSinceEpoch,
    's': shown?.name,
    'm': model?.name,
    'p': double.parse(confidence.toStringAsFixed(3)),
    'src': source,
    'b': inBlock,
    if (features.isNotEmpty)
      'f': features.map((v) => double.parse(v.toStringAsFixed(2))).toList(),
    if (category.isNotEmpty) 'cat': category,
    if (app.isNotEmpty) 'app': app,
  };

  static MiriFocusClass? _cls(Object? n) {
    if (n is! String) return null;
    for (final c in MiriFocusClass.values) {
      if (c.name == n) return c;
    }
    return null;
  }

  static FocusStateEvent? fromJson(Object? raw) {
    if (raw is! Map) return null;
    final t = raw['t'];
    if (t is! int) return null;
    return FocusStateEvent(
      at: DateTime.fromMillisecondsSinceEpoch(t),
      shown: _cls(raw['s']),
      model: _cls(raw['m']),
      confidence: (raw['p'] as num?)?.toDouble() ?? 0,
      source: raw['src'] as String? ?? 'model',
      inBlock: raw['b'] as bool? ?? false,
      features:
          (raw['f'] as List?)?.map((e) => (e as num).toDouble()).toList() ??
          const <double>[],
      category: raw['cat'] as String? ?? '',
      app: raw['app'] as String? ?? '',
    );
  }
}

class FocusStateLog {
  FocusStateLog._();
  static final FocusStateLog instance = FocusStateLog._();

  static const int kMaxEvents = 4000;
  static const Duration kHeartbeat = Duration(minutes: 2);
  static const Duration _saveDebounce = Duration(seconds: 5);

  final List<FocusStateEvent> _events = <FocusStateEvent>[];
  final StreamController<int> _changes = StreamController<int>.broadcast();
  bool _loaded = false;
  Timer? _saveTimer;

  /// Emits the new event count after every append (drives the UI).
  Stream<int> get changes => _changes.stream;

  List<FocusStateEvent> get events => List.unmodifiable(_events);

  Future<void> load() async {
    if (_loaded) return;
    _loaded = true;
    try {
      final prefs = await SharedPreferences.getInstance();
      final raw = prefs.getString(kPrefFocusStateLog);
      if (raw == null || raw.isEmpty) return;
      final list = jsonDecode(raw);
      if (list is! List) return;
      for (final e in list) {
        final ev = FocusStateEvent.fromJson(e);
        if (ev != null) _events.add(ev);
      }
      _events.sort((a, b) => a.at.compareTo(b.at));
      debugPrint('[FocusStateLog] loaded ${_events.length} events');
      _changes.add(_events.length);
    } catch (e) {
      debugPrint('[FocusStateLog] load failed: $e');
    }
  }

  /// Appends [e] when the shown state changed, or when the same state has
  /// been held for [kHeartbeat] (so long runs still carry fresh features).
  void record(FocusStateEvent e) {
    final last = _events.isEmpty ? null : _events.last;
    if (last != null &&
        last.shown == e.shown &&
        last.inBlock == e.inBlock &&
        e.at.difference(last.at) < kHeartbeat) {
      return;
    }
    _events.add(e);
    if (_events.length > kMaxEvents) {
      _events.removeRange(0, _events.length - kMaxEvents);
    }
    _changes.add(_events.length);
    _saveTimer?.cancel();
    _saveTimer = Timer(_saveDebounce, _save);
  }

  Future<void> _save() async {
    try {
      final prefs = await SharedPreferences.getInstance();
      await prefs.setString(
        kPrefFocusStateLog,
        jsonEncode(_events.map((e) => e.toJson()).toList()),
      );
    } catch (e) {
      debugPrint('[FocusStateLog] save failed: $e');
    }
  }

  Future<void> clear() async {
    _events.clear();
    _changes.add(0);
    try {
      final prefs = await SharedPreferences.getInstance();
      await prefs.remove(kPrefFocusStateLog);
    } catch (_) {}
  }

  /// Tests only.
  @visibleForTesting
  void debugReplace(List<FocusStateEvent> events) {
    _events
      ..clear()
      ..addAll(events);
  }
}
