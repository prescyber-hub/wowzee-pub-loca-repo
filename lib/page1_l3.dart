import 'dart:async';
import 'package:flutter/material.dart';
import 'utils/episode_id.dart';
import 'config/app_config.dart';
import 'package:http/http.dart' as http;
import 'dart:convert';
import 'package:cached_network_image/cached_network_image.dart';
import 'wallet.dart';
import 'page3.dart';
import 'store.dart' show DownloadState, savePurchaseImage;
import 'services/items_cache_service.dart';
import 'services/poster_cache.dart';
import 'services/connection_service.dart';
import 'services/torrent_download_service.dart';
import 'theme/app_text_styles.dart';

// Layer 3 Item Model

int? _parseSizeBytes(Map<String, dynamic> json) {
  for (final key in ['size_bytes', 'file_size', 'sizeBytes', 'bytes']) {
    final v = json[key];
    if (v is int && v > 0) return v;
    if (v is double && v > 0) return v.toInt();
    if (v != null) {
      final n = int.tryParse(v.toString());
      if (n != null && n > 0) return n;
    }
  }
  final mb = json['size_mb'] ?? json['sizeMb'];
  if (mb != null) {
    final n = double.tryParse(mb.toString());
    if (n != null && n > 0) return (n * 1024 * 1024).round();
  }
  // nested meta
  final meta = json['meta'];
  if (meta is Map) {
    return _parseSizeBytes(Map<String, dynamic>.from(meta));
  }
  return null;
}


class L3Item {
  final String id;
  final String name;
  final int price;
  final int? sizeBytes;
  final String description;
  final String? imageUrl;
  final List<L3Episode>? episodes;
  final bool productionReady;
  final String? producedAt;
  final String magnetUri; // For non-episodic items (movies): the item's own magnet link.

  L3Item({
    required this.id,
    required this.name,
    required this.price,
    required this.description,
    this.sizeBytes,
    this.imageUrl,
    this.episodes,
    this.productionReady = true,
    this.producedAt,
    this.magnetUri = '',
  });

  factory L3Item.fromJson(Map<String, dynamic> json) {
    List<L3Episode>? eps;
    // Movies carry their own magnet link directly (no episode list); TV shows
    // carry a list of episodes, each with its own magnet link.
    String magnetUri = json['magnet_uri']?.toString() ?? '';
    if (json['meta'] != null) {
      if (json['meta'] is List) {
        eps = (json['meta'] as List)
            .map((e) => L3Episode.fromJson(e as Map<String, dynamic>))
            .toList();
      } else if (json['meta'] is Map<String, dynamic>) {
        final meta = json['meta'] as Map<String, dynamic>;
        if (meta['episodes'] != null && meta['episodes'] is List) {
          eps = (meta['episodes'] as List)
              .map((e) => L3Episode.fromJson(e as Map<String, dynamic>))
              .toList();
        } else if (magnetUri.isEmpty && meta['magnet_uri'] != null) {
          // Flat meta map with no episode list -> this is a movie's own magnet.
          magnetUri = meta['magnet_uri'].toString();
        }
      }
    }
    return L3Item(
      id: json['id']?.toString() ?? '',
      name: json['name']?.toString() ?? '',
      price: json['price'] is int ? json['price'] : (json['price'] is double ? json['price'].toInt() : int.tryParse(json['price']?.toString() ?? '0') ?? 0),
      sizeBytes: _parseSizeBytes(json),
      description: json['description']?.toString() ?? '',
      imageUrl: AppConfig.normalizeImageUrl(
        json['image_url']?.toString() ?? json['image']?.toString(),
      ),
      magnetUri: magnetUri,
      episodes: eps,
      productionReady: json['production_ready'] == true || json['production_ready'] == 1,
      producedAt: json['produced_at']?.toString(),
    );
  }
}

class L3Episode {
  final String id;
  final String title;
  final String description;
  final String magnetUri;
  // Per-episode price, in ST. Null means the dashboard never set one for
  // this episode (older shows, priced before this existed) -- callers fall
  // back to the parent show's L3Item.price in that case.
  final int? price;
  final int? sizeBytes;

  L3Episode({
    required this.id,
    required this.title,
    required this.description,
    this.magnetUri = '',
    this.price,
    this.sizeBytes,
  });

  factory L3Episode.fromJson(Map<String, dynamic> json) {
    final magnetUri = json['magnet_uri']?.toString() ?? '';
    String description = json['description']?.toString() ?? '';
    if (description.isEmpty && magnetUri.isNotEmpty) {
      description = magnetUri;
    }
    final rawPrice = json['price'];
    int? price;
    if (rawPrice is int) {
      price = rawPrice;
    } else if (rawPrice is double) {
      price = rawPrice.toInt();
    } else if (rawPrice != null) {
      price = int.tryParse(rawPrice.toString());
    }
    final rawId = json['episode_id']?.toString() ?? json['id']?.toString() ?? '';
    return L3Episode(
      id: EpisodeId.normalize(rawId),
      title: json['title']?.toString() ?? '',
      description: description,
      magnetUri: magnetUri,
      price: price,
      sizeBytes: _parseSizeBytes(json),
    );
  }
}

// Layer 3 Page - Items Listing (L3 Interface)
class Layer3Page extends StatefulWidget {
  final String category;
  final String title;
  final String serviceType;

  const Layer3Page({
    super.key,
    required this.category,
    required this.title,
    required this.serviceType,
  });

  @override
  State<Layer3Page> createState() => _Layer3PageState();
}

class _Layer3PageState extends State<Layer3Page> {
  List<L3Item> _cachedItems = [];
  bool _isLoading = true;
  String? _error;
  // Offline-first: items come from ItemsCacheService, which serves the last
  // known list from disk when the network is down. Browsing keeps working;
  // only checkout is blocked (see _requireOnline).
  bool _servedFromCache = false;
  DateTime? _itemsFetchedAt;
  String? _lastCategoryFilter;
  int _itemsCacheGeneration = 0;
  bool _showEpisodeSelection = false;
  L3Item? _selectedItem;
  final Set<String> _selectedEpisodeIds = {};
  /// Episode ids whose badge currently shows KSh instead of ST.
  final Set<String> _priceShowKsh = {};
  int _currentPage = 0;
  static const int _itemsPerPage = 20;
  String _searchQuery = '';
  final TextEditingController _searchController = TextEditingController();
  final ScrollController _listScroll = ScrollController();
  bool _showSearchActive = false;

  @override
  void initState() {
    super.initState();
    // When connectivity returns, ItemsCacheService revalidates every
    // category it had served stale and notifies; reload so any change
    // shows up without the user navigating away and back.
    _itemsCacheGeneration = ItemsCacheService.instance.resetGeneration;
    ItemsCacheService.instance.addListener(_onItemsCacheChanged);
    _searchController.addListener(_onSearchChanged);
    _loadItems();

    // Loads persisted download state and reattaches to any torrent that was
    // still downloading when the app last closed. Rebuild this page whenever
    // download progress/state changes so the episode list stays live.
    TorrentDownloadService.instance.init();
    TorrentDownloadService.instance.addListener(_onDownloadsChanged);
  }

