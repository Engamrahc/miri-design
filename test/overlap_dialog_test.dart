// test/overlap_dialog_test.dart
//
// SCHED-FIX-02 - the "Heyy! This block overlaps." pop-up.

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

import 'package:ecm/core/schedule_conflicts.dart';
import 'package:ecm/core/widgets/overlap_dialog.dart';
import 'package:ecm/models/schedule_model.dart';

void main() {
  testWidgets('shows the overlap and returns the chosen fix', (t) async {
    t.view.physicalSize = const Size(720, 1400);
    t.view.devicePixelRatio = 2;
    addTearDown(t.view.reset);

    const study = ScheduleBlock(
      id: 'study',
      type: ScheduleBlockType.study,
      startTime: TimeOfDay(hour: 7, minute: 0),
      endTime: TimeOfDay(hour: 9, minute: 0),
    );
    const start = TimeOfDay(hour: 6, minute: 0);
    const end = TimeOfDay(hour: 8, minute: 0);
    final conflicts = conflictsFor([study], start, end);
    final gap = largestFreeGap(conflicts, start, end);

    OverlapChoice? result;
    await t.pumpWidget(
      MaterialApp(
        home: Builder(
          builder: (ctx) => Scaffold(
            body: Center(
              child: ElevatedButton(
                onPressed: () async {
                  result = await showOverlapDialog(
                    ctx,
                    conflicts: conflicts,
                    start: start,
                    end: end,
                    gap: gap,
                  );
                },
                child: const Text('open'),
              ),
            ),
          ),
        ),
      ),
    );
    await t.tap(find.text('open'));
    await t.pump();
    await t.pump(const Duration(milliseconds: 400));

    expect(find.text('Heyy! This block overlaps.'), findsOneWidget);
    expect(find.textContaining('Use 6:00'), findsOneWidget);
    expect(find.textContaining('Replace'), findsOneWidget);
    expect(t.takeException(), isNull);

    await t.tap(find.textContaining('Use 6:00'));
    await t.pump(const Duration(milliseconds: 400));
    expect(result, OverlapChoice.useFreeTime);
    await t.pumpWidget(const SizedBox());
  });
}
