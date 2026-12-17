import 'dart:async';
import 'dart:convert';

import 'package:crypto/crypto.dart';
import 'package:flutter/foundation.dart';
import 'package:http/http.dart' as http;
import 'package:sqflite/sqflite.dart';

import '../config/app_config.dart';
import 'poster_cache.dart';
import '../store.dart' show DatabaseProvider;
import 'connection_service.dart';

/// One category's worth of items, plus where they came from.
class ItemsResult {
  const ItemsResult({
    required this.raw,
    required this.fromCache,
    this.fetchedAt,
    this.error,
  });

  /// Raw item JSON, exactly as the backend sent it. Kept untyped so this
  /// service does not depend on L3Item (which lives in the UI layer).
  final List<Map<String, dynamic>> raw;

  /// True when the network failed and this came off disk.
  final bool fromCache;

  /// When these items were last successfully fetched.
  final DateTime? fetchedAt;

  /// Set when the network attempt failed, even if cache saved us.
  final String? error;

  bool get isEmpty => raw.isEmpty;
}

/// Offline-first store for items of sale.
///
/// Behaviour:
///  * Online  -> fetch, write through to cache, serve fresh.
///  * Offline -> serve last known items from disk so browsing still works.
///               Checkout is blocked separately by the UI; this layer only
///               guarantees the list survives.
///  * Reconnect -> every category that was served stale gets revalidated
///               immediately and listeners are notified, so the UI updates
///               itself the moment connectivity returns rather than waiting for
///               the user to navigate again.
///
/// The cache table is created here with CREATE TABLE IF NOT EXISTS rather than
/// through store.dart's migration chain. That chain is nine versions deep and
/// this is derived data we can always refetch, so keeping it out of the
/// versioned schema avoids risking the tables that hold real user state.
class ItemsCacheService extends ChangeNotifier {
  ItemsCacheService._();
  static final ItemsCacheService instance = ItemsCacheService._();

  static const String _table = 'items_cache';
  static const Duration _freshFor = Duration(minutes: 10);
  /// Backend page size for catalogue pulls. We walk pages until a short page.
  static const int _pageSize = 100;
  /// While online, soft-revalidate watched categories so price/image edits
  /// land in the UI without a manual pull-to-refresh.
  static const Duration _livePollEvery = Duration(seconds: 30);

  /// Concrete L3 category keys the listings request (mirrors the switch in
  /// `page1_l3.dart`). Prewarming these on the first online connect means a
  /// later offline launch has the whole catalogue, instead of only whichever
  /// category the user happened to browse last.
  static const List<String> watchedCategories = [
    'pr.physical_plus',
    'pu.callback',
    'pu.physical_plus',
    'ent.movies',
    'ent.tv_shows',
  ];

  final ConnectionService _conn = ConnectionService();

  /// Categories whose last serve came from cache and so need revalidating.
  final Set<String> _staleCategories = {};

  /// Categories that changed on the most recent revalidation, for UI hinting.
  final Set<String> _recentlyUpdated = {};
  Set<String> get recentlyUpdated => Set.unmodifiable(_recentlyUpdated);

  bool _initialised = false;
  bool _revalidating = false;
  bool get isRevalidating => _revalidating;

  /// True while a prewarm sweep is running (diag endpoint / UI hinting).
  bool _prewarming = false;
  bool get isPrewarming => _prewarming;

  /// Set once every watched category has been cached successfully.
  bool _prewarmed = false;
  bool get isPrewarmed => _prewarmed;

  int _resetGeneration = 0;
  int get resetGeneration => _resetGeneration;

  Timer? _livePoll;

  bool get isOnline => _conn.status == ConnectionStatus.connected;

  Future<void> init() async {
    if (_initialised) return;
    _initialised = true;
    await _ensureTable();
    _conn.addListener(_onConnectionChanged);
    // Warm relaunch while already online: prewarm immediately. A cold offline
    // start waits for the offline -> online edge handled in
    // _onConnectionChanged.
    if (isOnline) {
      unawaited(prewarm());
      _startLivePoll();
    }
  }

