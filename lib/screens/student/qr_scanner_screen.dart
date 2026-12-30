import 'dart:async';
import 'package:flutter/material.dart';
import 'package:provider/provider.dart';
import 'package:mobile_scanner/mobile_scanner.dart';
import '../../services/auth_service.dart';
import '../../services/attendance_service.dart';
import '../../services/ble_service.dart';

class QRScannerScreen extends StatefulWidget {
  const QRScannerScreen({super.key});

  @override
  State<QRScannerScreen> createState() => _QRScannerScreenState();
}

class _QRScannerScreenState extends State<QRScannerScreen> {
  final MobileScannerController controller = MobileScannerController();
  final BleService _bleService = BleService();
  bool _isProcessing = false;
  String _processingMessage = 'Marking attendance...';
  StreamSubscription<Object?>? _scanSubscription;

  @override
  void dispose() {
    _scanSubscription?.cancel();
    controller.dispose();
    super.dispose();
  }

  @override
  void initState() {
    super.initState();
    _scanSubscription = controller.barcodes.listen((capture) async {
      if (_isProcessing || !mounted) return;

      final List<Barcode> barcodes = capture.barcodes;
      for (final barcode in barcodes) {
        final String? code = barcode.rawValue;
        if (code != null) {
          setState(() {
            _isProcessing = true;
            _processingMessage = 'Checking QR code...';
          });
          try {
            await _handleQRCodeScanned(code);
          } finally {
            if (mounted) {
              setState(() => _isProcessing = false);
            }
          }
          break;
        }
      }
    });
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      body: Stack(
        children: [
          MobileScanner(
            controller: controller,
            fit: BoxFit.cover,
          ),
          Positioned(
            top: MediaQuery.of(context).padding.top + 16,
            left: 16,
            right: 16,
            child: Card(
              child: Padding(
                padding: const EdgeInsets.all(16.0),
                child: Column(
                  children: [
                    Icon(
                      Icons.qr_code_scanner,
                      size: 40,
                      color: Theme.of(context).primaryColor,
                    ),
                    const SizedBox(height: 8),
                    Text(
                      'Scan Class QR Code',
                      style: Theme.of(context).textTheme.titleMedium?.copyWith(
                        fontWeight: FontWeight.bold,
                      ),
                    ),
                    const SizedBox(height: 4),
                    Text(
                      'Position the QR code within the frame',
                      style: Theme.of(context).textTheme.bodySmall?.copyWith(
                        color: Colors.grey[600],
                      ),
                    ),
                  ],
                ),
              ),
            ),
          ),
          Positioned(
            bottom: 100,
            left: 0,
            right: 0,
            child: Center(
              child: FloatingActionButton(
                onPressed: () async {
                  await controller.toggleTorch();
                  if (!mounted) return;
                  setState(() {}); // just refresh icon
                },
                backgroundColor: Colors.black54,
                child: Icon(
                  Icons.flash_on, // optional: always show flash_on
                  color: Colors.white,
                ),
              ),
            ),
          ),
          if (_isProcessing)
            Container(
              color: Colors.black54,
              child: Center(
                child: Card(
                  child: Padding(
                    padding: const EdgeInsets.all(24.0),
                    child: Column(
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        const CircularProgressIndicator(),
                        const SizedBox(height: 16),
                        Text(_processingMessage),
                      ],
                    ),
                  ),
                ),
              ),
            ),
        ],
      ),
    );
  }

  Future<void> _handleQRCodeScanned(String qrCode) async {
    try {
      if (!qrCode.startsWith('attendance:')) {
        throw Exception('Invalid QR code format');
      }

      String classId = qrCode.substring('attendance:'.length).trim();
      if (classId.isEmpty) {
        throw Exception('Invalid QR code format');
      }

      final user = context.read<AuthService>().currentUser;
      final studentId = user?.studentId;
      if (user == null || studentId == null || studentId.isEmpty) {
        throw Exception('Student profile not found. Please sign in again.');
      }

      final attendanceService = context.read<AttendanceService>();

      // 1. Check duplicate attendance & active session before GPS/BLE work.
      if (mounted) {
        setState(() {
          _processingMessage = 'Checking session and attendance status...';
        });
      }
      final session = await attendanceService.prepareAttendanceCheck(
        classId: classId,
        studentId: studentId,
      );
      if (!mounted) return;

      // 2. Capture verified student GPS & enforce 50m geofence before BLE scan.
      setState(() => _processingMessage = 'Getting your GPS location...');
      final position = await attendanceService.getCurrentVerifiedPosition();
      if (!mounted) return;

      attendanceService.validateGeofenceDistance(
        teacherLat: session.teacherLat,
        teacherLng: session.teacherLng,
        studentLatitude: position.latitude,
        studentLongitude: position.longitude,
        radiusMeters: session.radiusMeters,
        studentAccuracy: position.accuracy,
      );

      // 3. Verify teacher's session BLE broadcast when required.
      BleVerificationResult? bleResult;
      bool usedGpsOnlyFallback = false;
      if (session.bleRequired) {
        final expectedUuid = session.bleServiceUuid;
        if (expectedUuid == null || expectedUuid.isEmpty) {
          throw Exception(
            'Session Bluetooth ID is missing. Please ask your teacher to restart the session.',
          );
        }
        if (!_bleService.isAndroid) {
          throw Exception(
            'This attendance session requires Android Bluetooth verification.',
          );
        }

        setState(() {
          _processingMessage =
              'Verifying classroom Bluetooth signal (6 seconds)...';
        });

        bleResult = await _bleService.scanForSessionUuid(expectedUuid);
        if (!mounted) return;

        if (!bleResult.detected) {
          throw Exception(
            'Teacher Bluetooth signal was not detected. Make sure you are near your teacher '
            'with Bluetooth enabled and try again.',
          );
        }
      } else {
        usedGpsOnlyFallback = true;
      }

      // 4. Mark attendance (existing Firestore schema kept 100% unchanged).
      setState(() => _processingMessage = 'Marking attendance...');
      final distanceMeters = await attendanceService.markAttendance(
        classId: classId,
        studentId: studentId,
        studentName: user.name,
        studentLatitude: position.latitude,
        studentLongitude: position.longitude,
        studentAccuracy: position.accuracy,
        prefetchedSession: session,
      );

      if (!mounted) return;
      await _showSuccessDialog(
        distanceMeters: distanceMeters,
        accuracyMeters: position.accuracy,
        bleResult: bleResult,
        usedGpsOnlyFallback: usedGpsOnlyFallback,
      );
    } catch (e) {
      if (!mounted) return;
      final message = e.toString();
      await _showErrorDialog(
        message.startsWith('Exception: ') ? message.substring(11) : message,
      );
    }
  }

  Future<void> _showSuccessDialog({
    required double distanceMeters,
    required double accuracyMeters,
    BleVerificationResult? bleResult,
    bool usedGpsOnlyFallback = false,
  }) async {
    final String bleSummary;
    if (bleResult != null && bleResult.detected) {
      final medianText = bleResult.medianRssi != null
          ? '${bleResult.medianRssi!.toStringAsFixed(1)} dBm'
          : 'N/A';
      bleSummary =
          '\nBLE: Detected (median RSSI: $medianText, ${bleResult.sampleCount} samples)'
          '\n(RSSI is measurement-only)';
    } else if (usedGpsOnlyFallback) {
      bleSummary =
          '\nBLE: GPS-only fallback (teacher device does not support BLE advertising)';
    } else {
      bleSummary = '';
    }

    await showDialog<void>(
      context: context,
      barrierDismissible: false,
      builder: (context) => AlertDialog(
        title: Row(
          children: const [
            Icon(Icons.check_circle, color: Colors.green, size: 32),
            SizedBox(width: 12),
            Text('Success!'),
          ],
        ),
        content: Text(
          'Your attendance has been marked successfully.\n\n'
          'Distance: ${distanceMeters.toStringAsFixed(1)} m from classroom\n'
          'GPS accuracy: ±${accuracyMeters.toStringAsFixed(1)} m'
          '$bleSummary',
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.of(context).pop(),
            child: const Text('OK'),
          ),
        ],
      ),
    );
  }

  Future<void> _showErrorDialog(String error) async {
    await showDialog<void>(
      context: context,
      barrierDismissible: false,
      builder: (context) => AlertDialog(
        title: Row(
          children: const [
            Icon(Icons.error, color: Colors.red, size: 32),
            SizedBox(width: 12),
            Text('Error'),
          ],
        ),
        content: Text(error),
        actions: [
          TextButton(
            onPressed: () => Navigator.of(context).pop(),
            child: const Text('OK'),
          ),
        ],
      ),
    );
  }
}
