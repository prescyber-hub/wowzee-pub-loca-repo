import 'dart:async';
import 'dart:io' show Platform, HttpClient, HttpException, HttpHeaders;
import 'dart:math' as math;

import '../services/tv_remote_service.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart'; // MethodChannel (keep-screen-on)
import 'package:media_kit/media_kit.dart';
import 'package:media_kit_video/media_kit_video.dart';
import 'package:package_info_plus/package_info_plus.dart';
import '../services/playback_cache_service.dart';
import '../services/display_command_bus.dart';
import '../services/stream_diag.dart';

/// Minimalist embedded Android Display Bot kiosk UI
/// as specified in the sprint burst documentation.
class DisplayKiosk extends StatefulWidget {
  const DisplayKiosk({super.key});

  @override
  State<DisplayKiosk> createState() => _DisplayKioskState();
}

class _DisplayKioskState extends State<DisplayKiosk>
    with SingleTickerProviderStateMixin {
  String _currentStage = 'scanning';
  late final AnimationController _ringSpin;
  StreamSubscription<Map<String, dynamic>>? _commandSubscription;
  String? _nowPlayingTitle;

  /// media_kit player — more tolerant of HTTP Range / partial files than
  /// video_player on Android TV / set-top panels (the stuck logo screen).
  Player? _player;
  VideoController? _videoController;
  StreamSubscription? _posSub;
  StreamSubscription? _wSub;
  Timer? _decodeProbe;

  /// Same channel and method page3 drives for phone playback.
  static const MethodChannel _pipChannel = MethodChannel('loca_v6/pip');

  Future<void> _setKeepScreenOn(bool enabled) async {
    try {
      await _pipChannel.invokeMethod('setKeepScreenOn', {'enabled': enabled});
    } catch (e) {
      // Desktop/Linux kiosk builds have no such channel; never fatal.
      debugPrint('[DisplayKiosk] setKeepScreenOn($enabled) unavailable: $e');
    }
  }
  StreamSubscription<Map<String, String?>>? _remoteKeySub;
  Timer? _adbRetry;
  Duration? _seekTarget;
  Timer? _seekSettle;
  Timer? _holdSeek;
  Timer? _phoneWatch;
  bool _swDecodeRetried = false;
  bool _frameLossClassified = false;
  String? _lossDiagnosis; // 'decode-bound' | 'render-bound', once classified
  DateTime? _playStartedAt;
  Map<String, dynamic>? _lastPlayCommand;

  bool _hasVideo = false;
  bool _isPlaying = false;
  bool _immersiveFullscreen = false;
  String? _lastError;
  String? _navHint; // shown on the TV when the phone tried to navigate the system
  bool _a11yEnabled = false; // Wowzee Remote accessibility service on?
  String? _a11yManualHint; // on-screen path when the box can't open the a11y list
  bool _a11yOpening = false; // Enable button tapped, intent chain in flight
  String _buildTag = ''; // build number (run_number), big badge on screen
  String _buildVer = ''; // full version name, corner readout
  String? _streamDiag; // last stream the kiosk actually opened (which-file diagnostic)
  String? _decodeMode; // 'hw:<name>' or 'sw-decode' -- the real decoder in use
  double _bufferFillPct = 0; // 0..1 while prebuffering before first play
  bool _hideRemoteBanner = false;
  DateTime? _remoteConnectedAt;

  Future<void> _loadBuildTag() async {
    try {
      final info = await PackageInfo.fromPlatform();
      if (mounted) {
        setState(() {
          _buildTag = info.buildNumber; // e.g. 310
          _buildVer = 'v${info.version}+${info.buildNumber}';
        });
      }
    } catch (_) {}
  }

  Future<void> _refreshA11y() async {
    final on = await TvRemoteService.instance.accessibilityEnabled();
    if (mounted && on != _a11yEnabled) {
      setState(() {
        _a11yEnabled = on;
        if (on) {
          _navHint = null; // enabled now — nav works, drop the prompt
          _a11yManualHint = null;
        }
      });
    }
  }

  /// "Enable Wowzee Remote" tapped. Ask the native plugin to open the
  /// Accessibility settings. Cheap SMART_TV firmwares (the VITRON) can't
  /// resolve that screen, so the plugin walks a fallback chain and tells us
  /// where it actually landed. If it couldn't reach the Accessibility list,
  /// we leave the box on whatever Settings screen opened (or none) and show
  /// the manual path right on the TV so the user can finish by hand.
  Future<void> _onEnableRemotePressed() async {
    if (_a11yOpening) return;
    setState(() {
      _a11yOpening = true;
      _a11yManualHint = null;
    });
    String landed = 'none';
    try {
      landed = await TvRemoteService.instance.openAccessibilitySettings();
    } catch (_) {
      landed = 'none';
    }
    if (!mounted) return;
    // Re-check in case the service was already enabled out from under us.
    await _refreshA11y();
    if (!mounted) return;
    setState(() {
      _a11yOpening = false;
      if (_a11yEnabled || landed == 'accessibility') {
        // Either already on, or we landed straight on the Accessibility list —
        // no manual guidance needed.
        _a11yManualHint = null;
      } else if (landed == 'settings' || landed == 'settings_home') {
        _a11yManualHint =
            'Settings opened. On the TV go to:\nAccessibility → Wowzee Remote → turn On';
      } else {
        // 'none' — the firmware opened nothing; give the full path to Settings.
        _a11yManualHint =
            'Couldn\'t open Settings on this TV. Open it from the TV\'s home,\nthen: Accessibility → Wowzee Remote → turn On';
      }
    });
  }

  /// Open the phone's file on the kiosk.
  ///
  /// Phone-strict path: PlaybackCacheService pulls sequential Range segments
  /// **only from the phone URL** until ~30% (min ~30 MB) is on the TV, then
  /// media_kit plays the local loopback proxy while fetch-ahead continues
  /// from the phone. No public swarm / internet origin. Falls back to direct
  /// HTTP play if length probe or cache start fails.
  Future<void> _playExternal(Map<String, dynamic> command,
      {bool softwareOnly = false}) async {
    final streamUrl = command['stream_url'] as String?;
    final title = command['title'] as String?;

    // Which-file diagnostic: the torrent id in the URL identifies the exact
    // file the kiosk was told to open. If two different titles show the same
    // id here, the sender is sending the same file (shared magnet / catalog),
    // not a kiosk switching bug.
    if (streamUrl != null) {
      final m = RegExp(r'/torrents/(\d+)/').firstMatch(streamUrl);
      _streamDiag = 'req ${title ?? '?'} · torrent ${m?.group(1) ?? '?'}'
          '${softwareOnly ? ' · sw' : ''}';
    }
    _decodeMode = null; // cleared until this open reports its real decoder

    if (streamUrl == null || streamUrl.isEmpty) {
      debugPrint('[DisplayKiosk] command has no stream_url: $command');
      setState(() => _lastError = 'No stream URL received');
      DisplayCommandBus.instance.reportStage('error', error: 'No stream URL received');
      return;
    }

    setState(() {
      _currentStage = 'media loaded';
      _nowPlayingTitle = title;
      _lastError = null;
      _hasVideo = false;
    });
    DisplayCommandBus.instance.reportStage('media loaded', nowPlaying: title);

    try {
      await _disposePlayer();
      await PlaybackCacheService.instance.stop();
      PlaybackCacheService.instance.onControl = _handleTransport;
      _lastPlayCommand = Map<String, dynamic>.from(command);
      _swDecodeRetried = softwareOnly;
      _playStartedAt = DateTime.now();

      final player = Player(
        configuration: const PlayerConfiguration(
          title: 'Wowzee Display',
          bufferSize: 32 * 1024 * 1024,
        ),
      );
      // Linux desktop often runs with LIBGL_ALWAYS_SOFTWARE=1; forcing HW
      // accel there can hang media_kit open indefinitely (stuck logo ring).
      // softwareOnly: a retry after a HW decoder failed to open the codec
      // (common on low-end TV SoCs like the Mali-450 board).
      final video = VideoController(
        player,
        configuration: VideoControllerConfiguration(
          enableHardwareAcceleration: !Platform.isLinux && !softwareOnly,
        ),
      );
      _player = player;
      _videoController = video;

      // Engage Android MediaCodec hardware decoding explicitly (what VLC uses
      // and plays smoothly). media_kit's texture path needs the "-copy"
      // variant; without this, mpv was falling to software decode, which both
      // looked slow AND pegged all CPU cores, starving the Dart isolate that
      // serves HTTP + handles control input (hence "very slow to respond").
      // softwareOnly retry turns hwdec off to open odd codecs no HW supports.
      final native = player.platform;
      if (native is NativePlayer) {
        try {
          await native.setProperty('hwdec', softwareOnly ? 'no' : 'auto-safe');
          await native.setProperty('hwdec-codecs', 'all');
          // Streaming-speed tuning for the LAN HTTP source. The file is served
          // off the phone over :8440; the slowness was mpv pausing playback
          // whenever its read-ahead cache dipped (every brief serve hiccup
          // stalled the picture) and waiting to fill a big buffer before it
          // even started.
          //  - cache=yes + a bounded read-ahead keeps a steady runway without
          //    the 32 MB prebuffer wait.
          //  - cache-pause=no / cache-pause-initial=no: start immediately and
          //    keep playing through a momentary underrun instead of freezing,
          //    which is what read as "very low speed".
          //  - network-timeout stops a stalled range request from hanging the
          //    stream for the default (long) timeout.
          await native.setProperty('cache', 'yes');
          // Prefer brief underrun recovery over "slow video, normal audio".
          await native.setProperty('cache-pause', 'yes');
          await native.setProperty('cache-pause-initial', 'yes');
          await native.setProperty('cache-pause-wait', '0.2');
          await native.setProperty('demuxer-readahead-secs', '120');
          await native.setProperty('demuxer-max-bytes', '256M');
          await native.setProperty('demuxer-max-back-bytes', '64M');
          await native.setProperty('cache-secs', '180');
          // Local proxy is fast; long timeouts only for direct phone URL.
          await native.setProperty('network-timeout', '60');
          await native.setProperty('stream-lavf-o',
              'reconnect_streamed=1,reconnect_delay_max=15,rw_timeout=20000000');
          // Audio is clock; drop late video frames so picture catches sound.
          await native.setProperty('video-sync', 'audio');
          await native.setProperty('framedrop', 'vo');
          await native.setProperty('video-latency-hacks', 'yes');
          await native.setProperty('vd-lavc-threads', '0');
        } catch (e) {
          debugPrint('[DisplayKiosk] mpv stream props failed: $e');
        }
      }

      _posSub = player.stream.position.listen((pos) {
        final dur = player.state.duration;
        PlaybackCacheService.instance.updatePlayhead(pos, dur);
        DisplayCommandBus.instance.reportPlayhead(pos, dur);
        if (mounted) setState(() {});
      });
      _wSub = player.stream.playing.listen((playing) {
        if (mounted) setState(() => _isPlaying = playing);
        DisplayCommandBus.instance.reportStage(
          'playing / pause',
          nowPlaying: _nowPlayingTitle,
          playing: playing,
        );
      });
      player.stream.error.listen((err) {
        if (err.isEmpty) return;
        debugPrint('[DisplayKiosk] media_kit error: $err');
        // A HW decoder that can't open the codec reports here (open() itself
        // may resolve). Retry once in pure software so odd formats still play.
        final lower = err.toLowerCase();
        final codecFail = lower.contains('codec') ||
            lower.contains('decoder') ||
            lower.contains('hwdec');
        if (!softwareOnly && codecFail && mounted) {
          debugPrint('[DisplayKiosk] codec open failed — retrying software-only');
          unawaited(_playExternal(command, softwareOnly: true));
          return;
        }
        // Software retry also failed (or a non-codec error): clear the stale
        // frame so the kiosk shows its idle screen + the error, never the
        // PREVIOUS title left on screen (which read as "plays the default").
        if (codecFail && mounted) {
          unawaited(_disposePlayer());
          setState(() {
            _currentStage = 'connected';
            _hasVideo = false;
            _lastError = 'This video needs a format the TV can play';
          });
          DisplayCommandBus.instance.reportStage('error',
              error: 'This video needs a format the TV can play');
          return;
        }
        if (mounted) setState(() => _lastError = err);
      });

      // Phone-strict download: fill from the phone only, then play local proxy.
      DisplayCommandBus.instance.reportStage(
        'buffering',
        nowPlaying: title,
        playing: false,
        bufferPct: 0.05,
      );
      if (mounted) {
        setState(() {
          _currentStage = 'buffering';
          _bufferFillPct = 0.05;
          _lastError = null;
        });
      }

      // Quick reachability probe so Wi‑Fi isolation fails in seconds, not 120s.
      try {
        final probeReq = await HttpClient()
            .getUrl(Uri.parse(streamUrl))
            .timeout(const Duration(seconds: 4));
        probeReq.headers.set(HttpHeaders.rangeHeader, 'bytes=0-1023');
        final probeResp =
            await probeReq.close().timeout(const Duration(seconds: 6));
        await probeResp.drain<void>();
        if (probeResp.statusCode >= 400) {
          throw HttpException('phone returned ${probeResp.statusCode}');
        }
        DisplayCommandBus.instance.reportStage(
          'buffering',
          nowPlaying: title,
          playing: false,
          bufferPct: 0.08,
        );
        if (mounted) setState(() => _bufferFillPct = 0.08);
      } catch (e) {
        debugPrint('[DisplayKiosk] stream URL unreachable: $e');
        final msg =
            'Cannot reach phone media ($e). Use hotspot or open Wi‑Fi (no client isolation).';
        if (mounted) {
          setState(() {
            _lastError = msg;
            _currentStage = 'error';
            _bufferFillPct = 0;
          });
        }
        DisplayCommandBus.instance.reportStage('error', error: msg);
        return;
      }

      var playUrl = streamUrl;
      var cacheOk = false;
      try {
        cacheOk = await PlaybackCacheService.instance
            .start(
          streamUrl,
          readyFraction: 0.35,
          readyMinBytes: 24 * 1024 * 1024,
          onProgress: (frac) {
            final shown = frac < 0.08 ? 0.08 : frac;
            DisplayCommandBus.instance.reportStage(
              'buffering',
              nowPlaying: title,
              playing: false,
              bufferPct: shown,
            );
            if (mounted) setState(() => _bufferFillPct = shown);
          },
        )
            .timeout(const Duration(seconds: 90));
      } catch (e) {
        debugPrint('[DisplayKiosk] cache prefill error/timeout: $e');
        cacheOk = false;
        await PlaybackCacheService.instance.stop();
      }
      if (cacheOk) {
        playUrl = PlaybackCacheService.instance.localStreamUrl;
        debugPrint('[DisplayKiosk] phone-strict cache ready → $playUrl');
        // Loopback is local disk — keep demuxer hungry without long net waits.
        if (native is NativePlayer) {
          try {
            await native.setProperty('network-timeout', '5');
            await native.setProperty('cache-pause', 'no');
          } catch (_) {}
        }
      } else {
        debugPrint(
          '[DisplayKiosk] cache prefill failed '
          '(${PlaybackCacheService.instance.lastError}); direct phone URL',
        );
        if (mounted) {
          setState(() {
            _bufferFillPct = 0.15;
            _currentStage = 'buffering';
          });
        }
        DisplayCommandBus.instance.reportStage(
          'buffering',
          nowPlaying: title,
          playing: false,
          bufferPct: 0.15,
        );
      }

      await player.open(Media(playUrl), play: true).timeout(
        const Duration(seconds: 25),
        onTimeout: () {
          throw TimeoutException(
            'media_kit open timed out after 25s — stream unreachable or player stuck',
          );
        },
      );

      final native2 = player.platform;
      if (native2 is NativePlayer) {
        try {
          await native2.setProperty('cache-pause-initial', 'no');
        } catch (_) {}
      }
      DisplayCommandBus.instance.reportStage(
        'playing / pause',
        nowPlaying: title,
        playing: true,
        bufferPct: 1,
      );
      if (mounted) setState(() => _bufferFillPct = 1);

      final startMs = (command['position_ms'] as num?)?.toInt() ?? 0;
      if (startMs > 1500) {
        try {
          await player.seek(Duration(milliseconds: startMs));
          DisplayCommandBus.instance.reportPlayhead(
            Duration(milliseconds: startMs),
            player.state.duration,
          );
        } catch (e) {
          debugPrint('[DisplayKiosk] resume seek failed: $e');
        }
      }

      // Which decoder actually engaged. If this reads 'no' (pure software) on
      // a TV box, THAT is the "very low speed" cause -- the SoC isn't doing
      // MediaCodec HW decode and mpv is grinding frames on the CPU. Shown on
      // the kiosk diag so the next test says decode-bound vs throughput-bound
      // without needing logs.
      if (native is NativePlayer) {
        try {
          final used = await native.getProperty('hwdec-current');
          _decodeMode = (used.isEmpty || used == 'no') ? 'sw-decode' : 'hw:$used';
        } catch (_) {
          _decodeMode = softwareOnly ? 'sw-decode' : null;
        }
        _startDecodeProbe(native);
      }

      if (!mounted) return;
      setState(() {
        _hasVideo = true;
        _lastError = null;
        _isPlaying = true;
        _currentStage = 'playing / pause';
      });
      DisplayCommandBus.instance.reportStage(
        'playing / pause',
        nowPlaying: title,
        playing: true,
      );
    } catch (e, st) {
      debugPrint('[DisplayKiosk] playback failed: $e\n$st');
      if (!mounted) return;
      final msg = e is TimeoutException
          ? 'Timed out opening stream'
          : 'Could not play this file';
      setState(() {
        _lastError = msg;
        _currentStage = 'connected';
        _hasVideo = false;
      });
      DisplayCommandBus.instance.reportStage('error', error: msg);
      // Drop a half-open player so the next Play is clean.
      await _disposePlayer();
    }
  }



  void _handleTransport(String action, int? positionMs) {
    // Fullscreen is a pure UI toggle on the kiosk — works whenever video is up.
    // Second press returns to the normal framed kiosk chrome (start interface).
    if (action == 'fullscreen') {
      if (!_hasVideo || _videoController == null) return;
      final next = !_immersiveFullscreen;
      if (mounted) {
        setState(() => _immersiveFullscreen = next);
      } else {
        _immersiveFullscreen = next;
      }
      DisplayCommandBus.instance.setFullscreen(next);
      DisplayCommandBus.instance.reportStage(
        'playing / pause',
        nowPlaying: _nowPlayingTitle,
        playing: _isPlaying,
        fullscreen: next,
      );
      debugPrint('[DisplayKiosk] fullscreen → $next');
      return;
    }

    final p = _player;
    if (p == null) return;
    switch (action) {
      case 'play':
        _isPlaying = true;
        if (mounted) setState(() {});
        unawaited(() async {
          try {
            if (p.state.completed) await p.seek(Duration.zero);
            await p.play();
            final native = p.platform;
            if (native is NativePlayer) {
              await native.setProperty('pause', 'no');
            }
          } catch (e) {
            debugPrint('[DisplayKiosk] play failed: $e');
          }
        }());
        DisplayCommandBus.instance.reportStage(
          'playing / pause',
          nowPlaying: _nowPlayingTitle,
          playing: true,
        );
        break;
      case 'pause':
        _isPlaying = false;
        if (mounted) setState(() {});
        unawaited(() async {
          try {
            await p.pause();
            final native = p.platform;
            if (native is NativePlayer) {
              await native.setProperty('pause', 'yes');
            }
          } catch (e) {
            debugPrint('[DisplayKiosk] pause failed: $e');
          }
        }());
        DisplayCommandBus.instance.reportStage(
          'playing / pause',
          nowPlaying: _nowPlayingTitle,
          playing: false,
        );
        break;
      case 'seek':
        if (positionMs != null && positionMs >= 0) {
          unawaited(_seekTo(Duration(milliseconds: positionMs)));
        }
        break;
      case 'seek_by':
        final delta = positionMs ?? 0;
        if (delta != 0) {
          // Held seek (phone button or remote long-press) arrives every
          // 300ms, faster than media_kit reports the new position: chain
          // off the pending target so steps add up instead of collapsing.
          final cur = _seekTarget ?? p.state.position;
          final dur = p.state.duration;
          var target = cur + Duration(milliseconds: delta);
          if (target < Duration.zero) target = Duration.zero;
          if (dur > Duration.zero && target > dur) target = dur;
          unawaited(_seekTo(target));
        }
        break;
      case 'stop':
        _immersiveFullscreen = false;
        DisplayCommandBus.instance.setFullscreen(false);
        unawaited(stopPlayback());
        break;
    }
    if (mounted) setState(() {});
  }

  /// Remote v2 key from a paired phone -> kiosk transport.
  ///
  /// Names are the proto enum names (KEYCODE_DPAD_CENTER, ...). END_LONG is
  /// the release of a long press already acted on at START_LONG.
  void _onRemoteKey(Map<String, String?> event) {
    if (!mounted) return;
    final key = event['key'];
    if (key == null) return;
    final direction = event['direction'];
    // Long-press left/right (or rewind/ffwd): keep seeking until release,
    // faster the longer it is held -- same curve as the phone's buttons.
    if (direction == 'END_LONG') {
      _holdSeek?.cancel();
      _holdSeek = null;
      return;
    }
    if (direction == 'START_LONG' && _hasVideo && _player != null) {
      final back = key == 'KEYCODE_DPAD_LEFT' || key == 'KEYCODE_MEDIA_REWIND';
      final fwd = key == 'KEYCODE_DPAD_RIGHT' || key == 'KEYCODE_MEDIA_FAST_FORWARD';
      if (back || fwd) {
        _holdSeek?.cancel();
        var ticks = 0;
        void step() {
          ticks++;
          // 4x, matching the phone's hold-seek buttons.
          final ms = ticks < 6 ? 40000 : (ticks < 14 ? 80000 : 120000);
          _handleTransport('seek_by', fwd ? ms : -ms);
        }
        step();
        _holdSeek = Timer.periodic(const Duration(milliseconds: 300), (t) {
          // Safety stop if the release never arrives.
          if (ticks >= 200 || !_hasVideo) {
            t.cancel();
            return;
          }
          step();
        });
        return;
      }
    }
    // Transport of the title WE are showing is in-process and works even
    // backgrounded. Anything we don't consume (HOME, D-pad with nothing
    // playing, ...) is system navigation: accessibility service first (no
    // ADB, user-enabled), then adbd where a box exposes it.
    if (!_handleRemoteKey(key)) {
      unawaited(() async {
        final route = await TvRemoteService.instance.systemNavKey(
          key,
          longPress: direction == 'START_LONG',
        );
        // Nothing could deliver it (no accessibility service, no ADB): tell
        // the user on the TV how to turn the phone into a full remote.
        if (route == 'adb_no_a11y' && mounted) {
          setState(() => _navHint =
              'To navigate from your phone, enable “Wowzee Remote” in '
              'Settings › Accessibility on this TV');
        } else if (route == 'accessibility' && mounted && _navHint != null) {
          setState(() => _navHint = null);
        }
      }());
    }
  }

  bool _handleRemoteKey(String key) {
    final hasVideo = _hasVideo && _player != null;
    if (!hasVideo) return false;
    switch (key) {
      case 'KEYCODE_DPAD_CENTER':
      case 'KEYCODE_ENTER':
      case 'KEYCODE_MEDIA_PLAY_PAUSE':
        _handleTransport(_isPlaying ? 'pause' : 'play', null);
        return true;
      case 'KEYCODE_MEDIA_PLAY':
        _handleTransport('play', null);
        return true;
      case 'KEYCODE_MEDIA_PAUSE':
        _handleTransport('pause', null);
        return true;
      case 'KEYCODE_DPAD_LEFT':
      case 'KEYCODE_MEDIA_REWIND':
        _handleTransport('seek_by', -10000);
        return true;
      case 'KEYCODE_DPAD_RIGHT':
      case 'KEYCODE_MEDIA_FAST_FORWARD':
        _handleTransport('seek_by', 10000);
        return true;
      case 'KEYCODE_DPAD_UP':
        _handleTransport('fullscreen', null);
        return true;
      case 'KEYCODE_DPAD_DOWN':
        if (_immersiveFullscreen) _handleTransport('fullscreen', null);
        return true;
      case 'KEYCODE_BACK':
        _handleTransport(_immersiveFullscreen ? 'fullscreen' : 'stop', null);
        return true;
      case 'KEYCODE_MEDIA_STOP':
        _handleTransport('stop', null);
        return true;
    }
    return false;
  }

  /// Seek without reopening the media (reopen was restarting playback).
  /// The player is reading the phone URL, so the seek is not held for a
  /// cache segment.
  Future<void> _seekTo(Duration target) async {
    final p = _player;
    if (p == null) return;
    _seekTarget = target;
    _seekSettle?.cancel();
    _seekSettle = Timer(const Duration(milliseconds: 900), () => _seekTarget = null);
    try {
      await p.seek(target);
      if (_isPlaying) {
        await p.play();
      }
      debugPrint('[DisplayKiosk] seek → ${target.inMilliseconds}ms');
    } catch (e) {
      debugPrint('[DisplayKiosk] seek failed: $e');
    }
  }

  /// Sample the decoder every 2s while a title is open and publish it on the
  /// cache proxy's `/status`.
  ///
  /// This is the measurement that settles "sound ran ahead of the frames":
  /// with `video-sync=audio` + `framedrop=vo`, audio is the master clock and
  /// late video frames are DROPPED, so a rising drop count with fps under the
  /// source rate means the SoC is the ceiling — a decode problem no change of
  /// transport (HTTP ranges, torrent pieces) can fix. Flat drops with stalling
  /// rx is the opposite case: delivery, not decode.
  void _startDecodeProbe(NativePlayer native) {
    _decodeProbe?.cancel();
    _decodeProbe = Timer.periodic(const Duration(seconds: 2), (_) async {
      try {
        final hw = await native.getProperty('hwdec-current');
        final fps = await native.getProperty('estimated-vf-fps');
        final drops = await native.getProperty('frame-drop-count');
        final dDrops = await native.getProperty('decoder-frame-drop-count');
        // How many seconds are already in hand past the playhead. This is what
        // let the TV keep playing long after the phone left the network, and
        // without it a deep buffer and a starved stream look the same.
        final ahead = await native.getProperty('demuxer-cache-duration');
        DisplayCommandBus.instance.bufferedAheadSecs =
            double.tryParse(ahead) ?? 0;
        final mode = (hw.isEmpty || hw == 'no') ? 'sw-decode' : 'hw:$hw';
        PlaybackCacheService.instance.decodeStats = {
          'hwdec': mode,
          'fps': double.tryParse(fps) ?? 0,
          'drops': int.tryParse(drops) ?? 0,
          'drops_decoder': int.tryParse(dDrops) ?? 0,
        };
        if (mounted && _decodeMode != mode) {
          setState(() => _decodeMode = mode);
          StreamDiag.log('decode', 'decoder in use: $mode');
        }
        // The classifier was defined but never called, so frame loss has been
        // going unexplained every run. Wire it here, where the counters are.
        _classifyFrameLoss();
      } catch (_) {
        // A property this mpv build doesn't expose must not kill playback.
      }
    });
  }

  Future<void> _disposePlayer() async {
    await _posSub?.cancel();
    await _wSub?.cancel();
    _decodeProbe?.cancel();
    _decodeProbe = null;
    PlaybackCacheService.instance.decodeStats = const {};
    _posSub = null;
    _wSub = null;
    await _player?.dispose();
    _player = null;
    _videoController = null;
    _hasVideo = false;
    _isPlaying = false;
  }


  /// If the phone stops polling /status (left the app, lost hotspot, closed
  /// session), stop local playback so the TV does not keep running alone.
  void _startPhoneWatch() {
    _phoneWatch?.cancel();
    _phoneWatch = Timer.periodic(const Duration(seconds: 4), (_) {
      if (!mounted) return;
      final playing = DisplayCommandBus.instance.playing ||
          _currentStage == 'playing / pause' ||
          _currentStage == 'buffering' ||
          _currentStage == 'media loaded';
      if (!playing && _player == null) return;
      final last = DisplayCommandBus.instance.lastControllerContact;
      if (last == null) return;
      final quiet = DateTime.now().difference(last);
      if (quiet <= const Duration(seconds: 25)) return;
      // If local cache still covers the playhead, keep going (phone sleep /
      // micro-server blip). Only stop when we cannot serve the next segment.
      final cache = PlaybackCacheService.instance;
      // Local runway is reason enough to carry on, whatever stage we are in.
      //
      // This used to re-impose `_currentStage == 'playing / pause'` on the
      // OUTER if, which made the cachedBytes arm unreachable: during prefill
      // the stage is 'buffering', so a kiosk holding tens of megabytes it had
      // already copied was still torn down the moment the phone went quiet.
      // That is precisely the window the cache exists to cover -- the point
      // of copying ahead is to stop depending on the phone -- and it is why
      // a run that used to load and keep playing after the phone left the
      // network now dies at 8% with "can't play file" on the TV.
      //
      // Stop only when there is genuinely nothing to play from.
      final hasRunway = cache.cachedBytes > 8 * 1024 * 1024 ||
          (_isPlaying && _hasVideo);
      if (hasRunway) {
        debugPrint(
          '[DisplayKiosk] phone silent ${quiet.inSeconds}s — keeping local play '
          '(${cache.cachedBytes} B cached, stage $_currentStage)',
        );
        StreamDiag.log('watchdog', 'phone silent — holding on local runway',
            data: {
              'quiet_secs': quiet.inSeconds,
              'cached': cache.cachedBytes,
              'stage': _currentStage,
            });
        return;
      }
      debugPrint(
        '[DisplayKiosk] phone silent ${quiet.inSeconds}s — stopping playback',
      );
      unawaited(stopPlayback());
    });
  }

  /// Classify heavy frame loss. Does NOT switch decoders.
  ///
  /// This used to answer "hardware decode is dropping frames" by retrying in
  /// pure software. On a low-end TV SoC that is strictly worse: software H.264
  /// at 1080p is far beyond what the CPU can sustain, so the retry turned a
  /// stuttering picture into a slideshow. The trigger was wrong too —
  /// `decoder-frame-drop-count` rising means the DECODER cannot keep up, and
  /// the response to a decoder that is too slow is never a slower decoder.
  ///
  /// The software path still exists where it belongs: a codec the hardware
  /// genuinely cannot open, handled on the player's error stream.
  ///
  /// What frame loss needs is a diagnosis, because the two counters point at
  /// different fixes:
  ///   decoder drops high  -> decode-bound   -> fewer pixels, or a real HW path
  ///   vo drops high       -> render-bound   -> the copy-back texture path is
  ///                                            the ceiling; no decoder change
  ///                                            helps, only a surface does
  void _classifyFrameLoss() {
    if (_frameLossClassified || _lastPlayCommand == null) return;
    final started = _playStartedAt;
    if (started == null) return;
    if (DateTime.now().difference(started) < const Duration(seconds: 12)) return;

    final stats = PlaybackCacheService.instance.decodeStats;
    final drops = (stats['drops'] as num?)?.toDouble() ?? 0;
    final dropsDec = (stats['drops_decoder'] as num?)?.toDouble() ?? 0;
    final fps = (stats['fps'] as num?)?.toDouble() ?? 30;
    final bad = dropsDec > 30 || (fps > 0 && fps < 12 && drops > 20);
    if (!bad) return;

    _frameLossClassified = true;
    final bound = dropsDec > (drops - dropsDec) ? 'decode-bound' : 'render-bound';
    _lossDiagnosis = bound;
    DisplayCommandBus.instance.lossDiagnosis = bound;
    StreamDiag.log('decode', 'heavy frame loss — $bound', data: {
      'fps': fps,
      'vo_drops': drops,
      'decoder_drops': dropsDec,
      'hwdec': stats['hwdec'],
      'note': bound == 'render-bound'
          ? 'frames decode fine but arrive late at the output — the copy-back '
              'texture path is the ceiling; a surface would remove it'
          : 'the decoder itself cannot keep up — fewer pixels or a real HW path',
    });
    if (mounted) setState(() {});
  }

  Future<void> stopPlayback() async {
    await _disposePlayer();
    await PlaybackCacheService.instance.stop();
    DisplayCommandBus.instance.reportStage(
      'connected',
      nowPlaying: null,
      playing: false,
    );
    if (!mounted) return;
    setState(() {
      _currentStage = 'connected';
      _nowPlayingTitle = null;
      _hasVideo = false;
      _isPlaying = false;
    });
  }

  void _onRemoteServiceTick() {
    // Pair/connect transitions: re-check Accessibility so Enable CTA updates.
    unawaited(_refreshA11y());
    if (mounted) setState(() {});
  }

  @override
  void initState() {
    super.initState();
    // A display bot must never sleep. Without this the TV's screensaver blanks
    // the kiosk while it is idle and waiting to be paired or sent a title, and
    // the phone then looks at a display that has gone dark. The native handler
    // already exists on the pip channel (page3 uses it for phone playback);
    // the kiosk simply never called it. Held for the kiosk's whole lifetime
    // rather than only during playback, since idle is exactly when the TV
    // would otherwise blank.
    _setKeepScreenOn(true);
    _startPhoneWatch();
    TvRemoteService.instance.addListener(_onRemoteServiceTick);
    // Slow continuous rotation. The ring has a gap in it, so without motion the
    // gap would just look like a notch -- turning it is what reads as activity.
    // Announce this kiosk over mDNS so a phone can find it directly, with no
    // vendor protocol and without waiting for the browser share handshake.
    TvRemoteService.instance
        .advertiseAsDisplay(port: 8440, name: 'Wowzee Display')
        .catchError((e) => debugPrint('kiosk advertise failed: $e'));
    // Host the TV side of the Android TV Remote protocol (6467/6466) so a
    // second loca_v6 instance can pair against this device directly, not
    // just a real TV. This is what the surface pad needs to ever connect --
    // see MD files/sprint_burst_20261003_tv_remote_streaming_diagnosis.md.
    TvRemoteService.instance.startServer().catchError((e) {
      debugPrint('kiosk tv-remote server failed to start: $e');
      return false;
    });
    // Keys a paired phone sends to that server. They reach us only while the
    // kiosk is in front; with the kiosk in the background they stop here
    // (an app cannot inject keys into another app without system rights).
    _remoteKeySub =
        TvRemoteService.instance.serverKeyEvents.listen(_onRemoteKey);
    // Re-check the accessibility service so the enable prompt clears the moment
    // the user turns it on in Settings and comes back. (The adbd warm-up was
    // removed with the ADB injector -- Play Protect flag, dead on this box.)
    unawaited(_refreshA11y());
    unawaited(_loadBuildTag());
    _adbRetry = Timer.periodic(const Duration(seconds: 10), (_) {
      unawaited(_refreshA11y());
    });

        _ringSpin = AnimationController(
      vsync: this,
      duration: const Duration(seconds: 3),
    )..repeat();
    _commandSubscription = DisplayCommandBus.instance.stream.listen((command) {
      if (mounted) {
        final action = command['action'] as String?;
        if (action != null) {
          _handleTransport(action, (command['position_ms'] as num?)?.toInt());
        } else {
          _playExternal(command);
        }
      }
    });
    // A command may have landed before this widget mounted (the micro-server
    // is up before the kiosk renders); don't drop it.
    final pending = DisplayCommandBus.instance.pendingCommand;
    if (pending != null) {
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (!mounted) return;
        final action = pending['action'] as String?;
        if (action != null) {
          _handleTransport(action, (pending['position_ms'] as num?)?.toInt());
        } else {
          _playExternal(pending);
        }
      });
    }
  }

  @override
  void dispose() {
    _phoneWatch?.cancel();
    _phoneWatch = null;
    _setKeepScreenOn(false);
    TvRemoteService.instance.removeListener(_onRemoteServiceTick);
    unawaited(_disposePlayer());
    PlaybackCacheService.instance.stop();
    // Best-effort: descriptor says the kiosk may already be gone. The typed
    // `false` keeps the handler's FutureOr<bool> contract intact.
    TvRemoteService.instance
        .stopAdvertising()
        .catchError((Object e) => false);
    unawaited(TvRemoteService.instance.stopServer());
    _remoteKeySub?.cancel();
    _adbRetry?.cancel();
    _seekSettle?.cancel();
    _holdSeek?.cancel();
    _ringSpin.dispose();
    _commandSubscription?.cancel();
    super.dispose();
  }

  /// Ring colour for the current stage.
  ///
  /// Distinct hues for the two transient stages, settling on the default orange
  /// once a sender is connected; later stages (media loaded, playing) hold that
  /// orange rather than introducing more colours to read from across a room.
  static const Color _kioskOrange = Color(0xFFEC5D10); // boundary + PIN
  static const Color _kioskCream = Color(0xFFF5F0E6); // surface round the screen
  static const Color _stageConnected = Color(0xFFF97316); // orange -- default
  static const Color _stageScanning = Color(0xFF38BDF8); // sky blue
  static const Color _stageConnecting = Color(0xFFFBBF24); // amber

  Color _stageColour(String stage) {
    switch (stage) {
      case 'scanning':
        return _stageScanning;
      case 'connecting':
        return _stageConnecting;
      default:
        // connected, media loaded, playing / pause
        return _stageConnected;
    }
  }

  @override
  Widget build(BuildContext context) {
    // Anything past 'scanning' means a sender has reached us.
    final bool isConnected = _currentStage != 'scanning';

    // Fullscreen transport: video only, no loading ring / beige chrome.
    if (_immersiveFullscreen && _hasVideo && _videoController != null) {
      return Scaffold(
        backgroundColor: Colors.black,
        body: Stack(
          fit: StackFit.expand,
          children: [
            _buildVideoSurface(),
            Positioned(
              left: 0,
              right: 0,
              bottom: 24,
              child: Center(
                child: IconButton(
                  icon: Icon(
                    _isPlaying ? Icons.pause_circle_filled : Icons.play_circle_filled,
                    color: Colors.white,
                    size: 56,
                  ),
                  onPressed: () => _handleTransport(_isPlaying ? 'pause' : 'play', null),
                ),
              ),
            ),
          ],
        ),
      );
    }

    // Frame A: a black screen sunk into the cream surface, edged by a thin
    // orange border (with a faint outer ring). Pinned 2026-10-15 from the
    // Vitron photo: the cream must show all round the orange border.
    return Scaffold(
      backgroundColor: _kioskCream,
      body: SafeArea(
        child: Stack(
          children: [
            // Central display area -- 90% of screen height.
            Center(
              child: FractionallySizedBox(
                heightFactor: 0.9,
                widthFactor: 0.94,
                child: Container(
                  padding: const EdgeInsets.all(5),
                  decoration: BoxDecoration(
                    borderRadius: BorderRadius.circular(21),
                    border: Border.all(
                      color: _kioskOrange.withOpacity(0.18),
                      width: 1,
                    ),
                  ),
                  // Pinned: the screen reads as sunk into the panel, behind
                  // the orange border (inset shadow + border spill, painted
                  // over the content so it holds over video too).
                  child: CustomPaint(
                  foregroundPainter: const _RecessPainter(radius: 14),
                  child: Container(
                  clipBehavior: Clip.antiAlias,
                  decoration: BoxDecoration(
                    color: Colors.black,
                    borderRadius: BorderRadius.circular(16),
                    border: Border.all(color: _kioskOrange, width: 2),
                  ),
                  child: _hasVideo ? _buildVideoSurface() : Stack(
                    children: [
                    Positioned.fill(child: Center(
                    child: Column(
                      mainAxisAlignment: MainAxisAlignment.center,
                      children: [
                        // The boundary rings the logo itself rather than
                        // framing the display area, and carries the stage:
                        // the bottom control bar that used to show progress is
                        // gone, so this ring is now the only state indicator.
                        // Logo sized off the shorter screen edge -- a fixed
                        // 96px mark is lost in the middle of a 1080p panel.
                        Builder(
                          builder: (context) {
                            final shortest =
                                MediaQuery.of(context).size.shortestSide;
                            final side =
                                (shortest * 0.22).clamp(96.0, 320.0).toDouble();
                            const stroke = 8.0;
                            const inset = 24.0;
                            final diameter = side + inset * 2 + stroke;

                            return SizedBox(
                              width: diameter,
                              height: diameter,
                              child: Stack(
                                alignment: Alignment.center,
                                children: [
                                  // Only the ring rotates; the mark below it
                                  // stays upright.
                                  RotationTransition(
                                    turns: _ringSpin,
                                    child: TweenAnimationBuilder<Color?>(
                                      tween: ColorTween(
                                        end: _stageColour(_currentStage),
                                      ),
                                      duration:
                                          const Duration(milliseconds: 400),
                                      curve: Curves.easeOut,
                                      builder: (context, colour, _) =>
                                          CustomPaint(
                                        size: Size.square(diameter),
                                        painter: _GappedRingPainter(
                                          colour: colour ?? _stageConnected,
                                          stroke: stroke,
                                        ),
                                      ),
                                    ),
                                  ),
                                  Image.asset(
                                    'assets/images/wowzee_launcher_icon.png',
                                    width: side,
                                    height: side,
                                  ),
                                ],
                              ),
                            );
                          },
                        ),
                        const SizedBox(height: 24),
                        Text(
                          _nowPlayingTitle ?? 'Wowzee',
                          textAlign: TextAlign.center,
                          style: TextStyle(
                            color: Colors.white.withOpacity(0.7),
                            fontSize: 20,
                            letterSpacing: 2,
                          ),
                        ),
                        // BIG, unmistakable build badge so the TV's build is
                        // readable across the room / in a photo. If this does
                        // not say the build you just installed, the TV is NOT
                        // running it (reinstall) -- which is the thing we kept
                        // being unable to confirm.
                        const SizedBox(height: 10),
                        Container(
                          padding: const EdgeInsets.symmetric(
                              horizontal: 14, vertical: 6),
                          decoration: BoxDecoration(
                            color: _kioskOrange,
                            borderRadius: BorderRadius.circular(8),
                          ),
                          child: Text(
                            _buildTag.isEmpty ? 'build …' : 'BUILD $_buildTag',
                            style: const TextStyle(
                              color: Colors.black,
                              fontSize: 22,
                              fontWeight: FontWeight.w800,
                              letterSpacing: 1,
                            ),
                          ),
                        ),
                        if (_currentStage == 'buffering') ...[
                          const SizedBox(height: 12),
                          Text(
                            'Loading from phone  ${(_bufferFillPct * 100).round()}%',
                            textAlign: TextAlign.center,
                            style: const TextStyle(
                              color: Color(0xFFEC5D10),
                              fontSize: 16,
                              fontWeight: FontWeight.w600,
                            ),
                          ),
                          const SizedBox(height: 8),
                          SizedBox(
                            width: 200,
                            child: LinearProgressIndicator(
                              value: _bufferFillPct > 0 ? _bufferFillPct : null,
                              backgroundColor: Colors.white12,
                              color: const Color(0xFFEC5D10),
                            ),
                          ),
                        ],
                        if (_lastError != null) ...[
                          const SizedBox(height: 8),
                          Text(
                            _lastError!,
                            textAlign: TextAlign.center,
                            style: const TextStyle(
                              color: Colors.redAccent,
                              fontSize: 12,
                            ),
                          ),
                        ],
                        if (_navHint != null) ...[
                          const SizedBox(height: 10),
                          Text(
                            _navHint!,
                            textAlign: TextAlign.center,
                            style: TextStyle(
                              color: Colors.white.withOpacity(0.6),
                              fontSize: 13,
                            ),
                          ),
                        ],
                        // One-tap enable: right after pair / connect, not only
                        // when a nav key already failed. Trackpad needs a11y;
                        // Play on display does not.
                        if (!_a11yEnabled &&
                            (_navHint != null ||
                                TvRemoteService.instance.serverClientConnected ||
                                TvRemoteService.instance.serverStage == 'paired' ||
                                TvRemoteService.instance.serverStage == 'connected')) ...[
                          const SizedBox(height: 14),
                          ElevatedButton.icon(
                            autofocus: true,
                            onPressed:
                                _a11yOpening ? null : _onEnableRemotePressed,
                            icon: _a11yOpening
                                ? const SizedBox(
                                    width: 18,
                                    height: 18,
                                    child: CircularProgressIndicator(
                                      strokeWidth: 2,
                                      color: Colors.black,
                                    ),
                                  )
                                : const Icon(Icons.settings_remote, size: 18),
                            style: ElevatedButton.styleFrom(
                              backgroundColor: _kioskOrange,
                              foregroundColor: Colors.black,
                              shape: RoundedRectangleBorder(
                                borderRadius: BorderRadius.circular(12),
                              ),
                              padding: const EdgeInsets.symmetric(
                                  horizontal: 18, vertical: 12),
                            ),
                            label: const Text('Enable Wowzee Remote'),
                          ),
                          const SizedBox(height: 8),
                          Text(
                            _a11yManualHint ??
                                'Needed for the phone trackpad · Play on display works without it',
                            textAlign: TextAlign.center,
                            style: TextStyle(
                              color: _a11yManualHint != null
                                  ? _kioskOrange.withOpacity(0.95)
                                  : Colors.white.withOpacity(0.45),
                              fontSize: _a11yManualHint != null ? 13 : 12,
                              height: _a11yManualHint != null ? 1.35 : 1.0,
                            ),
                          ),
                        ],
                      ],
                    ),
                  )),
                    // Status light -- recessed into the screen, bottom-left,
                    // inside the orange border: a dark well until a sender
                    // reaches us, lit in the stage colour after.
                    Positioned(
                      left: 22,
                      bottom: 22,
                      child: _StatusLight(
                        lit: isConnected,
                        colour: _stageColour(_currentStage),
                      ),
                    ),
                    ],
                  ),
                ),
                ),
                ),
              ),
            ),

            // TV remote pairing PIN -- shown while a phone is pairing against
            // this device's hosted server (TvRemoteServerHost). Self-contained
            // via ListenableBuilder so it needs no wiring into this State's
            // own lifecycle/subscriptions.
            ListenableBuilder(
              listenable: TvRemoteService.instance,
              builder: (context, _) {
                final svc = TvRemoteService.instance;
                final stage = svc.serverStage;
                final pin = svc.serverPin;
                // 'idle' = nothing happening; keep the screen clean. Every
                // other stage shows a trace so a tester sees exactly where
                // pairing reaches (and where the loop dies) instead of the PIN
                // silently vanishing.
                if (stage == 'idle') return const SizedBox.shrink();
                // Don't cover playing content with remote status / errors.
                if (_hasVideo && stage != 'pin') return const SizedBox.shrink();
                // Green "connected" success: show briefly, then fade GENTLY
                // away — regardless of Accessibility. The fade used to be gated
                // on _a11yEnabled, so without it the banner sat there forever.
                if (stage == 'connected') {
                  _remoteConnectedAt ??= DateTime.now();
                  final age = DateTime.now().difference(_remoteConnectedAt!);
                  if (age > const Duration(seconds: 3) && !_hideRemoteBanner) {
                    WidgetsBinding.instance.addPostFrameCallback((_) {
                      if (mounted) setState(() => _hideRemoteBanner = true);
                    });
                  }
                } else {
                  _remoteConnectedAt = null;
                  _hideRemoteBanner = false; // reset for the next connect cycle
                }

                // Colour + copy per stage. 'paired' is deliberately loud: if it
                // sits here and never flips to 'connected', the phone's 6466
                // reconnect is the broken step.
                late final Color accent;
                late final String title;
                String? detail = svc.serverStageDetail;
                switch (stage) {
                  case 'pin':
                    accent = _kioskOrange;
                    title = 'Enter this code on your phone';
                    break;
                  case 'paired':
                    accent = _kioskOrange;
                    title = 'Paired ✓  waiting for phone to connect (6466)…';
                    detail = !_a11yEnabled
                        ? 'Next: Enable Wowzee Remote on this TV'
                        : (detail == null ? null : 'client $detail');
                    break;
                  case 'connected':
                    accent = const Color(0xFF3DDC84);
                    if (!_a11yEnabled) {
                      title = 'Paired ✓  enable Wowzee Remote for the trackpad';
                      detail = 'Play on display works now · trackpad needs Accessibility';
                    } else {
                      title = 'Remote connected ✓  keys are live';
                      detail = detail == null ? null : 'client $detail';
                    }
                    break;
                  case 'failed':
                    accent = const Color(0xFFE5484D);
                    title = 'Pairing failed';
                    break;
                  case 'dropped':
                    accent = const Color(0xFFE5484D);
                    title = 'Remote dropped after connecting';
                    break;
                  default:
                    accent = _kioskOrange;
                    title = stage;
                }

                final bannerFaded = stage == 'connected' && _hideRemoteBanner;
                return Positioned(
                  bottom: 52,
                  left: 0,
                  right: 0,
                  child: IgnorePointer(
                    ignoring: bannerFaded,
                    child: AnimatedOpacity(
                      opacity: bannerFaded ? 0.0 : 1.0,
                      duration: const Duration(milliseconds: 900),
                      curve: Curves.easeOut,
                      child: Center(
                        child: Container(
                          padding: const EdgeInsets.symmetric(
                              horizontal: 36, vertical: 18),
                      decoration: BoxDecoration(
                        color: const Color(0xFF111111),
                        borderRadius: BorderRadius.circular(16),
                        border: Border.all(color: accent, width: 2),
                      ),
                      child: Column(
                        mainAxisSize: MainAxisSize.min,
                        children: [
                          Text(title,
                              textAlign: TextAlign.center,
                              style: TextStyle(
                                  color: Colors.white.withOpacity(0.7),
                                  fontSize: 14,
                                  letterSpacing: 1)),
                          if (stage == 'pin' && pin != null) ...[
                            const SizedBox(height: 8),
                            Text(
                              pin,
                              style: TextStyle(
                                color: accent,
                                fontSize: 36,
                                fontWeight: FontWeight.bold,
                                letterSpacing: 8,
                              ),
                            ),
                          ],
                          if (detail != null && detail.isNotEmpty) ...[
                            const SizedBox(height: 6),
                            Text(detail,
                                textAlign: TextAlign.center,
                                style: TextStyle(
                                    color: accent.withOpacity(0.9),
                                    fontSize: 13,
                                    fontWeight: FontWeight.w600)),
                          ],
                        ],
                      ),
                    ),
                  ),
                    ),
                  ),
                );
              },
            ),
            // (A second, identical PIN overlay at the top used to sit here --
            // the TV showed the code twice. One is enough.)

            // Diagnostics (dev): the kiosk's own build, and the exact file it
            // was last told to open. Confirms at a glance whether THIS TV is
            // running the current build, and whether two titles map to the
            // same torrent (shared magnet) vs a switching bug.
            Positioned(
              right: 14,
              bottom: 10,
              child: Opacity(
                opacity: 0.5,
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.end,
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    if (!_hasVideo && _streamDiag != null)
                      Text(_streamDiag!,
                          style: const TextStyle(
                              color: Colors.white,
                              fontSize: 16,
                              fontWeight: FontWeight.w600)),
                    if (!_hasVideo && _decodeMode != null)
                      Text(_decodeMode!,
                          style: TextStyle(
                              // Red when software-decoding: that's the slow path.
                              color: _decodeMode == 'sw-decode'
                                  ? const Color(0xFFE5484D)
                                  : const Color(0xFF3DDC84),
                              fontSize: 14,
                              fontWeight: FontWeight.w700)),
                    Text(_buildVer.isEmpty ? 'kiosk' : 'kiosk $_buildVer',
                        style: const TextStyle(
                            color: Colors.white, fontSize: 13)),
                  ],
                ),
              ),
            ),
          ],
        ),
      ),
    );
  }

  /// Video filling the display area, with the ring carried over as a compact
  /// corner HUD. Same gap, same colour vocabulary as the idle ring -- it now
  /// encodes progress instead of activity.
  Widget _buildVideoSurface() {
    final video = _videoController;
    final cache = PlaybackCacheService.instance;
    return Stack(
      fit: StackFit.expand,
      children: [
        if (video != null)
          Video(
            controller: video,
            fit: BoxFit.contain,
            controls: NoVideoControls,
          )
        else
          const ColoredBox(color: Colors.black),

        // Title, over a scrim so it stays legible on bright frames.
        Positioned(
          left: 0,
          right: 0,
          bottom: 0,
          height: 120,
          child: IgnorePointer(
            child: DecoratedBox(
              decoration: BoxDecoration(
                gradient: LinearGradient(
                  begin: Alignment.topCenter,
                  end: Alignment.bottomCenter,
                  colors: [Colors.transparent, Colors.black.withOpacity(0.55)],
                ),
              ),
            ),
          ),
        ),
        if (_nowPlayingTitle != null)
          Positioned(
            left: 28,
            bottom: 26,
            child: Text(
              _nowPlayingTitle!,
              style: TextStyle(
                color: Colors.white.withOpacity(0.9),
                fontSize: 16,
                letterSpacing: 1,
              ),
            ),
          ),

        Positioned(
          right: 24,
          bottom: 20,
          child: SizedBox(
            width: 88,
            height: 88,
            child: CustomPaint(
              painter: _PlaybackRingPainter(
                played: cache.playedFraction,
                bufferedAhead: cache.bufferedAheadFraction,
                colour: _stageConnected,
              ),
              child: Center(
                child: Text(
                  '${(cache.playedFraction * 100).round()}%',
                  style: TextStyle(
                    color: Colors.white.withOpacity(0.85),
                    fontSize: 12,
                  ),
                ),
              ),
            ),
          ),
        ),
      ],
    );
  }

}

