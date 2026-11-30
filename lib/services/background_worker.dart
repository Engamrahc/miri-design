// lib/services/background_worker.dart
//
// MIRI Background Worker - Phase 3 (consumer build).
//
// -- What this file is responsible for now ------------------------------------
// One job: every 15 minutes, in a Workmanager-scheduled isolate, run a single
// alignment-audit cycle so the in-app focus state stays current even when the
// user is not in the foreground. The audit writes to the per-user
// `users/{uid}/focusRecords` collection - the same collection the Reflect
// tab reads from. No other Firestore collections are written.
//
// -- What was removed (and why) -----------------------------------------------
// The previous incarnation of this file also wrote ~100 rows per user per day
// into a top-level `miriMLSamples` collection to seed ML training. That
// pipeline has been moved to a separate "MIRI Data Logger APK" which the
// research team distributes only to pilot participants. The consumer app must
// not exfiltrate raw usage logs, both for privacy reasons (Chapter 1's
// privacy-first commitment) and for the simple engineering reason that ML
// labels - "Deep Work", "Shallow Work", "At-Risk", "Distracted" - are
// research artefacts that have no place in a student's mental model.
//
// -- Hardening retained from the previous version -----------------------------
//   1. Never returns false. Workmanager treats false as "retry aggressively";
//      under ColorOS's misbehaving-app governor a retry storm permanently
//      cancels the periodic registration. We always return true and rely on
//      the next scheduled fire.
//   2. Bounded top-level timeout (45 s) below the Android Doze ceiling.
//   3. runZonedGuarded swallows uncaught async errors so they cannot escape
//      into the Workmanager isolate.
//   4. Each step is independently try/caught: a Firebase init failure does
//      not block the audit; a notification-service failure does not either.
//   5. kIsWeb short-circuits on every public method - the underlying
//      Workmanager plugin probes dart:io and throws on web.

import 'dart:async';
import 'dart:ui';

import 'package:cloud_firestore/cloud_firestore.dart';
import 'package:firebase_auth/firebase_auth.dart';
import 'package:firebase_core/firebase_core.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/widgets.dart';
import 'package:workmanager/workmanager.dart';

import '../firebase_options.dart';
import '../services/alignment_service.dart';
import '../services/notification_service.dart';
import '../services/usage_service.dart';

// -----------------------------------------------------------------------------
// Task identifiers
// -----------------------------------------------------------------------------

const String kAlignmentAuditTask = 'miri.alignment_audit';
const String kAlignmentAuditTag = 'miri.alignment_audit.tag';

// -----------------------------------------------------------------------------
// Timeouts
// -----------------------------------------------------------------------------

/// Outer wall-clock budget per fire. Android can kill a background isolate
/// under Doze well before its own 10-minute ceiling; 45 s leaves comfortable
/// headroom for slow networks while never approaching the platform deadline.
const _kTaskTimeout = Duration(seconds: 45);

/// Firebase init can stall for surprisingly long on cold start when GMS is
/// updating in the background. Bounded so the worker never wedges.
const _kFirebaseInitTimeout = Duration(seconds: 10);

/// Audit cycle ceiling - must complete within this window or the audit is
/// abandoned and we wait for the next fire.
const _kAuditTimeout = Duration(seconds: 25);

// -----------------------------------------------------------------------------
// callbackDispatcher - Workmanager isolate entry point
// -----------------------------------------------------------------------------

