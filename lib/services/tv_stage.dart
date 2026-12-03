import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';

import 'package:shared_preferences/shared_preferences.dart';

import '../config/app_config.dart';
import 'display_streaming_service.dart';
import 'tv_remote_service.dart';
import 'app_notices.dart';

/// Single source of truth for the TV flow's six stages.
///
///   0 Scan     no TV found yet (probe :8440 / :6466-:6467 / mDNS)
///   1 Pair     found, remote not settled (TLS :6467 + TV PIN)
///   2 Connect  no remote channel AND no display target yet
///   3 Install  target known, Wowzee not known on the TV (openUrl :8440/share)
///   4 Launch   app known on the TV, no display session yet (app-link)
///   5 Stream   display session up — the payoff stage
///
/// Both the Streaming hero card's scan/pair flow and the streaming-page button
/// ([label]/[act]) read this, so the button morph and the sheet stage can
/// never disagree about where the flow is.
///
/// Note on the Install/Launch distinction: "connected but app absent" and
/// "connected but app closed" are indistinguishable over the wire, so we go on
/// evidence — once the TV reports Wowzee in its foreground we know it is
/// installed. Until then we offer Install.
class TvStage extends ChangeNotifier {
  TvStage._() {
    TvRemoteService.instance.addListener(_onRemoteChanged);
    DisplayStreamingService.instance.addListener(_onDisplayChanged);
  }

  static final TvStage instance = TvStage._();

  /// Matches loosely: TVs report foreground app ids in formats we have not
  /// fully catalogued yet, so this is deliberately not an equality check.
  static const String appPackageHint = 'loca_v6';

  bool _appSeenOnTv = false;
  bool get appSeenOnTv => _appSeenOnTv;

  /// After Install is offered (openUrl success or fail), or user marks
  /// "already installed", so we do not stay stuck on Install when the kiosk
  /// is only in the background.
  bool _installAttempted = false;
  bool _persistedAppKnown = false;
  static const _prefsAppKnownKey = 'tv_stage_wowzee_app_known';

  bool get installAttempted => _installAttempted;

  /// User overrode the stream lock while remote is connected and the kiosk is
  /// on screen. Only meaningful on the surface-pad process button path.
  bool _padUnlocked = false;
  bool get padUnlocked => _padUnlocked;

  /// Kiosk package is the TV foreground app (remote must be reporting currentApp).
  bool get kioskInForeground {
    final app = TvRemoteService.instance.currentApp;
    return app != null && app.contains(appPackageHint);
  }

  /// Whether the surface pad owns the Streaming page (pins it, blocks the
  /// swipe back to wallet).
  ///
  /// A live display session NO LONGER locks here. Play-on-display is driven by
  /// the per-title transport morph (Pause on display / seek / Stop), which is
  /// independent of this lock and already works for both phone-local and
  /// display playback. Pinning the user to the pad on top of that just
  /// defeated the working controller, so only an active remote-navigation
  /// link (the one case the pad is actually for) owns the page now.
  /// The one condition behind the lock, the Lock/Unlock copy, and the tap that
  /// toggles it. These three MUST agree: the lock pins the page, and the only
  /// thing that clears it is the morph button reading "Unlock". When they
  /// disagreed, pairing a remote with no kiosk in front pinned the page with
  /// no reachable release and force-stop was the only way out.
  ///
  /// Read it anywhere the UI needs to know the pad owns Streaming, rather than
  /// re-deriving the condition and drifting again.
  bool get padOwnsStream {
    final tv = TvRemoteService.instance;
    if (DisplayStreamingService.instance.hasSession) return true;
    return tv.isConnected && kioskInForeground;
  }

  /// Whether the surface pad currently pins the Streaming page (blocks the
  /// swipe back to wallet), i.e. it owns the page and has not been released.
  bool get remotePadLocksStream => !_padUnlocked && padOwnsStream;

  /// "Remote mode is on" -- a paired remote link, or a live display session.
  ///
  /// Deliberately WIDER than [padOwnsStream]. The lock may only engage where
  /// it owns something, but the lock CONTROL has to be on screen the whole
  /// time remote mode is on, otherwise it is undiscoverable: gating the
  /// button on padOwnsStream meant that with the kiosk not running there was
  /// no kiosk in foreground, no session, and so no button at all. Showing the
  /// control more widely than the lock engages is safe; the reverse is what
  /// trapped the page.
  bool get remoteModeActive =>
      TvRemoteService.instance.isConnected ||
      DisplayStreamingService.instance.hasSession;

