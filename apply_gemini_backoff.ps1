<#
MIRI Content Evaluator Backoff Patch
=====================================
Run from the repo root (C:\Users\Charmagne\ecm).

Root cause of the "Too many attempts" throttle: ContentEvaluator only cached
SUCCESSFUL verdicts. A failure was never remembered, so every poll retried
Gemini from scratch -- contentVerdictProvider every 5s AND the debug harness
every 15s, hundreds of times in under an hour against a broken App Check
token. That's what tripped Firebase's own abuse guard, and that guard can
take real time to clear regardless of the token now being correctly
registered.

This patch adds a 60-second backoff after any Gemini failure (timeout or
error): once tripped, ContentEvaluator falls straight to the local
classifier and skips retrying Gemini until the window passes. Stops the
storm going forward -- does not un-trip whatever throttle is already in
effect right now, that still needs to clear on its own.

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

function Apply-LiteralPatch {
    param(
        [string]$RelPath,
        [string]$Label,
        [string]$OldStr,
        [string]$NewStr
    )
    $path = Join-Path $root $RelPath
    if (-not (Test-Path $path)) {
        Write-Host "  [SKIP] $Label -- file not found: $RelPath" -ForegroundColor Yellow
        return
    }
    $content = [System.IO.File]::ReadAllText($path)
    $count = ([regex]::Matches($content, [regex]::Escape($OldStr))).Count

    if ($count -eq 0) {
        Write-Host "  [FAIL] $Label -- text not found (0 matches). Already patched, or file has diverged. Skipping." -ForegroundColor Red
        return
    }
    if ($count -gt 1) {
        Write-Host "  [FAIL] $Label -- text found $count times, expected exactly 1. Not safe to auto-apply. Skipping." -ForegroundColor Red
        return
    }

    $idx = $content.IndexOf($OldStr)
    $newContent = $content.Substring(0, $idx) + $NewStr + $content.Substring($idx + $OldStr.Length)
    Write-Utf8NoBom -Path $path -Content $newContent
    Write-Host "  [OK]   $Label" -ForegroundColor Green
}

Write-Host ""
Write-Host "=== ContentEvaluator: back off after a Gemini failure ===" -ForegroundColor Cyan
Write-Host ""

Apply-LiteralPatch `
    -RelPath 'lib\services\content_evaluator.dart' `
    -Label 'Add failure-backoff state' `
    -OldStr @'
  bool cloudEnabled = false;
'@ `
    -NewStr @'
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
'@

Apply-LiteralPatch `
    -RelPath 'lib\services\content_evaluator.dart' `
    -Label 'Gate the cloud branch on the backoff' `
    -OldStr @'
if (cloudEnabled && _underDailyCap()) {
'@ `
    -NewStr @'
if (cloudEnabled && _underDailyCap() && !_geminiBackingOff) {
'@

Apply-LiteralPatch `
    -RelPath 'lib\services\content_evaluator.dart' `
    -Label 'Stamp the failure timestamp on timeout/error' `
    -OldStr @'
} on TimeoutException {
      debugPrint(
        '[ContentEvaluator] gemini timeout at ${kTimeout.inMilliseconds}ms',
      );
      return null;
    } catch (e) {
      debugPrint('[ContentEvaluator] gemini error: $e');
      return null;
    }
'@ `
    -NewStr @'
} on TimeoutException {
      _lastGeminiFailureAt = DateTime.now();
      debugPrint(
        '[ContentEvaluator] gemini timeout at ${kTimeout.inMilliseconds}ms '
        '-- backing off ${kFailureBackoff.inSeconds}s',
      );
      return null;
    } catch (e) {
      _lastGeminiFailureAt = DateTime.now();
      debugPrint(
        '[ContentEvaluator] gemini error: $e '
        '-- backing off ${kFailureBackoff.inSeconds}s',
      );
      return null;
    }
'@

Write-Host ""
Write-Host "=== Done ===" -ForegroundColor Cyan
Write-Host ""
Write-Host "flutter analyze, then flutter run."
Write-Host ""
Write-Host "This stops the retry storm going forward -- it does NOT clear"
Write-Host "whatever throttle Firebase already has in effect right now. After"
Write-Host "rebuilding, give it a real break: close the app, wait at least"
Write-Host "10-15 minutes without running it, then relaunch and retest once."
Write-Host "Watch for 'gemini error: ... -- backing off 60s' in logcat --"
Write-Host "that confirms the backoff is working (only one attempt per minute"
Write-Host "now, not one every few seconds)."
Write-Host ""
Write-Host "If it STILL fails after a real break, the token/registration is"
Write-Host "genuinely fine (you confirmed it's listed), so the remaining"
Write-Host "culprit would be Firebase-side throttling that takes longer to"
Write-Host "clear -- in that case the local fallback classifier keeps the"
Write-Host "demo functional in the meantime (it already proved it can catch"
Write-Host "academic content once), and Gemini can catch up whenever the"
Write-Host "throttle lifts on its own."
Write-Host ""
