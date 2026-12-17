import 'dart:async';
import 'services/receipt_service.dart';
import 'services/admin_sms_reconciler.dart';
import 'dart:convert';
import 'dart:io';
import 'dart:math';
import 'package:flutter/foundation.dart';
import 'package:shared_preferences/shared_preferences.dart';
// (the direct http import went with submitPayment/startPolling - wallet now
// reaches chainz2 only through MpesaClient.client)
import 'config/app_config.dart';
import 'store.dart';
import 'services/device_identity_service.dart';
import 'services/device_registration_service.dart';
import 'services/auth_service.dart';
import 'services/chain_client.dart';
import 'services/handshake_logger.dart';
import 'services/platform_channels.dart';
import 'package:permission_handler/permission_handler.dart';

/// Wallet transaction model
class WalletTransaction {
  final String id;
  final String type; // deposit | purchase_token | item_purchase
  final double amount;
  final String status;
  final DateTime timestamp;

  WalletTransaction({
    required this.id,
    required this.type,
    required this.amount,
    required this.status,
    required this.timestamp,
  });

  Map<String, dynamic> toJson() => {
    "id": id,
    "type": type,
    "amount": amount,
    "status": status,
    "timestamp": timestamp.toIso8601String(),
  };

  static WalletTransaction fromJson(Map<String, dynamic> json) {
    return WalletTransaction(
      id: json["id"].toString(),
      type: json["type"] ?? "unknown",
      amount:
          (json["amount"] ??
                  json["amount_paid"] ??
                  json["tokens_received"] ??
                  json["token_cost"] ??
                  0)
              .toDouble(),
      status: json["status"] ?? "done",
      timestamp:
          DateTime.tryParse(
            json["timestamp"] ??
                json["created_at"] ??
                DateTime.now().toIso8601String(),
          ) ??
          DateTime.now(),
    );
  }
}

/// Wallet Singleton
class Wallet extends ChangeNotifier {
  static final Wallet instance = Wallet._internal();

  double _balance = 0;
  bool _accountTweaked = false;
  final List<Tx> _transactions = [];
  bool _isOffline = false;
  DateTime? _suppressStaleBalanceUntil;
  double? _suppressStaleAtOrAbove;

  Wallet._internal();

  double get balance => _balance;
  bool get accountTweaked => _accountTweaked;
  bool get isOffline => _isOffline;

  List<Tx> get transactions => List.unmodifiable(_transactions);

  String _uiSignature() {
    final tx = _transactions
        .map(
          (t) =>
              '${t.transactionId}|${t.type}|${t.amount}|${t.item}|${t.category}',
        )
        .join(';');
    return '${_balance.toStringAsFixed(2)}|$_isOffline|$_accountTweaked|$tx';
  }

  /// Skip notify when a poll returned the same balance and rows. A notify on
  /// every tick rebuilds the top bar and the wallet list (image flash).
  void _notifyIfChanged(String before) {
    if (_uiSignature() != before) notifyListeners();
  }

  Future<void> debit(double amount, String itemTitle) async {
    if (_deviceId == null) {
      await init();
      if (_deviceId == null) return;
    }
    try {
      // Sync to backend first and get txn_id
      final adjustResult = await adjustTokens(-amount.toInt());
      final backendTxnId = adjustResult?['transaction_id'];
      debugPrint('💾 Synced debit to Chainz: -$amount, txn_id: $backendTxnId');
      // Log transaction locally using backend txn_id
      await addTransaction(
        type: 'debit',
        amount: amount,
        item: itemTitle,
        transactionId:
            backendTxnId ?? 'debit_${DateTime.now().millisecondsSinceEpoch}',
      );
      // Refresh to pull updated balance
      await refreshWallet();
      notifyListeners();
    } catch (e) {
      debugPrint('❌ Debit error: $e');
    }
  }

  /// Push a server-side token total into the UI immediately (TAC/SMS redeem).
  Future<void> applyRemoteBalance(double tokens) async {
    _balance = tokens;
    _isOffline = false;
    try {
      final prefs = await SharedPreferences.getInstance();
      await prefs.setDouble('balance', _balance);
      if (_deviceId != null) {
        final d = await getDeviceByDeviceId(_deviceId!);
        if (d != null && d.tokens != _balance.toInt()) {
          await updateDeviceTokens(_deviceId!, _balance.toInt() - d.tokens);
        }
      }
    } catch (_) {}
    notifyListeners();
    debugPrint('💰 applyRemoteBalance -> $_balance');
  }

  Future<void> credit(
    double amount,
    String itemTitle, {
    String? transactionId,
  }) async {
    if (_deviceId == null) {
      await init();
      if (_deviceId == null) return;
    }
    try {
      // Sync to backend first and get txn_id
      final adjustResult = await adjustTokens(amount.toInt());
      final backendTxnId = adjustResult?['transaction_id'] ?? transactionId;
      debugPrint(
        '💾 [tweaker-credit] Synced credit to Chainz: +$amount, txn_id: $backendTxnId',
      );
      // Log transaction locally using backend txn_id
      await addTransaction(
        type: 'credit',
        amount: amount,
        item: itemTitle,
        transactionId: backendTxnId,
      );
      // Refresh to pull updated balance
      await refreshWallet();
      notifyListeners();
    } catch (e) {
      debugPrint('❌ Credit error: $e');
    }
  }

