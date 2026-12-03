import 'package:flutter/material.dart';
import 'package:media_kit/media_kit.dart';
import 'package:flutter/foundation.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:permission_handler/permission_handler.dart';
import 'wallet.dart';
import 'page1.dart';
import 'widgets/display_kiosk.dart';
import 'micro-server.dart';
import 'config/app_config.dart';
import 'store.dart';
import 'services/device_registration_service.dart';
import 'services/auth_service.dart';
import 'services/device_registration_monitor.dart';
import 'services/items_cache_service.dart';
import 'services/connection_service.dart';
import 'services/device_discovery.dart';
import 'utils/device_role.dart';
import 'theme/app_text_styles.dart';
import 'services/app_notices.dart';

import 'dart:async';
import 'dart:io';
import 'dart:developer' as developer;

class MyHttpOverrides extends HttpOverrides {
  @override
  HttpClient createHttpClient(SecurityContext? context) {
    final client = super.createHttpClient(context);
    client.badCertificateCallback = (X509Certificate cert, String host, int port) {
      developer.log('🔍 Bad cert callback: host=$host, port=$port, cert.subject=${cert.subject}');
      return true; // Accept for dev (trust all bad certs)
    };
    return client;
  }
}

Future<void> main() async {
  // Zone-level guard: a try/catch around one await only catches a throw from
  // that await's own Future. An error surfacing asynchronously from within
  // it -- a callback, a stream listener, a Timer -- lands here instead of
  // nowhere. Without this, that class of error is silent: no crash, no log
  // line, just whatever got built (or didn't) before it fired. Wraps
  // everything, so it also catches anything WidgetsFlutterBinding.
  // ensureInitialized() or runApp() itself let through.
  runZonedGuarded(() => _bootstrap(), (error, stack) {
    debugPrint('❌ Uncaught zone error before or during startup: $error');
    debugPrint('$stack');
  });
}