  void _startLivePoll() {
    _livePoll?.cancel();
    _livePoll = Timer.periodic(_livePollEvery, (_) {
      if (!isOnline) return;
      unawaited(_liveRevalidate());
    });
  }

  void _stopLivePoll() {
    _livePoll?.cancel();
    _livePoll = null;
  }

  /// Soft refresh of every watched category. Only notifies listeners when
  /// content hashes actually change so the UI does not thrash.
  Future<void> _liveRevalidate() async {
    if (_revalidating || _prewarming) return;
    _revalidating = true;
    _recentlyUpdated.clear();
    for (final category in watchedCategories) {
      try {
        final changed = await _fetchAndStore(category);
        if (changed) _recentlyUpdated.add(category);
        _staleCategories.remove(category);
      } catch (e) {
        debugPrint('[itemsCache] live revalidate failed for $category: $e');
      }
    }
    _revalidating = false;
    if (_recentlyUpdated.isNotEmpty) {
      debugPrint(
        '[itemsCache] live update: ${_recentlyUpdated.join(', ')} changed',
      );
      notifyListeners();
    }
  }

  Future<void> _ensureTable() async {
    final db = await DatabaseProvider().database;
    await db.execute('''
      CREATE TABLE IF NOT EXISTS $_table (
        item_id TEXT NOT NULL,
        category TEXT NOT NULL,
        payload TEXT NOT NULL,
        content_hash TEXT NOT NULL,
        position INTEGER NOT NULL DEFAULT 0,
        fetched_at TEXT NOT NULL,
        PRIMARY KEY (category, item_id)
      )
    ''');
    await db.execute(
      'CREATE INDEX IF NOT EXISTS idx_${_table}_category ON $_table(category)',
    );
  }

  ConnectionStatus? _lastStatus;

  void _onConnectionChanged() {
    final now = _conn.status;
    final wasOffline = _lastStatus == ConnectionStatus.disconnected;
    _lastStatus = now;

    // Only act on the offline -> online edge. Ignoring 'checking' avoids
    // firing a refetch storm while the poller is mid-probe.
    if (now == ConnectionStatus.connected) {
      _startLivePoll();
      if (wasOffline) {
        debugPrint(
          '[itemsCache] back online — revalidating '
          '${_staleCategories.length} category(ies)',
        );
        unawaited(revalidateStale());
        unawaited(prewarm(force: true));
      }
    } else if (now == ConnectionStatus.disconnected) {
      _stopLivePoll();
    }
  }

  /// Fetches every watched category once, so an offline launch has the whole
  /// catalogue rather than just the last browsed category. Per-category
  /// failures are non-fatal and leave [_prewarmed] false so the next connect
  /// retries.
  Future<void> prewarm({List<String>? categories, bool force = false}) async {
    if (_prewarming) return;
    if (_prewarmed && !force) return;

    final targets = categories ?? watchedCategories;
    _prewarming = true;
    notifyListeners();

    var failures = 0;
    for (final category in targets) {
      try {
        await _fetchAndStore(category);
        _staleCategories.remove(category);
      } catch (e) {
        failures++;
        debugPrint('[itemsCache] prewarm failed for $category: $e');
      }
    }

    _prewarming = false;
    _prewarmed = failures == 0;
    debugPrint('[itemsCache] prewarm: ${targets.length - failures}/${targets.length} '
        'category(ies) cached${failures == 0 ? '' : ' (will retry on next connect)'}');
    notifyListeners();
  }

  /// Refetch every category that was last served from cache.
  Future<void> revalidateStale() async {
    if (_revalidating || _staleCategories.isEmpty) return;
    _revalidating = true;
    _recentlyUpdated.clear();
    notifyListeners();

    final targets = List<String>.from(_staleCategories);
    for (final category in targets) {
      try {
        final changed = await _fetchAndStore(category);
        if (changed) _recentlyUpdated.add(category);
        _staleCategories.remove(category);
      } catch (e) {
        debugPrint('[itemsCache] revalidate failed for $category: $e');
      }
    }

    _revalidating = false;
    notifyListeners();
  }

