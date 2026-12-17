import 'dart:async';
import 'dart:io';
import 'package:sqflite/sqflite.dart';
import 'package:path/path.dart';
import 'dart:developer';
import 'package:flutter/foundation.dart';
import 'package:path_provider/path_provider.dart'; // Ensure this import
import 'package:http/http.dart' as http;
import 'dart:convert';
import 'config/app_config.dart'; // Ensure AppConfig is imported
import '../models/mpesa_receipt.dart';

/// ==================== DATABASE PROVIDER ====================
class DatabaseProvider {
  static final DatabaseProvider _instance = DatabaseProvider._internal();
  static Database? _db;

  factory DatabaseProvider() => _instance;

  DatabaseProvider._internal();

  Future<Database> get database async {
    if (_db != null) return _db!;

    try {
      String dbPath;

      if (Platform.isAndroid) {
        // Use app-specific directory for production
        final Directory appDir = await getApplicationDocumentsDirectory();
        dbPath = join(appDir.path, 'loca_v6.db');
      } else {
        final String databasesPath = await getDatabasesPath();
        dbPath = join(databasesPath, 'loca_v6.db');
      }

      // Ensure directory exists
      final Directory dir = Directory(dirname(dbPath));
      if (!await dir.exists()) {
        await dir.create(recursive: true);
        debugPrint('📂 Created database directory: ${dir.path}');
      }

      debugPrint('📂 Database path: $dbPath');

      _db = await openDatabase(
        dbPath,
        version: 10,
        onCreate: _createTables,
        onUpgrade: _upgradeTables,
      );

      return _db!;
    } catch (e) {
      debugPrint('❌ Database initialization failed: $e');
      // Emergency fallback: in-memory database
      _db = await openDatabase(
        ':memory:',
        version: 10,
        onCreate: _createTables,
      );
      debugPrint('⚠️ Using in-memory database as fallback');
      return _db!;
    }
  }

  Future<void> _createTables(Database db, int version) async {
    debugPrint('✅ Creating database tables...');

    await db.execute('''
      CREATE TABLE client_device (
        id INTEGER PRIMARY KEY AUTOINCREMENT,
        device_id TEXT UNIQUE,
        wallet_id TEXT,
        tokens INTEGER DEFAULT 0
      )
    ''');

    await db.execute('''
      CREATE TABLE payment (
        id INTEGER PRIMARY KEY AUTOINCREMENT,
        client_device_id INTEGER,
        amount_paid REAL,
        tokens_received INTEGER,
        transaction_id TEXT,
        status TEXT,
        reference_message TEXT,
        created_at TEXT DEFAULT CURRENT_TIMESTAMP
      )
    ''');

    await db.execute('''
   CREATE TABLE transactions (
     id INTEGER PRIMARY KEY AUTOINCREMENT,
     client_device_id INTEGER,
     type TEXT,
     amount REAL,
     fee REAL DEFAULT 0,
     transaction_id TEXT,
     item TEXT,
     category TEXT,
     created_at TEXT DEFAULT CURRENT_TIMESTAMP
   )
 ''');

    await db.execute('''
      CREATE TABLE clients (
        id INTEGER PRIMARY KEY AUTOINCREMENT,
        type TEXT,
        device_id TEXT UNIQUE,
        metadata TEXT,
        created_at TEXT DEFAULT CURRENT_TIMESTAMP
      )
    ''');

    await db.execute('''
      CREATE TABLE mpesa_receipts (
        id TEXT PRIMARY KEY,
        sender_phone TEXT NOT NULL,
        receiver_phone TEXT NOT NULL,
        amount REAL NOT NULL,
        timestamp TEXT NOT NULL,
        txn_id TEXT NOT NULL,
        receipt_number TEXT,
        raw_text TEXT NOT NULL,
        nlu_confidence TEXT,
        zap_status TEXT DEFAULT 'none',
        mining_reward REAL DEFAULT 0,
        peer_device_id TEXT,
        client_device_id INTEGER,
        created_at TEXT DEFAULT CURRENT_TIMESTAMP,
        FOREIGN KEY (client_device_id) REFERENCES client_device (id)
      )
    ''');

    // Auth Artifact System Tables
    await db.execute('''
      CREATE TABLE activation_artifacts (
        id TEXT PRIMARY KEY,
        artifact_url TEXT NOT NULL,
        user_type TEXT NOT NULL CHECK(user_type IN ('regular', 'tweaker')),
        target_device_id TEXT NOT NULL,
        generated_by TEXT NOT NULL,
        auth_token TEXT NOT NULL,
        expires_at INTEGER NOT NULL,
        activated BOOLEAN DEFAULT 0,
        activated_at INTEGER,
        created_at INTEGER NOT NULL,
        template_used TEXT NOT NULL
      )
    ''');

    await db.execute('''
      CREATE TABLE user_activation_status (
        device_id TEXT PRIMARY KEY,
        user_type TEXT NOT NULL,
        current_artifact_id TEXT,
        last_transaction_at INTEGER,
        activation_expires_at INTEGER,
        requires_reauth BOOLEAN DEFAULT 0,
        FOREIGN KEY (current_artifact_id) REFERENCES activation_artifacts(id)
      )
    ''');

    await db.execute('''
      CREATE TABLE activation_log (
        id INTEGER PRIMARY KEY AUTOINCREMENT,
        device_id TEXT NOT NULL,
        artifact_id TEXT NOT NULL,
        action TEXT NOT NULL CHECK(action IN ('generated', 'activated', 'expired', 'revoked')),
        timestamp INTEGER NOT NULL,
        FOREIGN KEY (artifact_id) REFERENCES activation_artifacts(id)
      )
    ''');

    await db.execute('''
      CREATE TABLE downloads (
        id INTEGER PRIMARY KEY AUTOINCREMENT,
        episode_id TEXT UNIQUE,
        item_name TEXT,
        transaction_id TEXT,
        magnet_uri TEXT NOT NULL,
        torrent_id INTEGER,
        file_path TEXT,
        state TEXT NOT NULL DEFAULT 'not_started',
        progress REAL DEFAULT 0,
        total_bytes INTEGER,
        error TEXT,
        updated_at TEXT DEFAULT CURRENT_TIMESTAMP
      )
    ''');

    await db.execute('''
      CREATE TABLE purchase_media (
        transaction_id TEXT PRIMARY KEY,
        image_url TEXT
      )
    ''');

    debugPrint(
      '✅ All database tables created successfully (including auth artifact tables + downloads + purchase_media)',
    );
  }

