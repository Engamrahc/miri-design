// lib/services/ble/flutter_blue_plus_transport.dart
//
// Real BLE transport for the ESP32-S3 MIRI Buddy.
//
// V3 hardening:
//   * BLE-01 - connectionState subscription: unsolicited disconnects emit a
//     linkDropped telemetry event so BleNotifier can transition to
//     BleDisconnected instead of showing a dead "Connected" state.
//   * BLE-02 - GATT write serialization: all characteristic writes are
//     chained through a single Future queue, so concurrent sendCommand calls
//     (synthesis emotion dispatch + debug buttons) can never interleave GATT
//     operations. A failed write never poisons the chain.
//   * BLE-03 - startScan guard: the platform startScan Future was previously
//     fired un-awaited, so a rejected call (Bluetooth off, permission
//     revoked) became an UNHANDLED zone exception. Adapter state is now
//     checked first and any failure is routed into the scan stream as an
//     error the UI can render.
//   * MIRI-BOOTH-01 - emotion characteristic 0x2A37 (EMOTION_CHAR_UUID).
//     MIRI_Buddy_State_Display.ino decodes ONE raw byte (0-5) on 0x2A37.
//     On connect every service is searched for it. When it is present and
//     writable, TriggerEmotionCommandDirect is written there as [index]
//     (e.g. [0x03] CONCERNED, [0x04] ALERT), with-response, one retry.
//     When it is absent, the legacy Nordic UART path [0x01, index] on
//     6E400002 is used, so older firmware keeps working. Every OTHER command
//     (vibration 0x03.., servo, LED, clock, reaction) is NUS-only and is
//     NEVER written to 0x2A37: a vibration opcode 0x03 landing there would
//     read as CONCERNED.

import 'dart:async';
import 'package:flutter/foundation.dart';
import 'package:flutter_blue_plus/flutter_blue_plus.dart';
import '../../providers/ble_provider.dart';

class FlutterBluePlusTransport implements MiriBleTransport {
  static final Guid _serviceUuid = Guid('6E400001-B5A3-F393-E0A9-E50E24DCCA9E');
  static final Guid _cmdUuid = Guid('6E400002-B5A3-F393-E0A9-E50E24DCCA9E');
  static final Guid _telUuid = Guid('6E400003-B5A3-F393-E0A9-E50E24DCCA9E');

  final _telemetry = StreamController<BuddyTelemetry>.broadcast();
  final Map<String, BluetoothDevice> _seen = {};

  BluetoothDevice? _device;
  BluetoothCharacteristic? _cmdChar;

  // MIRI-BOOTH-01 - single-byte emotion characteristic (0x2A37).
  BluetoothCharacteristic? _emotionChar;

  static bool _isEmotionUuid(Guid g) {
    final u = g.toString().toLowerCase();
    return u == '2a37' || u.startsWith('00002a37-');
  }

  static bool _canWrite(BluetoothCharacteristic c) =>
      c.properties.write || c.properties.writeWithoutResponse;

  /// Prefer acknowledged writes when the characteristic offers them.
  static bool _noResponse(BluetoothCharacteristic c) =>
      !c.properties.write && c.properties.writeWithoutResponse;
  StreamSubscription? _scanSub, _isScanningSub, _telSub, _connSub;

  // BLE-02 - single-lane write queue. Each sendCommand appends to the chain;
  // errors are surfaced to the caller but swallowed within the chain so one
  // failure never blocks subsequent writes.
  Future<void> _writeChain = Future<void>.value();

  // Set during an intentional disconnect() so the connectionState listener
  // does not report it as link loss.
  bool _intentionalDisconnect = false;

