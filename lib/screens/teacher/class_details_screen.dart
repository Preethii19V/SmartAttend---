import 'dart:async';
import 'package:flutter/material.dart';
import 'package:intl/intl.dart';
import 'package:provider/provider.dart';
import 'package:qr_flutter/qr_flutter.dart';
import '../../models/user_model.dart';
import '../../services/attendance_service.dart';
import '../../services/ble_service.dart';
import 'attendance_list_screen.dart';

class ClassDetailsScreen extends StatefulWidget {
  final ClassModel classModel;

  const ClassDetailsScreen({super.key, required this.classModel});

  @override
  _ClassDetailsScreenState createState() => _ClassDetailsScreenState();
}

class _ClassDetailsScreenState extends State<ClassDetailsScreen> {
  final BleService _bleService = BleService();

  int _selectedIndex = 0;
  late bool _sessionActive;
  double? _geofenceLat;
  double? _geofenceLng;
  late double _geofenceRadiusMeters;
  DateTime? _sessionStartedAt;
  double? _capturedAccuracy;
  late bool _bleRequired;
  String? _bleServiceUuid;
  bool _isBleAdvertising = false;
  bool _isUpdatingSession = false;
  bool _allowPop = false;

  @override
  void initState() {
    super.initState();
    _sessionActive = widget.classModel.attendanceSessionActive;
    _geofenceLat = widget.classModel.geofenceLat;
    _geofenceLng = widget.classModel.geofenceLng;
    _geofenceRadiusMeters =
        widget.classModel.geofenceRadiusMeters ??
        AttendanceService.geofenceRadiusMeters;
    _sessionStartedAt = widget.classModel.sessionStartedAt;
    _bleRequired = widget.classModel.bleRequired;
    _bleServiceUuid = widget.classModel.bleServiceUuid;
  }

  @override
  void dispose() {
    if (_isBleAdvertising) {
      unawaited(_bleService.stopAdvertising());
    }
    super.dispose();
  }

  String _formatErrorMessage(Object error) {
    final text = error.toString();
    return text.startsWith('Exception: ') ? text.substring(11) : text;
  }