  void togglePadLock() {
    final tv = TvRemoteService.instance;
    final sessionLive = DisplayStreamingService.instance.hasSession;
    // Allow lock/unlock whenever there is something to own (remote or session).
    if (!tv.isConnected && !sessionLive && !_padUnlocked) return;
    _padUnlocked = !_padUnlocked;
    notifyListeners();
  }

  void forcePadLock() {
    if (!_padUnlocked) return;
    _padUnlocked = false;
    notifyListeners();
  }

  /// After Stop / failed play: release navigation without requiring a second Unlock.
  void unlockPad() {
    if (_padUnlocked) return;
    _padUnlocked = true;
    notifyListeners();
  }

  void _onRemoteChanged() {
    final tv = TvRemoteService.instance;
    final current = tv.currentApp;
    if (current != null && current.contains(appPackageHint)) {
      _appSeenOnTv = true;
      // Persist so next session Launch works while kiosk is backgrounded.
      if (!_persistedAppKnown) {
        _persistedAppKnown = true;
        SharedPreferences.getInstance().then((prefs) {
          prefs.setBool(_prefsAppKnownKey, true);
        }).catchError((_) {});
      }
    }
    // Drop unlock when the remote channel dies.
    if (!tv.isConnected && _padUnlocked) {
      _padUnlocked = false;
    }
    notifyListeners();
  }

  void _onDisplayChanged() => notifyListeners();

  /// Test seam: forget the "Wowzee was seen in the TV foreground" evidence.
  ///
  /// This is a process-wide singleton, so without it one test that pushes a
  /// `current_app` event would leave Install permanently settled for every
  /// test after it.
  @visibleForTesting
  void resetForTest() {
    _appSeenOnTv = false;
    _installAttempted = false;
    _persistedAppKnown = false;
    _padUnlocked = false;
    notifyListeners();
  }

  /// A TV on the wire at all: a discovered remote peer or a reachable kiosk.
  /// Stage 0 (Scan) is "nothing found yet".
  bool get found =>
      TvRemoteService.instance.discovered.isNotEmpty ||
      TvRemoteService.instance.kioskDiscovered ||
      DisplayStreamingService.instance.displayHost != null;

  /// Pairing is settled when the remote is paired/connected, or when this
  /// build has no remote plugin at all (desktop): pairing is then not
  /// "pending", it is simply not part of how this build streams.
  bool get pairSettled {
    final tv = TvRemoteService.instance;
    if (tv.remotePaired || tv.isConnected) return true;
    return !tv.remoteAvailable;
  }

  /// A display target is known: the streaming page adopted one, or a kiosk
  /// advertised itself. Stages 3-5 all branch off this.
  bool get displayKnown =>
      DisplayStreamingService.instance.displayHost != null ||
      TvRemoteService.instance.wowzeeHost != null;

  /// Wowzee is known on the TV: kiosk mDNS, foreground package evidence,
  /// selected display host, install already attempted, or persisted mark.
  /// Pairing alone is not enough for first-time sideload, but after Install
  /// is tried (or the user confirms) we advance to Launch so a background
  /// kiosk can be brought forward without re-opening /share.
  bool get appKnownOnTv =>
      TvRemoteService.instance.wowzeeHost != null ||
      _appSeenOnTv ||
      _installAttempted ||
      _persistedAppKnown ||
      DisplayStreamingService.instance.displayHost != null;

  /// Load persisted "Wowzee was on this TV" from a prior session.
  Future<void> restorePersistedAppKnown() async {
    try {
      final prefs = await SharedPreferences.getInstance();
      final v = prefs.getBool(_prefsAppKnownKey) ?? false;
      if (v != _persistedAppKnown) {
        _persistedAppKnown = v;
        notifyListeners();
      }
    } catch (_) {}
  }

