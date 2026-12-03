import 'dart:async';
import 'dart:convert';
import 'package:flutter/foundation.dart';
import 'package:http/http.dart' as http;
import 'package:path_provider/path_provider.dart';
import '../store.dart';
import 'app_notices.dart';
import '../widgets/wowzee_service_help.dart';

/// Connects the app to its own in-process torrent engine (the micro-server
/// started in micro-server.dart, listening on localhost:8440), monitors
/// download progress, and persists the outcome (torrent_id / file_path /
/// state) to the local `downloads` table so it survives app restarts.
///
/// Four-state lifecycle per episode: notStarted -> downloading -> completed
/// (or -> failed, retryable back to downloading).
class TorrentDownloadService extends ChangeNotifier {
  TorrentDownloadService._internal();
  static final TorrentDownloadService instance = TorrentDownloadService._internal();

  static const String _base = 'http://127.0.0.1:8440';
  static const Duration _pollInterval = Duration(seconds: 2);
  static const int _maxConsecutiveErrors = 5;

  final Map<String, DownloadRecord> _records = {}; // keyed by episodeId
  final Map<String, Timer> _pollers = {};
  final Map<String, int> _errorCounts = {};
  // episodeIds with a startDownload() call currently mid-flight. The
  // existing-state guard below only looks at _records, which isn't updated
  // until after the (async) DB write completes, so a double-tap or a
  // reattach racing a purchase auto-start can otherwise slip past it and
  // fire a second /api/v1/torrents/magnet request for the same episode.
  final Set<String> _startingNow = {};
  bool _initialized = false;


  void _surfaceDownloadBusy(String message) {
    AppNotices.show(message);
    final m = RegExp(r'"([^"]+)"').firstMatch(message);
    final title = (m?.group(1) ?? '').trim();
    TxnSurfaceHelpNotice.showDownloadBusy(
      title.isEmpty ? 'Current download' : title,
      detail: 'One download at a time',
    );
  }

  DownloadRecord? statusFor(String episodeId) => _records[episodeId];

  List<DownloadRecord> get records => _records.values.toList();

  // -------------------------------------------------------------------------
  // One download at a time.
  //
  // Two torrents at once -- or a torrent plus the APK share -- split one
  // phone radio and one engine, and both crawl until the 90s stuck-detector
  // flips one to "Restart". So a second download is refused with a message
  // instead of started. The micro-server enforces the same rule underneath
  // (pauses anything else it finds running), see micro-server.dart.
  // -------------------------------------------------------------------------

  /// A purchased title stuck on "Restart", if any (for the wallet's
  /// restart-help card).
  DownloadRecord? get failedDownload {
    for (final r in _records.values) {
      if (r.state == DownloadState.failed) return r;
    }
    return null;
  }

  /// The download currently pulling data, if any (for the share flow's guard).
  DownloadRecord? get activeDownload {
    for (final r in _records.values) {
      if (r.state == DownloadState.downloading) return r;
    }
    return null;
  }

  String? _busyLocal(String episodeId) {
    for (final r in _records.values) {
      if (r.episodeId != episodeId && r.state == DownloadState.downloading) {
        return '"${r.itemName}" is still downloading. One download at a time — '
            'pause it or let it finish first.';
      }
    }
    if (_startingNow.any((id) => id != episodeId)) {
      return 'Another download is starting. One download at a time.';
    }
    return null;
  }

  /// The APK share counts as a download too. Asks the local server; a share
  /// session idle for 10+ minutes is treated as abandoned.
  Future<String?> _busyShare() async {
    try {
      final resp = await http
          .get(Uri.parse('$_base/share-session'))
          .timeout(const Duration(seconds: 3));
      if (resp.statusCode != 200) return null;
      final data = jsonDecode(resp.body);
      if (data is! Map) return null;
      const active = {'preparing', 'ready', 'permitted', 'sending'};
      if (!active.contains(data['status']?.toString())) return null;
      final at = DateTime.tryParse(data['last_updated']?.toString() ?? '');
      if (at == null || DateTime.now().difference(at) > const Duration(minutes: 10)) {
        return null;
      }
      return 'Sharing the app over Wi-Fi. Finish or close the share first, then download.';
    } catch (_) {
      return null;
    }
  }

