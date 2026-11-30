<#
MIRI Phase 3 Patch Script -- content-aware override goes live
================================================================
Run from the repo root (C:\Users\Charmagne\ecm).

Root cause this fixes: MIRI-CTX-04/05 (native title extraction + the
Gemini/local ContentEvaluator) work end-to-end and are already producing real
verdicts -- but nothing consumed them. MiriStateEngine.contentAwareOverride()
was a disabled placeholder (MIRI-CTX-03) left over from before the panel
required content-awareness at defense. This was Phase 3: wire the verdict in.

Approved design (confirmed 2026-08-18):
  - Override strength: CONSERVATIVE. Content alone only ever lifts a drift
    verdict (At-Risk / Distracted) to Shallow Work. It never claims Deep Work
    from content alone, and never touches a class that is already Deep Work
    or Shallow Work -- a good reading is never downgraded.
  - Scope: INSIDE a scheduled cognitive block only. Outside one, MIRI stays
    informational regardless of class (unchanged, existing behaviour), so the
    override intentionally does nothing there.

Covers:
  - lib/services/miri_state_engine.dart
      * kContentAwareOverridesEnabled -> true
      * contentAwareOverride() rewritten to consume a real ContentVerdict
        (related / category / confidence) instead of the fake debugContentHint
        keyword lookup
      * resolveOverride() / synthesize() threaded with contentVerdict +
        inCognitiveBlock so the override actually receives them
  - lib/providers/focus_synthesis_providers.dart
      * new contentVerdictProvider -- watches contentSignalProvider, calls
        ContentEvaluator.evaluate() with the REAL current block's goal
        (not the hardcoded "Philippine History review" from the debug
        harness), exposes ContentVerdict? the same way ambientSignalProvider
        exposes idle data
      * wired into the existing synthesize() call site

Does NOT touch:
  - main.dart's debug harness (still fine as an independent, kDebugMode-only
    log line -- ContentEvaluator's own titleHash cache means it won't double
    -spend the Gemini daily cap against the new provider)
  - the EMOTION DERIVATION table / severity ordering / esp32Index / colours
  - anything under android/ or the firmware

Same verification discipline as the previous script: every patch counts its
regex matches first and refuses to apply on 0 or >1 matches rather than
guessing.
#>

$ErrorActionPreference = 'Stop'
$root = Get-Location
$patchesApplied = 0
$patchesFailed = @()

function Write-Utf8NoBom {
    param([string]$Path, [string]$Content)
    $enc = New-Object System.Text.UTF8Encoding($false)
    [System.IO.File]::WriteAllText($Path, $Content, $enc)
}

function Apply-RegexPatch {
    param(
        [string]$RelPath,
        [string]$Label,
        [string]$Pattern,
        [string]$Replacement
    )
    $path = Join-Path $root $RelPath
    if (-not (Test-Path $path)) {
        Write-Host "  [SKIP] $Label -- file not found: $RelPath" -ForegroundColor Yellow
        $script:patchesFailed += "$Label (file not found: $RelPath)"
        return
    }
    $content = [System.IO.File]::ReadAllText($path)

    $re = New-Object System.Text.RegularExpressions.Regex(
        $Pattern,
        [System.Text.RegularExpressions.RegexOptions]::Singleline
    )
    $matches = $re.Matches($content)

    if ($matches.Count -eq 0) {
        Write-Host "  [FAIL] $Label -- pattern not found (0 matches). File may already be patched, or has diverged. Skipping." -ForegroundColor Red
        $script:patchesFailed += "$Label (0 matches in $RelPath)"
        return
    }
    if ($matches.Count -gt 1) {
        Write-Host "  [FAIL] $Label -- pattern matched $($matches.Count) times, expected exactly 1. Not safe to auto-apply. Skipping." -ForegroundColor Red
        $script:patchesFailed += "$Label ($($matches.Count) matches in $RelPath)"
        return
    }

    $safeReplacement = $Replacement.Replace('$', '$$')
    $newContent = $re.Replace($content, $safeReplacement)
    Write-Utf8NoBom -Path $path -Content $newContent
    Write-Host "  [OK]   $Label" -ForegroundColor Green
    $script:patchesApplied++
}

