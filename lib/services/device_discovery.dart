import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';
import 'package:flutter/foundation.dart';
import 'package:http/http.dart' as http;
import 'package:shared_preferences/shared_preferences.dart';

class NearbyDevice {
  final String listingId;
  final String ip;
  final String deviceId;
  final String appType;
  final String sessionStatus;
  final int daysRemaining;
  final DateTime lastSeen;

  NearbyDevice({
    required this.listingId,
    required this.ip,
    required this.deviceId,
    required this.appType,
    required this.sessionStatus,
    required this.daysRemaining,
    required this.lastSeen,
  });

  factory NearbyDevice.fromJson(Map<String, dynamic> json) {
    return NearbyDevice(
      listingId: json['listing_id'] ?? '',
      ip: json['ip'] ?? '',
      deviceId: json['device_id'] ?? '',
      appType: json['app_type'] ?? 'unknown',
      sessionStatus: json['session_status'] ?? 'unknown',
      daysRemaining: json['days_remaining'] ?? 0,
      lastSeen: DateTime.tryParse(json['last_seen'] ?? '') ?? DateTime.now(),
    );
  }

  Map<String, dynamic> toJson() {
    return {
      'listing_id': listingId,
      'ip': ip,
      'device_id': deviceId,
      'app_type': appType,
      'session_status': sessionStatus,
      'days_remaining': daysRemaining,
      'last_seen': lastSeen.toIso8601String(),
    };
  }
}

class DeviceDiscoveryService {
  static const int _microServerPort = 8440;
  static const int _discoveryPort = 8441;
  static const String _discoveryMessage = 'MICRO_SERVER_DISCOVERY';

  // Discovery state
  static final Map<String, NearbyDevice> _nearbyDevices = {};
  static RawDatagramSocket? _udpSocket;
  static Timer? _discoveryTimer;
  static bool _isDiscovering = false;

  // Event streams for UI updates
  static final StreamController<Map<String, NearbyDevice>> _devicesController =
      StreamController<Map<String, NearbyDevice>>.broadcast();

  static Stream<Map<String, NearbyDevice>> get devicesStream =>
      _devicesController.stream;

  /// Start network discovery for nearby devices with UDP support
  static Future<Map<String, NearbyDevice>> startDiscovery({
    Duration timeout = const Duration(seconds: 10),
    String? specificRange,
  }) async {
    debugPrint('🔍 Starting UDP device discovery...');

    if (_isDiscovering) {
      debugPrint('⚠️ Discovery already in progress, returning current results');
      return _nearbyDevices;
    }

    _isDiscovering = true;
    _nearbyDevices.clear();

    try {
      // Start UDP listener for discovery broadcasts
      await _startUDPListener();

      // Start periodic broadcasting
      await _startBroadcasting();

      // Scan network for devices
      await _scanNetwork(specificRange);

      // Wait for responses and UDP discoveries
      await Future.delayed(timeout);

      // Stop discovery
      await stopDiscovery();

      debugPrint('✅ UDP discovery complete. Found ${_nearbyDevices.length} devices');
      return Map.from(_nearbyDevices);

    } catch (e) {
      debugPrint('❌ Enhanced device discovery failed: $e');
      await stopDiscovery();
      return {};
    } finally {
      _isDiscovering = false;
    }
  }

  /// Stop network discovery
  static Future<void> stopDiscovery() async {
    debugPrint('🛑 Stopping device discovery...');

    _discoveryTimer?.cancel();
    _discoveryTimer = null;

    _udpSocket?.close();
    _udpSocket = null;

    _isDiscovering = false;
  }




  // Private methods

  static Future<void> _startUDPListener() async {
    try {
      _udpSocket = await RawDatagramSocket.bind(
        InternetAddress.anyIPv4,
        _discoveryPort,
      );

      debugPrint('✅ UDP discovery listener started on port $_discoveryPort');

      _udpSocket!.listen((event) {
        if (event == RawSocketEvent.read) {
          final datagram = _udpSocket!.receive();
          if (datagram != null) {
            final message = String.fromCharCodes(datagram.data);
            _handleUDPMessage(message, datagram.address);
          }
        }
      });
    } catch (e) {
      debugPrint('❌ Failed to start UDP listener: $e');
    }
  }


  static void _handleUDPMessage(String message, InternetAddress address) {
    try {
      if (!message.startsWith(_discoveryMessage)) return;

      final ip = address.address;
      debugPrint('📡 Received UDP discovery message from $ip');

      // Parse the message (format: MICRO_SERVER_DISCOVERY:device_id:port)
      final parts = message.split(':');
      if (parts.length >= 3) {
        final deviceId = parts[1];
        final serverPort = int.tryParse(parts[2]) ?? _microServerPort;

        // Query device status
        _queryDeviceStatus(ip, serverPort, deviceId);
      }
    } catch (e) {
      debugPrint('❌ Error handling UDP message: $e');
    }
  }

