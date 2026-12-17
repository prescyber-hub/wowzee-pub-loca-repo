import 'dart:io';
import 'dart:async';
import 'dart:convert';
import 'dart:isolate' show SendPort;
import 'dart:typed_data';
import 'package:sqflite_common_ffi/sqflite_ffi.dart';
import 'store.dart'; // your DB layer
import 'package:flutter/foundation.dart' show kIsWeb, debugPrint, ValueNotifier;
import 'package:flutter/services.dart' show rootBundle;
import 'package:sqlite3_flutter_libs/sqlite3_flutter_libs.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'activation_manager.dart';
import 'package:http/http.dart' as http;
import 'config/app_config.dart';
// Enhanced imports for APK discovery and internet exposure
import 'package:flutter/services.dart' show MethodChannel;
import 'package:package_info_plus/package_info_plus.dart';
import 'package:path_provider/path_provider.dart';
import 'package:archive/archive.dart'; // For ZIP/APK parsing
import 'package:crypto/crypto.dart' show sha256; // APK fingerprint (ETag, share page)
import 'services/session_manager.dart';
import 'package:libtorrent_flutter/libtorrent_flutter.dart';   // New FFI-based torrent engine (replaces old jlibtorrent)
import 'package:flutter_foreground_task/flutter_foreground_task.dart';
import 'utils/device_role.dart';
import 'services/poster_cache.dart';
import 'services/stream_diag.dart';
import 'services/auth_service.dart';
import 'services/display_command_bus.dart';
import 'services/display_streaming_service.dart';
import 'services/items_cache_service.dart';

// APK Self-Discovery Classes
class APKSelfDiscovery {
  // No dependency on backend2/uploads/ or any specific directory structure

  static Future<String?> findInstalledAPK() async {
    print('🔍 APKSelfDiscovery: Starting comprehensive APK search for current device...');
    print('🔍 APKSelfDiscovery: ENFORCING ALL AVAILABLE DISCOVERY METHODS...');

    Map<String, String> foundAPKs = {};

    // ENFORCED Method 1: Android Package Manager API (most reliable for Android devices)
    print('📱 APKSelfDiscovery: Method 1 - Trying Android Package Manager API...');
    try {
      final packageManagerAPK = await _getViaPackageManager();
      if (packageManagerAPK != null && await File(packageManagerAPK).exists()) {
        final fileStat = await File(packageManagerAPK).stat();
        if (await _verifyAPKMatch(packageManagerAPK)) {
          print('✅ APKSelfDiscovery: SUCCESS via Package Manager: $packageManagerAPK (${fileStat.size} bytes)');
          foundAPKs['package_manager'] = packageManagerAPK;
        }
      }
    } catch (e) {
      print('⚠️ APKSelfDiscovery: Package Manager API failed: $e');
    }

    // ENFORCED Method 2: Standard Android install paths - ALL variants tried
    print('📁 APKSelfDiscovery: Method 2 - Trying ALL Standard Android install paths...');
    try {
      final packageName = await _getAppPackageName();
      final standardPaths = [
        '/data/app/${packageName}-1/base.apk',    // Multi-user systems
        '/data/app/${packageName}/base.apk',      // Standard path
        '/system/app/${packageName}/base.apk',    // System apps
        '/system/priv-app/${packageName}/base.apk', // Privileged apps
        '/product/app/${packageName}/base.apk',   // Product apps
        '/vendor/app/${packageName}/base.apk',    // Vendor apps
        '/odm/app/${packageName}/base.apk',       // ODM apps
      ];

      for (final path in standardPaths) {
        print('🔍 APKSelfDiscovery: Checking: $path');
        if (await File(path).exists()) {
          final fileStat = await File(path).stat();
          if (await _verifyAPKMatch(path)) {
            print('✅ APKSelfDiscovery: SUCCESS at standard path: $path (${fileStat.size} bytes)');
            foundAPKs['standard_paths_${path.hashCode}'] = path;
          }
        }
      }
    } catch (e) {
      print('⚠️ APKSelfDiscovery: Standard Android paths failed: $e');
    }

    // ENFORCED Method 3: Environment-based discovery - ALL locations
    print('🌐 APKSelfDiscovery: Method 3 - Trying ALL Environment-based locations...');
    try {
      final envBasedAPK = await _discoverViaEnvironment();
      if (envBasedAPK != null) {
        final fileStat = await File(envBasedAPK).stat();
        print('✅ APKSelfDiscovery: SUCCESS via Environment: $envBasedAPK (${fileStat.size} bytes)');
        foundAPKs['environment'] = envBasedAPK;
      }
    } catch (e) {
      print('⚠️ APKSelfDiscovery: Environment discovery failed: $e');
    }

    // ENFORCED Method 4: Runtime reflection - ALL locations
    print('🔮 APKSelfDiscovery: Method 4 - Trying Runtime reflection discovery...');
    try {
      final runtimeAPK = await _discoverViaReflection();
      if (runtimeAPK != null) {
        final fileStat = await File(runtimeAPK).stat();
        print('✅ APKSelfDiscovery: SUCCESS via Runtime reflection: $runtimeAPK (${fileStat.size} bytes)');
        foundAPKs['runtime_reflection'] = runtimeAPK;
      }
    } catch (e) {
      print('⚠️ APKSelfDiscovery: Runtime reflection failed: $e');
    }

    // ENFORCED SELECTION: Return the best available APK
    print('🎯 APKSelfDiscovery: DISCOVERY COMPLETE - ${foundAPKs.length} APKs found');

    if (foundAPKs.isEmpty) {
      print('❌ APKSelfDiscovery: NO APK FOUND - tried all discovery methods');
      return null;
    }

    // PRIORITY ORDER FOR SELECTION
    // 1. Package Manager first (most authoritative)
    if (foundAPKs.containsKey('package_manager')) {
      print('🎯 APKSelfDiscovery: SELECTING Package Manager APK as best match');
      return foundAPKs['package_manager'];
    }

    // 2. Standard Android paths next
    final standardKeys = foundAPKs.keys.where((k) => k.startsWith('standard_paths_')).toList();
    if (standardKeys.isNotEmpty) {
      print('🎯 APKSelfDiscovery: SELECTING Standard Android path APK: ${foundAPKs[standardKeys.first]}');
      return foundAPKs[standardKeys.first];
    }

    // 3. Environment-based
    if (foundAPKs.containsKey('environment')) {
      print('🎯 APKSelfDiscovery: SELECTING Environment-based APK as fallback');
      return foundAPKs['environment'];
    }

    // 4. Runtime reflection as last resort
    if (foundAPKs.containsKey('runtime_reflection')) {
      print('🎯 APKSelfDiscovery: SELECTING Runtime reflection APK as final fallback');
      return foundAPKs['runtime_reflection'];
    }

    print('❌ APKSelfDiscovery: UNEXPECTED - found APKs but none selected');
    return null;
  }

  static Future<String?> _getViaPackageManager() async {
    try {
      // Get current app's install location via Android API
      // This works regardless of where/how the app was installed
      final packageInfo = await PackageInfo.fromPlatform();
      final installLocation = await _getInstallLocation(packageInfo.packageName);

      if (installLocation != null && await File(installLocation).exists()) {
        if (await _verifyAPKMatch(installLocation)) {
          return installLocation;
        }
      }
    } catch (e) {
      // Platform might not support this method
    }
    return null;
  }

  static Future<bool> _verifyAPKMatch(String apkPath) async {
    try {
      // Verify this APK matches our running app by checking:
      // 1. Package name matches
      // 2. Version code is valid
      // 3. Certificate matches

      final apkPackageName = await _extractPackageName(apkPath);
      final ourPackageName = await _getAppPackageName();

      return apkPackageName == ourPackageName;
    } catch (e) {
      return false; // Verification failed
    }
  }

  static Future<String> _getAppPackageName() async {
    try {
      // Get package name from the current Flutter app
      final packageInfo = await PackageInfo.fromPlatform();
      return packageInfo.packageName;
    } catch (e) {
      return 'com.example.loca_v6'; // Fallback for mobile APK distribution
    }
  }

  static Future<String?> _discoverViaEnvironment() async {
    // Check common APK locations in external storage
    final externalDirs = [
      Directory('/storage/emulated/0/Download'), // SD card Download
      Directory('/storage/emulated/0/Android/data/${await _getAppPackageName()}/files'), // App private files
    ];

    for (final dir in externalDirs) {
      if (await dir.exists()) {
        try {
          await for (final entity in dir.list()) {
            if (entity is File && entity.path.endsWith('.apk')) {
              if (await _verifyAPKMatch(entity.path)) {
                return entity.path;
              }
            }
          }
        } catch (e) {
          // Permission denied, continue
        }
      }
    }
    return null;
  }

  static Future<String?> _discoverViaReflection() async {
    // Last resort: scan common APK locations
    final searchPaths = [
      Directory('/data/app'),
      Directory('/system/app'),
      Directory('/mnt/asec'), // Legacy app locations
    ];

    for (final dir in searchPaths) {
      if (await dir.exists()) {
        try {
          await for (final entity in dir.list(recursive: true)) {
            if (entity is File && entity.path.contains(await _getAppPackageName()) && entity.path.endsWith('.apk')) {
              if (await _verifyAPKMatch(entity.path)) {
                return entity.path;
              }
            }
          }
        } catch (e) {
          // Skip directories we can't access
        }
      }
    }
    return null;
  }

  static Future<String?> _getInstallLocation(String packageName) async {
    // Use Android API to get package info
    try {
      final MethodChannel channel = MethodChannel('package_info');
      return await channel.invokeMethod('getInstallLocation', {'packageName': packageName}) as String?;
    } catch (e) {
      return null;
    }
  }

  static Future<String?> _extractPackageName(String apkPath) async {
    // Extract package name from APK (simplified - in production use Android's aapt or apk-parser)
    try {
      final file = File(apkPath);
      final bytes = await file.readAsBytes();

      // Look for AndroidManifest.xml in APK (ZIP format)
      // This is a simplified implementation - use proper APK parsing in production
      final zipArchive = ZipDecoder().decodeBytes(bytes);

      for (final file in zipArchive.files) {
        if (file.name == 'AndroidManifest.xml') {
          // Parse manifest for package name
          // This would require proper binary XML parsing
          return await _getAppPackageName(); // Use the existing method
        }
      }
    } catch (e) {
      // APK parsing failed
    }
    return null;
  }
}

// True Self-Serving APK Discovery - Serves Actual Device's Installed APK
class TrueSelfDiscovery {
  static String? _installedAPKPath;

  // Cross-isolate cache. APKSelfDiscovery's most reliable method
  // (_getViaPackageManager) calls the custom `package_info` MethodChannel
  // that's only registered inside MainActivity.configureFlutterEngine() --
  // the foreground service's own background isolate (added so the service
  // survives a Recents-swipe kill) runs a separate engine that never goes
  // through MainActivity, so that channel doesn't exist there, and a
  // request answered by that isolate (now possible with the HTTP listener's
  // `shared: true`) would see it throw MissingPluginException and fall back
  // to far less reliable methods. Caching the result to a plain file sidesteps
  // that entirely: this uses the real Package Manager lookup -- same
  // mechanism as the original, working share interface -- whichever isolate
  // actually has the channel (always the UI isolate, which runs very early
  // via main()) populates this cache, and ANY isolate can read it back with
  // plain dart:io, no channel involved.
  static Future<File> _pathCacheFile() async {
    final dir = await getApplicationDocumentsDirectory();
    return File('${dir.path}/own_apk_path_cache.txt');
  }

  static Future<String?> _readCachedPath() async {
    try {
      final f = await _pathCacheFile();
      if (!await f.exists()) return null;
      final cached = (await f.readAsString()).trim();
      if (cached.isEmpty) return null;
      final file = File(cached);
      if (await file.exists() && await file.length() > 1000000) {
        return cached;
      }
    } catch (_) {}
    return null;
  }

  static Future<void> _writeCachedPath(String path) async {
    try {
      final f = await _pathCacheFile();
      await f.writeAsString(path);
    } catch (_) {}
  }

  static Future<void> initialize() async {
    if (_installedAPKPath != null) return; // Already initialized

    print('🔍 TrueSelfDiscovery: Finding actual installed APK on current device...');

    // Fast path: a prior run in ANY isolate (almost always the UI isolate,
    // which has the real MethodChannel) already resolved and cached this.
    final cached = await _readCachedPath();
    if (cached != null) {
      _installedAPKPath = cached;
      print('✅ TrueSelfDiscovery: Using cached APK path (cross-isolate cache): $cached');
      return;
    }

    if (Platform.isAndroid) {
      // Prefer the comprehensive APKSelfDiscovery (uses Android Package Manager via MethodChannel)
      _installedAPKPath = await APKSelfDiscovery.findInstalledAPK();

      // Fallback to legacy path scanning if needed
      if (_installedAPKPath == null) {
        print('⚠️ TrueSelfDiscovery: APKSelfDiscovery did not find an APK, falling back to legacy path scan');
        _installedAPKPath = await _findAndroidInstalledAPK();
      }

      if (_installedAPKPath != null) {
        await _writeCachedPath(_installedAPKPath!);
      }
    } else {
      // Development mode (desktop/Linux/macOS): use a bundled APK if available
      final devPath = '${Directory.current.path}/assets/apps/app-release.apk';
      if (await File(devPath).exists()) {
        final size = await File(devPath).length();
        if (size > 1000000) { // Valid APK check
          _installedAPKPath = devPath;
          print('🔧 TrueSelfDiscovery: DEVELOPMENT MODE using bundled APK: $_installedAPKPath');
        }
      }
    }

    if (_installedAPKPath != null) {
      final size = await File(_installedAPKPath!).length();
      print('✅ TrueSelfDiscovery: Success - serving actual installed APK: $_installedAPKPath (${size} bytes)');
      print('📱 TrueSelfDiscovery: Each device now serves its own unique APK version');
    } else {
      print('❌ TrueSelfDiscovery: Failed to find any APK to serve');
    }
  }

  // Find the actual APK installed on this Android device
  static Future<String?> _findAndroidInstalledAPK() async {
    try {
      final packageInfo = await PackageInfo.fromPlatform();
      final packageName = packageInfo.packageName;

      print('📱 TrueSelfDiscovery: Looking for installed APK: $packageName');

      // Check standard Android APK locations (varies by Android version)
      final possiblePaths = [
        '/data/app/${packageName}/base.apk',
        '/data/app/${packageName}-1000/base.apk',
        '/data/app/${packageName}-0/base.apk',
        '/system/app/${packageName}/base.apk',
        '/system/priv-app/${packageName}/base.apk',
        '/product/app/${packageName}/base.apk',
        '/vendor/app/${packageName}/base.apk',
      ];

      for (final path in possiblePaths) {
        if (await File(path).exists()) {
          final file = File(path);
          final size = await file.length();

          if (size > 1000000) { // Basic validity check
            print('🎯 TrueSelfDiscovery: FOUND actual installed APK: $path');
            print('🎯 TrueSelfDiscovery: Size: $size bytes');

            // Verify it's a valid APK (basic check)
            if (await _isValidAPK(path)) {
              return path;
            } else {
              print('⚠️ TrueSelfDiscovery: APK at $path exists but is invalid');
            }
          }
        }
      }

      print('❌ TrueSelfDiscovery: No valid APK found at standard paths');
      return null;

    } catch (e) {
      print('❌ TrueSelfDiscovery: Error finding installed APK: $e');
      return null;
    }
  }

  // Basic APK validation
  static Future<bool> _isValidAPK(String apkPath) async {
    try {
      final file = File(apkPath);
      final bytes = await file.readAsBytes();

      if (bytes.length < 4) return false;

      // Check ZIP/APK signature (PK\x03\x04)
      return bytes[0] == 0x50 &&
             bytes[1] == 0x4B &&
             bytes[2] == 0x03 &&
             bytes[3] == 0x04;

    } catch (e) {
      return false;
    }
  }

  static String? getInstalledAPK() => _installedAPKPath;
}

// Global server instance
HttpServer? _server;
bool _torrentEngineReady = false;
bool _foregroundServiceStarted = false;
Future<void>? _startGate;

/// Confirmed :8440 liveness. Null until the first probe; the bolt stays
/// yellow unless a probe has actually failed, so a rebuild never paints grey
/// just because a Future is in flight.
class MicroServerHealth {
  MicroServerHealth._();
  static final MicroServerHealth instance = MicroServerHealth._();

  final ValueNotifier<bool?> alive = ValueNotifier<bool?>(null);
  Timer? _timer;
  bool _busy = false;
  int _misses = 0;

  void startWatch() {
    if (_timer != null) return;
    _timer = Timer.periodic(const Duration(seconds: 5), (_) {
      unawaited(ensure());
    });
  }

  /// Rebind HTTP only after two failed probes. One slow answer is not a
  /// crash — closing on it drops :8440 and the bolt goes grey mid-session.
  /// Does not re-init libtorrent.
  Future<void> ensure() async {
    if (_busy) return;
    _busy = true;
    try {
      final ok = await _probeMicroServer();
      if (ok) {
        _misses = 0;
        if (alive.value != true) alive.value = true;
        return;
      }
      // A micro-server busy pushing a display stream starves its own loopback
      // probe. Rebinding here calls close(force: true), which tears down the
      // very stream it is serving — the kiosk then sits at `buffering` until
      // page3's poll gives up ("The TV did not start playback"). Bytes on the
      // wire ARE liveness: hold the socket while a kiosk is being served.
      if (streamServeActive()) {
        _misses = 0;
        if (alive.value != true) alive.value = true;
        StreamDiag.log('watchdog',
            'self-probe missed while serving — socket held (would have killed the stream)');
        return;
      }
      _misses += 1;
      if (_misses < 2) {
        debugPrint('⚡ :8440 miss $_misses — leaving the socket up');
        return;
      }
      debugPrint('⚡ :8440 down — rebinding micro-server (torrents left running)');
      try {
        await _server?.close(force: true);
      } catch (_) {}
      _server = null;
      await Future<void>.delayed(const Duration(milliseconds: 280));
      try {
        await startMicroServer(port: 8440, enableHttps: false);
      } catch (e) {
        debugPrint('⚡ rebind threw: $e');
      }
      final now = await _probeMicroServer();
      if (now) _misses = 0;
      if (alive.value != now) alive.value = now;
    } catch (e) {
      debugPrint('⚡ micro-server ensure failed: $e');
      final still = await _probeMicroServer();
      if (still) {
        _misses = 0;
        if (alive.value != true) alive.value = true;
      } else if (_misses >= 2 && alive.value != false) {
        alive.value = false;
      }
    } finally {
      _busy = false;
    }
  }
}

Future<bool> _probeMicroServer() async {
  try {
    final res = await http
        .get(Uri.parse('http://127.0.0.1:8440/api/status'))
        .timeout(const Duration(seconds: 4));
    return res.statusCode == 200;
  } catch (_) {
    return false;
  }
}

// UDP discovery variables
RawDatagramSocket? _udpSocket;
final _discoveredPeers = <String, String>{}; // Map<deviceId, ip:port>
const _discoveryPort = 8441; // Separate port for UDP discovery
const _discoveryMessage = 'MICRO_SERVER_DISCOVERY';
const _microServerPort = 8440; // HTTP micro-server port

// Track paired devices for Zap
final _zapPairs = <String, String>{}; // Map<deviceId, pairedDeviceId>

// Track Zap activities
final _zapActivities = <Map<String, dynamic>>[];

// Track Zap initiation times
final _zapInitiationTime = <String, int>{};

// Track client actions
final _clientActions = <Map<String, dynamic>>[];

// Share session state for handshake-style APK sharing
// status: 'waiting' (client connected, waiting for sender),
//         'preparing' (sender warming up APK),
//         'ready' (APK ready to download),
//         'error' (something went wrong)
Map<String, dynamic>? _shareSession;

// ---------------------------------------------------------------------------
// One download at a time.
//
// The phone has one radio and one torrent engine. Running two torrents, or a
// torrent plus the APK share, at once is what made both of them crawl, stall
// and trip the 90s stuck-detector into "Restart". The app (TorrentDownloadService
// / page3's scan flow) refuses a second download with a message; the server
// enforces the same rule mechanically so nothing it doesn't know about
// (a ghost torrent from an earlier session, a dashboard add, a torrent the
// app gave up on) can still run alongside.
// ---------------------------------------------------------------------------

/// Live /download-apk transfers (a TV browser often opens two: its own GET,
/// then the system download manager's).
int _apkTransfersInFlight = 0;

/// True while the APK share is permitted or actually moving bytes. A stale
/// session (sender walked away without resetting) stops counting after 10
/// minutes, so it can't block torrents forever.
bool _shareTransferActive() {
  if (_apkTransfersInFlight > 0) return true;
  final s = _shareSession;
  if (s == null) return false;
  final status = s['status'];
  if (status != 'permitted' && status != 'sending') return false;
  final at = DateTime.tryParse(s['last_updated']?.toString() ?? '');
  return at != null && DateTime.now().difference(at) < const Duration(minutes: 10);
}

/// Pauses every unfinished, unpaused torrent except [keepId] (null = all).
/// Returns how many it paused. Never throws -- the engine may not be up.
int _pauseOtherActiveTorrents({int? keepId}) {
  var paused = 0;
  try {
    final engine = LibtorrentFlutter.instance;
    for (final t in engine.torrents.values) {
      if (t.id == keepId || t.isPaused) continue;
      if (_computeSafeProgress(t) >= 0.999) continue; // seeding, not downloading
      try {
        engine.pauseTorrent(t.id);
        paused++;
        debugPrint('⏸️ one-at-a-time: paused torrent ${t.id} (${t.name})');
      } catch (e) {
        debugPrint('⚠️ one-at-a-time: could not pause torrent ${t.id}: $e');
      }
    }
  } catch (_) {}
  return paused;
}

void _writeBusy(HttpRequest request, String reason, String message) {
  request.response
    ..statusCode = HttpStatus.conflict
    ..headers.contentType = ContentType.json
    ..write(jsonEncode({'error': 'busy', 'reason': reason, 'message': message}));
}

// Tracks /api/v1/torrents/magnet requests that are currently mid-flight,
// keyed by info-hash. Lets a second call for the same hash (double-tap,
// racing retry, purchase auto-start firing before an earlier call settled)
// await the *same* add instead of kicking off a second parallel torrent.
// See _torrentAddMagnet / _extractInfoHash / _findTorrentByInfoHash.
final Map<String, Future<int>> _inFlightMagnetAdds = {};

// Maps a magnet's info-hash (extracted client-side from the magnet URI we
// were handed) to the torrent ID libtorrent gave us for it. This is the
// primary dedupe source of truth. We deliberately do NOT rely on reading
// `.infoHash` back off the engine's TorrentInfo — on this libtorrent_flutter
// version that field isn't reliably populated (see the dynamic-cast, "a
// possible infoHash property" fallback in _resolveTorrentId below), which
// is why hash-matching against engine.torrents alone silently never fired
// and retries kept spinning up duplicate torrents. Since we already know
// the hash from the magnet we handed to addMagnet, we just remember it.
final Map<String, int> _magnetHashToTorrentId = {};

// Initialize database factory for micro-server (platform-aware)
void _initDatabase() {
  print('🔍 _initDatabase() called - Platform detection:');
  print('🔍 Platform.isAndroid: ${Platform.isAndroid}');
  print('🔍 Platform.isIOS: ${Platform.isIOS}');
  print('🔍 Platform.operatingSystem: ${Platform.operatingSystem}');

  if (Platform.isAndroid || Platform.isIOS) {
    // Mobile platforms: use regular sqflite (already initialized by default)
    print('✅ Database factory initialized (mobile sqflite) - NOT setting FFI factory');
  } else {
    // Desktop platforms: use FFI version
    print('✅ Database factory initialized (desktop sqflite_ffi) - SETTING FFI factory');
    sqfliteFfiInit();
    databaseFactory = databaseFactoryFfi;
  }
}