  /// User or flow confirmed the kiosk package is on the TV (sideload done or
  /// seen in background). Enables Launch without another Install attempt.
  Future<void> markAppInstalledOnTv({bool persist = true}) async {
    _installAttempted = true;
    _appSeenOnTv = true;
    if (persist) {
      _persistedAppKnown = true;
      try {
        final prefs = await SharedPreferences.getInstance();
        await prefs.setBool(_prefsAppKnownKey, true);
      } catch (_) {}
    }
    notifyListeners();
  }

  void markInstallAttempted() {
    if (_installAttempted) return;
    _installAttempted = true;
    notifyListeners();
  }

  /// Package id for ATV Remote launchApp (must match applicationId).
  static const String kioskPackageId = 'com.example.loca_v6';

  /// The stage the flow is actually on: the first one whose gate is not met.
  /// Pairing UI (busy / awaiting PIN) holds the flow on Pair regardless of
  /// discovery, exactly as the sheet used to.
  int stageIndex({bool awaitingCode = false, bool busy = false}) {
    if (awaitingCode || busy) return 1; // Pair
    if (!found) return 0; // Scan
    if (!pairSettled) return 1; // Pair
    final tv = TvRemoteService.instance;
    final display = DisplayStreamingService.instance;
    if (tv.remoteAvailable &&
        !tv.isConnected &&
        !tv.kioskDiscovered &&
        display.displayHost == null) {
      return 2; // Connect
    }
    if (!appKnownOnTv) return 3; // Install app
    if (!display.hasSession) return 4; // Launch app
    return 5; // Stream
  }

  /// Button copy for the streaming page. Stages 0-2 (Scan/Pair/Connect) all
  /// read "Scan" because that is the one action they all lead to; Install and
  /// Launch are the two actions the person can actually take on the TV; stage 5
  /// keeps "Launch app" because re-foregrounding is still the useful thing to
  /// do once a session is up.
  /// Surface-pad process button copy (not the purchase-row Play on display).
  ///
  /// Remote connected + kiosk on screen → Lock / Unlock only.
  /// Remote connected + kiosk in background → Launch app (bring to front).
  /// Otherwise Scan / Install / Launch by stage.
  String get label {
    final tv = TvRemoteService.instance;
    // Lock/Unlock whenever the pad owns Streaming (remote kiosk or live session).
    if (padOwnsStream) {
      return _padUnlocked ? 'Lock' : 'Unlock';
    }
    if (tv.isConnected) {
      // Installed (or once seen) but not foreground — launch from background.
      if (appKnownOnTv || _appSeenOnTv) {
        return 'Launch app';
      }
    }
    switch (stageIndex()) {
      case 3:
        return 'Install app';
      case 4:
      case 5:
        return 'Launch app';
      default:
        return 'Scan';
    }
  }

  bool get isConnected => TvRemoteService.instance.isConnected;

