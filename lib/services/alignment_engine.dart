// lib/services/alignment_engine.dart
//
// AlignmentEngine - Public facade over AlignmentService.
//
// This file is the bridge referenced in the project tree between the raw
// audit pipeline ([AlignmentService]) and the UI-facing live state
// ([liveAlignmentProvider] in providers.dart).
//
// NOTE: the on-device model is intentionally NOT owned here. The live
// classifier is owned by mlServiceProvider and driven by LiveFocusNotifier
// (liveFocusSnapshotProvider). A previous revision constructed a second
// MLService in this engine and eagerly loaded it on sign-in - a redundant
// native interpreter load on the cold-start path - which has been removed.
// The UI layers never import AlignmentService directly; they go through this
// engine or through Riverpod providers.

import 'package:cloud_firestore/cloud_firestore.dart';
import 'package:flutter/foundation.dart';

import 'alignment_service.dart';
import 'notification_service.dart';
import 'usage_service.dart';

class AlignmentEngine {
  AlignmentEngine({
    required String userId,
    required UsageService usageService,
    required NotificationService notificationService,
    required FirebaseFirestore firestore,
  }) : _alignmentService = AlignmentService(
         usageService: usageService,
         notificationService: notificationService,
         firestore: firestore,
         userId: userId,
       );

  final AlignmentService _alignmentService;

  bool _started = false;

  // -- Lifecycle --------------------------------------------------------------

  Future<void> start() async {
    if (_started) return;
    _started = true;

    _alignmentService.startAuditLoop();
    debugPrint('[AlignmentEngine] Started (audit loop initialised).');
  }

  void stop() {
    _alignmentService.stopAuditLoop();
    _started = false;
    debugPrint('[AlignmentEngine] Stopped.');
  }

  void dispose() => stop();

  // -- On-demand audit --------------------------------------------------------

  /// Runs a single audit cycle immediately (e.g. on user refresh).
  Future<void> runAuditCycle() => _alignmentService.runImmediateAudit();
}