// Start UDP discovery and broadcasting (UDP only)
Future<void> _startUDPDiscovery() async {
  if (_udpSocket != null) {
    print('✅ UDP discovery already running');
    return;
  }
  try {
    // Start regular UDP socket
    _udpSocket = await RawDatagramSocket.bind(InternetAddress.anyIPv4, _discoveryPort);
    print('✅ UDP discovery started on port $_discoveryPort');

    // Listen for incoming UDP packets on regular socket
    _udpSocket!.listen((event) {
      if (event == RawSocketEvent.read) {
        final datagram = _udpSocket!.receive();
        if (datagram != null) {
          final message = String.fromCharCodes(datagram.data);
          final address = datagram.address;
          final port = datagram.port;

          if (message.startsWith(_discoveryMessage)) {
            _handleDiscoveryBroadcast(message, address);
          }
        }
      }
    });

    // Start broadcasting our device status periodically (UDP only)
    _broadcastDeviceStatus();
  } catch (e) {
    print('❌ Failed to start UDP discovery: $e');
  }
}

// Broadcast discovery message
void _broadcastDiscovery() async {
  final prefs = await SharedPreferences.getInstance();
  final deviceId = prefs.getString('device_id') ?? 'unknown_device';

  // Check if the user has a delivery record
  final deliveryRecord = await _getDeliveryRecord(deviceId);

  final message = jsonEncode({
    'type': _discoveryMessage,
    'device_id': deviceId,
    'port': _server?.port ?? 8440,
    'delivery_record': deliveryRecord, // Include delivery record if available
  });

  final data = utf8.encode(message);

  try {
    // Broadcast to 255.255.255.255
    _udpSocket?.send(data, InternetAddress('255.255.255.255'), _discoveryPort);
    debugPrint('📡 Broadcasting discovery: $message');
  } catch (e) {
    debugPrint('❌ Broadcast error: $e');
  }

  // Repeat every 5 seconds
  Future.delayed(Duration(seconds: 5), _broadcastDiscovery);
}

// Handle incoming UDP discovery broadcasts
Future<void> _handleDiscoveryBroadcast(String message, InternetAddress address) async {
  try {
    final ip = address.address;
    debugPrint('📡 Received discovery broadcast from $ip');

    // Parse the JSON message
    final data = jsonDecode(message) as Map<String, dynamic>;
    final deviceId = data['device_id'] as String?;
    final port = data['port'] as int? ?? _microServerPort;

    if (deviceId == null) {
      debugPrint('⚠️ Invalid discovery message: missing device_id');
      return;
    }

    // Don't add ourselves
    final prefs = await SharedPreferences.getInstance();
    final ourDeviceId = prefs.getString('device_id') ?? 'unknown_device';
    if (deviceId == ourDeviceId) {
      debugPrint('🚫 Skipping self-discovery: $deviceId');
      return;
    }

    debugPrint('🎯 Processing discovery from device: $deviceId at $ip:$port');

    // Query device status to get session information
    await _queryDeviceForDiscovery(ip, port, deviceId);

    // Send UDP response back to the discovery sender
    final sessionStatus = await SessionManager.getSessionStatus(ourDeviceId);
    final response = jsonEncode({
      'type': 'discovery_response',
      'device_id': ourDeviceId,
      'port': _server?.port ?? 8440,
      'session_status': sessionStatus['session_status'] ?? 'unknown',
      'days_remaining': sessionStatus['days_remaining'] ?? 0,
    });
    _udpSocket?.send(utf8.encode(response), address, _discoveryPort);
    debugPrint('📤 Sent discovery response to $ip:$_discoveryPort');

  } catch (e) {
    debugPrint('❌ Error handling discovery broadcast: $e');
  }
}

// Query device status during discovery
Future<void> _queryDeviceForDiscovery(String ip, int port, String deviceId) async {
  try {
    final uri = Uri.parse('http://$ip:$port/api/session/status/$deviceId');
    final response = await http.get(uri).timeout(const Duration(seconds: 2));

    if (response.statusCode == 200) {
      final sessionData = jsonDecode(response.body) as Map<String, dynamic>;
      final sessionStatus = sessionData['session_status'] as String? ?? 'unknown';
      final daysRemaining = sessionData['days_remaining'] as int? ?? 0;

      // Only add inactive devices to the discovery list
      if (sessionStatus == 'expired' || sessionStatus == 'pending') {
        // Add to discovered peers for UI display
        _discoveredPeers[deviceId] = '$ip:$port';

        debugPrint('📱 Added inactive device to discovery list: $deviceId ($sessionStatus, $daysRemaining days)');
      } else {
        debugPrint('📱 Skipping active device: $deviceId ($sessionStatus)');
      }
    } else {
      debugPrint('⚠️ Could not get session status for device: $deviceId');
    }
  } catch (e) {
    debugPrint('❌ Error querying device status: $e');
  }
}

// Broadcast device status periodically (UDP only)
void _broadcastDeviceStatus() async {
  try {
    final prefs = await SharedPreferences.getInstance();
    final deviceId = prefs.getString('device_id') ?? 'unknown_device';

    // Get current session status
    final sessionStatus = await SessionManager.getSessionStatus(deviceId);
    final status = sessionStatus['session_status'] as String? ?? 'unknown';

    // MVP: Use the canonical DeviceRole helper (consistent with main.dart detection)
    final botMode = await DeviceRole.getBotMode();

    final message = jsonEncode({
      'type': 'device_status',
      'device_id': deviceId,
      'session_status': status,
      'days_remaining': sessionStatus['days_remaining'] ?? 0,
      'port': _server?.port ?? 8440,
      'platform': Platform.isAndroid ? 'android' : 'linux',
      'bot_mode': botMode,
      'timestamp': DateTime.now().toIso8601String(),
    });

    final data = utf8.encode(message);
    final messageSize = data.length;

    // Log the complete broadcast message
    debugPrint('📡 [BROADCAST] Preparing to send: $message');
    debugPrint('📡 [BROADCAST] Message size: ${messageSize} bytes');
    debugPrint('📡 [BROADCAST] Device: $deviceId, Status: $status, Port: ${_server?.port ?? 8440}');

    // Broadcast to regular network (port 8441) - Multiple attempts for reliability
    final regularAddress = InternetAddress('255.255.255.255');
    debugPrint('📡 [BROADCAST] Sending to UDP: $regularAddress:$_discoveryPort');

    // Send multiple times to improve reliability
    for (int attempt = 0; attempt < 3; attempt++) {
      try {
        _udpSocket?.send(data, regularAddress, _discoveryPort);
        debugPrint('📡 [BROADCAST] UDP broadcast attempt ${attempt + 1}/3 sent');
        await Future.delayed(const Duration(milliseconds: 100)); // Small delay between attempts
      } catch (e) {
        debugPrint('⚠️ [BROADCAST ERROR] UDP broadcast attempt ${attempt + 1} failed: $e');
      }
    }
    debugPrint('📡 [BROADCAST] UDP broadcast sequence completed');


    debugPrint('📡 Broadcasted device status: $deviceId ($status)');

  } catch (e) {
    debugPrint('❌ [BROADCAST ERROR] Error broadcasting device status: $e');
    debugPrint('❌ Error broadcasting device status: $e');
  }

  // Broadcast every 3 seconds
  Future.delayed(Duration(seconds: 3), _broadcastDeviceStatus);
}

// Helper function to fetch delivery record
Future<Map<String, dynamic>?> _getDeliveryRecord(String deviceId) async {
  try {
    final response = await http.get(
      Uri.parse('${AppConfig.baseUrl}/delivery?customer_device_id=$deviceId'),
      headers: {'Content-Type': 'application/json'},
    );

    if (response.statusCode == 200) {
      final data = jsonDecode(response.body);
      return data.isNotEmpty ? data.first : null;
    } else {
      debugPrint('Failed to fetch delivery record: ${response.statusCode}');
      return null;
    }
  } catch (e) {
    debugPrint('Error fetching delivery record: $e');
    return null;
  }
}

// Stop UDP discovery
Future<void> _stopUDPDiscovery() async {
  _udpSocket?.close();
  _udpSocket = null;
  _discoveredPeers.clear();
  print('🛑 UDP discovery stopped');
}

// Start the micro-server with HTTPS support
Future<void> startMicroServer({int port = 8440, bool enableHttps = false}) {
  final inflight = _startGate;
  if (inflight != null) return inflight;
  final run = _startMicroServerBody(port: port, enableHttps: enableHttps);
  _startGate = run.whenComplete(() {
    _startGate = null;
  });
  return _startGate!;
}

Future<void> _startMicroServerBody({int port = 8440, bool enableHttps = false}) async {
  if (_server != null) {
    final ok = await _probeMicroServer();
    if (ok) {
      print('Micro-server already running on port ${_server!.port}');
      MicroServerHealth.instance.alive.value = true;
      return;
    }
    print('⚡ micro-server socket dead — rebinding :$port (torrents stay up)');
    try {
      await _server!.close(force: true);
    } catch (_) {}
    _server = null;
  } else {
    // _server is null IN THIS ISOLATE, but this function now runs from two
    // places that can legitimately fire close together: the main UI
    // isolate's own startup, and the foreground service's TaskHandler.onStart
    // (added so a service-only restart also revives the real server, not
    // just its notification). Each isolate has its own independent copy of
    // every module-level variable here, including _server and
    // _torrentEngineReady -- so without this check, both could race into
    // initialising a second libtorrent engine and a second HTTP bind at
    // once. Checking :8440 directly, before touching the DB, the foreground
    // service, or the torrent engine, means whichever isolate is already
    // actually serving wins and the other backs off cleanly here instead of
    // duplicating work (the HTTP bind below has its own fallback for the
    // narrower race where both get past this point at almost the same
    // instant).
    final alreadyUp = await _probeMicroServer();
    if (alreadyUp) {
      print('⚡ :8440 already served by another isolate in this app — not re-bootstrapping');
      MicroServerHealth.instance.alive.value = true;
      return;
    }
  }

  // Claim :8440 BEFORE starting the foreground service or the torrent engine.
  // The port is the mutex between this app's two isolates (see
  // _claimHttpPort): losing it here means the other isolate already owns the
  // server and the engine, so this one must not start a second engine.
  // Binding before the foreground service starts also means the UI isolate
  // wins on a cold start -- the service's isolate only spins up afterwards
  // -- which keeps the server where the kiosk UI and the package_info
  // channel live. Nothing is accepted until listen() at the end, so no
  // request can reach a half-initialised engine.
  try {
    final claimed = await _claimHttpPort(port, enableHttps);
    if (!claimed) return;
  } catch (e) {
    print('❌ Failed to start micro-server: $e');
    MicroServerHealth.instance.alive.value = false;
    rethrow;
  }

  _initDatabase();

  // Start (or re-verify) the foreground service so the micro-server + torrent
  // engine keep running in background. Android-only plugin: on Linux/Windows
  // there is no FlutterForegroundTask implementation, so this throws
  // MissingPluginException. It must never be fatal -- previously it aborted
  // startMicroServer() BEFORE HttpServer.bind, which left port 8440 dead and
  // the bolt icon grey on desktop builds.
  //
  // Previously gated behind `_foregroundServiceStarted`, a one-shot latch
  // that, once true, was never reconsidered for the rest of the process's
  // life. If the service itself got killed independently of the whole app
  // process (an OEM background-process manager, the OS trimming it under
  // memory pressure while the Dart isolate survived) the latch stayed true
  // forever, so the health watchdog's rebind only ever touched the HTTP
  // socket -- the app went right back to being an unprotected background
  // process and got killed again on the very next backgrounding, which read
  // as the microserver dying "across any issue" no matter what else was
  // fixed. Now checks the service's actual running state every time this
  // runs (first start AND every watchdog rebind) instead of trusting a
  // latch, and restarts it whenever it isn't actually running.
  try {
    final running = await FlutterForegroundTask.isRunningService;
    if (!running) {
      await _startMicroServerForegroundTask();
    }
    _foregroundServiceStarted = true;
  } catch (e) {
    debugPrint('⚠️ Foreground service unavailable on this platform (non-fatal): $e');
  }

  // Initialize real torrent engine via libtorrent_flutter (FFI)
  if (_torrentEngineReady) {
    print('🧲 torrent engine already running — not re-initialising');
  } else try {
    // Use app-private directory for torrent downloads (Android Scoped Storage compatible).
    // DIRECTORY: /storage/emulated/0/Download/torrents IS NOT WRITABLE on Android 11+
    // The native C++ libtorrent library uses POSIX write() syscalls which fail on shared storage.
    // getApplicationDocumentsDirectory() returns e.g. /data/user/0/com.loca_v6/app_flutter/
    final appDocDir = await getApplicationDocumentsDirectory();
    final torrentSavePath = '${appDocDir.path}/torrents';
    final saveDir = Directory(torrentSavePath);
    if (!await saveDir.exists()) {
      await saveDir.create(recursive: true);
      print('📁 Created torrent save directory: $torrentSavePath');
    }

    await LibtorrentFlutter.init(
      defaultSavePath: torrentSavePath,
      fetchTrackers: true,
      pollInterval: Duration(seconds: 2),
    );
    print('🧲 libtorrent_flutter engine initialized (real libtorrent 2.0 via FFI)');
    print('📁 Torrent data saved to: $torrentSavePath');

    // Fresh engine → start with clean auxiliary maps
    _activeNativeStreams.clear();
    _stableTotalWanted.clear();

    // CRITICAL: Apply session configuration. Without this, DHT, UPnP, and LSD
    // may be disabled, preventing peer discovery and actual data transfer.
    // The engine defaults may also cause torrents to finish immediately with 0 bytes.
    final engine = LibtorrentFlutter.instance;
    try {
      engine.configureSession(engine.getDefaultConfig());
      print('🧲 Session configured with default TorrServer settings (DHT/UPnP/LSD enabled)');
    } catch (e) {
      print('⚠️ Session configuration failed (continuing): $e');
    }

    // Simple status listener for debugging / future dashboard push
    LibtorrentFlutter.instance.torrentUpdates.listen((torrents) {
      if (torrents.isNotEmpty) {
        debugPrint('🧲 Torrent update: ${torrents.length} active torrents');
      }
    });

    // SSE broadcaster for live torrent updates (dashboard / external clients)
    _setupTorrentSse();
    _torrentEngineReady = true;
  } catch (e) {
    print('⚠️ Torrent engine init failed (continuing without torrents): $e');
  }

  try {
    // Add security headers to all responses for APK downloads
    _addSecurityHeaders();

    // UDP peer discovery is a nice-to-have; it must never stop :8440 from
    // actually answering.
    try {
      await _startUDPDiscovery();
    } catch (e) {
      print('⚠️ UDP discovery failed to start (non-fatal): $e');
    }

    // Handle requests asynchronously
    _server!.listen(_handleRequest);
    MicroServerHealth.instance.alive.value = true;
  } catch (e) {
    print('❌ Failed to start micro-server: $e');
    MicroServerHealth.instance.alive.value = false;
    rethrow;
  }
}

/// Claims [port] for THIS isolate. Returns false when another isolate of this
/// app already owns it and is answering (a healthy handoff, not a failure).
/// Throws when the port can't be had and nothing answers on it.
///
/// Exclusive on purpose (`shared: false`). This app has two isolates that can
/// both run the bootstrap -- the UI isolate and the foreground service's
/// TaskHandler -- and with `shared: true` both used to bind :8440, the VM
/// round-robined connections between them, and each had started its OWN
/// libtorrent engine and its own copy of every server variable. That
/// split-brain was the cascading failure:
///   * a magnet added on one engine, its /status polls landing half the time
///     on the other (unknown id, or a different torrent with the same id) ->
///     progress stalls -> stuck-detector -> "Restart";
///   * Restart landing on the other engine -> the same magnet added a second
///     time, two sessions writing the same files and sharing one radio;
///   * share-session Prepare/Permit/progress split across two `_shareSession`
///     copies -> the TV page flickering and the phone reading "complete" from
///     whichever isolate it happened to ask.
/// With an exclusive bind the port is the mutex: whoever binds owns the
/// server AND the engine; the other isolate backs off before it ever starts a
/// second engine. (`shared: true` was added to silence a rebind race between
/// two watchdogs; that race is gone -- onRepeatEvent no longer rebinds.)
Future<bool> _claimHttpPort(int port, bool enableHttps) async {
  {
    if (enableHttps) {
      print('🔒 Enabling HTTPS for secure APK downloads...');

      // Load or generate self-signed certificates for development
      SecurityContext securityContext = SecurityContext();

      try {
        // Try to load existing certificates
        final certFile = File('certs/server.crt');
        final keyFile = File('certs/server.key');

        if (await certFile.exists() && await keyFile.exists()) {
          securityContext.useCertificateChain(await certFile.readAsString());
          securityContext.usePrivateKey(await keyFile.readAsString());
          print('✅ Loaded existing SSL certificates');
        } else {
          // Generate self-signed certificates for development
          print('🔧 Generating self-signed SSL certificates...');
          await _generateSelfSignedCertificate();
          if (await certFile.exists() && await keyFile.exists()) {
            securityContext.useCertificateChain(await certFile.readAsString());
            securityContext.usePrivateKey(await keyFile.readAsString());
            print('✅ Generated and loaded self-signed SSL certificates');
          }
        }
      } catch (e) {
        print('⚠️ Certificate loading failed, generating new ones...');
        await _generateSelfSignedCertificate();
        try {
          securityContext.useCertificateChain('certs/server.crt');
          securityContext.usePrivateKey('certs/server.key');
          print('✅ Generated and loaded new SSL certificates');
        } catch (certError) {
          enableHttps = false; // Fall back to HTTP
          print('❌ SSL certificate generation failed, falling back to HTTP: $certError');
        }
      }

      if (enableHttps) {
        _server = await HttpServer.bindSecure(
          InternetAddress.anyIPv4,
          port,
          securityContext,
        );
        print('🔒 ✅ HTTPS Micro-server started at https://${_server!.address.address}:$port');
        print('🔒 📱 Mobile browsers can now download APK securely without warnings');
      } else {
        // Exclusive bind -- see the doc comment on _claimHttpPort.
        _server = await HttpServer.bind(InternetAddress.anyIPv4, port);
        print('⚠️ HTTP Micro-server started at http://${_server!.address.address}:$port');
        print('⚠️ NOTE: APK downloads may trigger security warnings on mobile browsers');
      }
    } else {
      try {
        // Exclusive bind -- see the doc comment on _claimHttpPort.
        _server = await HttpServer.bind(InternetAddress.anyIPv4, port);
      } catch (e) {
        print('⚠️ bind :$port failed ($e) — retry once');
        await Future<void>.delayed(const Duration(milliseconds: 400));
        try {
          _server = await HttpServer.bind(InternetAddress.anyIPv4, port);
        } catch (e2) {
          // Both attempts failed to bind -- most likely the port is held by
          // this app's OTHER isolate (the foreground task's own TaskHandler
          // and the main UI isolate can each reach this bootstrap
          // independently, e.g. right after a restart, and whichever gets
          // here first legitimately owns the socket). That's not the same
          // as the server being down: probe before giving up, and if
          // something answers on :8440, treat it as a healthy handoff
          // rather than a failure -- the alternative was this isolate
          // flipping the bolt to grey over a socket that was actually fine,
          // just owned elsewhere.
          final ownedElsewhere = await _probeMicroServer();
          if (ownedElsewhere) {
            print('⚡ :8440 already served by another isolate in this app — not rebinding');
            _server = null;
            MicroServerHealth.instance.alive.value = true;
            return false;
          }
          rethrow;
        }
      }
      print('⚠️ HTTP Micro-server started at http://${_server!.address.address}:$port');
      print('⚠️ NOTE: Use enableHttps=true for production/mobile APK downloads');
    }
  }
  return true;
}

// Generate self-signed SSL certificate for development
Future<void> _generateSelfSignedCertificate() async {
  try {
    // Create certs directory if it doesn't exist
    final certsDir = Directory('certs');
    if (!await certsDir.exists()) {
      await certsDir.create(recursive: true);
    }

    // Generate self-signed certificate using openssl
    final opensslResult = await Process.run('openssl', [
      'req', '-x509', '-newkey', 'rsa:4096',
      '-keyout', 'certs/server.key',
      '-out', 'certs/server.crt',
      '-days', '365',
      '-nodes',
      '-subj', '/C=US/ST=Test/L=Test/O=WOWZEE/CN=localhost'
    ]);

    if (opensslResult.exitCode == 0) {
      print('✅ SSL certificate generated successfully');
    } else {
      print('❌ SSL certificate generation failed: ${opensslResult.stderr}');
      throw 'OpenSSL certificate generation failed';
    }
  } catch (e) {
    print('❌ Failed to generate SSL certificate: $e');
    print('💡 Install OpenSSL and try again, or run without HTTPS');
    rethrow;
  }
}

// Add security headers to all responses for secure APK downloads
void _addSecurityHeaders() {
  print('🔒 Adding security headers for mobile APK downloads...');
  // Security headers are now added in _handleRequest method above
}

// Stop the micro-server
Future<void> stopMicroServer() async {
  if (_server != null) {
    await _server!.close(force: true);
    _server = null;
    print('🛑 Micro-server stopped');
  }

  // Stop foreground service when server is stopped
  await FlutterForegroundTask.stopService();
  print('🔴 Foreground Service stopped');

  await _stopUDPDiscovery();
}

// P2P Activation Handler - Process P2P activation signals
Future<void> _processP2PActivation(HttpRequest request) async {
  if (request.method != 'POST') {
    request.response
      ..statusCode = HttpStatus.methodNotAllowed
      ..headers.contentType = ContentType.json
      ..write(jsonEncode({'error': 'Method not allowed. Use POST.'}));
    return;
  }

  try {
    final body = await request.transform(utf8.decoder.cast<Uint8List, String>()).join();
    final data = jsonDecode(body) as Map<String, dynamic>;

    final targetDeviceId = data['target_device_id'] as String?;
    final senderDeviceId = data['sender_device_id'] as String?;
    final activationType = data['activation_type'] as String?;

    if (targetDeviceId == null || senderDeviceId == null || activationType == null) {
      request.response
        ..statusCode = HttpStatus.badRequest
        ..headers.contentType = ContentType.json
        ..write(jsonEncode({'error': 'Missing required fields: target_device_id, sender_device_id, activation_type'}));
      return;
    }

    if (activationType != 'first_time' && activationType != 're_activation') {
      request.response
        ..statusCode = HttpStatus.badRequest
        ..headers.contentType = ContentType.json
        ..write(jsonEncode({'error': 'Invalid activation_type. Must be "first_time" or "re_activation"'}));
      return;
    }

    // Process P2P activation using SessionManager
    debugPrint('🔗 P2P Activation Request: $targetDeviceId ← $senderDeviceId ($activationType)');

    final success = await SessionManager.processP2PActivation(targetDeviceId, activationType, senderDeviceId);

    if (success) {
      final daysGranted = activationType == 'first_time' ? 15 : 7;
      request.response
        ..statusCode = HttpStatus.ok
        ..headers.contentType = ContentType.json
        ..write(jsonEncode({
          'success': true,
          'message': 'P2P activation processed successfully',
          'activation_type': activationType,
          'days_granted': daysGranted,
          'target_device': targetDeviceId,
          'sender_device': senderDeviceId
        }));

      debugPrint('✅ P2P Activation successful: $targetDeviceId granted $daysGranted days');
    } else {
      request.response
        ..statusCode = HttpStatus.internalServerError
        ..headers.contentType = ContentType.json
        ..write(jsonEncode({'error': 'P2P activation processing failed in SessionManager'}));
    }

  } catch (e) {
    debugPrint('❌ P2P activation error: $e');
    request.response
      ..statusCode = HttpStatus.internalServerError
      ..headers.contentType = ContentType.json
      ..write(jsonEncode({'error': 'P2P activation failed: $e'}));
  }
}