  /// Offline-first when the tunnel/backend is down; network when connected.
  ///
  /// Once a category has been loaded at least once, its rows stay in
  /// [items_cache] and are served immediately without waiting on a failed
  /// HTTP timeout. Online loads still write-through so the next offline
  /// session has a full catalogue.
  Future<ItemsResult> load(String category, {bool forceNetwork = false}) async {
    await init();

    // Not connected (disconnected or still probing): prefer disk.
    // Any non-empty cache is usable — age only matters for online refresh.
    if (!forceNetwork && !isOnline) {
      final cached = await _readCache(category);
      if (cached.$1.isNotEmpty) {
        _staleCategories.add(category);
        debugPrint(
          '[itemsCache] $category: serving ${cached.$1.length} cached row(s) '
          '(status=${_conn.status.name})',
        );
        return ItemsResult(
          raw: _withFreshImageUrls(cached.$1),
          fromCache: true,
          fetchedAt: cached.$2,
          error: 'offline',
        );
      }
      // Empty cache while offline — still skip the doomed network call.
      return _serveFromCache(category, error: 'offline');
    }

    // Online (or force): try network, fall back to whatever is on disk.
    try {
      await _fetchAndStore(category);
      _staleCategories.remove(category);
      // Browsing one category should not leave the rest of the catalogue cold:
      // background-prewarm siblings so offline has more than "2 pages of movies".
      unawaited(prewarm());
      final rows = await _readCache(category);
      return ItemsResult(
        raw: _withFreshImageUrls(rows.$1),
        fromCache: false,
        fetchedAt: rows.$2,
      );
    } catch (e) {
      debugPrint('[itemsCache] network load failed for $category: $e');
      _staleCategories.add(category);
      return _serveFromCache(category, error: e.toString());
    }
  }

  Future<ItemsResult> _serveFromCache(String category, {String? error}) async {
    final rows = await _readCache(category);
    return ItemsResult(
      raw: _withFreshImageUrls(rows.$1),
      fromCache: true,
      fetchedAt: rows.$2,
      error: error,
    );
  }


  /// Prefer admin "last touch" so newly production-ready / edited titles
  /// surface at the top of the APK grid.
  DateTime? _itemRecency(Map<String, dynamic> item) {
    // Prefer admin last-touch only. produced_at is often theatrical release
    // (e.g. Avengers Dec 2026) and must not dominate the grid order.
    for (final key in const [
      'updated_at',
      'updatedAt',
      'created_at',
      'createdAt',
    ]) {
      final raw = item[key];
      if (raw == null) continue;
      final t = DateTime.tryParse(raw.toString());
      if (t != null) return t;
    }
    return null;
  }

  void _sortByRecencyDesc(List<Map<String, dynamic>> items) {
    items.sort((a, b) {
      final ta = _itemRecency(a);
      final tb = _itemRecency(b);
      if (ta == null && tb == null) {
        return (b['id'] ?? 0).toString().compareTo((a['id'] ?? 0).toString());
      }
      if (ta == null) return 1;
      if (tb == null) return -1;
      final c = tb.compareTo(ta);
      if (c != 0) return c;
      return (b['id'] ?? 0).toString().compareTo((a['id'] ?? 0).toString());
    });
  }

  /// Fetches a category (all pages) and writes it through to cache.
  /// Returns true when the stored content actually differs from what we had.

  /// Newest updated_at wins per item id. Admin price/episode edits surface
  /// without waiting for the e2 publish cycle.

  /// Re-apply presign / chainz→bucket rewrite every time we surface rows.
  /// Cached payloads may hold expired query-string URLs or relative chainz
  /// paths from a live merge; the UI then shows a full grid for ~1 poll and
  /// broken posters on the next.
  List<Map<String, dynamic>> _withFreshImageUrls(
    List<Map<String, dynamic>> rows,
  ) {
    for (final item in rows) {
      for (final field in const [
        'image_url', 'image', 'poster', 'cover', 'thumbnail',
      ]) {
        final v = item[field];
        if (v is String && v.isNotEmpty) {
          final fixed = AppConfig.normalizeImageUrl(v);
          if (fixed != null && fixed.isNotEmpty) item[field] = fixed;
        }
      }
      final img = item['image_url'] ?? item['image'] ?? item['poster'];
      if (img is String && img.isNotEmpty) {
        item['image_url'] = img;
        item['image'] = img;
      }
    }
    return rows;
  }

