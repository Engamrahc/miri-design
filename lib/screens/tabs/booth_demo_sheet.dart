// lib/screens/tabs/booth_demo_sheet.dart
//
// MIRI-BOOTH-02 - "Demo mode" card + presenter sheet, cleaned up.
//
// What changed (Nov 2026):
//   * No BLE byte codes on screen. A visitor sees state names and colours.
//   * Exactly five colour-coded preview chips, one per final state, including
//     the gray sleeping Neutral (MIRI-5STATE-01).
//   * Pet MIRI / Say hi touch tests sit next to the chips.
//   * The booth script (study -> distracting app -> distracted -> back) is
//     kept, but its study block is now opt-in, so an empty schedule never
//     shows a made-up block (MIRI-SYNC-02).

import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../core/theme/app_theme.dart';
import '../../core/widgets/glass_card.dart';
import '../../core/widgets/miri_expressive_face.dart'
    show MiriFacePalette, MiriExpressiveFace, miriStateTitle;
import '../../providers/ble_provider.dart';
import '../../providers/focus_synthesis_providers.dart'
    show testEmotionOverrideProvider, miriSynthesisProvider;
import '../../providers/miri_reaction_provider.dart';
import '../../services/demo_focus_engine.dart';
import '../../services/miri_state_engine.dart';

/// The five final states, in the order a presenter walks them.
const List<BuddyEmotion> kFiveStates = <BuddyEmotion>[
  BuddyEmotion.proud,
  BuddyEmotion.focused,
  BuddyEmotion.concerned,
  BuddyEmotion.alert,
  BuddyEmotion.neutral,
];

Color _boothColor(BuddyEmotion e) => MiriFacePalette.forEmotion(e);

/// Text uses the AA-safe ink of each state colour.
Color _boothInk(BuddyEmotion e) => switch (e) {
  BuddyEmotion.proud => AppColors.success,
  BuddyEmotion.focused => AppColors.cyan,
  BuddyEmotion.concerned => AppColors.warning,
  BuddyEmotion.alert => AppColors.error,
  BuddyEmotion.neutral => MiriFacePalette.calmInk,
};

String _boothSubtitle(BuddyEmotion e) => switch (e) {
  BuddyEmotion.proud => 'Proud',
  BuddyEmotion.focused => 'Focused',
  BuddyEmotion.concerned => 'Concerned',
  BuddyEmotion.alert => 'Alert',
  BuddyEmotion.neutral => 'Sleeping',
};

// =============================================================================
// Card on the Buddy tab
// =============================================================================

class BoothDemoCard extends ConsumerWidget {
  const BoothDemoCard({super.key, this.padded = true});

  /// False when the card sits inside another padded card.
  final bool padded;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final on = ref.watch(demoModeEnabledProvider);
    final shown = on ? ref.watch(miriSynthesisProvider) : null;
    final e = shown?.buddyEmotion;

    return Padding(
      padding: EdgeInsets.symmetric(horizontal: padded ? AppSpacing.lg : 0),
      child: GlassCard(
        padding: const EdgeInsets.all(AppSpacing.md),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Row(
              children: [
                Icon(
                  Icons.storefront_outlined,
                  color: on ? AppColors.accent : AppColors.textSecondary,
                ),
                const SizedBox(width: AppSpacing.sm),
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      const Text('Booth demo', style: AppTypography.titleMedium),
                      Text(
                        on && e != null
                            ? 'Showing: ${miriStateTitle(e)}'
                            : 'Off \u2014 MIRI follows the real AI',
                        style: AppTypography.bodySmall.copyWith(
                          color: on && e != null
                              ? _boothInk(e)
                              : AppColors.textSecondary,
                        ),
                      ),
                    ],
                  ),
                ),
                Switch(
                  value: on,
                  onChanged: (v) {
                    ref.read(testEmotionOverrideProvider.notifier).state =
                        null;
                    ref.read(demoModeEnabledProvider.notifier).set(v);
                  },
                ),
              ],
            ),
            if (on) ...[
              const SizedBox(height: AppSpacing.sm),
              SizedBox(
                width: double.infinity,
                child: FilledButton.icon(
                  icon: const Icon(Icons.tune),
                  label: const Text('Open demo controls'),
                  onPressed: () => showBoothDemoSheet(context),
                ),
              ),
            ],
          ],
        ),
      ),
    );
  }
}

Future<void> showBoothDemoSheet(BuildContext context) {
  return showModalBottomSheet<void>(
    context: context,
    isScrollControlled: true,
    showDragHandle: true,
    builder: (_) => const BoothDemoSheet(),
  );
}

// =============================================================================
// Presenter sheet
// =============================================================================

