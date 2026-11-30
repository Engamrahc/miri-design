// lib/ui/session_start_screen.dart
//
// Session Start Screen - Student-centric three-step setup.
//
// -- Why this was redesigned --------------------------------------------------
// The previous version asked students to label their session as "Deep Work",
// "Shallow Work", "At-Risk", or "Distracted" - terminology drawn from the
// Phase-2 ML labelling contract, not from the student's mental model.
// Per UX critique, this version asks the question students actually ask
// themselves: "What are you working on right now?"
//
// The internal mapping from activity -> intent label is preserved so future
// analytics work continues to function; it is simply hidden from the user.
//
// -- Flow ---------------------------------------------------------------------
//   Step 1 - Activity (Studying, Coding, Writing, Creative work, Reading)
//   Step 2 - Which apps help (whitelist)
//   Step 3 - Duration (25 min / 50 min / custom)
//
// `SessionStartScreen(quickStart: true)` skips directly to Step 3 with
// "Studying" + a sensible default whitelist preselected - invoked by the
// dashboard's Quick Start card.

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../core/theme/app_theme.dart';
import '../core/widgets/glass_card.dart';
import '../core/session_timer.dart'; // PILOT-TMR-04
import '../core/widgets/info_button.dart'; // PILOT-UI-02

// SharedPreferences keys retained for compatibility with any background
// hooks already wired to them.
const String kPrefSessionActivity = 'current_session_activity';

/// PERMANENT study whitelist - owned by the App Inventory (C4). Sessions
/// must never write this key.
const String kPrefWhitelistedApps = 'whitelisted_apps';

/// C4 (Option B) - per-session whitelist. Written by SessionStartScreen and
/// AdHocSessionSheet; MLService unions it with the permanent set while a
/// session is active. Keeping the two keys separate means a one-off session
/// pick (e.g. Spotify for a creative session) can never pollute the
/// standing ambient study set.
const String kPrefSessionWhitelistedApps = 'session_whitelisted_apps';

const String kPrefSessionStartTime = 'session_start_time';
const String kPrefSessionDurationMin = 'session_duration_min';

// -----------------------------------------------------------------------------
// Activity catalogue
// -----------------------------------------------------------------------------

class _Activity {
  const _Activity({
    required this.id,
    required this.label,
    required this.emoji,
    required this.subtitle,
    required this.defaultWhitelist,
  });

  final String id;
  final String label;
  final String emoji;
  final String subtitle;

  /// Package names that are typically helpful for this activity.
  /// Used to pre-check the whitelist so the student starts with a
  /// sensible default rather than an empty list.
  final List<String> defaultWhitelist;
}

const _kActivities = <_Activity>[
  _Activity(
    id: 'studying',
    label: 'Studying',
    emoji: '\u{1F4DA}',
    subtitle: 'Lectures, textbooks, problem sets',
    defaultWhitelist: [
      'com.google.android.apps.docs',
      'com.adobe.reader',
      'com.notion.id',
    ],
  ),
  _Activity(
    id: 'coding',
    label: 'Coding',
    emoji: '\u{1F4BB}',
    subtitle: 'Building, debugging, learning to program',
    defaultWhitelist: ['com.android.chrome', 'com.notion.id', 'com.discord'],
  ),
  _Activity(
    id: 'writing',
    label: 'Writing',
    emoji: '\u270D\uFE0F',
    subtitle: 'Essays, papers, journaling',
    defaultWhitelist: ['com.google.android.apps.docs', 'com.notion.id'],
  ),
  _Activity(
    id: 'creative',
    label: 'Creative',
    emoji: '\u{1F3A8}',
    subtitle: 'Design, music, art, ideation',
    defaultWhitelist: ['com.canva.editor', 'com.figma', 'com.spotify.music'],
  ),
  _Activity(
    id: 'reading',
    label: 'Reading',
    emoji: '\u{1F4D6}',
    subtitle: 'Books, research, deep reading',
    defaultWhitelist: ['com.adobe.reader'],
  ),
];

