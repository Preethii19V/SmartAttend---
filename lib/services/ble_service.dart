import 'dart:async';
import 'dart:math';

import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:flutter_ble_central/flutter_ble_central.dart';
import 'package:flutter_ble_peripheral/flutter_ble_peripheral.dart';

/// Result of scanning for a teacher's session BLE broadcast.
class BleVerificationResult {
  final bool detected;
  final String serviceUuid;
  final double? medianRssi;
  final int sampleCount;
  final List<int> samples;

  const BleVerificationResult({
    required this.detected,
    required this.serviceUuid,
    required this.medianRssi,
    required this.sampleCount,
    required this.samples,
  });
}

/// Reusable Android-focused BLE advertising and scanning service.
///
/// Reuses the same `flutter_ble_peripheral` and `flutter_ble_central` APIs
/// validated in the Phase 1 prototype without requiring pairing or connections.
class BleService {
  static const Duration defaultScanDuration = Duration(seconds: 6);

  final FlutterBlePeripheral _peripheral = FlutterBlePeripheral();
  final FlutterBleCentral _central = FlutterBleCentral();
  final Random _random = Random.secure();

  bool get isAndroid =>
      !kIsWeb && defaultTargetPlatform == TargetPlatform.android;

  /// Generates a random RFC-4122 v4 UUID for a single attendance session.
  String generateSessionUuid() {
    final bytes = List<int>.generate(16, (_) => _random.nextInt(256));
    bytes[6] = (bytes[6] & 0x0f) | 0x40; // version 4
    bytes[8] = (bytes[8] & 0x3f) | 0x80; // variant 10xx

    String hex(int value) => value.toRadixString(16).padLeft(2, '0');
    final buffer = StringBuffer();
    for (int i = 0; i < 16; i++) {
      if (i == 4 || i == 6 || i == 8 || i == 10) buffer.write('-');
      buffer.write(hex(bytes[i]));
    }
    return buffer.toString();
  }

  /// Checks whether this device supports BLE peripheral advertising.
  Future<bool> isAdvertisingSupported() async {
    if (!isAndroid) return false;
    try {
      return await _peripheral.isSupported;
    } catch (_) {
      return false;
    }
  }

  /// Starts non-connectable BLE advertising for [serviceUuid].
  Future<void> startAdvertising(String serviceUuid) async {
    if (!isAndroid) {
      throw Exception('BLE advertising is only supported on Android devices.');
    }

    final supported = await _peripheral.isSupported;
    if (!supported) {
      throw Exception('BLE advertising is not supported on this device.');
    }

    var permission = await _peripheral.hasPermission();
    if (permission == PeripheralBluetoothState.denied) {
      permission = await _peripheral.requestPermission();
    }

    if (permission == PeripheralBluetoothState.permanentlyDenied) {
      throw Exception(
        'Bluetooth permission is permanently denied. Please enable it in app settings.',
      );
    }
    if (permission == PeripheralBluetoothState.denied) {
      throw Exception(
        'Bluetooth permission was denied. Please grant permission to broadcast.',
      );
    }
    if (permission == PeripheralBluetoothState.unsupported) {
      throw Exception('BLE advertising is not supported on this device.');
    }

    var bluetoothOn = await _peripheral.isBluetoothOn;
    if (!bluetoothOn) {
      final enabled = await _peripheral.enableBluetooth(askUser: true);
      bluetoothOn = enabled || await _peripheral.isBluetoothOn;
      if (!bluetoothOn) {
        throw Exception(
          'Bluetooth is turned off. Please enable Bluetooth to start BLE attendance.',
        );
      }
    }

    try {
      final state = await _peripheral.start(
        advertiseData: AdvertiseDataCore(
          serviceUuid: serviceUuid,
          includeTxPowerLevel: false,
        ),
        androidSettings: const AndroidAdvertiseSettings(
          advertiseSettings: AdvertiseSettings(
            connectable: false,
            timeout: 0,
            advertiseMode: AdvertiseMode.advertiseModeLowLatency,
            txPowerLevel: AdvertiseTxPower.advertiseTxPowerHigh,
          ),
        ),
      );

      if (state == PeripheralBluetoothState.turnedOff) {
        throw Exception('Bluetooth is turned off. Please enable Bluetooth.');
      }
      if (state == PeripheralBluetoothState.denied ||
          state == PeripheralBluetoothState.permanentlyDenied) {
        throw Exception('Bluetooth advertising permission was denied.');
      }
      if (state == PeripheralBluetoothState.unsupported) {
        throw Exception('BLE advertising is not supported on this device.');
      }
      if (state != PeripheralBluetoothState.ready) {
        throw Exception(
          'Failed to start BLE advertising (state: ${state.name}).',
        );
      }
    } on PlatformException catch (e) {
      throw Exception(e.message ?? 'BLE advertise error (${e.code}).');
    }
  }

  /// Stops teacher BLE advertising safely.
  Future<void> stopAdvertising() async {
    if (!isAndroid) return;
    try {
      await _peripheral.stop();
    } catch (_) {
      // Safe cleanup during end-session / widget disposal.
    }
  }