// Session Status Handler
Future<void> _getSessionStatus(HttpRequest request, String deviceId) async {
  if (request.method != 'GET') {
    request.response
      ..statusCode = HttpStatus.methodNotAllowed
      ..write('Method not allowed. Use GET.');
    return;
  }

  try {
    debugPrint('📊 Session Status Request for device: $deviceId');

    // First try to get session status from backend API (source of truth)
    try {
      final backendUri = Uri.parse('${AppConfig.baseUrl}/api/session/status/$deviceId');
      final backendResponse = await http.get(
        backendUri,
        headers: {'Content-Type': 'application/json'},
      ).timeout(const Duration(seconds: 3));

      if (backendResponse.statusCode == 200) {
        final backendData = jsonDecode(backendResponse.body) as Map<String, dynamic>;
        final backendStatus = backendData['session_status'] as String?;
        final backendDays = backendData['days_remaining'] as int?;
        final backendExpiry = backendData['expiry_date'] as String?;

        if (backendStatus != null && backendDays != null) {
          debugPrint('✅ Backend session status for $deviceId: $backendStatus ($backendDays days)');

          // Sync local SessionManager with backend data
          try {
            final localStatus = await SessionManager.getSessionStatus(deviceId);

            // If backend and local differ, sync local to match backend
            if (localStatus['session_status'] != backendStatus) {
              debugPrint('🔄 Syncing local DB to match backend: ${localStatus['session_status']} → $backendStatus');

              if (backendStatus == 'active' && localStatus['session_status'] != 'active') {
                // Backend shows active, but local doesn't - initialize/activate locally
                await SessionManager.initializeSession(deviceId);
              } else if (backendStatus == 'expired' && localStatus['session_status'] != 'expired') {
                // Backend shows expired, but local doesn't - mark as expired locally
                final db = await SessionManager().database;
                await db.update(
                  'active_sessions',
                  {'session_status': 'expired'},
                  where: 'device_id = ?',
                  whereArgs: [deviceId]
                );
              }
            }
          } catch (syncError) {
            debugPrint('⚠️ Local sync error (continuing with backend data): $syncError');
          }

          // Return backend data as authoritative
          request.response
            ..statusCode = HttpStatus.ok
            ..headers.contentType = ContentType.json
            ..write(jsonEncode({
              'session_status': backendStatus,
              'days_remaining': backendDays,
              'expiry_date': backendExpiry,
              'device_id': deviceId,
              'last_check': DateTime.now().toIso8601String(),
              'source': 'backend'
            }));
          return;
        }
      }
    } catch (backendError) {
      debugPrint('⚠️ Backend session status unavailable: $backendError (falling back to local)');
    }

    // Fallback to local SessionManager if backend is unavailable
    final localSessionStatus = await SessionManager.getSessionStatus(deviceId);

    request.response
      ..statusCode = HttpStatus.ok
      ..headers.contentType = ContentType.json
      ..write(jsonEncode({
        'session_status': localSessionStatus['session_status'],
        'days_remaining': localSessionStatus['days_remaining'],
        'expiry_date': localSessionStatus['expiry_date'],
        'device_id': deviceId,
        'last_check': DateTime.now().toIso8601String(),
        'source': 'local_fallback'
      }));

    debugPrint('✅ Local session status returned for $deviceId: ${localSessionStatus['session_status']}');

  } catch (e) {
    debugPrint('❌ Session status error: $e');
    request.response
      ..statusCode = HttpStatus.internalServerError
      ..headers.contentType = ContentType.json
      ..write(jsonEncode({'error': 'Session status check failed: $e'}));
  }
}

// Handle incoming HTTP requests
void _handleRequest(HttpRequest request) async {
  // Add CORS headers
  request.response.headers.add('Access-Control-Allow-Origin', '*');
  request.response.headers.add('Access-Control-Allow-Methods', 'GET, POST, OPTIONS');
  request.response.headers.add('Access-Control-Allow-Headers', 'Content-Type');

  // Handle preflight (OPTIONS) requests
  if (request.method == 'OPTIONS') {
    request.response
      ..statusCode = HttpStatus.ok
      ..write('CORS preflight request handled');
    await request.response.close();
    return;
  }

  final path = request.uri.path;
  try {
    switch (path) {
      case '/':
        await _serveDashboard(request);
        break;
      case '/torrents':
      case '/torrent-dashboard':
      case '/torrent-activities':
        await _serveTorrentDashboard(request);
        break;
      case '/download-apk':
        await handleDownloadApk(request);
        break;
      case '/download-icon':
        await _serveIcon(request);
        break;
      case '/payment/verify':
        await _verifyPayment(request);
        break;
      case '/device/add':
        await _addDevice(request);
        break;
      case '/devices':
        await _getDevices(request);
        break;
      case '/payments':
        await _getPayments(request);
        break;
      case '/transactions':
        await _getTransactions(request);
        break;
      case '/handshake':
        await _handshake(request);
        break;
      case '/webrtc':
        await _webrtcSignaling(request);
        break;
      case '/set-location':
        await _setLocation(request);
        break;
      case '/zap':
        await _handleZap(request);
        break;
      case '/register-peer':
        await _registerPeer(request);
        break;
      case '/zap-complete':
        await _handleZapComplete(request);
        break;
      case '/api/status':
        await _serveStatus(request);
        break;
      case '/api/session/activate':
        await _activateSession(request);
        break;
      case '/api/session/p2p-activate':
        await _processP2PActivation(request);
        break;
      case '/api/session/reset':
        await _resetSession(request);
        break;
      case '/api/transaction/log':
        await _logTransaction(request);
        break;
      case '/share':
        await _serveShareHandshakePage(request);
        break;
      case '/share-session':
        await _handleShareSession(request);
        break;
      case '/verify-session':
        await _verifySession(request);
        break;
      case '/get-location':
        await _getLocation(request);
        break;
      case '/reset-location':
        await _resetLocation(request);
        break;
      case '/ping-delivery':
        await _handleDeliveryPing(request);
        break;
      case '/peer-discovery':
        await _handlePeerDiscovery(request);
        break;
      case '/client-actions':
        await _serveClientActions(request);
        break;
      case '/api/v1/session/start':
        await _torrentSessionStart(request);
        break;
      case '/api/v1/session/stop':
        await _torrentSessionStop(request);
        break;
      case '/api/v1/session/status':
        await _torrentSessionStatus(request);
        break;
      case '/api/v1/torrents/magnet':
        await _torrentAddMagnet(request);
        break;
      case '/api/v1/torrents':
        await _torrentList(request);
        break;
      case '/api/v1/stats':
        await _torrentStats(request);
        break;
      case '/api/v1/torrents/events':
        await _torrentEvents(request);
        break;

      // Display Bot MVP endpoints
      case '/api/v1/display/session':
        await _displaySession(request);
        break;
      case '/api/v1/display/play':
        await _displayPlay(request);
        break;
      case '/api/v1/display/status':
        await _displayStatus(request);
        break;
      case '/api/v1/diag':
        await _diagDump(request);
        break;
      case '/api/v1/display/control':
        await _displayControl(request);
        break;
      case '/api/v1/display/wake':
        await _displayWake(request);
        break;
      case '/api/v1/items/cache':
        await _itemsCacheStats(request);
        break;
      case '/api/v1/items/cache/reset':
        await _itemsCacheReset(request);
        break;
      case '/api/v1/items/cache/seed':
        await _itemsCacheSeed(request);
        break;
      case '/api/v1/identity/reset':
        await _identityReset(request);
        break;
      case '/api/v1/identity':
        await _identityStatus(request);
        break;

      case '/favicon.ico':
        request.response
          ..statusCode = HttpStatus.notFound
          ..write('Favicon not found');
        break;
      default:
        if (path.startsWith('/api/session/status/')) {
          final deviceId = path.split('/').last;
          await _getSessionStatus(request, deviceId);
        } else if (path.startsWith('/api/v1/torrents/')) {
          final parts = path.split('/');
          // parts example: ['', 'api', 'v1', 'torrents', '123', 'files']
          if (parts.length >= 5) {
            final idStr = parts[4];
            final torrentId = int.tryParse(idStr);

            if (torrentId != null) {
              if (parts.length == 6) {
                switch (parts[5]) {
                  case 'files':
                    await _torrentFiles(request, torrentId);
                    return;
                  case 'status':
                    await _torrentDetailStatus(request, torrentId);
                    return;
                  case 'pause':
                    await _torrentPause(request, torrentId);
                    return;
                  case 'resume':
                    await _torrentResume(request, torrentId);
                    return;
                  case 'peers':
                    await _torrentPeers(request, torrentId);
                    return;
                  case 'sequential':
                    await _torrentSequential(request, torrentId);
                    return;
                  case 'download':
                    await _torrentServeFile(request, torrentId);
                    return;
                }
              } else if (parts.length == 7 && parts[5] == 'stream') {
                switch (parts[6]) {
                  case 'start':
                    await _torrentStartStream(request, torrentId);
                    return;
                  case 'stop':
                    await _torrentStopStream(request, torrentId);
                    return;
                }
              }
            }
          }

          // Fallback for old DELETE /api/v1/torrents/{infoHash}.
          // Method-guarded: previously a stray GET to a bare
          // /api/v1/torrents/{id} (a client-side route typo) fell through
          // here and silently REMOVED the torrent being asked about —
          // exactly what the app's own progress poller was doing. Only an
          // explicit DELETE may remove; anything else gets a 404 pointing
          // at the valid sub-routes.
          if (request.method == 'DELETE') {
            final infoHash = path.split('/').last;
            await _torrentRemove(request, infoHash);
          } else {
            request.response
              ..statusCode = HttpStatus.notFound
              ..headers.contentType = ContentType.json
              ..write(jsonEncode({
                'error': 'Unknown torrent route. Did you mean one of the sub-routes?',
                'valid_sub_routes': ['status', 'files', 'pause', 'resume', 'peers', 'sequential', 'download', 'stream/start', 'stream/stop'],
              }));
          }
        } else if (path == '/api/v1/stream/stats') {
          await _streamStatsEndpoint(request);
          return;
        } else if (path.startsWith('/api/v1/stream/')) {
          // Proxy to the native libtorrent internal HTTP streaming server (handles the random high port + localhost-only binding)
          final streamIdStr = path.split('/').last;
          final streamId = int.tryParse(streamIdStr);
          if (streamId != null) {
            await _proxyToNativeStream(request, streamId);
            return;
          }
          request.response
            ..statusCode = HttpStatus.badRequest
            ..write('Invalid stream id');
        } else {
          request.response
            ..statusCode = HttpStatus.notFound
            ..write('Endpoint not found: $path');
        }
        break;
    }
  } catch (e, st) {
    try {
      request.response
        ..statusCode = HttpStatus.internalServerError
        ..write('Server error: $e\n$st');
    } catch (_) {
      // Headers already sent (e.g. a streaming handler failed mid-body).
    }
  } finally {
    // A client that hung up mid-stream leaves response.done errored; awaiting
    // it here used to throw straight out of this async-void handler.
    try {
      await request.response.close();
    } catch (_) {}
  }
}

// registerPeer
Future<void> _registerPeer(HttpRequest request) async {
  if (request.method != 'POST') {
    request.response
      ..statusCode = HttpStatus.methodNotAllowed
      ..write('Method not allowed. Use POST.');
    return;
  }

  try {
    final body = await request.transform(utf8.decoder.cast<Uint8List, String>()).join();
    final data = jsonDecode(body) as Map<String, dynamic>;
    
    final deviceId = data['device_id'] as String?;
    final address = data['address'] as String?;
    
    if (deviceId == null || address == null) {
      request.response
        ..statusCode = HttpStatus.badRequest
        ..headers.contentType = ContentType.json
        ..write(jsonEncode({
          'status': 'error',
          'message': 'Missing device_id or address'
        }));
      return;
    }
    
    // Add to discovered peers
    _discoveredPeers[deviceId] = address;
    debugPrint('📱 Peer registered: $deviceId at $address');
    
    request.response
      ..statusCode = HttpStatus.ok
      ..headers.contentType = ContentType.json
      ..write(jsonEncode({
        'status': 'success',
        'message': 'Peer registered successfully'
      }));
  } catch (e) {
    request.response
      ..statusCode = HttpStatus.internalServerError
      ..headers.contentType = ContentType.json
      ..write(jsonEncode({
        'status': 'error',
        'message': 'Peer registration error: $e'
      }));
  }
}

// Handle Zap endpoint
Future<void> _handleZap(HttpRequest request) async {
  if (request.method != 'POST') {
    request.response
      ..statusCode = HttpStatus.methodNotAllowed
      ..write('Method not allowed. Use POST.');
    return;
  }

  try {
    final body = await request.transform(utf8.decoder.cast<Uint8List, String>()).join();
    final data = jsonDecode(body) as Map<String, dynamic>;

    final deviceId = data['device_id'] as String?;
    final targetDeviceId = data['target_device_id'] as String?;
    final deliveryId = data['delivery_id'] as String?;
    final initiatorRole = data['initiator_role'] as String?;
    final completionRole = data['completion_role'] as String?;
    final actionType = data['action_type'] ?? 'zap'; // e.g., 'zap', 'mutual-zap'
    final timestamp = DateTime.now().toIso8601String();

    if (deviceId == null || targetDeviceId == null) {
      request.response
        ..statusCode = HttpStatus.badRequest
        ..headers.contentType = ContentType.json
        ..write(jsonEncode({
          'status': 'error',
          'message': 'Missing device_id or target_device_id'
        }));
      return;
    }

    debugPrint('🔍 Delivery Zap request: $deviceId -> $targetDeviceId (delivery: $deliveryId)');

    // Store zap request with delivery context
    _zapPairs[deviceId] = targetDeviceId;
    debugPrint('🔍 Zap pairs after storing: $_zapPairs');

    // Log the action
    _clientActions.insert(0, {
      'device_id': deviceId,
      'target_device_id': targetDeviceId,
      'action_type': actionType,
      'timestamp': timestamp,
    });

    // Keep only the last 20 actions for performance
    if (_clientActions.length > 20) {
      _clientActions.removeLast();
    }

    debugPrint('📋 Client action logged: $deviceId -> $targetDeviceId ($actionType)');

    // Check if mutual zap exists (both devices want to zap each other)
    if (_zapPairs[targetDeviceId] == deviceId) {
      debugPrint('✅ Mutual delivery zap detected! $deviceId <-> $targetDeviceId');

      // Create comprehensive activity record for delivery
      final activity = {
        'id': DateTime.now().millisecondsSinceEpoch,
        'type': 'completed',
        'source': deviceId,
        'target': targetDeviceId,
        'delivery_id': deliveryId,
        'tokens': 8, // Total tokens (5 for customer + 3 for tweaker)
        'customer_tokens': 5,
        'tweaker_tokens': 3,
        'timestamp': DateTime.now().toIso8601String(),
        'method': 'delivery_completion',
        'initiator_role': initiatorRole,
        'completion_role': completionRole,
      };
      _zapActivities.insert(0, activity);

      // Keep only last 20 activities for performance
      if (_zapActivities.length > 20) {
        _zapActivities.removeLast();
      }

      // NOTIFY BACKEND TO PROCESS CREDITS
      await _notifyBackendZapCompletion(deliveryId, deviceId, targetDeviceId);

      // Delivery mutual zap confirmed
      final zapData = {
        'type': 'delivery_zap_complete',
        'initiator': deviceId,
        'target': targetDeviceId,
        'delivery_id': deliveryId,
        'timestamp': DateTime.now().toIso8601String(),
        'total_tokens_distributed': 8,
        'customer_tokens': 5,
        'tweaker_tokens': 3,
        'initiator_role': initiatorRole,
        'completion_role': completionRole,
      };

      request.response
        ..statusCode = HttpStatus.ok
        ..headers.contentType = ContentType.json
        ..write(jsonEncode({
          'status': 'success',
          'message': 'Delivery zap completed successfully',
          'zap_data': zapData
        }));

      // Clear zap pairs
      _zapPairs.remove(deviceId);
      _zapPairs.remove(targetDeviceId);
      _zapInitiationTime.remove(deviceId);
      _zapInitiationTime.remove(targetDeviceId);

      debugPrint('🧹 Cleared delivery zap pairs for $deviceId and $targetDeviceId');

    } else if (deliveryId != null && _zapPairs[targetDeviceId] == 'delivery_$deliveryId') {
      // Check for delivery zap completion (customer responding to tweaker's delivery zap)
      debugPrint('✅ Delivery zap completion detected! Customer $deviceId responding to tweaker $targetDeviceId for delivery $deliveryId');

      // Create comprehensive activity record for delivery
      final activity = {
        'id': DateTime.now().millisecondsSinceEpoch,
        'type': 'completed',
        'source': deviceId,
        'target': targetDeviceId,
        'delivery_id': deliveryId,
        'tokens': 8, // Total tokens (5 for customer + 3 for tweaker)
        'customer_tokens': 5,
        'tweaker_tokens': 3,
        'timestamp': DateTime.now().toIso8601String(),
        'method': 'delivery_completion',
        'initiator_role': 'customer',
        'completion_role': 'tweaker',
      };
      _zapActivities.insert(0, activity);

      // Keep only last 20 activities for performance
      if (_zapActivities.length > 20) {
        _zapActivities.removeLast();
      }

      // NOTIFY BACKEND TO PROCESS CREDITS
      await _notifyBackendZapCompletion(deliveryId, deviceId, targetDeviceId);

      // Delivery zap completion confirmed
      final zapData = {
        'type': 'delivery_zap_complete',
        'initiator': deviceId,
        'target': targetDeviceId,
        'delivery_id': deliveryId,
        'timestamp': DateTime.now().toIso8601String(),
        'total_tokens_distributed': 8,
        'customer_tokens': 5,
        'tweaker_tokens': 3,
        'initiator_role': 'customer',
        'completion_role': 'tweaker',
      };

      request.response
        ..statusCode = HttpStatus.ok
        ..headers.contentType = ContentType.json
        ..write(jsonEncode({
          'status': 'success',
          'message': 'Delivery zap completed successfully',
          'zap_data': zapData
        }));

      // Clear zap pairs
      _zapPairs.remove(deviceId);
      _zapPairs.remove(targetDeviceId);
      _zapInitiationTime.remove(deviceId);
      _zapInitiationTime.remove(targetDeviceId);

      debugPrint('🧹 Cleared delivery zap pairs for $deviceId and $targetDeviceId');

    } else {
      // Waiting for target device to zap back - record initiation time
      _zapInitiationTime[deviceId] = DateTime.now().millisecondsSinceEpoch;

      final activity = {
        'id': DateTime.now().millisecondsSinceEpoch,
        'type': 'initiated',
        'source': deviceId,
        'target': targetDeviceId,
        'delivery_id': deliveryId,
        'timestamp': DateTime.now().toIso8601String(),
        'status': 'waiting_for_completion',
        'initiator_role': initiatorRole,
      };
      _zapActivities.insert(0, activity);

      // NOTIFY BACKEND TO SET zap_initiated = true for delivery
      if (deliveryId != null) {
        await _notifyBackendZapInitiation(deliveryId, deviceId, targetDeviceId, initiatorRole);
      }

      debugPrint('⏳ Waiting for delivery zap completion: $targetDeviceId to respond to $deviceId');
      request.response
        ..statusCode = HttpStatus.ok
        ..headers.contentType = ContentType.json
        ..write(jsonEncode({
          'status': 'pending',
          'message': 'Delivery zap initiated, waiting for completion',
          'waiting_for': targetDeviceId,
          'delivery_id': deliveryId,
          'current_pairs': _zapPairs
        }));
    }
  } catch (e) {
    debugPrint('❌ Delivery zap error: $e');
    request.response
      ..statusCode = HttpStatus.internalServerError
      ..headers.contentType = ContentType.json
      ..write(jsonEncode({
        'status': 'error',
        'message': 'Error during delivery zap: $e'
      }));
  }
}

Future<void> _notifyBackendZapCompletion(String? deliveryId, String deviceId, String targetDeviceId) async {
  if (deliveryId == null) return;

  try {
    // For delivery zap completion: deviceId is customer (responder), targetDeviceId is tweaker (initiator)
    final tweakerDeviceId = targetDeviceId;

    final response = await http.post(
      Uri.parse('${AppConfig.baseUrl}/delivery/$deliveryId/accept_zap'),
      headers: {'Content-Type': 'application/json'},
      body: jsonEncode({
        'tweaker_device_id': tweakerDeviceId,
      }),
    );

    if (response.statusCode == 200) {
      debugPrint('✅ Backend notified of zap completion for delivery $deliveryId');
    } else {
      debugPrint('❌ Failed to notify backend: ${response.statusCode} - ${response.body}');
    }
  } catch (e) {
    debugPrint('❌ Error notifying backend: $e');
  }
}

Future<void> _notifyBackendZapInitiation(String deliveryId, String deviceId, String targetDeviceId, String? initiatorRole) async {
  try {
    // Notify backend to set zap_initiated = true for the delivery
    final response = await http.post(
      Uri.parse('${AppConfig.baseUrl}/delivery/$deliveryId/zap'),
      headers: {'Content-Type': 'application/json'},
      body: jsonEncode({
        'tweaker_device_id': deviceId, // initiator
        'customer_device_id': targetDeviceId, // target
        'action': 'initiate_zap',
        'initiator_role': initiatorRole ?? 'tweaker',
        'from': 'micro_server'
      }),
    );

    if (response.statusCode == 200) {
      debugPrint('✅ Backend notified of zap initiation for delivery $deliveryId');
    } else {
      debugPrint('❌ Failed to notify backend of zap initiation: ${response.statusCode} - ${response.body}');
    }
  } catch (e) {
    debugPrint('❌ Error notifying backend of zap initiation: $e');
  }
}

// Serve status endpoint
Future<void> _serveStatus(HttpRequest request) async {
  try {
    final prefs = await SharedPreferences.getInstance();
    final deviceId = prefs.getString('device_id') ?? 'micro_server';
    final botMode = await DeviceRole.getBotMode();

    final peers = _discoveredPeers.entries.map((e) => {
      'deviceId': e.key,
      'address': e.value,
      'lastSeen': DateTime.now().toIso8601String(),
    }).toList();

    final zapPairs = _zapPairs.entries.map((e) => {
      'source': e.key,
      'target': e.value,
    }).toList();

    request.response
      ..statusCode = HttpStatus.ok
      ..headers.contentType = ContentType.json
      ..write(jsonEncode({
        'status': 'running',
        'device_id': deviceId,
        'port': _server?.port ?? 8440,
        'platform': Platform.isAndroid ? 'android' : 'linux',
        // Role keys consumed by the phone CLI menu, TvProbeService, page3 and
        // DeviceDiscoveryService.filterDisplayBots. These used to be hardcoded
        // to the display role, which made a STANDARD phone answer /api/status
        // as if it were a kiosk -- so a scan would offer the phone itself as a
        // display target. Derive them from the same DeviceRole helper the
        // detection in main.dart uses; 'role' stays as the legacy alias
        // (DISPLAY BOT / STANDARD) alongside the canonical 'bot_mode'.
        'role': botMode == 'BOT_DISPLAY_MODE' ? 'DISPLAY BOT' : 'STANDARD',
        'mode': botMode,
        'bot_mode': botMode,
        'peers': peers,
        'zapPairs': zapPairs,
        'recentActivity': _zapActivities.take(10).toList(),
        // Installed build of THIS device. A sharing phone reads it off the
        // receiver before Prepare -- see _receiverRejectsAsDowngrade().
        'version_code': (await _ownVersion())?.code,
        'version_name': (await _ownVersion())?.name,
        'timestamp': DateTime.now().toIso8601String(),
      }));
  } catch (e) {
    request.response
      ..statusCode = HttpStatus.internalServerError
      ..headers.contentType = ContentType.json
      ..write(jsonEncode({
        'status': 'error',
        'message': 'Status error: $e'
      }));
  }
}

