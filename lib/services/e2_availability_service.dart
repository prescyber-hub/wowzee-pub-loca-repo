import 'dart:convert';

import 'package:crypto/crypto.dart';

import 'package:flutter/foundation.dart';
import 'package:http/http.dart' as http;

import 'package:sqflite/sqflite.dart';

import '../config/app_config.dart';
import '../store.dart' show DatabaseProvider;

/// Blind drop-box client for the availability layer (Storj S3).
///
/// Catalogue / images: SigV4 signed GET with [AppConfig.storjAccessKey] /
/// [AppConfig.storjSecretKey] (same full-control keys chainz2 uses). Falls
/// back to anonymous GET via [AppConfig.e2PublicBase] only when credentials
/// are empty. Images exposed to the widget tree use short-lived presigned
/// URLs so [Image.network] works without custom headers.
/// Outbox writes: SigV4 PutObject with the same credentials.
/// chainz2 owns ListBucket and client_device.json writes.
class E2AvailabilityService {
  E2AvailabilityService._();
  static final E2AvailabilityService instance = E2AvailabilityService._();

  bool get enabled => AppConfig.e2AvailabilityEnabled;

  /// True when AppConfig has non-empty S3 credentials (same as chainz2).
  bool get _credsOk {
    final a = AppConfig.storjAccessKey;
    final s = AppConfig.storjSecretKey;
    final e = AppConfig.storjEndpoint;
    final b = AppConfig.storjBucket;
    return a.isNotEmpty && s.isNotEmpty && e.isNotEmpty && b.isNotEmpty;
  }

  /// Anonymous public URL (legacy / linksharing). Prefer signed path.
  Uri _publicUri(String key) => Uri.parse(AppConfig.e2Url(key));

  /// Path-style object URL on the S3 gateway: {endpoint}/{bucket}/{key}
  Uri _s3ObjectUri(String key) {
    final endpoint = AppConfig.storjEndpoint.replaceAll(RegExp(r'/+$'), '');
    final bucket = AppConfig.storjBucket;
    final path = key.replaceFirst(RegExp(r'^/+'), '');
    return Uri.parse('$endpoint/$bucket/$path');
  }

  static const Map<String, String> _noStoreHeaders = {
    'Cache-Control': 'no-cache, no-store',
    'Pragma': 'no-cache',
  };

  /// Signed GET (SigV4 header) when credentials exist; otherwise anonymous.
  Future<http.Response> _freshGet(
    String key, {
    Duration timeout = const Duration(seconds: 12),
    Map<String, String>? extraHeaders,
  }) async {
    if (_credsOk) {
      return _signedGet(key, timeout: timeout, extraHeaders: extraHeaders);
    }
    final base = _publicUri(key);
    final uri = base.replace(queryParameters: {
      ...base.queryParameters,
      't': DateTime.now().millisecondsSinceEpoch.toString(),
    });
    return http
        .get(uri, headers: {..._noStoreHeaders, ...?extraHeaders})
        .timeout(timeout);
  }

  /// SigV4 signed GET — same credentials chainz2 uses for the bucket.
  Future<http.Response> _signedGet(
    String key, {
    Duration timeout = const Duration(seconds: 12),
    Map<String, String>? extraHeaders,
  }) async {
    final access = AppConfig.storjAccessKey;
    final secret = AppConfig.storjSecretKey;
    final endpoint = AppConfig.storjEndpoint.replaceAll(RegExp(r'/+$'), '');
    final bucket = AppConfig.storjBucket;
    final region = AppConfig.storjRegion;
    final path = key.replaceFirst(RegExp(r'^/+'), '');
    final host = Uri.parse(endpoint).host;
    final url = Uri.parse('$endpoint/$bucket/$path');

    final now = DateTime.now().toUtc();
    final amzDate = _amzDate(now);
    final dateStamp = amzDate.substring(0, 8);
    const payloadHash =
        'e3b0c44298fc1c149afbf4c8996fb92427ae41e4649b934ca495991b7852b855'; // empty

    final canonicalHeaders =
        'host:$host\nx-amz-content-sha256:$payloadHash\nx-amz-date:$amzDate\n';
    const signedHeaders = 'host;x-amz-content-sha256;x-amz-date';
    final canonicalRequest = [
      'GET',
      '/$bucket/$path',
      '',
      canonicalHeaders,
      signedHeaders,
      payloadHash,
    ].join('\n');

    final credentialScope = '$dateStamp/$region/s3/aws4_request';
    final stringToSign = [
      'AWS4-HMAC-SHA256',
      amzDate,
      credentialScope,
      sha256.convert(utf8.encode(canonicalRequest)).toString(),
    ].join('\n');

    final signingKey = _awsSigningKey(secret, dateStamp, region, 's3');
    final signature = _hmacHex(signingKey, stringToSign);
    final authorization =
        'AWS4-HMAC-SHA256 Credential=$access/$credentialScope, '
        'SignedHeaders=$signedHeaders, Signature=$signature';

    final headers = <String, String>{
      'Host': host,
      'x-amz-content-sha256': payloadHash,
      'x-amz-date': amzDate,
      'Authorization': authorization,
      ..._noStoreHeaders,
      ...?extraHeaders,
    };

    return http.get(url, headers: headers).timeout(timeout);
  }

