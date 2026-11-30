// lib/core/widgets/access_center.dart
//
// One screen for every grant MIRI needs: Usage Access, Display over other apps,
// Accessibility, Bluetooth, Notifications.
//
// DESIGN RULE, learned the hard way: never tell the user where to go. Take them
// there. Every tile's button opens the exact system screen, and where Android
// gives us no deep link (Accessibility), the tile names the entry to look for.
//
// Every one of these grants is awarded in another app, so MIRI is always
// backgrounded before the answer comes back. That is why this refreshes on
// AppLifecycleState.resumed rather than trusting any request call's return.

import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_blue_plus/flutter_blue_plus.dart';
import 'package:permission_handler/permission_handler.dart';

// ─────────────────────────────────────────────────────────────────────────────
// Bridge
// ─────────────────────────────────────────────────────────────────────────────

class AccessBridge {
  static const MethodChannel _ch = MethodChannel('ph.edu.uc.miri/permissions');

  static int _sdkInt = 0;

  static Future<int> sdkInt() async {
    if (!Platform.isAndroid) return 0;
    if (_sdkInt != 0) return _sdkInt;
    try {
      _sdkInt = await _ch.invokeMethod<int>('sdkInt') ?? 0;
    } catch (_) {
      _sdkInt = 0;
    }
    return _sdkInt;
  }

  static Future<Map<String, bool>> nativeStatus() async {
    if (!Platform.isAndroid) return const {};
    try {
      final raw = await _ch.invokeMapMethod<String, dynamic>('status');
      return (raw ?? {}).map((k, v) => MapEntry(k, v == true));
    } catch (_) {
      return const {};
    }
  }

  static Future<void> _open(String method) async {
    if (!Platform.isAndroid) return;
    try {
      await _ch.invokeMethod(method);
    } catch (_) {
      // Native already falls back to the app detail page; a crash here would
      // be worse than a no-op.
    }
  }

  static Future<void> openUsageAccess() => _open('openUsageAccess');
  static Future<void> openOverlay() => _open('openOverlay');
  static Future<void> openAccessibility() => _open('openAccessibility');
  static Future<void> openBluetoothSettings() => _open('openBluetoothSettings');
  static Future<void> openAppSettings() => _open('openAppSettings');

  // ── Bluetooth ────────────────────────────────────────────────────────────
  //
  // THE BRANCH THAT WAS MISSING. On Android 12+ (API 31) the gate is
  // BLUETOOTH_SCAN + BLUETOOTH_CONNECT. On Android 11 and below those runtime
  // permissions DO NOT EXIST - a BLE scan is gated on ACCESS_FINE_LOCATION
  // instead. Requesting scan/connect on SDK 30 returns not-granted forever, no
  // dialog ever appears, and a caller that reads that as a refusal locks the
  // student out of pairing with no way back. That is what happened on the OPPO
  // CPH2037 (Android 11) and on Louie's handset: the permission was not denied,
  // it did not exist.

  static Future<bool> bluetoothGranted() async {
    if (!Platform.isAndroid) return true;
    final sdk = await sdkInt();
    if (sdk >= 31) {
      return await Permission.bluetoothScan.isGranted &&
          await Permission.bluetoothConnect.isGranted;
    }
    return Permission.locationWhenInUse.isGranted;
  }

  /// Requests whatever this OS version actually needs and returns the resulting
  /// grant state, so callers never have to know which branch they are on.
  static Future<bool> requestBluetooth() async {
    if (!Platform.isAndroid) return true;
    final sdk = await sdkInt();
    if (sdk >= 31) {
      await [Permission.bluetoothScan, Permission.bluetoothConnect].request();
    } else {
      await Permission.locationWhenInUse.request();
    }
    return bluetoothGranted();
  }

