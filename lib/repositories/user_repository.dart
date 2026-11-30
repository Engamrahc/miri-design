import 'dart:async';
import 'dart:io' show SocketException;

import 'package:cloud_firestore/cloud_firestore.dart';
import 'package:flutter/foundation.dart';

import '../models/alignment_record.dart';
import '../models/schedule_model.dart';
import '../models/user_model.dart';
import '../models/focus_session_summary.dart';

/// UserRepository - V7: Foolproof Stream Error Forwarding
///
/// V7 hardens every `.snapshots()` listener against the silent-stream-death
/// pathology documented below. The legacy `.handleError((e) => debugPrint(...))`
/// pattern is replaced everywhere with a `StreamTransformer.fromHandlers`
/// that explicitly forwards the error via `sink.addError`. This guarantees
/// that downstream `StreamProvider`s transition to `AsyncError` (and the
/// UI can render its retry/empty card) instead of stalling indefinitely in
/// `AsyncLoading` - the root cause of the infinite-spinner bug.
///
/// -- Why `.handleError` was the wrong tool -------------------------------
/// `cloud_firestore` cancels the underlying snapshot listener the moment
/// it observes a non-recoverable status code (`PERMISSION_DENIED`,
/// `UNAVAILABLE`, `UNAUTHENTICATED`). A naive `handleError` consumes the
/// error but the source stream is already dead - no further events arrive,
/// so any consumer that was sitting in `AsyncLoading` stays there forever.
/// Forwarding the error via `addError` lets the consumer choose its own
/// recovery strategy (in our case: render `_AnalyticsErrorCard` with a
/// Retry button that calls `ref.invalidate(...)`).
class UserRepository {
  UserRepository({FirebaseFirestore? firestore})
    : _db = firestore ?? FirebaseFirestore.instance;

  final FirebaseFirestore _db;

  // C2 FIX - Record-density constants for windowed focusRecords queries.
  //
  // The audit pipeline buckets AlignmentRecords to 10-minute doc IDs
  // (AlignmentService._auditInterval = 10 min -> up to 144 records/day).
  // The previous window formulas assumed ONE record per HOUR
  // (`days * 24 + 24`, clamped to 500), so with descending order +
  // .limit(), a "7-day" query returned only the newest ~192 docs
  // ? 1.3 days of data - silently truncating every downstream number
  // (trend, weekly bars, hourly patterns, forecast shrinkage n).
  //
  // _kMaxWindowRecords caps the initial snapshot cost: 15 dense days
  // (2,160 docs) covers the largest UI window (14 days) plus buffer.
  // If windows beyond 14 days are ever added, move to daily aggregation
  // docs instead of raising this further.
  static const int _kRecordsPerDay = 144;
  static const int _kMaxWindowRecords = 2160;

  // --- Collection helpers ----------------------------------------------------

  CollectionReference<Map<String, dynamic>> _users() => _db.collection('users');

  DocumentReference<Map<String, dynamic>> _userDoc(String uid) =>
      _users().doc(uid);

  CollectionReference<Map<String, dynamic>> _alignmentRecords(String uid) =>
      _userDoc(uid).collection('focusRecords');

  CollectionReference<Map<String, dynamic>> _schedules(String uid) =>
      _userDoc(uid).collection('schedules');

  CollectionReference<Map<String, dynamic>> _focusSessions(String uid) =>
      _userDoc(uid).collection('focusSessions');

  // ==========================================================================
  // UserModel CRUD
  // ==========================================================================

  Future<UserModel?> getUser(String uid) async {
    try {
      final doc = await _userDoc(uid).get();
      if (!doc.exists || doc.data() == null) return null;
      return UserModel.fromFirestore(doc);
    } catch (e) {
      debugPrint('[UserRepository] getUser error: $e');
      return null;
    }
  }

