import 'dart:async';

import 'package:clipious/network/connectivity.dart';
import 'package:clipious/network/playback_network_handoff.dart';
import 'package:flutter_test/flutter_test.dart';

NetworkRouteSnapshot route(
  int revision,
  String? id, {
  bool online = true,
  bool ready = true,
  bool blocked = false,
  Set<String> transports = const {'wifi'},
}) =>
    NetworkRouteSnapshot(
      routeId: id,
      online: online,
      ready: ready,
      blocked: blocked,
      transports: transports,
      revision: revision,
    );

void main() {
  final occurrence = Object();
  late StreamController<NetworkRouteSnapshot> changes;
  late PlaybackNetworkHandoff handoff;

  Future<void> flush() => Future<void>.delayed(Duration.zero);

  Future<PlaybackNetworkRecovery> recover({
    bool transport = true,
    Object? owner,
  }) =>
      handoff.recover(
        occurrence: owner ?? occurrence,
        transportFailure: transport,
        isCurrent: () => true,
      );

  PlaybackNetworkHandoff policy({
    Future<NetworkRouteSnapshot?> Function()? readRoute,
  }) =>
      PlaybackNetworkHandoff(
        changes: changes.stream,
        readRoute: readRoute ?? () async => route(1, 'private-wifi'),
        evidenceWait: const Duration(milliseconds: 20),
        settleWindow: const Duration(milliseconds: 50),
        settleDuration: Duration.zero,
        retryCooldown: Duration.zero,
      );

  setUp(() {
    changes = StreamController<NetworkRouteSnapshot>.broadcast(sync: true);
  });

  tearDown(() async {
    handoff.dispose();
    await changes.close();
  });

  test('initial snapshot, repeated event and stale read never invent a handoff',
      () async {
    final heldRead = Completer<NetworkRouteSnapshot?>();
    handoff = policy(readRoute: () => heldRead.future);
    handoff.begin(occurrence);
    changes.add(route(3, 'private-wifi'));
    changes.add(route(4, 'private-wifi'));
    heldRead.complete(route(2, 'older-route'));
    await flush();
    expect(handoff.canObserveRouteChanges, isTrue);
    expect(handoff.hasRecentTransition(occurrence), isFalse);
    expect(await recover(), PlaybackNetworkRecovery.unchanged);
  });

  test(
      'same-instance retry budget follows a genuine new default-network identity',
      () async {
    handoff = policy();
    handoff.begin(occurrence);
    await flush();

    // Wi-Fi can stay reported as Wi-Fi while the actual route changes.
    changes.add(route(2, 'new-wifi'));
    expect(handoff.hasRecentTransition(occurrence), isTrue);
    expect(await recover(transport: false), PlaybackNetworkRecovery.unchanged);
    expect(await recover(), PlaybackNetworkRecovery.retry);
    changes.add(route(3, 'new-wifi'));
    expect(await recover(), PlaybackNetworkRecovery.unchanged);

    // A distinct later handoff on the same media occurrence is recoverable.
    changes.add(route(4, 'vpn', transports: {'vpn'}));
    expect(await recover(), PlaybackNetworkRecovery.retry);
  });

  testWidgets('rapid switch back waits for cooldown and a settled usable route',
      (tester) async {
    handoff = PlaybackNetworkHandoff(
      changes: changes.stream,
      readRoute: () async => route(1, 'private-wifi'),
      clock: tester.binding.clock.stopwatch(),
    );
    handoff.begin(occurrence);
    await tester.pump();

    changes.add(route(2, 'cell', transports: {'cellular'}));
    final first = recover();
    await tester.pump(handoff.settleDuration);
    expect(await first, PlaybackNetworkRecovery.retry);

    // The previous retry is interrupted by a second switch before cooldown.
    changes.add(route(3, 'private-wifi', ready: false));
    expect(handoff.hasRecentTransition(occurrence), isTrue);
    expect(await recover(transport: false), PlaybackNetworkRecovery.unchanged);
    PlaybackNetworkRecovery? result;
    final second = recover().then((decision) => result = decision);

    await tester.pump(const Duration(seconds: 2));
    changes.add(route(4, 'private-wifi'));
    await tester.pump(const Duration(milliseconds: 900));
    expect(result, isNull);

    // Even once cooldown expires, an intervening outage must finish settling.
    changes.add(route(5, null, online: false, ready: false, transports: {}));
    changes.add(route(6, 'private-wifi'));
    await tester.pump(const Duration(milliseconds: 100));
    expect(result, isNull);
    await tester.pump(const Duration(milliseconds: 250));
    expect(result, PlaybackNetworkRecovery.retry);
    expect(await second, PlaybackNetworkRecovery.retry);

    // All of the intervening changes were consumed by the second retry.
    changes.add(route(7, 'private-wifi'));
    expect(handoff.hasRecentTransition(occurrence), isFalse);
    final stableFailure = recover();
    await tester.pump(handoff.evidenceWait);
    expect(await stableFailure, PlaybackNetworkRecovery.unchanged);
  });

  test('failure can precede route callback and waits for usable new route',
      () async {
    handoff = policy();
    handoff.begin(occurrence);
    await flush();
    final pending = recover();
    changes.add(route(2, null, online: false, ready: false, transports: {}));
    changes.add(route(3, 'cellular', ready: false, transports: {'cellular'}));
    changes.add(route(4, 'cellular', transports: {'cellular'}));
    expect(await pending, PlaybackNetworkRecovery.retry);
  });

  test('soft opening waits briefly for evidence without spending the retry',
      () async {
    handoff = policy();
    handoff.begin(occurrence);
    await flush();
    final pending = handoff.waitForRecentTransition(occurrence, () => true);
    changes.add(route(2, 'vpn', transports: {'vpn'}));
    expect(await pending, isTrue);
    expect(await recover(), PlaybackNetworkRecovery.retry);
  });

  test('concurrent transport failures share the handoff instead of blaming it',
      () async {
    handoff = policy();
    handoff.begin(occurrence);
    await flush();
    final owner = recover();
    final duplicate = recover();
    // A real HTTP/refused failure remains its original outcome.
    expect(await recover(transport: false), PlaybackNetworkRecovery.unchanged);
    changes.add(route(2, 'vpn', transports: {'vpn'}));
    expect(await owner, PlaybackNetworkRecovery.retry);
    expect(await duplicate, PlaybackNetworkRecovery.inProgress);
  });

  test('concurrent stable failures retain their normal failure handling',
      () async {
    handoff = policy();
    handoff.begin(occurrence);
    await flush();
    final owner = recover();
    final duplicate = recover();
    expect(await owner, PlaybackNetworkRecovery.unchanged);
    expect(await duplicate, PlaybackNetworkRecovery.unchanged);
  });

  test('blocked VPN or missing offline route has a distinct bounded outcome',
      () async {
    handoff = policy();
    handoff.begin(occurrence);
    await flush();
    changes.add(route(2, 'vpn',
        online: false, ready: false, blocked: true, transports: {'vpn'}));
    expect(await recover(), PlaybackNetworkRecovery.offline);
    expect(await recover(transport: false), PlaybackNetworkRecovery.unchanged);
  });

  test('replacing owner cancels waiting recovery and cannot spend its budget',
      () async {
    handoff = policy();
    handoff.begin(occurrence);
    await flush();
    final pending = recover();
    final duplicate = recover();
    final replacement = Object();
    handoff.begin(replacement);
    changes.add(route(2, 'new-wifi'));
    expect(await pending, PlaybackNetworkRecovery.stale);
    expect(await duplicate, PlaybackNetworkRecovery.stale);
    expect(await recover(owner: replacement), PlaybackNetworkRecovery.retry);
  });

  test('a supported observer waits for delayed route evidence', () async {
    handoff = policy();
    handoff.begin(occurrence);
    await flush();
    expect(handoff.canObserveRouteChanges, isTrue);
    expect(handoff.hasRecentTransition(occurrence), isFalse);
    final pending = recover();
    await flush();
    changes.add(route(2, 'cell', transports: {'cellular'}));
    expect(await pending, PlaybackNetworkRecovery.retry);
  });

  test('missing native capability leaves transport failure handling unchanged',
      () async {
    handoff = PlaybackNetworkHandoff(readRoute: () async => null);
    handoff.begin(occurrence);
    await flush();
    expect(await recover(), PlaybackNetworkRecovery.unchanged);
    expect(handoff.canObserveRouteChanges, isFalse);
    expect(handoff.hasRecentTransition(occurrence), isFalse);
  });
}
