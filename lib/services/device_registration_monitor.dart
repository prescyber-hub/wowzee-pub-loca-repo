import 'dart:async';
import 'package:flutter/foundation.dart';
import 'device_registration_service.dart';

class DeviceRegistrationMonitor {
  static DeviceRegistrationMonitor? _instance;
  Timer? _monitorTimer;
  final Duration _checkInterval = const Duration(minutes: 10); // Check every 10 minutes
  bool _isMonitoring = false;

  // Callback for when registration status changes
  Function(bool isRegistered)? onRegistrationStatusChanged;

  static DeviceRegistrationMonitor get instance {
    _instance ??= DeviceRegistrationMonitor._();
    return _instance!;
  }

  DeviceRegistrationMonitor._();

  /// Start monitoring device registration status
  void startMonitoring() {
    if (_isMonitoring) return;

    _isMonitoring = true;
    debugPrint('🔄 Starting device registration monitoring...');

    // Initial check
    _checkRegistration();

    // Set up periodic checks
    _monitorTimer = Timer.periodic(_checkInterval, (_) {
      _checkRegistration();
    });
  }

  /// Stop monitoring
  void stopMonitoring() {
    _isMonitoring = false;
    _monitorTimer?.cancel();
    _monitorTimer = null;
    debugPrint('🛑 Stopped device registration monitoring');
  }


  Future<void> _checkRegistration() async {
    try {
      final isRegistered = await DeviceRegistrationService.isDeviceRegistered();

      if (!isRegistered) {
        debugPrint('⚠️ Device registration lost - attempting recovery...');
        await DeviceRegistrationService.ensureDeviceRegistered();

        // Check again after attempted registration
        final isNowRegistered = await DeviceRegistrationService.isDeviceRegistered();
        onRegistrationStatusChanged?.call(isNowRegistered);

        if (isNowRegistered) {
          debugPrint('✅ Device registration recovered');
        } else {
          debugPrint('❌ Device registration recovery failed');
        }
      } else {
        onRegistrationStatusChanged?.call(true);
      }
    } catch (e) {
      debugPrint('❌ Registration check failed: $e');
      onRegistrationStatusChanged?.call(false);
    }
  }

}
