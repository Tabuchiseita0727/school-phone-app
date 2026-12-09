import 'dart:async';
import 'package:flutter/material.dart';
import 'package:qr_flutter/qr_flutter.dart';
import 'package:firebase_core/firebase_core.dart';
import 'package:cloud_firestore/cloud_firestore.dart';
import 'package:geolocator/geolocator.dart';
import 'package:mobile_scanner/mobile_scanner.dart';
import 'package:flutter_map/flutter_map.dart';
import 'package:latlong2/latlong.dart';

void main() async {
  WidgetsFlutterBinding.ensureInitialized();

  await Firebase.initializeApp(
    options: const FirebaseOptions(
      apiKey: "AIzaSyAHCa3L7Weq-kM_NVDEpm7Ow64ZMghjpuY",
      authDomain: "school-phone-app.firebaseapp.com",
      projectId: "school-phone-app",
      storageBucket: "school-phone-app.firebasestorage.app",
      messagingSenderId: "253274629538",
      appId: "1:253274629538:web:d12e82ed31558a94b3fefb",
    ),
  );

  runApp(const SchoolPhoneApp());
}

class SchoolPhoneApp extends StatelessWidget {
  const SchoolPhoneApp({super.key});

  @override
  Widget build(BuildContext context) {
    return MaterialApp(
      title: 'スマート登下校＆スマホ管理システム',
      debugShowCheckedModeBanner: false,
      theme: ThemeData(
        useMaterial3: true,
        scaffoldBackgroundColor: const Color(0xFFF4F7FB),
        colorScheme: ColorScheme.fromSeed(
          seedColor: const Color(0xFF2563EB),
          brightness: Brightness.light,
        ),
        fontFamily: 'Yu Gothic UI',
      ),
      home: const AppRootController(),
    );
  }
}

class AppRootController extends StatefulWidget {
  const AppRootController({super.key});

  @override
  State<AppRootController> createState() => _AppRootControllerState();
}

class _AppRootControllerState extends State<AppRootController> {
  final FirebaseFirestore _db = FirebaseFirestore.instance;

  String _currentAppMode = 'none';
  String _loggedInStudentId = '1';

  StreamSubscription<Position>? _positionStreamSub;
  StreamSubscription<DocumentSnapshot>? _remoteRequestSub;
  Timer? _periodicGpsTimer;
  Timer? _dailyCheckTimer;

  double _schoolLat = 35.681236;
  double _schoolLng = 139.767125;
  bool _isAutoTracking = false;
  String _gpsStatusMessage = 'GPS自動見守り待機中...';

  @override
  void initState() {
    super.initState();
    _initializeAndCheckDailyReset();
    _dailyCheckTimer = Timer.periodic(const Duration(minutes: 1), (_) {
      _checkAndPerformAutoDailyReset();
    });
  }

  @override
  void dispose() {
    _stopAutoGpsTracking();
    _dailyCheckTimer?.cancel();
    super.dispose();
  }

  String _getTodayDateStr() {
    final now = DateTime.now();
    return '${now.year}-${now.month.toString().padLeft(2, '0')}-${now.day.toString().padLeft(2, '0')}';
  }

  String _getCurrentTimeStr() {
    final now = TimeOfDay.now();
    return '${now.hour.toString().padLeft(2, '0')}:${now.minute.toString().padLeft(2, '0')}';
  }

  Future<void> _initializeAndCheckDailyReset() async {
    try {
      final snapshot = await _db.collection('students').get();
      if (snapshot.docs.isEmpty) {
        final todayStr = _getTodayDateStr();
        final initialStudents = [
          {
            'number': '1',
            'name': '青木 太郎',
            'status': '未提出',
            'gpsStatus': '登校中（自宅エリア出発済）',
            'updatedAt': '07:45',
            'lat': 35.6815,
            'lng': 139.7660,
            'schoolLat': 35.681236,
            'schoolLng': 139.767125,
            'isSosActive': false,
          },
          {
            'number': '2',
            'name': '伊藤 花子',
            'status': '提出済',
            'gpsStatus': '学校到着済',
            'updatedAt': '08:05',
            'lat': 35.681236,
            'lng': 139.767125,
            'schoolLat': 35.681236,
            'schoolLng': 139.767125,
            'isSosActive': false,
          },
          {
            'number': '3',
            'name': '佐藤 健太',
            'status': '本日持参なし',
            'gpsStatus': '学校到着済',
            'updatedAt': '07:30',
            'lat': 35.681236,
            'lng': 139.767125,
            'schoolLat': 35.681236,
            'schoolLng': 139.767125,
            'isSosActive': false,
          },
          {
            'number': '4',
            'name': '鈴木 美咲',
            'status': '未提出',
            'gpsStatus': '登校中（自宅エリア出発済）',
            'updatedAt': '07:50',
            'lat': 35.6825,
            'lng': 139.7650,
            'schoolLat': 35.681236,
            'schoolLng': 139.767125,
            'isSosActive': false,
          },
          {
            'number': '5',
            'name': '高橋 翔太',
            'status': '未提出',
            'gpsStatus': '登校中（自宅エリア出発済）',
            'updatedAt': '07:55',
            'lat': 35.6800,
            'lng': 139.7685,
            'schoolLat': 35.681236,
            'schoolLng': 139.767125,
            'isSosActive': false,
          },
        ];
        for (var s in initialStudents) {
          await _db.collection('students').doc(s['number'].toString()).set(s);
        }
        await _db.collection('system').doc('daily_reset').set({'lastResetDate': todayStr});
      } else {
        await _checkAndPerformAutoDailyReset();
      }
    } catch (e) {
      debugPrint('初期化・自動リセット確認エラー: $e');
    }
  }

  Future<void> _checkAndPerformAutoDailyReset({bool forceReset = false}) async {
    try {
      final todayStr = _getTodayDateStr();
      final sysRef = _db.collection('system').doc('daily_reset');
      final sysSnap = await sysRef.get();

      final String lastResetDate = sysSnap.exists ? (sysSnap.data()?['lastResetDate'] ?? '') : '';

      if (lastResetDate != todayStr || forceReset) {
        await sysRef.set({
          'lastResetDate': todayStr,
          'resetTime': _getCurrentTimeStr(),
        });

        final studentsSnap = await _db.collection('students').get();
        for (var doc in studentsSnap.docs) {
          await doc.reference.update({
            'status': '未提出',
            'gpsStatus': '登校前・登校中',
            'updatedAt': '--:--',
            'isSosActive': false,
            'sosTime': '',
          });
        }

        final notesSnap = await _db.collection('notifications').get();
        for (var doc in notesSnap.docs) {
          final data = doc.data();
          if (forceReset || data['date'] != todayStr) {
            await doc.reference.delete();
          }
        }

        if (mounted && forceReset) {
          _showCustomSnackBar('🌅 朝の日次リセットを実行しました（全員を未提出にし、通知履歴を本日分にクリアしました）', Colors.indigo);
        }
      }
    } catch (e) {
      debugPrint('日次自動リセットエラー: $e');
    }
  }

  // ★新機能：緊急SOSを発信（最新GPSを取得して保護者と先生へ即時通報！）
  Future<void> _sendSosAlert(String studentId, String studentName) async {
    final timeStr = _getCurrentTimeStr();
    final todayStr = _getTodayDateStr();

    double? latestLat;
    double? latestLng;

    try {
      LocationPermission permission = await Geolocator.checkPermission();
      if (permission == LocationPermission.denied) {
        permission = await Geolocator.requestPermission();
      }
      if (permission == LocationPermission.always || permission == LocationPermission.whileInUse) {
        final pos = await Geolocator.getCurrentPosition(desiredAccuracy: LocationAccuracy.high);
        latestLat = pos.latitude;
        latestLng = pos.longitude;
      }
    } catch (_) {}

    final Map<String, dynamic> updateData = {
      'isSosActive': true,
      'sosTime': timeStr,
      'gpsStatus': '🚨 SOS緊急発信中！',
      'updatedAt': timeStr,
    };
    if (latestLat != null && latestLng != null) {
      updateData['lat'] = latestLat;
      updateData['lng'] = latestLng;
    }

    await _db.collection('students').doc(studentId).update(updateData);

    await _db.collection('notifications').add({
      'studentId': studentId,
      'studentName': studentName,
      'title': '🚨 【緊急SOS】$studentName からSOS発信がありました！',
      'subtitle': latestLat != null
          ? '緊急位置情報 (緯度:${latestLat.toStringAsFixed(4)}, 経度:${latestLng!.toStringAsFixed(4)})・直ちにマップと安全を確認してください'
          : '生徒がSOSボタンを押しました。直ちにマップと安全を確認してください',
      'time': timeStr,
      'date': todayStr,
      'type': 'sos',
      'createdAt': FieldValue.serverTimestamp(),
    });

    if (!mounted) return;
    _showCustomSnackBar('🚨 緊急SOSを保護者と先生へ送信しました！安全な場所へ移動してください！', Colors.red.shade800);
  }

  // ★新機能：SOSの解除（安全確認完了）
  Future<void> _resolveSosAlert(String studentId, String studentName, String resolvedBy) async {
    final timeStr = _getCurrentTimeStr();
    final todayStr = _getTodayDateStr();

    await _db.collection('students').doc(studentId).update({
      'isSosActive': false,
      'sosTime': '',
      'gpsStatus': '安全確認済（SOS解除）',
      'updatedAt': timeStr,
    });

    await _db.collection('notifications').add({
      'studentId': studentId,
      'studentName': studentName,
      'title': '✅ SOS警報が解除されました（安全確認済）',
      'subtitle': '$resolvedBy により安全を確認・解除しました',
      'time': timeStr,
      'date': todayStr,
      'type': 'sos_resolved',
      'createdAt': FieldValue.serverTimestamp(),
    });

    if (!mounted) return;
    _showCustomSnackBar('✅ $studentName のSOS警報を解除しました（安全確認済）', Colors.teal.shade700);
  }

  Future<void> _startAutoGpsTracking(String studentId, String studentName) async {
    _stopAutoGpsTracking();

    setState(() {
      _isAutoTracking = true;
      _gpsStatusMessage = '🛰️ 保護者へ現在地をリアルタイム自動発信中...';
    });

    try {
      LocationPermission permission = await Geolocator.checkPermission();
      if (permission == LocationPermission.denied) {
        permission = await Geolocator.requestPermission();
        if (permission == LocationPermission.denied) {
          setState(() {
            _isAutoTracking = false;
            _gpsStatusMessage = '⚠️ ブラウザの位置情報許可をONにしてください';
          });
          return;
        }
      }

      await _fetchAndUploadCurrentLocation(studentId, studentName);

      _positionStreamSub = Geolocator.getPositionStream(
        locationSettings: const LocationSettings(
          accuracy: LocationAccuracy.high,
          distanceFilter: 5,
        ),
      ).listen((Position pos) {
        _uploadPositionToFirebase(studentId, studentName, pos);
      });

      _periodicGpsTimer = Timer.periodic(const Duration(seconds: 15), (_) {
        _fetchAndUploadCurrentLocation(studentId, studentName);
      });

      _remoteRequestSub = _db.collection('students').doc(studentId).snapshots().listen((docSnap) {
        if (!docSnap.exists) return;
        final data = docSnap.data() as Map<String, dynamic>;
        if (data['requestLocationUpdate'] == true) {
          _db.collection('students').doc(studentId).update({'requestLocationUpdate': false});
          _fetchAndUploadCurrentLocation(studentId, studentName, isRemoteRequested: true);
        }
      });
    } catch (e) {
      setState(() {
        _gpsStatusMessage = 'GPS自動発信エラー: 位置情報を許可してください';
      });
    }
  }

  void _stopAutoGpsTracking() {
    _positionStreamSub?.cancel();
    _remoteRequestSub?.cancel();
    _periodicGpsTimer?.cancel();
    _isAutoTracking = false;
  }

  Future<void> _fetchAndUploadCurrentLocation(String studentId, String studentName, {bool isRemoteRequested = false}) async {
    try {
      final pos = await Geolocator.getCurrentPosition(desiredAccuracy: LocationAccuracy.high);
      await _uploadPositionToFirebase(studentId, studentName, pos, isRemoteRequested: isRemoteRequested);
    } catch (e) {
      debugPrint('自動GPS取得失敗: $e');
    }
  }