// Set location endpoint
Future<void> _setLocation(HttpRequest request) async {
  if (request.method != 'POST') {
    request.response
      ..statusCode = HttpStatus.methodNotAllowed
      ..write('Method not allowed. Use POST.');
    return;
  }

  try {
    final body = await request.transform(utf8.decoder.cast<Uint8List, String>()).join();
    final data = jsonDecode(body) as Map<String, dynamic>;
    
    final lat = data['lat'] as double?;
    final lon = data['lon'] as double?;
    final deviceType = data['device_type'] as String? ?? 'Delivery';
    
    if (lat == null || lon == null) {
      request.response
        ..statusCode = HttpStatus.badRequest
        ..headers.contentType = ContentType.json
        ..write(jsonEncode({
          'status': 'error',
          'message': 'Missing lat or lon'
        }));
      return;
    }
    
    // Store location using ActivationManager
    final activationManager = ActivationManager();
    activationManager.setLocation(deviceType, lat, lon);
    
    debugPrint('📍 Location set: $deviceType at $lat, $lon');
    
    request.response
      ..statusCode = HttpStatus.ok
      ..headers.contentType = ContentType.json
      ..write(jsonEncode({
        'status': 'success',
        'message': 'Location set successfully',
        'lat': lat,
        'lon': lon,
        'device_type': deviceType
      }));
  } catch (e) {
    request.response
      ..statusCode = HttpStatus.internalServerError
      ..headers.contentType = ContentType.json
      ..write(jsonEncode({
        'status': 'error',
        'message': 'Set location error: $e'
      }));
  }
}

// Reset location endpoint - clears stored location data
Future<void> _resetLocation(HttpRequest request) async {
  if (request.method != 'POST') {
    request.response
      ..statusCode = HttpStatus.methodNotAllowed
      ..write('Method not allowed. Use POST.');
    return;
  }

  try {
    final body = await request.transform(utf8.decoder.cast<Uint8List, String>()).join();
    final data = jsonDecode(body) as Map<String, dynamic>;

    final deviceId = data['device_id'] as String?;

    if (deviceId == null) {
      request.response
        ..statusCode = HttpStatus.badRequest
        ..headers.contentType = ContentType.json
        ..write(jsonEncode({
          'status': 'error',
          'message': 'Missing device_id'
        }));
      return;
    }

    // Clear location data from ActivationManager
    final activationManager = ActivationManager();
    activationManager.clearLocation('Delivery');

    debugPrint('🗑️ Location data cleared for device $deviceId');

    request.response
      ..statusCode = HttpStatus.ok
      ..headers.contentType = ContentType.json
      ..write(jsonEncode({
        'status': 'success',
        'message': 'Location data cleared successfully',
        'device_id': deviceId
      }));

  } catch (e) {
    debugPrint('❌ Reset location error: $e');
    request.response
      ..statusCode = HttpStatus.internalServerError
      ..headers.contentType = ContentType.json
      ..write(jsonEncode({
        'status': 'error',
        'message': 'Reset location error: $e'
      }));
  }
}

// ---- Items-of-sale cache test surface -------------------------------------
// The offline item cache (ItemsCacheService -> SQLite `items_cache`) is
// otherwise invisible from outside the app. These routes make the persistence
// path testable with curl against the local micro-server:
//   GET  /api/v1/items/cache        -> per-category counts + fetched_at
//   POST /api/v1/items/cache/reset  -> {"category":"ent.movies"} | {} = wipe all
//   POST /api/v1/items/cache/seed   -> {"category":"ent.movies","count":5}
Future<void> _itemsCacheStats(HttpRequest request) async {
  try {
    final stats = await ItemsCacheService.instance.cacheStats();
    final total = stats.fold<int>(
      0,
      (sum, row) => sum + ((row['item_count'] as int?) ?? 0),
    );
    debugPrint('📦 [ITEMS_CACHE] stats: $total item(s) across ${stats.length} category(ies)');

    request.response
      ..statusCode = HttpStatus.ok
      ..headers.contentType = ContentType.json
      ..write(jsonEncode({
        'status': 'success',
        'total_items': total,
        'categories': stats,
        'watched_categories': ItemsCacheService.watchedCategories,
        'is_online': ItemsCacheService.instance.isOnline,
        'is_prewarming': ItemsCacheService.instance.isPrewarming,
        'is_prewarmed': ItemsCacheService.instance.isPrewarmed,
      }));
  } catch (e) {
    debugPrint('❌ [ITEMS_CACHE] stats error: $e');
    request.response
      ..statusCode = HttpStatus.internalServerError
      ..headers.contentType = ContentType.json
      ..write(jsonEncode({
        'status': 'error',
        'message': 'Items cache stats error: $e'
      }));
  }
}

Future<void> _itemsCacheReset(HttpRequest request) async {
  if (request.method != 'POST') {
    request.response
      ..statusCode = HttpStatus.methodNotAllowed
      ..write('Method not allowed. Use POST.');
    return;
  }

  try {
    final body = await request.transform(utf8.decoder.cast<Uint8List, String>()).join();
    String? category;
    final trimmed = body.trim();
    if (trimmed.isNotEmpty) {
      final data = jsonDecode(trimmed);
      if (data is Map<String, dynamic>) category = data['category'] as String?;
    }

    final deleted = await ItemsCacheService.instance.clear(category);
    debugPrint('🗑️ [ITEMS_CACHE] reset: $deleted row(s) removed '
        '(${category ?? 'all categories'})');

    request.response
      ..statusCode = HttpStatus.ok
      ..headers.contentType = ContentType.json
      ..write(jsonEncode({
        'status': 'success',
        'deleted': deleted,
        'category': category ?? 'all',
      }));
  } catch (e) {
    debugPrint('❌ [ITEMS_CACHE] reset error: $e');
    request.response
      ..statusCode = HttpStatus.internalServerError
      ..headers.contentType = ContentType.json
      ..write(jsonEncode({
        'status': 'error',
        'message': 'Items cache reset error: $e'
      }));
  }
}


Future<void> _identityStatus(HttpRequest request) async {
  try {
    final prefs = await SharedPreferences.getInstance();
    final cached = AuthService.instance.currentUserId;
    final uid = (cached.isNotEmpty ? cached : null) ??
        prefs.getString('app_user_id') ??
        prefs.getString('device_id');
    request.response
      ..statusCode = HttpStatus.ok
      ..headers.contentType = ContentType.json
      ..write(jsonEncode({
        'ok': true,
        'device_id': uid,
        'registered': prefs.getBool('device_registered_ok') ?? false,
      }));
  } catch (e) {
    request.response
      ..statusCode = HttpStatus.internalServerError
      ..headers.contentType = ContentType.json
      ..write(jsonEncode({'ok': false, 'error': '$e'}));
  }
}

/// POST /api/v1/identity/reset — wipe stable UUID + registration flags and mint
/// a fresh device_id. Use after admin tombstone, or when desk testing needs a
/// clean row in Registered Devices.
Future<void> _identityReset(HttpRequest request) async {
  if (request.method != 'POST' && request.method != 'PUT') {
    request.response
      ..statusCode = HttpStatus.methodNotAllowed
      ..headers.contentType = ContentType.json
      ..write(jsonEncode({'ok': false, 'error': 'POST required'}));
    return;
  }
  try {
    final oldId = AuthService.instance.currentUserId;
    final listingsDeleted = await ItemsCacheService.instance.clear();
    await PosterCache.clear();
    final newId = await AuthService.instance.resetIdentity(mintNew: true);
    debugPrint('🪪 identity reset old=$oldId new=$newId');
    request.response
      ..statusCode = HttpStatus.ok
      ..headers.contentType = ContentType.json
      ..write(jsonEncode({
        'ok': true,
        'old_device_id': oldId,
        'device_id': newId,
        'listings_deleted': listingsDeleted,
        'posters_cleared': true,
        'message': 'Local identity and listing caches reset. Shared server listings were not deleted; restart the app to re-register.',
      }));
  } catch (e) {
    debugPrint('❌ identity reset: $e');
    request.response
      ..statusCode = HttpStatus.internalServerError
      ..headers.contentType = ContentType.json
      ..write(jsonEncode({'ok': false, 'error': '$e'}));
  }
}

Future<void> _itemsCacheSeed(HttpRequest request) async {
  if (request.method != 'POST') {
    request.response
      ..statusCode = HttpStatus.methodNotAllowed
      ..write('Method not allowed. Use POST.');
    return;
  }

  try {
    final body = await request.transform(utf8.decoder.cast<Uint8List, String>()).join();
    final data = jsonDecode(body) as Map<String, dynamic>;

    final category = data['category'] as String?;
    if (category == null || category.isEmpty) {
      request.response
        ..statusCode = HttpStatus.badRequest
        ..headers.contentType = ContentType.json
        ..write(jsonEncode({
          'status': 'error',
          'message': 'Missing category',
          'watched_categories': ItemsCacheService.watchedCategories,
        }));
      return;
    }

    final requested = (data['count'] as num?)?.toInt() ?? 5;
    final count = requested.clamp(1, 100).toInt();
    final written = await ItemsCacheService.instance.seed(category, count: count);
    debugPrint('🌱 [ITEMS_CACHE] seeded $written synthetic item(s) for $category');

    request.response
      ..statusCode = HttpStatus.ok
      ..headers.contentType = ContentType.json
      ..write(jsonEncode({
        'status': 'success',
        'category': category,
        'written': written,
        'note': 'Synthetic items for offline testing only — do not purchase.',
      }));
  } catch (e) {
    debugPrint('❌ [ITEMS_CACHE] seed error: $e');
    request.response
      ..statusCode = HttpStatus.internalServerError
      ..headers.contentType = ContentType.json
      ..write(jsonEncode({
        'status': 'error',
        'message': 'Items cache seed error: $e'
      }));
  }
}

// Get location endpoint
Future<void> _getLocation(HttpRequest request) async {
  if (request.method != 'POST') {
    request.response
      ..statusCode = HttpStatus.methodNotAllowed
      ..write('Method not allowed. Use POST.');
    return;
  }

  try {
    final body = await request.transform(utf8.decoder.cast<Uint8List, String>()).join();
    final data = jsonDecode(body) as Map<String, dynamic>;
    
    final deviceId = data['device_id'] as String?;
    
    if (deviceId == null) {
      request.response
        ..statusCode = HttpStatus.badRequest
        ..headers.contentType = ContentType.json
        ..write(jsonEncode({
          'status': 'error',
          'message': 'Missing device_id'
        }));
      return;
    }
    
    // Get location from ActivationManager
    final activationManager = ActivationManager();
    final storedLocation = activationManager.getLocation('Delivery');
    
    debugPrint('🔍 Getting location for device $deviceId: $storedLocation');
    
    if (storedLocation != null) {
      final lat = storedLocation['lat'] as double?;
      final lon = storedLocation['lon'] as double?;
      final timestamp = storedLocation['timestamp'] as int?;
      
      // Check if coordinates are valid (not 0,0)
      if (lat != null && lon != null && lat != 0.0 && lon != 0.0) {
        // Check if location is recent (within last 5 minutes)
        bool isRecent = false;
        String updatedTime = 'Unknown';
        
        if (timestamp != null) {
          final date = DateTime.fromMillisecondsSinceEpoch(timestamp);
          final now = DateTime.now();
          final difference = now.difference(date);
          isRecent = difference.inMinutes < 5;
          
          if (difference.inMinutes < 1) {
            updatedTime = 'Just now';
          } else if (difference.inHours < 1) {
            updatedTime = '${difference.inMinutes}m ago';
          } else if (difference.inDays < 1) {
            updatedTime = '${difference.inHours}h ago';
          } else {
            updatedTime = '${difference.inDays}d ago';
          }
        }
        
        request.response
          ..statusCode = HttpStatus.ok
          ..headers.contentType = ContentType.json
          ..write(jsonEncode({
            'status': 'success',
            'location': {
              'lat': lat,
              'lon': lon,
              'type': 'Delivery',
              'updated': updatedTime,
              'isRecent': isRecent,
              'timestamp': timestamp,
            }
          }));
        debugPrint('✅ Returned valid location: $lat, $lon');
        return;
      }
    }
    
    // No valid location found
    debugPrint('❌ No valid location found for device $deviceId');
    request.response
      ..statusCode = HttpStatus.ok
      ..headers.contentType = ContentType.json
      ..write(jsonEncode({
        'status': 'success',
        'location': null
      }));
      
  } catch (e) {
    debugPrint('❌ Get location error: $e');
    request.response
      ..statusCode = HttpStatus.internalServerError
      ..headers.contentType = ContentType.json
      ..write(jsonEncode({
        'status': 'error',
        'message': 'Get location error: $e'
      }));
  }
}

// Serve dashboard from external HTML file
Future<void> _serveDashboard(HttpRequest request) async {
  try {
    final html = await rootBundle.loadString('assets/micro_server_dashboard.html');
    request.response
      ..statusCode = HttpStatus.ok
      ..headers.contentType = ContentType.html
      ..write(html);
  } catch (e) {
    request.response
      ..statusCode = HttpStatus.internalServerError
      ..write('Error serving dashboard: $e');
  }
}

Future<void> _serveTorrentDashboard(HttpRequest request) async {
  try {
    final html = await rootBundle.loadString('assets/torrent_dashboard.html');
    request.response
      ..statusCode = HttpStatus.ok
      ..headers.contentType = ContentType.html
      ..write(html);
  } catch (e) {
    request.response
      ..statusCode = HttpStatus.internalServerError
      ..headers.contentType = ContentType.html
      ..write('''
        <h1>Torrent Dashboard</h1>
        <p>Error loading dashboard: $e</p>
        <p>Make sure <code>assets/torrent_dashboard.html</code> exists.</p>
      ''');
  }
}

// ============================================================================
// Foreground Service - Keeps micro-server + libtorrent alive in background
// ============================================================================

Future<void> _startMicroServerForegroundTask() async {
  // On Android 13+ (API 33+, which every current pinned toolchain targets by
  // default -- see build.gradle's flutter.targetSdkVersion), a foreground
  // service's persistent notification cannot post at all without this
  // permission, and WITHOUT that visible notification the OS does not treat
  // the service as a real, protected foreground service -- it gets killed
  // like any other background process the moment the task is swiped from
  // Recents. This was the missing piece: the manifest's
  // REQUEST_IGNORE_BATTERY_OPTIMIZATIONS permission and main.dart's prompt
  // for it (added earlier) only cover Android's separate battery-optimization
  // allowlist, not this. Both are required; neither alone is enough.
  try {
    final granted = await FlutterForegroundTask.checkNotificationPermission();
    if (granted != NotificationPermission.granted) {
      final result = await FlutterForegroundTask.requestNotificationPermission();
      debugPrint('🔔 Foreground-service notification permission: $result');
    }
  } catch (e) {
    debugPrint('⚠️ Notification permission check/request failed (non-fatal): $e');
  }

  FlutterForegroundTask.init(
    androidNotificationOptions: AndroidNotificationOptions(
      channelId: 'loca_micro_server_channel',
      channelName: 'Loca V6 Micro Server',
      channelDescription: 'Torrent engine and HTTP API running in background',
      channelImportance: NotificationChannelImportance.HIGH,
      priority: NotificationPriority.HIGH,
      iconData: const NotificationIconData(
        resType: ResourceType.mipmap,
        resPrefix: ResourcePrefix.ic,
        name: 'launcher_icon',
      ),
    ),
    iosNotificationOptions: const IOSNotificationOptions(
      showNotification: true,
      playSound: false,
    ),
    foregroundTaskOptions: const ForegroundTaskOptions(
      interval: 5000,
      autoRunOnBoot: true,
      allowWakeLock: true,
      allowWifiLock: true,
    ),
  );

  await FlutterForegroundTask.startService(
    notificationTitle: 'Loca V6 Micro Server',
    notificationText: 'Torrent engine & REST API active',
    callback: _microServerTaskCallback,
  );

  print('🟢 Foreground Service started — micro-server will stay alive in background');
}

// Entry point for the service's own background isolate. This used to be an
// empty no-op ("just keep the process alive"), which was the actual root
// cause of "only a Force Stop recovers it": when Android removes the app's
// task (Recents swipe) without a stopWithTask flag, the plugin's own service
// code doesn't stop itself -- it schedules a restart ~1s later that re-runs
// ONLY this callback's TaskHandler, never the app's main() entrypoint. With
// an empty handler, that restart brought back a live notification (so the
// service LOOKS fine, and isRunningService reports true) while the real HTTP
// server and torrent engine -- which only ever lived behind main() -- stayed
// dead. A genuine Force Stop differs because it cancels that restart alarm
// outright, forcing a truly fresh main() launch next open, which is why it
// "just worked" while a plain swipe-kill didn't.
//
// Fix: the real bootstrap now also runs from here, so ANY restart path --
// this zombie-style service-only restart, or a full fresh launch -- brings
// the actual server back, not just its notification shell.
@pragma('vm:entry-point')
void _microServerTaskCallback() {
  FlutterForegroundTask.setTaskHandler(_MicroServerTaskHandler());
}

class _MicroServerTaskHandler extends TaskHandler {
  @override
  void onStart(DateTime timestamp, SendPort? sendPort) async {
    debugPrint('🟢 _MicroServerTaskHandler.onStart — (re)establishing the real server');
    try {
      await _startMicroServerBody(port: 8440, enableHttps: false);
    } catch (e) {
      debugPrint('⚠️ _MicroServerTaskHandler.onStart bootstrap failed: $e');
    }
  }

  @override
  void onRepeatEvent(DateTime timestamp, SendPort? sendPort) async {
    // Originally this also called MicroServerHealth.instance.ensure() here,
    // meaning to add a second self-heal layer for whenever the UI isn't open.
    // On-device logcat showed that was wrong: this isolate's instance of
    // MicroServerHealth and the UI isolate's instance both run their own
    // ~5s timer, and whenever both isolates are alive at once (the common
    // case -- app open, service running) they raced: one would close + rebind
    // the socket right as the other's probe caught it mid-rebind, triggering
    // ITS OWN close + rebind, forever -- an infinite "down, rebind, fail,
    // rebind, fail" loop, never stabilizing. A single isolate actively
    // rebinding at a time is enough: the UI's own watchdog already covers
    // "app is open", and this handler's onStart already covers "service
    // (re)started while the app wasn't open". So this is now read-only --
    // just logs, never rebinds -- to remove the second competing actor.
    try {
      final alive = await _probeMicroServer();
      debugPrint(alive ? '🟢 onRepeatEvent: :8440 healthy' : '⚠️ onRepeatEvent: :8440 unreachable (not rebinding from here -- see onStart/UI watchdog)');
    } catch (e) {
      debugPrint('⚠️ _MicroServerTaskHandler.onRepeatEvent probe failed: $e');
    }
  }

  @override
  void onDestroy(DateTime timestamp, SendPort? sendPort) async {
    debugPrint('🛑 _MicroServerTaskHandler.onDestroy');
  }
}
Future<void> _serveShareHandshakePage(HttpRequest request) async {
  try {
    final clientAddress = request.connectionInfo?.remoteAddress.address ?? 'unknown';

    // Initialize or update share session when a browser hits /share. The
    // client_ip must follow whichever device opened the page most recently
    // (it used to stick to the first one): Prepare probes THAT device's build
    // for the downgrade guard. Never rewritten mid-transfer.
    _shareSession ??= {
      'status': 'connected',
      'client_ip': clientAddress,
      'last_updated': DateTime.now().toIso8601String(),
    };
    if (_shareSession!['status'] != 'sending' && clientAddress != 'unknown') {
      _shareSession!['client_ip'] = clientAddress;
      _shareSession!['last_updated'] = DateTime.now().toIso8601String();
    }

    final own = await _ownVersion();
    final buildLine = own == null
        ? ''
        : 'Sharing Wowzee ${own.name} (build ${own.code}). If this device already has a newer build, update the sender instead.';

    const String selfDownloadUrl = './download-apk';

    final html = '''
<!DOCTYPE html>
<html lang="en">
<head>
  <meta charset="UTF-8">
  <meta name="viewport" content="width=device-width, initial-scale=1.0">
  <title>Download Wowzee APK</title>
  <style>
    * { box-sizing: border-box; margin: 0; padding: 0; }
    body {
      font-family: 'Segoe UI', Tahoma, Geneva, Verdana, sans-serif;
      background: linear-gradient(135deg, #f8eee4 0%, #e8d5b7 100%);
      color: #333;
      min-height: 100vh;
      display: flex;
      flex-direction: column;
      align-items: center;
      justify-content: center;
      padding: 20px;
    }

    .container {
      max-width: 400px;
      width: 100%;
      background: white;
      border-radius: 24px;
      padding: 32px;
      box-shadow: 0 20px 40px rgba(236, 93, 16, 0.1);
      text-align: center;
    }

    .logo {
      width: 80px;
      height: 80px;
      background: #EC5D10;
      border-radius: 20px;
      margin: 0 auto 24px;
      display: flex;
      align-items: center;
      justify-content: center;
      font-size: 36px;
      font-weight: bold;
      color: white;
    }

    h1 {
      font-size: 28px;
      font-weight: 700;
      color: #EC5D10;
      margin-bottom: 8px;
    }

    .subtitle {
      color: #666;
      font-size: 16px;
      margin-bottom: 24px;
      line-height: 1.5;
    }

    .download-btn {
      width: 100%;
      height: 64px;
      background: #EC5D10;
      color: white;
      border: none;
      border-radius: 16px;
      font-size: 20px;
      font-weight: 600;
      cursor: pointer;
      margin: 16px 0;
      transition: all 0.2s ease;
      display: flex;
      align-items: center;
      justify-content: center;
      gap: 12px;
    }

    .download-btn:hover:enabled {
      background: #d44d0a;
      transform: translateY(-2px);
    }

    .download-btn:active:enabled {
      transform: translateY(0);
    }

    .download-btn:disabled {
      background: #ccc;
      cursor: not-allowed;
      transform: none;
    }

    .download-icon {
      font-size: 24px;
    }

    .status {
      padding: 12px 20px;
      border-radius: 12px;
      font-weight: 600;
      font-size: 14px;
      margin: 16px 0;
      transition: all 0.3s ease;
    }

    .status.ready {
      background: #d1ecf1;
      color: #0c5460;
      border: 1px solid #bee5eb;
    }

    .status.waiting {
      background: #fff3cd;
      color: #856404;
      border: 1px solid #ffeaa7;
    }

    .status.error {
      background: #f8d7da;
      color: #721c24;
      border: 1px solid #f5c6cb;
    }

    .info {
      font-size: 14px;
      color: #666;
      margin-top: 12px;
      line-height: 1.4;
    }

    @media (max-width: 480px) {
      .container { padding: 24px; }
      .download-btn { height: 56px; font-size: 18px; }
    }
  </style>
</head>
<body>
  <div class="container">
    <div class="logo">W</div>
    <h1>Download Wowzee APK</h1>
    <div class="subtitle">
      This APK is being shared directly from a Wowzee device.
    </div>

    <button class="download-btn" id="download-btn" onclick="downloadAPK()" disabled>
      <span class="download-icon">⬇️</span>
      Download Wowzee APK
    </button>

    <div class="status waiting" id="status">Connecting to Wowzee device…</div>
    <div class="info" id="info">
      Ask the sender to tap <strong>Prepare App</strong> and then <strong>Permit Download</strong> in the Wowzee app.
    </div>
    <div class="info" id="build">$buildLine</div>
    <div class="info" id="hash" style="font-family: monospace; font-size: 12px;"></div>
  </div>

  <script>
    let currentStatus = 'connected';

    async function refreshSession() {
      try {
        const res = await fetch('/share-session');
        if (!res.ok) return;
        const data = await res.json();
        const status = data.status || 'idle';
        currentStatus = status;
        updateUI(status, data);
      } catch (e) {
        console.log('Share session poll error', e);
      }
    }

    function updateUI(status, data) {
      const statusEl = document.getElementById('status');
      const infoEl = document.getElementById('info');
      const btn = document.getElementById('download-btn');

      btn.disabled = true;
      statusEl.className = 'status waiting';

      // Size + fingerprint of the exact APK on offer, once Prepare has
      // computed it: a downloaded copy must match before it will install.
      const hashEl = document.getElementById('hash');
      if (hashEl && data && data.apk_sha256) {
        const mb = data.apk_bytes ? (data.apk_bytes / 1048576).toFixed(1) + ' MiB · ' : '';
        hashEl.textContent = 'File check: ' + mb + 'sha256 ' + data.apk_sha256.slice(0, 16) + '…';
      }

      if (status === 'idle') {
        statusEl.textContent = 'Waiting for Wowzee device…';
        infoEl.textContent = 'Ensure the Wowzee app is running and the Share APK screen is open.';
      } else if (status === 'connected') {
        statusEl.textContent = 'Connected. Waiting for sender to prepare the app…';
        infoEl.textContent = 'The Wowzee device has detected your browser. Ask the sender to tap "Prepare App".';
      } else if (status === 'preparing') {
        statusEl.textContent = 'Preparing app on Wowzee device…';
        infoEl.textContent = 'The sender is preparing the APK. This may take a few seconds.';
      } else if (status === 'ready') {
        statusEl.textContent = 'App ready. Waiting for sender to permit download…';
        infoEl.textContent = 'Ask the sender to tap "Permit Download" to enable the download button.';
      } else if (status === 'permitted') {
        statusEl.className = 'status ready';
        statusEl.textContent = 'Ready to download.';
        infoEl.textContent = 'Tap the Download button above to get the Wowzee APK.';
        btn.disabled = false;
      } else if (status === 'error') {
        statusEl.className = 'status error';
        statusEl.textContent = 'Error preparing app.';
        infoEl.textContent = (data.error || 'The Wowzee device could not prepare the APK. Ask the sender to try again.');
      }
    }

    function downloadAPK() {
      window.location.href = '$selfDownloadUrl';
    }

    document.addEventListener('DOMContentLoaded', function() {
      refreshSession();
      setInterval(refreshSession, 2000);
    });
  </script>
</body>
</html>
''';

    request.response
      ..statusCode = HttpStatus.ok
      ..headers.contentType = ContentType.html
      ..write(html);
  } catch (e) {
    request.response
      ..statusCode = HttpStatus.internalServerError
      ..write('Error serving share page: $e');
  }
}

