import 'services/chain_client.dart';
import 'dart:io';
import 'dart:async';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:path_provider/path_provider.dart';
import 'package:share_plus/share_plus.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:http/http.dart' as http;
import 'package:geolocator/geolocator.dart';
import 'package:cached_network_image/cached_network_image.dart';
import 'config/app_config.dart';
import 'activation_manager.dart';
import 'dart:convert';
import 'store.dart';
import 'services/mining_rate_service.dart';
import 'services/session_manager.dart';
import 'package:loca_v6/vote_button.dart';
import 'wallet.dart';
import 'package:loca_v6/page3.dart';
// import 'page8.dart'; // Deleted - zap/delivery pages removed
import 'share_handler.dart';
import 'qr_scanner_page.dart';
import 'package:permission_handler/permission_handler.dart';

import 'package:path/path.dart' as p;
import 'services/device_registration_service.dart';
import 'services/device_registration_monitor.dart';
import 'services/connection_service.dart';
import 'services/auth_service.dart';
import 'package:device_info_plus/device_info_plus.dart';
import 'package:open_file/open_file.dart';
import 'page1_l3.dart';
import 'theme/app_text_styles.dart';
import 'micro-server.dart';
import 'widgets/micro_server_status.dart';

/// Entertainment-only delivery — **re-enabled 2026-10-19, currently `true`.**
///
/// When true, Layer-1 shows only Entertainment (no Public callback/physical
/// carousel). Flip to `false` to restore the full delivery listing.
const bool kEntertainmentOnly = true;

/// The one category the entertainment-only build starts (and stays) on.
const String kEntertainmentCategory = 'entertainment';

/// Categories hidden while [kEntertainmentOnly] is on. Named so the eventual
/// revert is a list change, not a hunt through conditionals.
///
/// Public is back: callback and physical delivery are the porter market and
/// have to be visible for anyone to request one. Private stays out of this
/// list because it is no longer hidden by a flag at all — it is gated on the
/// admin's `private_ok` flag for the device, which is the only way in now that
/// the device-to-device activation card is gone.
const List<String> kHiddenDeliveryCategories = <String>['private'];

class PlaceholderPage extends StatelessWidget {
  const PlaceholderPage({super.key});

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      appBar: AppBar(title: const Text('Placeholder Page')),
      body: const Center(child: Text('This is a placeholder for Page3.')),
    );
  }
}

// Layer 2 Page - Service Type Selection (Same interface as Layer 1)
class Layer2Page extends StatefulWidget {
  final String category;
  final String title;
  final List<String> services;
  final String currentSessionState; // 'Ac', 'Ex', or 'pending'

  const Layer2Page({
    super.key,
    required this.category,
    required this.title,
    required this.services,
    this.currentSessionState = 'pending',
  });

  @override
  State<Layer2Page> createState() => _Layer2PageState();
}

class _Layer2PageState extends State<Layer2Page> {
  int _currentIndex = 0;
  bool _isLocationLoading = false;
  String? _locationDisplayText;

  // Entertainment cover images fetched from backend
  final Map<String, String?> _coverUrls = {};
  final Set<String> _coverRequestsInFlight = {};

  @override
  void initState() {
    super.initState();
    _loadCurrentLocation();
    _fetchCurrentCover();
  }

  void _fetchCurrentCover() {
    if (widget.category == 'entertainment') {
      final services = widget.services.where(
        (service) =>
            service.toLowerCase().contains('movies') ||
            service.toLowerCase().contains('tv'),
      );
      for (final service in services) {
        _fetchLatestCover(service);
      }
    }
  }

  Map<String, dynamic>? _latestCategoryItem(List<Map<String, dynamic>> items) {
    DateTime? recency(Map<String, dynamic> item) {
      for (final key in const [
        'updated_at',
        'updatedAt',
        'produced_at',
        'producedAt',
        'created_at',
        'createdAt',
      ]) {
        final value = item[key];
        if (value == null) continue;
        final parsed = DateTime.tryParse(value.toString());
        if (parsed != null) return parsed;
      }
      return null;
    }

    int numericId(Map<String, dynamic> item) {
      return int.tryParse(item['id']?.toString() ?? '') ?? 0;
    }

    if (items.isEmpty) return null;
    final sorted = List<Map<String, dynamic>>.of(items);
    sorted.sort((a, b) {
      final aTime = recency(a);
      final bTime = recency(b);
      if (aTime == null && bTime == null) {
        return numericId(b).compareTo(numericId(a));
      }
      if (aTime == null) return 1;
      if (bTime == null) return -1;
      final byTime = bTime.compareTo(aTime);
      if (byTime != 0) return byTime;
      return numericId(b).compareTo(numericId(a));
    });
    return sorted.first;
  }

  Future<void> _fetchLatestCover(String serviceType) async {
    if (_coverUrls.containsKey(serviceType) &&
        _coverUrls[serviceType] != null) {
      return;
    }
    if (_coverRequestsInFlight.contains(serviceType)) return;

    String categoryFilter;
    if (serviceType.toLowerCase().contains('movies')) {
      categoryFilter = 'ent.movies';
    } else if (serviceType.toLowerCase().contains('tv')) {
      categoryFilter = 'ent.tv_shows';
    } else {
      return;
    }

    _coverRequestsInFlight.add(serviceType);
    try {
      final uri = Uri.parse(
        '${AppConfig.baseUrl}/items?category=$categoryFilter&page=0&limit=1',
      );
      final response = await http
          .get(uri, headers: AppConfig.defaultHeaders)
          .timeout(const Duration(seconds: 10));
      if (response.statusCode == 200) {
        final decoded = jsonDecode(response.body);
        if (decoded is List && decoded.isNotEmpty) {
          final first = Map<String, dynamic>.from(decoded.first as Map);
          final imageUrl = AppConfig.normalizeImageUrl(
            first['image_url']?.toString() ?? first['image']?.toString(),
          );
          if (imageUrl != null && imageUrl.isNotEmpty && mounted) {
            setState(() => _coverUrls[serviceType] = imageUrl);
          }
        }
      }
    } catch (e) {
      debugPrint('[L2] Error fetching cover for $serviceType: $e');
    } finally {
      _coverRequestsInFlight.remove(serviceType);
    }
  }

  Widget _buildCoverImage(String currentService, Color orange) {
    // Private Delivery - Haze image
    if (widget.category == 'private') {
      return ClipRRect(
        borderRadius: BorderRadius.circular(12.0),
        child: Image.asset(
          'assets/images/haze_01.jpeg',
          fit: BoxFit.cover,
          errorBuilder: (context, error, stackTrace) {
            return Container(
              color: Colors.grey.shade200,
              child: const Icon(Icons.image_not_supported, color: Colors.grey),
            );
          },
        ),
      );
    }

    // Public Delivery - callback / physical cover images
    if (widget.category == 'public') {
      final serviceLower = currentService.toLowerCase();
      String assetPath;
      if (serviceLower.contains('callback')) {
        assetPath = 'assets/images/call_back_2026.jpeg';
      } else if (serviceLower.contains('physical')) {
        assetPath = 'assets/images/physical_delivery_2026.jpeg';
      } else {
        return Center(
          child: Text(
            currentService,
            style: Theme.of(context).textTheme.headlineSmall?.copyWith(
              color: orange,
              fontWeight: FontWeight.bold,
            ),
            textAlign: TextAlign.center,
          ),
        );
      }
      return ClipRRect(
        borderRadius: BorderRadius.circular(12.0),
        child: Image.asset(
          assetPath,
          fit: BoxFit.cover,
          errorBuilder: (context, error, stackTrace) {
            return Container(
              color: Colors.grey.shade200,
              child: const Icon(Icons.image_not_supported, color: Colors.grey),
            );
          },
        ),
      );
    }

    // Entertainment Delivery - vertical rectangle (2:3) to match uploaded portrait images
    if (widget.category == 'entertainment') {
      final coverUrl = _coverUrls[currentService];
      if (coverUrl != null) {
        return ClipRRect(
          borderRadius: BorderRadius.circular(12.0),
          child: CachedNetworkImage(
            imageUrl: coverUrl,
            fit: BoxFit.cover,
            placeholder: (context, url) => Container(
              color: Colors.grey.shade100,
              child: const Center(
                child: CircularProgressIndicator(strokeWidth: 2),
              ),
            ),
            errorWidget: (context, url, error) => Center(
              child: Text(
                currentService,
                style: Theme.of(context).textTheme.headlineSmall?.copyWith(
                  color: orange,
                  fontWeight: FontWeight.bold,
                ),
                textAlign: TextAlign.center,
              ),
            ),
            memCacheWidth: 400,
            memCacheHeight: 600,
          ),
        );
      }
    }

    // Fallback: show service name text
    return Center(
      child: Text(
        currentService,
        style: Theme.of(context).textTheme.headlineSmall?.copyWith(
          color: orange,
          fontWeight: FontWeight.bold,
        ),
        textAlign: TextAlign.center,
      ),
    );
  }

