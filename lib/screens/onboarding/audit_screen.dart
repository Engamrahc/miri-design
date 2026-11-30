import 'package:animations/animations.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import '../../core/theme/app_theme.dart';
import '../../core/widgets/miri_choice_tile.dart'; // MIRI-UX-18
import '../../core/widgets/buddy_avatar.dart';
import '../../models/user_model.dart';

// -----------------------------------------------------------------------------
// Question Category
// -----------------------------------------------------------------------------

enum _QuestionCategory {
  timePreferences('Time Preferences', 'When and how do you naturally work?'),
  focusDistraction(
    'Focus & Distraction',
    'How well do you protect your attention?',
  ),
  recoveryPhysical('Recovery & Body', 'How do you rest and move?'),
  goalsContext('Goals & Context', 'What are you working toward?');

  const _QuestionCategory(this.label, this.subtitle);
  final String label;
  final String subtitle;
}

// -----------------------------------------------------------------------------
// Audit Question Model
//
// FIX (Task 2): Removed the uninitialized `final String lowLabel` and
// `final String highLabel` fields that caused the compile-time error:
//   "All final variables must be initialized, but 'highLabel' and 'lowLabel'
//    aren't."
//
// These fields were declared in the class body but never assigned in any
// constructor (const or otherwise), making compilation impossible.
// They were also unused by any widget - all Likert-style questions now use
// the descriptive _ChipOption list, so the fields are simply removed.
// -----------------------------------------------------------------------------

class _AuditQuestion {
  const _AuditQuestion({
    required this.id,
    required this.question,
    required this.subtitle,
    required this.category,
    required this.isCategorical,
    this.categoricalOptions = const [],
    this.chipOptions = const [],
  });

  final String id;
  final String question;
  final String subtitle;
  final _QuestionCategory category;
  final bool isCategorical;
  // lowLabel / highLabel REMOVED - they were never initialised and are unused.
  final List<_CategoricalOption> categoricalOptions;
  final List<_ChipOption> chipOptions;
}

class _CategoricalOption {
  const _CategoricalOption({
    required this.value,
    required this.label,
    required this.description,
    this.emoji = '',
  });

  final String value;
  final String label;
  final String description;
  final String emoji;
}

class _ChipOption {
  const _ChipOption({
    required this.value,
    required this.label,
    this.emoji = '',
  });

  final int value;
  final String label;
  final String emoji;
}

// -----------------------------------------------------------------------------
// Questions Definition
// -----------------------------------------------------------------------------

/// MIRI-UX-06 - why each question is asked, in one line, and what MIRI does
/// with the answer. Sources are in the defense pack (Profile basis table).
const Map<String, String> _kWhyWeAsk = {
  'q1':
      'Why we ask: natural wake time is a core item of chronotype '
      'questionnaires. With the next question it sets your Gold Hours.',
  'q2':
      'Why we ask: evening alertness is where morning and evening types differ '
      'most. With the last question it sets your Gold Hours.',
  'q3':
      'Why we ask: your focus stamina today. Saved as your starting baseline '
      'to compare with the Deep Work runs MIRI measures later.',
  'q4':
      'Why we ask: how you respond to notifications is a known focus breaker. '
      'Saved as your starting baseline.',
  'q5':
      'Why we ask: unlocks without a reason are a common sign of habitual '
      'checking. Saved as your starting baseline.',
  'q6':
      'Why we ask: rest affects next-day attention. Saved as context for '
      'your patterns.',
  'q7':
      'Why we ask: regular activity is linked to better attention in '
      'students. Saved as context for your patterns.',
  'q8':
      'Why we ask: tells MIRI what kind of work your focus blocks mostly are.',
  'q9':
      'Why we ask: purposeful versus habit-driven social media use. Saved as '
      'your starting baseline.',
  'q10':
      'Why we ask: a clear goal makes it easier to stick to a plan. Saved as '
      'your starting baseline.',
};