  Future<void> addTransaction({
    required String type,
    required double amount,
    required String item,
    String? transactionId, // Allow passing a transaction ID
    String? category,
  }) async {
    debugPrint(
      'Debug: addTransaction entry: type=$type, amount=$amount, item=$item, txnId=$transactionId, category=$category',
    );
    // Retrieve the last transaction ID if not provided
    if (transactionId == null || transactionId.isEmpty) {
      transactionId = 'txn_${DateTime.now().millisecondsSinceEpoch}';
      debugPrint('Debug: Generated new txnId=$transactionId from timestamp');
    }
    debugPrint('Debug: addTransaction generated txnId=$transactionId');

    // Get correct client_device_id if available, insert if not found
    int clientDeviceId = 1; // Default fallback
    if (_deviceId != null) {
      var device = await getDeviceByDeviceId(_deviceId!);
      debugPrint(
        'Debug: getDeviceByDeviceId for $_deviceId returned: ${device?.toMap() ?? "null"}',
      );
      if (device == null) {
        // Insert new device if not found
        device = ClientDevice(
          deviceId: _deviceId!,
          walletId: _walletId ?? _deviceId!,
          tokens: 0,
        );
        final newDeviceId = await insertDevice(device);
        device = await getDeviceByDeviceId(_deviceId!); // Fetch updated
        if (device != null) {
          clientDeviceId = device.id!;
          debugPrint(
            '🔗 Inserted new device with id: $clientDeviceId for $_deviceId',
          );
        } else {
          debugPrint(
            'Debug: Inserted device but fetch returned null, using fallback clientDeviceId=1',
          );
        }
      } else {
        clientDeviceId = device.id!;
      }
      debugPrint(
        '🔗 Using client_device_id: $clientDeviceId for device $_deviceId',
      );
    } else {
      debugPrint(
        'Debug: _deviceId null in addTransaction, using fallback clientDeviceId=1',
      );
    }

    debugPrint(
      'Debug: About to create and insert txn with clientDeviceId=$clientDeviceId, type=$type',
    );

    final transaction = Tx(
      clientDeviceId: clientDeviceId,
      type: type,
      amount: amount,
      item: item, // Populate the item field
      transactionId: transactionId,
      category: category,
      createdAt: DateTime.now().toIso8601String(),
    );

    // Check if transaction already exists by transaction_id
    final db = await DatabaseProvider().database;
    final existing = await db.query(
      'transactions',
      where: 'transaction_id = ? AND client_device_id = ?',
      whereArgs: [transactionId, clientDeviceId],
      limit: 1,
    );
    debugPrint(
      'Debug: addTransaction existing check for $transactionId returned ${existing.length} rows',
    );
    if (existing.isNotEmpty) {
      debugPrint('Transaction already exists: $transactionId');
      if (!_transactions.any((t) => t.transactionId == transactionId)) {
        _transactions.add(Tx.fromMap(existing.first));
        notifyListeners();
      }
      return;
    }
    debugPrint(
      'Debug: No existing txn for $transactionId, clientDeviceId=$clientDeviceId, proceeding to insert',
    );

    // Insert into the database
    try {
      debugPrint(
        'Debug: addTransaction about to call insertTransaction for $transactionId',
      );
      await insertTransaction(transaction);
      _transactions.add(transaction);
      debugPrint(
        'Debug: addTransaction insertTransaction returned successfully for $transactionId',
      );
      debugPrint(
        '✅ Transaction added to database (device_id: $clientDeviceId): ${transaction.toMap()}',
      );
      notifyListeners();
    } catch (e) {
      debugPrint('❌ Failed to add transaction to database: $e');
      debugPrint(
        'Debug: clientDeviceId=$clientDeviceId, transaction=${transaction.toMap()}, DB error details: ${e.toString()}',
      );
    }
  }

  Future<List<Tx>> getTransactions() async {
    if (_deviceId == null) return [];
    final device = await getDeviceByDeviceId(_deviceId!);
    if (device == null) return [];
    return getTransactionsForDevice(device.id!);
  }

  String? _walletId;
  String? _deviceId;
  Timer? _refreshTimer;
  Future<void>? _refreshInFlight;
  bool _flushingPendingPurchases = false;
  DateTime? _lastTransactionsFetchAt;

  static const _pendingPurchasesKey = 'pending_purchases_v1';

  Future<void> _enqueuePendingPurchase({
    required String transactionId,
    required double tokenCost,
    String? item,
    String? category,
  }) async {
    final prefs = await SharedPreferences.getInstance();
    final raw = prefs.getString(_pendingPurchasesKey);
    final list = <Map<String, dynamic>>[];
    if (raw != null && raw.isNotEmpty) {
      try {
        final decoded = jsonDecode(raw);
        if (decoded is List) {
          for (final e in decoded) {
            if (e is Map) list.add(Map<String, dynamic>.from(e));
          }
        }
      } catch (_) {}
    }
    list.add({
      'transaction_id': transactionId,
      'token_cost': tokenCost,
      'item': item,
      'category': category,
      'device_id': _deviceId,
      'queued_at': DateTime.now().toUtc().toIso8601String(),
    });
    await prefs.setString(_pendingPurchasesKey, jsonEncode(list));
  }

