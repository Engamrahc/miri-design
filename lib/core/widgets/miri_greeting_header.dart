// lib/core/widgets/miri_greeting_header.dart
//
// MIRI-UI-06 - one greeting header, every tab.
//
// PILOT-UI-05 / PILOT-CONN-01 (pilot feedback, Sept 2026):
//   * the MIRI logo sits at the top of every tab that uses this header;
//   * a buddy link pill shows the robot connection on every tab, not only on
//     the Buddy tab. Tapping it opens the Buddy tab (index 2), where pairing
//     lives. "Buddy lost" (red) means the link dropped on its own; the app
//     also posts a notification for that case (see main.dart PILOT-CONN-02).

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../theme/app_theme.dart';
import '../../providers/ble_provider.dart';
import '../../providers/providers.dart';
import 'miri_intro_sheet.dart';
import 'miri_logo.dart';
import '../../screens/tabs/settings_tab.dart'; // MIRI-UX-03

class MiriGreetingHeader extends ConsumerWidget {
  const MiriGreetingHeader({
    super.key,
    this.subtitle = 'Ready to focus?',
    this.onSettings,
  });

  /// One line under the name. Each tab says what it is for. Keep it short.
  final String subtitle;

  /// Renders the profile/settings button only when a tab supplies a route.
  final VoidCallback? onSettings;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final user = ref.watch(currentUserProvider).value;
    final firstName = user?.displayName.split(' ').first ?? 'there';

    // PILOT-FIX-01: SafeArea here, not in each tab. Home and Schedule had no
    // top inset, so the logo row sat under the status bar / punch-hole camera
    // (seen on an OPPO Reno 3 Pro). Inside a tab that already has a SafeArea
    // (Buddy, Reflect) this adds nothing: the outer one has consumed the inset.
    return SafeArea(
      bottom: false,
      child: Padding(
      padding: const EdgeInsets.fromLTRB(
        AppSpacing.lg,
        AppSpacing.md,
        AppSpacing.lg,
        0,
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              // PILOT-UI-06: tap the logo and MIRI introduces itself.
              Semantics(
                button: true,
                label: 'About MIRI',
                child: InkWell(
                  borderRadius: BorderRadius.circular(8),
                  onTap: () => MiriIntroSheet.show(context),
                  child: const Padding(
                    padding: EdgeInsets.symmetric(vertical: 4),
                    child: MiriLogo(size: 24),
                  ),
                ),
              ),
              const Spacer(),
              const BuddyLinkPill(),
              // MIRI-UX-03 - the profile button is on every tab now, so the
              // pill always sits in the same spot, flush right next to it
              // (the old empty 48 px slot pushed it toward the middle).
              IconButton(
                  onPressed:
                      onSettings ??
                      () => Navigator.of(context).push(
                        MaterialPageRoute(builder: (_) => const SettingsTab()),
                      ),
                  tooltip: 'Profile and settings',
                  icon: const Icon(
                    Icons.account_circle_outlined,
                    color: AppColors.textSecondary,
                    size: 28,
                  ),
                ),
            ],
          ),
          const SizedBox(height: AppSpacing.sm),
          Text('Hey, $firstName', style: AppTypography.headlineMedium),
          const SizedBox(height: 2),
          Text(
            subtitle,
            style: AppTypography.bodySmall.copyWith(
              color: AppColors.textSecondary,
            ),
          ),
        ],
      ),
      ),
    );
  }
}

/// Small always-visible connection indicator for the MIRI robot.
class BuddyLinkPill extends ConsumerWidget {
  const BuddyLinkPill({super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final state = ref.watch(bleStateProvider);
    // MIRI-UX-03 - say something only when there is something to say.
    // "Buddy off" on every tab read as an error; the Buddy tab already has
    // the full connection card for pairing.
    if (state is BleDisconnected &&
        !(state.lastError?.startsWith('Lost') ?? false)) {
      return const SizedBox.shrink();
    }
    final (String label, Color color, IconData icon) = switch (state) {
      BleConnected() => (
        'Buddy on',
        AppColors.success,
        Icons.bluetooth_connected_rounded,
      ),
      BleConnecting() || BleScanning() => (
        'Connecting',
        AppColors.warning,
        Icons.bluetooth_searching_rounded,
      ),
      BleDisconnected(:final lastError) =>
        lastError != null && lastError.startsWith('Lost')
            ? ('Buddy lost', AppColors.error, Icons.bluetooth_disabled_rounded)
            : ('Buddy off', AppColors.textSecondary, Icons.bluetooth_rounded),
    };

    return Semantics(
      button: true,
      label: 'MIRI buddy: $label',
      child: InkWell(
        borderRadius: BorderRadius.circular(AppRadius.pill),
        onTap: () => ref.read(selectedTabProvider.notifier).state = 2,
        child: Container(
          padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 5),
          decoration: BoxDecoration(
            color: color.withValues(alpha: 0.10),
            borderRadius: BorderRadius.circular(AppRadius.pill),
            border: Border.all(color: color.withValues(alpha: 0.5)),
          ),
          child: Row(
            mainAxisSize: MainAxisSize.min,
            children: [
              Icon(icon, size: 14, color: color),
              const SizedBox(width: 4),
              Text(
                label,
                style: AppTypography.labelSmall.copyWith(color: color),
              ),
            ],
          ),
        ),
      ),
    );
  }
}

