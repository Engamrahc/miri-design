// lib/services/focus_analytics.dart
//
// MIRI-DEFENSE-C2 - the four analytics layers, computed from the ON-DEVICE
// AI's own decisions (FocusStateLog), not from hand-entered data.
//
//   DESCRIPTIVE   what happened    time in each of the 4 states, drift
//                                  episodes, longest Deep Work run
//   DIAGNOSTIC    why              the model's own input features compared
//                                  between drift and Deep Work windows; which
//                                  app CATEGORY was in front at drift onset;
//                                  which part of the day drifts most
//   PREDICTIVE    what next        first-order Markov transition probabilities
//                                  between the 4 states, estimated from the
//                                  student's own transitions; empirical
//                                  hazard of the current Deep Work run ending
//   PRESCRIPTIVE  what to do       rule-based actions, each quoting the number
//                                  it came from
//
// HONESTY GATES: every figure carries its sample size and nothing is stated
// below the minimums at the top of this file. Pure Dart, no I/O, unit-tested
// in test/focus_analytics_test.dart.

import 'dart:math' as math;

import 'focus_state_log.dart';
import 'ml_service.dart' show MiriFocusClass;

const Duration kMaxSegment = Duration(minutes: 15);
const int kMinTransitions = 3;
const int kMinFeatureSamples = 3;
const int kMinRuns = 3;
const int kMinDaypartMinutes = 10;

enum Daypart { morning, afternoon, evening, night }

extension DaypartX on Daypart {
  String get label => switch (this) {
    Daypart.morning => 'mornings (5 AM-12 PM)',
    Daypart.afternoon => 'afternoons (12-5 PM)',
    Daypart.evening => 'evenings (5-10 PM)',
    Daypart.night => 'late nights (10 PM-5 AM)',
  };
  static Daypart of(DateTime t) {
    final h = t.hour;
    if (h >= 5 && h < 12) return Daypart.morning;
    if (h >= 12 && h < 17) return Daypart.afternoon;
    if (h >= 17 && h < 22) return Daypart.evening;
    return Daypart.night;
  }
}

bool isDriftClass(MiriFocusClass? c) =>
    c == MiriFocusClass.atRisk || c == MiriFocusClass.distracted;

class DescriptiveStats {
  const DescriptiveStats({
    required this.minutesByState,
    required this.trackedMinutes,
    required this.driftEpisodes,
    required this.longestDeepRunMin,
    required this.todayMinutesByState,
    this.topDeepApp,
    this.topDeepAppShare = 0,
    this.onPlanApps = const [],
    this.driftApps = const [],
  });

  /// MIRI-UX-19 - top apps (label, minutes) while on plan / while drifting.
  final List<MapEntry<String, double>> onPlanApps;
  final List<MapEntry<String, double>> driftApps;
  final Map<MiriFocusClass, double> minutesByState;

  /// MIRI-UX-11 - the app most often in front during Deep Work (label).
  final String? topDeepApp;
  final double topDeepAppShare;
  final Map<MiriFocusClass, double> todayMinutesByState;
  final double trackedMinutes;
  final int driftEpisodes;
  final double longestDeepRunMin;

  double share(MiriFocusClass c) =>
      trackedMinutes <= 0 ? 0 : (minutesByState[c] ?? 0) / trackedMinutes;
}

class FeatureContrast {
  const FeatureContrast({
    required this.driftSwitchRate,
    required this.deepSwitchRate,
    required this.driftOtherShare,
    required this.deepOtherShare,
    required this.driftN,
    required this.deepN,
  });
  final double driftSwitchRate;
  final double deepSwitchRate;
  final double driftOtherShare; // non-whitelisted / (whitelisted + non)
  final double deepOtherShare;
  final int driftN;
  final int deepN;
}

class DiagnosticStats {
  const DiagnosticStats({
    this.contrast,
    this.topDriftCategory,
    this.topDriftCategoryCount = 0,
    this.driftOnsets = 0,
    this.worstDaypart,
    this.worstDaypartDriftShare = 0,
    this.bestDaypart,
    this.bestDaypartDriftShare = 0,
    this.modelDecidedShare = 0,
    this.decisions = 0,
    this.topDriftApp,
    this.topDriftAppCount = 0,
    this.driftOnsetApps = const [],
  });