const List<_AuditQuestion> _auditQuestions = [
  // -- SECTION: Time Preferences --------------------------------------------
  _AuditQuestion(
    id: 'q1',
    category: _QuestionCategory.timePreferences,
    question: 'When would you naturally wake up \u2014 if nothing forced you?',
    subtitle: 'No alarms, no obligations. Your honest rhythm.',
    isCategorical: true,
    categoricalOptions: [
      _CategoricalOption(
        value: '1',
        emoji: '\u{1F319}',
        label: 'Late morning or afternoon',
        description: 'Before noon feels too early',
      ),
      _CategoricalOption(
        value: '2',
        emoji: '\u2600\uFE0F',
        label: 'Around 9\u201310 AM',
        description: 'Mid-morning is my natural start',
      ),
      _CategoricalOption(
        value: '3',
        emoji: '\u{1F324}',
        label: 'Around 7\u20138 AM',
        description: 'Early but not extreme',
      ),
      _CategoricalOption(
        value: '4',
        emoji: '\u{1F305}',
        label: 'Around 6 AM',
        description: 'I\'m up before most people',
      ),
      _CategoricalOption(
        value: '5',
        emoji: '\u2B50',
        label: 'Before 5 AM or at dawn',
        description: 'The early hours are mine',
      ),
    ],
  ),

  _AuditQuestion(
    id: 'q2',
    category: _QuestionCategory.timePreferences,
    question: 'How alert do you feel around 10 PM on a typical evening?',
    subtitle: 'Not how you think you should feel \u2014 how you actually feel.',
    isCategorical: false,
    chipOptions: [
      _ChipOption(value: 1, emoji: '\u{1F634}', label: 'Fading fast'),
      _ChipOption(value: 2, emoji: '\u{1F971}', label: 'Winding down'),
      _ChipOption(value: 3, emoji: '\u{1F610}', label: 'Neutral'),
      _ChipOption(value: 4, emoji: '\u{1F642}', label: 'Still alert'),
      _ChipOption(value: 5, emoji: '\u26A1', label: 'Fully awake'),
    ],
  ),

  // -- SECTION: Focus & Distraction -----------------------------------------
  _AuditQuestion(
    id: 'q3',
    category: _QuestionCategory.focusDistraction,
    question:
        'The last time you had a genuinely productive session \u2014 how long did it run?',
    subtitle: 'Think of a real recent session: code, writing, studying.',
    isCategorical: true,
    categoricalOptions: [
      _CategoricalOption(
        value: '1',
        emoji: '\u26A1',
        label: 'Under 20 minutes',
        description: 'Hard to get traction before something interrupts',
      ),
      _CategoricalOption(
        value: '2',
        emoji: '\u{1F550}',
        label: '20\u201345 minutes',
        description: 'A decent block but focus fades fairly quickly',
      ),
      _CategoricalOption(
        value: '3',
        emoji: '\u{1F551}',
        label: '45\u201390 minutes',
        description: 'Solid sessions \u2014 one or two per morning',
      ),
      _CategoricalOption(
        value: '4',
        emoji: '\u{1F552}',
        label: '90 min \u2013 2 hours',
        description: 'Long uninterrupted stretches are achievable',
      ),
      _CategoricalOption(
        value: '5',
        emoji: '\u{1F525}',
        label: 'Over 2 hours',
        description: 'Deep focus locks in \u2014 time disappears',
      ),
    ],
  ),

  _AuditQuestion(
    id: 'q4',
    category: _QuestionCategory.focusDistraction,
    question:
        'You\'re 40 minutes into focused work. Your phone lights up. What actually happens?',
    subtitle: 'Be honest \u2014 this is the version nobody else sees.',
    isCategorical: true,
    categoricalOptions: [
      _CategoricalOption(
        value: '1',
        emoji: '\u{1F4F1}',
        label: 'I check it immediately',
        description: 'Then lose the thread and struggle to return',
      ),
      _CategoricalOption(
        value: '2',
        emoji: '\u{1F440}',
        label: 'I check quickly then return',
        description: 'A brief detour, but focus recovers',
      ),
      _CategoricalOption(
        value: '3',
        emoji: '\u{1F50D}',
        label: 'I glance but don\'t open it',
        description: 'I see who sent it \u2014 that\'s enough for now',
      ),
      _CategoricalOption(
        value: '4',
        emoji: '\u{1F9D8}',
        label: 'I feel the pull but ignore it',
        description: 'Aware of it \u2014 actively choosing not to check',
      ),
      _CategoricalOption(
        value: '5',
        emoji: '\u{1F6AB}',
        label: 'I don\'t notice it',
        description: 'Deep work blocks everything else out',
      ),
    ],
  ),

  _AuditQuestion(
    id: 'q5',
    category: _QuestionCategory.focusDistraction,
    question:
        'From waking up to lunch yesterday \u2014 how many times did you unlock your phone without a clear reason?',
    subtitle: 'A rough number is fine \u2014 this anchors your baseline.',
    isCategorical: true,
    categoricalOptions: [
      _CategoricalOption(
        value: '1',
        emoji: '\u{1F630}',
        label: 'Constant \u2014 too many to count',
        description: 'Phone rarely left my hand',
      ),
      _CategoricalOption(
        value: '2',
        emoji: '\u{1F62C}',
        label: '15\u201325 times',
        description: 'Frequent habit checks throughout the morning',
      ),
      _CategoricalOption(
        value: '3',
        emoji: '\u{1F642}',
        label: '5\u201315 times',
        description: 'Regular but not constant',
      ),
      _CategoricalOption(
        value: '4',
        emoji: '\u{1F60C}',
        label: '1\u20135 times',
        description: 'Mostly intentional \u2014 rare mindless grabs',
      ),
      _CategoricalOption(
        value: '5',
        emoji: '\u2705',
        label: 'Rarely or never',
        description: 'Phone stays down unless there\'s a reason',
      ),
    ],
  ),

  // -- SECTION: Recovery & Physical -----------------------------------------
  _AuditQuestion(
    id: 'q6',
    category: _QuestionCategory.recoveryPhysical,
    question: 'How would you describe the quality of your rest and recovery?',
    subtitle:
        'Consider sleep, downtime, and your ability to genuinely recharge.',
    isCategorical: false,
    chipOptions: [
      _ChipOption(value: 1, emoji: '\u{1F629}', label: 'Chronically drained'),
      _ChipOption(value: 2, emoji: '\u{1F614}', label: 'Often tired'),
      _ChipOption(
        value: 3,
        emoji: '\u{1F610}',
        label: 'Mixed \u2014 some good days',
      ),
      _ChipOption(value: 4, emoji: '\u{1F60A}', label: 'Usually restored'),
      _ChipOption(value: 5, emoji: '\u2728', label: 'Consistently rested'),
    ],
  ),

  _AuditQuestion(
    id: 'q7',
    category: _QuestionCategory.recoveryPhysical,
    question: 'How consistently do you engage in deliberate physical activity?',
    subtitle:
        'Any intentional movement counts \u2014 walking, training, sport.',
    isCategorical: false,
    chipOptions: [
      _ChipOption(value: 1, emoji: '\u{1F6CB}', label: 'Rarely or never'),
      _ChipOption(value: 2, emoji: '\u{1F6B6}', label: 'Once or twice a week'),
      _ChipOption(value: 3, emoji: '\u{1F3C3}', label: '3\u20134 times a week'),
      _ChipOption(value: 4, emoji: '\u{1F4AA}', label: 'Most days'),
      _ChipOption(value: 5, emoji: '\u{1F525}', label: 'Every day'),
    ],
  ),

  // -- SECTION: Goals & Context ---------------------------------------------
  _AuditQuestion(
    id: 'q8',
    category: _QuestionCategory.goalsContext,
    question: 'Which best describes your primary domain of focus?',
    subtitle: 'This shapes how MIRI frames your intention-action patterns.',
    isCategorical: true,
    categoricalOptions: [
      _CategoricalOption(
        value: 'deepWork',
        emoji: '\u{1F4BB}',
        label: 'Deep Work',
        description: 'Coding, writing, research, analytical work',
      ),
      _CategoricalOption(
        value: 'creative',
        emoji: '\u{1F3A8}',
        label: 'Creative Output',
        description: 'Design, art, music, content creation',
      ),
      _CategoricalOption(
        value: 'learning',
        emoji: '\u{1F4DA}',
        label: 'Learning & Study',
        description: 'Academic study, courses, skill acquisition',
      ),
      _CategoricalOption(
        value: 'physical',
        emoji: '\u{1F3CB}',
        label: 'Physical Performance',
        description: 'Training, athletics, health optimisation',
      ),
      _CategoricalOption(
        value: 'relational',
        emoji: '\u{1F91D}',
        label: 'Relationships',
        description: 'Leadership, community, family, social impact',
      ),
    ],
  ),

  _AuditQuestion(
    id: 'q9',
    category: _QuestionCategory.goalsContext,
    question:
        'Think of the last three times you opened Instagram, TikTok, X, or a similar app. Why?',
    subtitle: 'Pattern recognition \u2014 there\'s no single perfect answer.',
    isCategorical: true,
    categoricalOptions: [
      _CategoricalOption(
        value: '1',
        emoji: '\u{1F300}',
        label: 'I was just scrolling',
        description: 'Don\'t remember opening them \u2014 I was already there',
      ),
      _CategoricalOption(
        value: '2',
        emoji: '\u{1F971}',
        label: 'Bored \u2014 easiest thing to hand',
        description: 'Low friction habit fill',
      ),
      _CategoricalOption(
        value: '3',
        emoji: '\u2696\uFE0F',
        label: 'A mix of both',
        description: 'Sometimes intentional, sometimes not',
      ),
      _CategoricalOption(
        value: '4',
        emoji: '\u{1F3AF}',
        label: 'Specific thing to check',
        description: 'A DM, a notification, or a post I wanted to see',
      ),
      _CategoricalOption(
        value: '5',
        emoji: '\u2705',
        label: 'Clear purpose every time',
        description: 'In, done, out \u2014 no aimless browsing',
      ),
    ],
  ),

  _AuditQuestion(
    id: 'q10',
    category: _QuestionCategory.goalsContext,
    question:
        'If someone asked "What are you working toward this year?" \u2014 what would you say?',
    subtitle: 'There\'s no wrong answer here \u2014 only a real one.',
    isCategorical: true,
    categoricalOptions: [
      _CategoricalOption(
        value: '1',
        emoji: '\u{1FAE5}',
        label: 'I\'d change the subject',
        description: 'Genuinely don\'t know \u2014 and that\'s uncomfortable',
      ),
      _CategoricalOption(
        value: '2',
        emoji: '\u{1F32B}',
        label: 'Vague feeling',
        description: 'I have a sense of direction but couldn\'t say it clearly',
      ),
      _CategoricalOption(
        value: '3',
        emoji: '\u{1F5FA}',
        label: 'General direction',
        description: 'I have a goal but it shifts month to month',
      ),
      _CategoricalOption(
        value: '4',
        emoji: '\u{1F9ED}',
        label: 'Clear goal, unmapped path',
        description: 'I know what I\'m after \u2014 the how is still forming',
      ),
      _CategoricalOption(
        value: '5',
        emoji: '\u{1F3AF}',
        label: 'One sentence, right now',
        description:
            'Precise, compelling \u2014 I could say it without hesitating',
      ),
    ],
  ),
];