Write-Host ""
Write-Host "=== MIRI Phase 3: Content-Aware Override Goes Live ===" -ForegroundColor Cyan
Write-Host ""

# -----------------------------------------------------------------------------
# lib/services/miri_state_engine.dart
# -----------------------------------------------------------------------------
Write-Host "[1] miri_state_engine.dart"

Apply-RegexPatch `
    -RelPath 'lib\services\miri_state_engine.dart' `
    -Label 'Add content_models.dart import' `
    -Pattern "import 'ml_service\.dart'; // MiriFocusClass, FocusSnapshot, FocusState" `
    -Replacement @'
import 'content_models.dart'; // ContentVerdict, VerdictSource
import 'ml_service.dart'; // MiriFocusClass, FocusSnapshot, FocusState
'@

Apply-RegexPatch `
    -RelPath 'lib\services\miri_state_engine.dart' `
    -Label 'Fix stale HeuristicOverride.contentAware doc comment' `
    -Pattern "  /// Reserved for MIRI-CTX-03\. Never emitted while the feature flag is off\." `
    -Replacement "  /// MIRI-CTX-06: emitted when contentAwareOverride() fires -- see that method." 

Apply-RegexPatch `
    -RelPath 'lib\services\miri_state_engine.dart' `
    -Label 'synthesize() signature -- add contentVerdict param' `
    -Pattern "required List<AlignmentRecord> history,\r?\n    AmbientSignal\? ambient,\r?\n    DateTime\? now," `
    -Replacement @'
required List<AlignmentRecord> history,
    AmbientSignal? ambient,
    ContentVerdict? contentVerdict,
    DateTime? now,
'@

Apply-RegexPatch `
    -RelPath 'lib\services\miri_state_engine.dart' `
    -Label 'synthesize() body -- pass contentVerdict + inCognitiveBlock to resolveOverride' `
    -Pattern "final override = resolveOverride\(snapshot: snapshot, ambient: ambient\);" `
    -Replacement @'
final override = resolveOverride(
      snapshot: snapshot,
      ambient: ambient,
      contentVerdict: contentVerdict,
      inCognitiveBlock: inCognitiveBlock,
    );
'@

Apply-RegexPatch `
    -RelPath 'lib\services\miri_state_engine.dart' `
    -Label 'resolveOverride() signature + contentAware call site' `
    -Pattern "HeuristicVerdict resolveOverride\(\{.*?if \(contentAware\.isActive\) return contentAware;" `
    -Replacement @'
