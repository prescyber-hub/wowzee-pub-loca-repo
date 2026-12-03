import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';

/// Thrown when a remote-only action is attempted on a build whose platform
/// channel has no native implementation (Linux/Windows/macOS desktop, and any
/// non-Android target).
///
/// [message] is written for a human, so a UI layer can render it verbatim after
/// its own prefix (the scan sheet uses "Pairing could not start: …") instead of
/// leaking the platform's `MissingPluginException` text into a snackbar.
class TvRemoteUnavailableException implements Exception {
  const TvRemoteUnavailableException([
    this.message = TvRemoteService.unavailableReason,
  ]);

  final String message;

  @override
  String toString() => message;
}

/// Android TV remote-control client.
///
/// Wraps the native Kotlin port of the Android TV Remote protocol v2
/// (see android/app/src/main/kotlin/com/loca_v6/tvremote/). Remoting is a
/// separate channel from streaming: this drives the TV's UI, while
/// stream-to-display continues to work over the existing microserver path.
///
/// Typical bootstrap:
///   1. [startDiscovery] -> [discovered] fills with TVs on the LAN
///   2. [startPairing] -> [pairingCodeRequired] fires, TV shows a 6-char code
///   3. [submitPairingCode] -> [paired] fires
///   4. [connect] -> [isConnected] goes true, orange indicator lights
///   5. [openUrl] to point the TV browser at this phone's /share endpoint,
///      or [launchApp] once Wowzee is installed on the TV.
///
/// Platform availability: the channel is registered from the Android
/// MainActivity only. On Linux/Windows/macOS-desktop builds there is no handler
/// at all, so every invoke used to throw `MissingPluginException` ("No
/// implementation found for method startPairing on channel
/// com.loca_v6/tv_remote") straight into the scan sheet. [remoteAvailable]
/// reports that up front, discovery falls back to the probe service, and every
/// action that genuinely needs the plugin throws
/// [TvRemoteUnavailableException] -- which reads as a sentence, not a stack
/// trace. Streaming (DisplayStreamingService) is unaffected: it is plain HTTP
/// to the kiosk and needs no pairing anywhere.
class TvRemoteService extends ChangeNotifier {
  TvRemoteService._();
  static final TvRemoteService instance = TvRemoteService._();

  static const MethodChannel _method = MethodChannel('com.loca_v6/tv_remote');
  static const EventChannel _events = EventChannel('com.loca_v6/tv_remote_events');

  StreamSubscription<dynamic>? _sub;

  /// Human-readable reason reported whenever a remote-only action cannot run on
  /// this platform. Deliberately says what still works, because the first
  /// question after "pairing is unavailable" is "can I still stream?".
  static const String unavailableReason =
      'Remote pairing needs the Android app — this build has no Android TV '
      'remote plugin. Scanning and streaming to a Wowzee kiosk still work.';

  /// Scan-sheet copy for the same condition, in banner form.
  static const String unavailableNotice =
      'Remote pairing (6467 → 6466) runs from the Android APK. This build can '
      'still find TVs and set one as the streaming display target.';

  /// True when this build's platform registers the native plugin. Android is
  /// the only one that does; desktop falls back to the probe service for
  /// discovery. [defaultTargetPlatform] is used rather than `Platform.isAndroid`
  /// so tests can drive both branches via `debugDefaultTargetPlatformOverride`.
  static bool get platformSupportsRemote =>
      !kIsWeb && defaultTargetPlatform == TargetPlatform.android;

  /// Null until the channel has been tried; false once an invoke came back with
  /// `MissingPluginException`, i.e. the plugin is absent even though the
  /// platform looked like it should have one.
  bool? _channelReady;

  /// False on every platform without the native remote plugin. Check this
  /// before offering a pairing action at all — do not rely on catching the
  /// failure after the fact.
  bool get remoteAvailable => _channelReady ?? platformSupportsRemote;