  void _onDownloadsChanged() {
    if (mounted) setState(() {});
  }

  @override
  void dispose() {
    ItemsCacheService.instance.removeListener(_onItemsCacheChanged);
    _searchController.removeListener(_onSearchChanged);
    _searchController.dispose();
    _listScroll.dispose();
    TorrentDownloadService.instance.removeListener(_onDownloadsChanged);
    super.dispose();
  }

  void _onSearchChanged() {
    setState(() {
      _searchQuery = _searchController.text.toLowerCase();
      _showSearchActive = _searchQuery.isNotEmpty;
      _currentPage = 0;
    });
  }

  int get _totalPages => _filteredItems.isEmpty ? 1 : ((_filteredItems.length + _itemsPerPage - 1) ~/ _itemsPerPage);
  bool get _canGoBack => _currentPage > 0;
  bool get _canGoForward => _currentPage < _totalPages - 1;
  
  List<L3Item> get _filteredItems {
    if (_searchQuery.isEmpty) return _cachedItems;
    return _cachedItems.where((item) =>
      item.name.toLowerCase().contains(_searchQuery) ||
      item.description.toLowerCase().contains(_searchQuery)
    ).toList();
  }
  
  List<L3Item> get _paginatedItems {
    final filtered = _filteredItems;
    final start = _currentPage * _itemsPerPage;
    final end = start + _itemsPerPage;
    if (filtered.isEmpty) return [];
    return filtered.sublist(start, end.clamp(0, filtered.length));
  }

  bool _sameItems(List<L3Item> a, List<L3Item> b) {
    if (identical(a, b)) return true;
    if (a.length != b.length) return false;
    for (var i = 0; i < a.length; i++) {
      if (a[i].id != b[i].id ||
          a[i].name != b[i].name ||
          a[i].price != b[i].price ||
          a[i].imageUrl != b[i].imageUrl ||
          a[i].description != b[i].description ||
          a[i].productionReady != b[i].productionReady ||
          a[i].producedAt != b[i].producedAt ||
          a[i].magnetUri != b[i].magnetUri ||
          (a[i].episodes?.length ?? 0) != (b[i].episodes?.length ?? 0)) {
        return false;
      }
      final ea = a[i].episodes;
      final eb = b[i].episodes;
      if (ea != null && eb != null) {
        for (var j = 0; j < ea.length; j++) {
          if (ea[j].id != eb[j].id ||
              ea[j].title != eb[j].title ||
              ea[j].price != eb[j].price ||
              ea[j].magnetUri != eb[j].magnetUri) {
            return false;
          }
        }
      }
    }
    return true;
  }

  Future<void> _loadItems({bool forceSpinner = false}) async {
    final keepVisible = _cachedItems.isNotEmpty && !forceSpinner;
    try {
      if (!keepVisible) {
        setState(() {
          _isLoading = true;
          _error = null;
        });
      }

      String categoryFilter;
      switch (widget.category) {
        case 'private':
          categoryFilter = 'pr.physical_plus';
          break;
        case 'public':
          if (widget.serviceType.toLowerCase().contains('callback')) {
            categoryFilter = 'pu.callback';
          } else {
            categoryFilter = 'pu.physical_plus';
          }
          break;
        case 'entertainment':
          if (widget.serviceType.toLowerCase().contains('tv')) {
            categoryFilter = 'ent.tv_shows';
          } else {
            categoryFilter = 'ent.movies';
          }
          break;
        default:
          categoryFilter = '${widget.category}.${widget.serviceType.toLowerCase().replaceAll(' ', '-')}';
      }

      _lastCategoryFilter = categoryFilter;
      final result = await ItemsCacheService.instance.load(categoryFilter, forceNetwork: true);
      final items = result.raw
          .map((json) => L3Item.fromJson(json))
          .toList();

      if (!mounted) return;
      final same = _sameItems(_cachedItems, items);
      setState(() {
        if (!same) _cachedItems = items;
        _isLoading = false;
        _servedFromCache = result.fromCache;
        _itemsFetchedAt = result.fetchedAt;
        // Only a hard failure with nothing cached is a real error; a cache hit
        // while offline is a normal, usable state.
        _error = (result.fromCache && items.isEmpty) ? result.error : null;
        final pages = _totalPages;
        if (_currentPage >= pages) _currentPage = pages - 1;
        if (_currentPage < 0) _currentPage = 0;
      });
    } catch (e) {
      debugPrint('[L3] Error loading items: $e');
      if (!mounted) return;
      setState(() {
        _error = e.toString();
        _isLoading = false;
      });
    }
  }

  void _goBack() {
    if (_showEpisodeSelection) {
      setState(() {
        _showEpisodeSelection = false;
        _selectedItem = null;
        _selectedEpisodeIds.clear();
      });
      return;
    }
    if (_canGoBack) {
      // If we have a previous page, go to it
      setState(() {
        _currentPage--;
      });
    } else {
      // At page 0, navigate back to Layer 2
      if (mounted) Navigator.of(context).pop();
    }
  }

  void _goForward() {
    if (_canGoForward) {
      setState(() {
        _currentPage++;
      });
    }
  }

  void _clearSearch() {
    setState(() {
      _searchController.clear();
      _searchQuery = '';
      _showSearchActive = false;
      _currentPage = 0;
    });
  }

