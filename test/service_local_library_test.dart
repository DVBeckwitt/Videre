import 'dart:async';
import 'dart:convert';

import 'package:clipious/globals.dart';
import 'package:clipious/network/gateway_session_bridge.dart';
import 'package:clipious/network/nerdvpn_access.dart';
import 'package:clipious/playlists/models/playlist.dart';
import 'package:clipious/playlists/models/playlist_reference.dart';
import 'package:clipious/playlists/states/playlist.dart';
import 'package:clipious/playlists/states/playlist_list.dart';
import 'package:clipious/player/states/player.dart';
import 'package:clipious/player/models/backend_playback.dart';
import 'package:clipious/player/models/playback_session.dart';
import 'package:clipious/service.dart';
import 'package:clipious/settings/models/db/app_logs.dart';
import 'package:clipious/settings/models/db/server.dart';
import 'package:clipious/settings/models/db/settings.dart';
import 'package:clipious/settings/models/db/video_filter.dart';
import 'package:clipious/utils/sembast_sqflite_database.dart';
import 'package:clipious/utils/interfaces/db.dart';
import 'package:clipious/utils/models/paginated_list.dart';
import 'package:clipious/utils/states/item_list.dart';
import 'package:clipious/videos/models/db/history_video_cache.dart';
import 'package:clipious/videos/models/db/progress.dart';
import 'package:clipious/videos/models/video.dart';
import 'package:clipious/videos/models/music_metadata.dart';
import 'package:clipious/videos/models/watch_video_selection.dart';
import 'package:clipious/videos/states/add_to_playlist.dart';
import 'package:clipious/videos/states/history.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';