  void _nextService() {
    setState(() {
      _currentIndex = (_currentIndex + 1) % widget.services.length;
    });
    _fetchCurrentCover();
  }

  void _handleServiceSelect(int index) {
    final selectedService = widget.services[index];
    // Navigate to Layer 3 - Items listing
    Navigator.push(
      context,
      MaterialPageRoute(
        builder: (context) => Layer3Page(
          category: widget.category,
          title: '$selectedService',
          serviceType: selectedService,
        ),
      ),
    );
  }

  Future<void> _loadCurrentLocation() async {
    try {
      final activationManager = ActivationManager();
      final storedLocation = activationManager.getLocation('Delivery');

      if (storedLocation != null &&
          storedLocation['lat'] != null &&
          storedLocation['lon'] != null) {
        final lat = storedLocation['lat'] as double;
        final lon = storedLocation['lon'] as double;
        setState(() {
          _locationDisplayText =
              'Lat: ${lat.toStringAsFixed(6)}, Lon: ${lon.toStringAsFixed(6)}';
        });
        debugPrint('📍 Loaded current location: $lat, $lon');
      } else {
        setState(() {
          _locationDisplayText = null;
        });
        debugPrint('📍 No location set');
      }
    } catch (e) {
      debugPrint('📍 Error loading current location: $e');
      setState(() {
        _locationDisplayText = null;
      });
    }
  }

  // MVP: 3-press Display Bot logic for sender side (entertainment)
  int _displayPressCount = 0;

  @override
  Widget build(BuildContext context) {
    final currentService = widget.services[_currentIndex];
    const orange = Color(0xFFEC5D10);

    return Scaffold(
      // Remove app bar - replaced with top button group
      body: SafeArea(
        child: LayoutBuilder(
          builder: (context, constraints) {
            final screenWidth = constraints.maxWidth;
            final dynamicPadding = screenWidth * 0.04;
            final imageSize = screenWidth * 0.8;

            // Check if location is set up for delivery categories
            bool _hasValidLocation() {
              final activationManager = ActivationManager();
              final storedLocation = activationManager.getLocation('Delivery');
              return storedLocation != null &&
                  storedLocation['lat'] != null &&
                  storedLocation['lon'] != null &&
                  storedLocation['lat'] != 0.0 &&
                  storedLocation['lon'] != 0.0;
            }

            // Build top button group - STREAMLINED (consistent 2-button layout for all categories)
            // Location is now optional/non-blocking (no more "refuses selection" or 3-button flicker)
            Widget buildTopButtonGroup() {
              final actionLabel = widget.category == 'entertainment'
                  ? 'Display'
                  : (widget.category == 'public' ? 'Share' : 'Chain');

              return Row(
                children: [
                  Expanded(
                    flex: 1, // 20% - back
                    child: ElevatedButton(
                      onPressed: () => Navigator.of(context).pop(),
                      style: ElevatedButton.styleFrom(
                        backgroundColor: Colors.transparent,
                        foregroundColor: Colors.white,
                        padding: const EdgeInsets.symmetric(vertical: 18.0),
                        shadowColor: Colors.transparent,
                        elevation: 0,
                      ),
                      child: const Icon(Icons.arrow_back, color: Colors.white),
                    ),
                  ),
                  Container(
                    width: 3.0,
                    height: 65.0,
                    color: Colors.white.withOpacity(0.9),
                    margin: const EdgeInsets.symmetric(horizontal: 2.0),
                  ),
                  Expanded(
                    flex: 4, // 80% - main action (Select/Chain/Display/Share)
                    child: ElevatedButton(
                      onPressed: () {
                        if (widget.category == 'entertainment') {
                          // Hand off to the wallet's Streaming page (page 2)
                          // and let its stateful button carry the stage --
                          // Scan / Install app / Launch app -- rather than
                          // duplicating that action here.
                          Navigator.push(
                            context,
                            MaterialPageRoute(
                              builder: (context) => const Page3(initialPage: 1),
                            ),
                          );
                        } else if (widget.category == 'public') {
                          Navigator.push(
                            context,
                            MaterialPageRoute(
                              builder: (context) => const ShareHandler(),
                            ),
                          );
                        } else {
                          // private/default - Chain. SessionPage is retired;
                          // this now advances the same way the Select button
                          // above does -- straight into Layer3Page for the
                          // currently shown service, no separate activation
                          // step in between. _handleServiceSelect's push is
                          // synchronous to call (Navigator.push isn't
                          // awaited), so the old _isChainNavigating debounce
                          // -- built for a since-removed async .then()
                          // callback -- no longer has anything to guard.
                          _handleServiceSelect(_currentIndex);
                        }
                      },
                      style: ElevatedButton.styleFrom(
                        backgroundColor: Colors.transparent,
                        foregroundColor: Colors.white,
                        padding: const EdgeInsets.symmetric(vertical: 22.5),
                        shadowColor: Colors.transparent,
                        elevation: 0,
                      ),
                      child: Text(
                        actionLabel,
                        style: AppTextStyles.buttonPrimary,
                      ),
                    ),
                  ),
                ],
              );
            }

            return Column(
              children: [
                // Top button group replacing app bar
                Container(
                  margin: EdgeInsets.symmetric(
                    horizontal: dynamicPadding,
                    vertical: 8,
                  ),
                  decoration: BoxDecoration(
                    border: Border.all(
                      color: orange.withOpacity(0.3),
                      width: 1.5,
                    ),
                    borderRadius: BorderRadius.circular(12.0),
                  ),
                  child: Container(
                    decoration: BoxDecoration(
                      color: orange,
                      borderRadius: BorderRadius.circular(10.5),
                    ),
                    child: buildTopButtonGroup(),
                  ),
                ),

                // Location text bar removed — only the glow indicator icon in header remains
                // Main content area
                Expanded(
                  child: Column(
                    mainAxisAlignment: MainAxisAlignment.spaceEvenly,
                    children: [
                      const SizedBox.shrink(), // Same as Layer 1 - moved up 25%
                      // Service Title Display with location indicator (same as Layer 1)
                      Flexible(
                        child: Padding(
                          padding: EdgeInsets.symmetric(
                            horizontal: dynamicPadding,
                            vertical: 4,
                          ),
                          child: Row(
                            mainAxisAlignment: MainAxisAlignment.spaceBetween,
                            crossAxisAlignment: CrossAxisAlignment.center,
                            children: [
                              // Left side: Service name + labels
                              Flexible(
                                child: Column(
                                  mainAxisSize: MainAxisSize.min,
                                  crossAxisAlignment: CrossAxisAlignment.start,
                                  children: [
                                    FittedBox(
                                      fit: BoxFit.scaleDown,
                                      child: Text(
                                        currentService,
                                        style: Theme.of(
                                          context,
                                        ).textTheme.headlineMedium,
                                      ),
                                    ),
                                    const SizedBox(height: 4),
                                    FittedBox(
                                      fit: BoxFit.scaleDown,
                                      child: Text(
                                        // Titles persist; subtitles are the
                                        // per-service quoted labels.
                                        switch (currentService) {
                                          'Callback Services' =>
                                            'schedule and monitor with voice',
                                          'Physical Services' =>
                                            'schedule and monitor with pings',
                                          'Movies' ||
                                          'TV Shows' => 'rent and stream',
                                          _ =>
                                            currentService, // private 'Haze' keeps its name
                                        },
                                        style: Theme.of(context)
                                            .textTheme
                                            .bodyMedium
                                            ?.copyWith(color: Colors.black54),
                                      ),
                                    ),
                                  ],
                                ),
                              ),
                              // Right side: Location sensor indicator (glows when set)
                              if (widget.category == 'private' ||
                                  widget.category == 'public')
                                AnimatedContainer(
                                  duration: const Duration(milliseconds: 300),
                                  width: 36,
                                  height: 36,
                                  decoration: BoxDecoration(
                                    shape: BoxShape.circle,
                                    color: _locationDisplayText != null
                                        ? orange.withOpacity(0.15)
                                        : Colors.grey.shade100,
                                    border: Border.all(
                                      color: _locationDisplayText != null
                                          ? orange
                                          : Colors.grey.shade300,
                                      width: 2,
                                    ),
                                    boxShadow: _locationDisplayText != null
                                        ? [
                                            BoxShadow(
                                              color: orange.withOpacity(0.4),
                                              blurRadius: 8,
                                              spreadRadius: 1,
                                            ),
                                          ]
                                        : [],
                                  ),
                                  child: Icon(
                                    Icons.my_location,
                                    color: _locationDisplayText != null
                                        ? orange
                                        : Colors.grey.shade400,
                                    size: 18,
                                  ),
                                ),
                            ],
                          ),
                        ),
                      ),

                      // Service Display Area - shows product image for private (Haze) or text for others
                      Expanded(
                        flex: 4,
                        child: SingleChildScrollView(
                          child: Column(
                            mainAxisAlignment: MainAxisAlignment.center,
                            children: [
                              Padding(
                                padding: EdgeInsets.symmetric(
                                  horizontal: dynamicPadding,
                                ),
                                child: SizedBox(
                                  // Square image holder matching the current
                                  // content width (poster 2/3 ratio removed).
                                  width: imageSize,
                                  child: AspectRatio(
                                    aspectRatio: 1,
                                    child: Container(
                                      decoration: BoxDecoration(
                                        color: Colors.white,
                                        borderRadius: BorderRadius.circular(
                                          20.0,
                                        ),
                                        border: Border.all(
                                          color: orange,
                                          width: 9.0,
                                        ),
                                        boxShadow: const [
                                          BoxShadow(
                                            blurRadius: 14,
                                            spreadRadius: 1,
                                            offset: Offset(0, 8),
                                            color: Color(0x22000000),
                                          ),
                                        ],
                                      ),
                                      child: _buildCoverImage(
                                        currentService,
                                        orange,
                                      ),
                                    ),
                                  ),
                                ),
                              ),
                              const SizedBox(height: 20),
                            ],
                          ),
                        ),
                      ),

                      // Bottom CTA - Exact same wallet page process button design as Layer 1
                      Flexible(
                        flex: 1,
                        child: Padding(
                          padding: EdgeInsets.symmetric(
                            horizontal: dynamicPadding,
                            vertical: 8,
                          ),
                          child: Container(
                            decoration: BoxDecoration(
                              border: Border.all(
                                color: orange.withOpacity(0.3),
                                width: 1.5,
                              ),
                              borderRadius: BorderRadius.circular(12.0),
                            ),
                            child: Container(
                              decoration: BoxDecoration(
                                color: orange,
                                borderRadius: BorderRadius.circular(
                                  10.5,
                                ), // Match parent border radius minus border width
                              ),
                              child: Row(
                                children: [
                                  if (widget.services.length > 1) ...[
                                    Expanded(
                                      flex: 1,
                                      child: ElevatedButton(
                                        onPressed: _nextService,
                                        style: ElevatedButton.styleFrom(
                                          backgroundColor: Colors.transparent,
                                          foregroundColor: Colors.white,
                                          padding: const EdgeInsets.symmetric(
                                            vertical: 18.0,
                                          ),
                                          shadowColor: Colors.transparent,
                                          elevation: 0,
                                        ),
                                        child: const Icon(
                                          Icons.arrow_forward,
                                          color: Colors.white,
                                        ),
                                      ),
                                    ),
                                    Container(
                                      width: 3.0,
                                      height: 65.0,
                                      color: Colors.white.withOpacity(0.9),
                                      margin: const EdgeInsets.symmetric(
                                        horizontal: 2.0,
                                      ),
                                    ),
                                    const SizedBox(width: 4.0),
                                  ],
                                  Expanded(
                                    flex: widget.services.length > 1 ? 4 : 1,
                                    child: ElevatedButton(
                                      onPressed: () =>
                                          _handleServiceSelect(_currentIndex),
                                      style: ElevatedButton.styleFrom(
                                        backgroundColor: Colors.transparent,
                                        foregroundColor: Colors.white,
                                        padding: const EdgeInsets.symmetric(
                                          vertical: 22.5,
                                        ),
                                        shadowColor: Colors.transparent,
                                        elevation: 0,
                                      ),
                                      child: Text(
                                        'Select',
                                        style: AppTextStyles.buttonPrimary,
                                      ),
                                    ),
                                  ),
                                ],
                              ),
                            ),
                          ),
                        ),
                      ),
                    ],
                  ),
                ),
              ],
            );
          },
        ),
      ),
    );
  }
}