  static Future<void> _startBroadcasting() async {
    try {
      final discoverySocket = await RawDatagramSocket.bind(
        InternetAddress.anyIPv4,
        0,
      );

      debugPrint('📡 Starting UDP broadcast discovery');

      // Send broadcast every 2 seconds
      _discoveryTimer = Timer.periodic(const Duration(seconds: 2), (_) async {
        try {
          // Get current device ID
          final prefs = await SharedPreferences.getInstance();
          final deviceId = prefs.getString('device_id') ?? 'unknown_device';

          final message = jsonEncode({
            'type': _discoveryMessage,
            'device_id': deviceId,
            'port': _microServerPort,
          });

          final data = utf8.encode(message);

          // Broadcast to 255.255.255.255
          discoverySocket.send(data, InternetAddress('255.255.255.255'), _discoveryPort);

        } catch (e) {
          debugPrint('❌ Broadcast error: $e');
        }
      });

    } catch (e) {
      debugPrint('❌ Failed to start broadcasting: $e');
    }
  }

  static Future<void> _scanNetwork(String? specificRange) async {
    final ipsToScan = await _getNetworkIPs(specificRange);
    debugPrint('🔍 Scanning ${ipsToScan.length} IP addresses...');

    final futures = <Future>[];

    for (final ip in ipsToScan) {
      futures.add(_queryDeviceStatus(ip, _microServerPort, null));
    }

    await Future.wait(futures);
    debugPrint('✅ Network scan complete');
  }

  static Future<List<String>> _getNetworkIPs(String? specificRange) async {
    // Get network IPs to scan based on actual local interfaces
    final ips = <String>[];
    final localIPs = <String>{}; // Track our own IPs to exclude from scanning

    try {
      // Collect our own IP addresses to exclude from scanning
      final interfaces = await NetworkInterface.list(
        includeLinkLocal: false,
        includeLoopback: false,
      );

      for (final interface in interfaces) {
        for (final addr in interface.addresses) {
          if (addr.type == InternetAddressType.IPv4 &&
              !addr.isLoopback &&
              !addr.address.startsWith('169.254.')) { // Skip APIPA addresses
            localIPs.add(addr.address);
          }
        }
      }

      debugPrint('📍 Local device IPs (excluded from scanning): $localIPs');

      // Add localhost for same-machine testing (but we'll filter self later)
      ips.add('127.0.0.1');

      if (specificRange != null) {
        // Handle specific range scanning
        ips.addAll(_parseSpecificRange(specificRange));
      } else {
        // Auto-detect local network interfaces and scan their subnets
        for (final interface in interfaces) {
          for (final addr in interface.addresses) {
            if (addr.type == InternetAddressType.IPv4 &&
                !addr.isLoopback &&
                !addr.address.startsWith('169.254.')) { // Skip APIPA addresses
              final subnetIPs = _generateSubnetIPs(addr.address);
              ips.addAll(subnetIPs);
            }
          }
        }

        // Fallback to common ranges if no interfaces found
        if (ips.length <= 1) { // Only localhost
          debugPrint('⚠️ No local interfaces detected, using common ranges');
          ips.addAll(_getCommonPrivateRanges());
        }
      }

      // Remove duplicates and our own IPs, then limit
      final uniqueIPs = ips.toSet().difference(localIPs).toList();
      return uniqueIPs.take(200).toList(); // Increased limit for better coverage

    } catch (e) {
      debugPrint('❌ Error detecting network IPs: $e');
      // Ultimate fallback
      return ['127.0.0.1'] + _getCommonPrivateRanges().take(50).toList();
    }
  }

  static List<String> _parseSpecificRange(String range) {
    // Parse CIDR notation like "192.168.1.0/24"
    final ips = <String>[];
    try {
      final parts = range.split('/');
      if (parts.length == 2) {
        final baseIP = parts[0];
        final prefix = int.parse(parts[1]);

        // Simple CIDR parsing for /24 networks
        if (prefix == 24) {
          final baseParts = baseIP.split('.');
          if (baseParts.length == 4) {
            final base = '${baseParts[0]}.${baseParts[1]}.${baseParts[2]}.';
            for (int i = 1; i <= 254; i++) {
              ips.add('$base$i');
            }
          }
        }
      }
    } catch (e) {
      debugPrint('⚠️ Error parsing specific range: $e');
    }
    return ips;
  }

  static List<String> _generateSubnetIPs(String localIP) {
    final ips = <String>[];
    try {
      final parts = localIP.split('.');
      if (parts.length == 4) {
        final base = '${parts[0]}.${parts[1]}.${parts[2]}.';

        // Scan the same subnet (first 3 octets)
        for (int i = 1; i <= 254; i++) {
          final ip = '$base$i';
          // Skip our own IP to avoid self-connection
          if (ip != localIP) {
            ips.add(ip);
          }
        }

        debugPrint('🔍 Scanning subnet for $localIP: $base* (254 IPs)');
      }
    } catch (e) {
      debugPrint('⚠️ Error generating subnet IPs: $e');
    }
    return ips;
  }