  /// True only when the OS will no longer show a dialog - the one case where
  /// sending someone to Settings is the right move rather than a cop-out.
  static Future<bool> bluetoothPermanentlyDenied() async {
    if (!Platform.isAndroid) return false;
    final sdk = await sdkInt();
    if (sdk >= 31) {
      return await Permission.bluetoothScan.isPermanentlyDenied ||
          await Permission.bluetoothConnect.isPermanentlyDenied;
    }
    return Permission.locationWhenInUse.isPermanentlyDenied;
  }

  /// Permission granted but the radio is off - a different problem with a
  /// different fix, and worth saying so instead of showing a green check.
  static Future<bool> bluetoothAdapterOn() async {
    try {
      final state = await FlutterBluePlus.adapterState.first.timeout(
        const Duration(seconds: 2),
      );
      return state == BluetoothAdapterState.on;
    } catch (_) {
      return false;
    }
  }

  static Future<bool> notificationsGranted() async {
    if (!Platform.isAndroid) return true;
    if (await sdkInt() < 33) return true;
    return Permission.notification.isGranted;
  }

  static Future<void> requestNotifications() async {
    if (!Platform.isAndroid) return;
    if (await sdkInt() < 33) return;
    await Permission.notification.request();
  }
}

// ─────────────────────────────────────────────────────────────────────────────
// Model
// ─────────────────────────────────────────────────────────────────────────────

class AccessSnapshot {
  const AccessSnapshot({
    this.usageAccess = false,
    this.overlay = false,
    this.accessibility = false,
    this.bluetooth = false,
    this.bluetoothOn = false,
    this.notifications = false,
  });

  final bool usageAccess;
  final bool overlay;
  final bool accessibility;
  final bool bluetooth;
  final bool bluetoothOn;
  final bool notifications;

  /// The two MIRI genuinely cannot run without.
  bool get coreReady => usageAccess && accessibility;

  int get grantedCount => [
    usageAccess,
    overlay,
    accessibility,
    bluetooth,
    notifications,
  ].where((g) => g).length;

  static const int total = 5;

  static Future<AccessSnapshot> read() async {
    final native = await AccessBridge.nativeStatus();
    final results = await Future.wait([
      AccessBridge.bluetoothGranted(),
      AccessBridge.bluetoothAdapterOn(),
      AccessBridge.notificationsGranted(),
    ]);
    return AccessSnapshot(
      usageAccess: native['usageAccess'] ?? false,
      overlay: native['overlay'] ?? false,
      accessibility: native['accessibility'] ?? false,
      bluetooth: results[0],
      bluetoothOn: results[1],
      notifications: results[2],
    );
  }
}

enum AccessTile { usage, overlay, accessibility, bluetooth, notifications }

// ─────────────────────────────────────────────────────────────────────────────
// UI
// ─────────────────────────────────────────────────────────────────────────────

/// Full page. Push this from anywhere that hits a missing grant.
class AccessCenterPage extends StatelessWidget {
  const AccessCenterPage({super.key, this.highlight});

  /// Tile to draw attention to - e.g. AccessTile.bluetooth when the student
  /// arrived here from a failed BLE scan.
  final AccessTile? highlight;

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      appBar: AppBar(title: const Text('Access')),
      body: SingleChildScrollView(
        padding: const EdgeInsets.fromLTRB(16, 8, 16, 32),
        child: AccessCenter(highlight: highlight),
      ),
    );
  }
}

class AccessCenter extends StatefulWidget {
  const AccessCenter({super.key, this.onChanged, this.highlight});

  /// Fires on every refresh so a host screen can auto-advance once the grants
  /// it cares about have landed.
  final ValueChanged<AccessSnapshot>? onChanged;

  final AccessTile? highlight;

  @override
  State<AccessCenter> createState() => _AccessCenterState();
}