  static String _busyMessage(String body) {
    try {
      final b = jsonDecode(body);
      if (b is Map && b['message'] != null) return b['message'].toString();
    } catch (_) {}
    return 'Another download is running. One download at a time.';
  }

  /// A (re)started or resumed download gets a fresh 90s window. Without this,
  /// resuming something paused a while ago compared against the old
  /// timestamp and flipped straight to "Restart" on the first check.
  void _resetStuckClock(String episodeId) {
    _lastProgressValue.remove(episodeId);
    _lastProgressAt[episodeId] = DateTime.now();
  }

  void _pauseInEngine(int? torrentId) {
    if (torrentId == null) return;
    unawaited(http
        .post(Uri.parse('$_base/api/v1/torrents/$torrentId/pause'))
        .timeout(const Duration(seconds: 5))
        .then((_) {}, onError: (_) {}));
  }

  /// Wallet transactions only know their transaction_id, not the episode_id
  /// the download was originally keyed by. Cheap linear scan over the
  /// in-memory cache (populated fully by init()).
  DownloadRecord? statusForTransaction(String transactionId) {
    DownloadRecord? any;
    DownloadRecord? downloading;
    for (final r in _records.values) {
      if (r.transactionId != transactionId) continue;
      any ??= r;
      if (r.state == DownloadState.downloading) downloading = r;
    }
    return downloading ?? any;
  }

  /// Load persisted download rows and try to reattach to any torrent that
  /// was still downloading when the app last closed.
  Future<void> init() async {
    if (_initialized) return;
    _initialized = true;
    try {
      final all = await getAllDownloads();
      for (final r in all) {
        _records[r.episodeId] = r;
      }
      notifyListeners();

      // One at a time on cold start too: reattach the first in-flight
      // download, park the rest as paused (resumable by hand). Re-adding all
      // of them at once was a reliable way to start the day with two
      // torrents fighting over the radio.
      final inFlight = await getInFlightDownloads();
      var resumedOne = false;
      for (final r in inFlight) {
        if (!resumedOne) {
          resumedOne = true;
          await _reattachOrResume(r);
          continue;
        }
        final parked = await upsertDownload(r.copyWith(state: DownloadState.paused));
        _records[r.episodeId] = parked;
        _pauseInEngine(r.torrentId);
        debugPrint('⏸️ ${r.episodeId} parked as paused on start — one download at a time');
      }
      if (inFlight.length > 1) notifyListeners();
    } catch (e) {
      debugPrint('⚠️ TorrentDownloadService.init error: $e');
    }
  }

  /// Try to find the torrent still running in the engine; if it's gone
  /// (process was killed and libtorrent session reset), re-add the magnet
  /// so libtorrent picks up from any partial data / resume file on disk.
  Future<void> _reattachOrResume(DownloadRecord r) async {
    try {
      if (r.torrentId != null) {
        // Same routing trap as _pollOnce: probe via /status — the bare
        // /api/v1/torrents/{id} GET hits the server's DELETE-fallback and
        // would remove the very torrent we're trying to reattach to.
        final resp = await http.get(Uri.parse('$_base/api/v1/torrents/${r.torrentId}/status')).timeout(const Duration(seconds: 5));
        if (resp.statusCode == 200) {
          debugPrint('🧲 Reattached to in-progress torrent ${r.torrentId} for ${r.episodeId}');
          _startPolling(r.episodeId, r.torrentId!);
          return;
        }
      }
    } catch (_) {
      // engine likely restarted; fall through to re-add
    }
    debugPrint('🧲 Re-adding magnet to resume download for ${r.episodeId}');
    await startDownload(
      episodeId: r.episodeId,
      itemName: r.itemName,
      magnetUri: r.magnetUri,
      transactionId: r.transactionId,
      isResume: true,
    );
  }

