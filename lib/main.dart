import 'dart:convert';
import 'package:flutter/material.dart';
import 'package:flutter_webrtc/flutter_webrtc.dart';
import 'package:permission_handler/permission_handler.dart';
import 'package:qr_flutter/qr_flutter.dart';
import 'package:mobile_scanner/mobile_scanner.dart';

void main() => runApp(const BabyMonitorApp());

class BabyMonitorApp extends StatelessWidget {
  const BabyMonitorApp({super.key});
  @override
  Widget build(BuildContext context) => MaterialApp(
    title: 'Güvenli Bebek Kamera',
    debugShowCheckedModeBanner: false,
    theme: ThemeData(colorSchemeSeed: const Color(0xFF477C78), useMaterial3: true),
    home: const HomePage(),
  );
}

class HomePage extends StatefulWidget {
  const HomePage({super.key});
  @override
  State<HomePage> createState() => _HomePageState();
}

class _HomePageState extends State<HomePage> {
  String? role;
  String status = 'Henüz bağlantı kurulmadı';
  String? signal;
  RTCPeerConnection? peer;
  MediaStream? localStream;
  final RTCVideoRenderer localRenderer = RTCVideoRenderer();
  final RTCVideoRenderer remoteRenderer = RTCVideoRenderer();
  final TextEditingController pastedSignal = TextEditingController();
  bool busy = false;

  @override
  void initState() {
    super.initState();
    _initializeRenderers();
  }

  Future<void> _initializeRenderers() async {
    await localRenderer.initialize();
    await remoteRenderer.initialize();
  }

  @override
  void dispose() {
    peer?.close();
    localStream?.dispose();
    localRenderer.dispose();
    remoteRenderer.dispose();
    pastedSignal.dispose();
    super.dispose();
  }

  Future<bool> askPermissions({required bool camera}) async {
    final requests = <Permission>[Permission.microphone];
    if (camera) requests.add(Permission.camera);
    final result = await requests.request();
    return result.values.every((s) => s.isGranted);
  }

  Future<RTCPeerConnection> createPeer() async {
    final pc = await createPeerConnection({
      'iceServers': [
        {'urls': 'stun:stun.l.google.com:19302'}
      ],
      'sdpSemantics': 'unified-plan',
    });
    pc.onIceConnectionState = (state) {
      if (mounted) setState(() => status = 'ICE bağlantısı: $state');
    };
    pc.onTrack = (event) {
      if (event.streams.isNotEmpty) {
        remoteRenderer.srcObject = event.streams.first;
        if (mounted) setState(() => status = 'Uzak görüntü/ses alınıyor');
      }
    };
    peer = pc;
    return pc;
  }

  Future<void> startCameraOffer() async {
    if (!await askPermissions(camera: true)) {
      setState(() => status = 'Kamera ve mikrofon izinleri gerekli.');
      return;
    }
    setState(() { busy = true; status = 'Kamera hazırlanıyor...'; role = 'camera'; });
    try {
      localStream = await navigator.mediaDevices.getUserMedia({
        'audio': true,
        'video': {
          'facingMode': 'environment',
          'width': {'ideal': 1280},
          'height': {'ideal': 720},
          'frameRate': {'ideal': 20, 'max': 24},
        }
      });
      localRenderer.srcObject = localStream;
      final pc = await createPeer();
      for (final track in localStream!.getTracks()) {
        await pc.addTrack(track, localStream!);
      }
      final offer = await pc.createOffer();
      await pc.setLocalDescription(offer);
      await Future.delayed(const Duration(seconds: 3));
      final desc = await pc.getLocalDescription();
      signal = jsonEncode({'type': 'offer', 'sdp': desc?.sdp});
      setState(() => status = 'Kamera açık. Teklif kodunu izleme telefonuna aktarın.');
    } catch (e) {
      setState(() => status = 'Kamera başlatılamadı: $e');
    } finally {
      setState(() => busy = false);
    }
  }

  Future<void> acceptAnswer(String raw) async {
    try {
      final data = jsonDecode(raw) as Map<String, dynamic>;
      if (data['type'] != 'answer' || data['sdp'] == null) {
        setState(() => status = 'Geçerli bir yanıt kodu değil.');
        return;
      }
      await peer?.setRemoteDescription(RTCSessionDescription(data['sdp'], 'answer'));
      setState(() => status = 'Yanıt uygulandı; bağlantı kuruluyor.');
    } catch (e) {
      setState(() => status = 'Kod okunamadı: $e');
    }
  }

