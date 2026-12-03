import 'dart:convert';
import 'package:flutter/foundation.dart';
import 'package:shared_preferences/shared_preferences.dart';

enum HandshakeStatus { ok, fail, pending }

class HandshakeEvent {
  final DateTime timestamp;
  final String step;       // e.g. "register", "flags", "balance", "elect"
  final HandshakeStatus status;
  final String detail;
  final String emoji;

  HandshakeEvent({
    required this.step,
    required this.status,
    required this.detail,
    DateTime? timestamp,
  })  : timestamp = timestamp ?? DateTime.now(),
        emoji = status == HandshakeStatus.ok
            ? '✅'
            : status == HandshakeStatus.fail
                ? '❌'
                : '⏳';

  Map<String, dynamic> toJson() => {
        'ts': timestamp.toIso8601String(),
        'step': step,
        'status': status.name,
        'detail': detail,
      };

  static HandshakeEvent fromJson(Map<String, dynamic> j) => HandshakeEvent(
        step: j['step'] ?? '',
        status: HandshakeStatus.values.firstWhere(
          (s) => s.name == j['status'],
          orElse: () => HandshakeStatus.pending,
        ),
        detail: j['detail'] ?? '',
        timestamp: DateTime.tryParse(j['ts'] ?? '') ?? DateTime.now(),
      );

  String get label => '${emoji} ${step}: ${detail}';
}

/// Singleton in-memory log with SharedPreferences persistence.
class HandshakeLogger extends ChangeNotifier {
  static final HandshakeLogger instance = HandshakeLogger._();
  HandshakeLogger._();

  static const _prefKey = 'handshake_log';
  static const _maxEvents = 100;

  final List<HandshakeEvent> _events = [];
  List<HandshakeEvent> get events => List.unmodifiable(_events);

  Future<void> init() async {
    try {
      final prefs = await SharedPreferences.getInstance();
      final raw = prefs.getString(_prefKey);
      if (raw != null) {
        final list = jsonDecode(raw) as List;
        _events.addAll(list.map((e) => HandshakeEvent.fromJson(e as Map<String, dynamic>)));
      }
    } catch (_) {}
  }

  Future<void> log(String step, HandshakeStatus status, String detail) async {
    final event = HandshakeEvent(step: step, status: status, detail: detail);
    _events.insert(0, event);
    if (_events.length > _maxEvents) _events.removeLast();
    debugPrint('[Handshake] ${event.label}');
    notifyListeners();
    _persist();
  }

  void clear() {
    _events.clear();
    notifyListeners();
    _persist();
  }

  Future<void> _persist() async {
    try {
      final prefs = await SharedPreferences.getInstance();
      await prefs.setString(_prefKey, jsonEncode(_events.map((e) => e.toJson()).toList()));
    } catch (_) {}
  }
}