// -----------------------------------------------------------------------------
// Section grouping helper
// -----------------------------------------------------------------------------

bool _isFirstInCategory(int index) {
  if (index == 0) return true;
  return _auditQuestions[index].category != _auditQuestions[index - 1].category;
}

// -----------------------------------------------------------------------------
// Audit State
// -----------------------------------------------------------------------------

class _AuditState {
  const _AuditState({
    this.currentIndex = 0,
    this.answers = const {},
    this.isSubmitting = false,
    this.isForward = true,
  });

  final int currentIndex;
  final Map<String, dynamic> answers;
  final bool isSubmitting;
  final bool isForward;

  bool get isComplete => answers.length == _auditQuestions.length;

  bool hasAnswer(String questionId) => answers.containsKey(questionId);

  dynamic answerFor(String questionId) => answers[questionId];

  _AuditState copyWith({
    int? currentIndex,
    Map<String, dynamic>? answers,
    bool? isSubmitting,
    bool? isForward,
  }) => _AuditState(
    currentIndex: currentIndex ?? this.currentIndex,
    answers: answers ?? this.answers,
    isSubmitting: isSubmitting ?? this.isSubmitting,
    isForward: isForward ?? this.isForward,
  );
}

// -----------------------------------------------------------------------------
// Audit Notifier
// -----------------------------------------------------------------------------