  Future<void> _upgradeTables(
    Database db,
    int oldVersion,
    int newVersion,
  ) async {
    if (oldVersion < 10) {
      try {
        await db.execute(
          'ALTER TABLE downloads ADD COLUMN total_bytes INTEGER',
        );
        print('✅ Upgraded downloads with total_bytes');
      } catch (e) {
        print('downloads total_bytes column: $e');
      }
    }

    if (oldVersion < 3) {
      await db.execute('''
        CREATE TABLE clients (
          id INTEGER PRIMARY KEY AUTOINCREMENT,
          type TEXT,
          device_id TEXT UNIQUE,
          metadata TEXT,
          created_at TEXT DEFAULT CURRENT_TIMESTAMP
        )
      ''');
      print('✅ Upgraded database to include clients table');
    }
    if (oldVersion < 4) {
      await db.execute('''
        CREATE TABLE mpesa_receipts (
          id TEXT PRIMARY KEY,
          sender_phone TEXT NOT NULL,
          receiver_phone TEXT NOT NULL,
          amount REAL NOT NULL,
          timestamp TEXT NOT NULL,
          txn_id TEXT NOT NULL,
          receipt_number TEXT,
          raw_text TEXT NOT NULL,
          nlu_confidence TEXT,
          zap_status TEXT DEFAULT 'none',
          mining_reward REAL DEFAULT 0,
          peer_device_id TEXT,
          client_device_id INTEGER,
          created_at TEXT DEFAULT CURRENT_TIMESTAMP,
          FOREIGN KEY (client_device_id) REFERENCES client_device (id)
        )
      ''');
      print('✅ Upgraded database to include mpesa_receipts table');
    }
    if (oldVersion < 5) {
      await db.execute('ALTER TABLE transactions ADD COLUMN category TEXT');
      print(
        '✅ Upgraded database to include category column in transactions table',
      );
    }
    if (oldVersion < 6) {
      await db.execute('''
        CREATE TABLE IF NOT EXISTS downloads (
          id INTEGER PRIMARY KEY AUTOINCREMENT,
          episode_id TEXT UNIQUE,
          item_name TEXT,
          transaction_id TEXT,
          magnet_uri TEXT NOT NULL,
          torrent_id INTEGER,
          file_path TEXT,
          state TEXT NOT NULL DEFAULT 'not_started',
          progress REAL DEFAULT 0,
          error TEXT,
          updated_at TEXT DEFAULT CURRENT_TIMESTAMP
        )
      ''');
      print(
        '✅ Upgraded database to include downloads table (torrent_id/file_path/magnet_uri)',
      );
    }
    if (oldVersion < 7) {
      await db.execute('''
        CREATE TABLE IF NOT EXISTS purchase_media (
          transaction_id TEXT PRIMARY KEY,
          image_url TEXT
        )
      ''');
      print(
        '✅ Upgraded database to include purchase_media table (item thumbnails for the wallet list)',
      );
    }
    if (oldVersion < 9) {
      try {
        await db.execute(
          'ALTER TABLE transactions ADD COLUMN fee REAL DEFAULT 0',
        );
        print(
          '✅ Upgraded database to include fee column in transactions table',
        );
      } catch (e) {
        print('ℹ️ Fee column already exists or could not be added: $e');
      }
    }
  }

