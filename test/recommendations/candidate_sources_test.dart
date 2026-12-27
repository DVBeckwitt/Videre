import 'dart:async';
import 'dart:convert';

import 'package:clipious/globals.dart';
import 'package:clipious/music/models/music_artist.dart';
import 'package:clipious/music/models/music_library_entry.dart';
import 'package:clipious/music/models/music_track.dart';
import 'package:clipious/music/services/music_catalog_service.dart';
import 'package:clipious/music/services/music_library_service.dart';
import 'package:clipious/network/network_proxy.dart';
import 'package:clipious/playlists/models/playlist.dart';
import 'package:clipious/recommendations/candidate_sources.dart';
import 'package:clipious/recommendations/recommendation_service.dart';
import 'package:clipious/service.dart';
import 'package:clipious/settings/models/db/server.dart';
import 'package:clipious/settings/models/db/settings.dart';
import 'package:clipious/settings/models/db/video_filter.dart';
import 'package:clipious/settings/models/errors/invidious_service_error.dart';
import 'package:clipious/utils/interfaces/db.dart';
import 'package:clipious/utils/models/image_object.dart';
import 'package:clipious/utils/sembast_sqflite_database.dart';
import 'package:clipious/videos/models/db/history_video_cache.dart';
import 'package:clipious/videos/models/music_metadata.dart';
import 'package:clipious/videos/models/video.dart';
import 'package:clipious/videos/models/watch_video_selection.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';

String _id(int index) => index.toString().padLeft(11, 'v');

Map<String, Object?> _video(int index, {String? title}) => {
      'type': 'video',
      'videoId': _id(index),
      'title': title ?? 'Video $index',
      'author': 'Uploader',
      'lengthSeconds': 180,
    };

Future<void> _savePlaylists(List<Playlist> playlists) =>
    db.saveSetting(SettingsValue(localPlaylistsSetting,
        jsonEncode(playlists.map((playlist) => playlist.toJson()).toList())));

class _CountingService extends Service {
  _CountingService({required super.httpClient});

  int playlistReads = 0;

  @override
  List<Playlist> getLocalPlaylists({IDbClient? database}) {
    playlistReads++;
    return super.getLocalPlaylists(database: database);
  }
}

class _MusicCatalog extends MusicCatalogService {
  int calls = 0;
  String? artist;
  List<MusicTrack> tracks = [];
  Completer<List<MusicTrack>>? pending;

  @override
  Future<List<MusicTrack>> getDiscoverySongs(
      {String? artist,
      int Function(List<MusicTrack>)? gridSlotsNeeded,
      Set<String> excludeVideoIds = const {},
      bool includePlaybackWindow = false,
      bool Function()? isCurrent,
      void Function(InvidiousServiceError)? onInstanceFailure,
      void Function(List<MusicTrack>)? onPartialResults}) async {
    calls++;
    this.artist = artist;
    return pending == null ? tracks : await pending!.future;
  }
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  late MockClient client;
  late Service api;
  late Future<http.Response> Function(http.Request) respond;
  final requests = <http.Request>[];

  setUp(() async {
    db = await SembastSqfDb.createInMemory();
    await NetworkProxy.instance.initialize(saved: '{}', configureNative: false);
    await db.upsertServer(const Server(url: 'https://invidious.example'));
    requests.clear();
    respond = (request) async => http.Response('[]', 200,
        request: request, headers: {'content-type': 'application/json'});
    client = MockClient((request) {
      requests.add(request);
      expect(request.url.origin, 'https://invidious.example');
      return respond(request);
    });
    api = Service(httpClient: client);
  });

  tearDown(() async {
    client.close();
    await NetworkProxy.instance.initialize(saved: '{}', configureNative: false);
    await db.close();
  });

  test('saved songs round-trip the uploader through metadata updates',
      () async {
    const uploader = 'UCaaaaaaaaaaaaaaaaaaaaaa';
    const track = MusicTrack(
        videoId: 'bbbbbbbbbbb',
        title: 'New Song',
        artists: ['Neon Paper'],
        uploaderChannelId: uploader,
        durationSeconds: 150,
        isListed: true);
    final library = MusicLibraryService.forProfile(db, db.profileId);
    final saved = MusicLibraryEntry.song(track.toVideo());
    await library.save(saved);
    await library.setSavedSongTitle(saved.id, 'My title',
        isCurrent: () => true);
    await library.save(MusicLibraryEntry(
        kind: MusicLibraryKind.song, id: saved.id, title: saved.title));
    final restored =
        MusicLibraryEntry.tryParse(library.savedSong(saved.id)!.toJson())!;
    expect(restored.displayTitle, 'My title');
    expect(restored.toVideo().authorId, uploader);
    expect(
        MusicLibraryEntry.tryParse({
          ...restored.toJson(),
          'uploaderChannelId': 'https://example.com/artist'
        })!
            .toVideo()
            .authorId,
        isNull);

    final engine = RecommendationService.forTesting(db,
        bridge: (_) async => throw MissingPluginException());
    addTearDown(engine.dispose);
    await engine.dismissMusicRecommendation(
        track, RecommendationFeedback.block);
    expect(
        engine
            .eligibleMusic(RecommendationCandidates(db, api: api).localMusic()),
        isEmpty);
    expect(requests, isEmpty);
  });

