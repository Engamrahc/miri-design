import 'dart:async';

import 'package:cloud_firestore/cloud_firestore.dart';
import 'package:firebase_auth/firebase_auth.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../models/alignment_record.dart';
import '../models/schedule_model.dart';
import '../models/user_model.dart';
import '../repositories/user_repository.dart';
import '../services/alignment_service.dart';
import '../services/auth_service.dart';
import '../services/background_worker.dart';
import '../services/insight_service.dart';
import '../services/ml_service.dart';
import '../services/notification_service.dart';
import '../services/usage_service.dart';
import '../services/app_inventory_service.dart';

// ==============================================================================
// Infrastructure
// ==============================================================================

final firebaseAuthProvider = Provider<FirebaseAuth>(
  (_) => FirebaseAuth.instance,
);

final firestoreProvider = Provider<FirebaseFirestore>(
  (_) => FirebaseFirestore.instance,
);

final selectedTabProvider = StateProvider<int>((ref) => 0);

// ==============================================================================
// Repositories
// ==============================================================================

final userRepositoryProvider = Provider<UserRepository>((ref) {
  return UserRepository(firestore: ref.watch(firestoreProvider));
});

// ==============================================================================
// Services
// ==============================================================================

final notificationServiceProvider = Provider<NotificationService>(
  (_) => NotificationService.instance,
);

final usageServiceProvider = Provider<UsageService>((_) => UsageService());

// -- App Inventory (C4) ------------------------------------------------------
final appInventoryServiceProvider = Provider<AppInventoryService>(
  (_) => AppInventoryService(),
);

final appInventoryCandidatesProvider = FutureProvider<List<AppInventoryEntry>>((
  ref,
) async {
  final service = ref.watch(appInventoryServiceProvider);
  final usage = ref.watch(usageServiceProvider);
  return service.loadCandidates(usage);
});

// -- On-device TFLite focus classifier -----------------------------------------
final mlServiceProvider = Provider<MLService>((ref) {
  final service = MLService(usageService: ref.watch(usageServiceProvider));
  ref.onDispose(service.dispose);
  return service;
});

final authServiceProvider = ChangeNotifierProvider<AuthService>((ref) {
  return AuthService(
    auth: ref.watch(firebaseAuthProvider),
    userRepository: ref.watch(userRepositoryProvider),
  );
});

final alignmentServiceProvider = Provider<AlignmentService>((ref) {
  final uid = ref.watch(authStateProvider).value?.uid ?? '';
  final service = AlignmentService(
    usageService: ref.watch(usageServiceProvider),
    notificationService: ref.watch(notificationServiceProvider),
    firestore: ref.watch(firestoreProvider),
    userId: uid,
  );
  ref.onDispose(service.dispose);
  return service;
});

final backgroundWorkerProvider = Provider<BackgroundWorker>(
  (_) => BackgroundWorker.instance,
);

// ==============================================================================
// Auth Stream
// ==============================================================================

final authStateProvider = StreamProvider<User?>((ref) {
  return ref.watch(authServiceProvider).authStateChanges;
});

// ==============================================================================
// User Data
// ==============================================================================

final currentUserProvider = StreamProvider<UserModel?>((ref) {
  final auth = ref.watch(authStateProvider).value;
  if (auth == null) return Stream.value(null);
  return ref.watch(userRepositoryProvider).watchUser(auth.uid);
});

final onboardingCompletedProvider = Provider<bool>((ref) {
  return ref.watch(currentUserProvider).value?.onboardingCompleted ?? false;
});

final auditCompletedProvider = Provider<bool>((ref) {
  return ref.watch(currentUserProvider).value?.hasCompletedAudit ?? false;
});

final chronotypeProvider = Provider<Chronotype?>((ref) {
  return ref.watch(currentUserProvider).value?.chronotype;
});

final goldHourProvider = Provider<(int, int)?>((ref) {
  return ref.watch(currentUserProvider).value?.goldHourWindow;
});

// ==============================================================================
// Time & Date Invalidation Sources
// ==============================================================================

/// Minute tick - the single clock source for time-derived providers.
/// Re-evaluates time-sensitive views once per minute.
final minuteTickProvider = StreamProvider<int>((ref) {
  ref.keepAlive();
  return Stream<int>.periodic(const Duration(minutes: 1), (i) => i);
});

// B4 FIX - ST-01 calendar-day key derived from the minute tick
// Provider re-evaluates each minute but returns an identical string within a
// day, so dependents rebuild exactly once per midnight rollover. This is the
// single invalidation source for every "today"-scoped stream: watching it
// recreates the underlying Firestore listeners with the new date.
final todayDateKeyProvider = Provider<String>((ref) {
  ref.watch(minuteTickProvider);
  final n = DateTime.now();
  return '${n.year}-${n.month.toString().padLeft(2, '0')}-'
      '${n.day.toString().padLeft(2, '0')}';
});

// ==============================================================================
// Schedule Data
// ==============================================================================

