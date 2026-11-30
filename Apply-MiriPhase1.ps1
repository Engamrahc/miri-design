<#
================================================================================
  MIRI  -  PHASE 1 PATCH  (MIRI-CTX-04)
  Content extraction scaffolding + view-ID probe
================================================================================

  WHAT THIS SCRIPT DOES
    1. Creates  android/app/src/main/res/xml/accessibility_service_config.xml
       with an explicit packageNames allowlist (OS-level filtering).
    2. Inspects AndroidManifest.xml and reports/patches the
       android:accessibilityServiceConfig meta-data wiring.
    3. Creates  MiriContentExtractor.kt  - bounded, budgeted node traversal
       plus a one-shot PROBE mode for discovering real view IDs.
    4. Patches  MiriAccessibilityService.kt  - hooks the extractor in.
    5. Patches  MainActivity.kt  - adds the getContentSignal /
       setContentAwarenessEnabled / setContentProbeEnabled channel methods.

  SAFETY
    * Full timestamped backup before any write.
    * Every patch is idempotent - re-running is a no-op.
    * Any anchor that fails to match aborts that file cleanly and reports it.

  USAGE
    cd C:\Users\Charmagne\ecm
    powershell -ExecutionPolicy Bypass -File .\Apply-MiriPhase1.ps1

    Dry run (shows what would change, writes nothing):
    powershell -ExecutionPolicy Bypass -File .\Apply-MiriPhase1.ps1 -WhatIfOnly

================================================================================
#>

[CmdletBinding()]
param(
    [string] $ProjectRoot = (Get-Location).Path,
    [switch] $WhatIfOnly
)

$ErrorActionPreference = 'Stop'
$script:Failures = @()
$script:Changed  = @()
$script:Skipped  = @()

# ------------------------------------------------------------------ helpers --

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

# Reads a file, normalising CRLF -> LF so anchors match regardless of how the
# file was last saved. Returns the text plus the original newline style so we
# can write it back exactly as we found it (keeps your git diff clean).
function Read-Normalized($path) {
    $raw = [System.IO.File]::ReadAllText($path)
    $wasCrlf = $raw.Contains("`r`n")
    return @{
        Text    = $raw -replace "`r`n", "`n"
        WasCrlf = $wasCrlf
    }
}

function Write-Denormalized($path, $text, $wasCrlf) {
    if ($WhatIfOnly) { return }
    $out = if ($wasCrlf) { $text -replace "`n", "`r`n" } else { $text }
    [System.IO.File]::WriteAllText($path, $out, (New-Object System.Text.UTF8Encoding $false))
}

# Applies one anchored insertion. Idempotent via $marker.
function Invoke-Patch {
    param(
        [string] $Path,
        [string] $Label,
        [string] $Marker,   # if present in the file, patch is already applied
        [string] $Anchor,   # exact text to find
        [string] $Replace   # text to substitute for the anchor
    )

    if (-not (Test-Path $Path)) {
        Write-Fail "$Label - file not found: $Path"
        $script:Failures += $Label
        return
    }

    $f = Read-Normalized $Path

    if ($f.Text.Contains($Marker)) {
        Write-Skip "$Label - already applied"
        $script:Skipped += $Label
        return
    }

    $anchorLf = $Anchor -replace "`r`n", "`n"
    $count = ([regex]::Matches($f.Text, [regex]::Escape($anchorLf))).Count

    if ($count -eq 0) {
        Write-Fail "$Label - anchor not found. File left untouched."
        Write-Host "          Anchor was:" -ForegroundColor DarkGray
        ($anchorLf -split "`n") | Select-Object -First 3 | ForEach-Object {
            Write-Host "            $_" -ForegroundColor DarkGray
        }
        $script:Failures += $Label
        return
    }
    if ($count -gt 1) {
        Write-Fail "$Label - anchor matched $count times (must be unique). File left untouched."
        $script:Failures += $Label
        return
    }

    $new = $f.Text.Replace($anchorLf, ($Replace -replace "`r`n", "`n"))
    Write-Denormalized $Path $new $f.WasCrlf
    Write-Ok "$Label"
    $script:Changed += $Label
}

