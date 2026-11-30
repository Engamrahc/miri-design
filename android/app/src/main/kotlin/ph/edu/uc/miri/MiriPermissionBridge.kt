package ph.edu.uc.miri

import android.app.AppOpsManager
import android.content.ActivityNotFoundException
import android.content.ComponentName
import android.content.Context
import android.content.Intent
import android.net.Uri
import android.os.Build
import android.os.Bundle
import android.provider.Settings
import android.text.TextUtils
import io.flutter.embedding.engine.FlutterEngine
import io.flutter.plugin.common.MethodChannel

/**
 * MIRI-PERM-07 - the bridge behind every Enable button.
 *
 * Without this registered, MethodChannel('ph.edu.uc.miri/permissions') does not
 * exist, AccessBridge's calls fail, and the buttons do nothing when tapped.
 *
 * Each open* method targets the most specific screen Android will give us, and
 * falls back to the app detail page rather than throwing - a wrong-but-close
 * screen beats a dead button.
 */
object MiriPermissionBridge {

    private const val CHANNEL = "ph.edu.uc.miri/permissions"

    /** MUST match android:name of the service entry in AndroidManifest.xml. */
    private const val A11Y_CLASS = "ph.edu.uc.miri.MiriAccessibilityService"

    fun register(engine: FlutterEngine, context: Context) {
        MethodChannel(engine.dartExecutor.binaryMessenger, CHANNEL)
            .setMethodCallHandler { call, result ->
                when (call.method) {
                    "sdkInt" -> result.success(Build.VERSION.SDK_INT)

                    "status" -> result.success(
                        mapOf(
                            "usageAccess" to hasUsageAccess(context),
                            "overlay" to hasOverlay(context),
                            "accessibility" to hasAccessibility(context)
                        )
                    )

                    "openUsageAccess" -> {
                        openUsageAccess(context); result.success(true)
                    }
                    "openOverlay" -> {
                        openOverlay(context); result.success(true)
                    }
                    "openAccessibility" -> {
                        openAccessibility(context); result.success(true)
                    }
                    "openBluetoothSettings" -> {
                        start(context, Intent(Settings.ACTION_BLUETOOTH_SETTINGS))
                        result.success(true)
                    }
                    "openAppSettings" -> {
                        openAppDetails(context); result.success(true)
                    }

                    else -> result.notImplemented()
                }
            }
    }

    // -- status ---------------------------------------------------------------

    private fun hasUsageAccess(ctx: Context): Boolean = try {
        val ops = ctx.getSystemService(Context.APP_OPS_SERVICE) as AppOpsManager
        val mode = if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.Q) {
            ops.unsafeCheckOpNoThrow(
                AppOpsManager.OPSTR_GET_USAGE_STATS,
                android.os.Process.myUid(),
                ctx.packageName
            )
        } else {
            @Suppress("DEPRECATION")
            ops.checkOpNoThrow(
                AppOpsManager.OPSTR_GET_USAGE_STATS,
                android.os.Process.myUid(),
                ctx.packageName
            )
        }
        mode == AppOpsManager.MODE_ALLOWED
    } catch (e: Exception) {
        false
    }

    private fun hasOverlay(ctx: Context): Boolean = try {
        Settings.canDrawOverlays(ctx)
    } catch (e: Exception) {
        false
    }

    /**
     * Read from Settings.Secure rather than an in-process flag. The service is
     * killed and restarted by OEM battery management without the app being
     * told, so a cached boolean goes stale and reports enabled when it is not.
     */
    private fun hasAccessibility(ctx: Context): Boolean = try {
        val enabled = Settings.Secure.getString(
            ctx.contentResolver,
            Settings.Secure.ENABLED_ACCESSIBILITY_SERVICES
        )
        var found = false
        if (!TextUtils.isEmpty(enabled)) {
            val splitter = TextUtils.SimpleStringSplitter(':')
            splitter.setString(enabled)
            val target = ComponentName(ctx.packageName, A11Y_CLASS)
            while (splitter.hasNext()) {
                val parsed = ComponentName.unflattenFromString(splitter.next())
                if (parsed != null && parsed == target) {
                    found = true
                    break
                }
            }
        }
        found
    } catch (e: Exception) {
        false
    }

    // -- navigation -----------------------------------------------------------

    private fun start(ctx: Context, intent: Intent): Boolean = try {
        intent.addFlags(Intent.FLAG_ACTIVITY_NEW_TASK)
        ctx.startActivity(intent)
        true
    } catch (e: ActivityNotFoundException) {
        false
    } catch (e: Exception) {
        false
    }

    /** MIRI's own row in the app detail page - as specific as Android allows. */
    private fun openAppDetails(ctx: Context) {
        start(
            ctx,
            Intent(
                Settings.ACTION_APPLICATION_DETAILS_SETTINGS,
                Uri.fromParts("package", ctx.packageName, null)
            )
        )
    }

    /**
     * The package: URI takes the user straight to MIRI's own toggle rather
     * than the full app list.
     */
    private fun openOverlay(ctx: Context) {
        val direct = Intent(
            Settings.ACTION_MANAGE_OVERLAY_PERMISSION,
            Uri.fromParts("package", ctx.packageName, null)
        )
        if (!start(ctx, direct)) {
            if (!start(ctx, Intent(Settings.ACTION_MANAGE_OVERLAY_PERMISSION))) {
                openAppDetails(ctx)
            }
        }
    }

    /**
     * Usage access has no official per-app deep link. The fragment-args extras
     * make several OEM builds - ColorOS included - scroll to and highlight
     * MIRI's row. Where unsupported they are ignored, costing nothing.
     */
    private fun openUsageAccess(ctx: Context) {
        val intent = Intent(Settings.ACTION_USAGE_ACCESS_SETTINGS)
        withHighlight(intent, ctx.packageName)
        if (!start(ctx, intent)) {
            if (!start(ctx, Intent(Settings.ACTION_USAGE_ACCESS_SETTINGS))) {
                openAppDetails(ctx)
            }
        }
    }

    /**
     * Android exposes no intent that opens a single accessibility service, so
     * this opens the list with MIRI's component passed as a fragment arg. The
     * Dart side names the entry to look for as a backstop.
     */
    private fun openAccessibility(ctx: Context) {
        val intent = Intent(Settings.ACTION_ACCESSIBILITY_SETTINGS)
        withHighlight(intent, ComponentName(ctx.packageName, A11Y_CLASS).flattenToString())
        if (!start(ctx, intent)) {
            if (!start(ctx, Intent(Settings.ACTION_ACCESSIBILITY_SETTINGS))) {
                openAppDetails(ctx)
            }
        }
    }

    private fun withHighlight(intent: Intent, key: String) {
        val args = Bundle()
        args.putString(":settings:fragment_args_key", key)
        intent.putExtra(":settings:fragment_args_key", key)
        intent.putExtra(":settings:show_fragment_args", args)
    }
}