HeuristicVerdict resolveOverride({
    required FocusSnapshot snapshot,
    AmbientSignal? ambient,
    ContentVerdict? contentVerdict,
    bool inCognitiveBlock = false,
  }) {
    // MIRI-CTX-06 content-aware pass gets first refusal, then the idle rules.
    final contentAware = contentAwareOverride(
      snapshot,
      contentVerdict,
      inCognitiveBlock: inCognitiveBlock,
    );
    if (contentAware.isActive) return contentAware;
'@

Apply-RegexPatch `
    -RelPath 'lib\services\miri_state_engine.dart' `
    -Label 'Replace MIRI-CTX-03 stub with the live MIRI-CTX-06 implementation' `
    -Pattern "  // ----------------------------------------------------------------------\r?\n  // MIRI-CTX-03 - CONTENT-AWARE OVERRIDE \(PLACEHOLDER, DISABLED BY DESIGN\)(?s).*?  \}\r?\n\r?\n  // -----------------------------------------------------------------------\r?\n  // EMOTION DERIVATION" `
    -Replacement @'
  // ----------------------------------------------------------------------
  // MIRI-CTX-06 -- CONTENT-AWARE OVERRIDE (LIVE)
  // ----------------------------------------------------------------------
  //
  // MIRI-CTX-03 (this replaces) argued content reading crossed the
  // ethics/consent scope of the study and shipped this as a disabled
  // placeholder. The panel overruled that at defense: the AI must visibly
  // react to what is actually on screen, not just which package is in the
  // foreground. Phase 2 (native title extraction + the Gemini/local
  // evaluator in content_evaluator.dart) was built in response; this is
  // Phase 3, wiring that verdict in here.
  //
  // Deliberately conservative, per the team decision on scope:
  //   * Only runs inside a scheduled cognitive block. Outside one MIRI stays
  //     informational regardless of class (see EMOTION DERIVATION below), so
  //     there is nothing for this override to usefully change there.
  //   * Only ever LIFTS a drift verdict (At-Risk / Distracted) to Shallow
  //     Work. It never claims Deep Work from content alone -- Deep Work still
  //     requires the model's own behavioural signal -- and it never touches
  //     a class that is already Deep Work or Shallow Work, so a good reading
  //     is never downgraded by a shaky content read.
  //   * Only fires on an ACTIONABLE verdict (confidence >= 0.60, see
  //     ContentVerdict.isActionable) that is [related] AND categorised
  //     academic or reference. Entertainment/social/unclear content is left
  //     for the model to judge on its own -- this override corrects false
  //     negatives (studying content the ML class mis-reads as drift via its
  //     app-category features), never manufactures a positive.
  static const bool kContentAwareOverridesEnabled = true;

  HeuristicVerdict contentAwareOverride(
    FocusSnapshot snapshot,
    ContentVerdict? verdict, {
    required bool inCognitiveBlock,
  }) {
    if (!kContentAwareOverridesEnabled) return HeuristicVerdict.none;
    if (!inCognitiveBlock) return HeuristicVerdict.none;
    if (verdict == null || !verdict.isActionable || !verdict.related) {
      return HeuristicVerdict.none;
    }
    if (verdict.category != 'academic' && verdict.category != 'reference') {
      return HeuristicVerdict.none;
    }

    final current = snapshot.focusClass;
    if (current == null) return HeuristicVerdict.none;
    if (current == MiriFocusClass.deepWork ||
        current == MiriFocusClass.shallowWork) {
      return HeuristicVerdict.none;
    }

    return HeuristicVerdict(
      classOverride: MiriFocusClass.shallowWork,
      kind: HeuristicOverride.contentAware,
      reason:
          'Content-aware override: on-screen content judged '
          '"${verdict.category}" and related to the current block '
          '(confidence ${(verdict.confidence * 100).round()}%, source '
          '${verdict.source.name}). Model said ${current.label} -> Shallow '
          'Work. Conservative: content alone never claims Deep Work, and '
          'never overrides an already-good reading.',
    );
  }

  // -----------------------------------------------------------------------
  // EMOTION DERIVATION
'@

# -----------------------------------------------------------------------------
# lib/providers/focus_synthesis_providers.dart
# -----------------------------------------------------------------------------
Write-Host ""
Write-Host "[2] focus_synthesis_providers.dart"

Apply-RegexPatch `
    -RelPath 'lib\providers\focus_synthesis_providers.dart' `
    -Label 'Add imports + new contentVerdictProvider' `
    -Pattern "import 'providers\.dart'; // mlServiceProvider, authStateProvider,\r?\n//   currentScheduleBlockProvider, chronotypeProvider, recentRecordsProvider" `
    -Replacement @'
import '../services/content_evaluator.dart'; // ContentEvaluator
import '../services/content_models.dart'; // ContentVerdict
import '../providers/content_providers.dart'; // contentSignalProvider
import 'providers.dart'; // mlServiceProvider, authStateProvider,
//   currentScheduleBlockProvider, chronotypeProvider, recentRecordsProvider

// =============================================================================
// contentVerdictProvider (MIRI-CTX-06) - live content-aware verdict, feeding
// MiriStateEngine.contentAwareOverride() the same way ambientSignalProvider
// feeds the idle heuristic. Null whenever there is nothing actionable to say
// -- resolveOverride already treats null as "no override".
//
// Uses the REAL current schedule block's goal (ScheduleBlock.displayLabel),
// not a hardcoded string -- this is the production caller ContentEvaluator
// was missing; main.dart's debug harness is a separate, independent log line.
// =============================================================================
final contentVerdictProvider = StreamProvider<ContentVerdict?>((ref) {
  final controller = StreamController<ContentVerdict?>();
  var closed = false;

  Future<void> refresh() async {
    if (closed) return;
    final signal = ref.read(contentSignalProvider).valueOrNull;
    if (signal == null || !signal.worthEvaluating) {
      if (!closed) controller.add(null);
      return;
    }
    final goal = ref.read(currentScheduleBlockProvider)?.displayLabel ?? '';
    if (goal.isEmpty) {
      if (!closed) controller.add(null);
      return;
    }
    final verdict = await ContentEvaluator.instance.evaluate(
      signal: signal.toContentSignal(),
      blockGoal: goal,
    );
    if (!closed) controller.add(verdict.isActionable ? verdict : null);
  }

  refresh();
  final timer = Timer.periodic(const Duration(seconds: 5), (_) => refresh());

  ref.onDispose(() {
    closed = true;
    timer.cancel();
    controller.close();
  });

  return controller.stream;
});
'@

Apply-RegexPatch `
    -RelPath 'lib\providers\focus_synthesis_providers.dart' `
    -Label 'Wire contentVerdictProvider into the synthesize() call site' `
    -Pattern "ambient: ref\.watch\(ambientSignalProvider\),\r?\n    isHeldVerdict: isHeld,\r?\n  \);\r?\n\}\);" `
    -Replacement @'
ambient: ref.watch(ambientSignalProvider),
    contentVerdict: ref.watch(contentVerdictProvider).valueOrNull,
    isHeldVerdict: isHeld,
  );
});
'@

