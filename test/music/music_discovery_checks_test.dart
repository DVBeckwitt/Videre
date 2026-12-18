import 'dart:async';

import 'package:clipious/music/services/music_discovery_checks.dart';
import 'package:clipious/music/services/music_recommendation_playability.dart';
import 'package:clipious/network/network_proxy.dart';
import 'package:clipious/player/models/music_startup_priority.dart';
import 'package:clipious/settings/models/db/server.dart';
import 'package:clipious/utils/sembast_sqflite_database.dart';
import 'package:clipious/videos/models/video.dart';
import 'package:flutter_test/flutter_test.dart';

const _first = Video(videoId: 'abcdefghijk', title: 'First', isListed: true);
const _second = Video(videoId: 'bcdefghijkl', title: 'Second', isListed: true);
const _third = Video(videoId: 'cdefghijklm', title: 'Third', isListed: true);
const _delay = MusicRecommendationPlayability.unknownLifetime;

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  late SembastSqfDb database;
  late MusicRecommendationPlayability proof;
  late MusicDiscoveryChecks queue;
  late List<Video> starts;
  late List<Video> results;
  late bool current;

  setUp(() async {
    database = await SembastSqfDb.createInMemory();
    await database
        .upsertServer(const Server(url: 'https://music.example', inUse: true));
    await NetworkProxy.instance.initialize(saved: '{}', configureNative: false);
    starts = [];
    results = [];
    current = true;
  });
  tearDown(() => database.close());

  void install(WidgetTester tester, Future<bool?> Function(Video) open) {
    proof = MusicRecommendationPlayability.installForTesting(database,
        clock: tester.binding.clock.now, preflight: (song, server, isCurrent) {
      expectSync(isCurrent(), isTrue);
      starts.add(song);
      return open(song);
    });
    queue = MusicDiscoveryChecks(proof, () => current, results.add);
    addTearDown(queue.cancel);
  }

  testWidgets('only unknown openings retry once after their evidence expires',
      (tester) async {
    install(tester, (song) async {
      if (song == _first) return true;
      if (song == _second) return false;
      return null;
    });
    const songs = [_first, _second, _third];
    queue.update(songs, catalogBusy: false);
    await tester.pump();
    expect(starts, songs);
    expect(proof.isKnownPlayable(_first), isTrue);
    expect(proof.isKnownUnplayable(_second), isTrue);
    expect(proof.isKnownUnplayable(_third), isFalse);
    const tick = Duration(milliseconds: 1);
    await tester.pump(_delay - tick);
    expect(starts, songs);
    await tester.pump(tick);
    expect(starts, [...songs, _third]);
    expect(results.where((song) => song == _third), hasLength(2));
    queue.update(songs, catalogBusy: false);
    await tester.pump(_delay * 3);
    expect(starts, [...songs, _third]);
    expect(proof.isKnownUnplayable(_third), isFalse);
  });

  testWidgets(
      'retries wait for catalog work and follow the current page one at a time',
      (tester) async {
    final held = Completer<bool>();
    install(tester, (song) async {
      if (starts.length <= 3) return null;
      if (song == _third) return held.future;
      return true;
    });
    queue.update(const [_first, _second, _third], catalogBusy: true);
    await tester.pump();
    await tester.pump(_delay);
    expect(starts, [_first, _second, _third]);
    // The new selection hides the first song and prioritizes the third.
    const reordered = [_third, _second];
    queue.update(reordered, catalogBusy: false);
    await tester.pump();
    expect(starts.skip(3), [_third]);
    expect(queue.checking(_third.videoId), isTrue);
    queue.update(reordered, catalogBusy: false);
    await tester.pump();
    expect(starts.skip(3), [_third]);
    held.complete(true);
    await tester.pump();
    expect(starts.skip(3), reordered);
    expect(proof.isKnownPlayable(_third), isTrue);
    expect(proof.isKnownPlayable(_second), isTrue);
    await tester.pump(_delay);
    expect(starts.skip(3), reordered);
  });

  testWidgets('an inconclusive check frees capacity for a busy catalog',
      (tester) async {
    final second = Completer<bool>();
    final third = Completer<bool>();
    install(tester, (song) {
      if (song == _first) return Future.value(null);
      return song == _second ? second.future : third.future;
    });
    const songs = [_first, _second, _third];
    queue.update(songs, catalogBusy: true);
    await tester.pump();
    expect(starts, [_first, _second]);
    queue.update(songs, catalogBusy: false);
    await tester.pump();
    expect(starts, songs);
    second.complete(true);
    third.complete(true);
    await tester.pump();
    queue.cancel();
  });

  testWidgets('selected playback suppresses a due retry until Discover resumes',
      (tester) async {
    install(tester, (_) async => starts.length == 1 ? null : true);
    queue.update(const [_first], catalogBusy: false);
    await tester.pump();
    final owner = Object();
    final request = Object();
    MusicStartupPriority.begin(owner, request);
    try {
      await tester.pump(_delay);
      expect(starts, [_first]);
    } finally {
      MusicStartupPriority.end(owner, request);
      await tester.pump();
    }
    queue.update(const [_first], catalogBusy: false);
    await tester.pump();
    expect(starts, [_first, _first]);
    expect(proof.isKnownPlayable(_first), isTrue);
  });

  for (final cancel in [true, false]) {
    testWidgets('a ${cancel ? "cancelled" : "stale"} selection cannot retry',
        (tester) async {
      install(tester, (_) async => null);
      queue.update(const [_first], catalogBusy: false);
      await tester.pump();
      expect(results, [_first]);
      if (cancel) {
        queue.cancel();
      } else {
        current = false;
      }
      await tester.pump(_delay * 2);
      expect(starts, [_first]);
      expect(results, [_first]);
    });
  }
}
