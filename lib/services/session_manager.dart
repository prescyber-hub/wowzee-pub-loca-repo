import 'dart:convert';
import 'package:flutter/material.dart';
import 'package:path/path.dart';
import 'package:sqflite/sqflite.dart';
import 'package:path_provider/path_provider.dart';
import 'package:shared_preferences/shared_preferences.dart';

class SessionManager {
  static const int FIRST_ACTIVATION_DAYS = 15;
  static const int REACTIVATION_DAYS = 7;
  static const int TRANSACTION_EXTENSION_DAYS = 10;

  static Database? _database;
  static SessionManager? _instance;

  factory SessionManager() {
    _instance ??= SessionManager._internal();
    return _instance!;
  }

  SessionManager._internal();

  Future<Database> get database async {
    if (_database != null) return _database!;
    _database = await _initDatabase();
    return _database!;
  }

  Future<Database> _initDatabase() async {
    String path = join(await getDatabasesPath(), 'session_manager.db');

    return await openDatabase(
      path,
      version: 1,
      onCreate: (db, version) async {
        await db.execute('''
          CREATE TABLE active_sessions (
            id INTEGER PRIMARY KEY AUTOINCREMENT,
            device_id TEXT NOT NULL UNIQUE,
            session_status TEXT NOT NULL DEFAULT 'pending',
            activation_type TEXT NOT NULL DEFAULT 'first_time',
            expiry_date DATETIME NOT NULL,
            created_at DATETIME DEFAULT CURRENT_TIMESTAMP,
            updated_at DATETIME DEFAULT CURRENT_TIMESTAMP
          )
        ''');

        await db.execute('''
          CREATE TABLE transaction_log (
            id INTEGER PRIMARY KEY AUTOINCREMENT,
            device_id TEXT NOT NULL,
            transaction_type TEXT NOT NULL,
            transaction_amount REAL,
            item_id TEXT,
            token_amount INTEGER,
            created_at DATETIME DEFAULT CURRENT_TIMESTAMP,
            FOREIGN KEY (device_id) REFERENCES active_sessions(device_id)
          )
        ''');

        await db.execute('''
          CREATE TABLE session_events (
            id INTEGER PRIMARY KEY AUTOINCREMENT,
            device_id TEXT NOT NULL,
            event_type TEXT NOT NULL,
            event_details TEXT,
            event_timestamp DATETIME DEFAULT CURRENT_TIMESTAMP,
            FOREIGN KEY (device_id) REFERENCES active_sessions(device_id)
          )
        ''');

        // Create indexes for performance
        await db.execute('CREATE INDEX idx_sessions_device_id ON active_sessions(device_id)');
        await db.execute('CREATE INDEX idx_transactions_device_id ON transaction_log(device_id)');
        await db.execute('CREATE INDEX idx_events_device_id ON session_events(device_id)');
        await db.execute('CREATE INDEX idx_sessions_expiry ON active_sessions(expiry_date)');
      },
    );
  }

  // Initialize session for new device
  static Future<void> initializeSession(String deviceId) async {
    final db = await SessionManager().database;
    final now = DateTime.now();

    final session = {
      'device_id': deviceId,
      'session_status': 'active',
      'activation_type': 'first_time',
      'expiry_date': now.add(Duration(days: FIRST_ACTIVATION_DAYS)).toIso8601String(),
      'created_at': now.toIso8601String(),
      'updated_at': now.toIso8601String()
    };

    await db.insert('active_sessions', session);

    // Log the event
    await _logSessionEvent(deviceId, 'session_created', {
      'activation_type': 'first_time',
      'expiry_days': FIRST_ACTIVATION_DAYS
    });
  }

  // Handle transaction and extend session
  static Future<void> processTransaction(
    String deviceId,
    String transactionType,
    double? transactionAmount,
    String? itemId,
    int? tokenAmount
  ) async {
    final db = await SessionManager().database;

    // Skip if session is expired or pending (no extensions allowed)
    final sessionStatus = await getSessionStatus(deviceId);
    if (sessionStatus['session_status'] == 'expired' || sessionStatus['session_status'] == 'pending') {
      debugPrint('❌ Cannot process transaction: session expired or pending');
      return;
    }

    // Log the transaction
    await db.insert('transaction_log', {
      'device_id': deviceId,
      'transaction_type': transactionType,
      'transaction_amount': transactionAmount,
      'item_id': itemId,
      'token_amount': tokenAmount,
      'created_at': DateTime.now().toIso8601String()
    });

    // Extend existing session
    final currentSession = await db.query(
      'active_sessions',
      where: 'device_id = ?',
      whereArgs: [deviceId]
    );

    if (currentSession.isNotEmpty) {
      final expiryDate = DateTime.parse(currentSession.first['expiry_date'] as String);
      final newExpiryDate = expiryDate.add(Duration(days: TRANSACTION_EXTENSION_DAYS));

      await db.update(
        'active_sessions',
        {
          'expiry_date': newExpiryDate.toIso8601String(),
          'updated_at': DateTime.now().toIso8601String()
        },
        where: 'device_id = ?',
        whereArgs: [deviceId]
      );

      // Log extension event
      await _logSessionEvent(deviceId, 'session_extended', {
        'extension_days': TRANSACTION_EXTENSION_DAYS,
        'reason': transactionType,
        'new_expiry': newExpiryDate.toIso8601String()
      });

      debugPrint('✅ Session extended by $TRANSACTION_EXTENSION_DAYS days for transaction: $transactionType');
    }
  }

