// lib/services/alignment_orchestrator.dart
//
// AlignmentOrchestrator - Auth-aware lifecycle manager for [AlignmentEngine].
//
// Responsibilities:
//   * Start the engine when the user signs in.
//   * Stop and dispose it when the user signs out.
//   * Expose [runAuditCycle] for external triggers (e.g. pull-to-refresh).
//
// Usage (in main.dart or a top-level ConsumerWidget):
//
//   final orchestrator = ref.read(alignmentOrchestratorProvider);
//   orchestrator.startForUser(uid);
//
// The orchestrator is intentionally kept as a plain class (not a Riverpod
// provider) so it can be controlled from inside the Firebase auth stream
// callback without creating circular provider dependencies.
//
// NOTE: live focus inference is NOT served from here. It is owned by
// mlServiceProvider and consumed via liveFocusSnapshotProvider. The former
// getCurrentFocusSnapshot() passthrough has been removed along with the
// engine's second MLService.

import 'package:cloud_firestore/cloud_firestore.dart';
import 'package:flutter/foundation.dart';

import 'alignment_engine.dart';
import 'notification_service.dart';
import 'usage_service.dart';

class AlignmentOrchestrator {
  AlignmentOrchestrator._();
  static final AlignmentOrchestrator instance = AlignmentOrchestrator._();

  AlignmentEngine? _engine;
  String? _activeUid;

  // -- Auth-aware lifecycle ---------------------------------------------------

  Future<void> startForUser({
    required String uid,
    required UsageService usageService,
    required NotificationService notificationService,
    required FirebaseFirestore firestore,
  }) async {
    // No-op if already running for this user.
    if (_activeUid == uid && _engine != null) return;

    // Stop any previous engine (e.g. previous account).
    await stopCurrent();

    _activeUid = uid;
    _engine = AlignmentEngine(
      userId: uid,
      usageService: usageService,
      notificationService: notificationService,
      firestore: firestore,
    );

    await _engine!.start();
    debugPrint('[AlignmentOrchestrator] Engine started for uid: $uid');
  }

  Future<void> stopCurrent() async {
    _engine?.dispose();
    _engine = null;
    _activeUid = null;
    debugPrint('[AlignmentOrchestrator] Engine stopped.');
  }

  // -- On-demand audit --------------------------------------------------------

  Future<void> runAuditCycle() async {
    if (_engine == null) {
      debugPrint(
        '[AlignmentOrchestrator] runAuditCycle called but engine is null.',
      );
      return;
    }
    await _engine!.runAuditCycle();
  }

  bool get isRunning => _engine != null;
  String? get activeUid => _activeUid;
}