  Future<void> flushPendingPurchases() async {
    if (_deviceId == null || _flushingPendingPurchases) return;
    _flushingPendingPurchases = true;
    try {
      final prefs = await SharedPreferences.getInstance();
      final raw = prefs.getString(_pendingPurchasesKey);
      if (raw == null || raw.isEmpty) return;
      final list = <Map<String, dynamic>>[];
      try {
        final decoded = jsonDecode(raw);
        if (decoded is List) {
          for (final e in decoded) {
            if (e is Map) list.add(Map<String, dynamic>.from(e));
          }
        }
      } catch (_) {
        return;
      }
      if (list.isEmpty) return;
      final remaining = <Map<String, dynamic>>[];
      final client = await MpesaClient.client;
      for (final row in list) {
        final txnId = (row['transaction_id'] ?? '').toString();
        final cost = (row['token_cost'] as num?)?.toDouble() ?? 0;
        if (txnId.isEmpty || cost <= 0) continue;
        try {
          final response = await client.post(
            Uri.parse('${AppConfig.baseUrl}/transactions'),
            headers: {'Content-Type': 'application/json'},
            body: jsonEncode({
              'device_id': _deviceId,
              'type': 'item_purchase',
              'transaction_id': txnId,
              'token_cost': cost,
              'item': row['item'],
              'category': row['category'],
            }),
          );
          final data = jsonDecode(response.body);
          if (response.statusCode == 200 && data['success'] == true) {
            debugPrint('✅ flushed offline purchase $txnId');
          } else {
            remaining.add(row);
          }
        } catch (_) {
          remaining.add(row);
        }
      }
      await prefs.setString(_pendingPurchasesKey, jsonEncode(remaining));
    } finally {
      _flushingPendingPurchases = false;
    }
  }

  Future<Map<String, dynamic>> clearLocalCaches({
    bool balance = true,
    bool pendingPurchases = true,
    bool transactions = false,
  }) async {
    final prefs = await SharedPreferences.getInstance();
    final out = <String, dynamic>{};
    if (pendingPurchases) {
      await prefs.remove(_pendingPurchasesKey);
      out['pending_purchases_cleared'] = true;
    }
    if (balance) {
      await prefs.remove('balance');
      _balance = 0;
      out['balance_cleared'] = true;
    }
    if (transactions && _deviceId != null) {
      try {
        final db = await DatabaseProvider().database;
        final id = await _getClientDeviceId();
        if (id != null) {
          final n = await db.delete(
            'transactions',
            where: 'client_device_id = ?',
            whereArgs: [id],
          );
          out['transactions_deleted'] = n;
        }
        _transactions.clear();
      } catch (e) {
        out['transactions_error'] = e.toString();
      }
    }
    notifyListeners();
    return out;
  }

  String? get walletId => _walletId;
  String? get deviceId => _deviceId;
  List<WalletTransaction> get walletTransactions =>
      List.unmodifiable(_transactions);

  /// Use AppConfig.baseUrl for backend

  /// Initialize wallet
  Future<void> init() async {
    await HandshakeLogger.instance.init();
    await AppConfig.loadAdminStatus();
    // Activate the background SMS reconciler on boot for an admin device. It
    // self-gates to admin-only and rides the micro-server's foreground service
    // (which keeps this isolate alive), so an elected admin keeps auto-
    // reconciling incoming M-Pesa SMS even when the app is backgrounded.
    AdminSmsReconciler.instance.ensureActive();

    final prefs = await SharedPreferences.getInstance();

    // Identity: AUTH UUID is the wallet root (device_id = wallet_id).
    // Hardware ID remains available for admin Keystore signing, not for row keys.
    try {
      final authId = await AuthService.instance.ensureUserId();
      _deviceId = authId;
      _walletId = authId;
    } catch (e) {
      debugPrint('⚠️ Wallet.init AuthService failed: $e');
      _deviceId = prefs.getString("device_id");
      _walletId = prefs.getString("wallet_id") ?? _deviceId;
    }
    if (_deviceId == null || _deviceId!.isEmpty) {
      // Last resort — never device_${timestamp}
      _deviceId = prefs.getString("device_id");
      if (_deviceId == null || _deviceId!.startsWith('device_')) {
        _deviceId = DateTime.now().toUtc().millisecondsSinceEpoch.toString();
      }
    }
    _walletId ??= _deviceId;
    await prefs.setString("device_id", _deviceId!);
    await prefs.setString("wallet_id", _walletId!);

    // Seed last-known balance + transactions from local DB first (offline cold start)
    await _seedFromLocal();

    await HandshakeLogger.instance.log(
      'init',
      HandshakeStatus.ok,
      'device_id=${_deviceId!.length > 12 ? _deviceId!.substring(0, 12) : _deviceId}…',
    );

    // Single registration path: DeviceRegistrationService owns /device/add.
    // Calling _registerWithServer here as well was creating a second backend
    // row when Auth UUID and a concurrent register raced, or when hot-restart
    // re-entered before prefs settled.
    try {
      await DeviceRegistrationService.ensureDeviceRegistered();
    } catch (e) {
      debugPrint('⚠️ Wallet.init registration: $e');
    }
    await refreshWallet();
    await _maybeElectAsAdmin(_deviceId!);

    _refreshTimer?.cancel();
    _refreshTimer = Timer.periodic(
      const Duration(seconds: 12),
      (_) => refreshWallet(),
    );
  }