/// Ring with a single gap, so rotation is perceptible.
///
/// A solid circle looks identical at every angle; the break is what turns the
/// spin into a legible activity cue. Drawn as one arc rather than a Border so
/// the gap and the round caps are under our control.
class _GappedRingPainter extends CustomPainter {
  const _GappedRingPainter({
    required this.colour,
    required this.stroke,
    this.gapDegrees = 34,
  });

  final Color colour;
  final double stroke;
  final double gapDegrees;

  @override
  void paint(Canvas canvas, Size size) {
    final rect = Rect.fromLTWH(
      stroke / 2,
      stroke / 2,
      size.width - stroke,
      size.height - stroke,
    );
    final gap = gapDegrees * math.pi / 180;
    final paint = Paint()
      ..color = colour
      ..style = PaintingStyle.stroke
      ..strokeWidth = stroke
      ..strokeCap = StrokeCap.round;

    // Start just past the top, sweep the full circle minus the gap.
    canvas.drawArc(rect, -math.pi / 2 + gap / 2, 2 * math.pi - gap, false, paint);
  }

  @override
  bool shouldRepaint(_GappedRingPainter old) =>
      old.colour != colour || old.stroke != stroke || old.gapDegrees != gapDegrees;
}

/// Playback ring: the same gapped circle, split into three arcs.
///
/// Solid  = watched
/// Faint  = fetched and sitting in the cache ahead of the playhead
/// Dim    = not fetched yet
///
/// Reading them together shows at a glance whether the buffer is keeping ahead
/// of playback, which is the thing that actually matters on a bounded cache.
class _PlaybackRingPainter extends CustomPainter {
  const _PlaybackRingPainter({
    required this.played,
    required this.bufferedAhead,
    required this.colour,
    this.stroke = 5.0,
    this.gapDegrees = 34,
  });

