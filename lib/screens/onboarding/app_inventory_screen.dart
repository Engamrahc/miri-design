// lib/screens/onboarding/app_inventory_screen.dart
//
// MIRI - Conversational App Inventory
// -----------------------------------------------------------------------------

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../core/theme/app_theme.dart';
import '../../core/widgets/buddy_avatar.dart';
import '../../core/widgets/glass_card.dart';
import '../../core/widgets/miri_choice_tile.dart'; // MIRI-UX-18
import '../../providers/providers.dart';
import '../../providers/content_providers.dart';
import '../../services/app_inventory_service.dart';
import '../../services/system_bridge.dart';
import '../../services/system_bridge_content.dart'; // SystemBridgeContent extension: getContentPackages/setContentPackages
class AppInventoryScreen extends ConsumerStatefulWidget {
  // -- Edit 7a: Constructor updated with allowSkipAll -------------------------
  const AppInventoryScreen({
    super.key,
    this.onComplete,
    this.title = 'Quick setup: label your apps',
    this.allowSkipAll = true,
  });

  final VoidCallback? onComplete;
  final String title;

  /// Global escape hatch. Per-app Skip already exists; this exits the whole
  /// flow. Apps stay sortable later from Settings.
  final bool allowSkipAll;

  @override
  ConsumerState<AppInventoryScreen> createState() => _AppInventoryScreenState();
}

class _AppInventoryScreenState extends ConsumerState<AppInventoryScreen> {
  final Map<String, MiriAppClass> _assignments = <String, MiriAppClass>{};
  Set<String> _readable = {};

  int _index = 0;
  bool _saving = false;

  @override
  void initState() {
    super.initState();
    _loadReadable();
  }

  Future<void> _loadReadable() async {
    final pkgs = await SystemBridge.instance.getContentPackages();
    if (mounted) setState(() => _readable = pkgs);
  }

  void _assignAndAdvance(List<AppInventoryEntry> apps, MiriAppClass? choice) {
    final entry = apps[_index];
    setState(() {
      if (choice == null) {
        _assignments.remove(entry.packageName);
      } else {
        _assignments[entry.packageName] = choice;
      }
      if (_index < apps.length - 1) {
        _index++;
      } else {
        _finish();
      }
    });
  }

  void _back() {
    if (_index == 0) return;
    setState(() => _index--);
  }

  Future<void> _finish() async {
    if (_saving) return;
    setState(() => _saving = true);
    await ref.read(appInventoryServiceProvider).saveAssignments(_assignments);
    if (!mounted) return;
    setState(() => _saving = false);
    widget.onComplete?.call();
  }

  @override
  Widget build(BuildContext context) {
    final asyncApps = ref.watch(appInventoryCandidatesProvider);

    return Scaffold(
      backgroundColor: AppColors.background,
      body: SafeArea(
        child: asyncApps.when(
          loading: () => const _CenteredMessage(
            mascotMood: BuddyMood.thinking,
            headline: 'Reading your week\u2026',
            body: 'MIRI is gathering the apps you actually opened.',
            showSpinner: true,
          ),
          error: (e, _) => _CenteredMessage(
            mascotMood: BuddyMood.neutral,
            headline: 'Couldn\u2019t read your usage',
            body:
                'MIRI needs usage access to learn your apps. You can grant it in '
                'Settings and try again \u2014 or continue for now.',
            primaryLabel: 'Continue',
            onPrimary: widget.onComplete,
          ),
          data: (apps) {
            if (apps.isEmpty) {
              return _CenteredMessage(
                mascotMood: BuddyMood.neutral,
                headline: 'Nothing to sort yet',
                body:
                    'MIRI hasn\u2019t seen enough app activity this week. It\u2019ll learn '
                    'as you use your phone \u2014 you can sort apps anytime from Settings.',
                primaryLabel: 'Continue',
                onPrimary: widget.onComplete,
              );
            }
            return _buildFlow(apps);
          },
        ),
      ),
    );
  }

