import 'dart:collection';

import 'package:flutter/foundation.dart';

/// Ring buffer of the few events that actually explain a play-on-display run.
///
/// Both halves of a session run this same app, so the same buffer serves the
/// phone (serve starts, watchdog action, rebinds) and the TV (stage changes,
/// decoder in use, frame loss, bails). The micro-server exposes it at
/// `/api/v1/diag` on whichever device is asked, and the stream harness pulls
/// it from both at the end of a run and writes it into the run artifact.
///
/// The point is that a field tester collects ONE file and that file already
/// contains both sides of the story. Reading a symptom off a photograph of a
/// TV, then guessing which of three layers produced it, is what made these
/// sessions expensive.
///
/// Deliberately tiny: bounded, allocation-cheap, and safe to call from a hot
/// path. It is a flight recorder, not a logging framework — anything that
/// would make it expensive to call defeats it.
class StreamDiag {
  StreamDiag._();

  static const int _limit = 400;
  static final Queue<Map<String, Object?>> _events = Queue();
  static DateTime? _bootedAt;

  /// Record one event. [tag] groups related lines ('play', 'cache', 'serve',
  /// 'decode', 'watchdog'); [data] carries the numbers worth having later.
  static void log(String tag, String message, {Map<String, Object?>? data}) {
    _bootedAt ??= DateTime.now();
    final ev = <String, Object?>{
      'at': DateTime.now().toIso8601String(),
      'ms': DateTime.now().difference(_bootedAt!).inMilliseconds,
      'tag': tag,
      'msg': message,
      if (data != null && data.isNotEmpty) 'data': data,
    };
    _events.addLast(ev);
    while (_events.length > _limit) {
      _events.removeFirst();
    }
    debugPrint('[diag:$tag] $message${data == null ? '' : ' $data'}');
  }

  /// Everything held, oldest first. Serialised straight onto `/api/v1/diag`.
  static List<Map<String, Object?>> snapshot() => List.unmodifiable(_events);

  static Map<String, Object?> envelope({String? role}) => {
        'role': role,
        'booted_at': _bootedAt?.toIso8601String(),
        'count': _events.length,
        'limit': _limit,
        'events': snapshot(),
      };

  static void clear() {
    _events.clear();
    _bootedAt = null;
  }
}
