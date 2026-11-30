// lib/screens/onboarding/ble_pairing_screen.dart
//
// MIRI Buddy - Hardware-first onboarding wizard.
//
// -- Why this screen exists ---------------------------------------------------
// The UX critique identified that without a visible hardware journey, users
// cannot form a mental model of what MIRI *is* before they are asked to
// configure it. This screen is the answer: it makes the buddy the first
// physical artefact the user interacts with, before any schedules, audits,
// or analytics are shown.
//
// -- Flow ---------------------------------------------------------------------
//   Step 1 - Meet (illustration + 1-line explanation)
//   Step 2 - Power on (instruction + scan CTA)
//   Step 3 - Scan animation + discovered devices list
//   Step 4 - Connecting (animated indicator)
//   Step 5 - Connected (success state + test buttons + Continue)
//
// All steps share a single Scaffold so transitions feel cohesive rather
// than navigating between unrelated screens.

import 'dart:math' as math;

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import '../../core/widgets/access_center.dart';

import '../../core/theme/app_theme.dart';
import '../../core/widgets/glass_card.dart';
import '../../core/widgets/miri_expressive_face.dart'; // MIRI-UX-08
import '../../core/widgets/miri_motion.dart'; // MIRI-UX-08
import '../../services/miri_state_engine.dart' show BuddyEmotion;
import '../../providers/ble_provider.dart';
import '../../services/intervention_orchestrator.dart';

class BlePairingScreen extends ConsumerStatefulWidget {
  const BlePairingScreen({super.key, this.onComplete, this.allowSkip = true});

  /// Called when the user either successfully pairs and taps Continue,
  /// or taps Skip. The boolean indicates whether a buddy was paired.
  final void Function(bool paired)? onComplete;

  final bool allowSkip;

  @override
  ConsumerState<BlePairingScreen> createState() => _BlePairingScreenState();
}

class _BlePairingScreenState extends ConsumerState<BlePairingScreen>
    with TickerProviderStateMixin {
  late final AnimationController _radarController;
  late final AnimationController _pulseController;

  @override
  void initState() {
    super.initState();
    _radarController = AnimationController(
      vsync: this,
      duration: const Duration(milliseconds: 2400),
    )..repeat();
    _pulseController = AnimationController(
      vsync: this,
      duration: const Duration(milliseconds: 1600),
    )..repeat(reverse: true);
  }

  @override
  void dispose() {
    _radarController.dispose();
    _pulseController.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final state = ref.watch(bleStateProvider);

    return Scaffold(
      backgroundColor: AppColors.background,
      body: SafeArea(
        child: Padding(
          padding: const EdgeInsets.symmetric(horizontal: AppSpacing.lg),
          child: Column(
            children: [
              _Header(allowSkip: widget.allowSkip, onSkip: _onSkip),
              Expanded(
                child: AnimatedSwitcher(
                  duration: const Duration(milliseconds: 320),
                  switchInCurve: Curves.easeOut,
                  child: _buildStageForState(state),
                ),
              ),
              _Footer(
                state: state,
                onContinue: _onContinue,
                onScanRequested: _onStartScan,
              ),
            ],
          ),
        ),
      ),
    );
  }

  // -- Stage routing ----------------------------------------------------------

  Widget _buildStageForState(BleState state) {
    return switch (state) {
      BleDisconnected(:final lastError) => _IntroStage(
        key: const ValueKey('intro'),
        error: lastError,
        pulse: _pulseController,
        onScan: _onStartScan,
      ),
      BleScanning(:final discovered) => _ScanStage(
        key: const ValueKey('scan'),
        radar: _radarController,
        devices: discovered,
        onSelect: _onSelectDevice,
        onCancel: () => ref.read(bleStateProvider.notifier).stopScan(),
      ),
      BleConnecting(:final target) => _ConnectingStage(
        key: const ValueKey('connecting'),
        device: target,
        pulse: _pulseController,
      ),
      BleConnected(:final device, :final batteryPercent) => _ConnectedStage(
        key: const ValueKey('connected'),
        device: device,
        batteryPercent: batteryPercent,
        onTest: _onTest,
        onDisconnect: () => ref.read(bleStateProvider.notifier).disconnect(),
      ),
    };
  }

  // -- Actions ----------------------------------------------------------------

  Future<void> _onStartScan() async {
    HapticFeedback.lightImpact();

    // MIRI-PERM-09: no settings tour for Bluetooth.
    //
    // The permission still has to be requested - below API 31 that is
    // ACCESS_FINE_LOCATION, at 31+ it is BLUETOOTH_SCAN/CONNECT, and
    // AccessBridge owns that branch. But whichever way it fails, the thing a
    // student needs to hear is the same and it is not "open Settings, find
    // MIRI, find Permissions": it is turn Bluetooth on. The button goes
    // straight to the Bluetooth screen, which is where anyone would look for
    // a Bluetooth problem anyway.
    final granted = await AccessBridge.requestBluetooth();
    if (!mounted) return;

    final ready = granted && await AccessBridge.bluetoothAdapterOn();
    if (!mounted) return;

    if (!ready) {
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(
          duration: Duration(seconds: 5),
          content: Text('Turn on Bluetooth to find your Buddy.'),
          action: SnackBarAction(
            label: 'Turn on',
            onPressed: AccessBridge.openBluetoothSettings,
          ),
        ),
      );
      return;
    }

    await ref.read(bleStateProvider.notifier).startScan();
  }

  Future<void> _onSelectDevice(BuddyDevice device) async {
    HapticFeedback.selectionClick();
    await ref.read(bleStateProvider.notifier).connect(device);
  }

  Future<void> _onTest() async {
    HapticFeedback.mediumImpact();
    await ref
        .read(interventionOrchestratorProvider.notifier)
        .previewIntervention();
  }

  void _onContinue() {
    final paired = ref.read(bleStateProvider) is BleConnected;
    widget.onComplete?.call(paired);
  }

  void _onSkip() {
    widget.onComplete?.call(false);
  }
}