  Widget _buildFlow(List<AppInventoryEntry> apps) {
    final entry = apps[_index];
    final progress = (_index + 1) / apps.length;
    final selected = _assignments[entry.packageName];

    return Column(
      children: [
        // B17 FIX - Header with updated usage-sort explanatory copy
        Padding(
          padding: const EdgeInsets.fromLTRB(
            AppSpacing.lg,
            AppSpacing.lg,
            AppSpacing.lg,
            AppSpacing.md,
          ),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              _ProgressBar(value: progress),
              const SizedBox(height: AppSpacing.xs),
              Text(
                'App ${_index + 1} of ${apps.length}',
                style: AppTypography.labelMedium.copyWith(
                  color: AppColors.textTertiary,
                ),
              ),
              const SizedBox(height: AppSpacing.lg),
              Row(
                children: [
                  const BuddyAvatar(
                    mood: BuddyMood.happy,
                    size: 44,
                    greetOnAppear: true,
                  ),
                  const SizedBox(width: AppSpacing.sm),
                  Expanded(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Text(widget.title, style: AppTypography.titleLarge),
                        const SizedBox(height: 2),
                        Text(
                          'Your most-used apps this week, biggest first.',
                          style: AppTypography.bodySmall.copyWith(
                            color: AppColors.textSecondary,
                          ),
                        ),
                      ],
                    ),
                  ),
                ],
              ),
            ],
          ),
        ),

        // The card - animated swap between apps
        Expanded(
          child: Padding(
            padding: const EdgeInsets.symmetric(horizontal: AppSpacing.lg),
            child: AnimatedSwitcher(
              duration: const Duration(milliseconds: 260),
              switchInCurve: Curves.easeOutCubic,
              switchOutCurve: Curves.easeIn,
              transitionBuilder: (child, anim) => FadeTransition(
                opacity: anim,
                child: SlideTransition(
                  position: Tween<Offset>(
                    begin: const Offset(0.06, 0),
                    end: Offset.zero,
                  ).animate(anim),
                  child: child,
                ),
              ),
              child: _AppCard(
                key: ValueKey(entry.packageName),
                entry: entry,
                selected: selected,
                onChoose: (c) => _assignAndAdvance(apps, c),
                isReadable: _readable.contains(entry.packageName),
                onReadableToggle: (v) async {
                  setState(() {
                    if (v) {
                      _readable.add(entry.packageName);
                    } else {
                      _readable.remove(entry.packageName);
                    }
                  });
                  await SystemBridge.instance.setContentPackages(_readable);
                  ref.invalidate(contentSignalProvider);
                },
              ),
            ),
          ),
        ),

        // -- Edit 7b: Footer Row with global skip hatch ----------------------
        Padding(
          padding: const EdgeInsets.fromLTRB(
            AppSpacing.lg,
            AppSpacing.sm,
            AppSpacing.lg,
            AppSpacing.lg,
          ),
          child: Wrap(
            alignment: WrapAlignment.end,
            spacing: AppSpacing.xs,
            runSpacing: AppSpacing.xs,
            crossAxisAlignment: WrapCrossAlignment.center,
            children: [
              TextButton(
                onPressed: _index == 0 ? null : _back,
                child: Text(
                  'Back',
                  style: AppTypography.labelLarge.copyWith(
                    color: _index == 0
                        ? AppColors.textTertiary
                        : AppColors.textSecondary,
                  ),
                ),
              ),
              if (widget.allowSkipAll)
                TextButton(
                  onPressed: _saving ? null : _finish,
                  child: Text(
                    'Sort later',
                    style: AppTypography.labelLarge.copyWith(
                      color: AppColors.textTertiary,
                    ),
                  ),
                ),
              TextButton(
                onPressed: _saving ? null : () => _assignAndAdvance(apps, null),
                child: Text(
                  'Skip app',
                  style: AppTypography.labelLarge.copyWith(
                    color: AppColors.textSecondary,
                  ),
                ),
              ),
              if (_assignments.isNotEmpty)
                FilledButton(
                  onPressed: _saving ? null : _finish,
                  child: _saving
                      ? const SizedBox(
                          width: 18,
                          height: 18,
                          child: CircularProgressIndicator(strokeWidth: 2),
                        )
                      : const Text('Done'),
                ),
            ],
          ),
        ),
      ],
    );
  }
}