  /// Called right after a successful purchase. Persists a `notStarted`
  /// record linking the episode/item to its magnet + transaction, but does
  /// NOT touch the torrent engine — the user has to explicitly tap Download
  /// to move it into `downloading`. Safe to call more than once; won't
  /// clobber a download that's already in progress or done.
  Future<void> registerPending({
    required String episodeId,
    required String itemName,
    required String magnetUri,
    String? transactionId,
    int? totalBytes,
  }) async {
    final existing = _records[episodeId];
    if (existing != null) {
      if (existing.transactionId == transactionId) return; // already tracked for this purchase

      // A different transaction bought an item this device already has a
      // download row for (repurchase, or a leftover row from an earlier
      // session/test) -- rebind to the new transaction so this purchase's
      // Download/Play button isn't orphaned, but keep the existing
      // progress/state instead of restarting the download from scratch.
      final rebound = DownloadRecord(
        id: existing.id,
        episodeId: existing.episodeId,
        itemName: itemName,
        transactionId: transactionId,
        magnetUri: magnetUri,
        torrentId: existing.torrentId,
        filePath: existing.filePath,
        state: existing.state,
        progress: existing.progress,
        totalBytes: totalBytes ?? existing.totalBytes,
        error: existing.error,
      );
      final saved = await upsertDownload(rebound);
      _records[episodeId] = saved;
      notifyListeners();
      return;
    }

    final record = await upsertDownload(DownloadRecord(
      episodeId: episodeId,
      itemName: itemName,
      transactionId: transactionId,
      magnetUri: magnetUri,
      state: DownloadState.notStarted,
      totalBytes: totalBytes,
    ));
    _records[episodeId] = record;
    notifyListeners();
  }