  Future<void> _uploadPositionToFirebase(
    String studentId,
    String studentName,
    Position pos, {
    bool isRemoteRequested = false,
  }) async {
    final docSnap = await _db.collection('students').doc(studentId).get();
    final currentData = docSnap.data() ?? {};
    final double schoolLat = (currentData['schoolLat'] as num?)?.toDouble() ?? _schoolLat;
    final double schoolLng = (currentData['schoolLng'] as num?)?.toDouble() ?? _schoolLng;
    final String prevGpsStatus = currentData['gpsStatus'] ?? '';
    final String currentStatus = currentData['status'] ?? '未提出';
    final bool isSos = currentData['isSosActive'] == true;

    final double distance = Geolocator.distanceBetween(
      pos.latitude,
      pos.longitude,
      schoolLat,
      schoolLng,
    );

    final bool isArrived = distance <= 150;
    String newGpsStatus;
    if (isSos) {
      newGpsStatus = '🚨 SOS緊急発信中！';
    } else if (currentStatus == '返却済') {
      newGpsStatus = '下校中（学校から ${distance.toInt()}m）';
    } else {
      newGpsStatus = isArrived ? '学校到着済' : '登校中（学校まで ${distance.toInt()}m）';
    }
    final String timeStr = _getCurrentTimeStr();
    final String todayStr = _getTodayDateStr();

    await _db.collection('students').doc(studentId).update({
      'lat': pos.latitude,
      'lng': pos.longitude,
      'distanceToSchool': distance.toInt(),
      'gpsStatus': newGpsStatus,
      'updatedAt': timeStr,
    });

    if (mounted) {
      setState(() {
        _gpsStatusMessage = '🛰️ 自動発信中（最終送信: $timeStr / 学校距離 ${distance.toInt()}m）';
      });
    }

    if ((isArrived && !prevGpsStatus.contains('到着') && currentStatus != '返却済' && !isSos) || isRemoteRequested) {
      await _db.collection('notifications').add({
        'studentId': studentId,
        'studentName': studentName,
        'title': isRemoteRequested
            ? '保護者のリモート測位により現在地を更新'
            : '学校エリア（半径150m以内）に到着しました',
        'subtitle': '緯度:${pos.latitude.toStringAsFixed(4)}, 経度:${pos.longitude.toStringAsFixed(4)} (学校距離${distance.toInt()}m)',
        'time': timeStr,
        'date': todayStr,
        'type': isArrived ? 'school' : 'walk',
        'createdAt': FieldValue.serverTimestamp(),
      });
    }
  }

  Future<void> _parentTriggerLocationCheck(String studentId, String studentName) async {
    final timeStr = _getCurrentTimeStr();
    await _db.collection('students').doc(studentId).update({'requestLocationUpdate': true});

    try {
      LocationPermission permission = await Geolocator.checkPermission();
      if (permission == LocationPermission.denied) {
        permission = await Geolocator.requestPermission();
      }
      if (permission == LocationPermission.always || permission == LocationPermission.whileInUse) {
        final pos = await Geolocator.getCurrentPosition(desiredAccuracy: LocationAccuracy.high);
        await _uploadPositionToFirebase(studentId, studentName, pos, isRemoteRequested: true);
      }
    } catch (_) {}

    if (!mounted) return;
    _showCustomSnackBar('📡 $studentName の最新GPS位置を測位しました！（時間: $timeStr）', const Color(0xFF0F766E));
  }

  Future<void> _updateSchoolLocation(double newLat, double newLng, String schoolName) async {
    _schoolLat = newLat;
    _schoolLng = newLng;
    final snapshot = await _db.collection('students').get();
    for (var doc in snapshot.docs) {
      await doc.reference.update({
        'schoolLat': newLat,
        'schoolLng': newLng,
        'schoolName': schoolName,
      });
    }
    if (!mounted) return;
    _showCustomSnackBar('🏫 学校の位置（$schoolName）を全端末のマップに反映しました！', Colors.indigo);
  }

  Future<void> _setCurrentPlaceAsSchool() async {
    try {
      final pos = await Geolocator.getCurrentPosition(desiredAccuracy: LocationAccuracy.high);
      await _updateSchoolLocation(pos.latitude, pos.longitude, '現在地の中学校');
    } catch (e) {
      _showCustomSnackBar('位置情報の取得を許可してください', Colors.red);
    }
  }

  void _logout() {
    _stopAutoGpsTracking();
    setState(() {
      _currentAppMode = 'none';
    });
  }

  Future<void> _submitPhone(String studentId, String studentName, String scannedCode) async {
    final timeStr = _getCurrentTimeStr();
    final todayStr = _getTodayDateStr();
    await _db.collection('students').doc(studentId).update({
      'status': '提出済',
      'gpsStatus': '学校到着済',
      'updatedAt': timeStr,
    });
    await _db.collection('notifications').add({
      'studentId': studentId,
      'studentName': studentName,
      'title': '教室でスマホを預け入れました',
      'subtitle': 'QRスキャン完了 (コード: $scannedCode)',
      'time': timeStr,
      'date': todayStr,
      'type': 'check',
      'createdAt': FieldValue.serverTimestamp(),
    });
    if (!mounted) return;
    _showCustomSnackBar('✅ 預け入れ完了！先生と保護者に通知しました', Colors.teal.shade700);
  }

  Future<void> _returnPhoneForDismissal(String studentId, String studentName) async {
    final timeStr = _getCurrentTimeStr();
    final todayStr = _getTodayDateStr();
    await _db.collection('students').doc(studentId).update({
      'status': '返却済',
      'gpsStatus': '下校中（学校出発）',
      'updatedAt': timeStr,
    });
    await _db.collection('notifications').add({
      'studentId': studentId,
      'studentName': studentName,
      'title': 'スマホを受け取り、下校を開始しました',
      'subtitle': '放課後チェックアウト完了・下校GPS見守り中',
      'time': timeStr,
      'date': todayStr,
      'type': 'return',
      'createdAt': FieldValue.serverTimestamp(),
    });
    if (!mounted) return;
    _showCustomSnackBar('🎒 スマホ受け取り完了！気をつけて下校してください（保護者に通知しました）', Colors.deepOrange);
  }

  Future<void> _reportNoPhone(String studentId, String studentName) async {
    final timeStr = _getCurrentTimeStr();
    final todayStr = _getTodayDateStr();
    await _db.collection('students').doc(studentId).update({
      'status': '本日持参なし',
      'updatedAt': timeStr,
    });
    await _db.collection('notifications').add({
      'studentId': studentId,
      'studentName': studentName,
      'title': '保護者より「本日持参なし」の連絡',
      'subtitle': '教員用ダッシュボードへ反映済',
      'time': timeStr,
      'date': todayStr,
      'type': 'nophone',
      'createdAt': FieldValue.serverTimestamp(),
    });
    if (!mounted) return;
    _showCustomSnackBar('✉️ 学校へ「本日持参なし」と連絡しました', Colors.green.shade700);
  }

  Future<void> _changeStudentStatus(String docId, String newStatus) async {
    final Map<String, dynamic> updates = {
      'status': newStatus,
      'updatedAt': _getCurrentTimeStr(),
    };
    if (newStatus == '返却済') {
      updates['gpsStatus'] = '下校中（学校出発）';
    }
    await _db.collection('students').doc(docId).update(updates);
  }

  Future<void> _returnAllSubmittedPhones() async {
    final timeStr = _getCurrentTimeStr();
    final snapshot = await _db.collection('students').get();
    int count = 0;
    for (var doc in snapshot.docs) {
      final data = doc.data();
      if (data['status'] == '提出済') {
        await doc.reference.update({
          'status': '返却済',
          'gpsStatus': '下校中（学校出発）',
          'updatedAt': timeStr,
        });
        count++;
      }
    }
    if (!mounted) return;
    _showCustomSnackBar('🎒 提出済だった $count名 全員を「返却済（下校中）」にしました！', Colors.deepOrange);
  }

  Future<void> _addOrUpdateStudent(String number, String name) async {
    final docRef = _db.collection('students').doc(number);
    final docSnap = await docRef.get();
    if (docSnap.exists) {
      await docRef.update({'name': name});
      if (!mounted) return;
      _showCustomSnackBar('✏️ $number番「$name」さんの名前を更新しました', Colors.indigo);
    } else {
      await docRef.set({
        'number': number,
        'name': name,
        'status': '未提出',
        'gpsStatus': '登校中（自宅エリア出発済）',
        'updatedAt': _getCurrentTimeStr(),
        'lat': _schoolLat + 0.001,
        'lng': _schoolLng - 0.001,
        'schoolLat': _schoolLat,
        'schoolLng': _schoolLng,
        'isSosActive': false,
      });
      if (!mounted) return;
      _showCustomSnackBar('➕ $number番「$name」さんを名簿に追加しました！', Colors.teal);
    }
  }

  Future<void> _deleteStudent(String number, String name) async {
    await _db.collection('students').doc(number).delete();
    if (!mounted) return;
    _showCustomSnackBar('🗑️ $number番「$name」さんを名簿から削除しました', Colors.red.shade700);
  }

  void _showCustomSnackBar(String message, Color bgColor) {
    ScaffoldMessenger.of(context).showSnackBar(
      SnackBar(
        content: Text(message, style: const TextStyle(fontWeight: FontWeight.bold)),
        backgroundColor: bgColor,
        behavior: SnackBarBehavior.floating,
        shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(12)),
        margin: const EdgeInsets.all(16),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final todayStr = _getTodayDateStr();

    return StreamBuilder<QuerySnapshot>(
      stream: _db.collection('students').snapshots(),
      builder: (context, studentSnapshot) {
        if (studentSnapshot.hasError) {
          return Scaffold(body: Center(child: Text('通信エラー: ${studentSnapshot.error}')));
        }
        if (!studentSnapshot.hasData || studentSnapshot.data!.docs.isEmpty) {
          return const Scaffold(body: Center(child: CircularProgressIndicator()));
        }

        final docs = studentSnapshot.data!.docs;
        final students = docs.map((d) => d.data() as Map<String, dynamic>).toList();
        students.sort((a, b) {
          final int numA = int.tryParse(a['number'].toString()) ?? 999;
          final int numB = int.tryParse(b['number'].toString()) ?? 999;
          return numA.compareTo(numB);
        });

        final currentStudent = students.firstWhere(
          (s) => s['number'].toString() == _loggedInStudentId,
          orElse: () => students.first,
        );
        final currentName = currentStudent['name'] ?? '青木 太郎';

        Widget activeScreen;
        if (_currentAppMode == 'student') {
          activeScreen = StudentHomeScreen(
            student: currentStudent,
            isAutoTracking: _isAutoTracking,
            gpsStatusMessage: _gpsStatusMessage,
            onQrScanned: (code) => _submitPhone(_loggedInStudentId, currentName, code),
            onReturnPhone: () => _returnPhoneForDismissal(_loggedInStudentId, currentName),
            onSendSos: () => _sendSosAlert(_loggedInStudentId, currentName),
            onResolveSos: () => _resolveSosAlert(_loggedInStudentId, currentName, '生徒本人'),
            onLogout: _logout,
          );
        } else if (_currentAppMode == 'parent') {
          activeScreen = ParentHomeScreen(
            student: currentStudent,
            todayDateStr: todayStr,
            db: _db,
            onReportNoPhone: () => _reportNoPhone(_loggedInStudentId, currentName),
            onTriggerRemoteGps: () => _parentTriggerLocationCheck(_loggedInStudentId, currentName),
            onResolveSos: () => _resolveSosAlert(_loggedInStudentId, currentName, '保護者'),
            onSetHereAsSchool: _setCurrentPlaceAsSchool,
            onLogout: _logout,
          );
        } else if (_currentAppMode == 'teacher') {
          activeScreen = TeacherHomeScreen(
            students: students,
            todayDateStr: todayStr,
            onStatusChanged: _changeStudentStatus,
            onForceDailyReset: () => _checkAndPerformAutoDailyReset(forceReset: true),
            onReturnAllSubmitted: _returnAllSubmittedPhones,
            onAddOrUpdateStudent: _addOrUpdateStudent,
            onDeleteStudent: _deleteStudent,
            onUpdateSchoolLocation: _updateSchoolLocation,
            onSetCurrentAsSchool: _setCurrentPlaceAsSchool,
            onResolveSos: (docId, name) => _resolveSosAlert(docId, name, '担任教員'),
            onLogout: _logout,
          );
        } else {
          activeScreen = AppLauncherPortalScreen(
            students: students,
            onLoginStudent: (studentId, studentName) {
              setState(() {
                _loggedInStudentId = studentId;
                _currentAppMode = 'student';
              });
              _startAutoGpsTracking(studentId, studentName);
            },
            onLoginParent: (studentId) {
              setState(() {
                _loggedInStudentId = studentId;
                _currentAppMode = 'parent';
              });
            },
            onLoginTeacher: () {
              setState(() {
                _currentAppMode = 'teacher';
              });
            },
          );
        }

        return Scaffold(
          body: Center(
            child: ConstrainedBox(
              constraints: const BoxConstraints(maxWidth: 520),
              child: Container(
                decoration: BoxDecoration(
                  color: const Color(0xFFF4F7FB),
                  boxShadow: [BoxShadow(color: Colors.black.withOpacity(0.08), blurRadius: 20)],
                ),
                child: activeScreen,
              ),
            ),
          ),
        );
      },
    );
  }
}

class AppLauncherPortalScreen extends StatelessWidget {
  final List<Map<String, dynamic>> students;
  final Function(String, String) onLoginStudent;
  final Function(String) onLoginParent;
  final VoidCallback onLoginTeacher;

  const AppLauncherPortalScreen({
    super.key,
    required this.students,
    required this.onLoginStudent,
    required this.onLoginParent,
    required this.onLoginTeacher,
  });