  /// Short-lived query-string presigned GET URL for [Image.network] / widgets.
  /// Default expiry 55 minutes. Safe to call on every bind; cheap to compute.
  String presignedGetUrl(
    String key, {
    Duration expires = const Duration(minutes: 55),
  }) {
    final path = key.replaceFirst(RegExp(r'^/+'), '');
    if (!_credsOk) {
      return AppConfig.e2Url(path);
    }
    final access = AppConfig.storjAccessKey;
    final secret = AppConfig.storjSecretKey;
    final endpoint = AppConfig.storjEndpoint.replaceAll(RegExp(r'/+$'), '');
    final bucket = AppConfig.storjBucket;
    final region = AppConfig.storjRegion;
    final host = Uri.parse(endpoint).host;

    final now = DateTime.now().toUtc();
    final amzDate = _amzDate(now);
    final dateStamp = amzDate.substring(0, 8);
    final expiresSec = expires.inSeconds.clamp(60, 7 * 24 * 3600);
    final credentialScope = '$dateStamp/$region/s3/aws4_request';
    final credential = '$access/$credentialScope';

    // Query params must be sorted lexicographically for the canonical request.
    final params = <String, String>{
      'X-Amz-Algorithm': 'AWS4-HMAC-SHA256',
      'X-Amz-Credential': credential,
      'X-Amz-Date': amzDate,
      'X-Amz-Expires': '$expiresSec',
      'X-Amz-SignedHeaders': 'host',
    };
    final sortedKeys = params.keys.toList()..sort();
    final canonicalQuery = sortedKeys
        .map((k) =>
            '${Uri.encodeQueryComponent(k)}=${Uri.encodeQueryComponent(params[k]!)}')
        .join('&');

    final canonicalHeaders = 'host:$host\n';
    const signedHeaders = 'host';
    const payloadHash = 'UNSIGNED-PAYLOAD';
    final canonicalRequest = [
      'GET',
      '/$bucket/$path',
      canonicalQuery,
      canonicalHeaders,
      signedHeaders,
      payloadHash,
    ].join('\n');

    final stringToSign = [
      'AWS4-HMAC-SHA256',
      amzDate,
      credentialScope,
      sha256.convert(utf8.encode(canonicalRequest)).toString(),
    ].join('\n');

    final signingKey = _awsSigningKey(secret, dateStamp, region, 's3');
    final signature = _hmacHex(signingKey, stringToSign);

    return '$endpoint/$bucket/$path?$canonicalQuery&X-Amz-Signature=$signature';
  }

  /// If [url] points at our private gateway bucket object, return a presigned
  /// equivalent; otherwise return [url] unchanged (TMDB, imgBB, local, …).
  /// Delegates to [AppConfig.normalizeImageUrl] so every UI path shares one
  /// implementation (7-day query-string presign).
  String resolveImageUrl(String? url) {
    return AppConfig.normalizeImageUrl(url) ?? '';
  }

  /// Rewrite image fields on a catalogue item map in-place.
  void _presignItemImages(Map<String, dynamic> item) {
    for (final field in ['image_url', 'image', 'poster', 'cover', 'thumbnail']) {
      final v = item[field];
      if (v is String && v.isNotEmpty) {
        item[field] = resolveImageUrl(v);
      }
    }
  }