  /// Kick off (or retry) a download for an episode. Persists a downloading
  /// record immediately, then connects to the torrent engine.
  Future<void> startDownload({
    required String episodeId,
    required String itemName,
    required String magnetUri,
    String? transactionId,
    // Set by _reattachOrResume() on cold start, when it has already
    // confirmed the engine has no live torrent for this episode and needs
    // to re-add the magnet. Without this, the guard right below it (meant
    // to stop a double-tap re-firing the request while a download is
    // already live) also matches the persisted "downloading" state left
    // over from before the kill -- which is exactly the resume case, not a
    // double-tap -- and silently no-ops. The record never gets a new
    // torrent_id or poller, so it sits in "downloading" forever: on every
    // subsequent reopen, init() reattach finds the same dead record and
    // the same guard fires again, which is the "stuck in restart mode"
    // symptom. isResume bypasses only that one guard; the "already have
    // the file" and mid-flight guards below still apply as normal.
    bool isResume = false,
  }) async {
    final existing = _records[episodeId];
    if (existing != null && existing.state == DownloadState.completed) {
      return; // already have the file
    }
    if (!isResume && existing != null && existing.state == DownloadState.downloading) {
      return; // already in progress
    }
    if (_startingNow.contains(episodeId)) {
      return; // another startDownload() for this episode is already mid-flight
    }
    // One download at a time: park anything else first (cancel its poller +
    // pause the engine) so progress % cannot leak onto the newly selected row.
    if (!isResume) {
      await _pauseAllExcept(episodeId);
    }
    _startingNow.add(episodeId);
    if (!isResume) {
      final shareBusy = await _busyShare();
      if (shareBusy != null) {
        _startingNow.remove(episodeId);
        _surfaceDownloadBusy(shareBusy);
        return;
      }
      TxnSurfaceHelpNotice.clearDownloadBusy();
    }
    _resetStuckClock(episodeId);

    // Only zero progress for a genuinely new download. _reattachOrResume()
    // calls startDownload() to re-add the magnet after a restart finds no
    // live torrent in the engine -- libtorrent resumes from the partial
    // file on disk, but copyWith(progress: 0.0) was clobbering the
    // persisted/displayed progress back to 0% on every single reopen,
    // regardless of what the engine actually does underneath, which is
    // what read as the download "looping". `progress: null` keeps
    // copyWith's existing-value fallback instead of resetting it.
    var record = (existing ?? DownloadRecord(
      episodeId: episodeId,
      itemName: itemName,
      transactionId: transactionId,
      magnetUri: magnetUri,
    )).copyWith(
      state: DownloadState.downloading,
      progress: existing == null ? 0.0 : null,
      error: null,
    );

    record = await upsertDownload(record);
    _records[episodeId] = record;
    _errorCounts[episodeId] = 0;
    notifyListeners();

    try {
      final resp = await http
          .post(
            Uri.parse('$_base/api/v1/torrents/magnet'),
            headers: {'Content-Type': 'application/json'},
            body: jsonEncode({'magnet': magnetUri}),
          )
          .timeout(const Duration(seconds: 15));

      if (resp.statusCode == 409) {
        // The server's own one-at-a-time guard (the APK share is running).
        // Not a failure: put the row back how it was and say why.
        final previous = existing?.state;
        final DownloadState restored;
        if (previous == null) {
          restored = DownloadState.notStarted;
        } else if (previous == DownloadState.downloading) {
          restored = DownloadState.paused; // a cold-start resume that got refused
        } else {
          restored = previous;
        }
        final back = record.copyWith(state: restored);
        _records[episodeId] = await upsertDownload(back);
        notifyListeners();
        _surfaceDownloadBusy(_busyMessage(resp.body));
        return;
      }

      if (resp.statusCode != 200) {
        throw Exception('Torrent engine returned ${resp.statusCode}: ${resp.body}');
      }

      final data = jsonDecode(resp.body) as Map<String, dynamic>;
      final torrentId = data['torrent_id'] as int?;
      if (torrentId == null) {
        throw Exception('No torrent_id in response');
      }

      record = record.copyWith(torrentId: torrentId);
      record = await upsertDownload(record);
      _records[episodeId] = record;
      // Shared magnet/info-hash: only this episode may poll that torrent_id.
      for (final other in _records.values.toList()) {
        if (other.episodeId == episodeId) continue;
        if (other.torrentId == torrentId &&
            other.state == DownloadState.downloading) {
          await pauseDownload(other.episodeId);
        } else if (other.torrentId == torrentId &&
            _pollers.containsKey(other.episodeId)) {
          _pollers[other.episodeId]?.cancel();
          _pollers.remove(other.episodeId);
        }
      }
      notifyListeners();

      _startPolling(episodeId, torrentId);
    } catch (e) {
      debugPrint('❌ TorrentDownloadService.startDownload error for $episodeId: $e');
      await _markFailed(episodeId, e.toString());
    } finally {
      _startingNow.remove(episodeId);
    }
  }

  void _startPolling(String episodeId, int torrentId) {
    _pollers[episodeId]?.cancel();
    _pollers[episodeId] = Timer.periodic(_pollInterval, (_) => _pollOnce(episodeId, torrentId));
    // Fire an immediate check too, don't wait for the first tick.
    _pollOnce(episodeId, torrentId);
  }

