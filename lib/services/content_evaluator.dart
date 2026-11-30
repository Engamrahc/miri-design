// MIRI-CTX-04 — Phase 2 evaluator.
//
// This is the only class in the Flutter layer permitted to touch screen text.
//
// CONTRACT
//   in  : a native extraction has produced a title (ContentSignal.hasTitle)
//   out : a ContentVerdict — a SIGNAL, never a message and never a decision
//
// The LLM is a sensor. It reports whether on-screen content relates to the
// declared block. MiriStateEngine combines that with the on-device ANN class,
// the schedule, and idle state to decide; focus_copy.dart supplies the words.
// Gemini never writes anything the student reads. That is what keeps the
// answer to "so the AI is Google's, not yours?" a real answer.
//
// TIER-0 HANDLING
//   The title lives in one local inside evaluate(). It is not a field, not in
//   the verdict, not in a log outside kDebugMode, and not in Firestore. The
//   finally block overwrites the local before returning. Beyond that scope the
//   only trace that ever existed is a hash.

import 'dart:async';
import 'dart:convert';

import 'package:firebase_ai/firebase_ai.dart';
import 'package:flutter/foundation.dart';

import 'system_bridge_content.dart';
import 'content_fallback.dart';
import 'content_models.dart';
import 'system_bridge.dart';

class ContentEvaluator {
  static final ContentEvaluator instance = ContentEvaluator._();
  ContentEvaluator._();

  // ── Budgets ──────────────────────────────────────────────────────────────

  /// Hard ceiling agreed in the Phase 2 design. Past this we stop waiting and
  /// take the local answer — a late verdict about a video the student already
  /// scrolled past is worse than a rough one delivered on time.
  // MIRI-CTX-08: 2000 ms was below the floor for a Flash-Lite round trip on
  // mobile data - the cloud path timed out on every call, so every verdict
  // silently came from the local lexicon. 6000 ms is still well inside the
  // "before the student scrolls past" budget, and the failure backoff below
  // (now actually armed) is what stops a slow call from being retried.
  static const Duration kTimeout = Duration(milliseconds: 6000);

  /// Client-side spend cap. App Check handles abuse; this handles accidents
  /// (a retry loop, a stuck window emitting state changes).
  static const int kDailyCallCap = 200;

  /// Model name is read from Remote Config so a deprecation two days before
  /// the defense is a console change, not a rebuild. This is only the value
  /// used when Remote Config has not been fetched yet.
  static const String kFallbackModelName = 'gemini-3.1-flash-lite';

  // ── State ────────────────────────────────────────────────────────────────

  /// Cloud path opt-in, separate from the native extraction opt-in. Both must
  /// be true for a network call: the student can allow on-device content
  /// awareness while refusing transmission.
  bool cloudEnabled = false;

  // MIRI-CTX-07: a FAILED Gemini call used to retry on every single poll
  // (every 5s from contentVerdictProvider, every 15s from the debug harness)
  // because only successful verdicts were cached. Against a broken App Check
  // token that hammered Firebase hundreds of times in under an hour and
  // tripped its own "Too many attempts" throttle. This backs off for a fixed
  // window after any failure -- falls straight to the local classifier
  // instead of retrying, and stops retrying Gemini until the window clears.
  static const Duration kFailureBackoff = Duration(seconds: 60);
  DateTime? _lastGeminiFailureAt;

  bool get _geminiBackingOff =>
      _lastGeminiFailureAt != null &&
      DateTime.now().difference(_lastGeminiFailureAt!) < kFailureBackoff;

  String modelName = kFallbackModelName;

  GenerativeModel? _model;
  int _callsToday = 0;
  String _callDayKey = '';

  /// Last verdict, kept so repeated window events about the same content reuse
  /// it instead of spending another call. Keyed by title hash, never by title.
  ContentVerdict? _lastVerdict;

  /// MIRI-CTX-10: the goal [_lastVerdict] was judged against. A verdict is a
  /// judgement of content AGAINST A GOAL - keying the cache on the title alone
  /// meant an off-plan verdict for "Philippine History" was still being served
  /// after the student corrected the block to "Calculus Review".
  String _lastGoal = '';

