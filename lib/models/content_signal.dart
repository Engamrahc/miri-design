// lib/models/content_signal.dart
//
// MIRI-CTX-04f — the Dart mirror of MiriContentExtractor.getSignalMetadata().
//
// Design rule: this object must ALWAYS be able to explain itself. There is no
// state in which the UI has to render a blank or a zero without a reason
// attached, because "the AI is invisible" was the exact defense finding.

import 'package:flutter/foundation.dart';

import '../services/content_models.dart' as models;

enum ContentHealth {
  /// AccessibilityService is not connected — nothing can be read at all.
  serviceOff,

  /// Connected, but the user has not opted in to content reading.
  disabled,

  /// Enabled and connected, but the foreground app is outside CONTENT_PACKAGES.
  outOfScope,

  /// Enabled, in scope, but no title yet (feed, ad, minimised player, cooldown).
  searching,

  /// A title was captured and is recent.
  live,

  /// A title exists but has aged past the freshness window.
  stale,
}

@immutable
class MiriContentSignal {
  final bool enabled;
  final bool probeEnabled;
  final bool prefsLoaded;
  final bool a11yConnected;
  final int a11yLastEventAgeMs;

  final String packageName;
  final String surface;
  final bool evaluableSurface;

  final String title;
  final bool hasTitle;
  final int titleHash;
  final int titleLength;
  final String source;
  final int capturedAt;
  final int ageMs;

  final int attempts;
  final int hits;
  final int lastDurationMs;
  final int lastNodesVisited;

  final String skipReason;
  final String skipPackage;
  final int skipAgeMs;

  final int noiseRulesVersion;

  /// A captured title is considered current for five minutes. Matches
  /// TITLE_TTL_MS in MiriContentExtractor — keep the two in step.
  static const int freshnessMs = 300000;

  const MiriContentSignal({
    required this.enabled,
    required this.probeEnabled,
    required this.prefsLoaded,
    required this.a11yConnected,
    required this.a11yLastEventAgeMs,
    required this.packageName,
    required this.surface,
    required this.evaluableSurface,
    required this.title,
    required this.hasTitle,
    required this.titleHash,
    required this.titleLength,
    required this.source,
    required this.capturedAt,
    required this.ageMs,
    required this.attempts,
    required this.hits,
    required this.lastDurationMs,
    required this.lastNodesVisited,
    required this.skipReason,
    required this.skipPackage,
    required this.skipAgeMs,
    required this.noiseRulesVersion,
  });

  static const MiriContentSignal empty = MiriContentSignal(
    enabled: false,
    probeEnabled: false,
    prefsLoaded: false,
    a11yConnected: false,
    a11yLastEventAgeMs: -1,
    packageName: '',
    surface: 'UNKNOWN',
    evaluableSurface: false,
    title: '',
    hasTitle: false,
    titleHash: 0,
    titleLength: 0,
    source: '',
    capturedAt: 0,
    ageMs: -1,
    attempts: 0,
    hits: 0,
    lastDurationMs: 0,
    lastNodesVisited: 0,
    skipReason: 'bridge-not-called',
    skipPackage: '',
    skipAgeMs: -1,
    noiseRulesVersion: 0,
  );

  factory MiriContentSignal.fromMap(Map<Object?, Object?> m) {
    bool b(String k) => m[k] == true;
    int i(String k) {
      final v = m[k];
      if (v is int) return v;
      if (v is num) return v.toInt();
      return 0;
    }

    String s(String k) => (m[k] as String?) ?? '';

    return MiriContentSignal(
      enabled: b('enabled'),
      probeEnabled: b('probeEnabled'),
      prefsLoaded: b('prefsLoaded'),
      a11yConnected: b('a11yConnected'),
      a11yLastEventAgeMs: m['a11yLastEventAgeMs'] is num
          ? (m['a11yLastEventAgeMs'] as num).toInt()
          : -1,
      packageName: s('packageName'),
      surface: s('surface').isEmpty ? 'UNKNOWN' : s('surface'),
      evaluableSurface: b('evaluableSurface'),
      title: s('title'),
      hasTitle: b('hasTitle'),
      titleHash: i('titleHash'),
      titleLength: i('titleLength'),
      source: s('source'),
      capturedAt: i('capturedAt'),
      ageMs: m['ageMs'] is num ? (m['ageMs'] as num).toInt() : -1,
      attempts: i('extractionAttempts'),
      hits: i('extractionHits'),
      lastDurationMs: i('lastDurationMs'),
      lastNodesVisited: i('lastNodesVisited'),
      skipReason: s('lastSkipReason'),
      skipPackage: s('lastSkipPackage'),
      skipAgeMs: m['lastSkipAgeMs'] is num
          ? (m['lastSkipAgeMs'] as num).toInt()
          : -1,
      noiseRulesVersion: i('noiseRulesVersion'),
    );
  }