class Page1 extends StatefulWidget {
  const Page1({super.key});

  @override
  State<Page1> createState() => _Page1State();
}

enum UserVote { none, up, down }

class _VoteState {
  int up;
  int down;
  UserVote vote;
  _VoteState({required this.up, required this.down, this.vote = UserVote.none});
}

class _Page1State extends State<Page1> with WidgetsBindingObserver {
  bool accountTweaked = false;
  bool appUpdateAvailable = false;
  String? updateLink;
  bool _isDownloading = false;
  double _downloadProgress = 0.0;
  String? _downloadedFilePath;
  bool _updateDialogShown = false;
  late Timer _pollTimer;
  final ConnectionService _connectionService = ConnectionService();

  // Indicators — purely chainz3 REST (no idrive/supabase/storj):
  //   green  = auth/health/wallet balances reachable
  //   yellow = catalogues/transactions access reachable
  bool _indicatorGreen = false;
  bool _indicatorYellow = false;

  // Layer 1: Delivery Categories (Immediate Prototype)
  static const List<Map<String, dynamic>> _deliveryCategories = [
    // Private Delivery - X-products (Blue)
    {
      'title': 'Delivery',
      'subtitle': 'Private',
      'date': 'Premium',
      'image': 'assets/images/del-x2.jpg',
      'price': '108 st',
      'description': 'Private X-products delivery service',
      'category': 'private',
      'layer': 1,
      'subcategories': ['x-products'],
    },
    // Public Delivery - Callback & Physical
    {
      'title': 'Delivery',
      'subtitle': 'Public',
      'date': 'Real-time',
      'image': 'assets/images/wowzee_cover_square.png',
      'price': 'Variable',
      'description':
          'Public delivery services with multiple callback and physical options',
      'category': 'public',
      'layer': 1,
      'subcategories': ['callback', 'physical'],
    },
    // Entertainment Delivery - Movies & TV-Shows
    {
      'title': 'Delivery',
      'subtitle': 'Entertainment',
      'date': 'Media',
      'image': 'assets/images/movie.jpeg',
      'price': 'Variable',
      'description': 'Entertainment content delivery',
      'category': 'entertainment',
      'layer': 1,
      'subcategories': ['movies', 'tv-shows'],
    },
  ];

  // The "Network / Activate" card is gone. Private delivery used to be opened
  // device-to-device between installed APKs, and that whole flow — the card,
  // the QR artifacts behind it, the chaining — has been scrapped. Access is now
  // granted by the admin as a flag on the device, from the same screen that
  // grants the porter role.

