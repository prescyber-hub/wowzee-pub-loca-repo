import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:math' as math;

import 'package:flutter/foundation.dart';
import 'package:http/http.dart' as http;
import 'package:path_provider/path_provider.dart';

import 'stream_diag.dart';

/// Bounded, playhead-aware media cache for the TV kiosk.
///
/// The kiosk plays from disk, not straight off the phone's HTTP server, so a
/// phone leaving the network does not kill playback. The cache is deliberately
/// bounded: a TV has far less free space than a movie sometimes needs.
///
/// Shape of it:
///   * Budget = min(25% of free space, [devCapBytes]). The fraction protects a
///     nearly-full TV; the cap keeps development predictable. If the whole file
///     fits inside the budget it is simply pulled entire and eviction never runs.
///   * The file is fetched in fixed-size segments via HTTP Range requests.
///   * A fetch-ahead loop keeps pulling forward of the playhead while there is
///     budget left.
///   * When the budget is reached, the OLDEST WATCHED segments are dropped
///     first, but never the [rewindMargin] behind the playhead -- so a small
///     seek back is instant rather than a re-fetch. Segments ahead of the
///     playhead are never evicted.
///
/// Rather than embed a native Media3 player, this exposes the assembled bytes
/// over a loopback HTTP server, so media_kit (or any HTTP player) can consume it as an
/// ordinary URL and the kiosk's ring overlay stays a plain Flutter widget.
class PlaybackCacheService extends ChangeNotifier {
  PlaybackCacheService._();
  static final PlaybackCacheService instance = PlaybackCacheService._();

  /// Loopback port for the proxy. Separate from the microserver on 8440 so
  /// none of that routing has to change.
  static const int proxyPort = 8441;

  static const int segmentBytes = 8 * 1024 * 1024; // 8 MB — fewer Range RTTs on hotspot
  static const int devCapBytes = 500 * 1024 * 1024; // 500 MB dev ceiling
  static const double freeSpaceFraction = 0.25;
  static const Duration rewindMargin = Duration(seconds: 60);

  HttpServer? _server;
  Directory? _cacheDir;

  /// Decoder health as last reported by the kiosk player, surfaced on
  /// `/status` so the stream monitor reads delivery and decode together.
  /// Keys: hwdec, fps, drops, drops_decoder.
  Map<String, dynamic> _decodeStats = const {};
  set decodeStats(Map<String, dynamic> v) => _decodeStats = v;
  Map<String, dynamic> get decodeStats => _decodeStats;

  String? _sourceUrl;
  String? get sourceUrl => _sourceUrl;

  int _totalBytes = 0;
  int get totalBytes => _totalBytes;

  int _budgetBytes = devCapBytes;
  int get budgetBytes => _budgetBytes;

  /// Segment index -> file on disk. Sparse: a segment may be evicted and later
  /// refetched, so absence is normal rather than an error.
  final Map<int, File> _segments = {};

  /// Segments currently being fetched, so the loop and a range request racing
  /// for the same segment do not both pull it.
  final Map<int, Future<File?>> _inFlight = {};

  Duration _position = Duration.zero;
  Duration _duration = Duration.zero;
  Duration get position => _position;
  Duration get duration => _duration;

  bool _preparing = false;
  bool get isPreparing => _preparing;
  String? _lastError;
  String? get lastError => _lastError;

  Timer? _fetchTimer;

  /// Set by the kiosk so transport commands from the phone reach the player.
  /// (action, positionMs) -- positionMs only meaningful for 'seek'.
  void Function(String action, int? positionMs)? onControl;

  /// Bytes currently on disk.
  int get cachedBytes => _segments.length * segmentBytes;

  /// Cumulative bytes fetched from the phone this session (NOT bounded by
  /// eviction) — the receiver-side total for the stream monitor.
  int _receivedTotal = 0;
  int get receivedTotal => _receivedTotal;

  /// 0..1 of the whole file that has been fetched at least once.
  double get fetchedFraction {
    if (_totalBytes <= 0) return 0;
    final total = (_totalBytes / segmentBytes).ceil();
    if (total == 0) return 0;
    return _highestContiguousFrom(_segmentOf(_positionBytes)) / total;
  }

  /// Fraction of the file buffered ahead of the playhead, for the ring.
  double get bufferedAheadFraction {
    if (_totalBytes <= 0) return 0;
    final total = (_totalBytes / segmentBytes).ceil();
    if (total == 0) return 0;
    final head = _segmentOf(_positionBytes);
    var n = 0;
    for (var i = head; i < total; i++) {
      if (!_segments.containsKey(i)) break;
      n++;
    }
    return n / total;
  }