// -----------------------------------------------------------------------------
// Header
// -----------------------------------------------------------------------------

class _Header extends StatelessWidget {
  const _Header({required this.allowSkip, required this.onSkip});
  final bool allowSkip;
  final VoidCallback onSkip;

  @override
  Widget build(BuildContext context) {
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: AppSpacing.md),
      child: Row(
        children: [
          // MIRI-QA-01: shrinks instead of pushing "Skip for now" off screen.
          Expanded(
            child: Text(
              'PAIR YOUR BUDDY',
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: AppTypography.labelSmall.copyWith(
                color: AppColors.accent,
                letterSpacing: 3,
              ),
            ),
          ),
          if (allowSkip)
            TextButton(
              onPressed: onSkip,
              style: TextButton.styleFrom(
                foregroundColor: AppColors.textSecondary,
              ),
              child: const Text('Skip for now'),
            ),
        ],
      ),
    );
  }
}

// -----------------------------------------------------------------------------
// Stage 1 - Intro
// -----------------------------------------------------------------------------

class _IntroStage extends StatelessWidget {
  const _IntroStage({
    super.key,
    required this.error,
    required this.pulse,
    required this.onScan,
  });
  final String? error;
  final Animation<double> pulse;
  final VoidCallback onScan;

  @override
  Widget build(BuildContext context) {
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        const SizedBox(height: AppSpacing.lg),
        Center(
          child: AnimatedBuilder(
            animation: pulse,
            builder: (_, __) => Container(
              width: 180,
              height: 180,
              decoration: BoxDecoration(
                shape: BoxShape.circle,
                gradient: RadialGradient(
                  colors: [
                    AppColors.accent.withValues(
                      alpha: 0.20 + 0.10 * pulse.value,
                    ),
                    AppColors.accent.withValues(alpha: 0.02),
                    Colors.transparent,
                  ],
                  stops: const [0.0, 0.6, 1.0],
                ),
              ),
              // MIRI-UX-08 - MIRI itself, floating and smiling, instead of a
              // generic icon: the student meets the character first.
              child: const Center(
                child: MiriFloat(
                  child: MiriExpressiveFace(
                    emotion: BuddyEmotion.proud,
                    size: 112,
                  ),
                ),
              ),
            ),
          ),
        ),
        // MIRI-UX-17 - the greeting sits right under MIRI's face (pulled up
        // into the glow), with clear space before the title.
        Transform.translate(
          offset: const Offset(0, -18),
          child: const Center(child: _HelloBubble()),
        ),
        const SizedBox(height: AppSpacing.md),
        const Text('Meet MIRI Buddy', style: AppTypography.displaySmall),
        const SizedBox(height: AppSpacing.xs),
        Text(
          'A small companion that gently nudges you when your phone '
          'starts pulling you away from what you wanted to do.',
          style: AppTypography.bodyMedium.copyWith(height: 1.5),
        ),
        const SizedBox(height: AppSpacing.lg),
        const _ChecklistRow(
          icon: Icons.power_settings_new_rounded,
          text: 'Buddy is powered on (small green light).',
        ),
        const _ChecklistRow(
          icon: Icons.bluetooth_rounded,
          text: 'Bluetooth is enabled on your phone.',
        ),
        const _ChecklistRow(
          icon: Icons.location_on_outlined,
          text: 'Within roughly two metres for best signal.',
        ),
        if (error != null) ...[
          const SizedBox(height: AppSpacing.md),
          GlassCard(
            padding: const EdgeInsets.all(AppSpacing.sm),
            borderColor: AppColors.warning.withValues(alpha: 0.4),
            child: Row(
              children: [
                const Icon(
                  Icons.info_outline_rounded,
                  color: AppColors.warning,
                  size: 16,
                ),
                const SizedBox(width: 8),
                Expanded(
                  child: Text(
                    error!,
                    style: AppTypography.bodySmall.copyWith(
                      color: AppColors.warning,
                    ),
                  ),
                ),
              ],
            ),
          ),
        ],
      ],
    );
  }
}

