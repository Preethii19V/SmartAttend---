import 'dart:async';
import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_ble_central/flutter_ble_central.dart';
import 'package:flutter_ble_peripheral/flutter_ble_peripheral.dart';
import 'package:intl/intl.dart';

enum BlePrototypeMode { teacher, student }

/// Isolated Phase 1 BLE prototype screen.
///
/// Does not interact with QR attendance, GPS geofencing, Firebase, or Firestore.
class BlePrototypeScreen extends StatefulWidget {
  final BlePrototypeMode initialMode;
  final bool allowModeSwitch;

  const BlePrototypeScreen({
    super.key,
    this.initialMode = BlePrototypeMode.teacher,
    this.allowModeSwitch = false,
  });

  @override
  State<BlePrototypeScreen> createState() => _BlePrototypeScreenState();
}

class _BlePrototypeScreenState extends State<BlePrototypeScreen> {
  static const String testServiceUuid = 'bf27730d-860a-4e09-889c-2d8b6a9e0fe7';

  final FlutterBlePeripheral _peripheral = FlutterBlePeripheral();
  final FlutterBleCentral _central = FlutterBleCentral();

  late BlePrototypeMode _mode;

  // Shared diagnostic state
  bool? _isBleSupported;
  bool? _isBluetoothOn;
  bool _isBusy = false;
  String? _statusMessage;
  String? _errorMessage;

  // Teacher (Peripheral) state
  bool _isAdvertising = false;
  PeripheralState _peripheralState = PeripheralState.unknown;
  StreamSubscription<PeripheralState>? _peripheralStateSub;

  // Student (Central) state
  bool _isScanning = false;
  CentralState _centralState = CentralState.unknown;
  bool _teacherDetected = false;
  String? _detectedServiceUuid;
  int? _lastRssi;
  DateTime? _lastSeenAt;
  int _rssiUpdateCount = 0;
  StreamSubscription<ScanResult>? _scanResultSub;
  StreamSubscription<int>? _scanErrorSub;
  StreamSubscription<CentralState>? _centralStateSub;

  bool get _isAndroid =>
      !kIsWeb && defaultTargetPlatform == TargetPlatform.android;

  @override
  void initState() {
    super.initState();
    _mode = widget.initialMode;
    if (_isAndroid) {
      _attachStreams();
      unawaited(_refreshDiagnostics());
    }
  }

  @override
  void dispose() {
    _peripheralStateSub?.cancel();
    _scanResultSub?.cancel();
    _scanErrorSub?.cancel();
    _centralStateSub?.cancel();
    if (_isAndroid) {
      unawaited(_stopAllSilently());
    }
    super.dispose();
  }

  void _attachStreams() {
    if (widget.allowModeSwitch || _mode == BlePrototypeMode.teacher) {
      _peripheralStateSub = _peripheral.onPeripheralStateChanged?.listen(
        (state) {
          if (!mounted) return;
          setState(() {
            _peripheralState = state;
            if (state == PeripheralState.advertising) {
              _isAdvertising = true;
            } else if (state == PeripheralState.idle ||
                state == PeripheralState.poweredOff ||
                state == PeripheralState.unsupported ||
                state == PeripheralState.unauthorized) {
              _isAdvertising = false;
            }
            if (state == PeripheralState.poweredOff) {
              _isBluetoothOn = false;
            } else if (state == PeripheralState.idle ||
                state == PeripheralState.advertising ||
                state == PeripheralState.connected) {
              _isBluetoothOn = true;
            }
          });
        },
        onError: (Object error) {
          if (!mounted) return;
          setState(() => _errorMessage = 'Peripheral state error: $error');
        },
      );
    }

    if (widget.allowModeSwitch || _mode == BlePrototypeMode.student) {
      _centralStateSub = _central.onCentralStateChanged.listen(
        (state) {
          if (!mounted) return;
          setState(() {
            _centralState = state;
            if (state == CentralState.poweredOff) {
              _isBluetoothOn = false;
              _isScanning = false;
            } else if (state == CentralState.idle ||
                state == CentralState.connected ||
                state == CentralState.advertising) {
              _isBluetoothOn = true;
            }
          });
        },
        onError: (Object error) {
          if (!mounted) return;
          setState(() => _errorMessage = 'Central state error: $error');
        },
      );

      _scanResultSub = _central.onScanResult.listen(
        _handleScanResult,
        onError: (Object error) {
          if (!mounted) return;
          setState(() {
            _errorMessage = 'Scan stream error: $error';
            _isScanning = false;
          });
        },
      );

      _scanErrorSub = _central.onScanError?.listen((errorCode) {
        if (!mounted) return;
        setState(() {
          _isScanning = false;
          _errorMessage = 'BLE scan failed (Android error code: $errorCode).';
        });
      });
    }
  }

