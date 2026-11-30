// MIRI-CTX-04 — Phase 2 local fallback.
//
// This is the degraded path, not the primary one. It runs when:
//   * the network is down or the handset is offline,
//   * the Gemini call exceeds the 2,000 ms budget,
//   * the API errors, is rate-limited, or returns unparseable output,
//   * the user has content awareness on but Cloud AI Context off.
//
// It is deliberately dumb. It cannot reason about whether "Katipunan" relates
// to "Philippine History" — that is exactly why Gemini exists. What it CAN do
// is keep MIRI responsive when the network is not, which is what saves a live
// demo. Its verdicts are tagged VerdictSource.localLexicon so the decision
// trail never passes a keyword hit off as a cloud judgement.
//
// ─────────────────────────────────────────────────────────────────────────────
// NOISE RULE PARITY
//
// kNoiseExact and kNoisePattern below are the same rules, in the same order,
// as NOISE_EXACT and NOISE_PATTERN in MiriContentExtractor.kt, carrying the
// same kNoiseRulesVersion.
//
// The two layers do different jobs with them: Kotlin drops noise before it can
// ever become a title; Dart drops anything that slipped through a surface
// misclassification or a Chrome edge case. They must agree, or the two layers
// will disagree about what counts as content and you will chase a ghost.
//
// If you edit one, edit both and bump the version in both.
// assertNoiseParity() below will warn you in debug builds if you forget.
// ─────────────────────────────────────────────────────────────────────────────

import 'package:flutter/foundation.dart';

import 'content_models.dart';

class ContentFallback {
  /// Bump in BOTH this file and MiriContentExtractor.kt on any noise change.
  static const int kNoiseRulesVersion = 4;

  // Shared with the Kotlin side. Keep the numbers identical.
  static const int kMinTitleLen = 4;
  static const int kMaxCandidateLen = 140;

  // ══ NOISE RULES — keep in sync with MiriContentExtractor.kt ═══════════════

  /// Exact strings that are never content. Compared lowercase, trimmed.
  static const Set<String> kNoiseExact = {
    'all',
    'music',
    'mixes',
    'albums',
    'news',
    'lessons',
    'live',
    'gaming',
    'podcasts',
    'playlists',
    'sponsored',
    'shop now',
    'open',
    'join',
    'subscribe',
    'subscribed',
    'comments',
    'summary',
    'more',
    'more options',
    'more actions',
    'share',
    'action menu',
    'shorts',
    'home',
    'explore',
    'library',
    'you',
    'search',
    'settings',
    'notifications',
    'save',
    'download',
    'remix',
    'thanks',
    'report',
    'cancel',
    'ok',
    'next',
    'previous',
    'play',
    'pause',
    'mute',
    'unmute',
    'autoplay',
    'related',
    'up next',
    'watch later',
    'show more',
    'show less',
    'read more',
  };

  /// Metadata masquerading as a title: durations, counts, ages, positions.
  /// Same twelve patterns as the Kotlin list, in the same order.
  static final List<RegExp> kNoisePattern = [
    RegExp(r'^\d+\s*/\s*\d+$'), //                                  1/10
    RegExp(r'^\d+(\.\d+)?[KMB]?$', caseSensitive: false), //         3.4K
    RegExp(r'^\d+\s*minutes?(,\s*\d+\s*seconds?)?$', caseSensitive: false),
    RegExp(r'^\d+\s*seconds?$', caseSensitive: false),
    RegExp(r'\d+\s*(minutes?|seconds?)\s+of\s+\d+', caseSensitive: false),
    RegExp(
      r'^\d[\d,.]*\s*(thousand|million|billion)?\s*(likes?|views?)',
      caseSensitive: false,
    ),
    RegExp(r'·\s*[\d.]+[KMB]?\s*views?', caseSensitive: false),
    RegExp(r'^\d+\+?$'), //                                         9+
    RegExp(
      r'^@\S+$',
    ), //                                           @ChannelHandle
    RegExp(r'\bsubscribers?\b', caseSensitive: false),
    RegExp(r'^https?://'),
    RegExp(r'^\d{1,2}:\d{2}(:\d{2})?$'), //                         12:34
  ];

  /// Mirrors MiriContentExtractor.isNoise exactly. Change both together.
  static bool isNoise(String raw) {
    final s = raw.trim();
    if (s.length < kMinTitleLen || s.length > kMaxCandidateLen) return true;
    if (kNoiseExact.contains(s.toLowerCase())) return true;
    for (final p in kNoisePattern) {
      if (p.hasMatch(s)) return true;
    }
    // Almost no real title is punctuation and digits only.
    if (!RegExp(r'[A-Za-z]{3}').hasMatch(s)) return true;
    return false;
  }

