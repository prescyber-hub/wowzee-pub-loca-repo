import 'package:flutter/material.dart';
import 'package:google_fonts/google_fonts.dart';

/// Wallet Status Card — Regular (Wallet) and Streaming share the same frame.
///
/// Reference height ~160 (see historical wallet card): top row holds mode /
/// Active|Inactive (top-right); center is balance or streaming slots; footer
/// is device id when shown.
class WalletStatusCard extends StatefulWidget {
  final double balance;
  final String deviceId;
  final String walletStatus; // 'active' or 'inactive' (either service)
  /// Auth / health / wallet balances (chainz3 REST) active → green dot on Active.
  final bool authActive;
  final bool chainActive;

  /// Catalogues / transactions access (chainz3 REST) active → yellow dot on Active.
  final bool storeActive;
  final bool isTweaked;
  final double availableHeight;
  final bool isOffline;

  /// Streaming page: "X Downloading" / "Y Completed".
  final Widget? leftSlotOverride;
  final Widget? rightSlotOverride;

  /// When false, hide the large balance (Page3 app bar already shows it).
  final bool showBalance;

  const WalletStatusCard({
    super.key,
    required this.balance,
    required this.deviceId,
    required this.walletStatus,
    this.authActive = false,
    this.chainActive = false,
    this.storeActive = false,
    this.isTweaked = false,
    this.availableHeight = 160,
    this.isOffline = false,
    this.leftSlotOverride,
    this.rightSlotOverride,
    this.showBalance = true,
  });

  @override
  State<WalletStatusCard> createState() => _WalletStatusCardState();
}

