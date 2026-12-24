import 'dart:async';
import 'dart:convert';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_webrtc/flutter_webrtc.dart';
import 'package:permission_handler/permission_handler.dart';
import 'package:qr_flutter/qr_flutter.dart';
import 'package:mobile_scanner/mobile_scanner.dart';
import 'package:wakelock_plus/wakelock_plus.dart';
import 'package:flutter_foreground_task/flutter_foreground_task.dart';

void main() {
  WidgetsFlutterBinding.ensureInitialized();
  FlutterForegroundTask.initCommunicationPort();
  runApp(const BabyMonitorApp());
}

class BabyMonitorApp extends StatelessWidget {
  const BabyMonitorApp({super.key});

  @override
  Widget build(BuildContext context) => MaterialApp(
        title: 'Güvenli Bebek Kamera',
        debugShowCheckedModeBanner: false,
        theme: ThemeData(
          colorSchemeSeed: const Color(0xFF477C78),
          useMaterial3: true,
        ),
        home: const HomePage(),
      );
}

/// Ön plan servisi için görev işleyici (kamera açık kalması için)
@pragma('vm:entry-point')
void startForegroundCallback() {
  FlutterForegroundTask.setTaskHandler(_CameraTaskHandler());
}

class _CameraTaskHandler extends TaskHandler {
  @override
  Future<void> onStart(DateTime timestamp, TaskStarter starter) async {}

  @override
  void onRepeatEvent(DateTime timestamp) {}

  @override
  Future<void> onDestroy(DateTime timestamp) async {}

  @override
  void onReceiveData(Object data) {}
}

class HomePage extends StatefulWidget {
  const HomePage({super.key});

  @override
  State<HomePage> createState() => _HomePageState();
}

class _HomePageState extends State<HomePage> with WidgetsBindingObserver {
  String? role;
  String status = 'Henüz bağlantı kurulmadı';
  String? signal;
  RTCPeerConnection? peer;
  MediaStream? localStream;
  final RTCVideoRenderer localRenderer = RTCVideoRenderer();
  final RTCVideoRenderer remoteRenderer = RTCVideoRenderer();
  final TextEditingController pastedSignal = TextEditingController();
  bool busy = false;
  bool screenOn = false;
  Timer? _statusTimer;
  String iceState = '-';
  String gatherState = '-';

