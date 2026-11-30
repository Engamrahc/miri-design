// lib/core/ui/focus_copy.dart
//
// Display layer for model output classes.
//
// The 4 class names in scaler_params.json ("Deep Work", "Shallow Work",
// "Distracted", "At-Risk") remain UNCHANGED in the model, in Firestore, and in
// the thesis paper. Only the student-facing string changes. This file IS the
// mapping table to show the panel when asked about the rename.
//
// Severity ordering is preserved: atRisk (concerned/orange) reads gentler than
// distracted (alert/red).

import '../../services/ml_service.dart';

extension MiriFocusClassDisplay on MiriFocusClass {
  /// Student-facing label. Never show the raw class name in the UI.
  String get displayLabel => switch (this) {
    MiriFocusClass.deepWork => 'Locked in',
    MiriFocusClass.shallowWork => 'Ticking along',
    MiriFocusClass.atRisk => 'Starting to drift',
    MiriFocusClass.distracted => 'Off plan',
  };

  /// One short sentence, observational not evaluative.
  String get displayBlurb => switch (this) {
    MiriFocusClass.deepWork => 'You are deep in it right now.',
    MiriFocusClass.shallowWork => 'Light tasks. Nothing wrong with that.',
    MiriFocusClass.atRisk => 'Attention is wandering a little.',
    MiriFocusClass.distracted => 'Ready to head back when you are.',
  };
}

/// Shown whenever focusClass is null or FocusState.insufficient.
const String kFocusUnknownLabel = 'Getting to know your day';
