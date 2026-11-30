// lib/screens/session/adhoc_session_sheet.dart
//
// MIRI - Ad-hoc "Unforeseen Task" Session
// -----------------------------------------------------------------------------
// The fast path for unplanned focus: a surprise quiz, a reviewer dump, a sudden
// deadline. The student names the task, picks a length, and starts focusing in
// a couple of taps - without walking the full SessionStartScreen wizard.
//
// HOW IT STARTS A SESSION (reuses the real contract, no duplication of intent)
//   A focus session in MIRI *is* the set of four SharedPreferences keys that
//   SessionStartScreen writes; the rest of the app (the alignment orchestrator,
//   Home, Buddy) reacts to those keys. This sheet writes the very same keys -
//   imported from session_start_screen.dart so they can never drift:
//
//     kPrefSessionActivity    = 'studying'   (keeps the ML labelling contract
//                                              identical to a quick study session)
//     kPrefWhitelistedApps    = the student's saved Study whitelist (from the
//                                              app inventory), or a sane default
//     kPrefSessionStartTime   = now
//     kPrefSessionDurationMin = the chosen length
//     kPrefSessionTask        = the free-text task name (new - see note below)
//
// TRAIN/SERVE PARITY
//   The activity stays 'studying', so the feature vector, scaler, and trained
//   model see exactly what they would for any quick study session. The task
//   name is metadata for the student, not a model input.
//
// NOTE
//   The task label is persisted under kPrefSessionTask for display. Surfacing it
//   on the active-session UI is a one-line read wherever that screen lives; this
//   sheet does not assume that wiring exists.
// -----------------------------------------------------------------------------

import 'package:flutter/material.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../../core/theme/app_theme.dart';
import '../../core/session_timer.dart'; // PILOT-TMR-04
import '../../ui/session_start_screen.dart'
    show
        kPrefSessionActivity,
        kPrefWhitelistedApps,
        kPrefSessionWhitelistedApps,
        kPrefSessionStartTime,
        kPrefSessionDurationMin;

/// New key holding the free-text label of an ad-hoc session.
const String kPrefSessionTask = 'current_session_task';

/// Activity id that an ad-hoc session adopts. Must match a real SessionStartScreen
/// activity id; 'studying' is the high-focus default that Quick Start also uses.
const String _kAdHocActivityId = 'studying';

/// Fallback whitelist when the student has no saved Study apps yet. Mirrors the
/// 'studying' activity's defaultWhitelist in session_start_screen.dart.
const List<String> _kFallbackStudyWhitelist = <String>[
  'com.google.android.apps.docs',
  'com.adobe.reader',
  'com.notion.id',
];

/// Opens the ad-hoc session sheet. Resolves to true once a session is started.
Future<bool?> showAdHocSessionSheet(BuildContext context) {
  return showModalBottomSheet<bool>(
    context: context,
    backgroundColor: Colors.transparent,
    isScrollControlled: true,
    builder: (_) => const AdHocSessionSheet(),
  );
}

class AdHocSessionSheet extends StatefulWidget {
  const AdHocSessionSheet({super.key});

  @override
  State<AdHocSessionSheet> createState() => _AdHocSessionSheetState();
}

class _AdHocSessionSheetState extends State<AdHocSessionSheet> {
  // PILOT-TMR-04: 2 min minimum (pilot feedback).
  static const List<int> _durationOptions = <int>[
    kMinSessionMinutes,
    25,
    45,
    90,
  ];

  final TextEditingController _taskController = TextEditingController();
  int _durationMinutes = 25;
  bool _starting = false;

  @override
  void dispose() {
    _taskController.dispose();
    super.dispose();
  }

