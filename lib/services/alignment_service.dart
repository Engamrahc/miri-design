import 'dart:async';
import 'dart:io' show SocketException;

import 'package:cloud_firestore/cloud_firestore.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';

import '../core/miri_face.dart';
import '../models/alignment_record.dart';
import '../models/schedule_model.dart';
import '../services/notification_service.dart';
import '../services/usage_service.dart';
import 'miri_nudge.dart';

/// AlignmentService - Continuous Ambient Pipeline (V8)
///
/// Changes vs V7:
///
///   [FIX 1 - SecurityException guard in _fetchUsageSafe]
///   A raw java.lang.SecurityException from the GMS / IUsageStatsManager
///   layer can arrive as a generic Exception whose toString() contains
///   "SecurityException" or "Unknown calling package name" BEFORE the Kotlin
///   plugin boundary wraps it in a PlatformException.
///
///   [FIX 2 - _calibratingSentinel]
///   A new sentinel distinct from _noActivitySentinel for distinct logging.
///
///   [PRIVACY (PRV-01)]
///   Strips per-app identities (`topApps`) before persisting records to Firestore.
///   Aggregated `categoryBreakdownSeconds` and `alignmentScore` retain the analytical
///   signal while package/app names never leave the device.
///
///   [SENTINEL WRITE SUPPRESSION (ISO-01)]
///   Signal-less audits (no usage permission yet, GMS resolving, empty window)
///   no longer write a record. Both the background isolate and the foreground
///   loop bucket to the same 10-minute doc id and merge-write, so a zero
///   record landing second overwrote a real one. See _isSignalless().
///
///   [MIDPOINT-HOUR LABELING (COR-04)]
///   The audited window is [now-60min, now]; its midpoint hour is used as the label
///   `hour` property on records sopattern aggregation remains unbiased.
///
///   [WINDOW-ALIGNED BLOCK RESOLUTION (COR-06)]
///   The intended schedule block is now resolved by greatest overlap with that
///   same [now-60min, now] window instead of by clock hour. The old
///   `blocksAtHour(now.hour)` lookup was hour-granular and wrong in both
///   directions: it attributed a 09:30 block to an audit at 09:05, and it
///   dropped an 08:00-09:30 block for every audit from 09:00 onward. Both
///   defects were written into persisted records and could drive nudges. See
///   _intendedBlock() and ScheduleModel.dominantBlockInWindow().
class AlignmentService {
  AlignmentService({
    required UsageService usageService,
    required NotificationService notificationService,
    required FirebaseFirestore firestore,
    required String userId,
  }) : _usageService = usageService,
       _notificationService = notificationService,
       _firestore = firestore,
       _userId = userId;

  final UsageService _usageService;
  // Retained for the constructor contract (background_worker.dart) and for
  // future non-drift notifications. No longer used by the drift path.
  // ignore: unused_field
  final NotificationService _notificationService;
  final FirebaseFirestore _firestore;
  final String _userId;

  // -- Timing constants ------------------------------------------------------

  static const _auditInterval = Duration(minutes: 3);

  /// The span of behaviour each audit judges: [now - _kAuditWindow, now].
  /// Must stay equal to the window [UsageService.fetchRawEventWindow] is asked
  /// for below (UsageWindow.lastHour), since the intended block is now
  /// resolved against this same span (COR-06).
  static const _kAuditWindow = Duration(hours: 1);

  static const _kUsageFetchTimeout = Duration(seconds: 10);
  static const _kFirestoreReadTimeout = Duration(seconds: 8);
  static const _kImmediateWriteTimeout = Duration(seconds: 5);
  static const _kAuditStepTimeout = Duration(seconds: 45);

  // -- State -----------------------------------------------------------------

  Timer? _timer;
  bool _writeLock = false;

  // ==========================================================================
  // Lifecycle
  // ==========================================================================

  void startAuditLoop() {
    if (_timer != null) return;
    debugPrint(
      '[AlignmentService] \u25B6 Audit loop started '
      '(interval: ${_auditInterval.inMinutes} min)',
    );
    _timer = Timer.periodic(_auditInterval, (_) => _runAudit());

    Future.delayed(const Duration(seconds: 4), () {
      if (_timer != null) _runAudit();
    });
  }

  void stopAuditLoop() {
    _timer?.cancel();
    _timer = null;
    debugPrint('[AlignmentService] \u25A0 Audit loop stopped');
  }

  void dispose() => stopAuditLoop();

