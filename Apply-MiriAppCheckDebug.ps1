<#
================================================================================
  MIRI  -  APP CHECK DEBUG PROVIDER PATCH  (MIRI-CTX-04d)
================================================================================

  THE ERROR THIS FIXES
    [ContentEvaluator] gemini error: Firebase App Check token is invalid.

  Requests are now reaching Google (the Firebase AI Logic API enable worked)
  and being rejected at the door by App Check. Play Integrity cannot attest a
  `flutter run` build - the APK is not Play-signed - so a debug build pinned to
  AndroidProvider.playIntegrity fails every single call.

  This rewrites the FirebaseAppCheck.instance.activate(...) call so debug builds
  use AndroidProvider.debug and release builds keep playIntegrity.

  Enabling the provider is only half the job. Android then prints a one-time
  debug token to logcat which must be registered in the Firebase console before
  any call succeeds. Steps are printed at the end of this script.

  HOW THIS PATCH FINDS ITS TARGET
    main.dart has never been in the code dump, so instead of matching an exact
    string this script locates `FirebaseAppCheck.instance.activate(` and walks
    the parentheses to find the matching close. That survives whatever argument
    formatting is currently in the file. If the call is not found at all, the
    replacement block is printed for manual pasting.

  ALSO CHECKED (reported, not modified)
    Duplicate MIRI-CTX-04c debug harness. Two [CTX] lines and two Gemini calls
    per cycle have appeared in the last two logs - that is double quota burn
    against the 200/day cap once App Check clears.

  USAGE
    cd C:\Users\Charmagne\ecm
    powershell -ExecutionPolicy Bypass -File .\Apply-MiriAppCheckDebug.ps1
    powershell -ExecutionPolicy Bypass -File .\Apply-MiriAppCheckDebug.ps1 -WhatIfOnly

================================================================================
#>

[CmdletBinding()]
param(
    [string] $ProjectRoot = (Get-Location).Path,
    [switch] $WhatIfOnly
)

$ErrorActionPreference = 'Stop'

function Write-Head($text) {
    Write-Host ""
    Write-Host ("=" * 74) -ForegroundColor DarkCyan
    Write-Host "  $text" -ForegroundColor Cyan
    Write-Host ("=" * 74) -ForegroundColor DarkCyan
}
function Write-Ok($text)   { Write-Host "  [ OK ]  $text" -ForegroundColor Green }
function Write-Skip($text) { Write-Host "  [SKIP]  $text" -ForegroundColor DarkGray }
function Write-Warn2($text){ Write-Host "  [WARN]  $text" -ForegroundColor Yellow }
function Write-Fail($text) { Write-Host "  [FAIL]  $text" -ForegroundColor Red }

$MainDart = Join-Path $ProjectRoot 'lib\main.dart'

Write-Head "MIRI  -  App Check debug provider  (MIRI-CTX-04d)"
Write-Host "  Target : $MainDart"
Write-Host "  Mode   : $(if ($WhatIfOnly) { 'DRY RUN - nothing will be written' } else { 'APPLY' })"

if (-not (Test-Path $MainDart)) {
    Write-Fail "lib\main.dart not found. Run this from the ecm project root."
    exit 1
}

# ------------------------------------------------------------------- read --

$raw     = [System.IO.File]::ReadAllText($MainDart)
$wasCrlf = $raw.Contains("`r`n")
$text    = $raw -replace "`r`n", "`n"

# ------------------------------------------------------------------ backup --

Write-Head "STEP 0  -  Backup"

if (-not $WhatIfOnly) {
    $stamp     = Get-Date -Format 'yyyyMMdd_HHmmss'
    $backupDir = Join-Path $ProjectRoot ".miri_backup_$stamp"
    $dest      = Join-Path $backupDir 'lib\main.dart'
    New-Item -ItemType Directory -Force -Path (Split-Path -Parent $dest) | Out-Null
    Copy-Item $MainDart $dest -Force
    Write-Ok "backed up lib\main.dart"
    Write-Host "  Restore with: Copy-Item '$backupDir\*' -Destination . -Recurse -Force" -ForegroundColor DarkGray
} else {
    Write-Skip "dry run - no backup taken"
}

# ============================================================================
#  STEP 1  -  ensure kDebugMode is available
# ============================================================================

Write-Head "STEP 1  -  foundation import (kDebugMode)"

if ($text -match "import\s+'package:flutter/foundation\.dart'") {
    Write-Skip "foundation.dart already imported"
} elseif ($text -match "import\s+'package:flutter/material\.dart';") {
    $text = $text -replace `
        "import\s+'package:flutter/material\.dart';", `
        "import 'package:flutter/material.dart';`nimport 'package:flutter/foundation.dart';"
    Write-Ok "added foundation.dart import (kDebugMode)"
} else {
    Write-Warn2 "could not place the foundation.dart import - add it by hand:"
    Write-Host "          import 'package:flutter/foundation.dart';" -ForegroundColor Yellow
}

# ============================================================================
#  STEP 2  -  rewrite the activate() call
# ============================================================================

Write-Head "STEP 2  -  FirebaseAppCheck.instance.activate()"

$replacement = @'
FirebaseAppCheck.instance.activate(
    // MIRI-CTX-04d: Play Integrity cannot attest a `flutter run` build - the
    // APK is not Play-signed - so a debug build pinned to playIntegrity fails
    // every call with "Firebase App Check token is invalid".
    //
    // Debug builds use the debug provider, whose one-time token must be
    // registered in Firebase console > App Check > Manage debug tokens.
    // Release builds keep Play Integrity, which is the real enforcement.
    androidProvider:
        kDebugMode ? AndroidProvider.debug : AndroidProvider.playIntegrity,
  )