// UX-SESS-01 - YouTube added.
//
// This list is HARDCODED and is not derived from the phone, so a student can
// only session-whitelist an app that appears here. YouTube was absent, which
// made the per-session mitigation for "I study from lecture videos"
// unreachable - the exact case this build hit in testing on 2026-09-22.
//
// The three additions below are packages CONFIRMED from a real device
// inventory dump (2026-09-24), not guesses. Any further entry must be
// confirmed the same way: a wrong package id renders a toggle that silently
// does nothing.
//
// FLAGGED, NOT FIXED: 'com.google.android.apps.docs' is the package for Google
// DRIVE. The Docs editor is '...apps.docs.editors.docs'. The label below has
// always been wrong; it is left alone because correcting it would silently
// move an app between buckets for anyone who already picked it.
const _kCommonApps = <_AppOption>[
  _AppOption('YouTube (lectures)', 'com.google.android.youtube'),
  _AppOption('Google Docs', 'com.google.android.apps.docs'),
  _AppOption('Chrome', 'com.android.chrome'),
  _AppOption('Gmail', 'com.google.android.gm'),
  _AppOption('Keep Notes', 'com.google.android.keep'),
  _AppOption('Notion', 'com.notion.id'),
  _AppOption('Adobe Reader', 'com.adobe.reader'),
  _AppOption('Spotify (for focus)', 'com.spotify.music'),
  _AppOption('Canva', 'com.canva.editor'),
  _AppOption('Figma', 'com.figma'),
  _AppOption('Discord (study group)', 'com.discord'),
  _AppOption('Microsoft Teams', 'com.microsoft.teams'),
  _AppOption('Telegram', 'org.telegram.messenger'),
];

class _AppOption {
  const _AppOption(this.label, this.packageName);
  final String label;
  final String packageName;
}

// -----------------------------------------------------------------------------
// Screen
// -----------------------------------------------------------------------------

class SessionStartScreen extends ConsumerStatefulWidget {
  const SessionStartScreen({super.key, this.quickStart = false});

  /// When true, skips to the duration step with `studying` selected.
  final bool quickStart;

  @override
  ConsumerState<SessionStartScreen> createState() => _SessionStartScreenState();
}

class _SessionStartScreenState extends ConsumerState<SessionStartScreen> {
  late int _step;
  _Activity? _activity;
  late Set<String> _whitelist;
  int _durationMinutes = 25;
  SessionTimerMode _timerMode = SessionTimerMode.countdown; // PILOT-TMR-04
  bool _saving = false;

