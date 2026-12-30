import 'dart:async';
import 'dart:convert';

import 'package:clipious/globals.dart';
import 'package:clipious/playlists/models/playlist.dart';
import 'package:clipious/playlists/models/playlist_reference.dart';
import 'package:clipious/playlists/services/playlist_load_session.dart';
import 'package:clipious/service.dart';
import 'package:clipious/settings/models/db/server.dart';
import 'package:clipious/settings/models/db/settings.dart';
import 'package:clipious/utils/interfaces/db.dart';
import 'package:clipious/utils/sembast_sqflite_database.dart';
import 'package:clipious/videos/models/video.dart';
import 'package:clipious/videos/models/dearrow.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';

class _Pages extends Service {
  final requests = <({int page, Server? server, bool private})>[];
  final responses = <Completer<Playlist>>[];

  Future<Playlist> _request(int? page, Server? server, bool private) {
    requests.add((page: page ?? 1, server: server, private: private));
    final response = Completer<Playlist>();
    responses.add(response);
    return response.future;
  }

  @override
  Future<Playlist> getPublicPlaylists(String playlistId,
          {int? page,
          bool saveLastSeen = true,
          Server? serverOverride,
          bool enrichResults = true}) =>
      _request(page, serverOverride, false);

  @override
  Future<Playlist> getUserPlaylist(String playlistId,
          {int? page, Server? serverOverride}) =>
      _request(page, serverOverride, true);
}

class _BrandingRequests extends Service {
  final ids = <String>[];

  @override
  Future<DeArrow?> getDeArrow(String videoId) async {
    ids.add(videoId);
    return null;
  }
}

class _DelayedSourceDb implements IDbClient {
  final IDbClient delegate;
  final captures = <Completer<Server>>[];

  _DelayedSourceDb(this.delegate);

  @override
  String get profileId => delegate.profileId;

  @override
  IDbClient forProfile(String id) => this;

  @override
  Server? getAccount(String accountId) => delegate.getAccount(accountId);

  @override
  Future<Server> getCurrentlySelectedServer() {
    final response = Completer<Server>();
    captures.add(response);
    return response.future;
  }

  @override
  dynamic noSuchMethod(Invocation invocation) => throw UnimplementedError();
}

