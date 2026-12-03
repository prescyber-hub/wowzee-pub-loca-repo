import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:flutter/foundation.dart';

import 'tv_remote_service.dart';

/// Severity of a probe log line, used only to colour it.
enum ProbeLevel { info, good, warn, bad, header }

class ProbeLine {
  ProbeLine(this.text, [this.level = ProbeLevel.info]);
  final String text;
  final ProbeLevel level;
}

/// Live network diagnostics for the TV scan screen.
///
/// TEMPORARY DIAGNOSTIC. Flip [enabled] to false (or delete this file and the
/// log branch in the old scan sheet) once we know what the TVs actually speak.
///
/// Why this lives in the app rather than a Termux script: unrooted Termux cannot
/// hold Android's MulticastLock, so inbound multicast is dropped by the Wi-Fi
/// chipset and passive mDNS browsing is unreliable there. Our Kotlin plugin uses
/// NsdManager, which takes that lock for us -- so multicast discovery from
/// inside the app is strictly better than anything Termux can see. Everything
/// else here (TCP connects, unicast mDNS, SSDP) needs no lock: SSDP replies and
/// unicast mDNS answers both arrive as ordinary unicast UDP.
///
/// Runs entirely on the LAN. No internet required, which is the case we care
/// about -- Cast fails offline because Cast receiver apps are cloud-hosted, not
/// because discovery is broken.
class TvProbeService {
  TvProbeService._();
  static final TvProbeService instance = TvProbeService._();

  /// Master switch for the diagnostic screen. Mutable so widget tests can skip
  /// the LAN sweep (a /24 sweep is seconds of real network I/O).
  static bool enabled = true;

  static const Duration _connectTimeout = Duration(milliseconds: 350);
  static const int _concurrency = 64;

  /// Ports worth knowing about, and what finding them would mean for us.
  static const Map<int, String> _ports = {
    6467: 'ATV Remote v2 PAIRING (PIN on screen)',
    6466: 'ATV Remote v2 CONTROL (our Kotlin port)',
    8440: 'Wowzee micro-server (kiosk/display HTTP)',
    5555: 'ADB over TCP (can am start a URL)',
    8009: 'Google Cast CASTV2 (TLS)',
    8008: 'Cast HTTP / DIAL descriptor',
    8060: 'Roku ECP',
    7000: 'AirPlay',
  };

  static const List<String> _serviceTypes = [
    '_androidtvremote2._tcp.local',
    '_wowzee._tcp.local',
    '_googlecast._tcp.local',
    '_dial._tcp.local',
    '_airplay._tcp.local',
    '_services._dns-sd._udp.local',
  ];

  final StreamController<ProbeLine> _log = StreamController<ProbeLine>.broadcast();
  Stream<ProbeLine> get log => _log.stream;

  final List<ProbeLine> _history = [];
  List<ProbeLine> get history => List.unmodifiable(_history);

  bool _running = false;
  bool get isRunning => _running;

  /// Hosts that answered on a remote-protocol port, for the manual-IP fallback.
  final List<String> candidates = [];

  void _emit(String text, [ProbeLevel level = ProbeLevel.info]) {
    final line = ProbeLine(text, level);
    _history.add(line);
    if (!_log.isClosed) _log.add(line);
    debugPrint('[tvprobe] $text');
  }

  void reset() {
    _history.clear();
    candidates.clear();
  }