  /// Fraction of the file cached BEHIND the playhead — the instant-rewind
  /// window (bounded by the rewind margin / eviction). Paired with
  /// [bufferedAheadFraction] it tells the UI how far a seek stays local.
  double get bufferedBehindFraction {
    if (_totalBytes <= 0) return 0;
    final total = (_totalBytes / segmentBytes).ceil();
    if (total == 0) return 0;
    final head = _segmentOf(_positionBytes);
    var n = 0;
    for (var i = head - 1; i >= 0; i--) {
      if (!_segments.containsKey(i)) break;
      n++;
    }
    return n / total;
  }

  double get playedFraction {
    if (_duration.inMilliseconds <= 0) return 0;
    return (_position.inMilliseconds / _duration.inMilliseconds).clamp(0.0, 1.0);
  }

  int get _positionBytes {
    if (_duration.inMilliseconds <= 0 || _totalBytes <= 0) return 0;
    return ((_position.inMilliseconds / _duration.inMilliseconds) * _totalBytes)
        .round()
        .clamp(0, _totalBytes);
  }

  int _segmentOf(int byteOffset) => byteOffset ~/ segmentBytes;

  int _highestContiguousFrom(int start) {
    var n = 0;
    var i = start;
    while (_segments.containsKey(i)) {
      n++;
      i++;
    }
    return n;
  }

  /// Local URL for video_player to open.
  String get localStreamUrl => 'http://127.0.0.1:$proxyPort/stream';

  // ---------------------------------------------------------------- lifecycle