// B5 FIX - todayScheduleProvider recreates at midnight via todayDateKeyProvider
final todayScheduleProvider = StreamProvider<ScheduleModel?>((ref) {
  ref.keepAlive();
  ref.watch(todayDateKeyProvider); // recreate at midnight (ST-01)
  final uid = ref.watch(authStateProvider).value?.uid ?? '';
  if (uid.isEmpty) return Stream.value(null);
  return ref.watch(userRepositoryProvider).watchSchedule(uid, DateTime.now());
});

List<ScheduleBlock> _blocksFromSchedule(ScheduleModel schedule, int weekday) {
  if (schedule.hasWeeklySchedule) {
    final weeklyBlocks = schedule.blocksForWeekday(weekday);
    if (weeklyBlocks.isNotEmpty) return weeklyBlocks;
  }
  return schedule.sortedBlocks;
}

final todayBlocksProvider =
    StateNotifierProvider<
      _TodayBlocksNotifier,
      AsyncValue<List<ScheduleBlock>>
    >((ref) {
      ref.keepAlive();
      final notifier = _TodayBlocksNotifier();
      ref.listen<AsyncValue<ScheduleModel?>>(
        todayScheduleProvider,
        (_, next) => notifier._onScheduleChanged(next),
        fireImmediately: true,
      );
      // Midnight rollover - recompute "today's" blocks from the last schedule
      // when the weekday changes, without waiting for a new stream event.
      ref.listen<AsyncValue<int>>(
        minuteTickProvider,
        (_, __) => notifier._onTick(),
      );
      return notifier;
    });

class _TodayBlocksNotifier
    extends StateNotifier<AsyncValue<List<ScheduleBlock>>> {
  _TodayBlocksNotifier() : super(const AsyncValue.loading());

  List<ScheduleBlock>? _lastKnown;
  ScheduleModel? _lastSchedule;
  int _lastWeekday = DateTime.now().weekday;

  void _onScheduleChanged(AsyncValue<ScheduleModel?> next) {
    if (!mounted) return;

    next.when(
      loading: () {
        if (!mounted) return;
        if (_lastKnown != null) {
          state = AsyncValue.data(_lastKnown!);
        } else {
          state = const AsyncValue.loading();
        }
      },
      error: (e, st) {
        if (!mounted) return;
        debugPrint('[_TodayBlocksNotifier] schedule stream error: $e');
        if (_lastKnown != null) {
          state = AsyncValue.data(_lastKnown!);
        } else {
          state = AsyncValue.error(e, st);
        }
      },
      data: (schedule) {
        if (!mounted) return;
        _lastSchedule = schedule;
        _recompute();
      },
    );
  }

  void _onTick() {
    if (!mounted) return;
    final weekday = DateTime.now().weekday;
    if (weekday == _lastWeekday) return;
    _recompute();
  }

  void _recompute() {
    _lastWeekday = DateTime.now().weekday;
    final schedule = _lastSchedule;
    final blocks = schedule == null
        ? const <ScheduleBlock>[]
        : _blocksFromSchedule(schedule, _lastWeekday);
    _lastKnown = blocks;
    state = AsyncValue.data(blocks);
  }
}

final todayBlocksListProvider = Provider<List<ScheduleBlock>>((ref) {
  return ref
      .watch(todayBlocksProvider)
      .when(
        data: (blocks) => blocks,
        loading: () => const <ScheduleBlock>[],
        error: (_, __) => const <ScheduleBlock>[],
      );
});

final scheduleLoadingProvider = Provider<bool>((ref) {
  return ref.watch(todayBlocksProvider).isLoading;
});

final currentScheduleBlockProvider = Provider<ScheduleBlock?>((ref) {
  ref.watch(minuteTickProvider);
  final blocks = ref.watch(todayBlocksListProvider);
  if (blocks.isEmpty) return null;
  final now = TimeOfDay.now();
  final nowMins = now.hour * 60 + now.minute;
  try {
    return blocks.firstWhere((block) {
      final startMins = block.startTime.hour * 60 + block.startTime.minute;
      final endMins = block.endTime.hour * 60 + block.endTime.minute;
      return nowMins >= startMins && nowMins < endMins;
    });
  } catch (_) {
    return null;
  }
});

// ==============================================================================
// Alignment Records - Day & Windowed Streams
// ==============================================================================

// B6 FIX - todayRecordsProvider recreates at midnight via todayDateKeyProvider
final todayRecordsProvider = StreamProvider<List<AlignmentRecord>>((ref) {
  ref.watch(todayDateKeyProvider); // recreate at midnight (ST-01)
  final uid = ref.watch(authStateProvider).value?.uid ?? '';
  if (uid.isEmpty) return Stream.value(const <AlignmentRecord>[]);
  return ref.watch(userRepositoryProvider).watchTodayRecords(uid);
});

final analysisWindowProvider = StateProvider<AnalysisWindow>(
  (ref) => AnalysisWindow.sevenDays,
);

