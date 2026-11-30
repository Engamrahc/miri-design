<#
Fixes two compile errors from the last two patch runs:

  1. app_inventory_screen.dart -- my earlier "unused import" removal was
     wrong. SystemBridge.instance.getContentPackages()/.setContentPackages()
     are a Dart EXTENSION (SystemBridgeContent on SystemBridge) declared in
     system_bridge_content.dart. Extension methods need their declaring file
     imported even though the call site looks like a plain instance method.
     Restoring the import.

  2. focus_synthesis_providers.dart -- the accidental double-run duplicated
     the 3 new imports and the entire contentVerdictProvider block. This
     script's old_str is the EXACT text from the file Edrian pasted, verified
     as a single match before writing anything.

Same safety discipline as before: counts matches first, refuses to touch
anything on 0 or >1 matches.
#>

$ErrorActionPreference = 'Stop'
$root = Get-Location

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
        return
    }
    $content = [System.IO.File]::ReadAllText($path)
    $re = New-Object System.Text.RegularExpressions.Regex(
        $Pattern,
        [System.Text.RegularExpressions.RegexOptions]::Singleline
    )
    $matches = $re.Matches($content)

    if ($matches.Count -eq 0) {
        Write-Host "  [FAIL] $Label -- pattern not found (0 matches). Already fixed, or file has diverged. Skipping." -ForegroundColor Red
        return
    }
    if ($matches.Count -gt 1) {
        Write-Host "  [FAIL] $Label -- pattern matched $($matches.Count) times, expected exactly 1. Not safe to auto-apply. Skipping." -ForegroundColor Red
        return
    }

    $safeReplacement = $Replacement.Replace('$', '$$')
    $newContent = $re.Replace($content, $safeReplacement)
    Write-Utf8NoBom -Path $path -Content $newContent
    Write-Host "  [OK]   $Label" -ForegroundColor Green
}

Write-Host ""
Write-Host "=== Fixing the two compile errors ===" -ForegroundColor Cyan
Write-Host ""

# -----------------------------------------------------------------------------
# Fix 1: restore the system_bridge_content.dart import
# -----------------------------------------------------------------------------
Write-Host "[1] app_inventory_screen.dart -- restore system_bridge_content.dart import"

Apply-RegexPatch `
    -RelPath 'lib\screens\onboarding\app_inventory_screen.dart' `
    -Label 'Restore the extension-method import' `
    -Pattern "import '\.\./\.\./services/system_bridge\.dart';\r?\n" `
    -Replacement @'
import '../../services/system_bridge.dart';
import '../../services/system_bridge_content.dart'; // SystemBridgeContent extension: getContentPackages/setContentPackages
'@

# -----------------------------------------------------------------------------
# Fix 2: collapse the duplicated imports + provider block
# -----------------------------------------------------------------------------
Write-Host ""
Write-Host "[2] focus_synthesis_providers.dart -- collapse duplicate contentVerdictProvider"

Apply-RegexPatch `
    -RelPath 'lib\providers\focus_synthesis_providers.dart' `
    -Label 'Remove duplicate imports + duplicate provider block (keep one clean copy)' `
    -Pattern "import '\.\./services/content_evaluator\.dart'; // ContentEvaluator\r?\nimport '\.\./services/content_models\.dart'; // ContentVerdict\r?\nimport '\.\./providers/content_providers\.dart'; // contentSignalProvider\r?\nimport '\.\./services/content_evaluator\.dart'; // ContentEvaluator\r?\nimport '\.\./services/content_models\.dart'; // ContentVerdict\r?\nimport '\.\./providers/content_providers\.dart'; // contentSignalProvider\r?\nimport 'providers\.dart'; // mlServiceProvider, authStateProvider,\r?\n//   currentScheduleBlockProvider, chronotypeProvider, recentRecordsProvider\r?\n\r?\n// =============================================================================\r?\n// contentVerdictProvider \(MIRI-CTX-06\).*?return controller\.stream;\r?\n\}\);\r?\n\r?\n// =============================================================================\r?\n// contentVerdictProvider \(MIRI-CTX-06\).*?return controller\.stream;\r?\n\}\);" `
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

Write-Host ""
Write-Host "=== Done ===" -ForegroundColor Cyan
Write-Host ""
Write-Host "Next: flutter analyze  -- should be clean now (both errors gone)."
Write-Host "Then: flutter pub get && flutter run  -- this is the FIRST real build"
Write-Host "with MIRI-CTX-06 actually compiled in, since the last two attempts"
Write-Host "never got past the compile errors."
Write-Host ""
Write-Host "For the calculus test specifically:"
Write-Host "  1. Confirm 'Let MIRI read titles' is ON for YouTube in the app"
Write-Host "     inventory / settings screen (this is what getContentPackages/"
Write-Host "     setContentPackages control -- the bug above may have meant this"
Write-Host "     toggle silently failed to persist before now)."
Write-Host "  2. Confirm Cloud AI Context is ON in Settings."
Write-Host "  3. Start a Deep Work block, open the calculus video, wait ~5-10s"
Write-Host "     for a live [CTX] verdict line, then check the buddy face."
Write-Host "  4. If it is STILL Distracted at that point, the next thing to"
Write-Host "     check is what category Gemini actually returned -- paste the"
Write-Host "     '[ContentEvaluator]' or '[CTX] verdict ->' logcat line and"
Write-Host "     I will trace it from there."
Write-Host ""