  /// Point the cache at a phone-only source (HTTP Range). Prefills until
  /// [readyFraction] of the file (at least [readyMinBytes]) is contiguous
  /// from byte 0, then returns so the player can open [localStreamUrl].
  /// Background fetch-ahead keeps pulling **from the same phone URL only**.
  Future<bool> start(
    String sourceUrl, {
    double readyFraction = 0.50,
    int readyMinBytes = 64 * 1024 * 1024,
    void Function(double fraction)? onProgress,
  }) async {
    await stop();
    _preparing = true;
    _lastError = null;
    _sourceUrl = sourceUrl;
    notifyListeners();

    try {
      _cacheDir = Directory(
        '${(await getTemporaryDirectory()).path}/wowzee_playback',
      );
      if (await _cacheDir!.exists()) {
        await _cacheDir!.delete(recursive: true);
      }
      await _cacheDir!.create(recursive: true);

      _budgetBytes = await _computeBudget();
      _totalBytes = await _probeLength(sourceUrl);
      if (_totalBytes <= 0) {
        throw Exception('Source did not report a length');
      }

      // Low-storage box (e.g. a 1GB-internal smart TV): if the cache budget
      // can't even hold the ready gate, the ring DEADLOCKS — it can't buffer
      // enough to start, and with the playhead at 0 nothing behind it is
      // evictable, so it can never grow past the first few segments. Bail FAST
      // (before the proxy + the 45s prefill) so the kiosk plays DIRECT from the
      // phone into mpv's RAM cache instead of thrashing and timing out. Direct
      // is viable here: the LAN is far faster than the bitrate.
      final viableBudget = math.min(_totalBytes, readyMinBytes);
      if (_budgetBytes < viableBudget) {
        throw Exception(
          'cache budget ${_fmt(_budgetBytes)} < ${_fmt(viableBudget)} needed '
          '(low storage) — use direct stream',
        );
      }

      await _startProxy();
      onProgress?.call(0.05);

      // Phone-strict ready gate: ~30% (or min 30 MB), never more than budget.
      // Cap wall time so a dead Range path cannot leave the TV at 0% forever.
      final wantBytes = math.min(
        _totalBytes,
        math.min(
          _budgetBytes,
          math.max(readyMinBytes, (_totalBytes * readyFraction).round()),
        ),
      );
      final totalSeg = (_totalBytes / segmentBytes).ceil();
      final wantSeg = math.min(totalSeg, (wantBytes / segmentBytes).ceil());
      debugPrint(
        '[playback] phone-strict prefill 0..$wantSeg '
        '(${_fmt(wantBytes)} of ${_fmt(_totalBytes)})',
      );
      const prefillDeadline = Duration(seconds: 75);
      // 2 parallel Ranges: enough throughput without starving the phone radio.
      const prefillConcurrency = 2;
      final prefillStarted = DateTime.now();
      bool pastDeadline() =>
          DateTime.now().difference(prefillStarted) > prefillDeadline;
      void reportProgress() {
        final frac = _totalBytes > 0
            ? (cachedBytes / _totalBytes).clamp(0.0, 1.0)
            : 0.0;
        // Time floor so the UI is never stuck at 0% while work is in flight.
        final elapsed = DateTime.now().difference(prefillStarted);
        final timeFloor =
            (elapsed.inMilliseconds / prefillDeadline.inMilliseconds)
                .clamp(0.0, 0.9);
        onProgress?.call(frac > timeFloor ? frac : timeFloor);
        notifyListeners();
      }

      var consecutiveFails = 0;
      // Throughput bail. The storage check above only catches a box too small
      // to hold the gate; it says nothing about a link too slow to fill it. On
      // a weak LAN the ring crawled (2% after a minute), burned the whole
      // deadline, and only THEN fell back to direct — by which time the phone
      // had already given up and shown "the TV did not start playback", even
      // though direct play then worked fine. Measure the real rate once a
      // batch has landed and bail immediately when the arithmetic says the
      // gate is unreachable, so the fallback happens while anyone is still
      // waiting for it.
      const rateCheckAfter = Duration(seconds: 8);
      var rateChecked = false;

      // Pull segments in small concurrent batches instead of one 4MB round-trip
      // at a time — sequential prefill was the stall that left the ring empty
      // and the bar near 0 while a single slow Range request was in flight.
      for (var base = 0; base < wantSeg; base += prefillConcurrency) {
        if (pastDeadline()) {
          debugPrint('[playback] prefill deadline — cached ${_fmt(cachedBytes)}');
          break;
        }
        final batch = <Future<File?>>[];
        for (var j = base; j < math.min(base + prefillConcurrency, wantSeg); j++) {
          batch.add(_ensureSegment(j));
        }
        final results = await Future.wait(batch);
        if (results.every((r) => r == null)) {
          consecutiveFails += batch.length;
          if (cachedBytes == 0 && consecutiveFails >= 2) {
            throw Exception(
              'phone Range prefill failed (no segments); use direct stream',
            );
          }
        } else {
          consecutiveFails = 0;
        }
        reportProgress();
        if (cachedBytes >= wantBytes) break;

        // Once enough time has passed to measure honestly, project the rate
        // over the remaining budget. If the gate cannot be reached, stop now
        // rather than at the deadline.
        final elapsed = DateTime.now().difference(prefillStarted);
        if (!rateChecked && elapsed >= rateCheckAfter && cachedBytes > 0) {
          rateChecked = true;
          final bytesPerSec = cachedBytes / elapsed.inMilliseconds * 1000;
          final remaining = prefillDeadline - elapsed;
          final projected =
              cachedBytes + bytesPerSec * remaining.inMilliseconds / 1000;
          // Log the rate whether or not it bails. This is the measurement that
          // separates a network ceiling from a decode ceiling: a run that
          // pulls well above the media's own bitrate and still plays slow is
          // not short of bytes, and no amount of buffer tuning will fix it.
          StreamDiag.log('cache', 'prefill rate measured', data: {
            'bytes_per_sec': bytesPerSec.round(),
            'cached': cachedBytes,
            'want': wantBytes,
            'projected': projected.round(),
            'will_bail': projected < wantBytes,
          });
          if (projected < wantBytes) {
            throw Exception(
              'prefill too slow: ${_fmt(bytesPerSec.round())}/s projects '
              '${_fmt(projected.round())} of ${_fmt(wantBytes)} by the '
              'deadline — use direct stream',
            );
          }
        }
      }

      // Prefer a partial local runway over falling back to live Range from the
      // phone (that path is the slow A/V-desync source). 16 MB is enough for
      // media_kit to start while fetch-ahead keeps filling.
      if (cachedBytes < 16 * 1024 * 1024) {
        throw Exception(
          'phone-strict cache empty after prefill '
          '(${_lastError ?? "no data from phone"})',
        );
      }
      if (cachedBytes < wantBytes) {
        debugPrint(
          '[playback] partial prefill ${_fmt(cachedBytes)} of ${_fmt(wantBytes)} '
          '— still playing from local proxy + fetch-ahead',
        );
      }

      _fetchTimer = Timer.periodic(
        const Duration(milliseconds: 350),
        (_) => unawaited(_fetchAhead()),
      );

      _preparing = false;
      onProgress?.call(
        _totalBytes > 0 ? (cachedBytes / _totalBytes).clamp(0.0, 1.0) : 1.0,
      );
      notifyListeners();
      StreamDiag.log('cache', 'local runway ready', data: {
        'cached': cachedBytes,
        'source_total': _totalBytes,
        'budget': _budgetBytes,
        'prefill_ms': DateTime.now().difference(prefillStarted).inMilliseconds,
      });
      return true;
    } catch (e) {
      _preparing = false;
      _lastError = e.toString();
      // Every bail above lands here, so this is the single line that says the
      // kiosk gave up on the local cache and fell back to direct Range play —
      // the path that produces audio ahead of video.
      StreamDiag.log('cache', 'cache path abandoned → direct play',
          data: {'reason': e.toString()});
      notifyListeners();
      return false;
    }
  }