@pragma('vm:entry-point')
void callbackDispatcher() {
  Workmanager().executeTask((taskName, inputData) async {
    // Step 0 - bind the Flutter engine inside the isolate. If this fails,
    // nothing else in the dispatcher can run; bail out cleanly.
    try {
      WidgetsFlutterBinding.ensureInitialized();
      DartPluginRegistrant.ensureInitialized();
    } catch (e) {
      debugPrint('[BgWorker] ? Binding init failed: $e \u2014 returning true');
      return true;
    }

    debugPrint('[BgWorker] ? $taskName started');

    final completer = Completer<bool>();

    // runZonedGuarded catches any async error that escapes our try/catches
    // below. Without this, an uncaught microtask error would escape the
    // isolate and Workmanager would interpret it as a retry signal.
    runZonedGuarded(
      () async {
        try {
          final success = await _executeWithTimeout(taskName, inputData);
          if (!completer.isCompleted) completer.complete(success);
        } on TimeoutException {
          debugPrint(
            '[BgWorker] ? $taskName exceeded '
            '${_kTaskTimeout.inSeconds}s \u2014 returning true to suppress retry.',
          );
          if (!completer.isCompleted) completer.complete(true);
        } catch (e, st) {
          debugPrint('[BgWorker] ? Unhandled error: $e');
          debugPrint(st.toString());
          if (!completer.isCompleted) completer.complete(true);
        }
      },
      (error, stack) {
        debugPrint('[BgWorker] ? Zone-guarded error: $error');
        debugPrint(stack.toString());
        if (!completer.isCompleted) completer.complete(true);
      },
    );

    final result = await completer.future;
    debugPrint('[BgWorker] \u00A6 $taskName finished \u2014 result=$result');
    return result;
  });
}

// -----------------------------------------------------------------------------
// Bounded execution wrapper
// -----------------------------------------------------------------------------

Future<bool> _executeWithTimeout(
  String taskName,
  Map<String, dynamic>? inputData,
) {
  return Future<bool>(() async {
    // -- Step 1: Firebase init (idempotent) ----------------------------------
    try {
      await Firebase.initializeApp(
        options: DefaultFirebaseOptions.currentPlatform,
      ).timeout(_kFirebaseInitTimeout);
      debugPrint('[BgWorker] Step 1 ? Firebase ready');
    } on TimeoutException {
      debugPrint(
        '[BgWorker] Step 1 ? Firebase init timed out \u2014 abort cycle.',
      );
      return true;
    } on FirebaseException catch (e) {
      if (e.code == 'duplicate-app') {
        debugPrint('[BgWorker] Step 1 ? Firebase already initialised');
      } else {
        debugPrint(
          '[BgWorker] Step 1 ? FirebaseException ${e.code}: ${e.message} '
          '\u2014 continuing optimistically.',
        );
      }
    } catch (e) {
      debugPrint('[BgWorker] Step 1 ? Unexpected Firebase error: $e');
    }

    // -- Step 2: NotificationService - non-fatal if init fails ---------------
    try {
      await NotificationService.instance
          .initialize(isBackground: true)
          .timeout(const Duration(seconds: 5));
      debugPrint('[BgWorker] Step 2 ? NotificationService ready');
    } catch (e) {
      debugPrint('[BgWorker] Step 2 ? NotificationService init failed: $e');
    }

    // -- Step 3: Auth check --------------------------------------------------
    String? uid;
    try {
      uid = FirebaseAuth.instance.currentUser?.uid;
    } catch (e) {
      debugPrint('[BgWorker] Step 3 ? Auth read error: $e');
      return true;
    }

    if (uid == null || uid.isEmpty) {
      debugPrint('[BgWorker] Step 3 ? No authenticated user \u2014 skipping.');
      return true;
    }
    debugPrint('[BgWorker] Step 3 ? uid=$uid');

    // -- Step 4: Dispatch ----------------------------------------------------
    switch (taskName) {
      case kAlignmentAuditTask:
        await _runBackgroundAudit(uid);
        break;
      default:
        debugPrint('[BgWorker] ? Unknown task: $taskName');
    }

    return true;
  }).timeout(_kTaskTimeout);
}

// -----------------------------------------------------------------------------
// _runBackgroundAudit
//
// Builds a transient AlignmentService for this isolate, runs one audit cycle,
// and returns. The service is disposable: AlignmentService internally cancels
// any pending timers on dispose, so the isolate exits cleanly when this
// function returns.
// -----------------------------------------------------------------------------

