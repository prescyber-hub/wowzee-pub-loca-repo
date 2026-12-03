import 'dart:convert';
import 'dart:developer' as developer;
import 'package:http/http.dart' as http;
import '../models/mpesa_receipt.dart';
import '../store.dart';
import '../wallet.dart';
import 'package:shared_preferences/shared_preferences.dart';

class MiningConfig {
  double baseRate;
  double minRate;
  double maxRate;
  bool autoAdjust;
  DateTime lastUpdated;
  static const double splitFactor = 0.5;
  static const double minReward = 0.1;
  static const double maxReward = 100.0;

  MiningConfig({
    this.baseRate = 0.05, // 5% default
    this.minRate = 0.01,
    this.maxRate = 0.20,
    this.autoAdjust = false,
    DateTime? lastUpdated,
  }) : lastUpdated = lastUpdated ?? DateTime.now();

  double calculateTotalReward(double amount) {
    double base = amount * baseRate;
    // Future: Apply network adjustment if autoAdjust
    return base.clamp(minReward, maxReward);
  }


  Map<String, dynamic> toMap() => {
    'base_rate': baseRate,
    'min_rate': minRate,
    'max_rate': maxRate,
    'auto_adjust': autoAdjust,
    'last_updated': lastUpdated.toIso8601String(),
  };

  factory MiningConfig.fromMap(Map<String, dynamic> map) {
    return MiningConfig(
      baseRate: (map['base_rate'] ?? 0.05).toDouble(),
      minRate: (map['min_rate'] ?? 0.01).toDouble(),
      maxRate: (map['max_rate'] ?? 0.20).toDouble(),
      autoAdjust: map['auto_adjust'] ?? false,
      lastUpdated: DateTime.tryParse(map['last_updated'] ?? '') ?? DateTime.now(),
    );
  }
}

class MiningRateService {
  static final MiningRateService _instance = MiningRateService._internal();
  factory MiningRateService() => _instance;
  MiningRateService._internal();

  MiningConfig _config = MiningConfig();
  bool _isInitialized = false;

  MiningConfig get config => _config;

  /// Initialize service (load from SharedPreferences)
  Future<void> init() async {
    if (_isInitialized) return;
    
    final prefs = await SharedPreferences.getInstance();
    final configMap = prefs.getString('mining_config');
    
    if (configMap != null) {
      try {
        final map = Map<String, dynamic>.from(json.decode(configMap));
        _config = MiningConfig.fromMap(map);
        developer.log('📊 Mining config loaded: rate=${_config.baseRate}');
      } catch (e) {
        developer.log('⚠️ Failed to load mining config: $e');
      }
    }
    
    _isInitialized = true;
  }

  /// Refetch mining rates/ST balance from chainz API as source of truth (enforce clean state)
  Future<void> refetchFromChainz({String? deviceId}) async {
    try {
      developer.log('🔄 Refetching from chainz API for device: $deviceId');
      // Placeholder chainz API endpoint for ST balance/rates (replace with real URL/API key/address)
      final uri = Uri.parse('https://api.chainz.cryptoid.info/v1/balance?coinid=ST&key=YOUR_API_KEY');
      final response = await http.get(uri).timeout(const Duration(seconds: 10));

      if (response.statusCode == 200) {
        final data = json.decode(response.body);
        // Assume response format: {"balance": 0.0, "rate": 0.05} - adjust to real API
        final newBalance = (data['balance'] ?? 0.0).toDouble();
        final newRate = (data['rate'] ?? _config.baseRate).toDouble();

        // Update config with fresh rate
        _config = _config.copyWith(baseRate: newRate);

        // Clear device-specific prefs and set fresh balance
        final prefs = await SharedPreferences.getInstance();
        if (deviceId != null) {
          await prefs.remove('st_balance_$deviceId');
          await prefs.setDouble('st_balance_$deviceId', newBalance);
        }
        await _persistConfig();

        developer.log('✅ Chainz refetch success: balance=$newBalance ST, rate=$newRate');
      } else {
        developer.log('⚠️ Chainz fetch failed: status=${response.statusCode}, body=${response.body}');
      }
    } catch (e) {
      developer.log('❌ Chainz refetch error: $e - fallback to defaults');
      _config = MiningConfig(); // Reset to defaults on error
      await _persistConfig();
    }
  }


  /// Calculate total reward for a transaction
  double calculateTotalReward(MpesaReceipt receipt) {
    final double base = _config.calculateTotalReward(receipt.amount);

    // A repeat-peer bonus was stubbed here behind `if (false)`, with the real
    // check left in a comment because it needed to be awaited. Both the stub
    // and its helper are gone: the branch could never run, so nothing has
    // changed in what a peer is paid. Reinstate it as an async step on
    // calculateTotalReward if the bonus is wanted.
    return base.clamp(MiningConfig.minReward, MiningConfig.maxReward);
  }





  /// Private helpers

  Future<void> _persistConfig() async {
    final prefs = await SharedPreferences.getInstance();
    await prefs.setString('mining_config', json.encode(_config.toMap()));
  }

}

// Extension for MiningConfig copyWith method
extension MiningConfigExtension on MiningConfig {
  MiningConfig copyWith({
    double? baseRate,
    double? minRate,
    double? maxRate,
    bool? autoAdjust,
    DateTime? lastUpdated,
  }) {
    return MiningConfig(
      baseRate: baseRate ?? this.baseRate,
      minRate: minRate ?? this.minRate,
      maxRate: maxRate ?? this.maxRate,
      autoAdjust: autoAdjust ?? this.autoAdjust,
      lastUpdated: lastUpdated ?? this.lastUpdated,
    );
  }
}