  void _showStudentSelectDialog(BuildContext context, bool isParent) {
    String selectedId = students.first['number'].toString();

    showDialog(
      context: context,
      builder: (ctx) => StatefulBuilder(
        builder: (context, setDialogState) => AlertDialog(
          shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(24)),
          title: Row(
            children: [
              Icon(
                isParent ? Icons.family_restroom : Icons.face,
                color: isParent ? const Color(0xFF0F766E) : const Color(0xFF1D4ED8),
              ),
              const SizedBox(width: 8),
              Text(
                isParent ? '保護者アプリ ログイン' : '生徒アプリ ログイン',
                style: const TextStyle(fontSize: 18, fontWeight: FontWeight.bold),
              ),
            ],
          ),
          content: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text(
                isParent ? 'お子様の氏名を選択してログインしてください。' : 'あなたの出席番号と氏名を選択してください。\n（起動すると自動でGPS見守りがONになります）',
                style: const TextStyle(fontSize: 13, color: Colors.black54),
              ),
              const SizedBox(height: 16),
              Container(
                padding: const EdgeInsets.symmetric(horizontal: 14),
                decoration: BoxDecoration(
                  color: Colors.grey.shade100,
                  borderRadius: BorderRadius.circular(14),
                  border: Border.all(color: Colors.grey.shade300),
                ),
                child: DropdownButtonHideUnderline(
                  child: DropdownButton<String>(
                    isExpanded: true,
                    value: selectedId,
                    items: students.map((s) {
                      return DropdownMenuItem<String>(
                        value: s['number'].toString(),
                        child: Text(
                          '${s['number']}番  ${s['name']}',
                          style: const TextStyle(fontWeight: FontWeight.bold),
                        ),
                      );
                    }).toList(),
                    onChanged: (val) {
                      if (val != null) setDialogState(() => selectedId = val);
                    },
                  ),
                ),
              ),
            ],
          ),
          actions: [
            TextButton(onPressed: () => Navigator.pop(ctx), child: const Text('キャンセル')),
            ElevatedButton(
              onPressed: () {
                final st = students.firstWhere((s) => s['number'].toString() == selectedId);
                final stName = st['name'] ?? '';
                Navigator.pop(ctx);
                if (isParent) {
                  onLoginParent(selectedId);
                } else {
                  onLoginStudent(selectedId, stName);
                }
              },
              style: ElevatedButton.styleFrom(
                backgroundColor: isParent ? const Color(0xFF0F766E) : const Color(0xFF1D4ED8),
                foregroundColor: Colors.white,
                shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(12)),
              ),
              child: const Text('専用アプリを起動', style: TextStyle(fontWeight: FontWeight.bold)),
            ),
          ],
        ),
      ),
    );
  }

  void _showTeacherPinDialog(BuildContext context) {
    final TextEditingController pinController = TextEditingController();
    String? errorText;

    showDialog(
      context: context,
      builder: (ctx) => StatefulBuilder(
        builder: (context, setDialogState) => AlertDialog(
          shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(24)),
          title: const Row(
            children: [
              Icon(Icons.lock_person_rounded, color: Color(0xFF5B21B6)),
              SizedBox(width: 8),
              Text('教員用システム 認証', style: TextStyle(fontSize: 18, fontWeight: FontWeight.bold)),
            ],
          ),
          content: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              const Text(
                '生徒による誤操作を防ぐため、教員用の暗証番号を入力してください。\n（初期設定は「1234」です）',
                style: TextStyle(fontSize: 13, color: Colors.black54),
              ),
              const SizedBox(height: 16),
              TextField(
                controller: pinController,
                obscureText: true,
                keyboardType: TextInputType.number,
                maxLength: 4,
                decoration: InputDecoration(
                  labelText: '教員用暗証番号 (4桁)',
                  hintText: '1234',
                  errorText: errorText,
                  border: OutlineInputBorder(borderRadius: BorderRadius.circular(14)),
                  prefixIcon: const Icon(Icons.key),
                ),
              ),
            ],
          ),
          actions: [
            TextButton(onPressed: () => Navigator.pop(ctx), child: const Text('キャンセル')),
            ElevatedButton(
              onPressed: () {
                if (pinController.text == '1234') {
                  Navigator.pop(ctx);
                  onLoginTeacher();
                } else {
                  setDialogState(() => errorText = '暗証番号が違います（1234を入力してください）');
                }
              },
              style: ElevatedButton.styleFrom(
                backgroundColor: const Color(0xFF5B21B6),
                foregroundColor: Colors.white,
                shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(12)),
              ),
              child: const Text('管理画面へ入る', style: TextStyle(fontWeight: FontWeight.bold)),
            ),
          ],
        ),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final sosCount = students.where((s) => s['isSosActive'] == true).length;

    return Scaffold(
      backgroundColor: const Color(0xFFF4F7FB),
      body: SafeArea(
        child: SingleChildScrollView(
          padding: const EdgeInsets.all(24.0),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              if (sosCount > 0) ...[
                Container(
                  padding: const EdgeInsets.all(14),
                  margin: const EdgeInsets.only(bottom: 16),
                  decoration: BoxDecoration(
                    color: Colors.red.shade700,
                    borderRadius: BorderRadius.circular(16),
                  ),
                  child: Row(
                    children: [
                      const Icon(Icons.warning_amber_rounded, color: Colors.white, size: 28),
                      const SizedBox(width: 10),
                      Expanded(
                        child: Text(
                          '🚨 現在 $sosCount名 の生徒がSOSを発信中です！保護者・教員アプリで確認してください！',
                          style: const TextStyle(color: Colors.white, fontWeight: FontWeight.bold, fontSize: 13),
                        ),
                      ),
                    ],
                  ),
                ),
              ],
              const SizedBox(height: 12),
              Center(
                child: Container(
                  padding: const EdgeInsets.all(20),
                  decoration: BoxDecoration(
                    gradient: const LinearGradient(colors: [Color(0xFF1E40AF), Color(0xFF3B82F6)]),
                    shape: BoxShape.circle,
                    boxShadow: [
                      BoxShadow(color: Colors.blue.withOpacity(0.3), blurRadius: 20, offset: const Offset(0, 8)),
                    ],
                  ),
                  child: const Icon(Icons.phonelink_lock_rounded, size: 48, color: Colors.white),
                ),
              ),
              const SizedBox(height: 20),
              const Text(
                'スマート登下校＆スマホ管理',
                textAlign: TextAlign.center,
                style: TextStyle(fontSize: 24, fontWeight: FontWeight.w900, color: Color(0xFF1E293B)),
              ),
              const SizedBox(height: 8),
              const Text(
                'ご利用になる専用アプリを選択してください。\n緊急SOS通報・GPS見守り・毎朝自動リセット搭載。',
                textAlign: TextAlign.center,
                style: TextStyle(fontSize: 13, color: Colors.black54, height: 1.5),
              ),
              const SizedBox(height: 30),
              _buildAppSelectCard(
                title: '生徒用アプリ',
                subtitle: 'GPS自動発信・QR預け入れ・緊急SOS通報ボタン',
                icon: Icons.face_rounded,
                gradientColors: const [Color(0xFF1E40AF), Color(0xFF3B82F6)],
                badgeText: 'SOS搭載',
                onTap: () => _showStudentSelectDialog(context, false),
              ),
              const SizedBox(height: 16),
              _buildAppSelectCard(
                title: '保護者用アプリ',
                subtitle: 'リアルタイム地図・SOS緊急警報受信・本日の通知',
                icon: Icons.family_restroom_rounded,
                gradientColors: const [Color(0xFF0F766E), Color(0xFF14B8A6)],
                badgeText: '地図搭載',
                onTap: () => _showStudentSelectDialog(context, true),
              ),
              const SizedBox(height: 16),
              _buildAppSelectCard(
                title: '教員用 管理システム',
                subtitle: 'SOS即時警報・毎朝自動リセット・名簿＆学校位置管理',
                icon: Icons.admin_panel_settings_rounded,
                gradientColors: const [Color(0xFF4C1D95), Color(0xFF7C3AED)],
                badgeText: '要暗証番号',
                onTap: () => _showTeacherPinDialog(context),
              ),
            ],
          ),
        ),
      ),
    );
  }

  Widget _buildAppSelectCard({
    required String title,
    required String subtitle,
    required IconData icon,
    required List<Color> gradientColors,
    String? badgeText,
    required VoidCallback onTap,
  }) {
    return InkWell(
      onTap: onTap,
      borderRadius: BorderRadius.circular(24),
      child: Container(
        padding: const EdgeInsets.all(20),
        decoration: BoxDecoration(
          color: Colors.white,
          borderRadius: BorderRadius.circular(24),
          boxShadow: [
            BoxShadow(color: gradientColors.first.withOpacity(0.08), blurRadius: 16, offset: const Offset(0, 6)),
          ],
          border: Border.all(color: gradientColors.first.withOpacity(0.15), width: 1.5),
        ),
        child: Row(
          children: [
            Container(
              padding: const EdgeInsets.all(16),
              decoration: BoxDecoration(
                gradient: LinearGradient(colors: gradientColors),
                borderRadius: BorderRadius.circular(18),
              ),
              child: Icon(icon, color: Colors.white, size: 32),
            ),
            const SizedBox(width: 16),
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Row(
                    children: [
                      Text(title, style: const TextStyle(fontSize: 18, fontWeight: FontWeight.bold)),
                      if (badgeText != null) ...[
                        const SizedBox(width: 8),
                        Container(
                          padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 2),
                          decoration: BoxDecoration(
                            color: gradientColors.first.withOpacity(0.1),
                            borderRadius: BorderRadius.circular(8),
                          ),
                          child: Text(
                            badgeText,
                            style: TextStyle(fontSize: 10, fontWeight: FontWeight.bold, color: gradientColors.first),
                          ),
                        ),
                      ],
                    ],
                  ),
                  const SizedBox(height: 4),
                  Text(subtitle, style: const TextStyle(fontSize: 12, color: Colors.black54)),
                ],
              ),
            ),
            Icon(Icons.arrow_forward_ios_rounded, size: 18, color: Colors.grey.shade400),
          ],
        ),
      ),
    );
  }
}

class StudentHomeScreen extends StatelessWidget {
  final Map<String, dynamic> student;
  final bool isAutoTracking;
  final String gpsStatusMessage;
  final Function(String) onQrScanned;
  final VoidCallback onReturnPhone;
  final VoidCallback onSendSos;
  final VoidCallback onResolveSos;
  final VoidCallback onLogout;

  const StudentHomeScreen({
    super.key,
    required this.student,
    required this.isAutoTracking,
    required this.gpsStatusMessage,
    required this.onQrScanned,
    required this.onReturnPhone,
    required this.onSendSos,
    required this.onResolveSos,
    required this.onLogout,
  });

  void _openRealScannerScreen(BuildContext context, {bool isReturning = false}) async {
    final String? scannedCode = await Navigator.push<String>(
      context,
      MaterialPageRoute(builder: (context) => RealQrScannerScreen(isReturning: isReturning)),
    );
    if (scannedCode != null && scannedCode.isNotEmpty) {
      if (isReturning) {
        onReturnPhone();
      } else {
        onQrScanned(scannedCode);
      }
    }
  }

