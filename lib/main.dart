import 'dart:async';
import 'package:flutter/material.dart';
import 'package:qr_flutter/qr_flutter.dart';
import 'package:firebase_core/firebase_core.dart';
import 'package:cloud_firestore/cloud_firestore.dart';
import 'package:geolocator/geolocator.dart';
import 'package:mobile_scanner/mobile_scanner.dart';
import 'package:flutter_map/flutter_map.dart'; // ★本物の地図を表示する部品
import 'package:latlong2/latlong.dart'; // ★緯度・経度を地図上に変換する部品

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

// ==========================================
// アプリ全体のルーター ＆ バックグラウンド自動GPS追跡エンジン
// ==========================================
class AppRootController extends StatefulWidget {
  const AppRootController({super.key});

  @override
  State<AppRootController> createState() => _AppRootControllerState();
}

class _AppRootControllerState extends State<AppRootController> {
  final FirebaseFirestore _db = FirebaseFirestore.instance;

  String _currentAppMode = 'none'; // 'none', 'student', 'parent', 'teacher'
  String _loggedInStudentId = '1';

  // 自動GPSトラッキング用のストリームとタイマー
  StreamSubscription<Position>? _positionStreamSub;
  StreamSubscription<DocumentSnapshot>? _remoteRequestSub;
  Timer? _periodicGpsTimer;

  double _schoolLat = 35.681236; // 初期値：東京駅付近
  double _schoolLng = 139.767125;
  bool _isAutoTracking = false;
  String _gpsStatusMessage = 'GPS自動見守り待機中...';

  @override
  void initState() {
    super.initState();
    _initializeDefaultData();
  }

  @override
  void dispose() {
    _stopAutoGpsTracking();
    super.dispose();
  }

