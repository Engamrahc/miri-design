package ph.edu.uc.miri

import android.accessibilityservice.AccessibilityService
import android.content.Context
import android.content.Intent
import android.graphics.Rect
// MIRI-LOG-01: android.util.Log is shimmed at the foot of this file.
import android.view.accessibility.AccessibilityNodeInfo
import java.util.ArrayDeque
import java.util.concurrent.ConcurrentHashMap

/**
 * MIRI-CTX-04  —  Bounded screen-content extraction with geometric surface
 * classification.
 *
 * REVISION MIRI-CTX-04f & MIRI-CTX-04i
 * ---------------------------------------
 *  1. OPT-IN IS PERSISTED. [contentAwarenessEnabled] is persisted in SharedPreferences.
 *  2. EVERY EARLY RETURN NAMES ITSELF. [lastSkipReason] logic ensures visibility.
 *  3. VIEW-ID FAST PATH. BFS walk is capped at 800 nodes; common views check ID immediately.
 *  4. PUSH ON CHANGE. Intent sent to dart to rapidly react.
 *  5. USER-EDITABLE APP SELECTION. [contentPackages] is now a mutable Set saved to Prefs.
 */
object MiriContentExtractor {

    private const val TAG = "MiriContent"

    /** Bump in BOTH this file and content_fallback.dart on any noise change. */
    const val NOISE_RULES_VERSION = 4

    /** Package-scoped. Carries no payload — Dart re-reads getContentSignal. */
    const val ACTION_CONTENT_TITLE_CHANGED = "ph.edu.uc.miri.ACTION_CONTENT_TITLE_CHANGED"

    private const val PREFS_NAME  = "miri_prefs"
    private const val KEY_ENABLED = "content_awareness_enabled"
    private const val KEY_PACKAGES = "content_packages"

    // ════ Fences ══════════════════════════════════════════════════════════════════════════════════════════════════════════════════════════════

    @Volatile
    var contentAwarenessEnabled: Boolean = false
        private set

    @Volatile
    var probeEnabled: Boolean = false

    @Volatile
    var prefsLoaded: Boolean = false
        private set

    /**
     * The dynamic set of apps whose text may be read. Editable by the student.
     * Seeded with YT, Chrome, and TikTok.
     */
    @Volatile
    var contentPackages: Set<String> = setOf(
        "com.google.android.youtube",
        "com.android.chrome",
        "com.zhiliaoapp.musically",      // TikTok — global build
        "com.ss.android.ugc.trill"       // TikTok — some SEA/PH builds
    )
        private set

    private val TIKTOK_PACKAGES: Set<String> = setOf(
        "com.zhiliaoapp.musically",
        "com.ss.android.ugc.trill"
    )

    // MIRI-PERF-03 - one floor per signal class, not one floor for everything.
    //   state  : the activity actually changed. Cheapest possible gate.
    //   scroll : a Shorts/feed swipe. Real content change, but bursty.
    //   content: a redraw. Most of these are noise, so it keeps the long gate.
    private const val COOLDOWN_MS     = 3_000L
    private const val STATE_FLOOR_MS  = 800L
    private const val SCROLL_FLOOR_MS = 1_800L

    // After a confirmed FEED miss there is nothing to find until the surface
    // changes. Stop paying 500 ms of BFS to learn that twice a second.
    private const val FEED_BACKOFF_MS = 20_000L

    private const val MIN_USEFUL_NODES = 60
    private const val MAX_NODES       = 500
    private const val MAX_DEPTH       = 40
    private const val MAX_TITLE_LEN   = 120
    private const val MIN_TITLE_LEN   = 4
    private const val MAX_CANDIDATE   = 140
    private const val RECENT_HASHES   = 50

    private const val TITLE_BAND_PX   = 260
    private const val TITLE_BAND_WIDE = 600
    private const val TITLE_TTL_MS    = 300_000L

    // ════ View IDs (verified on OPPO CPH2037 / ColorOS) ══════════════════════════════

    private const val YT_PLAYER = "com.google.android.youtube:id/watch_player"
    private const val YT_FLOATY = "com.google.android.youtube:id/floaty_bar_controls_view"
    private const val YT_LOGO   = "com.google.android.youtube:id/youtube_logo"
    private const val YT_TITLE  = "com.google.android.youtube:id/title"

    private const val CHROME_URL_BAR = "com.android.chrome:id/url_bar"

