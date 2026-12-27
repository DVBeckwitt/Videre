import 'package:clipious/content_filter/community_filter.dart';
import 'package:clipious/globals.dart' as globals;
import 'package:clipious/music/models/music_artist.dart';
import 'package:clipious/music/models/music_library_entry.dart';
import 'package:clipious/music/models/music_track.dart';
import 'package:clipious/music/models/song_artwork.dart';
import 'package:clipious/music/services/music_catalog_service.dart';
import 'package:clipious/music/services/music_library_service.dart';
import 'package:clipious/music/services/music_video_match.dart';
import 'package:clipious/network/network_proxy.dart';
import 'package:clipious/network/tor_browser.dart';
import 'package:clipious/player/models/backend_playback.dart';
import 'package:clipious/recommendations/recommendation_models.dart';
import 'package:clipious/playlists/models/playlist.dart';
import 'package:clipious/service.dart';
import 'package:clipious/settings/models/db/server.dart';
import 'package:clipious/settings/models/db/settings.dart';
import 'package:clipious/settings/models/errors/invidious_service_error.dart';
import 'package:clipious/subscription_management/services/subscription_account.dart';
import 'package:clipious/utils/interfaces/db.dart';
import 'package:clipious/utils/models/image_object.dart';
import 'package:clipious/utils/video_post_processing.dart';
import 'package:clipious/videos/models/db/history_video_cache.dart';
import 'package:clipious/videos/models/video.dart';
import 'package:clipious/videos/models/watch_video_selection.dart';
import 'package:flutter/foundation.dart' show setEquals;

/// Discovery was replaced by a profile, connection, or shelf change.
class RecommendationCandidatesCancelled implements Exception {
  const RecommendationCandidatesCancelled();
}

typedef _SearchKey = ({String query, String region});
typedef _VideoPage = ({List<Video> rows, VideoDiscoverySubject? subject});
typedef _PlaylistRows = ({
  String? stored,
  Set<String> marked,
  Map<String, Video> watch,
  List<Video> music,
});

typedef _SearchPage = ({
  BackendPlayback route,
  Object proxy,
  DateTime expires,
  int? nextPage,
  bool complete,
  List<Video> videos
});

/// Small candidate pools from Videre's existing catalog and local library.
///
/// Ranking never grants authority to resolve a stream. Returned objects contain
/// display metadata only. Remote discovery runs in bounded batches through
/// the selected Invidious instance.
/// Pass the active app database; this object captures a fixed profile view and
/// rejects work after the active database/profile is replaced.
class RecommendationCandidates {
  RecommendationCandidates(
    IDbClient database, {
    Service? api,
    MusicCatalogService? musicCatalog,
    bool Function()? isCurrent,
  })  : _source = database,
        _profileId = database.profileId,
        _database = database.forProfile(database.profileId),
        _api = api,
        _musicCatalog = musicCatalog,
        _isCurrent = isCurrent;

  final IDbClient _source;
  final IDbClient _database;
  final String _profileId;
  final Service? _api;
  final MusicCatalogService? _musicCatalog;
  final bool Function()? _isCurrent;
  final _videoSearches = <_SearchKey, _SearchPage>{};
  final _onlineSubscriptionCreators = <String>{};
  int? _subscriptionRevision;

  Set<String> get onlineSubscriptionCreators =>
      _subscriptionRevision == SubscriptionAccount.revision.value
          ? Set.unmodifiable(_onlineSubscriptionCreators)
          : const {};

  void clearVideoDiscovery() {
    _videoSearches.clear();
    _onlineSubscriptionCreators.clear();
  }

  static const maximumLocalCandidates = 80;
  static const maximumVideoDiscoveryCandidates = 40;
  static const maximumVideoDiscoveryQueries = 3;
  static const maximumMusicDiscoveryCandidates = 6;
  static final _videoId = RegExp(r'^[A-Za-z0-9_-]{11}$');