  bool get isFresh => ageMs >= 0 && ageMs < freshnessMs;

  /// The only condition under which the title should be sent anywhere for
  /// evaluation (LLM, override engine, Firestore-free decision trail).
  bool get worthEvaluating =>
      enabled &&
      title.isNotEmpty &&
      isFresh &&
      !_movedOn &&
      (evaluableSurface || isBrowser);

  bool get isBrowser => packageName == 'com.android.chrome';

  /// Alias for existing call sites in main.dart.
  bool get isWorthEvaluating => worthEvaluating;

  /// MIRI-CTX-05: packageName is the app the HELD title was captured on.
  /// skipPackage is the app the extractor most recently processed a signal
  /// for -- native calls skip() on every single onWindowSignal invocation,
  /// success or not, so it already tracks the true current foreground app.
  /// The extractor only updates packageName on a SUCCESSFUL extraction,
  /// never on a skip (tiny-tree, no-root, not-content-pkg, cooldown) -- so a
  /// fast app switch or a loading screen leaves packageName pointing at the
  /// PREVIOUS app. Without this check the card kept showing "reading <old
  /// title>" after the user had already left that app, and a blacklisted
  /// app like Messenger could show a stale YouTube title instead of "not
  /// reading" (Louie's Test 5-8).
  bool get _movedOn =>
      skipPackage.isNotEmpty &&
      packageName.isNotEmpty &&
      skipPackage != packageName;

  /// True only when the held title still describes what is on screen right
  /// now. Use this instead of title.isNotEmpty anywhere the UI decides
  /// whether to show the captured title or the status line.
  bool get hasCurrentTitle => title.isNotEmpty && !_movedOn;

  /// Which package the on-screen chip should be attributed to. When the
  /// foreground app has moved on, showing the OLD package next to a title
  /// from that app is actively misleading -- attribute it to wherever the
  /// phone actually is now.
  String get displayPackage => _movedOn ? skipPackage : packageName;

  ContentHealth get health {
    if (!a11yConnected) return ContentHealth.serviceOff;
    if (!enabled) return ContentHealth.disabled;
    if (_movedOn) {
      return skipReason == 'not-content-pkg'
          ? ContentHealth.outOfScope
          : ContentHealth.searching;
    }
    if (title.isNotEmpty && isFresh) return ContentHealth.live;
    if (title.isNotEmpty) return ContentHealth.stale;
    if (skipReason == 'not-content-pkg') return ContentHealth.outOfScope;
    return ContentHealth.searching;
  }

  /// One short line. This is what goes on screen when there is no title.
  String get statusLine {
    switch (health) {
      case ContentHealth.serviceOff:
        return 'Accessibility service is not running';
      case ContentHealth.disabled:
        return 'Context reading is off';
      case ContentHealth.outOfScope:
        return skipPackage == 'ph.edu.uc.miri' || skipPackage.isEmpty
            ? 'Nothing to read — you\'re in MIRI'
            : 'Not reading ${appLabel(skipPackage)} — only YouTube, TikTok, and Chrome';
      case ContentHealth.searching:
        return _searchingReason();
      case ContentHealth.stale:
        return 'Last seen ${ageLabel(ageMs)} ago';
      case ContentHealth.live:
        return '$surfaceLabel · $source · ${ageLabel(ageMs)} ago';
    }
  }

