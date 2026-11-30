# MIRI-NUDGE-02 — make the bubble automatic
#
# WHAT THIS CHANGES AND WHY
# Right now the only thing that calls MiriNudge is AlignmentService, which runs
# on a 10-minute boundary and often from a background isolate where
# MethodChannels cannot reach MainActivity. That is why the bubble only ever
# appeared when you pressed a button.
#
# This wires the nudge to miriSynthesisProvider instead — the listener that
# already fires every LiveFocusNotifier tick (~30 s) in the foreground engine,
# and already dispatches the BLE command and the overlay emotion. Drift now
# reaches the bubble in about half a minute with nothing pressed.
#
# The AlignmentService call stays as the slow, schedule-aware path. Both go
# through MiriNudge.show(), which enforces the cooldown, so they cannot
# double-fire.
#
# Run from the project root:  powershell -ExecutionPolicy Bypass -File .\miri_nudge_auto.ps1

$ErrorActionPreference = 'Stop'
Set-Location $PSScriptRoot

$p = 'lib\main.dart'
if (-not (Test-Path $p)) { Write-Host "ABORT: $p not found. Run from the project root." -ForegroundColor Red; exit 1 }

Copy-Item $p "$p.bak" -Force
Write-Host "Backup: $p.bak" -ForegroundColor DarkGray

$t = [IO.File]::ReadAllText($p)
$changed = 0

# ── 1. import ──────────────────────────────────────────────────────────────
if ($t -notmatch "miri_nudge\.dart") {
  $imports = [regex]::Matches($t, "(?m)^import .*?;\r?\n")
  if ($imports.Count -eq 0) { Write-Host "ABORT: no imports found." -ForegroundColor Red; exit 1 }
  $last = $imports[$imports.Count - 1]
  $t = $t.Insert($last.Index + $last.Length, "import 'services/miri_nudge.dart';`r`n")
  $changed++
  Write-Host "[1/3] import added" -ForegroundColor Green
} else {
  Write-Host "[1/3] import already present" -ForegroundColor DarkGray
}

# ── 2. foreground flag ─────────────────────────────────────────────────────
# Without this the bubble is suppressed forever: appInForeground defaults true
# and nothing ever clears it.
if ($t -notmatch "appInForeground") {
  $anchor = "    super.didChangeAppLifecycleState(state);"
  if ($t.Contains($anchor)) {
    $t = $t.Replace($anchor, $anchor + "`r`n`r`n    // MIRI-NUDGE-01: the bubble only shows when MIRI is NOT on screen.`r`n    MiriNudge.appInForeground = state == AppLifecycleState.resumed;")
    $changed++
    Write-Host "[2/3] appInForeground tracking added" -ForegroundColor Green
  } else {
    Write-Host "[2/3] SKIPPED - didChangeAppLifecycleState anchor not found" -ForegroundColor Yellow
  }
} else {
  Write-Host "[2/3] appInForeground already tracked" -ForegroundColor DarkGray
}

# ── 3. the automatic trigger ───────────────────────────────────────────────
# Appended to the existing miriSynthesisProvider listener, right after the
# debugPrint, so hardware, overlay emotion and the nudge all leave from the
# same place on the same frame.
if ($t -notmatch "onSynthesisChanged") {
  $rx = [regex]'(?s)(\[MIRI\] dispatch \$\{next\.buddyEmotion\.name\}.*?\r?\n\s*\);)'
  $m  = $rx.Match($t)
  if ($m.Success) {
    $add = @"


      // MIRI-NUDGE-02: automatic drift nudge. onSynthesisChanged applies the
      // transition test (entering concerned/alert only), the 10-minute
      // cooldown, and the app-must-be-backgrounded rule internally.
      MiriNudge.onSynthesisChanged(
        previousEmotion: previous?.buddyEmotion.name,
        currentEmotion: next.buddyEmotion.name,
        headline: next.headline,
      );
"@
    $t = $t.Remove($m.Index + $m.Length, 0).Insert($m.Index + $m.Length, $add)
    $changed++
    Write-Host "[3/3] automatic trigger added to miriSynthesisProvider listener" -ForegroundColor Green
  } else {
    Write-Host "[3/3] SKIPPED - could not find the '[MIRI] dispatch' debugPrint." -ForegroundColor Yellow
    Write-Host "      Add this by hand inside ref.listen(miriSynthesisProvider, ...):" -ForegroundColor Yellow
    Write-Host "        MiriNudge.onSynthesisChanged(" -ForegroundColor Yellow
    Write-Host "          previousEmotion: previous?.buddyEmotion.name," -ForegroundColor Yellow
    Write-Host "          currentEmotion: next.buddyEmotion.name," -ForegroundColor Yellow
    Write-Host "          headline: next.headline," -ForegroundColor Yellow
    Write-Host "        );" -ForegroundColor Yellow
  }
} else {
  Write-Host "[3/3] automatic trigger already present" -ForegroundColor DarkGray
}

if ($changed -gt 0) {
  [IO.File]::WriteAllText($p, $t, [Text.UTF8Encoding]::new($false))
  Write-Host "`n$changed edit(s) written to $p" -ForegroundColor Green
} else {
  Write-Host "`nNothing to change." -ForegroundColor DarkGray
}

Write-Host "`nVerifying..." -ForegroundColor Cyan
Select-String -Path $p -Pattern 'miri_nudge|appInForeground|onSynthesisChanged' |
  Select-Object LineNumber, Line | Format-Table -AutoSize

flutter analyze
