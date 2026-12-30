import 'dart:async';
import 'package:flutter/foundation.dart';
import 'package:cloud_firestore/cloud_firestore.dart';
import 'package:geolocator/geolocator.dart';
import '../models/user_model.dart';

/// Session metadata fetched once before GPS/BLE checks to avoid extra reads.
class AttendanceSessionInfo {
  final String classId;
  final String className;
  final double teacherLat;
  final double teacherLng;
  final double radiusMeters;
  final bool bleRequired;
  final String? bleServiceUuid;
  final String dateStr;

  const AttendanceSessionInfo({
    required this.classId,
    required this.className,
    required this.teacherLat,
    required this.teacherLng,
    required this.radiusMeters,
    required this.bleRequired,
    required this.bleServiceUuid,
    required this.dateStr,
  });
}

class AttendanceService extends ChangeNotifier {
  static const double geofenceRadiusMeters = 50.0;
  static const double maxAcceptableAccuracyMeters = 100.0;
  static const Duration locationTimeout = Duration(seconds: 15);

  final FirebaseFirestore _firestore = FirebaseFirestore.instance;

  // Obtain and validate current high-accuracy GPS position
  Future<Position> getCurrentVerifiedPosition() async {
    final serviceEnabled = await Geolocator.isLocationServiceEnabled();
    if (!serviceEnabled) {
      throw Exception(
        'Location services (GPS) are turned off. Please enable GPS and try again.',
      );
    }

    LocationPermission permission = await Geolocator.checkPermission();
    if (permission == LocationPermission.denied) {
      permission = await Geolocator.requestPermission();
    }

    if (permission == LocationPermission.denied) {
      throw Exception(
        'Location permission was denied. Please grant location access to continue.',
      );
    }

    if (permission == LocationPermission.deniedForever) {
      throw Exception(
        'Location permission is permanently denied. Please enable it in app settings.',
      );
    }

    late final Position position;
    try {
      position = await Geolocator.getCurrentPosition(
        locationSettings: const LocationSettings(
          accuracy: LocationAccuracy.high,
          timeLimit: locationTimeout,
        ),
      );
    } on TimeoutException {
      throw Exception(
        'Timed out while getting your GPS location. Move to a spot with better signal and try again.',
      );
    }

    if (!kIsWeb &&
        defaultTargetPlatform == TargetPlatform.android &&
        position.isMocked) {
      throw Exception(
        'Mock GPS location detected. Please disable fake location apps and try again.',
      );
    }

    if (!position.latitude.isFinite ||
        !position.longitude.isFinite ||
        !position.accuracy.isFinite) {
      throw Exception(
        'Invalid GPS location data received. Please try again.',
      );
    }

    if (position.accuracy > maxAcceptableAccuracyMeters) {
      throw Exception(
        'GPS accuracy is too low (±${position.accuracy.toStringAsFixed(0)} m). '
        'Move near a window or outdoors and try again.',
      );
    }

    return position;
  }

  // Start or update the teacher's geofenced (+ optional BLE) attendance session
  Future<DateTime> startAttendanceSession({
    required String classId,
    required double latitude,
    required double longitude,
    double radiusMeters = geofenceRadiusMeters,
    bool bleRequired = false,
    String? bleServiceUuid,
  }) async {
    if (!latitude.isFinite || !longitude.isFinite) {
      throw Exception('Invalid teacher GPS coordinates.');
    }

    final trimmedUuid = bleServiceUuid?.trim();
    final effectiveBleUuid =
        bleRequired && trimmedUuid != null && trimmedUuid.isNotEmpty
            ? trimmedUuid
            : null;

    final startedAt = DateTime.now();
    try {
      await _firestore.collection('classes').doc(classId).update({
        'attendanceSessionActive': true,
        'geofenceLat': latitude,
        'geofenceLng': longitude,
        'geofenceRadiusMeters': radiusMeters,
        'sessionStartedAt': startedAt.millisecondsSinceEpoch,
        'bleRequired': bleRequired,
        'bleServiceUuid': effectiveBleUuid,
      });
      return startedAt;
    } catch (e) {
      print('Start attendance session error: $e');
      rethrow;
    }
  }

  // End the teacher's active attendance session and clear BLE session UUID
  Future<void> endAttendanceSession(String classId) async {
    try {
      await _firestore.collection('classes').doc(classId).update({
        'attendanceSessionActive': false,
        'bleRequired': false,
        'bleServiceUuid': null,
      });
    } catch (e) {
      print('End attendance session error: $e');
      rethrow;
    }
  }