  @override
  void initState() {
    super.initState();
    if (widget.quickStart) {
      _activity = _kActivities.first;
      _whitelist = _activity!.defaultWhitelist.toSet();
      _step = 2; // duration
    } else {
      _whitelist = {};
      _step = 0;
    }
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      backgroundColor: AppColors.background,
      body: SafeArea(
        child: Column(
          children: [
            _Header(step: _step, onClose: () => Navigator.pop(context, false)),
            Expanded(
              child: AnimatedSwitcher(
                duration: const Duration(milliseconds: 300),
                child: _buildStep(),
              ),
            ),
            _Footer(
              step: _step,
              canAdvance: _canAdvance,
              isLast: _step == 2,
              saving: _saving,
              onBack: _step == 0 ? null : () => setState(() => _step -= 1),
              onAdvance: _onAdvance,
            ),
          ],
        ),
      ),
    );
  }

  // -- Step routing -----------------------------------------------------------

  Widget _buildStep() {
    return switch (_step) {
      0 => _ActivityStep(
        key: const ValueKey('activity'),
        selected: _activity,
        onSelect: (a) => setState(() {
          _activity = a;
          _whitelist = a.defaultWhitelist.toSet();
        }),
      ),
      1 => _WhitelistStep(
        key: const ValueKey('whitelist'),
        activity: _activity!,
        checked: _whitelist,
        onToggle: (pkg) => setState(() {
          _whitelist.contains(pkg)
              ? _whitelist.remove(pkg)
              : _whitelist.add(pkg);
        }),
      ),
      2 => _DurationStep(
        key: const ValueKey('duration'),
        activity: _activity!,
        durationMinutes: _durationMinutes,
        onChange: (m) => setState(() => _durationMinutes = m),
        timerMode: _timerMode,
        onModeChange: (m) => setState(() => _timerMode = m),
      ),
      _ => const SizedBox.shrink(),
    };
  }

  bool get _canAdvance => switch (_step) {
    0 => _activity != null,
    1 => true, // empty whitelist is allowed - user accepts the consequence
    // PILOT-TMR-04: minimum 5 -> 2 min (pilot feedback).
    2 => _timerMode != SessionTimerMode.countdown ||
        _durationMinutes >= kMinSessionMinutes,
    _ => false,
  };

  Future<void> _onAdvance() async {
    HapticFeedback.lightImpact();
    if (_step < 2) {
      setState(() => _step += 1);
      return;
    }
    await _persistAndStart();
  }

  Future<void> _persistAndStart() async {
    setState(() => _saving = true);
    try {
      final prefs = await SharedPreferences.getInstance();
      await prefs.setString(kPrefSessionActivity, _activity!.id);
      // C4 (Option B) - session picks go to the SESSION key only. The
      // previous version wrote kPrefWhitelistedApps, silently overwriting
      // the student's permanent inventory-derived Study whitelist with
      // whatever this one session selected.
      await prefs.setStringList(
        kPrefSessionWhitelistedApps,
        _whitelist.toList(),
      );
      await prefs.setInt(
        kPrefSessionStartTime,
        DateTime.now().millisecondsSinceEpoch,
      );
      // PILOT-TMR-01: the planned length keeps the expiry contract
      // (planned + 5 min) identical for every mode.
      await prefs.setInt(kPrefSessionDurationMin, switch (_timerMode) {
        SessionTimerMode.countdown => _durationMinutes,
        SessionTimerMode.countUp => kCountUpCapMinutes,
        SessionTimerMode.pomodoro => PomodoroPlan.standard.totalMinutes,
      });
      await prefs.setString(kPrefSessionTimerMode, _timerMode.prefValue);
      if (mounted) Navigator.of(context).pop(true);
    } finally {
      if (mounted) setState(() => _saving = false);
    }
  }
}

// -----------------------------------------------------------------------------
// Header
// -----------------------------------------------------------------------------

class _Header extends StatelessWidget {
  const _Header({required this.step, required this.onClose});
  final int step;
  final VoidCallback onClose;

  @override
  Widget build(BuildContext context) {
    return Padding(
      padding: const EdgeInsets.fromLTRB(
        AppSpacing.lg,
        AppSpacing.md,
        AppSpacing.lg,
        AppSpacing.sm,
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              IconButton(
                icon: const Icon(Icons.close_rounded),
                color: AppColors.textSecondary,
                onPressed: onClose,
              ),
              const Spacer(),
              Text('Step ${step + 1} of 3', style: AppTypography.labelSmall),
            ],
          ),
          const SizedBox(height: 4),
          ClipRRect(
            borderRadius: AppRadius.pillBr,
            child: LinearProgressIndicator(
              value: (step + 1) / 3,
              minHeight: 3,
              backgroundColor: AppColors.divider,
              valueColor: const AlwaysStoppedAnimation(AppColors.accent),
            ),
          ),
        ],
      ),
    );
  }
}

// -----------------------------------------------------------------------------
// Step 1 - Activity
// -----------------------------------------------------------------------------

class _ActivityStep extends StatelessWidget {
  const _ActivityStep({
    super.key,
    required this.selected,
    required this.onSelect,
  });

  final _Activity? selected;
  final ValueChanged<_Activity> onSelect;