  Future<void> stop() async {
    _fetchTimer?.cancel();
    _fetchTimer = null;
    await _server?.close(force: true);
    _server = null;
    _segments.clear();
    _inFlight.clear();
    _receivedTotal = 0;
    _totalBytes = 0;
    _position = Duration.zero;
    _duration = Duration.zero;
    _sourceUrl = null;
    try {
      if (_cacheDir != null && await _cacheDir!.exists()) {
        await _cacheDir!.delete(recursive: true);
      }
    } catch (_) {}
    notifyListeners();
  }

  /// Fed by the player so eviction and fetch-ahead know where we are.
  void updatePlayhead(Duration position, Duration duration) {
    _position = position;
    _duration = duration;
    notifyListeners();
  }

  // ------------------------------------------------------------------ budget

  Future<int> _computeBudget() async {
    try {
      final dir = _cacheDir ?? await getTemporaryDirectory();
      final stat = await dir.stat();
      // Dart exposes no free-space API; ask the platform.
      final free = await _freeSpaceBytes(dir.path);
      if (free > 0) {
        final fraction = (free * freeSpaceFraction).round();
        final budget = math.min(fraction, devCapBytes);
        debugPrint('[playback] free=${_fmt(free)} -> budget ${_fmt(budget)}');
        return math.max(budget, segmentBytes * 4); // never absurdly small
      }
      debugPrint('[playback] free space unknown (stat ${stat.type}); using dev cap');
    } catch (e) {
      debugPrint('[playback] budget probe failed: $e');
    }
    return devCapBytes;
  }

  Future<int> _freeSpaceBytes(String path) async {
    // `df -k <path>` is present on every Android build and avoids adding a
    // plugin just to read one number.
    try {
      final r = await Process.run('df', ['-k', path]);
      if (r.exitCode == 0) {
        final lines = r.stdout.toString().trim().split('\n');
        if (lines.length >= 2) {
          final cols = lines.last.split(RegExp(r'\s+'));
          // Available column is 4th on Android's df output.
          if (cols.length >= 4) {
            final kb = int.tryParse(cols[3]);
            if (kb != null) return kb * 1024;
          }
        }
      }
    } catch (_) {}
    return 0;
  }

  // ------------------------------------------------------------- fetch logic

  Future<int> _probeLength(String url) async {
    // Prefer HEAD; fall back to a 1-byte range, since not every server
    // implements HEAD (ours does, but the source may change).
    try {
      final head = await http.head(Uri.parse(url)).timeout(const Duration(seconds: 10));
      final len = head.headers['content-length'];
      if (head.statusCode < 400 && len != null) return int.tryParse(len) ?? 0;
    } catch (_) {}
    try {
      final req = http.Request('GET', Uri.parse(url))
        ..headers['Range'] = 'bytes=0-0';
      final resp = await req.send().timeout(const Duration(seconds: 10));
      final cr = resp.headers['content-range'];
      if (cr != null && cr.contains('/')) {
        return int.tryParse(cr.split('/').last) ?? 0;
      }
    } catch (e) {
      debugPrint('[playback] length probe failed: $e');
    }
    return 0;
  }

  File _segmentFile(int index) => File('${_cacheDir!.path}/seg_$index.part');

  Future<File?> _ensureSegment(int index) {
    final existing = _segments[index];
    if (existing != null) return Future.value(existing);
    final pending = _inFlight[index];
    if (pending != null) return pending;

    final future = _fetchSegment(index).whenComplete(() => _inFlight.remove(index));
    _inFlight[index] = future;
    return future;
  }