  Future<void> _pollOnce(String episodeId, int torrentId) async {
    try {
      // NOTE: must be the /status sub-route. A bare /api/v1/torrents/{id}
      // GET falls through the micro-server's route dispatcher to the old
      // DELETE-fallback (_torrentRemove) — which not only returns the
      // wrong payload but actively removes the torrent being polled.
      // That was the "Start fires the backend but the interface never
      // updates" bug: each poll tick was killing its own download.
      final resp = await http.get(Uri.parse('$_base/api/v1/torrents/$torrentId/status')).timeout(const Duration(seconds: 8));
      if (resp.statusCode != 200) {
        throw Exception('status ${resp.statusCode}');
      }
      _errorCounts[episodeId] = 0;

      final data = jsonDecode(resp.body) as Map<String, dynamic>;
      final progress = (data['progress'] as num?)?.toDouble() ?? 0.0;
      final isFinished = data['is_finished'] == true;
      final hasMetadata = data['has_metadata'] == true || data['has_metadata'] == 1;
      final stateLabel = (data['state'] as String?)?.toLowerCase() ?? '';
      // Right after a cold-start re-add, libtorrent has no metadata yet, then
      // re-hashes the partial file ("checking"). Its reported progress during
      // this is transient and climbs from 0 — do NOT treat it as the real
      // download progress, or the bar reads as if it restarted from scratch.
      final verifying = !isFinished &&
          (!hasMetadata ||
              stateLabel.contains('check') ||
              stateLabel.contains('metadata'));

      var record = _records[episodeId];
      if (record == null) return;
      // Paused / completed / failed rows must not keep absorbing engine %.
      // Also ignore if this poller's torrentId no longer matches the record
      // (another title took over a shared info-hash).
      if (record.state != DownloadState.downloading) {
        _pollers[episodeId]?.cancel();
        _pollers.remove(episodeId);
        return;
      }
      if (record.torrentId != null && record.torrentId != torrentId) {
        debugPrint(
          '⚠️ poll $episodeId ignored: record torrent ${record.torrentId} != $torrentId',
        );
        _pollers[episodeId]?.cancel();
        _pollers.remove(episodeId);
        return;
      }

      if (isFinished) {
        _verifying.remove(episodeId);
        _pollers[episodeId]?.cancel();
        _pollers.remove(episodeId);
        await _persistCompletion(episodeId, record, data);
        return;
      }

      if (verifying) {
        _verifying.add(episodeId);
        // Never regress the displayed progress while verifying; keep the
        // higher of what we remember and what the engine has verified so far.
        final shown = progress > record.progress ? progress : record.progress;
        if (shown != record.progress) {
          record = record.copyWith(progress: shown);
          _records[episodeId] = record;
          await upsertDownload(record);
        }
        notifyListeners();
        return;
      }
      _verifying.remove(episodeId);

      final wanted = (data['total_wanted'] as num?)?.toInt();
      record = record.copyWith(
        progress: progress,
        totalBytes: (wanted != null && wanted > 0)
            ? wanted
            : record.totalBytes,
      );
      _records[episodeId] = record;
      // Only touch the DB every tick's worth of progress; cheap enough at 2s intervals.
      await upsertDownload(record);
      notifyListeners();
    } catch (e) {
      final errCount = (_errorCounts[episodeId] ?? 0) + 1;
      _errorCounts[episodeId] = errCount;
      debugPrint('⚠️ Poll error for $episodeId ($errCount/$_maxConsecutiveErrors): $e');
      if (errCount >= _maxConsecutiveErrors) {
        _pollers[episodeId]?.cancel();
        _pollers.remove(episodeId);
        await _markFailed(episodeId, 'Lost connection to torrent engine: $e');
      }
    }
  }

