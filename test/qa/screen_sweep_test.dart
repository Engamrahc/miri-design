// test/qa/screen_sweep_test.dart
//
// MIRI-QA-01 - every screen, three phone widths, normal and large text.
// A screen passes when it renders with no overflow and no framework error.
// Screenshots: build/qa/<screen>_<width>[_large].png
//
// Run:  flutter test test/qa/screen_sweep_test.dart

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

import 'package:ecm/screens/auth/login_screen.dart';
import 'package:ecm/screens/auth/register_screen.dart';
import 'package:ecm/screens/dashboard/dashboard_screen.dart';
import 'package:ecm/screens/onboarding/app_inventory_screen.dart';
import 'package:ecm/screens/onboarding/audit_screen.dart';
import 'package:ecm/screens/onboarding/ble_pairing_screen.dart';
import 'package:ecm/screens/onboarding/usage_access_screen.dart';
import 'package:ecm/screens/onboarding/welcome_screen.dart';
import 'package:ecm/screens/tabs/analytics_tab.dart';
import 'package:ecm/screens/tabs/buddy_tab.dart';
import 'package:ecm/screens/tabs/home_dashboard_tab.dart';
import 'package:ecm/screens/tabs/schedule_tab.dart';
import 'package:ecm/screens/tabs/settings_tab.dart';
import 'package:ecm/ui/session_start_screen.dart';

import 'qa_harness.dart';

Future<void> _expandBuddy(WidgetTester t) async {
  // QW1: "How MIRI decided" is already open; tapping it would close it.
  for (final label in ['Technical details']) {
    final f = find.text(label);
    if (f.evaluate().isEmpty) continue;
    await t.ensureVisible(f.first);
    await t.tap(f.first);
    for (var i = 0; i < 6; i++) {
      await t.pump(const Duration(milliseconds: 100));
    }
  }
}

// MIRI-SCHED-02 - the custom task sheet.
Future<void> _openAddTask(WidgetTester t) async {
  await t.tap(find.text('Add task'));
  for (var i = 0; i < 8; i++) {
    await t.pump(const Duration(milliseconds: 100));
  }
}

final Map<String, (Widget, Future<void> Function(WidgetTester)?)> screens = {
  'schedule_add': (const ScheduleTab(), _openAddTask),
  'home': (const HomeDashboardTab(), null),
  'schedule': (const ScheduleTab(), null),
  'buddy': (const BuddyTab(), _expandBuddy),
  'reflect': (const AnalyticsTab(), null),
  'settings': (const SettingsTab(), null),
  'dashboard_shell': (const DashboardScreen(), null),
  'welcome': (const WelcomeScreen(), null),
  'login': (const LoginScreen(), null),
  'register': (const RegisterScreen(), null),
  'usage_access': (UsageAccessScreen(onComplete: (_) {}), null),
  'audit': (const AuditScreen(), null),
  'app_inventory': (const AppInventoryScreen(), null),
  'ble_pairing': (const BlePairingScreen(), null),
  'session_start': (const SessionStartScreen(), null),
};

void main() {
  setUpAll(qaLoadFonts);
  setUp(qaMockChannels);

  for (final entry in screens.entries.where((e) => const String.fromEnvironment('QAS').isEmpty || const String.fromEnvironment('QAS').split(',').contains(e.key))) {
    for (final width in (const String.fromEnvironment('QAW').isEmpty ? [320.0, 360.0, 412.0] : [double.parse(const String.fromEnvironment('QAW'))])) {
      for (final scale in (const String.fromEnvironment('QAW').isEmpty ? [1.0, 1.3] : [1.0])) {
        final tag = '${entry.key}_${width.toInt()}${scale > 1 ? '_large' : ''}';
        testWidgets('QA screen $tag', (tester) async {
          final overrides = await qaSeed();
          final (widget, interact) = entry.value;
          final r = await qaPump(
            tester,
            name: tag,
            child: widget,
            overrides: overrides,
            width: width,
            height: entry.key == 'buddy' ? 3600 : 1600,
            textScale: scale,
            interact: interact,
            screenshot: 'build/qa/$tag.png',
          );
          // ignore: avoid_print
          print('QA|$tag|overflows=${r.overflows.length}|errors=${r.errors.length}'
              '|${{...r.overflows, ...r.errors}.join(' ;; ')}');
          expect(r.overflows, isEmpty, reason: 'layout overflow on $tag');
          expect(r.errors, isEmpty, reason: 'framework error on $tag');
        });
      }
    }
  }
}