  static bool canUseRelatedVideoSeed(Video video, Server? server) {
    if (!_videoId.hasMatch(video.videoId) ||
        video.title == Video.privatePlaceholderTitle) {
      return false;
    }
    final source = WatchVideoSelection.fromVideo(video).source;
    if (source == null) return !video.hasRestrictedDownloadVisibility;
    return server != null && source == WatchVideoAccount.fromServer(server);
  }

  bool get _current {
    try {
      return identical(globals.db, _source) &&
          _source.profileId == _profileId &&
          _database.profileId == _profileId &&
          _isCurrent?.call() != false &&
          !NetworkProxy.instance.isChanging;
    } on StateError {
      return false;
    }
  }

  void _check() {
    if (!_current) throw const RecommendationCandidatesCancelled();
  }

  /// Watched and locally saved videos are metadata, not fabricated events.
  /// Music history stays in the music pool even if the recording is a video.
  /// Supply [ids] to check existing cards against the full local collection.
  List<Video> localVideos(
      {Set<String>? ids, int? limit, bool Function(Video)? admit}) {
    final maximum = ids?.length ?? maximumLocalCandidates;
    final count = (limit ?? maximum).clamp(0, maximum);
    if (count == 0 || !_current) return const [];
    try {
      return _videos(
          _localVideos(ids).where((video) =>
              (video.watchSource == null ||
                  video.watchSource?.profileId == _profileId) &&
              (admit == null || admit(video))),
          limit: count);
    } on StateError {
      return const [];
    }
  }

  Iterable<HistoryVideoCache> _localHistory(PlaybackHistoryOrigin origin,
      {Set<String>? ids}) {
    if (ids != null && origin == PlaybackHistoryOrigin.video) {
      try {
        return [
          for (final id in ids)
            if (_database.getPlaybackHistoryVideo(origin, id) case final row?)
              row,
        ]..sort((a, b) => b.created.compareTo(a.created));
      } on UnsupportedError {
        // Some stores expose the collection without keyed reads.
      }
    }
    try {
      final history = _database.getPlaybackHistory(origin);
      return ids == null
          ? history
          : history.where((entry) => ids.contains(entry.videoId));
    } on UnsupportedError {
      // A database without history can still supply saved songs and playlists.
      return const [];
    }
  }

  Video _historyVideo(HistoryVideoCache entry) {
    final video = entry.toVideo();
    return entry.playedFromDownload &&
            !entry.publicRecording &&
            video.watchSource == null
        ? video.copyWith(isListed: false)
        : video;
  }

  /// An account-bound match can be older than the local ranking sample.
  List<Video> bindWatchSources(List<Video> rows) {
    if (rows.isEmpty || !_current) return const [];
    final ids = rows.map((video) => video.videoId).toSet();
    final sources = <String, Video>{};
    for (final video in _localVideos(ids)) {
      if (video.hasRestrictedWatchVisibility || video.watchSource != null) {
        sources.putIfAbsent(video.videoId, () => video);
        if (sources.length == ids.length) break;
      }
    }
    if (sources.isEmpty) return rows;
    final bound = <Video>[];
    for (final row in rows) {
      final source = sources[row.videoId];
      if (source == null) {
        bound.add(row);
      } else if (source.title != privateVideoString &&
          (source.watchSource == null ||
              source.watchSource?.profileId == _profileId)) {
        bound.add(row.copyWith(
            title: source.title,
            author: source.author?.trim().isNotEmpty == true
                ? source.author
                : row.author,
            authorId: source.authorId ?? row.authorId,
            watchSource: source.watchSource ?? row.watchSource,
            isListed: false,
            filtered: source.filtered || row.filtered,
            filterHide: source.filterHide || row.filterHide));
      }
    }
    return bound;
  }

  static Video preferWatchSource(Video first, Video? other) {
    if (other == null || first.title == privateVideoString) return first;
    if (other.title == privateVideoString ||
        first.watchSource == null &&
            (other.watchSource != null ||
                !first.hasRestrictedWatchVisibility &&
                    other.hasRestrictedWatchVisibility)) {
      return other;
    }
    return first;
  }