  /// Reset the cached database connection (useful for testing)
  void reset() {
    _db = null;
  }
}

/// ==================== MODELS ====================

class ClientDevice {
  final int? id;
  final String deviceId;
  final String walletId;
  final int tokens;

  ClientDevice({
    this.id,
    required this.deviceId,
    required this.walletId,
    this.tokens = 0,
  });

  Map<String, dynamic> toMap() => {
    'id': id,
    'device_id': deviceId,
    'wallet_id': walletId,
    'tokens': tokens,
  };

  static ClientDevice fromMap(Map<String, dynamic> map) => ClientDevice(
    id: map['id'],
    deviceId: map['device_id'],
    walletId: map['wallet_id'],
    tokens: map['tokens'],
  );
}

class Payment {
  final int? id;
  final int clientDeviceId;
  final double amountPaid;
  final int tokensReceived;
  final String transactionId;
  final String status;
  final String referenceMessage;
  final String? createdAt;

  Payment({
    this.id,
    required this.clientDeviceId,
    required this.amountPaid,
    this.tokensReceived = 0,
    required this.transactionId,
    required this.status,
    required this.referenceMessage,
    this.createdAt,
  });

  Map<String, dynamic> toMap() => {
    'id': id,
    'client_device_id': clientDeviceId,
    'amount_paid': amountPaid,
    'tokens_received': tokensReceived,
    'transaction_id': transactionId,
    'status': status,
    'reference_message': referenceMessage,
    'created_at': createdAt,
  };

  static Payment fromMap(Map<String, dynamic> map) => Payment(
    id: map['id'],
    clientDeviceId: map['client_device_id'],
    amountPaid: map['amount_paid'],
    tokensReceived: map['tokens_received'],
    transactionId: map['transaction_id'],
    status: map['status'],
    referenceMessage: map['reference_message'],
    createdAt: map['created_at'],
  );
}

class Tx {
  final int? id;
  final int clientDeviceId;
  final String type;
  final double amount;
  final double fee;
  final String? transactionId;
  final String? item; // Use the item field
  final String? category; // Transaction category for delivery
  final String? createdAt;

  Tx({
    this.id,
    required this.clientDeviceId,
    required this.type,
    required this.amount,
    this.fee = 0.0,
    this.transactionId,
    this.item, // Include the item field
    this.category,
    this.createdAt,
  });

  Map<String, dynamic> toMap() => {
    'id': id,
    'client_device_id': clientDeviceId,
    'type': type,
    'amount': amount,
    'fee': fee,
    'transaction_id': transactionId,
    'item': item, // Map the item field
    'category': category,
    'created_at': createdAt,
  };

  static Tx fromMap(Map<String, dynamic> map) => Tx(
    id: map['id'],
    clientDeviceId: map['client_device_id'],
    type: map['type'],
    amount: map['amount'],
    fee: (map['fee'] as num?)?.toDouble() ?? 0.0,
    transactionId: map['transaction_id'],
    item: map['item'], // Map the item field
    category: map['category'],
    createdAt: map['created_at'],
  );

  Map<String, dynamic> toJson() => {
    'id': id,
    'client_device_id': clientDeviceId,
    'type': type,
    'amount': amount,
    'transaction_id': transactionId,
    'item': item, // Include the item field
    'category': category,
    'created_at': createdAt,
  };
}

class Client {
  final int? id;
  final String type; // e.g., "display" or "smartphone"
  final String deviceId;
  final String metadata;
  final String? createdAt;

  Client({
    this.id,
    required this.type,
    required this.deviceId,
    required this.metadata,
    this.createdAt,
  });