  /// MIRI-UX-19 - every app a drift started in, most first (label, count).
  final List<MapEntry<String, int>> driftOnsetApps;
  final FeatureContrast? contrast;

  /// MIRI-UX-11 - the app in front most often when a drift began (label).
  final String? topDriftApp;
  final int topDriftAppCount;
  final String? topDriftCategory;
  final int topDriftCategoryCount;
  final int driftOnsets;
  final Daypart? worstDaypart;
  final double worstDaypartDriftShare;
  final Daypart? bestDaypart;
  final double bestDaypartDriftShare;
  final double modelDecidedShare;
  final int decisions;
}

class PredictiveStats {
  const PredictiveStats({
    required this.transitions,
    required this.currentState,
    this.likelyNext,
    this.likelyNextP = 0,
    this.fromCurrentN = 0,
    this.deepRunMedianMin,
    this.deepRunCount = 0,
    this.deepEndsSoonP,
    this.deepEndsSoonBasis = 0,
    this.currentDeepRunMin,
  });

  /// counts[from][to]
  final Map<MiriFocusClass, Map<MiriFocusClass, int>> transitions;
  final MiriFocusClass? currentState;
  final MiriFocusClass? likelyNext;
  final double likelyNextP;
  final int fromCurrentN;
  final double? deepRunMedianMin;
  final int deepRunCount;

  /// P(the current Deep Work run ends within the next 10 minutes).
  final double? deepEndsSoonP;
  final int deepEndsSoonBasis;
  final double? currentDeepRunMin;

  double p(MiriFocusClass from, MiriFocusClass to) {
    final row = transitions[from];
    if (row == null) return 0;
    final n = row.values.fold<int>(0, (a, b) => a + b);
    return n == 0 ? 0 : (row[to] ?? 0) / n;
  }

  int rowN(MiriFocusClass from) => (transitions[from]?.values ?? const <int>[])
      .fold<int>(0, (a, b) => a + b);
}

class Prescription {
  const Prescription(this.action, this.because);
  final String action;
  final String because;
}

class FocusAnalytics {
  const FocusAnalytics({
    required this.descriptive,
    required this.diagnostic,
    required this.predictive,
    required this.prescriptive,
    required this.eventCount,
  });

  final DescriptiveStats descriptive;
  final DiagnosticStats diagnostic;
  final PredictiveStats predictive;
  final List<Prescription> prescriptive;
  final int eventCount;

  bool get hasData => descriptive.trackedMinutes > 0;