  // Check session status for current device
  static Future<String> getSessionState() async {
    // Get device ID from SharedPreferences (same as micro-server uses)
    final prefs = await SharedPreferences.getInstance();
    final deviceId = prefs.getString('device_id') ?? 'current_device';

    try {
      final status = await getSessionStatus(deviceId);

      // Check if expired
      if (status['session_status'] == 'expired') {
        await _logSessionEvent(deviceId, 'session_expired_detected', {
          'expiry_date': status['expiry_date']
        });
        return 'Ex';
      }

      // Check if within 3 days of expiry (show warning)
      final daysRemaining = status['days_remaining'] as int;
      if (daysRemaining <= 3 && daysRemaining > 0) {
        return 'Ac'; // Still active but show warning
      }

      return status['session_status'] == 'active' ? 'Ac' : 'pending';
    } catch (e) {
      debugPrint('Session check error: $e');
      return 'pending';
    }
  }

  // Check session status
  static Future<Map<String, dynamic>> getSessionStatus(String deviceId) async {
    try {
      final db = await SessionManager().database;

      final results = await db.query(
        'active_sessions',
        where: 'device_id = ?',
        whereArgs: [deviceId]
      );

      if (results.isEmpty) {
        return {
          'session_status': 'pending',
          'expiry_date': null,
          'days_remaining': 0
        };
      }

      final session = results.first;
      final expiryDate = DateTime.parse(session['expiry_date'] as String);
      final now = DateTime.now();

      // Check if expired
      if (now.isAfter(expiryDate)) {
        await db.update(
          'active_sessions',
          {'session_status': 'expired'},
          where: 'device_id = ?',
          whereArgs: [deviceId]
        );

        await _logSessionEvent(deviceId, 'session_expired', {
          'expiry_date': expiryDate.toIso8601String()
        });

        return {
          'session_status': 'expired',
          'expiry_date': expiryDate.toIso8601String(),
          'days_remaining': 0
        };
      }

      final daysRemaining = expiryDate.difference(now).inDays;

      return {
        'session_status': session['session_status'],
        'expiry_date': expiryDate.toIso8601String(),
        'days_remaining': daysRemaining
      };
    } catch (e) {
      debugPrint('Error getting session status: $e');
      return {
        'session_status': 'error',
        'expiry_date': null,
        'days_remaining': 0
      };
    }
  }

  // Re-activate expired session
  static Future<void> reactivateSession(String deviceId) async {
    final db = await SessionManager().database;
    final now = DateTime.now();
    final newExpiryDate = now.add(Duration(days: REACTIVATION_DAYS));

    await db.update(
      'active_sessions',
      {
        'session_status': 'active',
        'activation_type': 're_activation',
        'expiry_date': newExpiryDate.toIso8601String(),
        'updated_at': now.toIso8601String()
      },
      where: 'device_id = ?',
      whereArgs: [deviceId]
    );

    // Log re-activation transaction
    await processTransaction(deviceId, 're_activation', null, null, null);
  }

