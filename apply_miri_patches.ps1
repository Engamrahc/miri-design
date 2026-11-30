<#
MIRI Pre-Flight Patch Script
============================
Run from the repo root (C:\Users\Charmagne\ecm).

Covers:
  3. analytics_tab.dart      - type-safe _recordTime (was a dynamic field probe)
  4. miri_face.dart          - fix backwards header comment table (CODE untouched -
                                esp32Index/color values were already correct)
  4. MiriFaceView.kt         - fix backwards header comment table (CODE untouched)
  5. content_signal.dart     - add toContentSignal() converter for ContentEvaluator
  5. main.dart                - re-enable the debug harness's evaluate() call
  7. content_signal.dart     - stale-package fix (_movedOn / hasCurrentTitle / displayPackage)
  7. content_context_card.dart - use hasCurrentTitle / displayPackage instead of raw fields
  8. app_inventory_screen.dart - remove unused import

Does NOT touch:
  - esp32Index or color VALUES in miri_face.dart (verified correct against BuddyEmotion)
  - colorHex or geometry VALUES in MiriFaceView.kt (same reason)
  - any firmware / .ino file
  - MiriContentExtractor.kt (the stale-package fix reuses the existing skipPackage
    field instead of adding new native plumbing)

Each patch verifies it finds exactly ONE match before writing. If a count comes back
0 or >1 the script stops and tells you which patch failed and why, rather than
silently corrupting the file. Safe to re-run after fixing a report (it just wants
a git status/diff review before you re-run it).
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
        [string]$Pattern,     # regex, singleline mode applied automatically
        [string]$Replacement  # literal replacement text (NOT a regex replacement string -
                               # backslashes/dollar signs in $Replacement are escaped for you)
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
        Write-Host "  [FAIL] $Label -- pattern not found (0 matches). File may already be patched, or has diverged from what this script expects. Skipping." -ForegroundColor Red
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
Write-Host "=== MIRI Pre-Flight Patches ===" -ForegroundColor Cyan
Write-Host ""

# -----------------------------------------------------------------------------
# 3. lib/screens/tabs/analytics_tab.dart -- type-safe _recordTime
# -----------------------------------------------------------------------------
Write-Host "[3] analytics_tab.dart - type-safe _recordTime"

Apply-RegexPatch `
    -RelPath 'lib\screens\tabs\analytics_tab.dart' `
    -Label 'Replace dynamic-probe _recordTime with typed accessor' `
    -Pattern "This uses a dynamic read so the file compiles whatever your model calls it\.(?s).*?class _ReflectAnalytics \{" `
    -Replacement @'
Fixed: AlignmentRecord's timestamp field is `recordedAt` (see
/// lib/models/alignment_record.dart). Direct, type-safe accessor now -- a
/// rename shows up as a compile error here, not as a silent "not enough
/// data" on the Reflect tab forever.
DateTime? _recordTime(AlignmentRecord r) => r.recordedAt;