  /// True when the most recent catalogue read came out of the local cache
  /// rather than the bucket. Drives the grey/orange store indicator, so the
  /// dot reports what the user is actually looking at instead of the result
  /// of a separate probe that may disagree with it.
  bool _servingFromCache = false;
  bool get servingFromCache => _servingFromCache;

  /// When the body currently on screen was last confirmed against the bucket.
  DateTime? _lastCatalogSync;
  DateTime? get lastCatalogSync => _lastCatalogSync;

  // ---------------- validator cache (ETag / sha256) ----------------
  // Created here with CREATE TABLE IF NOT EXISTS rather than through
  // store.dart's migration chain, for the same reason ItemsCacheService
  // gives: this is derived data we can always refetch, and it should not be
  // able to put a schema migration -- and the real user state behind it -- at
  // risk. This table holds validators and bodies for raw bucket objects;
  // ItemsCacheService sits ABOVE it and caches parsed items per category.
  static const String _cacheTable = 'e2_object_cache';
  bool _cacheTableReady = false;

  Future<Database?> _cacheDb() async {
    try {
      final db = await DatabaseProvider().database;
      if (!_cacheTableReady) {
        await db.execute('''
          CREATE TABLE IF NOT EXISTS $_cacheTable (
            key TEXT PRIMARY KEY,
            body TEXT NOT NULL,
            etag TEXT,
            sha256 TEXT,
            fetched_at INTEGER NOT NULL
          )
        ''');
        _cacheTableReady = true;
      }
      return db;
    } catch (e) {
      debugPrint('[e2cache] table unavailable: $e');
      return null;
    }
  }

  Future<({String body, String? etag})?> _readCache(String key) async {
    final db = await _cacheDb();
    if (db == null) return null;
    try {
      final rows = await db.query(_cacheTable,
          columns: ['body', 'etag'], where: 'key = ?', whereArgs: [key], limit: 1);
      if (rows.isEmpty) return null;
      return (body: rows.first['body'] as String, etag: rows.first['etag'] as String?);
    } catch (e) {
      debugPrint('[e2cache] read $key: $e');
      return null;
    }
  }

  /// Returns true when the stored content actually changed, so callers can
  /// skip re-parsing and the UI can skip rebuilding an identical list. This
  /// is the hash check: a publisher that emits no ETag, or re-uploads a
  /// byte-identical body, still costs nothing downstream.
  Future<bool> _writeCache(String key, String body, String? etag) async {
    final db = await _cacheDb();
    final digest = sha256.convert(utf8.encode(body)).toString();
    if (db == null) return true;
    try {
      final prior = await db.query(_cacheTable,
          columns: ['sha256'], where: 'key = ?', whereArgs: [key], limit: 1);
      final unchanged =
          prior.isNotEmpty && (prior.first['sha256'] as String?) == digest;
      await db.insert(
        _cacheTable,
        {
          'key': key,
          'body': body,
          'etag': etag,
          'sha256': digest,
          'fetched_at': DateTime.now().millisecondsSinceEpoch,
        },
        conflictAlgorithm: ConflictAlgorithm.replace,
      );
      return !unchanged;
    } catch (e) {
      debugPrint('[e2cache] write $key: $e');
      return true; // never claim "unchanged" on a failed write
    }
  }

  Future<void> _touchCache(String key) async {
    final db = await _cacheDb();
    if (db == null) return;
    try {
      await db.update(
        _cacheTable,
        {'fetched_at': DateTime.now().millisecondsSinceEpoch},
        where: 'key = ?',
        whereArgs: [key],
      );
    } catch (_) {}
  }

  /// Does this body decode as JSON at all? The shape is the caller's
  /// business -- a bare list, `{items: […]}`, a wallet object -- so this only
  /// rejects what no caller could ever read.
  static bool _isWellFormedJson(String body) {
    if (body.trim().isEmpty) return false;
    try {
      jsonDecode(body);
      return true;
    } catch (_) {
      return false;
    }
  }

