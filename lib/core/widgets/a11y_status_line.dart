// lib/core/widgets/a11y_status_line.dart
//
// PILOT-FIX-03 - say WHICH accessibility problem it is.
//
// Two different facts, and the old copy only knew one of them:
//   * enabled  - MIRI is switched on in Settings > Accessibility.
//   * running  - Android has actually bound the service to this process
//                (MiriAccessibilityService.serviceConnected).
// ColorOS (OPPO) often leaves the toggle ON while the service is not running,
// most reliably right after the app is reinstalled or updated (every
// `flutter run` / new APK). The old message told the student to "enable" a
// switch that was already on. The fix on the phone is to turn it off and on.

import 'package:flutter/material.dart';

import '../../services/system_bridge_content.dart';
import '../theme/app_theme.dart';
import 'access_center.dart';

class A11yStatusLine extends StatefulWidget {
  const A11yStatusLine({super.key, this.whenRunning});

  /// Shown when the service IS running (e.g. "No interaction data yet.").
  /// Null shows nothing.
  final String? whenRunning;

  @override
  State<A11yStatusLine> createState() => _A11yStatusLineState();
}

enum _A11y { unknown, running, onButNotRunning, off }

class _A11yStatusLineState extends State<A11yStatusLine>
    with WidgetsBindingObserver {
  _A11y _state = _A11y.unknown;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    _check();
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    super.dispose();
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    // Re-check when the student comes back from Settings.
    if (state == AppLifecycleState.resumed) _check();
  }

  Future<void> _check() async {
    try {
      final health = await ContentChannel.serviceHealth();
      final running = health['connected'] == true;
      final snap = running ? null : await AccessSnapshot.read();
      if (!mounted) return;
      setState(() {
        _state = running
            ? _A11y.running
            : ((snap?.accessibility ?? false) ? _A11y.onButNotRunning : _A11y.off);
      });
    } catch (_) {
      if (mounted) setState(() => _state = _A11y.off);
    }
  }

  @override
  Widget build(BuildContext context) {
    switch (_state) {
      case _A11y.unknown:
        return const SizedBox.shrink();
      case _A11y.running:
        final t = widget.whenRunning;
        if (t == null) return const SizedBox.shrink();
        return Text(
          t,
          style: AppTypography.bodySmall.copyWith(
            color: AppColors.textSecondary,
          ),
        );
      case _A11y.onButNotRunning:
      case _A11y.off:
        final onButDead = _state == _A11y.onButNotRunning;
        return Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text(
              onButDead
                  ? 'Accessibility is on but not running. Turn MIRI off, then '
                        'on again.'
                  : 'Turn on MIRI in Settings > Accessibility.',
              style: AppTypography.bodySmall.copyWith(color: AppColors.error),
            ),
            TextButton.icon(
              style: TextButton.styleFrom(
                padding: EdgeInsets.zero,
                visualDensity: VisualDensity.compact,
              ),
              onPressed: () async {
                await AccessBridge.openAccessibility();
              },
              icon: const Icon(Icons.open_in_new_rounded, size: 16),
              label: const Text('Open Accessibility'),
            ),
          ],
        );
    }
  }
}
