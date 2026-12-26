import 'dart:async';
import 'dart:collection';

import 'package:clipious/globals.dart';
import 'package:clipious/player/states/player.dart';
import 'package:clipious/playlists/models/playlist.dart';
import 'package:clipious/playlists/models/playlist_reference.dart';
import 'package:clipious/playlists/services/playlist_load_session.dart';
import 'package:clipious/playlists/services/playlist_progress.dart';
import 'package:clipious/playlists/states/playlist.dart';
import 'package:clipious/service.dart';
import 'package:clipious/settings/models/db/server.dart';
import 'package:clipious/settings/models/errors/invidious_service_error.dart';
import 'package:clipious/utils/interfaces/db.dart';
import 'package:clipious/utils/sembast_sqflite_database.dart';
import 'package:clipious/videos/models/video.dart';
import 'package:clipious/videos/models/watch_video_selection.dart';
import 'package:clipious/videos/models/db/progress.dart';
import 'package:flutter_test/flutter_test.dart';

class _PlaylistService extends Service {
  final deletions = <Completer<void>>[];
  final pages = <Completer<Playlist>>[];
  final requestedPages = <int?>[];
  final mutationOwners = <({IDbClient? database, Server? server})>[];
  final deletedPlaylists = <String>[];

  @override
  Future<Playlist> getUserPlaylist(String playlistId,
      {int? page, Server? serverOverride}) {
    requestedPages.add(page);
    final response = Completer<Playlist>();
    pages.add(response);
    return response.future;
  }

  @override
  Future<Playlist> getPublicPlaylists(String playlistId,
          {int? page,
          bool saveLastSeen = true,
          Server? serverOverride,
          bool enrichResults = true}) =>
      getUserPlaylist(playlistId, page: page, serverOverride: serverOverride);

  @override
  Future<void> deleteUserPlaylistVideo(String playlistId, String indexId,
      {IDbClient? database, Server? serverOverride}) {
    mutationOwners.add((database: database, server: serverOverride));
    final response = Completer<void>();
    deletions.add(response);
    return response.future;
  }

  @override
  Future<void> deleteUserPlaylist(String playlistId,
      {IDbClient? database, Server? serverOverride}) async {
    mutationOwners.add((database: database, server: serverOverride));
    deletedPlaylists.add(playlistId);
  }
}

class _CountingRows extends UnmodifiableListView<Video> {
  _CountingRows(super.source, this._onRead);
  final void Function() _onRead;

  @override
  Video operator [](int index) {
    _onRead();
    return super[index];
  }
}

class _CountingLoader extends PlaylistLoadSession {
  _CountingLoader({required super.playlist, required super.database});

  int reads = 0;

  @override
  List<Video> get videos => _CountingRows(super.videos, () => reads++);
}

class _UnusedPlayer implements PlayerCubit {
  @override
  dynamic noSuchMethod(Invocation invocation) => throw UnimplementedError();
}