  Map<String, dynamic> toMap() => {
    'id': id,
    'type': type,
    'device_id': deviceId,
    'metadata': metadata,
    'created_at': createdAt,
  };

  static Client fromMap(Map<String, dynamic> map) => Client(
    id: map['id'],
    type: map['type'],
    deviceId: map['device_id'],
    metadata: map['metadata'],
    createdAt: map['created_at'],
  );
}

/// Download lifecycle: notStarted -> downloading -> completed
/// with paused (user-held) and failed (stuck/errored -> Restart) branches.
enum DownloadState { notStarted, downloading, paused, completed, failed }

DownloadState downloadStateFromString(String? s) {
  switch (s) {
    case 'downloading':
      return DownloadState.downloading;
    case 'paused':
      return DownloadState.paused;
    case 'completed':
      return DownloadState.completed;
    case 'failed':
      return DownloadState.failed;
    default:
      return DownloadState.notStarted;
  }
}

String downloadStateToString(DownloadState s) =>
    s.toString().split('.').last == 'notStarted'
    ? 'not_started'
    : s.toString().split('.').last;

class DownloadRecord {
  final int? id;
  final String episodeId;
  final String itemName;
  final String? transactionId;
  final String magnetUri;
  final int? torrentId;
  final String? filePath;
  final DownloadState state;
  final double progress;
  final int? totalBytes;
  final String? error;
  final String? updatedAt;

  DownloadRecord({
    this.id,
    required this.episodeId,
    required this.itemName,
    this.transactionId,
    required this.magnetUri,
    this.torrentId,
    this.filePath,
    this.state = DownloadState.notStarted,
    this.progress = 0.0,
    this.totalBytes,
    this.error,
    this.updatedAt,
  });

  DownloadRecord copyWith({
    int? torrentId,
    String? filePath,
    DownloadState? state,
    double? progress,
    int? totalBytes,
    String? error,
  }) => DownloadRecord(
    id: id,
    episodeId: episodeId,
    itemName: itemName,
    transactionId: transactionId,
    magnetUri: magnetUri,
    torrentId: torrentId ?? this.torrentId,
    filePath: filePath ?? this.filePath,
    state: state ?? this.state,
    progress: progress ?? this.progress,
    totalBytes: totalBytes ?? this.totalBytes,
    error: error,
    updatedAt: DateTime.now().toIso8601String(),
  );

  Map<String, dynamic> toMap() => {
    'id': id,
    'episode_id': episodeId,
    'item_name': itemName,
    'transaction_id': transactionId,
    'magnet_uri': magnetUri,
    'torrent_id': torrentId,
    'file_path': filePath,
    'state': downloadStateToString(state),
    'progress': progress,
    'total_bytes': totalBytes,
    'error': error,
    'updated_at': updatedAt ?? DateTime.now().toIso8601String(),
  };

  static DownloadRecord fromMap(Map<String, dynamic> map) => DownloadRecord(
    id: map['id'] as int?,
    episodeId: map['episode_id'] as String,
    itemName: map['item_name'] as String? ?? '',
    transactionId: map['transaction_id'] as String?,
    magnetUri: map['magnet_uri'] as String? ?? '',
    torrentId: map['torrent_id'] as int?,
    filePath: map['file_path'] as String?,
    state: downloadStateFromString(map['state'] as String?),
    progress: (map['progress'] as num?)?.toDouble() ?? 0.0,
    totalBytes: (map['total_bytes'] as num?)?.toInt(),
    error: map['error'] as String?,
    updatedAt: map['updated_at'] as String?,
  );
}

/// ==================== DOWNLOADS HELPERS (torrent connect/monitor/persist) ====================

/// Insert or update a download record, keyed by episodeId.
Future<DownloadRecord> upsertDownload(DownloadRecord record) async {
  final db = await DatabaseProvider().database;
  await db.insert(
    'downloads',
    record.toMap()..remove('id'),
    conflictAlgorithm: ConflictAlgorithm.replace,
  );
  final saved = await getDownloadByEpisodeId(record.episodeId);
  return saved ?? record;
}

Future<DownloadRecord?> getDownloadByEpisodeId(String episodeId) async {
  final db = await DatabaseProvider().database;
  final rows = await db.query(
    'downloads',
    where: 'episode_id = ?',
    whereArgs: [episodeId],
    limit: 1,
  );
  return rows.isNotEmpty ? DownloadRecord.fromMap(rows.first) : null;
}

