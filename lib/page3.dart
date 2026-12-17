import 'dart:async'; // 👈 Needed for Timer
import 'dart:convert'; // 👈 Import for jsonDecode
import 'dart:io';
import 'dart:math' as math;
import 'dart:typed_data';
import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart'; // 👈 Main Flutter material import
import 'package:flutter/services.dart';
import 'package:flutter/gestures.dart'; // PointerDeviceKind (mouse-drag for PageView)
import 'package:path_provider/path_provider.dart';
import 'package:cached_network_image/cached_network_image.dart';
import 'package:google_fonts/google_fonts.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:http/http.dart' as http;
import 'package:geolocator/geolocator.dart'; // TAC redeem: best-effort lat/lon
import 'config/app_config.dart';
import 'wallet.dart';
import 'activation_manager.dart';
import 'store.dart';
import 'services/mining_rate_service.dart';
import '../models/mpesa_receipt.dart';
import 'services/receipt_service.dart';
// import 'page8.dart'; // Deleted - zap/delivery pages removed
import 'services/connection_service.dart';
import 'widgets/wallet_status_card.dart'; // NEW: Wallet status card import
import 'services/platform_channels.dart'; // SMS scan for reload flow
import 'services/session_manager.dart'; // NEW: Session manager for wallet status
import 'services/torrent_download_service.dart';
import 'services/tv_remote_service.dart';
import 'services/display_streaming_service.dart';
import 'services/dial_service.dart';
import 'services/chain_client.dart';
import 'services/device_registration_service.dart';
import 'services/auth_service.dart';
import 'micro-server.dart';
import 'widgets/micro_server_status.dart';
import 'widgets/wowzee_service_help.dart';
import 'services/tv_stage.dart';
import 'services/tv_probe_service.dart';
import 'widgets/tv_trackpad.dart';
import 'services/handshake_logger.dart';
import 'services/admin_sms_reconciler.dart';
import 'services/delivery_call_service.dart';
import 'services/app_update_service.dart';
import 'services/mpv_video_controller.dart';
import 'package:audioplayers/audioplayers.dart';
import 'package:video_player/video_player.dart';
import 'package:open_file/open_file.dart';
import 'package:permission_handler/permission_handler.dart';
import 'package:device_info_plus/device_info_plus.dart';
import 'theme/app_text_styles.dart';

/// Stream-page scan. Idle is the wallet card. Scan opens the face.
enum _ScanStep {
  idle,
  choose,
  phone,
  staging,
  permit,
  sending,
  done,
  display,
  pair,
  surface,
}

/// Process on the landing glass. First save is the number. After that, the
/// message. Nothing opens a sheet — the keys land on the card.
/// Wallet reload on the landing card, three phases:
///   number  -- register the paying number (once)
///   sms     -- no typing: copy the M-Pesa message, tap Paste & load
///   confirm -- look up the backend's two-way match; prompt the receiver
///              side while it is still pending
enum _LandCapture { none, choose, number, sms, tac, confirm }

class Page3 extends StatefulWidget {
  final Map<String, dynamic>? itemForPayment;

  /// Which horizontal page to open on: 0 = Regular, 1 = Streaming.
  /// The Layer-2 "Display" action uses 1 so entertainment lands directly on
  /// the streaming list and its Scan / Install app / Launch app button.
  final int initialPage;

  const Page3({super.key, this.itemForPayment, this.initialPage = 0});

  @override
  State<Page3> createState() => _Page3State();
}

class _Page3State extends State<Page3> with WidgetsBindingObserver {
  // ------------------------------------------------------------------
  // Test media seed.
  //
  // Every wallet shows exactly one seeded transaction: Big Buck Bunny at
  // 0 ST under ent.movies. It exists so the torrent download -> stream ->
  // paired-TV path can be exercised whether or not the backend has any
  // movie rows, and whether or not the backend is reachable at all.
  //
  // Deliberately SYNTHETIC: it is prepended in memory on every load and is
  // never written to the transactions table and never sent to Chainz, so it
  // cannot pollute real wallet history or a backend reconciliation. The
  // matching download record IS persisted, because the Download/Play buttons
  // resolve through TorrentDownloadService by transaction id.
  //
  // Big Buck Bunny (c) Blender Foundation, CC BY 3.0.
  // ------------------------------------------------------------------
  static const String kTestMovieTxnId = 'test_bbb_movie';
  static const String kTestMovieName = 'Big Buck Bunny';
  static const String kTestMovieMagnet =
      'magnet:?xt=urn:btih:C9E15763F722F23E98A29DECDFAE341B98D53056'
      '&dn=Big+Buck+Bunny'
      '&tr=udp://tracker.opentrackr.org:1337/announce'
      '&tr=udp://tracker.leechers-paradise.org:6969'
      '&tr=udp://tracker.coppersurfer.tk:6969'
      '&tr=udp://explodie.org:6969'
      '&tr=wss://tracker.btorrent.xyz'
      '&tr=wss://tracker.openwebtorrent.com';

  Tx get _testMovieTx => Tx(
    clientDeviceId: -1, // synthetic: never persisted to the local DB
    type: 'item_purchase',
    amount: 0,
    transactionId: kTestMovieTxnId,
    item: kTestMovieName,
    category: 'ent.movies',
    createdAt: DateTime.now().toUtc().toIso8601String(),
  );

  /// Prepends the seed unless the list already carries it.
  List<Tx> _withTestMovie(List<Tx> list) {
    if (list.any((t) => t.transactionId == kTestMovieTxnId)) return list;
    return [_testMovieTx, ...list];
  }

  /// Gives the seed a download record so Download/Play resolve normally.
  /// registerPending is idempotent, so repeated calls are harmless.
  Future<void> _seedTestMovieDownload() async {
    try {
      // Must run AFTER persisted records are loaded. init() populates the
      // service's in-memory map from SQLite; seeding first made
      // registerPending see an empty map, take its "new record" branch, and
      // overwrite a completed download with a fresh notStarted row -- so a
      // finished file was lost every time the app was killed and reopened.
      // init() is idempotent, so awaiting it here is safe and cheap.
      await TorrentDownloadService.instance.init();
      await TorrentDownloadService.instance.registerPending(
        episodeId: kTestMovieTxnId,
        itemName: kTestMovieName,
        magnetUri: kTestMovieMagnet,
        transactionId: kTestMovieTxnId,
      );
    } catch (e) {
      debugPrint('[page3] could not seed test movie download: $e');
    }
  }

  List<Tx> transactions = [];
  List<Payment> payments = [];
  Map<String, String> _purchaseImages =
      {}; // transaction_id -> item image url, for Purchase rows
  String currentStatus = 'Ready';
  String _walletStatus = 'inactive';
  bool _authActive = false; // auth/health/wallet balances (chainz3 REST)
  bool _storeActive = false; // catalogues/transactions access (chainz3 REST)
  bool _chainActive = false; // mirrors _authActive (green = auth/health/wallet)
  Timer? _indicatorTimer;
  // Regular / Streaming horizontal swipe pages (see
  // product_backlog.md #4). Streaming owns ent.movies/ent.tv_shows content
  // exclusively -- Regular excludes it so nothing appears in both lists.
  late final PageController _pageController = PageController(
    initialPage: widget.initialPage,
  );
  late int _currentPage = widget.initialPage;
  // Setup row (Streaming page, garage mode): "paired" = a second device
  // completed the /share handshake this session. Polled from the local
  // microserver's /share-session endpoint -- the same signal a browser
  // sees -- rather than reaching into micro-server.dart's private state.
  // See sprint_burst_display_streaming_garage_20260708.md.
  bool _displayPaired = false;
  // "Untangle": the user dropped the display link because the kiosk TV wasn't
  // coming up, so titles play on the phone again. While set, the passive
  // re-adoption paths (mDNS advert, kiosk HTTP probe, display-target listener)
  // do NOT silently re-bind the dead kiosk -- which is why the only way out
  // used to be disconnecting Wi-Fi. Cleared the moment the user scans for a
  // display again, or a fresh /share handshake owns the target.
  bool _displayUntangled = false;
  // Phone-local Play. The scan face replaces this card while a side is chosen.
  // Second wallet display card is 20% taller than the 160px wallet card.
  static const double _streamCardH = 192;
  // Wallet hero height — 10% under the prior 230 (192*1.2).
  static const double _walletCardH = 207; // 230 * 0.9
  _ScanStep _scanStep = _ScanStep.idle;
  String _scanLine = 'pick a side';
  int _scanSent = 0;
  int _scanTotal = 0;
  Timer? _scanPoll;

  // Display route, run entirely on the hero card (the black scan sheet is
  // gone): probe → Pair → code typed on the card → remote connects →
  // trackpad. See _startCardPairing().
  bool _displayProbing = false;
  DiscoveredTv? _pairTarget;
  StreamSubscription<String>? _pairEventsSub;
  Timer? _pairDeadline;
  bool _pairAwaitingCode = false;
  bool _pairBusy = false;
  int _pairError = 0;
  final TextEditingController _pairInput = TextEditingController();
  final FocusNode _pairFocus = FocusNode();

  // Developer mode on the TV, watched live while the Pair step is up: a TCP
  // connect to network ADB (:5555) every 3s. A bare connect does not start
  // the ADB handshake, so the TV shows no "allow debugging?" prompt. Only
  // the instruction line uses it -- the remote itself stays on the v2 stack.
  static const String _kPairPrompt =
      'tap Pair, then type the code the TV shows';
  // Shown in turn while probing. Budget Android-TV boxes (Vitron/"SMART_TV"
  // and the like) have no AOSP "Developer options / Build ×7" menu at all --
  // just Settings › Common / Accounts / System Info -- so we do NOT send the
  // user hunting a menu that isn't there. These are true for any box; the
  // extra system-wide keys light up by themselves if the TV exposes ADB.
  static const List<String> _kProbeHints = [
    'keep the TV on the Wowzee screen',
    'phone and TV on the same Wi-Fi',
    'looking for your TV…',
  ];
  Timer? _probeHintTimer;
  Duration? _localSeekTarget;
  // Restart-help card: titles the user already closed it for (this session).
  final Set<String> _restartHelpDismissed = {};
  String? _walletFadeMsg;
  double _walletFadeOpacity = 0;

  void _onTxnHelpNotice() {
    final busy = TxnSurfaceHelpNotice.downloadBusy.value;
    if (busy != null) {
      _showWalletFade('One download at a time · "${busy.title}"');
      TxnSurfaceHelpNotice.clearDownloadBusy();
    }
    if (mounted) setState(() {});
  }

  void _showWalletFade(String msg) {
    _walletFadeMsg = msg;
    _walletFadeOpacity = 1;
    if (mounted) setState(() {});
    Future.delayed(const Duration(milliseconds: 2800), () {
      if (!mounted) return;
      setState(() => _walletFadeOpacity = 0);
    });
    Future.delayed(const Duration(milliseconds: 3600), () {
      if (!mounted) return;
      if (_walletFadeOpacity == 0) setState(() => _walletFadeMsg = null);
    });
  }

  void _maybeFadeRestartHelp() {
    final d = _restartHelpFor();
    if (d == null) return;
    if (_restartHelpDismissed.contains(d.episodeId)) return;
    _restartHelpDismissed.add(d.episodeId);
    _showWalletFade(
      '"${d.itemName}" won\'t restart · stop Wowzee, then open again',
    );
  }

  int _probeHint = 0;
  // Every screen the last scan found; the chip cycles through them.
  List<DiscoveredTv> _displayChoices = const [];
  Timer? _adbProbeTimer;
  String? _adbHost;
  bool? _adbOpen;
  bool _adbProbing = false;

  // Hosts that may be a Wowzee kiosk: the last display used (persisted), and
  // whoever last completed the share handshake. Asked directly over HTTP so
  // "Play on display" doesn't depend on mDNS, which many routers drop.
  static const _kLastDisplayHost = 'last_display_host';
  final Set<String> _kioskCandidates = {};
  Timer? _kioskProbeTimer;
  bool _kioskProbing = false;

  _LandCapture _landCapture = _LandCapture.none;
  final TextEditingController _landInput = TextEditingController();
  final FocusNode _landFocus = FocusNode();
  String _landGuide = 'Load · SMS or TAC';
  bool _landBusy = false;
  // Phase 3: the pasted payment's ref, and the resolve poll.
  String? _landRef;
  Timer? _landResolveTimer;
  int _landResolveTries = 0;
  bool _landPrompted = false;
  // Face-animation cycle: bump to replay a card's standard arrival
  // sequence, or to trigger the landing card's brief error reaction.
  int _landingReplay = 0;
  int _landingError = 0;

  /// Native CELO on device key (preflight + contract gas).
  BigInt? _celoBalWei;
  int _streamReplay = 0;
  int _persistedTxnCount = 0;
  // Local partial-reload tally (source A): sub-minimum loads counted against the
  // running KSh total until it crosses the minimum and chainz2 credits. A lone
  // >= minimum load is a single payment, not part of this.
  int _partialCount = 0;
  double _partialTotal = 0;
  bool _localPlayerActive = false;
  bool _localFullscreen = false;
  // libmpv (media_kit): plays any codec/container, VLC-like. video_player's
  // ExoPlayer threw PlatformException on formats the phone can't decode.
  MpvVideoController? _localVideoController;
  DownloadRecord? _localDownload;
  static const _pipChannel = MethodChannel('loca_v6/pip');
  // Last playhead we are willing to resume. Written through process death
  // so leaving the page, closing PiP, or a RAM kill is a pause — not a stop.
  int _lastStablePosMs = 0;
  int _lastBookmarkWriteMs = 0;
  bool _dropBookmark = false;
  bool _pipUserClosed = false;
  DateTime? _holdPlayheadUntil;

  /// True once the share page reports a real handshake with a client IP. That
  /// is a deliberate setup step, so it outranks a passive mDNS advert when
  /// deciding which device is the display target.
  bool _shareSessionSeen = false;

  /// Transaction currently playing on the paired display, and the status the
  /// kiosk reports back. Drives the vertical transport tucked under that row.
  String? _playingTxnId;
  Map<String, dynamic>? _playbackStatus;

  /// Phone UI: casting to TV while kiosk prebuffers (~30 MB).
  bool _displayBuffering = false;
  double _displayBufferPct = 0;
  // The transaction currently streaming to the display, so its Play-on-display
  // button can morph: Play on display → Loading N% → ● Playing.
  String? _displayActiveTxnId;
  Timer? _playbackPoll;
  String? _displayClientIp;
  Timer? _shareSessionTimer;
  bool isFirstTime = true;
  String itemType = 'digital';
  double stPrice = 0.0;
  Timer? _verificationTimer;
  String? currentPeerId;
  String? deviceId;
  bool isTweakedAccount = false;
  double _previousBalance =
      0.0; // Credit notification: track last known balance
  final ActivationManager _activationManager = ActivationManager();
  final ConnectionService _connectionService = ConnectionService();

  // ── Admin: Wallet Reloads panel ────────────────────────────────────────────
  List<Map<String, dynamic>> _pendingReloads = [];
  bool _reloadsLoading = false;
  Timer? _reloadsTimer;

  // ── Physical / Callback Delivery ─────────────────────────────────────────
  /// Keyed by buyer's transaction_id (purchase side) or drop_txn_id (agent side).
  final Map<String, DeliveryButtonState> _deliveryStates = {};
  final Map<String, String> _dropTxnIds = {}; // buyer_txn_id → drop_txn_id
  final Map<String, DeliveryCallService> _callServices = {};
  final Map<String, Timer> _statusTimers = {};
  final Map<String, DeliveryClip?> _lastClips = {};
  final AudioPlayer _clipPlayer = AudioPlayer();
  VideoPlayerController? _videoController;
  String? _activeVideoKey; // stateKey owning the current video

  @override
  void initState() {
    super.initState();
    DeviceRegistrationService.activation.addListener(_onActivationChanged);
    unawaited(_refreshCeloBalance());
    Timer.periodic(const Duration(seconds: 12), (_) {
      if (mounted) unawaited(_refreshCeloBalance());
    });

    TxnSurfaceHelpNotice.downloadBusy.addListener(_onTxnHelpNotice);
    WidgetsBinding.instance.addObserver(this);
    _seedTestMovieDownload();
    unawaited(_loadTxnCount());

    // Layer B: browse for kiosks running our own app. This is what makes
    // streaming work on panels with no usable remote protocol -- discovery
    // hands us the TV's address directly, so the browser share-page handshake
    // becomes optional rather than required.
    TvRemoteService.instance.startWowzeeDiscovery().catchError(
      (e) => debugPrint('[page3] wowzee discovery failed: $e'),
    );
    TvRemoteService.instance.addListener(_onWowzeePeersChanged);
    // A display target can also be chosen from the scan sheet -- on a build
    // with no remote plugin (Linux desktop) that is the *only* way to pick one,
    // since pairing cannot run there. Mirror it here so "Play on display"
    // becomes available instead of "No display device paired yet".
    DisplayStreamingService.instance.addListener(_onDisplayTargetChanged);
    Wallet.instance.addListener(_updateUI);

    // Start connection monitoring
    _connectionService.startMonitoring();

    // Listen for connection status changes to update wallet status indicator
    _connectionService.addListener(_onConnectionChanged);

    // Loads persisted download state and reattaches to any torrent still
    // downloading; rebuild the transaction list on every progress/state
    // change so the "Remote" action reflects live download status.
    TorrentDownloadService.instance.init();
    TorrentDownloadService.instance.addListener(_onDownloadsChanged);

    // App updates from the public Supabase manifest (no device id sent).
    AppUpdateService.instance.addListener(_onAppUpdateChanged);
    unawaited(AppUpdateService.instance.check());

    // Pairing signal: poll the local microserver's /share-session every 3s so
    // the Setup row flips to "paired", and Play can route to a paired display,
    // once a second device completes the share handshake.
    //
    // Previously gated on isGarageMode, which meant _displayPaired was
    // permanently false in prod — so "Play on display" could never trigger on
    // a real build. The poll is localhost-only and cheap, so it now always
    // runs; the Setup ROW itself stays garage-only (it's a prototype row).
    _pollShareSessionStatus();
    _shareSessionTimer = Timer.periodic(
      const Duration(seconds: 3),
      (_) => _pollShareSessionStatus(),
    );

    // Recognise the kiosk before any scan: ask the last display used (and
    // any host we learn later) whether it's a Wowzee kiosk, then keep asking
    // every 15s while no display is set.
    unawaited(_restoreKioskCandidates());
    _kioskProbeTimer = Timer.periodic(const Duration(seconds: 15), (_) {
      if (!_displayPaired && !_displayUntangled) unawaited(_probeKiosks());
    });

    // Fetch device ID
    _fetchDeviceId();

    // Set item details from widget if available
    if (widget.itemForPayment != null) {
      dynamic price = widget.itemForPayment!['price'];
      String priceStr;
      if (price is String) {
        priceStr = price.replaceAll(' st', '');
      } else if (price is num) {
        priceStr = price.toString();
      } else {
        priceStr = '0';
      }
      stPrice = double.tryParse(priceStr) ?? 0.0;
      itemType =
          widget.itemForPayment!['itemType'] ?? 'digital'; // Default digital
      debugPrint(
        '🔍 Parsed item: price=$price (type: ${price.runtimeType}), stPrice=$stPrice, itemType=$itemType',
      );
    }

    // Fetch data
    _fetchDatabaseRecords();

    // Repaint the streaming page as the TV connection state changes: the
    // Scan/Install/Launch button and the trackpad both read from this.
    TvStage.instance.addListener(_onTvRemoteChanged);
    // Prior session may have confirmed Wowzee on the TV — prefer Launch over Install.
    unawaited(TvStage.instance.restorePersistedAppKnown());

    _checkTweakedStatus();
    _activationManager.addListener(_onLocationChanged);

    // Set initial wallet status based on connection
    _onConnectionChanged();
    // Re-probe auth + store so green/yellow light up after boot (not only on tunnel events).
    _indicatorTimer?.cancel();
    _indicatorTimer = Timer.periodic(const Duration(seconds: 8), (_) {
      if (mounted) unawaited(_refreshAuthIndicator());
    });

    // Admin: start polling pending reloads
    if (AppConfig.isAdmin || AppConfig.isAdminRuntime) {
      _fetchPendingReloads();
      _reloadsTimer = Timer.periodic(
        const Duration(seconds: 20),
        (_) => _fetchPendingReloads(),
      );
    }
  }

  void _onConnectionChanged() {
    // Indicators: green = auth/health/wallet balances (chainz3 REST),
    // yellow = catalogues/transactions access (chainz3 REST).
    unawaited(_refreshAuthIndicator());
  }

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

