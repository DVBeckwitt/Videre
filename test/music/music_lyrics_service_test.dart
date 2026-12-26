import 'dart:async';
import 'dart:convert';

import 'package:clipious/music/models/music_artist.dart';
import 'package:clipious/music/models/music_lyrics.dart';
import 'package:clipious/music/services/music_lyrics_service.dart';
import 'package:clipious/videos/models/music_metadata.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';

const _song = MusicMetadata(
  title: 'Example Artist - Example Song (Official Video) (4K Remaster)',
  artist: 'Example Artist',
  album: 'Example Album',
);

Map<String, Object?> _recordData([Map<String, Object?> changes = const {}]) => {
      'id': 21,
      'trackName': 'Example Song',
      'artistName': 'Example Artist',
      'albumName': 'Example Album',
      'duration': 180.25,
      'plainLyrics': 'Example line',
      'syncedLyrics': '[00:10.00]Example line\n[02:31.50]Example line',
      'instrumental': false,
      ...changes,
    };

http.Response _json(Object payload) => http.Response(
      jsonEncode(payload),
      200,
      headers: {'content-type': 'application/json; charset=utf-8'},
    );

http.Response _record({Map<String, Object?> changes = const {}}) =>
    _json([_recordData(changes)]);

void main() {
  const duet = MusicMetadata(
    title: 'Example Song',
    artist: 'Example Artist, Guest Artist',
    artistCredits: [
      MusicArtistCredit(name: 'Example Artist'),
      MusicArtistCredit(name: 'Guest Artist'),
    ],
    album: 'Example Album',
  );
  const songOnlyQuery = {'track_name': 'Example Song'};
  const leadQuery = {...songOnlyQuery, 'artist_name': 'Example Artist'};

  test(
      'automatic lyrics use the lead credit and stop on a validated first match',
      () async {
    final requests = <Uri>[];
    final service = LrclibMusicLyricsService(
        createClient: () => MockClient((request) async {
              requests.add(request.url);
              return _json([
                _recordData({
                  'id': 20,
                  'artistName': 'Example Artist feat. Someone Else',
                  'plainLyrics': 'Wrong collaboration',
                  'syncedLyrics': null
                }),
                _recordData(
                    {'plainLyrics': 'Right recording', 'syncedLyrics': null}),
              ]);
            }));
    final result = await service.load(duet, 180, isCurrent: () => true);
    expect(requests.single.path, '/api/search');
    expect(requests.single.queryParameters, leadQuery);
    expect(result.text, 'Right recording');
  });

  test('automatic guest fallback requires the same release and close duration',
      () async {
    final queries = <Map<String, String>>[];
    final guest = {
      ...leadQuery,
      'artist_name': 'Guest Artist',
      'album_name': 'Example Album'
    };
    final service = LrclibMusicLyricsService(
        createClient: () => MockClient((request) async {
              expect(request.url.path, '/api/search');
              final query = request.url.queryParameters;
              queries.add(query);
              if (query['artist_name'] != 'Guest Artist') {
                return _json([
                  _recordData({
                    'id': 20,
                    'artistName': 'Example Artist feat. Someone Else'
                  })
                ]);
              }
              return _json([
                for (final (index, fields) in [
                  {'albumName': 'Other release'},
                  {'duration': 183},
                  {'trackName': 'Example Song (Live)'},
                  {'trackName': 'Example Song (Remix)'},
                  {'trackName': 'Example Song (Cover)'},
                ].indexed)
                  _recordData({
                    'id': 21 + index,
                    'artistName': 'Guest Artist',
                    'plainLyrics': 'Wrong recording',
                    'syncedLyrics': null,
                    ...fields
                  }),
              ]);
            }));
    expect((await service.load(duet, 180, isCurrent: () => true)).kind,
        MusicLyricsKind.unavailable);
    expect(queries, [
      leadQuery,
      songOnlyQuery,
      {...leadQuery, 'album_name': 'Example Album'},
      {...leadQuery, 'artist_name': duet.artist},
      guest,
    ]);
    final positive = LrclibMusicLyricsService(
        createClient: () => MockClient((request) async => _json([
              if (request.url.queryParameters['artist_name'] == 'Guest Artist')
                _recordData({'artistName': 'Guest Artist'}),
            ])));
    expect((await positive.load(duet, 180, isCurrent: () => true)).kind,
        MusicLyricsKind.synced);
  });

  test('a fully credited duet on another release outranks the solo recording',
      () async {
    final solo = _recordData({
      'plainLyrics': 'Solo lyrics',
      'syncedLyrics': null,
    });
    final collaboration = _recordData({
      'id': 22,
      'artistName': duet.artist,
      'albumName': 'Duets anthology',
      'plainLyrics': 'Duet lyrics',
      'syncedLyrics': null,
    });
    for (final records in [
      [solo, collaboration],
      [collaboration, solo]
    ]) {
      final service = LrclibMusicLyricsService(
          createClient: () => MockClient((_) async => _json(records)));
      final result = await service.load(duet, 180, isCurrent: () => true);
      expect(result.text, 'Duet lyrics');
    }
  });

  test('solo lyrics check complete credits at every collaboration position',
      () async {
    for (final (byline, isCollaboration) in [
      ('Example Artist feat. Someone Else', true),
      ('Someone Else feat. Example Artist', true),
      ('Someone Else (feat. Example Artist)', true),
      ('Someone Else, Example Artist & Other Artist', true),
      ('Someone Else feat. Example Artist Orchestra', false),
    ]) {
      final queries = <Map<String, String>>[];
      final service = LrclibMusicLyricsService(
          createClient: () => MockClient((request) async {
                queries.add(request.url.queryParameters);
                return switch (queries.length) {
                  1 => _json([]),
                  2 => _record(changes: {
                      'id': 22,
                      'artistName': byline,
                      'syncedLyrics': '[00:10.00]Song-only match',
                    }),
                  _ => isCollaboration ? _record() : _json([]),
                };
              }));
      final result = await service.load(_song, 180, isCurrent: () => true);
      expect(
          queries,
          [
            leadQuery,
            songOnlyQuery,
            {...leadQuery, 'album_name': 'Example Album'},
          ],
          reason: byline);
      expect(result.cues.first.text,
          isCollaboration ? 'Example line' : 'Song-only match',
          reason: byline);
    }
  });

  test('an albumless duet checks the full byline before using solo lyrics',
      () async {
    final track = MusicMetadata(
        title: duet.title,
        artist: duet.artist,
        artistCredits: duet.artistCredits);
    for (final hasDuet in [true, false]) {
      final artists = <String?>[];
      final service = LrclibMusicLyricsService(
          createClient: () => MockClient((request) async {
                final artist = request.url.queryParameters['artist_name'];
                artists.add(artist);
                return _json([
                  if (artist == 'Example Artist')
                    _recordData(
                        {'plainLyrics': 'Solo lyrics', 'syncedLyrics': null}),
                  if (hasDuet && artist == duet.artist)
                    _recordData({
                      'id': 22,
                      'artistName': duet.artist,
                      'plainLyrics': 'Duet lyrics',
                      'syncedLyrics': null
                    }),
                ]);
              }));
      final result = await service.load(track, 180, isCurrent: () => true);
      expect(result.text, hasDuet ? 'Duet lyrics' : 'Solo lyrics');
      expect(artists, [
        'Example Artist',
        null,
        duet.artist,
        if (!hasDuet) 'Guest Artist',
      ]);
    }
  });

  test('automatic lookup recognizes both credits on the combined-byline search',
      () async {
    final queries = <Map<String, String>>[];
    final service = LrclibMusicLyricsService(
        createClient: () => MockClient((request) async {
              final query = request.url.queryParameters;
              queries.add(query);
              return _json([
                if (query['artist_name'] == duet.artist)
                  _recordData(
                      {'artistName': 'Example Artist feat. Guest Artist'}),
              ]);
            }));
    final result = await service.load(duet, 180, isCurrent: () => true);
    expect(result.kind, MusicLyricsKind.synced);
    expect(queries, [
      leadQuery,
      songOnlyQuery,
      {...leadQuery, 'album_name': 'Example Album'},
      {...leadQuery, 'artist_name': duet.artist},
    ]);
  });

  test(
      'automatic flat bylines split featured credits and preserve literal band names',
      () async {
    for (final (byline, lead, storedAsCredit) in [
      ('Example Artist feat. Guest Artist', 'Example Artist', false),
      ('Example Artist feat. Guest Artist', 'Example Artist', true),
      ('Earth, Wind & Fire', 'Earth, Wind & Fire', false),
      ('Simon and Garfunkel', 'Simon and Garfunkel', false),
    ]) {
      final requests = <Uri>[];
      final service = LrclibMusicLyricsService(
          createClient: () => MockClient((request) async {
                requests.add(request.url);
                return _json([
                  _recordData({'artistName': lead})
                ]);
              }));
      final result = await service.load(
          MusicMetadata(
              title: 'Example Song',
              artist: byline,
              artistCredits: [
                if (storedAsCredit) MusicArtistCredit(name: byline)
              ],
              album: 'Example Album'),
          180,
          isCurrent: () => true);
      expect(requests.single.path, '/api/search');
      expect(
          requests.single.queryParameters, {...leadQuery, 'artist_name': lead});
      expect(result.kind, MusicLyricsKind.synced);
    }
  });

  test('retiring the song-only fallback skips every remaining lookup',
      () async {
    final fallbackStarted = Completer<void>();
    final response = Completer<http.Response>();
    final retired = Completer<void>();
    final queries = <Map<String, String>>[];
    final service = LrclibMusicLyricsService(
        createClient: () => MockClient((request) async {
              queries.add(request.url.queryParameters);
              if (queries.length == 1) return http.Response('', 404);
              fallbackStarted.complete();
              return response.future;
            }));
    final result =
        service.load(duet, 180, isCurrent: () => true, retired: retired.future);
    await fallbackStarted.future;
    retired.complete();
    expect((await result).kind, MusicLyricsKind.unavailable);
    response.complete(_json([_recordData()]));
    await Future<void>.delayed(Duration.zero);
    expect(queries, [leadQuery, songOnlyQuery]);
  });

  test('automatic lyrics recognize the complete byline of a nine-artist song',
      () async {
    final credits = List.generate(
        9, (index) => MusicArtistCredit(name: 'Artist ${index + 1}'));
    final byline = credits.map((credit) => credit.name).join(', ');
    final track = MusicMetadata(
        title: 'Example Song',
        artist: byline,
        artistCredits: credits,
        album: 'Example Album');
    final requestedArtists = <String?>[];
    final service = LrclibMusicLyricsService(
        createClient: () => MockClient((request) async {
              final artist = request.url.queryParameters['artist_name'];
              requestedArtists.add(artist);
              return artist == byline
                  ? _record(changes: {'artistName': byline})
                  : _json([]);
            }));

    final lyrics = await service.load(track, 180, isCurrent: () => true);
    expect(lyrics.kind, MusicLyricsKind.synced);
    expect(requestedArtists, ['Artist 1', null, 'Artist 1', byline]);
  });

  test('automatic queries stay sequential and bounded for a long credit list',
      () async {
    const credits = MusicMetadata(
      title: 'Example Song',
      artist: 'Example Artist, First Guest, Second Guest, Third Guest',
      artistCredits: [
        MusicArtistCredit(name: 'Example Artist'),
        MusicArtistCredit(name: 'Example Artist'),
        MusicArtistCredit(name: 'First Guest'),
        MusicArtistCredit(name: 'Second Guest'),
        MusicArtistCredit(name: 'Third Guest'),
      ],
      album: 'Example Album',
    );
    final firstStarted = Completer<void>();
    final firstReply = Completer<http.Response>();
    final queries = <Map<String, String>>[];
    final service = LrclibMusicLyricsService(
        createClient: () => MockClient((request) async {
              queries.add(request.url.queryParameters);
              if (queries.length > 1) return _json([]);
              firstStarted.complete();
              return firstReply.future;
            }));
    final result = service.load(credits, 180, isCurrent: () => true);
    await firstStarted.future;
    await Future<void>.delayed(Duration.zero);
    expect(queries, [leadQuery]);
    firstReply.complete(_json([]));
    expect((await result).kind, MusicLyricsKind.unavailable);
    expect(queries, [
      leadQuery,
      songOnlyQuery,
      {...leadQuery, 'album_name': 'Example Album'},
      {...leadQuery, 'artist_name': credits.artist},
      {
        ...leadQuery,
        'artist_name': 'First Guest',
        'album_name': 'Example Album'
      },
    ]);
  });

  test('one title and artist search preserves synced lines', () async {
    var calls = 0;
    final service = LrclibMusicLyricsService(createClient: () {
      return MockClient((request) async {
        calls++;
        expect(request.url.origin, 'https://lrclib.net');
        expect(request.url.path, '/api/search');
        expect(request.followRedirects, isFalse);
        expect(request.headers.keys, unorderedEquals(['accept', 'user-agent']));
        expect(request.url.queryParameters, {
          'track_name': 'Example Song',
          'artist_name': 'Example Artist',
        });
        return _record();
      });
    });
    final lyrics = await service.load(_song, 180, isCurrent: () => true);
    expect(calls, 1);
    expect(lyrics.kind, MusicLyricsKind.synced);
    expect(lyrics.source, 'LRCLIB');
    expect(lyrics.cues.map((cue) => cue.start.inMilliseconds), [10000, 151500]);
    expect(
        lyrics.cues.map((cue) => cue.text), ['Example line', 'Example line']);
  });

  test('uses word timing only where it fits the provider cue', () async {
    final service = LrclibMusicLyricsService(
        createClient: () => MockClient((_) async => _record(changes: {
              'syncedLyrics': '[00:10]  <00:10>First <00:12>line\n'
                  ' Translation  \n'
                  '[02:31.50]<02:31.50>Last <03:00>line',
            })));
    final lyrics = await service.load(_song, 180, isCurrent: () => true);
    expect(lyrics.cues.map((cue) => cue.text), ['First line', 'Last line']);
    expect(lyrics.displayTextByCue, {0: '  First line\n Translation  '});
    expect(lyrics.wordsByCue.keys, [0]);
    expect(lyrics.wordsByCue[0]!.last.start, const Duration(seconds: 12));
  });

  test('applies the provider offset once to both cues and words', () async {
    final service = LrclibMusicLyricsService(
        createClient: () => MockClient((_) async => _record(changes: {
              'syncedLyrics': '[offset:+500]\n'
                  '[00:00.100]<00:00.100>First <00:00.400>line\n'
                  '[03:00.250]Last line',
            })));
    final lyrics = await service.load(_song, 180, isCurrent: () => true);
    expect(lyrics.kind, MusicLyricsKind.synced);
    expect(lyrics.cues.map((cue) => cue.start.inMilliseconds), [-400, 179750]);
    expect(lyrics.wordsByCue[0]!.map((word) => word.start.inMilliseconds),
        [-400, -100]);
  });

  test('malformed or conflicting offsets retain readable provider lyrics',
      () async {
    for (final offset in ['[offset:broken]', '[offset:+500]\n[offset:-500]']) {
      for (final plain in ['Provider plain text', null]) {
        final service = LrclibMusicLyricsService(
            createClient: () => MockClient((_) async => _record(changes: {
                  'syncedLyrics': '$offset\n[00:10]<00:10>First line\n'
                      '[00:20]Second line',
                  'plainLyrics': plain,
                })));
        final lyrics = await service.load(_song, 180, isCurrent: () => true);
        expect(lyrics.kind, MusicLyricsKind.plain);
        expect(lyrics.text, plain ?? 'First line\nSecond line');
        expect(lyrics.wordsByCue, isEmpty);
      }
    }
  });

  test('finds a close recording on another release among unrelated results',
      () async {
    final service = LrclibMusicLyricsService(
        createClient: () => MockClient((request) async {
              expect(request.url.path, '/api/search');
              if (request.url.queryParameters.containsKey('album_name') ||
                  !request.url.queryParameters.containsKey('artist_name')) {
                return _json([]);
              }
              expect(request.url.queryParameters, {
                'track_name': 'Example Song',
                'artist_name': 'Example Artist',
              });
              return _json([
                _recordData({'id': null}),
                _recordData({'id': 22, 'trackName': 'Example Song (Live)'}),
                _recordData({'id': 23, 'artistName': 'Example Artist Tribute'}),
                _recordData({'id': 24, 'duration': 215}),
                _recordData({
                  'albumName': 'Example Single',
                  'syncedLyrics': '[00:10.00]Single version',
                }),
              ]);
            }));
    final lyrics = await service.load(_song, 180, isCurrent: () => true);
    expect(lyrics.kind, MusicLyricsKind.synced);
    expect(lyrics.cues.single.text, 'Single version');
  });

  test('ordinary misses retry with just the cleaned song title', () async {
    for (final miss in [
      _json([]),
      http.Response('', 404),
      _record(changes: {'plainLyrics': null, 'syncedLyrics': null}),
    ]) {
      final queries = <Map<String, String>>[];
      final service = LrclibMusicLyricsService(
          createClient: () => MockClient((request) async {
                queries.add(request.url.queryParameters);
                if (queries.length == 1) return miss;
                if (queries.length > 2) return _json([]);
                return _json([
                  _recordData({
                    'id': 1,
                    'artistName': 'Wrong artist',
                    'trackName': 'Example Song (Acoustic)',
                    'duration': 180,
                  }),
                  _recordData({
                    'id': 2,
                    'artistName': 'Wrong artist',
                    'albumName': 'Other release (Live)',
                    'duration': 180,
                  }),
                  _recordData({
                    'id': 3,
                    'artistName': 'Wrong artist',
                    'albumName': 'Unrelated release',
                    'duration': 185,
                  }),
                  _recordData({
                    'id': 4,
                    'artistName': 'Wrong artist',
                    'duration': 183,
                    'instrumental': true,
                  }),
                  _recordData({
                    'id': 5,
                    'artistName': 'Example Artist Tribute',
                    'duration': 180,
                  }),
                  _recordData({
                    'id': 6,
                    'artistName': 'Original Performer',
                    'albumName': 'Original Release',
                    'duration': 181,
                    'syncedLyrics': '[00:10.00]Right recording',
                  }),
                ]);
              }));
      final lyrics = await service.load(_song, 180, isCurrent: () => true);
      expect(queries, [
        leadQuery,
        songOnlyQuery,
        {...leadQuery, 'album_name': 'Example Album'},
      ]);
      expect(lyrics.kind, MusicLyricsKind.synced);
      expect(lyrics.cues.single.text, 'Right recording');
    }
  });

  test('an absent artist starts with the song and ranks release and timing',
      () async {
    for (final reverse in [false, true]) {
      final queries = <Map<String, String>>[];
      final records = [
        _recordData({
          'id': 1,
          'duration': 180,
          'albumName': 'Other release',
          'plainLyrics': 'Different words',
          'syncedLyrics': null,
        }),
        _recordData({
          'id': 2,
          'duration': 182,
          'plainLyrics': 'Different words',
          'syncedLyrics': null,
        }),
        _recordData({
          'id': 3,
          'plainLyrics': 'Right recording',
          'syncedLyrics': null,
        }),
        _recordData({
          'id': 4,
          'plainLyrics': null,
          'syncedLyrics': '[00:10.00]Right recording',
        }),
      ];
      final service = LrclibMusicLyricsService(
          createClient: () => MockClient((request) async {
                queries.add(request.url.queryParameters);
                return _json(reverse ? records.reversed.toList() : records);
              }));
      const track = MusicMetadata(
        title: 'Example Song [Official Audio]',
        artist: '',
        album: 'Example Album',
      );
      final lyrics = await service.load(track, 180, isCurrent: () => true);
      expect(queries, [songOnlyQuery]);
      expect(lyrics.kind, MusicLyricsKind.synced);
      expect(lyrics.cues.single.text, 'Right recording');
    }
  });

  test('album refinement can replace a weaker song-only lyrics match',
      () async {
    const albumQuery = {...leadQuery, 'album_name': 'Example Album'};
    final queries = <Map<String, String>>[];
    final service = LrclibMusicLyricsService(
        createClient: () => MockClient((request) async {
              final query = request.url.queryParameters;
              queries.add(query);
              if (query.containsKey('album_name')) return _record();
              if (query.containsKey('artist_name')) return _json([]);
              return _record(changes: {
                'id': 22,
                'artistName': 'Unrelated Artist',
                'albumName': 'Other release',
                'duration': 180,
                'syncedLyrics': '[00:10.00]Wrong recording',
              });
            }));
    final lyrics = await service.load(_song, 180, isCurrent: () => true);
    expect(lyrics.cues.first.text, 'Example line');
    expect(queries, [leadQuery, songOnlyQuery, albumQuery]);
  });

  test('the song-only fallback can resolve an ambiguous first response',
      () async {
    final queries = <Map<String, String>>[];
    final service = LrclibMusicLyricsService(
        createClient: () => MockClient((request) async {
              queries.add(request.url.queryParameters);
              return _json(queries.length == 1
                  ? [
                      _recordData(
                          {'plainLyrics': 'First', 'syncedLyrics': null}),
                      _recordData({
                        'id': 22,
                        'plainLyrics': 'Second',
                        'syncedLyrics': null,
                      }),
                    ]
                  : [
                      _recordData({
                        'id': 23,
                        'duration': 180,
                        'syncedLyrics': '[00:10.00]Right recording',
                      }),
                    ]);
            }));
    final lyrics = await service.load(_song, 180, isCurrent: () => true);
    expect(queries, [leadQuery, songOnlyQuery]);
    expect(lyrics.kind, MusicLyricsKind.synced);
    expect(lyrics.cues.single.text, 'Right recording');
  });

  test('a close same-title instrumental can rule out uncredited vocals',
      () async {
    final instrumental = _recordData({
      'id': 1,
      'trackName': 'Angels',
      'artistName': 'Uppermost',
      'albumName': 'Origins (2011-2016)',
      'duration': 356,
      'instrumental': true,
      'plainLyrics': null,
      'syncedLyrics': null,
    });
    final vocal = _recordData({
      'id': 2,
      'trackName': 'Angels',
      'artistName': 'Delerium',
      'albumName': 'Mythologie',
      'duration': 357,
    });
    for (final records in [
      [instrumental, vocal],
      [vocal, instrumental],
    ]) {
      final service = LrclibMusicLyricsService(
          createClient: () => MockClient((request) async {
                expect(request.url.queryParameters['track_name'], 'Angels');
                return _json(
                    request.url.queryParameters['artist_name'] == 'Uppermost'
                        ? [instrumental]
                        : records);
              }));
      for (final (artist, album, expected) in [
        ('', '', MusicLyricsKind.unavailable),
        ('Uppermost', 'Other release', MusicLyricsKind.unavailable),
        ('Uppermost', '', MusicLyricsKind.instrumental),
        ('', 'Mythologie', MusicLyricsKind.synced),
      ]) {
        final track =
            MusicMetadata(title: 'Angels', artist: artist, album: album);
        final lyrics = await service.load(track, 357, isCurrent: () => true);
        expect(lyrics.kind, expected, reason: '$artist / $album');
      }
    }
  });

  test('song-only vocals can conflict with an instrumental by the same artist',
      () async {
    final vocal = _recordData();
    final instrumental = _recordData({
      'id': 22,
      'instrumental': true,
      'plainLyrics': null,
      'syncedLyrics': null,
    });
    for (final records in [
      [instrumental, vocal],
      [vocal, instrumental],
    ]) {
      final service = LrclibMusicLyricsService(
          createClient: () => MockClient((_) async => _json(records)));
      const track = MusicMetadata(
        title: 'Example Song',
        artist: '',
        album: 'Example Album',
      );
      final lyrics = await service.load(track, 180, isCurrent: () => true);
      expect(lyrics.kind, MusicLyricsKind.unavailable);
    }
  });

  test('unmatched artist requires close timing and unambiguous lyrics',
      () async {
    final queries = <Map<String, String>>[];
    final service = LrclibMusicLyricsService(
        createClient: () => MockClient((request) async {
              final query = request.url.queryParameters;
              queries.add(query);
              return _json(query.containsKey('artist_name')
                  ? []
                  : [
                      _recordData({
                        'artistName': 'First Artist',
                        'plainLyrics': 'First song',
                        'syncedLyrics': null,
                      }),
                      _recordData({
                        'id': 22,
                        'artistName': 'Second Artist',
                        'plainLyrics': 'Different song',
                        'syncedLyrics': null,
                      }),
                    ]);
            }));
    for (final length in [180, null]) {
      queries.clear();
      final lyrics = await service.load(_song, length, isCurrent: () => true);
      expect(lyrics.kind, MusicLyricsKind.unavailable);
      expect(queries, [
        leadQuery,
        songOnlyQuery,
        {...leadQuery, 'album_name': 'Example Album'},
      ]);
    }
  });

  test('a transport failure does not initiate a song-only fallback', () async {
    final queries = <Map<String, String>>[];
    final service = LrclibMusicLyricsService(
        createClient: () => MockClient((request) async {
              queries.add(request.url.queryParameters);
              throw http.ClientException('Unavailable provider');
            }));
    await expectLater(service.load(_song, 180, isCurrent: () => true),
        throwsA(isA<MusicLyricsRequestException>()));
    expect(queries, [leadQuery]);
  });

  test('ignores upload labels and normalizes title and artist spelling',
      () async {
    const song = MusicMetadata(
        title: 'Beyoncé — Run the World [Official Lyric Video] - 4K',
        artist: 'Beyoncé - Topic',
        album: '4');
    final service = LrclibMusicLyricsService(
        createClient: () => MockClient((request) async {
              expect(request.url.path, '/api/search');
              expect(request.url.queryParameters, {
                'track_name': 'Run the World',
                'artist_name': 'Beyoncé',
              });
              return _record(changes: {
                'trackName': 'Run the World',
                'artistName': 'Beyonce',
                'albumName': '4',
              });
            }));
    expect((await service.load(song, 180, isCurrent: () => true)).kind,
        MusicLyricsKind.synced);
  });

  test('keeps close alternate timings plain when the release matches',
      () async {
    final service = LrclibMusicLyricsService(
        createClient: () => MockClient((request) async {
              expect(request.url.path, '/api/search');
              return _json([
                _recordData({
                  'albumName': 'Other release',
                  'duration': 184,
                  'plainLyrics': 'Wrong release',
                }),
                _recordData({'duration': 184, 'plainLyrics': null}),
              ]);
            }));
    final lyrics = await service.load(_song, 180, isCurrent: () => true);
    expect(lyrics.kind, MusicLyricsKind.plain);
    expect(lyrics.text, 'Example line\nExample line');
    expect(lyrics.wordsByCue, isEmpty);
  });

  test('equally close alternate releases agree on the words or need a choice',
      () async {
    var words = 'example line!';
    final service = LrclibMusicLyricsService(
        createClient: () => MockClient((request) async {
              expect(request.url.path, '/api/search');
              return _json([
                _recordData(
                    {'albumName': 'First Single', 'syncedLyrics': null}),
                _recordData({
                  'id': 22,
                  'albumName': 'Second Single',
                  'plainLyrics': words,
                  'syncedLyrics': null,
                }),
              ]);
            }));
    expect((await service.load(_song, 180, isCurrent: () => true)).kind,
        MusicLyricsKind.plain);
    words = 'Different words';
    expect((await service.load(_song, 180, isCurrent: () => true)).kind,
        MusicLyricsKind.unavailable);
  });

  test('a tie that expands beyond the lyrics budget needs a manual choice',
      () async {
    final tags = List.filled(64, '[00:10.00]').join();
    final line = List.filled(1024, 'Repeated words').join(' ');
    final lrc = '$tags$line';
    var twoReleases = false;
    final service = LrclibMusicLyricsService(
        createClient: () => MockClient((request) async {
              expect(request.url.path, '/api/search');
              return _json([
                _recordData({
                  'albumName': 'First Single',
                  'syncedLyrics': lrc,
                  'plainLyrics': null,
                }),
                if (twoReleases)
                  _recordData({
                    'id': 22,
                    'albumName': 'Second Single',
                    'syncedLyrics': lrc,
                    'plainLyrics': null,
                  }),
              ]);
            }));
    final single = await service.load(_song, 180, isCurrent: () => true);
    expect(single.kind, MusicLyricsKind.synced);
    expect(single.cues, hasLength(64));

    twoReleases = true;
    final ambiguous = await service.load(_song, 180, isCurrent: () => true);
    expect(ambiguous.kind, MusicLyricsKind.unavailable);
  });

  test('mismatched versions and durations are unavailable', () async {
    for (final changes in [
      {'trackName': 'Example Song (Live)'},
      {'trackName': 'Example Song (Remix)'},
      {'albumName': 'Example Album (Live)'},
      {'albumName': 'Example Album - Acoustic'},
      {'albumName': 'Unrelated Album', 'duration': 183},
      {'duration': 184, 'instrumental': true},
      {'duration': 211},
    ]) {
      final service = LrclibMusicLyricsService(
          createClient: () => MockClient((request) async {
                expect(request.url.path, '/api/search');
                return _record(changes: changes);
              }));
      final result = await service.load(_song, 180, isCurrent: () => true);
      expect(result.kind, MusicLyricsKind.unavailable);
    }
  });

  test('named live performances on the same release are kept distinct',
      () async {
    const live = MusicMetadata(
      title: 'Example Song',
      artist: 'Example Artist',
      album: 'Example Album (Live in Paris)',
    );
    final service = LrclibMusicLyricsService(
        createClient: () => MockClient((_) async =>
            _record(changes: {'albumName': 'Example Album (Live in London)'})));

    final lyrics = await service.load(live, 180, isCurrent: () => true);
    expect(lyrics.kind, MusicLyricsKind.unavailable);
  });

  test('an unmatched song-only fallback can still refine by album', () async {
    final queries = <Map<String, String>>[];
    final service = LrclibMusicLyricsService(
        createClient: () => MockClient((request) async {
              expect(request.url.path, '/api/search');
              final query = request.url.queryParameters;
              queries.add(query);
              return switch (queries.length) {
                1 => _record(changes: {
                    'id': 22,
                    'albumName': 'Other release',
                    'syncedLyrics': '[00:10]Other release',
                  }),
                2 => _json([]),
                _ => _record(),
              };
            }));
    final lyrics = await service.load(_song, 180, isCurrent: () => true);
    expect(lyrics.kind, MusicLyricsKind.synced);
    expect(lyrics.cues.first.text, 'Example line');
    expect(queries, [
      leadQuery,
      songOnlyQuery,
      {...leadQuery, 'album_name': 'Example Album'},
    ]);
  });

  test('keeps plain lyrics and identifies instrumentals', () async {
    final service = LrclibMusicLyricsService(
        createClient: () => MockClient((_) async => _record()));
    expect((await service.load(_song, null, isCurrent: () => true)).text,
        'Example line');
    final instrumental = LrclibMusicLyricsService(
        createClient: () =>
            MockClient((_) async => _record(changes: {'instrumental': true})));
    expect((await instrumental.load(_song, 180, isCurrent: () => true)).kind,
        MusicLyricsKind.instrumental);
  });

  test('long playback is still compared with the returned recording', () async {
    var length = 180;
    final service = LrclibMusicLyricsService(
        createClient: () => MockClient((request) async {
              expect(request.url.path, '/api/search');
              expect(
                  request.url.queryParameters.containsKey('duration'), isFalse);
              return _record(changes: {'duration': length});
            }));
    expect((await service.load(_song, 4200, isCurrent: () => true)).kind,
        MusicLyricsKind.unavailable);
    length = 4200;
    expect((await service.load(_song, 4200, isCurrent: () => true)).kind,
        MusicLyricsKind.synced);
  });

  test('mixed malformed timing falls back to complete plain lyrics', () async {
    for (final broken in ['[00:99]Second line', '[00:15][00:99]Second line']) {
      final service = LrclibMusicLyricsService(
          createClient: () => MockClient((_) async => _record(changes: {
                'syncedLyrics': '[00:10]First line\n$broken',
                'plainLyrics': 'First line\nSecond line'
              })));
      final lyrics = await service.load(_song, 180, isCurrent: () => true);
      expect(lyrics.kind, MusicLyricsKind.plain);
      expect(lyrics.text, 'First line\nSecond line');
    }
  });

  test('large repeated lines retain every occurrence in timed and plain views',
      () async {
    final words = 'a' * 2000;
    final tags = '[00:01]' * 200;
    final service = LrclibMusicLyricsService(
        createClient: () => MockClient((_) async => _record(
            changes: {'syncedLyrics': '$tags$words', 'plainLyrics': null})));
    final timed = await service.load(_song, 180, isCurrent: () => true);
    expect(timed.kind, MusicLyricsKind.synced);
    final plain = await service.load(_song, null, isCurrent: () => true);
    expect(plain.kind, MusicLyricsKind.plain);
    expect(plain.text, isNull);
    for (final result in [timed, plain]) {
      expect(result.cues, hasLength(200));
      expect(result.cues.map((cue) => cue.text), everyElement(words));
    }
  });

  test('malformed records report a retryable provider failure', () async {
    for (final payload in [
      _recordData(),
      for (final changes in [
        {'id': null},
        {'trackName': ''},
        {'artistName': 123},
        {'duration': '180'},
        {'instrumental': 'false'},
      ])
        [_recordData(changes)],
    ]) {
      final service = LrclibMusicLyricsService(
          createClient: () => MockClient((_) async => _json(payload)));
      await expectLater(service.load(_song, 180, isCurrent: () => true),
          throwsA(isA<MusicLyricsRequestException>()));
    }
  });

  test('disabled or stale sessions never start a lookup or display a result',
      () async {
    var calls = 0;
    var active = false;
    final service = LrclibMusicLyricsService(createClient: () {
      return MockClient((_) async {
        calls++;
        active = false;
        return _record();
      });
    });
    expect((await service.load(_song, 180, isCurrent: () => active)).kind,
        MusicLyricsKind.unavailable);
    expect(calls, 0);
    active = true;
    expect((await service.load(_song, 180, isCurrent: () => active)).kind,
        MusicLyricsKind.unavailable);
    expect(calls, 1);
  });

  test('retiring a held lookup lets the next current song request lyrics',
      () async {
    final firstResponse = Completer<http.Response>();
    final firstStarted = Completer<void>();
    final retired = Completer<void>();
    final skipped = Completer<void>();
    var calls = 0;
    final service = LrclibMusicLyricsService(
        createClient: () => MockClient((_) async {
              calls++;
              if (calls == 1) {
                firstStarted.complete();
                return firstResponse.future;
              }
              return _record();
            }));

    final first = service.load(_song, 180,
        isCurrent: () => !retired.isCompleted, retired: retired.future);
    await firstStarted.future;
    final superseded = service.load(_song, 180,
        isCurrent: () => !skipped.isCompleted, retired: skipped.future);
    final next = service.load(_song, 180,
        isCurrent: () => true, retired: Completer<void>().future);
    expect(calls, 1);
    skipped.complete();
    retired.complete();
    expect((await first).kind, MusicLyricsKind.unavailable);
    expect((await superseded).kind, MusicLyricsKind.unavailable);
    expect((await next).kind, MusicLyricsKind.synced);
    expect(calls, 2);
    firstResponse.complete(_record());
  });

  test('429 respects provider cooldown and 404 is a normal miss', () async {
    var now = DateTime(2026, 11, 18);
    var calls = 0;
    final service = LrclibMusicLyricsService(
        now: () => now,
        createClient: () => MockClient((_) async {
              calls++;
              return calls == 1
                  ? http.Response('', 429, headers: {'retry-after': '10'})
                  : http.Response('', 404);
            }));
    final failed = throwsA(isA<MusicLyricsRequestException>());
    await expectLater(service.load(_song, 180, isCurrent: () => true), failed);
    await expectLater(service.load(_song, 180, isCurrent: () => true), failed);
    expect(calls, 1);
    now = now.add(const Duration(seconds: 10));
    final missing = await service.load(_song, 180, isCurrent: () => true);
    expect(missing.kind, MusicLyricsKind.unavailable);
    expect(calls, 4);
  });

  for (final lateDelay in [5, 60]) {
    test('late retired response preserves the longer cooldown ($lateDelay s)',
        () async {
      var now = DateTime.utc(2026, 11, 18);
      final started = Completer<void>();
      final retired = Completer<void>();
      final late = Completer<http.Response>();
      var calls = 0;
      final service = LrclibMusicLyricsService(
        now: () => now,
        createClient: () => MockClient((_) async {
          if (++calls == 1) {
            started.complete();
            return late.future;
          }
          if (calls == 2) {
            return http.Response('', 429, headers: {'retry-after': '30'});
          }
          return _record();
        }),
      );
      final previous = service.load(_song, 180,
          isCurrent: () => true, retired: retired.future);
      await started.future;
      retired.complete();
      expect((await previous).kind, MusicLyricsKind.unavailable);
      Future<MusicLyrics> lookup() =>
          service.load(_song, 180, isCurrent: () => true);
      final failed = throwsA(isA<MusicLyricsRequestException>());
      await expectLater(lookup(), failed);
      late.complete(
          http.Response('', 503, headers: {'retry-after': '$lateDelay'}));
      await Future<void>.delayed(Duration.zero);

      now = now.add(Duration(seconds: lateDelay < 30 ? lateDelay : 30));
      await expectLater(lookup(), failed);
      expect(calls, 2);
      now = now.add(Duration(seconds: (lateDelay - 30).abs()));
      expect((await lookup()).kind, MusicLyricsKind.synced);
      expect(calls, 3);
    });
  }

  test('closing the reader during its first search prevents the fallback',
      () async {
    final started = Completer<void>();
    final response = Completer<http.Response>();
    final retired = Completer<void>();
    var calls = 0;
    final service = LrclibMusicLyricsService(
        createClient: () => MockClient((_) async {
              if (++calls > 1) return _json([]);
              started.complete();
              return response.future;
            }));
    final result = service.load(_song, 180,
        isCurrent: () => true, retired: retired.future);
    await started.future;
    retired.complete();
    response.complete(http.Response('', 404));
    expect((await result).kind, MusicLyricsKind.unavailable);
    expect(calls, 1);
  });

  test('an invalid Retry-After still suppresses immediate retries', () async {
    var calls = 0;
    final service = LrclibMusicLyricsService(
        createClient: () => MockClient((_) async {
              calls++;
              return http.Response('', 503, headers: {'retry-after': 'soon'});
            }));
    for (var attempt = 0; attempt < 2; attempt++) {
      await expectLater(service.load(_song, 180, isCurrent: () => true),
          throwsA(isA<MusicLyricsRequestException>()));
    }
    expect(calls, 1);
  });

  test('manual search returns preview-ready alternatives with their metadata',
      () async {
    final service = LrclibMusicLyricsService(
        createClient: () => MockClient((request) async {
              expect(request.url.origin, 'https://lrclib.net');
              expect(request.url.path, '/api/search');
              expect(request.followRedirects, isFalse);
              expect(request.headers.keys,
                  unorderedEquals(['accept', 'user-agent']));
              expect(request.url.queryParameters, {
                'track_name': 'Changed Title',
                'artist_name': 'Changed Artist',
              });
              return _json([
                _recordData(),
                _recordData({
                  'id': 22,
                  'trackName': 'Example Song (Live)',
                  'albumName': 'Live Album',
                  'duration': 186.5,
                  'plainLyrics': null,
                }),
                _recordData({'id': 23, 'instrumental': true}),
              ]);
            }));
    final matches = await service.search(
      trackName: ' Changed  Title ',
      artistName: 'Changed Artist',
      albumName: '',
      durationSeconds: 180,
      isCurrent: () => true,
    );
    expect(matches.map((match) => match.id), [21, 22, 23]);
    expect(matches.first.lyrics.kind, MusicLyricsKind.synced);
    final alternate = matches[1];
    expect(alternate.trackName, 'Example Song (Live)');
    expect(alternate.artistName, 'Example Artist');
    expect(alternate.albumName, 'Live Album');
    expect(alternate.duration, const Duration(milliseconds: 186500));
    expect(alternate.lyrics.kind, MusicLyricsKind.plain);
    expect(alternate.lyrics.text, 'Example line\nExample line');
    expect(alternate.lyrics.source, 'LRCLIB');
    expect(matches[2].lyrics.kind, MusicLyricsKind.instrumental);
  });

  test('manual search bounds and deduplicates usable records', () async {
    final service = LrclibMusicLyricsService(
        createClient: () => MockClient((request) async {
              expect(request.url.queryParameters, {
                'track_name': 'Example Song',
                'album_name': 'Example Album',
              });
              return _json([
                _recordData({'id': null}),
                _recordData(
                    {'id': 1, 'syncedLyrics': null, 'plainLyrics': null}),
                _recordData({'id': 2, 'duration': 1e100}),
                _recordData(),
                _recordData(),
                for (var id = 30; id < 60; id++) _recordData({'id': id}),
              ]);
            }));
    final matches = await service.search(
      trackName: 'Example Song',
      artistName: '',
      albumName: 'Example Album',
      durationSeconds: null,
      isCurrent: () => true,
    );
    expect(matches.map((match) => match.id),
        [21, ...List.generate(15, (i) => i + 30)]);
    expect(matches.every((match) => match.lyrics.kind == MusicLyricsKind.plain),
        isTrue);
  });

  test('manual search adds album after a lead and song miss', () async {
    final queries = <Map<String, String>>[];
    final service = LrclibMusicLyricsService(
        createClient: () => MockClient((request) async {
              queries.add(request.url.queryParameters);
              return _json(queries.length == 1 ? [] : [_recordData()]);
            }));
    final matches = await service.search(
      trackName: 'Example Song [Official Video]',
      artistName: 'Example Artist - Topic',
      albumName: 'Example Compilation',
      durationSeconds: 180,
      isCurrent: () => true,
    );
    expect(matches.single.id, 21);
    const song = {
      'track_name': 'Example Song',
      'artist_name': 'Example Artist'
    };
    expect(queries, [
      song,
      {...song, 'album_name': 'Example Compilation'},
    ]);
  });

  test('manual search ranks recordings across album and credit lookups',
      () async {
    const track = MusicMetadata(
      title: 'Example Song',
      artist: 'Lead, Guest',
      artistCredits: [
        MusicArtistCredit(name: 'Lead', id: 'private-channel-a'),
        MusicArtistCredit(name: 'Guest', id: 'private-channel-b'),
      ],
      album: 'Example Album',
    );
    final queries = <Map<String, String>>[];
    final lead = _recordData({'id': 1, 'artistName': 'Lead'});
    final service = LrclibMusicLyricsService(
        createClient: () => MockClient((request) async {
              queries.add(request.url.queryParameters);
              return _json(switch (queries.length) {
                1 => [
                    _recordData({'id': 2, 'artistName': 'A cover band'}),
                    _recordData(
                        {'id': 3, 'artistName': 'Lead', 'duration': 225}),
                    _recordData({
                      'id': 4,
                      'artistName': 'Lead',
                      'albumName': 'Compilation'
                    }),
                  ],
                2 => [lead],
                3 => [lead],
                _ => [
                    lead,
                    _recordData({'id': 5, 'artistName': 'Lead feat. Guest'}),
                    _recordData({'id': 6, 'artistName': 'Guest'}),
                  ],
              });
            }));
    final matches = await service.search(
      trackName: track.title,
      artistName: track.artist,
      albumName: track.album!,
      durationSeconds: 180,
      originalTrack: track,
      isCurrent: () => true,
    );
    expect(queries, [
      {'track_name': 'Example Song', 'artist_name': 'Lead'},
      {
        'track_name': 'Example Song',
        'artist_name': 'Lead',
        'album_name': 'Example Album'
      },
      {'track_name': 'Example Song', 'artist_name': 'Lead, Guest'},
      {
        'track_name': 'Example Song',
        'artist_name': 'Guest',
        'album_name': 'Example Album'
      },
    ]);
    expect(matches.map((match) => match.id), [5, 1, 4, 3, 6, 2]);
    expect(matches.first.lyrics.kind, MusicLyricsKind.synced);
    expect(matches.firstWhere((match) => match.id == 3).lyrics.kind,
        MusicLyricsKind.plain);
  });

  test('manual artist edits and clearing override the original credits',
      () async {
    const original = MusicMetadata(
      title: 'Original title',
      artist: 'Lead, Guest',
      artistCredits: [
        MusicArtistCredit(name: 'Lead'),
        MusicArtistCredit(name: 'Guest')
      ],
      album: 'Original album',
    );
    final queries = <Map<String, String>>[];
    final service = LrclibMusicLyricsService(
        createClient: () => MockClient((request) async {
              queries.add(request.url.queryParameters);
              return _json([]);
            }));
    for (final artist in ['Edited artist', '']) {
      await service.search(
        trackName: 'Edited title',
        artistName: artist,
        albumName: 'Edited album',
        durationSeconds: null,
        originalTrack: original,
        isCurrent: () => true,
      );
    }
    expect(queries, [
      {'track_name': 'Edited title', 'artist_name': 'Edited artist'},
      {
        'track_name': 'Edited title',
        'artist_name': 'Edited artist',
        'album_name': 'Edited album'
      },
      {'track_name': 'Edited title', 'album_name': 'Edited album'},
    ]);
  });

  test('manual search returns earlier choices after a refinement error',
      () async {
    var calls = 0;
    final service = LrclibMusicLyricsService(
        createClient: () => MockClient((request) async => ++calls == 1
            ? _json([
                _recordData({'albumName': 'Compilation'})
              ])
            : http.Response('', 503)));
    final matches = await service.search(
      trackName: 'Example Song',
      artistName: 'Example Artist',
      albumName: 'Example Album',
      durationSeconds: 180,
      isCurrent: () => true,
    );
    expect(calls, 2);
    expect(matches.single.id, 21);
  });

  test('manual search suppresses stale responses and sends only valid queries',
      () async {
    var active = false;
    var calls = 0;
    final service = LrclibMusicLyricsService(
        createClient: () => MockClient((_) async {
              calls++;
              active = false;
              return _json([_recordData()]);
            }));
    Future<void> expectEmpty(String title) async {
      expect(
          await service.search(
            trackName: title,
            artistName: '',
            albumName: '',
            durationSeconds: 180,
            isCurrent: () => active,
          ),
          isEmpty);
    }

    await expectEmpty('Example Song');
    active = true;
    await expectEmpty('a' * 321);
    expect(calls, 0);
    await expectEmpty('Example Song');
    expect(calls, 1);
  });

  test('manual and automatic lookups share provider cooldown', () async {
    var calls = 0;
    final service = LrclibMusicLyricsService(
        createClient: () => MockClient((_) async {
              calls++;
              return http.Response('', 429, headers: {'retry-after': '10'});
            }));
    final failed = throwsA(isA<MusicLyricsRequestException>());
    await expectLater(
        service.search(
          trackName: 'Example Song',
          artistName: 'Example Artist',
          albumName: '',
          durationSeconds: 180,
          isCurrent: () => true,
        ),
        failed);
    await expectLater(service.load(_song, 180, isCurrent: () => true), failed);
    expect(calls, 1);
  });
}