  // ==========================================================================
  // Public one-shot audit - background-worker entry point
  // ==========================================================================

  Future<bool> runImmediateAudit() async {
    debugPrint('[AlignmentService] runImmediateAudit: called');

    if (_userId.isEmpty) {
      debugPrint(
        '[AlignmentService] runImmediateAudit: skipped \u2014 no userId',
      );
      return true;
    }

    try {
      final now = DateTime.now();

      final usage = await _fetchUsageSafe(now);
      debugPrint(
        '[AlignmentService] runImmediateAudit: '
        '${usage.totalScreenMinutes} min, ${usage.category.name}, '
        'score=${usage.alignmentScore?.toStringAsFixed(2) ?? "null"}',
      );

      // ISO-01 - never persist a signal-less record. See _isSignalless().
      if (_isSignalless(usage)) {
        debugPrint(
          '[AlignmentService] runImmediateAudit: skipped write '
          '\u2014 no usage signal (sentinel) for ${_auditDocId(now)}',
        );
        return true;
      }

      final schedule = await _fetchSchedule(now);
      // COR-06 - resolve the intended block by greatest overlap with the
      // audited window, not by clock hour. See _intendedBlock().
      final block = _intendedBlock(schedule, now);

      final status = AlignmentRecord.deriveStatus(
        usage: usage,
        scheduledBlock: block,
      );

      // B12 (COR-04) - midpoint-hour label for the trailing 60-minute window
      final labelHour = now.subtract(const Duration(minutes: 30)).hour;

      final record = AlignmentRecord(
        id: _auditDocId(now),
        userId: _userId,
        recordedAt: now,
        hour: labelHour,
        status: status,
        // B12 (PRV-01) - strip per-app identities before anything leaves the device
        actualUsage: usage.copyWith(topApps: const <AppUsageStat>[]),
        intendedBlockId: block?.id,
        intendedBlockType: block?.type,
        scheduleId: schedule?.id,
        usageSource: _usageService.lastWindowSource,
      );

      // ISO-03 - both audit paths derive the same _auditDocId() for a given
      // 10-minute bucket, and runImmediateAudit does not take _writeLock, so a
      // background run firing inside the same bucket as the foreground loop
      // raced it: whichever merge landed second won. Observed at 08:15 -
      // foreground wrote 13 min / entertainment, background overwrote it with
      // 18 min / social one second later.
      //
      // The plugin measurement is the less accurate of the two, so it never
      // overwrites an event-measured row. A missing usageSource field means a
      // legacy row, which can only have come from the event path.
      if (record.usageSource == UsageSource.plugin) {
        try {
          final existing = await _alignmentRecords
              .doc(record.id)
              .get()
              .timeout(_kImmediateWriteTimeout);
          final priorSource = existing.data()?['usageSource'] as String?;
          if (existing.exists && priorSource != UsageSource.plugin.name) {
            debugPrint(
              '[AlignmentService] runImmediateAudit: skipped write \u2014 '
              '${record.id} already measured via '
              '${priorSource ?? "events"} (higher precedence)',
            );
            return true;
          }
        } catch (e) {
          debugPrint(
            '[AlignmentService] runImmediateAudit: precedence check failed '
            '($e) \u2014 proceeding with plugin-sourced write',
          );
        }
      }

      try {
        await _alignmentRecords
            .doc(record.id)
            .set(record.toMap(), SetOptions(merge: true))
            .timeout(
              _kImmediateWriteTimeout,
              onTimeout: () => debugPrint(
                '[AlignmentService] runImmediateAudit: write timed out',
              ),
            );
        debugPrint(
          '[AlignmentService] runImmediateAudit: write \u2713 \u2192 ${record.id}',
        );
      } on SocketException catch (e) {
        debugPrint('[AlignmentService] runImmediateAudit: SocketException: $e');
      } on FirebaseException catch (e) {
        debugPrint(
          '[AlignmentService] runImmediateAudit: '
          'FirebaseException ${e.code}: ${e.message}',
        );
      } on TimeoutException {
        debugPrint(
          '[AlignmentService] runImmediateAudit: TimeoutException (secondary)',
        );
      }

      if (status == AlignmentStatus.distracted ||
          status == AlignmentStatus.misaligned) {
        unawaited(_maybeNudge(record, block));
      }
    } catch (e, stack) {
      debugPrint('[AlignmentService] runImmediateAudit: non-fatal error: $e');
      debugPrint(stack.toString());
    }

    debugPrint('[AlignmentService] runImmediateAudit: \u2713 complete');
    return true;
  }