  /// Legacy entry point — now delegates to the single registration service
  /// so Wallet and main() cannot create two backend rows.
  Future<void> _registerWithServer(String deviceId) async {
    await HandshakeLogger.instance.log(
      'register',
      HandshakeStatus.pending,
      'Delegating to DeviceRegistrationService',
    );
    try {
      await DeviceRegistrationService.ensureDeviceRegistered();
      await HandshakeLogger.instance.log(
        'register',
        HandshakeStatus.ok,
        'via DeviceRegistrationService',
      );
      debugPrint('🔗 _registerWithServer: registered device $deviceId');
      return;
      // Unreachable legacy HTTP path kept for reference / emergency patch.
      // ignore: dead_code
      final client = await MpesaClient.client;
      final res = await client
          .post(
            Uri.parse("${AppConfig.baseUrl}/device/add"),
            headers: {"Content-Type": "application/json"},
            body: jsonEncode({"device_id": deviceId}),
          )
          .timeout(const Duration(seconds: 8));

      if (res.statusCode == 200) {
        final data = jsonDecode(res.body);
        _walletId = data["wallet_id"] ?? deviceId;
        _deviceId = data["device_id"] ?? deviceId;
        final fetchedTokens =
            (data["tokens"] as num?)?.toInt() ?? _balance.toInt();
        _balance = fetchedTokens.toDouble();
        _isOffline = false;

        // Sync to local DB
        if (_deviceId != null) {
          var device = await getDeviceByDeviceId(_deviceId!);
          if (device == null) {
            device = ClientDevice(
              deviceId: _deviceId!,
              walletId: _walletId!,
              tokens: fetchedTokens,
            );
            await insertDevice(device);
            debugPrint('🔗 Inserted new device in DB after Chainz register');
          } else {
            final currentTokens = device.tokens;
            if (currentTokens != fetchedTokens) {
              await updateDeviceTokens(
                _deviceId!,
                fetchedTokens - currentTokens,
              );
              debugPrint(
                '🔗 Synced DB tokens to Chainz after register: $fetchedTokens',
              );
            }
          }
        }

        final prefs = await SharedPreferences.getInstance();
        await prefs.setString("wallet_id", _walletId!);
        await prefs.setString("device_id", _deviceId!);

        debugPrint(
          "✅ Device registered with Chainz: $_deviceId ($_walletId), tokens: $fetchedTokens",
        );
        await HandshakeLogger.instance.log(
          'register',
          HandshakeStatus.ok,
          'tokens=$fetchedTokens',
        );

        // Layer B: register Keystore public key on backend
        final pubKeyPem = await DeviceIdentityService.getPublicKeyPem();
        if (pubKeyPem != null) {
          try {
            final keyRes = await client.post(
              Uri.parse('${AppConfig.baseUrl}/device/add'),
              headers: {'Content-Type': 'application/json'},
              body: jsonEncode({
                'device_id': _deviceId,
                'public_key': pubKeyPem,
              }),
            );
            await HandshakeLogger.instance.log(
              'keystore',
              keyRes.statusCode == 200
                  ? HandshakeStatus.ok
                  : HandshakeStatus.fail,
              keyRes.statusCode == 200
                  ? 'Public key registered'
                  : 'HTTP ${keyRes.statusCode}',
            );
          } catch (e) {
            await HandshakeLogger.instance.log(
              'keystore',
              HandshakeStatus.fail,
              'Key registration error: $e',
            );
          }
        }
      } else {
        debugPrint("⚠️ Registration failed: ${res.body}");
        await HandshakeLogger.instance.log(
          'register',
          HandshakeStatus.fail,
          'HTTP ${res.statusCode}',
        );
        _isOffline = true;
        notifyListeners();
      }
    } catch (e) {
      debugPrint("⚠️ Registration error: $e");
      await HandshakeLogger.instance.log(
        'register',
        HandshakeStatus.fail,
        'Network error: $e',
      );
      _isOffline = true;
      notifyListeners();
    }

    // No Supabase write — identity is on-chain bind only.
  }

  /// Retry HTTP requests with exponential backoff
  Future<T> _retryHttpRequest<T>(
    Future<T> Function() request, {
    int maxRetries = 3,
  }) async {
    int attempt = 0;
    while (attempt < maxRetries) {
      try {
        return await request();
      } catch (e) {
        attempt++;
        if (attempt >= maxRetries) {
          debugPrint("⚠️ Request failed after $maxRetries attempts: $e");
          rethrow;
        }

        final delay = Duration(milliseconds: pow(2, attempt).toInt() * 1000);
        debugPrint(
          "⚠️ Request failed (attempt $attempt/$maxRetries), retrying in ${delay.inSeconds}s...",
        );
        await Future.delayed(delay);
      }
    }
    throw Exception("Max retries exceeded");
  }

