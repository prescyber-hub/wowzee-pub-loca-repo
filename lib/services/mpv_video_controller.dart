import 'dart:async';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:media_kit/media_kit.dart';
import 'package:media_kit_video/media_kit_video.dart';

/// Snapshot of the player, shaped like video_player's VideoPlayerValue so the
/// phone's local-playback code reads the same (`c.value.isPlaying`, ...).
@immutable
class MpvValue {
  const MpvValue({
    this.isInitialized = false,
    this.isPlaying = false,
    this.isCompleted = false,
    this.position = Duration.zero,
    this.duration = Duration.zero,
    this.size = Size.zero,
  });

  final bool isInitialized;
  final bool isPlaying;
  final bool isCompleted;
  final Duration position;
  final Duration duration;
  final Size size;

  double get aspectRatio =>
      size.width > 0 && size.height > 0 ? size.width / size.height : 16 / 9;
}

/// VLC-like local playback: libmpv (via media_kit) decodes in software when
/// the device has no hardware decoder for a codec, so MKV/HEVC/AC3/DTS/...
/// play instead of failing with video_player's PlatformException (ExoPlayer
/// only plays what the phone's MediaCodec supports). Same engine as the TV
/// kiosk.
///
/// Drop-in for the subset of VideoPlayerController the phone player uses:
/// initialize / play / pause / seekTo / setLooping / dispose, `value`, and
/// change notifications.
class MpvVideoController extends ChangeNotifier {
  /// [softwareOnly] forces pure software decoding (hwdec off). Some phones
  /// advertise a hardware decoder that then fails to open the stream with
  /// "Could not open codec"; retrying software-only decodes anything the
  /// bundled ffmpeg supports — the VLC-like "don't worry about formats" path.
  MpvVideoController.file(File file, {bool softwareOnly = false})
      : _uri = Uri.file(file.path).toString(),
        _softwareOnly = softwareOnly,
        _player = Player(
          configuration: const PlayerConfiguration(
            title: 'Wowzee',
            bufferSize: 32 * 1024 * 1024,
          ),
        ) {
    // Created before open() so the video texture is attached from frame one.
    video = VideoController(
      _player,
      configuration: VideoControllerConfiguration(
        enableHardwareAcceleration: !softwareOnly,
      ),
    );
  }

  final bool _softwareOnly;
  bool get softwareOnly => _softwareOnly;
  final String _uri;
  final Player _player;
  late final VideoController video;

  final List<StreamSubscription> _subs = [];
  MpvValue _value = const MpvValue();
  MpvValue get value => _value;
  bool _disposed = false;
  String? lastError;

  void _emit(MpvValue v) {
    if (_disposed) return;
    _value = v;
    notifyListeners();
  }

  MpvValue _snapshot({bool? initialized}) {
    final s = _player.state;
    return MpvValue(
      isInitialized: initialized ?? _value.isInitialized,
      isPlaying: s.playing,
      isCompleted: s.completed,
      position: s.position,
      duration: s.duration,
      size: Size((s.width ?? 0).toDouble(), (s.height ?? 0).toDouble()),
    );
  }

  /// Opens the file paused and waits until mpv knows its length. Throws if
  /// mpv reports an error or nothing loads within 12s.
  Future<void> initialize() async {
    final ready = Completer<void>();
    void tick(_) {
      _emit(_snapshot());
      if (!ready.isCompleted && _player.state.duration > Duration.zero) {
        ready.complete();
      }
    }

    _subs
      ..add(_player.stream.position.listen(tick))
      ..add(_player.stream.duration.listen(tick))
      ..add(_player.stream.playing.listen(tick))
      ..add(_player.stream.completed.listen(tick))
      ..add(_player.stream.width.listen(tick))
      ..add(_player.stream.height.listen(tick))
      ..add(_player.stream.error.listen((e) {
        if (e.isEmpty) return;
        lastError = e;
        debugPrint('[mpv] $e');
        if (!ready.isCompleted) ready.completeError(StateError(e));
      }));

    // Android MediaCodec hardware decode (VLC-smooth), or off for the
    // software-only retry. Without this media_kit often software-decodes.
    final native = _player.platform;
    if (native is NativePlayer) {
      try {
        await native.setProperty('hwdec', _softwareOnly ? 'no' : 'mediacodec-copy');
        await native.setProperty('hwdec-codecs', 'all');
      } catch (e) {
        debugPrint('[mpv] hwdec set failed: $e');
      }
    }

    await _player.open(Media(_uri), play: false);
    await ready.future.timeout(const Duration(seconds: 12));
    _emit(_snapshot(initialized: true));
  }

  Future<void> play() async {
    if (_disposed) return;
    // Restart from the top if the stream already completed.
    if (_player.state.completed) {
      await _player.seek(Duration.zero);
    }
    await _player.play();
    // mediacodec can leave "playing" stale for a tick — force UI snapshot.
    final native = _player.platform;
    if (native is NativePlayer) {
      try {
        await native.setProperty('pause', 'no');
      } catch (_) {}
    }
    _emit(_snapshot(initialized: true));
  }

  Future<void> pause() async {
    if (_disposed) return;
    await _player.pause();
    final native = _player.platform;
    if (native is NativePlayer) {
      try {
        await native.setProperty('pause', 'yes');
      } catch (_) {}
    }
    _emit(_snapshot(initialized: true));
  }

  Future<void> seekTo(Duration position) async {
    await _player.seek(position);
    _emit(_snapshot());
  }

  Future<void> setLooping(bool looping) =>
      _player.setPlaylistMode(looping ? PlaylistMode.single : PlaylistMode.none);

  @override
  void dispose() {
    if (_disposed) return;
    _disposed = true;
    for (final s in _subs) {
      s.cancel();
    }
    _player.dispose();
    super.dispose();
  }
}

/// Video surface for [MpvVideoController] (replaces `VideoPlayer(c)`).
class MpvVideo extends StatelessWidget {
  const MpvVideo(this.controller, {super.key});

  final MpvVideoController controller;

  @override
  Widget build(BuildContext context) => Video(
        controller: controller.video,
        fit: BoxFit.contain,
        controls: NoVideoControls,
      );
}
