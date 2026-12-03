import 'package:flutter/services.dart';
import 'package:flutter/foundation.dart';

/// Wraps the native DeviceIdentityPlugin for hardware ID + Keystore signing.
class DeviceIdentityService {
  static const _ch = MethodChannel('com.loca_v6/device_identity');

  /// SHA-256 of ANDROID_ID — stable across reinstalls, unique per device.
  static Future<String?> getHardwareId() async {
    try {
      return await _ch.invokeMethod<String>('getHardwareId');
    } catch (e) {
      debugPrint('DeviceIdentity.getHardwareId error: $e');
      return null;
    }
  }

  /// PEM RSA-2048 public key from Android Keystore (generates keypair on first call).
  static Future<String?> getPublicKeyPem() async {
    try {
      return await _ch.invokeMethod<String>('getPublicKeyPem');
    } catch (e) {
      debugPrint('DeviceIdentity.getPublicKeyPem error: $e');
      return null;
    }
  }

  /// Signs [nonce] with the Keystore private key. Returns Base64 signature.
  static Future<String?> signChallenge(String nonce) async {
    try {
      return await _ch.invokeMethod<String>('signChallenge', {'nonce': nonce});
    } catch (e) {
      debugPrint('DeviceIdentity.signChallenge error: $e');
      return null;
    }
  }
}
