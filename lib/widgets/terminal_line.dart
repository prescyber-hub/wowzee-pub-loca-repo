import 'dart:async';
import 'dart:math' as math;

import 'package:flutter/material.dart';
import 'package:flutter/scheduler.dart';

/// A hand-rolled, char-by-char terminal-style reveal for instruction/caption
/// text, with a continuously-blinking cursor. No animation package -- same
/// raw-Ticker pattern already used by the glass-face widgets in page3.dart
/// (createTicker + manual lerp), so it shares their cost and lifecycle
/// model rather than introducing a second one.
///
/// The cursor keeps blinking even once the line is fully typed and holding
/// -- a terminal prompt doesn't go still just because nothing's being
/// typed, and stopping it would read as "frozen" rather than "done".
class TerminalLine extends StatefulWidget {
  const TerminalLine({
    super.key,
    required this.text,
    required this.style,
    this.textAlign = TextAlign.center,
    this.maxLines = 1,
    this.msPerChar = 32,
    this.jitter = 0.35,
    this.cursor = '▌',
    this.onChar,
  });

  final String text;
  final TextStyle style;
  final TextAlign textAlign;
  final int maxLines;

  /// Base interval between characters landing, before jitter.
  final int msPerChar;

  /// Fractional random jitter applied to each char's interval (0.35 = ±35%)
  /// so the reveal reads as a terminal actually printing, not a metronome.
  final double jitter;

  final String cursor;

  /// Fired once per character as it lands (reveal index, 1-based). Used to
  /// drive the mouth-pulse on the face behind this caption; harmless to
  /// leave unset where there's no face (e.g. the TV-trackpad caption).
  final ValueChanged<int>? onChar;

  @override
  State<TerminalLine> createState() => _TerminalLineState();
}

class _TerminalLineState extends State<TerminalLine> with SingleTickerProviderStateMixin {
  late final Ticker _tick;
  Duration? _last;
  final _rand = math.Random();

  int _shown = 0;
  double _charClock = 0;
  double _nextCharAt = 0;
  double _cursorClock = 0;
  bool _cursorOn = true;

  @override
  void initState() {
    super.initState();
    _nextCharAt = _jitterInterval();
    _tick = createTicker(_onTick)..start();
  }

  @override
  void didUpdateWidget(covariant TerminalLine old) {
    super.didUpdateWidget(old);
    if (old.text != widget.text) {
      _shown = 0;
      _charClock = 0;
      _nextCharAt = _jitterInterval();
    }
  }

  @override
  void dispose() {
    _tick.dispose();
    super.dispose();
  }

  double _jitterInterval() {
    final base = widget.msPerChar / 1000.0;
    final j = (_rand.nextDouble() * 2 - 1) * widget.jitter;
    return (base * (1 + j)).clamp(0.01, 1.0);
  }

  void _onTick(Duration elapsed) {
    final prev = _last;
    _last = elapsed;
    final dt = prev == null
        ? 0.016
        : ((elapsed - prev).inMicroseconds / 1000000.0).clamp(0.0, 0.05).toDouble();

    // Cursor blinks on its own clock, independent of typing progress -- it
    // never stops, typing or not.
    var changed = false;
    _cursorClock += dt;
    if (_cursorClock >= 0.5) {
      _cursorClock -= 0.5;
      _cursorOn = !_cursorOn;
      changed = true;
    }

    if (_shown < widget.text.length) {
      _charClock += dt;
      if (_charClock >= _nextCharAt) {
        _charClock = 0;
        _nextCharAt = _jitterInterval();
        _shown++;
        widget.onChar?.call(_shown);
      }
      changed = true;
    }
    if (changed && mounted) setState(() {});
  }

  @override
  Widget build(BuildContext context) {
    final shown = widget.text.substring(0, _shown.clamp(0, widget.text.length));
    return RichText(
      textAlign: widget.textAlign,
      maxLines: widget.maxLines,
      overflow: TextOverflow.ellipsis,
      text: TextSpan(
        style: widget.style,
        children: [
          TextSpan(text: shown),
          TextSpan(text: _cursorOn ? widget.cursor : ''),
        ],
      ),
    );
  }
}