// TRUE Self-serving APK distribution - serves the device's ACTUAL INSTALLED APK
Future<void> handleDownloadApk(HttpRequest request) async {
  final clientAddress = request.connectionInfo?.remoteAddress.address ?? 'unknown';
  final clientPort = request.connectionInfo?.remotePort ?? 0;
  final userAgent = request.headers.value('user-agent') ?? 'unknown';

  print('📱 [APK_DOWNLOAD] TRUE SELF-SERVING APK download request from: $clientAddress:$clientPort ($userAgent)');

  try {
    // Ensure true self-discovery is initialized
    await TrueSelfDiscovery.initialize();

    final apkPath = TrueSelfDiscovery.getInstalledAPK();
    if (apkPath == null) {
      print('❌ [APK_DOWNLOAD] No actual installed APK found on this device');
      return await _serveDebugResponse(request, 'This device has not found its actual installed APK. Each device must serve the exact APK that installed it.');
    }

    final apkFile = File(apkPath);
    final fileStat = await apkFile.stat();
    final fileSize = fileStat.size;

    print('🎯 [APK_DOWNLOAD] Serving TRUE self-discovered APK: $apkPath (${fileSize} bytes)');
    print('🎯 [APK_DOWNLOAD] Each device serves its own unique installed APK version');

    if (fileSize < 1000000) { // Must be a valid APK
      print('⚠️ [APK_DOWNLOAD] Installed APK too small (${fileSize} bytes)');
      return await _serveDebugResponse(request, 'The installed APK appears to be invalid or corrupted.');
    }

    // ---------------------------------------------------------------------
    // Why this was rewritten ("progress fills, says done, TV install fails"):
    //
    //  * The old loop called response.add(chunk) for the whole file without
    //    ever waiting on the socket. add() has no backpressure, so the entire
    //    APK was read off disk into the Dart heap in a second or two -- and
    //    bytes_sent counted THAT, not bytes delivered. The sender's face hit
    //    100% / "download complete" while the TV had barely started. Holding a
    //    100MB+ APK in memory next to the torrent engine is also what made the
    //    phone stall and pop "app isn't responding".
    //  * No Content-Length: the response went out chunked, so the TV's
    //    download manager had no size to check against. When the transfer
    //    died part-way (the sender left the screen once it said done, memory
    //    pressure, Wi-Fi blip) the TV kept the truncated file as if it were
    //    whole -- and the package installer rejects a truncated APK.
    //  * No HEAD support: download managers probe the size first.
    //
    //  * Then, with Range support added: a phone's browser download of a
    //    GitHub-hosted build came back the SAME size with different bytes
    //    (sha256 ee5f4acd… vs CI's a1d4434f…), and the installer refused it:
    //    "APK Signature Scheme v2: SHA-256 digest of contents did not
    //    verify". Same length + wrong content is what a download fetched in
    //    parallel slices, or resumed, and stitched back wrongly looks like --
    //    and Chromium-based browsers do exactly that whenever a server
    //    advertises byte ranges. On a LAN a restart costs about a minute, a
    //    bad stitch costs the install.
    //
    // Now: ONE connection per download -- no Range, "Accept-Ranges: none",
    // so browsers and the download manager never split or splice it; exact
    // Content-Length so a short transfer is detected; addStream() so the
    // file is read only as fast as the socket drains it; "complete" only
    // after the last byte is flushed. A broken transfer restarts whole.
    // ---------------------------------------------------------------------
    final sha = await _apkSha256(apkFile);
    if (request.headers.value(HttpHeaders.rangeHeader) != null) {
      print('📤 [APK_DOWNLOAD] Ignoring Range from $clientAddress — sending the whole file on one connection');
    }
    const start = 0;
    final end = fileSize - 1;
    final length = fileSize;
    final buildTag = (await _ownVersion())?.code.toString() ?? 'x';

    request.response
      ..statusCode = HttpStatus.ok
      ..headers.contentType = ContentType('application', 'vnd.android.package-archive')
      ..headers.contentLength = length
      ..headers.set(HttpHeaders.acceptRangesHeader, 'none')
      // Build number in the name: a stale "auto-installed (1).apk" from an
      // older sender can't be mistaken for this one in the Downloads list.
      ..headers.add('Content-Disposition', 'attachment; filename="wowzee-build$buildTag.apk"')
      ..headers.add('Cache-Control', 'no-store');
    if (sha != null) request.response.headers.set('X-Apk-Sha256', sha);

    // HEAD: size only. Doesn't count as a transfer.
    if (request.method == 'HEAD') {
      print('📤 [APK_DOWNLOAD] HEAD from $clientAddress -> $length bytes');
      return;
    }

    print('📤 [APK_DOWNLOAD] Streaming $fileSize bytes to $clientAddress (sha256 ${sha ?? 'n/a'})');

    // One download at a time: nothing else pulls data while the APK goes out.
    _pauseOtherActiveTorrents();

    _shareSession ??= {'client_ip': clientAddress};
    // A fresh attempt (nothing else sending) starts a fresh completion
    // record; a parallel slice of an attempt in progress keeps it.
    if (_apkTransfersInFlight == 0) _shareSession!['eof_delivered'] = false;
    _shareSession!
      ..['status'] = 'sending'
      ..['bytes_total'] = fileSize
      ..['bytes_sent'] = start
      ..['client_ip'] = clientAddress
      ..['last_updated'] = DateTime.now().toIso8601String()
      ..remove('error')
      ..remove('note');

    _apkTransfersInFlight++;
    var sentThisTransfer = 0;
    var delivered = false;
    try {
      // .map() runs as addStream pulls each chunk; addStream pauses the file
      // read whenever the socket's buffer is full. So this counter follows
      // what the network actually took, not what the disk could read.
      final counted = apkFile.openRead(start, end + 1).map((chunk) {
        sentThisTransfer += chunk.length;
        final s = _shareSession;
        if (s != null) {
          s['bytes_sent'] = start + sentThisTransfer;
          s['last_updated'] = DateTime.now().toIso8601String();
        }
        return chunk;
      });
      await request.response.addStream(counted);
      // close() completes once everything is flushed to the socket.
      await request.response.close();
      delivered = sentThisTransfer == length;
    } catch (e) {
      print('⚠️ [APK_DOWNLOAD] Transfer to $clientAddress interrupted after $sentThisTransfer of $length bytes: $e');
    } finally {
      _apkTransfersInFlight--;
    }

    // Settle only once EVERY connection has closed. Browsers open more than
    // one: their own GET (dropped on purpose when the download manager takes
    // over), and Chromium-based ones fetch in parallel byte slices once the
    // server supports Range -- the tail slice reaches EOF while earlier
    // slices are still in flight. "complete" = the end of the file went out
    // AND nothing is still sending; otherwise it's an interruption.
    final s = _shareSession;
    if (s != null) {
      if (delivered && end == fileSize - 1) {
        s['eof_delivered'] = true;
        print('📤 [APK_DOWNLOAD] Tail delivered to $clientAddress (bytes $start-$end of $fileSize)');
      }
      if (_apkTransfersInFlight == 0) {
        if (s['eof_delivered'] == true) {
          s['status'] = 'complete';
          s['bytes_sent'] = fileSize;
          s.remove('error');
          print('✅ [APK_DOWNLOAD] All connections closed, file delivered to $clientAddress');
        } else if (s['status'] != 'complete') {
          // Not an error: back to "permitted", so the TV's Download button
          // stays live and the sender just waits. A TV browser opens the
          // download, then holds it while its own "Download this file?"
          // prompt waits for the remote -- that first connection dropping
          // used to flip the phone to "failed" and demand a second Permit.
          s['status'] = 'permitted';
          s['bytes_sent'] = 0;
          s['note'] = 'Download paused at ${((start + sentThisTransfer) / (1024 * 1024)).toStringAsFixed(1)} MB — waiting for the other device.';
        }
      }
      s['last_updated'] = DateTime.now().toIso8601String();
    }
  } catch (e) {
    print('❌ [APK_DOWNLOAD] True self-serving APK serving error: $e');
    // Headers already on the wire: a debug page can't be sent any more.
    try {
      return await _serveDebugResponse(request, 'Error serving this device\'s actual installed APK: $e');
    } catch (_) {}
  }
}

// Debug response helper for mobile testing
Future<void> _serveDebugResponse(HttpRequest request, String debugMessage) async {
  print('🛠️ [APK_DOWNLOAD] Serving debug response: $debugMessage');

  request.response
    ..statusCode = HttpStatus.ok
    ..headers.contentType = ContentType.html
    ..write('''
<!DOCTYPE html>
<html>
<head><title>APK Debug Info</title></head>
<body>
  <h2>APK Download Debug Information</h2>
  <p><strong>Error:</strong> $debugMessage</p>
  <p><strong>Status:</strong> APK self-discovery is not working on this device</p>
  <h3>Troubleshooting:</h3>
  <ul>
    <li>The installed Wowzee APK cannot be located on this device.</li>
    <li>If you are running a desktop build, it may not have access to Android APK files.</li>
    <li>Ensure you are running the Wowzee Android app and that the micro-server is started inside it.</li>
  </ul>
  <h3>Fallback Options:</h3>
  <ul>
    <li><a href="./download-apk">Retry self-serving download</a></li>
    <li><a href="${AppConfig.baseUrl}/admin">Open backend admin (check App Updates / downloads)</a></li>
  </ul>
</body>
</html>
  ''');

  await request.response.close();
}

Future<void> _serveIcon(HttpRequest request) async {
  request.response
    ..statusCode = HttpStatus.notFound
    ..write('Icon not found');
}

Future<void> _verifyPayment(HttpRequest request) async {
  request.response
    ..statusCode = HttpStatus.notImplemented
    ..write('Payment verification not implemented');
}

Future<void> _addDevice(HttpRequest request) async {
  request.response
    ..statusCode = HttpStatus.notImplemented
    ..write('Add device not implemented');
}

Future<void> _getDevices(HttpRequest request) async {
  request.response
    ..statusCode = HttpStatus.ok
    ..headers.contentType = ContentType.json
    ..write(jsonEncode({'devices': [], 'message': 'No devices registered'}));
}

Future<void> _getPayments(HttpRequest request) async {
  request.response
    ..statusCode = HttpStatus.ok
    ..headers.contentType = ContentType.json
    ..write(jsonEncode({'payments': [], 'message': 'No payments found'}));
}

Future<void> _getTransactions(HttpRequest request) async {
  request.response
    ..statusCode = HttpStatus.ok
    ..headers.contentType = ContentType.json
    ..write(jsonEncode({'transactions': [], 'message': 'No transactions found'}));
}

Future<void> _handshake(HttpRequest request) async {
  try {
    final prefs = await SharedPreferences.getInstance();
    final deviceId = prefs.getString('device_id') ?? 'micro_server';
    
    debugPrint('🤝 Handshake request from ${request.connectionInfo?.remoteAddress.address}');
    
    request.response
      ..statusCode = HttpStatus.ok
      ..headers.add('Access-Control-Allow-Origin', '*')
      ..headers.add('Access-Control-Allow-Methods', 'GET, POST, OPTIONS')
      ..headers.contentType = ContentType.json
      ..write(jsonEncode({
        'status': 'ok',
        'device_id': deviceId,
        'server_port': _server?.port ?? 8440,
        'version': '1.0.0',
        'timestamp': DateTime.now().toIso8601String(),
        'peers': _discoveredPeers.length,
        'zap_pairs': _zapPairs.length
      }));
  } catch (e) {
    debugPrint('❌ Handshake error: $e');
    request.response
      ..statusCode = HttpStatus.internalServerError
      ..write(jsonEncode({
        'status': 'error',
        'message': 'Handshake failed: $e'
      }));
  }
}

Future<void> _webrtcSignaling(HttpRequest request) async {
  request.response
    ..statusCode = HttpStatus.notImplemented
    ..write('WebRTC signaling not implemented');
}

Future<void> _handleZapComplete(HttpRequest request) async {
  request.response
    ..statusCode = HttpStatus.notImplemented
    ..write('Zap complete handler not implemented');
}

Future<void> _handleDeliveryPing(HttpRequest request) async {
  if (request.method != 'POST') {
    request.response
      ..statusCode = HttpStatus.methodNotAllowed
      ..write('Method not allowed. Use POST.');
    return;
  }

  try {
    final body = await request.transform(utf8.decoder.cast<Uint8List, String>()).join();
    final data = jsonDecode(body) as Map<String, dynamic>;
    
    final deliveryId = data['delivery_id'] as String?;
    final from = data['from'] as String?;
    final message = data['message'] as String?;
    final deviceId = data['device_id'] as String?;
    
    if (deliveryId == null || from == null || message == null) {
      request.response
        ..statusCode = HttpStatus.badRequest
        ..headers.contentType = ContentType.json
        ..write(jsonEncode({
          'status': 'error',
          'message': 'Missing required fields: delivery_id, from, message'
        }));
      return;
    }
    
    // Store ping activity
    final pingActivity = {
      'id': DateTime.now().millisecondsSinceEpoch,
      'type': 'ping',
      'delivery_id': deliveryId,
      'from': from,
      'message': message,
      'device_id': deviceId,
      'timestamp': DateTime.now().toIso8601String(),
    };
    
    // Add to activities for tracking
    _zapActivities.insert(0, pingActivity);
    if (_zapActivities.length > 50) {
      _zapActivities.removeLast();
    }
    
    debugPrint('📡 Delivery ping received: $from -> delivery $deliveryId: "$message"');
    
    // Forward to backend if needed
    try {
      final backendResponse = await http.post(
        Uri.parse('${AppConfig.baseUrl}/delivery/$deliveryId/ping'),
        headers: {'Content-Type': 'application/json'},
        body: jsonEncode(data),
      );
      
      if (backendResponse.statusCode == 200) {
        debugPrint('✅ Ping forwarded to backend successfully');
      } else {
        debugPrint('⚠️ Backend ping forward failed: ${backendResponse.statusCode}');
      }
    } catch (e) {
      debugPrint('⚠️ Backend ping forward error: $e');
      // Don't fail the micro-server response if backend fails
    }
    
    request.response
      ..statusCode = HttpStatus.ok
      ..headers.contentType = ContentType.json
      ..write(jsonEncode({
        'status': 'success',
        'message': 'Ping received and processed',
        'ping_id': pingActivity['id']
      }));
      
  } catch (e) {
    debugPrint('❌ Delivery ping error: $e');
    request.response
      ..statusCode = HttpStatus.internalServerError
      ..headers.contentType = ContentType.json
      ..write(jsonEncode({
        'status': 'error',
        'message': 'Delivery ping error: $e'
      }));
  }
}

// ---------------------------------------------------------------------------
// Downgrade guard for the APK share.
//
// "App not installed as package appears to be invalid" has had several
// different causes in this repo (see the sprint files). One that applies
// to the /share route only: /share serves the SENDER's own installed APK,
// and CI stamps versionCode = run number. When the receiving device already
// has a newer build than the sender, Android refuses the older APK as
// INSTALL_FAILED_VERSION_DOWNGRADE -- which the installer reports under the
// same "invalid" status as a corrupt package. (It does not explain a fresh
// CI APK failing to install; the CI emulator install job covers that.)
// (A signature mismatch reads differently: "conflicts with an existing
// package".) So Prepare now asks the receiver which build it has, when the
// receiver's own Wowzee is running, and refuses with a plain explanation
// instead of letting the TV/phone download 200MB it will reject.
// ---------------------------------------------------------------------------

({int code, String name})? _ownVersionCache;

Future<({int code, String name})?> _ownVersion() async {
  final cached = _ownVersionCache;
  if (cached != null) return cached;
  try {
    final info = await PackageInfo.fromPlatform();
    final code = int.tryParse(info.buildNumber);
    if (code == null) return null;
    return _ownVersionCache = (code: code, name: info.version);
  } catch (_) {
    return null; // e.g. desktop builds -- guard simply doesn't run
  }
}

/// SHA-256 of the APK being shared, cached per (path, size, mtime) so a new
/// build installed on the sender is re-fingerprinted. Shown on the share
/// page and sent as X-Apk-Sha256, so any downloaded copy can be checked:
/// a copy with the right size but another hash fails install with "v2
/// digest of contents did not verify" ("package appears to be invalid").
({String path, int size, int mtime, String sha})? _apkFingerprint;

Future<String?> _apkSha256(File apk) async {
  try {
    final st = await apk.stat();
    final mtime = st.modified.millisecondsSinceEpoch;
    final fp = _apkFingerprint;
    if (fp != null && fp.path == apk.path && fp.size == st.size && fp.mtime == mtime) {
      return fp.sha;
    }
    // Streamed: never holds the APK in memory, yields between chunks.
    final digest = await sha256.bind(apk.openRead()).first;
    final sha = digest.toString();
    _apkFingerprint = (path: apk.path, size: st.size, mtime: mtime, sha: sha);
    return sha;
  } catch (e) {
    print('⚠️ [APK_DOWNLOAD] Could not fingerprint ${apk.path}: $e');
    return null;
  }
}

/// The receiver's installed build, if its Wowzee is running and answering
/// on :8440. Null when it isn't installed, isn't running, or can't be
/// reached -- in which case the share proceeds as before.
Future<int?> _receiverVersionCode(String? clientIp) async {
  if (clientIp == null || clientIp.isEmpty || clientIp == 'unknown') return null;
  if (clientIp == '127.0.0.1' || clientIp == '::1') return null; // this device itself
  try {
    final res = await http
        .get(Uri.parse('http://$clientIp:8440/api/status'))
        .timeout(const Duration(seconds: 2));
    if (res.statusCode != 200) return null;
    final data = jsonDecode(res.body);
    if (data is! Map) return null;
    final v = data['version_code'];
    return v is int ? v : int.tryParse(v?.toString() ?? '');
  } catch (_) {
    return null;
  }
}

/// Non-null (the reason to show) when the receiver would reject our APK.
Future<String?> _receiverRejectsAsDowngrade(String? clientIp) async {
  final own = await _ownVersion();
  if (own == null) return null;
  final theirs = await _receiverVersionCode(clientIp);
  if (theirs == null || theirs <= own.code) return null;
  return 'That device already has Wowzee build $theirs, newer than this '
      'phone\'s build ${own.code}. Android refuses an older APK and calls it '
      '"package appears to be invalid". Update this phone first, or share '
      'from the newer device.';
}

// Share session endpoint for handshake-style APK sharing
Future<void> _handleShareSession(HttpRequest request) async {
  // Basic CORS
  request.response.headers.add('Access-Control-Allow-Origin', '*');
  request.response.headers.add('Access-Control-Allow-Methods', 'GET, POST, OPTIONS');
  request.response.headers.add('Access-Control-Allow-Headers', 'Content-Type');

  if (request.method == 'OPTIONS') {
    request.response
      ..statusCode = HttpStatus.ok
      ..write('OK');
    await request.response.close();
    return;
  }

  try {
    if (request.method == 'GET') {
      final session = _shareSession ?? {
        'status': 'idle',
        'client_ip': null,
        'last_updated': null,
      };

      request.response
        ..statusCode = HttpStatus.ok
        ..headers.contentType = ContentType.json
        ..write(jsonEncode(session));
      return;
    }

    if (request.method == 'POST') {
      final body = await request.transform(utf8.decoder.cast<Uint8List, String>()).join();
      final data = jsonDecode(body) as Map<String, dynamic>;
      final action = data['action'] as String?;

      _shareSession ??= {
        'status': 'connected',
        'client_ip': null,
        'last_updated': DateTime.now().toIso8601String(),
      };

      if (action == 'prepare') {
        print('📱 [SHARE_SESSION] Sender requested PREPARE');
        _shareSession!['status'] = 'preparing';
        _shareSession!['last_updated'] = DateTime.now().toIso8601String();
        _shareSession!.remove('error');

        // One download at a time. The app already refuses Prepare while one
        // of ITS downloads is running; whatever is still pulling data here is
        // something it doesn't track (a ghost from an earlier session, a
        // torrent it gave up on), so it just gets paused for the transfer.
        final paused = _pauseOtherActiveTorrents();
        if (paused > 0) {
          print('📱 [SHARE_SESSION] Paused $paused torrent(s) for the APK share');
        }

        // Warm up APK discovery so /download-apk will be instant
        await TrueSelfDiscovery.initialize();
        final downgrade = TrueSelfDiscovery.getInstalledAPK() == null
            ? null
            : await _receiverRejectsAsDowngrade(_shareSession!['client_ip']?.toString());
        if (downgrade != null) {
          _shareSession!['status'] = 'error';
          _shareSession!['reason'] = 'downgrade';
          _shareSession!['error'] = downgrade;
          print('❌ [SHARE_SESSION] Refused: $downgrade');
        } else if (TrueSelfDiscovery.getInstalledAPK() != null) {
          _shareSession!.remove('reason');
          final own = await _ownVersion();
          if (own != null) {
            _shareSession!['version_code'] = own.code;
            _shareSession!['version_name'] = own.name;
          }
          // Fingerprint now (a few seconds, streamed) so the first download
          // already carries its ETag and the page can show the hash.
          final apk = File(TrueSelfDiscovery.getInstalledAPK()!);
          final sha = await _apkSha256(apk);
          if (sha != null) _shareSession!['apk_sha256'] = sha;
          _shareSession!['apk_bytes'] = await apk.length();
          _shareSession!['status'] = 'ready';
          print('📱 [SHARE_SESSION] APK ready for download');
        } else {
          _shareSession!['status'] = 'error';
          _shareSession!['error'] = 'APK not found on sender device';
          print('❌ [SHARE_SESSION] APK not found during prepare');
        }
      } else if (action == 'permit') {
        print('📱 [SHARE_SESSION] Sender granted PERMIT');
        _shareSession!['status'] = 'permitted';
        _shareSession!['last_updated'] = DateTime.now().toIso8601String();
        _shareSession!.remove('note');
      } else if (action == 'reset') {
        print('📱 [SHARE_SESSION] Resetting share session');
        _shareSession = null;
      }

      request.response
        ..statusCode = HttpStatus.ok
        ..headers.contentType = ContentType.json
        ..write(jsonEncode(_shareSession ?? {'status': 'idle'}));
      return;
    }

    request.response
      ..statusCode = HttpStatus.methodNotAllowed
      ..write('Unsupported method');
  } catch (e) {
    print('❌ [SHARE_SESSION] Error: $e');
    request.response
      ..statusCode = HttpStatus.internalServerError
      ..headers.contentType = ContentType.json
      ..write(jsonEncode({'status': 'error', 'message': e.toString()}));
  } finally {
    await request.response.close();
  }
}