  /// Single funnel for every `com.loca_v6/tv_remote` invoke.
  ///
  /// Guarantees that a caller never sees a raw `MissingPluginException`: an
  /// absent plugin is converted into [TvRemoteUnavailableException], whose
  /// `toString()` is a sentence the UI can show.
  Future<T?> _invoke<T>(String method, [Map<String, dynamic>? args]) async {
    if (!remoteAvailable) throw const TvRemoteUnavailableException();
    try {
      return await _method.invokeMethod<T>(method, args);
    } on MissingPluginException {
      _channelReady = false;
      notifyListeners();
      throw const TvRemoteUnavailableException();
    }
  }

  /// Guarded invoke for calls whose absence on a desktop build is expected and
  /// harmless (browse start/stop, pairing abort, advertising). Returns false
  /// when the plugin is missing instead of throwing.
  Future<bool> _tryInvoke(String method, [Map<String, dynamic>? args]) async {
    try {
      await _invoke<dynamic>(method, args);
      return true;
    } on TvRemoteUnavailableException catch (e) {
      debugPrint('TvRemoteService.$method skipped — ${e.message}');
      return false;
    }
  }

  final List<DiscoveredTv> _discovered = <DiscoveredTv>[];
  List<DiscoveredTv> get discovered => List.unmodifiable(_discovered);

  /// Kiosks running our own app, found via _wowzee._tcp. These are what make
  /// streaming work on panels that ship no usable remote protocol: once we
  /// have the host we can post straight to its microserver.
  final List<DiscoveredTv> _wowzeePeers = <DiscoveredTv>[];
  List<DiscoveredTv> get wowzeePeers => List.unmodifiable(_wowzeePeers);

  /// Host of the first reachable kiosk, or null. page3 uses this as the
  /// display target when the browser share-page handshake has not happened.
  String? get wowzeeHost => _wowzeePeers.isEmpty ? null : _wowzeePeers.first.host;

  /// Port of the first reachable kiosk (defaults to 8440). The scan sheet and
  /// page3 must use this — not a hard-coded 8440 — because the probe adopts
  /// the port out of the `_wowzee._tcp` SRV record when mDNS names one.
  /// Falls back to [defaultKioskPort] when no kiosk is known yet.
  static const int defaultKioskPort = 8440;
  int get wowzeePort =>
      _wowzeePeers.isEmpty ? defaultKioskPort : _wowzeePeers.first.port;

  /// Full kiosk record for the first reachable kiosk, or null.
  DiscoveredTv? get wowzeePeer =>
      _wowzeePeers.isEmpty ? null : _wowzeePeers.first;

  static const String kWowzeeServiceType = '_wowzee._tcp.';
  static const String kAtvServiceType = '_androidtvremote2._tcp.';

  bool _isConnected = false;
  bool get isConnected => _isConnected;

  bool _remotePaired = false;
  bool get remotePaired => _remotePaired;

  bool get kioskDiscovered => _wowzeePeers.isNotEmpty;

  String? _connectedHost;
  String? get connectedHost => _connectedHost;

  /// Package/app id currently in the foreground on the TV, when the TV
  /// reports it. Used to tell "installed but not in view" from "in view",
  /// which drives the Launch app vs Refresh button state.
  String? _currentApp;
  String? get currentApp => _currentApp;

  bool _pairingCodeRequired = false;
  bool get pairingCodeRequired => _pairingCodeRequired;

  String? _lastError;
  String? get lastError => _lastError;

  String _pairingStage = 'idle';
  String get pairingStage => _pairingStage;

  final StreamController<String> _pairingEvents = StreamController<String>.broadcast();

  /// Emits 'code_required', 'paired', 'stage:<name>', or 'failed:<reason>'.
  Stream<String> get pairingEvents => _pairingEvents.stream;

  // ---- server role (this device acting as the TV) -------------------------
  //
  // Separate from everything above, which is the CLIENT role (pairing against
  // a real TV). These back TvRemoteServerHost (ports 6467/6466) -- started by
  // the kiosk/display-mode device so a second loca_v6 instance can pair
  // against it directly. See mechanism_androidtvremote2_symmetric_20260914.md.

