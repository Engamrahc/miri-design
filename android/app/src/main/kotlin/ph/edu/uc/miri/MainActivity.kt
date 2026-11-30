package ph.edu.uc.miri

import android.app.AppOpsManager
import android.app.usage.UsageEvents
import android.app.usage.UsageStatsManager
import android.content.Context
import android.content.Intent
import android.os.Build
import android.os.Process
import android.content.BroadcastReceiver
import android.content.IntentFilter
import android.os.Handler
import android.os.Looper
import android.provider.Settings
import io.flutter.embedding.android.FlutterActivity
import io.flutter.embedding.engine.FlutterEngine
import io.flutter.plugin.common.EventChannel
import io.flutter.plugin.common.MethodChannel
import kotlinx.coroutines.*

class MainActivity : FlutterActivity() {

    private val USAGE_CHANNEL = "com.example.ecm/usage_stats"
    private val FOREGROUND_CHANNEL = "com.example.ecm/foreground"
    private val OVERLAY_CHANNEL = "com.example.ecm/overlay"
    private val ACCESSIBILITY_CHANNEL = "com.example.ecm/accessibility"

    // MIRI-RT-01 - push channel for foreground-app changes.
    private val APP_EVENTS_CHANNEL = "com.example.ecm/app_events"

    // MIRI-CTX-04f - push channel for "a new title landed". Payload-free:
    // Dart re-reads getContentSignal, so screen text never rides a broadcast.
    private val CONTENT_EVENTS_CHANNEL = "com.example.ecm/content_events"

    private var appEventSink: EventChannel.EventSink? = null
    private var appChangeReceiver: BroadcastReceiver? = null

    private var contentEventSink: EventChannel.EventSink? = null
    private var contentChangeReceiver: BroadcastReceiver? = null

    private val mainHandler = Handler(Looper.getMainLooper())

    private val activityScope = MainScope()

    override fun onDestroy() {
        unregisterAppChangeReceiver()
        unregisterContentChangeReceiver()
        appEventSink = null
        contentEventSink = null
        activityScope.cancel()
        super.onDestroy()
    }

    override fun configureFlutterEngine(flutterEngine: FlutterEngine) {
        super.configureFlutterEngine(flutterEngine)
        // MIRI-PERM-07: without this the permissions channel does not
        // exist and every Enable button in the Access section is inert.
        MiriPermissionBridge.register(flutterEngine, this)

        // MIRI-CTX-04f: load the persisted content opt-in before any channel can
        // be called. Cheap, idempotent, and the AccessibilityService does the
        // same on its own connect - whichever runs first wins.
        MiriContentExtractor.initFromPrefs(this)

        setupUsageStatsChannel(flutterEngine)
        setupForegroundChannel(flutterEngine)
        setupOverlayChannel(flutterEngine)
        setupAccessibilityChannel(flutterEngine)
        setupAppEventsChannel(flutterEngine)
        setupContentEventsChannel(flutterEngine)
    }