  // Daha güvenilir STUN listesi (Google + alternatifler)
  static const List<Map<String, dynamic>> iceServers = [
    {'urls': 'stun:stun.l.google.com:19302'},
    {'urls': 'stun:stun1.l.google.com:19302'},
    {'urls': 'stun:stun2.l.google.com:19302'},
    {'urls': 'stun:stun.cloudflare.com:3478'},
  ];

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    _initRenderers();
    _initForegroundTask();
  }

  Future<void> _initRenderers() async {
    await localRenderer.initialize();
    await remoteRenderer.initialize();
  }

  void _initForegroundTask() {
    FlutterForegroundTask.init(
      androidNotificationOptions: AndroidNotificationOptions(
        channelId: 'bebek_kamera_channel',
        channelName: 'Bebek Kamera',
        channelDescription: 'Kamera yayınını açık tutar',
        channelImportance: NotificationChannelImportance.LOW,
        priority: NotificationPriority.LOW,
      ),
      iosNotificationOptions: const IOSNotificationOptions(),
      foregroundTaskOptions: ForegroundTaskOptions(
        eventAction: ForegroundTaskEventAction.repeat(15000),
        autoRunOnBoot: false,
        autoRunOnMyPackageReplaced: false,
        allowWakeLock: true,
        allowWifiLock: true,
      ),
    );
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    // Kamera rolündeyken arka plana geçince bilgilendir
    if (role == 'camera' && state == AppLifecycleState.paused) {
      setState(() {
        status = 'Uygulama arka planda. MIUI pil optimizasyonu uygulamayı öldürebilir. '
            'Ayarlar > Uygulamalar > Güvenli Bebek Kamera > Pil > Kısıtlama yok seçin.';
      });
    }
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    _statusTimer?.cancel();
    _cleanup();
    localRenderer.dispose();
    remoteRenderer.dispose();
    pastedSignal.dispose();
    super.dispose();
  }

  Future<void> _cleanup() async {
    await peer?.close();
    peer = null;
    localStream?.getTracks().forEach((t) => t.stop());
    await localStream?.dispose();
    localStream = null;
    localRenderer.srcObject = null;
    remoteRenderer.srcObject = null;
    if (screenOn) {
      await WakelockPlus.disable();
      screenOn = false;
    }
    await FlutterForegroundTask.stopService();
  }

  Future<bool> askPermissions({required bool camera}) async {
    final requests = <Permission>[
      Permission.microphone,
      Permission.notification, // Android 13+ bildirim izni
    ];
    if (camera) {
      requests.add(Permission.camera);
    }

    final statuses = await requests.request();
    final allGranted = statuses.values.every((s) => s.isGranted);

    if (!allGranted) {
      // Kalıcı reddedilmişse ayarlara yönlendir
      final permanentlyDenied = statuses.values.any((s) => s.isPermanentlyDenied);
      if (permanentlyDenied && mounted) {
        final go = await showDialog<bool>(
          context: context,
          builder: (ctx) => AlertDialog(
            title: const Text('İzin gerekli'),
            content: const Text(
              'Kamera / mikrofon / bildirim izinleri verilmedi. '
              'Uygulama ayarlarından izinleri açmanız gerekiyor.\n\n'
              'Redmi/MIUI: Ayarlar → Uygulamalar → Güvenli Bebek Kamera → İzinler',
            ),
            actions: [
              TextButton(onPressed: () => Navigator.pop(ctx, false), child: const Text('İptal')),
              FilledButton(onPressed: () => Navigator.pop(ctx, true), child: const Text('Ayarlara git')),
            ],
          ),
        );
        if (go == true) await openAppSettings();
      }
    }
    return allGranted;
  }

  Future<RTCPeerConnection> createPeer() async {
    final pc = await createPeerConnection({
      'iceServers': iceServers,
      'sdpSemantics': 'unified-plan',
      'iceCandidatePoolSize': 10,
    });

    pc.onIceConnectionState = (state) {
      iceState = state.toString();
      if (!mounted) return;
      setState(() {
        switch (state) {
          case RTCIceConnectionState.RTCIceConnectionStateConnected:
          case RTCIceConnectionState.RTCIceConnectionStateCompleted:
            status = 'Bağlantı kuruldu ✓  (ICE: $state)';
            break;
          case RTCIceConnectionState.RTCIceConnectionStateFailed:
            status = 'Bağlantı başarısız. Aynı Wi-Fi ağında deneyin veya her iki cihaz da mobil veri kullanıyorsa bağlantı kurulamayabilir (TURN yok).';
            break;
          case RTCIceConnectionState.RTCIceConnectionStateDisconnected:
            status = 'Bağlantı koptu, yeniden deneniyor...';
            break;
          case RTCIceConnectionState.RTCIceConnectionStateChecking:
            status = 'Bağlantı kontrol ediliyor...';
            break;
          default:
            status = 'ICE durumu: $state';
        }
      });
    };

    pc.onIceGatheringState = (state) {
      gatherState = state.toString();
      if (mounted) setState(() {});
    };

    pc.onTrack = (event) {
      if (event.streams.isNotEmpty) {
        remoteRenderer.srcObject = event.streams.first;
        if (mounted) setState(() => status = 'Canlı görüntü/ses alınıyor');
      }
    };

    pc.onConnectionState = (state) {
      if (mounted) {
        setState(() {
          if (state == RTCPeerConnectionState.RTCPeerConnectionStateFailed) {
            status = 'Peer bağlantısı başarısız. Ağ engeli olabilir.';
          }
        });
      }
    };

    peer = pc;
    return pc;
  }

  /// ICE gathering tamamlanana kadar bekle (QR için zorunlu)
  Future<RTCSessionDescription?> _waitForIceGathering(RTCPeerConnection pc, {int timeoutSec = 12}) async {
    if (pc.iceGatheringState == RTCIceGatheringState.RTCIceGatheringStateComplete) {
      return pc.getLocalDescription();
    }

    final completer = Completer<void>();
    late void Function(RTCIceGatheringState) handler;

    handler = (state) {
      if (state == RTCIceGatheringState.RTCIceGatheringStateComplete && !completer.isCompleted) {
        completer.complete();
      }
    };

    pc.onIceGatheringState = (state) {
      gatherState = state.toString();
      if (mounted) setState(() {});
      handler(state);
    };

    // Zaten complete olabilir
    if (pc.iceGatheringState == RTCIceGatheringState.RTCIceGatheringStateComplete) {
      return pc.getLocalDescription();
    }

    try {
      await completer.future.timeout(Duration(seconds: timeoutSec));
    } on TimeoutException {
      // Timeout olsa bile mevcut description'ı al (kısmi candidate ile de çalışabilir)
      if (mounted) {
        setState(() => status = 'ICE toplama zaman aşımı, mevcut adaylarla devam ediliyor...');
      }
    }

    return pc.getLocalDescription();
  }

  Future<void> startCameraOffer() async {
    if (!await askPermissions(camera: true)) {
      setState(() => status = 'Kamera ve mikrofon izinleri gerekli.');
      return;
    }

    setState(() {
      busy = true;
      status = 'Kamera hazırlanıyor...';
      role = 'camera';
      signal = null;
    });

    try {
      // Ekranı açık tut
      await WakelockPlus.enable();
      screenOn = true;

      // Ön plan servisi başlat (MIUI arka plan öldürmesini azaltır)
      await _startForegroundService();

      // Düşük kaynaklı ayarlar (eski telefonlar + stabilite)
      localStream = await navigator.mediaDevices.getUserMedia({
        'audio': {
          'echoCancellation': true,
          'noiseSuppression': true,
          'autoGainControl': true,
        },
        'video': {
          'facingMode': 'environment', // arka kamera
          'width': {'ideal': 960, 'max': 1280},
          'height': {'ideal': 540, 'max': 720},
          'frameRate': {'ideal': 15, 'max': 20},
        },
      });

      localRenderer.srcObject = localStream;

      final pc = await createPeer();

      for (final track in localStream!.getTracks()) {
        await pc.addTrack(track, localStream!);
      }

      final offer = await pc.createOffer({
        'offerToReceiveAudio': true,
        'offerToReceiveVideo': false,
      });
      await pc.setLocalDescription(offer);

      setState(() => status = 'Ağ adayları toplanıyor (ICE)...');

      final desc = await _waitForIceGathering(pc);
      if (desc?.sdp == null) {
        throw Exception('SDP oluşturulamadı');
      }

      signal = jsonEncode({
        'type': 'offer',
        'sdp': desc!.sdp,
        'v': 2,
      });

      setState(() {
        status = 'Kamera açık. Aşağıdaki QR kodu izleyici telefona okutun.';
      });
    } catch (e, st) {
      debugPrint('startCameraOffer error: $e\n$st');
      setState(() => status = 'Kamera başlatılamadı: $e');
      await _cleanup();
      role = null;
    } finally {
      if (mounted) setState(() => busy = false);
    }
  }

  Future<void> _startForegroundService() async {
    if (await FlutterForegroundTask.isRunningService) return;

    final result = await FlutterForegroundTask.startService(
      serviceId: 256,
      notificationTitle: 'Bebek Kamera çalışıyor',
      notificationText: 'Yayın aktif – uygulamayı kapatmayın',
      notificationIcon: null,
      callback: startForegroundCallback,
    );

    if (result is ServiceRequestFailure) {
      debugPrint('Foreground service failed: ${result.error}');
    }
  }

  Future<void> acceptAnswer(String raw) async {
    try {
      final data = jsonDecode(raw) as Map<String, dynamic>;
      if (data['type'] != 'answer' || data['sdp'] == null) {
        setState(() => status = 'Geçerli bir yanıt kodu değil. İzleyici telefonundan üretilen QR\'ı okutun.');
        return;
      }
      if (peer == null) {
        setState(() => status = 'Önce kamera rolünü başlatın.');
        return;
      }
      await peer!.setRemoteDescription(RTCSessionDescription(data['sdp'] as String, 'answer'));
      setState(() => status = 'Yanıt uygulandı. Bağlantı kuruluyor...');
    } catch (e) {
      setState(() => status = 'Kod okunamadı: $e');
    }
  }

  Future<void> startViewer() async {
    if (!await askPermissions(camera: false)) {
      setState(() => status = 'Mikrofon izni gerekli (ses için).');
      return;
    }

    setState(() {
      busy = true;
      role = 'viewer';
      status = 'Kamera teklif QR kodunu okutun.';
      signal = null;
    });

    try {
      final pc = await createPeer();

      // İzleyici: video al, ses hem al hem gönder (karşılıklı konuşma için)
      await pc.addTransceiver(
        kind: RTCRtpMediaType.RTCRtpMediaTypeAudio,
        init: RTCRtpTransceiverInit(direction: TransceiverDirection.SendRecv),
      );
      await pc.addTransceiver(
        kind: RTCRtpMediaType.RTCRtpMediaTypeVideo,
        init: RTCRtpTransceiverInit(direction: TransceiverDirection.RecvOnly),
      );

      // İzleyici de mikrofon açabilir (bebek odasına ses göndermek için)
      try {
        final micStream = await navigator.mediaDevices.getUserMedia({
          'audio': true,
          'video': false,
        });
        for (final track in micStream.getAudioTracks()) {
          await pc.addTrack(track, micStream);
        }
      } catch (_) {
        // Mikrofon opsiyonel
      }

      final offerRaw = await Navigator.push<String>(
        context,
        MaterialPageRoute(builder: (_) => const ScanPage()),
      );
      if (offerRaw == null || !mounted) {
        setState(() {
          busy = false;
          role = null;
          status = 'İptal edildi';
        });
        return;
      }

      final offer = jsonDecode(offerRaw) as Map<String, dynamic>;
      if (offer['type'] != 'offer' || offer['sdp'] == null) {
        throw Exception('Geçersiz teklif QR kodu');
      }

      await pc.setRemoteDescription(RTCSessionDescription(offer['sdp'] as String, 'offer'));

      final answer = await pc.createAnswer();
      await pc.setLocalDescription(answer);

      setState(() => status = 'Yanıt adayları toplanıyor...');

      final desc = await _waitForIceGathering(pc);
      if (desc?.sdp == null) throw Exception('Yanıt SDP oluşturulamadı');

      signal = jsonEncode({
        'type': 'answer',
        'sdp': desc!.sdp,
        'v': 2,
      });

      setState(() => status = 'Yanıt hazır. Bu QR kodu şimdi kamera telefonuna okutun.');
    } catch (e, st) {
      debugPrint('startViewer error: $e\n$st');
      setState(() => status = 'İzleme başlatılamadı: $e');
      await _cleanup();
      role = null;
    } finally {
      if (mounted) setState(() => busy = false);
    }
  }

  Future<void> scanAnswer() async {
    final raw = await Navigator.push<String>(
      context,
      MaterialPageRoute(builder: (_) => const ScanPage()),
    );
    if (raw != null) await acceptAnswer(raw);
  }

  Future<void> pasteSignalAndAccept() async {
    final text = pastedSignal.text.trim();
    if (text.isEmpty) return;
    if (role == 'camera') {
      await acceptAnswer(text);
    } else {
      setState(() => status = 'Yapıştırma şu an sadece kamera tarafında yanıt için.');
    }
  }

  Future<void> stopAll() async {
    await _cleanup();
    if (mounted) {
      setState(() {
        signal = null;
        role = null;
        status = 'Bağlantı ve kamera durduruldu';
        iceState = '-';
        gatherState = '-';
      });
    }
  }

  @override
  Widget build(BuildContext context) {
    final isCamera = role == 'camera';

    return Scaffold(
      appBar: AppBar(
        title: const Text('Güvenli Bebek Kamera'),
        actions: [
          if (role != null)
            IconButton(
              tooltip: 'Durumu yenile',
              onPressed: () => setState(() {}),
              icon: const Icon(Icons.refresh),
            ),
        ],
      ),
      body: ListView(
        padding: const EdgeInsets.all(16),
        children: [
          // Durum kartı
          Card(
            child: Padding(
              padding: const EdgeInsets.all(16),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  const Text('Cihaz durumu', style: TextStyle(fontWeight: FontWeight.bold, fontSize: 16)),
                  const SizedBox(height: 8),
                  Text(status),
                  if (role != null) ...[
                    const SizedBox(height: 8),
                    Text('Rol: ${isCamera ? "Kamera (bebek telefonu)" : "İzleyici"}', style: const TextStyle(fontSize: 13)),
                    Text('ICE: $iceState', style: const TextStyle(fontSize: 12, color: Colors.grey)),
                    Text('Gather: $gatherState', style: const TextStyle(fontSize: 12, color: Colors.grey)),
                  ],
                  const SizedBox(height: 12),
                  const Text(
                    '• İki telefon mümkünse aynı Wi-Fi ağında olsun.\n'
                    '• Farklı operatör / CGNAT ağlarında bağlantı başarısız olabilir (TURN sunucusu yok).\n'
                    '• Uygulama kapalıyken uzaktan kamera açılmaz – kamera telefonunda uygulama açık kalmalı.\n'
                    '• Redmi/MIUI: Pil optimizasyonunu kapatın, arka plan kısıtlamasını kaldırın.',
                    style: TextStyle(fontSize: 12, height: 1.4),
                  ),
                ],
              ),
            ),
          ),

          const SizedBox(height: 12),

          // Rol seçimi
          if (role == null) ...[
            FilledButton.icon(
              onPressed: busy ? null : startCameraOffer,
              icon: const Icon(Icons.videocam),
              label: const Text('Bu telefonu KAMERA yap (bebek odası)'),
              style: FilledButton.styleFrom(minimumSize: const Size.fromHeight(48)),
            ),
            const SizedBox(height: 10),
            OutlinedButton.icon(
              onPressed: busy ? null : startViewer,
              icon: const Icon(Icons.visibility),
              label: const Text('Bu telefonu İZLEYİCİ yap'),
              style: OutlinedButton.styleFrom(minimumSize: const Size.fromHeight(48)),
            ),
            const SizedBox(height: 16),
            const Card(
              color: Color(0xFFFFF8E1),
              child: Padding(
                padding: EdgeInsets.all(12),
                child: Text(
                  'Kullanım sırası:\n'
                  '1. Bebek odasındaki telefonda "Kamera yap"\n'
                  '2. QR kodu izleyici telefona okut\n'
                  '3. İzleyici telefondaki yanıt QR\'ını kamera telefonuna okut\n'
                  '4. Bağlantı kurulunca görüntü gelir',
                  style: TextStyle(fontSize: 13, height: 1.4),
                ),
              ),
            ),
          ],

          // Aktif oturum
          if (role != null) ...[
            if (isCamera) _videoBox('Kamera önizlemesi (bu cihaz)', localRenderer),
            _videoBox(isCamera ? 'İzleyiciden gelen ses/görüntü' : 'Bebek kamerası', remoteRenderer),

            if (signal != null) ...[
              Card(
                child: Padding(
                  padding: const EdgeInsets.all(12),
                  child: Column(
                    children: [
                      Text(
                        isCamera ? 'Teklif QR kodu (izleyiciye okut)' : 'Yanıt QR kodu (kamera telefonuna okut)',
                        style: const TextStyle(fontWeight: FontWeight.bold),
                      ),
                      const SizedBox(height: 8),
                      QrImageView(
                        data: signal!,
                        size: 240,
                        errorCorrectionLevel: QrErrorCorrectLevel.M,
                      ),
                      const SizedBox(height: 8),
                      // QR çok uzun olursa yedek: metin kopyalama
                      SelectableText(
                        signal!,
                        style: const TextStyle(fontSize: 8),
                        maxLines: 4,
                      ),
                      const SizedBox(height: 4),
                      TextButton.icon(
                        onPressed: () {
                          Clipboard.setData(ClipboardData(text: signal!));
                          ScaffoldMessenger.of(context).showSnackBar(
                            const SnackBar(content: Text('Kod panoya kopyalandı')),
                          );
                        },
                        icon: const Icon(Icons.copy, size: 18),
                        label: const Text('Kodu kopyala (QR okunmazsa)'),
                      ),
                    ],
                  ),
                ),
              ),
            ],

            if (isCamera && peer != null) ...[
              const SizedBox(height: 8),
              OutlinedButton.icon(
                onPressed: scanAnswer,
                icon: const Icon(Icons.qr_code_scanner),
                label: const Text('İzleyici yanıt QR\'ını okut'),
                style: OutlinedButton.styleFrom(minimumSize: const Size.fromHeight(44)),
              ),
              const SizedBox(height: 8),
              // Manuel yapıştırma (QR çok büyükse veya kamera sorunu)
              TextField(
                controller: pastedSignal,
                decoration: const InputDecoration(
                  labelText: 'veya yanıt kodunu yapıştır',
                  border: OutlineInputBorder(),
                  isDense: true,
                ),
                maxLines: 3,
                style: const TextStyle(fontSize: 11),
              ),
              const SizedBox(height: 6),
              TextButton(
                onPressed: pasteSignalAndAccept,
                child: const Text('Yapıştırılan kodu uygula'),
              ),
            ],

            if (!isCamera && signal != null)
              const Padding(
                padding: EdgeInsets.symmetric(vertical: 8),
                child: Text(
                  'Şimdi bu yanıttaki QR kodu kamera telefonunda "İzleyici yanıtını okut" ile tarayın.',
                  style: TextStyle(fontSize: 13),
                ),
              ),

            const SizedBox(height: 12),
            FilledButton.tonalIcon(
              onPressed: stopAll,
              icon: const Icon(Icons.stop),
              label: const Text('Bağlantıyı ve kamerayı durdur'),
              style: FilledButton.styleFrom(minimumSize: const Size.fromHeight(48)),
            ),
          ],

          if (busy)
            const Center(
              child: Padding(
                padding: EdgeInsets.all(24),
                child: CircularProgressIndicator(),
              ),
            ),

          const SizedBox(height: 20),
          const Text(
            'Güvenlik: Eşleştirme kodları oturum bilgisi içerir. Sadece kendi cihazlarınız arasında paylaşın. '
            'Bu sürümde TURN yedeği ve otomatik yeniden bağlanma yoktur. '
            'Uygulama kapatılırsa veya MIUI tarafından öldürülürse yayın kesilir.',
            style: TextStyle(fontSize: 11, color: Colors.grey, height: 1.35),
          ),
        ],
      ),
    );
  }

  Widget _videoBox(String title, RTCVideoRenderer renderer) {
    return Card(
      margin: const EdgeInsets.only(bottom: 10),
      child: Padding(
        padding: const EdgeInsets.all(8),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text(title, style: const TextStyle(fontWeight: FontWeight.bold)),
            const SizedBox(height: 6),
            ClipRRect(
              borderRadius: BorderRadius.circular(8),
              child: SizedBox(
                height: 220,
                width: double.infinity,
                child: RTCVideoView(
                  renderer,
                  objectFit: RTCVideoViewObjectFit.RTCVideoViewObjectFitCover,
                  mirror: false,
                ),
              ),
            ),
          ],
        ),
      ),
    );
  }
}