  test('legacy bookmarks use richer exact history without matching names',
      () async {
    const uploader = 'UCaaaaaaaaaaaaaaaaaaaaaa';
    const sameNameUploader = 'UCbbbbbbbbbbbbbbbbbbbbbb';
    const track = MusicTrack(
        videoId: 'bbbbbbbbbbb',
        title: 'New Song',
        artists: ['Neon Paper'],
        uploaderChannelId: uploader,
        durationSeconds: 150);
    final library = MusicLibraryService.forProfile(db, db.profileId);
    await library.save(const MusicLibraryEntry(
        kind: MusicLibraryKind.song,
        id: 'bbbbbbbbbbb',
        title: 'Saved song',
        subtitle: 'Neon Paper'));
    await db.recordPlaybackHistory(
        PlaybackHistoryOrigin.music,
        HistoryVideoCache(track.videoId, track.title, 'Neon Paper', '',
            authorId: uploader, musicMetadata: track.musicMetadata)
          ..created = DateTime.utc(2026, 1, 1));
    final newer = db.beginMusicListening(track.videoId)!;
    await newer.record(HistoryVideoCache(
        track.videoId, 'Recent name', 'Neon Paper', '',
        musicMetadata: track.musicMetadata)
      ..created = DateTime.utc(2026, 2, 1));
    await library.save(const MusicLibraryEntry(
        kind: MusicLibraryKind.song,
        id: 'ccccccccccc',
        title: 'Unidentified song',
        subtitle: 'Neon Paper'));
    await library.save(const MusicLibraryEntry(
        kind: MusicLibraryKind.song,
        id: 'ddddddddddd',
        title: 'Same name',
        subtitle: 'Neon Paper',
        uploaderChannelId: sameNameUploader));
    final candidates = RecommendationCandidates(db, api: api);
    expect(candidates.localMusic(ids: {track.videoId}).single.uploaderChannelId,
        uploader);
    expect(candidates.listeningHistory().single.uploaderChannelId, uploader);

    final engine = RecommendationService.forTesting(db,
        bridge: (_) async => throw MissingPluginException());
    addTearDown(engine.dispose);
    await engine.dismissMusicRecommendation(
        track, RecommendationFeedback.block);
    expect(
        engine
            .eligibleMusic(candidates.localMusic())
            .map((song) => song.videoId),
        ['ddddddddddd', 'ccccccccccc']);
    expect(requests, isEmpty);
  });

  test('playlist uploader URLs take precedence over exact listening history',
      () async {
    const heard = 'UCaaaaaaaaaaaaaaaaaaaaaa';
    const listed = 'UCbbbbbbbbbbbbbbbbbbbbbb';
    for (final i in [1, 2]) {
      await db.recordPlaybackHistory(
          PlaybackHistoryOrigin.music,
          HistoryVideoCache(_id(i), 'Blocked listen', 'Artist', '',
              authorId: '/channel/$heard'));
    }
    await db.saveFilter(VideoFilter(value: 'Blocked')..hideFromFeed = true);
    await _savePlaylists([
      Playlist(
          title: 'Music',
          playlistId: 'local:music',
          author: '',
          videoCount: 2,
          videos: [
            Video(
                videoId: _id(1),
                title: 'Song',
                authorId: 'invalid',
                authorUrl: 'https://www.youtube.com/channel/$listed'),
            Video(videoId: _id(2), title: 'Other', authorId: ''),
          ]),
    ]);
    await MusicLibraryService.forProfile(db, db.profileId)
        .markLocalPlaylist('local:music');
    final tracks = RecommendationCandidates(db, api: api)
        .localMusic(ids: {_id(1), _id(2)});
    expect(tracks.map((track) => track.uploaderChannelId), [listed, heard]);
    expect(requests, isEmpty);
  });

  test('local pools keep music separate and never fetch playback metadata',
      () async {
    await db.recordPlaybackHistory(
        PlaybackHistoryOrigin.video,
        HistoryVideoCache(_id(1), 'Watched video', 'Uploader', '',
            lengthSeconds: 120));
    await db.recordPlaybackHistory(
        PlaybackHistoryOrigin.music,
        HistoryVideoCache(_id(2), 'Listened song', 'Artist', '',
            musicMetadata:
                const MusicMetadata(title: 'Listened song', artist: 'Artist')));
    await MusicLibraryService.forProfile(db, db.profileId).save(
        MusicLibraryEntry(
            kind: MusicLibraryKind.song,
            id: _id(3),
            title: 'Saved song',
            subtitle: 'Saved artist'));
    final candidates = RecommendationCandidates(db, api: api);

    expect(candidates.localVideos().map((item) => item.videoId), [_id(1)]);
    expect(
        candidates.localMusic().map((item) => item.videoId), [_id(3), _id(2)]);
    expect(candidates.localMusic().every((item) => item.playbackVideo == null),
        isTrue);
    expect(requests, isEmpty);
  });

  test('empty local selections do not decode playlists', () {
    final source = _CountingService(httpClient: client);
    final candidates = RecommendationCandidates(db, api: source);
    expect(candidates.localMusic(ids: {}), isEmpty);
    expect(candidates.localVideos(ids: {}), isEmpty);
    expect(source.playlistReads, 0);
  });

  test('admitted local songs and videos satisfy limits before playlist reads',
      () async {
    final source = _CountingService(httpClient: client);
    final candidates = RecommendationCandidates(db, api: source);
    final library = MusicLibraryService.forProfile(db, db.profileId);
    await library.save(MusicLibraryEntry(
        kind: MusicLibraryKind.song, id: _id(1), title: 'Saved'));
    await library.save(MusicLibraryEntry(
        kind: MusicLibraryKind.song, id: _id(2), title: 'Blocked'));
    await db.saveFilter(VideoFilter(value: 'Blocked')..hideFromFeed = true);
    await db.recordPlaybackHistory(PlaybackHistoryOrigin.music,
        HistoryVideoCache(_id(3), 'Listen', 'Artist', ''));
    await db.recordPlaybackHistory(PlaybackHistoryOrigin.video,
        HistoryVideoCache(_id(4), 'Watch', 'Uploader', ''));

    expect(candidates.localMusic(limit: 1).single.videoId, _id(1));
    expect(candidates.localMusic(ids: {_id(3)}).single.videoId, _id(3));
    expect(candidates.localVideos(limit: 1).single.videoId, _id(4));
    expect(candidates.localVideos(ids: {_id(4)}).single.videoId, _id(4));
    expect(source.playlistReads, 0);
    expect(requests, isEmpty);
  });