class _AuditNotifier extends StateNotifier<_AuditState> {
  _AuditNotifier() : super(const _AuditState());

  void setAnswer(String questionId, dynamic value) {
    final updated = Map<String, dynamic>.from(state.answers);
    updated[questionId] = value;
    state = state.copyWith(answers: updated);
  }

  void goNext() {
    if (state.currentIndex < _auditQuestions.length - 1) {
      state = state.copyWith(
        currentIndex: state.currentIndex + 1,
        isForward: true,
      );
    }
  }

  void goPrevious() {
    if (state.currentIndex > 0) {
      state = state.copyWith(
        currentIndex: state.currentIndex - 1,
        isForward: false,
      );
    }
  }

  void setSubmitting(bool value) => state = state.copyWith(isSubmitting: value);

  AuditResults buildAuditResults() {
    final a = state.answers;

    int toInt(String key, {int fallback = 3}) {
      final raw = a[key];
      if (raw is int) return raw;
      if (raw is String) return int.tryParse(raw) ?? fallback;
      return fallback;
    }

    return AuditResults(
      q1MorningPreference: toInt('q1'),
      q2EveningAlertness: toInt('q2'),
      q3DeepWorkCapacity: toInt('q3'),
      q4DistractionResilience: toInt('q4'),
      q5PhoneCheckFrequency: toInt('q5'),
      q6RecoveryQuality: toInt('q6'),
      q7PhysicalConsistency: toInt('q7'),
      q8PrimaryFocus: PrimaryFocus.values.firstWhere(
        (e) => e.name == (a['q8'] as String?),
        orElse: () => PrimaryFocus.deepWork,
      ),
      q9SocialMediaIntentionality: toInt('q9'),
      q10GoalClarity: toInt('q10'),
      completedAt: DateTime.now(),
    );
  }
}

