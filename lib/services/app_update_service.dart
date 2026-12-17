import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data' show BytesBuilder;

import 'package:crypto/crypto.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:http/http.dart' as http;
import 'package:open_file/open_file.dart';
import 'package:package_info_plus/package_info_plus.dart';
import 'package:path_provider/path_provider.dart';

import '../config/app_config.dart';
import '../utils/device_role.dart';

/// App updates, pulled straight from the public Supabase bucket.
///
/// CI publishes each main build as <=45 MiB parts plus
/// `catalog/apps/latest.json` (see scripts/ci/upload_apk_e2.py). This reads
/// that manifest anonymously -- no device id is sent, nothing is registered,
/// and nothing about this device is stored anywhere server-side. It replaces
/// the chainz2 path (per-device `update_link` rows behind `/api/flags/<id>`,
/// the APK served by chainz2, no integrity check).
///
/// The download is the app's own, one connection per part, each part and
/// the whole file checked against the manifest's sha256. A browser download
/// of build 299 came back the right size with different bytes and the
/// installer refused it ("v2 digest of contents did not verify"); a bad part
/// here is fetched again instead of ever reaching the installer.
///
/// Phones only: a TV kiosk updates through a phone's /share.
/// A verified update survives the app being cleared from RAM (it was lost
/// with the process and had to be downloaded again): the APK is kept beside a
/// `.sha256` marker written only after verification, and a check() finding
/// both, matching the manifest, goes straight to "tap to install". Anything
/// older or unverified is deleted on every check, and everything once this
/// build is current.
///
/// Install goes through a native PackageInstaller session (MainActivity,
/// channel loca_v6/installer). The old open_file hand-off stalled silently
/// when "install unknown apps" was off; now that case opens the setting, and
/// the install resumes by itself when the user comes back.
enum UpdateState { none, available, downloading, ready, failed }

class AppUpdateService extends ChangeNotifier {
  AppUpdateService._();
  static final AppUpdateService instance = AppUpdateService._();

  static const _manifestKey = 'catalog/apps/latest.json';
  static const _filePrefix = 'wowzee-update-';

  UpdateState _state = UpdateState.none;
  UpdateState get state => _state;
  double _progress = 0;
  double get progress => _progress;
  int? _latestCode;
  int? get latestCode => _latestCode;
  String? _error;
  String? get error => _error;
  String? _apkPath;
  Map<String, dynamic>? _manifest;
  bool _checking = false;
  bool _installWanted = false; // waiting for the unknown-sources setting

  static const _installer = MethodChannel('loca_v6/installer');
  bool _channelReady = false;

  void _ensureChannel() {
    if (_channelReady) return;
    _channelReady = true;
    _installer.setMethodCallHandler((call) async {
      if (call.method != 'installStatus') return;
      final args = Map<String, dynamic>.from(call.arguments as Map);
      final status = args['status'] as String?;
      switch (status) {
        case 'confirm':
          _set(UpdateState.ready, error: 'confirm the install on screen');
          break;
        case 'success':
          break; // the app is replaced; this process ends
        case 'aborted':
          _set(UpdateState.ready, error: 'install cancelled · tap the icon to install');
          break;
        case 'conflict':
          _set(UpdateState.ready,
              error: 'signature differs · uninstall Wowzee, then install');
          break;
        default:
          _set(UpdateState.ready, error: 'install failed (${status ?? '?'}) · tap the icon to retry');
      }
    });
  }

  Future<Directory> _dir() async {
    final base = await getApplicationSupportDirectory();
    final d = Directory('${base.path}/updates');
    if (!await d.exists()) await d.create(recursive: true);
    return d;
  }

  void _set(UpdateState s, {String? error}) {
    _state = s;
    _error = error;
    notifyListeners();
  }

