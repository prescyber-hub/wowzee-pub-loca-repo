import 'package:flutter/material.dart';

/// Shared **transaction-surface help shell** (wallet stream card slot).
///
/// Theme (locked): near-black fill, cream ink, orange accent, **X top-right**.
/// Used for stalled download / micro-server recovery and download-busy warnings.
/// All future txn-surface guidance should use this widget — not orange overlays
/// or blue-grey snackbars as the primary surface.
class WowzeeServiceHelpCard extends StatefulWidget {
  const WowzeeServiceHelpCard({
    super.key,
    required this.title,
    this.headline,
    this.steps,
    this.height = 207,
    this.onDismiss,
  });

  /// Media / context name shown in quotes on the title row.
  final String title;

  /// Line under the title; default is the restart copy.
  final String? headline;

  /// Carousel steps; default is Wowzee stop/start recovery.
  final List<String>? steps;

  final double height;
  final VoidCallback? onDismiss;

  /// Palette shared by every txn-surface help instance.
  static const bg = Color(0xFF0A0A0A);
  static const ink = Color(0xFFF5F0E6);
  static const muted = Color(0xFFB8B0A4);
  static const accent = Color(0xFFEC5D10);

  /// Download / concurrent-media warning (one at a time).
  factory WowzeeServiceHelpCard.downloadBusy({
    Key? key,
    required String busyTitle,
    String? detail,
    double height = 207,
    VoidCallback? onDismiss,
  }) {
    return WowzeeServiceHelpCard(
      key: key,
      title: busyTitle,
      headline: detail ?? 'One download at a time',
      steps: const [
        'pause or finish the current title',
        'then start the new download',
        'use Restart if a title is stuck',
      ],
      height: height,
      onDismiss: onDismiss,
    );
  }

  /// Stalled torrent / dead micro-server recovery.
  factory WowzeeServiceHelpCard.restart({
    Key? key,
    required String title,
    double height = 207,
    VoidCallback? onDismiss,
  }) {
    return WowzeeServiceHelpCard(
      key: key,
      title: title,
      headline: null,
      steps: null,
      height: height,
      onDismiss: onDismiss,
    );
  }

  @override
  State<WowzeeServiceHelpCard> createState() => _WowzeeServiceHelpCardState();
}

