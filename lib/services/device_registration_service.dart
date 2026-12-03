import 'dart:async';
import 'dart:convert';
import 'package:http/http.dart' as http;
import 'package:shared_preferences/shared_preferences.dart';
import 'package:flutter/foundation.dart';
import 'package:package_info_plus/package_info_plus.dart';
import '../config/app_config.dart';
import '../utils/device_role.dart';
import 'auth_service.dart';
import 'device_identity_service.dart';
import 'e2_availability_service.dart';
import 'wallet_key_service.dart';
import 'chain_client.dart';

/// Registers THIS install as a wallet-holding device.
///
/// A display bot must not go through here. The kiosk runs the same APK, so
/// until now it minted its own anonymous UUID and claimed a wallet exactly
/// like a phone — and because the payload carried no role, the backend had no
/// way to tell the two apart. Every TV reinstall then added another
/// indistinguishable row with a zero balance, inflating device counts and the
/// token economy with wallets nothing would ever spend.
///
/// A kiosk buys nothing and holds nothing. It is announced with its role so it
/// stays visible as hardware, and is kept out of the wallet population.
/// On-chain activation: fund CELO on the device address, then bindDevice.
enum ActivationPhase { idle, awaitingFund, binding, bound, failed }

class ActivationSnapshot {
  const ActivationSnapshot({
    required this.phase,
    this.address,
    this.message,
  });
  final ActivationPhase phase;
  final String? address;
  final String? message;
}

class DeviceRegistrationService {
  /// UI listens: show copy/share until [ActivationPhase.bound].
  static final ValueNotifier<ActivationSnapshot> activation =
      ValueNotifier(const ActivationSnapshot(phase: ActivationPhase.idle));

  static const String _boundKey = 'device_on_chain_bound';

  static const String _deviceIdKey = "device_id";
  static const String _registrationRetryKey = "device_registration_retry_count";
  static const String _lastRegistrationAttemptKey = "last_registration_attempt";
  static const int _maxRetries = 5;
  static const Duration _retryDelay = Duration(minutes: 5);

  /// Role reported to the backend. 'kiosk' never holds a wallet.
  static Future<String> currentRole() async {
    try {
      return (await DeviceRole.isDisplayBot()) ? 'kiosk' : 'wallet';
    } catch (_) {
      return 'wallet';
    }
  }

  /// In-flight guard: Wallet.init and main() both used to call registration.
  /// Without this, two concurrent POSTs to /device/add with different timing
  /// could race past the server's existence check and create two rows.
  static Future<void>? _inFlight;

  static const String _registeredFlagKey = 'device_registered_ok';

  static Future<void> ensureDeviceRegistered() async {
    if (_inFlight != null) {
      debugPrint('⏳ Registration already in flight — joining');
      return _inFlight!;
    }
    _inFlight = _ensureDeviceRegisteredBody();
    try {
      await _inFlight;
    } finally {
      _inFlight = null;
    }
  }

  static Future<void> _ensureDeviceRegisteredBody() async {
    try {
      await AppConfig.init();

      if (await currentRole() == 'kiosk') {
        debugPrint('🖥️ Display bot — skipping wallet registration');
        return;
      }

      final prefs = await SharedPreferences.getInstance();
      // AUTH-owned UUID: device_id = wallet_id. One stable id per install.
      final deviceId = await AuthService.instance.ensureUserId();
      await prefs.setString(_deviceIdKey, deviceId);
      await prefs.setString('wallet_id', deviceId);

      debugPrint(
        '🔍 Checking device registration for $deviceId at ${AppConfig.baseUrl}',
      );

      // Fast path: we already registered successfully this install and the
      // backend still knows us — skip the POST entirely.
      final already = prefs.getBool(_registeredFlagKey) ?? false;
      debugPrint(
        '🪪 registration state local_flag=$already device_id=$deviceId '
        'baseUrl=${AppConfig.baseUrl}',
      );
      if (already) {
        try {
          final infoUri = Uri.parse('${AppConfig.baseUrl}/device/info/$deviceId');
          debugPrint('🔍 GET existing device_id → $infoUri');
          final check = await http
              .get(
                infoUri,
                headers: {
                  'Content-Type': 'application/json',
                  'User-Agent': 'LocaV6-Mobile-App',
                },
              )
              .timeout(const Duration(seconds: 8));
          debugPrint(
            '🔍 device/info response ${check.statusCode}: '
            '${check.body.length > 300 ? check.body.substring(0, 300) : check.body}',
          );
          if (check.statusCode == 200) {
            debugPrint(
              '✅ existing device_id on chainz2 — skip create, bind only: $deviceId',
            );
            await _bindWallet(deviceId);
            return;
          }
          debugPrint(
            '⚠️ device/info ${check.statusCode} — will POST /device/add to create/repair',
          );
        } catch (e) {
          debugPrint(
            '⚠️ device/info failed ($e) — will POST /device/add to create/repair',
          );
        }
      }

      // Single authoritative registration (HTTP + optional e2 outbox).
      debugPrint('📤 creating/adding device_id on chainz2: $deviceId');
      await _registerDevice(deviceId, prefs);
      if (AppConfig.e2AvailabilityEnabled) {
        await _registerViaE2(deviceId, prefs);
      }
      await _bindWallet(deviceId);
    } catch (e) {
      debugPrint('❌ Device registration check error: $e');
      final prefs = await SharedPreferences.getInstance();
      final deviceId = prefs.getString(_deviceIdKey);
      if (deviceId != null) {
        await _registerDevice(deviceId, prefs);
      }
    }
  }