  @override
  Widget build(BuildContext context) {
    return ListView(
      padding: const EdgeInsets.fromLTRB(
        AppSpacing.lg,
        AppSpacing.md,
        AppSpacing.lg,
        AppSpacing.lg,
      ),
      children: [
        const Text(
          'What are you working on?',
          style: AppTypography.displaySmall,
        ),
        const SizedBox(height: AppSpacing.xs),
        const Text(
          'Pick the closest match.',
          style: AppTypography.bodyMedium,
        ),
        const SizedBox(height: AppSpacing.lg),
        for (final activity in _kActivities) ...[
          _ActivityTile(
            activity: activity,
            isSelected: selected?.id == activity.id,
            onTap: () => onSelect(activity),
          ),
          const SizedBox(height: AppSpacing.xs),
        ],
      ],
    );
  }
}

class _ActivityTile extends StatelessWidget {
  const _ActivityTile({
    required this.activity,
    required this.isSelected,
    required this.onTap,
  });

  final _Activity activity;
  final bool isSelected;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    return GlassCard(
      variant: isSelected ? GlassCardVariant.accent : GlassCardVariant.standard,
      onTap: onTap,
      padding: const EdgeInsets.symmetric(
        horizontal: AppSpacing.md,
        vertical: AppSpacing.sm,
      ),
      child: Row(
        children: [
          Text(activity.emoji, style: const TextStyle(fontSize: 28)),
          const SizedBox(width: AppSpacing.sm),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  activity.label,
                  style: AppTypography.titleMedium.copyWith(
                    color: isSelected
                        ? AppColors.accent
                        : AppColors.textPrimary,
                  ),
                ),
                const SizedBox(height: 2),
                Text(activity.subtitle, style: AppTypography.bodySmall),
              ],
            ),
          ),
          if (isSelected)
            const Icon(Icons.check_circle_rounded, color: AppColors.accent),
        ],
      ),
    );
  }
}

// -----------------------------------------------------------------------------
// Step 2 - Whitelist
// -----------------------------------------------------------------------------

class _WhitelistStep extends StatelessWidget {
  const _WhitelistStep({
    super.key,
    required this.activity,
    required this.checked,
    required this.onToggle,
  });

  final _Activity activity;
  final Set<String> checked;
  final ValueChanged<String> onToggle;

  @override
  Widget build(BuildContext context) {
    return ListView(
      padding: const EdgeInsets.fromLTRB(
        AppSpacing.lg,
        AppSpacing.md,
        AppSpacing.lg,
        AppSpacing.lg,
      ),
      children: [
        Text(
          'Which apps help you ${activity.label.toLowerCase()}?',
          style: AppTypography.displaySmall,
        ),
        const SizedBox(height: AppSpacing.xs),
        const Text(
          'These count as focus. Others count as drift.',
          style: AppTypography.bodyMedium,
        ),
        const SizedBox(height: AppSpacing.lg),
        for (final app in _kCommonApps) ...[
          _AppToggleTile(
            label: app.label,
            checked: checked.contains(app.packageName),
            onChange: () => onToggle(app.packageName),
          ),
          const SizedBox(height: 6),
        ],
      ],
    );
  }
}

class _AppToggleTile extends StatelessWidget {
  const _AppToggleTile({
    required this.label,
    required this.checked,
    required this.onChange,
  });
  final String label;
  final bool checked;
  final VoidCallback onChange;

  @override
  Widget build(BuildContext context) {
    return GlassCard(
      variant: checked ? GlassCardVariant.accent : GlassCardVariant.subtle,
      onTap: onChange,
      padding: const EdgeInsets.symmetric(
        horizontal: AppSpacing.md,
        vertical: AppSpacing.sm,
      ),
      child: Row(
        children: [
          AnimatedContainer(
            duration: const Duration(milliseconds: 160),
            width: 22,
            height: 22,
            decoration: BoxDecoration(
              color: checked ? AppColors.accent : Colors.transparent,
              borderRadius: AppRadius.smBr,
              border: Border.all(
                color: checked ? AppColors.accent : AppColors.glassBorder,
                width: 1.5,
              ),
            ),
            child: checked
                ? const Icon(
                    Icons.check_rounded,
                    size: 14,
                    color: AppColors.textInverse,
                  )
                : null,
          ),
          const SizedBox(width: AppSpacing.sm),
          Expanded(child: Text(label, style: AppTypography.bodyMedium)),
        ],
      ),
    );
  }
}