    private val YT_FAST_IDS = listOf(
        YT_PLAYER,
        YT_FLOATY,
        YT_LOGO,
        YT_TITLE,
        "com.google.android.youtube:id/playlist_panel_video_item",
        "com.google.android.youtube:id/equalizer",
        "com.google.android.youtube:id/ad_progress_text",
        "com.google.android.youtube:id/ad_details_container_layout",
        "com.google.android.youtube:id/player_learn_more_button",
        "com.google.android.youtube:id/reel_player_page_container"  
    )

    private val CHROME_FAST_IDS = listOf(
        CHROME_URL_BAR,
        "com.android.chrome:id/title_bar"
    )

    private val TIKTOK_FAST_IDS = listOf(
        "com.zhiliaoapp.musically:id/desc",
        "com.zhiliaoapp.musically:id/title",
        "com.ss.android.ugc.trill:id/desc",
        "com.ss.android.ugc.trill:id/title"
    )

    private val TIKTOK_NOISE_EXACT: Set<String> = setOf(
        "for you", "following", "friends", "live", "shop", "profile", "inbox",
        "log in", "sign up", "add comment", "add comment...", "search",
        "discover", "stem", "use this sound", "follow", "following feed"
    )

    private val NOISE_VIEW_ID: Set<String> = setOf(
        "com.google.android.youtube:id/chip_cloud_chip_modern_text",
        "com.google.android.youtube:id/chip_cloud_chip_text",
        "com.google.android.youtube:id/new_content_count",
        "com.google.android.youtube:id/menu_item_view",
        "com.google.android.youtube:id/youtube_logo",
        "com.google.android.youtube:id/floaty_bar_controls_view"
    )

    // ════ NOISE RULES — keep in sync with content_fallback.dart ════════════════════════════════

    val NOISE_EXACT: Set<String> = setOf(
        "all", "music", "mixes", "albums", "news", "lessons", "live", "gaming",
        "podcasts", "playlists", "sponsored", "shop now", "open", "join",
        "subscribe", "subscribed", "comments", "summary", "more", "more options",
        "more actions", "share", "action menu", "shorts", "home", "explore",
        "library", "you", "search", "settings", "notifications", "save",
        "download", "remix", "thanks", "report", "cancel", "ok", "next",
        "previous", "play", "pause", "mute", "unmute", "autoplay", "related",
        "up next", "watch later", "show more", "show less", "read more"
    )

    val NOISE_PATTERN: List<Regex> = listOf(
        Regex("""^\d+\s*/\s*\d+$"""),
        Regex("""^\d+(\.\d+)?[KMB]?$""", RegexOption.IGNORE_CASE),
        Regex("""^\d+\s*minutes?(,\s*\d+\s*seconds?)?$""", RegexOption.IGNORE_CASE),
        Regex("""^\d+\s*seconds?$""", RegexOption.IGNORE_CASE),
        Regex("""\d+\s*(minutes?|seconds?)\s+of\s+\d+""", RegexOption.IGNORE_CASE),
        Regex("""^\d[\d,.]*\s*(thousand|million|billion)?\s*(likes?|views?)""", RegexOption.IGNORE_CASE),
        Regex("""·\s*[\d.]+[KMB]?\s*views?""", RegexOption.IGNORE_CASE),
        Regex("""^\d+\+?$"""),
        Regex("""^@\S+$"""),
        Regex("""\bsubscribers?\b""", RegexOption.IGNORE_CASE),
        Regex("""^https?://"""),
        Regex("""^\d{1,2}:\d{2}(:\d{2})?$""")
    )

    // ════ Surface ════════════════════════════════════════════════════════════════════════════════════════════════════════════════════════════

    enum class YtSurface {
        WATCH_EXPANDED, WATCH_MINIMISED, SHORTS, FEED, AD, GENERIC, UNKNOWN;

        val isEvaluable: Boolean
            get() = this == WATCH_EXPANDED || this == SHORTS || this == GENERIC
    }

    // ════ State ════════════════════════════════════════════════════════════════════════════════════════════════════════════════════════════════

    private val lastExtractAt = ConcurrentHashMap<String, Long>()
    private val feedBackoffUntil = ConcurrentHashMap<String, Long>()
    private val recentHashes  = ArrayDeque<Int>()

    @Volatile private var currentTitle: String = ""
    @Volatile private var currentPackage: String = ""
    @Volatile private var currentSurface: YtSurface = YtSurface.UNKNOWN
    @Volatile private var currentAt: Long = 0L
    @Volatile private var currentSource: String = ""

    @Volatile private var attempts: Int = 0
    @Volatile private var hits: Int = 0
    @Volatile private var lastDurationMs: Long = 0L
    @Volatile private var lastNodesVisited: Int = 0