  test('existing local cards can be found beyond the candidate pool', () async {
    final candidates = RecommendationCandidates(db, api: api);
    const cap = RecommendationCandidates.maximumLocalCandidates;
    for (var i = 0; i <= cap; i++) {
      await db.recordPlaybackHistory(
          PlaybackHistoryOrigin.video,
          HistoryVideoCache(_id(i), 'Video $i', 'Uploader', '')
            ..created = DateTime.utc(2026, 1, 1).add(Duration(minutes: i)));
    }
    final retained = {for (var i = 0; i <= cap; i++) _id(i)};
    expect(candidates.localVideos().map((video) => video.videoId),
        isNot(contains(_id(0))));
    expect(candidates.localVideos(ids: retained).map((video) => video.videoId),
        unorderedEquals(retained));
    await db.deletePlaybackHistory(PlaybackHistoryOrigin.video, _id(0));
    expect(candidates.localVideos(ids: {_id(0)}), isEmpty);
    expect(requests, isEmpty);
  });

  test('local music deduplicates saved/history entries and respects limits',
      () async {
    await MusicLibraryService.forProfile(db, db.profileId).save(
        MusicLibraryEntry(
            kind: MusicLibraryKind.song, id: _id(1), title: 'Song'));
    await db.recordPlaybackHistory(
        PlaybackHistoryOrigin.music,
        HistoryVideoCache(_id(1), 'Song', 'Artist', '',
            musicMetadata:
                const MusicMetadata(title: 'Song', artist: 'Artist')));
    await db.recordPlaybackHistory(
        PlaybackHistoryOrigin.music,
        HistoryVideoCache(_id(2), 'Song 2', 'Artist', '',
            musicMetadata:
                const MusicMetadata(title: 'Song 2', artist: 'Artist')));
    final candidates = RecommendationCandidates(db, api: api);

    expect(
        candidates.localMusic().map((item) => item.videoId), [_id(1), _id(2)]);
    expect(
        candidates.localMusic(limit: 1).map((item) => item.videoId), [_id(1)]);
    expect(candidates.localMusic(limit: 0), isEmpty);
    expect(
        candidates.localMusic(limit: 1, ids: {_id(2)}).single.videoId, _id(2));
    expect(requests, isEmpty);
  });

  test(
      'unplayed saved playlists seed only their matching domain without learning',
      () async {
    await _savePlaylists([
      Playlist(
          title: 'Videos',
          playlistId: 'local:videos',
          author: '',
          videoCount: 1,
          videos: [Video(videoId: _id(1), title: 'Saved video')]),
      Playlist(
          title: 'Music',
          playlistId: 'local:music',
          author: '',
          videoCount: 1,
          videos: [
            Video(videoId: _id(2), title: 'Marked song', author: 'Artist')
          ]),
      Playlist(
          title: 'Mixed',
          playlistId: 'local:mixed',
          author: '',
          videoCount: 2,
          videos: [
            Video(videoId: _id(3), title: 'Another video'),
            Video(
                videoId: _id(4),
                title: 'Tagged song',
                musicMetadata: const MusicMetadata(
                    title: 'Tagged song', artist: 'Artist')),
          ]),
    ]);
    await MusicLibraryService.forProfile(db, db.profileId)
        .markLocalPlaylist('local:music');
    final candidates = RecommendationCandidates(db, api: api);
    final stored = db.getSettings(localPlaylistsSetting)?.value;

    expect(
        candidates.localVideos().map((item) => item.videoId), [_id(1), _id(3)]);
    final music = candidates.localMusic();
    expect(music.map((item) => item.videoId), [_id(2), _id(4)]);
    expect(music.first.artists, ['Artist']);
    expect(music.every((item) => item.playbackVideo == null), isTrue);
    expect(candidates.listeningHistory(), isEmpty);
    expect(db.getLocalHistory(), isEmpty);
    expect(db.getSettings('recommendations-video-v1'), isNull);
    expect(db.getSettings('recommendations-music-v1'), isNull);
    expect(db.getSettings(localPlaylistsSetting)?.value, stored);
    expect(requests, isEmpty);
  });

  test('playlist seeds follow saved songs and history within each shared cap',
      () async {
    await MusicLibraryService.forProfile(db, db.profileId).save(
        MusicLibraryEntry(
            kind: MusicLibraryKind.song, id: _id(1), title: 'Bookmarked song'));
    await db.recordPlaybackHistory(
        PlaybackHistoryOrigin.music,
        HistoryVideoCache(_id(2), 'Listen', 'Artist', '',
            musicMetadata:
                const MusicMetadata(title: 'Listen', artist: 'Artist')));
    await db.recordPlaybackHistory(PlaybackHistoryOrigin.video,
        HistoryVideoCache(_id(3), 'Watched video', 'Uploader', ''));
    await _savePlaylists([
      Playlist(
          title: 'Videos',
          playlistId: 'local:videos',
          author: '',
          videoCount: 101,
          videos: [
            Video(videoId: _id(3), title: 'Duplicate watched video'),
            for (var i = 10; i < 110; i++)
              Video(videoId: _id(i), title: 'Saved video $i'),
          ]),
      Playlist(
          title: 'Music',
          playlistId: 'local:music',
          author: '',
          videoCount: 102,
          videos: [
            Video(videoId: _id(1), title: 'Duplicate bookmark'),
            Video(videoId: _id(2), title: 'Duplicate listen'),
            for (var i = 110; i < 210; i++)
              Video(videoId: _id(i), title: 'Saved song $i'),
          ]),
    ]);
    await MusicLibraryService.forProfile(db, db.profileId)
        .markLocalPlaylist('local:music');
    final source = _CountingService(httpClient: client);
    final candidates = RecommendationCandidates(db, api: source);

    final videos = candidates.localVideos(limit: 1000);
    expect(videos, hasLength(80));
    expect(videos.take(2).map((item) => item.videoId), [_id(3), _id(10)]);
    expect(videos.map((item) => item.videoId).toSet(), hasLength(80));
    final music = candidates.localMusic(limit: 1000);
    expect(music, hasLength(80));
    expect(
        music.take(3).map((item) => item.videoId), [_id(1), _id(2), _id(110)]);
    expect(music.map((item) => item.videoId).toSet(), hasLength(80));
    expect(
        candidates
            .localVideos(limit: 1, admit: (v) => v.videoId != _id(3))
            .single
            .videoId,
        _id(10));
    expect(candidates.localMusic(ids: {_id(209), _id(210)}).single.videoId,
        _id(209));
    expect(source.playlistReads, 1);

    await _savePlaylists([]);
    expect(candidates.localVideos(ids: {_id(10)}), isEmpty);
    expect(candidates.localMusic(ids: {_id(209)}), isEmpty);
    expect(source.playlistReads, 2);
    expect(requests, isEmpty);
  });