  @override
  Stream<List<BuddyDevice>> startScan({
    Duration timeout = const Duration(seconds: 8),
  }) {
    final controller = StreamController<List<BuddyDevice>>();
    _seen.clear();

    _scanSub?.cancel();
    _scanSub = FlutterBluePlus.scanResults.listen((results) {
      final buddies = <BuddyDevice>[];
      for (final r in results) {
        final advertisesService = r.advertisementData.serviceUuids.contains(
          _serviceUuid,
        );
        final name = r.advertisementData.advName.isNotEmpty
            ? r.advertisementData.advName
            : r.device.platformName;
        if (advertisesService || name.toLowerCase().contains('miri')) {
          _seen[r.device.remoteId.str] = r.device;
          buddies.add(
            BuddyDevice(
              id: r.device.remoteId.str,
              name: name.isEmpty ? 'MIRI Buddy' : name,
              rssi: r.rssi,
            ),
          );
        }
      }
      if (!controller.isClosed) controller.add(buddies);
    });

    _isScanningSub?.cancel();
    _isScanningSub = FlutterBluePlus.isScanning.listen((scanning) {
      if (!scanning && !controller.isClosed) controller.close();
    });

    // BLE-03 FIX - guard the adapter state first, and route any platform
    // failure into the stream as an error the UI can render.
    () async {
      try {
        final adapterState = await FlutterBluePlus.adapterState.first;
        if (adapterState != BluetoothAdapterState.on) {
          throw StateError(
            'Bluetooth is turned off. Turn it on in your phone settings, '
            'then scan again.',
          );
        }
        await FlutterBluePlus.startScan(timeout: timeout);
      } catch (e) {
        debugPrint('[FBP] startScan failed: $e');
        if (!controller.isClosed) {
          controller.addError(e);
          await controller.close();
        }
      }
    }();

    controller.onCancel = () {
      _scanSub?.cancel();
      _isScanningSub?.cancel();
      FlutterBluePlus.stopScan();
    };
    return controller.stream;
  }

  @override
  Future<void> stopScan() async {
    await FlutterBluePlus.stopScan();
    await _scanSub?.cancel();
    _scanSub = null;
  }

  @override
  Future<void> connect(BuddyDevice device) async {
    await stopScan();
    final target = _seen[device.id];
    if (target == null) {
      throw StateError('Device not in scan cache \u2014 re-scan first.');
    }
    _device = target;
    _intentionalDisconnect = false;

    debugPrint('[FBP] Connecting to ${device.name}...');
    await target.connect(timeout: const Duration(seconds: 12));
    debugPrint('[FBP] \u2713 Connected, discovering services...');

    // BLE-01 - watch for unsolicited link loss.
    _connSub?.cancel();
    _connSub = target.connectionState.listen((s) {
      if (s == BluetoothConnectionState.disconnected &&
          !_intentionalDisconnect) {
        debugPrint('[FBP] \u26A0 Unsolicited disconnect detected');
        _cmdChar = null;
        _emotionChar = null;
        _telSub?.cancel();
        _telSub = null;
        if (!_telemetry.isClosed) {
          _telemetry.add(const BuddyTelemetry(linkDropped: true));
        }
      }
    });

    final services = await target.discoverServices();
    _cmdChar = null;
    _emotionChar = null;

    // MIRI-BOOTH-01 - look for 0x2A37 in EVERY service, not only NUS.
    for (final s in services) {
      for (final c in s.characteristics) {
        if (_isEmotionUuid(c.uuid) && _canWrite(c)) {
          _emotionChar = c;
          debugPrint(
            '[FBP] \u2713 Found emotion characteristic 0x2A37 '
            '(service ${s.uuid}) - emotions go out as 1 raw byte',
          );
        }
      }
    }

    for (final s in services) {
      if (s.uuid != _serviceUuid) continue;
      debugPrint('[FBP] \u2713 Found MIRI service');
      for (final c in s.characteristics) {
        if (c.uuid == _cmdUuid) {
          _cmdChar = c;
          debugPrint('[FBP] \u2713 Found command characteristic');
        }
        if (c.uuid == _telUuid) {
          debugPrint(
            '[FBP] \u2713 Found telemetry characteristic, enabling notify...',
          );
          await c.setNotifyValue(true);
          _telSub?.cancel();
          _telSub = c.onValueReceived.listen((bytes) {
            if (bytes.isNotEmpty) {
              // MIRI-DEFENSE-HW1: firmware 3.2 sends 255 when no battery
              // sense line is wired; show nothing rather than a fake 100%.
              final int? batteryPercent = bytes[0] <= 100 ? bytes[0] : null;
              debugPrint('[FBP] \u{1F4CA} Battery: $batteryPercent%');
              // MIRI-SYNC-01: byte 1 = head-touch flag (firmware petEventFlag).
              final touched = bytes.length > 1 && bytes[1] == 1;
              _telemetry.add(
                BuddyTelemetry(
                  batteryPercent: batteryPercent,
                  rssi: null,
                  petEvent: touched,
                ),
              );
            }
          });
        }
      }
    }
    if (_cmdChar == null && _emotionChar == null) {
      throw StateError(
        'MIRI characteristics not found (neither 0x2A37 nor NUS 6E400002).',
      );
    }
    debugPrint(
      '[FBP] emotion path: ${_emotionChar != null ? "0x2A37 [index]" : "NUS [0x01, index]"}',
    );
  }