  Future<void> startViewer() async {
    if (!await askPermissions(camera: false)) {
      setState(() => status = 'Mikrofon izni gerekli.');
      return;
    }
    setState(() { busy = true; role = 'viewer'; status = 'Kamera teklifini okutun.'; });
    try {
      final pc = await createPeer();
      pc.onTrack = (event) {
        if (event.streams.isNotEmpty) remoteRenderer.srcObject = event.streams.first;
        if (mounted) setState(() => status = 'Canlı bağlantı etkin');
      };
      await pc.addTransceiver(kind: RTCRtpMediaType.RTCRtpMediaTypeAudio, init: RTCRtpTransceiverInit(direction: TransceiverDirection.SendRecv));
      await pc.addTransceiver(kind: RTCRtpMediaType.RTCRtpMediaTypeVideo, init: RTCRtpTransceiverInit(direction: TransceiverDirection.RecvOnly));
      final offerRaw = await Navigator.push<String>(context, MaterialPageRoute(builder: (_) => const ScanPage()));
      if (offerRaw == null) return;
      final offer = jsonDecode(offerRaw);
      await pc.setRemoteDescription(RTCSessionDescription(offer['sdp'], 'offer'));
      final answer = await pc.createAnswer();
      await pc.setLocalDescription(answer);
      await Future.delayed(const Duration(seconds: 3));
      final desc = await pc.getLocalDescription();
      signal = jsonEncode({'type': 'answer', 'sdp': desc?.sdp});
      setState(() => status = 'Yanıt kodunu kamera telefonunda okutun.');
    } catch (e) {
      setState(() => status = 'İzleme başlatılamadı: $e');
    } finally {
      setState(() => busy = false);
    }
  }

  Future<void> scanAnswer() async {
    final raw = await Navigator.push<String>(context, MaterialPageRoute(builder: (_) => const ScanPage()));
    if (raw != null) await acceptAnswer(raw);
  }

  Future<void> stopAll() async {
    await peer?.close(); peer = null;
    localStream?.getTracks().forEach((track) {
      track.stop();
    });
    await localStream?.dispose(); localStream = null;
    localRenderer.srcObject = null; remoteRenderer.srcObject = null;
    if (mounted) {
      setState(() {
        signal = null;
        role = null;
        status = 'Bağlantı durduruldu';
      });
    }
  }

  @override
  Widget build(BuildContext context) {
    final isCamera = role == 'camera';
    return Scaffold(
      appBar: AppBar(title: const Text('Güvenli Bebek Kamera')),
      body: ListView(padding: const EdgeInsets.all(16), children: [
        Card(child: Padding(padding: const EdgeInsets.all(16), child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
          const Text('Cihaz durumu', style: TextStyle(fontWeight: FontWeight.bold)),
          const SizedBox(height: 8),
          Text(status),
          const SizedBox(height: 8),
          const Text('Bu ön sürümde eşleştirme QR kodları iki cihaz arasında elle aktarılır. Uygulama kapalıyken uzaktan kamera başlatma desteklenmez.', style: TextStyle(fontSize: 12)),
        ]))),
        const SizedBox(height: 12),
        if (role == null) ...[
          FilledButton.icon(onPressed: busy ? null : startCameraOffer, icon: const Icon(Icons.videocam), label: const Text('Bu telefonu kamera yap')),
          const SizedBox(height: 8),
          OutlinedButton.icon(onPressed: busy ? null : startViewer, icon: const Icon(Icons.visibility), label: const Text('Bu telefonu izleyici yap')),
        ],
        if (role != null) ...[
          if (isCamera) _videoBox('Kamera önizlemesi', localRenderer),
          _videoBox('Karşı cihaz', remoteRenderer),
          if (signal != null) Card(child: Padding(padding: const EdgeInsets.all(12), child: Column(children: [
            const Text('Eşleştirme QR kodu'),
            const SizedBox(height: 8),
            QrImageView(data: signal!, size: 230),
            SelectableText(signal!, style: const TextStyle(fontSize: 9)),
            const SizedBox(height: 8),
            const Text('Diğer telefonda bu QR kodu okutun.', style: TextStyle(fontSize: 12)),
          ]))),
          if (isCamera && peer != null) OutlinedButton(onPressed: scanAnswer, child: const Text('İzleyici yanıtını okut')),
          if (!isCamera && signal != null) const Text('Şimdi bu telefondaki yanıt QR kodunu kamera telefonuna okutun.'),
          const SizedBox(height: 8),
          FilledButton.tonalIcon(onPressed: stopAll, icon: const Icon(Icons.stop), label: const Text('Bağlantıyı ve kamerayı durdur')),
        ],
        if (busy) const Center(child: Padding(padding: EdgeInsets.all(20), child: CircularProgressIndicator())),
        const SizedBox(height: 16),
        const Text('Güvenlik notu: Eşleştirme kodları oturum bilgisi içerir; yalnızca kendi cihazlarınız arasında paylaşın. Bu prototipte TURN yedeği ve otomatik yeniden bağlanma bulunmaz.', style: TextStyle(fontSize: 12)),
      ]),
    );
  }

  Widget _videoBox(String title, RTCVideoRenderer renderer) => Card(
    child: Padding(padding: const EdgeInsets.all(8), child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
      Text(title, style: const TextStyle(fontWeight: FontWeight.bold)),
      const SizedBox(height: 6),
      SizedBox(height: 220, child: RTCVideoView(renderer, objectFit: RTCVideoViewObjectFit.RTCVideoViewObjectFitCover)),
    ])),
  );
}

class ScanPage extends StatelessWidget {
  const ScanPage({super.key});
  @override
  Widget build(BuildContext context) => Scaffold(
    appBar: AppBar(title: const Text('QR kodu okut')),
    body: MobileScanner(onDetect: (capture) {
      final value = capture.barcodes.firstOrNull?.rawValue;
      if (value != null && context.mounted) Navigator.pop(context, value);
    }),
  );
}