'@

if ($text -match 'MIRI-CTX-04d') {
    Write-Skip "already applied"
}
elseif (-not $text.Contains('FirebaseAppCheck.instance.activate')) {
    Write-Fail "FirebaseAppCheck.instance.activate( not found in main.dart."
    Write-Host ""
    Write-Host "  Paste this yourself, inside main(), after Firebase.initializeApp():" -ForegroundColor Yellow
    Write-Host ""
    Write-Host "  await $replacement;" -ForegroundColor White
    Write-Host ""
    Write-Warn2 "Also confirm firebase_app_check is imported:"
    Write-Host "          import 'package:firebase_app_check/firebase_app_check.dart';" -ForegroundColor Yellow
}
else {
    $marker = 'FirebaseAppCheck.instance.activate'
    $idx    = $text.IndexOf($marker)
    $open   = $text.IndexOf('(', $idx + $marker.Length)

    if ($open -lt 0) {
        Write-Fail "found the call name but no opening parenthesis. File untouched."
    }
    else {
        # Walk parentheses to the matching close so whatever argument
        # formatting is currently there gets replaced as one unit.
        $depth = 0
        $end   = -1
        for ($i = $open; $i -lt $text.Length; $i++) {
            $c = $text[$i]
            if ($c -eq '(') { $depth++ }
            elseif ($c -eq ')') {
                $depth--
                if ($depth -eq 0) { $end = $i; break }
            }
        }

        if ($end -lt 0) {
            Write-Fail "unbalanced parentheses after activate( - file untouched."
        }
        else {
            $old = $text.Substring($idx, $end - $idx + 1)

            Write-Host "  Replacing:" -ForegroundColor DarkGray
            ($old -split "`n") | ForEach-Object {
                Write-Host "    $_" -ForegroundColor DarkGray
            }

            $text = $text.Substring(0, $idx) + $replacement.Trim() + $text.Substring($end + 1)
            Write-Ok "activate() now selects the provider by build mode"
        }
    }
}

# ============================================================================
#  STEP 3  -  duplicate harness check (report only)
# ============================================================================

Write-Head "STEP 3  -  Duplicate debug harness check"

$harnessCount = ([regex]::Matches($text, [regex]::Escape('MIRI-CTX-04c debug harness'))).Count
$timerCount   = ([regex]::Matches($text, [regex]::Escape('Timer.periodic'))).Count

Write-Host "  MIRI-CTX-04c debug harness blocks : $harnessCount"
Write-Host "  Timer.periodic calls              : $timerCount"

if ($harnessCount -gt 1 -or $timerCount -gt 1) {
    Write-Warn2 "More than one harness/timer found. That is why every cycle logs two"
    Write-Warn2 "[CTX] lines and fires two Gemini calls - double quota burn against"
    Write-Warn2 "the 200/day cap. Delete the extra block by hand; this script will"
    Write-Warn2 "not guess which one to remove."
} elseif ($harnessCount -eq 1) {
    Write-Ok "exactly one harness block"
} else {
    Write-Warn2 "no MIRI-CTX-04c harness found in main.dart - if [CTX] lines are"
    Write-Warn2 "still appearing, the duplicate lives somewhere else."
}

# ------------------------------------------------------------------- write --

if (-not $WhatIfOnly) {
    $out = if ($wasCrlf) { $text -replace "`n", "`r`n" } else { $text }
    [System.IO.File]::WriteAllText($MainDart, $out, (New-Object System.Text.UTF8Encoding $false))
}

# ============================================================================
#  NEXT
# ============================================================================

Write-Head "NEXT  -  register the debug token"

Write-Host @"

  The provider change alone will NOT fix the error. Android generates a
  one-time debug token that must be allow-listed first.

  1. Rebuild and launch:
         flutter run

  2. In a second terminal, capture the token:
         adb logcat -c
         adb logcat -s DebugAppCheckProvider:D

     Relaunch the app. Look for a line containing a UUID and text about
     entering it into the App Check debug tokens list.

     NOTHING PRINTS? The token was generated on an earlier launch and is not
     re-emitted. Uninstall the app and reinstall to force a new one:
         adb uninstall com.example.ecm
         flutter run

  3. Register it:
         Firebase console > App Check > your Android app
         > three-dot menu > Manage debug tokens > Add debug token
     Paste the UUID, give it a name like "Edrian OPPO CPH2037", save.
     Allow a minute or so to propagate.

  4. Re-run and watch:
         adb logcat -c
         adb logcat MiriContent:V flutter:I *:S

  WHAT SUCCESS LOOKS LIKE

     [CTX] verdict -> gemini: off-track (entertainment, 91%, 640ms)

     Record that latency against the 2,000 ms timeout - it is the number
     Phase 3 needs and a real measurement for the defense.

  STILL BROKEN AFTER THIS?

     "App Check token is invalid" persisting  -> token not registered, or
        registered against the wrong app entry in the console. Check the
        package name on the App Check app matches com.example.ecm.

     "UnsupportedUserLocation"  -> the Philippines is not a supported region
        for the chosen provider. Every verdict would silently fall back to
        the local lexicon from then on. Tell me if you see this.

  A NOTE ON THE DEBUG TOKEN

     It bypasses attestation entirely. Never commit it, never ship a build
     with the debug provider forced on, and delete stale tokens from the
     console when a device is retired. The kDebugMode guard above is what
     keeps it out of your release build.

"@ -ForegroundColor Gray

if ($WhatIfOnly) {
    Write-Host "  DRY RUN COMPLETE - no files were modified." -ForegroundColor Yellow
}
