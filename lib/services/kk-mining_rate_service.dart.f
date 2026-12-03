import 'dart:convert';
import 'dart:developer' as developer;
import 'package:http/http.dart' as http;
import '../models/mpesa_receipt.dart';
import '../store.dart';
import '../wallet.dart';
import 'package:shared_preferences/shared_preferences.dart';
import '../services/mpesa_receipt_service.dart'; // Ensure this path is correct

// Ensure MpesaReceiptService is defined in the imported file
// If not, define it or verify the correct import path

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

  double getPeerShare(double totalReward, {bool isSolver = false}) {
    double share = totalReward * splitFactor;
    if (isSolver) share *= 1.1; // 10% bonus for PoW solver
    return share.clamp(minReward / 2, maxReward / 2);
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

  /// Update base rate (with validation)
  Future<void> updateBaseRate(double newRate) async {
    if (newRate < _config.minRate || newRate > _config.maxRate) {
      throw Exception('Rate must be between ${_config.minRate} and ${_config.maxRate}');
    }
    
    _config = _config.copyWith(baseRate: newRate);
    await _persistConfig();
    developer.log('📊 Mining rate updated to: $newRate');
  }

  /// Calculate total reward for a transaction
  double calculateTotalReward(MpesaReceipt receipt) {
    double base = _config.calculateTotalReward(receipt.amount);
    
    // Check for repeat peer bonus (sync placeholder; make async in future)
    if (false) { // _isRepeatPeer(receipt.peerId) - TODO: await for async
      base *= 1.05; // 5% bonus
      developer.log('🎁 Repeat peer bonus applied for ${receipt.peerId}');
    }
    
    // Difficulty adjustment (future: based on PoW time)
    // if (miningDuration > 10) base *= 1.1;
    
    return base.clamp(MiningConfig.minReward, MiningConfig.maxReward);
  }

  /// Get individual peer reward
  double getPeerReward(MpesaReceipt receipt, bool isSolver) {
    final total = calculateTotalReward(receipt);
    return _config.getPeerShare(total, isSolver: isSolver);
  }

  /// Check if peer is repeat (for bonus)
  Future<bool> _isRepeatPeer(String peerId) async {
    // Query transactions for this peer
    final device = await _getCurrentDevice();
    if (device == null) return false;
    
    // Ensure MpesaReceiptHelper is defined or imported
        final receipts = await MpesaReceiptService.getReceiptsForDevice(device.id!); // Ensure MpesaReceiptService is defined or imported
    final peerReceipts = receipts.where((r) => r.peerId == peerId).toList();
    
    return peerReceipts.length > 5; // >5 transactions
  }

  /// Can perform mining (rate limiting check)
  Future<bool> canPerformMining(String peerId) async {
    final device = await _getCurrentDevice();
    if (device == null) return false;
    
    // Check daily limit (simplified: 5 zaps/day)
    final today = DateTime.now().toIso8601String().split('T')[0];
    final dailyKey = 'daily_zaps_$today';
    
    final prefs = await SharedPreferences.getInstance();
    final dailyCount = prefs.getInt(dailyKey) ?? 0;
    
    if (dailyCount >= 5) {
      developer.log('⏰ Daily mining limit reached');
      return false;
    }
    
    // Increment counter
    await prefs.setInt(dailyKey, dailyCount + 1);
    return true;
  }

  /// Award mining rewards to both peers
  Future<void> awardMiningRewards({
    required MpesaReceipt receipt,
    required bool payerIsSolver,
    required bool receiverIsSolver,
    String? peerDeviceId,
  }) async {
    if (!await canPerformMining(receipt.peerId)) {
      throw Exception('Mining rate limit exceeded');
    }

    final payerReward = getPeerReward(receipt, payerIsSolver);
    final receiverReward = getPeerReward(receipt, receiverIsSolver);
    
    // Update receipt status and rewards
    await MpesaReceiptService.updateZapStatus(
      receipt.id,
      ZapStatus.completed,
      reward: payerReward + receiverReward, // Total reward
      peerDeviceId: peerDeviceId,
    );

    // Update wallet balances (tokens)
    final wallet = Wallet.instance;
    if (wallet.deviceId != null) {
      await wallet.credit(payerReward, 'Mining reward from ${receipt.peerId}');
      // Note: Receiver updates on their device post-zap consensus
      developer.log('💰 Awarded mining rewards: Payer=$payerReward, Receiver=$receiverReward');
    }
  }

  /// Private helpers

  Future<void> _persistConfig() async {
    final prefs = await SharedPreferences.getInstance();
    await prefs.setString('mining_config', json.encode(_config.toMap()));
  }

  Future<ClientDevice?> _getCurrentDevice() async {
    final wallet = Wallet.instance;
    return wallet.deviceId != null
      ? await getDeviceByDeviceId(wallet.deviceId!)
      : null;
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