  Iterable<Video> _localVideos(Set<String>? ids) sync* {
    final saved = _playlistRows(storedOnly: true)?.watch;
    final bound = <String>{};
    for (final entry in _localHistory(PlaybackHistoryOrigin.video, ids: ids)) {
      final video =
          preferWatchSource(_historyVideo(entry), saved?[entry.videoId]);
      if (video.hasRestrictedWatchVisibility || video.watchSource != null) {
        bound.add(entry.videoId);
      }
      yield video;
    }
    final watch = saved ?? _playlistRows()?.watch;
    if (watch == null || watch.isEmpty) return;
    final rows = ids == null
        ? watch.values
        : ids.map((id) => watch[id]).whereType<Video>();
    yield* rows.where((video) => !bound.contains(video.videoId));
  }

  /// Local songs need no catalog request. A bookmark is not a counted listen.
  List<MusicTrack> localMusic({
    int limit = maximumLocalCandidates,
    Set<String>? ids,
  }) {
    final maximum = limit.clamp(0, maximumLocalCandidates);
    final count = ids == null ? maximum : maximum.clamp(0, ids.length);
    if (count == 0 || !_current) return const [];
    try {
      return _videos(_localMusic(ids), limit: count, music: true)
          .map(_musicTrack)
          .toList(growable: false);
    } on StateError {
      return const [];
    }
  }

  Iterable<Video> _localMusic(Set<String>? ids) sync* {
    final library = MusicLibraryService.forProfile(_source, _profileId);
    late final history = _localHistory(PlaybackHistoryOrigin.music, ids: ids);
    late final heardById = {
      for (final entry in history) entry.videoId: entry.authorId
    };
    for (final entry in library.entries) {
      if (entry.kind != MusicLibraryKind.song ||
          ids != null && !ids.contains(entry.id)) {
        continue;
      }
      yield _withUploader(entry.toVideo(), () => heardById[entry.id]);
    }
    yield* _musicHistory(library, history);
    for (final video in _playlistRows()?.music ?? const <Video>[]) {
      if (ids != null && !ids.contains(video.videoId)) continue;
      yield _withUploader(
          video,
          () =>
              library.savedSong(video.videoId)?.uploaderChannelId ??
              heardById[video.videoId]);
    }
  }

  _PlaylistRows? _saved;

  _PlaylistRows? _playlistRows({bool storedOnly = false}) {
    try {
      final stored = _database.getSettings(localPlaylistsSetting)?.value;
      if (storedOnly && stored == null) return null;
      final marked =
          MusicLibraryService.forProfile(_source, _profileId).localPlaylistIds;
      final saved = _saved;
      if (saved != null &&
          saved.stored == stored &&
          setEquals(marked, saved.marked)) {
        return saved;
      }
      final watch = <String, Video>{};
      final music = <Video>[];
      final playlists =
          (_api ?? globals.service).getLocalPlaylists(database: _database);
      for (final playlist in playlists) {
        if (!playlist.isLocal) continue;
        final songs = marked.contains(playlist.playlistId);
        for (final video in playlist.videos) {
          if (songs || video.musicMetadata != null) {
            music.add(video);
          } else {
            final previous = watch[video.videoId];
            watch[video.videoId] =
                previous == null ? video : preferWatchSource(previous, video);
          }
        }
      }
      return _saved =
          (stored: stored, marked: marked, watch: watch, music: music);
    } on FormatException {
      // Malformed saved metadata cannot start a discovery request.
    } on TypeError {
      // Ignore a damaged playlist schema without changing the saved library.
    } on UnsupportedError {
      // Some database implementations have no local playlist store.
    }
    return null;
  }

  /// Recent listening has its own pool so a large saved collection cannot hide
  /// the songs the person actually played. Ordering comes from local history.
  List<MusicTrack> listeningHistory({int limit = 12}) {
    if (!_current || limit <= 0) return const [];
    final maximum = limit.clamp(0, maximumLocalCandidates);
    try {
      final library = MusicLibraryService.forProfile(_source, _profileId);
      final history = _localHistory(PlaybackHistoryOrigin.music);
      final videos =
          _videos(_musicHistory(library, history), limit: maximum, music: true);
      if (videos.isEmpty) return const [];
      final savedCovers = library.coversBySongId;
      return videos
          .map((video) =>
              _musicTrack(video, savedCovers: savedCovers[video.videoId]))
          .toList(growable: false);
    } on UnsupportedError {
      return const [];
    } on StateError {
      return const [];
    }
  }