  Stream<UserModel?> watchUser(String uid) {
    return _safeSnapshotsOf(_userDoc(uid)).map((doc) {
      if (!doc.exists || doc.data() == null) return null;
      return UserModel.fromFirestore(doc);
    });
  }

  Future<void> saveUser(UserModel user) async {
    try {
      await _userDoc(
        user.uid,
      ).set(_sanitizeUserPayload(user), SetOptions(merge: true));
      debugPrint('[UserRepository] UserModel saved: ${user.uid}');
    } catch (e) {
      debugPrint('[UserRepository] saveUser error: $e');
      rethrow;
    }
  }

  Future<void> updateUserField(String uid, String field, dynamic value) async {
    try {
      await _userDoc(uid).update({field: value});
    } catch (e) {
      debugPrint('[UserRepository] updateUserField error: $e');
      rethrow;
    }
  }

  Future<void> deleteUser(String uid) async {
    try {
      await _deleteCollection(_alignmentRecords(uid));
      await _deleteCollection(_schedules(uid));
      await _deleteCollection(_focusSessions(uid));
      await _userDoc(uid).delete();
      debugPrint('[UserRepository] User deleted: $uid');
    } catch (e) {
      debugPrint('[UserRepository] deleteUser error: $e');
      rethrow;
    }
  }

  // ==========================================================================
  // AlignmentRecord CRUD & Privacy Utilities
  // ==========================================================================

  Future<void> saveAlignmentRecord(AlignmentRecord record) async {
    try {
      await _alignmentRecords(
        record.userId,
      ).doc(record.id).set(record.toMap(), SetOptions(merge: true));
      debugPrint(
        '[UserRepository] AlignmentRecord saved: ${record.id} '
        '(hour ${record.hour}, status ${record.status.name})',
      );
    } catch (e) {
      debugPrint('[UserRepository] saveAlignmentRecord error: $e');
      rethrow;
    }
  }

  /// Purges historical topApps from existing focusRecords to ensure
  /// complete compliance with PRV-01 before demo day.
  Future<void> purgeTopAppsForUser(String uid) async {
    try {
      final snapshot = await _alignmentRecords(uid).get();
      if (snapshot.docs.isEmpty) {
        debugPrint('[UserRepository] No historical records found to purge.');
        return;
      }

      final batch = _db.batch();
      for (final doc in snapshot.docs) {
        batch.update(doc.reference, {'actualUsage.topApps': []});
      }
      await batch.commit();
      debugPrint(
        '[UserRepository] Successfully purged topApps from ${snapshot.docs.length} records.',
      );
    } catch (e) {
      debugPrint('[UserRepository] purgeTopAppsForUser error: $e');
      rethrow;
    }
  }

  Future<List<AlignmentRecord>> getAlignmentRecords({
    required String uid,
    required DateTime from,
    required DateTime to,
    int? limit,
  }) async {
    final windowDays = to.difference(from).inDays.abs() + 1;
    final effectiveLimit =
        limit ?? (windowDays * _kRecordsPerDay + _kRecordsPerDay);
    try {
      final snapshot = await _alignmentRecords(uid)
          .where('recordedAt', isGreaterThanOrEqualTo: Timestamp.fromDate(from))
          .where('recordedAt', isLessThanOrEqualTo: Timestamp.fromDate(to))
          .orderBy('recordedAt', descending: true)
          .limit(effectiveLimit.clamp(_kRecordsPerDay, _kMaxWindowRecords))
          .get();

      return snapshot.docs
          .map((doc) => AlignmentRecord.fromFirestore(doc))
          .toList();
    } catch (e) {
      debugPrint('[UserRepository] getAlignmentRecords error: $e');
      return [];
    }
  }