  Future<void> _start() async {
    if (_starting) return;
    setState(() => _starting = true);
    try {
      final prefs = await SharedPreferences.getInstance();

      // Inherit the student's saved Study whitelist; fall back if empty.
      final existing = prefs.getStringList(kPrefWhitelistedApps) ?? const [];
      final whitelist = existing.isNotEmpty
          ? existing
          : _kFallbackStudyWhitelist;

      final task = _taskController.text.trim();

      await prefs.setString(kPrefSessionActivity, _kAdHocActivityId);
      // C4 (Option B) - write to the SESSION key. The previous version
      // wrote kPrefWhitelistedApps back, which stamped the hardcoded
      // fallback list into the student's PERMANENT whitelist whenever it
      // was empty.
      await prefs.setStringList(kPrefSessionWhitelistedApps, whitelist);
      await prefs.setInt(
        kPrefSessionStartTime,
        DateTime.now().millisecondsSinceEpoch,
      );
      await prefs.setInt(kPrefSessionDurationMin, _durationMinutes);
      await prefs.setString(
        kPrefSessionTimerMode,
        SessionTimerMode.countdown.prefValue,
      );
      await prefs.setString(
        kPrefSessionTask,
        task.isEmpty ? 'Unplanned focus' : task,
      );

      if (mounted) Navigator.of(context).pop(true);
    } finally {
      if (mounted) setState(() => _starting = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    // Lift the sheet above the keyboard.
    final bottomInset = MediaQuery.of(context).viewInsets.bottom;

    return Padding(
      padding: EdgeInsets.only(bottom: bottomInset),
      child: Container(
        decoration: const BoxDecoration(
          color: AppColors.surface,
          borderRadius: BorderRadius.vertical(
            top: Radius.circular(AppRadius.xxl),
          ),
        ),
        padding: const EdgeInsets.fromLTRB(
          AppSpacing.lg,
          AppSpacing.sm,
          AppSpacing.lg,
          AppSpacing.lg,
        ),
        child: SafeArea(
          top: false,
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              // Drag handle
              Center(
                child: Container(
                  width: 36,
                  height: 4,
                  margin: const EdgeInsets.only(bottom: AppSpacing.md),
                  decoration: BoxDecoration(
                    color: AppColors.divider,
                    borderRadius: BorderRadius.circular(AppRadius.pill),
                  ),
                ),
              ),

              const Row(
                children: [
                  Icon(Icons.bolt_rounded, color: AppColors.accent, size: 22),
                  SizedBox(width: AppSpacing.xs),
                  Text('Something came up?', style: AppTypography.titleLarge),
                ],
              ),
              const SizedBox(height: AppSpacing.xxs),
              Text(
                'Name it and start now.',
                style: AppTypography.bodyMedium.copyWith(
                  color: AppColors.textSecondary,
                ),
              ),
              const SizedBox(height: AppSpacing.lg),

              // Task name
              TextField(
                controller: _taskController,
                autofocus: true,
                textInputAction: TextInputAction.done,
                onSubmitted: (_) => _start(),
                style: AppTypography.bodyLarge,
                cursorColor: AppColors.accent,
                decoration: InputDecoration(
                  hintText: 'e.g. Surprise quiz \u00B7 Calc midterm',
                  hintStyle: AppTypography.bodyLarge.copyWith(
                    color: AppColors.textTertiary,
                  ),
                  filled: true,
                  fillColor: AppColors.surfaceDim,
                  contentPadding: const EdgeInsets.symmetric(
                    horizontal: AppSpacing.md,
                    vertical: AppSpacing.md,
                  ),
                  enabledBorder: OutlineInputBorder(
                    borderRadius: BorderRadius.circular(AppRadius.lg),
                    borderSide: const BorderSide(color: AppColors.divider),
                  ),
                  focusedBorder: OutlineInputBorder(
                    borderRadius: BorderRadius.circular(AppRadius.lg),
                    borderSide: const BorderSide(
                      color: AppColors.accent,
                      width: 1.5,
                    ),
                  ),
                ),
              ),
              const SizedBox(height: AppSpacing.lg),

              // Duration
              Text(
                'How long?',
                style: AppTypography.labelMedium.copyWith(
                  color: AppColors.textSecondary,
                ),
              ),
              const SizedBox(height: AppSpacing.sm),
              Row(
                children: [
                  for (final mins in _durationOptions) ...[
                    Expanded(
                      child: _DurationChip(
                        minutes: mins,
                        selected: _durationMinutes == mins,
                        onTap: () => setState(() => _durationMinutes = mins),
                      ),
                    ),
                    if (mins != _durationOptions.last)
                      const SizedBox(width: AppSpacing.xs),
                  ],
                ],
              ),
              if (_durationMinutes < kModelWarmupMinutes) ...[
                const SizedBox(height: AppSpacing.xs),
                Text(
                  'MIRI needs about 3 min to read you.',
                  style: AppTypography.bodySmall.copyWith(
                    color: AppColors.textSecondary,
                  ),
                ),
              ],
              const SizedBox(height: AppSpacing.lg),

              FilledButton(
                onPressed: _starting ? null : _start,
                style: FilledButton.styleFrom(
                  minimumSize: const Size(double.infinity, 52),
                ),
                child: _starting
                    ? const SizedBox(
                        width: 20,
                        height: 20,
                        child: CircularProgressIndicator(
                          strokeWidth: 2,
                          color: AppColors.textInverse,
                        ),
                      )
                    : const Text('Start focusing'),
              ),
            ],
          ),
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
    return Material(
      color: Colors.transparent,
      child: InkWell(
        onTap: onTap,
        borderRadius: BorderRadius.circular(AppRadius.lg),
        child: AnimatedContainer(
          duration: const Duration(milliseconds: 140),
          padding: const EdgeInsets.symmetric(vertical: AppSpacing.sm),
          alignment: Alignment.center,
          decoration: BoxDecoration(
            color: selected ? AppColors.accentGlow : AppColors.surfaceDim,
            borderRadius: BorderRadius.circular(AppRadius.lg),
            border: Border.all(
              color: selected ? AppColors.accent : AppColors.divider,
              width: selected ? 1.5 : 1,
            ),
          ),
          child: Text(
            '$minutes',
            style: AppTypography.titleMedium.copyWith(
              color: selected ? AppColors.accent : AppColors.textPrimary,
            ),
          ),
        ),
      ),
    );
  }
}