  /// B5-style announce: PUT register_*.json — worker creates ClientDevice.
  /// No APK → chainz2 HTTP when availability layer is on.
  static Future<void> _registerViaE2(
    String deviceId,
    SharedPreferences prefs,
  ) async {
    try {
      String appVersion = '1.0.0';
      try {
        final packageInfo = await PackageInfo.fromPlatform();
        appVersion = packageInfo.version;
      } catch (_) {}

      // Mint key + bind proof so the outbox register row can set wallet_address
      // on drain — SMS / TAC / admin credits can target the device without a
      // prior HTTP bind to chainz2 (tweaker path still benefits once bound).
      String? addr;
      String? nonce;
      String? sig;
      try {
        addr = await WalletKeyService.instance.address();
        if (addr != null && addr.isNotEmpty) {
          final pack = await WalletKeyService.instance.bindProof(deviceId);
          nonce = pack?.nonce;
          sig = pack?.signature;
          addr = pack?.address ?? addr;
        }
      } catch (e) {
        debugPrint('🔗 bind proof for register skipped: $e');
      }

      final ok = await E2AvailabilityService.instance.putRegisterOutbox(
        userId: deviceId,
        appVersion: appVersion,
        hardwareId: await DeviceIdentityService.getHardwareId(),
        role: await currentRole(),
        walletAddress: addr,
        bindNonce: nonce,
        bindSignature: sig,
      );
      if (ok) {
        await prefs.setInt(_registrationRetryKey, 0);
        debugPrint('✅ e2 register outbox queued for $deviceId');
      } else {
        debugPrint('❌ e2 register outbox PUT failed for $deviceId');
      }
    } catch (e) {
      debugPrint('❌ e2 register error: $e');
    }
  }

  /// Claim this device's own secp256k1 address on the backend.
  ///
  /// Runs AFTER registration, because binding needs a client_device row to
  /// attach to. Called on every launch: re-binding the same address is a
  /// server-side no-op, and after a reinstall that lost the key this is what
  /// points future mints at the new one.
  ///
  /// Never throws and never blocks startup. The chain credit is a shadow
  /// write on testnet — the wallet balance comes from chainz2's SQL ledger
  /// either way, so a device that cannot bind is degraded, not broken.
  static Future<void> _bindWallet(String deviceId) async {
    try {
      await WalletKeyService.instance.ensureBound(deviceId);
      final addr = await WalletKeyService.instance.address();
      final prefs = await SharedPreferences.getInstance();
      if (prefs.getBool(_boundKey) == true) {
        activation.value = ActivationSnapshot(
          phase: ActivationPhase.bound,
          address: addr,
          message: 'Activated — SMS or TAC',
        );
        // Still re-assert bind (idempotent) without blocking UI.
        if (AppConfig.celoEnabled) {
          unawaited(ChainClient.instance.bindDevice(deviceId));
        }
        return;
      }
      final pay = AppConfig.receivershipPhone;
      activation.value = ActivationSnapshot(
        phase: ActivationPhase.awaitingFund,
        address: addr,
        message:
            'Press Copy and share that address to $pay for platform, to start activation',
      );
      debugPrint('🔑 activation address $addr → share to $pay');
      if (AppConfig.celoEnabled) {
        unawaited(_bindUntilDeviceBound(deviceId));
      } else {
        // MVP: no faucet wait — register outbox + local wallet is enough.
        activation.value = ActivationSnapshot(
          phase: ActivationPhase.bound,
          address: addr,
          message: 'Ready — SMS or TAC (off-chain MVP)',
        );
      }
    } catch (e) {
      debugPrint('🔗 wallet bind skipped: $e');
      activation.value = ActivationSnapshot(
        phase: ActivationPhase.failed,
        message: 'Activation error: $e',
      );
    }
  }