  void _confirmSosDialog(BuildContext context) {
    showDialog(
      context: context,
      builder: (ctx) => AlertDialog(
        shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(24)),
        backgroundColor: Colors.red.shade50,
        title: Row(
          children: [
            Icon(Icons.sos_rounded, color: Colors.red.shade700, size: 32),
            const SizedBox(width: 8),
            Text('緊急SOSを発信しますか？', style: TextStyle(color: Colors.red.shade900, fontWeight: FontWeight.bold, fontSize: 18)),
          ],
        ),
        content: const Text(
          '今いる場所の位置情報（GPS）と一緒に、保護者と学校の先生へ緊急SOS通知を送ります。\n危険を感じた時や助けが必要な時に押してください。',
          style: TextStyle(fontSize: 13, color: Colors.black87, height: 1.5),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(ctx),
            child: const Text('キャンセル', style: TextStyle(color: Colors.black54)),
          ),
          ElevatedButton.icon(
            onPressed: () {
              Navigator.pop(ctx);
              onSendSos();
            },
            icon: const Icon(Icons.notifications_active_rounded),
            label: const Text('今すぐSOSを発信する！', style: TextStyle(fontWeight: FontWeight.bold)),
            style: ElevatedButton.styleFrom(
              backgroundColor: Colors.red.shade700,
              foregroundColor: Colors.white,
              padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 12),
              shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(12)),
            ),
          ),
        ],
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final String status = student['status'] ?? '未提出';
    final String gpsStatus = student['gpsStatus'] ?? '';
    final bool isArrived = gpsStatus.contains('到着') || status == '提出済';
    final bool isDismissed = status == '返却済';
    final bool isSosActive = student['isSosActive'] == true;
    final String sosTime = student['sosTime'] ?? '';

    Color statusColor;
    Color statusBgColor;
    IconData statusIcon;
    String statusSubText;

    if (status == '提出済') {
      statusColor = const Color(0xFF059669);
      statusBgColor = const Color(0xFFECFDF5);
      statusIcon = Icons.verified_rounded;
      statusSubText = '学校で預かり中です。下校時に受け取りボタンを押してください';
    } else if (status == '返却済') {
      statusColor = const Color(0xFF2563EB);
      statusBgColor = const Color(0xFFEFF6FF);
      statusIcon = Icons.directions_walk_rounded;
      statusSubText = 'スマホを受け取りました！気をつけて下校してください🎒';
    } else if (status == '本日持参なし') {
      statusColor = const Color(0xFF4B5563);
      statusBgColor = const Color(0xFFF3F4F6);
      statusIcon = Icons.phonelink_erase_rounded;
      statusSubText = '保護者より「持参なし」の連絡済です';
    } else {
      statusColor = const Color(0xFFD97706);
      statusBgColor = const Color(0xFFFFFBEB);
      statusIcon = Icons.error_outline_rounded;
      statusSubText = '教室に着いたらQRコードを読み取って預けてください';
    }

    return Column(
      children: [
        Container(
          padding: const EdgeInsets.fromLTRB(20, 20, 20, 24),
          decoration: BoxDecoration(
            gradient: LinearGradient(
              colors: isSosActive
                  ? [Colors.red.shade900, Colors.red.shade600]
                  : [const Color(0xFF1E40AF), const Color(0xFF3B82F6)],
              begin: Alignment.topLeft,
              end: Alignment.bottomRight,
            ),
            borderRadius: const BorderRadius.only(
              bottomLeft: Radius.circular(28),
              bottomRight: Radius.circular(28),
            ),
          ),
          child: SafeArea(
            bottom: false,
            child: Row(
              children: [
                CircleAvatar(
                  radius: 24,
                  backgroundColor: Colors.white.withOpacity(0.2),
                  child: Icon(isSosActive ? Icons.sos_rounded : Icons.person, color: Colors.white, size: 28),
                ),
                const SizedBox(width: 12),
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(
                        isSosActive ? '🚨 緊急SOS発信中 ($sosTime〜)' : '2年1組 生徒専用アプリ',
                        style: const TextStyle(color: Colors.white70, fontSize: 12, fontWeight: FontWeight.bold),
                      ),
                      Text(
                        '${student['number']}番  ${student['name']}',
                        style: const TextStyle(color: Colors.white, fontSize: 20, fontWeight: FontWeight.bold),
                      ),
                    ],
                  ),
                ),
                TextButton.icon(
                  onPressed: onLogout,
                  icon: const Icon(Icons.logout_rounded, color: Colors.white, size: 16),
                  label: const Text('切替', style: TextStyle(color: Colors.white, fontSize: 12)),
                  style: TextButton.styleFrom(
                    backgroundColor: Colors.white.withOpacity(0.15),
                    shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(20)),
                  ),
                ),
              ],
            ),
          ),
        ),
        Expanded(
          child: SingleChildScrollView(
            padding: const EdgeInsets.all(20),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                if (isSosActive) ...[
                  Container(
                    padding: const EdgeInsets.all(18),
                    margin: const EdgeInsets.only(bottom: 18),
                    decoration: BoxDecoration(
                      color: Colors.red.shade700,
                      borderRadius: BorderRadius.circular(20),
                      boxShadow: [
                        BoxShadow(color: Colors.red.withOpacity(0.4), blurRadius: 16, offset: const Offset(0, 6)),
                      ],
                    ),
                    child: Column(
                      children: [
                        const Row(
                          mainAxisAlignment: MainAxisAlignment.center,
                          children: [
                            Icon(Icons.warning_amber_rounded, color: Colors.white, size: 28),
                            SizedBox(width: 8),
                            Text('🚨 緊急SOSを発信中！', style: TextStyle(color: Colors.white, fontSize: 20, fontWeight: FontWeight.bold)),
                          ],
                        ),
                        const SizedBox(height: 8),
                        const Text(
                          '保護者と先生に現在地とSOSを通報しました。\n近くの安全な場所（コンビニ・交番・家など）へ移動してください。',
                          style: TextStyle(color: Colors.white, fontSize: 12),
                          textAlign: TextAlign.center,
                        ),
                        const SizedBox(height: 14),
                        SizedBox(
                          width: double.infinity,
                          child: ElevatedButton.icon(
                            onPressed: onResolveSos,
                            icon: const Icon(Icons.check_circle_outline),
                            label: const Text('安全が確認できた（SOSを解除する）', style: TextStyle(fontWeight: FontWeight.bold)),
                            style: ElevatedButton.styleFrom(
                              backgroundColor: Colors.white,
                              foregroundColor: Colors.red.shade800,
                              padding: const EdgeInsets.symmetric(vertical: 12),
                              shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(12)),
                            ),
                          ),
                        ),
                      ],
                    ),
                  ),
                ] else ...[
                  Container(
                    margin: const EdgeInsets.only(bottom: 18),
                    decoration: BoxDecoration(
                      borderRadius: BorderRadius.circular(20),
                      gradient: LinearGradient(colors: [Colors.red.shade600, Colors.red.shade800]),
                      boxShadow: [
                        BoxShadow(color: Colors.red.withOpacity(0.35), blurRadius: 14, offset: const Offset(0, 5)),
                      ],
                    ),
                    child: ElevatedButton.icon(
                      onPressed: () => _confirmSosDialog(context),
                      icon: const Icon(Icons.sos_rounded, size: 32),
                      label: const Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Text('緊急SOSを発信する', style: TextStyle(fontSize: 17, fontWeight: FontWeight.w900)),
                          Text('危険を感じたらここを押す（保護者と先生へ即時通報）', style: TextStyle(fontSize: 11, color: Colors.white70)),
                        ],
                      ),
                      style: ElevatedButton.styleFrom(
                        padding: const EdgeInsets.symmetric(vertical: 16, horizontal: 20),
                        backgroundColor: Colors.transparent,
                        shadowColor: Colors.transparent,
                        foregroundColor: Colors.white,
                        shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(20)),
                      ),
                    ),
                  ),
                ],
                Container(
                  padding: const EdgeInsets.all(20),
                  decoration: BoxDecoration(
                    color: Colors.white,
                    borderRadius: BorderRadius.circular(24),
                    border: Border.all(color: statusColor.withOpacity(0.3), width: 2),
                    boxShadow: [
                      BoxShadow(color: statusColor.withOpacity(0.08), blurRadius: 16, offset: const Offset(0, 6)),
                    ],
                  ),
                  child: Column(
                    children: [
                      Container(
                        padding: const EdgeInsets.all(12),
                        decoration: BoxDecoration(color: statusBgColor, shape: BoxShape.circle),
                        child: Icon(statusIcon, size: 36, color: statusColor),
                      ),
                      const SizedBox(height: 10),
                      const Text('本日のスマホ管理ステータス', style: TextStyle(fontSize: 12, color: Colors.grey)),
                      const SizedBox(height: 2),
                      Text(
                        status,
                        style: TextStyle(fontSize: 28, fontWeight: FontWeight.w900, color: statusColor),
                      ),
                      const SizedBox(height: 6),
                      Text(
                        statusSubText,
                        style: TextStyle(fontSize: 12, color: Colors.grey.shade700, fontWeight: FontWeight.w500),
                        textAlign: TextAlign.center,
                      ),
                    ],
                  ),
                ),
                const SizedBox(height: 16),
                Container(
                  padding: const EdgeInsets.all(18),
                  decoration: BoxDecoration(
                    color: Colors.white,
                    borderRadius: BorderRadius.circular(24),
                    boxShadow: [
                      BoxShadow(color: Colors.black.withOpacity(0.04), blurRadius: 12, offset: const Offset(0, 4)),
                    ],
                  ),
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Row(
                        children: [
                          Icon(Icons.radar_rounded, color: Colors.blue.shade600, size: 22),
                          const SizedBox(width: 8),
                          const Text('自動GPS見守りセンサー', style: TextStyle(fontWeight: FontWeight.bold, fontSize: 15)),
                          const Spacer(),
                          Container(
                            padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 4),
                            decoration: BoxDecoration(color: Colors.green.shade50, borderRadius: BorderRadius.circular(12)),
                            child: Row(
                              children: [
                                Icon(Icons.circle, size: 8, color: Colors.green.shade600),
                                const SizedBox(width: 4),
                                Text('自動追跡中', style: TextStyle(fontSize: 11, color: Colors.green.shade800, fontWeight: FontWeight.bold)),
                              ],
                            ),
                          ),
                        ],
                      ),
                      const SizedBox(height: 16),
                      Row(
                        children: [
                          _buildStepNode(Icons.home_rounded, '自宅出発', true),
                          _buildStepLine(true),
                          _buildStepNode(Icons.directions_walk_rounded, '登校', true),
                          _buildStepLine(isArrived || isDismissed),
                          _buildStepNode(Icons.school_rounded, '学校', isArrived || isDismissed),
                          _buildStepLine(isDismissed),
                          _buildStepNode(Icons.backpack_rounded, '下校中', isDismissed),
                        ],
                      ),
                      const SizedBox(height: 14),
                      Container(
                        width: double.infinity,
                        padding: const EdgeInsets.all(12),
                        decoration: BoxDecoration(
                          color: const Color(0xFFF8FAFC),
                          borderRadius: BorderRadius.circular(14),
                          border: Border.all(color: Colors.blue.shade100),
                        ),
                        child: Text(gpsStatusMessage, style: TextStyle(fontSize: 12, fontWeight: FontWeight.bold, color: Colors.blue.shade900)),
                      ),
                    ],
                  ),
                ),
                const SizedBox(height: 20),
                if (status == '提出済') ...[
                  Container(
                    decoration: BoxDecoration(
                      borderRadius: BorderRadius.circular(20),
                      gradient: const LinearGradient(colors: [Color(0xFFEA580C), Color(0xFFD97706)]),
                      boxShadow: [
                        BoxShadow(color: const Color(0xFFEA580C).withOpacity(0.35), blurRadius: 16, offset: const Offset(0, 6)),
                      ],
                    ),
                    child: ElevatedButton.icon(
                      onPressed: () => _openRealScannerScreen(context, isReturning: true),
                      icon: const Icon(Icons.backpack_rounded, size: 28),
                      label: const Text('【下校時】スマホを受け取って下校する', style: TextStyle(fontSize: 16, fontWeight: FontWeight.bold)),
                      style: ElevatedButton.styleFrom(
                        padding: const EdgeInsets.symmetric(vertical: 18),
                        backgroundColor: Colors.transparent,
                        shadowColor: Colors.transparent,
                        foregroundColor: Colors.white,
                        shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(20)),
                      ),
                    ),
                  ),
                ] else ...[
                  Container(
                    decoration: BoxDecoration(
                      borderRadius: BorderRadius.circular(20),
                      gradient: const LinearGradient(colors: [Color(0xFF2563EB), Color(0xFF1D4ED8)]),
                      boxShadow: [
                        BoxShadow(color: const Color(0xFF2563EB).withOpacity(0.35), blurRadius: 16, offset: const Offset(0, 6)),
                      ],
                    ),
                    child: ElevatedButton.icon(
                      onPressed: () => _openRealScannerScreen(context, isReturning: false),
                      icon: const Icon(Icons.camera_alt_rounded, size: 28),
                      label: const Text('【登校時】カメラで教室QRを読んで預ける', style: TextStyle(fontSize: 16, fontWeight: FontWeight.bold)),
                      style: ElevatedButton.styleFrom(
                        padding: const EdgeInsets.symmetric(vertical: 18),
                        backgroundColor: Colors.transparent,
                        shadowColor: Colors.transparent,
                        foregroundColor: Colors.white,
                        shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(20)),
                      ),
                    ),
                  ),
                ],
              ],
            ),
          ),
        ),
      ],
    );
  }

  Widget _buildStepNode(IconData icon, String label, bool isActive) {
    return Column(
      children: [
        Container(
          padding: const EdgeInsets.all(9),
          decoration: BoxDecoration(
            color: isActive ? const Color(0xFF2563EB) : Colors.grey.shade200,
            shape: BoxShape.circle,
          ),
          child: Icon(icon, color: isActive ? Colors.white : Colors.grey.shade400, size: 20),
        ),
        const SizedBox(height: 6),
        Text(
          label,
          style: TextStyle(
            fontSize: 11,
            fontWeight: isActive ? FontWeight.bold : FontWeight.normal,
            color: isActive ? Colors.black87 : Colors.grey,
          ),
        ),
      ],
    );
  }

  Widget _buildStepLine(bool isActive) {
    return Expanded(
      child: Container(
        height: 4,
        margin: const EdgeInsets.only(bottom: 18, left: 2, right: 2),
        decoration: BoxDecoration(
          color: isActive ? const Color(0xFF2563EB) : Colors.grey.shade200,
          borderRadius: BorderRadius.circular(2),
        ),
      ),
    );
  }
}

class RealQrScannerScreen extends StatefulWidget {
  final bool isReturning;
  const RealQrScannerScreen({super.key, this.isReturning = false});

