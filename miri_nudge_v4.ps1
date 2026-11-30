# MIRI-NUDGE-04 — nudge on every face, every tick
#
# Replaces the MIRI-NUDGE-02/03 wiring with a single call that runs on EVERY
# synthesis tick, placed ABOVE the "emotion unchanged" early return.
#
# That placement is the whole point. Your listener starts with:
#     if (next.buddyEmotion == previous?.buddyEmotion) return;
# so a student parked on YouTube at Distracted for twenty minutes produces no
# dispatch and no nudge — the exact case the feature exists for. MiriNudge
# does its own change detection and rate limiting instead.
#
# Run from the project root:
#   powershell -ExecutionPolicy Bypass -File .\miri_nudge_v4.ps1

$ErrorActionPreference = 'Stop'
Set-Location $PSScriptRoot

$p = 'lib\main.dart'
if (-not (Test-Path $p)) { Write-Host "ABORT: run from the project root." -ForegroundColor Red; exit 1 }

Copy-Item $p "$p.bak_v4" -Force
Write-Host "Backup: $p.bak_v4" -ForegroundColor DarkGray

$t = [IO.File]::ReadAllText($p)

# ── 1. remove any earlier nudge wiring inside the listener ────────────────
$t = [regex]::Replace($t, '(?s)\r?\n\s*// MIRI-NUDGE-03.*?\r?\n\s*\}\r?\n', "`r`n")
$t = [regex]::Replace($t, '(?s)\r?\n\s*// MIRI-NUDGE-02.*?onSynthesisChanged\(.*?\);\r?\n', "`r`n")

# ── 2. import ─────────────────────────────────────────────────────────────
if ($t -notmatch "miri_nudge\.dart") {
  $imports = [regex]::Matches($t, "(?m)^import .*?;\r?\n")
  $last = $imports[$imports.Count - 1]
  $t = $t.Insert($last.Index + $last.Length, "import 'services/miri_nudge.dart';`r`n")
  Write-Host "[1/3] import added" -ForegroundColor Green
} else { Write-Host "[1/3] import present" -ForegroundColor DarkGray }

# ── 3. foreground flag (bubble stays suppressed forever without it) ───────
if ($t -notmatch "appInForeground") {
  $a = "    super.didChangeAppLifecycleState(state);"
  if ($t.Contains($a)) {
    $t = $t.Replace($a, $a + "`r`n`r`n    // The bubble only shows when MIRI is NOT on screen.`r`n    MiriNudge.appInForeground = state == AppLifecycleState.resumed;")
    Write-Host "[2/3] appInForeground tracking added" -ForegroundColor Green
  } else {
    Write-Host "[2/3] SKIPPED - didChangeAppLifecycleState not found" -ForegroundColor Yellow
  }
} else { Write-Host "[2/3] appInForeground present" -ForegroundColor DarkGray }

# ── 4. the tick call, ABOVE the equality guard ────────────────────────────
if ($t -notmatch 'onFaceTick') {
  $guard = [regex]'(?m)^(\s*)if \(next\.buddyEmotion == previous\?\.buddyEmotion\) return;'
  $m = $guard.Match($t)
  if ($m.Success) {
    $ind = $m.Groups[1].Value
    $ins = @"
$ind// MIRI-NUDGE-04: runs on EVERY tick, deliberately above the guard below.
$ind// All four faces speak; MiriNudge handles change detection and the
$ind// 90s / 10min cooldowns, so this cannot spam.
${ind}MiriNudge.onFaceTick(
$ind  rawEmotion: next.buddyEmotion.name,
$ind  headline: next.headline,
$ind);

$($m.Value)
"@
    $t = $t.Remove($m.Index, $m.Length).Insert($m.Index, $ins)
    Write-Host "[3/3] onFaceTick wired above the equality guard" -ForegroundColor Green
  } else {
    Write-Host "[3/3] SKIPPED - equality guard not found. Add by hand as the FIRST" -ForegroundColor Yellow
    Write-Host "      statement inside ref.listen(miriSynthesisProvider, ...):" -ForegroundColor Yellow
    Write-Host "        MiriNudge.onFaceTick(rawEmotion: next.buddyEmotion.name, headline: next.headline);" -ForegroundColor Yellow
  }
} else { Write-Host "[3/3] onFaceTick present" -ForegroundColor DarkGray }

[IO.File]::WriteAllText($p, $t, [Text.UTF8Encoding]::new($false))

Write-Host "`nVerifying..." -ForegroundColor Cyan
Select-String -Path $p -Pattern 'miri_nudge|appInForeground|onFaceTick|MIRI-NUDGE' |
  Select-Object LineNumber, Line | Format-Table -AutoSize

flutter analyze