Future<void> _bootstrap() async {
  WidgetsFlutterBinding.ensureInitialized();

  // On a TV a build/render exception otherwise leaves a black screen with no
  // way to see why (no logcat in the field). Paint the error as readable text
  // instead -- the difference between "fails to boot" and a diagnosable
  // message on the next test. Kept minimal and release-safe.
  ErrorWidget.builder = (FlutterErrorDetails details) {
    return Directionality(
      textDirection: TextDirection.ltr,
      child: Container(
        color: const Color(0xFF101010),
        alignment: Alignment.center,
        padding: const EdgeInsets.all(24),
        child: Text(
          'Wowzee hit a snag starting this screen:\n\n${details.exceptionAsString()}',
          textAlign: TextAlign.center,
          style: const TextStyle(color: Color(0xFFEC5D10), fontSize: 16),
        ),
      ),
    );
  };

  // media_kit's native init can throw on some low-end OEM boards; a throw here
  // used to abort the whole bootstrap (black screen) even though the kiosk can
  // still show its idle UI and the phone UI needs it only on Play.
  try {
    MediaKit.ensureInitialized();
  } catch (e, st) {
    debugPrint('⚠️ MediaKit.ensureInitialized failed (continuing): $e');
    debugPrint('$st');
  }

  // MVP Display Bot detection using the new helper
  try {
    final isDisplayBot = await DeviceRole.isDisplayBot();
    debugPrint('🖥️ Device role: ${isDisplayBot ? "DISPLAY BOT (exclusive kiosk + BOT_DISPLAY_MODE)" : "STANDARD"}');
  } catch (e) {
    debugPrint('⚠️ DeviceRole detection failed: $e');
  }

  // Initialize AppConfig FIRST - critical for all modes
  try {
    await AppConfig.initialize();
    debugPrint('✅ AppConfig initialized: ${AppConfig.modeDescription}');
    debugPrint('✅ Target URL: ${AppConfig.baseUrl}');
  } catch (e) {
    debugPrint('❌ AppConfig initialization failed: $e');
  }

  // AUTH first: persistent Supabase anonymous UUID → device_id = wallet_id
  try {
    await AuthService.instance.init();
    final userId = await AuthService.instance.ensureUserId();
    debugPrint('✅ Auth identity locked: $userId');
    // Fire-and-forget token refresh; supabase_flutter also auto-refreshes.
    unawaited(AuthService.instance.refreshIfNeeded());
  } catch (e, st) {
    debugPrint('⚠️ AuthService bootstrap failed: $e');
    debugPrint('$st');
  }

  // Set global HTTP overrides for mTLS logging
  HttpOverrides.global = MyHttpOverrides();

  // Start micro-server in background
  _startMicroServer();

  // The foreground service only protects the micro-server + torrent engine
  // from the OS on stock Android. Samsung OneUI (and other OEM skins) kills
  // backgrounded foreground services anyway unless the app is exempted from
  // battery optimization -- without this, swiping the app from Recents can
  // kill the real process despite the foreground service, dropping :8440
  // (bolt goes grey) and the libtorrent session (downloads look like they
  // loop on reopen). Ask once; never re-prompt if the user declines.
  unawaited(_requestBatteryOptimizationExemptionOnce());

  // Initialize wallet (persist + register with Flask + start mini-server)
  //
  // Every other startup step here is try/catch-guarded; this one wasn't.
  // An uncaught throw (or an uncaught error surfacing asynchronously from
  // within init(), which the try/catch below cannot stop but the zone
  // handler further down logs) before runApp() means Flutter never paints a
  // first frame -- the native window shell still appears (GTK on Linux, for
  // instance) but its content area stays black, with nothing in the log to
  // say why. Guarding it, like everything around it, turns that silent
  // black screen into a printed error and a wallet that starts unset
  // instead of an app that never starts.
  try {
    await Wallet.instance.init();
  } catch (e, st) {
    debugPrint('❌ Wallet.init failed: $e');
    debugPrint('$st');
  }

  // Initialize database early with error handling
  try {
    await _initializeDatabase();
    debugPrint('✅ Database pre-initialized successfully');
  } catch (e) {
    debugPrint('⚠️ Database pre-initialization failed: $e');
    // Continue anyway - will fallback to backend
  }

  // Register device with backend on app start
  try {
    await DeviceRegistrationService.ensureDeviceRegistered();
    debugPrint('✅ Device registration completed for ${AppConfig.modeDescription}');
  } catch (e) {
    debugPrint('⚠️ Device registration failed for ${AppConfig.modeDescription}: $e');
    // Continue anyway - app should work offline
  }

  // Start device registration monitoring
  DeviceRegistrationMonitor.instance.startMonitoring();

  // Offline-first item cache. Needs connection monitoring running, since the
  // cache revalidates on the offline -> online edge; without the monitor it
  // would never learn that connectivity came back.
  try {
    ConnectionService().startMonitoring();
    await ItemsCacheService.instance.init();
    debugPrint('✅ Items cache ready (offline listing enabled)');
  } catch (e) {
    // Non-fatal: worst case items are fetched live each time, as before.
    debugPrint('⚠️ Items cache init failed: $e');
  }

  runApp(const WalletApp());
}