  // ── Response schema ──────────────────────────────────────────────────────
  //
  // Schema-enforced at the API layer, not requested politely in a prompt. The
  // model cannot return prose, cannot invent a category outside the enum, and
  // cannot omit a field. The Dart-side validation below is belt-and-braces.

  static final Schema _verdictSchema = Schema.object(
    properties: {
      'related': Schema.boolean(
        description: 'True if the content plausibly serves the stated goal.',
      ),
      'category': Schema.enumString(
        enumValues: [
          'academic',
          'reference',
          'entertainment',
          'social',
          'unclear',
        ],
        description: 'Best single category for the content.',
      ),
      'confidence': Schema.number(description: 'Certainty from 0.0 to 1.0.'),
      'reason': Schema.string(
        description:
            'At most eight words, for an audit trail. Not shown to '
            'the user.',
      ),
    },
    optionalProperties: const [],
  );

  GenerativeModel _ensureModel() {
    return _model ??= FirebaseAI.googleAI().generativeModel(
      model: modelName,
      generationConfig: GenerationConfig(
        responseMimeType: 'application/json',
        responseSchema: _verdictSchema,
        temperature: 0.0, // a classifier, not a writer
        maxOutputTokens: 128,
      ),
      systemInstruction: Content.system(
        'You classify whether a piece of on-screen content serves a student\'s '
        'stated study goal. You receive only a short title or hostname and the '
        'goal. Judge topical relevance only. Be decisive but honest: if the '
        'title is too vague to judge, return category "unclear" with low '
        'confidence rather than guessing. Never address the student. Never '
        'write advice, encouragement, or commentary.',
      ),
    );
  }

  /// Call after a Remote Config fetch. Rebuilds the model on change.
  void applyRemoteModelName(String? name) {
    if (name == null || name.isEmpty || name == modelName) return;
    modelName = name;
    _model = null;
    debugPrint('[ContentEvaluator] model switched to $name');
  }

  // ── Entry point ──────────────────────────────────────────────────────────

  /// Evaluates the current on-screen content against [blockGoal].
  ///
  /// [blockGoal] is the student's own label for the active schedule block
  /// ("Philippine History", "Calculus review"). Returns
  /// [ContentVerdict.none] whenever there is nothing trustworthy to say —
  /// which the engine must treat as "no override", not as "off-track".
  Future<ContentVerdict> evaluate({
    required ContentSignal signal,
    required String blockGoal,
  }) async {
    if (!signal.isWorthEvaluating) return ContentVerdict.none();
    if (blockGoal.trim().isEmpty) return ContentVerdict.none();

    // Same content as last time — reuse rather than re-spend.
    final cached = _lastVerdict;
    if (cached != null &&
        cached.titleHash == signal.titleHash &&
        _lastGoal == blockGoal) {
      return cached;
    }

    final started = DateTime.now();
    var title = '';

    try {
      title = await SystemBridge.instance.readTitleForEvaluation();
      if (title.isEmpty) return ContentVerdict.none();

      if (signal.packageName == 'com.android.chrome') {
        title = ContentFallback.sanitiseIfUrl(title);
      }

      if (ContentFallback.isNoise(title)) {
        // Chrome or a mid-transition frame handed us a UI label. Native should
        // have caught it; this is the second net.
        return ContentVerdict.none();
      }

      ContentVerdict verdict;

      if (cloudEnabled && _underDailyCap() && !_geminiBackingOff) {
        verdict =
            await _evaluateWithGemini(
              title: title,
              blockGoal: blockGoal,
              titleHash: signal.titleHash,
              started: started,
            ) ??
            _localVerdict(
              title,
              blockGoal,
              signal.titleHash,
              started,
              signal.surface,
            );
      } else {
        verdict = _localVerdict(
          title,
          blockGoal,
          signal.titleHash,
          started,
          signal.surface,
        );
      }

      // GRAY-01 - stamp the package the title came from. MLService needs it
      // to know whether this verdict describes the app whose seconds it is
      // bucketing; without it a Chrome verdict could be applied to YouTube.
      verdict = verdict.withPackage(signal.packageName);

      _lastVerdict = verdict.isActionable ? verdict : null;
      _lastGoal = verdict.isActionable ? blockGoal : '';
      return verdict;
    } catch (e) {
      // Any unexpected failure degrades to local rather than surfacing.
      debugPrint('[ContentEvaluator] evaluate failed: $e');
      return _localVerdict(
        title,
        blockGoal,
        signal.titleHash,
        started,
        signal.surface,
      );
    } finally {
      // Tier-0: drop the reference before leaving scope. Dart will not zero the
      // backing store, but nothing in this process holds a path to it after
      // this line, and nothing ever wrote it anywhere durable.
      title = '';
    }
  }