  test('Watch sources follow Watch Later membership and Music changes',
      () async {
    final candidates = RecommendationCandidates(db, api: api);
    final account =
        WatchVideoAccount.fromServer(await db.getCurrentlySelectedServer());
    final row = Video(videoId: _id(1), title: 'Listed', isListed: true);
    Video bound() => candidates.bindWatchSources([row]).single;

    expect(bound().canRoutePublicly, isTrue);
    await api.appendLocalPlaylistEntries(localWatchLaterId, [
      row.copyWith(isListed: false, watchSource: account),
      Video(videoId: _id(2), title: 'Unrelated'),
    ]);
    expect(bound().watchSource, account);
    expect(bound().canRoutePublicly, isFalse);
    expect(db.getLocalHistory(), isEmpty);

    await MusicLibraryService.forProfile(db, db.profileId)
        .markLocalPlaylist(localWatchLaterId);
    expect(bound().canRoutePublicly, isTrue);
    await db.deleteSetting(musicLibrarySettingName);
    expect(bound().watchSource, account);

    final saved = api.getLocalPlaylists().single.videos.first;
    expect(
        await api.removeLocalPlaylistEntry(localWatchLaterId, saved), isTrue);
    expect(bound().canRoutePublicly, isTrue);
    expect(requests, isEmpty);
  });

  test('sparse Watch history keeps fresh ranking metadata', () async {
    final account =
        WatchVideoAccount.fromServer(await db.getCurrentlySelectedServer());
    final row = Video(
        videoId: _id(1),
        title: 'Listed',
        isListed: true,
        authorId: 'UCaaaaaaaaaaaaaaaaaaaaaa',
        lengthSeconds: 180,
        keywords: ['astronomy']);
    await db.recordPlaybackHistory(
        PlaybackHistoryOrigin.video,
        HistoryVideoCache(row.videoId, 'Account title', 'Creator', '')
          ..rememberPlaybackSource(
              row.copyWith(isListed: false, watchSource: account),
              profileId: db.profileId));
    final bound =
        RecommendationCandidates(db, api: api).bindWatchSources([row]).single;
    expect(bound.watchSource, account);
    expect(bound.title, 'Account title');
    expect(bound.authorId, row.authorId);
    expect(bound.lengthSeconds, row.lengthSeconds);
    expect(bound.keywords, row.keywords);
    expect(requests, isEmpty);
  });

  test('private Watch placeholders suppress matching public previews',
      () async {
    final row = Video(videoId: _id(1), title: 'Listed', isListed: true);
    await db.recordPlaybackHistory(PlaybackHistoryOrigin.video,
        HistoryVideoCache(row.videoId, Video.privatePlaceholderTitle, '', ''));
    final candidates = RecommendationCandidates(db, api: api);
    expect(candidates.bindWatchSources([row]), isEmpty);
    expect(requests, isEmpty);
  });

  test('a bound Watch event takes precedence over an older saved account',
      () async {
    final server = await db.getCurrentlySelectedServer();
    final account = WatchVideoAccount.fromServer(server);
    final former =
        WatchVideoAccount.fromServer(server.copyWith(id: 'previous'));
    final row = Video(videoId: _id(1), title: 'Public copy', isListed: true);
    await api.appendLocalPlaylistEntries(localWatchLaterId, [
      row.copyWith(title: 'Saved', isListed: false, watchSource: former),
    ]);
    await db.recordPlaybackHistory(
        PlaybackHistoryOrigin.video,
        HistoryVideoCache(row.videoId, 'Watched', 'Channel', '')
          ..rememberPlaybackSource(
              row.copyWith(isListed: false, watchSource: account),
              profileId: db.profileId));
    final candidates = RecommendationCandidates(db, api: api);
    for (final item in [
      candidates.localVideos(ids: {row.videoId}).single,
      candidates.bindWatchSources([row]).single,
    ]) {
      expect(item.watchSource, account);
      expect(item.title, 'Watched');
      expect(item.canRoutePublicly, isFalse);
    }
    expect(requests, isEmpty);
  });

  test('private duplicates cannot become local seeds or consume the limit',
      () async {
    final hidden = Video(videoId: _id(1), title: 'Listed', isListed: true);
    final available = Video(videoId: _id(2), title: 'Still available');
    await api
        .appendLocalPlaylistEntries(localWatchLaterId, [hidden, available]);
    await db.recordPlaybackHistory(
        PlaybackHistoryOrigin.video,
        HistoryVideoCache(
            hidden.videoId, Video.privatePlaceholderTitle, '', ''));
    final candidates = RecommendationCandidates(db, api: api);
    expect(candidates.localVideos(limit: 1).single.videoId, available.videoId);
    expect(candidates.localVideos(ids: {hidden.videoId}), isEmpty);
    expect(requests, isEmpty);
  });