class _AccessCenterState extends State<AccessCenter>
    with WidgetsBindingObserver {
  AccessSnapshot _snap = const AccessSnapshot();
  bool _loading = true;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    _refresh();
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    super.dispose();
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state == AppLifecycleState.resumed) _refresh();
  }

  Future<void> _refresh() async {
    final snap = await AccessSnapshot.read();
    if (!mounted) return;
    setState(() {
      _snap = snap;
      _loading = false;
    });
    widget.onChanged?.call(snap);
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);

    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        _Header(snapshot: _snap, loading: _loading),
        const SizedBox(height: 16),

        _AccessTileView(
          icon: Icons.query_stats_rounded,
          title: 'Usage access',
          body:
              'Lets MIRI see which app is in front, and for how long. This '
              'is what the focus model reads.',
          granted: _snap.usageAccess,
          required: true,
          highlighted: widget.highlight == AccessTile.usage,
          actionLabel: 'Open usage access',
          onTap: () async {
            await AccessBridge.openUsageAccess();
          },
        ),

        _AccessTileView(
          icon: Icons.picture_in_picture_alt_rounded,
          title: 'Display over other apps',
          body:
              'Lets the MIRI face appear over whatever you are using when '
              'you drift from a scheduled block.',
          granted: _snap.overlay,
          highlighted: widget.highlight == AccessTile.overlay,
          actionLabel: 'Open overlay settings',
          onTap: () async {
            await AccessBridge.openOverlay();
          },
        ),

        _AccessTileView(
          icon: Icons.accessibility_new_rounded,
          title: 'Accessibility service',
          body:
              'Lets MIRI notice app switches the moment they happen instead '
              'of polling, and see when the screen has gone untouched.',
          granted: _snap.accessibility,
          required: true,
          highlighted: widget.highlight == AccessTile.accessibility,
          // Android exposes no deep link to a single service, so name the path
          // rather than leaving the student to hunt for it.
          hint: 'Tap "Installed apps" or "Downloaded services", then MIRI.',
          actionLabel: 'Open accessibility',
          onTap: () async {
            await AccessBridge.openAccessibility();
          },
        ),

        _AccessTileView(
          icon: Icons.bluetooth_rounded,
          title: 'Bluetooth',
          body:
              'Connects the MIRI hardware companion so its face matches the '
              'one on screen.',
          granted: _snap.bluetooth,
          highlighted: widget.highlight == AccessTile.bluetooth,
          warning: _snap.bluetooth && !_snap.bluetoothOn
              ? 'Granted, but Bluetooth is switched off.'
              : null,
          actionLabel: _snap.bluetooth
              ? 'Turn on Bluetooth'
              : 'Allow Bluetooth',
          onTap: () async {
            if (_snap.bluetooth) {
              await AccessBridge.openBluetoothSettings();
            } else {
              final granted = await AccessBridge.requestBluetooth();
              // Only send them to Settings when the OS will genuinely never
              // ask again. A first refusal just means ask again later.
              if (!granted && await AccessBridge.bluetoothPermanentlyDenied()) {
                await AccessBridge.openAppSettings();
              }
            }
            await _refresh();
          },
        ),

        _AccessTileView(
          icon: Icons.notifications_active_rounded,
          title: 'Notifications',
          body:
              'Keeps MIRI running in the background so it can watch a whole '
              'study block, not just the minutes the app is open.',
          granted: _snap.notifications,
          highlighted: widget.highlight == AccessTile.notifications,
          actionLabel: 'Allow notifications',
          onTap: () async {
            await AccessBridge.requestNotifications();
            if (!await AccessBridge.notificationsGranted()) {
              await AccessBridge.openAppSettings();
            }
            await _refresh();
          },
        ),

        const SizedBox(height: 8),
        TextButton.icon(
          onPressed: _refresh,
          icon: const Icon(Icons.refresh_rounded, size: 18),
          label: const Text('Re-check'),
        ),
        Padding(
          padding: const EdgeInsets.symmetric(horizontal: 8),
          child: Text(
            'On ColorOS, also allow MIRI to run in the background under '
            'Battery > App battery usage, or the service will be stopped '
            'while you study.',
            style: theme.textTheme.bodySmall?.copyWith(
              color: theme.colorScheme.onSurfaceVariant,
            ),
          ),
        ),
      ],
    );
  }
}

class _Header extends StatelessWidget {
  const _Header({required this.snapshot, required this.loading});

