# SmartAttend – QR, GPS & BLE Based Attendance System

SmartAttend is a Flutter-based mobile attendance management application designed to make classroom attendance more convenient and reliable. It combines **QR code scanning, GPS geofencing and Bluetooth Low Energy (BLE) proximity verification** with Firebase integration.

The application provides separate interfaces for teachers and students, allowing teachers to manage classes and attendance sessions while students can join classes and verify their attendance.

## Features

### Teacher Features
- Register and log in using email and password.
- Create and manage classes.
- Share unique class codes with students.
- Generate static QR codes for attendance.
- Start and stop attendance sessions.
- Set the attendance location using the teacher's current GPS location.
- Broadcast BLE signals during attendance sessions.
- View attendance records.
- Update attendance status (Present, Late or Absent).
- Filter and review attendance by date.

### Student Features
- Register and log in using email and password.
- Register with a Student ID.
- Join classes using class codes.
- Scan teacher-generated QR codes.
- Verify attendance location using GPS geofencing.
- Detect the teacher's BLE broadcast for proximity verification.
- View personal attendance history.
- Prevent duplicate attendance marking for the same class and day.

## Attendance Verification

SmartAttend uses multiple verification mechanisms to improve classroom attendance reliability.

### 1. QR Code Verification
- Teachers generate a static QR code for their class.
- Students scan the QR code to initiate attendance verification.
- QR payload format: `attendance:{classId}`.

### 2. GPS Geofencing
- The teacher's current location is used as the attendance session centre.
- A geofencing radius of **50 metres** is configured.
- Student location is checked against the session location.
- Mock GPS detection is included on supported Android devices.

### 3. BLE Proximity Verification
- The teacher's device broadcasts a BLE service signal.
- The student's device scans for the teacher's BLE signal.
- Teacher and student interfaces are role-specific:
  - Teacher: BLE Broadcasting.
  - Student: BLE Scanning.
- BLE signal strength (RSSI) is used as a proximity indicator.

### 4. Firebase Attendance Recording
- Attendance records are stored in Cloud Firestore.
- Duplicate attendance checks are performed.
- Attendance is recorded when network connectivity allows the Firebase operation to complete.

**Note:** GPS and BLE checks are client-side verification mechanisms. BLE signal strength can fluctuate due to walls, device hardware and environmental conditions. These checks should not be treated as tamper-proof location authentication.

## Technology Stack

| Component | Technology |
|---|---|
| Frontend | Flutter & Dart |
| Authentication | Firebase Authentication |
| Database | Cloud Firestore |
| State Management | Provider |
| QR Generation | qr_flutter |
| QR Scanning | mobile_scanner |
| Location | geolocator |
| Bluetooth | flutter_ble_peripheral, flutter_ble_central |

## Project Structure

```text
lib/
├── main.dart
├── firebase_options.dart
├── models/
│   └── user_model.dart
├── services/
│   ├── auth_service.dart
│   ├── attendance_service.dart
│   └── ble_service.dart
├── screens/
│   ├── auth/
│   │   ├── login_screen.dart
│   │   └── register_screen.dart
│   ├── ble/
│   │   └── ble_prototype_screen.dart
│   ├── student/
│   │   ├── student_home.dart
│   │   ├── qr_scanner_screen.dart
│   │   ├── student_attendance_history.dart
│   │   └── join_class_screen.dart
│   ├── teacher/
│   │   ├── teacher_home.dart
│   │   ├── create_class_screen.dart
│   │   ├── class_details_screen.dart
│   │   └── attendance_list_screen.dart
│   └── auth_wrapper.dart
└── utils/
    └── theme.dart
```

## Installation and Setup

### Prerequisites
- Flutter SDK 3.35.4 or compatible version.
- Dart SDK compatible with the Flutter installation.
- Android SDK.
- Android device with camera, GPS and BLE support.
- Firebase project.

### 1. Clone the Repository

```bash
git clone https://github.com/Preethii19V/SmartAttend---.git
cd SmartAttend---
```

### 2. Install Dependencies

```bash
flutter pub get
```

### 3. Configure Firebase

1. Create a project in the [Firebase Console](https://console.firebase.google.com/).
2. Enable Email/Password authentication.
3. Create a Cloud Firestore database.
4. Configure Firebase for the Android application.
5. Place the Android `google-services.json` file inside `android/app/`.
6. Generate or configure `lib/firebase_options.dart` using FlutterFire CLI.

Do not commit private credentials or service-account keys to the repository.

### 4. Run the Application

```bash
flutter run
```

To build an Android debug APK:

```bash
flutter build apk --debug
```

## Application Workflow

### Teacher Workflow

1. Register or log in as a teacher.
2. Create a class.
3. Share the class code with students.
4. Open the class attendance section.
5. Start the attendance session to establish the GPS location and BLE broadcast.
6. Students scan the class QR code and complete the verification process.
7. View and manage attendance records.

### Student Workflow

1. Register or log in as a student.
2. Enter a Student ID during registration.
3. Join a class using the teacher's class code.
4. Open the QR scanner.
5. Scan the teacher's class QR code.
6. Complete GPS and BLE verification.
7. View attendance history from the student dashboard.

## Firestore Collections

### Users

Stores user profiles, roles and student information.

### Classes

Stores class details, teacher information, enrolled students and attendance session information, including geofence coordinates and radius.

### Attendance

Stores attendance records, including:
- Class ID and class name.
- Student ID and student name.
- Attendance timestamp.
- Attendance date.
- Attendance status.
- Optional notes.

## Permissions

The Android application uses permissions for:

- Camera access for QR scanning.
- Internet connectivity for Firebase.
- Location access for GPS verification.
- Bluetooth scanning and advertising for BLE verification.

The required permissions are declared in the Android application manifest.

## Future Enhancements

- Push notifications for attendance reminders.
- Attendance export to CSV.
- Attendance analytics and reports.
- Bulk student import.
- Class schedule management.
- Stronger server-side attendance validation.
- Improved offline attendance synchronisation.

## Support

For questions, suggestions or contributions, please open an issue in this repository.