  /// Conditional catalogue read: cache first, network to revalidate.
  ///
  /// Deliberately does NOT use [_freshGet]. That appends `?t=<ms>` and sends
  /// `no-store`, which is right for wallet polling -- credits must never be
  /// stale -- but it makes every catalogue read a mandatory full-body
  /// download and throws away the ETag, so there is nothing to revalidate
  /// against and nothing to fall back on when the bucket is unreachable.
  ///
  /// Here the stored ETag goes back as `If-None-Match`. The server answers
  /// 304 (keep what we hold, one round-trip, no body) or 200 with a new body,
  /// which we sha256 so an unchanged body on an ETag-less server still costs
  /// no re-parse. Any failure -- offline, timeout, 5xx -- serves the cache.
  /// Nothing expires on a timer: an unreachable bucket must never be able to
  /// empty a catalogue the user is reading.
  Future<({String body, bool changed, bool fromCache})?> getCatalogJson(
    String key, {
    Duration timeout = const Duration(seconds: 20),
  }) async {
    final cached = await _readCache(key);

    try {
      final res = await _freshGet(
        key,
        timeout: timeout,
        extraHeaders: {
          if (cached?.etag != null && cached!.etag!.isNotEmpty)
            'If-None-Match': cached.etag!,
        },
      );

      if (res.statusCode == 304 && cached != null) {
        await _touchCache(key);
        _servingFromCache = false;
        _lastCatalogSync = DateTime.now();
        debugPrint('[e2] $key → 304, cache current');
        return (body: cached.body, changed: false, fromCache: true);
      }

      if (res.statusCode == 200) {
        final body = res.body;
        // Agnostic to however chainz2 publishes: full rewrite, incremental,
        // ETag or no ETag. The one thing we refuse to do is persist a body
        // we cannot parse. A publisher caught mid-write, a proxy error page
        // served as 200, or a truncated upload would otherwise overwrite a
        // good cache with rubbish and take the catalogue down offline too.
        // Unparseable 200 is treated as a failed read: keep what we hold.
        if (!_isWellFormedJson(body)) {
          debugPrint('[e2] $key → 200 but unparseable (${body.length}B), '
              'keeping cache');
          if (cached != null) {
            _servingFromCache = true;
            return (body: cached.body, changed: false, fromCache: true);
          }
          return null;
        }
        final changed = await _writeCache(
            key, body, res.headers['etag'] ?? res.headers['ETag']);
        _servingFromCache = false;
        _lastCatalogSync = DateTime.now();
        debugPrint('[e2] $key → 200 ${body.length}B '
            '${changed ? "(changed)" : "(identical)"}');
        return (body: body, changed: changed, fromCache: false);
      }

      debugPrint('[e2] $key → HTTP ${res.statusCode}');
    } catch (e) {
      debugPrint('[e2] $key network failed: $e');
    }

    if (cached != null) {
      _servingFromCache = true;
      debugPrint('[e2] $key → serving cache (offline)');
      return (body: cached.body, changed: false, fromCache: true);
    }
    return null;
  }

  /// Filesystem-safe slug matching chainz2 `e2_publisher.category_slug`.
  static String categorySlug(String category) {
    final text = category.trim().toLowerCase();
    final out = StringBuffer();
    for (final rune in text.runes) {
      final c = String.fromCharCode(rune);
      if (RegExp(r'[a-z0-9]').hasMatch(c)) {
        out.write(c);
      } else {
        out.write('-');
      }
    }
    var slug = out.toString().replaceAll(RegExp(r'-+'), '-').replaceAll(RegExp(r'^-|-$'), '');
    return slug.isEmpty ? 'uncategorised' : slug;
  }

  /// Probe: can we GET the catalog index (or CSV)? Used for landing green + Active.
  Future<bool> probeReachable({Duration timeout = const Duration(seconds: 8)}) async {
    if (!enabled) return false;
    for (final key in [
      'catalog/index.json',
      'catalog/items.json',
      'catalog/items.csv',
      'catalog/categories/ent-movies.json',
    ]) {
      try {
        final res = await _freshGet(key, timeout: timeout);
        if (res.statusCode == 200) return true;
        debugPrint('[e2] probe $key → HTTP ${res.statusCode}');
      } catch (e) {
        debugPrint('[e2] probe $key failed: $e');
      }
    }
    return false;
  }