  /// Wait for CELO on the device key (platform fund after user shares address),
  /// then bindDevice. No Termux HTTP from the APK.
  static Future<void> _bindUntilDeviceBound(String deviceId) async {
    const attempts = 120; // ~30 min at 15s
    const gap = Duration(seconds: 15);
    final pay = AppConfig.receivershipPhone;
    for (var i = 0; i < attempts; i++) {
      try {
        final addr = await WalletKeyService.instance.address();
        final wei = await ChainClient.instance.celoBalance();
        debugPrint('⛓ bind attempt ${i + 1}/$attempts balWei=$wei addr=$addr');
        if (wei != null && wei > BigInt.zero) {
          activation.value = ActivationSnapshot(
            phase: ActivationPhase.binding,
            address: addr,
            message: 'Activating on-chain…',
          );
          final ok = await ChainClient.instance.bindDevice(deviceId);
          if (ok) {
            final prefs = await SharedPreferences.getInstance();
            await prefs.setBool(_boundKey, true);
            activation.value = ActivationSnapshot(
              phase: ActivationPhase.bound,
              address: addr,
              message: 'Activated — use Process for SMS or TAC',
            );
            debugPrint('✅ DeviceBound submitted for $deviceId');
            return;
          }
        } else {
          activation.value = ActivationSnapshot(
            phase: ActivationPhase.awaitingFund,
            address: addr,
            message:
                'Press Copy and share that address to $pay for platform, to start activation',
          );
        }
      } catch (e) {
        debugPrint('⛓ bind attempt error: $e');
      }
      await Future<void>.delayed(gap);
    }
    final addr = await WalletKeyService.instance.address();
    activation.value = ActivationSnapshot(
      phase: ActivationPhase.failed,
      address: addr,
      message: 'Still waiting for platform fund — share address to $pay',
    );
  }

  /// Copy the activation address (for share-to-platform).
  static Future<String?> copyActivationAddress() async {
    final addr = activation.value.address ??
        await WalletKeyService.instance.address();
    return addr;
  }

  static bool get isOnChainBound =>
      activation.value.phase == ActivationPhase.bound;

