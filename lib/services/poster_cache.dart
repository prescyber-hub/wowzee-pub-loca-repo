import 'package:flutter_cache_manager/flutter_cache_manager.dart';

/// Disk cache for catalogue posters.
///
/// Every CachedNetworkImage in the app was using DefaultCacheManager, which
/// holds at most 200 objects. `ent-movies` alone is 224 items, so the listing
/// is larger than the cache that is meant to back it: scrolling far enough
/// evicts posters that were already fetched, and the re-fetch burst that
/// follows is what surfaces as `image_not_supported` on cards whose objects
/// are present and healthy in the bucket (the audit returned 224/224 OK).
/// The same title rendering in the cover view and failing in the listing is
/// the signature of eviction, not of a missing object.
///
/// Sized for the whole catalogue with room to grow, and kept for a year:
/// posters are immutable, content-addressed under `img/{sha}.jpg`, so a
/// changed poster arrives as a different key and nothing needs expiring to
/// pick it up. That also makes the listing readable offline, which a short
/// stale period would quietly undo.
class PosterCache {
  PosterCache._();

  static const String key = 'wowzee_posters';

  static final CacheManager instance = CacheManager(
    Config(
      key,
      stalePeriod: const Duration(days: 365),
      maxNrOfCacheObjects: 1200,
    ),
  );

  /// The last few poster failures, newest first, for `/api/v1/diag`.
  ///
  /// Every CachedNetworkImage hands its errorWidget the exact error and URL,
  /// and every call site was discarding both. A grey placeholder tells you a
  /// poster failed; it does not tell you whether the host refused, the
  /// decode blew up, the connection timed out, or the URL was malformed --
  /// and those have four different fixes. Guessing between them from the
  /// outside cost several wrong theories.
  static final List<Map<String, String>> failures = <Map<String, String>>[];

  /// Local file if this URL (or its path without query) was downloaded earlier.
  static Future<dynamic> fileForUrl(String url) async {
    try {
      final hit = await instance.getFileFromCache(url);
      if (hit != null) return hit.file;
      final bare = url.split('?').first;
      if (bare != url) {
        final hit2 = await instance.getFileFromCache(bare);
        if (hit2 != null) return hit2.file;
      }
    } catch (_) {}
    return null;
  }

  static Future<void> clear() async {
    failures.clear();
    await instance.emptyCache();
  }

  static void noteFailure(String url, Object? error) {
    final e = error?.toString() ?? 'unknown';
    // One entry per URL; a card that rebuilds should not flood the list.
    failures.removeWhere((f) => f['url'] == url);
    failures.insert(0, {
      'url': url,
      'error': e.length > 240 ? e.substring(0, 240) : e,
      'at': DateTime.now().toUtc().toIso8601String(),
    });
    if (failures.length > 20) failures.removeRange(20, failures.length);
    // ignore: avoid_print
    print('[poster] FAILED $url -> $e');
  }
}