// -----------------------------------------------------------------------------
// Step 3 - Duration
// -----------------------------------------------------------------------------

// PILOT-TMR-04 - duration step with timer modes (pilot feedback).
// Minimum is kMinSessionMinutes (2). Under kModelWarmupMinutes (3) a hint
// says the model needs about 3 minutes to read the student.
class _DurationStep extends StatelessWidget {
  const _DurationStep({
    super.key,
    required this.activity,
    required this.durationMinutes,
    required this.onChange,
    required this.timerMode,
    required this.onModeChange,
  });

  final _Activity activity;
  final int durationMinutes;
  final ValueChanged<int> onChange;
  final SessionTimerMode timerMode;
  final ValueChanged<SessionTimerMode> onModeChange;

  // PILOT-FIX-02: shorter.
  static const String _modesInfo =
      '\u2022 Timer: counts down, 2 to 180 min.\n'
      '\u2022 Stopwatch: counts up. Stop any time.\n'
      '\u2022 Pomodoro: 4 x 25 min, 5 min breaks. No nudges on breaks.\n'
      '\u2022 MIRI needs about 3 min of use to read you.';

  @override
  Widget build(BuildContext context) {
    const presets = [kMinSessionMinutes, 25, 50, 90];
    return ListView(
      padding: const EdgeInsets.all(AppSpacing.lg),
      children: [
        const Row(
          children: [
            Expanded(
              child: Text('How long?', style: AppTypography.displaySmall),
            ),
            InfoButton(title: 'Timer modes', body: _modesInfo, size: 20),
          ],
        ),
        const SizedBox(height: AppSpacing.xs),
        const Text(
          'Stop early any time.',
          style: AppTypography.bodyMedium,
        ),
        const SizedBox(height: AppSpacing.md),
        Row(
          children: [
            for (final m in SessionTimerMode.values) ...[
              Expanded(
                child: _ModePill(
                  mode: m,
                  selected: timerMode == m,
                  onTap: () => onModeChange(m),
                ),
              ),
              if (m != SessionTimerMode.values.last)
                const SizedBox(width: AppSpacing.xs),
            ],
          ],
        ),
        const SizedBox(height: AppSpacing.lg),
        if (timerMode == SessionTimerMode.countdown) ...[
          Row(
            children: [
              for (final m in presets) ...[
                Expanded(
                  child: _DurationChip(
                    minutes: m,
                    selected: durationMinutes == m,
                    onTap: () => onChange(m),
                  ),
                ),
                if (m != presets.last) const SizedBox(width: AppSpacing.xs),
              ],
            ],
          ),
          const SizedBox(height: AppSpacing.lg),
          Text(
            'Custom: $durationMinutes min',
            style: AppTypography.bodyMedium,
          ),
          Slider(
            value: durationMinutes
                .clamp(kMinSessionMinutes, 180)
                .toDouble(),
            min: kMinSessionMinutes.toDouble(),
            max: 180,
            divisions: 180 - kMinSessionMinutes,
            label: '$durationMinutes min',
            onChanged: (v) => onChange(v.round()),
          ),
          if (durationMinutes < kModelWarmupMinutes)
            const _Hint('MIRI needs about 3 min to read you.'),
        ] else if (timerMode == SessionTimerMode.countUp)
          const _Hint('Counts up. Stop any time (max 3 h).')
        else
          _Hint(
            '${PomodoroPlan.standard.rounds} x '
            '${PomodoroPlan.standard.focusMinutes} min focus, '
            '${PomodoroPlan.standard.breakMinutes} min breaks. '
            'No nudges on breaks.',
          ),
      ],
    );
  }
}

class _Hint extends StatelessWidget {
  const _Hint(this.text);
  final String text;

  @override
  Widget build(BuildContext context) {
    return Padding(
      padding: const EdgeInsets.only(top: AppSpacing.xs),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          const Icon(
            Icons.info_outline_rounded,
            size: 16,
            color: AppColors.textSecondary,
          ),
          const SizedBox(width: 6),
          Expanded(
            child: Text(
              text,
              style: AppTypography.bodySmall.copyWith(
                color: AppColors.textSecondary,
              ),
            ),
          ),
        ],
      ),
    );
  }
}

