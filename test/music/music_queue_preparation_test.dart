import 'dart:async';

import 'package:clipious/music/services/music_queue_preparation.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  test('previous standby runs last, including at the end of the queue',
      () async {
    final events = <String>[];
    final preparingPrevious = Completer<void>();
    final release = Completer<void>();
    final queue = MusicQueuePreparation<String>(
      idOf: (entry) => entry,
      probe: (_, __) async => null,
      warm: (entry, _) async {
        events.add('upcoming $entry');
        return MusicPreparationStatus.buffered;
      },
      preparePrevious: (entry, token) async {
        events.add('previous $entry');
        if (entry == 'a') {
          preparingPrevious.complete();
          token.onCancel(() => events.add('cancel a'));
          await release.future;
        }
      },
    );
    addTearDown(queue.dispose);
    final pass = queue.setWindow(['c', 'd'], previous: 'a');
    await preparingPrevious.future;
    expect(queue.statuses.value.keys, ['c', 'd']);
    final switched = queue.setWindow([], previous: 'd');
    release.complete();
    await Future.wait([pass, switched]);
    expect(events,
        ['upcoming c', 'upcoming d', 'previous a', 'cancel a', 'previous d']);
    expect(queue.statuses.value, isEmpty);
  });

  test(
      'a rolling window probes in order and warms one missing opening at a time',
      () async {
    final assets = {'a': MusicPreparationStatus.offline};
    final events = <String>[];
    final warmingB = Completer<void>();
    final finishB = Completer<void>();
    final queue = MusicQueuePreparation<String>(
      idOf: (entry) => entry,
      probe: (entry, _) async {
        events.add('probe $entry');
        return assets[entry];
      },
      warm: (entry, _) async {
        events.add('warm $entry');
        if (entry == 'b') {
          warmingB.complete();
          await finishB.future;
        }
        return assets[entry] = MusicPreparationStatus.buffered;
      },
    );
    addTearDown(queue.dispose);
    final pass = queue.setWindow(['a', 'b', 'c']);
    await warmingB.future;
    expect(queue.statuses.value, {
      'a': MusicPreparationStatus.offline,
      'b': MusicPreparationStatus.preparing,
      'c': MusicPreparationStatus.queued,
    });
    finishB.complete();
    await pass;
    expect(events, ['probe a', 'probe b', 'warm b', 'probe c', 'warm c']);
    expect(queue.statuses.value['b'], MusicPreparationStatus.buffered);

    events.clear();
    await queue.setWindow(['b', 'c', 'd']);
    expect(events, ['probe b', 'probe c', 'probe d', 'warm d']);
    expect(queue.statuses.value.keys, ['b', 'c', 'd']);
    // The next explicit prepare reuses live bytes and repairs an eviction.
    assets.remove('c');
    events.clear();
    await queue.refresh(retry: true);
    expect(events, ['probe b', 'probe c', 'warm c', 'probe d']);
  });

  test('reordering cancels the read and serializes the replacement window',
      () async {
    final events = <String>[];
    final inFlight = Completer<void>();
    final released = Completer<void>();
    final queue = MusicQueuePreparation<String>(
      idOf: (entry) => entry,
      probe: (_, __) async => null,
      warm: (entry, token) async {
        events.add(entry);
        if (entry == 'a') {
          token.onCancel(() => events.add('cancel a'));
          inFlight.complete();
          await released.future;
          expect(token.isCurrent, isFalse);
          throw StateError('stale read');
        }
        return MusicPreparationStatus.buffered;
      },
    );
    addTearDown(queue.dispose);
    final original = queue.setWindow(['a', 'b', 'c']);
    await inFlight.future;
    final changed = queue.setWindow(['c', 'b']);
    expect(events, ['a', 'cancel a']);
    expect(queue.statuses.value.keys, ['c', 'b']);
    released.complete();
    await Future.wait([original, changed]);
    expect(events, ['a', 'cancel a', 'c', 'b']);
    expect(queue.statuses.value.values,
        everyElement(MusicPreparationStatus.buffered));
  });

  test('reset during a probe drops the result before any network read',
      () async {
    final started = Completer<void>();
    final release = Completer<void>();
    var warmCalls = 0;
    final queue = MusicQueuePreparation<String>(
      idOf: (entry) => entry,
      probe: (_, __) async {
        started.complete();
        await release.future;
        return null;
      },
      warm: (_, __) async {
        warmCalls++;
        return MusicPreparationStatus.buffered;
      },
    );
    addTearDown(queue.dispose);
    final pass = queue.setWindow(['old']);
    await started.future;
    queue.reset();
    release.complete();
    await pass;
    expect(warmCalls, 0);
    expect(queue.statuses.value, isEmpty);
  });

  test(
      'cooldowns span songs, queue switches and manual retries; local reads continue',
      () async {
    var time = DateTime.utc(2025);
    final network = <String>[];
    final queue = MusicQueuePreparation<String>(
      idOf: (entry) => entry,
      now: () => time,
      probe: (entry, _) async =>
          entry == 'local' ? MusicPreparationStatus.offline : null,
      warm: (entry, _) async {
        network.add(entry);
        if (entry == 'a') {
          throw const MusicPreparationCooldown(Duration(seconds: 120));
        }
        return MusicPreparationStatus.buffered;
      },
    );
    addTearDown(queue.dispose);
    await queue.setWindow(['a', 'b', 'local']);
    expect(queue.statuses.value, {
      'a': MusicPreparationStatus.waitingForInstance,
      'b': MusicPreparationStatus.waitingForInstance,
      'local': MusicPreparationStatus.offline,
    });
    queue.reset();
    await queue.setWindow(['b', 'local']);
    await queue.refresh(retry: true);
    expect(network, ['a']);
    time = time.add(const Duration(seconds: 120));
    await queue.refresh(retry: true);
    expect(network, ['a', 'b']);
  });

  test('a cooldown expiring during a probe retries the queue in order',
      () async {
    var time = DateTime.utc(2026);
    const delay = Duration(minutes: 5);
    final network = <String>[];
    final probes = <String>[];
    final previous = <String>[];
    var expireAtLastProbe = false;
    final queue = MusicQueuePreparation<String>(
      idOf: (entry) => entry,
      now: () => time,
      probe: (entry, _) async {
        probes.add(entry);
        if (expireAtLastProbe && entry == 'd') {
          time = time.add(delay);
          expireAtLastProbe = false;
        }
        return null;
      },
      warm: (entry, _) async {
        network.add(entry);
        if (network.length == 1) throw const MusicPreparationCooldown(delay);
        return MusicPreparationStatus.buffered;
      },
      preparePrevious: (entry, _) async => previous.add(entry),
    );
    addTearDown(queue.dispose);
    await queue.setWindow(['b', 'c', 'd'], previous: 'a');
    expect(network, ['b']);
    probes.clear();
    expireAtLastProbe = true;
    await queue.refresh();
    expect(probes, ['b', 'c', 'd']);
    expect(network, ['b']);
    expect(previous, isEmpty);
    await queue.refresh();
    expect(network, ['b', 'b', 'c', 'd']);
    expect(previous, ['a']);
  });

  testWidgets('an early cooldown timer still retries when the deadline arrives',
      (tester) async {
    final start = DateTime.utc(2026);
    var now = start;
    const delay = Duration(milliseconds: 80);
    final requests = <String>[];
    final queue = MusicQueuePreparation<String>(
      idOf: (entry) => entry,
      now: () => now,
      probe: (_, __) async => null,
      warm: (entry, _) async {
        requests.add(entry);
        if (requests.length == 1) throw const MusicPreparationCooldown(delay);
        return MusicPreparationStatus.buffered;
      },
    );
    addTearDown(queue.dispose);
    await queue.setWindow(['b', 'c']);
    now = start.add(delay - const Duration(microseconds: 300));
    await tester.pump(delay);
    expect(requests, ['b']);
    now = start.add(delay);
    await tester.pump(const Duration(milliseconds: 1));
    expect(requests, ['b', 'b', 'c']);
  });

  test('same failed occurrence retries only on request and probes local first',
      () async {
    final network = <String>[];
    var local = false;
    final queue = MusicQueuePreparation<String>(
      idOf: (entry) => entry,
      probe: (entry, _) async =>
          local && entry == 'b' ? MusicPreparationStatus.offline : null,
      warm: (entry, _) async {
        network.add(entry);
        throw StateError('unavailable');
      },
    );
    addTearDown(queue.dispose);
    await queue.setWindow(['a', 'b']);
    await queue.refresh();
    expect(queue.statuses.value.values,
        everyElement(MusicPreparationStatus.failed));
    expect(network, ['a', 'b']);
    await queue.retry('b');
    expect(network, ['a', 'b', 'b']);
    local = true;
    await queue.refresh(retry: true);
    expect(network, ['a', 'b', 'b', 'a']);
    expect(queue.statuses.value['b'], MusicPreparationStatus.offline);
  });

  test('a standby error preserves verified bytes and the server cooldown',
      () async {
    final warmed = <String>[];
    final queue = MusicQueuePreparation<String>(
      idOf: (entry) => entry,
      probe: (entry, _) async => switch (entry) {
        'cached' => MusicPreparationStatus.buffered,
        'saved' => MusicPreparationStatus.offline,
        _ => null,
      },
      prepareCached: (entry, _, __) async {
        if (entry == 'cached') throw StateError('Decoder unavailable');
        throw const MusicPreparationCooldown(Duration(seconds: 30));
      },
      warm: (entry, _) async {
        warmed.add(entry);
        return MusicPreparationStatus.buffered;
      },
    );
    addTearDown(queue.dispose);
    await queue.setWindow(['cached', 'saved', 'remote']);
    expect(queue.value, {
      'cached': MusicPreparationStatus.buffered,
      'saved': MusicPreparationStatus.offline,
      'remote': MusicPreparationStatus.waitingForInstance,
    });
    expect(warmed, isEmpty);
  });

  test('a retry requested during a read survives its late failure', () async {
    final started = Completer<void>();
    final finish = Completer<void>();
    var reads = 0;
    final queue = MusicQueuePreparation<String>(
      idOf: (entry) => entry,
      probe: (_, __) async => null,
      warm: (_, __) async {
        if (++reads == 1) {
          started.complete();
          await finish.future;
          return MusicPreparationStatus.openingFailed;
        }
        return MusicPreparationStatus.buffered;
      },
    );
    addTearDown(queue.dispose);
    final pass = queue.setWindow(['song']);
    await started.future;
    final retry = queue.refresh(retry: true);
    finish.complete();
    await Future.wait([pass, retry]);
    expect(reads, 2);
    expect(queue.value['song'], MusicPreparationStatus.buffered);
  });

  testWidgets('visible status checks detect eviction without a network read',
      (tester) async {
    var present = true;
    var probes = 0;
    var warms = 0;
    final queue = MusicQueuePreparation<String>(
      idOf: (entry) => entry,
      probe: (_, __) async {
        probes++;
        return present ? MusicPreparationStatus.buffered : null;
      },
      warm: (_, __) async {
        warms++;
        return MusicPreparationStatus.buffered;
      },
    );
    addTearDown(queue.dispose);
    await queue.setWindow(['cached']);
    expect(probes, 1);
    void listen() {}
    queue.statuses.addListener(listen);
    await tester.pump();
    expect(probes, 2);
    present = false;
    await tester.pump(const Duration(seconds: 15));
    expect(queue.statuses.value['cached'], MusicPreparationStatus.notPrepared);
    expect(warms, 0);
    queue.statuses.removeListener(listen);
    await tester.pump(const Duration(minutes: 1));
    expect(probes, 3);
  });

  testWidgets('deferred work resumes at the deadline in current queue order',
      (tester) async {
    final attempts = <String>[];
    final queue = MusicQueuePreparation<String>(
      idOf: (entry) => entry,
      now: tester.binding.clock.now,
      probe: (_, __) async => null,
      warm: (entry, _) async {
        attempts.add(entry);
        if (attempts.length == 1) {
          throw const MusicPreparationCooldown(Duration(seconds: 10));
        }
        return MusicPreparationStatus.buffered;
      },
    );
    addTearDown(queue.dispose);
    await queue.setWindow(['old', 'next']);
    await queue.setWindow(['next', 'last']);
    await tester.pump(const Duration(seconds: 9));
    expect(attempts, ['old']);
    await tester.pump(const Duration(seconds: 1));
    expect(attempts, ['old', 'next', 'last']);
    expect(queue.statuses.value.values,
        everyElement(MusicPreparationStatus.buffered));
  });

  test('a late server cooldown survives reordering but not a new origin',
      () async {
    for (final changeOrigin in [false, true]) {
      final started = Completer<void>();
      final release = Completer<void>();
      final hits = <String>[];
      final queue = MusicQueuePreparation<String>(
        idOf: (entry) => entry,
        probe: (_, __) async => null,
        warm: (entry, _) async {
          hits.add(entry);
          if (entry == 'old') {
            started.complete();
            await release.future;
            throw const MusicPreparationCooldown(Duration(minutes: 5));
          }
          return MusicPreparationStatus.buffered;
        },
      );
      addTearDown(queue.dispose);
      final pass = queue.setWindow(['old']);
      await started.future;
      if (changeOrigin) queue.reset(clearCooldown: true);
      final replacement = queue.setWindow(['new']);
      release.complete();
      await Future.wait([pass, replacement]);
      expect(hits, ['old', if (changeOrigin) 'new']);
      expect(queue.statuses.value.keys, ['new']);
    }
  });
}