  void _handleScanResult(ScanResult result) {
    final uuids = result.scanRecord?.serviceUuids ?? const [];
    final matchedUuid = uuids.whereType<String>().firstWhere(
          (uuid) => _matchesTestUuid(uuid),
          orElse: () => '',
        );

    if (matchedUuid.isEmpty) return;
    if (!mounted) return;

    setState(() {
      _teacherDetected = true;
      _detectedServiceUuid = matchedUuid;
      _lastRssi = result.rssi;
      _lastSeenAt = DateTime.now();
      _rssiUpdateCount += 1;
      _errorMessage = null;
    });
  }

  bool _matchesTestUuid(String uuid) {
    final normalized = uuid.trim().toLowerCase();
    return normalized == testServiceUuid.toLowerCase();
  }

  Future<void> _refreshDiagnostics() async {
    if (!_isAndroid) return;
    try {
      final supported = _mode == BlePrototypeMode.teacher
          ? await _peripheral.isSupported
          : await _central.isSupported;
      final bluetoothOn = _mode == BlePrototypeMode.teacher
          ? await _peripheral.isBluetoothOn
          : await _central.isBluetoothOn;
      final advertising = _mode == BlePrototypeMode.teacher
          ? await _peripheral.isAdvertising
          : false;

      if (!mounted) return;
      setState(() {
        _isBleSupported = supported;
        _isBluetoothOn = bluetoothOn;
        _isAdvertising = advertising;
      });
    } catch (e) {
      if (!mounted) return;
      setState(() => _errorMessage = 'Failed to check BLE status: $e');
    }
  }

  Future<void> _stopAllSilently() async {
    try {
      if (_isAdvertising) {
        await _peripheral.stop();
      }
    } catch (_) {}
    try {
      if (_isScanning) {
        await _central.stop();
      }
    } catch (_) {}
  }

  Future<void> _switchMode(BlePrototypeMode newMode) async {
    if (!widget.allowModeSwitch || _mode == newMode || _isBusy) return;
    setState(() {
      _isBusy = true;
      _errorMessage = null;
      _statusMessage = null;
    });
    try {
      if (_isAndroid) {
        await _stopAllSilently();
      }
      if (!mounted) return;
      setState(() {
        _mode = newMode;
        _isAdvertising = false;
        _isScanning = false;
        _teacherDetected = false;
        _detectedServiceUuid = null;
        _lastRssi = null;
        _lastSeenAt = null;
        _rssiUpdateCount = 0;
      });
      await _refreshDiagnostics();
    } finally {
      if (mounted) {
        setState(() => _isBusy = false);
      }
    }
  }

  // -------------------- Teacher (Advertiser) --------------------

