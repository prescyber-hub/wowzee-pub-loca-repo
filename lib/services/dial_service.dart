import 'dart:async';
import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:http/http.dart' as http;

/// Minimal DIAL (DIscovery And Launch) client -- the standard Google/Netflix
/// protocol for *launching a named app* on a TV box over the LAN.
///
/// Why this exists: the Vitron box this product ships against is a Cast/DIAL
/// device (8008 DIAL / 8009 Cast) with NO Android TV Remote v2 *system*
/// service and NO ADB, so the phone cannot D-pad-navigate its launcher. What
/// it CAN do by a standard, permissionless route is ask the box to *open an
/// app* (YouTube, Netflix, ...). That is the "select apps when the kiosk is in
/// the background" tier -- DIAL covers the launch half cleanly, with no Play
/// Protect surface (plain HTTP, no injection, no ADB).
///
/// Scope: discover the box's DIAL REST base, query whether a named app is
/// installed/running, and launch/stop it. DIAL cannot *enumerate* apps (the
/// protocol has no list endpoint), so the UI offers a fixed set of well-known
/// names and greys out the ones the box reports as unavailable.
///
/// Intentionally dependency-free beyond http + dart:io so it drops in without
/// touching the pubspec. Everything is timeout-bounded; a box that doesn't
/// speak DIAL just yields nulls/false, never hangs.
class DialService {
  DialService._();
  static final DialService instance = DialService._();

  static const _ssdpAddress = '239.255.255.250';
  static const _ssdpPort = 1900;
  static const _dialTarget = 'urn:dial-multiscreen-org:service:dial:1';

  /// Well-known DIAL application names. Launch is by exact name; these are the
  /// canonical DIAL ids the big apps register under.
  static const List<({String name, String label})> knownApps = [
    (name: 'YouTube', label: 'YouTube'),
    (name: 'Netflix', label: 'Netflix'),
    (name: 'PrimeVideo', label: 'Prime Video'),
    (name: 'YouTubeTV', label: 'YouTube TV'),
    (name: 'Spotify', label: 'Spotify'),
  ];

  /// Cached REST base (e.g. http://192.168.0.115:8008/apps/) once found.
  String? _appBase;
  String? get appBase => _appBase;

  /// Find the box's DIAL REST base.
  ///
  /// Tries SSDP first (works without knowing the IP), then falls back to the
  /// Cast receiver's conventional base on [knownHost] when SSDP is dropped by
  /// the router (common) but we already know the box address from probing.
  Future<String?> discoverAppBase({String? knownHost, Duration timeout = const Duration(seconds: 3)}) async {
    final viaSsdp = await _discoverViaSsdp(timeout);
    if (viaSsdp != null) {
      _appBase = viaSsdp;
      return viaSsdp;
    }
    if (knownHost != null && knownHost.isNotEmpty) {
      // Cast/DIAL boxes expose the DIAL REST service on 8008. Confirm by
      // reading the Application-URL header off the device root rather than
      // assuming the path.
      final base = await _appBaseFor('http://$knownHost:8008/dd.xml') ??
          'http://$knownHost:8008/apps/';
      _appBase = base;
      return base;
    }
    return null;
  }

  Future<String?> _discoverViaSsdp(Duration timeout) async {
    RawDatagramSocket? sock;
    try {
      sock = await RawDatagramSocket.bind(InternetAddress.anyIPv4, 0);
      sock.broadcastEnabled = true;
      final msg = 'M-SEARCH * HTTP/1.1\r\n'
          'HOST: $_ssdpAddress:$_ssdpPort\r\n'
          'MAN: "ssdp:discover"\r\n'
          'MX: 2\r\n'
          'ST: $_dialTarget\r\n\r\n';
      final completer = Completer<String?>();
      final sub = sock.listen((event) {
        if (event != RawSocketEvent.read) return;
        final dg = sock!.receive();
        if (dg == null) return;
        final text = String.fromCharCodes(dg.data);
        final location = _headerValue(text, 'location');
        if (location != null && !completer.isCompleted) {
          _appBaseFor(location).then((base) {
            if (!completer.isCompleted) completer.complete(base);
          });
        }
      });
      sock.send(msg.codeUnits, InternetAddress(_ssdpAddress), _ssdpPort);
      final result = await completer.future.timeout(timeout, onTimeout: () => null);
      await sub.cancel();
      return result;
    } catch (e) {
      debugPrint('[DIAL] SSDP discovery failed: $e');
      return null;
    } finally {
      sock?.close();
    }
  }

  /// GET the device-description URL and read the DIAL REST base from the
  /// Application-URL response header (per the DIAL spec).
  Future<String?> _appBaseFor(String descriptionUrl) async {
    try {
      final resp = await http
          .get(Uri.parse(descriptionUrl))
          .timeout(const Duration(seconds: 3));
      final appUrl = resp.headers['application-url'];
      if (appUrl != null && appUrl.isNotEmpty) {
        return appUrl.endsWith('/') ? appUrl : '$appUrl/';
      }
    } catch (e) {
      debugPrint('[DIAL] could not read Application-URL from $descriptionUrl: $e');
    }
    return null;
  }


  /// Launch [appName] on the box. Returns true on a DIAL success (201/200).
  Future<bool> launch(String appName, {String? knownHost, String? payload}) async {
    final base = _appBase ?? await discoverAppBase(knownHost: knownHost);
    if (base == null) {
      debugPrint('[DIAL] no DIAL base — cannot launch $appName');
      return false;
    }
    try {
      final resp = await http
          .post(
            Uri.parse('$base$appName'),
            headers: {'Content-Type': 'text/plain; charset=utf-8'},
            body: payload ?? '',
          )
          .timeout(const Duration(seconds: 5));
      final ok = resp.statusCode == 201 || resp.statusCode == 200;
      debugPrint('[DIAL] launch $appName -> ${resp.statusCode} (${ok ? 'ok' : 'rejected'})');
      return ok;
    } catch (e) {
      debugPrint('[DIAL] launch $appName failed: $e');
      return false;
    }
  }

  /// Stop a running DIAL app (best-effort; needs the instance URL the launch
  /// returned via Location, which not all boxes supply -- so this is a
  /// convenience that silently no-ops when unsupported).
  Future<bool> stop(String appName, {String? knownHost}) async {
    final base = _appBase ?? await discoverAppBase(knownHost: knownHost);
    if (base == null) return false;
    try {
      final resp = await http
          .delete(Uri.parse('$base$appName/run'))
          .timeout(const Duration(seconds: 4));
      return resp.statusCode == 200 || resp.statusCode == 204;
    } catch (_) {
      return false;
    }
  }

  static String? _headerValue(String raw, String name) {
    for (final line in raw.split('\r\n')) {
      final idx = line.indexOf(':');
      if (idx <= 0) continue;
      if (line.substring(0, idx).trim().toLowerCase() == name.toLowerCase()) {
        return line.substring(idx + 1).trim();
      }
    }
    return null;
  }
}