  /// Compare the published build with this one. Cheap; safe to call often.
  Future<void> check() async {
    if (_checking || _state == UpdateState.downloading) return;
    if (!Platform.isAndroid) return;
    _checking = true;
    try {
      if (await DeviceRole.isDisplayBot()) return; // TVs update via /share
      _ensureChannel();
      final own = int.tryParse((await PackageInfo.fromPlatform()).buildNumber) ?? 0;

      final url = '${AppConfig.normalizeImageUrl(_manifestKey)}?t=${DateTime.now().millisecondsSinceEpoch}';
      final res = await http.get(Uri.parse(url)).timeout(const Duration(seconds: 10));
      if (res.statusCode != 200) return;
      final data = jsonDecode(res.body);
      if (data is! Map) return;
      final manifest = Map<String, dynamic>.from(data);
      final code = (manifest['version_code'] as num?)?.toInt();
      final parts = manifest['parts'];
      if (code == null || parts is! List || parts.isEmpty || manifest['sha256'] is! String) return;

      if (code > own) {
        _manifest = manifest;
        _latestCode = code;
        await _deleteLeftovers(keepCode: code);
        if (_state == UpdateState.downloading) return;
        // Already downloaded and verified before the app was cleared?
        final kept = await _verifiedFile(code, manifest['sha256'] as String,
            (manifest['size'] as num?)?.toInt() ?? 0);
        if (kept != null) {
          _apkPath = kept.path;
          _progress = 1;
          if (_state != UpdateState.ready) _set(UpdateState.ready);
          if (_installWanted) {
            _installWanted = false;
            unawaited(install());
          }
        } else if (_state != UpdateState.ready || _apkPath == null) {
          _set(UpdateState.available);
        }
      } else {
        await _deleteLeftovers(keepCode: null); // this build is current
        if (_state != UpdateState.none) {
          _manifest = null;
          _latestCode = null;
          _apkPath = null;
          _set(UpdateState.none);
        }
      }
    } catch (e) {
      debugPrint('[update] check failed (non-fatal): $e');
    } finally {
      _checking = false;
    }
  }

  /// Download every part, verifying each, into app-private cache.
  Future<void> download() async {
    final m = _manifest;
    if (m == null || _state == UpdateState.downloading) return;
    final code = (m['version_code'] as num).toInt();
    final total = (m['size'] as num?)?.toInt() ?? 0;
    final expected = (m['sha256'] as String).toLowerCase();
    final parts = (m['parts'] as List).cast<Map>();

    _progress = 0;
    _set(UpdateState.downloading);
    File? out;
    try {
      final dir = await _dir();
      out = File('${dir.path}/$_filePrefix$code.apk');
      if (await out.exists()) await out.delete();
      final marker = File('${out.path}.sha256');
      if (await marker.exists()) await marker.delete();
      final sink = out.openWrite();
      final whole = _DigestSink();
      final wholeInput = sha256.startChunkedConversion(whole);
      var done = 0;
      try {
        for (final part in parts) {
          final bytes = await _fetchPart(part, onBytes: (n) {
            _progress = total > 0 ? ((done + n) / total).clamp(0.0, 1.0) : 0;
            notifyListeners();
          });
          sink.add(bytes);
          wholeInput.add(bytes);
          done += bytes.length;
        }
      } finally {
        await sink.close();
        wholeInput.close();
      }
      final got = whole.value?.toString();
      if (got != expected || (total > 0 && done != total)) {
        await out.delete();
        _set(UpdateState.failed, error: 'update damaged in transit · tap the icon to retry');
        return;
      }
      // Marker last: only a fully verified file ever has one.
      await File('${out.path}.sha256').writeAsString(expected, flush: true);
      _apkPath = out.path;
      _progress = 1;
      _set(UpdateState.ready);
    } catch (e) {
      debugPrint('[update] download failed: $e');
      try {
        if (out != null && await out.exists()) await out.delete();
        if (out != null) {
          final m = File('${out.path}.sha256');
          if (await m.exists()) await m.delete();
        }
      } catch (_) {}
      _set(UpdateState.failed, error: 'update failed · tap the icon to retry');
    }
  }