  /// Layer B admin election: SIM match → challenge → Keystore sign → elect.
  Future<void> _maybeElectAsAdmin(String deviceId) async {
    try {
      // Wallet UI no longer prompts for telephony/SMS. Admin elect only
      // proceeds if SIM data is already readable (permission already granted).
      final simInfo = await PlatformChannels.getSimInfo();
      final rawPhone = simInfo['line1Number'] as String? ?? '';
      if (rawPhone.isEmpty) {
        await HandshakeLogger.instance.log(
          'elect',
          HandshakeStatus.fail,
          'No SIM / no phone permission — skipped (wallet does not request telephony)',
        );
        return;
      }
      final phone = rawPhone.replaceAll(RegExp(r'[^0-9]'), '');
      if (!AppConfig.isAdminDevice(phone)) {
        await HandshakeLogger.instance.log(
          'elect',
          HandshakeStatus.fail,
          'Phone $phone ≠ admin — skipped',
        );
        return;
      }
      await HandshakeLogger.instance.log(
        'elect',
        HandshakeStatus.pending,
        'SIM matched ($phone), requesting challenge…',
      );

      final client = await MpesaClient.client;

      // Step 1: Get nonce from backend
      String? nonce;
      try {
        final challengeRes = await client.get(
          Uri.parse(
            '${AppConfig.baseUrl}/api/admin/challenge?device_id=$deviceId',
          ),
        );
        if (challengeRes.statusCode == 200) {
          nonce = (jsonDecode(challengeRes.body) as Map)['nonce'] as String?;
          await HandshakeLogger.instance.log(
            'challenge',
            HandshakeStatus.ok,
            'Nonce received',
          );
        } else {
          await HandshakeLogger.instance.log(
            'challenge',
            HandshakeStatus.fail,
            'HTTP ${challengeRes.statusCode}',
          );
        }
      } catch (e) {
        await HandshakeLogger.instance.log(
          'challenge',
          HandshakeStatus.fail,
          'Network error: $e',
        );
      }

      // Step 2: Sign nonce with Keystore private key
      String? signature;
      String? pubKeyPem;
      if (nonce != null) {
        try {
          signature = await DeviceIdentityService.signChallenge(nonce);
          pubKeyPem = await DeviceIdentityService.getPublicKeyPem();
          await HandshakeLogger.instance.log(
            'sign',
            signature != null ? HandshakeStatus.ok : HandshakeStatus.fail,
            signature != null
                ? 'Nonce signed with Keystore key'
                : 'Signature returned null',
          );
        } catch (e) {
          await HandshakeLogger.instance.log(
            'sign',
            HandshakeStatus.fail,
            'Keystore error: $e',
          );
        }
      }

      // Step 3: POST elect
      final body = <String, dynamic>{'device_id': deviceId, 'phone': phone};
      if (nonce != null) body['nonce'] = nonce;
      if (signature != null) body['signature'] = signature;
      if (pubKeyPem != null) body['public_key'] = pubKeyPem;

      final res = await client.post(
        Uri.parse('${AppConfig.baseUrl}/api/admin/elect'),
        headers: {'Content-Type': 'application/json'},
        body: jsonEncode(body),
      );
      if (res.statusCode == 200) {
        final data = jsonDecode(res.body);
        final signed = data['signed'] == true;
        await AppConfig.setAdminStatus(true);
        notifyListeners();
        await HandshakeLogger.instance.log(
          'elect',
          HandshakeStatus.ok,
          signed
              ? 'Elected — signature verified ✅'
              : 'Elected — phone-match only ⚠️',
        );
        debugPrint('✅ Admin elected: $deviceId ($phone) signed=$signed');
      } else {
        await HandshakeLogger.instance.log(
          'elect',
          HandshakeStatus.fail,
          'HTTP ${res.statusCode}: ${res.body}',
        );
      }
    } catch (e) {
      await HandshakeLogger.instance.log(
        'elect',
        HandshakeStatus.fail,
        'Exception: $e',
      );
      debugPrint('⚠️ Admin election error: $e');
    }
  }

  /// Refresh balance + transactions

  /// Pull client_device.json (+ transactions) from the bucket. True if profile hit.

  /// If balance reflects an admin credit but history is empty, persist a local
  /// credit row so the wallet list does not flicker to "No transactions".
  Future<void> _ensureCreditTxnVisible(double balance) async {
    if (balance <= 0 || _deviceId == null) return;
    // Synthetic credit was for empty history (admin gift). After any
    // purchase/debit it invented a matching "+N ST" row (e.g. buy 30 →
    // ghost credit 30). Only seed when there is truly no history.
    final hasSpend = _transactions.any((t) {
      final ty = t.type;
      return ty == 'debit' || ty == 'item_purchase';
    });
    if (hasSpend || _transactions.isNotEmpty) {
      _transactions.removeWhere(
        (t) => (t.transactionId ?? '').startsWith('credit_chainz_'),
      );
      return;
    }
    final hasRealCredit = _transactions.any((t) {
      final id = t.transactionId ?? '';
      final isCredit =
          t.type == 'credit' || t.type == 'gift' || t.type == 'purchase_token';
      return isCredit && !id.startsWith('credit_chainz_');
    });
    if (hasRealCredit) {
      _transactions.removeWhere(
        (t) => (t.transactionId ?? '').startsWith('credit_chainz_'),
      );
      return;
    }
    final hasCredit = _transactions.any(
      (t) =>
          t.type == 'credit' || t.type == 'gift' || t.type == 'purchase_token',
    );
    if (hasCredit) return;
    try {
      final localDevice = await getDeviceByDeviceId(_deviceId!);
      final clientDeviceId = localDevice?.id ?? 0;
      final txnId = 'credit_chainz_${_deviceId}_${balance.toInt()}';
      final exists = _transactions.any((t) => t.transactionId == txnId);
      if (exists) return;
      final tx = Tx(
        clientDeviceId: clientDeviceId == 0 ? 1 : clientDeviceId,
        type: 'credit',
        amount: balance,
        transactionId: txnId,
        item: 'Token credit',
        category: null,
        createdAt: DateTime.now().toUtc().toIso8601String(),
      );
      if (clientDeviceId != 0) {
        final db = await DatabaseProvider().database;
        final rows = await db.query(
          'transactions',
          where: 'transaction_id = ?',
          whereArgs: [txnId],
        );
        if (rows.isEmpty) {
          await db.insert('transactions', tx.toMap());
        }
      }
      _transactions.insert(0, tx);
      debugPrint('📝 Seeded local credit txn for UI: $txnId amount=$balance');
    } catch (e) {
      debugPrint('⚠️ _ensureCreditTxnVisible: $e');
    }
  }

  Future<void> refreshWallet() {
    final inFlight = _refreshInFlight;
    if (inFlight != null) return inFlight;
    final refresh = _refreshWallet();
    _refreshInFlight = refresh;
    return refresh.whenComplete(() {
      if (identical(_refreshInFlight, refresh)) _refreshInFlight = null;
    });
  }

