import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:clipious/music/services/shared_music_queue.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  const alpha = (id: 'a', title: 'Alpha', artist: 'Artist', item: 'a');
  const bravo = (id: 'b', title: 'Bravo', artist: 'Artist', item: 'b');
  late SharedMusicQueue<String, String> queue;
  late HttpClient client;
  late List<String> appended;
  late bool current;
  late GuestSongSearch<String> search;
  late GuestSongResolve<String, String> resolve;

  setUp(() async {
    client = HttpClient();
    appended = [];
    current = true;
    search = (query, current) async => const [alpha, bravo];
    resolve = (track, _) async => track;
    queue = await SharedMusicQueue.start<String, String>(
      address: InternetAddress.loopbackIPv4,
      isCurrent: () => current,
      search: (query, current) => search(query, current),
      resolve: (candidate, current) => resolve(candidate, current),
      append: (song) async {
        appended.add(song);
        return true;
      },
    );
  });

  tearDown(() async {
    client.close(force: true);
    await queue.end();
  });

  Future<(int, Map<String, dynamic>)> post(String path,
      [Map<String, Object?> data = const {},
      String? key,
      String? origin]) async {
    final request = await client.postUrl(Uri.parse(queue.address + path));
    request.headers
      ..contentType = ContentType.json
      ..set('origin', origin ?? queue.address);
    if (key != null) request.headers.set('x-queue-guest', key);
    request.write(jsonEncode(data));
    final response = await request.close();
    final payload = await utf8.decoder.bind(response).join();
    return (response.statusCode, jsonDecode(payload) as Map<String, dynamic>);
  }

  Future<String> join(String code) async {
    final (status, body) = await post('/join', {'code': code});
    expect(status, 200);
    return body['key'] as String;
  }

  Future<List<Map<String, dynamic>>> find(String key) async {
    final (status, body) = await post('/search', {'query': 'song'}, key);
    expect(status, 200);
    return List<Map<String, dynamic>>.from(body['results'] as List);
  }

  Future<int> add(String key, Map<String, Object?> data) async =>
      (await post('/add', data, key)).$1;

  Map<String, Object?> pick(Map<String, dynamic> song, int request) => {
        'candidate': song['candidate'],
        'requestId': 'request-${request.toString().padLeft(12, '0')}',
      };

  test('browser join, concurrent appends, lost response and intentional repeat',
      () async {
    final website = await client.getUrl(Uri.parse(queue.address));
    final page = await website.close();
    expect(page.statusCode, 200);
    expect(page.headers.value('content-security-policy'),
        contains("frame-ancestors 'none'"));
    expect(await utf8.decoder.bind(page).join(), contains('Find a song'));

    final guestA = await join(Uri.parse(queue.invitation).fragment);
    final guestB = await join(queue.code);
    final resultsA = await find(guestA);
    final resultsB = await find(guestB);
    expect(resultsA.first.keys.toSet(), {'candidate', 'title', 'artist'});
    expect(resultsA.first['candidate'], isNot(resultsB.first['candidate']));
    expect(await add(guestB, pick(resultsA.first, 0)), 404);

    final entered = Completer<void>();
    final finish = Completer<void>();
    resolve = (track, _) async {
      if (track == alpha.item && !entered.isCompleted) {
        entered.complete();
        await finish.future;
      }
      return track;
    };
    final dropped = HttpClient();
    addTearDown(() => dropped.close(force: true));
    final request = await dropped.postUrl(Uri.parse('${queue.address}/add'));
    request.headers
      ..contentType = ContentType.json
      ..set('origin', queue.address)
      ..set('x-queue-guest', guestA);
    request.write(jsonEncode(pick(resultsA.first, 1)));
    final acknowledgement = request.close().then<void>(
          (response) => response.drain<void>(),
          onError: (Object _) {},
        );
    await entered.future;
    dropped.close(force: true);
    await acknowledgement;
    final retry = add(guestA, pick(resultsA.first, 1));
    final concurrent = add(guestB, pick(resultsB.last, 1));
    finish.complete();

    expect(await retry, 200);
    expect(await concurrent, 200);
    expect(await add(guestA, pick(resultsA.last, 1)), 409);
    expect(await add(guestA, pick(resultsA.first, 2)), 200);
    expect(appended, [alpha.item, bravo.item, alpha.item]);
  });

  test('revocation and host retirement discard in-flight results', () async {
    final firstKey = await join(queue.code);
    final secondKey = await join(queue.code);
    final entered = Completer<void>();
    final finish = Completer<void>();
    search = (_, isCurrent) async {
      entered.complete();
      await finish.future;
      expect(isCurrent(), isFalse);
      return const [alpha];
    };

    final pending = post('/search', {'query': alpha.title}, firstKey);
    await entered.future;
    expect((await post('/search', {'query': alpha.title}, secondKey)).$1, 429);
    queue.revoke(queue.guests.first);
    finish.complete();
    expect((await pending).$1, 401);
    expect((await post('/search', {'query': alpha.title}, firstKey)).$1, 401);

    search = (query, current) async => const [alpha];
    final result = (await find(secondKey)).first;
    final resolving = Completer<void>();
    final resolved = Completer<void>();
    resolve = (track, isCurrent) async {
      resolving.complete();
      await resolved.future;
      expect(isCurrent(), isFalse);
      return track;
    };
    final addition = add(secondKey, pick(result, 1));
    await resolving.future;
    current = false;
    resolved.complete();
    expect(await addition, 401);
    expect(appended, isEmpty);
  });

  test('browser origin, invitation and endpoint isolation', () async {
    expect(
        (await post('/join', {'code': queue.code}, null,
                'https://unrelated.invalid'))
            .$1,
        403);
    expect((await post('/join', {'code': 'wrong'})).$1, 403);
    expect((await post('/add')).$1, 401);
    final key = await join(queue.code);
    expect((await post('/command', {'action': 'pause'}, key)).$1, 404);
    expect((await post('/pair', {'code': queue.code}, key)).$1, 404);
    expect(appended, isEmpty);
  });
}