  /// Full sweep. Safe to await; emits as it goes.
  Future<void> run() async {
    if (_running) return;
    _running = true;
    reset();

    try {
      _emit('NETWORK', ProbeLevel.header);
      final self = await _localAddress();
      if (self == null) {
        _emit('No IPv4 Wi-Fi address. Is Wi-Fi on?', ProbeLevel.bad);
        return;
      }
      final subnet = self.substring(0, self.lastIndexOf('.'));
      _emit('this phone  $self');
      _emit('subnet      $subnet.0/24');
      _emit('mobile data is irrelevant here — all LAN-local');

      _emit('SSDP / UPnP', ProbeLevel.header);
      final ssdp = await _ssdpSearch();
      if (ssdp.isEmpty) {
        _emit('no responders (AP isolation? nothing speaks UPnP?)', ProbeLevel.warn);
      } else {
        ssdp.forEach((ip, info) {
          _emit('$ip  ${info.length > 60 ? info.substring(0, 60) : info}', ProbeLevel.good);
        });
      }

      _emit('HOST SWEEP', ProbeLevel.header);
      final hosts = await _sweep(subnet, self);
      if (hosts.isEmpty) {
        _emit('no hosts answered on any known port', ProbeLevel.warn);
        _emit('phone and TV may be on different bands or AP-isolated', ProbeLevel.warn);
      } else {
        _emit('${hosts.length} host(s): ${hosts.join(", ")}', ProbeLevel.good);
      }

      // Merge everything we know about: port-sweep hits, SSDP responders, and
      // hosts the native Nsd browse already resolved (the green list above).
      // A sleeping/slow TV can miss the raw TCP sweep while still answering
      // mDNS resolve, so probe the discovery results too — this keeps the
      // diagnostic log and the device list in agreement.
      final targets = <String>{...hosts};
      for (final ip in ssdp.keys) {
        targets.add(ip);
      }
      for (final tv in TvRemoteService.instance.discovered) {
        if (tv.host.isNotEmpty && targets.add(tv.host)) {
          _emit(
            'HOST ${tv.host} (resolved by mDNS browse: ${tv.name})',
            ProbeLevel.info,
          );
        }
      }
      for (final ip in targets) {
        await _probeHost(ip);
      }

      _emit('VERDICT', ProbeLevel.header);
      if (candidates.isEmpty) {
        _emit('No Android TV Remote v2 endpoint found.', ProbeLevel.bad);
        _emit('This TV likely ships without Google\'s remote stack.', ProbeLevel.bad);
        _emit('Fallbacks: ADB 5555 if open, or DIAL over SSDP.', ProbeLevel.warn);
      } else {
        _emit('Remote v2 reachable at: ${candidates.join(", ")}', ProbeLevel.good);
        _emit('Pairing should work — tap a TV above, or connect by IP.', ProbeLevel.good);
      }
      // The stream half of the flow does not depend on any of the above.
      final kiosk = TvRemoteService.instance.wowzeeHost;
      if (kiosk != null) {
        _emit('Wowzee kiosk at $kiosk — streaming needs no pairing.', ProbeLevel.good);
      }
    } catch (e) {
      _emit('probe aborted: $e', ProbeLevel.bad);
    } finally {
      _running = false;
    }
  }