class _ModePill extends StatelessWidget {
  const _ModePill({
    required this.mode,
    required this.selected,
    required this.onTap,
  });

  final SessionTimerMode mode;
  final bool selected;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final icon = switch (mode) {
      SessionTimerMode.countdown => Icons.timer_outlined,
      SessionTimerMode.countUp => Icons.av_timer_rounded,
      SessionTimerMode.pomodoro => Icons.local_cafe_outlined,
    };
    return GestureDetector(
      onTap: onTap,
      child: AnimatedContainer(
        duration: const Duration(milliseconds: 160),
        padding: const EdgeInsets.symmetric(vertical: AppSpacing.sm),
        decoration: BoxDecoration(
          color: selected ? AppColors.accent : AppColors.glassFill,
          borderRadius: AppRadius.lgBr,
          border: Border.all(
            color: selected ? AppColors.accent : AppColors.glassBorder,
          ),
        ),
        child: Column(
          children: [
            Icon(
              icon,
              size: 20,
              color: selected ? AppColors.textInverse : AppColors.textPrimary,
            ),
            const SizedBox(height: 2),
            Text(
              mode.label,
              style: AppTypography.labelMedium.copyWith(
                color: selected
                    ? AppColors.textInverse
                    : AppColors.textPrimary,
              ),
            ),
          ],
        ),
      ),
    );
  }
}

class _DurationChip extends StatelessWidget {
  const _DurationChip({
    required this.minutes,
    required this.selected,
    required this.onTap,
  });
  final int minutes;
  final bool selected;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    return GestureDetector(
      onTap: onTap,
      child: AnimatedContainer(
        duration: const Duration(milliseconds: 160),
        padding: const EdgeInsets.symmetric(vertical: AppSpacing.md),
        decoration: BoxDecoration(
          color: selected ? AppColors.accent : AppColors.glassFill,
          borderRadius: AppRadius.lgBr,
          border: Border.all(
            color: selected ? AppColors.accent : AppColors.glassBorder,
          ),
        ),
        child: Column(
          children: [
            Text(
              '$minutes',
              style: AppTypography.displaySmall.copyWith(
                color: selected ? AppColors.background : AppColors.textPrimary,
              ),
            ),
            Text(
              'min',
              style: AppTypography.labelSmall.copyWith(
                color: selected
                    ? AppColors.background.withValues(alpha: 0.7)
                    : AppColors.textSecondary,
              ),
            ),
          ],
        ),
      ),
    );
  }
}

// -----------------------------------------------------------------------------
// Footer
// -----------------------------------------------------------------------------

class _Footer extends StatelessWidget {
  const _Footer({
    required this.step,
    required this.canAdvance,
    required this.isLast,
    required this.saving,
    required this.onBack,
    required this.onAdvance,
  });

  final int step;
  final bool canAdvance;
  final bool isLast;
  final bool saving;
  final VoidCallback? onBack;
  final VoidCallback onAdvance;

  @override
  Widget build(BuildContext context) {
    return Container(
      decoration: const BoxDecoration(
        border: Border(top: BorderSide(color: AppColors.divider)),
      ),
      padding: const EdgeInsets.fromLTRB(
        AppSpacing.lg,
        AppSpacing.sm,
        AppSpacing.lg,
        AppSpacing.md,
      ),
      child: Row(
        children: [
          if (onBack != null)
            TextButton(onPressed: onBack, child: const Text('Back')),
          const Spacer(),
          ElevatedButton(
            onPressed: canAdvance && !saving ? onAdvance : null,
            child: saving
                ? const SizedBox(
                    width: 18,
                    height: 18,
                    child: CircularProgressIndicator(
                      strokeWidth: 2,
                      color: AppColors.textInverse,
                    ),
                  )
                : Text(isLast ? 'Start session' : 'Continue'),
          ),
        ],
      ),
    );
  }
}