class _ChecklistRow extends StatelessWidget {
  const _ChecklistRow({required this.icon, required this.text});
  final IconData icon;
  final String text;

  @override
  Widget build(BuildContext context) => Padding(
    padding: const EdgeInsets.symmetric(vertical: 6),
    child: Row(
      children: [
        Icon(icon, size: 16, color: AppColors.accent),
        const SizedBox(width: 10),
        Expanded(child: Text(text, style: AppTypography.bodySmall)),
      ],
    ),
  );
}

// -----------------------------------------------------------------------------
// Stage 2 - Scanning
// -----------------------------------------------------------------------------

class _ScanStage extends StatelessWidget {
  const _ScanStage({
    super.key,
    required this.radar,
    required this.devices,
    required this.onSelect,
    required this.onCancel,
  });

  final Animation<double> radar;
  final List<BuddyDevice> devices;
  final ValueChanged<BuddyDevice> onSelect;
  final VoidCallback onCancel;

  @override
  Widget build(BuildContext context) {
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        const SizedBox(height: AppSpacing.lg),
        Center(child: _RadarSweep(animation: radar)),
        const SizedBox(height: AppSpacing.xl),
        Text(
          devices.isEmpty ? 'Searching for MIRI Buddy\u2026' : 'Found a buddy',
          style: AppTypography.titleLarge,
        ),
        const SizedBox(height: AppSpacing.xs),
        Text(
          devices.isEmpty
              ? 'Make sure the buddy is powered on and nearby.'
              : 'Tap to connect.',
          style: AppTypography.bodySmall,
        ),
        const SizedBox(height: AppSpacing.md),
        Expanded(
          child: devices.isEmpty
              ? const SizedBox.shrink()
              : ListView.separated(
                  itemCount: devices.length,
                  separatorBuilder: (_, __) =>
                      const SizedBox(height: AppSpacing.xs),
                  itemBuilder: (_, i) {
                    final d = devices[i];
                    return GlassCard(
                      onTap: () => onSelect(d),
                      padding: const EdgeInsets.symmetric(
                        horizontal: AppSpacing.md,
                        vertical: AppSpacing.sm,
                      ),
                      child: Row(
                        children: [
                          const Icon(
                            Icons.bubble_chart_rounded,
                            color: AppColors.accent,
                          ),
                          const SizedBox(width: AppSpacing.sm),
                          Expanded(
                            child: Column(
                              crossAxisAlignment: CrossAxisAlignment.start,
                              children: [
                                Text(d.name, style: AppTypography.titleMedium),
                                Text(
                                  'Signal ${d.rssi} dBm',
                                  style: AppTypography.bodySmall,
                                ),
                              ],
                            ),
                          ),
                          const Icon(
                            Icons.chevron_right_rounded,
                            color: AppColors.textTertiary,
                          ),
                        ],
                      ),
                    );
                  },
                ),
        ),
        Center(
          child: TextButton(
            onPressed: onCancel,
            child: const Text('Cancel scan'),
          ),
        ),
      ],
    );
  }
}