  void _showSearchDialog() {
    // Temporarily clear listener to avoid double-setState
    _searchController.removeListener(_onSearchChanged);
    _searchController.clear();
    _searchController.addListener(_onSearchChanged);
    
    showDialog(
      context: context,
      builder: (context) {
        return Dialog(
          backgroundColor: Colors.white,
          shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(16)),
          child: Padding(
            padding: const EdgeInsets.all(20),
            child: Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                Text(
                  'Search Items',
                  style: AppTextStyles.sectionHeader.copyWith(color: const Color(0xFFFF6200)),
                ),
                const SizedBox(height: 16),
                TextField(
                  controller: _searchController,
                  autofocus: true,
                  decoration: InputDecoration(
                    hintText: 'Type to search...',
                    prefixIcon: const Icon(Icons.search, color: Color(0xFFFF6200)),
                    border: OutlineInputBorder(
                      borderRadius: BorderRadius.circular(12),
                      borderSide: BorderSide(color: Colors.grey.shade300),
                    ),
                    focusedBorder: OutlineInputBorder(
                      borderRadius: BorderRadius.circular(12),
                      borderSide: const BorderSide(color: Color(0xFFFF6200), width: 2),
                    ),
                  ),
                  onChanged: (value) {
                    setState(() {
                      _searchQuery = value.toLowerCase();
                      _showSearchActive = value.isNotEmpty;
                      _currentPage = 0;
                    });
                  },
                ),
                const SizedBox(height: 20),
                // Project-style close button (same design as Purchase button)
                SizedBox(
                  width: double.infinity,
                  child: ElevatedButton(
                    onPressed: () {
                      Navigator.pop(context);
                    },
                    style: ElevatedButton.styleFrom(
                      backgroundColor: const Color(0xFFFF6200),
                      foregroundColor: Colors.white,
                      padding: const EdgeInsets.symmetric(vertical: 16),
                      shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(12)),
                    ),
                    child: Text('Search', style: AppTextStyles.buttonPrimary),
                  ),
                ),
              ],
            ),
          ),
        );
      },
    );
  }

  @override
  Widget build(BuildContext context) {
    const orange = Color(0xFFFF6200);
    const beigeBackground = Color(0xFFFFF8F0);

    return Scaffold(
      backgroundColor: beigeBackground,
      body: SafeArea(
        child: LayoutBuilder(
          builder: (context, constraints) {
            final screenWidth = constraints.maxWidth;
            final dynamicPadding = screenWidth * 0.04;
            final screenHeight = constraints.maxHeight;

            return Stack(
              children: [
                Column(
                  children: [
                    // Top navigation bar
                    Container(
                      margin: EdgeInsets.symmetric(horizontal: dynamicPadding, vertical: 8),
                      decoration: BoxDecoration(
                        border: Border.all(color: orange.withOpacity(0.3), width: 1.5),
                        borderRadius: BorderRadius.circular(12.0),
                      ),
                      child: Container(
                        decoration: BoxDecoration(
                          color: orange,
                          borderRadius: BorderRadius.circular(10.5),
                        ),
                        child: Row(
                          children: [
                            Expanded(
                              flex: 1,
                              child: ElevatedButton(
                                onPressed: _goBack,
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
                              flex: 4,
                              child: ElevatedButton(
                                onPressed: _loadItems,
                                style: ElevatedButton.styleFrom(
                                  backgroundColor: Colors.transparent,
                                  foregroundColor: Colors.white,
                                  padding: const EdgeInsets.symmetric(vertical: 22.5),
                                  shadowColor: Colors.transparent,
                                  elevation: 0,
                                ),
                                child: Text('Refresh', style: AppTextStyles.buttonPrimary),
                              ),
                            ),
                            if (_canGoForward) ...[
                              Container(
                                width: 3.0,
                                height: 65.0,
                                color: Colors.white.withOpacity(0.9),
                                margin: const EdgeInsets.symmetric(horizontal: 2.0),
                              ),
                              Expanded(
                                flex: 1,
                                child: ElevatedButton(
                                  onPressed: _goForward,
                                  style: ElevatedButton.styleFrom(
                                    backgroundColor: Colors.transparent,
                                    foregroundColor: Colors.white,
                                    padding: const EdgeInsets.symmetric(vertical: 18.0),
                                    shadowColor: Colors.transparent,
                                    elevation: 0,
                                  ),
                                  child: const Icon(Icons.arrow_forward, color: Colors.white),
                                ),
                              ),
                            ],
                          ],
                        ),
                      ),
                    ),
                    // Offline notice: the list below is the last known good
                    // copy from disk. Browsing is fine, checkout is blocked.
                    if (_servedFromCache && !_isLoading)
                      Container(
                        width: double.infinity,
                        margin: const EdgeInsets.fromLTRB(12, 0, 12, 8),
                        padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 8),
                        decoration: BoxDecoration(
                          color: const Color(0xFFFFF4E5),
                          borderRadius: BorderRadius.circular(10),
                          border: Border.all(color: const Color(0xFFFFB35C)),
                        ),
                        child: Row(
                          children: [
                            const Icon(Icons.cloud_off, size: 16, color: Color(0xFFB86B00)),
                            const SizedBox(width: 8),
                            Expanded(
                              child: Text(
                                _itemsFetchedAt == null
                                    ? 'Offline — showing saved items'
                                    : 'Offline — saved ${_offlineAgeLabel(_itemsFetchedAt!)}',
                                style: const TextStyle(fontSize: 11.5, color: Color(0xFF8A5200)),
                              ),
                            ),
                            if (ItemsCacheService.instance.isRevalidating)
                              const SizedBox(
                                width: 12,
                                height: 12,
                                child: CircularProgressIndicator(strokeWidth: 1.6),
                              ),
                          ],
                        ),
                      ),

                    // Main content area
                    Expanded(
                      child: _isLoading
                          ? const Center(child: CircularProgressIndicator(color: Color(0xFFFF6200)))
                          : _error != null
                              ? Center(
                                  child: Column(
                                    mainAxisAlignment: MainAxisAlignment.center,
                                    children: [
                                      Icon(Icons.error_outline, color: Colors.red.shade300, size: 48),
                                      const SizedBox(height: 16),
                                      Text('Failed to load items', style: TextStyle(color: Colors.red.shade700, fontSize: 16)),
                                      const SizedBox(height: 8),
                                      TextButton(onPressed: _loadItems, child: const Text('Retry')),
                                    ],
                                  ),
                                )
                               : _filteredItems.isEmpty
                                   ? Center(
                                       child: Column(
                                         mainAxisAlignment: MainAxisAlignment.center,
                                         children: [
                                           Icon(Icons.inbox_outlined, color: Colors.grey.shade400, size: 64),
                                           const SizedBox(height: 16),
                                           Text('No items available', style: TextStyle(color: Colors.grey.shade600, fontSize: 16)),
                                         ],
                                       ),
                                     )
                                   : ListView.builder(
                                       controller: _listScroll,
                                       padding: EdgeInsets.fromLTRB(16, 16, 16, _showEpisodeSelection ? 24 : 120),
                                       itemCount: (_showEpisodeSelection && _selectedItem != null) ? 1 : _paginatedItems.length,
                                       itemBuilder: (context, index) {
                                         if (_showEpisodeSelection && _selectedItem != null) {
                                           return _buildEpisodeCard(_selectedItem!, orange);
                                         }
                                         return _buildItemCard(_paginatedItems[index], orange, index);
                                       },
                                     ),
                    ),
                    // Clear search button at bottom when search is active
                    if (_showSearchActive && !_showEpisodeSelection && !_isLoading && _error == null)
                      Container(
                        margin: EdgeInsets.fromLTRB(dynamicPadding, 0, dynamicPadding, 8),
                        decoration: BoxDecoration(
                          border: Border.all(color: orange.withOpacity(0.3), width: 1.5),
                          borderRadius: BorderRadius.circular(12.0),
                        ),
                        child: Container(
                          decoration: BoxDecoration(
                            color: orange,
                            borderRadius: BorderRadius.circular(10.5),
                          ),
                          child: Row(
                            children: [
                              Expanded(
                                flex: 1,
                                child: ElevatedButton(
                                  onPressed: _goBack,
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
                                flex: 4,
                                child: ElevatedButton(
                                  onPressed: _clearSearch,
                                  style: ElevatedButton.styleFrom(
                                    backgroundColor: Colors.transparent,
                                    foregroundColor: Colors.white,
                                    padding: const EdgeInsets.symmetric(vertical: 22.5),
                                    shadowColor: Colors.transparent,
                                    elevation: 0,
                                  ),
                                  child: Text('Clear', style: AppTextStyles.buttonPrimary),
                                ),
                              ),
                            ],
                          ),
                        ),
                      ),
                  ],
                ),
                // Search FAB (left) at 3/4 height
                Positioned(
                  left: 16,
                  top: screenHeight * 0.75 - 28,
                  child: FloatingActionButton(
                    onPressed: _showSearchDialog,
                    backgroundColor: orange,
                    foregroundColor: Colors.white,
                    shape: const RoundedRectangleBorder(
                        borderRadius: BorderRadius.all(Radius.circular(16))),
                    child: const Icon(Icons.search),
                  ),
                ),
                // Close FAB (right) after the first page — same size/height as search
                if (_currentPage > 0)
                  Positioned(
                    right: 16,
                    top: screenHeight * 0.75 - 28,
                    child: FloatingActionButton(
                      heroTag: 'l3_close_cover',
                      onPressed: () {
                        if (Navigator.of(context).canPop()) {
                          Navigator.of(context).pop();
                        }
                      },
                      backgroundColor: orange,
                      foregroundColor: Colors.white,
                      shape: const RoundedRectangleBorder(
                          borderRadius: BorderRadius.all(Radius.circular(16))),
                      child: const Icon(Icons.close),
                    ),
                  ),
              ],
            );
          },
        ),
      ),
    );
  }

  String _abbreviationFor(String name) {
    const abbrevMap = {
      'Passport Application, Renewal & Replacement': 'PA',
      'KRA PIN Application & Tax Services': 'KT',
      'Birth Certificate': 'BC',
      'Driving Licence (New, Renewal, Endorsement)': 'DL',
      'National ID (Maisha Namba / Huduma Namba)': 'NI',
      'Business Name / Company Registration': 'BR',
      'Certificate of Good Conduct (Police Clearance)': 'CG',
      'Death Certificate': 'DC',
      'Marriage Certificate / Notice': 'MC',
      'Provisional Driving Licence': 'PL',
      'HELB Student Loan Application & Repayment': 'HS',
      'NHIF / SHA Registration & Services': 'NS',
      'Tax Compliance Certificate': 'TC',
      'Land Searches & Related Services': 'LS',
      'KNEC Results & Certificate Replacement': 'KR',
      'KUCCPS (University/College Placement)': 'KU',
      'Name Change / Correction': 'NC',
      'County Services (Business Permits, etc.)': 'CS',
      'Visa Application (e-Visa)': 'VA',
      'NGO / Society Registration': 'NR',
      'Foreign Nationals Registration (eFNS)': 'FN',
      'Temporary Permit / Special Pass': 'TP',
      'travelTicketing': 'TT',
    };
    return abbrevMap[name] ?? '';
  }

  String _offlineAgeLabel(DateTime at) {
    final d = DateTime.now().difference(at);
    if (d.inMinutes < 1) return 'moments ago';
    if (d.inMinutes < 60) return '${d.inMinutes}m ago';
    if (d.inHours < 24) return '${d.inHours}h ago';
    return '${d.inDays}d ago';
  }

  void _onItemsCacheChanged() {
    if (!mounted) return;
    final svc = ItemsCacheService.instance;
    if (_itemsCacheGeneration != svc.resetGeneration) {
      _itemsCacheGeneration = svc.resetGeneration;
      setState(() {
        _cachedItems = [];
        _servedFromCache = false;
        _itemsFetchedAt = null;
        _error = null;
        _currentPage = 0;
      });
      return;
    }
    // notifyListeners runs after revalidate sets isRevalidating=false.
    final cat = _lastCategoryFilter;
    if (cat != null && svc.recentlyUpdated.contains(cat)) {
      debugPrint('[L3] cache updated for $cat — reloading list');
      unawaited(_loadItems());
    } else if (_servedFromCache && svc.isOnline) {
      unawaited(_loadItems());
    }
  }

  /// Checkout needs the backend: the wallet debit and the magnet link both come
  /// from Chainz. Browsing works offline, buying cannot.
  /// Purchase needs chainz REST (balance debit), not Storj e2.
  /// ItemsCacheService.isOnline used to follow e2-only ConnectionService and
  /// blocked buys while wallet still showed hundreds of ST from chainz.
  /// Online preferred; offline purchase allowed when cached balance covers cost.
  Future<bool> _requireOnline({int? tokenCost}) async {
    if (ItemsCacheService.instance.isOnline) return true;
    try {
      final uri = Uri.parse('${AppConfig.baseUrl}/');
      final res = await http
          .get(uri, headers: AppConfig.defaultHeaders)
          .timeout(const Duration(seconds: 4));
      if (res.statusCode > 0 && res.statusCode < 600) return true;
    } catch (_) {}
    // Offline path: last known ST is enough for this buy.
    final bal = Wallet.instance.balance;
    if (tokenCost != null && bal >= tokenCost) {
      debugPrint('🛒 offline purchase allowed bal=$bal cost=$tokenCost');
      return true;
    }
    if (tokenCost == null && bal > 0) {
      // Item select before cost known — allow into detail; buy checks cost.
      return true;
    }
    if (mounted) {
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(
          content: Text(
            tokenCost != null
                ? 'Offline and cached balance ($bal ST) is below $tokenCost ST'
                : 'You are offline — open an item to buy with cached balance',
          ),
          backgroundColor: Colors.orange,
        ),
      );
    }
    return false;
  }

  void _handleItemSelect(L3Item item) async {
    if (!await _requireOnline()) return;
    if (!item.productionReady) {
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(content: Text('This item is coming soon and not yet available for purchase.'), backgroundColor: Colors.orange),
      );
      return;
    }
    // Prevent duplicate purchase: if this item already has a download record
    // (registerPending runs right after a successful purchase, keyed by
    // item.id), it was already bought -- never charge again regardless of
    // download state. The message differs on the exact (purchased AND
    // downloaded) pair: fully completed reads as "you own this", anything
    // still in flight (not started / downloading / paused / failed) points
    // the user at resuming it instead of implying it's sitting done.
    final existingRecord = TorrentDownloadService.instance.statusFor(item.id);
    if (existingRecord != null) {
      final owned = existingRecord.state == DownloadState.completed;
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(
          content: Text(
            owned
                ? 'You already own this item — find it in your downloads.'
                : 'You already purchased this item — resume the download from your downloads.',
          ),
          backgroundColor: Colors.blueGrey,
        ),
      );
      return;
    }
    final wallet = Wallet.instance;
    final itemPrice = item.price.toDouble();
    final itemTitle = item.name;

    String categoryValue;
    switch (widget.category) {
      case 'private':
        categoryValue = 'pr.physical_plus';
        break;
      case 'public':
        if (widget.serviceType.toLowerCase().contains('callback')) {
          categoryValue = 'pu.callback';
        } else {
          categoryValue = 'pu.physical_plus';
        }
        break;
      case 'entertainment':
        if (widget.serviceType.toLowerCase().contains('tv')) {
          categoryValue = 'ent.tv_shows';
        } else {
          categoryValue = 'ent.movies';
        }
        break;
      default:
        categoryValue = '${widget.category}.${widget.serviceType.toLowerCase().replaceAll(' ', '-')}';
    }

    if (widget.category == 'entertainment' && 
        widget.serviceType.toLowerCase().contains('tv') && 
        item.episodes != null && 
        item.episodes!.isNotEmpty) {
      setState(() {
        _selectedItem = item;
        _showEpisodeSelection = true;
        _selectedEpisodeIds.clear();
      });
      return;
    }

    if (wallet.balance < itemPrice) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(
            content: Text(
              'Not enough ST — need $itemPrice, you have ${wallet.balance.toInt()}. '
              'Adjust your M-Pesa amount, send to ${AppConfig.receivershipPhone}, '
              'then open Wallet → Reload.',
            ),
            backgroundColor: Colors.red,
            duration: const Duration(seconds: 5),
          ),
        );
      }
      return;
    }

    if (mounted) {
      showDialog(
        context: context,
        barrierDismissible: false,
        builder: (BuildContext context) {
          return Dialog(
            backgroundColor: Colors.transparent,
            child: Container(
              padding: const EdgeInsets.all(24),
              decoration: BoxDecoration(color: Colors.white, borderRadius: BorderRadius.circular(16)),
              child: Column(
                mainAxisSize: MainAxisSize.min,
                children: [
                  const CircularProgressIndicator(valueColor: AlwaysStoppedAnimation<Color>(Color(0xFFEC5D10)), strokeWidth: 4),
                  const SizedBox(height: 16),
                  Text('Processing purchase...', style: AppTextStyles.bodyLarge),
                ],
              ),
            ),
          );
        },
      );
    }

    try {
      final result = await wallet.purchaseItem(itemTitle, item.price, category: categoryValue);
      if (mounted) Navigator.of(context).pop();

      if (result != null && result['success'] == true) {
        final txnId = result['transaction_id']?.toString();
        // Cache the item's thumbnail against this transaction so the wallet
        // list can show it (the backend transactions payload has no image).
        savePurchaseImage(txnId, item.imageUrl);

        // Purchase confirmed - link this item to its magnet so the wallet
        // stream row's Download can find it; the torrent starts from there.
        if (item.magnetUri.isNotEmpty) {
          TorrentDownloadService.instance.registerPending(
            episodeId: item.id,
            itemName: item.name,
            magnetUri: item.magnetUri,
            transactionId: txnId,
            totalBytes: item.sizeBytes,
          );
        }

        if (mounted) {
          final itemForCheckout = {
            'title': item.name,
            'price': '${item.price} st',
            'description': item.description,
            'imageUrl': item.imageUrl,
            'transaction_id': result['transaction_id'],
            'itemType': 'l3_item',
            'category': categoryValue,
          };
          Navigator.push(context, MaterialPageRoute(builder: (context) => Page3(itemForPayment: itemForCheckout)));
        }
      } else {
        if (mounted) {
          ScaffoldMessenger.of(context).showSnackBar(
            const SnackBar(content: Text('Purchase failed. Please try again.'), backgroundColor: Colors.red),
          );
        }
      }
    } catch (e) {
      if (mounted) Navigator.of(context).pop();
      debugPrint('Purchase error: $e');
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(content: Text('Error: ${e.toString()}'), backgroundColor: Colors.red),
        );
      }
    }
  }

  // Episodes may not carry their own price (shows priced before per-episode
  // pricing existed) -- fall back to the show's own price in that case.
  int _epPrice(L3Episode ep) => ep.price ?? _selectedItem?.price ?? 0;

  void _toggleEpisodeSelection(String episodeId) {
    setState(() {
      if (_selectedEpisodeIds.contains(episodeId)) {
        _selectedEpisodeIds.remove(episodeId);
      } else {
        _selectedEpisodeIds.add(episodeId);
      }
    });
  }

  void _purchaseSelectedEpisodes() async {
    if (_selectedItem == null) return;
    if (!await _requireOnline()) return;
    if (!_selectedItem!.productionReady) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          const SnackBar(content: Text('This item is not yet available for purchase.'), backgroundColor: Colors.orange),
        );
      }
      return;
    }
    
    final wallet = Wallet.instance;
    final selectedCount = _selectedEpisodeIds.length;
    final selectedEps = _selectedItem!.episodes!
        .where((e) => _selectedEpisodeIds.contains(e.id))
        .toList();
    final totalPrice = selectedEps.fold<int>(0, (sum, e) => sum + _epPrice(e));

    if (wallet.balance < totalPrice) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(
            content: Text(
              'Not enough ST — need $totalPrice, you have ${wallet.balance.toInt()}. '
              'Adjust your M-Pesa amount, send to ${AppConfig.receivershipPhone}, '
              'then open Wallet → Reload.',
            ),
            backgroundColor: Colors.red,
            duration: const Duration(seconds: 5),
          ),
        );
      }
      return;
    }

    String categoryValue = 'ent.tv_shows';
    
    if (mounted) {
      showDialog(
        context: context,
        barrierDismissible: false,
        builder: (BuildContext context) {
          return Dialog(
            backgroundColor: Colors.transparent,
            child: Container(
              padding: const EdgeInsets.all(24),
              decoration: BoxDecoration(color: Colors.white, borderRadius: BorderRadius.circular(16)),
              child: Column(
                mainAxisSize: MainAxisSize.min,
                children: [
                  const CircularProgressIndicator(valueColor: AlwaysStoppedAnimation<Color>(Color(0xFFEC5D10)), strokeWidth: 4),
                  const SizedBox(height: 16),
                  Text('Processing purchase...', style: AppTextStyles.bodyLarge),
                ],
              ),
            ),
          );
        },
      );
    }

    try {
      final selectedTitles = selectedEps.map((e) => e.title).join(', ');

      Map<String, dynamic>? lastResult;
      int successCount = 0;

      for (final ep in selectedEps) {
        // Skip episodes already purchased (have a download record) so a
        // re-selection can't double-charge for the same episode.
        if (TorrentDownloadService.instance.statusFor(ep.id) != null) {
          continue;
        }
        final epItemName = '${_selectedItem!.name} - ${ep.title}';
        final epResult = await wallet.purchaseItem(
          epItemName,
          _epPrice(ep),
          category: categoryValue,
          episodes: [ep.id],
        );
        if (epResult != null && epResult['success'] == true) {
          successCount++;
          lastResult = epResult;

          // Cache the show's thumbnail against this episode's transaction so
          // the wallet list can show it (the backend payload has no image).
          savePurchaseImage(epResult['transaction_id']?.toString(), _selectedItem!.imageUrl);

          // Purchase confirmed - link this episode to its magnet so its
          // wallet stream row can download it (notStarted -> downloading ->
          // completed/failed). The picker itself only shows the status.
          if (ep.magnetUri.isNotEmpty) {
            TorrentDownloadService.instance.registerPending(
              episodeId: ep.id,
              itemName: epItemName,
              magnetUri: ep.magnetUri,
              transactionId: epResult['transaction_id']?.toString(),
              totalBytes: ep.sizeBytes ?? _selectedItem?.sizeBytes,
            );
          }
        }
      }

      if (mounted) Navigator.of(context).pop();

      if (successCount > 0) {
        if (mounted) {
          final savedItem = _selectedItem;
          setState(() {
            _showEpisodeSelection = false;
            _selectedItem = null;
            _selectedEpisodeIds.clear();
          });
          final itemForCheckout = {
            'title': '${savedItem?.name} ($successCount episodes)',
            'price': '$totalPrice st',
            'description': 'Selected episodes: $selectedTitles (each purchased as a separate transaction, priced individually)',
            'imageUrl': savedItem?.imageUrl,
            'transaction_id': lastResult?['transaction_id'],
            'itemType': 'l3_item_episodes',
            'category': categoryValue,
          };
          Navigator.push(context, MaterialPageRoute(builder: (context) => Page3(itemForPayment: itemForCheckout)));
        }
      } else {
        if (mounted) {
          ScaffoldMessenger.of(context).showSnackBar(
            const SnackBar(content: Text('Purchase failed. Please try again.'), backgroundColor: Colors.red),
          );
        }
      }
    } catch (e) {
      if (mounted) Navigator.of(context).pop();
      debugPrint('Purchase error: $e');
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(content: Text('Error: ${e.toString()}'), backgroundColor: Colors.red),
        );
      }
    }
  }

  static const List<Color> _callbackBgColors = [
    Color(0xFFE8F5E9),
    Color(0xFFE3F2FD),
    Color(0xFFFFF3E0),
    Color(0xFFF3E5F5),
    Color(0xFFE0F7FA),
    Color(0xFFFFF8E1),
    Color(0xFFFBE9E7),
    Color(0xFFE8EAF6),
  ];

  Widget _buildInitialsSquare(Color orange, String label, int index) {
    final bgColor = _callbackBgColors[index % _callbackBgColors.length];
    return Container(
      decoration: BoxDecoration(color: bgColor, borderRadius: BorderRadius.circular(12)),
      alignment: Alignment.center,
      child: Container(
        width: 70,
        height: 70,
        decoration: const BoxDecoration(shape: BoxShape.circle, color: Colors.white),
        child: Center(
          child: Text(label, style: TextStyle(color: orange, fontWeight: FontWeight.bold, fontSize: 24)),
        ),
      ),
    );
  }


  Widget _posterPriceSeriesChip(L3Item item, Color orange) {
    final isTv = (item.episodes != null && item.episodes!.isNotEmpty) ||
        widget.title.toLowerCase().contains('tv') ||
        widget.serviceType.toLowerCase().contains('tv') ||
        widget.category.toLowerCase().contains('tv');
    final epCount = item.episodes?.length ?? 0;
    String series;
    if (!isTv) {
      series = 'Movie';
    } else if (epCount == 0) {
      series = 'Series';
    } else {
      final seasons = <int>{};
      for (final ep in item.episodes!) {
        final parsed = EpisodeId.parse(ep.id);
        if (parsed != null) seasons.add(parsed.season);
      }
      final tags = (seasons.toList()..sort()).map((s) => 'S$s').join(' ');
      // Once the season tags are there they already say it is a series, so the
      // word in front of them is dead weight: amount, then the list.
      // Kept only when there are no tags to carry that meaning.
      series = tags.isEmpty
          ? 'Series · $epCount eps'
          : '$tags · $epCount eps';
    }
    final price = item.price <= 0 ? 'Free' : '${item.price} ST';
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 5),
      decoration: BoxDecoration(
        color: Colors.black.withValues(alpha: 0.72),
        borderRadius: BorderRadius.circular(8),
      ),
      child: Text(
        '$price · $series',
        maxLines: 1,
        overflow: TextOverflow.ellipsis,
        style: const TextStyle(
          color: Colors.white,
          fontSize: 17, // was 14, +20%
          fontWeight: FontWeight.w600,
          height: 1.15,
        ),
      ),
    );
  }

  Widget _buildItemCard(L3Item item, Color orange, int index) {
    final bool isCallback = widget.category == 'public' &&
        widget.serviceType.toLowerCase().contains('callback');
    final bool showAbbreviation = isCallback;
    final String label = showAbbreviation ? _abbreviationFor(item.name) : '';

    return Container(
      margin: const EdgeInsets.only(bottom: 16),
      decoration: BoxDecoration(
        color: Colors.white,
        borderRadius: BorderRadius.circular(16),
        boxShadow: [BoxShadow(color: Colors.black.withValues(alpha: 0.05), blurRadius: 10, offset: const Offset(0, 2))],
      ),
      child: Padding(
        padding: const EdgeInsets.all(12),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            AspectRatio(
              aspectRatio: widget.category == 'entertainment' ? 2/3 : 1,
              child: Container(
                decoration: BoxDecoration(
                  color: Colors.grey.shade100,
                  borderRadius: BorderRadius.circular(12),
                  border: Border.all(color: Colors.grey.shade200),
                ),
                child: showAbbreviation && label.isNotEmpty
                    ? _buildInitialsSquare(orange, label, index)
                    : Stack(
                        fit: StackFit.expand,
                        children: [
                          if (item.imageUrl != null)
                            ClipRRect(
                              borderRadius: BorderRadius.circular(12),
                              child: CachedNetworkImage(
                                cacheManager: PosterCache.instance,
                                useOldImageOnUrlChange: true,
                                imageUrl: item.imageUrl!,
                                fit: BoxFit.cover,
                                placeholder: (context, url) => Container(
                                  color: Colors.grey.shade100,
                                  child: const Center(
                                    child: SizedBox(
                                      width: 24,
                                      height: 24,
                                      child: CircularProgressIndicator(strokeWidth: 2),
                                    ),
                                  ),
                                ),
                                // Report WHY, instead of swallowing it. This
                                // card has been showing a grey icon all day
                                // while the identical poster rendered in the
                                // cover view seconds earlier and an audit of
                                // all 224 objects returned 224/224 present --
                                // so the URL is fetchable and the failure is
                                // on this side. The error has been in hand
                                // the whole time and was being discarded,
                                // which is why three separate theories
                                // (missing objects, a migration gap, cache
                                // eviction) were all guesses. It now reaches
                                // /api/v1/diag.
                                errorWidget: (context, url, error) {
                                  PosterCache.noteFailure(url, error);
                                  return const Center(
                                    child: Icon(Icons.image_not_supported,
                                        color: Colors.grey),
                                  );
                                },
                                memCacheWidth: 400,
                                memCacheHeight:
                                    widget.category == 'entertainment' ? 600 : 400,
                              ),
                            )
                          else
                            const Center(
                              child: Icon(Icons.image_outlined, color: Colors.grey, size: 32),
                            ),
                          // Price + series on poster, bottom-left
                          Positioned(
                            left: 8,
                            bottom: 8,
                            right: 8,
                            child: Align(
                              alignment: Alignment.bottomLeft,
                              child: _posterPriceSeriesChip(item, orange),
                            ),
                          ),
                        ],
                      ),
              ),
            ),
            const SizedBox(height: 12),
            Text(item.name, style: AppTextStyles.cardTitle, maxLines: 2, overflow: TextOverflow.ellipsis),
            const SizedBox(height: 6),
            Text(item.description, style: AppTextStyles.bodySmall, maxLines: 3, overflow: TextOverflow.ellipsis),
            const SizedBox(height: 16),
            if (item.productionReady)
              Center(
                child: SizedBox(
                  width: MediaQuery.of(context).size.width * 0.9,
                  child: ElevatedButton(
                    onPressed: () => _handleItemSelect(item),
                    style: ElevatedButton.styleFrom(
                      backgroundColor: orange,
                      foregroundColor: Colors.white,
                      padding: const EdgeInsets.symmetric(vertical: 22.5),
                      shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(12)),
                    ),
                    child: Text('Purchase', style: AppTextStyles.buttonPrimary),
                  ),
                ),
              )
            else
              Center(
                child: SizedBox(
                  width: MediaQuery.of(context).size.width * 0.9,
                  child: ElevatedButton(
                    onPressed: null,
                    style: ElevatedButton.styleFrom(
                      backgroundColor: Colors.grey.shade300,
                      foregroundColor: Colors.grey.shade600,
                      padding: const EdgeInsets.symmetric(vertical: 22.5),
                      shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(12)),
                    ),
                    child: Text('Coming Soon', style: AppTextStyles.buttonPrimary),
                  ),
                ),
              ),
          ],
        ),
      ),
    );
  }



  Widget _buildEpisodeCard(L3Item item, Color orange) {
    final selectedCount = _selectedEpisodeIds.length;
    final episodes = List<L3Episode>.from(item.episodes ?? [])
      ..sort((a, b) => EpisodeId.compare(a.id, b.id));
    final episodePrices = episodes.map(_epPrice).toList();
    final minPrice = episodePrices.isEmpty ? item.price : episodePrices.reduce((a, b) => a < b ? a : b);
    final maxPrice = episodePrices.isEmpty ? item.price : episodePrices.reduce((a, b) => a > b ? a : b);
    final priceSubtitle = minPrice == maxPrice ? '$minPrice ST per episode' : '$minPrice-$maxPrice ST per episode';
    final totalPrice = episodes
        .where((e) => _selectedEpisodeIds.contains(e.id))
        .fold<int>(0, (sum, e) => sum + _epPrice(e));

    // Button stack height reference (from the [<-, Purchase] bar divider)
    const double _buttonStackHeight = 58.0;
    // Thumbnail size: 1.5x the button stack height as requested
    const double _episodeThumbSize = _buttonStackHeight * 1.5; // 87.0

    return Container(
      margin: const EdgeInsets.only(bottom: 16),
      decoration: BoxDecoration(
        color: Colors.white,
        borderRadius: BorderRadius.circular(16),
        boxShadow: [BoxShadow(color: Colors.black.withValues(alpha: 0.05), blurRadius: 10, offset: const Offset(0, 2))],
      ),
      child: Padding(
        padding: const EdgeInsets.all(12),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            // Title block - centered (title + price per item)
            Center(
              child: Column(
                mainAxisSize: MainAxisSize.min,
                children: [
                  Text(
                    item.name,
                    style: AppTextStyles.cardTitle,
                    maxLines: 2,
                    overflow: TextOverflow.ellipsis,
                    textAlign: TextAlign.center,
                  ),
                  const SizedBox(height: 2),
                  // Select-episode interface label (same copy as the L2
                  // Movies/TV Shows subtitles).
                  const Text('rent and stream', style: TextStyle(fontSize: 11, color: Colors.black45)),
                  const SizedBox(height: 2),
                  Text(priceSubtitle, style: TextStyle(fontSize: 12, color: orange, fontWeight: FontWeight.w600)),
                ],
              ),
            ),
            const SizedBox(height: 10),

            // Episode listing (constrained height so it fits as a card in the listing)
            // Increased height because thumbnails are now larger (1.5x button stack)
            Container(
              height: 440,
              decoration: BoxDecoration(
                // Match wallet list surface (light page, grey shells on rows).
                color: const Color(0xFFF7F4F0),
                borderRadius: BorderRadius.circular(12),
              ),
              child: episodes.isEmpty
                  ? Center(child: Text('No episodes available', style: AppTextStyles.bodyMedium))
                  : ListView.builder(
                      padding: const EdgeInsets.all(8),
                      itemCount: episodes.length,
                      itemBuilder: (context, index) {
                        final episode = episodes[index];
                        final isSelected = _selectedEpisodeIds.contains(episode.id);
                        // Surface card: white fill + hairline grey border +
                        // soft shadow, so each entry reads as a small panel
                        // extruded off the cream episodes surface instead of a
                        // flat rectangle painted onto it.
                        // Wallet-style transaction row: grey shell + beige card +
                        // thumb label + title/desc + ST badge (1:1 with stream list).
                        final unit = _epPrice(episode);
                        final download = TorrentDownloadService.instance.statusFor(episode.id);
                        String badge;
                        double? progress;
                        if (download == null) {
                          final showKsh = _priceShowKsh.contains(episode.id);
                          if (showKsh) {
                            final ksh = (unit / AppConfig.mintRate);
                            badge = ksh == ksh.roundToDouble()
                                ? '${ksh.toInt()} KSh'
                                : '${ksh.toStringAsFixed(0)} KSh';
                          } else {
                            badge = '$unit ST';
                          }
                        } else {
                          switch (download.state) {
                            case DownloadState.downloading:
                              final pct = (download.progress.clamp(0.0, 1.0) * 100)
                                  .toStringAsFixed(0);
                              badge = '$pct%';
                              progress = download.progress.clamp(0.0, 1.0);
                              break;
                            case DownloadState.paused:
                              badge = 'Paused';
                              break;
                            case DownloadState.completed:
                              badge = 'Owned';
                              break;
                            case DownloadState.failed:
                              badge = 'Retry';
                              break;
                            case DownloadState.notStarted:
                              badge = 'Owned';
                              break;
                          }
                        }
                        final desc = (episode.description.isNotEmpty &&
                                !episode.description.startsWith('magnet:'))
                            ? episode.description
                            : (isSelected ? 'Selected · rent and stream' : 'Tap to select');
                        return Container(
                          margin: const EdgeInsets.symmetric(vertical: 6),
                          padding: const EdgeInsets.all(10),
                          decoration: BoxDecoration(
                            color: const Color(0xFFDADADA),
                            borderRadius: BorderRadius.circular(20),
                            border: isSelected
                                ? Border.all(color: orange, width: 1.5)
                                : null,
                          ),
                          child: Material(
                            color: const Color(0xFFF5EDE4),
                            borderRadius: BorderRadius.circular(16),
                            child: InkWell(
                              borderRadius: BorderRadius.circular(16),
                              onTap: () => _toggleEpisodeSelection(episode.id),
                              child: Padding(
                                padding: const EdgeInsets.all(14),
                                child: IntrinsicHeight(
                                  child: Row(
                                    crossAxisAlignment: CrossAxisAlignment.start,
                                    children: [
                                      Column(
                                        mainAxisSize: MainAxisSize.min,
                                        children: [
                                          ClipRRect(
                                            borderRadius: BorderRadius.circular(12),
                                            child: item.imageUrl != null
                                                ? CachedNetworkImage(
                                                    cacheManager: PosterCache.instance,
                                                    useOldImageOnUrlChange: true,
                                                    imageUrl: item.imageUrl!,
                                                    width: 56,
                                                    height: 56,
                                                    fit: BoxFit.cover,
                                                    placeholder: (c, u) => Container(
                                                      width: 56,
                                                      height: 56,
                                                      color: Colors.grey.shade200,
                                                    ),
                                                    errorWidget: (c, u, e) => Container(
                                                      width: 56,
                                                      height: 56,
                                                      color: Colors.grey.shade300,
                                                      child: const Icon(Icons.tv, size: 22),
                                                    ),
                                                  )
                                                : Container(
                                                    width: 56,
                                                    height: 56,
                                                    color: Colors.grey.shade300,
                                                    child: const Icon(Icons.tv, size: 22),
                                                  ),
                                          ),
                                          const SizedBox(height: 6),
                                          SizedBox(
                                            width: 56,
                                            child: Text(
                                              isSelected ? 'Selected' : 'Episode',
                                              textAlign: TextAlign.center,
                                              maxLines: 1,
                                              overflow: TextOverflow.ellipsis,
                                              style: TextStyle(
                                                fontSize: 10,
                                                color: isSelected ? orange : Colors.black54,
                                                fontWeight: FontWeight.w600,
                                              ),
                                            ),
                                          ),
                                        ],
                                      ),
                                      const SizedBox(width: 12),
                                      Expanded(
                                        child: Column(
                                          crossAxisAlignment: CrossAxisAlignment.start,
                                          children: [
                                            Text(
                                              '${episode.id}  ·  ${episode.title}',
                                              maxLines: 1,
                                              overflow: TextOverflow.ellipsis,
                                              style: const TextStyle(
                                                fontSize: 15,
                                                fontWeight: FontWeight.w700,
                                                color: Colors.black87,
                                              ),
                                            ),
                                            const SizedBox(height: 4),
                                            Text(
                                              desc,
                                              maxLines: 2,
                                              overflow: TextOverflow.ellipsis,
                                              style: TextStyle(
                                                fontSize: 12,
                                                color: Colors.grey.shade600,
                                                height: 1.25,
                                              ),
                                            ),
                                            if (progress != null) ...[
                                              const SizedBox(height: 10),
                                              ClipRRect(
                                                borderRadius: BorderRadius.circular(2),
                                                child: LinearProgressIndicator(
                                                  value: progress,
                                                  minHeight: 4,
                                                  backgroundColor: const Color(0xFFE8DFD6),
                                                  valueColor:
                                                      AlwaysStoppedAnimation<Color>(orange),
                                                ),
                                              ),
                                            ],
                                          ],
                                        ),
                                      ),
                                      const SizedBox(width: 10),
                                      Center(
                                        child: GestureDetector(
                                          onTap: download == null
                                              ? () => setState(() {
                                                    if (_priceShowKsh.contains(episode.id)) {
                                                      _priceShowKsh.remove(episode.id);
                                                    } else {
                                                      _priceShowKsh.add(episode.id);
                                                    }
                                                  })
                                              : null,
                                          child: Container(
                                          width: 52,
                                          height: 52,
                                          alignment: Alignment.center,
                                          decoration: const BoxDecoration(
                                            color: Color(0xFFEC5D10),
                                            shape: BoxShape.circle,
                                          ),
                                          child: Text(
                                            badge,
                                            textAlign: TextAlign.center,
                                            style: const TextStyle(
                                              color: Colors.white,
                                              fontSize: 11,
                                              fontWeight: FontWeight.w800,
                                              height: 1.1,
                                            ),
                                          ),
                                        ),
                                        ),
                                      ),
                                    ],
                                  ),
                                ),
                              ),
                            ),
                          ),
                        );
                      },
                    ),
            ),

            const SizedBox(height: 10),

            // Total tally - same visual height/weight as original purchase area in tv_show cards
            Container(
              padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 11),
              decoration: BoxDecoration(
                color: Colors.grey.shade50,
                borderRadius: BorderRadius.circular(8),
                border: Border.all(color: Colors.grey.shade200),
              ),
              child: Row(
                mainAxisAlignment: MainAxisAlignment.spaceBetween,
                children: [
                  Text('Total:', style: AppTextStyles.buttonSecondary),
                  Text('$selectedCount selected = $totalPrice ST', style: TextStyle(fontSize: 14, fontWeight: FontWeight.bold, color: orange)),
                ],
              ),
            ),

            const SizedBox(height: 10),

            // Button group [<-, Purchase] - exact same height as original Purchase button in tv_show item cards (vertical: 22.5)
            Container(
              decoration: BoxDecoration(
                border: Border.all(color: orange.withOpacity(0.3), width: 1.5),
                borderRadius: BorderRadius.circular(12.0),
              ),
              child: Container(
                decoration: BoxDecoration(
                  color: orange,
                  borderRadius: BorderRadius.circular(10.5),
                ),
                child: Row(
                  children: [
                    Expanded(
                      flex: 1,
                      child: ElevatedButton(
                        onPressed: () {
                          setState(() {
                            _showEpisodeSelection = false;
                            _selectedItem = null;
                            _selectedEpisodeIds.clear();
                          });
                        },
                        style: ElevatedButton.styleFrom(
                          backgroundColor: Colors.transparent,
                          foregroundColor: Colors.white,
                          padding: const EdgeInsets.symmetric(vertical: 22.5),
                          shadowColor: Colors.transparent,
                          elevation: 0,
                        ),
                        child: const Icon(Icons.arrow_back, color: Colors.white, size: 20),
                      ),
                    ),
                    Container(
                      width: 3.0,
                      height: 58.0,
                      color: Colors.white.withOpacity(0.9),
                      margin: const EdgeInsets.symmetric(horizontal: 2.0),
                    ),
                    Expanded(
                      flex: 4,
                      child: ElevatedButton(
                        onPressed: selectedCount > 0 ? _purchaseSelectedEpisodes : null,
                        style: ElevatedButton.styleFrom(
                          backgroundColor: Colors.transparent,
                          foregroundColor: Colors.white,
                          padding: const EdgeInsets.symmetric(vertical: 22.5),
                          shadowColor: Colors.transparent,
                          elevation: 0,
                        ),
                        child: Text(
                          selectedCount > 0 ? 'Purchase' : 'Select episodes',
                          style: const TextStyle(fontSize: 15, fontWeight: FontWeight.w600),
                        ),
                      ),
                    ),
                  ],
                ),
              ),
            ),
          ],
        ),
      ),
    );
  }
}