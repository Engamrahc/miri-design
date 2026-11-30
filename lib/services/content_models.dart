// MIRI-CTX-04 — Phase 2 models.
//
// These types carry the content-awareness signal from Kotlin into the decision
// layer. Note what is NOT here: there is no field anywhere in this file that
// holds the raw screen title. The title is handled only inside
// ContentEvaluator, in a single non-persisted local, and is never modelled,
// serialised, or stored. See the Tier-0 boundary note in Ch.3.

/// Which YouTube surface the user is on, as classified in Kotlin from view IDs
/// and geometry — before any text is read.
///
/// The distinction matters because only [watchExpanded] carries a single,
/// unambiguous "what am I watching right now" title. On a feed there are
/// twenty titles and none of them is the answer.
enum YtSurface {
  watchExpanded,
  watchMinimised,
  shorts,
  feed,
  ad,
  unknown;

  static YtSurface parse(String? raw) {
    switch (raw?.toUpperCase()) {
      case 'WATCH_EXPANDED':
        return YtSurface.watchExpanded;
      case 'WATCH_MINIMISED':
      case 'WATCH_MINIMIZED':
        return YtSurface.watchMinimised;
      case 'SHORTS':
        return YtSurface.shorts;
      case 'FEED':
        return YtSurface.feed;
      case 'AD':
        return YtSurface.ad;
      default:
        return YtSurface.unknown;
    }
  }

  /// Only surfaces where a title means "this is what the student chose to
  /// watch". Everything else is browsing noise and must not trigger a verdict.
  bool get isEvaluable =>
      this == YtSurface.watchExpanded || this == YtSurface.shorts;
}

/// Metadata about the last native extraction. Counters, hashes, and timings
/// only — safe to render in the AI Decision Trail and safe to log in release.
class ContentSignal {
  final bool enabled;
  final String packageName;
  final YtSurface surface;
  final bool hasTitle;

  /// Identity of the captured title WITHOUT the title. Lets the Dart layer
  /// detect "same content as last time" and skip a redundant API call without
  /// ever holding the text.
  final int titleHash;
  final int titleLength;

  final String source;
  final int capturedAt;
  final int ageMs;
  final int extractionAttempts;
  final int extractionHits;
  final int lastDurationMs;
  final int lastNodesVisited;

  /// MIRI-CTX-11 - whether the CAPTURING layer judged this surface
  /// evaluable, passed through from MiriContentSignal instead of being
  /// re-derived here.
  ///
  /// WHY THIS FIELD EXISTS. [surface] is a YtSurface, and YtSurface has no
  /// Chrome member, so YtSurface.parse() maps any browser surface to
  /// `unknown`, whose isEvaluable is false. MiriContentSignal.worthEvaluating
  /// accepts Chrome through its own `isBrowser` test, so the outer gate in
  /// contentVerdictProvider let Chrome through and THIS inner gate then
  /// rejected it: every Chrome title returned ContentVerdict.none() on the
  /// first line of ContentEvaluator.evaluate(), which also made the Chrome
  /// branch there (ContentFallback.sanitiseIfUrl) unreachable code.
  ///
  /// null means 'no opinion supplied' and falls back to the old behaviour,
  /// so the two existing constructors in this file are unaffected.
  final bool? surfaceEvaluable;

  const ContentSignal({
    required this.enabled,
    required this.packageName,
    required this.surface,
    required this.hasTitle,
    required this.titleHash,
    required this.titleLength,
    required this.source,
    required this.capturedAt,
    required this.ageMs,
    required this.extractionAttempts,
    required this.extractionHits,
    required this.lastDurationMs,
    required this.lastNodesVisited,
    this.surfaceEvaluable,
  });

  factory ContentSignal.none() => const ContentSignal(
    enabled: false,
    packageName: '',
    surface: YtSurface.unknown,
    hasTitle: false,
    titleHash: 0,
    titleLength: 0,
    source: '',
    capturedAt: 0,
    ageMs: -1,
    extractionAttempts: 0,
    extractionHits: 0,
    lastDurationMs: 0,
    lastNodesVisited: 0,
  );