  Iterable<Video> _musicHistory(
          MusicLibraryService library, Iterable<HistoryVideoCache> history) =>
      history.map((entry) => _withUploader(entry.toVideo(),
          () => library.savedSong(entry.videoId)?.uploaderChannelId));

  static Video _withUploader(Video video, String? Function() fallback) {
    final uploader = musicUploaderChannelId(video.authorId, video.authorUrl) ??
        musicUploaderChannelId(fallback(), null);
    return uploader == null || uploader == video.authorId
        ? video
        : video.copyWith(authorId: uploader);
  }

  /// Up to three explicit Flow-selected searches or one related-video lookup.
  /// Visible results can load two searches at a time. Background work and
  /// SOCKS routes keep one request in flight. Cached pages stay on their route.
  /// An empty profile without a query has no invented discovery seed.
  Future<List<Video>> discoverVideos(
      {String? query,
      List<String> queries = const [],
      Video? seed,
      bool includeSubscriptions = false,
      bool forceRefresh = false,
      int? Function(String query)? restoredPage,
      void Function(String query, int page)? onNextPage,
      bool retainPendingResults = false,
      void Function(List<Video>)? onPartialResults,
      void Function(Map<String, VideoDiscoverySubject>)? onSubjects,
      bool Function(Video)? admit,
      bool Function()? isCurrent}) async {
    _check();
    Iterable<Video> admitted(Iterable<Video> rows) =>
        admit == null ? rows : rows.where(admit);
    final cleanQueries = [if (query != null) query else ...queries]
        .map(_query)
        .where((query) => query.isNotEmpty)
        .toSet()
        .take(maximumVideoDiscoveryQueries)
        .toList();
    final selectedSeed = seed ??
        (includeSubscriptions || cleanQueries.isNotEmpty
            ? null
            : localVideos(limit: 1).firstOrNull);
    if (!includeSubscriptions &&
        cleanQueries.isEmpty &&
        (selectedSeed == null || !_videoId.hasMatch(selectedSeed.videoId))) {
      return const [];
    }
    final pending = <_SearchKey, ({_SearchPage? previous, _SearchPage page})>{};
    final subjects = <String, VideoDiscoverySubject>{};
    final discovered = await _inSession((api, server, check) async {
      final pages = <_VideoPage>[];
      final reserveSubscription = includeSubscriptions && query == null;
      final remaining =
          maximumVideoDiscoveryQueries - (reserveSubscription ? 1 : 0);
      // Search pages often share their head results. Interleave their rows
      // and charge only unique, admitted videos against the shared limit.
      // Short and overlapping pages release their unused slots immediately.
      List<Video> pool(Iterable<_VideoPage> sources,
          {Map<String, VideoDiscoverySubject>? origins}) {
        final checked = [
          for (final page in sources)
            (
              rows: _videos(admitted(page.rows),
                  limit: maximumVideoDiscoveryCandidates,
                  excludedId:
                      cleanQueries.isEmpty ? selectedSeed?.videoId : null),
              subject: page.subject,
            ),
        ];
        final ids = <String>{};
        final videos = <Video>[];
        for (var index = 0;
            checked.any((p) => index < p.rows.length);
            index++) {
          for (final page in checked) {
            if (index >= page.rows.length) continue;
            final video = page.rows[index];
            if (!ids.add(video.videoId)) continue;
            videos.add(video);
            if (page.subject case final subject?) {
              origins?[video.videoId] = subject;
            }
            if (videos.length == maximumVideoDiscoveryCandidates) {
              return List.unmodifiable(videos);
            }
          }
        }
        return List.unmodifiable(videos);
      }

      if (cleanQueries.isNotEmpty) {
        final proxy = NetworkProxy.instance.config;
        final region = _database.getSettings(browsingCountry)?.value ?? 'US';
        final searches = cleanQueries.take(remaining).toList();
        final completed = <String, _VideoPage>{};
        (Object, StackTrace)? topicFailure;
        bool stopped = false;
        Future<void> checkSearch() async {
          await check();
          if (stopped) throw const RecommendationCandidatesCancelled();
        }

        Future<List<Video>> load(String cleanQuery) async {
          await checkSearch();
          if (topicFailure != null) return const [];
          final cacheKey = (query: cleanQuery, region: region);
          final previous = _videoSearches[cacheKey];
          final cached = previous != null &&
                  previous.expires.isAfter(DateTime.now()) &&
                  identical(previous.proxy, proxy) &&
                  previous.route.matchesConnection(server)
              ? previous
              : null;
          final saved = cached?.videos;
          if (!forceRefresh && cached?.complete == true && saved != null) {
            return saved;
          }
          final page = forceRefresh
              ? cached?.nextPage ?? restoredPage?.call(cleanQuery) ?? 1
              : 1;
          final results = await api.getVideoRecommendationCandidates(
              query: cleanQuery,
              page: page,
              server: server,
              beforeRequest: checkSearch);
          await checkSearch();
          // At the end of the search, keep the last usable page. The next
          // explicit refresh starts over. Never fetch a second page on one pull.
          final exhausted = page > 1 && results.isEmpty;
          final batch = exhausted && saved != null ? saved : results;
          final complete = exhausted && cached != null
              ? cached.complete
              : results.length <= maximumVideoDiscoveryCandidates;
          final updatedPage = (
            route: BackendPlayback(server),
            proxy: proxy,
            expires: DateTime.now().add(const Duration(minutes: 5)),
            nextPage: forceRefresh
                ? (results.isNotEmpty ? page + 1 : 1)
                : cached?.nextPage,
            complete: complete,
            // Reapply filters to complete cached metadata. For oversized pages
            // retain only a bounded fallback and refetch on the next lookup.
            videos: complete
                ? batch.map(_displayVideo).toList(growable: false)
                : _videos(batch, limit: maximumVideoDiscoveryCandidates),
          );
          pending[cacheKey] = (previous: previous, page: updatedPage);
          return complete
              ? updatedPage.videos
              : _videos(admitted(batch),
                  limit: maximumVideoDiscoveryCandidates);
        }

        final parallel = onPartialResults != null &&
            searches.length > 1 &&
            !proxy.enabled &&
            !TorBrowser.isOnionAddress(Uri.parse(server.url));
        final waiting = searches.iterator;
        Future<void> worker() async {
          try {
            while (!stopped && topicFailure == null && waiting.moveNext()) {
              final query = waiting.current;
              final rows = await load(query);
              await checkSearch();
              completed[query] =
                  (rows: rows, subject: (query: query, relatedSeedId: null));
              if (onPartialResults != null && rows.isNotEmpty) {
                final partial = pool(completed.values);
                if (partial.isNotEmpty) onPartialResults(partial);
              }
            }
          } catch (error, stack) {
            if (parallel &&
                retainPendingResults &&
                (error is FormatException ||
                    error is InvidiousServiceError &&
                        !error.blocksFurtherFeedRequests &&
                        !error.responseWasHtml)) {
              // An empty shelf can still show a sibling already in flight.
              // Keep the failed batch retryable without committing any pages.
              topicFailure ??= (error, stack);
              return;
            }
            stopped = true;
            rethrow;
          }
        }

        await Future.wait([worker(), if (parallel) worker()], eagerError: true);
        if (topicFailure case (final error, final stack)) {
          Error.throwWithStackTrace(error, stack);
        }
        // Rank in requested query order regardless of network completion order.
        for (final query in searches) {
          pages.add(completed[query]!);
        }
      } else if (selectedSeed != null &&
          _videoId.hasMatch(selectedSeed.videoId) &&
          canUseRelatedVideoSeed(selectedSeed, server)) {
        final metadata = await api.getDiscoveryVideoMetadata(
          selectedSeed.videoId,
          serverOverride: server,
          isCurrent: () => _current && isCurrent?.call() != false,
          beforeRequest: check,
        );
        if (metadata.videoId != selectedSeed.videoId) {
          throw const FormatException('Unexpected discovery recording.');
        }
        pages.add((
          rows: metadata.recommendedVideos,
          subject: (query: null, relatedSeedId: selectedSeed.videoId)
        ));
      }
      if (reserveSubscription) {
        try {
          final revision = SubscriptionAccount.revision.value;
          final account = await SubscriptionAccount.resolve(_database);
          if (account != null) {
            final route = BackendPlayback(account);
            Future<void> checkAccount() async {
              await check();
              final current = await SubscriptionAccount.resolve(_database);
              if (revision != SubscriptionAccount.revision.value ||
                  current == null ||
                  !route.matchesConnection(current)) {
                throw const RecommendationCandidatesCancelled();
              }
            }

            await checkAccount();
            final feed = await api.getVideoRecommendationCandidates(
                server: account, beforeRequest: checkAccount);
            await checkAccount();
            final videos = _videos(feed, limit: 20);
            _subscriptionRevision = revision;
            _onlineSubscriptionCreators
              ..clear()
              ..addAll(
                  videos.map((video) => video.authorId).whereType<String>());
            pages.add((rows: videos, subject: null));
          } else {
            final followed = (await _database.getOfflineSubscriptions())
                .where((channel) => _channelId.hasMatch(channel.channelId))
                .firstOrNull;
            await check();
            if (followed != null) {
              final uploads = await api.getVideoRecommendationCandidates(
                  channelId: followed.channelId,
                  server: server,
                  beforeRequest: check);
              await check();
              pages.add((rows: uploads, subject: null));
            }
          }
        } on RecommendationCandidatesCancelled {
          rethrow;
        } on Exception {
          if (pool(pages).isEmpty) rethrow;
          // An unavailable optional feed does not discard usable search results.
        }
      }
      await check();
      return pool(pages, origins: subjects);
    }, isCurrent: isCurrent);
    // Advance together only after every search and the final route check.
    // Background preparation must not overwrite a later explicit refresh.
    for (final entry in pending.entries) {
      if (!forceRefresh && entry.value.previous != _videoSearches[entry.key]) {
        continue;
      }
      _videoSearches.remove(entry.key);
      _videoSearches[entry.key] = entry.value.page;
      final next = entry.value.page.nextPage;
      if (next != null) onNextPage?.call(entry.key.query, next);
      if (_videoSearches.length > 12) {
        _videoSearches.remove(_videoSearches.keys.first);
      }
    }
    onSubjects?.call(Map.unmodifiable(subjects));
    return discovered;
  }

