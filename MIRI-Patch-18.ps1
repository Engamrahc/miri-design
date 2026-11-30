<#
===============================================================================
 MIRI  -  PATCH 18
 "Green Deep Work face saying 'this looks off-plan' while watching calculus"

   powershell -ExecutionPolicy Bypass -File .\MIRI-Patch-18.ps1
   .\MIRI-Patch-18.ps1 -DryRun     # report only, write nothing
   .\MIRI-Patch-18.ps1 -SkipBuild  # patch only, no flutter clean / pub get

 SIX EDITS ACROSS FIVE FILES
   18a  miri_state_engine.dart  - content-override headline says the OPPOSITE
                                  of what the override means
   18b  miri_nudge.dart         - positive states nudged on transition, which
                                  the code's own comment says they must not
   18c  miri_face.dart          - 'focused' aliased to deepWork (green) when
                                  it means shallowWork (cyan)
   18d  MiriFaceView.kt         - same alias, Kotlin side
   18e  content_models.dart     - trailLine is a broken literal, so every
                                  [CTX] verdict line logs blank fields
   18f  content_evaluator.dart  - 2 s Gemini timeout, and the MIRI-CTX-07
                                  failure backoff is dead code

 Anchor-verified and idempotent. A missing anchor is reported and skipped;
 nothing is written half-applied. Backups go to .miri_backup_<timestamp>\
===============================================================================
#>

[CmdletBinding()]
param(
    [string] $ProjectRoot = (Get-Location).Path,
    [switch] $DryRun,
    [switch] $SkipBuild
)

$ErrorActionPreference = 'Stop'
$script:Results = @()

# ---------------------------------------------------------------------------
# helpers  (same primitives as Patch 17)
# ---------------------------------------------------------------------------

function Write-Head($t) {
    Write-Host ""
    Write-Host ("=" * 78) -ForegroundColor DarkCyan
    Write-Host "  $t" -ForegroundColor Cyan
    Write-Host ("=" * 78) -ForegroundColor DarkCyan
}
function Write-Ok  ($t) { Write-Host "  [OK]   $t" -ForegroundColor Green }
function Write-Skip($t) { Write-Host "  [SKIP] $t" -ForegroundColor Yellow }
function Write-Bad ($t) { Write-Host "  [FAIL] $t" -ForegroundColor Red }
function Write-Note($t) { Write-Host "         $t" -ForegroundColor DarkGray }

