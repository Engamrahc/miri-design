Write-Host ""
Write-Host "MIRI-SCROLL-01 - intra-app scroll rate (content-free Shorts signal)" -ForegroundColor Cyan

if (-not (Test-Path 'pubspec.yaml')) {
    Write-Host "  Not in the project root." -ForegroundColor Red
    return
}
$script:Fails = 0

function Patch-File {
    param([string]$Rel, [string]$Marker, [array]$Pairs)
    Write-Host ""
    Write-Host "[$Rel]" -ForegroundColor Cyan
    if (-not (Test-Path $Rel)) { Write-Host "  MISSING" -ForegroundColor Red; $script:Fails++; return }
    $full = (Convert-Path $Rel)
    $orig = [System.IO.File]::ReadAllText($full)
    $eol  = if ($orig.Contains("`r`n")) { "`r`n" } else { "`n" }
    $text = $orig.Replace("`r`n", "`n")
    if ($text.Contains($Marker)) { Write-Host "  already patched" -ForegroundColor Yellow; return }
    foreach ($p in $Pairs) {
        $n = ($text -split [regex]::Escape($p.Find)).Count - 1
        if ($n -ne 1) {
            Write-Host "  anchor '$($p.Label)' matched $n times - FILE LEFT UNTOUCHED" -ForegroundColor Red
            $script:Fails++; return
        }
    }
    Copy-Item -LiteralPath $full -Destination "$full.bak" -Force
    foreach ($p in $Pairs) { $text = $text.Replace($p.Find, $p.Replace); Write-Host "  - $($p.Label)" -ForegroundColor DarkGray }
    [System.IO.File]::WriteAllText($full, $text.Replace("`n", $eol))
    Write-Host "  patched (backup: $Rel.bak)" -ForegroundColor Green
}

# =====================================================================
# 1. Privacy hardening - declare that we CANNOT read screen content
# =====================================================================
Patch-File 'android\app\src\main\res\xml\accessibility_service_config.xml' 'MIRI-PRIVACY' @(
    @{
        Label   = 'canRetrieveWindowContent -> false'
        Find    = @'
    android:canRetrieveWindowContent="true"
'@
        Replace = @'
    android:canRetrieveWindowContent="false"
'@
    },
    @{
        Label   = 'document the choice'
        Find    = @'
<?xml version="1.0" encoding="utf-8"?>
'@
        Replace = @'
<?xml version="1.0" encoding="utf-8"?>
<!--
  MIRI-PRIVACY
  canRetrieveWindowContent is false ON PURPOSE. MIRI reads event types, package
  names and event timestamps only; it never reads window text, titles or URLs.
  With this flag off the service is INCAPABLE of retrieving screen content, so
  the privacy-first claim is enforced by the platform rather than by our own
  restraint. Anything that needs content (e.g. telling a YouTube lecture from a
  YouTube Short by its title) is out of scope for this study by construction.
-->
'@
    }
)

