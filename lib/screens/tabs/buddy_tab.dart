// lib/screens/tabs/buddy_tab.dart
//
// MIRI - Buddy tab.
//
// MIRI-FLOW-01 (Nov 2026): the student view is now face -> touch row ->
// state card -> "How MIRI works" diagram -> Buddy connection. The raw model
// cards (timings, TFLite signature, softmax bars, feature vector) moved into
// a collapsed "Technical details" section so a reviewer can still open them,
// but a student never has to read them.

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../core/theme/app_theme.dart';
import '../../core/widgets/glass_card.dart';
import '../../core/widgets/live_model_card.dart';
import '../../core/widgets/ai_inspector_strip.dart'; // MIRI-DEFENSE-C4
import '../../core/widgets/miri_flow_diagram.dart'; // MIRI-FLOW-01
import '../../core/widgets/miri_motion.dart'; // MIRI-UX-01
import '../../core/widgets/miri_greeting_header.dart';
import '../../providers/ble_provider.dart';
import '../../providers/focus_synthesis_providers.dart';
import '../../providers/miri_reaction_provider.dart'; // MIRI-TOUCH-01
import '../../services/miri_state_engine.dart';
import '../../ui/ai_decision_trail_card.dart';
import '../../ui/model_status_card.dart';
import '../onboarding/ble_pairing_screen.dart';
import '../../core/widgets/content_context_card.dart';
import '../../core/widgets/miri_expressive_face.dart';

// =============================================================================
// MIRI-5STATE-01 - the five states, one colour / name / sentence each.
// esp32Index is the firmware wire byte (TC-U31): 0 green, 1 cyan, 2 gray,
// 3 orange, 4 red. Byte 5 (old IDLE) is retired.
// =============================================================================

class _EmotionSpec {
  const _EmotionSpec({
    required this.emotion,
    required this.esp32Index,
    required this.label,
    required this.color,
    required this.blurb,
    required this.posture,
  });

  final BuddyEmotion emotion;
  final int esp32Index;
  final String label;
  final Color color;
  final String blurb;
  final String posture;
}

const _emotionSpecs = [
  _EmotionSpec(
    emotion: BuddyEmotion.proud,
    esp32Index: 0,
    label: 'Deep Work',
    color: MiriFacePalette.green,
    blurb: 'Locked in. You are deep in it right now.',
    posture: 'MIRI IS PROUD',
  ),
  _EmotionSpec(
    emotion: BuddyEmotion.focused,
    esp32Index: 1,
    label: 'Shallow Work',
    color: MiriFacePalette.cyan,
    blurb: 'Ticking along. Light tasks, steady progress.',
    posture: 'MIRI IS FOCUSED WITH YOU',
  ),
  _EmotionSpec(
    emotion: BuddyEmotion.concerned,
    esp32Index: 3,
    label: 'At-Risk',
    color: MiriFacePalette.amber,
    blurb: 'Starting to drift. Attention is wandering a little.',
    posture: 'MIRI IS CONCERNED',
  ),
  _EmotionSpec(
    emotion: BuddyEmotion.alert,
    esp32Index: 4,
    label: 'Distracted',
    color: MiriFacePalette.red,
    blurb: 'Off plan for a while. Ready to head back when you are.',
    posture: 'MIRI IS SPEAKING UP',
  ),
  _EmotionSpec(
    emotion: BuddyEmotion.neutral,
    esp32Index: 2,
    label: 'Neutral',
    color: MiriFacePalette.gray,
    blurb: 'MIRI is resting. No session or study block needs it right now.',
    posture: 'MIRI IS RESTING',
  ),
];

_EmotionSpec _specFor(BuddyEmotion emotion) =>
    _emotionSpecs.firstWhere((s) => s.emotion == emotion);