  @override
  State<RealQrScannerScreen> createState() => _RealQrScannerScreenState();
}

class _RealQrScannerScreenState extends State<RealQrScannerScreen> {
  final MobileScannerController _controller = MobileScannerController();
  bool _isScanned = false;

  @override
  void dispose() {
    _controller.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      backgroundColor: const Color(0xFF0F172A),
      appBar: AppBar(
        title: Text(
          widget.isReturning ? '下校時：返却QRスキャン' : '登校時：預け入れQRスキャン',
          style: const TextStyle(fontWeight: FontWeight.bold),
        ),
        backgroundColor: Colors.transparent,
        foregroundColor: Colors.white,
        elevation: 0,
      ),
      body: Center(
        child: SingleChildScrollView(
          padding: const EdgeInsets.all(20),
          child: Column(
            mainAxisAlignment: MainAxisAlignment.center,
            children: [
              Container(
                padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 8),
                decoration: BoxDecoration(
                  color: Colors.white.withOpacity(0.1),
                  borderRadius: BorderRadius.circular(20),
                ),
                child: Text(
                  widget.isReturning
                      ? '🎒 保管ボックスのQRを読むか、下のボタンで返却を完了します'
                      : '📷 カメラに教室のQRコードをかざすと自動で読み取ります',
                  style: const TextStyle(color: Colors.white, fontSize: 13),
                ),
              ),
              const SizedBox(height: 24),
              Container(
                width: 280,
                height: 280,
                decoration: BoxDecoration(
                  border: Border.all(
                    color: widget.isReturning ? Colors.orangeAccent : const Color(0xFF38BDF8),
                    width: 4,
                  ),
                  borderRadius: BorderRadius.circular(28),
                  boxShadow: [
                    BoxShadow(
                      color: (widget.isReturning ? Colors.orangeAccent : const Color(0xFF38BDF8)).withOpacity(0.25),
                      blurRadius: 30,
                    ),
                  ],
                ),
                child: ClipRRect(
                  borderRadius: BorderRadius.circular(24),
                  child: MobileScanner(
                    controller: _controller,
                    onDetect: (capture) {
                      if (_isScanned) return;
                      final List<Barcode> barcodes = capture.barcodes;
                      for (final barcode in barcodes) {
                        final String? code = barcode.rawValue;
                        if (code != null && code.isNotEmpty) {
                          _isScanned = true;
                          Navigator.pop(context, code);
                          break;
                        }
                      }
                    },
                  ),
                ),
              ),
              const SizedBox(height: 32),
              ElevatedButton.icon(
                onPressed: () {
                  if (_isScanned) return;
                  _isScanned = true;
                  Navigator.pop(context, 'school_phone_app_class_2_1_checkin');
                },
                icon: Icon(widget.isReturning ? Icons.backpack_rounded : Icons.check_circle_rounded),
                label: Text(widget.isReturning ? 'スマホ受け取り（返却済）を完了する' : '手動でQRチェックイン完了にする'),
                style: ElevatedButton.styleFrom(
                  backgroundColor: widget.isReturning ? const Color(0xFFEA580C) : const Color(0xFF10B981),
                  foregroundColor: Colors.white,
                  padding: const EdgeInsets.symmetric(horizontal: 24, vertical: 16),
                  shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(16)),
                  textStyle: const TextStyle(fontSize: 15, fontWeight: FontWeight.bold),
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}

class ParentHomeScreen extends StatefulWidget {
  final Map<String, dynamic> student;
  final String todayDateStr;
  final FirebaseFirestore db;
  final VoidCallback onReportNoPhone;
  final VoidCallback onTriggerRemoteGps;
  final VoidCallback onResolveSos;
  final VoidCallback onSetHereAsSchool;
  final VoidCallback onLogout;

  const ParentHomeScreen({
    super.key,
    required this.student,
    required this.todayDateStr,
    required this.db,
    required this.onReportNoPhone,
    required this.onTriggerRemoteGps,
    required this.onResolveSos,
    required this.onSetHereAsSchool,
    required this.onLogout,
  });

  @override
  State<ParentHomeScreen> createState() => _ParentHomeScreenState();
}

class _ParentHomeScreenState extends State<ParentHomeScreen> {
  final MapController _mapController = MapController();

  @override
  Widget build(BuildContext context) {
    final String status = widget.student['status'] ?? '未提出';
    final String studentName = widget.student['name'] ?? '';
    final String updatedAt = widget.student['updatedAt'] ?? '--:--';
    final String schoolName = widget.student['schoolName'] ?? '中学校';
    final bool isSosActive = widget.student['isSosActive'] == true;
    final String sosTime = widget.student['sosTime'] ?? '';

    final double studentLat = (widget.student['lat'] as num?)?.toDouble() ?? 35.6815;
    final double studentLng = (widget.student['lng'] as num?)?.toDouble() ?? 139.7660;
    final double schoolLat = (widget.student['schoolLat'] as num?)?.toDouble() ?? 35.681236;
    final double schoolLng = (widget.student['schoolLng'] as num?)?.toDouble() ?? 139.767125;

    final LatLng studentPos = LatLng(studentLat, studentLng);
    final LatLng schoolPos = LatLng(schoolLat, schoolLng);

    WidgetsBinding.instance.addPostFrameCallback((_) {
      try {
        _mapController.move(studentPos, _mapController.camera.zoom);
      } catch (_) {}
    });

    return Column(
      children: [
        Container(
          padding: const EdgeInsets.fromLTRB(20, 18, 20, 20),
          decoration: BoxDecoration(
            gradient: LinearGradient(
              colors: isSosActive
                  ? [Colors.red.shade900, Colors.red.shade600]
                  : [const Color(0xFF0F766E), const Color(0xFF14B8A6)],
              begin: Alignment.topLeft,
              end: Alignment.bottomRight,
            ),
            borderRadius: const BorderRadius.only(
              bottomLeft: Radius.circular(28),
              bottomRight: Radius.circular(28),
            ),
          ),
          child: SafeArea(
            bottom: false,
            child: Column(
              children: [
                Row(
                  children: [
                    CircleAvatar(
                      radius: 20,
                      backgroundColor: Colors.white.withOpacity(0.2),
                      child: Icon(isSosActive ? Icons.sos_rounded : Icons.family_restroom, color: Colors.white, size: 24),
                    ),
                    const SizedBox(width: 12),
                    Expanded(
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Text(
                            isSosActive ? '🚨 緊急SOS警報を受信しました！' : '保護者専用 リアルタイムGPS見守り',
                            style: const TextStyle(color: Colors.white70, fontSize: 11, fontWeight: FontWeight.bold),
                          ),
                          Text(
                            '$studentName の保護者様',
                            style: const TextStyle(color: Colors.white, fontSize: 18, fontWeight: FontWeight.bold),
                          ),
                        ],
                      ),
                    ),
                    TextButton.icon(
                      onPressed: widget.onLogout,
                      icon: const Icon(Icons.logout_rounded, color: Colors.white, size: 16),
                      label: const Text('切替', style: TextStyle(color: Colors.white, fontSize: 12)),
                      style: TextButton.styleFrom(
                        backgroundColor: Colors.white.withOpacity(0.15),
                        shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(20)),
                      ),
                    ),
                  ],
                ),
                const SizedBox(height: 12),
                Container(
                  padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 10),
                  decoration: BoxDecoration(
                    color: Colors.white.withOpacity(0.15),
                    borderRadius: BorderRadius.circular(14),
                  ),
                  child: Row(
                    mainAxisAlignment: MainAxisAlignment.spaceBetween,
                    children: [
                      Expanded(
                        child: Row(
                          children: [
                            const Icon(Icons.my_location, color: Colors.white, size: 16),
                            const SizedBox(width: 6),
                            Expanded(
                              child: Text(
                                '${widget.student['gpsStatus'] ?? ''} ($updatedAt更新)',
                                style: const TextStyle(color: Colors.white, fontWeight: FontWeight.bold, fontSize: 12),
                                overflow: TextOverflow.ellipsis,
                              ),
                            ),
                          ],
                        ),
                      ),
                      Container(
                        padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 4),
                        decoration: BoxDecoration(color: Colors.white, borderRadius: BorderRadius.circular(12)),
                        child: Text(
                          'スマホ: $status',
                          style: TextStyle(
                            color: isSosActive ? Colors.red.shade900 : const Color(0xFF0F766E),
                            fontWeight: FontWeight.bold,
                            fontSize: 11,
                          ),
                        ),
                      ),
                    ],
                  ),
                ),
              ],
            ),
          ),
        ),
        Expanded(
          child: SingleChildScrollView(
            padding: const EdgeInsets.all(16),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                if (isSosActive) ...[
                  Container(
                    padding: const EdgeInsets.all(16),
                    margin: const EdgeInsets.only(bottom: 16),
                    decoration: BoxDecoration(
                      color: Colors.red.shade700,
                      borderRadius: BorderRadius.circular(20),
                      boxShadow: [
                        BoxShadow(color: Colors.red.withOpacity(0.4), blurRadius: 16, offset: const Offset(0, 6)),
                      ],
                    ),
                    child: Column(
                      children: [
                        Row(
                          mainAxisAlignment: MainAxisAlignment.center,
                          children: [
                            const Icon(Icons.notifications_active_rounded, color: Colors.white, size: 26),
                            const SizedBox(width: 8),
                            Text(
                              '🚨 $studentName がSOSを発信しました！',
                              style: const TextStyle(color: Colors.white, fontSize: 16, fontWeight: FontWeight.bold),
                            ),
                          ],
                        ),
                        const SizedBox(height: 6),
                        Text(
                          '発信時刻: $sosTime ／ 下の地図でお子様の現在地を至急ご確認ください！\n（学校の先生にも同時に通知されています）',
                          style: const TextStyle(color: Colors.white, fontSize: 12),
                          textAlign: TextAlign.center,
                        ),
                        const SizedBox(height: 12),
                        SizedBox(
                          width: double.infinity,
                          child: ElevatedButton.icon(
                            onPressed: widget.onResolveSos,
                            icon: const Icon(Icons.verified_user_rounded),
                            label: const Text('安全を確認した（SOS警報を解除する）', style: TextStyle(fontWeight: FontWeight.bold)),
                            style: ElevatedButton.styleFrom(
                              backgroundColor: Colors.white,
                              foregroundColor: Colors.red.shade800,
                              padding: const EdgeInsets.symmetric(vertical: 12),
                              shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(12)),
                            ),
                          ),
                        ),
                      ],
                    ),
                  ),
                ],
                Container(
                  decoration: BoxDecoration(
                    color: Colors.white,
                    borderRadius: BorderRadius.circular(24),
                    border: isSosActive ? Border.all(color: Colors.red, width: 3) : null,
                    boxShadow: [
                      BoxShadow(color: Colors.black.withOpacity(0.06), blurRadius: 16, offset: const Offset(0, 6)),
                    ],
                  ),
                  child: Column(
                    children: [
                      Padding(
                        padding: const EdgeInsets.fromLTRB(16, 14, 16, 10),
                        child: Row(
                          children: [
                            Icon(Icons.map_rounded, color: isSosActive ? Colors.red : const Color(0xFF0F766E), size: 20),
                            const SizedBox(width: 6),
                            Text('$studentName の現在地マップ', style: const TextStyle(fontWeight: FontWeight.bold, fontSize: 15)),
                            const Spacer(),
                            ElevatedButton.icon(
                              onPressed: widget.onTriggerRemoteGps,
                              icon: const Icon(Icons.radar_rounded, size: 16),
                              label: const Text('今すぐ現在地を測る', style: TextStyle(fontSize: 12, fontWeight: FontWeight.bold)),
                              style: ElevatedButton.styleFrom(
                                backgroundColor: isSosActive ? Colors.red.shade700 : const Color(0xFF0F766E),
                                foregroundColor: Colors.white,
                                padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 8),
                                shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(12)),
                              ),
                            ),
                          ],
                        ),
                      ),
                      ClipRRect(
                        borderRadius: const BorderRadius.vertical(bottom: Radius.circular(21)),
                        child: SizedBox(
                          height: 250,
                          child: Stack(
                            children: [
                              FlutterMap(
                                mapController: _mapController,
                                options: MapOptions(
                                  initialCenter: studentPos,
                                  initialZoom: 16.0,
                                ),
                                children: [
                                  TileLayer(
                                    urlTemplate: 'https://tile.openstreetmap.org/{z}/{x}/{y}.png',
                                    userAgentPackageName: 'com.example.school_phone_app',
                                  ),
                                  CircleLayer(
                                    circles: [
                                      CircleMarker(
                                        point: schoolPos,
                                        radius: 150,
                                        useRadiusInMeter: true,
                                        color: Colors.blue.withOpacity(0.15),
                                        borderColor: Colors.blue,
                                        borderStrokeWidth: 2,
                                      ),
                                      if (isSosActive)
                                        CircleMarker(
                                          point: studentPos,
                                          radius: 80,
                                          useRadiusInMeter: true,
                                          color: Colors.red.withOpacity(0.28),
                                          borderColor: Colors.red,
                                          borderStrokeWidth: 3,
                                        ),
                                    ],
                                  ),
                                  MarkerLayer(
                                    markers: [
                                      Marker(
                                        point: schoolPos,
                                        width: 110,
                                        height: 65,
                                        child: Column(
                                          children: [
                                            Container(
                                              padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 2),
                                              decoration: BoxDecoration(
                                                color: Colors.indigo.shade800,
                                                borderRadius: BorderRadius.circular(8),
                                              ),
                                              child: Text(
                                                '🏫 $schoolName',
                                                style: const TextStyle(color: Colors.white, fontSize: 10, fontWeight: FontWeight.bold),
                                                overflow: TextOverflow.ellipsis,
                                              ),
                                            ),
                                            Icon(Icons.location_on, color: Colors.indigo.shade800, size: 34),
                                          ],
                                        ),
                                      ),
                                      Marker(
                                        point: studentPos,
                                        width: 130,
                                        height: 75,
                                        child: Column(
                                          children: [
                                            Container(
                                              padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 3),
                                              decoration: BoxDecoration(
                                                color: isSosActive ? Colors.red.shade800 : const Color(0xFFE11D48),
                                                borderRadius: BorderRadius.circular(10),
                                                boxShadow: const [BoxShadow(color: Colors.black26, blurRadius: 4)],
                                              ),
                                              child: Text(
                                                isSosActive ? '🚨 SOS: $studentName' : '👦 $studentName',
                                                style: const TextStyle(color: Colors.white, fontSize: 11, fontWeight: FontWeight.bold),
                                              ),
                                            ),
                                            Icon(
                                              isSosActive ? Icons.sos_rounded : Icons.person_pin_circle_rounded,
                                              color: Colors.red.shade700,
                                              size: 40,
                                            ),
                                          ],
                                        ),
                                      ),
                                    ],
                                  ),
                                ],
                              ),
                              Positioned(
                                right: 10,
                                bottom: 10,
                                child: Column(
                                  children: [
                                    FloatingActionButton.small(
                                      heroTag: 'center_child',
                                      backgroundColor: Colors.white,
                                      tooltip: '子どもの位置を中心に表示',
                                      onPressed: () => _mapController.move(studentPos, 16.5),
                                      child: const Icon(Icons.my_location, color: Color(0xFFE11D48)),
                                    ),
                                    const SizedBox(height: 6),
                                    FloatingActionButton.small(
                                      heroTag: 'center_school',
                                      backgroundColor: Colors.white,
                                      tooltip: '学校の位置を表示',
                                      onPressed: () => _mapController.move(schoolPos, 16.0),
                                      child: const Icon(Icons.school, color: Colors.indigo),
                                    ),
                                  ],
                                ),
                              ),
                            ],
                          ),
                        ),
                      ),
                    ],
                  ),
                ),
                const SizedBox(height: 16),
                Row(
                  children: [
                    const Icon(Icons.history_rounded, size: 20, color: Color(0xFF0F766E)),
                    const SizedBox(width: 6),
                    Text('$studentName の本日 (${widget.todayDateStr}) の履歴', style: const TextStyle(fontSize: 14, fontWeight: FontWeight.bold)),
                    const Spacer(),
                    Container(
                      padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 2),
                      decoration: BoxDecoration(color: Colors.teal.shade50, borderRadius: BorderRadius.circular(8)),
                      child: const Text('毎日0:00自動リセット', style: TextStyle(fontSize: 10, color: Color(0xFF0F766E), fontWeight: FontWeight.bold)),
                    ),
                  ],
                ),
                const SizedBox(height: 10),
                Container(
                  height: 180,
                  padding: const EdgeInsets.all(14),
                  decoration: BoxDecoration(
                    color: Colors.white,
                    borderRadius: BorderRadius.circular(20),
                    boxShadow: [
                      BoxShadow(color: Colors.black.withOpacity(0.04), blurRadius: 12, offset: const Offset(0, 4)),
                    ],
                  ),
                  child: StreamBuilder<QuerySnapshot>(
                    stream: widget.db.collection('notifications').orderBy('createdAt', descending: true).snapshots(),
                    builder: (context, snapshot) {
                      if (!snapshot.hasData) return const Center(child: CircularProgressIndicator());
                      final allNotes = snapshot.data!.docs;

                      final myChildTodayNotes = allNotes.where((doc) {
                        final data = doc.data() as Map<String, dynamic>;
                        final bool isMyChild = data['studentName'] == null || data['studentName'] == studentName;
                        final bool isToday = data['date'] == widget.todayDateStr;
                        return isMyChild && isToday;
                      }).toList();

                      if (myChildTodayNotes.isEmpty) {
                        return Center(
                          child: Text(
                            '本日 (${widget.todayDateStr}) の通知履歴はまだありません\n（前日以前の履歴は自動リセットされました）',
                            style: const TextStyle(fontSize: 12, color: Colors.grey),
                            textAlign: TextAlign.center,
                          ),
                        );
                      }
                      return ListView.builder(
                        itemCount: myChildTodayNotes.length,
                        itemBuilder: (context, index) {
                          final note = myChildTodayNotes[index].data() as Map<String, dynamic>;
                          return _buildTimelineItem(note, index == myChildTodayNotes.length - 1);
                        },
                      );
                    },
                  ),
                ),
                const SizedBox(height: 16),
                Container(
                  padding: const EdgeInsets.all(14),
                  decoration: BoxDecoration(
                    color: Colors.teal.shade50,
                    borderRadius: BorderRadius.circular(20),
                    border: Border.all(color: Colors.teal.shade200),
                  ),
                  child: SizedBox(
                    width: double.infinity,
                    child: ElevatedButton.icon(
                      onPressed: widget.onReportNoPhone,
                      icon: const Icon(Icons.phonelink_erase_rounded),
                      label: const Text('「今日はスマホを持っていきません」と連絡', style: TextStyle(fontWeight: FontWeight.bold)),
                      style: ElevatedButton.styleFrom(
                        padding: const EdgeInsets.symmetric(vertical: 14),
                        backgroundColor: const Color(0xFF0F766E),
                        foregroundColor: Colors.white,
                        shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(14)),
                      ),
                    ),
                  ),
                ),
              ],
            ),
          ),
        ),
      ],
    );
  }

  Widget _buildTimelineItem(Map<String, dynamic> note, bool isLast) {
    final String type = note['type'] ?? 'walk';
    IconData icon;
    Color color;

    if (type == 'sos') {
      icon = Icons.sos_rounded;
      color = Colors.red.shade700;
    } else if (type == 'sos_resolved') {
      icon = Icons.verified_user_rounded;
      color = Colors.teal;
    } else if (type == 'check') {
      icon = Icons.qr_code_rounded;
      color = Colors.purple;
    } else if (type == 'return') {
      icon = Icons.backpack_rounded;
      color = Colors.deepOrange;
    } else if (type == 'school') {
      icon = Icons.school_rounded;
      color = Colors.green;
    } else if (type == 'nophone') {
      icon = Icons.phonelink_erase_rounded;
      color = Colors.grey.shade700;
    } else {
      icon = Icons.directions_walk_rounded;
      color = Colors.blue;
    }

    return IntrinsicHeight(
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Column(
            children: [
              Container(
                padding: const EdgeInsets.all(6),
                decoration: BoxDecoration(color: color.withOpacity(0.15), shape: BoxShape.circle),
                child: Icon(icon, color: color, size: 16),
              ),
              if (!isLast)
                Expanded(
                  child: Container(width: 2, color: Colors.grey.shade200),
                ),
            ],
          ),
          const SizedBox(width: 12),
          Expanded(
            child: Padding(
              padding: const EdgeInsets.only(bottom: 14),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(note['time'] ?? '', style: const TextStyle(fontSize: 11, color: Colors.grey, fontWeight: FontWeight.bold)),
                  const SizedBox(height: 2),
                  Text(
                    note['title'] ?? '',
                    style: TextStyle(
                      fontWeight: FontWeight.bold,
                      fontSize: 13,
                      color: type == 'sos' ? Colors.red.shade800 : Colors.black87,
                    ),
                  ),
                  if (note['subtitle'] != null)
                    Text(note['subtitle'], style: TextStyle(fontSize: 11, color: Colors.grey.shade600)),
                ],
              ),
            ),
          ),
        ],
      ),
    );
  }
}

