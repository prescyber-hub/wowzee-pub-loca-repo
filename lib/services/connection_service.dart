import 'dart:async';
import 'package:http/http.dart' as http;
import 'package:flutter/foundation.dart';
import '../config/app_config.dart';

enum ConnectionStatus { connected, disconnected, checking }

/// Availability signal for landing green dot + wallet Active labels.
///
/// When chainz REST is reachable, **connected** means the chainz base
/// (health root `/`) responds. Purely chainz3 REST — no IDrive e2,
/// Supabase, or Storj references remain.
class ConnectionService extends ChangeNotifier {
  static final ConnectionService _instance = ConnectionService._internal();
  factory ConnectionService() => _instance;
  ConnectionService._internal();

  ConnectionStatus _status = ConnectionStatus.checking;
  Timer? _connectionTimer;
  DateTime? _lastSuccessfulConnection;
  String? _serverInfo;
  int _retryCount = 0;
  static const int maxRetries = 3;

  ConnectionStatus get status => _status;
  DateTime? get lastConnection => _lastSuccessfulConnection;
  String? get serverInfo => _serverInfo;
  bool get isConnected => _status == ConnectionStatus.connected;

  void startMonitoring() {
    debugPrint(
      '🔌 Starting availability monitoring '
      '(catalog=chainz, base=${AppConfig.baseUrl})...',
    );
    _checkConnection();
    _connectionTimer = Timer.periodic(const Duration(seconds: 20), (_) {
      _checkConnection();
    });
  }

  void stopMonitoring() {
    _connectionTimer?.cancel();
    _connectionTimer = null;
  }

  Future<void> _checkConnection() async {
    try {
      await AppConfig.init();
      final response = await http
          .get(Uri.parse('${AppConfig.baseUrl}/'), headers: AppConfig.defaultHeaders)
          .timeout(const Duration(seconds: 5));
      if (response.statusCode > 0 && response.statusCode < 600) {
        _updateStatus(ConnectionStatus.connected);
        _lastSuccessfulConnection = DateTime.now();
        _retryCount = 0;
        _serverInfo = 'chainz ${AppConfig.baseUrl}';
        return;
      }
      _handleConnectionFailure('HTTP ${response.statusCode}');
    } catch (e) {
      _handleConnectionFailure('chainz: $e');
    }
  }

  void _handleConnectionFailure(String error) {
    debugPrint('🔌 probe fail ($error) retry=$_retryCount');
    _retryCount++;
    // Keep "connected" briefly if we spoke to chainz recently — avoids the
    // offline purchase banner during a transient Flask stall.
    final recent = _lastSuccessfulConnection != null &&
        DateTime.now().difference(_lastSuccessfulConnection!) <
            const Duration(seconds: 45);
    if (recent && _status == ConnectionStatus.connected) {
      if (_retryCount <= maxRetries) {
        Timer(Duration(seconds: _retryCount * 2), () => _checkConnection());
      } else {
        _retryCount = 0;
      }
      return;
    }
    if (_retryCount <= maxRetries) {
      Timer(Duration(seconds: _retryCount * 2), () => _checkConnection());
    } else {
      _updateStatus(ConnectionStatus.disconnected);
      _serverInfo = null;
      _retryCount = 0;
    }
  }

  void _updateStatus(ConnectionStatus newStatus) {
    if (_status != newStatus) {
      _status = newStatus;
      notifyListeners();
      debugPrint('🔌 Connection status: $newStatus ($_serverInfo)');
    }
  }


  @override
  void dispose() {
    stopMonitoring();
    super.dispose();
  }
}