  String _todayDateStr() {
    final today = DateTime.now();
    return '${today.year}-${today.month.toString().padLeft(2, '0')}-${today.day.toString().padLeft(2, '0')}';
  }

  // Checks duplicate attendance and active session metadata before GPS/BLE work.
  Future<AttendanceSessionInfo> prepareAttendanceCheck({
    required String classId,
    required String studentId,
  }) async {
    final dateStr = _todayDateStr();

    QuerySnapshot existingAttendance = await _firestore
        .collection('attendance')
        .where('classId', isEqualTo: classId)
        .where('studentId', isEqualTo: studentId)
        .where('dateStr', isEqualTo: dateStr)
        .get();

    if (existingAttendance.docs.isNotEmpty) {
      throw Exception('Attendance already marked for today');
    }

    DocumentSnapshot classDoc =
        await _firestore.collection('classes').doc(classId).get();
    if (!classDoc.exists) {
      throw Exception('Class not found');
    }

    Map<String, dynamic> classData =
        classDoc.data() as Map<String, dynamic>? ?? {};
    String className = classData['name'] ?? 'Unknown Class';

    final bool isSessionActive = classData['attendanceSessionActive'] == true;
    final double? teacherLat = (classData['geofenceLat'] as num?)?.toDouble();
    final double? teacherLng = (classData['geofenceLng'] as num?)?.toDouble();

    if (!isSessionActive ||
        teacherLat == null ||
        teacherLng == null ||
        !teacherLat.isFinite ||
        !teacherLng.isFinite) {
      throw Exception(
        'No active attendance session for this class. Please ask your teacher to start the session.',
      );
    }

    final rawBleUuid = classData['bleServiceUuid'];
    final String? bleServiceUuid =
        rawBleUuid is String && rawBleUuid.trim().isNotEmpty
            ? rawBleUuid.trim()
            : null;

    return AttendanceSessionInfo(
      classId: classId,
      className: className,
      teacherLat: teacherLat,
      teacherLng: teacherLng,
      radiusMeters: geofenceRadiusMeters,
      bleRequired: classData['bleRequired'] == true,
      bleServiceUuid: bleServiceUuid,
      dateStr: dateStr,
    );
  }

  // Validates the 50m GPS geofence and returns the measured distance in metres.
  double validateGeofenceDistance({
    required double teacherLat,
    required double teacherLng,
    required double studentLatitude,
    required double studentLongitude,
    double radiusMeters = geofenceRadiusMeters,
    double? studentAccuracy,
  }) {
    if (!studentLatitude.isFinite || !studentLongitude.isFinite) {
      throw Exception('Invalid student GPS location. Please try again.');
    }

    final double distanceMeters = Geolocator.distanceBetween(
      teacherLat,
      teacherLng,
      studentLatitude,
      studentLongitude,
    );

    if (!distanceMeters.isFinite || distanceMeters > radiusMeters) {
      final String accuracyNote =
          studentAccuracy != null && studentAccuracy.isFinite
              ? ' (GPS accuracy: ±${studentAccuracy.toStringAsFixed(0)} m)'
              : '';
      throw Exception(
        'You are ${distanceMeters.toStringAsFixed(1)} m away from the classroom. '
        'Attendance is only allowed within ${radiusMeters.toStringAsFixed(0)} m$accuracyNote.',
      );
    }

    return distanceMeters;
  }

  // Create a new class
  Future<String> createClass({
    required String name,
    required String teacherId,
    required String teacherName,
  }) async {
    try {
      DocumentReference docRef = await _firestore.collection('classes').add({
        'name': name,
        'teacherId': teacherId,
        'teacherName': teacherName,
        'enrolledStudents': <String>[],
        'createdAt': DateTime.now().millisecondsSinceEpoch,
        'isActive': true,
      });

      await docRef.update({'id': docRef.id});
      return docRef.id;
    } catch (e) {
      print('Create class error: $e');
      rethrow;
    }
  }

  // Get classes for teacher
  Stream<List<ClassModel>> getTeacherClasses(String teacherId) {
    return _firestore
        .collection('classes')
        .where('teacherId', isEqualTo: teacherId)
        .where('isActive', isEqualTo: true)
        .snapshots()
        .map((snapshot) {
      return snapshot.docs.map((doc) {
        Map<String, dynamic> data = doc.data();
        data['id'] = doc.id;
        return ClassModel.fromMap(data);
      }).toList();
    });
  }

