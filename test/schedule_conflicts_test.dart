// test/schedule_conflicts_test.dart
//
// SCHED-FIX-01 - the 7-9 / 6-8 loophole from team testing.

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

import 'package:ecm/core/schedule_conflicts.dart';
import 'package:ecm/models/schedule_model.dart';

ScheduleBlock _b(String id, int sh, int eh, {int sm = 0, int em = 0}) =>
    ScheduleBlock(
      id: id,
      type: ScheduleBlockType.study,
      startTime: TimeOfDay(hour: sh, minute: sm),
      endTime: TimeOfDay(hour: eh, minute: em),
    );

TimeOfDay _t(int h, [int m = 0]) => TimeOfDay(hour: h, minute: m);

void main() {
  final study = _b('study', 7, 9);

  test('6-8 overlaps 7-9 (the reported loophole)', () {
    expect(conflictsFor([study], _t(6), _t(8)).map((b) => b.id), ['study']);
  });

  test('back-to-back blocks are allowed', () {
    expect(conflictsFor([study], _t(9), _t(10)), isEmpty);
    expect(conflictsFor([study], _t(6), _t(7)), isEmpty);
  });

  test('a block inside or around another one conflicts', () {
    expect(conflictsFor([study], _t(7, 30), _t(8)), hasLength(1));
    expect(conflictsFor([study], _t(6), _t(10)), hasLength(1));
  });

  test('end must be after start', () {
    expect(isValidBlockRange(_t(8), _t(8)), isFalse);
    expect(isValidBlockRange(_t(9), _t(8)), isFalse);
    expect(isValidBlockRange(_t(8), _t(9)), isTrue);
  });

  test('free time suggestion for 6-8 next to 7-9 is 6-7', () {
    final gap = largestFreeGap([study], _t(6), _t(8));
    expect(gap, isNotNull);
    expect(gap!.start, _t(6));
    expect(gap.end, _t(7));
  });

  test('no suggestion when the new block sits fully inside another', () {
    expect(largestFreeGap([study], _t(7, 15), _t(8, 45)), isNull);
  });

  test('existing overlaps are flagged for both blocks', () {
    expect(overlappingIds([study, _b('x', 6, 8), _b('y', 9, 10)]), {
      'study',
      'x',
    });
  });
}