    // Both rails require every capability named by the indicator contract.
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
      _authActive = green;
      _storeActive = yellow;
      _chainActive = green; // green dot = auth/health/wallet
      _walletStatus = green && yellow ? 'active' : 'inactive';
    });
    debugPrint(
      '📶 indicators chainz3=${green ? "green" : "red/gray"} store=${yellow ? "yellow" : "gray"} base=${AppConfig.baseUrl}',
    );
  }

  Future<void> _fetchDeviceId() async {
    try {
      final prefs = await SharedPreferences.getInstance();
      final id = prefs.getString("device_id");
      if (id != null) {
        setState(() {
          deviceId = id;
        });
        debugPrint('🆔 Device ID fetched: $deviceId');
      } else {
        // Generate if none
        final newId = "device_${DateTime.now().millisecondsSinceEpoch}";
        await prefs.setString("device_id", newId);
        setState(() {
          deviceId = newId;
        });
        debugPrint('🆔 Generated new Device ID: $deviceId');
      }
    } catch (e) {
      debugPrint('❌ Error fetching device ID: $e');
    }
  }

  bool _recordsBootstrapped = false;

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    if (_recordsBootstrapped) return;
    _recordsBootstrapped = true;
    debugPrint('🔄 Page revisited. Fetching database records...');
    _fetchDatabaseRecords();

    // Set firstTime based on transactions after fetch
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted) return;
      setState(() {
        isFirstTime = transactions.isEmpty;
      });
    });

  }

  String _txnSignature(List<Tx> list) => list
      .map(
        (t) =>
            '${t.transactionId}|${t.type}|${t.amount}|${t.item}|${t.category}',
      )
      .join(';');

  void _applyTransactions(List<Tx> next) {
    final merged = _withTestMovie(next);
    if (_txnSignature(transactions) == _txnSignature(merged)) return;
    if (!mounted) return;
    setState(() => transactions = merged);
    _rememberTxnCount(merged);
  }

  /// Loads cached item thumbnails (see `savePurchaseImage` in page1_l3.dart)
  /// for whatever Purchase-type transactions are currently in the list, so
  /// the wallet row can show the real item image instead of a generic icon.
  Future<void> _loadPurchaseImages() async {
    final ids = transactions
        .where((t) => t.type == 'debit' || t.type == 'item_purchase')
        .map((t) => t.transactionId)
        .whereType<String>()
        .toList();
    if (ids.isEmpty) return;
    final map = await getPurchaseImagesForTransactionIds(ids);
    if (mounted) setState(() => _purchaseImages = map);
  }

  Future<void> _fetchDatabaseRecords() async {
    if (AppConfig.isGarageMode) {
      debugPrint(
        '🧪 Garage mode: using autogenerated transactions, skipping backend/local DB',
      );
      setState(() {
        transactions = _generateGarageModeTransactions();
      });
      _rememberTxnCount(transactions);
      return;
    }
    try {
      debugPrint('📥 Fetching records centrally...');
      final prefs = await SharedPreferences.getInstance();
      final deviceId = prefs.getString("device_id");
      if (deviceId == null) {
        debugPrint('❌ Device ID not found.');
        return;
      }

      // Local-first: paint last-known transactions immediately, then refresh
      // from backend when the tunnel is up. Avoids empty list on offline open.
      try {
        await _initializeLocalDatabase();
        final device = await getDeviceByDeviceId(deviceId);
        if (device != null) {
          final localTransactions = await getTransactionsForDevice(device.id!);
          if (localTransactions.isNotEmpty && transactions.isEmpty) {
            _applyTransactions(localTransactions);
            debugPrint(
              '💾 Page3 local-first: ${transactions.length} transaction(s)',
            );
          }
        }
      } catch (localError) {
        debugPrint('⚠️ Page3 local seed failed: $localError');
      }

      try {
        final backendBalance = await getDeviceBalance(deviceId);
        final backendTransactions = await getDeviceTransactions(deviceId);

        if (!mounted) return;
        if (backendTransactions.isNotEmpty) {
          _applyTransactions(_mergeTxLists(transactions, backendTransactions));
        } else if (transactions.isEmpty) {
          _applyTransactions(backendTransactions);
        }
        debugPrint('💰 Updated balance: $backendBalance (from backend)');
        debugPrint(
          '🔄 Transactions updated: ${transactions.length} (remote ${backendTransactions.length})',
        );
      } catch (backendError) {
        debugPrint(
          '⚠️ Backend fetch failed: $backendError — keeping local transactions',
        );
        // Do not clear the list; local-first already painted what we have.
        if (transactions.isEmpty) {
          try {
            final device = await getDeviceByDeviceId(deviceId);
            if (device != null) {
              final localTransactions = await getTransactionsForDevice(
                device.id!,
              );
              if (mounted) {
                _applyTransactions(localTransactions);
              }
            }
          } catch (localError) {
            debugPrint('❌ Local database also failed: $localError');
          }
        }
      }
    } catch (e) {
      debugPrint('❌ Error in _fetchDatabaseRecords: $e');
      // Keep the rows already on screen. Clearing here flashed "loading"
      // over the one wallet entry on every failed poll.
    }
    await _loadPurchaseImages();
  }

  Future<void> _initializeLocalDatabase() async {
    try {
      // Force database initialization
      final db = await DatabaseProvider().database;
      debugPrint('✅ Database initialized successfully');
    } catch (e) {
      debugPrint('❌ Database initialization failed: $e');
      throw e;
    }
  }

  Future<void> _refreshCeloBalance() async {
    try {
      final wei = await ChainClient.instance.celoBalance();
      if (!mounted) return;
      setState(() => _celoBalWei = wei);
    } catch (_) {}
  }

  String get _celoBalLabel {
    final w = _celoBalWei;
    if (w == null) return '—';
    if (w == BigInt.zero) return '0';
    final scale = BigInt.from(10).pow(18);
    final whole = w ~/ scale;
    var frac = (w % scale).toString().padLeft(18, '0');
    frac = frac.substring(0, 6).replaceFirst(RegExp(r'0+$'), '');
    if (frac.isEmpty) return '$whole';
    return '$whole.$frac';
  }

  void _onActivationChanged() {
    if (mounted) {
      setState(() {});
      unawaited(_refreshCeloBalance());
    }
  }

  @override
  void dispose() {
    TxnSurfaceHelpNotice.downloadBusy.removeListener(_onTxnHelpNotice);
    WidgetsBinding.instance.removeObserver(this);
    _indicatorTimer?.cancel();
    _scanPoll?.cancel();
    _pipSub?.cancel();
    _pipExpandTimer?.cancel();
    // Pop/RAM teardown must not wipe the playhead. Stop is the only path
    // that sets _dropBookmark.
    if (!_dropBookmark) {
      final key = _bookmarkKeyFor(_localDownload);
      final c = _localVideoController;
      if (key != null && c != null && c.value.isInitialized) {
        final pos = c.value.position.inMilliseconds;
        final dur = c.value.duration.inMilliseconds;
        final done = _watchCompleted(
          pos,
          dur,
          playerCompleted: c.value.isCompleted,
        );
        unawaited(_writeBookmark(key, pos, dur, done));
      }
    }
    _disposeLocalPlayer();
    DeviceRegistrationService.activation.removeListener(_onActivationChanged);
    Wallet.instance.removeListener(_updateUI);

    TvStage.instance.removeListener(_onTvRemoteChanged);
    TvRemoteService.instance.removeListener(_onWowzeePeersChanged);
    DisplayStreamingService.instance.removeListener(_onDisplayTargetChanged);
    _playbackPoll?.cancel();
    _verificationTimer?.cancel(); // Stop verification timer
    _connectionService.stopMonitoring();
    debugPrint('🛑 Timers stopped and resources disposed.');
    _connectionService.removeListener(_onConnectionChanged);
    _activationManager.removeListener(_onLocationChanged);
    TorrentDownloadService.instance.removeListener(_onDownloadsChanged);
    AppUpdateService.instance.removeListener(_onAppUpdateChanged);
    // Only this page's kiosk browse. The ATV browse belongs to the scan sheet,
    // and the kiosk advertifier belongs to the TV kiosk widget; stopping either
    // from here would cancel state this page does not own.
    TvRemoteService.instance.stopWowzeeDiscovery().catchError((Object e) {
      debugPrint('[page3] wowzee discovery stop failed: $e');
      return false;
    });
    _pageController.dispose();
    _landInput.dispose();
    _landResolveTimer?.cancel();
    _landFocus.dispose();
    _pairDeadline?.cancel();
    _pairEventsSub?.cancel();
    if (_pairBusy || _pairAwaitingCode) {
      unawaited(TvRemoteService.instance.cancelPairing());
    }
    _pairInput.dispose();
    _pairFocus.dispose();
    _adbProbeTimer?.cancel();
    _probeHintTimer?.cancel();
    _kioskProbeTimer?.cancel();
    _shareSessionTimer?.cancel();
    _reloadsTimer?.cancel();
    for (final t in _statusTimers.values) t.cancel();
    for (final s in _callServices.values) s.dispose();
    _clipPlayer.dispose();
    _videoController?.dispose();
    super.dispose();
  }

  void _onDownloadsChanged() {
    _maybeFadeRestartHelp();
    if (mounted) setState(() {});
  }

  void _updateUI() async {
    debugPrint('🔄 Wallet state updated. Refreshing UI...');
    if (Wallet.instance.accountTweaked != isTweakedAccount && mounted) {
      setState(() => isTweakedAccount = Wallet.instance.accountTweaked);
    }

    // Zap-era toast: any balance increase showed "+N ST credited" (including
    // after episode purchases when polls raced). Stubbed — reload/TAC use
    // their own snackbars on the landing path.
    const kZapCreditToastEnabled = false;
    final newBalance = Wallet.instance.balance;
    if (kZapCreditToastEnabled &&
        newBalance > _previousBalance &&
        _previousBalance > 0 &&
        mounted) {
      final credited = (newBalance - _previousBalance).toStringAsFixed(0);
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(
          content: Text('✅ Wallet credited — +${credited} ST added'),
          backgroundColor: const Color(0xFFEC5D10),
          behavior: SnackBarBehavior.floating,
        ),
      );
      debugPrint(
        '🔔 Credit notification: +$credited ST (${_previousBalance} → $newBalance)',
      );
    }
    _previousBalance = newBalance;

    // Prefer in-memory wallet transactions (just polled) for instant stream/wallet UI.
    final live = Wallet.instance.transactions;
    // Prefer non-empty live; if wallet briefly publishes empty during refresh, keep UI.
    if (live.isNotEmpty && mounted) {
      final merged = _withTestMovie(
        _mergeTxLists(transactions, List<Tx>.from(live)),
      );
      final before = transactions
          .map((x) => '${x.transactionId ?? x.id}:${x.amount}')
          .join('|');
      final after = merged
          .map((x) => '${x.transactionId ?? x.id}:${x.amount}')
          .join('|');
      if (before != after) {
        setState(() => transactions = merged);
        _rememberTxnCount(merged);
      }
    } else if (transactions.isEmpty) {
      await _fetchDatabaseRecords();
    }
    await _updateWalletStatus();
    // Do not setState here — it rebuilds the whole list on every 8s poll and flickers.
  }

  // Wallet status is driven by the connection service
  // It reflects real backend connectivity: active when connected, inactive otherwise
  Future<void> _updateWalletStatus() async {
    // This is a no-op now - _onConnectionChanged handles it
    // Kept for compatibility with _updateUI caller
  }

  void _onLocationChanged() {
    // Refresh UI when location changes
    if (mounted) {
      setState(() {
        // Trigger rebuild to show updated location
      });
    }
  }

  void _rememberTxnCount(List<Tx> list) {
    final n = list
        .where(
          (t) => t.category != 'ent.movies' && t.category != 'ent.tv_shows',
        )
        .length;
    _persistedTxnCount = n;
    SharedPreferences.getInstance().then(
      (p) => p.setInt('wallet_txn_count', n),
    );
  }

  Future<void> _loadTxnCount() async {
    final p = await SharedPreferences.getInstance();
    if (!mounted) return;
    setState(() {
      _persistedTxnCount = p.getInt('wallet_txn_count') ?? 0;
      _partialCount = p.getInt('wallet_partial_count') ?? 0;
      _partialTotal = p.getDouble('wallet_partial_total') ?? 0.0;
    });
  }

  Future<void> _savePartials() async {
    final p = await SharedPreferences.getInstance();
    await p.setInt('wallet_partial_count', _partialCount);
    await p.setDouble('wallet_partial_total', _partialTotal);
  }

  /// Clear the partial tally (a credit landed, so the batch closed).
  void _resetPartials() {
    if (_partialCount == 0 && _partialTotal == 0) return;
    _partialCount = 0;
    _partialTotal = 0;
    unawaited(_savePartials());
  }

  /// Load ST: SMS | TAC (like transmit split).
  /// Registration never asks MSISDN. SMS requires number every submit; TAC never does.
  Future<void> processPayment() async {
    if (_landBusy) return;
    // Until DeviceBound: copy address only — no SMS|TAC (idle is not bound).
    final act = DeviceRegistrationService.activation.value;
    if (act.phase != ActivationPhase.bound) {
      final addr =
          act.address ??
          await DeviceRegistrationService.copyActivationAddress();
      if (addr != null && addr.isNotEmpty) {
        await Clipboard.setData(ClipboardData(text: addr));
      }
      if (!mounted) return;
      final pay = AppConfig.receivershipPhone;
      setState(() {
        _landGuide =
            'Press Copy and share that address to $pay for platform, to start activation';
        _landingReplay++;
      });
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(
          content: Text(
            addr == null
                ? 'Wallet not ready'
                : 'Address copied. Share to $pay for platform activation.',
          ),
        ),
      );
      return;
    }
    // Fast landing: skip MSISDN registration. Process opens paste once; next
    // Process loads field/clipboard → TAC redeem or SMS payment-claim.
    if (_landCapture == _LandCapture.none) {
      setState(() {
        _landCapture = _LandCapture.sms;
        _landGuide = 'Paste M-Pesa SMS or TAC-… · Process';
        _landInput.clear();
        _landingReplay++;
      });
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (mounted) _landFocus.requestFocus();
      });
      return;
    }
    if (_landCapture == _LandCapture.confirm) {
      _landPrompted = false;
      _startLandResolve();
      return;
    }
    // Legacy choose/number → same paste path (no phone gate).
    if (_landCapture == _LandCapture.choose ||
        _landCapture == _LandCapture.number) {
      setState(() {
        _landCapture = _LandCapture.sms;
        _landGuide = 'Paste M-Pesa SMS or TAC-… · Process';
        _landingReplay++;
      });
      return;
    }
    if (_landCapture == _LandCapture.tac) {
      return;
    }
    // Paste phase: TAC-… or M-Pesa SMS (clipboard or field).
    final typed = _landInput.text.trim();
    final data = await Clipboard.getData(Clipboard.kTextPlain);
    final clip = data?.text?.trim() ?? '';
    if (!mounted) return;
    final tac =
        (typed.toLowerCase().contains('confirmed')
            ? null
            : _extractTac(typed)) ??
        (clip.toLowerCase().contains('confirmed') ? null : _extractTac(clip));
    if (tac != null) {
      setState(() {
        _landCapture = _LandCapture.tac;
        _landGuide = 'activating $tac';
      });
      await _redeemTac(tac);
      return;
    }
    final body = typed.toLowerCase().contains('confirmed')
        ? typed
        : (clip.toLowerCase().contains('confirmed') ? clip : '');
    if (body.isEmpty) {
      setState(() {
        _landGuide = 'Paste M-Pesa SMS or TAC-… · Process';
        _landingError++;
      });
      return;
    }
    _landInput.text = body;
    setState(() {});
    await _ingestSms(body);
  }

  /// Pull a Token Activation Code (`TAC-XXXXXXXX`) out of typed or pasted text,
  /// normalised to upper-case with the dash. Returns null when there's no TAC.
  static String? _extractTac(String s) {
    if (s.isEmpty) return null;
    final m = RegExp(
      r'TAC-?([A-Za-z0-9]{6,12})',
      caseSensitive: false,
    ).firstMatch(s);
    if (m == null) return null;
    return 'TAC-${m.group(1)!.toUpperCase()}';
  }

  /// A location fix, or null. Never throws, never blocks forever — the caller
  /// puts an overall deadline on it, since requestPermission() can sit on a
  /// system dialog indefinitely and that must not hold up a TAC redeem.
  Future<(double, double)?> _bestEffortFix() async {
    try {
      var perm = await Geolocator.checkPermission();
      if (perm == LocationPermission.denied) {
        perm = await Geolocator.requestPermission();
      }
      if (perm == LocationPermission.denied ||
          perm == LocationPermission.deniedForever) {
        return null;
      }
      final pos = await Geolocator.getCurrentPosition(
        desiredAccuracy: LocationAccuracy.medium,
        timeLimit: const Duration(seconds: 6),
      );
      return (pos.latitude, pos.longitude);
    } catch (_) {
      return null;
    }
  }

  /// Redeem a TAC on Sepolia: requestRedeem(keccak(code‖address)).
  /// Indexer matches live TAC codes and minter credits ST. No Termux/outbox.
  Future<void> _redeemTac(String code) async {
    setState(() => _landBusy = true);
    try {
      final uid = Wallet.instance.deviceId ?? '';
      if (uid.isEmpty) {
        setState(() {
          _landBusy = false;
          _landGuide = 'wallet not ready';
          _landingError++;
        });
        return;
      }

      debugPrint('🔄 [tac-reload] REST redeem code=$code device=$uid');

      // Optional on-chain path (desk default: celoEnabled=false → pure chainz3).
      if (AppConfig.celoEnabled) {
        final submitted = await ChainClient.instance.requestRedeem(code);
        if (!submitted) {
          if (!mounted) return;
          setState(() {
            _landBusy = false;
            _landGuide = 'TAC not confirmed on-chain — need CELO or try again';
            _landingError++;
            _landCapture = _LandCapture.none;
          });
          return;
        }
        if (!mounted) return;
        _cancelLandCapture();
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(content: Text('Activating $code on-chain — confirming…')),
        );
        unawaited(Wallet.instance.refreshWallet());
        _startLandBalanceWatch(code);
        return;
      }

      // Pure REST → chainz3 /api/tac/redeem (no Storj / Supabase / iDrive outbox).
      final uri = Uri.parse('${AppConfig.baseUrl}/api/tac/redeem');
      final response = await http
          .post(
            uri,
            headers: {
              ...AppConfig.defaultHeaders,
              'Content-Type': 'application/json',
            },
            body: jsonEncode({
              'device_id': uid,
              'code': code,
            }),
          )
          .timeout(const Duration(seconds: 15));

      if (response.statusCode < 200 || response.statusCode >= 300) {
        debugPrint(
          '❌ [tac-reload] HTTP ${response.statusCode}: ${response.body}',
        );
        if (!mounted) return;
        setState(() {
          _landBusy = false;
          _landGuide =
              'could not redeem TAC (HTTP ${response.statusCode})';
          _landingError++;
          _landCapture = _LandCapture.none;
        });
        return;
      }

      double? newBal;
      num? tokens;
      try {
        final decoded = jsonDecode(response.body);
        if (decoded is Map) {
          if (decoded['new_balance'] is num) {
            newBal = (decoded['new_balance'] as num).toDouble();
          }
          if (decoded['tokens'] is num) {
            tokens = decoded['tokens'] as num;
          }
        }
      } catch (_) {}

      if (newBal != null) {
        await Wallet.instance.applyRemoteBalance(newBal);
      } else {
        await Wallet.instance.refreshWallet();
        newBal = Wallet.instance.balance;
      }

      if (!mounted) return;
      _cancelLandCapture();
      final msg = tokens != null
          ? 'TAC $code +${tokens.toString()} ST → ${newBal.toStringAsFixed(0)} ST'
          : 'TAC $code credited — ${newBal.toStringAsFixed(0)} ST';
      ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text(msg)));
      debugPrint('✅ [tac-reload] $msg');
      _startLandBalanceWatch(code);
    } catch (e) {
      debugPrint('❌ [tac-reload] $e');
      if (!mounted) return;
      setState(() {
        _landBusy = false;
        _landGuide = 'could not submit TAC';
        _landingError++;
      });
    }
  }

  static String get _kPasteGuide =>
      'Mpesa ${AppConfig.receivershipPhone}, copy message and paste here';

  void _cancelLandCapture() {
    _landResolveTimer?.cancel();
    _landResolveTimer = null;
    _landRef = null;
    _landBusy = false;
    _landInput.clear();
    _landFocus.unfocus();
    setState(() {
      _landCapture = _LandCapture.none;
      _landGuide = 'your number';
      _landingReplay++;
    });
  }

  /// After TAC/SMS REST, poll chainz device/info briefly so UI tracks credit.
  void _startLandBalanceWatch(String ref) {
    _landResolveTimer?.cancel();
    _landRef = ref;
    final startBal = Wallet.instance.balance;
    var tries = 0;
    // Fast poll after TAC/SMS direct REST credit.
    _landResolveTimer = Timer.periodic(const Duration(seconds: 3), (t) {
      tries++;
      if (!mounted || _landRef != ref) {
        t.cancel();
        return;
      }
      unawaited(
        Wallet.instance.refreshWallet().then((_) {
          if (!mounted) return;
          if (Wallet.instance.balance > startBal) {
            _resetPartials();
            setState(() {});
            t.cancel();
          }
        }),
      );
      if (tries >= 8) t.cancel();
    });
  }

  Future<void> _ingestSms(String body) async {
    debugPrint(
      '📱 [sms-reconciliation] _ingestSms entry: body="$body", baseUrl=${AppConfig.baseUrl}',
    );
    // Safety: if a TAC reaches here (not an M-Pesa confirmation), redeem it
    // instead of trying to parse a ref/amount out of it.
    if (!body.toLowerCase().contains('confirmed')) {
      final tac = _extractTac(body);
      if (tac != null) {
        debugPrint('📱 [sms-reconciliation] TAC detected in SMS body: $tac');
        await _redeemTac(tac);
        return;
      }
    }
    setState(() => _landBusy = true);
    try {
      final uid = Wallet.instance.deviceId ?? '';
      if (uid.isEmpty) {
        setState(() {
          _landBusy = false;
          _landGuide = 'wallet not ready';
          _landingError++;
        });
        return;
      }
      // Parse the payer's 'sent' M-Pesa SMS locally for ref + amount. chainz2
      // does the two-sided match against the admin SIM's received SMS, so that
      // is all it needs. Strictly Supabase: PUT the reload to
      // wallets/{uid}/outbox/payment_* (anon + RLS); chainz2 drains it, matches,
      // credits -> the balance object updates. No HTTP server.
      final refM = RegExp(
        r'^\s*([A-Z0-9]{8,12})\s+Confirmed',
        caseSensitive: false,
      ).firstMatch(body);
      final amtM = RegExp(
        r'Ksh\s*([\d,]+(?:\.\d+)?)',
        caseSensitive: false,
      ).firstMatch(body);
      final ref = refM?.group(1)?.toUpperCase();
      final amount = amtM != null
          ? double.tryParse(amtM.group(1)!.replaceAll(',', ''))
          : null;
      debugPrint(
        '📱 [sms-reconciliation] Parsed: ref=$ref, amount=$amount, min=${AppConfig.mintFloorKsh}, baseUrl=${AppConfig.baseUrl}',
      );
      if (ref == null || amount == null || amount <= 0) {
        setState(() {
          _landBusy = false;
          _landGuide = 'could not read the M-Pesa message';
          _landingError++;
        });
        return;
      }
      // MVP: payment_* outbox → chainz2 matches SMS and credits profile.
      // Dual-network: optional requestRedeem when celoEnabled.
      var ok = false;
      if (AppConfig.celoEnabled) {
        ok = await ChainClient.instance.requestRedeem(ref);
        if (!mounted) return;
        if (!ok) {
          setState(() {
            _landBusy = false;
            _landGuide =
                'payment not confirmed on-chain — need CELO or try again';
            _landingError++;
          });
          return;
        }
      } else {
        debugPrint(
          '📱 [sms-reconciliation] Calling putPaymentOutbox: uid=$uid, ref=$ref, amountKsh=$amount, baseUrl=${AppConfig.baseUrl}',
        );
        final uri = Uri.parse('${AppConfig.baseUrl}/api/wallet/payment-claim');
        final response = await http
            .post(
              uri,
              headers: {
                ...AppConfig.defaultHeaders,
                'Content-Type': 'application/json',
              },
              body: jsonEncode({
                'device_id': uid,
                'ref': ref,
                'amount_ksh': amount,
                'raw': body,
              }),
            )
            .timeout(const Duration(seconds: 15));
        ok = response.statusCode >= 200 && response.statusCode < 300;
        debugPrint(
          '📱 [sms-reconciliation] payment-claim HTTP ${response.statusCode}: ${response.body}',
        );
        if (!mounted) return;
        if (!ok) {
          setState(() {
            _landBusy = false;
            _landGuide = 'could not send payment-claim (${response.statusCode})';
            _landingError++;
          });
          return;
        }
        // Apply credit immediately when chainz already matched + closed batch.
        try {
          final decoded = jsonDecode(response.body);
          if (decoded is Map) {
            final credited = decoded['credited'];
            num? bal;
            if (credited is Map && credited['new_balance'] is num) {
              bal = credited['new_balance'] as num;
            } else if (decoded['new_balance'] is num) {
              bal = decoded['new_balance'] as num;
            }
            if (bal != null) {
              await Wallet.instance.applyRemoteBalance(bal.toDouble());
            }
          }
        } catch (_) {}
      }
      if (ok) {
        final min = AppConfig.mintFloorKsh;
        final String note;
        if (amount >= min) {
          _resetPartials();
          note = 'Payment $ref submitted — ${Wallet.instance.balance.toStringAsFixed(0)} ST';
        } else {
          _partialCount++;
          _partialTotal += amount;
          unawaited(_savePartials());
          note = _partialTotal >= min
              ? '$_partialCount partials · ${_partialTotal.toStringAsFixed(0)}/${min.toStringAsFixed(0)} — confirming…'
              : '$_partialCount partial${_partialCount == 1 ? '' : 's'} · '
                    '${_partialTotal.toStringAsFixed(0)}/${min.toStringAsFixed(0)} KSh · '
                    'send ${(min - _partialTotal).ceil()} more';
        }
        _cancelLandCapture();
        ScaffoldMessenger.of(
          context,
        ).showSnackBar(SnackBar(content: Text(note)));
        unawaited(Wallet.instance.refreshWallet());
        _startLandBalanceWatch(ref);
      } else {
        setState(() {
          _landBusy = false;
          _landGuide = 'could not send';
          _landingError++;
        });
      }
    } catch (e) {
      debugPrint('❌ [sms-reconciliation] Reload submit error: $e');
      if (!mounted) return;
      setState(() {
        _landBusy = false;
        _landGuide = 'network error';
        _landingError++;
      });
    }
  }

  /// Standardize transaction types: for credit-type transactions (gift, credit,
  /// purchase_token) that represent the EXACT SAME payment (same transaction ID),
  /// keep only one. purchase_token (gold coin) takes priority as the standardized
  /// LOAD behavior. This prevents the "double entry" issue where token reloads
  /// through TAC codes or SMS flow create both a purchase_token and a credit
  /// transaction item with different designs (gold vs regular).
  ///
  /// IMPORTANT: This function NOW preserves transactions by transactionId first,
  /// and only collapses duplicates that share the SAME transactionId. Two separate
  /// credit transactions with the same amount but different transactionIds (e.g.
  /// two separate SMS loads) are both kept - only truly duplicate entries are removed.
  static List<Tx> _standardizeCreditTypes(List<Tx> txns) {
    // First, group by transactionId to remove true duplicates (same record appearing
    // in both local cache and live poll). The map key already handles this in
    // _mergeTxLists, but we do it here too for safety.
    final byTxnId = <String, Tx>{};
    for (final t in txns) {
      final key = t.transactionId ?? 'id_${t.id}';
      // Keep the first occurrence - if a purchase_token exists for this key, prefer it
      if (!byTxnId.containsKey(key)) {
        byTxnId[key] = t;
      } else {
        // If existing is credit/gift and new is purchase_token, replace
        final existing = byTxnId[key]!;
        if (t.type == 'purchase_token' && existing.type != 'purchase_token') {
          byTxnId[key] = t;
        }
      }
    }

    // Now from the deduplicated set, only collapse credit-type transactions that
    // truly represent the same payment (same amount AND same category/source pattern).
    // We group by amount but only collapse if there are multiple with the SAME type
    // pattern that would indicate a genuine duplicate vs. separate loading events.
    final stdTxns = byTxnId.values.toList();

    // Group credit-type transactions by amount for potential collapsing
    final creditByAmount = <double, List<Tx>>{};
    for (final t in stdTxns) {
      final id = t.transactionId ?? '';
      final isCredit =
          t.type == 'credit' || t.type == 'gift' || t.type == 'purchase_token';
      if (isCredit && t.amount > 0) {
        // Only group if we have multiple credits - track their transactionIds
        // to distinguish genuine duplicates from separate loading events
        if (creditByAmount[t.amount] == null) {
          creditByAmount[t.amount] = [];
        }
        // Add with its transactionId to distinguish separate events
        creditByAmount[t.amount]!.add(t);
      }
    }

    // For amounts with multiple credit-type transactions:
    // - If ALL are purchase_token: keep only one (genuine duplicate)
    // - If there's a mix of purchase_token and credit: keep purchase_token (standardized LOAD)
    // - If ALL are credit (no purchase_token): keep ALL - two separate SMS loads
    //   with same amount are distinct events, not duplicates
    final result = <Tx>[];

    // First add all non-credit transactions
    for (final t in stdTxns) {
      final isCredit =
          t.type == 'credit' || t.type == 'gift' || t.type == 'purchase_token';
      if (!isCredit || t.amount == 0) {
        result.add(t);
      }
    }

    // Now handle credit-type transactions by amount
    for (final entry in creditByAmount.entries) {
      final amount = entry.key;
      final credits = entry.value;

      if (credits.length <= 1) {
        // Only one credit transaction for this amount - keep it
        result.addAll(credits);
      } else {
        // Multiple credits for same amount - apply priority logic
        final purchaseTokens = credits
            .where((t) => t.type == 'purchase_token')
            .toList();
        final creditsOnly = credits
            .where((t) => t.type != 'purchase_token')
            .toList();

        if (purchaseTokens.isNotEmpty) {
          // There's at least one purchase_token - keep the purchase_token(s)
          // and remove the credit(s) (standardized LOAD behavior)
          result.addAll(purchaseTokens);
          // Don't add the credit-only ones - they're duplicates from the
          // same loading flow that created both types
        } else {
          // No purchase_token - ALL are separate SMS/credit loads, keep all of them
          // Two separate 30 KSH SMS loads are two distinct transactions
          result.addAll(credits);
        }
      }
    }

    // Sort by creation time (newest first)
    result.sort((a, b) => (b.createdAt ?? '').compareTo(a.createdAt ?? ''));

    return result;
  }

  /// forwarder / admin) once to look for this ref, and again a minute on.
  void _startLandResolve() {
    _landResolveTimer?.cancel();
    _landResolveTries = 0;
    unawaited(_landResolveOnce());
    _landResolveTimer = Timer.periodic(const Duration(seconds: 4), (_) {
      unawaited(_landResolveOnce());
    });
  }

  Future<void> _landResolveOnce() async {
    final ref = _landRef;
    final uid = Wallet.instance.deviceId ?? '';
    if (ref == null || uid.isEmpty || _landCapture != _LandCapture.confirm) {
      _landResolveTimer?.cancel();
      return;
    }
    _landResolveTries++;
    try {
      final client = await MpesaClient.client;
      final res = await client.get(
        Uri.parse(
          '${AppConfig.baseUrl}/api/sms/resolve?ref=${Uri.encodeQueryComponent(ref)}'
          '&device_id=${Uri.encodeQueryComponent(uid)}',
        ),
      );
      if (!mounted || _landRef != ref) return;
      final data = jsonDecode(res.body);
      final status = data is Map ? data['status'] as String? : null;
      if (status == 'credited') {
        final c = data['credited'];
        _cancelLandCapture();
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(
            content: Text(
              c is Map
                  ? 'Credited ${c['tokens']} ST (ref $ref). Balance ${c['new_balance']}.'
                  : 'Credited (ref $ref).',
            ),
          ),
        );
        unawaited(Wallet.instance.refreshWallet());
        return;
      }
      if (status == 'confirmed') {
        final need = (data['need'] as num?)?.toInt() ?? 0;
        _cancelLandCapture();
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(
            content: Text(
              'Confirmed $ref · send $need ksh more to reach '
              '${AppConfig.mintFloorKsh.toInt()}',
            ),
          ),
        );
        return;
      }
      if (status == 'mismatch') {
        _landResolveTimer?.cancel();
        setState(() {
          _landGuide = 'amounts differ · contact support';
          _landingError++;
        });
        return;
      }
      // Still pending: nudge the receiver, then keep looking.
      final promptDue = !_landPrompted || _landResolveTries == 15;
      if (promptDue) {
        _landPrompted = true;
        unawaited(
          client
              .post(
                Uri.parse('${AppConfig.baseUrl}/api/sms/prompt'),
                headers: {'Content-Type': 'application/json'},
                body: jsonEncode({'ref': ref, 'device_id': uid}),
              )
              .then((_) {}, onError: (_) {}),
        );
        setState(() => _landGuide = 'payment pending · asking the receiver');
      }
    } catch (e) {
      debugPrint('[land] resolve: $e');
    }
    if (!mounted) return;
    if (_landResolveTries >= 30) {
      _landResolveTimer?.cancel();
      setState(
        () => _landGuide = 'still pending · credits once confirmed · Check',
      );
    }
  }

  @override
  Widget build(BuildContext context) {
    // System PiP scales the whole Activity — paint ONLY the video so the
    // floating window is the playing screen, not tables / wallet chrome.
    if (_inPip && _localPlayerActive) {
      return _buildPipOnlySurface();
    }

    debugPrint('🔍 Transactions to display: ${transactions.length}');
    debugPrint('🔍 Payments to display: ${payments.length}');

    // Streaming owns ent.movies/ent.tv_shows content exclusively -- Regular
    // excludes it entirely so nothing appears in both lists (see
    // product_backlog.md #4).
    final entTxns = transactions
        .where(
          (t) => t.category == 'ent.movies' || t.category == 'ent.tv_shows',
        )
        .toList();
    // While one title is playing on the stream page, that morphed row is the
    // only occupant. Stop clears _playingTxnId and the rest come back.
    final visibleEnt = _playingTxnId == null
        ? entTxns
        : entTxns.where((t) {
            if (t.transactionId != null && t.transactionId == _playingTxnId) {
              return true;
            }
            return t.transactionId == null &&
                t.item != null &&
                t.item == _localDownload?.itemName;
          }).toList();
    final regularTxns = transactions
        .where(
          (t) => t.category != 'ent.movies' && t.category != 'ent.tv_shows',
        )
        .toList();
    final landCount = (!_recordsBootstrapped && regularTxns.isEmpty)
        ? _persistedTxnCount
        : regularTxns.length;
    final streamCounts = _computeStreamCounts(entTxns);
    final update = _landingUpdateUi();

    return WillPopScope(
      onWillPop: () async {
        final locked = TvStage.instance.remotePadLocksStream;
        if (locked && _currentPage == 1) {
          // Surface pad owns the UI. Release it rather than swallowing Back:
          // a press that does nothing, with the page pinned on every rebuild,
          // is indistinguishable from a frozen app and left force-stop as the
          // only way out. First Back hands the page back, second Back leaves.
          TvStage.instance.unlockPad();
          if (mounted) {
            ScaffoldMessenger.of(context).clearSnackBars();
            ScaffoldMessenger.of(context).showSnackBar(
              const SnackBar(
                content: Text('Surface pad released — Back again to leave'),
                duration: Duration(seconds: 2),
              ),
            );
          }
          return false;
        }
        await _exitToLanding();
        return false;
      },
      child: AnimatedBuilder(
        animation: Listenable.merge([
          Wallet.instance,
          TvRemoteService.instance,
          TvStage.instance,
          DisplayStreamingService.instance,
        ]),
        builder: (context, _) {
          // Surface-pad lock (remote connected, not Unlock'd) OR live display session.
          // Purchase-row Play/Pause/Stop morph is independent of this.
          final tvLocked = TvStage.instance.remotePadLocksStream;
          // When trackpad / display is active, keep user on Streaming — no wallet swipe.
          if (tvLocked && _currentPage != 1) {
            WidgetsBinding.instance.addPostFrameCallback((_) {
              if (_pageController.hasClients) {
                _pageController.jumpToPage(1);
              }
              if (mounted) setState(() => _currentPage = 1);
            });
          }

          return Scaffold(
            appBar: AppBar(
              backgroundColor: Colors.transparent,
              surfaceTintColor: Colors.transparent,
              elevation: 0,
              scrolledUnderElevation: 0,
              centerTitle: true,
              automaticallyImplyLeading: false,
              leadingWidth: 150,
              leading: Row(
                mainAxisSize: MainAxisSize.min,
                children: [
                  _buildModeLeading(),
                  const SizedBox(width: 4),
                  const MicroServerStatusChip(),
                ],
              ),
              title: _buildBalanceTitle(),
              actions: [_buildDeviceIdAction()],
            ),
            body: SafeArea(
              child: LayoutBuilder(
                builder: (context, constraints) {
                  return Stack(
                    children: [
                      Column(
                        children: [
                          // Page dots only. "Stream locked" chip removed while pad/display
                          // lock is active — lock is already clear from Unlock + pad state.
                          _buildPageDots(),
                          const SizedBox(height: 12),

                          if (_videoController != null &&
                              _videoController!.value.isInitialized)
                            _buildInlineVideoPlayer(),

                          Expanded(
                            child: ScrollConfiguration(
                              behavior: ScrollConfiguration.of(context)
                                  .copyWith(
                                    dragDevices: {...PointerDeviceKind.values},
                                  ),
                              child: PageView(
                                controller: _pageController,
                                physics: tvLocked
                                    ? const NeverScrollableScrollPhysics()
                                    : const PageScrollPhysics(),
                                onPageChanged: (i) {
                                  if (tvLocked && i != 1) {
                                    WidgetsBinding.instance
                                        .addPostFrameCallback((_) {
                                          if (_pageController.hasClients) {
                                            _pageController.jumpToPage(1);
                                          }
                                        });
                                    return;
                                  }
                                  setState(() {
                                    _currentPage = i;
                                    if (i == 0) _landingReplay++;
                                    if (i == 1) _streamReplay++;
                                  });
                                },
                                children: [
                                  _buildSwipePage(
                                    card: _HeroCard(
                                      figure: '$landCount',
                                      unit: landCount == 1
                                          ? 'transaction'
                                          : 'transactions',
                                      icon: _landCapture == _LandCapture.choose
                                          ? Icons.swap_horiz
                                          : _landCapture == _LandCapture.number
                                          ? Icons.phone_outlined
                                          : _landCapture == _LandCapture.sms
                                          ? Icons.content_paste_go
                                          : _landCapture == _LandCapture.tac
                                          ? Icons.vpn_key_outlined
                                          : _landCapture == _LandCapture.confirm
                                          ? Icons.hourglass_top
                                          : (update?.icon ??
                                                Icons
                                                    .account_balance_wallet_outlined),
                                      instruction:
                                          _landCapture == _LandCapture.none
                                          ? (_partialCount > 0 &&
                                                    _partialTotal <
                                                        AppConfig.mintFloorKsh
                                                ? '$_partialCount partial${_partialCount == 1 ? '' : 's'} · '
                                                      '${_partialTotal.toInt()}/${AppConfig.mintFloorKsh.toInt()} · '
                                                      'send ${(AppConfig.mintFloorKsh - _partialTotal).ceil()} more'
                                                : (update?.line ??
                                                      'send ${AppConfig.mintFloorKsh.toInt()} ksh · tap Process'))
                                          : _landGuide,
                                      meter: _landCapture == _LandCapture.none
                                          ? update?.meter
                                          : null,
                                      onChipTap:
                                          _landCapture == _LandCapture.none
                                          ? update?.onTap
                                          : null,
                                      chipLabel: update?.label,
                                      // Only the number is typed on the glass.
                                      capturing:
                                          _landCapture == _LandCapture.sms ||
                                          _landCapture == _LandCapture.number ||
                                          _landCapture == _LandCapture.choose ||
                                          _landCapture == _LandCapture.tac,
                                      inputText: _landInput.text,
                                      stats: [
                                        _HeroStat(
                                          '${Wallet.instance.balance.toStringAsFixed(1)} ST',
                                          'Balance',
                                        ),
                                        _HeroStat(
                                          _walletStatus == 'active'
                                              ? 'Active'
                                              : 'Inactive',
                                          'Wallet',
                                          dots: [_chainActive, _storeActive],
                                        ),
                                        _HeroStat(_celoBalLabel, 'CELO'),
                                      ],
                                      input: _landInput,
                                      focus: _landFocus,
                                      keyboard:
                                          _landCapture == _LandCapture.number
                                          ? TextInputType.phone
                                          : _landCapture == _LandCapture.choose
                                          ? TextInputType.text
                                          : TextInputType.multiline,
                                      onTyped: () => setState(() {}),
                                      replayTrigger: _landingReplay,
                                      errorTrigger: _landingError,
                                      // Long slow blink while a continuous process
                                      // runs: TV buffering, or a reload confirming.
                                      busy:
                                          _displayBuffering ||
                                          (_landResolveTimer?.isActive == true),
                                    ),
                                    backOnPressed: () {
                                      if (_landCapture != _LandCapture.none) {
                                        _cancelLandCapture();
                                        return;
                                      }
                                      unawaited(_exitToLanding());
                                    },
                                    processLabel:
                                        (DeviceRegistrationService
                                                    .activation
                                                    .value
                                                    .phase ==
                                                ActivationPhase.awaitingFund ||
                                            DeviceRegistrationService
                                                    .activation
                                                    .value
                                                    .phase ==
                                                ActivationPhase.failed)
                                        ? 'Copy'
                                        : DeviceRegistrationService
                                                  .activation
                                                  .value
                                                  .phase ==
                                              ActivationPhase.binding
                                        ? 'Activating…'
                                        : _landCapture == _LandCapture.choose
                                        ? 'Continue'
                                        : _landCapture == _LandCapture.number
                                        ? 'Next'
                                        : _landCapture == _LandCapture.sms
                                        ? (_landBusy
                                              ? 'Loading'
                                              : 'Paste & load')
                                        : _landCapture == _LandCapture.tac
                                        ? '…'
                                        : _landCapture == _LandCapture.confirm
                                        ? 'Check'
                                        : 'Process',
                                    processOnPressed:
                                        _landBusy ||
                                            (_landCapture ==
                                                    _LandCapture.confirm &&
                                                _landResolveTimer?.isActive ==
                                                    true)
                                        ? null
                                        : () {
                                            unawaited(processPayment());
                                          },
                                    backIcon: _landCapture == _LandCapture.none
                                        ? Icons.arrow_back
                                        : Icons.close,
                                    list: _buildFilteredTransactionList(
                                      regularTxns,
                                      emptyMessage:
                                          'No transactions available.',
                                    ),
                                  ),

                                  _buildSwipePage(
                                    card:
                                        _localPlayerActive &&
                                            _localVideoController != null &&
                                            _localVideoController!
                                                .value
                                                .isInitialized
                                        ? _buildLocalPlayerCard()
                                        : _scanStep != _ScanStep.idle
                                        ? _buildScanCard(streamCounts)
                                        : TvRemoteService.instance.isConnected
                                        ? const TvTrackpad(
                                            height: _streamCardH,
                                            asWalletCard: true,
                                          )
                                        : _buildStreamHero(
                                            entTxns.length,
                                            streamCounts,
                                          ),
                                    backOnPressed: () {
                                      if (_scanStep == _ScanStep.done) {
                                        _leaveScan(toIdle: true);
                                        return;
                                      }
                                      if (_scanStep != _ScanStep.idle) {
                                        _leaveScan(toIdle: false);
                                        return;
                                      }
                                      final locked =
                                          TvStage.instance.remotePadLocksStream;
                                      if (locked) {
                                        ScaffoldMessenger.of(
                                          context,
                                        ).showSnackBar(
                                          const SnackBar(
                                            content: Text(
                                              'Streaming locked — tap Unlock on the black bar, or end the display session',
                                            ),
                                          ),
                                        );
                                        return;
                                      }
                                      unawaited(_exitToLanding());
                                    },
                                    processLabel: _tvButtonLabel(),
                                    processOnPressed: _scanProcess(),
                                    // Remote mode on: the bar morphs to
                                    // Lock/Unlock | Launch. Launch has to stay --
                                    // with no DIAL base on the Streamer box, the
                                    // app-link launch is the ONLY way to start
                                    // the kiosk -- so the lock takes the Back
                                    // slot rather than the process slot. Back
                                    // itself is not lost: onWillPop releases the
                                    // pad and then leaves.
                                    evenSplit:
                                        _scanStep == _ScanStep.choose ||
                                        _padBarActive,
                                    splitLeft: _padBarActive
                                        ? TvStage.instance.label
                                        : 'Upload',
                                    splitRight: _padBarActive
                                        ? 'Launch'
                                        : 'Display',
                                    splitLeftPressed: _padBarActive
                                        ? () => unawaited(_tvButtonAction())
                                        : () {
                                            setState(() {
                                              _scanStep = _ScanStep.phone;
                                              _scanLine = 'resolving address';
                                            });
                                            unawaited(
                                              TvStage.localIpAddress().then((
                                                ip,
                                              ) {
                                                if (!mounted ||
                                                    _scanStep !=
                                                        _ScanStep.phone)
                                                  return;
                                                setState(() {
                                                  _scanLine = ip == null
                                                      ? 'open :8440/share on the other android device'
                                                      : 'open http://$ip:8440/share on the other android device';
                                                });
                                              }),
                                            );
                                          },
                                    splitRightPressed: _padBarActive
                                        ? () => unawaited(_handleLaunchTap())
                                        : () {
                                            setState(() {
                                              _scanStep = _ScanStep.display;
                                              _scanLine = 'probing';
                                            });
                                            unawaited(_startDisplayScan());
                                          },
                                    backIcon:
                                        _scanStep == _ScanStep.idle ||
                                            _scanStep == _ScanStep.done
                                        ? Icons.arrow_back
                                        : Icons.close,
                                    list: Expanded(
                                      child: Column(
                                        children: [
                                          _buildFilteredTransactionList(
                                            visibleEnt,
                                            emptyMessage:
                                                'No streaming content yet.',
                                          ),
                                        ],
                                      ),
                                    ),
                                  ),

                                  if (AppConfig.isAdmin ||
                                      AppConfig.isAdminRuntime)
                                    _buildAdminReloadsPage(),
                                ],
                              ),
                            ),
                          ),
                        ],
                      ),
                      _walletFadeBanner(),
                    ],
                  );
                },
              ),
            ),
          );
        },
      ),
    );
  }

  /// Stable 13-char display form of the device id (same algorithm as the
  /// old card). Full hash is what Copy puts on the clipboard.
  String _displayDeviceId(String id) {
    final legacy = RegExp(r'^device_(\d+)$').firstMatch(id);
    if (legacy != null) {
      final digits = legacy.group(1)!;
      if (digits.length >= 13) return digits.substring(digits.length - 13);
      return digits.padLeft(13, '0');
    }
    if (id.isEmpty || id == 'unknown') return '0000000000000';
    var acc = BigInt.zero;
    for (final code in id.codeUnits) {
      acc =
          (acc * BigInt.from(31) + BigInt.from(code)) %
          BigInt.from(10000000000000);
    }
    return acc.toString().padLeft(13, '0');
  }

  void _copyDeviceId() {
    final id = deviceId ?? '';
    if (id.isEmpty) return;
    Clipboard.setData(ClipboardData(text: id));
    if (!mounted) return;
    ScaffoldMessenger.of(context).showSnackBar(
      const SnackBar(
        content: Text('Device ID copied to clipboard'),
        backgroundColor: Color(0xFFEC5D10),
        duration: Duration(seconds: 2),
      ),
    );
  }

  /// Top bar matching the landing-page AppBar:
  /// left = Re/Tw · center = balance (+ offline) · right = 13-char id + copy
  Widget _buildModeLeading() {
    const orange = Color(0xFFEC5D10);
    final modeLabel = isTweakedAccount ? 'Tw' : 'Re';
    return Center(
      child: Padding(
        padding: const EdgeInsets.only(left: 12.0),
        child: Text(
          modeLabel,
          style: AppTextStyles.statValue.copyWith(
            color: orange,
            fontWeight: FontWeight.w700,
            fontSize: 16,
          ),
        ),
      ),
    );
  }

  Widget _buildBalanceTitle() {
    final offline = Wallet.instance.isOffline;
    return Column(
      mainAxisSize: MainAxisSize.min,
      children: [
        FittedBox(
          fit: BoxFit.scaleDown,
          child: Text(
            '${Wallet.instance.balance} st',
            style: AppTextStyles.statValue.copyWith(color: Colors.orangeAccent),
          ),
        ),
        if (offline)
          Text(
            'Offline · last known',
            style: GoogleFonts.poppins(
              fontSize: 9,
              fontStyle: FontStyle.italic,
              color: Colors.black54,
            ),
          ),
      ],
    );
  }

  Widget _buildDeviceIdAction() {
    const orange = Color(0xFFEC5D10);
    final shortId = _displayDeviceId(deviceId ?? 'unknown');
    return Row(
      mainAxisSize: MainAxisSize.min,
      children: [
        Text(
          shortId,
          style: GoogleFonts.poppins(
            fontSize: 12,
            fontWeight: FontWeight.w500,
            color: Colors.black87,
          ),
        ),
        IconButton(
          icon: const Icon(Icons.copy, size: 16, color: orange),
          tooltip: 'Copy full device ID',
          onPressed: _copyDeviceId,
          padding: EdgeInsets.zero,
          constraints: const BoxConstraints(minWidth: 32, minHeight: 32),
        ),
      ],
    );
  }

  /// One full swiped page: card + Back/Process button group + separator +
  /// list, exactly the same structure Regular always had -- Streaming just
  /// supplies different content into the same shell.
  Widget _buildSwipePage({
    required Widget card,
    required VoidCallback backOnPressed,
    required String processLabel,
    required VoidCallback? processOnPressed,
    required Widget list,
    bool evenSplit = false,
    String splitLeft = '',
    String splitRight = '',
    VoidCallback? splitLeftPressed,
    VoidCallback? splitRightPressed,
    IconData backIcon = Icons.arrow_back,
  }) {
    // Colour scheme from the hero-card redesign: the bar is now ink-black
    // with beige type, so the orange hero card above it is the one bright
    // block on the page. Geometry -- grouping, 1:4 split, 3px dividers,
    // paddings, radii, the Upload|Display morph -- is unchanged on purpose.
    const barFill = Color(0xFF141414);
    const barInk = Color(0xFFF8EEE4);
    Color inkFor(VoidCallback? onPressed) =>
        onPressed == null ? barInk.withOpacity(0.4) : barInk;

    Widget barLabel(String label, VoidCallback? onPressed) {
      return ElevatedButton(
        onPressed: onPressed,
        style: ElevatedButton.styleFrom(
          backgroundColor: Colors.transparent,
          foregroundColor: barInk,
          disabledForegroundColor: barInk.withOpacity(0.4),
          padding: const EdgeInsets.symmetric(vertical: 22.5),
          shadowColor: Colors.transparent,
          elevation: 0,
        ),
        // buttonPrimary hard-codes black text -- invisible on the black bar.
        child: Text(
          label,
          style: AppTextStyles.buttonPrimary.copyWith(color: inkFor(onPressed)),
        ),
      );
    }

    final buttonRow = evenSplit
        ? Row(
            children: [
              Expanded(child: barLabel(splitLeft, splitLeftPressed)),
              Container(
                width: 3.0,
                height: 65.0,
                color: barInk.withOpacity(0.9),
              ),
              Expanded(child: barLabel(splitRight, splitRightPressed)),
            ],
          )
        : Row(
            children: [
              Expanded(
                flex: 1,
                child: ElevatedButton(
                  onPressed: backOnPressed,
                  style: ElevatedButton.styleFrom(
                    backgroundColor: Colors.transparent,
                    foregroundColor: barInk,
                    padding: const EdgeInsets.symmetric(vertical: 18.0),
                    shadowColor: Colors.transparent,
                    elevation: 0,
                  ),
                  child: Icon(backIcon, color: barInk),
                ),
              ),
              Container(
                width: 3.0,
                height: 65.0,
                color: barInk.withOpacity(0.9),
                margin: const EdgeInsets.symmetric(horizontal: 2.0),
              ),
              const SizedBox(width: 4.0),
              Expanded(
                flex: 4,
                child: ElevatedButton(
                  onPressed: processOnPressed,
                  style: ElevatedButton.styleFrom(
                    backgroundColor: Colors.transparent,
                    foregroundColor: barInk,
                    disabledForegroundColor: barInk.withOpacity(0.4),
                    padding: const EdgeInsets.symmetric(vertical: 22.5),
                    shadowColor: Colors.transparent,
                    elevation: 0,
                  ),
                  child: Row(
                    mainAxisAlignment: MainAxisAlignment.center,
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      if (processLabel == 'Lock' ||
                          processLabel == 'Unlock') ...[
                        Icon(
                          processLabel == 'Lock' ? Icons.lock : Icons.lock_open,
                          size: 20,
                          color: inkFor(processOnPressed),
                        ),
                        const SizedBox(width: 8),
                      ],
                      Text(
                        processLabel,
                        style: AppTextStyles.buttonPrimary.copyWith(
                          color: inkFor(processOnPressed),
                        ),
                      ),
                    ],
                  ),
                ),
              ),
            ],
          );

    return Column(
      children: [
        card,
        Container(
          margin: const EdgeInsets.symmetric(horizontal: 16.0, vertical: 8.0),
          decoration: BoxDecoration(
            border: Border.all(color: barFill.withOpacity(0.25), width: 1.5),
            borderRadius: BorderRadius.circular(12.0),
          ),
          child: Container(
            decoration: BoxDecoration(
              color: barFill,
              borderRadius: BorderRadius.circular(10.5),
            ),
            child: buttonRow,
          ),
        ),
        Container(
          margin: const EdgeInsets.symmetric(horizontal: 16.0, vertical: 8.0),
          height: 1.5,
          color: const Color(0xFFEC5D10).withOpacity(0.2),
        ),
        list,
      ],
    );
  }

  /// 2-dot page indicator, anchored right above the swiped content at the
  /// same horizontal margin as WalletStatusCard (16.0) so it reads as
  /// belonging to the card despite living outside the PageView. Active dot
  /// in the standard orange, inactive dots in a muted version of it --
  /// keeping the same single-accent-color language used everywhere else.
  Widget _buildPageDots() {
    return Padding(
      padding: const EdgeInsets.symmetric(horizontal: 16.0, vertical: 6.0),
      child: Row(
        mainAxisAlignment: MainAxisAlignment.center,
        children: List.generate(
          (AppConfig.isAdmin || AppConfig.isAdminRuntime) ? 3 : 2,
          (i) {
            final active = i == _currentPage;
            return AnimatedContainer(
              duration: const Duration(milliseconds: 200),
              margin: const EdgeInsets.symmetric(horizontal: 3),
              width: active ? 18 : 6,
              height: 6,
              decoration: BoxDecoration(
                color: active
                    ? const Color(0xFFEC5D10)
                    : const Color(0xFFEC5D10).withOpacity(0.3),
                borderRadius: BorderRadius.circular(3),
              ),
            );
          },
        ),
      ),
    );
  }

  List<Tx> _mergeTxLists(List<Tx> local, List<Tx> remote) {
    final map = <String, Tx>{};
    for (final x in local) {
      map[x.transactionId ?? 'id_${x.id}'] = x;
    }
    for (final x in remote) {
      map[x.transactionId ?? 'id_${x.id}'] = x;
    }
    var out = map.values.toList();
    // Drop synthetic credit_chainz_* seeds when a real credit/gift exists (double entry).
    final hasRealCredit = out.any((t) {
      final id = t.transactionId ?? '';
      final isCredit =
          t.type == 'credit' || t.type == 'gift' || t.type == 'purchase_token';
      return isCredit && !id.startsWith('credit_chainz_');
    });
    if (hasRealCredit) {
      out = out
          .where((t) => !(t.transactionId ?? '').startsWith('credit_chainz_'))
          .toList();
    }
    // NOTE: there used to also be a step here that collapsed any credit/gift
    // rows sharing the same (type, amount) pair, on the assumption that a
    // repeated amount meant a duplicate (synthetic-seed-vs-real-record)
    // entry. That assumption was wrong -- two genuinely separate top-ups of
    // the same amount (e.g. topping up 120 ST twice) share a (type, amount)
    // key too, so that step was silently hiding real transactions: 5 actual
    // credits could collapse down to 3 visible rows whenever amounts
    // repeated. The map above (keyed by transactionId, falling back to
    // `id_$id`) already prevents the one case that step was meant to catch
    // -- the same record appearing in both the local cache and a live poll
    // -- without touching distinct transactions that merely share an
    // amount, and the credit_chainz_ synthetic-seed filter just above handles
    // the placeholder-vs-confirmed-record case by transaction id, not by
    // amount. So nothing further is needed here.
    //
    // Standardize credit-type transactions (gift, credit, purchase_token) that
    // represent the same payment. This prevents the "double entry" issue where
    // token reloads through tac-codes or SMS flow create both a purchase_token
    // (gold coin) and a credit (regular design) transaction item. The
    // purchase_token type takes priority as the standardized LOAD behavior.
    out = _standardizeCreditTypes(out);
    out.sort((a, b) => (b.createdAt ?? '').compareTo(a.createdAt ?? ''));
    return out;
  }

  (int downloading, int completed) _computeStreamCounts(List<Tx> entTxns) {
    if (AppConfig.isGarageMode) {
      return (1, 1); // 1 notStarted, 1 downloading, 1 completed, by design
    }
    var downloading = 0;
    var completed = 0;
    for (final txn in entTxns) {
      final record = txn.transactionId != null
          ? TorrentDownloadService.instance.statusForTransaction(
              txn.transactionId!,
            )
          : null;
      if (record?.state == DownloadState.downloading) downloading++;
      if (record?.state == DownloadState.completed) completed++;
    }
    return (downloading, completed);
  }

  /// Renders a single transaction row/card — extracted from the old inline
  /// ListView.builder itemBuilder so it can be reused across the Regular
  /// and Streaming filtered lists (see _buildFilteredTransactionList).
  // ---------------------------------------------------------------------
  // Figma design language — file DNWOBWhpm9VyT6au5JW04W, node 1843:153.
  // Tokens taken straight from the design rather than re-derived by eye.
  static const _kCardFill = Color(0xFFF8EEE4); // card body (soft beige)
  static const _kAccent = Color(
    0xFFEC5D10,
  ); // action button + badges (aligned to app token)
  static const _kPlaceholder = Color(0xFFD9D9D9); // thumb bg + progress track

  bool _isTacTxn(Tx txn) {
    final item = (txn.item ?? '').toUpperCase();
    final id = (txn.transactionId ?? '').toUpperCase();
    final cat = (txn.category ?? '').toUpperCase();
    return item.contains('TAC-') ||
        item.startsWith('TAC ') ||
        id.contains('TAC-') ||
        id.startsWith('TAC_') ||
        cat == 'TAC' ||
        cat.contains('TAC');
  }

  /// Single canonical code: TAC-XXXXXXXX (no "TAC TAC-…" duplication).
  String _tacCodeOf(Tx txn) {
    final blob = '${txn.item ?? ''} ${txn.transactionId ?? ''}';
    final m = RegExp(
      r'TAC-?([A-Za-z0-9]{6,12})',
      caseSensitive: false,
    ).firstMatch(blob);
    if (m != null) return 'TAC-${m.group(1)!.toUpperCase()}';
    final raw = (txn.item ?? '').trim();
    return raw.isEmpty ? 'TAC' : raw;
  }

  String _categoryLabel(String? category) {
    switch (category) {
      case 'pr.physical_plus':
        return 'Delivery: Pr';
      case 'pu.physical_plus':
        return 'Delivery: Pu';
      case 'pu.callback':
        return 'Callback';
      case 'ent.movies':
        return 'Movies';
      case 'ent.tv_shows':
        return 'TV Shows';
      default:
        return 'Purchase';
    }
  }

  /// Fills Figma's description slot with real data (date / reference).
  /// The design shows lorem ipsum there, so the intended content is a guess —
  /// this at least avoids inventing copy.
  /// Parse a transaction timestamp to the device's local time. chainz2 emits
  /// naive-UTC ISO (no 'Z'), which Dart would read as local and show 3h behind
  /// in EAT — so a tz-less string is reinterpreted as UTC before converting.
  static DateTime? _txnLocal(String? iso) {
    if (iso == null || iso.isEmpty) return null;
    var dt = DateTime.tryParse(iso);
    if (dt == null) return null;
    if (!dt.isUtc && !RegExp(r'(Z|[+-]\d\d:?\d\d)$').hasMatch(iso)) {
      dt = DateTime.utc(
        dt.year,
        dt.month,
        dt.day,
        dt.hour,
        dt.minute,
        dt.second,
        dt.millisecond,
      );
    }
    return dt.toLocal();
  }

  String _fmtBytes(int? bytes) {
    if (bytes == null || bytes <= 0) return '';
    const kb = 1024.0, mb = kb * 1024, gb = mb * 1024;
    if (bytes >= gb) {
      final v = bytes / gb;
      return '${v.toStringAsFixed(v >= 10 ? 0 : 1)} GB';
    }
    if (bytes >= mb) {
      final v = bytes / mb;
      return '${v.toStringAsFixed(v >= 100 ? 0 : 1)} MB';
    }
    if (bytes >= kb) return '${(bytes / kb).toStringAsFixed(0)} KB';
    return '$bytes B';
  }

  String? _downloadSizeLabel(Tx txn) {
    final tid = txn.transactionId;
    DownloadRecord? d;
    if (tid != null && tid.isNotEmpty) {
      d = TorrentDownloadService.instance.statusForTransaction(tid);
    }
    if (d == null) {
      final name = (txn.item ?? '').trim();
      if (name.isNotEmpty) {
        for (final r in TorrentDownloadService.instance.records) {
          if (r.itemName == name ||
              r.itemName.contains(name) ||
              name.contains(r.itemName)) {
            d = r;
            break;
          }
        }
      }
    }
    return _fmtBytes(d?.totalBytes);
  }

  String? _rowDescription(Tx txn) {
    final parts = <String>[];
    final dt = _txnLocal(txn.createdAt);
    if (dt != null) {
      final now = DateTime.now();
      final today = DateTime(now.year, now.month, now.day);
      final day = DateTime(dt.year, dt.month, dt.day);
      final hh = dt.hour.toString().padLeft(2, '0');
      final mm = dt.minute.toString().padLeft(2, '0');
      if (day == today) {
        parts.add('Today $hh:$mm');
      } else {
        const months = [
          'Jan',
          'Feb',
          'Mar',
          'Apr',
          'May',
          'Jun',
          'Jul',
          'Aug',
          'Sep',
          'Oct',
          'Nov',
          'Dec',
        ];
        parts.add('${dt.day} ${months[dt.month - 1]} $hh:$mm');
      }
    }
    final tag = _rowTag(txn);
    if (tag.isNotEmpty) parts.add(tag);
    // Download size for ENT rows (visible before / during download when known)
    final isEnt =
        txn.category == 'ent.movies' || txn.category == 'ent.tv_shows';
    if (isEnt && (txn.type == 'item_purchase' || txn.type == 'debit')) {
      final sz = _downloadSizeLabel(txn);
      if (sz != null && sz.isNotEmpty) parts.add(sz);
    }
    return parts.isEmpty ? null : parts.join(' · ');
  }

  String _rowTag(Tx txn) {
    if (_isTacTxn(txn)) return 'TAC';
    switch (txn.type) {
      case 'gift':
      case 'credit':
        return 'Gift';
      case 'purchase_token':
        return 'Load';
      default:
        return _categoryLabel(txn.category);
    }
  }

  String _rowTitle(Tx txn) {
    if (_isTacTxn(txn)) return _tacCodeOf(txn);
    switch (txn.type) {
      case 'gift':
      case 'credit':
      case 'purchase_token':
        return 'Token credit';
      default:
        final name = (txn.item ?? '').trim();
        return name.isEmpty ? _rowTag(txn) : name;
    }
  }

  String _rowAmount(Tx txn) {
    final creditTypes = {
      'gift',
      'credit',
      'purchase_token',
      'zap_completion_customer',
      'zap_completion_tweaker',
    };
    final amt = txn.amount.abs();
    if (amt == 0) return 'Free';
    if (_isTacTxn(txn) || creditTypes.contains(txn.type)) {
      return '+${amt.toStringAsFixed(0)} ST';
    }
    return '−${amt.toStringAsFixed(0)} ST';
  }

  /// ENT row state, collapsed into what the Figma anatomy actually needs:
  /// a single button label + a progress value for the persistent track.
  /// Replaces the old per-state widget switch — with the split button gone,
  /// the % lives in the track, not in the button.
  ({String label, VoidCallback? onPressed, double? progress}) _remoteState(
    Tx txn,
  ) {
    if (AppConfig.isGarageMode) {
      switch (txn.transactionId) {
        case _garageEntSetupTxnId:
          return (
            label: _displayPaired ? 'Connected' : 'Setup',
            onPressed: _showDisplaySetupSheet,
            progress: null,
          );
        case _garageEntDownloadTxnId:
          return (
            label: 'Start',
            onPressed: () => ScaffoldMessenger.of(context).showSnackBar(
              const SnackBar(
                content: Text('Garage mode: static preview, no real download'),
              ),
            ),
            progress: 0.0,
          );
        case _garageEntDownloadingTxnId:
          return (label: 'Downloading 47%', onPressed: null, progress: 0.47);
        case _garageEntPlayTxnId:
          // Completed → Class B1 rule: bar = 0.5 (value received = cost paid)
          return (
            label: 'Play',
            onPressed: _playGarageModePlaceholder,
            progress: 0.5,
          );
      }
    }

    final id = txn.transactionId;
    final d = id != null
        ? TorrentDownloadService.instance.statusForTransaction(id)
        : null;
    if (d == null) {
      // Real-pipeline test entry: kick off an actual download the first
      // time this button is pressed, using the real torrent engine — no
      // synthetic state, no backend dependency beyond the app's own
      // embedded microserver.
      if (id == _garageEntRealDownloadTxnId) {
        return (
          label: 'Download (test)',
          onPressed: () => TorrentDownloadService.instance.startDownload(
            episodeId: _garageEntRealDownloadTxnId,
            itemName: 'Big Buck Bunny',
            magnetUri: _bigBuckBunnyMagnet,
            transactionId: _garageEntRealDownloadTxnId,
          ),
          progress: 0.0,
        );
      }
      return (
        label: 'Remote',
        onPressed: () => ScaffoldMessenger.of(context).showSnackBar(
          const SnackBar(
            content: Text('No download linked to this purchase yet'),
          ),
        ),
        progress: null,
      );
    }
    switch (d.state) {
      case DownloadState.notStarted:
        final sz = _fmtBytes(d.totalBytes);
        return (
          label: sz.isEmpty ? 'Download' : 'Download · $sz',
          onPressed: () =>
              TorrentDownloadService.instance.retryDownload(d.episodeId),
          progress: 0.0,
        );
      case DownloadState.downloading:
        final p = d.progress.clamp(0.0, 1.0);
        // Pausable: tap toggles to Resume. Also runs stuck-detection so a
        // stalled download flips to failed (Restart) instead of spinning.
        TorrentDownloadService.instance.checkStuck(d.episodeId, p);
        // Just-restarted torrents re-fetch metadata / re-hash their partial
        // file first: show "Resuming" so the bar isn't read as a reset.
        if (TorrentDownloadService.instance.isVerifying(d.episodeId)) {
          return (
            label: p > 0
                ? 'Resuming ${(p * 100).toStringAsFixed(0)}%'
                : 'Resuming…',
            onPressed: null,
            progress: p,
          );
        }
        return (
          label: 'Downloading ${(p * 100).toStringAsFixed(0)}% · Pause',
          onPressed: () =>
              TorrentDownloadService.instance.pauseDownload(d.episodeId),
          progress: p,
        );
      case DownloadState.paused:
        final p = d.progress.clamp(0.0, 1.0);
        return (
          label: 'Paused ${(p * 100).toStringAsFixed(0)}% · Resume',
          onPressed: () =>
              TorrentDownloadService.instance.resumeDownload(d.episodeId),
          progress: p,
        );
      case DownloadState.completed:
        // Completed → Class B1 rule: bar = 0.5 (balanced exchange; item delivered).
        // Paired display wins; label mutates rather than growing a second
        // button (Figma 1843:153 carries exactly one action).
        // A known kiosk (HTTP probe, mDNS or share handshake) makes it Play
        // on display. Pairing the remote is not required for streaming, so a
        // failed pairing no longer takes this away.
        if (_displayPaired && _displayClientIp != null) {
          // Morph the label through the play-on-display phases so the button is
          // the third surface showing the preload: idle → loading % → playing,
          // with the loading state sitting between the two labels.
          final isActive =
              txn.transactionId != null &&
              txn.transactionId == _displayActiveTxnId;
          final stage = _playbackStatus?['current_stage'] as String?;
          final label = !isActive
              ? 'Play on display'
              : stage == 'playing / pause'
              ? '● Playing'
              : _displayBuffering
              ? 'Loading ${(_displayBufferPct * 100).round()}%'
              : 'Play on display';
          return (
            label: label,
            onPressed: () => unawaited(_streamToDisplay(txn)),
            progress: 0.5,
          );
        }
        return (
          label: 'Play',
          onPressed: () => _playDownload(d),
          progress: 0.5,
        );
      case DownloadState.failed:
        final sz = _fmtBytes(d.totalBytes);
        return (
          label: sz.isEmpty ? 'Restart' : 'Restart · $sz',
          onPressed: () =>
              TorrentDownloadService.instance.retryDownload(d.episodeId),
          progress: null,
        );
    }
  }

  /// open_file hands the file to another app (e.g. VLC) via a content://
  /// URI, but on Android <=32 it still refuses unless READ_EXTERNAL_STORAGE
  /// is granted at runtime -- declaring it in the manifest isn't enough.
  /// Without this request first, OpenFile.open() fails with
  /// "Permission denied: android.permission.READ_EXTERNAL_STORAGE" even
  /// though the file is sitting right there.
  Future<bool> _ensureStoragePermissionForPlayback() async {
    if (!Platform.isAndroid) return true;
    final sdkInt = (await DeviceInfoPlugin().androidInfo).version.sdkInt;
    if (sdkInt >= 33) return true; // scoped storage covers app-private files
    final status = sdkInt >= 30
        ? await Permission.manageExternalStorage.request()
        : await Permission.storage.request();
    return status.isGranted;
  }

  bool _inPip = false;
  bool _pipChromeVisible = false;
  Timer? _pipChromeTimer;
  Timer? _pipExpandTimer;
  StreamSubscription? _pipSub;

  void _listenPipEvents() {
    if (!Platform.isAndroid) return;
    _pipSub?.cancel();
    _pipSub = const EventChannel('loca_v6/pip_events')
        .receiveBroadcastStream()
        .listen((dynamic event) {
          if (event is Map) {
            final wasInPip = _inPip;
            final inPip = event.containsKey('inPip')
                ? event['inPip'] == true
                : _inPip;
            if (event.containsKey('inPip') && mounted && inPip != _inPip) {
              setState(() {
                _inPip = inPip;
                if (!inPip) _pipChromeVisible = false;
              });
            }
            if (wasInPip != inPip && event['pipClosed'] != true) {
              // Surface rebuild can report position 0 for a moment. Keep the
              // real playhead across that gap.
              _holdPlayheadUntil = DateTime.now().add(
                const Duration(seconds: 2),
              );
            }
            if (wasInPip && !inPip && _pageController.hasClients) {
              // Same landing as the entertainment cover Display button.
              _pageController.jumpToPage(1);
              if (mounted) setState(() => _currentPage = 1);
            }
            final action = event['pipAction'] as String?;
            final closed = event['pipClosed'] == true;
            if (closed) {
              // X on the PiP window. Pause in place; do not restart or drop
              // the playhead. A finished title stays finished.
              _pipExpandTimer?.cancel();
              _pipUserClosed = true;
              unawaited(_pauseKeepingPlace());
            } else if (action != null) {
              if (action == 'rew') {
                _localTransport('seek_by', positionMs: -10000);
              } else if (action == 'fwd') {
                _localTransport('seek_by', positionMs: 10000);
              } else {
                final c = _localVideoController;
                _localTransport(
                  (c?.value.isPlaying ?? false) ? 'pause' : 'play',
                );
              }
            }
            // Expand from PiP back into the app — same playhead, keep playing.
            // Delay so a close (X) event, which can arrive just after inPip=false,
            // can cancel this and stay paused.
            if (!closed && wasInPip && !inPip) {
              _schedulePipContinue();
            }
          }
        }, onError: (e) => debugPrint('PiP events: $e'));
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    super.didChangeAppLifecycleState(state);
    if (state == AppLifecycleState.resumed) {
      unawaited(MicroServerHealth.instance.ensure());
      unawaited(AppUpdateService.instance.check());
      unawaited(Wallet.instance.refreshWallet());
      if (_localPlayerActive && _pageController.hasClients) {
        _pageController.jumpToPage(1);
        if (mounted) setState(() => _currentPage = 1);
      }
    }
    // Flush the playhead before a RAM kill so the next Play is a resume.
    if (state == AppLifecycleState.paused ||
        state == AppLifecycleState.detached ||
        state == AppLifecycleState.hidden) {
      unawaited(_savePlaybackBookmark());
    }
    if (!_localPlayerActive || _localVideoController == null) return;
    final playing =
        _localVideoController!.value.isPlaying ||
        _playbackStatus?['playing'] == true;

    // Leave app mid-play → PiP (backup to onUserLeaveHint).
    // Skip when the user just closed the PiP window.
    if (!_pipUserClosed &&
        !_inPip &&
        playing &&
        _currentPage == 1 &&
        (state == AppLifecycleState.inactive ||
            state == AppLifecycleState.paused ||
            state == AppLifecycleState.hidden)) {
      _enterPip();
    }

    // Expand / return to foreground. Closed PiP stays paused.
    if (state == AppLifecycleState.resumed && _localPlayerActive) {
      if (_pipUserClosed) {
        _pipExpandTimer?.cancel();
        _pipUserClosed = false;
        return;
      }
      _schedulePipContinue();
    }
  }

  void _schedulePipContinue() {
    _pipExpandTimer?.cancel();
    _pipExpandTimer = Timer(const Duration(milliseconds: 400), () {
      if (!mounted || _pipUserClosed || _inPip) return;
      unawaited(_continueAfterPipExpand());
    });
  }

  Future<void> _setKeepScreenOn(bool enabled) async {
    if (!Platform.isAndroid) return;
    try {
      await _pipChannel.invokeMethod('setKeepScreenOn', {'enabled': enabled});
    } catch (e) {
      debugPrint('setKeepScreenOn failed: $e');
    }
  }

  Future<void> _setPreferPip(bool enabled) async {
    if (!Platform.isAndroid) return;
    try {
      // Match the in-app stream card (20% taller than the 160px wallet card).
      final screenW = MediaQuery.of(context).size.width;
      final cardW = (screenW - 32).clamp(160.0, 800.0);
      const cardH = _streamCardH;
      int w = cardW.round().clamp(1, 10000);
      int h = cardH.round().clamp(1, 10000);
      await _pipChannel.invokeMethod('setPreferPip', {
        'enabled': enabled,
        'aspectWidth': w,
        'aspectHeight': h,
      });
    } catch (e) {
      debugPrint('setPreferPip failed: $e');
    }
  }

  Future<void> _enterPip() async {
    if (!Platform.isAndroid || !_localPlayerActive) return;
    try {
      await _setPreferPip(true);
      final ok = await _pipChannel.invokeMethod<bool>('enter');
      debugPrint('PiP enter → $ok');
    } catch (e) {
      debugPrint('PiP enter failed: $e');
    }
  }

  String? _bookmarkKeyFor(DownloadRecord? d) {
    if (d == null) return null;
    if (d.episodeId.isNotEmpty) return d.episodeId;
    final path = d.filePath;
    if (path != null && path.isNotEmpty) return path;
    return d.transactionId;
  }

  bool _watchCompleted(int pos, int dur, {bool playerCompleted = false}) {
    if (playerCompleted) return true;
    if (dur <= 0) return false;
    return pos >= dur - 2000;
  }

  Future<void> _writeBookmark(
    String key,
    int pos,
    int dur,
    bool completed,
  ) async {
    try {
      final prefs = await SharedPreferences.getInstance();
      await prefs.setString(
        'loca_pb_$key',
        jsonEncode({'p': completed ? 0 : pos, 'd': dur, 'c': completed}),
      );
    } catch (e) {
      debugPrint('bookmark save failed: $e');
    }
  }

  Future<void> _savePlaybackBookmark() async {
    if (_dropBookmark) return;
    final key = _bookmarkKeyFor(_localDownload);
    if (key == null) return;
    final c = _localVideoController;
    final playerDone = c?.value.isCompleted ?? false;
    var pos = c?.value.position.inMilliseconds ?? _lastStablePosMs;
    final dur =
        c?.value.duration.inMilliseconds ??
        ((_playbackStatus?['duration_ms'] as num?)?.toInt() ?? 0);
    final holding =
        _holdPlayheadUntil != null &&
        DateTime.now().isBefore(_holdPlayheadUntil!);
    if (holding && !playerDone && pos < 1000 && _lastStablePosMs > 1500) {
      pos = _lastStablePosMs;
    }
    await _writeBookmark(
      key,
      pos,
      dur,
      _watchCompleted(pos, dur, playerCompleted: playerDone),
    );
  }

  Future<({int pos, int dur, bool completed})?> _readBookmark(
    String key,
  ) async {
    try {
      final prefs = await SharedPreferences.getInstance();
      final raw = prefs.getString('loca_pb_$key');
      if (raw == null || raw.isEmpty) return null;
      final decoded = jsonDecode(raw);
      if (decoded is! Map) return null;
      return (
        pos: (decoded['p'] as num?)?.toInt() ?? 0,
        dur: (decoded['d'] as num?)?.toInt() ?? 0,
        completed: decoded['c'] == true,
      );
    } catch (_) {
      return null;
    }
  }

  Future<void> _clearBookmark(String key) async {
    try {
      final prefs = await SharedPreferences.getInstance();
      await prefs.remove('loca_pb_$key');
    } catch (e) {
      debugPrint('bookmark clear failed: $e');
    }
  }

  Future<void> _saveDisplayBookmarkFromStatus() async {
    try {
      final s = _playbackStatus ?? DisplayStreamingService.instance.status;
      final pos = (s?['position_ms'] as num?)?.toInt() ?? 0;
      final dur = (s?['duration_ms'] as num?)?.toInt() ?? 0;
      if (pos < 1500) return;
      DownloadRecord? d = _localDownload;
      final txnId = _playingTxnId;
      if (d == null && txnId != null) {
        d = TorrentDownloadService.instance.statusForTransaction(txnId);
      }
      final key = _bookmarkKeyFor(d);
      if (key == null) return;
      await _writeBookmark(key, pos, dur, _watchCompleted(pos, dur));
      _lastStablePosMs = pos;
    } catch (e) {
      debugPrint('display bookmark save failed: $e');
    }
  }

  /// Back to landing, PiP close, or process teardown: pause and keep the
  /// playhead. Stop is the only action that restarts from the beginning.
  Future<void> _pauseKeepingPlace() async {
    if (!_localPlayerActive && _localVideoController == null) return;
    final c = _localVideoController;
    if (c != null && c.value.isInitialized && c.value.isPlaying) {
      try {
        if (mounted) _holdPlayIntent(false);
        await c.pause();
      } catch (e) {
        debugPrint('pause-for-leave failed: $e');
      }
    }
    await _savePlaybackBookmark();
    if (!Platform.isAndroid) return;
    try {
      await _pipChannel.invokeMethod('setPipPlaying', {'playing': false});
    } catch (_) {}
    await _setPreferPip(false);
  }

  Future<void> _exitToLanding() async {
    await _pauseKeepingPlace();
    if (!mounted) return;
    Navigator.of(context).popUntil((route) => route.isFirst);
  }

  /// PiP expand: keep the same playhead. If the surface reset to 0, seek back.
  Future<void> _continueAfterPipExpand() async {
    if (_pipUserClosed) return;
    final c = _localVideoController;
    if (c == null || !_localPlayerActive || !c.value.isInitialized) return;
    final saved = _lastStablePosMs;
    final cur = c.value.position.inMilliseconds;
    if (!c.value.isCompleted && saved > 2000 && cur + 1500 < saved) {
      try {
        await c.seekTo(Duration(milliseconds: saved));
      } catch (e) {
        debugPrint('pip expand seek failed: $e');
      }
    }
    final wantPlay = _playbackStatus?['playing'] != false;
    if (wantPlay && !c.value.isPlaying && !c.value.isCompleted) {
      try {
        await c.play();
      } catch (e) {
        debugPrint('pip expand play failed: $e');
      }
    }
  }

  void _disposeLocalPlayer() {
    unawaited(_setKeepScreenOn(false));
    unawaited(
      SystemChrome.setPreferredOrientations(const [
        DeviceOrientation.portraitUp,
        DeviceOrientation.portraitDown,
        DeviceOrientation.landscapeLeft,
        DeviceOrientation.landscapeRight,
      ]),
    );
    unawaited(SystemChrome.setEnabledSystemUIMode(SystemUiMode.edgeToEdge));

    _setPreferPip(false);
    _localVideoController?.removeListener(_onLocalVideoTick);
    _localVideoController?.dispose();
    _localVideoController = null;
    _localDownload = null;
    _localPlayerActive = false;
    _localFullscreen = false;
    _inPip = false;
    if (_playingTxnId != null) {
      _playingTxnId = null;
      _playbackStatus = null;
    }
  }

  int _lastPlayheadPaintMs = 0;
  DateTime? _playIntentUntil;
  bool? _playIntent;

  void _holdPlayIntent(bool playing) {
    _playIntent = playing;
    _playIntentUntil = DateTime.now().add(const Duration(milliseconds: 1200));
    _playbackStatus = {...?_playbackStatus, 'playing': playing};
    if (mounted) setState(() {});
  }

  bool _playingForUi(bool controllerPlaying) {
    final until = _playIntentUntil;
    if (until != null && DateTime.now().isBefore(until)) {
      if (controllerPlaying == _playIntent) {
        _playIntentUntil = null;
      } else {
        return _playIntent ?? controllerPlaying;
      }
    }
    return controllerPlaying;
  }

  void _onLocalVideoTick() {
    final c = _localVideoController;
    if (c == null || !mounted) return;
    final v = c.value;
    final dur = v.duration.inMilliseconds;
    final pos = v.position.inMilliseconds;
    final holding =
        _holdPlayheadUntil != null &&
        DateTime.now().isBefore(_holdPlayheadUntil!);
    if (!holding || pos > 1500 || v.isCompleted) {
      _lastStablePosMs = pos;
    }
    final playing = _playingForUi(v.isPlaying);
    final wasPlaying = _playbackStatus?['playing'] == true;
    final playingChanged = wasPlaying != playing;
    final now = DateTime.now().millisecondsSinceEpoch;
    if (now - _lastBookmarkWriteMs > 1000) {
      _lastBookmarkWriteMs = now;
      unawaited(_savePlaybackBookmark());
    }
    // Position ticks must not rebuild the transaction list every frame.
    if (!playingChanged && now - _lastPlayheadPaintMs < 1000) {
      _playbackStatus = {
        'playing': playing,
        'position_ms': pos,
        'duration_ms': dur,
        'played': dur > 0 ? (pos / dur).clamp(0.0, 1.0) : 0.0,
        'buffered_ahead': 0.0,
        'fullscreen': _localFullscreen,
      };
      return;
    }
    _lastPlayheadPaintMs = now;
    setState(() {
      _playbackStatus = {
        'playing': playing,
        'position_ms': pos,
        'duration_ms': dur,
        'played': dur > 0 ? (pos / dur).clamp(0.0, 1.0) : 0.0,
        'buffered_ahead': 0.0,
        'fullscreen': _localFullscreen,
      };
    });
  }

  Future<void> _playDownload(DownloadRecord download) async {
    final path = download.filePath;
    if (path == null) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          const SnackBar(content: Text('File path missing for this download')),
        );
      }
      return;
    }
    if (!await _ensureStoragePermissionForPlayback()) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          const SnackBar(
            content: Text(
              'Storage permission is required to play the download',
            ),
          ),
        );
      }
      return;
    }

    // Phone-local player: replace stream card; TV path stubbed.
    try {
      await _savePlaybackBookmark();
      _disposeLocalPlayer();
      final file = File(path);
      if (!await file.exists()) {
        if (mounted) {
          ScaffoldMessenger.of(context).showSnackBar(
            const SnackBar(content: Text('Download file not found on device')),
          );
        }
        return;
      }
      // VLC-like resilience: hardware decode first, then software-only on a
      // codec-open failure (some phones expose a HW decoder that can't open
      // the stream -> "Could not open codec"). Software decodes anything the
      // bundled ffmpeg supports.
      MpvVideoController ctrl = MpvVideoController.file(file);
      try {
        await ctrl.initialize();
      } catch (e) {
        ctrl.dispose();
        debugPrint(
          '[play] hardware decode failed ($e) — retrying software-only',
        );
        ctrl = MpvVideoController.file(file, softwareOnly: true);
        try {
          await ctrl.initialize();
        } catch (e2) {
          ctrl.dispose();
          rethrow;
        }
      }
      final key = _bookmarkKeyFor(download);
      var resumeMs = 0;
      if (key != null) {
        final bm = await _readBookmark(key);
        final fileDur = ctrl.value.duration.inMilliseconds;
        final dur = fileDur > 0 ? fileDur : (bm?.dur ?? 0);
        final finished =
            bm != null && (bm.completed || _watchCompleted(bm.pos, dur));
        if (finished) {
          await _clearBookmark(key);
        } else if (bm != null && bm.pos > 1500) {
          resumeMs = bm.pos;
          try {
            await ctrl.seekTo(Duration(milliseconds: resumeMs));
          } catch (e) {
            debugPrint('resume seek failed: $e');
            resumeMs = 0;
          }
        }
      }
      _lastStablePosMs = resumeMs;
      ctrl.addListener(_onLocalVideoTick);
      _localDownload = download;
      await ctrl.play();
      if (!mounted) {
        ctrl.dispose();
        return;
      }
      await _setKeepScreenOn(true);
      final durMs = ctrl.value.duration.inMilliseconds;
      setState(() {
        _localVideoController = ctrl;
        _localDownload = download;
        _localPlayerActive = true;
        _localFullscreen = false;
        _playingTxnId =
            download.transactionId ??
            download.episodeId; // morph controls on this row
        _playbackStatus = {
          'playing': true,
          'position_ms': resumeMs,
          'duration_ms': durMs,
          'played': durMs > 0 ? (resumeMs / durMs).clamp(0.0, 1.0) : 0.0,
          'buffered_ahead': 0.0,
          'fullscreen': false,
        };
      });
      // Sticky prefer-PiP for Home / Recents / gesture leave.
      await _setPreferPip(true);
      _listenPipEvents();
      debugPrint('[_playDownload] local player active :: $path');
    } catch (e) {
      debugPrint('[_playDownload] local player failed: $e');
      if (mounted) {
        ScaffoldMessenger.of(
          context,
        ).showSnackBar(SnackBar(content: Text('Could not play file: $e')));
      }
    }
  }

  Future<void> _transport(String action, {int? positionMs}) async {
    if (_localPlayerActive) {
      await _localTransport(action, positionMs: positionMs);
    } else {
      await _sendTransport(action, positionMs: positionMs);
    }
  }

  Future<void> _localTransport(String action, {int? positionMs}) async {
    final c = _localVideoController;
    if (c == null) return;
    switch (action) {
      case 'play':
        _pipUserClosed = false;
        _holdPlayIntent(true);
        await c.play();
        if (mounted) {
          setState(() {
            _playbackStatus = {
              ...?_playbackStatus,
              'playing': true,
              'position_ms': c.value.position.inMilliseconds,
              'duration_ms': c.value.duration.inMilliseconds,
            };
          });
        }
        unawaited(_setPreferPip(true));
        unawaited(_pipChannel.invokeMethod('setPipPlaying', {'playing': true}));
        break;
      case 'pause':
        _holdPlayIntent(false);
        await c.pause();
        if (mounted) {
          setState(() {
            _playbackStatus = {
              ...?_playbackStatus,
              'playing': false,
              'position_ms': c.value.position.inMilliseconds,
              'duration_ms': c.value.duration.inMilliseconds,
            };
          });
        }
        unawaited(_savePlaybackBookmark());
        unawaited(
          _pipChannel.invokeMethod('setPipPlaying', {'playing': false}),
        );
        break;
      case 'stop':
        _dropBookmark = true;
        final key = _bookmarkKeyFor(_localDownload);
        if (key != null) unawaited(_clearBookmark(key));
        _lastStablePosMs = 0;
        await c.pause();
        await c.seekTo(Duration.zero);
        _disposeLocalPlayer();
        _dropBookmark = false;
        if (mounted) setState(() {});
        return;
      case 'seek_by':
        final delta = positionMs ?? 0;
        // Held seek fires every 300ms; the controller's position lags a
        // pending seek, so chain off the last target instead.
        final base = _localSeekTarget ?? c.value.position;
        final next = base + Duration(milliseconds: delta);
        final dur = c.value.duration;
        final clamped = next < Duration.zero
            ? Duration.zero
            : (next > dur ? dur : next);
        _localSeekTarget = clamped;
        try {
          await c.seekTo(clamped);
        } finally {
          if (_localSeekTarget == clamped) _localSeekTarget = null;
        }
        _lastStablePosMs = clamped.inMilliseconds;
        unawaited(_savePlaybackBookmark());
        break;
      case 'fullscreen':
        if (_localFullscreen) {
          if (Navigator.of(context).canPop()) {
            Navigator.of(context).pop();
          }
          await SystemChrome.setPreferredOrientations(const [
            DeviceOrientation.portraitUp,
            DeviceOrientation.portraitDown,
            DeviceOrientation.landscapeLeft,
            DeviceOrientation.landscapeRight,
          ]);
          await SystemChrome.setEnabledSystemUIMode(SystemUiMode.edgeToEdge);
          // Land on the streaming wallet, not the starting wallet page.
          if (_pageController.hasClients) {
            _pageController.jumpToPage(1);
          }
          setState(() {
            _localFullscreen = false;
            _currentPage = 1;
          });
        } else {
          setState(() => _localFullscreen = true);
          // Default fullscreen stream to landscape (wallet stream / post-PiP expand).
          await SystemChrome.setPreferredOrientations(const [
            DeviceOrientation.landscapeLeft,
            DeviceOrientation.landscapeRight,
          ]);
          await SystemChrome.setEnabledSystemUIMode(
            SystemUiMode.immersiveSticky,
          );
          final ctrl = _localVideoController;
          if (ctrl != null) {
            // ignore: unawaited_futures
            Navigator.of(context)
                .push(
                  PageRouteBuilder(
                    opaque: true,
                    pageBuilder: (_, __, ___) => _LocalFullscreenPlayer(
                      controller: ctrl,
                      onAction: (action, positionMs) =>
                          _localTransport(action, positionMs: positionMs),
                    ),
                  ),
                )
                .then((_) async {
                  await SystemChrome.setPreferredOrientations(const [
                    DeviceOrientation.portraitUp,
                    DeviceOrientation.portraitDown,
                    DeviceOrientation.landscapeLeft,
                    DeviceOrientation.landscapeRight,
                  ]);
                  await SystemChrome.setEnabledSystemUIMode(
                    SystemUiMode.edgeToEdge,
                  );
                  if (mounted && _localFullscreen) {
                    setState(() => _localFullscreen = false);
                  }
                });
          }
        }
        break;
      default:
        break;
    }
    _onLocalVideoTick();
  }

  /// Single full-width action button — Figma shows one undivided button
  /// (r28 scaled, #ec5d0f, BLACK label). Supersedes the 2-segment
  /// Details|primary split, which the design does not have.
  Widget _singleActionButton({
    required String label,
    required VoidCallback? onPressed,
  }) {
    return SizedBox(
      height: 56,
      width: double.infinity,
      child: ElevatedButton(
        onPressed: onPressed,
        style: ElevatedButton.styleFrom(
          backgroundColor: _kAccent,
          disabledBackgroundColor: _kAccent.withOpacity(0.45),
          foregroundColor: Colors.black,
          disabledForegroundColor: Colors.black54,
          elevation: 0,
          shadowColor: Colors.transparent,
          shape: RoundedRectangleBorder(
            borderRadius: BorderRadius.circular(16),
          ),
        ),
        // Animate the label morph (Play on display → Loading N% → ● Playing).
        child: AnimatedSwitcher(
          duration: const Duration(milliseconds: 260),
          transitionBuilder: (child, anim) =>
              FadeTransition(opacity: anim, child: child),
          child: Text(
            label,
            key: ValueKey<String>(label),
            style: AppTextStyles.buttonLarge,
          ),
        ),
      ),
    );
  }

  /// While a title is playing on the display, the single action button morphs
  /// into a vertical housing (same width / radius / 56px row height):
  ///   buffer bar (matches display playhead)
  ///   1st → Pause or Play on display
  ///   2nd → Previous | Record (stub) | Forward
  ///   3rd → Stop
  Widget _displayPlayingActionButtons() {
    final s = _playbackStatus;
    final isPaused = s != null && (s['playing'] == false);
    final local = _localPlayerActive;
    final topLabel = local
        ? (isPaused ? 'Play' : 'Pause')
        : (isPaused ? 'Play on display' : 'Pause on display');
    final topIcon = isPaused ? Icons.play_arrow : Icons.pause;

    final posMs = (s?['position_ms'] as num?)?.toInt() ?? 0;
    final durMs = (s?['duration_ms'] as num?)?.toInt() ?? 0;
    final played =
        (s?['played'] as num?)?.toDouble() ??
        (durMs > 0 ? (posMs / durMs).clamp(0.0, 1.0) : 0.0);
    // Accept BOTH spellings on purpose. The kiosk renamed this key and
    // changed its units (fraction -> seconds past the playhead), and the two
    // halves are separate installs that are routinely on different builds:
    // the phone updates every CI run, the TV only when someone sideloads it.
    // Reading one name only means the bar silently reads zero against the
    // other half's build, which is indistinguishable from a starved stream.
    // Seconds are normalised against the runway the gate aims for.
    final aheadSecs = (s?['buffered_ahead_secs'] as num?)?.toDouble();
    final ahead = aheadSecs != null
        ? (aheadSecs / _kRunwayTargetSecs).clamp(0.0, 1.0)
        : ((s?['buffered_ahead'] as num?)?.toDouble() ?? 0.0);
    // Instant-rewind window behind the playhead (cached, bounded by the margin).
    final behind = (s?['buffered_behind'] as num?)?.toDouble() ?? 0.0;
    const orange = Color(0xFFEC5D10);

    String fmt(int ms) {
      final d = Duration(milliseconds: ms.clamp(0, 1 << 30));
      final m = d.inMinutes.remainder(60).toString().padLeft(1, '0');
      final sec = d.inSeconds.remainder(60).toString().padLeft(2, '0');
      return '$m:$sec';
    }

    Widget segment({
      required String label,
      required IconData icon,
      required VoidCallback onPressed,
      required BorderRadius radius,
    }) {
      return SizedBox(
        height: 56,
        width: double.infinity,
        child: ElevatedButton(
          onPressed: onPressed,
          style: ElevatedButton.styleFrom(
            backgroundColor: _kAccent,
            foregroundColor: Colors.black,
            elevation: 0,
            shadowColor: Colors.transparent,
            padding: const EdgeInsets.symmetric(horizontal: 16),
            shape: RoundedRectangleBorder(borderRadius: radius),
          ),
          child: Row(
            mainAxisAlignment: MainAxisAlignment.center,
            children: [
              Icon(icon, size: 22, color: Colors.black),
              const SizedBox(width: 10),
              Text(label, style: AppTextStyles.buttonLarge),
            ],
          ),
        ),
      );
    }

    Widget midIcon({
      required IconData icon,
      required String tooltip,
      VoidCallback? onPressed,
    }) {
      return Expanded(
        child: SizedBox(
          height: 48,
          child: IconButton(
            onPressed: onPressed,
            tooltip: tooltip,
            icon: Icon(
              icon,
              size: 26,
              color: onPressed == null
                  ? const Color(0xFF9A7A5E).withOpacity(0.45)
                  : Colors.black,
            ),
          ),
        ),
      );
    }

    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      mainAxisSize: MainAxisSize.min,
      children: [
        if (_displayBuffering)
          Padding(
            padding: const EdgeInsets.fromLTRB(4, 0, 4, 8),
            child: Container(
              padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 10),
              decoration: BoxDecoration(
                color: const Color(0xFFEC5D10).withOpacity(0.18),
                borderRadius: BorderRadius.circular(12),
                border: Border.all(
                  color: const Color(0xFFEC5D10).withOpacity(0.55),
                ),
              ),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  Text(
                    _displayBufferPct > 0
                        ? 'Loading from phone on display  ${(_displayBufferPct * 100).round()}%'
                        : 'Loading from phone on display…',
                    textAlign: TextAlign.center,
                    style: const TextStyle(
                      fontSize: 13,
                      fontWeight: FontWeight.w600,
                      color: Color(0xFFEC5D10),
                    ),
                  ),
                  const SizedBox(height: 8),
                  ClipRRect(
                    borderRadius: BorderRadius.circular(4),
                    child: LinearProgressIndicator(
                      value: _displayBufferPct > 0 ? _displayBufferPct : null,
                      minHeight: 6,
                      backgroundColor: const Color(0xFFE4D3C2),
                      color: const Color(0xFFEC5D10),
                    ),
                  ),
                ],
              ),
            ),
          ),
        // Buffer sits immediately before the button group (after item card).
        Padding(
          padding: const EdgeInsets.fromLTRB(4, 0, 4, 8),
          child: Column(
            children: [
              Row(
                mainAxisAlignment: MainAxisAlignment.spaceBetween,
                children: [
                  Text(
                    fmt(posMs),
                    style: const TextStyle(
                      fontSize: 9.5,
                      color: Color(0xFF9A7A5E),
                    ),
                  ),
                  Text(
                    'buffered ${((played + ahead).clamp(0.0, 1.0) * 100).round()}%',
                    style: const TextStyle(
                      fontSize: 9.5,
                      color: Color(0xFFC09070),
                    ),
                  ),
                  Text(
                    fmt(durMs),
                    style: const TextStyle(
                      fontSize: 9.5,
                      color: Color(0xFF9A7A5E),
                    ),
                  ),
                ],
              ),
              const SizedBox(height: 5),
              SizedBox(
                height: 5,
                child: Stack(
                  children: [
                    Container(
                      decoration: BoxDecoration(
                        color: const Color(0xFFE4D3C2),
                        borderRadius: BorderRadius.circular(3),
                      ),
                    ),
                    FractionallySizedBox(
                      widthFactor: (played + ahead).clamp(0.0, 1.0),
                      child: Container(
                        decoration: BoxDecoration(
                          color: orange.withOpacity(0.3),
                          borderRadius: BorderRadius.circular(3),
                        ),
                      ),
                    ),
                    FractionallySizedBox(
                      widthFactor: played.clamp(0.0, 1.0),
                      child: Container(
                        decoration: BoxDecoration(
                          color: orange,
                          borderRadius: BorderRadius.circular(3),
                        ),
                      ),
                    ),
                    // Rewind-available window: the last `behind` of the played
                    // track, tinted lighter — how far back a seek stays instant.
                    FractionallySizedBox(
                      alignment: Alignment.centerLeft,
                      widthFactor: played.clamp(0.0, 1.0),
                      child: FractionallySizedBox(
                        alignment: Alignment.centerRight,
                        widthFactor: played > 0
                            ? (behind / played).clamp(0.0, 1.0)
                            : 0.0,
                        child: Container(
                          decoration: BoxDecoration(
                            color: Colors.white.withOpacity(0.28),
                            borderRadius: BorderRadius.circular(3),
                          ),
                        ),
                      ),
                    ),
                  ],
                ),
              ),
            ],
          ),
        ),
        // Row 1 — play/pause + fullscreen
        Row(
          children: [
            Expanded(
              flex: 3,
              child: SizedBox(
                height: 56,
                child: ElevatedButton(
                  // Must use _transport so phone-local play routes to
                  // _localTransport (mpv), not the display command bus.
                  onPressed: () => _transport(isPaused ? 'play' : 'pause'),
                  style: ElevatedButton.styleFrom(
                    backgroundColor: _kAccent,
                    foregroundColor: Colors.black,
                    elevation: 0,
                    shadowColor: Colors.transparent,
                    padding: const EdgeInsets.symmetric(horizontal: 12),
                    shape: const RoundedRectangleBorder(
                      borderRadius: BorderRadius.only(
                        topLeft: Radius.circular(16),
                      ),
                    ),
                  ),
                  child: Row(
                    mainAxisAlignment: MainAxisAlignment.center,
                    children: [
                      Icon(topIcon, size: 22, color: Colors.black),
                      const SizedBox(width: 8),
                      Flexible(
                        child: Text(
                          topLabel,
                          style: AppTextStyles.buttonLarge,
                          overflow: TextOverflow.ellipsis,
                        ),
                      ),
                    ],
                  ),
                ),
              ),
            ),
            const SizedBox(width: 2),
            Expanded(
              flex: 1,
              child: SizedBox(
                height: 56,
                child: ElevatedButton(
                  onPressed: () => _transport('fullscreen'),
                  style: ElevatedButton.styleFrom(
                    backgroundColor: _kAccent,
                    foregroundColor: Colors.black,
                    elevation: 0,
                    shadowColor: Colors.transparent,
                    padding: EdgeInsets.zero,
                    shape: const RoundedRectangleBorder(
                      borderRadius: BorderRadius.only(
                        topRight: Radius.circular(16),
                      ),
                    ),
                  ),
                  // Toggle affordance: enter vs exit immersive on the display.
                  child: Icon(
                    (s?['fullscreen'] == true)
                        ? Icons.fullscreen_exit
                        : Icons.fullscreen,
                    size: 26,
                    color: Colors.black,
                  ),
                ),
              ),
            ),
          ],
        ),
        const SizedBox(height: 2),
        // Row 2 — previous | record (stub) | forward
        Container(
          height: 48,
          decoration: BoxDecoration(
            color: _kAccent,
            borderRadius: BorderRadius.circular(4),
          ),
          child: Row(
            children: [
              // Tap = 10s; hold = keep rewinding, faster the longer held.
              _HoldSeek(
                expand: true,
                forward: false,
                onSeek: (d) => _transport('seek_by', positionMs: d),
                child: midIcon(
                  icon: Icons.skip_previous,
                  tooltip: 'Previous 10s · hold to rewind',
                  // Relative seek — never absolute 0 (that restarted the file).
                  onPressed: () => _transport('seek_by', positionMs: -10000),
                ),
              ),
              midIcon(
                icon: Icons.fiber_manual_record,
                tooltip: 'Record (coming soon)',
                onPressed: null, // implement later
              ),
              _HoldSeek(
                expand: true,
                forward: true,
                onSeek: (d) => _transport('seek_by', positionMs: d),
                child: midIcon(
                  icon: Icons.skip_next,
                  tooltip: 'Forward 10s · hold to fast forward',
                  onPressed: () => _transport('seek_by', positionMs: 10000),
                ),
              ),
            ],
          ),
        ),
        const SizedBox(height: 2),
        // Row 3 — stop
        segment(
          label: 'Stop',
          icon: Icons.stop,
          onPressed: () => _transport('stop'),
          radius: const BorderRadius.vertical(bottom: Radius.circular(16)),
        ),
      ],
    );
  }

  /// Figma's 40px orange circle badge. Drawn natively rather than using the
  /// design's exported ellipse asset — that asset URL expires after 7 days,
  /// and it's a plain filled circle.
  Widget _badge(String text) {
    // 26px original -> +10% (28.6) -> +20% (34.32) -> +20% more (41.184),
    // per instruction: longer labels ("+120 ST" etc.) were running out of
    // room in the smaller circle.
    const d = 41.184;
    // Labels arrive as "+120 ST" / "−50 ST" / "Free". Left to wrap on their
    // own they broke wherever the width ran out, and each wrapped line sat
    // flush-left inside the circle -- the off-centre inscription. The split
    // is now explicit (figure on top, unit underneath), every line centred
    // on both axes, and the figure scales down to fit rather than clipping.
    final parts = text.endsWith(' ST')
        ? [text.substring(0, text.length - 3), 'ST']
        : [text];
    // height 1.0 + even leading: Poppins' tall default line box otherwise
    // sits the glyphs visibly low in a small circle.
    final base = AppTextStyles.badgeSmall.copyWith(
      height: 1.0,
      leadingDistribution: TextLeadingDistribution.even,
    );
    Widget line(String s, TextStyle style) => FittedBox(
      fit: BoxFit.scaleDown,
      child: Text(
        s,
        textAlign: TextAlign.center,
        maxLines: 1,
        softWrap: false,
        style: style,
      ),
    );
    return Container(
      width: d,
      height: d,
      alignment: Alignment.center,
      // The circle's inscribed square is ~0.71·d; keep the text inside it.
      padding: const EdgeInsets.all(d * 0.15),
      decoration: const BoxDecoration(color: _kAccent, shape: BoxShape.circle),
      child: Column(
        mainAxisSize: MainAxisSize.min,
        mainAxisAlignment: MainAxisAlignment.center,
        crossAxisAlignment: CrossAxisAlignment.center,
        children: [
          line(parts.first, base),
          if (parts.length > 1)
            line(
              parts[1],
              base.copyWith(
                fontSize: (base.fontSize ?? 11.088) * 0.72,
                fontWeight: FontWeight.w600,
              ),
            ),
        ],
      ),
    );
  }

  Widget _thumb(String? imageUrl, IconData fallbackIcon, [String? thumbAsset]) {
    // Priority: a bundled per-type thumbnail (gift / load / sample media) wins,
    // then a purchased item's own cached network image, then the Material icon.
    final hasImage = imageUrl != null && imageUrl.trim().isNotEmpty;
    if (thumbAsset != null) {
      return Container(
        width: 72,
        height: 72,
        clipBehavior: Clip.antiAlias,
        decoration: BoxDecoration(
          color: _kPlaceholder,
          borderRadius: BorderRadius.circular(8),
        ),
        child: Image.asset(
          thumbAsset,
          width: 72,
          height: 72,
          fit: BoxFit.cover,
          gaplessPlayback: true,
          errorBuilder: (_, __, ___) =>
              Icon(fallbackIcon, color: _kAccent, size: 28),
        ),
      );
    }
    return Container(
      width: 72,
      height: 72,
      clipBehavior: Clip.antiAlias,
      decoration: BoxDecoration(
        color: _kPlaceholder,
        borderRadius: BorderRadius.circular(8),
      ),
      child: hasImage
          ? Image.network(
              imageUrl!,
              width: 72,
              height: 72,
              fit: BoxFit.cover,
              gaplessPlayback: true,
              // Any load error → fall back to the icon, never a broken image.
              errorBuilder: (_, __, ___) =>
                  Icon(fallbackIcon, color: _kAccent, size: 28),
              loadingBuilder: (ctx, child, progress) => progress == null
                  ? child
                  : Icon(fallbackIcon, color: _kAccent, size: 28),
            )
          : Icon(fallbackIcon, color: _kAccent, size: 28),
    );
  }

  /// The Figma card: [thumb + Category beneath] [numbering. Label B / desc /
  /// status track] [badges], with the single action button as a SEPARATE
  /// sibling below — never nested inside the card.
  Widget _buildDesignCard({
    required Tx txn,
    required int index,
    required String labelA,
    required String labelB,
    required bool showThumb,
    required IconData fallbackIcon,
    required String mainBadge,
    String? thumbAsset,
    String? description,
    double? progress,
    String? topBadge,
    Widget? action,
  }) {
    final imageUrl = txn.transactionId != null
        ? _purchaseImages[txn.transactionId]
        : null;

    final card = Container(
      padding: const EdgeInsets.all(14),
      decoration: BoxDecoration(
        color: _kCardFill,
        borderRadius: BorderRadius.circular(16),
      ),
      child: IntrinsicHeight(
        child: Row(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            if (showThumb) ...[
              Column(
                mainAxisSize: MainAxisSize.min,
                crossAxisAlignment: CrossAxisAlignment.center,
                children: [
                  _thumb(imageUrl, fallbackIcon, thumbAsset),
                  const SizedBox(height: 6),
                  SizedBox(
                    width: 72,
                    child: Text(
                      labelA,
                      textAlign: TextAlign.center,
                      style: AppTextStyles.caption,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                    ),
                  ),
                ],
              ),
              const SizedBox(width: 12),
            ],
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                mainAxisSize: MainAxisSize.min,
                children: [
                  // Numbering precedes Label B.
                  Text(
                    labelB,
                    style: AppTextStyles.cardTitle,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                  ),
                  if (!showThumb) ...[
                    const SizedBox(height: 2),
                    Text(labelA, style: AppTextStyles.caption),
                  ],
                  if (description != null) ...[
                    const SizedBox(height: 4),
                    Text(
                      description,
                      style: AppTextStyles.bodySmall,
                      maxLines: 4,
                      overflow: TextOverflow.ellipsis,
                    ),
                  ],
                  if (progress != null) ...[
                    const SizedBox(height: 12),
                    ClipRRect(
                      borderRadius: BorderRadius.circular(2),
                      child: LinearProgressIndicator(
                        value: progress,
                        minHeight: 4,
                        backgroundColor: _kPlaceholder,
                        valueColor: const AlwaysStoppedAnimation<Color>(
                          _kAccent,
                        ),
                      ),
                    ),
                  ],
                ],
              ),
            ),
            const SizedBox(width: 10),
            // Column C: always two badges (transaction_item_types.md rule 3).
            // top = fee, bottom = amount. Spanned across card height.
            topBadge != null
                ? Column(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      _badge(topBadge),
                      const SizedBox(height: 18),
                      _badge(mainBadge),
                    ],
                  )
                : Center(child: _badge(mainBadge)),
          ],
        ),
      ),
    );

    // Gray outer container (transaction_item_types.md §Anatomy) — wraps the
    // beige card AND, when present, the action button as a sibling below it.
    Widget wrapInGray(List<Widget> children) => Container(
      margin: const EdgeInsets.symmetric(vertical: 8),
      padding: const EdgeInsets.all(10),
      decoration: BoxDecoration(
        color: const Color(0xFFDADADA),
        borderRadius: BorderRadius.circular(20),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        mainAxisSize: MainAxisSize.min,
        children: children,
      ),
    );

    if (action == null) return wrapInGray([card]);
    return wrapInGray([card, const SizedBox(height: 8), action]);
  }

  Widget _buildTransactionListItem(Tx txn, int index) {
    final isDrop = txn.type == 'drop';
    final needsDelivery =
        (txn.category == 'pr.physical_plus' ||
            txn.category == 'pu.physical_plus' ||
            txn.category == 'pu.callback') ||
        isDrop;
    final needsRemote =
        txn.category == 'ent.movies' || txn.category == 'ent.tv_shows';

    // Class A types: gift + load — token reload / reactivation.
    // zap_completion_* = actor reward credits (post-delivery).
    String labelA;
    switch (txn.type) {
      // ── Class A: token reload (credit IN) ──────────────────────────
      case 'gift': // admin-issued, no SMS needed
      case 'credit': // admin direct credit
        labelA = 'Gift';
        break;
      case 'purchase_token': // user self-load via M-Pesa → mint flow
        labelA = 'Load';
        break;
      // ── Actor rewards (credit IN) ───────────────────────────────────
      case 'zap_completion_customer':
        labelA = 'Reward';
        break;
      case 'zap_completion_tweaker':
        labelA = 'Reward';
        break;
      // ── Debit / task types ──────────────────────────────────────────
      case 'drop':
        labelA = 'Drop Task';
        break;
      case 'debit':
      case 'item_purchase':
        labelA = _isTacTxn(txn) ? 'TAC' : _categoryLabel(txn.category);
        break;
      default:
        labelA = _isTacTxn(txn) ? 'TAC' : 'Unknown';
    }

    final remote = needsRemote ? _remoteState(txn) : null;

    Widget? action;
    if (needsRemote) {
      final matchesPlaying =
          _playingTxnId != null &&
          (txn.transactionId == _playingTxnId ||
              (txn.transactionId == null &&
                  txn.item == _localDownload?.itemName));
      final stage = _playbackStatus?['current_stage'] as String?;
      // On the display, hold the single (morphing Loading % → ● Playing) button
      // until the KIOSK reports its player is live, so the control button group
      // appears in sync with the TV's streaming player — not while still
      // buffering. Local playback (no kiosk stage) is unaffected.
      final displayNotReady =
          !_localPlayerActive &&
          txn.transactionId != null &&
          txn.transactionId == _displayActiveTxnId &&
          stage != 'playing / pause';
      final isThisPlaying = matchesPlaying && !displayNotReady;
      action = isThisPlaying
          ? _displayPlayingActionButtons()
          : _singleActionButton(
              label: remote!.label,
              onPressed: remote.onPressed,
            );
    } else if (needsDelivery) {
      action = _buildDeliveryAction(txn);
    }

    // Column C: top = credit (in), bottom = debit (out).
    // Progress bar reflects the credit/debit ratio per item so the bar is
    // always proportional to what flowed in vs out:
    //   credit-only (gift/load) → 1.0 (full bar)
    //   debit-only (purchase/drop) → 0.0 (empty bar)
    //   ENT items → download progress from remote state
    // Transaction class arithmetic:
    //   Class A  (gift/credit/purchase_token) — credit only → bar 1.0
    //   Class B1 (item_purchase)              — balanced    → bar 0.5
    //   Class B2 (drop)                       — credit only → bar 1.0
    //   Class C  (zap_completion_*)           — balanced    → bar 0.5
    //   debit (generic backend)               — debit only  → bar 0.0
    const _classATypes = {'gift', 'credit', 'purchase_token'};
    const _classB1Types = {'item_purchase'};
    const _classB2Types = {'drop'};
    const _classCTypes = {'zap_completion_customer', 'zap_completion_tweaker'};

    // creditValue: all classes contribute their amount on the credit side.
    final double creditValue =
        (_classATypes.contains(txn.type) ||
            _classB1Types.contains(txn.type) ||
            _classB2Types.contains(txn.type) ||
            _classCTypes.contains(txn.type))
        ? txn.amount
        : 0.0;

    // debitValue: B1 and C are balanced (cost = value); B2/A are credit-only.
    // Generic debit type always shows empty bar.
    final double debitValue =
        (_classB1Types.contains(txn.type) ||
            _classCTypes.contains(txn.type) ||
            txn.type == 'debit')
        ? txn.amount
        : 0.0;
    final double badgeTotal = creditValue + debitValue;
    final double? progress = needsRemote
        ? remote?.progress
        : (badgeTotal > 0 ? (creditValue / badgeTotal).clamp(0.0, 1.0) : null);

    return _buildDesignCard(
      txn: txn,
      index: index,
      labelA: labelA,
      labelB: _rowTitle(txn),
      description: _rowDescription(txn),
      showThumb: true,
      fallbackIcon: _getTransactionIcon(txn.type),
      thumbAsset: _txnThumbAsset(txn),
      progress: progress,
      // Column C: top = credit (in), bottom = debit (out).
      topBadge: null,
      mainBadge: _rowAmount(txn),
      action: action,
    );
  }

  /// Shared empty-state + ListView wrapper for a given (already filtered)
  /// transaction list — used by both the Regular and Streaming pages.
  // ---------------------------------------------------------------------
  // TV stage button. The state machine itself lives in TvStage so that this
  // button and the Layer-2 "Display" action in page1 cannot drift apart.
  // ---------------------------------------------------------------------

  void _onTvRemoteChanged() {
    if (!mounted) return;
    // Trackpad or selected display: lock onto Streaming page.
    final streamLocked = TvStage.instance.remotePadLocksStream;
    if (streamLocked && _currentPage != 1) {
      if (_pageController.hasClients) {
        _pageController.jumpToPage(1);
      }
      _currentPage = 1;
    }
    setState(() {});
  }

  /// Seconds of runway the buffer bar treats as "full". Only a display
  /// scale — the kiosk's own prefill gate is what decides playback.
  static const double _kRunwayTargetSecs = 60.0;

  /// Does the black bar show the pad's own Lock/Unlock | Launch morph?
  ///
  /// Keyed on remoteModeActive, not padOwnsStream: the first cut gated the
  /// button on the same condition as the lock, so with the kiosk not running
  /// there was no foreground kiosk, no session, and therefore no button --
  /// the control went missing exactly when it was needed. The lock itself
  /// stays on the narrower condition.
  bool get _padBarActive =>
      (_scanStep == _ScanStep.idle || _scanStep == _ScanStep.surface) &&
      TvStage.instance.remoteModeActive;

  String _tvButtonLabel() {
    // Pad owns the page: the morph button IS the lock. Nothing else in the
    // tree rendered TvStage.label, so the Unlock the lock depends on was
    // unreachable and the page could only be left by force-stopping.
    if (_scanStep == _ScanStep.idle && TvStage.instance.padOwnsStream) {
      return TvStage.instance.label;
    }
    switch (_scanStep) {
      case _ScanStep.phone:
      case _ScanStep.staging:
        return 'Prepare';
      case _ScanStep.permit:
        return 'Permit';
      case _ScanStep.sending:
        return 'Sending';
      case _ScanStep.done:
        return 'Done';
      case _ScanStep.display:
        return _displayProbing ? 'Probing' : 'Rescan';
      case _ScanStep.pair:
        return _pairAwaitingCode
            ? 'Send code'
            : (_pairBusy ? 'Pairing' : 'Pair');
      case _ScanStep.surface:
        return 'Launch';
      default:
        return 'Transmit';
    }
  }

  VoidCallback? _scanProcess() {
    // Must mirror _tvButtonLabel() exactly: Lock/Unlock copy with the
    // Upload|Display action behind it is how the page got stuck.
    if (_scanStep == _ScanStep.idle && TvStage.instance.padOwnsStream) {
      return () => unawaited(_tvButtonAction());
    }
    switch (_scanStep) {
      case _ScanStep.idle:
        return () => setState(() {
          _scanStep = _ScanStep.choose;
          _scanLine = 'pick a side';
        });
      case _ScanStep.phone:
        return () => unawaited(_scanPrepare());
      case _ScanStep.permit:
        return () => unawaited(_scanPermit());
      case _ScanStep.done:
        return () => _leaveScan(toIdle: true);
      case _ScanStep.pair:
        // Pair actually pairs now (it used to just flip to an unpaired pad).
        if (_pairAwaitingCode) return () => unawaited(_submitPairCode());
        if (_pairBusy) return null;
        return () => unawaited(_startCardPairing());
      case _ScanStep.surface:
        return () => unawaited(_handleLaunchTap());
      case _ScanStep.display:
        return _displayProbing ? null : () => unawaited(_startDisplayScan());
      case _ScanStep.staging:
      case _ScanStep.sending:
      case _ScanStep.choose:
        return null;
    }
  }

  void _leaveScan({required bool toIdle}) {
    _scanPoll?.cancel();
    _scanPoll = null;
    // Release the share session so it stops counting as a running download
    // (torrents are refused while it's live). A transfer still in flight
    // finishes regardless -- the server tracks that separately.
    unawaited(
      http
          .post(
            Uri.parse('http://127.0.0.1:8440/share-session'),
            headers: {'Content-Type': 'application/json'},
            body: jsonEncode({'action': 'reset'}),
          )
          .timeout(const Duration(seconds: 4))
          .then((_) {}, onError: (_) {}),
    );
    setState(() {
      _scanStep = toIdle ? _ScanStep.idle : _ScanStep.choose;
      _scanLine = 'pick a side';
      _scanSent = 0;
      _scanTotal = 0;
    });
  }

  /// What the landing card shows for an app update, or null when there is
  /// none. The icon circle becomes the button (Process stays Process), the
  /// centre line says what's happening, the dashed rule shows the download.
  ({
    IconData icon,
    String line,
    double? meter,
    VoidCallback? onTap,
    String label,
  })?
  _landingUpdateUi() {
    final u = AppUpdateService.instance;
    final build = u.latestCode == null ? 'new build' : 'build ${u.latestCode}';
    switch (u.state) {
      case UpdateState.none:
        return null;
      case UpdateState.available:
        return (
          icon: Icons.download_rounded,
          line: '$build available · tap the icon',
          meter: null,
          onTap: () => unawaited(u.download()),
          label: 'Download $build',
        );
      case UpdateState.downloading:
        return (
          icon: Icons.downloading_rounded,
          line: 'downloading $build · ${(u.progress * 100).round()}%',
          meter: u.progress,
          onTap: null,
          label: 'Downloading $build',
        );
      case UpdateState.ready:
        return (
          icon: Icons.system_update_alt_rounded,
          line: '$build ready · tap the icon to install',
          meter: 1.0,
          onTap: () => unawaited(u.install()),
          label: 'Install $build',
        );
      case UpdateState.failed:
        return (
          icon: Icons.refresh_rounded,
          line: u.error ?? 'update failed · tap the icon to retry',
          meter: null,
          onTap: () => unawaited(u.download()),
          label: 'Retry update',
        );
    }
  }

  void _onAppUpdateChanged() {
    if (mounted) setState(() {});
  }

  String _displayStatValue() {
    if (DisplayStreamingService.instance.hasSession) return 'Live';
    if (TvRemoteService.instance.isConnected) return 'Paired';
    if (DisplayStreamingService.instance.displayHost != null) return 'Set';
    return 'None';
  }

  List<_HeroStat> _streamStats((int, int) counts) => [
    _HeroStat('${counts.$1}', 'Downloading'),
    _HeroStat('${counts.$2}', 'Completed'),
    _HeroStat(_displayStatValue(), 'Display'),
  ];

  /// Streaming page, nothing in the scan flow: the running download leads
  /// (its % is the figure, its progress fills the rule); otherwise the
  /// number of titles owned.
  Widget _buildStreamHero(int titles, (int, int) counts) {
    final active = TorrentDownloadService.instance.activeDownload;
    final p = (active?.progress ?? 0).clamp(0.0, 1.0).toDouble();
    // When a display is linked, the chip becomes "untangle": drop a kiosk
    // that won't boot and fall back to phone playback, no Wi-Fi toggling.
    final linked = _displayPaired && _displayClientIp != null && active == null;
    return _HeroCard(
      figure: active != null ? '${(p * 100).round()}%' : '$titles',
      unit: active != null
          ? active.itemName
          : (titles == 1 ? 'title' : 'titles'),
      icon: active != null
          ? Icons.download_rounded
          : (linked ? Icons.link_off : Icons.movie_outlined),
      instruction: linked
          ? 'on a display · tap the icon to play on this phone instead'
          : 'tap Scan to put Wowzee on a TV',
      meter: active != null ? p : null,
      replayTrigger: _streamReplay,
      stats: _streamStats(counts),
      onChipTap: linked ? _untangleDisplay : null,
      chipLabel: linked ? 'Play on phone' : null,
    );
  }

  /// Scan flow on the hero card. The figure says where in the flow we are,
  /// the centre line is the step's own instruction (_scanLine, unchanged
  /// copy), and the bottom row turns into that route's three steps:
  /// a tick when done, "…" for the current one, "—" still to come.
  Widget _buildScanCard((int, int) counts) {
    if (_scanStep == _ScanStep.surface) {
      return TvTrackpad(
        height: _streamCardH,
        asWalletCard: true,
        caption: _scanLine,
        onPairNow: _repairFromCard,
        onApps: _showTvAppsSheet,
      );
    }

    _HeroStat step(
      String label, {
      bool isDone = false,
      bool current = false,
      String? value,
    }) => isDone
        ? _HeroStat('', label, check: true)
        : _HeroStat(value ?? (current ? '…' : '—'), label);
    final sendPct = _scanTotal <= 0
        ? 0.0
        : (_scanSent / _scanTotal).clamp(0.0, 1.0).toDouble();

    late final String figure;
    late final String unit;
    late final IconData icon;
    late final List<_HeroStat> stats;
    double? meter;
    switch (_scanStep) {
      case _ScanStep.phone:
      case _ScanStep.staging:
        figure = '1/3';
        unit = _scanStep == _ScanStep.staging ? 'Preparing' : 'Prepare';
        icon = Icons.ios_share;
        stats = [step('Prepare', current: true), step('Permit'), step('Send')];
        break;
      case _ScanStep.permit:
        figure = '2/3';
        unit = 'Permit';
        icon = Icons.ios_share;
        stats = [
          step('Prepare', isDone: true),
          step('Permit', current: true),
          step('Send'),
        ];
        break;
      case _ScanStep.sending:
        figure = _mb(_scanSent);
        unit = _scanTotal > 0 ? '/ ${_mb(_scanTotal)} MB' : 'MB';
        icon = Icons.ios_share;
        meter = sendPct;
        stats = [
          step('Prepare', isDone: true),
          step('Permit', isDone: true),
          step('Send', value: '${(sendPct * 100).round()}%'),
        ];
        break;
      case _ScanStep.done:
        figure = 'Done';
        unit = 'app delivered';
        icon = Icons.check_circle_outline;
        meter = 1.0;
        stats = [
          step('Prepare', isDone: true),
          step('Permit', isDone: true),
          step('Send', isDone: true),
        ];
        break;
      case _ScanStep.display:
        figure = '1/3';
        unit = _displayProbing ? 'Scanning' : 'Scan';
        icon = Icons.tv;
        stats = [step('Scan', current: true), step('Pair'), step('Launch')];
        break;
      case _ScanStep.pair:
        final t = _pairTarget;
        figure = '2/3';
        final name = t == null ? 'Pair' : (t.name.isEmpty ? t.host : t.name);
        final n = _displayChoices.length;
        final at = t == null
            ? -1
            : _displayChoices.indexWhere((d) => d.host == t.host);
        unit = n > 1 && at >= 0 ? '$name · ${at + 1} of $n' : name;
        icon = _pairAwaitingCode ? Icons.pin_outlined : Icons.tv;
        stats = [
          step('Scan', isDone: true),
          step('Pair', current: true),
          step('Launch'),
        ];
        break;
      case _ScanStep.choose:
      case _ScanStep.idle:
      case _ScanStep.surface:
        figure = 'Transmit';
        unit = 'android device or display';
        icon = Icons.radar;
        stats = _streamStats(counts);
        break;
    }

    final pairing = _scanStep == _ScanStep.pair;
    final adbHost = pairing ? _pairTarget?.host : null;
    if (adbHost != _adbHost || (adbHost != null) != (_adbProbeTimer != null)) {
      WidgetsBinding.instance.addPostFrameCallback((_) => _syncAdbProbe());
    }
    var instruction = _scanLine;
    if (_scanStep == _ScanStep.display && _displayProbing) {
      instruction = _kProbeHints[_probeHint % _kProbeHints.length];
    }
    if (pairing && _scanLine == _kPairPrompt && _adbOpen != null) {
      // Honest about budget boxes: when the TV exposes ADB, the full remote
      // works; when it doesn't (no developer menu on these boxes), Play on
      // display still works and only the system-wide keys are unavailable.
      instruction = _adbOpen!
          ? 'full remote ready · tap Pair'
          : 'Play on display works · for full remote, enable “Wowzee Remote” on the TV · tap Pair';
    }
    return _HeroCard(
      figure: figure,
      unit: unit,
      icon: icon,
      instruction: instruction,
      meter: meter,
      stats: stats,
      onChipTap: pairing && _displayChoices.length > 1
          ? _cycleDisplayChoice
          : null,
      chipLabel: pairing && _displayChoices.length > 1 ? 'Switch screen' : null,
      // The TV's code is typed on the card's own centre line, same as the
      // landing card's number/SMS capture.
      capturing: pairing && _pairAwaitingCode,
      inputText: _pairInput.text.toUpperCase(),
      input: pairing ? _pairInput : null,
      focus: pairing ? _pairFocus : null,
      keyboard:
          TextInputType.visiblePassword, // letters + digits, no autocorrect
      onTyped: () => setState(() {}),
      errorTrigger: _pairError,
    );
  }

  Future<void> _scanPrepare() async {
    // One download at a time: the APK share and a torrent split one radio,
    // and together they stalled each other into "app isn't responding".
    final active = TorrentDownloadService.instance.activeDownload;
    if (active != null) {
      setState(() => _scanLine = 'one download at a time');
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(
          content: Text(
            '"${active.itemName}" is still downloading. Pause it or let it '
            'finish, then share the app.',
          ),
          backgroundColor: Colors.blueGrey,
        ),
      );
      return;
    }
    setState(() {
      _scanStep = _ScanStep.staging;
      _scanLine = 'staging';
    });
    try {
      final res = await http
          .post(
            Uri.parse('http://127.0.0.1:8440/share-session'),
            headers: {'Content-Type': 'application/json'},
            body: jsonEncode({'action': 'prepare'}),
          )
          // Prepare now fingerprints the APK (streamed SHA-256 of ~200MB)
          // and probes the receiver's build; 8s was too tight for that.
          .timeout(const Duration(seconds: 30));
      if (!mounted || _scanStep != _ScanStep.staging) return;
      final ok = res.statusCode == 200 && res.body.contains('"ready"');
      // The server says WHY when it refuses -- most importantly the
      // downgrade guard (receiver already has a newer build, which Android
      // would reject as "package appears to be invalid").
      String? reason;
      String? error;
      try {
        final data = jsonDecode(res.body);
        if (data is Map) {
          reason = data['reason']?.toString();
          error = data['error']?.toString();
        }
      } catch (_) {}
      setState(() {
        _scanStep = ok ? _ScanStep.permit : _ScanStep.phone;
        _scanLine = ok
            ? 'release it'
            : reason == 'downgrade'
            ? 'receiver has a newer build'
            : 'prepare failed';
      });
      if (!ok && error != null && error.isNotEmpty) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(
            content: Text(error),
            duration: const Duration(seconds: 8),
            backgroundColor: Colors.blueGrey,
          ),
        );
      }
    } catch (e) {
      if (!mounted || _scanStep != _ScanStep.staging) return;
      setState(() {
        _scanStep = _ScanStep.phone;
        _scanLine = 'prepare failed';
      });
    }
  }

  Future<void> _scanPermit() async {
    setState(() {
      _scanStep = _ScanStep.sending;
      _scanLine = 'waiting for the other device to download';
      _scanSent = 0;
      _scanTotal = 0;
    });
    try {
      await http
          .post(
            Uri.parse('http://127.0.0.1:8440/share-session'),
            headers: {'Content-Type': 'application/json'},
            body: jsonEncode({'action': 'permit'}),
          )
          .timeout(const Duration(seconds: 8));
    } catch (e) {
      if (!mounted) return;
      setState(() {
        _scanStep = _ScanStep.permit;
        _scanLine = 'permit failed';
      });
      return;
    }
    _scanPoll?.cancel();
    _scanPoll = Timer.periodic(const Duration(milliseconds: 400), (_) {
      unawaited(_pollScanSend());
    });
  }

  String _mb(int bytes) => (bytes / (1024 * 1024)).toStringAsFixed(1);

  Future<void> _pollScanSend() async {
    if (!mounted || _scanStep != _ScanStep.sending) return;
    try {
      final res = await http
          .get(Uri.parse('http://127.0.0.1:8440/share-session'))
          .timeout(const Duration(seconds: 4));
      if (!mounted || _scanStep != _ScanStep.sending) return;
      final data = jsonDecode(res.body);
      if (data is! Map) return;
      final sent = (data['bytes_sent'] as num?)?.toInt() ?? 0;
      final total = (data['bytes_total'] as num?)?.toInt() ?? 0;
      final status = data['status']?.toString() ?? '';
      // Only the server's own "complete" counts -- it's set after the last
      // byte is flushed to the TV. sent >= total used to be read as done,
      // but sent was counting disk reads, which is how the bar filled and
      // said done while the TV was still (or no longer) receiving.
      final finished = status == 'complete';
      // A real error (APK gone). A dropped or not-yet-accepted download is
      // NOT an error any more: the server goes back to "permitted" and the
      // phone just keeps waiting -- no second Permit needed.
      final failed = status == 'error';
      final waiting = status == 'permitted';
      setState(() {
        _scanSent = sent;
        _scanTotal = total;
        if (finished) {
          _scanStep = _ScanStep.done;
          _scanLine = 'download complete';
        } else if (failed) {
          _scanStep = _ScanStep.permit;
          _scanLine = 'share failed · permit again';
        } else if (waiting) {
          _scanLine = data['note'] != null
              ? 'paused · accept the download on the other device'
              : 'waiting for the other device to download';
        } else if (total > 0) {
          _scanLine = '${_mb(sent)} / ${_mb(total)} MB';
        }
      });
      if (finished || failed) {
        _scanPoll?.cancel();
        _scanPoll = null;
      }
    } catch (_) {}
  }

  /// Drop the display link so titles play on this phone, without the user
  /// having to disconnect Wi-Fi. Used when "Play on display" is the active
  /// morph but the Wowzee kiosk TV won't come up. The row reverts to local
  /// "Play"; re-scanning re-enables the display.
  void _untangleDisplay({bool showSnack = true}) {
    _playbackPoll?.cancel();
    unawaited(DisplayStreamingService.instance.closeSession());
    DisplayStreamingService.instance.clearDisplay();
    TvStage.instance.unlockPad();
    if (mounted) {
      setState(() {
        _displayUntangled = true;
        _displayPaired = false;
        _displayClientIp = null;
        _playingTxnId = null;
        _playbackStatus = null;
      });
    } else {
      _displayUntangled = true;
      _displayPaired = false;
      _displayClientIp = null;
    }
    if (showSnack && mounted) {
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(
          content: Text(
            'Unlinked the display — titles now play on this phone. '
            'Tap Scan to reconnect a TV.',
          ),
        ),
      );
    }
  }

  Future<void> _startDisplayScan() async {
    if (_displayProbing) return;
    // Explicit reconnect: the user wants a display again.
    _displayUntangled = false;
    _probeHint = 0;
    _probeHintTimer?.cancel();
    _probeHintTimer = Timer.periodic(const Duration(milliseconds: 2800), (_) {
      if (!mounted || !_displayProbing) return;
      setState(() => _probeHint++);
    });
    setState(() {
      _displayProbing = true;
      _scanLine = 'probing';
    });
    try {
      await TvRemoteService.instance.startDiscovery();
      await TvRemoteService.instance.startWowzeeDiscovery();
    } catch (e) {
      debugPrint('[page3] display discovery: $e');
    }
    try {
      await TvProbeService.instance.run();
    } catch (e) {
      debugPrint('[page3] display probe: $e');
    }
    // mDNS may miss the kiosk; ask known hosts directly too.
    await _probeKiosks();
    if (!mounted) return;
    _displayProbing = false;
    _probeHintTimer?.cancel();
    if (_scanStep != _ScanStep.display) {
      setState(() {});
      return;
    }
    final choices = _displayCandidates();
    final target = choices.isEmpty ? null : choices.first;
    setState(() {
      _displayChoices = choices;
      if (target == null) {
        // A real failure: stay here, with Rescan, instead of walking forward
        // into Pair/Surface with nothing behind it.
        _scanLine = 'nothing on the lan · tap Rescan';
      } else {
        _pairTarget = target;
        _scanStep = _ScanStep.pair;
        _scanLine = choices.length > 1
            ? 'found ${choices.length} screens · tap the TV icon to switch'
            : TvRemoteService.instance.isConnected
            ? 'remote already connected · tap Pair'
            : _kPairPrompt;
      }
    });
  }

  /// A purchased title stuck on Restart that still needs the help card.
  Widget _walletFadeBanner() {
    if (_walletFadeMsg == null) return const SizedBox.shrink();
    return Positioned(
      left: 16,
      right: 16,
      top: 8,
      child: IgnorePointer(
        child: AnimatedOpacity(
          opacity: _walletFadeOpacity,
          duration: const Duration(milliseconds: 700),
          child: Material(
            color: const Color(0xE60A0A0A),
            borderRadius: BorderRadius.circular(12),
            child: Padding(
              padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 12),
              child: Text(
                _walletFadeMsg!,
                textAlign: TextAlign.center,
                style: const TextStyle(
                  color: Color(0xFFF5F0E6),
                  fontSize: 13,
                  fontWeight: FontWeight.w600,
                ),
              ),
            ),
          ),
        ),
      ),
    );
  }

  DownloadRecord? _restartHelpFor() {
    final d = TorrentDownloadService.instance.failedDownload;
    if (d == null || _restartHelpDismissed.contains(d.episodeId)) return null;
    return d;
  }

  /// Next screen from the last scan (chip tap on the Pair card).
  void _cycleDisplayChoice() {
    if (_displayChoices.length < 2 || _pairBusy || _pairAwaitingCode) return;
    final i = _displayChoices.indexWhere((d) => d.host == _pairTarget?.host);
    final next = _displayChoices[(i + 1) % _displayChoices.length];
    setState(() {
      _pairTarget = next;
      _scanLine = _kPairPrompt;
    });
  }

  /// Every screen found, best first: our kiosks that also answer as remote
  /// endpoints, then other kiosks, then plain Android TVs. One per host.
  List<DiscoveredTv> _displayCandidates() {
    final tv = TvRemoteService.instance;
    final out = <DiscoveredTv>[];
    final seen = <String>{};
    void add(DiscoveredTv d) {
      if (d.host.isEmpty || !seen.add(d.host)) return;
      out.add(d);
    }

    for (final d in tv.discovered) {
      if (tv.isKnownKiosk(d.host)) add(d);
    }
    tv.wowzeePeers.forEach(add);
    tv.discovered.forEach(add);
    return out;
  }

  /// Start, retarget or stop the live ADB watch to match the Pair step.
  void _syncAdbProbe() {
    if (!mounted) return;
    final host = _scanStep == _ScanStep.pair ? _pairTarget?.host : null;
    if (host == null) {
      _adbProbeTimer?.cancel();
      _adbProbeTimer = null;
      _adbHost = null;
      return;
    }
    if (host == _adbHost && _adbProbeTimer != null) return;
    _adbProbeTimer?.cancel();
    if (host != _adbHost) _adbOpen = null;
    _adbHost = host;
    unawaited(_probeAdb());
    _adbProbeTimer = Timer.periodic(
      const Duration(seconds: 3),
      (_) => unawaited(_probeAdb()),
    );
  }

  Future<void> _probeAdb() async {
    final host = _adbHost;
    if (host == null || _adbProbing) return;
    _adbProbing = true;
    var open = false;
    try {
      final s = await Socket.connect(
        host,
        5555,
        timeout: const Duration(milliseconds: 900),
      );
      s.destroy();
      open = true;
    } catch (_) {}
    _adbProbing = false;
    if (!mounted || host != _adbHost) return;
    if (open != _adbOpen) setState(() => _adbOpen = open);
  }

  /// Which TV to pair with: a kiosk that also answers as a remote endpoint
  /// first (our own app on a TV, the case this flow exists for), then any
  /// kiosk (it hosts the remote server itself), then any Android TV.
  DiscoveredTv? _pickDisplayTarget() {
    final tv = TvRemoteService.instance;
    for (final d in tv.discovered) {
      if (tv.isKnownKiosk(d.host)) return d;
    }
    if (tv.wowzeePeers.isNotEmpty) return tv.wowzeePeers.first;
    if (tv.discovered.isNotEmpty) return tv.discovered.first;
    return null;
  }

  // ---------------------------------------------------------------------
  // Pairing on the card. Replaces the black scan sheet (tv_connect_flow),
  // which ran pairing in a modal over this page: on success it popped
  // itself and nothing here moved on, so the phone sat on the same screen
  // while the TV dropped back to its start screen -- the "cyclical" loop.
  // Here every pairing event moves the card itself:
  //   Pair → (TV shows code) → code typed in the card's centre line →
  //   Send code → paired → remote connects → trackpad.
  // ---------------------------------------------------------------------

  Future<void> _startCardPairing() async {
    final target = _pairTarget ?? _pickDisplayTarget();
    if (target == null) {
      setState(() => _scanStep = _ScanStep.display);
      unawaited(_startDisplayScan());
      return;
    }
    final tv = TvRemoteService.instance;
    _pairTarget = target;

    // Already driving it: straight to the pad.
    if (tv.isConnected) {
      _enterSurface(target.host);
      return;
    }

    // No remote stack on this build (desktop): streaming needs no pairing.
    if (!tv.remoteAvailable) {
      DisplayStreamingService.instance.selectDisplay(target.host);
      _rememberDisplayHost(target.host);
      setState(() => _scanLine = 'display set · Play on display is ready');
      return;
    }

    _pairEventsSub ??= tv.pairingEvents.listen(_onCardPairingEvent);
    _pairInput.clear();
    setState(() {
      _scanStep = _ScanStep.pair;
      _pairBusy = true;
      _pairAwaitingCode = false;
      _scanLine =
          'asking ${target.name.isEmpty ? target.host : target.name} for a code';
    });

    // Paired before (this session)? The TV still trusts us -- connecting
    // needs no new code.
    if (tv.remotePaired) {
      unawaited(_connectAfterPairing());
      return;
    }

    _armPairDeadline('no answer from the TV · tap Pair');
    try {
      await tv.startPairing(target.host);
    } catch (e) {
      _pairDeadline?.cancel();
      if (!mounted) return;
      setState(() {
        _pairBusy = false;
        _pairError++;
        _scanLine = 'pairing could not start · tap Pair';
      });
    }
  }

  void _armPairDeadline(String onTimeout) {
    _pairDeadline?.cancel();
    _pairDeadline = Timer(const Duration(seconds: 15), () {
      if (!mounted || !_pairBusy) return;
      unawaited(TvRemoteService.instance.cancelPairing());
      setState(() {
        _pairBusy = false;
        _pairAwaitingCode = false;
        _pairError++;
        _scanLine = onTimeout;
      });
    });
  }

  void _onCardPairingEvent(String event) {
    if (!mounted || _scanStep != _ScanStep.pair) return;
    if (event == 'code_required') {
      _pairDeadline?.cancel();
      setState(() {
        _pairBusy = false;
        _pairAwaitingCode = true;
        _scanLine = 'type the code the TV shows';
      });
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (mounted) _pairFocus.requestFocus();
      });
      return;
    }
    if (event == 'paired') {
      _pairDeadline?.cancel();
      unawaited(_connectAfterPairing());
      return;
    }
    if (event.startsWith('failed:')) {
      _pairDeadline?.cancel();
      _pairFocus.unfocus();
      final why = event.substring('failed:'.length);
      setState(() {
        _pairBusy = false;
        _pairAwaitingCode = false;
        _pairError++;
        _scanLine = 'pairing failed · tap Pair';
      });
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(
          content: Text('Pairing failed: $why'),
          backgroundColor: Colors.blueGrey,
        ),
      );
    }
  }

  Future<void> _submitPairCode() async {
    final code = _pairInput.text.trim().toUpperCase();
    if (code.length < 6) {
      setState(() {
        _pairError++;
        _scanLine = 'the code has 6 characters';
      });
      return;
    }
    _pairFocus.unfocus();
    setState(() {
      _pairAwaitingCode = false;
      _pairBusy = true;
      _scanLine = 'checking the code';
    });
    _armPairDeadline('the TV did not confirm · tap Pair');
    try {
      await TvRemoteService.instance.submitPairingCode(code);
    } catch (e) {
      _pairDeadline?.cancel();
      if (!mounted) return;
      setState(() {
        _pairBusy = false;
        _pairError++;
        _scanLine = 'could not send the code · tap Pair';
      });
    }
  }

  Future<void> _connectAfterPairing() async {
    final host = _pairTarget?.host;
    if (host == null) return;
    if (mounted) {
      setState(() {
        _pairBusy = true;
        _pairAwaitingCode = false;
        _scanLine = 'paired · connecting the remote';
      });
    }
    final tv = TvRemoteService.instance;
    try {
      await tv.connect(host);
    } catch (e) {
      debugPrint('[page3] remote connect: $e');
    }
    final ok = await _waitForRemote(const Duration(seconds: 8));
    if (!mounted) return;
    if (ok) {
      _enterSurface(host);
    } else {
      setState(() {
        _pairBusy = false;
        _pairError++;
        _scanLine = 'paired, the remote did not connect · tap Pair';
      });
    }
  }

  /// The 'connected' event arrives on its own; wait for it, bounded.
  Future<bool> _waitForRemote(Duration timeout) async {
    final tv = TvRemoteService.instance;
    if (tv.isConnected) return true;
    final done = Completer<bool>();
    void onChange() {
      if (tv.isConnected && !done.isCompleted) done.complete(true);
    }

    tv.addListener(onChange);
    try {
      return await done.future.timeout(
        timeout,
        onTimeout: () => tv.isConnected,
      );
    } finally {
      tv.removeListener(onChange);
    }
  }

  void _enterSurface(String host) {
    // A kiosk is also the streaming target -- Play on display lights up.
    if (TvRemoteService.instance.isKnownKiosk(host)) {
      DisplayStreamingService.instance.selectDisplay(host);
      _rememberDisplayHost(host);
    }
    setState(() {
      _pairBusy = false;
      _pairAwaitingCode = false;
      _scanStep = _ScanStep.surface;
      _scanLine = 'drag to move · tap to select';
    });
  }

  /// Back from the trackpad to the Pair card (pad's "Pair now", or Launch
  /// with no remote link).
  void _repairFromCard() {
    setState(() => _scanStep = _ScanStep.pair);
    unawaited(_startCardPairing());
  }

  Future<void> _tvButtonAction() => TvStage.instance.act(context);

  /// Launch tap from the Surface/trackpad card. Connected → launch (TvStage).
  /// App known on the TV but no remote link → back to Pair on the card (was:
  /// the black sheet). Nothing known → rescan.
  Future<void> _handleLaunchTap() async {
    final tv = TvRemoteService.instance;
    if (tv.isConnected) {
      await _tvButtonAction();
      return;
    }
    if (TvStage.instance.appKnownOnTv || _pairTarget != null) {
      _repairFromCard();
      return;
    }
    if (!mounted) return;
    setState(() {
      _scanStep = _ScanStep.display;
      _scanLine = 'nothing to launch — rescanning';
    });
    unawaited(_startDisplayScan());
  }

  /// DIAL app launcher. Opens a sheet of well-known apps the box can launch
  /// over the standard DIAL protocol (this box is Cast/DIAL, so this is the
  /// permissionless "select apps while the kiosk is backgrounded" path -- no
  /// v2 system service, no ADB, nothing Play Protect flags). Uses the kiosk /
  /// display host as the box address, since that is the device we're paired to.
  Future<void> _showTvAppsSheet() async {
    final host =
        _displayClientIp ??
        DisplayStreamingService.instance.displayHost ??
        TvRemoteService.instance.connectedHost;
    if (host == null) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          const SnackBar(
            content: Text('No TV address known yet — pair or scan first'),
          ),
        );
      }
      return;
    }
    // Resolve the DIAL base once up front so the sheet can show reachability.
    unawaited(DialService.instance.discoverAppBase(knownHost: host));
    if (!mounted) return;
    await showModalBottomSheet<void>(
      context: context,
      backgroundColor: const Color(0xFF140A04),
      shape: const RoundedRectangleBorder(
        borderRadius: BorderRadius.vertical(top: Radius.circular(18)),
      ),
      builder: (ctx) {
        const orange = Color(0xFFEC5D10);
        return SafeArea(
          child: Padding(
            padding: const EdgeInsets.fromLTRB(18, 14, 18, 20),
            child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                const Text(
                  'Open an app on the TV',
                  style: TextStyle(
                    color: Colors.white,
                    fontSize: 16,
                    fontWeight: FontWeight.w700,
                  ),
                ),
                const SizedBox(height: 2),
                Text(
                  'via DIAL · $host',
                  style: TextStyle(
                    color: Colors.white.withOpacity(0.4),
                    fontSize: 11,
                  ),
                ),
                const SizedBox(height: 14),
                Wrap(
                  spacing: 10,
                  runSpacing: 10,
                  children: [
                    for (final app in DialService.knownApps)
                      GestureDetector(
                        onTap: () async {
                          Navigator.of(ctx).pop();
                          final ok = await DialService.instance.launch(
                            app.name,
                            knownHost: host,
                          );
                          if (!mounted) return;
                          ScaffoldMessenger.of(context).showSnackBar(
                            SnackBar(
                              content: Text(
                                ok
                                    ? 'Opening ${app.label} on the TV'
                                    : '${app.label} didn\'t open — the TV may not have it',
                              ),
                              backgroundColor: ok ? orange : Colors.red,
                            ),
                          );
                        },
                        child: Container(
                          padding: const EdgeInsets.symmetric(
                            horizontal: 16,
                            vertical: 12,
                          ),
                          decoration: BoxDecoration(
                            color: orange.withOpacity(0.18),
                            borderRadius: BorderRadius.circular(12),
                            border: Border.all(color: orange.withOpacity(0.5)),
                          ),
                          child: Text(
                            app.label,
                            style: const TextStyle(
                              color: Colors.white,
                              fontSize: 13.5,
                              fontWeight: FontWeight.w600,
                            ),
                          ),
                        ),
                      ),
                  ],
                ),
                const SizedBox(height: 12),
                Text(
                  'DIAL can launch apps but not drive the TV\'s menus — that '
                  'needs a certified Android TV. Playback of your own titles '
                  'stays on the pad.',
                  style: TextStyle(
                    color: Colors.white.withOpacity(0.35),
                    fontSize: 10.5,
                    height: 1.4,
                  ),
                ),
              ],
            ),
          ),
        );
      },
    );
  }

  Widget _buildFilteredTransactionList(
    List<Tx> txns, {
    required String emptyMessage,
  }) {
    return Expanded(
      child: txns.isEmpty
          ? Center(child: Text(emptyMessage))
          : ListView.builder(
              padding: const EdgeInsets.symmetric(horizontal: 16.0),
              itemCount: txns.length,
              itemBuilder: (context, index) {
                final txn = txns[index];
                final row = _buildTransactionListItem(txn, index);
                return KeyedSubtree(
                  key: ValueKey(
                    txn.transactionId ?? '${txn.type}:${txn.createdAt}:$index',
                  ),
                  child: row,
                );
              },
            ),
    );
  }

  // ── Admin: fetch + verify pending reloads ─────────────────────────────

  Future<void> _fetchPendingReloads() async {
    if (!mounted) return;
    setState(() => _reloadsLoading = true);
    try {
      final res = await http.get(
        Uri.parse('${AppConfig.baseUrl}/api/admin/reactivate-pending'),
        headers: {'Content-Type': 'application/json'},
      );
      if (res.statusCode == 200 && mounted) {
        final data = jsonDecode(res.body);
        setState(() {
          _pendingReloads = List<Map<String, dynamic>>.from(
            data['pending'] ?? [],
          );
        });
      }
    } catch (e) {
      debugPrint('❌ Admin reloads fetch error: $e');
    } finally {
      if (mounted) setState(() => _reloadsLoading = false);
    }
  }

  Future<void> _verifyReload(
    Map<String, dynamic> record,
    StateSetter setDialogState,
  ) async {
    final ref = record['ref'] as String;
    final timestampMs = DateTime.now().millisecondsSinceEpoch;

    setDialogState(() {});

    // Scan SMS inbox for ref MPESA confirmation on admin phone
    final sms = await PlatformChannels.queryMpesaSmsAfter(
      (DateTime.now().subtract(
        const Duration(minutes: 15),
      )).millisecondsSinceEpoch,
    );

    if (sms == null) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          const SnackBar(
            content: Text(
              'No M-Pesa SMS found in the last 15 min. Check admin phone inbox.',
            ),
            backgroundColor: Colors.orange,
          ),
        );
      }
      return;
    }

    final body = (sms['body'] as String?) ?? '';
    if (!body.toUpperCase().contains(ref.toUpperCase())) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(
            content: Text(
              'SMS found but ref $ref not in message. Check inbox manually.',
            ),
            backgroundColor: Colors.orange,
          ),
        );
      }
      return;
    }

    // Parse amount from the SMS
    final parsed = PaymentParser.parse(body);
    final parsedAmount = parsed['amount'] as double?;

    try {
      final res = await http.post(
        Uri.parse('${AppConfig.baseUrl}/api/reactivate/verify'),
        headers: {'Content-Type': 'application/json'},
        body: jsonEncode({
          'ref': ref,
          'amount': parsedAmount ?? record['amount_ksh'],
          'sender': sms['address'] ?? '',
        }),
      );
      final respData = jsonDecode(res.body);
      if (res.statusCode == 200) {
        if (mounted) {
          ScaffoldMessenger.of(context).showSnackBar(
            SnackBar(
              content: Text(
                '✅ Verified! +${respData['tokens_credited']} ST credited to device.',
              ),
              backgroundColor: Colors.green,
            ),
          );
          // Refresh the list — processed record disappears automatically
          await _fetchPendingReloads();
        }
      } else {
        if (mounted) {
          ScaffoldMessenger.of(context).showSnackBar(
            SnackBar(
              content: Text('Verify failed: ${respData['error'] ?? res.body}'),
              backgroundColor: Colors.red,
            ),
          );
        }
      }
    } catch (e) {
      debugPrint('❌ Admin verify error: $e');
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(
            content: Text('Network error: $e'),
            backgroundColor: Colors.red,
          ),
        );
      }
    }
  }

  Widget _buildAdminReloadsPage() {
    return DefaultTabController(
      length: 3,
      child: Column(
        children: [
          WalletStatusCard(
            showBalance: false,
            balance: Wallet.instance.balance.toDouble(),
            deviceId: deviceId ?? 'unknown',
            walletStatus: _walletStatus,
            authActive: _authActive,
            chainActive: _chainActive,
            storeActive: _storeActive,
            isTweaked: isTweakedAccount,
            availableHeight: 160,
            isOffline: Wallet.instance.isOffline,
          ),
          Container(
            color: const Color(0xFFEC5D10),
            child: const TabBar(
              indicatorColor: Colors.white,
              labelColor: Colors.white,
              unselectedLabelColor: Colors.white60,
              tabs: [
                Tab(text: 'Reloads'),
                Tab(text: 'SMS'),
                Tab(text: 'Handshake'),
              ],
            ),
          ),
          Expanded(
            child: TabBarView(
              children: [
                _buildReloadsTab(),
                _buildAdminSmsTab(),
                _buildHandshakeLogTab(),
              ],
            ),
          ),
        ],
      ),
    );
  }

  Widget _buildReloadCard(Map<String, dynamic> r) {
    const orange = Color(0xFFEC5D10);
    final ref = r['ref'] as String;
    final amountKsh = (r['amount_ksh'] as num).toDouble();
    final tokens = r['tokens'] as int;
    final ageMin = r['age_minutes'];
    final isExpired = ageMin != null && (ageMin as num) > 15;
    return Card(
      margin: const EdgeInsets.only(bottom: 10),
      color: isExpired ? Colors.red.shade50 : Colors.white,
      shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(10)),
      child: Padding(
        padding: const EdgeInsets.all(14.0),
        child: Row(
          children: [
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(
                    ref,
                    style: AppTextStyles.bodyLarge.copyWith(
                      fontWeight: FontWeight.bold,
                      fontFamily: 'monospace',
                    ),
                  ),
                  const SizedBox(height: 4),
                  Text(
                    'KSH ${amountKsh.toStringAsFixed(0)} → $tokens ST',
                    style: AppTextStyles.bodyMedium,
                  ),
                  if (ageMin != null)
                    Text(
                      isExpired
                          ? '⚠️ Expired (${ageMin.toStringAsFixed(0)} min ago)'
                          : '${ageMin.toStringAsFixed(0)} min ago',
                      style: AppTextStyles.bodySmall.copyWith(
                        color: isExpired ? Colors.red : Colors.grey,
                      ),
                    ),
                ],
              ),
            ),
            ElevatedButton(
              onPressed: isExpired
                  ? null
                  : () async {
                      await showDialog(
                        context: context,
                        builder: (dCtx) => StatefulBuilder(
                          builder: (dCtx, setDS) {
                            bool verifying = false;
                            return AlertDialog(
                              title: Text('Verify $ref'),
                              content: verifying
                                  ? const SizedBox(
                                      height: 40,
                                      child: Center(
                                        child: CircularProgressIndicator(),
                                      ),
                                    )
                                  : Text(
                                      'Credit $tokens ST (KSH ${amountKsh.toStringAsFixed(0)}) to device?\n\nAdmin phone SMS will be scanned automatically.',
                                    ),
                              actions: [
                                TextButton(
                                  onPressed: () => Navigator.of(dCtx).pop(),
                                  child: const Text('Cancel'),
                                ),
                                ElevatedButton(
                                  style: ElevatedButton.styleFrom(
                                    backgroundColor: orange,
                                  ),
                                  onPressed: verifying
                                      ? null
                                      : () async {
                                          setDS(() => verifying = true);
                                          Navigator.of(dCtx).pop();
                                          await _verifyReload(r, setDS);
                                        },
                                  child: const Text(
                                    'Verify',
                                    style: TextStyle(color: Colors.white),
                                  ),
                                ),
                              ],
                            );
                          },
                        ),
                      );
                    },
              style: ElevatedButton.styleFrom(
                backgroundColor: isExpired ? Colors.grey : orange,
                foregroundColor: Colors.white,
                padding: const EdgeInsets.symmetric(
                  horizontal: 14,
                  vertical: 8,
                ),
              ),
              child: Text(
                isExpired ? 'Expired' : 'Verify',
                style: AppTextStyles.bodyMedium.copyWith(
                  color: Colors.white,
                  fontWeight: FontWeight.w600,
                ),
              ),
            ),
          ],
        ),
      ),
    );
  }

  /// Screen-3 SMS feed: incoming M-Pesa messages the admin is auto-uploading,
  /// rendered in the same card design language as transaction items.
  Widget _buildAdminSmsTab() {
    return ValueListenableBuilder<List<AdminSmsItem>>(
      valueListenable: AdminSmsReconciler.instance.items,
      builder: (ctx, sms, _) {
        if (sms.isEmpty) {
          return Center(
            child: Column(
              mainAxisAlignment: MainAxisAlignment.center,
              children: [
                Icon(
                  Icons.sms_outlined,
                  color: _kAccent.withOpacity(0.4),
                  size: 48,
                ),
                const SizedBox(height: 12),
                const Text('No M-Pesa messages yet'),
                const SizedBox(height: 4),
                const Text(
                  'Incoming receipts appear here automatically',
                  style: TextStyle(fontSize: 12, color: Colors.black54),
                ),
              ],
            ),
          );
        }
        return ListView.builder(
          padding: const EdgeInsets.all(12),
          itemCount: sms.length,
          itemBuilder: (ctx, i) => _buildSmsItemCard(sms[i]),
        );
      },
    );
  }

  Widget _buildSmsItemCard(AdminSmsItem item) {
    // Status → badge colour + label, mirroring the transaction-card badges.
    final (String statusLabel, Color statusColor) = switch (item.status) {
      'reconciled' => ('Reconciled', Colors.green),
      'no_match' => ('Awaiting pair', Colors.orange),
      'error' => ('Error', Colors.red),
      _ => ('Uploaded', _kAccent),
    };
    return Container(
      margin: const EdgeInsets.symmetric(vertical: 8),
      padding: const EdgeInsets.all(10),
      decoration: BoxDecoration(
        color: const Color(0xFFDADADA),
        borderRadius: BorderRadius.circular(20),
      ),
      child: Container(
        padding: const EdgeInsets.all(14),
        decoration: BoxDecoration(
          color: _kCardFill,
          borderRadius: BorderRadius.circular(16),
        ),
        child: Row(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            // Thumb column — SMS icon (same 72px thumb slot as tx cards).
            Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.center,
              children: [
                Container(
                  width: 72,
                  height: 72,
                  decoration: BoxDecoration(
                    color: _kPlaceholder,
                    borderRadius: BorderRadius.circular(8),
                  ),
                  child: const Icon(Icons.sms, color: _kAccent, size: 28),
                ),
                const SizedBox(height: 6),
                const SizedBox(
                  width: 72,
                  child: Text(
                    'M-Pesa',
                    textAlign: TextAlign.center,
                    style: TextStyle(fontSize: 11, color: Colors.black87),
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                  ),
                ),
              ],
            ),
            const SizedBox(width: 12),
            // Description column — ref + parsed amount + a body preview.
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(
                    item.ref,
                    style: const TextStyle(
                      fontWeight: FontWeight.w700,
                      fontSize: 14,
                    ),
                  ),
                  const SizedBox(height: 2),
                  Text(
                    'KSH ${item.amount.toStringAsFixed(0)}',
                    style: const TextStyle(fontSize: 13, color: Colors.black87),
                  ),
                  const SizedBox(height: 4),
                  Text(
                    item.body,
                    maxLines: 2,
                    overflow: TextOverflow.ellipsis,
                    style: const TextStyle(fontSize: 11, color: Colors.black54),
                  ),
                ],
              ),
            ),
            const SizedBox(width: 10),
            // Badge column — status badge (mirrors tx amount badge).
            Container(
              padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 6),
              decoration: BoxDecoration(
                color: statusColor,
                borderRadius: BorderRadius.circular(20),
              ),
              child: Text(
                statusLabel,
                style: const TextStyle(
                  color: Colors.white,
                  fontSize: 11,
                  fontWeight: FontWeight.w600,
                ),
              ),
            ),
          ],
        ),
      ),
    );
  }

  Widget _buildReloadsTab() {
    if (_reloadsLoading)
      return const Center(child: CircularProgressIndicator());
    if (_pendingReloads.isEmpty) {
      return Center(
        child: Column(
          mainAxisAlignment: MainAxisAlignment.center,
          children: [
            Icon(
              Icons.check_circle_outline,
              color: const Color(0xFFEC5D10).withOpacity(0.4),
              size: 48,
            ),
            const SizedBox(height: 12),
            const Text('No pending reloads'),
          ],
        ),
      );
    }
    return ListView.builder(
      padding: const EdgeInsets.all(12),
      itemCount: _pendingReloads.length,
      itemBuilder: (ctx, i) => _buildReloadCard(_pendingReloads[i]),
    );
  }

  Widget _buildHandshakeLogTab() {
    return ListenableBuilder(
      listenable: HandshakeLogger.instance,
      builder: (ctx, _) {
        final events = HandshakeLogger.instance.events;
        return Column(
          children: [
            Padding(
              padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 6),
              child: Row(
                mainAxisAlignment: MainAxisAlignment.spaceBetween,
                children: [
                  Text(
                    'Handshake Log (${events.length})',
                    style: const TextStyle(fontWeight: FontWeight.bold),
                  ),
                  TextButton(
                    onPressed: HandshakeLogger.instance.clear,
                    child: const Text(
                      'Clear',
                      style: TextStyle(color: Color(0xFFEC5D10)),
                    ),
                  ),
                ],
              ),
            ),
            Expanded(
              child: events.isEmpty
                  ? const Center(
                      child: Text(
                        'No events yet.\nRestart the app to see boot sequence.',
                        textAlign: TextAlign.center,
                      ),
                    )
                  : ListView.builder(
                      padding: const EdgeInsets.symmetric(horizontal: 12),
                      itemCount: events.length,
                      itemBuilder: (ctx, i) {
                        final e = events[i];
                        final t = e.timestamp;
                        final time =
                            '${t.hour.toString().padLeft(2, '0')}:${t.minute.toString().padLeft(2, '0')}:${t.second.toString().padLeft(2, '0')}';
                        final bg = e.status == HandshakeStatus.ok
                            ? Colors.green.shade50
                            : e.status == HandshakeStatus.fail
                            ? Colors.red.shade50
                            : Colors.orange.shade50;
                        final border = e.status == HandshakeStatus.ok
                            ? Colors.green.shade200
                            : e.status == HandshakeStatus.fail
                            ? Colors.red.shade200
                            : Colors.orange.shade200;
                        return Container(
                          margin: const EdgeInsets.only(bottom: 6),
                          padding: const EdgeInsets.symmetric(
                            horizontal: 12,
                            vertical: 8,
                          ),
                          decoration: BoxDecoration(
                            color: bg,
                            borderRadius: BorderRadius.circular(8),
                            border: Border.all(color: border),
                          ),
                          child: Row(
                            crossAxisAlignment: CrossAxisAlignment.start,
                            children: [
                              Text(
                                e.emoji,
                                style: const TextStyle(fontSize: 16),
                              ),
                              const SizedBox(width: 8),
                              Expanded(
                                child: Column(
                                  crossAxisAlignment: CrossAxisAlignment.start,
                                  children: [
                                    Text(
                                      e.step.toUpperCase(),
                                      style: const TextStyle(
                                        fontSize: 11,
                                        fontWeight: FontWeight.bold,
                                        letterSpacing: 0.5,
                                      ),
                                    ),
                                    Text(
                                      e.detail,
                                      style: const TextStyle(fontSize: 12),
                                    ),
                                  ],
                                ),
                              ),
                              Text(
                                time,
                                style: const TextStyle(
                                  fontSize: 10,
                                  color: Colors.black45,
                                ),
                              ),
                            ],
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

  Future<void> _checkTweakedStatus() async {
    // Prefer live wallet e2 profile, then prefs, then chainz flags HTTP.
    var tweaked = Wallet.instance.accountTweaked;
    if (!tweaked) {
      final prefs = await SharedPreferences.getInstance();
      tweaked = prefs.getBool('account_tweaked') ?? false;
    }
    final deviceId = (await SharedPreferences.getInstance()).getString(
      'device_id',
    );
    if (deviceId != null && !tweaked) {
      try {
        final response = await http.get(
          Uri.parse('${AppConfig.baseUrl}/api/flags/$deviceId'),
          headers: {'Content-Type': 'application/json'},
        );
        if (response.statusCode == 200) {
          final data = jsonDecode(response.body);
          tweaked = data['account_tweaked'] == true;
        }
      } catch (e) {
        debugPrint('Error checking tweak status: $e');
      }
    }
    if (!mounted) return;
    if (isTweakedAccount != tweaked) {
      setState(() => isTweakedAccount = tweaked);
    }
  }

  bool _hasValidLocation() {
    final storedLocation = _activationManager.getLocation('Delivery');
    return storedLocation != null &&
        storedLocation['lat'] != null &&
        storedLocation['lon'] != null &&
        storedLocation['lat'] != 0.0 &&
        storedLocation['lon'] != 0.0;
  }

  bool _isNavigatingToDelivery = false;

  // ── Delivery action buttons ─────────────────────────────────────────────────

  Widget _buildDeliveryAction(Tx txn) {
    final isDrop = txn.type == 'drop';
    // Key: drop card uses drop_txn_id directly; buyer card uses purchase txn_id
    final stateKey = txn.transactionId ?? txn.id.toString();
    final state = _deliveryStates[stateKey] ?? DeliveryButtonState.idle;
    final svc = _callServices[stateKey];
    final clip = _lastClips[stateKey];
    final orange = _kAccent;

    // ─ Agent drop card ─────────────────────────────────────────────────────
    if (isDrop) {
      final dropTxnId = txn.transactionId ?? '';
      if (state == DeliveryButtonState.idle) {
        return _singleActionButton(
          label: 'Ready',
          onPressed: () => _agentMarkReady(txn),
        );
      }
      // talk or hasMessage
      return Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          // Mode toggle (only if agent NOT locked to video)
          if (svc != null && !svc.isVideoLocked)
            _buildModeToggle(svc, stateKey),
          // Message (only when clip received)
          if (state == DeliveryButtonState.hasMessage && clip != null)
            Padding(
              padding: const EdgeInsets.only(bottom: 6),
              child: _singleActionButton(
                label: clip.type == ClipType.video
                    ? '📹  Video Message  (tap to replay)'
                    : '📨  Message  (tap to replay)',
                onPressed: () => _playClip(clip, stateKey),
              ),
            ),
          // Talk — hold to record
          GestureDetector(
            onLongPressStart: (_) => svc?.startPTT(),
            onLongPressEnd: (_) => svc?.stopAndSendPTT(),
            child: _singleActionButton(
              label: svc?.isRecording == true
                  ? '🔴  Recording…'
                  : svc?.pttMode == PttMode.video
                  ? '📹  Hold to Record'
                  : '🎤  Hold to Talk',
              onPressed: null,
            ),
          ),
          const SizedBox(height: 6),
          // Zap — agent completion trigger
          _singleActionButton(
            label: '⚡  Zap — Mark Delivered',
            onPressed: () => _agentZap(dropTxnId),
          ),
        ],
      );
    }

    // ─ Buyer purchase card ────────────────────────────────────────────────────
    switch (state) {
      case DeliveryButtonState.idle:
        return _singleActionButton(
          label: 'Delivery',
          onPressed: () => _handleDelivery(txn),
        );

      case DeliveryButtonState.pending:
        return _deliveryPendingButton();

      case DeliveryButtonState.talk:
      case DeliveryButtonState.hasMessage:
        return Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            // Mode toggle — buyer always free to choose
            if (svc != null) _buildModeToggle(svc, stateKey),
            // Message (only when clip received)
            if (state == DeliveryButtonState.hasMessage && clip != null)
              Padding(
                padding: const EdgeInsets.only(bottom: 6),
                child: _singleActionButton(
                  label: clip.type == ClipType.video
                      ? '📹  Video Message  (tap to replay)'
                      : '📨  Message  (tap to replay)',
                  onPressed: () => _playClip(clip, stateKey),
                ),
              ),
            // Talk — hold to record
            GestureDetector(
              onLongPressStart: (_) => svc?.startPTT(),
              onLongPressEnd: (_) => svc?.stopAndSendPTT(),
              child: _singleActionButton(
                label: svc?.isRecording == true
                    ? '🔴  Recording…'
                    : svc?.pttMode == PttMode.video
                    ? '📹  Hold to Record'
                    : '🎤  Hold to Talk',
                onPressed: null,
              ),
            ),
          ],
        );
    }
  }

  /// Small pill toggle above the hold button.
  /// Tapping switches between 🎤 Voice and 📹 Video mode.
  Widget _buildModeToggle(DeliveryCallService svc, String stateKey) {
    final isVideo = svc.pttMode == PttMode.video;
    final orange = _kAccent;
    return Padding(
      padding: const EdgeInsets.only(bottom: 6),
      child: Row(
        mainAxisAlignment: MainAxisAlignment.center,
        children: [
          _modePill(
            icon: Icons.mic,
            label: 'Voice',
            active: !isVideo,
            onTap: () => setState(() => svc.disableVideoMode()),
          ),
          const SizedBox(width: 8),
          _modePill(
            icon: Icons.videocam,
            label: 'Video',
            active: isVideo,
            onTap: () => setState(() => svc.enableVideoMode()),
          ),
        ],
      ),
    );
  }

  Widget _modePill({
    required IconData icon,
    required String label,
    required bool active,
    required VoidCallback onTap,
  }) {
    return GestureDetector(
      onTap: onTap,
      child: AnimatedContainer(
        duration: const Duration(milliseconds: 200),
        padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 6),
        decoration: BoxDecoration(
          color: active ? _kAccent : _kAccent.withOpacity(0.12),
          borderRadius: BorderRadius.circular(20),
        ),
        child: Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            Icon(icon, size: 14, color: active ? Colors.white : _kAccent),
            const SizedBox(width: 4),
            Text(
              label,
              style: AppTextStyles.bodySmall.copyWith(
                color: active ? Colors.white : _kAccent,
                fontWeight: FontWeight.w600,
              ),
            ),
          ],
        ),
      ),
    );
  }

  Widget _deliveryPendingButton() {
    return TweenAnimationBuilder<double>(
      tween: Tween(begin: 0.6, end: 1.0),
      duration: const Duration(milliseconds: 800),
      curve: Curves.easeInOut,
      builder: (ctx, val, child) => Opacity(opacity: val, child: child),
      onEnd: () => setState(() {}), // retrigger
      child: SizedBox(
        height: 56,
        width: double.infinity,
        child: ElevatedButton(
          onPressed: null,
          style: ElevatedButton.styleFrom(
            backgroundColor: _kAccent.withOpacity(0.55),
            shape: RoundedRectangleBorder(
              borderRadius: BorderRadius.circular(16),
            ),
          ),
          child: Row(
            mainAxisAlignment: MainAxisAlignment.center,
            children: [
              const SizedBox(
                width: 16,
                height: 16,
                child: CircularProgressIndicator(
                  strokeWidth: 2,
                  color: Colors.white,
                ),
              ),
              const SizedBox(width: 10),
              Text(
                'Waiting for agent…',
                style: AppTextStyles.buttonLarge.copyWith(color: Colors.white),
              ),
            ],
          ),
        ),
      ),
    );
  }

  Future<void> _handleDelivery(Tx txn) async {
    final txnKey = txn.transactionId ?? txn.id.toString();
    final state = _deliveryStates[txnKey] ?? DeliveryButtonState.idle;

    if (state == DeliveryButtonState.pending) return; // waiting, do nothing

    if (state == DeliveryButtonState.idle) {
      // Buyer: show agent picker sheet
      await _showAgentPickerSheet(txn);
      return;
    }

    // talk / hasMessage — handled by dedicated buttons below
  }

  // ── Agent picker bottom sheet ────────────────────────────────────────────

  Future<void> _showAgentPickerSheet(Tx txn) async {
    // Fetch available agents
    List<Map<String, dynamic>> agents = [];
    try {
      final res = await http.get(
        Uri.parse('${AppConfig.baseUrl}/api/delivery/agents'),
      );
      if (res.statusCode == 200) {
        agents = List<Map<String, dynamic>>.from(
          jsonDecode(res.body)['agents'] ?? [],
        );
      }
    } catch (e) {
      debugPrint('❌ Agents fetch error: $e');
    }

    if (!mounted) return;
    if (agents.isEmpty) {
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(content: Text('No agents available right now.')),
      );
      return;
    }

    final orange = const Color(0xFFEC5D10);

    await showModalBottomSheet(
      context: context,
      backgroundColor: Colors.white,
      shape: const RoundedRectangleBorder(
        borderRadius: BorderRadius.vertical(top: Radius.circular(20)),
      ),
      builder: (ctx) => Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          const SizedBox(height: 12),
          Container(
            width: 40,
            height: 4,
            decoration: BoxDecoration(
              color: Colors.grey.shade300,
              borderRadius: BorderRadius.circular(2),
            ),
          ),
          const SizedBox(height: 16),
          Padding(
            padding: const EdgeInsets.symmetric(horizontal: 20),
            child: Row(
              children: [
                Icon(Icons.delivery_dining, color: orange),
                const SizedBox(width: 8),
                Text(
                  'Select Delivery Agent',
                  style: AppTextStyles.sectionHeader.copyWith(color: orange),
                ),
              ],
            ),
          ),
          const SizedBox(height: 12),
          ...agents.map((agent) {
            final label = agent['label'] as String? ?? agent['device_id'];
            final deviceId = agent['device_id'] as String;
            final isAdmin = agent['is_admin'] == true;
            return ListTile(
              leading: CircleAvatar(
                backgroundColor: orange.withOpacity(0.15),
                child: Icon(
                  isAdmin ? Icons.admin_panel_settings : Icons.person,
                  color: orange,
                ),
              ),
              title: Text(label, style: AppTextStyles.bodyLarge),
              subtitle: isAdmin
                  ? Text(
                      'Always available',
                      style: AppTextStyles.bodySmall.copyWith(
                        color: Colors.grey,
                      ),
                    )
                  : null,
              onTap: () {
                Navigator.of(ctx).pop();
                _assignAgent(txn, deviceId);
              },
            );
          }),
          const SizedBox(height: 16),
        ],
      ),
    );
  }

  // ── Assign agent → create drop txn ────────────────────────────────────────

  Future<void> _assignAgent(Tx txn, String agentDeviceId) async {
    final txnKey = txn.transactionId ?? txn.id.toString();
    setState(() => _deliveryStates[txnKey] = DeliveryButtonState.pending);

    try {
      final res = await http.post(
        Uri.parse('${AppConfig.baseUrl}/api/delivery/physical/assign'),
        headers: {'Content-Type': 'application/json'},
        body: jsonEncode({
          'buyer_device_id': deviceId ?? 'unknown',
          'agent_device_id': agentDeviceId,
          'buyer_txn_id': txnKey,
          'item_title': txn.item ?? 'Physical Delivery',
          'amount': txn.amount,
          'category': txn.category,
        }),
      );

      if (res.statusCode == 200) {
        final data = jsonDecode(res.body);
        final dropTxnId = data['drop_txn_id'] as String;
        if (mounted) {
          setState(() => _dropTxnIds[txnKey] = dropTxnId);
        }
        // Persist so we survive re-renders
        final prefs = await SharedPreferences.getInstance();
        await prefs.setString('delivery_drop_$txnKey', dropTxnId);
        await prefs.setString('delivery_agent_$txnKey', agentDeviceId);

        // Poll status until agent_ready
        _startStatusPoll(txnKey, dropTxnId, agentDeviceId, txn.category ?? '');
      } else {
        if (mounted) {
          setState(() => _deliveryStates[txnKey] = DeliveryButtonState.idle);
          ScaffoldMessenger.of(context).showSnackBar(
            SnackBar(content: Text('Assignment failed (${res.statusCode})')),
          );
        }
      }
    } catch (e) {
      debugPrint('❌ Assign error: $e');
      if (mounted)
        setState(() => _deliveryStates[txnKey] = DeliveryButtonState.idle);
    }
  }

  // ── Poll agent_ready status ──────────────────────────────────────────────────

  void _startStatusPoll(
    String txnKey,
    String dropTxnId,
    String agentDeviceId,
    String category,
  ) {
    _statusTimers[txnKey]?.cancel();
    _statusTimers[txnKey] = Timer.periodic(const Duration(seconds: 5), (
      _,
    ) async {
      try {
        final res = await http.get(
          Uri.parse(
            '${AppConfig.baseUrl}/api/delivery/physical/status/$dropTxnId',
          ),
        );
        if (res.statusCode == 200) {
          final data = jsonDecode(res.body);
          if (data['agent_ready'] == true && mounted) {
            _statusTimers[txnKey]?.cancel();
            setState(() => _deliveryStates[txnKey] = DeliveryButtonState.talk);
            _initWebRTC(txnKey, dropTxnId, 'buyer', category: category);
          }
        }
      } catch (e) {
        debugPrint('❌ Status poll error: $e');
      }
    });
  }

  // ── Agent: mark ready ───────────────────────────────────────────────────────

  Future<void> _agentMarkReady(Tx txn) async {
    final dropTxnId = txn.transactionId ?? '';
    final category = txn.category ?? '';
    try {
      final res = await http.post(
        Uri.parse(
          '${AppConfig.baseUrl}/api/delivery/physical/ready/$dropTxnId',
        ),
      );
      if (res.statusCode == 200 && mounted) {
        setState(() => _deliveryStates[dropTxnId] = DeliveryButtonState.talk);
        _initWebRTC(dropTxnId, dropTxnId, 'agent', category: category);
      }
    } catch (e) {
      debugPrint('❌ Agent ready error: $e');
    }
  }

  // ── WebRTC init ──────────────────────────────────────────────────────────────

  void _initWebRTC(
    String stateKey,
    String dropTxnId,
    String role, {
    String category = '',
  }) {
    final svc = DeliveryCallService(
      dropTxnId: dropTxnId,
      localRole: role,
      category: category,
    );
    svc.onClipReceived = () {
      if (mounted)
        setState(() {
          _deliveryStates[stateKey] = DeliveryButtonState.hasMessage;
          _lastClips[stateKey] = svc.lastReceivedClip;
        });
    };
    _callServices[stateKey]?.dispose();
    _callServices[stateKey] = svc;
    svc.init();
  }

  // ── Play received clip ─────────────────────────────────────────────────────────

  Future<void> _playClip(DeliveryClip clip, String stateKey) async {
    final dir = await getTemporaryDirectory();
    if (clip.type == ClipType.audio) {
      final file = File(
        '${dir.path}/recv_${DateTime.now().millisecondsSinceEpoch}.m4a',
      );
      await file.writeAsBytes(clip.bytes);
      await _clipPlayer.stop();
      await _clipPlayer.play(DeviceFileSource(file.path));
    } else {
      // Video — play inline on the primary orange screen
      final file = File(
        '${dir.path}/recv_${DateTime.now().millisecondsSinceEpoch}.mp4',
      );
      await file.writeAsBytes(clip.bytes);
      await _videoController?.dispose();
      final ctrl = VideoPlayerController.file(file);
      await ctrl.initialize();
      ctrl.setLooping(false);
      if (mounted) {
        setState(() {
          _videoController = ctrl;
          _activeVideoKey = stateKey;
        });
        ctrl.play();
      }
    }
  }

  /// PiP window: same framing as the in-app 160px card (cover), with the
  /// white playback chrome that only belongs here — not on the in-app card
  /// (orange buttons already cover that).
  Widget _buildPipOnlySurface() {
    final c = _localVideoController;
    if (c == null || !c.value.isInitialized) {
      return const Material(
        color: Colors.black,
        child: Center(
          child: CircularProgressIndicator(color: Color(0xFFEC5D10)),
        ),
      );
    }
    final playing = c.value.isPlaying;
    return Material(
      color: Colors.black,
      child: GestureDetector(
        behavior: HitTestBehavior.opaque,
        onTap: () {
          setState(() => _pipChromeVisible = !_pipChromeVisible);
          _pipChromeTimer?.cancel();
          if (_pipChromeVisible) {
            _pipChromeTimer = Timer(const Duration(seconds: 3), () {
              if (mounted) setState(() => _pipChromeVisible = false);
            });
          }
        },
        child: Stack(
          fit: StackFit.expand,
          children: [
            FittedBox(
              fit: BoxFit.cover,
              clipBehavior: Clip.hardEdge,
              child: SizedBox(
                width: c.value.size.width == 0 ? 16 : c.value.size.width,
                height: c.value.size.height == 0 ? 9 : c.value.size.height,
                child: MpvVideo(c),
              ),
            ),
            if (_pipChromeVisible)
              Positioned(
                left: 0,
                right: 0,
                bottom: 8,
                child: Row(
                  mainAxisAlignment: MainAxisAlignment.center,
                  children: [
                    _HoldSeek(
                      forward: false,
                      onSeek: (d) => _localTransport('seek_by', positionMs: d),
                      child: IconButton(
                        icon: const Icon(
                          Icons.replay_10,
                          color: Colors.white,
                          size: 36,
                        ),
                        onPressed: () =>
                            _localTransport('seek_by', positionMs: -10000),
                      ),
                    ),
                    const SizedBox(width: 12),
                    IconButton(
                      icon: Icon(
                        playing
                            ? Icons.pause_circle_filled
                            : Icons.play_circle_filled,
                        color: Colors.white,
                        size: 48,
                      ),
                      onPressed: () =>
                          _localTransport(playing ? 'pause' : 'play'),
                    ),
                    const SizedBox(width: 12),
                    _HoldSeek(
                      forward: true,
                      onSeek: (d) => _localTransport('seek_by', positionMs: d),
                      child: IconButton(
                        icon: const Icon(
                          Icons.forward_10,
                          color: Colors.white,
                          size: 36,
                        ),
                        onPressed: () =>
                            _localTransport('seek_by', positionMs: 10000),
                      ),
                    ),
                  ],
                ),
              ),
          ],
        ),
      ),
    );
  }

  /// Same frame as WalletStatusCard / TvTrackpad: margin 16, height 160, radius 16.
  /// Video only — orange buttons below are the in-app controls.
  Widget _buildLocalPlayerCard() {
    final c = _localVideoController;
    final frame = BoxDecoration(
      color: Colors.black,
      borderRadius: BorderRadius.circular(16),
      boxShadow: [
        BoxShadow(
          color: const Color(0xFFEC5D10).withOpacity(0.25),
          blurRadius: 8,
          offset: const Offset(0, 4),
        ),
      ],
    );
    if (c == null || !c.value.isInitialized) {
      return Container(
        height: _streamCardH,
        width: double.infinity,
        margin: const EdgeInsets.symmetric(horizontal: 16.0),
        alignment: Alignment.center,
        decoration: frame,
        child: const CircularProgressIndicator(color: Color(0xFFEC5D10)),
      );
    }
    return Container(
      height: _streamCardH,
      width: double.infinity,
      margin: const EdgeInsets.symmetric(horizontal: 16.0),
      decoration: frame,
      clipBehavior: Clip.antiAlias,
      child: FittedBox(
        fit: BoxFit.cover,
        clipBehavior: Clip.hardEdge,
        child: SizedBox(
          width: c.value.size.width == 0 ? 16 : c.value.size.width,
          height: c.value.size.height == 0 ? 9 : c.value.size.height,
          child: MpvVideo(c),
        ),
      ),
    );
  }

  Widget _buildInlineVideoPlayer() {
    final ctrl = _videoController;
    if (ctrl == null || !ctrl.value.isInitialized)
      return const SizedBox.shrink();
    return Container(
      margin: const EdgeInsets.symmetric(horizontal: 16, vertical: 8),
      decoration: BoxDecoration(
        color: Colors.black,
        borderRadius: BorderRadius.circular(14),
      ),
      child: Stack(
        children: [
          ClipRRect(
            borderRadius: BorderRadius.circular(14),
            child: AspectRatio(
              aspectRatio: ctrl.value.aspectRatio,
              child: VideoPlayer(ctrl),
            ),
          ),
          // Replay / close controls
          Positioned(
            top: 8,
            right: 8,
            child: Row(
              children: [
                GestureDetector(
                  onTap: () {
                    ctrl.seekTo(Duration.zero);
                    ctrl.play();
                  },
                  child: Container(
                    padding: const EdgeInsets.all(6),
                    decoration: BoxDecoration(
                      color: _kAccent,
                      shape: BoxShape.circle,
                    ),
                    child: const Icon(
                      Icons.replay,
                      color: Colors.white,
                      size: 18,
                    ),
                  ),
                ),
                const SizedBox(width: 6),
                GestureDetector(
                  onTap: () {
                    ctrl.pause();
                    if (mounted)
                      setState(() {
                        _videoController = null;
                        _activeVideoKey = null;
                      });
                  },
                  child: Container(
                    padding: const EdgeInsets.all(6),
                    decoration: const BoxDecoration(
                      color: Colors.black54,
                      shape: BoxShape.circle,
                    ),
                    child: const Icon(
                      Icons.close,
                      color: Colors.white,
                      size: 18,
                    ),
                  ),
                ),
              ],
            ),
          ),
        ],
      ),
    );
  }

  // ── Zap completion (agent) ────────────────────────────────────────────────────

  Future<void> _agentZap(String dropTxnId) async {
    // Look up delivery_id from the drop transaction item string:
    // format: "delivery_completion_{id}" or item title fallback
    // For now hit the existing zap endpoint via delivery id embedded in drop_txn_id
    // drop_txn_id format: drop_{buyer_txn_id_prefix}_{timestamp}
    // We need the actual delivery record. Use session status to find it.
    try {
      // Find delivery by drop_txn_id via a search on the backend
      final res = await http.post(
        Uri.parse('${AppConfig.baseUrl}/api/delivery/physical/zap/$dropTxnId'),
        headers: {'Content-Type': 'application/json'},
      );
      if (res.statusCode == 200 && mounted) {
        _callServices[dropTxnId]?.dispose();
        _callServices.remove(dropTxnId);
        setState(() => _deliveryStates.remove(dropTxnId));
        ScaffoldMessenger.of(context).showSnackBar(
          const SnackBar(
            content: Text('✅ Delivery complete! Rewards on their way.'),
            backgroundColor: Colors.green,
          ),
        );
        _fetchDatabaseRecords();
      } else {
        final data = jsonDecode(res.body);
        if (mounted) {
          ScaffoldMessenger.of(context).showSnackBar(
            SnackBar(content: Text('Zap failed: ${data['error'] ?? res.body}')),
          );
        }
      }
    } catch (e) {
      debugPrint('❌ Zap error: $e');
    }
  }

  /// The "Remote" action for Entertainment purchases now reflects the real
  /// torrent download state instead of a static button:
  /// - no record yet -> legacy purchase (predates this feature) or magnet
  ///   never registered; tapping explains that instead of pretending to work.
  /// - downloading -> live percentage, non-actionable (auto-connected already).
  /// - completed -> "Play" opens the persisted file_path via OpenFile.
  /// - failed -> "Retry" re-attempts the download from scratch.
  ///
  /// [fullWidth] renders it as a full-width action bar (matches the item
  /// listing's purchase-button style) instead of a small trailing pill.
  // --- Garage mode -----------------------------------------------------
  // Fixed transaction IDs so _remoteState can recognize these
  // synthetic ENT rows and render their state directly, bypassing
  // TorrentDownloadService/the real downloads DB entirely (see
  // product_backlog.md #3 — deliberately not wired through the real
  // machinery). "failed"/Retry is intentionally not included here.
  //
  // Exception: the Setup row (row 0 of the Streaming set — see
  // sprint_burst_display_streaming_garage_20260708.md §4) reads a REAL
  // signal: the microserver's /share-session status. "Paired" for this
  // sprint = a second device completed the /share handshake this session.
  static const _garageEntSetupTxnId = 'garage_ent_setup';
  static const _garageEntDownloadTxnId = 'garage_ent_download';
  static const _garageEntDownloadingTxnId = 'garage_ent_downloading';
  static const _garageEntPlayTxnId = 'garage_ent_play';

  // Real-pipeline test entry (not synthetic) — deliberately NOT one of the
  // four IDs above, so it falls through the isGarageMode switch below and
  // exercises the actual TorrentDownloadService end to end: local microserver
  // POST /api/v1/torrents/magnet -> real DownloadRecord -> polling ->
  // completed -> Play / Play on display -> real Range-HTTP file serve.
  // No chainz2 backend involved: this hits only the app's own embedded
  // torrent engine, so it tests the client pipeline independent of backend
  // infra. Content is Big Buck Bunny (Blender Foundation, CC BY 3.0) --
  // public domain, standard cross-client test torrent.
  static const _garageEntRealDownloadTxnId = 'garage_ent_real_bbb';
  static const _bigBuckBunnyMagnet =
      'magnet:?xt=urn:btih:C9E15763F722F23E98A29DECDFAE341B98D53056'
      '&dn=Big+Buck+Bunny'
      '&tr=udp://tracker.leechers-paradise.org:6969'
      '&tr=udp://tracker.coppersurfer.tk:6969'
      '&tr=udp://tracker.opentrackr.org:1337/announce'
      '&tr=udp://explodie.org:6969'
      '&tr=udp://tracker.empire-js.us:1337'
      '&tr=wss://tracker.btorrent.xyz'
      '&tr=wss://tracker.openwebtorrent.com'
      '&tr=wss://tracker.fastcast.nz';

  List<Tx> _generateGarageModeTransactions() {
    final now = DateTime.now();
    var minutesAgo = 0;
    Tx mk({
      required String type,
      required double amount,
      String? item,
      String? category,
      String? transactionId,
      double fee = 0.0,
    }) {
      minutesAgo++;
      return Tx(
        clientDeviceId: -1, // garage mode: synthetic, not a real local DB row
        type: type,
        amount: amount,
        fee: fee,
        transactionId: transactionId,
        item: item,
        category: category,
        createdAt: now
            .subtract(Duration(minutes: minutesAgo))
            .toUtc()
            .toIso8601String(),
      );
    }

    return [
      mk(type: 'purchase_token', amount: 500, item: 'Token top-up'),
      mk(type: 'credit', amount: 50, item: 'Referral bonus'),
      mk(type: 'drop', amount: 20, item: 'delivery_completion_1', fee: 2),
      mk(
        type: 'item_purchase',
        amount: 120,
        item: 'Wireless Charger',
        category: 'pr.physical_plus',
        fee: 6,
      ),
      mk(
        type: 'item_purchase',
        amount: 80,
        item: 'Custom Phone Case',
        category: 'pu.callback',
        fee: 4,
      ),
      // Setup — row 0 of the Streaming set: pairing gate, not a download
      // lifecycle state. amount 0: it's a precondition, not a purchase.
      mk(
        type: 'item_purchase',
        amount: 0,
        item: 'Display Setup',
        category: 'ent.movies',
        transactionId: _garageEntSetupTxnId,
      ),
      mk(
        type: 'item_purchase',
        amount: 200,
        item: 'Garage Movie — Download',
        category: 'ent.movies',
        transactionId: _garageEntDownloadTxnId,
      ),
      mk(
        type: 'item_purchase',
        amount: 200,
        item: 'Garage Movie — Downloading',
        category: 'ent.movies',
        transactionId: _garageEntDownloadingTxnId,
      ),
      mk(
        type: 'item_purchase',
        amount: 200,
        item: 'Garage Movie — Play',
        category: 'ent.tv_shows',
        transactionId: _garageEntPlayTxnId,
      ),
      mk(
        type: 'item_purchase',
        amount: 0,
        item: 'Big Buck Bunny (real download test)',
        category: 'ent.movies',
        transactionId: _garageEntRealDownloadTxnId,
      ),
    ];
  }

  /// Polls the local microserver's /share-session (the same endpoint the
  /// share page's own JS polls) and updates the Setup row's paired state.
  /// "Paired" for this sprint = the handshake reached ready/permitted —
  /// i.e. a second device actually walked the share flow this session.
  Future<void> _pollShareSessionStatus() async {
    try {
      final response = await http
          .get(Uri.parse('http://127.0.0.1:8440/share-session'))
          .timeout(const Duration(seconds: 2));
      if (response.statusCode != 200) return;
      final data = jsonDecode(response.body) as Map<String, dynamic>;
      final status = data['status'] as String?;
      final paired = status == 'ready' || status == 'permitted';
      final clientIp = data['client_ip'] as String?;
      final handshakeHost = (clientIp != null && clientIp.isNotEmpty)
          ? clientIp
          : null;

      if (paired && handshakeHost != null) {
        // Real handshake: an explicit re-link, so it clears any untangle and
        // owns the display target from here on.
        _shareSessionSeen = true;
        _displayUntangled = false;
        _kioskCandidates.add(handshakeHost);
        DisplayStreamingService.instance.selectDisplay(handshakeHost);
        if (handshakeHost != _displayClientIp || !_displayPaired) {
          if (mounted) {
            setState(() {
              _displayClientIp = handshakeHost;
              _displayPaired = true;
            });
          }
        }
        return;
      }

      // No handshake (or the share session was reset). Do NOT clobber a kiosk
      // we found over mDNS: the kiosk advert is a perfectly good display
      // target, and overwriting it with a null/empty client_ip is what made an
      // installed-APK pair lose its display target after every poll tick.
      if (!_shareSessionSeen) return;
      _shareSessionSeen = false;
      // The handshake ending (TV finished the download, or the scan was left)
      // used to clear the target outright unless mDNS had also heard the
      // kiosk -- which many routers never deliver. So "Play on display" fell
      // back to plain Play right after installing on the TV. Ask the last
      // client directly first: it's usually the kiosk that just installed.
      final kioskHost =
          TvRemoteService.instance.wowzeeHost ?? await _probeKiosks();
      if (kioskHost != null) {
        DisplayStreamingService.instance.selectDisplay(kioskHost);
        if (mounted) {
          setState(() {
            _displayClientIp = kioskHost;
            _displayPaired = true;
          });
        }
      } else {
        DisplayStreamingService.instance.clearDisplay();
        if (mounted) {
          setState(() {
            _displayClientIp = null;
            _displayPaired = false;
          });
        }
      }
    } catch (_) {
      // Microserver not up yet or timed out — leave state as-is; the next
      // 3s tick retries. Not an error worth surfacing.
    }
  }

  /// Shows the pairing info the tester needs to type on the secondary
  /// device — the sender's share URL — plus current handshake status.
  Future<void> _showDisplaySetupSheet() async {
    // Resolve the sender's LAN/hotspot IP so the sheet can show a URL
    // that's actually reachable from the secondary device (localhost
    // obviously wouldn't be).
    String shareUrl = 'http://<this-device-ip>:8440/share';
    try {
      final interfaces = await NetworkInterface.list(
        type: InternetAddressType.IPv4,
      );
      for (final iface in interfaces) {
        for (final addr in iface.addresses) {
          if (!addr.isLoopback) {
            shareUrl = 'http://${addr.address}:8440/share';
            break;
          }
        }
      }
    } catch (_) {}

    if (!mounted) return;
    showModalBottomSheet(
      context: context,
      backgroundColor: Colors.white,
      shape: const RoundedRectangleBorder(
        borderRadius: BorderRadius.vertical(top: Radius.circular(16)),
      ),
      builder: (context) => Padding(
        padding: const EdgeInsets.all(20.0),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text(
              _displayPaired ? 'Display connected' : 'Set up a display',
              style: AppTextStyles.cardTitle,
            ),
            const SizedBox(height: 12),
            if (_displayPaired) ...[
              Text(
                _shareSessionSeen
                    ? 'A device completed the share handshake${_displayClientIp != null ? ' from $_displayClientIp' : ''}.'
                    : 'A Wowzee kiosk was found on the network${_displayClientIp != null ? ' at $_displayClientIp' : ''}.',
              ),
              const SizedBox(height: 8),
              Text(
                _shareSessionSeen
                    ? 'It can now act as the testing display for streaming.'
                    : 'Streaming works without pairing. Pair the remote only if you '
                          'need to bring the kiosk forward on the TV.',
              ),
            ] else ...[
              const Text('1. Turn on this device\'s hotspot'),
              const Text('2. Connect the display device to the hotspot'),
              const Text('3. On the display device\'s browser, open:'),
              const SizedBox(height: 8),
              SelectableText(
                shareUrl,
                style: const TextStyle(
                  fontWeight: FontWeight.w600,
                  color: Color(0xFFEC5D10),
                ),
              ),
              const SizedBox(height: 8),
              const Text('4. Follow the share flow to install the app'),
            ],
            const SizedBox(height: 12),
          ],
        ),
      ),
    );
  }

  /// Garage-mode-only: copies a small bundled asset out to a real temp file
  /// and opens it, so tapping Play in garage mode genuinely triggers the
  /// device's native app-chooser (same `OpenFile.open` call production
  /// uses) without needing a real downloaded file to back it.
  Future<void> _playGarageModePlaceholder() async {
    try {
      final data = await rootBundle.load('assets/audio/click.mp3');
      final tempDir = await getTemporaryDirectory();
      final file = File('${tempDir.path}/garage_mode_sample.mp3');
      await file.writeAsBytes(
        data.buffer.asUint8List(data.offsetInBytes, data.lengthInBytes),
      );
      final result = await OpenFile.open(file.path);
      debugPrint('[garage mode] OpenFile result: ${result.message}');
      if (result.type != ResultType.done && mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(
            content: Text('Could not open placeholder file: ${result.message}'),
          ),
        );
      }
    } catch (e) {
      debugPrint('[garage mode] placeholder playback error: $e');
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(content: Text('Garage mode playback error: $e')),
        );
      }
    }
  }

  /// This device's LAN/hotspot IPv4 for URLs the *display* must GET.
  /// Prefer an address on the same subnet as [nearHost] (the TV). Never cache
  /// across network changes — Wi‑Fi vs hotspot pick different interfaces.
  Future<String?> _senderLanIp({String? nearHost}) async {
    try {
      final candidates = <String>[];
      for (final iface in await NetworkInterface.list(
        type: InternetAddressType.IPv4,
        includeLoopback: false,
      )) {
        final name = iface.name.toLowerCase();
        for (final addr in iface.addresses) {
          if (addr.isLoopback) continue;
          final ip = addr.address;
          // SoftAP / hotspot interfaces first when present.
          final hotspot =
              name.contains('ap') ||
              name.contains('swlan') ||
              name.contains('softap') ||
              name.contains('wlan1');
          if (hotspot) {
            candidates.insert(0, ip);
          } else {
            candidates.add(ip);
          }
        }
      }
      if (candidates.isEmpty) return null;
      if (nearHost != null && nearHost.isNotEmpty) {
        final parts = nearHost.split('.');
        if (parts.length == 4) {
          final prefix = '${parts[0]}.${parts[1]}.${parts[2]}.';
          for (final ip in candidates) {
            if (ip.startsWith(prefix)) {
              debugPrint('[_senderLanIp] same-subnet $ip (near $nearHost)');
              return ip;
            }
          }
        }
      }
      debugPrint('[_senderLanIp] candidates=$candidates → ${candidates.first}');
      return candidates.first;
    } catch (e) {
      debugPrint('[_senderLanIp] $e');
    }
    return null;
  }

  /// Push a completed download to the paired display.
  ///
  /// The display cannot resolve anything local to us, so we hand it a URL it
  /// can actually GET: our own Range-capable file server
  /// (`_torrentServeFile`, /api/v1/torrents/{id}/download). This previously
  /// sent `infoHash: download.torrentId.toString()` — our LOCAL libtorrent
  /// session id, meaningless on another device — and no URL at all, so the
  /// display had nothing to fetch while both ends still reported success.
  /// A kiosk found over mDNS counts as a paired display: we have its address,
  /// which is the only thing streaming actually needs. The browser
  /// share-session handshake still works and takes precedence when present,
  /// since a real handshake is stronger evidence than a passive advert.
  Future<void> _restoreKioskCandidates() async {
    try {
      final prefs = await SharedPreferences.getInstance();
      final last = prefs.getString(_kLastDisplayHost);
      if (last != null && last.isNotEmpty) _kioskCandidates.add(last);
    } catch (_) {}
    await _probeKiosks();
  }

  String? _rememberedDisplayHost;
  void _rememberDisplayHost(String host) {
    _kioskCandidates.add(host);
    // Called from a listener that fires on every remote-service change:
    // only touch storage when the host actually changes.
    if (_rememberedDisplayHost == host) return;
    _rememberedDisplayHost = host;
    SharedPreferences.getInstance()
        .then((p) => p.setString(_kLastDisplayHost, host))
        .catchError((_) => false);
  }

  /// Asks each candidate host's own /api/status whether it is a Wowzee kiosk
  /// (DISPLAY BOT). A hit is registered exactly like an mDNS advert would be
  /// (ingestWowzeePeer), so _onWowzeePeersChanged adopts it as the display
  /// target and downloaded rows show "Play on display" -- no scan needed.
  /// Returns the first kiosk host found, or null.
  Future<String?> _probeKiosks() async {
    if (_kioskProbing) return TvRemoteService.instance.wowzeeHost;
    _kioskProbing = true;
    try {
      final hosts = <String>{
        ..._kioskCandidates,
        if (_displayClientIp != null) _displayClientIp!,
        for (final d in TvRemoteService.instance.discovered) d.host,
      };
      for (final host in hosts) {
        if (host.isEmpty || host == '127.0.0.1') continue;
        try {
          final res = await http
              .get(Uri.parse('http://$host:8440/api/status'))
              .timeout(const Duration(milliseconds: 1500));
          if (res.statusCode != 200) continue;
          final data = jsonDecode(res.body);
          if (data is! Map) continue;
          final isKiosk =
              data['bot_mode'] == 'BOT_DISPLAY_MODE' ||
              data['role'] == 'DISPLAY BOT';
          if (!isKiosk) continue;
          TvRemoteService.instance.ingestWowzeePeer(
            host: host,
            name: 'Wowzee Display',
          );
          _rememberDisplayHost(host);
          debugPrint('[page3] kiosk confirmed over HTTP at $host');
          return host;
        } catch (_) {}
      }
      return null;
    } finally {
      _kioskProbing = false;
    }
  }

  void _onWowzeePeersChanged() {
    final host = TvRemoteService.instance.wowzeeHost;
    if (host == null) return;
    // Untangled by the user (dead kiosk): remember the host for a later
    // rescan, but do not silently re-bind it as the display target.
    if (_displayUntangled) {
      _rememberDisplayHost(host);
      return;
    }
    _rememberDisplayHost(host);
    // `??=` used to pin the FIRST kiosk seen for the rest of the session, so a
    // TV that was re-advertised on a new address (or a second TV taking over)
    // was never adopted and streaming kept posting to the stale host. The
    // browser share-session handshake still outranks an advert, since a real
    // handshake is stronger evidence than a passive announcement.
    final handshakeOwnsTarget =
        _displayPaired && _displayClientIp != null && _shareSessionSeen;
    if (handshakeOwnsTarget) {
      DisplayStreamingService.instance.selectDisplay(_displayClientIp!);
      return;
    }
    if (_displayClientIp == host && _displayPaired) return;
    if (!mounted) {
      _displayClientIp = host;
      _displayPaired = true;
      DisplayStreamingService.instance.selectDisplay(host);
      return;
    }
    setState(() {
      _displayClientIp = host;
      _displayPaired = true;
    });
    DisplayStreamingService.instance.selectDisplay(host);
    debugPrint('[page3] kiosk discovered at $host — display target set');
  }

  /// Mirrors a display target chosen outside this page into the row-level state
  /// that decides "Play" vs "Play on display".
  ///
  /// The scan sheet selects a target directly on platforms that cannot pair
  /// (no Android TV remote plugin), so without this the selection would be
  /// invisible here and Play would still report "No display device paired yet".
  /// Clearing is deliberately left to whoever owns it -- `_pollShareSessionStatus`
  /// resets the target itself; a null host here only means "nothing selected".
  void _onDisplayTargetChanged() {
    final host = DisplayStreamingService.instance.displayHost;
    if (host == null || host.isEmpty) return;
    if (_displayUntangled) return; // user chose phone playback; don't re-bind
    if (_displayClientIp == host && _displayPaired) return;
    if (!mounted) {
      _displayClientIp = host;
      _displayPaired = true;
      return;
    }
    setState(() {
      _displayClientIp = host;
      _displayPaired = true;
    });
  }

  /// Send a transport command to the kiosk and refresh status straight after,
  /// so the row reflects the change without waiting for the next poll tick.
  Future<void> _sendTransport(String action, {int? positionMs}) async {
    final streaming = DisplayStreamingService.instance;
    final host = _displayClientIp ?? streaming.displayHost;
    if (host == null) {
      debugPrint('[page3] transport $action skipped — no display host');
      return;
    }
    if (action == 'play' || action == 'pause') {
      _holdPlayIntent(action == 'play');
    }
    streaming.selectDisplay(host);
    try {
      if (!await streaming.ensureSession() ||
          !await streaming.control(action, positionMs: positionMs)) {
        debugPrint('[page3] display control rejected: ${streaming.lastError}');
      }
      if (action == 'stop') {
        _playbackPoll?.cancel();
        await streaming.closeSession();
        TvStage.instance.unlockPad();
        if (mounted)
          setState(() {
            _playingTxnId = null;
            _playbackStatus = null;
            _displayActiveTxnId = null;
          });
        return;
      }
      // Held seek fires every 300ms. Awaiting a status poll after each one
      // serialised three network round-trips per tick against the kiosk's
      // (often decode-busy) isolate, so the button felt dead or jumped in
      // lurches. The 1s _playbackPoll already refreshes the row; seek is
      // fire-and-forget. Pause/play show optimistically via _holdPlayIntent,
      // so they don't need to block on a poll either.
      if (action == 'seek' ||
          action == 'seek_by' ||
          action == 'play' ||
          action == 'pause') {
        return;
      }
      await _pollPlaybackOnce();
    } catch (e) {
      debugPrint('[page3] transport $action failed: $e');
    }
  }

  Future<void> _pollPlaybackOnce() async {
    final host = _displayClientIp;
    if (host == null) return;
    final streaming = DisplayStreamingService.instance;
    streaming.selectDisplay(host);
    try {
      final status = await streaming.refreshStatus();
      if (status != null && mounted) {
        if (_playIntentUntil != null &&
            DateTime.now().isBefore(_playIntentUntil!) &&
            _playIntent != null) {
          status['playing'] = _playIntent;
        }
        setState(() => _playbackStatus = status);
        // Shared playhead: persist TV position so resume works on either side.
        final stage = status['current_stage']?.toString();
        if (stage == 'playing / pause' || stage == 'buffering') {
          unawaited(_saveDisplayBookmarkFromStatus());
        }
      }
    } catch (_) {
      // Kiosk may not be playing yet; the row falls back to its normal button.
    }
  }

  void _startPlaybackPolling(String txnId) {
    _playbackPoll?.cancel();
    _playingTxnId = txnId;
    _playbackPoll = Timer.periodic(
      const Duration(seconds: 1),
      (_) => _pollPlaybackOnce(),
    );
  }

  Future<void> _streamToDisplay(Tx txn) async {
    void snack(String msg, {Color? bg}) {
      if (mounted) {
        ScaffoldMessenger.of(
          context,
        ).showSnackBar(SnackBar(content: Text(msg), backgroundColor: bg));
      }
    }

    // Shown when the kiosk won't play: offer to untangle and play on the
    // phone instead, so the user never has to drop Wi-Fi to recover.
    void snackFallback(String msg, DownloadRecord d) {
      if (!mounted) return;
      final messenger = ScaffoldMessenger.of(context);
      messenger.clearSnackBars();
      messenger.showSnackBar(
        SnackBar(
          content: Text(msg, maxLines: 3, overflow: TextOverflow.ellipsis),
          backgroundColor: Colors.red.shade800,
          duration: const Duration(seconds: 5),
          behavior: SnackBarBehavior.floating,
          action: SnackBarAction(
            label: 'Play here',
            textColor: Colors.white,
            onPressed: () {
              messenger.hideCurrentSnackBar();
              _untangleDisplay(showSnack: false);
              unawaited(_playDownload(d));
            },
          ),
        ),
      );
    }

    if (_displayClientIp == null) {
      snack('No display device paired yet');
      return;
    }

    final transactionId = txn.transactionId;
    final download = transactionId != null
        ? TorrentDownloadService.instance.statusForTransaction(transactionId)
        : null;

    // Guard the preconditions the display depends on, rather than posting a
    // request that can only fail silently on the far end.
    if (download?.torrentId == null) {
      snack('No torrent linked to this purchase yet');
      return;
    }
    if (download!.state != DownloadState.completed) {
      snack('Still downloading — finish before sending to the display');
      return;
    }

    // This purchase is now the one on the display — drives its button morph.
    if (mounted) setState(() => _displayActiveTxnId = transactionId);

    final lanIp = await _senderLanIp(nearHost: _displayClientIp);
    if (lanIp == null) {
      snack('Could not resolve this device\'s network address', bg: Colors.red);
      return;
    }

    // Carry the unique transaction_id so the sender serves THIS purchase's
    // file. torrent_id alone is not unique -- a gift and a bought title can
    // share a magnet/torrent_id, and the serve endpoint's getDownloadByTorrentId
    // is limit:1, so it was handing back whichever row sorted first (the gift).
    // That is why the display "defaulted to the gifted media" while the title
    // read correctly. ?tx= disambiguates to the selected row's own filePath.
    final txQuery = transactionId != null
        ? '?tx=${Uri.encodeComponent(transactionId)}'
        : '';
    final streamUrl =
        'http://$lanIp:8440/api/v1/torrents/${download.torrentId}/download$txQuery';
    final mimeType = _inferMediaMimeType(download.filePath ?? '');
    final streaming = DisplayStreamingService.instance;
    streaming.selectDisplay(_displayClientIp!);

    if (_localPlayerActive) {
      await _pauseKeepingPlace();
      _disposeLocalPlayer();
    }
    var startMs = _lastStablePosMs;
    final bmKey = _bookmarkKeyFor(download);
    if (bmKey != null) {
      final bm = await _readBookmark(bmKey);
      if (bm != null && bm.pos > 1500 && !bm.completed) startMs = bm.pos;
    }

    if (mounted) {
      ScaffoldMessenger.of(context).clearSnackBars();
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(
          content: Text('Starting on display…'),
          duration: const Duration(seconds: 2),
          backgroundColor: const Color(0xFFEC5D10),
        ),
      );
      setState(() {
        _displayBuffering = true;
        _displayBufferPct = 0;
      });
    }

    try {
      // Fail fast when the TV is unreachable (common on client-isolated Wi‑Fi).
      //
      // This used to probe refreshStatus(), which is session-gated. On the
      // first cast there is no session yet -- play() is what creates one --
      // so a healthy kiosk answered "Invalid display session", the probe
      // returned null, and we reported the TV as unreachable and returned
      // before ever calling play(). pingDisplay() asks the ungated /diag
      // route instead, so this check now fails only on real unreachability.
      final reachable = await streaming.pingDisplay();
      if (!reachable) {
        snackFallback(
          'Display not reachable. Turn on this device’s hotspot and connect the display, '
          'or use Wi‑Fi without client isolation.',
          download,
        );
        if (mounted) {
          setState(() {
            _displayBuffering = false;
            _displayBufferPct = 0;
          });
        }
        return;
      }
      final ok = await streaming.play(
        streamUrl: streamUrl,
        mimeType: mimeType,
        title: txn.item ?? 'Loca stream',
        startPositionMs: startMs > 1500 ? startMs : null,
      );
      if (ok) {
        // POST only means "command received". The display may hang in
        // media_kit open (stuck logo ring). Poll until we see real
        // playback, an error, or a hard timeout — never treat
        // "media loaded" alone as success (that is the stuck state).
        const pollEvery = Duration(milliseconds: 1500);
        // Must cover TV prefill (~90s) + open; do not give up while buffer climbs.
        const giveUpAfter = Duration(seconds: 120);
        final deadline = DateTime.now().add(giveUpAfter);
        String? stage;
        String? err;
        var confirmed = false;

        if (mounted) {
          setState(() {
            _displayBuffering = true;
            _displayBufferPct = 0;
          });
        }
        while (DateTime.now().isBefore(deadline)) {
          await Future.delayed(pollEvery);
          try {
            final s = await streaming.refreshStatus();
            if (s == null) continue;
            stage = s['current_stage'] as String?;
            err = s['error'] as String?;
            final pct = (s['buffer_pct'] as num?)?.toDouble() ?? 0;
            if (mounted) {
              if (stage == 'buffering' || stage == 'media loaded') {
                setState(() {
                  _displayBuffering = true;
                  _displayBufferPct = pct;
                  _playbackStatus = s;
                });
              } else if (stage == 'playing / pause') {
                setState(() {
                  _displayBuffering = false;
                  _displayBufferPct = pct > 0 ? pct : _displayBufferPct;
                  _playbackStatus = s;
                });
              }
            }
            if (stage == 'playing / pause') {
              confirmed = true;
              break;
            }
            if (err != null && err.isNotEmpty) break;
            // Stay in the loop on media loaded / buffering.
          } catch (_) {
            // transient status failure — keep polling
          }
        }
        if (mounted) {
          setState(() => _displayBuffering = false);
        }

        // Only treat real playback as success — buffering at 0% is not ready.
        if (!confirmed && stage == 'playing / pause') {
          confirmed = true;
        }

        if (confirmed) {
          if (mounted) {
            ScaffoldMessenger.of(context).clearSnackBars();
          }
          snack('Playing on display', bg: Colors.green);
          // Don't force the pad lock on play: the per-title transport controls
          // playback and the user should stay free to move. (Pad nav lock is
          // manual via the pad's own Lock/Unlock when a remote is connected.)
          if (txn.transactionId != null) {
            _startPlaybackPolling(txn.transactionId!);
          }
        } else if (err != null && err.isNotEmpty) {
          // Drop the session so the pad is not left stream-locked on a dead play.
          await streaming.closeSession();
          snackFallback('Display error: $err', download);
        } else {
          await streaming.closeSession();
          snackFallback(
            'Display did not start (stage: ${stage ?? 'unknown'}). '
            'Prefer Android hotspot, or Wi‑Fi without client isolation. '
            'Tap “Play here” to watch on this device.',
            download,
          );
        }
      } else {
        snackFallback(
          'The display rejected the stream: ${streaming.lastError}',
          download,
        );
      }
    } catch (e) {
      debugPrint('[_streamToDisplay] error: $e');
      snackFallback(
        'Could not reach the display. Tap “Play here” instead.',
        download,
      );
    }
  }

  /// Returns a fixed-state widget for the 3 recognized garage-mode ENT
  /// transaction IDs, or null if this isn't one of them (so the caller
  /// falls through to the real TorrentDownloadService-backed logic).
  /// Maps a downloaded file's extension to a concrete media MIME type so
  /// OpenFile.open routes it to a video/audio player. Defaults to
  /// 'video/*' when the extension is unknown/absent (common for torrent
  /// payloads) rather than letting it fall back to a generic type that no
  /// player will claim.
  String _inferMediaMimeType(String path) {
    final lower = path.toLowerCase();
    final dot = lower.lastIndexOf('.');
    final ext = dot >= 0 ? lower.substring(dot) : '';
    const map = {
      '.mp4': 'video/mp4',
      '.m4v': 'video/x-m4v',
      '.mkv': 'video/x-matroska',
      '.webm': 'video/webm',
      '.avi': 'video/x-msvideo',
      '.mov': 'video/quicktime',
      '.wmv': 'video/x-ms-wmv',
      '.flv': 'video/x-flv',
      '.ts': 'video/mp2t',
      '.mp3': 'audio/mpeg',
      '.m4a': 'audio/mp4',
      '.aac': 'audio/aac',
      '.flac': 'audio/flac',
      '.wav': 'audio/wav',
    };
    return map[ext] ?? 'video/*';
  }

  // Bundled per-type transaction thumbnails (override the Material fallback
  // icon in _thumb). Gift -> silver coins, Load -> gold coin, and the seeded
  // Big Buck Bunny sample media title -> carrot. Returns null for everything
  // else, so real purchases keep their own cached image / the fallback icon.
  String? _txnThumbAsset(Tx txn) {
    if (txn.transactionId == kTestMovieTxnId)
      return 'assets/images/tx_sample.png';
    if (_isTacTxn(txn)) return 'assets/images/tx_load.png'; // gold coin
    switch (txn.type) {
      case 'purchase_token': // Load — self-load via M-Pesa mint flow
        return 'assets/images/tx_load.png';
      case 'gift':
      case 'credit': // Gift — admin-issued credit
        return 'assets/images/tx_gift.png';
    }
    return null;
  }

  // Get unique icon for each transaction type
  IconData _getTransactionIcon(String txnType) {
    switch (txnType) {
      // Class A — Gift: admin-issued, no SMS (card_giftcard = wrapped gift box)
      case 'gift':
      case 'credit':
        return Icons.card_giftcard;
      // Class A — Load: user self-load via M-Pesa mint flow (toll = token coin)
      case 'purchase_token':
        return Icons.toll;
      // Class B1 — item purchase
      case 'debit':
      case 'item_purchase':
        return Icons.shopping_bag;
      // Class B2 — tweaker delivery match
      case 'drop':
        return Icons.local_shipping;
      // Class C — end zap actor award
      case 'zap_completion_customer':
      case 'zap_completion_tweaker':
        return Icons.bolt;
      default:
        return Icons.swap_horiz;
    }
  }
}