  /// Category-scoped catalogue — same role as GET /items?category=
  Future<List<Map<String, dynamic>>> fetchCategoryItems(String category) async {
    List<Map<String, dynamic>> _presignAll(List<Map<String, dynamic>> rows) {
      for (final r in rows) {
        _presignItemImages(r);
      }
      return rows;
    }

    final slug = categorySlug(category);
    // Publisher historically wrote ent-tv_shows (underscore kept) while
    // categorySlug maps non-alnum → hyphen (ent-tv-shows). Try both.
    final lower = category.trim().toLowerCase();
    final underscored = lower.replaceAll('.', '-'); // ent.tv_shows → ent-tv_shows
    final candidates = <String>{
      'catalog/categories/$slug.json',
      'catalog/categories/$underscored.json',
      'catalog/categories/$lower.json',
      'catalog/categories/${lower.replaceAll('.', '_')}.json',
    };

    for (final key in candidates) {
      try {
        final got = await getCatalogJson(key);
        if (got == null) continue;
        final rows = _parseItemList(got.body);
        if (rows.isNotEmpty) {
          debugPrint('[e2] category hit $key → ${rows.length} rows'
              '${got.fromCache ? " (cache)" : ""}');
          return _presignAll(rows);
        }
      } catch (e) {
        debugPrint('[e2] category try $key: $e');
      }
    }

    // Resolve slug from index.json (authoritative list from publisher).
    try {
      // index.json is how the publisher names its own slugs, so it is the one
      // read that must keep working offline: without it a slug the publisher
      // renamed cannot be resolved back to a cached body.
      final idxGot = await getCatalogJson('catalog/index.json',
          timeout: const Duration(seconds: 15));
      if (idxGot != null) {
        final idx = jsonDecode(idxGot.body);
        if (idx is Map && idx['categories'] is List) {
          for (final c in idx['categories'] as List) {
            if (c is! Map) continue;
            final name = c['category']?.toString() ?? '';
            final s = c['slug']?.toString() ?? '';
            final key = c['key']?.toString() ?? '';
            if (name == category || s == slug || categorySlug(name) == slug) {
              final k = key.isNotEmpty ? key : 'catalog/categories/$s.json';
              final got = await getCatalogJson(k,
                  timeout: const Duration(seconds: 20));
              if (got != null) {
                final rows = _parseItemList(got.body);
                if (rows.isNotEmpty) return _presignAll(rows);
              }
            }
          }
        }
      }
    } catch (e) {
      debugPrint('[e2] index resolve failed: $e');
    }

    // Full catalogue filter
    final all = await fetchAllItemsJson();
    final filtered = all.where((row) {
      final cat = row['category']?.toString() ?? '';
      return cat == category || categorySlug(cat) == slug;
    }).toList();
    debugPrint('[e2] items.json filter $category → ${filtered.length}');
    return filtered;
  }

  List<Map<String, dynamic>> _parseItemList(String body) {
    final decoded = jsonDecode(body);
    if (decoded is List) {
      return decoded
          .whereType<Map>()
          .map((e) => Map<String, dynamic>.from(e))
          .toList();
    }
    if (decoded is Map && decoded['items'] is List) {
      return (decoded['items'] as List)
          .whereType<Map>()
          .map((e) => Map<String, dynamic>.from(e))
          .toList();
    }
    return [];
  }

  Future<List<Map<String, dynamic>>> fetchAllItemsJson() async {
    final got = await getCatalogJson('catalog/items.json',
        timeout: const Duration(seconds: 30));
    if (got == null) {
      throw StateError('catalog/items.json unavailable (no cache)');
    }
    final decoded = jsonDecode(got.body);
    if (decoded is! List) {
      throw StateError('catalog/items.json not a list');
    }
    return decoded.whereType<Map>().map((e) => Map<String, dynamic>.from(e)).toList();
  }

  /// Read-only wallet profile (tokens + flags).
  Future<Map<String, dynamic>?> fetchClientDevice(String userId) async {
    if (userId.isEmpty) return null;
    final key = 'wallets/$userId/client_device.json';
    try {
      // Conditional, not no-store: a 304 means the bucket just confirmed the
      // balance we hold, so it is current AND it survives going offline.
      final got = await getCatalogJson(key, timeout: const Duration(seconds: 10));
      if (got == null) {
        debugPrint('[e2] client_device unavailable for $userId');
        return null;
      }
      final decoded = jsonDecode(got.body);
      if (decoded is Map) {
        final m = Map<String, dynamic>.from(decoded);
        debugPrint('[e2] client_device ok tokens=${m['tokens']} id=${m['device_id']}');
        return m;
      }
    } catch (e) {
      debugPrint('[e2] client_device fetch failed: $e');
    }
    return null;
  }

  /// First-seen wallet announce (no /device/add HTTP).
  