  final double played;
  final double bufferedAhead;
  final Color colour;
  final double stroke;
  final double gapDegrees;

  @override
  void paint(Canvas canvas, Size size) {
    final rect = Rect.fromLTWH(
      stroke / 2,
      stroke / 2,
      size.width - stroke,
      size.height - stroke,
    );
    final gap = gapDegrees * math.pi / 180;
    final sweepTotal = 2 * math.pi - gap;
    final startAngle = -math.pi / 2 + gap / 2;

    Paint p(Color c) => Paint()
      ..color = c
      ..style = PaintingStyle.stroke
      ..strokeWidth = stroke
      ..strokeCap = StrokeCap.round;

    // Backdrop so the HUD stays readable over bright video.
    canvas.drawCircle(
      Offset(size.width / 2, size.height / 2),
      size.width / 2 - stroke,
      Paint()..color = Colors.black.withOpacity(0.45),
    );

    canvas.drawArc(rect, startAngle, sweepTotal, false, p(Colors.white.withOpacity(0.12)));

    final bufferedSweep =
        (played + bufferedAhead).clamp(0.0, 1.0) * sweepTotal;
    canvas.drawArc(rect, startAngle, bufferedSweep, false, p(colour.withOpacity(0.35)));

    final playedSweep = played.clamp(0.0, 1.0) * sweepTotal;
    canvas.drawArc(rect, startAngle, playedSweep, false, p(colour));
  }