# =====================================================================
# 2. Scroll-gesture rate - the signal that separates Shorts from a lecture
# =====================================================================
Patch-File 'android\app\src\main\kotlin\ph\edu\uc\miri\MiriAccessibilityService.kt' 'MIRI-SCROLL-01' @(
    @{
        Label   = 'companion: gesture tracking'
        Find    = @'
        // Idle time of whatever is on screen right now, in ms; -1 if unknown.
        fun getCurrentIdleTimeMs(): Long = getIdleTimeMs(currentActivePackage)
'@
        Replace = @'
        // Idle time of whatever is on screen right now, in ms; -1 if unknown.
        fun getCurrentIdleTimeMs(): Long = getIdleTimeMs(currentActivePackage)

        // -- MIRI-SCROLL-01 --------------------------------------------------
        // YouTube Shorts and a YouTube lecture are the same package, so no
        // package-level signal can separate them and no app-switch event ever
        // fires when the student swipes from one into the other. What DOES
        // differ is the interaction rhythm: a lecture is minutes of near-zero
        // input, short-form feeds are a swipe every 15-30 s, indefinitely.
        //
        // We count scroll GESTURES, not scroll events - a single fling emits
        // dozens of TYPE_VIEW_SCROLLED events, so events within
        // SCROLL_COALESCE_MS of each other are treated as one gesture.
        //
        // This reads nothing but the event type, its package and its clock
        // time. No text, no titles, no URLs, no view IDs. It is the same class
        // of data as app_switch_rate, one level down - which is exactly why it
        // stays inside the study's privacy scope.
        private const val SCROLL_COALESCE_MS = 800L
        private const val SCROLL_WINDOW_MS = 60_000L

        private val scrollGestures = ConcurrentHashMap<String, ArrayList<Long>>()
        private val lastScrollAt = ConcurrentHashMap<String, Long>()

        fun recordScrollGesture(pkg: String, now: Long) {
            val last = lastScrollAt[pkg] ?: 0L
            lastScrollAt[pkg] = now
            if (now - last < SCROLL_COALESCE_MS) return // same fling, not a new gesture

            val list = scrollGestures.getOrPut(pkg) { ArrayList() }
            synchronized(list) {
                list.add(now)
                list.removeAll { now - it > SCROLL_WINDOW_MS }
                Log.i(
                    "MiriSurface",
                    "scroll pkg=" + pkg + "  gestures_per_min=" + list.size
                )
            }
        }

        /// Scroll gestures by [packageName] over the last 60 seconds.
        fun getScrollsPerMinute(packageName: String): Int {
            val list = scrollGestures[packageName] ?: return 0
            val now = System.currentTimeMillis()
            synchronized(list) {
                list.removeAll { now - it > SCROLL_WINDOW_MS }
                return list.size
            }
        }

        fun getCurrentScrollsPerMinute(): Int = getScrollsPerMinute(currentActivePackage)
'@
    },
    @{
        Label   = 'record gestures on scroll events'
        Find    = @'
            lastInteractionMap[pkgName] = System.currentTimeMillis()
'@
        Replace = @'
            val at = System.currentTimeMillis()
            lastInteractionMap[pkgName] = at

            // MIRI-SCROLL-01
            if (event.eventType == AccessibilityEvent.TYPE_VIEW_SCROLLED &&
                !isIgnoredPackage(pkgName)
            ) {
                recordScrollGesture(pkgName, at)
            }
'@
    }
)

# =====================================================================
# 3. Expose the rate to Dart through the existing ambient reading
# =====================================================================
Patch-File 'android\app\src\main\kotlin\ph\edu\uc\miri\MainActivity.kt' 'scrollsPerMinute' @(
    @{
        Label   = 'getAmbientContext: add scrollsPerMinute'
        Find    = @'
                            "lastForegroundChangeAt" to MiriAccessibilityService.lastForegroundChangeAt,
'@
        Replace = @'
                            "lastForegroundChangeAt" to MiriAccessibilityService.lastForegroundChangeAt,
                            "scrollsPerMinute" to MiriAccessibilityService.getCurrentScrollsPerMinute(),
'@
    }
)

Write-Host ""
if ($script:Fails -gt 0) {
    Write-Host " $script:Fails file(s) failed - not modified." -ForegroundColor Red
} else {
    Write-Host " Applied." -ForegroundColor Green
}
Write-Host ""
Write-Host " MEASURE BEFORE WE SET A THRESHOLD:" -ForegroundColor Cyan
Write-Host "   flutter run" -ForegroundColor White
Write-Host "   adb logcat -s MiriSurface" -ForegroundColor White
Write-Host ""
Write-Host "   1. Watch a normal YouTube video for 2 min  -> note gestures_per_min" -ForegroundColor DarkGray
Write-Host "   2. Swipe through Shorts for 2 min          -> note gestures_per_min" -ForegroundColor DarkGray
Write-Host "   3. Scroll a PDF / WPS doc for 2 min        -> note gestures_per_min" -ForegroundColor DarkGray
Write-Host ""
Write-Host " Paste those three numbers. Step 3 matters most - it is the false" -ForegroundColor DarkGray
Write-Host " positive that would nag a student who is genuinely reading." -ForegroundColor DarkGray
