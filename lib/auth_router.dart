// lib/auth_router.dart
//
// Navigation guard for the MIRI app.
//
// -- Flow ---------------------------------------------------------------------
//   1. Not signed in              -> WelcomeScreen
//   2. Signed in, no audit        -> AuditScreen
//   3. Signed in, no usage grant  -> UsageAccessScreen   (P0-4)
//   4. Signed in, no inventory    -> AppInventoryScreen  (C4)
//   5. Signed in, no buddy ack    -> BlePairingScreen
//   6. Otherwise                  -> DashboardScreen
//
// The gates each use a SharedPreferences flag that flips when the user
// completes (or skips) the corresponding step, so each wizard appears exactly
// once but can be revisited later (inventory from Settings, pairing from the
// dashboard's buddy-status pill). Killing the app mid-onboarding resumes at
// the first incomplete gate.
//
// P0-4 - the usage-access gate sits BEFORE the app inventory because the
// inventory lists the student's real last-7-days apps, which requires the
// grant. The gate flag records "handled" (granted OR consciously skipped),
// not "granted": a skip must not re-trap the student on every launch. The
// grant itself is re-checkable any time via UsageService.checkPermission().

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'core/theme/app_theme.dart';
import 'core/widgets/miri_logo.dart'; // PILOT-UI-05
import 'providers/providers.dart';
import 'screens/dashboard/dashboard_screen.dart';
import 'screens/onboarding/app_inventory_screen.dart';
import 'screens/onboarding/audit_screen.dart';
import 'screens/onboarding/ble_pairing_screen.dart';
import 'screens/onboarding/usage_access_screen.dart';
import 'screens/onboarding/welcome_screen.dart';

const _kPrefBuddyOnboardingDone = 'miri_buddy_onboarding_done';

// C4 - mirrors the buddy-gate pattern one-for-one.
const _kPrefInventoryOnboardingDone = 'miri_inventory_onboarding_done';

// P0-4 - usage-access gate handled (granted or skipped).
const _kPrefUsageAccessHandled = 'miri_usage_access_handled';

// -----------------------------------------------------------------------------
// One reusable notifier for all boolean onboarding gates. The three gates
// were previously three identical StateNotifier classes; a fourth copy would
// have made the duplication silly.
// -----------------------------------------------------------------------------

class _OnboardingFlagNotifier extends StateNotifier<bool> {
  _OnboardingFlagNotifier(this._prefKey) : super(false) {
    _load();
  }

  final String _prefKey;

  Future<void> _load() async {
    final prefs = await SharedPreferences.getInstance();
    if (mounted) state = prefs.getBool(_prefKey) ?? false;
  }

  Future<void> markDone() async {
    final prefs = await SharedPreferences.getInstance();
    await prefs.setBool(_prefKey, true);
    if (mounted) state = true;
  }
}

final _buddyOnboardingDoneProvider =
    StateNotifierProvider<_OnboardingFlagNotifier, bool>(
      (ref) => _OnboardingFlagNotifier(_kPrefBuddyOnboardingDone),
    );

final _inventoryOnboardingDoneProvider =
    StateNotifierProvider<_OnboardingFlagNotifier, bool>(
      (ref) => _OnboardingFlagNotifier(_kPrefInventoryOnboardingDone),
    );

final _usageAccessHandledProvider =
    StateNotifierProvider<_OnboardingFlagNotifier, bool>(
      (ref) => _OnboardingFlagNotifier(_kPrefUsageAccessHandled),
    );

class AuthRouter extends ConsumerWidget {
  const AuthRouter({super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final authState = ref.watch(authStateProvider);

    return authState.when(
      loading: () => const _Loading(),
      error: (_, __) => const WelcomeScreen(),
      data: (firebaseUser) {
        if (firebaseUser == null) return const WelcomeScreen();

        final userAsync = ref.watch(currentUserProvider);
        return userAsync.when(
          loading: () => const _Loading(),
          error: (_, __) => const _Loading(),
          data: (user) {
            if (user == null) return const _Loading();

            if (!user.onboardingCompleted) {
              return AuditScreen(
                onComplete: (results) async {
                  final repo = ref.read(userRepositoryProvider);
                  await repo.saveUser(
                    user.copyWith(
                      auditResults: results,
                      onboardingCompleted: true,
                    ),
                  );
                },
              );
            }

            // P0-4 - Usage access before the inventory: the inventory reads
            // real last-7-days usage, which needs this grant. Completing OR
            // skipping marks the gate handled.
            final usageHandled = ref.watch(_usageAccessHandledProvider);
            if (!usageHandled) {
              return UsageAccessScreen(
                onComplete: (_) =>
                    ref.read(_usageAccessHandledProvider.notifier).markDone(),
              );
            }

            // C4 - App inventory step: the student categorizes the apps they
            // actually used (last 7 days) as Study / Hobby / Entertainment.
            // Runs after the audit so the router resumes here if the app is
            // killed mid-onboarding.
            final inventoryDone = ref.watch(_inventoryOnboardingDoneProvider);
            if (!inventoryDone) {
              return AppInventoryScreen(
                onComplete: () => ref
                    .read(_inventoryOnboardingDoneProvider.notifier)
                    .markDone(),
              );
            }

            final buddyDone = ref.watch(_buddyOnboardingDoneProvider);
            if (!buddyDone) {
              return BlePairingScreen(
                onComplete: (_) =>
                    ref.read(_buddyOnboardingDoneProvider.notifier).markDone(),
              );
            }

            return const DashboardScreen();
          },
        );
      },
    );
  }
}

class _Loading extends StatelessWidget {
  const _Loading();
  @override
  Widget build(BuildContext context) => const Scaffold(
    backgroundColor: AppColors.background,
    body: Center(
      child: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          MiriLogo(size: 56),
          SizedBox(height: 24),
          CircularProgressIndicator(color: AppColors.accent),
        ],
      ),
    ),
  );
}