  /// Call once after the first ContentSignal arrives. Debug-only warning.
  ///
  /// The native side reports its rule version in the signal metadata; if the
  /// two ever drift, the symptom is a title that one layer accepts and the
  /// other silently drops, which is miserable to debug from the outside. This
  /// turns that into one line in the console.
  static void assertNoiseParity(int nativeVersion) {
    if (!kDebugMode) return;
    if (nativeVersion != kNoiseRulesVersion) {
      debugPrint(
        '[ContentFallback] NOISE RULE DRIFT — native v$nativeVersion vs '
        'dart v$kNoiseRulesVersion. Re-sync NOISE_EXACT / NOISE_PATTERN '
        'between MiriContentExtractor.kt and content_fallback.dart.',
      );
    }
  }

  // ══ Category lexicon ══════════════════════════════════════════════════════
  //
  // Scored, not boolean: a title matching three academic terms and one
  // entertainment term should not be a coin flip. Weights are deliberately
  // coarse — this layer only has to be roughly right, and tuning it to three
  // decimal places would be dressing a keyword table up as a model.

  static const Map<String, List<String>> _lexicon = {
    'academic': [
      'lecture',
      'tutorial',
      'lesson',
      'course',
      'exam',
      'reviewer',
      'calculus',
      'algebra',
      'geometry',
      'trigonometry',
      'statistics',
      'physics',
      'chemistry',
      'biology',
      'thesis',
      'capstone',
      'research',
      'history',
      'grammar',
      'literature',
      'economics',
      'accounting',
      'programming',
      'algorithm',
      'engineering',
      'derivative',
      'integral',
      'equation',
      'theorem',
      'proof',
      'introduction to',
      'explained',
      'crash course',
      'how to solve',
      'study',
      'module',
      'chapter',
      'katipunan',
      'rizal',
      'bonifacio',
      'noli me tangere',
      'el filibusterismo',
      // MIRI-DEFENSE-B2 - CS / engineering and PH classroom terms.
      'data structure',
      'flutter',
      'python',
      'java ',
      'javascript',
      'database',
      'sql',
      'circuit',
      'microcontroller',
      'arduino',
      'esp32',
      'machine learning',
      'neural network',
      'discrete math',
      'differential',
      'thermodynamics',
      'board exam',
      'quiz',
      'midterm',
      'aralin',
      'pagsusulit',
      'araling panlipunan',
    ],
    'reference': [
      'documentation',
      'docs',
      'api',
      'stack overflow',
      'wikipedia',
      'manual',
      'guide',
      'reference',
      'specification',
      'w3schools',
      'github',
      'developer',
      'tutorialspoint',
      'geeksforgeeks',
    ],
    'entertainment': [
      'gameplay',
      'walkthrough',
      'speedrun',
      'funny',
      'meme',
      'prank',
      'reaction',
      'vlog',
      'mukbang',
      'unboxing',
      'trailer',
      'teaser',
      'music video',
      'official mv',
      'lyrics',
      'edit',
      'compilation',
      'tiktok',
      'highlights',
      'full match',
      'anime',
      'episode',
      'mobile legends',
      'valorant',
      'minecraft',
      'roblox',
      'genshin',
      // MIRI-DEFENSE-B2 - games and formats common with PH students.
      'mlbb',
      'call of duty',
      'codm',
      'free fire',
      'pubg',
      'dota',
      'tekken',
      'fortnite',
      'among us',
      'kdrama',
      'k-drama',
      'full movie',
      'movie recap',
      'teleserye',
      'fyp',
      'dance',
    ],
    'social': [
      'live stream',
      'podcast',
      'interview',
      'gossip',
      'drama',
      'reply to',
      'exposed',
      'storytime',
      'q&a',
    ],
  };

  /// Categories that count as on-task for a cognitive study block.
  static const Set<String> _onTaskCategories = {'academic', 'reference'};