  /// One part, one connection, size + sha256 checked; retried up to 3 times.
  Future<List<int>> _fetchPart(Map part, {required void Function(int) onBytes}) async {
    final key = part['key'] as String;
    final size = (part['size'] as num).toInt();
    final want = (part['sha256'] as String).toLowerCase();
    Object? lastError;
    for (var attempt = 1; attempt <= 3; attempt++) {
      final client = http.Client();
      try {
        final req = http.Request('GET', Uri.parse('${AppConfig.baseUrl}/uploads/$key'));
        final res = await client.send(req).timeout(const Duration(seconds: 30));
        if (res.statusCode != 200) throw HttpException('HTTP ${res.statusCode} for $key');
        final buf = BytesBuilder(copy: false);
        await for (final chunk in res.stream.timeout(const Duration(seconds: 30))) {
          buf.add(chunk);
          onBytes(buf.length);
        }
        final bytes = buf.takeBytes();
        if (bytes.length != size) throw StateError('$key: ${bytes.length} of $size bytes');
        if (sha256.convert(bytes).toString() != want) throw StateError('$key: checksum mismatch');
        return bytes;
      } catch (e) {
        lastError = e;
        debugPrint('[update] part $key attempt $attempt failed: $e');
      } finally {
        client.close();
      }
    }
    throw lastError ?? StateError('part $key failed');
  }

  /// Hand the verified APK to the system installer.
  Future<void> install() async {
    final path = _apkPath;
    if (path == null || !await File(path).exists()) {
      _apkPath = null;
      _set(_manifest == null ? UpdateState.none : UpdateState.available);
      return;
    }
    _ensureChannel();
    try {
      final r = await _installer.invokeMethod<String>('install', {'path': path});
      if (r == 'needs_permission') {
        // Settings is open on "install unknown apps"; resume on return.
        _installWanted = true;
        _set(UpdateState.ready, error: 'allow installs from Wowzee, then come back');
        return;
      }
      _set(UpdateState.ready, error: 'opening the installer');
    } on MissingPluginException {
      final result = await OpenFile.open(path, type: 'application/vnd.android.package-archive');
      if (result.type != ResultType.done) {
        _set(UpdateState.ready, error: 'installer did not open · tap the icon again');
      }
    } on PlatformException catch (e) {
      debugPrint('[update] install: ${e.message}');
      _set(UpdateState.ready, error: 'installer did not open · tap the icon again');
    }
  }

  /// The kept APK for [code], if its marker matches the manifest and the
  /// size is right. A file without a marker never passed verification.
  Future<File?> _verifiedFile(int code, String sha, int size) async {
    try {
      final dir = await _dir();
      final f = File('${dir.path}/$_filePrefix$code.apk');
      final m = File('${f.path}.sha256');
      if (!await f.exists() || !await m.exists()) return null;
      if ((await m.readAsString()).trim().toLowerCase() != sha.toLowerCase()) return null;
      if (size > 0 && await f.length() != size) return null;
      return f;
    } catch (_) {
      return null;
    }
  }

  Future<void> _deleteLeftovers({int? keepCode}) async {
    // Both the current folder and the temp dir older builds used.
    final dirs = <Directory>[];
    try {
      dirs.add(await _dir());
    } catch (_) {}
    try {
      dirs.add(await getTemporaryDirectory());
    } catch (_) {}
    for (final dir in dirs) {
      try {
        await for (final e in dir.list()) {
          final name = e.uri.pathSegments.isEmpty ? '' : e.uri.pathSegments.last;
          if (e is! File || !name.startsWith(_filePrefix)) continue;
          if (!name.endsWith('.apk') && !name.endsWith('.apk.sha256')) continue;
          final keep = keepCode != null &&
              dir.path.endsWith('/updates') &&
              (name == '$_filePrefix$keepCode.apk' ||
                  name == '$_filePrefix$keepCode.apk.sha256');
          if (keep) continue;
          await e.delete();
        }
      } catch (_) {}
    }
  }
}

class _DigestSink implements Sink<Digest> {
  Digest? value;
  @override
  void add(Digest data) => value = data;
  @override
  void close() {}
}