Future<void> _runBackgroundAudit(String uid) async {
  debugPrint('[BgWorker] _runBackgroundAudit: building services\u2026');

  final firestore = FirebaseFirestore.instance;
  final usageService = UsageService();
  final notificationService = NotificationService.instance;

  final alignmentService = AlignmentService(
    usageService: usageService,
    notificationService: notificationService,
    firestore: firestore,
    userId: uid,
  );

  try {
    await alignmentService.runImmediateAudit().timeout(_kAuditTimeout);
    debugPrint('[BgWorker] ? alignment audit complete for uid=$uid');
  } on TimeoutException {
    debugPrint(
      '[BgWorker] ? alignment audit timed out '
      '(${_kAuditTimeout.inSeconds}s) \u2014 non-fatal, will retry next cycle.',
    );
  } catch (e, st) {
    debugPrint('[BgWorker] ? alignment audit error (non-fatal): $e');
    debugPrint(st.toString());
  } finally {
    alignmentService.dispose();
  }
}

// -----------------------------------------------------------------------------
// BackgroundWorker public API
// -----------------------------------------------------------------------------

class BackgroundWorker {
  BackgroundWorker._();
  static final BackgroundWorker instance = BackgroundWorker._();

  bool _initialized = false;

  /// Initialises the platform-native scheduler. No-op on web/desktop where
  /// Workmanager has no binding.
  Future<void> initialize() async {
    if (_initialized) return;

    if (kIsWeb) {
      _initialized = true;
      debugPrint('[BackgroundWorker] No-op on web target.');
      return;
    }

    try {
      await Workmanager().initialize(callbackDispatcher);
      _initialized = true;
      debugPrint('[BackgroundWorker] Initialized.');
    } catch (e) {
      // Plugin bind failures (most commonly under ColorOS aggressive battery
      // management) are non-fatal for the foreground demo flow. Mark the
      // worker initialised so downstream call sites do not assert.
      _initialized = true;
      debugPrint('[BackgroundWorker] initialize() failed (non-fatal): $e');
    }
  }

  Future<void> registerAuditTask({
    ExistingPeriodicWorkPolicy policy = ExistingPeriodicWorkPolicy.keep,
  }) async {
    if (kIsWeb) {
      debugPrint('[BackgroundWorker] registerAuditTask skipped on web.');
      return;
    }

    _assertInitialized();
    try {
      await Workmanager().registerPeriodicTask(
        kAlignmentAuditTask,
        kAlignmentAuditTask,
        tag: kAlignmentAuditTag,
        frequency: const Duration(minutes: 15),
        flexInterval: const Duration(minutes: 10),
        constraints: Constraints(
          networkType: NetworkType.connected,
          requiresBatteryNotLow: false,
          requiresCharging: false,
          requiresDeviceIdle: false,
          requiresStorageNotLow: false,
        ),
        existingWorkPolicy: policy,
        backoffPolicy: BackoffPolicy.linear,
        backoffPolicyDelay: const Duration(minutes: 5),
        inputData: const {'version': 2},
      );
      debugPrint('[BackgroundWorker] Audit task registered.');
    } catch (e) {
      debugPrint('[BackgroundWorker] registerAuditTask error: $e');
      rethrow;
    }
  }

  Future<void> cancelAuditTask() async {
    if (kIsWeb) return;
    try {
      await Workmanager().cancelByTag(kAlignmentAuditTag);
      debugPrint('[BackgroundWorker] Audit task cancelled.');
    } catch (e) {
      debugPrint('[BackgroundWorker] cancelAuditTask error: $e');
    }
  }

  Future<void> cancelAll() async {
    if (kIsWeb) return;
    try {
      await Workmanager().cancelAll();
      debugPrint('[BackgroundWorker] All tasks cancelled.');
    } catch (e) {
      debugPrint('[BackgroundWorker] cancelAll error: $e');
    }
  }

  void _assertInitialized() {
    assert(
      _initialized,
      'BackgroundWorker.initialize() must be called before registering tasks.',
    );
  }
}