  // Get classes for student
  Stream<List<ClassModel>> getStudentClasses(List<String> classIds) {
    if (classIds.isEmpty) {
      return Stream.value([]);
    }

    return _firestore
        .collection('classes')
        .where(FieldPath.documentId, whereIn: classIds)
        .where('isActive', isEqualTo: true)
        .snapshots()
        .map((snapshot) {
      return snapshot.docs.map((doc) {
        Map<String, dynamic> data = doc.data();
        data['id'] = doc.id;
        return ClassModel.fromMap(data);
      }).toList();
    });
  }

  // Mark attendance by QR scan with 50m GPS geofence check.
  // Keeps existing Firestore attendance document fields 100% unchanged.
  Future<double> markAttendance({
    required String classId,
    required String studentId,
    required String studentName,
    required double studentLatitude,
    required double studentLongitude,
    double? studentAccuracy,
    AttendanceSessionInfo? prefetchedSession,
  }) async {
    try {
      final session = prefetchedSession ??
          await prepareAttendanceCheck(
            classId: classId,
            studentId: studentId,
          );

      final distanceMeters = validateGeofenceDistance(
        teacherLat: session.teacherLat,
        teacherLng: session.teacherLng,
        studentLatitude: studentLatitude,
        studentLongitude: studentLongitude,
        radiusMeters: session.radiusMeters,
        studentAccuracy: studentAccuracy,
      );

      // Mark attendance
      await _firestore.collection('attendance').add({
        'id': '',
        'classId': session.classId,
        'className': session.className,
        'studentId': studentId,
        'studentName': studentName,
        'timestamp': DateTime.now().millisecondsSinceEpoch,
        'status': 'present',
        'dateStr': session.dateStr,
        'notes': null,
      });

      return distanceMeters;
    } catch (e) {
      print('Mark attendance error: $e');
      rethrow;
    }
  }

  // Get attendance records for a class
  Stream<List<AttendanceRecord>> getClassAttendance(String classId, {DateTime? date}) {
    Query query = _firestore
        .collection('attendance')
        .where('classId', isEqualTo: classId);

    if (date != null) {
      String dateStr = '${date.year}-${date.month.toString().padLeft(2, '0')}-${date.day.toString().padLeft(2, '0')}';
      query = query.where('dateStr', isEqualTo: dateStr);
    }

    return query
        .orderBy('timestamp', descending: true)
        .snapshots()
        .map((snapshot) {
      return snapshot.docs.map((doc) {
        Map<String, dynamic> data = doc.data() as Map<String, dynamic>;
        data['id'] = doc.id;
        return AttendanceRecord.fromMap(data);
      }).toList();
    });
  }

  // Get student's attendance history
  Stream<List<AttendanceRecord>> getStudentAttendance(String studentId) {
    return _firestore
        .collection('attendance')
        .where('studentId', isEqualTo: studentId)
        .orderBy('timestamp', descending: true)
        .snapshots()
        .map((snapshot) {
      return snapshot.docs.map((doc) {
        Map<String, dynamic> data = doc.data();
        data['id'] = doc.id;
        return AttendanceRecord.fromMap(data);
      }).toList();
    });
  }

  // Update attendance status
  Future<void> updateAttendanceStatus(String attendanceId, String status, {String? notes}) async {
    try {
      await _firestore.collection('attendance').doc(attendanceId).update({
        'status': status,
        'notes': notes,
      });
    } catch (e) {
      print('Update attendance status error: $e');
      rethrow;
    }
  }

  // Join class (for students)
  Future<void> joinClass(String classCode, String studentId) async {
    try {
      // Find class by ID
      DocumentSnapshot classDoc = await _firestore.collection('classes').doc(classCode).get();

      if (!classDoc.exists) {
        throw Exception('Class not found');
      }

      Map<String, dynamic> classData = classDoc.data() as Map<String, dynamic>;
      List<String> enrolledStudents = List<String>.from(classData['enrolledStudents'] ?? []);

      if (!enrolledStudents.contains(studentId)) {
        enrolledStudents.add(studentId);

        await _firestore.collection('classes').doc(classCode).update({
          'enrolledStudents': enrolledStudents,
        });
      }
    } catch (e) {
      print('Join class error: $e');
      rethrow;
    }
  }
}