/// The state's own sentence, plus the specific reason when a rule decided.
String _stateStatement(BuddyEmotion e, MiriSynthesis? s) {
  final base = _specFor(e).blurb;
  if (s == null) return base;
  final why = switch (s.heuristicOverride) {
    HeuristicOverride.idleInProductiveApp ||
    HeuristicOverride.idleProlongedInProductiveApp ||
    HeuristicOverride.contentAware ||
    HeuristicOverride.contentAwareDrift => '\n${s.headline}',
    HeuristicOverride.driftGrace =>
      '\nMIRI gives you a minute before it calls it Distracted.',
    HeuristicOverride.recoveryRamp =>
      '\nMIRI steps back up one level at a time as your focus holds.',
    _ => '',
  };
  final held = s.isHeldVerdict ? '\nLast reading ${s.heldAgeLabel}.' : '';
  return '$base$why$held';
}

// =============================================================================
// BuddyTab
// =============================================================================

class BuddyTab extends ConsumerWidget {
  const BuddyTab({super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final synthesis = ref.watch(miriSynthesisProvider);
    final bleState = ref.watch(bleStateProvider);
    final emotion = synthesis?.buddyEmotion ?? BuddyEmotion.neutral;

    return SafeArea(
      child: CustomScrollView(
        slivers: [
          const SliverToBoxAdapter(
            child: MiriGreetingHeader(subtitle: 'Your focus companion, live.'),
          ),

          // Face / timer / status views. Tap the face to pet MIRI.
          const SliverToBoxAdapter(
            child: Padding(
              padding: EdgeInsets.only(top: AppSpacing.lg),
              child: Center(child: MiriBuddyHero()),
            ),
          ),

          // MIRI-TOUCH-01 - the Buddy tab is the pet / hardware surface.
          const SliverToBoxAdapter(child: _TouchRow()),

          SliverToBoxAdapter(
            child: Padding(
              padding: const EdgeInsets.only(top: AppSpacing.sm),
              child: Center(
                child: Text(switch (bleState) {
                  BleConnected(:final device) => device.name,
                  _ => 'MIRI Buddy',
                }, style: AppTypography.titleLarge),
              ),
            ),
          ),

          const SliverToBoxAdapter(child: SizedBox(height: AppSpacing.lg)),
          SliverToBoxAdapter(
            child: _Pad(
              child: MiriEntrance(
                child: _StateCard(synthesis: synthesis, emotion: emotion),
              ),
            ),
          ),

          // MIRI-FLOW-01 - the AI, as a picture.
          const SliverToBoxAdapter(child: SizedBox(height: AppSpacing.md)),
          const SliverToBoxAdapter(
            child: _Pad(child: MiriEntrance(index: 1, child: MiriFlowDiagram())),
          ),

          const SliverToBoxAdapter(child: SizedBox(height: AppSpacing.md)),
          SliverToBoxAdapter(
            child: _Pad(child: _ConnectionCard(state: bleState)),
          ),

          // The raw model cards, still one tap away for reviewers.
          const SliverToBoxAdapter(child: SizedBox(height: AppSpacing.md)),
          const SliverToBoxAdapter(
            child: _Pad(
              child: _Collapsible(
                icon: Icons.memory_rounded,
                title: 'Technical details',
                subtitle: 'How the on-device AI decided, for reviewers',
                children: [
                  // MIRI-UX-04 - the live AI readout moved here from the
                  // main view: students see MIRI, reviewers open this.
                  AiInspectorStrip(),
                  SizedBox(height: AppSpacing.md),
                  LiveModelCard(),
                  SizedBox(height: AppSpacing.md),
                  AiDecisionTrailCard(),
                  SizedBox(height: AppSpacing.md),
                  ModelStatusCard(),
                  SizedBox(height: AppSpacing.md),
                  ContentContextCard(),
                ],
              ),
            ),
          ),

          const SliverToBoxAdapter(child: SizedBox(height: AppSpacing.xxl)),
        ],
      ),
    );
  }
}

class _Pad extends StatelessWidget {
  const _Pad({required this.child});
  final Widget child;