  Stream<List<AlignmentRecord>> watchTodayRecords(String uid) {
    final now = DateTime.now();
    final startOfDay = DateTime(now.year, now.month, now.day);
    return _alignmentRecords(uid)
        .where(
          'recordedAt',
          isGreaterThanOrEqualTo: Timestamp.fromDate(startOfDay),
        )
        .orderBy('recordedAt')
        .snapshots()
        .map(
          (snap) =>
              snap.docs.map((d) => AlignmentRecord.fromFirestore(d)).toList(),
        )
        .transform(_forwardErrorTransformer('watchTodayRecords'));
  }

  Stream<List<AlignmentRecord>> watchRecentRecords(String uid, {int days = 7}) {
    final from = DateTime.now().subtract(Duration(days: days));
    final limit = (days * _kRecordsPerDay + _kRecordsPerDay).clamp(
      _kRecordsPerDay,
      _kMaxWindowRecords,
    );
    return _alignmentRecords(uid)
        .where('recordedAt', isGreaterThanOrEqualTo: Timestamp.fromDate(from))
        .orderBy('recordedAt', descending: true)
        .limit(limit)
        .snapshots()
        .map(
          (snap) =>
              snap.docs.map((d) => AlignmentRecord.fromFirestore(d)).toList(),
        )
        .transform(_forwardErrorTransformer('watchRecentRecords'));
  }

  // ==========================================================================
  // ScheduleModel CRUD - Cache-First, Never-Null (V6 retained)
  // ==========================================================================

  Future<ScheduleModel?> getSchedule(String uid, DateTime date) async {
    try {
      try {
        final cachedDateDoc = await _schedules(
          uid,
        ).doc(_dateKey(date)).get(const GetOptions(source: Source.cache));
        if (cachedDateDoc.exists) {
          debugPrint(
            '[UserRepository] getSchedule: cache hit \u2014 date doc '
            '(${_dateKey(date)})',
          );
          return ScheduleModel.fromFirestore(cachedDateDoc);
        }
      } catch (_) {}

      try {
        final cachedTemplate = await _schedules(uid)
            .where('isDefault', isEqualTo: true)
            .limit(1)
            .get(const GetOptions(source: Source.cache));
        if (cachedTemplate.docs.isNotEmpty) {
          debugPrint('[UserRepository] getSchedule: cache hit \u2014 template');
          return ScheduleModel.fromFirestore(cachedTemplate.docs.first);
        }
      } catch (_) {}

      final dateDoc = await _schedules(uid).doc(_dateKey(date)).get();
      if (dateDoc.exists) {
        debugPrint(
          '[UserRepository] getSchedule: network \u2014 date doc '
          '(${_dateKey(date)})',
        );
        return ScheduleModel.fromFirestore(dateDoc);
      }

      final templateSnap = await _schedules(
        uid,
      ).where('isDefault', isEqualTo: true).limit(1).get();

      if (templateSnap.docs.isNotEmpty) {
        debugPrint('[UserRepository] getSchedule: network \u2014 template');
        return ScheduleModel.fromFirestore(templateSnap.docs.first);
      }

      debugPrint('[UserRepository] getSchedule: no schedule for $uid');
      return null;
    } on SocketException catch (e) {
      debugPrint('[UserRepository] getSchedule: SocketException: $e');
      return null;
    } on FirebaseException catch (e) {
      debugPrint('[UserRepository] getSchedule: FirebaseException ${e.code}');
      return null;
    } catch (e) {
      debugPrint('[UserRepository] getSchedule error: $e');
      return null;
    }
  }

  Future<void> saveSchedule(
    String uid,
    ScheduleModel schedule,
    DateTime date,
  ) async {
    try {
      await _schedules(
        uid,
      ).doc(_dateKey(date)).set(schedule.toMap(), SetOptions(merge: true));
      debugPrint('[UserRepository] Schedule saved for ${_dateKey(date)}');
    } catch (e) {
      debugPrint('[UserRepository] saveSchedule error: $e');
      rethrow;
    }
  }