  /// Transaction history read model — wallets/{id}/transactions.json
  Future<List<Map<String, dynamic>>> fetchTransactions(String userId) async {
    if (userId.isEmpty) return [];
    final key = 'wallets/$userId/transactions.json';
    try {
      final got = await getCatalogJson(key, timeout: const Duration(seconds: 12));
      if (got == null) return [];
      final decoded = jsonDecode(got.body);
      if (decoded is! List) return [];
      return decoded
          .whereType<Map>()
          .map((e) => Map<String, dynamic>.from(e))
          .toList();
    } catch (e) {
      debugPrint('[e2] transactions fetch failed: $e');
      return [];
    }
  }

  /// Pendings assigned to / owned by this wallet
  Future<List<Map<String, dynamic>>> fetchPendings(String userId) async {
    if (userId.isEmpty) return [];
    final key = 'wallets/$userId/pendings.json';
    try {
      final got = await getCatalogJson(key, timeout: const Duration(seconds: 12));
      if (got == null) return [];
      final decoded = jsonDecode(got.body);
      if (decoded is! List) return [];
      return decoded
          .whereType<Map>()
          .map((e) => Map<String, dynamic>.from(e))
          .toList();
    } catch (e) {
      debugPrint('[e2] pendings fetch failed: $e');
      return [];
    }
  }

  Future<bool> putRegisterOutbox({
    required String userId,
    String? appVersion,
    String? hardwareId,
    String? role,
    String? walletAddress,
    String? bindNonce,
    String? bindSignature,
  }) async {
    final id = userId.replaceAll(RegExp(r'[^A-Za-z0-9_-]'), '_');
    final key = 'wallets/$userId/outbox/register_$id.json';
    final body = jsonEncode({
      'device_id': userId,
      'wallet_id': userId,
      'app_version': appVersion ?? '1.0.0',
      // Same anchor the HTTP /device/add path sends. This is the path that
      // actually runs when e2 availability is on, so omitting it here would
      // have left the whole hardware-anchor mechanism dead in practice while
      // looking wired up.
      if (hardwareId != null) 'hardware_id': hardwareId,
      if (role != null) 'role': role,
      // Bind proof for chainz2 worker: sets ClientDevice.wallet_address without
      // APK → chainz2 HTTP. Required for on-chain mint target (tweaker/TAC/SMS).
      if (walletAddress != null && walletAddress.isNotEmpty) 'wallet_address': walletAddress,
      if (bindNonce != null && bindNonce.isNotEmpty) 'bind_nonce': bindNonce,
      if (bindSignature != null && bindSignature.isNotEmpty) 'bind_signature': bindSignature,
      'submitted_at': DateTime.now().toUtc().toIso8601String(),
    });
    return _putOutbox(key, body);
  }

  /// Reload request → outbox/payment_{id}.json (worker credits after cycle).
  /// Pure REST: POST /api/wallet/payment-claim (no Storj outbox).
  static double? lastPaymentNewBalance;

  Future<bool> putPaymentOutbox({
    required String userId,
    required String ref,
    required double amountKsh,
    String? transactionId,
    String? raw,
  }) async {
    lastPaymentNewBalance = null;
    try {
      final uri = Uri.parse('${AppConfig.baseUrl}/api/wallet/payment-claim');
      final res = await http
          .post(
            uri,
            headers: {
              ...AppConfig.defaultHeaders,
              'Content-Type': 'application/json',
              'User-Agent': 'Wowzee-PaymentClaim',
            },
            body: jsonEncode({
              'device_id': userId,
              'ref': ref,
              'amount_ksh': amountKsh,
              if (raw != null && raw.isNotEmpty) 'raw': raw,
            }),
          )
          .timeout(const Duration(seconds: 15));
      if (res.statusCode >= 200 && res.statusCode < 300) {
        debugPrint('[e2] payment-claim OK ${res.statusCode}: ${res.body}');
        try {
          final d = jsonDecode(res.body);
          if (d is Map) {
            final c = d['credited'];
            if (c is Map && c['new_balance'] is num) {
              lastPaymentNewBalance = (c['new_balance'] as num).toDouble();
            } else if (d['new_balance'] is num) {
              lastPaymentNewBalance = (d['new_balance'] as num).toDouble();
            }
          }
        } catch (_) {}
        return true;
      }
      lastWriteError = 'payment-claim HTTP ${res.statusCode}: ${res.body}';
      debugPrint('[e2] $lastWriteError');
      return false;
    } catch (e) {
      lastWriteError = 'payment-claim: $e';
      debugPrint('[e2] $lastWriteError');
      return false;
    }
  }