// B7 FIX - recentRecordsProvider re-anchors the rolling window daily (ST-02)
final recentRecordsProvider = StreamProvider<List<AlignmentRecord>>((ref) {
  ref.watch(todayDateKeyProvider);
  final uid = ref.watch(authStateProvider).value?.uid ?? '';
  final window = ref.watch(analysisWindowProvider);
  if (uid.isEmpty) return Stream.value(const <AlignmentRecord>[]);
  return ref
      .watch(userRepositoryProvider)
      .watchRecentRecords(uid, days: window.days);
});

// ==============================================================================
// Analytics Snapshot
// ==============================================================================

class _AnalyticsSnapshot {
  const _AnalyticsSnapshot({
    required this.dailySummaries,
    required this.forecastPercent,
    required this.trend,
    required this.insights,
  });

  final List<DailyAlignmentSummary> dailySummaries;
  final double forecastPercent;
  final double trend;
  final List<Recommendation> insights;

  static const _AnalyticsSnapshot empty = _AnalyticsSnapshot(
    dailySummaries: <DailyAlignmentSummary>[],
    forecastPercent: 0.0,
    trend: 0.0,
    insights: <Recommendation>[],
  );
}

final insightServiceProvider = Provider<InsightService>((ref) {
  final records =
      ref.watch(recentRecordsProvider).value ?? const <AlignmentRecord>[];
  final window = ref.watch(analysisWindowProvider);
  return InsightService(
    alignmentNotifier: ref.read(alignmentRecordsNotifierProvider.notifier),
    recentRecords: records,
    analysisWindow: window,
    activeSchedule: ref.watch(todayScheduleProvider).value,
    user: ref.watch(currentUserProvider).value,
  );
});

final _analyticsSnapshotProvider = Provider<_AnalyticsSnapshot>((ref) {
  try {
    final service = ref.watch(insightServiceProvider);
    final summaries = service.dailySummaries;
    final forecast = service.forecastAlignmentPercent;

    double trend = 0.0;
    if (summaries.length >= 2) {
      final today = summaries.last;
      final yesterday = summaries[summaries.length - 2];
      if (today.records.isNotEmpty) {
        trend = today.alignmentScore - yesterday.alignmentScore;
      }
    }

    final insights = service.generatePrescriptiveInsights();
    return _AnalyticsSnapshot(
      dailySummaries: summaries,
      forecastPercent: forecast,
      trend: trend,
      insights: insights,
    );
  } catch (e, st) {
    debugPrint('[_analyticsSnapshotProvider] computation error: $e\n$st');
    return _AnalyticsSnapshot.empty;
  }
});

final prescriptiveInsightsProvider = Provider<List<Recommendation>>((ref) {
  return ref.watch(_analyticsSnapshotProvider).insights;
});

final dailySummariesProvider = Provider<List<DailyAlignmentSummary>>((ref) {
  return ref.watch(_analyticsSnapshotProvider).dailySummaries;
});

final forecastAlignmentProvider = Provider<double>((ref) {
  return ref.watch(_analyticsSnapshotProvider).forecastPercent;
});

final alignmentTrendProvider = Provider<double>((ref) {
  return ref.watch(_analyticsSnapshotProvider).trend;
});

// ==============================================================================
// Alignment Records Notifier
// ==============================================================================

final alignmentRecordsNotifierProvider =
    StateNotifierProvider<AlignmentRecordsNotifier, List<AlignmentRecord>>((
      ref,
    ) {
      final notifier = AlignmentRecordsNotifier();
      ref.listen<AsyncValue<List<AlignmentRecord>>>(recentRecordsProvider, (
        _,
        next,
      ) {
        next.whenData(notifier.setAll);
      });
      return notifier;
    });

final alignmentRecordsProvider = alignmentRecordsNotifierProvider;

class AlignmentRecordsNotifier extends StateNotifier<List<AlignmentRecord>> {
  AlignmentRecordsNotifier() : super(<AlignmentRecord>[]);

  void setAll(List<AlignmentRecord> records) {
    if (!mounted) return;
    state = records;
  }

  void add(AlignmentRecord record) {
    if (!mounted) return;
    final existing = state.indexWhere((r) => r.id == record.id);
    if (existing >= 0) {
      final updated = List<AlignmentRecord>.from(state);
      updated[existing] = record;
      state = updated;
    } else {
      state = <AlignmentRecord>[record, ...state];
    }
  }

  void updateRecord(AlignmentRecord updated) {
    if (!mounted) return;
    state = state.map((r) => r.id == updated.id ? updated : r).toList();
  }

  void removeById(String id) {
    if (!mounted) return;
    state = state.where((r) => r.id != id).toList();
  }
}

final todayAlignmentSummaryProvider = Provider<DailyAlignmentSummary>((ref) {
  final records =
      ref.watch(todayRecordsProvider).value ?? const <AlignmentRecord>[];
  return DailyAlignmentSummary(date: DateTime.now(), records: records);
});