class _RadarSweep extends StatelessWidget {
  const _RadarSweep({required this.animation});
  final Animation<double> animation;

  @override
  Widget build(BuildContext context) {
    return AnimatedBuilder(
      animation: animation,
      builder: (_, __) => SizedBox(
        width: 200,
        height: 200,
        child: Stack(
          alignment: Alignment.center,
          children: [
            for (var i = 0; i < 3; i++)
              _Ring(scale: (animation.value + i / 3) % 1.0),
            // MIRI-UX-08 - MIRI looks around while it searches.
            Transform.rotate(
              angle: 0.12 * math.sin(animation.value * 2 * math.pi),
              child: const MiriExpressiveFace(
                emotion: BuddyEmotion.focused,
                size: 72,
              ),
            ),
          ],
        ),
      ),
    );
  }
}

class _Ring extends StatelessWidget {
  const _Ring({required this.scale});
  final double scale;

  @override
  Widget build(BuildContext context) {
    return Transform.scale(
      scale: 0.4 + scale * 0.8,
      child: Opacity(
        opacity: (1.0 - scale).clamp(0.0, 1.0),
        child: Container(
          width: 200,
          height: 200,
          decoration: BoxDecoration(
            shape: BoxShape.circle,
            border: Border.all(
              color: AppColors.accent.withValues(alpha: 0.5),
              width: 1.2,
            ),
          ),
        ),
      ),
    );
  }
}

// -----------------------------------------------------------------------------
// Stage 3 - Connecting
// -----------------------------------------------------------------------------

class _ConnectingStage extends StatelessWidget {
  const _ConnectingStage({
    super.key,
    required this.device,
    required this.pulse,
  });
  final BuddyDevice device;
  final Animation<double> pulse;

  @override
  Widget build(BuildContext context) {
    return Center(
      child: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          AnimatedBuilder(
            animation: pulse,
            builder: (_, __) => Container(
              width: 140,
              height: 140,
              decoration: BoxDecoration(
                shape: BoxShape.circle,
                color: AppColors.accent.withValues(
                  alpha: 0.10 + 0.10 * pulse.value,
                ),
              ),
              child: const Center(
                child: SizedBox(
                  width: 36,
                  height: 36,
                  child: CircularProgressIndicator(
                    color: AppColors.accent,
                    strokeWidth: 2.5,
                  ),
                ),
              ),
            ),
          ),
          const SizedBox(height: AppSpacing.lg),
          Text(
            'Connecting to ${device.name}\u2026',
            style: AppTypography.titleMedium,
          ),
          const SizedBox(height: AppSpacing.xs),
          const Text(
            'Hold tight, this only takes a moment.',
            style: AppTypography.bodySmall,
          ),
        ],
      ),
    );
  }
}

// -----------------------------------------------------------------------------
// Stage 4 - Connected
// -----------------------------------------------------------------------------

class _ConnectedStage extends StatelessWidget {
  const _ConnectedStage({
    super.key,
    required this.device,
    required this.batteryPercent,
    required this.onTest,
    required this.onDisconnect,
  });

  final BuddyDevice device;
  final int? batteryPercent;
  final VoidCallback onTest;
  final VoidCallback onDisconnect;