function Read-Src([string]$Path) {
    $raw = [System.IO.File]::ReadAllText($Path, [System.Text.UTF8Encoding]::new($false))
    return $raw -replace "`r`n", "`n"
}
function Write-Src([string]$Path, [string]$Text) {
    if ($DryRun) { return }
    [System.IO.File]::WriteAllText($Path, $Text, [System.Text.UTF8Encoding]::new($false))
}
function Backup-File([string]$Path, [string]$BackupDir) {
    if ($DryRun -or -not (Test-Path $Path)) { return }
    $flat = (Resolve-Path $Path).Path.Substring($ProjectRoot.Length).TrimStart('\','/') -replace '[\\/]','__'
    Copy-Item $Path (Join-Path $BackupDir $flat) -Force
}

function Invoke-Patch {
    param([string]$Name,[string]$Path,[string]$Anchor,[string]$Replacement,[string]$Marker)

    if (-not (Test-Path $Path)) {
        Write-Bad "$Name -- file not found"
        $script:Results += [pscustomobject]@{ Patch=$Name; Status='MISSING FILE' }
        return
    }
    $src = Read-Src $Path
    if ($Marker -and $src.Contains($Marker)) {
        Write-Skip "$Name -- already applied"
        $script:Results += [pscustomobject]@{ Patch=$Name; Status='already applied' }
        return
    }
    $a = $Anchor -replace "`r`n", "`n"
    $count = ([regex]::Matches($src, [regex]::Escape($a))).Count
    if ($count -eq 0) {
        Write-Bad "$Name -- anchor not found (patch this one by hand)"
        $script:Results += [pscustomobject]@{ Patch=$Name; Status='ANCHOR NOT FOUND' }
        return
    }
    if ($count -gt 1) {
        Write-Bad "$Name -- anchor matched $count times, refusing to guess"
        $script:Results += [pscustomobject]@{ Patch=$Name; Status="AMBIGUOUS ($count)" }
        return
    }
    Write-Src $Path $src.Replace($a, ($Replacement -replace "`r`n", "`n"))
    Write-Ok "$Name"
    $script:Results += [pscustomobject]@{ Patch=$Name; Status=$(if($DryRun){'would apply'}else{'applied'}) }
}

# ---------------------------------------------------------------------------
# preflight
# ---------------------------------------------------------------------------

Write-Head "0.  PREFLIGHT"

$ProjectRoot = (Resolve-Path $ProjectRoot).Path
if (-not (Test-Path (Join-Path $ProjectRoot 'pubspec.yaml'))) {
    Write-Bad "pubspec.yaml not found. Re-run with -ProjectRoot pointing at the ecm folder."
    exit 1
}
Write-Note "project root : $ProjectRoot"

$KT_DIR    = Join-Path $ProjectRoot 'android\app\src\main\kotlin\ph\edu\uc\miri'
$F_FACEKT  = Join-Path $KT_DIR 'MiriFaceView.kt'
$F_ENGINE  = Join-Path $ProjectRoot 'lib\services\miri_state_engine.dart'
$F_NUDGE   = Join-Path $ProjectRoot 'lib\services\miri_nudge.dart'
$F_FACE    = Join-Path $ProjectRoot 'lib\core\miri_face.dart'
$F_MODELS  = Join-Path $ProjectRoot 'lib\services\content_models.dart'
$F_EVAL    = Join-Path $ProjectRoot 'lib\services\content_evaluator.dart'

$stamp     = Get-Date -Format 'yyyyMMdd_HHmmss'
$BackupDir = Join-Path $ProjectRoot ".miri_backup_$stamp"
if (-not $DryRun) { New-Item -ItemType Directory -Path $BackupDir -Force | Out-Null }
Write-Note "backup dir   : $BackupDir"
if ($DryRun) { Write-Host "  DRY RUN - nothing will be written" -ForegroundColor Magenta }

foreach ($f in @($F_FACEKT,$F_ENGINE,$F_NUDGE,$F_FACE,$F_MODELS,$F_EVAL)) { Backup-File $f $BackupDir }
Write-Ok "backups taken"

# ---------------------------------------------------------------------------
# 18a  miri_state_engine.dart
# ---------------------------------------------------------------------------

Write-Head "18a.  The headline says the opposite of what the override means"

Write-Host @"
  contentAwareOverride() fires ONLY when the content is judged on-plan: it
  requires verdict.related == true, category academic or reference, and it
  only ever upgrades a drift class UP to Shallow Work. The comment above it
  says so - "corrects false negatives... never manufactures a positive."

  _headlineFor() then printed 'Content check - this looks off-plan.' for that
  exact case. The face was right; the sentence was written for the inverse
  case and never updated when the override's direction was settled.

  Your log, end to end:
     [CTX] verdict -> :  (academic, %, ms)
     [MIRI] dispatch focused (class=Shallow Work, source=heuristic)
     [Nudge] tick: deepWork CHANGED
"@ -ForegroundColor Gray

Invoke-Patch -Name '18a  content-override headline' -Path $F_ENGINE -Marker 'this looks on-plan' -Anchor @'
        case HeuristicOverride.contentAware:
          return 'Content check \u2014 this looks off-plan.';
'@ -Replacement @'
        case HeuristicOverride.contentAware:
          // MIRI-CTX-08: this string used to read "this looks off-plan",
          // which is the exact inverse of when the override fires.
          // contentAwareOverride() only ever runs when the content IS
          // related and academic/reference, and only ever upgrades a drift
          // class upward. There is no path through it that means off-plan.
          return 'Content check \u2014 on-plan. Carry on.';
'@

# ---------------------------------------------------------------------------
# 18b  miri_nudge.dart
# ---------------------------------------------------------------------------

Write-Head "18b.  Positive states nudged on transition"

Write-Host @"
  The guard reads:

      if (!changed && !face.repeatsWhileUnchanged) { ... return; }

  while the comment directly above it claims Deep Work and Shallow Work earn
  no interruption "not when sustained, AND NOT ON THE TRANSITION INTO THEM
  EITHER." The second half was never implemented: changed == true skips the
  guard entirely and a green face goes straight to show(). That is why a
  positive bubble could exist at all.

  DESIGN NOTE - READ THIS BEFORE YOU RUN IT
  After this patch, Deep Work and Shallow Work never raise the bubble. That
  is MIRI-NUDGE-08 as written, and it overrides MIRI-NUDGE-04's earlier "all
  four states speak now" position. If you want praise back for the defense,
  the right shape is a Buddy-tab surface or a once-per-session cap, NOT the
  interrupt channel - a bubble that fires while the student is genuinely
  studying is the nag you removed the always-on overlay to avoid.
"@ -ForegroundColor Gray

Invoke-Patch -Name '18b  positive-state nudge guard' -Path $F_NUDGE -Marker 'MIRI-NUDGE-10' -Anchor @'
    if (!changed && !face.repeatsWhileUnchanged) {
      debugPrint('[Nudge] tick: ${face.id} - positive state, staying quiet');
      return;
    }
'@ -Replacement @'
    // MIRI-NUDGE-10: the old guard was `!changed && !repeatsWhileUnchanged`,
    // so a TRANSITION into a positive state still nudged - contradicting the
    // comment above it and producing a green "you are doing fine" bubble over
    // a student who was in fact doing fine and did not need telling.
    // repeatsWhileUnchanged is true only for distracted/atRisk, so it is the
    // whole test on its own.
    if (!face.repeatsWhileUnchanged) {
      debugPrint('[Nudge] tick: ${face.id} - positive state, staying quiet');
      return;
    }
'@

# ---------------------------------------------------------------------------
# 18c / 18d  the 'focused' alias
# ---------------------------------------------------------------------------

Write-Head "18c/d.  'focused' resolves to the wrong face"

Write-Host @"
  Follow the chain for a content override:

    contentAwareOverride  -> MiriFocusClass.shallowWork
    _deriveEmotion        -> BuddyEmotion.focused
                             ("UX-03 - Shallow Work -> FOCUSED (Cyan, index 1)")
    main.dart             -> onFaceTick(rawEmotion: 'focused')
    MiriFace.fromLabel    -> MiriFace.deepWork      <-- GREEN
    State.from (Kotlin)   -> DEEP_WORK              <-- GREEN

  Both alias tables list 'focused' under deepWork. In the old six-state map
  proud was 0 and focused was 1, and MiriFace keeps exactly that numbering
  (deepWork.esp32Index 0 = PROUD, shallowWork.esp32Index 1 = FOCUSED). So
  'focused' has always belonged on the shallowWork line. Same family as the
  MIRI-FACE-02 bug Louie caught.

  This is why your bubble was green with a smile instead of cyan with a flat
  mouth. It also restores the override's stated restraint - "content alone
  never claims Deep Work" - which was being undone one layer below it.

  ESP32: no reflash. shallowWork already sends index 1, which the existing
  firmware renders as FOCUSED/cyan. The wire value is unchanged.
"@ -ForegroundColor Gray

Invoke-Patch -Name "18c  miri_face.dart 'focused' alias" -Path $F_FACE -Marker "'shallowwork' || '1' || 'focused'" -Anchor @'
      'deepwork' || '0' || 'proud' || 'focused' => MiriFace.deepWork,
      'shallowwork' || '1' || 'neutral' => MiriFace.shallowWork,
'@ -Replacement @'
      // MIRI-FACE-03: 'focused' was on the deepWork line. Under the six-state
      // map proud was 0 and focused was 1, and esp32Index still encodes
      // exactly that - so 'focused' has always meant Shallow Work / cyan.
      // With it on the wrong line, every content-aware override (which grants
      // shallowWork -> BuddyEmotion.focused) painted a green Deep Work face.
      'deepwork' || '0' || 'proud' => MiriFace.deepWork,
      'shallowwork' || '1' || 'focused' || 'neutral' => MiriFace.shallowWork,
'@

Invoke-Patch -Name "18d  MiriFaceView.kt 'focused' alias" -Path $F_FACEKT -Marker '"shallowwork", "1", "focused"' -Anchor @'
                    "deepwork", "0", "proud", "focused" -> DEEP_WORK
                    "shallowwork", "1", "neutral"       -> SHALLOW_WORK
'@ -Replacement @'
                    // MIRI-FACE-03: keep in step with MiriFace.fromLabel in
                    // miri_face.dart. 'focused' is the legacy six-state name
                    // for index 1 = SHALLOW_WORK (cyan), not DEEP_WORK.
                    "deepwork", "0", "proud"                 -> DEEP_WORK
                    "shallowwork", "1", "focused", "neutral" -> SHALLOW_WORK
'@

# ---------------------------------------------------------------------------
# 18e  content_models.dart
# ---------------------------------------------------------------------------

Write-Head "18e.  trailLine is a broken literal"

Write-Host @"
  CORRECTION TO WHAT I TOLD YOU EARLIER. I said the blank fields in

     [CTX] verdict -> :  (academic, %, ms)

  meant confidence was arriving empty. That was wrong. Look at the getter:

     : ':  (\$category, %, ms)'

  The interpolations for related, reason, confidence and latencyMs were
  stripped at some point; only \$category survived. The verdict DATA is fine -
  isActionable requires confidence >= 0.60 and the override fired, so the
  local lexicon returned a confident academic verdict. Only the debug string
  was broken, and it has been hiding which path fired on every line you have
  read for days.
"@ -ForegroundColor Gray

Invoke-Patch -Name '18e  trailLine interpolation' -Path $F_MODELS -Marker 'MIRI-CTX-08' -Anchor @'
  String get trailLine => source == VerdictSource.none
      ? 'no signal'
      : ':  ($category, %, ms)';
'@ -Replacement @'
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
'@

# ---------------------------------------------------------------------------
# 18f  content_evaluator.dart
# ---------------------------------------------------------------------------

Write-Head "18f.  Gemini never gets a chance, and the backoff is dead code"

Write-Host @"
  TWO PROBLEMS.

  (1) kTimeout is 2000 ms. Gemini Flash Lite does not reliably answer a
      classification round trip in two seconds over mobile data. In your
      whole log the cloud path timed out every single time, which means every
      verdict you have ever seen came from the local keyword lexicon.

  (2) MIRI-CTX-07's failure backoff does not work. _lastGeminiFailureAt is
      declared and read by _geminiBackingOff, but NOTHING EVER ASSIGNS IT.
      Both catch blocks debugPrint and return null. So the hammering that
      comment describes - retrying a broken App Check token on every poll -
      is still live. It is only invisible because the timeout is short.

  Raising the timeout WITHOUT fixing (2) would make things worse: a 6 s hang
  retried every 5 s. Both edits ship together or neither does.

  FOR THE DEFENSE: until your SHA fingerprints are registered and the debug
  token is safelisted, this path is a keyword list, not an LLM. If the panel
  asks "where is the AI in the content check", that is the honest answer
  today. Fix the fingerprints first, then verify with the new trailLine that
  source=gemini actually appears.
"@ -ForegroundColor Gray

Invoke-Patch -Name '18f1  Gemini timeout 2000 -> 6000 ms' -Path $F_EVAL -Marker 'milliseconds: 6000' -Anchor @'
  static const Duration kTimeout = Duration(milliseconds: 2000);
'@ -Replacement @'
  // MIRI-CTX-08: 2000 ms was below the floor for a Flash-Lite round trip on
  // mobile data - the cloud path timed out on every call, so every verdict
  // silently came from the local lexicon. 6000 ms is still well inside the
  // "before the student scrolls past" budget, and the failure backoff below
  // (now actually armed) is what stops a slow call from being retried.
  static const Duration kTimeout = Duration(milliseconds: 6000);
'@

Invoke-Patch -Name '18f2  arm the MIRI-CTX-07 failure backoff' -Path $F_EVAL -Marker '_noteGeminiFailure' -Anchor @'
    } on TimeoutException {
      debugPrint(
        '[ContentEvaluator] gemini timeout at ${kTimeout.inMilliseconds}ms',
      );
      return null;
    } catch (e) {
      debugPrint('[ContentEvaluator] gemini error: $e');
      return null;
    }
