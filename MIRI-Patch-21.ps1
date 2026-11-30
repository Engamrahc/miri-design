<#
===============================================================================
 MIRI  -  PATCH 21
 "Cyan, red, cyan, red - while sitting still, studying"

   powershell -ExecutionPolicy Bypass -File .\MIRI-Patch-21.ps1
   .\MIRI-Patch-21.ps1 -DryRun

 THE FLAP (your 08:29-08:30 log)
   08:29:43.352  verdict -> on-plan
   08:29:43.526  dispatch focused (Shallow Work, source=heuristic)   <- override on
   08:30:04.639  dispatch alert   (Distracted,   source=model)       <- override GONE
   08:30:13.340  verdict -> on-plan                                  <- still valid!

   The verdict was live the whole time. contentVerdictProvider.refresh() runs
   every 5 s and calls controller.add(null) on any pass where the signal is not
   momentarily evaluable - an ad frame, a dup-hash skip, MIRI in the foreground.
   Each null drops the override for one synthesis pass.

   MiriStateEngine is NOT at fault. synthesize() is pure: given a verdict it
   overrides, given null it does not. It cannot flap on its own.

 THREE EDITS
   21a  focus_synthesis_providers.dart - hold the last actionable verdict
   21b  content_evaluator.dart         - cache key must include the block goal
   21c  miri_state_engine.dart         - re-apply the 18a headline (idempotent)
===============================================================================
#>

[CmdletBinding()]
param(
    [string] $ProjectRoot = (Get-Location).Path,
    [switch] $DryRun
)

$ErrorActionPreference = 'Stop'
$script:Results = @()

function Head($t) {
    Write-Host ""
    Write-Host ("=" * 74) -ForegroundColor DarkCyan
    Write-Host "  $t" -ForegroundColor Cyan
    Write-Host ("=" * 74) -ForegroundColor DarkCyan
}
function Ok($t)   { Write-Host "  [OK]   $t" -ForegroundColor Green }
function Skip($t) { Write-Host "  [SKIP] $t" -ForegroundColor Yellow }
function Bad($t)  { Write-Host "  [FAIL] $t" -ForegroundColor Red }
function Note($t) { Write-Host "         $t" -ForegroundColor DarkGray }

function Read-Src([string]$Path) {
    ([System.IO.File]::ReadAllText($Path, [System.Text.UTF8Encoding]::new($false))) -replace "`r`n", "`n"
}
function Write-Src([string]$Path, [string]$Text) {
    if ($DryRun) { return }
    [System.IO.File]::WriteAllText($Path, $Text, [System.Text.UTF8Encoding]::new($false))
}

function Invoke-Patch {
    param([string]$Name,[string]$Path,[string]$Anchor,[string]$Replacement,[string]$Marker)
    if (-not (Test-Path $Path)) {
        Bad "$Name -- file not found"
        $script:Results += [pscustomobject]@{ Patch=$Name; Status='MISSING FILE' }; return
    }
    $src = Read-Src $Path
    if ($Marker -and $src.Contains($Marker)) {
        Skip "$Name -- already applied"
        $script:Results += [pscustomobject]@{ Patch=$Name; Status='already applied' }; return
    }
    $a = $Anchor -replace "`r`n", "`n"
    $n = ([regex]::Matches($src, [regex]::Escape($a))).Count
    if ($n -ne 1) {
        Bad "$Name -- anchor matched $n times"
        $script:Results += [pscustomobject]@{ Patch=$Name; Status="ANCHOR $n" }; return
    }
    Write-Src $Path $src.Replace($a, ($Replacement -replace "`r`n", "`n"))
    Ok "$Name"
    $script:Results += [pscustomobject]@{ Patch=$Name; Status=$(if($DryRun){'would apply'}else{'applied'}) }
}

Head "PREFLIGHT"
$ProjectRoot = (Resolve-Path $ProjectRoot).Path
$F_SYNTH  = Join-Path $ProjectRoot 'lib\providers\focus_synthesis_providers.dart'
$F_EVAL   = Join-Path $ProjectRoot 'lib\services\content_evaluator.dart'
$F_ENGINE = Join-Path $ProjectRoot 'lib\services\miri_state_engine.dart'

$stamp     = Get-Date -Format 'yyyyMMdd_HHmmss'
$BackupDir = Join-Path $ProjectRoot ".miri_backup_$stamp"
if (-not $DryRun) {
    New-Item -ItemType Directory -Path $BackupDir -Force | Out-Null
    foreach ($f in @($F_SYNTH,$F_EVAL,$F_ENGINE)) {
        if (Test-Path $f) { Copy-Item $f (Join-Path $BackupDir (Split-Path $f -Leaf)) -Force }
    }
}
Note "backup: $BackupDir"
if ($DryRun) { Write-Host "  DRY RUN" -ForegroundColor Magenta }

# ---------------------------------------------------------------------------

Head "21a.  Hold the verdict across a transient miss"

