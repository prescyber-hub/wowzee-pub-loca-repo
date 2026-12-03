import 'dart:async';

import 'stream_diag.dart';

class DisplayCommandBus {
  DisplayCommandBus._();
  static final DisplayCommandBus instance = DisplayCommandBus._();

  final StreamController<Map<String, dynamic>> _controller =
      StreamController<Map<String, dynamic>>.broadcast();

  Map<String, dynamic>? _pendingCommand;
  String? _sessionId;
  DateTime? _lastControllerContact;

  Map<String, dynamic>? get pendingCommand => _pendingCommand;

  Stream<Map<String, dynamic>> get stream => _controller.stream;

  // Real playback state, written by DisplayKiosk as it actually progresses
  // and read by GET /api/v1/display/status. Replaces the endpoint's old
  // hardcoded {ready:true, stage:'connected'}, which lied regardless of what
  // the display was doing. Stages mirror the kiosk dock:
  //   'idle' | 'media loaded' | 'playing / pause' | 'error'
  String _stage = 'idle';
  String? _nowPlaying;
  String? _lastError;
  bool _playing = false;
  bool _fullscreen = false;
  int _positionMs = 0;
  int _durationMs = 0;
  double _bufferPct = 0;

  /// Seconds of content past the playhead, read from mpv's demuxer cache by
  /// the kiosk's decode probe. Nothing else can know it.
  double _bufferedAheadSecs = 0;
  set bufferedAheadSecs(double v) => _bufferedAheadSecs = v;

  /// 'decode-bound' | 'render-bound', set once the kiosk classifies frame loss.
  String? _lossDiagnosis;
  set lossDiagnosis(String? v) => _lossDiagnosis = v;

  String get stage => _stage;
  String? get nowPlaying => _nowPlaying;
  String? get lastError => _lastError;
  bool get playing => _playing;
  bool get fullscreen => _fullscreen;
  String? get sessionId => _sessionId;
  DateTime? get lastControllerContact => _lastControllerContact;
  void touchController() {
    _lastControllerContact = DateTime.now();
  }

  String beginSession(String sessionId) {
    _sessionId = sessionId;
    reportStage('connected');
    return sessionId;
  }

  bool acceptsSession(String? sessionId) =>
      _sessionId != null && sessionId != null && sessionId == _sessionId;

  void endSession() {
    // Phone left — stop media so the TV does not keep playing offline.
    if (_sessionId != null) {
      setCommand({'action': 'stop', 'session_id': _sessionId});
    }
    _sessionId = null;
    _pendingCommand = null;
    _lastControllerContact = null;
    reportStage('idle');
  }

  /// Whether the display is genuinely showing (or ready to show) media, as
  /// opposed to the old always-true value. idle/error are NOT ready.
  bool get isReady =>
      _stage == 'media loaded' ||
      _stage == 'buffering' ||
      _stage == 'playing / pause';

  void reportStage(String stage, {String? nowPlaying, String? error, bool? playing, bool? fullscreen, double? bufferPct}) {
    // Record the transitions, not every call: the stage is reported on a timer
    // during prefill, and a line per tick would bury the three or four moments
    // that actually explain a run. A stage change, or progress that has really
    // moved, is what a tester needs to see afterwards.
    final pctMoved = bufferPct != null && (bufferPct - _bufferPct).abs() >= 0.05;
    if (stage != _stage || error != null || pctMoved) {
      StreamDiag.log('stage', stage, data: {
        if (bufferPct != null) 'buffer_pct': double.parse(bufferPct.toStringAsFixed(3)),
        if (playing != null) 'playing': playing,
        if (nowPlaying != null) 'now_playing': nowPlaying,
        if (error != null) 'error': error,
      });
    }
    _stage = stage;
    if (nowPlaying != null) _nowPlaying = nowPlaying;
    if (error != null) _lastError = error;
    if (playing != null) _playing = playing;
    if (fullscreen != null) _fullscreen = fullscreen;
    if (bufferPct != null) _bufferPct = bufferPct.clamp(0.0, 1.0);
    if (stage == 'idle' || stage == 'error' || stage == 'connected') {
      _playing = false;
      _fullscreen = false;
    }
  }

  void setFullscreen(bool value) {
    _fullscreen = value;
  }

  /// Include real playhead from the kiosk player/cache so the phone buffer
  /// bar tracks display progression (was always 0 without these fields).
  Map<String, dynamic> statusSnapshot() {
    final dur = _durationMs;
    final pos = _positionMs;
    final played = dur > 0 ? (pos / dur).clamp(0.0, 1.0) : 0.0;
    return {
      'success': true,
      'mode': 'BOT_DISPLAY_MODE',
      'current_stage': _stage,
      'now_playing': _nowPlaying,
      'error': _lastError,
      'ready': isReady,
      'session_id': _sessionId,
      'playing': _playing,
      'fullscreen': _fullscreen,
      'position_ms': pos,
      'duration_ms': dur,
      'played': played,
      // Was hardcoded 0.0, so a TV sitting on minutes of buffer reported an
      // empty one — which is why a deep cache looked identical to a starved
      // stream. This is mpv's own demuxer cache depth: the seconds of content
      // already in hand beyond the playhead. It is the number that explains a
      // kiosk still playing ten minutes after the phone left the network.
      'buffered_ahead_secs': _bufferedAheadSecs,
      'buffer_pct': _bufferPct,
      'loss_diagnosis': _lossDiagnosis,
    };
  }

  void reportPlayhead(Duration position, Duration duration) {
    _positionMs = position.inMilliseconds;
    if (duration > Duration.zero) {
      _durationMs = duration.inMilliseconds;
    }
  }

  void setCommand(Map<String, dynamic> command) {
    _pendingCommand = command;
    if (!_controller.isClosed) {
      _controller.add(command);
    }
  }

  void dispose() {
    _controller.close();
  }
}