// -----------------------------------------------------------------------------
// _AppCard - single-app prompt
// -----------------------------------------------------------------------------

class _AppCard extends StatelessWidget {
  const _AppCard({
    super.key,
    required this.entry,
    required this.selected,
    required this.onChoose,
    required this.isReadable,
    required this.onReadableToggle,
  });

  final AppInventoryEntry entry;
  final MiriAppClass? selected;
  final ValueChanged<MiriAppClass?> onChoose;
  final bool isReadable;
  final ValueChanged<bool> onReadableToggle;

  @override
  Widget build(BuildContext context) {
    return SingleChildScrollView(
      child: GlassCard(
        variant: GlassCardVariant.standard,
        padding: const EdgeInsets.all(AppSpacing.lg),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            // App identity
            Row(
              children: [
                Container(
                  width: 48,
                  height: 48,
                  decoration: BoxDecoration(
                    color: AppColors.surfaceElevated,
                    borderRadius: BorderRadius.circular(AppRadius.md),
                  ),
                  alignment: Alignment.center,
                  child: Text(
                    _initials(entry.appName),
                    style: AppTypography.titleMedium.copyWith(
                      color: AppColors.accent,
                    ),
                  ),
                ),
                const SizedBox(width: AppSpacing.sm),
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(
                        entry.appName,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: AppTypography.titleMedium,
                      ),
                      const SizedBox(height: AppSpacing.xxs),
                      Text(
                        entry.weeklyUsageLabel,
                        style: AppTypography.bodySmall.copyWith(
                          color: AppColors.textSecondary,
                        ),
                      ),
                    ],
                  ),
                ),
              ],
            ),
            const SizedBox(height: AppSpacing.md),

            // MIRI-CTX-04i: User App-Readability Toggle
            //
            // UX-PRIV-02 - HIDDEN while screen context is off.
            //
            // This switch says "Let MIRI read titles" on the same build whose
            // Buddy tab says MIRI does not read the screen. Both were true -
            // onWindowSignal() returns at its first gate while
            // contentAwarenessEnabled is false, so flipping this changed
            // nothing - but a student reading both surfaces can only conclude
            // one of them is lying. It also persisted a per-app read
            // permission (content_packages) that the consent form does not
            // cover.
            //
            // Same one-line guard the Buddy tab card already uses. The whole
            // control returns intact for any future build that does disclose
            // title reading; nothing here is deleted.
            // MIRI-UX-15 - no separate switch: choosing "It depends" is the
            // consent (see MiriAppClass.description), so the title-reading
            // set follows the choice automatically.
            if (_kShowPerAppReadSwitch)
              Container(
                padding: const EdgeInsets.symmetric(
                  horizontal: AppSpacing.md,
                  vertical: 6,
                ),
                decoration: BoxDecoration(
                  color: AppColors.surfaceElevated,
                  borderRadius: BorderRadius.circular(AppRadius.lg),
                ),
                child: Row(
                  children: [
                    const Expanded(
                      child: Text(
                        'Let MIRI read titles',
                        style: AppTypography.labelMedium,
                      ),
                    ),
                    Switch(
                      value: isReadable,
                      onChanged: onReadableToggle,
                      activeThumbColor: AppColors.accent,
                    ),
                  ],
                ),
              ),

            const SizedBox(height: AppSpacing.lg),
            Text(
              'When you open this, you\u2019re usually\u2026',
              style: AppTypography.bodyMedium.copyWith(
                color: AppColors.textSecondary,
              ),
            ),
            const SizedBox(height: AppSpacing.md),