  test('saved songs cannot starve the separate recent listening pool',
      () async {
    await MusicLibraryService.forProfile(db, db.profileId).importSongs([
      for (var i = 0; i < 20; i++)
        MusicLibraryEntry(
            kind: MusicLibraryKind.song, id: _id(i), title: 'Saved song $i'),
    ]);
    await db.recordPlaybackHistory(
        PlaybackHistoryOrigin.music,
        HistoryVideoCache(_id(21), 'Older listen', 'Artist', '',
            musicMetadata:
                const MusicMetadata(title: 'Older listen', artist: 'Artist'))
          ..created = DateTime(2026, 1, 1));
    await db.recordPlaybackHistory(
        PlaybackHistoryOrigin.music,
        HistoryVideoCache(_id(22), 'Recent listen', 'Artist', '',
            musicMetadata:
                const MusicMetadata(title: 'Recent listen', artist: 'Artist'))
          ..created = DateTime(2026, 1, 2));
    await db.recordPlaybackHistory(
        PlaybackHistoryOrigin.video,
        HistoryVideoCache(_id(23), 'Recent video', 'Uploader', '')
          ..created = DateTime(2026, 1, 3));
    final candidates = RecommendationCandidates(db, api: api);

    expect(candidates.localMusic(limit: 2).map((item) => item.videoId),
        isNot(contains(_id(22))));
    expect(candidates.listeningHistory().map((item) => item.videoId),
        [_id(22), _id(21)]);
    expect(candidates.listeningHistory(limit: 1).single.videoId, _id(22));
    expect(candidates.listeningHistory(limit: 0), isEmpty);
    expect(requests, isEmpty);
  });

  test('history keeps the linked occurrence of two identically named artists',
      () async {
    const id = 'UCabcdefghijklmnopqrstuv';
    const metadata =
        MusicMetadata(title: 'Duet', artist: 'River, River', artistCredits: [
      MusicArtistCredit(name: 'River'),
      MusicArtistCredit(name: 'River', id: id),
    ]);
    await db.recordPlaybackHistory(
        PlaybackHistoryOrigin.music,
        HistoryVideoCache(_id(21), 'Duet', 'River, River', '',
            musicMetadata: metadata));
    final track =
        RecommendationCandidates(db, api: api).listeningHistory().single;
    expect(
        track.toVideo().musicMetadata!.artistCredits.map((credit) => credit.id),
        [null, id]);
    final ambiguous = MusicArtistCredit.fromCatalog(
        ['River', 'River'], [const MusicArtist(name: 'River', id: id)]);
    expect(ambiguous.map((credit) => credit.id), [null, null]);
  });

  test('older listens reuse a verified cover from the active profile',
      () async {
    const cover = 'https://lh3.googleusercontent.com/saved-cover';
    final frame = '/vi/${_id(1)}/default.jpg';
    final listen = HistoryVideoCache(_id(1), 'Song', 'Artist', frame,
        musicMetadata:
            MusicMetadata(title: 'Song', artist: 'Artist', thumbnails: [
          ImageObject(null, frame, 320, 180),
        ]));
    await db.recordPlaybackHistory(PlaybackHistoryOrigin.music, listen);
    final candidates = RecommendationCandidates(db, api: api);
    final uncached = candidates.listeningHistory().single;
    expect(uncached.thumbnails, isEmpty);
    expect(uncached.displayThumbnails.single.url, frame);

    await MusicLibraryService.forProfile(db, db.profileId).save(
        MusicLibraryEntry(
            kind: MusicLibraryKind.song,
            id: _id(1),
            title: 'Saved title',
            thumbnails: [ImageObject(null, cover, 512, 512)]));
    final current = candidates.listeningHistory().single;
    expect(current.title, 'Song');
    expect(current.thumbnails.single.url, cover);
    expect(current.displayThumbnails.map((image) => image.url), [cover, frame]);
    expect(current.videoThumbnails.single.url, frame);

    final other = await db.createProfile('Another listener');
    await db.useProfile(other.id);
    await db.recordPlaybackHistory(PlaybackHistoryOrigin.music, listen);
    expect(candidates.listeningHistory(), isEmpty);
    final otherListen =
        RecommendationCandidates(db, api: api).listeningHistory().single;
    expect(otherListen.thumbnails, isEmpty);
    expect(otherListen.displayThumbnails.single.url, frame);
    expect(requests, isEmpty);
  });

  test('old profile providers cannot read the newly selected library',
      () async {
    await db.recordPlaybackHistory(PlaybackHistoryOrigin.video,
        HistoryVideoCache(_id(1), 'Old profile', 'Uploader', ''));
    await _savePlaylists([
      Playlist(
          title: 'Old playlist',
          playlistId: 'local:saved',
          author: '',
          videoCount: 1,
          videos: [Video(videoId: _id(2), title: 'Old saved video')]),
    ]);
    final candidates = RecommendationCandidates(db, api: api);
    final next = await db.createProfile('Next person');
    await db.useProfile(next.id);
    await _savePlaylists([
      Playlist(
          title: 'New playlist',
          playlistId: 'local:saved',
          author: '',
          videoCount: 1,
          videos: [Video(videoId: _id(3), title: 'New saved video')]),
    ]);

    expect(candidates.localVideos(), isEmpty);
    expect(candidates.localMusic(), isEmpty);
    expect(candidates.listeningHistory(), isEmpty);
    await expectLater(candidates.discoverVideos(query: 'test'),
        throwsA(isA<RecommendationCandidatesCancelled>()));
    expect(
        RecommendationCandidates(db, api: api)
            .localVideos()
            .map((item) => item.videoId),
        [_id(3)]);
    expect(requests, isEmpty);
  });

  test('cold profile without a query does not invent a remote seed', () async {
    expect(
        await RecommendationCandidates(db, api: api).discoverVideos(), isEmpty);
    expect(requests, isEmpty);
  });