  Future<void> _probeHost(String ip) async {
    _emit('HOST $ip', ProbeLevel.header);

    final open = <int>[];
    await _pool(_ports.keys.toList(), 8, (port) async {
      if (await _tcpOpen(ip, port)) open.add(port);
    });
    open.sort();

    if (open.isEmpty) {
      _emit('no interesting ports open');
    } else {
      for (final p in open) {
        final atv = p == 6466 || p == 6467;
        _emit('$p  ${_ports[p]}', atv ? ProbeLevel.good : ProbeLevel.info);
      }
    }

    if (open.contains(6466) || open.contains(6467)) {
      candidates.add(ip);
      final port = open.contains(6467) ? 6467 : 6466;
      final cert = await _tlsSubject(ip, port);
      _emit('TLS $port  ${cert ?? "handshake failed"}',
          cert != null ? ProbeLevel.good : ProbeLevel.warn);

      // Promote into the same list NsdManager fills on Android. Linux has no
      // plugin; Android multicast is often dropped even when 6466/6467 are
      // open — either way the sheet can show "Google TV Streamer" above the log.
      final name = friendlyTvName(certSubject: cert);
      TvRemoteService.instance.ingestDiscovered(
        host: ip,
        name: name,
        port: open.contains(6466) ? 6466 : 6467,
      );
      _emit('listed as: $name', ProbeLevel.good);
    }

    // Our own app on 8440 is the *streaming* half of the flow and needs no
    // pairing at all, so it is probed separately from the Remote v2 ports: a TV
    // running the Wowzee kiosk may expose neither 6466 nor 6467.
    if (open.contains(8440)) {
      final kiosk = await _kioskName(ip);
      if (kiosk != null) {
        TvRemoteService.instance.ingestWowzeePeer(host: ip, name: kiosk);
        _emit('Wowzee kiosk  $kiosk — set as the streaming target', ProbeLevel.good);
      } else {
        _emit('8440 answers, but not as a Wowzee display bot', ProbeLevel.warn);
      }
    }

    final records = await _mdnsUnicast(ip);
    if (records.isEmpty) {
      _emit('mDNS: no unicast answer on 5353', ProbeLevel.warn);
      if (open.contains(6466) || open.contains(6467)) {
        _emit('  ports open but not advertised — browsing will miss it;', ProbeLevel.warn);
        _emit('  listed from the open Remote v2 port instead', ProbeLevel.warn);
      }
    } else {
      for (final r in records.take(12)) {
        final wowzee = r.toLowerCase().contains('wowzee');
        _emit('mDNS: $r',
            r.contains('androidtvremote2') || wowzee
                ? ProbeLevel.good
                : ProbeLevel.info);
      }
      if (open.contains(6466) || open.contains(6467)) {
        final better = friendlyTvName(mdnsRecords: records);
        TvRemoteService.instance.ingestDiscovered(host: ip, name: better);
      }
      // A `_wowzee._tcp` record names the port it listens on, which is more
      // trustworthy than assuming 8440.
      final wowzeeRecord = records.firstWhere(
        (r) => r.toLowerCase().contains('wowzee'),
        orElse: () => '',
      );
      if (wowzeeRecord.isNotEmpty) {
        TvRemoteService.instance.ingestWowzeePeer(
          host: ip,
          name: _wowzeeNameFrom(wowzeeRecord),
          port: _wowzeePortFrom(wowzeeRecord),
        );
      }
    }
  }

  /// Short display name for a `_wowzee._tcp` mDNS record ("SRV a -> name:8440"),
  /// falling back to the generic kiosk label.
  ///
  /// Deliberately separate from [friendlyTvName], which only understands the
  /// Google services: a kiosk advert carries our own service type.
  String _wowzeeNameFrom(String record) {
    final arrow = record.split('->');
    if (arrow.length < 2) return 'Wowzee Display';
    var instance = arrow.last.trim();
    instance = instance.replaceAll(
      RegExp(r'\._wowzee\._tcp(\.local)?$', caseSensitive: false),
      '',
    );
    instance = instance.replaceAll(RegExp(r':\d+$'), '');
    instance = instance.replaceAll(RegExp(r'\.local$', caseSensitive: false), '');
    instance = instance.trim();
    return instance.isEmpty || instance.startsWith('_')
        ? 'Wowzee Display'
        : instance;
  }

  /// Port out of an `SRV … :8440` mDNS record, defaulting to the kiosk port.
  int _wowzeePortFrom(String record) {
    final match = RegExp(r':(\d{2,5})\s*$').firstMatch(record.trim());
    final port = match == null ? null : int.tryParse(match.group(1)!);
    return (port == null || port <= 0) ? 8440 : port;
  }

