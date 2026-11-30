package ph.edu.uc.miri

import android.accessibilityservice.AccessibilityService
import android.accessibilityservice.AccessibilityServiceInfo
import android.content.Intent
// MIRI-LOG-01: android.util.Log is shimmed at the foot of this file.
import android.view.accessibility.AccessibilityEvent
import java.util.concurrent.ConcurrentHashMap
import java.util.concurrent.ExecutorService
import java.util.concurrent.Executors
import java.util.concurrent.atomic.AtomicBoolean

class MiriAccessibilityService : AccessibilityService() {

    companion object {
        val lastInteractionMap = ConcurrentHashMap<String, Long>()

        @Volatile
        var currentActivePackage: String = ""

        // Flip to false before submission. Traces EVERY event that reaches us.
        @Volatile
        var traceAllEvents: Boolean = false

        // MIRI-CTX-04f: the two facts that separate "extractor is fenced off"
        // from "the OS is not talking to us at all". Both are surfaced through
        // getContentSignal so the UI can say which one it is.
        @Volatile
        var serviceConnected: Boolean = false

        @Volatile
        var lastEventAt: Long = 0L

        fun lastEventAgeMs(): Long =
            if (lastEventAt == 0L) -1L else System.currentTimeMillis() - lastEventAt

        const val ACTION_FOREGROUND_APP_CHANGED =
            "ph.edu.uc.miri.ACTION_FOREGROUND_APP_CHANGED"
        const val EXTRA_PACKAGE          = "packageName"
        const val EXTRA_PREVIOUS_PACKAGE = "previousPackage"
        const val EXTRA_TIMESTAMP        = "timestamp"

        @Volatile
        var lastForegroundChangeAt: Long = 0L

        // MIRI-CTX-04b: content-changed events fire in bursts (dozens per
        // second while a video list renders). The extractor has its own
        // per-package cooldown, but we throttle here too so we are not calling
        // into it hundreds of times a second just to be turned away.
        private const val CONTENT_CHANGED_THROTTLE_MS = 1_200L
        private val lastContentChangedAt = ConcurrentHashMap<String, Long>()

        // MIRI-CTX-04f: Shorts and the YouTube home feed swap content on a
        // SCROLL, not a window STATE change. Without this branch the extractor
        // never sees a Shorts swipe at all.
        private const val SCROLL_SIGNAL_THROTTLE_MS = 1_800L
        private val lastScrollSignalAt = ConcurrentHashMap<String, Long>()

        fun getCurrentIdleTimeMs(): Long = getIdleTimeMs(currentActivePackage)

        private const val SCROLL_COALESCE_MS = 800L
        private const val SCROLL_WINDOW_MS = 60_000L

        private val scrollGestures = ConcurrentHashMap<String, ArrayList<Long>>()
        private val lastScrollAt = ConcurrentHashMap<String, Long>()

        fun recordScrollGesture(pkg: String, now: Long) {
            val last = lastScrollAt[pkg] ?: 0L
            lastScrollAt[pkg] = now
            if (now - last < SCROLL_COALESCE_MS) return

            val list = scrollGestures.getOrPut(pkg) { ArrayList() }
            synchronized(list) {
                list.add(now)
                list.removeAll { now - it > SCROLL_WINDOW_MS }
                Log.i("MiriSurface", "scroll pkg=$pkg  gestures_per_min=${list.size}")
            }
        }

        fun getScrollsPerMinute(packageName: String): Int {
            val list = scrollGestures[packageName] ?: return 0
            val now = System.currentTimeMillis()
            synchronized(list) {
                list.removeAll { now - it > SCROLL_WINDOW_MS }
                return list.size
            }
        }

        fun getCurrentScrollsPerMinute(): Int = getScrollsPerMinute(currentActivePackage)

        fun getIdleTimeMs(packageName: String): Long {
            val lastTouch = lastInteractionMap[packageName] ?: return -1L
            return System.currentTimeMillis() - lastTouch
        }
    }

