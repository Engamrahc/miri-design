// lib/services/dual_purpose_apps.dart
//
// MIRI-DEFENSE-B1 - apps whose package name says nothing about intent.
//
// Chrome and YouTube are used for a calculus lecture and for a browser game
// with exactly the same package name, so "Study" or "Entertainment" is wrong
// for them half the time. Until the student makes an explicit choice in the
// app inventory, MIRI treats these as "It depends" (MiriAppClass.flexible):
// each window's seconds are attributed to study ONLY when the on-device
// content verdict says the visible title/host is academic or reference.
// Otherwise they count as distraction (fail closed).
//
// An explicit assignment (Study / Hobby / Entertainment / Private / It
// depends) always wins over this default, and a per-session pick at session
// start outranks both (MLService.isStudyApp precedence).
//
// TikTok is deliberately NOT here: its default is Entertainment, and the
// student can still opt it into "It depends", where the short-form rule in
// ContentFallback applies.

const Set<String> kDualPurposePackages = <String>{
  'com.android.chrome',
  'com.google.android.youtube',
};