  bool _hasUsableImage(Map<String, dynamic> item) {
    for (final field in const [
      'image_url', 'image', 'poster', 'cover', 'thumbnail',
    ]) {
      final v = item[field];
      if (v is String && v.trim().isNotEmpty && v != 'null') return true;
    }
    return false;
  }

  List<Map<String, dynamic>> _mergeByRecency(
    List<Map<String, dynamic>> a,
    List<Map<String, dynamic>> b,
  ) {
    final byId = <String, Map<String, dynamic>>{};
    void take(Map<String, dynamic> item, int i) {
      final id = (item['id'] ?? item['item_id'] ?? 'i$i').toString();
      final cur = byId[id];
      if (cur == null) {
        byId[id] = Map<String, dynamic>.from(item);
        return;
      }
      final ta = _itemRecency(cur);
      final tb = _itemRecency(item);
      final preferNew = tb != null && (ta == null || tb.isAfter(ta));
      final winner = preferNew ? Map<String, dynamic>.from(item) : cur;
      final loser = preferNew ? cur : item;
      // Live chainz often returns newer rows with null image_url; keep the
      // e2/storj image so posters do not vanish on the live revalidate poll.
      if (!_hasUsableImage(winner) && _hasUsableImage(loser)) {
        for (final field in const [
          'image_url', 'image', 'poster', 'cover', 'thumbnail',
        ]) {
          final v = loser[field];
          if (v is String && v.trim().isNotEmpty) winner[field] = v;
        }
      }
      byId[id] = winner;
    }
    for (var i = 0; i < a.length; i++) take(a[i], i);
    for (var i = 0; i < b.length; i++) take(b[i], i);
    return byId.values.toList();
  }

  Future<List<Map<String, dynamic>>> _fetchLiveItems(String category) async {
    // Only probe bases that match the active MODE. Hitting prod (503) and a
    // dead :8081 on every category poll was drowning the log and racing the
    // e2 catalogue path. termux still tries :8081; everyone else uses baseUrl.
    final bases = <String>{
      AppConfig.baseUrl,
      if (AppConfig.MODE == 'termux') ...[
        'http://127.0.0.1:8081',
        'http://localhost:8081',
      ],
      if (AppConfig.MODE == 'dev') ...[
        'http://127.0.0.1:8080',
        'http://localhost:8080',
      ],
    };
    List<Map<String, dynamic>> best = const [];
    DateTime? bestAt;
    for (final base in bases) {
      try {
        final rows = await _fetchHttpItems(base, category);
        if (rows.isEmpty) continue;
        DateTime? newest;
        for (final r in rows) {
          final t = _itemRecency(r);
          if (t != null && (newest == null || t.isAfter(newest))) newest = t;
        }
        if (best.isEmpty || (newest != null && (bestAt == null || newest.isAfter(bestAt)))) {
          best = rows;
          bestAt = newest;
        }
      } catch (e) {
        debugPrint('[itemsCache] live $base failed: $e');
      }
    }
    return best;
  }

  Future<List<Map<String, dynamic>>> _fetchHttpItems(String base, String category) async {
    final items = <Map<String, dynamic>>[];
    var page = 0;
    while (true) {
      final uri = Uri.parse(
        '$base/items?category=$category&page=$page&limit=$_pageSize',
      );
      final response = await http
          .get(uri, headers: AppConfig.defaultHeaders)
          .timeout(const Duration(seconds: 8));
      if (response.statusCode != 200) {
        throw Exception('$base /items ${response.statusCode}');
      }
      final decoded = jsonDecode(response.body);
      if (decoded is! List) {
        throw Exception('Unexpected /items payload from $base');
      }
      final batch = decoded.whereType<Map<String, dynamic>>().toList();
      items.addAll(batch);
      if (batch.length < _pageSize) break;
      page += 1;
      if (page >= 20) break;
    }
    return items;
  }

