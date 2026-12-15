import 'dart:async';
import 'dart:convert';

import 'package:clipious/music/services/music_similarity_provider.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';

void main() {
  const seed = (artist: 'Élana', title: 'A song');
  Map<String, Object?> row(String id, String artist, String title) => {
        'recording_mbid': id,
        'artist_credit_name': artist,
        'recording_name': title
      };
  http.Response answer(Object data) => http.Response(jsonEncode(data), 200,
      headers: {'content-type': 'application/json; charset=utf-8'});

  test(
      'open music uses the exact recording then spreads unique songs by artist',
      () async {
    final requests = <http.Request>[];
    final provider = MusicSimilarityProvider(
        createClient: () => MockClient((request) async {
              requests.add(request);
              expect(request.url.host, 'labs.api.listenbrainz.org');
              expect(request.headers, isNot(contains('authorization')));
              expect(request.headers, isNot(contains('cookie')));
              expect(request.followRedirects, isFalse);
              if (request.method == 'GET') {
                expect(request.url.path, '/recording-search/json');
                expect(request.url.queryParameters, {'query': 'Élana A song'});
                return answer([
                  row('wrong', 'Elana', 'Other'),
                  row('seed', 'Elana and Co', 'A song')
                ]);
              }
              expect(request.url.path, '/similar-recordings/json');
              expect(jsonDecode(request.body), [
                {
                  'recording_mbids': ['seed'],
                  'algorithm':
                      'session_based_days_7500_session_300_contribution_5_threshold_15_limit_50_skip_30_top_n_listeners_1000'
                }
              ]);
              return answer([
                row('seed', 'Elana', 'A song'),
                row('1', 'A', 'One'),
                row('2', 'A', 'Two'),
                row('3', 'B', 'Three'),
                row('4', 'A', ' ONE '),
                {'recording_name': 'missing artist'}
              ]);
            }));
    final songs =
        await provider.similarTracks(seed, scope: 1, isCurrent: () => true);
    expect(songs, [
      (artist: 'A', title: 'One'),
      (artist: 'B', title: 'Three'),
      (artist: 'A', title: 'Two')
    ]);
    expect(requests, hasLength(2));
  });

  test('radio takes the first three unheard songs from allowed performers', () {
    expect(
        similarRadioCandidates([
          (artist: 'ALPHA', title: 'Known'),
          (artist: 'Blocked', title: 'Anything'),
          (artist: 'a', title: 'One'),
          (artist: 'A', title: ' ONE '),
          (artist: 'b', title: 'Two'),
          (artist: 'c', title: 'Three'),
          (artist: 'd', title: 'Four')
        ], known: [
          (artist: 'Alpha', title: 'Known')
        ], hiddenArtists: [
          'Blocḱed'
        ]),
        [
          (artist: 'a', title: 'One'),
          (artist: 'b', title: 'Two'),
          (artist: 'c', title: 'Three')
        ]);
  });

  test(
      'optional local Last.fm key stays on Last.fm and failures use the open source',
      () async {
    final hosts = <String>[];
    final provider = MusicSimilarityProvider(
        lastFmKey: 'fixture-key',
        createClient: () => MockClient((r) async {
              hosts.add(r.url.host);
              if (r.url.host == 'ws.audioscrobbler.com') {
                expect(r.url.queryParameters['api_key'], 'fixture-key');
                expect(r.url.queryParameters['method'], 'track.getSimilar');
                return answer({'error': 10});
              }
              expect(r.url.toString(), isNot(contains('fixture-key')));
              expect(r.headers.values, isNot(contains('fixture-key')));
              return answer([]);
            }));
    expect(
        await provider.similarTracks(seed, scope: 'one', isCurrent: () => true),
        isEmpty);
    expect(hosts, ['ws.audioscrobbler.com', 'labs.api.listenbrainz.org']);
  });

  test(
      'Last.fm first answer is reused for six hours with concurrent callers and separate scopes',
      () async {
    final gate = Completer<void>();
    var calls = 0;
    var now = DateTime.utc(2026);
    final provider = MusicSimilarityProvider(
        lastFmKey: 'test',
        now: () => now,
        createClient: () => MockClient((r) async {
              calls++;
              await gate.future;
              return answer({
                'similartracks': {
                  'track': [
                    {
                      'name': 'One',
                      'artist': {'name': 'A'}
                    }
                  ]
                }
              });
            }));
    Future<List<SimilarRecording>> query(String scope, {bool current = true}) =>
        provider.similarTracks(seed, scope: scope, isCurrent: () => current);
    final first = query('one');
    final second = query('one');
    gate.complete();
    expect(await first, [(artist: 'A', title: 'One')]);
    expect(await second, await first);
    now = now.add(const Duration(hours: 5, minutes: 59));
    expect(await query('one'), await first);
    expect(await query('one', current: false), isEmpty);
    expect(calls, 1);
    await query('two');
    now = now.add(const Duration(minutes: 1));
    await query('one');
    expect(calls, 3);
  });

  test(
      'permission lost between requests drops the lookup without fetching recommendations or caching',
      () async {
    var enabled = true;
    var calls = 0;
    final provider = MusicSimilarityProvider(
        createClient: () => MockClient((r) async {
              calls++;
              enabled = false;
              return answer([row('seed', 'Elana', 'A song')]);
            }));
    Future<List<SimilarRecording>> query() =>
        provider.similarTracks(seed, scope: 'one', isCurrent: () => enabled);
    expect(await query(), isEmpty);
    expect(calls, 1);
    expect(await query(), isEmpty);
    expect(calls, 1);
    enabled = true;
    expect(await query(), isEmpty);
    expect(calls, 2);
  });

  test(
      'foreign redirects and transport failures do not become cached negatives',
      () async {
    var calls = 0;
    final provider = MusicSimilarityProvider(
        createClient: () => MockClient((r) async {
              expect(r.url.host, 'labs.api.listenbrainz.org');
              calls++;
              return calls == 1
                  ? http.Response('', 302,
                      headers: {'location': 'https://other.example/song'})
                  : answer([]);
            }));
    for (var i = 0; i < 3; i++) {
      expect(
          await provider.similarTracks(seed, scope: 1, isCurrent: () => true),
          isEmpty);
    }
    expect(calls, 2);
  });
}
