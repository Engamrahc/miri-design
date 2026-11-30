/// Single source of truth for user-facing strings flagged in the UX audit.
/// Import this instead of hardcoding — makes the next copy pass one file.
class AppCopy {
  AppCopy._();

  // Onboarding
  static const tagline = 'Stay on track, gently.';
  static const loginSubtitle = 'Sign in to pick up where you left off.';
  static const getStarted = "Let's get started.";
  static const usageRationale =
      'MIRI checks which apps you use to tell study time from scroll time.';
  static const appInventoryTitle = 'Quick setup: label your apps';
  static const appInventorySkip = 'Skip — you can sort apps later in Settings.';

  // Sessions
  static const sessionActive = 'Focusing now';
  static const sessionComplete = "Time's up — nice work!";
  static const endSessionTitle = 'End session?';
  static const endSessionBody = 'You can always start another.';

  // Schedule
  static const blockDeep = 'Focus block';
  static const blockShallow = 'Light tasks';
  static const templateHeavy = 'Study day';
  static const templateBalanced = 'Mixed day';

  // Reflect
  static const windowsTitle = 'Your best times';
  static const peakWindow = 'Best focus time';
  static const driftWindow = 'Easy to drift';
  static const checkInCadence =
      'MIRI checks in every 10 minutes while you focus.';
  static const emptyAnalytics =
      'Nothing here yet — start a session and check back!';
  static String basedOnCheckIns(int n) => 'Based on your last $n check-ins.';

  // Buddy
  static const buddyOffline = 'Buddy is offline';
  static const buddyFallback =
      'MIRI will nudge you with notifications until you pair a Buddy.';
  static const buddyPairIntro =
      'Turn on MIRI Buddy (press the side button) and hold it near your phone.';
}
