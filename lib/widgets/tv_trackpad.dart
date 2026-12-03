import 'package:flutter/material.dart';
import 'package:google_fonts/google_fonts.dart';

import '../services/tv_remote_service.dart';
import 'terminal_line.dart';

/// Laptop-trackpad-style surface for driving a connected Android TV.
///
/// Drag to move focus, tap to select. Gestures are translated into D-pad key
/// events because the TV Remote protocol speaks keys, not coordinates -- so a
/// swipe becomes one or more directional presses once it passes a threshold.
///
/// The orange light sits bottom-left, inverting the laptop convention: on a
/// laptop that light means the pad is *disabled*, here it means the pad is
/// live and a TV is listening.
class TvTrackpad extends StatefulWidget {
  const TvTrackpad({
    super.key,
    this.height = 160,
    this.asWalletCard = false,
    this.caption,
    this.onPairNow,
    this.onApps,
  });

  final double height;
  final bool asWalletCard;

  /// Opens the DIAL app launcher (YouTube, Netflix, ...) for boxes that are
  /// Cast/DIAL rather than full Android TV -- the "select apps while the kiosk
  /// is backgrounded" tier. Null hides the chip (e.g. on a real Android TV
  /// where the D-pad already navigates the launcher).
  final VoidCallback? onApps;

  /// Instruction drawn inside the card, on the lower band. The pad keeps
  /// the rest of the glass.
  final String? caption;

  /// Tapped from the idle (not-connected) state's "Pair now" button. The pad
  /// itself only knows it's inert -- it doesn't own the pairing flow, so the
  /// caller (page3) supplies what "Pair now" means there (opens the TV
  /// connect sheet). Null hides the button and falls back to the plain
  /// "Not connected" caption, same as before.
  final VoidCallback? onPairNow;

  @override
  State<TvTrackpad> createState() => _TvTrackpadState();
}

class _TvTrackpadState extends State<TvTrackpad> {
  static const double _stepThreshold = 26.0;

