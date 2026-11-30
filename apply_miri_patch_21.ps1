# apply_miri_patch_21.ps1
#
# MIRI - Patch 21: make the Enable buttons actually open the right screen.
#
#   MIRI-PERM-07  THE REASON NOTHING HAPPENS ON TAP.
#                 AccessBridge talks over MethodChannel
#                 'ph.edu.uc.miri/permissions'. If MiriPermissionBridge was
#                 never registered in MainActivity.configureFlutterEngine, that
#                 channel does not exist: every openUsageAccess /
#                 openAccessibility / openOverlay call fails and the button
#                 does nothing at all. This creates the Kotlin bridge and
#                 registers it.
#
#                 The bridge opens the EXACT screen, not a settings root:
#                   overlay      -> MIRI's own "Display over other apps" toggle
#                                   (package: URI)
#                   app settings -> MIRI's app detail / permissions page
#                   usage access -> the usage-access list, with MIRI's row
#                                   highlighted where the OEM supports it
#                   accessibility-> the accessibility list with MIRI's service
#                                   passed as a fragment arg (Android exposes
#                                   no true per-service deep link)
#
#   MIRI-PERM-08  The BLE pairing screen pushed its own AccessCenterPage. It
#                 now pushes AccessSectionPage - the same rows as the Settings
#                 tab, so there is one permissions surface, not two.
#
# PREREQUISITE - copy in the updated file first (it adds AccessSectionPage):
#     lib\core\widgets\access_section.dart
#
# Run from the repo root:
#     powershell -ExecutionPolicy Bypass -File .\apply_miri_patch_21.ps1

$ErrorActionPreference = 'Stop'

$kotlinDir    = 'android\app\src\main\kotlin\ph\edu\uc\miri'
$bridgePath   = "$kotlinDir\MiriPermissionBridge.kt"
$mainPath     = "$kotlinDir\MainActivity.kt"
$blePath      = 'lib\screens\onboarding\ble_pairing_screen.dart'
$sectionPath  = 'lib\core\widgets\access_section.dart'

foreach ($required in @($mainPath, $blePath, $sectionPath)) {
    if (-not (Test-Path $required)) { throw "Not found: $required`nRun from the repo root." }
}

$sectionText = [System.IO.File]::ReadAllText($sectionPath)
if ($sectionText -notmatch 'class AccessSectionPage') {
    throw "$sectionPath does not contain AccessSectionPage.`nCopy in the updated access_section.dart first."
}

$utf8NoBom = New-Object System.Text.UTF8Encoding($false)
$pending   = @{}

# =============================================================================
# 1. MiriPermissionBridge.kt
# =============================================================================

Write-Host "`n[1/3] MiriPermissionBridge.kt" -ForegroundColor Cyan

$bridgeSrc = @'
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
'@

if (Test-Path $bridgePath) {
    Write-Host "  -   already exists, leaving it alone" -ForegroundColor DarkYellow
} else {
    $pending[$bridgePath] = $bridgeSrc
    Write-Host "  +   will create MiriPermissionBridge.kt" -ForegroundColor DarkGreen
}

# =============================================================================
# 2. Register it in MainActivity
# =============================================================================

Write-Host "`n[2/3] MainActivity.kt" -ForegroundColor Cyan

$mainText = [System.IO.File]::ReadAllText($mainPath)

if ($mainText -match 'MiriPermissionBridge\.register') {
    Write-Host "  -   already registered, skipping" -ForegroundColor DarkYellow
} else {
    $anchor = [regex]::Match($mainText, '(?m)^(\s*)super\.configureFlutterEngine\(flutterEngine\)\r?\n')
    if (-not $anchor.Success) {
        throw @"
[MainActivity] could not find 'super.configureFlutterEngine(flutterEngine)'.
Add this line yourself inside configureFlutterEngine:
    MiriPermissionBridge.register(flutterEngine, this)
"@
    }
    $indent = $anchor.Groups[1].Value
    $insert = "$indent// MIRI-PERM-07: without this the permissions channel does not`n" +
              "$indent// exist and every Enable button in the Access section is inert.`n" +
              "${indent}MiriPermissionBridge.register(flutterEngine, this)`n"

    $mainText = $mainText.Insert($anchor.Index + $anchor.Length, $insert)
    $pending[$mainPath] = $mainText
    Write-Host "  ok  registration inserted" -ForegroundColor DarkGreen
}

