import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';
import 'package:flutter/foundation.dart';
import 'package:flutter_webrtc/flutter_webrtc.dart';
import 'package:record/record.dart';
import 'package:camera/camera.dart';
import 'package:path_provider/path_provider.dart';
import 'package:http/http.dart' as http;
import '../config/app_config.dart';

// ── Clip type prefix ─────────────────────────────────────────────────────────
// First byte of every data-channel message identifies the payload type.
const int kClipAudio = 0x01;
const int kClipVideo = 0x02;

enum ClipType { audio, video }

class DeliveryClip {
  final ClipType type;
  final Uint8List bytes; // raw payload without the 1-byte prefix
  const DeliveryClip({required this.type, required this.bytes});
}

/// Current PTT send mode (audio or video).
enum PttMode { audio, video }

/// Delivery button state machine (one per physical/callback delivery card).
enum DeliveryButtonState {
  idle,        // "Delivery" — no agent picked yet
  pending,     // pulsing — agent assigned, waiting for agent_ready
  talk,        // "🎤 Hold to Talk" — WebRTC connected
  hasMessage,  // "📨 Message" + "🎤 Hold to Talk"
}

// ─────────────────────────────────────────────────────────────────────────────

/// Manages one walkie-talkie session for a physical/callback delivery.
///
/// Roles:
///   buyer  → WebRTC caller  (creates data channel + posts offer)
///   agent  → WebRTC answerer (receives offer, creates answer)
///
/// chainz2 = signaling relay only (SDP + ICE).
/// Audio/video clips travel P2P via RTCDataChannel after handshake.
///
/// Video locking rule:
///   pr.physical_plus agents are locked to video (no opt-out).
///   All other participants default to audio and can opt in to video.
class DeliveryCallService extends ChangeNotifier {
  final String dropTxnId;
  final String localRole;  // 'buyer' | 'agent'
  final String category;   // pr.physical_plus | pu.physical_plus | pu.callback …

  DeliveryCallService({
    required this.dropTxnId,
    required this.localRole,
    this.category = '',
  });

  // ── State ─────────────────────────────────────────────────────────────────

  RTCPeerConnection? _pc;
  RTCDataChannel?   _dc;
  final Record _recorder = Record();
  CameraController?   _camera;

  bool         isRecording = false;
  bool         isConnected = false;
  DeliveryClip? lastReceivedClip;

  Timer? _signalingTimer;
  bool   _signalingDone = false;

  // Callbacks
  VoidCallback? onConnected;
  VoidCallback? onClipReceived;

  // ── Video lock rule ───────────────────────────────────────────────────────

  /// Agents locked to video (no opt-out toggle):
  ///   - pr.physical_plus  (private physical — show product)
  ///   - pu.callback       (callback — confirm visit/location)
  bool get isVideoLocked =>
      localRole == 'agent' &&
      (category == 'pr.physical_plus' || category == 'pu.callback');

  PttMode _pttMode = PttMode.audio;

  PttMode get pttMode => isVideoLocked ? PttMode.video : _pttMode;

  set pttMode(PttMode m) {
    if (isVideoLocked) return;
    _pttMode = m;
    notifyListeners();
  }

  // ── Init ──────────────────────────────────────────────────────────────────

  Future<void> init() async {
    final config = {
      'iceServers': [
        {'urls': 'stun:stun.l.google.com:19302'},
        {'urls': 'stun:stun1.l.google.com:19302'},
      ],
    };

    _pc = await createPeerConnection(config);

    if (localRole == 'buyer') {
      final dcInit = RTCDataChannelInit()..ordered = true;
      _dc = await _pc!.createDataChannel('voice', dcInit);
      _setupDataChannel(_dc!);
    } else {
      _pc!.onDataChannel = (ch) {
        _dc = ch;
        _setupDataChannel(ch);
      };
    }

    _pc!.onIceCandidate = (c) {
      if (c.candidate != null) {
        _postSignal('ice_candidate', {
          'candidate':     c.candidate,
          'sdpMid':        c.sdpMid,
          'sdpMLineIndex': c.sdpMLineIndex,
        });
      }
    };

    _pc!.onIceConnectionState = (state) {
      if (state == RTCIceConnectionState.RTCIceConnectionStateConnected ||
          state == RTCIceConnectionState.RTCIceConnectionStateCompleted) {
        isConnected    = true;
        _signalingDone = true;
        notifyListeners();
        onConnected?.call();
        // pr.physical_plus agents auto-start camera on connect
        if (isVideoLocked) _initCamera();
      }
    };

    if (localRole == 'buyer') {
      final offer = await _pc!.createOffer({});
      await _pc!.setLocalDescription(offer);
      await _postSignal('offer', {'sdp': offer.sdp, 'type': offer.type});
    }

    _signalingTimer = Timer.periodic(
      const Duration(seconds: 2),
      (_) { if (!_signalingDone) _pollSignals(); },
    );
  }

  // ── Data channel ──────────────────────────────────────────────────────────