void main() {
  const video = Video(videoId: 'saved', indexId: 'index');
  const playlist = Playlist(
      type: invidiousPlaylist,
      title: 'Saved',
      playlistId: 'private',
      author: '',
      videoCount: 1,
      videos: [video]);
  late Service previousService;
  late _PlaylistService playlists;
  late PlaylistCubit cubit;

  Future<void> replacePlaylist(Playlist value,
      {PlaylistReference? bookmarkOwner}) async {
    await cubit.close();
    cubit = PlaylistCubit(PlaylistState(playlist: value), _UnusedPlayer(),
        bookmarkOwner: bookmarkOwner);
    await cubit.loader.ready;
    await Future<void>.delayed(Duration.zero);
  }

  Future<void> waitForDeletion(int count) async {
    for (var i = 0; i < 20 && playlists.deletions.length < count; i++) {
      await Future<void>.delayed(Duration.zero);
    }
    expect(playlists.deletions, hasLength(count));
  }

  Future<void> waitForPages(int count) async {
    for (var i = 0; i < 20 && playlists.pages.length < count; i++) {
      await Future<void>.delayed(Duration.zero);
    }
    expect(playlists.pages, hasLength(count));
  }

  setUp(() async {
    db = await SembastSqfDb.createInMemory();
    await db.upsertServer(const Server(url: 'https://playlist.example'));
    previousService = service;
    service = playlists = _PlaylistService();
    cubit =
        PlaylistCubit(const PlaylistState(playlist: playlist), _UnusedPlayer());
    await cubit.loader.ready;
    await Future<void>.delayed(Duration.zero);
  });

  tearDown(() async {
    if (!cubit.isClosed) await cubit.close();
    service = previousService;
    await db.close();
  });

  test('failed removal retains the video and releases loading for retry',
      () async {
    final removal = cubit.removeVideoFromPlayList(video);
    final failed = expectLater(removal, throwsStateError);
    await waitForDeletion(1);
    playlists.deletions.single.completeError(StateError('offline'));
    await failed;
    expect(cubit.state.loading, isFalse);
    expect(cubit.state.playlist.videos.single.videoId, video.videoId);

    final retry = cubit.removeVideoFromPlayList(video);
    await waitForDeletion(2);
    playlists.deletions.last.complete();
    await waitForPages(1);
    playlists.pages.single
        .complete(playlist.copyWith(videoCount: 0, videos: []));
    await retry;
    expect(cubit.loader.error, isNull);
    expect(cubit.loader.videos, isEmpty);
    expect(cubit.state.loading, isFalse);
    expect(cubit.state.playlist.videos, isEmpty);
    expect(cubit.state.playlist.videoCount, 0);
  });

  test('retry reloads page one when the refresh after deletion failed',
      () async {
    final removal = cubit.removeVideoFromPlayList(video);
    await waitForDeletion(1);
    playlists.deletions.single.complete();
    await waitForPages(1);
    playlists.pages.single.completeError(StateError('offline'));
    await removal;
    expect(cubit.state.error, isNotEmpty);
    expect(cubit.loader.complete, isFalse);

    final retry = cubit.getAllVideos();
    await waitForPages(2);
    expect(playlists.requestedPages, [1, 1]);
    playlists.pages.last.complete(playlist.copyWith(videoCount: 0, videos: []));
    await retry;
    expect(playlists.deletions, hasLength(1));
    expect(cubit.state.error, isEmpty);
    expect(cubit.loader.complete, isTrue);
    expect(cubit.state.playlist.videos, isEmpty);
    expect(cubit.loader.videos, isEmpty);
  });

  test('successful deletion invalidates a late page from the previous list',
      () async {
    const survivor = Video(videoId: 'survivor', indexId: 'survivor');
    final partial = playlist.copyWith(videoCount: 3);
    await replacePlaylist(partial);
    await waitForPages(1);
    playlists.pages[0].complete(partial.copyWith(videos: [video, survivor]));
    await waitForPages(2);
    final removal =
        cubit.removeVideoFromPlayList(cubit.state.playlist.videos.first);
    await waitForDeletion(1);
    playlists.deletions.single.complete();
    await waitForPages(3);
    playlists.pages[2]
        .complete(playlist.copyWith(videoCount: 1, videos: [survivor]));
    await removal;
    playlists.pages[1].complete(partial.copyWith(videos: [video]));
    await Future<void>.delayed(Duration.zero);
    expect(cubit.state.playlist.videos.map((entry) => entry.videoId),
        ['survivor']);
    expect(cubit.loader.videos.map((entry) => entry.videoId), ['survivor']);
    expect(cubit.state.loading, isFalse);
  });

  test('successful deletion after closing does not emit to a disposed screen',
      () async {
    final removal = cubit.removeVideoFromPlayList(video);
    await waitForDeletion(1);
    await cubit.close();
    playlists.deletions.single.complete();
    await removal;
    await cubit.removeVideoFromPlayList(video);
    expect(playlists.deletions, hasLength(1));
  });

  test('switching accounts at the same origin blocks a stale detail mutation',
      () async {
    const other = Server(url: 'https://playlist.example', id: 'other');
    await db.upsertServer(other);
    await db.useServer(other);
    await expectLater(cubit.removeVideoFromPlayList(video), throwsStateError);
    await expectLater(cubit.deletePlaylist(), throwsStateError);
    expect(playlists.deletions, isEmpty);
  });

  test('profile changes block stale detail mutations', () async {
    expect(cubit.canPlayEntries, isTrue);
    final other = await db.createProfile('Other');
    await db.useProfile(other.id);
    expect(cubit.canPlayEntries, isFalse);
    expect(await cubit.playbackRequest(video: video), isNull);
    await expectLater(cubit.removeVideoFromPlayList(video), throwsStateError);
    expect(playlists.deletions, isEmpty);
  });

  test('public playlist details cannot mutate the source', () async {
    await replacePlaylist(playlist.copyWith(playlistId: 'PLpublic'));
    await expectLater(cubit.removeVideoFromPlayList(video), throwsStateError);
    await expectLater(cubit.deletePlaylist(), throwsStateError);
    expect(playlists.deletions, isEmpty);
  });

  test('only freshly sourced unknown public members can verify visibility',
      () async {
    final origin = await db.getCurrentlySelectedServer();
    final catalog = playlist.copyWith(
        playlistId: 'PLpublic', type: 'playlist', videoCount: 2);
    await replacePlaylist(catalog);
    await waitForPages(1);
    final old = cubit.loader.videos.single;
    expect(old.watchSource?.isProvisionalPlaylistOrigin, isFalse);

    const other = Server(id: 'other', url: 'https://other.example');
    await db.upsertServer(other);
    await db.useServer(other);
    final refresh =
        cubit.loader.changes.firstWhere((change) => change.complete);
    const restricted =
        Video(videoId: 'unlisted', indexId: 'exact-copy', isListed: false);
    playlists.pages.single
        .complete(catalog.copyWith(videos: [video, restricted]));
    final entries = (await refresh).playlist.videos;
    expect(
        entries.map((entry) => entry.watchSource?.isProvisionalPlaylistOrigin),
        [true, false]);
    expect(entries.map((entry) => entry.watchSource?.resolve(db)?.accountId),
        [origin.accountId, origin.accountId]);
    expect(entries.map((entry) => entry.indexId), ['index', 'exact-copy']);
  });

  test('playlist actions traverse each loaded occurrence at most once',
      () async {
    final rows = List.generate(
        2048,
        (i) =>
            Video(videoId: 'copy${i % 2}', indexId: 'index$i', isListed: true));
    final listing = playlist.copyWith(
        playlistId: 'PLpublic',
        type: 'playlist',
        isListed: true,
        videos: rows,
        videoCount: rows.length);
    final loader = _CountingLoader(playlist: listing, database: db);
    await cubit.close();
    cubit = PlaylistCubit(PlaylistState(playlist: listing), _UnusedPlayer(),
        loadSession: loader);
    await loader.ready;
    final entries = loader.playlist.videos;
    loader.reads = 0;
    final preview = entries.first.copyWith(isListed: false);
    expect(loader.watchEntry(preview).isListed, isTrue);
    expect(loader.reads, 1);
    expect(cubit.playbackInstanceEntry(entries.first)?.indexId, 'index0');
    expect(loader.reads, 1);
    for (final entry in entries.reversed.take(24)) {
      expect(cubit.playbackInstanceEntry(entry)?.indexId, entry.indexId);
    }
    expect(cubit.playbackInstanceEntry(entries.last.copyWith(videoId: 'other')),
        isNull);
    expect(loader.reads, entries.length);
  });

  for (final restrictedType in [false, true]) {
    test(
        'a later restricted page retires public row access (type=$restrictedType)',
        () async {
      final origin = await db.getCurrentlySelectedServer();
      final catalog = playlist.copyWith(
          playlistId: 'PLpublic',
          type: 'playlist',
          isListed: true,
          videoCount: 4);
      await replacePlaylist(catalog);
      await waitForPages(1);
      const public =
          Video(videoId: 'abcdefgh123', indexId: 'one', isListed: true);
      const pending = Video(videoId: 'abcdefgh124', indexId: 'two');
      playlists.pages[0]
          .complete(catalog.copyWith(videos: const [public, pending]));
      await waitForPages(2);
      final oldPublic = cubit.loader.videos.first;
      final oldPending = cubit.loader.videos.last;
      expect(cubit.playbackInstanceEntry(oldPublic)?.canRoutePublicly, isTrue);
      expect(oldPublic.canRoutePublicly, isTrue);
      expect(oldPending.watchSource?.isProvisionalPlaylistOrigin, isTrue);

      const third =
          Video(videoId: 'abcdefgh125', indexId: 'three', isListed: true);
      playlists.pages[1].complete(catalog.copyWith(
          type: restrictedType ? invidiousPlaylist : catalog.type,
          isListed: restrictedType ? null : false,
          videos: const [third]));
      await waitForPages(3);
      expect(cubit.loader.isSourceRestricted, isTrue);
      for (final old in [oldPublic, oldPending]) {
        final live = cubit.playbackInstanceEntry(old);
        expect(live?.indexId, old.indexId);
        expect(live?.watchSource, WatchVideoAccount.fromServer(origin));
        expect(live?.canRoutePublicly, isFalse);
        expect(
            await cubit.playbackInstanceRequest(
                old, old.copyWith(watchSource: null, isListed: true),
                isCurrent: () => true),
            isNull);
      }

      final complete =
          cubit.loader.changes.firstWhere((change) => change.complete);
      const fourth =
          Video(videoId: 'abcdefgh126', indexId: 'four', isListed: true);
      playlists.pages[2].complete(catalog.copyWith(videos: const [fourth]));
      final finalPlaylist = (await complete).playlist;
      expect(finalPlaylist.isListed, isFalse);
      expect(finalPlaylist.videos.map((video) => video.indexId),
          ['one', 'two', 'three', 'four']);
      expect(finalPlaylist.videos.map((video) => video.watchSource),
          everyElement(WatchVideoAccount.fromServer(origin)));
    });
  }

  test('playlist Play and Details preserve the captured private account',
      () async {
    final captured = await db.getCurrentlySelectedServer();
    const other = Server(url: 'https://playlist.example', id: 'other');
    await db.upsertServer(other);
    await db.useServer(other);

    final entry = cubit.state.playlist.videos.single;
    final playback = await cubit.playbackRequest(video: entry);
    final details = await cubit.prepareWatchEntry(entry);
    expect(playback?.videos.single.watchSource?.resolve(db)?.accountId,
        captured.accountId);
    expect(details?.watchSource?.resolve(db)?.accountId, captured.accountId);
    expect(details?.canRoutePublicly, isFalse);
  });

  test('saving a source-bound recording locally keeps its owner', () async {
    final captured = await db.getCurrentlySelectedServer();
    await service.appendLocalPlaylistEntries(localWatchLaterId, [
      WatchVideoSelection.bind(
          const Video(videoId: 'ABCDEFGHIJK', isListed: true), captured),
    ]);
    const other = Server(url: 'https://playlist.example', id: 'other');
    await db.upsertServer(other);
    await db.useServer(other);

    final local = service
        .getLocalPlaylists()
        .singleWhere((playlist) => playlist.playlistId == localWatchLaterId);
    final saved = local.videos.single;
    expect(saved.watchSource?.resolve(db)?.accountId, captured.accountId);
    expect(saved.canRoutePublicly, isFalse);
  });

  test('playlist instance picker rechecks the refreshed occurrence', () async {
    final captured = cubit.state.playlist.videos.single;
    final renamed = video.copyWith(title: 'Renamed');
    final cases = [
      (renamed, 'Renamed'),
      (renamed.copyWith(filtered: true), null),
      (renamed.copyWith(filterHide: true), null),
      (renamed.copyWith(isUpcoming: true), null),
    ];
    for (final (index, (updated, title)) in cases.indexed) {
      final refresh = cubit.refreshPlaylist(userPlaylist: true);
      await waitForPages(index + 1);
      playlists.pages[index].complete(playlist.copyWith(videoCount: 2, videos: [
        const Video(videoId: 'neighbor', indexId: 'other'),
        updated,
      ]));
      await refresh;
      final current = cubit.playbackInstanceEntry(captured);
      if (title == null) {
        expect(current, isNull);
      } else {
        expect(current?.title, title);
        expect(current?.queueEntryId, captured.queueEntryId);
      }
    }
  });

  test('remote public bookmarks delete only their captured account bookmark',
      () async {
    final account = await db.getCurrentlySelectedServer();
    final owner = PlaylistReference(
        kind: PlaylistSourceKind.account,
        playlistId: 'PLpublic',
        profileId: db.profileId,
        accountId: account.accountId,
        origin: Uri.parse(account.url).origin);
    await replacePlaylist(playlist.copyWith(playlistId: 'PLpublic'),
        bookmarkOwner: owner);
    expect(cubit.reference!.kind, PlaylistSourceKind.public);
    await expectLater(cubit.removeVideoFromPlayList(video), throwsStateError);
    await cubit.deletePlaylist();
    expect(playlists.deletedPlaylists, ['PLpublic']);
    expect(
        playlists.mutationOwners.single.server?.accountId, account.accountId);
    expect(
        playlists.mutationOwners.single.database?.profileId, owner.profileId);

    const other = Server(url: 'https://playlist.example', id: 'other');
    await db.upsertServer(other);
    await db.useServer(other);
    await expectLater(cubit.deletePlaylist(), throwsStateError);
    expect(playlists.deletedPlaylists, ['PLpublic']);
  });

  test('mismatched bookmark identity cannot authorize a public deletion',
      () async {
    final account = await db.getCurrentlySelectedServer();
    await replacePlaylist(playlist.copyWith(playlistId: 'PLpublic'),
        bookmarkOwner: PlaylistReference(
            kind: PlaylistSourceKind.account,
            playlistId: 'PLanother',
            profileId: db.profileId,
            accountId: account.accountId,
            origin: Uri.parse(account.url).origin));
    await expectLater(cubit.deletePlaylist(), throwsStateError);
    expect(playlists.deletedPlaylists, isEmpty);
  });

  test('pending deletion retains its captured account and fixed profile view',
      () async {
    final account = await db.getCurrentlySelectedServer();
    final removal = cubit.removeVideoFromPlayList(video);
    await waitForDeletion(1);
    final other = await db.createProfile('Other');
    await db.useProfile(other.id);
    final captured = playlists.mutationOwners.single;
    expect(captured.server?.accountId, account.accountId);
    expect(captured.database?.profileId, account.profileId);
    expect(captured.database?.profileId, isNot(db.profileId));
    playlists.deletions.single.complete();
    await removal;
  });

  test('revealing one filtered occurrence preserves every other filter',
      () async {
    await replacePlaylist(playlist.copyWith(videoCount: 3, videos: [
      const Video(videoId: 'same', indexId: 'first', filtered: true),
      const Video(videoId: 'same', indexId: 'second', filtered: true),
      const Video(videoId: 'hidden', filterHide: true, filtered: true),
    ]));
    final entries = cubit.state.playlist.videos;
    expect(await cubit.playbackRequest(video: entries[1]), isNull);
    final request = await cubit.playbackRequest(
        video: entries[1].copyWith(filtered: false, title: 'Untrusted title'));
    expect(request?.startIndex, 1);
    expect(request?.videos.map((entry) => entry.filtered), [true, false, true]);
    expect(request?.videos[1].title, entries[1].title);
    expect(entries[1].filtered, isTrue);
    expect(
        await cubit.playbackRequest(
            video: entries[2].copyWith(filtered: false, filterHide: false)),
        isNull);
    expect(
        await cubit.playbackRequest(
            video: entries[1].copyWith(videoId: 'different', filtered: false)),
        isNull);
  });

  test(
      'selected duplicate maps to its occurrence while hidden rows stay indexed',
      () async {
    await replacePlaylist(playlist.copyWith(videoCount: 4, videos: [
      const Video(videoId: 'same', indexId: 'first'),
      const Video(videoId: 'hidden', filterHide: true),
      const Video(videoId: 'same', indexId: 'second'),
      const Video(videoId: 'future', isUpcoming: true),
    ]));
    final entries = cubit.state.playlist.videos;
    final request = await cubit.playbackRequest(video: entries[2]);
    expect(request?.startIndex, 2);
    expect(request?.videos, hasLength(4));
    expect(await cubit.playbackRequest(video: entries[1]), isNull);
    expect(await cubit.playbackRequest(video: entries[3]), isNull);
    expect(cubit.playableVideos, hasLength(2));
  });

  test(
      'resume overlaps requests but publishes only an ordered, identified occurrence',
      () async {
    final entries = assignPlaylistEntryIds([
      for (var i = 0; i < 4; i++) Video(videoId: 'row-$i', indexId: 'id-$i'),
      video,
      const Video(videoId: 'next', indexId: 'next'),
    ]);
    await PlaylistProgressService.forProfile(db, db.profileId)
        .save(cubit.reference!, entries[4], entries: entries);
    final listing = playlist.copyWith(videoCount: 8, videos: []);
    await replacePlaylist(listing);
    await waitForPages(1);
    playlists.pages.first.complete(listing.copyWith(videos: [
      video.copyWith(indexId: null),
      entries.last,
    ]));
    await waitForPages(3);
    expect(playlists.requestedPages, [1, 2, 3]);
    expect(cubit.resumeDetails.target, isNull);

    // Page three arrives first. Even an explicit continuation cannot skip a
    // gap, use the earlier unnumbered duplicate or follow the saved neighbor.
    playlists.pages[2].complete(listing.copyWith(videos: [video, entries[0]]));
    await Future<void>.delayed(Duration.zero);
    expect(cubit.loader.videos, hasLength(2));
    expect(
        await cubit.playbackRequest(resume: true, acceptMissing: true), isNull);
    playlists.pages[1]
        .complete(listing.copyWith(videos: entries.sublist(1, 3)));
    await waitForPages(4);
    expect(cubit.loader.complete, isFalse);
    final request = await cubit.playbackRequest(resume: true);
    expect(request?.startIndex, 4);
    expect(request?.videos[4].indexId, video.indexId);
    expect(request?.videos.map((row) => row.videoId),
        ['saved', 'next', 'row-1', 'row-2', 'saved', 'row-0']);
    playlists.pages.last.complete(listing.copyWith(videos: [
      entries[3],
      const Video(videoId: 'last'),
    ]));
    await Future<void>.delayed(Duration.zero);
    expect(cubit.loader.complete, isTrue);
  });

  test('page retries preserve occurrence IDs and refresh starts a new list',
      () async {
    const repeat = Video(videoId: 'saved');
    const first = Video(videoId: 'saved', indexId: 'a', queueEntryId: 'q');
    const second = Video(videoId: 'saved', indexId: 'b', queueEntryId: 'q');
    const third = Video(videoId: 'saved', indexId: 'c', queueEntryId: 'q#1');
    final listing = playlist.copyWith(videoCount: 6, videos: []);
    await replacePlaylist(listing);
    await waitForPages(1);
    playlists.pages.first.complete(listing.copyWith(videos: [first, repeat]));
    await waitForPages(2);
    final prefix = cubit.loader.videos;
    playlists.pages[1]
        .complete(listing.copyWith(videos: [first, third, repeat]));
    await waitForPages(3);
    final failure = cubit.loader.changes.firstWhere((s) => s.error != null);
    playlists.pages[2].completeError(StateError('offline'));
    await failure;
    final retry = cubit.getAllVideos();
    await waitForPages(4);
    playlists.pages.last
        .complete(listing.copyWith(videos: [third, second, repeat]));
    await retry;
    expect(playlists.requestedPages, [1, 2, 3, 3]);
    expect(prefix, hasLength(2));
    expect(cubit.loader.videos.take(2), prefix);
    expect(cubit.loader.videos.map((e) => e.queueEntryId), [
      'q',
      'playlist:["video","saved",1]',
      'q#1',
      'playlist:["video","saved",3]',
      'q#2',
      'playlist:["video","saved",5]',
    ]);

    final refresh = cubit.loader.refresh();
    await waitForPages(5);
    playlists.pages.last
        .complete(listing.copyWith(videoCount: 2, videos: [second, repeat]));
    await refresh;
    expect(cubit.loader.videos.map((e) => e.queueEntryId),
        ['q', 'playlist:["video","saved",1]']);
  });

  test('a failed lookahead waits for retry before offering a missing successor',
      () async {
    final entries = assignPlaylistEntryIds([
      for (var i = 0; i < 4; i++) Video(videoId: 'row-$i', indexId: 'id-$i'),
      video,
      const Video(videoId: 'next', indexId: 'next'),
    ]);
    await PlaylistProgressService.forProfile(db, db.profileId)
        .save(cubit.reference!, entries[4], entries: entries);
    final listing = playlist.copyWith(videoCount: 6, videos: []);
    await replacePlaylist(listing);
    await waitForPages(1);
    playlists.pages.first
        .complete(listing.copyWith(videos: [entries[0], entries.last]));
    await waitForPages(3);
    playlists.pages[2].completeError(StateError('offline'));
    await Future<void>.delayed(Duration.zero);
    playlists.pages[1]
        .complete(listing.copyWith(videos: entries.sublist(1, 3)));
    await Future<void>.delayed(Duration.zero);
    expect(cubit.state.error, contains('offline'));
    expect(cubit.playableVideos, hasLength(4));
    expect(cubit.resumeDetails.target, isNull);
    final retry = cubit.getAllVideos();
    await waitForPages(4);
    expect(playlists.requestedPages, [1, 2, 3, 3]);
    playlists.pages.last.complete(listing.copyWith(videos: [
      entries[3],
      const Video(videoId: 'replacement'),
    ]));
    await retry;
    expect(cubit.state.error, isEmpty);
    expect(cubit.resumeDetails.target?.missing, isTrue);
    expect(await cubit.playbackRequest(resume: true), isNull);
    expect(
        (await cubit.playbackRequest(resume: true, acceptMissing: true))
            ?.startIndex,
        1);
  });

  test('an early rate limit stops resume paging until the failed page recovers',
      () async {
    final entries = assignPlaylistEntryIds([
      for (var i = 0; i < 12; i++) Video(videoId: 'row-$i', indexId: 'id-$i'),
    ]);
    await PlaylistProgressService.forProfile(db, db.profileId)
        .save(cubit.reference!, entries[8], entries: entries);
    final listing = playlist.copyWith(videoCount: entries.length, videos: []);
    Playlist page(int number) =>
        listing.copyWith(videos: entries.sublist((number - 1) * 2, number * 2));
    await replacePlaylist(listing);
    await waitForPages(1);
    playlists.pages.first.complete(page(1));
    await waitForPages(3);
    final limited = InvidiousServiceError('Rate limited',
        statusCode: 429, retryAfter: const Duration(seconds: 30));
    playlists.pages[2].completeError(limited);
    await Future<void>.delayed(Duration.zero);
    playlists.pages[1].complete(page(2));
    await Future<void>.delayed(Duration.zero);
    expect(playlists.requestedPages, [1, 2, 3]);
    expect(cubit.loader.error, same(limited));
    expect(cubit.playableVideos, hasLength(4));
    expect(cubit.resumeDetails.target, isNull);

    final retry = cubit.getAllVideos();
    await waitForPages(4);
    expect(playlists.requestedPages, [1, 2, 3, 3]);
    playlists.pages[3].complete(page(3));
    await waitForPages(6);
    expect(playlists.requestedPages, [1, 2, 3, 3, 4, 5]);
    playlists.pages[4].complete(page(4));
    playlists.pages[5].complete(page(5));
    await waitForPages(7);
    expect(cubit.resumeDetails.target?.index, 8);
    playlists.pages.last.complete(page(6));
    await retry;
    expect(cubit.loader.complete, isTrue);
    expect(cubit.loader.error, isNull);
    expect(cubit.playableVideos, hasLength(12));
  });

  test('explicit resume keeps precise time beyond the watched threshold',
      () async {
    await replacePlaylist(
        playlist.copyWith(videos: [video.copyWith(lengthSeconds: 1000)]));
    final selected = cubit.state.playlist.videos.single;
    await db.saveProgress(Progress(.946, selected.videoId,
        positionSeconds: 946, durationSeconds: 1000));
    await PlaylistProgressService.forProfile(db, db.profileId)
        .save(cubit.reference!, selected, entries: cubit.state.playlist.videos);
    expect((await cubit.playbackRequest(resume: true))?.startAt,
        const Duration(seconds: 946));
    expect((await cubit.playbackRequest(resume: true))?.audio, isNull);
    expect((await cubit.playbackRequest(fromBeginning: true))?.startAt,
        Duration.zero);
  });

  for (final audio in [true, false]) {
    test('resume restores saved ${audio ? 'audio' : 'video'} mode', () async {
      final entries = cubit.state.playlist.videos;
      await PlaylistProgressService.forProfile(db, db.profileId).save(
          cubit.reference!, entries.first,
          entries: entries, audio: audio);
      expect((await cubit.playbackRequest(resume: true))?.audio, audio);
      expect((await cubit.playbackRequest(resume: true, audio: !audio))?.audio,
          !audio);
      expect((await cubit.playbackRequest(fromBeginning: true))?.audio, isNull);
      expect(
          (await cubit.playbackRequest(video: entries.first))?.audio, isNull);
      expect(
          (await cubit.playbackRequest(fromBeginning: true, audio: !audio))
              ?.audio,
          !audio);
    });
  }

  test('completed entry continues at the next occurrence from its beginning',
      () async {
    await replacePlaylist(playlist.copyWith(videoCount: 2, videos: [
      video.copyWith(indexId: 'first', lengthSeconds: 1000),
      video.copyWith(indexId: 'second', lengthSeconds: 1000),
    ]));
    final entries = cubit.state.playlist.videos;
    await db.saveProgress(Progress(1, video.videoId,
        positionSeconds: 1000, durationSeconds: 1000));
    await PlaylistProgressService.forProfile(db, db.profileId).save(
        cubit.reference!, entries.first,
        entries: entries, completed: true);
    final request = await cubit.playbackRequest(resume: true);
    expect(request?.startIndex, 1);
    expect(request?.startAt, Duration.zero);
  });
}