  Future<void> _startBroadcasting() async {
    if (_isBusy || _isAdvertising) return;
    if (!_isAndroid) {
      setState(() {
        _errorMessage = 'This BLE prototype is Android-only for Phase 1.';
      });
      return;
    }

    setState(() {
      _isBusy = true;
      _errorMessage = null;
      _statusMessage = 'Checking BLE hardware and permissions...';
    });

    try {
      final supported = await _peripheral.isSupported;
      if (!mounted) return;
      setState(() => _isBleSupported = supported);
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
      if (!mounted) return;
      setState(() => _isBluetoothOn = bluetoothOn);
      if (!bluetoothOn) {
        final enabled = await _peripheral.enableBluetooth(askUser: true);
        bluetoothOn = enabled || await _peripheral.isBluetoothOn;
        if (!mounted) return;
        setState(() => _isBluetoothOn = bluetoothOn);
        if (!bluetoothOn) {
          throw Exception('Bluetooth is disabled. Please turn on Bluetooth.');
        }
      }

      final state = await _peripheral.start(
        advertiseData: const AdvertiseDataCore(
          serviceUuid: testServiceUuid,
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

      if (!mounted) return;
      if (state == PeripheralBluetoothState.ready) {
        setState(() {
          _isAdvertising = true;
          _isBluetoothOn = true;
          _statusMessage = 'Broadcasting test BLE service UUID.';
        });
      } else if (state == PeripheralBluetoothState.turnedOff) {
        setState(() {
          _isAdvertising = false;
          _isBluetoothOn = false;
          _errorMessage = 'Bluetooth is turned off. Please enable Bluetooth.';
          _statusMessage = null;
        });
      } else if (state == PeripheralBluetoothState.denied ||
          state == PeripheralBluetoothState.permanentlyDenied) {
        setState(() {
          _isAdvertising = false;
          _errorMessage = 'Bluetooth advertising permission denied ($state).';
          _statusMessage = null;
        });
      } else if (state == PeripheralBluetoothState.unsupported) {
        setState(() {
          _isAdvertising = false;
          _isBleSupported = false;
          _errorMessage = 'BLE advertising is not supported on this device.';
          _statusMessage = null;
        });
      } else {
        setState(() {
          _isAdvertising = false;
          _errorMessage = 'Failed to start broadcasting (state: $state).';
          _statusMessage = null;
        });
      }
    } on PlatformException catch (e) {
      if (!mounted) return;
      setState(() {
        _isAdvertising = false;
        _errorMessage = e.message ?? 'BLE advertise error (${e.code}).';
        _statusMessage = null;
      });
    } catch (e) {
      if (!mounted) return;
      setState(() {
        _isAdvertising = false;
        _errorMessage = _cleanError(e);
        _statusMessage = null;
      });
    } finally {
      if (mounted) {
        setState(() => _isBusy = false);
      }
    }
  }

  Future<void> _stopBroadcasting() async {
    if (_isBusy) return;
    setState(() {
      _isBusy = true;
      _errorMessage = null;
    });
    try {
      await _peripheral.stop();
      if (!mounted) return;
      setState(() {
        _isAdvertising = false;
        _statusMessage = 'Broadcasting stopped.';
      });
    } catch (e) {
      if (!mounted) return;
      setState(() => _errorMessage = 'Failed to stop broadcasting: $e');
    } finally {
      if (mounted) {
        setState(() => _isBusy = false);
      }
    }
  }

  // -------------------- Student (Scanner) --------------------

  Future<void> _startScanning() async {
    if (_isBusy || _isScanning) return;
    if (!_isAndroid) {
      setState(() {
        _errorMessage = 'This BLE prototype is Android-only for Phase 1.';
      });
      return;
    }

    setState(() {
      _isBusy = true;
      _errorMessage = null;
      _statusMessage = 'Checking BLE hardware and permissions...';
      _teacherDetected = false;
      _detectedServiceUuid = null;
      _lastRssi = null;
      _lastSeenAt = null;
      _rssiUpdateCount = 0;
    });

    try {
      final supported = await _central.isSupported;
      if (!mounted) return;
      setState(() => _isBleSupported = supported);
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
          'Bluetooth permission was denied. Please grant permission to scan.',
        );
      }
      if (permission == CentralBluetoothState.unsupported) {
        throw Exception('BLE scanning is not supported on this device.');
      }

      var bluetoothOn = await _central.isBluetoothOn;
      if (!mounted) return;
      setState(() => _isBluetoothOn = bluetoothOn);
      if (!bluetoothOn) {
        final enabled = await _central.enableBluetooth(askUser: true);
        bluetoothOn = enabled || await _central.isBluetoothOn;
        if (!mounted) return;
        setState(() => _isBluetoothOn = bluetoothOn);
        if (!bluetoothOn) {
          throw Exception('Bluetooth is disabled. Please turn on Bluetooth.');
        }
      }

      final state = await _central.start(
        scanSettings: ScanSettings(
          scanMode: ScanMode.scanModeLowLatency,
          reportDelay: 0,
        ),
        serviceUuids: const [testServiceUuid],
      );

      if (!mounted) return;
      if (state == CentralBluetoothState.ready ||
          state == CentralBluetoothState.granted) {
        setState(() {
          _isScanning = true;
          _isBluetoothOn = true;
          _statusMessage = 'Scanning for teacher BLE broadcast...';
        });
      } else if (state == CentralBluetoothState.turnedOff) {
        setState(() {
          _isScanning = false;
          _isBluetoothOn = false;
          _errorMessage = 'Bluetooth is turned off. Please enable Bluetooth.';
          _statusMessage = null;
        });
      } else if (state == CentralBluetoothState.denied ||
          state == CentralBluetoothState.permanentlyDenied) {
        setState(() {
          _isScanning = false;
          _errorMessage = 'Bluetooth scanning permission denied ($state).';
          _statusMessage = null;
        });
      } else if (state == CentralBluetoothState.unsupported) {
        setState(() {
          _isScanning = false;
          _isBleSupported = false;
          _errorMessage = 'BLE scanning is not supported on this device.';
          _statusMessage = null;
        });
      } else {
        setState(() {
          _isScanning = false;
          _errorMessage = 'Failed to start scanning (state: $state).';
          _statusMessage = null;
        });
      }
    } on PlatformException catch (e) {
      if (!mounted) return;
      setState(() {
        _isScanning = false;
        _errorMessage = e.code == 'scanThrottled'
            ? 'Android throttled BLE scans (too many restarts in 30 s). Wait a moment and try again.'
            : (e.message ?? 'BLE scan error (${e.code}).');
        _statusMessage = null;
      });
    } catch (e) {
      if (!mounted) return;
      setState(() {
        _isScanning = false;
        _errorMessage = _cleanError(e);
        _statusMessage = null;
      });
    } finally {
      if (mounted) {
        setState(() => _isBusy = false);
      }
    }
  }