  @override
  Widget build(BuildContext context) => Padding(
    padding: const EdgeInsets.symmetric(horizontal: AppSpacing.lg),
    child: child,
  );
}

// -----------------------------------------------------------------------------
// MIRI-TOUCH-01 - Pet / Say hi
//
// Decision: petting is physical, so it lives where the big face and the
// Buddy controls are (here). Tapping the face pets MIRI; these two buttons
// make both touches discoverable and double as a hardware test. Home keeps
// the light daily version: tap the small face there to say hi.
// -----------------------------------------------------------------------------

class _TouchRow extends ConsumerWidget {
  const _TouchRow();

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    void fire(MiriReaction r) => ref.read(miriReactionProvider.notifier).fire(r);
    return Row(
      mainAxisAlignment: MainAxisAlignment.center,
      children: [
        _TouchButton(
          icon: Icons.pan_tool_alt_rounded,
          label: 'Pet MIRI',
          onTap: () => fire(MiriReaction.petted),
        ),
        const SizedBox(width: AppSpacing.sm),
        _TouchButton(
          icon: Icons.waving_hand_rounded,
          label: 'Say hi',
          onTap: () => fire(MiriReaction.appHello),
        ),
      ],
    );
  }
}

class _TouchButton extends StatelessWidget {
  const _TouchButton({
    required this.icon,
    required this.label,
    required this.onTap,
  });

