import 'dart:async';
import 'package:http/http.dart' as http;
import 'package:flutter/foundation.dart';
import '../config/app_config.dart';
import 'e2_availability_service.dart';

enum ConnectionStatus { connected, disconnected, checking }

/// Availability signal for landing green dot + wallet Active labels.
///
/// When [AppConfig.e2AvailabilityEnabled], **connected** means the e2 public
/// catalog is reachable (architecture path). chainz2 HTTP is optional fallback.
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
      '(e2=${AppConfig.e2AvailabilityEnabled}, base=${AppConfig.baseUrl})...',
    );
    _checkConnection();
    _connectionTimer = Timer.periodic(const Duration(seconds: 15), (_) {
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

      if (AppConfig.e2AvailabilityEnabled) {
        // Architecture: status reflects e2 only — no APK → chainz2 probe.
        final ok = await E2AvailabilityService.instance.probeReachable();
        if (ok) {
          _updateStatus(ConnectionStatus.connected);
          _lastSuccessfulConnection = DateTime.now();
          _retryCount = 0;
          _serverInfo = 'Availability store (e2)';
          debugPrint('✅ e2 catalog reachable');
          return;
        }
        _handleConnectionFailure('e2 unreachable');
        return;
      }

      final response = await http
          .get(
            Uri.parse('${AppConfig.baseUrl}/connection-status'),
            headers: {
              ...AppConfig.defaultHeaders,
              'User-Agent': 'LocaV6-Mobile-App-${AppConfig.MODE}',
            },
          )
          .timeout(const Duration(seconds: 8));

      if (response.statusCode == 200) {
        _updateStatus(ConnectionStatus.connected);
        _lastSuccessfulConnection = DateTime.now();
        _retryCount = 0;
        _serverInfo = AppConfig.isTunnelMode ? 'Tunnel Server' : 'Server Online';
        return;
      }
      _handleConnectionFailure('HTTP ${response.statusCode}');
    } catch (e) {
      debugPrint('❌ Availability check failed: $e');
      _handleConnectionFailure(e.toString());
    }
  }

  void _handleConnectionFailure(String error) {
    _retryCount++;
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