    // -- MIRI-PERF-02 --------------------------------------------------------
    // A full extraction is 433-658 ms of AccessibilityNodeInfo traversal
    // (fastRecords + a 500-node BFS). onAccessibilityEvent runs on the PROCESS
    // MAIN THREAD - the same thread that services every Flutter MethodChannel
    // call - so running it inline stalled getAmbientContext, getUsageEvents and
    // getContentSignal behind it. That is the "UI freezes when the class shifts
    // to Distracted" report: nothing was frozen, the classifier was starved.
    //
    // AccessibilityNodeInfo reads are safe off the main thread. One worker, one
    // job at a time: a second signal arriving mid-walk is dropped rather than
    // queued, because a stale extraction is worth less than a fast one.
    private val extractorExecutor: ExecutorService =
        Executors.newSingleThreadExecutor { r -> Thread(r, "miri-ctx") }

    private val extracting = AtomicBoolean(false)

    private fun dispatchExtraction(pkgName: String, reason: String) {
        if (!extracting.compareAndSet(false, true)) return
        val service = this
        try {
            extractorExecutor.execute {
                try {
                    MiriContentExtractor.onWindowSignal(service, pkgName, reason)
                } catch (e: Exception) {
                    Log.w("MiriA11y", "extraction failed off-thread: " + e.message)
                } finally {
                    extracting.set(false)
                }
            }
        } catch (e: Exception) {
            // Executor already shut down (service tearing down). Release the latch.
            extracting.set(false)
        }
    }

    // -- MIRI-DIAG-01 --------------------------------------------------------
    // Two jobs. (1) Print the config the framework ACTUALLY resolved. (2) Re-apply
    // the flags at runtime — ColorOS has been observed dropping
    // flagRetrieveInteractiveWindows and flagReportViewIds from the XML;
    // setServiceInfo() sticks.
    //
    // MIRI-CTX-04f adds a third: load the persisted content opt-in HERE. The
    // service can be connected while MainActivity has never been created, and
    // the old code left contentAwarenessEnabled=false in that case — extraction
    // silently fenced off with nothing in the logs to say why.
    override fun onServiceConnected() {
        super.onServiceConnected()

        serviceConnected = true
        MiriContentExtractor.initFromPrefs(this)

        val info = serviceInfo ?: AccessibilityServiceInfo()

        Log.i("MiriA11y", "=== SERVICE CONNECTED ===")
        Log.i("MiriA11y", "  resolved eventTypes=0x${Integer.toHexString(info.eventTypes)}")
        Log.i("MiriA11y", "  resolved flags=0x${Integer.toHexString(info.flags)}")
        Log.i("MiriA11y", "  resolved packageNames=${info.packageNames?.joinToString() ?: "ALL"}")
        Log.i("MiriA11y", "  canRetrieveWindowContent=${info.canRetrieveWindowContent}")
        Log.i("MiriA11y", "  notificationTimeout=${info.notificationTimeout}")
        Log.i("MiriA11y", "  contentAwareness=${MiriContentExtractor.contentAwarenessEnabled}")

        info.eventTypes = AccessibilityEvent.TYPE_WINDOW_STATE_CHANGED or
                AccessibilityEvent.TYPE_WINDOW_CONTENT_CHANGED or
                AccessibilityEvent.TYPE_VIEW_CLICKED or
                AccessibilityEvent.TYPE_VIEW_SCROLLED or
                AccessibilityEvent.TYPE_VIEW_TEXT_CHANGED
        info.feedbackType = AccessibilityServiceInfo.FEEDBACK_GENERIC
        info.flags = info.flags or
                AccessibilityServiceInfo.DEFAULT or
                AccessibilityServiceInfo.FLAG_INCLUDE_NOT_IMPORTANT_VIEWS or
                AccessibilityServiceInfo.FLAG_REPORT_VIEW_IDS or
                AccessibilityServiceInfo.FLAG_RETRIEVE_INTERACTIVE_WINDOWS
        info.notificationTimeout = 100
        info.packageNames = null  // filter in Kotlin, not here

        try {
            serviceInfo = info
            Log.i("MiriA11y", "  serviceInfo re-applied OK")
        } catch (e: Exception) {
            Log.w("MiriA11y", "  serviceInfo re-apply FAILED: ${e.message}")
        }
    }