  final IconData icon;
  final String label;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    return Material(
      color: AppColors.accent.withValues(alpha: 0.10),
      shape: const StadiumBorder(),
      child: InkWell(
        customBorder: const StadiumBorder(),
        onTap: onTap,
        child: Padding(
          padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 10),
          child: Row(
            mainAxisSize: MainAxisSize.min,
            children: [
              Icon(icon, size: 18, color: AppColors.accent),
              const SizedBox(width: 6),
              Text(
                label,
                style: AppTypography.labelLarge.copyWith(
                  color: AppColors.accent,
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}

// -----------------------------------------------------------------------------
// Avatar
// -----------------------------------------------------------------------------

// PILOT-FACE-10: _BuddyAvatar and _BuddyFacePainter moved to
// core/widgets/miri_expressive_face.dart (MiriExpressiveFace).

// -----------------------------------------------------------------------------
// State card
// -----------------------------------------------------------------------------

class _StateCard extends StatelessWidget {
  const _StateCard({required this.synthesis, required this.emotion});
  final MiriSynthesis? synthesis;
  final BuddyEmotion emotion;

  @override
  Widget build(BuildContext context) {
    final color = _specFor(emotion).color;
    // MIRI-UX-STATES-01 - title and statement come from the state MIRI is
    // SHOWING, so the dot colour, the name and the sentence always agree.
    final focusLabel = _specFor(emotion).label;
    final headline = _stateStatement(emotion, synthesis);

    return GlassCard(
      padding: const EdgeInsets.all(AppSpacing.md),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              Container(
                width: 10,
                height: 10,
                decoration: BoxDecoration(color: color, shape: BoxShape.circle),
              ),
              const SizedBox(width: 8),
              Text(
                _specFor(emotion).posture,
                style: AppTypography.labelSmall.copyWith(
                  color: color,
                  letterSpacing: 1.5,
                ),
              ),
            ],
          ),
          const SizedBox(height: AppSpacing.sm),
          // Confidence metric removed: a calibration percentage means nothing
          // to a student and undercut the label it sat beside. Still visible
          // in ModelStatusCard for debug builds and panel demos.
          Text(focusLabel, style: AppTypography.titleLarge),
          ...[
            const SizedBox(height: AppSpacing.xs),
            Text(
              headline,
              style: AppTypography.bodyMedium.copyWith(
                color: AppColors.textSecondary,
              ),
            ),
          ],
        ],
      ),
    );
  }
}

// -----------------------------------------------------------------------------
// Connection card - Edit 5c
// -----------------------------------------------------------------------------

class _ConnectionCard extends ConsumerWidget {
  const _ConnectionCard({required this.state});
  final BleState state;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final (statusLabel, statusColor, battery, rssi) = switch (state) {
      BleConnected(:final batteryPercent, :final rssi) => (
        'Connected',
        AppColors.success,
        batteryPercent,
        rssi,
      ),
      BleConnecting() => ('Connecting\u2026', AppColors.warning, null, null),
      BleScanning() => ('Scanning\u2026', AppColors.warning, null, null),
      BleDisconnected() => (
        'Buddy is offline',
        AppColors.textSecondary,
        null,
        null,
      ),
    };

    final connected = state is BleConnected;

    return GlassCard(
      padding: const EdgeInsets.all(AppSpacing.md),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              Icon(
                connected
                    ? Icons.bluetooth_connected_rounded
                    : Icons.bluetooth_disabled_rounded,
                size: 18,
                color: statusColor,
              ),
              const SizedBox(width: 8),
              Text(
                statusLabel,
                style: AppTypography.titleMedium.copyWith(color: statusColor),
              ),
              const Spacer(),
              if (battery != null)
                Text('\u{1F50B} $battery%', style: AppTypography.bodyMedium),
            ],
          ),
          if (rssi != null) ...[
            const SizedBox(height: 4),
            Text(
              'Signal $rssi dBm',
              style: AppTypography.bodySmall.copyWith(
                color: AppColors.textTertiary,
              ),
            ),
          ],
          if (!connected) ...[
            const SizedBox(height: 4),
            Text(
              'Phone nudges still work without it.',
              style: AppTypography.bodySmall.copyWith(
                color: AppColors.textSecondary,
              ),
            ),
          ],
          const SizedBox(height: AppSpacing.sm),
          Row(
            children: [
              if (connected)
                OutlinedButton.icon(
                  onPressed: () =>
                      ref.read(bleStateProvider.notifier).disconnect(),
                  icon: const Icon(Icons.link_off_rounded, size: 16),
                  label: const Text('Disconnect'),
                )
              else
                ElevatedButton.icon(
                  onPressed: () => Navigator.of(context).push(
                    MaterialPageRoute(
                      builder: (_) => BlePairingScreen(
                        allowSkip: true,
                        onComplete: (_) => Navigator.of(context).pop(),
                      ),
                    ),
                  ),
                  icon: const Icon(Icons.bluetooth_searching_rounded, size: 16),
                  label: const Text('Pair a buddy'),
                ),
            ],
          ),
        ],
      ),
    );
  }
}



// -----------------------------------------------------------------------------
// MIRI-UX-STATES-01 - collapsible section card
// -----------------------------------------------------------------------------

class _Collapsible extends StatelessWidget {
  const _Collapsible({
    required this.icon,
    required this.title,
    required this.subtitle,
    required this.children,
  });

  final IconData icon;
  final String title;
  final String subtitle;
  final List<Widget> children;

  @override
  Widget build(BuildContext context) {
    return GlassCard(
      padding: EdgeInsets.zero,
      child: Theme(
        data: Theme.of(context).copyWith(dividerColor: Colors.transparent),
        // Own Material so the tile's ink is not hidden by GlassCard's fill
        // (debug builds assert on that).
        child: Material(
          type: MaterialType.transparency,
          child: ExpansionTile(
          leading: Icon(icon, color: AppColors.accent),
          title: Text(title, style: AppTypography.titleMedium),
          subtitle: Text(
            subtitle,
            style: AppTypography.bodySmall.copyWith(
              color: AppColors.textSecondary,
            ),
          ),
          childrenPadding: const EdgeInsets.fromLTRB(
            AppSpacing.sm,
            0,
            AppSpacing.sm,
            AppSpacing.md,
          ),
          children: children,
          ),
        ),
      ),
    );
  }
}