/// Fullscreen local player. Listens to the controller so play/pause chrome
/// flips on the tap, not after the next route rebuild.
class _LocalFullscreenPlayer extends StatefulWidget {
  final MpvVideoController controller;
  final void Function(String action, int? positionMs) onAction;

  const _LocalFullscreenPlayer({
    required this.controller,
    required this.onAction,
  });

  @override
  State<_LocalFullscreenPlayer> createState() => _LocalFullscreenPlayerState();
}

class _LocalFullscreenPlayerState extends State<_LocalFullscreenPlayer> {
  bool? _forcedPlaying;

  @override
  void initState() {
    super.initState();
    widget.controller.addListener(_tick);
  }

  @override
  void dispose() {
    widget.controller.removeListener(_tick);
    super.dispose();
  }

  void _tick() {
    if (_forcedPlaying != null &&
        widget.controller.value.isPlaying == _forcedPlaying) {
      _forcedPlaying = null;
    }
    if (mounted) setState(() {});
  }

  @override
  Widget build(BuildContext context) {
    final ctrl = widget.controller;
    final playing = _forcedPlaying ?? ctrl.value.isPlaying;
    return Scaffold(
      backgroundColor: Colors.black,
      body: Stack(
        fit: StackFit.expand,
        children: [
          Center(
            child: ctrl.value.isInitialized
                ? FittedBox(
                    fit: BoxFit.contain,
                    child: SizedBox(
                      width: ctrl.value.size.width == 0
                          ? 16
                          : ctrl.value.size.width,
                      height: ctrl.value.size.height == 0
                          ? 9
                          : ctrl.value.size.height,
                      child: MpvVideo(ctrl),
                    ),
                  )
                : const SizedBox.shrink(),
          ),
          Positioned(
            left: 0,
            right: 0,
            bottom: 24,
            child: Row(
              mainAxisAlignment: MainAxisAlignment.center,
              children: [
                _HoldSeek(
                  forward: false,
                  onSeek: (d) => widget.onAction('seek_by', d),
                  child: IconButton(
                    icon: const Icon(
                      Icons.replay_10,
                      color: Colors.white,
                      size: 32,
                    ),
                    onPressed: () => widget.onAction('seek_by', -10000),
                  ),
                ),
                IconButton(
                  icon: Icon(
                    playing
                        ? Icons.pause_circle_filled
                        : Icons.play_circle_filled,
                    color: Colors.white,
                    size: 48,
                  ),
                  onPressed: () {
                    final next = !playing;
                    setState(() => _forcedPlaying = next);
                    widget.onAction(next ? 'play' : 'pause', null);
                  },
                ),
                _HoldSeek(
                  forward: true,
                  onSeek: (d) => widget.onAction('seek_by', d),
                  child: IconButton(
                    icon: const Icon(
                      Icons.forward_10,
                      color: Colors.white,
                      size: 32,
                    ),
                    onPressed: () => widget.onAction('seek_by', 10000),
                  ),
                ),
              ],
            ),
          ),
          Positioned(
            top: 12,
            right: 12,
            child: IconButton(
              icon: const Icon(
                Icons.fullscreen_exit,
                color: Colors.white,
                size: 28,
              ),
              onPressed: () => widget.onAction('fullscreen', null),
            ),
          ),
        ],
      ),
    );
  }
}