  // ==========================================================================
  // Foreground periodic audit loop
  // ==========================================================================

  Future<void> _runAudit() async {
    if (_userId.isEmpty) {
      debugPrint('[AlignmentService] _runAudit: skipped \u2014 no userId');
      return;
    }
    if (_writeLock) {
      debugPrint(
        '[AlignmentService] _runAudit: skipped \u2014 write lock held',
      );
      return;
    }

    _writeLock = true;
    final now = DateTime.now();
    debugPrint('[AlignmentService] \u23F1 Audit started at $now');

    try {
      await _runAuditSteps(now).timeout(
        _kAuditStepTimeout,
        onTimeout: () => debugPrint(
          '[AlignmentService] \u26A0 Audit exceeded '
          '${_kAuditStepTimeout.inSeconds}s \u2014 exiting gracefully.',
        ),
      );
    } catch (e, stack) {
      debugPrint('[AlignmentService] \u2717 Audit error (non-fatal): $e');
      debugPrint(stack.toString());
    } finally {
      _writeLock = false;
      debugPrint('[AlignmentService] _runAudit: lock released');
    }
  }

  Future<void> _runAuditSteps(DateTime now) async {
    debugPrint('[AlignmentService] Step 1 \u2014 fetching schedule\u2026');
    final schedule = await _fetchSchedule(now);
    debugPrint(
      '[AlignmentService] Step 1 \u2713 \u2014 ${schedule?.id ?? "none"}',
    );

    debugPrint('[AlignmentService] Step 2 \u2014 fetching usage\u2026');
    final usage = await _fetchUsageSafe(now);
    debugPrint(
      '[AlignmentService] Step 2 \u2713 \u2014 '
      '${usage.totalScreenMinutes} min, ${usage.category.name}, '
      'score=${usage.alignmentScore?.toStringAsFixed(2) ?? "null (no signal)"}',
    );

    // ISO-01 - never persist a signal-less record. See _isSignalless().
    if (_isSignalless(usage)) {
      debugPrint(
        '[AlignmentService] Step 2 \u2014 no usage signal, '
        'skipping write for ${_auditDocId(now)}',
      );
      return;
    }

    // COR-06 - resolve the intended block by greatest overlap with the
    // audited window, not by clock hour. See _intendedBlock().
    final block = _intendedBlock(schedule, now);
    final status = AlignmentRecord.deriveStatus(
      usage: usage,
      scheduledBlock: block,
    );
    debugPrint(
      '[AlignmentService] Step 3 \u2713 \u2014 '
      'status: ${status.name}, block: ${block?.id ?? "none"}'
      '${block == null ? "" : " (${block.type.name})"}',
    );

    // B13 (COR-04) - midpoint-hour label for the trailing 60-minute window
    final labelHour = now.subtract(const Duration(minutes: 30)).hour;

    final record = AlignmentRecord(
      id: _auditDocId(now),
      userId: _userId,
      recordedAt: now,
      hour: labelHour,
      status: status,
      // B13 (PRV-01) - strip per-app identities before persisting
      actualUsage: usage.copyWith(topApps: const <AppUsageStat>[]),
      intendedBlockId: block?.id,
      intendedBlockType: block?.type,
      scheduleId: schedule?.id,
      usageSource: _usageService.lastWindowSource,
    );
    debugPrint('[AlignmentService] Step 4 \u2713 \u2014 doc id: ${record.id}');

    await _persistRecord(record);
    debugPrint('[AlignmentService] Step 5 \u2713 \u2014 Firestore write done');

    if (status == AlignmentStatus.distracted ||
        status == AlignmentStatus.misaligned) {
      await _maybeNudge(record, block);
      debugPrint('[AlignmentService] Step 6 \u2713 \u2014 nudge sent');
    }

    debugPrint(
      '[AlignmentService] \u2713 Audit complete \u2014 '
      'status: ${status.name}, '
      '${usage.totalScreenMinutes} min, ${usage.category.name}',
    );
  }

  // ==========================================================================
  // Usage - Smart Scoring V8, NULL-safe, Parcel-hardened, GMS-resilient
  // ==========================================================================

