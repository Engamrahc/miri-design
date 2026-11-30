Write-Host ""
Write-Host "MIRI - in-app surface probe + simultaneous SW/HW dispatch" -ForegroundColor Cyan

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
# 1. Surface probe - can this phone tell YouTube Shorts from YouTube?
# =====================================================================
Patch-File 'android\app\src\main\kotlin\ph\edu\uc\miri\MiriAccessibilityService.kt' 'MIRI-SURFACE-PROBE' @(
    @{
        Label   = 'log window class name on every window change'
        Find    = @'
        if (event.eventType == AccessibilityEvent.TYPE_WINDOW_STATE_CHANGED) {
            if (pkgName != currentActivePackage && !isIgnoredPackage(pkgName)) {
'@
        Replace = @'
        if (event.eventType == AccessibilityEvent.TYPE_WINDOW_STATE_CHANGED) {

            // MIRI-SURFACE-PROBE (diagnostic - remove before submission)
            // YouTube Shorts and a YouTube lecture are the SAME package, so a
            // package-level signal cannot separate them. The window's component
            // class name sometimes can. This logs it for every window change,
            // including changes INSIDE the current app, so we can find out
            // whether this phone exposes a distinguishable Shorts surface.
            // className is a component identifier, not screen content.
            if (!isIgnoredPackage(pkgName)) {
                Log.i(
                    "MiriSurface",
                    "pkg=" + pkgName + "  class=" + (event.className ?: "null")
                )
            }

            if (pkgName != currentActivePackage && !isIgnoredPackage(pkgName)) {
'@
    }
)

# =====================================================================
# 2. main.dart - overlay + BLE fire from ONE listener, at the same time
# =====================================================================
Patch-File 'lib\main.dart' 'SIMULTANEOUS-DISPATCH' @(
    @{
        Label   = 'import ble provider symbols'
        Find    = @'
import 'providers/ble_provider.dart';
'@
        Replace = @'
import 'providers/ble_provider.dart'; // bleTransportProvider, bleStateProvider
'@
    },
    @{
        Label   = 'co-dispatch software + hardware'
        Find    = @'
    ref.listen(miriSynthesisProvider, (previous, next) {
      if (next == null) return;
      if (next.buddyEmotion == previous?.buddyEmotion) return;

      // Update the Native overlay with the new string state
      SystemBridge.instance.updateOverlayEmotion(next.buddyEmotion.name);
    });
'@
        Replace = @'
    // SIMULTANEOUS-DISPATCH
    // The hardware command used to be sent from DashboardScreen.build() while
    // the software update was sent from here. Two listeners in two widgets
    // meant the buddy only reacted while that particular screen happened to be
    // mounted - so "software and hardware react together" was not guaranteed.
    // Both now leave from this listener, which lives on the root widget and is
    // always mounted, so the ESP32 and the app change state on the same frame.
    ref.listen(miriSynthesisProvider, (previous, next) {
      if (next == null) return;
      if (next.buddyEmotion == previous?.buddyEmotion) return;

      // Hardware: ambient physical cue (no-ops safely when not connected).
      ref.read(bleStateProvider.notifier).sendCommand(next.buddyCommand);

      // Software: native surface state.
      SystemBridge.instance.updateOverlayEmotion(next.buddyEmotion.name);

      debugPrint(
        '[MIRI] dispatch ${next.buddyEmotion.name} '
        '(class=${next.focusClass?.label ?? "none"}, '
        'source=${next.isHeuristicOverride ? "heuristic" : "model"})',
      );
    });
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
Write-Host " Then run this, open YouTube, watch a normal video, then swipe into Shorts:" -ForegroundColor Cyan
Write-Host "   flutter run" -ForegroundColor White
Write-Host "   adb logcat -s MiriSurface" -ForegroundColor White
Write-Host ""
Write-Host " Paste what MiriSurface prints for both screens." -ForegroundColor DarkGray
