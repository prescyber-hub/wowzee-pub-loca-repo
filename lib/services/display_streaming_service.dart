import 'dart:async';
import 'dart:convert';
import 'dart:math';

import 'package:flutter/foundation.dart';
import 'package:http/http.dart' as http;

/// App-level display streaming client and session owner.
///
/// Android TV Remote is intentionally outside this service. This protocol is
/// for Loca V6 kiosk-to-phone streaming after the display app is discoverable.
///
/// This is the *only* channel torrent playback should ever travel through.
/// TvRemoteService.openUrl()/launchApp() actively refuse anything shaped like
/// a stream URL (see their doc comments) specifically so playback can't leak
/// out through the generic ATV Remote browser-launch channel by accident.
class DisplayStreamingService extends ChangeNotifier {
  DisplayStreamingService._();
  static final DisplayStreamingService instance = DisplayStreamingService._();

  String? _displayHost;
  static const int defaultKioskPort = 8440;
  int _displayPort = defaultKioskPort;
  String? _sessionId;
  String? _lastError;
  Map<String, dynamic>? _status;
  int _statusFailCount = 0;

  String? get displayHost => _displayHost;

  /// HTTP port of the selected kiosk. Adopted from the `_wowzee._tcp` SRV
  /// record (or the probe's fallback) — the scan sheet passes it in, so a
  /// kiosk on a non-default port is still reachable.
  int get displayPort => _displayPort;
  String? get sessionId => _sessionId;
  String? get lastError => _lastError;
  Map<String, dynamic>? get status => _status == null ? null : Map.unmodifiable(_status!);
  bool get hasSession => _displayHost != null && _sessionId != null;

  /// Selects the kiosk at [host]:[port] as the streaming target.
  ///
  /// [port] defaults to the well-known kiosk port for the legacy call sites
  /// (share-session handshake, wowzee-peer listener). The scan sheet passes
  /// the record's own port so SRV-advertised ports survive selection.
  void selectDisplay(String host, {int? port}) {
    final resolved = port ?? defaultKioskPort;
    if (_displayHost == host && _displayPort == resolved) return;
    _displayHost = host;
    _displayPort = resolved;
    _sessionId = null;
    _status = null;
    _lastError = null;
    notifyListeners();
  }

  void clearDisplay() {
    _displayHost = null;
    _displayPort = defaultKioskPort;
    _sessionId = null;
    _status = null;
    notifyListeners();
  }

  Future<bool> createSession({String? host, int? port}) async {
    if (host != null) selectDisplay(host, port: port);
    final target = _displayHost;
    final targetPort = _displayPort;
    if (target == null || target.isEmpty) return false;
    // A kiosk already decoding on a weak SoC (Mali-450) and serving the video
    // range requests answers its HTTP server slowly, so a tight 5s timeout
    // made a second cast fail with "Future not completed" while the first
    // title stayed on screen. Give it room, and retry once.
    Object? lastErr;
    for (var attempt = 0; attempt < 2; attempt++) {
      try {
        final response = await http
            .post(_uri(target, '/api/v1/display/session', null, targetPort))
            .timeout(const Duration(seconds: 20));
        final data = _decode(response);
        if (response.statusCode < 200 || response.statusCode >= 300 || data['success'] != true) {
          throw StateError(data['error']?.toString() ?? 'Display session rejected');
        }
        _sessionId = data['session_id']?.toString();
        _lastError = null;
        notifyListeners();
        return _sessionId != null;
      } catch (e) {
        lastErr = e;
        if (attempt == 0) await Future.delayed(const Duration(milliseconds: 600));
      }
    }
    _lastError = lastErr.toString();
    notifyListeners();
    return false;
  }

  Future<bool> ensureSession() async => hasSession || await createSession();

  Future<bool> play({
    required String streamUrl,
    required String title,
    required String mimeType,
    int? startPositionMs,
  }) async {
    if (!await ensureSession()) return false;
    final target = _displayHost;
    final targetPort = _displayPort;
    final session = _sessionId;
    if (target == null || session == null) return false;
    try {
      final response = await http
          .post(
            _uri(target, '/api/v1/display/play', null, targetPort),
            headers: {'Content-Type': 'application/json'},
            body: jsonEncode({
              'session_id': session,
              'stream_url': streamUrl,
              'title': title,
              'mime_type': mimeType,
              if (startPositionMs != null && startPositionMs > 0)
                'position_ms': startPositionMs,
            }),
          )
          .timeout(const Duration(seconds: 25));
      final data = _decode(response);
      if (response.statusCode < 200 || response.statusCode >= 300 || data['success'] != true) {
        throw StateError(data['error']?.toString() ?? 'Display rejected stream');
      }
      _lastError = null;
      notifyListeners();
      return true;
    } catch (e) {
      _lastError = e.toString();
      notifyListeners();
      return false;
    }
  }

