import 'package:flutter/services.dart';
import 'package:flutter/foundation.dart';

class SystemBridge {
  static final SystemBridge instance = SystemBridge._();
  SystemBridge._();

  static const MethodChannel _overlayChannel = MethodChannel('com.example.ecm/overlay');
  static const MethodChannel _foregroundChannel = MethodChannel('com.example.ecm/foreground');
  static const MethodChannel _accessibilityChannel = MethodChannel('com.example.ecm/accessibility');

  // MIRI-RT-01 - native push channel for foreground-app changes.
  static const EventChannel _appEventsChannel = EventChannel(
    'com.example.ecm/app_events',
  );

  Stream<AppSwitchEvent>? _appSwitches;

  /// Fires the instant MiriAccessibilityService sees a new foreground package.
  ///
  /// Broadcast so several listeners (the classifier notifier and the ambient
  /// sampler) can share one native subscription; the receiver on the Kotlin
  /// side is registered on first listen and torn down on last cancel.
  ///
  /// Errors are swallowed to a debug line rather than surfaced: if the
  /// accessibility service is not enabled yet the stream simply never emits,
  /// and the 30 s poll continues to carry the app on its own.
  Stream<AppSwitchEvent> get appSwitchStream {
    _appSwitches ??= _appEventsChannel
        .receiveBroadcastStream()
        .map((dynamic e) => AppSwitchEvent.fromMap(e))
        .handleError((Object e) {
          debugPrint('[SystemBridge] app-switch stream error: $e');
        })
        .asBroadcastStream();
    return _appSwitches!;
  }

  /// A single consistent reading of "what is on screen and how long has it sat
  /// untouched". Returns [AmbientContext.unknown] when the accessibility
  /// service is off or has not seen a window event yet.
  Future<AmbientContext> getAmbientContext() async {
    try {
      final result = await _accessibilityChannel
          .invokeMethod<Map<Object?, Object?>>('getAmbientContext');
      if (result == null) return AmbientContext.unknown();
      return AmbientContext.fromMap(result);
    } catch (e) {
      debugPrint('[SystemBridge] Error reading ambient context: $e');
      return AmbientContext.unknown();
    }
  }

  Future<bool> checkOverlayPermission() async {
    try {
      final result = await _overlayChannel.invokeMethod<bool>('checkPermission');
      return result ?? false;
    } catch (e) {
      debugPrint('[SystemBridge] Error checking overlay permission: $e');
      return false;
    }
  }

  Future<void> requestOverlayPermission() async {
    try {
      await _overlayChannel.invokeMethod('requestPermission');
    } catch (e) {
      debugPrint('[SystemBridge] Error requesting overlay permission: $e');
    }
  }

  Future<bool> checkAccessibilityPermission() async {
    try {
      final result = await _accessibilityChannel.invokeMethod<bool>('checkPermission');
      return result ?? false;
    } catch (e) {
      debugPrint('[SystemBridge] Error checking accessibility permission: $e');
      return false;
    }
  }

  Future<void> startAgentService() async {
    try {
      await _foregroundChannel.invokeMethod('startService');
    } catch (e) {
      debugPrint('[SystemBridge] Error starting foreground service: $e');
    }
  }

  Future<void> stopAgentService() async {
    try {
      await _foregroundChannel.invokeMethod('stopService');
    } catch (e) {
      debugPrint('[SystemBridge] Error stopping foreground service: $e');
    }
  }

  Future<void> startOverlay() async {
    try {
      await _overlayChannel.invokeMethod('startOverlay');
    } catch (e) {
      debugPrint('[SystemBridge] Error starting overlay: $e');
    }
  }

  Future<void> stopOverlay() async {
    try {
      await _overlayChannel.invokeMethod('stopOverlay');
    } catch (e) {
      debugPrint('[SystemBridge] Error stopping overlay: $e');
    }
  }

  Future<void> updateOverlayEmotion(String emotionName) async {
    try {
      await _overlayChannel.invokeMethod('updateEmotion', {'emotion': emotionName});
    } catch (e) {
      debugPrint('[SystemBridge] Error updating emotion: $e');
    }
  }
}

// =============================================================================
// MIRI-RT-01 / MIRI-IDLE-02 - native ambient value types
//
// Both carry package names and elapsed milliseconds only. No window titles, no
// text content, no URLs: nothing here can identify WHAT the student is reading,
// only THAT the screen has not been touched. That boundary is the thesis's
// privacy-first claim expressed in the type system.
// =============================================================================

class AppSwitchEvent {
  const AppSwitchEvent({
    required this.packageName,
    required this.previousPackage,
    required this.at,
    required this.idleMs,
  });

  final String packageName;
  final String previousPackage;
  final DateTime at;
  final int idleMs;

  factory AppSwitchEvent.fromMap(dynamic raw) {
    final map = (raw as Map).cast<Object?, Object?>();
    final ts = (map['timestamp'] as num?)?.toInt();
    return AppSwitchEvent(
      packageName: (map['packageName'] as String?) ?? '',
      previousPackage: (map['previousPackage'] as String?) ?? '',
      at: ts == null
          ? DateTime.now()
          : DateTime.fromMillisecondsSinceEpoch(ts),
      idleMs: (map['idleMs'] as num?)?.toInt() ?? -1,
    );
  }

  @override
  String toString() =>
      'AppSwitchEvent($previousPackage -> $packageName, idle=${idleMs}ms)';
}

class AmbientContext {
  const AmbientContext({
    required this.packageName,
    required this.idleMs,
    required this.capturedAt,
  });

  final String packageName;

  /// Milliseconds since the last click / scroll / text change in
  /// [packageName]. -1 when the accessibility service has never seen an
  /// interaction for it.
  final int idleMs;
  final DateTime capturedAt;

  factory AmbientContext.unknown() =>
      AmbientContext(packageName: '', idleMs: -1, capturedAt: DateTime.now());

  factory AmbientContext.fromMap(Map<Object?, Object?> map) {
    final captured = (map['capturedAt'] as num?)?.toInt();
    return AmbientContext(
      packageName: (map['packageName'] as String?) ?? '',
      idleMs: (map['idleMs'] as num?)?.toInt() ?? -1,
      capturedAt: captured == null
          ? DateTime.now()
          : DateTime.fromMillisecondsSinceEpoch(captured),
    );
  }

  bool get isKnown => packageName.isNotEmpty && idleMs >= 0;

  Duration get idle => Duration(milliseconds: idleMs < 0 ? 0 : idleMs);

  @override
  String toString() => 'AmbientContext($packageName, idle=${idleMs}ms)';
}
