import 'package:flutter/foundation.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:uuid/uuid.dart';

class AuthService {
  AuthService._();
  static final AuthService instance = AuthService._();

  // Local UUID mode: No third-party auth, device-generated UUID
  static const bool useThirdPartyAuth = false;

  static const String _userIdKey = 'app_user_id';
  static const String _tokenKey = 'auth_token';
  static const String _hasSessionKey = 'has_session';
  static const String _errorKey = 'last_error';

  final FlutterSecureStorage _storage = const FlutterSecureStorage();
  bool _initialized = false;
  String? _cachedUserId;
  String? _cachedToken;
  bool? _cachedHasLiveSession;
  String? _cachedLastError;

  Future<void> init() async {
    if (_initialized) return;
    _initialized = true;
    debugPrint('AuthService: local UUID mode; no third-party auth');
  }

  /// Wipe the stable install UUID and registration flags so the next launch
  /// mints a fresh device_id (useful after admin tombstone, or desk testing).
  Future<String> resetIdentity({bool mintNew = true}) async {
    final prefs = await SharedPreferences.getInstance();
    for (final k in [
      _userIdKey,
      _tokenKey,
      _hasSessionKey,
      _errorKey,
      'device_id',
      'wallet_id',
      'device_registered_ok',
      'device_bound_ok',
      'registration_retry_count',
      'last_registration_attempt',
    ]) {
      await prefs.remove(k);
    }
    try {
      await _storage.delete(key: _userIdKey);
      await _storage.delete(key: _tokenKey);
    } catch (_) {}
    _cachedUserId = null;
    _cachedToken = null;
    _cachedHasLiveSession = null;
    _cachedLastError = null;
    debugPrint('AuthService: identity wiped (mintNew=$mintNew)');
    if (!mintNew) return '';
    return ensureUserId();
  }

  Future<String> ensureUserId() async {
    if (_cachedUserId != null) return _cachedUserId!;
    final prefs = await SharedPreferences.getInstance();
    // Prefer persisted identity — never mint a second UUID for the same install.
    final existing = prefs.getString(_userIdKey);
    if (existing != null && existing.isNotEmpty) {
      _cachedUserId = existing;
      _cachedHasLiveSession = prefs.getBool(_hasSessionKey) ?? false;
      _cachedLastError = prefs.getString(_errorKey);
      return existing;
    }
    // Also honour a device_id written by Wallet on an older build so a
    // hot-upgrade does not create a second backend row.
    final legacy = prefs.getString('device_id');
    if (legacy != null &&
        legacy.isNotEmpty &&
        !legacy.startsWith('device_') &&
        legacy.length >= 8) {
      _cachedUserId = legacy;
      await prefs.setString(_userIdKey, legacy);
      await prefs.setBool(_hasSessionKey, true);
      _cachedHasLiveSession = true;
      debugPrint('AuthService: adopted legacy device_id -> $legacy');
      return legacy;
    }
    final generated = const Uuid().v4();
    _cachedUserId = generated;
    await prefs.setString(_userIdKey, generated);
    await prefs.setString('device_id', generated);
    await prefs.setString('wallet_id', generated);
    await prefs.setBool(_hasSessionKey, true);
    _cachedHasLiveSession = true;
    _cachedLastError = null;
    debugPrint('AuthService: minted stable UUID -> $generated');
    return generated;
  }

  String _generateAndPersistUuid(SharedPreferences prefs) {
    final uuid = const Uuid().v4();
    prefs.setString(_userIdKey, uuid);
    return uuid;
  }

  Future<String?> refreshIfNeeded() async => null;

  String get currentUserId => _cachedUserId ?? '';

  bool get hasLiveSession => _cachedHasLiveSession ?? false;

  String? get lastAuthError => _cachedLastError;

  Future<void> revokeSession() async => null;
}