  static List<String> _getCommonPrivateRanges() {
    final ips = <String>[];

    // Common private network ranges for fallback
    const ranges = [
      '192.168.1.',    // Most common home network
      '192.168.0.',    // Another common home network
      '10.0.0.',       // Private range for businesses
      '172.16.0.',     // Private range for larger networks
    ];

    for (final range in ranges) {
      for (int i = 1; i <= 254; i++) {
        ips.add('$range$i');
      }
    }

    return ips;
  }

  static Future<void> _queryDeviceStatus(String ip, int port, String? expectedDeviceId) async {
    try {
      // Double-check: Don't query our own IPs (additional safeguard)
      final interfaces = await NetworkInterface.list(includeLoopback: false);
      for (final interface in interfaces) {
        for (final addr in interface.addresses) {
          if (addr.address == ip) {
            debugPrint('🚫 Skipping self-query for own IP: $ip');
            return; // Don't query our own device
          }
        }
      }

      final uri = Uri.parse('http://$ip:$port/api/status');
      final response = await http.get(uri).timeout(const Duration(seconds: 2));

      if (response.statusCode == 200) {
        final appInfo = jsonDecode(response.body) as Map<String, dynamic>;

        final deviceId = appInfo['device_id'] as String?;
        final status = appInfo['status'] as String?;
        final platform = appInfo['platform'] as String?;

        if (deviceId != null && deviceId.isNotEmpty && status == 'running') {
          // Additional check: Don't add ourselves to the device list
          final prefs = await SharedPreferences.getInstance();
          final ourDeviceId = prefs.getString('device_id') ?? 'unknown_device';

          if (deviceId == ourDeviceId) {
            debugPrint('🚫 Skipping self-device: $deviceId (our own device)');
            return; // Don't add our own device to the list
          }

          debugPrint('🎯 Found peer device: $deviceId at $ip:$port');

          // Get session status if possible
          await _getSessionStatus(ip, port, deviceId, platform ?? 'unknown');
        }
      }
    } catch (e) {
      // Device not responding, skip silently
    }
  }

  static Future<void> _getSessionStatus(String ip, int port, String deviceId, String platform) async {
    try {
      final uri = Uri.parse('http://$ip:$port/api/session/status/$deviceId');
      final response = await http.get(uri).timeout(const Duration(seconds: 1));

      if (response.statusCode == 200) {
        final sessionData = jsonDecode(response.body) as Map<String, dynamic>;
        final sessionStatus = sessionData['session_status'] as String? ?? 'unknown';
        final daysRemaining = sessionData['days_remaining'] as int? ?? 0;

        // Create device entry
        final appType = _detectAppType(platform);
        final listingId = _generateListingId(ip, deviceId, appType);

        final device = NearbyDevice(
          listingId: listingId,
          ip: ip,
          deviceId: deviceId,
          appType: appType,
          sessionStatus: sessionStatus,
          daysRemaining: daysRemaining,
          lastSeen: DateTime.now(),
        );

        _nearbyDevices[listingId] = device;

        // Notify listeners
        _devicesController.add(Map.from(_nearbyDevices));

        debugPrint('📱 Added device: $listingId ($sessionStatus, $daysRemaining days)');
      }
    } catch (e) {
      // Session query failed, but device is still valid (unknown session state)
      final appType = _detectAppType(platform);
      final listingId = _generateListingId(ip, deviceId, appType);

      final device = NearbyDevice(
        listingId: listingId,
        ip: ip,
        deviceId: deviceId,
        appType: appType,
        sessionStatus: 'unknown',
        daysRemaining: 0,
        lastSeen: DateTime.now(),
      );

      _nearbyDevices[listingId] = device;
      _devicesController.add(Map.from(_nearbyDevices));

      debugPrint('📱 Added device (session unknown): $listingId');
    }
  }

  static String _detectAppType(String platform) {
    if (platform.toLowerCase().contains('android')) {
      return 'apk';
    }
    return 'linux';
  }

  static String _generateListingId(String ip, String deviceId, String appType) {
    final cleanIp = ip.replaceAll('.', '_');
    return '${appType}_${deviceId}_${cleanIp}';
  }

  /// MVP: Filter devices to only BOT_DISPLAY_MODE devices (for sender-side 2nd tap)
  static List<Map<String, dynamic>> filterDisplayBots(List<Map<String, dynamic>> devices) {
    return devices.where((d) {
      final mode = d['bot_mode']?.toString() ?? 'STANDARD';
      return mode == 'BOT_DISPLAY_MODE';
    }).toList();
  }
}

// Import needed for SharedPreferences in UDP broadcasting
// This needs to be imported at the top level in the actual file
// import 'package:shared_preferences/shared_preferences.dart';