  /// Purchase → outbox/txn_{id}.json
  /// Pure REST: POST /transactions (item_purchase) — no Storj outbox.
  Future<bool> putTxnOutbox({
    required String userId,
    required String transactionId,
    required double tokenCost,
    String? item,
    String? category,
  }) async {
    try {
      final uri = Uri.parse('${AppConfig.baseUrl}/transactions');
      final res = await http
          .post(
            uri,
            headers: {
              ...AppConfig.defaultHeaders,
              'Content-Type': 'application/json',
              'User-Agent': 'Wowzee-Purchase',
            },
            body: jsonEncode({
              'device_id': userId,
              'type': 'item_purchase',
              'item': item ?? 'item',
              'token_cost': tokenCost.round(),
              'category': category,
              'transaction_id': transactionId,
            }),
          )
          .timeout(const Duration(seconds: 12));
      if (res.statusCode >= 200 && res.statusCode < 300) {
        debugPrint('[e2] purchase /transactions OK ${res.statusCode}');
        return true;
      }
      lastWriteError = 'purchase HTTP ${res.statusCode}: ${res.body}';
      debugPrint('[e2] $lastWriteError');
      return false;
    } catch (err) {
      lastWriteError = 'purchase: $err';
      debugPrint('[e2] $lastWriteError');
      return false;
    }
  }

  /// TAC redemption → outbox/tac_{code}.json. A Termux service drains this and
  /// calls the local chainz2 /api/tac/redeem (loopback); the credit lands on
  /// the wallet balance, same as the M-Pesa reload flow. Best-effort location
  /// (SIM country + GPS) rides along for the admin dashboard.
  /// Pure REST TAC — no Storj outbox file.
  Future<bool> putTacOutbox({
    required String userId,
    required String code,
    double? lat,
    double? lon,
    String? countryIso,
  }) async {
    return redeemTacDirect(
      userId: userId,
      code: code,
      lat: lat,
      lon: lon,
      countryIso: countryIso,
    );
  }

  /// POST /api/tac/redeem on AppConfig.baseUrl (local chainz2). Returns true
  /// when the server credits or reports already_activated.
  static double? lastRedeemNewBalance;
  static double? lastRedeemTokens;

  Future<bool> redeemTacDirect({
    required String userId,
    required String code,
    double? lat,
    double? lon,
    String? countryIso,
  }) async {
    try {
      final uri = Uri.parse('${AppConfig.baseUrl}/api/tac/redeem');
      final res = await http
          .post(
            uri,
            headers: {
              'Content-Type': 'application/json',
              'User-Agent': 'LocaV6-TAC',
            },
            body: jsonEncode({
              'code': code,
              'device_id': userId,
              if (lat != null) 'lat': lat,
              if (lon != null) 'lon': lon,
              if (countryIso != null && countryIso.isNotEmpty)
                'country_iso': countryIso,
            }),
          )
          .timeout(const Duration(seconds: 12));
      if (res.statusCode >= 200 && res.statusCode < 300) {
        debugPrint('[e2] tac redeem direct ${res.statusCode}: ${res.body}');
        lastRedeemNewBalance = null;
        lastRedeemTokens = null;
        try {
          final d = jsonDecode(res.body);
          if (d is Map) {
            if (d['new_balance'] is num) {
              lastRedeemNewBalance = (d['new_balance'] as num).toDouble();
            }
            if (d['tokens'] is num) {
              lastRedeemTokens = (d['tokens'] as num).toDouble();
            }
          }
        } catch (_) {}
        return true;
      }
      debugPrint('[e2] tac redeem direct failed ${res.statusCode}: ${res.body}');
      lastWriteError = 'TAC redeem HTTP ${res.statusCode}: ${res.body}';
      return false;
    } catch (e) {
      debugPrint('[e2] tac redeem direct error: $e');
      lastWriteError = 'TAC redeem: $e';
      return false;
    }
  }

  /// Why the last outbox write failed, for the UI and `/api/v1/diag`.
  /// Null once a write succeeds.
  static String? lastWriteError;