  bool _serverRunning = false;
  bool get serverRunning => _serverRunning;

  /// The PIN to show on-screen once a client begins pairing against us, null
  /// once pairing succeeds/fails/times out.
  String? _serverPin;
  String? get serverPin => _serverPin;

  bool _serverClientConnected = false;
  bool get serverClientConnected => _serverClientConnected;

  /// Where the hosted pairing/handshake has reached, for an on-screen trace
  /// that outlives the PIN. One of: 'idle', 'pin' (awaiting code entry),
  /// 'paired' (6467 done, waiting for the phone to open 6466), 'connected'
  /// (6466 handshake complete, keys will flow), 'failed' (bad/late code),
  /// 'dropped' (6466 was up then died). Lets a tester see WHICH step the loop
  /// dies on instead of the PIN silently vanishing.
  String _serverStage = 'idle';
  String get serverStage => _serverStage;

  /// Human detail for the current stage (failure reason, drop reason, client
  /// fingerprint). Shown under the stage label on the kiosk.
  String? _serverStageDetail;
  String? get serverStageDetail => _serverStageDetail;

  String? _serverLastError;
  String? get serverLastError => _serverLastError;

  /// Last key press received from a connected client, as 'KEYCODE:DIRECTION'.
  /// The kiosk acts on it (playback) or passes it to [systemNavKey].
  String? _serverLastKey;
  String? get serverLastKey => _serverLastKey;

  final StreamController<Map<String, String?>> _serverKeyEvents =
      StreamController<Map<String, String?>>.broadcast();

  /// Emits {'key': ..., 'direction': ...} for every inbound key press.
  Stream<Map<String, String?>> get serverKeyEvents => _serverKeyEvents.stream;

  void _ensureListening() {
    // Desktop builds have no event channel either: subscribing would raise
    // MissingPluginException asynchronously and park that text in [lastError].
    if (!remoteAvailable) return;
    _sub ??= _events.receiveBroadcastStream().listen(_onEvent, onError: (Object e) {
      _lastError = e.toString();
      notifyListeners();
    }, cancelOnError: false);
  }