  Future<bool> _fetchAndStore(String category) async {
    final generation = _resetGeneration;
    final items = <Map<String, dynamic>>[];

    // Chainz3 REST is the catalogue source of truth.
    // Chainz3 REST is authoritative. Admin edits (price, episodes)
    // land in chainz immediately; e2 is a published copy and lags.
    final live = await _fetchLiveItems(category);
    if (live.isNotEmpty) {
      final merged = _mergeByRecency(items, live);
      items
        ..clear()
        ..addAll(merged);
      debugPrint('[itemsCache] live chainz merged ${live.length} for $category');
    }

    // Always try chainz HTTP when e2 produced nothing (403 / empty / error).
    if (items.isEmpty) {
      try {
        items.addAll(await _fetchHttpItems(AppConfig.baseUrl, category));
        if (items.isNotEmpty) {
          debugPrint(
            '[itemsCache] chainz HTTP loaded ${items.length} for $category',
          );
        }
      } catch (e) {
        debugPrint('[itemsCache] chainz HTTP fallback failed: $e');
      }
    }
    if (items.isEmpty) {
      throw Exception('No items for $category (e2 empty and chainz HTTP empty)');
    }
    if (generation != _resetGeneration) return false;
    // Normalize chainz3 image fields for CachedNetworkImage / Image.network.
    // without public bucket policy. Safe for TMDB/http URLs (left unchanged).
    for (final item in items) {
      for (final field in ['image_url', 'image', 'poster', 'cover', 'thumbnail']) {
        final v = item[field];
        if (v is String && v.isNotEmpty) {
          final fixed = AppConfig.normalizeImageUrl(v);
          if (fixed != null) item[field] = fixed;
        }
      }
    }
    // Most recently updated first (movies + TV shows) — admin edits surface on top.
    _sortByRecencyDesc(items);
    final db = await DatabaseProvider().database;
    final existing = await db.query(
      _table,
      columns: ['item_id', 'content_hash'],
      where: 'category = ?',
      whereArgs: [category],
    );
    final before = {
      for (final r in existing) r['item_id'] as String: r['content_hash'] as String,
    };

    final now = DateTime.now().toIso8601String();
    var changed = false;
    final seen = <String>{};

    await db.transaction((txn) async {
      for (var i = 0; i < items.length; i++) {
        final item = items[i];
        final id = (item['id'] ?? item['item_id'] ?? '$category:$i').toString();
        final payload = jsonEncode(item);
        final hash = md5.convert(utf8.encode(payload)).toString();
        seen.add(id);
        if (before[id] != hash) changed = true;

        await txn.insert(
          _table,
          {
            'item_id': id,
            'category': category,
            'payload': payload,
            'content_hash': hash,
            'position': i,
            'fetched_at': now,
          },
          conflictAlgorithm: ConflictAlgorithm.replace,
        );
      }

      // Anything the backend no longer returns is dropped, so a withdrawn item
      // does not linger in the offline list forever.
      final removed = before.keys.where((id) => !seen.contains(id)).toList();
      for (final id in removed) {
        await txn.delete(_table,
            where: 'category = ? AND item_id = ?', whereArgs: [category, id]);
        changed = true;
      }
    });

    debugPrint('[itemsCache] $category: ${items.length} item(s) stored, changed=$changed');
    // Pull posters onto disk so offline listing/detail still show art.
    unawaited(_prefetchPosters(items));
    return changed;
  }

  Future<void> _prefetchPosters(List<Map<String, dynamic>> items) async {
    var n = 0;
    for (final item in items) {
      final raw = item['image_url'] ?? item['image'] ?? item['poster'];
      if (raw is! String || raw.isEmpty) continue;
      final url = AppConfig.normalizeImageUrl(raw) ?? raw;
      if (!url.startsWith('http')) continue;
      try {
        await PosterCache.instance.downloadFile(url);
        n++;
      } catch (e) {
        PosterCache.noteFailure(url, e);
      }
      // Cap burst so a large catalogue does not stall UI isolate forever.
      if (n >= 80) break;
    }
    if (n > 0) {
      debugPrint('[itemsCache] prefetched $n poster(s) to disk');
    }
  }