  /// MIRI-CTX-11 - host-level lexicon, consulted ONLY when the captured
  /// string is a bare hostname rather than a page title.
  ///
  /// WHY A SEPARATE TABLE. For Chrome, sanitiseIfUrl() reduces the omnibox
  /// to a bare host before anything else runs, so the classifier never sees
  /// page words - it sees 'poki.com'. The table above is built from page
  /// words ('gameplay', 'walkthrough'), so a browser host matched nothing,
  /// classify() returned ContentVerdict.none(), and the Chrome verdict could
  /// not fire even once the plumbing in content_models.dart was fixed.
  ///
  /// DELIBERATELY ABSENT: youtube, google, drive, docs, github, and every
  /// other host that is a container rather than a subject. A hostname is a
  /// finer granularity than a package name but it is still not content, and
  /// listing youtube.com as entertainment would recreate at domain level the
  /// exact false negative this change exists to remove. Only hosts that are
  /// unambiguously one thing belong here.
  static const Map<String, List<String>> _hostLexicon = {
    'academic': [
      'khanacademy',
      'coursera',
      'edx.org',
      'jstor',
      'scholar.google',
      'sciencedirect',
      'researchgate',
      'academia.edu',
      'wikipedia',
      'britannica',
      'w3schools',
      'stackoverflow',
      'brilliant.org',
      'desmos',
      'wolframalpha',
      // MIRI-DEFENSE-B2 - unambiguous learning / LMS / coding hosts.
      'classroom.google',
      'moodle',
      'canvas',
      'blackboard',
      'quizlet',
      'chegg',
      'overleaf',
      'leetcode',
      'hackerrank',
      'mathway',
      'symbolab',
      'geogebra',
      'developer.android',
      'flutter.dev',
      'dart.dev',
      'pub.dev',
      'docs.python',
      'arxiv',
      'ieee',
      // MIRI-DEFENSE-B5 - on-device test Nov 28: Cisco NetAcad read as
      // drift. Learning platforms students actually use, plus the work
      // surfaces of a study block (Docs/Drive/GitHub) and AI study tools.
      'netacad',
      'skillsforall',
      'cisco.com',
      'deped.gov',
      'ched.gov',
      'tesda.gov',
      'schoology',
      'edmodo',
      'brightspace',
      'freecodecamp',
      'codecademy',
      'udemy',
      'sololearn',
      'programiz',
      'developer.mozilla',
      'kaggle',
      'colab.research',
      'docs.google',
      'drive.google',
      'github.com',
      'stackexchange',
      'notion.so',
      'chatgpt',
      'gemini.google',
      'claude.ai',
      'perplexity',
      'brainly',
    ],
    'entertainment': [
      'poki',
      'crazygames',
      'miniclip',
      'y8.com',
      'armorgames',
      'addictinggames',
      'coolmathgames',
      'itch.io',
      'roblox',
      'minecraft',
      'steampowered',
      'twitch.tv',
      'netflix',
      'crunchyroll',
      '9gag',
      'kbhgames',
      'friv',
      // MIRI-DEFENSE-B2 - more browser-game and streaming hosts.
      'slither.io',
      'agar.io',
      'krunker',
      '1v1.lol',
      'shellshock',
      'chess.com',
      'lichess',
      'gameflare',
      'silvergames',
      'kizi',
      'bilibili',
      'iwanttfc',
      'viu.com',
      'iqiyi',
      'disneyplus',
      'primevideo',
    ],
    'social': [
      'facebook',
      'instagram',
      'twitter',
      // NOT 'x.com': matching is by substring, and 'netflix.com' contains
      // 'x.com'. That split one host's score across two categories and
      // dropped confidence to 0.43, under ContentVerdict.kMinConfidence,
      // which silences the verdict entirely. Short tokens are hazardous
      // here - the same trap as 'edit' matching 'reddit' in the table above.
      'reddit',
      'tiktok',
      'snapchat',
      'discord',
      'messenger',
      'threads.net',
    ],
  };

  /// MIRI-DEFENSE-B5 - .edu / .edu.xx / .ac.xx domains.
  static final RegExp _kAcademicDomain = RegExp(
    r'(^|\.)(edu|ac)(\.[a-z]{2})?$',
  );

  /// True when [s] looks like a bare host: no whitespace, carries a dot, and
  /// no path separator. sanitiseIfUrl() has already stripped path and query
  /// by the time this runs, so a surviving '/' means it is not a clean host.
  static bool looksLikeHost(String s) {
    final t = s.trim();
    if (t.isEmpty || t.contains(' ')) return false;
    if (t.contains('/')) return false;
    return t.contains('.');
  }