class BoothDemoSheet extends ConsumerStatefulWidget {
  const BoothDemoSheet({super.key});

  @override
  ConsumerState<BoothDemoSheet> createState() => _BoothDemoSheetState();
}

class _BoothDemoSheetState extends ConsumerState<BoothDemoSheet> {
  Timer? _clock;

  @override
  void initState() {
    super.initState();
    // Countdown refresh only; the engine has its own timers.
    _clock = Timer.periodic(const Duration(seconds: 1), (_) {
      if (mounted) setState(() {});
    });
  }

  @override
  void dispose() {
    _clock?.cancel();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final on = ref.watch(demoModeEnabledProvider);
    final demo = ref.watch(demoSynthesisProvider);
    final engine = ref.read(demoSynthesisProvider.notifier);
    final pinned = ref.watch(testEmotionOverrideProvider);
    final ble = ref.watch(bleStateProvider);
    final shown = ref.watch(miriSynthesisProvider) ?? demo;
    final reaction = ref.watch(miriReactionProvider)?.reaction;
    final emotion = shown.buddyEmotion;
    final color = _boothColor(emotion);
    final left = pinned == null ? engine.timeToEscalation : null;

    // Script buttons clear a pinned preview first so the script is visible.
    void step(VoidCallback f) {
      ref.read(testEmotionOverrideProvider.notifier).state = null;
      f();
    }

    // Preview chip: drives the app face, state card, sound AND the Buddy
    // (main.dart dispatches on change). Same chip again = re-send it.
    void preview(BuddyEmotion e) {
      final current = ref.read(miriSynthesisProvider)?.buddyEmotion;
      ref.read(testEmotionOverrideProvider.notifier).state = e;
      if (current == e) {
        ref
            .read(bleStateProvider.notifier)
            .sendCommand(TriggerEmotionCommandDirect(e.esp32Index));
      }
    }

    void touch(MiriReaction r) => ref.read(miriReactionProvider.notifier).fire(r);

    return SafeArea(
      child: SingleChildScrollView(
        padding: const EdgeInsets.fromLTRB(
          AppSpacing.lg,
          0,
          AppSpacing.lg,
          AppSpacing.lg,
        ),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            const Text('Demo controls', style: AppTypography.titleLarge),
            const SizedBox(height: AppSpacing.xs),
            Text(
              'Tap a state to show it on the phone and the Buddy at once.',
              style: AppTypography.bodySmall.copyWith(
                color: AppColors.textSecondary,
              ),
            ),
            const SizedBox(height: AppSpacing.md),

            if (!on)
              _Banner(
                color: AppColors.warning,
                text: 'Demo mode is off.',
                action: TextButton(
                  onPressed: () =>
                      ref.read(demoModeEnabledProvider.notifier).set(true),
                  child: const Text('Turn on'),
                ),
              ),

            // -- live preview ----------------------------------------------
            Container(
              width: double.infinity,
              padding: const EdgeInsets.all(AppSpacing.md),
              decoration: BoxDecoration(
                gradient: LinearGradient(
                  begin: Alignment.topLeft,
                  end: Alignment.bottomRight,
                  colors: [
                    color.withValues(alpha: 0.16),
                    color.withValues(alpha: 0.04),
                  ],
                ),
                borderRadius: BorderRadius.circular(20),
                border: Border.all(color: color.withValues(alpha: 0.6)),
              ),
              child: Row(
                children: [
                  MiriExpressiveFace(
                    emotion: emotion,
                    reaction: reaction,
                    size: 96,
                    glow: false,
                  ),
                  const SizedBox(width: AppSpacing.md),
                  Expanded(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Text(
                          miriStateTitle(emotion),
                          style: AppTypography.titleLarge.copyWith(
                            color: _boothInk(emotion),
                          ),
                        ),
                        Text(
                          pinned != null
                              ? 'Preview \u00B7 ${_boothSubtitle(emotion)}'
                              : 'Live \u00B7 ${_boothSubtitle(emotion)}',
                          style: AppTypography.labelMedium.copyWith(
                            color: AppColors.textSecondary,
                          ),
                        ),
                        const SizedBox(height: AppSpacing.xs),
                        Text(
                          shown.headline,
                          maxLines: 3,
                          overflow: TextOverflow.ellipsis,
                          style: AppTypography.bodySmall,
                        ),
                        if (left != null)
                          Padding(
                            padding: const EdgeInsets.only(top: 4),
                            child: Text(
                              'Distracted in ${left.inSeconds} s',
                              style: AppTypography.labelMedium.copyWith(
                                color: AppColors.error,
                              ),
                            ),
                          ),
                      ],
                    ),
                  ),
                ],
              ),
            ),
            const SizedBox(height: AppSpacing.md),

            // -- MIRI-5STATE-01: five state chips -----------------------------
            const Text('Preview a state', style: AppTypography.titleMedium),
            const SizedBox(height: AppSpacing.xs),
            LayoutBuilder(
              builder: (context, c) {
                final w = (c.maxWidth - AppSpacing.xs) / 2;
                return Wrap(
                  spacing: AppSpacing.xs,
                  runSpacing: AppSpacing.xs,
                  children: [
                    for (final e in kFiveStates)
                      SizedBox(
                        width: e == BuddyEmotion.neutral ? c.maxWidth : w,
                        child: _StateChip(
                          key: ValueKey('state-chip-${e.name}'),
                          emotion: e,
                          selected: pinned == e,
                          onTap: on ? () => preview(e) : null,
                        ),
                      ),
                  ],
                );
              },
            ),
            const SizedBox(height: AppSpacing.sm),
            Row(
              children: [
                Expanded(
                  child: OutlinedButton.icon(
                    icon: const Icon(Icons.pan_tool_alt_rounded, size: 18),
                    label: const Text('Pet MIRI'),
                    onPressed: () => touch(MiriReaction.petted),
                  ),
                ),
                const SizedBox(width: AppSpacing.xs),
                Expanded(
                  child: OutlinedButton.icon(
                    icon: const Icon(Icons.waving_hand_rounded, size: 18),
                    label: const Text('Say hi'),
                    onPressed: () => touch(MiriReaction.appHello),
                  ),
                ),
              ],
            ),
            if (pinned != null) ...[
              const SizedBox(height: AppSpacing.xs),
              SizedBox(
                width: double.infinity,
                child: TextButton.icon(
                  icon: const Icon(Icons.play_arrow_rounded),
                  label: const Text('Back to live'),
                  onPressed: () =>
                      ref.read(testEmotionOverrideProvider.notifier).state =
                          null,
                ),
              ),
            ],
            const SizedBox(height: AppSpacing.lg),

            // -- booth script ------------------------------------------------
            const Text('Booth script', style: AppTypography.titleMedium),
            const SizedBox(height: AppSpacing.xxs),
            Text(
              'Real app switches work too: open Facebook or TikTok during '
              'the study block and MIRI turns orange.',
              style: AppTypography.bodySmall.copyWith(
                color: AppColors.textSecondary,
              ),
            ),
            const SizedBox(height: AppSpacing.xs),
            _StepButton(
              key: const ValueKey('booth-step-1'),
              step: '1',
              label: engine.hasRealStudyBlock
                  ? 'Study: ${engine.blockLabel}'
                  : 'Start a demo study block',
              color: AppColors.success,
              onPressed: on
                  ? () => step(() {
                      if (!engine.hasRealStudyBlock) {
                        engine.setForceStudyBlock(true);
                      }
                      engine.recover();
                    })
                  : null,
            ),
            _StepButton(
              key: const ValueKey('booth-step-2'),
              step: '2',
              label: 'Open a distracting app (simulated)',
              color: AppColors.warning,
              onPressed: on ? () => step(engine.simulateDistraction) : null,
            ),
            _StepButton(
              step: '3',
              label: 'Skip ahead to Distracted',
              color: AppColors.error,
              onPressed: on ? () => step(engine.forceDistractedNow) : null,
            ),
            _StepButton(
              step: '4',
              label: 'Back to study',
              color: AppColors.success,
              onPressed: on ? () => step(engine.recover) : null,
            ),
            SwitchListTile(
              contentPadding: EdgeInsets.zero,
              value: engine.forceStudyBlock,
              onChanged: on
                  ? (v) => setState(() => engine.setForceStudyBlock(v))
                  : null,
              title: const Text(
                'Use a demo study block',
                style: AppTypography.bodyMedium,
              ),
              subtitle: Text(
                engine.hasRealStudyBlock
                    ? 'Not needed: "${engine.blockLabel}" is on your schedule now.'
                    : 'Off = MIRI follows your real schedule (empty right now).',
                style: AppTypography.bodySmall,
              ),
            ),
            Row(
              children: [
                const Expanded(
                  child: Text(
                    'Time until Distracted',
                    style: AppTypography.bodyMedium,
                  ),
                ),
                ChoiceChip(
                  label: const Text('60 s'),
                  selected: engine.escalateAfter == kDemoEscalateAfter,
                  onSelected: on
                      ? (_) => setState(
                          () => engine.setEscalateAfter(kDemoEscalateAfter),
                        )
                      : null,
                ),
                const SizedBox(width: AppSpacing.xs),
                ChoiceChip(
                  label: const Text('15 s'),
                  selected: engine.escalateAfter == kDemoEscalateFast,
                  onSelected: on
                      ? (_) => setState(
                          () => engine.setEscalateAfter(kDemoEscalateFast),
                        )
                      : null,
                ),
              ],
            ),
            const SizedBox(height: AppSpacing.sm),

            // -- hardware ----------------------------------------------------
            Row(
              children: [
                Icon(
                  ble is BleConnected
                      ? Icons.bluetooth_connected
                      : Icons.bluetooth_disabled,
                  size: 18,
                  color: ble is BleConnected
                      ? AppColors.success
                      : AppColors.textTertiary,
                ),
                const SizedBox(width: AppSpacing.xs),
                Expanded(
                  child: Text(switch (ble) {
                    BleConnected(:final device) => 'Buddy: ${device.name}',
                    _ => 'Buddy not connected. The phone face still works.',
                  }, style: AppTypography.bodySmall),
                ),
                if (ble is BleConnected)
                  TextButton(
                    onPressed: () => ref
                        .read(bleStateProvider.notifier)
                        .sendCommand(shown.buddyCommand),
                    child: const Text('Re-send'),
                  ),
              ],
            ),
          ],
        ),
      ),
    );
  }
}