  /// (items, fetchedAt) in stored order (position = recency rank at last fetch).
  Future<(List<Map<String, dynamic>>, DateTime?)> _readCache(String category) async {
    final db = await DatabaseProvider().database;
    final rows = await db.query(
      _table,
      where: 'category = ?',
      whereArgs: [category],
      orderBy: 'position ASC',
    );
    final items = <Map<String, dynamic>>[];
    DateTime? fetchedAt;
    for (final r in rows) {
      try {
        items.add(jsonDecode(r['payload'] as String) as Map<String, dynamic>);
      } catch (_) {
        // Corrupt row: skip rather than fail the whole list.
      }
      final t = DateTime.tryParse((r['fetched_at'] ?? '') as String);
      if (t != null && (fetchedAt == null || t.isAfter(fetchedAt))) fetchedAt = t;
    }
    // APK-side only: rank by updated_at without changing e2/Supabase payloads.
    _sortByRecencyDesc(items);
    return (items, fetchedAt);
  }



  /// Diagnostic snapshot of the local cache — one row per category, in the
  /// shape the micro-server's `/api/v1/items/cache` endpoint returns.
  Future<List<Map<String, dynamic>>> cacheStats() async {
    final db = await DatabaseProvider().database;
    final rows = await db.rawQuery(
      'SELECT category, COUNT(*) AS item_count, '
      'MIN(fetched_at) AS first_fetched_at, MAX(fetched_at) AS last_fetched_at '
      'FROM $_table GROUP BY category ORDER BY category ASC',
    );
    return rows.map(Map<String, dynamic>.from).toList();
  }

  /// Clears the cache — every category, or just one. Returns rows deleted.
  Future<int> clear([String? category]) async {
    _resetGeneration++;
    final db = await DatabaseProvider().database;
    final deleted = category == null
        ? await db.delete(_table)
        : await db.delete(_table, where: 'category = ?', whereArgs: [category]);

    if (category == null) {
      _staleCategories.clear();
      _prewarmed = false;
      _recentlyUpdated.clear();
    } else {
      _staleCategories.remove(category);
    }
    debugPrint('[itemsCache] cleared $deleted row(s)'
        '${category == null ? ' (all categories)' : ' for $category'}');
    notifyListeners();
    return deleted;
  }

  /// Test hook: writes synthetic items for a category so the offline path can
  /// be exercised without ever having been online. Rows are NOT marked stale,
  /// so a real fetch (once online) overwrites them. Synthetic items carry
  /// placeholder magnet URIs — they are for listing/offline testing only, not
  /// for purchase.
  Future<int> seed(String category, {int count = 5}) async {
    await init();
    final db = await DatabaseProvider().database;
    final now = DateTime.now().toIso8601String();
    final episodic = category == 'ent.tv_shows';

    for (var i = 0; i < count; i++) {
      final id = 'seed-$category-${i + 1}';
      final payload = jsonEncode({
        'id': id,
        'name': 'Seed item ${i + 1}',
        'price': 50,
        'description': episodic ? '' : 'Synthetic item for offline-cache testing.',
        'production_ready': true,
        if (episodic)
          'meta': {
            'episodes': [
              for (var e = 1; e <= 3; e++)
                {
                  'episode_id': '$id-ep$e',
                  'title': 'Seed episode $e',
                  'description': '',
                  'magnet_uri': 'magnet:?xt=urn:btih:SEED',
                },
            ],
          }
        else
          'magnet_uri': 'magnet:?xt=urn:btih:SEED',
      });

      await db.insert(
        _table,
        {
          'item_id': id,
          'category': category,
          'payload': payload,
          'content_hash': md5.convert(utf8.encode(payload)).toString(),
          'position': i,
          'fetched_at': now,
        },
        conflictAlgorithm: ConflictAlgorithm.replace,
      );
    }

    debugPrint('[itemsCache] seeded $count synthetic item(s) for $category');
    notifyListeners();
    return count;
  }

  @override
  void dispose() {
    _conn.removeListener(_onConnectionChanged);
    super.dispose();
  }
}