  test('explicit video searches skip the local seed lookup', () async {
    final source = _CountingService(httpClient: client);
    final candidates = RecommendationCandidates(db, api: source);
    await candidates.discoverVideos(query: 'astronomy');
    expect(requests.single.url.queryParameters['q'], 'astronomy');
    expect(source.playlistReads, 0);

    await candidates.discoverVideos();
    expect(source.playlistReads, 1);
    expect(requests, hasLength(1));
  });

  test('video search makes one bounded unenriched selected-instance request',
      () async {
    respond = (request) async => http.Response(
        jsonEncode([
          _video(0, title: '[Private video]'),
          _video(1, title: 'Blocked title'),
          for (var i = 2; i < 65; i++) _video(i),
          _video(2),
        ]),
        200,
        request: request);
    await db.saveFilter(VideoFilter(value: 'Blocked')..hideFromFeed = true);
    final videos = await RecommendationCandidates(db, api: api)
        .discoverVideos(query: '  sample\nquery  ');

    expect(requests, hasLength(1));
    expect(requests.single.url.path, '/api/v1/search');
    expect(requests.single.url.queryParameters['q'], 'sample query');
    expect(videos, hasLength(40));
    expect(videos.first.videoId, _id(2));
    expect(videos.map((item) => item.videoId).toSet(), hasLength(40));
    expect(videos.every((item) => item.playbackConnection == null), isTrue);
  });

  test('related pool reads one seed and strips stream-bearing metadata',
      () async {
    respond = (request) async => http.Response(
        jsonEncode({
          ..._video(1),
          'recommendedVideos': [
            _video(1),
            {
              ..._video(2),
              'likeCount': 12,
              'publishedText': '2 days ago',
              'dashUrl': 'https://invidious.example/manifest?token=temporary',
              'hlsUrl': 'https://invidious.example/live?token=temporary',
            },
          ],
        }),
        200,
        request: request);
    late Map<String, VideoDiscoverySubject> subjects;
    final videos = await RecommendationCandidates(db, api: api).discoverVideos(
        seed: Video(videoId: _id(1), title: 'Seed'),
        onSubjects: (value) => subjects = value);

    expect(requests, hasLength(1));
    expect(requests.single.url.path, '/api/v1/videos/${_id(1)}');
    expect(videos.map((item) => item.videoId), [_id(2)]);
    expect(subjects, {_id(2): (query: null, relatedSeedId: _id(1))});
    expect(videos.single.dashUrl, isNull);
    expect(videos.single.hlsUrl, isNull);
    expect(videos.single.likeCount, 12);
    expect(videos.single.publishedText, '2 days ago');
  });

  test('related discovery sends an unlisted history seed only to its account',
      () async {
    final owner = await db.getCurrentlySelectedServer();
    final other = owner.copyWith(id: 'other-account');
    await db.upsertServer(other);
    await db.useServer(other);
    final seed = Video(
        videoId: _id(1),
        title: 'Unlisted',
        isListed: false,
        watchSource: WatchVideoAccount.fromServer(owner));
    await db.recordPlaybackHistory(
        PlaybackHistoryOrigin.video,
        HistoryVideoCache(seed.videoId, seed.title!, 'Uploader', '')
          ..rememberPlaybackSource(seed, profileId: db.profileId));
    final candidates = RecommendationCandidates(db, api: api);
    final saved = candidates.localVideos().single;
    expect(saved.watchSource, seed.watchSource);
    expect(await candidates.discoverVideos(seed: saved), isEmpty);
    expect(await candidates.discoverVideos(), isEmpty);
    expect(
        await candidates.discoverVideos(
            seed: Video(videoId: _id(3), title: Video.privatePlaceholderTitle)),
        isEmpty);
    expect(requests, isEmpty);

    await db.useServer(owner);
    respond = (request) async => http.Response(
        jsonEncode({
          ..._video(1),
          'recommendedVideos': [_video(2)],
        }),
        200,
        request: request);
    expect(
        (await candidates.discoverVideos(seed: saved)).single.videoId, _id(2));
    expect(requests.single.url.path, '/api/v1/videos/${seed.videoId}');
  });

  test('an offline history card needs provenance before seeding discovery',
      () async {
    final other = await db.getCurrentlySelectedServer();
    const owner = Server(id: 'original', url: 'https://original.example');
    await db.upsertServer(owner);
    await db.useServer(other);
    final entry = HistoryVideoCache(_id(1), 'Downloaded video', 'Uploader', '',
        playedFromDownload: true, downloadAccountId: owner.accountId);
    await db.recordPlaybackHistory(PlaybackHistoryOrigin.video, entry);
    respond = (request) async => http.Response(
        jsonEncode({
          ..._video(1),
          'recommendedVideos': [_video(2)],
        }),
        200,
        request: request);

    final candidates = RecommendationCandidates(db, api: api);
    final saved = candidates.localVideos().single;
    expect(saved.videoId, entry.videoId);
    expect(await candidates.discoverVideos(seed: saved), isEmpty);
    expect(await candidates.discoverVideos(), isEmpty);
    expect(requests, isEmpty);

    entry.rememberPlaybackSource(
        Video(
            videoId: entry.videoId,
            watchSource: WatchVideoAccount.fromServer(owner)),
        profileId: db.profileId);
    await db.recordPlaybackHistory(PlaybackHistoryOrigin.video, entry);
    final bound = candidates.localVideos().single;
    expect(
        RecommendationCandidates.canUseRelatedVideoSeed(bound, owner), isTrue);
    expect(
        RecommendationCandidates.canUseRelatedVideoSeed(bound, other), isFalse);

    entry.rememberPlaybackSource(Video(videoId: entry.videoId, isListed: true),
        profileId: db.profileId);
    await db.recordPlaybackHistory(PlaybackHistoryOrigin.video, entry);
    expect((await candidates.discoverVideos()).single.videoId, _id(2));
    expect(requests.single.url.path, '/api/v1/videos/${entry.videoId}');
  });

