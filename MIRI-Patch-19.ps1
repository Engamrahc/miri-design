<#
===============================================================================
 MIRI  -  PATCH 19
 "Give the block a name, so Gemini is asked an answerable question"

   powershell -ExecutionPolicy Bypass -File .\MIRI-Patch-19.ps1
   .\MIRI-Patch-19.ps1 -DryRun

 THE FINDING
 ScheduleBlock.label already exists. It is declared, it round-trips through
 toMap/fromMap, displayLabel falls back to type.label, and the consumer is
 already correct:

     final goal = ref.read(currentScheduleBlockProvider)?.displayLabel ?? '';

 The entire chain was built. One link was missing: _AddBlockSheet never
 collects a label, so label is always null, displayLabel falls through to
 type.label, and ContentEvaluator asks Gemini "does this calculus lecture
 serve the goal 'Deep Work'?" — a question with no sensible answer. Gemini
 said off-plan, correctly, every single time.

 EIGHT EDITS, TWO FILES
   19a-19f  schedule_tab.dart   - collect and pass the label
   19g      schedule_tab.dart   - show displayLabel on the tile
   19h      alignment_service   - use displayLabel, drop the second voice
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

function Write-Head($t) {
    Write-Host ""
    Write-Host ("=" * 74) -ForegroundColor DarkCyan
    Write-Host "  $t" -ForegroundColor Cyan
    Write-Host ("=" * 74) -ForegroundColor DarkCyan
}
function Write-Ok  ($t) { Write-Host "  [OK]   $t" -ForegroundColor Green }
function Write-Skip($t) { Write-Host "  [SKIP] $t" -ForegroundColor Yellow }
function Write-Bad ($t) { Write-Host "  [FAIL] $t" -ForegroundColor Red }
function Write-Note($t) { Write-Host "         $t" -ForegroundColor DarkGray }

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
        Write-Bad "$Name -- file not found"
        $script:Results += [pscustomobject]@{ Patch=$Name; Status='MISSING FILE' }; return
    }
    $src = Read-Src $Path
    if ($Marker -and $src.Contains($Marker)) {
        Write-Skip "$Name -- already applied"
        $script:Results += [pscustomobject]@{ Patch=$Name; Status='already applied' }; return
    }
    $a = $Anchor -replace "`r`n", "`n"
    $n = ([regex]::Matches($src, [regex]::Escape($a))).Count
    if ($n -eq 0) {
        Write-Bad "$Name -- anchor not found"
        $script:Results += [pscustomobject]@{ Patch=$Name; Status='ANCHOR NOT FOUND' }; return
    }
    if ($n -gt 1) {
        Write-Bad "$Name -- anchor matched $n times"
        $script:Results += [pscustomobject]@{ Patch=$Name; Status="AMBIGUOUS ($n)" }; return
    }
    Write-Src $Path $src.Replace($a, ($Replacement -replace "`r`n", "`n"))
    Write-Ok "$Name"
    $script:Results += [pscustomobject]@{ Patch=$Name; Status=$(if($DryRun){'would apply'}else{'applied'}) }
}

Write-Head "0.  PREFLIGHT"
$ProjectRoot = (Resolve-Path $ProjectRoot).Path
if (-not (Test-Path (Join-Path $ProjectRoot 'pubspec.yaml'))) { Write-Bad "not a Flutter project root"; exit 1 }

$F_TAB   = Join-Path $ProjectRoot 'lib\screens\tabs\schedule_tab.dart'
$F_ALIGN = Join-Path $ProjectRoot 'lib\services\alignment_service.dart'
if (-not (Test-Path $F_TAB)) { $F_TAB = Join-Path $ProjectRoot 'lib\ui\tabs\schedule_tab.dart' }

$stamp     = Get-Date -Format 'yyyyMMdd_HHmmss'
$BackupDir = Join-Path $ProjectRoot ".miri_backup_$stamp"
if (-not $DryRun) {
    New-Item -ItemType Directory -Path $BackupDir -Force | Out-Null
    foreach ($f in @($F_TAB,$F_ALIGN)) {
        if (Test-Path $f) { Copy-Item $f (Join-Path $BackupDir (Split-Path $f -Leaf)) -Force }
    }
}
Write-Note "backups: $BackupDir"
if ($DryRun) { Write-Host "  DRY RUN" -ForegroundColor Magenta }

# ---------------------------------------------------------------------------

Write-Head "19a-f.  Collect the block title"

