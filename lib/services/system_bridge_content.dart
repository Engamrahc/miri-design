// lib/services/system_bridge_content.dart
//
// MIRI-CTX-04f — the single Dart touch point for the native content channel,
// plus an extension that hangs the missing methods off your existing
// SystemBridge so main.dart and content_evaluator.dart compile unchanged.
//
// WHY AN EXTENSION AND NOT AN EDIT TO system_bridge.dart
// Your call sites already say `bridge.getContentSignal()`. Extension methods
// resolve statically and are indistinguishable at the call site, so nothing in
// main.dart or content_evaluator.dart changes except the import line.
//
// ONE RULE: if you later move any of these INTO SystemBridge itself, delete it
// from here in the same commit. A real class member always wins over an
// extension member — a duplicate does not error, it silently shadows, and you
// end up debugging the wrong body.
//
// This file REPLACES content_bridge.dart. Delete that file if you copied it in.

import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';

import '../models/content_signal.dart';
import 'system_bridge.dart'; // <-- adjust if your SystemBridge lives elsewhere

/// Every native content call in the app goes through here. Providers, the
/// evaluator, and the SystemBridge extension below are all thin callers.
///
/// Channel names match MainActivity.kt. No call throws: a dead channel or a
/// background isolate returns empty/false/'', because a crash in a diagnostics
/// path is worse than a blank one.
class ContentChannel {
  ContentChannel._();

  static const MethodChannel _method = MethodChannel(
    'com.example.ecm/accessibility',
  );

  static const EventChannel _events = EventChannel(
    'com.example.ecm/content_events',
  );

  // ── Reads ─────────────────────────────────────────────────────────────────

  /// Raw diagnostic map from MiriContentExtractor.getSignalMetadata().
  /// Keys: enabled, probeEnabled, prefsLoaded, a11yConnected, a11yLastEventAgeMs,
  /// packageName, surface, evaluableSurface, title, hasTitle, titleHash,
  /// titleLength, source, capturedAt, ageMs, extractionAttempts, extractionHits,
  /// lastDurationMs, lastNodesVisited, lastSkipReason, lastSkipPackage,
  /// lastSkipAgeMs, noiseRulesVersion.
  static Future<Map<String, dynamic>> rawSignal() async {
    try {
      final raw = await _method.invokeMethod<Map<Object?, Object?>>(
        'getContentSignal',
      );
      if (raw == null) return <String, dynamic>{};
      return raw.map((k, v) => MapEntry(k.toString(), v));
    } on PlatformException catch (e) {
      debugPrint('[CTX] getContentSignal failed: ${e.code} ${e.message}');
      return <String, dynamic>{};
    } on MissingPluginException {
      // Background isolate — MainActivity's handler does not exist here.
      return <String, dynamic>{};
    }
  }

  /// The same call, parsed. Prefer this everywhere except legacy debug prints.
  static Future<MiriContentSignal> signal() async {
    final map = await rawSignal();
    if (map.isEmpty) return MiriContentSignal.empty;
    return MiriContentSignal.fromMap(map);
  }

  /// The gate that decides what may leave the device.
  /// Returns '' unless: opt-in is on, the capture is under 5 minutes old, and
  /// the surface is evaluable (WATCH_EXPANDED, SHORTS, or Chrome). That is what
  /// keeps an advertiser's name or a feed heading out of the cloud call.
  static Future<String> titleForEvaluation() async {
    final s = await signal();
    return s.worthEvaluating ? s.title : '';
  }

  /// Unfiltered native read — gated on opt-in only, not on age or surface.
  static Future<String> titleRaw() async {
    try {
      return await _method.invokeMethod<String>('getContentTitle') ?? '';
    } catch (_) {
      return '';
    }
  }

  /// {connected: bool, lastEventAgeMs: int}. Granted-in-Settings and
  /// actually-connected are different facts; ColorOS kills the service and
  /// leaves the toggle on.
  static Future<Map<String, dynamic>> serviceHealth() async {
    try {
      final raw = await _method.invokeMethod<Map<Object?, Object?>>(
        'isServiceConnected',
      );
      if (raw == null) return {'connected': false, 'lastEventAgeMs': -1};
      return raw.map((k, v) => MapEntry(k.toString(), v));
    } catch (_) {
      return {'connected': false, 'lastEventAgeMs': -1};
    }
  }