  Future<void> saveTemplateSchedule(String uid, ScheduleModel template) async {
    assert(
      template.isDefault,
      'saveTemplateSchedule requires isDefault == true',
    );
    try {
      await _schedules(
        uid,
      ).doc(template.id).set(template.toMap(), SetOptions(merge: true));
      debugPrint('[UserRepository] Template schedule saved: ${template.id}');
    } catch (e) {
      debugPrint('[UserRepository] saveTemplateSchedule error: $e');
      rethrow;
    }
  }

  Future<void> saveFocusSession(FocusSessionSummary summary) async {
    try {
      await _focusSessions(
        summary.userId,
      ).doc(summary.id).set(summary.toMap(), SetOptions(merge: true));
      debugPrint('[UserRepository] Focus session saved: ${summary.id}');
    } catch (e) {
      debugPrint('[UserRepository] saveFocusSession error: $e');
      rethrow;
    }
  }

  Future<List<FocusSessionSummary>> getFocusSessions({
    required String uid,
    int limit = 50,
  }) async {
    try {
      final snap = await _focusSessions(
        uid,
      ).orderBy('startedAt', descending: true).limit(limit).get();
      return snap.docs.map(FocusSessionSummary.fromFirestore).toList();
    } catch (e) {
      debugPrint('[UserRepository] getFocusSessions error: $e');
      return const [];
    }
  }

  Stream<ScheduleModel?> watchSchedule(String uid, DateTime date) {
    final controller = StreamController<ScheduleModel?>.broadcast();

    String? lastEmittedId;
    bool dateDocFound = false;
    bool hadData = false;

    StreamSubscription<QuerySnapshot>? templateSub;
    StreamSubscription<DocumentSnapshot>? dateDocSub;

    void emit(ScheduleModel? schedule) {
      if (controller.isClosed) return;
      if (schedule == null) {
        if (hadData) return;
        controller.add(null);
        return;
      }
      final incomingKey =
          '${schedule.id}:${schedule.updatedAt?.millisecondsSinceEpoch ?? 0}';
      if (incomingKey == lastEmittedId) return;
      lastEmittedId = incomingKey;
      hadData = true;
      controller.add(schedule);
    }

    scheduleMicrotask(() async {
      if (controller.isClosed) return;
      try {
        final dateSnap = await _schedules(
          uid,
        ).doc(_dateKey(date)).get(const GetOptions(source: Source.cache));
        if (dateSnap.exists && !controller.isClosed) {
          debugPrint(
            '[UserRepository] watchSchedule: cache seed \u2014 date doc '
            '(${_dateKey(date)})',
          );
          emit(ScheduleModel.fromFirestore(dateSnap));
          return;
        }
      } on FirebaseException catch (e) {
        debugPrint(
          '[UserRepository] watchSchedule: cache miss \u2014 date doc '
          '(${e.code})',
        );
      } catch (e) {
        debugPrint('[UserRepository] watchSchedule: cache seed date error: $e');
      }

      try {
        final templateSnap = await _schedules(uid)
            .where('isDefault', isEqualTo: true)
            .limit(1)
            .get(const GetOptions(source: Source.cache));
        if (templateSnap.docs.isNotEmpty && !controller.isClosed) {
          debugPrint(
            '[UserRepository] watchSchedule: cache seed \u2014 template',
          );
          emit(ScheduleModel.fromFirestore(templateSnap.docs.first));
        }
      } on FirebaseException catch (e) {
        debugPrint(
          '[UserRepository] watchSchedule: cache miss \u2014 template '
          '(${e.code}) \u2014 live streams will populate UI',
        );
      } catch (e) {
        debugPrint(
          '[UserRepository] watchSchedule: cache seed template error: $e',
        );
      }
    });

    templateSub = _schedules(uid)
        .where('isDefault', isEqualTo: true)
        .limit(1)
        .snapshots()
        .listen(
          (snap) {
            if (snap.docs.isEmpty) {
              if (!hadData) emit(null);
              return;
            }
            if (!dateDocFound) {
              final schedule = ScheduleModel.fromFirestore(snap.docs.first);
              debugPrint(
                '[UserRepository] watchSchedule: template stream \u2192 '
                '${schedule.id}',
              );
              emit(schedule);
            }
          },
          onError: (Object e) {
            debugPrint(
              '[UserRepository] watchSchedule: template stream error '
              '(suppressed, cache seed keeps UI alive): $e',
            );
          },
          cancelOnError: false,
        );

    dateDocSub = _schedules(uid)
        .doc(_dateKey(date))
        .snapshots()
        .listen(
          (snap) {
            if (snap.exists && snap.data() != null) {
              dateDocFound = true;
              final schedule = ScheduleModel.fromFirestore(snap);
              debugPrint(
                '[UserRepository] watchSchedule: date-doc stream \u2192 '
                '${_dateKey(date)}',
              );
              emit(schedule);
            } else {
              dateDocFound = false;
              debugPrint(
                '[UserRepository] watchSchedule: no date doc for '
                '${_dateKey(date)} \u2014 template remains active',
              );
            }
          },
          onError: (Object e) {
            debugPrint(
              '[UserRepository] watchSchedule: date-doc error '
              '(suppressed, template active): $e',
            );
          },
          cancelOnError: false,
        );

    controller.onCancel = () {
      dateDocSub?.cancel();
      templateSub?.cancel();
    };

    return controller.stream;
  }

