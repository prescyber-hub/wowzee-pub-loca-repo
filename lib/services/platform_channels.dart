import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';

/// Platform Channels for SIM Card and SMS functionality
/// Direct native API access without third-party packages
class PlatformChannels {
  static const MethodChannel _simChannel = MethodChannel('com.loca_v6/sim_info');
  static const MethodChannel _smsChannel = MethodChannel('com.loca_v6/sms_info');
  static const EventChannel _smsIncomingChannel =
      EventChannel('com.loca_v6/sms_incoming');

  /// Real-time stream of incoming M-Pesa SMS (from the MPESA sender only),
  /// emitted by the native BroadcastReceiver. Each event is
  /// {sender, body, timestamp}. Used by the elected admin to auto-upload every
  /// received receipt for silent auto-reconcile. Listening starts the receiver;
  /// cancelling stops it.
  static Stream<Map<String, dynamic>> get incomingMpesaSms =>
      _smsIncomingChannel.receiveBroadcastStream().map(
            (e) => Map<String, dynamic>.from(e as Map),
          );

  /// SIM Card Information
  static Future<Map<String, dynamic>> getSimInfo() async {
    try {
      final result = await _simChannel.invokeMethod('getSimInfo');
      return Map<String, dynamic>.from(result ?? {});
    } on PlatformException catch (e) {
      print('Error getting SIM info: ${e.message}');
      return {};
    } on MissingPluginException {
      // Desktop/web builds register no SimInfoPlugin (Android-only channel).
      debugPrint('SimInfo channel unavailable on this platform');
      return {};
    }
  }

  /// Requests READ_PHONE_STATE + READ_PHONE_NUMBERS natively (permission_handler
  /// cannot request READ_PHONE_NUMBERS). Returns {permission: granted-bool}.
  /// Call this before getSimInfo() so the brute-force MSISDN read has the
  /// permissions its paths need. Safe to call repeatedly — returns immediately
  /// if already granted.
  static Future<bool> requestPhonePermissions() async {
    try {
      final result = await _simChannel.invokeMethod('requestPhonePermissions');
      final map = Map<String, dynamic>.from(result ?? {});
      // "granted enough" = at least READ_PHONE_STATE; READ_PHONE_NUMBERS is a
      // bonus that unlocks more brute-force paths but isn't strictly required.
      return map.values.any((v) => v == true);
    } on PlatformException catch (e) {
      print('Error requesting phone permissions: ${e.message}');
      return false;
    } on MissingPluginException {
      // Android-only channel; desktop builds have no handler.
      debugPrint('Phone-permission channel unavailable on this platform');
      return false;
    }
  }

  /// SMS Information
  static Future<Map<String, dynamic>> getSmsInfo() async {
    try {
      final result = await _smsChannel.invokeMethod('getSmsInfo');
      return Map<String, dynamic>.from(result ?? {});
    } on PlatformException catch (e) {
      print('Error getting SMS info: ${e.message}');
      return {};
    }
  }

  /// Query SMS inbox for the most recent MPESA message after a given timestamp.
  /// Used by the reload request flow to auto-scan the user's sent confirmation.
  /// Returns: { address, body, date } or null if not found / no permission.
  static Future<Map<String, dynamic>?> queryMpesaSmsAfter(int timestampMs) async {
    try {
      final result = await _smsChannel.invokeMethod('querySmsAfter', {
        'timestampMs': timestampMs,
        'sender': 'MPESA',
      });
      if (result == null) return null;
      return Map<String, dynamic>.from(result);
    } on PlatformException catch (e) {
      print('Error querying MPESA SMS: ${e.message}');
      return null;
    }
  }

  /// Check SMS Permissions
  static Future<bool> checkSmsPermission() async {
    try {
      final result = await _smsChannel.invokeMethod('checkSmsPermission');
      return result == true;
    } on PlatformException catch (e) {
      print('Error checking SMS permission: ${e.message}');
      return false;
    }
  }

  /// Request SMS Permissions
  static Future<bool> requestSmsPermission() async {
    try {
      final result = await _smsChannel.invokeMethod('requestSmsPermission');
      return result == true;
    } on PlatformException catch (e) {
      print('Error requesting SMS permission: ${e.message}');
      return false;
    }
  }
}

/// SIM Card Data Model
class SimInfo {
  final String carrierName;
  final String countryIso;
  final String mobileNetworkCode;
  final String mobileCountryCode;
  final bool isNetworkRoaming;
  final String simState;
  final String line1Number; // MSISDN from brute-force read; "" if unavailable

  SimInfo({
    required this.carrierName,
    required this.countryIso,
    required this.mobileNetworkCode,
    required this.mobileCountryCode,
    required this.isNetworkRoaming,
    required this.simState,
    this.line1Number = '',
  });

  /// True when the SIM actually yielded a phone number (many prepaid SIMs
  /// don't store one, so this is often false — callers fall back to device id).
  bool get hasNumber => line1Number.trim().isNotEmpty;

  factory SimInfo.fromMap(Map<String, dynamic> map) {
    return SimInfo(
      carrierName: map['carrierName'] ?? 'Unknown',
      countryIso: map['countryIso'] ?? '',
      mobileNetworkCode: map['mobileNetworkCode'] ?? '',
      mobileCountryCode: map['mobileCountryCode'] ?? '',
      isNetworkRoaming: map['isNetworkRoaming'] ?? false,
      simState: map['simState'] ?? 'UNKNOWN',
      line1Number: (map['line1Number'] ?? '').toString(),
    );
  }

  Map<String, dynamic> toMap() {
    return {
      'carrierName': carrierName,
      'countryIso': countryIso,
      'mobileNetworkCode': mobileNetworkCode,
      'mobileCountryCode': mobileCountryCode,
      'isNetworkRoaming': isNetworkRoaming,
      'simState': simState,
      'line1Number': line1Number,
    };
  }

  @override
  String toString() {
    return 'SimInfo(carrier: $carrierName, roaming: $isNetworkRoaming, state: $simState)';
  }
}

/// SMS Information Data Model
class SmsInfo {
  final int totalMessages;
  final int unreadMessages;
  final bool smsEnabled;
  final String lastSmsTime;

  SmsInfo({
    required this.totalMessages,
    required this.unreadMessages,
    required this.smsEnabled,
    required this.lastSmsTime,
  });

  factory SmsInfo.fromMap(Map<String, dynamic> map) {
    return SmsInfo(
      totalMessages: map['totalMessages'] ?? 0,
      unreadMessages: map['unreadMessages'] ?? 0,
      smsEnabled: map['smsEnabled'] ?? false,
      lastSmsTime: map['lastSmsTime'] ?? '',
    );
  }

  Map<String, dynamic> toMap() {
    return {
      'totalMessages': totalMessages,
      'unreadMessages': unreadMessages,
      'smsEnabled': smsEnabled,
      'lastSmsTime': lastSmsTime,
    };
  }

  @override
  String toString() {
    return 'SmsInfo(total: $totalMessages, unread: $unreadMessages, enabled: $smsEnabled)';
  }
}