/// One key figure in the hero card's bottom row.
class _HeroStat {
  const _HeroStat(this.value, this.label, {this.check = false, this.dots});

  /// Shown as text, unless [check] is set (a finished step).
  final String value;
  final String label;
  final bool check;

  /// Optional status dots after the value (wallet: auth, store).
  final List<bool>? dots;
}

/// Hero card for the landing and streaming pages. Replaces the animated
/// face (eyes) with the reference layout, in the app's own colours:
///
///   top    -- one large figure (+ a unit or caption) and an icon chip;
///   middle -- the instruction, centred. While the card is taking text the
///             typed value mirrors on that same centre line, the prompt just
///             above it;
///   bottom -- a dashed rule that doubles as the progress meter (download or
///             APK share), then three key figures, each centred under its
///             label.
///
/// Motion is limited to the instruction: a short fade-and-rise whenever it
/// changes (or on replay), and a small shake on an error.
class _HeroCard extends StatefulWidget {
  const _HeroCard({
    required this.figure,
    required this.icon,
    required this.instruction,
    required this.stats,
    this.unit,
    this.meter,
    this.capturing = false,
    this.inputText = '',
    this.input,
    this.focus,
    this.keyboard = TextInputType.text,
    this.onTyped,
    this.replayTrigger = 0,
    this.errorTrigger = 0,
    this.alertTrigger = 0,
    this.busy = false,
    this.onChipTap,
    this.chipLabel,
  });