  static FocusAnalytics compute(
    List<FocusStateEvent> all, {
    DateTime? now,
    Duration window = const Duration(days: 7),
    String Function(String package)? appLabel,
    (int, int)? goldHour,
  }) {
    // MIRI-UX-11 - readable app names; MIRI itself and launchers are skipped.
    String? named(String pkg) {
      if (!isCountableApp(pkg)) return null;
      return (appLabel ?? defaultAppLabel)(pkg);
    }

    final clock = now ?? DateTime.now();
    final from = clock.subtract(window);
    final evs = all.where((e) => !e.at.isBefore(from)).toList()
      ..sort((a, b) => a.at.compareTo(b.at));

    // -- Segments ----------------------------------------------------------
    final minutes = <MiriFocusClass, double>{};
    final today = <MiriFocusClass, double>{};
    final daypartTotal = <Daypart, double>{};
    final daypartDrift = <Daypart, double>{};
    var tracked = 0.0;
    final deepApps = <String, double>{};
    final onPlanAppMin = <String, double>{};
    final driftAppMin = <String, double>{};
    for (var i = 0; i < evs.length; i++) {
      final e = evs[i];
      if (!e.inBlock || e.shown == null) continue;
      final nextAt = i + 1 < evs.length ? evs[i + 1].at : clock;
      final cap = e.at.add(kMaxSegment);
      final end = nextAt.isBefore(cap) ? nextAt : cap;
      final m = end.difference(e.at).inSeconds / 60.0;
      if (m <= 0) continue;
      minutes[e.shown!] = (minutes[e.shown!] ?? 0) + m;
      tracked += m;
      if (e.shown == MiriFocusClass.deepWork) {
        final n = named(e.app);
        if (n != null) deepApps[n] = (deepApps[n] ?? 0) + m;
      }
      final appName = named(e.app);
      if (appName != null) {
        final bucket = isDriftClass(e.shown) ? driftAppMin : onPlanAppMin;
        bucket[appName] = (bucket[appName] ?? 0) + m;
      }
      if (e.at.year == clock.year &&
          e.at.month == clock.month &&
          e.at.day == clock.day) {
        today[e.shown!] = (today[e.shown!] ?? 0) + m;
      }
      final d = DaypartX.of(e.at);
      daypartTotal[d] = (daypartTotal[d] ?? 0) + m;
      if (isDriftClass(e.shown)) daypartDrift[d] = (daypartDrift[d] ?? 0) + m;
    }

    // -- Distinct-state sequence (heartbeats collapsed) --------------------
    final seq = <FocusStateEvent>[];
    for (final e in evs) {
      if (!e.inBlock || e.shown == null) {
        if (seq.isNotEmpty && seq.last.shown != null) {
          // A block boundary / neutral gap breaks the chain.
          seq.add(e);
        }
        continue;
      }
      if (seq.isEmpty || seq.last.shown != e.shown) seq.add(e);
    }

    // Transitions + drift onsets + Deep Work runs.
    final trans = <MiriFocusClass, Map<MiriFocusClass, int>>{};
    var driftEpisodes = 0;
    final onsetCats = <String, int>{};
    final onsetApps = <String, int>{};
    var onsets = 0;
    final deepRuns = <double>[];
    for (var i = 0; i < seq.length; i++) {
      final cur = seq[i];
      if (cur.shown == null) continue;
      final prev = i > 0 ? seq[i - 1] : null;
      final next = i + 1 < seq.length ? seq[i + 1] : null;
      if (next != null && next.shown != null) {
        trans.putIfAbsent(cur.shown!, () => <MiriFocusClass, int>{});
        trans[cur.shown!]![next.shown!] =
            (trans[cur.shown!]![next.shown!] ?? 0) + 1;
      }
      final enteringDrift =
          isDriftClass(cur.shown) &&
          (prev == null || !isDriftClass(prev.shown));
      if (enteringDrift) {
        driftEpisodes++;
        onsets++;
        final cat = cur.category;
        if (cat.isNotEmpty && cat != 'productive' && cat != 'unknown') {
          onsetCats[cat] = (onsetCats[cat] ?? 0) + 1;
        }
        final app = named(cur.app);
        if (app != null) onsetApps[app] = (onsetApps[app] ?? 0) + 1;
      }
      if (cur.shown == MiriFocusClass.deepWork && next != null) {
        deepRuns.add(next.at.difference(cur.at).inSeconds / 60.0);
      }
    }

    // Longest Deep Work run, including an open one.
    var longest = deepRuns.isEmpty ? 0.0 : deepRuns.reduce(math.max);
    double? currentDeepRun;
    final lastSeq = seq.isEmpty ? null : seq.last;
    MiriFocusClass? currentState;
    if (lastSeq != null &&
        lastSeq.shown != null &&
        clock.difference(evs.last.at) <= kMaxSegment) {
      currentState = lastSeq.shown;
      if (currentState == MiriFocusClass.deepWork) {
        currentDeepRun = clock.difference(lastSeq.at).inSeconds / 60.0;
        longest = math.max(longest, currentDeepRun);
      }
    }

    String? topDeep;
    var topDeepMin = 0.0;
    deepApps.forEach((k, v) {
      if (v > topDeepMin) {
        topDeep = k;
        topDeepMin = v;
      }
    });
    final deepTotal = minutes[MiriFocusClass.deepWork] ?? 0;

    final descriptive = DescriptiveStats(
      minutesByState: minutes,
      todayMinutesByState: today,
      trackedMinutes: tracked,
      driftEpisodes: driftEpisodes,
      longestDeepRunMin: longest,
      topDeepApp: topDeep,
      onPlanApps: _top(onPlanAppMin),
      driftApps: _top(driftAppMin),
      topDeepAppShare: deepTotal <= 0
          ? 0
          : (topDeepMin / deepTotal).clamp(0, 1),
    );

    // -- Diagnostic -------------------------------------------------------
    double mean(Iterable<double> xs) {
      final l = xs.where((v) => v.isFinite).toList();
      return l.isEmpty ? double.nan : l.reduce((a, b) => a + b) / l.length;
    }

    double otherShare(FocusStateEvent e) {
      final w = e.feature(1), n = e.feature(2);
      if (!w.isFinite || !n.isFinite || (w + n) <= 0) return double.nan;
      return n / (w + n);
    }

    final withF = evs.where((e) => e.features.length >= 5 && e.model != null);
    final driftF = withF.where((e) => isDriftClass(e.model)).toList();
    final deepF = withF
        .where((e) => e.model == MiriFocusClass.deepWork)
        .toList();
    FeatureContrast? contrast;
    if (driftF.length >= kMinFeatureSamples &&
        deepF.length >= kMinFeatureSamples) {
      contrast = FeatureContrast(
        driftSwitchRate: mean(driftF.map((e) => e.feature(4))),
        deepSwitchRate: mean(deepF.map((e) => e.feature(4))),
        driftOtherShare: mean(driftF.map(otherShare)),
        deepOtherShare: mean(deepF.map(otherShare)),
        driftN: driftF.length,
        deepN: deepF.length,
      );
    }

    String? topCat;
    var topCatN = 0;
    onsetCats.forEach((k, v) {
      if (v > topCatN) {
        topCat = k;
        topCatN = v;
      }
    });

    Daypart? worst, best;
    var worstShare = -1.0, bestShare = 2.0;
    daypartTotal.forEach((d, tot) {
      if (tot < kMinDaypartMinutes) return;
      final sh = (daypartDrift[d] ?? 0) / tot;
      if (sh > worstShare) {
        worstShare = sh;
        worst = d;
      }
      if (sh < bestShare) {
        bestShare = sh;
        best = d;
      }
    });
    if (worst != null && worst == best) best = null;

    String? topApp;
    var topAppN = 0;
    onsetApps.forEach((k, v) {
      if (v > topAppN) {
        topApp = k;
        topAppN = v;
      }
    });

    final decided = evs.where((e) => e.inBlock && e.shown != null).toList();
    final byModel = decided.where((e) => e.source == 'model').length;

    final diagnostic = DiagnosticStats(
      contrast: contrast,
      topDriftCategory: topCat,
      topDriftCategoryCount: topCatN,
      driftOnsets: onsets,
      worstDaypart: worst,
      worstDaypartDriftShare: worst == null ? 0 : worstShare,
      bestDaypart: best,
      bestDaypartDriftShare: best == null ? 0 : bestShare,
      modelDecidedShare: decided.isEmpty ? 0 : byModel / decided.length,
      decisions: decided.length,
      topDriftApp: topApp,
      topDriftAppCount: topAppN,
      driftOnsetApps: _top(onsetApps),
    );

    // -- Predictive -------------------------------------------------------
    MiriFocusClass? likely;
    var likelyP = 0.0;
    var rowN = 0;
    if (currentState != null) {
      final row = trans[currentState] ?? const <MiriFocusClass, int>{};
      rowN = row.values.fold<int>(0, (a, b) => a + b);
      if (rowN >= kMinTransitions) {
        row.forEach((to, n) {
          final p = n / rowN;
          if (p > likelyP) {
            likelyP = p;
            likely = to;
          }
        });
      }
    }

    double? median;
    if (deepRuns.length >= kMinRuns) {
      final s = [...deepRuns]..sort();
      median = s.length.isOdd
          ? s[s.length ~/ 2]
          : (s[s.length ~/ 2 - 1] + s[s.length ~/ 2]) / 2;
    }

    double? endsSoon;
    var endsBasis = 0;
    if (currentDeepRun != null) {
      final survivors = deepRuns.where((r) => r >= currentDeepRun!).toList();
      endsBasis = survivors.length;
      if (survivors.length >= kMinRuns) {
        final endWithin = survivors
            .where((r) => r < currentDeepRun! + 10)
            .length;
        endsSoon = endWithin / survivors.length;
      }
    }

    final predictive = PredictiveStats(
      transitions: trans,
      currentState: currentState,
      likelyNext: likely,
      likelyNextP: likelyP,
      fromCurrentN: rowN,
      deepRunMedianMin: median,
      deepRunCount: deepRuns.length,
      deepEndsSoonP: endsSoon,
      deepEndsSoonBasis: endsBasis,
      currentDeepRunMin: currentDeepRun,
    );

    // -- Prescriptive -----------------------------------------------------
    final rx = <Prescription>[];
    if (median != null) {
      final work = (math.max(10, (median / 5).ceil() * 5)).clamp(10, 50);
      rx.add(
        Prescription(
          'Use a $work-minute Pomodoro with a 5-minute break.',
          'Your Deep Work runs last a median of '
              '${median.toStringAsFixed(0)} min (${deepRuns.length} runs). '
              'Ending the work interval before the usual slip keeps the '
              'break planned instead of accidental.',
        ),
      );
    }
    final topDriftMin = _top(driftAppMin, 1);
    if ((topApp == null || topAppN < 2) &&
        topDriftMin.isNotEmpty &&
        topDriftMin.first.value >= 3) {
      // MIRI-UX-19 - name the app even before drifts repeat, by time lost.
      final e = topDriftMin.first;
      rx.add(
        Prescription(
          'Keep ${e.key} closed during your study blocks.',
          '${e.key} took ${e.value.round()} min of your drift time this week.',
        ),
      );
    } else if (topApp != null && topAppN >= 2) {
      rx.add(
        Prescription(
          'Before a study block, close or mute $topApp.',
          '$topAppN of your $onsets drifts started with $topApp open.',
        ),
      );
    } else if (topCat != null && topCatN >= 2) {
      rx.add(
        Prescription(
          'Before a study block, close or mute your $topCat apps.',
          '$topCatN of $onsets drift onsets started with a $topCat app '
              'in front.',
        ),
      );
    }
    if (worst != null && best != null && (worstShare - bestShare) >= 0.2) {
      rx.add(
        Prescription(
          'Schedule Deep Work in your ${best!.label}; keep light tasks for '
              '${worst!.label}.',
          'Drift took ${(worstShare * 100).round()}% of tracked time in '
              '${worst!.label} vs ${(bestShare * 100).round()}% in '
              '${best!.label}.',
        ),
      );
    }
    // MIRI-UX-06 - before MIRI has enough of your own data to compare times
    // of day, it falls back on your setup answers (Gold Hours), and says so.
    if ((worst == null || best == null) && goldHour != null) {
      final (gs, ge) = goldHour;
      rx.add(
        Prescription(
          'Put your hardest block in your Gold Hours, '
              '${fmtHour(gs)} to ${fmtHour(ge)}.',
          'From your setup answers (chronotype). MIRI replaces this with your '
              'own best time of day once it has a few days of data.',
        ),
      );
    }
    final pShallowToRisk = predictive.p(
      MiriFocusClass.shallowWork,
      MiriFocusClass.atRisk,
    );
    if (predictive.rowN(MiriFocusClass.shallowWork) >= kMinTransitions &&
        pShallowToRisk >= 0.4) {
      rx.add(
        Prescription(
          'When MIRI shows Shallow Work, treat it as your cue to close extra '
              'apps.',
          '${(pShallowToRisk * 100).round()}% of your Shallow Work stretches '
              'slid into At-Risk next '
              '(${predictive.rowN(MiriFocusClass.shallowWork)} transitions).',
        ),
      );
    }
    if (contrast != null &&
        contrast.driftSwitchRate.isFinite &&
        contrast.deepSwitchRate.isFinite &&
        contrast.driftSwitchRate > contrast.deepSwitchRate * 1.5) {
      rx.add(
        Prescription(
          'Keep one study app open and avoid hopping between apps.',
          'You switch apps ${contrast.driftSwitchRate.toStringAsFixed(1)}x '
              'per minute when drifting vs '
              '${contrast.deepSwitchRate.toStringAsFixed(1)}x in Deep Work '
              '(${contrast.driftN} vs ${contrast.deepN} windows).',
        ),
      );
    }

    return FocusAnalytics(
      descriptive: descriptive,
      diagnostic: diagnostic,
      predictive: predictive,
      prescriptive: rx.take(3).toList(),
      eventCount: evs.length,
    );
  }
}