  /// Display name of the Wowzee kiosk answering on [ip]:8440, or null.
  ///
  /// `/api/status` is the one LAN endpoint that identifies *our* app rather than
  /// someone else's service on 8440, and it is a GET, so probing is read-only.
  /// Only a device reporting the display role counts — a phone running the same
  /// app answers this route too, and offering the phone as its own display
  /// target is the confusion DeviceRole.filterDisplayBots fixes elsewhere.
  Future<String?> _kioskName(String ip) async {
    HttpClient? client;
    try {
      client = HttpClient()
        ..connectionTimeout = const Duration(milliseconds: 900);
      final request = await client
          .getUrl(Uri.parse('http://$ip:8440/api/status'))
          .timeout(const Duration(milliseconds: 1200));
      final response =
          await request.close().timeout(const Duration(milliseconds: 1500));
      if (response.statusCode != 200) return null;
      final body = await response
          .transform(utf8.decoder)
          .join()
          .timeout(const Duration(milliseconds: 1500));
      final decoded = jsonDecode(body);
      if (decoded is! Map) return null;
      final role = (decoded['bot_mode'] ?? decoded['mode'] ?? decoded['role'])
          ?.toString();
      final isDisplay = role == 'BOT_DISPLAY_MODE' || role == 'DISPLAY BOT';
      if (decoded['status'] != 'running' || !isDisplay) return null;
      final name = decoded['display_name']?.toString();
      return (name == null || name.trim().isEmpty)
          ? 'Wowzee Display'
          : name.trim();
    } catch (_) {
      return null;
    } finally {
      client?.close(force: true);
    }
  }

  // ------------------------------------------------------------- primitives

  Future<String?> _localAddress() async {
    try {
      for (final ni in await NetworkInterface.list(
        type: InternetAddressType.IPv4,
        includeLoopback: false,
      )) {
        for (final a in ni.addresses) {
          if (!a.isLoopback) return a.address;
        }
      }
    } catch (_) {}
    return null;
  }

  Future<bool> _tcpOpen(String ip, int port) async {
    try {
      final s = await Socket.connect(ip, port, timeout: _connectTimeout);
      s.destroy();
      return true;
    } catch (_) {
      return false;
    }
  }

  Future<List<String>> _sweep(String subnet, String self) async {
    // Liveness via a handful of likely-open ports; ICMP is not available to
    // unprivileged apps on Android. 8440 is included because a TV running our
    // own kiosk exposes neither 6466 nor 6467 and would otherwise look dead.
    const probePorts = [6466, 6467, 8440, 8008, 5555, 80, 8060, 7000];
    final live = <String>[];
    final targets = [for (var i = 1; i < 255; i++) '$subnet.$i']
        .where((ip) => ip != self)
        .toList();

    await _pool(targets, _concurrency, (ip) async {
      for (final p in probePorts) {
        if (await _tcpOpen(ip, p)) {
          live.add(ip);
          return;
        }
      }
    });
    live.sort();
    return live;
  }

  Future<Map<String, String>> _ssdpSearch() async {
    final found = <String, String>{};
    RawDatagramSocket? sock;
    try {
      sock = await RawDatagramSocket.bind(InternetAddress.anyIPv4, 0);
      // Sending to a multicast group needs no lock; replies come back unicast
      // to this port, which is why SSDP works where passive mDNS does not.
      const msg = 'M-SEARCH * HTTP/1.1\r\n'
          'HOST: 239.255.255.250:1900\r\n'
          'MAN: "ssdp:discover"\r\n'
          'MX: 2\r\n'
          'ST: ssdp:all\r\n\r\n';
      sock.send(msg.codeUnits, InternetAddress('239.255.255.250'), 1900);

      final done = Completer<void>();
      final sub = sock.listen((event) {
        if (event != RawSocketEvent.read) return;
        final dg = sock?.receive();
        if (dg == null) return;
        final text = String.fromCharCodes(dg.data);
        final server = RegExp(r'SERVER:\s*(.+)', caseSensitive: false)
            .firstMatch(text)
            ?.group(1)
            ?.trim();
        final st = RegExp(r'ST:\s*(.+)', caseSensitive: false)
            .firstMatch(text)
            ?.group(1)
            ?.trim();
        found.putIfAbsent(dg.address.address, () => server ?? st ?? 'ssdp');
      });
      Timer(const Duration(seconds: 4), () {
        if (!done.isCompleted) done.complete();
      });
      await done.future;
      await sub.cancel();
    } catch (e) {
      _emit('ssdp error: $e', ProbeLevel.warn);
    } finally {
      sock?.close();
    }
    return found;
  }