void main() {
  late MockClient client;
  late Service library;
  final requests = <http.Request>[];

  setUp(() async {
    db = await SembastSqfDb.createInMemory();
    requests.clear();
    client = MockClient((request) async {
      requests.add(request);
      throw StateError('Local library requested ${request.url}');
    });
    service = library = Service(httpClient: client);
  });

  tearDown(() async {
    // Even a swallowed network error would leak local library activity.
    expect(requests, isEmpty);
    client.close();
    service = Service();
    await db.close();
  });

  const recordingId = 'abcdefgh123';
  const originatingAccount = Server(
      id: 'origin',
      url: 'https://original.example',
      customHeaders: {'X-Account': 'original'});

  for (final (name, status, fields, listed) in [
    ('listed', 200, {'isListed': true}, true),
    ('unlisted', 200, {'isListed': false}, false),
    ('paid', 200, {'isListed': true, 'paid': true}, false),
    ('premium', 200, {'isListed': true, 'premium': true}, false),
    (
      'private',
      200,
      {'isListed': true, 'title': Video.privatePlaceholderTitle},
      false
    ),
    ('different ID', 200, {'isListed': true, 'videoId': 'different01'}, false),
    ('missing proof', 200, <String, Object?>{}, false),
    ('not found', 404, {'error': 'Video unavailable'}, false),
    ('redirect', 302, {'isListed': true}, false),
  ]) {
    test('playlist visibility stays on the original account ($name)', () async {
      await db.upsertServer(originatingAccount);
      const current = Server(id: 'current', url: 'https://current.example');
      await db.upsertServer(current);
      await db.useServer(current);
      final saved = WatchVideoSelection.bindProvisionalPlaylistMember(
          const Video(
              videoId: recordingId,
              title: 'Saved title',
              indexId: 'second-copy',
              queueEntryId: 'occurrence'),
          originatingAccount);
      final destinations = <Uri>[];
      final transport = MockClient((request) async {
        destinations.add(request.url);
        expect(request.followRedirects, isFalse);
        expect(request.headers['x-account'], 'original');
        expect(request.headers['cache-control'], 'no-cache');
        expect(request.url.path, '/api/v1/videos/$recordingId');
        return http.Response(
            jsonEncode({'videoId': recordingId, ...fields}), status,
            request: request,
            headers: {
              'content-type': 'application/json',
              if (status == 302) 'location': 'https://other.example/proof',
            });
      });
      addTearDown(transport.close);
      final verified = await Service(httpClient: transport)
          .verifyPlaylistMemberVisibility(saved, isCurrent: () => true);
      expect(destinations.map((url) => url.origin), [originatingAccount.url]);
      if (listed) {
        expect(verified, saved.copyWith(isListed: true, watchSource: null));
      } else if (const {'unlisted', 'paid', 'premium', 'private'}
          .contains(name)) {
        expect(
            verified,
            saved.copyWith(
                isListed: false, watchSource: saved.watchSource?.asBound()));
      } else {
        expect(verified, same(saved));
      }
    });
  }

  test('legacy and restricted playlist entries do not request visibility',
      () async {
    await db.upsertServer(originatingAccount);
    final legacy = WatchVideoSelection.bind(
        const Video(videoId: recordingId), originatingAccount);
    final restricted = WatchVideoSelection.bindProvisionalPlaylistMember(
        const Video(videoId: recordingId, isListed: false), originatingAccount);
    final noOrigin = legacy.copyWith(watchSource: null);
    for (final entry in [legacy, restricted, noOrigin]) {
      expect(
          await library.verifyPlaylistMemberVisibility(entry,
              isCurrent: () => true),
          same(entry));
    }
  });

  test('a provisional row already reporting listed can retry verification',
      () async {
    await db.upsertServer(originatingAccount);
    final entry = WatchVideoSelection.bindProvisionalPlaylistMember(
            const Video(videoId: recordingId), originatingAccount)
        .copyWith(isListed: true);
    var count = 0;
    final transport = MockClient((request) async {
      count++;
      return http.Response('{"videoId":"$recordingId","isListed":true}', 200,
          headers: {'content-type': 'application/json'}, request: request);
    });
    addTearDown(transport.close);
    final verified = await Service(httpClient: transport)
        .verifyPlaylistMemberVisibility(entry, isCurrent: () => true);
    expect(count, 1);
    expect(verified.canRoutePublicly, isTrue);
  });

  test('restricted hydration stays bound through session and history saves',
      () {
    final pending = WatchVideoSelection.bindProvisionalPlaylistMember(
        const Video(videoId: recordingId, queueEntryId: 'copy'),
        originatingAccount);
    const paid = Video(videoId: recordingId, isListed: true, paid: true);
    final bound = pending.watchSource!.asBound();
    final hydrated = paid.preservingMusicMetadataFrom(pending);
    expect(hydrated.watchSource, bound);
    expect(hydrated.queueEntryId, pending.queueEntryId);
    expect(pending.withPlaybackSourceFrom(paid).watchSource, bound);
    for (final entry in [hydrated, pending.copyWith(premium: true)]) {
      final session =
          PlaybackSession(videos: [entry], currentId: 'copy', seconds: 0);
      final restored = PlaybackSession.decode(session.encode())!.videos.single;
      expect(restored.watchSource, bound);
      expect(restored.canRoutePublicly, isFalse);

      final history = HistoryVideoCache(recordingId, 'Saved song', '', '')
        ..rememberPlaybackSource(entry,
            profileId: originatingAccount.profileId);
      final recalled = HistoryVideoCache.fromJson(history.toJson()).toVideo();
      expect(recalled.watchSource, bound);
      expect(recalled.canRoutePublicly, isFalse);
    }
  });

  for (final change in ['occurrence', 'account', 'session']) {
    test('late playlist visibility cannot outlive its $change', () async {
      await db.upsertServer(originatingAccount);
      final entry = WatchVideoSelection.bindProvisionalPlaylistMember(
          const Video(videoId: recordingId), originatingAccount);
      final sent = Completer<void>();
      final release = Completer<void>();
      final transport = MockClient((request) async {
        sent.complete();
        await release.future;
        return http.Response('{"videoId":"$recordingId","isListed":true}', 200,
            headers: {'content-type': 'application/json'}, request: request);
      });
      addTearDown(transport.close);
      final api = Service(httpClient: transport);
      var current = true;
      final verification =
          api.verifyPlaylistMemberVisibility(entry, isCurrent: () => current);
      await sent.future.timeout(const Duration(seconds: 2));
      switch (change) {
        case 'occurrence':
          current = false;
        case 'account':
          await db.upsertServer(originatingAccount
              .copyWith(customHeaders: {'X-Account': 'updated'}));
        case 'session':
          api.clearSessionCaches();
      }
      release.complete();
      expect(await verification, same(entry));
    });
  }

  test('local saves preserve verified origin eligibility only when supplied',
      () async {
    await db.upsertServer(originatingAccount);
    final pending = WatchVideoSelection.bindProvisionalPlaylistMember(
        const Video(videoId: recordingId), originatingAccount);
    final explicit =
        pending.copyWith(watchSource: pending.watchSource?.asBound());
    final playlist = await library.createLocalPlaylistWithEntries(
        'Origins', [pending, explicit, pending.copyWith(watchSource: null)]);
    final restored = (await library.getUserPlaylist(playlist!)).videos;
    expect(
        restored.map((video) => video.watchSource?.isProvisionalPlaylistOrigin),
        [true, false, null]);
    expect(restored.map((video) => video.indexId).toSet(), hasLength(3));
    expect(restored.first.watchSource?.resolve(db)?.accountId,
        originatingAccount.accountId);
  });

  test('mixed local rows restore account and version per occurrence', () async {
    final owner = WatchVideoAccount.fromServer(originatingAccount);
    const song = Video(
        videoId: recordingId,
        title: 'Upload',
        musicMetadata: MusicMetadata(title: 'Song', artist: 'Artist'));
    const plain = Video(videoId: 'plain', title: 'Video', indexId: 'second');
    final rows = [
      song.toJson(), // Legacy occurrence without a stored ID.
      {...plain.toJson(), 'watchSource': owner.toJson()},
      {
        ...song.toJson(),
        'indexId': 'third',
        'watchSource': ['invalid'],
        'versionOrigin': 'manual',
      },
      {
        ...song.toJson(),
        'indexId': 'fourth',
        'watchSource': owner.toJson(),
        'versionOrigin': [recordingId, 'public'], // Cannot replace itself.
      },
      song.copyWith(indexId: 'last').toJson(),
    ];
    await db.saveSetting(SettingsValue(
        localPlaylistsSetting,
        jsonEncode([
          {
            'title': 'Mixed',
            'playlistId': 'local:mixed',
            'author': '',
            'videoCount': rows.length,
            'videos': rows,
          }
        ])));
    final videos = library
        .getLocalPlaylists()
        .singleWhere((p) => p.playlistId == 'local:mixed')
        .videos;
    expect(videos.first.indexId, startsWith('legacy-'));
    expect(videos.skip(1).map((v) => v.indexId),
        ['second', 'third', 'fourth', 'last']);
    expect(
        videos.map((v) => v.queueEntryId), videos.map(playlistSourceEntryId));
    expect(videos.map((v) => v.watchSource), [null, owner, null, owner, null]);
    expect(videos.map((v) => v.musicMetadata?.title),
        ['Song', null, 'Song', 'Song', 'Song']);
    expect(videos.map((v) => v.musicMetadata?.versionOrigin?.manual),
        [null, null, true, null, null]);
  });

  test('local playlist CRUD survives replacing the service', () async {
    final id = (await library.createPlayList('Train rides', 'local'))!;
    const video = Video(
      videoId: 'first',
      title: 'A saved video',
      author: 'A channel',
      lengthSeconds: 300,
    );
    await library.addVideoToPlaylist(id, video.videoId, video: video);
    final entryId = (await library.getUserPlaylist(id)).videos.single.indexId;
    expect(entryId, allOf(isNotNull, isNotEmpty, isNot(video.videoId)));

    library = Service(httpClient: client);
    final restored = await library.getUserPlaylist(id);
    expect(restored.title, 'Train rides');
    expect(restored.videoCount, 1);
    expect(restored.videos.single.title, video.title);
    expect(restored.videos.single.lengthSeconds, video.lengthSeconds);
    expect(restored.videos.single.indexId, entryId);
    expect(db.getSettings(localPlaylistsSetting), isNotNull);
    expect((await library.getPublicPlaylists(id)).videos.single.videoId,
        video.videoId);

    await library.deleteUserPlaylistVideo(id, video.videoId);
    expect((await library.getUserPlaylist(id)).videos, isEmpty);
    expect((await library.getUserPlaylist(id)).videoCount, 0);
    await library.addVideoToPlaylist(id, video.videoId, video: video);
    final readdedEntry = (await library.getUserPlaylist(id)).videos.single;
    expect(readdedEntry.videoId, video.videoId);
    expect(readdedEntry.indexId, allOf(isNotNull, isNotEmpty, isNot(entryId)));
    await library.deleteUserPlaylist(id);
    expect((await library.getUserPlaylists()).map((p) => p.playlistId),
        isNot(contains(id)));
  });

  test('local writes preserve ordered copies with distinct occurrence IDs',
      () async {
    const original = Video(videoId: 'repeat', title: 'First copy');
    final duplicate = original.copyWith(title: 'Second copy');
    const other = Video(videoId: 'other');
    final id = (await library.createLocalPlaylistWithEntries(
        'Ordered copies', [original, other, duplicate]))!;
    final before = await library.getUserPlaylist(id);
    expect(before.videos.map((video) => video.videoId),
        ['repeat', 'other', 'repeat']);
    expect(before.videos.map((video) => video.indexId).toSet(), hasLength(3));

    final independentService = Service(httpClient: client);
    final counts = await Future.wait([
      library.appendLocalPlaylistEntries(id, [original, other]),
      independentService.appendLocalPlaylistEntries(id, [original, duplicate],
          allowDuplicates: true),
    ]);
    expect(counts, [0, 2]);
    final added = await independentService.getUserPlaylist(id);
    expect(added.videos.map((video) => video.title), [
      'First copy',
      other.title,
      'Second copy',
      'First copy',
      'Second copy'
    ]);
    expect(added.videos.map((video) => video.indexId).toSet(), hasLength(5));

    final selected = before.videos.last;
    expect(await library.removeLocalPlaylistEntry(id, selected), isTrue);
    expect(await library.removeLocalPlaylistEntry(id, selected), isFalse);
    final restored = await independentService.getUserPlaylist(id);
    expect(restored.videos.map((video) => video.indexId), [
      for (final row in added.videos)
        if (row.indexId != selected.indexId) row.indexId
    ]);
    expect(restored.videoCount, 4);
  });

  test('cached video details can be saved without an instance', () async {
    await db.upsertHistoryVideo(HistoryVideoCache(
        'cached', 'Already watched', 'A channel', 'https://example.com/image'));

    await library.addVideoToPlaylist(localWatchLaterId, 'cached');

    final video =
        (await library.getUserPlaylist(localWatchLaterId)).videos.single;
    expect(video.title, 'Already watched');
    expect(video.author, 'A channel');
    expect(video.videoThumbnails.single.url, 'https://example.com/image');
  });

  test('saved music retains catalog metadata and omits expiring playback URLs',
      () async {
    const music =
        MusicMetadata(title: 'Song', artist: 'Artist', album: 'Album');
    const track = Video(
        videoId: 'song',
        title: 'Song',
        musicMetadata: music,
        dashUrl: 'https://expired');
    final id = (await library.createPlayList('Music', 'local'))!;
    await library.addVideoToPlaylist(id, track.videoId, video: track);
    final restored = (await library.getUserPlaylist(id)).videos.single;
    expect(restored.musicMetadata!.toJson(), music.toJson());
    expect(restored.dashUrl, isNull);
  });

  test('delayed Watch Later metadata saves only to its original person',
      () async {
    const account = Server(
        id: 'original-account',
        url: 'https://instance.invalid',
        authToken: 'original-token');
    await db.useServer(account);
    final original = db.forProfile(db.profileId);
    final metadata = _DeferredVideoService(client);
    service = library = metadata;

    final adding = library.addVideoToPlaylist(localWatchLaterId, 'pending');
    await metadata.started.future;
    final person = await db.createProfile('Another person');
    await db.useProfile(person.id);
    await db.useServer(account.copyWith(
        profileId: person.id,
        id: 'another-account',
        authToken: 'another-token'));
    await library.addVideoToPlaylist(localWatchLaterId, 'other',
        video: const Video(videoId: 'other', title: 'Other person’s video'));
    metadata.result.complete(const Video(
        videoId: 'pending', title: 'Original person’s pending video'));
    await adding;

    expect(metadata.requestedAccount?.profileId, original.profileId);
    expect(metadata.requestedAccount?.accountId, account.accountId);
    expect(metadata.requestedAccount?.authToken, account.authToken);
    final originalWatchLater = library
        .getLocalPlaylists(database: original)
        .singleWhere((playlist) => playlist.playlistId == localWatchLaterId);
    expect(originalWatchLater.videos.single.videoId, 'pending');
    expect(originalWatchLater.videos.single.title,
        'Original person’s pending video');
    final otherWatchLater = await library.getUserPlaylist(localWatchLaterId);
    expect(otherWatchLater.videos.single.videoId, 'other');
    expect(otherWatchLater.videos.single.title, 'Other person’s video');
    expect(db.profileId, person.id);
  });

  test('queued local playlist mutations retain the person that queued them',
      () async {
    final source = db;
    final original = source.forProfile(source.profileId);
    final deletedId = (await library.createPlayList('Delete me', 'local'))!;
    await library.addVideoToPlaylist(localWatchLaterId, 'remove',
        video: const Video(videoId: 'remove'));
    final gate = _PlaylistWriteGate();
    db = _DelayedSettingsDb(source, gate);
    addTearDown(() {
      if (!gate.release.isCompleted) gate.release.complete();
    });

    final first = library.addVideoToPlaylist(localWatchLaterId, 'first',
        video: const Video(videoId: 'first'));
    await gate.started.future;
    final second = library.addVideoToPlaylist(localWatchLaterId, 'second',
        video: const Video(videoId: 'second'));
    final remove = library.deleteUserPlaylistVideo(localWatchLaterId, 'remove');
    final create = library.createPlayList('Original playlist', 'local');
    final delete = library.deleteUserPlaylist(deletedId);

    final person = await source.createProfile('Another person');
    await source.useProfile(person.id);
    final other = library.addVideoToPlaylist(localWatchLaterId, 'other',
        video: const Video(videoId: 'other'));
    gate.release.complete();
    await first;
    await second;
    await remove;
    final createdId = await create;
    await delete;
    await other;

    final originalPlaylists = library.getLocalPlaylists(database: original);
    expect(originalPlaylists.map((playlist) => playlist.playlistId),
        unorderedEquals([localWatchLaterId, createdId]));
    expect(
        originalPlaylists
            .singleWhere((playlist) => playlist.playlistId == localWatchLaterId)
            .videos
            .map((video) => video.videoId),
        ['first', 'second']);
    final otherPlaylists = library.getLocalPlaylists();
    expect(otherPlaylists.single.playlistId, localWatchLaterId);
    expect(otherPlaylists.single.videos.single.videoId, 'other');
    expect(db.profileId, person.id);
  });

  test('queued playlist renames use the latest list and current owner',
      () async {
    final source = db;
    final owner = source.forProfile(source.profileId);
    final id = (await library.createPlayList('Original', 'local'))!;
    final original = await library.getUserPlaylist(id);
    final reference = PlaylistReference.forPlaylist(original, owner);
    final adding = library.addVideoToPlaylist(id, 'first',
        video: const Video(videoId: 'first'));
    final renaming = library.renameLocalPlaylist(reference, ' First ',
        isCurrent: () => true);
    await adding;
    expect(await renaming, isTrue);
    final renamed = await library.getUserPlaylist(id);
    expect(renamed.title, 'First');
    expect(renamed.videos.single.indexId, isNotEmpty);
    expect(renamed.videos.single.videoId, 'first');

    final watchLater = await library.getUserPlaylist(localWatchLaterId);
    expect(
        await library.renameLocalPlaylist(
            PlaylistReference.forPlaylist(watchLater, owner), 'Unavailable',
            isCurrent: () => true),
        isFalse);

    final gate = _PlaylistWriteGate();
    db = _DelayedSettingsDb(source, gate);
    addTearDown(() {
      if (!gate.release.isCompleted) gate.release.complete();
    });
    final held = library.addVideoToPlaylist(id, 'second',
        video: const Video(videoId: 'second'));
    await gate.started.future;
    final stale =
        library.renameLocalPlaylist(reference, 'Stale', isCurrent: () => true);
    final next = await source.createProfile('Another person');
    await source.useProfile(next.id);
    gate.release.complete();
    await held;
    expect(await stale, isFalse);
    final stored = library
        .getLocalPlaylists(database: owner)
        .singleWhere((playlist) => playlist.playlistId == id);
    expect(stored.title, 'First');
    expect(stored.videos.map((video) => video.videoId), ['first', 'second']);
    expect(library.getLocalPlaylists().single.playlistId, localWatchLaterId);
  });

  test(
      'saved local videos use current filters without changing stored metadata',
      () async {
    const video = Video(videoId: 'blocked', title: 'A spoiler');
    await library.addVideoToPlaylist(localWatchLaterId, video.videoId,
        video: video);
    await db.saveSetting(SettingsValue(dearrowSettingName, 'true'));
    final filter = VideoFilter(value: 'spoiler')..hideFromFeed = true;
    await db.saveFilter(filter);

    final list = (await library.getUserPlaylists()).single;
    expect(list.videos.single.filtered, isTrue);
    expect(list.videos.single.filterHide, isTrue);
    expect(
        (await library.getUserPlaylist(localWatchLaterId))
            .videos
            .single
            .filterHide,
        isTrue);
    expect(library.getLocalPlaylists().single.videos.single.filtered, isFalse);
    expect(
        (await library.getUserPlaylists(postProcessing: false))
            .single
            .videos
            .single
            .filtered,
        isFalse);

    await db.deleteFilter(filter);
    final restored = await library.getUserPlaylist(localWatchLaterId);
    expect(restored.videoCount, 1);
    expect(restored.videos.single.filtered, isFalse);
    expect(restored.videos.single.filterHide, isFalse);
  });

  test('legacy metadata gets a stable ID and can be removed and unliked',
      () async {
    const video = Video(videoId: 'restored', title: 'Saved before restore');
    const playlist = Playlist(
        title: likePlaylistName,
        playlistId: 'local:likes',
        author: '',
        videoCount: 1,
        videos: [video]);
    Future<void> restoreMetadata() async {
      await db.saveSetting(SettingsValue(
          localPlaylistsSetting, jsonEncode([playlist.toJson()])));
    }

    await restoreMetadata();
    expect((await library.getUserPlaylist(localWatchLaterId)).isLocal, isTrue);
    final restored = await library.getUserPlaylist(playlist.playlistId);
    expect(restored.isLocal, isTrue);
    expect(restored.videos.single.indexId, allOf(isNotNull, isNotEmpty));
    final playlistCubit =
        PlaylistCubit(PlaylistState(playlist: restored), _UnusedPlayer());
    await playlistCubit.removeVideoFromPlayList(restored.videos.single);
    expect(
        (await library.getUserPlaylist(playlist.playlistId)).videos, isEmpty);
    await playlistCubit.close();

    await restoreMetadata();
    final likes = AddToPlaylistCubit(const AddToPlaylistController('restored'));
    await likes.onReady();
    expect(likes.state.isVideoLiked, isTrue);
    await likes.toggleLike();
    expect(likes.state.isVideoLiked, isFalse);
    expect(
        (await library.getUserPlaylist(playlist.playlistId)).videos, isEmpty);
    await likes.close();
  });

  test('concurrent saves retain distinct videos and ignore duplicates',
      () async {
    final id = (await library.createPlayList('Favorites', 'local'))!;
    const first = Video(videoId: 'first', title: 'First');
    const second = Video(videoId: 'second', title: 'Second');

    await Future.wait([
      library.addVideoToPlaylist(id, first.videoId, video: first),
      library.addVideoToPlaylist(id, second.videoId, video: second),
      library.addVideoToPlaylist(id, first.videoId, video: first),
    ]);

    final playlist = await library.getUserPlaylist(id);
    expect(playlist.videoCount, 2);
    expect(playlist.videos.map((v) => v.videoId),
        unorderedEquals(['first', 'second']));
  });

  for (final (rejection, reject) in <(String, http.Response Function())>[
    for (final status in [401, 403])
      ('$status', () => http.Response('{"error":"Access denied"}', status)),
    (
      'expired gateway session',
      () => throw const GatewayAuthenticationRequired()
    ),
    for (final state in [
      'missing',
      'signInRequired',
      'waiting',
      'disabled',
      'denied'
    ])
      (state, () => throw NerdVpnAccessRequired(state)),
  ]) {
    test('account playlist rejection $rejection keeps local rows with Retry',
        () async {
      final localId = await library.createPlayList('On device', 'local');
      const account = Server(
          id: 'account',
          url: 'https://instance.invalid',
          authToken: 'fixture-account-grant');
      await db.useServer(account);
      var authorized = false;
      final accountRequests = <http.Request>[];
      final transport = MockClient((request) async {
        accountRequests.add(request);
        return authorized
            ? http.Response(
                '[{"playlistId":"IVPowned","title":"My private playlist",'
                '"author":"Owner","videoCount":0}]',
                200)
            : reject();
      });
      addTearDown(transport.close);
      final api = Service(httpClient: transport);
      final cubit = PlaylistListCubit(PlaylistListState(
          paginatedList: SingleEndpointList(api.getUserPlaylists)));
      addTearDown(cubit.close);
      await cubit.stream.firstWhere((state) => !state.loading);

      expect(cubit.state.error, isNotEmpty);
      expect(cubit.state.playlists.map((p) => p.playlistId),
          [localWatchLaterId, localId]);
      // The editing picker remains available for local saves.
      expect(
          (await api.getUserPlaylists(postProcessing: false))
              .map((p) => p.playlistId),
          [localWatchLaterId, localId]);

      authorized = true;
      await cubit.retry();
      expect(cubit.state.error, isEmpty);
      expect(cubit.state.playlists.map((p) => p.playlistId),
          [localWatchLaterId, localId, 'IVPowned']);
      expect(accountRequests, hasLength(3));
      expect(
          accountRequests.every((request) =>
              request.url.path == '/api/v1/auth/playlists' &&
              request.headers['Authorization'] ==
                  'Bearer fixture-account-grant'),
          isTrue);
    });
  }

  test(
      'account rows survive same-account 503, malformed replies retry, and another login clears old rows',
      () async {
    final local = await library.createPlayList('Device list', 'local');
    await db.useServer(const Server(
        id: 'mine', url: 'https://instance.invalid', authToken: 'test'));
    var status = 200;
    var body = jsonEncode([
      null,
      {'title': 'Deleted'},
      {
        'playlistId': 'IVPmine',
        'title': 'Owned',
        'author': 'Owner',
        'videoCount': 2,
        'videos': [
          null,
          {'videoId': 'playable'}
        ],
      },
      {
        'playlistId': 'local:spoof',
        'title': 'Wrong origin',
        'author': '',
        'videoCount': 0
      }
    ]);
    final transport =
        MockClient((request) async => http.Response(body, status));
    final api = Service(httpClient: transport);
    addTearDown(transport.close);
    final cubit = PlaylistListCubit(PlaylistListState(
        paginatedList: SingleEndpointList(api.getUserPlaylists)));
    addTearDown(cubit.close);
    await cubit.stream.firstWhere((state) => !state.loading);
    List<String> ids() =>
        cubit.state.playlists.map((p) => p.playlistId).toList();
    expect(ids(), [localWatchLaterId, local, 'IVPmine']);
    expect(cubit.state.playlists.last.videos.single.videoId, 'playable');
    expect(cubit.state.error, isEmpty);
    status = 503;
    await cubit.refreshPlaylists();
    expect(cubit.state.error, isNotEmpty);
    expect(ids(), [localWatchLaterId, local, 'IVPmine']);
    status = 200;
    body = '[null]';
    await cubit.retry();
    expect(ids(), [localWatchLaterId, local, 'IVPmine']);
    expect(cubit.state.error, isNotEmpty);
    await db.useServer(const Server(
        id: 'another-login',
        url: 'https://instance.invalid',
        authToken: 'other'));
    status = 503;
    await cubit.retry();
    expect(ids(), [localWatchLaterId, local]);
    status = 200;
    body = '[]';
    await cubit.retry();
    expect(cubit.state.error, isEmpty);
    expect(ids(), [localWatchLaterId, local]);
  });

  test('temporary key-service failures keep the offline playlist fallback',
      () async {
    await db.useServer(const Server(
        id: 'account', url: 'https://instance.invalid', authToken: 'fixture'));
    for (final state in ['unavailable', 'rateLimited', 'superseded']) {
      final transport =
          MockClient((_) async => throw NerdVpnAccessRequired(state));
      addTearDown(transport.close);
      final rows = await Service(httpClient: transport).getUserPlaylists();
      expect(rows.single.playlistId, localWatchLaterId, reason: state);
    }
  });

  test('Watch Later is always available, including after deletion', () async {
    expect((await library.getUserPlaylists()).map((p) => p.playlistId),
        [localWatchLaterId]);

    await library.deleteUserPlaylist(localWatchLaterId);

    final playlists = await Service(httpClient: client).getUserPlaylists();
    expect(playlists.map((p) => p.playlistId), [localWatchLaterId]);
    expect((await library.getUserPlaylist(localWatchLaterId)).videos, isEmpty);
  });

  test('guest history can be read, removed and cleared without auth', () async {
    for (final id in ['first', 'second']) {
      await db.upsertHistoryVideo(HistoryVideoCache(id, id, 'A channel', ''));
      await db.saveProgress(Progress.named(progress: 0.4, videoId: id));
    }

    expect(await library.getUserHistory(1, 20),
        unorderedEquals(['first', 'second']));
    expect(await library.getUserHistory(2, 20), isEmpty);

    await library.deleteFromUserHistory('first');
    expect(await library.getUserHistory(1, 20), ['second']);
    expect(db.getVideoProgress('first'), 0);

    await library.clearUserHistory();
    expect(await library.getUserHistory(1, 20), isEmpty);
    expect(db.getVideoProgress('second'), 0);
  });

  test('private playlists load every page before and after refresh', () async {
    const owner = Server(url: 'https://playlist.example', id: 'owner');
    await db.upsertServer(owner);
    final pages = _PagedPlaylists();
    service = pages;
    final cubit =
        PlaylistCubit(PlaylistState(playlist: pages.first), _UnusedPlayer());
    await cubit.stream.firstWhere((state) => !state.loading);
    expect(cubit.state.error, isEmpty);
    expect(
        cubit.state.playlist.videos.map((v) => v.videoId), ['first', 'second']);
    expect(pages.requests, [1, 2]);

    await cubit.refreshPlaylist(userPlaylist: true);
    expect(cubit.state.error, isEmpty);
    expect(cubit.state.playlist.videos.length, 2);
    expect(pages.requests, [1, 2, 1, 2]);
    expect(pages.owners, everyElement(owner.accountId));
    await cubit.close();
  });

  test('local history changes publish a revision after deleting data',
      () async {
    for (final id in ['first', 'second']) {
      await db.upsertHistoryVideo(HistoryVideoCache(id, id, '', ''));
    }
    final list =
        ItemListCubit<String>(ItemListState(itemList: FixedItemList([])));
    final cubit = HistoryCubit(null, list, source: HistorySource.device);
    final observed = <List<String>>[];
    void onChanged() =>
        observed.add(db.getLocalHistory().map((v) => v.videoId).toList());
    playbackHistoryRevision.addListener(onChanged);
    try {
      await cubit.remove(videoId: 'first');
      await cubit.remove();
      expect(observed, [
        ['second'],
        <String>[]
      ]);
    } finally {
      playbackHistoryRevision.removeListener(onChanged);
      await cubit.close();
      await list.close();
    }
  });
}