  /// Reuses the production catalog's eight-inspection/six-result music budget,
  /// category validation, route-specific concurrency, cooldowns and filtering.
  Future<List<MusicTrack>> discoverMusic({String? artist}) async {
    _check();
    return _inSession((_, __, check) async {
      final tracks = await (_musicCatalog ?? musicCatalogService)
          .getDiscoverySongs(artist: _query(artist), isCurrent: () => _current);
      await check();
      return _videos(tracks.map((track) => track.toVideo()),
              limit: maximumMusicDiscoveryCandidates, music: true)
          .map(_musicTrack)
          .toList(growable: false);
    });
  }

  Future<T> _inSession<T>(
    Future<T> Function(Service, Server, Future<void> Function()) load, {
    bool Function()? isCurrent,
  }) async {
    void checkRequest() {
      _check();
      if (isCurrent?.call() == false) {
        throw const RecommendationCandidatesCancelled();
      }
    }

    checkRequest();
    final proxy = NetworkProxy.instance.config;
    final region = _database.getSettings(browsingCountry)?.value;
    final api = _api ?? globals.service;
    final server = await api.preparePlaybackServer();
    checkRequest();
    if (server.profileId != _profileId ||
        !identical(proxy, NetworkProxy.instance.config)) {
      throw const RecommendationCandidatesCancelled();
    }
    final route = BackendPlayback(server);
    Future<void> check() async {
      checkRequest();
      final selected = await _database.getCurrentlySelectedServer();
      checkRequest();
      if (!identical(proxy, NetworkProxy.instance.config) ||
          _database.getSettings(browsingCountry)?.value != region ||
          !route.matchesConnection(selected)) {
        throw const RecommendationCandidatesCancelled();
      }
    }

    await check();
    final result = await load(api, server, check);
    await check();
    return result;
  }