    @Volatile private var lastSkipReason: String = "never-ran"
    @Volatile private var lastSkipPackage: String = ""
    @Volatile private var lastSkipAt: Long = 0L

    private fun skip(reason: String, pkg: String) {
        lastSkipReason  = reason
        lastSkipPackage = pkg
        lastSkipAt      = System.currentTimeMillis()
    }

    private data class NodeRec(
        val text: String?,
        val desc: String?,
        val viewId: String?,
        val top: Int,
        val height: Int,
        val depth: Int
    )

    // ════ Preferences ════════════════════════════════════════════════════════════════════════════════════════════════════════════════════

    fun initFromPrefs(ctx: Context) {
        MiriLogging.initFrom(ctx)
        if (prefsLoaded) return
        try {
            val prefs = ctx.applicationContext.getSharedPreferences(PREFS_NAME, Context.MODE_PRIVATE)
            contentAwarenessEnabled = prefs.getBoolean(KEY_ENABLED, false)
            
            val savedPackages = prefs.getStringSet(KEY_PACKAGES, null)
            if (savedPackages != null) {
                contentPackages = savedPackages.toSet()
            }
        } catch (e: Exception) {
            Log.w(TAG, "prefs read failed: ${e.message}")
        }
        prefsLoaded = true
        Log.i(TAG, "initFromPrefs → enabled=$contentAwarenessEnabled, pkgs=${contentPackages.size}")
    }

    fun setEnabled(ctx: Context, enabled: Boolean) {
        contentAwarenessEnabled = enabled
        prefsLoaded = true
        try {
            ctx.applicationContext
                .getSharedPreferences(PREFS_NAME, Context.MODE_PRIVATE)
                .edit().putBoolean(KEY_ENABLED, enabled).apply()
        } catch (e: Exception) {
            Log.w(TAG, "prefs write failed: ${e.message}")
        }
        if (!enabled) clear()
        skip(if (enabled) "enabled-awaiting-signal" else "disabled-by-user", currentPackage)
        Log.i(TAG, "setEnabled($enabled) persisted")
    }

    fun setContentPackages(ctx: Context, packages: Set<String>) {
        contentPackages = packages
        try {
            ctx.applicationContext
                .getSharedPreferences(PREFS_NAME, Context.MODE_PRIVATE)
                .edit().putStringSet(KEY_PACKAGES, packages).apply()
        } catch (e: Exception) {
            Log.w(TAG, "prefs packages write failed: ${e.message}")
        }
        if (currentPackage !in contentPackages) {
            clear()
        }
        Log.i(TAG, "setContentPackages persisted: ${packages.size} packages")
    }

    // ════ Entry points ══════════════════════════════════════════════════════════════════════════════════════════════════════════════════

    fun onWindowStateChanged(service: AccessibilityService, packageName: String) =
        onWindowSignal(service, packageName, "state")