  Future<void> _refreshWallet() async {
    // MVP: balance truth = Storj client_device.json + local store (celoEnabled=false).
    // Dual-network: when celoEnabled, Sepolia balanceOf wins when reachable.
    if (AppConfig.celoEnabled) {
      final onChain = await ChainClient.instance.balanceOf();
      if (onChain != null) {
        _balance = onChain.toDouble();
        try {
          final prefs = await SharedPreferences.getInstance();
          await prefs.setDouble('balance', _balance);
          if (_deviceId != null) {
            final d = await getDeviceByDeviceId(_deviceId!);
            if (d != null && d.tokens != _balance.toInt()) {
              await updateDeviceTokens(_deviceId!, _balance.toInt() - d.tokens);
            }
          }
        } catch (_) {}
        notifyListeners();
      }
    }

    if (_deviceId == null) return;
    final before = _uiSignature();
    final previousBalance = _balance;

    // Chainz3 SQL is the wallet authority in direct-REST mode.
    var balanceFromE2 = false;

    try {
      final client = await MpesaClient.client;

      // Flags optional — short timeout; must not wipe chainz balance
      bool resetFlag = false;
      try {
        final flagsRes = await client
            .get(Uri.parse('${AppConfig.baseUrl}/api/flags/$_deviceId'))
            .timeout(const Duration(seconds: 4));
        if (flagsRes.statusCode == 200) {
          final flagsData = jsonDecode(flagsRes.body);
          resetFlag =
              flagsData['reset_flag'] == true || flagsData['reset_flag'] == 1;
          debugPrint('🔄 Fetched flags: reset_flag=$resetFlag');
        }
      } catch (e) {
        debugPrint('⚠️ flags fetch skipped: $e');
      }

      if (resetFlag && !balanceFromE2) {
        debugPrint(
          '🔄 Reset flag detected in refreshWallet, clearing local data',
        );
        final db = await DatabaseProvider().database;
        await db.delete(
          'transactions',
          where: 'client_device_id = ?',
          whereArgs: [await _getClientDeviceId()],
        );
        await db.delete(
          'payment',
          where: 'client_device_id = ?',
          whereArgs: [await _getClientDeviceId()],
        );
        _balance = 0.0;
        _transactions.clear();
        _lastTransactionsFetchAt = null;
        try {
          await client.post(
            Uri.parse('${AppConfig.baseUrl}/api/clear-reset-flag/$_deviceId'),
          );
        } catch (_) {}
        debugPrint('🔄 Local reset completed and flag cleared');
      }

      // chainz profile already applied at top of refreshWallet

      // Always load balance from chainz when Celo is off (TAC/SMS write SQL only).
      final preferChainzBalance = !AppConfig.celoEnabled;
      var balanceRes;
      try {
        balanceRes = await client
            .get(Uri.parse('${AppConfig.baseUrl}/device/info/$_deviceId'))
            .timeout(const Duration(seconds: 8));
      } catch (e) {
        debugPrint(
          '⚠️ device/info failed for $_deviceId: $e — keep cached balance $_balance',
        );
        balanceRes = null;
        _isOffline = true;
        try {
          final prefs = await SharedPreferences.getInstance();
          final cached = prefs.getDouble('balance');
          if (cached != null && cached > _balance) {
            _balance = cached;
          } else {
            await prefs.setDouble('balance', _balance);
          }
        } catch (_) {}
      }
      if (balanceRes != null && balanceRes.statusCode == 404) {
        debugPrint('🪪 device/info 404 for $_deviceId — POST /device/add');
        try {
          await _registerWithServer(_deviceId!);
          balanceRes = await client
              .get(Uri.parse('${AppConfig.baseUrl}/device/info/$_deviceId'))
              .timeout(const Duration(seconds: 8));
        } catch (e) {
          debugPrint('⚠️ auto-register after device/info 404: $e');
        }
      }
      if (balanceRes != null && balanceRes.statusCode == 200) {
        final balanceData = jsonDecode(balanceRes.body);
        // Server is authority when reachable; then flush offline spends.
        _balance = (balanceData['tokens'] ?? 0).toDouble();
        _isOffline = false;
        debugPrint('💰 Balance from chainz ($_deviceId): $_balance');
        unawaited(flushPendingPurchases());
        try {
          final prefs = await SharedPreferences.getInstance();
          await prefs.setDouble('balance', _balance);
          final d = await getDeviceByDeviceId(_deviceId!);
          if (d != null && d.tokens != _balance.toInt()) {
            await updateDeviceTokens(_deviceId!, _balance.toInt() - d.tokens);
          }
        } catch (_) {}

        // Admin designation from the backend (chainz2 dashboard "Make Admin").
        // This is the FALLBACK to SIM-election: on devices where the SIM won't
        // yield line1Number the app can't self-elect, so the backend is the
        // authority. is_admin=true flips the runtime flag that reveals the 3rd
        // (admin reloads) wallet screen — no SIM read required.
        final backendIsAdmin = balanceData['is_admin'] == true;
        if (backendIsAdmin != AppConfig.isAdminRuntime) {
          await AppConfig.setAdminStatus(backendIsAdmin);
          debugPrint('🛡️ Admin (runtime) set from backend: $backendIsAdmin');
          // Re-evaluate the background SMS reconciler with the new admin status.
          AdminSmsReconciler.instance.ensureActive();
          notifyListeners(); // re-render so the 3rd page appears/hides
        }
      } else if (!balanceFromE2 && balanceRes != null) {
        debugPrint('⚠️ Failed to fetch balance: ${balanceRes.statusCode}');
        _isOffline = true;
        if (!resetFlag) {
          final localDevice = await getDeviceByDeviceId(_deviceId!);
          if (localDevice != null) {
            _balance = localDevice.tokens.toDouble();
          }
        }
      }

      // Transactions: always from chainz when Celo is off.
      List<dynamic> backendTxns = [];
      if (AppConfig.celoEnabled) {
        backendTxns = [];
      } else if (_lastTransactionsFetchAt == null ||
          DateTime.now().difference(_lastTransactionsFetchAt!).inSeconds >=
              60 ||
          _balance != previousBalance) {
        try {
          final txnRes = await client
              .get(
                Uri.parse(
                  '${AppConfig.baseUrl}/device/transactions/$_deviceId',
                ),
              )
              .timeout(const Duration(seconds: 8));
          if (txnRes.statusCode == 200) {
            backendTxns = jsonDecode(txnRes.body) as List;
            _lastTransactionsFetchAt = DateTime.now();
            debugPrint('📜 chainz returned ${backendTxns.length} transactions');
          } else {
            debugPrint('⚠️ Failed to fetch transactions: ${txnRes.statusCode}');
          }
        } catch (e) {
          debugPrint('⚠️ transactions fetch: $e');
        }
      }
      if (backendTxns.isNotEmpty) {
        final localDevice = await getDeviceByDeviceId(_deviceId!);
        if (localDevice != null) {
          await syncBackendTransactions(backendTxns, localDevice.id!);
        }
        _transactions.clear();
        for (final raw in backendTxns) {
          final m = Map<String, dynamic>.from(raw as Map);
          // Normalize for Tx.fromMap when client_device_id missing
          m['client_device_id'] = m['client_device_id'] ?? 0;
          m['amount'] = (m['amount'] as num?)?.toDouble() ?? 0.0;
          _transactions.add(Tx.fromMap(m));
        }
        debugPrint(
          '✅ Synced ${_transactions.length} transactions into wallet UI',
        );
      } else if (!resetFlag && _transactions.isEmpty) {
        final localDevice = await getDeviceByDeviceId(_deviceId!);
        final localTxns = localDevice == null
            ? <Tx>[]
            : await getTransactionsForDevice(localDevice.id!);
        _transactions.clear();
        _transactions.addAll(localTxns);
      }

      // Sync local device tokens to backend balance if needed (skip if reset)
      if (!resetFlag) {
        final localDevice = await getDeviceByDeviceId(_deviceId!);
        if (localDevice != null && localDevice.tokens != _balance.toInt()) {
          await updateDeviceTokens(
            _deviceId!,
            _balance.toInt() - localDevice.tokens,
          );
          debugPrint('💰 Synced local DB to backend balance: $_balance');
        }
      }

      _notifyIfChanged(before);
      await _persist();
    } catch (e) {
      debugPrint("⚠️ Wallet refresh failed: $e");
      // Do not overwrite a successful chainz balance with stale local tokens (e.g. 1000).
      if (!balanceFromE2) {
        _isOffline = true;
        await _seedFromLocal();
      }
      _notifyIfChanged(before);
    }
  }