  /// Makes the icon circle a button (e.g. the app update: download/install).
  final VoidCallback? onChipTap;

  /// Screen-reader label for that button.
  final String? chipLabel;

  final String figure;
  final String? unit;
  final IconData icon;

  /// Centre line. While [capturing], this is the prompt above the input.
  final String instruction;
  final List<_HeroStat> stats;

  /// 0..1 fills the dashed rule; null leaves it a plain rule.
  final double? meter;

  final bool capturing;
  final String inputText;
  final TextEditingController? input;
  final FocusNode? focus;
  final TextInputType keyboard;
  final VoidCallback? onTyped;

  /// Bump to replay the instruction's arrival (card re-entered).
  final int replayTrigger;

  /// Bump for the brief error shake (bad input, backend error).
  final int errorTrigger;

  /// Bump to fire the short reverse-colour ALERT blink — an important,
  /// discrete event (credit landed, payment error, reload confirmed, wallet
  /// inactive / update ready). The LED display flashes inverted a few times.
  final int alertTrigger;

  /// While true, a continuous process is running (TV buffering / download /
  /// awaiting partials): the display does a slow LONG blink until it clears.
  final bool busy;

  @override
  State<_HeroCard> createState() => _HeroCardState();
}

class _HeroCardState extends State<_HeroCard> with TickerProviderStateMixin {
  // LED dot-matrix treatment: near-black display glass, orange lit text
  // (current palette #EC5D10), dim-orange labels. Figures/values render in the
  // DotGothic16 dot-matrix face with an orange bloom (see _glow).
  static const _bg = Color(0xFF080604); // near-black glass
  static const _ink = Color(0xFF4ADE80); // block network green
  static const _muted = Color(0xFF8A4A22); // dim orange (labels)
  static const _rule = Color(0x29EC5D10); // orange @ ~16%
  static const _chip = Color(0xFF17100A); // dark disc; orange ring + icon
  // Orange LED bloom for the lit digits/values.
  static const List<Shadow> _glow = [
    Shadow(color: Color(0xAAEC5D10), blurRadius: 10),
    Shadow(color: Color(0x55EC5D10), blurRadius: 20),
  ];