    fun onWindowSignal(service: AccessibilityService, packageName: String, reason: String) {
        if (!prefsLoaded) initFromPrefs(service)

        if (!contentAwarenessEnabled && !probeEnabled) {
            skip("disabled", packageName)
            return
        }
        if (packageName !in contentPackages) {
            skip("not-content-pkg", packageName)
            return
        }

        val now            = System.currentTimeMillis()
        val last           = lastExtractAt[packageName] ?: 0L
        val isState  = reason.startsWith("state")
        val isScroll = reason.startsWith("scroll")
        val floor    = when {
            isState  -> STATE_FLOOR_MS
            isScroll -> SCROLL_FLOOR_MS
            else     -> COOLDOWN_MS
        }

        if (now - last < floor) {
            skip("cooldown ${now - last}/${floor}ms", packageName)
            return
        }

        // MIRI-PERF-03: a real home FEED has no title to give. A window STATE
        // change still cuts straight through - that is the only signal that can
        // mean "the surface itself is different now".
        val backoffUntil = feedBackoffUntil[packageName] ?: 0L
        if (!isState && now < backoffUntil) {
            skip("feed-backoff ${backoffUntil - now}ms", packageName)
            return
        }

        lastExtractAt[packageName] = now

        val root = rootForPackage(service, packageName)
        if (root == null) {
            skip("no-root", packageName)
            Log.w(TAG, "NO ROOT pkg=$packageName")
            return
        }

        val startedAt = System.currentTimeMillis()
        attempts++
        lastNodesVisited = 0

        try {
            val screenH = screenHeightOf(service, root)

            val fastIds = when {
                packageName == "com.android.chrome" -> CHROME_FAST_IDS
                packageName in TIKTOK_PACKAGES      -> TIKTOK_FAST_IDS
                packageName == "com.google.android.youtube" -> YT_FAST_IDS
                else -> emptyList()
            }
            val records = ArrayList<NodeRec>(MAX_NODES)
            records.addAll(fastRecords(root, fastIds))
            records.addAll(walk(root))
            lastNodesVisited = records.size

            if (probeEnabled) dumpProbe(records, packageName, screenH)

            if (records.size < MIN_USEFUL_NODES) {
                lastDurationMs = System.currentTimeMillis() - startedAt
                skip("tiny-tree(${records.size})", packageName)
                Log.i(TAG, "tiny tree  pkg=$packageName nodes=${records.size} " +
                        "ms=$lastDurationMs — keeping surface=$currentSurface")
                return
            }

            val surface = when {
                packageName == "com.google.android.youtube" -> classifySurface(records, screenH)
                packageName in TIKTOK_PACKAGES -> YtSurface.SHORTS
                packageName == "com.android.chrome" -> YtSurface.GENERIC
                else -> YtSurface.GENERIC
            }
            currentSurface = surface
            if (surface != YtSurface.FEED) feedBackoffUntil.remove(packageName)

            val found: Pair<String, String>? = when {
                packageName == "com.android.chrome" -> pickChromeTitle(records)
                packageName in TIKTOK_PACKAGES      -> pickTikTokCaption(records, screenH)
                packageName == "com.google.android.youtube" && surface == YtSurface.WATCH_EXPANDED -> pickWatchTitle(records)
                packageName == "com.google.android.youtube" && surface == YtSurface.SHORTS         -> pickShortsTitle(records)
                packageName == "com.google.android.youtube" -> null
                else                                -> pickGenericTitle(records, screenH)
            }

            lastDurationMs = System.currentTimeMillis() - startedAt

            if (found == null) {
                val age = now - currentAt
                if (surface == YtSurface.WATCH_EXPANDED &&
                    currentTitle.isNotEmpty() &&
                    currentPackage == packageName &&
                    age < TITLE_TTL_MS
                ) {
                    currentAt     = now
                    currentSource = "cached"
                    skip("reused-cached-title", packageName)
                    Log.i(TAG, "reuse cached title  surface=$surface " +
                            "age=${age}ms  nodes=$lastNodesVisited")
                    notifyTitleChanged(service)
                    return
                }
                if (surface == YtSurface.FEED) {
                    feedBackoffUntil[packageName] = now + FEED_BACKOFF_MS
                }
                skip("no-title-on-$surface", packageName)
                Log.i(TAG, "no title  pkg=$packageName  surface=$surface " +
                        "nodes=$lastNodesVisited  ms=$lastDurationMs")
                return
            }

            val cleaned = clean(found.first)
            if (cleaned.length < MIN_TITLE_LEN) {
                skip("title-too-short(${cleaned.length})", packageName)
                return
            }

            val hash = cleaned.hashCode()
            synchronized(recentHashes) {
                if (recentHashes.contains(hash)) {
                    currentAt = now
                    skip("dup-hash", packageName)
                    Log.v(TAG, "skip(dup hash=$hash) surface=$currentSurface")
                    return
                }
                recentHashes.addLast(hash)
                while (recentHashes.size > RECENT_HASHES) recentHashes.removeFirst()
            }

            currentTitle   = cleaned
            currentPackage = packageName
            currentAt      = now
            currentSource  = found.second
            hits++
            skip("ok", packageName)

            if (probeEnabled) {
                Log.i(TAG, "EXTRACTED surface=$surface via=${found.second} " +
                        "ms=$lastDurationMs  text=\"$cleaned\"")
            } else {
                Log.i(TAG, "extracted surface=$surface via=${found.second} " +
                        "hash=$hash len=${cleaned.length} " +
                        "nodes=$lastNodesVisited ms=$lastDurationMs")
            }

            notifyTitleChanged(service)
        } catch (e: Exception) {
            skip("exception:${e.javaClass.simpleName}", packageName)
            Log.w(TAG, "extraction failed: ${e.message}")
        } finally {
            recycleQuietly(root)
        }
    }

    private fun notifyTitleChanged(service: AccessibilityService) {
        try {
            service.sendBroadcast(
                Intent(ACTION_CONTENT_TITLE_CHANGED).setPackage(service.packageName)
            )
        } catch (e: Exception) {
            Log.w(TAG, "title broadcast failed: ${e.message}")
        }
    }