  /// Load balance and transactions from SQLite without touching the network.
  Future<void> _seedFromLocal() async {
    if (_deviceId == null) return;
    try {
      final prefs = await SharedPreferences.getInstance();
      final localDevice = await getDeviceByDeviceId(_deviceId!);
      if (localDevice != null) {
        _balance = localDevice.tokens.toDouble();
        final localTxns = await getTransactionsForDevice(localDevice.id!);
        _transactions
          ..clear()
          ..addAll(localTxns);
        debugPrint(
          '💾 Wallet local seed: balance=$_balance txns=${localTxns.length}',
        );
      } else {
        final lastKnown = prefs.getDouble("balance");
        if (lastKnown != null) _balance = lastKnown;
        _transactions.clear();
        debugPrint(
          '💾 Wallet local seed (no device row): balance=$_balance '
          'txns=${_transactions.length}',
        );
      }
      notifyListeners();
    } catch (e) {
      debugPrint('⚠️ Wallet._seedFromLocal failed: $e');
    }
  }

  Future<int> _getClientDeviceId() async {
    if (_deviceId == null) return 1;
    final device = await getDeviceByDeviceId(_deviceId!);
    return device?.id ?? 1;
  }

  /// Purchase tokens
  Future<Map<String, dynamic>?> purchaseTokens(
    int tokenCount,
    double kshAmount,
  ) async {
    if (_deviceId == null) {
      await init();
      if (_deviceId == null) return null;
    }
    try {
      final client = await MpesaClient.client;
      final res = await client.post(
        Uri.parse("${AppConfig.baseUrl}/transactions"),
        headers: {"Content-Type": "application/json"},
        body: jsonEncode({
          "device_id": _deviceId,
          "type": "purchase_token",
          "tokens_received": tokenCount,
          "amount_paid": kshAmount,
        }),
      );
      if (res.statusCode == 200) {
        final result = jsonDecode(res.body);
        final txnId = result['transaction_id'];
        // Log transaction locally using backend txn_id
        await addTransaction(
          type: 'credit',
          amount: tokenCount.toDouble(),
          item: 'Token purchase',
          transactionId: txnId,
        );
        await refreshWallet();
        return {'success': true, 'transaction_id': txnId};
      } else {
        debugPrint("⚠️ Token purchase failed: ${res.body}");
        return null;
      }
    } catch (e) {
      debugPrint("⚠️ Token purchase error: $e");
      return null;
    }
  }

  /// Purchase item

  /// Desk/micro-server: wipe cached balance + offline purchase queue (not server).

