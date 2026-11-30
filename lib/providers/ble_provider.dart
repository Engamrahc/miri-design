// lib/providers/ble_provider.dart
//
// MIRI Buddy - Bluetooth Low Energy state architecture.

import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

// -----------------------------------------------------------------------------
// Public types
// -----------------------------------------------------------------------------

sealed class BleState {
  const BleState();
}

class BleDisconnected extends BleState {
  const BleDisconnected({this.lastError});
  final String? lastError;
}

class BleScanning extends BleState {
  const BleScanning({this.discovered = const []});
  final List<BuddyDevice> discovered;
}

class BleConnecting extends BleState {
  const BleConnecting({required this.target});
  final BuddyDevice target;
}

class BleConnected extends BleState {
  const BleConnected({required this.device, this.batteryPercent, this.rssi});

  final BuddyDevice device;
  final int? batteryPercent;
  final int? rssi;

  BleConnected copyWith({int? batteryPercent, int? rssi}) => BleConnected(
    device: device,
    batteryPercent: batteryPercent ?? this.batteryPercent,
    rssi: rssi ?? this.rssi,
  );
}

class BuddyDevice {
  const BuddyDevice({required this.id, required this.name, required this.rssi});

  final String id;
  final String name;
  final int rssi;

  @override
  bool operator ==(Object other) =>
      identical(this, other) || (other is BuddyDevice && other.id == id);

  @override
  int get hashCode => id.hashCode;
}

/// Commands the Flutter application can send to the ESP32-S3.
sealed class BuddyCommand {
  const BuddyCommand();
}

/// Direct emotion command: sends emotion index 0-5 to ESP32.
/// Wire format (MIRI-BOOTH-01): ONE byte [emotionIndex] on characteristic
/// 0x2A37 when the firmware exposes it (MIRI_Buddy_State_Display.ino), else
/// legacy Nordic UART [0x01, emotionIndex]. See flutter_blue_plus_transport.dart.
class TriggerEmotionCommandDirect extends BuddyCommand {
  const TriggerEmotionCommandDirect(this.esp32EmotionIndex);
  final int esp32EmotionIndex; // 0-5, must match ESP32 enum order
}

class TriggerLedCommand extends BuddyCommand {
  const TriggerLedCommand({required this.pattern, required this.intensity});
  final LedPattern pattern;
  final double intensity;
}

class TriggerServoCommand extends BuddyCommand {
  const TriggerServoCommand({required this.intensity});
  final MovementIntensity intensity;
}

class TriggerVibrationCommand extends BuddyCommand {
  const TriggerVibrationCommand({required this.durationMs});
  final int durationMs;
}

class IdleCommand extends BuddyCommand {
  const IdleCommand();
}

/// PILOT-HW-01 - session clock for the robot's timer view (firmware 2.9+).
/// Wire format: [0x05, mode, round, rounds, secHi, secLo, lenHi, lenLo].
/// Modes: see RobotClockMode in robot_sync.dart. Older firmware ignores it.
class SessionTimerCommand extends BuddyCommand {
  const SessionTimerCommand({
    required this.mode,
    this.round = 0,
    this.rounds = 0,
    this.seconds = 0,
    this.lengthSeconds = 0,
  });
  final int mode;
  final int round;
  final int rounds;
  final int seconds;
  final int lengthSeconds;
}

/// PILOT-HW-02 - short reaction on the robot face (firmware 2.9+).
/// Wire format: [0x06, id], id = MiriReaction.index. Older firmware ignores it.
class ReactionCommand extends BuddyCommand {
  const ReactionCommand(this.reactionId);
  final int reactionId;
}

enum LedPattern { pulse, blink, solid, off }

enum MovementIntensity { gentle, moderate, strong }

// -----------------------------------------------------------------------------
// Transport abstraction
// -----------------------------------------------------------------------------

abstract class MiriBleTransport {
  Stream<List<BuddyDevice>> startScan({Duration timeout});
  Future<void> stopScan();
  Future<void> connect(BuddyDevice device);
  Future<void> disconnect();
  Future<void> sendCommand(BuddyCommand command);
  Stream<BuddyTelemetry> get telemetryStream;
}