  Future<UsageStats> _fetchUsageSafe(DateTime now) async {
    try {
      debugPrint(
        '[AlignmentService] _fetchUsageSafe: calling fetchRawEventWindow\u2026',
      );

      final raw = await _usageService
          .fetchRawEventWindow(UsageWindow.lastHour)
          .timeout(
            _kUsageFetchTimeout,
            onTimeout: () {
              debugPrint(
                '[AlignmentService] _fetchUsageSafe: '
                'fetchRawEventWindow timed out \u2014 returning empty list',
              );
              return <RawAppUsage>[];
            },
          );

      final validRaw = raw.where((a) => a.packageName.isNotEmpty).toList();

      if (validRaw.isEmpty) {
        debugPrint(
          '[AlignmentService] _fetchUsageSafe: '
          'no valid entries (raw: ${raw.length}) \u2014 No Activity sentinel',
        );
        return _noActivitySentinel(now);
      }

      final discarded = raw.length - validRaw.length;
      if (discarded > 0) {
        debugPrint(
          '[AlignmentService] _fetchUsageSafe: '
          'discarded $discarded null-packageName rows (Parcel defect)',
        );
      }

      return _buildUsageStats(validRaw, now);
    } on SocketException catch (e) {
      debugPrint('[AlignmentService] _fetchUsageSafe: SocketException: $e');
      return _noActivitySentinel(now);
    } on PlatformException catch (e) {
      final isSecurityException =
          e.message?.contains('SecurityException') == true ||
          e.message?.contains('Unknown calling package') == true ||
          e.code == 'SECURITY_EXCEPTION';

      if (isSecurityException) {
        debugPrint(
          '[AlignmentService] _fetchUsageSafe: '
          'SecurityException (PlatformException) \u2014 GMS conflict: '
          '${e.code}: ${e.message}',
        );
        return _calibratingSentinel(now);
      }

      debugPrint(
        '[AlignmentService] _fetchUsageSafe: '
        'PlatformException ${e.code}: ${e.message}',
      );
      return _noActivitySentinel(now);
    } on MissingPluginException catch (e) {
      debugPrint('[AlignmentService] _fetchUsageSafe: MissingPlugin: $e');
      return _noActivitySentinel(now);
    } on TimeoutException {
      debugPrint('[AlignmentService] _fetchUsageSafe: TimeoutException');
      return _noActivitySentinel(now);
    } catch (e) {
      final msg = e.toString();
      final isRawSecurityException =
          msg.contains('SecurityException') ||
          msg.contains('Unknown calling package name') ||
          msg.contains('com.google.android.gms');

      if (isRawSecurityException) {
        debugPrint(
          '[AlignmentService] _fetchUsageSafe: '
          'Raw SecurityException (pre-plugin) \u2014 GMS DEVELOPER_ERROR: $e\n'
          'ACTION: Check Google Play Services version and '
          'AndroidManifest QUERY_ALL_PACKAGES permission.',
        );
        return _calibratingSentinel(now);
      }

      debugPrint('[AlignmentService] _fetchUsageSafe: unexpected: $e');
      return _noActivitySentinel(now);
    }
  }

  UsageStats _buildUsageStats(List<RawAppUsage> raw, DateTime timestamp) {
    final totalSeconds = raw.fold<int>(0, (s, a) => s + a.durationSeconds);
    final totalMinutes = ((totalSeconds / 60).round()).clamp(0, 60);

    final categoryTime = <UsageCategory, int>{};
    for (final app in raw) {
      categoryTime[app.category] =
          (categoryTime[app.category] ?? 0) + app.durationSeconds;
    }

    final intentionalTime = Map<UsageCategory, int>.from(categoryTime)
      ..remove(UsageCategory.unknown)
      ..remove(UsageCategory.utilities);

    final dominant = intentionalTime.isEmpty
        ? UsageCategory.unknown
        : intentionalTime.entries
              .reduce((a, b) => a.value > b.value ? a : b)
              .key;

    final productiveS = categoryTime[UsageCategory.productive] ?? 0;
    final socialS = categoryTime[UsageCategory.social] ?? 0;
    final entertainmentS = categoryTime[UsageCategory.entertainment] ?? 0;
    final signalTotal = productiveS + socialS + entertainmentS;

    final double? alignmentScore = signalTotal == 0
        ? null
        : productiveS / signalTotal;

    debugPrint(
      '[AlignmentService] _buildUsageStats: '
      'dominant=$dominant totalMin=$totalMinutes '
      'score=${alignmentScore?.toStringAsFixed(2) ?? "null"} '
      'breakdown=${categoryTime.map((k, v) => MapEntry(k.name, "${(v / 60).round()}m"))}',
    );

    return UsageStats(
      timestamp: timestamp,
      totalScreenMinutes: totalMinutes,
      topApps: raw.take(5).map((r) => r.toAppUsageStat()).toList(),
      category: dominant,
      categoryBreakdownSeconds: categoryTime,
      alignmentScore: alignmentScore,
    );
  }