  // Dynamic offers list — this is the Layer-1 carousel.
  //
  // Private (Haze) is hidden across the board for now, independent of
  // session/chained state -- previously it reappeared once chained; that branch
  // is removed so it stays hidden either way.
  //
  // With [kEntertainmentOnly] the carousel is filtered down to entertainment,
  // so the app opens on entertainment delivery; Public joins Private in
  // [kHiddenDeliveryCategories]. Both filters are `where` clauses over the
  // constant above, so nothing is deleted and reverting is one flag.
  List<Map<String, dynamic>> get offers {
    if (kEntertainmentOnly) {
      return _deliveryCategories
          .where((cat) => cat['category'] == kEntertainmentCategory)
          .toList();
    }
    // Private is withheld unless the admin has flagged this device. This is the
    // one gate point: swap the literal for the cached `private_ok` from
    // GET /api/device/<id>/flags and flagged devices see the Haze cover.
    const privateOk = false;
    return _deliveryCategories
        .where((cat) => cat['category'] != 'private' || privateOk)
        .toList();
  }

  // Start values for each offer (sampled)
  // Only delivery items can be voted on - session item and delivery items get votes
  late final List<_VoteState> _votes = List.generate(
    offers.length, // every card is a delivery category now
    (i) => _VoteState(up: 5, down: 3, vote: UserVote.none),
  );

  int _currentIndex = 0; // Initialize _currentIndex to 0

  // Session state tracking
  String _sessionState = 'pending'; // 'Ac', 'Ex', 'pending'
  bool _sessionStateLoaded = false;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    Wallet.instance.addListener(_onWalletUpdate);
    unawaited(Wallet.instance.refreshWallet());

    // Start connection monitoring
    _connectionService.startMonitoring();

    // Ensure device is registered on backend
    DeviceRegistrationService.ensureDeviceRegistered();

    _loadFlags();
    _pollTimer = Timer.periodic(const Duration(seconds: 5), (timer) {
      _loadFlags();
    });

    // Load initial session state
    _loadSessionState();
    Timer.periodic(const Duration(seconds: 3), (timer) {
      _loadSessionState();
    });

