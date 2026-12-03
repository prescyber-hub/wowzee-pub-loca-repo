import 'dart:io';
import 'dart:math' as math;
import 'package:flutter/widgets.dart';
import 'package:device_info_plus/device_info_plus.dart';
import 'package:shared_preferences/shared_preferences.dart';

/// Device role detection for the Display Bot MVP.
/// Detects Android TV / Leanback devices or large physical screens treated as "display android".
class DeviceRole {
  static const String _prefsKey = 'is_display_bot';

  /// Returns true if this device should run exclusively in Display Bot (kiosk) mode.
  static Future<bool> isDisplayBot() async {
    final prefs = await SharedPreferences.getInstance();
    final cached = prefs.getBool(_prefsKey);
    if (cached != null) return cached;

    final detected = await _detect();
    await prefs.setBool(_prefsKey, detected);
    return detected;
  }


  static Future<bool> _detect() async {
    if (!Platform.isAndroid) {
      return false;
    }

    try {
      final deviceInfo = DeviceInfoPlugin();
      final androidInfo = await deviceInfo.androidInfo;

      // Strong signal: Android TV / Leanback
      final features = androidInfo.systemFeatures;
      if (features.any((f) => f.contains('leanback') || f.contains('tv'))) {
        return true;
      }

      // Fallback: large physical screen (user-defined "display android" threshold)
      final view = WidgetsBinding.instance.platformDispatcher.views.firstOrNull;
      if (view != null) {
        final physical = view.physicalSize;
        final dpr = view.devicePixelRatio;
        if (dpr > 0) {
          final widthInches = physical.width / dpr / 160.0;
          final heightInches = physical.height / dpr / 160.0;
          final diagonal = math.sqrt(widthInches * widthInches + heightInches * heightInches);
          if (diagonal > 35.0) {
            return true;
          }
        }
      }
    } catch (e) {
      debugPrint('DeviceRole detection error: $e');
    }

    return false;
  }

  /// Returns a human-readable role string for logging / discovery.
  static Future<String> getBotMode() async {
    final isDisplay = await isDisplayBot();
    return isDisplay ? 'BOT_DISPLAY_MODE' : 'STANDARD';
  }
}