/// Wallet transaction rows only carry a transaction_id (no episode_id), so
/// screens like Page3's transaction list need to look downloads up that way.
Future<DownloadRecord?> getDownloadByTransactionId(String transactionId) async {
  final db = await DatabaseProvider().database;
  final rows = await db.query(
    'downloads',
    where: 'transaction_id = ?',
    whereArgs: [transactionId],
    limit: 1,
  );
  return rows.isNotEmpty ? DownloadRecord.fromMap(rows.first) : null;
}

Future<List<DownloadRecord>> getAllDownloads() async {
  final db = await DatabaseProvider().database;
  final rows = await db.query('downloads', orderBy: 'updated_at DESC');
  return rows.map((e) => DownloadRecord.fromMap(e)).toList();
}

/// Downloads left mid-flight (e.g. app was killed while downloading) so the
/// service can attempt to reconnect to the torrent engine on next launch.
Future<List<DownloadRecord>> getInFlightDownloads() async {
  final db = await DatabaseProvider().database;
  final rows = await db.query(
    'downloads',
    where: 'state = ?',
    whereArgs: ['downloading'],
  );
  return rows.map((e) => DownloadRecord.fromMap(e)).toList();
}

/// Finds a downloads row whose magnet URI carries this info-hash, if any.
/// The info-hash is a stable substring of the stored magnet_uri regardless
/// of which trackers/params happen to be attached, so — unlike an in-memory
/// map — this survives a full microserver/app-process restart. Used to
/// recognize "we already have a torrent for this content" even when the
/// caller is something other than TorrentDownloadService (e.g. a request
/// made directly against the microserver's browser dashboard).
Future<DownloadRecord?> getDownloadByInfoHash(String infoHash) async {
  if (infoHash.isEmpty) return null;
  final db = await DatabaseProvider().database;
  final rows = await db.query(
    'downloads',
    where: 'magnet_uri LIKE ?',
    whereArgs: ['%btih:$infoHash%'],
    limit: 1,
  );
  return rows.isNotEmpty ? DownloadRecord.fromMap(rows.first) : null;
}

/// Keeps the persisted torrent_id in sync with the live engine whenever a
/// torrent is (re-)added for a known info-hash, regardless of which caller
/// triggered the add. Without this, a torrent added via the dashboard
/// (bypassing TorrentDownloadService) would never get recorded, and a
/// restart would have no persisted way to recognize it next time.
Future<void> updateTorrentIdForInfoHash(String infoHash, int torrentId) async {
  if (infoHash.isEmpty) return;
  final db = await DatabaseProvider().database;
  await db.update(
    'downloads',
    {'torrent_id': torrentId, 'updated_at': DateTime.now().toIso8601String()},
    where: 'magnet_uri LIKE ?',
    whereArgs: ['%btih:$infoHash%'],
  );
}

/// Looks up the downloads row for a given libtorrent session torrent_id.
/// Used by the file-serving endpoint to find the persisted file_path /
/// completion state for a torrent, so it can decide whether to serve the
/// file yet and what to call it — without needing the caller (a browser)
/// to know the episodeId.
Future<DownloadRecord?> getDownloadByTorrentId(int torrentId) async {
  final db = await DatabaseProvider().database;
  final rows = await db.query(
    'downloads',
    where: 'torrent_id = ?',
    whereArgs: [torrentId],
    limit: 1,
  );
  return rows.isNotEmpty ? DownloadRecord.fromMap(rows.first) : null;
}

/// ==================== PURCHASE MEDIA HELPERS ====================
/// The backend transactions payload has no image field, so the item's
/// thumbnail (known client-side at purchase time) is cached locally,
/// keyed by transaction_id, so the wallet list can show it later.

Future<void> savePurchaseImage(String? transactionId, String? imageUrl) async {
  if (transactionId == null || imageUrl == null || imageUrl.isEmpty) return;
  final db = await DatabaseProvider().database;
  await db.insert('purchase_media', {
    'transaction_id': transactionId,
    'image_url': imageUrl,
  }, conflictAlgorithm: ConflictAlgorithm.replace);
}

/// Batch lookup so the wallet list does one query instead of one per row.
Future<Map<String, String>> getPurchaseImagesForTransactionIds(
  List<String> transactionIds,
) async {
  if (transactionIds.isEmpty) return {};
  final db = await DatabaseProvider().database;
  final placeholders = List.filled(transactionIds.length, '?').join(',');
  final rows = await db.rawQuery(
    'SELECT transaction_id, image_url FROM purchase_media WHERE transaction_id IN ($placeholders)',
    transactionIds,
  );
  final map = <String, String>{};
  for (final row in rows) {
    final id = row['transaction_id'] as String?;
    final url = row['image_url'] as String?;
    if (id != null && url != null) map[id] = url;
  }
  return map;
}