final _auditProvider =
    StateNotifierProvider.autoDispose<_AuditNotifier, _AuditState>(
      (ref) => _AuditNotifier(),
    );

// -----------------------------------------------------------------------------
// AuditScreen
// -----------------------------------------------------------------------------

class AuditScreen extends ConsumerWidget {
  const AuditScreen({super.key, this.onComplete});

  final void Function(AuditResults results)? onComplete;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final auditState = ref.watch(_auditProvider);
    final notifier = ref.read(_auditProvider.notifier);
    final progress = (auditState.currentIndex + 1) / _auditQuestions.length;

    return Scaffold(
      backgroundColor: AppColors.background,
      body: SafeArea(
        child: Column(
          children: [
            _AuditHeader(
              currentStep: auditState.currentIndex + 1,
              totalSteps: _auditQuestions.length,
              progress: progress,
              canGoBack: auditState.currentIndex > 0,
              onBack: notifier.goPrevious,
            ),
            Expanded(
              child: PageTransitionSwitcher(
                duration: const Duration(milliseconds: 380),
                reverse: !auditState.isForward,
                transitionBuilder: (child, animation, secondaryAnimation) =>
                    SharedAxisTransition(
                      animation: animation,
                      secondaryAnimation: secondaryAnimation,
                      transitionType: SharedAxisTransitionType.horizontal,
                      child: child,
                    ),
                child: _QuestionPage(
                  key: ValueKey(auditState.currentIndex),
                  question: _auditQuestions[auditState.currentIndex],
                  questionIndex: auditState.currentIndex,
                  currentAnswer: auditState.answerFor(
                    _auditQuestions[auditState.currentIndex].id,
                  ),
                  onAnswer: (value) {
                    // Selection only - navigation is owned exclusively by the
                    // footer's Continue/Complete button. (The previous 300 ms
                    // "conversational auto-advance" was removed: it duplicated
                    // the footer button and made the page jump before the
                    // selection visibly registered.)
                    notifier.setAnswer(
                      _auditQuestions[auditState.currentIndex].id,
                      value,
                    );
                  },
                ),
              ),
            ),
            _AuditFooter(
              auditState: auditState,
              currentQuestion: _auditQuestions[auditState.currentIndex],
              onNext: () {
                final isLast =
                    auditState.currentIndex == _auditQuestions.length - 1;
                if (isLast) {
                  final results = notifier.buildAuditResults();
                  onComplete?.call(results);
                } else {
                  notifier.goNext();
                }
              },
            ),
          ],
        ),
      ),
    );
  }
}