  Future<void> _startOrUpdateSession({bool isUpdate = false}) async {
    if (_isUpdatingSession) return;
    setState(() => _isUpdatingSession = true);

    final attendanceService = context.read<AttendanceService>();
    bool startedBleNow = false;
    try {
      final position = await attendanceService.getCurrentVerifiedPosition();

      bool bleRequired = _bleRequired;
      String? bleServiceUuid = _bleServiceUuid;
      bool bleAdvertising = _isBleAdvertising;
      String bleNote = '';

      if (!isUpdate) {
        final bleSupported = await _bleService.isAdvertisingSupported();
        if (bleSupported) {
          bleServiceUuid = _bleService.generateSessionUuid();
          await _bleService.startAdvertising(bleServiceUuid);
          startedBleNow = true;
          bleRequired = true;
          bleAdvertising = true;
        } else {
          bleRequired = false;
          bleServiceUuid = null;
          bleAdvertising = false;
          bleNote =
              ' BLE advertising is not supported on this device; GPS-only fallback enabled.';
        }
      }

      final startedAt = await attendanceService.startAttendanceSession(
        classId: widget.classModel.id,
        latitude: position.latitude,
        longitude: position.longitude,
        radiusMeters: AttendanceService.geofenceRadiusMeters,
        bleRequired: bleRequired,
        bleServiceUuid: bleServiceUuid,
      );

      if (!mounted) return;
      setState(() {
        _sessionActive = true;
        _geofenceLat = position.latitude;
        _geofenceLng = position.longitude;
        _geofenceRadiusMeters = AttendanceService.geofenceRadiusMeters;
        _sessionStartedAt = startedAt;
        _capturedAccuracy = position.accuracy;
        _bleRequired = bleRequired;
        _bleServiceUuid = bleServiceUuid;
        _isBleAdvertising = bleAdvertising;
      });

      final String accuracyNote =
          position.accuracy > AttendanceService.geofenceRadiusMeters
              ? ' Note: GPS accuracy is ±${position.accuracy.toStringAsFixed(0)} m; move closer to a window for tighter accuracy.'
              : ' (accuracy: ±${position.accuracy.toStringAsFixed(0)} m)';
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(
          content: Text(
            '${isUpdate ? 'Session location updated' : 'Attendance session started'} '
            '(${_geofenceRadiusMeters.toStringAsFixed(0)} m radius)$accuracyNote$bleNote',
          ),
          backgroundColor:
              (position.accuracy > AttendanceService.geofenceRadiusMeters ||
                      (!isUpdate && !bleRequired))
                  ? Colors.orange[700]
                  : Colors.green,
        ),
      );
    } catch (e) {
      if (startedBleNow) {
        await _bleService.stopAdvertising();
      }
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(
          content: Text(_formatErrorMessage(e)),
          backgroundColor: Colors.red,
        ),
      );
    } finally {
      if (mounted) {
        setState(() => _isUpdatingSession = false);
      }
    }
  }

  Future<bool> _endSession({bool showFeedback = true}) async {
    if (_isUpdatingSession) return false;
    setState(() => _isUpdatingSession = true);

    try {
      await _bleService.stopAdvertising();
      if (!mounted) return false;
      await context
          .read<AttendanceService>()
          .endAttendanceSession(widget.classModel.id);

      if (!mounted) return false;
      setState(() {
        _sessionActive = false;
        _bleRequired = false;
        _bleServiceUuid = null;
        _isBleAdvertising = false;
      });

      if (showFeedback) {
        ScaffoldMessenger.of(context).showSnackBar(
          const SnackBar(
            content: Text('Attendance session ended.'),
            backgroundColor: Colors.orange,
          ),
        );
      }
      return true;
    } catch (e) {
      if (!mounted) return false;
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(
          content: Text('Failed to end session: ${_formatErrorMessage(e)}'),
          backgroundColor: Colors.red,
        ),
      );
      return false;
    } finally {
      if (mounted) {
        setState(() => _isUpdatingSession = false);
      }
    }
  }

  Future<void> _confirmLeaveActiveSession() async {
    final shouldEndAndLeave = await showDialog<bool>(
      context: context,
      barrierDismissible: false,
      builder: (dialogContext) => AlertDialog(
        title: const Text('End Active Session?'),
        content: Text(
          _isBleAdvertising
              ? 'Leaving this screen will stop Bluetooth broadcasting and end the active attendance session so students are not blocked from marking attendance.'
              : 'Leaving this screen will end the active attendance session. Do you want to end the session and leave?',
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.of(dialogContext).pop(false),
            child: const Text('Stay'),
          ),
          ElevatedButton(
            onPressed: () => Navigator.of(dialogContext).pop(true),
            style: ElevatedButton.styleFrom(
              backgroundColor: Colors.red[600],
              foregroundColor: Colors.white,
            ),
            child: const Text('End & Leave'),
          ),
        ],
      ),
    );

    if (shouldEndAndLeave != true || !mounted) return;
    final ended = await _endSession(showFeedback: false);
    if (ended && mounted) {
      setState(() => _allowPop = true);
      Navigator.of(context).pop();
    }
  }

  @override
  Widget build(BuildContext context) {
    return PopScope(
      canPop: !_sessionActive || _allowPop,
      onPopInvokedWithResult: (didPop, _) {
        if (!didPop && _sessionActive && !_allowPop) {
          unawaited(_confirmLeaveActiveSession());
        }
      },
      child: Scaffold(
      appBar: AppBar(
        title: Text(widget.classModel.name),
        actions: [
          IconButton(
            icon: const Icon(Icons.share),
            onPressed: () => _showShareDialog(context),
          ),
        ],
      ),
      body: IndexedStack(
        index: _selectedIndex,
        children: [
          _buildOverview(context),
          _buildQRCode(context),
          AttendanceListScreen(classModel: widget.classModel),
        ],
      ),
      bottomNavigationBar: BottomNavigationBar(
        currentIndex: _selectedIndex,
        onTap: (index) {
          setState(() {
            _selectedIndex = index;
          });
        },
        items: const [
          BottomNavigationBarItem(
            icon: Icon(Icons.info),
            label: 'Overview',
          ),
          BottomNavigationBarItem(
            icon: Icon(Icons.qr_code),
            label: 'QR Code',
          ),
          BottomNavigationBarItem(
            icon: Icon(Icons.list),
            label: 'Attendance',
          ),
        ],
      ),
      ),
    );
  }

  Widget _buildOverview(BuildContext context) {
    return Padding(
      padding: const EdgeInsets.all(16.0),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Card(
            child: Padding(
              padding: const EdgeInsets.all(16.0),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(
                    'Class Information',
                    style: Theme.of(context).textTheme.titleLarge?.copyWith(
                      fontWeight: FontWeight.bold,
                    ),
                  ),
                  const SizedBox(height: 16),
                  _buildInfoRow(context, 'Class Name', widget.classModel.name),
                  _buildInfoRow(context, 'Class Code', widget.classModel.id),
                  _buildInfoRow(context, 'Teacher', widget.classModel.teacherName),
                  _buildInfoRow(context, 'Students Enrolled', '${widget.classModel.enrolledStudents.length}'),
                  _buildInfoRow(context, 'Created', DateFormat('MMM dd, yyyy').format(widget.classModel.createdAt)),
                ],
              ),
            ),
          ),
          const SizedBox(height: 16),
          Card(
            color: Colors.blue[50],
            child: Padding(
              padding: const EdgeInsets.all(16.0),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Row(
                    children: [
                      Icon(
                        Icons.info_outline,
                        color: Colors.blue[600],
                      ),
                      const SizedBox(width: 8),
                      Text(
                        'How to use this class',
                        style: Theme.of(context).textTheme.titleMedium?.copyWith(
                          fontWeight: FontWeight.bold,
                          color: Colors.blue[600],
                        ),
                      ),
                    ],
                  ),
                  const SizedBox(height: 12),
                  _buildInstructionStep('1', 'Share the class code with students'),
                  _buildInstructionStep('2', 'Students join using the class code'),
                  _buildInstructionStep('3', 'Generate QR code for attendance'),
                  _buildInstructionStep('4', 'Students scan QR to mark attendance'),
                  _buildInstructionStep('5', 'View attendance records and analytics'),
                ],
              ),
            ),
          ),
        ],
      ),
    );
  }

  Widget _buildQRCode(BuildContext context) {
    final bool hasCoords = _geofenceLat != null && _geofenceLng != null;

    return SingleChildScrollView(
      padding: const EdgeInsets.all(16.0),
      child: Column(
        mainAxisAlignment: MainAxisAlignment.center,
        children: [
          Card(
            color: _sessionActive ? Colors.green[50] : Colors.grey[100],
            child: Padding(
              padding: const EdgeInsets.all(16.0),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  Row(
                    children: [
                      Icon(
                        _sessionActive
                            ? Icons.location_on
                            : Icons.location_off,
                        color: _sessionActive
                            ? Colors.green[700]
                            : Colors.grey[600],
                      ),
                      const SizedBox(width: 8),
                      Expanded(
                        child: Text(
                          _sessionActive
                              ? 'Attendance Session Active'
                              : 'Attendance Session Inactive',
                          style: Theme.of(context)
                              .textTheme
                              .titleMedium
                              ?.copyWith(
                                fontWeight: FontWeight.bold,
                                color: _sessionActive
                                    ? Colors.green[800]
                                    : Colors.grey[700],
                              ),
                        ),
                      ),
                    ],
                  ),
                  const SizedBox(height: 8),
                  Text(
                    'Geofence radius: ${_geofenceRadiusMeters.toStringAsFixed(0)} m',
                    style: Theme.of(context).textTheme.bodyMedium?.copyWith(
                      color: Colors.grey[700],
                    ),
                  ),
                  if (hasCoords) ...[
                    const SizedBox(height: 4),
                    Text(
                      'Center: ${_geofenceLat!.toStringAsFixed(6)}, ${_geofenceLng!.toStringAsFixed(6)}',
                      style: Theme.of(context).textTheme.bodySmall?.copyWith(
                        color: Colors.grey[600],
                      ),
                    ),
                  ],
                  if (_capturedAccuracy != null) ...[
                    const SizedBox(height: 2),
                    Text(
                      'GPS accuracy: ±${_capturedAccuracy!.toStringAsFixed(1)} m',
                      style: Theme.of(context).textTheme.bodySmall?.copyWith(
                        color: _capturedAccuracy! > _geofenceRadiusMeters
                            ? Colors.orange[800]
                            : Colors.grey[600],
                      ),
                    ),
                  ],
                  if (_sessionStartedAt != null) ...[
                    const SizedBox(height: 2),
                    Text(
                      'Updated: ${DateFormat('MMM dd, yyyy • hh:mm a').format(_sessionStartedAt!)}',
                      style: Theme.of(context).textTheme.bodySmall?.copyWith(
                        color: Colors.grey[600],
                      ),
                    ),
                  ],
                  const SizedBox(height: 8),
                  if (_sessionActive && _bleRequired) ...[
                    Row(
                      children: [
                        Icon(
                          _isBleAdvertising
                              ? Icons.bluetooth_connected
                              : Icons.bluetooth_disabled,
                          size: 18,
                          color: _isBleAdvertising
                              ? Colors.green[700]
                              : Colors.orange[800],
                        ),
                        const SizedBox(width: 6),
                        Expanded(
                          child: Text(
                            _isBleAdvertising
                                ? 'BLE Advertising Active (keep screen open)'
                                : 'BLE Required (reopened — restart session to advertise)',
                            style: Theme.of(context)
                                .textTheme
                                .bodySmall
                                ?.copyWith(
                                  color: _isBleAdvertising
                                      ? Colors.green[800]
                                      : Colors.orange[800],
                                  fontWeight: FontWeight.w600,
                                ),
                          ),
                        ),
                      ],
                    ),
                    if (_bleServiceUuid != null) ...[
                      const SizedBox(height: 2),
                      Text(
                        'BLE UUID: ${_bleServiceUuid!.substring(0, 8)}…',
                        style: Theme.of(context).textTheme.bodySmall?.copyWith(
                          color: Colors.grey[600],
                          fontFamily: 'monospace',
                        ),
                      ),
                    ],
                  ] else if (_sessionActive && !_bleRequired) ...[
                    Row(
                      children: [
                        Icon(
                          Icons.warning_amber,
                          size: 18,
                          color: Colors.orange[800],
                        ),
                        const SizedBox(width: 6),
                        Expanded(
                          child: Text(
                            'GPS-only fallback (BLE advertising not supported on this device)',
                            style: Theme.of(context)
                                .textTheme
                                .bodySmall
                                ?.copyWith(
                                  color: Colors.orange[800],
                                  fontWeight: FontWeight.w600,
                                ),
                          ),
                        ),
                      ],
                    ),
                  ] else ...[
                    Text(
                      'BLE Advertising: Inactive',
                      style: Theme.of(context).textTheme.bodySmall?.copyWith(
                        color: Colors.grey[600],
                      ),
                    ),
                  ],
                  const SizedBox(height: 12),
                  if (!_sessionActive)
                    ElevatedButton.icon(
                      onPressed: _isUpdatingSession
                          ? null
                          : () => _startOrUpdateSession(),
                      icon: _isUpdatingSession
                          ? const SizedBox(
                              width: 18,
                              height: 18,
                              child: CircularProgressIndicator(
                                strokeWidth: 2,
                                valueColor: AlwaysStoppedAnimation<Color>(
                                  Colors.white,
                                ),
                              ),
                            )
                          : const Icon(Icons.my_location),
                      label: Text(
                        _isUpdatingSession
                            ? 'Getting Location...'
                            : 'Start Attendance Session',
                      ),
                    )
                  else ...[
                    OutlinedButton.icon(
                      onPressed: _isUpdatingSession
                          ? null
                          : () => _startOrUpdateSession(isUpdate: true),
                      icon: _isUpdatingSession
                          ? const SizedBox(
                              width: 16,
                              height: 16,
                              child: CircularProgressIndicator(strokeWidth: 2),
                            )
                          : const Icon(Icons.my_location),
                      label: Text(
                        _isUpdatingSession
                            ? 'Updating Location...'
                            : 'Update Location',
                      ),
                    ),
                    const SizedBox(height: 8),
                    ElevatedButton.icon(
                      onPressed: _isUpdatingSession ? null : _endSession,
                      style: ElevatedButton.styleFrom(
                        backgroundColor: Colors.red[600],
                        foregroundColor: Colors.white,
                      ),
                      icon: const Icon(Icons.stop_circle_outlined),
                      label: const Text('End Attendance Session'),
                    ),
                  ],
                ],
              ),
            ),
          ),
          const SizedBox(height: 16),
          Card(
            child: Padding(
              padding: const EdgeInsets.all(24.0),
              child: Column(
                children: [
                  Text(
                    'Attendance QR Code',
                    style: Theme.of(context).textTheme.titleLarge?.copyWith(
                      fontWeight: FontWeight.bold,
                    ),
                  ),
                  const SizedBox(height: 8),
                  Text(
                    'Students scan this code to mark attendance',
                    style: Theme.of(context).textTheme.bodyMedium?.copyWith(
                      color: Colors.grey[600],
                    ),
                  ),
                  const SizedBox(height: 24),
                  Container(
                    padding: const EdgeInsets.all(16),
                    decoration: BoxDecoration(
                      color: Colors.white,
                      borderRadius: BorderRadius.circular(12),
                      border: Border.all(color: Colors.grey.shade300),
                    ),
                    child: QrImageView(
                      data: 'attendance:${widget.classModel.id}',
                      version: QrVersions.auto,
                      size: 200.0,
                      foregroundColor: Colors.black,
                    ),
                  ),
                  const SizedBox(height: 16),
                  Text(
                    widget.classModel.name,
                    style: Theme.of(context).textTheme.titleMedium?.copyWith(
                      fontWeight: FontWeight.w600,
                    ),
                  ),
                  Text(
                    'Class Code: ${widget.classModel.id}',
                    style: Theme.of(context).textTheme.bodySmall?.copyWith(
                      color: Colors.grey[600],
                    ),
                  ),
                ],
              ),
            ),
          ),
          const SizedBox(height: 24),
          Card(
            color: Colors.amber[50],
            child: Padding(
              padding: const EdgeInsets.all(16.0),
              child: Row(
                children: [
                  Icon(
                    Icons.warning_amber,
                    color: Colors.amber[700],
                  ),
                  const SizedBox(width: 12),
                  Expanded(
                    child: Text(
                      'Students can only mark attendance once per day per class and must be within ${_geofenceRadiusMeters.toStringAsFixed(0)} m',
                      style: Theme.of(context).textTheme.bodyMedium?.copyWith(
                        color: Colors.amber[700],
                      ),
                    ),
                  ),
                ],
              ),
            ),
          ),
        ],
      ),
    );
  }

  Widget _buildInfoRow(BuildContext context, String label, String value) {
    return Padding(
      padding: const EdgeInsets.only(bottom: 12.0),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          SizedBox(
            width: 120,
            child: Text(
              '$label:',
              style: Theme.of(context).textTheme.bodyMedium?.copyWith(
                fontWeight: FontWeight.w600,
                color: Colors.grey[700],
              ),
            ),
          ),
          Expanded(
            child: Text(
              value,
              style: Theme.of(context).textTheme.bodyMedium,
            ),
          ),
        ],
      ),
    );
  }

  Widget _buildInstructionStep(String number, String instruction) {
    return Padding(
      padding: const EdgeInsets.only(bottom: 8.0),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Container(
            width: 24,
            height: 24,
            decoration: BoxDecoration(
              color: Colors.blue[600],
              shape: BoxShape.circle,
            ),
            child: Center(
              child: Text(
                number,
                style: const TextStyle(
                  color: Colors.white,
                  fontSize: 12,
                  fontWeight: FontWeight.bold,
                ),
              ),
            ),
          ),
          const SizedBox(width: 12),
          Expanded(
            child: Text(
              instruction,
              style: Theme.of(context).textTheme.bodyMedium?.copyWith(
                color: Colors.blue[600],
              ),
            ),
          ),
        ],
      ),
    );
  }

  void _showShareDialog(BuildContext context) {
    showDialog(
      context: context,
      builder: (context) => AlertDialog(
        title: const Text('Share Class Code'),
        content: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            Text('Share this class code with your students:'),
            const SizedBox(height: 16),
            Container(
              padding: const EdgeInsets.all(16),
              decoration: BoxDecoration(
                color: Colors.grey[100],
                borderRadius: BorderRadius.circular(8),
              ),
              child: SelectableText(
                widget.classModel.id,
                style: Theme.of(context).textTheme.headlineSmall?.copyWith(
                  fontWeight: FontWeight.bold,
                  fontFamily: 'monospace',
                ),
              ),
            ),
          ],
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.of(context).pop(),
            child: const Text('Close'),
          ),
        ],
      ),
    );
  }
}