function New-FileSafe {
    param([string] $Path, [string] $Content, [string] $Label)

    $dir = Split-Path -Parent $Path
    if (-not (Test-Path $dir)) {
        if (-not $WhatIfOnly) { New-Item -ItemType Directory -Force -Path $dir | Out-Null }
        Write-Ok "created directory $dir"
    }

    if (Test-Path $Path) {
        $existing = [System.IO.File]::ReadAllText($Path)
        if ($existing.Contains("MIRI-CTX-04")) {
            Write-Skip "$Label - already present"
            $script:Skipped += $Label
            return
        }
        Write-Warn2 "$Label - file exists and is NOT ours. Writing .miri-new alongside it."
        $Path = "$Path.miri-new"
    }

    if (-not $WhatIfOnly) {
        [System.IO.File]::WriteAllText($Path, ($Content -replace "`n", "`r`n"),
            (New-Object System.Text.UTF8Encoding $false))
    }
    Write-Ok "$Label -> $Path"
    $script:Changed += $Label
}

# ------------------------------------------------------------------- paths --

Set-Location $ProjectRoot

$KotlinDir   = Join-Path $ProjectRoot 'android\app\src\main\kotlin\ph\edu\uc\miri'
$ResXmlDir   = Join-Path $ProjectRoot 'android\app\src\main\res\xml'
$ManifestPth = Join-Path $ProjectRoot 'android\app\src\main\AndroidManifest.xml'
$SvcPath     = Join-Path $KotlinDir 'MiriAccessibilityService.kt'
$MainPath    = Join-Path $KotlinDir 'MainActivity.kt'
$ExtractPath = Join-Path $KotlinDir 'MiriContentExtractor.kt'
$ConfigPath  = Join-Path $ResXmlDir 'accessibility_service_config.xml'

Write-Head "MIRI Phase 1  (MIRI-CTX-04)  -  content extraction scaffolding"
Write-Host "  Project root : $ProjectRoot"
Write-Host "  Mode         : $(if ($WhatIfOnly) { 'DRY RUN - nothing will be written' } else { 'APPLY' })"

foreach ($p in @($SvcPath, $MainPath)) {
    if (-not (Test-Path $p)) {
        Write-Fail "Required file missing: $p"
        Write-Host "  Are you running this from the ecm project root?" -ForegroundColor Red
        exit 1
    }
}

# ------------------------------------------------------------------ backup --

Write-Head "STEP 0  -  Backup"

