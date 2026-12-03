import 'package:flutter/material.dart';

import '../micro-server.dart';

/// Lightning + offline "server" pill. Tap → same recovery instruction used
/// when a download is stuck (no in-app Stop/Start controls).
class MicroServerStatusChip extends StatefulWidget {
  const MicroServerStatusChip({super.key});

  @override
  State<MicroServerStatusChip> createState() => _MicroServerStatusChipState();
}

class _MicroServerStatusChipState extends State<MicroServerStatusChip>
    with SingleTickerProviderStateMixin {
  late final AnimationController _blink = AnimationController(
    vsync: this,
    duration: const Duration(milliseconds: 700),
  )..repeat(reverse: true);

  @override
  void dispose() {
    _blink.dispose();
    super.dispose();
  }

  void _onPillTap() {
    showDialog<void>(
      context: context,
      barrierDismissible: true,
      builder: (ctx) {
        return Dialog(
          backgroundColor: Colors.transparent,
          insetPadding: const EdgeInsets.symmetric(horizontal: 28, vertical: 24),
          child: Material(
            color: const Color(0xE60A0A0A),
            borderRadius: BorderRadius.circular(12),
            child: Padding(
              padding: const EdgeInsets.fromLTRB(16, 14, 8, 16),
              child: Column(
                mainAxisSize: MainAxisSize.min,
                children: [
                  Row(
                    children: [
                      const Expanded(
                        child: Text(
                          'App server offline · pull down, Stop Wowzee, open again',
                          style: TextStyle(
                            color: Color(0xFFF5F0E6),
                            fontSize: 13,
                            fontWeight: FontWeight.w600,
                          ),
                        ),
                      ),
                      IconButton(
                        icon: const Icon(Icons.close, color: Color(0xFFB8B0A4), size: 20),
                        onPressed: () => Navigator.of(ctx).pop(),
                      ),
                    ],
                  ),
                ],
              ),
            ),
          ),
        );
      },
    );
  }

  @override
  Widget build(BuildContext context) {
    return ValueListenableBuilder<bool?>(
      valueListenable: MicroServerHealth.instance.alive,
      builder: (context, alive, _) {
        final isActive = alive != false;
        if (isActive) {
          return const Tooltip(
            message: 'Micro-server active',
            child: Icon(Icons.flash_on, color: Colors.yellow, size: 20),
          );
        }
        return Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            const Tooltip(
              message: 'Micro-server offline',
              child: Icon(Icons.flash_on, color: Colors.grey, size: 20),
            ),
            const SizedBox(width: 6),
            GestureDetector(
              onTap: _onPillTap,
              child: AnimatedBuilder(
                animation: _blink,
                builder: (context, _) {
                  final t = _blink.value;
                  final bg = Color.lerp(
                    const Color(0xFFB71C1C),
                    const Color(0xFFE53935),
                    t,
                  )!;
                  return Container(
                    padding:
                        const EdgeInsets.symmetric(horizontal: 10, vertical: 4),
                    decoration: BoxDecoration(
                      color: bg,
                      borderRadius: BorderRadius.circular(999),
                    ),
                    child: const Text(
                      'server',
                      style: TextStyle(
                        color: Colors.black,
                        fontSize: 11,
                        fontWeight: FontWeight.w800,
                        letterSpacing: 0.3,
                      ),
                    ),
                  );
                },
              ),
            ),
          ],
        );
      },
    );
  }
}