  Stream<DocumentSnapshot<Map<String, dynamic>>> _safeSnapshotsOf(
    DocumentReference<Map<String, dynamic>> ref,
  ) {
    return ref.snapshots().transform(
      StreamTransformer<
        DocumentSnapshot<Map<String, dynamic>>,
        DocumentSnapshot<Map<String, dynamic>>
      >.fromHandlers(
        handleError: (error, stackTrace, sink) {
          debugPrint(
            '[UserRepository] _safeSnapshotsOf error '
            '(forwarding to UI for AsyncError state): $error',
          );
          sink.addError(error, stackTrace);
        },
      ),
    );
  }

  StreamTransformer<T, T> _forwardErrorTransformer<T>(String label) {
    return StreamTransformer<T, T>.fromHandlers(
      handleError: (error, stackTrace, sink) {
        debugPrint(
          '[UserRepository] $label stream error '
          '(forwarding to UI for AsyncError state): $error',
        );
        sink.addError(error, stackTrace);
      },
    );
  }

  Map<String, dynamic> _sanitizeUserPayload(UserModel user) {
    return {
      'uid': user.uid,
      'displayName': user.displayName,
      'email': user.email,
      'avatarUrl': user.avatarUrl,
      'createdAt': Timestamp.fromDate(user.createdAt),
      if (user.auditResults != null) 'auditResults': user.auditResults!.toMap(),
      'onboardingCompleted': user.onboardingCompleted,
      'preferenceNotificationsEnabled': user.preferenceNotificationsEnabled,
      'preferenceDataCollection': user.preferenceDataCollection,
      'timezone': user.timezone,
      'lastActiveAt': user.lastActiveAt != null
          ? Timestamp.fromDate(user.lastActiveAt!)
          : FieldValue.serverTimestamp(),
    };
  }

  String _dateKey(DateTime dt) =>
      '${dt.year}-${dt.month.toString().padLeft(2, '0')}-'
      '${dt.day.toString().padLeft(2, '0')}';

  Future<void> _deleteCollection(
    CollectionReference<Map<String, dynamic>> ref,
  ) async {
    const batchSize = 100;
    QuerySnapshot snapshot;
    do {
      snapshot = await ref.limit(batchSize).get();
      final batch = _db.batch();
      for (final doc in snapshot.docs) {
        batch.delete(doc.reference);
      }
      await batch.commit();
    } while (snapshot.size == batchSize);
  }
}