/// ==================== UTILITY ====================
class PaymentParser {
  /// Extracts Mpesa transaction details from a reference message
  static Map<String, dynamic> parse(String msg) {
    final result = <String, dynamic>{};

    // Transaction ID: Leading alphanumeric before "Confirmed"
    final txnIdRegex = RegExp(r'^([A-Z0-9]+)\s+Confirmed');
    final txnIdMatch = txnIdRegex.firstMatch(msg);
    result['transaction_id'] = txnIdMatch != null ? txnIdMatch.group(1) : null;

    // Amount: Flexible for "Ksh200.00" or "Ksh 200.00"
    final amountRegex = RegExp(r'Ksh\s*([\d,]+(?:\.\d{0,2})?)');
    final amountMatch = amountRegex.firstMatch(msg);
    result['amount'] = amountMatch != null
        ? double.tryParse(amountMatch.group(1)!.replaceAll(',', ''))
        : null;

    // Date + Time: Handle "08/20 at 8:38 PM" (MM/DD at H:MM AM/PM)
    final dateRegex = RegExp(
      r'on\s(\d{1,2}/\d{1,2})\s+at\s(\d{1,2}:\d{2}\s*[AP]M)',
    );
    final dateMatch = dateRegex.firstMatch(msg);
    if (dateMatch != null) {
      final date = dateMatch.group(1);
      final time = dateMatch.group(2);
      result['created_at'] = "$date $time"; // Combine date and time
    } else {
      result['created_at'] = null;
    }

    return result;
  }
}

/// ==================== LOGGING HELPERS ====================

/// ==================== CRUD HELPERS ====================

Future<List<Map<String, dynamic>>> listDevices() async {
  final db = await DatabaseProvider().database;
  return db.query("client_device");
}

Future<List<Map<String, dynamic>>> listPayments() async {
  final db = await DatabaseProvider().database;
  return db.query("payment", orderBy: "created_at DESC");
}

Future<List<Map<String, dynamic>>> listTransactions() async {
  final db = await DatabaseProvider().database;
  return db.query(
    "transactions",
    orderBy: "created_at DESC, id DESC",
  );
}

Future<int> insertDevice(ClientDevice device) async {
  final db = await DatabaseProvider().database;

  // Check if the device already exists
  final existingDevice = await getDeviceByDeviceId(device.deviceId);
  if (existingDevice != null) {
    debugPrint('Device already exists: ${existingDevice.toMap()}');
    return existingDevice.id!;
  }

  // Insert the new device
  return await db.insert(
    "client_device",
    device.toMap(),
    conflictAlgorithm: ConflictAlgorithm.ignore,
  );
}

/// ==================== PAYMENT HELPERS (aligned with Flask API) ====================

/// Verify a pending payment: reconcile, award tokens, update device + insert Tx
Future<Map<String, dynamic>> verifyPaymentFull({
  required String transactionId,
  required double amountPaid,
}) async {
  final db = await DatabaseProvider().database;

  // Check if a pending payment exists
  final payment = await db.query(
    "payment",
    where: "transaction_id = ? AND amount_paid = ? AND status = ?",
    whereArgs: [transactionId, amountPaid, "pending"],
    limit: 1,
  );

  if (payment.isEmpty) {
    throw Exception("No matching pending payment found");
  }

  final paymentId = payment.first['id'] as int;
  final clientDeviceId = payment.first['client_device_id'] as int;
  final createdAt =
      payment.first['created_at'] as String?; // Extract created_at

  // Award tokens and update payment status.
  // Was `(amountPaid * 1.2).toInt()`, which hardcoded the mint rate here
  // while AppConfig.tokensForKsh held the same arithmetic and went unused.
  // Two copies of a money rule is one too many: change the rate in AppConfig
  // and this follows. (toInt() truncated, which matches floor() only for
  // positive amounts — floor() is what the rate is actually defined as.)
  final tokens = AppConfig.tokensForKsh(amountPaid);
  await db.update(
    "payment",
    {"tokens_received": tokens, "status": "verified"},
    where: "id = ?",
    whereArgs: [paymentId],
  );

  // Update the device's token balance
  await db.rawUpdate(
    "UPDATE client_device SET tokens = tokens + ? WHERE id = ?",
    [tokens, clientDeviceId],
  );

  // Insert a transaction record
  final transaction = Tx(
    clientDeviceId: clientDeviceId,
    type: "purchase_token",
    amount: tokens.toDouble(),
    transactionId: transactionId,
    createdAt: createdAt, // Use created_at
  );
  await db.insert("transactions", transaction.toMap());

  return {"status": "verified", "tokens_added": tokens};
}