    override fun onUnbind(intent: Intent?): Boolean {
        serviceConnected = false
        Log.i("MiriA11y", "=== SERVICE UNBOUND ===")
        return super.onUnbind(intent)
    }

    override fun onDestroy() {
        serviceConnected = false
        extractorExecutor.shutdownNow()
        super.onDestroy()
    }

    override fun onAccessibilityEvent(event: AccessibilityEvent?) {
        if (event == null) return

        lastEventAt = System.currentTimeMillis()

        val pkgName = event.packageName?.toString() ?: return

        if (traceAllEvents && !isIgnoredPackage(pkgName)) {
            Log.v(
                "MiriA11y",
                "evt=" + AccessibilityEvent.eventTypeToString(event.eventType) +
                        "  pkg=" + pkgName +
                        "  cls=" + (event.className ?: "-")
            )
        }

        when (event.eventType) {

            AccessibilityEvent.TYPE_WINDOW_STATE_CHANGED -> {
                if (!isIgnoredPackage(pkgName)) {
                    Log.i("MiriSurface", "pkg=$pkgName  class=${event.className ?: "null"}")
                }

                if (pkgName != currentActivePackage && !isIgnoredPackage(pkgName)) {
                    val now      = System.currentTimeMillis()
                    val previous = currentActivePackage

                    currentActivePackage   = pkgName
                    lastForegroundChangeAt = now
                    lastInteractionMap[pkgName] = now

                    broadcastAppChange(previous, pkgName, now)
                }

                dispatchExtraction(pkgName, "state")
            }

            // -- MIRI-CTX-04b ------------------------------------------------
            // Swiping from one YouTube video into the next fires no window
            // STATE change - the activity never changes. It fires CONTENT
            // changes. Gating extraction on state alone misses the exact
            // navigation pattern this feature exists to catch.
            AccessibilityEvent.TYPE_WINDOW_CONTENT_CHANGED -> {
                if (isIgnoredPackage(pkgName)) return
                if (pkgName !in MiriContentExtractor.contentPackages) return

                val now  = System.currentTimeMillis()
                val last = lastContentChangedAt[pkgName] ?: 0L
                if (now - last < CONTENT_CHANGED_THROTTLE_MS) return
                lastContentChangedAt[pkgName] = now

                dispatchExtraction(pkgName, "content")
            }

            AccessibilityEvent.TYPE_VIEW_CLICKED,
            AccessibilityEvent.TYPE_VIEW_SCROLLED,
            AccessibilityEvent.TYPE_VIEW_TEXT_CHANGED -> {
                val at = System.currentTimeMillis()
                lastInteractionMap[pkgName] = at

                if (event.eventType == AccessibilityEvent.TYPE_VIEW_SCROLLED &&
                    !isIgnoredPackage(pkgName)
                ) {
                    recordScrollGesture(pkgName, at)

                    // MIRI-CTX-04f: a Shorts swipe is a scroll and nothing else.
                    if (pkgName in MiriContentExtractor.contentPackages) {
                        val last = lastScrollSignalAt[pkgName] ?: 0L
                        if (at - last >= SCROLL_SIGNAL_THROTTLE_MS) {
                            lastScrollSignalAt[pkgName] = at
                            dispatchExtraction(pkgName, "scroll")
                        }
                    }
                }
            }
        }
    }

    private fun isIgnoredPackage(pkg: String): Boolean =
        pkg.isBlank() ||
        pkg == packageName ||
        pkg == "com.android.systemui"

    private fun broadcastAppChange(previous: String, current: String, at: Long) {
        try {
            val intent = Intent(ACTION_FOREGROUND_APP_CHANGED).apply {
                setPackage(packageName)
                putExtra(EXTRA_PACKAGE, current)
                putExtra(EXTRA_PREVIOUS_PACKAGE, previous)
                putExtra(EXTRA_TIMESTAMP, at)
            }
            sendBroadcast(intent)
        } catch (e: Exception) {
            Log.w("MiriA11y", "app-change broadcast failed: ${e.message}")
        }
    }

    override fun onInterrupt() {}
}