  test('cached discovery searches use the current content filters', () async {
    respond = (request) async => http.Response(
        jsonEncode([
          {..._video(0), 'isUpcoming': true},
          {
            ..._video(1, title: 'Filtered title'),
            'dashUrl': 'https://invidious.example/manifest?token=temporary',
          },
          _video(2),
        ]),
        200,
        request: request);
    await db.saveFilter(VideoFilter(value: 'Filtered')..hideFromFeed = true);
    final source = RecommendationCandidates(db, api: api);

    final initial = await source.discoverVideos(query: 'same query');
    expect(initial.map((video) => video.videoId), [_id(2)]);

    await db.deleteFilter(db.getAllFilters().single);
    final updated = await source.discoverVideos(query: 'same query');
    expect(updated.map((video) => video.videoId), [_id(1), _id(2)]);
    expect(updated.first.dashUrl, isNull);
    expect(requests, hasLength(1));
  });

  test('explicit refresh gets fresh pages and retains the last nonempty page',
      () async {
    respond = (request) async {
      final page = int.parse(request.url.queryParameters['page']!);
      return http.Response(jsonEncode([if (page <= 2) _video(page)]), 200,
          request: request);
    };
    final source = RecommendationCandidates(db, api: api);
    Future<List<String>> ids({bool refresh = false}) async {
      final videos = await source.discoverVideos(
          query: 'animation', forceRefresh: refresh);
      return videos.map((v) => v.videoId).toList();
    }

    expect(await ids(), [_id(1)]); // Background topic preparation.
    expect(await ids(refresh: true), [_id(1)]);
    expect(await ids(refresh: true), [_id(2)]);
    expect(await ids(), [_id(2)]);
    expect(await ids(refresh: true), [_id(2)]);
    expect(await ids(refresh: true), [_id(1)]);
    expect(requests.map((r) => r.url.queryParameters['page']),
        ['1', '1', '2', '3', '1']);
  });

  test('topic prefetch preserves the restored For You search page', () async {
    respond = (request) async {
      final page = int.parse(request.url.queryParameters['page']!);
      return http.Response(jsonEncode([_video(page)]), 200, request: request);
    };
    final source = RecommendationCandidates(db, api: api);
    final chip = await source.discoverVideos(queries: ['animation']);
    expect(chip.single.videoId, _id(1));

    final pages = {'animation': 2};
    final fresh = await source.discoverVideos(
        queries: ['animation'],
        forceRefresh: true,
        restoredPage: (query) => pages[query],
        onNextPage: (query, page) => pages[query] = page);
    expect(fresh.single.videoId, _id(2));
    expect(pages, {'animation': 3});
    expect(requests.map((r) => r.url.queryParameters['page']), ['1', '2']);
  });

  test('late topic preparation cannot rewind a refreshed search', () async {
    final started = Completer<void>();
    final slowPage = Completer<void>();
    var count = 0;
    respond = (request) async {
      final index = ++count;
      if (index == 1) {
        started.complete();
        await slowPage.future;
      }
      return http.Response(jsonEncode([_video(index)]), 200, request: request);
    };
    final source = RecommendationCandidates(db, api: api);
    final preparing = source.discoverVideos(query: 'animation');
    await started.future;
    final fresh =
        await source.discoverVideos(query: 'animation', forceRefresh: true);
    slowPage.complete();
    await preparing;
    expect(fresh.single.videoId, _id(2));
    expect((await source.discoverVideos(query: 'animation')).single.videoId,
        _id(2));
    expect(
        (await source.discoverVideos(query: 'animation', forceRefresh: true))
            .single
            .videoId,
        _id(3));
    expect(requests.map((r) => r.url.queryParameters['page']), ['1', '1', '2']);
  });

  test('Flow queries and selected subscription feed share three requests',
      () async {
    const account = Server(
        id: 'followed-profile-account',
        url: 'https://invidious.example',
        authToken: 'test-only');
    await db.upsertServer(account);
    await db.useServer(account);
    respond = (request) async {
      final feed = request.url.path == '/api/v1/auth/feed';
      final index =
          request.url.queryParameters['q'] == 'first interest' ? 1 : 2;
      return http.Response(
          jsonEncode(feed
              ? {
                  'videos': [_video(3)],
                  'notifications': [],
                }
              : [_video(index)]),
          200,
          request: request);
    };
    final provider = RecommendationCandidates(db, api: api);
    final videos = await provider.discoverVideos(
      queries: [
        'first interest',
        'first interest',
        'second interest',
        'unused'
      ],
      includeSubscriptions: true,
    );
    expect(requests.map((request) => request.url.path),
        ['/api/v1/search', '/api/v1/search', '/api/v1/auth/feed']);
    expect(videos.map((video) => video.videoId), [_id(1), _id(2), _id(3)]);

    await provider
        .discoverVideos(queries: ['first interest', 'second interest']);
    expect(requests, hasLength(3), reason: 'reuse in-connection query results');
  });

  test('visible searches publish independently at most two at a time',
      () async {
    final started = <String, Completer<void>>{
      for (final query in ['first', 'second', 'third']) query: Completer<void>()
    };
    final replies = {
      for (final query in started.keys) query: Completer<void>()
    };
    var active = 0;
    var peak = 0;
    respond = (request) async {
      final query = request.url.queryParameters['q']!;
      active++;
      if (active > peak) peak = active;
      started[query]!.complete();
      await replies[query]!.future;
      active--;
      return http.Response(
          jsonEncode([_video(started.keys.toList().indexOf(query) + 1)]), 200,
          request: request);
    };
    final snapshots = <List<String>>[];
    final result = RecommendationCandidates(db, api: api).discoverVideos(
        queries: started.keys.toList(),
        onPartialResults: (videos) =>
            snapshots.add(videos.map((video) => video.videoId).toList()));
    await started['second']!.future;
    expect(started['third']!.isCompleted, isFalse);
    replies['second']!.complete();
    await started['third']!.future;
    expect(snapshots, [
      [_id(2)]
    ]);
    replies['third']!.complete();
    replies['first']!.complete();
    expect(
        (await result).map((video) => video.videoId), [_id(1), _id(2), _id(3)]);
    expect(peak, 2);
  });