    // ════ Traversal ════════════════════════════════════════════════════════════════════════════════════════════════════════════════════════

    private fun fastRecords(root: AccessibilityNodeInfo, ids: List<String>): List<NodeRec> {
        val out = ArrayList<NodeRec>(16)
        val b   = Rect()
        for (id in ids) {
            val nodes = try {
                root.findAccessibilityNodeInfosByViewId(id)
            } catch (e: Exception) {
                null
            } ?: continue
            for (n in nodes) {
                try {
                    n.getBoundsInScreen(b)
                    out.add(
                        NodeRec(
                            text   = n.text?.toString(),
                            desc   = n.contentDescription?.toString(),
                            viewId = id,
                            top    = b.top,
                            height = b.height(),
                            depth  = 99   // never wins the shallowest-node fallback
                        )
                    )
                } catch (e: Exception) {
                } finally {
                    recycleQuietly(n)
                }
            }
        }
        return out
    }

    private fun rootForPackage(
        service: AccessibilityService,
        packageName: String
    ): AccessibilityNodeInfo? {
        val active = try {
            service.rootInActiveWindow
        } catch (e: Exception) {
            Log.w(TAG, "rootInActiveWindow threw: ${e.message}")
            null
        }

        if (active != null && active.packageName?.toString() == packageName) return active

        val activePkg = active?.packageName?.toString() ?: "null"
        recycleQuietly(active)

        // LEAK FIX: the previous mapNotNull materialised a root for every
        // window and returned one — the others were never recycled. Walk the
        // list once and hand back every node we are not keeping.
        val fromWindows = try {
            var match: AccessibilityNodeInfo? = null
            for (w in (service.windows ?: emptyList())) {
                val r = try { w.root } catch (e: Exception) { null } ?: continue
                if (match == null && r.packageName?.toString() == packageName) {
                    match = r
                } else {
                    recycleQuietly(r)
                }
            }
            match
        } catch (e: Exception) {
            Log.w(TAG, "windows lookup threw: ${e.message}")
            null
        }

        if (fromWindows != null) {
            Log.i(TAG, "root recovered from window list (active was $activePkg)")
        } else {
            Log.i(TAG, "no window owned by $packageName (active was $activePkg)")
        }
        return fromWindows
    }

    private fun walk(root: AccessibilityNodeInfo): List<NodeRec> {
        val out    = ArrayList<NodeRec>(MAX_NODES)
        val queue  = ArrayDeque<Pair<AccessibilityNodeInfo, Int>>()
        val bounds = Rect()
        var visited = 0

        queue.addLast(Pair(root, 0))

        while (queue.isNotEmpty() && visited < MAX_NODES) {
            val (node, depth) = queue.removeFirst()
            visited++

            if (depth > MAX_DEPTH) {
                if (node !== root) recycleQuietly(node)
                continue
            }

            try {
                node.getBoundsInScreen(bounds)
                out.add(
                    NodeRec(
                        text   = node.text?.toString(),
                        desc   = node.contentDescription?.toString(),
                        viewId = node.viewIdResourceName,
                        top    = bounds.top,
                        height = bounds.height(),
                        depth  = depth
                    )
                )

                val childCount = node.childCount
                for (i in 0 until childCount) {
                    if (visited + queue.size >= MAX_NODES) break
                    val child = try { node.getChild(i) } catch (e: Exception) { null }
                    if (child != null) queue.addLast(Pair(child, depth + 1))
                }
            } catch (e: Exception) {
            } finally {
                if (node !== root) recycleQuietly(node)
            }
        }

        while (queue.isNotEmpty()) {
            val (n, _) = queue.removeFirst()
            if (n !== root) recycleQuietly(n)
        }

        return out
    }

    private fun screenHeightOf(service: AccessibilityService, root: AccessibilityNodeInfo): Int {
        val r = Rect()
        val fromBounds = try {
            root.getBoundsInScreen(r)
            r.height()
        } catch (e: Exception) { 0 }
        if (fromBounds > 0) return fromBounds

        val fromMetrics = try {
            service.resources.displayMetrics.heightPixels
        } catch (e: Exception) { 0 }
        return if (fromMetrics > 0) fromMetrics else 2400
    }

    // ════ Surface classification ══════════════════════════════════════════════════════════════════════════════════════════════