class _WalletStatusCardState extends State<WalletStatusCard>
    with TickerProviderStateMixin {
  late AnimationController _statusAnimationController;
  late AnimationController _iconAnimationController;
  late Animation<double> _statusOpacityAnimation;
  late Animation<double> _iconScaleAnimation;

  final Color primaryOrange = const Color(0xFFEC5D10);

  bool get _hasSlotOverrides =>
      widget.leftSlotOverride != null || widget.rightSlotOverride != null;

  @override
  void initState() {
    super.initState();
    _statusAnimationController = AnimationController(
      duration: const Duration(milliseconds: 600),
      vsync: this,
    );
    _iconAnimationController = AnimationController(
      duration: const Duration(milliseconds: 400),
      vsync: this,
    );
    _statusOpacityAnimation = Tween<double>(begin: 0.0, end: 1.0).animate(
      CurvedAnimation(
        parent: _statusAnimationController,
        curve: Curves.easeInOut,
      ),
    );
    _iconScaleAnimation = Tween<double>(begin: 0.8, end: 1.0).animate(
      CurvedAnimation(
        parent: _iconAnimationController,
        curve: Curves.elasticOut,
      ),
    );
    _statusAnimationController.forward();
    _iconAnimationController.forward();
  }

  @override
  void didUpdateWidget(WalletStatusCard oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.walletStatus != widget.walletStatus) {
      _statusAnimationController
        ..reset()
        ..forward();
      _iconAnimationController
        ..reset()
        ..forward();
    }
  }

  @override
  void dispose() {
    _statusAnimationController.dispose();
    _iconAnimationController.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final totalHeight = widget.availableHeight;

    return AnimatedBuilder(
      animation: Listenable.merge([
        _statusAnimationController,
        _iconAnimationController,
      ]),
      builder: (context, child) {
        return Container(
          margin: const EdgeInsets.symmetric(horizontal: 16.0),
          height: totalHeight,
          decoration: BoxDecoration(
            color: primaryOrange,
            borderRadius: BorderRadius.circular(16.0),
            boxShadow: [
              BoxShadow(
                color: primaryOrange.withOpacity(0.3),
                blurRadius: 8.0,
                offset: const Offset(0, 4),
              ),
            ],
          ),
          child: Padding(
            padding: const EdgeInsets.fromLTRB(14, 12, 14, 10),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                // Top row: mode left · Active/Inactive top-right (original)
                Row(
                  children: [
                    Text(
                      widget.isTweaked ? 'Tw' : 'Re',
                      style: GoogleFonts.poppins(
                        color: Colors.white.withOpacity(0.95),
                        fontWeight: FontWeight.w600,
                        fontSize: 13,
                      ),
                    ),
                    const Spacer(),
                    _buildStatusTopRight(),
                  ],
                ),
                Expanded(
                  child: _hasSlotOverrides
                      ? _buildStreamingBody()
                      : _buildRegularBody(),
                ),
                // Device id footer removed — alphanumeric wallet UUID no longer shown on cards.
                const SizedBox.shrink(),
              ],
            ),
          ),
        );
      },
    );
  }

  Widget _buildStatusTopRight() {
    final active = widget.authActive && widget.storeActive;
    final labelColor = active ? const Color(0xFF4ADE80) : Colors.white70;
    return Opacity(
      opacity: _statusOpacityAnimation.value,
      child: ScaleTransition(
        scale: _iconScaleAnimation,
        child: Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            Text(
              active ? 'Active' : 'Inactive',
              style: GoogleFonts.poppins(
                color: labelColor,
                fontWeight: FontWeight.bold,
                fontSize: 13,
              ),
            ),
            const SizedBox(width: 6),
            // Green = auth/health/wallet balances active (chainz3 REST)
            Tooltip(
              message: widget.authActive
                  ? 'Auth / health / wallet balances up'
                  : 'Auth / health / wallet balances down',
              child: Container(
                width: 8,
                height: 8,
                decoration: BoxDecoration(
                  color: widget.authActive
                      ? const Color(0xFF4ADE80)
                      : const Color(0xFFCF222E),
                  shape: BoxShape.circle,
                ),
              ),
            ),
            const SizedBox(width: 4),
            // Yellow = catalogues / transactions access active (chainz3 REST)
            Tooltip(
              message: widget.storeActive
                  ? 'Catalogues / transactions reachable'
                  : 'Catalogues / transactions unreachable',
              child: Container(
                width: 8,
                height: 8,
                decoration: BoxDecoration(
                  color: widget.storeActive
                      ? const Color(
                          0xFFFBBF24,
                        ) // yellow = catalogues/transactions up
                      : const Color(
                          0xFF9CA3AF,
                        ), // gray = catalogues/transactions down
                  shape: BoxShape.circle,
                ),
              ),
            ),
          ],
        ),
      ),
    );
  }

  Widget _buildRegularBody() {
    if (!widget.showBalance) {
      return const SizedBox.shrink();
    }
    return Center(
      child: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          Text(
            '${widget.balance.toStringAsFixed(widget.balance == widget.balance.roundToDouble() ? 0 : 1)} ST',
            style: GoogleFonts.poppins(
              color: Colors.white,
              fontWeight: FontWeight.w700,
              fontSize: 28,
              height: 1.1,
            ),
          ),
          Text(
            'Balance',
            style: GoogleFonts.poppins(
              color: Colors.white.withOpacity(0.8),
              fontSize: 12,
            ),
          ),
        ],
      ),
    );
  }

  Widget _buildStreamingBody() {
    return Row(
      children: [
        Expanded(child: widget.leftSlotOverride ?? const SizedBox.shrink()),
        if (widget.showBalance)
          Expanded(
            child: Center(
              child: Column(
                mainAxisSize: MainAxisSize.min,
                children: [
                  Text(
                    '${widget.balance.toStringAsFixed(widget.balance == widget.balance.roundToDouble() ? 0 : 1)} ST',
                    style: GoogleFonts.poppins(
                      color: Colors.white,
                      fontWeight: FontWeight.w700,
                      fontSize: 26,
                      height: 1.1,
                    ),
                  ),
                  Text(
                    'Balance',
                    style: GoogleFonts.poppins(
                      color: Colors.white.withOpacity(0.8),
                      fontSize: 11,
                    ),
                  ),
                ],
              ),
            ),
          )
        else
          const Spacer(),
        Expanded(child: widget.rightSlotOverride ?? const SizedBox.shrink()),
      ],
    );
  }
}
