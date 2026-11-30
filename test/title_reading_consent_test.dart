// test/title_reading_consent_test.dart
//
// MIRI-UX-15 - choosing "It depends" turns title reading on for that app;
// choosing anything else takes the app out of the readable set.

import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'package:ecm/services/app_inventory_service.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  const channel = MethodChannel('com.example.ecm/accessibility');
  late Set<String> nativePackages;
  late bool awareness;
  final calls = <String>[];

  setUp(() {
    SharedPreferences.setMockInitialValues({});
    nativePackages = {'com.zhiliaoapp.musically', 'com.android.chrome'};
    awareness = false;
    calls.clear();
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(channel, (call) async {
          calls.add(call.method);
          switch (call.method) {
            case 'getContentPackages':
              return nativePackages.toList();
            case 'setContentPackages':
              nativePackages = ((call.arguments as Map)['packages'] as List)
                  .cast<String>()
                  .toSet();
              return null;
            case 'setContentAwarenessEnabled':
              awareness = (call.arguments as Map)['enabled'] as bool;
              return awareness;
          }
          return null;
        });
  });

  test('It depends apps become readable and reading switches on', () async {
    await AppInventoryService().saveAssignments({
      'com.google.android.youtube': MiriAppClass.flexible,
      'com.android.chrome': MiriAppClass.flexible,
      'com.zhiliaoapp.musically': MiriAppClass.hobby,
    });
    expect(nativePackages, {
      'com.google.android.youtube',
      'com.android.chrome',
    });
    expect(awareness, isTrue);
  });

  test(
    'no It depends app: nothing switched on, readable set trimmed',
    () async {
      await AppInventoryService().saveAssignments({
        'com.android.chrome': MiriAppClass.study,
        'com.zhiliaoapp.musically': MiriAppClass.private,
      });
      expect(nativePackages, isEmpty);
      expect(awareness, isFalse);
      expect(calls, isNot(contains('setContentAwarenessEnabled')));
    },
  );

  test('start-up sync never flips the reading switch', () async {
    await AppInventoryService().syncTitleReading({
      'com.google.android.youtube': MiriAppClass.flexible,
    });
    expect(nativePackages, contains('com.google.android.youtube'));
    expect(calls, isNot(contains('setContentAwarenessEnabled')));
  });
}