  // ── Cloud path ───────────────────────────────────────────────────────────

  /// Returns null on timeout, network error, cap, or malformed output — the
  /// caller then takes the local path. Never throws.
  Future<ContentVerdict?> _evaluateWithGemini({
    required String title,
    required String blockGoal,
    required int titleHash,
    required DateTime started,
  }) async {
    try {
      final model = _ensureModel();
      _noteCall();

      // Single-turn, stateless. No user ID, no device ID, no session history,
      // no prior titles — exactly what Ch.3 §3.7 claims is transmitted.
      final prompt =
          'Study goal: "$blockGoal"\n'
          'On-screen title or site: "$title"\n'
          'Does this content serve the study goal?';

      final response = await model
          .generateContent([Content.text(prompt)])
          .timeout(kTimeout);

      final raw = response.text;
      if (raw == null || raw.isEmpty) return null;

      final decoded = jsonDecode(raw);
      if (decoded is! Map) return null;

      final related = decoded['related'];
      final category = decoded['category'];
      final confidence = decoded['confidence'];

      if (related is! bool || category is! String || confidence is! num) {
        return null;
      }

      // The model is allowed to say it cannot tell. Treat that as no signal
      // rather than as a negative verdict.
      if (category == 'unclear') return ContentVerdict.none();

      return ContentVerdict(
        related: related,
        category: category,
        confidence: confidence.toDouble().clamp(0.0, 1.0),
        reason: (decoded['reason'] as String?) ?? '',
        source: VerdictSource.gemini,
        latencyMs: DateTime.now().difference(started).inMilliseconds,
        titleHash: titleHash,
      );
    } on TimeoutException {
      _noteGeminiFailure('timeout at ${kTimeout.inMilliseconds}ms');
      return null;
    } catch (e) {
      _noteGeminiFailure('error: $e');
      return null;
    }
  }

  // ── Local path ───────────────────────────────────────────────────────────

  ContentVerdict _localVerdict(
    String title,
    String blockGoal,
    int titleHash,
    DateTime started, [
    YtSurface surface = YtSurface.unknown,
  ]) {
    if (title.isEmpty) return ContentVerdict.none();
    return ContentFallback.classify(
      title: title,
      blockGoal: blockGoal,
      titleHash: titleHash,
      latencyMs: DateTime.now().difference(started).inMilliseconds,
      surface: surface, // MIRI-DEFENSE-B2 - short-form rule
    );
  }

  // ── Quota ────────────────────────────────────────────────────────────────

  bool _underDailyCap() {
    _rollDayIfNeeded();
    return _callsToday < kDailyCallCap;
  }

  void _noteCall() {
    _rollDayIfNeeded();
    _callsToday++;
  }

  void _rollDayIfNeeded() {
    final now = DateTime.now();
    final key = '${now.year}-${now.month}-${now.day}';
    if (key != _callDayKey) {
      _callDayKey = key;
      _callsToday = 0;
    }
  }

  void _noteGeminiFailure(String reason) {
    _lastGeminiFailureAt = DateTime.now();
    if (kDebugMode) {
      debugPrint('[ContentEvaluator] Gemini failure: $reason');
    }
  }

  /// For the AI Decision Trail card.
  int get callsToday {
    _rollDayIfNeeded();
    return _callsToday;
  }

  /// Called when the student switches off Cloud AI Context, or on opt-out.
  void reset() {
    _lastVerdict = null;
    _model = null;
  }
}