  Future<void> _initializeDefaultData() async {
    try {
      final snapshot = await _db.collection('students').get();
      if (snapshot.docs.isEmpty) {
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
          },
        ];
        for (var s in initialStudents) {
          await _db.collection('students').doc(s['number'].toString()).set(s);
        }
      }
    } catch (e) {
      debugPrint('初期データ作成エラー: $e');
    }
  }

  String _getCurrentTimeStr() {
    final now = TimeOfDay.now();
    return '${now.hour.toString().padLeft(2, '0')}:${now.minute.toString().padLeft(2, '0')}';
  }

  // ★生徒アプリ起動時に「完全自動で」GPSを連続測位してクラウドへ送り続ける処理！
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

      // 1. まず起動直後に1回現在地を測位して送信
      await _fetchAndUploadCurrentLocation(studentId, studentName);

      // 2. 生徒が移動するたびに自動で位置情報をFirebaseへアップロード（リアルタイムストリーム）
      _positionStreamSub = Geolocator.getPositionStream(
        locationSettings: const LocationSettings(
          accuracy: LocationAccuracy.high,
          distanceFilter: 5, // 5メートル動くたびに自動送信
        ),
      ).listen((Position pos) {
        _uploadPositionToFirebase(studentId, studentName, pos);
      });

      // 3. 止まっている時でも15秒おきに自動更新
      _periodicGpsTimer = Timer.periodic(const Duration(seconds: 15), (_) {
        _fetchAndUploadCurrentLocation(studentId, studentName);
      });

      // 4. ★保護者から「今すぐ位置を測る！」のリモート指令が来たら即座に測位して返す！
      _remoteRequestSub = _db.collection('students').doc(studentId).snapshots().listen((docSnap) {
        if (!docSnap.exists) return;
        final data = docSnap.data() as Map<String, dynamic>;
        if (data['requestLocationUpdate'] == true) {
          // リクエストフラグを消して即座に現在地を測位！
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

  // 測位した緯度・経度をFirebaseに保存し、保護者の地図をリアルタイムに動かす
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

    final double distance = Geolocator.distanceBetween(
      pos.latitude,
      pos.longitude,
      schoolLat,
      schoolLng,
    );

    final bool isArrived = distance <= 150;
    final String newGpsStatus = isArrived ? '学校到着済' : '登校中（学校まで ${distance.toInt()}m）';
    final String timeStr = _getCurrentTimeStr();

    // Firebaseの生徒データを最新座標で更新（保護者の地図ピンが自動で動く！）
    await _db.collection('students').doc(studentId).update({
      'lat': pos.latitude,
      'lng': pos.longitude,
      'distanceToSchool': distance.toInt(),
      'gpsStatus': newGpsStatus,
      'updatedAt': timeStr,
    });

    if (mounted) {
      setState(() {
        _gpsStatusMessage = '🛰️ 自動発信中（最終送信: $timeStr / 学校まで ${distance.toInt()}m）';
      });
    }

    // 初めて学校エリア（150m以内）に入った瞬間、または保護者がリモート測位した時に履歴へ記録
    if ((isArrived && !prevGpsStatus.contains('到着')) || isRemoteRequested) {
      await _db.collection('notifications').add({
        'studentId': studentId,
        'studentName': studentName,
        'title': isRemoteRequested
            ? '保護者のリモート測位により現在地を更新'
            : '学校エリア（半径150m以内）に到着しました',
        'subtitle': '緯度:${pos.latitude.toStringAsFixed(4)}, 経度:${pos.longitude.toStringAsFixed(4)} (学校まで${distance.toInt()}m)',
        'time': timeStr,
        'type': isArrived ? 'school' : 'walk',
        'createdAt': FieldValue.serverTimestamp(),
      });
    }
  }

  // ★保護者側機能：保護者が自分の画面から生徒の最新位置をリモートで測る＆取得する！
  Future<void> _parentTriggerLocationCheck(String studentId, String studentName) async {
    final timeStr = _getCurrentTimeStr();

    // 1. 生徒側アプリが開いていればリモート測位指令を送る
    await _db.collection('students').doc(studentId).update({
      'requestLocationUpdate': true,
    });

    // 2. もし1台のスマホ/PCで保護者画面だけを開いてテストしている場合でもすぐ地図が動くよう、現在端末のGPSも測位して反映
    try {
      LocationPermission permission = await Geolocator.checkPermission();
      if (permission == LocationPermission.denied) {
        permission = await Geolocator.requestPermission();
      }
      if (permission == LocationPermission.always || permission == LocationPermission.whileInUse) {
        final pos = await Geolocator.getCurrentPosition(desiredAccuracy: LocationAccuracy.high);
        await _uploadPositionToFirebase(studentId, studentName, pos, isRemoteRequested: true);
      }
    } catch (_) {
      // 生徒端末側からの応答を待つ
    }

    if (!mounted) return;
    _showCustomSnackBar('📡 $studentName の最新GPS位置を測位しました！（時間: $timeStr）', const Color(0xFF0F766E));
  }

  // テスト用：いまいる場所を「学校の位置」として登録する（教員・保護者用）
  Future<void> _setCurrentPlaceAsSchool(String studentId) async {
    try {
      final pos = await Geolocator.getCurrentPosition(desiredAccuracy: LocationAccuracy.high);
      _schoolLat = pos.latitude;
      _schoolLng = pos.longitude;
      final snapshot = await _db.collection('students').get();
      for (var doc in snapshot.docs) {
        await doc.reference.update({
          'schoolLat': pos.latitude,
          'schoolLng': pos.longitude,
        });
      }
      if (!mounted) return;
      _showCustomSnackBar('🏫 現在地を「学校の場所」として地図に設定しました！', Colors.indigo);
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
      'type': 'check',
      'createdAt': FieldValue.serverTimestamp(),
    });
    if (!mounted) return;
    _showCustomSnackBar('✅ カメラでQRを読み取り、預け入れ完了しました！', Colors.teal.shade700);
  }

  Future<void> _reportNoPhone(String studentId, String studentName) async {
    final timeStr = _getCurrentTimeStr();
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
      'type': 'nophone',
      'createdAt': FieldValue.serverTimestamp(),
    });
    if (!mounted) return;
    _showCustomSnackBar('✉️ 学校へ「本日持参なし」と連絡しました', Colors.green.shade700);
  }

  Future<void> _changeStudentStatus(String docId, String newStatus) async {
    await _db.collection('students').doc(docId).update({
      'status': newStatus,
      'updatedAt': _getCurrentTimeStr(),
    });
  }

  Future<void> _resetAllStudents() async {
    final snapshot = await _db.collection('students').get();
    for (var doc in snapshot.docs) {
      await doc.reference.update({
        'status': '未提出',
        'gpsStatus': '登校中（自宅エリア出発済）',
        'updatedAt': _getCurrentTimeStr(),
      });
    }
    if (!mounted) return;
    _showCustomSnackBar('🔄 全員のステータスを「未提出」にリセットしました', Colors.indigo);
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
    return StreamBuilder<QuerySnapshot>(
      stream: _db.collection('students').orderBy('number').snapshots(),
      builder: (context, studentSnapshot) {
        if (studentSnapshot.hasError) {
          return Scaffold(body: Center(child: Text('通信エラー: ${studentSnapshot.error}')));
        }
        if (!studentSnapshot.hasData || studentSnapshot.data!.docs.isEmpty) {
          return const Scaffold(body: Center(child: CircularProgressIndicator()));
        }

        final docs = studentSnapshot.data!.docs;
        final students = docs.map((d) => d.data() as Map<String, dynamic>).toList();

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
            onLogout: _logout,
          );
        } else if (_currentAppMode == 'parent') {
          activeScreen = ParentHomeScreen(
            student: currentStudent,
            db: _db,
            onReportNoPhone: () => _reportNoPhone(_loggedInStudentId, currentName),
            onTriggerRemoteGps: () => _parentTriggerLocationCheck(_loggedInStudentId, currentName),
            onSetHereAsSchool: () => _setCurrentPlaceAsSchool(_loggedInStudentId),
            onLogout: _logout,
          );
        } else if (_currentAppMode == 'teacher') {
          activeScreen = TeacherHomeScreen(
            students: students,
            onStatusChanged: _changeStudentStatus,
            onResetAll: _resetAllStudents,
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
              // ★生徒がアプリを開いた瞬間に、完全自動でGPS追跡を開始する！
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

// ==========================================
// 起動ポータル＆ログイン画面（3つのアプリを完全に分離）
// ==========================================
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
    return Scaffold(
      backgroundColor: const Color(0xFFF4F7FB),
      body: SafeArea(
        child: SingleChildScrollView(
          padding: const EdgeInsets.all(24.0),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              const SizedBox(height: 20),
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
                'ご利用になる専用アプリを選択してください。\n生徒・保護者・先生ごとに画面が完全に独立しています。',
                textAlign: TextAlign.center,
                style: TextStyle(fontSize: 13, color: Colors.black54, height: 1.5),
              ),
              const SizedBox(height: 36),
              _buildAppSelectCard(
                title: '生徒用アプリ',
                subtitle: 'GPS自動バックグラウンド発信・教室でのQR預け入れ',
                icon: Icons.face_rounded,
                gradientColors: const [Color(0xFF1E40AF), Color(0xFF3B82F6)],
                onTap: () => _showStudentSelectDialog(context, false),
              ),
              const SizedBox(height: 16),
              _buildAppSelectCard(
                title: '保護者用アプリ',
                subtitle: 'リアルタイム見守りマップ（地図）・リモート位置測位',
                icon: Icons.family_restroom_rounded,
                gradientColors: const [Color(0xFF0F766E), Color(0xFF14B8A6)],
                badgeText: '地図搭載',
                onTap: () => _showStudentSelectDialog(context, true),
              ),
              const SizedBox(height: 16),
              _buildAppSelectCard(
                title: '教員用 管理システム',
                subtitle: 'クラス全員のリアルタイム提出状況・教室QR表示',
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

// ==========================================
// 1. 生徒専用アプリ画面（★手動送信ボタンを廃止し、完全自動GPS発信へ！）
// ==========================================
class StudentHomeScreen extends StatelessWidget {
  final Map<String, dynamic> student;
  final bool isAutoTracking;
  final String gpsStatusMessage;
  final Function(String) onQrScanned;
  final VoidCallback onLogout;

  const StudentHomeScreen({
    super.key,
    required this.student,
    required this.isAutoTracking,
    required this.gpsStatusMessage,
    required this.onQrScanned,
    required this.onLogout,
  });

  void _openRealScannerScreen(BuildContext context) async {
    final String? scannedCode = await Navigator.push<String>(
      context,
      MaterialPageRoute(builder: (context) => const RealQrScannerScreen()),
    );
    if (scannedCode != null && scannedCode.isNotEmpty) {
      onQrScanned(scannedCode);
    }
  }

  @override
  Widget build(BuildContext context) {
    final String status = student['status'] ?? '未提出';
    final String gpsStatus = student['gpsStatus'] ?? '';
    final bool isArrived = gpsStatus.contains('到着');

    Color statusColor;
    Color statusBgColor;
    IconData statusIcon;
    String statusSubText;

    if (status == '提出済') {
      statusColor = const Color(0xFF059669);
      statusBgColor = const Color(0xFFECFDF5);
      statusIcon = Icons.verified_rounded;
      statusSubText = '本日の預け入れは完了しています✨';
    } else if (status == '本日持参なし') {
      statusColor = const Color(0xFF4B5563);
      statusBgColor = const Color(0xFFF3F4F6);
      statusIcon = Icons.phonelink_erase_rounded;
      statusSubText = '保護者より「持参なし」の連絡済です';
    } else {
      statusColor = const Color(0xFFD97706);
      statusBgColor = const Color(0xFFFFFBEB);
      statusIcon = Icons.error_outline_rounded;
      statusSubText = '教室に着いたらQRコードを読み取ってください';
    }

    return Column(
      children: [
        Container(
          padding: const EdgeInsets.fromLTRB(20, 20, 20, 24),
          decoration: const BoxDecoration(
            gradient: LinearGradient(
              colors: [Color(0xFF1E40AF), Color(0xFF3B82F6)],
              begin: Alignment.topLeft,
              end: Alignment.bottomRight,
            ),
            borderRadius: BorderRadius.only(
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
                  child: const Icon(Icons.person, color: Colors.white, size: 28),
                ),
                const SizedBox(width: 12),
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      const Text('2年1組 生徒専用アプリ', style: TextStyle(color: Colors.white70, fontSize: 12)),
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
                // スマホ預け入れステータスカード
                Container(
                  padding: const EdgeInsets.all(22),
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
                        padding: const EdgeInsets.all(14),
                        decoration: BoxDecoration(color: statusBgColor, shape: BoxShape.circle),
                        child: Icon(statusIcon, size: 42, color: statusColor),
                      ),
                      const SizedBox(height: 12),
                      const Text('本日のスマホ預け入れ状況', style: TextStyle(fontSize: 13, color: Colors.grey)),
                      const SizedBox(height: 4),
                      Text(
                        status,
                        style: TextStyle(fontSize: 32, fontWeight: FontWeight.w900, color: statusColor),
                      ),
                      const SizedBox(height: 8),
                      Text(
                        statusSubText,
                        style: TextStyle(fontSize: 13, color: Colors.grey.shade700, fontWeight: FontWeight.w500),
                        textAlign: TextAlign.center,
                      ),
                    ],
                  ),
                ),
                const SizedBox(height: 18),

                // ★生徒は操作不要！完全自動GPS見守りステータス表示
                Container(
                  padding: const EdgeInsets.all(20),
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
                      const SizedBox(height: 18),
                      Row(
                        children: [
                          _buildStepNode(Icons.home_rounded, '自宅出発', true),
                          _buildStepLine(true),
                          _buildStepNode(Icons.directions_walk_rounded, '登校中', true),
                          _buildStepLine(isArrived),
                          _buildStepNode(Icons.school_rounded, '学校到着', isArrived),
                        ],
                      ),
                      const SizedBox(height: 16),
                      Container(
                        width: double.infinity,
                        padding: const EdgeInsets.all(14),
                        decoration: BoxDecoration(
                          color: const Color(0xFFF8FAFC),
                          borderRadius: BorderRadius.circular(14),
                          border: Border.all(color: Colors.blue.shade100),
                        ),
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            Text(gpsStatusMessage, style: TextStyle(fontSize: 12, fontWeight: FontWeight.bold, color: Colors.blue.shade900)),
                            const SizedBox(height: 4),
                            const Text(
                              '※生徒側でのボタン操作は不要です。保護者のマップにリアルタイムで位置が自動共有されています。',
                              style: TextStyle(fontSize: 11, color: Colors.black54),
                            ),
                          ],
                        ),
                      ),
                    ],
                  ),
                ),
                const SizedBox(height: 24),
                Container(
                  decoration: BoxDecoration(
                    borderRadius: BorderRadius.circular(20),
                    gradient: const LinearGradient(
                      colors: [Color(0xFF2563EB), Color(0xFF1D4ED8)],
                    ),
                    boxShadow: [
                      BoxShadow(color: const Color(0xFF2563EB).withOpacity(0.35), blurRadius: 16, offset: const Offset(0, 6)),
                    ],
                  ),
                  child: ElevatedButton.icon(
                    onPressed: () => _openRealScannerScreen(context),
                    icon: const Icon(Icons.camera_alt_rounded, size: 28),
                    label: const Text('カメラを起動して教室QRを読む', style: TextStyle(fontSize: 17, fontWeight: FontWeight.bold)),
                    style: ElevatedButton.styleFrom(
                      padding: const EdgeInsets.symmetric(vertical: 20),
                      backgroundColor: Colors.transparent,
                      shadowColor: Colors.transparent,
                      foregroundColor: Colors.white,
                      shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(20)),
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

  Widget _buildStepNode(IconData icon, String label, bool isActive) {
    return Column(
      children: [
        Container(
          padding: const EdgeInsets.all(10),
          decoration: BoxDecoration(
            color: isActive ? const Color(0xFF2563EB) : Colors.grey.shade200,
            shape: BoxShape.circle,
          ),
          child: Icon(icon, color: isActive ? Colors.white : Colors.grey.shade400, size: 22),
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
        margin: const EdgeInsets.only(bottom: 18, left: 4, right: 4),
        decoration: BoxDecoration(
          color: isActive ? const Color(0xFF2563EB) : Colors.grey.shade200,
          borderRadius: BorderRadius.circular(2),
        ),
      ),
    );
  }
}

// ==========================================
// 本物のカメラでQRを読み取る画面
// ==========================================
class RealQrScannerScreen extends StatefulWidget {
  const RealQrScannerScreen({super.key});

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
        title: const Text('リアルカメラ QRスキャン', style: TextStyle(fontWeight: FontWeight.bold)),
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
                child: const Text(
                  '📷 カメラにQRコードをかざすと自動で読み取ります',
                  style: TextStyle(color: Colors.white, fontSize: 13),
                ),
              ),
              const SizedBox(height: 24),
              Container(
                width: 280,
                height: 280,
                decoration: BoxDecoration(
                  border: Border.all(color: const Color(0xFF38BDF8), width: 4),
                  borderRadius: BorderRadius.circular(28),
                  boxShadow: [
                    BoxShadow(color: const Color(0xFF38BDF8).withOpacity(0.25), blurRadius: 30),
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
                icon: const Icon(Icons.check_circle_rounded),
                label: const Text('手動でQRチェックイン完了にする'),
                style: ElevatedButton.styleFrom(
                  backgroundColor: const Color(0xFF10B981),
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

// ==========================================
// 2. ★保護者専用アプリ画面（リアルタイム見守りマップ＆リモート測位機能搭載！）
// ==========================================
class ParentHomeScreen extends StatefulWidget {
  final Map<String, dynamic> student;
  final FirebaseFirestore db;
  final VoidCallback onReportNoPhone;
  final VoidCallback onTriggerRemoteGps;
  final VoidCallback onSetHereAsSchool;
  final VoidCallback onLogout;

  const ParentHomeScreen({
    super.key,
    required this.student,
    required this.db,
    required this.onReportNoPhone,
    required this.onTriggerRemoteGps,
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

    // Firebaseからリアルタイムに届く子どもの現在地座標と学校の座標
    final double studentLat = (widget.student['lat'] as num?)?.toDouble() ?? 35.6815;
    final double studentLng = (widget.student['lng'] as num?)?.toDouble() ?? 139.7660;
    final double schoolLat = (widget.student['schoolLat'] as num?)?.toDouble() ?? 35.681236;
    final double schoolLng = (widget.student['schoolLng'] as num?)?.toDouble() ?? 139.767125;

    final LatLng studentPos = LatLng(studentLat, studentLng);
    final LatLng schoolPos = LatLng(schoolLat, schoolLng);

    // 生徒の座標が変わったら地図の中心もスムーズに追従させる
    WidgetsBinding.instance.addPostFrameCallback((_) {
      try {
        _mapController.move(studentPos, _mapController.camera.zoom);
      } catch (_) {}
    });

    return Column(
      children: [
        // 保護者用ヘッダー
        Container(
          padding: const EdgeInsets.fromLTRB(20, 18, 20, 20),
          decoration: const BoxDecoration(
            gradient: LinearGradient(
              colors: [Color(0xFF0F766E), Color(0xFF14B8A6)],
              begin: Alignment.topLeft,
              end: Alignment.bottomRight,
            ),
            borderRadius: BorderRadius.only(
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
                      child: const Icon(Icons.family_restroom, color: Colors.white, size: 24),
                    ),
                    const SizedBox(width: 12),
                    Expanded(
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          const Text('保護者専用 リアルタイムGPS見守り', style: TextStyle(color: Colors.white70, fontSize: 11)),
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
                          style: const TextStyle(color: Color(0xFF0F766E), fontWeight: FontWeight.bold, fontSize: 11),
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
                // ★新機能1：リアルタイム見守りマップ（地図）カード！
                Container(
                  decoration: BoxDecoration(
                    color: Colors.white,
                    borderRadius: BorderRadius.circular(24),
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
                            const Icon(Icons.map_rounded, color: Color(0xFF0F766E), size: 20),
                            const SizedBox(width: 6),
                            Text('$studentName の現在地マップ', style: const TextStyle(fontWeight: FontWeight.bold, fontSize: 15)),
                            const Spacer(),
                            // ★保護者が手元からお子様の位置をリアルタイム測位するボタン
                            ElevatedButton.icon(
                              onPressed: widget.onTriggerRemoteGps,
                              icon: const Icon(Icons.radar_rounded, size: 16),
                              label: const Text('今すぐ現在地を測る', style: TextStyle(fontSize: 12, fontWeight: FontWeight.bold)),
                              style: ElevatedButton.styleFrom(
                                backgroundColor: const Color(0xFF0F766E),
                                foregroundColor: Colors.white,
                                padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 8),
                                shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(12)),
                              ),
                            ),
                          ],
                        ),
                      ),

                      // ★本物のインタラクティブ地図（OpenStreetMap）
                      ClipRRect(
                        borderRadius: const BorderRadius.vertical(bottom: Radius.circular(24)),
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
                                  // 学校のジオフェンスエリア（半径150mの青い円）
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
                                    ],
                                  ),
                                  // 地図上のピン（学校ピン ＆ 生徒の現在地ピン）
                                  MarkerLayer(
                                    markers: [
                                      // 学校のピン
                                      Marker(
                                        point: schoolPos,
                                        width: 90,
                                        height: 65,
                                        child: Column(
                                          children: [
                                            Container(
                                              padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 2),
                                              decoration: BoxDecoration(
                                                color: Colors.indigo.shade800,
                                                borderRadius: BorderRadius.circular(8),
                                              ),
                                              child: const Text('🏫 中学校', style: TextStyle(color: Colors.white, fontSize: 10, fontWeight: FontWeight.bold)),
                                            ),
                                            Icon(Icons.location_on, color: Colors.indigo.shade800, size: 34),
                                          ],
                                        ),
                                      ),
                                      // お子様の現在地ピン（リアルタイム移動！）
                                      Marker(
                                        point: studentPos,
                                        width: 110,
                                        height: 70,
                                        child: Column(
                                          children: [
                                            Container(
                                              padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 3),
                                              decoration: BoxDecoration(
                                                color: const Color(0xFFE11D48),
                                                borderRadius: BorderRadius.circular(10),
                                                boxShadow: const [BoxShadow(color: Colors.black26, blurRadius: 4)],
                                              ),
                                              child: Text(
                                                '👦 $studentName',
                                                style: const TextStyle(color: Colors.white, fontSize: 11, fontWeight: FontWeight.bold),
                                              ),
                                            ),
                                            const Icon(Icons.person_pin_circle_rounded, color: Color(0xFFE11D48), size: 38),
                                          ],
                                        ),
                                      ),
                                    ],
                                  ),
                                ],
                              ),
                              // 地図の右下にある「現在地へ戻る」「学校をここにする」ミニボタン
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
                                      heroTag: 'set_school',
                                      backgroundColor: Colors.white,
                                      tooltip: 'テスト用：今いる場所を学校に設定',
                                      onPressed: widget.onSetHereAsSchool,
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

                // 2. 行動履歴タイムライン
                Row(
                  children: [
                    const Icon(Icons.history_rounded, size: 20, color: Color(0xFF0F766E)),
                    const SizedBox(width: 6),
                    Text('$studentName の本日の通知履歴', style: const TextStyle(fontSize: 15, fontWeight: FontWeight.bold)),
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
                      final myChildNotes = allNotes.where((doc) {
                        final data = doc.data() as Map<String, dynamic>;
                        return data['studentName'] == null || data['studentName'] == studentName;
                      }).toList();

                      if (myChildNotes.isEmpty) {
                        return Center(child: Text('$studentName の通知履歴はまだありません', style: const TextStyle(fontSize: 12, color: Colors.grey)));
                      }
                      return ListView.builder(
                        itemCount: myChildNotes.length,
                        itemBuilder: (context, index) {
                          final note = myChildNotes[index].data() as Map<String, dynamic>;
                          return _buildTimelineItem(note, index == myChildNotes.length - 1);
                        },
                      );
                    },
                  ),
                ),

                const SizedBox(height: 16),

                // 3. 学校への持参なし連絡カード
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

    if (type == 'check') {
      icon = Icons.qr_code_rounded;
      color = Colors.purple;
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
                decoration: BoxDecoration(color: color.withOpacity(0.12), shape: BoxShape.circle),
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
                  Text(note['title'] ?? '', style: const TextStyle(fontWeight: FontWeight.bold, fontSize: 13)),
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

// ==========================================
// 3. 教員専用管理ダッシュボード
// ==========================================
class TeacherHomeScreen extends StatefulWidget {
  final List<Map<String, dynamic>> students;
  final Function(String, String) onStatusChanged;
  final VoidCallback onResetAll;
  final VoidCallback onLogout;

  const TeacherHomeScreen({
    super.key,
    required this.students,
    required this.onStatusChanged,
    required this.onResetAll,
    required this.onLogout,
  });

  @override
  State<TeacherHomeScreen> createState() => _TeacherHomeScreenState();
}

class _TeacherHomeScreenState extends State<TeacherHomeScreen> {
  String _filter = 'すべて';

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
                  '2年1組 提出用QRコード',
                  style: TextStyle(fontSize: 20, fontWeight: FontWeight.bold),
                ),
                const SizedBox(height: 12),
                const Text(
                  '生徒用アプリのカメラでこのQRコードを読み取ると、自動的に「提出済」に変わります。',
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

  @override
  Widget build(BuildContext context) {
    final total = widget.students.length;
    final int submittedCount = widget.students.where((s) => s['status'] == '提出済').length;
    final int unsubmittedCount = widget.students.where((s) => s['status'] == '未提出').length;
    final int noPhoneCount = widget.students.where((s) => s['status'] == '本日持参なし').length;
    final double progress = total == 0 ? 0 : (submittedCount + noPhoneCount) / total;

    final filteredStudents = _filter == 'すべて'
        ? widget.students
        : widget.students.where((s) => s['status'] == _filter).toList();

    return Column(
      children: [
        Container(
          padding: const EdgeInsets.fromLTRB(20, 20, 20, 22),
          decoration: const BoxDecoration(
            gradient: LinearGradient(
              colors: [Color(0xFF4C1D95), Color(0xFF7C3AED)],
              begin: Alignment.topLeft,
              end: Alignment.bottomRight,
            ),
            borderRadius: BorderRadius.only(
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
                    const Expanded(
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Text('教員専用 管理システム', style: TextStyle(color: Colors.white70, fontSize: 12)),
                          Text('2年1組 スマホ預かり状況', style: TextStyle(color: Colors.white, fontSize: 19, fontWeight: FontWeight.bold)),
                        ],
                      ),
                    ),
                    IconButton(
                      onPressed: widget.onResetAll,
                      tooltip: '全員を「未提出」にリセット',
                      icon: const Icon(Icons.refresh_rounded, color: Colors.white, size: 20),
                      style: IconButton.styleFrom(backgroundColor: Colors.white.withOpacity(0.15)),
                    ),
                    const SizedBox(width: 6),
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
                      tooltip: '切替',
                      icon: const Icon(Icons.logout_rounded, color: Colors.white, size: 20),
                      style: IconButton.styleFrom(backgroundColor: Colors.white.withOpacity(0.15)),
                    ),
                  ],
                ),
                const SizedBox(height: 18),
                Row(
                  children: [
                    _buildStatCard('提出済', submittedCount, const Color(0xFF10B981), Icons.check_circle),
                    const SizedBox(width: 10),
                    _buildStatCard('未提出', unsubmittedCount, const Color(0xFFEF4444), Icons.warning_rounded),
                    const SizedBox(width: 10),
                    _buildStatCard('持参なし', noPhoneCount, Colors.grey.shade300, Icons.remove_circle),
                  ],
                ),
                const SizedBox(height: 14),
                Row(
                  children: [
                    const Text('朝の回収確認率', style: TextStyle(color: Colors.white70, fontSize: 12)),
                    const Spacer(),
                    Text('${(progress * 100).toInt()}% 完了 (${submittedCount + noPhoneCount}/$total名)',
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
        Padding(
          padding: const EdgeInsets.fromLTRB(16, 14, 16, 6),
          child: SingleChildScrollView(
            scrollDirection: Axis.horizontal,
            child: Row(
              children: ['すべて', '未提出', '提出済', '本日持参なし'].map((label) {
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
              final status = student['status'] ?? '未提出';

              return Container(
                margin: const EdgeInsets.only(bottom: 10),
                decoration: BoxDecoration(
                  color: Colors.white,
                  borderRadius: BorderRadius.circular(18),
                  boxShadow: [
                    BoxShadow(color: Colors.black.withOpacity(0.03), blurRadius: 8, offset: const Offset(0, 2)),
                  ],
                ),
                child: ListTile(
                  contentPadding: const EdgeInsets.symmetric(horizontal: 16, vertical: 6),
                  leading: CircleAvatar(
                    radius: 22,
                    backgroundColor: const Color(0xFFEDE9FE),
                    child: Text(
                      docId,
                      style: const TextStyle(color: Color(0xFF5B21B6), fontWeight: FontWeight.bold, fontSize: 16),
                    ),
                  ),
                  title: Text(student['name'] ?? '', style: const TextStyle(fontWeight: FontWeight.bold, fontSize: 16)),
                  subtitle: Row(
                    children: [
                      Icon(Icons.location_on, size: 13, color: Colors.grey.shade500),
                      const SizedBox(width: 3),
                      Text(student['gpsStatus'] ?? '', style: TextStyle(fontSize: 12, color: Colors.grey.shade600)),
                    ],
                  ),
                  trailing: _buildStatusBadge(status),
                  onTap: () => _showStatusChangeSheet(context, docId, student['name'] ?? ''),
                ),
              );
            },
          ),
        ),
      ],
    );
  }

  Widget _buildStatCard(String label, int count, Color accentColor, IconData icon) {
    return Expanded(
      child: Container(
        padding: const EdgeInsets.symmetric(vertical: 12, horizontal: 10),
        decoration: BoxDecoration(
          color: Colors.white.withOpacity(0.14),
          borderRadius: BorderRadius.circular(16),
        ),
        child: Column(
          children: [
            Row(
              mainAxisAlignment: MainAxisAlignment.center,
              children: [
                Icon(icon, color: accentColor, size: 15),
                const SizedBox(width: 4),
                Text(label, style: const TextStyle(color: Colors.white, fontSize: 12)),
              ],
            ),
            const SizedBox(height: 4),
            Text('$count名', style: const TextStyle(color: Colors.white, fontSize: 22, fontWeight: FontWeight.bold)),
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
      padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 6),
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
              Text('$name のステータスを手動変更', style: const TextStyle(fontWeight: FontWeight.bold, fontSize: 17)),
              const SizedBox(height: 12),
              ListTile(
                leading: const CircleAvatar(backgroundColor: Color(0xFFD1FAE5), child: Icon(Icons.check, color: Color(0xFF065F46))),
                title: const Text('提出済にする', style: TextStyle(fontWeight: FontWeight.bold)),
                onTap: () {
                  widget.onStatusChanged(docId, '提出済');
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
            ],
          ),
        ),
      ),
    );
  }
}