  List<Video> _videos(Iterable<Video> candidates,
      {required int limit, bool music = false, String? excludedId}) {
    if (limit <= 0) return const [];
    final filters = _database.getAllFilters();
    final ids = <String>{if (excludedId != null) excludedId};
    final results = <Video>[];
    for (final video in candidates) {
      if (!_videoId.hasMatch(video.videoId) ||
          video.title?.trim().isNotEmpty != true ||
          video.title == privateVideoString ||
          music && !automaticMusicCandidate(video) ||
          video.filtered ||
          video.filterHide ||
          video.isUpcoming == true ||
          filters.any((filter) => filter.filterVideo(video)) ||
          communityFilters
              .match(
                  authorId: video.authorId,
                  authorUrl: video.authorUrl,
                  music: music)
              .any((match) => match.action == CommunityAction.hide) ||
          !ids.add(video.videoId)) {
        continue;
      }
      results.add(_displayVideo(video));
      if (results.length == limit) break;
    }
    return List.unmodifiable(results);
  }

  static String _query(String? value) => String.fromCharCodes((value ?? '')
      .replaceAll(RegExp(r'[\x00-\x1f\x7f]'), ' ')
      .trim()
      .runes
      .take(120));

  static final _channelId = RegExp(r'^UC[A-Za-z0-9_-]{22}$');