// Start micro-server and background services
void _startMicroServer() {
  // Start server in isolate to avoid blocking main thread
  Future.microtask(() async {
    try {
      // Try HTTP first for stability (works on all platforms)
      await startMicroServer(port: 8440, enableHttps: false);
      print('✅ HTTP Micro-server started successfully on port 8440');
      print('📱 Micro-server is now active and should show yellow thunder icon');
      print('🔗 LAN P2P discovery enabled - device can find and activate other devices');
      print('ℹ️ Note: Mobile APK downloads may show security warnings');
    } catch (e) {
      print('⚠️ HTTP Micro-server failed to start: $e');
      print('❌ Micro-server boot failure - thunder icon will stay grey');
      print('🔍 Debugging info: Check if port 8440 is available and network permissions are granted');
      print('🔗 LAN P2P discovery disabled - device discovery will not work');
    }
    // Keep :8440 up across backgrounding. Rebind only; do not restart torrents.
    MicroServerHealth.instance.startWatch();

    // Prime the own-APK-path cache (TrueSelfDiscovery) from the UI isolate,
    // which is the only one with the custom `package_info` MethodChannel
    // (registered in MainActivity, not available in the foreground
    // service's own background isolate). Doing this proactively at startup,
    // rather than waiting for the first mobile-share "prepare" tap, means
    // the cross-isolate cache file is already populated by the time the
    // user reaches that screen, regardless of which isolate's HTTP
    // listener ends up answering that request.
    try {
      await TrueSelfDiscovery.initialize();
    } catch (e) {
      print('⚠️ TrueSelfDiscovery warm-up failed (non-fatal, will retry on demand): $e');
    }
  });

  // Initialize device discovery service (LAN P2P)
  Future.microtask(() async {
    try {
      // Pre-warm device discovery capability
      await DeviceDiscoveryService.stopDiscovery(); // Clean state
      print('✅ Device Discovery Service initialized for LAN P2P');
      print('🔍 Ready to discover nearby devices for session activation');
    } catch (e) {
      print('⚠️ Device Discovery Service initialization failed: $e');
    }
  });
}

/// Asks Android, once ever, to exempt Wowzee from battery optimization so
/// the micro-server + torrent engine's foreground service actually survives
/// the app being backgrounded/swiped away, as it's designed to. Only
/// relevant on Android; a no-op (and harmless) elsewhere. Never re-prompts
/// after the first ask, granted or not -- a declined request shouldn't nag
/// the user on every cold start.
Future<void> _requestBatteryOptimizationExemptionOnce() async {
  try {
    final prefs = await SharedPreferences.getInstance();
    if (prefs.getBool('battery_opt_asked') == true) return;

    final status = await Permission.ignoreBatteryOptimizations.status;
    if (!status.isGranted) {
      final result = await Permission.ignoreBatteryOptimizations.request();
      debugPrint('🔋 Battery optimization exemption: $result');
    } else {
      debugPrint('🔋 Battery optimization exemption already granted');
    }
    await prefs.setBool('battery_opt_asked', true);
  } catch (e) {
    debugPrint('⚠️ Battery optimization exemption request failed (non-fatal): $e');
  }
}

Future<void> _initializeDatabase() async {
  try {
    final dbProvider = DatabaseProvider();
    final db = await dbProvider.database;
    
    // Test database access
    await db.rawQuery('SELECT COUNT(*) FROM sqlite_master');
    debugPrint('✅ Database access test passed');
  } catch (e) {
    debugPrint('❌ Database initialization error: $e');
    throw e;
  }
}

class WalletApp extends StatelessWidget {
  const WalletApp({super.key});

  @override
  Widget build(BuildContext context) {
    return AnimatedBuilder(
      animation: Wallet.instance,
      builder: (context, _) {
        return MaterialApp(
          scaffoldMessengerKey: AppNotices.messengerKey,
          debugShowCheckedModeBanner: false,
          title: "Loca_v6",
          theme: ThemeData(
            primaryColor: const Color(0xFFEC5D10),
            colorScheme: ColorScheme.fromSwatch().copyWith(
              primary: const Color(0xFFEC5D10),
              secondary: const Color(0xFFF27B3B),
              background: const Color(0xFFF8EEE4),
            ),
            scaffoldBackgroundColor: const Color(0xFFF8EEE4),
            textTheme: AppTextStyles.theme(const Color(0xFFEC5D10)).textTheme,
          ),
            home: FutureBuilder<bool>(
              future: DeviceRole.isDisplayBot(),
              builder: (context, snapshot) {
                if (snapshot.data == true) {
                  return const DisplayKiosk();
                }
                return const Page1();
              },
            ),
        );
      },
    );
  }
}
