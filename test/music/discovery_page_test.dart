import '../test_player_cubit.dart' show TestMusicRowSelection;
import 'music_recommendation_playability_fixture.dart';
import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:ui' as ui;

import 'package:auto_route/auto_route.dart';
import 'package:cached_network_image/cached_network_image.dart';
import 'package:clipious/playlists/models/playlist_reference.dart';
import 'package:clipious/app/states/app.dart';
import 'package:clipious/content_filter/community_filter.dart';
import 'package:clipious/downloads/models/download_formats.dart';
import 'package:clipious/downloads/models/downloaded_video.dart';
import 'package:clipious/downloads/services/download_storage.dart';
import 'package:clipious/downloads/states/download_manager.dart';
import 'package:clipious/globals.dart';
import 'package:clipious/home/models/db/home_layout.dart';
import 'package:clipious/l10n/generated/app_localizations.dart';
import 'package:clipious/main.dart' show isTv;
import 'package:clipious/music/models/music_card_origin.dart';
import 'package:clipious/music/models/music_catalog_search.dart'
    show MusicCatalogSearchPage, MusicCatalogSongHit;
import 'package:clipious/music/models/music_artist.dart';
import 'package:clipious/music/models/music_artist_page.dart';
import 'package:clipious/music/models/music_chart_preferences.dart';
import 'package:clipious/music/models/music_charts.dart';
import 'package:clipious/music/models/music_collection.dart';
import 'package:clipious/music/models/music_library_entry.dart';
import 'package:clipious/music/models/music_layout.dart';
import 'package:clipious/music/models/music_track.dart';
import 'package:clipious/music/models/on_device_music_entry.dart';
import 'package:clipious/music/services/music_artwork_cache.dart';
import 'package:clipious/music/services/music_catalog_service.dart';
import 'package:clipious/music/services/music_chart_playback.dart';
import 'package:clipious/music/views/components/music_ranked_chart.dart';
import 'package:clipious/music/services/music_chart_providers.dart';
import 'package:clipious/music/services/music_discover_cache.dart';
import 'package:clipious/music/services/music_library_service.dart';
import 'package:clipious/music/services/music_prefetch_network_policy.dart';
import 'package:clipious/music/services/music_recommendation_playability.dart';
import 'package:clipious/music/services/music_starter_artists.dart';
import 'package:clipious/music/services/music_visibility.dart';
import 'package:clipious/music/views/components/music_catalog_cards.dart';
import 'package:clipious/music/views/components/music_home_warm_host.dart';
import 'package:clipious/music/views/components/music_playback_backup_button.dart';
import 'package:clipious/music/views/screens/music_library.dart';
import 'package:clipious/music/views/components/music_song_selection_bar.dart';
import 'package:clipious/music/views/components/music_top_chart.dart';
import 'package:clipious/music/views/screens/music_discovery.dart';
import 'package:clipious/music/views/screens/music.dart';
import 'package:clipious/network/http_request_cancellation.dart';
import 'package:clipious/network/network_proxy.dart';
import 'package:clipious/network/socks_proxy.dart';
import 'package:clipious/offline_subscriptions/models/offline_subscription.dart';
import 'package:clipious/player/models/backend_playback.dart';
import 'package:clipious/player/models/music_startup_priority.dart';
import 'package:clipious/player/states/player.dart';
import 'package:clipious/player/models/playback_session.dart';
import 'package:clipious/podcasts/models/podcast.dart';
import 'package:clipious/podcasts/services/podcast_library_service.dart';
import 'package:clipious/recommendations/recommendation_refresh.dart';
import 'package:clipious/recommendations/recommendation_service.dart';
import 'package:clipious/recommendations/recommendation_snapshot.dart';
import 'package:clipious/router.dart';
import 'package:clipious/service.dart';
import 'package:clipious/settings/models/db/server.dart';
import 'package:clipious/settings/models/db/settings.dart';
import 'package:clipious/settings/models/db/video_filter.dart';
import 'package:clipious/settings/models/errors/invidious_service_error.dart';
import 'package:clipious/settings/states/settings.dart';
import 'package:clipious/settings/views/screens/music_settings.dart';
import 'package:clipious/utils/models/image_object.dart';
import 'package:clipious/utils/sembast_sqflite_database.dart';
import 'package:clipious/utils/views/components/channel_avatar.dart';
import 'package:clipious/videos/models/db/history_video_cache.dart';
import 'package:clipious/videos/models/ided_video.dart';
import 'package:clipious/videos/models/music_metadata.dart';
import 'package:clipious/videos/models/video.dart';
import 'package:clipious/videos/models/watch_video_selection.dart';
import 'package:file/file.dart' as fs;
import 'package:file/memory.dart';
import 'package:flutter/gestures.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_bloc/flutter_bloc.dart';
import 'package:flutter_cache_manager/flutter_cache_manager.dart' as cache;
import 'package:flutter_test/flutter_test.dart';

import '../test_settings_cubit.dart';
import '../podcasts/fake_podcast_player.dart';
import 'support/community_filter_fixture.dart';

const _saved = MusicLibraryEntry(
    kind: MusicLibraryKind.song,
    id: 'savedmusic1',
    title: 'Saved recording',
    subtitle: 'Saved artist');

const _discovered = MusicTrack(
    videoId: 'discover001', title: 'Discovered recording', artists: ['Artist']);

const _genres = ['pop', 'jazz', 'classical', 'electronic'];
const _genreLabels = ['Pop', 'Jazz', 'Classical', 'Electronic'];

class _JazzTrack extends MusicTrack {
  _JazzTrack(int index)
      : super(
            videoId: 'jazzrow${index.toString().padLeft(4, '0')}',
            title: 'Jazz song $index',
            artists: ['Artist $index'],
            durationSeconds: 215,
            playlistIndex: index,
            isListed: true);

  int artistReads = 0;
  @override
  List<String> get artists {
    artistReads++;
    return super.artists;
  }
}

class _RankedChartFixture implements RankedMusicChartProvider {
  _RankedChartFixture(this.provider, this.markets, this.entries,
      {this.held = false, this.edition});

  @override
  final MusicChartProvider provider;
  final Set<String> markets;
  final List<MusicChartEntry> entries;
  final bool held;
  final String? edition;
  final requests = <String>[];
  final replies = <Completer<List<MusicChartEntry>>>[];
  final active = <bool Function()>[];

  @override
  bool supportsMarket(String countryCode) => markets.contains(countryCode);

  @override
  Uri? sourcePage(String countryCode) =>
      Uri.https('chart.example', '/${provider.name}/$countryCode');

  @override
  String? editionLabel(String countryCode) => edition;

  @override
  Future<List<MusicChartEntry>> fetch(String countryCode,
      {int limit = musicChartDefaultLimit,
      required bool Function() isCurrent}) async {
    requests.add(countryCode);
    active.add(isCurrent);
    if (!held) return entries.take(limit).toList();
    final reply = Completer<List<MusicChartEntry>>();
    replies.add(reply);
    return reply.future;
  }
}

class _PublishedAppleChart extends _RankedChartFixture
    implements RankedMusicChartGenreProvider, AppleStoreSongChart {
  _PublishedAppleChart({bool held = false})
      : super(
            MusicChartProvider.appleMusic,
            {'US'},
            const [
              MusicChartEntry(title: 'Overall only', artist: 'Artist', rank: 3),
            ],
            held: held);

  final genres = <String>[];
  bool matchAdditional = false;
  bool includeCollection = false;
  bool emptyGenre = false;
  bool holdGenre = false;
  bool store = false;
  int storeRequests = 0;

  @override
  Uri? storeFeed(String countryCode, String genre) =>
      store ? Uri.https('chart.example', '/store/$countryCode/$genre') : null;

  @override
  Future<List<MusicChartEntry>> fetchStoreSongs(
      String countryCode, String genre,
      {required bool Function() isCurrent}) async {
    expect(isCurrent(), isTrue);
    expect((countryCode, genre), ('US', 'pop'));
    storeRequests++;
    return const [
      MusicChartEntry(
          title: 'Published Pop row',
          artist: 'Artist',
          rank: 1,
          id: '111',
          genres: {'pop'}),
      MusicChartEntry(
          title: 'Store single',
          artist: 'Singer',
          rank: 9,
          id: '112',
          genres: {'pop'}),
    ];
  }

  @override
  Set<String> genresForMarket(String countryCode) =>
      supportsMarket(countryCode) ? {'pop'} : {};

  @override
  Uri? genreSourcePage(String countryCode, String genre) =>
      Uri.https('chart.example', '/$countryCode/$genre');

  @override
  Future<List<MusicChartEntry>> fetchGenre(String countryCode, String genre,
      {int limit = musicChartDefaultLimit,
      required bool Function() isCurrent}) async {
    genres.add('$countryCode/$genre');
    if (emptyGenre) return const [];
    if (holdGenre) {
      final reply = Completer<List<MusicChartEntry>>();
      replies.add(reply);
      return reply.future;
    }
    return [
      const MusicChartEntry(
          title: 'Published Pop row',
          artist: 'Artist',
          rank: 1,
          genres: {'pop'}),
      if (includeCollection) ...const [
        MusicChartEntry(
            title: 'Nonstop House Mix', artist: 'DJ', rank: 2, genres: {'pop'}),
        MusicChartEntry(
            title: 'Evening (Club Mix)',
            artist: 'Artist',
            rank: 3,
            genres: {'pop'}),
      ],
      if (matchAdditional)
        const MusicChartEntry(
            title: 'Matched', artist: 'Artist', rank: 2, genres: {'pop'}),
    ];
  }
}

List<MusicTrack> _genreTracks(String genre) => [
      for (var i = 1; i <= 2; i++)
        MusicTrack(
            videoId: 'genre${_genres.indexOf(genre)}song$i',
            title: '$genre recording $i',
            isListed: true),
    ];

class _App extends Cubit<AppState> implements AppCubit {
  _App()
      : super(AppState(
            0, const Server(url: 'https://music.example'), HomeLayout(),
            profileId: db.profileId));

  Future<void> change(WidgetTester tester, AppState next) async {
    final server = next.server;
    if (server != null &&
        server != state.server &&
        server.profileId == next.profileId) {
      await tester.runAsync(() => db.upsertServer(server));
    }
    emit(next);
  }

  @override
  dynamic noSuchMethod(Invocation invocation) => throw UnimplementedError();
}

class _FollowedMusic extends Service {
  int reads = 0;
  List<int>? batch;

  @override
  Future<List<Video>> getVideoRecommendationCandidates({
    required Server server,
    required Future<void> Function() beforeRequest,
    String? query,
    String? channelId,
    int page = 1,
  }) async {
    await beforeRequest();
    reads++;
    return [
      for (final index in batch ?? [reads])
        Video(
            videoId: 'followed00$index',
            title: 'Upload $index',
            authorId: channelId),
    ];
  }
}

class _IncompleteMusicDetails extends Service {
  int reads = 0;

  @override
  Future<Video> getMusicRecommendationMetadata(String videoId,
      {required Server serverOverride,
      required bool Function() isCurrent}) async {
    reads++;
    return Video(
        videoId: videoId,
        isListed: true,
        lengthSeconds: 0,
        formatStreams: const [],
        adaptiveFormats: const [],
        dashUrl: '${serverOverride.url}/api/manifest/dash/id/$videoId');
  }
}

class _Catalog extends MusicCatalogService {
  bool publishedGenres = false;
  @override
  Map<String, String> genreChartsForMarket(String market) =>
      publishedGenres && market == 'US' ? usMusicGenreCharts : const {};

  @override
  Future<List<MusicTrack>> getSubscriptionSongs(Iterable<Video> uploads,
          {required Server expectedServer, bool Function()? isCurrent}) async =>
      [
        for (final song in uploads)
          MusicTrack(
              videoId: song.videoId,
              title: song.title!,
              uploaderChannelId: song.authorId,
              artists: const ['Followed artist']),
      ];

  int trendingCalls = 0;
  int searchCalls = 0;
  int discoveryCalls = 0;
  final morePages = <int>[];
  int Function(List<MusicTrack>)? discoverySlots;
  int Function(List<MusicTrack>)? moreSlots;
  final moreInterests = <String?>[];
  final moreExclusions = <Set<String>>[];
  final moreGuards = <bool Function()>[];
  late void Function(InvidiousServiceError) moreFailure;
  Future<List<MusicTrack>> Function(
      int page, void Function(List<MusicTrack>) publish)? more;
  bool holdDiscovery = false;
  final discoveries = <Completer<List<MusicTrack>>>[];
  final discoveryFailures = <void Function(InvidiousServiceError)?>[];
  final discoveryGuards = <bool Function()?>[];
  final discoveryPartials = <void Function(List<MusicTrack>)?>[];
  final discoveryArtists = <String?>[];
  final interestQueries = <String>[];
  final interestPages = <int>[];
  final interestExclusions = <Set<String>>[];
  final interestGuards = <bool Function()?>[];
  final interestPartials = <void Function(List<MusicTrack>)?>[];
  final interestResponses = <Completer<List<MusicTrack>>>[];
  final discoveryExclusions = <Set<String>>[];
  final relatedSeeds = <List<String>>[];
  final relatedGuards = <bool Function()?>[];
  final relatedResponses = <Completer<List<MusicTrack>>>[];
  bool holdGenres = false;
  bool useGenreTracks = false;
  final genres = <String>[];
  final genreGuards = <bool Function()?>[];
  final genreFailures = <void Function(InvidiousServiceError)?>[];
  final genreResponses = <Completer<List<MusicTrack>>>[];
  final openedGenres = <String>[];
  final collectionGuards = <bool Function()>[];
  final collectionPartials = <void Function(List<MusicTrack>)?>[];
  List<MusicTrack> genreCollection = [];
  Completer<void>? finishGenreCollection;
  final chartRequests = <String>[];
  final chartGuards = <bool Function()?>[];
  void Function(List<MusicTrack>)? chartPartial;
  Completer<List<MusicTrack>>? chartResponse;
  List<MusicTrack>? chartTracks;
  final chartRecordingMatches = <String, List<MusicTrack>>{};
  final chartRecordingHolds = <String, Completer<List<MusicTrack>>>{};
  final chartRecordingQueries = <String>[];
  Object? chartFailure;
  final artistReleaseRequests = <String>[];
  Future<MusicArtistReleases> Function(String)? loadReleases;
  final releasePages = <String, MusicArtistReleases>{};
  final artistReleases = <String, MusicArtistReleases>{};
  final artistQueries = <String>[];
  final artistResults = <String, List<MusicArtist>>{};
  final pendingArtistSearches = <String, Completer<List<MusicArtist>>>{};

  @override
  Future<List<MusicTrack>> getChartSongs(String playlistId,
      {bool Function()? isCurrent,
      void Function(List<MusicTrack>)? onPartialResults}) async {
    chartRequests.add(playlistId);
    chartGuards.add(isCurrent);
    chartPartial = onPartialResults;
    if (chartFailure case final error?) throw error;
    if (chartResponse case final pending?) return pending.future;
    return chartTracks ?? (throw const MusicCatalogUnsupported());
  }

  @override
  Future<MusicCatalogSearchPage> searchVerifiedSongsPage(String query, int page,
      {bool Function()? isCurrent}) async {
    chartRecordingQueries.add(query);
    final held = chartRecordingHolds[query];
    final matches = held == null
        ? chartRecordingMatches[query] ?? const []
        : await held.future;
    return MusicCatalogSearchPage(
        hits: matches.map(MusicCatalogSongHit.new).toList(),
        rawKeys: matches.map((track) => track.videoId).toList());
  }

  @override
  Future<MusicArtistReleases> getArtistReleases(String id,
      {String? continuation,
      Server? expectedServer,
      bool Function()? isCurrent}) async {
    artistReleaseRequests.add(id);
    if (loadReleases case final load?) return load(id);
    if (continuation != null) return releasePages[continuation]!;
    return artistReleases[id] ?? const MusicArtistReleases();
  }

  @override
  Future<List<MusicTrack>> getGenreSongs(String genre,
      {bool Function()? isCurrent,
      void Function(InvidiousServiceError)? onInstanceFailure}) {
    genres.add(genre);
    genreGuards.add(isCurrent);
    genreFailures.add(onInstanceFailure);
    if (!holdGenres) {
      return Future.value(useGenreTracks ? _genreTracks(genre) : []);
    }
    final response = Completer<List<MusicTrack>>();
    genreResponses.add(response);
    return response.future;
  }

  @override
  Future<List<MusicTrack>> getGenreCollection(String genre,
      {required bool Function() isCurrent,
      MusicGenreContinuation? continuation,
      Future<List<MusicTrack>> Function(List<MusicTrack>)? filterBatch,
      int Function(Iterable<MusicTrack>)? countSlots,
      void Function(List<MusicTrack>)? onPartialResults}) async {
    openedGenres.add(genre);
    collectionGuards.add(isCurrent);
    collectionPartials.add(onPartialResults);
    final result = <MusicTrack>[];
    if (genreCollection.isEmpty) await finishGenreCollection?.future;
    for (var i = 0; i < genreCollection.length; i += 8) {
      if (!isCurrent()) break;
      final batch = genreCollection.skip(i).take(8).toList();
      result.addAll(filterBatch == null ? batch : await filterBatch(batch));
      if (!isCurrent()) break;
      onPartialResults?.call(List.unmodifiable(result));
      if ((countSlots?.call(result) ?? result.length) >=
          musicGenreCollectionLimit) {
        break;
      }
      if (i == 0) await finishGenreCollection?.future;
    }
    return result;
  }

  @override
  Future<List<MusicTrack>> getRelatedSongs(Iterable<String> seedIds,
      {bool Function()? isCurrent}) {
    relatedSeeds.add(seedIds.toList());
    relatedGuards.add(isCurrent);
    final response = Completer<List<MusicTrack>>();
    relatedResponses.add(response);
    return response.future;
  }

  bool discoveryIncludedPlaybackWindow = false;

  @override
  Future<List<MusicTrack>> getMoreDiscoverySongs({
    String? artist,
    String? interest,
    required int page,
    int Function(List<MusicTrack>)? gridSlotsNeeded,
    required Set<String> excludeVideoIds,
    required bool Function() isCurrent,
    required void Function(int) onNextPage,
    required void Function(InvidiousServiceError) onInstanceFailure,
    required void Function(List<MusicTrack>) onPartialResults,
  }) async {
    final fetch = more;
    if (fetch == null) throw const MusicCatalogUnsupported();
    morePages.add(page);
    moreSlots = gridSlotsNeeded;
    moreGuards.add(isCurrent);
    moreFailure = onInstanceFailure;
    moreInterests.add(interest);
    moreExclusions.add(excludeVideoIds);
    final songs = await fetch(page, onPartialResults);
    if (isCurrent()) onNextPage(songs.isEmpty ? 1 : page + 1);
    return songs;
  }

  @override
  Future<List<MusicTrack>> getDiscoverySongs(
      {String? artist,
      Set<String> excludeVideoIds = const {},
      bool includePlaybackWindow = false,
      int Function(List<MusicTrack>)? gridSlotsNeeded,
      bool Function()? isCurrent,
      void Function(InvidiousServiceError)? onInstanceFailure,
      void Function(List<MusicTrack>)? onPartialResults}) {
    discoveryCalls++;
    discoverySlots = gridSlotsNeeded;
    discoveryIncludedPlaybackWindow = includePlaybackWindow;
    discoveryFailures.add(onInstanceFailure);
    discoveryGuards.add(isCurrent);
    discoveryPartials.add(onPartialResults);
    discoveryArtists.add(artist);
    discoveryExclusions.add(excludeVideoIds);
    if (!holdDiscovery) return Future.value([]);
    final response = Completer<List<MusicTrack>>();
    discoveries.add(response);
    return response.future;
  }

  @override
  Future<List<MusicTrack>> getInterestSongs(String interest,
      {int page = 1,
      void Function(int)? onNextPage,
      Set<String> excludeVideoIds = const {},
      bool includePlaybackWindow = false,
      int Function(List<MusicTrack>)? gridSlotsNeeded,
      bool Function()? isCurrent,
      void Function(InvidiousServiceError)? onInstanceFailure,
      void Function(List<MusicTrack>)? onPartialResults}) {
    interestQueries.add(interest);
    interestPages.add(page);
    interestExclusions.add(excludeVideoIds);
    interestGuards.add(isCurrent);
    interestPartials.add(onPartialResults);
    final response = Completer<List<MusicTrack>>();
    interestResponses.add(response);
    return response.future.then((tracks) {
      onNextPage?.call(tracks.isEmpty ? 1 : page + 1);
      return tracks
          .where((track) => !excludeVideoIds.contains(track.videoId))
          .toList();
    });
  }

  @override
  Future<List<MusicTrack>> getTrendingSongs() async {
    trendingCalls++;
    throw StateError('Home must not request the unsupported music feed.');
  }

  @override
  Future<List<MusicTrack>> searchSongs(String query) async {
    searchCalls++;
    return [];
  }

  @override
  Future<List<MusicArtist>> searchArtists(String query) async {
    artistQueries.add(query);
    if (pendingArtistSearches[query] case final pending?) return pending.future;
    return artistResults[query] ?? const [];
  }
}

class _StarterArtistArtworkCache extends Fake
    implements MusicArtworkCache, cache.BaseCacheManager {
  _StarterArtistArtworkCache(this.image);

  final fs.File? image;
  final requests = <String>[];

  @override
  void trackProfile(String profile) {}

  @override
  cache.BaseCacheManager catalogManager(String profileId) => this;

  @override
  Stream<cache.FileResponse> getFileStream(String url,
      {String? key, Map<String, String>? headers, bool withProgress = false}) {
    requests.add(url);
    final file = image;
    if (file == null) {
      return Stream.error(
          cache.HttpExceptionWithStatus(404, 'No test artwork'));
    }
    return Stream.value(
        cache.FileInfo(file, cache.FileSource.Cache, DateTime.utc(2100), url));
  }
}

class _HomePodcastPlayer extends FakePodcastPlayer {
  @override
  Future<void> playEpisode(
      {required PodcastEpisode episode,
      required String feedTitle,
      required String profileId,
      String? localPath}) async {
    this.episode = episode;
    this.feedTitle = feedTitle;
  }
}

class _Player extends Cubit<PlayerState>
    with TestMusicRowSelection
    implements PlayerCubit {
  _Player() : super(PlayerState.init(null));

  int discoveryPlayers = 0;
  int releasedPlayers = 0;

  @override
  MusicPrefetchNetworkPolicy get musicPrefetchNetworkPolicy =>
      MusicPrefetchNetworkPolicy.instance;

  @override
  bool get isMusicPlaybackLoading => false;

  @override
  VoidCallback? prepareDiscoveryPlayer() {
    discoveryPlayers++;
    return () => releasedPlayers++;
  }

  @override
  final podcasts = _HomePodcastPlayer();

  @override
  int get playlistGeneration => 0;

  @override
  int get musicSelectionRequestRevision => plays.length;

  @override
  PlaybackSession? get savedSession => null;

  @override
  bool canAddMusicRequest(IdedVideo entry) => false;

  @override
  bool canPlayVideoOnInstance(Video video) => false;

  final plays =
      <({List<String> ids, int? startIndex, bool? audio, bool fromMusic})>[];

  final offlinePlays = <List<OnDeviceMusicEntry>>[];

  @override
  Future<void> playMusicResultSong(Video song,
      {Duration? startAt,
      String? queueTitle,
      MusicCardOrigin? cardOrigin,
      bool Function()? isCurrent}) async {
    if (isCurrent?.call() == false) return;
    await playVideo([song],
        startAt: startAt,
        startIndex: 0,
        queueTitle: queueTitle,
        audio: true,
        fromMusic: true);
  }

  @override
  Future<void> playOnDeviceResultSong(OnDeviceMusicEntry song,
          {String? queueTitle, bool Function()? isCurrent}) =>
      playOnDeviceMusic([song], queueTitle: queueTitle, isCurrent: isCurrent);

  @override
  final musicSelectionFailureRevision = ValueNotifier(0);

  MusicCardOrigin? cardOrigin;
  int cardToggles = 0;

  void setCardPlaying(MusicCardOrigin origin) {
    cardOrigin = origin;
    emit(state.copyWith(isPlaying: true));
  }

  @override
  bool? musicCardPlaying(MusicCardOrigin origin) =>
      cardOrigin == origin ? state.isPlaying : null;

  @override
  bool toggleMusicCard(MusicCardOrigin origin) {
    if (cardOrigin != origin) return false;
    cardToggles++;
    emit(state.copyWith(isPlaying: !state.isPlaying));
    return true;
  }

  @override
  Future<void> playMusicFromCard(List<Video> videos,
          {required MusicCardOrigin origin,
          Duration? startAt,
          int? startIndex,
          String? queueTitle,
          PlaylistReference? recommendationSource,
          bool songTap = false,
          bool collectionDetail = false}) =>
      playVideo(videos,
          audio: true,
          startAt: startAt,
          startIndex: startIndex,
          queueTitle: queueTitle,
          recommendationSource: recommendationSource,
          songTap: songTap,
          collectionDetail: collectionDetail,
          fromMusic: true);

  void setAudioPlayer({required bool minimized}) =>
      emit(state.copyWith(isAudio: true, isHidden: false, isMini: minimized));

  @override
  Future<void> playOnDeviceMusic(List<OnDeviceMusicEntry> tracks,
      {int startIndex = 0,
      String? queueTitle,
      bool songTap = false,
      bool collectionDetail = false,
      bool retainQueueOrder = false,
      bool Function()? isCurrent}) async {
    if (isCurrent?.call() != false) offlinePlays.add(tracks);
  }

  @override
  Future<void> playVideo(List<Video> videos,
      {bool? audio,
      Duration? startAt,
      bool? playing,
      int? startIndex,
      String? queueTitle,
      PlaylistReference? recommendationSource,
      bool fromMusic = false,
      bool songTap = false,
      bool collectionDetail = false}) async {
    plays.add((
      ids: videos.map((video) => video.videoId).toList(),
      startIndex: startIndex,
      audio: audio,
      fromMusic: fromMusic,
    ));
  }

  @override
  Future<void> close() async {
    podcasts.dispose();
    musicSelectionFailureRevision.dispose();
    await super.close();
  }

  @override
  dynamic noSuchMethod(Invocation invocation) => throw UnimplementedError();
}

class _Downloads extends Cubit<DownloadManagerState>
    implements DownloadManagerCubit {
  _Downloads() : super(const DownloadManagerState());

  final _changes = ValueNotifier(0);

  @override
  Listenable get discoveryOfflineChanges => _changes;

  final selections = <String, List<String>>{};
  final automatic = <String>{};
  final requests = <({String profileId, List<String> ids})>[];
  List<MusicFileProbe> readable = [];

  @override
  List<String> offlineDiscoveryIds(String profileId) =>
      selections[profileId] ?? const [];

  @override
  Future<bool> setOfflineDiscovery(String profileId, Iterable<Video> songs,
      {bool automatic = false}) async {
    final ids = songs.map((song) => song.videoId).toList();
    requests.add((profileId: profileId, ids: ids));
    selections[profileId] = ids;
    _changes.value++;
    return true;
  }

  @override
  OfflineDiscoveryStatus offlineDiscoveryStatus(String profileId) => (
        automatic: automatic.contains(profileId),
        refreshing: false,
        waitingForWifi: false,
        lastRefresh: null,
        spaceNeededBytes: null,
        failed: false,
      );

  @override
  Future<bool> setAutomaticOfflineDiscovery(
      String profileId, bool enabled) async {
    if (enabled) {
      automatic.add(profileId);
    } else {
      automatic.remove(profileId);
    }
    _changes.value++;
    return true;
  }

  @override
  Future<int?> offlineDiscoveryBudget() async => 128 * 1024 * 1024;

  @override
  Future<List<MusicFileProbe>> probeOfflineDiscovery(String profileId) async =>
      readable.where((file) => file.download.profileId == profileId).toList();

  void report(List<DownloadedVideo> rows, {required bool waitingForWifi}) {
    emit(state.copyWith(
        videos: rows,
        wifiOnly: waitingForWifi,
        waitingForWifi: waitingForWifi));
  }

  @override
  Future<void> close() async {
    _changes.dispose();
    await super.close();
  }

  @override
  dynamic noSuchMethod(Invocation invocation) => throw UnimplementedError();
}

class _ReturningPlaylistCatalog extends MusicCatalogService {
  final MusicCollection preview;
  final response = Completer<MusicCollection>();

  _ReturningPlaylistCatalog(this.preview);

  @override
  Future<MusicCollection> getPublicPlaylistWithPreview(String id,
      {required void Function(MusicCollection, Duration) onPreview,
      required void Function(MusicCollection) onProgress,
      required bool Function() isCurrent}) {
    expect(isCurrent(), isTrue);
    expect(id, preview.id);
    onPreview(preview, const Duration(seconds: 2));
    return response.future;
  }
}

class _Router extends AppRouter {
  PageRouteInfo? pushed;
  Future<void> Function()? openPlayer;

  _Router() : super(hasServer: true);

  @override
  Future<T?> push<T extends Object?>(PageRouteInfo route,
      {OnNavigationFailure? onFailure}) async {
    pushed = route;
    await openPlayer?.call();
    return null;
  }
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  late MusicCatalogService previousCatalog;
  late _Catalog catalog;
  late MusicLibraryService library;
  late _App app;
  late _Player player;
  late _Router router;
  late int searches;
  late int libraryVisits;

  setUp(() async {
    // Widget tests have no native recommendation plugin. Model its explicit
    // unavailable response instead of leaving an unanswered platform message.
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(const MethodChannel('videre/recommendations'),
            (_) async => throw MissingPluginException());
    db = await SembastSqfDb.createInMemory();
    usePlayableMusicFixtures(db);
    await NetworkProxy.instance.initialize(saved: '{}', configureNative: false);
    library = MusicLibraryService.forProfile(db, db.profileId);
    previousCatalog = musicCatalogService;
    musicCatalogService = catalog = _Catalog();
    app = _App();
    await db.upsertServer(app.state.server!);
    player = _Player();
    router = _Router();
    searches = 0;
    libraryVisits = 0;
  });

  tearDown(() async {
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(
            const MethodChannel('videre/recommendations'), null);
    musicCatalogService = previousCatalog;
    await NetworkProxy.instance.initialize(saved: '{}', configureNative: false);
    await app.close();
    await player.close();
    await db.close();
    router.dispose();
  });

  Future<void> show(WidgetTester tester,
      {double textScale = 1,
      bool active = true,
      bool settle = true,
      Widget? screen,
      MusicChartProviders? chartProviders,
      SettingsCubit? settings,
      DownloadManagerCubit? downloads,
      MusicArtworkCache? artworkCache}) async {
    await tester.pumpWidget(MultiBlocProvider(
      providers: [
        BlocProvider<AppCubit>.value(value: app),
        BlocProvider<PlayerCubit>.value(value: player),
        if (settings != null)
          BlocProvider<SettingsCubit>.value(value: settings),
        if (downloads != null)
          BlocProvider<DownloadManagerCubit>.value(value: downloads),
        RepositoryProvider<MusicArtworkCache>.value(
            value: artworkCache ?? _StarterArtistArtworkCache(null)),
      ],
      child: MaterialApp(
        localizationsDelegates: AppLocalizations.localizationsDelegates,
        supportedLocales: AppLocalizations.supportedLocales,
        builder: (context, child) => MediaQuery(
          data: MediaQuery.of(context).copyWith(
            textScaler: TextScaler.linear(textScale),
          ),
          child:
              StackRouterScope(controller: router, stateHash: 0, child: child!),
        ),
        home: Scaffold(
          body: TickerMode(
            enabled: active,
            child: screen ??
                MusicHomePage(
                  onSearch: () => searches++,
                  onLibrary: () => libraryVisits++,
                  chartProviders: chartProviders,
                ),
          ),
        ),
      ),
    ));
    if (settle) {
      await tester.pumpAndSettle();
    } else {
      await tester.pump();
    }
  }

  Future<void> selectFilter(WidgetTester tester, String filter) async {
    final choice = find.byKey(ValueKey('music-home-filter-$filter'));
    await tester.ensureVisible(choice);
    await tester.tap(choice);
    await tester.pumpAndSettle();
  }

  Future<void> chooseChartSource(
      WidgetTester tester, MusicChartProvider provider,
      {bool settle = true}) async {
    final source = find.byKey(ValueKey('music-chart-source-${provider.name}'));
    await tester.ensureVisible(source);
    await tester.tap(source);
    if (settle) {
      await tester.pumpAndSettle();
    } else {
      await tester.pump();
    }
  }

  Finder chartGenre(String label) => find.descendant(
      of: find.byKey(const ValueKey('music-home-chart-genres')),
      matching: find.text(label));
  Finder chartScroll() => find
      .descendant(
          of: find.byKey(const PageStorageKey('music-home')),
          matching: find.byType(Scrollable))
      .first;
  Finder collectionScroll() => find
      .descendant(
          of: find.byType(CustomScrollView).last,
          matching: find.byType(Scrollable))
      .first;

  Future<void> expectLastRowAfterResize(
      WidgetTester tester, Finder scroll, String title) async {
    final song = find.text(title);
    await tester.scrollUntilVisible(song, 450, scrollable: scroll);
    await tester.pumpAndSettle();
    ScrollPosition position() => tester.state<ScrollableState>(scroll).position;
    position().jumpTo(position().maxScrollExtent);
    await tester.pumpAndSettle();
    final screen = tester.view.physicalSize;
    addTearDown(tester.view.resetPhysicalSize);
    tester.view.physicalSize = Size(screen.width, screen.height + 72);
    await tester.pumpAndSettle();
    tester.view.physicalSize = screen;
    await tester.pumpAndSettle();
    expect(position().extentAfter, closeTo(0, 1));
    expect(song.hitTestable(), findsOneWidget);
    expect(tester.getBottomLeft(song).dy,
        lessThan(tester.getBottomLeft(scroll).dy));
  }

  int? stockChartSize(WidgetTester tester) => tester
      .widget<SliverList>(find.byKey(const ValueKey('music-home-chart')))
      .delegate
      .estimatedChildCount;

  Future<void> chooseChartGenre(WidgetTester tester, String genre,
      {bool settle = true}) async {
    final filter = find.byKey(const ValueKey('music-home-chart-genres'));
    await tester.ensureVisible(filter);
    await tester.tap(filter);
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 250));
    final choice = find.byKey(ValueKey('music-chart-genre-$genre'));
    await tester.ensureVisible(choice);
    await tester.tap(choice);
    if (settle) {
      await tester.pumpAndSettle();
    } else {
      await tester.pump();
    }
  }

  Future<void> waitForMusicState(WidgetTester tester, bool Function() ready,
      {bool settle = true, Duration? step}) async {
    // Verification links the widget scheduler to asynchronous profile reads.
    // Pump both while waiting, then let the verified rows finish rendering.
    final deadline = Stopwatch()..start();
    while (!ready() && deadline.elapsed < const Duration(seconds: 3)) {
      await tester.pump(step);
      await tester.runAsync(
          () => Future<void>.delayed(const Duration(milliseconds: 10)));
    }
    expect(ready(), isTrue);
    if (settle) {
      await tester.pumpAndSettle();
    } else {
      await tester.pump();
    }
  }

  void expectSongQueue(List<String> ids, int selected) {
    final args = router.pushed!.args as MusicRouteArgs;
    expect(args.videoId, ids[selected]);
    expect(args.queue.map((video) => video.videoId), ids);
    expect(args.startIndex, selected);
  }

  Future<void> switchDiscoveryProfile(WidgetTester tester) async {
    final server = (await tester.runAsync(() async {
      final profile = await db.createProfile('Second');
      await db.useProfile(profile.id);
      return Server(
          url: 'https://second.example', profileId: profile.id, inUse: true);
    }))!;
    await app.change(tester,
        app.state.copyWith(profileId: server.profileId, server: server));
  }

  testWidgets(
      'Music interests replace the visible discovery query and cancel stale results',
      (tester) async {
    final engine = RecommendationService.forProfile(db, db.profileId);
    await tester.runAsync(() async {
      await engine.setInterests(RecommendationDomain.video,
          explicitInterests: ['mountaineering']);
      await engine.setInterests(RecommendationDomain.music,
          explicitInterests: ['jazz piano'],
          subscriptionInterests: ['synthwave']);
    });
    await show(tester, settle: false);
    await tester.pump();
    expect(find.byKey(const ValueKey('music-home-edit-interests')),
        findsOneWidget);
    expect(catalog.interestQueries, ['jazz piano']);
    expect(catalog.discoveryCalls, 0);
    await tester.runAsync(() =>
        engine.setInterests(RecommendationDomain.music, explicitInterests: []));
    expect(catalog.interestGuards.first!(), isFalse);
    await tester.pump();
    await tester.pump();
    expect(catalog.interestQueries, ['jazz piano', 'synthwave']);
    catalog.interestResponses.first.complete(const [_discovered]);
    catalog.interestResponses.last.complete(const [
      MusicTrack(
          videoId: 'synthwave01',
          title: 'Synthwave recording',
          artists: ['Neon'])
    ]);
    await tester.pumpAndSettle();
    expect(find.text('Synthwave recording'), findsOneWidget);
    expect(find.text(_discovered.title), findsNothing);
    await tester.runAsync(
        () => engine.setLearningEnabled(RecommendationDomain.music, false));
    await tester.pumpAndSettle();
    expect(catalog.interestQueries, ['jazz piano', 'synthwave']);
    expect(catalog.discoveryCalls, 1);
    expect(find.text('Synthwave recording'), findsNothing);
    await tester.runAsync(
        () => engine.setLearningEnabled(RecommendationDomain.music, true));
    await tester.pump();
    await tester.pump();
    expect(catalog.interestQueries, ['jazz piano', 'synthwave', 'synthwave']);
    expect(catalog.interestPages, [1, 1, 1]);
    expect(catalog.interestGuards.first!(), isFalse);
    expect(catalog.interestGuards.last!(), isTrue);
    catalog.interestResponses.last.complete(const [_discovered]);
    await tester.pumpAndSettle();
    expect(find.text(_discovered.title), findsOneWidget);
  });

  for (final reset in [false, true]) {
    testWidgets(
        'Music discovery rejects stale interests during a queued ${reset ? 'reset' : 'pause'}',
        (tester) async {
      const domain = RecommendationDomain.music;
      const interest = 'jazz piano';
      final engine = RecommendationService.forProfile(db, db.profileId);
      await tester.runAsync(
          () => engine.setInterests(domain, explicitInterests: [interest]));
      await show(tester, settle: false);
      await tester.pump();
      expect(catalog.interestQueries, [interest]);
      expect(catalog.interestGuards.single!(), isTrue);

      late Completer<void> release;
      late Future<RecommendationResult<MusicTrack>> rank;
      late Future<void> change;
      await tester.runAsync(() async {
        final entered = Completer<void>();
        release = Completer<void>();
        addTearDown(() {
          if (!release.isCompleted) release.complete();
        });
        TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
            .setMockMethodCallHandler(
                const MethodChannel('videre/recommendations'), (call) async {
          if ((call.arguments as Map)['surface'] == 'test') {
            entered.complete();
            await release.future;
          }
          throw MissingPluginException();
        });
        rank = engine.rankMusic(const [_discovered], surface: 'test');
        await entered.future.timeout(const Duration(seconds: 5));
        change = reset
            ? engine.reset(domain)
            : engine.setLearningEnabled(domain, false);
      });

      expect(catalog.interestGuards.single!(), isFalse);
      await show(tester, settle: false);
      await tester.pump();
      expect(catalog.interestQueries, [interest]);
      expect(catalog.discoveryCalls, greaterThan(0));
      catalog.interestResponses.single.complete(const [_discovered]);
      await tester.pump();
      expect(find.text(_discovered.title), findsNothing);

      await tester.runAsync(() async {
        release.complete();
        await rank.timeout(const Duration(seconds: 5));
        await change.timeout(const Duration(seconds: 5));
      });
      await tester.pump();
      await tester.pump();
      expect(catalog.interestQueries, [interest]);
      expect(find.text(_discovered.title), findsNothing);
      expect(engine.learningEnabled(domain), reset);
      await tester.pumpWidget(const SizedBox.shrink());
    });
  }

  Finder starterControl(String name) => find.byKey(ValueKey(name));

  Finder artistResult(String id) =>
      starterControl('music-starter-artist-result-$id');

  final starterInput = starterControl('music-starter-artist-input');
  final starterSave = starterControl('music-starter-artists-save');

  Future<void> openStarterArtists(WidgetTester tester,
      {String entry = 'music-starter-artists-edit'}) async {
    final edit = starterControl(entry);
    await tester.ensureVisible(edit);
    await tester.tap(edit);
    await tester.pumpAndSettle();
    expect(starterControl('music-starter-artists-dialog'), findsOneWidget);
  }

  Future<void> typeStarterQuery(WidgetTester tester, String query) async {
    await tester.enterText(starterInput, query);
    await tester.pump(const Duration(milliseconds: 350));
  }

  testWidgets('an expired public playlist preview cannot authorize actions',
      (tester) async {
    const id = 'PLtest_music';
    const cachedTitle = 'Previously loaded playlist';
    const songTitle = 'Previously loaded song';
    final returning = _ReturningPlaylistCatalog(MusicCollection(
      id: id,
      title: cachedTitle,
      isListed: true,
      tracks: const [
        MusicTrack(videoId: 'dQw4w9WgXcQ', title: songTitle, isListed: true),
      ],
    ));
    musicCatalogService = returning;
    final settings = TestSettingsCubit(SettingsState.init(), app);
    addTearDown(settings.close);

    await show(tester,
        settings: settings,
        settle: false,
        screen: const MusicScreen(playlistId: id, publicPlaylist: true));
    await tester.pump();
    expect(find.text(cachedTitle), findsOneWidget);
    final row = find.widgetWithText(ListTile, songTitle);
    expect(tester.widget<ListTile>(row).onTap, isNull);
    expect(find.byKey(const ValueKey('music-play-all')), findsNothing);

    await tester.pump(const Duration(seconds: 2));
    expect(find.text(cachedTitle), findsNothing);
    expect(row, findsNothing);
    returning.response.completeError(const MusicPlaylistAccessChanged());
    await tester.pumpAndSettle();
    expect(find.text(cachedTitle), findsNothing);
    expect(find.text('Retry'), findsOneWidget);
  });

  Future<_StarterArtistArtworkCache> testArtwork(WidgetTester tester) async =>
      (await tester.runAsync(() async {
        final recorder = ui.PictureRecorder();
        ui.Canvas(recorder)
            .drawColor(const Color(0xff14865e), ui.BlendMode.src);
        final picture = recorder.endRecording();
        final image = await picture.toImage(8, 8);
        final bytes = await image.toByteData(format: ui.ImageByteFormat.png);
        image.dispose();
        picture.dispose();
        return _StarterArtistArtworkCache(
            MemoryFileSystem.test().file('starter-artist.png')
              ..writeAsBytesSync(bytes!.buffer.asUint8List()));
      }))!;

  testWidgets('Chart artwork repairs a missing frame on the YouTube genre row',
      (tester) async {
    final artwork = await testArtwork(tester);
    await show(tester,
        artworkCache: artwork,
        screen: ListView(children: [
          for (final track in const [
            MusicTrack(
                videoId: 'publicyt001', title: 'Published', isListed: true),
            MusicTrack(
                videoId: 'privateyt01', title: 'Private', isListed: false),
            MusicTrack(
                videoId: 'invalid!bad', title: 'Malformed', isListed: true),
          ])
            MusicTopChartTrack(
                track: track,
                cardOrigin: (
                  surface: MusicCardSurface.chart,
                  collectionId: 'youtube:genre',
                  entryId: track.videoId
                ),
                onOpen: () {},
                onSelect: () {},
                trailing: const SizedBox.shrink()),
        ]));
    expect(artwork.requests,
        ['https://music.example/vi/publicyt001/hqdefault.jpg']);
  });

  testWidgets(
      'Chart artwork recovers a missing public still on the Music instance',
      (tester) async {
    final artwork = await testArtwork(tester);
    await show(tester,
        artworkCache: artwork,
        screen: MusicRankedChartRows(
            entries: const [
              MusicChartEntry(
                  id: 'publicrow01',
                  title: 'Public',
                  artist: 'Artist',
                  rank: 1),
              MusicChartEntry(
                  id: 'privaterow1',
                  title: 'Private',
                  artist: 'Artist',
                  rank: 2),
            ],
            catalogRecordings: {
              'publicrow01': const MusicTrack(
                      videoId: 'publicrow01',
                      title: 'Public',
                      artists: ['Artist'],
                      isListed: true)
                  .toVideo(),
              'privaterow1': const MusicTrack(
                      videoId: 'privaterow1',
                      title: 'Private',
                      artists: ['Artist'],
                      isListed: false)
                  .toVideo(),
            },
            database: db,
            profileId: db.profileId,
            chartId: 'youtubeMusic:US',
            title: 'Chart',
            scrollable: true,
            isCurrent: () => true));
    expect(artwork.requests,
        ['https://music.example/vi/publicrow01/hqdefault.jpg']);
  });

  testWidgets(
      'Chart artwork loads independently of a pending or missing recording',
      (tester) async {
    final artwork = await testArtwork(tester);
    const url =
        'https://is1-ssl.mzstatic.com/image/thumb/Music1/v4/album/100x100bb.jpg';
    const spotify =
        'https://i.scdn.co/image/ab67616d00001e028606848da949bbaddf447d87';
    var lookups = 0;
    final first = MusicChartEntry(
        title: 'Publisher row',
        artist: 'Artist',
        rank: 1,
        artwork: MusicChartArtwork.apple(url));
    final second = MusicChartEntry(
        title: 'Lookup row',
        artist: 'Artist',
        rank: 2,
        lookupArtwork: (current) async {
          expect(current(), isTrue);
          lookups++;
          return MusicChartArtwork.spotify(spotify);
        });
    final held = catalog.chartRecordingHolds[musicChartCatalogQuery(first)] =
        Completer<List<MusicTrack>>();
    await show(tester,
        settle: false,
        artworkCache: artwork,
        screen: MusicRankedChartRows(
            entries: [first, second],
            database: db,
            profileId: db.profileId,
            chartId: 'chart:US',
            title: 'Chart',
            scrollable: true,
            isCurrent: () => true));
    await waitForMusicState(
        tester,
        () =>
            artwork.requests.contains(spotify) &&
            catalog.chartRecordingQueries.isNotEmpty,
        settle: false);
    expect(artwork.requests, contains(url));
    expect(find.byIcon(Icons.music_note_rounded), findsNothing);
    held.complete(const []);
    await tester.pumpAndSettle();
    expect(lookups, 1);
    expect(
        tester
            .widgetList<CachedNetworkImage>(find.byType(CachedNetworkImage))
            .map((image) => image.imageUrl),
        [url, spotify]);
  });

  testWidgets('Same-name starter artists retain their exact ID and artwork',
      (tester) async {
    tester.view.devicePixelRatio = 1;
    tester.view.physicalSize = const Size(360, 560);
    addTearDown(tester.view.resetDevicePixelRatio);
    addTearDown(tester.view.resetPhysicalSize);
    final artwork = await testArtwork(tester);

    const artist = 'Björk';
    const noArtworkId = 'UCabcdefghijklmnopqrstuv';
    const artworkId = 'UCABCDEFGHIJKLMNOPQRSTUV';
    const artworkUrl = 'https://yt3.ggpht.com/starter-avatar=s88';
    const routedUrl = 'https://music.example/ggpht/starter-avatar=s88';
    final withArtwork = MusicArtist(
        id: artworkId,
        name: artist,
        thumbnails: [ImageObject(null, artworkUrl, 88, 88)]);
    catalog.artistResults[artist] = [
      const MusicArtist(id: noArtworkId, name: artist),
      withArtwork,
      withArtwork,
    ];

    await show(tester, textScale: 1.5, artworkCache: artwork);
    expect(find.text('Choose artists'), findsOneWidget);
    await openStarterArtists(tester);
    expect(tester.widget<FilledButton>(starterSave).onPressed, isNull);

    await typeStarterQuery(tester, '  $artist  ');
    await tester.pumpAndSettle();
    final pictured = artistResult(artworkId);
    final noPicture = artistResult(noArtworkId);
    expect(pictured, findsOneWidget);
    expect(noPicture, findsOneWidget);

    Finder avatarIn(Finder row) =>
        find.descendant(of: row, matching: find.byType(ChannelAvatar));
    final noPictureAvatar = avatarIn(noPicture);
    expect(find.descendant(of: noPictureAvatar, matching: find.text('B')),
        findsOneWidget);
    final displayedArtwork = find.descendant(
        of: avatarIn(pictured), matching: find.byType(CachedNetworkImage));
    expect(tester.widget<CachedNetworkImage>(displayedArtwork).imageUrl,
        routedUrl);
    expect(artwork.requests, contains(routedUrl));

    await tester.ensureVisible(pictured);
    await tester.tap(pictured);
    await tester.pumpAndSettle();
    final draft = find.widgetWithText(InputChip, artist);
    expect(avatarIn(draft), findsOneWidget);

    await typeStarterQuery(tester, artist);
    await tester.pumpAndSettle();
    expect(tester.widget<ListTile>(pictured).onTap, isNull);
    expect(tester.widget<ListTile>(noPicture).onTap, isNotNull);
    await tester.tap(starterSave);
    await tester.pumpAndSettle();
    expect(starterControl('music-starter-artists-dialog'), findsNothing);
    final saved = MusicStarterArtists(db, db.profileId).picks!.single;
    expect(saved.catalogId, artworkId);
    expect(saved.thumbnails.single.url, artworkUrl);

    await tester.pumpWidget(const SizedBox.shrink());
    await show(tester, textScale: 1.5, artworkCache: artwork);
    final pick = find.widgetWithText(ActionChip, artist);
    expect(avatarIn(pick), findsOneWidget);
    expect(find.text('Choose artists'), findsNothing);
    expect(router.pushed, isNull);
    expect(catalog.searchCalls, 0);
    expect(catalog.discoveryArtists.whereType<String>(), isEmpty);
    expect(catalog.artistReleaseRequests, isEmpty);

    await tester.ensureVisible(pick);
    await tester.tap(pick);
    await tester.pumpAndSettle();
    expect(router.pushed, isA<MusicRoute>());
    expect((router.pushed!.args as MusicRouteArgs).artistId, artworkId);
    expect((router.pushed!.args as MusicRouteArgs).artistName, artist);

    await openStarterArtists(tester);
    final label = find.descendant(of: draft, matching: find.text(artist));
    await tester.ensureVisible(label);
    Focus.of(tester.element(label)).requestFocus();
    await tester.pump();
    await tester.sendKeyEvent(LogicalKeyboardKey.select);
    await tester.pumpAndSettle();
    expect(draft, findsNothing);

    await tester.tap(starterSave);
    await tester.pumpAndSettle();
    expect(MusicStarterArtists(db, db.profileId).picks, isEmpty);
    expect(pick, findsNothing);
    expect(find.text('Edit starter artists'), findsNothing);
  });

  testWidgets('Starter artist searches debounce and ignore outdated results',
      (tester) async {
    final delayed = catalog.pendingArtistSearches['Old'] = Completer();
    final latest = catalog.pendingArtistSearches['Current'] = Completer();
    const old = MusicArtist(id: 'UCabcdefghijklmnopqrstuv', name: 'Old row');
    const current =
        MusicArtist(id: 'UCABCDEFGHIJKLMNOPQRSTUV', name: 'Current row');
    await tester.runAsync(() => library.save(_saved));
    await show(tester);
    await openStarterArtists(tester);
    final suggestion =
        starterControl('music-starter-artist-suggestion-legacy:saved artist');
    expect(suggestion, findsOneWidget);

    await tester.enterText(starterInput, 'O');
    await tester.pump(const Duration(milliseconds: 150));
    expect(suggestion, findsNothing);
    await tester.enterText(starterInput, 'Old');
    await tester.pump(const Duration(milliseconds: 150));
    expect(catalog.artistQueries, isEmpty);
    await tester.pump(const Duration(milliseconds: 200));
    expect(catalog.artistQueries, ['Old']);
    await typeStarterQuery(tester, 'Current');
    expect(catalog.artistQueries, ['Old', 'Current']);

    latest.complete([current]);
    await tester.pumpAndSettle();
    expect(artistResult(current.id), findsOneWidget);
    delayed.complete([old]);
    await tester.pumpAndSettle();
    expect(artistResult(current.id), findsOneWidget);
    expect(artistResult(old.id), findsNothing);

    await typeStarterQuery(tester, 'No match');
    await tester.pumpAndSettle();
    expect(artistResult(current.id), findsNothing);
    expect(find.text('No results found.'), findsOneWidget);
    expect(tester.widget<FilledButton>(starterSave).onPressed, isNull);
    await tester.testTextInput.receiveAction(TextInputAction.done);
    await tester.pumpAndSettle();
    expect(find.byType(InputChip), findsNothing);
    expect(MusicStarterArtists(db, db.profileId).picks, isNull);

    await typeStarterQuery(tester, '');
    await tester.pumpAndSettle();
    expect(suggestion, findsOneWidget);
    expect(catalog.artistQueries, ['Old', 'Current', 'No match']);
  });

  for (final switchProfile in [false, true]) {
    testWidgets(
        'Pending starter artist responses are discarded after a '
        '${switchProfile ? 'profile' : 'server'} change', (tester) async {
      final original = db.profileId;
      final pending = catalog.pendingArtistSearches['Delayed'] = Completer();
      const stale =
          MusicArtist(id: 'UCabcdefghijklmnopqrstuv', name: 'Stale row');
      await show(tester);
      await openStarterArtists(tester);
      await typeStarterQuery(tester, 'Delayed');
      expect(catalog.artistQueries, ['Delayed']);

      if (switchProfile) {
        final other = (await tester.runAsync(() async {
          final profile = await db.createProfile('Second starter profile');
          await db.useProfile(profile.id);
          return profile;
        }))!;
        await app.change(
            tester,
            app.state.copyWith(
                profileId: other.id,
                server:
                    Server(url: 'https://other.example', profileId: other.id)));
      } else {
        await app.change(
            tester,
            app.state
                .copyWith(server: const Server(url: 'https://other.example')));
      }
      await tester.pump();
      pending.complete([stale]);
      await tester.pumpAndSettle();

      expect(artistResult(stale.id), findsNothing);
      expect(starterInput, findsNothing);
      expect(
          find.textContaining('profile or connection changed'), findsOneWidget);
      expect(MusicStarterArtists(db, original).picks, isNull);
      expect(MusicStarterArtists(db, db.profileId).picks, isNull);
    });
  }

  testWidgets('Skipping starter artists persists only in the current profile',
      (tester) async {
    final original = db.profileId;
    final server = app.state.server!;
    await show(tester);
    await openStarterArtists(tester);
    await tester.enterText(starterInput, 'Discarded artist');
    await tester.tap(starterControl('music-starter-artists-skip'));
    await tester.pumpAndSettle();
    expect(find.text('Choose artists'), findsNothing);
    expect(find.text('Edit starter artists'), findsNothing);
    expect(starterControl('music-starter-artists'), findsNothing);
    expect(find.text('Discarded artist'), findsNothing);
    expect(catalog.artistQueries, isEmpty);

    final other = (await tester
        .runAsync(() => db.createProfile('Other starter profile')))!;
    await tester.runAsync(() => db.useProfile(other.id));
    await app.change(
        tester,
        app.state.copyWith(
            profileId: other.id, server: server.copyWith(profileId: other.id)));
    await tester.pumpAndSettle();

    const otherArtist = MusicArtist(
        id: 'UCABCDEFGHIJKLMNOPQRSTUV', name: 'Other profile artist');
    catalog.artistResults['Other'] = [otherArtist];
    expect(find.text('Choose artists'), findsOneWidget);
    await openStarterArtists(tester);
    await typeStarterQuery(tester, 'Other');
    await tester.pumpAndSettle();
    await tester.tap(artistResult(otherArtist.id));
    await tester.pumpAndSettle();
    await tester.tap(starterSave);
    await tester.pumpAndSettle();
    final otherPick = find.widgetWithText(ActionChip, otherArtist.name);
    expect(otherPick, findsOneWidget);

    await tester.runAsync(() => db.useProfile(original));
    await app.change(
        tester, app.state.copyWith(profileId: original, server: server));
    await tester.pumpAndSettle();
    expect(otherPick, findsNothing);
    expect(find.text('Choose artists'), findsNothing);
    expect(find.text('Edit starter artists'), findsNothing);
  });

  Future<void> showMusicLibrarySettings(WidgetTester tester) async {
    final settings = TestSettingsCubit(SettingsState.init(), app);
    addTearDown(settings.close);
    await tester.pumpWidget(MultiBlocProvider(
      providers: [
        BlocProvider<AppCubit>.value(value: app),
        BlocProvider<SettingsCubit>.value(value: settings),
      ],
      child: MaterialApp(
        localizationsDelegates: AppLocalizations.localizationsDelegates,
        supportedLocales: AppLocalizations.supportedLocales,
        home: const MusicSettingsScreen(television: false),
      ),
    ));
    await tester.pumpAndSettle();

    final library =
        find.byKey(const ValueKey('music-settings-group-libraryAndPrivacy'));
    await tester.ensureVisible(library);
    await tester.tap(library);
    await tester.pumpAndSettle();
  }

  testWidgets(
      'Dismissing Starter artists removes its Home space until picks are saved in Settings',
      (tester) async {
    final original = db.profileId;
    final server = app.state.server!;
    await show(tester);
    final section = starterControl('music-starter-artists');
    final dismiss = starterControl('music-starter-artists-dismiss');
    expect(dismiss, findsOneWidget);
    expect(find.descendant(of: section, matching: find.byTooltip('Close')),
        findsOneWidget);
    final nextShelf = find.byKey(const ValueKey('music-discovery-empty'));
    final originalOffset = tester.getTopLeft(nextShelf).dy;
    final occupiedHeight = tester.getSize(section).height;
    final sectionTop = tester.getTopLeft(section).dy;
    expect(tester.getTopLeft(nextShelf).dy, greaterThan(sectionTop));
    await tester.tap(dismiss);
    await tester.pumpAndSettle();
    expect(MusicStarterArtists(db, original).picks, isEmpty);
    expect(section, findsNothing);
    expect(find.text('Edit starter artists'), findsNothing);
    expect(starterControl('music-starter-artists-dialog'), findsNothing);
    expect(originalOffset - tester.getTopLeft(nextShelf).dy,
        closeTo(occupiedHeight, 0.01));

    await switchDiscoveryProfile(tester);
    await tester.pumpAndSettle();
    expect(section, findsOneWidget);
    expect(MusicStarterArtists(db, db.profileId).picks, isNull);
    await tester.runAsync(() => db.useProfile(original));
    await app.change(
        tester, app.state.copyWith(profileId: original, server: server));
    await tester.pumpAndSettle();
    expect(section, findsNothing);

    await showMusicLibrarySettings(tester);
    await openStarterArtists(tester, entry: 'music-starter-artists-setting');
    const artist =
        MusicArtist(id: 'UCABCDEFGHIJKLMNOPQRSTUV', name: 'Nina Simone');
    catalog.artistResults['Nina'] = [artist];
    await typeStarterQuery(tester, 'Nina');
    await tester.pumpAndSettle();
    await tester.tap(artistResult(artist.id));
    await tester.pumpAndSettle();
    await tester.tap(starterSave);
    await tester.pumpAndSettle();

    await show(tester);
    expect(find.widgetWithText(ActionChip, artist.name), findsOneWidget);
    expect(find.text('Edit starter artists'), findsOneWidget);
  });

  testWidgets('Music Settings opens the same editor and keeps legacy picks',
      (tester) async {
    await tester.runAsync(() => db.saveSetting(
        SettingsValue(musicStarterArtistsSettingName, '["Legacy"]')));
    await showMusicLibrarySettings(tester);
    const artist =
        MusicArtist(id: 'UCABCDEFGHIJKLMNOPQRSTUV', name: 'Nina Simone');
    catalog.artistResults['Nina'] = [artist];
    await openStarterArtists(tester, entry: 'music-starter-artists-setting');
    expect(find.widgetWithText(InputChip, 'Legacy'), findsOneWidget);
    await typeStarterQuery(tester, 'Nina');
    await tester.pumpAndSettle();
    await tester.tap(artistResult(artist.id));
    await tester.pumpAndSettle();
    expect(find.widgetWithText(InputChip, artist.name), findsOneWidget);
    await tester.tap(starterSave);
    await tester.pumpAndSettle();

    final saved = MusicStarterArtists(db, db.profileId).picks!;
    expect(saved.map((pick) => pick.name), ['Legacy', artist.name]);
    expect(saved.map((pick) => pick.catalogId), [null, artist.id]);
    await openStarterArtists(tester, entry: 'music-starter-artists-setting');
    expect(find.widgetWithText(InputChip, 'Legacy'), findsOneWidget);
    expect(find.widgetWithText(InputChip, artist.name), findsOneWidget);
  });

  testWidgets('Liked song credits are optional Starter artists offline',
      (tester) async {
    const id = 'UCABCDEFGHIJKLMNOPQRSTUV';
    const song = MusicLibraryEntry(
      kind: MusicLibraryKind.song,
      id: 'likedDuet01',
      title: 'Duet',
      artistCredits: [
        MusicArtistCredit(name: 'Ella Fitzgerald', id: id),
        MusicArtistCredit(name: 'Louis Armstrong'),
      ],
    );
    await tester.runAsync(() => library.setSongLiked(song, liked: true));
    await app.change(tester, app.state.copyWith(server: null));
    await showMusicLibrarySettings(tester);
    await openStarterArtists(tester, entry: 'music-starter-artists-setting');

    final ella = starterControl('music-starter-artist-suggestion-catalog:$id');
    final louis = starterControl(
        'music-starter-artist-suggestion-legacy:louis armstrong');
    final dialog = starterControl('music-starter-artists-dialog');
    expect(find.descendant(of: dialog, matching: find.text('Library')),
        findsOneWidget);
    expect(ella, findsOneWidget);
    expect(louis, findsOneWidget);
    expect(find.byType(InputChip), findsNothing);
    expect(tester.widget<FilledButton>(starterSave).onPressed, isNull);
    expect(starterInput, findsNothing);

    for (final choice in [ella, louis]) {
      await tester.ensureVisible(choice);
      await tester.tap(choice);
      await tester.pumpAndSettle();
    }
    expect(find.widgetWithText(InputChip, 'Ella Fitzgerald'), findsOneWidget);
    expect(find.widgetWithText(InputChip, 'Louis Armstrong'), findsOneWidget);
    expect(MusicStarterArtists(db, db.profileId).picks, isNull);
    await tester.tap(starterSave);
    await tester.pumpAndSettle();
    final saved = MusicStarterArtists(db, db.profileId).picks!;
    expect(saved.map((pick) => (pick.name, pick.catalogId)), [
      ('Ella Fitzgerald', id),
      ('Louis Armstrong', null),
    ]);
    expect(catalog.artistQueries, isEmpty);
    expect(catalog.searchCalls, 0);

    await show(tester);
    expect(find.widgetWithText(Chip, 'Ella Fitzgerald'), findsOneWidget);
    expect(find.widgetWithText(Chip, 'Louis Armstrong'), findsOneWidget);
    await switchDiscoveryProfile(tester);
    await tester.pumpAndSettle();
    await openStarterArtists(tester);
    expect(ella, findsNothing);
    expect(louis, findsNothing);
    expect(catalog.artistQueries, isEmpty);
  });

  testWidgets('Starter artists use local songs and reorder generic discovery',
      (tester) async {
    await tester.runAsync(() async {
      for (final (id, artist) in [
        ('starterhist', 'Artist'),
        ('otherhist01', 'An artist tribute'),
      ]) {
        await db.recordPlaybackHistory(
            PlaybackHistoryOrigin.music,
            HistoryVideoCache(id, id, artist, '',
                musicMetadata: MusicMetadata(title: id, artist: artist)));
      }
    });
    await tester.runAsync(() => db.saveSetting(
        SettingsValue(musicStarterArtistsSettingName, '["ARTÍST"]')));
    catalog.holdDiscovery = true;
    await show(tester, settle: false);
    catalog.discoveries.single.complete([
      const MusicTrack(videoId: 'priorSong01', title: 'First result'),
      _discovered,
    ]);
    await tester.pumpAndSettle();
    final shelf = starterControl('music-starter-artist-matches-view');
    expect(shelf, findsOneWidget);
    await tester.ensureVisible(shelf);
    await tester.tap(shelf);
    await tester.pumpAndSettle();
    expect(find.text('starterhist'), findsOneWidget);
    expect(find.text('otherhist01'), findsNothing);
    await tester.binding.handlePopRoute();
    await tester.pumpAndSettle();
    expect(catalog.discoveryArtists, [null]);

    final discover = starterControl('music-discovery-${_discovered.videoId}');
    await tester.ensureVisible(discover);
    await tester.pumpAndSettle();
    await tester.tap(discover);
    expectSongQueue([_discovered.videoId], 0);

    await tester.runAsync(() => MusicStarterArtists(db, db.profileId).save([]));
    await tester.pumpAndSettle();
    expect(shelf, findsNothing);
    expect(catalog.discoveryArtists, [null]);
  });

  testWidgets(
      'Charts tab shows all 50 genre matches without repeating the heading',
      (tester) async {
    final spotify = _RankedChartFixture(MusicChartProvider.spotify, {
      'US'
    }, [
      for (var i = 1; i <= 50; i++)
        MusicChartEntry(title: 'Rank $i', artist: 'Performer', rank: i),
    ]);
    final apple = _PublishedAppleChart()..holdGenre = true;
    final providers = MusicChartProviders(providers: [spotify, apple]);
    await show(tester, chartProviders: providers);
    await selectFilter(tester, 'charts');
    await chooseChartSource(tester, MusicChartProvider.spotify);
    await chooseChartGenre(tester, 'pop', settle: false);
    await tester.pump();
    apple.replies.single.complete([
      for (var i = 1; i <= 50; i++)
        MusicChartEntry(
            title: i <= 11 ? 'Rank $i' : 'Extra $i',
            artist: 'Performer',
            rank: i,
            id: 'apple$i',
            genres: {'pop'}),
    ]);
    await tester.pumpAndSettle();
    final lists = tester.widgetList<MusicRankedChartRows>(
        find.byType(MusicRankedChartRows, skipOffstage: false));
    expect(lists.map((list) => list.entries.length), [11, 39]);
    expect(lists.expand((list) => list.entries).map((row) => row.title).toSet(),
        hasLength(50));
    expect(
        find.byKey(const ValueKey('music-chart-genre-counts')), findsNothing);
    expect(find.text('Pop in Spotify'), findsNothing);
    expect(
        find.textContaining('Filtered from the overall chart'), findsNothing);
    expect(find.textContaining('Explore up to'), findsNothing);
    expect(find.textContaining('Genre matches from'), findsNothing);
    expect(find.text('Extra 50'), findsNothing);
    await tester.scrollUntilVisible(find.text('Extra 50'), 450,
        scrollable: chartScroll());
    await tester.pumpAndSettle();
    expect(find.text('Extra 50').hitTestable(), findsOneWidget);
    final offset = tester.state<ScrollableState>(chartScroll()).position.pixels;
    await show(tester, active: false, chartProviders: providers);
    await show(tester, chartProviders: providers);
    expect(tester.state<ScrollableState>(chartScroll()).position.pixels,
        closeTo(offset, 1));
    expect(find.text('Extra 50').hitTestable(), findsOneWidget);
    expect(find.byType(MusicRankedChartPage), findsNothing);
    await expectLastRowAfterResize(tester, chartScroll(), 'Extra 50');
    expect(apple.genres, ['US/pop']);
    expect(spotify.requests, ['US']);
  });

  testWidgets(
      'Top 100 lists 50 eligible singles with the original ranks and lazy rows',
      (tester) async {
    await tester.runAsync(installCommunityMusicFilters);
    final tracks = [for (var i = 1; i < 100; i++) _JazzTrack(i)];
    catalog.chartTracks = [
      const MusicTrack(
          videoId: 'hiddenSong1',
          title: 'Hidden chart song',
          uploaderChannelId: musicListedUploader,
          playlistIndex: 0),
      ...tracks,
    ];
    await show(tester);
    await selectFilter(tester, 'charts');
    for (final track in tracks) {
      track.artistReads = 0;
    }
    await show(tester, textScale: 1.2);
    final rows =
        tester.widgetList<MusicTopChartTrack>(find.byType(MusicTopChartTrack));
    expect(stockChartSize(tester), 50);
    expect(rows.length, inInclusiveRange(1, 49));
    expect(
        rows.map((row) => row.rank), List.generate(rows.length, (i) => i + 2));
    expect(tracks.first.artistReads, greaterThan(0));
    expect(
        tracks
            .skip(50)
            .fold<int>(0, (reads, track) => reads + track.artistReads),
        0);
    await tester.scrollUntilVisible(find.text('Jazz song 50'), 450,
        scrollable: chartScroll());
    await tester.pumpAndSettle();
    expect(find.text('Jazz song 50').hitTestable(), findsOneWidget);
    expect(
        tester
            .widgetList<MusicTopChartTrack>(find.byType(MusicTopChartTrack))
            .last
            .rank,
        51);
    expect(find.text('Jazz song 51'), findsNothing);
    expect(catalog.chartRequests, hasLength(1));
  });

  testWidgets('Charts opens the full stock chart and keeps ranks on refresh',
      (tester) async {
    catalog.chartTracks = List.generate(
        12,
        (index) => MusicTrack(
            videoId: 'chartSong${index.toString().padLeft(2, '0')}',
            title: 'Chart track $index'));
    await tester.runAsync(() => db.saveSetting(
        SettingsValue(musicSongTapQueueScopeSettingName, 'allSongs')));
    final settings = TestSettingsCubit(SettingsState.init(), app);
    addTearDown(settings.close);
    await show(tester, settings: settings);
    await selectFilter(tester, 'charts');
    final regionalChart =
        musicCharts.singleWhere((chart) => chart.countryCode == 'US');
    expect(catalog.chartRequests, [regionalChart.playlistId]);
    final header = find.byType(MusicTopChartHeader);
    for (final text in ['Top charts', 'United States of America']) {
      expect(find.descendant(of: header, matching: find.text(text)),
          findsOneWidget);
    }
    expect(find.text('Chart track 0'), findsOneWidget);

    final open = find.byKey(const ValueKey('music-home-open-chart'));
    await tester.ensureVisible(open);
    await tester.tap(open);
    await tester.pumpAndSettle();
    final route = router.pushed!.args as MusicRouteArgs;
    expect(route.playlistId, regionalChart.playlistId);
    expect(route.publicPlaylist, isTrue);

    final refresh = find.byKey(const ValueKey('music-home-fresh-refresh'));
    Future<void> reload() async {
      await tester.ensureVisible(refresh);
      await tester.tap(refresh);
      await tester.pumpAndSettle();
    }

    await reload();
    final rankedFirst = find.text('Chart track 0');
    final rankedSecond = find.text('Chart track 1');
    expect(rankedFirst, findsOneWidget);
    expect(stockChartSize(tester), 12);
    expect(tester.getTopLeft(rankedFirst).dy,
        lessThan(tester.getTopLeft(rankedSecond).dy));
    await tester.ensureVisible(rankedSecond);
    await tester.longPress(rankedSecond);
    await tester.pumpAndSettle();
    expect(find.byKey(const ValueKey('music-song-play')), findsOneWidget);
    expect(find.byType(MusicSongSelectionBar), findsNothing);
    await tester.binding.handlePopRoute();
    await tester.pumpAndSettle();
    Focus.of(tester.element(rankedSecond)).requestFocus();
    await tester.pumpAndSettle();
    await tester.sendKeyEvent(LogicalKeyboardKey.enter);
    await tester.pumpAndSettle();
    expectSongQueue(['chartSong01'], 0);
    await reload();
    expect(find.text('Chart track 0'), findsOneWidget);
    expect(stockChartSize(tester), 12);
    catalog.chartFailure = StateError('Chart temporarily unavailable');
    await reload();
    expect(find.text('Chart track 0'), findsOneWidget);
    expect(catalog.chartRequests.toSet(), hasLength(1));
  });

  testWidgets('reordered chart shelf follows its Home section position',
      (tester) async {
    final settings = TestSettingsCubit(SettingsState.init(), app);
    addTearDown(settings.close);
    catalog.chartTracks = [_discovered];
    await show(tester, settings: settings);
    await selectFilter(tester, 'charts');
    final chart = find.byType(MusicTopChartHeader);
    final discover = find.byKey(const ValueKey('music-home-filter-charts'));
    expect(tester.getTopLeft(chart).dy,
        greaterThan(tester.getTopLeft(discover).dy));
    const section = MusicHomeSection.charts();
    final order = [...settings.state.musicLayout.orderedHomeSections]
      ..remove(section)
      ..insert(0, section);
    await tester.runAsync(() => settings
        .setMusicLayout(settings.state.musicLayout.reorderHomeSections(order)));
    await tester.pumpAndSettle();
    expect(chart, findsOneWidget);
    expect(
        tester.getTopLeft(chart).dy, lessThan(tester.getTopLeft(discover).dy));
    expect(catalog.chartRequests, hasLength(1));
    await selectFilter(tester, 'forYou');
    expect(chart, findsNothing);
    await selectFilter(tester, 'charts');
    expect(chart, findsOneWidget);
    expect(
        tester.getTopLeft(chart).dy, lessThan(tester.getTopLeft(discover).dy));
  });

  testWidgets('Sources and markets persist without hidden provider requests',
      (tester) async {
    final spotify = _RankedChartFixture(MusicChartProvider.spotify, {
      'US',
      'CA',
      'GLOBAL'
    }, const [
      MusicChartEntry(
          id: 'duplicate', title: 'First chart row', artist: 'DJ', rank: 2),
      MusicChartEntry(
          id: 'duplicate', title: 'Second chart row', artist: 'DJ', rank: 8),
    ]);
    final apple = _RankedChartFixture(
        MusicChartProvider.appleMusic, {'US', 'CA'}, const []);
    final amazon = _RankedChartFixture(
        MusicChartProvider.amazonMusic, {'GLOBAL'}, const [],
        edition: 'Via Soundcharts');
    final registry = MusicChartProviders(providers: [spotify, apple, amazon]);
    catalog.chartTracks = [_discovered];
    await show(tester, chartProviders: registry);
    await selectFilter(tester, 'charts');
    expect(catalog.chartRequests, hasLength(1));
    expect([spotify.requests, apple.requests, amazon.requests],
        everyElement(isEmpty));

    await chooseChartSource(tester, MusicChartProvider.spotify);
    expect(spotify.requests, ['US']);
    expect(find.byKey(const ValueKey('music-ranked-chart-2')), findsOneWidget);
    expect(find.byKey(const ValueKey('music-ranked-chart-8')), findsOneWidget);
    final open = find.byKey(const ValueKey('music-home-open-chart'));
    await tester.ensureVisible(open);
    await tester.tap(open);
    await tester.pumpAndSettle();
    expect(find.text('Spotify').hitTestable(), findsOneWidget);
    expect(find.text('Second chart row').hitTestable(), findsOneWidget);
    await tester.pageBack();
    await tester.pumpAndSettle();

    final market = find.byKey(const ValueKey('music-home-choose-chart'));
    await tester.ensureVisible(market);
    await tester.tap(market);
    await tester.pumpAndSettle();
    await tester.tap(find.text('Canada'));
    await tester.pumpAndSettle();
    expect(spotify.requests, ['US', 'CA']);
    expect(find.descendant(of: market, matching: find.text('Canada')),
        findsOneWidget);

    await tester.pumpWidget(const SizedBox.shrink());
    await show(tester, chartProviders: registry);
    expect(spotify.requests, ['US', 'CA']);
    await selectFilter(tester, 'charts');
    expect(spotify.requests, ['US', 'CA', 'CA']);
    expect(apple.requests, isEmpty);
    expect(amazon.requests, isEmpty);
    expect(find.descendant(of: market, matching: find.text('Canada')),
        findsOneWidget);
  });

  testWidgets('External chart revisits honor expiry and keep the last preview',
      (tester) async {
    var now = DateTime.utc(2026);
    final spotify = _RankedChartFixture(
        MusicChartProvider.spotify, {'US'}, const [],
        held: true);
    final registry = MusicChartProviders(providers: [spotify], now: () => now);
    await show(tester, chartProviders: registry);
    await selectFilter(tester, 'charts');
    await chooseChartSource(tester, MusicChartProvider.spotify, settle: false);
    await waitForMusicState(tester, () => spotify.replies.isNotEmpty,
        settle: false);
    spotify.replies.single.complete(const [
      MusicChartEntry(title: 'Original chart song', artist: 'DJ', rank: 7),
    ]);
    await tester.pumpAndSettle();

    await selectFilter(tester, 'forYou');
    now = now.add(const Duration(minutes: 9));
    await selectFilter(tester, 'charts');
    expect(find.text('Original chart song'), findsOneWidget);
    expect(spotify.requests, ['US']);

    now = now.add(const Duration(minutes: 1));
    await show(tester, chartProviders: registry, textScale: 1.2);
    expect(spotify.requests, ['US']);
    await selectFilter(tester, 'forYou');
    expect(spotify.requests, ['US']);
    await selectFilter(tester, 'charts');
    expect(spotify.requests, ['US', 'US']);
    expect(find.text('Original chart song'), findsOneWidget);
    spotify.replies.last.completeError(TimeoutException('Chart unavailable'));
    await tester.pumpAndSettle();
    expect(find.text('Original chart song'), findsOneWidget);
    await selectFilter(tester, 'forYou');
    await selectFilter(tester, 'charts');
    expect(spotify.requests, hasLength(3));
    spotify.replies.last.complete(const [
      MusicChartEntry(title: 'Updated chart song', artist: 'DJ', rank: 5),
    ]);
    await tester.pumpAndSettle();
    expect(find.text('Original chart song'), findsNothing);
    expect(find.text('Updated chart song'), findsOneWidget);
  });

  testWidgets(
      'An invalidated external chart rechecks only on a visible revisit',
      (tester) async {
    final amazon = _RankedChartFixture(
        MusicChartProvider.amazonMusic, {'GLOBAL'}, const [],
        held: true);
    final registry = MusicChartProviders(providers: [amazon]);
    await show(tester, chartProviders: registry);
    await selectFilter(tester, 'charts');
    await chooseChartSource(tester, MusicChartProvider.amazonMusic,
        settle: false);
    await waitForMusicState(tester, () => amazon.replies.isNotEmpty,
        settle: false);
    amazon.replies.single.complete(const [
      MusicChartEntry(title: 'Weekly song', artist: 'DJ', rank: 3),
    ]);
    await tester.pumpAndSettle();
    await selectFilter(tester, 'forYou');
    registry.clearCache();
    await show(tester, chartProviders: registry, textScale: 1.2);
    expect(amazon.requests, ['GLOBAL']);
    await selectFilter(tester, 'charts');
    expect(amazon.requests, ['GLOBAL', 'GLOBAL']);
    expect(find.text('Weekly song'), findsOneWidget);
    await selectFilter(tester, 'forYou');
    expect(amazon.active.last(), isFalse);
    amazon.replies.last.complete(const [
      MusicChartEntry(title: 'Retired result', artist: 'DJ', rank: 1),
    ]);
    await tester.pumpAndSettle();
    expect(amazon.requests, hasLength(2));
    await selectFilter(tester, 'charts');
    expect(amazon.requests, hasLength(3));
    expect(find.text('Retired result'), findsNothing);
    expect(find.text('Weekly song'), findsOneWidget);
    amazon.replies.last.complete(const [
      MusicChartEntry(title: 'New weekly song', artist: 'DJ', rank: 1),
    ]);
    await tester.pumpAndSettle();
    expect(find.text('New weekly song'), findsOneWidget);
  });

  testWidgets(
      'Spotify phone chart opens all ranks and can clear a genre in place',
      (tester) async {
    const source = MusicChartProvider.spotify;
    await tester.runAsync(() => const MusicChartPreferences(
            provider: source,
            markets: {source: 'CA'},
            genres: {source: 'pop', MusicChartProvider.appleMusic: 'jazz'})
        .save(db));
    final spotify = _RankedChartFixture(source, {
      'US',
      'CA'
    }, [
      for (var i = 1; i <= 50; i++)
        MusicChartEntry(title: 'Track $i', artist: 'Artist', rank: i),
    ]);
    final apple = _RankedChartFixture(MusicChartProvider.appleMusic, {
      'CA'
    }, const [
      MusicChartEntry(
          title: 'Track 4', artist: 'Artist', rank: 1, genres: {'pop'}),
    ]);
    final providers = MusicChartProviders(providers: [spotify, apple]);
    Future<void> open(MusicHomeFilter filter) => show(tester,
        screen: MusicHomePage(
            onSearch: () {},
            onLibrary: () {},
            phoneFilter: filter,
            chartProviders: providers));
    Iterable<int> ranks() => tester
        .widget<MusicRankedChartRows>(find.byType(MusicRankedChartRows).first)
        .entries
        .map((entry) => entry.rank);
    final top50 = List.generate(50, (index) => index + 1);
    await open(MusicHomeFilter.charts);
    expect(spotify.requests, ['CA']);
    expect(apple.requests, isEmpty);
    expect(ranks(), top50);
    await chooseChartGenre(tester, 'pop');
    expect(ranks(), [4]);
    await chooseChartSource(tester, source);
    expect(ranks(), top50);
    expect(spotify.requests, ['CA']);
    await chooseChartGenre(tester, 'pop');
    expect(ranks(), [4]);
    await tester.tap(find.byKey(const ValueKey('music-chart-clear-genre')));
    await tester.pumpAndSettle();
    expect(ranks(), top50);
    await chooseChartGenre(tester, 'pop');
    await open(MusicHomeFilter.forYou);
    await open(MusicHomeFilter.charts);
    expect(ranks(), top50);
    expect(spotify.requests, ['CA']);
    expect(apple.requests, ['CA']);
    expect(find.byKey(const ValueKey('music-ranked-chart-1')).hitTestable(),
        findsOneWidget);
    expect(find.byKey(const ValueKey('music-home-open-chart')).hitTestable(),
        findsOneWidget);
    expect(MusicChartPreferences.read(db).genres[MusicChartProvider.appleMusic],
        'jazz');
    await tester.tap(find.byKey(const ValueKey('music-home-open-chart')));
    await tester.pumpAndSettle();
    expect(
        tester
            .widget<MusicRankedChartPage>(find.byType(MusicRankedChartPage))
            .rows
            .entries
            .map((row) => row.rank),
        top50);
  });

  testWidgets(
      'explicit Spotify re-entry resets a retained phone chart, unlike Back',
      (tester) async {
    const source = MusicChartProvider.spotify;
    await tester
        .runAsync(() => const MusicChartPreferences(provider: source).save(db));
    final spotify = _RankedChartFixture(source, {
      'US'
    }, [
      for (var i = 1; i <= 50; i++)
        MusicChartEntry(
            title: 'Song $i',
            artist: 'Artist',
            rank: i,
            genres: {if (i.isEven) 'pop'}),
    ]);
    final home = GlobalKey<MusicHomePageState>();
    final screen = MusicHomePage(
        key: home,
        onSearch: () {},
        onLibrary: () {},
        phoneFilter: MusicHomeFilter.charts,
        chartProviders: MusicChartProviders(providers: [spotify]));
    await show(tester, screen: screen);
    await chooseChartGenre(tester, 'pop');
    final open = find.byKey(const ValueKey('music-home-open-chart'));
    await tester.ensureVisible(open);
    await tester.pumpAndSettle();
    await tester.tap(open);
    await tester.pumpAndSettle();
    await tester.pageBack();
    await tester.pumpAndSettle();
    expect(chartGenre('Pop'), findsOneWidget);
    final scroll = tester
        .widget<CustomScrollView>(
            find.byKey(const PageStorageKey('music-home-charts')))
        .controller!;
    scroll.jumpTo(scroll.position.maxScrollExtent);
    await tester.pumpAndSettle();
    expect(scroll.offset, greaterThan(0));
    await show(tester, screen: screen, active: false);
    home.currentState!.revisitCharts();
    await show(tester, screen: screen);
    expect(scroll.offset, 0);
    expect(chartGenre('All genres'), findsOneWidget);
    expect(find.byKey(const ValueKey('music-ranked-chart-1')).hitTestable(),
        findsOneWidget);
    expect(
        tester
            .widget<MusicRankedChartRows>(find.byType(MusicRankedChartRows))
            .entries
            .map((row) => row.rank),
        List.generate(50, (index) => index + 1));
    expect(spotify.requests, ['US']);
  });

  testWidgets(
      'a partial Spotify chart can retry without hiding or mixing editions',
      (tester) async {
    final spotify = _RankedChartFixture(
        MusicChartProvider.spotify, {'US'}, const [],
        held: true);
    await tester.runAsync(() =>
        const MusicChartPreferences(provider: MusicChartProvider.spotify)
            .save(db));
    await show(tester,
        settle: false,
        screen: MusicHomePage(
            onSearch: () {},
            onLibrary: () {},
            phoneFilter: MusicHomeFilter.charts,
            chartProviders: MusicChartProviders(providers: [spotify])));
    await waitForMusicState(tester, () => spotify.replies.isNotEmpty,
        settle: false);
    const short =
        MusicChartUnavailable(MusicChartFailure.unavailable, partial: [
      MusicChartEntry(
          title: 'Early edition', artist: 'Artist', rank: 1, genres: {'pop'}),
    ]);
    spotify.replies.single.completeError(short);
    await tester.pumpAndSettle();
    expect(find.text('Early edition'), findsOneWidget);
    final notice = find.text(
        AppLocalizations.of(tester.element(find.byType(MusicHomePage)))!
            .musicChartPartialSpotify);
    expect(notice, findsOneWidget);
    final retry = find.byKey(const ValueKey('music-chart-retry-partial'));
    expect(retry.hitTestable(), findsOneWidget);
    await tester.tap(retry);
    await tester.pump();
    expect(find.text('Early edition'), findsOneWidget);
    expect(notice, findsOneWidget);
    expect(tester.widget<TextButton>(retry).onPressed, isNull);
    spotify.replies[1].completeError(
        const MusicChartUnavailable(MusicChartFailure.unavailable));
    await tester.pumpAndSettle();
    expect(find.text('Early edition'), findsOneWidget);
    expect(notice, findsOneWidget);
    expect(retry.hitTestable(), findsOneWidget);
    final open = find.byKey(const ValueKey('music-home-open-chart'));
    await tester.tap(open);
    await tester.pumpAndSettle();
    expect(
        find.descendant(
            of: find.byType(MusicRankedChartPage), matching: notice),
        findsOneWidget);
    await tester.pageBack();
    await tester.pumpAndSettle();
    await chooseChartGenre(tester, 'pop');
    expect(find.text('Early edition'), findsOneWidget);
    expect(notice, findsNothing);
    expect(retry, findsNothing);
    await tester.tap(open);
    await tester.pumpAndSettle();
    expect(find.byType(MusicRankedChartPage), findsOneWidget);
    expect(notice, findsNothing);
    await tester.pageBack();
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const ValueKey('music-chart-clear-genre')));
    await tester.pumpAndSettle();
    expect(notice, findsOneWidget);
    await tester.tap(retry);
    await tester.pump();
    expect(notice, findsOneWidget);
    expect(tester.widget<TextButton>(retry).onPressed, isNull);
    final complete = [
      for (var i = 1; i <= 50; i++)
        MusicChartEntry(title: 'Full edition $i', artist: 'Artist', rank: i)
    ];
    spotify.replies[2].complete(complete);
    await tester.pumpAndSettle();
    expect(find.text('Early edition'), findsNothing);
    expect(notice, findsNothing);
    expect(retry, findsNothing);
    await tester.tap(find.byKey(const ValueKey('music-home-fresh-refresh')));
    await tester.pump();
    spotify.replies[3].completeError(short);
    await tester.pumpAndSettle();
    expect(
        tester
            .widget<MusicRankedChartRows>(find.byType(MusicRankedChartRows))
            .entries,
        complete);
    expect(spotify.requests, ['US', 'US', 'US', 'US']);
    expect(find.text('Early edition'), findsNothing);
    expect(notice, findsNothing);
    expect(retry, findsNothing);
  });

  testWidgets('Expired Spotify revisits also recheck selected Apple genre data',
      (tester) async {
    var now = DateTime.utc(2026);
    final spotify = _RankedChartFixture(MusicChartProvider.spotify, {
      'US'
    }, [
      const MusicChartEntry(title: 'First song', artist: 'DJ', rank: 4),
    ]);
    final apple = _RankedChartFixture(MusicChartProvider.appleMusic, {
      'US'
    }, [
      const MusicChartEntry(
          title: 'First song', artist: 'DJ', rank: 2, genres: {'pop'}),
    ]);
    await show(tester,
        chartProviders:
            MusicChartProviders(providers: [spotify, apple], now: () => now));
    await selectFilter(tester, 'charts');
    await chooseChartSource(tester, MusicChartProvider.spotify);
    expect(apple.requests, isEmpty);
    await chooseChartGenre(tester, 'pop');
    expect(find.text('First song'), findsOneWidget);
    await selectFilter(tester, 'forYou');
    await selectFilter(tester, 'charts');
    expect(apple.requests, ['US']);

    await selectFilter(tester, 'forYou');
    now = now.add(const Duration(minutes: 10));
    spotify.entries.first =
        const MusicChartEntry(title: 'Next song', artist: 'DJ', rank: 8);
    apple.entries.first = const MusicChartEntry(
        title: 'Next song', artist: 'DJ', rank: 6, genres: {'pop'});
    await selectFilter(tester, 'charts');
    expect(spotify.requests, ['US', 'US']);
    expect(apple.requests, ['US', 'US']);
    expect(find.byKey(const ValueKey('music-ranked-chart-8')), findsOneWidget);
    expect(find.text('First song'), findsNothing);
  });

  testWidgets('Opt-in Pop metadata keeps Spotify ranks through source switches',
      (tester) async {
    final spotify = _RankedChartFixture(MusicChartProvider.spotify, {
      'US',
      'GLOBAL'
    }, const [
      MusicChartEntry(title: 'Other genre', artist: 'Other', rank: 1),
      MusicChartEntry(title: 'Matched song', artist: 'Composer', rank: 4),
    ]);
    final apple = _RankedChartFixture(MusicChartProvider.appleMusic, {
      'US'
    }, const [
      MusicChartEntry(
          title: 'Matched song', artist: 'Composer', rank: 2, genres: {'pop'}),
    ]);
    final amazon = _RankedChartFixture(
        MusicChartProvider.amazonMusic,
        {'GLOBAL'},
        const [
          MusicChartEntry(title: 'Amazon song', artist: 'DJ', rank: 9),
        ],
        edition: 'Via Soundcharts');
    final registry = MusicChartProviders(providers: [spotify, apple, amazon]);
    await show(tester, chartProviders: registry);
    await selectFilter(tester, 'charts');
    await chooseChartSource(tester, MusicChartProvider.spotify);
    expect(find.text('Matched song'), findsOneWidget);
    expect(find.text('Other genre'), findsOneWidget);
    expect(apple.requests, isEmpty);
    await chooseChartGenre(tester, 'pop');
    expect(apple.requests, ['US']);
    expect(chartGenre('Pop'), findsOneWidget);
    expect(find.textContaining('Genre matches from Apple Music'), findsNothing);
    expect(find.text('Other genre'), findsNothing);
    expect(find.byKey(const ValueKey('music-ranked-chart-4')), findsOneWidget);
    expect(find.byKey(const ValueKey('music-ranked-chart-2')), findsNothing);

    await chooseChartSource(tester, MusicChartProvider.amazonMusic);
    expect(amazon.requests, ['GLOBAL']);
    expect(find.text('Via Soundcharts'), findsOneWidget);
    expect(find.text('Amazon song'), findsOneWidget);
    expect(apple.requests, ['US']);
    expect(chartGenre('Pop'), findsNothing);
    await chooseChartSource(tester, MusicChartProvider.spotify);
    expect(chartGenre('Pop'), findsOneWidget);
    expect(find.byKey(const ValueKey('music-ranked-chart-4')), findsOneWidget);
    expect(apple.requests, ['US']);
    expect(spotify.requests, ['US']);

    final refresh = find.byKey(const ValueKey('music-home-fresh-refresh'));
    await tester.ensureVisible(refresh);
    await tester.tap(refresh);
    await tester.pumpAndSettle();
    expect(spotify.requests, ['US', 'US']);
    expect(apple.requests, ['US', 'US']);
    expect(find.byKey(const ValueKey('music-ranked-chart-4')), findsOneWidget);
  });

  testWidgets('Apple overall and Pop are reused across Spotify genre switches',
      (tester) async {
    final apple = _PublishedAppleChart();
    final spotify = _RankedChartFixture(MusicChartProvider.spotify, {
      'US'
    }, const [
      MusicChartEntry(title: 'Published Pop row', artist: 'Artist', rank: 37),
    ]);
    await show(tester,
        chartProviders: MusicChartProviders(providers: [apple, spotify]));
    await selectFilter(tester, 'charts');
    await chooseChartSource(tester, MusicChartProvider.appleMusic);
    await chooseChartSource(tester, MusicChartProvider.spotify);
    expect(apple.genres, isEmpty);
    await chooseChartGenre(tester, 'pop');
    expect(find.byKey(const ValueKey('music-ranked-chart-37')), findsOneWidget);
    expect(find.byKey(const ValueKey('music-ranked-chart-1')), findsNothing);
    await chooseChartSource(tester, MusicChartProvider.appleMusic);
    expect(find.text('Overall only'), findsOneWidget);
    await chooseChartGenre(tester, 'pop');
    expect(find.byKey(const ValueKey('music-ranked-chart-1')), findsOneWidget);
    expect(apple.requests, ['US']);
    expect(apple.genres, ['US/pop']);
  });

  testWidgets(
      'a filtered Apple overall chart keeps the published Pop and Store rows',
      (tester) async {
    final spotify = _RankedChartFixture(MusicChartProvider.spotify, {
      'US'
    }, [
      const MusicChartEntry(title: 'Another song', artist: 'Artist', rank: 1),
    ]);
    final apple = _PublishedAppleChart(held: true)..store = true;
    await show(tester,
        chartProviders: MusicChartProviders(providers: [spotify, apple]));
    await selectFilter(tester, 'charts');
    await chooseChartSource(tester, MusicChartProvider.spotify);
    await chooseChartGenre(tester, 'pop', settle: false);
    await waitForMusicState(tester, () => apple.replies.isNotEmpty,
        settle: false);
    apple.replies.single.complete(const [
      MusicChartEntry(title: 'Nonstop House Mix', artist: 'DJ', rank: 1),
    ]);
    await tester.pumpAndSettle();
    expect(find.text('Published Pop row'), findsOneWidget);
    expect(find.byKey(const ValueKey('music-chart-genre-retry')), findsNothing);
    expect(apple.storeRequests, 1);
  });

  for (final retry in [false, true]) {
    testWidgets(
        'a filtered Spotify chart loads only the selected genre (retry: $retry)',
        (tester) async {
      final spotify = _RankedChartFixture(MusicChartProvider.spotify, {
        'US'
      }, [
        const MusicChartEntry(
            title: 'Nonstop House Mix', artist: 'DJ', rank: 1),
      ]);
      final apple = _PublishedAppleChart()..emptyGenre = retry;
      await show(tester,
          chartProviders: MusicChartProviders(providers: [spotify, apple]));
      await selectFilter(tester, 'charts');
      await chooseChartSource(tester, MusicChartProvider.spotify);
      expect(apple.genres, isEmpty);
      expect(find.text('Nonstop House Mix'), findsNothing);
      await chooseChartGenre(tester, 'pop');
      if (retry) {
        final action = find.byKey(const ValueKey('music-chart-genre-retry'));
        expect(action, findsOneWidget);
        apple.emptyGenre = false;
        await tester.ensureVisible(action);
        await tester.tap(action);
        await tester.pumpAndSettle();
      }
      expect(find.text('Published Pop row'), findsOneWidget);
      final open = find.byKey(const ValueKey('music-home-open-chart'));
      await tester.ensureVisible(open);
      await tester.tap(open);
      await tester.pumpAndSettle();
      final page = tester
          .widget<MusicRankedChartPage>(find.byType(MusicRankedChartPage));
      expect(page.rows.entries, isEmpty);
      expect(page.appleRows!.entries.single.rank, 1);
      expect(spotify.requests, ['US']);
      expect(apple.requests, isEmpty);
      final requests = ['US/pop', if (retry) 'US/pop'];
      expect(apple.genres, requests);
      await tester.pageBack();
      await tester.pumpAndSettle();
      await selectFilter(tester, 'forYou');
      spotify.entries.add(const MusicChartEntry(
          title: 'Published Pop row', artist: 'Artist', rank: 37));
      await selectFilter(tester, 'charts');
      expect(
          find.byKey(const ValueKey('music-ranked-chart-37')), findsOneWidget);
      expect(apple.requests, ['US']);
      expect(apple.genres, requests);
    });
  }

  for (final refresh in [false, true]) {
    testWidgets(
        'a failed Spotify chart does not start a selected genre lookup (refresh: $refresh)',
        (tester) async {
      await tester.runAsync(() => const MusicChartPreferences(
          genres: {MusicChartProvider.spotify: 'pop'}).save(db));
      final spotify = _RankedChartFixture(
          MusicChartProvider.spotify, {'US'}, const [],
          held: true);
      addTearDown(() {
        for (final reply in spotify.replies) {
          if (!reply.isCompleted) reply.complete(const []);
        }
      });
      final apple = _PublishedAppleChart();
      await show(tester,
          chartProviders: MusicChartProviders(providers: [spotify, apple]));
      await selectFilter(tester, 'charts');
      await chooseChartSource(tester, MusicChartProvider.spotify,
          settle: false);
      await waitForMusicState(tester, () => spotify.replies.isNotEmpty,
          settle: false);
      expect(apple.genres, isEmpty);
      if (refresh) {
        spotify.replies.single.complete(const []);
        await tester.pumpAndSettle();
        expect(apple.genres, ['US/pop']);
        final action = find.byKey(const ValueKey('music-home-fresh-refresh'));
        await tester.ensureVisible(action);
        await tester.tap(action);
        await waitForMusicState(tester, () => spotify.replies.length == 2,
            settle: false);
      }
      spotify.replies.last.completeError(InvidiousServiceError('Busy',
          statusCode: 429, retryAfter: const Duration(minutes: 1)));
      await tester.pumpAndSettle();
      if (refresh) {
        expect(find.text('Published Pop row'), findsOneWidget);
        expect(
            find.text(
                'Could not refresh. Showing the previously loaded selection.'),
            findsOneWidget);
      } else {
        final retry = find.byKey(const ValueKey('music-home-fresh-retry'));
        expect(retry, findsOneWidget);
        await tester.pump(const Duration(minutes: 1));
        await tester.ensureVisible(retry);
        await tester.tap(retry);
        await waitForMusicState(tester, () => spotify.replies.length == 2,
            settle: false);
        final binding = tester.binding;
        binding.handleAppLifecycleStateChanged(AppLifecycleState.paused);
        await tester.pump();
        binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
        await tester.pumpAndSettle();
        expect(apple.genres, isEmpty);
        expect(retry, findsOneWidget);
      }
      expect(apple.genres, [if (refresh) 'US/pop']);
      expect(apple.requests, isEmpty);
    });
  }

  testWidgets(
      'A failed genre lookup can retry without reloading the ranked source',
      (tester) async {
    catalog.genreCollection = const [
      MusicTrack(
          videoId: 'foundlocal1',
          title: 'Instance pop song',
          artists: ['Performer'],
          isListed: true),
    ];
    final apple = _RankedChartFixture(MusicChartProvider.appleMusic, {'US'}, [],
        held: true);
    final spotify = _RankedChartFixture(MusicChartProvider.spotify, {
      'US'
    }, const [
      MusicChartEntry(title: 'Recovered song', artist: 'Artist', rank: 16),
    ]);
    await show(tester,
        chartProviders: MusicChartProviders(providers: [apple, spotify]));
    await selectFilter(tester, 'charts');
    await chooseChartSource(tester, MusicChartProvider.spotify);
    await chooseChartGenre(tester, 'pop', settle: false);
    apple.replies.single.complete(const []);
    await tester.pumpAndSettle();
    expect(find.text('Instance pop song'), findsOneWidget);
    expect(catalog.openedGenres, ['pop']);
    final retry = find.byKey(const ValueKey('music-chart-genre-retry'));
    await tester.ensureVisible(retry);
    await tester.tap(retry);
    await tester.pump();
    expect(apple.requests, ['US', 'US']);
    apple.replies.last.complete(const [
      MusicChartEntry(
          title: 'Recovered song', artist: 'Artist', rank: 1, genres: {'pop'}),
    ]);
    await tester.pumpAndSettle();
    expect(find.byKey(const ValueKey('music-ranked-chart-16')), findsOneWidget);
    expect(spotify.requests, ['US']);
  });

  testWidgets('A second genre response keeps a pending tap on a matching row',
      (tester) async {
    final apple = _PublishedAppleChart(held: true);
    const entry =
        MusicChartEntry(title: 'Published Pop row', artist: 'Artist', rank: 7);
    final spotify =
        _RankedChartFixture(MusicChartProvider.spotify, {'US'}, [entry]);
    final query = musicChartCatalogQuery(entry);
    final held =
        catalog.chartRecordingHolds[query] = Completer<List<MusicTrack>>();
    usePlayableMusicFixtures(db, verify: (_) async => true);
    await show(tester,
        chartProviders: MusicChartProviders(providers: [apple, spotify]));
    await selectFilter(tester, 'charts');
    await chooseChartSource(tester, MusicChartProvider.spotify, settle: false);
    await tester.pump();
    await chooseChartGenre(tester, 'pop', settle: false);
    final row = find.byKey(const ValueKey('music-ranked-chart-7'));
    await waitForMusicState(tester, () => row.evaluate().isNotEmpty,
        settle: false);
    await tester.ensureVisible(row);
    await tester.tap(row);
    await tester.pump();
    apple.replies.single.complete(const [
      MusicChartEntry(
          title: 'Unrelated',
          artist: 'Another artist',
          rank: 1,
          genres: {'pop'}),
    ]);
    await tester.pump();
    expect(row, findsOneWidget);
    held.complete(const [
      MusicTrack(
          videoId: 'chartmusic1',
          title: 'Published Pop row',
          artists: ['Artist'],
          isArtTrack: true,
          isListed: true),
    ]);
    await waitForMusicState(tester, () => router.pushed != null);
    expectSongQueue(['chartmusic1'], 0);
  });

  testWidgets('Filtered YouTube taps use the video even if two ranks collide',
      (tester) async {
    catalog.chartTracks = const [
      MusicTrack(
          videoId: 'chartmusic1',
          title: 'First song',
          artists: ['Artist'],
          playlistIndex: 1,
          isListed: true),
      MusicTrack(
          videoId: 'chartmusic2',
          title: 'Second song',
          artists: ['Artist'],
          playlistIndex: 1,
          isListed: true),
    ];
    final apple = _RankedChartFixture(MusicChartProvider.appleMusic, {
      'US'
    }, const [
      MusicChartEntry(
          title: 'First song', artist: 'Artist', rank: 1, genres: {'pop'}),
      MusicChartEntry(
          title: 'Second song', artist: 'Artist', rank: 2, genres: {'pop'}),
    ]);
    await show(tester, chartProviders: MusicChartProviders(providers: [apple]));
    await selectFilter(tester, 'charts');
    await chooseChartGenre(tester, 'pop');
    expect(
        find.byKey(const ValueKey('music-ranked-chart-2')), findsNWidgets(2));
    final row = find.text('First song');
    await tester.ensureVisible(row);
    await tester.tap(row);
    await waitForMusicState(tester, () => router.pushed != null);
    expectSongQueue(['chartmusic1'], 0);
    expect(catalog.chartRecordingQueries, isEmpty);
  });

  for (final provider in MusicChartProvider.values) {
    testWidgets(
        'Chart genre fills all 50 inline using distinct instance songs for ${provider.name}',
        (tester) async {
      await tester.runAsync(() =>
          MusicChartPreferences(provider: provider, genres: {provider: 'pop'})
              .save(db));
      final apple = _PublishedAppleChart();
      final charts = MusicChartProviders(providers: [
        apple,
        for (final source in [
          MusicChartProvider.spotify,
          MusicChartProvider.amazonMusic
        ])
          _RankedChartFixture(source, {
            'GLOBAL'
          }, const [
            MusicChartEntry(title: 'Other genre', artist: 'Artist', rank: 17),
          ]),
      ]);
      catalog.chartTracks = const [
        MusicTrack(
            videoId: 'charttrack1',
            title: 'Other genre',
            artists: ['Artist'],
            isListed: true),
      ];
      catalog.genreCollection = [
        const MusicTrack(
            videoId: 'dupchart001',
            title: 'Published Pop row',
            artists: ['Artist'],
            isListed: true),
        for (var i = 0; i < 50; i++)
          MusicTrack(
              videoId: 'popsong${i.toString().padLeft(4, '0')}',
              title: 'Instance song $i',
              artists: ['Artist $i'],
              isListed: true),
      ];
      await show(tester, chartProviders: charts);
      await selectFilter(tester, 'charts');
      final discovery = find.byKey(const ValueKey('music-chart-discovery'),
          skipOffstage: false);
      await waitForMusicState(
          tester,
          () =>
              discovery.evaluate().isNotEmpty &&
              tester
                      .widget<SliverList>(discovery)
                      .delegate
                      .estimatedChildCount ==
                  49);
      expect(catalog.openedGenres, ['pop']);
      expect(find.text('Published Pop row'), findsOneWidget);
      await tester.scrollUntilVisible(find.text('Instance song 0'), 220,
          scrollable: chartScroll());
      expect(find.text('Instance song 0'), findsOneWidget);
      expect(find.textContaining('Explore up to'), findsNothing);
      expect(find.byType(MusicRankedChartPage), findsNothing);
      await tester.scrollUntilVisible(find.text('Instance song 48'), 440,
          scrollable: chartScroll());
      await tester.pumpAndSettle();
      expect(find.text('Instance song 48').hitTestable(), findsOneWidget);
      expect(find.text('Instance song 49'), findsNothing);
      await tester.scrollUntilVisible(
          find.byKey(const ValueKey('music-home-filter-genres')), -440,
          scrollable: chartScroll());
      await selectFilter(tester, 'genres');
      expect(catalog.collectionGuards.single(), isFalse);
      expect(MusicChartPreferences.read(db).provider, provider);
      expect(MusicChartPreferences.read(db).genres[provider], 'pop');
    });
  }

  testWidgets(
      'Chart genre waits for ranks, streams extra songs and retires with the session',
      (tester) async {
    tester.view.physicalSize = const Size(320, 580);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    await tester.runAsync(() => const MusicChartPreferences(
        provider: MusicChartProvider.spotify,
        genres: {MusicChartProvider.spotify: 'pop'}).save(db));
    final spotify =
        _RankedChartFixture(MusicChartProvider.spotify, {'US'}, [], held: true);
    final finish = catalog.finishGenreCollection = Completer<void>();
    catalog.genreCollection = _genreTracks('pop');
    await show(tester,
        textScale: 1.7,
        chartProviders:
            MusicChartProviders(providers: [spotify, _PublishedAppleChart()]));
    await selectFilter(tester, 'charts');
    expect(spotify.replies.single.isCompleted, isFalse);
    expect(catalog.openedGenres, isEmpty);
    expect(
        find.byKey(const ValueKey('music-chart-explore-genre')), findsNothing);
    expect(tester.takeException(), isNull);
    spotify.replies.first.complete(const [
      MusicChartEntry(title: 'Other genre', artist: 'Artist', rank: 4),
    ]);
    await waitForMusicState(tester, () => catalog.openedGenres.isNotEmpty,
        settle: false);
    await tester.scrollUntilVisible(find.text('pop recording 1'), 220,
        scrollable: chartScroll());
    expect(find.text('pop recording 1'), findsOneWidget);
    expect(
        find.byKey(const ValueKey('music-genre-collection-loading'),
            skipOffstage: false),
        findsOneWidget);
    expect(catalog.collectionGuards.single(), isTrue);
    await app.change(tester, app.state.copyWith(sessionRevision: 1));
    await tester.pumpAndSettle();
    expect(catalog.collectionGuards.single(), isFalse);
    expect(find.text('pop recording 1'), findsNothing);
    finish.complete();
    await tester.pumpAndSettle();
    expect(find.text('pop recording 1'), findsNothing);
  });

  testWidgets('a YouTube genre set is replaced in a separate Apple section',
      (tester) async {
    catalog.publishedGenres = true;
    catalog.chartTracks = [
      for (var i = 0; i < 50; i++)
        MusicTrack(
            videoId: 'ytsong${i.toString().padLeft(5, '0')}',
            title: i == 0 ? 'Evening (Nonstop House Mix)' : 'Single $i',
            artists: ['Artist $i'],
            durationSeconds: 215,
            playlistIndex: i,
            isListed: true),
    ];
    final apple = _PublishedAppleChart();
    await show(tester, chartProviders: MusicChartProviders(providers: [apple]));
    await selectFilter(tester, 'charts');
    await chooseChartGenre(tester, 'pop');
    expect(apple.genres, ['US/pop']);
    expect(find.text('Single 1'), findsOneWidget);
    expect(find.text('Published genre chart'), findsNothing);
    expect(find.textContaining('Genre matches from Apple Music'), findsNothing);
    expect(find.text('Evening (Nonstop House Mix)'), findsNothing);
    expect(
        find.byKey(const ValueKey('music-chart-genre-counts')), findsNothing);
    final open = find.byKey(const ValueKey('music-home-open-chart'));
    await tester.ensureVisible(open);
    await tester.tap(open);
    await tester.pumpAndSettle();
    expect(
        tester
            .widget<MusicRankedChartPage>(find.byType(MusicRankedChartPage))
            .rows
            .entries,
        hasLength(49));
    expect(find.textContaining('49 songs'), findsNothing);
    expect(find.text('Published genre chart'), findsNothing);
    expect(find.textContaining('Genre matches from Apple Music'), findsNothing);
    await tester.scrollUntilVisible(find.text('Published Pop row'), 480,
        scrollable: find
            .descendant(
                of: find.byType(CustomScrollView),
                matching: find.byType(Scrollable))
            .first);
    expect(find.byKey(const ValueKey('music-chart-apple-section')),
        findsOneWidget);
    expect(
        find.descendant(
            of: find.byKey(const ValueKey('music-chart-apple-section')),
            matching: find.textContaining('United States of America')),
        findsOneWidget);
    expect(find.text('Published Pop row'), findsOneWidget);
  });

  testWidgets('resumed genre rows stay active during a slow chart supplement',
      (tester) async {
    catalog.publishedGenres = true;
    catalog.chartTracks = [_JazzTrack(0)];
    final apple = _PublishedAppleChart()..holdGenre = true;
    addTearDown(() {
      for (final result in apple.replies) {
        if (!result.isCompleted) result.complete(const []);
      }
    });
    await show(tester, chartProviders: MusicChartProviders(providers: [apple]));
    await selectFilter(tester, 'charts');
    await chooseChartGenre(tester, 'pop', settle: false);
    await waitForMusicState(tester, () => apple.replies.isNotEmpty,
        settle: false, step: const Duration(milliseconds: 100));
    await tester.pump();
    final open = find.byKey(const ValueKey('music-home-open-chart'));
    await tester.ensureVisible(open);
    await tester.tap(open);
    final page = find.byType(MusicRankedChartPage);
    await waitForMusicState(tester, () => page.evaluate().isNotEmpty,
        settle: false);
    await tester.pump(kThemeAnimationDuration);
    final binding = tester.binding;
    binding.handleAppLifecycleStateChanged(AppLifecycleState.paused);
    await tester.pump();
    binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
    await waitForMusicState(tester, () => apple.replies.length == 2,
        settle: false);
    await tester.pump();
    expect(tester.widget<MusicRankedChartPage>(page).rows.isCurrent(), isTrue);
    final song = find.descendant(of: page, matching: find.text('Jazz song 0'));
    expect(song, findsOneWidget);
    await tester.ensureVisible(song);
    await tester.tap(song);
    await waitForMusicState(tester, () => router.pushed != null, settle: false);
    expectSongQueue(['jazzrow0000'], 0);
    expect(apple.genres, ['US/pop', 'US/pop']);
    for (final result in apple.replies) {
      result.complete(apple.entries);
    }
    await tester.pumpAndSettle();
  });

  testWidgets('a published YouTube genre fills without the Apple overall feed',
      (tester) async {
    catalog.publishedGenres = true;
    catalog.chartTracks = [
      for (var i = 0; i < 48; i++)
        MusicTrack(
            videoId: 'poprow${i.toString().padLeft(5, '0')}',
            title: 'Single $i',
            artists: ['Artist $i'],
            durationSeconds: 215,
            playlistIndex: i,
            isListed: true),
    ];
    final apple = _PublishedAppleChart(held: true)..store = true;
    await show(tester, chartProviders: MusicChartProviders(providers: [apple]));
    await selectFilter(tester, 'charts');
    await chooseChartGenre(tester, 'pop', settle: false);
    await waitForMusicState(tester, () => apple.genres.isNotEmpty,
        settle: false, step: const Duration(milliseconds: 100));
    await tester.pump();
    final storeRequests = apple.storeRequests;
    for (final reply in apple.replies) {
      reply.complete(apple.entries);
    }
    await tester.pumpAndSettle();
    expect(storeRequests, 1);
    expect(apple.requests, isEmpty);
    final open = find.byKey(const ValueKey('music-home-open-chart'));
    await tester.ensureVisible(open);
    await tester.tap(open);
    await tester.pumpAndSettle();
    final page =
        tester.widget<MusicRankedChartPage>(find.byType(MusicRankedChartPage));
    expect(page.rows.entries, hasLength(48));
    expect(page.appleRows!.entries.single.title, 'Published Pop row');
    expect(page.storeRows!.entries.single.title, 'Store single');
    await expectLastRowAfterResize(tester, collectionScroll(), 'Store single');

    // This storefront has no Jazz ranking. Keep the published YouTube
    // rows without starting an overall lookup or reusing the Pop sections.
    await tester.pageBack();
    await tester.pumpAndSettle();
    await chooseChartGenre(tester, 'jazz');
    expect(apple.genres, ['US/pop']);
    expect(apple.requests, isEmpty);
    expect(apple.storeRequests, 1);
    expect(find.text('Single 0'), findsOneWidget);
  });

  testWidgets(
      'YouTube genre fills a filtered gap without reviving hidden songs',
      (tester) async {
    await tester.runAsync(installCommunityMusicFilters);
    catalog.publishedGenres = true;
    catalog.chartTracks = [
      const MusicTrack(
          videoId: 'hiddenSong1',
          title: 'Hidden chart song',
          artists: ['Artist'],
          uploaderChannelId: musicListedUploader,
          playlistIndex: 0),
      for (var i = 1; i < 50; i++) _JazzTrack(i),
    ];
    final apple = _PublishedAppleChart();
    await show(tester, chartProviders: MusicChartProviders(providers: [apple]));
    await selectFilter(tester, 'charts');
    await chooseChartGenre(tester, 'pop');
    expect(apple.genres, ['US/pop']);
    expect(find.text('Hidden chart song'), findsNothing);
    final open = find.byKey(const ValueKey('music-home-open-chart'));
    await tester.ensureVisible(open);
    await tester.tap(open);
    await tester.pumpAndSettle();
    final page =
        tester.widget<MusicRankedChartPage>(find.byType(MusicRankedChartPage));
    expect(page.rows.entries, hasLength(49));
    expect(page.rows.entries.first.rank, 2);
    expect(page.appleRows!.entries.single.title, 'Published Pop row');
    await tester.runAsync(() =>
        communityFilters.setAction(CommunityRule.music, CommunityAction.label));
    await tester.pumpAndSettle();
    final restored =
        tester.widget<MusicRankedChartPage>(find.byType(MusicRankedChartPage));
    expect(restored.rows.entries, hasLength(50));
    expect(restored.appleRows, isNull);
    expect(find.text('Hidden chart song'), findsOneWidget);
    await tester.pageBack();
    await tester.pumpAndSettle();
    expect(find.text('Hidden chart song'), findsOneWidget);
    expect(
        find.byKey(const ValueKey('music-chart-genre-counts')), findsNothing);
    expect(apple.genres, ['US/pop']);
  });

  testWidgets('YouTube Jazz opens the published 50 without an Apple lookup',
      (tester) async {
    catalog.publishedGenres = true;
    final tracks = List.generate(50, _JazzTrack.new);
    catalog.chartTracks = tracks;
    final apple = _PublishedAppleChart();
    await show(tester, chartProviders: MusicChartProviders(providers: [apple]));
    await selectFilter(tester, 'charts');
    await chooseChartGenre(tester, 'jazz');
    expect(catalog.chartRequests.last, usMusicGenreCharts['jazz']);
    expect(apple.requests, isEmpty);
    expect(find.text('Top 50 music videos'), findsOneWidget);
    final open = find.byKey(const ValueKey('music-home-open-chart'));
    await tester.ensureVisible(open);
    await tester.tap(open);
    await tester.pumpAndSettle();
    expect(
        tester
            .widget<MusicRankedChartPage>(find.byType(MusicRankedChartPage))
            .rows
            .entries,
        hasLength(50));
    expect(find.textContaining('50 songs'), findsNothing);
    expect(find.text('Jazz song 0'), findsOneWidget);
    final chart = find.byType(MusicRankedChartPage);
    final page = tester.widget<MusicRankedChartPage>(chart);
    int reads() => tracks.fold(0, (sum, track) => sum + track.artistReads);
    final before = reads();
    for (var i = 0; i < 20; i++) {
      expect(page.rows.isCurrent(), isTrue);
    }
    expect(reads() - before, 0);
    tester.platformDispatcher.localesTestValue = [const Locale('ar')];
    addTearDown(tester.platformDispatcher.clearLocalesTestValue);
    await tester.pumpAndSettle();
    expect(Localizations.localeOf(tester.element(chart)).languageCode, 'ar');
    expect(page.rows.isCurrent(), isTrue);
    expect(find.text('Jazz song 0'), findsOneWidget);
    final scroll =
        find.descendant(of: chart, matching: find.byType(Scrollable)).first;
    ScrollPosition position() => tester.state<ScrollableState>(scroll).position;
    position().jumpTo(810);
    await tester.pumpAndSettle();
    final offset = position().pixels;
    expect(offset, greaterThan(0));
    tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.inactive);
    await tester.pump();
    tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.paused);
    await tester.pump();
    tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
    await tester.pumpAndSettle();
    expect(position().pixels, offset);
    expect(apple.requests, isEmpty);
    await tester.binding.handlePopRoute();
    await tester.pumpAndSettle();
    await chooseChartGenre(tester, 'all');
    expect(page.rows.isCurrent(), isFalse);
    expect(catalog.chartRequests.last,
        musicCharts.firstWhere((row) => row.countryCode == 'US').playlistId);
  });

  for (final (kind, ranks) in [
    ('prefiltered', [2, 3]),
    ('genuinely short', [1, 2]),
    ('empty', <int>[]),
  ]) {
    testWidgets('a completed $kind YouTube genre can use Apple songs',
        (tester) async {
      catalog.publishedGenres = true;
      catalog.chartTracks = const [];
      final apple = _PublishedAppleChart();
      await show(tester,
          chartProviders: MusicChartProviders(providers: [apple]));
      await selectFilter(tester, 'charts');
      final pending = catalog.chartResponse = Completer<List<MusicTrack>>();
      addTearDown(() {
        if (!pending.isCompleted) pending.complete(const []);
      });
      await chooseChartGenre(tester, 'pop', settle: false);
      await waitForMusicState(tester,
          () => catalog.chartRequests.contains(usMusicGenreCharts['pop']),
          settle: false, step: const Duration(milliseconds: 100));
      final songs = [
        for (final rank in ranks)
          MusicTrack(
              videoId: 'genrechart$rank',
              title: 'Source song $rank',
              playlistIndex: rank - 1,
              durationSeconds: 190,
              isListed: true,
              artists: const ['Source artist']),
      ];
      if (songs.isNotEmpty) catalog.chartPartial?.call([songs.first]);
      await tester.pump();
      expect(apple.genres, isEmpty);
      pending.complete(songs);
      await waitForMusicState(tester, () => apple.genres.isNotEmpty);
      expect(apple.genres, ['US/pop']);
      final open = find.byKey(const ValueKey('music-home-open-chart'));
      await tester.ensureVisible(open);
      await tester.tap(open);
      await tester.pumpAndSettle();
      expect(find.byKey(const ValueKey('music-chart-apple-section')),
          findsOneWidget);
      expect(find.text('Published Pop row'), findsOneWidget);
      for (final rank in ranks) {
        expect(
            find.descendant(
                of: find.byKey(ValueKey('music-ranked-chart-$rank')),
                matching: find.text('Source song $rank')),
            findsOneWidget);
      }
    });
  }

  testWidgets(
      'an open YouTube genre replaces a newly identified set with a separate Apple recording',
      (tester) async {
    catalog.publishedGenres = true;
    final source = catalog.chartTracks = [
      for (var i = 0; i < 50; i++)
        MusicTrack(
            videoId: 'ytgen${i.toString().padLeft(6, '0')}',
            title: i == 0 ? 'Published Pop row' : 'YouTube single $i',
            artists: const ['Artist'],
            durationSeconds: 210,
            playlistIndex: i,
            isListed: true),
    ];
    final apple = _PublishedAppleChart();
    await show(tester, chartProviders: MusicChartProviders(providers: [apple]));
    await selectFilter(tester, 'charts');
    await chooseChartGenre(tester, 'pop');
    expect(apple.genres, isEmpty);
    final open = find.byKey(const ValueKey('music-home-open-chart'));
    await tester.ensureVisible(open);
    await tester.tap(open);
    await tester.pumpAndSettle();
    expect(find.text('Published Pop row'), findsOneWidget);
    final primary =
        (await tester.runAsync(() => db.getCurrentlySelectedServer()))!;
    MusicRecommendationPlayability.forProfile(db, db.profileId).recordPlayback(
        source.first.toVideo().copyWith(
            lengthSeconds: 4200,
            description: 'Tracklist:\n0:00 North\n4:00 West'),
        BackendPlayback(primary),
        MusicPlayabilityOutcome.played);
    await waitForMusicState(tester, () => apple.genres.isNotEmpty);
    expect(
        tester
            .widget<MusicRankedChartPage>(find.byType(MusicRankedChartPage))
            .rows
            .entries,
        hasLength(49));
    expect(find.textContaining('49 songs'), findsNothing);
    await tester.scrollUntilVisible(find.text('Published Pop row'), 480,
        scrollable: find
            .descendant(
                of: find.byType(CustomScrollView),
                matching: find.byType(Scrollable))
            .first);
    expect(find.byKey(const ValueKey('music-chart-apple-section')),
        findsOneWidget);
    expect(apple.genres, ['US/pop']);
    await tester.pageBack();
    await tester.pumpAndSettle();
    final pending = catalog.chartResponse = Completer<List<MusicTrack>>();
    addTearDown(() {
      if (!pending.isCompleted) pending.complete(const []);
    });
    final refresh = find.byKey(const ValueKey('music-home-fresh-refresh'));
    await tester.ensureVisible(refresh);
    await tester.tap(refresh);
    await tester.pump();
    expect(apple.genres, ['US/pop']);
    pending.complete([
      MusicTrack(
          videoId: 'currentpop1',
          title: 'New #1',
          artists: const ['Artist'],
          durationSeconds: 210,
          playlistIndex: 0,
          isListed: true),
      ...source.skip(1),
    ]);
    await waitForMusicState(
        tester, () => find.text('New #1').evaluate().isNotEmpty);
    expect(apple.genres, ['US/pop']);
  });

  testWidgets(
      'returning to a recent genre keeps songs visible while a new page loads',
      (tester) async {
    catalog.publishedGenres = true;
    catalog.chartTracks = [_JazzTrack(1), _JazzTrack(2)];
    await show(tester);
    await selectFilter(tester, 'genres');
    Future<void> open(int index) async {
      final tile = find.byKey(ValueKey('music-explore-$index'));
      await tester.ensureVisible(tile);
      await tester.tap(tile);
      await tester.pumpAndSettle();
    }

    await open(1);
    expect(find.text('Jazz song 1'), findsOneWidget);
    await tester.pageBack();
    await tester.pumpAndSettle();
    catalog.chartTracks = [_JazzTrack(3)];
    await open(0);
    expect(find.text('Jazz song 3'), findsOneWidget);
    await tester.pageBack();
    await tester.pumpAndSettle();
    final pending = catalog.chartResponse = Completer<List<MusicTrack>>();
    await open(1);
    expect(find.text('Jazz song 1'), findsOneWidget);
    expect(find.text('Jazz song 3'), findsNothing);
    final progress =
        find.byKey(const ValueKey('music-genre-collection-loading'));
    expect(tester.widget<LinearProgressIndicator>(progress).value, 2 / 50);
    pending.complete([_JazzTrack(4)]);
    await tester.pumpAndSettle();
    expect(find.text('Jazz song 4'), findsOneWidget);
    expect(find.text('Jazz song 1'), findsNothing);
    expect(progress, findsNothing);
  });

  testWidgets(
      'a reopened genre shows verified songs immediately, drops old songs on revocation',
      (tester) async {
    catalog.publishedGenres = true;
    catalog.chartTracks = [_JazzTrack(1), _JazzTrack(2)];
    await show(tester);
    await selectFilter(tester, 'genres');
    final jazz = find.byKey(const ValueKey('music-explore-1'));
    Future<void> open() async {
      await tester.ensureVisible(jazz);
      await tester.tap(jazz);
      await tester.pumpAndSettle();
    }

    await open();
    expect(find.text('Jazz song 1'), findsOneWidget);
    await tester.pageBack();
    await tester.pumpAndSettle();
    final pending = catalog.chartResponse = Completer<List<MusicTrack>>();
    await open();
    expect(
        catalog.chartRequests.where((row) => row == usMusicGenreCharts['jazz']),
        hasLength(2));
    expect(find.byKey(const ValueKey('music-genre-collection-loading')),
        findsOneWidget);
    expect(find.text('Jazz song 1'), findsOneWidget);
    pending.completeError(const MusicPlaylistAccessChanged());
    await tester.pumpAndSettle();
    expect(find.text('Jazz song 1'), findsNothing);
    await tester.pageBack();
    await tester.pumpAndSettle();
    final after = catalog.chartResponse = Completer<List<MusicTrack>>();
    await open();
    expect(find.text('Jazz song 1'), findsNothing);
    after.complete([_JazzTrack(3)]);
    await tester.pumpAndSettle();
    expect(find.text('Jazz song 3'), findsOneWidget);
    expect(find.text('Jazz song 1'), findsNothing);
  });

  for (final count in [48, 50]) {
    testWidgets(
        'selected Jazz fills 50 from $count published songs and verified additions',
        (tester) async {
      catalog.publishedGenres = true;
      catalog.chartTracks = [
        for (var i = 0; i < count; i++)
          MusicTrack(
              videoId: 'jazzrow${i.toString().padLeft(4, '0')}',
              title: 'Jazz song $i',
              artists: ['Artist $i'],
              durationSeconds: 215,
              playlistIndex: i,
              isListed: true),
      ];
      catalog.genreCollection = [
        catalog.chartTracks!.first,
        ..._genreTracks('jazz')
      ];
      await show(tester);
      await selectFilter(tester, 'genres');
      expect(catalog.genres, isNot(contains('jazz')));
      final jazz = find.byKey(const ValueKey('music-explore-1'));
      await tester.ensureVisible(jazz);
      await tester.tap(jazz);
      await waitForMusicState(
          tester, () => find.text('50 songs').evaluate().isNotEmpty);
      expect(catalog.chartRequests.last, usMusicGenreCharts['jazz']);
      expect(catalog.openedGenres, count == 50 ? isEmpty : ['jazz']);
      expect(find.text('Jazz song 0'), findsOneWidget);
      if (count == 50) {
        await expectLastRowAfterResize(
            tester, collectionScroll(), 'Jazz song 49');
      }
      expect(find.byKey(const ValueKey('music-genre-collection-loading')),
          findsNothing);
      await tester.pageBack();
      await tester.pumpAndSettle();
    });
  }

  for (final match in [false, true]) {
    testWidgets('Sparse chart opens a separate Apple section (match: $match)',
        (tester) async {
      final spotify = _RankedChartFixture(MusicChartProvider.spotify, {
        'US'
      }, [
        MusicChartEntry(
            title: match ? 'Matched' : 'Unrelated', artist: 'Artist', rank: 17),
      ]);
      final apple = _PublishedAppleChart();
      apple.matchAdditional = match;
      await show(tester,
          chartProviders: MusicChartProviders(providers: [apple, spotify]));
      await selectFilter(tester, 'charts');
      await chooseChartSource(tester, MusicChartProvider.spotify);
      await chooseChartGenre(tester, 'pop');
      final open = find.byKey(const ValueKey('music-home-open-chart'));
      await tester.ensureVisible(open);
      await tester.tap(open);
      await tester.pumpAndSettle();
      expect(find.byKey(const ValueKey('music-chart-apple-section')),
          findsOneWidget);
      expect(find.text('Published Pop row'), findsOneWidget);
      expect(find.text('Unrelated'), findsNothing);
      expect(find.byKey(const ValueKey('music-ranked-chart-17')),
          match ? findsOneWidget : findsNothing);
      expect(apple.genres, ['US/pop']);
      await tester.pageBack();
      await tester.pumpAndSettle();
    });
  }

  for (final (provider, count, hasSet) in [
    (MusicChartProvider.appleMusic, 50, true),
    (MusicChartProvider.spotify, 50, true),
    (MusicChartProvider.amazonMusic, 51, true),
    (MusicChartProvider.appleMusic, 50, false),
  ]) {
    testWidgets(
        'overall ${provider.name} keeps published singles (set: $hasSet)',
        (tester) async {
      final source =
          _RankedChartFixture(provider, {'US', 'GLOBAL'}, const [], held: true);
      final rows = [
        for (var rank = 1; rank <= count; rank++)
          MusicChartEntry(
              id: 'id-$rank',
              title: switch (rank) {
                2 when hasSet => 'Nonstop House Mix',
                3 => 'Evening (Club Mix)',
                4 => 'Morning (Original Mix)',
                _ => 'Song $rank',
              },
              album: 'Summer Compilation',
              artist: 'Artist',
              rank: rank),
      ];
      await show(tester,
          chartProviders: MusicChartProviders(providers: [source]));
      await selectFilter(tester, 'charts');
      await chooseChartSource(tester, provider, settle: false);
      await waitForMusicState(tester, () => source.replies.isNotEmpty,
          settle: false);
      source.replies.single.complete(rows);
      await tester.pumpAndSettle();
      final singles = rows.where((entry) => !hasSet || entry.rank != 2);
      expect(
          tester
              .widget<MusicRankedChartRows>(find.byType(MusicRankedChartRows))
              .entries,
          singles);
      final open = find.byKey(const ValueKey('music-home-open-chart'));
      await tester.ensureVisible(open);
      await tester.tap(open);
      await tester.pumpAndSettle();
      final page = tester
          .widget<MusicRankedChartPage>(find.byType(MusicRankedChartPage));
      expect(page.rows.entries, singles);
      expect(source.requests, hasLength(1));
    });
  }

  testWidgets('genre charts skip sets without renumbering the next single',
      (tester) async {
    final apple = _PublishedAppleChart()..includeCollection = true;
    await show(tester, chartProviders: MusicChartProviders(providers: [apple]));
    await selectFilter(tester, 'charts');
    await chooseChartSource(tester, MusicChartProvider.appleMusic);
    await chooseChartGenre(tester, 'pop');
    expect(find.text('Nonstop House Mix'), findsNothing);
    expect(find.byKey(const ValueKey('music-ranked-chart-2')), findsNothing);
    expect(find.text('Evening (Club Mix)'), findsOneWidget);
    expect(find.byKey(const ValueKey('music-ranked-chart-3')), findsOneWidget);
  });

  for (final source in [
    MusicChartProvider.appleMusic,
    MusicChartProvider.spotify,
    MusicChartProvider.amazonMusic,
    MusicChartProvider.youtubeMusic
  ]) {
    testWidgets(
        'separate iTunes section keeps original ranks for ${source.name}',
        (tester) async {
      catalog.chartTracks = const [
        MusicTrack(
            videoId: 'chartmusic1',
            title: 'Unrelated',
            artists: ['Artist'],
            playlistIndex: 0,
            isListed: true)
      ];
      final apple = _PublishedAppleChart()
        ..store = true
        ..includeCollection = true;
      await show(tester,
          chartProviders: MusicChartProviders(providers: [
            apple,
            if (source != MusicChartProvider.appleMusic &&
                source != MusicChartProvider.youtubeMusic)
              _RankedChartFixture(source, {
                'US',
                'GLOBAL'
              }, const [
                MusicChartEntry(title: 'Unrelated', artist: 'Artist', rank: 17)
              ]),
          ]));
      await selectFilter(tester, 'charts');
      if (source != MusicChartProvider.youtubeMusic) {
        await chooseChartSource(tester, source);
      }
      expect(apple.storeRequests, 0);
      await chooseChartGenre(tester, 'pop');
      expect(apple.storeRequests, 1);
      final open = find.byKey(const ValueKey('music-home-open-chart'));
      await tester.ensureVisible(open);
      await tester.tap(open);
      await tester.pumpAndSettle();
      expect(find.text('Published Pop row'), findsOneWidget);
      expect(find.text('Nonstop House Mix'), findsNothing);
      expect(find.byKey(const ValueKey('music-chart-store-section')),
          findsOneWidget);
      expect(find.textContaining('iTunes Store'), findsOneWidget);
      expect(find.text('Store single'), findsOneWidget);
      expect(
          find.byKey(const ValueKey('music-ranked-chart-9')), findsOneWidget);
    });
  }

  testWidgets('Store supplement reuses a completed genre after switching back',
      (tester) async {
    final apple = _PublishedAppleChart()..store = true;
    await show(tester, chartProviders: MusicChartProviders(providers: [apple]));
    await selectFilter(tester, 'charts');
    await chooseChartSource(tester, MusicChartProvider.appleMusic);
    await chooseChartGenre(tester, 'pop');
    expect(apple.storeRequests, 1);
    await chooseChartGenre(tester, 'all');
    await chooseChartGenre(tester, 'pop');
    expect(apple.genres, ['US/pop']);
    expect(apple.storeRequests, 1);

    final open = find.byKey(const ValueKey('music-home-open-chart'));
    await tester.ensureVisible(open);
    await tester.tap(open);
    await tester.pumpAndSettle();
    expect(find.text('Published Pop row'), findsOneWidget);
    expect(find.text('Store single'), findsOneWidget);
  });

  testWidgets('Store supplement checks expiry on visit and honors refresh',
      (tester) async {
    var now = DateTime.utc(2026);
    final apple = _PublishedAppleChart()..store = true;
    await show(tester,
        chartProviders:
            MusicChartProviders(providers: [apple], now: () => now));
    await selectFilter(tester, 'charts');
    await chooseChartSource(tester, MusicChartProvider.appleMusic);
    await chooseChartGenre(tester, 'pop');
    await selectFilter(tester, 'forYou');
    await selectFilter(tester, 'charts');
    expect(apple.storeRequests, 1);
    await selectFilter(tester, 'forYou');
    now = now.add(const Duration(minutes: 10));
    await tester.pumpAndSettle();
    expect(apple.storeRequests, 1);
    await selectFilter(tester, 'charts');
    expect(apple.genres, hasLength(2));
    expect(apple.storeRequests, 2);

    final refresh = find.byKey(const ValueKey('music-home-fresh-refresh'));
    await tester.ensureVisible(refresh);
    await tester.tap(refresh);
    await tester.pumpAndSettle();
    expect(apple.genres, hasLength(3));
    expect(apple.storeRequests, 3);
  });

  testWidgets('Apple Pop displays its published genre list and ranks',
      (tester) async {
    final apple = _PublishedAppleChart();
    await show(tester, chartProviders: MusicChartProviders(providers: [apple]));
    await selectFilter(tester, 'charts');
    await chooseChartSource(tester, MusicChartProvider.appleMusic);
    expect(find.text('Overall only'), findsOneWidget);
    await chooseChartGenre(tester, 'pop');
    expect(apple.requests, ['US']);
    expect(apple.genres, ['US/pop']);
    expect(find.text('Published genre chart'), findsNothing);
    expect(find.text('Overall only'), findsNothing);
    expect(find.text('Published Pop row'), findsOneWidget);
    expect(find.byKey(const ValueKey('music-ranked-chart-1')), findsOneWidget);
    expect(
        find.textContaining('Filtered from the overall chart'), findsNothing);
  });

  testWidgets('YouTube Pop confirms decorated titles without hiding versions',
      (tester) async {
    catalog.chartTracks = const [
      MusicTrack(
          videoId: 'chartmusic1',
          title: 'Wham! - Last Christmas (Official Video)',
          artists: ['WHAM!'],
          playlistIndex: 1,
          isListed: true),
      MusicTrack(
          videoId: 'chartmusic2',
          title: 'The Ronettes - Sleigh Ride (Official Music Video)',
          artists: ['The Ronettes - Topic'],
          playlistIndex: 12,
          isListed: true),
      MusicTrack(
          videoId: 'chartmusic3',
          title: 'The Ronettes - Sleigh Ride (Live) (Official Music Video)',
          artists: ['The Ronettes'],
          playlistIndex: 19,
          isListed: true),
    ];
    final apple = _RankedChartFixture(MusicChartProvider.appleMusic, {
      'US'
    }, const [
      MusicChartEntry(
          title: 'Last Christmas', artist: 'Wham!', rank: 3, genres: {'pop'}),
      MusicChartEntry(
          title: 'Sleigh Ride',
          artist: 'The Ronettes',
          rank: 8,
          genres: {'pop'}),
    ]);
    await show(tester, chartProviders: MusicChartProviders(providers: [apple]));
    await selectFilter(tester, 'charts');
    await chooseChartGenre(tester, 'pop');
    expect(apple.requests, ['US']);
    expect(chartGenre('Pop'), findsOneWidget);
    expect(find.byKey(const ValueKey('music-ranked-chart-2')), findsOneWidget);
    expect(find.byKey(const ValueKey('music-ranked-chart-13')), findsOneWidget);
    expect(find.byKey(const ValueKey('music-ranked-chart-20')), findsNothing);
  });

  testWidgets(
      'Chart tap tries playable copies with incomplete or conflicting release IDs',
      (tester) async {
    final spotify = _RankedChartFixture(MusicChartProvider.spotify, {
      'US'
    }, const [
      MusicChartEntry(
          title: 'Same title', artist: 'Exact artist', album: 'Debut', rank: 4),
      MusicChartEntry(title: 'Topic search', artist: 'Exact artist', rank: 9),
      MusicChartEntry(title: 'Ambiguous song', artist: 'Exact artist', rank: 7),
      MusicChartEntry(
          title: 'Conflicting release', artist: 'Exact artist', rank: 8),
      MusicChartEntry(title: 'Namesake', artist: 'Exact artist', rank: 10),
    ]);
    catalog.chartRecordingMatches['Same title Exact artist'] = const [
      MusicTrack(
          videoId: 'wrongartist',
          title: 'Same title',
          artists: ['Other artist'],
          albumTitle: 'Debut',
          isArtTrack: true,
          isListed: true),
      MusicTrack(
          videoId: 'wrongversn1',
          title: 'Same title (Live)',
          artists: ['Exact artist'],
          albumTitle: 'Debut',
          isArtTrack: true,
          isListed: true),
      MusicTrack(
          videoId: 'offlinebad1',
          title: 'Same title',
          artists: ['Exact artist'],
          albumTitle: 'Debut',
          durationSeconds: 212,
          isArtTrack: true,
          isListed: true),
      MusicTrack(
          videoId: 'righttrack1',
          title: 'Same title',
          artists: ['Exact artist'],
          albumTitle: 'Debut',
          durationSeconds: 213,
          isArtTrack: true,
          isListed: true),
    ];
    catalog.chartRecordingMatches['Ambiguous song Exact artist'] = const [
      MusicTrack(
          videoId: 'artisttrack',
          title: 'Ambiguous song',
          artists: ['Exact artist'],
          isArtTrack: true,
          isListed: true),
      MusicTrack(
          videoId: 'artistothr1',
          title: 'Ambiguous song',
          artists: ['Exact artist'],
          isArtTrack: true,
          isListed: true),
    ];
    catalog.chartRecordingMatches['Conflicting release Exact artist'] = const [
      MusicTrack(
          videoId: 'conflict001',
          title: 'Conflicting release',
          artists: ['Exact artist'],
          albumTitle: 'Identical release title',
          albumPlaylistId: 'OLAK5uy_original_release',
          durationSeconds: 212,
          isArtTrack: true,
          isListed: true),
      MusicTrack(
          videoId: 'conflict002',
          title: 'Conflicting release',
          artists: ['Exact artist'],
          albumTitle: 'Identical release title',
          albumPlaylistId: 'OLAK5uy_conflicting_release',
          durationSeconds: 212,
          isArtTrack: true,
          isListed: true),
    ];
    const deadTopic = MusicTrack(
        videoId: 'topicdead01',
        title: 'Topic search',
        artists: ['Exact artist'],
        albumTitle: 'Confirmed release',
        durationSeconds: 191,
        isArtTrack: true,
        isListed: true);
    catalog.chartRecordingMatches['Topic search Exact artist'] = [deadTopic];
    catalog.chartRecordingMatches['Topic search Exact artist Topic'] = const [
      deadTopic,
      MusicTrack(
          videoId: 'remixtrack1',
          title: 'Topic search (Remix)',
          artists: ['Exact artist'],
          albumTitle: 'Confirmed release',
          durationSeconds: 191,
          isArtTrack: true,
          isListed: true),
      MusicTrack(
          videoId: 'topicgood01',
          title: 'Topic search',
          artists: ['Exact artist'],
          albumTitle: 'Confirmed release',
          durationSeconds: 192,
          isArtTrack: true,
          isListed: true),
    ];
    catalog.chartRecordingMatches['Namesake Exact artist'] = const [
      MusicTrack(
          videoId: 'namesake001',
          title: 'Namesake',
          artists: ['Unrelated artist'],
          isArtTrack: true,
          isListed: true),
    ];
    final probes = <String>[];
    usePlayableMusicFixtures(db, verify: (song) async {
      probes.add(song.videoId);
      return const {
        'righttrack1',
        'topicgood01',
        'artistothr1',
        'conflict002',
        'namesake001',
      }.contains(song.videoId);
    });
    await show(tester,
        chartProviders: MusicChartProviders(providers: [spotify]));
    await selectFilter(tester, 'charts');
    await chooseChartSource(tester, MusicChartProvider.spotify);
    final correct = find.byKey(const ValueKey('music-ranked-chart-4'));
    await tester.ensureVisible(correct);
    await waitForMusicState(
        tester,
        () => find
            .descendant(
                of: correct,
                matching: find.byTooltip('YouTube Music · Official audio'))
            .evaluate()
            .isNotEmpty);
    expect(catalog.chartRecordingQueries, contains('Same title Exact artist'));
    expect(router.pushed, isNull);
    expect(player.plays, isEmpty);
    int lookups(String query) =>
        catalog.chartRecordingQueries.where((item) => item == query).length;
    final preparedLookups = lookups('Same title Exact artist');
    await tester.tap(correct);
    await waitForMusicState(tester, () => router.pushed != null);
    expectSongQueue(['righttrack1'], 0);
    expect(lookups('Same title Exact artist'), preparedLookups);
    expect(probes, containsAllInOrder(['offlinebad1', 'righttrack1']));

    for (final (rank, second) in [
      (7, 'artistothr1'),
      (8, 'conflict002'),
      (9, 'topicgood01'),
    ]) {
      router.pushed = null;
      final row = find.byKey(ValueKey('music-ranked-chart-$rank'));
      await tester.ensureVisible(row);
      await tester.tap(row);
      await waitForMusicState(tester, () => router.pushed != null);
      expectSongQueue([second], 0);
    }
    expect(
        catalog.chartRecordingQueries,
        containsAll([
          'Ambiguous song Exact artist',
          'Conflicting release Exact artist',
          'Topic search Exact artist',
          'Topic search Exact artist Topic'
        ]));
    expect(
        probes,
        containsAll([
          'artisttrack',
          'artistothr1',
          'conflict001',
          'conflict002',
          'topicdead01',
          'topicgood01',
        ]));

    router.pushed = null;
    final namesake = find.byKey(const ValueKey('music-ranked-chart-10'));
    await tester.ensureVisible(namesake);
    await tester.tap(namesake);
    final search = find.text('Search Music catalog');
    await waitForMusicState(tester, () => search.evaluate().isNotEmpty);
    expect(router.pushed, isNull);
    expect(probes, isNot(contains('namesake001')));
    await tester.tap(search);
    await waitForMusicState(tester, () => router.pushed != null);
    final arguments = router.pushed!.args as MusicRouteArgs;
    expect(arguments.initialQuery, 'Namesake Exact artist');
    expect(arguments.queue, isEmpty);
  });

  testWidgets('TV chart rows keep their height and status through verification',
      (tester) async {
    final previous = isTv;
    isTv = true;
    addTearDown(() => isTv = previous);
    const first = MusicChartEntry(title: 'First', artist: 'Artist', rank: 1);
    const next = MusicChartEntry(title: 'Second', artist: 'Artist', rank: 2);
    final held = catalog.chartRecordingHolds[musicChartCatalogQuery(first)] =
        Completer<List<MusicTrack>>();
    await show(tester,
        settle: false,
        screen: MusicRankedChartRows(
            entries: const [first, next],
            database: db,
            profileId: db.profileId,
            chartId: 'spotify:US',
            title: 'Spotify',
            scrollable: true,
            isCurrent: () => true));
    await waitForMusicState(
        tester, () => catalog.chartRecordingQueries.isNotEmpty,
        settle: false);
    await tester.pump();
    expect(find.text('Finding a recording…'), findsWidgets);
    final second = find.byKey(const ValueKey('music-ranked-chart-2'));
    final before = tester.getTopLeft(second);
    held.complete(const []);
    final firstRow = find.byKey(const ValueKey('music-ranked-chart-1'));
    await waitForMusicState(
        tester,
        () => find
            .descendant(of: firstRow, matching: find.text('Find a recording'))
            .evaluate()
            .isNotEmpty);
    expect(find.text('No matching recording'), findsNothing);
    expect(tester.getTopLeft(second), before);
    await tester.tap(find.byKey(const ValueKey('music-ranked-chart-1')));
    await tester.pumpAndSettle();
    expect(find.byType(AlertDialog), findsOneWidget);
    expect(find.text('No matching recording'), findsWidgets);
    await tester.tap(find.text('Close'));
    await tester.pumpAndSettle();
  });

  testWidgets('An oversized chart credit settles and offers manual search',
      (tester) async {
    final entry = MusicChartEntry(
        title: 'Ensemble recording', artist: 'A' * 241, rank: 1);
    final preparation =
        MusicChartPreparation.forProfile(db, db.profileId, catalog);
    await show(tester,
        settle: false,
        screen: MusicRankedChartRows(
          entries: [entry],
          database: db,
          profileId: db.profileId,
          chartId: 'spotify:US',
          title: 'Spotify',
          scrollable: true,
          isCurrent: () => true,
        ));
    await waitForMusicState(tester, () => preparation.resultFor(entry) != null);
    expect(find.text('No matching recording'), findsNothing);
    await tester.tap(find.byKey(const ValueKey('music-ranked-chart-1')));
    await tester.pumpAndSettle();
    expect(find.text('No matching recording'), findsOneWidget);
    expect(find.byType(AlertDialog), findsNothing);
    expect(find.text('Retry'), findsOneWidget);
    expect(find.text('Other versions'), findsOneWidget);
    expect(find.text('Search Music catalog'), findsOneWidget);
    expect(catalog.chartRecordingQueries, isEmpty);
    await tester.tap(find.text('Close'));
    await tester.pumpAndSettle();
  });

  for (final sameSong in [true, false]) {
    testWidgets(
        'chart refresh keeps only a matching tap (same song: $sameSong)',
        (tester) async {
      MusicChartEntry row(String id) => MusicChartEntry(
          id: id, title: 'Slow song', artist: 'Artist', rank: 1);
      var entry = row('first');
      final query = musicChartCatalogQuery(entry);
      final held =
          catalog.chartRecordingHolds[query] = Completer<List<MusicTrack>>();
      usePlayableMusicFixtures(db, verify: (_) async => true);
      late StateSetter update;
      await show(tester, settle: false,
          screen: StatefulBuilder(builder: (context, rebuild) {
        update = rebuild;
        return MusicRankedChartRows(
          entries: [entry],
          database: db,
          profileId: db.profileId,
          chartId: 'spotify:US',
          title: 'Spotify',
          scrollable: true,
          isCurrent: () => true,
        );
      }));
      final first = find.byKey(const ValueKey('music-ranked-chart-1'));
      await tester.tap(first);
      await waitForMusicState(
          tester, () => catalog.chartRecordingQueries.contains(query),
          settle: false);
      final spinner = find.descendant(
          of: first, matching: find.byType(CircularProgressIndicator));
      expect(spinner, findsOneWidget);
      update(() => entry = row(sameSong ? 'first' : 'other'));
      await tester.pump();
      held.complete(const [
        MusicTrack(
            videoId: 'chartmusic1',
            title: 'Slow song',
            artists: ['Artist'],
            isArtTrack: true,
            isListed: true),
      ]);
      expect(spinner, sameSong ? findsOneWidget : findsNothing);
      if (sameSong) {
        await waitForMusicState(tester, () => router.pushed != null);
        expectSongQueue(['chartmusic1'], 0);
        expect(catalog.chartRecordingQueries.where((q) => q == query),
            hasLength(1));
      } else {
        await tester.pumpAndSettle();
        expect(router.pushed, isNull);
        expect(player.plays, isEmpty);
      }
    });
  }

  testWidgets('opening a duet chooser retires a pending chart tap immediately',
      (tester) async {
    const pending =
        MusicChartEntry(title: 'Slow song', artist: 'Artist', rank: 1);
    const duet = MusicChartEntry(
        id: 'chartduet01', title: 'Duet', artist: 'Lead, Guest', rank: 2);
    final query = musicChartCatalogQuery(pending);
    final held =
        catalog.chartRecordingHolds[query] = Completer<List<MusicTrack>>();
    final recording = const MusicTrack(
            videoId: 'chartduet01',
            title: 'Duet',
            artists: ['Lead', 'Guest'],
            isArtTrack: true,
            isListed: true)
        .toVideo();
    await show(tester,
        settle: false,
        screen: Navigator(
            onGenerateRoute: (_) => MaterialPageRoute<void>(
                  builder: (_) => Scaffold(
                      body: MusicRankedChartRows(
                    entries: const [pending, duet],
                    database: db,
                    profileId: db.profileId,
                    chartId: 'spotify:US',
                    title: 'Spotify',
                    scrollable: true,
                    catalogRecordings: {recording.videoId: recording},
                    isCurrent: () => true,
                  )),
                )));
    final row = find.byKey(const ValueKey('music-ranked-chart-1'));
    await tester.tap(row);
    await waitForMusicState(
        tester, () => catalog.chartRecordingQueries.contains(query),
        settle: false);
    await tester.tap(find.text('Lead, Guest'));
    await tester.pump();
    expect(find.byType(SimpleDialog), findsOneWidget);
    held.complete(const [
      MusicTrack(
          videoId: 'chartmusic1',
          title: 'Slow song',
          artists: ['Artist'],
          isArtTrack: true,
          isListed: true),
    ]);
    await tester.pumpAndSettle();
    expect(router.pushed, isNull);
    expect(player.plays, isEmpty);
    await tester.tap(find.widgetWithText(SimpleDialogOption, 'Guest'));
    await tester.pumpAndSettle();
    final args = router.pushed!.args as MusicRouteArgs;
    expect(args.initialQuery, 'Guest');
    expect(args.artistFromSong, isTrue);
    expect(player.plays, isEmpty);
  });

  testWidgets('Pausing a chart row retires a different pending song tap',
      (tester) async {
    const pending =
        MusicChartEntry(title: 'Slow song', artist: 'Artist', rank: 1);
    const playing =
        MusicChartEntry(title: 'Playing song', artist: 'Artist', rank: 2);
    final query = musicChartCatalogQuery(pending);
    final held =
        catalog.chartRecordingHolds[query] = Completer<List<MusicTrack>>();
    player.setCardPlaying((
      surface: MusicCardSurface.chart,
      collectionId: 'spotify:US',
      entryId: '2:${musicChartCatalogQuery(playing)}',
    ));
    await show(tester,
        settle: false,
        screen: MusicRankedChartRows(
          entries: const [pending, playing],
          database: db,
          profileId: db.profileId,
          chartId: 'spotify:US',
          title: 'Spotify',
          scrollable: true,
          isCurrent: () => true,
        ));
    final first = find.byKey(const ValueKey('music-ranked-chart-1'));
    await tester.tap(first);
    await waitForMusicState(
        tester, () => catalog.chartRecordingQueries.contains(query),
        settle: false);
    await tester.tap(find.byKey(const ValueKey('music-ranked-chart-2')));
    expect(player.cardToggles, 1);
    held.complete(const [
      MusicTrack(
          videoId: 'chartmusic1',
          title: 'Slow song',
          artists: ['Artist'],
          isArtTrack: true,
          isListed: true),
    ]);
    await tester.pumpAndSettle();
    expect(router.pushed, isNull);
    expect(player.plays, isEmpty);
  });

  testWidgets('Ranked chart timeout keeps its remaining time across startup',
      (tester) async {
    final owner = Object();
    final startup = Object();
    addTearDown(() => MusicStartupPriority.end(owner, startup));
    var expirations = 0;
    const grace = Duration(milliseconds: 650);
    final cancel = MusicStartupPriority.scheduleBackgroundTimeout(
        grace, () => expirations++,
        now: tester.binding.clock.now);
    await tester.pump(const Duration(milliseconds: 250));
    MusicStartupPriority.begin(owner, startup);
    await tester.pump(const Duration(seconds: 11));
    expect(expirations, 0);
    MusicStartupPriority.end(owner, startup);
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 399));
    expect(expirations, 0);
    await tester.pump(const Duration(milliseconds: 1));
    expect(expirations, 1);

    MusicStartupPriority.begin(owner, startup);
    final cancelPaused = MusicStartupPriority.scheduleBackgroundTimeout(
        grace, () => expirations++,
        now: tester.binding.clock.now);
    cancelPaused();
    MusicStartupPriority.end(owner, startup);
    await tester.pump();
    await tester.pump(grace);
    expect(expirations, 1);
    cancel();
  });

  for (final (phase, warming, tapped) in [
    ('before warming', false, false),
    ('during warming', true, false),
    ('before a tap', false, true),
    ('after a tap', true, true),
  ]) {
    testWidgets('Ranked chart lookup survives player startup $phase',
        (tester) async {
      const entry =
          MusicChartEntry(title: 'Slow song', artist: 'Artist', rank: 1);
      final query = musicChartCatalogQuery(entry);
      final held =
          catalog.chartRecordingHolds[query] = Completer<List<MusicTrack>>();
      MusicChartPreparation.installClockForTesting(
          db, tester.binding.clock.now);
      final preparation =
          MusicChartPreparation.forProfile(db, db.profileId, catalog);
      final owner = Object();
      final startup = Object();
      addTearDown(() => MusicStartupPriority.end(owner, startup));
      if (!warming) MusicStartupPriority.begin(owner, startup);
      await show(tester,
          settle: false,
          screen: MusicRankedChartRows(
            entries: const [entry],
            database: db,
            profileId: db.profileId,
            chartId: 'spotify:US',
            title: 'Spotify',
            scrollable: true,
            isCurrent: () => true,
          ));
      if (warming) {
        await waitForMusicState(
            tester, () => catalog.chartRecordingQueries.contains(query),
            settle: false);
      }
      if (tapped) {
        await tester.tap(find.byKey(const ValueKey('music-ranked-chart-1')));
        await tester.pump();
      }
      if (warming) MusicStartupPriority.begin(owner, startup);
      await tester.pump();
      await tester.pump(const Duration(seconds: 11));
      expect(preparation.resultFor(entry), isNull);
      expect(preparation.isPending(entry), warming || tapped);
      expect(catalog.chartRecordingQueries, [if (warming || tapped) query]);
      MusicStartupPriority.end(owner, startup);
      await tester.pump();
      held.complete(const [
        MusicTrack(
            videoId: 'chartmusic1',
            title: 'Slow song',
            artists: ['Artist'],
            isArtTrack: true,
            isListed: true),
      ]);
      if (tapped) {
        await waitForMusicState(tester, () => router.pushed != null);
        expectSongQueue(['chartmusic1'], 0);
      } else {
        await waitForMusicState(
            tester, () => preparation.resultFor(entry)?.preferred != null);
        expect(router.pushed, isNull);
      }
      expect(catalog.chartRecordingQueries, [query]);
    });
  }

  testWidgets('A chart tap bypasses the background lookup interval',
      (tester) async {
    const entries = [
      MusicChartEntry(title: 'First song', artist: 'Artist', rank: 1),
      MusicChartEntry(title: 'Second song', artist: 'Artist', rank: 2),
      MusicChartEntry(title: 'Selected song', artist: 'Artist', rank: 3),
    ];
    MusicChartPreparation.installClockForTesting(db, tester.binding.clock.now);
    final preparation =
        MusicChartPreparation.forProfile(db, db.profileId, catalog);
    for (final entry in entries) {
      catalog.chartRecordingMatches[musicChartCatalogQuery(entry)] = [
        MusicTrack(
            videoId: 'chartcopy0${entry.rank}',
            title: entry.title,
            artists: [entry.artist],
            isArtTrack: true,
            isListed: true),
      ];
    }
    await show(tester,
        settle: false,
        screen: MusicRankedChartRows(
          entries: entries,
          database: db,
          profileId: db.profileId,
          chartId: 'spotify:US',
          title: 'Spotify',
          scrollable: true,
          isCurrent: () => true,
        ));
    await waitForMusicState(
        tester, () => preparation.resultFor(entries.first)?.preferred != null,
        settle: false);
    await tester.pump(const Duration(milliseconds: 500));
    expect(
        catalog.chartRecordingQueries, [musicChartCatalogQuery(entries.first)]);
    expect(preparation.isPending(entries[1]), isTrue);
    await tester.tap(find.byKey(const ValueKey('music-ranked-chart-3')));
    await waitForMusicState(tester, () => router.pushed != null, settle: false);
    expectSongQueue(['chartcopy03'], 0);
    expect(catalog.chartRecordingQueries, [
      musicChartCatalogQuery(entries.first),
      musicChartCatalogQuery(entries.last)
    ]);
    await tester.pump(const Duration(seconds: 1));
    await waitForMusicState(
        tester, () => preparation.resultFor(entries[1])?.preferred != null);
  });

  for (final visible in [false, true]) {
    testWidgets('Chart cooldown retries once only while visible ($visible)',
        (tester) async {
      const limited =
          MusicChartEntry(title: 'Limited song', artist: 'Artist', rank: 1);
      const next =
          MusicChartEntry(title: 'Untried song', artist: 'Artist', rank: 2);
      MusicChartPreparation.installClockForTesting(
          db, tester.binding.clock.now);
      final preparation =
          MusicChartPreparation.forProfile(db, db.profileId, catalog);
      final query = musicChartCatalogQuery(limited);
      final held =
          catalog.chartRecordingHolds[query] = Completer<List<MusicTrack>>();
      await show(tester,
          settle: false,
          screen: MusicRankedChartRows(
            entries: const [limited, next],
            database: db,
            profileId: db.profileId,
            chartId: 'spotify:US',
            title: 'Spotify',
            scrollable: true,
            isCurrent: () => true,
          ));
      await waitForMusicState(
          tester, () => catalog.chartRecordingQueries.isNotEmpty,
          settle: false);
      held.completeError(InvidiousServiceError('Too many requests',
          statusCode: 429, retryAfter: const Duration(seconds: 45)));
      await waitForMusicState(tester, () => preparation.warmRetryDelay != null);
      expect(preparation.resultFor(next), isNull);
      expect(preparation.resultFor(limited)?.instanceUnavailable, isTrue);
      expect(find.text('Music instance unavailable'), findsNothing);
      expect(find.text('Find a recording'), findsNothing);
      expect(find.byType(CircularProgressIndicator), findsNothing);
      if (!visible) await tester.pumpWidget(const SizedBox());
      await tester.pump(const Duration(seconds: 42));
      expect(catalog.chartRecordingQueries, [query]);
      await tester.pump(const Duration(seconds: 4));
      if (visible) {
        await waitForMusicState(
            tester, () => catalog.chartRecordingQueries.length == 2);
      }
      await tester.pump(const Duration(minutes: 2));
      expect(catalog.chartRecordingQueries, [query, if (visible) query]);
      expect(router.pushed, isNull);
    });
  }

  testWidgets('a failed chart check cannot retry during a later rate limit',
      (tester) async {
    const failed = MusicChartEntry(title: 'Slow', artist: 'Artist', rank: 1);
    const limited = MusicChartEntry(title: 'Wait', artist: 'Artist', rank: 2);
    MusicChartPreparation.installClockForTesting(db, tester.binding.clock.now);
    final preparation =
        MusicChartPreparation.forProfile(db, db.profileId, catalog);
    final first = musicChartCatalogQuery(failed);
    final second = musicChartCatalogQuery(limited);
    for (final query in [first, second]) {
      catalog.chartRecordingHolds[query] = Completer<List<MusicTrack>>();
    }
    await show(tester,
        settle: false,
        screen: MusicRankedChartRows(
          entries: const [failed, limited],
          database: db,
          profileId: db.profileId,
          chartId: 'spotify:US',
          title: 'Spotify',
          scrollable: true,
          isCurrent: () => true,
        ));
    await waitForMusicState(
        tester, () => catalog.chartRecordingQueries.contains(first),
        settle: false);
    catalog.chartRecordingHolds[first]!
        .completeError(MusicChartCandidatesIncomplete(const []));
    await waitForMusicState(
        tester, () => catalog.chartRecordingQueries.contains(second),
        settle: false, step: const Duration(milliseconds: 100));
    catalog.chartRecordingHolds[second]!.completeError(InvidiousServiceError(
        'Too many requests',
        statusCode: 429,
        retryAfter: const Duration(seconds: 45)));
    await waitForMusicState(tester, () => !preparation.canRetryRoute);
    expect(preparation.resultFor(failed)?.recordingUnavailable, isTrue);
    await tester.tap(find.byKey(const ValueKey('music-ranked-chart-1')));
    await tester.pumpAndSettle();
    expect(find.byType(AlertDialog), findsNothing);
    expect(
        find.byKey(const ValueKey('music-chart-recovery-1')), findsOneWidget);
    expect(find.text('Music instance unavailable'), findsOneWidget);
    expect(catalog.chartRecordingQueries, [first, second]);
    expect(find.text('Retry'), findsNothing);
    expect(find.text('Search Music catalog'), findsNothing);
    expect(find.text('Instances'), findsOneWidget);
    await tester.tap(find.text('Close'));
    await tester.pumpAndSettle();
    await tester.pumpWidget(const SizedBox.shrink());
    await tester.pump(const Duration(minutes: 1));
    expect(preparation.canRetryRoute, isTrue);
  });

  testWidgets('Search opens from a pending chart row and retires its play tap',
      (tester) async {
    const entry =
        MusicChartEntry(title: 'Slow song', artist: 'Artist', rank: 1);
    final query = musicChartCatalogQuery(entry);
    final held =
        catalog.chartRecordingHolds[query] = Completer<List<MusicTrack>>();
    await show(tester,
        settle: false,
        screen: MusicRankedChartRows(
          entries: const [entry],
          database: db,
          profileId: db.profileId,
          chartId: 'spotify:US',
          title: 'Spotify',
          scrollable: true,
          isCurrent: () => true,
        ));
    final row = find.byKey(const ValueKey('music-ranked-chart-1'));
    await tester.tap(row);
    await waitForMusicState(
        tester, () => catalog.chartRecordingQueries.contains(query),
        settle: false);
    await tester.tap(find.descendant(
        of: row, matching: find.byTooltip('Search Music catalog')));
    await tester.pump();
    final search = router.pushed;
    final args = search!.args as MusicRouteArgs;
    expect(args.initialQuery, query);
    expect(args.queue, isEmpty);
    held.complete(const [
      MusicTrack(
          videoId: 'chartmusic1',
          title: 'Slow song',
          artists: ['Artist'],
          isArtTrack: true,
          isListed: true),
    ]);
    await tester.pumpAndSettle();
    expect(router.pushed, same(search));
    expect(player.plays, isEmpty);
  });

  testWidgets('Incomplete recording checks affect only their own chart row',
      (tester) async {
    tester.view.devicePixelRatio = 1;
    tester.view.physicalSize = const Size(460, 720);
    addTearDown(tester.view.resetDevicePixelRatio);
    addTearDown(tester.view.resetPhysicalSize);
    const incomplete = MusicChartEntry(
        title: 'Unverified recording', artist: 'Chart artist', rank: 1);
    const available = MusicChartEntry(
        title: 'Verified recording', artist: 'Chart artist', rank: 2);
    final held = Completer<List<MusicTrack>>();
    final query = musicChartCatalogQuery(incomplete);
    catalog.chartRecordingHolds[query] = held;
    catalog.chartRecordingMatches[musicChartCatalogQuery(available)] = [
      MusicTrack(
          videoId: 'verified001',
          title: available.title,
          artists: [available.artist],
          isArtTrack: true,
          isListed: true),
    ];
    final preparation =
        MusicChartPreparation.forProfile(db, db.profileId, catalog);
    await show(tester,
        settle: false,
        screen: MusicRankedChartRows(
          entries: const [incomplete, available],
          database: db,
          profileId: db.profileId,
          chartId: 'spotify:US',
          title: 'Spotify',
          scrollable: true,
          isCurrent: () => true,
        ));
    await waitForMusicState(
        tester, () => catalog.chartRecordingQueries.contains(query),
        settle: false);
    final second = find.byKey(const ValueKey('music-ranked-chart-2'));
    final play = find.descendant(
        of: second, matching: find.byIcon(Icons.play_arrow_rounded));
    final before = tester.getRect(second);
    final tapTarget = tester.getCenter(play);
    held.completeError(MusicChartCandidatesIncomplete(const []));
    await waitForMusicState(
        tester,
        () =>
            preparation.resultFor(incomplete) != null &&
            preparation.resultFor(available) != null,
        step: const Duration(milliseconds: 100));
    expect(
        find.descendant(
            of: find.byKey(const ValueKey('music-ranked-chart-1')),
            matching: find
                .text('Could not verify recording availability. Try again.')),
        findsNothing);
    expect(preparation.resultFor(incomplete)?.recordingUnavailable, isTrue);
    expect(find.byType(CircularProgressIndicator), findsNothing);
    expect(find.text('Music instance unavailable'), findsNothing);
    expect(
        find.descendant(
            of: find.byKey(const ValueKey('music-ranked-chart-1')),
            matching: find.byTooltip('Search Music catalog')),
        findsOneWidget);
    expect(tester.getRect(second), before);
    expect(tester.getCenter(play), tapTarget);
    expect(
        find.descendant(
            of: second,
            matching: find.byTooltip('YouTube Music · Official audio')),
        findsOneWidget);

    await tester.tap(find.byKey(const ValueKey('music-ranked-chart-1')));
    await tester.pumpAndSettle();
    expect(find.textContaining('Couldn’t load a matching recording'),
        findsOneWidget);
    expect(find.text('Music instance unavailable'), findsNothing);
    expect(find.text('Search Music catalog'), findsOneWidget);
    expect(
        catalog.chartRecordingQueries.where((q) => q == query), hasLength(2));
    await tester.tap(find.text('Retry'));
    await tester.pumpAndSettle();
    expect(
        catalog.chartRecordingQueries.where((q) => q == query), hasLength(3));
    expect(preparation.resultFor(available)?.preferred?.videoId, 'verified001');
    await tester.tap(find.text('Close'));
    await tester.pumpAndSettle();
  });

  testWidgets('A failed Versions lookup keeps the prepared song playable',
      (tester) async {
    const entry = MusicChartEntry(
        title: 'Verified recording', artist: 'Chart artist', rank: 1);
    final query = musicChartCatalogQuery(entry);
    catalog.chartRecordingMatches[query] = [
      MusicTrack(
          videoId: 'verified001',
          title: entry.title,
          artists: [entry.artist],
          isArtTrack: true,
          isListed: true),
    ];
    final preparation =
        MusicChartPreparation.forProfile(db, db.profileId, catalog);
    await show(tester,
        settle: false,
        screen: MusicRankedChartRows(
          entries: const [entry],
          database: db,
          profileId: db.profileId,
          chartId: 'spotify:US',
          title: 'Spotify',
          scrollable: true,
          isCurrent: () => true,
        ));
    await waitForMusicState(tester, () => preparation.canCheckVersions(entry));
    final ready = preparation.resultFor(entry);
    final held = Completer<List<MusicTrack>>();
    catalog.chartRecordingHolds[query] = held;
    await tester.tap(find.byTooltip('Versions'));
    await waitForMusicState(
        tester, () => catalog.chartRecordingQueries.length == 2,
        settle: false);
    held.completeError(TimeoutException('Extra versions timed out'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Close'));
    await tester.pumpAndSettle();
    expect(preparation.resultFor(entry), same(ready));
    expect(preparation.canCheckVersions(entry), isTrue);

    await tester.tap(find.byKey(const ValueKey('music-ranked-chart-1')));
    await waitForMusicState(tester, () => router.pushed != null);
    expectSongQueue(['verified001'], 0);
    expect(catalog.chartRecordingQueries, [query, query]);
  });

  testWidgets('Expired negative chart result waits for another deliberate tap',
      (tester) async {
    const first = MusicChartEntry(
        title: 'Missing recording', artist: 'Chart artist', rank: 1);
    const second = MusicChartEntry(
        title: 'Slow recording', artist: 'Chart artist', rank: 2);
    final held = Completer<List<MusicTrack>>();
    catalog.chartRecordingHolds[musicChartCatalogQuery(second)] = held;
    var now = DateTime.utc(2026, 12, 21);
    MusicChartPreparation.installClockForTesting(db, () => now);
    final preparation =
        MusicChartPreparation.forProfile(db, db.profileId, catalog);
    await show(tester,
        settle: false,
        screen: MusicRankedChartRows(
          entries: const [first, second],
          database: db,
          profileId: db.profileId,
          chartId: 'spotify:US',
          title: 'Spotify',
          scrollable: true,
          isCurrent: () => true,
        ));
    final firstQuery = musicChartCatalogQuery(first);
    int firstLookups() => catalog.chartRecordingQueries
        .where((query) => query.startsWith(firstQuery))
        .length;
    await waitForMusicState(
        tester,
        () =>
            preparation.resultFor(first) != null &&
            catalog.chartRecordingQueries
                .contains(musicChartCatalogQuery(second)),
        step: const Duration(milliseconds: 100),
        settle: false);
    final initialLookups = firstLookups();
    expect(initialLookups, greaterThan(0));
    expect(preparation.resultFor(first)?.preferred, isNull);

    // The first result has expired before the visible second row finishes.
    // Completing the second row must not start another search of the first.
    now = now.add(const Duration(seconds: 31));
    held.complete(const []);
    await waitForMusicState(
        tester, () => preparation.resultFor(second) != null);
    await tester.pumpAndSettle();
    expect(preparation.resultFor(first), isNull);
    expect(firstLookups(), initialLookups);
    final firstRow = find.byKey(const ValueKey('music-ranked-chart-1'));
    expect(
        find.descendant(of: firstRow, matching: find.text('Find a recording')),
        findsNothing);
    expect(
        find.descendant(
            of: firstRow, matching: find.byIcon(Icons.play_arrow_rounded)),
        findsOneWidget);

    await tester.tap(firstRow);
    await waitForMusicState(
        tester, () => find.text('Search Music catalog').evaluate().isNotEmpty);
    expect(firstLookups(), greaterThan(initialLookups));
    expect(router.pushed, isNull);
    final panel = find.byKey(const ValueKey('music-chart-recovery-1'));
    expect(panel, findsOneWidget);
    expect(find.byType(AlertDialog), findsNothing);
    expect(tester.getRect(panel).top,
        greaterThanOrEqualTo(tester.getRect(firstRow).bottom));
    await tester.tap(find.descendant(of: panel, matching: find.text('Close')));
    await tester.pumpAndSettle();
    expect(panel, findsNothing);
  });

  testWidgets(
      'Full Top Charts plays the closest public version after its exact upload fails',
      (tester) async {
    const title = 'Westbound';
    const artist = 'High Desert';
    const entry = MusicChartEntry(
        title: title,
        artist: artist,
        album: 'Night train',
        durationSeconds: 201,
        rank: 9);
    MusicTrack track(String id, String title, String credit,
            {int duration = 201,
            bool listed = true,
            WatchVideoAccount? account}) =>
        MusicTrack(
            videoId: id,
            title: title,
            artists: [credit],
            albumTitle: 'Night train',
            durationSeconds: duration,
            isArtTrack: true,
            isListed: listed,
            watchSource: account);
    final otherAccount = WatchVideoAccount.fromServer(
        const Server(url: 'https://other.example'));
    final tracks = [
      track('chartwrong1', title, 'Namesake artist'),
      track('chartacct01', title, artist, account: otherAccount),
      track('chartpriv01', title, artist, listed: false),
      track('chartdead01', title, artist),
      track('chartlive01', '$title (Live)', artist, duration: 232),
      track('chartremst1', '$title (Remastered)', artist),
    ];
    catalog.chartRecordingMatches['$title $artist'] = tracks;
    final probes = <String>[];
    usePlayableMusicFixtures(db, verify: (video) async {
      probes.add(video.videoId);
      return video.videoId != 'chartdead01';
    });
    final spotify =
        _RankedChartFixture(MusicChartProvider.spotify, {'US'}, [entry]);
    await show(tester,
        chartProviders: MusicChartProviders(providers: [spotify]));
    await selectFilter(tester, 'charts');
    await chooseChartSource(tester, MusicChartProvider.spotify);
    final shelfRow = find.byKey(const ValueKey('music-ranked-chart-9'));
    await tester.ensureVisible(shelfRow);
    final preparation =
        MusicChartPreparation.forProfile(db, db.profileId, catalog);
    await waitForMusicState(tester, () => preparation.resultFor(entry) != null);
    final preparedQueries = catalog.chartRecordingQueries.toList();
    expect(router.pushed, isNull);
    expect(player.plays, isEmpty);
    final open = find.byKey(const ValueKey('music-home-open-chart'));
    await tester.ensureVisible(open);
    await tester.tap(open);
    await tester.pumpAndSettle();
    final page = find.byType(MusicRankedChartPage);
    bool active() => tester.widget<MusicRankedChartPage>(page).rows.isCurrent();
    expect(active(), isTrue);
    tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.paused);
    await tester.pump();
    final background = active();
    tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
    await tester.pumpAndSettle();
    expect(background, isFalse);
    expect(active(), isTrue);
    final row = find.byKey(const ValueKey('music-ranked-chart-9'));
    await tester.ensureVisible(row);
    expect(catalog.chartRecordingQueries, preparedQueries);
    await tester.tap(row);
    await waitForMusicState(
        tester,
        () =>
            router.pushed != null ||
            find.text('$title (Remastered)').evaluate().isNotEmpty);
    if (router.pushed == null) {
      await tester.tap(find.text('$title (Remastered)'));
      await waitForMusicState(tester, () => router.pushed != null);
    }
    expect(catalog.chartRecordingQueries, preparedQueries);
    expectSongQueue(['chartremst1'], 0);
    final arguments = router.pushed!.args as MusicRouteArgs;
    final chosen = arguments.queue.single;
    expect(chosen.musicMetadata?.title, '$title (Remastered)');
    expect(chosen.musicMetadata?.artist, artist);
    expect(arguments.cardOrigin?.surface, MusicCardSurface.chart);
    expect(arguments.cardOrigin?.entryId, '9:$title $artist');
    expect(probes, containsAllInOrder(['chartdead01', 'chartremst1']));
    expect(probes, isNot(contains('chartwrong1')));
    expect(probes, isNot(contains('chartacct01')));
    expect(probes, isNot(contains('chartpriv01')));
  });

  for (final official in [true, false]) {
    testWidgets(
        'Versions shows uploader and duration before a credited alternative plays (verified video: $official)',
        (tester) async {
      const entry = MusicChartEntry(
          title: 'Late train',
          artist: 'Harbour',
          durationSeconds: 199,
          rank: 3);
      catalog.chartRecordingMatches[musicChartCatalogQuery(entry)] = [
        MusicTrack(
            videoId: 'choicelong1',
            title: official
                ? 'Harbour - Late train (Official Music Video)'
                : 'Harbour - Late train (Live)',
            artists: ['Harbour'],
            uploaderName: 'Harbour',
            durationSeconds: 209,
            verifiedRecordingPublisher: true,
            isListed: true),
        const MusicTrack(
            videoId: 'choicelrc01',
            title: 'Harbour - Late train (Lyrics)',
            artists: ['Music publisher'],
            uploaderName: 'Music publisher',
            durationSeconds: 199,
            verifiedRecordingPublisher: true,
            isListed: true),
      ];
      usePlayableMusicFixtures(db);
      await show(tester,
          screen: MusicRankedChartRows(
              entries: const [entry],
              database: db,
              profileId: db.profileId,
              chartId: 'spotify:US',
              title: 'Spotify',
              scrollable: true,
              isCurrent: () => true));
      if (official) {
        final versions = find.byTooltip('Versions');
        await waitForMusicState(tester, () => versions.evaluate().isNotEmpty);
        expect(
            MusicChartPreparation.forProfile(db, db.profileId, catalog)
                .resultFor(entry)
                ?.preferred
                ?.videoId,
            'choicelong1');
        await tester.tap(versions);
      } else {
        await tester.tap(find.byKey(const ValueKey('music-ranked-chart-3')));
      }
      final dialog = find.byType(AlertDialog);
      await waitForMusicState(tester, () => dialog.evaluate().isNotEmpty);
      expect(router.pushed, isNull);
      expect(player.plays, isEmpty);
      final lyrics = find.descendant(
          of: dialog, matching: find.textContaining('03:19 · Music publisher'));
      expect(lyrics, findsOneWidget);
      expect(tester.widget<Text>(lyrics).data,
          contains('May differ from the chart version'));
      expect(
          find.descendant(
              of: dialog, matching: find.textContaining('03:29 · Harbour')),
          findsOneWidget);
      await tester.tap(lyrics);
      await waitForMusicState(tester, () => router.pushed != null);
      expectSongQueue(['choicelrc01'], 0);
      final song = (router.pushed!.args as MusicRouteArgs).queue.single;
      expect(song.musicMetadata?.artist, 'Harbour');
      expect(song.author, 'Music publisher');
      expect(song.musicMetadata?.artistNavigationCredits.single.id, isNull);
    });
  }

  testWidgets('A pending chart version cannot open after a profile change',
      (tester) async {
    const song = MusicTrack(
        videoId: 'latechart01',
        title: 'New tide (Acoustic)',
        artists: ['Harbour'],
        isArtTrack: true,
        isListed: true);
    const title = 'New tide';
    const artist = 'Harbour';
    final spotify = _RankedChartFixture(MusicChartProvider.spotify, {'US'},
        [const MusicChartEntry(title: title, artist: artist, rank: 2)]);
    catalog.chartRecordingMatches['$title $artist'] = [song];
    final started = Completer<void>();
    final proof = Completer<bool?>();
    usePlayableMusicFixtures(db, verify: (video) async {
      if (video.videoId != song.videoId) return true;
      if (!started.isCompleted) started.complete();
      return proof.future;
    });
    await show(tester,
        chartProviders: MusicChartProviders(providers: [spotify]));
    await selectFilter(tester, 'charts');
    await chooseChartSource(tester, MusicChartProvider.spotify);
    final row = find.byKey(const ValueKey('music-ranked-chart-2'));
    await tester.ensureVisible(row);
    await tester.tap(row);
    await waitForMusicState(tester, () => started.isCompleted, settle: false);
    await switchDiscoveryProfile(tester);
    proof.complete(true);
    await tester.pumpAndSettle();
    expect(router.pushed, isNull);
    expect(player.plays, isEmpty);
    expect(find.text('Search Music catalog'), findsNothing);
  });

  testWidgets(
      'Chart Retry checks matched audio again before opening the player',
      (tester) async {
    const entry =
        MusicChartEntry(title: 'Night Shift', artist: 'Exact artist', rank: 5);
    const id = 'retryopen01';
    catalog.chartRecordingMatches[musicChartCatalogQuery(entry)] = [
      const MusicTrack(
          videoId: id,
          title: 'Night Shift',
          artists: ['Exact artist'],
          isArtTrack: true,
          isListed: true),
    ];
    var attempts = 0;
    usePlayableMusicFixtures(db, verify: (video) async {
      expect(video.videoId, id);
      return ++attempts == 3 ? true : null;
    });
    final preparation =
        MusicChartPreparation.forProfile(db, db.profileId, catalog);
    await show(tester,
        screen: MusicRankedChartRows(
          entries: const [entry],
          database: db,
          profileId: db.profileId,
          chartId: 'appleMusic:US',
          title: 'Apple Music',
          scrollable: true,
          isCurrent: () => true,
        ));
    await waitForMusicState(tester, () => preparation.resultFor(entry) != null);
    expect(attempts, 1);
    await tester.tap(find.byKey(const ValueKey('music-ranked-chart-5')));
    await waitForMusicState(
        tester, () => find.text('Retry').evaluate().isNotEmpty);
    expect(attempts, 2);
    expect(router.pushed, isNull);
    expect(find.textContaining('Found the song'), findsOneWidget);
    expect(find.text('No matching recording'), findsNothing);
    await tester.tap(find.text('Retry'));
    await waitForMusicState(tester, () => router.pushed != null);
    expect(attempts, 3);
    expectSongQueue([id], 0);
  });

  testWidgets('Chart offers another deliberate check after two failed probes',
      (tester) async {
    const entry = MusicChartEntry(
        title: 'Third recording', artist: 'Exact artist', rank: 1);
    const ids = ['thirdcopy01', 'thirdcopy02', 'thirdcopy03'];
    catalog.chartRecordingMatches[musicChartCatalogQuery(entry)] = [
      for (final id in ids)
        MusicTrack(
            videoId: id,
            title: entry.title,
            artists: [entry.artist],
            isArtTrack: true,
            isListed: true),
    ];
    final probes = <String>[];
    usePlayableMusicFixtures(db, verify: (video) async {
      probes.add(video.videoId);
      return video.videoId == ids.last;
    });
    final preparation =
        MusicChartPreparation.forProfile(db, db.profileId, catalog);
    await show(tester,
        screen: MusicRankedChartRows(
          entries: const [entry],
          database: db,
          profileId: db.profileId,
          chartId: 'spotify:US',
          title: 'Spotify',
          scrollable: true,
          isCurrent: () => true,
        ));
    await waitForMusicState(tester, () => preparation.resultFor(entry) != null);
    expect(probes, ids.take(2));
    final row = find.byKey(const ValueKey('music-ranked-chart-1'));
    expect(find.descendant(of: row, matching: find.byTooltip('Versions')),
        findsOneWidget);
    await tester.tap(row);
    final checkMore = find.widgetWithText(TextButton, 'Other versions');
    await waitForMusicState(tester, () => checkMore.evaluate().isNotEmpty);
    expect(probes, ids.take(2));
    await tester.tap(checkMore);
    final choice = find.descendant(
        of: find.byType(AlertDialog), matching: find.byType(ListTile));
    await waitForMusicState(tester, () => choice.evaluate().isNotEmpty);
    expect(probes, ids);
    await tester.tap(choice);
    await waitForMusicState(tester, () => router.pushed != null);
    expectSongQueue([ids.last], 0);
  });

  testWidgets('Chart prefers proven native playback ahead of earlier copies',
      (tester) async {
    const title = 'Preferred recording';
    const artist = 'Exact artist';
    const album = 'Exact release';
    final spotify = _RankedChartFixture(MusicChartProvider.spotify, {
      'US'
    }, [
      const MusicChartEntry(
          title: title,
          artist: artist,
          album: album,
          durationSeconds: 212,
          rank: 5),
    ]);
    MusicTrack recording(String id) => MusicTrack(
        videoId: id,
        title: title,
        artists: const [artist],
        albumTitle: album,
        durationSeconds: 212,
        isArtTrack: true,
        isListed: true);
    final candidates = [
      for (final id in [
        'rankdead001',
        'byteproof01',
        'nativegood1',
        'nativegood2'
      ])
        recording(id),
    ];
    catalog.chartRecordingMatches['$title $artist'] = candidates;
    final probes = <String>[];
    usePlayableMusicFixtures(db,
        clock: () => DateTime.utc(2026, 12, 14),
        verify: (song) async {
          probes.add(song.videoId);
          return song.videoId == 'byteproof01';
        });
    final policy = MusicRecommendationPlayability.forProfile(db, db.profileId);
    await tester.runAsync(() async {
      final server = await db.getCurrentlySelectedServer();
      expect(
          await policy
              .filter([candidates[1]], toVideo: (track) => track.toVideo()),
          [candidates[1]]);
      for (final track in candidates.skip(2)) {
        policy.recordPlayback(track.toVideo(), BackendPlayback(server),
            MusicPlayabilityOutcome.played);
      }
      expect(policy.isKnownPlayable(candidates[2].toVideo()), isTrue);
      expect(policy.isKnownPlayable(candidates[3].toVideo()), isTrue);
    });
    probes.clear();

    await show(tester,
        chartProviders: MusicChartProviders(providers: [spotify]));
    await selectFilter(tester, 'charts');
    await chooseChartSource(tester, MusicChartProvider.spotify);
    final row = find.byKey(const ValueKey('music-ranked-chart-5'));
    await tester.ensureVisible(row);
    await tester.tap(row);
    await waitForMusicState(tester, () => router.pushed != null);
    expectSongQueue(['nativegood1'], 0);
    expect(catalog.chartRecordingQueries, ['$title $artist']);
    expect(probes, isEmpty);
  });

  testWidgets('Late source and genre work never replaces the selected chart',
      (tester) async {
    final spotify = _RankedChartFixture(
        MusicChartProvider.spotify, {'US'}, const [],
        held: true);
    final apple = _RankedChartFixture(
        MusicChartProvider.appleMusic, {'US'}, const [],
        held: true);
    final amazon = _RankedChartFixture(MusicChartProvider.amazonMusic, {
      'GLOBAL'
    }, const [
      MusicChartEntry(title: 'Visible Amazon song', artist: 'DJ', rank: 9),
    ]);
    final registry = MusicChartProviders(providers: [spotify, apple, amazon]);
    await show(tester, chartProviders: registry);
    await selectFilter(tester, 'charts');
    await chooseChartSource(tester, MusicChartProvider.spotify, settle: false);
    await waitForMusicState(tester, () => spotify.replies.length == 1,
        settle: false);
    final older = spotify.replies.single;
    final olderGuard = spotify.active.single;
    await chooseChartSource(tester, MusicChartProvider.amazonMusic);
    expect(olderGuard(), isFalse);
    older.complete(const [
      MusicChartEntry(title: 'Stale Spotify song', artist: 'DJ', rank: 3),
    ]);
    await tester.pumpAndSettle();
    expect(find.text('Visible Amazon song'), findsOneWidget);
    expect(find.text('Stale Spotify song'), findsNothing);

    await chooseChartSource(tester, MusicChartProvider.spotify, settle: false);
    await waitForMusicState(tester, () => spotify.replies.length == 2,
        settle: false);
    spotify.replies.last.complete(const [
      MusicChartEntry(title: 'New Spotify song', artist: 'DJ', rank: 8),
    ]);
    await tester.pumpAndSettle();
    await chooseChartGenre(tester, 'pop', settle: false);
    await waitForMusicState(tester, () => apple.replies.length == 1,
        settle: false);
    expect(chartGenre('Pop'), findsOneWidget);
    expect(find.text('New Spotify song'), findsNothing);
    final classified = apple.replies.single;
    final classifiedGuard = apple.active.single;
    await chooseChartGenre(tester, 'all');
    expect(classifiedGuard(), isFalse);
    classified.complete(const [
      MusicChartEntry(
          title: 'New Spotify song', artist: 'DJ', rank: 1, genres: {'pop'}),
    ]);
    await tester.pumpAndSettle();
    expect(chartGenre('Pop'), findsNothing);
    expect(find.byKey(const ValueKey('music-ranked-chart-8')), findsOneWidget);
    expect(find.byKey(const ValueKey('music-ranked-chart-1')), findsNothing);

    await chooseChartGenre(tester, 'pop', settle: false);
    await waitForMusicState(tester, () => apple.replies.length == 2,
        settle: false);
    final filter = find.byKey(const ValueKey('music-home-chart-genres'));
    await tester.ensureVisible(filter);
    await tester.tap(filter);
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 300));
    expect(find.text('Chart genre'), findsOneWidget);
    apple.replies.last.complete(const [
      MusicChartEntry(
          title: 'New Spotify song', artist: 'DJ', rank: 1, genres: {'pop'}),
    ]);
    await tester.pump();
    await tester.binding.handlePopRoute();
    await waitForMusicState(
        tester,
        () => find
            .byKey(const ValueKey('music-ranked-chart-8'))
            .evaluate()
            .isNotEmpty);
    expect(chartGenre('Pop'), findsOneWidget);
  });

  testWidgets('a chart picked before a proxy change does not open',
      (tester) async {
    catalog.chartTracks = [_discovered];
    await show(tester);
    await selectFilter(tester, 'charts');
    final market = find.byKey(const ValueKey('music-home-choose-chart'));
    await tester.ensureVisible(market);
    await tester.tap(market);
    await tester.pumpAndSettle();
    final chart = find.widgetWithText(ListTile, 'Top 100 songs').first;
    expect(chart, findsOneWidget);

    await tester.runAsync(
        () => NetworkProxy.instance.apply(SocksProxyConfig(enabled: true)));
    await tester.pumpAndSettle();
    await tester.tap(chart);
    await tester.pumpAndSettle();
    expect(router.pushed, isNull);
  });

  testWidgets('changing the proxy replaces Home chart and release selections',
      (tester) async {
    final artistId = 'UC${'a' * 22}';
    const oldRelease = MusicCollection(id: 'PLold', title: 'Old release');
    const newRelease = MusicCollection(id: 'PLnew', title: 'New release');
    await tester.runAsync(() => library.save(MusicLibraryEntry(
        kind: MusicLibraryKind.artist, id: artistId, title: 'Saved channel')));
    catalog.artistReleases[artistId] =
        const MusicArtistReleases(releases: [oldRelease]);
    catalog.chartTracks = [_discovered];
    await show(tester);
    expect(find.text(oldRelease.title), findsOneWidget);
    expect(catalog.chartRequests, hasLength(1));
    await selectFilter(tester, 'charts');
    expect(find.text(oldRelease.title), findsNothing);
    expect(find.text(_discovered.title), findsOneWidget);

    catalog.artistReleases[artistId] =
        const MusicArtistReleases(releases: [newRelease]);
    catalog.chartTracks = const [
      MusicTrack(videoId: 'newchart001', title: 'New chart song')
    ];
    await tester.runAsync(
        () => NetworkProxy.instance.apply(SocksProxyConfig(enabled: true)));
    await tester.pumpAndSettle();
    expect(find.text(oldRelease.title), findsNothing);
    expect(find.text(_discovered.title), findsNothing);
    expect(find.text('New chart song'), findsOneWidget);
    await selectFilter(tester, 'forYou');
    expect(find.text(newRelease.title), findsOneWidget);
    expect(catalog.chartRequests, hasLength(2));
    expect(catalog.artistReleaseRequests, [artistId, artistId]);
  });

  testWidgets('Home replaces chart rows hidden by a changed community rule',
      (tester) async {
    await tester.runAsync(() async {
      await installCommunityMusicFilters();
      await communityFilters.setAction(
          CommunityRule.music, CommunityAction.label);
    });
    catalog.chartTracks = [
      for (var i = 0; i < 6; i++)
        MusicTrack(
            videoId: 'hiddenSong$i',
            title: 'Listed chart song $i',
            uploaderChannelId: musicListedUploader),
      _discovered,
    ];
    await show(tester);
    await selectFilter(tester, 'charts');
    expect(find.text('Listed chart song 0'), findsOneWidget);
    expect(find.text(_discovered.title), findsNothing);

    await tester.runAsync(() =>
        communityFilters.setAction(CommunityRule.music, CommunityAction.hide));
    await tester.pumpAndSettle();
    expect(find.text('Listed chart song 0'), findsNothing);
    expect(find.text(_discovered.title), findsOneWidget);
    expect(
        find.byKey(const ValueKey('music-home-fresh-refresh')), findsOneWidget);
    expect(catalog.chartRequests, hasLength(1));
  });

  testWidgets(
      'Home can reveal chart rows fetched while the uploader was hidden',
      (tester) async {
    await tester.runAsync(installCommunityMusicFilters);
    const hiddenTrack = MusicTrack(
        videoId: 'hiddenSong1',
        title: 'Listed chart song',
        uploaderChannelId: musicListedUploader);
    catalog.chartTracks = [hiddenTrack];
    await show(tester);
    await selectFilter(tester, 'charts');
    expect(find.text(hiddenTrack.title), findsNothing);

    await tester.runAsync(() =>
        communityFilters.setAction(CommunityRule.music, CommunityAction.label));
    await tester.pumpAndSettle();
    expect(find.text(hiddenTrack.title), findsOneWidget);
    expect(catalog.chartRequests, hasLength(1));
  });

  testWidgets('initial chart failure allows retry after instance cooldown',
      (tester) async {
    catalog.chartFailure = InvidiousServiceError('Too many requests',
        statusCode: 429, retryAfter: const Duration(minutes: 1));
    await show(tester);
    await selectFilter(tester, 'charts');
    final retry = find.byKey(const ValueKey('music-home-fresh-retry'));
    expect(tester.widget<TextButton>(retry).onPressed, isNull);
    expect(find.byKey(const ValueKey('music-home-fresh-browse-offline')),
        findsNothing);
    expect(catalog.genres, isEmpty);
    expect(catalog.chartRequests, hasLength(1));
    await tester.pump(const Duration(minutes: 1));
    expect(tester.widget<TextButton>(retry).onPressed, isNotNull);
    expect(catalog.chartRequests, hasLength(1));

    catalog.chartFailure = null;
    catalog.chartTracks = [_discovered];
    await tester.ensureVisible(retry);
    await tester.tap(retry);
    await tester.pumpAndSettle();
    expect(retry, findsNothing);
    expect(find.byKey(const ValueKey('music-home-chart')), findsOneWidget);
    expect(catalog.chartRequests, hasLength(2));
  });

  testWidgets('a chart connection failure offers offline browsing by Retry',
      (tester) async {
    catalog.chartFailure = TimeoutException('Connection timed out');
    await show(tester);
    await selectFilter(tester, 'charts');

    expect(
        find.byKey(const ValueKey('music-home-fresh-retry')), findsOneWidget);
    expect(find.byKey(const ValueKey('music-home-fresh-browse-offline')),
        findsOneWidget);
  });

  testWidgets('returning to Charts retries a failed initial load',
      (tester) async {
    catalog.holdDiscovery = true;
    catalog.chartFailure = TimeoutException('Connection timed out');
    await show(tester);
    await selectFilter(tester, 'charts');
    expect(
        find.byKey(const ValueKey('music-home-fresh-retry')), findsOneWidget);
    expect(catalog.chartRequests, hasLength(1));

    await selectFilter(tester, 'forYou');
    catalog.chartFailure = null;
    catalog.chartTracks = [_discovered];
    await selectFilter(tester, 'charts');

    expect(catalog.chartRequests, hasLength(2));
    expect(find.byKey(const ValueKey('music-home-chart')), findsOneWidget);
  });

  testWidgets('Charts retries empty results once per explicit visit',
      (tester) async {
    catalog.chartTracks = [];
    await show(tester);
    expect(catalog.chartRequests, hasLength(1));

    await selectFilter(tester, 'charts');
    expect(catalog.chartRequests, hasLength(2));
    expect(find.text('No results found.'), findsOneWidget);
    await selectFilter(tester, 'forYou');
    expect(catalog.chartRequests, hasLength(2));

    catalog.chartTracks = [_discovered];
    await selectFilter(tester, 'charts');
    expect(catalog.chartRequests, hasLength(3));
    expect(find.text(_discovered.title), findsOneWidget);
  });

  for (final hiddenSet in [false, true]) {
    testWidgets(
        'An empty external chart retries only when reopened, hidden set=$hiddenSet',
        (tester) async {
      final spotify = _RankedChartFixture(MusicChartProvider.spotify, {
        'US'
      }, [
        if (hiddenSet)
          const MusicChartEntry(
              title: 'Nonstop House Mix', artist: 'DJ', rank: 1),
      ]);
      await show(tester,
          chartProviders: MusicChartProviders(providers: [spotify]));
      await selectFilter(tester, 'charts');
      await chooseChartSource(tester, MusicChartProvider.spotify);
      expect(find.text('No results found.'), findsOneWidget);
      expect(spotify.requests, ['US']);

      await selectFilter(tester, 'forYou');
      expect(spotify.requests, ['US']);
      spotify.entries.add(
          const MusicChartEntry(title: 'Returned song', artist: 'DJ', rank: 3));
      await selectFilter(tester, 'charts');
      expect(spotify.requests, ['US', 'US']);
      expect(
          find.byKey(const ValueKey('music-ranked-chart-3')), findsOneWidget);
    });
  }

  testWidgets('Charts resumes a saved genre after preload and interruption',
      (tester) async {
    await tester.runAsync(() => const MusicChartPreferences(
        genres: {MusicChartProvider.youtubeMusic: 'pop'}).save(db));
    catalog.chartTracks = const [
      MusicTrack(
          videoId: 'chartmusic1',
          title: 'Matched song',
          artists: ['DJ'],
          isListed: true),
    ];
    final apple = _RankedChartFixture(
        MusicChartProvider.appleMusic, {'US'}, const [],
        held: true);
    await show(tester, chartProviders: MusicChartProviders(providers: [apple]));
    expect(catalog.chartRequests, hasLength(1));
    expect(apple.requests, isEmpty);

    Future<void> openCharts() async {
      final filter = find.byKey(const ValueKey('music-home-filter-charts'));
      await tester.ensureVisible(filter);
      await tester.tap(filter);
      await tester.pump();
      await tester.pump();
      expect(find.byKey(const ValueKey('music-home-chart-loading')),
          findsOneWidget);
      expect(find.text('No results found.'), findsNothing);
    }

    await openCharts();
    final first = apple.replies.single;
    await selectFilter(tester, 'forYou');
    expect(apple.active.single(), isFalse);
    await openCharts();
    expect(apple.requests, ['US', 'US']);
    first.complete(const []);
    apple.replies.last.complete(const [
      MusicChartEntry(
          title: 'Matched song', artist: 'DJ', rank: 4, genres: {'pop'}),
    ]);
    await tester.pumpAndSettle();
    expect(find.byKey(const ValueKey('music-ranked-chart-1')), findsOneWidget);
    expect(catalog.chartRequests, hasLength(1));
  });

  testWidgets('opening Charts retries a connection failure during preload',
      (tester) async {
    final preload = catalog.chartResponse = Completer<List<MusicTrack>>();
    await show(tester);
    expect(catalog.chartRequests, hasLength(1));
    preload.completeError(TimeoutException('Connection timed out'));
    await tester.pumpAndSettle();
    expect(catalog.chartRequests, hasLength(1));

    catalog.chartResponse = null;
    catalog.chartTracks = [_discovered];
    await selectFilter(tester, 'charts');

    expect(catalog.chartRequests, hasLength(2));
    expect(find.byKey(const ValueKey('music-home-chart')), findsOneWidget);
  });

  testWidgets('a chart preview keeps cached songs until access changes',
      (tester) async {
    final chartId = musicCharts
        .singleWhere((chart) => chart.countryCode == 'US')
        .playlistId;
    final cache = MusicDiscoverCache.forProfile(db, db.profileId,
        source: app.state.server!,
        country: 'US',
        filters: MusicDiscoverCache.filterFingerprint(db),
        proxy: NetworkProxy.instance.config);
    const song = MusicTrack(
        videoId: 'cachedchart', title: 'Cached chart song', isListed: true);
    await tester.runAsync(
        () => cache.writeChart(chartId, [song], isCurrent: () => true));

    catalog.chartFailure = TimeoutException('Connection timed out');
    await show(tester);
    await selectFilter(tester, 'charts');
    expect(find.text(song.title), findsOneWidget);
    expect(cache.readChart(chartId)?.single.title, song.title);

    catalog.chartFailure = const MusicPlaylistAccessChanged();
    final refresh = find.byKey(const ValueKey('music-home-fresh-refresh'));
    await tester.ensureVisible(refresh);
    await tester.tap(refresh);
    await tester.runAsync(() async {});
    await tester.pumpAndSettle();
    expect(find.text(song.title), findsNothing);
    expect(cache.readChart(chartId), isNull);
  });

  testWidgets(
      'a cached chart drops a newly identified set and ignores its pending tap',
      (tester) async {
    final chartId = musicCharts
        .singleWhere((chart) => chart.countryCode == 'US')
        .playlistId;
    final cache = MusicDiscoverCache.forProfile(db, db.profileId,
        source: app.state.server!,
        country: 'US',
        filters: MusicDiscoverCache.filterFingerprint(db),
        proxy: NetworkProxy.instance.config);
    const set = MusicTrack(
        videoId: 'cachedlate1',
        title: 'Late shift',
        durationSeconds: 4200,
        isListed: true,
        playlistIndex: 0);
    const single = MusicTrack(
        videoId: 'chartgood02',
        title: 'Good single',
        durationSeconds: 210,
        isListed: true,
        playlistIndex: 1);
    await tester.runAsync(
        () => cache.writeChart(chartId, [set, single], isCurrent: () => true));
    catalog.chartFailure = TimeoutException('Refresh unavailable');
    await show(tester);
    await selectFilter(tester, 'charts');
    final rows = find.byType(MusicTopChartTrack);
    final stale = tester
        .widgetList<MusicTopChartTrack>(rows)
        .singleWhere((row) => row.track.videoId == set.videoId);
    final primary =
        (await tester.runAsync(() => db.getCurrentlySelectedServer()))!;
    final proof = MusicRecommendationPlayability.forProfile(db, db.profileId);
    proof.recordPlayback(
        set
            .toVideo()
            .copyWith(description: 'Tracklist:\n0:00 North\n4:00 West'),
        BackendPlayback(primary),
        MusicPlayabilityOutcome.played);
    expect(proof.isCollectionUpload(set.toVideo()), isTrue);
    stale.onOpen();
    await tester.pumpAndSettle();
    expect(router.pushed, isNull);
    expect(find.text(set.title), findsNothing);
    final remaining = tester.widgetList<MusicTopChartTrack>(rows).single;
    expect(remaining.rank, 2);
    remaining.onOpen();
    await tester.pumpAndSettle();
    expectSongQueue([single.videoId], 0);
  });

  testWidgets('a successful empty refresh clears the chart preview',
      (tester) async {
    catalog.chartTracks = [_discovered];
    await show(tester);
    await selectFilter(tester, 'charts');
    final rows = find.byKey(const ValueKey('music-home-chart'));
    expect(rows, findsOneWidget);

    catalog.chartTracks = [];
    final refresh = find.byKey(const ValueKey('music-home-fresh-refresh'));
    await tester.ensureVisible(refresh);
    await tester.tap(refresh);
    await tester.pumpAndSettle();

    expect(rows, findsNothing);
    expect(find.byKey(const ValueKey('music-home-fresh-retry')), findsNothing);
  });

  testWidgets('Charts shows the first ranked page while the next page loads',
      (tester) async {
    const first = MusicTrack(
        videoId: 'rankedpage1', title: 'First ranked song', isListed: true);
    const second = MusicTrack(
        videoId: 'rankedpage2', title: 'Second ranked song', isListed: true);
    final complete = catalog.chartResponse = Completer<List<MusicTrack>>();
    await show(tester);
    await selectFilter(tester, 'charts');
    catalog.chartPartial!([first]);
    await tester.pump();
    expect(find.text(first.title), findsOneWidget);
    expect(complete.isCompleted, isFalse);

    complete.complete([first, second]);
    await tester.pumpAndSettle();
    expect(find.text(first.title), findsOneWidget);
    expect(find.text(second.title), findsOneWidget);
  });

  testWidgets('Charts withdraws stale rows as the current partial shrinks',
      (tester) async {
    const first = MusicTrack(
        videoId: 'rankedpage1',
        title: 'First ranked song',
        playlistIndex: 0,
        isListed: true);
    const second = MusicTrack(
        videoId: 'rankedpage2',
        title: 'Second ranked song',
        playlistIndex: 4,
        isListed: true);
    final complete = catalog.chartResponse = Completer<List<MusicTrack>>();
    await show(tester);
    await selectFilter(tester, 'charts');
    final publish = catalog.chartPartial!;
    publish([first, second]);
    await tester.pump();
    final rows = find.byType(MusicTopChartTrack);
    final stale = tester.widgetList<MusicTopChartTrack>(rows).first;
    publish([second]);
    await tester.pump();
    expect(find.text(first.title), findsNothing);
    expect(tester.widget<MusicTopChartTrack>(rows).rank, 5);
    stale.onOpen();
    await tester.pump();
    expect(router.pushed, isNull);
    complete.completeError(const MusicChartIncomplete([]));
    await tester.pumpAndSettle();
    expect(rows, findsNothing);
    publish([first, second]);
    await tester.pump();
    expect(rows, findsNothing);
  });

  testWidgets('Charts clears an empty replacement before the next page fails',
      (tester) async {
    final complete = catalog.chartResponse = Completer<List<MusicTrack>>();
    await show(tester);
    await selectFilter(tester, 'charts');
    catalog.chartPartial!([_discovered]);
    await tester.pump();
    expect(find.text(_discovered.title), findsOneWidget);
    catalog.chartPartial!(const []);
    await tester.pump();
    expect(find.text(_discovered.title), findsNothing);
    complete.completeError(TimeoutException('Next page unavailable'));
    await tester.pumpAndSettle();
    expect(find.text(_discovered.title), findsNothing);
    expect(
        find.byKey(const ValueKey('music-home-fresh-retry')), findsOneWidget);
  });

  testWidgets(
      'Saved YouTube genre matches each partial page even on incomplete charts',
      (tester) async {
    await tester.runAsync(() => const MusicChartPreferences(
        genres: {MusicChartProvider.youtubeMusic: 'pop'}).save(db));
    const first = MusicTrack(
        videoId: 'rankedpage1',
        title: 'First ranked song',
        artists: ['Artist'],
        playlistIndex: 5,
        isListed: true);
    const second = MusicTrack(
        videoId: 'rankedpage2',
        title: 'Second ranked song',
        artists: ['Artist'],
        playlistIndex: 94,
        isListed: true);
    final complete = catalog.chartResponse = Completer<List<MusicTrack>>();
    final apple = _RankedChartFixture(MusicChartProvider.appleMusic, {
      'US'
    }, const [
      MusicChartEntry(
          title: 'First ranked song',
          artist: 'Artist',
          rank: 1,
          genres: {'pop'}),
      MusicChartEntry(
          title: 'Second ranked song',
          artist: 'Artist',
          rank: 3,
          genres: {'pop'}),
    ]);
    await show(tester, chartProviders: MusicChartProviders(providers: [apple]));
    await selectFilter(tester, 'charts');
    expect(apple.requests, isEmpty);
    catalog.chartPartial!([first]);
    await waitForMusicState(
        tester,
        () => find
            .byKey(const ValueKey('music-ranked-chart-6'))
            .evaluate()
            .isNotEmpty,
        settle: false);
    expect(complete.isCompleted, isFalse);
    catalog.chartPartial!([first, second]);
    await tester.pump();
    expect(find.byKey(const ValueKey('music-ranked-chart-95')), findsOneWidget);
    complete.completeError(const MusicChartIncomplete([first, second]));
    await tester.pumpAndSettle();
    expect(find.byKey(const ValueKey('music-ranked-chart-6')), findsOneWidget);
    expect(find.byKey(const ValueKey('music-ranked-chart-95')), findsOneWidget);
    expect(apple.requests, ['US']);
  });

  for (final warm in [false, true]) {
    final temperature = warm ? 'warm' : 'cold';
    testWidgets('an incomplete chart refresh keeps a $temperature preview',
        (tester) async {
      const oldSong = MusicTrack(
          videoId: 'cachedchart', title: 'Cached chart song', isListed: true);
      const partialSong = MusicTrack(
          videoId: 'newchart001', title: 'Partial chart song', isListed: true);
      final chartId = musicCharts
          .singleWhere((chart) => chart.countryCode == 'US')
          .playlistId;
      final cache = MusicDiscoverCache.forProfile(db, db.profileId,
          source: app.state.server!,
          country: 'US',
          filters: MusicDiscoverCache.filterFingerprint(db),
          proxy: NetworkProxy.instance.config);
      if (warm) {
        await tester.runAsync(
            () => cache.writeChart(chartId, [oldSong], isCurrent: () => true));
      }
      catalog.chartFailure = const MusicChartIncomplete([partialSong]);

      await show(tester);
      await selectFilter(tester, 'charts');
      expect(find.text(oldSong.title), warm ? findsOneWidget : findsNothing);
      expect(
          find.text(partialSong.title), warm ? findsNothing : findsOneWidget);
      expect(cache.readChart(chartId)?.single.videoId,
          warm ? oldSong.videoId : isNull);
      final refresh = find.byKey(const ValueKey('music-home-fresh-refresh'));
      expect(tester.widget<IconButton>(refresh).onPressed, isNotNull);
    });
  }

  testWidgets('chart invalidation clears the mounted preview and stale refresh',
      (tester) async {
    final chartId = musicCharts
        .singleWhere((chart) => chart.countryCode == 'US')
        .playlistId;
    final cache = MusicDiscoverCache.forProfile(db, db.profileId,
        source: app.state.server!,
        country: 'US',
        filters: MusicDiscoverCache.filterFingerprint(db),
        proxy: NetworkProxy.instance.config);
    const song = MusicTrack(
        videoId: 'cachedchart', title: 'Cached chart song', isListed: true);
    await tester.runAsync(
        () => cache.writeChart(chartId, [song], isCurrent: () => true));
    catalog.chartFailure = TimeoutException('Connection timed out');
    await show(tester);
    await selectFilter(tester, 'charts');
    expect(find.text(song.title), findsOneWidget);

    catalog.chartFailure = null;
    final lateResponse = catalog.chartResponse = Completer<List<MusicTrack>>();
    final refresh = find.byKey(const ValueKey('music-home-fresh-refresh'));
    await tester.ensureVisible(refresh);
    await tester.tap(refresh);
    await tester.pump();
    final chartCurrent = catalog.chartGuards.last!;
    expect(chartCurrent(), isTrue);

    await tester
        .runAsync(() => cache.invalidateChart(chartId, isCurrent: () => true));
    expect(chartCurrent(), isFalse);
    catalog.chartPartial!([song]);
    await tester.pump();
    expect(find.text(song.title), findsNothing);
    lateResponse.complete([song]);
    await tester.pumpAndSettle();

    expect(find.text(song.title), findsNothing);
    expect(
        find.byKey(const ValueKey('music-home-fresh-retry')), findsOneWidget);
    expect(cache.readChart(chartId), isNull);
  });

  testWidgets('changing chart region respects the active instance cooldown',
      (tester) async {
    catalog.chartFailure = InvidiousServiceError('Too many requests',
        statusCode: 429, retryAfter: const Duration(minutes: 1));
    await show(tester);
    await selectFilter(tester, 'charts');
    expect(catalog.chartRequests, hasLength(1));
    await show(tester, active: false);
    await tester
        .runAsync(() => db.saveSetting(SettingsValue(browsingCountry, 'JP')));
    catalog.chartFailure = null;
    catalog.chartTracks = [_discovered];
    await show(tester);
    expect(catalog.chartRequests, hasLength(1));
    await tester.pump(const Duration(minutes: 1));
    await tester.pumpAndSettle();
    expect(catalog.chartRequests, hasLength(2));
    expect(
        catalog.chartRequests.last,
        musicCharts
            .firstWhere((chart) => chart.countryCode == 'JP')
            .playlistId);
    expect(find.text(_discovered.title), findsOneWidget);
  });

  testWidgets('Home requests releases for only three saved artist channels',
      (tester) async {
    const release =
        MusicCollection(id: 'OLAK5uy_homeRelease', title: 'Artist release');
    final ids = List.generate(4, (index) => 'UC${'a' * 21}$index');
    await tester.runAsync(() async {
      for (final id in ids) {
        await library.save(MusicLibraryEntry(
            kind: MusicLibraryKind.artist, id: id, title: 'Saved channel $id'));
        catalog.artistReleases[id] =
            const MusicArtistReleases(releases: [release]);
      }
    });
    catalog.artistReleases[ids.last] = MusicArtistReleases(releases: [
      ...List.generate(
          6,
          (i) => MusicCollection(
              id: 'OLAK5uy_home$i', title: 'Latest saved artist release $i')),
      release,
    ]);
    await show(tester);

    expect(catalog.artistReleaseRequests, ids.reversed.take(3));
    expect(find.text('Releases from saved artists'), findsOneWidget);
    final card = find.text(release.title);
    expect(card, findsOneWidget);
    await tester.ensureVisible(card);
    await tester.tap(card);
    await tester.pumpAndSettle();
    final args = router.pushed!.args as MusicRouteArgs;
    expect(args.playlistId, release.id);
    expect(args.publicPlaylist, isTrue);
  });

  testWidgets(
      'saved artist releases skip a filtered page and stop at the first album',
      (tester) async {
    const id = 'UC1234567890123456789012';
    await tester.runAsync(() => library.save(const MusicLibraryEntry(
        kind: MusicLibraryKind.artist, id: id, title: 'Saved channel')));
    catalog.artistReleases[id] = const MusicArtistReleases(
        sourceSignature: 'filtered', continuation: 'more');
    catalog.releasePages['more'] = const MusicArtistReleases(
        releases: [MusicCollection(id: 'OLAK5uy_album', title: 'Later album')],
        continuation: 'unused');
    await show(tester);
    expect(catalog.artistReleaseRequests, [id, id]);
    expect(find.text('Later album'), findsOneWidget);
  });

  testWidgets('saved artist releases bound empty continuations and retry',
      (tester) async {
    const id = 'UC1234567890123456789012';
    await tester.runAsync(() => library.save(const MusicLibraryEntry(
        kind: MusicLibraryKind.artist, id: id, title: 'Saved channel')));
    catalog.artistReleases[id] = const MusicArtistReleases(
        sourceSignature: 'filtered', continuation: 'two');
    catalog.releasePages['two'] = const MusicArtistReleases(
        sourceSignature: 'filtered2', continuation: 'three');
    catalog.releasePages['three'] = const MusicArtistReleases(
        sourceSignature: 'filtered3', continuation: 'four');
    await show(tester);
    expect(catalog.artistReleaseRequests, List.filled(3, id));
    final retry = find.byKey(const ValueKey('music-home-fresh-retry'));
    await tester.ensureVisible(retry);
    catalog.artistReleases[id] = const MusicArtistReleases(releases: [
      MusicCollection(id: 'OLAK5uy_new', title: 'Recovered album'),
    ]);
    await tester.tap(retry);
    await tester.pumpAndSettle();
    expect(catalog.artistReleaseRequests, List.filled(4, id));
    expect(find.text('Recovered album'), findsOneWidget);
    expect(retry, findsNothing);
  });

  testWidgets('a confirmed empty release page clears the warmed shelf',
      (tester) async {
    const artistId = 'UC1234567890123456789012';
    const release = MusicCollection(
      id: 'OLAK5uy_homeRelease',
      title: 'Previously listed release',
      isListed: true,
    );
    MusicDiscoverCache cacheFor(Server source) =>
        MusicDiscoverCache.forProfile(db, source.profileId,
            source: source,
            country: 'US',
            filters: MusicDiscoverCache.filterFingerprint(db),
            proxy: NetworkProxy.instance.config);
    final source = app.state.server!;
    late final MusicDiscoverCache exact;
    late final MusicDiscoverCache other;
    await tester.runAsync(() async {
      exact = cacheFor(source);
      other = cacheFor(source.copyWith(url: 'https://other.example'));
      await library.save(const MusicLibraryEntry(
          kind: MusicLibraryKind.artist, id: artistId, title: 'Saved channel'));
      await exact.writeReleases(artistId, [release], isCurrent: () => true);
    });
    expect(other.readReleases(artistId)?.single.id, release.id);

    await show(tester);
    expect(catalog.artistReleaseRequests, [artistId]);
    expect(find.text(release.title), findsOneWidget);

    final refresh = find.byKey(const ValueKey('music-home-fresh-refresh'));
    Future<void> reload() async {
      await tester.runAsync(() async {
        await tester.ensureVisible(refresh);
        await tester.tap(refresh);
        await tester.pumpAndSettle();
      });
      await tester.pumpAndSettle();
    }

    catalog.artistReleases[artistId] = catalog.releasePages['loop'] =
        const MusicArtistReleases(
            sourceSignature: 'partial', continuation: 'loop');
    await reload();
    expect(find.text(release.title), findsOneWidget);
    expect(exact.readReleases(artistId)?.single.id, release.id);
    expect(catalog.artistReleaseRequests, List.filled(3, artistId));
    catalog.artistReleases[artistId] =
        const MusicArtistReleases(sourceSignature: 'empty');
    await reload();
    expect(catalog.artistReleaseRequests, List.filled(4, artistId));
    expect(find.text(release.title), findsNothing);
    expect(exact.readReleases(artistId), isEmpty);
    expect(other.readReleases(artistId), isNull);
  });

  Future<void> playFromMenu(WidgetTester tester, Finder row) async {
    router.pushed = null;
    await tester.tap(
        find.descendant(of: row, matching: find.byTooltip('Music actions')));
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const ValueKey('music-song-play')));
    await tester.pumpAndSettle();
  }

  Future<void> tapAndWaitForEligibility(WidgetTester tester, Finder button,
      MusicTrack track, bool eligible) async {
    await tester.runAsync(() async {
      final recommendations =
          RecommendationService.forProfile(db, db.profileId);
      final completed = Completer<void>();
      void changed() {
        if (!completed.isCompleted &&
            recommendations.eligibleMusic([track]).isNotEmpty == eligible) {
          completed.complete();
        }
      }

      recommendations.changes.addListener(changed);
      try {
        await tester.tap(button);
        await tester.pumpAndSettle();
        await completed.future.timeout(const Duration(seconds: 5));
      } finally {
        recommendations.changes.removeListener(changed);
      }
    });
    await tester.pumpAndSettle();
  }

  testWidgets('Quick Picks use native ranking and explain the displayed song',
      (tester) async {
    final requests = <Map>[];
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(const MethodChannel('videre/recommendations'),
            (call) async {
      final args = call.arguments as Map;
      requests.add(args);
      return {
        'state': <String, Object?>{},
        'ranked': [
          for (final item in (args['candidates'] as List).reversed)
            {
              'id': (item as Map)['id'],
              'score': 1.0,
              'reason': 'From your local listening preferences'
            },
        ],
        'summary': <String, Object?>{},
      };
    });
    await tester.runAsync(() async {
      await library.save(const MusicLibraryEntry(
          kind: MusicLibraryKind.song,
          id: 'quickpick01',
          title: 'First pick',
          subtitle: 'Artist'));
      await library.save(const MusicLibraryEntry(
          kind: MusicLibraryKind.song,
          id: 'quickpick02',
          title: 'Second pick',
          subtitle: 'Artist'));
      await library.save(const MusicLibraryEntry(
          kind: MusicLibraryKind.song,
          id: 'quickpick03',
          title: 'Third pick',
          subtitle: 'Artist'));
    });
    await show(tester);
    expect(find.text('Listen now'), findsOneWidget);
    expect(find.text('First pick'), findsOneWidget);
    final first = find.byKey(const ValueKey('music-listen-now-quickpick01'));
    final second = find.byKey(const ValueKey('music-listen-now-quickpick02'));
    expect(tester.getRect(first).top, lessThan(tester.getRect(second).top));
    expect(requests.first['domain'], 'music');
    expect(requests.first['surface'], 'quick_picks');
    await tester.tap(second);
    expectSongQueue(['quickpick02'], 0);
    await playFromMenu(tester, second);
    expectSongQueue(['quickpick02'], 0);
    final actions =
        find.descendant(of: first, matching: find.byTooltip('Music actions'));
    await tester.longPress(first);
    await tester.pumpAndSettle();
    final enqueue = find.byKey(const ValueKey('music-song-add-to-queue'));
    expect(tester.getRect(enqueue).right,
        lessThan(tester.getRect(find.text('Why this?')).left));
    await tester.sendKeyEvent(LogicalKeyboardKey.arrowDown);
    await tester.pumpAndSettle();
    await tester.sendKeyEvent(LogicalKeyboardKey.arrowRight);
    await tester.pumpAndSettle();
    await tester.sendKeyEvent(LogicalKeyboardKey.select);
    await tester.pumpAndSettle();
    expect(find.text('From your local listening preferences'), findsOneWidget);
    await tester.binding.handlePopRoute();
    await tester.pumpAndSettle();
    expect(player.plays, isEmpty);
    await tester.tap(actions);
    await tester.pumpAndSettle();
    await tester.tap(enqueue);
    await tester.pumpAndSettle();
    expect(player.plays.single.ids, ['quickpick01']);
    final originalSlot = tester.getTopLeft(second);
    await tester.tap(
        find.descendant(of: second, matching: find.byTooltip('Music actions')));
    await tester.pumpAndSettle();
    const secondTrack =
        MusicTrack(videoId: 'quickpick02', title: 'Second pick');
    await tapAndWaitForEligibility(
        tester, find.text('Not interested'), secondTrack, false);
    expect(second, findsNothing);
    final undo = find.widgetWithText(SnackBarAction, 'Undo');
    expect(undo, findsOneWidget);
    await tester.runAsync(() =>
        RecommendationService.forProfile(db, db.profileId).feedback(
            const MusicTrack(videoId: 'quickpick01', title: 'First pick')
                .toVideo(),
            RecommendationDomain.music,
            RecommendationFeedback.like));
    await tester.pumpAndSettle();
    expect(second, findsNothing);
    await tapAndWaitForEligibility(tester, undo, secondTrack, true);
    expect(tester.getTopLeft(second), originalSlot);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.resetDevicePixelRatio);
    addTearDown(tester.view.resetPhysicalSize);
    tester.view.physicalSize = const Size(360, 640);
    await show(tester);
    await tester.ensureVisible(first);
    await tester.tap(
        find.descendant(of: first, matching: find.byTooltip('Music actions')));
    await tester.pumpAndSettle();
    final actionsDialog =
        find.byKey(const ValueKey('music-recommended-song-options'));
    expect(tester.getSize(actionsDialog).height, lessThan(640 * 0.7));
    final play = find.byKey(const ValueKey('music-song-play'));
    final select =
        find.descendant(of: actionsDialog, matching: find.text('Select song'));
    expect(tester.getRect(play).right, lessThan(tester.getRect(select).left));
    expect(tester.getSize(play).height, greaterThanOrEqualTo(48));
    expect(
        find.descendant(
            of: actionsDialog,
            matching: find.byIcon(Icons.check_box_outline_blank)),
        findsOneWidget);
    await tester.binding.handlePopRoute();
    await tester.pumpAndSettle();

    tester.view.physicalSize = const Size(360, 560);
    await show(tester, textScale: 1.8);
    await tester.ensureVisible(first);
    await tester.tap(
        find.descendant(of: first, matching: find.byTooltip('Music actions')));
    await tester.pumpAndSettle();
    expect(tester.getRect(enqueue).bottom,
        lessThan(tester.getRect(find.text('Why this?')).top));
    await tester.ensureVisible(find.text('Why this?'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Why this?'));
    await tester.pumpAndSettle();
    expect(find.text('From your local listening preferences'), findsOneWidget);
    await switchDiscoveryProfile(tester);
    await tester.pumpAndSettle();
    expect(find.text('From your local listening preferences'), findsNothing);
    expect(catalog.searchCalls, 0);
    expect(catalog.discoveryArtists, [null, 'Artist', null]);
    expect(catalog.trendingCalls, 0);
  });

  testWidgets('Listen Now leaves a rejected saved candidate out of the shelf',
      (tester) async {
    final checked = <String>[];
    usePlayableMusicFixtures(db, verify: (song) async {
      checked.add(song.videoId);
      return song.videoId != 'quickpick01';
    });
    await tester.runAsync(() async {
      for (final (id, title) in [
        ('quickpick01', 'Metadata only'),
        ('quickpick02', 'Playable replacement'),
      ]) {
        await library.save(MusicLibraryEntry(
            kind: MusicLibraryKind.song,
            id: id,
            title: title,
            subtitle: 'Artist'));
      }
    });
    await show(tester);
    expect(checked, containsAll(['quickpick01', 'quickpick02']));
    expect(find.byKey(const ValueKey('music-listen-now-quickpick01')),
        findsNothing);
    final playable = find.byKey(const ValueKey('music-listen-now-quickpick02'));
    expect(playable, findsOneWidget);
    await tester.tap(playable);
    expectSongQueue(['quickpick02'], 0);
  });

  testWidgets('Listen Now shows the known working recording representative',
      (tester) async {
    const channel = 'UC0123456789012345678901';
    const credit = [MusicArtistCredit(name: 'Artist', id: channel)];
    MusicLibraryEntry recording(String id, String title) => MusicLibraryEntry(
        kind: MusicLibraryKind.song,
        id: id,
        title: title,
        subtitle: 'Artist',
        artistCredits: credit,
        uploaderChannelId: channel,
        durationSeconds: 180,
        isListed: true);
    final first = recording('copyorig001', 'Original recording');
    final other = recording('elsewhere01', 'Another song');
    final played = recording('copybest001', 'Original recording');
    final items = [first, other, played];
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(
            const MethodChannel('videre/recommendations'),
            (_) async => {
                  'summary': <String, Object?>{},
                  'ranked': [
                    for (final (index, entry) in items.indexed)
                      {
                        'id': entry.id,
                        'score': 1.0 - index / 4,
                        'reason': 'Saved song'
                      }
                  ],
                });
    await tester.runAsync(() async {
      await db.useServer(app.state.server!);
      final primary = await db.getCurrentlySelectedServer();
      final policy =
          MusicRecommendationPlayability.forProfile(db, db.profileId);
      for (final item in items) {
        await library.save(item);
      }
      await policy.filter([first, other], toVideo: (entry) => entry.toVideo());
      policy.recordPlayback(played.toVideo(), BackendPlayback(primary),
          MusicPlayabilityOutcome.played);
    });
    await show(tester);
    Finder row(MusicLibraryEntry entry) =>
        find.byKey(ValueKey('music-listen-now-${entry.id}'));
    expect(row(first), findsNothing);
    expect(row(played), findsOneWidget);
    expect(tester.getTopLeft(row(played)).dy,
        lessThan(tester.getTopLeft(row(other)).dy));
    await tester.ensureVisible(row(played));
    await tester.tap(row(played));
    expectSongQueue([played.id], 0);
  });

  testWidgets(
      'Discover shows pending songs immediately and removes unavailable ones',
      (tester) async {
    const unavailable = MusicTrack(
        videoId: 'unavail0001', title: 'Unavailable recording', isListed: true);
    final proof = Completer<bool?>();
    usePlayableMusicFixtures(db,
        verify: (song) async =>
            song.videoId == unavailable.videoId ? false : await proof.future);
    catalog.holdDiscovery = true;
    await show(tester, settle: false);
    await tester.pumpAndSettle();
    catalog.discoveryPartials.single!([unavailable, _discovered]);
    await tester.pumpAndSettle();
    expect(find.text(unavailable.title), findsNothing);
    expect(find.text(_discovered.title), findsOneWidget);
    expect(proof.isCompleted, isFalse);
    await tester.ensureVisible(find.text(_discovered.title));
    await tester.tap(find.text(_discovered.title));
    await tester.pump();
    expectSongQueue([_discovered.videoId], 0);
    expect(proof.isCompleted, isFalse);
    proof.complete(true);
    await tester.pumpAndSettle();
    expect(find.text(unavailable.title), findsNothing);
    expect(find.text(_discovered.title), findsOneWidget);
    catalog.discoveries.single.complete([unavailable, _discovered]);
    await tester.pumpAndSettle();
    expect(find.text(unavailable.title), findsNothing);
    expect(find.text(_discovered.title), findsOneWidget);
  });

  for (final personalized in [false, true]) {
    final source = personalized ? 'interest' : 'generic';
    testWidgets(
        'For You displays ready $source songs while the first song is checking',
        (tester) async {
      final songs = [
        for (var i = 1; i <= 3; i++)
          MusicTrack(
              videoId: 'forYouSong$i',
              title: 'For You song $i',
              isListed: true),
      ];
      final slow = Completer<bool?>();
      final checked = <String>[];
      usePlayableMusicFixtures(db, verify: (song) async {
        checked.add(song.videoId);
        return song.videoId == songs.first.videoId ? await slow.future : true;
      });
      if (personalized) {
        final engine = RecommendationService.forProfile(db, db.profileId);
        await tester.runAsync(() => engine.setInterests(
            RecommendationDomain.music,
            explicitInterests: ['jazz piano']));
      }
      catalog.holdDiscovery = true;
      await show(tester, settle: false);
      await tester.pumpAndSettle();
      final publish =
          (personalized ? catalog.interestPartials : catalog.discoveryPartials)
              .single!;
      final response =
          (personalized ? catalog.interestResponses : catalog.discoveries)
              .single;
      Finder card(int index) =>
          find.byKey(ValueKey('music-discovery-${songs[index].videoId}'));
      publish(songs.take(2).toList());
      await waitForMusicState(tester, () => card(1).evaluate().isNotEmpty);
      expect(checked, contains(songs.first.videoId));
      expect(card(0), findsOneWidget);
      final firstSlot = tester.getTopLeft(card(0));
      final secondSlot = tester.getTopLeft(card(1));
      publish(songs);
      await waitForMusicState(tester, () => card(2).evaluate().isNotEmpty);
      expect(response.isCompleted, isFalse);
      expect(slow.isCompleted, isFalse);
      void expectStableSlots() {
        expect(tester.getTopLeft(card(0)), firstSlot);
        expect(tester.getTopLeft(card(1)), secondSlot);
        expect(firstSlot.dx, lessThan(secondSlot.dx));
        expect(secondSlot.dx, lessThan(tester.getTopLeft(card(2)).dx));
      }

      expectStableSlots();
      slow.complete(true);
      await tester.pumpAndSettle();
      expectStableSlots();
      response.complete(songs);
      await tester.pumpAndSettle();
      expectStableSlots();
      for (var i = 0; i < songs.length; i++) {
        expect(card(i), findsOneWidget);
      }
      await tester.ensureVisible(card(1));
      await tester.pumpAndSettle();
      await tester.tap(card(1));
      await tester.pump();
      expectSongQueue([songs[1].videoId], 0);
    });
  }

  testWidgets('Discover opens the verified copy from the full candidate window',
      (tester) async {
    final candidates = [
      for (var index = 0; index < 8; index++)
        MusicTrack(
            videoId: 'recordtest$index',
            title: index == 0 || index == 7 ? 'Same recording' : 'Song $index',
            artists: const ['Artist'],
            isListed: true),
    ];
    final good = candidates.last;
    final checked = <String>{};
    usePlayableMusicFixtures(db, verify: (song) async {
      checked.add(song.videoId);
      return song.videoId == good.videoId;
    });
    catalog.holdDiscovery = true;
    await show(tester, settle: false);
    await tester.pumpAndSettle();
    expect(catalog.discoveryIncludedPlaybackWindow, isTrue);
    catalog.discoveries.single.complete(candidates);
    await tester.pumpAndSettle();
    expect(checked, containsAll(candidates.map((song) => song.videoId)));
    final card = find.byKey(ValueKey('music-discovery-${good.videoId}'));
    expect(card, findsOneWidget);
    await tester.ensureVisible(card);
    await tester.tap(card);
    expectSongQueue([good.videoId], 0);
  });

  testWidgets(
      'expired Discover evidence rechecks then refills from the catalog',
      (tester) async {
    var now = DateTime.utc(2026, 12, 14);
    var allowFirst = true;
    const fallback = MusicTrack(
        videoId: 'freshmusic1',
        title: 'Verified fresh recording',
        isListed: true);
    usePlayableMusicFixtures(db,
        clock: () => now,
        verify: (song) async =>
            song.videoId != _discovered.videoId || allowFirst);
    catalog.holdDiscovery = true;
    await show(tester, settle: false);
    await tester.pumpAndSettle();
    catalog.discoveries.single.complete([_discovered]);
    await tester.pumpAndSettle();
    expect(find.text(_discovered.title), findsOneWidget);

    const elapsed = Duration(minutes: 9);
    now = now.add(elapsed);
    allowFirst = false;
    await tester.pump(elapsed);
    await tester.pumpAndSettle();
    expect(find.text(_discovered.title), findsNothing);
    expect(catalog.discoveries, hasLength(2));
    catalog.discoveries.last.complete([fallback]);
    await tester.pumpAndSettle();
    expect(find.text(fallback.title), findsOneWidget);
    expect(catalog.discoveries, hasLength(2));
  });

  testWidgets('Keep Listening uses music history and retires across profiles',
      (tester) async {
    await tester.runAsync(() async {
      await db.recordPlaybackHistory(
          PlaybackHistoryOrigin.music,
          HistoryVideoCache('listenagain', 'Listened song', 'Artist', '',
              musicMetadata:
                  const MusicMetadata(title: 'Listened song', artist: 'Artist'))
            ..created = DateTime.utc(2026, 1, 2));
      await db.recordPlaybackHistory(
          PlaybackHistoryOrigin.music,
          HistoryVideoCache('olderlisten', 'Earlier song', 'Artist', '',
              musicMetadata:
                  const MusicMetadata(title: 'Earlier song', artist: 'Artist'))
            ..created = DateTime.utc(2026, 1, 1));
      await db.recordPlaybackHistory(
          PlaybackHistoryOrigin.music,
          HistoryVideoCache('newerlisten', 'Later song', 'Artist', '',
              musicMetadata:
                  const MusicMetadata(title: 'Later song', artist: 'Artist'))
            ..created = DateTime.utc(2026, 1, 3));
      await db.recordPlaybackHistory(PlaybackHistoryOrigin.video,
          HistoryVideoCache('videohist01', 'Video history', 'Creator', ''));
    });
    await show(tester);
    expect(find.text('Listen now'), findsOneWidget);
    expect(find.text('Video history'), findsNothing);
    final card = find.byKey(const ValueKey('music-listen-now-listenagain'));
    expect(find.descendant(of: card, matching: find.text('Listened song')),
        findsOneWidget);
    await tester.ensureVisible(card);
    await tester.pumpAndSettle();
    await tester.tap(card);
    expectSongQueue(['listenagain'], 0);
    await playFromMenu(tester, card);
    expectSongQueue(['listenagain'], 0);
    await switchDiscoveryProfile(tester);
    await tester.pumpAndSettle();
    expect(find.text('Listened song'), findsNothing);
    expect(find.byKey(const ValueKey('music-listen-now-listenagain')),
        findsNothing);
    expect(catalog.searchCalls, 0);
    expect(catalog.discoveryCalls, 2);
  });

  for (final count in [1, 3, 20]) {
    testWidgets('Keep listening on a narrow phone with $count recent songs',
        (tester) async {
      tester.view.devicePixelRatio = 1;
      tester.view.physicalSize = const Size(320, 760);
      addTearDown(tester.view.reset);
      String id(int slot) => 'keepmusic${slot.toString().padLeft(2, '0')}';
      Finder card(int slot) =>
          find.byKey(ValueKey('music-listen-now-${id(slot)}'));
      await tester.runAsync(() async {
        for (var i = 0; i < count; i++) {
          final title = 'Recording $i';
          final artist = 'Artist $i';
          await db.recordPlaybackHistory(
              PlaybackHistoryOrigin.music,
              HistoryVideoCache(id(i), title, artist, '',
                  musicMetadata: MusicMetadata(title: title, artist: artist))
                ..created = DateTime.utc(2026, 1, 31 - i));
        }
      });
      await show(tester,
          textScale: count == 3 ? 1.4 : 1,
          screen: MusicHomePage(
              onSearch: () {},
              onLibrary: () {},
              phoneFilter: MusicHomeFilter.forYou));
      expect(find.text('Keep listening'), findsOneWidget);
      final shelf = find.byKey(const ValueKey('music-listen-now-tracks'));
      expect(tester.widget<MusicCatalogShelf>(shelf).itemCount,
          count > 18 ? 18 : count);
      await tester.ensureVisible(shelf);
      await tester.pumpAndSettle();
      final first = tester.getRect(card(0));
      if (count == 1) {
        expect(tester.getSize(shelf).height, lessThan(1.5 * first.height));
      } else {
        final below = tester.getRect(card(1));
        final next = tester.getRect(card(2));
        expect(below.left, closeTo(first.left, 1));
        expect(below.top, greaterThanOrEqualTo(first.bottom));
        expect(next.top, closeTo(first.top, 1));
        expect(next.left, greaterThanOrEqualTo(first.right));
      }
      if (count > 18) {
        expect(card(17).hitTestable(), findsNothing);
        final next = tester.getRect(card(2));
        for (var column = 1; column < 9; column++) {
          await tester.dragFrom(next.center, Offset(first.left - next.left, 0));
          await tester.pumpAndSettle();
        }
        final top = tester.getRect(card(16));
        final bottom = tester.getRect(card(17));
        expect(top.left, closeTo(bottom.left, 1));
        expect(top.bottom, lessThanOrEqualTo(bottom.top));
        expect(card(18), findsNothing);
        expect(card(19), findsNothing);
      }
      final selected = count > 18 ? 17 : count - 1;
      expect(card(selected).hitTestable(), findsOneWidget);
      await tester.tap(card(selected));
      expectSongQueue([id(selected)], 0);
    });
  }

  Future<void> saveLearnedTracks(WidgetTester tester) =>
      tester.runAsync(() async {
        for (var i = 1; i <= 7; i++) {
          await library.save(MusicLibraryEntry(
              kind: MusicLibraryKind.song,
              id: 'learnmusic$i',
              title: 'Learned track $i',
              subtitle: 'Artist $i'));
        }
      });

  testWidgets('returning to Music preserves Quick Picks without reranking',
      (tester) async {
    var rankings = 0;
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(const MethodChannel('videre/recommendations'),
            (call) async {
      final quick = (call.arguments as Map)['surface'] == 'quick_picks';
      if (quick) rankings++;
      return {
        'summary': <String, Object?>{},
        'ranked': [
          if (quick)
            for (final id in rankings == 1 ? [1, 2] : [2, 1])
              {'id': 'learnmusic$id', 'score': 1.0, 'reason': 'Saved song'},
        ]
      };
    });
    await saveLearnedTracks(tester);
    await show(tester);
    final initialCalls = rankings;
    Finder pick(int id) =>
        find.byKey(ValueKey('music-listen-now-learnmusic$id'));
    final first = tester.getTopLeft(pick(1));
    await show(tester, active: false);
    await show(tester);
    expect(rankings, initialCalls);
    expect(tester.getTopLeft(pick(1)), first);
  });

  for (final rtl in [false, true]) {
    testWidgets(
        'Quick Picks snap one column per swipe (${rtl ? 'RTL' : 'LTR'})',
        (tester) async {
      if (rtl) {
        tester.platformDispatcher.localesTestValue = [const Locale('ar')];
        addTearDown(tester.platformDispatcher.clearLocalesTestValue);
      }
      final forward = rtl ? 1.0 : -1.0;
      tester.view.devicePixelRatio = 1;
      tester.view.physicalSize = const Size(360, 640);
      addTearDown(tester.view.resetDevicePixelRatio);
      addTearDown(tester.view.resetPhysicalSize);
      final ids = List.generate(10, (i) => 'snappick00$i');
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
          .setMockMethodCallHandler(
              const MethodChannel('videre/recommendations'),
              (_) async => {
                    'ranked': [
                      for (final id in ids)
                        {'id': id, 'score': 1.0, 'reason': 'Saved song'},
                    ],
                  });
      await tester.runAsync(() async {
        for (final id in ids) {
          await library.save(MusicLibraryEntry(
              kind: MusicLibraryKind.song, id: id, title: id));
        }
      });
      await show(tester);
      final shelf = find.byKey(const ValueKey('music-listen-now-tracks'));
      Finder pick(int index) =>
          find.byKey(ValueKey('music-listen-now-${ids[index]}'));
      final leading = tester.getTopLeft(pick(0)).dx;
      Future<void> swipe(double distance) async {
        await tester.fling(shelf, Offset(distance, 0), 2400);
        await tester.pumpAndSettle();
      }

      // A short, slow drag returns to the original column.
      await tester.timedDrag(
          shelf, Offset(40 * forward, 0), const Duration(seconds: 1));
      await tester.pumpAndSettle();
      expect(tester.getTopLeft(pick(0)).dx, closeTo(leading, 1));

      // A fast swipe advances a single column even with a third available.
      await swipe(100 * forward);
      expect(tester.getTopLeft(pick(4)).dx, closeTo(leading, 1));
      await swipe(100 * forward);
      final lastColumn = tester.getRect(pick(8));
      expect(lastColumn.left, closeTo(leading, 1));
      expect(pick(9).hitTestable(), findsOneWidget);
      await swipe(100 * forward);
      expect(tester.getRect(pick(8)).left, closeTo(lastColumn.left, 1));

      await swipe(-100 * forward);
      expect(tester.getTopLeft(pick(4)).dx, closeTo(leading, 1));
      await tester.timedDrag(
          shelf, Offset(-210 * forward, 0), const Duration(seconds: 5));
      await tester.pumpAndSettle();
      expect(tester.getTopLeft(pick(0)).dx, closeTo(leading, 1));
      await swipe(-100 * forward);
      expect(tester.getTopLeft(pick(0)).dx, closeTo(leading, 1));

      // A wide gesture can travel past a whole column, but still advances one.
      tester.view.physicalSize = const Size(830, 800);
      await tester.pumpAndSettle();
      final tabletStart = tester.getTopLeft(pick(0)).dx;
      final shelfBounds = tester.getRect(shelf);
      await tester.flingFrom(
          Offset(rtl ? shelfBounds.left + 8 : shelfBounds.right - 8,
              shelfBounds.center.dy),
          Offset((shelfBounds.width - 16) * forward, 0),
          3000);
      await tester.pumpAndSettle();
      expect(tester.getTopLeft(pick(4)).dx, closeTo(tabletStart, 1));

      // When all three columns fit, a swipe cannot page into empty space.
      tester.view.physicalSize = const Size(1440, 800);
      await tester.pumpAndSettle();
      final wideStart = tester.getTopLeft(pick(0)).dx;
      expect(pick(9).hitTestable(), findsOneWidget);
      await swipe(100 * forward);
      expect(tester.getTopLeft(pick(0)).dx, closeTo(wideStart, 1));
    });
  }

  for (final retainsSong in [true, false]) {
    testWidgets(
        'TV Back restores the Quick Pick ${retainsSong ? 'across lanes' : 'at the nearest remaining slot'}',
        (tester) async {
      final previousTv = isTv;
      isTv = true;
      addTearDown(() => isTv = previousTv);
      tester.view.devicePixelRatio = 1;
      tester.view.physicalSize = const Size(960, 720);
      addTearDown(tester.view.resetDevicePixelRatio);
      addTearDown(tester.view.resetPhysicalSize);
      var ranking = [1, 2, 3, 4, 5, 6, 7];
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
          .setMockMethodCallHandler(
              const MethodChannel('videre/recommendations'),
              (_) async => {
                    'summary': <String, Object?>{},
                    'ranked': [
                      for (final number in ranking)
                        {
                          'id': 'learnmusic$number',
                          'score': 1.0,
                          'reason': 'Saved song'
                        },
                    ],
                  });
      await saveLearnedTracks(tester);
      await show(tester);
      Finder pickTitle(int number) => find.descendant(
          of: find.byKey(ValueKey('music-listen-now-learnmusic$number')),
          matching: find.text('Learned track $number'));
      final played = pickTitle(6);
      final navigator = Navigator.of(tester.element(played));
      router.openPlayer = () => navigator.push<void>(MaterialPageRoute(
          builder: (_) => const Scaffold(body: Text('Playing Quick Pick'))));
      await tester.ensureVisible(played);
      Focus.of(tester.element(played)).requestFocus();
      await tester.pumpAndSettle();
      await tester.sendKeyEvent(LogicalKeyboardKey.enter);
      await tester.pumpAndSettle();
      expect(find.text('Playing Quick Pick'), findsOneWidget);
      expect((router.pushed!.args as MusicRouteArgs).videoId, 'learnmusic6');

      ranking = retainsSong ? [6, 1, 2, 3, 4, 5, 7] : [1, 2];
      await tester.runAsync(() => db.recordPlaybackHistory(
          PlaybackHistoryOrigin.music,
          HistoryVideoCache('learnmusic6', 'Learned track 6', 'Artist', '',
              musicMetadata: const MusicMetadata(
                  title: 'Learned track 6', artist: 'Artist'))));
      if (!retainsSong) {
        await tester.runAsync(() async {
          for (var i = 3; i <= 7; i++) {
            await library.remove(MusicLibraryKind.song, 'learnmusic$i');
          }
          await db.saveFilter(
              VideoFilter(value: 'Learned track 6')..hideFromFeed = true);
        });
      }
      playbackHistoryRevision.value++;
      await tester.pumpAndSettle();
      await tester.binding.handlePopRoute();
      await tester.pumpAndSettle();
      if (retainsSong) {
        expect(tester.getRect(played).top,
            lessThan(tester.getRect(pickTitle(1)).top));
      } else {
        expect(played, findsNothing);
      }
      expect(
          Focus.of(tester.element(pickTitle(retainsSong ? 6 : 2)))
              .hasPrimaryFocus,
          isTrue);
    });
  }

  testWidgets('Flow local shelves respect rank and play only the chosen song',
      (tester) async {
    final messenger =
        TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
    messenger.setMockMethodCallHandler(
        const MethodChannel('videre/recommendations'),
        (_) async => {
              'ranked': <Object?>[],
              'summary': {
                'onRepeat': ['learnmusic2', 'learnmusic1', 'unknown0001'],
                'rediscover': ['learnmusic1', 'learnmusic3', 'learnmusic4'],
                'timeBucket': 'WeekendEvening',
                'timeOfDay': [
                  'learnmusic2',
                  'learnmusic5',
                  'learnmusic6',
                  'learnmusic7'
                ],
              },
            });
    await saveLearnedTracks(tester);
    await show(tester);
    expect(find.text('On repeat'), findsOneWidget);
    expect(find.text('Rediscover'), findsNothing);
    expect(find.text('Your evening rotation'), findsOneWidget);
    expect(
        find.byKey(const ValueKey('music-rotation-learnmusic2')), findsNothing);
    final first = find.byKey(const ValueKey('music-listen-now-learnmusic2'));
    final second = find.byKey(const ValueKey('music-listen-now-learnmusic1'));
    expect(tester.getTopLeft(first).dy, lessThan(tester.getTopLeft(second).dy));
    await tester.ensureVisible(second);
    await tester.pumpAndSettle();
    await tester.tap(second);
    expectSongQueue(['learnmusic1'], 0);
    expect(find.text('Learned track 1'), findsOneWidget);
    expect(catalog.relatedSeeds, isEmpty);
    expect(
        catalog.discoveryArtists, [null, 'Artist 7', 'Artist 6', 'Artist 5']);
  });

  List<String> stubMixRanking() {
    final requests = <String>[];
    final messenger =
        TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
    messenger.setMockMethodCallHandler(
        const MethodChannel('videre/recommendations'), (call) async {
      final args = call.arguments as Map;
      final surface = args['surface'] as String;
      if ((args['candidates'] as List).isNotEmpty) requests.add(surface);
      return {
        'ranked': [
          if (surface == 'discover')
            for (final track in (args['candidates'] as List).reversed)
              {'id': (track as Map)['id'], 'score': 1, 'reason': 'Learned'},
        ],
        'summary': {
          'dailyMixes': [
            {
              'label': 'Artist',
              'seedTrackIds': [
                'learnmusic1',
                'learnmusic2',
                'learnmusic3',
                'learnmusic4',
              ]
            },
          ],
        },
      };
    });
    return requests;
  }

  final mixTracks = [
    for (var index = 1; index <= 4; index++)
      MusicTrack(videoId: 'related000$index', title: 'Related song $index'),
  ];
  final mix = find.byKey(const ValueKey('music-daily-mix-0'));

  final followedChannel = 'UC${'a' * 22}';
  final savedUpload = MusicLibraryEntry(
      kind: MusicLibraryKind.song,
      id: 'savedSong01',
      title: 'Saved upload',
      subtitle: 'Followed artist',
      uploaderChannelId: followedChannel,
      isListed: true);
  final listenNowUpload =
      find.byKey(const ValueKey('music-listen-now-savedSong01'));

  testWidgets('Quick Picks respects uploader cooldowns on credited songs',
      (tester) async {
    await tester.runAsync(() async {
      for (var i = 1; i <= 2; i++) {
        await library.save(MusicLibraryEntry(
            kind: MusicLibraryKind.song,
            id: 'learnmusic$i',
            title: 'Saved $i',
            subtitle: 'Singer',
            artistCredits: const [
              MusicArtistCredit(name: 'Singer', id: 'UC0000000000000000000001'),
            ],
            uploaderChannelId:
                i == 1 ? followedChannel : 'UC0000000000000000000002',
            isListed: true));
      }
    });
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(
            const MethodChannel('videre/recommendations'),
            (_) async => {
                  'ranked': <Object?>[],
                  'summary': {
                    'hiddenArtists': ['uploader:$followedChannel'],
                    'dailyMixes': [
                      {
                        'label': 'Singer',
                        'seedTrackIds': ['learnmusic1', 'learnmusic2']
                      }
                    ],
                  },
                });
    await show(tester);
    expect(find.byKey(const ValueKey('music-listen-now-learnmusic2')),
        findsOneWidget);
    expect(find.byKey(const ValueKey('music-listen-now-learnmusic1')),
        findsNothing);
    expect(catalog.relatedSeeds, isEmpty);
  });

  Future<_FollowedMusic> followArtist(WidgetTester tester,
      {List<Map<String, String>>? rankings}) async {
    final oldService = service;
    final uploads = _FollowedMusic();
    service = uploads;
    addTearDown(() => service = oldService);
    final server = app.state.server!.copyWith(inUse: true);
    await app.change(tester, app.state.copyWith(server: server));
    await tester.runAsync(() => db.addOfflineSubscription(OfflineSubscription(
        channelId: followedChannel, channelName: 'Followed artist')));
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(const MethodChannel('videre/recommendations'),
            (call) async {
      final args = call.arguments as Map;
      final songs = (args['candidates'] as List).cast<Map>();
      if (args['surface'] == 'quick_picks') {
        rankings?.add({
          for (final song in songs)
            song['id'] as String: song['authorId'] as String,
        });
      }
      return {
        'summary': <String, Object?>{},
        'ranked': [
          for (final song in songs)
            {'id': song['id'], 'score': 1, 'reason': 'Followed'}
        ],
      };
    });
    return uploads;
  }

  testWidgets('Quick Picks fetch uploads while a saved song is being checked',
      (tester) async {
    final uploads = await followArtist(tester);
    await tester.runAsync(() => library.save(savedUpload));
    final saved = Completer<bool?>();
    var savedChecks = 0;
    usePlayableMusicFixtures(db, verify: (song) async {
      if (song.videoId != savedUpload.id) return true;
      savedChecks++;
      return saved.future;
    });
    await show(tester);
    final readsWhileChecking = uploads.reads;
    expect(savedChecks, 1);
    expect(listenNowUpload, findsNothing);
    saved.complete(true);
    await tester.pumpAndSettle();
    expect(readsWhileChecking, 1);
    expect(uploads.reads, 1);
    expect(listenNowUpload, findsOneWidget);
    expect(find.text('Upload 1'), findsOneWidget);
  });

  for (final filter in ['charts', 'genres']) {
    testWidgets('Quick Picks stop checking hidden uploads on $filter',
        (tester) async {
      final uploads = await followArtist(tester);
      uploads.batch = [1, 2, 3, 4];
      await tester.runAsync(() => library.save(savedUpload));
      final pending = Completer<bool?>();
      final checked = <String>[];
      usePlayableMusicFixtures(db, verify: (song) async {
        if (!song.videoId.startsWith('followed')) return true;
        checked.add(song.videoId);
        return pending.future;
      });
      await show(tester);
      expect(checked.toSet(), hasLength(2));
      expect(listenNowUpload, findsOneWidget);
      await selectFilter(tester, filter);
      pending.complete(true);
      await tester.pumpAndSettle();
      expect(checked, hasLength(2));
      expect(listenNowUpload, findsOneWidget);
      await selectFilter(tester, 'forYou');
      expect(checked.toSet(), {for (final i in uploads.batch!) 'followed00$i'});
      expect(find.text('Upload 1'), findsOneWidget);
      expect(listenNowUpload, findsOneWidget);
    });
  }

  testWidgets('Quick Picks rank only retained uploads after a roster change',
      (tester) async {
    final rankings = <Map<String, String>>[];
    final uploads = await followArtist(tester, rankings: rankings);
    final other = 'UC${'b' * 22}';
    await tester.runAsync(() async {
      await db.addOfflineSubscription(
          OfflineSubscription(channelId: other, channelName: 'Other artist'));
      await library.save(savedUpload);
    });
    final pending = Completer<bool?>();
    usePlayableMusicFixtures(db,
        verify: (song) async =>
            song.videoId == savedUpload.id ? true : await pending.future);
    await show(tester);
    final retained = Map.of(rankings.last);
    expect(retained, hasLength(3));
    final hidden = retained.keys.singleWhere((id) => retained[id] == other);
    retained.remove(hidden);
    await selectFilter(tester, 'charts');
    pending.complete(true);
    await tester.pumpAndSettle();
    await tester.runAsync(() => MusicVisibility.forProfile(db, db.profileId)
        .snooze(MusicTrack(videoId: hidden, title: hidden),
            const Duration(days: 1)));
    uploads.batch = [];
    rankings.clear();
    await selectFilter(tester, 'forYou');
    expect(uploads.reads, 4);
    expect(rankings, [retained]);
    expect(listenNowUpload, findsOneWidget);
  });

  testWidgets('refreshing Quick picks gets new uploads only for that row',
      (tester) async {
    final uploads = await followArtist(tester);
    await saveLearnedTracks(tester);
    await show(tester);
    final calls = catalog.discoveryCalls;
    final first = find.byKey(const ValueKey('music-listen-now-learnmusic7'));
    final before = tester.getTopLeft(first);
    expect(uploads.reads, 1);
    expect(find.text('Upload 1'), findsOneWidget);
    final refresh = find.byKey(const ValueKey('music-quick-picks-refresh'));
    await tester.ensureVisible(refresh);
    await tester.tap(refresh);
    await tester.pumpAndSettle();
    expect(uploads.reads, 2);
    expect(find.text('Upload 2'), findsOneWidget);
    expect(find.text('Upload 1'), findsNothing);
    uploads.batch = [];
    await tester.tap(refresh);
    await tester.pumpAndSettle();
    expect(uploads.reads, 3);
    expect(find.text('Upload 2'), findsOneWidget);
    expect(
        find.text(
            'Could not refresh. Showing the previously loaded selection.'),
        findsOneWidget);
    expect(catalog.discoveryCalls, calls);
    await tester.ensureVisible(first);
    await tester.pumpAndSettle();
    final row = find.byKey(const ValueKey('music-listen-now-tracks'));
    expect(tester.getTopLeft(first).dy, closeTo(tester.getTopLeft(row).dy, 1));
    expect(tester.getTopLeft(first).dx, before.dx);
  });

  testWidgets('refreshing Listen now keeps Discover and prepared mixes',
      (tester) async {
    stubMixRanking();
    await saveLearnedTracks(tester);
    await show(tester);
    catalog.relatedResponses.single.complete(mixTracks);
    await tester.pumpAndSettle();
    expect(mix, findsOneWidget);
    final calls = catalog.discoveryCalls;
    expect(catalog.relatedSeeds, hasLength(1));
    final first = find.byKey(const ValueKey('music-listen-now-learnmusic7'));
    final next = find.byKey(const ValueKey('music-listen-now-learnmusic6'));
    expect(tester.getTopLeft(first).dy, lessThan(tester.getTopLeft(next).dy));
    final refresh = find.byKey(const ValueKey('music-listen-now-refresh'));
    expect(tester.widget<IconButton>(refresh).tooltip, 'Refresh Listen now');
    await tester.ensureVisible(refresh);
    await tester.tap(refresh);
    await tester.pumpAndSettle();
    expect(tester.getTopLeft(next).dy, lessThan(tester.getTopLeft(first).dy));
    expect(catalog.discoveryCalls, calls);
    expect(catalog.relatedSeeds, hasLength(1));
    expect(mix, findsOneWidget);
  });

  testWidgets('refreshing one daily mix keeps prior songs on failure',
      (tester) async {
    stubMixRanking();
    await saveLearnedTracks(tester);
    await show(tester);
    catalog.relatedResponses.single.complete(mixTracks);
    await tester.pumpAndSettle();
    final calls = catalog.discoveryCalls;
    final refresh = find.byKey(const ValueKey('music-daily-mix-refresh-0'));
    expect(tester.widget<IconButton>(refresh).tooltip, 'Refresh Artist Mix');
    await tester.ensureVisible(refresh);
    await tester.tap(refresh);
    await tester.pump();
    expect(tester.widget<IconButton>(refresh).onPressed, isNull);
    expect(mix, findsOneWidget);
    expect(catalog.relatedSeeds, hasLength(2));
    catalog.relatedResponses.last.complete([]);
    await tester.pumpAndSettle();
    expect(mix, findsOneWidget);
    expect(tester.widget<IconButton>(refresh).onPressed, isNotNull);
    await tester.pump(const Duration(seconds: 5));
    await tester.pumpAndSettle();
    await tester.ensureVisible(refresh);
    await tester.tap(refresh);
    await tester.pump();
    expect(catalog.relatedSeeds, hasLength(3));
    const newSong = MusicTrack(videoId: 'related0005', title: 'Added song');
    catalog.relatedResponses.last.complete([newSong, ...mixTracks]);
    await tester.pumpAndSettle();
    expect(catalog.discoveryCalls, calls);
    await tester.tap(mix);
    await tester.pumpAndSettle();
    final play = find.byKey(const ValueKey('music-collection-play'));
    await tester.ensureVisible(play);
    await tester.tap(play);
    expect(player.plays.single.ids.first, newSong.videoId);
    expect(player.plays.single.ids, hasLength(5));
  });

  testWidgets('daily mix renews playback checks without replacing the songs',
      (tester) async {
    var now = DateTime.utc(2026, 12, 14);
    final fullMix = [
      for (var index = 1; index <= 14; index++)
        MusicTrack(
            videoId: 'related${index.toString().padLeft(4, '0')}',
            title: 'Related song $index'),
    ];
    final checked = <String>[];
    usePlayableMusicFixtures(db,
        clock: () => now,
        verify: (song) async {
          checked.add(song.videoId);
          return true;
        });
    stubMixRanking();
    await saveLearnedTracks(tester);
    await show(tester);
    catalog.relatedResponses.single.complete(fullMix);
    await tester.pumpAndSettle();
    expect(mix, findsOneWidget);
    const elapsed = Duration(minutes: 9);
    now = now.add(elapsed);
    await tester.pump(elapsed);
    await tester.pumpAndSettle();
    expect(catalog.relatedSeeds, hasLength(1));
    expect(mix, findsOneWidget);
    for (final song in fullMix) {
      expect(checked.where((id) => id == song.videoId), hasLength(2));
    }
  });

  for (final tablet in [false, true]) {
    testWidgets(
        'daily mix opens immediately with its prepared ranked songs on ${tablet ? 'tablet' : 'phone'}',
        (tester) async {
      tester.view.devicePixelRatio = 1;
      tester.view.physicalSize =
          tablet ? const Size(960, 640) : const Size(390, 844);
      addTearDown(tester.view.resetDevicePixelRatio);
      addTearDown(tester.view.resetPhysicalSize);
      final readyTracks = tablet
          ? [
              for (var index = 1; index <= 14; index++)
                MusicTrack(
                    videoId: 'related${index.toString().padLeft(4, '0')}',
                    title: 'Related song $index'),
            ]
          : mixTracks;
      final requests = stubMixRanking();
      await saveLearnedTracks(tester);
      await show(tester);
      expect(catalog.relatedSeeds, [
        ['learnmusic1', 'learnmusic2', 'learnmusic3']
      ]);
      expect(mix, findsNothing);
      final previousRanks =
          requests.where((surface) => surface == 'quick_picks').length;
      await tester.runAsync(() => db.recordPlaybackHistory(
          PlaybackHistoryOrigin.music,
          HistoryVideoCache('learnmusic1', 'Learned track 1', 'Artist 1', '',
              musicMetadata: const MusicMetadata(
                  title: 'Learned track 1', artist: 'Artist 1'))));
      playbackHistoryRevision.value++;
      await tester.pumpAndSettle();
      expect(requests.where((surface) => surface == 'quick_picks').length,
          greaterThan(previousRanks));
      catalog.relatedResponses.single.complete(readyTracks);
      await tester.pumpAndSettle();
      expect(mix, findsOneWidget);
      expect(requests.where((surface) => surface == 'discover'), hasLength(1));
      await tester.runAsync(() => db.recordPlaybackHistory(
          PlaybackHistoryOrigin.music,
          HistoryVideoCache('learnmusic2', 'Learned track 2', 'Artist 2', '',
              musicMetadata: const MusicMetadata(
                  title: 'Learned track 2', artist: 'Artist 2'))));
      playbackHistoryRevision.value++;
      await tester.pumpAndSettle();
      await tester.ensureVisible(mix);
      await tester.tap(mix);
      await tester.pumpAndSettle();
      expect(find.text('Artist Mix'), findsOneWidget);
      expect(find.byKey(const ValueKey('music-collection-load')), findsNothing);
      final song = find.text(readyTracks.last.title);
      final play = find.byKey(const ValueKey('music-collection-play'));
      final details =
          find.byKey(const ValueKey('music-collection-details-pane'));
      expect(song, findsOneWidget);
      if (tablet) {
        expect(details, findsOneWidget);
        expect(tester.getCenter(play).dx, lessThan(tester.getCenter(song).dx));
      } else {
        expect(details, findsNothing);
        expect(tester.getCenter(play).dy, lessThan(tester.getCenter(song).dy));
      }
      expect(catalog.relatedResponses, hasLength(1));
      expect(requests.where((surface) => surface == 'discover'), hasLength(1));
      await tester.ensureVisible(song);
      await tester.longPress(song);
      await tester.pumpAndSettle();
      expect(find.byKey(const ValueKey('music-song-play')), findsOneWidget);
      expect(find.byType(MusicSongSelectionBar), findsNothing);
      await tester.binding.handlePopRoute();
      await tester.pumpAndSettle();
      await tester.ensureVisible(play);
      await tester.tap(play);
      expect(player.plays.single.ids,
          readyTracks.reversed.map((track) => track.videoId));
      if (tablet) {
        final scroller = find.descendant(
            of: find.byKey(const ValueKey('music-collection-tracks-pane')),
            matching: find.byType(Scrollable));
        final state = tester.state<ScrollableState>(scroller);
        await tester.drag(scroller, const Offset(0, -180));
        await tester.pumpAndSettle();
        final offset = state.position.pixels;
        expect(offset, greaterThan(0));

        tester.view.physicalSize = const Size(390, 844);
        await tester.pumpAndSettle();
        expect(details, findsNothing);
        expect(tester.state<ScrollableState>(scroller), same(state));
        expect(state.position.pixels, closeTo(offset, 1));
      }
      await tester.binding.handlePopRoute();
      await tester.pumpAndSettle();
      expect(play, findsNothing);
      expect(mix, findsOneWidget);
    });
  }

  for (final fails in [true, false]) {
    testWidgets(
        'daily mix stays hidden after ${fails ? 'failed recall' : 'insufficient tracks'}',
        (tester) async {
      stubMixRanking();
      await saveLearnedTracks(tester);
      await show(tester);
      final response = catalog.relatedResponses.single;
      if (fails) {
        response.completeError(StateError('Related songs unavailable'));
      } else {
        response.complete(mixTracks.take(3).toList());
      }
      await tester.pumpAndSettle();
      expect(mix, findsNothing);
      expect(find.byKey(const ValueKey('music-daily-mixes')), findsNothing);
      expect(tester.takeException(), isNull);
      await show(tester, active: false);
      await show(tester);
      expect(mix, findsNothing);
      if (fails) {
        expect(catalog.relatedResponses, hasLength(2));
        catalog.relatedResponses.last.complete(mixTracks);
        await tester.pumpAndSettle();
        expect(mix, findsOneWidget);
      } else {
        expect(catalog.relatedResponses, hasLength(1));
      }
    });
  }

  testWidgets('Daily Mix starts with the proven copy in its ranked slot',
      (tester) async {
    const channel = 'UC0123456789012345678901';
    const credits = [MusicArtistCredit(name: 'Artist', id: channel)];
    MusicTrack copy(String id) => MusicTrack(
        videoId: id,
        title: 'One ranked recording',
        artistCredits: credits,
        uploaderChannelId: channel,
        durationSeconds: 180,
        isListed: true);
    final first = copy('copyorig001');
    final preferred = copy('copybest001');
    stubMixRanking();
    await saveLearnedTracks(tester);
    await tester.runAsync(() async {
      await db.useServer(app.state.server!);
      final primary = await db.getCurrentlySelectedServer();
      MusicRecommendationPlayability.forProfile(db, db.profileId)
          .recordPlayback(preferred.toVideo(), BackendPlayback(primary),
              MusicPlayabilityOutcome.played);
    });
    await show(tester);
    catalog.relatedResponses.single
        .complete([...mixTracks.take(3), preferred, first]);
    await tester.pumpAndSettle();
    await tester.ensureVisible(mix);
    await tester.tap(mix);
    await tester.pumpAndSettle();
    final play = find.byKey(const ValueKey('music-collection-play'));
    await tester.ensureVisible(play);
    await tester.tap(play);
    expect(player.plays.single.ids, [
      preferred.videoId,
      ...mixTracks.take(3).toList().reversed.map((t) => t.videoId)
    ]);
  });

  testWidgets('daily mix waits for visible Music and drops hidden results',
      (tester) async {
    stubMixRanking();
    await saveLearnedTracks(tester);
    await show(tester, active: false);
    expect(catalog.relatedSeeds, isEmpty);
    await show(tester);
    final current = catalog.relatedGuards.single!;
    expect(current(), isTrue);
    await show(tester, active: false);
    expect(current(), isFalse);
    catalog.relatedResponses.single.complete(mixTracks);
    await tester.pumpAndSettle();
    await show(tester);
    expect(catalog.relatedResponses, hasLength(2));
    expect(mix, findsNothing);
    catalog.relatedResponses.last.complete(mixTracks);
    await tester.pumpAndSettle();
    expect(mix, findsOneWidget);
  });

  for (final scope in ['profile', 'server', 'proxy']) {
    testWidgets('daily mix drops a late response after a $scope change',
        (tester) async {
      stubMixRanking();
      await saveLearnedTracks(tester);
      await show(tester);
      final current = catalog.relatedGuards.single!;
      final original = catalog.relatedResponses.single;
      switch (scope) {
        case 'profile':
          final next =
              (await tester.runAsync(() => db.createProfile('Second')))!;
          await tester.runAsync(() => db.useProfile(next.id));
          await app.change(tester, app.state.copyWith(profileId: next.id));
        case 'server':
          await app.change(
              tester,
              app.state.copyWith(
                  server: const Server(url: 'https://second.example')));
        case 'proxy':
          await tester.runAsync(() =>
              NetworkProxy.instance.apply(SocksProxyConfig(enabled: true)));
      }
      expect(current(), isFalse);
      original.complete(mixTracks);
      await tester.pumpAndSettle();
      expect(mix, findsNothing);
      if (scope == 'profile') {
        expect(catalog.relatedResponses, hasLength(1));
      } else {
        expect(catalog.relatedResponses, hasLength(2));
        catalog.relatedResponses.last.complete(mixTracks);
        await waitForMusicState(tester, () => mix.evaluate().isNotEmpty);
        expect(mix, findsOneWidget);
      }
    });
  }

  testWidgets('daily mix ignores background results and resumes on return',
      (tester) async {
    final binding = tester.binding;
    final previous = binding.lifecycleState;
    addTearDown(() => binding
        .handleAppLifecycleStateChanged(previous ?? AppLifecycleState.resumed));
    binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
    stubMixRanking();
    await saveLearnedTracks(tester);
    await show(tester);
    final current = catalog.relatedGuards.single!;
    binding.handleAppLifecycleStateChanged(AppLifecycleState.paused);
    expect(current(), isFalse);
    catalog.relatedResponses.single.complete(mixTracks);
    await tester.pump();
    expect(catalog.relatedResponses, hasLength(1));
    binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
    await tester.pumpAndSettle();
    expect(mix, findsNothing);
    expect(catalog.relatedResponses, hasLength(2));
    catalog.relatedResponses.last.complete(mixTracks);
    await tester.pumpAndSettle();
    expect(mix, findsOneWidget);
  });

  testWidgets('Music Home routes local audio episodes and honors RSS-only mode',
      (tester) async {
    final settings = TestSettingsCubit(SettingsState.init(), app);
    addTearDown(settings.close);
    final feed = PodcastFeed(
        id: 'a' * 64,
        feedUrl: 'https://publisher.example/feed.xml',
        title: 'Mixed feed',
        episodes: [
          for (var i = 1; i <= 6; i++)
            PodcastEpisode(
                id: i.toString().padLeft(64, '0'),
                title: 'Audio episode $i',
                mediaUrl: 'https://publisher.example/$i.mp3',
                mimeType: 'audio/mpeg',
                publishedAt: DateTime.utc(2026, 1, i)),
          PodcastEpisode(
              id: 'b' * 64,
              title: 'Video episode',
              mediaUrl: 'https://publisher.example/video.mp4',
              mimeType: 'video/mp4',
              publishedAt: DateTime.utc(2026, 1, 7)),
        ]);
    await tester.runAsync(() => db.saveSetting(SettingsValue(
        podcastLibrarySettingName,
        jsonEncode({
          'version': 1,
          'feeds': [feed.toJson()],
        }))));
    await app.change(tester, app.state.copyWith(server: null));
    await show(tester, settings: settings);

    expect(find.text('Video episode'), findsNothing);
    final latest = find.text('Audio episode 6');
    expect(latest, findsOneWidget);
    expect(tester.getTopLeft(latest).dy,
        lessThan(tester.getTopLeft(find.text('Audio episode 5')).dy));
    await tester.ensureVisible(latest);
    await tester.tap(latest);
    await tester.pumpAndSettle();
    expect(
        player.podcasts.episode?.mediaUrl, 'https://publisher.example/6.mp3');
    expect(player.podcasts.feedTitle, 'Mixed feed');
    expect(find.text('Audio episode 1'), findsNothing);
    final more = find.widgetWithText(TextButton, 'Load more');
    await tester.ensureVisible(more);
    await tester.tap(more);
    await tester.pumpAndSettle();
    expect(find.text('Audio episode 1'), findsOneWidget);
    final discoverHeading = find.text('Discover');
    expect(tester.getTopLeft(latest).dy,
        lessThan(tester.getTopLeft(discoverHeading).dy));
    const podcastSection = MusicHomeSection.podcasts();
    final order = [...settings.state.musicLayout.orderedHomeSections]
      ..remove(podcastSection)
      ..add(podcastSection);
    await tester.runAsync(() => settings
        .setMusicLayout(settings.state.musicLayout.reorderHomeSections(order)));
    await tester.pumpAndSettle();
    expect(tester.getTopLeft(latest).dy,
        greaterThan(tester.getTopLeft(discoverHeading).dy));
    expect(find.text('Audio episode 1'), findsOneWidget);

    await tester.runAsync(() => settings.setMusicLayout(settings
        .state.musicLayout
        .copyWith(homeSections: const [MusicHomeSection.discover()])));
    await tester.pumpAndSettle();
    expect(latest, findsOneWidget);

    await tester.runAsync(() => settings.setRouteRssByMediaType(false));
    await tester.pumpAndSettle();
    expect(latest, findsNothing);
    final podcasts = PodcastLibraryService.forProfile(db, db.profileId);
    expect(podcasts.feeds.single.episodes, hasLength(7));

    await tester.runAsync(() => settings.setRouteRssByMediaType(true));
    await tester.pumpAndSettle();
    expect(latest, findsOneWidget);
    await tester.runAsync(() => podcasts.remove(feed.id));
    await tester.pumpAndSettle();
    expect(latest, findsNothing);
    expect(find.text('Podcasts'), findsNothing);
  });

  testWidgets('retained Keep Listening updates while learning is paused',
      (tester) async {
    final settings = TestSettingsCubit(SettingsState.init(), app);
    addTearDown(settings.close);
    await tester.runAsync(() =>
        RecommendationService.forProfile(db, db.profileId)
            .setLearningEnabled(RecommendationDomain.music, false));
    await show(tester, settings: settings);
    expect(find.byKey(const ValueKey('music-listen-now-listenagain')),
        findsNothing);
    await tester.runAsync(() => db.recordPlaybackHistory(
        PlaybackHistoryOrigin.music,
        HistoryVideoCache('listenagain', 'Newly listened song', 'Artist', '',
            musicMetadata: const MusicMetadata(
                title: 'Newly listened song', artist: 'Artist'))));
    playbackHistoryRevision.positionChanged('playing');
    await tester.pumpAndSettle();
    expect(find.byKey(const ValueKey('music-listen-now-listenagain')),
        findsNothing);
    playbackHistoryRevision.value++;
    await tester.pumpAndSettle();
    expect(find.text('Listen now'), findsOneWidget);
    final historyCard =
        find.byKey(const ValueKey('music-listen-now-listenagain'));
    expect(
        find.descendant(
            of: historyCard, matching: find.text('Newly listened song')),
        findsOneWidget);
    expect(find.text('Newly listened song'), findsOneWidget);
    final shortcuts = find.byKey(const ValueKey('music-home-search'));
    final original = settings.state.musicLayout;
    await tester.runAsync(() =>
        settings.setMusicLayout(original.copyWith(showRecentActivity: false)));
    await tester.pumpAndSettle();
    // Recent activity no longer boosts its position, but the same recording
    // remains available as a local candidate in Listen now.
    expect(historyCard, findsOneWidget);
    expect(shortcuts, findsOneWidget);
    await tester.runAsync(() =>
        settings.setMusicLayout(original.copyWith(showHomeShortcuts: false)));
    await tester.pumpAndSettle();
    expect(shortcuts, findsNothing);
    expect(find.text('Saved songs'), findsOneWidget);
    expect(historyCard, findsOneWidget);
    expect(catalog.discoveryCalls, 1);
    expect(catalog.searchCalls, 0);
  });

  testWidgets('Home uses local music without loading a trending feed',
      (tester) async {
    await show(tester);
    expect(find.byKey(const ValueKey('music-home-shortcuts')), findsOneWidget);
    expect(find.text('Saved songs'), findsOneWidget);
    expect(find.text('Search suggestions'), findsNothing);
    expect(find.text('Listen now'), findsOneWidget);
    expect(find.text('Discover'), findsOneWidget);
    expect(catalog.genres, _genres);
    expect(catalog.chartRequests, hasLength(1));
    expect(find.text('Trending music'), findsNothing);
    expect(find.byType(CircularProgressIndicator), findsNothing);
    expect(catalog.trendingCalls, 0);
    expect(catalog.searchCalls, 0);
    expect(catalog.discoveryCalls, 1);
  });

  testWidgets('Discover preloads Charts and Genres without offstage progress',
      (tester) async {
    catalog.holdDiscovery = catalog.holdGenres = true;
    final chart = catalog.chartResponse = Completer<List<MusicTrack>>();
    const regional =
        MusicTrack(videoId: 'chartTrack1', title: 'Regional recording');
    await show(tester, settle: false);
    final status = find.bySemanticsLabel('Finding music…');
    final discovery = find.byKey(const ValueKey('music-discovery-loading'));
    final charts = find.byKey(const ValueKey('music-home-chart-loading'));
    final explore = find.byKey(const ValueKey('music-explore-loading'));
    expect(discovery, findsOneWidget);
    expect(charts, findsNothing);
    expect(explore, findsNothing);
    expect(catalog.genres, isEmpty);
    expect(catalog.chartRequests, isEmpty);
    expect(tester.getSemantics(status), containsSemantics(isLiveRegion: true));

    catalog.discoveries.single.complete([_discovered]);
    await tester.pumpAndSettle();
    expect(status, findsNothing);
    expect(find.text(_discovered.title), findsOneWidget);
    expect(catalog.chartRequests, hasLength(1));
    expect(catalog.genres, isEmpty);

    chart.complete([regional]);
    await tester.pumpAndSettle();
    for (var index = 0; index < _genres.length; index++) {
      expect(catalog.genres, _genres.take(index + 1).toList());
      expect(status, findsNothing);
      catalog.genreResponses[index].complete(_genreTracks(_genres[index]));
      await tester.pumpAndSettle();
    }

    await selectFilter(tester, 'charts');
    expect(find.text(regional.title), findsOneWidget);
    expect(find.text(_discovered.title), findsNothing);
    expect(charts, findsNothing);
    expect(status, findsNothing);
    await selectFilter(tester, 'genres');
    expect(find.text(regional.title), findsNothing);
    for (final label in _genreLabels) {
      expect(find.text(label), findsOneWidget);
    }
    expect(explore, findsNothing);
    expect(status, findsNothing);
    await selectFilter(tester, 'charts');
    expect(find.text(regional.title), findsOneWidget);
    expect(catalog.chartRequests, hasLength(1));
    expect(catalog.genres, _genres);
  });

  testWidgets('opening Charts joins a pending preload when tabs change',
      (tester) async {
    final chart = catalog.chartResponse = Completer<List<MusicTrack>>();
    await show(tester);
    expect(catalog.chartRequests, hasLength(1));
    await selectFilter(tester, 'charts');
    expect(
        find.byKey(const ValueKey('music-home-chart-loading')), findsOneWidget);
    await selectFilter(tester, 'forYou');
    expect(find.bySemanticsLabel('Finding music…'), findsNothing);
    await selectFilter(tester, 'charts');
    expect(catalog.chartRequests, hasLength(1));
    expect(catalog.chartGuards.single!(), isTrue);

    chart.complete([_discovered]);
    await tester.pumpAndSettle();
    expect(find.text(_discovered.title), findsOneWidget);
    expect(
        find.byKey(const ValueKey('music-home-chart-loading')), findsNothing);
    expect(catalog.chartRequests, hasLength(1));
  });

  testWidgets('opening Genres does not wait for the Charts preload',
      (tester) async {
    catalog.holdGenres = true;
    final chart = catalog.chartResponse = Completer<List<MusicTrack>>();
    await show(tester);
    expect(catalog.chartRequests, hasLength(1));
    expect(chart.isCompleted, isFalse);

    await selectFilter(tester, 'genres');
    expect(catalog.genres, ['pop']);
    expect(catalog.genreGuards.single!(), isTrue);
    catalog.genreResponses.single.complete(_genreTracks('pop'));
    await tester.pumpAndSettle();
    expect(find.text('Pop'), findsOneWidget);

    await selectFilter(tester, 'charts');
    expect(catalog.chartRequests, hasLength(1));
    expect(catalog.chartGuards.single!(), isTrue);
    chart.complete([_discovered]);
    await tester.pumpAndSettle();
    await selectFilter(tester, 'genres');
    expect(find.text('Pop'), findsOneWidget);
    expect(catalog.genres.where((genre) => genre == 'pop'), hasLength(1));
  });

  testWidgets('opening Charts early also warms Genres', (tester) async {
    catalog.holdDiscovery = catalog.holdGenres = true;
    final chart = catalog.chartResponse = Completer<List<MusicTrack>>();
    await show(tester, settle: false);

    await selectFilter(tester, 'charts');
    expect(catalog.chartRequests, hasLength(1));
    expect(catalog.genres, isEmpty);
    chart.complete([_discovered]);
    await tester.pumpAndSettle();

    expect(catalog.genres, ['pop']);
    expect(find.bySemanticsLabel('Finding music…'), findsNothing);
    await selectFilter(tester, 'genres');
    expect(catalog.genres, ['pop']);
    catalog.genreResponses.single.complete(_genreTracks('pop'));
    await tester.pumpAndSettle();
    expect(find.byKey(const ValueKey('music-explore-0')), findsOneWidget);
  });

  testWidgets('a pending chart preload cannot publish into another profile',
      (tester) async {
    final oldChart = catalog.chartResponse = Completer<List<MusicTrack>>();
    await show(tester);
    final oldRequestIsCurrent = catalog.chartGuards.single!;
    expect(oldRequestIsCurrent(), isTrue);

    final newChart = catalog.chartResponse = Completer<List<MusicTrack>>();
    await switchDiscoveryProfile(tester);
    expect(oldRequestIsCurrent(), isFalse);

    oldChart.complete([_discovered]);
    await tester.pumpAndSettle();
    await selectFilter(tester, 'charts');
    expect(catalog.chartRequests, hasLength(2));
    expect(find.text(_discovered.title), findsNothing);

    const current =
        MusicTrack(videoId: 'newchart001', title: 'Chart in the new profile');
    newChart.complete([current]);
    await tester.pumpAndSettle();
    expect(find.text(current.title), findsOneWidget);
    expect(find.text(_discovered.title), findsNothing);
  });

  testWidgets('initial placeholders stay static while reduced motion is set', (
    tester,
  ) async {
    catalog.holdDiscovery = true;
    tester.platformDispatcher.accessibilityFeaturesTestValue =
        const FakeAccessibilityFeatures(disableAnimations: true);
    addTearDown(tester.platformDispatcher.clearAccessibilityFeaturesTestValue);
    await show(tester);
    final placeholder = find.byKey(const ValueKey('music-discovery-loading'));
    expect(placeholder, findsOneWidget);
    expect(
      find.descendant(
          of: placeholder,
          matching: find.byType(TweenAnimationBuilder<double>)),
      findsNothing,
    );
    expect(tester.binding.hasScheduledFrame, isFalse);

    catalog.discoveries.single.complete([]);
    await tester.pumpAndSettle();
    expect(placeholder, findsNothing);
    expect(find.byKey(const ValueKey('music-discovery-empty')), findsOneWidget);
  });

  testWidgets('visible Home discovers songs once and opens verified results',
      (tester) async {
    await tester.runAsync(installCommunityMusicFilters);
    catalog.holdDiscovery = true;
    await show(tester, settle: false);
    expect(catalog.discoveryCalls, 1);
    expect(
        find.byKey(const ValueKey('music-discovery-loading')), findsOneWidget);
    catalog.discoveries.single.complete([
      const MusicTrack(videoId: 'priorSong01', title: 'First result'),
      const MusicTrack(
          videoId: 'hiddenSong1',
          title: 'Hidden song',
          uploaderChannelId: musicListedUploader),
      _discovered,
      const MusicTrack(videoId: 'laterSong01', title: 'Last result')
    ]);
    await tester.pumpAndSettle();
    await show(tester);
    expect(catalog.discoveryCalls, 1);
    final card = find.byKey(const ValueKey('music-discovery-discover001'));
    await tester.ensureVisible(card);
    await tester.pumpAndSettle();
    await tester.tap(card);
    expectSongQueue([_discovered.videoId], 0);
    final toggle = find.textContaining('Show hidden results');
    await tester.ensureVisible(toggle);
    await tester.tap(toggle);
    await tester.pumpAndSettle();
    await tester.ensureVisible(card);
    await tester.tap(
        find.descendant(of: card, matching: find.byTooltip('Music actions')));
    await tester.pumpAndSettle();
    router.pushed = null;
    expect(find.text('Start related radio'), findsOneWidget);
    await tester.tap(find.byKey(const ValueKey('music-song-play')));
    await tester.pumpAndSettle();
    expectSongQueue([_discovered.videoId], 0);
    expect(catalog.discoveryCalls, 1);
    expect(catalog.trendingCalls, 0);
  });

  testWidgets(
      'holding a Discovery song opens actions before explicit selection',
      (tester) async {
    const firstSong = MusicTrack(videoId: 'priorSong01', title: 'First result');
    const lastSong = MusicTrack(videoId: 'laterSong01', title: 'Last result');
    catalog.holdDiscovery = true;
    await show(tester, settle: false);
    catalog.discoveries.single.complete([firstSong, _discovered, lastSong]);
    await tester.pumpAndSettle();
    Finder card(MusicTrack song) =>
        find.byKey(ValueKey('music-discovery-${song.videoId}'));
    final first = card(firstSong);
    final last = card(lastSong);
    await tester.ensureVisible(last);
    final mouse = await tester.startGesture(tester.getCenter(last),
        kind: PointerDeviceKind.mouse);
    await tester.pump(kLongPressTimeout + const Duration(milliseconds: 10));
    await mouse.up();
    await tester.pumpAndSettle();
    expect(find.byType(MusicSongSelectionBar), findsNothing);
    expect(find.text('Start related radio'), findsOneWidget);
    expect(router.pushed, isNull);
    await tester.tap(find.text('Select song'));
    await tester.pumpAndSettle();
    expect(find.text('1 selected'), findsOneWidget);
    await tester.ensureVisible(first);
    await tester.tap(first);
    await tester.pumpAndSettle();
    final bar = find.byType(MusicSongSelectionBar);
    expect(find.text('2 selected'), findsOneWidget);
    expect(
        tester
            .widget<MusicSongSelectionBar>(bar)
            .selected
            .map((v) => v.videoId),
        [firstSong.videoId, lastSong.videoId]);
    expect(router.pushed, isNull);

    await tester.tap(first);
    await tester.pumpAndSettle();
    expect(find.text('1 selected'), findsOneWidget);
    await tester.ensureVisible(find.byTooltip('Select all'));
    await tester.tap(find.byTooltip('Select all'));
    await tester.pumpAndSettle();
    expect(find.text('3 selected'), findsOneWidget);

    await tester.binding.handlePopRoute();
    await tester.pumpAndSettle();
    expect(bar, findsNothing);
    await tester.ensureVisible(first);
    await tester.tap(
        find.descendant(of: first, matching: find.byTooltip('Music actions')));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Select song'));
    await tester.pumpAndSettle();
    expect(find.text('1 selected'), findsOneWidget);
    final closeSelection =
        find.descendant(of: bar, matching: find.byTooltip('Close'));
    await tester.ensureVisible(closeSelection);
    await tester.tap(closeSelection);
    await tester.pumpAndSettle();
    expect(bar, findsNothing);
    await tester.ensureVisible(first);
    await tester.tap(first);
    expectSongQueue([firstSong.videoId], 0);
  });

  testWidgets('Discovery snooze removes the recording and can be ended in Home',
      (tester) async {
    catalog.holdDiscovery = true;
    await show(tester, settle: false);
    catalog.discoveries.single.complete([_discovered]);
    await tester.pumpAndSettle();
    final card = find.byKey(const ValueKey('music-discovery-discover001'));
    await tester.ensureVisible(card);
    await tester.pumpAndSettle();
    await tester.tap(
        find.descendant(of: card, matching: find.byTooltip('Music actions')));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Snooze in Discovery'));
    await tester.pumpAndSettle();

    final visibility = MusicVisibility.forProfile(db, db.profileId);
    Future<void> change(Finder target) async {
      await tester.runAsync(() async {
        final saved = Completer<void>();
        void changed() {
          if (!saved.isCompleted) saved.complete();
        }

        visibility.addListener(changed);
        try {
          await tester.tap(target);
          await tester.pumpAndSettle();
          await saved.future.timeout(const Duration(seconds: 5));
        } finally {
          visibility.removeListener(changed);
        }
      });
      await tester.pumpAndSettle();
    }

    await change(find.text('7 days'));
    expect(card, findsNothing);
    final manager = find.text('Snoozed songs');
    await tester.ensureVisible(manager);
    await tester.tap(manager);
    await tester.pumpAndSettle();
    expect(find.textContaining('Until '), findsWidgets);
    await change(find.byTooltip('End snooze'));
    expect(visibility.activeSnoozes, isEmpty);
    await tester.tap(find.text('Close'));
    await tester.pumpAndSettle();
    expect(card, findsOneWidget);
    expect(catalog.discoveryCalls, 1);
  });

  testWidgets('offline discovery saves visible picks and plays readable files',
      (tester) async {
    final downloads = _Downloads();
    addTearDown(downloads.close);
    await tester.runAsync(installCommunityMusicFilters);
    catalog.holdDiscovery = true;
    await show(tester, downloads: downloads, settle: false);
    const unreadable = MusicTrack(videoId: 'unreadable1', title: 'Unreadable');
    const pending = MusicTrack(videoId: 'queuedSong1', title: 'Will download');
    const another = MusicTrack(videoId: 'anotherSong', title: 'Also available');
    catalog.discoveries.single.complete([
      _discovered,
      const MusicTrack(
          videoId: 'hiddenSong1',
          title: 'Hidden song',
          uploaderChannelId: musicListedUploader),
      unreadable,
      pending,
      another,
    ]);
    await tester.pumpAndSettle();
    expect(downloads.requests, isEmpty);

    final profileId = app.state.profileId;
    final automatic =
        find.byKey(const ValueKey('music-discovery-auto-refresh'));
    expect(find.text('Storage limit: 128 MiB'), findsOneWidget);
    expect(find.text('Last successful refresh: never'), findsOneWidget);
    await tester.ensureVisible(automatic);
    await tester.tap(automatic);
    await tester.pumpAndSettle();
    expect(downloads.automatic, {profileId});
    final keep = find.byKey(const ValueKey('music-discovery-keep-offline'));
    await tester.ensureVisible(keep);
    await tester.tap(keep);
    await tester.pumpAndSettle();
    expect(downloads.requests.single.profileId, profileId);
    expect(downloads.requests.single.ids, [
      _discovered.videoId,
      unreadable.videoId,
      pending.videoId,
      another.videoId
    ]);

    DownloadedVideo row(MusicTrack track, {bool complete = true}) =>
        DownloadedVideo(
            videoId: track.videoId,
            title: track.title,
            profileId: profileId,
            musicMetadata: track.musicMetadata,
            lengthSeconds: 63,
            quality: highestAudioDownloadQuality,
            audioOnly: true,
            downloadComplete: complete);
    final available = row(_discovered);
    final verified = DownloadedVideo.fromJson(available.toJson());
    final otherFile = row(another);
    final proof = 'a' * 64;
    downloads.readable = [
      (
        download: verified,
        uri: 'file:///offline-song',
        identity: proof,
        byteLength: 42,
        dateAdded: null,
        dateModified: null,
      ),
      (
        download: otherFile,
        uri: 'file:///offline-second',
        identity: 'b' * 64,
        byteLength: 84,
        dateAdded: null,
        dateModified: null,
      ),
    ];
    downloads.report(
        [available, row(unreadable), row(pending, complete: false), otherFile],
        waitingForWifi: true);
    await tester.pumpAndSettle();
    expect(find.text('2 of 4 songs available offline'), findsOneWidget);
    expect(find.text('Waiting for Wi-Fi'), findsOneWidget);

    // The profile can listen and opt out even when the catalog is unavailable.
    await app.change(tester, app.state.copyWith(server: null));
    await tester.pumpAndSettle();
    expect(keep, findsNothing);
    final secondRow =
        find.byKey(ValueKey('music-discovery-offline-${another.videoId}'));
    await tester.ensureVisible(secondRow);
    await tester.tap(secondRow);
    await tester.pumpAndSettle();
    expect(player.offlinePlays.single.single.download, otherFile);
    final play = find.byKey(const ValueKey('music-discovery-play-offline'));
    await tester.ensureVisible(play);
    await tester.tap(play);
    await tester.pumpAndSettle();
    expect(player.offlinePlays.last.map((entry) => entry.download),
        [verified, otherFile]);
    final entry = player.offlinePlays.last.first;
    expect(entry.download, verified);
    expect(entry.downloadFileProof, proof);

    final stop = find.byKey(const ValueKey('music-discovery-stop-offline'));
    await tester.ensureVisible(stop);
    await tester.tap(stop);
    await tester.pumpAndSettle();
    expect(downloads.requests.last.profileId, profileId);
    expect(downloads.requests.last.ids, isEmpty);
    expect(downloads.automatic, isEmpty);
    expect(play, findsNothing);
    expect(stop, findsNothing);
  });

  testWidgets('offline discovery actions expire when the profile changes',
      (tester) async {
    final downloads = _Downloads();
    addTearDown(downloads.close);
    catalog.holdDiscovery = true;
    final first = app.state.profileId;
    downloads.selections[first] = [_discovered.videoId];
    await show(tester, downloads: downloads, settle: false);
    catalog.discoveries.single.complete([]);
    await tester.pumpAndSettle();
    final stop = find.byKey(const ValueKey('music-discovery-stop-offline'));
    final stale = tester.widget<TextButton>(stop).onPressed!;

    await switchDiscoveryProfile(tester);
    stale();
    await tester.pump();
    await tester.pump();
    expect(downloads.requests, isEmpty);
    expect(downloads.selections[first], [_discovered.videoId]);
    expect(stop, findsNothing);
    catalog.discoveries.last.complete([]);
    await tester.pumpAndSettle();
  });

  void rankDiscovery({bool Function()? available}) {
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(const MethodChannel('videre/recommendations'),
            (call) async {
      if (available?.call() == false) throw MissingPluginException();
      final args = call.arguments as Map;
      return {
        'ranked': [
          for (final item in args['candidates'] as List)
            {'id': (item as Map)['id'], 'score': 1.0, 'reason': 'Local choice'},
        ],
        'state': <String, Object?>{},
        'summary': <String, Object?>{},
      };
    });
  }

  testWidgets('ranked discovery can queue a displayed song while refreshing',
      (tester) async {
    rankDiscovery();
    catalog.holdDiscovery = true;
    await show(tester, settle: false);
    catalog.discoveries.single.complete([_discovered]);
    await tester.pumpAndSettle();
    final refresh = find.byKey(const ValueKey('music-discovery-refresh'));
    await tester.ensureVisible(refresh);
    await tester.tap(refresh);
    await tester.pump();
    expect(catalog.discoveryCalls, 2);
    expect(find.byKey(const ValueKey('music-discovery-loading')), findsNothing);
    final card = find.byKey(const ValueKey('music-discovery-discover001'));
    final actions =
        find.descendant(of: card, matching: find.byTooltip('Music actions'));
    await tester.ensureVisible(actions);
    await tester.pump();
    await tester.tap(actions);
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const ValueKey('music-song-add-to-queue')));
    await tester.pumpAndSettle();
    expect(player.plays.map((play) => play.ids), [
      [_discovered.videoId]
    ]);
    catalog.discoveries.last.complete([]);
    await tester.pumpAndSettle();
    expect(card, findsOneWidget);
  });

  testWidgets('discovery undo restores the same slot without native ranking',
      (tester) async {
    var nativeAvailable = true;
    rankDiscovery(available: () => nativeAvailable);
    catalog.holdDiscovery = true;
    await show(tester, settle: false);
    const before = MusicTrack(videoId: 'discover002', title: 'First song');
    const after = MusicTrack(videoId: 'discover003', title: 'Last song');
    catalog.discoveries.single.complete([before, _discovered, after]);
    await tester.pumpAndSettle();
    final card = find.byKey(const ValueKey('music-discovery-discover001'));
    final first = find.byKey(const ValueKey('music-discovery-discover002'));
    final last = find.byKey(const ValueKey('music-discovery-discover003'));
    await tester.ensureVisible(card);
    await tester.pumpAndSettle();
    final oldLocation = tester.getTopLeft(card);
    await tester.tap(
        find.descendant(of: card, matching: find.byTooltip('Music actions')));
    await tester.pumpAndSettle();
    expect(
        find.byKey(const ValueKey('music-song-add-to-queue')), findsOneWidget);
    nativeAvailable = false;
    await tapAndWaitForEligibility(
        tester, find.text('Not interested'), _discovered, false);
    expect(card, findsNothing);
    expect(
        RecommendationService.forProfile(db, db.profileId)
            .eligibleMusic([_discovered]),
        isEmpty);
    final undo = find.widgetWithText(SnackBarAction, 'Undo');
    expect(undo, findsOneWidget);
    await tapAndWaitForEligibility(tester, undo, _discovered, true);
    expect(tester.getTopLeft(card), oldLocation);
    expect(tester.getTopLeft(first).dx, lessThan(tester.getTopLeft(card).dx));
    expect(tester.getTopLeft(last).dx, greaterThan(tester.getTopLeft(card).dx));
    expect(catalog.discoveryCalls, 1);
    expect(catalog.searchCalls, 0);
  });

  testWidgets('external exclusions update retained discovery and stale cards',
      (tester) async {
    catalog.holdDiscovery = true;
    await show(tester, settle: false);
    catalog.discoveries.single.complete([_discovered]);
    await tester.pumpAndSettle();
    final card = find.byKey(const ValueKey('music-discovery-discover001'));
    final stale = tester.widget<MusicCatalogCard>(card);
    await tester.runAsync(() =>
        RecommendationService.forProfile(db, db.profileId).feedback(
            _discovered.toVideo(),
            RecommendationDomain.music,
            RecommendationFeedback.notInterested));
    stale.onOpen();
    expect(router.pushed, isNull);
    await tester.pumpAndSettle();
    expect(card, findsNothing);
    expect(find.byKey(const ValueKey('music-home-discover')), findsOneWidget);
    expect(catalog.discoveryCalls, 1);
  });

  Future<void> finishDiscovery(
      WidgetTester tester, List<MusicTrack> songs) async {
    catalog.discoveries.last.complete(songs);
    await tester.pump();
    await tester.pump();
  }

  const cachedDiscovery = MusicTrack(
      videoId: 'discover101',
      title: 'Cached recording',
      artists: ['Artist'],
      isListed: true);
  const updatedDiscovery = MusicTrack(
      videoId: 'discover102',
      title: 'Updated recording',
      artists: ['Artist'],
      isListed: true);

  void rankWithCooldown() {
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(
            const MethodChannel('videre/recommendations'),
            (call) async => {
                  'summary': {
                    'hiddenArtists': ['name:cooldown']
                  },
                  'ranked': [
                    for (final song
                        in (call.arguments as Map)['candidates'] as List)
                      {
                        'id': (song as Map)['id'],
                        'score': 1,
                        'reason': 'Chosen'
                      }
                  ],
                });
  }

  testWidgets('refresh never promotes a new recording on artist cooldown',
      (tester) async {
    await tester.runAsync(() => db.saveSetting(
        SettingsValue(musicStarterArtistsSettingName, '["Cooldown"]')));
    rankWithCooldown();
    final previous = [
      for (var i = 0; i < 6; i++)
        MusicTrack(
            videoId: 'discover00$i',
            title: 'Visible song $i',
            artists: ['Singer $i'],
            isListed: true),
    ];
    const fresh = MusicTrack(
        videoId: 'discover009',
        title: 'New recording',
        artists: ['Cooldown'],
        isListed: true);
    catalog.holdDiscovery = true;
    await show(tester, settle: false);
    await finishDiscovery(tester, previous);
    await tester.pumpAndSettle();
    final refresh = find.byKey(const ValueKey('music-discovery-refresh'));
    await tester.ensureVisible(refresh);
    await tester.tap(refresh);
    await tester.pump();
    await finishDiscovery(tester, [...previous, fresh]);
    await tester.pumpAndSettle();
    expect(find.text(fresh.title), findsNothing);
    expect(tester.getTopLeft(find.text(previous.first.title)).dx,
        lessThan(tester.getTopLeft(find.text(previous[1].title)).dx));
  });

  testWidgets('changing variety reranks fresh Discover without a new lookup',
      (tester) async {
    await tester.runAsync(() => db.saveSetting(
        SettingsValue(musicStarterArtistsSettingName, '["Artist"]')));
    const newArtist = MusicTrack(
        videoId: 'discover103',
        title: 'Different artist',
        artists: ['Another singer'],
        isListed: true);
    var rerank = false;
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(const MethodChannel('videre/recommendations'),
            (call) async {
      final args = call.arguments as Map;
      final candidates = args['candidates'] as List;
      return {
        'summary': <String, Object?>{},
        'ranked': [
          for (final song in rerank ? candidates.reversed : candidates)
            {'id': (song as Map)['id'], 'score': 1, 'reason': 'Chosen'}
        ],
      };
    });
    catalog.holdDiscovery = true;
    await show(tester, settle: false);
    await finishDiscovery(tester, [cachedDiscovery, newArtist]);
    await tester.pumpAndSettle();
    final first = find.text(cachedDiscovery.title);
    final second = find.text(newArtist.title);
    expect(tester.getTopLeft(first).dx, lessThan(tester.getTopLeft(second).dx));
    rerank = true;
    final engine = RecommendationService.forProfile(db, db.profileId);
    await tester.runAsync(() =>
        engine.setMusicDiscoveryVariety(MusicDiscoveryVariety.newArtists));
    await tester.pumpAndSettle();
    expect(tester.getTopLeft(second).dx, lessThan(tester.getTopLeft(first).dx));
    expect(catalog.discoveryCalls, 1);
  });

  testWidgets('fresh Discover keeps its order across remount and proof expiry',
      (tester) async {
    var now = DateTime.utc(2026, 12, 14);
    final checked = <String>[];
    usePlayableMusicFixtures(db,
        clock: () => now,
        verify: (song) async {
          checked.add(song.videoId);
          return true;
        });
    catalog.holdDiscovery = true;
    await show(tester, settle: false);
    await finishDiscovery(tester, [cachedDiscovery, updatedDiscovery]);
    await tester.pumpAndSettle();
    await tester.pumpWidget(const SizedBox.shrink());
    await show(tester);
    expect(catalog.discoveryCalls, 1);
    expect(checked, [cachedDiscovery.videoId, updatedDiscovery.videoId]);
    const elapsed = Duration(minutes: 9);
    now = now.add(elapsed);
    await tester.pump(elapsed);
    await tester.pumpAndSettle();
    expect(checked.where((id) => id == cachedDiscovery.videoId), hasLength(2));
    expect(catalog.discoveryCalls, 1);
    expect(tester.getTopLeft(find.text(cachedDiscovery.title)).dx,
        lessThan(tester.getTopLeft(find.text(updatedDiscovery.title)).dx));
    final refresh = find.byKey(const ValueKey('music-discovery-refresh'));
    await tester.ensureVisible(refresh);
    await tester.tap(refresh);
    await tester.pump();
    expect(catalog.discoveryCalls, 2);
    const next = MusicTrack(videoId: 'discover104', title: 'New recording');
    await finishDiscovery(tester, [updatedDiscovery, next]);
    await tester.pumpAndSettle();
    expect(find.text(cachedDiscovery.title), findsNothing);
    expect(find.text(updatedDiscovery.title), findsNothing);
    expect(find.text(next.title), findsOneWidget);
  });

  Future<MusicDiscoverCache> ageDiscovery(
      WidgetTester tester, List<MusicTrack> songs,
      {Duration age = recommendationRefreshAge,
      String? interest,
      int? nextPage}) async {
    final cache = MusicDiscoverCache.forProfile(
        db.forProfile(db.profileId), db.profileId,
        source: app.state.server!,
        country: 'US',
        filters: MusicDiscoverCache.filterFingerprint(db),
        proxy: NetworkProxy.instance.config);
    await tester.runAsync(() => cache.writeSongs(null, songs,
        interest: interest,
        nextPage: nextPage,
        updatedAt: DateTime.now().subtract(age),
        isCurrent: () => true));
    return cache;
  }

  List<MusicTrack> gridSongs(int start, int count) => [
        for (var i = start; i < start + count; i++)
          MusicTrack(
              videoId: 'grid${i.toString().padLeft(7, '0')}',
              title: 'Grid song $i',
              artists: ['Artist $i'],
              isListed: true),
      ];

  for (final (scenario, incoming) in [
    ('cache restore', null),
    ('passive rotation', gridSongs(0, 3)),
    ('empty passive refresh', const <MusicTrack>[]),
  ]) {
    testWidgets('Discover drops artist cooldowns on $scenario', (tester) async {
      rankWithCooldown();
      const cooled = MusicTrack(
          videoId: 'discover009',
          title: 'Cooled recording',
          artists: ['Cooldown'],
          isListed: true);
      await ageDiscovery(tester, [cooled, cachedDiscovery, updatedDiscovery],
          age: incoming == null ? Duration.zero : recommendationRefreshAge);
      catalog.holdDiscovery = true;
      await show(tester);
      if (incoming != null) {
        await finishDiscovery(tester, incoming);
        await tester.pumpAndSettle();
        if (incoming.isNotEmpty) {
          expect(find.text(incoming.first.title), findsOneWidget);
        }
      }
      expect(catalog.discoveryCalls, incoming == null ? 0 : 1);
      expect(find.text(cooled.title), findsNothing);
      expect(tester.getTopLeft(find.text(cachedDiscovery.title)).dx,
          lessThan(tester.getTopLeft(find.text(updatedDiscovery.title)).dx));
    });
  }

  for (final stale in [false, true]) {
    testWidgets(
        'cached Discover checks wait only for a replacement (stale: $stale)',
        (tester) async {
      final checked = <String>[];
      usePlayableMusicFixtures(db, verify: (song) async {
        checked.add(song.videoId);
        return true;
      });
      await ageDiscovery(tester, [cachedDiscovery],
          age: stale ? recommendationRefreshAge : Duration.zero);
      catalog.holdDiscovery = true;
      await show(tester);
      expect(catalog.discoveryCalls, stale ? 1 : 0);
      expect(find.text(cachedDiscovery.title), findsOneWidget);
      if (stale) {
        expect(checked, isEmpty);
        await finishDiscovery(tester, []);
        await tester.pumpAndSettle();
      }
      expect(checked, [cachedDiscovery.videoId]);
    });
  }

  testWidgets('Discover gives queued openings a fresh check after a long wait',
      (tester) async {
    final tracks = gridSongs(0, 4);
    final stalled = Completer<bool>();
    final checked = <String>[];
    usePlayableMusicFixtures(db, verify: (song) async {
      checked.add(song.videoId);
      if (tracks.take(2).any((t) => t.videoId == song.videoId)) {
        return stalled.future;
      }
      return true;
    });
    catalog.holdDiscovery = true;
    await show(tester, settle: false);
    final publish = catalog.discoveryPartials.single!;
    for (var i = 1; i <= 4; i++) {
      publish(tracks.take(i).toList());
      await tester.pump();
    }
    await tester.pumpAndSettle();
    expect(checked, tracks.take(2).map((song) => song.videoId));
    // The filter measures elapsed time with a real Stopwatch. Hold both
    // workers past its deadline while keeping the fake network gates closed.
    await tester.runAsync(
        () => Future<void>.delayed(const Duration(milliseconds: 5200)));
    stalled.complete(true);
    await tester.pumpAndSettle();
    expect(checked, tracks.map((song) => song.videoId));
    expect(find.text(tracks.last.title), findsOneWidget);
    await finishDiscovery(tester, tracks);
    await tester.pump(const Duration(milliseconds: 100));
    await tester.pumpAndSettle();
  });

  testWidgets(
      'Discover publishes the ninth verified song before a later check finishes',
      (tester) async {
    final tracks = gridSongs(0, 10);
    final last = Completer<bool>();
    final checked = <String>[];
    usePlayableMusicFixtures(db, verify: (song) async {
      checked.add(song.videoId);
      return song.videoId == tracks.last.videoId ? await last.future : true;
    });
    catalog.holdDiscovery = true;
    await show(tester, settle: false);
    catalog.discoveryPartials.single!(tracks.take(8).toList());
    await tester.pumpAndSettle();
    expect(find.text(tracks[7].title), findsOneWidget);
    catalog.discoveries.single.complete(tracks);
    await tester.pumpAndSettle();
    expect(checked, contains(tracks.last.videoId));
    expect(find.text(tracks[8].title), findsOneWidget);
    expect(last.isCompleted, isFalse);
    last.complete(true);
    await tester.pumpAndSettle();
    expect(find.text(tracks[8].title), findsOneWidget);
  });

  testWidgets('Discover takes the player started by Music navigation',
      (tester) async {
    final settings = TestSettingsCubit(SettingsState.init(), app);
    addTearDown(settings.close);
    final network = MusicPrefetchNetworkPolicy.instance;
    network.update((online: true, wifi: true), wifiOnly: true);
    addTearDown(network.suspend);
    final binding = tester.binding;
    final previous = binding.lifecycleState;
    binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
    addTearDown(() => binding
        .handleAppLifecycleStateChanged(previous ?? AppLifecycleState.resumed));
    await show(tester,
        settings: settings,
        settle: false,
        screen: MusicHomeWarmHost(
            enabled: true,
            foreground: true,
            child: Builder(builder: (context) {
              MusicHomeWarmHost.prepareForNavigation(context);
              expect(player.discoveryPlayers, 1);
              return MusicHomePage(onSearch: () {}, onLibrary: () {});
            })));
    await tester.pump(const Duration(seconds: 2));
    expect(player.discoveryPlayers, 1);
    expect(player.releasedPlayers, 0);
    await tester.pumpWidget(const SizedBox.shrink());
    expect(player.releasedPlayers, 1);
  });

  testWidgets('Discover offers one empty player per visible visit',
      (tester) async {
    catalog.holdDiscovery = true;
    await show(tester, settle: false);
    expect(player.discoveryPlayers, 1);
    catalog.discoveryPartials.single!(gridSongs(0, 9));
    await tester.pumpAndSettle();
    expect(player.discoveryPlayers, 1);
    expect(player.releasedPlayers, 0);
    await tester.pumpWidget(const SizedBox.shrink());
    expect(player.releasedPlayers, 1);
  });

  testWidgets(
      'Discover yields checks without rebuilding the grid on playback startup',
      (tester) async {
    final tracks = gridSongs(0, 9);
    final aborted = Completer<bool?>();
    var attempts = 0;
    MusicRecommendationPlayability.installForTesting(db,
        preflight: (candidate, _, current) async {
      if (candidate.videoId != tracks.last.videoId || ++attempts > 1) {
        return true;
      }
      final detach = HttpRequestCancellation.current!
          .onCancel(() => aborted.complete(null));
      try {
        return await aborted.future;
      } finally {
        detach();
      }
    });
    catalog.holdDiscovery = true;
    await show(tester, settle: false);
    catalog.discoveryPartials.single!(tracks);
    await tester.pumpAndSettle();
    expect(attempts, 1);
    final selection = find.byKey(const ValueKey('music-discovery-selection'));
    final before = tester.widget(selection);

    final owner = Object();
    final startup = Object();
    MusicStartupPriority.begin(owner, startup);
    addTearDown(() => MusicStartupPriority.end(owner, startup));
    expect(aborted.isCompleted, isTrue);
    await tester.pumpAndSettle();
    expect(tester.widget(selection), same(before));

    // A concurrent catalog update must not use the freed probe slots to
    // start optional shelves while the selected song is opening.
    await finishDiscovery(tester, tracks);
    await tester.pumpAndSettle();
    expect(attempts, 1);
    expect(catalog.chartRequests, isEmpty);
    expect(catalog.genres, isEmpty);
    MusicStartupPriority.end(owner, startup);
    await tester.pumpAndSettle();
    expect(attempts, 2);
    expect(catalog.chartRequests, hasLength(1));
    expect(catalog.genres, _genres);
  });

  testWidgets(
      'Discover defers background shelves until nine songs are playable',
      (tester) async {
    final tracks = gridSongs(0, 9);
    final ninth = Completer<bool>();
    usePlayableMusicFixtures(db,
        verify: (song) async =>
            song.videoId == tracks.last.videoId ? await ninth.future : true);
    await tester.runAsync(() => library.save(const MusicLibraryEntry(
        kind: MusicLibraryKind.artist,
        id: 'UC1234567890123456789012',
        title: 'Saved artist')));
    catalog.holdDiscovery = true;
    await show(tester, settle: false);
    catalog.discoveryPartials.single!(tracks);
    await tester.pumpAndSettle();
    expect(find.text(tracks.first.title), findsOneWidget);
    expect(find.text(tracks.last.title), findsOneWidget);
    expect(catalog.chartRequests, isEmpty);
    expect(catalog.genres, isEmpty);
    expect(catalog.artistReleaseRequests, isEmpty);
    expect(catalog.discoveryArtists, [null]);
    ninth.complete(true);
    await tester.pumpAndSettle();
    expect(find.text(tracks.last.title), findsOneWidget);
    expect(catalog.chartRequests, hasLength(1));
    expect(catalog.genres, _genres);
    expect(catalog.artistReleaseRequests, hasLength(1));
    await finishDiscovery(tester, tracks);
    await tester.pumpAndSettle();
    expect(catalog.discoveryArtists, [null, 'Saved artist']);
    await finishDiscovery(tester, []);
  });

  testWidgets('Discover uses the current search when swiping mid-load',
      (tester) async {
    tester.view.devicePixelRatio = 1;
    tester.view.physicalSize = const Size(390, 1100);
    addTearDown(tester.view.resetDevicePixelRatio);
    addTearDown(tester.view.resetPhysicalSize);
    catalog.holdDiscovery = true;
    final later = Completer<List<MusicTrack>>();
    final incoming = gridSongs(20, 1);
    catalog.more = (page, publish) async {
      publish(incoming);
      return later.future;
    };
    await show(tester, settle: false);
    final first = gridSongs(0, 10);
    catalog.discoveryPartials.single!(first);
    await tester.pumpAndSettle();
    final grid = find.byKey(const ValueKey('music-discovery-songs'));
    await tester.ensureVisible(grid);
    await tester.pumpAndSettle();
    expect(catalog.discoverySlots!(first), 8);
    await tester.drag(grid, const Offset(-300, 0));
    await tester.pumpAndSettle();
    expect(catalog.discoverySlots!(first), 17);
    await finishDiscovery(tester, gridSongs(0, 20));
    await tester.pumpAndSettle();
    expect(catalog.morePages, [2]);
    expect(catalog.moreSlots!(incoming), 6);
    await tester.drag(grid, const Offset(-300, 0));
    await tester.pumpAndSettle();
    expect(catalog.moreSlots!(incoming), 15);
    later.complete(gridSongs(20, 16));
    await tester.pumpAndSettle();
    expect(find.text('Grid song 26'), findsOneWidget);
    expect(catalog.morePages, [2]);
  });

  testWidgets(
      'Discover preserves partial positions through ranking and page failure',
      (tester) async {
    tester.view.devicePixelRatio = 1;
    tester.view.physicalSize = const Size(390, 1100);
    addTearDown(tester.view.resetDevicePixelRatio);
    addTearDown(tester.view.resetPhysicalSize);
    catalog.holdDiscovery = true;
    final later = Completer<List<MusicTrack>>();
    final first = gridSongs(0, 10);
    catalog.more = (page, publish) async {
      publish(gridSongs(10, 1));
      return later.future;
    };
    await show(tester, settle: false);
    final publish = catalog.discoveryPartials.single!;
    publish([first[1]]);
    await tester.pumpAndSettle();
    publish(first.take(8).toList());
    await tester.pumpAndSettle();
    publish(first);
    await tester.pumpAndSettle();
    final grid = find.byKey(const ValueKey('music-discovery-songs'));
    await tester.ensureVisible(grid);
    await tester.pumpAndSettle();
    expect(tester.getTopLeft(find.text('Grid song 1')).dx,
        lessThan(tester.getTopLeft(find.text('Grid song 0')).dx));
    await tester.drag(grid, const Offset(-300, 0));
    await tester.pumpAndSettle();
    expect(find.text('Grid song 9'), findsOneWidget);
    await finishDiscovery(tester, first.reversed.toList());
    await tester.pumpAndSettle();
    expect(find.text('Grid song 9'), findsOneWidget);
    expect(find.text('Grid song 10'), findsOneWidget);
    later.completeError(TimeoutException('offline'));
    await tester.pumpAndSettle();
    expect(find.byKey(const ValueKey('music-discovery-retry')), findsOneWidget);
    expect(find.text('Grid song 9'), findsOneWidget);
    expect(find.text('Grid song 10'), findsOneWidget);
    await tester.drag(grid, const Offset(300, 0));
    await tester.pumpAndSettle();
    for (var index = 0; index < 9; index++) {
      expect(find.text('Grid song $index'), findsOneWidget);
    }
  });

  testWidgets('Discover retries a stalled page once and keeps the grid',
      (tester) async {
    const delay = Duration(seconds: 8);
    catalog.holdDiscovery = true;
    catalog.more = (page, publish) async => throw MusicDiscoveryBackoff(delay);
    await show(tester, settle: false);
    await finishDiscovery(tester, gridSongs(0, 9));
    await tester.pumpAndSettle();
    expect(catalog.morePages, [2]);
    final retry = find.byKey(const ValueKey('music-discovery-retry'));
    expect(tester.widget<FilledButton>(retry).onPressed, isNull);
    await tester.pump(delay);
    await tester.pumpAndSettle();
    expect(catalog.morePages, [2, 2]);
    expect(find.text('Grid song 8'), findsOneWidget);
    await tester.pump(delay);
    await tester.pumpAndSettle();
    expect(catalog.morePages, [2, 2]);
    expect(tester.widget<FilledButton>(retry).onPressed, isNotNull);
  });

  testWidgets('Discover resumes after partial timeout on the next source page',
      (tester) async {
    const delay = Duration(seconds: 8);
    catalog.holdDiscovery = true;
    catalog.more = (page, publish) async => gridSongs(7, 11);
    await show(tester, settle: false);
    catalog.discoveryFailures.single!(MusicDiscoveryBackoff(delay));
    await finishDiscovery(tester, gridSongs(0, 7));
    await tester.pumpAndSettle();
    expect(catalog.morePages, isEmpty);
    expect(find.text('Grid song 6'), findsOneWidget);
    await tester.pump(delay);
    await tester.pumpAndSettle();
    expect(catalog.morePages, [2]);
    expect(find.text('Grid song 8'), findsOneWidget);
    expect(find.byKey(const ValueKey('music-discovery-retry')), findsNothing);
  });

  testWidgets(
      'Discover pages and restores all 45 while audio checks are pending',
      (tester) async {
    tester.view.devicePixelRatio = 1;
    tester.view.physicalSize = const Size(390, 1100);
    addTearDown(tester.view.resetDevicePixelRatio);
    addTearDown(tester.view.resetPhysicalSize);
    final release = Completer<bool>();
    final started = <String>[];
    usePlayableMusicFixtures(db, verify: (song) async {
      started.add(song.videoId);
      return release.future;
    });
    final cache = MusicDiscoverCache.forProfile(db, db.profileId,
        source: app.state.server!,
        country: 'US',
        filters: MusicDiscoverCache.filterFingerprint(db),
        proxy: NetworkProxy.instance.config);
    catalog.holdDiscovery = true;
    catalog.more = (page, publish) async {
      final incoming = gridSongs(page * 9, 9);
      publish(incoming);
      return incoming;
    };
    await show(tester, settle: false);
    await finishDiscovery(tester, gridSongs(0, 18));
    await tester.pumpAndSettle();
    final grid = find.byKey(const ValueKey('music-discovery-songs'));
    await tester.ensureVisible(grid);
    await tester.pumpAndSettle();
    try {
      expect(started, hasLength(2));
      expect(catalog.morePages, isEmpty);
      for (var page = 0; page < 5; page++) {
        if (page != 0) {
          await tester.drag(grid, const Offset(-300, 0));
          await tester.pumpAndSettle();
        }
        for (var index = 0; index < 9; index++) {
          expect(find.text('Grid song ${page * 9 + index}'), findsOneWidget);
        }
        expect(catalog.morePages.length, page.clamp(0, 3));
      }
      expect(release.isCompleted, isFalse);
      expect(started, hasLength(2));
      await waitForMusicState(
          tester, () => cache.readOwnSongs(null)?.length == 45);
      expect(cache.readOwnSongs(null)!.map((row) => row.videoId),
          gridSongs(0, 45).map((row) => row.videoId));
      await tester.pumpWidget(const SizedBox.shrink());
      await show(tester);
      expect(find.text('Grid song 0'), findsOneWidget);
      expect(find.text('Grid song 8'), findsOneWidget);
      expect(catalog.discoveryCalls, 1);
      expect(catalog.morePages, [2, 3, 4]);
      expect(release.isCompleted, isFalse);
    } finally {
      release.complete(true);
      await tester.pumpAndSettle();
    }
  });

  testWidgets('Discover keeps pending checks when swiping back to page one',
      (tester) async {
    tester.view.devicePixelRatio = 1;
    tester.view.physicalSize = const Size(390, 1100);
    addTearDown(tester.view.resetDevicePixelRatio);
    addTearDown(tester.view.resetPhysicalSize);
    final release = Completer<bool>();
    final started = <String>[];
    usePlayableMusicFixtures(db, verify: (song) async {
      started.add(song.videoId);
      return release.future;
    });
    catalog.holdDiscovery = true;
    catalog.more = (page, publish) async => gridSongs(page * 9, 9);
    await show(tester, settle: false);
    await finishDiscovery(tester, gridSongs(0, 18));
    await tester.pumpAndSettle();
    final grid = find.byKey(const ValueKey('music-discovery-songs'));
    await tester.ensureVisible(grid);
    await tester.pumpAndSettle();
    try {
      for (final distance in [-300.0, -300.0, 300.0, 300.0]) {
        await tester.drag(grid, Offset(distance, 0));
        await tester.pumpAndSettle();
      }
      expect(find.text('Grid song 0'), findsOneWidget);
      expect(started, hasLength(2));
      expect(catalog.morePages, [2, 3]);
    } finally {
      release.complete(true);
      await tester.pumpAndSettle();
    }
    // Visible songs regain priority. The third page and its lookahead
    // still get checked once, with no additional catalog search.
    expect(started, gridSongs(0, 36).map((song) => song.videoId));
    expect(catalog.morePages, [2, 3]);
  });

  testWidgets('Discover replaces a rejected pending card in its own slot',
      (tester) async {
    final first = gridSongs(0, 18);
    final opening = Completer<bool>();
    usePlayableMusicFixtures(db, verify: (song) async {
      if (song.videoId == first[1].videoId) return opening.future;
      return true;
    });
    catalog.holdDiscovery = true;
    catalog.more = (page, publish) async => gridSongs(18, 1);
    await show(tester, settle: false);
    await finishDiscovery(tester, first);
    await tester.pumpAndSettle();
    final slot = tester.getTopLeft(find.text('Grid song 1'));
    final neighbor = tester.getTopLeft(find.text('Grid song 2'));
    expect(catalog.morePages, isEmpty);
    opening.complete(false);
    await tester.pumpAndSettle();
    expect(find.text('Grid song 1'), findsNothing);
    expect(tester.getTopLeft(find.text('Grid song 9')), slot);
    expect(tester.getTopLeft(find.text('Grid song 2')), neighbor);
    expect(catalog.morePages, [2]);
  });

  testWidgets('Discover fills one grid ahead and stops at 45 verified songs',
      (tester) async {
    tester.view.devicePixelRatio = 1;
    tester.view.physicalSize = const Size(390, 1100);
    addTearDown(tester.view.resetDevicePixelRatio);
    addTearDown(tester.view.resetPhysicalSize);
    final first = gridSongs(0, 5);
    catalog.holdDiscovery = true;
    catalog.more = (page, publish) async {
      final incoming = gridSongs(5 + (page - 2) * 8, 8);
      publish(incoming);
      return incoming;
    };
    await show(tester, settle: false);
    await finishDiscovery(tester, first);
    await tester.pumpAndSettle();
    expect(catalog.morePages, [2, 3]);
    expect(catalog.moreExclusions.last,
        containsAll(gridSongs(0, 13).map((song) => song.videoId)));
    final grid = find.byKey(const ValueKey('music-discovery-songs'));
    await tester.ensureVisible(grid);
    await tester.pumpAndSettle();
    for (var page = 0; page < 5; page++) {
      if (page > 0) {
        await tester.drag(grid, const Offset(-300, 0));
        await tester.pumpAndSettle();
      }
      for (var i = 0; i < 9; i++) {
        expect(find.text('Grid song ${page * 9 + i}'), findsOneWidget);
      }
    }
    expect(catalog.morePages, [2, 3, 4, 5, 6]);
    await tester.tap(find.text('Grid song 44'));
    await tester.pump();
    expectSongQueue(['grid0000044'], 0);
  });

  testWidgets(
      'Discover retains verified cards when a continuation is interrupted',
      (tester) async {
    final response = Completer<List<MusicTrack>>();
    catalog.holdDiscovery = true;
    catalog.more = (page, publish) async {
      publish(gridSongs(1, 1));
      return response.future;
    };
    await show(tester, settle: false);
    await finishDiscovery(tester, gridSongs(0, 1));
    await tester.pumpAndSettle();
    expect(find.text('Grid song 1'), findsOneWidget);
    await selectFilter(tester, 'genres');
    expect(catalog.moreGuards.single(), isFalse);
    response.complete(gridSongs(2, 1));
    catalog.more = (page, publish) async => [];
    await selectFilter(tester, 'forYou');
    expect(find.text('Grid song 1'), findsOneWidget);
    expect(find.text('Grid song 2'), findsNothing);
    expect(catalog.morePages, [2, 2]);
    expect(catalog.moreExclusions.last, contains('grid0000001'));
  });

  testWidgets(
      'Discover resumes a failed page of the same interest without duplicates',
      (tester) async {
    final engine = RecommendationService.forProfile(db, db.profileId);
    await tester.runAsync(() => engine
        .setInterests(RecommendationDomain.music, explicitInterests: ['Jazz']));
    catalog.more = (page, publish) async => throw TimeoutException('offline');
    await show(tester, settle: false);
    catalog.interestResponses.single.complete(gridSongs(0, 1));
    await tester.pumpAndSettle();
    expect(find.text('Grid song 0'), findsOneWidget);
    expect(catalog.morePages, [2]);
    catalog.more = (page, publish) async => page == 2 ? gridSongs(0, 3) : [];
    final retry = find.byKey(const ValueKey('music-discovery-retry'));
    await tester.ensureVisible(retry);
    await tester.tap(retry);
    await tester.pumpAndSettle();
    expect(catalog.morePages, [2, 2, 3]);
    expect(catalog.moreInterests, ['Jazz', 'Jazz', 'Jazz']);
    expect(find.text('Grid song 0'), findsOneWidget);
    expect(find.text('Grid song 2'), findsOneWidget);
    expect(retry, findsNothing);
  });

  testWidgets('repeated search pages cannot make Discover loop',
      (tester) async {
    catalog.holdDiscovery = true;
    catalog.more = (page, publish) async => gridSongs(0, 1);
    await show(tester, settle: false);
    await finishDiscovery(tester, gridSongs(0, 1));
    await tester.pumpAndSettle();
    expect(catalog.morePages, [2, 3]);
    expect(find.text('Grid song 0'), findsOneWidget);
  });

  testWidgets('Discover rechecks every cached song beyond the first eight',
      (tester) async {
    final songs = gridSongs(0, 18);
    final cache = MusicDiscoverCache.forProfile(db, db.profileId,
        source: app.state.server!,
        country: 'US',
        filters: MusicDiscoverCache.filterFingerprint(db),
        proxy: NetworkProxy.instance.config);
    await tester
        .runAsync(() => cache.writeSongs(null, songs, isCurrent: () => true));
    final checked = <String>[];
    usePlayableMusicFixtures(db, verify: (song) async {
      checked.add(song.videoId);
      return true;
    });
    await show(tester);
    expect(checked, containsAll(songs.map((song) => song.videoId)));
    expect(catalog.discoveryCalls, 0);
    expect(catalog.morePages, isEmpty);
  });

  testWidgets(
      'inconclusive audio keeps metadata visible and rechecks on return',
      (tester) async {
    var now = DateTime.utc(2026, 12, 14);
    var recovered = false;
    usePlayableMusicFixtures(db,
        clock: () => now,
        verify: (song) async =>
            recovered || song.videoId == cachedDiscovery.videoId ? true : null);
    catalog.holdDiscovery = true;
    await show(tester, settle: false);
    await finishDiscovery(tester, [cachedDiscovery, updatedDiscovery]);
    await tester.pumpAndSettle();
    expect(find.text(cachedDiscovery.title), findsOneWidget);
    expect(find.text(updatedDiscovery.title), findsOneWidget);
    expect(catalog.discoveryCalls, 1);
    final proof = MusicRecommendationPlayability.forProfile(db, db.profileId);
    expect(proof.isKnownPlayable(updatedDiscovery.toVideo()), isFalse);
    await tester.pumpWidget(const SizedBox.shrink());
    now = now.add(const Duration(minutes: 1));
    recovered = true;
    await show(tester);
    await tester.pumpAndSettle();
    expect(find.text(cachedDiscovery.title), findsOneWidget);
    expect(find.text(updatedDiscovery.title), findsOneWidget);
    expect(proof.isKnownPlayable(updatedDiscovery.toVideo()), isTrue);
    expect(catalog.discoveryCalls, 1);
  });

  testWidgets('Discover preserves the selected grid when returning from Charts',
      (tester) async {
    tester.view.devicePixelRatio = 1;
    tester.view.physicalSize = const Size(390, 1100);
    addTearDown(tester.view.resetDevicePixelRatio);
    addTearDown(tester.view.resetPhysicalSize);
    final songs = gridSongs(0, 27);
    await ageDiscovery(tester, songs, age: Duration.zero, nextPage: 1);
    await show(tester);
    final grid = find.byKey(const ValueKey('music-discovery-songs'));
    await tester.ensureVisible(grid);
    await tester.drag(grid, const Offset(-300, 0));
    await tester.pumpAndSettle();
    expect(find.text(songs[9].title), findsOneWidget);
    await selectFilter(tester, 'charts');
    await selectFilter(tester, 'forYou');
    await tester.ensureVisible(grid);
    await tester.pumpAndSettle();
    expect(find.text(songs[9].title), findsOneWidget);
    expect(find.text(songs.first.title), findsNothing);
    expect(catalog.discoveryCalls, 0);
  });

  testWidgets('Discover retires the oldest songs before new tail pages',
      (tester) async {
    final old = gridSongs(0, 6);
    final appended = gridSongs(6, 2);
    final arrivals = gridSongs(8, 2);
    final cache = await ageDiscovery(tester, old);
    await tester.runAsync(() => cache.writeSongs(null, [...old, ...appended],
        updatedAt: DateTime.now().subtract(recommendationRefreshAge),
        isCurrent: () => true));
    catalog.holdDiscovery = true;
    await show(tester, settle: false);
    await finishDiscovery(tester, arrivals);
    await tester.pumpAndSettle();
    await waitForMusicState(tester,
        () => !recommendationsDue(cache.songsUpdatedAt(null), DateTime.now()));
    final expected = [...old.take(4), ...arrivals, ...appended];
    expect(cache.readOwnSongs(null)!.map((song) => song.videoId),
        expected.map((song) => song.videoId));
    await tester.pumpWidget(const SizedBox.shrink());
    await show(tester);
    for (final song in expected) {
      expect(find.text(song.title), findsOneWidget);
    }
    expect(catalog.discoveryCalls, 1);
  });

  testWidgets(
      'passive Discover refresh keeps the active page and all five grids',
      (tester) async {
    tester.view.devicePixelRatio = 1;
    tester.view.physicalSize = const Size(390, 1100);
    addTearDown(tester.view.resetDevicePixelRatio);
    addTearDown(tester.view.resetPhysicalSize);
    final original = gridSongs(0, 45);
    final incoming = gridSongs(45, 2);
    final cache = await ageDiscovery(tester, original);
    catalog.holdDiscovery = true;
    await show(tester);
    final grid = find.byKey(const ValueKey('music-discovery-songs'));
    final pager = find.descendant(of: grid, matching: find.byType(PageView));
    await tester.ensureVisible(grid);
    await tester.pumpAndSettle();
    for (var i = 0; i < 2; i++) {
      await tester.drag(grid, const Offset(-300, 0));
      await tester.pumpAndSettle();
    }

    void expectThirdPage() {
      final view = tester.widget<PageView>(pager);
      expect(view.controller!.page, 2);
      expect(view.childrenDelegate.estimatedChildCount, 5);
      for (final track in original.skip(18).take(9)) {
        expect(find.text(track.title), findsOneWidget);
      }
    }

    expectThirdPage();
    catalog.discoveryPartials.single!(incoming);
    await tester.pump();
    expectThirdPage();
    await finishDiscovery(tester, incoming);
    await tester.pumpAndSettle();
    expectThirdPage();
    await waitForMusicState(tester,
        () => !recommendationsDue(cache.songsUpdatedAt(null), DateTime.now()));
    final saved = cache.readOwnSongs(null)!;
    expect(saved, hasLength(45));
    expect(saved.map((track) => track.videoId).toSet(), hasLength(45));
    expect(saved.map((track) => track.videoId),
        containsAll(incoming.map((track) => track.videoId)));
    expect(catalog.discoveryCalls, 1);
    expect(catalog.morePages, isEmpty);
  });

  testWidgets(
      'a snoozed song cannot rewind a full Discover grid on passive refresh',
      (tester) async {
    final cache = await ageDiscovery(tester, gridSongs(0, 45), nextPage: 5);
    final incoming = gridSongs(45, 2);
    final visibility = MusicVisibility.forProfile(db, db.profileId);
    await tester.runAsync(
        () => visibility.snooze(incoming.last, const Duration(days: 1)));
    catalog.holdDiscovery = true;
    await show(tester, settle: false);
    await finishDiscovery(tester, incoming);
    await tester.pumpAndSettle();
    await waitForMusicState(tester,
        () => !recommendationsDue(cache.songsUpdatedAt(null), DateTime.now()));
    final saved = cache.readOwnSongs(null)!.map((track) => track.videoId);
    expect(saved, hasLength(45));
    expect(saved, contains(incoming.first.videoId));
    expect(saved, isNot(contains(incoming.last.videoId)));
    expect(cache.songsNextPage(null), 5);
    expect(catalog.morePages, isEmpty);
  });

  testWidgets('Discover resumes each interest after a passive rotation',
      (tester) async {
    final engine = RecommendationService.forProfile(db, db.profileId);
    await tester.runAsync(() => engine.setInterests(RecommendationDomain.music,
        explicitInterests: ['jazz', 'rock']));
    final jazz = gridSongs(0, 18);
    final rock = gridSongs(18, 18);
    await ageDiscovery(tester, jazz,
        interest: 'jazz', nextPage: 4, age: const Duration(hours: 10));
    final cache =
        await ageDiscovery(tester, rock, interest: 'rock', nextPage: 5);
    await show(tester, settle: false);
    expect(catalog.interestQueries, ['rock']);
    expect(find.text(rock.first.title), findsOneWidget);
    catalog.interestResponses.single.complete(gridSongs(36, 2));
    await tester.pumpAndSettle();
    await waitForMusicState(
        tester,
        () => !recommendationsDue(
            cache.songsUpdatedAt(null, interest: 'rock'), DateTime.now()));
    expect(cache.songsNextPage(null, interest: 'rock'), 5);
    expect(cache.readOwnSongs(null, interest: 'rock')!.map((t) => t.videoId),
        containsAll(rock.take(16).map((t) => t.videoId)));
    final refresh = find.byKey(const ValueKey('music-discovery-refresh'));
    await tester.ensureVisible(refresh);
    await tester.tap(refresh);
    await tester.pump();
    expect(catalog.interestQueries, ['rock', 'jazz']);
    expect(catalog.interestPages, [1, 4]);
    expect(catalog.interestExclusions.last,
        containsAll(jazz.map((t) => t.videoId)));
    catalog.interestResponses.last.complete(gridSongs(38, 18));
    await tester.pumpAndSettle();
    expect(find.text('Grid song 38'), findsOneWidget);
    expect(find.text(rock.first.title), findsNothing);
  });

  testWidgets('Discover keeps the next search page after automatic rotation',
      (tester) async {
    final tracks = gridSongs(0, 18);
    final cache = await ageDiscovery(tester, tracks, nextPage: 4);
    catalog.holdDiscovery = true;
    catalog.more = (page, publish) async => gridSongs(21, 9);
    await show(tester, settle: false);
    await finishDiscovery(tester, gridSongs(18, 3));
    await tester.pumpAndSettle();
    await waitForMusicState(tester,
        () => !recommendationsDue(cache.songsUpdatedAt(null), DateTime.now()));
    expect(cache.songsNextPage(null), 4);
    final grid = find.byKey(const ValueKey('music-discovery-songs'));
    await tester.ensureVisible(grid);
    await tester.drag(grid, const Offset(-480, 0));
    await tester.pumpAndSettle();
    expect(catalog.morePages, [4]);
  });

  testWidgets('Discover keeps the search page limit after automatic rotation',
      (tester) async {
    const exhausted = MusicDiscoverCache.maximumSearchPages + 1;
    final tracks = gridSongs(0, 18);
    final cache = await ageDiscovery(tester, tracks, nextPage: exhausted);
    catalog.holdDiscovery = true;
    catalog.more = (page, publish) async => gridSongs(21, 9);
    await show(tester, settle: false);
    await finishDiscovery(tester, gridSongs(18, 3));
    await tester.pumpAndSettle();
    await waitForMusicState(tester,
        () => !recommendationsDue(cache.songsUpdatedAt(null), DateTime.now()));
    expect(cache.songsNextPage(null), exhausted);
    final grid = find.byKey(const ValueKey('music-discovery-songs'));
    await tester.ensureVisible(grid);
    await tester.drag(grid, const Offset(-480, 0));
    await tester.pumpAndSettle();
    expect(find.text(tracks[9].title), findsOneWidget);
    expect(catalog.morePages, isEmpty);
  });

  testWidgets('Discover reopens on the last refreshed interest and continues',
      (tester) async {
    final engine = RecommendationService.forProfile(db, db.profileId);
    await tester.runAsync(() => engine.setInterests(RecommendationDomain.music,
        explicitInterests: ['jazz', 'rock', 'soul']));
    final cache = MusicDiscoverCache.forProfile(db, db.profileId,
        source: app.state.server!,
        country: 'US',
        filters: MusicDiscoverCache.filterFingerprint(db),
        proxy: NetworkProxy.instance.config);
    await show(tester, settle: false);
    expect(catalog.interestQueries, ['jazz']);
    catalog.interestResponses.single.complete([cachedDiscovery]);
    await tester.pumpAndSettle();
    expect(find.text(cachedDiscovery.title), findsOneWidget);
    await waitForMusicState(
        tester, () => cache.songsUpdatedAt(null, interest: 'jazz') != null);
    expect(find.text(cachedDiscovery.title), findsOneWidget);
    final refresh = find.byKey(const ValueKey('music-discovery-refresh'));
    await tester.ensureVisible(refresh);
    await tester.tap(refresh);
    await tester.pump();
    expect(catalog.interestQueries, ['jazz', 'rock']);
    catalog.interestResponses.last.complete([updatedDiscovery]);
    await tester.pumpAndSettle();
    await waitForMusicState(
        tester, () => cache.songsUpdatedAt(null, interest: 'rock') != null);
    expect(find.text(updatedDiscovery.title), findsOneWidget);
    expect(find.text(cachedDiscovery.title), findsNothing);

    await tester.pumpWidget(const SizedBox.shrink());
    await show(tester);
    expect(find.text(updatedDiscovery.title), findsOneWidget);
    expect(find.text(cachedDiscovery.title), findsNothing);
    expect(catalog.interestQueries, ['jazz', 'rock']);
    await tester.ensureVisible(refresh);
    await tester.tap(refresh);
    await tester.pump();
    expect(catalog.interestQueries, ['jazz', 'rock', 'soul']);
    expect(catalog.interestPages, [1, 1, 1]);
    expect(catalog.interestExclusions.last, contains(updatedDiscovery.videoId));
    catalog.interestResponses.last.complete(gridSongs(0, 1));
    await tester.pumpAndSettle();
    expect(find.text('Grid song 0'), findsOneWidget);
    expect(find.text(updatedDiscovery.title), findsNothing);
    expect(catalog.discoveryCalls, 0);
  });

  testWidgets('failed stale Discover refresh retains the grid across a return',
      (tester) async {
    final songs = gridSongs(0, 9);
    final cache = await ageDiscovery(tester, songs);
    final updated = cache.songsUpdatedAt(null);
    catalog.holdDiscovery = true;
    await show(tester, settle: false);
    catalog.discoveryPartials.single!(gridSongs(9, 1));
    await tester.pump();
    catalog.discoveries.single
        .completeError(TimeoutException('Connection lost'));
    await tester.pumpAndSettle();
    expect(
        find.byKey(const ValueKey('music-discovery-failure')), findsOneWidget);
    expect(cache.songsUpdatedAt(null), updated);
    await tester.pumpWidget(const SizedBox.shrink());
    await show(tester, settle: false);
    expect(catalog.discoveryCalls, 2);
    expect(find.byKey(const ValueKey('music-discovery-loading')), findsNothing);
    expect(find.text('Grid song 9'), findsNothing);
    for (final track in songs) {
      expect(find.text(track.title), findsOneWidget);
    }
    expect(cache.songsUpdatedAt(null), updated);
    await finishDiscovery(tester, []);
    await tester.pumpAndSettle();
    expect(find.text(songs.first.title), findsOneWidget);
  });

  testWidgets('aged Discover rotates one of six songs and keeps the new order',
      (tester) async {
    tester.view.devicePixelRatio = 1;
    tester.view.physicalSize = const Size(1400, 960);
    addTearDown(tester.view.resetDevicePixelRatio);
    addTearDown(tester.view.resetPhysicalSize);
    List<MusicTrack> songs(String group) => [
          for (var i = 0; i < 6; i++)
            MusicTrack(
                videoId: 'rotate${group}0$i',
                title: '$group $i',
                artists: ['Artist $i'],
                isListed: true),
        ];
    final old = songs('old');
    final fresh = songs('new');
    final cache = await ageDiscovery(tester, old);
    catalog.holdDiscovery = true;
    await show(tester);
    expect(catalog.discoveryCalls, 1);
    expect(find.text(old.last.title), findsOneWidget);
    await finishDiscovery(tester, fresh);
    await tester.pumpAndSettle();
    void checkSelection() {
      for (final track in old.take(5)) {
        expect(find.text(track.title), findsOneWidget);
      }
      expect(find.text(old.last.title), findsNothing);
      expect(find.text(fresh.first.title), findsOneWidget);
      expect(find.text(fresh.last.title), findsNothing);
    }

    checkSelection();
    await waitForMusicState(tester,
        () => !recommendationsDue(cache.songsUpdatedAt(null), DateTime.now()));
    expect(cache.songRotation(null), 1);
    expect(cache.readOwnSongs(null), hasLength(6));
    await tester.pumpWidget(const SizedBox.shrink());
    await show(tester);
    checkSelection();
    expect(catalog.discoveryCalls, 1);
  });

  Future<void> reopenWithCachedDiscovery(WidgetTester tester) async {
    catalog.holdDiscovery = true;
    await show(tester, settle: false);
    await finishDiscovery(tester, [cachedDiscovery]);
    await tester.pumpAndSettle();
    expect(find.text(cachedDiscovery.title), findsOneWidget);

    await tester.pumpWidget(const SizedBox.shrink());
    await ageDiscovery(tester, [cachedDiscovery]);
    await show(tester, settle: false);
    await tester.pumpAndSettle();
    expect(catalog.discoveries, hasLength(2));
    expect(catalog.discoveries.last.isCompleted, isFalse);
    expect(find.text(cachedDiscovery.title), findsOneWidget);
    expect(find.byKey(const ValueKey('music-discovery-loading')), findsNothing);
  }

  testWidgets(
      'Discover reopens from cache while songs refresh in the background',
      (tester) async {
    await reopenWithCachedDiscovery(tester);
    catalog.discoveryPartials.last?.call([updatedDiscovery]);
    await tester.pump();
    expect(find.text(cachedDiscovery.title), findsOneWidget);

    await finishDiscovery(tester, [updatedDiscovery]);
    await tester.pumpAndSettle();
    expect(find.text(cachedDiscovery.title), findsNothing);
    expect(find.text(updatedDiscovery.title), findsOneWidget);
  });

  testWidgets('Discover retains cached songs when the background refresh fails',
      (tester) async {
    await reopenWithCachedDiscovery(tester);
    catalog.discoveries.last.completeError(TimeoutException('Connection lost'));
    await tester.pumpAndSettle();

    expect(find.text(cachedDiscovery.title), findsOneWidget);
    expect(
        find.byKey(const ValueKey('music-discovery-failure')), findsOneWidget);
  });

  testWidgets('Discover drops bound songs when fallback chart access changes',
      (tester) async {
    final source = app.state.server!;
    final bound = MusicTrack(
      videoId: 'boundmusic1',
      title: 'Recording bound to its chart source',
      artists: const ['Chart Artist'],
      watchSource: WatchVideoAccount.fromServer(source),
    );
    catalog.holdDiscovery = true;
    await show(tester, settle: false);
    await finishDiscovery(tester, [cachedDiscovery, bound]);
    await tester.pumpAndSettle();
    final card = find.byKey(ValueKey('music-discovery-${bound.videoId}'));
    final stale = tester.widget<MusicCatalogCard>(card);
    expect(find.text(cachedDiscovery.title), findsOneWidget);

    final cache = MusicDiscoverCache.forProfile(db, source.profileId,
        source: source,
        country: 'US',
        filters: MusicDiscoverCache.filterFingerprint(db),
        proxy: NetworkProxy.instance.config);
    unawaited(cache.invalidateChart(musicCharts.first.playlistId,
        isCurrent: () => true));
    stale.onOpen();
    expect(router.pushed, isNull);
    await tester.pumpAndSettle();
    expect(card, findsNothing);
    expect(find.text(cachedDiscovery.title), findsOneWidget);
  });

  testWidgets('Discover keeps public cache and rejects stale account replies',
      (tester) async {
    await reopenWithCachedDiscovery(tester);
    final earlierRefresh = catalog.discoveries.last;
    final earlierGuard = catalog.discoveryGuards.last!;
    await app.change(tester,
        app.state.copyWith(server: app.state.server!.copyWith(id: 'second')));
    await tester.pumpAndSettle();

    expect(earlierGuard(), isFalse);
    expect(catalog.discoveries, hasLength(3));
    expect(catalog.discoveries.last.isCompleted, isFalse);
    expect(find.text(cachedDiscovery.title), findsOneWidget);
    earlierRefresh.complete([updatedDiscovery]);
    await tester.pump();
    expect(find.text(updatedDiscovery.title), findsNothing);

    await finishDiscovery(tester, [updatedDiscovery]);
    await tester.pumpAndSettle();
    expect(find.text(updatedDiscovery.title), findsOneWidget);
  });

  testWidgets('an interrupted lookup never saves an unconfirmed portable row',
      (tester) async {
    final server = app.state.server!;
    MusicDiscoverCache cacheFor(Server source) =>
        MusicDiscoverCache.forProfile(db, db.profileId,
            source: source,
            country: 'US',
            filters: MusicDiscoverCache.filterFingerprint(db),
            proxy: NetworkProxy.instance.config);
    final other = cacheFor(server.copyWith(url: 'https://source.example'));
    await tester.runAsync(() => other.writeSongs(null, [cachedDiscovery],
        publicCandidates: [cachedDiscovery], isCurrent: () => true));
    final own = cacheFor(server);
    expect(own.readOwnSongs(null), isNull);
    expect(own.readSongs(null)!.single.videoId, cachedDiscovery.videoId);
    final pending = Completer<bool>();
    usePlayableMusicFixtures(db,
        verify: (song) async => song.videoId == cachedDiscovery.videoId
            ? await pending.future
            : true);
    catalog.holdDiscovery = true;
    try {
      await show(tester);
      expect(find.text(cachedDiscovery.title), findsNothing);
      catalog.discoveryPartials.single!([updatedDiscovery]);
      await tester.pumpAndSettle();
      expect(find.text(updatedDiscovery.title), findsOneWidget);
      expect(find.text(cachedDiscovery.title), findsNothing);
      // Let the profile store's scheduled write run in the widget clock too.
      await waitForMusicState(tester, () => own.readOwnSongs(null) != null,
          step: const Duration(milliseconds: 100));
      expect(own.readOwnSongs(null)!.single.videoId, updatedDiscovery.videoId);
      await tester.pumpWidget(const SizedBox.shrink());
      await show(tester);
      expect(find.text(updatedDiscovery.title), findsOneWidget);
      expect(find.text(cachedDiscovery.title), findsNothing);
    } finally {
      pending.complete(true);
      for (final response in catalog.discoveries) {
        if (!response.isCompleted) response.complete([updatedDiscovery]);
      }
      await tester.pumpAndSettle();
    }
  });

  testWidgets('Discover shows fresh partials when a profile snoozed its cache',
      (tester) async {
    final next = (await tester.runAsync(() async {
      final profile = await db.createProfile('Second listener');
      await MusicVisibility.forProfile(db, profile.id)
          .snooze(cachedDiscovery, const Duration(days: 1));
      return Server(url: 'https://second.example', profileId: profile.id);
    }))!;
    catalog.holdDiscovery = true;
    await show(tester, settle: false);
    final first = catalog.discoveries.single;
    catalog.discoveryPartials.single!([cachedDiscovery]);
    await tester.pumpAndSettle();
    expect(first.isCompleted, isFalse);
    expect(find.text(cachedDiscovery.title), findsOneWidget);

    await tester.runAsync(() => db.useProfile(next.profileId));
    await app.change(
        tester, app.state.copyWith(profileId: next.profileId, server: next));
    await tester.pumpAndSettle();
    final cache = MusicDiscoverCache.forProfile(db, next.profileId,
        source: next,
        country: 'US',
        filters: MusicDiscoverCache.filterFingerprint(db),
        proxy: NetworkProxy.instance.config);
    expect(cache.readSongs(null)?.single.videoId, cachedDiscovery.videoId);
    expect(catalog.discoveries, hasLength(2));
    expect(find.text(cachedDiscovery.title), findsNothing);

    catalog.discoveryPartials.last!([updatedDiscovery]);
    await tester.pumpAndSettle();
    expect(catalog.discoveries.last.isCompleted, isFalse);
    expect(find.text(updatedDiscovery.title), findsOneWidget);

    first.complete([cachedDiscovery]);
    await finishDiscovery(tester, [updatedDiscovery]);
    await tester.pumpAndSettle();
    expect(find.text(updatedDiscovery.title), findsOneWidget);
    await tester.pumpWidget(const SizedBox.shrink());
  });

  testWidgets('cold Discover shows verified songs while more are fetched',
      (tester) async {
    catalog.holdDiscovery = true;
    await show(tester, settle: false);
    expect(
        find.byKey(const ValueKey('music-discovery-loading')), findsOneWidget);
    catalog.discoveryPartials.single!([cachedDiscovery]);
    await tester.pump();
    await tester.pump();

    expect(catalog.discoveries.single.isCompleted, isFalse);
    expect(find.text(cachedDiscovery.title), findsOneWidget);
    expect(find.byKey(const ValueKey('music-discovery-loading')), findsNothing);

    await finishDiscovery(tester, [cachedDiscovery, updatedDiscovery]);
    await tester.pumpAndSettle();
    expect(find.text(updatedDiscovery.title), findsOneWidget);
  });

  testWidgets('returning to Discover resumes an interrupted partial shelf',
      (tester) async {
    catalog.holdDiscovery = true;
    await show(tester, settle: false);
    final interrupted = catalog.discoveries.single;
    final interruptedGuard = catalog.discoveryGuards.single!;
    catalog.discoveryPartials.single!([cachedDiscovery]);
    await tester.pumpAndSettle();
    expect(find.text(cachedDiscovery.title), findsOneWidget);

    await selectFilter(tester, 'genres');
    expect(interruptedGuard(), isFalse);
    await selectFilter(tester, 'forYou');
    expect(catalog.discoveries, hasLength(2));
    expect(find.text(cachedDiscovery.title), findsOneWidget);

    interrupted.complete([updatedDiscovery]);
    await tester.pumpAndSettle();
    expect(find.text(updatedDiscovery.title), findsNothing);
    catalog.discoveryPartials.last?.call([updatedDiscovery]);
    await tester.pumpAndSettle();
    expect(catalog.discoveries.last.isCompleted, isFalse);
    expect(find.text(cachedDiscovery.title), findsOneWidget);
    expect(find.text(updatedDiscovery.title), findsOneWidget);
    await finishDiscovery(tester, [cachedDiscovery, updatedDiscovery]);
    await tester.pumpAndSettle();
    expect(find.text(updatedDiscovery.title), findsOneWidget);
  });

  testWidgets('Charts reopens from cache while its new chart is loading',
      (tester) async {
    catalog.chartTracks = [cachedDiscovery, _discovered];
    await show(tester);
    expect(catalog.chartRequests, hasLength(1));
    expect(find.text(cachedDiscovery.title), findsNothing);

    await tester.pumpWidget(const SizedBox.shrink());
    final refresh = catalog.chartResponse = Completer<List<MusicTrack>>();
    await show(tester);
    await selectFilter(tester, 'charts');

    expect(catalog.chartRequests, hasLength(2));
    expect(refresh.isCompleted, isFalse);
    catalog.chartPartial!([updatedDiscovery]);
    await tester.pump();
    expect(find.text(updatedDiscovery.title), findsNothing);
    expect(find.text(cachedDiscovery.title), findsOneWidget);
    expect(
        find.byKey(const ValueKey('music-home-chart-loading')), findsNothing);

    refresh.complete([updatedDiscovery]);
    await tester.pumpAndSettle();
    expect(find.text(cachedDiscovery.title), findsNothing);
    expect(find.text(updatedDiscovery.title), findsOneWidget);
  });

  testWidgets('Genres uses the disk cache filled without opening its tab',
      (tester) async {
    catalog.useGenreTracks = true;
    await show(tester);
    expect(catalog.genres, _genres);
    expect(find.text('Pop'), findsNothing);

    await tester.pumpWidget(const SizedBox.shrink());
    catalog.holdGenres = true;
    catalog.finishGenreCollection = Completer<void>();
    await show(tester);
    expect(catalog.genres, [..._genres, 'pop']);
    await selectFilter(tester, 'genres');

    for (final label in _genreLabels) {
      expect(find.text(label), findsOneWidget);
    }
    expect(catalog.genreResponses.single.isCompleted, isFalse);
    expect(find.byKey(const ValueKey('music-explore-loading')), findsNothing);

    final popTile = find.byKey(const ValueKey('music-explore-0'));
    await tester.ensureVisible(popTile);
    await tester.tap(popTile);
    await tester.pumpAndSettle();
    expect(find.text('pop recording 1'), findsOneWidget);
    catalog.finishGenreCollection!.complete();
    catalog.genreResponses.single.complete([]);
    await tester.pumpAndSettle();
  });

  testWidgets('Genres saves only individual songs from a playable preview',
      (tester) async {
    catalog.holdGenres = true;
    await show(tester);
    await selectFilter(tester, 'genres');
    final songs = _genreTracks('pop');
    catalog.genreResponses.single.complete([
      const MusicTrack(
          videoId: 'genreMix000',
          title: 'Pop Mix 2026 - DJ Set',
          artists: ['DJ'],
          durationSeconds: 7200,
          isListed: true),
      ...songs,
    ]);
    await tester.pumpAndSettle();
    final cache = MusicDiscoverCache.forProfile(db, db.profileId,
        source: app.state.server!,
        country: 'US',
        filters: MusicDiscoverCache.filterFingerprint(db),
        proxy: NetworkProxy.instance.config);
    expect(cache.readOwnGenre('pop')?.map((track) => track.videoId),
        songs.map((track) => track.videoId));
  });

  testWidgets('an empty Genres refresh clears only the shared preview',
      (tester) async {
    MusicDiscoverCache cacheFor(Server source) =>
        MusicDiscoverCache.forProfile(db, source.profileId,
            source: source,
            country: 'US',
            filters: MusicDiscoverCache.filterFingerprint(db),
            proxy: NetworkProxy.instance.config);
    final song = _genreTracks('pop').first;
    final source = cacheFor(app.state.server!);
    await tester.runAsync(
        () => source.writeGenre('pop', [song], isCurrent: () => true));
    await switchDiscoveryProfile(tester);
    final destinationServer = app.state.server!;
    final destination = cacheFor(destinationServer);
    expect(destination.readOwnGenre('pop'), isNull);
    expect(destination.readGenre('pop')?.single.videoId, song.videoId);

    catalog.holdGenres = true;
    await show(tester);
    await selectFilter(tester, 'genres');
    final pop = find.byKey(const ValueKey('music-explore-0'));
    expect(pop, findsOneWidget);
    expect(catalog.genres, ['pop']);

    catalog.genreResponses.single.complete([]);
    await tester.pumpAndSettle();
    expect(pop, findsOneWidget);
    expect(destination.readOwnGenre('pop'), isEmpty);
    expect(destination.readGenre('pop'), isEmpty);
    expect(source.readOwnGenre('pop')?.single.videoId, song.videoId);
    final anotherInstance =
        cacheFor(destinationServer.copyWith(url: 'https://third.example'));
    expect(anotherInstance.readGenre('pop')?.single.videoId, song.videoId);
  });

  testWidgets('cached genre songs honor snoozes in the collection and playback',
      (tester) async {
    final songs = _genreTracks('pop');
    final visibility = (await tester.runAsync(() async {
      final cache = MusicDiscoverCache.forProfile(db, db.profileId,
          source: app.state.server!,
          country: 'US',
          filters: MusicDiscoverCache.filterFingerprint(db),
          proxy: NetworkProxy.instance.config);
      final visibility = MusicVisibility.forProfile(db, db.profileId);
      await cache.writeGenre('pop', songs, isCurrent: () => true);
      await visibility.snooze(songs.first, const Duration(days: 7));
      return visibility;
    }))!;

    catalog.holdGenres = true;
    catalog.finishGenreCollection = Completer<void>();
    await show(tester);
    await selectFilter(tester, 'genres');
    final tile = find.byKey(const ValueKey('music-explore-0'));
    await tester.ensureVisible(tile);
    await tester.tap(tile);
    await tester.pumpAndSettle();

    expect(find.text(songs.first.title), findsNothing);
    expect(find.text(songs.last.title), findsOneWidget);
    final play = find.byKey(const ValueKey('music-collection-play'));
    await tester.tap(play);
    expect(player.plays.single.ids, [songs.last.videoId]);

    await tester
        .runAsync(() => visibility.snooze(songs.last, const Duration(days: 7)));
    await tester.pumpAndSettle();
    expect(find.text(songs.last.title), findsNothing);
    expect(play, findsNothing);

    catalog.holdGenres = false;
    for (final response in catalog.genreResponses) {
      if (!response.isCompleted) response.complete([]);
    }
    await tester.binding.handlePopRoute();
    await tester.pumpAndSettle();
    expect(tile, findsOneWidget);
    catalog.finishGenreCollection!.complete();
  });

  final discoverShortcut = find.byKey(const ValueKey('music-home-discover'));
  Finder artistChip(String artist) => find.widgetWithText(ChoiceChip, artist);
  const artistSong =
      MusicTrack(videoId: 'artist00001', title: 'Prepared artist recording');

  final homeScroll = find.byKey(const PageStorageKey('music-home'));

  ScrollPosition homePosition(WidgetTester tester) =>
      tester.widget<SingleChildScrollView>(homeScroll).controller!.position;

  testWidgets('TV Home shortcuts focus the selected filter and chart source',
      (tester) async {
    final previousTv = isTv;
    isTv = true;
    addTearDown(() => isTv = previousTv);
    tester.view.devicePixelRatio = 1;
    tester.view.physicalSize = const Size(1080, 540);
    addTearDown(tester.view.resetDevicePixelRatio);
    addTearDown(tester.view.resetPhysicalSize);
    await tester.runAsync(() =>
        const MusicChartPreferences(provider: MusicChartProvider.spotify)
            .save(db));
    final spotify =
        _RankedChartFixture(MusicChartProvider.spotify, {'US'}, const []);
    await show(tester,
        chartProviders: MusicChartProviders(providers: [spotify]));

    Finder label(String name) => find.descendant(
        of: find.byKey(ValueKey('music-home-$name')),
        matching: find.byType(Text));
    Finder logo(String name) => find.descendant(
        of: find.byKey(ValueKey('music-chart-source-$name')),
        matching: find.byType(Image));
    void expectFocused(Finder target) {
      expect(Focus.of(tester.element(target)).hasPrimaryFocus, isTrue,
          reason: target.toString());
      expect(tester.getRect(homeScroll).contains(tester.getCenter(target)),
          isTrue);
    }

    Future<void> open(String shortcut) async {
      Focus.of(tester.element(label(shortcut))).requestFocus();
      await tester.pumpAndSettle();
      expectFocused(label(shortcut));
      await tester.sendKeyEvent(LogicalKeyboardKey.select);
      await tester.pumpAndSettle();
    }

    await open('discover');
    expectFocused(label('filter-forYou'));
    await tester.sendKeyEvent(LogicalKeyboardKey.arrowRight);
    await tester.pumpAndSettle();
    expectFocused(label('filter-genres'));
    await open('charts');
    expectFocused(logo('spotify'));
    await tester.sendKeyEvent(LogicalKeyboardKey.arrowRight);
    await tester.pumpAndSettle();
    expectFocused(logo('appleMusic'));
    await open('discover');
    expectFocused(label('filter-charts'));
    await open('charts');
    expectFocused(logo('spotify'));
    expect(spotify.requests, ['US']);
  });

  testWidgets('TV chart shortcut respects a newer focus request',
      (tester) async {
    final previousTv = isTv;
    isTv = true;
    addTearDown(() => isTv = previousTv);
    await show(tester);
    FocusNode shortcut(String name) => Focus.of(tester.element(find.descendant(
        of: find.byKey(ValueKey('music-home-$name')),
        matching: find.byType(Text))));
    shortcut('charts').requestFocus();
    await tester.pumpAndSettle();
    await tester.sendKeyEvent(LogicalKeyboardKey.select);
    shortcut('discover').requestFocus();
    await tester.pumpAndSettle();
    expect(find.byType(MusicTopChartHeader), findsOneWidget);
    expect(shortcut('discover').hasPrimaryFocus, isTrue);
  });

  Future<void> pullHome(WidgetTester tester) async {
    final home = tester.getRect(homeScroll);
    await tester.dragFrom(
        home.topCenter + const Offset(0, 16), const Offset(0, 340));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 250));
    await tester.pump();
  }

  testWidgets('Home pull refreshes For you without repeating the preload',
      (tester) async {
    tester.view.devicePixelRatio = 1;
    tester.view.physicalSize = const Size(390, 900);
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    catalog.holdDiscovery = true;
    await show(tester, settle: false);
    await finishDiscovery(tester, []);
    await tester.pumpAndSettle();
    expect(homePosition(tester).maxScrollExtent, 0);

    await pullHome(tester);
    expect(catalog.discoveryArtists, [null, null]);
    await finishDiscovery(tester, [_discovered]);
    await tester.pumpAndSettle();
    expect(find.text(_discovered.title), findsOneWidget);
    expect(catalog.chartRequests, hasLength(1));
    expect(catalog.genres, _genres);
    expect(catalog.relatedSeeds, isEmpty);
    expect(catalog.artistReleaseRequests, isEmpty);
    expect(catalog.searchCalls, 0);
    expect(catalog.trendingCalls, 0);
  });

  testWidgets('an empty Discover selection can be refreshed in place',
      (tester) async {
    catalog.holdDiscovery = true;
    await show(tester, settle: false);
    await finishDiscovery(tester, []);
    await tester.pumpAndSettle();

    expect(find.byKey(const ValueKey('music-discovery-empty')), findsOneWidget);
    final refresh = find.byKey(const ValueKey('music-discovery-refresh'));
    expect(refresh, findsOneWidget);
    await tester.ensureVisible(refresh);
    await tester.tap(refresh);
    await tester.pump();
    expect(catalog.discoveryArtists, [null, null]);
    expect(
        find.byKey(const ValueKey('music-discovery-loading')), findsOneWidget);

    await finishDiscovery(tester, [_discovered]);
    await tester.pumpAndSettle();
    expect(find.text(_discovered.title), findsOneWidget);
    expect(catalog.chartRequests, hasLength(1));
    expect(catalog.genres, _genres);
  });

  testWidgets(
      'Discover refresh rejects old recordings, alternate uploads and stale pages',
      (tester) async {
    catalog.holdDiscovery = true;
    await show(tester, settle: false);
    final initial = gridSongs(0, 18);
    await finishDiscovery(tester, initial);
    await tester.pumpAndSettle();
    final refresh = find.byKey(const ValueKey('music-discovery-refresh'));
    Future<void> next() async {
      await tester.ensureVisible(refresh);
      await tester.tap(refresh);
      await tester.pump();
    }

    const otherUpload = MusicTrack(
        videoId: 'duplicate01',
        title: 'Artist 0 - Grid song 0 (Official Audio)',
        artists: ['Artist 0 - Topic'],
        isListed: true);
    await next();
    expect(catalog.discoveryExclusions.last,
        containsAll(initial.map((row) => row.videoId)));
    catalog.discoveryPartials.last!([otherUpload, ...initial]);
    await tester.pump();
    expect(find.text('Grid song 0'), findsOneWidget);
    expect(find.text(otherUpload.title), findsNothing);
    await finishDiscovery(
        tester, [otherUpload, ...initial, ...gridSongs(20, 2)]);
    await tester.pumpAndSettle();
    expect(find.text('Grid song 0'), findsNothing);
    expect(find.text(otherUpload.title), findsNothing);
    expect(find.text('Grid song 20'), findsOneWidget);

    catalog.more = (page, partial) async {
      if (page != 2) return [];
      partial([otherUpload, ...initial]);
      return [
        otherUpload,
        ...initial,
        ...gridSongs(20, 1),
        ...gridSongs(40, 18)
      ];
    };
    await next();
    await finishDiscovery(tester, [...initial, ...gridSongs(20, 2)]);
    await tester.pumpAndSettle();
    expect(catalog.morePages, [2]);
    expect(
        catalog.moreExclusions.single,
        containsAll(
            [...initial, ...gridSongs(20, 2)].map((row) => row.videoId)));
    expect(find.text('Grid song 20'), findsNothing);
    expect(find.text('Grid song 0'), findsNothing);
    expect(find.text(otherUpload.title), findsNothing);
    expect(find.text('Grid song 40'), findsOneWidget);
    expect(tester.takeException(), isNull);
  });

  testWidgets(
      'Discover refresh reports exhausted results and keeps the old selection',
      (tester) async {
    catalog.holdDiscovery = true;
    await show(tester, settle: false);
    final first = gridSongs(0, 18);
    await finishDiscovery(tester, first);
    await tester.pumpAndSettle();
    final refresh = find.byKey(const ValueKey('music-discovery-refresh'));
    await tester.ensureVisible(refresh);
    await tester.tap(refresh);
    await tester.pump();
    await finishDiscovery(tester, first.reversed.toList());
    await tester.pumpAndSettle();
    expect(find.byKey(const ValueKey('music-discovery-unchanged')),
        findsOneWidget);
    expect(find.text('Grid song 0'), findsOneWidget);
    expect(find.text('Grid song 17'), findsNothing);
    expect(tester.widget<IconButton>(refresh).onPressed, isNotNull);
  });

  testWidgets('Discover refresh continues past consecutive repeated pages',
      (tester) async {
    catalog.holdDiscovery = true;
    await show(tester, settle: false);
    final first = gridSongs(0, 18);
    await finishDiscovery(tester, first);
    await tester.pumpAndSettle();
    catalog.more =
        (page, partial) async => page == 4 ? gridSongs(30, 18) : first;
    final refresh = find.byKey(const ValueKey('music-discovery-refresh'));
    for (var attempt = 0; attempt < 2; attempt++) {
      await tester.ensureVisible(refresh);
      await tester.tap(refresh);
      await tester.pump();
      await finishDiscovery(tester, first);
      await tester.pumpAndSettle();
      if (attempt == 0) {
        expect(catalog.morePages, [2, 3]);
        expect(find.text('Grid song 0'), findsOneWidget);
      }
    }
    expect(catalog.morePages, [2, 3, 4]);
    expect(find.text('Grid song 30'), findsOneWidget);
    expect(find.text('Grid song 0'), findsNothing);
    expect(
        find.byKey(const ValueKey('music-discovery-unchanged')), findsNothing);
  });

  testWidgets('an empty Discover refresh keeps the admitted selection',
      (tester) async {
    const replacement =
        MusicTrack(videoId: 'discover002', title: 'Refreshed recording');
    catalog.holdDiscovery = true;
    await show(tester, settle: false);
    await finishDiscovery(tester, [_discovered]);
    await tester.pumpAndSettle();
    final refresh = find.byKey(const ValueKey('music-discovery-refresh'));

    Future<void> startRefresh() async {
      await tester.ensureVisible(refresh);
      await tester.tap(refresh);
      await tester.pump();
    }

    await startRefresh();
    expect(find.text(_discovered.title), findsOneWidget);
    expect(tester.widget<IconButton>(refresh).onPressed, isNull);
    await finishDiscovery(tester, []);
    await tester.pumpAndSettle();
    expect(find.text(_discovered.title), findsOneWidget);
    expect(find.byKey(const ValueKey('music-discovery-empty')), findsNothing);
    expect(find.byKey(const ValueKey('music-discovery-failure')), findsNothing);

    await startRefresh();
    await finishDiscovery(tester, [replacement]);
    await tester.pumpAndSettle();
    expect(find.text(_discovered.title), findsNothing);
    expect(find.text(replacement.title), findsOneWidget);

    await app.change(tester,
        app.state.copyWith(server: const Server(url: 'https://other.example')));
    await tester.pump();
    await tester.pump();
    await finishDiscovery(tester, []);
    await tester.pumpAndSettle();
    expect(find.text(replacement.title), findsNothing);
    expect(find.byKey(const ValueKey('music-discovery-empty')), findsOneWidget);
    expect(catalog.discoveryCalls, 4);
  });

  testWidgets(
      'empty Music interests advance twice per load and remain selectable',
      (tester) async {
    final engine = RecommendationService.forProfile(db, db.profileId);
    await tester.runAsync(() async {
      await library.save(_saved);
      await engine.setInterests(RecommendationDomain.music,
          explicitInterests: ['empty', 'another empty', 'jazz']);
    });
    catalog.holdDiscovery = true;
    await show(tester, settle: false);
    await tester.pump();
    expect(catalog.interestQueries, ['empty']);
    catalog.interestResponses.single.complete([]);
    await tester.pump();
    expect(catalog.interestQueries, ['empty', 'another empty']);
    catalog.interestResponses.last.complete([]);
    await tester.pump();
    await finishDiscovery(tester, [artistSong]);
    await tester.pumpAndSettle();
    expect(catalog.interestQueries, ['empty', 'another empty']);

    final allMusic = artistChip('All music');
    final savedArtist = artistChip('Saved artist');
    await tester.ensureVisible(savedArtist);
    await tester.tap(savedArtist);
    await tester.pumpAndSettle();
    expect(find.text(artistSong.title), findsOneWidget);
    await tester.tap(allMusic);
    await tester.pumpAndSettle();
    expect(tester.widget<ChoiceChip>(allMusic).selected, isTrue);
    expect(find.text(artistSong.title), findsNothing);

    final refresh = find.byKey(const ValueKey('music-discovery-refresh'));
    await tester.ensureVisible(refresh);
    await tester.tap(refresh);
    await tester.pump();
    expect(catalog.interestQueries, ['empty', 'another empty', 'jazz']);
    catalog.interestResponses.last.complete([_discovered]);
    await tester.pumpAndSettle();
    expect(find.text(_discovered.title), findsOneWidget);
    expect(catalog.discoveryArtists, ['Saved artist']);
  });

  testWidgets('single Music interest refresh pages, retries and wraps',
      (tester) async {
    const next = MusicTrack(
        videoId: 'discover002', title: 'Second page of jazz recordings');
    const third = MusicTrack(
        videoId: 'discover003', title: 'Third page of jazz recordings');
    final engine = RecommendationService.forProfile(db, db.profileId);
    await tester.runAsync(() => engine
        .setInterests(RecommendationDomain.music, explicitInterests: ['jazz']));
    await show(tester, settle: false);
    await tester.pump();
    expect(catalog.interestPages, [1]);
    catalog.interestResponses.single.complete([_discovered]);
    await tester.pumpAndSettle();

    final refresh = find.byKey(const ValueKey('music-discovery-refresh'));
    Future<void> tapRefresh() async {
      await tester.ensureVisible(refresh);
      await tester.tap(refresh);
      await tester.pump();
    }

    await pullHome(tester);
    expect(catalog.interestPages, [1, 2]);
    expect(catalog.interestExclusions.last, contains(_discovered.videoId));
    expect(find.text(_discovered.title), findsOneWidget);
    catalog.interestResponses.last.completeError(TimeoutException('Offline'));
    await tester.pumpAndSettle();
    expect(find.text(_discovered.title), findsOneWidget);
    final retry = find.byKey(const ValueKey('music-discovery-retry'));
    await tester.ensureVisible(retry);
    await tester.tap(retry);
    await tester.pump();
    expect(catalog.interestPages, [1, 2, 2]);
    expect(catalog.interestExclusions.last, contains(_discovered.videoId));
    catalog.interestResponses.last.complete([_discovered, next]);
    await tester.pumpAndSettle();
    expect(find.text(next.title), findsOneWidget);
    expect(find.text(_discovered.title), findsNothing);

    await tapRefresh();
    expect(catalog.interestPages, [1, 2, 2, 3]);
    expect(catalog.interestExclusions.last,
        containsAll([_discovered.videoId, next.videoId]));
    catalog.interestResponses.last.complete([_discovered, next, third]);
    await tester.pumpAndSettle();
    expect(find.text(third.title), findsOneWidget);
    expect(find.text(next.title), findsNothing);
    expect(find.text(_discovered.title), findsNothing);

    await tapRefresh();
    expect(catalog.interestPages, [1, 2, 2, 3, 4]);
    catalog.interestResponses.last.complete([_discovered, next, third]);
    await tester.pumpAndSettle();
    expect(find.text(third.title), findsOneWidget);
    await tapRefresh();
    expect(catalog.interestPages, [1, 2, 2, 3, 4, 5]);
    catalog.interestResponses.last.complete([]);
    await tester.pumpAndSettle();
    expect(find.text(third.title), findsOneWidget);
    await tapRefresh();
    expect(catalog.interestPages, [1, 2, 2, 3, 4, 5, 1]);
    catalog.interestResponses.last.complete([_discovered]);
    await tester.pumpAndSettle();
    expect(find.text(_discovered.title), findsNothing);
    expect(find.text(third.title), findsOneWidget);
    expect(find.byKey(const ValueKey('music-discovery-unchanged')),
        findsOneWidget);

    await tapRefresh();
    expect(catalog.interestPages, [1, 2, 2, 3, 4, 5, 1, 2]);
    final fourth = gridSongs(50, 1).single;
    catalog.interestResponses.last.complete([_discovered, next, third, fourth]);
    await tester.pumpAndSettle();
    expect(find.text(fourth.title), findsOneWidget);
    expect(
        find.byKey(const ValueKey('music-discovery-unchanged')), findsNothing);
    expect(find.text(next.title), findsNothing);
    expect(find.text(third.title), findsNothing);
    expect(find.text(_discovered.title), findsNothing);
    expect(catalog.discoveryCalls, 0);
  });

  for (final nextPage in [4, 1]) {
    testWidgets(
        'Restored Music interest resumes page $nextPage with its own exclusions',
        (tester) async {
      final engine = RecommendationService.forProfile(db, db.profileId);
      await tester.runAsync(() => engine.setInterests(
          RecommendationDomain.music,
          explicitInterests: ['jazz', 'rock']));
      await ageDiscovery(tester, [cachedDiscovery],
          age: Duration.zero, interest: 'jazz', nextPage: nextPage);
      await show(tester);
      expect(catalog.interestQueries, isEmpty);
      expect(find.text(cachedDiscovery.title), findsOneWidget);

      final refresh = find.byKey(const ValueKey('music-discovery-refresh'));
      await tester.ensureVisible(refresh);
      await tester.tap(refresh);
      await tester.pump();
      expect(catalog.interestQueries, ['rock']);
      expect(
          catalog.interestExclusions.last, contains(cachedDiscovery.videoId));
      catalog.interestResponses.last.complete(gridSongs(0, 1));
      await tester.pumpAndSettle();

      await tester.tap(refresh);
      await tester.pump();
      expect(catalog.interestQueries, ['rock', 'jazz']);
      expect(catalog.interestPages, [1, nextPage]);
      catalog.interestResponses.last
          .complete([cachedDiscovery, updatedDiscovery]);
      await tester.pumpAndSettle();
      expect(find.text(updatedDiscovery.title), findsOneWidget);
      expect(find.text(cachedDiscovery.title), findsNothing);
    });
  }

  testWidgets('Music interest pages only deduplicate their own earlier results',
      (tester) async {
    const rock = MusicTrack(videoId: 'discover002', title: 'Rock recording');
    const jazz =
        MusicTrack(videoId: 'discover003', title: 'New jazz recording');
    final engine = RecommendationService.forProfile(db, db.profileId);
    await tester.runAsync(() => engine.setInterests(RecommendationDomain.music,
        explicitInterests: ['jazz', 'rock']));
    await show(tester, settle: false);
    await tester.pump();
    expect(catalog.interestQueries, ['jazz']);
    catalog.interestResponses.single.complete([_discovered]);
    await tester.pumpAndSettle();
    expect(find.text(_discovered.title), findsOneWidget);

    final refresh = find.byKey(const ValueKey('music-discovery-refresh'));
    await tester.ensureVisible(refresh);
    await tester.tap(refresh);
    await tester.pump();
    expect(catalog.interestQueries, ['jazz', 'rock']);
    catalog.interestResponses.last.complete([rock]);
    await tester.pumpAndSettle();
    expect(find.text(rock.title), findsOneWidget);

    await tester.tap(refresh);
    await tester.pump();
    expect(catalog.interestQueries, ['jazz', 'rock', 'jazz']);
    expect(catalog.interestPages, [1, 1, 2]);
    catalog.interestResponses.last.complete([_discovered, rock, jazz]);
    await tester.pumpAndSettle();
    expect(find.text(_discovered.title), findsNothing);
    expect(find.text(rock.title), findsNothing);
    expect(find.text(jazz.title), findsOneWidget);

    await tester.runAsync(() => engine
        .setInterests(RecommendationDomain.music, explicitInterests: ['jazz']));
    await tester.pump();
    expect(catalog.interestQueries, ['jazz', 'rock', 'jazz', 'jazz']);
    expect(catalog.interestPages, [1, 1, 2, 1]);
    catalog.interestResponses.last.complete([_discovered]);
    await tester.pumpAndSettle();
    expect(find.text(_discovered.title), findsOneWidget);
  });

  testWidgets('changing Music routes discards an outstanding interest page',
      (tester) async {
    final engine = RecommendationService.forProfile(db, db.profileId);
    await tester.runAsync(() => engine
        .setInterests(RecommendationDomain.music, explicitInterests: ['jazz']));
    await show(tester, settle: false);
    await tester.pump();
    catalog.interestResponses.single.complete([_discovered]);
    await tester.pumpAndSettle();
    final refresh = find.byKey(const ValueKey('music-discovery-refresh'));
    await tester.ensureVisible(refresh);
    await tester.tap(refresh);
    await tester.pump();
    expect(catalog.interestPages, [1, 2]);
    final stalePage = catalog.interestResponses.last;
    await app.change(tester,
        app.state.copyWith(server: const Server(url: 'https://other.example')));
    await tester.pump();
    await tester.pump();
    expect(catalog.interestPages, [1, 2, 1]);
    expect(catalog.interestGuards[1]!(), isFalse);
    stalePage.complete([_discovered]);
    catalog.interestResponses.last.complete([]);
    await tester.pumpAndSettle();
    expect(find.text(_discovered.title), findsNothing);
    await tester.ensureVisible(refresh);
    await tester.tap(refresh);
    await tester.pump();
    expect(catalog.interestPages, [1, 2, 1, 1]);
    catalog.interestResponses.last.complete([_discovered]);
    await tester.pumpAndSettle();
  });

  testWidgets('an empty interest refresh keeps the prior playable recordings',
      (tester) async {
    final engine = RecommendationService.forProfile(db, db.profileId);
    await tester.runAsync(() => engine.setInterests(RecommendationDomain.music,
        explicitInterests: ['jazz', 'empty', 'another empty']));
    await show(tester, settle: false);
    await tester.pump();
    catalog.interestResponses.single.complete([_discovered]);
    await tester.pumpAndSettle();
    expect(find.text(_discovered.title), findsOneWidget);

    final refresh = find.byKey(const ValueKey('music-discovery-refresh'));
    await tester.ensureVisible(refresh);
    await tester.tap(refresh);
    await tester.pump();
    expect(catalog.interestQueries, ['jazz', 'empty']);
    catalog.interestResponses.last.complete([]);
    await tester.pump();
    expect(catalog.interestQueries, ['jazz', 'empty', 'another empty']);
    expect(catalog.interestPages, [1, 1, 1]);
    expect(find.text(_discovered.title), findsOneWidget);
    catalog.interestResponses.last.complete([]);
    await tester.pumpAndSettle();
    expect(find.text(_discovered.title), findsOneWidget);
    expect(find.byKey(const ValueKey('music-discovery-empty')), findsNothing);
    await tester.tap(refresh);
    await tester.pump();
    expect(catalog.interestQueries.last, 'jazz');
    expect(catalog.interestPages, [1, 1, 1, 2]);
    catalog.interestResponses.last.complete([]);
    await tester.pump();
    expect(catalog.interestQueries.last, 'empty');
    expect(catalog.interestPages, [1, 1, 1, 2, 1]);
    catalog.interestResponses.last.complete([]);
    await tester.pumpAndSettle();
    expect(catalog.discoveryCalls, 0);
  });

  testWidgets('a valid Music interest follows an empty first lookup',
      (tester) async {
    final engine = RecommendationService.forProfile(db, db.profileId);
    await tester.runAsync(() => engine.setInterests(RecommendationDomain.music,
        explicitInterests: ['empty', 'jazz']));
    await show(tester, settle: false);
    await tester.pump();
    expect(catalog.interestQueries, ['empty']);
    catalog.interestResponses.single.complete([]);
    await tester.pump();
    expect(catalog.interestQueries, ['empty', 'jazz']);
    catalog.interestResponses.last.complete([_discovered]);
    await tester.pumpAndSettle();
    expect(find.text(_discovered.title), findsOneWidget);
    expect(catalog.discoveryCalls, 0);
  });

  testWidgets('refreshing a selected artist leaves All music and charts alone',
      (tester) async {
    const next = MusicTrack(videoId: 'artist00002', title: 'Another song');
    await tester.runAsync(() => library.save(_saved));
    catalog.holdDiscovery = true;
    await show(tester, settle: false);
    await finishDiscovery(tester, [_discovered]);
    await finishDiscovery(tester, [artistSong]);
    await tester.pumpAndSettle();
    final charts = catalog.chartRequests.length;
    final artist = artistChip('Saved artist');
    await tester.ensureVisible(artist);
    await tester.tap(artist);
    await tester.pumpAndSettle();
    final refresh = find.byKey(const ValueKey('music-discovery-refresh'));
    expect(tester.widget<IconButton>(refresh).tooltip, 'Refresh Saved artist');
    await tester.ensureVisible(refresh);
    await tester.tap(refresh);
    await tester.pump();
    expect(catalog.discoveryArtists, [null, 'Saved artist', 'Saved artist']);
    await finishDiscovery(tester, [artistSong, next]);
    await tester.pumpAndSettle();
    expect(find.text(next.title), findsOneWidget);
    expect(find.text(artistSong.title), findsNothing);
    await tester.tap(artistChip('All music'));
    await tester.pumpAndSettle();
    expect(find.text(_discovered.title), findsOneWidget);
    expect(catalog.chartRequests, hasLength(charts));
    expect(catalog.discoveryCalls, 3);
  });

  const refreshArtist = 'UC1234567890123456789012';
  const oldAlbum = MusicCollection(id: 'PLold', title: 'Old album');
  final homeRetry = find.widgetWithText(SnackBarAction, 'Retry');

  Future<void> openHomeForRefresh(WidgetTester tester,
      {int artists = 1}) async {
    for (final id
        in [refreshArtist, 'UC2234567890123456789012'].take(artists)) {
      await tester.runAsync(() => library.save(MusicLibraryEntry(
          kind: MusicLibraryKind.artist, id: id, title: 'Saved artist')));
      catalog.artistReleases[id] =
          const MusicArtistReleases(releases: [oldAlbum]);
    }
    catalog.holdDiscovery = true;
    await show(tester, settle: false);
    await finishDiscovery(tester, [cachedDiscovery]);
    if (artists > 0) await finishDiscovery(tester, [artistSong]);
    await tester.pumpAndSettle();
  }

  testWidgets('Home pull offers one Retry after both shelves fail',
      (tester) async {
    await openHomeForRefresh(tester);
    final releases = Completer<MusicArtistReleases>();
    catalog.loadReleases = (_) => releases.future;
    await pullHome(tester);
    catalog.discoveries.last.completeError(TimeoutException('songs'));
    await tester.pump();
    await tester.pump();
    expect(catalog.artistReleaseRequests, hasLength(2));
    expect(homeRetry, findsNothing);
    final home = tester.state<MusicHomePageState>(find.byType(MusicHomePage));
    final joined = home.refresh();
    expect(catalog.discoveryCalls, 3);
    releases.completeError(TimeoutException('releases'));
    await tester.pumpAndSettle();
    await joined;
    expect(find.text(cachedDiscovery.title), findsOneWidget);
    expect(find.text(oldAlbum.title), findsOneWidget);
    expect(homeRetry, findsOneWidget);

    catalog.loadReleases = null;
    await tester.tap(homeRetry);
    await tester.pump();
    expect(catalog.discoveryCalls, 4);
    await finishDiscovery(tester, [updatedDiscovery]);
    await tester.pumpAndSettle();
    expect(catalog.artistReleaseRequests, hasLength(3));
    expect(find.text(updatedDiscovery.title), findsOneWidget);
    expect(homeRetry, findsNothing);
  });

  for (final scenario in [
    'songs succeed',
    'one artist succeeds',
    'no artists',
    'release cooldown',
    'hidden Home',
    'changed artist',
  ]) {
    testWidgets('Home pull skips combined Retry for $scenario', (tester) async {
      await openHomeForRefresh(tester,
          artists: switch (scenario) {
            'one artist succeeds' => 2,
            'no artists' => 0,
            _ => 1,
          });
      final releases = Completer<MusicArtistReleases>();
      catalog.loadReleases = (id) => id == refreshArtist
          ? releases.future
          : Future.value(const MusicArtistReleases(releases: [oldAlbum]));
      await pullHome(tester);
      if (scenario == 'songs succeed') {
        await finishDiscovery(tester, [updatedDiscovery]);
      } else {
        catalog.discoveries.last.completeError(TimeoutException('songs'));
        await tester.pump();
      }
      if (scenario == 'hidden Home') {
        await show(tester, active: false, settle: false);
      } else if (scenario == 'changed artist') {
        final choice = artistChip('Saved artist');
        await tester.ensureVisible(choice);
        await tester.tap(choice);
        await tester.pump();
        expect(tester.widget<ChoiceChip>(choice).selected, isTrue);
      }
      if (scenario != 'no artists') {
        releases.completeError(scenario == 'release cooldown'
            ? InvidiousServiceError('Limited', statusCode: 429)
            : TimeoutException('releases'));
      }
      await tester.pumpAndSettle();
      expect(homeRetry, findsNothing);
      if (scenario == 'one artist succeeds') {
        expect(catalog.artistReleaseRequests, hasLength(4));
      }
    });
  }

  testWidgets('Home pull retires Retry when Home is hidden', (tester) async {
    await openHomeForRefresh(tester);
    catalog.loadReleases = (_) async => throw TimeoutException('releases');
    await pullHome(tester);
    catalog.discoveries.last.completeError(TimeoutException('songs'));
    await tester.pumpAndSettle();
    final retry = tester.widget<SnackBarAction>(homeRetry);
    await show(tester, active: false);
    expect(homeRetry, findsNothing);
    await show(tester);
    final before = catalog.discoveryCalls;
    retry.onPressed();
    await tester.pump();
    expect(catalog.discoveryCalls, before);
  });

  testWidgets('Home pull waits for a different seed then refreshes its own',
      (tester) async {
    const refreshed = MusicTrack(
        videoId: 'discover002', title: 'Refreshed general recording');
    await tester.runAsync(() => library.save(_saved));
    catalog.holdDiscovery = true;
    await show(tester, settle: false);
    await finishDiscovery(tester, [_discovered]);
    expect(catalog.discoveryArtists, [null, 'Saved artist']);

    await pullHome(tester);
    expect(catalog.discoveryArtists, [null, 'Saved artist']);
    expect(find.text(_discovered.title), findsOneWidget);
    expect(catalog.chartRequests, hasLength(1));

    await finishDiscovery(tester, [artistSong]);
    expect(catalog.discoveryArtists, [null, 'Saved artist', null]);
    expect(find.text(_discovered.title), findsOneWidget);
    expect(catalog.chartRequests, hasLength(1));

    await finishDiscovery(tester, [refreshed]);
    await tester.pumpAndSettle();
    final allMusic = artistChip('All music');
    expect(tester.widget<ChoiceChip>(allMusic).selected, isTrue);
    expect(find.text(refreshed.title), findsOneWidget);
    expect(find.text(_discovered.title), findsNothing);
    expect(catalog.chartRequests, hasLength(1));
  });

  testWidgets('Home pull joins active work and keeps the selected artist',
      (tester) async {
    const refreshed =
        MusicTrack(videoId: 'artist00002', title: 'Refreshed artist recording');
    const oldRelease = MusicCollection(id: 'PLold', title: 'Old release');
    const newRelease = MusicCollection(id: 'PLnew', title: 'New release');
    final artistId = 'UC${'a' * 22}';
    await tester.runAsync(() async {
      await library.save(_saved);
      await library.save(MusicLibraryEntry(
          kind: MusicLibraryKind.artist, id: artistId, title: 'Saved artist'));
    });
    catalog.holdDiscovery = true;
    catalog.chartTracks = List.generate(
        10,
        (index) =>
            MusicTrack(videoId: 'chart00000$index', title: 'Chart $index'));
    catalog.artistReleases[artistId] =
        const MusicArtistReleases(releases: [oldRelease]);
    await show(tester, settle: false);
    await finishDiscovery(tester, [_discovered]);
    await finishDiscovery(tester, [artistSong]);
    await tester.pumpAndSettle();
    final choice = artistChip('Saved artist');
    await tester.ensureVisible(choice);
    await tester.tap(choice);
    await tester.pumpAndSettle();
    expect(tester.widget<ChoiceChip>(choice).selected, isTrue);
    expect(find.text(artistSong.title), findsOneWidget);
    expect(catalog.discoveryArtists, [null, 'Saved artist']);
    final discoveryRefresh =
        find.byKey(const ValueKey('music-discovery-refresh'));
    await tester.ensureVisible(discoveryRefresh);
    await tester.tap(discoveryRefresh);
    await tester.pump();
    homePosition(tester).jumpTo(0);
    await tester.pump();
    await pullHome(tester);
    expect(catalog.discoveryArtists, [null, 'Saved artist', 'Saved artist']);
    expect(catalog.chartRequests, hasLength(1));
    expect(find.text(artistSong.title), findsOneWidget);
    expect(find.text(oldRelease.title), findsOneWidget);

    catalog.artistReleases[artistId] =
        const MusicArtistReleases(releases: [newRelease]);
    await finishDiscovery(tester, [refreshed]);
    await tester.pumpAndSettle();
    expect(catalog.chartRequests, hasLength(1));
    expect(catalog.artistReleaseRequests, [artistId, artistId]);
    expect(tester.widget<ChoiceChip>(choice).selected, isTrue);
    expect(find.text(refreshed.title), findsOneWidget);
    expect(find.text(artistSong.title), findsNothing);

    await pullHome(tester);
    expect(catalog.discoveryArtists,
        [null, 'Saved artist', 'Saved artist', 'Saved artist']);
    expect(find.text(refreshed.title), findsOneWidget);
    catalog.discoveries.last.completeError(InvidiousServiceError(
        'Too many requests',
        statusCode: 429,
        retryAfter: const Duration(minutes: 1)));
    await tester.pumpAndSettle();
    expect(find.text(refreshed.title), findsOneWidget);
    expect(tester.widget<ChoiceChip>(choice).selected, isTrue);
    expect(find.text('New chart song'), findsNothing);
    expect(find.text(newRelease.title), findsOneWidget);
    expect(homeRetry, findsNothing);
    await pullHome(tester);
    await tester.pumpAndSettle();
    expect(catalog.discoveryCalls, 4);
    expect(catalog.chartRequests, hasLength(1));
    expect(catalog.artistReleaseRequests, [artistId, artistId]);

    final allMusic = artistChip('All music');
    await tester.ensureVisible(allMusic);
    await tester.tap(allMusic);
    await tester.pumpAndSettle();
    expect(find.text(_discovered.title), findsOneWidget);
    expect(catalog.discoveryCalls, 4);
  });

  testWidgets('Home prepares at most three distinct saved artists in sequence',
      (tester) async {
    await tester.runAsync(() async {
      for (final artist in ['First', 'Second', 'Third', 'Fourth']) {
        await library.save(MusicLibraryEntry(
            kind: MusicLibraryKind.song,
            id: artist,
            title: '$artist recording',
            subtitle: artist));
      }
      await library.save(const MusicLibraryEntry(
          kind: MusicLibraryKind.artist,
          id: 'UCsavedchannel',
          title: 'FOURTH'));
    });
    catalog.holdDiscovery = true;
    await show(tester, settle: false);
    expect(catalog.discoveryArtists, [null]);
    expect(discoverShortcut, findsOneWidget);
    expect(artistChip('FOURTH'), findsNothing);

    await finishDiscovery(tester, [_discovered]);
    expect(catalog.discoveryArtists, [null, 'FOURTH']);
    expect(discoverShortcut, findsOneWidget);
    expect(artistChip('FOURTH'), findsNothing);
    await finishDiscovery(tester, [artistSong]);
    expect(catalog.discoveryArtists, [null, 'FOURTH', 'Third']);
    expect(artistChip('FOURTH'), findsOneWidget);
    expect(artistChip('Third'), findsNothing);

    await tester.ensureVisible(artistChip('FOURTH'));
    await tester.tap(artistChip('FOURTH'));
    await tester.pump();
    expect(find.text(artistSong.title), findsOneWidget);
    expect(find.text(_discovered.title), findsNothing);
    expect(catalog.discoveryArtists, [null, 'FOURTH', 'Third']);
    expect(find.byKey(const ValueKey('music-discovery-loading')), findsNothing);
    await tester.tap(artistChip('All music'));
    await tester.pump();
    expect(find.text(_discovered.title), findsOneWidget);

    await finishDiscovery(tester, []);
    expect(catalog.discoveryArtists, [null, 'FOURTH', 'Third', 'Second']);
    expect(artistChip('Third'), findsNothing);
    expect(artistChip('Second'), findsNothing);
    await finishDiscovery(tester, [
      const MusicTrack(videoId: 'second00001', title: 'Second artist song')
    ]);
    expect(artistChip('Second'), findsOneWidget);
    expect(artistChip('First'), findsNothing);
    await tester.ensureVisible(artistChip('Second'));
    await tester.tap(artistChip('Second'));
    await tester.pumpAndSettle();
    expect(find.text('Second artist song'), findsOneWidget);
    expect(catalog.discoveryArtists, [null, 'FOURTH', 'Third', 'Second']);
    expect(router.pushed, isNull);
  });

  testWidgets('Discover opens a ready artist when general discovery is empty',
      (tester) async {
    await tester.runAsync(() => library.save(_saved));
    catalog.holdDiscovery = true;
    await show(tester, settle: false);
    await finishDiscovery(tester, []);
    expect(catalog.discoveryArtists, [null, 'Saved artist']);
    expect(discoverShortcut, findsOneWidget);
    expect(artistChip('Saved artist'), findsNothing);
    await finishDiscovery(tester, [artistSong]);
    expect(discoverShortcut, findsOneWidget);
    await tester.ensureVisible(discoverShortcut);
    await tester.tap(discoverShortcut);
    await tester.pumpAndSettle();
    expect(find.text(artistSong.title), findsOneWidget);
    expect(catalog.discoveryArtists, [null, 'Saved artist']);
  });

  testWidgets('returning Home resumes artist preparation from the ready cache',
      (tester) async {
    await tester.runAsync(() async {
      await library.save(const MusicLibraryEntry(
          kind: MusicLibraryKind.artist, id: 'UColderartist', title: 'Older'));
      await library.save(_saved);
    });
    catalog.holdDiscovery = true;
    await show(tester, settle: false);
    await finishDiscovery(tester, [_discovered]);
    await finishDiscovery(tester, [artistSong]);
    expect(catalog.discoveryArtists, [null, 'Saved artist', 'Older']);
    final pending = catalog.discoveries.last;
    final current = catalog.discoveryGuards.last!;

    await show(tester, active: false);
    expect(current(), isFalse);
    pending.complete([
      const MusicTrack(videoId: 'stale000001', title: 'Covered recommendation')
    ]);
    await tester.pumpAndSettle();
    expect(catalog.discoveryArtists, [null, 'Saved artist', 'Older']);
    await show(tester, settle: false);
    expect(catalog.discoveryArtists, [null, 'Saved artist', 'Older', 'Older']);
    expect(find.text(_discovered.title), findsOneWidget);
    expect(artistChip('Saved artist'), findsOneWidget);
    expect(artistChip('Older'), findsNothing);
    await finishDiscovery(tester, []);
    expect(find.text('Covered recommendation'), findsNothing);
  });

  testWidgets(
      'instance cooldown stops automatic artist batches until a permitted retry',
      (tester) async {
    await tester.runAsync(() => library.save(_saved));
    catalog.holdDiscovery = true;
    await show(tester, settle: false);
    catalog.discoveries.single.completeError(InvidiousServiceError(
        'Too many requests',
        statusCode: 429,
        retryAfter: const Duration(minutes: 1)));
    await tester.pumpAndSettle();
    final retry = find.byKey(const ValueKey('music-discovery-retry'));
    expect(tester.widget<FilledButton>(retry).onPressed, isNull);
    expect(discoverShortcut, findsOneWidget);
    expect(catalog.discoveryArtists, [null]);
    await show(tester, active: false);
    await show(tester);
    await tester.pump(const Duration(seconds: 30));
    expect(tester.widget<FilledButton>(retry).onPressed, isNull);
    expect(catalog.discoveryArtists, [null]);
    await tester.pump(const Duration(seconds: 31));
    expect(tester.widget<FilledButton>(retry).onPressed, isNotNull);
    expect(catalog.discoveryArtists, [null]);
    await tester.ensureVisible(retry);
    await tester.tap(retry);
    await tester.pump();
    expect(catalog.discoveryArtists, [null, null]);
    await finishDiscovery(tester, [_discovered]);
    expect(catalog.discoveryArtists, [null, null, 'Saved artist']);
    await finishDiscovery(tester, [artistSong]);
    await tester.pumpAndSettle();
    expect(artistChip('Saved artist'), findsOneWidget);
  });

  testWidgets(
      'a partial response preserves verified songs during an instance cooldown',
      (tester) async {
    await tester.runAsync(() => library.save(_saved));
    catalog.holdDiscovery = true;
    await show(tester, settle: false);
    catalog.discoveryFailures.single!(InvidiousServiceError('Too many requests',
        statusCode: 429, retryAfter: const Duration(minutes: 1)));
    await finishDiscovery(tester, [_discovered]);
    expect(find.text(_discovered.title), findsOneWidget);
    expect(discoverShortcut, findsOneWidget);
    expect(catalog.discoveryArtists, [null]);
    await show(tester, active: false);
    await show(tester);
    expect(find.text(_discovered.title), findsOneWidget);
    expect(artistChip('Saved artist'), findsNothing);
    expect(catalog.discoveryArtists, [null]);
    await tester.pump(const Duration(minutes: 1));
    expect(catalog.discoveryArtists, [null]);
  });

  testWidgets('a failed artist stays hidden and can be prepared on retry',
      (tester) async {
    await tester.runAsync(() => library.save(_saved));
    catalog.holdDiscovery = true;
    await show(tester, settle: false);
    await finishDiscovery(tester, []);
    catalog.discoveries.last.completeError(StateError('Unavailable'));
    await tester.pumpAndSettle();
    expect(catalog.discoveryArtists, [null, 'Saved artist']);
    expect(discoverShortcut, findsOneWidget);
    expect(artistChip('Saved artist'), findsNothing);
    final retry = find.byKey(const ValueKey('music-discovery-retry'));
    await tester.ensureVisible(retry);
    await tester.tap(retry);
    await tester.pump();
    expect(catalog.discoveryArtists, [null, 'Saved artist', 'Saved artist']);
    await finishDiscovery(tester, [artistSong]);
    expect(discoverShortcut, findsOneWidget);
    expect(artistChip('Saved artist'), findsOneWidget);
    final shelf = find.byKey(const ValueKey('music-discovery-songs'));
    await tester.ensureVisible(shelf);
    await tester.pumpAndSettle();
    expect(find.descendant(of: shelf, matching: find.text(artistSong.title)),
        findsOneWidget);
  });

  testWidgets('hidden discovery has a reveal and keeps its loaded selection',
      (tester) async {
    await tester.runAsync(installCommunityMusicFilters);
    catalog.holdDiscovery = true;
    await show(tester, settle: false);
    catalog.discoveries.single.complete([
      const MusicTrack(
          videoId: 'discover001',
          title: 'Discovered recording',
          uploaderChannelId: musicListedUploader),
    ]);
    await tester.pumpAndSettle();

    expect(find.byKey(const ValueKey('music-discovery-discover001')),
        findsNothing);
    expect(discoverShortcut, findsOneWidget);
    expect(find.byKey(const ValueKey('music-discovery-empty')), findsNothing);
    final toggle = find.textContaining('Show hidden results');
    await tester.ensureVisible(toggle);
    await tester.pumpAndSettle();
    await tester.tap(toggle);
    await tester.pumpAndSettle();
    expect(find.byKey(const ValueKey('music-discovery-discover001')),
        findsOneWidget);
    final badge = find.text('AI');
    expect(badge, findsOneWidget);
    await tester.ensureVisible(badge);
    await tester.pumpAndSettle();
    await tester.tap(badge);
    await tester.pumpAndSettle();
    expect(find.text('Listed by Flow AI music'), findsOneWidget);
    expect(catalog.discoveryCalls, 1);
  });

  testWidgets('discovery waits for Home visibility and retains its selection',
      (tester) async {
    catalog.holdDiscovery = true;
    await show(tester, active: false);
    expect(catalog.discoveryCalls, 0);
    await show(tester, settle: false);
    expect(catalog.discoveryCalls, 1);
    catalog.discoveries.single.complete([_discovered]);
    await tester.pumpAndSettle();
    await show(tester, active: false);
    await show(tester);
    expect(find.text('Discovered recording'), findsOneWidget);
    expect(catalog.discoveryCalls, 1);
  });

  testWidgets(
      'backgrounded discovery cancels pending work and retains ready songs',
      (tester) async {
    final binding = tester.binding;
    final initialLifecycle = binding.lifecycleState;
    addTearDown(() => binding.handleAppLifecycleStateChanged(
        initialLifecycle ?? AppLifecycleState.resumed));
    binding.handleAppLifecycleStateChanged(AppLifecycleState.inactive);
    catalog.holdDiscovery = true;
    await show(tester);
    expect(find.byType(MusicHomePage), findsOneWidget);
    expect(catalog.discoveryCalls, 0);

    binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
    await tester.pump();
    await tester.pump();
    expect(catalog.discoveryCalls, 1);
    final current = catalog.discoveryGuards.single!;
    expect(current(), isTrue);
    binding.handleAppLifecycleStateChanged(AppLifecycleState.paused);
    expect(current(), isFalse);

    binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
    expect(current(), isFalse);
    await tester.pump();
    await tester.pump();
    expect(catalog.discoveryCalls, 2);
    catalog.discoveries.first.complete([
      const MusicTrack(videoId: 'stale000001', title: 'Stale recommendation')
    ]);
    catalog.discoveries.last.complete([_discovered]);
    await tester.pumpAndSettle();
    expect(find.text('Stale recommendation'), findsNothing);
    expect(find.text('Discovered recording'), findsOneWidget);

    binding.handleAppLifecycleStateChanged(AppLifecycleState.paused);
    binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
    await tester.pumpAndSettle();
    expect(catalog.discoveryCalls, 2);
    expect(find.text('Discovered recording'), findsOneWidget);
  });

  testWidgets('full audio player suspends discovery until Home is uncovered',
      (tester) async {
    catalog.holdDiscovery = true;
    await show(tester, settle: false);
    final firstRequest = catalog.discoveries.single;
    final current = catalog.discoveryGuards.single!;
    expect(current(), isTrue);

    player.setAudioPlayer(minimized: false);
    await tester.pump();
    expect(current(), isFalse);
    firstRequest.complete([
      const MusicTrack(videoId: 'stale000001', title: 'Covered recommendation')
    ]);
    await tester.pumpAndSettle();
    expect(catalog.discoveryCalls, 1);
    expect(find.text('Covered recommendation'), findsNothing);

    player.setAudioPlayer(minimized: true);
    await tester.pump();
    await tester.pump();
    expect(catalog.discoveryCalls, 2);
    catalog.discoveries.last.complete([_discovered]);
    await tester.pumpAndSettle();
    expect(find.text('Discovered recording'), findsOneWidget);

    player.setAudioPlayer(minimized: false);
    await tester.pumpAndSettle();
    player.setAudioPlayer(minimized: true);
    await tester.pumpAndSettle();
    expect(catalog.discoveryCalls, 2);
    expect(find.text('Discovered recording'), findsOneWidget);
  });

  testWidgets('discovery starts once a usable server session is available',
      (tester) async {
    final server = app.state.server;
    await app.change(tester, app.state.copyWith(server: null));
    catalog.holdDiscovery = true;
    await show(tester);
    expect(catalog.discoveryCalls, 0);

    await app.change(tester,
        app.state.copyWith(server: server, sessionRecoveryRequired: true));
    await tester.pumpAndSettle();
    expect(catalog.discoveryCalls, 0);

    await app.change(
        tester, app.state.copyWith(sessionRecoveryRequired: false));
    await tester.pump();
    await tester.pump();
    expect(catalog.discoveryCalls, 1);
    catalog.discoveries.single.complete([_discovered]);
    await tester.pumpAndSettle();
    expect(find.text('Discovered recording'), findsOneWidget);
  });

  testWidgets('hiding Home cancels an initial batch before more lookups',
      (tester) async {
    catalog.holdDiscovery = true;
    await show(tester, settle: false);
    final original = catalog.discoveries.single;
    final current = catalog.discoveryGuards.single!;
    await show(tester, active: false);
    expect(current(), isFalse);
    original.complete([_discovered]);
    await tester.pumpAndSettle();
    expect(find.text('Discovered recording'), findsNothing);
    expect(catalog.discoveryCalls, 1);
    await show(tester, settle: false);
    expect(catalog.discoveryCalls, 2);
    catalog.discoveries.last.complete([_discovered]);
    await tester.pumpAndSettle();
    expect(find.text('Discovered recording'), findsOneWidget);
  });

  testWidgets('hiding Home during refresh preserves its earlier selection',
      (tester) async {
    catalog.holdDiscovery = true;
    await show(tester, settle: false);
    catalog.discoveries.single.complete([_discovered]);
    await tester.pumpAndSettle();
    final refresh = find.byKey(const ValueKey('music-discovery-refresh'));
    await tester.ensureVisible(refresh);
    await tester.pumpAndSettle();
    await tester.tap(refresh);
    await tester.pump();
    final current = catalog.discoveryGuards.last!;
    await show(tester, active: false);
    expect(current(), isFalse);
    catalog.discoveries.last.complete([]);
    await tester.pumpAndSettle();
    await show(tester);
    expect(find.text('Discovered recording'), findsOneWidget);
    expect(catalog.discoveryCalls, 2);
    expect(find.byKey(const ValueKey('music-discovery-loading')), findsNothing);
  });

  for (final connection in ['HTTPS', 'onion', 'SOCKS']) {
    testWidgets('$connection discovery starts on entering Home',
        (tester) async {
      if (connection == 'onion') {
        const onion = Server(url: 'http://musicexample.onion');
        await app.change(tester, app.state.copyWith(server: onion));
        // Unlisted legacy metadata requires the actual selected account.
        await tester.runAsync(() => db.useServer(onion));
      } else if (connection == 'SOCKS') {
        await NetworkProxy.instance.initialize(
            saved: '{"enabled":true,"host":"127.0.0.1","port":9050}',
            configureNative: false);
      }
      catalog.holdDiscovery = true;
      await show(tester, settle: false);
      expect(catalog.discoveryCalls, 1);
      expect(find.byKey(const ValueKey('music-discovery-load')), findsNothing);
      expect(find.byKey(const ValueKey('music-discovery-loading')),
          findsOneWidget);
      catalog.discoveries.single.complete([_discovered]);
      await tester.pumpAndSettle();
      expect(find.text('Discovered recording'), findsOneWidget);
    });
  }

  testWidgets('failed refresh retains only the current selection with a notice',
      (tester) async {
    catalog.holdDiscovery = true;
    await show(tester, settle: false);
    catalog.discoveries.single.complete([_discovered]);
    await tester.pumpAndSettle();
    final refresh = find.byKey(const ValueKey('music-discovery-refresh'));
    await tester.ensureVisible(refresh);
    await tester.pumpAndSettle();
    await tester.tap(refresh);
    await tester.pump();
    expect(tester.widget<IconButton>(refresh).onPressed, isNull);
    expect(find.text('Discovered recording'), findsOneWidget);
    catalog.discoveries.last
        .completeError(const MusicCatalogException('Unavailable'));
    await tester.pumpAndSettle();
    expect(find.text('Discovered recording'), findsOneWidget);
    expect(
        find.text(
            'Could not refresh. Showing the previously loaded selection.'),
        findsOneWidget);
    expect(tester.widget<IconButton>(refresh).onPressed, isNotNull);
    expect(catalog.discoveryCalls, 2);
  });

  testWidgets(
      'incomplete Music metadata in opening checks keeps the preview grid',
      (tester) async {
    final previous = service;
    final details = _IncompleteMusicDetails();
    service = details;
    addTearDown(() => service = previous);
    final primary =
        (await tester.runAsync(() => db.getCurrentlySelectedServer()))!;
    final proof = MusicRecommendationPlayability.installForTesting(db,
        primary: primary, preflight: null, clock: tester.binding.clock.now);
    final replacement = gridSongs(20, 18);
    for (final track in replacement) {
      proof.recordPlayback(track.toVideo(), BackendPlayback(primary),
          MusicPlayabilityOutcome.played);
    }
    catalog.holdDiscovery = true;
    await show(tester, settle: false);
    await finishDiscovery(tester, gridSongs(0, 18));
    await tester.pumpAndSettle();
    final reads = details.reads;
    expect(reads, inInclusiveRange(3, 4));
    final warning =
        AppLocalizations.of(tester.element(find.byType(MusicHomePage)))!
            .musicDiscoverIncomplete;
    expect(find.text(warning), findsOneWidget);
    await tester.pump(const Duration(seconds: 30));
    expect(details.reads, reads);
    expect(find.text('Grid song 0'), findsOneWidget);
    expect(find.text('Grid song 8'), findsOneWidget);
    final retry = find.byKey(const ValueKey('music-discovery-retry'));
    await tester.ensureVisible(retry);
    await tester.pumpAndSettle();
    await tester.tap(retry);
    await tester.pump();
    expect(catalog.discoveryCalls, 2);
    expect(find.text('Grid song 0'), findsOneWidget);
    await tester.pump(const Duration(seconds: 1));
    await finishDiscovery(tester, replacement);
    await tester.pumpAndSettle();
    expect(find.text('Grid song 20'), findsOneWidget);
    expect(find.text('Grid song 0'), findsNothing);
    expect(find.text(warning), findsNothing);
    expect(details.reads, reads);
    await tester.pumpWidget(const SizedBox.shrink());
  });

  for (final state in ['empty', 'previews', 'refresh']) {
    testWidgets('incomplete Music metadata waits for Retry with $state',
        (tester) async {
      catalog.holdDiscovery = true;
      await show(tester, settle: false);
      if (state == 'refresh') {
        await finishDiscovery(tester, [_discovered]);
        await tester.pumpAndSettle();
        final refresh = find.byKey(const ValueKey('music-discovery-refresh'));
        await tester.ensureVisible(refresh);
        await tester.tap(refresh);
        await tester.pump();
      }
      final error = MusicDiscoveryIncomplete();
      if (state == 'empty') {
        catalog.discoveries.single.completeError(error);
      } else {
        final previews = gridSongs(0, 1);
        catalog.discoveryPartials.last!(previews);
        catalog.discoveryFailures.last!(error);
        await finishDiscovery(tester, previews);
      }
      await tester.pumpAndSettle();
      final locals =
          AppLocalizations.of(tester.element(find.byType(MusicHomePage)))!;
      final warning = find.text(locals.musicDiscoverIncomplete);
      final retry = find.byKey(const ValueKey('music-discovery-retry'));
      expect(warning, findsOneWidget);
      expect(find.text(locals.musicDiscoverHint), findsNothing);
      expect(find.byType(MusicInstanceSettingsButton), findsOneWidget);
      expect(find.byKey(const ValueKey('music-discovery-empty')), findsNothing);
      expect(find.byKey(const ValueKey('music-discovery-browse-offline')),
          findsNothing);
      final kept =
          find.text(state == 'refresh' ? _discovered.title : 'Grid song 0');
      if (state != 'empty') expect(kept, findsOneWidget);
      final before = state == 'refresh' ? 2 : 1;
      await tester.pump(const Duration(seconds: 30));
      expect(catalog.discoveryCalls, before);
      await tester.ensureVisible(retry);
      await tester.pumpAndSettle();
      await tester.tap(retry);
      await tester.pump();
      expect(catalog.discoveryCalls, before + 1);
      if (state != 'empty') expect(kept, findsOneWidget);
      await finishDiscovery(tester, gridSongs(10, 18));
      await tester.pumpAndSettle();
      expect(find.text('Grid song 10'), findsOneWidget);
      expect(warning, findsNothing);
      expect(find.text(locals.musicDiscoverHint), findsOneWidget);
      expect(find.byType(MusicInstanceSettingsButton), findsNothing);
      expect(retry, findsNothing);
    });
  }

  testWidgets(
      'incomplete Music metadata retries the same continuation with previews',
      (tester) async {
    catalog.holdDiscovery = true;
    final preview = gridSongs(7, 1);
    catalog.more = (page, publish) async {
      if (catalog.morePages.length > 1) return gridSongs(8, 10);
      publish(preview);
      catalog.moreFailure(MusicDiscoveryIncomplete());
      return preview;
    };
    await show(tester, settle: false);
    await finishDiscovery(tester, gridSongs(0, 7));
    await tester.pumpAndSettle();
    expect(catalog.morePages, [2]);
    expect(find.text('Grid song 0'), findsOneWidget);
    expect(find.text('Grid song 7'), findsOneWidget);
    final retry = find.byKey(const ValueKey('music-discovery-retry'));
    await tester.ensureVisible(retry);
    await tester.pumpAndSettle();
    await tester.tap(retry);
    await tester.pumpAndSettle();
    expect(catalog.discoveryCalls, 1);
    expect(catalog.morePages, [2, 2]);
    expect(catalog.moreExclusions.last, contains(preview.single.videoId));
    expect(find.text('Grid song 7'), findsOneWidget);
    expect(find.text('Grid song 8'), findsOneWidget);
    expect(retry, findsNothing);
  });

  testWidgets('failed initial discovery has an explicit retry without looping',
      (tester) async {
    catalog.holdDiscovery = true;
    await show(tester, settle: false);
    catalog.discoveries.single
        .completeError(const MusicCatalogException('Unavailable'));
    await tester.pumpAndSettle();
    await show(tester);
    expect(catalog.discoveryCalls, 1);
    expect(find.byKey(const ValueKey('music-discovery-loading')), findsNothing);
    expect(
        find.byKey(const ValueKey('music-discovery-failure')), findsOneWidget);
    expect(find.byKey(const ValueKey('music-discovery-browse-offline')),
        findsNothing);
    final retry = find.byKey(const ValueKey('music-discovery-retry'));
    await tester.ensureVisible(retry);
    await tester.pumpAndSettle();
    await tester.tap(retry);
    await tester.pump();
    catalog.discoveries.last.complete([_discovered]);
    await tester.pumpAndSettle();
    expect(find.text('Discovered recording'), findsOneWidget);
    expect(find.byKey(const ValueKey('music-discovery-failure')), findsNothing);
    expect(catalog.discoveryCalls, 2);
  });

  testWidgets(
      'offline browsing returns to the failed Discovery scroll position',
      (tester) async {
    catalog.holdDiscovery = true;
    catalog.useGenreTracks = true;
    tester.view.physicalSize = const Size(390, 500);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    await show(tester, settle: false);
    catalog.discoveries.single
        .completeError(const SocketException('Network is unreachable'));
    await tester.pumpAndSettle();

    final home = find.byType(MusicHomePage);
    final homeState = tester.state(home);
    final scroll = tester
        .widget<SingleChildScrollView>(
            find.byKey(const PageStorageKey('music-home')))
        .controller!;
    final retry = find.byKey(const ValueKey('music-discovery-retry'));
    final browse = find.byKey(const ValueKey('music-discovery-browse-offline'));
    expect(retry, findsOneWidget);
    expect(browse, findsOneWidget);
    await tester.ensureVisible(browse);
    await tester.pumpAndSettle();
    final offset = scroll.offset;
    expect(offset, greaterThan(0));
    await tester.tap(browse);
    await tester.pumpAndSettle();
    expect(find.text('Offline music'), findsOneWidget);
    expect(home, findsNothing);

    await tester.binding.handlePopRoute();
    await tester.pumpAndSettle();
    expect(tester.state(home), same(homeState));
    expect(scroll.offset, offset);
    expect(retry, findsOneWidget);
    expect(browse, findsOneWidget);
    expect(catalog.discoveryCalls, 1);
  });

  testWidgets('offline browsing retains the selected Discovery artist',
      (tester) async {
    await tester.runAsync(() => library.save(_saved));
    catalog.holdDiscovery = true;
    await show(tester, settle: false);
    await finishDiscovery(tester, [_discovered]);
    await finishDiscovery(tester, [artistSong]);
    await tester.pumpAndSettle();

    final artist = artistChip('Saved artist');
    await tester.ensureVisible(artist);
    await tester.tap(artist);
    await tester.pumpAndSettle();
    final refresh = find.byKey(const ValueKey('music-discovery-refresh'));
    await tester.ensureVisible(refresh);
    await tester.tap(refresh);
    await tester.pump();
    catalog.discoveries.last.completeError(TimeoutException('Connection lost'));
    await tester.pumpAndSettle();

    final browse = find.byKey(const ValueKey('music-discovery-browse-offline'));
    await tester.ensureVisible(browse);
    await tester.tap(browse);
    await tester.pumpAndSettle();
    await tester.binding.handlePopRoute();
    await tester.pumpAndSettle();
    expect(tester.widget<ChoiceChip>(artist).selected, isTrue);
    expect(find.text(artistSong.title), findsOneWidget);
    expect(catalog.discoveryArtists, [null, 'Saved artist', 'Saved artist']);
  });

  for (final transition in [
    'server',
    'account',
    'backend',
    'revision',
    'loading'
  ]) {
    testWidgets('discovery rejects late results after a $transition change',
        (tester) async {
      catalog.holdDiscovery = true;
      await show(tester, settle: false);
      final original = catalog.discoveries.single;
      final current = catalog.discoveryGuards.single!;
      await app.change(
          tester,
          switch (transition) {
            'server' => app.state
                .copyWith(server: const Server(url: 'https://other.example')),
            'account' => app.state.copyWith(
                server: app.state.server!.copyWith(id: 'another-account')),
            'backend' => app.state.copyWith(
                server: app.state.server!
                    .copyWith(customHeaders: {'Cookie': 'backend=second'})),
            'loading' => app.state.copyWith(globalLoading: true),
            _ => app.state.copyWith(sessionRevision: 1),
          });
      expect(current(), isFalse);
      await tester.pump();
      original.complete([_discovered]);
      await tester.pump();
      expect(find.text('Discovered recording'), findsNothing);
      expect(catalog.discoveryCalls, transition == 'loading' ? 1 : 2);
      if (transition != 'loading') {
        expect(catalog.discoveryGuards.last!(), isTrue);
        catalog.discoveries.last.complete([]);
      }
      await tester.pumpAndSettle();
      expect(catalog.trendingCalls, 0);
    });
  }

  testWidgets('country changes discard stale songs and load the new region',
      (tester) async {
    catalog.holdDiscovery = true;
    await show(tester, settle: false);
    final original = catalog.discoveries.single;
    await tester
        .runAsync(() => db.saveSetting(SettingsValue(browsingCountry, 'DE')));
    expect(catalog.discoveryGuards.single!(), isFalse);
    original.complete([_discovered]);
    await tester.pump();
    await tester.pump();
    expect(find.text('Discovered recording'), findsNothing);
    expect(catalog.discoveryCalls, 2);
    catalog.discoveries.last.complete([]);
    await tester.pumpAndSettle();
    expect(find.byKey(const ValueKey('music-discovery-loading')), findsNothing);
  });

  testWidgets('a proxy change clears discovery and refetches automatically',
      (tester) async {
    catalog.holdDiscovery = true;
    await show(tester, settle: false);
    final original = catalog.discoveries.single;
    await tester.runAsync(
        () => NetworkProxy.instance.apply(SocksProxyConfig(enabled: true)));
    expect(catalog.discoveryGuards.single!(), isFalse);
    original.complete([_discovered]);
    await tester.pump();
    await tester.pump();
    expect(find.text('Discovered recording'), findsNothing);
    expect(catalog.discoveryCalls, 2);
    catalog.discoveries.last.complete([]);
    await tester.pumpAndSettle();
    expect(find.byKey(const ValueKey('music-discovery-loading')), findsNothing);
  });

  testWidgets('returning after filter edits discards the previous selection',
      (tester) async {
    catalog.holdDiscovery = true;
    await show(tester, settle: false);
    catalog.discoveries.single.complete([_discovered]);
    await tester.pumpAndSettle();
    final stale = tester.widget<MusicCatalogCard>(
        find.byKey(const ValueKey('music-discovery-discover001')));
    await show(tester, active: false);
    await tester.runAsync(() =>
        db.saveFilter(VideoFilter(value: 'Discovered')..hideFromFeed = true));
    stale.onOpen();
    expect(router.pushed, isNull);
    await show(tester, settle: false);
    expect(find.text('Discovered recording'), findsNothing);
    expect(catalog.discoveryCalls, 2);
    catalog.discoveries.last.complete([]);
    await tester.pumpAndSettle();
    expect(find.text('Discovered recording'), findsNothing);
  });

  testWidgets('profile changes clear cached discovery and stale card actions',
      (tester) async {
    catalog.holdDiscovery = true;
    await show(tester, settle: false);
    catalog.discoveries.single.complete([_discovered]);
    await tester.pumpAndSettle();
    final card = find.byKey(const ValueKey('music-discovery-discover001'));
    final stale = tester.widget<MusicCatalogCard>(card);
    await tester.ensureVisible(card);
    await tester.longPress(card);
    await tester.pumpAndSettle();
    await tester.tap(find.text('Select song'));
    await tester.pumpAndSettle();
    expect(find.text('1 selected'), findsOneWidget);
    await switchDiscoveryProfile(tester);
    stale.onOpen();
    expect(router.pushed, isNull);
    await tester.pump();
    await tester.pump();
    expect(find.text('Discovered recording'), findsNothing);
    expect(find.byType(MusicSongSelectionBar), findsNothing);
    expect(catalog.discoveryCalls, 2);
    catalog.discoveries.last.complete([]);
    await tester.pumpAndSettle();
  });

  testWidgets('disposing Home revokes discovery before its response arrives',
      (tester) async {
    catalog.holdDiscovery = true;
    await show(tester, settle: false);
    final current = catalog.discoveryGuards.single!;
    expect(current(), isTrue);
    await tester.pumpWidget(const SizedBox());
    expect(current(), isFalse);
    catalog.discoveries.single.complete([_discovered]);
    await tester.pump();
    expect(tester.takeException(), isNull);
  });

  testWidgets('empty Home keeps Search and Library available', (tester) async {
    await show(tester);
    await tester.tap(find.byKey(const ValueKey('music-home-search')));
    await tester.tap(find.byKey(const ValueKey('music-home-library')));
    expect(searches, 1);
    expect(libraryVisits, 1);
    await tester.tap(find.byKey(const ValueKey('music-home-saved-library')));
    await tester.pumpAndSettle();
    expect(find.byType(MusicLibraryPage), findsOneWidget);
    expect(libraryVisits, 1);
  });

  testWidgets('Liked Songs opens only the active profile’s local collection',
      (tester) async {
    await tester.runAsync(() => library.setSongLiked(_saved, liked: true));
    await show(tester);
    final shortcut = find.byKey(const ValueKey('music-home-likedSongs'));
    final song =
        find.byKey(const ValueKey('music-automatic-track-savedmusic1'));
    final homeRequests = (catalog.discoveryCalls, catalog.chartRequests.length);

    await tester.tap(shortcut);
    await tester.pumpAndSettle();
    expect(find.widgetWithText(AppBar, 'Liked songs'), findsOneWidget);
    expect(song, findsOneWidget);
    expect(libraryVisits, 0);
    expect(
        (catalog.discoveryCalls, catalog.chartRequests.length), homeRequests);
    expect(catalog.searchCalls, 0);

    final next = (await tester.runAsync(() => db.createProfile('Second')))!;
    await tester.runAsync(() => db.useProfile(next.id));
    await app.change(tester, app.state.copyWith(profileId: next.id));
    await tester.pumpAndSettle();
    expect(song, findsNothing);
    expect(find.text('This source is no longer available.'), findsOneWidget);

    await tester.pageBack();
    await tester.pumpAndSettle();
    await tester.tap(shortcut);
    await tester.pumpAndSettle();
    expect(find.widgetWithText(AppBar, 'Liked songs'), findsOneWidget);
    expect(song, findsNothing);
    expect(find.text('No playable songs in this collection.'), findsOneWidget);
  });

  testWidgets(
      'saving the last prepared artist song removes its discovery choice',
      (tester) async {
    await tester.runAsync(() => library.save(_saved));
    catalog.holdDiscovery = true;
    await show(tester, settle: false);
    await finishDiscovery(tester, [_discovered]);
    await finishDiscovery(tester, [artistSong]);
    final choice = artistChip('Saved artist');
    await tester.ensureVisible(choice);
    await tester.tap(choice);
    await tester.pumpAndSettle();
    final card = find.byKey(ValueKey('music-discovery-${artistSong.videoId}'));
    final previousCard = tester.widget<MusicCatalogCard>(card);

    await tester.runAsync(() => library.save(MusicLibraryEntry(
        kind: MusicLibraryKind.song,
        id: artistSong.videoId,
        title: artistSong.title,
        subtitle: _saved.subtitle)));
    previousCard.onOpen();
    expect(router.pushed, isNull);
    await tester.pumpAndSettle();
    expect(card, findsNothing);
    expect(choice, findsNothing);
    expect(find.byKey(ValueKey('music-discovery-${_discovered.videoId}')),
        findsOneWidget);
    expect(catalog.discoveryArtists, [null, 'Saved artist']);
  });

  testWidgets('removing a saved artist retires its pending and prepared songs',
      (tester) async {
    catalog.holdDiscovery = true;
    await show(tester, settle: false);
    await finishDiscovery(tester, [_discovered]);
    await tester.runAsync(() => library.save(_saved));
    await tester.pump();
    await tester.pump();
    expect(catalog.discoveryArtists, [null, 'Saved artist']);
    final pending = catalog.discoveries.last;
    final current = catalog.discoveryGuards.last!;
    await tester.runAsync(() => library.remove(_saved.kind, _saved.id));
    await tester.pump();
    expect(current(), isFalse);
    pending.complete([artistSong]);
    await tester.pumpAndSettle();
    expect(artistChip('Saved artist'), findsNothing);
    expect(find.text(artistSong.title), findsNothing);

    await tester.runAsync(() => library.save(_saved));
    await tester.pump();
    await tester.pump();
    expect(catalog.discoveryArtists, [null, 'Saved artist', 'Saved artist']);
    await finishDiscovery(tester, [artistSong]);
    await tester.ensureVisible(artistChip('Saved artist'));
    await tester.tap(artistChip('Saved artist'));
    await tester.pump();
    expect(find.text(artistSong.title), findsOneWidget);
    await tester.runAsync(() => library.remove(_saved.kind, _saved.id));
    await tester.pumpAndSettle();
    expect(artistChip('Saved artist'), findsNothing);
    expect(find.text(artistSong.title), findsNothing);
    expect(find.text(_discovered.title), findsOneWidget);
    expect(catalog.discoveryCalls, 3);
  });

  testWidgets('prepared artist songs and chip actions stay in their profile',
      (tester) async {
    await tester.runAsync(() => library.save(_saved));
    catalog.holdDiscovery = true;
    await show(tester, settle: false);
    await finishDiscovery(tester, [_discovered]);
    await finishDiscovery(tester, [artistSong]);
    final stale = tester.widget<ChoiceChip>(artistChip('Saved artist'));
    await switchDiscoveryProfile(tester);
    stale.onSelected!(true);
    await tester.pump();
    await tester.pump();
    expect(artistChip('Saved artist'), findsNothing);
    expect(find.text(artistSong.title), findsNothing);
    expect(discoverShortcut, findsOneWidget);
    expect(catalog.discoveryArtists, [null, 'Saved artist', null]);
    await finishDiscovery(tester, []);
    expect(discoverShortcut, findsOneWidget);
  });

  testWidgets(
      'every genre appears before previews finish and opens a collection',
      (tester) async {
    catalog.holdGenres = true;
    await show(tester);
    await selectFilter(tester, 'genres');
    expect(musicExploreGenres, containsAll(['rock', 'hip-hop/rap', 'country']));
    for (var index = 0; index < musicExploreGenres.length; index++) {
      expect(find.byKey(ValueKey('music-explore-$index')), findsOneWidget,
          reason: musicExploreGenres[index]);
    }
    expect(catalog.openedGenres, isEmpty);
    for (var index = 0; index < _genres.length; index++) {
      expect(catalog.genres, _genres.take(index + 1).toList());
      catalog.genreResponses.last.complete(_genreTracks(_genres[index]));
      await tester.pumpAndSettle();
      expect(find.text(_genreLabels[index]), findsOneWidget);
    }
    for (var index = 0; index < _genres.length; index++) {
      final genre = _genres[index];
      catalog.genreCollection = _genreTracks(genre);
      final tile = find.byKey(ValueKey('music-explore-$index'));
      await tester.ensureVisible(tile);
      await tester.pumpAndSettle();
      await tester.tap(tile);
      await tester.pumpAndSettle();
      expect(find.text(_genreLabels[index]), findsOneWidget);
      expect(find.text('$genre recording 1'), findsOneWidget);
      expect(find.text('$genre recording 2'), findsOneWidget);
      expect(find.byKey(const ValueKey('music-collection-load')), findsNothing);
      expect(catalog.genres, _genres);
      expect(catalog.openedGenres, _genres.take(index + 1));
      if (index == 0) {
        await tester.tap(find.byKey(const ValueKey('music-collection-play')));
        expect(player.plays.single.ids,
            _genreTracks(genre).map((s) => s.videoId).toList());
        await tester
            .tap(find.byKey(const ValueKey('music-collection-shuffle')));
        expect(player.plays.last.ids,
            unorderedEquals(_genreTracks(genre).map((s) => s.videoId)));
      }
      await tester.binding.handlePopRoute();
      await tester.pumpAndSettle();
      expect(tile, findsOneWidget);
    }
    expect(catalog.genres, _genres);
    expect(catalog.trendingCalls, 0);
    expect(catalog.searchCalls, 0);
  });

  testWidgets('a genre replaces an earlier copy and fills 50 playable slots',
      (tester) async {
    final gate = catalog.finishGenreCollection = Completer<void>();
    const channel = 'UC0123456789012345678901';
    MusicTrack recording(String id) => MusicTrack(
        videoId: id,
        title: 'Rock original recording',
        artistCredits: const [MusicArtistCredit(name: 'Artist', id: channel)],
        uploaderChannelId: channel,
        durationSeconds: 180,
        isListed: true);
    final opening = recording('rockopening');
    final played = recording('rockplayed1');
    final others = [
      for (var i = 1; i < 50; i++)
        MusicTrack(
            videoId: 'rock${i.toString().padLeft(7, '0')}',
            title: 'Rock recording $i',
            artists: ['Artist $i'],
            isListed: true)
    ];
    catalog.genreCollection = [
      opening,
      ...others.take(7),
      played,
      ...others.skip(7)
    ];
    await tester.runAsync(() async {
      await db.useServer(app.state.server!);
      final primary = await db.getCurrentlySelectedServer();
      MusicRecommendationPlayability.forProfile(db, db.profileId)
          .recordPlayback(played.toVideo(), BackendPlayback(primary),
              MusicPlayabilityOutcome.played);
    });
    await show(tester);
    await selectFilter(tester, 'genres');
    expect(catalog.genres, _genres);
    expect(catalog.openedGenres, isEmpty);
    final tile = find
        .byKey(ValueKey('music-explore-${musicExploreGenres.indexOf('rock')}'));
    await tester.ensureVisible(tile);
    await tester.tap(tile);
    await waitForMusicState(
        tester, () => find.text('8 songs').evaluate().isNotEmpty);
    expect(catalog.openedGenres, ['rock']);
    expect(find.text(opening.title), findsOneWidget);
    final play = find.byKey(const ValueKey('music-collection-play'));
    await tester.tap(play);
    expect(player.plays.single.ids,
        [opening.videoId, ...others.take(7).map((song) => song.videoId)]);
    expect(gate.isCompleted, isFalse);
    gate.complete();
    await waitForMusicState(
        tester, () => find.text('50 songs').evaluate().isNotEmpty);
    await tester.tap(play);
    expect(player.plays.last.ids,
        [played.videoId, ...others.map((song) => song.videoId)]);
    await tester.binding.handlePopRoute();
    await tester.pumpAndSettle();
    expect(catalog.collectionGuards.single(), isFalse);
  });

  testWidgets('a genre keeps its proof pending through selected playback',
      (tester) async {
    final song = _genreTracks('jazz').first;
    catalog.genreCollection = [song];
    final probes = <String>[];
    MusicRecommendationPlayability.installForTesting(db,
        preflight: (candidate, _, current) async {
      if (!current()) return null;
      probes.add(candidate.videoId);
      return true;
    });
    await show(tester);
    await selectFilter(tester, 'genres');
    final owner = Object();
    final startup = Object();
    MusicStartupPriority.begin(owner, startup);
    addTearDown(() => MusicStartupPriority.end(owner, startup));
    final jazz = find.byKey(const ValueKey('music-explore-1'));
    await tester.ensureVisible(jazz);
    await tester.tap(jazz);
    await waitForMusicState(tester, () => catalog.openedGenres.isNotEmpty,
        settle: false);

    // The probe deadline uses a Stopwatch while the priority wait uses timers.
    await tester
        .runAsync(() => Future<void>.delayed(const Duration(seconds: 6)));
    await tester.pump(const Duration(seconds: 6));
    await tester.pumpAndSettle();
    expect(probes, isEmpty);
    expect(find.byKey(const ValueKey('music-genre-collection-loading')),
        findsOneWidget);
    expect(find.text(song.title), findsNothing);

    MusicStartupPriority.end(owner, startup);
    await waitForMusicState(
        tester, () => find.text(song.title).evaluate().isNotEmpty);
    expect(probes, [song.videoId]);
    expect(catalog.openedGenres, ['jazz']);
  });

  for (final exit in [false, true]) {
    testWidgets(
        exit
            ? 'leaving a genre retires its preempted probe'
            : 'a genre resumes a probe preempted by selected playback',
        (tester) async {
      final song = _genreTracks('jazz').first;
      catalog.genreCollection = [song];
      final aborted = Completer<bool?>();
      var attempts = 0;
      MusicRecommendationPlayability.installForTesting(db,
          preflight: (candidate, _, current) async {
        expect(MusicStartupPriority.active.value, isFalse);
        expect(candidate.videoId, song.videoId);
        if (++attempts > 1) return true;
        final detach = HttpRequestCancellation.current!
            .onCancel(() => aborted.complete(null));
        try {
          return await aborted.future;
        } finally {
          detach();
        }
      });
      await show(tester);
      await selectFilter(tester, 'genres');
      final jazz = find.byKey(const ValueKey('music-explore-1'));
      await tester.ensureVisible(jazz);
      await tester.tap(jazz);
      await waitForMusicState(tester, () => attempts == 1, settle: false);

      final owner = Object();
      final startup = Object();
      MusicStartupPriority.begin(owner, startup);
      addTearDown(() => MusicStartupPriority.end(owner, startup));
      expect(aborted.isCompleted, isTrue);
      await tester.pumpAndSettle();
      expect(attempts, 1);
      expect(find.text(song.title), findsNothing);

      if (exit) {
        await tester.binding.handlePopRoute();
        await tester.pumpAndSettle();
        expect(catalog.collectionGuards.single(), isFalse);
      }
      MusicStartupPriority.end(owner, startup);
      if (exit) {
        await tester.pumpAndSettle();
        expect(attempts, 1);
        expect(find.text(song.title), findsNothing);
      } else {
        await waitForMusicState(
            tester, () => find.text(song.title).evaluate().isNotEmpty);
        expect(attempts, 2);
      }
      expect(catalog.openedGenres, ['jazz']);
    });
  }

  testWidgets(
      'a failed genre keeps its partial songs and cancels a retry on exit',
      (tester) async {
    final failed = catalog.finishGenreCollection = Completer<void>();
    catalog.genreCollection = _genreTracks('jazz');
    await show(tester);
    await selectFilter(tester, 'genres');
    final jazz = find.byKey(const ValueKey('music-explore-1'));
    await tester.ensureVisible(jazz);
    await tester.tap(jazz);
    await waitForMusicState(
        tester, () => find.text('jazz recording 1').evaluate().isNotEmpty);
    failed.completeError(const SocketException('Connection lost'));
    await tester.pumpAndSettle();
    expect(find.text('jazz recording 1'), findsOneWidget);
    final retry = find.byKey(const ValueKey('music-genre-collection-retry'));
    final interrupted = catalog.finishGenreCollection = Completer<void>();
    await tester.ensureVisible(retry);
    await tester.tap(retry);
    await tester.pumpAndSettle();
    expect(catalog.openedGenres, ['jazz', 'jazz']);
    final current = catalog.collectionGuards.last;
    expect(current(), isTrue);
    await tester.binding.handlePopRoute();
    await tester.pumpAndSettle();
    expect(current(), isFalse);
    final late = catalog.collectionPartials.last!;
    final pop = find.byKey(const ValueKey('music-explore-0'));
    catalog.genreCollection = _genreTracks('pop');
    catalog.finishGenreCollection = null;
    await tester.ensureVisible(pop);
    await tester.tap(pop);
    await tester.pumpAndSettle();
    late(_genreTracks('jazz'));
    interrupted.complete();
    await tester.pumpAndSettle();
    expect(find.text('jazz recording 1'), findsNothing);
    expect(find.text('pop recording 1'), findsOneWidget);
    expect(tester.takeException(), isNull);
  });

  testWidgets('Discover remembers hidden and reordered genres after reopening',
      (tester) async {
    final manage = find.byKey(const ValueKey('music-explore-manage'));
    final save = find.byKey(const ValueKey('music-genres-save'));
    final popSwitch = find.byKey(const ValueKey('music-genre-pop-toggle'));
    final pop = find.byKey(const ValueKey('music-explore-0'));
    final jazz = find.byKey(const ValueKey('music-explore-1'));
    final classical = find.byKey(const ValueKey('music-explore-2'));
    Future<void> tap(Finder control) async {
      await tester.ensureVisible(control);
      await tester.tap(control);
      await tester.pumpAndSettle();
    }

    void expectLayout() {
      expect(pop, findsNothing);
      final first = tester.getTopLeft(classical);
      final second = tester.getTopLeft(jazz);
      expect(
          first.dy < second.dy ||
              (first.dy == second.dy && first.dx < second.dx),
          isTrue);
    }

    await show(tester);
    await selectFilter(tester, 'genres');
    await tap(manage);
    await tap(popSwitch);
    await tap(find.byKey(const ValueKey('music-genre-classical-move')));
    await tap(find.text('Move earlier'));
    await tap(save);
    expectLayout();
    await tester.pumpWidget(const SizedBox.shrink());
    await show(tester);
    await selectFilter(tester, 'genres');
    expectLayout();
    await tap(manage);
    expect(tester.widget<SwitchListTile>(popSwitch).value, isFalse);
    await tap(popSwitch);
    await tap(save);
    expect(pop, findsOneWidget);
  });

  testWidgets('Music genre affinity only reorders existing Explore tiles',
      (tester) async {
    catalog.useGenreTracks = true;
    const domain = RecommendationDomain.music;
    await tester.runAsync(() => db.saveSetting(SettingsValue(
        recommendationSettingName(domain),
        RecommendationSnapshot(state: {
          'schemaVersion': 1,
          'domain': domain.name,
          'taggedGenres': {
            'electronic': {
              'affinity': 0.32,
              'at': DateTime.now().millisecondsSinceEpoch
            }
          },
        }).encode())));
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(const MethodChannel('videre/recommendations'),
            (call) async {
      expect((call.arguments as Map)['surface'], 'genre');
      expect((call.arguments as Map)['candidates'], isEmpty);
      return {
        'ranked': <Object?>[],
        'summary': {
          'genrePreferences': ['electronic'],
        },
      };
    });
    await show(tester);
    await selectFilter(tester, 'genres');
    await tester.pumpAndSettle();
    final pop = find.byKey(const ValueKey('music-explore-0'));
    final electronic = find.byKey(const ValueKey('music-explore-3'));
    bool precedes(Finder first, Finder second) {
      final a = tester.getTopLeft(first);
      final b = tester.getTopLeft(second);
      return a.dy < b.dy || (a.dy == b.dy && a.dx < b.dx);
    }

    expect(precedes(electronic, pop), isTrue);
    expect(catalog.genres, _genres);
    await tester.runAsync(() => db.setMusicHistoryRecordingPaused(true));
    await tester.pumpAndSettle();
    expect(precedes(pop, electronic), isTrue);
    expect(catalog.genres, _genres);
  });

  testWidgets('Explore refreshes expired genre evidence with a bounded lookup',
      (tester) async {
    var now = DateTime.utc(2026, 12, 14);
    var allowCached = true;
    const replacement = MusicTrack(
        videoId: 'popreplace1', title: 'New Pop recording', isListed: true);
    usePlayableMusicFixtures(db,
        clock: () => now,
        verify: (song) async =>
            allowCached || song.videoId == replacement.videoId);
    catalog.holdGenres = true;
    await show(tester);
    await selectFilter(tester, 'genres');
    for (final genre in _genres) {
      catalog.genreResponses.last.complete(_genreTracks(genre));
      await tester.pumpAndSettle();
    }
    expect(find.text('Pop'), findsOneWidget);
    final requestCount = catalog.genres.length;
    const elapsed = Duration(minutes: 9);
    now = now.add(elapsed);
    allowCached = false;
    await tester.pump(elapsed);
    await tester.pumpAndSettle();
    expect(find.text('Pop'), findsOneWidget);
    expect(catalog.genres.skip(requestCount), ['pop']);
    catalog.genreResponses.last.complete([replacement]);
    await tester.pumpAndSettle();
    expect(find.text('Pop'), findsOneWidget);
    expect(catalog.genres.skip(requestCount), ['pop', 'jazz']);
  });

  testWidgets('genres remain browsable after failed and empty previews',
      (tester) async {
    catalog.holdGenres = true;
    await show(tester);
    await selectFilter(tester, 'genres');
    catalog.genreResponses.single.completeError(Exception('Unavailable'));
    await tester.pumpAndSettle();
    expect(catalog.genres, ['pop', 'jazz']);
    catalog.genreResponses.last.complete([]);
    await tester.pumpAndSettle();
    expect(catalog.genres, ['pop', 'jazz', 'classical']);
    catalog.genreResponses.last.complete([_genreTracks('classical').first]);
    await tester.pumpAndSettle();
    expect(find.text('Pop'), findsOneWidget);
    expect(find.text('Jazz'), findsOneWidget);
    expect(find.text('Classical'), findsOneWidget);
    expect(find.text('Electronic'), findsOneWidget);
    expect(catalog.openedGenres, isEmpty);
    expect(tester.takeException(), isNull);
  });

  testWidgets('hidden Music cancels genre preparation and resumes on return',
      (tester) async {
    catalog.holdGenres = true;
    await show(tester, active: false);
    expect(catalog.genres, isEmpty);
    await show(tester);
    await selectFilter(tester, 'genres');
    final current = catalog.genreGuards.single!;
    expect(current(), isTrue);
    await show(tester, active: false);
    expect(current(), isFalse);
    catalog.genreResponses.single.complete(_genreTracks('pop'));
    await tester.pumpAndSettle();
    expect(catalog.genres, ['pop']);
    await show(tester);
    expect(find.text('Pop'), findsOneWidget);
    expect(catalog.genres, ['pop', 'pop']);
    catalog.genreResponses.last.complete(_genreTracks('pop'));
    await tester.pumpAndSettle();
    expect(find.text('Pop'), findsOneWidget);
  });

  testWidgets('genre keeps verified tracks and can retry after a rate limit',
      (tester) async {
    catalog.holdGenres = true;
    await show(tester);
    await selectFilter(tester, 'genres');
    catalog.genreFailures.single!(InvidiousServiceError('Try later',
        statusCode: 429, retryAfter: const Duration(minutes: 2)));
    catalog.genreResponses.single.complete(_genreTracks('pop'));
    await tester.pumpAndSettle();
    expect(catalog.genres, ['pop']);
    expect(find.text('Jazz'), findsOneWidget);
    final retry = find.byKey(const ValueKey('music-explore-retry'));
    expect(tester.widget<TextButton>(retry).onPressed, isNull);
    final pop = find.byKey(const ValueKey('music-explore-0'));
    await tester.ensureVisible(pop);
    await tester.tap(pop);
    await tester.pumpAndSettle();
    expect(find.text('pop recording 1'), findsOneWidget);
    await tester.binding.handlePopRoute();
    await tester.pumpAndSettle();
    expect(catalog.openedGenres, isEmpty);
    expect(catalog.genres, ['pop']);
    expect(pop, findsOneWidget);

    await tester.pump(const Duration(minutes: 2));
    expect(tester.widget<TextButton>(retry).onPressed, isNotNull);
    expect(catalog.genres, ['pop']);
    catalog.holdGenres = false;
    catalog.useGenreTracks = true;
    await tester.ensureVisible(retry);
    await tester.tap(retry);
    await tester.pumpAndSettle();

    expect(catalog.genres, ['pop', 'jazz', 'classical', 'electronic']);
    expect(find.text('Pop'), findsOneWidget);
    expect(find.text('Jazz'), findsOneWidget);
    expect(retry, findsNothing);
  });

  testWidgets('changing servers drops genre results from the old instance',
      (tester) async {
    catalog.holdGenres = true;
    await show(tester);
    await selectFilter(tester, 'genres');
    final original = catalog.genreResponses.single;
    final current = catalog.genreGuards.single!;
    await app.change(
        tester,
        app.state
            .copyWith(server: const Server(url: 'https://second.example')));
    expect(current(), isFalse);
    original.complete(_genreTracks('pop'));
    await tester.pumpAndSettle();
    expect(catalog.genres, ['pop', 'pop']);
    expect(find.text('Pop'), findsOneWidget);
    const fresh =
        MusicTrack(videoId: 'newpopsong1', title: 'New instance recording');
    catalog.finishGenreCollection = Completer<void>();
    catalog.genreResponses.last.complete([fresh]);
    await tester.pumpAndSettle();
    final tile = find.byKey(const ValueKey('music-explore-0'));
    await tester.ensureVisible(tile);
    await tester.tap(tile);
    await tester.pumpAndSettle();
    expect(find.text(fresh.title), findsOneWidget);
    expect(find.text('pop recording 1'), findsNothing);
    catalog.finishGenreCollection!.complete();
  });

  testWidgets('saving and removing a song updates Listen now in place',
      (tester) async {
    final observed = Completer<void>();
    usePlayableMusicFixtures(db, verify: (song) async {
      if (song.videoId == _saved.id && !observed.isCompleted) {
        observed.complete();
      }
      return true;
    });
    await show(tester);
    await tester.runAsync(() => library.save(_saved));
    await waitForMusicState(tester, () => observed.isCompleted);
    final savedRow = find.byKey(ValueKey('music-listen-now-${_saved.id}'));
    expect(savedRow, findsOneWidget);
    expect(find.text(_saved.title), findsOneWidget);
    await tester.ensureVisible(savedRow);
    await tester.tap(savedRow);
    expect((router.pushed!.args as MusicRouteArgs).videoId, _saved.id);
    await tester.runAsync(() => library.remove(_saved.kind, _saved.id));
    await tester.pumpAndSettle();
    expect(find.text('Saved recording'), findsNothing);
    expect(savedRow, findsNothing);
    expect(catalog.trendingCalls, 0);
  });

  testWidgets('a saved song shows loading before its route resolves',
      (tester) async {
    await tester.runAsync(() => library.save(_saved));
    await show(tester);
    final closed = Completer<void>();
    router.openPlayer = () {
      expect(player.musicSelectionFeedback.value?.occurrence.id, _saved.id);
      return closed.future;
    };
    final row = find.byKey(ValueKey('music-listen-now-${_saved.id}'));
    await tester.ensureVisible(row);
    await tester.tap(row);
    await tester.pump();
    expect(
        find.descendant(
            of: row, matching: find.byType(CircularProgressIndicator)),
        findsOneWidget);
    expect(find.bySemanticsLabel(RegExp('Loading Saved recording')),
        findsOneWidget);
    expect(player.plays, isEmpty);

    // Back before the route attaches its metadata resolver retires this tap.
    closed.complete();
    await tester.pumpAndSettle();
    expect(player.musicSelectionFeedback.value, isNull);
    expect(
        find.descendant(
            of: row, matching: find.byType(CircularProgressIndicator)),
        findsNothing);
    expect(player.plays, isEmpty);
  });

  testWidgets(
      'Listen now opens the selected recording and Random pick opens one',
      (tester) async {
    const second = MusicLibraryEntry(
        kind: MusicLibraryKind.song,
        id: 'secondmusic',
        title: 'Second recording');
    final shelf = find.byKey(const ValueKey('music-listen-now-tracks'));
    final random = find.byKey(const ValueKey('music-random-pick'));
    final savedProof = Completer<void>();
    usePlayableMusicFixtures(db, verify: (song) async {
      if (song.videoId == second.id && !savedProof.isCompleted) {
        savedProof.complete();
      }
      return true;
    });
    await show(tester);
    expect(shelf, findsNothing);
    expect(random, findsNothing);
    expect(find.text('Listen now'), findsOneWidget);

    await tester.runAsync(() async {
      await library.save(_saved);
      await library.save(second);
    });
    await waitForMusicState(tester, () => savedProof.isCompleted);
    expect(shelf, findsOneWidget);
    final card = find.byKey(ValueKey('music-listen-now-${_saved.id}'));
    await tester.ensureVisible(card);
    await tester.tap(card);
    expectSongQueue([_saved.id], 0);
    final launched = router.pushed!;
    final args = launched.args as MusicRouteArgs;
    expect(args.queueTitle, 'Listen now');
    expect(args.cardOrigin?.entryId, _saved.id);
    expect(find.text(_saved.title), findsOneWidget);

    Finder pauseIcon(Finder target) =>
        find.descendant(of: target, matching: find.byIcon(Icons.pause_rounded));
    player.setCardPlaying(args.cardOrigin!);
    await tester.pumpAndSettle();
    expect(pauseIcon(card), findsOneWidget);

    await tester.tap(card);
    await tester.pumpAndSettle();
    expect(pauseIcon(card), findsNothing);
    expect(player.cardToggles, 1);
    expect(router.pushed, same(launched));

    await tester.tap(card);
    await tester.pumpAndSettle();
    expect(pauseIcon(card), findsOneWidget);
    expect(player.cardToggles, 2);
    expect(router.pushed, same(launched));

    // Apply the filter before the button rebuilds to exercise tap admission.
    await tester.runAsync(
        () => db.saveFilter(VideoFilter(value: 'Second')..hideFromFeed = true));
    await tester.ensureVisible(random);
    await tester.tap(random);
    expectSongQueue([_saved.id], 0);
    final randomArgs = router.pushed!.args as MusicRouteArgs;
    expect(randomArgs.queueTitle, 'Random pick');
    expect(randomArgs.cardOrigin, isNull);
  });

  testWidgets('stale Home picks are ignored after a profile switch',
      (tester) async {
    await tester.runAsync(() => library.save(_saved));
    await show(tester);
    final row = find.byKey(ValueKey('music-listen-now-${_saved.id}'));
    final stale = tester
        .widget<ListTile>(
            find.descendant(of: row, matching: find.byType(ListTile)))
        .onTap!;
    final random = tester
        .widget<TextButton>(find.byKey(const ValueKey('music-random-pick')));

    final next = (await tester.runAsync(() => db.createProfile('Second')))!;
    await tester.runAsync(() => db.useProfile(next.id));
    await app.change(tester, app.state.copyWith(profileId: next.id));
    stale();
    random.onPressed!();
    expect(router.pushed, isNull);
    await tester.pumpAndSettle();
    expect(row, findsNothing);
    expect(find.byKey(const ValueKey('music-random-pick')), findsNothing);
    expect(find.text('Listen now'), findsOneWidget);
  });

  testWidgets('Saved songs opens the full profile collection in one tap',
      (tester) async {
    await tester.runAsync(() async {
      for (var index = 0; index < 14; index++) {
        await library.save(MusicLibraryEntry(
            kind: MusicLibraryKind.song,
            id: 'saved$index',
            title: 'Song $index'));
      }
      await library.save(const MusicLibraryEntry(
          kind: MusicLibraryKind.album, id: 'MPREold', title: 'Legacy album'));
    });
    await show(tester);
    final shortcut = find.byKey(const ValueKey('music-home-saved-library'));
    expect(shortcut, findsOneWidget);
    expect(find.byKey(const ValueKey('music-home-saved')), findsNothing);
    await tester.ensureVisible(shortcut);
    await tester.tap(shortcut);
    await tester.pumpAndSettle();
    final songs = find.byType(MusicLibraryPage);
    expect(songs, findsOneWidget);
    expect(find.text('Legacy album'), findsNothing);
    expect(library.entries, hasLength(15));
    await tester.scrollUntilVisible(find.text('Song 0'), 320,
        scrollable: find
            .descendant(of: songs, matching: find.byType(Scrollable))
            .first);
    expect(find.text('Song 0'), findsOneWidget);

    await tester.binding.handlePopRoute();
    await tester.pumpAndSettle();
    expect(shortcut, findsOneWidget);
  });

  testWidgets(
      'a Saved songs shortcut stays bound to the profile that opened it',
      (tester) async {
    await tester.runAsync(() => library.save(_saved));
    await show(tester);
    final shortcut = find.byKey(const ValueKey('music-home-saved-library'));
    await tester.ensureVisible(shortcut);
    await tester.tap(shortcut);
    await tester.pumpAndSettle();
    expect(find.byType(MusicLibraryPage), findsOneWidget);
    expect(find.text(_saved.title), findsOneWidget);

    await switchDiscoveryProfile(tester);
    final other = MusicLibraryService.forProfile(db, db.profileId);
    await tester.runAsync(() => other.save(const MusicLibraryEntry(
        kind: MusicLibraryKind.song,
        id: 'nextmusic01',
        title: 'New profile music')));
    await tester.pumpAndSettle();
    expect(find.text(_saved.title), findsNothing);
    expect(find.text('New profile music'), findsNothing);
    await tester.binding.handlePopRoute();
    await tester.pumpAndSettle();
    await tester.ensureVisible(shortcut);
    await tester.tap(shortcut);
    await tester.pumpAndSettle();
    expect(find.text('New profile music'), findsOneWidget);
    expect(find.text(_saved.title), findsNothing);
  });

  testWidgets('a familiar recording suggested by For you appears only once',
      (tester) async {
    const familiar = MusicTrack(videoId: 'familiar001', title: 'Familiar song');
    await tester.runAsync(() => db.recordPlaybackHistory(
        PlaybackHistoryOrigin.music,
        HistoryVideoCache(familiar.videoId, familiar.title, 'Artist', '',
            musicMetadata:
                MusicMetadata(title: familiar.title, artist: 'Artist'))));
    await tester.runAsync(() =>
        MusicRecommendationPlayability.forProfile(db, db.profileId)
            .filter([familiar], toVideo: (track) => track.toVideo()));
    catalog.holdDiscovery = true;
    await show(tester, settle: false);
    expect(catalog.discoveryExclusions, [
      {familiar.videoId},
    ]);
    await finishDiscovery(tester, [familiar, _discovered]);
    await tester.pumpAndSettle();
    expect(find.text(familiar.title), findsOneWidget);
    expect(find.byKey(ValueKey('music-listen-now-${familiar.videoId}')),
        findsOneWidget);
    expect(find.byKey(ValueKey('music-discovery-${familiar.videoId}')),
        findsNothing);
    expect(find.byKey(ValueKey('music-discovery-${_discovered.videoId}')),
        findsOneWidget);
  });

  testWidgets('For You leaves the stronger copy in Listen Now until hidden',
      (tester) async {
    const artist = 'Maple Circuit';
    const channel = 'UC0123456789012345678901';
    MusicTrack song(String id, String title, {String creditId = channel}) =>
        MusicTrack(
            videoId: id,
            title: title,
            artists: const [artist],
            artistCredits: [MusicArtistCredit(name: artist, id: creditId)],
            uploaderName: '$artist - Topic',
            uploaderChannelId: creditId,
            albumTitle: 'Sessions',
            durationSeconds: 40,
            isListed: true);
    final original = song('fixture0001', 'Modal Jazz Harbor');
    final played = song('fixture0005', original.title);
    final unclear = song('fixture0008', original.title,
        creditId: 'UC1123456789012345678901');
    final live = song('fixture0006', 'Modal Jazz Harbor (Live)');
    final witness = song('fixture0009', 'Modal Jazz Beacon');
    final probed = <String>{};
    usePlayableMusicFixtures(db, verify: (candidate) async {
      probed.add(candidate.videoId);
      return true;
    });
    await tester.runAsync(() async {
      await db.useServer(app.state.server!);
      final primary = await db.getCurrentlySelectedServer();
      final video = played.toVideo();
      final history = HistoryVideoCache(
          video.videoId, played.title, video.author, '',
          authorId: video.authorId,
          lengthSeconds: video.lengthSeconds,
          musicMetadata: video.musicMetadata)
        ..rememberPlaybackSource(video, profileId: db.profileId);
      await db.recordPlaybackHistory(PlaybackHistoryOrigin.music, history);
      final playability =
          MusicRecommendationPlayability.forProfile(db, db.profileId);
      await playability.filter([video], toVideo: (song) => song);
      playability.recordPlayback(
          video, BackendPlayback(primary), MusicPlayabilityOutcome.played);
    });
    catalog.holdDiscovery = true;
    final settings = TestSettingsCubit(SettingsState.init(), app);
    addTearDown(settings.close);
    await show(tester, settings: settings, settle: false);
    await tester.pumpAndSettle();
    expect(catalog.discoveryExclusions, [
      {played.videoId}
    ]);
    await finishDiscovery(tester, [original, unclear, live, witness]);
    await tester.pumpAndSettle();
    final familiar = find.byKey(ValueKey('music-listen-now-${played.videoId}'));
    Finder discover(MusicTrack track) =>
        find.byKey(ValueKey('music-discovery-${track.videoId}'));
    expect(familiar, findsOneWidget);
    expect(discover(original), findsNothing);
    expect(discover(unclear), findsOneWidget);
    expect(discover(live), findsOneWidget);
    expect(discover(witness), findsOneWidget);
    expect(probed, isNot(contains(original.videoId)));

    await tester.runAsync(() => settings.setMusicLayout(settings
        .state.musicLayout
        .copyWith(homeSections: const [MusicHomeSection.discover()])));
    await tester.pumpAndSettle();
    expect(catalog.discoveryExclusions, [
      {played.videoId},
      <String>{}
    ]);
    await finishDiscovery(tester, [original, played, unclear, live, witness]);
    await tester.pumpAndSettle();
    expect(familiar, findsNothing);
    expect(discover(original), findsNothing);
    expect(discover(played), findsOneWidget);
    expect(discover(unclear), findsOneWidget);
    expect(discover(witness), findsOneWidget);
    await tester.ensureVisible(discover(played));
    await tester.tap(discover(played));
    expectSongQueue([played.videoId], 0);
  });

  testWidgets('section order and visibility follow the profile layout',
      (tester) async {
    final settings = TestSettingsCubit(SettingsState.init(), app);
    addTearDown(settings.close);
    await show(tester, settings: settings);
    final listen = find.text('Listen now');
    final discover = find.text('Discover');
    expect(
        tester.getTopLeft(listen).dy, lessThan(tester.getTopLeft(discover).dy));
    await tester.runAsync(() => settings.setMusicLayout(
            settings.state.musicLayout.copyWith(homeSections: const [
          MusicHomeSection.discover(),
          MusicHomeSection.listenNow()
        ])));
    await tester.pumpAndSettle();
    expect(
        tester.getTopLeft(discover).dy, lessThan(tester.getTopLeft(listen).dy));
    await tester.runAsync(() => settings.setMusicLayout(
        settings.state.musicLayout.copyWith(homeSections: const [])));
    await tester.pumpAndSettle();
    expect(listen, findsNothing);
    expect(discover, findsNothing);
  });

  testWidgets('hiding Listen now reconsiders its excluded Discover songs',
      (tester) async {
    const familiar = MusicTrack(videoId: 'familiar001', title: 'Familiar song');
    await tester.runAsync(() => db.recordPlaybackHistory(
        PlaybackHistoryOrigin.music,
        HistoryVideoCache(familiar.videoId, familiar.title, 'Artist', '',
            musicMetadata:
                MusicMetadata(title: familiar.title, artist: 'Artist'))));
    await tester.runAsync(() =>
        MusicRecommendationPlayability.forProfile(db, db.profileId)
            .filter([familiar], toVideo: (track) => track.toVideo()));
    final settings = TestSettingsCubit(SettingsState.init(), app);
    addTearDown(settings.close);
    catalog.holdDiscovery = true;
    await show(tester, settings: settings, settle: false);
    expect(catalog.discoveryExclusions, [
      {familiar.videoId},
    ]);
    await finishDiscovery(tester, [_discovered]);
    final original =
        find.byKey(ValueKey('music-discovery-${_discovered.videoId}'));
    final recovered =
        find.byKey(ValueKey('music-discovery-${familiar.videoId}'));
    expect(original, findsOneWidget);
    expect(recovered, findsNothing);

    await tester.runAsync(() => settings.setMusicLayout(
        settings.state.musicLayout.copyWith(showRecentActivity: false)));
    await tester.pumpAndSettle();
    expect(catalog.discoveryExclusions, hasLength(1));

    await tester.runAsync(() => settings.setMusicLayout(settings
        .state.musicLayout
        .copyWith(homeSections: const [MusicHomeSection.discover()])));
    await tester.pump();
    expect(catalog.discoveryExclusions, [
      {familiar.videoId},
      <String>{},
    ]);
    expect(original, findsOneWidget);
    await finishDiscovery(tester, [_discovered, familiar]);
    await tester.pumpAndSettle();
    expect(original, findsOneWidget);
    expect(recovered, findsOneWidget);
    expect(catalog.discoveryExclusions, hasLength(2));
  });

  for (final transition in ['server', 'revision', 'loading', 'recovery']) {
    testWidgets('stale genre actions are ignored after $transition changes',
        (tester) async {
      catalog.useGenreTracks = true;
      await show(tester);
      await selectFilter(tester, 'genres');
      final stale =
          tester.widget<InkWell>(find.byKey(const ValueKey('music-explore-0')));
      await app.change(
          tester,
          switch (transition) {
            'server' => app.state
                .copyWith(server: const Server(url: 'https://other.example')),
            'loading' => app.state.copyWith(globalLoading: true),
            'recovery' => app.state.copyWith(sessionRecoveryRequired: true),
            _ => app.state.copyWith(sessionRevision: 1),
          });
      stale.onTap!();
      expect(router.pushed, isNull);
      await tester.pumpAndSettle();
      expect(catalog.openedGenres, isEmpty);
      expect(find.byKey(const ValueKey('music-collection-play')), findsNothing);
    });
  }

  testWidgets('Home keeps its scroll position across rebuilds', (tester) async {
    catalog.useGenreTracks = true;
    tester.view.physicalSize = const Size(390, 500);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    await show(tester);
    final homeState = tester.state(find.byType(MusicHomePage));
    final scroll = tester
        .widget<SingleChildScrollView>(
            find.byKey(const PageStorageKey('music-home')))
        .controller!;
    scroll.jumpTo(200);
    await tester.pumpAndSettle();
    final offset = scroll.offset;
    expect(offset, greaterThan(0));
    await show(tester);
    expect(tester.state(find.byType(MusicHomePage)), same(homeState));
    expect(scroll.offset, offset);
    expect(catalog.trendingCalls, 0);
  });

  testWidgets('saved songs can be activated by keyboard remote',
      (tester) async {
    await tester.runAsync(() => library.save(_saved));
    await show(tester);
    final shortcut = find.byKey(const ValueKey('music-home-saved-library'));
    await tester.ensureVisible(shortcut);
    final label =
        find.descendant(of: shortcut, matching: find.text('Saved songs'));
    Focus.of(tester.element(label)).requestFocus();
    await tester.pumpAndSettle();
    await tester.sendKeyEvent(LogicalKeyboardKey.enter);
    await tester.pumpAndSettle();
    expect(find.byType(MusicLibraryPage), findsOneWidget);
    expect(find.text(_saved.title), findsOneWidget);
  });

  testWidgets('Home fits 320px with large text and long saved titles',
      (tester) async {
    catalog.useGenreTracks = true;
    tester.view.physicalSize = const Size(320, 900);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    await tester.runAsync(() => library.save(const MusicLibraryEntry(
        kind: MusicLibraryKind.song,
        id: 'longsong001',
        title: 'A recording with a very long title that needs multiple lines',
        subtitle: 'A channel with a similarly long display name')));
    await show(tester, textScale: 2.5);
    await selectFilter(tester, 'genres');
    expect(find.byKey(const ValueKey('music-random-pick')), findsOneWidget);
    expect(tester.takeException(), isNull);
    await tester.ensureVisible(find.byKey(const ValueKey('music-explore-3')));
    await tester.pumpAndSettle();
    expect(tester.takeException(), isNull);
  });

  testWidgets('Top charts fits a narrow screen with large text',
      (tester) async {
    tester.view.physicalSize = const Size(320, 400);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    const longTitle = 'A chart recording with a long title that wraps';
    catalog.chartTracks = [
      const MusicTrack(
          videoId: 'chartTrack1',
          title: longTitle,
          artists: ['A recording artist with a similarly long display name']),
    ];
    await show(tester, textScale: 2.5);
    await selectFilter(tester, 'charts');
    expect(tester.takeException(), isNull);

    final track = find.text(longTitle);
    await tester.scrollUntilVisible(track, 240, scrollable: chartScroll());
    Focus.of(tester.element(track)).requestFocus();
    await tester.pumpAndSettle();
    expect(track.hitTestable(), findsOneWidget);
    expect(tester.takeException(), isNull);
    await tester.sendKeyEvent(LogicalKeyboardKey.enter);
    await tester.pumpAndSettle();
    expectSongQueue(['chartTrack1'], 0);
  });

  testWidgets('focusing a lower genre scrolls that tile fully into view',
      (tester) async {
    catalog.useGenreTracks = true;
    catalog.genreCollection = _genreTracks('electronic');
    tester.view.physicalSize = const Size(320, 350);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    await show(tester, textScale: 1.6);
    await selectFilter(tester, 'genres');
    Focus.of(tester.element(find.text('Electronic'))).requestFocus();
    await tester.pumpAndSettle();
    final tile = tester.getRect(find.byKey(const ValueKey('music-explore-3')));
    expect(tile.top, greaterThanOrEqualTo(0));
    expect(tile.bottom, lessThanOrEqualTo(350));
    await tester.sendKeyEvent(LogicalKeyboardKey.enter);
    await tester.pumpAndSettle();
    expect(find.widgetWithText(AppBar, 'Electronic'), findsOneWidget);
    expect(find.text('electronic recording 1').hitTestable(), findsOneWidget);
    expect(catalog.genres, _genres);
  });
}