Future<int> insertTransaction(Tx tx) async {
  final db = await DatabaseProvider().database;

  // Ensure transaction_id is not null
  if (tx.transactionId == null || tx.transactionId!.isEmpty) {
    throw Exception("Transaction ID cannot be null or empty");
  }

  debugPrint(
    'Debug: insertTransaction called with clientDeviceId=${tx.clientDeviceId}, type=${tx.type}, amount=${tx.amount}, txnId=${tx.transactionId}',
  );
  try {
    debugPrint(
      'Debug: insertTransaction about to execute db.insert for txnId=${tx.transactionId}, tx map=${tx.toMap()}',
    );
    final result = await db.insert(
      "transactions",
      tx.toMap(),
      conflictAlgorithm: ConflictAlgorithm.replace,
    );
    debugPrint(
      'Debug: insertTransaction db.insert returned id=$result for txnId=${tx.transactionId}',
    );
    debugPrint('✅ insertTransaction success: id=$result, map=${tx.toMap()}');
    return result;
  } catch (e) {
    debugPrint('❌ insertTransaction failed: $e');
    debugPrint(
      'Debug: insertTransaction error details: ${e.toString()}, tx=${tx.toMap()}, db state: ${db.isOpen ? "open" : "closed"}',
    );
    rethrow;
  }
}

/// ==================== QUERY HELPERS ====================

Future<ClientDevice?> getDeviceByDeviceId(String deviceId) async {
  final db = await DatabaseProvider().database;
  final rows = await db.query(
    "client_device",
    where: "device_id = ?",
    whereArgs: [deviceId],
  );
  return rows.isNotEmpty ? ClientDevice.fromMap(rows.first) : null;
}

Future<List<Tx>> getTransactionsForDevice(int clientDeviceId) async {
  final db = await DatabaseProvider().database;
  debugPrint(
    'Debug: getTransactionsForDevice query for clientDeviceId=$clientDeviceId',
  );
  final rows = await db.query(
    "transactions",
    where: "client_device_id = ?",
    whereArgs: [clientDeviceId],
    orderBy: "created_at DESC, id DESC",
  );
  final txns = rows.map((e) => Tx.fromMap(e)).toList();
  debugPrint(
    'Debug: getTransactionsForDevice returned ${txns.length} txns: types=[${txns.map((t) => t.type).toList()}]',
  );
  return txns;
}

Future<void> syncBackendTransactions(
  List<dynamic> transactions,
  int clientDeviceId,
) async {
  final pending = <Tx>[];
  for (final raw in transactions) {
    final data = Map<String, dynamic>.from(raw as Map);
    final transactionId = data['transaction_id']?.toString();
    if (transactionId == null || transactionId.isEmpty) continue;
    pending.add(
      Tx(
        clientDeviceId: clientDeviceId,
        type: data['type'] ?? 'unknown',
        amount: (data['amount'] as num?)?.toDouble() ?? 0,
        transactionId: transactionId,
        item: data['item']?.toString(),
        category: data['category']?.toString(),
        createdAt: data['created_at']?.toString(),
      ),
    );
  }
  if (pending.isEmpty) return;

  final db = await DatabaseProvider().database;
  await db.transaction((txn) async {
    final existingIds = <String>{};
    final ids = pending.map((tx) => tx.transactionId!).toSet().toList();
    for (var start = 0; start < ids.length; start += 500) {
      final chunk = ids.skip(start).take(500).toList();
      final rows = await txn.query(
        'transactions',
        columns: ['transaction_id'],
        where:
            'client_device_id = ? AND transaction_id IN (${List.filled(chunk.length, '?').join(',')})',
        whereArgs: [clientDeviceId, ...chunk],
      );
      existingIds.addAll(rows.map((row) => row['transaction_id'].toString()));
    }

    final batch = txn.batch();
    final insertedIds = <String>{};
    for (final transaction in pending) {
      final transactionId = transaction.transactionId!;
      if (!existingIds.contains(transactionId) &&
          insertedIds.add(transactionId)) {
        batch.insert('transactions', transaction.toMap());
      }
    }
    await batch.commit(noResult: true);
  });
}