  Future<bool> _putOutbox(String key, String body) async {
    final path = key.replaceFirst(RegExp(r'^/+'), '');
    // Storj S3 PutObject (SigV4). Same contract as before: outbox is
    // untrusted input; chainz2 worker validates size / duplicates / caps.
    // Credentials live in AppConfig (overridable via --dart-define). Prefer a
    // write-scoped access grant in production; full keys are fine for lab.
    try {
      final access = AppConfig.storjAccessKey;
      final secret = AppConfig.storjSecretKey;
      final endpoint = AppConfig.storjEndpoint.replaceAll(RegExp(r'/+$'), '');
      final bucket = AppConfig.storjBucket;
      final region = AppConfig.storjRegion;
      if (access.isEmpty || secret.isEmpty || endpoint.isEmpty || bucket.isEmpty) {
        lastWriteError = 'Storj S3 credentials not configured';
        return false;
      }

      final host = Uri.parse(endpoint).host;
      // Path-style: https://gateway.storjshare.io/{bucket}/{key}
      final url = Uri.parse('$endpoint/$bucket/$path');
      final payload = utf8.encode(body);
      final contentType = 'application/json';

      final now = DateTime.now().toUtc();
      final amzDate = _amzDate(now); // 20261109T161500Z
      final dateStamp = amzDate.substring(0, 8); // 20261109
      final payloadHash = sha256.convert(payload).toString();

      final canonicalHeaders =
          'content-type:$contentType\nhost:$host\nx-amz-content-sha256:$payloadHash\nx-amz-date:$amzDate\n';
      final signedHeaders = 'content-type;host;x-amz-content-sha256;x-amz-date';
      final canonicalRequest = [
        'PUT',
        '/$bucket/$path',
        '', // no query
        canonicalHeaders,
        signedHeaders,
        payloadHash,
      ].join('\n');

      final credentialScope = '$dateStamp/$region/s3/aws4_request';
      final stringToSign = [
        'AWS4-HMAC-SHA256',
        amzDate,
        credentialScope,
        sha256.convert(utf8.encode(canonicalRequest)).toString(),
      ].join('\n');

      final signingKey = _awsSigningKey(secret, dateStamp, region, 's3');
      final signature = _hmacHex(signingKey, stringToSign);
      final authorization =
          'AWS4-HMAC-SHA256 Credential=$access/$credentialScope, '
          'SignedHeaders=$signedHeaders, Signature=$signature';

      final res = await http
          .put(
            url,
            headers: {
              'Content-Type': contentType,
              'Host': host,
              'x-amz-content-sha256': payloadHash,
              'x-amz-date': amzDate,
              'Authorization': authorization,
            },
            body: payload,
          )
          .timeout(const Duration(seconds: 20));

      if (res.statusCode >= 200 && res.statusCode < 300) {
        debugPrint('[e2] s3 PUT $key ok (${res.statusCode})');
        lastWriteError = null;
        return true;
      }
      lastWriteError = 'HTTP ${res.statusCode}: ${_short(res.body)}';
      debugPrint('[e2] s3 PUT $key ${res.statusCode}: ${res.body}');
      return false;
    } catch (e) {
      lastWriteError = e.toString();
      debugPrint('[e2] s3 PUT $key error: $e');
      return false;
    }
  }

  static String _amzDate(DateTime utc) {
    String two(int n) => n.toString().padLeft(2, '0');
    return '${utc.year.toString().padLeft(4, '0')}'
        '${two(utc.month)}${two(utc.day)}T'
        '${two(utc.hour)}${two(utc.minute)}${two(utc.second)}Z';
  }

  static List<int> _hmac(List<int> key, String data) {
    final h = Hmac(sha256, key);
    return h.convert(utf8.encode(data)).bytes;
  }

  static String _hmacHex(List<int> key, String data) {
    final h = Hmac(sha256, key);
    return h.convert(utf8.encode(data)).toString();
  }

  static List<int> _awsSigningKey(
    String secret,
    String dateStamp,
    String region,
    String service,
  ) {
    final kDate = _hmac(utf8.encode('AWS4$secret'), dateStamp);
    final kRegion = _hmac(kDate, region);
    final kService = _hmac(kRegion, service);
    return _hmac(kService, 'aws4_request');
  }

  static String _short(String s) =>
      s.length <= 180 ? s : '${s.substring(0, 180)}…';
}
