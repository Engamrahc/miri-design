<#
MIRI Nudge Patch -- all four states get a transition nudge
=============================================================
Run from the repo root (C:\Users\Charmagne\ecm).

What this fixes: miri_nudge.dart's own header comment (MIRI-NUDGE-06) says
"face CHANGED -> nudge... positive UNCHANGED -> silent" -- but a later
revision (MIRI-NUDGE-08) accidentally silenced positive states even on the
transition INTO them, contradicting the file's own documented design.

This restores the originally-documented behaviour:
  - Deep Work / Shallow Work: ONE praise nudge when you transition INTO the
    state, then silent while it holds (never spammy, never "praise on a
    timer").
  - Distracted / At-Risk: unchanged -- still nudge on change AND repeat
    while sustained, exactly as before.

No new messages needed -- MiriFace.nudgeMessage() already has praise text
for all four states; it just never got called for the positive two.

Same safety discipline as the previous scripts: counts matches first,
refuses to touch anything on 0 or >1 matches.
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
        Write-Host "  [FAIL] $Label -- pattern not found (0 matches). Already patched, or file has diverged. Skipping." -ForegroundColor Red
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
Write-Host "=== MIRI Nudge Patch: praise on transition for all 4 states ===" -ForegroundColor Cyan
Write-Host ""

Apply-RegexPatch `
    -RelPath 'lib\services\miri_nudge.dart' `
    -Label 'Nudge on transition into a positive state, stay quiet only while sustained' `
    -Pattern "if \(!face\.repeatsWhileUnchanged\) \{" `
    -Replacement @'
if (!changed && !face.repeatsWhileUnchanged) {
'@

Write-Host ""
Write-Host "=== Done ===" -ForegroundColor Cyan
Write-Host ""
Write-Host "flutter analyze, then flutter run."
Write-Host ""
Write-Host "Demo tip: the cleanest way to show this to your professor is the"
Write-Host "same calculus-video scenario -- start in Distracted (e.g. on"
Write-Host "Facebook), then switch to the calculus lecture inside a Deep Work"
Write-Host "block. You should now see BOTH: the buddy face lift to Shallow"
Write-Host "Work/green, AND a one-time praise bubble like 'Ticking along."
Write-Host "Still on Deep Work?' -- proving the nudge system reacts to the"
Write-Host "content-aware override, not just the raw model."
Write-Host ""
Write-Host "Note: this only fires on a genuine state CHANGE. If the buddy is"
Write-Host "already sitting in Shallow Work/Deep Work when you start recording,"
Write-Host "you won't see a fresh nudge -- force a transition first (e.g. force"
Write-Host "the buddy back to Distracted, or use the debug screen's"
Write-Host "MiriNudge.demo() trigger if you want it on command)."
Write-Host ""