Future<void> _until(bool Function() condition) async {
  for (var i = 0; i < 50 && !condition(); i++) {
    await Future<void>.delayed(Duration.zero);
  }
  expect(condition(), isTrue);
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  const original = Server(url: 'https://first.example', id: 'original');
  const initial = Playlist(
      title: 'Collection',
      playlistId: 'PLtest',
      author: 'Creator',
      videoCount: 4,
      videos: [Video(videoId: 'a', index: 0)]);
  late _Pages pages;
  late List<PlaylistLoadSession> sessions;

  setUp(() async {
    db = await SembastSqfDb.createInMemory();
    await db.upsertServer(original);
    pages = _Pages();
    sessions = [];
  });

  tearDown(() async {
    for (final session in sessions) {
      session.release();
      session.release();
    }
    await db.close();
  });

  PlaylistLoadSession open(
      {Playlist playlist = initial, PlaylistReference? reference}) {
    final session = PlaylistLoadSession(
        playlist: playlist,
        database: db,
        reference: reference,
        playlistService: pages);
    sessions.add(session);
    session.retain();
    return session;
  }

  test(
      'one malformed detail row keeps both playable copies and advances to the next page',
      () async {
    const source = Server(
        id: 'owned',
        url: 'https://owned.example',
        authToken: 'fixture',
        inUse: true);
    const id = 'IVPowned';
    const header = Playlist(
        title: 'Collection',
        playlistId: id,
        author: 'Owner',
        type: invidiousPlaylist,
        videoCount: 4);
    await db.useServer(source);
    final requested = <String?>[];
    final transport = MockClient((request) async {
      expect(request.url.path, '/api/v1/auth/playlists/$id');
      final page = request.url.queryParameters['page'];
      requested.add(page);
      final rows = switch (page) {
        '1' => [
            {'videoId': 'same', 'title': 'One copy', 'indexId': 'first'},
            {'title': 'Deleted entry'},
            {'videoId': 'same', 'title': 'Another copy', 'indexId': 'second'},
          ],
        '2' => [
            {'videoId': 'last', 'title': 'Next page', 'indexId': 'third'}
          ],
        _ => fail('Unexpected request for page $page'),
      };
      return http.Response(
          jsonEncode({...header.toJson(), 'videos': rows}), 200);
    });
    addTearDown(transport.close);
    final api = Service(httpClient: transport);
    final session = PlaylistLoadSession(
        playlist: header,
        database: db,
        reference: PlaylistReference.forPlaylist(header, db, server: source),
        playlistService: api);
    sessions.add(session);
    final finished = session.changes.firstWhere((state) => !state.loading);
    session.retain();
    await finished;
    expect(session.error, isNull);
    expect(session.complete, isTrue);
    expect(session.videos.map((v) => v.indexId), ['first', 'second', 'third']);
    expect(session.videos.map((v) => v.queueEntryId).toSet(), hasLength(3));
    expect(
        session.videos
            .every((v) => v.watchSource?.accountId == source.accountId),
        isTrue);
    expect(requested, ['1', '2']);
    // Reconciling an interrupted server copy still requires an exact list.
    await expectLater(
        api.getServerPlaylist(id, page: 1, serverOverride: source),
        throwsA(isA<TypeError>()));
  });

  for (final overlap in [
    'visible and hidden',
    'hidden only',
    'lookback only'
  ]) {
    test('filtered playlist overlap keeps the last occurrence ($overlap)',
        () async {
      const account = Server(
          id: 'owned',
          url: 'https://owned.example',
          authToken: 'fixture',
          inUse: true);
      await db.useServer(account);
      final header = initial.copyWith(
          playlistId: 'IVPtest',
          videoCount: 7,
          type: invidiousPlaylist,
          videos: []);
      final requested = <int>[];
      final transport = MockClient((request) async {
        final page = int.parse(request.url.queryParameters['page']!);
        requested.add(page);
        final indices = switch (page) {
          1 => overlap == 'hidden only' ? [0, 1] : [0, 1, 2, 3, 4],
          2 => overlap == 'lookback only' ? [2, 3, 4] : [1, 2, 3, 4, 5],
          3 => overlap == 'lookback only' ? [5, 6] : [6],
          _ => fail('Unexpected request for page $page'),
        };
        return http.Response(
            jsonEncode({
              ...header.toJson(),
              'videos': [
                for (final index in indices)
                  if (index == 1)
                    {'title': 'Deleted entry'}
                  else
                    {
                      'videoId': 'same',
                      'index': index,
                      'title': index == 3
                          ? Video.privatePlaceholderTitle
                          : 'Copy $index'
                    },
              ],
            }),
            200);
      });
      addTearDown(transport.close);
      final session = PlaylistLoadSession(
          playlist: header,
          database: db,
          reference: PlaylistReference.forPlaylist(header, db, server: account),
          playlistService: Service(httpClient: transport));
      sessions.add(session);
      final finished = session.changes.firstWhere((state) => !state.loading);
      session.retain();
      await finished;
      expect(session.error, isNull);
      expect(session.videos.map((v) => v.index), [0, 2, 4, 5, 6]);
      expect(session.complete, isTrue);
      expect(requested, [1, 2, 3]);
    });
  }

  test('fully hidden pages allow a terminal check but bound a stuck server',
      () async {
    final session = open();
    final hidden = initial.copyWith(videos: [], removedByFilter: 2);
    for (var i = 0; i < 3; i++) {
      await _until(() => pages.requests.length == i + 1);
      pages.responses[i].complete(hidden);
    }
    await _until(() => !session.loading || pages.requests.length > 3);
    expect(session.error, isA<StateError>());
    expect(session.complete, isFalse);
    expect(session.videos, isEmpty);

    final retry = session.retry();
    await _until(() => pages.requests.length == 4);
    expect(pages.requests.last.page, 3);
    pages.responses.last.complete(initial.copyWith(videos: []));
    await retry;
    expect(session.complete, isTrue);
    expect(session.error, isNull);
  });

  test('playlist pages filter members without waiting for optional branding',
      () async {
    final previousService = service;
    final branding = _BrandingRequests();
    service = branding;
    addTearDown(() => service = previousService);
    await db.saveSetting(SettingsValue(dearrowSettingName, 'true'));
    final account = original.copyWith(authToken: 'fixture', inUse: true);
    await db.useServer(account);
    final transport = MockClient((request) async {
      final id = request.url.pathSegments.last;
      return http.Response(
          jsonEncode({
            ...initial.copyWith(playlistId: id).toJson(),
            'videos': [
              {'videoId': 'first', 'title': 'First', 'isListed': true},
              {'videoId': 'skipped', 'title': Video.privatePlaceholderTitle},
              {'videoId': 'second', 'title': 'Second', 'isListed': false},
            ],
          }),
          200);
    });
    addTearDown(transport.close);
    final api = Service(httpClient: transport);
    for (final playlist in [
      await api.getPublicPlaylists('PLtest',
          serverOverride: account, saveLastSeen: false),
      await api.getUserPlaylist('IVPtest', serverOverride: account),
    ]) {
      expect(playlist.videos.map((v) => v.videoId), ['first', 'second']);
      expect(playlist.removedByFilter, 1);
    }
    expect(branding.ids, isEmpty);
  });

  test('public detail distinguishes unreadable, mixed and empty member pages',
      () async {
    final replies = [
      [
        null,
        {'title': 'Unavailable'}
      ],
      [
        {'videoId': 'same', 'title': 'First copy', 'index': 0},
        null,
        {'videoId': 'same', 'title': 'Second copy', 'index': 2},
      ],
      [],
    ];
    final transport = MockClient((request) async => http.Response(
        jsonEncode({
          ...initial.toJson(),
          'videos': replies.removeAt(0),
        }),
        200));
    addTearDown(transport.close);
    final api = Service(httpClient: transport);
    Future<Playlist> read(int page) =>
        api.getPublicPlaylists(initial.playlistId,
            serverOverride: original, page: page, saveLastSeen: false);
    await expectLater(read(1), throwsFormatException);
    final recovered = await read(1);
    expect(recovered.videos.map((video) => video.index), [0, 2]);
    expect(recovered.removedByFilter, 1);
    final empty = await read(2);
    expect(empty.videos, isEmpty);
    expect(empty.removedByFilter, 0);
  });

  test('paging retains repeated uploads and exact account across a switch',
      () async {
    final session = open();
    await _until(() => pages.requests.length == 1);
    await db.upsertServer(
        const Server(url: 'https://second.example', id: 'second'));
    await db.useServer(db.getAccount('second')!);
    await db
        .upsertServer(original.copyWith(customHeaders: {'X-Test': 'updated'}));
    pages.responses[0].complete(initial.copyWith(videos: [
      const Video(videoId: 'a', index: 0),
      const Video(videoId: 'b', index: 1),
    ]));
    await _until(() => pages.requests.length == 2);
    pages.responses[1].complete(initial.copyWith(videos: [
      const Video(videoId: 'a', index: 2),
      const Video(videoId: 'b', index: 3),
    ]));
    await _until(() => session.complete && !session.loading);
    expect(session.videos.map((v) => v.videoId), ['a', 'b', 'a', 'b']);
    expect(session.videos.map((v) => v.queueEntryId).toSet(), hasLength(4));
    expect(pages.requests.map((r) => r.server?.accountId),
        ['original', 'original']);
    expect(pages.requests.map((r) => r.page), [1, 2]);
    expect(pages.requests.last.server?.customHeaders['X-Test'], 'updated');
  });

  test('page failure preserves loaded entries and retries the failed page',
      () async {
    final session = open();
    await _until(() => pages.requests.length == 1);
    pages.responses[0].complete(initial.copyWith(videos: [
      const Video(videoId: 'a', index: 0),
      const Video(videoId: 'b', index: 1),
    ]));
    await _until(() => pages.requests.length == 2);
    pages.responses[1].completeError(StateError('offline'));
    await _until(() => session.error != null && !session.loading);
    expect(session.complete, isFalse);
    expect(session.videos, hasLength(2));
    final retry = session.retry();
    await _until(() => pages.requests.length == 3);
    expect(pages.requests.last.page, 2);
    pages.responses[2].complete(initial.copyWith(videos: [
      const Video(videoId: 'c', index: 2),
      const Video(videoId: 'd', index: 3),
    ]));
    await retry;
    expect(session.error, isNull);
    expect(session.complete, isTrue);
    expect(session.videos, hasLength(4));
  });

  test('a server bookmark takes visibility from the public detail page',
      () async {
    final bookmark = initial.copyWith(type: invidiousPlaylist, videos: []);
    final session = open(
        playlist: bookmark,
        reference:
            PlaylistReference.forPlaylist(bookmark, db, server: original));
    await _until(() => pages.requests.isNotEmpty);
    expect(pages.requests.single.private, isFalse);
    expect(session.hasPlayableSnapshot, isFalse);
    pages.responses.single.complete(initial.copyWith(videoCount: 3, videos: [
      const Video(videoId: 'ABCDEFGHIJK', isListed: true),
      const Video(videoId: 'LMNOPQRSTUV'),
      const Video(videoId: 'WXYZABCDEFG', isListed: false),
    ]));
    await _until(() => session.complete && !session.loading);
    expect(session.isSourceRestricted, isFalse);
    expect(session.videos.first.canRoutePublicly, isTrue);
    expect(session.videos[1].watchSource?.isProvisionalPlaylistOrigin, isTrue);
    expect(
        session.videos.last.watchSource?.isProvisionalPlaylistOrigin, isFalse);
    expect(session.videos.last.canRoutePublicly, isFalse);
  });

  test('private playlist entries stay bound across an account switch',
      () async {
    final private =
        initial.copyWith(playlistId: 'IVPprivate', type: invidiousPlaylist);
    final session = open(playlist: private);
    await _until(() => pages.requests.length == 1);
    const another = Server(url: 'https://first.example', id: 'another');
    await db.upsertServer(another);
    await db.useServer(another);
    pages.responses[0].complete(private.copyWith(videoCount: 2, videos: [
      const Video(videoId: 'ABCDEFGHIJK', isListed: true),
      const Video(videoId: 'LMNOPQRSTUV'),
    ]));
    await _until(() => session.complete && !session.loading);
    expect(pages.requests.single.server?.accountId, original.accountId);
    expect(
        session.videos.map((entry) => entry.canRoutePublicly), [false, false]);
    expect(
        session.videos
            .map((entry) => entry.watchSource?.resolve(db)?.accountId),
        [original.accountId, original.accountId]);
  });

  for (final (listed, type, canRoutePublicly) in [
    (true, youtubePlaylist, true),
    (null, youtubePlaylist, true),
    (false, youtubePlaylist, false),
    (null, invidiousPlaylist, false),
  ]) {
    test('playlist member visibility with collection $type, isListed=$listed',
        () async {
      final session = open();
      await _until(() => pages.requests.length == 1);
      expect(pages.requests.single.private, isFalse);
      pages.responses[0].complete(initial.copyWith(
        isListed: listed,
        type: type,
        videoCount: 3,
        videos: [
          const Video(videoId: 'ABCDEFGHIJK', isListed: true),
          const Video(videoId: 'LMNOPQRSTUV', isListed: false),
          const Video(videoId: 'WXYZABCDEFG'),
        ],
      ));
      await _until(() => session.complete && !session.loading);
      expect(session.videos.map((entry) => entry.canRoutePublicly),
          [canRoutePublicly, false, false]);
      expect(
          session.videos
              .map((entry) => entry.watchSource?.resolve(db)?.accountId),
          [
            canRoutePublicly ? null : original.accountId,
            original.accountId,
            original.accountId,
          ]);
    });
  }

  test('repeated pages stop with retryable error instead of an infinite queue',
      () async {
    final session = open();
    await _until(() => pages.requests.length == 1);
    final repeated = initial.copyWith(videos: [
      const Video(videoId: 'a'),
      const Video(videoId: 'a'),
    ]);
    pages.responses[0].complete(repeated);
    await _until(() => pages.requests.length == 2);
    pages.responses[1].complete(repeated);
    await _until(() => session.error != null && !session.loading);
    expect(session.videos, hasLength(2));
    expect(session.videos.map((v) => v.queueEntryId).toSet(), hasLength(2));
    expect(pages.requests, hasLength(2));
    expect(session.complete, isFalse);
  });

  test('player retention keeps paging alive after the screen releases',
      () async {
    final session = open();
    session.retain();
    await _until(() => pages.requests.length == 1);
    session.release();
    pages.responses[0].complete(initial.copyWith(videos: [
      const Video(videoId: 'a', index: 0),
      const Video(videoId: 'b', index: 1),
    ]));
    await _until(() => pages.requests.length == 2);
    session.release();
    pages.responses[1].complete(initial.copyWith(videos: [
      const Video(videoId: 'c', index: 2),
      const Video(videoId: 'd', index: 3),
    ]));
    await Future<void>.delayed(Duration.zero);
    expect(session.videos, hasLength(2));
    expect(pages.requests, hasLength(2));
  });

  test('profile switch rejects a pending page even with the mutable root db',
      () async {
    final session = open();
    await _until(() => pages.requests.length == 1);
    final other = await db.createProfile('Other');
    await db.useProfile(other.id);
    pages.responses[0].complete(initial.copyWith(videos: [
      const Video(videoId: 'a', index: 0),
      const Video(videoId: 'b', index: 1),
    ]));
    await Future<void>.delayed(Duration.zero);
    expect(session.videos, hasLength(1));
    expect(pages.requests, hasLength(1));
  });

  test('saved previews force a fresh read even when count appears complete',
      () async {
    final cached = initial.copyWith(videoCount: 1);
    final session = open(
        playlist: cached, reference: PlaylistReference.forPlaylist(cached, db));
    await _until(() => pages.requests.length == 1);
    expect(session.hasPlayableSnapshot, isFalse);
    pages.responses[0].complete(cached.copyWith(
        title: 'Updated title',
        videos: [const Video(videoId: 'new', index: 0)]));
    await _until(() => session.complete && !session.loading);
    expect(session.playlist.title, 'Updated title');
    expect(session.videos.single.videoId, 'new');
    expect(session.hasPlayableSnapshot, isTrue);
  });

  test('refresh ignores the old pending page and replaces the visible snapshot',
      () async {
    final session = open();
    await _until(() => pages.requests.length == 1);
    final refreshed = session.refresh();
    await _until(() => pages.requests.length == 2);
    pages.responses[0].complete(initial.copyWith(videoCount: 1));
    pages.responses[1].complete(initial.copyWith(
        videoCount: 1, videos: [const Video(videoId: 'fresh', index: 0)]));
    await refreshed;
    expect(session.videos.single.videoId, 'fresh');
    expect(session.complete, isTrue);
  });

  test('a stale source lookup cannot change the refreshed paging account',
      () async {
    const other = Server(url: 'https://second.example', id: 'second');
    await db.upsertServer(other);
    final delayed = _DelayedSourceDb(db.forProfile(db.profileId));
    final private =
        initial.copyWith(playlistId: 'IVPprivate', type: invidiousPlaylist);
    final session = PlaylistLoadSession(
        playlist: private, database: delayed, playlistService: pages);
    sessions.add(session);
    session.retain();
    await _until(() => delayed.captures.length == 1);
    final refreshing = session.refresh();
    await _until(() => delayed.captures.length == 2);
    delayed.captures[1].complete(other);
    await _until(() => pages.requests.length == 1);
    delayed.captures[0].complete(original);
    await Future<void>.delayed(Duration.zero);
    pages.responses[0].complete(private.copyWith(videos: [
      const Video(videoId: 'a', index: 0),
      const Video(videoId: 'b', index: 1),
    ]));
    await _until(() => pages.requests.length == 2);
    pages.responses[1].complete(private.copyWith(videos: [
      const Video(videoId: 'c', index: 2),
      const Video(videoId: 'd', index: 3),
    ]));
    await refreshing;
    expect(session.reference?.accountId, other.accountId);
    expect(pages.requests.map((request) => request.server?.accountId),
        [other.accountId, other.accountId]);
    expect(session.complete, isTrue);
  });

  test('a response for another playlist cannot redirect subsequent pages',
      () async {
    final session = open();
    await _until(() => pages.requests.length == 1);
    pages.responses[0].complete(initial.copyWith(
        playlistId: 'PLwrong', videos: [const Video(videoId: 'wrong')]));
    await _until(() => session.error != null && !session.loading);
    expect(session.playlist.playlistId, initial.playlistId);
    expect(session.videos.single.videoId, 'a');
    expect(pages.requests, hasLength(1));
    expect(session.complete, isFalse);

    final retrying = session.retry();
    await _until(() => pages.requests.length == 2);
    pages.responses[1].complete(initial.copyWith(videoCount: 1));
    await retrying;
    expect(session.complete, isTrue);
    expect(session.error, isNull);
  });
}
