// test/block_type_picker_test.dart
//
// UX-SCHED-01: the picker hides deepWork and relabels deep/shallow work, while
// every behaviour keyed off the enum stays exactly as before. Helpers copy
// test/miri_state_engine_test.dart and test/derive_status_productive_share_test.dart.

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

import 'package:ecm/models/alignment_record.dart';
import 'package:ecm/models/schedule_model.dart';

ScheduleBlock _block(ScheduleBlockType type) => ScheduleBlock(
  id: 'blk-test',
  type: type,
  startTime: const TimeOfDay(hour: 9, minute: 0),
  endTime: const TimeOfDay(hour: 11, minute: 0),
);

void main() {
  group('picker list', () {
    test('deepWork is hidden; Study first, Light tasks second', () {
      expect(kPickableBlockTypes.contains(ScheduleBlockType.deepWork), isFalse);
      expect(kPickableBlockTypes.first, ScheduleBlockType.study);
      expect(kPickableBlockTypes[1], ScheduleBlockType.shallowWork);
    });

    test('every other type is offered exactly once', () {
      expect(kPickableBlockTypes.toSet().length, kPickableBlockTypes.length);
      expect(
        kPickableBlockTypes.length,
        ScheduleBlockType.values.length - 1,
      );
    });

    test('no two picker entries share a label', () {
      final labels = kPickableBlockTypes.map((t) => t.label).toList();
      expect(labels.toSet().length, labels.length);
    });
  });

  group('labels students see', () {
    test('existing deepWork blocks read "Study"', () {
      expect(ScheduleBlockType.deepWork.label, 'Study');
      expect(_block(ScheduleBlockType.deepWork).displayLabel, 'Study');
    });

    test('shallowWork reads "Light tasks"', () {
      expect(ScheduleBlockType.shallowWork.label, 'Light tasks');
    });
  });

  group('gating unchanged for existing data', () {
    test('high-cognitive set is still exactly deepWork, study, creative', () {
      final highCog = ScheduleBlockType.values
          .where((t) => t.isHighCognitive)
          .toSet();
      expect(highCog, {
        ScheduleBlockType.deepWork,
        ScheduleBlockType.study,
        ScheduleBlockType.creative,
      });
    });

    test('a stored "deepWork" block still parses as deepWork', () {
      final b = ScheduleBlock.fromMap({
        'id': 'x',
        'type': 'deepWork',
        'startHour': 9,
        'startMinute': 0,
        'endHour': 11,
        'endMinute': 0,
      });
      expect(b.type, ScheduleBlockType.deepWork);
      expect(b.type.isHighCognitive, isTrue);
      expect(b.toMap()['type'], 'deepWork');
    });

    test('Light tasks: DOCUMENTS current audit behaviour (35 min social '
        '-> misaligned, which AlignmentService nudges on)', () {
      final u = UsageStats(
        timestamp: DateTime(2026, 9, 21, 10),
        totalScreenMinutes: 35,
        topApps: const [],
        category: UsageCategory.social,
        categoryBreakdownSeconds: const {UsageCategory.social: 35 * 60},
      );
      expect(
        AlignmentRecord.deriveStatus(
          usage: u,
          scheduledBlock: _block(ScheduleBlockType.shallowWork),
        ),
        AlignmentStatus.misaligned,
      );
    });
  });
}