  /// ISO-01 - true when the audited window produced no usable signal:
  /// PACKAGE_USAGE_STATS not yet granted, GMS still resolving, or the window
  /// was genuinely empty.
  ///
  /// Such records MUST NEVER be written. Doc ids are bucketed to 3 minutes
  /// (_auditDocId), and the background WorkManager isolate and the foreground
  /// audit loop both target the same bucket. Because _persistRecord uses
  /// SetOptions(merge: true), a zero record arriving second silently clobbers
  /// a real one written first - the background isolate frequently loses the
  /// usage permission race at cold start, so this was a live source of false
  /// zeros in the dataset. _writeLock cannot prevent it: it is in-memory and
  /// the two writers live in different isolates.
  ///
  /// An absent record is honest (the analytics layer already treats gaps as
  /// "no data"); a zeroed record is a false negative that deflates every
  /// downstream metric.
  bool _isSignalless(UsageStats u) =>
      u.totalScreenMinutes == 0 &&
      u.alignmentScore == null &&
      u.category == UsageCategory.unknown;

  UsageStats _noActivitySentinel(DateTime timestamp) => UsageStats(
    timestamp: timestamp,
    totalScreenMinutes: 0,
    topApps: const [],
    category: UsageCategory.unknown,
    categoryBreakdownSeconds: const {},
    alignmentScore: null,
    unlockCount: 0,
    notificationCount: 0,
  );

  UsageStats _calibratingSentinel(DateTime timestamp) {
    debugPrint(
      '[AlignmentService] \u26A0 Returning calibrating sentinel '
      '(GMS SecurityException \u2014 permissions resolving)',
    );
    return UsageStats(
      timestamp: timestamp,
      totalScreenMinutes: 0,
      topApps: const [],
      category: UsageCategory.unknown,
      categoryBreakdownSeconds: const {},
      alignmentScore: null,
      unlockCount: 0,
      notificationCount: 0,
    );
  }

  /// COR-06 - the schedule block the audited window should be judged against.
  ///
  /// The window is the trailing [_kAuditWindow] ending at [now]; the record's
  /// `hour` property is already labelled with that window's midpoint (COR-04).
  /// The intended block must be resolved against the same window, otherwise
  /// usage and intent are measured over different spans.
  ///
  /// Previously this was `schedule.blocksAtHour(now.hour).firstOrNull`, an
  /// hour-granular containment test that both invented blocks the student had
  /// not started yet (a 09:30 block matched an audit at 09:05) and dropped
  /// blocks mid-hour (an 08:00-09:30 block vanished at 09:00). Greatest-overlap
  /// resolution removes both, and matches the minute precision that
  /// currentScheduleBlockProvider already uses for the UI - so the audit and
  /// the Schedule tab can no longer disagree about the active block.
  ///
  /// Null when nothing is scheduled across the window; deriveStatus already
  /// treats a null block as "unscheduled time" and _maybeNudge early-returns,
  /// so no nudge can fire without a block behind it.
  ScheduleBlock? _intendedBlock(ScheduleModel? schedule, DateTime now) {
    if (schedule == null) return null;
    return schedule.dominantBlockInWindow(now.subtract(_kAuditWindow), now);
  }

  Future<ScheduleModel?> _fetchSchedule(DateTime date) async {
    try {
      final dateKey = _dateKey(date);

      final dateDoc = await _schedules
          .doc(dateKey)
          .get()
          .timeout(_kFirestoreReadTimeout);
      if (dateDoc.exists) return ScheduleModel.fromFirestore(dateDoc);

      final templateSnap = await _schedules
          .where('isDefault', isEqualTo: true)
          .limit(1)
          .get()
          .timeout(_kFirestoreReadTimeout);

      return templateSnap.docs.isNotEmpty
          ? ScheduleModel.fromFirestore(templateSnap.docs.first)
          : null;
    } on SocketException catch (e) {
      debugPrint('[AlignmentService] _fetchSchedule: SocketException: $e');
      return null;
    } on FirebaseException catch (e) {
      debugPrint(
        '[AlignmentService] _fetchSchedule: '
        'FirebaseException ${e.code}: ${e.message}',
      );
      return null;
    } on TimeoutException {
      debugPrint(
        '[AlignmentService] _fetchSchedule: '
        'timed out after ${_kFirestoreReadTimeout.inSeconds}s',
      );
      return null;
    } catch (e) {
      debugPrint('[AlignmentService] _fetchSchedule error: $e');
      return null;
    }
  }