  late final AnimationController _shake = AnimationController(
    vsync: this,
    duration: const Duration(milliseconds: 380),
  );
  late final AnimationController _caret = AnimationController(
    vsync: this,
    duration: const Duration(milliseconds: 1000),
  );
  // Short reverse-colour ALERT flash — one-shot, ~3 fast flashes over its run.
  late final AnimationController _alertBlink = AnimationController(
    vsync: this,
    duration: const Duration(milliseconds: 620),
  );
  // Long slow blink while a continuous process is running.
  late final AnimationController _busyBlink = AnimationController(
    vsync: this,
    duration: const Duration(milliseconds: 1100),
  );
  int _replayGen = 0;

  // "464 ST" / "100 KSh" → 464.0 / 100.0 for change detection.
  double? _statNum(List<_HeroStat> stats, String label) {
    for (final s in stats) {
      if (s.label == label) {
        final m = RegExp(r'[\d,.]+').firstMatch(s.value);
        if (m == null) return null;
        return double.tryParse(m.group(0)!.replaceAll(',', ''));
      }
    }
    return null;
  }

  String? _statStr(List<_HeroStat> stats, String label) {
    for (final s in stats) {
      if (s.label == label) return s.value;
    }
    return null;
  }

  // The four important events, read off the card's own inputs so page3 needn't
  // thread four separate triggers: error, credit (Balance rose), wallet went
  // Inactive, update became available (chip turned tappable).
  bool _alertFires(_HeroCard old) {
    if (widget.alertTrigger != old.alertTrigger) return true;
    if (widget.errorTrigger != old.errorTrigger) return true;
    final ob = _statNum(old.stats, 'Balance');
    final nb = _statNum(widget.stats, 'Balance');
    if (ob != null && nb != null && nb > ob) return true;
    if (_statStr(old.stats, 'Wallet') != 'Inactive' &&
        _statStr(widget.stats, 'Wallet') == 'Inactive')
      return true;
    if (old.onChipTap == null && widget.onChipTap != null) return true;
    return false;
  }

