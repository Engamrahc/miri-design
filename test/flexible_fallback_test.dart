// MIRI-DEFENSE-B5 - Chrome studying calculus must not score as Distracted
// just because content reading is off. Device log 2026-11-29: raw[1]
// (whitelisted seconds) stayed 0.0 for a full Chrome study window.
import 'package:flutter_test/flutter_test.dart';
import 'package:ecm/services/ml_service.dart';

const chrome = 'com.android.chrome';
const youtube = 'com.google.android.youtube';

bool decide(
  String pkg, {
  Set<String> flexible = const {},
  Set<String> autoFlexible = const {chrome, youtube},
  Set<String> whitelist = const {},
  bool sessionActive = false,
  Set<String> sessionPicks = const {},
  Map<String, bool> verdicts = const {},
  Set<String> productive = const {chrome},
}) =>
    miriIsStudyApp(
      pkg: pkg,
      sessionActive: sessionActive,
      sessionPicks: sessionPicks,
      flexible: flexible,
      autoFlexible: autoFlexible,
      whitelist: whitelist,
      hasUsableVerdict: verdicts.containsKey,
      contentSaysOnTask: (p) => verdicts[p] ?? false,
      categoryIsProductive: productive.contains,
    );

void main() {
  test('auto Chrome, no content reading: falls back to category (study)', () {
    expect(decide(chrome), isTrue);
  });

  test('auto YouTube, no content reading: falls back to category (distraction)',
      () {
    expect(decide(youtube), isFalse);
  });

  test('auto Chrome with an entertainment verdict: distraction', () {
    expect(decide(chrome, verdicts: {chrome: false}), isFalse);
  });

  test('auto YouTube with an academic verdict: study', () {
    expect(decide(youtube, verdicts: {youtube: true}), isTrue);
  });

  test('student-chosen "It depends" still fails closed with no verdict', () {
    expect(
      decide(chrome, flexible: {chrome}, autoFlexible: const {}),
      isFalse,
    );
  });

  test('a per-session pick outranks everything', () {
    expect(
      decide(youtube,
          sessionActive: true,
          sessionPicks: {youtube},
          verdicts: {youtube: false}),
      isTrue,
    );
  });

  test('during a session, no verdict: session list decides', () {
    expect(decide(chrome, sessionActive: true), isFalse);
    expect(decide(chrome, sessionActive: true, whitelist: {chrome}), isTrue);
  });
}