  /// Unicast mDNS: query the TV directly on 5353 with the QU bit set, so the
  /// answer arrives as normal unicast UDP and no MulticastLock is needed.
  Future<List<String>> _mdnsUnicast(String ip) async {
    final out = <String>[];
    for (final svc in _serviceTypes) {
      RawDatagramSocket? sock;
      try {
        sock = await RawDatagramSocket.bind(InternetAddress.anyIPv4, 0);
        sock.send(_buildQuery(svc), InternetAddress(ip), 5353);
        final done = Completer<void>();
        final sub = sock.listen((event) {
          if (event != RawSocketEvent.read) return;
          final dg = sock?.receive();
          if (dg == null) return;
          out.addAll(_parseAnswers(dg.data));
          if (!done.isCompleted) done.complete();
        });
        Timer(const Duration(milliseconds: 700), () {
          if (!done.isCompleted) done.complete();
        });
        await done.future;
        await sub.cancel();
      } catch (_) {
        // Port closed or filtered; the caller reports the absence.
      } finally {
        sock?.close();
      }
    }
    return out.toSet().toList();
  }

  Uint8List _buildQuery(String name) {
    final b = BytesBuilder();
    b.add([0x12, 0x34, 0, 0, 0, 1, 0, 0, 0, 0, 0, 0]); // id, flags, qdcount=1
    for (final label in name.split('.').where((l) => l.isNotEmpty)) {
      b.addByte(label.length);
      b.add(label.codeUnits);
    }
    b.addByte(0);
    b.add([0, 12]); // QTYPE = PTR
    b.add([0x80, 0x01]); // QCLASS = IN with the QU (unicast reply) bit set
    return b.toBytes();
  }

  /// Minimal answer decoder: PTR, SRV and A, following compression pointers.
  List<String> _parseAnswers(Uint8List data) {
    final out = <String>[];
    try {
      final bd = ByteData.sublistView(data);
      final qd = bd.getUint16(4);
      final counts = bd.getUint16(6) + bd.getUint16(8) + bd.getUint16(10);
      var off = 12;

      for (var i = 0; i < qd; i++) {
        off = _skipName(data, off);
        off += 4;
      }
      for (var i = 0; i < counts; i++) {
        final nameRes = _readName(data, off);
        off = nameRes.$2;
        if (off + 10 > data.length) break;
        final type = bd.getUint16(off);
        final rdlen = bd.getUint16(off + 8);
        off += 10;
        if (type == 12) {
          out.add('PTR ${nameRes.$1} -> ${_readName(data, off).$1}');
        } else if (type == 33 && rdlen >= 6) {
          final port = bd.getUint16(off + 4);
          out.add('SRV ${nameRes.$1} -> ${_readName(data, off + 6).$1}:$port');
        } else if (type == 1 && rdlen == 4) {
          out.add('A   ${nameRes.$1} -> ${data.sublist(off, off + 4).join(".")}');
        }
        off += rdlen;
      }
    } catch (_) {
      // Truncated or odd packet; return whatever decoded cleanly.
    }
    return out;
  }

  int _skipName(Uint8List d, int off) {
    while (off < d.length) {
      final len = d[off];
      if (len == 0) return off + 1;
      if (len & 0xC0 == 0xC0) return off + 2;
      off += 1 + len;
    }
    return off;
  }

  (String, int) _readName(Uint8List d, int off) {
    final parts = <String>[];
    var jumped = false;
    var ret = off;
    var hops = 0;
    while (off < d.length && hops < 64) {
      final len = d[off];
      if (len == 0) {
        off += 1;
        break;
      }
      if (len & 0xC0 == 0xC0) {
        final ptr = ((len & 0x3F) << 8) | d[off + 1];
        if (!jumped) {
          ret = off + 2;
          jumped = true;
        }
        off = ptr;
        hops++;
        continue;
      }
      off += 1;
      parts.add(String.fromCharCodes(d.sublist(off, off + len)));
      off += len;
    }
    return (parts.join('.'), jumped ? ret : off);
  }