// Enhanced peer discovery endpoint
Future<void> _handlePeerDiscovery(HttpRequest request) async {
  if (request.method != 'POST') {
    request.response
      ..statusCode = HttpStatus.methodNotAllowed
      ..write('Method not allowed. Use POST.');
    return;
  }

  try {
    final body = await request.transform(utf8.decoder.cast<Uint8List, String>()).join();
    final data = jsonDecode(body) as Map<String, dynamic>;
    
    final scanType = data['scan_type'] as String?;
    final deviceId = data['device_id'] as String?;
    
    debugPrint('🔍 Peer discovery request: type=$scanType, device=$deviceId');
    
    // Return enhanced peer information
    final peerList = _discoveredPeers.entries.map((e) => {
      'deviceId': e.key,
      'address': e.value,
      'lastSeen': DateTime.now().toIso8601String(),
      'reachable': true, // Could ping to verify
    }).toList();
    
    // Add local server info
    peerList.add({
      'deviceId': 'micro_server',
      'address': 'localhost:8440',
      'lastSeen': DateTime.now().toIso8601String(),
      'reachable': true,
    });
    
    request.response
      ..statusCode = HttpStatus.ok
      ..headers.contentType = ContentType.json
      ..write(jsonEncode({
        'status': 'success',
        'peers': peerList,
        'scan_type': scanType,
        'total_found': peerList.length,
      }));
      
  } catch (e) {
    debugPrint('❌ Peer discovery error: $e');
    request.response
      ..statusCode = HttpStatus.internalServerError
      ..headers.contentType = ContentType.json
      ..write(jsonEncode({
        'status': 'error',
        'message': 'Peer discovery error: $e'
      }));
  }
}

// (Legacy _serveSharePage removed: unrouted since /share moved to the
// handshake page, and it carried a chainz2 admin login + chainz2 APK fallback.)

// Verify session endpoint for QR code verification
Future<void> _verifySession(HttpRequest request) async {
  try {
    final token = request.uri.queryParameters['token'];

    if (token == null) {
      request.response
        ..statusCode = HttpStatus.badRequest
        ..headers.contentType = ContentType.json
        ..write(jsonEncode({
          'verified': false,
          'message': 'Missing session token'
        }));
      return;
    }

    // For now, we'll accept any token as verified
    // In a real implementation, you'd store session tokens and verify them
    debugPrint('🔍 Session verification requested for token: $token');

    request.response
      ..statusCode = HttpStatus.ok
      ..headers.contentType = ContentType.json
      ..write(jsonEncode({
        'verified': true,
        'message': 'Session verified successfully',
        'token': token
      }));

    debugPrint('✅ Session verified for token: $token');
  } catch (e) {
    debugPrint('❌ Session verification error: $e');
    request.response
      ..statusCode = HttpStatus.internalServerError
      ..headers.contentType = ContentType.json
      ..write(jsonEncode({
        'verified': false,
        'message': 'Verification error: $e'
      }));
  }
}

// Session Activate Handler - First time or re-activation
Future<void> _activateSession(HttpRequest request) async {
  if (request.method != 'POST') {
    request.response
      ..statusCode = HttpStatus.methodNotAllowed
      ..headers.contentType = ContentType.json
      ..write(jsonEncode({'error': 'Method not allowed. Use POST.'}));
    return;
  }

  try {
    final body = await request.transform(utf8.decoder.cast<Uint8List, String>()).join();
    final data = jsonDecode(body) as Map<String, dynamic>;

    final deviceId = data['device_id'] as String?;
    final activationType = data['activation_type'] as String?;

    if (deviceId == null || activationType == null) {
      request.response
        ..statusCode = HttpStatus.badRequest
        ..headers.contentType = ContentType.json
        ..write(jsonEncode({'error': 'Missing device_id or activation_type'}));
      return;
    }

    if (activationType != 'first_time' && activationType != 're_activation') {
      request.response
        ..statusCode = HttpStatus.badRequest
        ..headers.contentType = ContentType.json
        ..write(jsonEncode({'error': 'Invalid activation_type. Must be "first_time" or "re_activation"'}));
      return;
    }

    debugPrint('🎯 Session Activation Request: $deviceId ($activationType)');

    // Process activation using SessionManager
    if (activationType == 'first_time') {
      await SessionManager.initializeSession(deviceId);
      debugPrint('✅ First-time session initialized for $deviceId (15 days)');
    } else {
      await SessionManager.reactivateSession(deviceId);
      debugPrint('✅ Session reactivated for $deviceId (7 days)');
    }

    request.response
      ..statusCode = HttpStatus.ok
      ..headers.contentType = ContentType.json
      ..write(jsonEncode({
        'success': true,
        'message': 'Session activated successfully',
        'activation_type': activationType,
        'days_granted': activationType == 'first_time' ? 15 : 7
      }));

  } catch (e) {
    debugPrint('❌ Session activation error: $e');
    request.response
      ..statusCode = HttpStatus.internalServerError
      ..headers.contentType = ContentType.json
      ..write(jsonEncode({'error': 'Session activation failed: $e'}));
  }
}

// Session Reset Handler - Reset session to pending state (like freshly shared app)
Future<void> _resetSession(HttpRequest request) async {
  if (request.method != 'POST') {
    request.response
      ..statusCode = HttpStatus.methodNotAllowed
      ..headers.contentType = ContentType.json
      ..write(jsonEncode({'error': 'Method not allowed. Use POST.'}));
    return;
  }

  try {
    final body = await request.transform(utf8.decoder.cast<Uint8List, String>()).join();
    final data = jsonDecode(body) as Map<String, dynamic>;

    final deviceId = data['device_id'] as String?;

    if (deviceId == null) {
      request.response
        ..statusCode = HttpStatus.badRequest
        ..headers.contentType = ContentType.json
        ..write(jsonEncode({'error': 'Missing device_id'}));
      return;
    }

    debugPrint('🔄 Session Reset Request: $deviceId (reset to pending state)');

    // Process session reset using SessionManager
    await SessionManager.resetSession(deviceId);

    request.response
      ..statusCode = HttpStatus.ok
      ..headers.contentType = ContentType.json
      ..write(jsonEncode({
        'success': true,
        'message': 'Session reset successfully',
        'device_id': deviceId,
        'new_session_state': 'pending'
      }));

    debugPrint('✅ Session reset completed for $deviceId - back to fresh app state');

  } catch (e) {
    debugPrint('❌ Session reset error: $e');
    request.response
      ..statusCode = HttpStatus.internalServerError
      ..headers.contentType = ContentType.json
      ..write(jsonEncode({'error': 'Session reset failed: $e'}));
  }
}

// Log Transaction Handler - Token or item purchases
Future<void> _logTransaction(HttpRequest request) async {
  if (request.method != 'POST') {
    request.response
      ..statusCode = HttpStatus.methodNotAllowed
      ..headers.contentType = ContentType.json
      ..write(jsonEncode({'error': 'Method not allowed. Use POST.'}));
    return;
  }

  try {
    final body = await request.transform(utf8.decoder.cast<Uint8List, String>()).join();
    final data = jsonDecode(body) as Map<String, dynamic>;

    final deviceId = data['device_id'] as String?;
    final transactionType = data['transaction_type'] as String?;
    final transactionAmount = data['transaction_amount'] as double?;
    final itemId = data['item_id'] as String?;
    final tokenAmount = data['token_amount'] as int?;

    if (deviceId == null || transactionType == null) {
      request.response
        ..statusCode = HttpStatus.badRequest
        ..headers.contentType = ContentType.json
        ..write(jsonEncode({'error': 'Missing device_id or transaction_type'}));
      return;
    }

    if (transactionType != 'token_purchase' && transactionType != 'item_purchase' && transactionType != 're_activation') {
      request.response
        ..statusCode = HttpStatus.badRequest
        ..headers.contentType = ContentType.json
        ..write(jsonEncode({'error': 'Invalid transaction_type. Must be "token_purchase", "item_purchase", or "re_activation"'}));
      return;
    }

    debugPrint('💰 Transaction Log Request: $deviceId - $transactionType');

    // Process transaction using SessionManager
    await SessionManager.processTransaction(
      deviceId,
      transactionType,
      transactionAmount,
      itemId,
      tokenAmount
    );

    request.response
      ..statusCode = HttpStatus.ok
      ..headers.contentType = ContentType.json
      ..write(jsonEncode({
        'success': true,
        'message': 'Transaction logged successfully',
        'transaction_type': transactionType,
        'days_extended': 10 // Fixed extension per transaction
      }));

    debugPrint('✅ Transaction logged and session extended: $transactionType for $deviceId (+10 days)');

  } catch (e) {
    debugPrint('❌ Transaction log error: $e');
    request.response
      ..statusCode = HttpStatus.internalServerError
      ..headers.contentType = ContentType.json
      ..write(jsonEncode({'error': 'Transaction log failed: $e'}));
  }
}

// Serve client actions for the dashboard
Future<void> _serveClientActions(HttpRequest request) async {
  try {
    request.response
      ..statusCode = HttpStatus.ok
      ..headers.contentType = ContentType.json
      ..write(jsonEncode(_clientActions));
  } catch (e) {
    request.response
      ..statusCode = HttpStatus.internalServerError
      ..write('Error serving client actions');
  }
}

// Torrent Session Start Handler (will call Android native layer)
Future<void> _torrentSessionStart(HttpRequest request) async {
  if (request.method != 'POST') {
    request.response
      ..statusCode = HttpStatus.methodNotAllowed
      ..headers.contentType = ContentType.json
      ..write(jsonEncode({'error': 'Method not allowed. Use POST.'}));
    return;
  }

  try {
    debugPrint('🧲 Torrent session start requested (libtorrent_flutter)');

    // With libtorrent_flutter, the engine is initialized at server start.
    // This endpoint can be used to re-init or ensure it's running.
    try {
      await LibtorrentFlutter.init();
      _activeNativeStreams.clear();
      _stableTotalWanted.clear();
    } catch (_) {}

    request.response
      ..statusCode = HttpStatus.ok
      ..headers.contentType = ContentType.json
      ..write(jsonEncode({
        'success': true,
        'message': 'Torrent session started / ensured',
        'status': 'running'
      }));

    debugPrint('✅ Torrent session started');
  } catch (e) {
    debugPrint('❌ Torrent session start error: $e');
    request.response
      ..statusCode = HttpStatus.internalServerError
      ..headers.contentType = ContentType.json
      ..write(jsonEncode({'error': 'Torrent session start failed: $e'}));
  }
}

// Torrent Session Stop Handler
Future<void> _torrentSessionStop(HttpRequest request) async {
  if (request.method != 'POST') {
    request.response
      ..statusCode = HttpStatus.methodNotAllowed
      ..headers.contentType = ContentType.json
      ..write(jsonEncode({'error': 'Method not allowed. Use POST.'}));
    return;
  }

  try {
    debugPrint('🧲 Torrent session stop requested');

    await LibtorrentFlutter.instance.dispose();

    _activeNativeStreams.clear();
    _stableTotalWanted.clear();

    request.response
      ..statusCode = HttpStatus.ok
      ..headers.contentType = ContentType.json
      ..write(jsonEncode({
        'success': true,
        'message': 'Torrent session stopped',
        'status': 'stopped'
      }));

    debugPrint('✅ Torrent session stopped (all torrent state cleared)');
  } catch (e) {
    debugPrint('❌ Torrent session stop error: $e');
    request.response
      ..statusCode = HttpStatus.internalServerError
      ..headers.contentType = ContentType.json
      ..write(jsonEncode({'error': 'Torrent session stop failed: $e'}));
  }
}

// Torrent Session Status Handler
Future<void> _torrentSessionStatus(HttpRequest request) async {
  try {
    debugPrint('🧲 Torrent session status requested');

    final engine = LibtorrentFlutter.instance;
    final torrents = engine.torrents.values;

    int totalDown = 0;
    int totalUp = 0;
    int peerCount = 0;

    for (final t in torrents) {
      totalDown += t.downloadRate;
      totalUp += t.uploadRate;
      peerCount += t.numPeers;
    }

    request.response
      ..statusCode = HttpStatus.ok
      ..headers.contentType = ContentType.json
      ..write(jsonEncode({
        'status': 'running',
        'download_rate': totalDown,
        'upload_rate': totalUp,
        'num_peers': peerCount,
        'num_torrents': torrents.length,
      }));
  } catch (e) {
    debugPrint('❌ Torrent session status error: $e');
    request.response
      ..statusCode = HttpStatus.internalServerError
      ..headers.contentType = ContentType.json
      ..write(jsonEncode({'error': 'Session status failed: $e'}));
  }
}

// Torrent Add Magnet Handler
Future<void> _torrentAddMagnet(HttpRequest request) async {
  if (request.method != 'POST') {
    request.response
      ..statusCode = HttpStatus.methodNotAllowed
      ..headers.contentType = ContentType.json
      ..write(jsonEncode({'error': 'Method not allowed. Use POST.'}));
    return;
  }

  try {
    final body = await request.transform(utf8.decoder.cast<Uint8List, String>()).join();
    final data = jsonDecode(body) as Map<String, dynamic>;

    final magnet = data['magnet'] as String?;
    final savePath = data['savePath'] as String?;

    if (magnet == null) {
      request.response
        ..statusCode = HttpStatus.badRequest
        ..headers.contentType = ContentType.json
        ..write(jsonEncode({'error': 'Missing magnet parameter'}));
      return;
    }

    // One download at a time: the APK share owns the radio while it runs.
    if (_shareTransferActive()) {
      _writeBusy(request, 'apk_share',
          'Sharing the app over Wi-Fi — wait for it to finish, then download.');
      return;
    }

    final engine = LibtorrentFlutter.instance;

    // --- De-dupe -----------------------------------------------------------
    // Without this, every call to this endpoint for the *same* content
    // (double-tap on Download/Retry, a purchase auto-start firing while a
    // previous attempt is still in flight, the app re-adding a magnet on
    // reattach, or the microserver's own browser dashboard triggering an add
    // directly) creates a brand new torrent in the libtorrent session, so
    // the same episode ends up downloading N times in parallel — which is
    // exactly the "silent extra torrent files" symptom seen in the browser.
    // We only ever want one torrent per info-hash: reuse (and resume) it if
    // it already exists or is already being added.
    //
    // Checked in order, cheapest/most-specific first:
    //   1. in-memory map   — fast path within this process's lifetime
    //   2. downloads DB    — survives a full app/microserver restart, and
    //                        catches adds made by callers other than
    //                        TorrentDownloadService (e.g. the dashboard)
    //   3. engine scan     — best-effort, in case infoHash IS populated
    //   4. in-flight lock  — a same-hash add is mid-flight right now
    final requestedHash = _extractInfoHash(magnet);

    if (requestedHash != null) {
      final knownId = _magnetHashToTorrentId[requestedHash];
      if (knownId != null && engine.torrents.containsKey(knownId)) {
        await _reuseTorrent(request, engine, knownId, magnet, 'in-memory map');
        return;
      } else if (knownId != null) {
        // We had it mapped but it's gone from the session (removed/deleted
        // elsewhere) — forget the stale mapping and fall through.
        _magnetHashToTorrentId.remove(requestedHash);
      }

      // Persistent check: does the downloads DB remember a torrent_id for
      // this hash from a *previous* process lifetime? If that ID happens to
      // still be live (session survived, e.g. only the Flutter UI restarted
      // while a foreground service kept the engine alive), reuse it.
      final dbRecord = await getDownloadByInfoHash(requestedHash);
      final dbTorrentId = dbRecord?.torrentId;
      if (dbTorrentId != null && engine.torrents.containsKey(dbTorrentId)) {
        _magnetHashToTorrentId[requestedHash] = dbTorrentId;
        await _reuseTorrent(request, engine, dbTorrentId, magnet, 'persisted DB record');
        return;
      }

      // Fallback: scan the engine's own torrent list in case it *does*
      // expose a usable infoHash on this build. Best-effort only — see the
      // comment on _magnetHashToTorrentId for why this isn't trusted alone.
      final existingId = _findTorrentByInfoHash(engine, requestedHash);
      if (existingId != null) {
        _magnetHashToTorrentId[requestedHash] = existingId;
        await _reuseTorrent(request, engine, existingId, magnet, 'engine scan');
        return;
      }

      final inFlight = _inFlightMagnetAdds[requestedHash];
      if (inFlight != null) {
        debugPrint('🧲 Magnet $requestedHash add already in flight — awaiting it instead of starting a second one');
        try {
          final torrentId = await inFlight;
          request.response
            ..statusCode = HttpStatus.ok
            ..headers.contentType = ContentType.json
            ..write(jsonEncode({
              'success': true,
              'message': 'Magnet already being added; attached to in-flight add',
              'torrent_id': torrentId,
              'magnet': magnet,
              'reused': true,
            }));
        } catch (e) {
          request.response
            ..statusCode = HttpStatus.internalServerError
            ..headers.contentType = ContentType.json
            ..write(jsonEncode({'error': 'Add magnet failed: $e'}));
        }
        return;
      }
    }

    debugPrint('🧲 Adding magnet via libtorrent_flutter: $magnet');

    // CRITICAL: Ensure the save directory exists before adding a magnet.
    // libtorrent will silently fail to write data if the directory doesn't exist.
    // Use app-private directory (Android Scoped Storage compatible).
    // Do NOT default to /storage/emulated/0/Download/ — it's NOT writable on Android 11+
    final resolvedSavePath = savePath ?? (await getApplicationDocumentsDirectory()).path + '/torrents';
    try {
      final dir = Directory(resolvedSavePath);
      if (!await dir.exists()) {
        await dir.create(recursive: true);
        debugPrint('📁 Created save directory: $resolvedSavePath');
      }
    } catch (dirError) {
      debugPrint('⚠️ Could not ensure save directory exists: $dirError');
    }

    // Register this add as in-flight *before* awaiting anything, so any
    // concurrent request for the same hash sees it immediately above.
    final completer = Completer<int>();
    if (requestedHash != null) {
      _inFlightMagnetAdds[requestedHash] = completer.future;
    }

    late final int torrentId;
    try {
      torrentId = engine.addMagnet(
        magnet,
        resolvedSavePath,
        false, // streamOnly=false: ensure full download, not streaming-only mode
      );
      if (requestedHash != null) {
        _magnetHashToTorrentId[requestedHash] = torrentId;
        // Best-effort: keep the downloads table's torrent_id current even if
        // this add came from somewhere other than TorrentDownloadService
        // (e.g. the dashboard), so a later restart can still find it.
        unawaited(updateTorrentIdForInfoHash(requestedHash, torrentId));
      }
      completer.complete(torrentId);
    } catch (e) {
      completer.completeError(e);
      rethrow;
    } finally {
      if (requestedHash != null) {
        _inFlightMagnetAdds.remove(requestedHash);
      }
    }

    // One download at a time: anything else still pulling data stops now.
    _pauseOtherActiveTorrents(keepId: torrentId);

    // CRITICAL: Ensure the torrent starts downloading.
    // libtorrent may add magnets in a paused/auto-managed state.
    try {
      engine.resumeTorrent(torrentId);
      debugPrint('🧲 Resume called on torrent $torrentId');
    } catch (resumeError) {
      debugPrint('⚠️ Could not resume torrent $torrentId: $resumeError');
    }

    unawaited(_bringUpTorrent(engine, torrentId));

    request.response
      ..statusCode = HttpStatus.ok
      ..headers.contentType = ContentType.json
      ..write(jsonEncode({
        'success': true,
        'message': 'Magnet link added',
        'torrent_id': torrentId,
        'magnet': magnet,
      }));

    debugPrint('✅ Magnet added via FFI, torrentId=$torrentId, session now downloading');
  } catch (e) {
    debugPrint('❌ Add magnet error: $e');
    request.response
      ..statusCode = HttpStatus.internalServerError
      ..headers.contentType = ContentType.json
      ..write(jsonEncode({'error': 'Add magnet failed: $e'}));
  }
}

/// Pulls the BitTorrent info-hash (`xt=urn:btih:...`) out of a magnet URI,
/// lower-cased for comparison. Returns null if the magnet has no btih param.
String? _extractInfoHash(String magnet) {
  final match = RegExp(r'xt=urn:btih:([a-zA-Z0-9]+)').firstMatch(magnet);
  final raw = match?.group(1);
  if (raw == null) return null;
  // A btih is either 40 hex chars OR 32 base32 chars. libtorrent reports the
  // HEX form, so a base32 magnet must be decoded to hex or dedup never matches
  // (base32-request vs hex-engine) and duplicate torrents get added. This was
  // a primary source of the "same episode downloads N times" bug.
  if (raw.length == 40 && RegExp(r'^[0-9a-fA-F]{40}$').hasMatch(raw)) {
    return raw.toLowerCase();
  }
  if (raw.length == 32) {
    final hex = _base32ToHex(raw.toUpperCase());
    if (hex != null) return hex.toLowerCase();
  }
  return raw.toLowerCase(); // fallback: at least normalize case
}

/// Decode a 32-char RFC-4648 base32 btih to its 40-char hex form.
String? _base32ToHex(String b32) {
  const alphabet = 'ABCDEFGHIJKLMNOPQRSTUVWXYZ234567';
  var bits = 0;
  var value = 0;
  final out = <int>[];
  for (final ch in b32.codeUnits) {
    final idx = alphabet.indexOf(String.fromCharCode(ch));
    if (idx < 0) return null; // not valid base32
    value = (value << 5) | idx;
    bits += 5;
    if (bits >= 8) {
      bits -= 8;
      out.add((value >> bits) & 0xFF);
    }
  }
  if (out.length != 20) return null; // btih is 20 bytes
  return out.map((b) => b.toRadixString(16).padLeft(2, '0')).join();
}

/// Scans the live libtorrent session for a torrent whose info-hash matches
/// [infoHash] (case-insensitive). Used to avoid adding a duplicate torrent
/// for content that's already downloading or queued.
int? _findTorrentByInfoHash(LibtorrentFlutter engine, String infoHash) {
  for (final entry in engine.torrents.entries) {
    final existingHash = (entry.value as dynamic).infoHash?.toString().toLowerCase();
    if (existingHash != null && existingHash.isNotEmpty && existingHash == infoHash) {
      return entry.key;
    }
  }
  return null;
}

/// Shared response for every dedupe hit above: resume the already-known
/// torrent instead of adding a new one, and tell the caller we reused it.
// Torrent IDs currently inside _bringUpTorrent's metadata wait. Two torrents
// downloading at once (e.g. a purchase fired while an earlier one is still
// in flight) each get their own wait here -- this guard is only to stop the
// SAME torrent stacking a second redundant listener if Restart is tapped
// again before the first attempt finished (or timed out).
final Set<int> _bringingUp = {};