  void _onEvent(dynamic raw) {
    if (raw is! Map) return;
    final event = Map<String, dynamic>.from(raw);
    switch (event['type'] as String?) {
      // 'wowzee' is accepted as well as 'discovered': the native side has
      // emitted both for kiosk peers at different times, and a tag the Dart
      // side does not recognise means the peer is dropped on the floor -- which
      // reads as "the TV app is installed but the phone never finds it".
      case 'discovered':
      case 'wowzee':
        final tv = DiscoveredTv(
          name: event['name'] as String? ?? '',
          host: event['host'] as String? ?? '',
          port: event['port'] as int? ?? 6466,
        );
        final svc = event['serviceType'] as String? ?? kAtvServiceType;
        final isKiosk = event['type'] == 'wowzee' || svc.contains('wowzee');
        final target = isKiosk ? _wowzeePeers : _discovered;
        if (!target.any((d) => d.host == tv.host)) {
          target.add(tv);
          notifyListeners();
        }
        break;

      case 'pairing_code_required':
        _pairingStage = 'pin_required';
        _pairingCodeRequired = true;
        _pairingEvents.add('code_required');
        notifyListeners();
        break;

      case 'paired':
        _pairingStage = 'paired';
        _remotePaired = true;
        _pairingCodeRequired = false;
        _pairingEvents.add('paired');
        notifyListeners();
        break;

      case 'pairing_failed':
        _pairingStage = 'failed';
        _remotePaired = false;
        _pairingCodeRequired = false;
        _lastError = event['message'] as String?;
        _pairingEvents.add('failed:${_lastError ?? 'unknown'}');
        notifyListeners();
        break;

      case 'pairing_stage':
        _pairingStage = event['stage'] as String? ?? 'unknown';
        _pairingEvents.add('stage:$_pairingStage');
        notifyListeners();
        break;

      case 'connected':
        _isConnected = true;
        _connectedHost = event['host'] as String?;
        _lastError = null;
        notifyListeners();
        break;

      case 'disconnected':
        _isConnected = false;
        _connectedHost = null;
        _currentApp = null;
        notifyListeners();
        break;

      case 'current_app':
        _currentApp = event['app'] as String?;
        notifyListeners();
        break;

      case 'error':
        _lastError = event['message'] as String?;
        notifyListeners();
        break;

      // ---- server role ----------------------------------------------------
      case 'server_pin_required':
        _serverPin = event['pin'] as String?;
        _serverStage = 'pin';
        _serverStageDetail = null;
        notifyListeners();
        break;

      case 'server_paired':
        // Pairing done; the remote (6466) connection comes up separately as
        // server_connected once the client opens it. Staying on 'paired'
        // (never advancing to 'connected') is the tell-tale that the phone's
        // 6466 reconnect is being rejected or never attempted.
        _serverPin = null;
        _serverStage = 'paired';
        _serverStageDetail = event['clientFingerprint'] as String?;
        notifyListeners();
        break;

      case 'server_pairing_failed':
        _serverPin = null;
        _serverStage = 'failed';
        _serverLastError = event['message'] as String?;
        _serverStageDetail = _serverLastError;
        notifyListeners();
        break;

      case 'server_connected':
        _serverClientConnected = true;
        _serverStage = 'connected';
        _serverStageDetail = event['clientFingerprint'] as String?;
        _serverLastError = null;
        notifyListeners();
        break;

      case 'server_disconnected':
        _serverClientConnected = false;
        // Only a 'drop' if we had actually reached a live session; otherwise
        // leave the prior stage (e.g. 'paired') visible as the real stall.
        if (_serverStage == 'connected') {
          _serverStage = 'dropped';
          _serverStageDetail = event['reason'] as String?;
        }
        notifyListeners();
        break;

      case 'server_key_received':
        final key = event['key'] as String?;
        final direction = event['direction'] as String?;
        _serverLastKey = '$key:$direction';
        _serverKeyEvents.add({'key': key, 'direction': direction});
        notifyListeners();
        break;

      case 'server_app_link_requested':
        // Not acted on yet -- surfaced via lastError-style visibility so a
        // tester can confirm the message actually arrives.
        _serverLastError = 'App link requested: ${event['appLink']}';
        notifyListeners();
        break;

      case 'server_error':
        _serverLastError = event['message'] as String?;
        notifyListeners();
        break;
    }
  }

  /// Kiosk side: a system-navigation key when the kiosk is backgrounded.
  /// Goes through the accessibility service (Home/Back/Recents, user-enabled,
  /// no ADB). Returns the route taken ('accessibility'), 'no_a11y' when the
  /// service is off, 'unsupported' for keys accessibility can't do, or null if
  /// the plugin is absent. The old adbd fallback was removed (Play Protect).
  Future<String?> systemNavKey(String keyName, {bool longPress = false}) async {
    try {
      return await _invoke<String>('systemKey', {'key': keyName, 'longPress': longPress});
    } on TvRemoteUnavailableException {
      return null;
    }
  }

  /// Whether our accessibility service is enabled (system-nav available
  /// without ADB).
  Future<bool> accessibilityEnabled() async {
    try {
      return (await _invoke<bool>('accessibilityEnabled')) ?? false;
    } on TvRemoteUnavailableException {
      return false;
    }
  }

  /// Opens the system screen where the Wowzee accessibility service is toggled
  /// and reports which screen actually opened, so the kiosk UI can show the
  /// manual navigation path when the firmware can't land on the Accessibility
  /// list directly (common on cheap SMART_TV boxes like the VITRON):
  ///   'accessibility'  — landed on the Accessibility list (nothing more to do)
  ///   'settings' / 'settings_home' — landed on top-level Settings
  ///   'none' — firmware opened nothing (also returned when the plugin is
  ///            unavailable, e.g. a desktop build)
  Future<String> openAccessibilitySettings() async {
    try {
      return (await _invoke<String>('openAccessibilitySettings')) ?? 'none';
    } on TvRemoteUnavailableException {
      return 'none';
    } on PlatformException {
      return 'none';
    }
  }