if (-not $WhatIfOnly) {
    $stamp     = Get-Date -Format 'yyyyMMdd_HHmmss'
    $backupDir = Join-Path $ProjectRoot ".miri_backup_$stamp"
    New-Item -ItemType Directory -Force -Path $backupDir | Out-Null

    foreach ($f in @($SvcPath, $MainPath, $ManifestPth, $ConfigPath)) {
        if (Test-Path $f) {
            $rel  = $f.Substring($ProjectRoot.Length).TrimStart('\')
            $dest = Join-Path $backupDir $rel
            New-Item -ItemType Directory -Force -Path (Split-Path -Parent $dest) | Out-Null
            Copy-Item $f $dest -Force
            Write-Ok "backed up $rel"
        }
    }
    Write-Host "  Restore with: Copy-Item '$backupDir\*' -Destination . -Recurse -Force" -ForegroundColor DarkGray
} else {
    Write-Skip "dry run - no backup taken"
}

# ============================================================================
#  STEP 1  -  accessibility_service_config.xml
# ============================================================================

Write-Head "STEP 1  -  Accessibility service config (OS-level package allowlist)"

$configXml = @'
<?xml version="1.0" encoding="utf-8"?>
<!--
  MIRI-CTX-04  -  Accessibility service configuration

  THE ALLOWLIST IS THE PRIVACY ARCHITECTURE.

  android:packageNames instructs the Android framework to deliver
  accessibility events to this service ONLY for the packages named below.
  Events from every other installed app - banking, messaging, health,
  password managers - are never dispatched to MIRI's process at all.

  This is a structural guarantee enforced by the OS, not a behavioural
  promise enforced by our own if-statements. That distinction is the
  defensible core of the privacy claim in Ch.3.

  TWO SEPARATE LISTS EXIST. DO NOT CONFUSE THEM:

    1. THIS list  - every app MIRI observes BEHAVIOURALLY (foreground
       changes, idle time, scroll rhythm). Metadata only. Roughly the 16
       apps in the student's daily rotation.

    2. MiriContentExtractor.CONTENT_PACKAGES - the far narrower set whose
       screen TEXT may be read. Currently YouTube and Chrome only.

  An app in list 1 but not list 2 is observed but never read.

  EDIT THIS LIST to match the student's actual app inventory. Anything
  omitted here becomes invisible to MIRI entirely, including for idle
  detection - so removing an app is a real functional trade-off, not a
  free privacy win.
-->
<accessibility-service
    xmlns:android="http://schemas.android.com/apk/res/android"

    android:accessibilityEventTypes="typeWindowStateChanged|typeViewClicked|typeViewScrolled|typeViewTextChanged"
    android:accessibilityFeedbackType="feedbackGeneric"

    android:accessibilityFlags="flagReportViewIds|flagRetrieveInteractiveWindows|flagIncludeNotImportantViews"

    android:canRetrieveWindowContent="true"

    android:notificationTimeout="500"

    android:packageNames="com.google.android.youtube,com.android.chrome,cn.wps.moffice_eng,com.microsoft.office.word,com.microsoft.office.excel,com.microsoft.office.powerpoint,com.google.android.apps.docs,com.google.android.apps.docs.editors.docs,com.google.android.apps.docs.editors.sheets,com.google.android.apps.docs.editors.slides,com.adobe.reader,com.notion.id,com.evernote,com.google.android.keep,com.spotify.music,com.instagram.android,com.zhiliaoapp.musically,com.facebook.katana"

    android:description="@string/accessibility_service_description"
    android:settingsActivity="ph.edu.uc.miri.MainActivity" />
'@

New-FileSafe -Path $ConfigPath -Content $configXml -Label "accessibility_service_config.xml"

# ---- manifest wiring check -------------------------------------------------

Write-Host ""
Write-Host "  Checking AndroidManifest wiring..." -ForegroundColor DarkCyan

if (-not (Test-Path $ManifestPth)) {
    Write-Fail "AndroidManifest.xml not found at $ManifestPth"
    $script:Failures += "manifest check"
} else {
    $mf = Read-Normalized $ManifestPth

    if ($mf.Text -match 'android:resource="@xml/accessibility_service_config"') {
        Write-Ok "manifest already references @xml/accessibility_service_config"
        $script:Skipped += "manifest wiring"
    }
    elseif ($mf.Text -match 'accessibilityservice\.AccessibilityService') {
        Write-Warn2 "Service is declared but has NO accessibilityServiceConfig meta-data."
        Write-Warn2 "Without it the packageNames allowlist has no effect at all."
        Write-Host ""
        Write-Host "  Add this INSIDE the <service> block for MiriAccessibilityService:" -ForegroundColor Yellow
        Write-Host ""
        Write-Host '      <meta-data' -ForegroundColor White
        Write-Host '          android:name="android.accessibilityservice"' -ForegroundColor White
        Write-Host '          android:resource="@xml/accessibility_service_config" />' -ForegroundColor White
        Write-Host ""
        Write-Host "  Also confirm the service has:" -ForegroundColor Yellow
        Write-Host '      android:permission="android.permission.BIND_ACCESSIBILITY_SERVICE"' -ForegroundColor White
        Write-Host '      android:exported="true"' -ForegroundColor White
        Write-Host ""
        Write-Host "  And add to res/values/strings.xml:" -ForegroundColor Yellow
        Write-Host '      <string name="accessibility_service_description">MIRI observes which app is' -ForegroundColor White
        Write-Host '      in the foreground and how long it has been idle, so your focus companion' -ForegroundColor White
        Write-Host '      can respond to your study session.</string>' -ForegroundColor White
        Write-Host ""
        Write-Warn2 "This edit is left manual on purpose - manifest structure varies and a"
        Write-Warn2 "botched regex here breaks your build. It is a 30-second paste."
        $script:Failures += "manifest wiring (MANUAL - see above)"
    }
    else {
        Write-Fail "Could not find an accessibility service declaration in the manifest."
        Write-Fail "MiriAccessibilityService may not be registered at all - check this first."
        $script:Failures += "manifest wiring"
    }
}

# ============================================================================
#  STEP 2  -  MiriContentExtractor.kt  (new file)
# ============================================================================

Write-Head "STEP 2  -  MiriContentExtractor.kt"

$extractorKt = @'
package ph.edu.uc.miri

import android.accessibilityservice.AccessibilityService
import android.util.Log
import android.view.accessibility.AccessibilityNodeInfo
import java.util.ArrayDeque
import java.util.concurrent.ConcurrentHashMap

/**
 * MIRI-CTX-04  -  Bounded screen-content extraction.
 *
 * WHY THIS EXISTS
 * ---------------
 * A YouTube lecture and a YouTube gaming video are the same package. No
 * behavioural feature in the 7-feature vector can separate them, and no
 * app-switch event fires between them. The only signal that differs is the
 * text on screen.
 *
 * WHY IT IS SHAPED LIKE THIS
 * --------------------------
 * Reading screen text is expensive and invasive, so every access is fenced:
 *
 *   * OFF BY DEFAULT. [contentAwarenessEnabled] starts false and is flipped
 *     only by an explicit user opt-in from the Settings tab.
 *   * PACKAGE FENCED TWICE. The OS only delivers events for packages in
 *     accessibility_service_config.xml; this class further narrows text
 *     reading to [CONTENT_PACKAGES].
 *   * TIME FENCED. One extraction per package per [EXTRACTION_COOLDOWN_MS].
 *   * WORK FENCED. Traversal aborts after [MAX_NODES] nodes or [MAX_DEPTH]
 *     levels, whichever comes first. It cannot stall the main thread.
 *   * SIZE FENCED. Captured text is truncated to [MAX_TITLE_LEN] chars.
 *     A title, never a transcript.
 *   * NOT PERSISTED. The captured string lives in one volatile field,
 *     is overwritten by the next extraction, and is never written to disk,
 *     to Firestore, or to a release-build log.
 *
 * PHASE 1 SCOPE
 * -------------
 * This file extracts and holds. It does not classify, does not call any
 * network, and does not override anything. Wiring into MiriStateEngine is
 * Phase 3.
 */
object MiriContentExtractor {

    private const val TAG = "MiriContent"

    // -- Fences ---------------------------------------------------------------

    /** Master opt-in. Flipped from Dart via MainActivity. Never true by default. */
    @Volatile
    var contentAwarenessEnabled: Boolean = false

    /**
     * MIRI-PROBE mode. Dumps viewIdResourceName for on-screen nodes so the real
     * resource IDs can be read off logcat on the target device.
     *
     * DEVELOPMENT ONLY. This logs screen text. It must be false in any build
     * that leaves the developer's own handset, and it is independent of
     * [contentAwarenessEnabled] on purpose so it can never be reached by a
     * user-facing toggle.
     */
    @Volatile
    var probeEnabled: Boolean = false

    /**
     * The narrow set whose text may be read. This is NOT the same list as
     * packageNames in accessibility_service_config.xml, which is wider and
     * governs behavioural observation only.
     */
    val CONTENT_PACKAGES: Set<String> = setOf(
        "com.google.android.youtube",
        "com.android.chrome"
    )

    private const val EXTRACTION_COOLDOWN_MS = 8_000L
    private const val MAX_DEPTH              = 8
    private const val MAX_NODES              = 150
    private const val MAX_TITLE_LEN          = 120
    private const val MIN_TITLE_LEN          = 4
    private const val RECENT_HASH_CAPACITY   = 50

    /**
     * Candidate view IDs per package, tried in order before falling back to a
     * bounded tree walk.
     *
     * THESE ARE UNVERIFIED GUESSES. Resource IDs change between app versions
     * and between OEM builds. Run PROBE mode on the target device, read the
     * real IDs off logcat, and replace this map before trusting the fast path.
     * The BFS fallback below works regardless, just more slowly.
     */
    private val CANDIDATE_VIEW_IDS: Map<String, List<String>> = mapOf(
        "com.google.android.youtube" to listOf(
            "com.google.android.youtube:id/title",
            "com.google.android.youtube:id/video_title",
            "com.google.android.youtube:id/player_video_title_view"
        ),
        "com.android.chrome" to listOf(
            "com.android.chrome:id/url_bar",
            "com.android.chrome:id/title_bar"
        )
    )

    // -- State ----------------------------------------------------------------

    private val lastExtractAt = ConcurrentHashMap<String, Long>()
    private val recentHashes  = ArrayDeque<Int>()

    @Volatile private var currentTitle: String = ""
    @Volatile private var currentTitlePackage: String = ""
    @Volatile private var currentTitleAt: Long = 0L
    @Volatile private var currentTitleSource: String = ""

    /** Diagnostics for the AI Decision Trail. Counters only, never content. */
    @Volatile private var extractionAttempts: Int = 0
    @Volatile private var extractionHits: Int = 0
    @Volatile private var lastDurationMs: Long = 0L
    @Volatile private var lastNodesVisited: Int = 0

    // -- Entry point ----------------------------------------------------------

    /**
     * Called from MiriAccessibilityService on TYPE_WINDOW_STATE_CHANGED.
     * Returns immediately - and does no work at all - unless every fence passes.
     */
    fun onWindowStateChanged(service: AccessibilityService, packageName: String) {
        if (!contentAwarenessEnabled && !probeEnabled) return
        if (packageName !in CONTENT_PACKAGES) return

        val now  = System.currentTimeMillis()
        val last = lastExtractAt[packageName] ?: 0L
        if (now - last < EXTRACTION_COOLDOWN_MS) return
        lastExtractAt[packageName] = now

        val root = try {
            service.rootInActiveWindow
        } catch (e: Exception) {
            Log.w(TAG, "rootInActiveWindow unavailable: " + e.message)
            null
        } ?: return

        val startedAt = System.currentTimeMillis()
        extractionAttempts++

        try {
            if (probeEnabled) {
                runProbe(root, packageName)
            }

            val found = findByViewId(root, packageName) ?: findByTraversal(root)

            lastDurationMs = System.currentTimeMillis() - startedAt

            if (found == null) {
                Log.i(TAG, "no title found  pkg=" + packageName +
                        "  nodes=" + lastNodesVisited + "  ms=" + lastDurationMs)
                return
            }

            val cleaned = clean(found.first)
            if (cleaned.length < MIN_TITLE_LEN) return

            val hash = cleaned.hashCode()
            synchronized(recentHashes) {
                if (recentHashes.contains(hash)) return
                recentHashes.addLast(hash)
                while (recentHashes.size > RECENT_HASH_CAPACITY) recentHashes.removeFirst()
            }

            currentTitle        = cleaned
            currentTitlePackage = packageName
            currentTitleAt      = now
            currentTitleSource  = found.second
            extractionHits++

            // Release builds log the hash, never the text. Probe mode is the
            // only path that prints content, and it is developer-gated.
            if (probeEnabled) {
                Log.i(TAG, "EXTRACTED pkg=" + packageName + "  via=" + found.second +
                        "  ms=" + lastDurationMs + "  text=\"" + cleaned + "\"")
            } else {
                Log.i(TAG, "extracted pkg=" + packageName + "  via=" + found.second +
                        "  hash=" + hash + "  len=" + cleaned.length +
                        "  nodes=" + lastNodesVisited + "  ms=" + lastDurationMs)
            }
        } catch (e: Exception) {
            Log.w(TAG, "extraction failed: " + e.message)
        } finally {
            recycleQuietly(root)
        }
    }

    // -- Fast path: direct view-ID lookup -------------------------------------

    private fun findByViewId(
        root: AccessibilityNodeInfo,
        packageName: String
    ): Pair<String, String>? {
        val candidates = CANDIDATE_VIEW_IDS[packageName] ?: return null

        for (id in candidates) {
            val nodes = try {
                root.findAccessibilityNodeInfosByViewId(id)
            } catch (e: Exception) {
                null
            } ?: continue

            try {
                for (n in nodes) {
                    val t = n?.text?.toString()
                    if (!t.isNullOrBlank()) {
                        return Pair(t, "viewId:" + id.substringAfterLast('/'))
                    }
                }
            } finally {
                nodes.forEach { recycleQuietly(it) }
            }
        }
        return null
    }

    // -- Fallback: bounded breadth-first walk ---------------------------------

    /**
     * Breadth-first rather than depth-first: titles sit shallow, and BFS lets
     * the node budget expire on the deep, irrelevant subtrees instead of
     * burning it on the first one it happens to descend into.
     */
    private fun findByTraversal(root: AccessibilityNodeInfo): Pair<String, String>? {
        val queue   = ArrayDeque<Pair<AccessibilityNodeInfo, Int>>()
        var visited = 0
        var best: String? = null

        queue.addLast(Pair(root, 0))

        while (queue.isNotEmpty() && visited < MAX_NODES) {
            val (node, depth) = queue.removeFirst()
            visited++

            if (depth > MAX_DEPTH) continue

            val text = try { node.text?.toString() } catch (e: Exception) { null }
            if (!text.isNullOrBlank() && text.length >= MIN_TITLE_LEN) {
                // Longest plausible string wins - titles beat button labels
                // and timestamps without needing a per-app rule.
                if (best == null || text.length > best!!.length) {
                    best = text
                }
            }

            val childCount = try { node.childCount } catch (e: Exception) { 0 }
            for (i in 0 until childCount) {
                if (visited >= MAX_NODES) break
                val child = try { node.getChild(i) } catch (e: Exception) { null }
                if (child != null) queue.addLast(Pair(child, depth + 1))
            }
        }

        lastNodesVisited = visited

        // Anything still queued was never inspected; release it.
        while (queue.isNotEmpty()) {
            val (n, _) = queue.removeFirst()
            if (n !== root) recycleQuietly(n)
        }

        return best?.let { Pair(it, "bfs:" + visited + "nodes") }
    }

    // -- PROBE ----------------------------------------------------------------

    /**
     * Dumps every node carrying a resource ID or text, shallow-first, so the
     * real view IDs for this device and app version can be read off logcat:
     *
     *     adb logcat -s MiriContent:I
     *
     * Enable from Dart:  SystemBridge.instance.setContentProbeEnabled(true)
     */
    private fun runProbe(root: AccessibilityNodeInfo, packageName: String) {
        Log.i(TAG, "---- PROBE START  pkg=" + packageName + " ----")

        val queue = ArrayDeque<Pair<AccessibilityNodeInfo, Int>>()
        queue.addLast(Pair(root, 0))
        var visited = 0

        while (queue.isNotEmpty() && visited < MAX_NODES) {
            val (node, depth) = queue.removeFirst()
            visited++
            if (depth > MAX_DEPTH) continue

            val vid  = try { node.viewIdResourceName } catch (e: Exception) { null }
            val text = try { node.text?.toString() } catch (e: Exception) { null }
            val cls  = try { node.className?.toString() } catch (e: Exception) { null }

            if (!vid.isNullOrBlank() || !text.isNullOrBlank()) {
                Log.i(TAG, "  d=" + depth +
                        "  id=" + (vid ?: "-") +
                        "  cls=" + (cls?.substringAfterLast('.') ?: "-") +
                        "  text=" + (text?.take(60) ?: "-"))
            }

            val childCount = try { node.childCount } catch (e: Exception) { 0 }
            for (i in 0 until childCount) {
                if (visited >= MAX_NODES) break
                val child = try { node.getChild(i) } catch (e: Exception) { null }
                if (child != null) queue.addLast(Pair(child, depth + 1))
            }
        }

        while (queue.isNotEmpty()) {
            val (n, _) = queue.removeFirst()
            if (n !== root) recycleQuietly(n)
        }

        Log.i(TAG, "---- PROBE END  nodes=" + visited + " ----")
    }

    // -- Accessors for MainActivity -------------------------------------------

    /**
     * Metadata about the last extraction. Deliberately contains NO text - this
     * is what the AI Decision Trail card renders, and it proves the mechanism
     * works without displaying what the student was reading.
     */
    fun getSignalMetadata(): Map<String, Any> = mapOf(
        "enabled"            to contentAwarenessEnabled,
        "probeEnabled"       to probeEnabled,
        "packageName"        to currentTitlePackage,
        "hasTitle"           to currentTitle.isNotEmpty(),
        "titleHash"          to currentTitle.hashCode(),
        "titleLength"        to currentTitle.length,
        "source"             to currentTitleSource,
        "capturedAt"         to currentTitleAt,
        "ageMs"              to (if (currentTitleAt == 0L) -1L
                                 else System.currentTimeMillis() - currentTitleAt),
        "extractionAttempts" to extractionAttempts,
        "extractionHits"     to extractionHits,
        "lastDurationMs"     to lastDurationMs,
        "lastNodesVisited"   to lastNodesVisited
    )

    /**
     * The captured title itself. Returns empty unless the user has opted in.
     *
     * PHASE 2 NOTE: this is the only method that hands screen text to Dart, and
     * it exists because firebase_ai is a Dart SDK - the string has to cross the
     * channel to reach Gemini. Whatever consumes it must hold it in a
     * non-persisted variable, must not log it in release, must not write it to
     * Firestore, and must clear it once the evaluation returns.
     */
    fun getTitleForEvaluation(): String =
        if (contentAwarenessEnabled) currentTitle else ""

    /** Wipes held content. Called on opt-out so nothing survives the toggle. */
    fun clear() {
        currentTitle        = ""
        currentTitlePackage = ""
        currentTitleAt      = 0L
        currentTitleSource  = ""
        synchronized(recentHashes) { recentHashes.clear() }
        lastExtractAt.clear()
        Log.i(TAG, "content state cleared")
    }

    private fun recycleQuietly(node: AccessibilityNodeInfo?) {
        if (node == null) return
        try {
            @Suppress("DEPRECATION")
            node.recycle()
        } catch (e: Exception) {
            // No-op on API 33+, and harmless if the node was already released.
        }
    }
}
'@

New-FileSafe -Path $ExtractPath -Content $extractorKt -Label "MiriContentExtractor.kt"

# ============================================================================
#  STEP 3  -  MiriAccessibilityService.kt
# ============================================================================

Write-Head "STEP 3  -  MiriAccessibilityService.kt"

Invoke-Patch `
    -Path   $SvcPath `
    -Label  "service: hook extractor into TYPE_WINDOW_STATE_CHANGED" `
    -Marker "MiriContentExtractor.onWindowStateChanged" `
    -Anchor @'
                broadcastAppChange(previous, pkgName, now)
            }
        }