// B1 FIX - BuddyTelemetry updated with linkDropped flag
class BuddyTelemetry {
  const BuddyTelemetry({
    this.batteryPercent,
    this.rssi,
    this.linkDropped = false,
    this.petEvent = false,
  });

  /// MIRI-SYNC-01: the Buddy's TTP223 head pad was touched (telemetry byte 1).
  final bool petEvent;

  final int? batteryPercent;
  final int? rssi;

  /// True when the transport detected an unsolicited disconnect (link loss,
  /// device power-off). BleNotifier reacts by transitioning to
  /// BleDisconnected so the UI never lies about connection state.
  final bool linkDropped;
}

// -----------------------------------------------------------------------------
// Mock transport
// -----------------------------------------------------------------------------

class MockMiriBleTransport implements MiriBleTransport {
  static const _kFakeDevice = BuddyDevice(
    id: 'mock-buddy-001',
    name: 'MIRI Buddy',
    rssi: -52,
  );

  StreamController<List<BuddyDevice>>? _scanController;
  Timer? _scanTimer;
  Timer? _telemetryTimer;

  final _telemetryController = StreamController<BuddyTelemetry>.broadcast();

  bool _connected = false;

  @override
  Stream<List<BuddyDevice>> startScan({
    Duration timeout = const Duration(seconds: 8),
  }) {
    _scanController?.close();
    _scanController = StreamController<List<BuddyDevice>>();

    scheduleMicrotask(() {
      _scanController?.add(const []);
    });

    _scanTimer = Timer(const Duration(milliseconds: 1500), () {
      _scanController?.add(const [_kFakeDevice]);
    });

    Timer(timeout, () {
      _scanController?.close();
      _scanController = null;
    });

    return _scanController!.stream;
  }

  @override
  Future<void> stopScan() async {
    _scanTimer?.cancel();
    _scanTimer = null;
    await _scanController?.close();
    _scanController = null;
  }

  @override
  Future<void> connect(BuddyDevice device) async {
    await Future<void>.delayed(const Duration(seconds: 2));
    _connected = true;

    int simulatedBattery = 87;
    _telemetryController.add(
      BuddyTelemetry(batteryPercent: simulatedBattery, rssi: device.rssi),
    );
    _telemetryTimer = Timer.periodic(const Duration(seconds: 60), (_) {
      simulatedBattery = (simulatedBattery - 1).clamp(0, 100);
      if (!_telemetryController.isClosed) {
        _telemetryController.add(
          BuddyTelemetry(batteryPercent: simulatedBattery, rssi: device.rssi),
        );
      }
    });
  }

  @override
  Future<void> disconnect() async {
    _connected = false;
    _telemetryTimer?.cancel();
    _telemetryTimer = null;
  }

  @override
  Future<void> sendCommand(BuddyCommand command) async {
    if (!_connected) {
      throw StateError('sendCommand called while disconnected');
    }
    await Future<void>.delayed(const Duration(milliseconds: 40));
    debugPrint('[MockBLE] \u2192 ${_describeCommand(command)}');
  }

  @override
  Stream<BuddyTelemetry> get telemetryStream => _telemetryController.stream;

  String _describeCommand(BuddyCommand cmd) => switch (cmd) {
    TriggerEmotionCommandDirect(:final esp32EmotionIndex) =>
      'EMOTION $esp32EmotionIndex',
    TriggerLedCommand(:final pattern, :final intensity) =>
      'LED ${pattern.name} @ ${(intensity * 100).round()}%',
    TriggerServoCommand(:final intensity) => 'SERVO ${intensity.name}',
    TriggerVibrationCommand(:final durationMs) => 'VIB ${durationMs}ms',
    IdleCommand() => 'IDLE',
    SessionTimerCommand(:final mode, :final seconds) =>
      'CLOCK mode=$mode ${seconds}s',
    ReactionCommand(:final reactionId) => 'REACTION $reactionId',
  };
}

// -----------------------------------------------------------------------------
// State notifier
// -----------------------------------------------------------------------------

class BleNotifier extends StateNotifier<BleState> {
  BleNotifier(this._transport) : super(const BleDisconnected()) {
    _telemetrySub = _transport.telemetryStream.listen(_onTelemetry);
  }

