import 'dart:async';

import 'package:clipious/network/connectivity.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';

import '../support/fake_linux_network_manager.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  final messenger =
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
  const events = MethodChannel('videre/network_changes');
  const methods = MethodChannel('videre/network');
  const codec = StandardMethodCodec();

  test('Linux video and podcast jobs share Wi-Fi until NetworkManager stops',
      () async {
    final manager = FakeLinuxNetworkManager();
    final video = <DownloadConnectivity>[];
    final podcast = <bool>[];
    final downloads = downloadConnectivityChanges.listen(video.add);
    final episodes = wifiConnectivityChanges.listen(podcast.add);
    addTearDown(downloads.cancel);
    addTearDown(episodes.cancel);
    await Future<void>.delayed(Duration.zero);
    expect(manager.monitoring, isTrue);
    expect(video.single, (wifi: false, online: true));
    expect(await isWifiConnected(), isFalse);

    manager.setType('802-11-wireless');
    await Future<void>.delayed(Duration.zero);
    expect(await readDownloadConnectivity(), (wifi: true, online: true));
    manager.setRunning(false);
    await Future<void>.delayed(Duration.zero);
    expect(await readDownloadConnectivity(), (wifi: false, online: true));
    manager.setRunning(true);
    await Future<void>.delayed(Duration.zero);
    expect(video.map((state) => state.wifi), [false, true, false, true]);
    expect(podcast, [false, true, false, true]);
    await downloads.cancel();
    expect(manager.monitoring, isTrue);
    await episodes.cancel();
    await Future<void>.delayed(Duration.zero);
    expect(manager.monitoring, isFalse);
  });

  test('a late Linux Wi-Fi read cannot override a new wired route', () async {
    final manager = FakeLinuxNetworkManager();
    final pending = Completer<String>();
    final reading = Completer<void>();
    manager.readType = () {
      reading.complete();
      return pending.future;
    };
    final states = <bool>[];
    final subscription = wifiConnectivityChanges.listen(states.add);
    addTearDown(subscription.cancel);
    await reading.future;
    manager.readType = null;
    manager.setType('802-3-ethernet');
    await Future<void>.delayed(Duration.zero);
    pending.complete('802-11-wireless');
    await Future<void>.delayed(Duration.zero);
    expect(states, [false]);
    manager.readType = () => throw StateError('No NetworkManager permission');
    expect(await readDownloadConnectivity(), (wifi: false, online: true));
  });

  test('Home and download consumers share a single native listener', () async {
    var listens = 0;
    var cancels = 0;
    messenger.setMockMethodCallHandler(events, (call) async {
      if (call.method == 'listen') listens++;
      if (call.method == 'cancel') cancels++;
      return null;
    });
    addTearDown(() => messenger.setMockMethodCallHandler(events, null));

    final video = <DownloadConnectivity>[];
    final podcast = <bool>[];
    final home = <bool>[];
    final videoListener = downloadConnectivityChanges.listen(video.add);
    final podcastListener = wifiConnectivityChanges.listen(podcast.add);
    final homeListener = networkConnectivityChanges.listen(home.add);
    addTearDown(videoListener.cancel);
    addTearDown(podcastListener.cancel);
    addTearDown(homeListener.cancel);

    Future<void> event(Object snapshot) async {
      final delivered = Completer<void>();
      messenger.handlePlatformMessage(events.name,
          codec.encodeSuccessEnvelope(snapshot), (_) => delivered.complete());
      await delivered.future;
      await Future<void>.delayed(Duration.zero);
    }

    await Future<void>.delayed(Duration.zero);
    expect(listens, 1);
    await event({'wifi': true, 'connected': true});
    // Mobile, Ethernet and VPN can be available when Wi-Fi is absent.
    await event({'wifi': false, 'connected': true});
    await event({'wifi': false, 'connected': true});
    await event({'wifi': false, 'connected': false});
    await event({'wifi': false, 'connected': null});
    expect(video, [
      (wifi: true, online: true),
      (wifi: false, online: true),
      (wifi: false, online: true),
      (wifi: false, online: false),
      (wifi: false, online: true),
    ]);
    expect(podcast, [true, false]);
    expect(home, [true, false]);

    await podcastListener.cancel();
    expect(cancels, 0);
    await event(true);
    expect(video.last, (wifi: true, online: true));
    expect(podcast, [true, false]);
    expect(home, [true, false]);

    await videoListener.cancel();
    expect(cancels, 0);
    await event({'wifi': false, 'connected': true});
    expect(home, [true, false, true]);
    await homeListener.cancel();
    expect(cancels, 1);
  });

  test('enhanced route snapshot accepts VPN and local networks independently',
      () async {
    NetworkRouteSnapshot? snapshot;
    messenger.setMockMethodCallHandler(
        methods,
        (_) async => {
              'routeId': 'ephemeral',
              'connected': true,
              'ready': true,
              'blocked': false,
              'transports': ['vpn'],
              'revision': 2,
              'wifi': false,
            });
    addTearDown(() => messenger.setMockMethodCallHandler(methods, null));
    snapshot = await readNetworkRoute();
    expect(snapshot!.online, isTrue);
    expect(snapshot.ready, isTrue);
    expect(snapshot.transports, {'vpn'});
    expect(snapshot.routeId, 'ephemeral');
    expect(await readDownloadConnectivity(), (wifi: false, online: true));
    expect(
        NetworkRouteSnapshot.decode({'wifi': true, 'connected': true}), isNull);
  });

  test('reads the current native connectivity snapshot', () async {
    bool? connected = false;
    messenger.setMockMethodCallHandler(methods, (call) async {
      expect(call.method, 'readConnectivity');
      return {'wifi': false, 'connected': connected};
    });
    addTearDown(() => messenger.setMockMethodCallHandler(methods, null));

    expect(await readDownloadConnectivity(), (wifi: false, online: false));
    connected = null;
    expect(await readDownloadConnectivity(), (wifi: false, online: true));
  });

  test('falls back to the legacy Wi-Fi method when available', () async {
    messenger.setMockMethodCallHandler(methods, (call) async {
      if (call.method == 'isWifiConnected') return true;
      throw MissingPluginException();
    });
    addTearDown(() => messenger.setMockMethodCallHandler(methods, null));

    expect(await readDownloadConnectivity(), (wifi: true, online: true));

    messenger.setMockMethodCallHandler(methods, null);
    expect(await readDownloadConnectivity(), (wifi: false, online: true));
  });

  test('network status distinguishes unavailable reporting from offline',
      () async {
    bool? connected = false;
    messenger.setMockMethodCallHandler(methods, (call) async {
      expect(call.method, 'isNetworkConnected');
      return connected;
    });
    try {
      expect(await isNetworkConnected(), isFalse);
      connected = true;
      expect(await isNetworkConnected(), isTrue);
      connected = null;
      expect(await isNetworkConnected(), isNull);
      messenger.setMockMethodCallHandler(methods, (_) async {
        throw PlatformException(code: 'NETWORK_UNAVAILABLE');
      });
      expect(await isNetworkConnected(), isNull);
    } finally {
      messenger.setMockMethodCallHandler(methods, null);
    }
    expect(await isNetworkConnected(), isNull);
  });
}