class ScanPage extends StatefulWidget {
  const ScanPage({super.key});

  @override
  State<ScanPage> createState() => _ScanPageState();
}

class _ScanPageState extends State<ScanPage> {
  bool _handled = false;
  final MobileScannerController _controller = MobileScannerController(
    detectionSpeed: DetectionSpeed.normal,
    facing: CameraFacing.back,
  );

  @override
  void dispose() {
    _controller.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      appBar: AppBar(
        title: const Text('QR kodu okut'),
        actions: [
          IconButton(
            icon: const Icon(Icons.flash_on),
            onPressed: () => _controller.toggleTorch(),
          ),
        ],
      ),
      body: Stack(
        children: [
          MobileScanner(
            controller: _controller,
            onDetect: (capture) {
              if (_handled) return;
              final value = capture.barcodes.firstOrNull?.rawValue;
              if (value != null && value.contains('"sdp"') && context.mounted) {
                _handled = true;
                Navigator.pop(context, value);
              }
            },
          ),
          // Ortadaki çerçeve
          Center(
            child: Container(
              width: 260,
              height: 260,
              decoration: BoxDecoration(
                border: Border.all(color: Colors.white70, width: 2),
                borderRadius: BorderRadius.circular(12),
              ),
            ),
          ),
          const Positioned(
            bottom: 40,
            left: 20,
            right: 20,
            child: Text(
              'QR kodu çerçeve içine getirin.\nOkunmazsa diğer telefonda "Kodu kopyala" ile metni paylaşabilirsiniz.',
              textAlign: TextAlign.center,
              style: TextStyle(color: Colors.white, fontSize: 13, shadows: [Shadow(blurRadius: 4)]),
            ),
          ),
        ],
      ),
    );
  }
}