    private fun classifySurface(records: List<NodeRec>, screenH: Int): YtSurface {
        val adNode = records.firstOrNull {
            val v = it.viewId ?: return@firstOrNull false
            it.height > 0 && (
                v.endsWith(":id/ad_progress_text") ||
                v.endsWith(":id/ad_details_container_layout") ||
                v.endsWith(":id/player_learn_more_button")
            )
        }
        if (adNode != null) {
            Log.i(TAG, "surface=AD via=${adNode.viewId?.substringAfterLast('/')}")
            return YtSurface.AD
        }

        var playerH = 0
        var floatyH = 0
        var hasLogo = false
        var hasWatchMarker = false

        for (r in records) {
            when (r.viewId) {
                YT_PLAYER -> if (r.height > playerH) playerH = r.height
                YT_FLOATY -> if (r.height > floatyH) floatyH = r.height
                YT_LOGO   -> hasLogo = true
            }
            val v = r.viewId ?: continue
            // MIRI-CTX-04j - watch_player height is unreliable on ColorOS +
            // recent YouTube builds, which dropped genuine watch pages into
            // FEED. Any ONE of these ids only ever exists on a watch page, so
            // they rescue the classification without loosening it into a
            // "call everything WATCH" heuristic.
            if (v.endsWith(":id/player_view") ||
                v.endsWith(":id/watch_while_time_bar_view") ||
                v.endsWith(":id/time_bar_current_time") ||
                v.endsWith(":id/player_control_play_pause_replay_button") ||
                v.endsWith(":id/engagement_panel_title_header") ||
                v.endsWith(":id/watch_while_layout") ||
                v.endsWith(":id/player_fragment_container") ||
                v.endsWith(":id/video_metadata_layout") ||
                v.endsWith(":id/title_and_badges") ||
                v.endsWith(":id/engagement_panel_section_list") ||
                v.endsWith(":id/watch_list")
            ) hasWatchMarker = true
        }

        return when {
            playerH <= 0 && hasWatchMarker      -> YtSurface.WATCH_EXPANDED
            playerH <= 0                        -> YtSurface.FEED
            playerH >= (screenH * 0.80).toInt() -> YtSurface.SHORTS
            hasLogo || floatyH > 500            -> YtSurface.FEED
            playerH in 300..(screenH / 2)       -> YtSurface.WATCH_EXPANDED
            playerH in 1..299                   -> YtSurface.WATCH_MINIMISED
            else                                -> YtSurface.UNKNOWN
        }
    }

    // ════ Title selection ════════════════════════════════════════════════════════════════════════════════════════════════════════════

    private fun pickNowPlayingFromPlaylist(records: List<NodeRec>): Pair<String, String>? {
        val eq = records.firstOrNull {
            it.viewId?.endsWith(":id/equalizer") == true && it.height > 0
        } ?: return null

        val eqCentre = eq.top + eq.height / 2

        val row = records.firstOrNull {
            it.viewId?.endsWith(":id/playlist_panel_video_item") == true &&
                it.height > 0 &&
                eqCentre >= it.top &&
                eqCentre <= it.top + it.height
        } ?: return null

        val title = records.firstOrNull {
            it.viewId?.endsWith(":id/title") == true &&
                it.height > 0 &&
                it.top >= row.top &&
                it.top <= row.top + row.height &&
                !it.text.isNullOrBlank() &&
                !isNoiseRecord(it)
        } ?: return null

        Log.i(
            TAG,
            "now-playing matched  eq=${eq.top}  row=${row.top}..${row.top + row.height}" +
                "  titleTop=${title.top}"
        )
        return Pair(title.text!!, "playlist-equalizer")
    }

    private fun pickWatchTitle(records: List<NodeRec>): Pair<String, String>? {
        pickNowPlayingFromPlaylist(records)?.let { return it }

        var playerBottom = -1
        for (r in records) {
            if (r.viewId == YT_PLAYER && r.height > 0) {
                playerBottom = r.top + r.height
                break
            }
        }

        if (playerBottom < 0) {
            for (r in records) {
                val v = r.viewId ?: continue
                if (r.height <= 0) continue
                if (v.endsWith(":id/player_view") ||
                    v.endsWith(":id/watch_while_time_bar_view")
                ) {
                    val bottom = r.top + r.height
                    if (bottom > playerBottom) playerBottom = bottom
                }
            }
        }
        if (playerBottom < 0) return null

        var idBest: NodeRec? = null
        for (r in records) {
            if (r.viewId != YT_TITLE) continue
            val t = r.text ?: continue
            if (r.height <= 0) continue
            if (r.top < playerBottom || r.top > playerBottom + TITLE_BAND_PX) continue
            if (isNoiseRecord(r)) continue
            if (idBest == null || r.top < idBest.top) idBest = r
        }
        idBest?.let { return Pair(it.text!!, "id-band+${it.top - playerBottom}px") }

        var best: NodeRec? = null
        for (r in records) {
            val t = r.text ?: continue
            if (r.height <= 0) continue
            if (r.top < playerBottom || r.top > playerBottom + TITLE_BAND_PX) continue
            if (isNoiseRecord(r)) continue
            if (r.desc != null && r.desc.trim() != t.trim() && !r.desc.contains(t.trim())) continue
            if (best == null || r.top < best.top) best = r
        }
        best?.let { return Pair(it.text!!, "band+${it.top - playerBottom}px") }

        var wide: NodeRec? = null
        for (r in records) {
            if (r.viewId != YT_TITLE) continue
            val t = r.text ?: continue
            if (r.height <= 0) continue
            if (r.top < playerBottom || r.top > playerBottom + TITLE_BAND_WIDE) continue
            if (isNoiseRecord(r)) continue
            if (wide == null || r.top < wide.top) wide = r
        }
        return wide?.let { Pair(it.text!!, "id-wide+${it.top - playerBottom}px") }
    }