  /// Is the kiosk alive? Answers WITHOUT a session.
  ///
  /// `/api/v1/display/status` is session-gated, so a kiosk that is up and
  /// perfectly healthy answers `{"success":false,"error":"Invalid display
  /// session"}` to a probe made before any session exists. refreshStatus()
  /// turns that into null, which the caller could only read as "TV
  /// unreachable" -- so the first cast of a session failed on the fail-fast
  /// check and never reached play(), which is the very call that would have
  /// created the session. `/api/v1/diag` is deliberately not session-gated
  /// (see _diagDump in micro-server.dart) and both halves serve it, so it
  /// answers the question actually being asked here: is anything there.
  Future<bool> pingDisplay() async {
    final target = _displayHost;
    final targetPort = _displayPort;
    if (target == null || target.isEmpty) return false;
    try {
      final response = await http
          .get(_uri(target, '/api/v1/diag', null, targetPort))
          .timeout(const Duration(seconds: 5));
      return response.statusCode >= 200 && response.statusCode < 300;
    } catch (e) {
      _lastError = e.toString();
      return false;
    }
  }

  Future<Map<String, dynamic>?> refreshStatus() async {
    final target = _displayHost;
    final targetPort = _displayPort;
    if (target == null) return null;
    try {
      final response = await http
          .get(_uri(target, '/api/v1/display/status',
              {'session_id': _sessionId}, targetPort))
          .timeout(const Duration(seconds: 5));
      final data = _decode(response);
      if (response.statusCode < 200 || response.statusCode >= 300 || data['success'] != true) {
        throw StateError(data['error']?.toString() ?? 'Display status unavailable');
      }
      _status = data;
      _lastError = data['error']?.toString();
      _statusFailCount = 0;
      notifyListeners();
      return data;
    } catch (e) {
      _lastError = e.toString();
      _statusFailCount += 1;
      if (_statusFailCount >= 8) {
        debugPrint(
          '[DisplayStreaming] status failed ${_statusFailCount}x (session kept for control)',
        );
      }
      notifyListeners();
      return null;
    }
  }

  Future<bool> control(String action, {int? positionMs}) async {
    final target = _displayHost;
    final targetPort = _displayPort;
    if (target == null) return false;
    if (_sessionId == null) await ensureSession();
    final session = _sessionId;
    if (session == null) return false;
    try {
      final response = await http
          .post(
            _uri(target, '/api/v1/display/control', null, targetPort),
            headers: {'Content-Type': 'application/json'},
            body: jsonEncode({
              'session_id': session,
              'action': action,
              if (positionMs != null) 'position_ms': positionMs,
            }),
          )
          .timeout(const Duration(seconds: 5));
      final data = _decode(response);
      if (response.statusCode < 200 || response.statusCode >= 300 || data['success'] != true) {
        throw StateError(data['error']?.toString() ?? 'Display control rejected');
      }
      // Don't block the control's return on a status GET. Held seek fires every
      // 300ms; awaiting a second round-trip per tick (on top of the POST) piled
      // requests up against the kiosk's decode-busy isolate and made pause/seek
      // feel dead or lurchy. A held seek skips the refresh entirely; everything
      // else refreshes in the background.
      if (action != 'seek' && action != 'seek_by') {
        unawaited(refreshStatus());
      }
      return true;
    } catch (e) {
      _lastError = e.toString();
      notifyListeners();
      return false;
    }
  }

  Future<void> closeSession() async {
    // Stop TV playback before session teardown so media does not keep
    // running after the phone leaves / disconnects.
    try {
      await control('stop');
    } catch (e) {
      debugPrint('Display stop before close failed: $e');
    }
    final target = _displayHost;
    final targetPort = _displayPort;
    final session = _sessionId;
    if (target != null && session != null) {
      try {
        await http
            .delete(
                _uri(target, '/api/v1/display/session', {'session_id': session}, targetPort))
            .timeout(const Duration(seconds: 5));
      } catch (e) {
        debugPrint('Display session close failed: $e');
      }
    }
    _sessionId = null;
    _status = null;
    notifyListeners();
  }

  Uri _uri(String host, String path,
      [Map<String, String?>? query, int? portOverride]) {
    final filtered = <String, String>{
      for (final entry in (query ?? {}).entries)
        if (entry.value != null && entry.value!.isNotEmpty) entry.key: entry.value!,
    };
    final port = portOverride ?? _displayPort;
    return Uri.parse('http://$host:$port$path')
        .replace(queryParameters: filtered);
  }

  Map<String, dynamic> _decode(http.Response response) {
    if (response.body.isEmpty) return <String, dynamic>{};
    final decoded = jsonDecode(response.body);
    return decoded is Map ? Map<String, dynamic>.from(decoded) : <String, dynamic>{};
  }

  static String newSessionId() {
    final random = Random.secure();
    final bytes = List<int>.generate(18, (_) => random.nextInt(256));
    return base64Url.encode(bytes).replaceAll('=', '');
  }
}