class _PagedPlaylists extends Service {
  final requests = <int?>[];
  final owners = <String?>[];
  final first = const Playlist(
      type: invidiousPlaylist,
      title: 'Private',
      playlistId: 'private',
      author: '',
      videoCount: 2,
      videos: [Video(videoId: 'first')]);

  @override
  Future<Playlist> getUserPlaylist(String playlistId,
      {int? page, Server? serverOverride}) async {
    requests.add(page);
    owners.add(serverOverride?.accountId);
    return page == 2
        ? first.copyWith(videos: [const Video(videoId: 'second')])
        : first;
  }

  @override
  Future<Playlist> getPublicPlaylists(String playlistId,
          {int? page,
          bool saveLastSeen = true,
          Server? serverOverride,
          bool enrichResults = true}) async =>
      throw StateError('Private playlists must use the authenticated endpoint');
}

class _DeferredVideoService extends Service {
  final started = Completer<void>();
  final result = Completer<Video>();
  Server? requestedAccount;

  _DeferredVideoService(http.Client client) : super(httpClient: client);

  @override
  Future<Video> getVideo(String videoId,
      {Server? serverOverride,
      void Function(BackendPlayback request)? onBackendRequest,
      VideoLoadObserver? loadObserver}) {
    requestedAccount = serverOverride;
    started.complete();
    return result.future;
  }
}

class _PlaylistWriteGate {
  final started = Completer<void>();
  final release = Completer<void>();
  bool used = false;
}

class _DelayedSettingsDb extends Fake implements IDbClient {
  final IDbClient source;
  final _PlaylistWriteGate gate;

  _DelayedSettingsDb(this.source, this.gate);

  @override
  String get profileId => source.profileId;

  @override
  IDbClient forProfile(String id) =>
      _DelayedSettingsDb(source.forProfile(id), gate);

  @override
  SettingsValue? getSettings(String name) => source.getSettings(name);

  @override
  Future<void> upsertServer(Server server) async =>
      await source.upsertServer(server);

  @override
  Future<void> insertLogs(AppLog log) => source.insertLogs(log);

  @override
  Future<void> saveSetting(SettingsValue value) async {
    if (value.name == localPlaylistsSetting && !gate.used) {
      gate.used = true;
      gate.started.complete();
      await gate.release.future;
    }
    await source.saveSetting(value);
  }

  @override
  Future<void> close() => source.close();
}

class _UnusedPlayer implements PlayerCubit {
  @override
  dynamic noSuchMethod(Invocation invocation) => throw UnimplementedError();
}