  @override
  Widget build(BuildContext context) {
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        const SizedBox(height: AppSpacing.lg),
        Center(
          child: Container(
            width: 140,
            height: 140,
            decoration: BoxDecoration(
              shape: BoxShape.circle,
              color: AppColors.success.withValues(alpha: 0.15),
              border: Border.all(color: AppColors.success, width: 1.5),
            ),
            child: const Center(
              child: Icon(
                Icons.check_rounded,
                size: 64,
                color: AppColors.success,
              ),
            ),
          ),
        ),
        const SizedBox(height: AppSpacing.lg),
        Text('Connected to ${device.name}', style: AppTypography.displaySmall),
        const SizedBox(height: AppSpacing.xs),
        Text(
          'Your buddy is ready. Try a test nudge below to feel what '
          'an intervention is like.',
          style: AppTypography.bodyMedium.copyWith(height: 1.5),
        ),
        const SizedBox(height: AppSpacing.lg),
        Row(
          children: [
            _Stat(
              label: 'Battery',
              value: batteryPercent == null ? '\u2014' : '${batteryPercent!}%',
            ),
            const SizedBox(width: AppSpacing.sm),
            const _Stat(label: 'Signal', value: 'Strong'),
          ],
        ),
        const SizedBox(height: AppSpacing.lg),
        OutlinedButton.icon(
          onPressed: onTest,
          icon: const Icon(Icons.bolt_rounded, size: 18),
          label: const Text('Send test nudge'),
        ),
        const SizedBox(height: AppSpacing.xs),
        TextButton.icon(
          onPressed: onDisconnect,
          icon: const Icon(Icons.link_off_rounded, size: 16),
          label: const Text('Disconnect'),
          style: TextButton.styleFrom(foregroundColor: AppColors.textTertiary),
        ),
      ],
    );
  }
}

class _Stat extends StatelessWidget {
  const _Stat({required this.label, required this.value});
  final String label;
  final String value;

  @override
  Widget build(BuildContext context) => Expanded(
    child: GlassCard.subtle(
      padding: const EdgeInsets.all(AppSpacing.sm),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text(
            label.toUpperCase(),
            style: AppTypography.labelSmall.copyWith(letterSpacing: 1.5),
          ),
          const SizedBox(height: 4),
          Text(value, style: AppTypography.titleMedium),
        ],
      ),
    ),
  );
}

// -----------------------------------------------------------------------------
// Footer - primary CTA changes per stage
// -----------------------------------------------------------------------------

class _Footer extends StatelessWidget {
  const _Footer({
    required this.state,
    required this.onContinue,
    required this.onScanRequested,
  });
  final BleState state;
  final VoidCallback onContinue;
  final VoidCallback onScanRequested;

  @override
  Widget build(BuildContext context) {
    final (label, enabled, onTap) = switch (state) {
      BleDisconnected() => ('Start Scanning', true, onScanRequested),
      BleScanning() => ('Scanning\u2026', false, null),
      BleConnecting() => ('Connecting\u2026', false, null),
      BleConnected() => ('Continue', true, onContinue),
    };

    return Padding(
      padding: const EdgeInsets.symmetric(vertical: AppSpacing.md),
      child: SizedBox(
        width: double.infinity,
        child: ElevatedButton(
          onPressed: enabled ? onTap : null,
          child: Text(label),
        ),
      ),
    );
  }
}


/// MIRI-UX-08 - a small speech bubble that pops in once.
class _HelloBubble extends StatelessWidget {
  const _HelloBubble();

  @override
  Widget build(BuildContext context) {
    return TweenAnimationBuilder<double>(
      tween: Tween(begin: 0, end: 1),
      duration: const Duration(milliseconds: 520),
      curve: Curves.elasticOut,
      builder: (context, v, child) =>
          Transform.scale(scale: 0.6 + 0.4 * v, child: child),
      child: Container(
        padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 6),
        decoration: BoxDecoration(
          color: AppColors.accent.withValues(alpha: 0.12),
          borderRadius: BorderRadius.circular(AppRadius.pill),
          border: Border.all(color: AppColors.accent.withValues(alpha: 0.4)),
        ),
        child: Text(
          'Hi! Let\'s find your Buddy',
          style: AppTypography.labelMedium.copyWith(color: AppColors.accent),
        ),
      ),
    );
  }
}