'@ -Replacement @'
    } on TimeoutException {
      _noteGeminiFailure('timeout at ${kTimeout.inMilliseconds}ms');
      return null;
    } catch (e) {
      _noteGeminiFailure('error: $e');
      return null;
    }
'@

Invoke-Patch -Name '18f3  add _noteGeminiFailure' -Path $F_EVAL -Marker 'void _noteGeminiFailure' -Anchor @'
  // ── Local path ───────────────────────────────────────────────────────────
'@ -Replacement @'
  // MIRI-CTX-08: _lastGeminiFailureAt was declared and read by
  // _geminiBackingOff, but no code path ever assigned it - so the backoff
  // MIRI-CTX-07 describes has never once engaged. Every failure fell straight
  // through and the next poll retried immediately. This is the missing write.
  void _noteGeminiFailure(String what) {
    _lastGeminiFailureAt = DateTime.now();
    debugPrint(
      '[ContentEvaluator] gemini $what - backing off '
      '${kFailureBackoff.inSeconds}s, using local lexicon',
    );
  }

  // ── Local path ───────────────────────────────────────────────────────────
'@

# ---------------------------------------------------------------------------
# summary
# ---------------------------------------------------------------------------

Write-Head "PATCH SUMMARY"
$script:Results | Format-Table -AutoSize | Out-String | Write-Host

