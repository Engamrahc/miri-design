// lib/screens/dashboard/dashboard_screen.dart
//
// MIRI Dashboard - Navigation refactor per UX review.
//
// -- What changed -------------------------------------------------------------
// Hosts the four tabs in an IndexedStack and dispatches BuddyCommands on
// emotion changes.
//
// [BLE-04 - initial emotion sync on connect]
// The emotion-change listener alone left a freshly paired buddy showing its
// firmware boot face until the NEXT emotion transition (which, in a steady
// state, can be many minutes away). A second listener now watches the BLE
// connection state and, on the Disconnected/Connecting -> Connected
// transition, immediately pushes the CURRENT synthesis emotion so the
// physical buddy and the on-screen avatar agree from second one. Safe by
// construction: connect() only publishes BleConnected after GATT discovery
// finds the command characteristic, and BLE-02's write queue serializes this
// write against any concurrent dispatch.
// -----------------------------------------------------------------------------

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../core/theme/app_theme.dart';
import '../../core/widgets/reaction_toast.dart'; // PILOT-FX-03
import '../../providers/ble_provider.dart';
import '../../providers/focus_synthesis_providers.dart';
import '../../providers/providers.dart';
import '../../services/miri_state_engine.dart'; // BuddyEmotionLabel.label
import '../tabs/analytics_tab.dart';
import '../tabs/buddy_tab.dart';
import '../tabs/home_dashboard_tab.dart';
import '../tabs/schedule_tab.dart';

class DashboardScreen extends ConsumerStatefulWidget {
  const DashboardScreen({super.key});

  @override
  ConsumerState<DashboardScreen> createState() => _DashboardScreenState();
}

class _DashboardScreenState extends ConsumerState<DashboardScreen> {
  /// Static tab list - IndexedStack keeps each tab alive across switches.
  late final List<Widget> _tabs;

  @override
  void initState() {
    super.initState();
    // QW2: tips, empty agenda and Reflect's actions now go to Schedule.
    void goToSchedule() => ref.read(selectedTabProvider.notifier).state = 1;
    _tabs = <Widget>[
      HomeDashboardTab(onGoToSchedule: goToSchedule), // 0 - planning dashboard
      const ScheduleTab(), // 1 - planning + session start
      const BuddyTab(), // 2 - hardware companion
      AnalyticsTab(onGoToSchedule: goToSchedule), // 3 - patterns / reflect
    ];
  }

  @override
  Widget build(BuildContext context) {
    // -- Hardware handshake ----------------------------------------------------
    // Dispatches a BuddyCommand to the ESP32-S3 only when the emotion changes.
    // BleNotifier.sendCommand silently no-ops when no buddy is connected.
    ref.listen(miriSynthesisProvider, (previous, next) {
      if (next == null) return;
      if (next.buddyEmotion == previous?.buddyEmotion) return;
      ref.read(bleStateProvider.notifier).sendCommand(next.buddyCommand);
    });

    // -- BLE-04: initial emotion sync on connect -------------------------------
    // On the transition INTO BleConnected, push the current emotion so a
    // just-paired buddy never sits on its boot face waiting for the next
    // emotion change. No-op when no synthesis exists yet (still calibrating).
    ref.listen(bleStateProvider, (previous, next) {
      if (next is! BleConnected || previous is BleConnected) return;
      final synthesis = ref.read(miriSynthesisProvider);
      if (synthesis == null) return;
      debugPrint(
        '[Dashboard] BLE-04 \u2014 buddy connected, syncing current emotion: '
        '${synthesis.buddyEmotion.label}',
      );
      ref.read(bleStateProvider.notifier).sendCommand(synthesis.buddyCommand);
    });

    final selectedTab = ref.watch(selectedTabProvider);

    return Scaffold(
      backgroundColor: AppColors.background,
      // PILOT-FX-03: reaction pill floats over every tab except Buddy.
      body: Stack(
        children: [
          // QW-opt: hidden tabs stop animating (state is kept).
          IndexedStack(
            index: selectedTab,
            children: [
              for (var i = 0; i < _tabs.length; i++)
                TickerMode(enabled: i == selectedTab, child: _tabs[i]),
            ],
          ),
          const ReactionToast(),
        ],
      ),
      bottomNavigationBar: _BottomNav(
        selectedIndex: selectedTab,
        onTap: (i) => ref.read(selectedTabProvider.notifier).state = i,
      ),
    );
  }
}

// =============================================================================
// BOTTOM NAV - 4 tabs (Settings moved to profile icon in Home top-bar)
// =============================================================================

class _BottomNav extends StatelessWidget {
  const _BottomNav({required this.selectedIndex, required this.onTap});
  final int selectedIndex;
  final void Function(int) onTap;

  @override
  Widget build(BuildContext context) {
    return Container(
      decoration: const BoxDecoration(
        color: AppColors.surface,
        border: Border(top: BorderSide(color: AppColors.divider, width: 1)),
      ),
      child: NavigationBar(
        selectedIndex: selectedIndex,
        onDestinationSelected: onTap,
        backgroundColor: Colors.transparent,
        indicatorColor: AppColors.accentGlow,
        destinations: const [
          NavigationDestination(
            icon: Icon(Icons.home_outlined),
            selectedIcon: Icon(Icons.home_rounded),
            label: 'Home',
          ),
          NavigationDestination(
            icon: Icon(Icons.calendar_today_outlined),
            selectedIcon: Icon(Icons.calendar_today_rounded),
            label: 'Schedule',
          ),
          NavigationDestination(
            icon: Icon(Icons.smart_toy_outlined),
            selectedIcon: Icon(Icons.smart_toy_rounded),
            label: 'Buddy',
          ),
          NavigationDestination(
            icon: Icon(Icons.insights_outlined),
            selectedIcon: Icon(Icons.insights_rounded),
            label: 'Reflect',
          ),
        ],
      ),
    );
  }
}