  /// Scans for [expectedUuid] for [scanDuration], collects all matching RSSI
  /// samples, computes the median RSSI, and always stops scanning on exit.
  ///
  /// Does not enforce a fixed RSSI cutoff (measurement-only in Phase 2).
  Future<BleVerificationResult> scanForSessionUuid(
    String expectedUuid, {
    Duration scanDuration = defaultScanDuration,
  }) async {
    if (!isAndroid) {
      throw Exception(
        'BLE verification is only supported on Android devices.',
      );
    }

    final targetUuid = expectedUuid.trim().toLowerCase();
    if (targetUuid.isEmpty) {
      throw Exception(
        'Invalid class Bluetooth session ID. Ask your teacher to restart the session.',
      );
    }

    final supported = await _central.isSupported;
    if (!supported) {
      throw Exception('BLE scanning is not supported on this device.');
    }

    var permission = await _central.hasPermission();
    if (permission == CentralBluetoothState.denied) {
      permission = await _central.requestPermission();
    }

    if (permission == CentralBluetoothState.permanentlyDenied) {
      throw Exception(
        'Bluetooth permission is permanently denied. Please enable it in app settings.',
      );
    }
    if (permission == CentralBluetoothState.denied) {
      throw Exception(
        'Bluetooth permission was denied. Please grant permission to verify attendance.',
      );
    }
    if (permission == CentralBluetoothState.unsupported) {
      throw Exception('BLE scanning is not supported on this device.');
    }

    var bluetoothOn = await _central.isBluetoothOn;
    if (!bluetoothOn) {
      final enabled = await _central.enableBluetooth(askUser: true);
      bluetoothOn = enabled || await _central.isBluetoothOn;
      if (!bluetoothOn) {
        throw Exception(
          'Bluetooth is turned off. Please enable Bluetooth and try again.',
        );
      }
    }

    final samples = <int>[];
    final completer = Completer<void>();
    StreamSubscription<ScanResult>? scanSub;
    StreamSubscription<int>? errorSub;
    StreamSubscription<CentralState>? stateSub;
    Timer? timer;

    void finish([Object? error]) {
      if (completer.isCompleted) return;
      if (error != null) {
        completer.completeError(error);
      } else {
        completer.complete();
      }
    }

    try {
      // Subscribe before calling start() so early packets are not missed.
      scanSub = _central.onScanResult.listen(
        (result) {
          final uuids = result.scanRecord?.serviceUuids ?? const [];
          final matched = uuids.whereType<String>().any(
                (uuid) => uuid.trim().toLowerCase() == targetUuid,
              );
          if (matched && result.rssi != null) {
            samples.add(result.rssi!);
          }
        },
        onError: (Object error) {
          finish(Exception('Bluetooth scan error: $error'));
        },
      );

      errorSub = _central.onScanError?.listen((errorCode) {
        finish(
          Exception(
            'Bluetooth scan failed (Android error code: $errorCode). Please try again.',
          ),
        );
      });

      stateSub = _central.onCentralStateChanged.listen((state) {
        if (state == CentralState.poweredOff) {
          finish(
            Exception(
              'Bluetooth was turned off during scanning. Please enable Bluetooth and try again.',
            ),
          );
        }
      });

      final state = await _central.start(
        scanSettings: ScanSettings(
          scanMode: ScanMode.scanModeLowLatency,
          reportDelay: 0,
        ),
        serviceUuids: [expectedUuid.trim()],
      );

      if (state == CentralBluetoothState.turnedOff) {
        throw Exception(
          'Bluetooth is turned off. Please enable Bluetooth and try again.',
        );
      }
      if (state == CentralBluetoothState.denied ||
          state == CentralBluetoothState.permanentlyDenied) {
        throw Exception('Bluetooth scanning permission was denied.');
      }
      if (state == CentralBluetoothState.unsupported) {
        throw Exception('BLE scanning is not supported on this device.');
      }
      if (state != CentralBluetoothState.ready &&
          state != CentralBluetoothState.granted) {
        throw Exception(
          'Failed to start Bluetooth scan (state: ${state.name}).',
        );
      }

      timer = Timer(scanDuration, finish);
      await completer.future;
    } on PlatformException catch (e) {
      if (e.code == 'scanThrottled') {
        throw Exception(
          'Android temporarily limited Bluetooth scans (too many attempts in 30 seconds). '
          'Please wait a moment and try again.',
        );
      }
      throw Exception(e.message ?? 'Bluetooth scan error (${e.code}).');
    } finally {
      timer?.cancel();
      await scanSub?.cancel();
      await errorSub?.cancel();
      await stateSub?.cancel();
      try {
        await _central.stop();
      } catch (_) {
        // Safe cleanup.
      }
    }

    return BleVerificationResult(
      detected: samples.isNotEmpty,
      serviceUuid: expectedUuid.trim(),
      medianRssi: calculateMedianRssi(samples),
      sampleCount: samples.length,
      samples: List.unmodifiable(samples),
    );
  }

  /// Calculates median RSSI from a list of dBm samples.
  static double? calculateMedianRssi(List<int> samples) {
    if (samples.isEmpty) return null;
    final sorted = List<int>.from(samples)..sort();
    final mid = sorted.length ~/ 2;
    if (sorted.length.isOdd) {
      return sorted[mid].toDouble();
    }
    return (sorted[mid - 1] + sorted[mid]) / 2.0;
  }
}
