<#
===============================================================================
 MIRI  -  PATCH 20
 "Buddy tab paints Shallow Work green"

   powershell -ExecutionPolicy Bypass -File .\MIRI-Patch-20.ps1
   .\MIRI-Patch-20.ps1 -DryRun

 THE BUG
 _emotionSpecs in buddy_tab.dart is a SECOND colour table - the six-state one
 the migration note in miri_face.dart says to delete. Patch 18c fixed the
 'focused' alias in miri_face.dart and MiriFaceView.kt; this table was never
 touched, so Home read the corrected path and showed cyan while Buddy read
 its own table and showed AppColors.accent (#3B7A07, deep lime).

 Same state. Two tables. Two answers.

 AppColors.cyan (#0891B2) already exists in app_theme.dart with a comment
 saying it is for exactly this. It was simply never referenced here.

 THREE EDITS, ONE FILE - colours only. No logic, no esp32Index, no firmware
 contract touched.
===============================================================================
#>

[CmdletBinding()]
param(
    [string] $ProjectRoot = (Get-Location).Path,
    [switch] $DryRun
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
    if ($n -ne 1) {
        Write-Bad "$Name -- anchor matched $n times"
        $script:Results += [pscustomobject]@{ Patch=$Name; Status="ANCHOR $n" }; return
    }
    Write-Src $Path $src.Replace($a, ($Replacement -replace "`r`n", "`n"))
    Write-Ok "$Name"
    $script:Results += [pscustomobject]@{ Patch=$Name; Status=$(if($DryRun){'would apply'}else{'applied'}) }
}

Write-Head "PREFLIGHT"
$ProjectRoot = (Resolve-Path $ProjectRoot).Path
$F_BUDDY = Join-Path $ProjectRoot 'lib\screens\tabs\buddy_tab.dart'
if (-not (Test-Path $F_BUDDY)) { $F_BUDDY = Join-Path $ProjectRoot 'lib\ui\tabs\buddy_tab.dart' }

$stamp     = Get-Date -Format 'yyyyMMdd_HHmmss'
$BackupDir = Join-Path $ProjectRoot ".miri_backup_$stamp"
if (-not $DryRun) {
    New-Item -ItemType Directory -Path $BackupDir -Force | Out-Null
    if (Test-Path $F_BUDDY) { Copy-Item $F_BUDDY (Join-Path $BackupDir 'buddy_tab.dart') -Force }
}
Write-Note "backup: $BackupDir"
if ($DryRun) { Write-Host "  DRY RUN" -ForegroundColor Magenta }

Write-Head "COLOUR ALIGNMENT"

Invoke-Patch -Name '20a  focused -> cyan (was brand green)' -Path $F_BUDDY -Marker "AppColors.cyan,`n    blurb: 'Calm and focused" -Anchor @'
    color: AppColors.accent,
    blurb: 'Calm and focused. Keep going.',
'@ -Replacement @'
    // MIRI-FACE-04: was AppColors.accent (#3B7A07, MIRI's brand lime).
    // BuddyEmotion.focused IS Shallow Work; the four-state palette gives it
    // cyan. AppColors.cyan was added for exactly this and never referenced.
    color: AppColors.cyan,
    blurb: 'Calm and focused. Keep going.',
'@

Invoke-Patch -Name '20b  neutral -> cyan' -Path $F_BUDDY -Marker "AppColors.cyan,`n    blurb: 'Hanging out" -Anchor @'
    color: AppColors.textSecondary,
    blurb: 'Hanging out, no pressure.',
'@ -Replacement @'
    // MIRI-FACE-04: MiriFace.fromLabel maps 'neutral' to shallowWork, so the
    // colour must match focused. Grey read as "no signal" next to a state
    // that is in fact a verdict.
    color: AppColors.cyan,
    blurb: 'Hanging out, no pressure.',
'@

Invoke-Patch -Name '20c  alert -> exact distracted red' -Path $F_BUDDY -Marker 'AppColors.error,' -Anchor @'
    color: Color(0xFFE5484D),
'@ -Replacement @'
    // MIRI-FACE-04: #E5484D was a near-miss for MiriFace.distracted
    // (#DC2626 == AppColors.error). Two reds one shade apart across two
    // surfaces is the kind of thing a panel notices and nobody can explain.
    color: AppColors.error,
'@

Write-Head "SUMMARY"
$script:Results | Format-Table -AutoSize | Out-String | Write-Host
$bad = @($script:Results | Where-Object { $_.Status -match 'ANCHOR|MISSING' })
if ($bad.Count -gt 0) {
    Write-Host "  Restore: Copy-Item '$BackupDir\*' -Destination . -Force" -ForegroundColor DarkGray
} else {
    Write-Host @"
  Now:  flutter run --debug

  The four-state palette, everywhere:
    Deep Work      #16A34A  green
    Shallow Work   #0891B2  cyan
    At-Risk        #D97706  amber
    Distracted     #DC2626  red

  NOT CHANGED ON PURPOSE
  - esp32Index 0-5 in _emotionSpecs. That is the wire contract with Jhon's
    t3.ino, which still expects six. Do not renumber without a reflash.
  - _StateCard still prints "FEELING FOCUSED" above "Shallow Work" - legacy
    vocabulary over current vocabulary. Cosmetic, but a panelist may ask.
"@ -ForegroundColor Gray
}
