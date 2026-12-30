import 'dart:async';
import 'dart:io';
import 'dart:ui'
    show PointerDeviceKind, SemanticsAction, SemanticsRole, TextBox;

import 'package:auto_route/auto_route.dart' show AutoRoute, DeepLink;
import 'package:back_button_interceptor/back_button_interceptor.dart';
import 'package:clipious/app/states/app.dart';
import 'package:clipious/content_filter/community_filter.dart';
import 'package:clipious/content_filter/community_filter_widgets.dart';
import 'package:clipious/downloads/models/download_formats.dart';
import 'package:clipious/downloads/models/download_playback_provenance.dart';
import 'package:clipious/downloads/models/downloaded_video.dart';
import 'package:clipious/downloads/services/download_storage.dart';
import 'package:clipious/downloads/states/download_manager.dart';
import 'package:clipious/globals.dart';
import 'package:clipious/home/models/db/home_layout.dart';
import 'package:clipious/l10n/generated/app_localizations.dart';
import 'package:clipious/main.dart' show isTv;
import 'package:clipious/network/gateway_session_bridge.dart';
import 'package:clipious/network/content_link.dart';
import 'package:clipious/network/http_request_cancellation.dart';
import 'package:clipious/network/nerdvpn_access.dart';
import 'package:clipious/network/network_proxy.dart';
import 'package:clipious/network/socks_proxy.dart';
import 'package:clipious/music/models/music_album.dart';
import 'package:clipious/music/models/music_card_origin.dart';
import 'package:clipious/music/models/local_music_track.dart';
import 'package:clipious/music/services/local_music_library.dart';
import 'package:clipious/music/models/music_artist.dart';
import 'package:clipious/music/models/music_artist_identity.dart';
import 'package:clipious/music/models/music_artist_page.dart';
import 'package:clipious/music/models/music_catalog_search.dart';
import 'package:clipious/music/models/music_charts.dart';
import 'package:clipious/music/models/music_chart_preferences.dart';
import 'package:clipious/music/services/music_chart_providers.dart';
import 'package:clipious/music/views/screens/music_discovery.dart';
import 'package:clipious/music/views/components/music_ranked_chart.dart';
import 'package:clipious/music/models/on_device_music_entry.dart';
import 'package:clipious/music/models/music_collection.dart';
import 'package:clipious/music/models/music_collection_order.dart';
import 'package:clipious/music/models/music_library_entry.dart';
import 'package:clipious/music/models/music_lyrics.dart';
import 'package:clipious/music/models/music_playlist.dart';
import 'package:clipious/music/models/music_track.dart';
import 'package:clipious/music/models/music_song_row_swipe_action.dart';
import 'package:clipious/music/models/music_song_tap_queue_scope.dart';
import 'package:clipious/music/services/cached_music.dart';
import 'package:clipious/music/services/invidious_music_catalog_service.dart';
import 'package:clipious/music/services/music_catalog_service.dart';
import 'package:clipious/music/models/music_song_selection.dart';
import 'package:clipious/music/views/components/music_library_search_results.dart';
import 'package:clipious/music/services/music_library_service.dart';
import 'package:clipious/music/services/music_visibility.dart';
import 'package:clipious/music/services/music_listening_history.dart';
import 'package:clipious/music/services/music_offline_lyrics.dart';
import 'package:clipious/music/services/music_online_recents.dart';
import 'package:clipious/music/views/components/music_player.dart';
import 'package:clipious/music/views/components/music_playlist_recommendation_toggle.dart';
import 'package:clipious/music/views/screens/music.dart';
import 'package:clipious/music/views/screens/music_library.dart';
import 'package:clipious/music/views/components/community_music_artwork.dart';
import 'package:clipious/music/views/components/music_alternate_upload_button.dart';
import 'package:clipious/music/views/components/music_collection_sort_menu.dart';
import 'package:clipious/player/models/named_music_queue.dart';
import 'package:clipious/player/models/music_selection_feedback.dart';
import 'package:clipious/player/models/media_command.dart';
import 'package:clipious/player/models/media_event.dart';
import 'package:clipious/player/models/playback_recovery.dart';
import 'package:clipious/player/models/recording_playback_failure.dart';
import 'package:clipious/player/states/player.dart';
import 'package:clipious/player/models/backend_playback.dart';
import 'package:clipious/player/models/playback_instance_fallback.dart';
import 'package:clipious/player/models/playback_queue.dart';
import 'package:clipious/player/models/playback_session.dart';
import 'package:clipious/player/views/components/player.dart';
import 'package:clipious/playlists/models/playlist.dart';
import 'package:clipious/playlists/models/playlist_reference.dart';
import 'package:clipious/playlists/services/playlist_load_session.dart';
import 'package:clipious/playlists/services/playlist_progress.dart';
import 'package:clipious/playlists/views/components/playlist_information.dart';
import 'package:clipious/router.dart';
import 'package:clipious/search/models/search_type.dart';
import 'package:clipious/service.dart' show Service, VideoLoadObserver;
import 'package:clipious/settings/states/settings.dart';
import 'package:clipious/settings/models/db/settings.dart';
import 'package:clipious/settings/models/db/server.dart';
import 'package:clipious/settings/models/instance_activity_preferences.dart';
import 'package:clipious/settings/models/errors/invidious_service_error.dart';
import 'package:clipious/settings/views/screens/browsing.dart';
import 'package:clipious/utils/interfaces/db.dart' show IDbClient;
import 'package:clipious/utils/models/image_object.dart';
import 'package:clipious/utils/sembast_sqflite_database.dart';
import 'package:clipious/utils/views/components/thumbnail.dart';
import 'package:clipious/videos/models/adaptive_format.dart';
import 'package:clipious/videos/models/db/history_video_cache.dart';
import 'package:clipious/videos/models/db/progress.dart';
import 'package:clipious/videos/models/music_metadata.dart';
import 'package:clipious/videos/models/sponsor_segment.dart';
import 'package:clipious/videos/models/video.dart';
import 'package:clipious/videos/models/watch_video_selection.dart';
import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart' show RenderParagraph;
import 'package:flutter/semantics.dart' show CustomSemanticsAction;
import 'package:flutter/services.dart';
import 'package:flutter_bloc/flutter_bloc.dart';
import 'package:flutter_test/flutter_test.dart';

import '../test_app_cubit.dart';
import '../test_player_cubit.dart';
import '../test_settings_cubit.dart';
import 'support/community_filter_fixture.dart';

const artist = MusicArtist(id: 'UCartist', name: 'Artist');

class _HeldLinkApp extends TestAppCubit {
  _HeldLinkApp(super.initialState);
  late bool Function() current;
  final result = Completer<PastedLinkAction>();

  @override
  Future<PastedLinkAction> submitPastedAppLink(String text,
      {bool music = false,
      Future<bool?> Function()? chooseOpen,
      bool Function()? isCurrent}) {
    current = isCurrent!;
    return result.future;
  }
}

class _CountedSearchTrack extends MusicTrack {
  _CountedSearchTrack(int index)
      : super(videoId: 'counted-$index', title: 'Result $index');
  int uploaderReads = 0;
  @override
  String? get uploaderChannelId {
    uploaderReads++;
    return super.uploaderChannelId;
  }
}

const first = MusicTrack(
    videoId: 'firstsong01',
    title: 'First song',
    artists: ['Artist'],
    artistLinks: [artist],
    albumId: 'MPREalbum',
    albumTitle: 'Album');
const second = MusicTrack(
    videoId: 'secondsong2',
    title: 'Second song',
    artists: ['Artist'],
    albumId: 'MPREalbum',
    albumTitle: 'Album');

class _HeldStoreChart
    implements RankedMusicChartGenreProvider, AppleStoreSongChart {
  final requests = <Completer<List<MusicChartEntry>>>[];
  final guards = <bool Function()>[];
  @override
  MusicChartProvider get provider => MusicChartProvider.appleMusic;
  @override
  bool supportsMarket(String market) => market == 'CA';
  @override
  Set<String> genresForMarket(String market) => {'pop'};
  @override
  String? editionLabel(String countryCode) => null;
  @override
  Uri? sourcePage(String market) => null;
  @override
  Uri? genreSourcePage(String market, String genre) => null;
  @override
  Uri? storeFeed(String market, String genre) =>
      Uri.https('fixture.example', '/$market/$genre');
  @override
  Future<List<MusicChartEntry>> fetch(String market,
          {int limit = 25, required bool Function() isCurrent}) async =>
      [];
  @override
  Future<List<MusicChartEntry>> fetchGenre(String market, String genre,
      {int limit = 25, required bool Function() isCurrent}) async {
    expect((market, genre), ('CA', 'pop'));
    return const [
      MusicChartEntry(
          title: 'Published single', artist: 'Artist', rank: 2, genres: {'pop'})
    ];
  }

  @override
  Future<List<MusicChartEntry>> fetchStoreSongs(String market, String genre,
      {required bool Function() isCurrent}) {
    expect((market, genre), ('CA', 'pop'));
    final reply = Completer<List<MusicChartEntry>>();
    requests.add(reply);
    guards.add(isCurrent);
    return reply.future;
  }
}

class _LibraryReads extends Service {
  int playlists = 0;

  @override
  List<Playlist> getLocalPlaylists({IDbClient? database}) {
    playlists++;
    return super.getLocalPlaylists(database: database);
  }
}

class _SavedPlaylistPages extends Service {
  final pages = <int>[];
  late Future<Playlist> Function(String, int) reply;

  @override
  Future<Playlist> getMusicPlaylistPage(String playlistId, int page,
      Server server, Future<void> Function() beforeRequest,
      {void Function(List<Video>)? onSourceVideos}) async {
    await beforeRequest();
    pages.add(page);
    final playlist = await reply(playlistId, page);
    onSourceVideos?.call(playlist.videos);
    return playlist;
  }
}

class _ArtistSearchEndpoint extends Service {
  final requests = <(String, SearchType, int, String)>[];

  @override
  Future<List<Object?>> searchMusicPage(
    String query,
    SearchType type,
    int page, {
    required Server server,
    required Future<void> Function() beforeRequest,
  }) async {
    await beforeRequest();
    requests.add((query, type, page, server.name));
    return const [];
  }
}

class _SongLinkBackup extends Service {
  final Server target;
  final requests = <Video>[];

  _SongLinkBackup(this.target);

  @override
  Future<Video?> fetchPlaybackInstanceFallback(Video original,
      {required bool Function() isCurrent,
      MissingMusicPlaybackRecovery? missingMusic}) async {
    requests.add(original);
    if (!isCurrent()) return null;
    return Video(
        videoId: original.videoId,
        title: 'Backup title',
        author: 'Backup artist',
        playbackConnection: BackendPlayback.instanceFallback(
            original.playbackConnection!.preferredServer, target));
  }
}

class _PlaylistTrackVisibility extends Service {
  final verified = <Video>[];

  @override
  Future<Video> verifyPlaylistMemberVisibility(Video video,
      {required bool Function() isCurrent}) async {
    if (!isCurrent()) return video;
    verified.add(video);
    return video.copyWith(isListed: true, watchSource: null);
  }
}

class _Catalog extends MusicCatalogService {
  final playlistOverlapRequests = <({
    String playlistId,
    List<String> savedIds,
    bool Function() isCurrent,
    void Function(List<MusicPlaylist>)? onProgress,
  })>[];
  Future<List<MusicPlaylist>>? playlistOverlap;

  @override
  Future<List<MusicPlaylist>> findPlaylistsWithSongsInCommon(
      String playlistId, List<String> savedPlaylistIds,
      {WatchVideoAccount? catalogAccount,
      void Function(List<MusicPlaylist>)? onProgress,
      required bool Function() isCurrent}) {
    playlistOverlapRequests.add((
      playlistId: playlistId,
      savedIds: List.of(savedPlaylistIds),
      isCurrent: isCurrent,
      onProgress: onProgress,
    ));
    return playlistOverlap ?? Future.value(const []);
  }

  final searches = <String>[];
  FutureOr<List<Server>> Function() readSearchBackups = () => const [];
  FutureOr<MusicCatalogSearchPage> Function(Server)? onBackupSearch;
  final backupSearches = <(String, int, Server)>[];

  @override
  Future<List<Server>> publicSearchBackups() async => readSearchBackups();

  @override
  Future<MusicCatalogSearchPage> searchPageOn(
    String query,
    MusicCatalogSearchType type,
    int page,
    Server backup, {
    bool Function()? isCurrent,
    bool verifySongs = false,
    void Function(List<MusicCatalogArtistHit>)? onArtistPreview,
  }) async {
    backupSearches.add((query, page, backup));
    if (onBackupSearch case final search?) return search(backup);
    return const MusicCatalogSearchPage(hits: [
      MusicCatalogSongHit(first),
    ], rawKeys: [
      'firstsong01'
    ]);
  }

  final artistSearches = <String>[];
  final playlistSearches = <String>[];
  final suggestionRequests = <({
    String query,
    HttpRequestCancellation? transport,
    bool Function()? isCurrent,
    Completer<List<String>> response,
  })>[];
  final pageRequests = <({
    String query,
    MusicCatalogSearchType type,
    int page,
    bool Function()? isCurrent,
    void Function(List<MusicCatalogArtistHit>)? onArtistPreview,
    Completer<MusicCatalogSearchPage> response,
  })>[];
  final verifiedPageRequests = <({
    String query,
    int page,
    bool Function()? isCurrent,
    Completer<MusicCatalogSearchPage> response,
  })>[];
  final progressivePageRequests = <({
    bool Function()? isCurrent,
    HttpRequestCancellation? cancellation,
    void Function(MusicCatalogSearchPage) onProgress,
    void Function(MusicCatalogSearchPage, Duration)? onCached,
  })>[];

  @override
  Future<MusicCatalogSearchPage> searchPageProgressively(
      String query, MusicCatalogSearchType type, int page,
      {bool Function()? isCurrent,
      Server? backup,
      bool verifySongs = false,
      required void Function(MusicCatalogSearchPage) onProgress,
      void Function(MusicCatalogSearchPage, Duration)? onCached,
      void Function(List<MusicCatalogArtistHit>)? onArtistPreview}) {
    progressivePageRequests.add((
      isCurrent: isCurrent,
      cancellation: HttpRequestCancellation.current,
      onProgress: onProgress,
      onCached: onCached,
    ));
    return super.searchPageProgressively(query, type, page,
        isCurrent: isCurrent,
        backup: backup,
        verifySongs: verifySongs,
        onProgress: onProgress,
        onCached: onCached,
        onArtistPreview: onArtistPreview);
  }

  @override
  Future<MusicCatalogSearchPage> searchVerifiedSongsPage(String query, int page,
      {bool Function()? isCurrent}) {
    final response = Completer<MusicCatalogSearchPage>();
    verifiedPageRequests.add(
        (query: query, page: page, isCurrent: isCurrent, response: response));
    return response.future;
  }

  bool paginate = false;
  final responses = <Completer<List<MusicTrack>>>[];
  List<MusicArtist> artistResults = const [artist];
  // Create this in the requesting widget's async zone, not setUp's outer zone.
  late var song = Completer<MusicTrack>();
  VideoLoadObserver? songObserver;
  final songRequests = <String>[];
  final artistRequests = <String>[];
  final artistOverviewRequests = <(String, String?)>[];
  final artistOverviewServers = <Server?>[];
  final artistUploadServers = <Server?>[];
  final releaseArtistIds = <String>[];
  final artistSongRequests = <({
    String artistId,
    String query,
    int page,
    Server? server,
    bool Function()? isCurrent,
    Completer<MusicArtistSongSearchPage> response,
  })>[];
  final releaseRequests = <String?>[];
  final releasePages = <String?, MusicArtistReleases>{};
  Object? releaseFailure;
  final uploadRequests = <Completer<List<MusicTrack>>>[];
  final uploadArtistIds = <String>[];
  final uploadPages = <String?, MusicArtistUploads>{};
  final uploadPageRequests = <String?>[];
  final playlistRequests = <String>[];
  final publicPlaylistRequests = <String>[];
  Completer<MusicArtistPage>? pendingArtist;
  Completer<MusicCollection>? pendingPlaylist;
  void Function(MusicCollection)? playlistProgress;
  MusicCollection collection = const MusicCollection(
      id: 'PLpublic',
      title: 'Public playlist',
      artists: ['Artist'],
      tracks: [first, second]);

  @override
  Future<List<MusicTrack>> searchSongs(String query) {
    searches.add(query);
    final response = Completer<List<MusicTrack>>();
    responses.add(response);
    return response.future;
  }

  @override
  Future<List<String>> searchSuggestions(String query,
      {bool Function()? isCurrent}) {
    final response = Completer<List<String>>();
    suggestionRequests.add((
      query: query,
      isCurrent: isCurrent,
      response: response,
      transport: HttpRequestCancellation.current
    ));
    return response.future;
  }

  @override
  Future<MusicCatalogSearchPage> searchPage(
      String query, MusicCatalogSearchType type, int page,
      {bool Function()? isCurrent,
      void Function(List<MusicCatalogArtistHit>)? onArtistPreview}) {
    if (!paginate) {
      return super.searchPage(query, type, page,
          isCurrent: isCurrent, onArtistPreview: onArtistPreview);
    }
    final response = Completer<MusicCatalogSearchPage>();
    pageRequests.add((
      query: query,
      type: type,
      page: page,
      isCurrent: isCurrent,
      onArtistPreview: onArtistPreview,
      response: response,
    ));
    return response.future;
  }

  @override
  Future<List<MusicTrack>> getTrendingSongs() async => [first, second];

  @override
  Future<MusicCollection> getPlaylist(String id) {
    playlistRequests.add(id);
    return pendingPlaylist?.future ?? Future.value(collection);
  }

  @override
  Future<MusicCollection> getPublicPlaylistProgressively(String id,
      {required void Function(MusicCollection) onProgress,
      required bool Function() isCurrent}) {
    publicPlaylistRequests.add(id);
    return getPlaylistProgressively(id,
        onProgress: onProgress, isCurrent: isCurrent);
  }

  @override
  Future<MusicCollection> getPlaylistProgressively(String id,
      {required void Function(MusicCollection) onProgress,
      required bool Function() isCurrent}) {
    playlistProgress = onProgress;
    return getPlaylist(id);
  }

  @override
  Future<List<MusicArtist>> searchArtists(String query) async {
    artistSearches.add(query);
    return artistResults;
  }

  @override
  Future<List<MusicPlaylist>> searchPlaylists(String query) async {
    playlistSearches.add(query);
    return const [
      MusicPlaylist(
          id: 'PLpublic', title: 'Public playlist', author: 'Curator'),
    ];
  }

  @override
  Future<MusicArtistPage> getArtist(String id) {
    artistRequests.add(id);
    return pendingArtist?.future ??
        Future.value(const MusicArtistPage(
          artist: artist,
          description: 'Artist description',
          songs: [first, second],
        ));
  }

  @override
  Future<MusicArtistPage> getArtistOverview(String id,
      {String? artistName, Server? expectedServer}) {
    artistOverviewServers.add(expectedServer);
    artistOverviewRequests.add((id, artistName));
    return getArtist(id);
  }

  @override
  Future<MusicArtistSongSearchPage> searchArtistSongs(
      String artistId, String query, int page,
      {Server? expectedServer, bool Function()? isCurrent}) {
    final response = Completer<MusicArtistSongSearchPage>();
    artistSongRequests.add((
      artistId: artistId,
      query: query,
      page: page,
      server: expectedServer,
      isCurrent: isCurrent,
      response: response,
    ));
    return response.future;
  }

  @override
  Future<List<MusicTrack>> getArtistUploads(String id,
      {bool Function()? isCurrent}) {
    uploadArtistIds.add(id);
    final request = Completer<List<MusicTrack>>();
    uploadRequests.add(request);
    return request.future;
  }

  @override
  Future<MusicArtistUploads> getArtistUploadsPage(String id,
      {String? continuation,
      Server? expectedServer,
      List<MusicTrack>? topicRecentUploads,
      String? songArtist,
      bool Function()? isCurrent}) async {
    artistUploadServers.add(expectedServer);
    if (uploadPages.isEmpty) {
      return super.getArtistUploadsPage(id,
          continuation: continuation,
          expectedServer: expectedServer,
          topicRecentUploads: topicRecentUploads,
          songArtist: songArtist,
          isCurrent: isCurrent);
    }
    uploadPageRequests.add(continuation);
    return uploadPages[continuation] ?? const MusicArtistUploads();
  }

  @override
  Future<MusicArtistReleases> getArtistReleases(String id,
      {String? continuation,
      Server? expectedServer,
      bool Function()? isCurrent}) async {
    releaseArtistIds.add(id);
    releaseRequests.add(continuation);
    if (releaseFailure case final error?) throw error;
    return releasePages[continuation] ?? const MusicArtistReleases();
  }

  @override
  Future<MusicTrack> getSong(String id, {VideoLoadObserver? loadObserver}) {
    songRequests.add(id);
    songObserver = loadObserver;
    return song.future;
  }
}

MusicCatalogSearchPage _page(List<MusicCatalogSearchHit> hits,
        {List<String>? rawKeys}) =>
    MusicCatalogSearchPage(
        hits: hits, rawKeys: rawKeys ?? [for (final hit in hits) hit.key]);

class _MusicScreenRouter extends AppRouter {
  _MusicScreenRouter() : super(hasServer: true);

  @override
  List<AutoRoute> get routes => [
        AutoRoute(page: MusicRoute.page, initial: true),
      ];
}

class _Downloads extends Cubit<DownloadManagerState>
    implements DownloadManagerCubit {
  _Downloads(super.initialState);

  @override
  final storage = DownloadStorage();

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

class _Player extends TestPlayerCubit {
  final calls = <({
    List<Video> videos,
    bool? audio,
    Duration? startAt,
    String? queueTitle,
    int? startIndex,
    bool songTap,
    bool collectionDetail,
  })>[];

  final offlineCalls = <({
    List<OnDeviceMusicEntry> tracks,
    int startIndex,
    bool? currentWhenCalled,
  })>[];
  _Player(super.initialState, super.settings);

  PlaylistLoadSession? lastPlaylistLoader;
  bool retainedOwner = false;
  final playbackGuards = <bool Function()?>[];
  @override
  bool get ownsAudioDecoder => retainedOwner || super.ownsAudioDecoder;

  MusicCardOrigin? cardOrigin;
  MusicCardOrigin? playingChartRow;

  @override
  bool? musicCardPlaying(MusicCardOrigin origin) => origin == playingChartRow
      ? state.isPlaying
      : super.musicCardPlaying(origin);

  final resultSongs = <String>[];
  final backupActions = <MusicSelectionStatus>[];
  List<Server> instanceChoices = const [];
  final instancePlaylists = <(List<Video>, Server, PlaylistReference, int)>[];
  MusicMixContinuation? instanceMixContinuation;

  @override
  bool canPlayVideoOnInstance(Video video) =>
      instanceChoices.isNotEmpty && video.canRoutePublicly;

  @override
  Future<List<Server>> playbackInstanceChoicesForVideo(Video video) async =>
      canPlayVideoOnInstance(video) ? instanceChoices : const [];

  @override
  Future<void> playPlaylistOnInstance(List<Video> entries, Server choice,
      {required PlaylistReference reference,
      required int startIndex,
      required int expectedGeneration,
      PlaylistLoadSession? playlistLoader,
      MusicMixContinuation? continueMix,
      bool? audio,
      Duration? startAt,
      bool Function()? isCurrent}) async {
    expect(isCurrent?.call(), isTrue);
    expect(expectedGeneration, playbackInstanceChoiceGeneration);
    expect(audio, isTrue);
    instancePlaylists.add((entries, choice, reference, startIndex));
    instanceMixContinuation = continueMix;
  }

  @override
  Future<void> tryMusicSelectionBackup(MusicSelectionStatus expected) async {
    backupActions.add(expected);
  }

  @override
  Future<void> playMusicResultSong(Video song,
      {Duration? startAt,
      String? queueTitle,
      MusicCardOrigin? cardOrigin,
      bool Function()? isCurrent}) async {
    if (isCurrent?.call() == false) return;
    playbackGuards.add(isCurrent);
    resultSongs.add(song.videoId);
    this.cardOrigin = cardOrigin;
    await playVideo([song],
        audio: true,
        fromMusic: true,
        startAt: startAt,
        startIndex: 0,
        songTap: true,
        queueTitle: queueTitle);
  }

  @override
  Future<void> playOnDeviceResultSong(OnDeviceMusicEntry song,
          {String? queueTitle, bool Function()? isCurrent}) =>
      playOnDeviceMusic([song],
          queueTitle: queueTitle, isCurrent: isCurrent, songTap: true);

  @override
  Future<void> playMusicFromCard(List<Video> videos,
      {required MusicCardOrigin origin,
      Duration? startAt,
      int? startIndex,
      String? queueTitle,
      PlaylistReference? recommendationSource,
      bool songTap = false,
      bool collectionDetail = false}) {
    cardOrigin = origin;
    return playVideo(videos,
        audio: true,
        startAt: startAt,
        startIndex: startIndex,
        queueTitle: queueTitle,
        recommendationSource: recommendationSource,
        songTap: songTap,
        collectionDetail: collectionDetail,
        fromMusic: true);
  }

  int resumes = 0;
  int savedSessionReads = 0;

  @override
  PlaybackSession? get savedSession {
    savedSessionReads++;
    return super.savedSession;
  }

  bool? resumedFromMusic;
  int shows = 0;
  bool? sponsorFailureIsAsync;
  bool shuffledPlaylist = false;
  Completer<void>? playbackStartup;
  bool holdSelections = false;
  final pendingSelections = <Completer<void>>[];
  int _selectionRevision = 0;
  // A committed selection persists the playback session in the fixture DB.
  // Keep those writes on the same real clock as setUp and tearDown.
  final _databaseZone = Zone.current;

  @override
  int get musicSelectionRequestRevision =>
      super.musicSelectionRequestRevision + _selectionRevision;

  void commitSelection(List<Video> videos, int index,
      {bool mini = false, Duration? position}) {
    final queue = assignPlaybackQueueIds(videos);
    _databaseZone.run(() => emit(state.copyWith(
        videos: queue,
        currentlyPlaying: queue[index],
        isAudio: true,
        isHidden: false,
        isMini: mini,
        position: position ?? state.position,
        isPlaying: true)));
  }

  @override
  Future<bool> enqueueMusicSongs(List<Video> selection,
      {required bool next,
      List<DownloadedVideo>? downloads,
      PlaylistReference? recommendationSource}) {
    return _databaseZone.run(() => super.enqueueMusicSongs(selection,
        next: next,
        downloads: downloads,
        recommendationSource: recommendationSource));
  }

  @override
  Future<List<SponsorSegment>> prepareSponsorSegments(String videoId) {
    final error = StateError('SponsorBlock unavailable');
    return switch (sponsorFailureIsAsync) {
      true => Future.error(error),
      false => throw error,
      null => Future.value([]),
    };
  }

  @override
  Future<void> resumeSession({bool? fromMusic}) async {
    resumes++;
    resumedFromMusic = fromMusic;
  }

  @override
  void showBigPlayer() {
    shows++;
  }

  @override
  Future<void> playVideo(List<Video> videos,
      {bool? audio,
      Duration? startAt,
      bool? playing,
      int? startIndex,
      String? queueTitle,
      bool fromMusic = false,
      bool songTap = false,
      bool collectionDetail = false,
      PlaylistReference? recommendationSource}) async {
    _selectionRevision++;
    calls.add((
      videos: videos,
      audio: audio,
      startAt: startAt,
      queueTitle: queueTitle,
      startIndex: startIndex,
      songTap: songTap,
      collectionDetail: collectionDetail,
    ));
    if (holdSelections) {
      final pending = Completer<void>();
      pendingSelections.add(pending);
      await pending.future;
    } else if (playbackStartup case final startup?) {
      commitSelection(videos, startIndex ?? 0);
      await startup.future;
    }
  }

  @override
  Future<void> playMusicCollectionQueue(List<Video> tracks,
      {required String queueTitle,
      int? startIndex,
      bool shuffle = false,
      bool songTap = false,
      bool collectionDetail = false,
      List<PlaylistReference?>? recommendationSources,
      bool Function()? isCurrent}) async {
    if (isCurrent?.call() == false) return;
    await playVideo(tracks,
        audio: true,
        startAt: Duration.zero,
        queueTitle: queueTitle,
        startIndex: startIndex ?? 0,
        songTap: songTap,
        collectionDetail: collectionDetail,
        fromMusic: true);
  }

  @override
  Future<void> playOnDeviceMusic(List<OnDeviceMusicEntry> tracks,
      {int startIndex = 0,
      String? queueTitle,
      bool songTap = false,
      bool collectionDetail = false,
      bool retainQueueOrder = false,
      bool Function()? isCurrent}) async {
    offlineCalls.add((
      tracks: List.of(tracks),
      startIndex: startIndex,
      currentWhenCalled: isCurrent?.call(),
    ));
  }

  @override
  Future<void> playPlaylist(List<Video> entries,
      {required PlaylistReference reference,
      int startIndex = 0,
      Duration? startAt,
      bool? audio,
      bool? playing,
      bool shuffleOnce = false,
      bool skipUnavailableOnStart = true,
      PlaylistLoadSession? playlistLoader,
      MusicMixContinuation? continueMix,
      bool fromMusic = false,
      bool songTap = false,
      bool collectionDetail = false}) async {
    lastPlaylistLoader = playlistLoader;
    shuffledPlaylist = shuffleOnce;
    calls.add((
      videos: entries,
      audio: audio,
      startAt: startAt,
      queueTitle: reference.displayTitle,
      startIndex: startIndex,
      songTap: songTap,
      collectionDetail: collectionDetail,
    ));
  }
}

void holdTvPlayerStartup(WidgetTester tester) {
  isTv = true;
  tester.view.physicalSize = const Size(1280, 720);
  tester.view.devicePixelRatio = 1;
  addTearDown(tester.view.resetPhysicalSize);
  addTearDown(tester.view.resetDevicePixelRatio);
  const audioSession = MethodChannel('com.ryanheise.audio_session');
  final messenger =
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
  final audioConfiguration = Completer<void>();
  messenger.setMockMethodCallHandler(
      audioSession, (_) => audioConfiguration.future);
  addTearDown(() {
    audioConfiguration.complete();
    messenger.setMockMethodCallHandler(audioSession, null);
    isTv = false;
  });
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  late Service previousService;
  late MusicCatalogService previousCatalog;
  late _Catalog catalog;
  late TestAppCubit app;
  late TestSettingsCubit settings;
  late _Player player;

  setUp(() async {
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(const MethodChannel('videre/recommendations'),
            (_) async => throw MissingPluginException());
    isTv = false;
    previousService = service;
    service = Service();
    db = await SembastSqfDb.createInMemory();
    const channel = MethodChannel('com.github.dvbeckwitt.videre/local_music');
    final messenger =
        TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
    messenger.setMockMethodCallHandler(channel, (_) async => null);
    try {
      // Library startup reads this profile's cover preference on the real clock.
      await LocalMusicLibrary.instance.initialize();
    } finally {
      messenger.setMockMethodCallHandler(channel, null);
    }
    // Run the profile's queue setup on the real database clock.
    await db.saveSetting(SettingsValue(
        namedMusicQueuesSetting, NamedMusicQueue.encodeAll(const [])));
    previousCatalog = musicCatalogService;
    musicCatalogService = catalog = _Catalog();
    app = TestAppCubit(AppState(0, null, HomeLayout()));
    app.intentDataStreamSubscription =
        const Stream<void>.empty().listen((_) {});
    await app.initState();
    settings = TestSettingsCubit(SettingsState.init(), app);
    player = _Player(PlayerState.init(null), settings);
  });

  tearDown(() async {
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(
            const MethodChannel('videre/recommendations'), null);
    musicCatalogService = previousCatalog;
    await player.close();
    await settings.close();
    await app.close();
    await db.close();
    service = previousService;
  });

  Future<void> show(WidgetTester tester,
      {Widget screen = const MusicScreen(),
      _Downloads? downloads,
      Widget? appShell}) async {
    await tester.pumpWidget(MultiBlocProvider(
      providers: [
        BlocProvider<AppCubit>.value(value: app),
        BlocProvider<SettingsCubit>.value(value: settings),
        BlocProvider<PlayerCubit>.value(value: player),
        if (downloads != null)
          BlocProvider<DownloadManagerCubit>.value(value: downloads),
      ],
      child: appShell ??
          MaterialApp(
            localizationsDelegates: AppLocalizations.localizationsDelegates,
            supportedLocales: AppLocalizations.supportedLocales,
            home: screen,
          ),
    ));
    await tester.pump();
  }

  Future<void> search(WidgetTester tester, String query) async {
    await tester.enterText(find.byKey(const ValueKey('music-search')), query);
    await tester.testTextInput.receiveAction(TextInputAction.search);
    await tester.pump();
  }

  Future<void> waitForLibraryCategories(
      WidgetTester tester, String expected) async {
    const setting = 'music-library-search-categories-v1';
    final owner = db.forProfile(db.profileId);
    String? saved() => owner.getSettings(setting)?.value;
    for (var attempt = 0; attempt < 20 && saved() != expected; attempt++) {
      await tester.runAsync(() => Future<void>.delayed(Duration.zero));
      await tester.pump(const Duration(milliseconds: 50));
    }
    expect(saved(), expected);
  }

  testWidgets('Music offers an explicit same-profile search backup',
      (tester) async {
    const backup =
        Server(id: 'music-b', name: 'Music B', url: 'https://music-b.example');
    catalog.readSearchBackups = () => [backup];
    await show(tester);
    await search(tester, 'a public search');
    catalog.responses.single
        .completeError(InvidiousServiceError('Unavailable', statusCode: 503));
    await tester.pumpAndSettle();

    expect(catalog.backupSearches, isEmpty);
    final alternate =
        find.byKey(const ValueKey(('music-search-on', 'music-b')));
    expect(alternate, findsOneWidget);
    expect(find.text('Search on Music B'), findsOneWidget);
    await tester.tap(alternate);
    await tester.pumpAndSettle();
    expect(catalog.backupSearches, [('a public search', 1, backup)]);
    expect(find.text(first.title), findsOneWidget);
  });

  testWidgets('Music keeps other search backups after one reaches a cooldown',
      (tester) async {
    const primary = Server(id: 'music-a', url: 'https://music-a.example');
    const backupB =
        Server(id: 'music-b', name: 'Music B', url: 'https://music-b.example');
    const backupC =
        Server(id: 'music-c', name: 'Music C', url: 'https://music-c.example');
    Future<void> chooseBackups(List<Server> backups) =>
        InstanceActivityPreferences.save(
            db,
            InstanceActivity.music,
            InstanceActivityPreference(
                primaryChoice: InstanceActivityPreferences.choiceId(primary),
                backups: backups.map(InstanceActivityPreferences.choiceId)));
    await tester.runAsync(() async {
      await db.useServer(primary);
      await db.upsertServer(backupB);
      await db.upsertServer(backupC);
      await chooseBackups([backupB, backupC]);
    });
    app.setServer(primary);
    catalog.readSearchBackups = () =>
        InstanceActivityPreferences.resolveBackups(
            db, InstanceActivity.music, primary, const [backupB, backupC]);
    catalog.onBackupSearch = (backup) {
      if (backup == backupB) {
        throw InvidiousServiceError('Try later',
            statusCode: 429, retryAfter: const Duration(seconds: 30));
      }
      return _page(const [MusicCatalogSongHit(first)]);
    };

    const query = 'a public search';
    await show(tester);
    await search(tester, query);
    catalog.responses.single
        .completeError(InvidiousServiceError('Unavailable', statusCode: 503));
    await tester.pumpAndSettle();

    final alternateB = find.text('Search on Music B');
    final alternateC = find.text('Search on Music C');
    expect(catalog.backupSearches, isEmpty);
    expect(alternateC, findsOneWidget);
    await tester.tap(alternateB);
    await tester.pumpAndSettle();
    expect(alternateB, findsNothing);
    expect(alternateC, findsOneWidget);
    final retry = find.ancestor(
        of: find.text('Retry'),
        matching: find.byWidgetPredicate((widget) => widget is FilledButton));
    expect(tester.widget<FilledButton>(retry).onPressed, isNull);
    expect(catalog.backupSearches, [(query, 1, backupB)]);
    expect(catalog.searches, [query]);

    final formerAction = tester
        .widget<OutlinedButton>(
            find.byKey(const ValueKey(('music-search-on', 'music-c'))))
        .onPressed!;
    await tester.runAsync(() => chooseBackups([backupB]));
    formerAction();
    await tester.pumpAndSettle();
    expect(alternateC, findsNothing);
    expect(catalog.backupSearches, [(query, 1, backupB)]);

    await tester.runAsync(() => chooseBackups([backupC]));
    await tester.pumpAndSettle();
    expect(tester.widget<FilledButton>(retry).onPressed, isNotNull);
    await tester.tap(alternateC);
    await tester.pumpAndSettle();
    expect(catalog.backupSearches, [(query, 1, backupB), (query, 1, backupC)]);
    expect(catalog.searches, [query]);
    expect(find.text(first.title), findsOneWidget);
  });

  testWidgets(
      'Music refreshes failed search backup choices without rerunning the query',
      (tester) async {
    const primary = Server(id: 'music-a', url: 'https://music-a.example');
    const backupB =
        Server(id: 'music-b', name: 'Music B', url: 'https://music-b.example');
    const backupC =
        Server(id: 'music-c', name: 'Music C', url: 'https://music-c.example');
    Future<void> chooseBackups(List<Server> backups) =>
        InstanceActivityPreferences.save(
            db,
            InstanceActivity.music,
            InstanceActivityPreference(
                primaryChoice: InstanceActivityPreferences.choiceId(primary),
                backups: backups.map(InstanceActivityPreferences.choiceId)));
    await tester.runAsync(() async {
      await db.useServer(primary);
      await db.upsertServer(backupB);
      await db.upsertServer(backupC);
      await chooseBackups([backupB]);
    });
    app.setServer(primary);

    final heldLookup = Completer<void>();
    var lookups = 0;
    catalog.readSearchBackups = () async {
      final choices = InstanceActivityPreferences.resolveBackups(
          db, InstanceActivity.music, primary, const [backupB, backupC]);
      if (++lookups == 2) await heldLookup.future;
      return choices;
    };
    const query = 'a public search';
    await show(tester);
    await search(tester, query);
    catalog.responses.single
        .completeError(InvidiousServiceError('Unavailable', statusCode: 503));
    await tester.pumpAndSettle();

    final alternateB = find.text('Search on Music B');
    final alternateC = find.text('Search on Music C');
    expect(alternateB, findsOneWidget);
    final formerAction = tester
        .widget<OutlinedButton>(
            find.byKey(const ValueKey(('music-search-on', 'music-b'))))
        .onPressed!;

    await tester.runAsync(() => chooseBackups([backupC]));
    formerAction();
    await tester.pumpAndSettle();
    expect(alternateB, findsNothing);
    expect(lookups, 2);

    await tester.runAsync(() => chooseBackups([]));
    heldLookup.complete();
    await tester.pumpAndSettle();
    expect(alternateC, findsNothing);
    expect(find.text('Retry'), findsOneWidget);

    await tester.runAsync(() => chooseBackups([backupC]));
    await tester.pumpAndSettle();
    expect(catalog.searches, [query]);
    expect(catalog.backupSearches, isEmpty);
    expect(alternateC, findsOneWidget);
    await tester.tap(alternateC);
    await tester.pumpAndSettle();
    expect(catalog.backupSearches, [(query, 1, backupC)]);
    expect(find.text(first.title), findsOneWidget);
  });

  testWidgets('A late Music rate limit leaves the new primary available',
      (tester) async {
    const former = Server(id: 'music-a', url: 'https://music-a.example');
    const next = Server(id: 'music-b', url: 'https://music-b.example');
    await tester.runAsync(() async {
      await db.useServer(former);
      await db.upsertServer(next);
    });
    app.setServer(former);
    await show(tester);

    await search(tester, 'old query');
    final oldResponse = catalog.responses.single;
    await tester.runAsync(() => InstanceActivityPreferences.save(
        db,
        InstanceActivity.music,
        InstanceActivityPreference(
            primaryChoice: InstanceActivityPreferences.choiceId(next))));
    oldResponse.completeError(InvidiousServiceError('Too many requests',
        statusCode: 429, retryAfter: const Duration(seconds: 30)));
    await tester.pumpAndSettle();

    await search(tester, 'new query');
    expect(catalog.searches, ['old query', 'new query']);
    catalog.responses.last.complete([first]);
    await tester.pumpAndSettle();
    expect(find.text(first.title), findsOneWidget);
  });

  testWidgets('Music recents are opt-in, editable, removable, and clearable',
      (tester) async {
    final recents = MusicOnlineRecents.forProfile(db, db.profileId);
    final history = find.byTooltip('Recent Music searches');
    final field = find.byKey(const ValueKey('music-search'));

    Future<void> waitForWrite(bool Function() done) async {
      for (var attempt = 0; attempt < 20 && !done(); attempt++) {
        await tester.runAsync(() => Future<void>.delayed(Duration.zero));
        await tester.pump(const Duration(milliseconds: 50));
      }
      expect(done(), isTrue);
      await tester.pumpAndSettle();
    }

    Future<void> toggleRecents(bool enabled) async {
      await show(tester, screen: const BrowsingSettingsScreen());
      final tile = find.text('Remember Music searches');
      final settingsList = find
          .descendant(
            of: find.byType(BrowsingSettingsScreen),
            matching: find.byType(Scrollable),
          )
          .first;
      await tester.scrollUntilVisible(tile, 200, scrollable: settingsList);
      await tester.pumpAndSettle();
      await tester.tap(tile);
      await waitForWrite(() => recents.enabled == enabled);
      await show(tester, screen: const MusicScreen(embedded: true));
    }

    await show(tester, screen: const MusicScreen(embedded: true));
    expect(history, findsNothing);
    await search(tester, 'Private query');
    catalog.responses.last.complete([]);
    await tester.pumpAndSettle();
    expect(recents.queries, isEmpty);

    await toggleRecents(true);
    expect(history, findsOneWidget);
    await tester.enterText(field, 'Unsubmitted draft');
    expect(recents.queries, isEmpty);
    await search(tester, 'First query');
    catalog.responses.last.complete([]);
    await waitForWrite(() => recents.queries.contains('First query'));
    await search(tester, 'Second query');
    catalog.responses.last.complete([]);
    await waitForWrite(() => recents.queries.length == 2);

    await tester.tap(history);
    await tester.pumpAndSettle();
    await tester.tap(find.byTooltip('Edit saved search').first);
    await tester.pumpAndSettle();
    await tester.enterText(find.byType(TextFormField), 'Edited query');
    await tester.tap(find.text('Save'));
    await waitForWrite(() => recents.queries.first == 'Edited query');
    final providerCalls = catalog.suggestionRequests.length;
    await tester.tap(find.text('Edited query'));
    await tester.pumpAndSettle();
    await tester.pump(const Duration(milliseconds: 500));
    expect(tester.widget<TextField>(field).controller!.text, 'Edited query');
    expect(tester.widget<TextField>(field).focusNode!.hasFocus, isTrue);
    expect(catalog.searches, ['Private query', 'First query', 'Second query']);
    expect(catalog.suggestionRequests, hasLength(providerCalls));

    await tester.tap(history);
    await tester.pumpAndSettle();
    await tester.tap(find.byTooltip('Remove saved search').last);
    await waitForWrite(() => recents.queries.length == 1);
    expect(recents.queries, ['Edited query']);
    await tester.tap(find.text('Clear search history'));
    await waitForWrite(() => recents.queries.isEmpty);
    expect(find.text('No recent Music searches'), findsOneWidget);
    await tester.tap(find.text('Close'));
    await tester.pumpAndSettle();

    await toggleRecents(false);
    expect(history, findsNothing);
  });

  testWidgets('leaving the profile session closes the Music recents dialog',
      (tester) async {
    final recents = MusicOnlineRecents.forProfile(db, db.profileId);
    await tester.runAsync(() async {
      await recents.setEnabled(true);
      await recents.recordSubmission('Previous profile query',
          isCurrent: () => true);
    });
    await show(tester, screen: const MusicScreen(embedded: true));
    await tester.tap(find.byTooltip('Recent Music searches'));
    await tester.pumpAndSettle();
    expect(find.text('Previous profile query'), findsOneWidget);

    app.setGlobalLoading(true);
    await tester.pumpAndSettle();
    expect(find.byType(AlertDialog), findsNothing);
    expect(find.text('Previous profile query'), findsNothing);
    expect(recents.queries, ['Previous profile query']);
  });

  group('online search suggestions', () {
    const debounce = Duration(milliseconds: 500);
    final field = find.byKey(const ValueKey('music-search'));
    const screen = MusicScreen(embedded: true);

    testWidgets('editing a hidden search does not refilter its retained songs',
        (tester) async {
      await show(tester, screen: screen);
      await search(tester, 'sample');
      final tracks = List.generate(300, _CountedSearchTrack.new);
      catalog.responses.single.complete(tracks);
      await tester.pumpAndSettle();
      await tester.enterText(field, 'sampl');
      await tester.pump();
      for (final track in tracks) {
        track.uploaderReads = 0;
      }
      for (final draft in ['samp', 'sam', 'sa', 's']) {
        await tester.enterText(field, draft);
        await tester.pump();
      }
      expect(tracks.fold<int>(0, (count, track) => count + track.uploaderReads),
          0);
      await tester.enterText(field, 'sample');
      await tester.pump();
      expect(find.text('Result 0'), findsOneWidget);
      await tester.pumpWidget(const SizedBox.shrink());
    });

    testWidgets(
        'editing, clearing and disposing abort pending suggestion reads',
        (tester) async {
      await show(tester, screen: screen);
      for (final draft in ['first', 'second', '', 'last']) {
        final prior = catalog.suggestionRequests.lastOrNull;
        await tester.enterText(field, draft);
        if (prior != null) expect(prior.transport?.isCancelled, isTrue);
        await tester.pump(debounce);
      }
      final last = catalog.suggestionRequests.last;
      expect(last.transport?.isCancelled, isFalse);
      await tester.pumpWidget(const SizedBox.shrink());
      expect(last.transport?.isCancelled, isTrue);
    });

    testWidgets(
        'debounces typing and submits a suggestion to the active filter',
        (tester) async {
      catalog.paginate = true;
      await show(tester, screen: screen);
      await tester.tap(find.widgetWithText(ChoiceChip, 'Artists'));
      await tester.pump();
      await tester.enterText(field, 'night');
      await tester.pump(const Duration(milliseconds: 499));
      expect(catalog.suggestionRequests, isEmpty);
      await tester.pump(const Duration(milliseconds: 1));
      final request = catalog.suggestionRequests.single;
      expect(request.query, 'night');
      expect(catalog.pageRequests, isEmpty);
      request.response.complete(['night jazz radio']);
      await tester.pump();

      await tester.tap(find.text('night jazz radio'));
      await tester.pump();
      final results = catalog.pageRequests.single;
      expect(results.query, 'night jazz radio');
      expect(results.type, MusicCatalogSearchType.artists);
      expect(results.page, 1);
      results.response.complete(_page(const [MusicCatalogChannelHit(artist)]));
      await tester.pumpAndSettle();
      expect(tester.widget<TextField>(field).controller!.text, results.query);
      expect(tester.widget<TextField>(field).focusNode!.hasFocus, isFalse);
      expect(find.text(artist.name), findsOneWidget);
      await tester.pump(debounce);
      expect(catalog.suggestionRequests, hasLength(1));
    });

    testWidgets('fill puts the suggestion in the field without submitting',
        (tester) async {
      await show(tester, screen: screen);
      await tester.enterText(field, 'brass');
      await tester.pump(debounce);
      catalog.suggestionRequests.single.response.complete(['brass ensemble']);
      await tester.pump();

      await tester.tap(find.byTooltip('Fill search field'));
      await tester.pump();
      final input = tester.widget<TextField>(field);
      expect(input.controller!.text, 'brass ensemble');
      expect(input.controller!.selection,
          TextSelection.collapsed(offset: 'brass ensemble'.length));
      expect(input.focusNode!.hasFocus, isTrue);
      expect(catalog.searches, isEmpty);
      await tester.pumpWidget(const SizedBox.shrink());
    });

    testWidgets('keeps newer suggestions and skips blank or pasted addresses',
        (tester) async {
      await show(tester, screen: screen);
      await tester.enterText(field, 'night');
      await tester.pump(debounce);
      final older = catalog.suggestionRequests.single;
      await tester.enterText(field, 'night jazz');
      await tester.pump(debounce);
      final newer = catalog.suggestionRequests.last;
      expect(newer.query, 'night jazz');
      expect(older.isCurrent!(), isFalse);
      newer.response.complete(['night jazz live']);
      await tester.pump();
      older.response.complete(['night rock']);
      await tester.pump();
      expect(find.text('night jazz live'), findsOneWidget);
      expect(find.text('night rock'), findsNothing);

      await tester.enterText(field, ' ');
      await tester.pump(debounce);
      expect(find.text('night jazz live'), findsNothing);
      await tester.enterText(
          field, 'https://music-instance.test/watch?v=firstsong01');
      await tester.pump(debounce);
      expect(catalog.suggestionRequests.map((request) => request.query),
          ['night', 'night jazz']);
    });

    testWidgets('waits for the IME to commit composing text', (tester) async {
      await show(tester, screen: screen);
      await tester.showKeyboard(field);
      tester.testTextInput.updateEditingValue(const TextEditingValue(
          text: 'cafe',
          selection: TextSelection.collapsed(offset: 4),
          composing: TextRange(start: 0, end: 4)));
      await tester.pump();
      await tester.pump(debounce);
      expect(catalog.suggestionRequests, isEmpty);

      tester.testTextInput.updateEditingValue(const TextEditingValue(
          text: 'cafe', selection: TextSelection.collapsed(offset: 4)));
      await tester.pump();
      await tester.pump(debounce);
      final request = catalog.suggestionRequests.single;
      expect(request.query, 'cafe');
      request.response.complete(['Café live']);
      await tester.pumpAndSettle();
      expect(find.text('Café live'), findsOneWidget);
    });

    testWidgets(
        'keyboard dismissal preserves the submitted link for its chooser',
        (tester) async {
      addTearDown(tester.view.resetViewInsets);
      const server = Server(url: 'https://instance.example', inUse: true);
      await tester.runAsync(() => db.upsertServer(server));
      app.setServer(server);
      await show(tester, screen: screen);
      await search(tester, 'old songs');
      catalog.responses.single.complete([first]);
      await tester.pumpAndSettle();

      tester.view.viewInsets = const FakeViewPadding(bottom: 200);
      await tester.pump();
      const address = 'https://other.example/watch?v=firstsong01';
      await search(tester, address);
      tester.testTextInput.hide();
      tester.view.resetViewInsets();
      await tester.pumpAndSettle();
      expect(tester.widget<TextField>(field).controller!.text, address);
      await tester.tap(find.text('Search as text'));
      await tester.pump();
      expect(catalog.searches, ['old songs', address]);
      catalog.responses.last.complete([second]);
      await tester.pumpAndSettle();
      expect(find.text(second.title), findsOneWidget);
    }, variant: TargetPlatformVariant.only(TargetPlatform.android));

    testWidgets('retyping a pasted link does not revive its submitted lookup',
        (tester) async {
      final held = _HeldLinkApp(app.state);
      held.intentDataStreamSubscription =
          const Stream<void>.empty().listen((_) {});
      addTearDown(held.close);
      await show(tester,
          screen: BlocProvider<AppCubit>.value(value: held, child: screen));
      await search(tester, 'old songs');
      catalog.responses.single.complete([first]);
      await tester.pumpAndSettle();
      const address = 'https://other.example/watch?v=firstsong01';
      await search(tester, address);
      expect(held.current(), isTrue);
      await tester.enterText(field, 'another draft');
      expect(held.current(), isFalse);
      await tester.enterText(field, address);
      expect(held.current(), isFalse);
      held.result.complete(PastedLinkAction.searchAsText);
      await tester.pumpAndSettle();
      expect(catalog.searches, ['old songs']);
      await tester.pumpWidget(const SizedBox.shrink());
    });

    testWidgets('dismissing suggestions restores the same Online viewport',
        (tester) async {
      addTearDown(tester.view.resetViewInsets);
      await show(tester, screen: screen);
      await search(tester, 'existing results');
      catalog.responses.single.complete([
        for (var i = 0; i < 30; i++)
          MusicTrack(
              videoId: 'song${i.toString().padLeft(7, '0')}',
              title: 'Existing song $i'),
      ]);
      await tester.pumpAndSettle();
      final viewport =
          find.byKey(const ValueKey('music-search-online-viewport'));
      final scrollable =
          find.descendant(of: viewport, matching: find.byType(Scrollable));
      await tester.drag(viewport, const Offset(0, -420));
      await tester.pumpAndSettle();
      final scroll = tester.state<ScrollableState>(scrollable);
      final offset = scroll.position.pixels;
      expect(offset, greaterThan(180));

      await tester.enterText(field, 'before debounce');
      await tester.pump();
      await tester.binding.handlePopRoute();
      await tester.pumpAndSettle();
      expect(
          tester.widget<TextField>(field).controller!.text, 'existing results');
      expect(scroll.position.pixels, closeTo(offset, 1));

      tester.view.viewInsets = const FakeViewPadding(bottom: 200);
      await tester.pump();
      await tester.enterText(field, 'music offer');
      await tester.pump(debounce);
      catalog.suggestionRequests.single.response
          .complete(['Music offer result']);
      await tester.pumpAndSettle();
      expect(find.text('Music offer result'), findsOneWidget);
      expect(viewport, findsNothing);

      await tester.enterText(field, 'outdated keyboard');
      await tester.pump(debounce);
      final pending = catalog.suggestionRequests.last;
      tester.testTextInput.hide();
      tester.view.resetViewInsets();
      await tester.pumpAndSettle();
      expect(pending.isCurrent!(), isFalse);
      pending.response.complete(['Hidden keyboard result']);
      await tester.pumpAndSettle();
      expect(find.text('Hidden keyboard result'), findsNothing);
      expect(tester.widget<TextField>(field).focusNode!.hasFocus, isFalse);
      expect(
          tester.widget<TextField>(field).controller!.text, 'existing results');
      expect(tester.state<ScrollableState>(scrollable), same(scroll));
      expect(scroll.position.pixels, closeTo(offset, 1));

      await tester.enterText(field, 'hardware editing');
      await tester.pump(debounce);
      catalog.suggestionRequests.last.response.complete(['Hardware result']);
      await tester.pumpAndSettle();
      expect(find.text('Hardware result'), findsOneWidget);
      await tester.binding.handlePopRoute();
      await tester.pumpAndSettle();
      expect(find.text('Hardware result'), findsNothing);
      expect(
          tester.widget<TextField>(field).controller!.text, 'existing results');
      expect(scroll.position.pixels, closeTo(offset, 1));
    }, variant: TargetPlatformVariant.only(TargetPlatform.android));

    testWidgets(
        'retires in-flight suggestions across source and session changes',
        (tester) async {
      await show(tester, screen: screen);
      final online = find.byKey(const ValueKey('music-search-source-online'));
      final library = find.byKey(const ValueKey('music-search-source-library'));
      await tester.enterText(field, 'provider draft');
      await tester.pump(debounce);
      final oldSource = catalog.suggestionRequests.single;
      await tester.tap(library);
      await tester.pump();
      await tester.enterText(field, 'private library draft');
      await tester.pump(debounce);
      expect(oldSource.isCurrent!(), isFalse);
      expect(oldSource.transport?.isCancelled, isTrue);
      expect(catalog.suggestionRequests, hasLength(1));
      oldSource.response.complete(['old source suggestion']);
      await tester.pump();
      expect(find.text('old source suggestion'), findsNothing);

      await tester.tap(online);
      await tester.pump();
      expect(
          tester.widget<TextField>(field).controller!.text, 'provider draft');
      expect(find.text('old source suggestion'), findsNothing);
      await tester.enterText(field, 'another draft');
      await tester.pump(debounce);
      expect(catalog.suggestionRequests, hasLength(2));
      final oldSession = catalog.suggestionRequests.last;
      app.setGlobalLoading(true);
      await tester.pump();
      expect(oldSession.isCurrent!(), isFalse);
      expect(oldSession.transport?.isCancelled, isTrue);
      oldSession.response.complete(['old session suggestion']);
      await tester.pump();
      expect(find.text('old session suggestion'), findsNothing);
      expect(tester.widget<TextField>(field).controller!.text, isEmpty);
    });

    for (final fromSuggestion in [false, true]) {
      testWidgets(
          'suggestions honor the primary Retry-After from '
          '${fromSuggestion ? 'suggestions' : 'search'}', (tester) async {
        catalog.paginate = true;
        await show(tester, screen: screen);
        final error = InvidiousServiceError('Busy',
            statusCode: 429, retryAfter: const Duration(seconds: 10));
        if (fromSuggestion) {
          await tester.enterText(field, 'night');
          await tester.pump(debounce);
          catalog.suggestionRequests.single.response.completeError(error);
        } else {
          await search(tester, 'night');
          catalog.pageRequests.single.response.completeError(error);
        }
        await tester.pump();
        await tester.enterText(field, 'night jazz');
        await tester.pump(debounce);
        expect(catalog.suggestionRequests, hasLength(fromSuggestion ? 1 : 0));

        await tester.pump(const Duration(seconds: 10));
        await tester.enterText(field, 'night jazz radio');
        await tester.pump(debounce);
        expect(catalog.suggestionRequests.last.query, 'night jazz radio');
        catalog.suggestionRequests.last.response.complete([]);
        await tester.pump();
      });
    }

    testWidgets('a suggestion error leaves manual search usable',
        (tester) async {
      await show(tester, screen: screen);
      await tester.enterText(field, 'manual jazz');
      await tester.pump(debounce);
      catalog.suggestionRequests.single.response.completeError(
          const MusicCatalogException('Suggestions unavailable'));
      await tester.pump();

      await tester.testTextInput.receiveAction(TextInputAction.search);
      await tester.pump();
      expect(catalog.searches, ['manual jazz']);
      catalog.responses.single.complete([first]);
      await tester.pumpAndSettle();
      expect(find.text(first.title), findsOneWidget);
      expect(tester.takeException(), isNull);
    });
  });

  group('Music voice search', () {
    const channel = MethodChannel('videre/music_voice_search');
    final messenger =
        TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
    final mic = find.byKey(const ValueKey('music-voice-search'));
    final field = find.byKey(const ValueKey('music-search'));

    void mockProvider(Future<String?> Function(MethodCall) recognize,
        {bool available = true}) {
      messenger.setMockMethodCallHandler(channel, (call) async {
        if (call.method == 'isAvailable') return available;
        expect(call.method, 'recognize');
        return recognize(call);
      });
    }

    Future<void> openConsent(WidgetTester tester) async {
      await tester.tap(mic);
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 300));
      expect(find.textContaining('may send your audio'), findsOneWidget);
    }

    Future<void> confirm(WidgetTester tester) async {
      await tester.tap(find.text('Use microphone'));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 300));
    }

    String draft(WidgetTester tester) =>
        tester.widget<TextField>(field).controller!.text;

    tearDown(() => messenger.setMockMethodCallHandler(channel, null));

    testWidgets('recognition uses the app locale and fills an editable draft',
        (tester) async {
      await tester.runAsync(() async {
        await settings.saveSetting(SettingsValue(localeSettingName, 'pt_BR'));
      });
      var launches = 0;
      mockProvider((call) async {
        launches++;
        expect(call.arguments, {'languageTag': 'pt-BR'});
        return '  João Gilberto  ';
      });
      await show(tester, screen: const MusicScreen(embedded: true));
      await tester.pumpAndSettle();
      await openConsent(tester);
      expect(launches, 0);
      await confirm(tester);
      expect(launches, 1);
      expect(draft(tester), 'João Gilberto');
      expect(catalog.searches, isEmpty);
      await tester.tap(field);
      await tester.pump(const Duration(milliseconds: 500));
      expect(catalog.suggestionRequests, isEmpty);

      await tester.enterText(field, 'João Gilberto bossa nova');
      await tester.pump(const Duration(milliseconds: 500));
      expect(catalog.suggestionRequests, isEmpty);
      await tester.tap(find.widgetWithText(ChoiceChip, 'Playlists'));
      await tester.pumpAndSettle();
      expect(catalog.searches, isEmpty);
      await tester.tap(find.widgetWithText(ChoiceChip, 'Songs'));
      await tester.pumpAndSettle();
      expect(catalog.searches, isEmpty);

      await search(tester, 'João Gilberto bossa nova');
      expect(catalog.searches, ['João Gilberto bossa nova']);
      expect(catalog.suggestionRequests, isEmpty);
      await tester.enterText(field, 'night jazz');
      await tester.pump(const Duration(milliseconds: 500));
      final suggestion = catalog.suggestionRequests.single;
      expect(suggestion.query, 'night jazz');
      suggestion.response.complete([]);
      await tester.pump();
    });

    testWidgets('unavailable recognition leaves typed search available',
        (tester) async {
      mockProvider((_) async => fail('Recognizer should stay closed'),
          available: false);
      await show(tester);
      await tester.pumpAndSettle();
      expect(mic, findsNothing);
      await search(tester, 'typed query');
      expect(catalog.searches, ['typed query']);
    });

    testWidgets('canceling or failing recognition preserves the typed draft',
        (tester) async {
      var launches = 0;
      mockProvider((call) async {
        expect(call.arguments, isEmpty);
        if (launches++ == 0) return null;
        throw PlatformException(code: 'VOICE_SEARCH_FAILED');
      });
      await show(tester);
      await tester.pumpAndSettle();
      await tester.enterText(field, 'typed draft');

      await openConsent(tester);
      await tester.tap(find.text('Cancel'));
      await tester.pumpAndSettle();
      expect(launches, 0);
      expect(draft(tester), 'typed draft');

      await openConsent(tester);
      await confirm(tester);
      expect(launches, 1);
      expect(draft(tester), 'typed draft');

      await openConsent(tester);
      await confirm(tester);
      expect(launches, 2);
      expect(find.textContaining('Voice input failed'), findsOneWidget);
      expect(draft(tester), 'typed draft');
      expect(catalog.searches, isEmpty);
    });

    testWidgets('retyping an edited online draft retires a delayed transcript',
        (tester) async {
      final result = Completer<String?>();
      mockProvider((_) => result.future);
      await show(tester, screen: const MusicScreen(embedded: true));
      await tester.pumpAndSettle();
      await search(tester, 'submitted title');
      catalog.responses.single.complete([first]);
      await tester.pumpAndSettle();
      await tester.enterText(field, 'typed draft');
      await openConsent(tester);
      await confirm(tester);
      expect(field.hitTestable(), findsOneWidget);
      await tester.enterText(field, 'typed draf');
      await tester.enterText(field, 'typed draft');
      result.complete('late transcript');
      await tester.pumpAndSettle();
      expect(draft(tester), 'typed draft');
      expect(catalog.searches, ['submitted title']);
    });

    testWidgets('a delayed transcript cannot replace either source draft',
        (tester) async {
      final result = Completer<String?>();
      mockProvider((_) => result.future);
      await show(tester, screen: const MusicScreen(embedded: true));
      await tester.pumpAndSettle();
      await tester.enterText(field, 'online draft');
      await openConsent(tester);
      await confirm(tester);
      expect(tester.widget<IconButton>(mic).onPressed, isNull);

      await tester
          .tap(find.byKey(const ValueKey('music-search-source-library')));
      await tester.pump();
      await tester.enterText(field, 'library draft');
      result.complete('unwanted transcript');
      await tester.pump();
      expect(draft(tester), 'library draft');

      await tester
          .tap(find.byKey(const ValueKey('music-search-source-online')));
      await tester.pumpAndSettle();
      expect(draft(tester), 'online draft');
      expect(catalog.searches, isEmpty);
    });

    testWidgets('voice search filters lyrics locally and retires a mode switch',
        (tester) async {
      final late = Completer<String?>();
      mockProvider((_) => late.future);
      await show(tester, screen: const MusicScreen(embedded: true));
      await tester
          .tap(find.byKey(const ValueKey('music-search-source-library')));
      await tester.pumpAndSettle();
      final lyrics = find.widgetWithText(ChoiceChip, 'Lyrics');
      Future<void> changeMode() async {
        await tester.ensureVisible(lyrics);
        await tester.tap(lyrics);
        await tester.pump(const Duration(milliseconds: 300));
      }

      await changeMode();
      await openConsent(tester);
      await confirm(tester);
      await changeMode();
      late.complete('retired lyric');
      await tester.pump();
      expect(draft(tester), isEmpty);
      mockProvider((_) async => 'river song');
      await changeMode();
      await openConsent(tester);
      await confirm(tester);
      expect(draft(tester), 'river song');
      expect(catalog.searches, isEmpty);
      expect(catalog.suggestionRequests, isEmpty);
      await tester.pumpWidget(const SizedBox.shrink());
    });

    testWidgets('Library voice input only fills the Library draft',
        (tester) async {
      mockProvider((_) async => 'rehearsal');
      await show(tester, screen: const MusicScreen(embedded: true));
      await tester.pumpAndSettle();
      await tester.enterText(field, 'online draft');
      await tester
          .tap(find.byKey(const ValueKey('music-search-source-library')));
      await tester.pump();
      await openConsent(tester);
      await confirm(tester);
      expect(draft(tester), 'rehearsal');

      await tester
          .tap(find.byKey(const ValueKey('music-search-source-online')));
      await tester.pumpAndSettle();
      expect(draft(tester), 'online draft');
      expect(catalog.searches, isEmpty);
    });
  });

  testWidgets('swiping an Online song uses the song queue command',
      (tester) async {
    await tester.runAsync(() =>
        settings.setMusicSongSwipeTowardEnd(MusicSongRowSwipeAction.playNext));
    await show(tester, screen: const MusicScreen(initialQuery: 'two songs'));
    catalog.responses.single.complete([first, second]);
    await tester.pumpAndSettle();
    final row = find.byKey(ValueKey('music-song-search-0-${first.videoId}'));

    await tester.drag(row, const Offset(100, 0));
    await tester.pumpAndSettle();
    expect(player.calls.single.videos.map((song) => song.videoId),
        [first.videoId]);
    expect(player.calls.single.audio, isTrue);

    await tester.tap(row);
    await tester.pumpAndSettle();
    expect(player.calls.last.videos.single.videoId, first.videoId);
  });

  testWidgets(
      'online song selection saves and queues nonadjacent songs in display order',
      (tester) async {
    const third = MusicTrack(videoId: 'thirdsong03', title: 'Third song');
    await show(tester, screen: const MusicScreen(initialQuery: 'three songs'));
    catalog.responses.single.complete([first, second, third]);
    await tester.pumpAndSettle();
    final firstSong = find.text(first.title);
    final lastSong = find.text(third.title);
    final actions = find.byTooltip('Actions for selected songs');
    Future<void> settleAction() async {
      for (var i = 0; i < 5 && actions.evaluate().isNotEmpty; i++) {
        await tester.runAsync(() => Future<void>.delayed(Duration.zero));
        await tester.pumpAndSettle();
      }
    }

    await tester.longPress(lastSong, kind: PointerDeviceKind.mouse);
    await tester.pumpAndSettle();
    expect(actions, findsNothing);
    expect(find.byKey(const ValueKey('music-song-play')), findsOneWidget);
    expect(player.calls, isEmpty);
    await tester.tap(find.text('Select song'));
    await tester.pumpAndSettle();
    expect(find.text('1 selected'), findsOneWidget);
    await tester.tap(firstSong);
    await tester.pumpAndSettle();
    expect(find.text('2 selected'), findsOneWidget);
    await tester.tap(lastSong);
    await tester.pumpAndSettle();
    expect(find.text('1 selected'), findsOneWidget);
    await tester.tap(find.byTooltip('Select all'));
    await tester.pumpAndSettle();
    expect(find.text('3 selected'), findsOneWidget);
    await tester.binding.handlePopRoute();
    await tester.pumpAndSettle();
    expect(actions, findsNothing);
    expect(player.calls, isEmpty);

    final menu = find.descendant(
      of: find.byKey(const ValueKey('music-song-search-2-thirdsong03')),
      matching: find.byTooltip('Music actions'),
    );
    await tester.tap(menu);
    await tester.pumpAndSettle();
    await tester.tap(find.text('Select song'));
    await tester.pumpAndSettle();
    await tester.tap(firstSong);
    await tester.pumpAndSettle();
    await tester.tap(actions);
    await tester.pumpAndSettle();
    expect(find.text('Remove from Saved Songs'), findsNothing);
    await tester.tap(find.text('Save to playlist'));
    await tester.pumpAndSettle();
    await tester.runAsync(() async {
      await tester.tap(find.text('Watch Later'));
      await Future.doWhile(() async {
        await Future<void>.delayed(const Duration(milliseconds: 1));
        return service
                .getLocalPlaylists()
                .singleWhere(
                    (playlist) => playlist.playlistId == localWatchLaterId)
                .videos
                .length !=
            2;
      }).timeout(const Duration(seconds: 5));
    });
    await tester.pumpAndSettle();
    await settleAction();
    final saved = service
        .getLocalPlaylists()
        .singleWhere((playlist) => playlist.playlistId == localWatchLaterId);
    expect(saved.videos.map((video) => video.videoId),
        [first.videoId, third.videoId]);
    expect(actions, findsNothing);

    const position = Duration(seconds: 42);
    player
        .commitSelection([second.toVideo()], 0, mini: true, position: position);
    await tester.pumpAndSettle();
    final playing = player.state.currentQueueId;
    await tester.longPress(lastSong);
    await tester.pumpAndSettle();
    await tester.tap(find.text('Select song'));
    await tester.pumpAndSettle();
    await tester.tap(firstSong);
    await tester.pumpAndSettle();
    await tester.tap(actions);
    await tester.pumpAndSettle();
    expect(find.text('Play next'), findsOneWidget);
    await tester.tap(find.text('Add to queue'));
    await tester.pumpAndSettle();
    await settleAction();
    expect(player.state.videos.map((video) => video.videoId),
        [second.videoId, first.videoId, third.videoId]);
    expect(player.state.currentQueueId, playing);
    expect(player.state.position, position);
    expect(player.calls, isEmpty);
    expect(actions, findsNothing);

    await tester.tap(firstSong);
    await tester.pumpAndSettle();
    expect(player.calls.single.startIndex, 0);
    expect(player.calls.single.songTap, isTrue);
  });

  testWidgets('only explicit music search submissions produce learning signals',
      (tester) async {
    final events = <Map>[];
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(const MethodChannel('videre/recommendations'),
            (call) async {
      final args = call.arguments as Map;
      events.addAll((args['events'] as List).cast<Map>());
      return {
        'state': <String, Object?>{},
        'ranked': <Object?>[],
        'summary': <String, Object?>{}
      };
    });
    await show(tester, screen: const MusicScreen(initialQuery: 'jazz music'));
    catalog.responses.single.complete([]);
    await tester.pumpAndSettle();
    expect(events, isEmpty);
    await search(tester, 'explicit jazz');
    catalog.responses.last.complete([]);
    await tester.pumpAndSettle();
    expect(
        events
            .where((event) => event['type'] == 'search')
            .map((event) => event['query']),
        ['explicit jazz']);
  });

  testWidgets(
      'Music search hides listed uploaders, labels warnings and can reveal the same results',
      (tester) async {
    await tester.runAsync(installCommunityMusicFilters);
    await show(tester);
    await search(tester, 'music');
    catalog.responses.single.complete([
      const MusicTrack(
          videoId: 'hiddenmusic',
          title: 'Listed song',
          uploaderChannelId: musicListedUploader),
      const MusicTrack(
          videoId: 'warnedmusic',
          title: 'Warned song',
          uploaderChannelId: youtubeWarnedUploader),
    ]);
    await tester.pumpAndSettle();

    expect(find.text('Listed song'), findsNothing);
    expect(find.text('Warned song'), findsOneWidget);
    expect(find.byType(CommunityMatchLabels), findsOneWidget);
    await tester.tap(find.textContaining('Show hidden results'));
    await tester.pumpAndSettle();
    expect(find.text('Listed song'), findsOneWidget);
    expect(find.byType(CommunityMatchLabels), findsNWidgets(2));

    await tester.tap(find.text('Listed by Flow AI music'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Allow this channel'));
    // Sembast completes writes on the real event loop while the dialog and
    // result-list updates are scheduled on the widget test's fake clock.
    for (var attempt = 0; attempt < 8; attempt++) {
      if (communityFilters
          .exceptions(CommunityList.aimusic)
          .contains(musicListedUploader)) {
        break;
      }
      await tester.runAsync(() => Future<void>.delayed(Duration.zero));
      await tester.pump(const Duration(milliseconds: 100));
    }
    expect(communityFilters.exceptions(CommunityList.aimusic),
        {musicListedUploader});
    await tester.pumpAndSettle();
    expect(find.text('Listed song'), findsOneWidget);
    expect(find.text('Listed by Flow AI music'), findsNothing);
    expect(find.text('Hide hidden results'), findsNothing);
    expect(catalog.searches, ['music']);
  });

  testWidgets('a genre shortcut searches the selected Invidious catalog once',
      (tester) async {
    await show(tester, screen: const MusicScreen(initialQuery: 'jazz music'));
    expect(catalog.searches, ['jazz music']);
    expect(find.text('jazz music'), findsOneWidget);
    catalog.responses.single.complete([first]);
    await tester.pumpAndSettle();
    expect(find.text('First song'), findsOneWidget);
    await show(tester, screen: const MusicScreen(initialQuery: 'jazz music'));
    expect(catalog.searches, ['jazz music']);
    await tester.tap(find.text('First song'));
    await tester.pumpAndSettle();
    expect(player.calls.single.videos.single.videoId, first.videoId);
    expect(player.calls.single.audio, isTrue);
  });

  testWidgets('a Music artist search route keeps its seeded query editable',
      (tester) async {
    const initial = 'Earth, Wind & Fire feat. J. Cole';
    const edited = 'Earth, Wind & Fire';
    const server = Server(url: 'https://instance.example', inUse: true);
    await tester.runAsync(() => db.upsertServer(server));
    app.setServer(server);
    final router = appRouter = _MusicScreenRouter();
    addTearDown(router.dispose);
    await show(
      tester,
      appShell: MaterialApp.router(
        localizationsDelegates: AppLocalizations.localizationsDelegates,
        supportedLocales: AppLocalizations.supportedLocales,
        routerConfig: router.config(),
      ),
    );
    await tester.pumpAndSettle();

    unawaited(router.push<void>(MusicRoute(
      initialQuery: initial,
      initialSearchType: MusicCatalogSearchType.artists,
    )));
    await tester.pumpAndSettle();

    final field = find.byKey(const ValueKey('music-search'));
    final artists = find.widgetWithText(ChoiceChip, 'Artists');
    expect(tester.widget<TextField>(field).controller!.text, initial);
    expect(tester.widget<ChoiceChip>(artists).selected, isTrue);
    expect(tester.testTextInput.isVisible, isFalse);
    expect(find.widgetWithText(ListTile, artist.name), findsOneWidget);
    expect(catalog.artistSearches, [initial]);
    expect(catalog.artistRequests, isEmpty);
    expect(catalog.searches, isEmpty);

    await search(tester, edited);
    await tester.pumpAndSettle();
    expect(catalog.artistSearches, [initial, edited]);

    await tester.tap(find.widgetWithText(ListTile, artist.name));
    await tester.pumpAndSettle();
    expect(catalog.artistRequests, [artist.id]);
    expect(find.text('Artist description'), findsOneWidget);

    await tester.binding.handlePopRoute();
    await tester.pumpAndSettle();
    expect(find.text('Artist description'), findsNothing);
    expect(tester.widget<TextField>(field).controller!.text, edited);
    expect(tester.widget<ChoiceChip>(artists).selected, isTrue);

    await tester.binding.handlePopRoute();
    await tester.pumpAndSettle();
    expect(tester.widget<TextField>(field).controller!.text, isEmpty);
    expect(catalog.artistSearches, [initial, edited]);
  });

  testWidgets('editing an artist lookup prevents a late song credit redirect',
      (tester) async {
    catalog.paginate = true;
    await show(tester,
        screen: const MusicScreen(
          initialQuery: 'Artist',
          initialSearchType: MusicCatalogSearchType.artists,
          artistFromSong: true,
        ));
    final request = catalog.pageRequests.single;
    final field = find.byKey(const ValueKey('music-search'));
    await tester.enterText(field, 'Edited');
    request.response.complete(_page(const [MusicCatalogArtistHit(artist)]));
    await tester.pumpAndSettle();
    expect(catalog.artistRequests, isEmpty);
    expect(tester.widget<TextField>(field).controller!.text, 'Edited');
    expect(find.widgetWithText(ListTile, artist.name), findsNothing);
  });

  testWidgets('editing a resolved name retires the pending artist overview',
      (tester) async {
    final overview = catalog.pendingArtist = Completer<MusicArtistPage>();
    catalog.artistResults = [artist];
    await show(tester,
        screen: const MusicScreen(
          initialQuery: 'Artist',
          initialSearchType: MusicCatalogSearchType.artists,
          artistFromSong: true,
        ));
    await tester.pump();
    expect(catalog.artistRequests, [artist.id]);
    final field = find.byKey(const ValueKey('music-search'));
    await tester.enterText(field, 'Another artist');
    overview.complete(const MusicArtistPage(artist: artist, songs: [second]));
    await tester.pumpAndSettle();
    expect(find.text('Second song'), findsNothing);
    expect(tester.widget<TextField>(field).controller!.text, 'Another artist');
    await tester.testTextInput.receiveAction(TextInputAction.search);
    await tester.pumpAndSettle();
    expect(catalog.artistSearches, ['Artist', 'Another artist']);
    expect(catalog.artistRequests, [artist.id]);
  });

  testWidgets('retrying a failed name lookup still opens the exact performer',
      (tester) async {
    catalog.paginate = true;
    await show(tester,
        screen: const MusicScreen(
          initialQuery: 'Artist',
          initialSearchType: MusicCatalogSearchType.artists,
          artistFromSong: true,
        ));
    catalog.pageRequests.single.response
        .completeError(TimeoutException('Offline'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Retry'));
    await tester.pump();
    expect(catalog.pageRequests, hasLength(2));
    catalog.pageRequests.last.response
        .complete(_page(const [MusicCatalogArtistHit(artist)]));
    await tester.pumpAndSettle();
    expect(catalog.artistRequests, [artist.id]);
    expect(find.text('Second song'), findsOneWidget);
    expect(find.text('View channel'), findsNothing);
  });

  testWidgets('a seeded artist query clears when its session changes',
      (tester) async {
    catalog.paginate = true;
    const query = 'Private playback byline';
    await show(tester,
        screen: const MusicScreen(
          initialQuery: query,
          initialSearchType: MusicCatalogSearchType.artists,
        ));
    final request = catalog.pageRequests.single;
    expect(request.query, query);
    expect(request.type, MusicCatalogSearchType.artists);
    expect(request.isCurrent!(), isTrue);

    app.setServer(const Server(url: 'https://other.example'));
    await tester.pump();
    expect(request.isCurrent!(), isFalse);
    request.response.complete(_page(const [MusicCatalogArtistHit(artist)]));
    await tester.pumpAndSettle();

    final field = find.byKey(const ValueKey('music-search'));
    expect(tester.widget<TextField>(field).controller!.text, isEmpty);
    expect(find.widgetWithText(ListTile, artist.name), findsNothing);
    expect(catalog.pageRequests, hasLength(1));
  });

  testWidgets('a replacement genre drops late results from its predecessor',
      (tester) async {
    await show(tester, screen: const MusicScreen(initialQuery: 'pop music'));
    await show(tester,
        screen: const MusicScreen(initialQuery: 'electronic music'));
    expect(catalog.searches, ['pop music', 'electronic music']);
    catalog.responses[1].complete([second]);
    await tester.pumpAndSettle();
    catalog.responses[0].complete([first]);
    await tester.pumpAndSettle();
    expect(find.text('Second song'), findsOneWidget);
    expect(find.text('First song'), findsNothing);
  });

  for (final draft in ['', 'another artist']) {
    testWidgets('editing a submitted artist query to "$draft" retires its rows',
        (tester) async {
      await show(tester);
      await tester.tap(find.text('Artists'));
      await search(tester, 'artist');
      await tester.pumpAndSettle();
      expect(find.text('Artist'), findsOneWidget);

      await tester.enterText(find.byKey(const ValueKey('music-search')), draft);
      await tester.pumpAndSettle();
      expect(find.text('Artist'), findsNothing);
      expect(find.text('Search for a song, album, artist, or public playlist.'),
          findsOneWidget);
      expect(catalog.artistSearches, ['artist']);
    });
  }

  testWidgets('clearing a mounted route removes completed results and query',
      (tester) async {
    await show(tester, screen: const MusicScreen(initialQuery: 'jazz music'));
    catalog.responses.single.complete([first]);
    await tester.pumpAndSettle();
    expect(find.text('First song'), findsOneWidget);

    await show(tester);

    expect(find.text('First song'), findsNothing);
    expect(find.text('jazz music'), findsNothing);
    expect(find.text('Search for a song, album, artist, or public playlist.'),
        findsOneWidget);
  });

  testWidgets('blank search arguments do not make catalog requests',
      (tester) async {
    await show(tester, screen: const MusicScreen(initialQuery: '   '));
    await tester.pumpAndSettle();
    expect(catalog.searches, isEmpty);
    expect(find.text('Search for a song, album, artist, or public playlist.'),
        findsOneWidget);
  });

  testWidgets('Invidious search exposes supported categories and plays songs',
      (tester) async {
    await show(tester);
    await tester.pumpAndSettle();
    expect(find.text('Search songs, albums, artists, or playlists'),
        findsOneWidget);
    expect(find.widgetWithText(ChoiceChip, 'Artists'), findsOneWidget);
    expect(find.widgetWithText(ChoiceChip, 'Albums'), findsOneWidget);
    expect(find.widgetWithText(ChoiceChip, 'Channels'), findsNothing);
    expect(find.textContaining('selected Invidious instance'), findsOneWidget);
    await search(tester, 'song');
    final frame = '/vi/${first.videoId}/mqdefault.jpg';
    catalog.responses.single.complete([
      MusicTrack(
          videoId: first.videoId,
          title: first.title,
          artists: first.artists,
          videoThumbnails: [ImageObject(null, frame, 320, 180)])
    ]);
    await tester.pumpAndSettle();
    final result = find.byKey(ValueKey('music-song-search-0-${first.videoId}'));
    final community = tester.widget<CommunityMusicArtwork>(find.descendant(
        of: result, matching: find.byType(CommunityMusicArtwork)));
    expect(community.allowLookup, isFalse);
    final artwork = tester.widget<Thumbnail>(
        find.descendant(of: result, matching: find.byType(Thumbnail)));
    expect(artwork.images!.single.url, frame);
    expect(artwork.useInvidiousProxy, isTrue);
    await tester.tap(find.text('First song'));
    await tester.pumpAndSettle();
    final played = player.calls.single.videos.single;
    expect(played.videoId, first.videoId);
    expect(played.musicMetadata!.thumbnails, isEmpty);
    expect(player.calls.single.audio, isTrue);
    expect(player.calls.single.queueTitle,
        AppLocalizations.of(tester.element(result))!.search);
  });

  testWidgets('Online types open the matching result for the same title',
      (tester) async {
    const title = 'Same title';
    const song = MusicTrack(videoId: 'sharedsong1', title: title);
    const album = MusicAlbum(id: 'OLAK5uy_shared', title: title);
    const artist = MusicArtist(id: 'UC0123456789abcdefghijAB', name: title);
    const playlist = MusicPlaylist(id: 'PLshared', title: title);
    catalog.paginate = true;
    await show(tester, screen: const MusicScreen(embedded: true));

    Future<void> select(String label, MusicCatalogSearchType type) async {
      final chip = find.widgetWithText(ChoiceChip, label);
      await tester.ensureVisible(chip);
      await tester.tap(chip);
      await tester.pump();
      expect(catalog.pageRequests.last.query, title);
      expect(catalog.pageRequests.last.type, type);
      expect(catalog.pageRequests.last.page, 1);
    }

    Future<void> showHit(MusicCatalogSearchHit hit) async {
      catalog.pageRequests.last.response.complete(_page([hit]));
      await tester.pumpAndSettle();
      expect(find.widgetWithText(ListTile, title), findsOneWidget);
    }

    Future<void> backToType(String label) async {
      await tester.binding.handlePopRoute();
      await tester.pumpAndSettle();
      expect(
          tester
              .widget<ChoiceChip>(find.widgetWithText(ChoiceChip, label))
              .selected,
          isTrue);
      expect(find.widgetWithText(ListTile, title), findsOneWidget);
    }

    await search(tester, title);
    final staleSong = catalog.pageRequests.single;
    await select('Albums', MusicCatalogSearchType.albums);
    expect(staleSong.isCurrent!(), isFalse);
    staleSong.response.complete(_page(const [MusicCatalogSongHit(song)]));
    await showHit(const MusicCatalogAlbumHit(album));
    catalog.collection = const MusicCollection(
        id: 'OLAK5uy_shared', title: title, tracks: [first]);
    await tester.tap(find.byKey(const ValueKey('albums:OLAK5uy_shared')));
    await tester.pumpAndSettle();
    expect(catalog.playlistRequests, [album.id]);
    expect(find.text('Release'), findsOneWidget);
    expect(find.text(first.title), findsOneWidget);
    await backToType('Albums');

    await select('Artists', MusicCatalogSearchType.artists);
    await showHit(const MusicCatalogArtistHit(artist));
    catalog.pendingArtist = Completer<MusicArtistPage>()
      ..complete(const MusicArtistPage(
          artist: artist, description: 'Verified artist details'));
    await tester
        .tap(find.byKey(const ValueKey('artists:UC0123456789abcdefghijAB')));
    await tester.pumpAndSettle();
    expect(catalog.artistRequests, [artist.id]);
    expect(find.text('Verified artist details'), findsOneWidget);
    await backToType('Artists');

    await select('Playlists', MusicCatalogSearchType.playlists);
    await showHit(const MusicCatalogPlaylistHit(playlist));
    catalog.collection =
        const MusicCollection(id: 'PLshared', title: title, tracks: [second]);
    await tester.tap(find.byKey(const ValueKey('playlists:PLshared')));
    await tester.pumpAndSettle();
    expect(catalog.playlistRequests, [album.id, playlist.id]);
    expect(find.text('Release'), findsNothing);
    expect(find.text(second.title), findsOneWidget);
    await backToType('Playlists');

    await select('Songs', MusicCatalogSearchType.songs);
    await showHit(const MusicCatalogSongHit(song));
    await tester.tap(find.widgetWithText(ListTile, title));
    await tester.pumpAndSettle();
    expect(player.calls.single.videos.single.videoId, song.videoId);

    await select('Albums', MusicCatalogSearchType.albums);
    catalog.pageRequests.last.response.complete(_page(const []));
    await tester.pumpAndSettle();
    expect(find.text('No results found.'), findsOneWidget);
  });

  for (final findsAlbum in [true, false]) {
    testWidgets(
        'Albums tries one filtered page automatically, match=$findsAlbum',
        (tester) async {
      catalog.paginate = true;
      await show(tester, screen: const MusicScreen(embedded: true));
      final albums = find.widgetWithText(ChoiceChip, 'Albums');
      await tester.ensureVisible(albums);
      await tester.tap(albums);
      await tester.pump();
      await search(tester, 'artist');
      catalog.pageRequests.single.response
          .complete(_page(const [], rawKeys: ['playlists:first']));
      await tester.pump();
      final next = catalog.pageRequests.last;
      expect(next.type, MusicCatalogSearchType.albums);
      expect(next.page, 2);
      const hit = MusicCatalogAlbumHit(
          MusicAlbum(id: 'OLAK5uy_hit', title: 'Real album'));
      next.response.complete(findsAlbum
          ? _page(const [hit])
          : _page(const [], rawKeys: ['playlists:second']));
      await tester.pumpAndSettle();
      expect(catalog.pageRequests, hasLength(2));
      expect(find.text('No results found.'), findsNothing);
      if (findsAlbum) {
        expect(find.text('Real album'), findsOneWidget);
      } else {
        expect(find.text('No albums on this page.'), findsOneWidget);
        final more = find.widgetWithText(TextButton, 'Load more');
        await tester.ensureVisible(more);
        await tester.tap(more);
        await tester.pump();
        expect(catalog.pageRequests.last.page, 3);
        catalog.pageRequests.last.response.complete(_page(const []));
        await tester.pumpAndSettle();
        expect(find.text('No results found.'), findsOneWidget);
      }
    });
  }

  testWidgets('historical song album labels do not offer album navigation',
      (tester) async {
    await show(tester);
    await search(tester, 'first');
    catalog.responses.single.complete([first]);
    await tester.pumpAndSettle();
    expect(find.text('Album'), findsOneWidget);
    expect(find.widgetWithText(TextButton, 'Album'), findsNothing);
    expect(catalog.playlistRequests, isEmpty);
    expect(player.calls, isEmpty);
  });

  testWidgets('new searches discard late results from older requests',
      (tester) async {
    await show(tester);
    await search(tester, 'first');
    await search(tester, 'second');
    expect(catalog.searches, ['first', 'second']);
    catalog.responses[1].complete([second]);
    await tester.pumpAndSettle();
    expect(find.text('Second song'), findsOneWidget);
    catalog.responses[0].complete([first]);
    await tester.pumpAndSettle();
    expect(find.text('Second song'), findsOneWidget);
    expect(find.text('First song'), findsNothing);
  });

  testWidgets('moving the caret avoids rescanning the Music library',
      (tester) async {
    final reads = _LibraryReads();
    service = reads;
    final library = MusicLibraryService.forProfile(db, db.profileId);
    await tester.runAsync(() => library.save(const MusicLibraryEntry(
        kind: MusicLibraryKind.song,
        id: 'firstsong01',
        title: 'Another demo')));
    await show(tester, screen: const MusicScreen(embedded: true));
    await tester.tap(find.byKey(const ValueKey('music-search-source-library')));
    await tester.pumpAndSettle();
    final field = find.byKey(const ValueKey('music-search'));
    await search(tester, 'demo');
    await tester.pumpAndSettle();
    expect(find.text('Another demo'), findsOneWidget);
    final before = reads.playlists;
    expect(before, greaterThan(0));
    final input = tester.widget<TextField>(field).controller!;
    for (var offset = 0; offset < 4; offset++) {
      input.selection = TextSelection.collapsed(offset: offset);
      await tester.pump();
    }
    expect(reads.playlists, before);
    await tester
        .state<MusicScreenState>(find.byType(MusicScreen))
        .refreshSearch();
    await tester.pumpAndSettle();
    final refreshed = reads.playlists;
    expect(refreshed, greaterThan(before));
    await search(tester, 'another');
    await tester.pumpAndSettle();
    expect(reads.playlists, greaterThan(refreshed));
    await tester.runAsync(() => library.save(const MusicLibraryEntry(
        kind: MusicLibraryKind.song,
        id: 'secondsong2',
        title: 'Another recording')));
    await tester.pumpAndSettle();
    expect(find.text('Another recording'), findsOneWidget);
    app.setGlobalLoading(true);
    await tester.pumpAndSettle();
    expect(input.text, isEmpty);
    expect(find.text('Another recording'), findsNothing);
    expect(catalog.searches, isEmpty);
  });

  testWidgets('unified search restores each source draft and results viewport',
      (tester) async {
    tester.view.devicePixelRatio = 1;
    tester.view.physicalSize = const Size(800, 720);
    addTearDown(tester.view.resetDevicePixelRatio);
    addTearDown(tester.view.resetPhysicalSize);
    final library = MusicLibraryService.forProfile(db, db.profileId);
    await tester.runAsync(() => library.importSongs([
          for (var i = 0; i < 35; i++)
            MusicLibraryEntry(
              kind: MusicLibraryKind.song,
              id: 'saved${i.toString().padLeft(6, '0')}',
              title: 'Démo recording $i',
            ),
        ]));
    catalog.artistResults = [
      for (var i = 0; i < 35; i++)
        MusicArtist(
            id: 'UC${i.toString().padLeft(22, 'A')}', name: 'Artist $i'),
    ];
    await show(tester, screen: const MusicScreen(embedded: true));
    await tester.pumpAndSettle();
    const channels = 'Artists';
    final channelFilter = find.widgetWithText(ChoiceChip, channels);
    final field = find.byKey(const ValueKey('music-search'));
    final online = find.byKey(const ValueKey('music-search-source-online'));
    final local = find.byKey(const ValueKey('music-search-source-library'));
    final onlineView =
        find.byKey(const ValueKey('music-search-online-viewport'));
    final libraryView =
        find.byKey(const ValueKey('music-search-library-viewport'));
    ScrollPosition position(Finder view) => tester
        .state<ScrollableState>(
            find.descendant(of: view, matching: find.byType(Scrollable)).first)
        .position;

    await tester.tap(channelFilter);
    await search(tester, 'artists');
    await tester.pumpAndSettle();
    expect(find.text('Artist 0'), findsOneWidget);
    await tester.drag(onlineView, const Offset(0, -380));
    await tester.pumpAndSettle();
    final onlineOffset = position(onlineView).pixels;
    expect(onlineOffset, greaterThan(180));

    await tester.tap(local);
    await tester.pumpAndSettle();
    expect(tester.widget<TextField>(field).controller!.text, isEmpty);
    expect(channelFilter, findsNothing);
    expect(onlineView, findsNothing);
    await search(tester, 'demo');
    await tester.pumpAndSettle();
    expect(find.textContaining('Démo recording'), findsWidgets);
    await tester.drag(libraryView, const Offset(0, -260));
    await tester.pumpAndSettle();
    final libraryOffset = position(libraryView).pixels;
    expect(libraryOffset, greaterThan(125));

    await tester.tap(online);
    await tester.pumpAndSettle();
    expect(tester.widget<TextField>(field).controller!.text, 'artists');
    expect(tester.widget<ChoiceChip>(channelFilter).selected, isTrue);
    expect(position(onlineView).pixels, closeTo(onlineOffset, 1));
    expect(libraryView, findsNothing);
    final retainedLibrary = find.byKey(
        const ValueKey('music-search-library-viewport'),
        skipOffstage: false);
    expect(retainedLibrary, findsOneWidget);
    expect(
        find.descendant(
            of: retainedLibrary,
            matching: find.byType(Scrollable, skipOffstage: false),
            skipOffstage: false),
        findsNothing);
    await tester.tap(local);
    await tester.pumpAndSettle();
    expect(tester.widget<TextField>(field).controller!.text, 'demo');
    expect(position(libraryView).pixels, closeTo(libraryOffset, 1));
    expect(tester.widget<TextField>(field).focusNode!.hasFocus, isFalse);
    expect(tester.testTextInput.isVisible, isFalse);

    final songs = find.widgetWithText(FilterChip, 'Songs');
    await tester.tap(songs);
    await tester.pumpAndSettle();
    expect(tester.widget<FilterChip>(songs).selected, isTrue);
    expect(position(libraryView).pixels, 0);
    await tester.drag(libraryView, const Offset(0, -210));
    await tester.pumpAndSettle();
    final songsOffset = position(libraryView).pixels;
    expect(songsOffset, greaterThan(100));
    await tester.tap(online);
    await tester.pumpAndSettle();
    expect(tester.widget<ChoiceChip>(channelFilter).selected, isTrue);
    expect(position(onlineView).pixels, closeTo(onlineOffset, 1));
    await tester.tap(local);
    await tester.pumpAndSettle();
    expect(tester.widget<FilterChip>(songs).selected, isTrue);
    expect(position(libraryView).pixels, closeTo(songsOffset, 1));
    expect(catalog.artistSearches, ['artists']);
    expect(catalog.searches, isEmpty);
  });

  testWidgets('Library categories combine saved songs and local playlists',
      (tester) async {
    final playlistId = await tester.runAsync(() async {
      final library = MusicLibraryService.forProfile(db, db.profileId);
      await library.save(const MusicLibraryEntry(
          kind: MusicLibraryKind.song,
          id: 'firstsong01',
          title: 'Saved rehearsal'));
      final id = (await service.createPlayList('Rehearsal mix', 'local'))!;
      await library.markLocalPlaylist(id);
      return id;
    });
    await show(tester, screen: const MusicScreen(embedded: true));
    final online = find.byKey(const ValueKey('music-search-source-online'));
    final local = find.byKey(const ValueKey('music-search-source-library'));
    final field = find.byKey(const ValueKey('music-search'));
    final all = find.widgetWithText(ChoiceChip, 'All');
    final songs = find.widgetWithText(FilterChip, 'Songs');
    final playlists = find.widgetWithText(FilterChip, 'Playlists');
    final channels = find.widgetWithText(ChoiceChip, 'Artists');
    final saved = find.widgetWithText(ListTile, 'Saved rehearsal');
    final mix = find.widgetWithText(ListTile, 'Rehearsal mix');

    await tester.tap(channels);
    await search(tester, 'artist');
    await tester.pumpAndSettle();
    expect(find.text('Artist'), findsOneWidget);
    expect(tester.widget<ChoiceChip>(all).selected, isFalse);
    expect(tester.widget<ChoiceChip>(channels).selected, isTrue);
    await tester.tap(local);
    await tester.pump();
    await search(tester, 'rehearsal');
    await tester.pumpAndSettle();
    expect(tester.widget<ChoiceChip>(all).selected, isTrue);
    expect(saved, findsOneWidget);
    expect(mix, findsOneWidget);
    expect(channels, findsNothing);

    // An old row can still be in the render tree before the filter rebuilds.
    // It must not launch, even if that song belongs to the selected type too.
    final oldSongTap = tester.widget<ListTile>(saved).onTap!;
    await tester.tap(songs);
    oldSongTap();
    await tester.pumpAndSettle();
    expect(player.calls, isEmpty);
    expect(saved, findsOneWidget);
    expect(mix, findsNothing);
    await tester.tap(saved);
    await tester.pumpAndSettle();
    expect(player.calls.single.videos.single.videoId, 'firstsong01');
    expect(player.resultSongs, ['firstsong01']);

    await tester.tap(playlists);
    await tester.pumpAndSettle();
    expect(saved, findsOneWidget);
    expect(mix, findsOneWidget);
    expect(tester.widget<FilterChip>(songs).selected, isTrue);
    expect(tester.widget<FilterChip>(playlists).selected, isTrue);
    await tester.tap(songs);
    await tester.pumpAndSettle();
    expect(saved, findsNothing);
    expect(mix, findsOneWidget);
    await tester.tap(mix);
    await tester.pumpAndSettle();
    final page = tester.widget<MusicLibraryPage>(find.byType(MusicLibraryPage));
    expect(page.source?.playlistId, playlistId);
    expect(find.text('Rehearsal mix'), findsOneWidget);
    await tester.pageBack();
    await tester.pumpAndSettle();
    expect(tester.widget<FilterChip>(playlists).selected, isTrue);
    expect(tester.widget<TextField>(field).controller!.text, 'rehearsal');
    expect(mix, findsOneWidget);

    await tester.tap(online);
    await tester.pumpAndSettle();
    expect(tester.widget<ChoiceChip>(channels).selected, isTrue);
    expect(tester.widget<TextField>(field).controller!.text, 'artist');
    expect(find.text('Artist'), findsOneWidget);
    await tester.tap(local);
    await tester.pumpAndSettle();
    expect(tester.widget<FilterChip>(playlists).selected, isTrue);
    expect(mix, findsOneWidget);
    expect(catalog.artistSearches, ['artist']);
    expect(catalog.searches, isEmpty);
    expect(catalog.playlistSearches, isEmpty);
    expect(catalog.playlistRequests, isEmpty);

    await waitForLibraryCategories(tester, 'playlists');
    app.setGlobalLoading(true);
    await tester.pump();
    app.setGlobalLoading(false);
    await tester.pumpAndSettle();
    expect(tester.widget<ChoiceChip>(all).selected, isFalse);
    expect(tester.widget<FilterChip>(playlists).selected, isTrue);
    expect(tester.widget<TextField>(field).controller!.text, isEmpty);
  });

  testWidgets('Library category combinations persist per profile',
      (tester) async {
    const allCategories = 'songs,playlists,albums,artists,genres';
    final local = find.byKey(const ValueKey('music-search-source-library'));
    final all = find.widgetWithText(ChoiceChip, 'All');
    final albums = find.widgetWithText(FilterChip, 'Albums');
    final artists = find.widgetWithText(FilterChip, 'Artists');
    final genres = find.widgetWithText(FilterChip, 'Genres');
    final lyrics = find.widgetWithText(ChoiceChip, 'Lyrics');
    final initial = db.profileId;
    final other = (await tester.runAsync(() => db.createProfile('Other')))!;

    bool selected(Finder chip) => tester.widget<FilterChip>(chip).selected;
    Future<void> tapFilter(Finder chip) async {
      await tester.ensureVisible(chip);
      await tester.tap(chip);
      await tester.pumpAndSettle();
    }

    Future<void> openLibrary() async {
      await tester.pumpWidget(const SizedBox.shrink());
      await show(tester, screen: const MusicScreen(embedded: true));
      await tester.tap(local);
      await tester.pumpAndSettle();
    }

    Future<void> useProfile(String id) async {
      await tester.runAsync(() async {
        await db.useProfile(id);
        await app.initState();
      });
      await tester.pumpAndSettle();
      expect(app.state.profileId, id);
    }

    await openLibrary();
    expect(tester.widget<ChoiceChip>(all).selected, isTrue);
    await tapFilter(artists);
    await tapFilter(genres);
    await waitForLibraryCategories(tester, 'artists,genres');
    expect(selected(artists), isTrue);
    expect(selected(genres), isTrue);
    expect(selected(albums), isFalse);

    await tapFilter(lyrics);
    expect(tester.widget<ChoiceChip>(lyrics).selected, isTrue);
    expect(selected(artists), isFalse);
    expect(selected(genres), isFalse);
    await tapFilter(lyrics);
    expect(tester.widget<ChoiceChip>(lyrics).selected, isFalse);
    expect(selected(artists), isTrue);
    expect(selected(genres), isTrue);

    await openLibrary();
    expect(selected(artists), isTrue);
    expect(selected(genres), isTrue);

    await useProfile(other.id);
    expect(tester.widget<ChoiceChip>(all).selected, isTrue);
    await tapFilter(albums);
    await waitForLibraryCategories(tester, 'albums');

    await useProfile(initial);
    expect(selected(artists), isTrue);
    expect(selected(genres), isTrue);
    await tapFilter(all);
    await waitForLibraryCategories(tester, allCategories);
    await openLibrary();
    expect(tester.widget<ChoiceChip>(all).selected, isTrue);

    await useProfile(other.id);
    expect(selected(albums), isTrue);
    await tapFilter(albums);
    await waitForLibraryCategories(tester, allCategories);
    expect(tester.widget<ChoiceChip>(all).selected, isTrue);
    expect(catalog.searches, isEmpty);
    expect(catalog.suggestionRequests, isEmpty);
  });

  testWidgets('Library Search opens local album, artist, and genre details',
      (tester) async {
    tester.view.devicePixelRatio = 1;
    tester.view.physicalSize = const Size(800, 600);
    addTearDown(tester.view.resetDevicePixelRatio);
    addTearDown(tester.view.resetPhysicalSize);
    const channel = MethodChannel('com.github.dvbeckwitt.videre/local_music');
    const tree = 'content://documents/tree/MusicSearch';
    const album = 'Mélody Album';
    const artist = 'Mélody Artist';
    const genre = 'Mélody Genre';
    const title = 'Local navigation track';
    const query = 'melody';
    final library = LocalMusicLibrary.instance;
    final messenger =
        TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
    messenger.setMockMethodCallHandler(channel, (call) async {
      return switch (call.method) {
        'getFolder' || 'pickFolder' => {
            'uri': tree,
            'name': 'Music Search',
            'selectionId': 'search-groups'
          },
        'checkFolderAccess' => true,
        'listTracks' => [
            {
              'uri': '$tree/document/recording',
              'title': title,
              'album': album,
              'albumKey': 'a' * 64,
              'artist': artist,
              'genre': genre,
            },
          ],
        _ => null,
      };
    });
    addTearDown(() async {
      try {
        await library.disable();
      } finally {
        messenger.setMockMethodCallHandler(channel, null);
      }
    });
    final chosen = await tester.runAsync(
        () => library.chooseFolder().timeout(const Duration(seconds: 3)));
    expect(chosen, isTrue);

    Future<void> waitFor(Finder finder) async {
      await tester.pump();
      for (var frame = 0; frame < 12 && finder.evaluate().isEmpty; frame++) {
        await tester.runAsync(() => Future<void>.delayed(Duration.zero));
        await tester.pump(const Duration(milliseconds: 100));
      }
      expect(finder, findsOneWidget);
      await tester.pumpAndSettle();
    }

    await show(tester, screen: const MusicScreen(embedded: true));
    await tester.tap(find.byKey(const ValueKey('music-search-source-library')));
    await tester.pump();
    await search(tester, query);
    await waitFor(find.widgetWithText(ListTile, album));

    final field = find.byKey(const ValueKey('music-search'));
    final track = find.widgetWithText(ListTile, title);
    final genreTitle = find.descendant(
      of: find.byKey(const ValueKey('music-collection-details-pane')),
      matching: find.text(genre),
    );
    for (final group in [album, artist, genre]) {
      final result = find.widgetWithText(ListTile, group);
      expect(result, findsOneWidget);
      await tester.tap(result);
      await waitFor(
          group == genre ? genreTitle : find.widgetWithText(AppBar, group));
      expect(track, findsOneWidget);
      await tester.pageBack();
      await tester.pumpAndSettle();
      expect(tester.widget<TextField>(field).controller!.text, query);
    }

    await tester.tap(find.widgetWithText(ListTile, genre));
    await waitFor(genreTitle);
    app.setGlobalLoading(true);
    await tester.pumpAndSettle();
    expect(track, findsNothing);
    expect(catalog.searches, isEmpty);
    await tester.pumpWidget(const SizedBox.shrink());
  });

  testWidgets(
      'Library Search selection clears on source change and confirms Saved Songs removal',
      (tester) async {
    final library = MusicLibraryService.forProfile(db, db.profileId);
    await tester.runAsync(() => library.importSongs([
          MusicLibraryEntry.song(first.toVideo()),
          MusicLibraryEntry.song(second.toVideo()),
        ]));
    await show(tester, screen: const MusicScreen(embedded: true));
    final local = find.byKey(const ValueKey('music-search-source-library'));
    final online = find.byKey(const ValueKey('music-search-source-online'));
    final firstSong = find.widgetWithText(ListTile, first.title);
    final actions = find.byTooltip('Actions for selected songs');
    final remove = find.text('Remove from Saved Songs');

    await tester.tap(local);
    await tester.pump();
    await search(tester, 'song');
    await tester.pumpAndSettle();
    await tester.longPress(firstSong);
    await tester.pumpAndSettle();
    expect(find.byKey(const ValueKey('music-song-play')), findsOneWidget);
    expect(find.text('1 selected'), findsNothing);
    await tester.binding.handlePopRoute();
    await tester.pumpAndSettle();
    await tester.tap(find.descendant(
        of: firstSong, matching: find.byTooltip('Select song')));
    await tester.pumpAndSettle();
    expect(find.text('1 selected'), findsOneWidget);
    await tester.tap(online);
    await tester.pumpAndSettle();
    await tester.tap(local);
    await tester.pumpAndSettle();
    expect(actions, findsNothing);

    Future<void> requestRemoval() async {
      await tester.tap(actions);
      await tester.pumpAndSettle();
      await tester.tap(remove);
      await tester.pumpAndSettle();
      expect(find.text('Remove this song from Saved Songs?'), findsOneWidget);
    }

    await tester.tap(find.descendant(
        of: firstSong, matching: find.byTooltip('Select song')));
    await tester.pumpAndSettle();
    await requestRemoval();
    await tester.tap(find.text('Cancel'));
    await tester.pumpAndSettle();
    expect(library.contains(MusicLibraryKind.song, first.videoId), isTrue);
    expect(find.text('1 selected'), findsOneWidget);
    await requestRemoval();
    await tester.runAsync(() async {
      final removed = Completer<void>();
      void onChanged() {
        if (!library.contains(MusicLibraryKind.song, first.videoId) &&
            !removed.isCompleted) {
          removed.complete();
        }
      }

      library.changes.addListener(onChanged);
      try {
        await tester
            .tap(find.widgetWithText(FilledButton, 'Remove from Saved Songs'));
        await tester.pumpAndSettle();
        await removed.future.timeout(const Duration(seconds: 5));
      } finally {
        library.changes.removeListener(onChanged);
      }
    });
    await tester.pumpAndSettle();
    expect(firstSong, findsNothing);
    expect(actions, findsNothing);
    expect(find.widgetWithText(ListTile, second.title), findsOneWidget);
    expect(player.calls, isEmpty);
  });

  testWidgets(
      'playing a Library result clears search focus with the IME hidden',
      (tester) async {
    await tester.runAsync(() => MusicLibraryService.forProfile(db, db.profileId)
        .save(const MusicLibraryEntry(
            kind: MusicLibraryKind.song,
            id: 'firstsong01',
            title: 'Saved rehearsal')));
    await show(tester, screen: const MusicScreen(embedded: true));
    await tester.tap(find.byKey(const ValueKey('music-search-source-library')));
    await tester.pump();
    final field = find.byKey(const ValueKey('music-search'));
    await tester.enterText(field, 'rehearsal');
    tester.testTextInput.hide();
    await tester.pumpAndSettle();

    final search = tester.widget<TextField>(field);
    expect(search.focusNode!.hasFocus, isTrue);
    expect(tester.testTextInput.isVisible, isFalse);
    expect(MediaQuery.viewInsetsOf(tester.element(field)).bottom, isZero);

    final hit = find.widgetWithText(ListTile, 'Saved rehearsal');
    await tester.tap(hit);
    await tester.pumpAndSettle();

    expect(search.focusNode!.hasFocus, isFalse);
    expect(tester.testTextInput.isVisible, isFalse);
    expect(search.controller!.text, 'rehearsal');
    expect(hit, findsOneWidget);
    expect(player.calls.single.videos.single.videoId, 'firstsong01');
    expect(player.calls.single.audio, isTrue);
  });

  testWidgets('Library lyric search shows a line and plays the recording',
      (tester) async {
    final offline = MusicOfflineLyrics(db);
    const track = MusicMetadata(title: 'Night Train', artist: 'Ensemble');
    await tester.runAsync(() => offline.save(
          first.videoId,
          const MusicLyrics.plain('À la rivière, je chante.'),
          track: track,
          durationSeconds: 30,
        ));

    await show(tester, screen: const MusicScreen(embedded: true));
    await tester.tap(find.byKey(const ValueKey('music-search-source-library')));
    await tester.pumpAndSettle();
    final field = find.byKey(const ValueKey('music-search'));
    await tester.enterText(field, 'riviere chante');
    await tester.pump();
    final hit = find.widgetWithText(ListTile, track.title);
    expect(hit, findsNothing);

    final lyrics = find.widgetWithText(ChoiceChip, 'Lyrics');
    await tester.ensureVisible(lyrics);
    await tester.tap(lyrics);
    // The shared device catalog initializes during setup outside fake async.
    for (var frame = 0; frame < 8; frame++) {
      await tester.runAsync(() => Future<void>.delayed(Duration.zero));
      await tester.pump(const Duration(milliseconds: 100));
    }
    expect(find.byType(LinearProgressIndicator), findsNothing);
    expect(hit, findsOneWidget);
    expect(find.textContaining('À la rivière, je chante.'), findsOneWidget);
    expect(catalog.searches, isEmpty);
    expect(catalog.suggestionRequests, isEmpty);

    await tester.tap(hit);
    await tester.pumpAndSettle();
    final selection = player.calls.single;
    expect(selection.videos.single.videoId, first.videoId);
    expect(selection.audio, isTrue);
    expect(selection.startAt, Duration.zero);

    await tester.runAsync(() => offline.remove(first.videoId));
    for (var frame = 0; frame < 8 && hit.evaluate().isNotEmpty; frame++) {
      await tester.runAsync(() => Future<void>.delayed(Duration.zero));
      await tester.pump(const Duration(milliseconds: 100));
    }
    await tester.pumpAndSettle();
    expect(hit, findsNothing);
  });

  testWidgets('only the newest Online response survives a Library source visit',
      (tester) async {
    await tester.runAsync(() => MusicLibraryService.forProfile(db, db.profileId)
        .save(const MusicLibraryEntry(
            kind: MusicLibraryKind.song,
            id: 'offlinelane',
            title: 'Offline library marker')));
    await show(tester, screen: const MusicScreen(embedded: true));
    final online = find.byKey(const ValueKey('music-search-source-online'));
    final local = find.byKey(const ValueKey('music-search-source-library'));
    final marker = find.text('Offline library marker');
    await search(tester, 'older');
    await tester.tap(local);
    await tester.pump();
    await search(tester, 'library marker');
    await tester.pumpAndSettle();
    expect(marker, findsOneWidget);
    final songs = find.widgetWithText(FilterChip, 'Songs');
    await tester.tap(songs);
    await tester.pumpAndSettle();
    expect(marker, findsOneWidget);

    await tester.tap(online);
    await tester.pump();
    await search(tester, 'newer');
    await tester.tap(local);
    await tester.pumpAndSettle();
    expect(marker, findsOneWidget);
    expect(tester.widget<FilterChip>(songs).selected, isTrue);
    catalog.responses[1].complete([second]);
    await tester.pumpAndSettle();
    expect(marker, findsOneWidget);
    expect(find.text('Second song'), findsNothing);
    catalog.responses[0].complete([first]);
    await tester.pumpAndSettle();
    expect(marker, findsOneWidget);
    expect(find.text('First song'), findsNothing);

    await tester.tap(online);
    await tester.pumpAndSettle();
    expect(find.text('newer'), findsOneWidget);
    expect(find.text('Second song'), findsOneWidget);
    expect(find.text('First song'), findsNothing);
    expect(marker, findsNothing);
    expect(catalog.searches, ['older', 'newer']);
  });

  testWidgets('Online All keeps provider order and skips a hidden Top result',
      (tester) async {
    await tester.runAsync(installCommunityMusicFilters);
    catalog.paginate = true;
    await show(tester, screen: const MusicScreen(embedded: true));
    final songs = find.widgetWithText(ChoiceChip, 'Songs');
    final all = find.widgetWithText(ChoiceChip, 'All');
    expect(tester.widget<ChoiceChip>(songs).selected, isTrue);
    await tester.tap(all);
    await search(tester, 'provider order');
    expect(catalog.pageRequests.single.type, MusicCatalogSearchType.all);
    catalog.pageRequests.single.response.complete(_page(const [
      MusicCatalogSongHit(MusicTrack(
          videoId: 'hiddenmusic',
          title: 'Listed song',
          uploaderChannelId: musicListedUploader)),
      MusicCatalogPlaylistHit(
          MusicPlaylist(id: 'PLpublic', title: 'Provider playlist')),
      MusicCatalogSongHit(first),
      MusicCatalogChannelHit(
          MusicArtist(id: 'UCartist', name: 'Ranked channel')),
      MusicCatalogSongHit(second),
    ]));
    await tester.pumpAndSettle();

    expect(find.text('Listed song'), findsNothing);
    expect(find.text('Top result'), findsOneWidget);
    final positions = [
      for (final title in [
        'Top result',
        'Provider playlist',
        'First song',
        'Ranked channel',
        'Second song',
      ])
        tester.getTopLeft(find.text(title)).dy,
    ];
    expect(positions, orderedEquals([...positions]..sort()));
    expect(positions.toSet(), hasLength(positions.length));
    expect(find.text('Provider playlist'), findsOneWidget);
    await tester.tap(find.text('First song'));
    await tester.pumpAndSettle();
    expect(player.calls.single.videos.single.videoId, first.videoId);
    expect(player.calls.single.startIndex, 0);
  });

  testWidgets('Online artist previews open early and survive a search error',
      (tester) async {
    catalog.paginate = true;
    await show(tester, screen: const MusicScreen(embedded: true));
    await tester.tap(find.widgetWithText(ChoiceChip, 'Artists'));
    await tester.pump();

    const hit = MusicCatalogArtistHit(artist);
    final row = find.byKey(ValueKey(hit.key));
    final loadingMore = find.byWidgetPredicate((widget) =>
        widget is CircularProgressIndicator &&
        widget.semanticsLabel == 'Loading more music results…');

    await search(tester, 'artist');
    final opening = catalog.pageRequests.single;
    expect(opening.type, MusicCatalogSearchType.artists);
    expect(opening.page, 1);
    opening.onArtistPreview!([hit]);
    await tester.pump();
    expect(row, findsOneWidget);
    expect(loadingMore, findsOneWidget);
    expect(opening.response.isCompleted, isFalse);

    await tester.tap(row);
    await tester.pumpAndSettle();
    expect(catalog.artistRequests, [artist.id]);
    expect(find.text('Artist description'), findsOneWidget);
    opening.response.complete(_page([hit]));
    await tester.pumpAndSettle();
    await tester.binding.handlePopRoute();
    await tester.pumpAndSettle();

    expect(row, findsOneWidget);
    await tester.tap(find.widgetWithText(TextButton, 'Load more'));
    await tester.pump();
    expect(catalog.pageRequests, hasLength(2));
    final resumed = catalog.pageRequests.last;
    expect(resumed.query, 'artist');
    expect(resumed.type, MusicCatalogSearchType.artists);
    expect(resumed.page, 1);
    resumed.response.complete(_page([hit]));
    await tester.pumpAndSettle();

    await search(tester, 'artist again');
    final failing = catalog.pageRequests.last;
    expect(failing.query, 'artist again');
    failing.onArtistPreview!([hit]);
    await tester.pump();
    expect(row, findsOneWidget);
    expect(loadingMore, findsOneWidget);
    failing.response.completeError(StateError('verification failed'));
    await tester.pumpAndSettle();
    final retry = find.widgetWithText(TextButton, 'Retry');
    expect(row, findsOneWidget);
    expect(loadingMore, findsNothing);
    expect(retry, findsOneWidget);

    await tester.tap(retry);
    await tester.pump();
    final retried = catalog.pageRequests.last;
    expect(retried.query, 'artist again');
    expect(retried.type, MusicCatalogSearchType.artists);
    expect(retried.page, 1);
    retried.response.complete(_page([hit]));
    await tester.pumpAndSettle();
    expect(row, findsOneWidget);
    expect(retry, findsNothing);
  });

  testWidgets(
      'a repeated submission retains the pending first page and preview',
      (tester) async {
    catalog.paginate = true;
    await show(tester,
        screen: const MusicScreen(embedded: true, initialMusicOnly: true));
    await search(tester, 'verified tracks');
    final opening = catalog.progressivePageRequests.single;
    final page = _page(const [MusicCatalogSongHit(first)]);
    opening.onProgress(page);
    await tester.pump();
    await search(tester, ' verified tracks ');
    expect(catalog.verifiedPageRequests, hasLength(1));
    expect(opening.cancellation!.isCancelled, isFalse);
    expect(opening.isCurrent!(), isTrue);
    expect(find.text(first.title), findsOneWidget);
    catalog.verifiedPageRequests.single.response.complete(page);
    await tester.pumpAndSettle();

    await search(tester, 'verified tracks');
    expect(catalog.verifiedPageRequests.map((request) => request.page), [1, 1]);
    catalog.verifiedPageRequests.last.response.complete(page);
    await tester.pumpAndSettle();
  });

  testWidgets('Music only can play its first verified row before completion',
      (tester) async {
    catalog.paginate = true;
    await show(tester,
        screen: const MusicScreen(embedded: true, initialMusicOnly: true));
    await search(tester, 'verified tracks');
    final firstPage = catalog.verifiedPageRequests.single;
    final progress = catalog.progressivePageRequests.single;
    progress.onProgress(_page(const [MusicCatalogSongHit(first)]));
    await tester.pump();
    expect(firstPage.response.isCompleted, isFalse);
    expect(catalog.verifiedPageRequests, hasLength(1));
    expect(find.byType(CircularProgressIndicator), findsOneWidget);

    await tester.tap(find.text(first.title));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 350));
    expect(player.calls.single.videos.single.videoId, first.videoId);
    expect(firstPage.response.isCompleted, isFalse);

    firstPage.response.completeError(
        InvidiousServiceError('Temporary error', statusCode: 503));
    await tester.pumpAndSettle();
    expect(find.text(first.title), findsOneWidget);
    expect(
        find.text('Some songs couldn’t be verified. Retry to check the rest.'),
        findsOneWidget);
    final retry = find.widgetWithText(TextButton, 'Retry');
    await tester.ensureVisible(retry);
    await tester.tap(retry);
    await tester.pump();
    expect(catalog.verifiedPageRequests.map((request) => request.page), [1, 1]);
    catalog.verifiedPageRequests.last.response.complete(
        _page(const [MusicCatalogSongHit(first), MusicCatalogSongHit(second)]));
    await tester.pumpAndSettle();
    expect(find.text(first.title), findsOneWidget);
    expect(find.text(second.title), findsOneWidget);
  });

  testWidgets(
      'Music only keeps verified songs when the remaining requests time out',
      (tester) async {
    catalog.paginate = true;
    await show(tester,
        screen: const MusicScreen(embedded: true, initialMusicOnly: true));
    await search(tester, 'second');
    catalog.progressivePageRequests.single
        .onProgress(_page(const [MusicCatalogSongHit(second)]));
    await tester.pump();
    catalog.verifiedPageRequests.single.response
        .completeError(TimeoutException('details'));
    await tester.pumpAndSettle();
    expect(find.text(second.title), findsOneWidget);
    expect(
        find.text('Some songs couldn’t be verified. Retry to check the rest.'),
        findsOneWidget);
    expect(find.text('Browse offline music'), findsOneWidget);
    expect(find.widgetWithText(TextButton, 'Retry'), findsOneWidget);
    expect(
        find.text('Could not load music. Check your connection and try again.'),
        findsNothing);
  });

  testWidgets('a cached search preview expires and live access loss clears it',
      (tester) async {
    catalog.paginate = true;
    await show(tester,
        screen: const MusicScreen(
            embedded: true, initialSearchType: MusicCatalogSearchType.all));
    await search(tester, 'catalog');
    final request = catalog.progressivePageRequests.single;
    request.onCached!(
        _page(const [MusicCatalogSongHit(first)]), const Duration(seconds: 2));
    await tester.pump();
    expect(find.text(first.title), findsOneWidget);
    expect(catalog.pageRequests, hasLength(1));
    await tester.pump(const Duration(seconds: 2));
    expect(find.text(first.title), findsNothing);

    request.onProgress(_page(const [MusicCatalogSongHit(second)]));
    await tester.pump();
    expect(find.text(second.title), findsOneWidget);
    catalog.pageRequests.single.response.completeError(
        InvidiousServiceError('Access revoked', statusCode: 403));
    await tester.pumpAndSettle();
    expect(find.text(second.title), findsNothing);
    expect(
        find.ancestor(
            of: find.text('Retry'),
            matching:
                find.byWidgetPredicate((widget) => widget is FilledButton)),
        findsOneWidget);
  });

  testWidgets('All search preserves TV focus when a verified artist inserts',
      (tester) async {
    holdTvPlayerStartup(tester);
    catalog.paginate = true;
    await show(tester,
        screen: const MusicScreen(
            embedded: true, initialSearchType: MusicCatalogSearchType.all));
    await search(tester, 'catalog');
    final request = catalog.progressivePageRequests.single;
    request.onProgress(_page(const [MusicCatalogSongHit(first)]));
    await tester.pump();
    final song = find.text(first.title);
    final focus = Focus.of(tester.element(song));
    focus.requestFocus();
    await tester.pump();
    const hits = [MusicCatalogArtistHit(artist), MusicCatalogSongHit(first)];
    request.onProgress(_page(hits));
    await tester.pump();
    expect(Focus.of(tester.element(song)), same(focus));
    expect(focus.hasPrimaryFocus, isTrue);
    expect(tester.getTopLeft(find.byKey(ValueKey(hits.first.key))).dy,
        lessThan(tester.getTopLeft(song).dy));
    catalog.pageRequests.single.response.complete(_page(hits));
    await tester.pumpAndSettle();
    expect(Focus.of(tester.element(song)), same(focus));
    expect(focus.hasPrimaryFocus, isTrue);
    await tester.sendKeyEvent(LogicalKeyboardKey.select);
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 400));
    expect(player.musicSelectionFeedback.value?.occurrence.entry?.videoId,
        first.videoId);
    final tvPlayer =
        tester.element(find.byType(Scaffold).last).read<PlayerCubit>();
    expect(tvPlayer, isNot(same(player)));
    expect(tvPlayer.state.videos.map((song) => song.videoId), [first.videoId]);
    await tester.binding.handlePopRoute();
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 450));
  });

  testWidgets(
      'privacy changes erase cached search rows and edits cancel refresh',
      (tester) async {
    catalog.paginate = true;
    await show(tester,
        screen: const MusicScreen(
            embedded: true, initialSearchType: MusicCatalogSearchType.all));
    await search(tester, 'old query');
    final old = catalog.progressivePageRequests.single;
    final callback = old.onCached!;
    final cached = _page(const [MusicCatalogSongHit(first)]);
    callback(cached, const Duration(minutes: 1));
    await tester.pump();
    expect(find.text(first.title), findsOneWidget);

    await tester.runAsync(() => db.setMusicHistoryRecordingPaused(true));
    await tester.pump();
    expect(find.text(first.title), findsNothing);
    await tester.runAsync(() => db.setMusicHistoryRecordingPaused(false));
    callback(cached, const Duration(minutes: 1));
    await tester.pump();
    expect(find.text(first.title), findsNothing);

    await search(tester, 'new query');
    expect(old.cancellation!.isCancelled, isTrue);
    expect(old.isCurrent!(), isFalse);
    old.onProgress(cached);
    catalog.pageRequests.first.response.complete(cached);
    catalog.pageRequests.last.response
        .complete(_page(const [MusicCatalogSongHit(second)]));
    await tester.pumpAndSettle();
    expect(find.text(first.title), findsNothing);
    expect(find.text(second.title), findsOneWidget);
  });

  testWidgets(
      'a close spelling keeps the original search and verifies actual songs',
      (tester) async {
    catalog.paginate = true;
    const song = MusicTrack(
        videoId: 'voguetrack1', title: 'VOGUE', artists: ['Don Toliver']);
    await show(tester, screen: const MusicScreen(embedded: true));
    await search(tester, 'vouge don tolivr');
    catalog.pageRequests.single.response.complete(_page(const []));
    await tester.pump();
    final suggestions = catalog.suggestionRequests.single;
    expect(suggestions.query, 'vouge don tolivr');
    suggestions.response
        .complete(['vogue don toliver live', 'vogue don toliver']);
    await tester.pump();
    final verify = catalog.verifiedPageRequests.single;
    expect(verify.query, 'vogue don toliver');
    expect(verify.page, 1);
    expect(find.text(song.title), findsNothing);
    verify.response.complete(_page(const [
      MusicCatalogSongHit(second),
      MusicCatalogSongHit(song),
      MusicCatalogSongHit(song),
    ]));
    await tester.pumpAndSettle();
    expect(find.text(song.title), findsOneWidget);
    expect(find.textContaining('Close matches for'), findsOneWidget);
    expect(find.text(second.title), findsNothing);
    expect(
        tester
            .widget<TextField>(find.byKey(const ValueKey('music-search')))
            .controller!
            .text,
        'vouge don tolivr');
    expect(find.widgetWithText(TextButton, 'Load more'), findsNothing);
    expect(catalog.pageRequests, hasLength(1));
    expect(player.calls, isEmpty);
  });

  testWidgets(
      'spelling results survive a Music only toggle and accept song by artist',
      (tester) async {
    catalog.paginate = true;
    const song = MusicTrack(
        videoId: 'voguetrack1', title: 'VOGUE', artists: ['Don Toliver']);
    await show(tester, screen: const MusicScreen(embedded: true));
    await search(tester, 'vouge by don tolivr');
    catalog.pageRequests.single.response.complete(_page(const []));
    await tester.pump();
    catalog.suggestionRequests.single.response
        .complete(['vogue by don toliver']);
    await tester.pump();
    catalog.verifiedPageRequests.single.response
        .complete(_page(const [MusicCatalogSongHit(song)]));
    await tester.pumpAndSettle();
    expect(find.text(song.title), findsOneWidget);
    await tester.tap(find.widgetWithText(FilterChip, 'Music only'));
    await tester.pump();
    expect(catalog.verifiedPageRequests.last.query, 'vouge by don tolivr');
    catalog.verifiedPageRequests.last.response.complete(_page(const []));
    await tester.pump();
    expect(catalog.suggestionRequests, hasLength(1));
    expect(catalog.verifiedPageRequests.map((request) => request.query), [
      'vogue by don toliver',
      'vouge by don tolivr',
      'vogue by don toliver'
    ]);
    catalog.verifiedPageRequests.last.response
        .complete(_page(const [MusicCatalogSongHit(song)]));
    await tester.pumpAndSettle();
    expect(find.text(song.title), findsOneWidget);
    expect(find.textContaining('Close matches for'), findsOneWidget);
  });

  testWidgets('an obsolete spelling lookup respects a server-wide Retry-After',
      (tester) async {
    catalog.paginate = true;
    await show(tester, screen: const MusicScreen(embedded: true));
    await search(tester, 'vouge');
    catalog.pageRequests.single.response.complete(_page(const []));
    await tester.pump();
    final old = catalog.suggestionRequests.single;
    await tester.enterText(find.byKey(const ValueKey('music-search')), 'first');
    await tester.pump();
    expect(old.isCurrent!(), isFalse);
    old.response.completeError(InvidiousServiceError('Busy',
        statusCode: 429, retryAfter: const Duration(seconds: 10)));
    await tester.pump(const Duration(milliseconds: 600));
    expect(catalog.suggestionRequests, hasLength(1));
    expect(catalog.verifiedPageRequests, isEmpty);
  });

  testWidgets(
      'an empty Music-only search reuses suggestions and cancels stale spelling results',
      (tester) async {
    catalog.paginate = true;
    const song = MusicTrack(
        videoId: 'voguetrack1', title: 'VOGUE', artists: ['Don Toliver']);
    await show(tester,
        screen: const MusicScreen(embedded: true, initialMusicOnly: true));
    final field = find.byKey(const ValueKey('music-search'));
    await tester.enterText(field, 'vouge');
    await tester.pump(const Duration(milliseconds: 500));
    catalog.suggestionRequests.single.response.complete(['vogue']);
    await tester.pump();
    await tester.testTextInput.receiveAction(TextInputAction.search);
    await tester.pump();
    catalog.verifiedPageRequests.single.response.complete(_page(const []));
    await tester.pump();
    expect(
        catalog.verifiedPageRequests.map((p) => p.query), ['vouge', 'vogue']);
    expect(catalog.suggestionRequests, hasLength(1));
    final old = catalog.verifiedPageRequests.last;
    final oldTransport = catalog.progressivePageRequests.last.cancellation;
    await search(tester, 'first song');
    expect(old.isCurrent!(), isFalse);
    expect(oldTransport!.isCancelled, isTrue);
    old.response.complete(_page(const [MusicCatalogSongHit(song)]));
    catalog.verifiedPageRequests.last.response
        .complete(_page(const [MusicCatalogSongHit(first)]));
    await tester.pumpAndSettle();
    expect(find.text(first.title), findsOneWidget);
    expect(find.text(song.title), findsNothing);
    expect(find.textContaining('Close matches for'), findsNothing);
  });

  testWidgets(
      'a typo surfaces close catalog songs after exact titles and keeps other results',
      (tester) async {
    catalog.paginate = true;
    await show(tester, screen: const MusicScreen(embedded: true));
    const song = MusicTrack(
        videoId: 'voguetrack1', title: 'VOGUE', artists: ['Don Toliver']);
    const exact =
        MusicTrack(videoId: 'voguetrack2', title: 'Vouge', artists: ['Artist']);
    await search(tester, 'vouge');
    catalog.pageRequests.single.response.complete(_page(const [
      MusicCatalogSongHit(second),
      MusicCatalogSongHit(song),
      MusicCatalogSongHit(exact)
    ]));
    await tester.pumpAndSettle();
    double y(String title) => tester.getTopLeft(find.text(title)).dy;
    expect(y(exact.title), lessThan(y(song.title)));
    expect(y(song.title), lessThan(y(second.title)));
    expect(catalog.suggestionRequests, isEmpty);
    expect(catalog.verifiedPageRequests, isEmpty);
    expect(player.calls, isEmpty);
  });

  testWidgets('no unrelated suggestions or repeat search for filtered results',
      (tester) async {
    catalog.paginate = true;
    await show(tester, screen: const MusicScreen(embedded: true));
    await search(tester, 'vouge');
    catalog.pageRequests.single.response.complete(_page(const []));
    await tester.pump();
    catalog.suggestionRequests.single.response.complete(
        ['vogue live', 'vogue magazine', 'https://example.org/vogue']);
    await tester.pumpAndSettle();
    expect(catalog.verifiedPageRequests, isEmpty);
    expect(find.textContaining('Close matches for'), findsNothing);
    await search(tester, 'second');
    catalog.pageRequests.last.response
        .complete(_page(const [], rawKeys: ['filtered']));
    await tester.pumpAndSettle();
    expect(catalog.suggestionRequests, hasLength(1));
    expect(catalog.verifiedPageRequests, isEmpty);
  });

  testWidgets(
      'an unresponsive spelling suggestion does not strand an empty search',
      (tester) async {
    catalog.paginate = true;
    await show(tester, screen: const MusicScreen(embedded: true));
    await search(tester, 'vouge');
    catalog.pageRequests.single.response.complete(_page(const []));
    await tester.pump();
    final suggestions = catalog.suggestionRequests.single;
    await tester.pump(const Duration(seconds: 5));
    await tester.pumpAndSettle();
    expect(suggestions.transport!.isCancelled, isTrue);
    expect(suggestions.isCurrent!(), isFalse);
    suggestions.response.complete(['vogue']);
    await tester.pumpAndSettle();
    expect(catalog.verifiedPageRequests, isEmpty);
    expect(find.byType(CircularProgressIndicator), findsNothing);
  });

  testWidgets(
      'Music only paginates empty results and can return to broad search',
      (tester) async {
    catalog.paginate = true;
    await show(tester, screen: const MusicScreen(embedded: true));
    final chip = find.widgetWithText(FilterChip, 'Music only');
    expect(tester.widget<FilterChip>(chip).selected, isFalse);
    expect(find.text('Invidious search'), findsOneWidget);
    await search(tester, 'filtered');
    final unfiltered = catalog.pageRequests.single;
    await tester.tap(chip);
    await tester.pump();
    expect(unfiltered.isCurrent!(), isFalse);
    unfiltered.response.complete(_page(const [MusicCatalogSongHit(first)]));

    final opening = catalog.verifiedPageRequests.single;
    expect(opening.query, 'filtered');
    expect(opening.page, 1);
    opening.response.complete(_page(const [], rawKeys: ['id-on-first-page']));
    await tester.pumpAndSettle();
    expect(find.text('First song'), findsNothing);
    expect(find.text('No matches categorized as Music on this page.'),
        findsOneWidget);
    final loadMore = find.widgetWithText(TextButton, 'Load more');
    await tester.ensureVisible(loadMore);
    await tester.tap(loadMore);
    await tester.pump();
    final secondPage = catalog.verifiedPageRequests.last;
    expect(secondPage.page, 2);
    secondPage.response.completeError(InvidiousServiceError('Too many requests',
        statusCode: 429, retryAfter: const Duration(seconds: 30)));
    await tester.pumpAndSettle();
    expect(find.textContaining('This instance is receiving too many requests'),
        findsOneWidget);
    expect(find.text('No matches categorized as Music on this page.'),
        findsNothing);
    final retry = find.widgetWithText(TextButton, 'Retry');
    await tester.ensureVisible(retry);
    expect(tester.widget<TextButton>(retry).onPressed, isNull);
    await tester.pump(const Duration(seconds: 30));
    expect(catalog.verifiedPageRequests, hasLength(2));
    await tester.tap(retry);
    await tester.pump();
    final retried = catalog.verifiedPageRequests.last;
    expect(retried.page, 2);
    retried.response.complete(_page(const [MusicCatalogSongHit(second)]));
    await tester.pumpAndSettle();
    expect(find.text('Second song'), findsOneWidget);

    await tester.tap(chip);
    await tester.pump();
    final broadAgain = catalog.pageRequests.last;
    expect(broadAgain.page, 1);
    broadAgain.response.complete(_page(const [MusicCatalogSongHit(first)]));
    await tester.pumpAndSettle();
    expect(find.text('First song'), findsOneWidget);
    expect(find.text('Second song'), findsNothing);
  });

  testWidgets('a song from the second search page plays alone', (tester) async {
    await tester.runAsync(() =>
        settings.setMusicSongTapQueueScope(MusicSongTapQueueScope.collection));
    catalog.paginate = true;
    await show(tester, screen: const MusicScreen(embedded: true));
    await search(tester, 'songs');
    catalog.pageRequests.single.response
        .complete(_page(const [MusicCatalogSongHit(first)]));
    await tester.pumpAndSettle();
    await tester.tap(find.widgetWithText(TextButton, 'Load more'));
    await tester.pump();
    expect(catalog.pageRequests.map((request) => request.page), [1, 2]);
    catalog.pageRequests.last.response
        .complete(_page(const [MusicCatalogSongHit(second)]));
    await tester.pumpAndSettle();

    expect(find.text(first.title), findsOneWidget);
    await tester.tap(find.text(second.title));
    await tester.pumpAndSettle();
    expect(player.calls.single.videos.single.videoId, second.videoId);
    expect(player.calls.single.startIndex, 0);
    expect(player.resultSongs, [second.videoId]);
  });

  testWidgets('Online pagination retries in place and ends on a repeated page',
      (tester) async {
    catalog.paginate = true;
    await show(tester, screen: const MusicScreen(embedded: true));
    await search(tester, 'pages');
    catalog.pageRequests.single.response
        .complete(_page(const [MusicCatalogSongHit(first)]));
    await tester.pumpAndSettle();
    final view = find.byKey(const ValueKey('music-search-online-viewport'));
    final scrollable =
        find.descendant(of: view, matching: find.byType(Scrollable));
    final before = tester.state<ScrollableState>(scrollable);
    final loadMore = find.widgetWithText(TextButton, 'Load more');
    final retry = find.widgetWithText(TextButton, 'Retry');
    final firstSong = find.text('First song');
    await tester.tap(loadMore);
    await tester.pump();
    expect(firstSong, findsOneWidget);
    expect(find.byType(CircularProgressIndicator), findsOneWidget);
    expect(catalog.pageRequests.last.page, 2);
    catalog.pageRequests.last.response.completeError(StateError('try again'));
    await tester.pumpAndSettle();
    expect(firstSong, findsOneWidget);
    expect(retry, findsOneWidget);
    expect(tester.state<ScrollableState>(scrollable), same(before));

    await tester.tap(retry);
    await tester.pump();
    expect(catalog.pageRequests.map((request) => request.page), [1, 2, 2]);
    catalog.pageRequests.last.response.complete(
        _page(const [MusicCatalogSongHit(first), MusicCatalogSongHit(second)]));
    await tester.pumpAndSettle();
    expect(firstSong, findsOneWidget);
    expect(find.text('Second song'), findsOneWidget);
    expect(tester.state<ScrollableState>(scrollable), same(before));
    expect(tester.getTopLeft(firstSong).dy,
        lessThan(tester.getTopLeft(find.text('Second song')).dy));

    await tester.tap(loadMore);
    await tester.pump();
    expect(catalog.pageRequests.last.page, 3);
    const unpainted = 'songs:unpainted01';
    catalog.pageRequests.last.response
        .complete(_page([], rawKeys: [unpainted]));
    await tester.pumpAndSettle();
    expect(loadMore, findsOneWidget);
    await tester.tap(loadMore);
    await tester.pump();
    expect(catalog.pageRequests.last.page, 4);
    catalog.pageRequests.last.response
        .complete(_page([], rawKeys: [unpainted]));
    await tester.pumpAndSettle();
    expect(loadMore, findsNothing);
    expect(find.text('Second song'), findsOneWidget);
    expect(
        catalog.pageRequests.every((request) =>
            request.query == 'pages' &&
            request.type == MusicCatalogSearchType.songs),
        isTrue);
  });

  testWidgets('changing Online type or query retires pending pagination',
      (tester) async {
    catalog.paginate = true;
    await show(tester, screen: const MusicScreen(embedded: true));
    await search(tester, 'old query');
    catalog.pageRequests.single.response
        .complete(_page(const [MusicCatalogSongHit(first)]));
    await tester.pumpAndSettle();
    final loadMore = find.widgetWithText(TextButton, 'Load more');
    await tester.tap(loadMore);
    await tester.pump();
    final outdatedSongAppend = catalog.pageRequests.last;

    await tester.tap(find.widgetWithText(ChoiceChip, 'Artists'));
    await tester.pump();
    expect(outdatedSongAppend.isCurrent!(), isFalse);
    expect(catalog.pageRequests.last.type, MusicCatalogSearchType.artists);
    expect(catalog.pageRequests.last.page, 1);
    catalog.pageRequests.last.response.complete(_page(const [
      MusicCatalogChannelHit(
          MusicArtist(id: 'UCold', name: 'Previous channel')),
    ]));
    outdatedSongAppend.response
        .complete(_page(const [MusicCatalogSongHit(second)]));
    await tester.pumpAndSettle();
    expect(find.text('Previous channel'), findsOneWidget);
    expect(find.text('Second song'), findsNothing);
    await tester.tap(loadMore);
    await tester.pump();
    final outdatedChannelAppend = catalog.pageRequests.last;
    expect(outdatedChannelAppend.page, 2);

    await tester.enterText(
        find.byKey(const ValueKey('music-search')), 'new query');
    await tester.pump();
    expect(outdatedChannelAppend.isCurrent!(), isFalse);
    await search(tester, 'new query');
    expect(outdatedChannelAppend.isCurrent!(), isFalse);
    expect(catalog.pageRequests.last.query, 'new query');
    expect(catalog.pageRequests.last.page, 1);
    catalog.pageRequests.last.response.complete(_page(const [
      MusicCatalogChannelHit(MusicArtist(id: 'UCfresh', name: 'Fresh channel')),
    ]));
    outdatedChannelAppend.response.complete(_page(const [
      MusicCatalogChannelHit(MusicArtist(id: 'UCstale', name: 'Stale channel')),
    ]));
    await tester.pumpAndSettle();
    expect(find.text('Previous channel'), findsNothing);
    expect(find.text('Stale channel'), findsNothing);
    expect(find.text('Fresh channel'), findsOneWidget);
    expect(loadMore, findsOneWidget);
  });

  for (final change in ['country', 'proxy']) {
    testWidgets('Online Search clears retired rows on a $change change',
        (tester) async {
      catalog.paginate = true;
      await show(tester, screen: const MusicScreen(embedded: true));
      const query = 'retained query';
      await search(tester, query);
      catalog.pageRequests.single.response
          .complete(_page(const [MusicCatalogSongHit(first)]));
      await tester.pumpAndSettle();
      expect(find.text(first.title), findsOneWidget);
      await tester.tap(find.widgetWithText(TextButton, 'Load more'));
      await tester.pump();
      final oldPage = catalog.pageRequests.last;
      expect(oldPage.page, 2);

      if (change == 'country') {
        await tester.runAsync(() => settings.selectCountry('Germany'));
      } else {
        final proxy = NetworkProxy.instance;
        final previous = proxy.config;
        const channel = MethodChannel('videre/proxy');
        final messenger =
            TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
        messenger.setMockMethodCallHandler(channel, (_) async => null);
        addTearDown(() async {
          try {
            await proxy.apply(previous);
          } finally {
            messenger.setMockMethodCallHandler(channel, null);
          }
        });
        await tester.runAsync(
            () => proxy.apply(SocksProxyConfig(enabled: true, port: 15432)));
      }
      await tester.pump();
      expect(oldPage.isCurrent!(), isFalse);
      oldPage.response.complete(_page(const [MusicCatalogSongHit(second)]));
      await tester.pumpAndSettle();
      expect(find.text(first.title), findsNothing);
      expect(find.text(second.title), findsNothing);
      expect(find.widgetWithText(TextButton, 'Load more'), findsNothing);
      final field = find.byKey(const ValueKey('music-search'));
      expect(tester.widget<TextField>(field).controller!.text, query);
      expect(catalog.pageRequests, hasLength(2));

      await search(tester, query);
      expect(catalog.pageRequests.map((request) => request.page), [1, 2, 1]);
      catalog.pageRequests.last.response
          .complete(_page(const [MusicCatalogSongHit(second)]));
      await tester.pumpAndSettle();
      expect(find.text(second.title), findsOneWidget);
    });
  }

  testWidgets('Online Search retires a pending first page on country change',
      (tester) async {
    catalog.paginate = true;
    await show(tester, screen: const MusicScreen(embedded: true));
    await search(tester, 'in flight');
    final pending = catalog.pageRequests.single;
    final preview = catalog.progressivePageRequests.single;
    preview.onProgress(_page(const [MusicCatalogSongHit(first)]));
    await tester.pump();
    expect(find.text(first.title), findsOneWidget);
    await tester.runAsync(() => settings.selectCountry('Germany'));
    await tester.pump();
    expect(find.text(first.title), findsNothing);
    expect(find.byType(CircularProgressIndicator), findsNothing);
    expect(pending.isCurrent!(), isFalse);
    expect(preview.cancellation!.isCancelled, isTrue);
    preview.onProgress(_page(const [MusicCatalogSongHit(second)]));
    pending.response.completeError(StateError('retired source'));
    await tester.pumpAndSettle();
    expect(find.text(second.title), findsNothing);
    expect(find.text('Retry'), findsNothing);
    expect(catalog.pageRequests, hasLength(1));
  });

  testWidgets('Online Search retains its first page across Music sections',
      (tester) async {
    catalog.paginate = true;
    final key = GlobalKey<MusicScreenState>();
    final active = ValueNotifier(true);
    addTearDown(active.dispose);
    await show(tester,
        screen: ValueListenableBuilder<bool>(
            valueListenable: active,
            child: MusicScreen(key: key, embedded: true),
            builder: (_, visible, child) => Offstage(
                offstage: !visible,
                child: TickerMode(enabled: visible, child: child!))));
    await search(tester, 'pending');
    key.currentState!.leaveSearch();
    active.value = false;
    await tester.pump();
    catalog.pageRequests.single.response
        .complete(_page(const [MusicCatalogSongHit(first)]));
    await tester.pump();
    active.value = true;
    await tester.pumpAndSettle();
    expect(find.text(first.title), findsOneWidget);
    expect(catalog.pageRequests, hasLength(1));

    await tester.tap(find.widgetWithText(TextButton, 'Load more'));
    await tester.pump();
    final append = catalog.pageRequests.last;
    expect(append.page, 2);
    key.currentState!.leaveSearch();
    active.value = false;
    await tester.pump();
    expect(append.isCurrent!(), isFalse);
    append.response.complete(_page(const [MusicCatalogSongHit(second)]));
    active.value = true;
    await tester.pumpAndSettle();
    expect(find.text(first.title), findsOneWidget);
    expect(find.text(second.title), findsNothing);
    expect(catalog.pageRequests, hasLength(2));
  });

  testWidgets('Online Search stops automatic album paging when leaving',
      (tester) async {
    catalog.paginate = true;
    final key = GlobalKey<MusicScreenState>();
    await show(tester, screen: MusicScreen(key: key, embedded: true));
    await tester.tap(find.widgetWithText(ChoiceChip, 'Albums'));
    await search(tester, 'album');
    final opening = catalog.pageRequests.single;
    // The section changed before the pager rebuilt its inherited TickerMode.
    key.currentState!.leaveSearch();
    opening.response.complete(_page([], rawKeys: ['playlists:unrelated']));
    await tester.pump();
    expect(catalog.pageRequests, hasLength(1));
    expect(find.widgetWithText(TextButton, 'Load more'), findsOneWidget);
  });

  testWidgets('near-end search bounds filtered pages and retains the queue',
      (tester) async {
    catalog.paginate = true;
    await show(tester, screen: const MusicScreen(embedded: true));
    await search(tester, 'recordings');
    final songs = [
      for (var i = 0; i < 18; i++)
        MusicCatalogSongHit(MusicTrack(
            videoId: 'recording${i.toString().padLeft(2, '0')}',
            title: 'Recording $i')),
    ];
    catalog.pageRequests.single.response.complete(_page(songs));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Recording 0'));
    await tester.pumpAndSettle();
    final queued = [
      for (final video in player.calls.single.videos) video.videoId
    ];
    final viewport = find.byKey(const ValueKey('music-search-online-viewport'));
    final scrollable =
        find.descendant(of: viewport, matching: find.byType(Scrollable));
    await tester.drag(scrollable, const Offset(0, -2000));
    await tester.pump();
    await tester.pump();
    final position = tester.state<ScrollableState>(scrollable).position;
    final offset = position.pixels;
    expect(offset, greaterThan(0));
    for (var page = 2; page <= 4; page++) {
      final request = catalog.pageRequests.last;
      expect(request.page, page);
      request.response.complete(_page(const [], rawKeys: ['filtered-$page']));
      await tester.pump();
    }
    await tester.pumpAndSettle();
    expect(catalog.pageRequests, hasLength(4));
    final loadMore = find.widgetWithText(TextButton, 'Load more');
    await tester.ensureVisible(loadMore);
    await tester.tap(loadMore);
    await tester.pump();
    final next = catalog.pageRequests.last;
    expect(next.page, 5);
    final lastRow = find.byKey(ValueKey(songs.last.key));
    final retainedRow = tester.element(lastRow);
    next.response
        .complete(_page([songs.last, const MusicCatalogSongHit(second)]));
    await tester.pumpAndSettle();
    expect(find.text('Second song'), findsOneWidget);
    expect(find.text('Recording 17'), findsOneWidget);
    expect(tester.element(lastRow), same(retainedRow));
    expect(tester.state<ScrollableState>(scrollable).position, same(position));
    expect(position.pixels, closeTo(offset, 1));
    expect(player.calls.single.videos.map((video) => video.videoId), queued);
  });

  testWidgets('TV Music Search keeps results reachable above the keyboard',
      (tester) async {
    isTv = true;
    addTearDown(() => isTv = false);
    tester.view.devicePixelRatio = 1.5;
    tester.view.physicalSize = const Size(1440, 900);
    addTearDown(tester.view.reset);
    await show(tester, screen: const MusicScreen(embedded: true));
    await search(tester, 'tv recordings');
    catalog.responses.single.complete([first, second]);
    await tester.pumpAndSettle();

    final viewport = find.byKey(const ValueKey('music-search-online-viewport'));
    final fullHeight = tester.getSize(viewport).height;
    final field =
        tester.widget<TextField>(find.byKey(const ValueKey('music-search')));
    field.focusNode!.requestFocus();
    await tester.pump();
    // Leave eight fewer logical pixels than the controls occupy at full size.
    tester.view.viewInsets = FakeViewPadding(
        bottom: (fullHeight + 8) * tester.view.devicePixelRatio);
    await tester.pumpAndSettle();
    expect(tester.takeException(), isNull);
    expect(field.focusNode!.hasFocus, isTrue);
    expect(tester.getSize(viewport).height, greaterThanOrEqualTo(48));
    expect(find.text(first.title).hitTestable(), findsOneWidget);

    tester.view.resetViewInsets();
    await tester.pumpAndSettle();
    expect(tester.getSize(viewport).height, fullHeight);
    Focus.of(tester.element(find.text(first.title))).requestFocus();
    await tester.pump();
    await tester.sendKeyEvent(LogicalKeyboardKey.arrowDown);
    await tester.pumpAndSettle();
    expect(Focus.of(tester.element(find.text(second.title))).hasFocus, isTrue);
  });

  testWidgets('TV global search prefetches as focus moves toward the footer',
      (tester) async {
    isTv = true;
    addTearDown(() => isTv = false);
    tester.view.devicePixelRatio = 1;
    tester.view.physicalSize = const Size(1280, 720);
    addTearDown(tester.view.resetDevicePixelRatio);
    addTearDown(tester.view.resetPhysicalSize);
    catalog.paginate = true;
    await show(tester, screen: const MusicScreen(embedded: true));
    await search(tester, 'tv recordings');
    catalog.pageRequests.single.response.complete(_page(const [
      MusicCatalogSongHit(first),
      MusicCatalogSongHit(second),
    ]));
    await tester.pumpAndSettle();
    final firstRow = find.text(first.title);
    Focus.of(tester.element(firstRow)).requestFocus();
    await tester.pump();
    await tester.sendKeyEvent(LogicalKeyboardKey.arrowDown);
    await tester.pump();
    await tester.pump();
    expect(catalog.pageRequests.map((request) => request.page), [1, 2]);
    catalog.pageRequests.last.response.complete(_page(const []));
    await tester.pumpAndSettle();
    expect(find.text('Load more'), findsNothing);
    expect(player.calls, isEmpty);
    expect(find.text(second.title), findsOneWidget);
  });

  group('Playlists with songs in common', () {
    const heading = 'Playlists with songs in common';
    const related =
        MusicPlaylist(id: 'PLrelated', title: 'Related saved playlist');

    Future<MusicLibraryService> saveCandidate(WidgetTester tester) async {
      final library = MusicLibraryService.forProfile(db, db.profileId);
      await tester.runAsync(() => library.save(MusicLibraryEntry(
          kind: MusicLibraryKind.playlist,
          id: related.id,
          title: related.title)));
      return library;
    }

    testWidgets('opens from Online and restores the source on Back',
        (tester) async {
      tester.view.devicePixelRatio = 1;
      tester.view.physicalSize = const Size(800, 1100);
      addTearDown(tester.view.resetDevicePixelRatio);
      addTearDown(tester.view.resetPhysicalSize);
      final library = await saveCandidate(tester);
      catalog.playlistOverlap = Future.value(const [related]);
      await show(tester, screen: const MusicScreen(embedded: true));
      await tester.tap(find.widgetWithText(ChoiceChip, 'Playlists'));
      await search(tester, 'music playlists');
      await tester.pumpAndSettle();
      await tester.tap(find.text('Public playlist'));
      await tester.pumpAndSettle();

      expect(catalog.playlistOverlapRequests.single.playlistId, 'PLpublic');
      expect(catalog.playlistOverlapRequests.single.savedIds, [related.id]);
      expect(find.text(heading), findsOneWidget);
      final card = find.text(related.title);
      await tester.ensureVisible(card);
      catalog.collection = MusicCollection(
          id: related.id,
          title: 'Opened saved playlist',
          tracks: const [first]);
      await tester.tap(card);
      await tester.pumpAndSettle();
      expect(find.text('Opened saved playlist'), findsOneWidget);
      expect(catalog.playlistRequests, ['PLpublic', related.id]);
      expect(catalog.publicPlaylistRequests, ['PLpublic', related.id]);

      await tester.tap(find.byKey(const ValueKey('music-browser-up')));
      await tester.pumpAndSettle();
      expect(find.text('Public playlist'), findsOneWidget);
      expect(find.text(heading), findsOneWidget);

      await tester.runAsync(
          () => library.remove(MusicLibraryKind.playlist, related.id));
      await tester.pumpAndSettle();
      expect(find.text(heading), findsNothing);
      expect(card, findsNothing);
      expect(find.text('Public playlist'), findsOneWidget);
    });

    testWidgets('removing a bookmark invalidates a pending overlap result',
        (tester) async {
      final library = await saveCandidate(tester);
      final pending = Completer<List<MusicPlaylist>>();
      catalog.playlistOverlap = pending.future;
      await show(tester, screen: const MusicScreen(playlistId: 'PLpublic'));
      await tester.pump();
      final lookup = catalog.playlistOverlapRequests.single;
      expect(lookup.savedIds, [related.id]);
      expect(lookup.isCurrent(), isTrue);
      lookup.onProgress!(const [related]);
      await tester.pump();
      expect(find.text(related.title), findsOneWidget);

      await tester.runAsync(
          () => library.remove(MusicLibraryKind.playlist, related.id));
      await tester.pump();
      expect(lookup.isCurrent(), isFalse);
      lookup.onProgress!(const [related]);
      pending.complete(const [related]);
      await tester.pumpAndSettle();
      expect(find.text(heading), findsNothing);
      expect(find.text(related.title), findsNothing);
    });

    for (final collection in const [
      MusicCollection(id: 'PLempty', title: 'Empty public playlist'),
      MusicCollection(
          id: 'IVPprivate', title: 'Private playlist', tracks: [first]),
    ]) {
      testWidgets('skips overlap lookup on ${collection.title}',
          (tester) async {
        await saveCandidate(tester);
        catalog.collection = collection;
        await show(tester, screen: MusicScreen(playlistId: collection.id));
        await tester.pumpAndSettle();
        expect(find.text(collection.title), findsOneWidget);
        expect(catalog.playlistOverlapRequests, isEmpty);
        expect(find.text(heading), findsNothing);
      });
    }
  });

  testWidgets('Online collection Back restores the pending page action',
      (tester) async {
    catalog.paginate = true;
    await show(tester, screen: const MusicScreen(embedded: true));
    await tester.tap(find.widgetWithText(ChoiceChip, 'Playlists'));
    await search(tester, 'playlists');
    catalog.pageRequests.single.response.complete(_page(const [
      MusicCatalogPlaylistHit(
          MusicPlaylist(id: 'PLpublic', title: 'Search collection')),
    ]));
    await tester.pumpAndSettle();
    final loadMore = find.widgetWithText(TextButton, 'Load more');
    await tester.tap(loadMore);
    await tester.pump();
    final abandoned = catalog.pageRequests.last;
    await tester.tap(find.text('Search collection'));
    await tester.pumpAndSettle();
    expect(abandoned.isCurrent!(), isFalse);
    expect(find.text('Public playlist'), findsOneWidget);

    await tester.tap(find.byKey(const ValueKey('music-browser-up')));
    await tester.pumpAndSettle();
    expect(find.text('Search collection'), findsOneWidget);
    await tester.tap(loadMore);
    await tester.pump();
    expect(catalog.pageRequests.map((request) => request.page), [1, 2, 2]);
    abandoned.response.complete(_page(const [
      MusicCatalogPlaylistHit(
          MusicPlaylist(id: 'PLabandoned', title: 'Abandoned result')),
    ]));
    catalog.pageRequests.last.response.complete(_page(const []));
    await tester.pumpAndSettle();
    expect(find.text('Abandoned result'), findsNothing);
    expect(loadMore, findsNothing);
    expect(find.text('Search collection'), findsOneWidget);
  });

  testWidgets('failed catalog search can retry and show an empty result',
      (tester) async {
    await show(tester);
    await search(tester, 'missing');
    catalog.responses.single.completeError(StateError('offline'));
    await tester.pumpAndSettle();
    expect(
        find.text('Could not load music. Check your connection and try again.'),
        findsOneWidget);
    expect(find.text('Browse offline music'), findsNothing);
    await tester.tap(find.text('Retry'));
    await tester.pump();
    expect(catalog.searches, ['missing', 'missing']);
    catalog.responses.last.complete([]);
    await tester.pumpAndSettle();
    expect(find.text('No results found.'), findsOneWidget);
  });

  testWidgets('offline search opens a verified download and Back keeps Search',
      (tester) async {
    const folder = 'content://com.android.externalstorage.documents/tree/'
        'primary%3AMusic';
    const download = DownloadedVideo(
      videoId: 'downloaded1',
      title: 'Verified download',
      musicMetadata:
          MusicMetadata(title: 'Verified download', artist: 'Offline artist'),
      storageUri: '$folder/document/primary%3AMusic%2Fdownloaded1.m4a',
      folderUri: folder,
      lengthSeconds: 180,
      quality: 'audio',
      audioOnly: true,
      downloadComplete: true,
    );
    final manager = _Downloads(DownloadManagerState(videos: [
      download,
      download.copyWith(
        videoId: 'unreadable1',
        title: 'Unreadable download',
        musicMetadata:
            const MusicMetadata(title: 'Unreadable download', artist: ''),
      ),
      download.copyWith(
        videoId: 'unfinished1',
        title: 'Unfinished download',
        musicMetadata:
            const MusicMetadata(title: 'Unfinished download', artist: ''),
        downloadComplete: false,
      ),
      download.copyWith(
        videoId: 'elsewhere1',
        profileId: 'another-profile',
        title: 'Other profile download',
        musicMetadata:
            const MusicMetadata(title: 'Other profile download', artist: ''),
      ),
    ]));
    addTearDown(manager.close);
    const storage = MethodChannel('videre/download_storage');
    final identity = 'a' * 64;
    var probes = 0;
    final messenger =
        TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
    messenger.setMockMethodCallHandler(storage, (call) async {
      if (call.method != 'probeMusicFiles') return null;
      expect(call.arguments['profileId'], db.profileId);
      probes++;
      return {
        download.videoId: {'identity': identity, 'byteLength': 1800},
      };
    });
    addTearDown(() => messenger.setMockMethodCallHandler(storage, null));

    await show(tester, downloads: manager);
    await search(tester, 'acoustic rehearsal');
    catalog.responses.single.completeError(const SocketException('offline'));
    await tester.pumpAndSettle();
    expect(find.text('Retry'), findsOneWidget);

    final recover = find.text('Browse offline music');
    expect(recover, findsOneWidget);
    await tester.tap(recover);
    await tester.pumpAndSettle();
    expect(find.text('Offline music'), findsOneWidget);
    expect(find.text('Verified download'), findsOneWidget);
    expect(find.text('Unreadable download'), findsNothing);
    expect(find.text('Unfinished download'), findsNothing);
    expect(find.text('Other profile download'), findsNothing);

    final tile = find.widgetWithText(ListTile, 'Verified download');
    expect(tester.widget<ListTile>(tile).onTap, isNotNull);
    final probesBeforeOpen = probes;
    await tester.tap(tile);
    await tester.pumpAndSettle();
    expect(probes, greaterThan(probesBeforeOpen));
    expect(player.offlineCalls, hasLength(1));
    final played = player.offlineCalls.single;
    expect(played.tracks, hasLength(1));
    final selected = played.tracks[played.startIndex];
    expect(selected.download, download);
    expect(selected.downloadFileProof, identity);
    expect(played.currentWhenCalled, isTrue);

    await tester.pageBack();
    await tester.pumpAndSettle();
    expect(find.text('acoustic rehearsal'), findsOneWidget);
    expect(find.text('Retry'), findsOneWidget);
    expect(recover, findsOneWidget);
    expect(catalog.searches, ['acoustic rehearsal']);
  });

  testWidgets('offline pagination recovery keeps Search category and scroll',
      (tester) async {
    catalog.paginate = true;
    final manager = _Downloads(const DownloadManagerState());
    addTearDown(manager.close);
    await show(tester,
        screen: const MusicScreen(embedded: true), downloads: manager);
    final playlists = find.widgetWithText(ChoiceChip, 'Playlists');
    await tester.tap(playlists);
    await search(tester, 'concerts');
    catalog.pageRequests.single.response.complete(_page([
      for (var index = 0; index < 18; index++)
        MusicCatalogPlaylistHit(
            MusicPlaylist(id: 'PLconcert$index', title: 'Concert $index')),
    ]));
    await tester.pumpAndSettle();
    final viewport = find.byKey(const ValueKey('music-search-online-viewport'));
    final scrollable =
        find.descendant(of: viewport, matching: find.byType(Scrollable));
    await tester.drag(scrollable, const Offset(0, -2000));
    await tester.pump();
    await tester.pump();
    expect(catalog.pageRequests.map((request) => request.page), [1, 2]);
    catalog.pageRequests.last.response
        .completeError(const SocketException('offline'));
    await tester.pumpAndSettle();

    final recover = find.text('Browse offline music');
    expect(find.text('Retry'), findsOneWidget);
    await tester.ensureVisible(recover);
    await tester.pumpAndSettle();
    final offset = tester.state<ScrollableState>(scrollable).position.pixels;
    expect(offset, greaterThan(0));
    await tester.tap(recover);
    await tester.pumpAndSettle();
    expect(find.text('Offline music'), findsOneWidget);
    await tester.pageBack();
    await tester.pumpAndSettle();

    expect(find.text('concerts'), findsOneWidget);
    expect(tester.widget<ChoiceChip>(playlists).selected, isTrue);
    expect(tester.state<ScrollableState>(scrollable).position.pixels,
        closeTo(offset, 1));
    expect(recover, findsOneWidget);
    expect(catalog.pageRequests.map((request) => request.page), [1, 2]);
  });

  testWidgets('search error clears before retry and stays clear after success',
      (tester) async {
    const errorMessage =
        'Could not load music. Check your connection and try again.';
    await show(tester);
    await search(tester, 'song');
    catalog.responses.single
        .completeError(const MusicCatalogException('Offline'));
    await tester.pumpAndSettle();
    expect(find.text(errorMessage), findsOneWidget);

    await tester.tap(find.text('Retry'));
    await tester.pump();
    expect(find.text(errorMessage), findsNothing);
    catalog.responses.last.completeError(StateError('offline'));
    await tester.pumpAndSettle();
    expect(
        find.text('Could not load music. Check your connection and try again.'),
        findsOneWidget);

    await tester.tap(find.text('Retry'));
    await tester.pump();
    catalog.responses.last.complete([first]);
    await tester.pumpAndSettle();
    expect(find.text('First song'), findsOneWidget);
  });

  testWidgets('profile changes clear a catalog error', (tester) async {
    await show(tester);
    await search(tester, 'song');
    catalog.responses.single
        .completeError(const MusicCatalogException('Offline'));
    await tester.pumpAndSettle();
    expect(find.textContaining('Check your connection and try again'),
        findsOneWidget);
    app.setGlobalLoading(true);
    await tester.pumpAndSettle();
    expect(find.textContaining('Check your connection and try again'),
        findsNothing);
  });

  testWidgets(
      'playlist search preserves track order and starts an audio queue at zero',
      (tester) async {
    await show(tester);
    await tester.tap(find.text('Playlists'));
    await search(tester, 'public');
    await tester.pumpAndSettle();
    await tester.tap(find.text('Public playlist'));
    await tester.pumpAndSettle();
    await tester.scrollUntilVisible(find.text('Second song'), 150,
        scrollable: find
            .descendant(
                of: find.byType(ListView).last,
                matching: find.byType(Scrollable))
            .first);
    final firstPosition = tester.getTopLeft(find.text('First song'));
    final secondPosition = tester.getTopLeft(find.text('Second song'));
    expect(firstPosition.dy, lessThan(secondPosition.dy));
    await tester.scrollUntilVisible(
        find.byKey(const ValueKey('music-play-all')), -150,
        scrollable: find
            .descendant(
                of: find.byType(ListView).last,
                matching: find.byType(Scrollable))
            .first);
    await tester.tap(find.byKey(const ValueKey('music-play-all')));
    await tester.pumpAndSettle();
    expect(player.calls, hasLength(1));
    final call = player.calls.single;
    expect(call.videos.map((video) => video.videoId),
        ['firstsong01', 'secondsong2']);
    expect(call.audio, isTrue);
    expect(call.startAt, Duration.zero);
    expect(call.videos.first.musicMetadata?.album, 'Album');
    expect(call.videos.first.musicMetadata?.artist, 'Artist');
  });

  testWidgets('song save uses the local library and keeps music metadata',
      (tester) async {
    await show(tester);
    await search(tester, 'first');
    catalog.responses.single.complete([first]);
    await tester.pumpAndSettle();
    await tester.tap(find.byTooltip('Music actions'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Save to playlist'));
    await tester.pumpAndSettle();
    await tester.runAsync(() async {
      await tester.tap(find.text('Watch Later'));
      await Future.doWhile(() async {
        await Future<void>.delayed(const Duration(milliseconds: 1));
        return !service.getLocalPlaylists().any((playlist) =>
            playlist.playlistId == localWatchLaterId &&
            playlist.videos.any((video) => video.videoId == first.videoId));
      }).timeout(const Duration(seconds: 5));
    });
    await tester.pumpAndSettle();
    final playlist = service
        .getLocalPlaylists()
        .singleWhere((p) => p.playlistId == localWatchLaterId);
    expect(playlist.videos.single.videoId, first.videoId);
    expect(playlist.videos.single.musicMetadata?.album, 'Album');
    expect(playlist.videos.single.musicMetadata?.artist, 'Artist');
  });

  testWidgets('profile switching cancels a pending deep-link autoplay',
      (tester) async {
    await show(tester, screen: const MusicScreen(videoId: 'firstsong01'));
    expect(find.byType(CircularProgressIndicator), findsOneWidget);
    final observer = catalog.songObserver!;
    expect(observer.isCurrent(), isTrue);
    app.setGlobalLoading(true);
    await tester.pump();
    expect(observer.isCurrent(), isFalse);
    observer.onRetry();
    catalog.song.complete(first);
    await tester.pumpAndSettle();
    expect(player.calls, isEmpty);
    expect(find.text('First song'), findsNothing);
    expect(find.text('Retrying video details…'), findsNothing);
  });

  for (final isAsync in [false, true]) {
    testWidgets(
        'song details load if optional SponsorBlock fails (async: $isAsync)',
        (tester) async {
      player.sponsorFailureIsAsync = isAsync;
      await show(tester, screen: MusicScreen(videoId: first.videoId));
      catalog.song.complete(first);
      await tester.pumpAndSettle();
      expect(player.calls.single.videos.single.videoId, first.videoId);
      expect(tester.takeException(), isNull);
    });
  }

  for (final (label, image, expectedCovers) in [
    ('catalog cover', 'https://lh3.googleusercontent.com/album-cover', 1),
    (
      'video thumbnail',
      'https://instance.example/vi/firstsong01/mqdefault.jpg',
      0
    ),
  ]) {
    testWidgets('a saved song link handles a cached $label', (tester) async {
      const selected = Server(url: 'https://instance.example', inUse: true);
      const channel = 'UC0123456789012345678901';
      const credits = [MusicArtistCredit(name: 'Saved artist', id: channel)];
      final audio = AdaptiveFormat(
          null,
          '128000',
          null,
          'https://instance.example/audio?itag=251',
          '251',
          'audio/webm; codecs="opus"',
          '12345',
          '1700000000000',
          'RECTANGULAR',
          'webm',
          'opus',
          null,
          null);
      await tester.runAsync(() async {
        await db.upsertServer(selected);
        final server = await db.getCurrentlySelectedServer();
        await app.initState();
        await MusicLibraryService.forProfile(db, db.profileId)
            .save(MusicLibraryEntry(
          kind: MusicLibraryKind.song,
          id: first.videoId,
          title: 'Bookmarked song',
          subtitle: 'Bookmarked artist',
          artistCredits: const [
            MusicArtistCredit(
                name: 'Bookmarked artist', id: 'UCabcdefghijklmnopqrstuv'),
          ],
          thumbnails: [ImageObject(null, image, 320, 320)],
        ));
        if (label == 'video thumbnail') {
          await db.upsertHistoryVideo(HistoryVideoCache(
              first.videoId, 'Saved song', 'Saved artist', '',
              musicMetadata: const MusicMetadata(
                  title: 'Saved song',
                  artist: 'Saved artist',
                  artistCredits: credits)));
        }
        final provenance = DownloadPlaybackProvenance.create(
            video: Video(videoId: first.videoId, adaptiveFormats: [audio]),
            server: server,
            audioOnly: true,
            container: DownloadContainer.webm,
            audio: audio,
            videoFormat: null,
            byteLength: 10000,
            sha256: 'a' * 64)!;
        await db.upsertDownload(DownloadedVideo(
            videoId: first.videoId,
            title: 'Saved song',
            author: 'Saved artist',
            accountId: server.accountId,
            storageUri: 'content://music/saved-song',
            lengthSeconds: 180,
            quality: 'audio',
            container: DownloadContainer.webm,
            audioOnly: true,
            downloadComplete: true,
            playbackProvenance: provenance,
            musicMetadata: const MusicMetadata(
                title: 'Saved song',
                artist: 'Saved artist',
                album: 'Saved album')));
      });
      player.sponsorFailureIsAsync = true;
      await show(tester,
          screen: MusicScreen(
              videoId: first.videoId,
              artistCredits: label == 'catalog cover' ? credits : const []));
      // The remote cover can keep its loading indicator animated in this test.
      // The song and its artwork metadata are published before image decoding.
      await tester.pump();
      expect(catalog.songObserver, isNull);
      final played = player.calls.single.videos.single;
      expect(played.downloadPlaybackOnly, isTrue);
      expect(played.musicMetadata?.artist, 'Saved artist');
      expect(played.musicMetadata!.artistCredits.single.id, channel);
      expect(played.musicMetadata?.album, 'Saved album');
      final covers = played.musicMetadata!.thumbnails;
      expect(covers, hasLength(expectedCovers));
      if (expectedCovers > 0) expect(covers.single.url, image);
      expect(find.text('Saved song'), findsOneWidget);
    });
  }

  testWidgets('admitting a routed song restores its caller before startup ends',
      (tester) async {
    final MusicCardOrigin cardOrigin = (
      surface: MusicCardSurface.quickPicks,
      collectionId: null,
      entryId: second.videoId,
    );
    final startup = Completer<void>();
    player.playbackStartup = startup;
    addTearDown(() {
      if (!startup.isCompleted) startup.complete();
    });
    await show(tester, screen: const MusicScreen(initialQuery: 'jazz music'));
    catalog.responses.single.complete([first, second]);
    await tester.pumpAndSettle();
    final origin = tester.state(find.byType(MusicScreen));
    final navigator = Navigator.of(origin.context);
    unawaited(navigator.push<void>(MaterialPageRoute(
        builder: (_) => MusicScreen(
            videoId: second.videoId,
            queue: [
              first.toVideo(),
              Video(videoId: second.videoId, title: 'Cached title'),
              first.toVideo()
            ],
            startIndex: 1,
            cardOrigin: cardOrigin))));
    await tester.pump();
    final songRoute = find.byWidgetPredicate(
        (widget) => widget is MusicScreen && widget.videoId == second.videoId,
        skipOffstage: false);
    Finder inSongRoute(Finder matching) =>
        find.descendant(of: songRoute, matching: matching, skipOffstage: false);
    expect(inSongRoute(find.text('Now playing', skipOffstage: false)),
        findsOneWidget);
    expect(
        inSongRoute(find.byType(TextField, skipOffstage: false)), findsNothing);
    await tester.pump(const Duration(milliseconds: 400));
    expect(find.byKey(const ValueKey('music-search')), findsNothing);
    expect(find.byKey(const ValueKey('music-search-filters')), findsNothing);
    catalog.song.complete(second);
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 400));

    final played = player.calls.single;
    expect(played.videos.single.videoId, second.videoId);
    expect(played.startIndex, 0);
    expect(played.videos.single.title, second.title);
    expect(player.cardOrigin, cardOrigin);
    expect(catalog.songRequests, [second.videoId]);
    expect(player.playbackStartup!.isCompleted, isFalse);
    expect(player.state.isMini, isFalse);
    expect(tester.state(find.byType(MusicScreen)), same(origin));
    expect(find.text('jazz music'), findsOneWidget);
    expect(find.text('First song'), findsOneWidget);
    expect(navigator.canPop(), isFalse);
    player.playbackStartup!.complete();
    await tester.pumpAndSettle();
    expect(catalog.searches, ['jazz music']);
  });

  testWidgets(
      'a routed replacement waits for its queue and selected occurrence',
      (tester) async {
    player.holdSelections = true;
    player.commitSelection([second.toVideo()], 0, mini: true);
    await show(tester, screen: const Scaffold(body: Text('Origin')));
    final navigator = Navigator.of(tester.element(find.text('Origin')));
    final queue = assignPlaybackQueueIds(
        [first.toVideo(), second.toVideo(), first.toVideo()]);
    unawaited(navigator.push<void>(MaterialPageRoute(
        builder: (_) =>
            MusicScreen(videoId: first.videoId, queue: queue, startIndex: 2))));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 400));
    catalog.song.complete(first);
    await tester.pump();
    expect(player.calls.single.startIndex, 0);
    expect(playbackQueueId(player.calls.single.videos.single),
        playbackQueueId(queue.last));
    expect(player.state.currentQueueId, second.videoId);
    expect(find.text('Origin'), findsNothing);

    // Both end rows have the same upload ID. Only a singleton containing
    // the tapped occurrence may dismiss this launcher.
    Future<void> commit(List<Video> videos, int index) async {
      await tester.runAsync(() async {
        player.commitSelection(videos, index);
        await Future<void>.delayed(Duration.zero);
      });
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 400));
    }

    await commit([queue.first], 0);
    expect(find.text('Origin'), findsNothing);
    await commit([queue.last, queue.first], 0);
    expect(find.text('Origin'), findsNothing);
    await commit([queue.last], 0);
    expect(find.text('Origin'), findsOneWidget);
    expect(navigator.canPop(), isFalse);
    expect(player.pendingSelections.single.isCompleted, isFalse);
    player.pendingSelections.single.complete();
    await tester.pumpAndSettle();
  });

  testWidgets('a failed routed replacement preserves playback and offers Retry',
      (tester) async {
    player.holdSelections = true;
    player.commitSelection([first.toVideo()], 0, mini: true);
    await show(tester, screen: const Scaffold(body: Text('Origin')));
    final navigator = Navigator.of(tester.element(find.text('Origin')));
    unawaited(navigator.push<void>(MaterialPageRoute(
        builder: (_) => MusicScreen(videoId: second.videoId))));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 400));
    final loadingRing = find.descendant(
        of: find.byType(MusicPlayerOpening),
        matching: find.byKey(const ValueKey('music-player-loading-ring')));
    expect(loadingRing, findsOneWidget);
    catalog.song.complete(second);
    await tester.pump();
    player.musicSelectionFailureRevision.value++;
    player.pendingSelections.single.complete();
    await tester.pumpAndSettle();
    expect(find.text('Retry'), findsOneWidget);
    expect(loadingRing, findsNothing);
    expect(find.text('Origin'), findsNothing);
    expect(player.state.currentlyPlaying?.videoId, first.videoId);
    expect(player.state.isPlaying, isTrue);
    expect(player.state.isMini, isTrue);
    await tester.tap(find.text('Retry'));
    await tester.pump();
    expect(loadingRing, findsOneWidget);
    expect(player.calls, hasLength(2));
    player.commitSelection(player.calls.last.videos, 0);
    player.pendingSelections.last.complete();
    await tester.pumpAndSettle();
    expect(find.text('Origin'), findsOneWidget);
  });

  testWidgets('a covered song launcher cannot take over a newer route',
      (tester) async {
    await show(tester, screen: const Scaffold(body: Text('Origin')));
    final navigator = Navigator.of(tester.element(find.text('Origin')));
    unawaited(navigator.push<void>(MaterialPageRoute(
        builder: (_) => MusicScreen(videoId: first.videoId))));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 400));
    final observer = catalog.songObserver!;
    unawaited(navigator.push<void>(MaterialPageRoute(
        builder: (_) => const Scaffold(body: Text('New page')))));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 400));
    expect(observer.isCurrent(), isFalse);
    catalog.song.complete(first);
    await tester.pumpAndSettle();
    expect(find.text('New page'), findsOneWidget);
    expect(player.calls, isEmpty);
    await tester.binding.handlePopRoute();
    await tester.pumpAndSettle();
    expect(find.text('Origin'), findsOneWidget);
    expect(navigator.canPop(), isFalse);
    expect(player.calls, isEmpty);
  });

  testWidgets(
      'leaving a covering page before song details arrive restores the source',
      (tester) async {
    await show(tester, screen: const Scaffold(body: Text('Origin')));
    final navigator = Navigator.of(tester.element(find.text('Origin')));
    unawaited(navigator.push<void>(MaterialPageRoute(
        builder: (_) => MusicScreen(videoId: first.videoId))));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 400));
    unawaited(navigator.push<void>(MaterialPageRoute(
        builder: (_) => const Scaffold(body: Text('New page')))));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 400));
    // The pending catalog lookup sends no retry or progress events while the
    // other page is open. Back should still return directly to the source.
    await tester.binding.handlePopRoute();
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 400));
    catalog.song.complete(first);
    await tester.pumpAndSettle();
    expect(player.calls, isEmpty);
    expect(find.text('Origin'), findsOneWidget);
    expect(navigator.canPop(), isFalse);
  });

  testWidgets('replaying a song after a rejected launch returns to its caller',
      (tester) async {
    await show(tester, screen: const Scaffold(body: Text('Origin')));
    final navigator = Navigator.of(tester.element(find.text('Origin')));
    unawaited(navigator.push<void>(MaterialPageRoute(
        builder: (_) => MusicScreen(videoId: first.videoId))));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 400));
    catalog.song.complete(first);
    await tester.pumpAndSettle();
    expect(player.calls, hasLength(1));
    expect(player.state.videos, isEmpty);
    expect(find.text('First song'), findsOneWidget);

    player.playbackStartup = Completer<void>()..complete();
    await tester.tap(find.text('Play'));
    await tester.pumpAndSettle();
    expect(player.calls, hasLength(2));
    expect(player.state.videos.single.videoId, first.videoId);
    expect(find.text('Origin'), findsOneWidget);
    expect(navigator.canPop(), isFalse);
  });

  test('a new TV Watch owner retires retained Music before opening its decoder',
      () async {
    isTv = true;
    addTearDown(() => isTv = false);
    player.retainedOwner = true;
    player.commitSelection([first.toVideo()], 0);
    final stopping = Completer<void>();
    final stopped = Completer<void>();
    Future<void> stopDecoder() {
      stopping.complete();
      return stopped.future;
    }

    player.addBeforeProfileSwitch(stopDecoder);
    final watch = PlayerCubit(
        PlayerState.init([const Video(videoId: 'watch000001')]), settings);
    try {
      await stopping.future.timeout(const Duration(seconds: 3));
      expect(watch.state.currentlyPlaying, isNull);
    } finally {
      final closing = watch.close();
      stopped.complete();
      player.removeBeforeProfileSwitch(stopDecoder);
      await closing;
    }
    expect(player.isClosed, isFalse);
  });

  testWidgets('one TV Back from a routed song returns to its original page',
      (tester) async {
    holdTvPlayerStartup(tester);
    await show(tester, screen: const MusicScreen(playlistId: 'PLpublic'));
    await tester.pumpAndSettle();
    final origin = tester.state(find.byType(MusicScreen));
    unawaited(Navigator.of(origin.context).push<void>(MaterialPageRoute(
        builder: (_) => MusicScreen(
            videoId: second.videoId,
            queue: [
              Video(videoId: first.videoId),
              second.toVideo(),
              first.toVideo()
            ],
            startIndex: 1))));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 400));
    expect(find.text('Now playing'), findsOneWidget);
    expect(find.byKey(const ValueKey('music-search')), findsNothing);
    catalog.song.complete(second);
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 400));
    final tvPlayer =
        tester.element(find.byType(Scaffold).last).read<PlayerCubit>();
    expect(tvPlayer, isNot(same(player)));
    expect(tvPlayer.state.videos.single.videoId, second.videoId);
    expect(tvPlayer.state.videos.single.musicMetadata?.title, second.title);
    expect(catalog.songRequests, [second.videoId]);

    await tester.binding.handlePopRoute();
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 400));
    await tester.pumpAndSettle();
    expect(tester.state(find.byType(MusicScreen)), same(origin));
    expect(find.text('Public playlist'), findsOneWidget);
    expect(catalog.playlistRequests, ['PLpublic']);
  });

  testWidgets('song links show retry feedback and clear it before playback',
      (tester) async {
    await show(tester,
        screen: const MusicScreen(
            videoId: 'firstsong01', startAt: Duration(seconds: 42)));
    catalog.songObserver!.onRetry();
    await tester.pump();
    expect(find.text('Retrying video details…'), findsOneWidget);
    expect(find.byKey(const ValueKey('music-search')), findsNothing);

    final route =
        BackendPlayback(const Server(url: 'https://instance.example'));
    final loaded = Video(
        videoId: first.videoId,
        formatStreams: [],
        adaptiveFormats: [],
        backendPlayback: route);
    catalog.song.complete(MusicTrack(
        videoId: first.videoId,
        title: first.title,
        artists: first.artists,
        playbackVideo: loaded));
    await tester.pumpAndSettle();
    expect(find.text('Retrying video details…'), findsNothing);
    expect(find.text('First song'), findsOneWidget);
    expect(player.calls.single.videos.single.videoId, first.videoId);
    expect(player.calls.single.videos.single.backendPlayback, same(route));
    expect(player.calls.single.videos.single.adaptiveFormats, isNotNull);
    expect(player.calls.single.videos.single.musicMetadata?.title, first.title);
    expect(player.calls.single.startAt, const Duration(seconds: 42));
  });

  Future<_SongLinkBackup> configureSongLinkBackup(WidgetTester tester) async {
    const primary =
        Server(id: 'primary', url: 'https://primary.example', inUse: true);
    const backup = Server(id: 'backup', url: 'https://backup.example');
    await tester.runAsync(() async {
      await db.upsertServer(primary);
      await db.upsertServer(backup);
      await PlaybackInstanceFallback.save(db, backup.accountId);
    });
    app.setServer(primary);
    final api = _SongLinkBackup(backup);
    service = api;
    return api;
  }

  testWidgets('an uncertain song link keeps a temporary failure on its source',
      (tester) async {
    final api = await configureSongLinkBackup(tester);
    await show(tester, screen: MusicScreen(videoId: first.videoId));
    catalog.song
        .completeError(InvidiousServiceError('Unavailable', statusCode: 503));
    await tester.pumpAndSettle();

    expect(catalog.songRequests, [first.videoId]);
    expect(api.requests, isEmpty);
    expect(player.calls, isEmpty);
    expect(find.text('Playback backup instance'), findsNothing);
    expect(find.text('Retry').hitTestable(), findsOneWidget);
  });

  testWidgets(
      'a known public Music result lets the player resolve the occurrence',
      (tester) async {
    final api = await configureSongLinkBackup(tester);
    final entry = first
        .toVideo()
        .copyWith(isListed: true, queueEntryId: 'first-occurrence');
    await show(tester,
        screen: MusicScreen(
            videoId: first.videoId,
            queue: [second.toVideo(), entry],
            startIndex: 1,
            queueTitle: 'Music shelf',
            startAt: const Duration(seconds: 42)));
    await tester.pumpAndSettle();

    expect(catalog.songRequests, isEmpty);
    expect(api.requests, isEmpty);
    final call = player.calls.single;
    expect(call.audio, isTrue);
    expect(call.startIndex, 0);
    expect(call.startAt, const Duration(seconds: 42));
    expect(call.queueTitle, 'Music shelf');
    final selected = call.videos.single;
    expect(playbackQueueId(selected), 'first-occurrence');
    expect(selected.canRoutePublicly, isTrue);
    expect(selected.musicMetadata, entry.musicMetadata);
  });

  testWidgets('a public shelf route shows recovery for its own failed tap',
      (tester) async {
    final api = await configureSongLinkBackup(tester);
    final entry = first.toVideo().copyWith(isListed: true);
    await show(tester,
        screen:
            MusicScreen(videoId: first.videoId, queue: [entry], startIndex: 0));
    await tester.pumpAndSettle();
    expect(catalog.songRequests, isEmpty);
    expect(player.calls.single.videos.single.videoId, first.videoId);
    final occurrence = player.musicSelectionFeedback.value!.occurrence;
    final failed = MusicSelectionStatus(occurrence,
        failed: true,
        failure: RecordingPlaybackFailure(
            error: InvidiousServiceError('Not Found',
                statusCode: 404, responseWasHtml: true),
            instance: app.state.server,
            stage: RecordingFailureStage.metadata),
        backup: api.target);
    player.musicSelectionFeedback.value = failed;
    await tester.pumpAndSettle();
    expect(api.requests, isEmpty);
    expect(player.backupActions, isEmpty);
    await tester.tap(find.text('Details'));
    await tester.pumpAndSettle();
    expect(find.textContaining('404'), findsOneWidget);
    await tester.tap(find.text('Close'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Try backup instance'));
    await tester.pumpAndSettle();
    expect(player.backupActions.single, same(failed));
  });

  testWidgets('a pasted song link shows its 404 without offering a backup',
      (tester) async {
    final api = await configureSongLinkBackup(tester);
    await show(tester, screen: MusicScreen(videoId: first.videoId));
    catalog.song.completeError(InvidiousServiceError('Not Found',
        statusCode: 404, responseWasHtml: true));
    await tester.pumpAndSettle();
    expect(player.calls, isEmpty);
    expect(api.requests, isEmpty);
    expect(find.text('Try backup instance'), findsNothing);
    expect(find.text('Retry').hitTestable(), findsOneWidget);
    await tester.tap(find.text('Details'));
    await tester.pumpAndSettle();
    expect(find.textContaining('404'), findsOneWidget);
  });

  testWidgets('a missing shelf upload retains its recording for the player',
      (tester) async {
    final api = await configureSongLinkBackup(tester);
    final entry = first.toVideo().copyWith(
        queueEntryId: 'first-repeat', lengthSeconds: 181, formatStreams: []);
    await show(tester,
        screen: MusicScreen(
            videoId: first.videoId,
            queue: [first.toVideo(), entry],
            startIndex: 1,
            startAt: const Duration(seconds: 42)));
    catalog.song.completeError(InvidiousServiceError('Video unavailable',
        statusCode: 404, errorCode: 'Video unavailable'));
    await tester.pumpAndSettle();
    expect(api.requests, isEmpty);
    expect(catalog.songRequests, [first.videoId]);
    final call = player.calls.single;
    expect(call.startIndex, 0);
    expect(call.startAt, const Duration(seconds: 42));
    final selected = call.videos.single;
    expect(playbackQueueId(selected), 'first-repeat');
    expect(selected.musicMetadata, entry.musicMetadata);
    expect(selected.lengthSeconds, 181);
    expect(selected.formatStreams, isNull);
  });

  for (final code in [401, 429]) {
    testWidgets('song link keeps HTTP $code on the selected account',
        (tester) async {
      final api = await configureSongLinkBackup(tester);
      await show(tester,
          screen: MusicScreen(
              videoId: first.videoId,
              queue: [first.toVideo().copyWith(lengthSeconds: 180)]));
      catalog.song.completeError(
          InvidiousServiceError('Request refused', statusCode: code));
      await tester.pumpAndSettle();
      expect(api.requests, isEmpty);
      expect(player.calls, isEmpty);
      expect(find.text('Playback backup instance'), findsNothing);
    });
  }

  testWidgets(
      'a new timestamp on the same Music link starts at the new position',
      (tester) async {
    await show(tester,
        screen: const MusicScreen(
            videoId: 'firstsong01', startAt: Duration(seconds: 42)));
    catalog.song.complete(first);
    await tester.pumpAndSettle();
    expect(player.calls.single.startAt, const Duration(seconds: 42));
    await show(tester,
        screen:
            const MusicScreen(videoId: 'firstsong01', startAt: Duration.zero));
    await tester.pumpAndSettle();
    expect(player.calls, hasLength(2));
    expect(player.calls.last.startAt, Duration.zero);
  });

  for (final tv in [false, true]) {
    testWidgets(
        'clearing a mounted song route cancels its request and retry feedback (TV: $tv)',
        (tester) async {
      isTv = tv;
      await show(tester, screen: const MusicScreen(videoId: 'firstsong01'));
      final state = tester.state(find.byType(MusicScreen));
      final observer = catalog.songObserver!;
      observer.onRetry();
      await tester.pump();
      expect(find.text('Retrying video details…'), findsOneWidget);

      await show(tester);
      expect(tester.state(find.byType(MusicScreen)), same(state));
      expect(observer.isCurrent(), isFalse);
      expect(find.text('Retrying video details…'), findsNothing);
      expect(find.byType(CircularProgressIndicator), findsNothing);

      observer.onRetry();
      catalog.song.complete(first);
      await tester.pumpAndSettle();
      expect(player.calls, isEmpty);
      expect(find.text('First song'), findsNothing);
      expect(find.text('Retrying video details…'), findsNothing);
      expect(tester.takeException(), isNull);
    });
  }

  testWidgets('song retry failure keeps a manual retry action', (tester) async {
    await show(tester, screen: const Scaffold(body: Text('Origin')));
    final navigator = Navigator.of(tester.element(find.text('Origin')));
    unawaited(navigator.push<void>(MaterialPageRoute(
        builder: (_) => MusicScreen(videoId: first.videoId))));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 400));
    catalog.songObserver!.onRetry();
    await tester.pump();
    expect(find.text('Retrying video details…'), findsOneWidget);

    catalog.song.completeError(const MusicCatalogException('Unavailable'));
    await tester.pumpAndSettle();
    expect(find.text('Retrying video details…'), findsNothing);
    final retry = find.ancestor(
        of: find.text('Retry'),
        matching: find.byWidgetPredicate((widget) => widget is FilledButton));
    expect(retry, findsOneWidget);
    expect(tester.widget<FilledButton>(retry).onPressed, isNotNull);
    expect(player.calls, isEmpty);
    catalog.song = Completer<MusicTrack>();
    player.playbackStartup = Completer<void>()..complete();
    await tester.tap(retry);
    await tester.pump();
    catalog.song.complete(first);
    await tester.pumpAndSettle();
    expect(player.calls.single.videos.single.videoId, first.videoId);
    expect(find.text('Origin'), findsOneWidget);
  });

  testWidgets('a playlist may contain the same song more than once',
      (tester) async {
    catalog.collection = const MusicCollection(
        id: 'PLplaylist', title: 'Playlist', tracks: [first, first]);
    await show(tester, screen: const MusicScreen(playlistId: 'PLplaylist'));
    await tester.pumpAndSettle();
    await tester.scrollUntilVisible(
        find.byKey(const ValueKey('music-song-1-firstsong01')), 150,
        scrollable: find
            .descendant(
                of: find.byType(ListView).last,
                matching: find.byType(Scrollable))
            .first);
    expect(find.text('First song'), findsNWidgets(2));
    expect(tester.takeException(), isNull);
  });

  testWidgets(
      'typing a search draft keeps the visible public playlist playable',
      (tester) async {
    catalog.collection = const MusicCollection(
        id: 'PLplaylist', title: 'Playlist', tracks: [first, second]);
    await show(tester, screen: const MusicScreen(playlistId: 'PLplaylist'));
    await tester.pumpAndSettle();
    final field = find.byKey(const ValueKey('music-search'));
    await tester.showKeyboard(field);
    await tester.pumpAndSettle();
    await tester.enterText(field, 'another title');
    await tester.pump();
    final row = find.byKey(const ValueKey('music-song-0-firstsong01'));
    expect(row.hitTestable(), findsOneWidget);
    await tester.tap(row);
    await tester.pumpAndSettle();
    expect(player.calls.single.videos.first.videoId, first.videoId);
  });

  testWidgets('public playlist Shuffle sends all occurrences to playback',
      (tester) async {
    catalog.collection = const MusicCollection(
        id: 'PLplaylist', title: 'Playlist', tracks: [first, second, first]);
    await show(tester, screen: const MusicScreen(playlistId: 'PLplaylist'));
    final actions = find.byKey(const ValueKey('music-whole-playlist-actions'));
    await tester.ensureVisible(actions);
    await tester.tap(actions);
    await tester.pumpAndSettle();
    await tester.tap(find.text('Shuffle'));
    await tester.pumpAndSettle();

    expect(player.shuffledPlaylist, isTrue);
    expect(player.calls.single.queueTitle, 'Playlist');
    expect(player.calls.single.videos.map((entry) => entry.videoId),
        [first.videoId, second.videoId, first.videoId]);
  });

  testWidgets('a published chart opens while its Store supplement is pending',
      (tester) async {
    final apple = _HeldStoreChart();
    const primary = Server(id: 'music', url: 'https://music.example');
    await tester.runAsync(() async {
      await db.useServer(primary);
      await const MusicChartPreferences(
              provider: MusicChartProvider.appleMusic,
              markets: {MusicChartProvider.appleMusic: 'CA'},
              genres: {MusicChartProvider.appleMusic: 'pop'})
          .save(db.forProfile(db.profileId));
    });
    app.setServer(primary);
    await show(tester,
        screen: Scaffold(
            body: MusicHomePage(
                onSearch: () {},
                onLibrary: () {},
                chartProviders: MusicChartProviders(providers: [apple]))));
    final charts = find.byKey(const ValueKey('music-home-filter-charts'));
    await tester.ensureVisible(charts);
    await tester.tap(charts);
    for (var i = 0; i < 10 && apple.requests.isEmpty; i++) {
      await tester.pump(const Duration(milliseconds: 50));
    }
    expect(apple.requests, hasLength(1));
    final open = find.byKey(const ValueKey('music-home-open-chart'));
    await tester.ensureVisible(open);
    await tester.tap(open);
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 400));
    expect(find.byType(MusicRankedChartPage), findsOneWidget);
    expect(find.text('Published single'), findsOneWidget);
    expect(apple.guards.single(), isTrue);
    apple.requests.single.complete(const [
      MusicChartEntry(
          title: 'Store single',
          artist: 'Artist',
          rank: 7,
          id: '101',
          genres: {'pop'})
    ]);
    await tester.pumpAndSettle();
    expect(find.byKey(const ValueKey('music-chart-store-section')),
        findsOneWidget);
    expect(find.text('Store single'), findsOneWidget);

    // Keep the previous successful Store rows while refreshing this chart
    // and if the optional feed subsequently fails.
    await tester.pageBack();
    await tester.pumpAndSettle();
    final refresh = find.byKey(const ValueKey('music-home-fresh-refresh'));
    Future<void> refreshStore(int expected) async {
      await tester.ensureVisible(refresh);
      await tester.tap(refresh);
      for (var i = 0; i < 10 && apple.requests.length < expected; i++) {
        await tester.pump(const Duration(milliseconds: 50));
      }
      expect(apple.requests, hasLength(expected));
    }

    await refreshStore(2);
    await tester.ensureVisible(open);
    await tester.tap(open);
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 400));
    expect(find.text('Store single'), findsOneWidget);
    apple.requests.last.completeError(
        const MusicChartUnavailable(MusicChartFailure.unavailable));
    await tester.pumpAndSettle();
    expect(find.text('Store single'), findsOneWidget);

    await tester.pageBack();
    await tester.pumpAndSettle();
    await refreshStore(3);
    final genres = find.byKey(const ValueKey('music-home-filter-genres'));
    await tester.ensureVisible(genres);
    await tester.tap(genres);
    await tester.pump();
    expect(apple.guards.last(), isFalse);
    apple.requests.last.complete(const [
      MusicChartEntry(
          title: 'Retired row',
          artist: 'Artist',
          id: '102',
          rank: 1,
          genres: {'pop'})
    ]);
    await tester.pump();
    expect(find.text('Retired row'), findsNothing);
    await tester.ensureVisible(charts);
    await tester.tap(charts);
    for (var i = 0; i < 10 && apple.requests.length < 4; i++) {
      await tester.pump(const Duration(milliseconds: 50));
    }
    expect(apple.requests, hasLength(4));
    await tester.ensureVisible(open);
    await tester.tap(open);
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 400));
    expect(find.text('Store single'), findsOneWidget);
    expect(find.text('Retired row'), findsNothing);
    apple.requests.last.complete(const []);
    await tester.pumpAndSettle();
    expect(find.text('Store single'), findsNothing);
    // Let the chart's recording lookups observe disposal and cancel.
    await tester.pumpWidget(const SizedBox.shrink());
    await tester.pump();
  });

  testWidgets('a full Top 100 opens with tracks visible on a phone',
      (tester) async {
    tester.view.devicePixelRatio = 1;
    tester.view.physicalSize = const Size(360, 720);
    addTearDown(tester.view.resetDevicePixelRatio);
    addTearDown(tester.view.resetPhysicalSize);
    final chartId = musicCharts.first.playlistId;
    final tracks = List.generate(
        100,
        (index) => MusicTrack(
              videoId: 'chartSong${index.toString().padLeft(2, '0')}',
              title: 'Ranked song ${index + 1}',
            ));
    catalog.collection = MusicCollection(
        id: chartId,
        title: 'Top 100 Songs Global',
        artists: const ['YouTube Music Global Charts'],
        description: 'Official weekly ranking.',
        tracks: tracks,
        videoCount: tracks.length);

    await show(tester,
        screen: MusicScreen(playlistId: chartId, publicPlaylist: true));
    await tester.pumpAndSettle();

    final playAll = find.byKey(const ValueKey('music-play-all'));
    final details = find.text('View details');
    expect(catalog.publicPlaylistRequests, [chartId]);
    expect(find.text('Ranked song 1').hitTestable(), findsOneWidget);
    expect(playAll.hitTestable(), findsOneWidget);
    expect(find.byType(PlaylistInformation), findsNothing);

    await tester.tap(details);
    await tester.pumpAndSettle();
    expect(find.byType(PlaylistInformation), findsOneWidget);
    await tester.tap(details);
    await tester.pumpAndSettle();
    await tester.tap(playAll);
    await tester.pumpAndSettle();
    expect(player.calls.single.videos.map((video) => video.videoId),
        tracks.map((track) => track.videoId));
  });

  testWidgets('offline catalog playlist queues displayed cached occurrences',
      (tester) async {
    tester.view.devicePixelRatio = 1;
    tester.view.physicalSize = const Size(900, 900);
    addTearDown(tester.view.resetDevicePixelRatio);
    addTearDown(tester.view.resetPhysicalSize);
    const uncached = MusicTrack(videoId: 'uncached001', title: 'Uncached song');
    catalog.collection = const MusicCollection(
        id: 'PLpublic',
        title: 'Public playlist',
        tracks: [second, first, uncached, first]);
    await tester.runAsync(() async {
      await db.upsertServer(const Server(
          url: 'https://instance.example', id: 'catalog', inUse: true));
      await app.initState();
      final reference = PlaylistReference(
          kind: PlaylistSourceKind.public,
          playlistId: 'PLpublic',
          profileId: db.profileId);
      await settings.updateMusicCollectionOrder(
          MusicCollectionSortMenu.playlistSettingName(reference),
          field: MusicCollectionSortField.title);
    });

    const channel = MethodChannel('videre/proxy');
    final messenger =
        TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
    final owner = cachedMusicOwner(app.state.server!);
    final firstRendition = 'a' * 64;
    final secondRendition = 'b' * 64;
    messenger.setMockMethodCallHandler(channel, (call) async {
      if (call.method != 'cachedMusicSongs') return null;
      return [
        for (final (track, rendition) in [
          (second, secondRendition),
          (first, firstRendition),
        ])
          {
            'videoId': track.videoId,
            'title': track.title,
            'artist': 'Artist',
            'lengthSeconds': 100,
            'rendition': rendition,
          },
      ];
    });
    addTearDown(() => messenger.setMockMethodCallHandler(channel, null));

    await show(tester, screen: const MusicScreen(playlistId: 'PLpublic'));
    await tester.pumpAndSettle();
    final toggle = find.byKey(const ValueKey('music-catalog-offline-toggle'));
    final playAll = find.byKey(const ValueKey('music-play-all'));
    final duplicate = find.byKey(const ValueKey('music-song-3-firstsong01'));
    expect(find.text(uncached.title), findsOneWidget);
    await tester.tap(toggle);
    await tester.pumpAndSettle();
    expect(find.text(uncached.title), findsNothing);
    expect(find.text(first.title), findsNWidgets(2));

    await tester.tap(playAll);
    await tester.pumpAndSettle();
    await tester.tap(duplicate);
    await tester.pumpAndSettle();
    expect(player.calls.map((call) => call.startIndex), [0, 1]);
    final canonical = assignPlaylistEntryIds(
        catalog.collection.tracks.map((track) => track.toVideo()));
    for (final call in player.calls) {
      expect(call.videos.map(playbackQueueId), [
        for (final index in [1, 3, 0]) playbackQueueId(canonical[index])
      ]);
      expect(
          call.videos.map((video) => CachedMusicPlayback.of(video)?.rendition),
          [firstRendition, firstRendition, secondRendition]);
      expect(call.videos.map((video) => CachedMusicPlayback.of(video)?.owner),
          everyElement(owner));
    }

    await tester.runAsync(() =>
        settings.setMusicCollectionDetailSongTapQueueScope(
            MusicSongTapQueueScope.songOnly));
    await tester.pumpAndSettle();
    await tester.tap(duplicate);
    await tester.pumpAndSettle();
    final single = player.calls.last;
    expect(single.songTap, isTrue);
    expect(single.collectionDetail, isTrue);
    expect(single.startIndex, 0);
    expect(
        playbackQueueId(single.videos.single), playbackQueueId(canonical[3]));

    await tester.tap(toggle);
    await tester.pumpAndSettle();
    expect(find.text(uncached.title), findsOneWidget);
  }, variant: TargetPlatformVariant.only(TargetPlatform.android));

  testWidgets('profile switching closes open save and create dialogs',
      (tester) async {
    await show(tester);
    await search(tester, 'first');
    catalog.responses.single.complete([first]);
    await tester.pumpAndSettle();
    await tester.tap(find.byTooltip('Music actions'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Save to playlist'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Create new playlist'));
    await tester.pumpAndSettle();
    expect(find.byType(Dialog), findsOneWidget);
    app.setGlobalLoading(true);
    await tester.pumpAndSettle();
    expect(find.byType(Dialog), findsNothing);
    expect(find.text('Select playlist'), findsNothing);
    expect(service.getLocalPlaylists().single.videos, isEmpty);
  });

  testWidgets('Music marks unlabeled queue entries and keeps catalog metadata',
      (tester) async {
    const unlabeled = Video(
        videoId: 'unlabeled01',
        title: 'Local playlist title',
        author: 'Uploader',
        queueEntryId: 'second occurrence');
    await show(tester, screen: Builder(builder: (context) {
      return TextButton(
          onPressed: () =>
              MusicScreen.playTracks(context, [first.toVideo(), unlabeled]),
          child: const Text('Play saved track'));
    }));
    await tester.tap(find.text('Play saved track'));
    await tester.pumpAndSettle();
    final songs = player.calls.single.videos;
    expect(songs.first.musicMetadata?.album, 'Album');
    expect(songs.last.musicMetadata?.title, unlabeled.title);
    expect(songs.last.musicMetadata?.artist, unlabeled.author);
    expect(songs.last.queueEntryId, unlabeled.queueEntryId);
    expect(player.calls.single.audio, isTrue);
    expect(player.calls.single.startAt, Duration.zero);
    expect(catalog.searches, isEmpty);
    expect(catalog.song.isCompleted, isFalse);
  });

  testWidgets('leaving a pending song link cannot start playback later',
      (tester) async {
    await show(tester, screen: const MusicScreen(videoId: 'firstsong01'));
    final observer = catalog.songObserver!;
    await tester.pumpWidget(const SizedBox());
    expect(observer.isCurrent(), isFalse);
    observer.onRetry();
    catalog.song.complete(first);
    await tester.pumpAndSettle();
    expect(player.calls, isEmpty);
    expect(tester.takeException(), isNull);
  });

  for (final detail in [
    (name: 'artist', screen: const MusicScreen(artistId: 'UCartist')),
    (name: 'playlist', screen: const MusicScreen(playlistId: 'PLpublic')),
  ]) {
    testWidgets('direct ${detail.name} returns to its caller on the first Back',
        (tester) async {
      await show(tester, screen: const Scaffold(body: Text('Origin')));
      final navigator = Navigator.of(tester.element(find.text('Origin')));
      for (final systemBack in [false, true]) {
        unawaited(navigator
            .push<void>(MaterialPageRoute(builder: (_) => detail.screen)));
        await tester.pumpAndSettle();
        expect(find.byType(MusicScreen), findsOneWidget);
        if (systemBack) {
          await tester.binding.handlePopRoute();
        } else {
          await tester.tap(find.byTooltip('Back'));
        }
        await tester.pumpAndSettle();
        expect(find.byType(MusicScreen), findsNothing);
        expect(find.text('Origin'), findsOneWidget);
      }
    });
  }

  testWidgets('direct playlist returns through channel history before leaving',
      (tester) async {
    await show(tester, screen: const Scaffold(body: Text('Origin')));
    final navigator = Navigator.of(tester.element(find.text('Origin')));
    unawaited(navigator.push<void>(MaterialPageRoute(
        builder: (_) => const MusicScreen(playlistId: 'PLpublic'))));
    await tester.pumpAndSettle();
    await tester.scrollUntilVisible(find.text('First song'), 150,
        scrollable: find
            .descendant(
                of: find.byType(ListView).last,
                matching: find.byType(Scrollable))
            .first);
    await tester.tap(find.widgetWithText(TextButton, 'Artist').first);
    await tester.pumpAndSettle();
    expect(find.text('Artist description'), findsOneWidget);
    await tester.binding.handlePopRoute();
    await tester.pumpAndSettle();
    expect(find.byKey(const ValueKey('music-play-all')), findsOneWidget);
    expect(find.byType(MusicScreen), findsOneWidget);
    await tester.binding.handlePopRoute();
    await tester.pumpAndSettle();
    expect(find.text('Origin'), findsOneWidget);
    expect(find.byType(MusicScreen), findsNothing);
  });

  testWidgets(
      'tablet artist panes scroll independently and restore the browse origin',
      (tester) async {
    tester.view.devicePixelRatio = 1;
    tester.view.physicalSize = const Size(1100, 760);
    addTearDown(tester.view.resetDevicePixelRatio);
    addTearDown(tester.view.resetPhysicalSize);
    final tracks = List.generate(
        40,
        (index) => MusicTrack(
            videoId: 'tablet${index.toString().padLeft(5, '0')}',
            title: 'Tablet song $index',
            artists: const ['Artist']));
    final releases = List.generate(
        24,
        (index) => MusicCollection(
            id: 'OLAK5uy_tablet_release_$index', title: 'Release $index'));
    catalog.pendingArtist = Completer<MusicArtistPage>()
      ..complete(MusicArtistPage(
          artist: artist, description: 'Tablet artist summary', songs: tracks));
    catalog.releasePages[null] = MusicArtistReleases(releases: releases);
    catalog.collection = const MusicCollection(
        id: 'OLAK5uy_tablet_release_12',
        title: 'Nested tablet release',
        tracks: [first, second]);
    player.commitSelection([first.toVideo(), second.toVideo()], 1, mini: true);
    final listening = player.state;

    await show(tester, screen: const Scaffold(body: Text('Browse origin')));
    final navigator = Navigator.of(tester.element(find.text('Browse origin')));
    unawaited(navigator.push<void>(
        MaterialPageRoute(builder: (_) => MusicScreen(artistId: artist.id))));
    await tester.pumpAndSettle();

    final details = find.byKey(const ValueKey('music-collection-details-pane'));
    final list = find.byKey(const ValueKey('music-collection-tracks-pane'));
    double position(Finder pane) => tester
        .state<ScrollableState>(
            find.descendant(of: pane, matching: find.byType(Scrollable)).first)
        .position
        .pixels;
    expect(tester.getRect(details).right, lessThan(tester.getRect(list).left));
    for (final (pane, label) in [
      (details, 'Collection details'),
      (list, 'Collection tracks'),
    ]) {
      final semantics = tester.getSemantics(pane).getSemanticsData();
      expect(semantics.label, label);
      expect(semantics.role, SemanticsRole.region);
    }
    expect(
        find.descendant(
            of: details, matching: find.text('Tablet artist summary')),
        findsOneWidget);
    expect(find.descendant(of: list, matching: find.text('Tablet song 0')),
        findsOneWidget);

    await tester.drag(list, const Offset(0, -480));
    await tester.pumpAndSettle();
    final trackOffset = position(list);
    expect(trackOffset, greaterThan(200));
    expect(position(details), 0);
    final release =
        find.byKey(const ValueKey('music-release-OLAK5uy_tablet_release_12'));
    await tester.ensureVisible(release);
    await tester.pumpAndSettle();
    final detailsOffset = position(details);
    expect(detailsOffset, greaterThan(200));
    expect(position(list), trackOffset);

    await tester.tap(release);
    await tester.pumpAndSettle();
    expect(
        find.descendant(
            of: details, matching: find.text('Nested tablet release')),
        findsOneWidget);
    expect(find.descendant(of: list, matching: find.text('First song')),
        findsOneWidget);
    final up = find.byKey(const ValueKey('music-browser-up'));
    await tester.tap(up);
    await tester.pumpAndSettle();
    expect(position(details), closeTo(detailsOffset, 1));
    expect(position(list), closeTo(trackOffset, 1));
    await tester.longPress(up);
    await tester.pumpAndSettle();
    expect(find.text('Browse origin'), findsOneWidget);
    expect(find.byType(MusicScreen), findsNothing);
    expect(catalog.artistRequests, [artist.id]);
    expect(catalog.playlistRequests, [releases[12].id]);
    expect(player.state, same(listening));
    expect(player.calls, isEmpty);
  });

  testWidgets('catalog panes fit large text and follow RTL reading order',
      (tester) async {
    tester.view.devicePixelRatio = 1;
    tester.view.physicalSize = const Size(960, 740);
    addTearDown(tester.view.resetDevicePixelRatio);
    addTearDown(tester.view.resetPhysicalSize);
    catalog.collection = MusicCollection(
      id: 'PLpublic',
      title: 'Public playlist',
      tracks: [
        first,
        for (var index = 0; index < 30; index++)
          MusicTrack(
              videoId: 'fit${index.toString().padLeft(8, '0')}',
              title: 'Catalog track $index'),
      ],
    );
    await show(tester, screen: Builder(builder: (context) {
      return MediaQuery(
        data: MediaQuery.of(context).copyWith(textScaler: TextScaler.linear(2)),
        child: const Directionality(
          textDirection: TextDirection.rtl,
          child: MusicScreen(playlistId: 'PLpublic'),
        ),
      );
    }));
    await tester.pumpAndSettle();
    final details = find.byKey(const ValueKey('music-collection-details-pane'));
    final tracks = find.byKey(const ValueKey('music-collection-tracks-pane'));
    final scroll =
        find.descendant(of: tracks, matching: find.byType(Scrollable)).first;
    final viewport = tester.state<ScrollableState>(scroll);
    final playAll = find.byKey(const ValueKey('music-play-all'));
    expect(tester.getRect(details).left,
        greaterThan(tester.getRect(tracks).right));
    expect(find.descendant(of: details, matching: playAll), findsOneWidget);
    expect(find.descendant(of: tracks, matching: find.text('First song')),
        findsOneWidget);
    expect(tester.takeException(), isNull);

    await tester.drag(tracks, const Offset(0, -260));
    await tester.pumpAndSettle();
    final offset = viewport.position.pixels;
    expect(offset, greaterThan(100));

    tester.view.physicalSize = const Size(570, 900);
    await tester.pumpAndSettle();
    expect(details, findsNothing);
    expect(tester.state<ScrollableState>(scroll), same(viewport));
    expect(viewport.position.pixels, closeTo(offset, 1));
    viewport.position.jumpTo(0);
    await tester.pumpAndSettle();
    expect(find.descendant(of: tracks, matching: playAll), findsOneWidget);
    expect(tester.takeException(), isNull);
    expect(catalog.playlistRequests, ['PLpublic']);
  });

  testWidgets(
      'holding catalog Up skips to retained Search and drops a late album',
      (tester) async {
    const query = 'retained artist query';
    const release = MusicCollection(
      id: 'OLAK5uy_browse_release',
      title: 'Artist release',
      tracks: [first, second],
    );
    catalog.releasePages[null] = const MusicArtistReleases(releases: [release]);
    catalog.collection = release;
    player.commitSelection([first.toVideo(), second.toVideo()], 1, mini: true);
    final listening = player.state;
    await show(tester, screen: const Scaffold(body: Text('Search origin')));
    final navigator = Navigator.of(tester.element(find.text('Search origin')));
    unawaited(navigator.push<void>(
        MaterialPageRoute(builder: (_) => const MusicScreen(embedded: true))));
    await tester.pumpAndSettle();
    final channels = find.widgetWithText(ChoiceChip, 'Artists');
    await tester.tap(channels);
    await search(tester, query);
    await tester.pumpAndSettle();
    expect(catalog.artistSearches, [query]);
    await tester.tap(find.text(artist.name));
    await tester.pumpAndSettle();
    expect(find.text('Artist description'), findsOneWidget);
    final entry =
        find.byKey(const ValueKey('music-release-OLAK5uy_browse_release'));
    await tester.ensureVisible(entry);
    await tester.tap(entry);
    await tester.pumpAndSettle();
    final up = find.byKey(const ValueKey('music-browser-up'));
    expect(find.byKey(const ValueKey('music-play-all')), findsOneWidget);
    final data = tester.getSemantics(up).getSemanticsData();
    expect(data.hasAction(SemanticsAction.tap), isTrue);
    expect(
        data.customSemanticsActionIds!
            .map((id) => CustomSemanticsAction.getAction(id)?.label),
        contains('Return to Music search results'));
    await tester.tap(up);
    await tester.pumpAndSettle();
    expect(find.text('Artist description'), findsOneWidget);
    expect(find.byKey(const ValueKey('music-play-all')), findsNothing);
    expect(find.text('Search origin'), findsNothing);

    final lateAlbum = catalog.pendingPlaylist = Completer<MusicCollection>();
    await tester.ensureVisible(entry);
    await tester.tap(entry);
    await tester.pump();
    expect(find.byType(CircularProgressIndicator), findsOneWidget);
    expect(up.hitTestable(), findsOneWidget);
    await tester.longPress(up);
    await tester.pumpAndSettle();
    final field =
        tester.widget<TextField>(find.byKey(const ValueKey('music-search')));
    expect(field.controller!.text, query);
    expect(field.focusNode!.hasFocus, isFalse);
    expect(tester.testTextInput.isVisible, isFalse);
    expect(tester.widget<ChoiceChip>(channels).selected, isTrue);
    expect(find.widgetWithText(ListTile, artist.name), findsOneWidget);
    expect(find.text('Artist description'), findsNothing);
    expect(find.text('Search origin'), findsNothing);
    expect(up, findsNothing);
    expect(catalog.artistSearches, [query]);
    expect(catalog.artistRequests, [artist.id]);
    expect(catalog.releaseRequests, [null]);
    expect(catalog.playlistRequests, [release.id, release.id]);
    expect(player.state, same(listening));

    lateAlbum.complete(const MusicCollection(
        id: 'OLAK5uy_browse_release', title: 'Discarded late album'));
    await tester.pumpAndSettle();
    expect(find.text('Discarded late album'), findsNothing);
    expect(find.widgetWithText(ListTile, artist.name), findsOneWidget);
    expect(find.byType(CircularProgressIndicator), findsNothing);
    await tester.binding.handlePopRoute();
    await tester.pumpAndSettle();
    expect(find.text('Search origin'), findsOneWidget);
    expect(player.state, same(listening));
    expect(player.calls, isEmpty);
  });

  testWidgets(
      'holding Up from directly opened details returns one route to playback',
      (tester) async {
    const release = MusicCollection(
        id: 'OLAK5uy_direct_release', title: 'Direct release', tracks: [first]);
    catalog.releasePages[null] = const MusicArtistReleases(releases: [release]);
    catalog.collection = release;
    player.commitSelection([first.toVideo(), second.toVideo()], 1);
    final listening = player.state;
    await show(tester, screen: const Scaffold(body: Text('Outside playback')));
    final navigator =
        Navigator.of(tester.element(find.text('Outside playback')));
    unawaited(navigator.push<void>(MaterialPageRoute(
      builder: (context) => Scaffold(
        body: TextButton(
          onPressed: () => unawaited(MusicScreen.openPlayingSource(
              context, const MusicScreen(artistId: 'UCartist'),
              television: false)),
          child: const Text('Open currently playing source'),
        ),
      ),
    )));
    await tester.pumpAndSettle();
    final origin = find.text('Open currently playing source');
    final releaseRow =
        find.byKey(const ValueKey('music-release-OLAK5uy_direct_release'));
    final up = find.byKey(const ValueKey('music-browser-up'));
    for (final useAccessibilityAction in [false, true]) {
      await tester.tap(origin);
      await tester.pumpAndSettle();
      expect(find.text('Artist description'), findsOneWidget);
      await tester.ensureVisible(releaseRow);
      await tester.tap(releaseRow);
      await tester.pumpAndSettle();
      expect(find.byKey(const ValueKey('music-play-all')), findsOneWidget);
      final node = tester.getSemantics(up);
      final data = node.getSemanticsData();
      expect(data.hasAction(SemanticsAction.tap), isTrue);
      final returnAction = data.customSemanticsActionIds!.singleWhere((id) =>
          CustomSemanticsAction.getAction(id)?.label ==
          'Return to previous screen');
      if (useAccessibilityAction) {
        node.owner!
            .performAction(node.id, SemanticsAction.customAction, returnAction);
      } else {
        await tester.longPress(up);
      }
      await tester.pumpAndSettle();
      expect(find.byType(MusicScreen), findsNothing);
      expect(origin, findsOneWidget);
      expect(find.text('Outside playback'), findsNothing);
      expect(navigator.canPop(), isTrue);
      expect(player.state, same(listening));
      expect(player.calls, isEmpty);
    }
    await tester.binding.handlePopRoute();
    await tester.pumpAndSettle();
    expect(find.text('Outside playback'), findsOneWidget);
  });

  testWidgets('searching from a direct detail keeps Back to search behavior',
      (tester) async {
    await show(tester, screen: const Scaffold(body: Text('Origin')));
    final navigator = Navigator.of(tester.element(find.text('Origin')));
    unawaited(navigator.push<void>(MaterialPageRoute(
        builder: (_) => const MusicScreen(playlistId: 'PLpublic'))));
    await tester.pumpAndSettle();
    await search(tester, 'song');
    catalog.responses.single.complete([first]);
    await tester.pumpAndSettle();
    await tester.tap(find.text('Artist'));
    await tester.pumpAndSettle();
    expect(find.text('Artist description'), findsOneWidget);
    await tester.binding.handlePopRoute();
    await tester.pumpAndSettle();
    expect(find.byType(MusicScreen), findsOneWidget);
    expect(find.text('First song'), findsOneWidget);
    expect(find.text('Artist description'), findsNothing);
    await tester.tap(find.text('Artist'));
    await tester.pumpAndSettle();
    await tester.runAsync(() => settings.selectCountry('Germany'));
    await tester.pumpAndSettle();
    expect(find.text('Artist description'), findsOneWidget);
    await tester.binding.handlePopRoute();
    await tester.pumpAndSettle();
    final field = find.byKey(const ValueKey('music-search'));
    expect(tester.widget<TextField>(field).controller!.text, 'song');
    expect(find.text('First song'), findsNothing);
    expect(catalog.searches, ['song']);
    await tester.binding.handlePopRoute();
    await tester.pumpAndSettle();
    expect(find.text('Origin'), findsOneWidget);
  });

  testWidgets('catalog artist link actions retain the page and track offset',
      (tester) async {
    const channel =
        MusicArtist(id: 'UC_kRDKYrUlrbtrSiyu5Tflg', name: 'Catalog artist');
    const server = Server(
        id: 'selected',
        url: 'https://selected.example:8443/invidious/?private=value#profile',
        inUse: true);
    final instanceLink =
        'https://selected.example:8443/invidious/channel/${channel.id}';
    final youtubeLink = 'https://www.youtube.com/channel/${channel.id}';
    tester.view.devicePixelRatio = 1;
    tester.view.physicalSize = const Size(430, 800);
    addTearDown(tester.view.resetDevicePixelRatio);
    addTearDown(tester.view.resetPhysicalSize);
    await tester.runAsync(() => db.upsertServer(server));
    app.setServer(server);
    catalog.artistResults = const [channel];
    catalog.pendingArtist = Completer<MusicArtistPage>()
      ..complete(MusicArtistPage(
          artist: channel,
          songs: List.generate(
              24,
              (index) => MusicTrack(
                  videoId: 'artistvid${index.toString().padLeft(2, '0')}',
                  title: 'Artist song $index',
                  artists: const ['Catalog artist']))));

    const shareChannel = MethodChannel('dev.fluttercommunity.plus/share');
    final messenger =
        TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
    final shared = <Object?>[];
    final copied = <Object?>[];
    messenger.setMockMethodCallHandler(shareChannel, (call) async {
      shared.add((call.arguments as Map)['text']);
      return '';
    });
    messenger.setMockMethodCallHandler(SystemChannels.platform, (call) async {
      if (call.method == 'Clipboard.setData') {
        copied.add((call.arguments as Map)['text']);
      }
      return null;
    });
    addTearDown(() {
      messenger.setMockMethodCallHandler(shareChannel, null);
      messenger.setMockMethodCallHandler(SystemChannels.platform, null);
    });

    await show(tester);
    await tester.tap(find.text('Artists'));
    await search(tester, 'catalog');
    await tester.pumpAndSettle();
    await tester.tap(find.text(channel.name));
    await tester.pumpAndSettle();
    expect(catalog.artistRequests, [channel.id]);

    final page = tester.state(find.byType(MusicScreen));
    final tracks = find.descendant(
        of: find.byKey(const ValueKey('music-collection-tracks-pane')),
        matching: find.byType(Scrollable));
    final position = tester.state<ScrollableState>(tracks.first).position;
    position.jumpTo(420);
    await tester.pumpAndSettle();

    final share = find.byTooltip('Share');
    for (final (choice, link) in [
      ('Share Invidious link', instanceLink),
      ('Share YouTube link', youtubeLink),
    ]) {
      await tester.tap(share);
      await tester.pumpAndSettle();
      expect(find.byType(Checkbox), findsNothing);
      await tester.tap(find.text(choice));
      await tester.pumpAndSettle();
      expect(shared.last, link);
      expect(find.byType(BottomSheet), findsNothing);
      expect(tester.state(find.byType(MusicScreen)), same(page));
      expect(
          tester.state<ScrollableState>(tracks.first).position, same(position));
      expect(position.pixels, 420);
    }
    expect(shared, [instanceLink, youtubeLink]);

    await tester.tap(find.byTooltip('Open externally'));
    await tester.pumpAndSettle();
    expect(find.text(instanceLink), findsOneWidget);
    await tester.tap(find.text('Copy to clipboard'));
    await tester.pumpAndSettle();
    expect(copied, [instanceLink]);

    const replacement = Server(url: 'https://other.example');
    await tester.runAsync(() async {
      await db.upsertServer(replacement);
      await db.useServer(replacement);
    });
    await tester.tap(find.text('Copy to clipboard'));
    await tester.pumpAndSettle();
    expect(copied, [instanceLink]);
    await tester.tap(find.text('OK'));
    await tester.pumpAndSettle();
    expect(position.pixels, 420);
    await tester.tap(share);
    await tester.pumpAndSettle();
    expect(find.byType(BottomSheet), findsNothing);
  });

  testWidgets('artist search opens uploads and returns to its search results',
      (tester) async {
    await show(tester);
    await tester.tap(find.text('Artists'));
    await search(tester, 'artist');
    await tester.pumpAndSettle();
    await tester.tap(find.text('Artist'));
    await tester.pumpAndSettle();
    expect(catalog.artistRequests, ['UCartist']);
    expect(find.text('Popular uploads'), findsOneWidget);
    expect(find.text('Albums'), findsNothing);
    expect(find.text('Singles and EPs'), findsNothing);
    await tester.tap(find.byKey(const ValueKey('music-play-artist-songs')));
    await tester.pumpAndSettle();
    expect(player.calls.single.videos.map((v) => v.videoId),
        [first.videoId, second.videoId]);
    await tester.ensureVisible(find.text('Second song'));
    await tester.tap(find.text('Second song'));
    await tester.pumpAndSettle();
    expect(player.calls.last.videos.map((v) => v.videoId),
        [first.videoId, second.videoId]);
    expect(player.calls.last.startIndex, 1);
    expect(player.calls.map((call) => call.queueTitle),
        [artist.name, artist.name]);
    await tester.binding.handlePopRoute();
    await tester.pumpAndSettle();
    expect(find.text('Artist description'), findsNothing);
    expect(find.text('Artist'), findsOneWidget);
  });

  testWidgets('a later search row supersedes an unfinished playback selection',
      (tester) async {
    player.holdSelections = true;
    await show(tester, screen: const MusicScreen(initialQuery: 'songs'));
    catalog.responses.single.complete([first, second]);
    await tester.pumpAndSettle();
    await tester.tap(find.text(first.title));
    await tester.pump();
    expect(player.calls.single.startIndex, 0);
    await tester.tap(find.text(second.title));
    await tester.pump();
    expect(player.calls.map((call) => call.videos.single.videoId),
        [first.videoId, second.videoId]);
    expect(player.pendingSelections.first.isCompleted, isFalse);
    player.commitSelection(
        player.calls.last.videos, player.calls.last.startIndex!);
    player.pendingSelections.last.complete();
    await tester.pump();
    player.pendingSelections.first
        .completeError(StateError('Obsolete selection'));
    await tester.pumpAndSettle();
    expect(find.byType(SnackBar), findsNothing);
    expect(tester.takeException(), isNull);
    expect(player.state.currentQueueId, second.videoId);
    expect(catalog.searches, ['songs']);
  });

  for (final filtered in [false, true]) {
    testWidgets(
        'a ${filtered ? 'filtered' : 'pending'} Top row retires the previous playback selection',
        (tester) async {
      player.retainedOwner = true;
      player.holdSelections = true;
      await show(tester,
          screen: Scaffold(
              body: Stack(children: [
            MusicRankedChartRows(
              entries: const [
                MusicChartEntry(
                    id: 'first',
                    title: 'First song',
                    artist: 'Artist',
                    rank: 1),
                MusicChartEntry(
                    id: 'next',
                    title: 'Unmatched song',
                    artist: 'Artist',
                    rank: 2),
              ],
              catalogRecordings: {
                'first': first.toVideo(),
                if (filtered) 'next': second.toVideo().copyWith(filtered: true)
              },
              database: db,
              profileId: db.profileId,
              chartId: 'chart',
              title: 'Top',
              isCurrent: () => true,
              scrollable: true,
            ),
            const Player(600),
          ])));
      await tester.tap(find.text('First song'));
      await tester.pump();
      final firstCurrent = player.playbackGuards.single!;
      await tester.tap(find.descendant(
          of: find.byType(MusicPlayerOpening),
          matching: find.byTooltip('Back')));
      await tester.pump();
      expect(firstCurrent(), isTrue);

      await tester.tap(find.text('Unmatched song'));
      await tester.pump();
      if (!filtered) {
        expect(
            catalog.verifiedPageRequests.single.response.isCompleted, isFalse);
        expect(firstCurrent(), isFalse);
        catalog.verifiedPageRequests.single.response
            .completeError(InvidiousServiceError('Denied', statusCode: 403));
      }
      await tester.pumpAndSettle();
      final row = find.byKey(const ValueKey('music-ranked-chart-2'));
      final panel = find.byKey(const ValueKey('music-chart-recovery-2'));
      expect(find.descendant(of: row, matching: find.text('Unmatched song')),
          findsOneWidget);
      expect(find.byType(AlertDialog), findsNothing);
      expect(panel, findsOneWidget);
      expect(tester.getRect(panel).top,
          greaterThanOrEqualTo(tester.getRect(row).bottom));
      expect(
          find.descendant(
              of: panel,
              matching: find.text(filtered
                  ? 'No matching recording'
                  : 'Music instance unavailable')),
          findsOneWidget);
      expect(
          find.descendant(
              of: panel, matching: find.text('Search Music catalog')),
          filtered ? findsOneWidget : findsNothing);
      expect(find.descendant(of: panel, matching: find.text('Instances')),
          filtered ? findsNothing : findsOneWidget);
      expect(player.musicSelectionFeedback.value, isNull);
      expect(player.state.currentQueueId, isNull);
      await tester
          .tap(find.descendant(of: panel, matching: find.text('Close')));
      await tester.pumpAndSettle();
      expect(panel, findsNothing);
      expect(firstCurrent(), isFalse);
      player.pendingSelections.single
          .completeError(StateError('Retired selection'));
      await tester.pumpAndSettle();
    });
  }

  testWidgets('pausing a Top row retires a different held playback selection',
      (tester) async {
    player.retainedOwner = true;
    player.holdSelections = true;
    player.playingChartRow = (
      surface: MusicCardSurface.chart,
      collectionId: 'chart',
      entryId: '1:current'
    );
    player.commitSelection([first.toVideo()], 0, mini: true);
    await show(tester,
        screen: Scaffold(
            body: MusicRankedChartRows(
          entries: const [
            MusicChartEntry(
                id: 'current',
                title: 'Playing song',
                artist: 'Artist',
                rank: 1),
            MusicChartEntry(
                id: 'held', title: 'Held song', artist: 'Artist', rank: 2),
          ],
          catalogRecordings: {
            'current': first.toVideo(),
            'held': second.toVideo()
          },
          database: db,
          profileId: db.profileId,
          chartId: 'chart',
          title: 'Top',
          isCurrent: () => true,
          scrollable: true,
        )));
    await tester.tap(find.text('Held song'));
    await tester.pump();
    final current = player.playbackGuards.single!;
    player.dismissMusicOpeningPlayer();
    expect(current(), isTrue);

    await tester.tap(find.text('Playing song'));
    await tester.pump();
    expect(player.state.mediaCommand?.type, MediaCommandType.pause);
    expect(current(), isFalse);
    player.pendingSelections.single
        .completeError(StateError('Retired selection'));
    await tester.pumpAndSettle();
    expect(player.resultSongs, [second.videoId]);
    expect(player.musicSelectionFeedback.value, isNull);
    expect(player.state.currentQueueId, first.videoId);
  });

  testWidgets('a pending Top lookup cannot show an error over a later song',
      (tester) async {
    player.retainedOwner = true;
    player.holdSelections = true;
    await show(tester,
        screen: Scaffold(
            body: MusicRankedChartRows(
          entries: const [
            MusicChartEntry(
                title: 'Held chart song', artist: 'Artist', rank: 1),
          ],
          database: db,
          profileId: db.profileId,
          chartId: 'chart',
          title: 'Top',
          isCurrent: () => true,
          scrollable: true,
        )));
    await tester.tap(find.text('Held chart song'));
    await tester.pump();
    final lookup = catalog.verifiedPageRequests.single.response;
    unawaited(player.selectMusicOccurrence(
        MusicSelectionOccurrence(
            source: 'queue', id: second.videoId, title: second.title),
        (current) =>
            player.playMusicResultSong(second.toVideo(), isCurrent: current)));
    await tester.pump();
    expect(player.resultSongs, [second.videoId]);
    expect(find.text('Held chart song').hitTestable(), findsOneWidget);

    player.commitSelection([second.toVideo()], 0);
    lookup.completeError(InvidiousServiceError('Denied', statusCode: 403));
    player.pendingSelections.single.complete();
    await tester.pumpAndSettle();
    expect(find.byType(AlertDialog), findsNothing);
    expect(player.resultSongs, [second.videoId]);
    expect(player.state.currentQueueId, second.videoId);
  });

  testWidgets(
      'Back dismisses the pending song and a new tap supersedes its playback',
      (tester) async {
    player.holdSelections = true;
    await show(tester,
        screen: const Scaffold(
            body: Stack(children: [
          MusicScreen(initialQuery: 'songs'),
          Player(600),
        ])));
    catalog.responses.single.complete([first, second]);
    await tester.pumpAndSettle();
    final opening = find.byType(MusicPlayerOpening);
    final ring = find.byKey(const ValueKey('music-player-loading-ring'));
    expect(opening, findsNothing);

    await tester.tap(find.text(first.title));
    await tester.pump();
    expect(player.pendingSelections.single.isCompleted, isFalse);
    expect(player.state.currentQueueId, isNull);
    expect(find.descendant(of: opening, matching: find.text(first.title)),
        findsOneWidget);
    expect(find.descendant(of: opening, matching: ring), findsOneWidget);
    expect(find.text('Loading ${first.title}…').hitTestable(), findsNothing);

    await tester
        .tap(find.descendant(of: opening, matching: find.byTooltip('Back')));
    await tester.pump();
    expect(opening, findsNothing);
    expect(player.musicSelectionFeedback.value, isNull);
    expect(player.playbackGuards.single?.call(), isTrue);
    await tester.tap(find.text(second.title));
    await tester.pump();
    expect(player.pendingSelections, hasLength(2));
    expect(player.playbackGuards.first?.call(), isFalse);
    player.pendingSelections.first
        .completeError(StateError('Superseded selection'));
    await tester.pump();
    expect(find.descendant(of: opening, matching: find.text(second.title)),
        findsOneWidget);
    expect(find.descendant(of: opening, matching: ring), findsOneWidget);
    expect(player.musicSelectionFeedback.value?.failed, isFalse);
    expect(player.state.currentQueueId, isNull);

    player.pendingSelections.last.completeError(StateError('Playback failed'));
    await tester.pump();
    expect(find.descendant(of: opening, matching: ring), findsNothing);
    final retry =
        find.descendant(of: opening, matching: find.byTooltip('Retry'));
    await tester.tap(retry);
    await tester.pump();
    expect(player.pendingSelections, hasLength(3));
    expect(player.calls.last.videos.single.videoId, second.videoId);
    expect(find.descendant(of: opening, matching: ring), findsOneWidget);
    BackButtonInterceptor.add(player.handleBackButton,
        name: 'miniPlayer', zIndex: 2, ifNotYetIntercepted: true);
    await tester.binding.defaultBinaryMessenger.handlePlatformMessage(
        SystemChannels.navigation.name,
        SystemChannels.navigation.codec
            .encodeMethodCall(const MethodCall('popRoute')),
        null);
    await tester.pump();
    expect(player.musicSelectionFeedback.value, isNull);
    player.pendingSelections.last.complete();
    await tester.pump();
    expect(opening, findsNothing);
    expect(player.state.currentQueueId, isNull);
    expect(tester.takeException(), isNull);
  });

  testWidgets(
      'TV Back through Now Playing and Library search keeps the submitted saved song',
      (tester) async {
    isTv = true;
    addTearDown(() => isTv = false);
    player.retainedOwner = true;
    player.holdSelections = true;
    await tester.runAsync(() => MusicLibraryService.forProfile(db, db.profileId)
        .save(MusicLibraryEntry.song(first.toVideo())));
    await show(tester,
        screen: Builder(
            builder: (context) => Scaffold(
                    body: TextButton(
                  onPressed: () =>
                      Navigator.of(context).push(MaterialPageRoute<void>(
                    builder: (source) => Scaffold(
                        body: MusicLibrarySearchResults(
                      query: first.title,
                      active: true,
                      songSelection: MusicSongSelection<Object>(),
                      selectionRevision: 0,
                      changeSelection: (_) {},
                      isCurrent: () => source.mounted,
                    )),
                  )),
                  child: const Text('Search library'),
                ))));
    await tester.tap(find.text('Search library'));
    await tester.pumpAndSettle();
    await tester.tap(find.text(first.title));
    await tester.pump();
    expect(player.resultSongs, [first.videoId]);
    await tester.binding.handlePopRoute();
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 400));
    expect(find.text(first.title).hitTestable(), findsOneWidget);
    await tester.binding.handlePopRoute();
    await tester.pumpAndSettle();
    expect(find.text('Search library').hitTestable(), findsOneWidget);
    expect(player.playbackGuards.single?.call(), isTrue);
    player.commitSelection(player.calls.single.videos, 0, mini: true);
    player.pendingSelections.single.complete();
    await tester.pumpAndSettle();
    expect(player.state.currentQueueId, first.videoId);
    expect(find.text('Search library').hitTestable(), findsOneWidget);
  });

  testWidgets(
      'a Discover card keeps its submitted occurrence and browsing page after Back',
      (tester) async {
    player.retainedOwner = true;
    player.holdSelections = true;
    final card = (
      surface: MusicCardSurface.discovery,
      collectionId: 'shelf',
      entryId: second.videoId
    );
    final track = second.toVideo();
    await show(tester,
        screen: Scaffold(
            body: Stack(children: [
          Builder(
              builder: (context) => FilledButton(
                  onPressed: () => MusicScreen.openSongFromRow(context,
                      queue: [first.toVideo(), track],
                      queueTitle: 'Discover shelf',
                      startIndex: 1,
                      occurrence: MusicSelectionOccurrence(
                          source: card,
                          id: track.videoId,
                          title: second.title,
                          entry: track),
                      cardOrigin: card),
                  child: const Text('Pick a song'))),
          const Player(600),
        ])));
    await tester.tap(find.text('Pick a song'));
    await tester.pump();
    expect(player.calls.single.videos.single.videoId, track.videoId);
    expect(player.cardOrigin, card);
    expect(player.calls.single.queueTitle, 'Discover shelf');
    final opening = find.byType(MusicPlayerOpening);
    await tester
        .tap(find.descendant(of: opening, matching: find.byTooltip('Back')));
    await tester.pump();
    expect(player.playbackGuards.single?.call(), isTrue);
    expect(find.text('Pick a song').hitTestable(), findsOneWidget);
    player.commitSelection(player.calls.single.videos, 0, mini: true);
    player.pendingSelections.single.complete();
    await tester.pump();
    expect(opening, findsNothing);
    expect(player.state.currentQueueId, track.videoId);
    expect(player.shows, 0);
  });

  testWidgets(
      'TV Back returns to search while the engine keeps its submitted song',
      (tester) async {
    isTv = true;
    addTearDown(() => isTv = false);
    player.retainedOwner = true;
    player.holdSelections = true;
    await show(tester, screen: const MusicScreen(initialQuery: 'songs'));
    catalog.responses.single.complete([first, second]);
    await tester.pumpAndSettle();
    await tester.tap(find.text(first.title));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 400));
    expect(player.resultSongs, [first.videoId]);
    expect(player.pendingSelections.single.isCompleted, isFalse);
    await tester.binding.handlePopRoute();
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 400));
    expect(find.text(second.title).hitTestable(), findsOneWidget);
    expect(player.playbackGuards.single?.call(), isTrue);
    player.commitSelection(player.calls.single.videos, 0, mini: true);
    player.pendingSelections.single.complete();
    await tester.pumpAndSettle();
    expect(player.state.currentQueueId, first.videoId);
    expect(find.text(second.title).hitTestable(), findsOneWidget);
    expect(player.shows, 0);
    expect(player.isClosed, isFalse);
  });

  testWidgets('search row and overflow Play both play only the chosen result',
      (tester) async {
    await tester.runAsync(installCommunityMusicFilters);
    await show(tester);
    await search(tester, 'songs');
    const hidden = MusicTrack(
        videoId: 'hiddenmusic',
        title: 'Listed song',
        uploaderChannelId: musicListedUploader);
    catalog.responses.single.complete([first, hidden, first, second]);
    await tester.pumpAndSettle();

    final selected =
        find.byKey(ValueKey('music-song-search-1-${first.videoId}'));
    await tester.ensureVisible(selected);
    await tester.tap(selected);
    await tester.pumpAndSettle();
    expect(player.calls.single.videos.single.videoId, first.videoId);
    expect(player.calls.single.startIndex, 0);

    await tester.longPress(selected);
    await tester.pumpAndSettle();
    expect(find.byTooltip('Actions for selected songs'), findsNothing);
    await tester.tap(find.byKey(const ValueKey('music-song-play')));
    await tester.pumpAndSettle();
    expect(player.calls, hasLength(2));
    expect(player.calls.last.videos.single.videoId, first.videoId);
    expect(player.calls.last.startIndex, 0);

    await tester.longPress(selected);
    await tester.pumpAndSettle();
    await tester.tap(find.text('Select song'));
    await tester.pumpAndSettle();
    await tester.tap(find.byTooltip('Actions for selected songs'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Play'));
    await tester.pumpAndSettle();
    expect(player.calls.last.videos.single.videoId, first.videoId);

    final reveal = find.textContaining('Show hidden results');
    await tester.ensureVisible(reveal);
    await tester.tap(reveal);
    await tester.pumpAndSettle();
    final actions = find.descendant(
        of: find.byKey(ValueKey('music-song-search-2-${first.videoId}')),
        matching: find.byTooltip('Music actions'));
    await tester.ensureVisible(actions);
    await tester.tap(actions);
    await tester.pumpAndSettle();
    expect(find.text('Start related radio'), findsOneWidget);
    await tester.tap(find.byKey(const ValueKey('music-song-play')));
    await tester.pumpAndSettle();
    expect(player.calls, hasLength(4));
    expect(player.calls.map((call) => call.songTap), [true, true, false, true]);
    expect(player.calls.last.videos.single.videoId, first.videoId);
    expect(player.calls.last.startIndex, 0);
    expect(catalog.searches, ['songs']);
    expect(catalog.songObserver, isNull);
  });

  testWidgets('catalog artist page edits and resets a local display alias',
      (tester) async {
    const original =
        MusicArtist(id: 'UCabcdefghijklmnopqrstuv', name: 'Original channel');
    final identity = MusicArtistIdentity.catalog(original.id);
    final library = MusicLibraryService.forProfile(db, db.profileId);
    catalog.pendingArtist = Completer<MusicArtistPage>()
      ..complete(const MusicArtistPage(artist: original, songs: []));
    await show(tester, screen: MusicScreen(artistId: original.id));
    await tester.pumpAndSettle();

    final edit = find.byKey(const ValueKey('music-edit-catalog-artist-alias'));
    final input = find.byKey(const ValueKey('music-artist-alias-input'));
    Future<void> commitAlias(String action, String? expected) async {
      await tester.runAsync(() async {
        final committed = Completer<void>();
        void onChanged() {
          if (!committed.isCompleted &&
              library.artistAlias(identity) == expected) {
            committed.complete();
          }
        }

        library.changes.addListener(onChanged);
        try {
          await tester.tap(find.text(action));
          await committed.future.timeout(const Duration(seconds: 5));
        } finally {
          library.changes.removeListener(onChanged);
        }
      });
      await tester.pumpAndSettle();
    }

    await tester.tap(edit);
    await tester.pumpAndSettle();
    expect(tester.widget<TextField>(input).controller!.text, original.name);
    await tester.enterText(input, '  Listening Alias  ');
    await commitAlias('Save', 'Listening Alias');

    expect(library.artistAlias(identity), 'Listening Alias');
    expect(find.text('Listening Alias'), findsOneWidget);
    expect(find.text(original.name), findsOneWidget);

    await tester.tap(edit);
    await tester.pumpAndSettle();
    await commitAlias('Reset to original', null);

    expect(library.artistAlias(identity), isNull);
    expect(find.text('Listening Alias'), findsNothing);
    expect(find.text(original.name), findsOneWidget);
    expect(catalog.artistRequests, [original.id]);
  });

  testWidgets('the same song tap selects Search and album detail separately',
      (tester) async {
    await show(tester);
    await search(tester, 'first');
    catalog.responses.single.complete([first, second]);
    await tester.pumpAndSettle();
    final searchRow =
        find.byKey(ValueKey('music-song-search-0-${first.videoId}'));
    await tester.tap(searchRow);
    await tester.pumpAndSettle();

    catalog.collection = MusicCollection(
        id: first.albumId!, title: 'Album', tracks: [first, second]);
    final navigator = Navigator.of(tester.element(searchRow));
    unawaited(navigator.push<void>(MaterialPageRoute(
        builder: (_) => MusicScreen(playlistId: first.albumId))));
    await tester.pumpAndSettle();
    final albumRow = find.byKey(ValueKey('music-song-0-${first.videoId}'));
    await tester.ensureVisible(albumRow);
    await tester.tap(albumRow);
    await tester.pumpAndSettle();

    expect(player.calls.map((call) => call.songTap), [true, true]);
    expect(player.calls.map((call) => call.collectionDetail), [false, true]);
    expect(player.calls.map((call) => call.videos[call.startIndex!].videoId),
        [first.videoId, first.videoId]);
  });

  testWidgets('song artist links open the matching artist', (tester) async {
    await show(tester);
    await search(tester, 'first');
    catalog.responses.single.complete([first]);
    await tester.pumpAndSettle();
    await tester.tap(find.text('Artist'));
    await tester.pumpAndSettle();
    expect(catalog.artistRequests, ['UCartist']);
    expect(find.text('Artist description'), findsOneWidget);
    expect(player.calls, isEmpty);
  });

  testWidgets('an unlinked song artist opens artist search without playing',
      (tester) async {
    const server = Server(url: 'https://instance.example', inUse: true);
    await tester.runAsync(() => db.upsertServer(server));
    app.setServer(server);
    final router = appRouter = _MusicScreenRouter();
    addTearDown(router.dispose);
    await show(tester,
        appShell: MaterialApp.router(
          localizationsDelegates: AppLocalizations.localizationsDelegates,
          supportedLocales: AppLocalizations.supportedLocales,
          routerConfig: router.config(),
        ));
    await tester.pumpAndSettle();
    await search(tester, 'recording');
    catalog.responses.single.complete(const [
      MusicTrack(
          videoId: 'recording01', title: 'Recording', artists: ['Name only']),
      MusicTrack(
          videoId: 'recording02',
          title: 'Duet',
          artists: ['Artist', 'Guest'],
          artistLinks: [artist]),
    ]);
    await tester.pumpAndSettle();
    for (final name in ['Name only', 'Guest']) {
      await tester.tap(find.text(name));
      await tester.pumpAndSettle();
      expect(catalog.artistSearches.last, name);
      expect(
          tester
              .widget<ChoiceChip>(find.widgetWithText(ChoiceChip, 'Artists'))
              .selected,
          isTrue);
      expect(player.calls, isEmpty);
      await tester.pageBack();
      await tester.pumpAndSettle();
      expect(find.text('Recording'), findsOneWidget);
    }
    await tester.longPress(find.text('Duet'), kind: PointerDeviceKind.mouse);
    await tester.pumpAndSettle();
    await tester.tap(find.text('Select song'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Name only'));
    await tester.pumpAndSettle();
    expect(find.text('2 selected'), findsOneWidget);
    expect(catalog.artistSearches, ['Name only', 'Guest']);
    expect(player.calls, isEmpty);
  });

  for (final ambiguous in [false, true]) {
    testWidgets(
        'a name-only song credit resolves its artist inside Music (ambiguous: $ambiguous)',
        (tester) async {
      const server = Server(url: 'https://instance.example', inUse: true);
      await tester.runAsync(() => db.upsertServer(server));
      app.setServer(server);
      final router = appRouter = _MusicScreenRouter();
      addTearDown(router.dispose);
      const topic =
          MusicArtist(id: 'UC0123456789012345678901', name: 'Artist - Topic');
      const other = MusicArtist(id: 'UC1234567890123456789012', name: 'Artist');
      catalog.artistResults = [topic, if (ambiguous) other];
      catalog.pendingArtist = Completer()
        ..complete(const MusicArtistPage(
            artist: topic,
            topicRecentUploads: [],
            loadsUploadsSeparately: true));
      catalog.uploadPages[null] = const MusicArtistUploads(songs: [second]);
      await show(tester,
          appShell: MaterialApp.router(
            localizationsDelegates: AppLocalizations.localizationsDelegates,
            supportedLocales: AppLocalizations.supportedLocales,
            routerConfig: router.config(),
          ));
      await tester.pumpAndSettle();
      await search(tester, 'recording');
      catalog.responses.single.complete(const [
        MusicTrack(
            videoId: 'recording01', title: 'Recording', artists: ['Artist']),
      ]);
      await tester.pumpAndSettle();
      await tester.tap(find.text('Artist'));
      await tester.pumpAndSettle();
      expect(catalog.artistSearches, ['Artist']);
      expect(find.text(topic.name), findsNothing);
      if (ambiguous) {
        expect(catalog.artistRequests, isEmpty);
        expect(find.text(other.id), findsOneWidget);
        await tester.tap(find.text(topic.id));
        await tester.pumpAndSettle();
      }
      expect(catalog.artistRequests, [topic.id]);
      expect(find.text('View channel'), findsNothing);
      expect(find.text('Second song'), findsOneWidget);
      expect(player.calls, isEmpty);
      await tester.binding.handlePopRoute();
      await tester.pumpAndSettle();
      if (ambiguous) {
        expect(find.text(other.id), findsOneWidget);
        await tester.binding.handlePopRoute();
        await tester.pumpAndSettle();
      }
      expect(find.text('Recording'), findsOneWidget);
    });
  }

  testWidgets('a song credit opens music even when only its Topic is available',
      (tester) async {
    const topic =
        MusicArtist(id: 'UC0123456789012345678901', name: 'Artist - Topic');
    final song = MusicTrack(
        videoId: 'recording01',
        title: 'Recording',
        artistCredits: [MusicArtistCredit(name: 'Artist', id: topic.id)]);
    catalog.pendingArtist = Completer()
      ..complete(const MusicArtistPage(
          artist: topic,
          description: 'Auto-generated channel',
          topicRecentUploads: [],
          loadsUploadsSeparately: true));
    catalog.uploadPages[null] = const MusicArtistUploads(songs: [second]);
    catalog.releasePages[null] = const MusicArtistReleases(releases: [
      MusicCollection(id: 'OLAK5uy_release', title: 'Artist album'),
    ]);
    await show(tester);
    await search(tester, 'recording');
    catalog.responses.single.complete([song]);
    await tester.pumpAndSettle();
    await tester.tap(find.widgetWithText(TextButton, 'Artist'));
    await tester.pumpAndSettle();
    expect(find.text(topic.name), findsNothing);
    expect(find.text('Auto-generated channel'), findsNothing);
    expect(find.byKey(const ValueKey('music-search')), findsNothing);
    expect(find.byKey(const ValueKey('music-catalog-artist-search')),
        findsOneWidget);
    expect(find.text('View channel'), findsNothing);
    expect(find.text('Artist'), findsWidgets);
    expect(find.text('Songs'), findsOneWidget);
    expect(find.text('Second song'), findsOneWidget);
    expect(find.text('Artist album'), findsOneWidget);
    expect(player.calls, isEmpty);
    await tester.tap(find.byKey(const ValueKey('music-play-artist-songs')));
    await tester.pumpAndSettle();
    expect(player.calls.single.queueTitle, 'Artist');
    expect(player.calls.single.videos.single.videoId, second.videoId);
    await tester.binding.handlePopRoute();
    await tester.pumpAndSettle();
    expect(find.byKey(const ValueKey('music-search')), findsOneWidget);
    expect(find.text('Recording'), findsOneWidget);
  });

  testWidgets('a plain song credit can load songs without a channel overview',
      (tester) async {
    const id = 'UC0123456789012345678901';
    catalog.pendingArtist = Completer<MusicArtistPage>();
    catalog.uploadPages[null] = const MusicArtistUploads(songs: [second]);
    await show(tester,
        screen: const MusicScreen(
            artistId: id, artistName: 'Artist', artistFromSong: true));
    catalog.pendingArtist!.completeError(InvidiousServiceError('Not found',
        statusCode: 404, errorCode: 'No such channel'));
    await tester.pumpAndSettle();
    expect(catalog.artistOverviewRequests, [(id, 'Artist')]);
    expect(catalog.releaseArtistIds, [id]);
    expect(find.text('View channel'), findsNothing);
    expect(find.text('Second song'), findsOneWidget);
  });

  testWidgets(
      'a saved Music Library playlist reopens fast and refreshes its full queue',
      (tester) async {
    const bookmark = MusicLibraryEntry(
        kind: MusicLibraryKind.playlist,
        id: 'PLsavedReopen',
        title: 'Saved rehearsal playlist');
    const server = Server(url: 'https://instance.example', inUse: true);
    await tester.runAsync(() async {
      await db.upsertServer(server);
      await MusicLibraryService.forProfile(db, db.profileId).save(bookmark);
    });
    app.setServer(server);
    final pending = Completer<Playlist>();
    const opening = Video(
        videoId: 'firstsong01',
        title: 'Opening track',
        index: 0,
        indexId: 'opening');
    const middle = Video(
        videoId: 'secondsong2',
        title: 'Middle track',
        index: 1,
        indexId: 'middle');
    final reprise =
        opening.copyWith(title: 'Reprise track', index: 2, indexId: 'reprise');
    final alternateOpening = opening.copyWith(title: 'Alternate opening');
    final finale =
        reprise.copyWith(videoId: 'finaletrack', title: 'Finale track');
    const playlist = Playlist(
        playlistId: 'PLsavedReopen',
        title: 'Rehearsal tracks',
        author: 'Ensemble',
        isListed: true,
        videoCount: 3);
    final api = _SavedPlaylistPages()
      ..reply = (id, page) async {
        expect(id, bookmark.id);
        return switch (page) {
          1 => playlist.copyWith(videos: [opening, middle]),
          2 => await pending.future,
          _ => throw StateError('Unexpected page $page'),
        };
      };
    var now = DateTime.utc(2026, 1, 1);
    musicCatalogService =
        InvidiousMusicCatalogService(api: api, now: () => now);

    final saved = find.text(bookmark.title);
    Future<void> openSaved() async {
      await tester.ensureVisible(saved);
      await tester.tap(saved);
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 350));
    }

    await show(tester, screen: const Scaffold(body: MusicLibraryPage()));
    await tester.pumpAndSettle();
    await openSaved();
    expect(api.pages, [1, 2]);
    expect(find.text(opening.title!), findsOneWidget);
    expect(find.text(reprise.title!), findsNothing);
    final repair = find.byKey(const ValueKey('music-saved-playlist-repair'));
    expect(repair, findsNothing);

    pending.complete(playlist.copyWith(videos: [middle, reprise]));
    await tester.pumpAndSettle();
    expect(find.text(reprise.title!), findsOneWidget);
    expect(repair, findsOneWidget);
    await tester.pageBack();
    await tester.pumpAndSettle();
    await openSaved();

    expect(api.pages, [1, 2]);
    expect(find.text(reprise.title!), findsOneWidget);
    await tester.tap(find.text(reprise.title!));
    await tester.pumpAndSettle();
    final call = player.calls.single;
    expect(call.videos.map((entry) => entry.videoId),
        [opening.videoId, middle.videoId, opening.videoId]);
    expect(call.videos.map((entry) => entry.indexId),
        ['opening', 'middle', 'reprise']);
    expect(call.startIndex, 2);
    expect(call.videos.every((entry) => entry.formatStreams == null), isTrue);

    await tester.pageBack();
    await tester.pumpAndSettle();
    now = now.add(const Duration(hours: 2));
    final stalePage = Completer<Playlist>();
    api.reply = (_, page) async => switch (page) {
          1 => playlist.copyWith(videos: [alternateOpening, middle]),
          2 => await stalePage.future,
          _ => throw StateError('Unexpected page $page'),
        };
    await openSaved();
    expect(api.pages, [1, 2, 1, 2]);
    expect(find.text(reprise.title!), findsOneWidget);
    expect(find.text(alternateOpening.title!), findsNothing);
    stalePage.completeError(StateError('Second page failed'));
    await tester.pumpAndSettle();
    expect(find.text(reprise.title!), findsOneWidget);
    expect(find.text(alternateOpening.title!), findsNothing);
    expect(
        find.text(
            'Could not refresh. Showing the previously loaded selection.'),
        findsOneWidget);

    api.reply = (_, page) async => switch (page) {
          1 => playlist.copyWith(videos: [alternateOpening, middle]),
          2 => playlist.copyWith(videos: [middle, finale]),
          _ => throw StateError('Unexpected page $page'),
        };
    final refresh = find.byKey(const ValueKey('music-saved-playlist-refresh'));
    await tester.ensureVisible(refresh);
    await tester.tap(refresh);
    await tester.pumpAndSettle();
    expect(api.pages, [1, 2, 1, 2, 1, 2]);
    expect(find.text(finale.title!), findsOneWidget);
    expect(find.text(reprise.title!), findsNothing);
    expect(find.text(alternateOpening.title!), findsOneWidget);

    // Force a request even while the replacement snapshot is still fresh.
    await tester.ensureVisible(refresh);
    await tester.tap(refresh);
    await tester.pumpAndSettle();
    expect(api.pages, [1, 2, 1, 2, 1, 2, 1, 2]);
    expect(find.text(finale.title!), findsOneWidget);
  });

  testWidgets('public playlist search opens ordered songs', (tester) async {
    await show(tester);
    await tester.tap(find.text('Playlists'));
    await search(tester, 'public');
    await tester.pumpAndSettle();
    await tester.tap(find.text('Public playlist'));
    await tester.pumpAndSettle();
    expect(catalog.playlistRequests, ['PLpublic']);
    final toggle = tester.widget<MusicPlaylistRecommendationToggle>(
        find.byType(MusicPlaylistRecommendationToggle));
    expect(
        toggle.reference,
        PlaylistReference(
            kind: PlaylistSourceKind.public,
            playlistId: 'PLpublic',
            profileId: db.profileId));
    await tester.tap(find.byKey(const ValueKey('music-play-all')));
    await tester.pumpAndSettle();
    expect(player.calls.single.videos.map((v) => v.videoId),
        [first.videoId, second.videoId]);
  });

  testWidgets('public playlist Find follows aliases by credited artist ID',
      (tester) async {
    const artist = 'UC1111111111111111111111';
    const linked = MusicTrack(
        videoId: 'aliastrack1',
        title: 'Northern Glass (2019 Remaster)',
        artistCredits: [MusicArtistCredit(name: 'Iris', id: artist)]);
    const other = MusicTrack(
        videoId: 'aliastrack2',
        title: 'Night (2019 Remaster)',
        artistCredits: [
          MusicArtistCredit(name: 'Iris', id: 'UC2222222222222222222222')
        ]);
    catalog.collection = const MusicCollection(
        id: 'PLpublic', title: 'Public playlist', tracks: [other, linked]);
    final library = MusicLibraryService.forProfile(db, db.profileId);
    Future<void> alias(String? name) async {
      await tester.runAsync(() => library.setArtistAlias(
          MusicArtistIdentity.catalog(artist), name,
          isCurrent: () => true));
      await tester.pumpAndSettle();
    }

    await show(tester, screen: const MusicScreen(playlistId: 'PLpublic'));
    await alias('Écho Collective');
    expect(find.text('Écho Collective'), findsOneWidget);
    await tester.tap(find.byKey(const ValueKey('music-public-playlist-find')));
    await tester.pumpAndSettle();
    final query = find.byKey(const ValueKey('music-public-playlist-query'));
    await tester.enterText(query, 'echo norhtern glsas');
    await tester.pumpAndSettle();
    expect(find.text(linked.title), findsOneWidget);
    expect(find.text(other.title), findsNothing);
    await tester.enterText(query, 'echo iris remaster');
    await tester.pumpAndSettle();
    expect(find.text(linked.title), findsOneWidget);
    expect(find.text(other.title), findsNothing);
    await alias(null);
    expect(find.text(linked.title), findsNothing);
    await tester.enterText(query, 'iris remaster');
    await tester.pumpAndSettle();
    expect(find.text(other.title), findsOneWidget);
    expect(find.text(linked.title), findsOneWidget);
    expect(catalog.searches, isEmpty);
    expect(catalog.playlistRequests, ['PLpublic']);
  });

  testWidgets(
      'public playlist voice Find preserves the exact duplicate in source order',
      (tester) async {
    const channel = MethodChannel('videre/music_voice_search');
    final messenger =
        TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
    var recognition = Completer<String?>();
    messenger.setMockMethodCallHandler(channel, (call) async {
      if (call.method == 'isAvailable') return true;
      expect(call.method, 'recognize');
      return recognition.future;
    });
    addTearDown(() => messenger.setMockMethodCallHandler(channel, null));

    const duplicate = MusicTrack(
        videoId: 'duplicates1',
        title: 'Café Session',
        artists: ['Zoë'],
        playlistIndex: 1,
        playlistIndexId: 'early');
    const laterDuplicate = MusicTrack(
        videoId: 'duplicates1',
        title: 'Café Session',
        artists: ['Zoë'],
        playlistIndex: 5,
        playlistIndexId: 'late');
    catalog.collection = const MusicCollection(
        id: 'PLpublic',
        title: 'Public playlist',
        tracks: [first, duplicate, second, laterDuplicate]);
    await show(tester, screen: const Scaffold(body: Text('Origin')));
    final navigator = Navigator.of(tester.element(find.text('Origin')));
    unawaited(navigator.push<void>(MaterialPageRoute(
        builder: (_) => const MusicScreen(playlistId: 'PLpublic'))));
    await tester.pumpAndSettle();

    final findButton = find.byKey(const ValueKey('music-public-playlist-find'));
    final query = find.byKey(const ValueKey('music-public-playlist-query'));
    await tester.tap(findButton);
    await tester.pumpAndSettle();

    Future<void> startVoiceFind() async {
      await tester.tap(find.byTooltip('Search by voice'));
      await tester.pumpAndSettle();
      expect(find.textContaining('may send your audio'), findsOneWidget);
      expect(find.textContaining('this collection'), findsOneWidget);
      await tester.tap(find.text('Use microphone'));
      await tester.pumpAndSettle();
    }

    await startVoiceFind();
    unawaited(navigator.push<void>(MaterialPageRoute(
        builder: (_) => const Scaffold(body: Text('Another page')))));
    await tester.pumpAndSettle();
    navigator.pop();
    await tester.pumpAndSettle();
    recognition.complete('discarded after leaving');
    await tester.pumpAndSettle();
    expect(tester.widget<TextField>(query).controller!.text, isEmpty);

    recognition = Completer<String?>();
    await startVoiceFind();
    recognition.complete('  ZOE   cafe ');
    await tester.pumpAndSettle();

    expect(tester.widget<TextField>(query).controller!.text, 'ZOE   cafe');
    expect(find.byKey(const ValueKey('music-search')), findsNothing);
    expect(catalog.searches, isEmpty);
    expect(player.calls, isEmpty);
    expect(find.text(first.title), findsNothing);
    expect(find.text(duplicate.title), findsNWidgets(2));
    final early = find.byKey(const ValueKey('music-song-1-duplicates1'));
    final later = find.byKey(const ValueKey('music-song-3-duplicates1'));
    final versionActions = [early, later]
        .map((row) => tester.widget<SkippedMusicVersionButton>(find.descendant(
            of: row, matching: find.byType(SkippedMusicVersionButton))))
        .toList();
    expect(versionActions.map((button) => button.playlist?.playlistId),
        ['PLpublic', 'PLpublic']);
    expect(versionActions.map((button) => button.videoId),
        [duplicate.videoId, duplicate.videoId]);
    expect(
        find.descendant(of: later, matching: find.text('6')), findsOneWidget);

    bool selected(Finder row) => tester
        .widget<Checkbox>(
            find.descendant(of: row, matching: find.byType(Checkbox)))
        .value!;
    await tester.longPress(later);
    await tester.pumpAndSettle();
    expect(find.text('1 selected'), findsNothing);
    await tester.tap(find.text('Select song'));
    await tester.pumpAndSettle();
    expect(selected(early), isFalse);
    expect(selected(later), isTrue);
    await tester.tap(early);
    await tester.pumpAndSettle();
    expect(selected(early), isTrue);
    expect(selected(later), isTrue);
    expect(find.text('2 selected'), findsOneWidget);
    expect(player.calls, isEmpty);
    await tester.binding.handlePopRoute();
    await tester.pumpAndSettle();
    expect(find.text('2 selected'), findsNothing);
    expect(query, findsOneWidget);

    await tester.tap(later);
    await tester.pumpAndSettle();
    final call = player.calls.single;
    expect(call.startIndex, 3);
    expect(call.videos.map((video) => video.videoId),
        [first.videoId, duplicate.videoId, second.videoId, duplicate.videoId]);
    expect(call.videos.map((video) => video.indexId),
        [null, 'early', null, 'late']);
    expect(versionActions.map((button) => button.occurrenceId),
        [call.videos[1].queueEntryId, call.videos[3].queueEntryId]);

    await tester.binding.handlePopRoute();
    await tester.pumpAndSettle();
    expect(query, findsNothing);
    expect(find.text('Public playlist'), findsOneWidget);
    expect(catalog.playlistRequests, ['PLpublic']);
    await tester.binding.handlePopRoute();
    await tester.pumpAndSettle();
    expect(find.text('Origin'), findsOneWidget);
  });

  testWidgets(
      'public playlist Find stays active through partial load and Retry',
      (tester) async {
    final request = catalog.pendingPlaylist = Completer<MusicCollection>();
    await show(tester,
        screen:
            const MusicScreen(playlistId: 'PLpublic', publicPlaylist: true));
    await tester.pump();
    catalog.playlistProgress!(const MusicCollection(
        id: 'PLpublic',
        title: 'Public playlist',
        tracks: [first],
        loadingComplete: false));
    await tester.pumpAndSettle();

    final query = find.byKey(const ValueKey('music-public-playlist-query'));
    await tester.tap(find.byKey(const ValueKey('music-public-playlist-find')));
    await tester.pumpAndSettle();
    await tester.enterText(query, 'second');
    await tester.pumpAndSettle();
    expect(find.text('Searching the tracks loaded so far.'), findsOneWidget);
    expect(find.text('No results found.'), findsNothing);

    request.completeError(StateError('Page failed'));
    await tester.pumpAndSettle();
    expect(
        find.text(
            'Could not load the rest of this playlist. Loaded videos are still available.'),
        findsOneWidget);
    final retry = catalog.pendingPlaylist = Completer<MusicCollection>();
    await tester.tap(find.text('Retry'));
    await tester.pumpAndSettle();
    catalog.playlistProgress!(const MusicCollection(
        id: 'PLpublic',
        title: 'Public playlist',
        tracks: [first, second],
        loadingComplete: false));
    await tester.pumpAndSettle();
    expect(find.text(second.title), findsOneWidget);
    expect(find.text(first.title), findsNothing);
    await tester.tap(find.text(second.title));
    await tester.pumpAndSettle();
    expect(player.calls.single.startIndex, 1);
    expect(player.calls.single.videos.map((video) => video.videoId),
        [first.videoId, second.videoId]);

    retry.complete(catalog.collection);
    await tester.pumpAndSettle();
    expect(find.text('Searching the tracks loaded so far.'), findsNothing);
    expect(tester.widget<TextField>(query).controller!.text, 'second');
    await tester.enterText(query, 'missing');
    await tester.pumpAndSettle();
    expect(find.text('No results found.'), findsOneWidget);
    await tester.tap(find.byKey(const ValueKey('music-browser-up')));
    await tester.pumpAndSettle();
    expect(query, findsNothing);
    expect(find.text('Public playlist'), findsOneWidget);
    expect(catalog.playlistRequests, ['PLpublic', 'PLpublic']);
    expect(catalog.publicPlaylistRequests, catalog.playlistRequests);
  });

  testWidgets(
      'Play all starts on the first playable page and ignores a retired catalog',
      (tester) async {
    const upcoming = MusicTrack(
        videoId: 'upcoming001', title: 'Upcoming song', isUpcoming: true);
    final request = catalog.pendingPlaylist = Completer<MusicCollection>();
    await show(tester,
        screen:
            const MusicScreen(playlistId: 'PLpublic', publicPlaylist: true));
    await tester.pump();
    catalog.playlistProgress!(const MusicCollection(
        id: 'PLpublic',
        title: 'Public playlist',
        tracks: [upcoming],
        loadingComplete: false));
    await tester.pumpAndSettle();
    final playAll = find.byKey(const ValueKey('music-play-all'));
    expect(tester.widget<FilledButton>(playAll).onPressed, isNull);

    catalog.playlistProgress!(const MusicCollection(
        id: 'PLpublic',
        title: 'Public playlist',
        tracks: [upcoming, first],
        loadingComplete: false));
    await tester.pumpAndSettle();
    await tester.ensureVisible(playAll);
    await tester.tap(playAll);
    await tester.pumpAndSettle();
    final call = player.calls.single;
    expect(call.startIndex, 1);
    expect(call.startAt, Duration.zero);
    expect(call.songTap, isFalse);
    final loader = player.lastPlaylistLoader!..retain();
    addTearDown(loader.release);
    expect(loader.loading, isTrue);

    await tester.pumpWidget(const SizedBox.shrink());
    musicCatalogService = _Catalog();
    request.complete(const MusicCollection(
        id: 'PLpublic',
        title: 'Public playlist',
        tracks: [upcoming, first, second]));
    await tester.pumpAndSettle();
    expect(loader.error, isA<StateError>());
    expect(loader.videos.map((video) => video.videoId),
        [upcoming.videoId, first.videoId]);
    expect(catalog.playlistRequests, ['PLpublic']);
  });

  testWidgets('Play all keeps the cached chart separate from a new ranking',
      (tester) async {
    final request = catalog.pendingPlaylist = Completer<MusicCollection>();
    await show(tester,
        screen:
            const MusicScreen(playlistId: 'PLpublic', publicPlaylist: true));
    await tester.pump();
    catalog.playlistProgress!(const MusicCollection(
        id: 'PLpublic',
        title: 'Top 100',
        tracks: [first],
        loadingComplete: false,
        isCachedSnapshot: true));
    await tester.pumpAndSettle();
    final playAll = find.byKey(const ValueKey('music-play-all'));
    await tester.ensureVisible(playAll);
    await tester.tap(playAll);
    await tester.pumpAndSettle();
    expect(player.calls.single.videos.single.videoId, first.videoId);
    expect(player.lastPlaylistLoader, isNull);
    request.complete(const MusicCollection(
        id: 'PLpublic', title: 'Top 100', tracks: [second]));
    await tester.pumpAndSettle();
    expect(player.calls.single.videos.single.videoId, first.videoId);
  });

  testWidgets(
      'Resume waits for the saved occurrence and keeps loading after exit',
      (tester) async {
    final reference = PlaylistReference(
        kind: PlaylistSourceKind.public,
        playlistId: 'PLpublic',
        profileId: db.profileId);
    final saved = assignPlaylistEntryIds(
        [first.toVideo(), first.toVideo(), second.toVideo()]);
    await tester.runAsync(() async {
      await db.saveProgress(Progress(.42, first.videoId,
          positionSeconds: 42, durationSeconds: 100));
      await PlaylistProgressService.forProfile(db, db.profileId)
          .save(reference, saved[1], entries: saved);
    });
    final request = catalog.pendingPlaylist = Completer<MusicCollection>();
    await show(tester, screen: const MusicScreen(playlistId: 'PLpublic'));
    await tester.pump();
    // The old successor now appears before the saved duplicate.
    catalog.playlistProgress!(const MusicCollection(
        id: 'PLpublic',
        title: 'Public playlist',
        tracks: [first, second],
        loadingComplete: false));
    await tester.pumpAndSettle();
    final resume = find.byKey(const ValueKey('music-playlist-resume'));
    expect(resume, findsNothing);
    expect(find.textContaining('no longer available'), findsNothing);

    catalog.playlistProgress!(const MusicCollection(
        id: 'PLpublic',
        title: 'Public playlist',
        tracks: [first, second, first],
        loadingComplete: false));
    await tester.pumpAndSettle();
    await tester.ensureVisible(resume);
    await tester.tap(resume);
    await tester.pumpAndSettle();
    final call = player.calls.single;
    expect(call.startIndex, 2);
    expect(call.startAt, const Duration(seconds: 42));
    expect(call.videos, hasLength(3));
    final loader = player.lastPlaylistLoader!..retain();
    addTearDown(loader.release);
    expect(loader.loading, isTrue);

    await tester.pumpWidget(const SizedBox.shrink());
    request.complete(const MusicCollection(
        id: 'PLpublic',
        title: 'Public playlist',
        tracks: [first, second, first, second]));
    await tester.pumpAndSettle();
    expect(loader.complete, isTrue);
    expect(loader.videos.take(3).map(playbackQueueId),
        call.videos.map(playbackQueueId));
    expect(loader.videos.map(playbackQueueId).toSet(), hasLength(4));
    expect(catalog.playlistRequests, ['PLpublic']);
  });

  testWidgets(
      'partial playlist playback shares browser retry and keeps loading after exit',
      (tester) async {
    final request = catalog.pendingPlaylist = Completer<MusicCollection>();
    final reference = PlaylistReference(
        kind: PlaylistSourceKind.public,
        playlistId: 'PLpublic',
        profileId: db.profileId);
    await tester.runAsync(() => MusicVisibility.forProfile(db, db.profileId)
        .setHiddenInPlaylist(reference, second.videoId, true));
    final navigator = GlobalKey<NavigatorState>();
    await show(tester,
        appShell: MaterialApp(
            navigatorKey: navigator,
            localizationsDelegates: AppLocalizations.localizationsDelegates,
            supportedLocales: AppLocalizations.supportedLocales,
            home: const Scaffold(body: Text('Origin'))));
    unawaited(navigator.currentState!.push<void>(MaterialPageRoute(
        builder: (_) =>
            const MusicScreen(playlistId: 'PLpublic', publicPlaylist: true))));
    await tester.pump();
    const prefix = MusicCollection(
        id: 'PLpublic',
        title: 'Public playlist',
        tracks: [first],
        loadingComplete: false);
    catalog.playlistProgress!(prefix);
    await tester.pumpAndSettle();
    final scrollable = find
        .descendant(
            of: find.byType(ListView).last, matching: find.byType(Scrollable))
        .first;
    await tester.scrollUntilVisible(find.text(first.title), 150,
        scrollable: scrollable);
    await tester.pumpAndSettle();
    await tester.tap(find.text(first.title).hitTestable().last);
    await tester.pumpAndSettle();

    final loader = player.lastPlaylistLoader!;
    loader.retain();
    addTearDown(loader.release);
    expect(player.calls.single.videos.map((video) => video.videoId),
        [first.videoId]);
    expect(loader.complete, isFalse);
    expect(catalog.playlistRequests, ['PLpublic']);

    request.completeError(StateError('Page failed'));
    await tester.pumpAndSettle();
    expect(loader.error, isA<StateError>());
    final retry = catalog.pendingPlaylist = Completer<MusicCollection>();
    final retryButton = find.text('Retry');
    await tester.ensureVisible(retryButton);
    await tester.pumpAndSettle();
    await tester.tap(retryButton);
    await tester.pumpAndSettle();
    expect(loader.loading, isTrue);

    navigator.currentState!.pop();
    await tester.pumpAndSettle();
    expect(find.text('Origin'), findsOneWidget);
    retry.complete(const MusicCollection(
        id: 'PLpublic',
        title: 'Public playlist',
        tracks: [first, second, first]));
    await tester.pumpAndSettle();
    expect(catalog.playlistRequests, ['PLpublic', 'PLpublic']);
    expect(loader.complete, isTrue);
    expect(loader.videos.map((video) => video.videoId),
        [first.videoId, first.videoId]);
    expect(
        loader.videos.map((video) => video.queueEntryId).toSet(), hasLength(2));
    expect(loader.videos.first.queueEntryId,
        player.calls.single.videos.single.queueEntryId);
  });

  for (final (kind, error) in [
    ('gateway authentication', const GatewayAuthenticationRequired()),
    ('NerdVPN access', const NerdVpnAccessRequired('signInRequired')),
    ('HTTP 451', InvidiousServiceError('Unavailable', statusCode: 451)),
    ('invalid scope', InvidiousServiceError('Invalid scope', statusCode: 400)),
  ]) {
    testWidgets('public playlist drops loaded rows after $kind denial',
        (tester) async {
      final request = catalog.pendingPlaylist = Completer<MusicCollection>();
      await show(tester,
          screen:
              const MusicScreen(playlistId: 'PLpublic', publicPlaylist: true));
      await tester.pump();
      catalog.playlistProgress!(const MusicCollection(
          id: 'PLpublic',
          title: 'Public playlist',
          tracks: [first],
          loadingComplete: false));
      await tester.pumpAndSettle();
      expect(find.text(first.title), findsOneWidget);

      request.completeError(error);
      await tester.pumpAndSettle();
      expect(find.text(first.title), findsNothing);
      expect(find.byKey(const ValueKey('music-play-all')), findsNothing);
      expect(find.text('Retry'), findsOneWidget);
      expect(player.calls, isEmpty);
    });
  }

  List<TextBox> biographyLinkBoxes(
    RenderParagraph paragraph,
    String linkLabel,
  ) {
    final start = paragraph.text.toPlainText().indexOf(linkLabel);
    expect(start, isNonNegative);
    return paragraph.getBoxesForSelection(
      TextSelection(baseOffset: start, extentOffset: start + linkLabel.length),
    );
  }

  testWidgets('an external link is tappable in the artist biography preview', (
    tester,
  ) async {
    const url = 'https://www.example.com/artist';
    const urlLabel = 'example.com/artist';
    const artistName = 'https://example.com/name';
    const biography = 'Official site: $urlLabel';
    catalog.pendingArtist = Completer<MusicArtistPage>()
      ..complete(
        const MusicArtistPage(
          artist: MusicArtist(id: 'UCartist', name: artistName),
          description: 'Official site: $url',
        ),
      );
    await show(tester, screen: const MusicScreen(artistId: 'UCartist'));
    await tester.pumpAndSettle();
    expect(find.text('About'), findsNothing);
    expect(tester.widget<Text>(find.text(artistName)).data, artistName);

    final paragraph = tester.renderObject<RenderParagraph>(
      find.text(biography),
    );
    final boxes = biographyLinkBoxes(paragraph, urlLabel);
    await tester.tapAt(paragraph.localToGlobal(boxes.first.toRect().center));
    await tester.pumpAndSettle();
    final dialog = find.byType(AlertDialog);
    final locals = AppLocalizations.of(tester.element(dialog))!;
    expect(find.text(locals.externalLinkTitle), findsOneWidget);
    expect(
      find.descendant(of: dialog, matching: find.text(url)),
      findsOneWidget,
    );
    await tester.binding.handlePopRoute();
    await tester.pumpAndSettle();
    expect(dialog, findsNothing);
    expect(find.text(artistName), findsOneWidget);
    expect(find.text(biography), findsOneWidget);
  });

  for (final expanded in [false, true]) {
    testWidgets(
      'artist biography opens Music from the ${expanded ? 'expanded text' : 'preview'}',
      (tester) async {
        const destination = MusicArtist(
          id: 'UCabcdefghijklmnopqrstuv',
          name: 'Linked artist',
        );
        const server = Server(url: 'https://instance.example', inUse: true);
        const external = 'https://example.com/artist';
        final link = 'https://music.youtube.com/channel/${destination.id}';
        final linkLabel = 'https://instance.example/channel/${destination.id}';
        final lines = [
          'Artist biography',
          if (expanded) external,
          if (expanded)
            for (var i = 1; i < 8; i++) 'Biography line $i',
          link,
        ];
        catalog.pendingArtist = Completer<MusicArtistPage>()
          ..complete(
            MusicArtistPage(artist: artist, description: lines.join('\n')),
          );
        await tester.runAsync(() => db.upsertServer(server));
        app.setServer(server);
        final router = appRouter = _MusicScreenRouter();
        addTearDown(router.dispose);
        await show(
          tester,
          appShell: MaterialApp.router(
            localizationsDelegates: AppLocalizations.localizationsDelegates,
            supportedLocales: AppLocalizations.supportedLocales,
            routerConfig: router.config(
              deepLinkBuilder: (_) =>
                  DeepLink([MusicRoute(artistId: artist.id)]),
            ),
          ),
        );
        await tester.pumpAndSettle();

        final about = find.text('About');
        final biography = find.textContaining('Artist biography');
        var paragraph = tester.renderObject<RenderParagraph>(biography);
        if (expanded) {
          expect(paragraph.didExceedMaxLines, isTrue);
          expect(biographyLinkBoxes(paragraph, linkLabel), isEmpty);
          Focus.of(tester.element(about)).requestFocus();
          await tester.pump();
          await tester.sendKeyEvent(LogicalKeyboardKey.enter);
          await tester.pumpAndSettle();
          paragraph = tester.renderObject<RenderParagraph>(
            find.descendant(of: find.byType(AlertDialog), matching: biography),
          );
          expect(paragraph.didExceedMaxLines, isFalse);
          final externalBox =
              biographyLinkBoxes(paragraph, 'example.com/artist').first;
          await tester
              .tapAt(paragraph.localToGlobal(externalBox.toRect().center));
          await tester.pumpAndSettle();
          expect(find.text(external), findsOneWidget);
          await tester.binding.handlePopRoute();
          await tester.pumpAndSettle();
          expect(find.byType(AlertDialog), findsOneWidget);
          expect(paragraph.attached, isTrue);
        } else {
          expect(about, findsNothing);
        }

        catalog.pendingArtist = Completer<MusicArtistPage>()
          ..complete(const MusicArtistPage(artist: destination));
        final boxes = biographyLinkBoxes(paragraph, linkLabel);
        await tester.tapAt(
          paragraph.localToGlobal(boxes.first.toRect().center),
        );
        await tester.pumpAndSettle();
        expect(find.text(destination.name), findsOneWidget);
        expect(catalog.artistRequests, [artist.id, destination.id]);
        await tester.binding.handlePopRoute();
        await tester.pumpAndSettle();
        expect(find.byType(AlertDialog), findsNothing);
        expect(find.text(artist.name), findsOneWidget);
        expect(biography, findsOneWidget);
      },
    );
  }

  testWidgets('artist uploads can retry independently of releases and bio',
      (tester) async {
    const release = MusicCollection(id: 'OLAK5uy_release', title: 'A release');
    final bio =
        List.generate(10, (index) => 'Biography line $index').join('\n');
    catalog.pendingArtist = Completer<MusicArtistPage>()
      ..complete(MusicArtistPage(
        artist: artist,
        description: bio,
        loadsUploadsSeparately: true,
      ));
    catalog.releasePages[null] = const MusicArtistReleases(releases: [release]);
    await show(tester, screen: const MusicScreen(artistId: 'UCartist'));
    await tester.pump();
    expect(find.text(bio), findsOneWidget);
    expect(find.text(release.title), findsOneWidget);
    expect(find.bySemanticsLabel('Popular uploads'), findsWidgets);
    expect(catalog.uploadRequests, hasLength(1));
    catalog.uploadRequests.single.completeError(StateError('Unavailable'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('About'));
    await tester.pumpAndSettle();
    expect(
        find.descendant(of: find.byType(AlertDialog), matching: find.text(bio)),
        findsOneWidget);
    await tester.tap(find.text('Close'));
    await tester.pumpAndSettle();
    final retry = find.byKey(const ValueKey('music-retry-artist-uploads'));
    await tester.ensureVisible(retry);
    await tester.tap(retry);
    await tester.pump();
    expect(catalog.uploadRequests, hasLength(2));
    expect(catalog.releaseRequests, [null]);
    catalog.uploadRequests.last.complete([first]);
    await tester.pumpAndSettle();
    expect(find.text(first.title), findsOneWidget);
  });

  testWidgets(
      'Topic with an empty popular list shows recent uploads and releases',
      (tester) async {
    const release = MusicCollection(id: 'OLAK5uy_release', title: 'A release');
    const topic =
        MusicArtist(id: 'UC1234567890123456789012', name: 'Artist - Topic');
    catalog.pendingArtist = Completer<MusicArtistPage>()
      ..complete(const MusicArtistPage(
        artist: topic,
        loadsUploadsSeparately: true,
        topicRecentUploads: [first],
      ));
    catalog.releasePages[null] = const MusicArtistReleases(releases: [release]);
    catalog.uploadPages[null] =
        const MusicArtistUploads(songs: [first], recent: true);
    await show(tester, screen: MusicScreen(artistId: topic.id));
    await tester.pumpAndSettle();
    expect(find.text(release.title), findsOneWidget);
    final recent = find.text('Recent uploads');
    await tester.ensureVisible(recent);
    expect(recent, findsOneWidget);
    expect(find.text('Popular uploads'), findsNothing);
    expect(find.text('No uploads found for this channel.'), findsNothing);
    expect(find.text(first.title), findsOneWidget);
    final play = find.byKey(const ValueKey('music-play-artist-songs'));
    await tester.ensureVisible(play);
    await tester.tap(play);
    await tester.pumpAndSettle();
    expect(player.calls.single.videos.single.videoId, first.videoId);
  });

  for (final gateway in [false, true]) {
    testWidgets(
        'Topic browse reports its rate limit and retries (gateway=$gateway)',
        (tester) async {
      const topic = 'UCONGElgDdV3FXSX-x7gBN4A';
      catalog.pendingArtist = Completer<MusicArtistPage>();
      await show(tester, screen: const MusicScreen(artistId: topic));
      catalog.pendingArtist!.completeError(InvidiousServiceError(
          'Too many requests',
          statusCode: 429,
          isGatewayResponse: gateway,
          retryAfter: const Duration(seconds: 30)));
      await tester.pumpAndSettle();
      expect(
          find.textContaining('This instance is receiving too many requests'),
          findsOneWidget);
      final retry = find.ancestor(
          of: find.text('Retry'),
          matching: find.byWidgetPredicate((widget) => widget is FilledButton));
      if (!gateway) {
        expect(tester.widget<FilledButton>(retry).onPressed, isNull);
        await tester.pump(const Duration(seconds: 30));
      }
      expect(catalog.artistRequests, [topic]);
      expect(tester.widget<FilledButton>(retry).onPressed, isNotNull);
      catalog.pendingArtist = null;
      await tester.tap(retry);
      await tester.pumpAndSettle();
      expect(catalog.artistRequests, [topic, topic]);
      expect(find.text('Artist description'), findsOneWidget);
    });
  }

  Future<void> selectArtistMusicSource(WidgetTester tester) async {
    const selected = Server(url: 'https://private.example', name: 'QA-A');
    const music = Server(url: 'https://music.example', name: 'QA-B');
    await tester.runAsync(() async {
      await db.useServer(selected);
      await db.upsertServer(music);
      await InstanceActivityPreferences.save(
          db,
          InstanceActivity.music,
          InstanceActivityPreference(
              primaryChoice: InstanceActivityPreferences.choiceId(music)));
    });
    app.setServer(selected);
  }

  testWidgets('the seeded artist query uses the selected Music instance',
      (tester) async {
    await selectArtistMusicSource(tester);
    final endpoint = _ArtistSearchEndpoint();
    musicCatalogService = InvidiousMusicCatalogService(api: endpoint);
    const query = 'Artist feat. Another Artist';

    await show(tester,
        screen: const MusicScreen(
          initialQuery: query,
          initialSearchType: MusicCatalogSearchType.artists,
        ));
    await tester.pumpAndSettle();

    expect(endpoint.requests, [(query, SearchType.channel, 1, 'QA-B')]);
    expect(find.widgetWithText(ChoiceChip, 'Artists'), findsOneWidget);
  });

  testWidgets('changing the Music instance retires a pending Topic error',
      (tester) async {
    await selectArtistMusicSource(tester);
    catalog.pendingArtist = Completer<MusicArtistPage>();
    await show(tester,
        screen: const MusicScreen(
            artistId: 'UCONGElgDdV3FXSX-x7gBN4A',
            artistName: 'Daniel Rosenfeld - Topic'));
    expect(
        catalog.artistOverviewServers.map((server) => server?.name), ['QA-B']);
    await tester.runAsync(() => InstanceActivityPreferences.save(
        db, InstanceActivity.music, InstanceActivityPreference()));
    catalog.pendingArtist!
        .completeError(InvidiousServiceError('Not found', statusCode: 404));
    await tester.pumpAndSettle();
    expect(find.textContaining('this artist’s songs'), findsNothing);
    expect(
        find.byKey(const ValueKey('music-search-topic-songs')), findsNothing);
    expect(catalog.artistRequests, hasLength(1));
  });

  for (final fromCatalog in [true, false]) {
    testWidgets('Topic overview HTTP 404 can retry (catalog=$fromCatalog)',
        (tester) async {
      const topic = 'UCONGElgDdV3FXSX-x7gBN4A';
      catalog.pendingArtist = Completer<MusicArtistPage>();
      await selectArtistMusicSource(tester);
      await show(tester,
          screen: MusicScreen(
              artistId: topic,
              artistName: fromCatalog ? 'Daniel Rosenfeld - Topic' : null));
      catalog.pendingArtist!
          .completeError(InvidiousServiceError('Not found', statusCode: 404));
      await tester.pumpAndSettle();
      expect(catalog.artistOverviewServers.map((server) => server?.name),
          ['QA-B']);
      expect(find.text('Couldn’t load this artist’s songs on QA-B.'),
          findsOneWidget);
      final retry = find.ancestor(
          of: find.text('Retry'),
          matching: find.byWidgetPredicate((widget) => widget is FilledButton));
      expect(retry, findsOneWidget);
      final search = find.byKey(const ValueKey('music-search-topic-songs'));
      expect(search, fromCatalog ? findsOneWidget : findsNothing);
      expect(catalog.verifiedPageRequests, isEmpty);
      if (fromCatalog) {
        await tester.tap(search);
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 350));
        final opening = catalog.verifiedPageRequests.single;
        expect((opening.query, opening.page), ('Daniel Rosenfeld', 1));
        opening.response.complete(_page(const [MusicCatalogSongHit(first)]));
        await tester.pumpAndSettle();
        await tester.pageBack();
        await tester.pumpAndSettle();
      }
      catalog.pendingArtist = null;
      await tester.tap(retry);
      await tester.pumpAndSettle();
      expect(catalog.artistRequests, [topic, topic]);
      expect(find.text('Artist description'), findsOneWidget);
    });
  }

  testWidgets('artist saved songs match catalog identity rather than names',
      (tester) async {
    const identity = 'UCabcdefghijklmnopqrstuv';
    const topic = 'UC1234567890123456789012';
    const other = 'UCzyxwvutsrqponmlkjihgfe';
    catalog.pendingArtist = Completer<MusicArtistPage>()
      ..complete(const MusicArtistPage(
        artist: MusicArtist(id: identity, name: 'Artist'),
        loadsUploadsSeparately: true,
      ));
    final library = MusicLibraryService.forProfile(db, db.profileId);
    await tester.runAsync(() async {
      await library.save(const MusicLibraryEntry(
        kind: MusicLibraryKind.song,
        id: 'topic000001',
        title: 'Saved with the Topic credit',
        artistCredits: [MusicArtistCredit(name: 'Artist', id: topic)],
      ));
      await library.save(const MusicLibraryEntry(
        kind: MusicLibraryKind.song,
        id: 'matched0001',
        title: 'Matching saved song',
        artistCredits: [MusicArtistCredit(name: 'Artist', id: identity)],
      ));
      await library.save(const MusicLibraryEntry(
        kind: MusicLibraryKind.song,
        id: 'notmatch001',
        title: 'Different saved song',
        artistCredits: [MusicArtistCredit(name: 'Artist', id: other)],
      ));
    });
    await show(tester,
        screen:
            const MusicScreen(artistId: topic, artistName: 'Artist - Topic'));
    catalog.uploadRequests.single.complete([first]);
    await tester.pumpAndSettle();
    expect(find.text('Saved songs'), findsOneWidget);
    expect(find.text('Matching saved song'), findsOneWidget);
    expect(find.text('Saved with the Topic credit'), findsOneWidget);
    expect(find.text('Different saved song'), findsNothing);
    expect(catalog.artistOverviewRequests, [(topic, 'Artist - Topic')]);
    expect(catalog.releaseArtistIds, [identity]);
    expect(catalog.uploadArtistIds, [identity]);
  });

  testWidgets(
      'unavailable Topic uploads offer song search and preserve the profile on Back',
      (tester) async {
    catalog.paginate = true;
    const topic = MusicArtist(
        id: 'UCONGElgDdV3FXSX-x7gBN4A', name: 'Daniel Rosenfeld - Topic');
    const release = MusicCollection(id: 'OLAK5uy_release', title: 'A release');
    catalog.pendingArtist = Completer<MusicArtistPage>()
      ..complete(const MusicArtistPage(
          artist: topic, loadsUploadsSeparately: true, topicRecentUploads: []));
    catalog.uploadPages[null] =
        const MusicArtistUploads(topicUploadsUnavailable: true);
    catalog.releasePages[null] = const MusicArtistReleases(releases: [release]);
    await selectArtistMusicSource(tester);
    await show(tester, screen: MusicScreen(artistId: topic.id));
    await tester.pumpAndSettle();
    expect(catalog.searches, isEmpty);
    expect(catalog.verifiedPageRequests, isEmpty);
    expect(find.text(release.title), findsOneWidget);
    expect(catalog.artistUploadServers.map((server) => server?.name), ['QA-B']);
    expect(find.text('Couldn’t load this artist’s songs on QA-B.'),
        findsOneWidget);
    expect(
        find.text('Could not load music. Check your connection and try again.'),
        findsNothing);
    final search = find.byKey(const ValueKey('music-search-topic-songs'));
    await tester.ensureVisible(search);
    await tester.tap(search);
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 350));
    expect(catalog.searches, isEmpty);
    final opening = catalog.verifiedPageRequests.single;
    expect((opening.query, opening.page), ('Daniel Rosenfeld', 1));
    final musicOnly = find.widgetWithText(FilterChip, 'Music only');
    expect(tester.widget<FilterChip>(musicOnly).selected, isTrue);
    opening.response.complete(_page(const [], rawKeys: ['songs:interview01']));
    await tester.pumpAndSettle();
    final loadMore = find.widgetWithText(TextButton, 'Load more');
    await tester.ensureVisible(loadMore);
    await tester.tap(loadMore);
    await tester.pump();
    final next = catalog.verifiedPageRequests.last;
    expect((next.query, next.page), ('Daniel Rosenfeld', 2));
    expect(catalog.searches, isEmpty);
    next.response.complete(_page(const [MusicCatalogSongHit(first)]));
    await tester.pumpAndSettle();
    expect(find.text(first.title), findsOneWidget);
    final broaden = find.text('Search all videos for this artist');
    await tester.ensureVisible(broaden);
    await tester.tap(broaden);
    await tester.pump();
    final broad = catalog.pageRequests.single;
    expect((broad.query, broad.page), ('Daniel Rosenfeld', 1));
    expect(tester.widget<FilterChip>(musicOnly).selected, isFalse);
    broad.response.complete(_page(const [MusicCatalogSongHit(second)]));
    await tester.pumpAndSettle();
    expect(find.text(second.title), findsOneWidget);
    expect(find.text(first.title), findsNothing);
    await tester.pageBack();
    await tester.pumpAndSettle();
    expect(catalog.artistOverviewRequests, [(topic.id, null)]);
    expect(find.text(topic.name), findsOneWidget);
    expect(find.byKey(const ValueKey('music-retry-artist-uploads')),
        findsOneWidget);
  });

  testWidgets(
      'Topic upload HTTP 404 keeps its recent songs and releases available',
      (tester) async {
    const topic = MusicArtist(
        id: 'UCONGElgDdV3FXSX-x7gBN4A', name: 'Daniel Rosenfeld - Topic');
    const release = MusicCollection(id: 'OLAK5uy_release', title: 'A release');
    catalog.pendingArtist = Completer<MusicArtistPage>()
      ..complete(const MusicArtistPage(
          artist: topic,
          loadsUploadsSeparately: true,
          topicRecentUploads: [first]));
    catalog.releasePages[null] = const MusicArtistReleases(releases: [release]);
    await selectArtistMusicSource(tester);
    await show(tester, screen: MusicScreen(artistId: topic.id));

    catalog.uploadRequests.single.completeError(InvidiousServiceError(
        'Not found',
        statusCode: 404,
        responseWasHtml: true));
    await tester.pumpAndSettle();
    expect(find.text(release.title), findsOneWidget);
    expect(find.text(first.title), findsOneWidget);
    expect(find.text('Recent uploads'), findsOneWidget);
    expect(find.textContaining('private.example'), findsNothing);
    final retry = find.byKey(const ValueKey('music-retry-artist-uploads'));
    final trackList = find.byKey(PageStorageKey((
      'music-catalog-artist-tracks',
      app.state.profileId,
      app.state.sessionRevision,
      topic.id,
    )));
    final scrollable =
        find.descendant(of: trackList, matching: find.byType(Scrollable)).first;
    await tester.scrollUntilVisible(retry, 140, scrollable: scrollable);
    expect(catalog.artistUploadServers.map((server) => server?.name), ['QA-B']);
    expect(find.text('Couldn’t load this artist’s songs on QA-B.'),
        findsOneWidget);
    expect(
        find.byKey(const ValueKey('music-search-topic-songs')), findsOneWidget);

    await tester.tap(retry);
    await tester.pump();
    expect(catalog.uploadRequests, hasLength(2));
    expect(catalog.releaseRequests, [null]);
    catalog.uploadRequests.last.complete([second]);
    await tester.pumpAndSettle();
    expect(find.text(second.title), findsOneWidget);
    expect(retry, findsNothing);
  });

  testWidgets(
      'scrolling artist uploads appends without repeating songs or continuations',
      (tester) async {
    catalog.pendingArtist = Completer<MusicArtistPage>()
      ..complete(const MusicArtistPage(
        artist: artist,
        loadsUploadsSeparately: true,
      ));
    catalog.uploadPages[null] = MusicArtistUploads(songs: [
      first,
      for (var i = 1; i <= 18; i++)
        MusicTrack(videoId: 'upload$i', title: 'Upload $i'),
    ], continuation: 'next');
    catalog.uploadPages['next'] =
        const MusicArtistUploads(songs: [first, second], continuation: 'next');
    const playing = MusicTrack(videoId: 'playing0001', title: 'Now playing');
    player.commitSelection([playing.toVideo()], 0, mini: true);
    final currentEntry = player.state.currentlyPlaying!.queueEntryId;
    await show(tester, screen: const MusicScreen(artistId: 'UCartist'));
    await tester.pumpAndSettle();

    final more = find.byKey(const ValueKey('music-more-artist-uploads'));
    expect(find.text(first.title), findsOneWidget);
    expect(catalog.uploadPageRequests, [null]);
    final trackList = find.byKey(PageStorageKey((
      'music-catalog-artist-tracks',
      app.state.profileId,
      app.state.sessionRevision,
      artist.id,
    )));
    final scrollable =
        find.descendant(of: trackList, matching: find.byType(Scrollable)).first;
    await tester.scrollUntilVisible(find.text(second.title), 200,
        scrollable: scrollable);
    await tester.pumpAndSettle();

    expect(catalog.uploadPageRequests, [null, 'next']);
    expect(tester.state<ScrollableState>(scrollable).position.pixels,
        greaterThan(0));
    expect(find.text(second.title), findsOneWidget);
    expect(more, findsNothing);
    expect(player.calls, isEmpty);
    expect(
        player.state.videos.map((video) => video.videoId), [playing.videoId]);
    expect(player.state.currentlyPlaying!.queueEntryId, currentEntry);
    await tester.scrollUntilVisible(find.text(first.title), -200,
        scrollable: scrollable);
    expect(find.text(first.title), findsOneWidget);
  });

  testWidgets(
      'Topic playlist Load more retains songs and retries the same page',
      (tester) async {
    catalog.pendingArtist = Completer<MusicArtistPage>()
      ..complete(const MusicArtistPage(
          artist: artist,
          loadsUploadsSeparately: true,
          topicRecentUploads: []));
    var attempts = 0;
    catalog.uploadPages[null] = MusicArtistUploads(
      songs: const [first],
      recent: true,
      loadMorePlaylist: (current) async {
        expect(current(), isTrue);
        if (++attempts == 1) {
          throw InvidiousServiceError('Please wait',
              statusCode: 429, retryAfter: const Duration(seconds: 15));
        }
        return const MusicArtistUploads(songs: [first, second], recent: true);
      },
    );
    await show(tester, screen: const MusicScreen(artistId: 'UCartist'));
    await tester.pumpAndSettle();
    expect(attempts, 0);
    final more = find.byKey(const ValueKey('music-more-artist-uploads'));
    await tester.ensureVisible(more);
    await tester.tap(more);
    await tester.pumpAndSettle();
    expect(find.text(first.title), findsOneWidget);
    final retry = find.byKey(const ValueKey('music-retry-artist-uploads'));
    expect(tester.widget<TextButton>(retry).onPressed, isNull);
    expect(find.textContaining('asked you to wait 15 seconds'), findsOneWidget);
    await tester.pump(const Duration(seconds: 15));
    expect(attempts, 1);
    await tester.ensureVisible(retry);
    await tester.tap(retry);
    await tester.pumpAndSettle();
    expect(find.text(first.title), findsOneWidget);
    expect(find.text(second.title), findsOneWidget);
    expect(find.text('Recent uploads'), findsOneWidget);
    expect(more, findsNothing);
    expect(catalog.uploadPageRequests, [null]);
    expect(attempts, 2);
  });

  for (final cancel in [false, true]) {
    testWidgets('ambiguous artist waits for a channel choice (cancel: $cancel)',
        (tester) async {
      const topic = 'UC1234567890123456789012';
      const sameName =
          MusicArtist(id: 'UCzzzzzzzzzzzzzzzzzzzzzz', name: 'Artist');
      final pending = catalog.pendingArtist = Completer<MusicArtistPage>();
      await show(tester,
          screen:
              const MusicScreen(artistId: topic, artistName: 'Artist - Topic'));
      pending.completeError(MusicArtistChoiceRequired(const [
        MusicArtistMatch(artist: artist, subscriberCount: 4300),
        MusicArtistMatch(artist: sameName, subscriberCount: 250),
      ]));
      await tester.pumpAndSettle();

      final choices = find.byType(AlertDialog);
      expect(find.text('Choose an artist channel'), findsOneWidget);
      expect(find.descendant(of: choices, matching: find.text('Artist')),
          findsNWidgets(2));
      expect(catalog.artistRequests, [topic]);
      expect(catalog.releaseArtistIds, isEmpty);

      if (cancel) {
        await tester.tap(find.text('Cancel'));
        await tester.pumpAndSettle();
        expect(catalog.artistRequests, [topic]);
        expect(catalog.releaseArtistIds, isEmpty);
      } else {
        catalog.pendingArtist = Completer<MusicArtistPage>()
          ..complete(const MusicArtistPage(artist: sameName, songs: [second]));
        final selected =
            find.byKey(ValueKey(('music-artist-match', sameName.id)));
        await tester.ensureVisible(selected);
        await tester.tap(selected);
        await tester.pumpAndSettle();
        expect(catalog.artistRequests, [topic, sameName.id]);
        expect(catalog.releaseArtistIds, [sameName.id]);
        expect(find.text(second.title), findsOneWidget);
      }
      expect(choices, findsNothing);
    });
  }

  testWidgets(
      'focusing a release on TV pages once when a cursor repeats its items',
      (tester) async {
    isTv = true;
    addTearDown(() => isTv = false);
    tester.view.devicePixelRatio = 1;
    tester.view.physicalSize = const Size(1280, 720);
    addTearDown(tester.view.resetDevicePixelRatio);
    addTearDown(tester.view.resetPhysicalSize);
    const release = MusicCollection(id: 'OLAK5uy_release', title: 'Release');
    catalog.releasePages[null] =
        const MusicArtistReleases(releases: [release], continuation: 'next');
    catalog.releasePages['next'] =
        const MusicArtistReleases(releases: [release], continuation: 'another');
    await show(tester, screen: const MusicScreen(artistId: 'UCartist'));
    await tester.pumpAndSettle();

    Focus.of(tester.element(find.text(release.title))).requestFocus();
    await tester.pumpAndSettle();
    expect(catalog.releaseRequests, [null, 'next']);
    expect(find.text('Load more'), findsNothing);
    expect(find.text(release.title), findsOneWidget);
    expect(Focus.of(tester.element(find.text(release.title))).hasPrimaryFocus,
        isTrue);
    expect(player.calls, isEmpty);
  });

  testWidgets('artist releases page into the existing playlist flow',
      (tester) async {
    const album =
        MusicCollection(id: 'OLAK5uy_release', title: 'First release');
    const single = MusicCollection(
        id: 'OLAK5uy_single', title: 'Next release', tracks: [first]);
    catalog.collection = single;
    catalog.releasePages[null] =
        const MusicArtistReleases(releases: [album], continuation: 'next');
    catalog.releasePages['next'] =
        const MusicArtistReleases(releases: [album, single]);
    await show(tester, screen: const MusicScreen(artistId: 'UCartist'));
    await tester.pumpAndSettle();

    expect(find.text('Releases'), findsOneWidget);
    expect(find.text(album.title), findsOneWidget);
    await tester.ensureVisible(find.text('Load more'));
    await tester.tap(find.text('Load more'));
    await tester.pumpAndSettle();
    expect(catalog.releaseRequests, [null, 'next']);
    expect(find.text(album.title), findsOneWidget);
    expect(find.text(single.title), findsOneWidget);

    await tester.ensureVisible(find.text(single.title));
    await tester.tap(find.text(single.title));
    await tester.pumpAndSettle();
    expect(catalog.playlistRequests, [single.id]);
    expect(find.byKey(const ValueKey('music-play-all')), findsOneWidget);
    await tester.binding.handlePopRoute();
    await tester.pumpAndSettle();
    expect(find.text(single.title), findsOneWidget);
    expect(catalog.releaseRequests, [null, 'next']);
  });

  testWidgets('catalog artist search pages its scoped songs and releases',
      (tester) async {
    const scopedArtist =
        MusicArtist(id: 'UCabcdefghijklmnopqrstuv', name: 'Catalog artist');
    const unrelated = MusicTrack(
        videoId: 'mismatch001',
        title: 'Shared song',
        uploaderChannelId: 'UCzyxwvutsrqponmlkjihgfe');
    const match = MusicTrack(
        videoId: 'sharedsong1',
        title: 'Shared song',
        uploaderChannelId: 'UCabcdefghijklmnopqrstuv');
    const next = MusicTrack(
        videoId: 'sharedsong2',
        title: 'Shared encore',
        uploaderChannelId: 'UCabcdefghijklmnopqrstuv');
    const release =
        MusicCollection(id: 'OLAK5uy_shared', title: 'Shared release');
    catalog.pendingArtist = Completer<MusicArtistPage>()
      ..complete(MusicArtistPage(
        artist: scopedArtist,
        songs: [
          unrelated,
          for (var row = 0; row < 16; row++)
            MusicTrack(videoId: 'artistSong$row', title: 'Original song $row'),
        ],
      ));
    catalog.releasePages[null] =
        const MusicArtistReleases(continuation: 'releases-next');
    catalog.releasePages['releases-next'] =
        const MusicArtistReleases(releases: [release]);
    await show(tester, screen: MusicScreen(artistId: scopedArtist.id));
    await tester.pumpAndSettle();

    final session = app.state;
    final trackList = find.byKey(PageStorageKey((
      'music-catalog-artist-tracks',
      session.profileId,
      session.sessionRevision,
      scopedArtist.id,
    )));
    final scrollable =
        find.descendant(of: trackList, matching: find.byType(Scrollable));
    tester.state<ScrollableState>(scrollable).position.jumpTo(75);
    final open = find.byKey(const ValueKey('music-catalog-artist-search'));
    await tester.tap(open);
    await tester.pumpAndSettle();

    final query = find.byKey(const ValueKey('music-artist-search-query'));
    await tester.enterText(query, 'shared');
    await tester.testTextInput.receiveAction(TextInputAction.search);
    await tester.pump();
    final firstPage = catalog.artistSongRequests.single;
    expect((firstPage.artistId, firstPage.query, firstPage.page),
        (scopedArtist.id, 'shared', 1));
    expect(firstPage.server, session.server);
    firstPage.response.complete(
        const MusicArtistSongSearchPage(songs: [match], hasMore: true));
    await tester.pumpAndSettle();
    expect(find.text('Shared song'), findsOneWidget);
    expect(find.byKey(const ValueKey('music-artist-search-song-mismatch001')),
        findsNothing);

    final more = find.widgetWithText(TextButton, 'Load more');
    await tester.tap(more.first);
    await tester.pump();
    final nextPage = catalog.artistSongRequests.last;
    expect((nextPage.artistId, nextPage.query, nextPage.page),
        (scopedArtist.id, 'shared', 2));
    expect(nextPage.server, session.server);
    nextPage.response.complete(const MusicArtistSongSearchPage(songs: [next]));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Shared encore'));
    await tester.pumpAndSettle();
    expect(player.calls.single.videos.single.videoId, next.videoId);
    expect(player.resultSongs, [next.videoId]);
    await tester.tap(more);
    await tester.pumpAndSettle();
    expect(catalog.releaseRequests, [null, 'releases-next']);

    await tester.ensureVisible(find.text(release.title));
    await tester.tap(find.text(release.title));
    await tester.pumpAndSettle();
    expect(catalog.playlistRequests, [release.id]);
    await tester.binding.handlePopRoute();
    await tester.pumpAndSettle();
    expect(find.text(release.title), findsOneWidget);
    await tester.tap(find.byKey(const ValueKey('music-artist-search-clear')));
    await tester.pumpAndSettle();
    expect(query, findsNothing);
    expect(tester.state<ScrollableState>(scrollable).position.pixels, 75);
  });

  testWidgets('artist search bounds filtered pages and retries the same page',
      (tester) async {
    await show(tester, screen: const MusicScreen(artistId: 'UCartist'));
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const ValueKey('music-catalog-artist-search')));
    await tester.pumpAndSettle();
    await tester.enterText(
        find.byKey(const ValueKey('music-artist-search-query')), 'scoped');
    await tester.testTextInput.receiveAction(TextInputAction.search);
    await tester.pump();
    final songs = [
      for (var i = 0; i < 20; i++)
        MusicTrack(videoId: 'scopedSong$i', title: 'Song $i'),
    ];
    catalog.artistSongRequests.single.response
        .complete(MusicArtistSongSearchPage(songs: songs, hasMore: true));
    await tester.pumpAndSettle();
    final results = find.byKey(const ValueKey('scoped'));
    final scroll =
        find.descendant(of: results, matching: find.byType(Scrollable));
    await tester.drag(scroll, const Offset(0, -1800));
    await tester.pump();
    await tester.pump();
    final position = tester.state<ScrollableState>(scroll).position;
    final offset = position.pixels;
    expect(offset, greaterThan(0));
    for (var page = 2; page <= 4; page++) {
      final request = catalog.artistSongRequests.last;
      expect(request.page, page);
      request.response.complete(MusicArtistSongSearchPage(
          hasMore: true, sourceIds: ['filtered$page']));
      await tester.pump();
    }
    await tester.pumpAndSettle();
    expect(catalog.artistSongRequests, hasLength(4));
    final more = find.widgetWithText(TextButton, 'Load more');
    await tester.tap(more);
    await tester.pump();
    expect(catalog.artistSongRequests.last.page, 5);
    catalog.artistSongRequests.last.response.completeError(
        InvidiousServiceError('Instance busy',
            statusCode: 503, retryAfter: const Duration(seconds: 2)));
    await tester.pumpAndSettle();
    final retry = find.widgetWithText(TextButton, 'Retry');
    expect(tester.widget<TextButton>(retry).onPressed, isNull);
    await tester.pump(const Duration(seconds: 2));
    expect(tester.widget<TextButton>(retry).onPressed, isNotNull);
    await tester.drag(scroll, const Offset(0, -300));
    await tester.pumpAndSettle();
    expect(retry.hitTestable(), findsOneWidget);
    await tester.tap(retry);
    await tester.pump();
    expect(catalog.artistSongRequests, hasLength(6));
    final repeated = catalog.artistSongRequests.last;
    expect(repeated.page, 5);
    repeated.response.complete(const MusicArtistSongSearchPage(
        hasMore: true, sourceIds: ['filtered2']));
    await tester.pumpAndSettle();
    expect(more, findsNothing);
    expect(retry, findsNothing);
    expect(find.text('Song 19'), findsOneWidget);
    expect(tester.state<ScrollableState>(scroll).position, same(position));
    expect(position.pixels, greaterThan(0));
    expect(player.calls, isEmpty);
  });

  testWidgets('artist search keeps the pending first page on repeated submit',
      (tester) async {
    await show(tester, screen: const MusicScreen(artistId: 'UCartist'));
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const ValueKey('music-catalog-artist-search')));
    await tester.pumpAndSettle();
    final query = find.byKey(const ValueKey('music-artist-search-query'));
    final submit = find.byKey(const ValueKey('music-artist-search-submit'));
    await tester.enterText(query, 'same');
    await tester.testTextInput.receiveAction(TextInputAction.search);
    await tester.pump();
    final pending = catalog.artistSongRequests.single;
    await tester.tap(submit);
    await tester.pump();
    expect(catalog.artistSongRequests, hasLength(1));
    expect(pending.isCurrent!(), isTrue);
    pending.response.complete(const MusicArtistSongSearchPage(songs: [first]));
    await tester.pumpAndSettle();
    expect(find.text(first.title), findsOneWidget);

    await tester.tap(submit);
    await tester.pump();
    expect(catalog.artistSongRequests, hasLength(2));
    final refresh = catalog.artistSongRequests.last;
    expect((refresh.query, refresh.page), ('same', 1));
    refresh.response.complete(const MusicArtistSongSearchPage(songs: [second]));
    await tester.pumpAndSettle();
    expect(find.text(first.title), findsNothing);
    expect(find.text(second.title), findsOneWidget);
  });

  testWidgets('artist search cancels stale drafts and has an offline state',
      (tester) async {
    await show(tester, screen: const MusicScreen(artistId: 'UCartist'));
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const ValueKey('music-catalog-artist-search')));
    await tester.pumpAndSettle();

    final query = find.byKey(const ValueKey('music-artist-search-query'));
    Future<void> submit(String text) async {
      await tester.enterText(query, text);
      await tester.testTextInput.receiveAction(TextInputAction.search);
      await tester.pump();
    }

    await submit('first');
    final stale = catalog.artistSongRequests.single;
    expect(stale.isCurrent!(), isTrue);
    await submit('absent');
    final active = catalog.artistSongRequests.last;
    expect(stale.isCurrent!(), isFalse);
    stale.response.complete(const MusicArtistSongSearchPage(songs: [first]));
    active.response.completeError(const SocketException('Offline'));
    await tester.pumpAndSettle();
    expect(find.text('First song'), findsNothing);
    expect(
        find.text('Could not load music. Check your connection and try again.'),
        findsOneWidget);
    await tester.tap(find.widgetWithText(TextButton, 'Retry'));
    await tester.pump();
    catalog.artistSongRequests.last.response
        .complete(const MusicArtistSongSearchPage());
    await tester.pumpAndSettle();
    expect(find.text('No results found.'), findsOneWidget);
    await tester.pageBack();
    await tester.pumpAndSettle();
    expect(query, findsNothing);
    expect(find.text('Artist description'), findsOneWidget);
  });

  for (final failed in [false, true]) {
    testWidgets(
        'Back from a ${failed ? 'failed' : 'pending'} release returns to its artist',
        (tester) async {
      const album = MusicCollection(id: 'OLAK5uy_release', title: 'Release');
      catalog.releasePages[null] = const MusicArtistReleases(releases: [album]);
      await show(tester, screen: const Scaffold(body: Text('Origin')));
      final navigator = Navigator.of(tester.element(find.text('Origin')));
      unawaited(navigator.push<void>(MaterialPageRoute(
          builder: (_) => const MusicScreen(artistId: 'UCartist'))));
      await tester.pumpAndSettle();
      final request = catalog.pendingPlaylist = Completer<MusicCollection>();
      await tester.tap(find.text(album.title));
      await tester.pump();
      expect(catalog.playlistRequests, [album.id]);
      if (failed) {
        request.completeError(StateError('Playlist unavailable'));
        await tester.pumpAndSettle();
        expect(find.text('Retry'), findsOneWidget);
        await tester.tap(find.byTooltip('Back'));
      } else {
        await tester.binding.handlePopRoute();
        request.complete(catalog.collection);
      }
      await tester.pumpAndSettle();
      expect(find.text(album.title), findsOneWidget);
      expect(find.text('Artist description'), findsOneWidget);
      expect(catalog.artistRequests, [artist.id]);
      expect(catalog.releaseRequests, [null]);
      await tester.binding.handlePopRoute();
      await tester.pumpAndSettle();
      expect(find.text('Origin'), findsOneWidget);
    });
  }

  testWidgets('artist release pagination waits for the instance cooldown',
      (tester) async {
    const firstRelease =
        MusicCollection(id: 'OLAK5uy_release', title: 'First release');
    const nextRelease =
        MusicCollection(id: 'OLAK5uy_next', title: 'Next release');
    catalog.releasePages[null] = const MusicArtistReleases(
        releases: [firstRelease], continuation: 'next');
    catalog.releasePages['next'] =
        const MusicArtistReleases(releases: [nextRelease]);
    await show(tester, screen: const MusicScreen(artistId: 'UCartist'));
    await tester.pumpAndSettle();
    catalog.releaseFailure = InvidiousServiceError('Too many requests',
        statusCode: 429, retryAfter: const Duration(minutes: 1));
    await tester.ensureVisible(find.text('Load more'));
    await tester.tap(find.text('Load more'));
    await tester.pumpAndSettle();
    final retry = find.widgetWithText(TextButton, 'Retry');
    expect(find.text(firstRelease.title), findsOneWidget);
    expect(tester.widget<TextButton>(retry).onPressed, isNull);
    expect(catalog.releaseRequests, [null, 'next']);

    catalog.releaseFailure = null;
    await tester.pump(const Duration(minutes: 1));
    expect(tester.widget<TextButton>(retry).onPressed, isNotNull);
    await tester.ensureVisible(retry);
    await tester.tap(retry);
    await tester.pumpAndSettle();
    expect(find.text(nextRelease.title), findsOneWidget);
    expect(catalog.releaseRequests, [null, 'next', 'next']);
  });

  testWidgets('starting a later playlist song retains its complete queue',
      (tester) async {
    await show(tester, screen: const MusicScreen(playlistId: 'PLpublic'));
    await tester.pumpAndSettle();
    await tester.scrollUntilVisible(find.text('Second song'), 150,
        scrollable: find
            .descendant(
                of: find.byType(ListView).last,
                matching: find.byType(Scrollable))
            .first);
    await tester.tap(find.text('Second song'));
    await tester.pumpAndSettle();
    expect(player.calls.single.videos.map((video) => video.videoId),
        [first.videoId, second.videoId]);
    expect(player.calls.single.startIndex, 1);
    expect(player.calls.single.audio, isTrue);
  });

  for (final dynamicMix in [false, true]) {
    testWidgets(
        'a Music playlist instance choice verifies only the selected occurrence '
        '(dynamic mix=$dynamicMix)', (tester) async {
      tester.view.devicePixelRatio = 1;
      tester.view.physicalSize = const Size(800, 1100);
      addTearDown(tester.view.resetDevicePixelRatio);
      addTearDown(tester.view.resetPhysicalSize);
      const original = Server(url: 'https://playlist.example');
      const alternate =
          Server(url: 'https://alternate.example', name: 'Alternate instance');
      final provisional = WatchVideoSelection.bindProvisionalPlaylistMember(
          first.toVideo(), original);
      final source = provisional.watchSource!;
      const duplicateTitle = 'Repeated song';
      final playlistId = dynamicMix ? 'RD${first.videoId}' : 'PLpublic';
      Future<List<Video>> continueMix(String tail,
              {required bool Function() isCurrent}) async =>
          [];
      if (dynamicMix) {
        await tester.runAsync(() =>
            MusicLibraryService.forProfile(db, db.profileId).save(
                MusicLibraryEntry(
                    kind: MusicLibraryKind.playlist,
                    id: playlistId,
                    title: 'Saved mix',
                    isListed: true)));
      }
      catalog.collection = MusicCollection(
          id: playlistId,
          title: 'Public playlist',
          continueMix: dynamicMix ? continueMix : null,
          tracks: [
            MusicTrack(
                videoId: first.videoId,
                title: first.title,
                watchSource: source),
            MusicTrack(
                videoId: first.videoId,
                title: duplicateTitle,
                watchSource: source),
          ]);
      final api = _PlaylistTrackVisibility();
      service = api;
      app.setServer(original);
      player.instanceChoices = [alternate];

      await show(tester, screen: MusicScreen(playlistId: playlistId));
      await tester.pumpAndSettle();
      expect(api.verified, isEmpty);
      final row = find
          .ancestor(
              of: find.text(duplicateTitle), matching: find.byType(ListTile))
          .first;
      await tester.ensureVisible(row);
      await tester.tap(
          find.descendant(of: row, matching: find.byTooltip('Music actions')));
      await tester.pumpAndSettle();
      expect(api.verified, isEmpty);
      await tester
          .tap(find.byKey(const ValueKey('music-song-playback-instance')));
      await tester.pumpAndSettle();
      expect(api.verified.single.title, duplicateTitle);
      expect(player.instancePlaylists, isEmpty);
      await tester
          .tap(find.byKey(const ValueKey(('playback-instance-choice', 0))));
      await tester.pumpAndSettle();

      final (entries, choice, playlist, index) =
          player.instancePlaylists.single;
      expect(entries.map((entry) => entry.videoId),
          [first.videoId, first.videoId]);
      expect(entries.map((entry) => entry.queueEntryId).toSet(), hasLength(2));
      expect(entries.first.watchSource, source);
      expect(entries[index].queueEntryId, api.verified.single.queueEntryId);
      expect(entries[index].canRoutePublicly, isTrue);
      expect(choice, alternate);
      expect(playlist.playlistId, playlistId);
      expect(index, 1);
      expect(player.instanceMixContinuation,
          dynamicMix ? same(continueMix) : isNull);
    });
  }

  testWidgets('public playlist display sort preserves duplicate queue entries',
      (tester) async {
    tester.view.devicePixelRatio = 1;
    tester.view.physicalSize = const Size(800, 1100);
    addTearDown(tester.view.resetDevicePixelRatio);
    addTearDown(tester.view.resetPhysicalSize);
    const unrelated = MusicTrack(
        videoId: 'unrelated01', title: 'Interlude', artists: ['Artist']);
    catalog.collection = const MusicCollection(
        id: 'PLpublic',
        title: 'Public playlist',
        tracks: [first, second, first, unrelated]);
    await show(tester, screen: const MusicScreen(playlistId: 'PLpublic'));
    await tester.pumpAndSettle();

    final locals =
        AppLocalizations.of(tester.element(find.byType(MusicScreen)))!;
    final sort = find.byTooltip(locals.searchSortBy);
    final reference = PlaylistReference(
      kind: PlaylistSourceKind.public,
      playlistId: 'PLpublic',
      profileId: db.profileId,
    );
    final settingName = MusicCollectionSortMenu.playlistSettingName(reference);
    Future<void> choose(String label, String expected) async {
      await tester.tap(sort);
      await tester.pumpAndSettle();
      final option = find.ancestor(
          of: find.text(label),
          matching:
              find.byWidgetPredicate((widget) => widget is PopupMenuItem));
      await tester.runAsync(() async {
        final committed = settings.stream.firstWhere(
            (state) => state.settings[settingName]?.value == expected);
        await tester.tap(option);
        await tester.pumpAndSettle();
        await committed.timeout(const Duration(seconds: 3));
      });
      await tester.pumpAndSettle();
    }

    await choose(locals.musicLibraryTitleOrder, 'title:ascending');
    await choose(locals.localMusicDescending, 'title:descending');
    final firstRow = find.byKey(const ValueKey('music-song-0-firstsong01'));
    final secondRow = find.byKey(const ValueKey('music-song-1-secondsong2'));
    final duplicateRow = find.byKey(const ValueKey('music-song-2-firstsong01'));
    double top(Finder row) => tester.getTopLeft(row).dy;
    expect(top(secondRow), lessThan(top(firstRow)));
    expect(top(firstRow), lessThan(top(duplicateRow)));
    expect(player.calls, isEmpty);

    await tester.runAsync(
        () => MusicListeningHistory.forProfile(db, db.profileId).merge([
              MusicListeningEvent(
                id: 'first-recorded-play',
                entry: HistoryVideoCache(first.videoId, first.title, null, ''),
                source: MusicListeningSource.catalog,
                elapsed: const Duration(seconds: 10),
              ),
            ]));
    await choose(locals.musicListeningTimeOrder, 'listeningTime:descending');
    expect(top(firstRow), lessThan(top(duplicateRow)));
    expect(top(duplicateRow), lessThan(top(secondRow)));

    await choose(locals.musicLibraryTitleOrder, 'title:descending');
    await tester.tap(find.byKey(const ValueKey('music-public-playlist-find')));
    await tester.pumpAndSettle();
    await tester.enterText(
        find.byKey(const ValueKey('music-public-playlist-query')), 'song');
    await tester.pumpAndSettle();
    expect(find.text(unrelated.title), findsNothing);
    expect(top(secondRow), lessThan(top(firstRow)));
    expect(top(firstRow), lessThan(top(duplicateRow)));

    await tester.tap(duplicateRow);
    await tester.pumpAndSettle();
    expect(player.calls.single.videos.map((video) => video.videoId),
        [first.videoId, second.videoId, first.videoId, unrelated.videoId]);
    expect(player.calls.single.startIndex, 2);

    final occurrence = player.calls.single.videos[2].queueEntryId;
    await tester.runAsync(() => MusicVisibility.forProfile(db, db.profileId)
        .setHiddenInPlaylist(reference, second.videoId, true));
    await tester.pumpAndSettle();
    expect(secondRow, findsNothing);
    await tester.tap(duplicateRow);
    await tester.pumpAndSettle();
    final filtered = player.calls.last;
    expect(filtered.videos.map((video) => video.videoId),
        [first.videoId, first.videoId, unrelated.videoId]);
    expect(filtered.startIndex, 1);
    expect(filtered.videos[1].queueEntryId, occurrence);
  });

  testWidgets('late artist detail cannot replace a newer search',
      (tester) async {
    catalog.pendingArtist = Completer<MusicArtistPage>();
    await show(tester, screen: const MusicScreen(artistId: 'UCartist'));
    await search(tester, 'second');
    catalog.responses.single.complete([second]);
    await tester.pumpAndSettle();
    catalog.pendingArtist!.complete(const MusicArtistPage(artist: artist));
    await tester.pumpAndSettle();
    expect(find.text('Second song'), findsOneWidget);
    final locals =
        AppLocalizations.of(tester.element(find.byType(MusicScreen)))!;
    expect(find.text(locals.musicArtistEmpty), findsNothing);
  });

  testWidgets(
      'narrow large-text search filters stay reachable without overflow',
      (tester) async {
    tester.view.physicalSize = const Size(320, 900);
    tester.view.devicePixelRatio = 1;
    tester.platformDispatcher.textScaleFactorTestValue = 2;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    addTearDown(tester.platformDispatcher.clearTextScaleFactorTestValue);
    await show(tester);
    await tester.drag(find.byKey(const ValueKey('music-search-filters')),
        const Offset(-600, 0));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Playlists'));
    await tester.pumpAndSettle();
    expect(
        tester
            .widget<ChoiceChip>(find.widgetWithText(ChoiceChip, 'Playlists'))
            .selected,
        isTrue);
    expect(tester.takeException(), isNull);
  });

  testWidgets('TV Select opens only the chosen song from page two of Search',
      (tester) async {
    holdTvPlayerStartup(tester);
    await tester.runAsync(() => settings.saveSetting(
        SettingsValue(musicSongTapQueueScopeSettingName, 'allSongs')));
    await show(tester,
        screen:
            const MusicScreen(initialQuery: 'songs', initialMusicOnly: true));
    catalog.verifiedPageRequests.single.response
        .complete(_page(const [MusicCatalogSongHit(first)]));
    await tester.pumpAndSettle();
    Focus.of(tester.element(find.text('Load more'))).requestFocus();
    await tester.pump();
    await tester.sendKeyEvent(LogicalKeyboardKey.select);
    await tester.pump();
    expect(catalog.verifiedPageRequests.map((request) => request.page), [1, 2]);
    catalog.verifiedPageRequests.last.response
        .complete(_page(const [MusicCatalogSongHit(second)]));
    await tester.pumpAndSettle();
    expect(find.text(first.title), findsOneWidget);

    Focus.of(tester.element(find.text(second.title))).requestFocus();
    await tester.pump();
    await tester.sendKeyEvent(LogicalKeyboardKey.select);
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 400));
    final tvPlayer =
        tester.element(find.byType(Scaffold).last).read<PlayerCubit>();
    expect(tvPlayer, isNot(same(player)));
    expect(tvPlayer.state.videos.map((song) => song.videoId), [second.videoId]);
    await tester.binding.handlePopRoute();
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 450));
    // Restoring TV focus to the second song approaches the next page again.
    expect(catalog.verifiedPageRequests.map((r) => r.page), [1, 2, 3]);
    catalog.verifiedPageRequests.last.response.complete(_page(const []));
    await tester.pumpAndSettle();
    expect(player.musicSelectionFeedback.value, isNull);
    expect(find.text(second.title), findsOneWidget);
  });

  testWidgets('TV directional and Select keys change search kind',
      (tester) async {
    isTv = true;
    await show(tester);
    Focus.of(tester.element(find.text('Songs'))).requestFocus();
    await tester.pump();
    await tester.sendKeyEvent(LogicalKeyboardKey.arrowRight);
    await tester.pump();
    await tester.sendKeyEvent(LogicalKeyboardKey.select);
    await tester.pumpAndSettle();
    expect(
        tester
            .widget<ChoiceChip>(find.widgetWithText(ChoiceChip, 'Albums'))
            .selected,
        isTrue);
    isTv = false;
  });

  testWidgets('TV cold playlist route starts with focus on the search action',
      (tester) async {
    isTv = true;
    addTearDown(() => isTv = false);
    tester.view.physicalSize = const Size(1280, 720);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    await show(tester, screen: const MusicScreen(playlistId: 'PLpublic'));
    await tester.pumpAndSettle();
    final catalogSearch = find.descendant(
        of: find.byKey(const ValueKey('music-search')),
        matching: find.byIcon(Icons.search));
    expect(Focus.of(tester.element(catalogSearch)).hasPrimaryFocus, isTrue);
    expect(tester.testTextInput.isVisible, isFalse);
  });

  testWidgets('TV Up from playlist Play all reaches Resume listening',
      (tester) async {
    isTv = true;
    addTearDown(() => isTv = false);
    tester.view.physicalSize = const Size(1280, 720);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    await tester.runAsync(() => db.saveSetting(SettingsValue(
        playbackSessionSetting,
        PlaybackSession(
                videos: [first.toVideo()],
                currentId: first.videoId,
                seconds: 42,
                audio: true)
            .encode())));
    await show(tester, screen: const MusicScreen(playlistId: 'PLpublic'));
    await tester.pumpAndSettle();
    Focus.of(tester.element(find.text('Play all'))).requestFocus();
    await tester.pump();
    await tester.sendKeyEvent(LogicalKeyboardKey.arrowUp);
    await tester.pumpAndSettle();
    expect(
        Focus.of(tester.element(find.text('Resume listening'))).hasPrimaryFocus,
        isTrue);
    expect(tester.testTextInput.isVisible, isFalse);
  });

  testWidgets('TV playback recovery fits short screens with large text',
      (tester) async {
    isTv = true;
    addTearDown(() => isTv = false);
    tester.view.physicalSize = const Size(568, 230);
    tester.view.devicePixelRatio = 1;
    tester.platformDispatcher.textScaleFactorTestValue = 2;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    addTearDown(tester.platformDispatcher.clearTextScaleFactorTestValue);
    player.retainedOwner = true;
    await player.onProgress(Duration.zero,
        event: const MediaEvent(
            state: MediaState.error,
            value: PlaybackFailureReason.separateMediaHost));
    await show(tester, screen: const Text('Song'));
    unawaited(MusicScreen.playResultSong(
        tester.element(find.text('Song')), first.toVideo()));
    await tester.pumpAndSettle();
    expect(tester.takeException(), isNull);
    expect(find.text('Retry').hitTestable(), findsOneWidget);
    await tester.sendKeyEvent(LogicalKeyboardKey.arrowDown);
    await tester.pumpAndSettle();
    final instances = find.text('Instances');
    expect(Focus.of(tester.element(instances)).hasPrimaryFocus, isTrue);
    expect(instances.hitTestable(), findsOneWidget);

    player.musicSelectionFeedback.value = MusicSelectionStatus(
        MusicSelectionOccurrence(
            source: player,
            id: first.videoId,
            title: first.title,
            entry: first.toVideo()),
        failed: true,
        failure: RecordingPlaybackFailure(
            error: PlaybackFailureReason.separateMediaHost,
            instance: app.state.server,
            reason: PlaybackFailureReason.separateMediaHost,
            stage: RecordingFailureStage.audio));
    await tester.pumpAndSettle();
    expect(tester.takeException(), isNull);
    final retry = find.text('Retry');
    expect(Focus.of(tester.element(retry)).hasPrimaryFocus, isTrue);
    expect(retry.hitTestable(), findsOneWidget);
    final details = find.text('Details');
    await tester.sendKeyEvent(LogicalKeyboardKey.arrowDown);
    await tester.pumpAndSettle();
    expect(Focus.of(tester.element(details)).hasPrimaryFocus, isTrue);
    expect(details.hitTestable(), findsOneWidget);
    await tester.sendKeyEvent(LogicalKeyboardKey.select);
    await tester.pumpAndSettle();
    expect(find.text('Close'), findsOneWidget);
  });

  testWidgets(
      'TV local resume shows progress, then retries a failed folder scan',
      (tester) async {
    isTv = true;
    const channel = MethodChannel('com.github.dvbeckwitt.videre/local_music');
    const tree = 'content://documents/tree/Music';
    const song =
        LocalMusicTrack(uri: '$tree/document/recording', title: 'Recording');
    final scans = <Completer<List<Object?>>>[];
    final platformCalls = <String>[];
    var accessible = true;
    var rejectedAccessChecks = 0;
    var selectingFolder = true;
    final messenger =
        TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
    const audioSession = MethodChannel('com.ryanheise.audio_session');
    messenger.setMockMethodCallHandler(audioSession, (call) async {
      platformCalls.add('audio session ${call.method}');
      return null;
    });
    messenger.setMockMethodCallHandler(channel, (call) async {
      platformCalls.add('local library ${call.method}');
      switch (call.method) {
        case 'getFolder':
        case 'pickFolder':
          return {'uri': tree, 'name': 'Music', 'selectionId': 'current'};
        case 'checkFolderAccess':
          if (!accessible) rejectedAccessChecks++;
          return accessible;
        case 'listMovedFileRepairs':
          return const <String, Object?>{};
        case 'pendingRenames':
          return const <Object?>[];
        case 'listTracks':
          if (selectingFolder) {
            throw PlatformException(code: 'SCAN_INTERRUPTED');
          }
          final scan = Completer<List<Object?>>();
          scans.add(scan);
          return scan.future;
        case 'forgetFolder':
          return null;
        default:
          throw UnsupportedError(call.method);
      }
    });
    addTearDown(() async {
      await LocalMusicLibrary.instance.disable();
      messenger.setMockMethodCallHandler(audioSession, null);
      messenger.setMockMethodCallHandler(channel, null);
      isTv = false;
    });
    // Choose the grant explicitly because an earlier Library search can have
    // initialized the singleton before this fixture installs its native mock.
    // An interrupted first scan leaves the grant usable for the lazy Resume.
    final chosen = await tester.runAsync(() => LocalMusicLibrary.instance
        .chooseFolder()
        .timeout(const Duration(seconds: 3)));
    expect(chosen, isTrue);
    selectingFolder = false;
    expect(LocalMusicLibrary.instance.loaded, isFalse);
    expect(scans, isEmpty);

    Future<void> pumpUntil(bool Function() observed) async {
      await tester.pump();
      for (var attempt = 0; attempt < 10 && !observed(); attempt++) {
        await tester.runAsync(() => Future<void>.delayed(Duration.zero));
        await tester.pump(const Duration(milliseconds: 100));
      }
      expect(observed(), isTrue, reason: 'Platform calls $platformCalls');
    }

    await tester.runAsync(() => db.saveSetting(SettingsValue(
        playbackSessionSetting,
        PlaybackSession(
                offlineIds: [song.playbackId],
                currentId: song.playbackId,
                seconds: 17,
                audio: true,
                localSelectionId: 'current')
            .encode())));
    await show(tester);
    await tester.pump();
    await tester.tap(find.text('Resume listening'));
    await pumpUntil(() => scans.length == 1);
    await tester.pump(const Duration(milliseconds: 400));
    expect(find.byType(CircularProgressIndicator), findsOneWidget);
    expect(find.text('Retry'), findsNothing);
    await tester.runAsync(() async {
      scans.first.complete([]);
      await Future<void>.delayed(Duration.zero);
    });
    await tester.pump();
    expect(find.text('Retry'), findsOneWidget);
    await tester.tap(find.text('Retry'));
    await pumpUntil(() => scans.length == 2);
    expect(find.text('Retry'), findsNothing);
    await tester.runAsync(() async {
      scans.last.completeError(PlatformException(code: 'FOLDER_UNAVAILABLE'));
      await Future<void>.delayed(Duration.zero);
    });
    await tester.pump();
    expect(find.text('Retry'), findsOneWidget);
    accessible = false;
    await tester.tap(find.text('Retry'));
    await pumpUntil(() =>
        rejectedAccessChecks == 1 && find.text('Retry').evaluate().isNotEmpty);
    expect(scans, hasLength(2));
    expect(find.byType(CircularProgressIndicator), findsNothing);
    expect(find.text('Retry'), findsOneWidget);
    await tester.pumpWidget(const SizedBox());
  });

  testWidgets(
      'dormant music resumes its session instead of starting a new queue',
      (tester) async {
    await tester.runAsync(() => db.saveSetting(SettingsValue(
        playbackSessionSetting,
        PlaybackSession(
                videos: [first.toVideo()],
                currentId: first.videoId,
                seconds: 42,
                audio: true)
            .encode())));
    await show(tester);
    expect(find.text('Resume listening'), findsOneWidget);
    await tester.tap(find.text('Resume listening'));
    await tester.pumpAndSettle();
    expect(player.resumes, 1);
    expect(player.resumedFromMusic, isTrue);
    expect(player.calls, isEmpty);
  });

  for (final television in [false, true]) {
    testWidgets(
        '${television ? 'TV Music' : 'Watch with retained Music Search'} progress skips saved queue reads',
        (tester) async {
      if (television) {
        isTv = true;
        addTearDown(() => isTv = false);
        player.retainedOwner = true;
        player.holdSelections = true;
        await show(tester, screen: const MusicScreen(initialQuery: 'songs'));
        catalog.responses.single.complete([first, second]);
        await tester.pumpAndSettle();
        await tester.tap(find.text(first.title));
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 400));
        player.commitSelection(player.calls.single.videos, 0);
        player.pendingSelections.single.complete();
        await tester.runAsync(() => Future<void>.delayed(Duration.zero));
        await tester.pump();
        expect(player.state.currentQueueId, first.videoId);
        expect(find.text(second.title).hitTestable(), findsNothing);
      } else {
        await tester.runAsync(() async {
          await player.close();
          const video = Video(videoId: 'watchclip01');
          player = _Player(
              PlayerState.init([video]).copyWith(
                  currentlyPlaying: video, isAudio: false, isHidden: false),
              settings);
        });
        await show(tester,
            screen: const TickerMode(
                enabled: false, child: MusicScreen(embedded: true)));
      }
      player.savedSessionReads = 0;
      for (var second = 1; second <= 3; second++) {
        await player.onProgress(Duration(seconds: second));
        await tester.pump();
      }
      expect(player.state.position, const Duration(seconds: 3));
      final reads = player.savedSessionReads;
      if (television) {
        await tester.binding.handlePopRoute();
        await tester.pumpAndSettle();
      }
      expect(reads, 0);
    });
  }

  testWidgets('retained Music Search keeps Now playing across progress updates',
      (tester) async {
    player.commitSelection([first.toVideo()], 0, mini: true);
    await show(tester,
        screen: const TickerMode(
            enabled: false, child: MusicScreen(embedded: true)));
    final action = find.byKey(const ValueKey('music-now-playing'));
    final buttons = Set<Widget>.identity()..add(tester.widget(action));
    for (var second = 1; second <= 3; second++) {
      await player.onProgress(Duration(seconds: second));
      await tester.pump();
      buttons.add(tester.widget(action));
    }
    expect(player.state.position, const Duration(seconds: 3));
    expect(buttons, hasLength(1));
  });

  testWidgets('active music opens now playing without resetting position',
      (tester) async {
    await tester.runAsync(() async {
      await player.close();
      player = _Player(
          PlayerState.init([first.toVideo()]).copyWith(
              currentlyPlaying: first.toVideo(),
              isAudio: true,
              isHidden: false,
              position: const Duration(seconds: 42)),
          settings);
    });
    await show(tester);
    expect(find.text('Resume listening'), findsNothing);
    await tester.tap(find.text('Now playing'));
    await tester.pumpAndSettle();
    expect(player.shows, 1);
    expect(player.resumes, 0);
    expect(player.calls, isEmpty);
    expect(player.state.position, const Duration(seconds: 42));
  });

  testWidgets('music resume recognizes the repeated final queue entry',
      (tester) async {
    final repeated = first.toVideo().copyWith(queueEntryId: 'entry-second');
    await tester.runAsync(() => db.saveSetting(SettingsValue(
        playbackSessionSetting,
        PlaybackSession(
            videos: [first.toVideo(), second.toVideo(), repeated],
            currentId: 'entry-second',
            seconds: 42,
            audio: true,
            played: [first.videoId, second.videoId]).encode())));
    await show(tester);
    expect(find.text('Resume listening'), findsOneWidget);
    await tester.tap(find.text('Resume listening'));
    await tester.pumpAndSettle();
    expect(player.resumes, 1);
    expect(player.calls, isEmpty);
    expect(player.savedSession?.currentId, 'entry-second');
  });

  testWidgets(
      'music resume recognizes a repeated saved download by its source ID',
      (tester) async {
    final repeated = '${first.videoId}#1';
    await tester.runAsync(() async {
      await db.upsertDownload(DownloadedVideo(
          videoId: first.videoId,
          title: first.title,
          musicMetadata: first.toVideo().musicMetadata,
          downloadComplete: true,
          audioOnly: true,
          lengthSeconds: 180,
          quality: 'Audio'));
      await db.saveSetting(SettingsValue(
          playbackSessionSetting,
          PlaybackSession(
                  offlineIds: [first.videoId, repeated],
                  currentId: repeated,
                  played: [first.videoId],
                  seconds: 42,
                  audio: true)
              .encode()));
    });
    await show(tester);
    await tester.tap(find.text('Resume listening'));
    await tester.pumpAndSettle();
    expect(player.resumes, 1);
    expect(player.savedSession?.currentId, repeated);
    expect(player.savedSession?.seconds, 42);
    expect(player.calls, isEmpty);
  });

  testWidgets(
      'a deliberately saved video session is not offered as music resume',
      (tester) async {
    await tester.runAsync(() => db.saveSetting(SettingsValue(
        playbackSessionSetting,
        PlaybackSession(
                videos: [first.toVideo()],
                currentId: first.videoId,
                seconds: 42,
                audio: false)
            .encode())));
    await show(tester);
    expect(find.text('Resume listening'), findsNothing);
  });

  for (final complete in [false, true]) {
    testWidgets(
        'offline resume availability requires complete download ($complete)',
        (tester) async {
      await tester.runAsync(() async {
        await db.upsertDownload(DownloadedVideo(
            videoId: first.videoId,
            title: first.title,
            musicMetadata: first.toVideo().musicMetadata,
            downloadComplete: complete,
            audioOnly: true,
            lengthSeconds: 180,
            quality: 'Audio'));
        await db.saveSetting(SettingsValue(
            playbackSessionSetting,
            PlaybackSession(
                    offlineIds: [first.videoId],
                    currentId: first.videoId,
                    seconds: 42,
                    audio: true)
                .encode()));
      });
      await show(tester);
      expect(find.text('Resume listening'),
          complete ? findsOneWidget : findsNothing);
    });
  }
}