  @override
  bool shouldRepaint(_PlaybackRingPainter old) =>
      old.played != played ||
      old.bufferedAhead != bufferedAhead ||
      old.colour != colour;
}

/// Recessed status light: a dark well cut into the black panel with an inner
/// lamp. Unlit it reads as a socket; lit it glows in the stage colour.
class _StatusLight extends StatelessWidget {
  const _StatusLight({required this.lit, required this.colour});

  final bool lit;
  final Color colour;

  @override
  Widget build(BuildContext context) {
    return Container(
      width: 30,
      height: 30,
      alignment: Alignment.center,
      decoration: BoxDecoration(
        shape: BoxShape.circle,
        // Gradient only: BoxDecoration asserts if given a colour as well.
        border: Border.all(color: Colors.white.withOpacity(0.08), width: 1),
        gradient: const RadialGradient(
          colors: [Color(0xFF000000), Color(0xFF161616)],
          stops: [0.55, 1.0],
        ),
      ),
      child: AnimatedContainer(
        duration: const Duration(milliseconds: 400),
        width: 12,
        height: 12,
        decoration: BoxDecoration(
          shape: BoxShape.circle,
          color: lit ? colour : const Color(0xFF2A2A2A),
          boxShadow: lit
              ? [
                  BoxShadow(
                    color: colour.withOpacity(0.55),
                    blurRadius: 10,
                    spreadRadius: 1,
                  ),
                ]
              : const [],
        ),
      ),
    );
  }
}