Invoke-Patch -Name '19a  _assignBlock takes a label' -Path $F_TAB -Marker 'String? label,' -Anchor @'
  Future<void> _assignBlock(
    int weekday,
    TimeOfDay start,
    TimeOfDay end,
    ScheduleBlockType type,
  ) async {
    final newBlock = ScheduleBlock(
      id: const Uuid().v4(),
      type: type,
      startTime: start,
      endTime: end,
      isRecurring: true,
      recurrenceDays: <int>[weekday],
    );
'@ -Replacement @'
  // MIRI-CTX-09: the label is not decoration. contentVerdictProvider reads
  // currentScheduleBlockProvider.displayLabel and hands it to Gemini as the
  // study goal. With label null, displayLabel falls back to type.label and
  // the model is asked "does this calculus lecture serve the goal Deep Work?"
  // - which it correctly answers no to, every time. That single null is why
  // the content override never fired.
  Future<void> _assignBlock(
    int weekday,
    TimeOfDay start,
    TimeOfDay end,
    ScheduleBlockType type,
    String? label,
  ) async {
    final trimmed = label?.trim();
    final newBlock = ScheduleBlock(
      id: const Uuid().v4(),
      type: type,
      startTime: start,
      endTime: end,
      label: (trimmed == null || trimmed.isEmpty) ? null : trimmed,
      isRecurring: true,
      recurrenceDays: <int>[weekday],
    );
'@

Invoke-Patch -Name '19b  sheet callback passes it through' -Path $F_TAB -Marker 'onSave: (type, start, end, label)' -Anchor @'
      builder: (_) => _AddBlockSheet(
        onSave: (type, start, end) => _assignBlock(weekday, start, end, type),
      ),
'@ -Replacement @'
      builder: (_) => _AddBlockSheet(
        onSave: (type, start, end, label) =>
            _assignBlock(weekday, start, end, type, label),
      ),
'@

Invoke-Patch -Name '19c  onSave signature' -Path $F_TAB -Marker 'TimeOfDay, String?) onSave' -Anchor @'
  const _AddBlockSheet({required this.onSave});
  final void Function(ScheduleBlockType, TimeOfDay, TimeOfDay) onSave;
'@ -Replacement @'
  const _AddBlockSheet({required this.onSave});
  final void Function(ScheduleBlockType, TimeOfDay, TimeOfDay, String?) onSave;
'@

Invoke-Patch -Name '19d  controller + dispose' -Path $F_TAB -Marker '_labelController' -Anchor @'
  ScheduleBlockType _type = ScheduleBlockType.deepWork;
  TimeOfDay _start = const TimeOfDay(hour: 9, minute: 0);
  TimeOfDay _end = const TimeOfDay(hour: 10, minute: 0);
'@ -Replacement @'
  ScheduleBlockType _type = ScheduleBlockType.deepWork;
  TimeOfDay _start = const TimeOfDay(hour: 9, minute: 0);
  TimeOfDay _end = const TimeOfDay(hour: 10, minute: 0);
  final TextEditingController _labelController = TextEditingController();

  @override
  void dispose() {
    _labelController.dispose();
    super.dispose();
  }
'@

Invoke-Patch -Name '19e  the text field' -Path $F_TAB -Marker "What are you working on" -Anchor @'
            Text(
              'Activity Type',
              style: AppTypography.labelSmall.copyWith(
                color: AppColors.textSecondary,
              ),
            ),
'@ -Replacement @'
            Text(
              'What are you working on?',
              style: AppTypography.labelSmall.copyWith(
                color: AppColors.textSecondary,
              ),
            ),
            const SizedBox(height: 8),
            TextField(
              controller: _labelController,
              textCapitalization: TextCapitalization.sentences,
              style: AppTypography.bodyMedium,
              decoration: const InputDecoration(
                hintText: 'e.g. Calculus review, Chapter 3 draft',
              ),
            ),
            const SizedBox(height: 6),
            Text(
              'MIRI checks what is on your screen against this. '
              'Leave it blank and it can only judge the block type.',
              style: AppTypography.bodySmall.copyWith(
                color: AppColors.textTertiary,
              ),
            ),
            const SizedBox(height: 24),
            Text(
              'Activity Type',
              style: AppTypography.labelSmall.copyWith(
                color: AppColors.textSecondary,
              ),
            ),
'@

Invoke-Patch -Name '19f  save passes the text' -Path $F_TAB -Marker '_labelController.text' -Anchor @'
                onPressed: () {
                  widget.onSave(_type, _start, _end);
                  Navigator.pop(context);
                },
'@ -Replacement @'
                onPressed: () {
                  widget.onSave(_type, _start, _end, _labelController.text);
                  Navigator.pop(context);
                },
'@

Write-Head "19g.  Show the title on the tile"

Invoke-Patch -Name '19g  tile shows displayLabel' -Path $F_TAB -Marker 'block.displayLabel.toUpperCase()' -Anchor @'
                                block.type.label.toUpperCase(),
'@ -Replacement @'
                                block.displayLabel.toUpperCase(),
'@

Write-Head "19h.  One voice for the nudge"

Write-Host @"
  Your log showed the same verdict spoken two different ways:

     [sustained] Distracted - off-plan for a while.
     [audit]     (emoji) Your Deep Work block is active - you're getting
                 distracted. Realign now.

  A panel watching for five minutes sees both. The audit path now derives its
  copy from MiriFace.nudgeMessage(), the same source the tick path falls back
  to, and names the block by displayLabel rather than its type.
"@ -ForegroundColor Gray

Invoke-Patch -Name '19h  audit nudge copy' -Path $F_ALIGN -Marker 'MIRI-CTX-09' -Anchor @'
      final message = record.status == AlignmentStatus.distracted
          ? '\u{1F4F5} Your ${block.type.label} block is active '
                "\u2014 you're getting distracted. Realign now."
          : '\u26A1 Heads up \u2014 your ${block.type.label} block is active '
                "but your phone usage doesn't match.";
'@ -Replacement @'
      // MIRI-CTX-09: two changes.
      //
      // (1) displayLabel, not type.label. The student named this block; use
      //     the name. "You scheduled Calculus review right now" beats
      //     "your Deep Work block is active".
      //
      // (2) the copy now comes from MiriFace.nudgeMessage(), the same source
      //     the synthesis tick path falls back to. The audit used to speak in
      //     its own voice, with an emoji the tick path never used, so the same
      //     verdict reached the student two different ways within one session.
      final message = face.nudgeMessage(block.displayLabel);
'@

Write-Host ""
Write-Note "19h moves 'face' above 'message' - the script reorders it below."

Invoke-Patch -Name '19h2  hoist face above message' -Path $F_ALIGN -Marker '// MIRI-CTX-09: face is derived first' -Anchor @'
      final face = record.status == AlignmentStatus.distracted
          ? MiriFace.distracted
          : MiriFace.atRisk;
'@ -Replacement @'
'@

Invoke-Patch -Name '19h3  re-declare face first' -Path $F_ALIGN -Marker 'final face = record.status == AlignmentStatus.distracted' -Anchor @'
      // MIRI-CTX-09: two changes.
'@ -Replacement @'
      // MIRI-CTX-09: face is derived first because the copy is now derived
      // FROM it. MIRI-FACE-02 still applies: 'concerned' is the legacy
      // six-state name and maps to AT_RISK (amber), so the face must come
      // from the status the audit produced, never from a hardcoded string.
      final face = record.status == AlignmentStatus.distracted
          ? MiriFace.distracted
          : MiriFace.atRisk;

      // MIRI-CTX-09: two changes.
'@

# ---------------------------------------------------------------------------

Write-Head "SUMMARY"
$script:Results | Format-Table -AutoSize | Out-String | Write-Host
$bad = @($script:Results | Where-Object { $_.Status -match 'NOT FOUND|MISSING|AMBIGUOUS' })
if ($bad.Count -gt 0) {
    Write-Host "  $($bad.Count) failed - fix by hand before building." -ForegroundColor Yellow
    Write-Host "  Restore: Copy-Item '$BackupDir\*' -Destination . -Force" -ForegroundColor DarkGray
}

if (-not ($SkipBuild -or $DryRun)) {
    Write-Head "REBUILD"
    Push-Location $ProjectRoot
    try {
        & cmd /c "flutter analyze --no-pub lib"
        Write-Host ""
        Write-Host "  If analyze is clean:  flutter run --debug" -ForegroundColor Cyan
    } finally { Pop-Location }
}

Write-Head "THEN"
Write-Host @"
  1. Delete your existing Deep Work block and re-add it. Existing blocks have
     label=null in Firestore and there is no edit path yet - only Add.
  2. Name it "Calculus review".
  3. powershell -ExecutionPolicy Bypass -File .\MIRI-Test2.ps1 -Watch
  4. Play a calculus video, expanded.

  EXPECT:
     CONTENT  on-plan: ... (academic, 90%, ~2000ms, gemini)
     FACE     focused   class=Shallow Work   via=heuristic
     - and a CYAN face, with no bubble.

  If it still says off-plan with a correct title, that is a real bug in
  contentAwareOverride and I want the -Watch output.

  KNOWN, NOT FIXED HERE
  - No edit path for an existing block's title. Delete and re-add for now.
  - ScheduleBlock.copyWith uses `label ?? this.label`, so a label can be set
    but never cleared. Harmless today; it will bite when you add editing.
  - The audit and the classifier can still disagree - the audit reads 60 min
    of UsageStats, the classifier reads a 300 s window. At 07:18 the audit
    said distracted while the model said Deep Work p=0.99. Reconciling that
    needs the live class inside AlignmentService, which it does not have.
"@ -ForegroundColor Gray