  @override
  void initState() {
    super.initState();
    if (widget.capturing) _caret.repeat();
    if (widget.busy) _busyBlink.repeat(reverse: true);
  }

  @override
  void didUpdateWidget(covariant _HeroCard old) {
    super.didUpdateWidget(old);
    if (widget.replayTrigger != old.replayTrigger) _replayGen++;
    if (widget.errorTrigger != old.errorTrigger) _shake.forward(from: 0);
    if (_alertFires(old)) _alertBlink.forward(from: 0);
    if (widget.busy && !_busyBlink.isAnimating) {
      _busyBlink.repeat(reverse: true);
    } else if (!widget.busy && _busyBlink.isAnimating) {
      _busyBlink.stop();
      _busyBlink.animateTo(0, duration: const Duration(milliseconds: 220));
    }
    if (widget.capturing && !_caret.isAnimating) {
      _caret.repeat();
    } else if (!widget.capturing && _caret.isAnimating) {
      _caret.stop();
    }
  }

  @override
  void dispose() {
    _shake.dispose();
    _caret.dispose();
    _alertBlink.dispose();
    _busyBlink.dispose();
    super.dispose();
  }

  /// Fade + 6px rise whenever [text] (or the replay generation) changes.
  Widget _rising(String text, TextStyle style, {int maxLines = 2}) {
    return AnimatedSwitcher(
      duration: const Duration(milliseconds: 280),
      switchInCurve: Curves.easeOut,
      switchOutCurve: Curves.easeIn,
      transitionBuilder: (child, anim) => FadeTransition(
        opacity: anim,
        child: SlideTransition(
          position: Tween<Offset>(
            begin: const Offset(0, 0.35),
            end: Offset.zero,
          ).animate(anim),
          child: child,
        ),
      ),
      child: Text(
        text,
        key: ValueKey<String>('$text#$_replayGen'),
        textAlign: TextAlign.center,
        maxLines: maxLines,
        overflow: TextOverflow.ellipsis,
        style: style,
      ),
    );
  }