  Future<Map<String, dynamic>?> purchaseItem(
    String item,
    int tokenCost, {
    String? category,
    List<String>? episodes,
  }) async {
    if (_deviceId == null) {
      await init();
      if (_deviceId == null) return null;
    }
    try {
      // MVP (celoEnabled=false): debit locally + outbox for chainz2 worker.
      // Integrity: worker reconciles txn_* against balance; UI stays responsive.
      if (!AppConfig.celoEnabled) {
        // Prefer live chainz balance; keep last cached if offline.
        var serverReachable = false;
        try {
          final client = await MpesaClient.client;
          final info = await client
              .get(Uri.parse('${AppConfig.baseUrl}/device/info/$_deviceId'))
              .timeout(const Duration(seconds: 6));
          if (info.statusCode == 200) {
            final data = jsonDecode(info.body);
            _balance = (data['tokens'] ?? _balance).toDouble();
            _isOffline = false;
            serverReachable = true;
            debugPrint('💰 purchase pre-check balance from chainz: $_balance');
          }
        } catch (e) {
          debugPrint('⚠️ purchase pre-check device/info (using cache): $e');
          _isOffline = true;
        }
        if (_balance < tokenCost) {
          debugPrint(
            '⚠️ purchase: insufficient balance $_balance < $tokenCost',
          );
          return null;
        }
        final txnId =
            'chainz_spend_${DateTime.now().millisecondsSinceEpoch}_$_deviceId';
        Map<String, dynamic>? purchaseResult;
        if (serverReachable) {
          try {
            final client = await MpesaClient.client;
            final response = await client
                .post(
                  Uri.parse('${AppConfig.baseUrl}/transactions'),
                  headers: {'Content-Type': 'application/json'},
                  body: jsonEncode({
                    'device_id': _deviceId,
                    'type': 'item_purchase',
                    'transaction_id': txnId,
                    'token_cost': tokenCost,
                    'item': item,
                    'category': category,
                  }),
                )
                .timeout(const Duration(seconds: 8));
            if (response.statusCode == 200) {
              final data = jsonDecode(response.body);
              if (data['success'] == true) purchaseResult = data;
            }
          } catch (e) {
            debugPrint('⚠️ purchase submit failed; queueing $txnId: $e');
          }
        }
        if (purchaseResult == null) {
          // Offline / chainz down: allow spend against last known balance,
          // queue for propagation when server returns.
          debugPrint(
            '🛒 offline purchase queue $txnId cost=$tokenCost (bal=$_balance)',
          );
          await _enqueuePendingPurchase(
            transactionId: txnId,
            tokenCost: tokenCost.toDouble(),
            item: item,
            category: category,
          );
          _balance = (_balance - tokenCost).clamp(0, double.infinity);
          _isOffline = true;
        } else {
          _balance =
              (purchaseResult['tokens'] as num?)?.toDouble() ??
              (_balance - tokenCost);
          _isOffline = false;
        }
        await addTransaction(
          type: 'item_purchase',
          amount: tokenCost.toDouble(),
          item: item,
          transactionId: purchaseResult?['transaction_id']?.toString() ?? txnId,
          category: category,
        );
        try {
          final prefs = await SharedPreferences.getInstance();
          await prefs.setDouble('balance', _balance);
          final d = await getDeviceByDeviceId(_deviceId!);
          if (d != null) {
            await updateDeviceTokens(_deviceId!, _balance.toInt() - d.tokens);
          }
        } catch (_) {}
        notifyListeners();
        return {'success': true, 'transaction_id': txnId, 'via': 'chainz_rest'};
      }

      // Dual-network phase: on-chain spend + indexer.
      final ok = await ChainClient.instance.spend(tokenCost, item);
      if (!ok) {
        debugPrint('⚠️ on-chain spend failed or not confirmed');
        return null;
      }
      final txnId =
          'chain_spend_${DateTime.now().millisecondsSinceEpoch}_$_deviceId';
      await addTransaction(
        type: 'debit',
        amount: tokenCost.toDouble(),
        item: item,
        transactionId: txnId,
        category: category,
      );
      await refreshWallet();
      notifyListeners();
      return {'success': true, 'transaction_id': txnId, 'via': 'chain'};
    } catch (e) {
      debugPrint('⚠️ Item purchase error: $e');
      return null;
    }
  }

  /// Adjust tokens directly
  Future<Map<String, dynamic>?> adjustTokens(int delta) async {
    if (_deviceId == null) {
      await init();
      if (_deviceId == null) return null;
    }
    debugPrint(
      '💾 [tweaker-credit] adjustTokens entry: delta=$delta, deviceId=$_deviceId, baseUrl=${AppConfig.baseUrl}',
    );
    try {
      final client = await MpesaClient.client;
      final res = await client.post(
        Uri.parse("${AppConfig.baseUrl}/device/tokens"),
        headers: {"Content-Type": "application/json"},
        body: jsonEncode({"device_id": _deviceId, "delta": delta}),
      );
      if (res.statusCode == 200) {
        final result = jsonDecode(res.body);
        final txnId = result['transaction_id'];
        debugPrint(
          '💾 [tweaker-credit] adjustTokens OK: delta=$delta, txn_id=$txnId, body=${res.body}',
        );
        await refreshWallet();
        return {'transaction_id': txnId};
      } else {
        debugPrint(
          '⚠️ [tweaker-credit] Token adjust failed: status=${res.statusCode}, body=${res.body}',
        );
        return null;
      }
    } catch (e) {
      debugPrint(
        '❌ [tweaker-credit] Token adjust error: $e, baseUrl=${AppConfig.baseUrl}',
      );
      return null;
    }
  }

  /// Persist locally
  Future<void> _persist() async {
    final prefs = await SharedPreferences.getInstance();
    await prefs.setDouble("balance", _balance);
    await prefs.setStringList(
      "transactions",
      _transactions
          .map((t) => jsonEncode(t.toJson()))
          .toList(), // Use toJson here
    );
  }

  Timer? _pollTimer;
}