# =============================================================================
# 3. BLE pairing screen -> AccessSectionPage
# =============================================================================

Write-Host "`n[3/3] ble_pairing_screen.dart" -ForegroundColor Cyan

$bleText = [System.IO.File]::ReadAllText($blePath)

if ($bleText -match 'AccessSectionPage') {
    Write-Host "  -   already routed to AccessSectionPage, skipping" -ForegroundColor DarkYellow
} else {
    $blockPattern = '(?s)    if \(!granted\) \{.*?\r?\n      return;\r?\n    \}'
    $blockHits = [regex]::Matches($bleText, $blockPattern)
    if ($blockHits.Count -ne 1) {
        throw "[ble] expected 1 !granted block, found $($blockHits.Count)."
    }

    $newBlock = @'
    if (!granted) {
      if (!mounted) return;

      // MIRI-PERM-08: one permissions surface, not two. This opens the same
      // rows the Settings tab shows, so a student who fixes Bluetooth here
      // has already learned where everything else lives.
      await Navigator.of(context).push(
        MaterialPageRoute<void>(
          builder: (_) => const AccessSectionPage(),
        ),
      );
      if (!mounted) return;

      // They may have granted it while they were in there.
      if (await AccessBridge.bluetoothGranted() &&
          await AccessBridge.bluetoothAdapterOn()) {
        if (!mounted) return;
        await ref.read(bleStateProvider.notifier).startScan();
      }
      return;
    }
'@

    $bleText = $bleText.Replace($blockHits[0].Value, $newBlock)
    if ($bleText -notmatch 'AccessSectionPage') { throw '[ble] Replace() was a no-op.' }

    # Route through the section, so drop the now-unused center import if the
    # file no longer references anything from it beyond AccessBridge.
    if ($bleText -notmatch 'AccessCenterPage|AccessTile') {
        $oldImport = "import '../../core/widgets/access_center.dart';"
        if ($bleText.Contains($oldImport)) {
            $bleText = $bleText.Replace(
                $oldImport,
                "import '../../core/widgets/access_center.dart';`nimport '../../core/widgets/access_section.dart';")
        } else {
            throw '[ble] could not find the access_center import to sit beside.'
        }
    }
    Write-Host "  ok  now pushes AccessSectionPage" -ForegroundColor DarkGreen
    $pending[$blePath] = $bleText
}

# =============================================================================
# Commit
# =============================================================================

if ($pending.Count -eq 0) {
    Write-Host "`nNothing to do - already applied." -ForegroundColor Green
    exit 0
}

$backupDir = ".miri_backup_" + (Get-Date -Format 'yyyyMMdd_HHmmss')
New-Item -ItemType Directory -Path $backupDir -Force | Out-Null

foreach ($target in @($pending.Keys)) {
    if ($target.Length -gt 260 -or $target -match "[`r`n]") {
        throw 'Refusing to write: target is not a file path.'
    }
    if (Test-Path $target) {
        Copy-Item -LiteralPath $target `
            -Destination (Join-Path $backupDir ($target -replace '[\\/]', '__')) -Force
    }
    [System.IO.File]::WriteAllText(
        (Join-Path (Get-Location) $target), $pending[$target], $utf8NoBom)
    Write-Host "  wrote $target" -ForegroundColor DarkGreen
}

Write-Host "`nPatch 21 complete - $($pending.Count) files." -ForegroundColor Green
Write-Host "Backup: $backupDir"
Write-Host ""
Write-Host "Kotlin changed, so rebuild properly:" -ForegroundColor Yellow
Write-Host "  flutter clean"
Write-Host "  flutter pub get"
Write-Host "  flutter run"
Write-Host ""
Write-Host "Then tap each Enable in Settings > Permissions. Every one must"
Write-Host "leave MIRI and land on a system screen. If a button still does"
Write-Host "nothing, the channel is not registered - check MainActivity."