  /// Builds the absolute on-disk path for the completed download from the
  /// same detail-status payload used for progress polling (save_path + the
  /// first file's relative name), so no extra request is needed.
  Future<void> _persistCompletion(String episodeId, DownloadRecord record, Map<String, dynamic> detail) async {
    String? filePath;
    try {
      var savePath = detail['save_path']?.toString();
      // The libtorrent_flutter status payload doesn't always populate
      // save_path (seen empty even on a finished torrent), which produced a
      // bogus root-level path like "/movie.mkv" -- fall back to the same
      // default the server resolves to when adding a magnet with no
      // explicit savePath (see micro-server.dart's _torrentAddMagnet).
      if (savePath == null || savePath.isEmpty) {
        savePath = '${(await getApplicationDocumentsDirectory()).path}/torrents';
      }
      final files = detail['files'] as List?;
      if (files != null && files.isNotEmpty) {
        // Pick the actual media file, not files.first. Real releases are
        // multi-file -- Big Buck Bunny ships poster.jpg and an .srt alongside
        // the .mp4 -- and whichever happened to be first was being handed to
        // OpenFile, which then reported an unsupported format. Prefer the
        // largest file with a video extension; fall back to the largest file
        // of any kind; only then to the first.
        const videoExt = {
          '.mp4', '.mkv', '.avi', '.webm', '.mov', '.m4v', '.mpg', '.mpeg', '.ts', '.flv'
        };
        int sizeOf(dynamic f) {
          final s = (f as Map<String, dynamic>)['size'];
          if (s is int) return s;
          if (s is num) return s.toInt();
          return int.tryParse(s?.toString() ?? '') ?? 0;
        }
        bool isVideo(dynamic f) {
          final n = (f as Map<String, dynamic>)['name']?.toString().toLowerCase() ?? '';
          final dot = n.lastIndexOf('.');
          return dot >= 0 && videoExt.contains(n.substring(dot));
        }

        final candidates = List<dynamic>.from(files);
        final videos = candidates.where(isVideo).toList();
        final pool = videos.isNotEmpty ? videos : candidates;
        pool.sort((a, b) => sizeOf(b).compareTo(sizeOf(a)));
        final chosen = pool.first as Map<String, dynamic>;

        if (videos.isEmpty) {
          debugPrint('⚠️ No video file in torrent for $episodeId; '
              'falling back to largest file "${chosen['name']}"');
        }

        final name = chosen['name']?.toString();
        if (name != null && name.isNotEmpty) {
          final base = savePath.endsWith('/') ? savePath : '$savePath/';
          // libtorrent nests multi-file torrents under a subfolder named
          // after the torrent itself (single-file torrents save flat) --
          // the per-file "name" here is only the leaf filename, so without
          // this the path skips that folder and points at a file that
          // doesn't exist.
          final torrentName = detail['name']?.toString();
          final isMultiFile = files.length > 1;
          filePath = (isMultiFile && torrentName != null && torrentName.isNotEmpty)
              ? '$base$torrentName/$name'
              : '$base$name';
        }
      }
    } catch (e) {
      debugPrint('⚠️ Could not resolve file path for completed torrent (episode $episodeId): $e');
    }

    final completedRecord = record.copyWith(
      state: DownloadState.completed,
      progress: 1.0,
      filePath: filePath,
    );
    final saved = await upsertDownload(completedRecord);
    _records[episodeId] = saved;
    debugPrint('✅ Download completed for $episodeId, file_path=$filePath');
    notifyListeners();
  }

  Future<void> _markFailed(String episodeId, String error) async {
    final record = _records[episodeId];
    if (record == null) return;
    final failedRecord = record.copyWith(state: DownloadState.failed, error: error);
    _pauseInEngine(record.torrentId); // "failed" means not running, not "running unseen"
    final saved = await upsertDownload(failedRecord);
    _records[episodeId] = saved;
    notifyListeners();
  }

  /// Retry a failed (or stalled) download from scratch.
  Future<void> retryDownload(String episodeId) async {
    final record = _records[episodeId];
    if (record == null) return;
    await startDownload(
      episodeId: record.episodeId,
      itemName: record.itemName,
      magnetUri: record.magnetUri,
      transactionId: record.transactionId,
    );
  }

  /// Pause a live download via the micro-server. Keeps partial data on disk so
  /// resume picks up where it left off.
  Future<void> pauseDownload(String episodeId) async {
    final record = _records[episodeId];
    if (record == null) return;
    _pollers[episodeId]?.cancel();
    _pollers.remove(episodeId);
    if (record.torrentId != null) {
      try {
        await http
            .post(Uri.parse('$_base/api/v1/torrents/${record.torrentId}/pause'))
            .timeout(const Duration(seconds: 5));
      } catch (e) {
        debugPrint('⏸️ pause failed for $episodeId: $e');
      }
    }
    final parked = record.copyWith(state: DownloadState.paused);
    _records[episodeId] = parked;
    await upsertDownload(parked);
    notifyListeners();
  }

  /// Pause every in-flight download except [keepEpisodeId] so only one title
  /// owns engine progress and UI percentage.
  Future<void> _pauseAllExcept(String keepEpisodeId) async {
    final others = _records.values
        .where((r) =>
            r.episodeId != keepEpisodeId &&
            (r.state == DownloadState.downloading ||
                _pollers.containsKey(r.episodeId) ||
                _startingNow.contains(r.episodeId)))
        .map((r) => r.episodeId)
        .toList();
    for (final id in others) {
      debugPrint('⏸️ parking $id so $keepEpisodeId can own the download');
      await pauseDownload(id);
    }
  }