class _ReflectAnalytics {
'@

# -----------------------------------------------------------------------------
# 4. lib/core/miri_face.dart -- fix backwards header comment (code untouched)
# -----------------------------------------------------------------------------
Write-Host ""
Write-Host "[4] miri_face.dart - correct the backwards header comment table"

Apply-RegexPatch `
    -RelPath 'lib\core\miri_face.dart' `
    -Label 'Fix miri_face.dart header table (distracted/atRisk were swapped in the comment only)' `
    -Pattern "Now there are four states, one per ML class, and every surface reads them(?s).*?import 'package:flutter/material\.dart';" `
    -Replacement @'
Now there are four states, one per ML class, and every surface reads them
/// from here:
///
///   esp32Index  state          class          colour   face
///   0           deepWork       Deep Work      green    arc eyes, smile
///   1           shallowWork    Shallow Work   cyan     dot eyes, flat mouth
///   3           atRisk         At-Risk        amber    dot eyes, frown
///   4           distracted     Distracted     red      wide eyes, open mouth
///
/// MIRI-FACE-02: this table previously listed distracted=amber/2 and
/// atRisk=red/3. That never matched esp32Index or color below. Verified
/// against BuddyEmotion in miri_state_engine.dart (distracted == old alert,
/// red, "strongest intervention"; atRisk == old concerned, amber) and
/// against the equivalence already coded in fromLabel() below. The CODE was
/// correct; only this table was backwards -- do not "fix" esp32Index or
/// color to match the old table, they already match BuddyEmotion.
///
/// esp32Index is the wire contract with the ESP32. Changing IT means
/// reflashing firmware -- coordinate with Jhon before touching those
/// numbers.

import 'package:flutter/material.dart';
'@

Apply-RegexPatch `
    -RelPath 'lib\core\miri_face.dart' `
    -Label 'Annotate miri_face.dart color getter (values unchanged)' `
    -Pattern "  Color get color => switch \(this\) \{\r?\n    MiriFace\.deepWork => const Color\(0xFF16A34A\),\r?\n    MiriFace\.shallowWork => const Color\(0xFF0891B2\),\r?\n    MiriFace\.distracted => const Color\(0xFFDC2626\),\r?\n    MiriFace\.atRisk => const Color\(0xFFD97706\),\r?\n  \};" `
    -Replacement @'
  // Colours follow BuddyEmotion severity, not enum declaration order:
  // distracted == old alert (red, strongest intervention); atRisk == old
  // concerned (amber). See the header note above before "fixing" this.
  Color get color => switch (this) {
    MiriFace.deepWork => const Color(0xFF16A34A), // green
    MiriFace.shallowWork => const Color(0xFF0891B2), // cyan
    MiriFace.distracted => const Color(0xFFDC2626), // red (was BuddyEmotion.alert)
    MiriFace.atRisk => const Color(0xFFD97706), // amber (was BuddyEmotion.concerned)
  };
'@

# -----------------------------------------------------------------------------
# 4. MiriFaceView.kt -- fix backwards header comment (code untouched)
# -----------------------------------------------------------------------------
Write-Host ""
Write-Host "[4] MiriFaceView.kt - correct the backwards header comment table"

Apply-RegexPatch `
    -RelPath 'android\app\src\main\kotlin\ph\edu\uc\miri\MiriFaceView.kt' `
    -Label 'Fix MiriFaceView.kt header table + clarify local index vs ESP32 wire index' `
    -Pattern "THE FOUR STATES(?s).*?class MiriFaceView\(context: Context\) : View\(context\) \{" `
    -Replacement @'
THE FOUR STATES
 * One state per ML class. No sixth "idle" or "neutral" -- if the model has
 * four outputs, the companion has four faces, and the ESP32 gets four
 * indices.
 *
 *   local#  state          colour   face
 *   0       DEEP_WORK      green    arc (happy) eyes, smile
 *   1       SHALLOW_WORK   cyan     dot eyes, flat mouth
 *   2       DISTRACTED     red      wide eyes, open mouth
 *   3       AT_RISK        amber    dot eyes, frown
 *
 * MIRI-FACE-02: this table used to list DISTRACTED as amber/dot-eyes-frown
 * and AT_RISK as red/wide-eyes-open-mouth. That matched neither the
 * colorHex values nor the geometry branches below. Verified against
 * BuddyEmotion and MiriFace.esp32Index in miri_face.dart before touching
 * anything: DISTRACTED == old alert (red, strongest intervention), AT_RISK
 * == old concerned (amber). The code was correct; only this table was
 * backwards.
 *
 * NOTE: the `index` field on State below is a LOCAL draw index for this
 * view only -- it is NOT the ESP32 wire byte (nothing here ever reads it).
 * The real wire contract is MiriFace.esp32Index in Dart (0-5, sent over
 * BLE); keep the two mappings in step by MEANING (same state = same
 * colour/severity), not by number.
 *
 * Keep this enum, MiriFace in miri_face.dart, and the ESP32 firmware in
 * step.
 */
class MiriFaceView(context: Context) : View(context) {
'@

# -----------------------------------------------------------------------------
# 5 & 7. lib/models/content_signal.dart
#   5: add toContentSignal() converter so ContentEvaluator.evaluate() can be
#      wired to the harness (and later, production) without a second native read.
#   7: stale-package fix -- reuses the EXISTING skipPackage field (set on every
#      single onWindowSignal call, success or skip) instead of adding new
#      native plumbing. No changes to MiriContentExtractor.kt required.
# -----------------------------------------------------------------------------
Write-Host ""
Write-Host "[5,7] content_signal.dart - toContentSignal() converter + stale-package fix"

Apply-RegexPatch `
    -RelPath 'lib\models\content_signal.dart' `
    -Label 'Add content_models.dart import' `
    -Pattern "import 'package:flutter/foundation\.dart';" `
    -Replacement @'
import 'package:flutter/foundation.dart';

import '../services/content_models.dart' as models;
'@

Apply-RegexPatch `
    -RelPath 'lib\models\content_signal.dart' `
    -Label 'Add _movedOn / hasCurrentTitle / displayPackage, gate health + worthEvaluating on them' `
    -Pattern "bool get worthEvaluating =>(?s).*?(?=  /// One short line\. This is what goes on screen when there is no title\.)" `
    -Replacement @'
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

'@

Apply-RegexPatch `
    -RelPath 'lib\models\content_signal.dart' `
    -Label 'debugLine uses displayPackage + add toContentSignal() converter' `
    -Pattern "String get debugLine =>(?s).*?(?=  @override\r?\n  bool operator ==)" `
    -Replacement @'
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

'@

# -----------------------------------------------------------------------------
# 7. lib/core/widgets/content_context_card.dart -- consume the fields above
# -----------------------------------------------------------------------------
Write-Host ""
Write-Host "[7] content_context_card.dart - use hasCurrentTitle / displayPackage"

Apply-RegexPatch `
    -RelPath 'lib\core\widgets\content_context_card.dart' `
    -Label 'ContentContextRow headline computation' `
    -Pattern "final headline = signal\.title\.isNotEmpty \? signal\.title : signal\.statusLine;" `
    -Replacement "final headline = signal.hasCurrentTitle ? signal.title : signal.statusLine;"

Apply-RegexPatch `
    -RelPath 'lib\core\widgets\content_context_card.dart' `
    -Label 'ContentContextRow text style + trailing status line' `
    -Pattern "Text\(\r?\n                  headline,\r?\n                  maxLines: 2,\r?\n                  overflow: TextOverflow\.ellipsis,\r?\n                  style: Theme\.of\(context\)\.textTheme\.bodyMedium\?\.copyWith\(\r?\n                    fontWeight: signal\.title\.isNotEmpty\r?\n                        \? FontWeight\.w600\r?\n                        : FontWeight\.w400,\r?\n                    fontStyle: signal\.title\.isNotEmpty\r?\n                        \? FontStyle\.normal\r?\n                        : FontStyle\.italic,\r?\n                  \),\r?\n                \),\r?\n                if \(signal\.title\.isNotEmpty\)" `
    -Replacement @'
Text(
                  headline,
                  maxLines: 2,
                  overflow: TextOverflow.ellipsis,
                  style: Theme.of(context).textTheme.bodyMedium?.copyWith(
                    fontWeight: signal.hasCurrentTitle
                        ? FontWeight.w600
                        : FontWeight.w400,
                    fontStyle: signal.hasCurrentTitle
                        ? FontStyle.normal
                        : FontStyle.italic,
                  ),
                ),
                if (signal.hasCurrentTitle)
'@

Apply-RegexPatch `
    -RelPath 'lib\core\widgets\content_context_card.dart' `
    -Label 'ContentContextCard title block + app pill' `
    -Pattern "if \(signal\.title\.isNotEmpty\) \.\.\.\[(?s).*?MiriContentSignal\.appLabel\(signal\.packageName\)," `
    -Replacement @'
if (signal.hasCurrentTitle) ...[
              Text(
                signal.title,
                style: theme.textTheme.titleMedium?.copyWith(
                  fontWeight: FontWeight.w600,
                  height: 1.25,
                ),
              ),
              const SizedBox(height: 6),
              Wrap(
                spacing: 6,
                runSpacing: 6,
                children: [
                  _Pill(
                    label: MiriContentSignal.appLabel(signal.displayPackage),
'@

# -----------------------------------------------------------------------------
# 5. lib/main.dart -- re-enable the debug harness's evaluate() call
# -----------------------------------------------------------------------------
Write-Host ""
Write-Host "[5] main.dart - re-enable ContentEvaluator.evaluate() in the debug harness"

Apply-RegexPatch `
    -RelPath 'lib\main.dart' `
    -Label 'Uncomment evaluate() call, use signal.toContentSignal()' `
    -Pattern "if \(!signal\.isWorthEvaluating\) return;(?s).*?\n  \}\);\r?\n\}" `
    -Replacement @'
if (!signal.isWorthEvaluating) return;

    // MIRI-CTX-05: reconciled via MiriContentSignal.toContentSignal() -- one
    // converter, so evaluate() and the UI read off the same native signal.
    final verdict = await ContentEvaluator.instance.evaluate(
      signal: signal.toContentSignal(),
      blockGoal: 'Philippine History review',
    );
    debugPrint('[CTX] verdict -> ${verdict.trailLine}');
  });
}
'@

# -----------------------------------------------------------------------------
# 8. lib/screens/onboarding/app_inventory_screen.dart -- unused import
# -----------------------------------------------------------------------------
Write-Host ""
Write-Host "[8] app_inventory_screen.dart - remove unused import"

Apply-RegexPatch `
    -RelPath 'lib\screens\onboarding\app_inventory_screen.dart' `
    -Label 'Remove unused system_bridge_content.dart import' `
    -Pattern "import '\.\./\.\./services/system_bridge_content\.dart';\r?\n" `
    -Replacement ''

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
Write-Host "  1. git diff --stat   (sanity-check which files changed)"
Write-Host "  2. flutter analyze   (should be clean; app_inventory_screen.dart lint gone)"
Write-Host "  3. flutter pub get && flutter run   -- rebuild, confirm no compile errors"
Write-Host "  4. Test 5-8: switch YouTube -> Messenger, confirm the content card now says"
Write-Host "     'Not reading Messenger' instead of holding the old YouTube title."
Write-Host "  5. Watch logcat for '[CTX] verdict ->' lines -- confirms evaluate() is firing."
Write-Host ""