  /// Why the pad is inert and how to fix it: installing the app on the TV
  /// is not the same as pairing with it (that's the separate TLS/PIN
  /// handshake on :6466/:6467) -- a manual sideload never runs it, so the
  /// pad can sit dead even once the app is on the TV and streaming.
  Widget _buildNotPaired() {
    return Column(
      mainAxisSize: MainAxisSize.min,
      children: [
        Text(
          'Not paired with a TV yet',
          textAlign: TextAlign.center,
          style: TextStyle(
            color: Colors.white.withOpacity(0.55),
            fontSize: 12,
            fontWeight: FontWeight.w600,
            height: 1.4,
          ),
        ),
        const SizedBox(height: 2),
        Text(
          'Installing the app isn\'t pairing — tap below\n'
          'to enter the PIN the TV is showing.',
          textAlign: TextAlign.center,
          style: TextStyle(
            color: Colors.white.withOpacity(0.32),
            fontSize: 10.5,
            height: 1.4,
          ),
        ),
        if (widget.onPairNow != null) ...[
          const SizedBox(height: 9),
          GestureDetector(
            onTap: widget.onPairNow,
            child: Container(
              padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 6),
              decoration: BoxDecoration(
                color: Colors.white.withOpacity(0.14),
                borderRadius: BorderRadius.circular(20),
                border: Border.all(color: Colors.white.withOpacity(0.35)),
              ),
              child: const Text(
                'Pair now',
                style: TextStyle(
                  color: Colors.white,
                  fontSize: 12,
                  fontWeight: FontWeight.w600,
                ),
              ),
            ),
          ),
        ],
      ],
    );
  }

  Offset _accumulated = Offset.zero;

  void _onPanUpdate(DragUpdateDetails details) {
    _accumulated += details.delta;

    // Emit at most one direction per threshold crossing, favouring whichever
    // axis has travelled further, so a diagonal drag doesn't fire both.
    if (_accumulated.distance < _stepThreshold) return;

    final tv = TvRemoteService.instance;
    if (_accumulated.dx.abs() > _accumulated.dy.abs()) {
      tv.sendKey(_accumulated.dx > 0 ? TvKey.dpadRight : TvKey.dpadLeft);
    } else {
      tv.sendKey(_accumulated.dy > 0 ? TvKey.dpadDown : TvKey.dpadUp);
    }
    _accumulated = Offset.zero;
  }

  @override
  Widget build(BuildContext context) {
    return AnimatedBuilder(
      animation: TvRemoteService.instance,
      builder: (context, _) {
        final tv = TvRemoteService.instance;
        final active = tv.isConnected;
        final cardMode = widget.asWalletCard;
        final orange = const Color(0xFFEC5D10);

        // Match WalletStatusCard frame (margin 16, radius 16, height 160).
        // Connected pad uses a darker surface gradient so it reads as a
        // trackpad, not a second solid-orange wallet tile.
        return Container(
          height: widget.height,
          margin: EdgeInsets.symmetric(
            horizontal: 16.0,
            vertical: cardMode ? 0.0 : 8.0,
          ),
          decoration: BoxDecoration(
            gradient: cardMode
                ? LinearGradient(
                    begin: Alignment.topLeft,
                    end: Alignment.bottomRight,
                    colors: active
                        ? const [
                            Color(0xFF5C2A12),
                            Color(0xFF8B3A12),
                            Color(0xFFEC5D10),
                          ]
                        : const [
                            Color(0xFFEC5D10),
                            Color(0xFFD4530E),
                            Color(0xFFB8470C),
                          ],
                    stops: const [0.0, 0.45, 1.0],
                  )
                : null,
            color: cardMode ? null : Colors.black,
            borderRadius: BorderRadius.circular(16.0),
            border: Border.all(
              color: cardMode
                  ? Colors.white.withOpacity(active ? 0.55 : 0.25)
                  : active
                      ? orange
                      : orange.withOpacity(0.25),
              width: cardMode ? 1.5 : 2,
            ),
            boxShadow: cardMode
                ? [
                    BoxShadow(
                      color: orange.withOpacity(0.35),
                      blurRadius: 10,
                      offset: const Offset(0, 4),
                    ),
                  ]
                : null,
          ),
          child: Stack(
            children: [
              Positioned.fill(
                child: GestureDetector(
                  behavior: HitTestBehavior.opaque,
                  onPanUpdate: active ? _onPanUpdate : null,
                  onPanEnd: (_) => _accumulated = Offset.zero,
                  onTap: active ? () => tv.sendKey(TvKey.dpadCenter) : null,
                  onDoubleTap: active ? () => tv.sendKey(TvKey.back) : null,
                  onLongPress: active ? () => tv.sendKey(TvKey.home) : null,
                  // Inactive state always explains itself now, caption or not
                  // (page3 always passes a caption here, which is what made
                  // the old `caption != null -> blank` branch hide this
                  // entirely in practice). Pushed above centre so it doesn't
                  // collide with the caption band pinned at the bottom.
                  child: !active
                      ? Align(
                          alignment: const Alignment(0, -0.3),
                          child: _buildNotPaired(),
                        )
                      : (widget.caption != null
                          ? const SizedBox.expand()
                          : const Center(
                              child: Text(
                                'Drag to move · tap to select\ndouble-tap back · hold for home',
                                textAlign: TextAlign.center,
                                style: TextStyle(
                                  color: Color(0x73FFFFFF), // white @ 0.45
                                  fontSize: 12,
                                  height: 1.5,
                                ),
                              ),
                            )),
                ),
              ),


              // Bottom-left activity light -- orange when a TV is connected.
              Positioned(
                left: 14,
                top: widget.caption == null ? null : 14,
                bottom: widget.caption == null ? 14 : null,
                child: Container(
                  width: 12,
                  height: 12,
                  decoration: BoxDecoration(
                    shape: BoxShape.circle,
                    color: active
                        ? const Color(0xFFEC5D10)
                        : Colors.white.withOpacity(0.15),
                    boxShadow: active
                        ? [
                            BoxShadow(
                              color: const Color(0xFFEC5D10).withOpacity(0.6),
                              blurRadius: 10,
                              spreadRadius: 1,
                            ),
                          ]
                        : null,
                  ),
                ),
              ),

              // DIAL app launcher chip -- the standard way to open an app on a
              // Cast/DIAL box (this product's actual hardware) while the kiosk
              // is backgrounded. Tap-through is isolated from the pad's pan
              // gesture because it sits in its own Positioned above it.
              if (active && widget.onApps != null)
                Positioned(
                  left: 34,
                  top: 10,
                  child: GestureDetector(
                    onTap: widget.onApps,
                    child: Container(
                      padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 6),
                      decoration: BoxDecoration(
                        color: Colors.white.withOpacity(0.14),
                        borderRadius: BorderRadius.circular(20),
                        border: Border.all(color: Colors.white.withOpacity(0.35)),
                      ),
                      child: const Text(
                        'TV apps',
                        style: TextStyle(
                          color: Colors.white,
                          fontSize: 11,
                          fontWeight: FontWeight.w600,
                        ),
                      ),
                    ),
                  ),
                ),

              if (active && tv.connectedHost != null)
                Positioned(
                  right: 14,
                  top: widget.caption == null ? null : 12,
                  bottom: widget.caption == null ? 12 : null,
                  child: Text(
                    tv.connectedHost!,
                    style: TextStyle(
                      color: Colors.white.withOpacity(0.35),
                      fontSize: 10,
                    ),
                  ),
                ),

              if (widget.caption != null)
                Positioned(
                  left: 16,
                  right: 16,
                  bottom: 10,
                  height: 40,
                  child: IgnorePointer(
                    child: Center(
                      child: TerminalLine(
                        key: ValueKey<String>('trackpad-${widget.caption}'),
                        text: widget.caption!,
                        textAlign: TextAlign.center,
                        maxLines: 2,
                        style: GoogleFonts.jetBrainsMono(
                          color: Colors.white,
                          fontSize: 16,
                          fontWeight: FontWeight.w600,
                          height: 1.15,
                        ),
                      ),
                    ),
                  ),
                ),
            ],
          ),
        );
      },
    );
  }
}