  Future<void> _persistRecord(AlignmentRecord record) async {
    try {
      final serverAck = _alignmentRecords
          .doc(record.id)
          .set(record.toMap(), SetOptions(merge: true));

      debugPrint('[AlignmentService] write cached (local) \u2192 ${record.id}');

      unawaited(
        serverAck
            .then(
              (_) => debugPrint(
                '[AlignmentService] write synced (server) \u2192 ${record.id}',
              ),
            )
            .catchError(
              (Object e) => debugPrint(
                '[AlignmentService] write will retry on reconnect '
                '(${e.runtimeType}) \u2192 ${record.id}',
              ),
            ),
      );
    } catch (e) {
      debugPrint('[AlignmentService] _persistRecord unexpected error: $e');
    }
  }

  Future<void> _maybeNudge(AlignmentRecord record, ScheduleBlock? block) async {
    if (block == null) return;
    try {
      // MIRI-CTX-09: face is derived first because the copy is now derived
      // FROM it. MIRI-FACE-02 still applies: 'concerned' is the legacy
      // six-state name and maps to AT_RISK (amber), so the face must come
      // from the status the audit produced, never from a hardcoded string.
      final face = record.status == AlignmentStatus.distracted
          ? MiriFace.distracted
          : MiriFace.atRisk;

      // MIRI-CTX-09: two changes.
      //
      // (1) displayLabel, not type.label. The student named this block; use
      //     the name. "You scheduled Calculus review right now" beats
      //     "your Deep Work block is active".
      //
      // (2) the copy now comes from MiriFace.nudgeMessage(), the same source
      //     the synthesis tick path falls back to. The audit used to speak in
      //     its own voice, with an emoji the tick path never used, so the same
      //     verdict reached the student two different ways within one session.
      final message = face.nudgeMessage(block.displayLabel);

      // MIRI-NUDGE-01: overlay first, notification as fallback. show() returns
      // false for no permission, cooldown, MIRI in foreground, or background
      // isolate — all cases where the bubble cannot appear.
      // MIRI-NUDGE-07: the notification fallback is gone. The bubble IS the
      // nudge now. MiriNudge.show() already returns false for cooldown and
      // for "MIRI is the foreground app" — escalating either of those to a
      // system notification meant nagging the student about a screen they
      // were already looking at.
      // MIRI-FACE-02: 'concerned' is the LEGACY six-state name, and
      // MiriFaceView.State.from() maps it to AT_RISK (amber). A Distracted
      // verdict was therefore drawing the At-Risk face and colour while the
      // copy read "you're getting distracted" - the buddy/ESP32 desync Louie
      // reported. Derive the face from the status the audit actually produced.


      final shown = await MiriNudge.show(
        message: message,
        emotion: face.id,
      );
      if (!shown) {
        debugPrint('[AlignmentService] nudge not shown (bubble unavailable)');
      }
    } on TimeoutException {
      debugPrint('[AlignmentService] _maybeNudge: notification timed out');
    } catch (e) {
      debugPrint('[AlignmentService] _maybeNudge error (non-fatal): $e');
    }
  }

  CollectionReference<Map<String, dynamic>> get _alignmentRecords =>
      _firestore.collection('users').doc(_userId).collection('focusRecords');

  CollectionReference<Map<String, dynamic>> get _schedules =>
      _firestore.collection('users').doc(_userId).collection('schedules');

  String _auditDocId(DateTime dt) {
    // MIRI-ISO-04: the bucket MUST match _auditInterval. It was 10 min while
    // the loop ran every 3, so two of every three audits merge-wrote onto the
    // previous one and were silently lost - starving the Reflect tab's band
    // statistics and both honesty gates (minPerBand 4, minScoredForPattern 8).
    final bucket = (dt.minute ~/ 3) * 3;
    final datePart =
        '${dt.year}${dt.month.toString().padLeft(2, '0')}'
        '${dt.day.toString().padLeft(2, '0')}';
    final hourPart = dt.hour.toString().padLeft(2, '0');
    final bucketPart = bucket.toString().padLeft(2, '0');
    return '${_userId}_${datePart}_${hourPart}_$bucketPart';
  }

  String _dateKey(DateTime dt) =>
      '${dt.year}-${dt.month.toString().padLeft(2, '0')}-'
      '${dt.day.toString().padLeft(2, '0')}';
}