'@ `
    -Replace @'
                broadcastAppChange(previous, pkgName, now)
            }

            // -- MIRI-CTX-04 -------------------------------------------------
            // Deliberately OUTSIDE the package-changed guard above. Navigating
            // from one YouTube video to the next never changes the package, so
            // a content check gated on app switches would miss exactly the case
            // this feature exists for.
            //
            // The extractor no-ops unless the user has opted in AND the package
            // is in its own narrow allowlist AND the per-package cooldown has
            // elapsed, so the common path costs three comparisons.
            MiriContentExtractor.onWindowStateChanged(this, pkgName)
        }
'@

# ============================================================================
#  STEP 4  -  MainActivity.kt
# ============================================================================

Write-Head "STEP 4  -  MainActivity.kt channel methods"

Invoke-Patch `
    -Path   $MainPath `
    -Label  "MainActivity: add content channel methods" `
    -Marker '"getContentSignal"' `
    -Anchor @'
                else -> result.notImplemented()
            }
        }
    }

    private fun setupUsageStatsChannel(flutterEngine: FlutterEngine) {
'@ `
    -Replace @'
                // -- MIRI-CTX-04 ---------------------------------------------
                // Metadata only: counters, hashes, timings. No screen text
                // crosses this call. Safe to display in the AI Decision Trail
                // and safe to leave enabled in release builds.
                "getContentSignal" -> {
                    result.success(MiriContentExtractor.getSignalMetadata())
                }

                // The captured title itself. Returns "" unless the user has
                // opted in. See the doc comment on getTitleForEvaluation for
                // the handling rules that apply to whatever receives this.
                "getContentTitle" -> {
                    result.success(MiriContentExtractor.getTitleForEvaluation())
                }

                // Master opt-in, driven by the Settings tab toggle
                // ("Cloud AI Context (Experimental)"). Turning it OFF wipes
                // any held content immediately rather than leaving it to be
                // overwritten by the next extraction.
                "setContentAwarenessEnabled" -> {
                    val enabled = call.argument<Boolean>("enabled") ?: false
                    MiriContentExtractor.contentAwarenessEnabled = enabled
                    if (!enabled) MiriContentExtractor.clear()
                    result.success(enabled)
                }

                // DEVELOPMENT ONLY - dumps view IDs and screen text to logcat
                // so real resource IDs can be discovered on the target device.
                // Never wire this to a user-facing control.
                "setContentProbeEnabled" -> {
                    val enabled = call.argument<Boolean>("enabled") ?: false
                    MiriContentExtractor.probeEnabled = enabled
                    result.success(enabled)
                }

                "clearContentState" -> {
                    MiriContentExtractor.clear()
                    result.success(null)
                }
                else -> result.notImplemented()
            }
        }
    }

    private fun setupUsageStatsChannel(flutterEngine: FlutterEngine) {
'@

# ============================================================================
#  SUMMARY
# ============================================================================

Write-Head "SUMMARY"

Write-Host "  Applied : $($script:Changed.Count)" -ForegroundColor Green
$script:Changed  | ForEach-Object { Write-Host "            $_" -ForegroundColor Green }

if ($script:Skipped.Count -gt 0) {
    Write-Host "  Skipped : $($script:Skipped.Count)  (already applied)" -ForegroundColor DarkGray
    $script:Skipped | ForEach-Object { Write-Host "            $_" -ForegroundColor DarkGray }
}

if ($script:Failures.Count -gt 0) {
    Write-Host ""
    Write-Host "  NEEDS ATTENTION : $($script:Failures.Count)" -ForegroundColor Red
    $script:Failures | ForEach-Object { Write-Host "            $_" -ForegroundColor Red }
    Write-Host ""
    Write-Host "  Nothing was half-written. Each failure above left its file untouched." -ForegroundColor Yellow
}

Write-Host ""
Write-Host ("-" * 74) -ForegroundColor DarkCyan
Write-Host "  NEXT STEPS  -  running the probe on the OPPO" -ForegroundColor Cyan
Write-Host ("-" * 74) -ForegroundColor DarkCyan
Write-Host @"

  1. Finish the manifest meta-data edit if STEP 1 flagged it. Nothing below
     works without it - the allowlist is inert until the manifest points at
     the config file.

  2. Rebuild and reinstall:
         flutter clean
         flutter pub get
         flutter run

  3. Re-enable MIRI in Android Settings > Accessibility. Changing the service
     config forces Android to drop the existing grant.

  4. Turn the probe on. Until the Settings toggle exists (Phase 4), do it from
     a debug button or a temporary line in main():

         const MethodChannel('com.example.ecm/accessibility')
             .invokeMethod('setContentProbeEnabled', {'enabled': true});

  5. Watch logcat, then open a YouTube video on the phone:

         adb logcat -c
         adb logcat -s MiriContent:I

  6. Read the PROBE dump. Find the line whose text is the video title and copy
     its id= value. Then replace the guesses in CANDIDATE_VIEW_IDS inside
     MiriContentExtractor.kt with what you actually saw.

  7. Repeat for Chrome with a tab open.

  8. TURN THE PROBE OFF. It logs screen text.

  WHAT TO REPORT BACK
     * The real view IDs for YouTube and Chrome.
     * The "ms=" and "nodes=" figures from a few extractions - those are your
       performance numbers for the defense, measured rather than claimed.
     * Whether ColorOS throttles the service after the screen locks. OPPO is
       aggressive about background services and you want to know now, not the
       night before.

"@ -ForegroundColor Gray

if ($WhatIfOnly) {
    Write-Host "  DRY RUN COMPLETE - no files were modified." -ForegroundColor Yellow
}