// -----------------------------------------------------------------------------
// Header
// -----------------------------------------------------------------------------

class _AuditHeader extends StatelessWidget {
  const _AuditHeader({
    required this.currentStep,
    required this.totalSteps,
    required this.progress,
    required this.canGoBack,
    required this.onBack,
  });

  final int currentStep;
  final int totalSteps;
  final double progress;
  final bool canGoBack;
  final VoidCallback onBack;

  @override
  Widget build(BuildContext context) {
    // Buddy warms up as the student progresses: curious -> focused -> delighted.
    final nearEnd = currentStep >= totalSteps - 1;
    final mood = nearEnd
        ? BuddyMood.happy
        : (currentStep > totalSteps / 3
              ? BuddyMood.focused
              : BuddyMood.thinking);
    final caption = nearEnd
        ? 'Almost done \u2014 thanks for sharing.'
        : 'Getting to know how you work\u2026';

    return Padding(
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
              AnimatedOpacity(
                opacity: canGoBack ? 1.0 : 0.0,
                duration: const Duration(milliseconds: 200),
                child: GestureDetector(
                  onTap: canGoBack ? onBack : null,
                  child: Container(
                    width: 40,
                    height: 40,
                    decoration: BoxDecoration(
                      color: AppColors.glassFill,
                      borderRadius: AppRadius.smBr,
                      border: Border.all(
                        color: AppColors.glassBorder,
                        width: 1,
                      ),
                    ),
                    child: const Icon(
                      Icons.arrow_back_ios_new_rounded,
                      size: 16,
                      color: AppColors.textSecondary,
                    ),
                  ),
                ),
              ),
              const SizedBox(width: AppSpacing.sm),
              BuddyAvatar(mood: mood, size: 40),
              const SizedBox(width: AppSpacing.sm),
              Expanded(
                child: Text(
                  caption,
                  style: AppTypography.bodyMedium.copyWith(
                    color: AppColors.textSecondary,
                  ),
                ),
              ),
            ],
          ),
          const SizedBox(height: AppSpacing.md),
          ClipRRect(
            borderRadius: AppRadius.pillBr,
            child: LinearProgressIndicator(
              value: progress,
              backgroundColor: AppColors.divider,
              valueColor: const AlwaysStoppedAnimation<Color>(AppColors.accent),
              minHeight: 3,
            ),
          ),
        ],
      ),
    );
  }
}

// -----------------------------------------------------------------------------
// Section Header
// -----------------------------------------------------------------------------

class _SectionHeader extends StatelessWidget {
  const _SectionHeader({required this.category});

  final _QuestionCategory category;

  static IconData _iconFor(_QuestionCategory cat) {
    switch (cat) {
      case _QuestionCategory.timePreferences:
        return Icons.wb_sunny_outlined;
      case _QuestionCategory.focusDistraction:
        return Icons.center_focus_strong_outlined;
      case _QuestionCategory.recoveryPhysical:
        return Icons.self_improvement_outlined;
      case _QuestionCategory.goalsContext:
        return Icons.flag_outlined;
    }
  }

  @override
  Widget build(BuildContext context) {
    return Container(
      padding: const EdgeInsets.symmetric(
        horizontal: AppSpacing.md,
        vertical: AppSpacing.sm,
      ),
      decoration: BoxDecoration(
        color: AppColors.accent.withValues(alpha: 0.08),
        borderRadius: AppRadius.mdBr,
        border: Border.all(color: AppColors.accent.withValues(alpha: 0.2)),
      ),
      child: Row(
        children: [
          Icon(_iconFor(category), size: 18, color: AppColors.accent),
          const SizedBox(width: AppSpacing.sm),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  category.label.toUpperCase(),
                  style: AppTypography.labelSmall.copyWith(
                    color: AppColors.accent,
                    letterSpacing: 2,
                    fontSize: 10,
                  ),
                ),
                Text(
                  category.subtitle,
                  style: AppTypography.bodySmall.copyWith(
                    color: AppColors.textSecondary,
                  ),
                ),
              ],
            ),
          ),
        ],
      ),
    );
  }
}