  @override
  Future<void> disconnect() async {
    debugPrint('[FBP] Disconnecting...');
    _intentionalDisconnect = true;
    await _connSub?.cancel();
    _connSub = null;
    await _telSub?.cancel();
    _telSub = null;
    try {
      await _device?.disconnect();
    } catch (_) {}
    _device = null;
    _cmdChar = null;
    _emotionChar = null;
    debugPrint('[FBP] \u2713 Disconnected');
  }

  @override
  Future<void> sendCommand(BuddyCommand command) {
    // BLE-02 - serialize writes: append to the chain; keep the chain alive
    // through failures.
    final job = _writeChain.then((_) => _doSend(command));
    _writeChain = job.catchError((_) {});
    return job;
  }

  Future<void> _doSend(BuddyCommand command) async {
    // MIRI-BOOTH-01 - emotions prefer the single-byte 0x2A37 characteristic.
    final emo = _emotionChar;
    if (command is TriggerEmotionCommandDirect && emo != null) {
      final payload = <int>[command.esp32EmotionIndex.clamp(0, 5)];
      for (var attempt = 1; attempt <= 2; attempt++) {
        try {
          debugPrint(
            '[FBP] \u2192 0x2A37 emotion byte 0x0${payload[0]} '
            '(attempt $attempt)',
          );
          await emo.write(payload, withoutResponse: _noResponse(emo));
          debugPrint('[FBP] \u2713 Emotion write complete');
          return;
        } catch (e) {
          debugPrint('[FBP] \u2717 0x2A37 write failed: $e');
          if (attempt == 2) rethrow;
          await Future<void>.delayed(const Duration(milliseconds: 120));
        }
      }
      return;
    }

    final c = _cmdChar;
    if (c == null) {
      debugPrint('[FBP] \u2717 sendCommand: no characteristic (disconnected)');
      return;
    }

    final payload = _encode(command);
    debugPrint(
      '[FBP] \u2192 Sending: ${payload.map((b) => '0x${b.toRadixString(16).padLeft(2, '0')}').join(' ')}',
    );

    try {
      await c.write(payload, withoutResponse: _noResponse(c));
      debugPrint('[FBP] \u2713 Write complete');
    } catch (e) {
      debugPrint('[FBP] \u2717 Write failed: $e');
      rethrow;
    }
  }

  @override
  Stream<BuddyTelemetry> get telemetryStream => _telemetry.stream;

  // -- Wire protocol encoding (MUST match ESP32 firmware exactly) ------------
  List<int> _encode(BuddyCommand cmd) => switch (cmd) {
    TriggerEmotionCommandDirect(:final esp32EmotionIndex) => [
      0x01,
      esp32EmotionIndex.clamp(0, 5),
    ],
    TriggerLedCommand(:final pattern, :final intensity) => [
      0x04,
      switch (pattern) {
        LedPattern.pulse => 0,
        LedPattern.blink => 1,
        LedPattern.solid => 2,
        LedPattern.off => 3,
      },
      (intensity.clamp(0.0, 1.0) * 255).round(),
    ],
    TriggerServoCommand(:final intensity) => [
      0x02,
      switch (intensity) {
        MovementIntensity.gentle => 0,
        MovementIntensity.moderate => 1,
        MovementIntensity.strong => 2,
      },
    ],
    TriggerVibrationCommand(:final durationMs) => [
      0x03,
      (durationMs >> 8) & 0xFF,
      durationMs & 0xFF,
    ],
    IdleCommand() => [0x00],
    // PILOT-HW-01 / 02 - firmware 2.9 opcodes.
    SessionTimerCommand(
      :final mode,
      :final round,
      :final rounds,
      :final seconds,
      :final lengthSeconds,
    ) =>
      [
        0x05,
        mode.clamp(0, 255),
        round.clamp(0, 255),
        rounds.clamp(0, 255),
        (seconds.clamp(0, 65535) >> 8) & 0xFF,
        seconds.clamp(0, 65535) & 0xFF,
        (lengthSeconds.clamp(0, 65535) >> 8) & 0xFF,
        lengthSeconds.clamp(0, 65535) & 0xFF,
      ],
    ReactionCommand(:final reactionId) => [0x06, reactionId.clamp(0, 255)],
  };
}