  /// Starts hosting the TV side of the protocol on this device (6467 + 6466).
  /// Call when entering kiosk/display mode. Guarded like the other optional
  /// actions: returns false (not an exception) when the native plugin is
  /// absent, e.g. on desktop builds.
  Future<bool> startServer() async {
    _ensureListening();
    final ok = await _tryInvoke('startServer');
    if (ok) {
      _serverRunning = true;
      notifyListeners();
    }
    return ok;
  }

  Future<void> stopServer() async {
    await _tryInvoke('stopServer');
    _serverRunning = false;
    _serverPin = null;
    _serverClientConnected = false;
    _serverStage = 'idle';
    _serverStageDetail = null;
    notifyListeners();
  }

  Future<void> startDiscovery({String? serviceType}) async {
    notifyListeners();
    final type = serviceType ?? kAtvServiceType;
    if (type.contains('wowzee')) {
      _wowzeePeers.clear();
    } else {
      _discovered.clear();
    }
    if (!remoteAvailable) {
      // Desktop: no NsdManager browse exists. TvProbeService covers it by
      // sweeping open 6466/6467 (and 8440, which identifies our own kiosk) and
      // feeding hosts through [ingestDiscovered]/[ingestWowzeePeer], so the
      // scan sheet lists them exactly as a successful mDNS browse would.
      debugPrint('TvRemoteService.startDiscovery: no native browse on this platform — the probe supplies the list');
      return;
    }
    _ensureListening();
    await _tryInvoke('startDiscovery', {'serviceType': type});
  }

  /// Browse for kiosks running our own app.
  Future<void> startWowzeeDiscovery() =>
      startDiscovery(serviceType: kWowzeeServiceType);

  /// Adds a TV found outside NsdManager (TCP sweep + TLS CN, unicast mDNS,
  /// or By-IP). Same list the scan sheet renders, so Linux and a phone with
  /// broken multicast show "Google TV Streamer" the way a healthy Android
  /// browse does. Duplicate hosts are merged; a better name replaces a raw IP.
  void ingestDiscovered({
    required String host,
    required String name,
    int port = 6466,
  }) {
    if (host.isEmpty) return;
    final trimmedHost = host.trim();
    final label = name.trim().isEmpty ? trimmedHost : name.trim();
    final existing = _discovered.indexWhere((d) => d.host == trimmedHost);
    if (existing >= 0) {
      final cur = _discovered[existing];
      final weak = cur.name.isEmpty ||
          cur.name == cur.host ||
          cur.name.startsWith('Android TV');
      if (weak && label != cur.name) {
        _discovered[existing] = DiscoveredTv(
          name: label,
          host: trimmedHost,
          port: port,
        );
        notifyListeners();
      }
      return;
    }
    _discovered.add(DiscoveredTv(name: label, host: trimmedHost, port: port));
    notifyListeners();
  }

  /// Whether [host] is already a confirmed Wowzee kiosk (mDNS `_wowzee._tcp`
  /// or a verified `/api/status` DISPLAY BOT reply). The scan sheet checks
  /// this first so a TV that answers as *both* an ATV remote endpoint and a
  /// kiosk takes the stream-first path even though it sits in [discovered].
  bool isKnownKiosk(String host) {
    final h = host.trim();
    if (h.isEmpty) return false;
    return _wowzeePeers.any((d) => d.host == h);
  }