    private fun setupForegroundChannel(flutterEngine: FlutterEngine) {
        MethodChannel(flutterEngine.dartExecutor.binaryMessenger, FOREGROUND_CHANNEL).setMethodCallHandler { call, result ->
            when (call.method) {
                "startService" -> {
                    val intent = Intent(this, MiriForegroundService::class.java)
                    if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.O) {
                        startForegroundService(intent)
                    } else {
                        startService(intent)
                    }
                    result.success(true)
                }
                "stopService" -> {
                    stopService(Intent(this, MiriForegroundService::class.java))
                    result.success(true)
                }
                else -> result.notImplemented()
            }
        }
    }

    private fun setupOverlayChannel(flutterEngine: FlutterEngine) {
        MethodChannel(flutterEngine.dartExecutor.binaryMessenger, OVERLAY_CHANNEL).setMethodCallHandler { call, result ->
            when (call.method) {
                "checkPermission" -> {
                    result.success(Settings.canDrawOverlays(this))
                }
                "requestPermission" -> {
                    if (!Settings.canDrawOverlays(this)) {
                        val intent = Intent(
                            Settings.ACTION_MANAGE_OVERLAY_PERMISSION,
                            android.net.Uri.parse("package:$packageName")
                        )
                        startActivity(intent)
                    }
                    result.success(null)
                }
                "startOverlay" -> {
                    startService(Intent(this, MiriOverlayService::class.java))
                    result.success(true)
                }
                "stopOverlay" -> {
                    stopService(Intent(this, MiriOverlayService::class.java))
                    result.success(true)
                }
                "updateEmotion" -> {
                    val emotion = call.argument<String>("emotion") ?: "neutral"
                    val intent = Intent("ACTION_UPDATE_EMOTION").apply {
                        putExtra("emotion", emotion)
                        setPackage(packageName)
                    }
                    sendBroadcast(intent)
                    result.success(true)
                }
                "showNudge" -> {
                    val intent = Intent(this, MiriOverlayService::class.java).apply {
                        action = MiriOverlayService.ACTION_SHOW
                        putExtra(MiriOverlayService.EXTRA_MESSAGE,
                                 call.argument<String>("message") ?: "")
                        putExtra(MiriOverlayService.EXTRA_EMOTION,
                                 call.argument<String>("emotion") ?: "concerned")
                        putExtra(MiriOverlayService.EXTRA_DURATION,
                                 (call.argument<Int>("durationMs") ?: 6000).toLong())
                    }
                    startService(intent)
                    result.success(true)
                }
                "dismissNudge" -> {
                    startService(Intent(this, MiriOverlayService::class.java).apply {
                        action = MiriOverlayService.ACTION_DISMISS
                    })
                    result.success(true)
                }
                else -> result.notImplemented()
            }
        }
    }

    // ----------------------------------------------------------------------
    // MIRI-RT-01 - foreground-app changes are pushed to Dart, not polled.
    // ----------------------------------------------------------------------
    private fun setupAppEventsChannel(flutterEngine: FlutterEngine) {
        EventChannel(flutterEngine.dartExecutor.binaryMessenger, APP_EVENTS_CHANNEL)
            .setStreamHandler(object : EventChannel.StreamHandler {
                override fun onListen(arguments: Any?, events: EventChannel.EventSink?) {
                    appEventSink = events
                    registerAppChangeReceiver()
                }

                override fun onCancel(arguments: Any?) {
                    unregisterAppChangeReceiver()
                    appEventSink = null
                }
            })
    }

    private fun registerAppChangeReceiver() {
        if (appChangeReceiver != null) return

        val receiver = object : BroadcastReceiver() {
            override fun onReceive(context: Context?, intent: Intent?) {
                if (intent?.action != MiriAccessibilityService.ACTION_FOREGROUND_APP_CHANGED) return

                val pkg = intent.getStringExtra(MiriAccessibilityService.EXTRA_PACKAGE) ?: return
                val previous =
                    intent.getStringExtra(MiriAccessibilityService.EXTRA_PREVIOUS_PACKAGE) ?: ""
                val at = intent.getLongExtra(
                    MiriAccessibilityService.EXTRA_TIMESTAMP, System.currentTimeMillis()
                )

                val payload = mapOf(
                    "packageName"     to pkg,
                    "previousPackage" to previous,
                    "timestamp"       to at,
                    "idleMs"          to MiriAccessibilityService.getIdleTimeMs(pkg)
                )

                mainHandler.post { appEventSink?.success(payload) }
            }
        }

        registerReceiverCompat(receiver, IntentFilter(MiriAccessibilityService.ACTION_FOREGROUND_APP_CHANGED))
        appChangeReceiver = receiver
    }

    private fun unregisterAppChangeReceiver() {
        appChangeReceiver?.let {
            try {
                unregisterReceiver(it)
            } catch (e: IllegalArgumentException) {
                // Already gone (activity torn down twice) - nothing to do.
            }
        }
        appChangeReceiver = null
    }

    // ----------------------------------------------------------------------
    // MIRI-CTX-04f - "a new title landed" push.
    //
    // The event carries a timestamp and nothing else. Dart reacts by calling
    // getContentSignal, which keeps ONE source of truth for the content state
    // and keeps screen text off the broadcast bus entirely.
    // ----------------------------------------------------------------------
    private fun setupContentEventsChannel(flutterEngine: FlutterEngine) {
        EventChannel(flutterEngine.dartExecutor.binaryMessenger, CONTENT_EVENTS_CHANNEL)
            .setStreamHandler(object : EventChannel.StreamHandler {
                override fun onListen(arguments: Any?, events: EventChannel.EventSink?) {
                    contentEventSink = events
                    registerContentChangeReceiver()
                }

                override fun onCancel(arguments: Any?) {
                    unregisterContentChangeReceiver()
                    contentEventSink = null
                }
            })
    }

    private fun registerContentChangeReceiver() {
        if (contentChangeReceiver != null) return

        val receiver = object : BroadcastReceiver() {
            override fun onReceive(context: Context?, intent: Intent?) {
                if (intent?.action != MiriContentExtractor.ACTION_CONTENT_TITLE_CHANGED) return
                val at = System.currentTimeMillis()
                mainHandler.post { contentEventSink?.success(mapOf("timestamp" to at)) }
            }
        }

        registerReceiverCompat(receiver, IntentFilter(MiriContentExtractor.ACTION_CONTENT_TITLE_CHANGED))
        contentChangeReceiver = receiver
    }

    private fun unregisterContentChangeReceiver() {
        contentChangeReceiver?.let {
            try {
                unregisterReceiver(it)
            } catch (e: IllegalArgumentException) {
            }
        }
        contentChangeReceiver = null
    }

    private fun registerReceiverCompat(receiver: BroadcastReceiver, filter: IntentFilter) {
        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.TIRAMISU) {
            registerReceiver(receiver, filter, Context.RECEIVER_NOT_EXPORTED)
        } else {
            @Suppress("UnspecifiedRegisterReceiverFlag")
            registerReceiver(receiver, filter)
        }
    }

    private fun setupAccessibilityChannel(flutterEngine: FlutterEngine) {
        MethodChannel(flutterEngine.dartExecutor.binaryMessenger, ACCESSIBILITY_CHANNEL).setMethodCallHandler { call, result ->
            when (call.method) {
                "checkPermission" -> {
                    val enabledServices = Settings.Secure.getString(contentResolver, Settings.Secure.ENABLED_ACCESSIBILITY_SERVICES)
                    val isEnabled = enabledServices?.contains("$packageName/.MiriAccessibilityService") == true
                    result.success(isEnabled)
                }
                "requestPermission" -> {
                    val intent = Intent(Settings.ACTION_ACCESSIBILITY_SETTINGS)
                    startActivity(intent)
                    result.success(null)
                }
                // MIRI-CTX-04f: granted-in-Settings and actually-connected are
                // different facts. ColorOS kills the service and leaves the
                // toggle on. The UI needs to be able to say which one is true.
                "isServiceConnected" -> {
                    result.success(
                        mapOf(
                            "connected"      to MiriAccessibilityService.serviceConnected,
                            "lastEventAgeMs" to MiriAccessibilityService.lastEventAgeMs()
                        )
                    )
                }
                "getIdleTime" -> {
                    val pkg = call.argument<String>("packageName") ?: ""
                    if (pkg.isEmpty()) {
                        result.success(-1L)
                    } else {
                        result.success(MiriAccessibilityService.getIdleTimeMs(pkg))
                    }
                }
                "getCurrentPackage" -> {
                    result.success(MiriAccessibilityService.currentActivePackage)
                }
                // MIRI-IDLE-02 - one round trip instead of three.
                "getAmbientContext" -> {
                    val pkg = MiriAccessibilityService.currentActivePackage
                    result.success(
                        mapOf(
                            "packageName"            to pkg,
                            "idleMs"                 to MiriAccessibilityService.getCurrentIdleTimeMs(),
                            "lastForegroundChangeAt" to MiriAccessibilityService.lastForegroundChangeAt,
                            "scrollsPerMinute"       to MiriAccessibilityService.getCurrentScrollsPerMinute(),
                            "capturedAt"             to System.currentTimeMillis()
                        )
                    )
                }
                // -- MIRI-CTX-04 ---------------------------------------------
                // Counters, hashes, timings, skip reasons — plus the title
                // itself when and only when the user has opted in. Safe to
                // display in the AI Decision Trail.
                "getContentSignal" -> {
                    result.success(MiriContentExtractor.getSignalMetadata())
                }

                "getContentTitle" -> {
                    result.success(MiriContentExtractor.getTitleForEvaluation())
                }

                // MIRI-CTX-04i: the apps the student has allowed MIRI to read.
                // initFromPrefs first — the activity may be starting cold and
                // the set lives in SharedPreferences.
                "getContentPackages" -> {
                    MiriContentExtractor.initFromPrefs(this)
                    result.success(MiriContentExtractor.contentPackages.toList())
                }

                // Replaces the whole set. The extractor clears any held title
                // whose package just left the set, so revoking consent takes
                // effect immediately rather than at the next extraction.
                "setContentPackages" -> {
                    val list = call.argument<List<String>>("packages") ?: emptyList()
                    MiriContentExtractor.setContentPackages(this, list.toSet())
                    result.success(list)
                }

                // Master opt-in, driven by the Settings tab toggle
                // ("Cloud AI Context (Experimental)"). MIRI-CTX-04f: now
                // persisted, so the AccessibilityService is not fenced off
                // after a process restart. Turning it OFF wipes held content.
                "setContentAwarenessEnabled" -> {
                    val enabled = call.argument<Boolean>("enabled") ?: false
                    MiriContentExtractor.setEnabled(this, enabled)
                    result.success(enabled)
                }

                "isContentAwarenessEnabled" -> {
                    MiriContentExtractor.initFromPrefs(this)
                    result.success(MiriContentExtractor.contentAwarenessEnabled)
                }

                // DEVELOPMENT ONLY - dumps view IDs and screen text to logcat.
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
        MethodChannel(flutterEngine.dartExecutor.binaryMessenger, USAGE_CHANNEL).setMethodCallHandler { call, result ->
            when (call.method) {
                "checkPermission" -> {
                    result.success(hasUsagePermission())
                }
                "openUsageSettings" -> {
                    try {
                        val intent = Intent(Settings.ACTION_USAGE_ACCESS_SETTINGS)
                        intent.addFlags(Intent.FLAG_ACTIVITY_NEW_TASK)
                        startActivity(intent)
                        result.success(null)
                    } catch (e: Exception) {
                        result.error("SETTINGS_ERROR", e.message, null)
                    }
                }
                "getUsageStats" -> {
                    if (!hasUsagePermission()) {
                        result.error("PERMISSION_DENIED", "PACKAGE_USAGE_STATS permission not granted", null)
                        return@setMethodCallHandler
                    }
                    val beginTime = call.argument<Long>("beginTime")
                    val endTime = call.argument<Long>("endTime")
                    if (beginTime == null || endTime == null) {
                        result.error("INVALID_ARGS", "beginTime and endTime are required", null)
                        return@setMethodCallHandler
                    }
                    activityScope.launch {
                        try {
                            val output = withContext(Dispatchers.IO) {
                                withTimeout(4_000L) { fetchUsageStats(beginTime, endTime) }
                            }
                            withContext(Dispatchers.Main) { result.success(output) }
                        } catch (e: SecurityException) {
                            withContext(Dispatchers.Main) {
                                result.error("SECURITY_EXCEPTION", "SecurityException: ${e.message}", null)
                            }
                        } catch (e: TimeoutCancellationException) {
                            withContext(Dispatchers.Main) {
                                result.error("TIMEOUT", "getUsageStats timed out after 4 s", null)
                            }
                        } catch (e: Exception) {
                            withContext(Dispatchers.Main) {
                                result.error("USAGE_STATS_ERROR", e.message, null)
                            }
                        }
                    }
                }
                "getUsageEvents" -> {
                    if (!hasUsagePermission()) {
                        result.error("PERMISSION_DENIED", "PACKAGE_USAGE_STATS permission not granted", null)
                        return@setMethodCallHandler
                    }
                    val beginTime = call.argument<Long>("beginTime")
                    val endTime = call.argument<Long>("endTime")
                    if (beginTime == null || endTime == null) {
                        result.error("INVALID_ARGS", "beginTime and endTime are required", null)
                        return@setMethodCallHandler
                    }
                    activityScope.launch {
                        try {
                            val output = withContext(Dispatchers.IO) {
                                withTimeout(4_000L) { fetchUsageEvents(beginTime, endTime) }
                            }
                            withContext(Dispatchers.Main) { result.success(output) }
                        } catch (e: SecurityException) {
                            withContext(Dispatchers.Main) {
                                result.error("SECURITY_EXCEPTION", "SecurityException: ${e.message}", null)
                            }
                        } catch (e: TimeoutCancellationException) {
                            withContext(Dispatchers.Main) {
                                result.error("TIMEOUT", "getUsageEvents timed out after 4 s", null)
                            }
                        } catch (e: Exception) {
                            withContext(Dispatchers.Main) {
                                result.error("USAGE_EVENTS_ERROR", e.message, null)
                            }
                        }
                    }
                }
                else -> result.notImplemented()
            }
        }
    }

    // MIRI-INV-02 — friendly app labels.
    //
    // Resolved once per package per process. Two lookup routes because on
    // Android 11+ the first one throws for packages outside our visibility
    // set even though UsageStatsManager happily reported them. Returns the
    // package id only when both routes genuinely fail — Dart then humanises
    // it rather than showing "com.facebook.katana" to a student.
    private val appLabelCache = HashMap<String, String>()

    private fun resolveAppLabel(pkg: String): String {
        appLabelCache[pkg]?.let { return it }

        var label = ""
        try {
            val ai = packageManager.getApplicationInfo(pkg, 0)
            label = packageManager.getApplicationLabel(ai).toString().trim()
        } catch (e: Exception) { }

        if (label.isEmpty() || label == pkg) {
            try {
                val pi = packageManager.getPackageInfo(pkg, 0)
                label = pi.applicationInfo?.loadLabel(packageManager)?.toString()?.trim() ?: ""
            } catch (e: Exception) { }
        }

        if (label.isEmpty()) label = pkg
        appLabelCache[pkg] = label
        return label
    }

    // MIRI-INV-03 — "does this package have a launcher icon?"
    //
    // Background services, OEM daemons and preinstalled shells all report
    // foreground time through UsageStatsManager, and several of them carry
    // real-looking labels (Catalog, Video Meetings, Juggle, LVOverseas...) so
    // no name-based filter catches them. A launch intent does.
    //
    // Fails safe: if package visibility hides the intent we return true and the
    // app is kept, so a real app is never silently dropped from the inventory.
    private val launchableCache = HashMap<String, Boolean>()

    private fun isLaunchable(pkg: String): Boolean {
        launchableCache[pkg]?.let { return it }
        val value = try {
            packageManager.getLaunchIntentForPackage(pkg) != null
        } catch (e: Exception) {
            true
        }
        launchableCache[pkg] = value
        return value
    }

    private fun fetchUsageStats(beginTime: Long, endTime: Long): List<Map<String, Any>> {
        val usm = getSystemService(Context.USAGE_STATS_SERVICE) as UsageStatsManager
        val stats = usm.queryUsageStats(UsageStatsManager.INTERVAL_BEST, beginTime, endTime)
        if (stats.isNullOrEmpty()) return emptyList()

        return stats.filter { it.totalTimeInForeground > 0 }.mapNotNull { stat ->
            val pkg = stat.packageName ?: return@mapNotNull null
            if (pkg.isBlank()) return@mapNotNull null
            val appName = resolveAppLabel(pkg)
            var category = -1
            try {
                val ai = packageManager.getApplicationInfo(pkg, 0)
                if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.O) category = ai.category
            } catch (e: Exception) { }
            mapOf("packageName" to pkg, "appName" to appName, "totalTimeInForeground" to stat.totalTimeInForeground, "lastTimeUsed" to stat.lastTimeUsed, "category" to category, "launchable" to isLaunchable(pkg))
        }
    }

    private fun fetchUsageEvents(beginTime: Long, endTime: Long): List<Map<String, Any>> {
        val usm = getSystemService(Context.USAGE_STATS_SERVICE) as UsageStatsManager
        val events = usm.queryEvents(beginTime, endTime)
        val out = ArrayList<Map<String, Any>>()
        val e = UsageEvents.Event()
        while (events.hasNextEvent()) {
            events.getNextEvent(e)
            val type = e.eventType
            if (type == UsageEvents.Event.MOVE_TO_FOREGROUND || type == UsageEvents.Event.MOVE_TO_BACKGROUND) {
                val pkg = e.packageName ?: continue
                if (pkg.isBlank()) continue
                // MIRI-DEFENSE-T4: className = which screen of the app, so the Dart side
                // can tell one screen pausing from the whole app leaving.
                out.add(mapOf("packageName" to pkg, "eventType" to type, "timeStamp" to e.timeStamp, "className" to (e.className ?: "")))
            }
        }
        return out
    }

    private fun hasUsagePermission(): Boolean {
        return try {
            val appOps = getSystemService(Context.APP_OPS_SERVICE) as AppOpsManager
            val mode = appOps.checkOpNoThrow(AppOpsManager.OPSTR_GET_USAGE_STATS, Process.myUid(), packageName)
            mode == AppOpsManager.MODE_ALLOWED
        } catch (e: Exception) {
            false
        }
    }
}