class _WowzeeServiceHelpCardState extends State<WowzeeServiceHelpCard>
    with SingleTickerProviderStateMixin {
  static const _defaultSteps = [
    'pull down · tap “Wowzee is running”',
    'tap Stop',
    'open Wowzee again · it resumes',
  ];

  List<String> get _steps =>
      (widget.steps != null && widget.steps!.isNotEmpty)
          ? widget.steps!
          : _defaultSteps;

  late final AnimationController _beat = AnimationController(
    vsync: this,
    duration: const Duration(milliseconds: 2400),
  )..addStatusListener((s) {
      if (s == AnimationStatus.completed && mounted) {
        setState(() => _step = (_step + 1) % _steps.length);
        _beat.forward(from: 0);
      }
    });
  int _step = 0;

  @override
  void initState() {
    super.initState();
    _beat.forward();
  }

  @override
  void didUpdateWidget(covariant WowzeeServiceHelpCard oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.steps != widget.steps) {
      _step = 0;
    }
  }

  @override
  void dispose() {
    _beat.dispose();
    super.dispose();
  }

  Widget _scene(double t) {
    final slide = Curves.easeOutBack.transform((t * 2).clamp(0.0, 1.0));
    final isBusy = widget.steps != null;
    Widget pill(String text, IconData icon) => Transform.translate(
          offset: Offset(0, -28 * (1 - slide)),
          child: Opacity(
            opacity: slide.clamp(0.0, 1.0),
            child: Container(
              padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 8),
              decoration: BoxDecoration(
                color: const Color(0xFF1E1E1E),
                borderRadius: BorderRadius.circular(22),
                border: Border.all(color: Colors.white24),
              ),
              child: Row(mainAxisSize: MainAxisSize.min, children: [
                if (!isBusy)
                  Image.asset('assets/images/wowzee_launcher_icon.png',
                      width: 20, height: 20)
                else
                  const Icon(Icons.download_outlined,
                      color: WowzeeServiceHelpCard.accent, size: 18),
                const SizedBox(width: 8),
                Text(text,
                    style: const TextStyle(
                        color: Colors.white, fontSize: 12)),
                const SizedBox(width: 6),
                Icon(icon, color: Colors.white70, size: 16),
              ]),
            ),
          ),
        );

    if (isBusy) {
      return Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          pill('Downloading', Icons.hourglass_top),
          const SizedBox(height: 10),
          Opacity(
            opacity: slide.clamp(0.0, 1.0),
            child: const Icon(Icons.block,
                color: WowzeeServiceHelpCard.accent, size: 28),
          ),
        ],
      );
    }

    // Default: Wowzee notification pill animation
    Widget scene;
    if (_step == 0) {
      scene = Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          pill('Wowzee is running', Icons.expand_more),
          const SizedBox(height: 8),
          Transform.translate(
            offset: Offset(0, 12 * (1 - slide)),
            child: Opacity(
              opacity: slide.clamp(0.0, 1.0),
              child: const Icon(Icons.touch_app_outlined,
                  color: WowzeeServiceHelpCard.muted, size: 28),
            ),
          ),
        ],
      );
    } else if (_step == 1) {
      scene = pill('Stop', Icons.stop_circle_outlined);
    } else {
      scene = pill('Wowzee', Icons.play_arrow);
    }
    return scene;
  }

  @override
  Widget build(BuildContext context) {
    final headline = widget.headline ??
        '“${widget.title}” won’t restart';
    final steps = _steps;
    final stepSafe = _step.clamp(0, steps.length - 1);

    return Container(
      height: widget.height,
      width: double.infinity,
      padding: const EdgeInsets.fromLTRB(14, 10, 8, 12),
      decoration: BoxDecoration(
        color: WowzeeServiceHelpCard.bg,
        borderRadius: BorderRadius.circular(18),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Row(
            children: [
              Expanded(
                child: Text(
                  headline,
                  maxLines: 2,
                  overflow: TextOverflow.ellipsis,
                  style: const TextStyle(
                    color: WowzeeServiceHelpCard.ink,
                    fontSize: 14,
                    fontWeight: FontWeight.w700,
                  ),
                ),
              ),
              // Standard: X always top-right when dismissible.
              if (widget.onDismiss != null)
                IconButton(
                  visualDensity: VisualDensity.compact,
                  padding: EdgeInsets.zero,
                  constraints:
                      const BoxConstraints(minWidth: 36, minHeight: 36),
                  tooltip: 'Close',
                  icon: const Icon(Icons.close,
                      color: WowzeeServiceHelpCard.muted, size: 20),
                  onPressed: widget.onDismiss,
                ),
            ],
          ),
          if (widget.headline != null) ...[
            const SizedBox(height: 2),
            Text(
              '“${widget.title}”',
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: const TextStyle(
                color: WowzeeServiceHelpCard.muted,
                fontSize: 12,
                fontWeight: FontWeight.w500,
              ),
            ),
          ],
          Expanded(
            child: Center(
              child: AnimatedBuilder(
                animation: _beat,
                builder: (_, __) => _scene(_beat.value),
              ),
            ),
          ),
          AnimatedSwitcher(
            duration: const Duration(milliseconds: 250),
            child: Text(
              '${stepSafe + 1}/${steps.length} · ${steps[stepSafe]}',
              key: ValueKey(stepSafe),
              textAlign: TextAlign.center,
              style: const TextStyle(
                color: WowzeeServiceHelpCard.ink,
                fontSize: 13,
                fontWeight: FontWeight.w600,
              ),
            ),
          ),
          const SizedBox(height: 6),
          Row(
            mainAxisAlignment: MainAxisAlignment.center,
            children: [
              for (var i = 0; i < steps.length; i++)
                AnimatedContainer(
                  duration: const Duration(milliseconds: 250),
                  margin: const EdgeInsets.symmetric(horizontal: 3),
                  width: i == stepSafe ? 16 : 6,
                  height: 6,
                  decoration: BoxDecoration(
                    color: i == stepSafe
                        ? WowzeeServiceHelpCard.accent
                        : WowzeeServiceHelpCard.muted.withOpacity(0.35),
                    borderRadius: BorderRadius.circular(3),
                  ),
                ),
            ],
          ),
        ],
      ),
    );
  }
}

/// App-wide payload so services (no BuildContext) can raise txn-surface help.
class TxnSurfaceHelpNotice {
  TxnSurfaceHelpNotice._();

  static final ValueNotifier<TxnBusyPayload?> downloadBusy =
      ValueNotifier<TxnBusyPayload?>(null);

  static void showDownloadBusy(String busyTitle, {String? detail}) {
    downloadBusy.value = TxnBusyPayload(busyTitle, detail);
  }

  static void clearDownloadBusy() {
    downloadBusy.value = null;
  }
}

class TxnBusyPayload {
  const TxnBusyPayload(this.title, this.detail);
  final String title;
  final String? detail;
}