Future<List<Payment>> getPaymentsForDevice(int clientDeviceId) async {
  final db = await DatabaseProvider().database;
  final rows = await db.query(
    "payment",
    where: "client_device_id = ?",
    whereArgs: [clientDeviceId],
    orderBy: "created_at DESC",
  );
  return rows.map((e) => Payment.fromMap(e)).toList();
}

/// ==================== UPDATE HELPERS ====================

Future<int> updateDeviceTokens(String deviceId, int delta) async {
  final db = await DatabaseProvider().database;

  final device = await getDeviceByDeviceId(deviceId);
  if (device == null) {
    throw Exception("Device not found");
  }

  final newTokens = (device.tokens + delta).clamp(0, 1 << 31);
  return await db.update(
    "client_device",
    {'tokens': newTokens},
    where: "device_id = ?",
    whereArgs: [deviceId],
  );
}

/// ==================== DELETE HELPERS ====================

/// Reset device state: delete client_device row and related transactions/payments
Future<void> resetDevice(String deviceId) async {
  final db = await DatabaseProvider().database;
  final device = await getDeviceByDeviceId(deviceId);
  if (device == null) {
    debugPrint('resetDevice: Device $deviceId not found');
    return;
  }

  // Delete related mpesa_receipts
  await db.delete(
    'mpesa_receipts',
    where: 'client_device_id = ?',
    whereArgs: [device.id],
  );

  // Delete related transactions
  await db.delete(
    'transactions',
    where: 'client_device_id = ?',
    whereArgs: [device.id],
  );

  // Delete related payments
  await db.delete(
    'payment',
    where: 'client_device_id = ?',
    whereArgs: [device.id],
  );

  // Delete the device row
  await db.delete(
    'client_device',
    where: 'device_id = ?',
    whereArgs: [deviceId],
  );

  debugPrint(
    'resetDevice: Cleared state for $deviceId (device.id=${device.id}, deleted mpesa_receipts/transactions/payments/device)',
  );
}

/// ==================== CENTRALIZED FETCHERS ====================

/// Fetch device token balance from backend (no local caching)
Future<int> getDeviceBalance(String deviceId) async {
  try {
    final response = await http
        .get(
          Uri.parse('${AppConfig.baseUrl}/device/info/$deviceId'),
          headers: {'Content-Type': 'application/json'},
        )
        .timeout(const Duration(seconds: 10));
    if (response.statusCode == 200) {
      final data = jsonDecode(response.body);
      final balance = data['tokens'] ?? 0;
      debugPrint('📊 Centralized balance fetch for $deviceId: $balance');
      return balance;
    } else {
      debugPrint(
        '⚠️ Failed to fetch balance for $deviceId: ${response.statusCode}',
      );
      return 0;
    }
  } catch (e) {
    debugPrint('⚠️ Error fetching balance for $deviceId: $e');
    return 0;
  }
}

/// Fetch device transactions from backend and sync to local DB
Future<List<Tx>> getDeviceTransactions(String deviceId) async {
  try {
    final response = await http
        .get(
          Uri.parse(
            '${AppConfig.baseUrl}/device/transactions/$deviceId',
          ),
          headers: {'Content-Type': 'application/json'},
        )
        .timeout(const Duration(seconds: 10));
    if (response.statusCode == 200) {
      final txnData = jsonDecode(response.body) as List;
      final localDevice = await getDeviceByDeviceId(deviceId);
      final clientDeviceId = localDevice?.id ?? 1;
      await syncBackendTransactions(txnData, clientDeviceId);

      // Return backend data as List<Tx>
      final transactions = txnData.map((e) => Tx.fromMap(e)).toList();
      debugPrint(
        '📊 Centralized transactions fetch for $deviceId: ${transactions.length} items',
      );
      return transactions;
    } else {
      debugPrint(
        '⚠️ Failed to fetch transactions for $deviceId: ${response.statusCode}',
      );
      // Fallback to local
      final localDevice = await getDeviceByDeviceId(deviceId);
      if (localDevice != null) {
        return await getTransactionsForDevice(localDevice.id!);
      }
      return [];
    }
  } catch (e) {
    debugPrint('⚠️ Error fetching transactions for $deviceId: $e');
    // Fallback to local
    final localDevice = await getDeviceByDeviceId(deviceId);
    if (localDevice != null) {
      return await getTransactionsForDevice(localDevice.id!);
    }
    return [];
  }
}