  static Future<void> _registerDevice(String deviceId, SharedPreferences prefs) async {
    try {
      // Check retry limits
      final retryCount = prefs.getInt(_registrationRetryKey) ?? 0;
      final lastAttempt = prefs.getInt(_lastRegistrationAttemptKey);

      if (lastAttempt != null) {
        final timeSinceLastAttempt = DateTime.now().millisecondsSinceEpoch - lastAttempt;
        if (timeSinceLastAttempt < _retryDelay.inMilliseconds && retryCount >= _maxRetries) {
          debugPrint('⏳ Too many registration attempts recently. Waiting before retry.');
          return;
        }
      }

      debugPrint('📝 Attempting device registration (attempt ${retryCount + 1}/${_maxRetries})...');

      // Get app version from pubspec.yaml - handle potential failures in production builds
      String appVersion = '1.0.0'; // Default fallback
      try {
        final packageInfo = await PackageInfo.fromPlatform();
        appVersion = packageInfo.version;
        debugPrint('📱 Got app version from PackageInfo: $appVersion');
      } catch (e) {
        debugPrint('⚠️ PackageInfo.fromPlatform() failed, using fallback version: $e');
        // Continue with fallback version
      }

      // Never fatal: a device that cannot report a hardware anchor still
      // registers, it just keeps the old reinstall-churn behaviour.
      final hardwareId = await DeviceIdentityService.getHardwareId();
      debugPrint('📡 Registering device $deviceId with version $appVersion '
          'at ${AppConfig.baseUrl} (hw ${hardwareId == null ? 'unavailable' : '${hardwareId.substring(0, 12)}…'})');

      final registerResponse = await http.post(
        Uri.parse('${AppConfig.baseUrl}/device/add'),
        headers: {
          'Content-Type': 'application/json',
          'User-Agent': 'LocaV6-Mobile-App'
        },
        body: jsonEncode({
          'device_id': deviceId,
          'wallet_id': deviceId, // Use device_id as wallet_id
          'app_version': appVersion, // Report current app version
          // Explicit, so a row's kind is recorded rather than inferred. Only
          // 'wallet' reaches here today — the kiosk returns before this — but
          // stating it means the backend never has to guess what a row is.
          'role': await currentRole(),
          // Stable anchor so this device keeps its row and its tokens.
          //
          // device_id is a Supabase ANONYMOUS auth UUID: minted fresh every
          // time app data is wiped, and again for everyone when the project
          // changes, because anonymous users do not cross projects. Keyed on
          // that alone, one test phone produced ~30 rows and no balance could
          // survive a reinstall. hardware_id (SHA-256 of ANDROID_ID) survives
          // both, so chainz2 re-keys the existing row instead of adding one.
          //
          // Null on a platform that cannot supply it; the backend treats it
          // as optional and simply creates a row as before.
          if (hardwareId != null) 'hardware_id': hardwareId,
        }),
      ).timeout(const Duration(seconds: 15));

      final bodyPreview = registerResponse.body.length > 500
          ? '${registerResponse.body.substring(0, 500)}…'
          : registerResponse.body;
      debugPrint(
        '📝 chainz2 /device/add response '
        '${registerResponse.statusCode}: $bodyPreview',
      );

      if (registerResponse.statusCode == 200 ||
          registerResponse.statusCode == 201) {
        debugPrint(
          '✅ Device registered / confirmed on chainz2: $deviceId '
          '(HTTP ${registerResponse.statusCode})',
        );
        // Reset retry count on success
        await prefs.setInt(_registrationRetryKey, 0);
        await prefs.remove(_lastRegistrationAttemptKey);
        await prefs.setBool(_registeredFlagKey, true);
        await prefs.setBool('tombstone_auto_recovered', false);
      } else {
        // Increment retry count
        await prefs.setInt(_registrationRetryKey, retryCount + 1);
        await prefs.setInt(_lastRegistrationAttemptKey, DateTime.now().millisecondsSinceEpoch);

        debugPrint(
          '⚠️ Device registration failed (attempt ${retryCount + 1}): '
          'HTTP ${registerResponse.statusCode} body=${registerResponse.body}',
        );
        if (registerResponse.statusCode == 409 &&
            registerResponse.body.contains('tombstoned')) {
          debugPrint(
            '🪦 device_id is admin-tombstoned on chainz2 — clear device_tombstone '
            'or pick a fresh install id before it can appear in Registered Devices',
          );
          // Desk/dev: auto-mint a new UUID once so the APK is not stuck forever
          // on a deleted id (local_flag=true + 409 loop).
          if (AppConfig.MODE == 'dev' || AppConfig.MODE == 'tunnel') {
            final alreadyRecovered =
                prefs.getBool('tombstone_auto_recovered') ?? false;
            if (!alreadyRecovered) {
              debugPrint(
                '🪪 auto-recovery after tombstone: minting fresh device_id…',
              );
              await prefs.setBool('tombstone_auto_recovered', true);
              await prefs.setBool(_registeredFlagKey, false);
              final fresh = await AuthService.instance.resetIdentity(mintNew: true);
              await prefs.setString(_deviceIdKey, fresh);
              await prefs.setString('wallet_id', fresh);
              debugPrint('🪪 auto-recovery new device_id=$fresh — retrying register');
              await _registerDevice(fresh, prefs);
              return;
            }
          }
        }

        if (retryCount + 1 >= _maxRetries) {
          debugPrint('🚨 Max registration attempts reached. Device may be in offline mode.');
        }
      }
    } catch (e) {
      debugPrint('❌ Device registration attempt failed: $e');
      // Still increment retry count for network errors
      final retryCount = prefs.getInt(_registrationRetryKey) ?? 0;
      await prefs.setInt(_registrationRetryKey, retryCount + 1);
      await prefs.setInt(_lastRegistrationAttemptKey, DateTime.now().millisecondsSinceEpoch);
    }
  }


  /// Check if device registration is working
  static Future<bool> isDeviceRegistered() async {
    try {
      await AppConfig.init();
      final prefs = await SharedPreferences.getInstance();
      final deviceId = prefs.getString(_deviceIdKey);

      if (deviceId == null) return false;

      final response = await http.get(
        Uri.parse('${AppConfig.baseUrl}/device/info/$deviceId'),
        headers: {
          'Content-Type': 'application/json',
          'User-Agent': 'LocaV6-Mobile-App'
        },
      ).timeout(const Duration(seconds: 10));

      return response.statusCode == 200;
    } catch (e) {
      debugPrint('❌ Device registration check failed: $e');
      return false;
    }
  }
}
