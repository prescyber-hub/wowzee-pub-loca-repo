// activation_manager.dart
import 'package:flutter/foundation.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'dart:convert';
import 'dart:io';

class ActivationManager extends ChangeNotifier {
  static final ActivationManager _instance = ActivationManager._internal();
  factory ActivationManager() => _instance;
  ActivationManager._internal();

  final Map<String, bool> _activationStatus = {
    'Delivery': false,
    'Streaming': false,
  };

  final Map<String, Map<String, double>> _locations = {
    'Delivery': {},
    'Streaming': {},
  };

  final Map<String, String> _activationInfo = {
    'Delivery': '',
    'Streaming': '',
  };


  Map<String, double>? getLocation(String menu) {
    return _locations[menu]?.isNotEmpty == true ? _locations[menu] : null;
  }



  void setLocation(String menu, double lat, double lon) {
    _locations[menu] = {'lat': lat, 'lon': lon};
    notifyListeners();
  }

  void clearLocation(String menu) {
    _locations[menu] = {};
    notifyListeners();
  }


  Future<void> setLocationInPreferences(String key, double lat, double lon) async {
    final prefs = await SharedPreferences.getInstance();
    await prefs.setString('${key}_lat', lat.toString());
    await prefs.setString('${key}_lon', lon.toString());
    
    // Update in-memory map
    _locations[key] = {'lat': lat, 'lon': lon};
    
    // Notify listeners for UI updates
    notifyListeners();
    
    debugPrint('📍 Location set in prefs and memory: $key -> lat=$lat, lon=$lon');
  }

  Map<String, double>? getLocationFromMemory(String key) {
    // First check in-memory cache
    if (_locations.containsKey(key)) {
      debugPrint('📍 Location found in memory for $key: ${_locations[key]}');
      return _locations[key];
    }
    
    // If not in memory, try to load from SharedPreferences synchronously
    // Note: This is a fallback - ideally should be loaded at app start
    debugPrint('📍 Location not found in memory for $key, checking SharedPreferences...');
    return null; // Return null to trigger SharedPreferences check in caller
  }



  void resetAll() {
    _activationStatus.updateAll((key, value) => false);
    _activationInfo.updateAll((key, value) => '');
    _locations.updateAll((key, value) => {});
    notifyListeners();
  }
}

/// ==================== SET LOCATION ====================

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
    
    final type = data['type'] as String?;
    final lat = data['lat'] as double?;
    final lon = data['lon'] as double?;
    
    if (type == null || lat == null || lon == null) {
      request.response
        ..statusCode = HttpStatus.badRequest
        ..headers.contentType = ContentType.json
        ..write(jsonEncode({
          'error': 'Missing required fields: type, lat, lon',
          'status': 'error'
        }));
      return;
    }

    if (type != 'customer' && type != 'tweaker') {
      request.response
        ..statusCode = HttpStatus.badRequest
        ..headers.contentType = ContentType.json
        ..write(jsonEncode({
          'error': 'Invalid type. Use "customer" or "tweaker"',
          'status': 'error'
        }));
      return;
    }

    // Set location in prefs (for regular customers, use 'Delivery' key)
    final activationManager = ActivationManager();
    await activationManager.setLocationInPreferences('Delivery', lat, lon);  // Fixed: Use async method

    request.response
      ..statusCode = HttpStatus.ok
      ..headers.contentType = ContentType.json
      ..write(jsonEncode({
        'success': true,
        'message': '$type location set successfully',
        'lat': lat,
        'lon': lon
      }));

  } catch (e) {
    print('Set location error: $e');
    request.response
      ..statusCode = HttpStatus.internalServerError
      ..headers.contentType = ContentType.json
      ..write(jsonEncode({
        'error': 'Failed to set location: $e',
        'status': 'error'
      }));
  }
}