  Widget _middle() {
    final instructionStyle = GoogleFonts.jetBrainsMono(
      color: _ink,
      fontSize: 13,
      fontWeight: FontWeight.w300,
      height: 1.15,
      letterSpacing: -0.2,
    );
    if (!widget.capturing) {
      // Up to two lines, wrapped at spaces only -- a shared URL
      // (http://<ip>:8440/share) stays whole on one line.
      return Center(child: _rising(widget.instruction, instructionStyle));
    }

    // Long input (a pasted SMS) shows its tail, on one line, so the latest
    // keystrokes stay in view; the real field keeps the full text.
    final flat = widget.inputText.replaceAll(RegExp(r'\s+'), ' ');
    final shown = flat.length > 22
        ? '…${flat.substring(flat.length - 21)}'
        : flat;
    return Column(
      mainAxisSize: MainAxisSize.min,
      mainAxisAlignment: MainAxisAlignment.center,
      children: [
        _rising(
          widget.instruction,
          instructionStyle.copyWith(color: _muted, fontSize: 12),
          maxLines: 1,
        ),
        const SizedBox(height: 3),
        GestureDetector(
          behavior: HitTestBehavior.opaque,
          onTap: () => widget.focus?.requestFocus(),
          child: Container(
            constraints: const BoxConstraints(minWidth: 190),
            padding: const EdgeInsets.fromLTRB(6, 0, 6, 2),
            decoration: const BoxDecoration(
              border: Border(bottom: BorderSide(color: _ink, width: 1.5)),
            ),
            child: Row(
              mainAxisSize: MainAxisSize.min,
              mainAxisAlignment: MainAxisAlignment.center,
              children: [
                Flexible(
                  child: Text(
                    shown,
                    textAlign: TextAlign.center,
                    maxLines: 1,
                    overflow: TextOverflow.clip,
                    style: GoogleFonts.jetBrainsMono(
                      color: _ink,
                      fontSize: 18,
                      fontWeight: FontWeight.w400,
                      height: 1.15,
                      letterSpacing: 1,
                    ),
                  ),
                ),
                const SizedBox(width: 2),
                AnimatedBuilder(
                  animation: _caret,
                  builder: (_, __) => Opacity(
                    opacity: _caret.value < 0.5 ? 1 : 0,
                    child: Container(width: 2, height: 19, color: _ink),
                  ),
                ),
              ],
            ),
          ),
        ),
      ],
    );
  }

  Widget _stat(_HeroStat s) {
    final valueStyle = GoogleFonts.dotGothic16(
      color: _ink,
      fontSize: 15,
      height: 1.2,
      letterSpacing: 0.5,
      shadows: _glow,
    );
    final Widget value = s.check
        ? const Icon(Icons.check_rounded, color: _ink, size: 19)
        : Text(s.value, maxLines: 1, softWrap: false, style: valueStyle);
    return Column(
      mainAxisSize: MainAxisSize.min,
      children: [
        SizedBox(
          height: 19,
          child: FittedBox(
            fit: BoxFit.scaleDown,
            child: Row(
              mainAxisSize: MainAxisSize.min,
              children: [
                value,
                if (s.dots != null)
                  for (var i = 0; i < s.dots!.length; i++) ...[
                    const SizedBox(width: 4),
                    Container(
                      width: 6,
                      height: 6,
                      decoration: BoxDecoration(
                        shape: BoxShape.circle,
                        color: s.dots![i]
                            ? (i == 0
                                  ? const Color(0xFF4ADE80)
                                  : const Color(0xFFFBBF24))
                            : (i == 0 ? const Color(0xFFCF222E) : Colors.grey),
                      ),
                    ),
                  ],
              ],
            ),
          ),
        ),
        Text(
          s.label,
          textAlign: TextAlign.center,
          maxLines: 1,
          overflow: TextOverflow.ellipsis,
          style: GoogleFonts.poppins(
            color: _muted,
            fontSize: 11,
            fontWeight: FontWeight.w400,
            height: 1.3,
          ),
        ),
      ],
    );
  }

  @override
  Widget build(BuildContext context) {
    final card = Padding(
      padding: const EdgeInsets.symmetric(horizontal: 16),
      child: SizedBox(
        height: _Page3State._walletCardH,
        child: DecoratedBox(
          decoration: BoxDecoration(
            color: _bg,
            borderRadius: BorderRadius.circular(16),
            border: Border.all(color: const Color(0x3A4ADE80), width: 1),
            boxShadow: const [
              BoxShadow(
                color: Color(0x304ADE80),
                blurRadius: 22,
                spreadRadius: -6,
              ),
            ],
          ),
          child: Padding(
            padding: const EdgeInsets.fromLTRB(18, 14, 18, 12),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              mainAxisAlignment: MainAxisAlignment.spaceBetween,
              children: [
                // ── top: figure + chip ──────────────────────────────
                Row(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Expanded(
                      child: Row(
                        crossAxisAlignment: CrossAxisAlignment.baseline,
                        textBaseline: TextBaseline.alphabetic,
                        children: [
                          Text(
                            widget.figure,
                            maxLines: 1,
                            style: GoogleFonts.dotGothic16(
                              color: _ink,
                              fontSize: 34,
                              height: 1.0,
                              letterSpacing: 1,
                              shadows: _glow,
                            ),
                          ),
                          if (widget.unit != null &&
                              widget.unit!.isNotEmpty) ...[
                            const SizedBox(width: 7),
                            Flexible(
                              child: Text(
                                widget.unit!,
                                maxLines: 1,
                                overflow: TextOverflow.ellipsis,
                                style: GoogleFonts.poppins(
                                  color: _ink,
                                  fontSize: 13,
                                  fontWeight: FontWeight.w600,
                                  height: 1.0,
                                ),
                              ),
                            ),
                          ],
                        ],
                      ),
                    ),
                    const SizedBox(width: 12),
                    Semantics(
                      button: widget.onChipTap != null,
                      label: widget.chipLabel,
                      child: InkResponse(
                        onTap: widget.onChipTap,
                        radius: 26,
                        child: Container(
                          // 44px hit area around the 38px circle.
                          width: 44,
                          height: 44,
                          alignment: Alignment.center,
                          child: Container(
                            width: 38,
                            height: 38,
                            decoration: BoxDecoration(
                              color: _chip,
                              shape: BoxShape.circle,
                              // A tappable chip gets an ink ring, so it reads as a button.
                              border: widget.onChipTap != null
                                  ? Border.all(color: _ink, width: 2)
                                  : null,
                            ),
                            child: Icon(widget.icon, color: _ink, size: 18),
                          ),
                        ),
                      ),
                    ),
                  ],
                ),

                // ── middle: instruction / input, centred ─────────────
                SizedBox(
                  height: 44,
                  child: Stack(
                    fit: StackFit.expand,
                    children: [
                      AnimatedBuilder(
                        animation: _shake,
                        builder: (context, child) {
                          final t = _shake.value;
                          final dx = _shake.isAnimating
                              ? math.sin(t * math.pi * 6) * (1 - t) * 6
                              : 0.0;
                          return Transform.translate(
                            offset: Offset(dx, 0),
                            child: child,
                          );
                        },
                        child: _middle(),
                      ),
                      // The real field stays offstage, exactly as on the old
                      // card: it owns focus, the keyboard type and multi-line
                      // SMS paste; the centre line above only mirrors it.
                      if (widget.input != null && widget.focus != null)
                        Offstage(
                          child: TextField(
                            controller: widget.input,
                            focusNode: widget.focus,
                            keyboardType: widget.keyboard,
                            maxLines: widget.keyboard == TextInputType.multiline
                                ? 4
                                : 1,
                            onChanged: (_) => widget.onTyped?.call(),
                          ),
                        ),
                    ],
                  ),
                ),

                // ── rule / meter ─────────────────────────────────────
                TweenAnimationBuilder<double>(
                  tween: Tween<double>(
                    end: (widget.meter ?? 0).clamp(0.0, 1.0).toDouble(),
                  ),
                  duration: const Duration(milliseconds: 420),
                  curve: Curves.easeOut,
                  builder: (context, v, _) => SizedBox(
                    height: 2,
                    child: CustomPaint(
                      painter: _HeroRulePainter(
                        progress: widget.meter == null ? null : v,
                        dash: _rule,
                        fill: _ink,
                      ),
                    ),
                  ),
                ),

                // ── bottom: three key figures ────────────────────────
                AnimatedOpacity(
                  opacity: widget.capturing ? 0.55 : 1,
                  duration: const Duration(milliseconds: 220),
                  child: Row(
                    children: [
                      for (final s in widget.stats.take(3))
                        Expanded(child: _stat(s)),
                    ],
                  ),
                ),
              ],
            ),
          ),
        ),
      ),
    );

    return AnimatedBuilder(
      animation: Listenable.merge([_alertBlink, _busyBlink]),
      builder: (context, child) {
        // Alert: ~3 fast flashes (abs sine), one-shot. Busy: gentle slow pulse.
        final alertT = _alertBlink.isAnimating
            ? math.sin(_alertBlink.value * math.pi * 3).abs()
            : 0.0;
        final busyT = widget.busy ? _busyBlink.value * 0.45 : 0.0;
        final t = math.max(alertT, busyT).clamp(0.0, 1.0);
        if (t <= 0.001) return child!;
        // Reverse the LED colours: difference-blend orange over the whole card.
        return ColorFiltered(
          colorFilter: ColorFilter.mode(
            Color.fromRGBO(236, 93, 16, t),
            BlendMode.difference,
          ),
          child: child,
        );
      },
      child: card,
    );
  }
}

/// Dashed hairline across the card; with [progress] set, a solid ink line
/// from the left edge fills it -- the meter.
class _HeroRulePainter extends CustomPainter {
  const _HeroRulePainter({
    required this.progress,
    required this.dash,
    required this.fill,
  });

  final double? progress;
  final Color dash;
  final Color fill;

  @override
  void paint(Canvas canvas, Size size) {
    final y = size.height / 2;
    final dashPaint = Paint()
      ..color = dash
      ..strokeWidth = 1.5;
    const on = 5.0;
    const off = 4.0;
    for (var x = 0.0; x < size.width; x += on + off) {
      canvas.drawLine(
        Offset(x, y),
        Offset(math.min(x + on, size.width), y),
        dashPaint,
      );
    }
    final p = progress;
    if (p != null && p > 0) {
      canvas.drawLine(
        Offset(0, y),
        Offset(size.width * p, y),
        Paint()
          ..color = fill
          ..strokeWidth = 2
          ..strokeCap = StrokeCap.round,
      );
    }
  }

  @override
  bool shouldRepaint(_HeroRulePainter old) =>
      old.progress != progress || old.dash != dash || old.fill != fill;
}

/// Tap = one 10s step (the child's own onPressed). Hold = keep seeking until
/// released, faster the longer it is held: 10s steps, then 20s, then 30s,
/// every 300ms. Used on the in-app remote and the picture-in-picture chrome.
class _HoldSeek extends StatefulWidget {
  const _HoldSeek({
    required this.forward,
    required this.onSeek,
    required this.child,
    this.expand = false,
  });

  final bool forward;
  final void Function(int deltaMs) onSeek;
  final Widget child;

  /// The child is an Expanded (row slot): keep it the row's direct child.
  final bool expand;

  @override
  State<_HoldSeek> createState() => _HoldSeekState();
}

class _HoldSeekState extends State<_HoldSeek> {
  Timer? _timer;
  int _ticks = 0;

  void _start() {
    _timer?.cancel();
    _ticks = 0;
    HapticFeedback.selectionClick();
    _step();
    _timer = Timer.periodic(const Duration(milliseconds: 300), (_) => _step());
  }

  void _step() {
    _ticks++;
    // 4x: holding the seek button felt too slow to cover ground. Same 300ms
    // request cadence (so the display round-trip isn't flooded), 4x the jump.
    final ms = _ticks < 6 ? 40000 : (_ticks < 14 ? 80000 : 120000);
    widget.onSeek(widget.forward ? ms : -ms);
  }

  void _stop() {
    _timer?.cancel();
    _timer = null;
  }

  @override
  void dispose() {
    _stop();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    // The child used to carry its own onPressed, so a nested button gesture
    // competed with this widget's long-press -- a quick tap worked but the
    // hold was unreliable (the inner InkWell often won the arena, so the
    // acceleration never started). Own both gestures here and make the child
    // purely visual (IgnorePointer): tap = one discrete 10s step, hold =
    // accelerating seek. No double-fire, nothing to lose to the child.
    Widget wrap(Widget c) => GestureDetector(
      behavior: HitTestBehavior.opaque,
      onTap: () => widget.onSeek(widget.forward ? 10000 : -10000),
      onLongPressStart: (_) => _start(),
      onLongPressEnd: (_) => _stop(),
      onLongPressCancel: _stop,
      child: IgnorePointer(child: c),
    );
    final child = widget.child;
    if (widget.expand && child is Expanded) {
      return Expanded(flex: child.flex, child: wrap(child.child));
    }
    return wrap(child);
  }
}
