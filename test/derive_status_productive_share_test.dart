// test/derive_status_productive_share_test.dart
//
// PILOT-01: heavy-use windows are scored by productive share, not by screen
// minutes alone. Construction helpers copy test/miri_state_engine_test.dart.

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

UsageStats _usage(Map<UsageCategory, int> minutes, UsageCategory dominant) {
  final seconds = {for (final e in minutes.entries) e.key: e.value * 60};
  final total = minutes.values.fold<int>(0, (a, b) => a + b);
  return UsageStats(
    timestamp: DateTime(2026, 9, 21, 10),
    totalScreenMinutes: total,
    topApps: const [],
    category: dominant,
    categoryBreakdownSeconds: seconds,
  );
}

void main() {
  final study = _block(ScheduleBlockType.study);

  test('35 min Google Docs in a study block -> aligned (was misaligned)', () {
    final u = _usage({UsageCategory.productive: 35}, UsageCategory.productive);
    expect(
      AlignmentRecord.deriveStatus(usage: u, scheduledBlock: study),
      AlignmentStatus.aligned,
    );
  });

  test('20 Docs + 15 TikTok -> partiallyAligned (was misaligned)', () {
    final u = _usage({
      UsageCategory.productive: 20,
      UsageCategory.social: 15,
    }, UsageCategory.productive);
    expect(
      AlignmentRecord.deriveStatus(usage: u, scheduledBlock: study),
      AlignmentStatus.partiallyAligned,
    );
  });

  test('10 Docs + 25 TikTok -> distracted (unchanged)', () {
    final u = _usage({
      UsageCategory.productive: 10,
      UsageCategory.social: 25,
    }, UsageCategory.social);
    expect(
      AlignmentRecord.deriveStatus(usage: u, scheduledBlock: study),
      AlignmentStatus.distracted,
    );
  });

  test('12 Docs + 23 unknown app -> misaligned (no productive evidence)', () {
    final u = _usage({
      UsageCategory.productive: 12,
      UsageCategory.unknown: 23,
    }, UsageCategory.productive);
    expect(
      AlignmentRecord.deriveStatus(usage: u, scheduledBlock: study),
      AlignmentStatus.misaligned,
    );
  });

  test('empty breakdown never counts as productive', () {
    final u = UsageStats(
      timestamp: DateTime(2026, 9, 21, 10),
      totalScreenMinutes: 35,
      topApps: const [],
      category: UsageCategory.productive,
    );
    expect(u.productiveShare, 0.0);
    expect(
      AlignmentRecord.deriveStatus(usage: u, scheduledBlock: study),
      AlignmentStatus.misaligned,
    );
  });
}
