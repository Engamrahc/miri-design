// lib/core/widgets/access_section.dart
//
// The permission grants, as one GlassCard row in the Settings tab.
//
// WHY IT SITS ABOVE RE-CALIBRATE AND RE-CATEGORIZE
// Those two are navigations: tap, do a thing, come back. This one is a live
// status report. Every grant below can be revoked after onboarding, and on
// ColorOS they routinely are - battery management kills the accessibility
// service and the logs go straight back to "a11y=false skip=never-ran" with
// nothing on screen to say so. Collapsed, this row is the only place in the
// app that can tell you MIRI has stopped working.
//
// Rows render in the app's own style rather than embedding AccessCenter,
// whose Material cards would sit oddly inside glass.

import 'package:flutter/material.dart';

import '../theme/app_theme.dart';
import 'access_center.dart';
import 'glass_card.dart';

class AccessSection extends StatefulWidget {
  const AccessSection({super.key, this.initiallyExpanded = false});

  /// Expand on open - pass true when arriving from a failed action so the
  /// user lands on the rows, not a collapsed summary.
  final bool initiallyExpanded;

  @override
  State<AccessSection> createState() => _AccessSectionState();
}

class _AccessSectionState extends State<AccessSection>
    with WidgetsBindingObserver {
  AccessSnapshot _snap = const AccessSnapshot();
  bool _loading = true;
  bool _busy = false;
  late bool _expanded = widget.initiallyExpanded;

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
    // Every grant is awarded in another app, so coming back is the only
    // reliable moment to re-read. Auto-expand if something broke while away.
    if (state == AppLifecycleState.resumed) _refresh(expandIfBroken: true);
  }

  Future<void> _refresh({bool expandIfBroken = false}) async {
    final snap = await AccessSnapshot.read();
    if (!mounted) return;
    setState(() {
      _snap = snap;
      _loading = false;
      _busy = false;
      if (expandIfBroken && !snap.coreReady) _expanded = true;
    });
  }

  Future<void> _run(Future<void> Function() action) async {
    if (_busy) return;
    setState(() => _busy = true);
    await action();
    if (!mounted) return;
    // Settings screens take a moment to hand focus back; the resume hook
    // will re-read too, this just avoids a stale row if it does not fire.
    await _refresh();
  }

  @override
  Widget build(BuildContext context) {
    final ready = _snap.coreReady;

    // Counted over the four rows this section shows. Bluetooth is excluded
    // (see MIRI-PERM-09 below), so AccessSnapshot.grantedCount would report a
    // denominator the user cannot see or act on.
    const shownTotal = 4;
    final shownGranted = [
      _snap.usageAccess,
      _snap.accessibility,
      _snap.overlay,
      _snap.notifications,
    ].where((g) => g).length;
    final missing = shownTotal - shownGranted;

    final String status;
    if (_loading) {
      status = 'Checking\u2026';
    } else if (!ready) {
      status = 'MIRI cannot track your focus yet';
    } else if (missing > 0) {
      status = 'Working \u2022 $missing optional not granted';
    } else {
      status = 'All permissions granted';
    }

    return GlassCard(
      onTap: () => setState(() => _expanded = !_expanded),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              Icon(
                ready ? Icons.verified_user_outlined : Icons.gpp_maybe_outlined,
                color: ready
                    ? AppColors.info
                    : Theme.of(context).colorScheme.error,
              ),
              const SizedBox(width: AppSpacing.sm),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    const Text(
                      'Permissions MIRI needs',
                      style: AppTypography.bodyMedium,
                    ),
                    const SizedBox(height: 2),
                    Text(
                      status,
                      style: AppTypography.bodyMedium.copyWith(
                        fontSize: 12,
                        color: ready
                            ? AppColors.textTertiary
                            : Theme.of(context).colorScheme.error,
                      ),
                    ),
                  ],
                ),
              ),
              Text(
                '$shownGranted/$shownTotal',
                style: AppTypography.bodyMedium.copyWith(
                  fontSize: 12,
                  color: AppColors.textTertiary,
                ),
              ),
              Icon(
                _expanded
                    ? Icons.expand_less_rounded
                    : Icons.expand_more_rounded,
                color: AppColors.textTertiary,
              ),
            ],
          ),

          AnimatedCrossFade(
            duration: const Duration(milliseconds: 180),
            crossFadeState: _expanded
                ? CrossFadeState.showSecond
                : CrossFadeState.showFirst,
            firstChild: const SizedBox(width: double.infinity),
            secondChild: Padding(
              padding: const EdgeInsets.only(top: AppSpacing.md),
              child: Column(
                children: [
                  _AccessRow(
                    icon: Icons.query_stats_rounded,
                    label: 'Usage access',
                    detail:
                        'Which app is in front, and for how long. This is '
                        'what the focus model reads.',
                    granted: _snap.usageAccess,
                    required: true,
                    busy: _busy,
                    onTap: () => _run(AccessBridge.openUsageAccess),
                  ),
                  _AccessRow(
                    icon: Icons.accessibility_new_rounded,
                    label: 'Accessibility service',
                    detail:
                        'Catches app switches as they happen. Find MIRI '
                        'under Installed apps or Downloaded services.',
                    granted: _snap.accessibility,
                    required: true,
                    busy: _busy,
                    onTap: () => _run(AccessBridge.openAccessibility),
                  ),
                  _AccessRow(
                    icon: Icons.picture_in_picture_alt_rounded,
                    label: 'Display over other apps',
                    detail:
                        'Lets the MIRI face appear over whatever you are '
                        'using when you drift.',
                    granted: _snap.overlay,
                    busy: _busy,
                    onTap: () => _run(AccessBridge.openOverlay),
                  ),
                  // MIRI-PERM-09: Bluetooth is deliberately NOT listed here.
                  // The other four are settings-page grants that stay granted
                  // once given. Bluetooth is a radio the user toggles daily,
                  // and on this OS the scan permission is location-backed with
                  // an unreliable dialog - so a row with an Enable button that
                  // may do nothing is worse than no row. The pairing screen
                  // asks for it at the one moment it is actually needed.
                  _AccessRow(
                    icon: Icons.notifications_active_rounded,
                    label: 'Notifications',
                    detail:
                        'Keeps MIRI running through a whole study block, '
                        'not just while the app is open.',
                    granted: _snap.notifications,
                    busy: _busy,
                    isLast: true,
                    onTap: () => _run(() async {
                      await AccessBridge.requestNotifications();
                      if (!await AccessBridge.notificationsGranted()) {
                        await AccessBridge.openAppSettings();
                      }
                    }),
                  ),
                  const SizedBox(height: AppSpacing.sm),
                  Text(
                    'On ColorOS, also allow MIRI to run in the background '
                    'under Battery, or the service is stopped mid-session.',
                    style: AppTypography.bodyMedium.copyWith(
                      fontSize: 11,
                      color: AppColors.textTertiary,
                    ),
                  ),
                ],
              ),
            ),
          ),
        ],
      ),
    );
  }
}