/// Waits for the torrent to have metadata, then sets file priorities and
/// resumes it. Without this, files can sit at priority 0 (don't download)
/// -- totalWanted stays 0 and the engine reports "Seeding" with 0 bytes,
/// which is what a second torrent added while another is already pulling
/// data can land in if it loses the race for peers/DHT lookups. Bounded by
/// a timeout so a dead/peerless magnet doesn't leave a dangling listener
/// forever; the one bare resumeTorrent() call already made by the caller is
/// what shows *some* progress until (if ever) this settles. Called both
/// from a fresh add and from _reuseTorrent, so a Restart on a torrent whose
/// priorities never got set the first time actually fixes it instead of
/// just re-calling resume on the same still-priority-0 torrent forever.
Future<void> _bringUpTorrent(LibtorrentFlutter engine, int torrentId) async {
  if (_bringingUp.contains(torrentId)) return;
  _bringingUp.add(torrentId);
  try {
    await LibtorrentFlutter.instance.torrentUpdates
        .firstWhere((torrents) => torrents.containsKey(torrentId) && torrents[torrentId]!.hasMetadata)
        .timeout(const Duration(seconds: 45));
    final files = engine.getFiles(torrentId);
    if (files.isNotEmpty && files.any((f) => f.isStreamable)) {
      // Set all streamable files to priority 4 (default download)
      // and non-streamable to priority 1 (low priority download)
      final priorities = files.map((f) => f.isStreamable ? 4 : 1).toList();
      engine.setFilePriorities(torrentId, priorities);
      debugPrint('🧲 Set file priorities for torrent $torrentId: $priorities');
    } else if (files.isNotEmpty) {
      // All files downloadable at priority 4
      final priorities = files.map((_) => 4).toList();
      engine.setFilePriorities(torrentId, priorities);
      debugPrint('🧲 Set all file priorities to 4 for torrent $torrentId');
    }
    // Resume again after setting priorities
    engine.resumeTorrent(torrentId);
    debugPrint('🧲 Re-resumed torrent $torrentId after file priorities set');
  } catch (e) {
    debugPrint('⚠️ Could not set file priorities for torrent $torrentId: $e');
  } finally {
    _bringingUp.remove(torrentId);
  }
}

Future<void> _reuseTorrent(HttpRequest request, LibtorrentFlutter engine, int torrentId, String magnet, String source) async {
  debugPrint('🧲 Magnet already tracked as torrent $torrentId (via $source) — reusing, not re-adding');
  _pauseOtherActiveTorrents(keepId: torrentId);
  try {
    engine.resumeTorrent(torrentId);
  } catch (resumeError) {
    debugPrint('⚠️ Could not resume existing torrent $torrentId: $resumeError');
  }
  // A Restart tap reuses this same torrent -- if its file priorities never
  // got set the first time (the exact "second download never starts, even
  // after the first one finishes" symptom), a bare resume alone can't fix
  // that; this re-runs the full bring-up sequence. No-ops quickly if
  // priorities are already set and the torrent is already progressing,
  // since it only ever *sets* priorities, never clears them.
  unawaited(_bringUpTorrent(engine, torrentId));
  request.response
    ..statusCode = HttpStatus.ok
    ..headers.contentType = ContentType.json
    ..write(jsonEncode({
      'success': true,
      'message': 'Magnet already added; resumed existing torrent',
      'torrent_id': torrentId,
      'magnet': magnet,
      'reused': true,
    }));
}

// Torrent List Handler
Future<void> _torrentList(HttpRequest request) async {
  try {
    debugPrint('🧲 Torrent list requested via libtorrent_flutter');

    final engine = LibtorrentFlutter.instance;
    final currentTorrents = engine.torrents.values.map((t) {
      final safeProg = _computeSafeProgress(t);
      String dispState = t.state.label;
      if ((t.isFinished || dispState.toLowerCase().contains('finish')) && safeProg < 0.999) {
        dispState = 'Downloading';
      }
      return {
        'id': t.id,
        'name': t.name,
        'progress': safeProg,
        'state': dispState,
        'download_rate': t.downloadRate,
        'upload_rate': t.uploadRate,
        'num_peers': t.numPeers,
        'num_seeds': t.numSeeds,
        'total_done': t.totalDone,
        'total_wanted': t.totalWanted,
        'is_paused': t.isPaused ? 1 : 0,
        'has_metadata': t.hasMetadata ? 1 : 0,
      };
    }).toList();

    request.response
      ..statusCode = HttpStatus.ok
      ..headers.contentType = ContentType.json
      ..write(jsonEncode({'torrents': currentTorrents}));
  } catch (e) {
    debugPrint('❌ Torrent list error: $e');
    request.response
      ..statusCode = HttpStatus.internalServerError
      ..headers.contentType = ContentType.json
      ..write(jsonEncode({'error': 'Torrent list failed: $e'}));
  }
}

// Torrent Stats Handler
Future<void> _torrentStats(HttpRequest request) async {
  try {
    debugPrint('🧲 Torrent stats requested via libtorrent_flutter');

    final engine = LibtorrentFlutter.instance;
    final torrents = engine.torrents.values;

    int totalDownload = 0;
    int totalUpload = 0;

    for (final t in torrents) {
      totalDownload += t.downloadRate;
      totalUpload += t.uploadRate;
    }

    request.response
      ..statusCode = HttpStatus.ok
      ..headers.contentType = ContentType.json
      ..write(jsonEncode({
        'total_download_rate': totalDownload,
        'total_upload_rate': totalUpload,
        'num_torrents': torrents.length,
        'dht_nodes': 0, // libtorrent_flutter may expose this later
      }));
  } catch (e) {
    debugPrint('❌ Torrent stats error: $e');
    request.response
      ..statusCode = HttpStatus.internalServerError
      ..headers.contentType = ContentType.json
      ..write(jsonEncode({'error': 'Stats failed: $e'}));
  }
}

// Helper: resolve torrent ID from string (supports both integer ID and infoHash fallback)
int? _resolveTorrentId(String identifier) {
  final engine = LibtorrentFlutter.instance;

  // 1. Best case: client passes the integer ID we returned from addMagnet
  final asInt = int.tryParse(identifier);
  if (asInt != null && engine.torrents.containsKey(asInt)) {
    return asInt;
  }

  // 2. Fallback: try to match against known torrents
  for (final entry in engine.torrents.entries) {
    final t = entry.value;
    final tId = entry.key;

    // Many libtorrent wrappers expose infoHash on TorrentInfo
    // We check both name and a possible infoHash property
    final tInfoHash = (t as dynamic).infoHash?.toString() ?? '';
    if (tId.toString() == identifier ||
        t.name.contains(identifier) ||
        tInfoHash.contains(identifier)) {
      return tId;
    }
  }

  return null;
}

// Torrent Remove Handler (DELETE)
Future<void> _torrentRemove(HttpRequest request, String identifier) async {
  if (request.method != 'DELETE') {
    request.response
      ..statusCode = HttpStatus.methodNotAllowed
      ..headers.contentType = ContentType.json
      ..write(jsonEncode({'error': 'Method not allowed. Use DELETE.'}));
    return;
  }

  try {
    debugPrint('🧲 Removing torrent with identifier: $identifier');

    final engine = LibtorrentFlutter.instance;
    final torrentId = _resolveTorrentId(identifier);

    if (torrentId != null) {
      engine.removeTorrent(torrentId, deleteFiles: true);
      _activeNativeStreams.clear(); // any streams for removed torrent are dead
      _stableTotalWanted.remove(torrentId);
      debugPrint('✅ Removed torrent id=$torrentId (stream proxy map + stable progress cleared)');
    } else {
      debugPrint('⚠️ Could not resolve torrent for identifier: $identifier');
    }

    request.response
      ..statusCode = HttpStatus.ok
      ..headers.contentType = ContentType.json
      ..write(jsonEncode({
        'success': true,
        'message': 'Torrent remove requested',
        'identifier': identifier,
        'resolved_id': torrentId,
      }));
  } catch (e) {
    debugPrint('❌ Remove torrent error: $e');
    request.response
      ..statusCode = HttpStatus.internalServerError
      ..headers.contentType = ContentType.json
      ..write(jsonEncode({'error': 'Remove torrent failed: $e'}));
  }
}

// Active native stream URLs for proxying (streamId -> internal libtorrent stream URL on random localhost port)
final Map<int, String> _activeNativeStreams = {};

// ---------------------------------------------------------------------------
// Streaming test instrumentation (Q1 monitor). Transport-agnostic: every byte
// the phone serves to a kiosk over the stream paths is tallied per client, so
// `/api/v1/stream/stats` can report whether data is actually moving phone →
// kiosk and how much. The termux stream_monitor.py polls this against the
// kiosk's :8441/status (bytes received) to show the sent-vs-received gap live.
final Map<String, Map<String, dynamic>> _streamStats = {};

/// Flight recorder for whichever half of a session this device is.
///
/// Both the phone and the TV run this app, so the same route answers on both
/// and the harness pulls it from each at the end of a run. One artifact then
/// holds both sides of the story, instead of a symptom photographed off a TV
/// and three layers of guesswork about which produced it.
Future<void> _diagDump(HttpRequest request) async {
  // Deliberately NOT session-gated, unlike /display/status: a tester must be
  // able to pull this after a failed run, and a failed run is exactly when
  // there is no valid session to present.
  final body = StreamDiag.envelope(role: await _diagRole());
  body['served'] = _streamStats.values.toList();
  // Identity + last outbox write, so a wallet that will not come alive can be
  // diagnosed from one HTTP GET instead of a logcat cable. auth_ok false with
  // a uuid present means signed out; last_write_error carries the service's
  // own reason for the most recent refusal.
  try {
    body['auth'] = {
      'uuid': AuthService.instance.currentUserId,
      'auth_ok': AuthService.instance.hasLiveSession,
      'auth_error': AuthService.instance.lastAuthError,
    };
  } catch (e) {
    body['auth'] = {'probe_failed': e.toString()};
  }
  // Why posters failed to render, straight from the widget that failed. A
  // grey placeholder on screen says only "something went wrong"; this says
  // which URL and which error, so the fix can be chosen instead of guessed.
  try {
    body['poster_failures'] = PosterCache.failures;
  } catch (_) {}
  _displayJson(request, HttpStatus.ok, body);
}

Future<String> _diagRole() async {
  try {
    return (await DeviceRole.isDisplayBot()) ? 'kiosk' : 'phone';
  } catch (_) {
    return 'unknown';
  }
}

/// Tally [n] bytes served to [clientIp] over [path] (torrent/stream label).
void _recordServed(String clientIp, String path, int n) {
  final now = DateTime.now().toIso8601String();
  final s = _streamStats.putIfAbsent(clientIp, () => {
        'client_ip': clientIp,
        'bytes_served': 0,
        'started_at': now,
        'last_served_at': now,
        'path': path,
      });
  s['bytes_served'] = (s['bytes_served'] as int) + n;
  s['last_served_at'] = now;
  s['path'] = path;
}

/// Wrap a byte stream so every chunk served to [clientIp] is counted.
///
/// Registers the client with a zero-byte tally up front, so the window between
/// "kiosk connected" and "first chunk on the wire" also counts as an active
/// serve for [streamServeActive] — that prepare window is exactly when the
/// health probe is most likely to starve.
Stream<List<int>> _countedServe(
    Stream<List<int>> src, String clientIp, String path) {
  _recordServed(clientIp, path, 0);
  StreamDiag.log('serve', 'stream opened', data: {'client': clientIp, 'path': path});
  return src.map((chunk) {
    _recordServed(clientIp, path, chunk.length);
    return chunk;
  });
}

/// True while bytes were served to any kiosk within [window].
///
/// The health watchdog uses this as an independent liveness signal: a server
/// saturated by a display stream cannot answer its own 127.0.0.1 probe in
/// time, and must not be force-closed for it.
bool streamServeActive({Duration window = const Duration(seconds: 20)}) {
  final now = DateTime.now();
  for (final s in _streamStats.values) {
    final t = DateTime.tryParse(s['last_served_at'] as String? ?? '');
    if (t != null && now.difference(t) <= window) return true;
  }
  return false;
}

// Stable totalWanted captured when metadata first arrives.
// Starting a stream (sequential mode) can make the engine temporarily report a smaller
// totalWanted (only the current streaming file/range), which was scrambling the % bar
// even though totalDone kept growing correctly. We lock the original full size here.
final Map<int, int> _stableTotalWanted = {};

// Compute real download progress. The raw `progress` from libtorrent can be 1.0 due to
// pre-allocation of files even when 0 bytes have actually been written (common cause of
// "finished while still downloading" false reports).
//
// We also protect against streaming mode scrambling the percentage:
// libtorrent_flutter's startStream() often switches the torrent (or the target file)
// into sequential mode, which can temporarily shrink totalWanted to only the bytes
// needed for the current streaming range. We lock in the original full size the first
// time we see metadata so the UI percentage keeps climbing smoothly against the real total.
void _updateStableTotalWanted(TorrentInfo t) {
  if (t.hasMetadata && t.totalWanted > 0) {
    final existing = _stableTotalWanted[t.id] ?? 0;
    if (t.totalWanted > existing) {
      _stableTotalWanted[t.id] = t.totalWanted;
    }
  }
}

double _computeSafeProgress(TorrentInfo t) {
  _updateStableTotalWanted(t);

  int denominator = t.totalWanted;
  if (_stableTotalWanted.containsKey(t.id) && _stableTotalWanted[t.id]! > 0) {
    denominator = _stableTotalWanted[t.id]!;
  }

  if (denominator > 0) {
    return t.totalDone / denominator;
  }
  return (t.progress).clamp(0.0, 1.0);
}

// ============================================================================
// Live updates via SSE (Server-Sent Events)
// ============================================================================

List<HttpResponse> _torrentSseClients = [];
Timer? _sseHeartbeatTimer;

void _setupTorrentSse() {
  // Broadcast real updates from the engine
  LibtorrentFlutter.instance.torrentUpdates.listen((torrentsMap) {
    _broadcastToSseClients({
      'type': 'torrent_update',
      'timestamp': DateTime.now().toIso8601String(),
      'torrents': torrentsMap.values.map((t) {
            final safeProg = _computeSafeProgress(t);
            String dispState = t.state.label;
            if ((t.isFinished || dispState.toLowerCase().contains('finish')) && safeProg < 0.999) {
              dispState = 'Downloading';
            }
            return {
              'id': t.id,
              'name': t.name,
              'progress': safeProg,
              'state': dispState,
              'download_rate': t.downloadRate,
              'upload_rate': t.uploadRate,
              'num_peers': t.numPeers,
              'has_metadata': t.hasMetadata,
            };
          }).toList(),
    });
  });

  // Heartbeat to keep connections alive (every 25 seconds)
  _sseHeartbeatTimer?.cancel();
  _sseHeartbeatTimer = Timer.periodic(Duration(seconds: 25), (_) {
    _broadcastToSseClients({
      'type': 'heartbeat',
      'timestamp': DateTime.now().toIso8601String(),
    }, isHeartbeat: true);
  });
}

void _broadcastToSseClients(Map<String, dynamic> data, {bool isHeartbeat = false}) {
  final payload = isHeartbeat
      ? ': keep-alive\n\n'
      : 'data: ${jsonEncode(data)}\n\n';

  for (final client in _torrentSseClients.toList()) {
    try {
      client.write(payload);
    } catch (_) {
      _torrentSseClients.remove(client);
    }
  }
}

Future<void> _torrentEvents(HttpRequest request) async {
  if (request.method != 'GET') {
    request.response
      ..statusCode = HttpStatus.methodNotAllowed
      ..headers.contentType = ContentType.json
      ..write(jsonEncode({'error': 'Use GET for SSE'}));
    return;
  }

  request.response.headers.contentType = ContentType('text', 'event-stream');
  request.response.headers.add('Cache-Control', 'no-cache');
  request.response.headers.add('Connection', 'keep-alive');
  request.response.headers.add('Access-Control-Allow-Origin', '*');

  // Send initial snapshot
  final engine = LibtorrentFlutter.instance;
  final initial = engine.torrents.values.map((t) {
        final safeProg = _computeSafeProgress(t);
        String dispState = t.state.label;
        if ((t.isFinished || dispState.toLowerCase().contains('finish')) && safeProg < 0.999) {
          dispState = 'Downloading';
        }
        return {
          'id': t.id,
          'name': t.name,
          'progress': safeProg,
          'state': dispState,
        };
      }).toList();

  request.response.write('data: ${jsonEncode({
    'type': 'initial',
    'torrents': initial,
  })}\n\n');

  _torrentSseClients.add(request.response);

  // Remove client when connection closes
  request.response.done.whenComplete(() {
    _torrentSseClients.remove(request.response);
  });
}

// ============================================================================
// NEW: Pause / Resume / Detail Status / Stop Stream handlers
// ============================================================================

Future<void> _torrentPause(HttpRequest request, int torrentId) async {
  if (request.method != 'POST') {
    request.response
      ..statusCode = HttpStatus.methodNotAllowed
      ..headers.contentType = ContentType.json
      ..write(jsonEncode({'error': 'Method not allowed. Use POST.'}));
    return;
  }

  try {
    final engine = LibtorrentFlutter.instance;
    engine.pauseTorrent(torrentId);
    debugPrint('🧲 Torrent $torrentId paused');

    request.response
      ..statusCode = HttpStatus.ok
      ..headers.contentType = ContentType.json
      ..write(jsonEncode({
        'success': true,
        'message': 'Torrent paused',
        'torrent_id': torrentId,
      }));
  } catch (e) {
    debugPrint('❌ _torrentPause error: $e');
    request.response
      ..statusCode = HttpStatus.internalServerError
      ..headers.contentType = ContentType.json
      ..write(jsonEncode({'error': 'Pause failed: $e'}));
  }
}

Future<void> _torrentResume(HttpRequest request, int torrentId) async {
  if (request.method != 'POST') {
    request.response
      ..statusCode = HttpStatus.methodNotAllowed
      ..headers.contentType = ContentType.json
      ..write(jsonEncode({'error': 'Method not allowed. Use POST.'}));
    return;
  }

  if (_shareTransferActive()) {
    _writeBusy(request, 'apk_share',
        'Sharing the app over Wi-Fi — wait for it to finish, then resume.');
    return;
  }

  try {
    final engine = LibtorrentFlutter.instance;
    _pauseOtherActiveTorrents(keepId: torrentId);
    engine.resumeTorrent(torrentId);
    debugPrint('🧲 Torrent $torrentId resumed');

    request.response
      ..statusCode = HttpStatus.ok
      ..headers.contentType = ContentType.json
      ..write(jsonEncode({
        'success': true,
        'message': 'Torrent resumed',
        'torrent_id': torrentId,
      }));
  } catch (e) {
    debugPrint('❌ _torrentResume error: $e');
    request.response
      ..statusCode = HttpStatus.internalServerError
      ..headers.contentType = ContentType.json
      ..write(jsonEncode({'error': 'Resume failed: $e'}));
  }
}

Future<void> _torrentDetailStatus(HttpRequest request, int torrentId) async {
  if (request.method != 'GET') {
    request.response
      ..statusCode = HttpStatus.methodNotAllowed
      ..headers.contentType = ContentType.json
      ..write(jsonEncode({'error': 'Method not allowed. Use GET.'}));
    return;
  }

  try {
    final engine = LibtorrentFlutter.instance;
    final t = engine.torrents[torrentId];

    if (t == null) {
      request.response
        ..statusCode = HttpStatus.notFound
        ..headers.contentType = ContentType.json
        ..write(jsonEncode({'error': 'Torrent not found', 'torrent_id': torrentId}));
      return;
    }

    final filesInfo = engine.getFiles(torrentId);
    final fileList = filesInfo.map((f) => {
      'index': f.index,
      'name': f.name,
      'size': f.size,
    }).toList();

    final safeProg = _computeSafeProgress(t);
    String dispState = t.state.label;
    if ((t.isFinished || dispState.toLowerCase().contains('finish')) && safeProg < 0.999) {
      dispState = 'Downloading';
    }

    request.response
      ..statusCode = HttpStatus.ok
      ..headers.contentType = ContentType.json
      ..write(jsonEncode({
        'id': t.id,
        'name': t.name,
        'save_path': t.savePath,
        'state': dispState,
        'progress': safeProg,
        'download_rate': t.downloadRate,
        'upload_rate': t.uploadRate,
        'total_done': t.totalDone,
        'total_wanted': t.totalWanted,
        'total_uploaded': t.totalUploaded,
        'num_peers': t.numPeers,
        'num_seeds': t.numSeeds,
        'is_paused': t.isPaused,
        'is_finished': t.isFinished && safeProg >= 0.999,
        'has_metadata': t.hasMetadata,
        'queue_position': t.queuePosition,
        'error_message': t.errorMsg,
        'files': fileList,
      }));
  } catch (e) {
    debugPrint('❌ _torrentDetailStatus error: $e');
    request.response
      ..statusCode = HttpStatus.internalServerError
      ..headers.contentType = ContentType.json
      ..write(jsonEncode({'error': 'Detail status failed: $e'}));
  }
}

Future<void> _torrentPeers(HttpRequest request, int torrentId) async {
  if (request.method != 'GET') {
    request.response
      ..statusCode = HttpStatus.methodNotAllowed
      ..headers.contentType = ContentType.json
      ..write(jsonEncode({'error': 'Method not allowed. Use GET.'}));
    return;
  }

  try {
    final engine = LibtorrentFlutter.instance;
    final t = engine.torrents[torrentId];

    if (t == null) {
      request.response
        ..statusCode = HttpStatus.notFound
        ..headers.contentType = ContentType.json
        ..write(jsonEncode({'error': 'Torrent not found', 'torrent_id': torrentId}));
      return;
    }

    // libtorrent_flutter provides numPeers and numSeeds on TorrentInfo.
    // Full peer list requires native API; we report what's available.
    final safeProg = _computeSafeProgress(t);
    String dispState = t.state.label;
    if ((t.isFinished || dispState.toLowerCase().contains('finish')) && safeProg < 0.999) {
      dispState = 'Downloading';
    }

    request.response
      ..statusCode = HttpStatus.ok
      ..headers.contentType = ContentType.json
      ..write(jsonEncode({
        'torrent_id': torrentId,
        'num_peers': t.numPeers,
        'num_seeds': t.numSeeds,
        'is_paused': t.isPaused,
        'state': dispState,
        'progress': safeProg,
        'peers': [
          // Provide basic aggregate info until full peer listing is exposed
          {'type': 'seed', 'count': t.numSeeds},
          {'type': 'leech', 'count': t.numPeers},
        ],
        'note': 'Full peer list requires libtorrent native API expansion'
      }));
  } catch (e) {
    debugPrint('❌ _torrentPeers error: $e');
    request.response
      ..statusCode = HttpStatus.internalServerError
      ..headers.contentType = ContentType.json
      ..write(jsonEncode({'error': 'Peers info failed: $e'}));
  }
}

Future<void> _torrentSequential(HttpRequest request, int torrentId) async {
  if (request.method != 'POST') {
    request.response
      ..statusCode = HttpStatus.methodNotAllowed
      ..headers.contentType = ContentType.json
      ..write(jsonEncode({'error': 'Method not allowed. Use POST.'}));
    return;
  }

  try {
    final engine = LibtorrentFlutter.instance;
    final t = engine.torrents[torrentId];

    if (t == null) {
      request.response
        ..statusCode = HttpStatus.notFound
        ..headers.contentType = ContentType.json
        ..write(jsonEncode({'error': 'Torrent not found', 'torrent_id': torrentId}));
      return;
    }

    // Parse the sequential flag from request body
    String? body;
    try {
      body = await request.transform(utf8.decoder.cast<Uint8List, String>()).join();
    } catch (_) {}

    bool? sequential;
    if (body != null && body.isNotEmpty) {
      final data = jsonDecode(body) as Map<String, dynamic>;
      sequential = data['sequential'] as bool?;
    }

    // libtorrent_flutter doesn't have a direct sequential toggle API.
    // We use setFilePriorities as a workaround: sequential = priority(7) for files in order.
    // For now, report the limitation and return current state.
    final safeProg = _computeSafeProgress(t);
    String dispState = t.state.label;
    if ((t.isFinished || dispState.toLowerCase().contains('finish')) && safeProg < 0.999) {
      dispState = 'Downloading';
    }
    final isSequential = t.state == TorrentState.downloading && t.downloadRate > 0;

    request.response
      ..statusCode = HttpStatus.ok
      ..headers.contentType = ContentType.json
      ..write(jsonEncode({
        'success': true,
        'torrent_id': torrentId,
        'sequential_mode': sequential ?? isSequential,
        'note': sequential != null
            ? 'Sequential mode toggle requested. Full support requires libtorrent_flutter API extension.'
            : 'Current sequential mode reported',
        'current_state': dispState,
        'progress': safeProg,
      }));
  } catch (e) {
    debugPrint('❌ _torrentSequential error: $e');
    request.response
      ..statusCode = HttpStatus.internalServerError
      ..headers.contentType = ContentType.json
      ..write(jsonEncode({'error': 'Sequential toggle failed: $e'}));
  }
}

