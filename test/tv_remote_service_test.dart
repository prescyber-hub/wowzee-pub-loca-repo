/// Scan -> pair -> stream regression tests.
///
/// The bug these lock down: on a Linux desktop run, tapping a discovered TV in
/// the scan sheet surfaced
///
///     Pairing could not start: MissingPluginException(No implementation found
///     for method startPairing on channel com.loca_v6/tv_remote)
///
/// because `com.loca_v6/tv_remote` is registered from the Android MainActivity
/// only. The service now (a) reports the platform capability up front,
/// (b) never lets a raw MissingPluginException reach a caller, and (c) still
/// lists probe-found TVs and kiosks so the streaming half of the flow works
/// without pairing.
library;

import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:loca_v6/services/tv_remote_service.dart';

const MethodChannel _remoteChannel = MethodChannel('com.loca_v6/tv_remote');

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  final tv = TvRemoteService.instance;
  final calls = <MethodCall>[];

  void mockRemoteChannel() {
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(_remoteChannel, (call) async {
      calls.add(call);
      return null;
    });
  }

  setUp(() {
    calls.clear();
    tv.resetPlatformStateForTest();
    // The host running these tests is Linux: force the platform the desktop
    // build actually reports instead of relying on the test-binding default.
    debugDefaultTargetPlatformOverride = TargetPlatform.linux;
  });

  tearDown(() {
    debugDefaultTargetPlatformOverride = null;
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(_remoteChannel, null);
    tv.resetPlatformStateForTest();
  });

  group('desktop (no native remote plugin)', () {
    test('reports the remote channel as unavailable', () {
      expect(TvRemoteService.platformSupportsRemote, isFalse);
      expect(tv.remoteAvailable, isFalse);
    });

    test('startPairing fails with a readable reason, not MissingPluginException',
        () async {
      Object? thrown;
      try {
        await tv.startPairing('192.168.100.160');
      } catch (e) {
        thrown = e;
      }

      expect(thrown, isA<TvRemoteUnavailableException>());
      // This is the exact text the sheet showed before the fix.
      expect(thrown.toString(), isNot(contains('MissingPluginException')));
      expect(thrown.toString(), isNot(contains('No implementation found')));
      expect(thrown.toString(), contains('Android'));
      expect(thrown.toString(), contains('streaming'));
      expect(tv.lastError, TvRemoteService.unavailableReason);
      expect(tv.remotePaired, isFalse);
      expect(calls, isEmpty);
    });

    test('pairing-time actions fail with the typed exception', () async {
      await expectLater(
        tv.connect('192.168.100.160'),
        throwsA(isA<TvRemoteUnavailableException>()),
      );
      await expectLater(
        tv.submitPairingCode('A1B2C3'),
        throwsA(isA<TvRemoteUnavailableException>()),
      );
      await expectLater(
        tv.sendKey(TvKey.dpadRight),
        throwsA(isA<TvRemoteUnavailableException>()),
      );
      await expectLater(
        tv.openUrl('http://192.168.1.10:8440/share'),
        throwsA(isA<TvRemoteUnavailableException>()),
      );
      await expectLater(
        tv.launchApp('com.example.loca_v6'),
        throwsA(isA<TvRemoteUnavailableException>()),
      );
      expect(calls, isEmpty);
    });

    test('browse and teardown calls are silent no-ops', () async {
      await expectLater(tv.startDiscovery(), completes);
      await expectLater(tv.startWowzeeDiscovery(), completes);
      await expectLater(tv.stopDiscovery(), completes);
      await expectLater(tv.stopWowzeeDiscovery(), completes);
      await expectLater(tv.stopAdvertising(), completes);
      await expectLater(tv.cancelPairing(), completes);
      await expectLater(tv.disconnect(), completes);
      expect(calls, isEmpty);
    });

    test('probe-found TVs still populate the scan list', () async {
      await tv.startDiscovery();
      tv.ingestDiscovered(host: '192.168.100.160', name: 'Google TV Streamer');

      expect(tv.discovered.map((d) => d.name), contains('Google TV Streamer'));
      expect(tv.discovered.map((d) => d.host), contains('192.168.100.160'));
    });

    test('a probe-found kiosk becomes the streaming display target', () async {
      tv.ingestWowzeePeer(host: '192.168.100.44', name: 'Wowzee Display');

      expect(tv.kioskDiscovered, isTrue);
      expect(tv.wowzeeHost, '192.168.100.44');
      // Duplicates merge instead of growing the list.
      tv.ingestWowzeePeer(host: '192.168.100.44', name: 'Wowzee Display');
      expect(tv.wowzeePeers.length, 1);
    });
  });

  group('Android build', () {
    setUp(() {
      debugDefaultTargetPlatformOverride = TargetPlatform.android;
    });

    test('pairing reaches the native channel', () async {
      mockRemoteChannel();
      expect(tv.remoteAvailable, isTrue);

      await tv.startPairing('192.168.100.160');
      await tv.submitPairingCode('A1B2C3');
      await tv.sendKey(TvKey.dpadCenter, longPress: true);
      await tv.cancelPairing();

      expect(calls.map((c) => c.method), [
        'startPairing',
        'submitPairingCode',
        'sendKey',
        'stopPairing',
      ]);
      expect((calls.first.arguments as Map)['host'], '192.168.100.160');
      expect((calls[1].arguments as Map)['code'], 'A1B2C3');
      expect((calls[2].arguments as Map)['keyCode'], TvKey.dpadCenter.code);
      expect((calls[2].arguments as Map)['longPress'], isTrue);
      expect(tv.remoteAvailable, isTrue);
    });

    test('an absent plugin degrades instead of surfacing MissingPluginException',
        () async {
      // No mock handler installed: this is what a build whose plugin was never
      // registered actually does.
      expect(tv.remoteAvailable, isTrue);

      await expectLater(
        tv.startPairing('192.168.100.160'),
        throwsA(isA<TvRemoteUnavailableException>()),
      );

      // The verdict is cached, so later calls short-circuit on the capability
      // check instead of invoking the channel again.
      expect(tv.remoteAvailable, isFalse);
      await expectLater(tv.stopDiscovery(), completes);
    });
  });
}
