// lib/core/schedule_conflicts.dart
//
// SCHED-FIX-01 - no overlapping blocks on the same day.
//
// Found in team testing (1 Oct): with Study 7:00-9:00 already on a day,
// adding a block for 6:00-8:00 was accepted, so two blocks covered 7:00-8:00
// and MIRI had to guess which one was "now". Blocks are half-open
// [start, end): 7:00-9:00 and 9:00-10:00 touch but do NOT overlap.

import 'package:flutter/material.dart';

import '../models/schedule_model.dart';

int minutesOf(TimeOfDay t) => t.hour * 60 + t.minute;

/// The editor does not support blocks that run past midnight.
bool isValidBlockRange(TimeOfDay start, TimeOfDay end) =>
    minutesOf(end) > minutesOf(start);

/// Blocks on the same day that share at least one minute with [start, end).
List<ScheduleBlock> conflictsFor(
  List<ScheduleBlock> dayBlocks,
  TimeOfDay start,
  TimeOfDay end, {
  String? ignoreId,
}) {
  final s = minutesOf(start), e = minutesOf(end);
  if (e <= s) return const [];
  return dayBlocks
      .where((b) => b.id != ignoreId && b.overlapMinutes(s, e) > 0)
      .toList()
    ..sort((a, b) => a.startTotalMinutes.compareTo(b.startTotalMinutes));
}

/// The longest free stretch inside [start, end) once [conflicts] are taken
/// out, or null if nothing of at least [minMinutes] is left.
({TimeOfDay start, TimeOfDay end})? largestFreeGap(
  List<ScheduleBlock> conflicts,
  TimeOfDay start,
  TimeOfDay end, {
  int minMinutes = 5,
}) {
  final s = minutesOf(start), e = minutesOf(end);
  final busy =
      conflicts
          .map(
            (b) => (
              b.startTotalMinutes < s ? s : b.startTotalMinutes,
              b.effectiveEndMinutes > e ? e : b.effectiveEndMinutes,
            ),
          )
          .where((r) => r.$2 > r.$1)
          .toList()
        ..sort((a, b) => a.$1.compareTo(b.$1));
  var cursor = s;
  var bestStart = -1, bestLen = 0;
  void consider(int from, int to) {
    if (to - from > bestLen) {
      bestLen = to - from;
      bestStart = from;
    }
  }

  for (final r in busy) {
    if (r.$1 > cursor) consider(cursor, r.$1);
    if (r.$2 > cursor) cursor = r.$2;
  }
  if (e > cursor) consider(cursor, e);
  if (bestLen < minMinutes) return null;
  TimeOfDay t(int m) => TimeOfDay(hour: m ~/ 60, minute: m % 60);
  return (start: t(bestStart), end: t(bestStart + bestLen));
}

/// Ids of blocks that overlap another block on the same day (legacy data).
Set<String> overlappingIds(List<ScheduleBlock> dayBlocks) {
  final ids = <String>{};
  for (var i = 0; i < dayBlocks.length; i++) {
    for (var j = i + 1; j < dayBlocks.length; j++) {
      final a = dayBlocks[i], b = dayBlocks[j];
      if (a.overlapMinutes(b.startTotalMinutes, b.effectiveEndMinutes) > 0) {
        ids
          ..add(a.id)
          ..add(b.id);
      }
    }
  }
  return ids;
}