    private fun pickShortsTitle(records: List<NodeRec>): Pair<String, String>? {
        var best: NodeRec? = null
        for (r in records) {
            val t = r.text ?: continue
            if (r.height <= 0) continue
            if (isNoiseRecord(r)) continue
            if (best == null || t.length > (best.text?.length ?: 0)) best = r
        }
        return best?.let { Pair(it.text!!, "shorts-longest") }
    }

    private fun pickTikTokCaption(records: List<NodeRec>, screenH: Int): Pair<String, String>? {
        val bandTop = (screenH * 0.45).toInt()

        for (r in records) {
            val v = r.viewId ?: continue
            if (!TIKTOK_FAST_IDS.contains(v)) continue
            val t = r.text ?: continue
            if (r.height <= 0) continue
            if (isTikTokNoise(t) || isNoiseRecord(r)) continue
            return Pair(t, "tiktok-id")
        }

        var best: NodeRec? = null
        for (r in records) {
            val t = r.text ?: continue
            if (r.height <= 0) continue
            if (r.top < bandTop) continue          
            if (isTikTokNoise(t)) continue
            if (isNoiseRecord(r)) continue
            if (best == null || t.length > (best.text?.length ?: 0)) best = r
        }
        return best?.let { Pair(it.text!!, "tiktok-caption") }
    }

    private fun isTikTokNoise(raw: String): Boolean =
        raw.trim().lowercase() in TIKTOK_NOISE_EXACT

    private fun pickChromeTitle(records: List<NodeRec>): Pair<String, String>? {
        for (r in records) {
            if (r.viewId == CHROME_URL_BAR) {
                val raw = r.text ?: continue
                // PILOT-A1: while the student is TYPING in the address bar,
                // url_bar holds their search text, which has no '/' or '.' and
                // so passed through sanitiseIfUrl() unchanged as the "title".
                // Accept the bar only when it looks like a URL/host.
                if (raw.contains(' ') || !raw.contains('.')) continue
                val host = sanitiseIfUrl(raw)
                if (host.length >= MIN_TITLE_LEN) return Pair(host, "chrome-host")
            }
        }
        var best: NodeRec? = null
        for (r in records) {
            val t = r.text ?: continue
            if (r.height <= 0) continue
            if (isNoiseRecord(r)) continue
            if (best == null || r.depth < best.depth) best = r
        }
        return best?.let { Pair(it.text!!, "chrome-heading") }
    }

    private fun pickGenericTitle(records: List<NodeRec>, screenH: Int): Pair<String, String>? {
        val commonIds = listOf("title", "toolbar_title", "headline", "header_title")
        for (r in records) {
            val v = r.viewId?.lowercase() ?: continue
            if (commonIds.any { v.endsWith(":id/$it") }) {
                val t = r.text ?: continue
                if (r.height > 0 && t.length >= MIN_TITLE_LEN && !isNoiseRecord(r)) {
                    return Pair(t, "generic-id")
                }
            }
        }

        var best: NodeRec? = null
        val upperHalf = screenH / 2
        for (r in records) {
            val t = r.text ?: continue
            if (r.height <= 0 || r.top > upperHalf) continue
            if (isNoiseRecord(r)) continue
            if (best == null || t.length > (best.text?.length ?: 0)) best = r
        }
        return best?.let { Pair(it.text!!, "generic-text") }
    }