// -----------------------------------------------------------------------------
// Chip Input
// -----------------------------------------------------------------------------

class _ChipInput extends StatelessWidget {
  const _ChipInput({
    required this.options,
    required this.selectedValue,
    required this.onSelect,
  });

  final List<_ChipOption> options;
  final int? selectedValue;
  final void Function(int value) onSelect;

  @override
  Widget build(BuildContext context) {
    // MIRI-UX-18 - the short-answer questions use the same tile as every
    // other choice (they used to be a wrap of chips plus an echo card).
    return Column(
      children: [
        for (final opt in options)
          Padding(
            padding: const EdgeInsets.only(bottom: AppSpacing.sm),
            child: MiriChoiceTile(
              label: opt.label,
              emoji: opt.emoji,
              selected: selectedValue == opt.value,
              onTap: () => onSelect(opt.value),
            ),
          ),
      ],
    );
  }
}

// -----------------------------------------------------------------------------
// Categorical Input
// -----------------------------------------------------------------------------

class _CategoricalInput extends StatelessWidget {
  const _CategoricalInput({
    required this.options,
    required this.selectedValue,
    required this.onSelect,
  });

  final List<_CategoricalOption> options;
  final String? selectedValue;
  final void Function(String value) onSelect;

  @override
  Widget build(BuildContext context) {
    // MIRI-UX-18 - shared tile, same look as the app choices.
    return Column(
      children: [
        for (final option in options)
          Padding(
            padding: const EdgeInsets.only(bottom: AppSpacing.sm),
            child: MiriChoiceTile(
              label: option.label,
              description: option.description,
              emoji: option.emoji,
              selected: selectedValue == option.value,
              onTap: () => onSelect(option.value),
            ),
          ),
      ],
    );
  }
}

// -----------------------------------------------------------------------------
// Question Page
// -----------------------------------------------------------------------------

class _QuestionPage extends StatelessWidget {
  const _QuestionPage({
    super.key,
    required this.question,
    required this.questionIndex,
    required this.currentAnswer,
    required this.onAnswer,
  });

  final _AuditQuestion question;
  final int questionIndex;
  final dynamic currentAnswer;
  final void Function(dynamic value) onAnswer;

  @override
  Widget build(BuildContext context) {
    // OVERFLOW FIX - This page previously used a fixed Column inside a
    // Padding, which overflowed (yellow/black stripes) whenever the viewport
    // shrank: soft keyboard opening, longer question copy, or the 5-option
    // categorical page on shorter screens. A ListView lets the content
    // scroll instead of clipping. ListView children stretch to the full
    // cross-axis width by default, so the previous
    // CrossAxisAlignment.stretch layout of the option tiles is preserved
    // exactly. Bottom padding gives the last option breathing room above
    // the footer.
    return ListView(
      padding: const EdgeInsets.fromLTRB(
        AppSpacing.lg,
        AppSpacing.md,
        AppSpacing.lg,
        AppSpacing.lg,
      ),
      children: [
        if (_isFirstInCategory(questionIndex)) ...[
          _SectionHeader(category: question.category),
          const SizedBox(height: AppSpacing.md),
        ],
        Text(
          question.question,
          style: AppTypography.titleMedium.copyWith(
            color: AppColors.textPrimary,
          ),
        ),
        const SizedBox(height: AppSpacing.xs),
        Text(
          question.subtitle,
          style: AppTypography.bodySmall.copyWith(
            color: AppColors.textSecondary,
          ),
        ),
        // MIRI-UX-06 - every question says why it is asked and what it does.
        if (_kWhyWeAsk[question.id] != null) ...[
          const SizedBox(height: AppSpacing.xs),
          Row(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              const Padding(
                padding: EdgeInsets.only(top: 1),
                child: Icon(
                  Icons.info_outline_rounded,
                  size: 14,
                  color: AppColors.accent,
                ),
              ),
              const SizedBox(width: 6),
              Expanded(
                child: Text(
                  _kWhyWeAsk[question.id]!,
                  style: AppTypography.bodySmall.copyWith(
                    color: AppColors.textTertiary,
                    height: 1.35,
                  ),
                ),
              ),
            ],
          ),
        ],
        const SizedBox(height: AppSpacing.md),
        if (question.isCategorical)
          _CategoricalInput(
            options: question.categoricalOptions,
            selectedValue: currentAnswer as String?,
            onSelect: (v) => onAnswer(v),
          )
        else
          _ChipInput(
            options: question.chipOptions,
            selectedValue: currentAnswer is int ? currentAnswer as int : null,
            onSelect: (v) => onAnswer(v),
          ),
      ],
    );
  }
}