$bad = @($script:Results | Where-Object { $_.Status -match 'NOT FOUND|MISSING|AMBIGUOUS' })
if ($bad.Count -gt 0) {
    Write-Host "  $($bad.Count) patch(es) did not apply - fix those by hand before building." -ForegroundColor Yellow
    Write-Host "  Restore with:  Copy-Item '$BackupDir\*' -Destination . -Force" -ForegroundColor DarkGray
}

# ---------------------------------------------------------------------------
# rebuild
# ---------------------------------------------------------------------------

if ($SkipBuild -or $DryRun) {
    Write-Head "BUILD SKIPPED"
    Write-Host @"
    cd "$ProjectRoot"
    flutter clean
    flutter pub get
    flutter run --debug
"@ -ForegroundColor Gray
} else {
    Write-Head "REBUILD"
    Push-Location $ProjectRoot
    try {
        Write-Host "  flutter analyze (fast fail on a bad edit)..." -ForegroundColor Gray
        & cmd /c "flutter analyze --no-pub lib" 
        Write-Host ""
        Write-Host "  flutter clean..." -ForegroundColor Gray
        & cmd /c "flutter clean" | Out-Null
        Write-Host "  flutter pub get..." -ForegroundColor Gray
        & cmd /c "flutter pub get"
        Write-Host ""
        Write-Host "  Ready:  flutter run --debug" -ForegroundColor Cyan
    } finally { Pop-Location }
}

# ---------------------------------------------------------------------------
# verification
# ---------------------------------------------------------------------------

Write-Head "HOW TO VERIFY"
Write-Host @"
  Reproduce the exact scenario: open a Deep Work block, play an academic
  video on YouTube, expand it.

    adb logcat -s flutter | Select-String "CTX|Nudge|dispatch"

  EXPECT, in order:
    [CTX] live pkg=YouTube surface=WATCH_EXPANDED ... skip=ok
    [CTX] verdict -> on-plan: <reason> (academic, 85%, 1400ms, localLexicon)
    [MIRI] dispatch focused (class=Shallow Work, source=heuristic)
    [Nudge] tick: shallowWork - positive state, staying quiet

  The last line is the whole point: NO bubble. The buddy face on the Buddy
  tab should turn CYAN, not green, and the ESP32 should show index 1.

  If it still nudges, the emotion reaching onFaceTick is not 'focused' -
  check what main.dart passes as rawEmotion before changing anything else.

  The trailLine now names the source. Watch that field specifically: while it
  reads localLexicon, the cloud path is not running, whatever the timeout is
  set to.
"@ -ForegroundColor Gray

Write-Host ""