  factory ContentSignal.fromMap(Map<Object?, Object?> m) {
    int i(String k) => (m[k] as num?)?.toInt() ?? 0;
    return ContentSignal(
      enabled: m['enabled'] as bool? ?? false,
      packageName: m['packageName'] as String? ?? '',
      surface: YtSurface.parse(m['surface'] as String?),
      hasTitle: m['hasTitle'] as bool? ?? false,
      titleHash: i('titleHash'),
      titleLength: i('titleLength'),
      source: m['source'] as String? ?? '',
      capturedAt: i('capturedAt'),
      ageMs: (m['ageMs'] as num?)?.toInt() ?? -1,
      extractionAttempts: i('extractionAttempts'),
      extractionHits: i('extractionHits'),
      lastDurationMs: i('lastDurationMs'),
      lastNodesVisited: i('lastNodesVisited'),
    );
  }

  /// Guard used before spending an API call. Stale content is worse than no
  /// content: a verdict about a video the student closed 40 seconds ago is a
  /// wrong verdict delivered confidently.
  bool get isFresh => ageMs >= 0 && ageMs < 45000;

  bool get isWorthEvaluating =>
      enabled &&
      hasTitle &&
      isFresh &&
      (surfaceEvaluable ?? surface.isEvaluable);

  /// Diagnostics string for the AI Decision Trail. Contains no content.
  String get debugLine =>
      '${surface.name} via=$source ${lastDurationMs}ms '
      '${lastNodesVisited}nodes hits=$extractionHits/$extractionAttempts';
}

/// Where a verdict came from. Shown in the decision trail so the panel can see
/// which path fired — and so a fallback verdict is never passed off as a
/// cloud one.
enum VerdictSource { gemini, localLexicon, none }

/// The result of evaluating content against the student's declared block.
///
/// Deliberately NOT a message. The LLM supplies a signal; MiriStateEngine
/// decides, and focus_copy.dart supplies the words. See the "sensor, not
/// decider" note in the Phase 2 design.
class ContentVerdict {
  final bool related;
  final String category;
  final double confidence;

  /// A short machine-generated rationale, kept for the decision trail only.
  /// Never rendered to the student as companion copy.
  final String reason;

  final VerdictSource source;
  final int latencyMs;

  /// GRAY-01 - the package the evaluated title was captured from.
  ///
  /// A verdict is a judgement about content on a SPECIFIC app. Without this,
  /// MLService cannot tell whether a held verdict describes the flexible app
  /// whose seconds it is currently bucketing or some other app the student
  /// has since left, and a Chrome verdict would silently be applied to
  /// YouTube's foreground time. Stamped in ContentEvaluator.evaluate().
  ///
  /// Defaulted rather than required so the two factories below and
  /// ContentFallback.classify() are unchanged.
  final String packageName;

  /// The hash of the title this verdict was computed from, so a stale verdict
  /// is never reapplied to different content.
  final int titleHash;

  const ContentVerdict({
    required this.related,
    required this.category,
    required this.confidence,
    required this.reason,
    required this.source,
    required this.latencyMs,
    required this.titleHash,
    this.packageName = '',
  });

  factory ContentVerdict.none() => const ContentVerdict(
    related: false,
    category: 'unknown',
    confidence: 0,
    reason: '',
    source: VerdictSource.none,
    latencyMs: 0,
    titleHash: 0,
  );

  /// GRAY-01 - returns this verdict tagged with the package its title came
  /// from. Cheaper and safer than threading packageName through both
  /// evaluator paths and ContentFallback.
  ContentVerdict withPackage(String pkg) => ContentVerdict(
    related: related,
    category: category,
    confidence: confidence,
    reason: reason,
    source: source,
    latencyMs: latencyMs,
    titleHash: titleHash,
    packageName: pkg,
  );

  /// Below this the engine must not override. Fail closed: an uncertain
  /// verdict produces silence, not a guess.
  static const double kMinConfidence = 0.60;

  bool get isActionable =>
      source != VerdictSource.none && confidence >= kMinConfidence;

  // MIRI-CTX-08: the interpolations here had been stripped, leaving a literal
  // ':  (category, %, ms)'. Every verdict logged blank - which meant the one
  // line that tells you whether Gemini or the local lexicon decided was
  // unreadable. source.name is the field that matters most: a fallback
  // verdict must never be mistaken for a cloud one.
  String get trailLine => source == VerdictSource.none
      ? 'no signal'
      : '${related ? "on-plan" : "off-plan"}'
            '${reason.isEmpty ? "" : ": $reason"} '
            '($category, ${(confidence * 100).round()}%, '
            '${latencyMs}ms, ${source.name})';
}