class _StateChip extends StatelessWidget {
  const _StateChip({
    super.key,
    required this.emotion,
    required this.selected,
    required this.onTap,
  });

  final BuddyEmotion emotion;
  final bool selected;
  final VoidCallback? onTap;

  @override
  Widget build(BuildContext context) {
    final c = _boothColor(emotion);
    final enabled = onTap != null;
    return Opacity(
      opacity: enabled ? 1 : 0.45,
      child: Material(
        color: selected ? c.withValues(alpha: 0.18) : c.withValues(alpha: 0.06),
        shape: RoundedRectangleBorder(
          borderRadius: BorderRadius.circular(14),
          side: BorderSide(color: c, width: selected ? 2 : 1),
        ),
        child: InkWell(
          borderRadius: BorderRadius.circular(14),
          onTap: onTap,
          child: Padding(
            padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 10),
            child: Row(
              children: [
                Container(
                  width: 12,
                  height: 12,
                  decoration: BoxDecoration(color: c, shape: BoxShape.circle),
                ),
                const SizedBox(width: 8),
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(
                        miriStateTitle(emotion),
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: AppTypography.labelLarge.copyWith(
                          color: _boothInk(emotion),
                        ),
                      ),
                      Text(
                        _boothSubtitle(emotion),
                        style: AppTypography.bodySmall.copyWith(
                          color: AppColors.textTertiary,
                          fontSize: 11,
                        ),
                      ),
                    ],
                  ),
                ),
                if (selected) Icon(Icons.check_rounded, size: 18, color: c),
              ],
            ),
          ),
        ),
      ),
    );
  }
}