  final AccessSnapshot snapshot;
  final bool loading;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final ready = snapshot.coreReady;

    return Card(
      elevation: 0,
      color: ready
          ? theme.colorScheme.secondaryContainer
          : theme.colorScheme.errorContainer,
      child: Padding(
        padding: const EdgeInsets.all(16),
        child: Row(
          children: [
            Icon(
              ready ? Icons.verified_rounded : Icons.priority_high_rounded,
              color: ready
                  ? theme.colorScheme.onSecondaryContainer
                  : theme.colorScheme.onErrorContainer,
            ),
            const SizedBox(width: 12),
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(
                    loading
                        ? 'Checking access\u2026'
                        : ready
                        ? 'MIRI is watching'
                        : 'MIRI cannot watch yet',
                    style: theme.textTheme.titleMedium,
                  ),
                  const SizedBox(height: 2),
                  Text(
                    '${snapshot.grantedCount} of ${AccessSnapshot.total} granted',
                    style: theme.textTheme.bodySmall,
                  ),
                ],
              ),
            ),
          ],
        ),
      ),
    );
  }
}

class _AccessTileView extends StatelessWidget {
  const _AccessTileView({
    required this.icon,
    required this.title,
    required this.body,
    required this.granted,
    required this.actionLabel,
    required this.onTap,
    this.required = false,
    this.highlighted = false,
    this.hint,
    this.warning,
  });

  final IconData icon;
  final String title;
  final String body;
  final bool granted;
  final bool required;
  final bool highlighted;
  final String? hint;
  final String? warning;
  final String actionLabel;
  final Future<void> Function() onTap;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final ok = granted && warning == null;
    final flagged = highlighted && !ok;

    return Card(
      elevation: 0,
      margin: const EdgeInsets.only(bottom: 10),
      shape: RoundedRectangleBorder(
        borderRadius: BorderRadius.circular(14),
        side: BorderSide(
          color: flagged
              ? theme.colorScheme.primary
              : theme.dividerColor.withValues(alpha: 0.4),
          width: flagged ? 2 : 1,
        ),
      ),
      child: Padding(
        padding: const EdgeInsets.fromLTRB(14, 14, 14, 8),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Row(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Icon(icon, size: 22, color: theme.colorScheme.primary),
                const SizedBox(width: 12),
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Row(
                        children: [
                          Flexible(
                            child: Text(
                              title,
                              style: theme.textTheme.titleSmall,
                            ),
                          ),
                          if (required) ...[
                            const SizedBox(width: 6),
                            Text(
                              'Required',
                              style: theme.textTheme.labelSmall?.copyWith(
                                color: theme.colorScheme.error,
                              ),
                            ),
                          ],
                        ],
                      ),
                      const SizedBox(height: 4),
                      Text(body, style: theme.textTheme.bodySmall),
                      if (hint != null && !granted) ...[
                        const SizedBox(height: 4),
                        Text(
                          hint!,
                          style: theme.textTheme.bodySmall?.copyWith(
                            fontStyle: FontStyle.italic,
                            color: theme.colorScheme.onSurfaceVariant,
                          ),
                        ),
                      ],
                      if (warning != null) ...[
                        const SizedBox(height: 4),
                        Text(
                          warning!,
                          style: theme.textTheme.bodySmall?.copyWith(
                            color: theme.colorScheme.error,
                          ),
                        ),
                      ],
                    ],
                  ),
                ),
                const SizedBox(width: 8),
                Icon(
                  ok
                      ? Icons.check_circle_rounded
                      : Icons.radio_button_unchecked,
                  size: 20,
                  color: ok
                      ? Colors.green.shade600
                      : theme.colorScheme.outlineVariant,
                ),
              ],
            ),
            Align(
              alignment: Alignment.centerRight,
              child: TextButton(
                onPressed: onTap,
                child: Text(ok ? 'Review' : actionLabel),
              ),
            ),
          ],
        ),
      ),
    );
  }
}