Invoke-Patch -Name '21a  contentVerdictProvider hold' -Path $F_SYNTH -Marker 'MIRI-CTX-10' -Anchor @'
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
'@ -Replacement @'
  // MIRI-CTX-10 -- hold the last actionable verdict across a transient miss.
  //
  // refresh() runs every 5 s. It used to emit null on EVERY pass where the
  // signal was momentarily not evaluable: a YouTube mid-roll ad frame, a
  // dup-hash skip, MIRI itself in the foreground. Each null dropped the
  // content override for one synthesis pass, so the face snapped from cyan
  // back to red and the next pass put it back -- a flap every few seconds
  // while the student sat still, studying. The verdict had not expired; this
  // provider had merely stopped mentioning it.
  //
  // Same rule HeldFocusNotifier already applies to the ML snapshot, for the
  // same reason, in the same words: no signal is not evidence of a change.
  //
  // TTL is deliberately short and there is NO title-hash check. If the student
  // switches to different content and the new title cannot be evaluated, the
  // old verdict can survive for up to holdTtl. That is the cost of the fix and
  // it is bounded; the flap it removes was continuous.
  ContentVerdict? held;
  var heldAt = DateTime.fromMillisecondsSinceEpoch(0);
  const holdTtl = Duration(seconds: 45); // matches ContentSignal.isFresh

  void publish(ContentVerdict v) {
    held = v;
    heldAt = DateTime.now();
    if (!closed) controller.add(v);
  }

  /// This pass produced nothing. Re-state the held verdict if it is still
  /// inside its TTL, otherwise admit there is no signal.
  void publishHeldOrNull() {
    if (closed) return;
    final h = held;
    if (h != null && DateTime.now().difference(heldAt) <= holdTtl) {
      controller.add(h);
      return;
    }
    held = null;
    controller.add(null);
  }

  Future<void> refresh() async {
    if (closed) return;
    final signal = ref.read(contentSignalProvider).valueOrNull;
    if (signal == null || !signal.worthEvaluating) {
      publishHeldOrNull();
      return;
    }
    final goal = ref.read(currentScheduleBlockProvider)?.displayLabel ?? '';
    if (goal.isEmpty) {
      publishHeldOrNull();
      return;
    }
    final verdict = await ContentEvaluator.instance.evaluate(
      signal: signal.toContentSignal(),
      blockGoal: goal,
    );
    if (verdict.isActionable) {
      publish(verdict);
    } else {
      publishHeldOrNull();
    }
  }
'@

Head "21b.  The evaluator cache ignores the block goal"

Write-Host @"
  You hit this live today. The block was Philippine History, the verdict came
  back off-plan, you fixed the schedule - and the SAME off-plan verdict kept
  being served, frozen at 3245ms for four minutes, because the cache key is
  the title hash alone:

      if (cached != null && cached.titleHash == signal.titleHash) return cached;

  A verdict is a judgement of CONTENT AGAINST A GOAL. Change the goal and the
  cached answer is about a question nobody is asking any more.
"@ -ForegroundColor Gray

Invoke-Patch -Name '21b1  remember the goal a verdict was judged against' -Path $F_EVAL -Marker '_lastGoal' -Anchor @'
  ContentVerdict? _lastVerdict;
'@ -Replacement @'
  ContentVerdict? _lastVerdict;

  /// MIRI-CTX-10: the goal [_lastVerdict] was judged against. A verdict is a
  /// judgement of content AGAINST A GOAL - keying the cache on the title alone
  /// meant an off-plan verdict for "Philippine History" was still being served
  /// after the student corrected the block to "Calculus Review".
  String _lastGoal = '';
'@

Invoke-Patch -Name '21b2  cache key includes the goal' -Path $F_EVAL -Marker 'cached.titleHash == signal.titleHash && _lastGoal == blockGoal' -Anchor @'
    final cached = _lastVerdict;
    if (cached != null && cached.titleHash == signal.titleHash) {
      return cached;
    }
'@ -Replacement @'
    final cached = _lastVerdict;
    if (cached != null &&
        cached.titleHash == signal.titleHash &&
        _lastGoal == blockGoal) {
      return cached;
    }
'@

Invoke-Patch -Name '21b3  stamp the goal on store' -Path $F_EVAL -Marker '_lastGoal = verdict.isActionable' -Anchor @'
      _lastVerdict = verdict.isActionable ? verdict : null;
      return verdict;
'@ -Replacement @'
      _lastVerdict = verdict.isActionable ? verdict : null;
      _lastGoal = verdict.isActionable ? blockGoal : '';
      return verdict;
'@

Head "21c.  The 18a headline, re-applied"

Write-Host @"
  The copy of miri_state_engine.dart you sent still reads "this looks
  off-plan" on the contentAware branch, which patch 18a was supposed to
  invert. Either 18a did not land or that copy predates it. This edit is
  idempotent - if 18a is already on disk it reports SKIP and does nothing.
"@ -ForegroundColor Gray

Invoke-Patch -Name '21c  content-override headline' -Path $F_ENGINE -Marker 'on-plan. Carry on' -Anchor @'
        case HeuristicOverride.contentAware:
          return 'Content check \u2014 this looks off-plan.';
'@ -Replacement @'
        case HeuristicOverride.contentAware:
          // contentAwareOverride() ONLY fires when the content is related and
          // academic/reference, and only ever lifts a drift class. There is no
          // path through it that means off-plan.
          return 'Content check \u2014 on-plan. Carry on.';
'@

# ---------------------------------------------------------------------------

Head "SUMMARY"
$script:Results | Format-Table -AutoSize | Out-String | Write-Host
$bad = @($script:Results | Where-Object { $_.Status -match 'ANCHOR|MISSING' })
if ($bad.Count -gt 0) {
    Note "Restore: Copy-Item '$BackupDir\*' -Destination . -Force"
} else {
    Write-Host @"
  Now:  flutter run --debug

  VERIFY - play the calculus video, expanded, in a matching block:

    adb logcat -s flutter | Select-String "dispatch"

  BEFORE: focused/heuristic then alert/model then focused, every ~20 s.
  AFTER:  focused/heuristic, held, for as long as the video plays.

  STILL NOT FIXED - both are design calls, not patches
  - academic + NOT related still reads Distracted. Your Philippine History log
    (academic 100%, related false) is the case that wants At-Risk: "you are
    learning, wrong subject". Take it to Sophia and Jhon.
  - Gemini free tier is 15 req/min against a 5 s poll. Enable billing.
"@ -ForegroundColor Gray
}