  /// Adds a kiosk found outside NsdManager — on desktop the probe identifies it
  /// from its own `/api/status` reply on 8440 (bot_mode DISPLAY BOT).
  ///
  /// Registering it here is what makes the scan sheet's "+ no pairing needed"
  /// path work on Linux: [wowzeeHost] becomes non-null, TvStage flips to
  /// "Launch app", and page3 adopts the address as the streaming display
  /// target — none of which requires the ATV remote plugin.
  void ingestWowzeePeer({
    required String host,
    required String name,
    int port = 8440,
  }) {
    if (host.isEmpty) return;
    final trimmedHost = host.trim();
    final label = name.trim().isEmpty ? 'Wowzee Display' : name.trim();
    final existing = _wowzeePeers.indexWhere((d) => d.host == trimmedHost);
    if (existing >= 0) {
      if (label != _wowzeePeers[existing].name) {
        _wowzeePeers[existing] =
            DiscoveredTv(name: label, host: trimmedHost, port: port);
        notifyListeners();
      }
      return;
    }
    _wowzeePeers.add(DiscoveredTv(name: label, host: trimmedHost, port: port));
    notifyListeners();
  }

  /// Announce this device as a Wowzee kiosk. Called by the TV in display mode.
  Future<void> advertiseAsDisplay({int port = 8440, String name = 'Wowzee Display'}) async {
    _ensureListening();
    await _invoke<bool>('advertise', {'port': port, 'name': name});
  }

  Future<void> stopAdvertising() => _tryInvoke('stopAdvertising');

  /// Stops only the Android TV Remote browse.
  ///
  /// The kiosk browse is a separate native instance and is deliberately left
  /// running: the scan sheet starts and stops this browse every time it opens,
  /// and tearing the kiosk browse down with it is what left an installed-APK
  /// pair with no display target right after the install scan.
  Future<void> stopDiscovery() => _tryInvoke('stopDiscovery');

  /// Stops the `_wowzee._tcp.` kiosk browse started by [startWowzeeDiscovery].
  Future<void> stopWowzeeDiscovery() => _tryInvoke('stopWowzeeDiscovery');

  /// Starts a `6467` pairing session against [host].
  ///
  /// Throws [TvRemoteUnavailableException] — never a raw
  /// `MissingPluginException` — on a build without the native plugin, which is
  /// the failure the scan sheet used to print on Linux.
  Future<void> startPairing(String host) async {
    _remotePaired = false;
    _pairingStage = 'starting';
    _lastError = null;
    notifyListeners();
    if (!remoteAvailable) {
      _pairingStage = 'unavailable';
      _lastError = unavailableReason;
      notifyListeners();
      throw const TvRemoteUnavailableException();
    }
    _ensureListening();
    await _invoke<bool>('startPairing', {'host': host});
  }

  Future<void> submitPairingCode(String code) =>
      _invoke<void>('submitPairingCode', {'code': code});

  /// Aborts a pairing session started by [startPairing] (user cancelled the
  /// PIN dialog, a deadline fired, or the sheet closed). Safe to call when
  /// idle — the native side treats it as a no-op, and the desktop build has no
  /// session to unwind at all.
  Future<void> cancelPairing() => _tryInvoke('stopPairing');

  Future<void> connect(String host) async {
    _ensureListening();
    await _invoke<bool>('connect', {'host': host});
  }

  /// Teardown, so it never throws: on a build with no plugin there is simply no
  /// connection to drop.
  Future<void> disconnect() => _tryInvoke('disconnect');

  Future<void> sendKey(TvKey key, {bool longPress = false}) => _invoke<void>(
        'sendKey',
        {'keyCode': key.code, 'longPress': longPress},
      );

  /// Opens a URL in the TV's browser. This is the "Install app" step: pass
  /// http://<phone-lan-ip>:<port>/share so the TV can download the APK.
  ///
  /// Deliberately refuses anything that looks like a torrent stream URL.
  /// Streaming must go exclusively through DisplayStreamingService, which
  /// only ever targets a confirmed Wowzee kiosk (mDNS `_wowzee._tcp` or a
  /// completed /share-session handshake) and speaks the kiosk's own
  /// session/play/status/control protocol -- not the generic ATV Remote
  /// browser-launch channel, which hands the URL to whatever app the TV's
  /// default handler picks and gives us no confirmation of who received it.
  Future<void> openUrl(String url) {
    _assertNotStreamUrl(url, caller: 'openUrl');
    return _invoke<void>('launchApp', {'appLink': url});
  }

