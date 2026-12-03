import 'package:flutter/material.dart';

class VoteButton extends StatefulWidget {
  final bool isUp;
  final int count;
  final VoidCallback onPressed;
  final Color backgroundColor;
  final Color textColor;

  const VoteButton({
    super.key,
    required this.isUp,
    required this.count,
    required this.onPressed,
    this.backgroundColor = const Color(0xFFEC5D10),
    this.textColor = Colors.white,
  });

  @override
  State<VoteButton> createState() => _VoteButtonState();
}

class _VoteButtonState extends State<VoteButton>
    with SingleTickerProviderStateMixin {
  late AnimationController _controller;
  late Animation<Offset> _slide;
  bool _showArrow = false;

  @override
  void initState() {
    super.initState();
    _controller = AnimationController(
      duration: const Duration(milliseconds: 350),
      vsync: this,
    );
    _slide = Tween<Offset>(
      begin: Offset(0, widget.isUp ? 0.5 : -0.5),
      end: Offset.zero,
    ).animate(CurvedAnimation(
      parent: _controller,
      curve: Curves.easeOut,
    ));
  }

  @override
  void didUpdateWidget(covariant VoteButton oldWidget) {
    if (oldWidget.isUp != widget.isUp) {
      // Rebuild slide direction if button orientation changes (rare)
      _slide = Tween<Offset>(
        begin: Offset(0, widget.isUp ? 0.5 : -0.5),
        end: Offset.zero,
      ).animate(CurvedAnimation(
        parent: _controller,
        curve: Curves.easeOut,
      ));
    }
    super.didUpdateWidget(oldWidget);
  }

  @override
  void dispose() {
    _controller.dispose();
    super.dispose();
  }

  Future<void> _handleTap() async {
    setState(() => _showArrow = true);
    await _controller.forward();
    await _controller.reverse();
    setState(() => _showArrow = false);

    // Trigger parent update AFTER arrow disappears → new number shows “under” it
    widget.onPressed();
  }

  @override
  Widget build(BuildContext context) {
    return GestureDetector(
      onTap: _handleTap,
      child: CircleAvatar(
        backgroundColor: widget.backgroundColor,
        radius: 22,
        child: AnimatedSwitcher(
          duration: const Duration(milliseconds: 250),
          transitionBuilder: (child, anim) {
            // Arrow: slide + fade; Count: scale
            final isArrow = child.key == const ValueKey('arrow');
            if (isArrow) {
              return SlideTransition(
                position: _slide,
                child: FadeTransition(opacity: anim, child: child),
              );
            }
            return ScaleTransition(scale: anim, child: child);
          },
          child: _showArrow
              ? Icon(
                  widget.isUp ? Icons.arrow_upward : Icons.arrow_downward,
                  key: const ValueKey('arrow'),
                  color: widget.textColor,
                  size: 20,
                )
              : Text(
                  '${widget.count}',
                  key: const ValueKey('count'),
                  style: TextStyle(
                    color: widget.textColor,
                    fontWeight: FontWeight.bold,
                    fontSize: 16,
                  ),
                ),
        ),
      ),
    );
  }
}