class _StepButton extends StatelessWidget {
  const _StepButton({
    super.key,
    required this.step,
    required this.label,
    required this.color,
    required this.onPressed,
  });

  final String step;
  final String label;
  final Color color;
  final VoidCallback? onPressed;

  @override
  Widget build(BuildContext context) {
    return Padding(
      padding: const EdgeInsets.only(bottom: AppSpacing.xs),
      child: SizedBox(
        width: double.infinity,
        child: OutlinedButton(
          style: OutlinedButton.styleFrom(
            foregroundColor: color,
            side: BorderSide(color: color, width: 1.5),
            alignment: Alignment.centerLeft,
            padding: const EdgeInsets.symmetric(
              horizontal: AppSpacing.md,
              vertical: AppSpacing.sm,
            ),
          ),
          onPressed: onPressed,
          child: Text('$step.  $label'),
        ),
      ),
    );
  }
}

class _Banner extends StatelessWidget {
  const _Banner({required this.color, required this.text, this.action});

  final Color color;
  final String text;
  final Widget? action;

  @override
  Widget build(BuildContext context) {
    return Container(
      width: double.infinity,
      margin: const EdgeInsets.only(bottom: AppSpacing.sm),
      padding: const EdgeInsets.symmetric(
        horizontal: AppSpacing.md,
        vertical: AppSpacing.xs,
      ),
      decoration: BoxDecoration(
        color: color.withValues(alpha: 0.10),
        borderRadius: BorderRadius.circular(12),
      ),
      child: Row(
        children: [
          Icon(Icons.info_outline, size: 18, color: color),
          const SizedBox(width: AppSpacing.xs),
          Expanded(child: Text(text, style: AppTypography.bodySmall)),
          if (action != null) action!,
        ],
      ),
    );
  }
}