// -----------------------------------------------------------------------------
// MIRI-UX-11 - app names for the analytics text
// -----------------------------------------------------------------------------

/// False for MIRI itself, launchers and empty ids: not "an app you drifted to".
bool isCountableApp(String pkg) {
  if (pkg.isEmpty) return false;
  final p = pkg.toLowerCase();
  if (p == 'ph.edu.uc.miri') return false;
  for (final k in const ['launcher', 'systemui', 'inputmethod', 'keyboard']) {
    if (p.contains(k)) return false;
  }
  return true;
}

const Map<String, String> _kKnownLabels = {
  'com.android.chrome': 'Chrome',
  'com.google.android.youtube': 'YouTube',
  'com.facebook.katana': 'Facebook',
  'com.facebook.orca': 'Messenger',
  'com.facebook.lite': 'Facebook Lite',
  'com.instagram.android': 'Instagram',
  'com.zhiliaoapp.musically': 'TikTok',
  'com.ss.android.ugc.trill': 'TikTok',
  'com.twitter.android': 'X',
  'com.reddit.frontpage': 'Reddit',
  'com.shopee.ph': 'Shopee',
  'com.lazada.android': 'Lazada',
  'com.netflix.mediaclient': 'Netflix',
  'com.spotify.music': 'Spotify',
  'com.discord': 'Discord',
  'com.mobile.legends': 'Mobile Legends',
  'com.google.android.apps.docs': 'Google Drive',
  'com.google.android.apps.docs.editors.docs': 'Google Docs',
  'com.google.android.apps.classroom': 'Google Classroom',
  'cn.wps.moffice_eng': 'WPS Office',
  'com.microsoft.office.word': 'Word',
  'com.microsoft.teams': 'Teams',
  'us.zoom.videomeetings': 'Zoom',
  'com.canva.editor': 'Canva',
  'com.duolingo': 'Duolingo',
};