  /// Runs whichever action the current stage implies. Stages 0-2 open the
  /// sheet (Scan/Pair/Connect have no direct action); 3 fires the TV browser
  /// at this phone's share page; 4 foregrounds the app; 5 re-affirms the
  /// launch (streaming itself starts from the title row, not the button).
  Future<void> act(BuildContext context) async {
    final tv = TvRemoteService.instance;
    final stage = stageIndex();

    if (stage <= 2) {
      _pointToCardPairing();
      return;
    }

    // Remote kiosk or live display session: surface-pad is Lock ↔ Unlock only.
    if (padOwnsStream) {
      togglePadLock();
      return;
    }

    if (stage == 4 || stage == 5 || (tv.isConnected && appKnownOnTv)) {
      // Bring installed kiosk from background (or re-affirm launch).
      if (tv.isConnected) {
        if (context.mounted) {
          ScaffoldMessenger.of(context).clearSnackBars();
          ScaffoldMessenger.of(context).showSnackBar(
            const SnackBar(
              content: Text('Launching Wowzee on the TV…'),
              duration: Duration(seconds: 2),
            ),
          );
        }
        try {
          await tv.launchApp(kioskPackageId);
          forcePadLock();
          if (context.mounted) {
            ScaffoldMessenger.of(context).showSnackBar(
              const SnackBar(
                content: Text('Launch sent — check the TV'),
                duration: Duration(seconds: 3),
                backgroundColor: Color(0xFF2E7D32),
              ),
            );
          }
        } catch (e) {
          // Dead remote channel (PlatformException SEND): one reconnect+retry,
          // then a clear error instead of a silent pad.
          debugPrint('[TvStage] launchApp failed: $e — retry once');
          try {
            await Future<void>.delayed(const Duration(milliseconds: 400));
            await tv.launchApp(kioskPackageId);
            forcePadLock();
            if (context.mounted) {
              ScaffoldMessenger.of(context).showSnackBar(
                const SnackBar(
                  content: Text('Launch sent after retry — check the TV'),
                  duration: Duration(seconds: 3),
                  backgroundColor: Color(0xFF2E7D32),
                ),
              );
            }
          } catch (e2) {
            if (!context.mounted) return;
            ScaffoldMessenger.of(context).clearSnackBars();
            ScaffoldMessenger.of(context).showSnackBar(
              SnackBar(
                content: Text(
                  'Could not launch kiosk (remote link dropped). '
                  'Open Wowzee on the TV, or tap Pair again.\n$e2',
                ),
                duration: const Duration(seconds: 6),
                backgroundColor: const Color(0xFFB71C1C),
              ),
            );
          }
        }
        return;
      }
      if (tv.wowzeeHost != null) {
        if (!context.mounted) return;
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(
            content: Text(
              tv.remoteAvailable
                  ? 'Wowzee is running on the TV — pair the remote to bring it '
                      'forward. Streaming needs no pairing.'
                  : 'Wowzee is running on the TV — streaming needs no pairing on '
                      'this build. Opening the scan sheet to pick a display.',
            ),
          ),
        );
      }
      _pointToCardPairing();
      return;
    }

    // Install stage: remote opens phone /share for sideload; then advance to
    // Launch so a background kiosk is not stuck behind a failed browser open.
    if (!tv.remoteAvailable) {
      if (!context.mounted) return;
      _pointToCardPairing();
      return;
    }
    final ip = await localIpAddress();
    if (ip == null) {
      if (!context.mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(
          content: const Text(
            'Install needs this phone\'s Wi-Fi address (same network as the TV).',
          ),
          action: SnackBarAction(
            label: 'Already installed',
            onPressed: () {
              markAppInstalledOnTv();
            },
          ),
        ),
      );
      markInstallAttempted();
      return;
    }
    final url = 'http://$ip:8440/share';
    try {
      await tv.openUrl(url);
      markInstallAttempted();
      if (!context.mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(
          content: Text(
            'Opened $url on the TV — download/install Wowzee, then Launch app. '
            'Phone and TV must share Wi-Fi; share server is :8440.',
          ),
          duration: const Duration(seconds: 8),
          action: SnackBarAction(
            label: 'Already installed',
            onPressed: () async {
              await markAppInstalledOnTv();
              try {
                await tv.launchApp(kioskPackageId);
              } catch (_) {}
            },
          ),
        ),
      );
    } catch (e) {
      markInstallAttempted();
      if (!context.mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(
          content: Text(
            'Install failed — TV did not open $url ($e). '
            'Same Wi-Fi? Is :8440/share up on the phone? '
            'If Wowzee is already on the TV, tap Already installed.',
          ),
          duration: const Duration(seconds: 10),
          action: SnackBarAction(
            label: 'Already installed',
            onPressed: () async {
              await markAppInstalledOnTv();
              try {
                await tv.launchApp(kioskPackageId);
                forcePadLock();
              } catch (_) {}
            },
          ),
        ),
      );
    }
  }

  /// The black scan sheet is gone: scanning and pairing run on the
  /// Streaming page's hero card (Scan -> Display -> Pair -> code on the card).
  void _pointToCardPairing() {
    AppNotices.show('On Streaming, tap Scan, then Display, to find and pair the TV.');
  }

  static Future<String?> localIpAddress() async {
    try {
      for (final ni in await NetworkInterface.list(
        type: InternetAddressType.IPv4,
        includeLoopback: false,
      )) {
        for (final a in ni.addresses) {
          if (!a.isLoopback) return a.address;
        }
      }
    } catch (e) {
      debugPrint('TvStage: could not resolve local IP: $e');
    }
    return null;
  }

  /// Base URL currently in use, handy for debug surfaces.
  static String get backendUrl => AppConfig.baseUrl;
}