class _AccessRow extends StatelessWidget {
  const _AccessRow({
    required this.icon,
    required this.label,
    required this.detail,
    required this.granted,
    required this.busy,
    required this.onTap,
    this.required = false,
    this.isLast = false,
  });

  final IconData icon;
  final String label;
  final String detail;
  final bool granted;
  final bool busy;
  final bool required;
  final bool isLast;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final errorColor = Theme.of(context).colorScheme.error;

    return Padding(
      padding: EdgeInsets.only(bottom: isLast ? 0 : AppSpacing.md),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Icon(
            icon,
            size: 18,
            color: granted ? AppColors.info : AppColors.textTertiary,
          ),
          const SizedBox(width: AppSpacing.sm),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Row(
                  children: [
                    Flexible(
                      child: Text(
                        label,
                        style: AppTypography.bodyMedium.copyWith(fontSize: 13),
                      ),
                    ),
                    if (required && !granted) ...[
                      const SizedBox(width: 6),
                      Text(
                        'REQUIRED',
                        style: AppTypography.bodyMedium.copyWith(
                          fontSize: 9,
                          letterSpacing: 0.5,
                          color: errorColor,
                        ),
                      ),
                    ],
                  ],
                ),
                const SizedBox(height: 2),
                Text(
                  detail,
                  style: AppTypography.bodyMedium.copyWith(
                    fontSize: 11,
                    color: AppColors.textTertiary,
                  ),
                ),
              ],
            ),
          ),
          const SizedBox(width: AppSpacing.sm),
          if (granted)
            const Icon(
              Icons.check_circle_rounded,
              size: 20,
              color: AppColors.info,
            )
          else
            TextButton(
              onPressed: busy ? null : onTap,
              style: TextButton.styleFrom(
                minimumSize: const Size(0, 32),
                padding: const EdgeInsets.symmetric(horizontal: 10),
                tapTargetSize: MaterialTapTargetSize.shrinkWrap,
              ),
              child: Text(
                'Enable',
                style: AppTypography.bodyMedium.copyWith(fontSize: 12),
              ),
            ),
        ],
      ),
    );
  }
}

/// Standalone page wrapper, opened expanded.
///
/// Pushed from anywhere that hits a missing grant - the BLE pairing screen,
/// for one - so every recovery path lands on the SAME rows the user sees in
/// Settings, not a second parallel permissions screen with its own styling
/// and its own idea of what "granted" means.
class AccessSectionPage extends StatelessWidget {
  const AccessSectionPage({super.key});

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      appBar: AppBar(title: const Text('Permissions')),
      body: ListView(
        padding: const EdgeInsets.all(AppSpacing.lg),
        children: const [AccessSection(initiallyExpanded: true)],
      ),
    );
  }
}