  Future<File?> _fetchSegment(int index) async {
    final url = _sourceUrl;
    if (url == null || _totalBytes <= 0) return null;
    final start = index * segmentBytes;
    if (start >= _totalBytes) return null;
    final end = math.min(start + segmentBytes, _totalBytes) - 1;

    try {
      final req = http.Request('GET', Uri.parse(url))
        ..headers['Range'] = 'bytes=$start-$end';
      final resp = await req.send().timeout(const Duration(seconds: 45));
      if (resp.statusCode != 206 && resp.statusCode != 200) {
        throw Exception('Range request returned ${resp.statusCode}');
      }
      final f = _segmentFile(index);
      // Stream straight to disk instead of buffering the whole 4MB segment in
      // the isolate heap — keeps the event loop (control + /status) responsive.
      final sink = f.openWrite();
      try {
        await resp.stream.pipe(sink); // awaits and closes the sink
      } catch (e) {
        try { await sink.close(); } catch (_) {}
        try { if (await f.exists()) await f.delete(); } catch (_) {}
        rethrow;
      }
      _segments[index] = f;
      _receivedTotal += (end - start + 1); // cumulative, for the monitor
      await _evictIfNeeded();
      notifyListeners();
      return f;
    } catch (e) {
      debugPrint('[playback] segment $index failed: $e');
      _lastError = e.toString();
      return null;
    }
  }

  /// Pull forward of the playhead while budget allows.
  /// Always try to keep at least [minAheadSegments] segments ahead so ±10s
  /// seeks stay local to the cache proxy.
  Future<void> _fetchAhead() async {
    if (_totalBytes <= 0 || _sourceUrl == null) return;
    final totalSegments = (_totalBytes / segmentBytes).ceil();
    final head = _segmentOf(_positionBytes);
    // Prefer contiguous runway over flooding the link (A/V desync cause).
    const minAheadSegments = 6;
    const aheadConcurrency = 2;

    // Priority: fill the immediate window ahead of the playhead concurrently so
    // normal playback and a ±seek stay inside the local cache.
    final near = <Future<File?>>[];
    final limit = math.min(totalSegments, head + minAheadSegments + 1);
    for (var i = head; i < limit; i++) {
      if (_segments.containsKey(i) || _inFlight.containsKey(i)) continue;
      near.add(_ensureSegment(i));
    }
    if (near.isNotEmpty) await Future.wait(near);

    // Opportunistic fill further ahead while budget remains, a batch at a time.
    var i = limit;
    while (i < totalSegments && cachedBytes < _budgetBytes) {
      final batch = <Future<File?>>[];
      for (var k = 0; k < aheadConcurrency && i < totalSegments; k++, i++) {
        if (_segments.containsKey(i) || _inFlight.containsKey(i)) continue;
        batch.add(_ensureSegment(i));
      }
      if (batch.isEmpty) break;
      await Future.wait(batch);
    }
  }


  /// Drop the oldest watched segments, keeping the rewind margin intact.
  Future<void> _evictIfNeeded() async {
    if (cachedBytes <= _budgetBytes) return;

    final head = _segmentOf(_positionBytes);
    // How many segments the margin covers, derived from bitrate so the margin
    // is a duration rather than a byte count.
    var marginSegments = 1;
    if (_duration.inSeconds > 0 && _totalBytes > 0) {
      final bytesPerSecond = _totalBytes / _duration.inSeconds;
      marginSegments =
          math.max(1, ((bytesPerSecond * rewindMargin.inSeconds) / segmentBytes).ceil());
    }
    final protectFrom = math.max(0, head - marginSegments);

    final evictable = _segments.keys.where((i) => i < protectFrom).toList()..sort();
    for (final i in evictable) {
      if (cachedBytes <= _budgetBytes) break;
      try {
        await _segments[i]!.delete();
      } catch (_) {}
      _segments.remove(i);
    }

    if (cachedBytes > _budgetBytes) {
      debugPrint('[playback] over budget with nothing evictable — '
          'margin is holding ${_fmt(cachedBytes)}');
    }
  }

  // ------------------------------------------------------------------- proxy