    // Wire up dual-rail chainz3 REST indicators on the landing page.
    if (mounted) unawaited(_refreshAuthIndicator());
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    Wallet.instance.removeListener(_onWalletUpdate);
    _pollTimer.cancel();
    _landIndicatorTimer?.cancel();
    _connectionService.stopMonitoring();
    super.dispose();
  }

  void _onWalletUpdate() {
    _loadFlags(); // Refresh flags if changed via payments
  }

  // ── Dual-rail chainz3 REST indicators (landing) ─────────────────────
  //   green  = auth/health/wallet balances reachable
  //   yellow = catalogues/transactions access reachable
  //   red/gray or any other combination = bad
  Future<void> _refreshAuthIndicator() async {
    try {
      await AuthService.instance.ensureUserId();
    } catch (_) {}
    final deviceId = AuthService.instance.currentUserId;
    Future<bool> respondsSuccessfully(String path) async {
      try {
        final response = await http
            .get(
              Uri.parse('${AppConfig.baseUrl}$path'),
              headers: AppConfig.defaultHeaders,
            )
            .timeout(const Duration(seconds: 4));
        return response.statusCode >= 200 && response.statusCode < 300;
      } catch (_) {
        return false;
      }
    }

    final green =
        deviceId.isNotEmpty &&
        await respondsSuccessfully('/health') &&
        await respondsSuccessfully('/api/flags/$deviceId') &&
        await respondsSuccessfully('/device/info/$deviceId');

    var catalogue = false;
    if (deviceId.isNotEmpty) {
      for (final path in <String>[
        '/items?category=ent.movies&page=0&limit=1',
        '/items?category=ent.tv_shows&page=0&limit=1',
        '/items?category=pr.physical_plus&page=0&limit=1',
      ]) {
        if (await respondsSuccessfully(path)) {
          catalogue = true;
          break;
        }
      }
    }
    final transactions =
        deviceId.isNotEmpty &&
        await respondsSuccessfully('/device/transactions/$deviceId');
    final yellow = catalogue && transactions;

    if (!mounted) return;
    setState(() {
      _indicatorGreen = green;
      _indicatorYellow = yellow;
    });
    debugPrint(
      '📶 landing indicators chainz3='
      '${green ? "green" : "red/gray"} store=${yellow ? "yellow" : "gray"} base=${AppConfig.baseUrl}',
    );
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state != AppLifecycleState.resumed) return;
    unawaited(MicroServerHealth.instance.ensure());
    unawaited(Wallet.instance.refreshWallet());
  }

  Future<void> _loadFlags() async {
    try {
      final prefs = await SharedPreferences.getInstance();
      final deviceId = prefs.getString("device_id");
      debugPrint('[_loadFlags] Starting load for deviceId: $deviceId');
      if (deviceId == null) {
        debugPrint('[_loadFlags] No device_id found, using local defaults');
        final localTweaked = prefs.getBool('account_tweaked') ?? false;
        final localUpdate = prefs.getBool('app_update_available') ?? false;
        if (mounted) {
          setState(() {
            accountTweaked = localTweaked;
            appUpdateAvailable = localUpdate;
          });
        }
        await _saveFlags();
        debugPrint(
          '[_loadFlags] Local defaults applied: tweaked=$localTweaked, update=$localUpdate',
        );
        return;
      }

      // Fetch from Chainz (backend/server.js) as source of truth
      final uri = Uri.parse('${AppConfig.baseUrl}/api/flags/$deviceId');
      debugPrint('[_loadFlags] Fetching from URI: $uri');
      final response = await http
          .get(uri, headers: {'Content-Type': 'application/json'})
          .timeout(const Duration(seconds: 10));

      debugPrint('[_loadFlags] HTTP response status: ${response.statusCode}');
      debugPrint('[_loadFlags] Response body: ${response.body}');

      if (response.statusCode == 200) {
        final data = jsonDecode(response.body);
        var fetchedTweaked = data['account_tweaked'] ?? false;
        var fetchedUpdate = data['app_update_available'] ?? false;
        var fetchedUpdateLink = data['update_link'] ?? '';
        final fetchedResetFlag = data['reset_flag'] ?? false;
        debugPrint(
          '[_loadFlags] Raw fetched from Chainz: tweaked=$fetchedTweaked, update=$fetchedUpdate, link=$fetchedUpdateLink, reset_flag=$fetchedResetFlag',
        );

        // Check for auto-reset if reset flag and perform true
        if (fetchedResetFlag) {
          debugPrint(
            '[_loadFlags] Reset flag detected! Initiating auto-reset for device: $deviceId',
          );
          await _performAutoReset(deviceId, prefs);
          // After reset, refetch flags to get updated state (reset_flag now false)
          final resetResponse = await http
              .get(uri, headers: {'Content-Type': 'application/json'})
              .timeout(const Duration(seconds: 10));
          if (resetResponse.statusCode == 200) {
            final resetData = jsonDecode(resetResponse.body);
            final updatedTweaked = resetData['account_tweaked'] ?? false;
            final updatedUpdate = resetData['app_update_available'] ?? false;
            final updatedUpdateLink = resetData['update_link'] ?? '';
            final updatedResetFlag = resetData['reset_flag'] ?? false;
            debugPrint(
              '[_loadFlags] Post-reset flags: tweaked=$updatedTweaked, update=$updatedUpdate, link=$updatedUpdateLink, reset_flag=$updatedResetFlag',
            );
            fetchedTweaked = updatedTweaked;
            fetchedUpdate = updatedUpdate;
            fetchedUpdateLink = updatedUpdateLink;
          } else {
            debugPrint(
              '[_loadFlags] Post-reset refetch failed, using previous data',
            );
          }
        }

        // Updates no longer come from chainz2's per-device flags (update_link
        // rows tied to this device id, APK served by chainz2, no integrity
        // check). AppUpdateService reads the public Supabase manifest
        // anonymously and the landing card offers it. Ignore what chainz2
        // says here so the old dialog never fires; account_tweaked and
        // reset_flag still come from this endpoint.
        fetchedUpdate = false;
        fetchedUpdateLink = '';

        final oldTweaked = accountTweaked;
        final oldUpdate = appUpdateAvailable;
        final oldUpdateLink = updateLink;
        debugPrint(
          '[_loadFlags] Old state: tweaked=$oldTweaked, update=$oldUpdate, link=$oldUpdateLink',
        );

        // Update local prefs and state
        await prefs.setBool('account_tweaked', fetchedTweaked);
        await prefs.setBool('app_update_available', fetchedUpdate);
        await prefs.setString('update_link', fetchedUpdateLink);

        if (mounted) {
          setState(() {
            accountTweaked = fetchedTweaked;
            appUpdateAvailable = fetchedUpdate;
            updateLink = fetchedUpdateLink.isNotEmpty
                ? fetchedUpdateLink
                : null;
          });
          debugPrint(
            '[_loadFlags] setState called with changes: tweaked=${fetchedTweaked != oldTweaked}, update=${fetchedUpdate != oldUpdate}',
          );

          // Show update dialog if new update available
          if (fetchedUpdate &&
              !oldUpdate &&
              updateLink != null &&
              !_updateDialogShown) {
            WidgetsBinding.instance.addPostFrameCallback((_) {
              _showUpdateDialog();
              _updateDialogShown = true;
            });
          }
        } else {
          debugPrint('[_loadFlags] Widget not mounted, skipping setState');
        }
        debugPrint(
          '[_loadFlags] Flags updated in UI: tweaked=$accountTweaked, update=$appUpdateAvailable',
        );
      } else {
        debugPrint(
          '[_loadFlags] Failed to fetch from Chainz: status=${response.statusCode}, body=${response.body}',
        );
        // Fallback to local
        final localTweaked = prefs.getBool('account_tweaked') ?? false;
        final localUpdate = prefs.getBool('app_update_available') ?? false;
        final localUpdateLink = prefs.getString('update_link') ?? '';
        if (mounted) {
          setState(() {
            accountTweaked = localTweaked;
            appUpdateAvailable = localUpdate;
            updateLink = localUpdateLink.isNotEmpty ? localUpdateLink : null;
          });
        }
        debugPrint(
          '[_loadFlags] Fallback to local: tweaked=$localTweaked, update=$localUpdate',
        );
      }
    } catch (e) {
      debugPrint('[_loadFlags] Exception: $e');
      // Fallback to local defaults
      final prefs = await SharedPreferences.getInstance();
      final localTweaked = prefs.getBool('account_tweaked') ?? false;
      final localUpdate = prefs.getBool('app_update_available') ?? false;
      final localUpdateLink = prefs.getString('update_link') ?? '';
      if (mounted) {
        setState(() {
          accountTweaked = localTweaked;
          appUpdateAvailable = localUpdate;
          updateLink = localUpdateLink.isNotEmpty ? localUpdateLink : null;
        });
      }
      debugPrint(
        '[_loadFlags] Fallback after exception: tweaked=$localTweaked, update=$localUpdate',
      );
    }
  }

  Future<void> _performAutoReset(
    String deviceId,
    SharedPreferences prefs,
  ) async {
    try {
      debugPrint('[_performAutoReset] Starting auto-reset for $deviceId');

      // Call backend to reset device (sets tokens=0, reset_flag=1, clears transactions)
      final resetUri = Uri.parse(
        '${AppConfig.baseUrl}/admin/reset-device/$deviceId',
      );
      debugPrint('[_performAutoReset] Calling backend reset: $resetUri');
      final resetResponse = await http.post(resetUri);
      if (resetResponse.statusCode == 200) {
        debugPrint('[_performAutoReset] Backend reset successful');
      } else {
        debugPrint(
          '[_performAutoReset] Backend reset failed: ${resetResponse.statusCode}',
        );
      }

      // Reset local DB - clear transactions and payments
      final db = await DatabaseProvider().database;
      final localDevice = await getDeviceByDeviceId(deviceId);
      if (localDevice != null) {
        await db.delete(
          'transactions',
          where: 'client_device_id = ?',
          whereArgs: [localDevice.id!],
        );
        await db.delete(
          'payment',
          where: 'client_device_id = ?',
          whereArgs: [localDevice.id!],
        );
        debugPrint(
          '[_performAutoReset] Cleared local transactions and payments for device ${localDevice.id}',
        );
      }
      await resetDevice(deviceId); // Keep local reset for consistency
      debugPrint('[_performAutoReset] Local DB reset completed');

      // Clear device-specific prefs
      await prefs.remove('account_tweaked');
      await prefs.remove('app_update_available');
      final stBalanceKey = 'st_balance_$deviceId';
      await prefs.remove(stBalanceKey);
      await prefs.setDouble(stBalanceKey, 0.0); // Force to 0 if needed
      debugPrint(
        '[_performAutoReset] Cleared prefs: account_tweaked, app_update_available, $stBalanceKey',
      );

      // Reset activation states
      ActivationManager().resetAll();
      debugPrint('[_performAutoReset] Activation states reset');

      // Refresh wallet and DB
      await Wallet.instance.refreshWallet();
      debugPrint('[_performAutoReset] Wallet refreshed');

      // Refetch from chainz source of truth
      await MiningRateService().refetchFromChainz(deviceId: deviceId);
      debugPrint('[_performAutoReset] Refetched from Chainz');

      // Reset flag is now handled by backend endpoint
      debugPrint('[_performAutoReset] Reset flag cleared by backend endpoint');

      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          const SnackBar(
            content: Text(
              'Auto-reset completed: Cache cleared, balance reset to 0.',
            ),
          ),
        );
      }
      debugPrint('[_performAutoReset] Auto-reset completed successfully');
    } catch (e) {
      debugPrint('[_performAutoReset] Error during auto-reset: $e');
      if (mounted) {
        ScaffoldMessenger.of(
          context,
        ).showSnackBar(SnackBar(content: Text('Auto-reset error: $e')));
      }
    }
  }

  Future<void> _saveFlags() async {
    final prefs = await SharedPreferences.getInstance();
    await prefs.setBool('account_tweaked', accountTweaked);
    await prefs.setBool('app_update_available', appUpdateAvailable);
    await prefs.setString('update_link', updateLink ?? '');
    debugPrint(
      'Flags saved locally: tweaked=$accountTweaked, update=$appUpdateAvailable, link=${updateLink ?? 'null'}',
    );
  }

  void _nextOffer() {
    setState(() {
      _currentIndex = (_currentIndex + 1) % offers.length;
    });
    debugPrint(
      "📍 NAVIGATION: Moving from page1.dart, function _nextOffer() to page1.dart (same page, next category)",
    );
  }

  Future<void> _loadSessionState() async {
    try {
      final newSessionState = await SessionManager.getSessionState();
      if (mounted && newSessionState != _sessionState) {
        final oldSessionState = _sessionState;
        setState(() {
          _sessionState = newSessionState;
          _sessionStateLoaded = true;

          // Reset current index if switching between pending and active states (different item counts)
          final wasOnlySession =
              oldSessionState == 'pending' || oldSessionState == 'Ex';
          final isOnlySession =
              _sessionState == 'pending' || _sessionState == 'Ex';
          if (wasOnlySession != isOnlySession) {
            _currentIndex =
                0; // Reset to session item when switching between single/multi item views
            debugPrint(
              '[Session Flow] Reset current index to 0 due to item count change',
            );
          }
        });
        debugPrint(
          '[Session Flow] Session state updated from $oldSessionState to: $_sessionState',
        );
      }
    } catch (e) {
      debugPrint('[Session Flow] Error loading session state: $e');
      if (mounted) {
        final oldSessionState = _sessionState;
        setState(() {
          _sessionState = 'pending';
          _sessionStateLoaded = true;

          // Reset current index if switching to pending state (only session item)
          if (oldSessionState != 'pending') {
            _currentIndex = 0;
            debugPrint(
              '[Session Flow] Reset current index to 0 for pending state',
            );
          }
        });
      }
    }
  }

  void _handleSelect(int index) {
    final selectedOffer = offers[index];

    // Hidden-category guard. Private is filtered out of `offers` for devices
    // without the admin's private_ok flag, so this only fires if something else
    // hands the category in. The private branch below is kept so a flagged
    // device reaches it unchanged.
    if (kHiddenDeliveryCategories.contains(selectedOffer['category'])) {
      debugPrint(
        '[Page1] Layer-1 category "${selectedOffer['category']}" is not open to '
        'this device — ignoring selection.',
      );
      return;
    }

    // Layer 1: Delivery Categories - Navigate to Layer 2
    if (selectedOffer['category'] == 'private') {
      // Private Deliveries → X-products (Blue only)
      Navigator.push(
        context,
        MaterialPageRoute(
          builder: (context) => Layer2Page(
            category: 'private',
            title: 'Private Delivery',
            services: ['Haze'],
            currentSessionState: _sessionState,
          ),
        ),
      );
    } else if (selectedOffer['category'] == 'public') {
      // Public Deliveries → Callback & Physical (multiple types)
      Navigator.push(
        context,
        MaterialPageRoute(
          builder: (context) => Layer2Page(
            category: 'public',
            title: 'Public Delivery',
            services: ['Callback Services', 'Physical Services'],
            currentSessionState: _sessionState,
          ),
        ),
      );
    } else if (selectedOffer['category'] == 'entertainment') {
      // Entertainment Deliveries → Movies & TV-Shows
      Navigator.push(
        context,
        MaterialPageRoute(
          builder: (context) => Layer2Page(
            category: 'entertainment',
            title: 'Entertainment Delivery',
            services: ['Movies', 'TV Shows'],
            currentSessionState: _sessionState,
          ),
        ),
      );
    }
  }

  @override
  Widget build(BuildContext context) {
    final current = offers[_currentIndex];

    const orange = Color(0xFFEC5D10);

    // Debug: Print current session state and offers
    debugPrint(
      '[Page1 Build] Session state: $_sessionState, Offers count: ${offers.length}, Current index: $_currentIndex',
    );
    if (offers.isNotEmpty) {
      debugPrint(
        '[Page1 Build] Current offer: ${offers[_currentIndex]['title']} - ${offers[_currentIndex]['subtitle']}',
      );
    }

    return AnimatedBuilder(
      animation: Wallet.instance, // live top-right balance
      builder: (context, _) {
        return Scaffold(
          appBar: AppBar(
            backgroundColor: Colors.transparent,
            surfaceTintColor: Colors.transparent,
            elevation: 0,
            scrolledUnderElevation: 0,
            centerTitle: true,
            // Glyphs on both ends sit 20px from the screen edge.
            // Right IconButtons contribute 8px of that; the rest is end
            // padding. Bare status icons need the full 20 or they hug the
            // left border tighter than the share/wallet group.
            actionsPadding: EdgeInsets.zero,
            leadingWidth: 128,
            leading: Padding(
              padding: const EdgeInsets.only(left: 20),
              child: Row(
                mainAxisSize: MainAxisSize.min,
                children: [
                  if (_buildStatusIcons() != null) _buildStatusIcons()!,
                  const SizedBox(width: 8),
                  const MicroServerStatusChip(),
                ],
              ),
            ),
            // Center: live wallet balance (same source as wallet page — not stale local DB).
            title: FittedBox(
              fit: BoxFit.scaleDown,
              child: Text(
                "${Wallet.instance.balance.toStringAsFixed(Wallet.instance.balance == Wallet.instance.balance.roundToDouble() ? 0 : 1)} st",
                style: AppTextStyles.statValue.copyWith(
                  color: Colors.orangeAccent,
                ),
              ),
            ),
            // Right: wallet only. Share icon removed while the mobile flow
            // is being refined (was: Icon(Icons.share) -> ShareHandler()).
            // 8px button pad + 12px end pad = 20px glyph inset, same as leading.
            actions: [
              Padding(
                padding: const EdgeInsets.only(right: 12),
                child: IconButton(
                  style: IconButton.styleFrom(
                    padding: const EdgeInsets.all(8),
                    minimumSize: const Size(40, 40),
                    tapTargetSize: MaterialTapTargetSize.shrinkWrap,
                  ),
                  icon: const Icon(Icons.wallet, color: Colors.orangeAccent),
                  onPressed: () {
                    Navigator.push(
                      context,
                      MaterialPageRoute(builder: (context) => const Page3()),
                    );
                  },
                ),
              ),
            ],
          ),

          body: SafeArea(
            child: LayoutBuilder(
              builder: (context, constraints) {
                final screenWidth = constraints.maxWidth;
                final dynamicPadding =
                    screenWidth * 0.04; // 4% of screen width for padding
                final imageSize =
                    screenWidth *
                    0.8; // 80% of screen width for image container
                return Column(
                  mainAxisAlignment: MainAxisAlignment.spaceEvenly,
                  children: [
                    const SizedBox.shrink(), // Remove top spacing to move content group up 25%
                    // Top section with heading + subtitle
                    Flexible(
                      child: Padding(
                        padding: EdgeInsets.symmetric(
                          horizontal: dynamicPadding,
                          vertical: 4,
                        ),
                        child: Row(
                          mainAxisAlignment: MainAxisAlignment.spaceBetween,
                          children: [
                            Flexible(
                              child: Column(
                                mainAxisSize: MainAxisSize.min,
                                crossAxisAlignment: CrossAxisAlignment.start,
                                children: [
                                  FittedBox(
                                    fit: BoxFit.scaleDown,
                                    child: Text(
                                      current['title'] ?? '',
                                      style: Theme.of(
                                        context,
                                      ).textTheme.headlineMedium,
                                    ),
                                  ),
                                  const SizedBox(height: 4),
                                  FittedBox(
                                    fit: BoxFit.scaleDown,
                                    child: Text(
                                      current['subtitle'] ?? '',
                                      style: Theme.of(context)
                                          .textTheme
                                          .bodyMedium
                                          ?.copyWith(color: Colors.black54),
                                    ),
                                  ),
                                ],
                              ),
                            ),
                            // Removed the datetime label here
                          ],
                        ),
                      ),
                    ),

                    // Main display area (rounded, floating, clipped image + votes + share)
                    Expanded(
                      flex: 4,
                      child: Center(
                        // WRAPPED IN CENTER TO ENSURE PROPER CENTERING
                        child: SingleChildScrollView(
                          child: Column(
                            mainAxisAlignment: MainAxisAlignment.center,
                            children: [
                              Padding(
                                padding: EdgeInsets.symmetric(
                                  horizontal: dynamicPadding,
                                ),
                                child: SizedBox(
                                  width: imageSize,
                                  // Remove fixed height to prevent overflow; let it adapt
                                  child: AspectRatio(
                                    aspectRatio: 1,
                                    child: Container(
                                      decoration: BoxDecoration(
                                        color: Colors.white,
                                        borderRadius: BorderRadius.circular(
                                          20.0,
                                        ),
                                        border: Border.all(
                                          color: orange,
                                          width: 9.0,
                                        ),
                                        boxShadow: const [
                                          BoxShadow(
                                            blurRadius: 14,
                                            spreadRadius: 1,
                                            offset: Offset(0, 8),
                                            color: Color(0x22000000),
                                          ),
                                        ],
                                      ),
                                      child: ClipRRect(
                                        borderRadius: BorderRadius.circular(
                                          12.0,
                                        ),
                                        child: Image.asset(
                                          current['image'] ?? '',
                                          fit: BoxFit.cover,
                                          errorBuilder:
                                              (context, error, stackTrace) {
                                                return Container(
                                                  color: Colors.grey.shade200,
                                                  child: const Icon(
                                                    Icons.image_not_supported,
                                                    color: Colors.grey,
                                                  ),
                                                );
                                              },
                                        ),
                                      ),
                                    ),
                                  ),
                                ),
                              ),
                              SizedBox(height: 20),
                            ],
                          ),
                        ),
                      ),
                    ),

                    // Bottom CTA - same dimensions as Layer2Page bottom group (design standard)
                    Flexible(
                      flex: 1,
                      child: Padding(
                        padding: EdgeInsets.symmetric(
                          horizontal: dynamicPadding,
                          vertical: 8,
                        ),
                        child: Container(
                          decoration: BoxDecoration(
                            border: Border.all(
                              color: orange.withOpacity(0.3),
                              width: 1.5,
                            ),
                            borderRadius: BorderRadius.circular(12.0),
                          ),
                          child: Container(
                            decoration: BoxDecoration(
                              color: orange,
                              borderRadius: BorderRadius.circular(
                                10.5,
                              ), // Match parent border radius minus border width
                            ),
                            // Single cover: Select alone (full width, same outer frame).
                            // Multiple covers: restore [→ | Select] (20% / 80%).
                            child: Row(
                              children: [
                                if (offers.length > 1) ...[
                                  Expanded(
                                    flex: 1,
                                    child: ElevatedButton(
                                      onPressed: _nextOffer,
                                      style: ElevatedButton.styleFrom(
                                        backgroundColor: Colors.transparent,
                                        foregroundColor: Colors.white,
                                        padding: const EdgeInsets.symmetric(
                                          vertical: 18.0,
                                        ),
                                        shadowColor: Colors.transparent,
                                        elevation: 0,
                                      ),
                                      child: const Icon(
                                        Icons.arrow_forward,
                                        color: Colors.white,
                                      ),
                                    ),
                                  ),
                                  Container(
                                    width: 3.0,
                                    height: 65.0,
                                    color: Colors.white.withOpacity(0.9),
                                    margin: const EdgeInsets.symmetric(
                                      horizontal: 2.0,
                                    ),
                                  ),
                                  const SizedBox(width: 4.0),
                                ],
                                Expanded(
                                  flex: offers.length > 1 ? 4 : 1,
                                  child: ElevatedButton(
                                    onPressed: () =>
                                        _handleSelect(_currentIndex),
                                    style: ElevatedButton.styleFrom(
                                      backgroundColor: Colors.transparent,
                                      foregroundColor: Colors.white,
                                      padding: const EdgeInsets.symmetric(
                                        vertical: 22.5,
                                      ),
                                      shadowColor: Colors.transparent,
                                      elevation: 0,
                                    ),
                                    child: Text(
                                      'Select',
                                      style: AppTextStyles.buttonPrimary,
                                    ),
                                  ),
                                ),
                              ],
                            ),
                          ),
                        ),
                      ),
                    ),
                  ],
                );
              },
            ),
          ),
        );
      },
    );
  }

  Timer? _landIndicatorTimer;
  bool _landIndicatorStarted = false;

  void _ensureLandIndicators() {
    if (_landIndicatorStarted) return;
    _landIndicatorStarted = true;
    unawaited(_refreshLandIndicators());
    _landIndicatorTimer?.cancel();
    _landIndicatorTimer = Timer.periodic(
      const Duration(seconds: 8),
      (_) => unawaited(_refreshLandIndicators()),
    );
  }

  Future<void> _refreshLandIndicators() async {
    await _refreshAuthIndicator();
  }

  Widget? _buildStatusIcons() {
    _ensureLandIndicators();
    return Row(
      mainAxisSize: MainAxisSize.min,
      children: [
        // Green: auth, health, and wallet REST endpoints all respond.
        Tooltip(
          message: _indicatorGreen
              ? 'Chainz3 auth / health / wallet balances reachable'
              : 'Chainz3 auth / health / wallet balances unavailable',
          child: Icon(
            Icons.circle,
            size: 10,
            color: _indicatorGreen ? Colors.green : Colors.red,
          ),
        ),
        const SizedBox(width: 6),
        // Yellow: both catalogue and transaction-history REST endpoints respond.
        Tooltip(
          message: _indicatorYellow
              ? 'Chainz3 catalogues / transactions reachable'
              : 'Chainz3 catalogues / transactions unavailable',
          child: Icon(
            Icons.circle,
            size: 10,
            color: _indicatorYellow ? const Color(0xFFFBBF24) : Colors.grey,
          ),
        ),
      ],
    );
  }

  void _showUpdateDialog() {
    showDialog(
      context: context,
      barrierDismissible: false, // Persistent
      builder: (BuildContext context) {
        return StatefulBuilder(
          builder: (context, setDialogState) {
            return AlertDialog(
              title: const Text('App Update Available'),
              content: Column(
                mainAxisSize: MainAxisSize.min,
                children: [
                  const Text(
                    'A new version is ready. Download and install to get the latest features.',
                  ),
                  const SizedBox(height: 16),
                  if (_isDownloading)
                    LinearProgressIndicator(value: _downloadProgress)
                  else
                    const SizedBox.shrink(),
                  if (_downloadedFilePath != null)
                    const Text('Download complete! Ready to install.'),
                ],
              ),
              actions: [
                if (!_isDownloading && _downloadedFilePath == null)
                  TextButton(
                    onPressed: () {
                      Navigator.of(context).pop();
                      setState(() {
                        _updateDialogShown = false;
                      });
                    },
                    child: const Text('Later'),
                  ),
                if (_isDownloading)
                  const CircularProgressIndicator()
                else if (_downloadedFilePath != null)
                  ElevatedButton(
                    onPressed: _installApk,
                    child: const Text('Install'),
                  )
                else
                  ElevatedButton(
                    onPressed: _startDownload,
                    child: const Text('Download'),
                  ),
                if (_downloadedFilePath != null)
                  TextButton(
                    onPressed: () {
                      setState(() {
                        _downloadedFilePath = null;
                        _downloadProgress = 0.0;
                      });
                      Navigator.of(context).pop();
                    },
                    child: const Text('Cancel'),
                  ),
              ],
            );
          },
        );
      },
    );
  }

  // Update the permission request method
  Future<bool> _requestStoragePermission() async {
    if (Platform.isAndroid) {
      // For Android 13+ (API 33+), we don't need MANAGE_EXTERNAL_STORAGE for app downloads
      // Instead, use the app's private external directory

      // Check Android version
      final androidInfo = await DeviceInfoPlugin().androidInfo;
      final sdkInt = androidInfo.version.sdkInt;

      if (sdkInt >= 33) {
        // Android 13+: No special permissions needed for app's external directory
        debugPrint(
          '[_requestStoragePermission] Android 13+: Using app external directory',
        );
        return true;
      } else if (sdkInt >= 30) {
        // Android 11-12: Request MANAGE_EXTERNAL_STORAGE
        final status = await Permission.manageExternalStorage.request();
        if (status.isGranted) {
          debugPrint(
            '[_requestStoragePermission] MANAGE_EXTERNAL_STORAGE granted',
          );
          return true;
        } else if (status.isPermanentlyDenied) {
          debugPrint(
            '[_requestStoragePermission] MANAGE_EXTERNAL_STORAGE permanently denied',
          );
          _showPermissionSettingsDialog();
          return false;
        } else {
          debugPrint(
            '[_requestStoragePermission] MANAGE_EXTERNAL_STORAGE denied',
          );
          return false;
        }
      } else {
        // Android 10 and below: Request WRITE_EXTERNAL_STORAGE
        final status = await Permission.storage.request();
        if (status.isGranted) {
          debugPrint(
            '[_requestStoragePermission] WRITE_EXTERNAL_STORAGE granted',
          );
          return true;
        } else if (status.isPermanentlyDenied) {
          debugPrint(
            '[_requestStoragePermission] WRITE_EXTERNAL_STORAGE permanently denied',
          );
          _showPermissionSettingsDialog();
          return false;
        } else {
          debugPrint(
            '[_requestStoragePermission] WRITE_EXTERNAL_STORAGE denied',
          );
          return false;
        }
      }
    }
    return true; // For non-Android platforms
  }

  // Update the download method
  Future<void> _startDownload() async {
    setState(() {
      _isDownloading = true;
      _downloadProgress = 0.0;
    });

    try {
      debugPrint('[_startDownload] Starting download process...');
      Directory? dir;

      if (Platform.isAndroid) {
        // Check Android version for appropriate directory
        final androidInfo = await DeviceInfoPlugin().androidInfo;
        final sdkInt = androidInfo.version.sdkInt;

        if (sdkInt >= 30) {
          // Android 11+: Use app's external files directory (no special permissions needed)
          dir = await getExternalStorageDirectory();
          if (dir == null) {
            // Fallback to app documents directory
            dir = await getApplicationDocumentsDirectory();
          }
          debugPrint(
            '[_startDownload] Android 11+: Using external storage directory: ${dir?.path}',
          );
        } else {
          // Android 10 and below: Check permissions first
          if (!await _requestStoragePermission()) {
            setState(() {
              _isDownloading = false;
            });
            return;
          }

          // Try external storage, fallback to documents
          try {
            dir = await getExternalStorageDirectory();
          } catch (e) {
            debugPrint(
              '[_startDownload] External storage failed: $e, using documents directory',
            );
            dir = await getApplicationDocumentsDirectory();
          }
        }
      } else {
        dir = await getApplicationDocumentsDirectory();
        debugPrint('[_startDownload] Non-Android directory: ${dir?.path}');
      }

      if (dir == null) {
        debugPrint('[_startDownload] Directory is null, throwing exception');
        throw Exception('Could not get directory');
      }

      // Create downloads subdirectory
      final downloadsDir = Directory(p.join(dir.path, 'downloads'));
      if (!await downloadsDir.exists()) {
        await downloadsDir.create(recursive: true);
        debugPrint(
          '[_startDownload] Created downloads directory: ${downloadsDir.path}',
        );
      }

      final filePath = p.join(downloadsDir.path, 'app-update.apk');
      debugPrint('[_startDownload] Target file path: $filePath');

      final file = File(filePath);
      if (await file.exists()) {
        debugPrint('[_startDownload] File already exists, deleting...');
        await file.delete();
      }

      final uri = Uri.parse('${AppConfig.baseUrl}${updateLink!}');
      debugPrint('[_startDownload] Download URI: $uri');

      // Use http client with better error handling and retry logic
      final httpClient = http.Client();

      try {
        // Add retry logic for connection issues
        final streamedResponse = await _downloadWithRetry(
          httpClient,
          uri,
          maxRetries: 3,
          initialDelay: const Duration(seconds: 2),
        );

        debugPrint(
          '[_startDownload] Streamed response status: ${streamedResponse.statusCode}',
        );

        if (streamedResponse.statusCode != 200) {
          throw Exception(
            'Download failed: HTTP ${streamedResponse.statusCode}',
          );
        }

        final totalBytes = streamedResponse.contentLength ?? 0;
        debugPrint('[_startDownload] Total bytes to download: $totalBytes');

        var receivedBytes = 0;
        final sink = file.openWrite();

        await for (final chunk in streamedResponse.stream) {
          sink.add(chunk);
          receivedBytes += chunk.length;

          if (totalBytes > 0 && mounted) {
            setState(() {
              _downloadProgress = receivedBytes / totalBytes;
            });
          }
          debugPrint(
            '[_startDownload] Progress: $receivedBytes / $totalBytes (${(_downloadProgress * 100).toStringAsFixed(1)}%)',
          );
        }

        await sink.close();
        final fileSize = await file.length();
        debugPrint(
          '[_startDownload] Download complete, file size: $fileSize bytes',
        );

        if (mounted) {
          setState(() {
            _downloadedFilePath = filePath;
            _isDownloading = false;
          });
        }
      } finally {
        httpClient.close();
      }
    } catch (e) {
      debugPrint('[_startDownload] Exception caught: $e');
      if (mounted) {
        setState(() {
          _isDownloading = false;
        });
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(
            content: Text('Download failed: ${e.toString()}'),
            backgroundColor: Colors.red,
          ),
        );
      }
    }
  }

  // Add device info plugin dependency check
  Future<void> _installApk() async {
    debugPrint('[_installApk] Starting install process...');
    if (_downloadedFilePath == null || !Platform.isAndroid) {
      debugPrint('[_installApk] Aborting: No file path or not Android');
      return;
    }

    final file = File(_downloadedFilePath!);
    final exists = await file.exists();
    debugPrint('[_installApk] File exists: $exists at ${_downloadedFilePath}');

    if (!exists) {
      debugPrint('[_installApk] File not found');
      if (mounted) {
        ScaffoldMessenger.of(
          context,
        ).showSnackBar(const SnackBar(content: Text('APK file not found')));
      }
      return;
    }

    final fileSize = await file.length();
    debugPrint('[_installApk] File size: $fileSize bytes');

    try {
      // Check if we can install unknown apps
      if (Platform.isAndroid) {
        final androidInfo = await DeviceInfoPlugin().androidInfo;
        if (androidInfo.version.sdkInt >= 26) {
          // Android 8.0+: Check REQUEST_INSTALL_PACKAGES permission
          final canInstall = await Permission.requestInstallPackages.request();
          if (!canInstall.isGranted) {
            debugPrint('[_installApk] Install packages permission denied');
            _showInstallPermissionDialog();
            return;
          }
        }
      }

      // Use OpenFile plugin for better APK installation
      try {
        final result = await OpenFile.open(_downloadedFilePath!);
        debugPrint('[_installApk] OpenFile result: ${result.message}');

        if (result.type == ResultType.done) {
          if (mounted) {
            Navigator.of(context).pop(); // Close dialog
            ScaffoldMessenger.of(context).showSnackBar(
              const SnackBar(
                content: Text('APK opened for installation'),
                backgroundColor: Colors.green,
              ),
            );
          }
        } else {
          throw Exception('OpenFile failed: ${result.message}');
        }
      } catch (openFileError) {
        debugPrint(
          '[_installApk] OpenFile failed, trying AndroidIntent: $openFileError',
        );

        // Fallback to platform-specific file opening (commented out due to Linux platform issues)
        debugPrint(
          '[_installApk] APK downloaded but cannot launch installer on this platform',
        );
        if (mounted) {
          ScaffoldMessenger.of(context).showSnackBar(
            const SnackBar(
              content: Text(
                'APK downloaded successfully. Please install manually on Android devices.',
              ),
              backgroundColor: Colors.green,
            ),
          );
        }

        if (mounted) {
          Navigator.of(context).pop(); // Close dialog
        }
      }
    } catch (e) {
      debugPrint('[_installApk] Install exception: $e');
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(
            content: Text('Install failed: ${e.toString()}'),
            backgroundColor: Colors.red,
          ),
        );
      }
    }
  }

  // Add helper dialogs
  void _showPermissionSettingsDialog() {
    showDialog(
      context: context,
      builder: (context) {
        return AlertDialog(
          title: const Text('Storage Permission Required'),
          content: const Text(
            'This app needs storage permission to download the update. Please grant the permission in app settings.',
          ),
          actions: [
            TextButton(
              onPressed: () => Navigator.of(context).pop(),
              child: const Text('Cancel'),
            ),
            TextButton(
              onPressed: () async {
                Navigator.of(context).pop();
                await openAppSettings();
              },
              child: const Text('Open Settings'),
            ),
          ],
        );
      },
    );
  }

  void _showInstallPermissionDialog() {
    showDialog(
      context: context,
      builder: (context) {
        return AlertDialog(
          title: const Text('Install Permission Required'),
          content: const Text(
            'This app needs permission to install APK files. Please enable "Install unknown apps" in settings.',
          ),
          actions: [
            TextButton(
              onPressed: () => Navigator.of(context).pop(),
              child: const Text('Cancel'),
            ),
            TextButton(
              onPressed: () async {
                Navigator.of(context).pop();
                await openAppSettings();
              },
              child: const Text('Open Settings'),
            ),
          ],
        );
      },
    );
  }

  // Add retry logic for download with exponential backoff
  Future<http.StreamedResponse> _downloadWithRetry(
    http.Client httpClient,
    Uri uri, {
    int maxRetries = 3,
    Duration initialDelay = const Duration(seconds: 2),
  }) async {
    for (int attempt = 1; attempt <= maxRetries; attempt++) {
      try {
        debugPrint('[_downloadWithRetry] Attempt $attempt of $maxRetries');
        final request = http.Request('GET', uri);
        final response = await httpClient.send(request);
        debugPrint(
          '[_downloadWithRetry] Attempt $attempt response status: ${response.statusCode}',
        );

        if (response.statusCode == 200) {
          return response;
        } else {
          // If not a connection issue, don't retry
          throw Exception('HTTP ${response.statusCode}');
        }
      } catch (e) {
        debugPrint('[_downloadWithRetry] Attempt $attempt failed: $e');

        if (attempt == maxRetries) {
          throw Exception('Download failed after $maxRetries attempts: $e');
        }

        // Exponential backoff with jitter
        final delay = initialDelay * (1 << (attempt - 1)); // 2^(attempt-1)
        debugPrint(
          '[_downloadWithRetry] Waiting ${delay.inSeconds} seconds before retry...',
        );
        await Future.delayed(delay);
      }
    }
    throw Exception('Download failed: Unknown error');
  }
}