# -----------------------------------------------------------------------------
Write-Host ""
Write-Host "=== Done: $patchesApplied patch(es) applied, $($patchesFailed.Count) failed/skipped ===" -ForegroundColor Cyan
if ($patchesFailed.Count -gt 0) {
    Write-Host ""
    Write-Host "Failed/skipped patches (review manually):" -ForegroundColor Yellow
    foreach ($f in $patchesFailed) { Write-Host "  - $f" -ForegroundColor Yellow }
}
Write-Host ""
Write-Host "Next steps:" -ForegroundColor Cyan
Write-Host "  1. git diff --stat"
Write-Host "  2. flutter analyze"
Write-Host "  3. Check test/miri_state_engine_test.dart / hysteresis_test.dart /"
Write-Host "     contracts_and_patterns_test.dart -- any test calling"
Write-Host "     resolveOverride() or synthesize() positionally instead of with"
Write-Host "     named args will need contentVerdict/inCognitiveBlock added."
Write-Host "  4. flutter pub get && flutter run"
Write-Host "  5. Live test: start a Deep Work block, open a real lecture on"
Write-Host "     YouTube, wait for a live [CTX] verdict line in logcat, and"
Write-Host "     confirm the buddy face lifts to Shallow Work (not Distracted)"
Write-Host "     once Cloud AI Context is on and the verdict is academic/"
Write-Host "     reference with confidence >= 60%%."
Write-Host "  6. Confirm entertainment content (Shorts, gaming) during the same"
Write-Host "     block is left alone -- the override should NOT fire for it,"
Write-Host "     so Distracted/At-Risk should still show as before."
Write-Host "  7. Confirm the override does nothing OUTSIDE a scheduled cognitive"
Write-Host "     block (by design)."
Write-Host ""
