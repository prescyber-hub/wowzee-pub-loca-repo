import 'dart:async';
import 'dart:convert';
import 'package:flutter/foundation.dart';
import 'platform_channels.dart' show PlatformChannels;
import '../config/app_config.dart';
import '../store.dart' show PaymentParser;
import 'receipt_service.dart' show MpesaClient;

/// A single incoming M-Pesa SMS the admin has seen, for the screen-3 list.
class AdminSmsItem {
  final String ref;
  final double amount;
  final String body;
  final int timestamp;
  final String? sender;
  String status; // 'uploaded' | 'reconciled' | 'no_match' | 'error'
  AdminSmsItem({
    required this.ref,
    required this.amount,
    required this.body,
    required this.timestamp,
    this.sender,
    this.status = 'uploaded',
  });
}

/// Admin-side real-time SMS reconciler.
///
/// When the device is the elected admin (Master, 0703103960), this listens to
/// every incoming M-Pesa SMS via the native receiver and auto-posts each
/// "received from" receipt to /api/reactivate/verify. The backend matches it
/// to a pending customer request by TRANSACTION ID and, on match, silently
/// mints floor(ksh × 1.2) ST to the customer — no manual admin action.
///
/// Only the admin's inbox contains these "received" messages, so this runs
/// only when isAdmin/isAdminRuntime is true (started/stopped by the wallet).
class AdminSmsReconciler {
  AdminSmsReconciler._();
  static final AdminSmsReconciler instance = AdminSmsReconciler._();

  StreamSubscription? _sub;
  bool get isRunning => _sub != null;

  /// The incoming M-Pesa SMS items the admin has seen, newest first. Screen 3
  /// renders these as cards (same design language as transaction items).
  final ValueNotifier<List<AdminSmsItem>> items =
      ValueNotifier<List<AdminSmsItem>>([]);

  void _record(AdminSmsItem item) {
    final list = [item, ...items.value];
    // Cap to a reasonable window so the list doesn't grow unbounded.
    items.value = list.length > 100 ? list.sublist(0, 100) : list;
  }

  /// Start listening. Idempotent. Safe to call before admin status is known —
  /// it only actually subscribes when the device is admin. Call ensureActive()
  /// again after admin status changes.
  void start() {
    ensureActive();
  }

  /// Re-evaluate admin status and (de)activate the listener accordingly. Called
  /// on app start (so it runs in the background via the foreground service that
  /// keeps the main isolate alive) and whenever is_admin flips.
  void ensureActive() {
    final admin = AppConfig.isAdmin || AppConfig.isAdminRuntime;
    if (admin && _sub == null) {
      debugPrint('📡 AdminSmsReconciler: activating (admin) — background-persistent');
      _sub = PlatformChannels.incomingMpesaSms.listen(
        _onIncoming,
        onError: (e) => debugPrint('AdminSmsReconciler stream error: $e'),
      );
    } else if (!admin && _sub != null) {
      stop();
    }
  }

  void stop() {
    _sub?.cancel();
    _sub = null;
    debugPrint('📴 AdminSmsReconciler: stopped');
  }

  Future<void> _onIncoming(Map<String, dynamic> event) async {
    final body = (event['body'] as String?) ?? '';
    if (body.isEmpty) return;

    // Only "received from" messages carry a reconcilable inbound payment.
    final lower = body.toLowerCase();
    if (!(lower.contains('received') && lower.contains('from'))) return;

    final parsed = PaymentParser.parse(body);
    final ref = parsed['transaction_id'] as String?;
    final amount = parsed['amount'] as double?;
    if (ref == null || amount == null || amount <= 0) {
      debugPrint('AdminSmsReconciler: unparseable SMS, skipping');
      return;
    }

    debugPrint('📨 Admin auto-upload: ref=$ref amount=$amount');
    final item = AdminSmsItem(
      ref: ref,
      amount: amount,
      body: body,
      timestamp: (event['timestamp'] as int?) ?? DateTime.now().millisecondsSinceEpoch,
      sender: parsed['sender'] as String?,
    );
    _record(item);

    try {
      final client = await MpesaClient.client;
      final res = await client.post(
        Uri.parse('${AppConfig.baseUrl}/api/reactivate/verify'),
        headers: {'Content-Type': 'application/json'},
        body: jsonEncode({
          'ref': ref,
          'amount': amount,
          'sender': parsed['sender'], // informational; masked on real network
        }),
      );
      // 200 = reconciled; 404 = no pending customer request yet (customer may
      // submit later — their retry will match this ref once it's pending, and
      // the backend is idempotent on ref). Both are non-fatal here.
      if (res.statusCode == 200) {
        item.status = 'reconciled';
      } else if (res.statusCode == 404) {
        item.status = 'no_match';
      } else {
        item.status = 'error';
      }
      items.value = List.of(items.value); // notify
      debugPrint('📤 Admin verify: ${res.statusCode} ${res.body}');
    } catch (e) {
      item.status = 'error';
      items.value = List.of(items.value);
      debugPrint('AdminSmsReconciler post failed: $e');
    }
  }
}