  Future<void> _startProxy() async {
    // Bound to anyIPv4, not loopback: video_player connects over 127.0.0.1,
    // but the phone needs to reach /control and /status on the LAN.
    _server = await HttpServer.bind(InternetAddress.anyIPv4, proxyPort, shared: true);
    _server!.listen((req) async {
      if (req.uri.path == '/status') {
        req.response
          ..statusCode = HttpStatus.ok
          ..headers.contentType = ContentType.json
          ..write(jsonEncode({
            'position_ms': _position.inMilliseconds,
            'duration_ms': _duration.inMilliseconds,
            'played': playedFraction,
            'buffered_ahead': bufferedAheadFraction,
            'buffered_behind': bufferedBehindFraction,
            'cached_bytes': cachedBytes,
            'received_total': _receivedTotal,
            'budget_bytes': _budgetBytes,
            'total_bytes': _totalBytes,
            'preparing': _preparing,
            'error': _lastError,
            // Decode telemetry pushed by the kiosk player. Lets one monitor run
            // say decode-bound vs throughput-bound: if rx climbs fine but
            // drops rise and fps sits under the source rate, the transport is
            // healthy and the SoC is the ceiling — no transport change helps.
            ..._decodeStats,
          }));
        await req.response.close();
        return;
      }
      if (req.uri.path == '/control') {
        final body = await utf8.decoder.bind(req).join();
        final cmd = (jsonDecode(body.isEmpty ? '{}' : body) as Map)['action']?.toString();
        final seekMs = int.tryParse(
            (jsonDecode(body.isEmpty ? '{}' : body) as Map)['position_ms']?.toString() ?? '');
        onControl?.call(cmd ?? '', seekMs);
        req.response
          ..statusCode = HttpStatus.ok
          ..headers.contentType = ContentType.json
          ..write(jsonEncode({'ok': true, 'action': cmd}));
        await req.response.close();
        return;
      }
      if (req.uri.path != '/stream') {
        req.response.statusCode = HttpStatus.notFound;
        await req.response.close();
        return;
      }
      try {
        await _serveRange(req);
      } catch (e) {
        debugPrint('[playback] proxy error: $e');
        try {
          req.response.statusCode = HttpStatus.internalServerError;
          await req.response.close();
        } catch (_) {}
      }
    });
    debugPrint('[playback] proxy on $localStreamUrl');
  }

  Future<void> _serveRange(HttpRequest req) async {
    final rangeHeader = req.headers.value(HttpHeaders.rangeHeader);
    var start = 0;
    var end = _totalBytes - 1;

    if (rangeHeader != null && rangeHeader.startsWith('bytes=')) {
      final spec = rangeHeader.substring(6).split('-');
      start = int.tryParse(spec[0]) ?? 0;
      if (spec.length > 1 && spec[1].isNotEmpty) {
        end = int.tryParse(spec[1]) ?? end;
      }
    }
    end = math.min(end, _totalBytes - 1);
    if (start > end) {
      req.response.statusCode = HttpStatus.requestedRangeNotSatisfiable;
      await req.response.close();
      return;
    }

    req.response
      ..statusCode = rangeHeader == null ? HttpStatus.ok : HttpStatus.partialContent
      ..headers.set(HttpHeaders.acceptRangesHeader, 'bytes')
      ..headers.set(HttpHeaders.contentTypeHeader, 'video/mp4')
      ..headers.set(HttpHeaders.contentLengthHeader, '${end - start + 1}');
    if (rangeHeader != null) {
      req.response.headers
          .set(HttpHeaders.contentRangeHeader, 'bytes $start-$end/$_totalBytes');
    }

    var offset = start;
    while (offset <= end) {
      final index = _segmentOf(offset);
      // A seek can land on an evicted or never-fetched segment; pull it on
      // demand rather than failing the request.
      final file = await _ensureSegment(index);
      if (file == null) break;

      final segStart = index * segmentBytes;
      final segLen = math.min(segmentBytes, _totalBytes - segStart);
      final within = offset - segStart;
      final take = math.min(segLen - within, end - offset + 1);
      if (take <= 0) break;
      // Stream the slice from disk instead of reading the whole 4MB segment
      // into memory per request — avoids blocking the isolate on each serve.
      await req.response.addStream(file.openRead(within, within + take));
      offset += take;
    }
    await req.response.close();
  }

  String _fmt(int bytes) {
    if (bytes >= 1024 * 1024 * 1024) {
      return '${(bytes / (1024 * 1024 * 1024)).toStringAsFixed(1)} GB';
    }
    return '${(bytes / (1024 * 1024)).toStringAsFixed(0)} MB';
  }
}