// -----------------------------------------------------------------------------
// Footer / Navigation
// -----------------------------------------------------------------------------

class _AuditFooter extends StatelessWidget {
  const _AuditFooter({
    required this.auditState,
    required this.currentQuestion,
    required this.onNext,
  });

  final _AuditState auditState;
  final _AuditQuestion currentQuestion;
  final VoidCallback onNext;

  bool get _hasCurrentAnswer => auditState.hasAnswer(currentQuestion.id);
  bool get _isLast => auditState.currentIndex == _auditQuestions.length - 1;

  String _sectionProgress() {
    final cat = currentQuestion.category;
    final total = _auditQuestions.where((q) => q.category == cat).length;
    final answered = _auditQuestions
        .where((q) => q.category == cat)
        .where((q) => auditState.hasAnswer(q.id))
        .length;
    return '$answered / $total in ${cat.label}';
  }

  @override
  Widget build(BuildContext context) {
    return Container(
      padding: const EdgeInsets.fromLTRB(
        AppSpacing.lg,
        AppSpacing.sm,
        AppSpacing.lg,
        AppSpacing.lg,
      ),
      decoration: const BoxDecoration(
        border: Border(top: BorderSide(color: AppColors.divider, width: 1)),
      ),
      child: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          AnimatedSwitcher(
            duration: const Duration(milliseconds: 200),
            child: _hasCurrentAnswer
                ? Padding(
                    key: const ValueKey('progress'),
                    padding: const EdgeInsets.only(bottom: AppSpacing.xs),
                    child: Text(
                      _sectionProgress(),
                      style: AppTypography.bodySmall.copyWith(
                        color: AppColors.textTertiary,
                      ),
                      textAlign: TextAlign.center,
                    ),
                  )
                : Padding(
                    key: const ValueKey('hint'),
                    padding: const EdgeInsets.only(bottom: AppSpacing.xs),
                    child: Row(
                      mainAxisAlignment: MainAxisAlignment.center,
                      children: [
                        const Icon(
                          Icons.touch_app_outlined,
                          size: 13,
                          color: AppColors.textTertiary,
                        ),
                        const SizedBox(width: 5),
                        Text(
                          'Select an option to continue',
                          style: AppTypography.bodySmall.copyWith(
                            color: AppColors.textTertiary,
                          ),
                        ),
                      ],
                    ),
                  ),
          ),
          SizedBox(
            width: double.infinity,
            child: AnimatedOpacity(
              opacity: _hasCurrentAnswer ? 1.0 : 0.35,
              duration: const Duration(milliseconds: 200),
              child: ElevatedButton(
                onPressed: _hasCurrentAnswer && !auditState.isSubmitting
                    ? onNext
                    : null,
                style: ElevatedButton.styleFrom(
                  minimumSize: const Size(double.infinity, 52),
                ),
                child: auditState.isSubmitting
                    ? const SizedBox(
                        width: 20,
                        height: 20,
                        child: CircularProgressIndicator(
                          strokeWidth: 2,
                          color: AppColors.textInverse,
                        ),
                      )
                    : Row(
                        mainAxisAlignment: MainAxisAlignment.center,
                        children: [
                          Text(_isLast ? 'Complete Calibration' : 'Continue'),
                          if (!_isLast) ...[
                            const SizedBox(width: 6),
                            const Icon(Icons.arrow_forward_rounded, size: 16),
                          ] else ...[
                            const SizedBox(width: 6),
                            const Icon(Icons.check_rounded, size: 16),
                          ],
                        ],
                      ),
              ),
            ),
          ),
        ],
      ),
    );
  }
}