  test('overlapping pages fill from unique tails without extra requests',
      () async {
    const queries = ['astronomy', 'spaceflight', 'telescopes'];
    respond = (request) async {
      final source = queries.indexOf(request.url.queryParameters['q']!);
      expect(source, isNonNegative);
      return http.Response(
          jsonEncode([
            for (var i = 0; i < 14; i++) _video(i),
            for (var i = 0; i < 6; i++) _video(14 + 6 * source + i),
          ]),
          200,
          request: request);
    };
    final provider = RecommendationCandidates(db, api: api);
    late Map<String, VideoDiscoverySubject> subjects;
    final snapshots = <List<String>>[];
    final result = await provider.discoverVideos(
        queries: queries,
        onPartialResults: (videos) =>
            snapshots.add(videos.map((video) => video.videoId).toList()),
        onSubjects: (value) => subjects = value);
    expect(requests.map((r) => r.url.queryParameters['q']),
        unorderedEquals(queries));
    expect(requests.every((r) => r.url.queryParameters['page'] == '1'), isTrue);
    final ids = result.map((v) => v.videoId).toList();
    expect(ids, unorderedEquals(List.generate(32, _id)));
    expect(snapshots.map((p) => p.length), [20, 26, 32]);
    expect(snapshots.every((p) => p.toSet().length == p.length), isTrue);
    expect(subjects[_id(0)]?.query, queries.first);
    for (var source = 0; source < queries.length; source++) {
      expect(subjects[_id(14 + 6 * source)]?.query, queries[source]);
    }
    final cached = await provider.discoverVideos(
        queries: queries, admit: (video) => video.videoId != _id(0));
    expect(cached.map((v) => v.videoId), ids.where((id) => id != _id(0)));
    expect(requests, hasLength(3));
  });

  test('thin pages lend slots to admitted candidates beyond a fixed share',
      () async {
    respond = (request) async {
      final page = switch (request.url.queryParameters['q']) {
        'long' => [for (var i = 0; i < 60; i++) _video(i)],
        'short' => [_video(99)],
        _ => <Map<String, Object?>>[],
      };
      return http.Response(jsonEncode(page), 200, request: request);
    };
    final videos = await RecommendationCandidates(db, api: api).discoverVideos(
        queries: ['long', 'short', 'empty'], admit: (v) => v.videoId != _id(0));
    expect(videos, hasLength(40));
    expect(videos.map((v) => v.videoId),
        [_id(1), _id(99), for (var i = 2; i <= 39; i++) _id(i)]);
    expect(requests, hasLength(3));
  });

  test('invalidating discovery prevents pending 429 retry and next query',
      () async {
    var current = true;
    api = Service(
        httpClient: client,
        wait: (_) async {
          current = false;
        });
    respond = (request) async =>
        http.Response('', 429, request: request, headers: {'retry-after': '1'});
    await expectLater(
        RecommendationCandidates(db, api: api).discoverVideos(
            queries: ['first', 'second'], isCurrent: () => current),
        throwsA(isA<RecommendationCandidatesCancelled>()));
    expect(requests, hasLength(1));
    expect(requests.single.url.queryParameters['q'], 'first');
  });

  test('changing account discards an in-flight discovery response', () async {
    final response = Completer<http.Response>();
    final started = Completer<void>();
    respond = (request) {
      started.complete();
      return response.future;
    };
    final future =
        RecommendationCandidates(db, api: api).discoverVideos(query: 'pending');
    final expectation = expectLater(future, throwsA(anything));
    await started.future;
    const next = Server(
        id: 'second-account',
        url: 'https://invidious.example',
        authToken: 'test-only-token');
    await db.upsertServer(next);
    await db.useServer(next);
    response.complete(
        http.Response(jsonEncode([_video(1)]), 200, request: requests.single));

    await expectation;
    expect(requests, hasLength(1));
  });

  test('music discovery delegates once and returns bounded catalog-only tracks',
      () async {
    final catalog = _MusicCatalog()
      ..tracks = [
        for (var i = 0; i < 12; i++)
          MusicTrack(
            videoId: _id(i),
            title: 'Song $i',
            artists: const ['Artist', 'Guest', 'Artist'],
            artistLinks: const [
              MusicArtist(name: 'Artist', id: 'UC1234567890123456789012'),
              MusicArtist(name: 'Artist', id: 'UCabcdefghijklmnopqrstuv'),
            ],
            playbackVideo: Video(
                videoId: _id(i), hlsUrl: 'https://invidious.example/stream'),
          ),
      ];
    final tracks =
        await RecommendationCandidates(db, api: api, musicCatalog: catalog)
            .discoverMusic(artist: '  Artist  ');

    expect(catalog.calls, 1);
    expect(catalog.artist, 'Artist');
    expect(tracks, hasLength(6));
    expect(tracks.first.artists, ['Artist', 'Guest', 'Artist']);
    expect(tracks.first.musicMetadata.artistCredits.map((credit) => credit.id),
        ['UC1234567890123456789012', null, 'UCabcdefghijklmnopqrstuv']);
    expect(tracks.every((track) => track.playbackVideo == null), isTrue);
    expect(requests, isEmpty);
  });

  test('a revoked shelf discards a pending music batch', () async {
    var current = true;
    final catalog = _MusicCatalog()..pending = Completer<List<MusicTrack>>();
    final source = RecommendationCandidates(db,
        api: api, musicCatalog: catalog, isCurrent: () => current);
    final result = source.discoverMusic();
    final expectation =
        expectLater(result, throwsA(isA<RecommendationCandidatesCancelled>()));
    await Future<void>.delayed(Duration.zero);
    current = false;
    catalog.pending!.complete([MusicTrack(videoId: _id(1), title: 'Old song')]);

    await expectation;
  });
}
