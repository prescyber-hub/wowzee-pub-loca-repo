/// TV flow stage tests.
///
/// The black TV connect sheet (`widgets/tv_connect_flow.dart`) these tests
/// used to drive is gone: scanning and pairing now run on the Streaming
/// page's hero card (see `_startCardPairing` in page3.dart). What remains
/// here is the stage walk that the Streaming button and the card both read
/// from `TvStage`.
library;

import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:loca_v6/services/display_streaming_service.dart';
import 'package:loca_v6/services/tv_probe_service.dart';
import 'package:loca_v6/services/tv_remote_service.dart';
import 'package:loca_v6/services/tv_stage.dart';

const MethodChannel _remoteChannel = MethodChannel('com.loca_v6/tv_remote');
const String _host = '192.168.100.160';
const String _name = 'Google TV Streamer';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  final tv = TvRemoteService.instance;
  var probeWasEnabled = true;

  setUp(() {
    tv.resetPlatformStateForTest();
    // TvStage is a process-wide singleton; reset it between tests.
    TvStage.instance.resetForTest();
    DisplayStreamingService.instance.clearDisplay();
    // The diagnostic probe runs a real /24 sweep; keep tests off the network.
    probeWasEnabled = TvProbeService.enabled;
    TvProbeService.enabled = false;
  });

  tearDown(() {
    debugDefaultTargetPlatformOverride = null;
    TvProbeService.enabled = probeWasEnabled;
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(_remoteChannel, null);
    tv.resetPlatformStateForTest();
    DisplayStreamingService.instance.clearDisplay();
  });

  /// Runs [body] with the app reporting [platform] as its build target. The
  /// override is undone inside the body: the test binding asserts no
  /// foundation debug variable is left set when the body returns.
  Future<void> asPlatform(
    TargetPlatform platform,
    Future<void> Function() body,
  ) async {
    debugDefaultTargetPlatformOverride = platform;
    try {
      await body();
    } finally {
      debugDefaultTargetPlatformOverride = null;
    }
  }

  test('the page button walks Scan → Install → Launch as the TV is learned', () async {
    // Desktop: no remote plugin, so pairing is not part of how this build
    // streams and the stage walk is the one a Linux user sees.
    await asPlatform(TargetPlatform.linux, () async {
      final stage = TvStage.instance;

      expect(stage.stageIndex(), 0); // nothing on the wire
      expect(stage.label, 'Scan');

      // A TV but no target of any kind: Scan/Pair/Connect all read "Scan",
      // because that is the one thing they all lead to.
      tv.ingestDiscovered(host: _host, name: _name);
      expect(stage.stageIndex(), 2);
      expect(stage.label, 'Scan');

      // A display target, nothing proving Wowzee is on the TV → Install.
      DisplayStreamingService.instance.selectDisplay(_host);
      expect(stage.stageIndex(), 3);
      expect(stage.label, 'Install app');

      // The kiosk answered → the app is known on the TV → Launch.
      tv.ingestWowzeePeer(host: _host, name: _name);
      expect(stage.stageIndex(), 4);
      expect(stage.label, 'Launch app');
    });
  });
}