  void _setupDataChannel(RTCDataChannel ch) {
    ch.onMessage = (msg) {
      if (msg.isBinary && msg.binary.isNotEmpty) {
        final prefix  = msg.binary[0];
        final payload = msg.binary.sublist(1);
        lastReceivedClip = DeliveryClip(
          type:  prefix == kClipVideo ? ClipType.video : ClipType.audio,
          bytes: payload,
        );
        notifyListeners();
        onClipReceived?.call();
      }
    };
    ch.onDataChannelState = (state) {
      if (state == RTCDataChannelState.RTCDataChannelOpen) {
        isConnected = true;
        if (isVideoLocked) _initCamera();
        notifyListeners();
      }
    };
  }

  // ── Camera ────────────────────────────────────────────────────────────────

  Future<void> _initCamera() async {
    if (_camera != null) return;
    try {
      final cams = await availableCameras();
      if (cams.isEmpty) return;
      _camera = CameraController(
        cams.first,
        ResolutionPreset.medium,
        enableAudio: true,
      );
      await _camera!.initialize();
      notifyListeners();
    } catch (e) {
      debugPrint('❌ Camera init: $e');
    }
  }

  Future<void> enableVideoMode() async {
    pttMode = PttMode.video;
    await _initCamera();
  }

  void disableVideoMode() => pttMode = PttMode.audio;

  CameraController? get cameraController => _camera;

  // ── PTT ───────────────────────────────────────────────────────────────────

  Future<void> startPTT() async {
    if (isRecording) return;
    isRecording = true;
    notifyListeners();
    if (pttMode == PttMode.video) {
      if (_camera == null || !_camera!.value.isInitialized) await _initCamera();
      await _camera?.startVideoRecording();
    } else {
      final dir  = await getTemporaryDirectory();
      final path = '${dir.path}/ptt_${DateTime.now().millisecondsSinceEpoch}.m4a';
      await _recorder.start(
        path: path,
        encoder: AudioEncoder.aacLc,
        samplingRate: 16000,
      );
    }
  }

  Future<void> stopAndSendPTT() async {
    if (!isRecording) return;
    isRecording = false;
    notifyListeners();

    if (pttMode == PttMode.video) {
      final file = await _camera?.stopVideoRecording();
      if (file == null) return;
      final raw    = await File(file.path).readAsBytes();
      final tagged = Uint8List(raw.length + 1)..[0] = kClipVideo;
      tagged.setRange(1, tagged.length, raw);
      await _sendBytes(tagged);
      debugPrint('📹 Video PTT: ${raw.length} bytes sent');
    } else {
      final path = await _recorder.stop();
      if (path == null) return;
      final raw    = await File(path).readAsBytes();
      final tagged = Uint8List(raw.length + 1)..[0] = kClipAudio;
      tagged.setRange(1, tagged.length, raw);
      await _sendBytes(tagged);
      debugPrint('🎤 Audio PTT: ${raw.length} bytes sent');
    }
  }

  Future<void> _sendBytes(Uint8List bytes) async {
    if (_dc?.state == RTCDataChannelState.RTCDataChannelOpen) {
      await _dc!.send(RTCDataChannelMessage.fromBinary(bytes));
    } else {
      debugPrint('⚠️ Data channel not open');
    }
  }

  // ── Signaling ─────────────────────────────────────────────────────────────

  Future<void> _pollSignals() async {
    try {
      final res = await http
          .get(Uri.parse(
              '${AppConfig.baseUrl}/api/delivery/signal/$dropTxnId?role=$localRole'))
          .timeout(const Duration(seconds: 5));
      if (res.statusCode != 200) return;

      final signals = (jsonDecode(res.body)['signals'] as List?) ?? [];
      for (final s in signals) {
        final type    = s['signal_type'] as String;
        final payload = s['payload'];

        if (type == 'offer' && localRole == 'agent') {
          await _pc!.setRemoteDescription(RTCSessionDescription(payload['sdp'], payload['type']));
          final answer = await _pc!.createAnswer({});
          await _pc!.setLocalDescription(answer);
          await _postSignal('answer', {'sdp': answer.sdp, 'type': answer.type});
        } else if (type == 'answer' && localRole == 'buyer') {
          await _pc!.setRemoteDescription(RTCSessionDescription(payload['sdp'], payload['type']));
        } else if (type == 'ice_candidate') {
          await _pc!.addCandidate(RTCIceCandidate(
            payload['candidate'], payload['sdpMid'], payload['sdpMLineIndex'],
          ));
        }
      }
    } catch (e) {
      debugPrint('📡 Signal poll: $e');
    }
  }

  Future<void> _postSignal(String type, Map<String, dynamic> payload) async {
    try {
      await http.post(
        Uri.parse('${AppConfig.baseUrl}/api/delivery/signal/$dropTxnId'),
        headers: {'Content-Type': 'application/json'},
        body: jsonEncode({'from_role': localRole, 'signal_type': type, 'payload': payload}),
      );
    } catch (e) {
      debugPrint('📡 Signal post: $e');
    }
  }

  // ── Dispose ───────────────────────────────────────────────────────────────

  @override
  void dispose() {
    _signalingTimer?.cancel();
    _recorder.dispose();
    _camera?.dispose();
    _dc?.close();
    _pc?.close();
    super.dispose();
  }
}