/// Best-effort readable name when no live label is available.
String defaultAppLabel(String pkg) {
  final known = _kKnownLabels[pkg];
  if (known != null) return known;
  final parts = pkg.split('.').where((p) => p.length > 2).toList();
  const generic = {'com', 'android', 'app', 'apps', 'mobile', 'lite', 'org'};
  final pick = parts.lastWhere(
    (p) => !generic.contains(p),
    orElse: () => parts.isEmpty ? pkg : parts.last,
  );
  return pick[0].toUpperCase() + pick.substring(1);
}

/// 0-23 -> "6 PM".
String fmtHour(int h) {
  final x = h % 24;
  final ap = x < 12 ? 'AM' : 'PM';
  final hh = x % 12 == 0 ? 12 : x % 12;
  return '$hh $ap';
}

// -----------------------------------------------------------------------------
// MIRI-UX-16 - minutes per state inside one time range (the block or timer
// that is running now). Same segment rule as FocusAnalytics.compute: each
// in-block decision lasts until the next one, capped at kMaxSegment, and is
// clipped to [from, to].
// -----------------------------------------------------------------------------
Map<MiriFocusClass, double> minutesByStateBetween(
  List<FocusStateEvent> all,
  DateTime from,
  DateTime to,
) {
  final evs = [...all]..sort((a, b) => a.at.compareTo(b.at));
  final out = <MiriFocusClass, double>{};
  for (var i = 0; i < evs.length; i++) {
    final e = evs[i];
    if (!e.inBlock || e.shown == null) continue;
    final nextAt = i + 1 < evs.length ? evs[i + 1].at : to;
    final cap = e.at.add(kMaxSegment);
    var start = e.at;
    var end = nextAt.isBefore(cap) ? nextAt : cap;
    if (end.isAfter(to)) end = to;
    if (start.isBefore(from)) start = from;
    final m = end.difference(start).inSeconds / 60.0;
    if (m <= 0) continue;
    out[e.shown!] = (out[e.shown!] ?? 0) + m;
  }
  return out;
}

/// Top [n] entries by value, largest first.
List<MapEntry<String, T>> _top<T extends num>(Map<String, T> m, [int n = 3]) {
  final l = m.entries.toList()..sort((a, b) => b.value.compareTo(a.value));
  return l.take(n).toList();
}