  /// A self-signed cert with a CN like "atvremote" is strong evidence the real
  /// Remote v2 stack is answering, not just some other service on that port.
  Future<String?> _tlsSubject(String ip, int port) async {
    try {
      final s = await SecureSocket.connect(
        ip,
        port,
        timeout: const Duration(seconds: 3),
        onBadCertificate: (_) => true,
      );
      final cert = s.peerCertificate;
      final subject = cert?.subject.replaceAll('\n', ' ').trim();
      s.destroy();
      return subject == null || subject.isEmpty ? 'handshake ok, no subject' : subject;
    } catch (_) {
      return null;
    }
  }

  /// Bounded-concurrency map, so a /24 sweep does not open 254 sockets at once.
  Future<void> _pool<T>(
    List<T> items,
    int limit,
    Future<void> Function(T) task,
  ) async {
    var index = 0;
    Future<void> worker() async {
      while (true) {
        final i = index++;
        if (i >= items.length) return;
        await task(items[i]);
      }
    }

    await Future.wait([for (var i = 0; i < limit && i < items.length; i++) worker()]);
  }
}

/// Human name for a TV found by the probe (TLS CN and/or unicast mDNS).
///
/// Remote v2 certs look like:
/// `/CN=Qualitier-Kirkwood/Kirkwood/Google TV Streamer/CN=atvremote/<uuid>`
/// — we want "Google TV Streamer", the same label Android NsdManager shows.
String friendlyTvName({
  String? certSubject,
  List<String> mdnsRecords = const [],
}) {
  return _nameFromCert(certSubject) ?? _nameFromMdns(mdnsRecords) ?? 'Android TV';
}

String? _nameFromCert(String? subject) {
  if (subject == null || subject.isEmpty) return null;
  final parts = subject
      .split('/')
      .map((s) => s.replaceFirst(RegExp(r'^CN='), '').trim())
      .where((s) => s.isNotEmpty)
      .toList();

  bool skip(String s) {
    final l = s.toLowerCase();
    if (l == 'atvremote' || l.startsWith('atvremote')) return true;
    if (l.contains('qualitier')) return true;
    if (l == 'kirkwood') return true;
    if (l.contains('handshake')) return true;
    if (RegExp(r'^[0-9a-f]{8}-[0-9a-f-]{20,}$', caseSensitive: false).hasMatch(s)) {
      return true;
    }
    return false;
  }

  final keep = parts.where((s) => !skip(s)).toList();
  if (keep.isEmpty) return null;
  keep.sort((a, b) {
    final space = (b.contains(' ') ? 1 : 0) - (a.contains(' ') ? 1 : 0);
    if (space != 0) return space;
    return b.length.compareTo(a.length);
  });
  return keep.first;
}

String? _nameFromMdns(List<String> records) {
  for (final r in records) {
    final lower = r.toLowerCase();
    if (!lower.contains('androidtvremote2') && !lower.contains('googlecast')) {
      continue;
    }
    final arrow = r.split('->');
    if (arrow.length < 2) continue;
    var inst = arrow.last.trim();
    inst = inst.replaceAll(
      RegExp(r'\._androidtvremote2\._tcp(\.local)?$', caseSensitive: false),
      '',
    );
    inst = inst.replaceAll(
      RegExp(r'\._googlecast\._tcp(\.local)?$', caseSensitive: false),
      '',
    );
    inst = inst.replaceAll(RegExp(r'\.local$', caseSensitive: false), '');
    inst = inst.replaceAll('-', ' ').replaceAll(RegExp(r'\s+'), ' ').trim();
    if (inst.isEmpty || inst.startsWith('_')) continue;
    return inst;
  }
  return null;
}
