// lib/providers/usage_summary_providers.dart
//
// Day-scoped usage summary for the Reflect donut.
//
// SEPARATION OF CONCERNS (UX-04): the classifier's observation window stays at
// 5 minutes (MLService._kObservationWindow) because that is what the training
// logger wrote - changing it would reintroduce train/serve skew. Reflection is
// a different job with a different window, so it gets its own provider.
//
// Window: local midnight -> now. NOT a rolling 24 h, so the figures reconcile
// with the day-keyed Firestore documents, the week snapshot, and Android's own
// Digital Wellbeing screen.

import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../services/usage_service.dart';
import 'providers.dart';

/// Foreground usage for TODAY, refreshed on the shared minute tick.
final todayUsageProvider = FutureProvider.autoDispose<List<RawAppUsage>>((
  ref,
) async {
  ref.watch(minuteTickProvider);
  final service = ref.watch(usageServiceProvider);
  return service.fetchRaw(UsageWindow.today);
});