  /// Foregrounds an app on the TV. This is the "Launch app" step.
  ///
  /// [appId] is a package id, which is NOT what the far end wants: the
  /// app_link field of RemoteAppLinkLaunchRequest is resolved by the TV as a
  /// URI, through a VIEW intent. A bare package id is not a URI, resolves to
  /// no activity, and the request is dropped without an error -- the launch
  /// appears to be sent and nothing happens, which is exactly the symptom on
  /// the Google TV Streamer where DIAL is also unavailable.
  ///
  /// So we send the deep link first (the manifest claims wowzee://kiosk), and
  /// only fall back to the package id for a TV whose remote service does
  /// accept one. Both are best-effort: this channel reports no delivery
  /// result, so the caller confirms by probing the kiosk, never by this
  /// future completing.
  Future<void> launchApp(String appId, {String? deepLink = kioskDeepLink}) async {
    _assertNotStreamUrl(appId, caller: 'launchApp');
    if (deepLink != null && deepLink.isNotEmpty) {
      try {
        await _invoke<void>('launchApp', {'appLink': deepLink});
      } catch (e) {
        debugPrint('[tv] deep-link launch failed ($deepLink): $e');
      }
    }
    await _invoke<void>('launchApp', {'appLink': appId});
  }

  /// Must match the `wowzee://kiosk` intent-filter in AndroidManifest.xml.
  static const String kioskDeepLink = 'wowzee://kiosk';

  /// Guards the invariant that torrent playback is only ever delivered via
  /// DisplayStreamingService's own session protocol -- never by pointing the
  /// generic ATV Remote launch/browser channel straight at a stream. Catches
  /// a future call site that accidentally wires a stream_url into openUrl()
  /// or launchApp() instead of DisplayStreamingService.play().
  void _assertNotStreamUrl(String value, {required String caller}) {
    assert(
      !value.contains('/api/v1/torrents/'),
      'TvRemoteService.$caller() must never be called with a torrent stream '
      'URL ($value) -- route playback through DisplayStreamingService.play() '
      'instead, which is the only channel that targets a confirmed Wowzee '
      'kiosk rather than whatever app the TV\'s browser hands the link to.',
    );
  }

  /// Test seam: forget the cached channel verdict and the lists, so a test can
  /// start from a clean platform-capability probe and a clean scan result.
  ///
  /// Needed because this service is a process-wide singleton: one test that
  /// observes an absent plugin would otherwise leave [remoteAvailable] false
  /// for every test after it.
  @visibleForTesting
  void resetPlatformStateForTest() {
    _sub?.cancel();
    _sub = null;
    _channelReady = null;
    _discovered.clear();
    _wowzeePeers.clear();
    _isConnected = false;
    _connectedHost = null;
    _currentApp = null;
    _remotePaired = false;
    _pairingCodeRequired = false;
    _pairingStage = 'idle';
    _lastError = null;
  }

  @override
  void dispose() {
    _sub?.cancel();
    _pairingEvents.close();
    super.dispose();
  }
}

class DiscoveredTv {
  const DiscoveredTv({required this.name, required this.host, required this.port});

  final String name;
  final String host;
  final int port;
}

/// Subset of RemoteKeyCode used by the trackpad surface.
enum TvKey {
  home(3),
  back(4),
  dpadUp(19),
  dpadDown(20),
  dpadLeft(21),
  dpadRight(22),
  dpadCenter(23),
  volumeUp(24),
  volumeDown(25),
  power(26),
  mute(164),
  mediaPlayPause(85),
  mediaStop(86);

  const TvKey(this.code);
  final int code;
}