  /// Classify a title against the student's declared block using nothing but
  /// local string matching.
  ///
  /// [blockGoal] is the student's own text ("Philippine History", "Calculus
  /// review"). Its individual words are treated as high-weight terms — that is
  /// the only route by which this layer ever gets a subject-specific hit, and
  /// it is why a well-named block measurably improves offline accuracy. Worth
  /// saying out loud in the defense: the fallback's ceiling is set by how
  /// specifically the student names their own block.
  static ContentVerdict classify({
    required String title,
    required String blockGoal,
    required int titleHash,
    required int latencyMs,
    YtSurface surface = YtSurface.unknown,
  }) {
    if (isNoise(title)) return ContentVerdict.none();
    final shortForm = surface == YtSurface.shorts;

    final lower = title.toLowerCase();
    final scores = <String, int>{};

    // MIRI-CTX-11 - a bare hostname and a page title are different kinds of
    // string and must not share a table. For Chrome, sanitiseIfUrl() has
    // already reduced the omnibox to a host, so there are no page words to
    // match; and matching page words against a host produces false hits by
    // substring - 'edit' in the entertainment table matches 'reddit.com'.
    // So: pick exactly one table. Titles keep the old path byte-for-byte.
    final isHost = looksLikeHost(lower);
    final table = isHost ? _hostLexicon : _lexicon;
    final weight = isHost ? 3 : 2;

    // MIRI-DEFENSE-B5 - school and university domains are study by
    // construction (.edu, .edu.ph, .ac.uk, ...), whatever the site name.
    if (isHost && _kAcademicDomain.hasMatch(lower)) {
      scores['academic'] = (scores['academic'] ?? 0) + weight * 2;
    }

    for (final entry in table.entries) {
      var hits = 0;
      for (final term in entry.value) {
        if (lower.contains(term)) hits += weight;
      }
      if (hits > 0) scores[entry.key] = hits;
    }

    // Words from the student's own block goal are the strongest signal
    // available offline. Four letters and up, to skip "of" and "the".
    var goalHits = 0;
    for (final word in blockGoal.toLowerCase().split(RegExp(r'\W+'))) {
      if (word.length >= 4 && lower.contains(word)) goalHits += 4;
    }
    if (goalHits > 0) {
      scores['academic'] = (scores['academic'] ?? 0) + goalHits;
    }

    // No evidence either way. Silence beats a guess — the engine treats
    // VerdictSource.none as "no override", not as "off-track".
    // MIRI-DEFENSE-B2 - SHORT-FORM RULE (YouTube Shorts, TikTok).
    //
    // On an infinite short-form feed the FORMAT is evidence in itself: the
    // next item is chosen by the recommender, not by the student, which is
    // the variable-reward loop the study is about. So on a shorts surface:
    //   * it only counts as study when the clip matches the student's OWN
    //     block goal (a generic "lesson" or "guide" tag is not enough), and
    //   * anything else is read as entertainment, not as silence.
    // A long-form watch page keeps the old rules (silence on no evidence).
    if (shortForm) {
      if (goalHits == 0) {
        return ContentVerdict(
          related: false,
          category: 'entertainment',
          confidence: 0.65,
          reason: 'short-form feed, no block-goal terms',
          source: VerdictSource.localLexicon,
          latencyMs: latencyMs,
          titleHash: titleHash,
        );
      }
    }

    // No evidence either way: silence beats a guess (fails closed upstream).
    if (scores.isEmpty) return ContentVerdict.none();

    final best = scores.entries.reduce((a, b) => a.value >= b.value ? a : b);
    final total = scores.values.fold<int>(0, (s, v) => s + v);

    // Confidence is the winner's share of total evidence, capped below 1.0.
    // A keyword table should never be allowed to claim certainty.
    final confidence = ((best.value / total) * 0.85).clamp(0.0, 0.85);

    return ContentVerdict(
      related: _onTaskCategories.contains(best.key),
      category: best.key,
      confidence: confidence,
      reason: goalHits > 0
          ? 'matched block goal terms'
          : 'matched ${best.key} lexicon',
      source: VerdictSource.localLexicon,
      latencyMs: latencyMs,
      titleHash: titleHash,
    );
  }

  // ══ Chrome URL sanitisation ═══════════════════════════════════════════════

  /// Reduces a Chrome omnibox value to its bare host.
  ///
  /// Mirrors MiriContentExtractor.sanitiseIfUrl. Native runs this first, so in
  /// normal operation Dart receives a host already; this is the second net for
  /// a custom tab or a fullscreen page where the omnibox was not in the tree.
  ///
  /// A full URL can carry document IDs, search terms, and session tokens in its
  /// path and query string. A hostname cannot. See Ch.3 §3.7.
  static String sanitiseIfUrl(String raw) {
    final s = raw.trim();
    if (!s.startsWith('http') && !s.contains('/') && !s.contains('.')) {
      return s; // already a page title
    }
    try {
      final uri = Uri.parse(s.startsWith('http') ? s : 'https://$s');
      if (uri.host.isNotEmpty) {
        return uri.host.replaceFirst(RegExp(r'^www\.'), '');
      }
    } catch (_) {
      // fall through
    }
    return s.split('/').first.split('?').first;
  }
}