  String _searchingReason() {
    if (attempts == 0) {
      return skipReason.isEmpty
          ? 'Waiting for a screen signal'
          : 'Waiting — ${_humanSkip(skipReason)}';
    }
    if (skipReason.startsWith('no-title')) {
      return 'No title on this screen ($surfaceLabel)';
    }
    return _humanSkip(skipReason);
  }

  String _humanSkip(String raw) {
    if (raw.startsWith('cooldown')) return 'cooling down between reads';
    switch (raw) {
      case 'disabled':
        return 'context reading is off';
      case 'not-content-pkg':
        return 'current app is not readable';
      case 'no-root':
        return 'screen not readable right now';
      case 'dup-hash':
        return 'same content as last read';
      case 'reused-cached-title':
        return 'title scrolled off screen, keeping last';
      case 'never-ran':
        return 'no screen signal received yet';
      case 'enabled-awaiting-signal':
        return 'switch to YouTube or Chrome to start';
      case 'ok':
        return 'captured';
      default:
        return raw;
    }
  }

  String get surfaceLabel {
    switch (surface) {
      case 'WATCH_EXPANDED':
        return 'Watching';
      case 'WATCH_MINIMISED':
        return 'Mini player';
      case 'SHORTS':
        return 'Shorts';
      case 'FEED':
        return 'Browsing feed';
      case 'AD':
        return 'Ad playing';
      default:
        return isBrowser ? 'Browser' : 'Unknown surface';
    }
  }

  static String appLabel(String pkg) {
    switch (pkg) {
      case 'com.google.android.youtube':
        return 'YouTube';
      case 'com.android.chrome':
        return 'Chrome';
      case 'com.zhiliaoapp.musically':
      case 'com.ss.android.ugc.trill':
        return 'TikTok';
      case '':
        return '—';
      default:
        return pkg.split('.').last;
    }
  }

  static String ageLabel(int ms) {
    if (ms < 0) return 'never';
    if (ms < 1000) return 'now';
    final s = ms ~/ 1000;
    if (s < 60) return '${s}s';
    final m = s ~/ 60;
    if (m < 60) return '${m}m';
    return '${m ~/ 60}h';
  }

  /// Replaces the old `[CTX] unknown via= 0ms 0nodes hits=0/0 worth=false`
  /// line, which could not distinguish "off" from "broken".
  String get debugLine =>
      '[CTX] ${health.name} pkg=${appLabel(displayPackage)} surface=$surface '
      'via=$source ${lastDurationMs}ms ${lastNodesVisited}nodes '
      'hits=$hits/$attempts worth=$worthEvaluating age=${ageMs}ms '
      'skip=$skipReason a11y=$a11yConnected enabled=$enabled';

  /// MIRI-CTX-05 reconciliation: ContentEvaluator.evaluate() takes the
  /// services/content_models.dart ContentSignal, not this UI model. One
  /// converter here instead of a second native read living in main.dart.
  models.ContentSignal toContentSignal() => models.ContentSignal(
    enabled: enabled,
    packageName: packageName,
    surface: models.YtSurface.parse(surface),
    // MIRI-CTX-11 - carry the capturing layer's own verdict across the
    // conversion. YtSurface cannot represent a browser, so re-deriving
    // evaluability on the far side silently dropped every Chrome title.
    surfaceEvaluable: evaluableSurface || isBrowser,
    hasTitle: hasCurrentTitle,
    titleHash: titleHash,
    titleLength: titleLength,
    source: source,
    capturedAt: capturedAt,
    ageMs: ageMs,
    extractionAttempts: attempts,
    extractionHits: hits,
    lastDurationMs: lastDurationMs,
    lastNodesVisited: lastNodesVisited,
  );
  @override
  bool operator ==(Object other) =>
      other is MiriContentSignal &&
      other.titleHash == titleHash &&
      other.title == title &&
      other.surface == surface &&
      other.enabled == enabled &&
      other.a11yConnected == a11yConnected &&
      other.attempts == attempts &&
      other.hits == hits &&
      other.skipReason == skipReason &&
      other.capturedAt == capturedAt;

  @override
  int get hashCode => Object.hash(
    title,
    titleHash,
    surface,
    enabled,
    a11yConnected,
    attempts,
    hits,
    skipReason,
    capturedAt,
  );
}