class TeacherHomeScreen extends StatefulWidget {
  final List<Map<String, dynamic>> students;
  final String todayDateStr;
  final Function(String, String) onStatusChanged;
  final VoidCallback onForceDailyReset;
  final VoidCallback onReturnAllSubmitted;
  final Function(String, String) onAddOrUpdateStudent;
  final Function(String, String) onDeleteStudent;
  final Function(double, double, String) onUpdateSchoolLocation;
  final VoidCallback onSetCurrentAsSchool;
  final Function(String, String) onResolveSos;
  final VoidCallback onLogout;

  const TeacherHomeScreen({
    super.key,
    required this.students,
    required this.todayDateStr,
    required this.onStatusChanged,
    required this.onForceDailyReset,
    required this.onReturnAllSubmitted,
    required this.onAddOrUpdateStudent,
    required this.onDeleteStudent,
    required this.onUpdateSchoolLocation,
    required this.onSetCurrentAsSchool,
    required this.onResolveSos,
    required this.onLogout,
  });

  @override
  State<TeacherHomeScreen> createState() => _TeacherHomeScreenState();
}

class _TeacherHomeScreenState extends State<TeacherHomeScreen> {
  String _filter = 'すべて';

  // ★先生がSOS発信中の生徒の正確な居場所を地図で確認するポップアップ
  void _showSosLocationMapDialog(BuildContext context, Map<String, dynamic> student) {
    final String name = student['name'] ?? '';
    final String docId = student['number'].toString();
    final String sosTime = student['sosTime'] ?? '';
    final double lat = (student['lat'] as num?)?.toDouble() ?? 35.6815;
    final double lng = (student['lng'] as num?)?.toDouble() ?? 139.7660;
    final LatLng pos = LatLng(lat, lng);

    showDialog(
      context: context,
      builder: (ctx) => Dialog(
        shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(24)),
        child: ConstrainedBox(
          constraints: const BoxConstraints(maxWidth: 420),
          child: Padding(
            padding: const EdgeInsets.all(20),
            child: Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                Row(
                  children: [
                    Icon(Icons.sos_rounded, color: Colors.red.shade700, size: 28),
                    const SizedBox(width: 8),
                    Expanded(
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Text('🚨 $name のSOS発信場所', style: TextStyle(color: Colors.red.shade900, fontWeight: FontWeight.bold, fontSize: 17)),
                          Text('発信時刻: $sosTime / 緯度:${lat.toStringAsFixed(4)}, 経度:${lng.toStringAsFixed(4)}', style: const TextStyle(fontSize: 11, color: Colors.black54)),
                        ],
                      ),
                    ),
                  ],
                ),
                const SizedBox(height: 14),
                ClipRRect(
                  borderRadius: BorderRadius.circular(18),
                  child: SizedBox(
                    height: 260,
                    child: FlutterMap(
                      options: MapOptions(initialCenter: pos, initialZoom: 16.5),
                      children: [
                        TileLayer(
                          urlTemplate: 'https://tile.openstreetmap.org/{z}/{x}/{y}.png',
                          userAgentPackageName: 'com.example.school_phone_app',
                        ),
                        CircleLayer(
                          circles: [
                            CircleMarker(
                              point: pos,
                              radius: 80,
                              useRadiusInMeter: true,
                              color: Colors.red.withOpacity(0.28),
                              borderColor: Colors.red,
                              borderStrokeWidth: 3,
                            ),
                          ],
                        ),
                        MarkerLayer(
                          markers: [
                            Marker(
                              point: pos,
                              width: 130,
                              height: 75,
                              child: Column(
                                children: [
                                  Container(
                                    padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 3),
                                    decoration: BoxDecoration(color: Colors.red.shade800, borderRadius: BorderRadius.circular(10)),
                                    child: Text('🚨 SOS: $name', style: const TextStyle(color: Colors.white, fontSize: 11, fontWeight: FontWeight.bold)),
                                  ),
                                  Icon(Icons.sos_rounded, color: Colors.red.shade700, size: 40),
                                ],
                              ),
                            ),
                          ],
                        ),
                      ],
                    ),
                  ),
                ),
                const SizedBox(height: 16),
                Row(
                  children: [
                    Expanded(
                      child: OutlinedButton(
                        onPressed: () => Navigator.pop(ctx),
                        child: const Text('閉じる'),
                      ),
                    ),
                    const SizedBox(width: 10),
                    Expanded(
                      child: ElevatedButton.icon(
                        onPressed: () {
                          Navigator.pop(ctx);
                          widget.onResolveSos(docId, name);
                        },
                        icon: const Icon(Icons.check_circle, size: 18),
                        label: const Text('安全確認・解除'),
                        style: ElevatedButton.styleFrom(
                          backgroundColor: Colors.teal.shade700,
                          foregroundColor: Colors.white,
                        ),
                      ),
                    ),
                  ],
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }

  void _showClassroomQrDialog(BuildContext context) {
    showDialog(
      context: context,
      builder: (dialogContext) => Dialog(
        shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(28)),
        child: ConstrainedBox(
          constraints: const BoxConstraints(maxWidth: 360),
          child: Padding(
            padding: const EdgeInsets.all(24.0),
            child: Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                Container(
                  padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 4),
                  decoration: BoxDecoration(
                    color: const Color(0xFFEDE9FE),
                    borderRadius: BorderRadius.circular(12),
                  ),
                  child: const Text(
                    '教室保管ボックス掲示用',
                    style: TextStyle(color: Color(0xFF5B21B6), fontWeight: FontWeight.bold, fontSize: 12),
                  ),
                ),
                const SizedBox(height: 8),
                const Text(
                  '2年1組 提出・返却用QR',
                  style: TextStyle(fontSize: 20, fontWeight: FontWeight.bold),
                ),
                const SizedBox(height: 12),
                const Text(
                  '登校時の「預け入れ」と、下校時の「受け取り（返却）」の両方でこのQRコードを使用できます。',
                  style: TextStyle(fontSize: 12, color: Colors.black54),
                  textAlign: TextAlign.center,
                ),
                const SizedBox(height: 20),
                Container(
                  padding: const EdgeInsets.all(16),
                  decoration: BoxDecoration(
                    color: Colors.white,
                    borderRadius: BorderRadius.circular(20),
                    border: Border.all(color: const Color(0xFFDDD6FE), width: 3),
                  ),
                  child: SizedBox(
                    width: 200,
                    height: 200,
                    child: QrImageView(
                      data: 'school_phone_app_class_2_1_checkin',
                      version: QrVersions.auto,
                      size: 200.0,
                      backgroundColor: Colors.white,
                    ),
                  ),
                ),
                const SizedBox(height: 20),
                SizedBox(
                  width: double.infinity,
                  child: ElevatedButton(
                    onPressed: () => Navigator.pop(dialogContext),
                    style: ElevatedButton.styleFrom(
                      backgroundColor: const Color(0xFF5B21B6),
                      foregroundColor: Colors.white,
                      padding: const EdgeInsets.symmetric(vertical: 14),
                      shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(14)),
                    ),
                    child: const Text('閉じる', style: TextStyle(fontWeight: FontWeight.bold)),
                  ),
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }

  void _showAddOrEditStudentDialog(BuildContext context, {String? initialNumber, String? initialName}) {
    final bool isEditing = initialNumber != null;
    final nextNum = (widget.students.length + 1).toString();
    final TextEditingController numCtrl = TextEditingController(text: initialNumber ?? nextNum);
    final TextEditingController nameCtrl = TextEditingController(text: initialName ?? '');

    showDialog(
      context: context,
      builder: (ctx) => AlertDialog(
        shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(24)),
        title: Row(
          children: [
            Icon(isEditing ? Icons.edit_rounded : Icons.person_add_alt_1_rounded, color: const Color(0xFF5B21B6)),
            const SizedBox(width: 8),
            Text(isEditing ? '生徒名の変更' : '新しい生徒を名簿に追加', style: const TextStyle(fontSize: 18, fontWeight: FontWeight.bold)),
          ],
        ),
        content: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            TextField(
              controller: numCtrl,
              enabled: !isEditing,
              keyboardType: TextInputType.number,
              decoration: InputDecoration(
                labelText: '出席番号 (半角数字)',
                hintText: '例: 6',
                border: OutlineInputBorder(borderRadius: BorderRadius.circular(12)),
              ),
            ),
            const SizedBox(height: 14),
            TextField(
              controller: nameCtrl,
              decoration: InputDecoration(
                labelText: '生徒の氏名',
                hintText: '例: 山田 太郎',
                border: OutlineInputBorder(borderRadius: BorderRadius.circular(12)),
              ),
            ),
          ],
        ),
        actions: [
          if (isEditing)
            TextButton.icon(
              onPressed: () {
                Navigator.pop(ctx);
                widget.onDeleteStudent(initialNumber, initialName ?? '');
              },
              icon: const Icon(Icons.delete_outline, color: Colors.red, size: 18),
              label: const Text('名簿から削除', style: TextStyle(color: Colors.red)),
            ),
          TextButton(onPressed: () => Navigator.pop(ctx), child: const Text('キャンセル')),
          ElevatedButton(
            onPressed: () {
              final numStr = numCtrl.text.trim();
              final nameStr = nameCtrl.text.trim();
              if (numStr.isNotEmpty && nameStr.isNotEmpty) {
                Navigator.pop(ctx);
                widget.onAddOrUpdateStudent(numStr, nameStr);
              }
            },
            style: ElevatedButton.styleFrom(
              backgroundColor: const Color(0xFF5B21B6),
              foregroundColor: Colors.white,
              shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(12)),
            ),
            child: Text(isEditing ? '保存する' : '追加する', style: const TextStyle(fontWeight: FontWeight.bold)),
          ),
        ],
      ),
    );
  }

  void _showSchoolLocationSettingDialog(BuildContext context) {
    final firstStudent = widget.students.first;
    final double curLat = (firstStudent['schoolLat'] as num?)?.toDouble() ?? 35.681236;
    final double curLng = (firstStudent['schoolLng'] as num?)?.toDouble() ?? 139.767125;
    final String curName = firstStudent['schoolName'] ?? '第一中学校';

    final TextEditingController nameCtrl = TextEditingController(text: curName);
    final TextEditingController latCtrl = TextEditingController(text: curLat.toStringAsFixed(6));
    final TextEditingController lngCtrl = TextEditingController(text: curLng.toStringAsFixed(6));

    showDialog(
      context: context,
      builder: (ctx) => AlertDialog(
        shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(24)),
        title: const Row(
          children: [
            Icon(Icons.add_location_alt_rounded, color: Color(0xFF5B21B6)),
            SizedBox(width: 8),
            Text('学校の場所（ジオフェンス）設定', style: TextStyle(fontSize: 17, fontWeight: FontWeight.bold)),
          ],
        ),
        content: SingleChildScrollView(
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              const Text(
                'ここで設定した座標を中心に「半径150m」が学校の到着判定エリアになり、保護者の地図にも学校ピンが表示されます。',
                style: TextStyle(fontSize: 12, color: Colors.black54),
              ),
              const SizedBox(height: 14),
              ElevatedButton.icon(
                onPressed: () {
                  Navigator.pop(ctx);
                  widget.onSetCurrentAsSchool();
                },
                icon: const Icon(Icons.my_location, size: 18),
                label: const Text('いま自分がいる現在地を「学校」に設定', style: TextStyle(fontSize: 12, fontWeight: FontWeight.bold)),
                style: ElevatedButton.styleFrom(
                  backgroundColor: Colors.indigo.shade50,
                  foregroundColor: Colors.indigo.shade900,
                  padding: const EdgeInsets.symmetric(vertical: 12),
                ),
              ),
              const Padding(
                padding: EdgeInsets.symmetric(vertical: 12),
                child: Divider(),
              ),
              const Text('または、学校名と緯度・経度を手動で指定：', style: TextStyle(fontSize: 12, fontWeight: FontWeight.bold)),
              const SizedBox(height: 10),
              TextField(
                controller: nameCtrl,
                decoration: InputDecoration(
                  labelText: '学校名',
                  border: OutlineInputBorder(borderRadius: BorderRadius.circular(12)),
                ),
              ),
              const SizedBox(height: 10),
              Row(
                children: [
                  Expanded(
                    child: TextField(
                      controller: latCtrl,
                      keyboardType: const TextInputType.numberWithOptions(decimal: true),
                      decoration: InputDecoration(
                        labelText: '緯度 (Latitude)',
                        border: OutlineInputBorder(borderRadius: BorderRadius.circular(12)),
                      ),
                    ),
                  ),
                  const SizedBox(width: 8),
                  Expanded(
                    child: TextField(
                      controller: lngCtrl,
                      keyboardType: const TextInputType.numberWithOptions(decimal: true),
                      decoration: InputDecoration(
                        labelText: '経度 (Longitude)',
                        border: OutlineInputBorder(borderRadius: BorderRadius.circular(12)),
                      ),
                    ),
                  ),
                ],
              ),
            ],
          ),
        ),
        actions: [
          TextButton(onPressed: () => Navigator.pop(ctx), child: const Text('キャンセル')),
          ElevatedButton(
            onPressed: () {
              final double? lat = double.tryParse(latCtrl.text.trim());
              final double? lng = double.tryParse(lngCtrl.text.trim());
              final String schoolName = nameCtrl.text.trim().isEmpty ? '中学校' : nameCtrl.text.trim();
              if (lat != null && lng != null) {
                Navigator.pop(ctx);
                widget.onUpdateSchoolLocation(lat, lng, schoolName);
              }
            },
            style: ElevatedButton.styleFrom(
              backgroundColor: const Color(0xFF5B21B6),
              foregroundColor: Colors.white,
              shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(12)),
            ),
            child: const Text('この位置を保存', style: TextStyle(fontWeight: FontWeight.bold)),
          ),
        ],
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final total = widget.students.length;
    final int submittedCount = widget.students.where((s) => s['status'] == '提出済').length;
    final int unsubmittedCount = widget.students.where((s) => s['status'] == '未提出').length;
    final int returnedCount = widget.students.where((s) => s['status'] == '返却済').length;
    final int noPhoneCount = widget.students.where((s) => s['status'] == '本日持参なし').length;
    final sosStudents = widget.students.where((s) => s['isSosActive'] == true).toList();

    final double progress = total == 0 ? 0 : (submittedCount + returnedCount + noPhoneCount) / total;

    final filteredStudents = _filter == 'すべて'
        ? widget.students
        : widget.students.where((s) => s['status'] == _filter).toList();

    return Column(
      children: [
        Container(
          padding: const EdgeInsets.fromLTRB(18, 18, 18, 20),
          decoration: BoxDecoration(
            gradient: LinearGradient(
              colors: sosStudents.isNotEmpty
                  ? [Colors.red.shade900, Colors.red.shade600]
                  : [const Color(0xFF4C1D95), const Color(0xFF7C3AED)],
              begin: Alignment.topLeft,
              end: Alignment.bottomRight,
            ),
            borderRadius: const BorderRadius.only(
              bottomLeft: Radius.circular(28),
              bottomRight: Radius.circular(28),
            ),
          ),
          child: SafeArea(
            bottom: false,
            child: Column(
              children: [
                Row(
                  children: [
                    Expanded(
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Row(
                            children: [
                              Text('本日: ${widget.todayDateStr}', style: const TextStyle(color: Colors.white70, fontSize: 11)),
                              const SizedBox(width: 6),
                              Container(
                                padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 2),
                                decoration: BoxDecoration(color: Colors.greenAccent.withOpacity(0.2), borderRadius: BorderRadius.circular(6)),
                                child: const Text('🌅 毎朝自動リセット稼働中', style: TextStyle(color: Colors.greenAccent, fontSize: 10, fontWeight: FontWeight.bold)),
                              ),
                            ],
                          ),
                          const SizedBox(height: 2),
                          const Text('2年1組 スマホ管理ボード', style: TextStyle(color: Colors.white, fontSize: 19, fontWeight: FontWeight.bold)),
                        ],
                      ),
                    ),
                    ElevatedButton.icon(
                      onPressed: () => _showClassroomQrDialog(context),
                      icon: const Icon(Icons.qr_code_rounded, size: 16),
                      label: const Text('教室QR', style: TextStyle(fontWeight: FontWeight.bold, fontSize: 12)),
                      style: ElevatedButton.styleFrom(
                        backgroundColor: Colors.white,
                        foregroundColor: const Color(0xFF4C1D95),
                        padding: const EdgeInsets.symmetric(horizontal: 12),
                        shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(14)),
                      ),
                    ),
                    const SizedBox(width: 6),
                    IconButton(
                      onPressed: widget.onLogout,
                      tooltip: 'ログアウト',
                      icon: const Icon(Icons.logout_rounded, color: Colors.white, size: 20),
                      style: IconButton.styleFrom(backgroundColor: Colors.white.withOpacity(0.15)),
                    ),
                  ],
                ),
                const SizedBox(height: 12),
                SingleChildScrollView(
                  scrollDirection: Axis.horizontal,
                  child: Row(
                    children: [
                      _buildActionChip(
                        icon: Icons.person_add_alt_1_rounded,
                        label: '生徒を追加',
                        onTap: () => _showAddOrEditStudentDialog(context),
                      ),
                      const SizedBox(width: 8),
                      _buildActionChip(
                        icon: Icons.edit_location_alt_rounded,
                        label: '学校の位置設定',
                        onTap: () => _showSchoolLocationSettingDialog(context),
                      ),
                      const SizedBox(width: 8),
                      _buildActionChip(
                        icon: Icons.backpack_rounded,
                        label: '放課後:一括返却',
                        onTap: widget.onReturnAllSubmitted,
                      ),
                      const SizedBox(width: 8),
                      _buildActionChip(
                        icon: Icons.wb_sunny_outlined,
                        label: '手動で朝リセット',
                        onTap: widget.onForceDailyReset,
                      ),
                    ],
                  ),
                ),
                const SizedBox(height: 14),
                Row(
                  children: [
                    _buildStatCard('提出済', submittedCount, const Color(0xFF10B981)),
                    const SizedBox(width: 6),
                    _buildStatCard('未提出', unsubmittedCount, const Color(0xFFEF4444)),
                    const SizedBox(width: 6),
                    _buildStatCard('返却済', returnedCount, const Color(0xFF60A5FA)),
                    const SizedBox(width: 6),
                    _buildStatCard('持参なし', noPhoneCount, Colors.grey.shade300),
                  ],
                ),
                const SizedBox(height: 12),
                Row(
                  children: [
                    const Text('朝の回収確認率', style: TextStyle(color: Colors.white70, fontSize: 12)),
                    const Spacer(),
                    Text('${(progress * 100).toInt()}% 完了 (${submittedCount + returnedCount + noPhoneCount}/$total名)',
                        style: const TextStyle(color: Colors.white, fontWeight: FontWeight.bold, fontSize: 12)),
                  ],
                ),
                const SizedBox(height: 6),
                ClipRRect(
                  borderRadius: BorderRadius.circular(8),
                  child: LinearProgressIndicator(
                    value: progress,
                    minHeight: 8,
                    backgroundColor: Colors.white.withOpacity(0.2),
                    valueColor: const AlwaysStoppedAnimation<Color>(Color(0xFF34D399)),
                  ),
                ),
              ],
            ),
          ),
        ),

        // ★SOS緊急警報エリア（SOS発信中の生徒がいれば最上部に真っ赤な緊急ボックスを表示！）
        if (sosStudents.isNotEmpty)
          Container(
            width: double.infinity,
            margin: const EdgeInsets.fromLTRB(16, 12, 16, 0),
            padding: const EdgeInsets.all(14),
            decoration: BoxDecoration(
              color: Colors.red.shade700,
              borderRadius: BorderRadius.circular(18),
              boxShadow: [BoxShadow(color: Colors.red.withOpacity(0.35), blurRadius: 12)],
            ),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                const Row(
                  children: [
                    Icon(Icons.notifications_active_rounded, color: Colors.white, size: 22),
                    SizedBox(width: 6),
                    Text('🚨 緊急SOS警報を受信中！', style: TextStyle(color: Colors.white, fontWeight: FontWeight.bold, fontSize: 15)),
                  ],
                ),
                const SizedBox(height: 8),
                ...sosStudents.map((s) {
                  return Container(
                    margin: const EdgeInsets.only(top: 6),
                    padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 8),
                    decoration: BoxDecoration(color: Colors.white, borderRadius: BorderRadius.circular(12)),
                    child: Row(
                      children: [
                        Expanded(
                          child: Column(
                            crossAxisAlignment: CrossAxisAlignment.start,
                            children: [
                              Text('${s['number']}番 ${s['name']}', style: TextStyle(color: Colors.red.shade900, fontWeight: FontWeight.bold, fontSize: 15)),
                              Text('発信時刻: ${s['sosTime'] ?? '--:--'}', style: const TextStyle(fontSize: 11, color: Colors.black54)),
                            ],
                          ),
                        ),
                        ElevatedButton.icon(
                          onPressed: () => _showSosLocationMapDialog(context, s),
                          icon: const Icon(Icons.map_rounded, size: 15),
                          label: const Text('地図で確認', style: TextStyle(fontSize: 12, fontWeight: FontWeight.bold)),
                          style: ElevatedButton.styleFrom(
                            backgroundColor: Colors.red.shade700,
                            foregroundColor: Colors.white,
                            padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 8),
                          ),
                        ),
                      ],
                    ),
                  );
                }),
              ],
            ),
          ),

        Padding(
          padding: const EdgeInsets.fromLTRB(16, 12, 16, 4),
          child: SingleChildScrollView(
            scrollDirection: Axis.horizontal,
            child: Row(
              children: ['すべて', '未提出', '提出済', '返却済', '本日持参なし'].map((label) {
                final isSelected = _filter == label;
                return Padding(
                  padding: const EdgeInsets.only(right: 8),
                  child: ChoiceChip(
                    label: Text(label),
                    selected: isSelected,
                    onSelected: (_) => setState(() => _filter = label),
                    selectedColor: const Color(0xFFEDE9FE),
                    labelStyle: TextStyle(
                      color: isSelected ? const Color(0xFF5B21B6) : Colors.black87,
                      fontWeight: isSelected ? FontWeight.bold : FontWeight.normal,
                    ),
                  ),
                );
              }).toList(),
            ),
          ),
        ),
        Expanded(
          child: ListView.builder(
            padding: const EdgeInsets.all(16),
            itemCount: filteredStudents.length,
            itemBuilder: (context, index) {
              final student = filteredStudents[index];
              final docId = student['number'].toString();
              final name = student['name'] ?? '';
              final status = student['status'] ?? '未提出';
              final bool isSos = student['isSosActive'] == true;

              return Container(
                margin: const EdgeInsets.only(bottom: 10),
                decoration: BoxDecoration(
                  color: isSos ? Colors.red.shade50 : Colors.white,
                  borderRadius: BorderRadius.circular(18),
                  border: isSos ? Border.all(color: Colors.red, width: 2) : null,
                  boxShadow: [
                    BoxShadow(color: Colors.black.withOpacity(0.03), blurRadius: 8, offset: const Offset(0, 2)),
                  ],
                ),
                child: ListTile(
                  contentPadding: const EdgeInsets.symmetric(horizontal: 14, vertical: 6),
                  leading: CircleAvatar(
                    radius: 20,
                    backgroundColor: isSos ? Colors.red : const Color(0xFFEDE9FE),
                    child: isSos
                        ? const Icon(Icons.sos_rounded, color: Colors.white, size: 22)
                        : Text(
                            docId,
                            style: const TextStyle(color: Color(0xFF5B21B6), fontWeight: FontWeight.bold, fontSize: 15),
                          ),
                  ),
                  title: Row(
                    children: [
                      Text(name, style: TextStyle(fontWeight: FontWeight.bold, fontSize: 16, color: isSos ? Colors.red.shade900 : Colors.black87)),
                      const SizedBox(width: 4),
                      InkWell(
                        onTap: () => _showAddOrEditStudentDialog(context, initialNumber: docId, initialName: name),
                        child: Padding(
                          padding: const EdgeInsets.all(4.0),
                          child: Icon(Icons.edit_outlined, size: 16, color: Colors.grey.shade500),
                        ),
                      ),
                    ],
                  ),
                  subtitle: Row(
                    children: [
                      Icon(Icons.location_on, size: 13, color: isSos ? Colors.red : Colors.grey.shade500),
                      const SizedBox(width: 3),
                      Expanded(
                        child: Text(
                          student['gpsStatus'] ?? '',
                          style: TextStyle(fontSize: 12, color: isSos ? Colors.red.shade800 : Colors.grey.shade600, fontWeight: isSos ? FontWeight.bold : FontWeight.normal),
                          overflow: TextOverflow.ellipsis,
                        ),
                      ),
                    ],
                  ),
                  trailing: isSos
                      ? ElevatedButton(
                          onPressed: () => _showSosLocationMapDialog(context, student),
                          style: ElevatedButton.styleFrom(backgroundColor: Colors.red, foregroundColor: Colors.white, padding: const EdgeInsets.symmetric(horizontal: 10)),
                          child: const Text('SOS地図', style: TextStyle(fontSize: 11, fontWeight: FontWeight.bold)),
                        )
                      : _buildStatusBadge(status),
                  onTap: () => isSos ? _showSosLocationMapDialog(context, student) : _showStatusChangeSheet(context, docId, name),
                ),
              );
            },
          ),
        ),
      ],
    );
  }

  Widget _buildActionChip({required IconData icon, required String label, required VoidCallback onTap}) {
    return InkWell(
      onTap: onTap,
      borderRadius: BorderRadius.circular(20),
      child: Container(
        padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 7),
        decoration: BoxDecoration(
          color: Colors.white.withOpacity(0.18),
          borderRadius: BorderRadius.circular(20),
          border: Border.all(color: Colors.white24),
        ),
        child: Row(
          children: [
            Icon(icon, color: Colors.white, size: 15),
            const SizedBox(width: 5),
            Text(label, style: const TextStyle(color: Colors.white, fontSize: 12, fontWeight: FontWeight.bold)),
          ],
        ),
      ),
    );
  }

  Widget _buildStatCard(String label, int count, Color accentColor) {
    return Expanded(
      child: Container(
        padding: const EdgeInsets.symmetric(vertical: 10, horizontal: 6),
        decoration: BoxDecoration(
          color: Colors.white.withOpacity(0.14),
          borderRadius: BorderRadius.circular(14),
        ),
        child: Column(
          children: [
            Row(
              mainAxisAlignment: MainAxisAlignment.center,
              children: [
                Icon(Icons.circle, color: accentColor, size: 9),
                const SizedBox(width: 4),
                Text(label, style: const TextStyle(color: Colors.white, fontSize: 11)),
              ],
            ),
            const SizedBox(height: 4),
            Text('$count名', style: const TextStyle(color: Colors.white, fontSize: 19, fontWeight: FontWeight.bold)),
          ],
        ),
      ),
    );
  }

  Widget _buildStatusBadge(String status) {
    Color bgColor;
    Color textColor;
    IconData icon;

    switch (status) {
      case '提出済':
        bgColor = const Color(0xFFD1FAE5);
        textColor = const Color(0xFF065F46);
        icon = Icons.check_circle_rounded;
        break;
      case '返却済':
        bgColor = const Color(0xFFDBEAFE);
        textColor = const Color(0xFF1E40AF);
        icon = Icons.backpack_rounded;
        break;
      case '未提出':
        bgColor = const Color(0xFFFEE2E2);
        textColor = const Color(0xFF991B1B);
        icon = Icons.error_rounded;
        break;
      default:
        bgColor = const Color(0xFFF3F4F6);
        textColor = const Color(0xFF374151);
        icon = Icons.do_not_disturb_on_rounded;
    }

    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 6),
      decoration: BoxDecoration(color: bgColor, borderRadius: BorderRadius.circular(20)),
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          Icon(icon, size: 14, color: textColor),
          const SizedBox(width: 4),
          Text(status, style: TextStyle(color: textColor, fontWeight: FontWeight.bold, fontSize: 12)),
        ],
      ),
    );
  }

  void _showStatusChangeSheet(BuildContext context, String docId, String name) {
    showModalBottomSheet(
      context: context,
      shape: const RoundedRectangleBorder(borderRadius: BorderRadius.vertical(top: Radius.circular(24))),
      builder: (context) => SafeArea(
        child: Padding(
          padding: const EdgeInsets.symmetric(vertical: 16),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              Text('$name のステータスを変更・編集', style: const TextStyle(fontWeight: FontWeight.bold, fontSize: 17)),
              const SizedBox(height: 12),
              ListTile(
                leading: const CircleAvatar(backgroundColor: Color(0xFFD1FAE5), child: Icon(Icons.check, color: Color(0xFF065F46))),
                title: const Text('提出済（学校預かり中）にする', style: TextStyle(fontWeight: FontWeight.bold)),
                onTap: () {
                  widget.onStatusChanged(docId, '提出済');
                  Navigator.pop(context);
                },
              ),
              ListTile(
                leading: const CircleAvatar(backgroundColor: Color(0xFFDBEAFE), child: Icon(Icons.backpack_rounded, color: Color(0xFF1E40AF))),
                title: const Text('返却済（下校中）にする', style: TextStyle(fontWeight: FontWeight.bold)),
                onTap: () {
                  widget.onStatusChanged(docId, '返却済');
                  Navigator.pop(context);
                },
              ),
              ListTile(
                leading: const CircleAvatar(backgroundColor: Color(0xFFFEE2E2), child: Icon(Icons.warning, color: Color(0xFF991B1B))),
                title: const Text('未提出にする', style: TextStyle(fontWeight: FontWeight.bold)),
                onTap: () {
                  widget.onStatusChanged(docId, '未提出');
                  Navigator.pop(context);
                },
              ),
              ListTile(
                leading: CircleAvatar(backgroundColor: Colors.grey.shade200, child: const Icon(Icons.phonelink_erase, color: Colors.black54)),
                title: const Text('本日持参なしにする', style: TextStyle(fontWeight: FontWeight.bold)),
                onTap: () {
                  widget.onStatusChanged(docId, '本日持参なし');
                  Navigator.pop(context);
                },
              ),
              const Divider(),
              ListTile(
                leading: CircleAvatar(backgroundColor: Colors.purple.shade50, child: const Icon(Icons.edit, color: Color(0xFF5B21B6))),
                title: const Text('生徒の名前を変更・名簿から削除する'),
                onTap: () {
                  Navigator.pop(context);
                  _showAddOrEditStudentDialog(context, initialNumber: docId, initialName: name);
                },
              ),
            ],
          ),
        ),
      ),
    );
  }
}