/// Inset depth for the kiosk screen: a shadow falling in from the top edge
/// (the panel overhangs the screen) and a faint orange spill from the
/// border, both clipped inside the screen's rounded rect.
class _RecessPainter extends CustomPainter {
  const _RecessPainter({required this.radius});

  final double radius;

  @override
  void paint(Canvas canvas, Size size) {
    // Inside the 2px border, so the shadow never dims the border itself.
    final screen = RRect.fromRectAndRadius(
        (Offset.zero & size).deflate(2), Radius.circular(radius));
    canvas.save();
    canvas.clipRRect(screen);
    // Ring drawn just outside the edge and shifted down: its blur bleeds
    // inward, deepest along the top.
    canvas.drawRRect(
      screen.inflate(10).shift(const Offset(0, 8)),
      Paint()
        ..style = PaintingStyle.stroke
        ..strokeWidth = 28
        ..color = Colors.black.withOpacity(0.9)
        ..maskFilter = const MaskFilter.blur(BlurStyle.normal, 16),
    );
    canvas.drawRRect(
      screen,
      Paint()
        ..style = PaintingStyle.stroke
        ..strokeWidth = 8
        ..color = const Color(0xFFEC5D10).withOpacity(0.16)
        ..maskFilter = const MaskFilter.blur(BlurStyle.normal, 10),
    );
    canvas.restore();
  }

  @override
  bool shouldRepaint(_RecessPainter old) => old.radius != radius;
}