            // GRAY-02 - one control per MiriAppClass, and nothing else.
            //
            // A hardcoded "It depends" button used to sit BELOW this loop
            // (B18). Its subtitle promised "let each focus session decide"
            // but its onTap was onChoose(null), which routes to
            // _assignments.remove(pkg) - it assigned nothing at all, so the
            // app fell through to its heuristic category and a dual-use app
            // like YouTube read as Distracted. It was also byte-identical in
            // behaviour to the "Skip app" footer button. MiriAppClass.flexible
            // now carries that intent and actually implements it, so the dead
            // control is gone and Skip app remains the way to skip.
            for (final cls in MiriAppClass.values) ...[
              _ChoiceButton(
                cls: cls,
                isSelected: selected == cls,
                isSuggested: entry.suggested == cls && selected == null,
                onTap: () => onChoose(cls),
              ),
              const SizedBox(height: AppSpacing.sm),
            ],
          ],
        ),
      ),
    );
  }

  static String _initials(String name) {
    final trimmed = name.trim();
    if (trimmed.isEmpty) return '?';
    final parts = trimmed.split(RegExp(r'\s+'));
    String firstLetter(String s) => s.isEmpty ? '' : s.substring(0, 1);
    if (parts.length == 1) {
      return firstLetter(parts.first).toUpperCase();
    }
    return (firstLetter(parts[0]) + firstLetter(parts[1])).toUpperCase();
  }
}

// -----------------------------------------------------------------------------
// _ChoiceButton (B19 FIX: Flexible label + maxLines/ellipsis to prevent overflow)
// -----------------------------------------------------------------------------

class _ChoiceButton extends StatelessWidget {
  const _ChoiceButton({
    required this.cls,
    required this.isSelected,
    required this.isSuggested,
    required this.onTap,
  });

  final MiriAppClass cls;
  final bool isSelected;
  final bool isSuggested;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    // MIRI-UX-18 - same tile as the setup questions.
    return MiriChoiceTile(
      label: cls.label,
      description: cls.description,
      emoji: cls.emoji,
      selected: isSelected,
      onTap: onTap,
      badge: isSuggested ? 'MIRI\u2019s guess' : null,
    );
  }
}

class _ProgressBar extends StatelessWidget {
  const _ProgressBar({required this.value});
  final double value;

  @override
  Widget build(BuildContext context) {
    return ClipRRect(
      borderRadius: BorderRadius.circular(AppRadius.pill),
      child: LinearProgressIndicator(
        value: value.clamp(0.0, 1.0),
        minHeight: 6,
        backgroundColor: AppColors.surfaceElevated,
        valueColor: const AlwaysStoppedAnimation<Color>(AppColors.accent),
      ),
    );
  }
}

class _CenteredMessage extends StatelessWidget {
  const _CenteredMessage({
    required this.mascotMood,
    required this.headline,
    required this.body,
    this.primaryLabel,
    this.onPrimary,
    this.showSpinner = false,
  });

  final BuddyMood mascotMood;
  final String headline;
  final String body;
  final String? primaryLabel;
  final VoidCallback? onPrimary;
  final bool showSpinner;

  @override
  Widget build(BuildContext context) {
    return Center(
      child: Padding(
        padding: const EdgeInsets.all(AppSpacing.xl),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            BuddyAvatar(mood: mascotMood, size: 72),
            const SizedBox(height: AppSpacing.lg),
            Text(
              headline,
              textAlign: TextAlign.center,
              style: AppTypography.titleLarge,
            ),
            const SizedBox(height: AppSpacing.xs),
            Text(
              body,
              textAlign: TextAlign.center,
              style: AppTypography.bodyMedium.copyWith(
                color: AppColors.textSecondary,
              ),
            ),
            if (showSpinner) ...[
              const SizedBox(height: AppSpacing.lg),
              const SizedBox(
                width: 22,
                height: 22,
                child: CircularProgressIndicator(strokeWidth: 2),
              ),
            ],
            if (primaryLabel != null) ...[
              const SizedBox(height: AppSpacing.lg),
              FilledButton(onPressed: onPrimary, child: Text(primaryLabel!)),
            ],
          ],
        ),
      ),
    );
  }
}

/// MIRI-UX-15 - the per-app "Let MIRI read titles" switch is replaced by the
/// "It depends" choice itself (AppInventoryService.syncTitleReading).
const bool _kShowPerAppReadSwitch = false;