  /// Resume a paused download via the micro-server.
  Future<void> resumeDownload(String episodeId) async {
    final record = _records[episodeId];
    if (record == null) return;
    await _pauseAllExcept(episodeId);
    final shareBusy = await _busyShare();
    if (shareBusy != null) {
      _surfaceDownloadBusy(shareBusy);
      return;
    }
    try {
      if (record.torrentId != null) {
        final resp = await http
            .post(Uri.parse('$_base/api/v1/torrents/${record.torrentId}/resume'))
            .timeout(const Duration(seconds: 5));
        if (resp.statusCode == 409) {
          _surfaceDownloadBusy(_busyMessage(resp.body));
          return;
        }
        _resetStuckClock(episodeId);
      } else {
        // No live torrent (process restarted) — re-add the magnet to resume.
        await startDownload(
          episodeId: record.episodeId,
          itemName: record.itemName,
          magnetUri: record.magnetUri,
          transactionId: record.transactionId,
        );
        return;
      }
    } catch (e) {
      debugPrint('▶️ resume failed for $episodeId: $e');
    }
    final live = record.copyWith(state: DownloadState.downloading);
    _records[episodeId] = live;
    await upsertDownload(live);
    if (live.torrentId != null) {
      _startPolling(episodeId, live.torrentId!);
    }
    notifyListeners();
  }

  // Stuck detection: a download making no progress for this long is treated as
  // a bad state and flipped to failed, so the UI offers "Restart" (not the old
  // silent "Retry"). Tracks last-progress time per episode.
  static const Duration _stuckThreshold = Duration(seconds: 90);
  final Map<String, DateTime> _lastProgressAt = {};
  final Map<String, double> _lastProgressValue = {};

  // Episodes whose torrent is re-fetching metadata or re-hashing its partial
  // file right after a cold start (forced restart via the notification). In
  // this window the engine reports progress climbing from 0 as pieces verify,
  // which is NOT a real restart. The UI shows "Resuming…" and the stuck
  // detector is held off so it can't flip a verifying torrent to "Restart".
  final Set<String> _verifying = {};
  bool isVerifying(String episodeId) => _verifying.contains(episodeId);

  /// Call from the poll loop with the latest progress. Returns true if the
  /// download was just flipped to failed for being stuck.
  bool checkStuck(String episodeId, double progress) {
    // Verifying (metadata / hash-check): not stuck. Keep the clock fresh so a
    // long recheck doesn't count toward the stall threshold.
    if (_verifying.contains(episodeId)) {
      _lastProgressAt[episodeId] = DateTime.now();
      return false;
    }
    final now = DateTime.now();
    final prev = _lastProgressValue[episodeId];
    if (prev == null || progress > prev + 0.0001) {
      // real forward progress — reset the timer
      _lastProgressValue[episodeId] = progress;
      _lastProgressAt[episodeId] = now;
      return false;
    }
    final since = _lastProgressAt[episodeId];
    if (since != null && now.difference(since) >= _stuckThreshold) {
      final record = _records[episodeId];
      if (record != null &&
          record.state == DownloadState.downloading &&
          progress < 1.0) {
        debugPrint('🧊 $episodeId stuck at ${(progress * 100).toStringAsFixed(0)}% for '
            '${_stuckThreshold.inSeconds}s — marking failed (Restart)');
        _records[episodeId] = record.copyWith(state: DownloadState.failed, error: 'stalled');
        unawaited(upsertDownload(_records[episodeId]!));
        // Stop it in the engine too. Before, "failed" was only a UI label:
        // the torrent kept running behind the Restart button, still taking
        // peers and bandwidth from whatever was downloaded next. Restart
        // re-adds the magnet, which reuses and resumes this same torrent.
        _pollers.remove(episodeId)?.cancel();
        _pauseInEngine(record.torrentId);
        notifyListeners();
        return true;
      }
    }
    return false;
  }

  @override
  void dispose() {
    for (final t in _pollers.values) {
      t.cancel();
    }
    _pollers.clear();
    super.dispose();
  }
}