  /// MIRI-CTX-04i — the apps the user has allowed MIRI to read titles from.
  /// Seeded natively with YouTube, TikTok and Chrome on first run, then
  /// whatever the student sets in "Re-categorise your apps".
  static Future<Set<String>> readablePackages() async {
    try {
      final list = await _method.invokeMethod<List<Object?>>(
        'getContentPackages',
      );
      return (list ?? const []).map((e) => e.toString()).toSet();
    } catch (e) {
      debugPrint('[CTX] getContentPackages failed: $e');
      return const {};
    }
  }

  /// Replaces the readable-app set. Removing an app clears any title already
  /// held from it natively — revoking consent takes effect immediately, not at
  /// the next extraction.
  static Future<void> setReadablePackages(Set<String> packages) async {
    try {
      await _method.invokeMethod('setContentPackages', {
        'packages': packages.toList(),
      });
    } catch (e) {
      debugPrint('[CTX] setContentPackages failed: $e');
    }
  }

  // ── Writes ────────────────────────────────────────────────────────────────

  /// Master opt-in — the "Cloud AI Context (Experimental)" toggle. Persisted
  /// natively now, so it survives process death and is reloaded by
  /// MiriAccessibilityService.onServiceConnected. Returns what native holds.
  static Future<bool> setAwareness(bool enabled) async {
    try {
      return await _method.invokeMethod<bool>('setContentAwarenessEnabled', {
            'enabled': enabled,
          }) ??
          false;
    } catch (e) {
      debugPrint('[CTX] setContentAwarenessEnabled failed: $e');
      return false;
    }
  }

  static Future<bool> isAwarenessEnabled() async {
    try {
      return await _method.invokeMethod<bool>('isContentAwarenessEnabled') ??
          false;
    } catch (_) {
      return false;
    }
  }

  /// DEVELOPMENT ONLY — dumps view IDs, bounds and screen text to logcat.
  /// Deliberately not persisted natively. Leave false in anything you hand in.
  static Future<bool> setProbe(bool enabled) async {
    try {
      return await _method.invokeMethod<bool>('setContentProbeEnabled', {
            'enabled': enabled,
          }) ??
          false;
    } catch (e) {
      debugPrint('[CTX] setContentProbeEnabled failed: $e');
      return false;
    }
  }

  static Future<void> clear() async {
    try {
      await _method.invokeMethod('clearContentState');
    } catch (_) {}
  }

  // ── Push ──────────────────────────────────────────────────────────────────

  /// Fires when the native extractor captures a NEW title. Timestamp only —
  /// no screen text rides the broadcast bus. Listeners re-read [signal].
  static Stream<int> changes() => _events
      .receiveBroadcastStream()
      .map((event) {
        if (event is Map && event['timestamp'] is int) {
          return event['timestamp'] as int;
        }
        return DateTime.now().millisecondsSinceEpoch;
      })
      .handleError((Object e) {
        debugPrint('[CTX] content_events error: $e');
      });
}

/// The methods your existing code already calls, plus the useful extras.
/// Pure delegation — no second implementation to drift out of sync.
extension SystemBridgeContent on SystemBridge {
  Future<Map<String, dynamic>> getContentSignal() => ContentChannel.rawSignal();

  Future<MiriContentSignal> getContentSignalTyped() => ContentChannel.signal();

  Future<String> readTitleForEvaluation() =>
      ContentChannel.titleForEvaluation();

  Future<String> getContentTitleRaw() => ContentChannel.titleRaw();

  Future<bool> setContentAwarenessEnabled(bool enabled) =>
      ContentChannel.setAwareness(enabled);

  Future<bool> isContentAwarenessEnabled() =>
      ContentChannel.isAwarenessEnabled();

  Future<bool> setContentProbeEnabled(bool enabled) =>
      ContentChannel.setProbe(enabled);

  Future<void> clearContentState() => ContentChannel.clear();

  Future<Map<String, dynamic>> isAccessibilityServiceConnected() =>
      ContentChannel.serviceHealth();

  Future<Set<String>> getContentPackages() => ContentChannel.readablePackages();

  Future<void> setContentPackages(Set<String> packages) =>
      ContentChannel.setReadablePackages(packages);

  Stream<int> contentTitleChanges() => ContentChannel.changes();
}