  static Video _displayVideo(Video video) => Video(
        videoId: video.videoId,
        title: video.title,
        author: video.author,
        authorId: video.authorId,
        authorUrl: video.authorUrl,
        lengthSeconds: video.lengthSeconds,
        isShort: video.isShort,
        published: video.published,
        publishedText: video.publishedText,
        viewCount: video.viewCount,
        viewCountText: video.viewCountText,
        likeCount: video.likeCount,
        description: video.description,
        keywords: video.keywords,
        genre: video.genre,
        liveNow: video.liveNow,
        isUpcoming: video.isUpcoming,
        premiereTimestamp: video.premiereTimestamp,
        paid: video.paid,
        premium: video.premium,
        isListed:
            video.hasRestrictedDownloadVisibility ? false : video.isListed,
        watchSource: video.watchSource,
        filtered: video.filtered,
        filterHide: video.filterHide,
        videoThumbnails: video.videoThumbnails,
        authorThumbnails: video.authorThumbnails,
        musicMetadata: video.musicMetadata,
      );

  static MusicTrack _musicTrack(Video video, {List<ImageObject>? savedCovers}) {
    final metadata = video.musicMetadata;
    final artist = metadata?.artist ?? video.author ?? '';
    final credits = metadata?.artistCredits ??
        [
          if (MusicArtistCredit.forAuthor(
                  video.author, video.authorId, video.authorUrl)
              case final credit?)
            credit,
        ];
    final covers = songCovers(metadata?.thumbnails ?? const []);
    return MusicTrack(
      videoId: video.videoId,
      versionOrigin: metadata?.versionOrigin,
      title: metadata?.title ?? video.title ?? video.videoId,
      artists: [if (artist.isNotEmpty) artist],
      artistCredits: credits,
      uploaderName: video.author,
      uploaderChannelId: video.authorId,
      uploaderChannelUrl: video.authorUrl,
      albumTitle: metadata?.album,
      albumPlaylistId: metadata?.albumPlaylistId,
      durationSeconds: video.lengthSeconds,
      isArtTrack: metadata?.isArtTrack ?? false,
      isListed: video.isListed,
      isUpcoming: video.isUpcoming,
      premiereTimestamp: video.premiereTimestamp,
      liveNow: video.liveNow,
      paid: video.paid,
      premium: video.premium,
      filtered: video.filtered,
      filterHide: video.filterHide,
      watchSource: video.watchSource,
      thumbnails: savedCovers ?? covers,
      videoThumbnails: video.videoThumbnails,
    );
  }
}