  // P2P Activation Handler - receives activation from CLI or other devices
  static Future<bool> processP2PActivation(
    String deviceId,
    String activationType,
    String senderDeviceId
  ) async {
    final db = await SessionManager().database;
    final now = DateTime.now();

    try {
      // Check if session exists
      final existingSession = await db.query(
        'active_sessions',
        where: 'device_id = ?',
        whereArgs: [deviceId]
      );

      final sessionDuration = activationType == 'first_time' ? FIRST_ACTIVATION_DAYS : REACTIVATION_DAYS;

      if (existingSession.isEmpty) {
        // CREATE NEW SESSION via P2P activation
        final session = {
          'device_id': deviceId,
          'session_status': 'active',
          'activation_type': activationType,
          'expiry_date': now.add(Duration(days: sessionDuration)).toIso8601String(),
          'created_at': now.toIso8601String(),
          'updated_at': now.toIso8601String()
        };

        await db.insert('active_sessions', session);

        // Log activation event with sender info
        await _logSessionEvent(deviceId, 'p2p_activation', {
          'activation_type': activationType,
          'sender_device_id': senderDeviceId,
          'days_granted': sessionDuration,
          'channel': 'p2p'
        });

        debugPrint('✅ P2P Activation: New session created ($sessionDuration days)');

      } else {
        // UPDATE EXISTING SESSION via P2P reactivation
        final newExpiryDate = now.add(Duration(days: sessionDuration));

        await db.update(
          'active_sessions',
          {
            'session_status': 'active',
            'activation_type': activationType,
            'expiry_date': newExpiryDate.toIso8601String(),
            'updated_at': now.toIso8601String()
          },
          where: 'device_id = ?',
          whereArgs: [deviceId]
        );

        // Log reactivation event
        await _logSessionEvent(deviceId, 'p2p_reactivation', {
          'sender_device_id': senderDeviceId,
          'days_granted': sessionDuration,
          'channel': 'p2p'
        });

        debugPrint('✅ P2P Re-activation: Session extended ($sessionDuration days)');
      }

      return true;

    } catch (e) {
      debugPrint('❌ P2P activation error: $e');
      return false;
    }
  }

  // Helper to log session events
  static Future<void> _logSessionEvent(String deviceId, String eventType, Map<String, dynamic> details) async {
    try {
      final db = await SessionManager().database;
      await db.insert('session_events', {
        'device_id': deviceId,
        'event_type': eventType,
        'event_details': jsonEncode(details),
        'event_timestamp': DateTime.now().toIso8601String()
      });

      debugPrint('📝 Session Event: $eventType for $deviceId');
    } catch (e) {
      debugPrint('❌ Error logging session event: $e');
    }
  }

  // Daily cleanup job (run via cron/timer)
  static Future<void> cleanupExpiredSessions() async {
    try {
      final db = await SessionManager().database;
      final now = DateTime.now().toIso8601String();

      final result = await db.update(
        'active_sessions',
        {'session_status': 'expired'},
        where: 'expiry_date < ? AND session_status != ?',
        whereArgs: [now, 'expired']
      );

      if (result > 0) {
        debugPrint('🧹 Cleaned up $result expired sessions');
      }
    } catch (e) {
      debugPrint('❌ Error during session cleanup: $e');
    }
  }

  // For debugging - get all session data
  static Future<List<Map<String, dynamic>>> getAllSessions() async {
    final db = await SessionManager().database;
    return await db.query('active_sessions');
  }

  static Future<List<Map<String, dynamic>>> getTransactionLog() async {
    final db = await SessionManager().database;
    return await db.query('transaction_log', orderBy: 'created_at DESC', limit: 50);
  }

  static Future<List<Map<String, dynamic>>> getSessionEvents() async {
    final db = await SessionManager().database;
    return await db.query('session_events', orderBy: 'event_timestamp DESC', limit: 50);
  }

  // Reset session to expired state (for testing - simulates expired session)
  static Future<void> resetSession(String deviceId) async {
    try {
      final db = await SessionManager().database;

      // Create/update session as expired instead of deleting it
      final now = DateTime.now();
      final pastDate = now.subtract(const Duration(days: 1)); // Set expiry to yesterday

      final sessionData = {
        'device_id': deviceId,
        'session_status': 'expired',
        'activation_type': 'reset_expired',
        'expiry_date': pastDate.toIso8601String(),
        'created_at': now.toIso8601String(),
        'updated_at': now.toIso8601String()
      };

      // Insert or replace the session record
      await db.insert(
        'active_sessions',
        sessionData,
        conflictAlgorithm: ConflictAlgorithm.replace,
      );

      // Clean up related transactions and events for this device
      await db.delete(
        'transaction_log',
        where: 'device_id = ?',
        whereArgs: [deviceId]
      );
      await db.delete(
        'session_events',
        where: 'device_id = ?',
        whereArgs: [deviceId]
      );

      debugPrint('✅ Session reset to EXPIRED state for device: $deviceId');

      // Log the reset event
      await _logSessionEvent(deviceId, 'session_reset_to_expired', {
        'reason': 'manual_reset',
        'new_state': 'expired',
        'expiry_date': pastDate.toIso8601String(),
        'timestamp': now.toIso8601String()
      });

    } catch (e) {
      debugPrint('❌ Session reset error: $e');
      throw e;
    }
  }
}