  final MiriBleTransport _transport;

  StreamSubscription<List<BuddyDevice>>? _scanSub;
  StreamSubscription<BuddyTelemetry>? _telemetrySub;

  int _generation = 0;

  // B3 FIX - startScan subscription handles stream onError
  Future<void> startScan() async {
    if (state is BleConnected) {
      debugPrint('[BleNotifier] startScan ignored \u2014 already connected');
      return;
    }
    final gen = ++_generation;
    await _scanSub?.cancel();
    state = const BleScanning();

    _scanSub = _transport.startScan().listen(
      (devices) {
        if (gen != _generation || !mounted) return;
        state = BleScanning(discovered: devices);
      },
      onError: (Object e) {
        if (gen != _generation || !mounted) return;
        state = BleDisconnected(
          lastError: e is StateError
              ? e.message
              : 'Couldn\u2019t start scanning: $e',
        );
      },
      onDone: () {
        if (gen != _generation || !mounted) return;
        if (state is BleScanning && (state as BleScanning).discovered.isEmpty) {
          state = const BleDisconnected(
            lastError:
                'No MIRI Buddy found nearby. Make sure it is powered on.',
          );
        }
      },
    );
  }

  Future<void> stopScan() async {
    _generation++;
    await _scanSub?.cancel();
    await _transport.stopScan();
    if (mounted && state is BleScanning) {
      state = const BleDisconnected();
    }
  }

  Future<void> connect(BuddyDevice device) async {
    final gen = ++_generation;
    await _scanSub?.cancel();
    await _transport.stopScan();

    state = BleConnecting(target: device);
    try {
      await _transport.connect(device);
      if (gen != _generation || !mounted) return;
      state = BleConnected(device: device, rssi: device.rssi);
    } catch (e) {
      if (gen != _generation || !mounted) return;
      state = BleDisconnected(lastError: 'Could not connect: $e');
    }
  }

  Future<void> disconnect() async {
    _generation++;
    await _transport.disconnect();
    if (!mounted) return;
    state = const BleDisconnected();
  }

  Future<void> sendCommand(BuddyCommand command) async {
    if (state is! BleConnected) {
      debugPrint('[BleNotifier] sendCommand suppressed \u2014 not connected');
      return;
    }
    try {
      await _transport.sendCommand(command);
    } catch (e) {
      debugPrint('[BleNotifier] sendCommand failed: $e');
    }
  }

  // MIRI-SYNC-01 - head touches on the physical Buddy, for main.dart.
  final _touches = StreamController<DateTime>.broadcast();
  Stream<DateTime> get touchEvents => _touches.stream;

  // B2 FIX - _onTelemetry checks for linkDropped
  void _onTelemetry(BuddyTelemetry t) {
    if (!mounted) return;
    if (t.petEvent && !_touches.isClosed) {
      debugPrint('[BleNotifier] Buddy head touched');
      _touches.add(DateTime.now());
    }
    if (t.linkDropped) {
      // Unsolicited link loss - surface it instead of showing a dead
      // "Connected" state with silently-dropped writes.
      _generation++;
      state = const BleDisconnected(
        lastError:
            'Lost connection to MIRI Buddy. Check its power and re-pair.',
      );
      return;
    }
    final s = state;
    if (s is BleConnected) {
      state = s.copyWith(batteryPercent: t.batteryPercent, rssi: t.rssi);
    }
  }

  @override
  void dispose() {
    _scanSub?.cancel();
    _telemetrySub?.cancel();
    _touches.close();
    _transport.disconnect();
    super.dispose();
  }
}

// -----------------------------------------------------------------------------
// Riverpod providers
// -----------------------------------------------------------------------------

final bleTransportProvider = Provider<MiriBleTransport>((ref) {
  final transport = MockMiriBleTransport();
  ref.onDispose(transport.disconnect);
  return transport;
});

final bleStateProvider = StateNotifierProvider<BleNotifier, BleState>((ref) {
  return BleNotifier(ref.watch(bleTransportProvider));
});

final isBuddyConnectedProvider = Provider<bool>(
  (ref) => ref.watch(bleStateProvider) is BleConnected,
);