    fun sanitiseIfUrl(raw: String): String {
        val s = raw.trim()
        if (!s.startsWith("http") && !s.contains("/") && !s.contains(".")) return s
        return try {
            val uri = java.net.URI(if (s.startsWith("http")) s else "https://$s")
            val host = uri.host
            if (!host.isNullOrEmpty()) host.removePrefix("www.")
            else s.substringBefore('/').substringBefore('?')
        } catch (e: Exception) {
            s.substringBefore('/').substringBefore('?')
        }
    }

    // ════ Noise ════════════════════════════════════════════════════════════════════════════════════════════════════════════════════════════════

    private fun isNoiseRecord(r: NodeRec): Boolean {
        if (r.viewId != null && r.viewId in NOISE_VIEW_ID) return true
        return isNoise(r.text ?: return true)
    }

    fun isNoise(raw: String): Boolean {
        val s = raw.trim()
        if (s.length < MIN_TITLE_LEN || s.length > MAX_CANDIDATE) return true
        if (s.lowercase() in NOISE_EXACT) return true
        for (p in NOISE_PATTERN) if (p.containsMatchIn(s)) return true
        if (!Regex("[A-Za-z]{3}").containsMatchIn(s)) return true
        return false
    }

    private fun clean(raw: String): String =
        raw.trim().replace(Regex("""\s+"""), " ").take(MAX_TITLE_LEN)

    // ════ Probe ════════════════════════════════════════════════════════════════════════════════════════════════════════════════════════════════

    private fun dumpProbe(records: List<NodeRec>, pkg: String, screenH: Int) {
        Log.i(TAG, "---- PROBE START  pkg=$pkg  screenH=$screenH ----")
        var logged = 0
        for (r in records) {
            if (r.viewId.isNullOrBlank() && r.text.isNullOrBlank() && r.desc.isNullOrBlank()) {
                continue
            }
            logged++
            Log.i(
                TAG,
                "  d=${r.depth}  top=${r.top}  h=${r.height}" +
                        "  id=${r.viewId?.substringAfterLast('/') ?: "-"}" +
                        "  txt=${r.text?.take(60) ?: "-"}" +
                        "  desc=${r.desc?.take(60) ?: "-"}" +
                        "  noise=${if (r.text != null) isNoiseRecord(r) else "-"}"
            )
        }
        Log.i(TAG, "---- PROBE END  nodes=${records.size}  logged=$logged ----")
    }

    // ════ Accessors ════════════════════════════════════════════════════════════════════════════════════════════════════════════════════════

    fun getSignalMetadata(): Map<String, Any> = mapOf(
        "enabled"            to contentAwarenessEnabled,
        "probeEnabled"       to probeEnabled,
        "prefsLoaded"        to prefsLoaded,
        "a11yConnected"      to MiriAccessibilityService.serviceConnected,
        "a11yLastEventAgeMs" to MiriAccessibilityService.lastEventAgeMs(),
        "packageName"        to currentPackage,
        "activePackage"      to MiriAccessibilityService.currentActivePackage,
        "surface"            to currentSurface.name,
        "evaluableSurface"   to currentSurface.isEvaluable,
        "title"              to getTitleForEvaluation(),
        "hasTitle"           to currentTitle.isNotEmpty(),
        "titleHash"          to currentTitle.hashCode(),
        "titleLength"        to currentTitle.length,
        "source"             to currentSource,
        "capturedAt"         to currentAt,
        "ageMs"              to (if (currentAt == 0L) -1L
                                 else System.currentTimeMillis() - currentAt),
        "extractionAttempts" to attempts,
        "extractionHits"     to hits,
        "lastDurationMs"     to lastDurationMs,
        "lastNodesVisited"   to lastNodesVisited,
        "lastSkipReason"     to lastSkipReason,
        "lastSkipPackage"    to lastSkipPackage,
        "lastSkipAgeMs"      to (if (lastSkipAt == 0L) -1L
                                 else System.currentTimeMillis() - lastSkipAt),
        "noiseRulesVersion"  to NOISE_RULES_VERSION
    )

    fun getTitleForEvaluation(): String =
        if (contentAwarenessEnabled) currentTitle else ""

    fun clear() {
        currentTitle   = ""
        currentPackage = ""
        currentSurface = YtSurface.UNKNOWN
        currentAt      = 0L
        currentSource  = ""
        synchronized(recentHashes) { recentHashes.clear() }
        lastExtractAt.clear()
        Log.i(TAG, "content state cleared")
    }

    private fun recycleQuietly(node: AccessibilityNodeInfo?) {
        if (node == null) return
        try {
            @Suppress("DEPRECATION")
            node.recycle()
        } catch (e: Exception) { }
    }
}