  Future<void> _stopScanning() async {
    if (_isBusy) return;
    setState(() {
      _isBusy = true;
      _errorMessage = null;
    });
    try {
      await _central.stop();
      if (!mounted) return;
      setState(() {
        _isScanning = false;
        _statusMessage = 'Scanning stopped.';
      });
    } catch (e) {
      if (!mounted) return;
      setState(() => _errorMessage = 'Failed to stop scanning: $e');
    } finally {
      if (mounted) {
        setState(() => _isBusy = false);
      }
    }
  }

  String _cleanError(Object error) {
    final text = error.toString();
    return text.startsWith('Exception: ') ? text.substring(11) : text;
  }

  String _boolLabel(bool? value, {String yes = 'Yes', String no = 'No'}) {
    if (value == null) return 'Unknown';
    return value ? yes : no;
  }

  @override
  Widget build(BuildContext context) {
    final isTeacher = _mode == BlePrototypeMode.teacher;

    return Scaffold(
      appBar: AppBar(
        title: Text(
          widget.allowModeSwitch
              ? 'BLE Prototype (Phase 1)'
              : isTeacher
                  ? 'BLE Broadcaster'
                  : 'BLE Scanner',
        ),
        actions: [
          if (_isAndroid)
            IconButton(
              icon: const Icon(Icons.refresh),
              tooltip: 'Refresh BLE Status',
              onPressed: _isBusy ? null : _refreshDiagnostics,
            ),
        ],
      ),
      body: SingleChildScrollView(
        padding: const EdgeInsets.all(16.0),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Card(
              color: Colors.indigo[50],
              child: const Padding(
                padding: EdgeInsets.all(12.0),
                child: Row(
                  children: [
                    Icon(Icons.science_outlined, color: Colors.indigo),
                    SizedBox(width: 12),
                    Expanded(
                      child: Text(
                        'Isolated BLE prototype. Does not affect QR attendance, '
                        'GPS geofencing, or Firebase records.',
                        style: TextStyle(color: Colors.indigo),
                      ),
                    ),
                  ],
                ),
              ),
            ),
            if (!_isAndroid) ...[
              const SizedBox(height: 12),
              Card(
                color: Colors.amber[50],
                child: Padding(
                  padding: const EdgeInsets.all(12.0),
                  child: Row(
                    children: [
                      Icon(Icons.warning_amber, color: Colors.amber[800]),
                      const SizedBox(width: 12),
                      Expanded(
                        child: Text(
                          'This prototype is Android-focused for Phase 1 testing. '
                          'Run on two physical Android phones.',
                          style: TextStyle(color: Colors.amber[900]),
                        ),
                      ),
                    ],
                  ),
                ),
              ),
            ],
            if (widget.allowModeSwitch) ...[
              const SizedBox(height: 16),
              SegmentedButton<BlePrototypeMode>(
                segments: const [
                  ButtonSegment(
                    value: BlePrototypeMode.teacher,
                    icon: Icon(Icons.cell_tower),
                    label: Text('Teacher'),
                  ),
                  ButtonSegment(
                    value: BlePrototypeMode.student,
                    icon: Icon(Icons.bluetooth_searching),
                    label: Text('Student'),
                  ),
                ],
                selected: {_mode},
                onSelectionChanged: (selection) {
                  unawaited(_switchMode(selection.first));
                },
              ),
            ],
            const SizedBox(height: 16),
            _buildDiagnosticsCard(isTeacher),
            const SizedBox(height: 16),
            if (_errorMessage != null) ...[
              Card(
                color: Colors.red[50],
                child: Padding(
                  padding: const EdgeInsets.all(12.0),
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.stretch,
                    children: [
                      Row(
                        children: [
                          Icon(Icons.error_outline, color: Colors.red[700]),
                          const SizedBox(width: 8),
                          Expanded(
                            child: Text(
                              _errorMessage!,
                              style: TextStyle(color: Colors.red[800]),
                            ),
                          ),
                        ],
                      ),
                      if (_isAndroid &&
                          (_errorMessage!.toLowerCase().contains('settings')))
                        Align(
                          alignment: Alignment.centerRight,
                          child: TextButton(
                            onPressed: () {
                              if (isTeacher) {
                                unawaited(_peripheral.openAppSettings());
                              } else {
                                unawaited(_central.openAppSettings());
                              }
                            },
                            child: const Text('Open App Settings'),
                          ),
                        ),
                      if (_isAndroid &&
                          (_errorMessage!.toLowerCase().contains('disabled') ||
                              _errorMessage!
                                  .toLowerCase()
                                  .contains('turned off')))
                        Align(
                          alignment: Alignment.centerRight,
                          child: TextButton(
                            onPressed: () {
                              if (isTeacher) {
                                unawaited(_peripheral.openBluetoothSettings());
                              } else {
                                unawaited(_central.openBluetoothSettings());
                              }
                            },
                            child: const Text('Open Bluetooth Settings'),
                          ),
                        ),
                    ],
                  ),
                ),
              ),
              const SizedBox(height: 12),
            ],
            if (_statusMessage != null) ...[
              Text(
                _statusMessage!,
                textAlign: TextAlign.center,
                style: Theme.of(context).textTheme.bodyMedium?.copyWith(
                      color: Colors.grey[700],
                    ),
              ),
              const SizedBox(height: 12),
            ],
            if (isTeacher) ...[
              ElevatedButton.icon(
                onPressed: (_isBusy || _isAdvertising || !_isAndroid)
                    ? null
                    : _startBroadcasting,
                icon: _isBusy && !_isAdvertising
                    ? const SizedBox(
                        width: 18,
                        height: 18,
                        child: CircularProgressIndicator(
                          strokeWidth: 2,
                          valueColor:
                              AlwaysStoppedAnimation<Color>(Colors.white),
                        ),
                      )
                    : const Icon(Icons.cell_tower),
                label: const Text('Start Broadcasting'),
              ),
              const SizedBox(height: 12),
              OutlinedButton.icon(
                onPressed:
                    (_isBusy || !_isAdvertising) ? null : _stopBroadcasting,
                icon: const Icon(Icons.stop_circle_outlined),
                label: const Text('Stop Broadcasting'),
              ),
            ] else ...[
              ElevatedButton.icon(
                onPressed: (_isBusy || _isScanning || !_isAndroid)
                    ? null
                    : _startScanning,
                icon: _isBusy && !_isScanning
                    ? const SizedBox(
                        width: 18,
                        height: 18,
                        child: CircularProgressIndicator(
                          strokeWidth: 2,
                          valueColor:
                              AlwaysStoppedAnimation<Color>(Colors.white),
                        ),
                      )
                    : const Icon(Icons.bluetooth_searching),
                label: const Text('Start Scanning'),
              ),
              const SizedBox(height: 12),
              OutlinedButton.icon(
                onPressed: (_isBusy || !_isScanning) ? null : _stopScanning,
                icon: const Icon(Icons.stop_circle_outlined),
                label: const Text('Stop Scanning'),
              ),
            ],
          ],
        ),
      ),
    );
  }

  Widget _buildDiagnosticsCard(bool isTeacher) {
    return Card(
      child: Padding(
        padding: const EdgeInsets.all(16.0),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text(
              isTeacher ? 'Teacher Advertiser Status' : 'Student Scanner Status',
              style: Theme.of(context).textTheme.titleMedium?.copyWith(
                    fontWeight: FontWeight.bold,
                  ),
            ),
            const SizedBox(height: 12),
            _buildRow('BLE Supported', _boolLabel(_isBleSupported)),
            _buildRow('Bluetooth Enabled', _boolLabel(_isBluetoothOn)),
            if (isTeacher) ...[
              _buildRow(
                'Advertising Status',
                _isAdvertising ? 'Advertising' : 'Stopped',
                valueColor: _isAdvertising ? Colors.green[700] : Colors.grey[700],
              ),
              _buildRow('Plugin State', _peripheralState.name),
              _buildRow('Target Service UUID', testServiceUuid, monospace: true),
            ] else ...[
              _buildRow(
                'Scanning Status',
                _isScanning ? 'Scanning' : 'Stopped',
                valueColor: _isScanning ? Colors.green[700] : Colors.grey[700],
              ),
              _buildRow('Plugin State', _centralState.name),
              _buildRow(
                'Teacher Broadcast',
                _teacherDetected ? 'Detected' : 'Not detected',
                valueColor:
                    _teacherDetected ? Colors.green[700] : Colors.grey[700],
              ),
              _buildRow(
                'Detected Service UUID',
                _detectedServiceUuid ?? '—',
                monospace: _detectedServiceUuid != null,
              ),
              _buildRow(
                'RSSI',
                _lastRssi != null ? '$_lastRssi dBm' : '—',
                valueColor: _lastRssi != null
                    ? Theme.of(context).primaryColor
                    : Colors.grey[600],
                bold: _lastRssi != null,
              ),
              if (_lastSeenAt != null)
                _buildRow(
                  'Last Update',
                  '${DateFormat('HH:mm:ss').format(_lastSeenAt!)} (#$_rssiUpdateCount)',
                ),
            ],
          ],
        ),
      ),
    );
  }

  Widget _buildRow(
    String label,
    String value, {
    Color? valueColor,
    bool monospace = false,
    bool bold = false,
  }) {
    return Padding(
      padding: const EdgeInsets.only(bottom: 10.0),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          SizedBox(
            width: 150,
            child: Text(
              label,
              style: Theme.of(context).textTheme.bodyMedium?.copyWith(
                    color: Colors.grey[700],
                    fontWeight: FontWeight.w500,
                  ),
            ),
          ),
          Expanded(
            child: Text(
              value,
              style: Theme.of(context).textTheme.bodyMedium?.copyWith(
                    color: valueColor ?? Colors.black87,
                    fontWeight: bold ? FontWeight.bold : FontWeight.normal,
                    fontFamily: monospace ? 'monospace' : null,
                    fontSize: monospace ? 12 : null,
                  ),
            ),
          ),
        ],
      ),
    );
  }
}