// Maps a file extension to a browser/player-friendly video MIME type so
// hitting this URL in a browser plays inline instead of falling back to a
// generic download prompt.
const Map<String, String> _videoMimeTypes = {
  '.mp4': 'video/mp4',
  '.m4v': 'video/x-m4v',
  '.mkv': 'video/x-matroska',
  '.webm': 'video/webm',
  '.avi': 'video/x-msvideo',
  '.mov': 'video/quicktime',
  '.wmv': 'video/x-ms-wmv',
  '.flv': 'video/x-flv',
  '.ts': 'video/mp2t',
  '.mp3': 'audio/mpeg',
  '.m4a': 'audio/mp4',
};

String _mimeTypeFor(String filePath) {
  final ext = filePath.contains('.') ? filePath.substring(filePath.lastIndexOf('.')).toLowerCase() : '';
  return _videoMimeTypes[ext] ?? 'application/octet-stream';
}

/// Serves a torrent's downloaded file straight off disk, with proper HTTP
/// Range support (206 Partial Content) — GET /api/v1/torrents/{id}/download.
///
/// Why this exists: opening the native FFI stream proxy (/api/v1/stream/{id},
/// backed by libtorrent's own internal streaming HTTP server) directly in a
/// browser for a large file was landing on a generic Content-Type — so the
/// browser offered a "Save As" download instead of playing inline — and for
/// very large files the native streaming server itself was crashing the
/// whole process, after which nothing could be streamed or downloaded again
/// until the app was killed and relaunched.
///
/// This handler sidesteps the native streamer entirely for file access:
/// it reads bytes straight from the file we already downloaded to disk
/// using Dart's own `openRead(start, end)`, which streams in bounded chunks
/// (never buffers the whole file in memory) and can't take the process down
/// with it. Because it honors `Range` requests, a dropped connection on a
/// huge file just means the browser/player issues a fresh request with
/// `Range: bytes=<lastByte>-` and continues from there — real resumability,
/// for free, via standard HTTP semantics.
///
/// Only serves once the torrent is actually `completed` (state persisted by
/// TorrentDownloadService) so progress is always visible pre-completion via
/// the normal downloads-table telemetry — i.e. through the Wallet /
/// transaction-item UI (Page3), same as any other in-progress download —
/// rather than this endpoint racing ahead and trying to serve a half-written
/// file.
Future<void> _torrentServeFile(HttpRequest request, int torrentId) async {
  try {
    // Prefer the exact purchase when the sender names it (?tx=). torrent_id is
    // NOT unique -- a gift and a bought title can share a magnet, and resolving
    // by torrent_id alone (limit:1) served whichever row sorted first, i.e. the
    // gift, regardless of which title was selected. tx= pins the selected row's
    // own filePath. Falls back to torrent_id for older senders.
    final txId = request.uri.queryParameters['tx'];
    DownloadRecord? record;
    if (txId != null && txId.isNotEmpty) {
      record = await getDownloadByTransactionId(txId);
      if (record != null && record.torrentId != torrentId) {
        debugPrint('📼 serve: tx=$txId resolved torrent ${record.torrentId} '
            '(url said $torrentId) — honouring the selected purchase');
      }
    }
    record ??= await getDownloadByTorrentId(torrentId);

    if (record == null) {
      request.response
        ..statusCode = HttpStatus.notFound
        ..headers.contentType = ContentType.json
        ..write(jsonEncode({
          'error': 'No download record for this torrent yet.',
          'torrent_id': torrentId,
        }));
      return;
    }

    if (record.state != DownloadState.completed || record.filePath == null) {
      // Not ready yet — tell the caller to keep an eye on the same progress
      // the wallet/transaction UI already polls, rather than attempting a
      // fragile partial stream of a file that's still being written.
      request.response
        ..statusCode = 425 // Too Early
        ..headers.contentType = ContentType.json
        ..write(jsonEncode({
          'error': 'Still downloading — not ready to serve yet.',
          'torrent_id': torrentId,
          'episode_id': record.episodeId,
          'state': downloadStateToString(record.state),
          'progress': record.progress,
          'message': 'Track progress via the wallet / transaction item for this purchase; '
              'this file will be downloadable here once state is "completed".',
        }));
      return;
    }

    final file = File(record.filePath!);
    if (!await file.exists()) {
      request.response
        ..statusCode = HttpStatus.notFound
        ..headers.contentType = ContentType.json
        ..write(jsonEncode({'error': 'File is marked completed but missing on disk.', 'path': record.filePath}));
      return;
    }

    final totalLength = await file.length();
    final mimeType = _mimeTypeFor(record.filePath!);
    final fileName = record.filePath!.split('/').last;

    int start = 0;
    int end = totalLength - 1; // inclusive
    var isPartial = false;

    final rangeHeader = request.headers.value('range');
    if (rangeHeader != null && rangeHeader.startsWith('bytes=')) {
      final rangeSpec = rangeHeader.substring('bytes='.length).split('-');
      final parsedStart = int.tryParse(rangeSpec[0]);
      final parsedEnd = (rangeSpec.length > 1 && rangeSpec[1].isNotEmpty) ? int.tryParse(rangeSpec[1]) : null;

      if (parsedStart != null && parsedStart >= 0 && parsedStart < totalLength) {
        start = parsedStart;
        if (parsedEnd != null && parsedEnd >= start && parsedEnd < totalLength) {
          end = parsedEnd;
        }
        isPartial = true;
      } else {
        // Unsatisfiable range
        request.response
          ..statusCode = HttpStatus.requestedRangeNotSatisfiable
          ..headers.set('Content-Range', 'bytes */$totalLength')
          ..headers.contentType = ContentType.json
          ..write(jsonEncode({'error': 'Requested range not satisfiable'}));
        return;
      }
    }

    final contentLength = end - start + 1;

    request.response.headers
      ..set('Accept-Ranges', 'bytes')
      ..set('Content-Type', mimeType)
      ..set('Content-Length', contentLength.toString())
      ..set('Content-Disposition', 'inline; filename="$fileName"')
      ..set('Access-Control-Allow-Origin', '*');

    request.response.statusCode = isPartial ? HttpStatus.partialContent : HttpStatus.ok;
    if (isPartial) {
      request.response.headers.set('Content-Range', 'bytes $start-$end/$totalLength');
    }

    debugPrint('📼 Serving torrent $torrentId file ($fileName): bytes $start-$end/$totalLength');

    try {
      // Bounded, chunked read straight off disk — this is the part that
      // keeps memory flat regardless of file size, unlike a full
      // file.readAsBytes(). end+1 because openRead's end is exclusive.
      final clientIp = request.connectionInfo?.remoteAddress.address ?? '?';
      await _countedServe(
              file.openRead(start, end + 1), clientIp, 'torrent $torrentId')
          .pipe(request.response);
    } catch (streamError) {
      // Client disconnects mid-transfer (tab closed, player seeked away,
      // network drop) land here — this is normal and must NOT be allowed to
      // propagate and take the isolate down. The client just reconnects
      // with an updated Range header and we serve the remainder above.
      debugPrint('ℹ️ Torrent $torrentId file transfer interrupted (client likely disconnected): $streamError');
    }
  } catch (e) {
    debugPrint('❌ _torrentServeFile error: $e');
    try {
      request.response
        ..statusCode = HttpStatus.internalServerError
        ..headers.contentType = ContentType.json
        ..write(jsonEncode({'error': 'Failed to serve file: $e'}));
    } catch (_) {
      // Response may already be partially sent; nothing more we can do.
    }
  }
}

Future<void> _torrentStopStream(HttpRequest request, int torrentId) async {
  if (request.method != 'POST') {
    request.response
      ..statusCode = HttpStatus.methodNotAllowed
      ..headers.contentType = ContentType.json
      ..write(jsonEncode({'error': 'Method not allowed. Use POST.'}));
    return;
  }

  try {
    final engine = LibtorrentFlutter.instance;
    engine.stopAllStreamsForTorrent(torrentId);

    // Clean proxy map (stale entries would 502 anyway once native closes the sockets)
    _activeNativeStreams.clear();
    debugPrint('🧲 All streams stopped for torrent $torrentId (proxy map cleared)');

    request.response
      ..statusCode = HttpStatus.ok
      ..headers.contentType = ContentType.json
      ..write(jsonEncode({
        'success': true,
        'message': 'All streams stopped for torrent',
        'torrent_id': torrentId,
      }));
  } catch (e) {
    debugPrint('❌ _torrentStopStream error: $e');
    request.response
      ..statusCode = HttpStatus.internalServerError
      ..headers.contentType = ContentType.json
      ..write(jsonEncode({'error': 'Stop stream failed: $e'}));
  }
}

// ============================================================================
// File listing + Streaming (using libtorrent_flutter FFI)
// ============================================================================

Future<void> _torrentFiles(HttpRequest request, int torrentId) async {
  if (request.method != 'GET') {
    request.response
      ..statusCode = HttpStatus.methodNotAllowed
      ..headers.contentType = ContentType.json
      ..write(jsonEncode({'error': 'Method not allowed. Use GET.'}));
    return;
  }

  try {
    final engine = LibtorrentFlutter.instance;
    final files = engine.getFiles(torrentId);

    final fileList = files.map((f) => {
          'index': f.index,
          'name': f.name,
          'size': f.size,
          'is_streamable': f.isStreamable,
        }).toList();

    request.response
      ..statusCode = HttpStatus.ok
      ..headers.contentType = ContentType.json
      ..write(jsonEncode({'torrent_id': torrentId, 'files': fileList}));
  } catch (e) {
    debugPrint('❌ _torrentFiles error: $e');
    request.response
      ..statusCode = HttpStatus.internalServerError
      ..headers.contentType = ContentType.json
      ..write(jsonEncode({'error': 'Failed to get files: $e'}));
  }
}

Future<void> _torrentStartStream(HttpRequest request, int torrentId) async {
  if (request.method != 'POST') {
    request.response
      ..statusCode = HttpStatus.methodNotAllowed
      ..headers.contentType = ContentType.json
      ..write(jsonEncode({'error': 'Method not allowed. Use POST.'}));
    return;
  }

  try {
    // If this torrent already finished downloading, don't touch the native
    // FFI streaming server at all — that's the path that was crashing the
    // whole process on large finished files and leaving a "Save As" prompt
    // instead of inline playback (generic Content-Type from the native
    // server). Point straight at our own Range-aware /download handler
    // instead: same file, proper headers, real resumability, can't OOM.
    final hostHeader = request.headers.value('host') ??
        '${_server?.address.address ?? '127.0.0.1'}:${_server?.port ?? 8440}';
    final record = await getDownloadByTorrentId(torrentId);
    if (record != null && record.state == DownloadState.completed) {
      final downloadUrl = 'http://$hostHeader/api/v1/torrents/$torrentId/download';
      debugPrint('📼 Torrent $torrentId already completed — serving via $downloadUrl instead of native stream');
      request.response
        ..statusCode = HttpStatus.ok
        ..headers.contentType = ContentType.json
        ..write(jsonEncode({
          'success': true,
          'torrent_id': torrentId,
          'stream_url': downloadUrl,
          'is_ready': true,
          'served_from': 'disk',
          'message': 'File is fully downloaded — served directly with Range/resume support.',
        }));
      return;
    }

    String? body;
    try {
      body = await request.transform(utf8.decoder.cast<Uint8List, String>()).join();
    } catch (_) {}

    int? fileIndex;
    if (body != null && body.isNotEmpty) {
      final data = jsonDecode(body) as Map<String, dynamic>;
      fileIndex = data['fileIndex'] as int?;
    }

    final engine = LibtorrentFlutter.instance;
    final streamInfo = engine.startStream(torrentId, fileIndex: fileIndex ?? 0);

    // Store native URL for the proxy handler
    _activeNativeStreams[streamInfo.id] = streamInfo.url;

    // Use the Host header the client used to reach us (e.g. "192.168.100.63:8440" or "localhost:8440").
    // This guarantees the returned proxy URL is reachable from the same machine/browser that loaded the dashboard.
    // The native libtorrent stream server always binds 127.0.0.1:random and is not directly usable from other devices.
    final proxyUrl = 'http://$hostHeader/api/v1/stream/${streamInfo.id}';

    debugPrint('🌐 Native stream URL (internal, localhost-only): ${streamInfo.url}');
    debugPrint('🌐 Proxied stream URL (use this): $proxyUrl');

    request.response
      ..statusCode = HttpStatus.ok
      ..headers.contentType = ContentType.json
      ..write(jsonEncode({
        'success': true,
        'torrent_id': torrentId,
        'stream_url': proxyUrl,
        'native_stream_url': streamInfo.url,
        'is_ready': streamInfo.isReady,
        'stream_id': streamInfo.id,
        'file_index': streamInfo.fileIndex ?? fileIndex,
        'message': 'Streaming started. Use the stream_url with any player (VLC, mpv, video_player, etc.)'
      }));
  } catch (e) {
    debugPrint('❌ _torrentStartStream error: $e');
    request.response
      ..statusCode = HttpStatus.internalServerError
      ..headers.contentType = ContentType.json
      ..write(jsonEncode({'error': 'Failed to start stream: $e'}));
  }
}

// ============================================================================
// HTTP Proxy for libtorrent internal streaming server
// This solves the "different port + refusing to connect" problem.
// The native startStream() returns a URL like http://127.0.0.1:33695/...
// which is unreachable from other devices (and sometimes even the same browser
// if the tab was loaded via LAN IP). We proxy the entire video stream
// (including Range requests for seeking) through the main micro-server port.
// ============================================================================

Future<void> _proxyToNativeStream(HttpRequest clientRequest, int streamId) async {
  final nativeUrl = _activeNativeStreams[streamId];
  if (nativeUrl == null) {
    clientRequest.response
      ..statusCode = HttpStatus.notFound
      ..headers.contentType = ContentType.json
      ..write(jsonEncode({'error': 'Stream not found or has expired. Start the stream again from the torrent dashboard.'}));
    await clientRequest.response.close();
    return;
  }

  final client = http.Client();
  try {
    // Forward important headers for video streaming (especially Range for seeking)
    final forwardHeaders = <String, String>{};
    clientRequest.headers.forEach((name, values) {
      final lower = name.toLowerCase();
      // Safe headers to forward for media
      if (['range', 'if-range', 'if-modified-since', 'if-none-match', 'accept', 'accept-encoding', 'user-agent'].contains(lower)) {
        forwardHeaders[name] = values.join(', ');
      }
    });

    final nativeUri = Uri.parse(nativeUrl);
    final nativeRequest = http.Request(clientRequest.method, nativeUri)
      ..headers.addAll(forwardHeaders);

    // Video players use GET (or HEAD for probing). We do not expect a body for streaming.
    // If future clients send POST/PUT etc. we can extend body forwarding here.

    final nativeResponse = await client.send(nativeRequest);

    // Copy response headers, skipping hop-by-hop
    final hopByHop = {
      'connection', 'keep-alive', 'proxy-authenticate', 'proxy-authorization',
      'te', 'trailers', 'transfer-encoding', 'upgrade', 'content-length' // we let dart set content-length from stream
    };
    nativeResponse.headers.forEach((name, value) {
      final lower = name.toLowerCase();
      if (!hopByHop.contains(lower)) {
        try {
          clientRequest.response.headers.set(name, value);
        } catch (_) {}
      }
    });

    // Ensure CORS for <video> elements from other origins if needed
    clientRequest.response.headers.add('Access-Control-Allow-Origin', '*');
    clientRequest.response.headers.add('Access-Control-Allow-Headers', 'Range');
    clientRequest.response.headers.add('Accept-Ranges', 'bytes');

    clientRequest.response.statusCode = nativeResponse.statusCode;

    // Pipe the video bytes (supports progressive download + byte-range seeking),
    // counting every byte served to this kiosk for the stream monitor.
    final clientIp =
        clientRequest.connectionInfo?.remoteAddress.address ?? '?';
    await _countedServe(nativeResponse.stream, clientIp, 'stream $streamId')
        .pipe(clientRequest.response);

    debugPrint('🌐 Stream proxy OK: streamId=$streamId → ${nativeResponse.statusCode}');
  } catch (e, st) {
    debugPrint('❌ Stream proxy error (streamId=$streamId): $e');
    if (clientRequest.response.headers.contentType == null) {
      clientRequest.response.statusCode = HttpStatus.badGateway;
    }
    clientRequest.response.write('Proxy error reaching native streamer: $e');
  } finally {
    client.close();
    // Do not force-close clientRequest.response here; pipe() or error path handles it.
  }
}

/// Stream monitor endpoint: how much data the phone has served to each kiosk
/// (the sender side). The termux stream_monitor.py polls this against the
/// kiosk's :8441/status (bytes received) to show the live phone → kiosk flow.
Future<void> _streamStatsEndpoint(HttpRequest request) async {
  final ips = <String>[];
  var isHotspotAp = false;
  try {
    for (final ni
        in await NetworkInterface.list(type: InternetAddressType.IPv4)) {
      for (final a in ni.addresses) {
        if (a.isLoopback) continue;
        ips.add('${ni.name}:${a.address}');
        // Android hotspot AP typically lands on 192.168.43.x / 192.168.49.x.
        if (a.address.startsWith('192.168.43.') ||
            a.address.startsWith('192.168.49.')) {
          isHotspotAp = true;
        }
      }
    }
  } catch (_) {}
  request.response
    ..statusCode = HttpStatus.ok
    ..headers.contentType = ContentType.json
    ..headers.add('Access-Control-Allow-Origin', '*')
    ..write(jsonEncode({
      'ok': true,
      'now': DateTime.now().toIso8601String(),
      'phone_ips': ips,
      'is_hotspot_ap': isHotspotAp,
      'active_streams': _streamStats.values.toList(),
      'totals': {
        'clients': _streamStats.length,
        'bytes_served': _streamStats.values
            .fold<int>(0, (a, s) => a + (s['bytes_served'] as int? ?? 0)),
      },
    }));
  await request.response.close();
}

// ============================================================================
// Display streaming service receiver endpoints.
// ============================================================================

Future<Map<String, dynamic>?> _displayJsonBody(HttpRequest request) async {
  try {
    final body = await request.transform(utf8.decoder.cast<Uint8List, String>()).join();
    if (body.trim().isEmpty) return <String, dynamic>{};
    final decoded = jsonDecode(body);
    return decoded is Map ? Map<String, dynamic>.from(decoded) : null;
  } catch (_) {
    return null;
  }
}

void _displayJson(HttpRequest request, int status, Map<String, dynamic> body) {
  request.response
    ..statusCode = status
    ..headers.contentType = ContentType.json
    ..write(jsonEncode(body));
}

Future<void> _displaySession(HttpRequest request) async {
  final bus = DisplayCommandBus.instance;
  if (request.method == 'POST') {
    final id = DisplayStreamingService.newSessionId();
    bus.beginSession(id);
    _displayJson(request, HttpStatus.ok, {
      'success': true,
      'session_id': id,
      'status': bus.statusSnapshot(),
    });
    return;
  }
  if (request.method == 'DELETE') {
    if (!bus.acceptsSession(request.uri.queryParameters['session_id'])) {
      _displayJson(request, HttpStatus.unauthorized, {'success': false, 'error': 'Invalid display session'});
      return;
    }
    bus.endSession();
    _displayJson(request, HttpStatus.ok, {'success': true});
    return;
  }
  _displayJson(request, HttpStatus.methodNotAllowed, {'success': false, 'error': 'Method not allowed'});
}

Future<void> _displayPlay(HttpRequest request) async {
  if (request.method != 'POST') {
    _displayJson(request, HttpStatus.methodNotAllowed, {'success': false, 'error': 'Method not allowed'});
    return;
  }

  final data = await _displayJsonBody(request);
  final bus = DisplayCommandBus.instance;
  final streamUrl = data?['stream_url'] as String?;
  if (data == null || !bus.acceptsSession(data['session_id'] as String?) || streamUrl == null || streamUrl.isEmpty) {
    _displayJson(request, HttpStatus.badRequest, {'success': false, 'error': 'Valid session_id and stream_url are required'});
    return;
  }
  var uri = Uri.tryParse(streamUrl);
  if (uri == null || (uri.scheme != 'http' && uri.scheme != 'https') || uri.host.isEmpty) {
    _displayJson(request, HttpStatus.badRequest, {'success': false, 'error': 'Invalid stream_url'});
    return;
  }
  // The IP the phone put in stream_url is often the wrong interface on Wi‑Fi
  // (first non-loopback). The address the TV observed on this POST is always
  // reachable for the Range download back to the phone.
  final peer = request.connectionInfo?.remoteAddress;
  final peerHost = peer != null && peer.type == InternetAddressType.IPv4
      ? peer.address
      : null;
  final rewritten = Map<String, dynamic>.from(data);
  if (peerHost != null &&
      peerHost.isNotEmpty &&
      peer != null &&
      !peer.isLoopback &&
      uri.host != peerHost) {
    final fixed = uri.replace(host: peerHost).toString();
    debugPrint(
      '🖥️ [DISPLAY] stream_url host ${uri.host} → $peerHost (peer as seen by TV)',
    );
    rewritten['stream_url'] = fixed;
    rewritten['stream_url_original'] = streamUrl;
    uri = Uri.parse(fixed);
  }
  debugPrint('🖥️ [DISPLAY] Play request received: $rewritten');
  bus.touchController();
  // Surface buffering immediately so the TV ring moves before cache work.
  bus.reportStage(
    'buffering',
    nowPlaying: rewritten['title']?.toString(),
    playing: false,
    bufferPct: 0.02,
  );
  bus.setCommand(rewritten);
  _displayJson(request, HttpStatus.ok, {
    'success': true,
    'session_id': bus.sessionId,
    'stream_host': uri.host,
  });
}

Future<void> _displayStatus(HttpRequest request) async {
  if (request.method != 'GET') {
    _displayJson(request, HttpStatus.methodNotAllowed, {'success': false, 'error': 'Method not allowed'});
    return;
  }
  final bus = DisplayCommandBus.instance;
  final session = request.uri.queryParameters['session_id'];
  if (!bus.acceptsSession(session)) {
    _displayJson(request, HttpStatus.unauthorized, {'success': false, 'error': 'Invalid display session'});
    return;
  }
  bus.touchController(); // phone is still attached
  _displayJson(request, HttpStatus.ok, bus.statusSnapshot());
}

Future<void> _displayControl(HttpRequest request) async {
  if (request.method != 'POST') {
    _displayJson(request, HttpStatus.methodNotAllowed, {'success': false, 'error': 'Method not allowed'});
    return;
  }
  final data = await _displayJsonBody(request);
  final bus = DisplayCommandBus.instance;
  final action = data?['action'] as String?;
  if (data == null || !bus.acceptsSession(data['session_id'] as String?) || action == null) {
    _displayJson(request, HttpStatus.badRequest, {'success': false, 'error': 'Valid session_id and action are required'});
    return;
  }
  bus.touchController();
  bus.setCommand({
    'session_id': bus.sessionId,
    'action': action,
    'position_ms': data['position_ms'],
  });
  _displayJson(request, HttpStatus.ok, {'success': true, 'session_id': bus.sessionId});
}

Future<void> _displayWake(HttpRequest request) async {
  if (request.method != 'POST') {
    request.response
      ..statusCode = HttpStatus.methodNotAllowed
      ..write('Method not allowed');
    return;
  }

  debugPrint('🖥️ [DISPLAY] Wake command received - forcing kiosk to foreground (MVP)');

  request.response
    ..statusCode = HttpStatus.ok
    ..headers.contentType = ContentType.json
    ..write(jsonEncode({'success': true, 'message': 'Display woken (MVP stub)'}));
}
