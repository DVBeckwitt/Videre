import 'dart:async';
import 'dart:convert';
import 'dart:math' show max, min;

import 'package:clipious/channels/models/channel.dart';
import 'package:clipious/content_filter/community_filter.dart';
import 'package:clipious/globals.dart';
import 'package:clipious/music/models/music_album.dart';
import 'package:clipious/music/models/music_alternate_upload.dart';
import 'package:clipious/music/models/music_artist.dart';
import 'package:clipious/music/models/music_artist_page.dart';
import 'package:clipious/music/models/music_catalog_search.dart';
import 'package:clipious/music/models/music_charts.dart';
import 'package:clipious/music/models/music_collection.dart';
import 'package:clipious/music/models/music_library_entry.dart';
import 'package:clipious/music/models/music_playlist.dart';
import 'package:clipious/music/models/music_search_text.dart';
import 'package:clipious/music/models/music_track.dart';
import 'package:clipious/music/models/music_similar_radio_preferences.dart';
import 'package:clipious/music/services/music_similarity_provider.dart';
import 'package:clipious/recommendations/recommendation_service.dart';
import 'package:clipious/music/models/song_artwork.dart';
import 'package:clipious/music/services/cached_music.dart';
import 'package:clipious/music/services/music_availability_history.dart';
import 'package:clipious/music/services/music_catalog_service.dart';
import 'package:clipious/music/services/music_discover_cache.dart';
import 'package:clipious/music/services/music_discovery_pacing.dart';
import 'package:clipious/music/services/music_discovery_sources.dart';
import 'package:clipious/music/services/music_genre_recording.dart';
import 'package:clipious/music/services/music_genre_search.dart';
import 'package:clipious/music/services/music_library_service.dart';
import 'package:clipious/music/services/music_video_match.dart';
import 'package:clipious/music/services/music_recording_matcher.dart';
import 'package:clipious/music/services/music_recommendation_playability.dart';
import 'package:clipious/music/services/music_video_source.dart';
import 'package:clipious/network/content_link.dart';
import 'package:clipious/network/gateway_context.dart';
import 'package:clipious/network/gateway_session_bridge.dart';
import 'package:clipious/network/http_request_cancellation.dart';
import 'package:clipious/network/media_companion.dart';
import 'package:clipious/network/nerdvpn_access.dart';
import 'package:clipious/network/activity_instance_route.dart';
import 'package:clipious/network/network_proxy.dart';
import 'package:clipious/network/youtube_privacy.dart';
import 'package:clipious/player/media_source.dart';
import 'package:clipious/player/models/audio_stream_sources.dart';
import 'package:clipious/player/models/backend_playback.dart';
import 'package:clipious/player/models/music_startup_budget.dart';
import 'package:clipious/player/models/music_startup_priority.dart';
import 'package:clipious/player/models/music_playback_trace.dart';
import 'package:clipious/player/models/playback_instance_fallback.dart';
import 'package:clipious/playlists/models/playlist.dart';
import 'package:clipious/playlists/models/playlist_reference.dart';
import 'package:clipious/search/models/search_type.dart';
import 'package:clipious/service.dart';
import 'package:clipious/settings/models/db/server.dart';
import 'package:clipious/settings/models/db/settings.dart' show browsingCountry;
import 'package:clipious/settings/models/errors/invidious_service_error.dart';
import 'package:clipious/utils/invidious_image.dart';
import 'package:clipious/utils/models/image_object.dart';
import 'package:clipious/utils/video_post_processing.dart'
    show privateVideoString;
import 'package:clipious/videos/models/adaptive_format.dart';
import 'package:clipious/videos/models/format_stream.dart';
import 'package:clipious/videos/models/music_metadata.dart';
import 'package:clipious/videos/models/video.dart';
import 'package:clipious/videos/models/watch_video_selection.dart';
import 'package:crypto/crypto.dart';

part 'saved_music_playlist_cache.dart';
part 'discovery_grid_loading.dart';
part 'alternate_upload_preparation.dart';
part 'manual_music_versions.dart';
part 'similar_radio_songs.dart';

/// Music browsing through the selected Invidious instance's standard API.
/// Unsupported YouTube Music feeds never fall back to Google's catalog.
class InvidiousMusicCatalogService extends MusicCatalogService {
  final Service? _service;
  final MusicSimilarityProvider _similarity;
  final DateTime Function() _now;
  _SavedPlaylistScope? _savedPlaylists;
  final _artistReleaseCooldown = _ArtistPageCooldown();
  final _artistUploadsCooldown = _ArtistPageCooldown();
  ({Object owner, BackendPlayback route, DateTime until})? _alternateCooldown;

  InvidiousMusicCatalogService(
      {Service? api,
      DateTime Function()? now,
      MusicSimilarityProvider? similarity})
      : _similarity = similarity ?? MusicSimilarityProvider(),
        _service = api,
        _now = now ?? DateTime.now;

  static final _videoId = RegExp(r'^[a-zA-Z0-9_-]{11}$');
  static final _channelId = RegExp(r'^UC[a-zA-Z0-9_-]{22}$');
  static final _playlistId = RegExp(r'^(PL|OLAK5uy_|RD)[a-zA-Z0-9_-]+$');

  final _gridPacing =
      Expando<({(String, int, int) route, MusicDiscoveryPacing policy})>();
  final _genreProgress = Expando<_GenreProgress>();

  MusicDiscoveryPacing _pacingFor(Service api, Server server) {
    final route = (
      BackendHealth.connectionFingerprint(server),
      api.sessionRevision,
      NetworkProxy.instance.revision
    );
    final previous = _gridPacing[db];
    if (previous != null && previous.route == route) return previous.policy;
    final policy = MusicDiscoveryPacing(now: _now);
    _gridPacing[db] = (route: route, policy: policy);
    return policy;
  }

  static const _gridCandidateLimit = 20;
  static const _discoveryCandidateLimit = 8;
  static const _additionalDiscoveryCandidates = 4;
  static const _emptyDiscoveryCandidates = 4;
  static const _discoverySongLimit = 6;
  static const _maximumPlaylistPages = 50;
  static const _maximumChartPages = 5;
  static const _maximumChartTracks = 100;

  Future<T> _inSession<T>(
    Future<T> Function(Service, Server, Future<void> Function()) load, {
    Server? expectedServer,
    Server? publicSearchBackup,
    bool speculative = false,
    BackendPlayback? playbackSource,
    bool sourceBound = false,
    Server? originatingAccount,
    bool Function()? speculationCurrent,
  }) async {
    final owner = db;
    final profileId = owner.profileId;
    final proxyRevision = NetworkProxy.instance.revision;
    final api = _service ?? service;
    final revision = api.sessionRevision;
    Future<ActivityInstanceRoute> resolve() =>
        ActivityInstanceRoute.resolve(owner, InstanceActivity.music,
            publicContent: !sourceBound,
            originatingAccount: originatingAccount,
            allowSharedBackups: false);

    const changed = MusicCatalogException(
        'The music connection changed. Retry the request.');
    bool current() =>
        identical(owner, db) &&
        owner.profileId == profileId &&
        api.sessionRevision == revision &&
        !NetworkProxy.instance.isChanging &&
        NetworkProxy.instance.revision == proxyRevision;
    if (speculative) {
      await MusicStartupPriority.waitForBackground(checkCurrent: () async {
        _requireCurrentDiscovery(speculationCurrent);
        if (!current()) throw changed;
      });
    }
    final operation = await resolve();
    final Server selected;
    if (playbackSource != null) {
      // Music video and replacement-upload searches belong to the admitted
      // recording. A playback-only sharing grant does not admit catalog use.
      selected = playbackSource.isInstanceFallback
          ? playbackSource.server
          : playbackSource.preferredServer;
      if (playbackSource.server.profileId != profileId ||
          !playbackSource.isAdmitted(owner) ||
          !BackendPlayback(selected).matchesConnection(operation.primary) ||
          selected.gatewayEnabled != operation.primary.gatewayEnabled) {
        throw changed;
      }
    } else if (publicSearchBackup != null) {
      final admitted = operation.backups
          .where(BackendPlayback(publicSearchBackup).matchesConnection)
          .firstOrNull;
      if (admitted == null) throw changed;
      selected = admitted;
    } else {
      selected = operation.primary;
    }
    if (expectedServer != null &&
        !BackendPlayback(expectedServer).matchesConnection(selected)) {
      throw changed;
    }
    final server = await api.preparePlaybackServer(serverOverride: selected);
    final route = BackendPlayback(server);
    Future<void> check() async {
      if (!current()) throw changed;
      if (playbackSource != null && !playbackSource.isAdmitted(owner)) {
        throw changed;
      }
      final effective = await resolve();
      final candidate = publicSearchBackup == null
          ? effective.primary
          : effective.backups.where(route.matchesConnection).firstOrNull;
      if (!current() ||
          candidate == null ||
          !route.matchesConnection(candidate) ||
          candidate.gatewayEnabled != server.gatewayEnabled ||
          (publicSearchBackup != null &&
              (operation.primary.accountId != effective.primary.accountId ||
                  operation.primary.url != effective.primary.url))) {
        throw changed;
      }
    }

    await check();
    final value = speculative
        ? await MusicStartupBudget.speculate(() => load(api, server, check))
        : await load(api, server, check);
    await check();
    return value;
  }

  @override
  Future<List<Server>> publicSearchBackups() async {
    final route = await ActivityInstanceRoute.resolve(
        db, InstanceActivity.music,
        publicContent: true, allowSharedBackups: false);
    return route.backups;
  }

  @override
  Future<MusicCatalogSearchPage> searchPageOn(
    String query,
    MusicCatalogSearchType type,
    int page,
    Server backup, {
    bool Function()? isCurrent,
    bool verifySongs = false,
    void Function(List<MusicCatalogArtistHit>)? onArtistPreview,
  }) =>
      _searchPage(query, type, page,
          isCurrent: isCurrent,
          verifySongs: verifySongs,
          onArtistPreview: onArtistPreview,
          publicSearchBackup: backup);

  Map<String, List<ImageObject>> _savedCovers(Server server) =>
      MusicLibraryService.forProfile(db, server.profileId).coversBySongId;

  List<ImageObject> _playlistPreview(List<Video> videos, Server server) {
    for (final video in videos) {
      if (video.filtered ||
          video.filterHide ||
          video.hasRestrictedDownloadVisibility ||
          video.title?.trim() == privateVideoString) {
        continue;
      }
      final images = stockSongThumbnails(video.videoId, video.videoThumbnails,
          instanceUrl: server.url);
      if (images.isNotEmpty) return images;
    }
    return const [];
  }

  MusicTrack _track(
      Video video, Map<String, List<ImageObject>> savedCovers, Server server,
      {Video? playbackVideo,
      String? albumPlaylistId,
      String? albumTitle,
      bool verifiedRecordingPublisher = false,
      bool hasChartAudioSource = false,
      bool isGenreListing = false,
      bool discoveryPreview = false,
      List<ImageObject> listingThumbnails = const [],
      bool playlistEntry = false,
      bool knownPublic = false,
      bool sourceBound = false,
      bool provisionalPlaylistOrigin = false}) {
    if (!_videoId.hasMatch(video.videoId) ||
        video.title == null ||
        video.title!.trim().isEmpty) {
      throw const MusicCatalogException(
          'The server returned an invalid music track.');
    }
    final author = video.author;
    final uploaderId = normalizeChannelId(video.authorId) ??
        normalizeChannelId(video.authorUrl) ??
        channelIdFromAuthorUrl(video.authorUrl);
    final uploaderHandle = channelHandleFromAuthorUrl(video.authorUrl);
    final isListed = video.hasRestrictedDownloadVisibility ||
            video.title?.trim() == privateVideoString
        ? false
        : video.isListed ?? (knownPublic ? true : null);
    var watchSource = playlistEntry ? video.watchSource : null;
    if (sourceBound || isListed == false) {
      watchSource =
          watchSource?.asBound() ?? WatchVideoAccount.fromServer(server);
    } else if (watchSource == null && isListed == null) {
      if (provisionalPlaylistOrigin) {
        watchSource =
            WatchVideoSelection.bindProvisionalPlaylistMember(video, server)
                .watchSource;
      }
      watchSource ??= WatchVideoAccount.fromServer(server);
    }
    final credits = video.stockArtTrackCredits;
    final uploaderCredit =
        MusicArtistCredit.forAuthor(author, uploaderId, video.authorUrl);
    return MusicTrack(
      videoId: video.videoId,
      title: video.title!,
      artists: author == null || author.isEmpty ? [] : [author],
      artistCredits: credits.isNotEmpty
          ? credits
          : [if (uploaderCredit != null) uploaderCredit],
      uploaderName: author,
      uploaderChannelId: uploaderId,
      uploaderChannelUrl: uploaderHandle == null
          ? null
          : Uri(pathSegments: ['', '@$uploaderHandle']).toString(),
      durationSeconds: video.lengthSeconds,
      playlistIndex: playlistEntry ? video.index : null,
      playlistIndexId: playlistEntry ? video.indexId : null,
      albumPlaylistId: albumPlaylistId,
      albumTitle: albumTitle ?? video.stockArtTrackAlbum,
      thumbnails: savedCovers[video.videoId] ?? const [],
      videoThumbnails: stockSongThumbnails(video.videoId, video.videoThumbnails,
          fallback: listingThumbnails, instanceUrl: server.url),
      isArtTrack: video.isStockArtTrack,
      verifiedRecordingPublisher: verifiedRecordingPublisher,
      hasChartAudioSource: hasChartAudioSource,
      isGenreListing: isGenreListing &&
          isListed != false &&
          (watchSource == null || watchSource.isProvisionalPlaylistOrigin),
      discoveryPreview: discoveryPreview,
      isListed: isListed,
      isUpcoming: video.isUpcoming,
      premiereTimestamp: video.premiereTimestamp,
      liveNow: video.liveNow,
      paid: video.paid,
      premium: video.premium,
      filtered: video.filtered,
      filterHide: video.filterHide,
      watchSource: watchSource,
      playbackVideo: playbackVideo,
    );
  }

  @override
  Future<List<String>> searchSuggestions(String query,
      {bool Function()? isCurrent}) async {
    final text = query.trim();
    if (text.isEmpty || ContentLink.completeWebAddress(text) != null) {
      return const [];
    }
    _requireCurrentDiscovery(isCurrent);
    final suggestions = await _inSession((api, server, checkSession) async {
      final result = await api.getMusicSearchSuggestion(text,
          server: server,
          beforeRequest: () => _checkDiscovery(checkSession, isCurrent));
      if (result.query != text) return const <String>[];

      final seen = <String>{};
      return [
        for (final suggestion in result.suggestions.map((item) => item.trim()))
          if (suggestion.isNotEmpty &&
              ContentLink.completeWebAddress(suggestion) == null &&
              seen.add(suggestion.toLowerCase()))
            suggestion,
      ];
    });
    _requireCurrentDiscovery(isCurrent);
    return suggestions;
  }

  @override
  Future<List<MusicTrack>> searchSongs(String query) => _searchTracks(query);

  @override
  Future<List<Video>> searchAutomaticSongs(String query,
          {String artist = '', String title = ''}) async =>
      (await _searchTracks(query,
              automatic: true, artist: artist, title: title))
          .map((track) => track.toVideo())
          .toList();

  Future<List<MusicTrack>> _searchTracks(String query,
      {bool automatic = false, String artist = '', String title = ''}) async {
    if (query.trim().isEmpty) return [];
    return _inSession((api, server, check) async {
      final covers = _savedCovers(server);
      final results =
          await api.searchMusic(query.trim(), SearchType.video, server, check);
      final rows = results.videos.where((video) =>
          _videoId.hasMatch(video.videoId) &&
          video.title?.trim().isNotEmpty == true &&
          automaticMusicCandidate(video, allowMasked: !automatic));
      final ordered = automatic
          ? rankAutomaticMusicVideos(rows,
              query: query,
              artist: artist,
              title: title,
              recentlyPlayed: MusicAvailabilityHistory.forConnection(db, server)
                  .recentlyPlayed)
          : rows;
      return [
        for (final video in ordered)
          _track(video, covers, server, knownPublic: true)
      ];
    });
  }

  @override
  Future<List<MusicAlbum>> searchAlbums(String query) async => [
        for (final hit
            in (await searchPage(query, MusicCatalogSearchType.albums, 1))
                .hits
                .whereType<MusicCatalogAlbumHit>())
          hit.album,
      ];

  @override
  Future<List<MusicArtist>> searchArtists(String query) async => [
        for (final hit
            in (await searchPage(query, MusicCatalogSearchType.artists, 1))
                .hits
                .whereType<MusicCatalogArtistHit>())
          hit.artist,
      ];

  @override
  Future<List<MusicPlaylist>> searchPlaylists(String query) async => [
        for (final hit
            in (await searchPage(query, MusicCatalogSearchType.playlists, 1))
                .hits
                .whereType<MusicCatalogPlaylistHit>())
          hit.playlist,
      ];

  static MusicArtist _searchArtist(Channel channel) => MusicArtist(
        id: channel.authorId,
        name: channel.author,
        thumbnails: channel.authorThumbnails,
      );

  MusicPlaylist _searchPlaylist(Playlist playlist, Server server,
          {String? id}) =>
      MusicPlaylist(
        id: id ?? playlist.playlistId,
        title: playlist.title,
        author: playlist.author,
        thumbnails: _playlistPreview(playlist.videos, server),
      );

  @override
  Future<List<MusicPlaylist>> findPlaylistsWithSongsInCommon(
      String playlistId, List<String> savedPlaylistIds,
      {WatchVideoAccount? catalogAccount,
      void Function(List<MusicPlaylist>)? onProgress,
      required bool Function() isCurrent}) async {
    if (!isCurrent() || !isMusicPlaylistOverlapCandidate(playlistId)) {
      return const [];
    }
    final candidates = savedPlaylistIds
        .where((id) => id != playlistId && isMusicPlaylistOverlapCandidate(id))
        .toSet()
        .take(musicPlaylistOverlapCandidateLimit)
        .toList();
    if (candidates.isEmpty) return const [];

    final origin = catalogAccount?.resolve(db);
    if (catalogAccount != null && origin == null) return const [];
    return _inSession((api, server, checkSession) async {
      Future<void> check() => _checkDiscovery(checkSession, isCurrent);
      final library = MusicLibraryService.forProfile(db, server.profileId);
      final destination = WatchVideoAccount.fromServer(server);
      bool canRead(String id) {
        if (library.restrictedPlaylistSource(id) != null) return false;
        final bookmark = library.entries
            .where((entry) =>
                entry.kind == MusicLibraryKind.playlist && entry.id == id)
            .firstOrNull;
        if (bookmark == null) return catalogAccount == null;
        if (bookmark.isListed == false) return false;
        if (bookmark.watchSource case final binding?) {
          return binding == destination;
        }
        return bookmark.isListed == true ||
            db.getAccount(server.accountId)?.inUse == true;
      }

      if (library.restrictedPlaylistSource(playlistId) != null ||
          !candidates.any(canRead)) {
        return const <MusicPlaylist>[];
      }
      Future<Playlist?> publicPage(String id, {bool saved = false}) async {
        Future<void> checkPage() async {
          await check();
          if (library.restrictedPlaylistSource(playlistId) != null ||
              saved && !canRead(id)) {
            throw const MusicCatalogException(
                'The music connection changed. Retry the request.');
          }
        }

        // A successful lookup can also resolve unlisted playlists. Require
        // explicit public visibility before using any membership or artwork.
        final page = await api.getMusicPlaylistPage(id, 1, server, checkPage);
        await checkPage();
        if (page.playlistId == id &&
            (page.isListed == false || page.type == invidiousPlaylist)) {
          await library.restrictPlaylist(id, destination);
          return null;
        }
        return page.playlistId == id &&
                page.type != invidiousPlaylist &&
                page.isListed == true &&
                page.videoCount > 0 &&
                page.title.trim().isNotEmpty
            ? page
            : null;
      }

      Iterable<Video> visibleTracks(Playlist page) =>
          page.videos.where((video) =>
              _videoId.stringMatch(video.videoId) == video.videoId &&
              video.title?.trim().isNotEmpty == true &&
              musicVideoAllowed(video));

      final source = await publicPage(playlistId);
      if (source == null) return const <MusicPlaylist>[];
      final sourceIds =
          visibleTracks(source).map((video) => video.videoId).toSet();
      if (sourceIds.isEmpty) return const <MusicPlaylist>[];

      final matches = <({MusicPlaylist playlist, int shared, int position})>[];
      List<MusicPlaylist> ranked() {
        if (library.restrictedPlaylistSource(playlistId) != null) {
          return const [];
        }
        matches.sort((a, b) {
          final score = b.shared.compareTo(a.shared);
          return score != 0 ? score : a.position.compareTo(b.position);
        });
        return List<MusicPlaylist>.unmodifiable([
          for (final match in matches)
            if (canRead(match.playlist.id)) match.playlist,
        ]);
      }

      // Bounded first-page reads keep the shelf independent of normal
      // playlist loading. Each match still proves actual track membership.
      final transport = HttpRequestCancellation();
      final detach =
          HttpRequestCancellation.current?.onCancel(transport.cancel);
      var next = 0;
      var stopped = false;
      Future<void> lookup(int position) async {
        final id = candidates[position];
        if (!canRead(id)) return;
        try {
          final page = await publicPage(id, saved: true);
          transport.throwIfCancelled();
          if (stopped || page == null) return;
          final tracks = visibleTracks(page).toList();
          final shared = tracks
              .map((video) => video.videoId)
              .where(sourceIds.contains)
              .toSet()
              .length;
          if (shared > 0) {
            matches.add((
              playlist: _searchPlaylist(page.copyWith(videos: tracks), server),
              shared: shared,
              position: position,
            ));
            onProgress?.call(ranked());
          }
        } on InvidiousServiceError catch (error) {
          if (musicDiscoveryMustStop(error)) {
            stopped = true;
            rethrow;
          }
          await check();
        } on FormatException {
          await check();
        } on TypeError {
          await check();
        }
      }

      Future<void> worker() async {
        while (!stopped && !transport.isCancelled && next < candidates.length) {
          await lookup(next++);
        }
      }

      try {
        await transport.run(() => Future.wait([
              for (var lane = 0;
                  lane < _verificationConcurrency(server) &&
                      lane < candidates.length;
                  lane++)
                worker(),
            ], eagerError: true));
      } on InvidiousServiceError catch (error) {
        if (!musicDiscoveryMustStop(error)) rethrow;
      } finally {
        transport.cancel();
        detach?.call();
      }
      await check();
      return ranked();
    }, sourceBound: true, originatingAccount: origin);
  }

  @override
  Future<MusicCatalogSearchPage> searchPage(
    String query,
    MusicCatalogSearchType type,
    int page, {
    bool Function()? isCurrent,
    void Function(List<MusicCatalogArtistHit>)? onArtistPreview,
  }) =>
      _searchPage(query, type, page,
          isCurrent: isCurrent, onArtistPreview: onArtistPreview);

  @override
  Future<MusicCatalogSearchPage> searchVerifiedSongsPage(String query, int page,
          {bool Function()? isCurrent}) =>
      _searchPage(query, MusicCatalogSearchType.songs, page,
          isCurrent: isCurrent, verifySongs: true);

  @override
  Future<MusicCatalogSearchPage> searchSuggestedSongs(String query,
          {required bool Function() isCurrent,
          required void Function(MusicCatalogSearchPage) onProgress}) =>
      _searchPage(query, MusicCatalogSearchType.songs, 1,
          isCurrent: isCurrent,
          verifySongs: true,
          suggestion: true,
          onProgress: onProgress);

  @override
  Future<List<MusicTrack>> searchChartRecordingCandidates(
      String query, bool Function() isCurrent,
      {MusicChartSearchPage? listings,
      required bool Function(MusicTrack) isPlausible}) async {
    final page = await _searchPage(query, MusicCatalogSearchType.songs, 1,
        isCurrent: isCurrent,
        verifySongs: true,
        chartListings: listings,
        chartCandidate: isPlausible);
    return page.hits
        .whereType<MusicCatalogSongHit>()
        .map((hit) => hit.track)
        .toList();
  }

  bool _canSkipChartUpload(
          InvidiousServiceError error, Service api, Server server) =>
      error.statusCode == 500 &&
      !error.responseWasHtml &&
      !error.isGatewayResponse &&
      !error.blocksFurtherFeedRequests &&
      error.retryAfter == null &&
      error.errorCode?.trim().isNotEmpty == true &&
      !isUnavailableBackend(error) &&
      api.musicSpeculationCooldown(server) == null;

  @override
  Future<MusicTrack?> recheckChartRecording(
      String videoId, bool Function() isCurrent,
      {Duration? refreshBudget,
      bool alternateOnly = false,
      bool Function()? needsRecovery}) async {
    if (_videoId.stringMatch(videoId) != videoId || !isCurrent()) return null;
    return _inSession((api, server, checkSession) async {
      if (alternateOnly &&
          (refreshBudget == null ||
              server.backendSelector?.automaticFallback != true)) {
        return null;
      }
      Future<void> check() => _checkDiscovery(checkSession, isCurrent);
      await check();
      try {
        final hit = await MusicStartupPriority.runBackground(
            checkCurrent: check,
            read: () => _verifySearchSong(
                api, server, videoId, _savedCovers(server), isCurrent, check,
                chartRecording: true,
                ranked: true,
                isSelected: needsRecovery,
                selectedBudget: refreshBudget,
                refresh: refreshBudget != null,
                checks: MusicChartChecks()));
        await check();
        return hit?.track;
      } on InvidiousServiceError catch (error) {
        if (!_canSkipChartUpload(error, api, server)) rethrow;
        await check();
        return null;
      }
    });
  }

  @override
  Future<List<MusicTrack>> searchRankedChartCandidates(
      String query, bool Function() isCurrent,
      {required bool Function(MusicTrack) isPlausible,
      MusicChartSearchPage? listings,
      bool Function(MusicTrack)? isPreferred,
      required Comparator<MusicTrack> compare}) async {
    final page = await _searchPage(query, MusicCatalogSearchType.songs, 1,
        isCurrent: isCurrent,
        verifySongs: true,
        chartListings: listings,
        chartCandidate: isPlausible,
        preferredChartCandidate: isPreferred,
        rankChartCandidates: compare);
    return page.hits
        .whereType<MusicCatalogSongHit>()
        .map((hit) => hit.track)
        .toList();
  }

  @override
  Future<MusicCatalogSearchPage> searchPageProgressively(
    String query,
    MusicCatalogSearchType type,
    int page, {
    bool Function()? isCurrent,
    Server? backup,
    bool verifySongs = false,
    required void Function(MusicCatalogSearchPage) onProgress,
    void Function(MusicCatalogSearchPage, Duration validFor)? onCached,
    void Function(List<MusicCatalogArtistHit>)? onArtistPreview,
  }) =>
      _searchPage(query, type, page,
          isCurrent: isCurrent,
          verifySongs: verifySongs,
          onProgress: onProgress,
          onCached: onCached,
          onArtistPreview: onArtistPreview,
          publicSearchBackup: backup);

  Future<MusicCatalogSearchPage> _searchPage(
    String query,
    MusicCatalogSearchType type,
    int page, {
    bool Function()? isCurrent,
    void Function(List<MusicCatalogArtistHit>)? onArtistPreview,
    bool verifySongs = false,
    void Function(MusicCatalogSearchPage)? onProgress,
    void Function(MusicCatalogSearchPage, Duration validFor)? onCached,
    Server? publicSearchBackup,
    bool suggestion = false,
    MusicChartSearchPage? chartListings,
    bool Function(MusicTrack)? chartCandidate,
    bool Function(MusicTrack)? preferredChartCandidate,
    Comparator<MusicTrack>? rankChartCandidates,
  }) async {
    if (page < 1) throw ArgumentError.value(page, 'page');
    _requireCurrentDiscovery(isCurrent);
    final text = query.trim();
    if (text.isEmpty) {
      return const MusicCatalogSearchPage(hits: [], rawKeys: []);
    }
    final searchType = switch (type) {
      MusicCatalogSearchType.all => SearchType.all,
      MusicCatalogSearchType.songs => SearchType.video,
      MusicCatalogSearchType.artists => SearchType.channel,
      MusicCatalogSearchType.albums ||
      MusicCatalogSearchType.playlists =>
        SearchType.playlist,
    };
    Future<MusicCatalogSearchPage> load(Service api, Server server,
        Future<void> Function() checkSession) async {
      Future<void> check() => _checkDiscovery(checkSession, isCurrent);
      Future<List<Object?>> fetchRows() =>
          api.searchMusicPage(text, searchType, page,
              server: server, beforeRequest: check);
      final chartPage = chartListings == null
          ? null
          : await chartListings.read((
              searchType,
              page,
              db,
              db.profileId,
              db.getSettings(browsingCountry)?.value,
              BackendHealth.connectionFingerprint(server),
              api,
              api.sessionRevision,
              NetworkProxy.instance.revision,
            ), text, fetchRows);
      final rows = chartPage?.rows ?? await fetchRows();
      await check();
      final hits = <String, MusicCatalogSearchHit?>{};
      final rawKeys = <String>[];
      final toVerify = <(String, String, String?)>[];
      final progressiveSongs = verifySongs &&
          type == MusicCatalogSearchType.songs &&
          onProgress != null;
      final requestedSong = progressiveSongs && chartCandidate == null
          ? _songSearchKey(text)
          : '';
      final spelling =
          requestedSong.isEmpty ? null : MusicSongSearchMatcher(requestedSong);
      final exactSongs = <(String, String, String?)>[];
      final nearSongs = <(String, String, String?)>[];
      final chartSnippets = <String, MusicTrack>{};
      final jointBylines = <String>{};
      final listingThumbnails = <String, List<ImageObject>>{};
      final preview =
          type == MusicCatalogSearchType.artists ? onArtistPreview : null;
      final covers = _savedCovers(server);
      final hideFilters =
          db.getAllFilters().where((filter) => filter.hideFromFeed).toList();
      for (final row in rows) {
        if (row is! Map<String, Object?>) continue;
        final identity = _searchIdentity(row);
        if (identity == null) continue;
        final (kind, id) = identity;
        final key = MusicCatalogSearchHit.keyFor(kind, id);
        rawKeys.add(key);
        if (hits.containsKey(key) ||
            (type != MusicCatalogSearchType.all && type != kind)) {
          continue;
        }
        try {
          switch (kind) {
            case MusicCatalogSearchType.songs:
              if (verifySongs) {
                if (chartPage?.checks.skip(id) == true) {
                  break;
                }
                // Full details supply the display fields. A partial search
                // snippet with a valid ID can still identify a song.
                final snippet = chartCandidate != null
                    ? Video.fromJson(row)
                    : Video.fromJson({
                        for (final key in [
                          'isUpcoming',
                          'premiereTimestamp',
                          'liveNow',
                          'paid',
                          'premium',
                          'isListed',
                          'lengthSeconds'
                        ])
                          key: row[key],
                        if (row['title'] is String) 'title': row['title'],
                        'videoId': id,
                      });
                if (!automaticMusicCandidate(snippet)) break;
                final publisher =
                    chartCandidate != null && row['authorVerified'] == true
                        ? normalizeChannelId(snippet.authorId)
                        : null;
                if (chartCandidate != null) {
                  if (chartPage?.checks.unverified.contains((id, publisher)) ==
                          true ||
                      snippet.title?.trim().isNotEmpty != true ||
                      isGenreRecordingCollection(snippet)) {
                    break;
                  }
                  final track = _track(snippet, covers, server,
                      knownPublic: true,
                      verifiedRecordingPublisher:
                          row['authorVerified'] == true);
                  if (!chartCandidate(track)) break;
                  if (rankChartCandidates != null) {
                    chartSnippets[key] = track;
                    if (row['authorId'] == '' &&
                        track.verifiedRecordingPublisher) {
                      jointBylines.add(key);
                    }
                  }
                  listingThumbnails[key] = track.videoThumbnails;
                } else if (row['videoThumbnails'] case final List images) {
                  listingThumbnails[key] = [
                    for (final image in images.take(16))
                      if (image
                          case {
                            'url': String url,
                            'width': int width,
                            'height': int height
                          })
                        ImageObject(null, url, width, height),
                  ];
                }
                hits[key] = null;
                if (spelling != null && snippet.title != null) {
                  final (title, artist) = musicRecordingIdentity(snippet.title!,
                      row['author'] is String ? row['author'] as String : '');
                  if (_exactSongQuery(requestedSong, title, artist)) {
                    exactSongs.add((key, id, null));
                    break;
                  }
                  if (spelling.songDistance(title, [artist]) != null) {
                    nearSongs.add((key, id, null));
                    break;
                  }
                }
                toVerify.add((key, id, publisher));
                break;
              }
              final video = Video.fromJson(row);
              if (video.title?.trim().isNotEmpty == true &&
                  automaticMusicCandidate(video) &&
                  !hideFilters.any((filter) => filter.filterVideo(video))) {
                hits[key] = MusicCatalogSongHit(
                    _track(video, covers, server, knownPublic: true));
              }
            case MusicCatalogSearchType.albums:
              if (row['title'] case final String title
                  when title.trim().isNotEmpty) {
                final author = row['author'];
                final credit = MusicArtistCredit.forAuthor(
                    author is String ? author : null,
                    row['authorId'] as String?,
                    row['authorUrl'] as String?);
                final thumbnail = row['playlistThumbnail'];
                hits[key] = MusicCatalogAlbumHit(MusicAlbum(
                  id: id,
                  title: title,
                  artists: [
                    if (author is String && author.trim().isNotEmpty) author
                  ],
                  artistLinks: [
                    if (credit?.id case final artistId?)
                      MusicArtist(id: artistId, name: credit!.name)
                  ],
                  thumbnails: [
                    if (thumbnail is String &&
                        invidiousImageUrl(thumbnail, server) != null)
                      ImageObject(null, thumbnail, 0, 0),
                  ],
                ));
              }
            case MusicCatalogSearchType.artists:
              // Reserve the wire position before verification finishes.
              hits[key] = null;
              // Topic metadata in the index can survive a broken channel endpoint.
              if (row case {'author': final String name, 'autoGenerated': true}
                  when name.trim().toLowerCase().endsWith(_topicSuffix)) {
                hits[key] = MusicCatalogArtistHit(_searchRowArtist(
                    id, name, row['authorThumbnails'], server));
                break;
              }
              toVerify.add((key, id, null));
            case MusicCatalogSearchType.playlists:
              final playlist = Playlist.fromJson(row);
              if (playlist.title.trim().isNotEmpty) {
                hits[key] = MusicCatalogPlaylistHit(
                    _searchPlaylist(playlist, server, id: id));
              }
            case MusicCatalogSearchType.all:
              break;
          }
        } on TypeError {
          // An isolated malformed row cannot hide the rest of the wire page.
          continue;
        } on FormatException {
          continue;
        }
      }
      // Only dispatch order changes. The result map retains wire order, and
      // even exact snippets require full Music category verification.
      if (suggestion) {
        toVerify
          ..clear()
          ..addAll(exactSongs
              .followedBy(nearSongs)
              .take(_verificationConcurrency(server)));
      } else {
        if (nearSongs.isNotEmpty) toVerify.insertAll(0, nearSongs);
        if (exactSongs.isNotEmpty) toVerify.insertAll(0, exactSongs);
      }
      if (chartCandidate != null &&
          rankChartCandidates == null &&
          toVerify.length > 8) {
        throw const MusicChartRecordingAmbiguous();
      }
      if (rankChartCandidates != null && toVerify.length > 1) {
        final wireOrder = {
          for (final (index, row) in toVerify.indexed) row.$1: index
        };
        toVerify.sort((a, b) {
          final order =
              rankChartCandidates(chartSnippets[a.$1]!, chartSnippets[b.$1]!);
          return order != 0
              ? order
              : wireOrder[a.$1]!.compareTo(wireOrder[b.$1]!);
        });
        if (toVerify.length > 8) toVerify.removeRange(8, toVerify.length);
      }
      // Bound detail lookups for a server-controlled page. Advancing past a
      // partially verified page would silently skip possible matches.
      if (verifySongs && toVerify.length > 50) {
        throw const MusicCatalogException(
            'The instance returned too many songs to verify on one page.');
      }

      void rememberBackupOrigin(Iterable<MusicCatalogSearchHit> results) {
        if (publicSearchBackup == null) return;
        api.rememberMusicSearchOrigin(
            server,
            [
              for (final hit in results.whereType<MusicCatalogSongHit>())
                if (hit.track.isListed == true && hit.track.watchSource == null)
                  hit.id,
            ],
            verified: verifySongs);
      }

      final sourceKeys = List<String>.unmodifiable(rawKeys);
      var publishedHits = 0;
      void publishProgress() {
        if (onProgress == null && preview == null) return;
        _requireCurrentDiscovery(isCurrent);
        // Map insertion order retains the source ranking even when a later
        // result is ready before an earlier recording or channel.
        final snapshot = List<MusicCatalogSearchHit>.unmodifiable(
            hits.values.whereType<MusicCatalogSearchHit>());
        if (progressiveSongs &&
            publicSearchBackup == null &&
            snapshot.isNotEmpty) {
          // Even rejected details use a cache slot. Keep the leading row and
          // the first verified matches in lookup order warm through the tail.
          final first = snapshot.first.id;
          api.prioritizePreparedMusic([first].followedBy(toVerify
              .where((row) => row.$2 != first && hits[row.$1] != null)
              .map((row) => row.$2)));
        }
        if (snapshot.length <= publishedHits) return;
        publishedHits = snapshot.length;
        rememberBackupOrigin(snapshot);
        onProgress?.call(MusicCatalogSearchPage(
            hits: snapshot, rawKeys: sourceKeys, rawCount: rows.length));
        preview?.call(List<MusicCatalogArtistHit>.unmodifiable(
            snapshot.whereType<MusicCatalogArtistHit>()));
      }

      final concurrency = _verificationConcurrency(server);
      var verifying = true;
      bool verificationCurrent() => verifying && isCurrent?.call() != false;
      Future<void> checkVerification() =>
          _checkDiscovery(checkSession, verificationCurrent);
      final transport = HttpRequestCancellation();
      final detach =
          HttpRequestCancellation.current?.onCancel(transport.cancel);
      // Ranked charts and progressive Music-only searches can use a verified
      // peer even if another detail request fails. Bound the wait for it.
      final canUsePartialSongs =
          rankChartCandidates != null || progressiveSongs;
      final finishVerification = Completer<void>();
      void Function()? cancelVerificationTimer;
      void Function()? cancelRecoveryTimer;
      var preferredFound = false;
      var preferredReady = false;
      Future<void>? recovery;
      (Object, StackTrace)? recoveryFailure;
      bool hasAlternate() => BackendPlayback(server,
              health: api.backendHealth,
              backendRetries: PlaybackInstanceFallback.backendRetries(db))
          .canRetry;

      Future<void> recover(
          MusicChartSearchPage listings, String id, Duration budget) async {
        bool current() =>
            verificationCurrent() && listings.isSelected?.call() == true;
        try {
          await checkVerification();
          final track = await transport.run(() => recheckChartRecording(
              id, current,
              refreshBudget: budget,
              alternateOnly: true,
              needsRecovery: () => !preferredReady));
          if (!current() ||
              preferredReady ||
              track == null ||
              track.videoId != id ||
              !track.hasChartAudioSource ||
              !track.verifiedRecordingPublisher ||
              preferredChartCandidate?.call(track) != true) {
            return;
          }
          final hit = MusicCatalogSongHit(track);
          hits[hit.key] = hit;
          preferredFound = preferredReady = true;
          if (!finishVerification.isCompleted) finishVerification.complete();
        } catch (error, trace) {
          if (!current() || finishVerification.isCompleted) return;
          if (isBackendRetryable(error) &&
              !musicDiscoveryMustStop(error) &&
              (error is! InvidiousServiceError ||
                  !error.responseWasHtml &&
                      !error.isGatewayResponse &&
                      error.retryAfter == null)) {
            recoveryFailure = (error, trace);
          } else {
            finishVerification.completeError(error, trace);
          }
        }
      }

      void startRecovery(MusicChartSearchPage listings) {
        if (!verificationCurrent() ||
            preferredFound ||
            finishVerification.isCompleted) {
          return;
        }
        final budget = listings.selectedBudget;
        if (budget == null || budget <= Duration.zero || !hasAlternate()) {
          return;
        }
        final id = listings.claimIncompleteArtistUpload();
        if (id != null) recovery = recover(listings, id, budget);
      }

      const grace = Duration(milliseconds: 650);
      void finishSoon() {
        // A verified upload can arrive just before the whole row times out.
        // Waiting for a better copy must not discard that recording.
        final remaining = chartListings?.timeRemaining?.call();
        if (preferredReady && remaining != null && remaining <= grace) {
          cancelVerificationTimer?.call();
          if (!finishVerification.isCompleted) finishVerification.complete();
          return;
        }
        cancelVerificationTimer ??= rankChartCandidates == null
            ? Timer(grace, finishVerification.complete).cancel
            : MusicStartupPriority.scheduleBackgroundTimeout(
                grace, finishVerification.complete);
      }

      final reusePrepared =
          rankChartCandidates != null && chartListings?.retry == false;
      final offerMenuUpload = chartListings?.onVerifiedMenuUpload;
      final deferredMenuUploads = <MusicTrack>[];
      Future<void> verify((String, String, String?) candidate) async {
        final (key, id, publisher) = candidate;
        MusicTrack? menuUpload;
        final result = await transport.run(() =>
            MusicStartupPriority.runBackground(
                checkCurrent: checkVerification,
                read: () => verifySongs
                    ? _verifySearchSong(api,
                        server, id, covers, verificationCurrent, checkVerification,
                        chartRecording: chartCandidate != null,
                        checks: chartPage?.checks,
                        ranked: rankChartCandidates != null,
                        onMenuUpload: offerMenuUpload == null
                            ? null
                            : (track) => menuUpload = track,
                        isSelected: chartListings?.isSelected,
                        selectedBudget: toVerify.length == 1 &&
                                rankChartCandidates != null &&
                                query == chartListings?.baseQuery &&
                                preferredChartCandidate != null
                            ? chartListings?.selectedBudget
                            : null,
                        reusePrepared: reusePrepared,
                        listingThumbnails: listingThumbnails[key] ?? const [],
                        jointListing: jointBylines.contains(key)
                            ? chartSnippets[key]
                            : null,
                        verifiedPublisher: publisher)
                    : _verifySearchArtist(api, server, id, checkVerification)));
        if (!verifying) return;
        var upload = menuUpload;
        if (upload != null && chartListings?.isSelected?.call() == true) {
          // A tap can reuse the final session check without delaying playback
          // or interrupting its search for a recording with an audio source.
          deferredMenuUploads.add(upload);
          upload = null;
        }
        if (onProgress != null || preview != null || upload != null) {
          await checkVerification();
          _requireCurrentDiscovery(verificationCurrent);
        }
        hits[key] = result;
        final menuReady =
            upload != null && offerMenuUpload?.call(upload) == true;
        if (menuReady ||
            result is MusicCatalogSongHit &&
                preferredChartCandidate?.call(result.track) == true) {
          preferredFound = true;
          preferredReady |= menuReady ||
              result is MusicCatalogSongHit && result.track.hasChartAudioSource;
          cancelRecoveryTimer?.call();
          finishSoon();
        } else if (result == null &&
            rankChartCandidates != null &&
            !preferredFound &&
            cancelRecoveryTimer == null) {
          final remaining = chartListings?.timeRemaining?.call();
          if (remaining != null &&
              remaining > Duration.zero &&
              chartListings != null &&
              chartListings.incompleteArtistUpload != null &&
              hasAlternate()) {
            // Race a single exact upload against the slow primary. A failed
            // alternate must not discard a valid peer still in flight.
            final half = remaining ~/ 2;
            cancelRecoveryTimer =
                MusicStartupPriority.scheduleBackgroundTimeout(
                    half < grace ? half : grace, () {
              if (chartListings.isSelected?.call() == true) {
                startRecovery(chartListings);
              } else {
                unawaited(chartListings.firstSelection
                    ?.then((_) => startRecovery(chartListings)));
              }
            });
          }
        }
        publishProgress();
      }

      var next = 0;
      var dispatchLimit = toVerify.length;
      (InvidiousServiceError, StackTrace)? incompleteVerification;
      (Object, StackTrace)? verificationFailure;
      final checks = rankChartCandidates == null ? null : chartPage?.checks;
      var active = 0;
      Future<void> verifyRemaining() async {
        try {
          while (next < dispatchLimit) {
            _requireCurrentDiscovery(verificationCurrent);
            if (checks != null &&
                chartListings?.retry != true &&
                active >= checks.failures.remaining) {
              return;
            }
            final row = toVerify[next++];
            active++;
            try {
              await verify(row);
              checks?.failures.record(checks.incomplete.contains(row.$2));
              if (preferredReady ||
                  preferredFound && incompleteVerification != null) {
                dispatchLimit = next;
              }
            } on InvidiousServiceError catch (error, trace) {
              if (!verifying ||
                  !canUsePartialSongs ||
                  !_canSkipChartUpload(error, api, server)) {
                rethrow;
              }
              // A broken upload can precede a good copy on the same page.
              // Share at most two more checks within the existing grace period.
              if (incompleteVerification != null || preferredFound) {
                dispatchLimit = next;
              } else if (dispatchLimit > next + 2) {
                dispatchLimit = next + 2;
              }
              incompleteVerification ??= (error, trace);
              // Start the grace period before dispatching recovery lookups.
              // Both workers can stall while a verified preview is visible.
              finishSoon();
            } finally {
              active--;
            }
          }
        } catch (error, trace) {
          // A late failure stops the other worker before it dispatches again.
          // Its resulting cancellation must not replace the original failure.
          final (cause, stack) = verificationFailure ??= (error, trace);
          verifying = false;
          Error.throwWithStackTrace(cause, stack);
        }
      }

      try {
        await check();
        publishProgress();
        final workers = Future.wait<void>([
          for (var lane = 0;
              lane < concurrency && lane < toVerify.length;
              lane++)
            verifyRemaining(),
        ], eagerError: true);
        if (!canUsePartialSongs) {
          await workers;
        } else {
          await Future.any<void>([
            workers.then((_) async {
              if (!preferredFound && recovery != null) await recovery;
              if (!preferredFound && recoveryFailure != null) {
                final (error, trace) = recoveryFailure!;
                Error.throwWithStackTrace(error, trace);
              }
            }),
            finishVerification.future
          ]);
        }
      } finally {
        cancelVerificationTimer?.call();
        cancelRecoveryTimer?.call();
        // A fatal response ends the page immediately and forbids any remaining
        // verification from retrying or following redirects.
        verifying = false;
        transport.cancel();
        detach?.call();
      }
      await check();
      for (final upload in deferredMenuUploads) {
        offerMenuUpload?.call(upload);
      }
      final results = hits.values.whereType<MusicCatalogSearchHit>().toList();
      if (incompleteVerification case (final error, final trace)) {
        // Keep published rows playable but let Retry repeat this page.
        if (rankChartCandidates == null) {
          Error.throwWithStackTrace(error, trace);
        }
        throw MusicChartCandidatesIncomplete(
            results.whereType<MusicCatalogSongHit>().map((hit) => hit.track));
      }
      rememberBackupOrigin(results);
      return MusicCatalogSearchPage(
          hits: results, rawKeys: rawKeys, rawCount: rows.length);
    }

    return _inSession((api, server, checkSession) {
      Future<MusicCatalogSearchPage> fetch() => load(api, server, checkSession);
      if (onCached == null ||
          page != 1 ||
          publicSearchBackup != null ||
          MusicStartupPriority.forSelectedPlayback) {
        return fetch();
      }
      return api.musicPages.search(
          query: text,
          type: type,
          verifySongs: verifySongs,
          server: server,
          checkCurrent: () => _checkDiscovery(checkSession, isCurrent),
          fetch: fetch,
          onCached: onCached);
    }, publicSearchBackup: publicSearchBackup);
  }

  // Some artists publish their official videos under the default
  // People & Blogs category. Require the artist's own verified byline.
  static final _officialArtistVideo = RegExp(
      r'^(.+?)\s+[-–—]\s+.+\s+[\[(]official (?:(?:lyrics?|music) )?video[\])]\s*$',
      caseSensitive: false);

  Future<MusicCatalogSongHit?> _verifySearchSong(
      Service api,
      Server server,
      String id,
      Map<String, List<ImageObject>> covers,
      bool Function() isCurrent,
      Future<void> Function() check,
      {List<ImageObject> listingThumbnails = const [],
      bool chartRecording = false,
      MusicChartChecks? checks,
      bool ranked = false,
      void Function(MusicTrack)? onMenuUpload,
      Duration? selectedBudget,
      bool Function()? isSelected,
      bool refresh = false,
      bool reusePrepared = false,
      MusicTrack? jointListing,
      String? verifiedPublisher}) async {
    try {
      final ready =
          reusePrepared ? api.preparedChartRecording(id, server) : null;
      var detailsVerifiedPublisher = ready?.$2 ?? false;
      var refreshed = refresh;
      void verified(bool value) => detailsVerifiedPublisher = value;
      final video = ready?.$1 ??
          (selectedBudget == null
              ? await _discoveryVideo(api, server, id, isCurrent, check,
                  onAuthorVerified: chartRecording ? verified : null)
              : await MusicPlaybackTrace.browsing(() => api
                  .selectedChartMetadata(id, server, selectedBudget,
                      refresh: refresh,
                      check: check,
                      isCurrent: () =>
                          isCurrent() && isSelected?.call() != false,
                      onAuthorVerified: verified,
                      onAlternate: () => refreshed = true)));
      if (video == null) return null;
      if (video.videoId != id) {
        throw const MusicCatalogException(
            'The server returned another music track.');
      }
      final author = normalizeChannelId(video.authorId);
      final title = video.title?.trim();
      final music = _hasMusicGenre(video);
      if (ranked && checks != null) {
        final incomplete = hasIncompleteMusicMetadata(video);
        if (incomplete && (!isCurrent() || !checks.incomplete.add(id))) {
          return null;
        }
        final menuCandidate = onMenuUpload != null &&
            !incomplete &&
            video.lengthSeconds == 0 &&
            video.hasEmptyPlaybackFormats &&
            (music || video.genre?.trim().isNotEmpty != true) &&
            musicVideoAllowed(video);
        if ((incomplete || menuCandidate) &&
            !refreshed &&
            detailsVerifiedPublisher &&
            video.canRoutePublicly &&
            author != null &&
            title?.isNotEmpty == true &&
            !isGenreRecordingCollection(video)) {
          final upload =
              _track(video, covers, server, verifiedRecordingPublisher: true);
          if (incomplete) checks.incompleteArtistUploads.add(upload);
          onMenuUpload?.call(upload);
        }
        if (incomplete) return null;
      }
      final verifiedRecording = chartRecording &&
          author != null &&
          (detailsVerifiedPublisher ||
              author == verifiedPublisher ||
              jointListing != null &&
                  verifiedJointChartUpload(
                      jointListing, id, title ?? '', video.author ?? '')) &&
          (ranked ||
              hasMusicVideoLabel(video, allowPublisherName: false) ||
              RegExp(r'\bofficial audio\b', caseSensitive: false)
                  .hasMatch(video.title ?? '') ||
              video.author?.trim().toLowerCase().endsWith(_topicSuffix) ==
                  true);
      final credit = ranked &&
              verifiedRecording &&
              detailsVerifiedPublisher &&
              video.isListed == true &&
              video.genre?.trim().toLowerCase() == 'people & blogs'
          ? _officialArtistVideo.firstMatch(title ?? '')?.group(1)
          : null;
      final artistVideo = credit != null &&
          musicRecordingLabel(credit) ==
              musicRecordingLabel(video.author ?? '') &&
          _hasAudioSource(video, server);
      if (!music && !artistVideo && video.genre?.trim().isNotEmpty == true ||
          chartRecording && isGenreRecordingCollection(video) ||
          !automaticMusicCandidate(video) ||
          db.getAllFilters().any((filter) => filter.filterVideo(video))) {
        if (ranked && isCurrent()) checks?.rejected.add(id);
        return null;
      }
      if (title == null || title.isEmpty) return null;
      if (!music && !verifiedRecording) {
        // Another search can establish the publisher for the same upload.
        if (ranked && isCurrent()) {
          checks?.unverified.add((id, verifiedPublisher));
        }
        return null;
      }
      final hasChartAudio = artistVideo ||
          ranked && verifiedRecording && _hasAudioSource(video, server);
      return MusicCatalogSongHit(_track(video, covers, server,
          listingThumbnails: listingThumbnails,
          knownPublic: true,
          hasChartAudioSource: hasChartAudio,
          verifiedRecordingPublisher: verifiedRecording));
    } on InvidiousServiceError catch (error) {
      final malformed = error.statusCode == 200;
      if (musicDiscoveryMustStop(error) ||
          error.responseWasHtml ||
          !(error.isUnavailableMusicRecording || malformed)) {
        rethrow;
      }
      if (error.isUnavailableMusicRecording && isCurrent()) {
        checks?.rejected.add(id);
      }
      return null;
    } on MusicCatalogException {
      // Mismatched details do not establish the requested recording's genre.
      return null;
    } on TypeError {
      return null;
    } on FormatException {
      return null;
    }
  }

  Future<MusicCatalogArtistHit?> _verifySearchArtist(Service api, Server server,
      String id, Future<void> Function() check) async {
    try {
      final channel = await api.getMusicArtistChannel(id, server, check);
      return channel == null
          ? null
          : MusicCatalogArtistHit(_searchArtist(channel));
    } on InvidiousServiceError catch (error) {
      // A removed or broken channel can still be present in the search index.
      final brokenChannel = error.statusCode == 500 &&
          !error.responseWasHtml &&
          error.errorCode?.trim().isNotEmpty == true &&
          error.retryAfter == null;
      if (musicDiscoveryMustStop(error) ||
          !(const {404, 410}.contains(error.statusCode) || brokenChannel)) {
        rethrow;
      }
      return null;
    } on TypeError {
      return null;
    } on FormatException {
      return null;
    }
  }

  static int _verificationConcurrency(Server server) =>
      MusicRecommendationPlayability.verificationConcurrency(server.url);

  static final _songSeparator = RegExp(r' [-–—] ');
  static String _songSearchKey(String value) =>
      normalizeMusicSearchText(musicRecordingLabel(value))
          .replaceAll(_songSeparator, ' ');

  static bool _exactSongQuery(String query, String recording, String credit) {
    final song = _songSearchKey(recording);
    if (song.isEmpty) return false;
    if (query == song) return true;
    final artist = _songSearchKey(credit);
    return artist.isNotEmpty &&
        (query == '$artist $song' ||
            query == '$song $artist' ||
            query == '$song by $artist');
  }

  static (MusicCatalogSearchType, String)? _searchIdentity(
      Map<String, Object?> row) {
    switch (row) {
      case {'type': 'video', 'videoId': final String id}
          when _videoId.hasMatch(id):
        return (MusicCatalogSearchType.songs, id);
      case {'type': 'channel', 'authorId': final String id}
          when _channelId.hasMatch(id):
        return (MusicCatalogSearchType.artists, id);
      case {'type': 'playlist', 'playlistId': final String rawId}
          when row['isListed'] != false:
        final id = rawId.startsWith('VL') ? rawId.substring(2) : rawId;
        if (validMusicAlbumPlaylistId(id) != null) {
          return (MusicCatalogSearchType.albums, id);
        }
        return _playlistId.hasMatch(id) && !id.startsWith('OLAK')
            ? (MusicCatalogSearchType.playlists, id)
            : null;
      default:
        return null;
    }
  }

  // Do not override getTrendingSongs. Invidious's trending endpoint can ignore
  // type=Music and return general livestreams. The inherited unsupported result
  // keeps unrelated videos out of Music without another catalog or fallback.

  @override
  Future<List<MusicTrack>> getDiscoverySongs(
          {String? artist,
          int Function(List<MusicTrack>)? gridSlotsNeeded,
          Set<String> excludeVideoIds = const {},
          bool includePlaybackWindow = false,
          bool Function()? isCurrent,
          void Function(InvidiousServiceError)? onInstanceFailure,
          void Function(List<MusicTrack>)? onPartialResults}) =>
      _verifiedSongSearch(
          artist: artist,
          allowChartFallback: true,
          gridSlotsNeeded: gridSlotsNeeded,
          excludeVideoIds: excludeVideoIds,
          includePlaybackWindow: includePlaybackWindow,
          onInstanceFailure: onInstanceFailure,
          onPartialResults: onPartialResults,
          isCurrent: isCurrent);

  @override
  Future<List<MusicTrack>> getMoreDiscoverySongs(
          {String? artist,
          String? interest,
          required int page,
          int Function(List<MusicTrack>)? gridSlotsNeeded,
          required Set<String> excludeVideoIds,
          required bool Function() isCurrent,
          required void Function(int) onNextPage,
          required void Function(InvidiousServiceError) onInstanceFailure,
          required void Function(List<MusicTrack>) onPartialResults}) =>
      _verifiedSongSearch(
          artist: artist,
          interest: interest,
          searchPage: page,
          onNextPage: onNextPage,
          gridSlotsNeeded: gridSlotsNeeded,
          excludeVideoIds: excludeVideoIds,
          includePlaybackWindow: true,
          onInstanceFailure: onInstanceFailure,
          onPartialResults: onPartialResults,
          isCurrent: isCurrent);

  @override
  Future<List<MusicTrack>> getInterestSongs(String interest,
          {int page = 1,
          void Function(int)? onNextPage,
          int Function(List<MusicTrack>)? gridSlotsNeeded,
          Set<String> excludeVideoIds = const {},
          bool includePlaybackWindow = false,
          bool Function()? isCurrent,
          void Function(InvidiousServiceError)? onInstanceFailure,
          void Function(List<MusicTrack>)? onPartialResults}) =>
      _verifiedSongSearch(
          interest: interest,
          searchPage: page,
          onNextPage: onNextPage,
          gridSlotsNeeded: gridSlotsNeeded,
          excludeVideoIds: excludeVideoIds,
          includePlaybackWindow: includePlaybackWindow,
          onInstanceFailure: onInstanceFailure,
          onPartialResults: onPartialResults,
          isCurrent: isCurrent);

  @override
  Future<List<MusicTrack>> getGenreSongs(String genre,
      {bool Function()? isCurrent,
      void Function(InvidiousServiceError)? onInstanceFailure}) async {
    if (!musicExploreGenres.contains(genre)) return const [];
    return _verifiedSongSearch(
        genre: genre,
        onInstanceFailure: onInstanceFailure ??
            (failure) {
              if (failure is! MusicDiscoveryIncomplete) throw failure;
            },
        isCurrent: isCurrent);
  }

  @override
  Future<List<MusicTrack>> getEditorialGenreSongs(String genre,
      {required bool Function() isCurrent,
      bool retainPageSpares = false,
      Future<bool> Function(List<MusicTrack>)? hasEnoughRecordings,
      void Function(List<MusicTrack>)? onPartialResults}) async {
    if (!musicExploreGenres.contains(genre)) return const [];
    _requireCurrentDiscovery(isCurrent);
    final editorial = RegExp(r'^RDCLAK5uy_[a-zA-Z0-9_-]{33}$');
    final aliases = musicGenreEditorialAliases[genre] ?? [genre];
    final style = genre.contains('/') ? aliases.first : genre;
    String normalized(String value) =>
        normalizeMusicSearchText(value.trim()).replaceAll('\u2019', "'");
    final names = {
      genre,
      ...aliases
    }.map((name) => RegExp.escape(normalized(name)).replaceAll(' ', r'[ -]+'));
    final label = RegExp(
        r'(?:^|[^\p{L}\p{N}-])(?:' + names.join('|') + r')(?:$|[^\p{L}\p{N}-])',
        unicode: true);
    return _inSession((api, server, checkSession) async {
      String country() => db.getSettings(browsingCountry)?.value ?? 'US';
      final region = country();
      Future<void> check() async {
        await _checkDiscovery(checkSession, isCurrent);
        if (country() != region) throw const HttpRequestCancelled();
      }

      final pinned = region == 'US' ? usMusicGenrePlaylists[genre] : null;
      final full = region == 'US' ? usMusicGenreFullPlaylists[genre] : null;
      // These alternate labels are specific to the checked playlist ID
      // and channel. They never broaden general playlist search.
      final pinnedLabel = switch (genre) {
        'children’s music' => RegExp(r'\bkids songs\b'),
        'soundtrack' => RegExp(r'\bmovie score\b'),
        'drum and bass' => RegExp(r'\bdrum & bass\b'),
        _ => null,
      };
      Stream<({String id, String publisher, String? title})>
          playlists() async* {
        final tried = <String>{};
        // RDCLAK playlists can redirect to overlapping mix windows on
        // NerdVPN and to a failing mix endpoint on DVB. Keep the editorial
        // source available if the regular public list falls short.
        final preferFull = NerdVpnAccess.supports(server) ||
            Uri.tryParse(server.url)?.host ==
                'invidious.dvbeckwitt.duckdns.org';
        final sources = preferFull ? [full, pinned] : [pinned, full];
        for (final source in sources.nonNulls) {
          if (!tried.add(source.id)) continue;
          yield (
            id: source.id,
            publisher: source.publisher,
            title: source == pinned ? usMusicGenreEditorialTitles[genre] : null
          );
        }
        final queries = {
          ...?musicGenreEditorialQueries[genre],
          style,
          '$style essentials',
        };
        for (final query in queries) {
          for (var number = 1; number <= (query == style ? 2 : 1); number++) {
            await check();
            final rows = await api.searchMusicPage(
                query, SearchType.playlist, number,
                server: server, beforeRequest: check);
            await check();
            final matches = <({String id, int size, String title})>[];
            for (final row in rows.whereType<Map<String, Object?>>()) {
              final id = row['playlistId'];
              final title = row['title'];
              final size = row['videoCount'];
              if (row['type'] == 'playlist' &&
                  row['authorId'] == youtubeMusicPublisher &&
                  row['isListed'] != false &&
                  id is String &&
                  editorial.hasMatch(id) &&
                  title is String &&
                  label.hasMatch(normalized(title)) &&
                  size is int &&
                  size > 0) {
                matches.add((id: id, size: size, title: title));
              }
            }
            for (final match in [
              ...matches.where((row) => row.size >= musicGenreCollectionLimit),
              ...matches.where((row) => row.size < musicGenreCollectionLimit),
            ]) {
              if (tried.add(match.id)) {
                yield (
                  id: match.id,
                  publisher: youtubeMusicPublisher,
                  title: match.title
                );
                if (tried.length >= 3) return;
              }
            }
            if (rows.length < 20) break;
          }
        }
      }

      return MusicStartupPriority.runBackground(
          checkCurrent: check,
          read: () async {
            final covers = _savedCovers(server);
            final seen = <String>{};
            final recordings = <(String, String, String), List<Video>>{};
            bool addRecording(Video video) {
              final priority =
                  discoverySourcePriority(video, verifiedPublishers: const {});
              if (priority == 0) return true;
              final identity = discoveryRecordingIdentity(video);
              if (identity == null) return true;
              final key = (identity.channel, identity.artist, identity.title);
              final editions = recordings.putIfAbsent(key, () => []);
              if (editions.any((other) => sameDiscoveryRecording(other, video,
                  verifiedPublishers: const {}))) {
                return false;
              }
              editions.add(video);
              return true;
            }

            final songs = <MusicTrack>[];
            Future<bool> enough() async {
              final snapshot = List<MusicTrack>.unmodifiable(songs);
              onPartialResults?.call(snapshot);
              final full = hasEnoughRecordings == null
                  ? songs.length >= musicGenreCollectionLimit
                  : await hasEnoughRecordings(snapshot);
              await check();
              return full;
            }

            await for (final source in playlists()) {
              final id = source.id;
              final tails = <String>{};
              String? continuation;
              final positions = _PlaylistSourcePositions();
              // A native mix often returns eleven rows including the prior
              // tail. Bound requests and stop if the server repeats a window.
              for (var batch = 0; batch < 7; batch++) {
                await check();
                final ({Playlist page, bool mix}) response;
                List<Video> rows = const [];
                void capture(List<Video> videos) => rows = videos;
                try {
                  if (batch > 0 && continuation == null) {
                    response = (
                      page: await api.getMusicChartPlaylistPage(
                          id, batch + 1, server, region, check,
                          onSourceVideos: capture),
                      mix: false
                    );
                  } else {
                    response = await api.getMusicEditorialPage(
                        id, server, region, check,
                        onSourceVideos: capture, continuation: continuation);
                  }
                } on InvidiousServiceError catch (error) {
                  if (!isMissingMusicPlaylist(error)) rethrow;
                  await check();
                  // Keep accepted rows from earlier pages. A retired ID or
                  // missing mix tail need not rule out the next playlist.
                  if (continuation == null &&
                      const {405, 501}.contains(error.statusCode)) {
                    return songs;
                  }
                  break;
                }
                final (:page, :mix) = response;
                await check();
                final author = _nonBlank(page.authordId);
                final title = normalized(page.title);
                if (page.playlistId != id ||
                    page.isListed == false ||
                    !mix && page.isListed != true ||
                    page.type == invidiousPlaylist ||
                    (author != null || !editorial.hasMatch(id)) &&
                        author != source.publisher ||
                    author == null &&
                        (source.title == null ||
                            normalized(source.title!) != title) ||
                    !label.hasMatch(title) &&
                        !(id == pinned?.id &&
                            pinnedLabel?.hasMatch(title) == true)) {
                  throw const MusicPlaylistAccessChanged();
                }
                // A single response can contain over 200 rows. Allow up to
                // three standard pages, checking each window as soon as it
                // fills so a useful first page does not wait for spares.
                // Prefer shorter songs from this unranked page. Keep long
                // works as spares and use the original page for pagination.
                final curated = id == pinned?.id || id == full?.id;
                final window = page.videos.take(3 * _maximumChartTracks);
                bool longWork(Video video) =>
                    (video.lengthSeconds ?? 0) >= 20 * 60;
                final candidates = window
                    .where((video) => !longWork(video))
                    .followedBy(window.where(longWork));
                final alternatives = <Video>[];
                var before = songs.length;
                var filled = false;
                for (final video in candidates) {
                  if (songs.length - before == musicGenreCollectionLimit) {
                    if (filled) return songs;
                    filled = await enough();
                    if (filled && !retainPageSpares) return songs;
                    before = songs.length;
                  }
                  if (_videoId.hasMatch(video.videoId) &&
                      isGenreRecording(video, trustedGenreList: true) &&
                      musicVideoAllowed(video) &&
                      seen.add(video.videoId)) {
                    if (!addRecording(video)) {
                      if (hasEnoughRecordings != null) alternatives.add(video);
                      continue;
                    }
                    songs.add(_track(video, covers, server,
                        playlistEntry: true,
                        isGenreListing: curated,
                        provisionalPlaylistOrigin: true));
                  }
                }
                if (!filled && songs.length > before) {
                  filled = await enough();
                  before = songs.length;
                }
                if (alternatives.isNotEmpty && (!filled || retainPageSpares)) {
                  final remaining = filled
                      ? musicGenreCollectionLimit - (songs.length - before)
                      : alternatives.length;
                  songs.addAll(alternatives.take(remaining).map((video) =>
                      _track(video, covers, server,
                          isGenreListing: curated,
                          playlistEntry: true,
                          provisionalPlaylistOrigin: true)));
                  if (!filled) filled = await enough();
                }
                if (filled) return songs;
                if (!mix) {
                  final count = page.videos.length + page.removedByFilter;
                  // Short RDCLAK windows can redirect to a mix. Prefer the
                  // next source there, but follow numbered public playlists.
                  if (batch >= 2 ||
                      count == 0 ||
                      (count < _maximumChartTracks && editorial.hasMatch(id)) ||
                      !positions.add(rows, count) ||
                      positions.received >= page.videoCount) {
                    break;
                  }
                  continue;
                }
                if (page.videos.isEmpty) break;
                final tail = page.videos.last.videoId;
                if (!_videoId.hasMatch(tail) || !tails.add(tail)) break;
                continuation = tail;
              }
            }
            return songs;
          });
    }, speculative: true, speculationCurrent: isCurrent);
  }

  @override
  Future<List<MusicTrack>> getGenreCollection(String genre,
      {required bool Function() isCurrent,
      MusicGenreContinuation? continuation,
      Future<List<MusicTrack>> Function(List<MusicTrack>)? filterBatch,
      int Function(Iterable<MusicTrack>)? countSlots,
      void Function(List<MusicTrack>)? onPartialResults}) async {
    if (!musicExploreGenres.contains(genre)) return const [];
    _requireCurrentDiscovery(isCurrent);
    return _inSession((api, server, checkSession) async {
      _requireCurrentDiscovery(isCurrent);
      final key = continuation ?? MusicGenreContinuation();
      final scope = (
        genre: genre,
        database: db,
        api: api,
        session: api.sessionRevision,
        source: BackendHealth.connectionFingerprint(server),
        proxy: NetworkProxy.instance.revision,
        region: db.getSettings(browsingCountry)?.value ?? 'US',
        community: communityFilters.revision,
        filters: jsonEncode([
          for (final filter in db.getAllFilters())
            [filter.uuid, filter.toJson(), filter.isTimeAllowed()]
        ]),
      );
      final previous = _genreProgress[key];
      final progress = previous != null && previous.scope == scope
          ? previous
          : _GenreProgress(scope);
      _genreProgress[key] = progress;
      final attempt = ++progress.attempt;
      bool active() =>
          attempt == progress.attempt &&
          identical(_genreProgress[key], progress) &&
          isCurrent();
      Future<void> check() => _checkDiscovery(checkSession, active);
      if (previous != null && !identical(previous, progress)) {
        key.onReset?.call();
      }
      final songs = progress.songs;
      final sources = progress.sources ??= [
        for (final phrase in musicExploreGenreQueries(genre))
          _GenreSearch(phrase),
      ];
      final isAdmissionCurrent = key.isAdmissionCurrent;
      Future<List<MusicTrack>> admit(
          List<MusicTrack> tracks, Future<void> Function() check) async {
        final admitted = await filterBatch!(tracks);
        await check();
        if (admitted is MusicGenreAdmissionInconclusive) {
          progress.inconclusive.addAll(tracks);
          return tracks;
        }
        progress.inconclusive.removeAll(tracks);
        return admitted;
      }

      Future<bool> renew(MusicTrack track) async {
        await check();
        final renewed = await admit([track], check);
        if (renewed.isEmpty) progress.remove(track);
        return renewed.isNotEmpty && !progress.inconclusive.contains(track);
      }

      final warmAdmissions = <MusicTrack>[];
      final pendingAdmissions = <MusicTrack>[];
      for (final track in progress.inconclusive) {
        if (isAdmissionCurrent?.call(track) == true) {
          warmAdmissions.add(track);
        } else {
          pendingAdmissions.add(track);
        }
      }
      if (isAdmissionCurrent != null && filterBatch != null) {
        // Resume from the same metadata even after playback proof expires.
        // Keep probes bounded just like the workers handling new recordings.
        final expired = progress.retained
            .where((track) => !isAdmissionCurrent(track))
            .toList();
        final width = _verificationConcurrency(server);
        for (var i = 0; i < expired.length; i += width) {
          MusicDiscoveryBackoff? backoff;
          await Future.wait(
              expired.skip(i).take(width).map((track) async {
                try {
                  await renew(track);
                } on MusicDiscoveryBackoff catch (error) {
                  backoff ??= error;
                }
              }),
              eagerError: true);
          if (backoff case final error?) throw error;
        }
      }
      int slotCount(Iterable<MusicTrack> rows) =>
          countSlots?.call(rows) ?? rows.length;
      var accepted = slotCount(progress.retained);
      if (filterBatch != null) {
        for (final track in warmAdmissions.followedBy(pendingAdmissions)) {
          if (accepted >= musicGenreCollectionLimit) break;
          if (!await renew(track)) continue;
          final snapshot = List<MusicTrack>.unmodifiable(progress.retained);
          accepted = slotCount(snapshot);
          onPartialResults?.call(snapshot);
        }
      }
      // One useful song per page should still fill the collection. Leave room
      // for overlaps, while bounding work even if playable slots keep expiring.
      const maximumPages = musicGenreCollectionLimit + 10;
      final choco = isChocolateMooInstance(server);
      final metadataFailures = MusicMetadataFailures();
      // Retry an unfinished streak before its next cursor, without repeating
      // searches or admitting the same row twice during this attempt.
      final replay = progress.replay;
      replay.insertAll(0, progress.unfinished);
      progress.unfinished.clear();
      while ((replay.isNotEmpty || sources.isNotEmpty) &&
          accepted < musicGenreCollectionLimit) {
        await check();
        final source = replay.isEmpty ? sources.first : null;
        List<Video> previewListings = const [];
        if (source != null && source.page == null) {
          if (progress.pagesRead >= maximumPages) {
            // Another phrase may still have rows from a page already read.
            sources.removeAt(0);
            continue;
          }
          final rows = await MusicStartupPriority.runBackground(
              checkCurrent: check,
              read: () => api.searchMusicPage(
                  source.query, SearchType.video, source.nextPage,
                  server: server, beforeRequest: check));
          await check();
          progress.pagesRead++;
          if (rows.isEmpty) {
            sources.removeAt(0);
            continue;
          }
          final publishers = <String, String>{};
          final candidates = _discoveryCandidates(rows, server,
              maximumCandidates: rows.length,
              discoveryPublishers: publishers,
              seen: progress.seen,
              genre: genre);
          source.page = _GenrePage(candidates.ids, candidates.musicEvidence,
              publishers, rows.length);
          previewListings = candidates.listings;
        }
        final page = source?.page ?? replay.first;
        List<MusicTrack>? verifiedPreview(int index) {
          if (index >= previewListings.length) return null;
          final listing = previewListings[index];
          final song = key.visiblePreview?.call(listing.videoId);
          if (song == null ||
              song.discoveryPreview ||
              song.playbackVideo != null ||
              song.videoId != listing.videoId ||
              song.title != listing.title ||
              song.durationSeconds != listing.lengthSeconds ||
              song.uploaderName != listing.author ||
              song.uploaderChannelId != listing.authorId ||
              !_channelId.hasMatch(listing.authorId ?? '') ||
              isAdmissionCurrent?.call(song) != true) {
            return null;
          }
          final video = song.toVideo();
          if (!video.canRoutePublicly ||
              !musicVideoAllowed(video) ||
              !musicVideoAllowed(listing) ||
              page.musicEvidence?.call(
                      listing.copyWith(musicMetadata: song.musicMetadata),
                      false) !=
                  true) {
            return null;
          }
          return [song];
        }

        final ready = page.ready;
        var next = page.offset;
        var inFlight = 0;
        var detailFailed = false;
        // Give a sparse response one ordinary search page's worth of ranked
        // candidates per turn. Don't split a run of detail errors or leave a
        // previously started admission behind on retry.
        const turnSize = 20;
        bool yieldTurn() =>
            source != null &&
            sources.length > 1 &&
            next - page.offset >= turnSize &&
            next >= page.started &&
            !detailFailed &&
            (page.gained + inFlight) * 4 <= next;
        (Object, StackTrace)? failure;
        Object? recoverableFailure;
        bool current() => failure == null && active();
        final unfinished = <int>[];
        void recordMetadata(int index, bool failed) {
          metadataFailures.record(failed);
          if (failed) {
            unfinished.add(index);
          } else if (current()) {
            for (final skipped in unfinished) {
              page.pending[skipped] = null;
            }
            unfinished.clear();
            progress.commitUnfinished();
          }
        }

        Future<void> checkWorker() => _checkDiscovery(checkSession, current);
        Future<void> loadRecordings() async {
          while (next < page.pending.length &&
              current() &&
              recoverableFailure == null &&
              inFlight < metadataFailures.remaining &&
              !yieldTurn() &&
              accepted + inFlight < musicGenreCollectionLimit) {
            final index = next++;
            final id = page.pending[index];
            if (id == null) continue;
            page.started = max(page.started, next);
            inFlight++;
            try {
              final List<MusicTrack> verified;
              try {
                verified = page.awaitingAdmission[index] ??
                    verifiedPreview(index) ??
                    await _inspectDiscoverySongs(
                        api, server, [id], checkWorker, current,
                        resultLimit: 1,
                        knownPublic: true,
                        requireRecording: true,
                        discoveryListings: [
                          if (index < previewListings.length)
                            previewListings[index],
                        ],
                        discoveryPublishers: page.publishers,
                        hasMusicEvidence: page.musicEvidence,
                        onMetadata: (incomplete) =>
                            recordMetadata(index, !choco && incomplete),
                        onInstanceFailure: (error) => throw error);
                detailFailed = false;
                if (unfinished.contains(index)) {
                  if (metadataFailures.exhausted) {
                    throw MusicDiscoveryIncomplete();
                  }
                  continue;
                }
              } on MusicCatalogException catch (error) {
                await checkWorker();
                if (error is MusicCatalogConnectionFailure) rethrow;
                detailFailed = true;
                recordMetadata(index, true);
                if (metadataFailures.exhausted) rethrow;
                continue;
              }
              await checkWorker();
              var admitted = verified;
              if (filterBatch != null && verified.isNotEmpty) {
                // If playback admission is interrupted, the metadata lookup
                // still belongs to this page and need not be repeated.
                page.awaitingAdmission[index] = verified;
                if (recoverableFailure != null) return;
                admitted = await admit(verified, checkWorker);
                page.awaitingAdmission.remove(index);
              }
              page.pending[index] = null;
              if (admitted.isEmpty) continue;
              final track = admitted.single;
              if (progress.inconclusive.contains(track)) {
                ready[index] = track;
                continue;
              }
              if (countSlots == null) {
                final video = track.toVideo();
                if (progress.retained.any((other) => sameDiscoveryRecording(
                        other.toVideo(), video,
                        verifiedPublishers: {
                          if (other.verifiedRecordingPublisher) other.videoId,
                          if (track.verifiedRecordingPublisher) track.videoId,
                        }))) {
                  continue;
                }
              }
              ready[index] = track;
              final snapshot = List<MusicTrack>.unmodifiable(progress.retained);
              final slots = slotCount(snapshot);
              page.gained += slots - accepted;
              accepted = slots;
              onPartialResults?.call(snapshot);
            } catch (error, stack) {
              if (error is MusicDiscoveryBackoff ||
                  error is MusicCatalogConnectionFailure) {
                recoverableFailure ??= error;
                return;
              }
              final (cause, trace) = failure ??= (error, stack);
              Error.throwWithStackTrace(cause, trace);
            } finally {
              inFlight--;
            }
          }
        }

        await Future.wait([
          for (var i = 0;
              i < _verificationConcurrency(server) && i < page.pending.length;
              i++)
            loadRecordings(),
        ], eagerError: true);
        await check();
        if (recoverableFailure case final error?) throw error;
        if (accepted >= musicGenreCollectionLimit) break;
        // A later recording may have finished first. Keep it visible in its
        // original slot until the missing detail is retried or skipped.
        final end = progress.unfinished.isEmpty
            ? unfinished.fold<int>(next, min)
            : page.offset;
        songs.addAll(ready.getRange(page.offset, end).nonNulls);
        if (end < next) {
          progress.unfinished.add(_GenrePage.tail(page, end, next));
        }
        if (source == null) {
          replay.removeAt(0);
          continue;
        }
        if (next < page.pending.length) {
          ready.fillRange(page.offset, next, null);
          page.offset = next;
          sources.add(sources.removeAt(0));
          continue;
        }
        source.page = null;
        source.nextPage++;
        final gained = page.gained;
        source.stalledPages =
            gained > 0 || unfinished.isNotEmpty ? 0 : source.stalledPages + 1;
        if (source.stalledPages >= 2) {
          sources.removeAt(0);
        } else if (sources.length > 1 &&
            page.rowCount >= 4 &&
            gained * 4 <= page.rowCount) {
          // Give another phrase a turn after a low-yield shelf. Its cursor
          // remains available if the other phrases cannot fill the list.
          sources.add(sources.removeAt(0));
        }
      }
      await check();
      progress.commitUnfinished();
      return progress.retained.toList();
    });
  }

  ({
    List<String> ids,
    List<Video> listings,
    bool Function(Video, bool)? musicEvidence
  }) _discoveryCandidates(List<Object?> rows, Server server,
      {required int maximumCandidates,
      required Set<String> seen,
      Map<String, String>? discoveryPublishers,
      String artist = '',
      String? genre}) {
    final choco = isChocolateMooInstance(server);
    final candidates = <Video>[];
    final verifiedRows = <Video>[];
    final verifiedUploads = <String, String>{};
    final filters = db.getAllFilters();
    for (final row in rows) {
      if (row is! Map<String, Object?> || row['type'] != 'video') continue;
      final id = row['videoId'];
      if (id is! String || !_videoId.hasMatch(id) || seen.contains(id)) {
        continue;
      }
      final Video video;
      try {
        video = Video.fromJson(row);
      } on TypeError {
        continue;
      } on FormatException {
        continue;
      }
      if (!automaticMusicCandidate(video) ||
          isGenreRecordingCollection(video) ||
          filters.any((filter) => filter.filterVideo(video))) {
        continue;
      }
      seen.add(id);
      final author = video.authorId;
      if (row['authorVerified'] == true &&
          author != null &&
          _channelId.hasMatch(author)) {
        discoveryPublishers?[id] = author;
        if (genre != null) verifiedUploads[id] = author;
      }
      if (genre != null) {
        candidates.add(video);
        continue;
      }
      if (choco &&
          row['authorVerified'] == true &&
          author != null &&
          author.isNotEmpty &&
          hasMusicVideoLabel(video)) {
        verifiedRows.add(video);
        verifiedUploads[id] = author;
        if (verifiedUploads.length == maximumCandidates) break;
      } else if (candidates.length < maximumCandidates) {
        candidates.add(video);
        if (!choco && candidates.length == maximumCandidates) break;
      }
    }
    final history = MusicAvailabilityHistory.forConnection(db, server);
    final ranked = [
      for (final lane in [verifiedRows, candidates])
        ...rankAutomaticMusicVideos(lane,
            artist: artist, recentlyPlayed: history.recentlyPlayed),
    ];
    final publishers = genre == null ? discoveryPublishers : verifiedUploads;
    var ordered = publishers == null
        ? ranked
        : rankDiscoverySources(ranked,
            artist: artist, verifiedPublishers: publishers.keys.toSet());
    final listingEvidence = <(String, String), GenreSearchEvidence>{};
    if (genre != null) {
      // Prefer tagged listings within the existing preview budget. Keep
      // ambiguous titles for details, which may supply missing style tags.
      final preferred = <Video>[];
      final fallback = <Video>[];
      final ambiguous = <Video>[];
      for (final row in ordered) {
        final evidence = genreSearchEvidence(row, genre);
        final author = row.authorId;
        if (author != null && _channelId.hasMatch(author)) {
          listingEvidence[(row.videoId, author)] = evidence;
        }
        switch (evidence) {
          case GenreSearchEvidence.match:
            preferred.add(row);
          case GenreSearchEvidence.unknown:
            fallback.add(row);
          default:
            ambiguous.add(row);
        }
      }
      ordered = [...preferred, ...fallback, ...ambiguous];
    }
    final ids = ordered.take(maximumCandidates).map((v) => v.videoId).toList();
    return (
      ids: ids,
      listings: ordered.take(maximumCandidates).toList(),
      musicEvidence: genre != null
          ? (video, authorVerified) {
              final verified = authorVerified ||
                  (video.authorId != null &&
                      verifiedUploads[video.videoId] == video.authorId);
              if (!isGenreRecording(video, verifiedPublisher: verified)) {
                return false;
              }
              final detail = genreSearchEvidence(video, genre);
              if (detail == GenreSearchEvidence.conflict) return false;
              if (detail == GenreSearchEvidence.match) return true;
              final listing =
                  listingEvidence[(video.videoId, video.authorId ?? '')] ??
                      GenreSearchEvidence.unknown;
              return listing == GenreSearchEvidence.match ||
                  (listing == GenreSearchEvidence.unknown &&
                      detail == GenreSearchEvidence.unknown);
            }
          : choco
              ? (video, authorVerified) {
                  // Search can credit an artist while the recording names
                  // its verified publisher. Treat either matching search
                  // evidence or verification in the details as sufficient.
                  final author = video.authorId;
                  return author != null &&
                      author.isNotEmpty &&
                      hasMusicVideoLabel(video) &&
                      (authorVerified ||
                          verifiedUploads[video.videoId] == author);
                }
              : null
    );
  }

  Future<List<MusicTrack>> _verifiedSongSearch(
      {String? artist,
      String? interest,
      String? genre,
      int searchPage = 1,
      int Function(List<MusicTrack>)? gridSlotsNeeded,
      void Function(int)? onNextPage,
      bool includePlaybackWindow = false,
      bool allowChartFallback = false,
      Set<String> excludeVideoIds = const {},
      void Function(InvidiousServiceError)? onInstanceFailure,
      void Function(List<MusicTrack>)? onPartialResults,
      bool Function()? isCurrent}) async {
    _requireCurrentDiscovery(isCurrent);
    final artistName =
        String.fromCharCodes((artist ?? '').trim().runes.take(120));
    final query = switch (genre) {
      final name? => musicExploreGenreQuery(name),
      _ when artistName.isNotEmpty => '$artistName official audio',
      _ => interest == null ? 'official audio' : '$interest music',
    };
    final candidateLimit = genre == null ? _discoveryCandidateLimit : 4;
    final resultLimit =
        includePlaybackWindow ? _discoveryCandidateLimit : _discoverySongLimit;
    return _inSession((api, server, checkSession) async {
      Future<void> check() => _checkDiscovery(checkSession, isCurrent);
      final grid = gridSlotsNeeded == null ? null : _pacingFor(api, server);
      final pause = grid?.retryAfter ?? Duration.zero;
      if (pause > Duration.zero) {
        final error = MusicDiscoveryBackoff(pause);
        onInstanceFailure?.call(error);
        throw error;
      }
      final choco = isChocolateMooInstance(server);
      final useChartFallback =
          choco && allowChartFallback && artistName.isEmpty;

      Future<List<MusicTrack>> search(String terms) async {
        await check();
        final rows = await MusicStartupPriority.runBackground(
            checkCurrent: check,
            read: () => api.searchMusicPage(terms, SearchType.video, searchPage,
                server: server, beforeRequest: check));
        await check();
        final sparseLimit = candidateLimit + _additionalDiscoveryCandidates;
        final maximumCandidates = grid != null
            ? _gridCandidateLimit
            : genre == null && (interest == null || includePlaybackWindow)
                ? sparseLimit + _emptyDiscoveryCandidates
                : sparseLimit;
        final seen = <String>{
          ...excludeVideoIds,
          if (artistName.isNotEmpty)
            for (final entry
                in MusicLibraryService.forProfile(db, server.profileId).entries)
              if (entry.kind == MusicLibraryKind.song) entry.id,
        };
        final publishers = genre == null ? <String, String>{} : null;
        final page = _discoveryCandidates(rows, server,
            maximumCandidates: maximumCandidates,
            discoveryPublishers: publishers,
            seen: seen,
            artist: artistName,
            genre: genre);
        final songs = await _inspectDiscoverySongs(
            api, server, page.ids, check, isCurrent,
            grid: grid,
            discoveryPublishers: publishers,
            discoveryListings: page.listings,
            gridSlotsNeeded: gridSlotsNeeded,
            onInstanceFailure: onInstanceFailure,
            initialCandidateLimit: candidateLimit,
            sparseCandidateLimit: sparseLimit,
            includePlaybackWindow: includePlaybackWindow,
            resultLimit: resultLimit,
            knownPublic: true,
            allowIsolatedFailures: choco,
            incompleteMetadata: choco ? null : MusicMetadataFailures(),
            accept: genre == null
                ? (video) => !isGenreRecordingCollection(video)
                : null,
            requireRecording: genre != null,
            hasMusicEvidence: page.musicEvidence,
            publishEachRecording: true,
            onPartialResults: onPartialResults);
        // An empty audio page can still have a music-video counterpart.
        // Keep the same artist, page, policy and account. Never search again
        // on a transport failure, cooldown, or successful audio page.
        if (songs.isEmpty &&
            grid != null &&
            interest == null &&
            terms == query &&
            (!choco || artistName.isNotEmpty) &&
            grid.retryAfter == Duration.zero) {
          return search(artistName.isEmpty
              ? 'official music video'
              : '$artistName official music video');
        }
        if (onNextPage != null) {
          await check();
          onNextPage(rows.isEmpty ? 1 : searchPage + 1);
        }
        return songs;
      }

      Future<List<MusicTrack>> chartFallback() async {
        List<MusicTrack> eligible(Iterable<MusicTrack> tracks) => tracks
            .where((song) =>
                automaticMusicCandidate(song.toVideo()) &&
                !excludeVideoIds.contains(song.videoId))
            .take(resultLimit)
            .toList();

        try {
          await check();
          final chart = await _loadPlaylist(musicCharts.first.playlistId,
              knownPublic: true, expectedServer: server, isCurrent: isCurrent);
          await check();
          return eligible(chart.tracks);
        } on MusicPlaylistAccessChanged {
          return const [];
        } on MusicChartIncomplete catch (error) {
          await check();
          final partial = eligible(error.tracks);
          if (partial.isNotEmpty) onPartialResults?.call(partial);
          rethrow;
        }
      }

      final List<MusicTrack> songs;
      try {
        songs = await search(query);
      } catch (error) {
        final temporarilyUnavailable = error is MusicCatalogException ||
            isMusicBrowseConnectionFailure(error) ||
            (error is InvidiousServiceError && error.statusCode == 500);
        if (!useChartFallback ||
            !temporarilyUnavailable ||
            musicDiscoveryMustStop(error)) {
          rethrow;
        }
        final tracks = await chartFallback();
        if (tracks.isEmpty) rethrow;
        return tracks;
      }
      if (songs.isEmpty && useChartFallback) return chartFallback();
      return songs;
    }, speculative: true, speculationCurrent: isCurrent);
  }

  @override
  Future<List<MusicTrack>> getRelatedSongs(Iterable<String> seedIds,
          {bool Function()? isCurrent}) =>
      _getRelatedSongs(seedIds.map((id) => Video(videoId: id)),
          isCurrent: isCurrent);

  @override
  Future<List<MusicTrack>> getSongRadioRelatedSongs(String seedId,
          {required bool Function() isCurrent,
          required void Function() onInstanceFailure}) =>
      _getRelatedSongs([Video(videoId: seedId)],
          isCurrent: isCurrent, onAccessRejection: onInstanceFailure);

  @override
  Future<List<MusicTrack>> getRelatedToSongs(Iterable<Video> seeds,
          {required bool Function() isCurrent,
          bool includePlaybackWindow = false,
          void Function(List<MusicTrack>)? onPartialResults}) =>
      _getRelatedSongs(seeds,
          isCurrent: isCurrent,
          includePlaybackWindow: includePlaybackWindow,
          publishEachRecording: true,
          onPartialResults: onPartialResults);

  @override
  Future<List<MusicTrack>> getRelatedToSong(Video seed,
          {required bool Function() isCurrent,
          bool includePlaybackWindow = false,
          Set<String> excludeVideoIds = const {},
          void Function()? onInstanceFailure,
          void Function(List<MusicTrack>)? onPartialResults,
          void Function()? onProgress}) =>
      _getRelatedSongs([seed],
          isCurrent: isCurrent,
          includePlaybackWindow: includePlaybackWindow,
          excludeVideoIds: excludeVideoIds,
          onAccessRejection: onInstanceFailure,
          onPartialResults: onPartialResults,
          onProgress: onProgress);

  Server? _seedAccount(Video seed) {
    final source = seed.watchSource;
    final account = source?.resolve(db);
    if (source != null && account == null) {
      throw const MusicCatalogException('The music source is unavailable.');
    }
    return account;
  }

  Future<List<MusicTrack>> _getRelatedSongs(Iterable<Video> seeds,
      {bool Function()? isCurrent,
      bool includePlaybackWindow = false,
      bool publishEachRecording = false,
      Set<String> excludeVideoIds = const {},
      void Function()? onAccessRejection,
      void Function(List<MusicTrack>)? onPartialResults,
      void Function()? onProgress}) async {
    final recordings = <String, Video>{};
    for (final seed in seeds) {
      if (_videoId.hasMatch(seed.videoId)) {
        recordings.putIfAbsent(seed.videoId, () => seed);
      }
      if (recordings.length == 3) break;
    }
    if (recordings.isEmpty) return const [];
    _requireCurrentDiscovery(isCurrent);
    // A recommendation batch has one destination. Public seeds can use the
    // Music primary. An account-bound seed may only accompany its own group.
    final first = recordings.values.firstWhere((song) => song.canRoutePublicly,
        orElse: () => recordings.values.first);
    final account = _seedAccount(first);
    return _inSession((api, server, checkSession) async {
      final destination = WatchVideoAccount.fromServer(server);
      bool admitted(Video song) {
        final source = song.watchSource?.asBound();
        return song.canRoutePublicly ||
            (source == null
                ? db.getAccount(server.accountId)?.inUse == true
                : source == destination);
      }

      final batch = recordings.values.where(admitted).toList();
      Future<void> check() async {
        await _checkDiscovery(checkSession, isCurrent);
        if (!batch.every(admitted)) {
          throw const MusicCatalogException(
              'The music connection changed. Retry the request.');
        }
      }

      final excluded = {...recordings.keys, ...excludeVideoIds};
      final lanes = <List<String>>[];
      var seedFailures = 0;
      for (final song in batch) {
        await check();
        final laneCount = lanes.length;
        try {
          final video = await _discoveryVideo(
              api, server, song.videoId, isCurrent, check);
          lanes.add(_relatedLane(video,
              excluding: excluded,
              recentlyPlayed: MusicAvailabilityHistory.forConnection(db, server)
                  .recentlyPlayed));
        } catch (error) {
          await check();
          if (musicDiscoveryMustStop(error) ||
              onAccessRejection != null && isMusicGatewayAccessFailure(error)) {
            onAccessRejection?.call();
            rethrow;
          }
          seedFailures++;
        }
        await check();
        if (lanes.length > laneCount) onProgress?.call();
      }

      return _inspectDiscoverySongs(
          api, server, _interleaveDiscoveryLanes(lanes), check, isCurrent,
          resultLimit: includePlaybackWindow
              ? _discoveryCandidateLimit
              : _discoverySongLimit,
          seedFailures: seedFailures,
          hasMusicEvidence: _queueMusicEvidence(server),
          onAccessRejection: onAccessRejection,
          publishEachRecording: publishEachRecording,
          onPartialResults: onPartialResults,
          onProgress: onProgress);
    },
        speculative: true,
        speculationCurrent: isCurrent,
        sourceBound: !first.canRoutePublicly,
        originatingAccount: account);
  }

  @override
  Future<List<MusicTrack>> getArtistMixSongs(Iterable<String> artistIds,
          {bool Function()? isCurrent}) =>
      _getArtistMixSongs(artistIds, isCurrent: isCurrent);

  @override
  Future<List<MusicTrack>> getSongRadioArtistSongs(String artistId,
          {required Video seed,
          required Set<String> excludeVideoIds,
          required bool Function() isCurrent,
          required void Function() onInstanceFailure,
          void Function(List<MusicTrack>)? onPartialResults,
          void Function()? onProgress}) =>
      _getArtistMixSongs([artistId],
          isCurrent: isCurrent,
          radioSeed: seed,
          excludeVideoIds: {seed.videoId, ...excludeVideoIds},
          onAccessRejection: onInstanceFailure,
          onPartialResults: onPartialResults,
          onProgress: onProgress);

  Future<List<MusicTrack>> _getArtistMixSongs(Iterable<String> artistIds,
      {bool Function()? isCurrent,
      Video? radioSeed,
      Set<String> excludeVideoIds = const {},
      void Function()? onAccessRejection,
      void Function(List<MusicTrack>)? onPartialResults,
      void Function()? onProgress}) async {
    final seeds = <String>{};
    for (final artistId in artistIds) {
      final id = normalizeChannelId(artistId);
      if (id != null) seeds.add(id);
      if (seeds.length == MusicCatalogService.artistMixSeedLimit) break;
    }
    if (seeds.isEmpty) return const [];
    _requireCurrentDiscovery(isCurrent);
    final account = radioSeed == null ? null : _seedAccount(radioSeed);
    return _inSession((api, server, checkSession) async {
      Future<void> check() => _checkDiscovery(checkSession, isCurrent);
      final lanes = <List<String>>[];
      final expectedAuthors = <String, Set<String>>{};
      for (final id in seeds) {
        await check();
        try {
          final channel = await MusicStartupPriority.runBackground(
              checkCurrent: check,
              read: () => _artistUploadsCooldown.request(server, _now,
                  checkSession, () => api.getMusicChannel(id, server, check)));
          await check();
          if (channel.authorId != id) continue;
          final uploads = await MusicStartupPriority.runBackground(
              checkCurrent: check,
              read: () => _artistUploadsPage(id, api, server, checkSession,
                  topicRecentUploads:
                      _ownedUploads(id, channel.latestVideos ?? [], server),
                  isCurrent: isCurrent));
          await check();
          onProgress?.call();
          final lane = {
            for (final track in uploads.songs)
              if (!excludeVideoIds.contains(track.videoId) &&
                  (!uploads.recent || track.watchSource == null) &&
                  automaticMusicCandidate(track.toVideo()) &&
                  (track.uploaderChannelId == null ||
                      track.uploaderChannelId == id))
                track.videoId,
          }.take(_discoveryCandidateLimit).toList();
          lanes.add(lane);
          for (final videoId in lane) {
            (expectedAuthors[videoId] ??= {}).add(id);
          }
        } catch (error) {
          await check();
          if (musicDiscoveryMustStop(error) ||
              isMusicGatewayAccessFailure(error)) {
            onAccessRejection?.call();
            rethrow;
          }
        }
      }

      final anchors = <String, Video>{};
      var instanceRejected = false;
      final directIds = _interleaveDiscoveryLanes(lanes);
      final hasMusicEvidence = _queueMusicEvidence(server);
      final direct = await _inspectDiscoverySongs(
          api, server, directIds, check, isCurrent,
          accept: (video) =>
              expectedAuthors[video.videoId]?.contains(video.authorId) == true,
          hasMusicEvidence: hasMusicEvidence,
          onAccessRejection: () {
            instanceRejected = true;
            onAccessRejection?.call();
          },
          onPartialResults: onPartialResults,
          onProgress: onProgress,
          onVerified: (video) {
            if (video.authorId case final id?) {
              anchors.putIfAbsent(id, () => video);
            }
          });
      if (direct.isEmpty || instanceRejected) return direct;

      // Keep one related lane per verified artist. Seed tracks win duplicate
      // IDs, and a failure in related lookup leaves the verified tracks usable.
      final seen = {...directIds, ...excludeVideoIds};
      final relatedIds = _interleaveDiscoveryLanes([
        for (final id in seeds)
          if (anchors[id] case final video?)
            _relatedLane(video,
                excluding: seen,
                recentlyPlayed:
                    MusicAvailabilityHistory.forConnection(db, server)
                        .recentlyPlayed),
      ]);
      try {
        final related = await _inspectDiscoverySongs(
            api, server, relatedIds, check, isCurrent,
            accept: (video) =>
                !seeds.contains(video.authorId) ||
                anchors.containsKey(video.authorId),
            hasMusicEvidence: hasMusicEvidence,
            onAccessRejection: onAccessRejection ?? () {},
            onProgress: onProgress,
            onPartialResults: onPartialResults == null
                ? null
                : (tracks) => onPartialResults(
                    List<MusicTrack>.unmodifiable([...direct, ...tracks])));
        return [...direct, ...related];
      } catch (_) {
        await check();
        return direct;
      }
    },
        speculative: true,
        speculationCurrent: isCurrent,
        sourceBound: radioSeed?.canRoutePublicly == false,
        originatingAccount: account);
  }

  static List<String> _relatedLane(Video video,
      {required Set<String> excluding,
      required bool Function(String) recentlyPlayed}) {
    final seen = {...excluding};
    final rows = video.recommendedVideos
        .where((row) =>
            _videoId.hasMatch(row.videoId) &&
            automaticMusicCandidate(row) &&
            seen.add(row.videoId))
        .take(_discoveryCandidateLimit);
    return [
      for (final row
          in rankAutomaticMusicVideos(rows, recentlyPlayed: recentlyPlayed))
        row.videoId
    ];
  }

  /// Walk each seed's bounded lane in selection order. Only the first
  /// occurrence of a video ID consumes a lookup.
  static List<String> _interleaveDiscoveryLanes(List<List<String>> lanes) {
    final candidates = <String>{};
    for (var index = 0; index < _discoveryCandidateLimit; index++) {
      for (final lane in lanes) {
        if (index < lane.length) candidates.add(lane[index]);
      }
    }
    return candidates.take(_discoveryCandidateLimit).toList();
  }

  static void _requireCurrentDiscovery(bool Function()? isCurrent) {
    if (isCurrent?.call() == false) {
      throw const MusicCatalogException('The music request was cancelled.');
    }
  }

  static Future<void> _checkDiscovery(
      Future<void> Function() checkSession, bool Function()? isCurrent) async {
    _requireCurrentDiscovery(isCurrent);
    await checkSession();
    _requireCurrentDiscovery(isCurrent);
  }

  static bool _discoveryCooldown(Object error) =>
      error is InvidiousServiceError &&
      (error.isRateLimited ||
          error.retryAfterIsInvalid ||
          (error.retryAfter ?? Duration.zero) > Duration.zero);

  static Future<Video> _discoveryVideo(Service api, Server server, String id,
      bool Function()? isCurrent, Future<void> Function() check,
      {bool yieldToPlayback = false,
      void Function(bool)? onAuthorVerified}) async {
    Future<Video> read() =>
        MusicPlaybackTrace.browsing(() => api.getDiscoveryVideoMetadata(id,
            serverOverride: server,
            isCurrent: isCurrent,
            beforeRequest: check,
            onAuthorVerified: onAuthorVerified));
    final video = yieldToPlayback || MusicStartupBudget.speculative
        ? await MusicStartupPriority.runBackground(
            checkCurrent: check, read: read)
        : await read();
    if (video.videoId != id) {
      throw const MusicCatalogException(
          'The server returned another music track.');
    }
    return video;
  }

  @override
  Future<List<MusicTrack>> getSubscriptionSongs(Iterable<Video> uploads,
      {required Server expectedServer, bool Function()? isCurrent}) async {
    final expected = BackendPlayback(expectedServer);
    final authors = <String, String>{};
    for (final upload in uploads) {
      final creator = upload.authorId;
      if (!_videoId.hasMatch(upload.videoId) ||
          creator == null ||
          !_channelId.hasMatch(creator) ||
          !automaticMusicCandidate(upload)) {
        continue;
      }
      authors.putIfAbsent(upload.videoId, () => creator);
      if (authors.length >= 8) break;
    }
    if (authors.isEmpty || isCurrent?.call() == false) return const [];
    return _inSession((api, server, checkSession) async {
      Future<void> check() async {
        if (isCurrent?.call() == false || !expected.matches(server)) {
          throw const MusicCatalogException('The music request was cancelled.');
        }
        await checkSession();
        if (isCurrent?.call() == false) {
          throw const MusicCatalogException('The music request was cancelled.');
        }
      }

      return _inspectDiscoverySongs(
          api, server, authors.keys.toList(), check, isCurrent,
          accept: (video) => video.authorId == authors[video.videoId]);
    }, speculative: true, sourceBound: true, speculationCurrent: isCurrent);
  }

  static bool _hasAudioSource(Video video, Server server) {
    if (video.isListed == false) return false;
    final streams = collectAudioStreamSources(
        video, (url) => proxiedPlaybackMediaUrl(url, server),
        music: true);
    return streams.adaptive.isNotEmpty || streams.combined.isNotEmpty;
  }

  static bool _hasMusicGenre(Video video) =>
      video.genre?.trim().toLowerCase() == 'music';

  // ChocolateMoo may omit the category from full recording details. Require
  // a verified publisher and a music-video label on the recording itself.
  static bool Function(Video, bool)? _queueMusicEvidence(Server server) {
    if (!isChocolateMooInstance(server)) return null;
    return (video, authorVerified) =>
        authorVerified &&
        _channelId.hasMatch(video.authorId ?? '') &&
        hasMusicVideoLabel(video, allowPublisherName: false);
  }

  Future<List<MusicTrack>> _inspectDiscoverySongs(
      Service api,
      Server server,
      List<String> candidates,
      Future<void> Function() check,
      bool Function()? isCurrent,
      {MusicDiscoveryPacing? grid,
      Map<String, String>? discoveryPublishers,
      List<Video> discoveryListings = const [],
      int Function(List<MusicTrack>)? gridSlotsNeeded,
      int? initialCandidateLimit,
      int? sparseCandidateLimit,
      bool includePlaybackWindow = false,
      int resultLimit = _discoverySongLimit,
      int seedFailures = 0,
      void Function(InvidiousServiceError)? onInstanceFailure,
      void Function()? onAccessRejection,
      bool Function(Video)? accept,
      bool Function(Video, bool)? hasMusicEvidence,
      bool requireRecording = false,
      bool publishEachRecording = false,
      bool allowIsolatedFailures = false,
      MusicMetadataFailures? incompleteMetadata,
      void Function(bool incomplete)? onMetadata,
      void Function(Video)? onVerified,
      bool knownPublic = false,
      void Function(List<MusicTrack>)? onPartialResults,
      void Function()? onProgress}) async {
    final covers = _savedCovers(server);
    final availability = MusicAvailabilityHistory.forConnection(db, server);
    final verifiedPublishers = <String>{};
    candidates =
        candidates.where((id) => !availability.recentlyMissing(id)).toList();
    final listingThumbnails = {
      for (final video in discoveryListings)
        video.videoId: video.videoThumbnails
    };
    Future<_DiscoveryInspection> inspect(String id) async {
      await check();
      (MusicTrack, Video)? verified;
      var failed = false;
      var connectionFailed = false;
      var timedOut = false;
      var incomplete = false;
      Object? rejection;
      final observation = availability.beginCheck();
      try {
        // One noninteractive lookup per candidate. Service retains its own
        // transport policy (short 429 and NerdVPN startup retries), but
        // discovery neither rotates backends nor adds retries.
        var authorVerified = false;
        final video = await _discoveryVideo(api, server, id, isCurrent, check,
            yieldToPlayback: true,
            onAuthorVerified:
                hasMusicEvidence == null && discoveryPublishers == null
                    ? null
                    : (verified) => authorVerified = verified);
        if (incompleteMetadata != null || onMetadata != null) {
          incomplete = hasIncompleteMusicMetadata(video);
          incompleteMetadata?.record(incomplete);
          if (incomplete && incompleteMetadata?.exhausted == true) {
            rejection = MusicDiscoveryIncomplete();
          }
        }
        if (accept?.call(video) != false &&
            (requireRecording
                ? hasMusicEvidence?.call(video, authorVerified) == true
                : _hasMusicGenre(video) ||
                    (video.genre?.trim().isNotEmpty != true &&
                        hasMusicEvidence?.call(video, authorVerified) ==
                            true)) &&
            automaticMusicCandidate(video) &&
            !db.getAllFilters().any((filter) => filter.filterVideo(video))) {
          // Search and detail can disagree on the channel. Never transfer
          // search verification to a different publisher of the same ID.
          if (discoveryPublishers != null &&
              _channelId.hasMatch(video.authorId ?? '') &&
              (authorVerified || discoveryPublishers[id] == video.authorId)) {
            verifiedPublishers.add(id);
          }
          verified = (
            _track(video, covers, server,
                listingThumbnails: listingThumbnails[id] ?? const [],
                knownPublic: knownPublic,
                isGenreListing: requireRecording &&
                    knownPublic &&
                    _hasAudioSource(video, server),
                verifiedRecordingPublisher:
                    requireRecording && verifiedPublishers.contains(id)),
            video
          );
        }
      } catch (error) {
        await check();
        if (error is HttpRequestCancelled) rethrow;
        incompleteMetadata?.record(false);
        availability.recordFailure(id, error, check: observation);
        // A deleted result uses one lookup slot without making the batch
        // unhealthy. Connection failures still prevent supplemental requests.
        failed = error is! InvidiousServiceError ||
            !error.isUnavailableMusicRecording;
        connectionFailed = isMusicBrowseConnectionFailure(error);
        timedOut = error is TimeoutException;
        final blocksRequests = isMusicGatewayAccessFailure(error) ||
            error is InvidiousServiceError && error.blocksFurtherFeedRequests;
        if (_discoveryCooldown(error) ||
            blocksRequests &&
                (grid != null ||
                    onInstanceFailure != null ||
                    onAccessRejection != null)) {
          rejection = error;
        }
      }
      await check();
      if (!failed) onMetadata?.call(incomplete);
      return (
        verified: verified,
        failed: failed,
        connectionFailed: connectionFailed,
        timedOut: timedOut,
        rejection: rejection,
      );
    }

    final concurrency = _verificationConcurrency(server);
    if (grid != null && gridSlotsNeeded != null) {
      // Publish trusted rows directly from search. Retain the source and
      // publisher evidence so later details can replace an equivalent upload.
      final previews =
          discoveryPublishers != null && discoveryListings.isNotEmpty
              ? _discoveryListings(
                  discoveryListings, discoveryPublishers, server, covers)
              : const <String, (MusicTrack, Video)>{};
      if (discoveryPublishers != null) {
        verifiedPublishers
            .addAll(previews.keys.where(discoveryPublishers.containsKey));
      }
      return _loadDiscoveryGrid(
          candidates: candidates,
          previews: previews,
          verifiedPublishers: verifiedPublishers,
          inspect: inspect,
          check: check,
          serial: concurrency == 1,
          pacing: grid,
          incompleteMetadata: incompleteMetadata,
          slotsNeeded: gridSlotsNeeded,
          onPartialResults: onPartialResults,
          onInstanceFailure: onInstanceFailure);
    }
    final initialLimit = initialCandidateLimit ?? candidates.length;
    final sparseLimit = sparseCandidateLimit ?? candidates.length;
    final songs = <MusicTrack>[];
    var failures = seedFailures;
    var connectionFailed = false;
    Duration backoff(Object? rejection) => rejection is InvidiousServiceError
        ? rejection.retryAfter ?? Duration.zero
        : Duration.zero;
    for (var offset = 0; offset < candidates.length;) {
      // Search order can put several nonmusic videos ahead of songs. Only
      // verify later rows after a sparse batch that reached the instance.
      final additional = offset >= initialLimit;
      bool failedBatch() =>
          failures > 0 &&
          (!allowIsolatedFailures || connectionFailed || failures >= offset);
      if (additional && failedBatch()) break;
      if (includePlaybackWindow) {
        if (additional && songs.length >= _discoverySongLimit) break;
      } else {
        if (offset == initialLimit && songs.length >= 2) break;
        if (offset == sparseLimit && songs.isNotEmpty) break;
      }
      await check();
      final batchEnd = !additional
          ? initialLimit
          : !includePlaybackWindow && offset < sparseLimit
              ? sparseLimit
              : candidates.length;
      final streaming = publishEachRecording && onPartialResults != null;
      final remaining = min(batchEnd, candidates.length) - offset;
      final width = includePlaybackWindow
          ? remaining
          : min(
              remaining,
              streaming
                  ? min(resultLimit - songs.length, concurrency)
                  : concurrency);
      final ready = List<(MusicTrack, Video)?>.filled(width, null);
      // Only a playback window can move to the next ID while a peer is slow.
      // Reserve each in-flight slot so a nearly full window never over-fetches.
      var slots = includePlaybackWindow
          ? (additional ? _discoverySongLimit : resultLimit) - songs.length
          : width;
      var next = 0;
      var progressed = false;
      Object? rejection;
      Future<void> verify() async {
        while (next < width &&
            slots > 0 &&
            rejection == null &&
            (!additional || !failedBatch())) {
          final index = next++;
          slots--;
          final item = await inspect(candidates[offset + index]);
          if (item.failed) failures++;
          progressed = progressed || !item.failed;
          connectionFailed = connectionFailed || item.connectionFailed;
          if (item.rejection case final error?) {
            if (rejection == null ||
                rejection is MusicDiscoveryIncomplete ||
                backoff(error) > backoff(rejection)) {
              rejection = error;
            }
          }
          if (item.verified == null) {
            slots++;
          } else {
            ready[index] = item.verified;
            if (streaming) {
              onPartialResults(List<MusicTrack>.unmodifiable(
                  [...songs, for (final pair in ready.nonNulls) pair.$1]));
            }
          }
        }
      }

      await Future.wait(
          [for (var i = 0; i < min(width, concurrency); i++) verify()]);
      await check();
      offset += next;
      final previouslyVerified = songs.length;
      for (final (track, video) in ready.nonNulls) {
        if (songs.length >= resultLimit) break;
        songs.add(track);
        onVerified?.call(video);
      }
      if (!streaming && songs.length > previouslyVerified) {
        onPartialResults?.call(List<MusicTrack>.unmodifiable(songs));
      }
      if (rejection case final error?) {
        if (error is InvidiousServiceError) {
          onInstanceFailure?.call(error);
        }
        onAccessRejection?.call();
        if (songs.isEmpty &&
            (error is MusicDiscoveryIncomplete ||
                onInstanceFailure != null ||
                onAccessRejection != null)) {
          throw error;
        }
        break;
      }
      if (progressed) onProgress?.call();
      if (songs.length >= resultLimit) break;
    }
    if (songs.isEmpty && failures > 0) {
      const message =
          'Music discovery could not verify any tracks. Retry the request.';
      throw connectionFailed
          ? const MusicCatalogConnectionFailure(message)
          : const MusicCatalogException(message);
    }
    return songs.take(resultLimit).toList();
  }

  @override
  Future<MusicAlternateUploadResult> prepareAlternateUpload(Video original,
          {required bool Function() isCurrent, Server? expectedServer}) =>
      _prepareAlternate(original, expectedServer, isCurrent);

  @override
  Future<MusicAlternateUploadResult> prepareSameRecordingUpload(Video original,
          {required bool Function() isCurrent,
          required Server expectedServer}) =>
      _prepareAlternate(original, expectedServer, isCurrent, exactOnly: true);

  @override
  Future<MusicAlternateUploadResult> prepareSavedSong(Video original,
          {required Server expectedServer,
          required bool Function() isCurrent}) =>
      _prepareAlternate(original, expectedServer, isCurrent, savedSong: true);

  @override
  Future<MusicAlternateUploadResult> findAlternateUploads(Video original,
      {required bool Function() isCurrent}) {
    final music = original.resolveMusicMetadata(original.musicMetadata ??
        MusicMetadata(title: original.videoId, artist: ''));
    return _prepareAlternate(
        original.copyWith(musicMetadata: music), null, isCurrent,
        manualSearch: true);
  }

  @override
  Future<List<Video>> findSimilarRadioSongs(Video anchor,
          {required Iterable<Video> known,
          required Set<String> excludeVideoIds,
          Set<String> hiddenArtists = const {},
          required bool Function() isCurrent,
          void Function(List<Video>)? onPartialResults}) =>
      _similarRadioSongs(anchor, known, excludeVideoIds, hiddenArtists,
          isCurrent, onPartialResults);

  @override
  Future<List<Video>> findMusicVersions(Video original,
          {required bool Function() isCurrent,
          void Function(List<Video>)? onPartialResults}) =>
      _findMusicVersions(original, isCurrent, onPartialResults);

  @override
  Future<Video?> findMusicVideo(Video song,
      {required bool Function() isCurrent}) async {
    final connection = song.backendPlayback ?? song.playbackConnection;
    final account = song.watchSource?.resolve(db);
    if (!isCurrent() ||
        (song.watchSource != null && account == null) ||
        connection == null ||
        connection.server.profileId != db.profileId ||
        !connection.isAdmitted(db) ||
        song.downloadPlaybackOnly ||
        song.musicMetadata == null ||
        !_videoId.hasMatch(song.videoId)) {
      return null;
    }
    return _inSession((api, selected, checkSession) async {
      if (!isCurrent()) return null;
      if (!musicVideoAllowed(song)) return null;
      if (isVisualMusicUpload(song) && hasMusicVideoSource(song)) return song;

      final recording = MusicVideoRecording.fromSong(song);
      if (recording == null) return null;
      Future<void> check() => _checkDiscovery(checkSession, isCurrent);

      // The audio may use an explicitly selected backend. Keep that route for
      // both the search and the actual video; do not spend its fallback budget.
      final server = connection.server;
      final results = await api.searchMusic(
          '${recording.artist} ${recording.title} official music video',
          SearchType.video,
          server,
          check);
      await check();
      final labeled = <String>{};
      final other = <String>{};
      for (final row in results.videos.take(10)) {
        if (!_videoId.hasMatch(row.videoId) || !musicVideoAllowed(row)) {
          continue;
        }
        // A saved queue label can omit the current upload's video designation.
        // A search row for that exact ID can recover it without substituting a
        // different recording. Never probe the current confirmed Art Track.
        if (row.videoId == song.videoId) {
          if (song.musicMetadata?.isArtTrack != true &&
              !song.isStockArtTrack &&
              hasMusicVideoLabel(row)) {
            labeled.add(row.videoId);
          }
        } else if (recording.matches(row, fullMetadata: false)) {
          (hasMusicVideoLabel(row) ? labeled : other).add(row.videoId);
        }
      }
      InvidiousServiceError? incomplete;
      for (final id in {...labeled, ...other}.take(3)) {
        await check();
        try {
          final detail = await api.getCatalogSongVideo(id, server, null, check);
          await check();
          if (detail.videoId != id ||
              !musicVideoAllowed(detail) ||
              !isVisualMusicUpload(detail) ||
              (id != song.videoId &&
                  !recording.matches(detail, fullMetadata: true))) {
            continue;
          }
          final admitted = detail.copyWith(
              playbackConnection: connection,
              backendPlayback: song.backendPlayback);
          if (hasMusicVideoSource(admitted)) return admitted;
        } on InvidiousServiceError catch (failure) {
          if (musicDiscoveryMustStop(failure)) rethrow;
          if (isMusicBrowseConnectionFailure(failure)) incomplete = failure;
        } on FormatException {
          // An invalid candidate cannot establish a match. Try the next one.
        }
      }
      // A later playable candidate wins. Otherwise let the player offer a
      // retry when the instance could not verify all of the candidates.
      if (incomplete != null) throw incomplete;
      return null;
    },
        playbackSource: connection,
        sourceBound: !song.canRoutePublicly,
        originatingAccount: account);
  }

  @override
  Future<MusicTrack> getSong(String videoId,
          {VideoLoadObserver? loadObserver}) =>
      _getSong(Video(videoId: videoId), loadObserver);

  @override
  Future<MusicTrack> getSongForPlayback(Video entry,
          {required VideoLoadObserver loadObserver}) =>
      _getSong(entry, loadObserver);

  Future<MusicTrack> _getSong(Video entry, VideoLoadObserver? loadObserver) {
    final videoId = entry.videoId;
    if (!_videoId.hasMatch(videoId)) {
      throw const MusicCatalogException('Invalid music track.');
    }
    final source = entry.watchSource;
    final account = source?.resolve(db);
    if (source != null && account == null) {
      throw const MusicCatalogException('The music source is unavailable.');
    }
    return _inSession((api, server, check) async {
      final covers = _savedCovers(server);
      final connection = BackendPlayback(server);
      final Video video;
      try {
        final activity = loadObserver == null ||
                !entry.canRoutePublicly && account == null
            ? null
            : await ActivityInstanceRoute.resolve(db, InstanceActivity.music,
                publicContent: entry.canRoutePublicly,
                originatingAccount: account);
        await check();
        video = activity?.requiresScopedPlayback == true
            ? await api.getActivityVideo(videoId, activity!,
                loadObserver: loadObserver)
            : await api.getCatalogSongVideo(
                videoId, server, loadObserver, check);
      } on FormatException {
        throw const MusicCatalogException(
            'The server returned an invalid music track.');
      }
      if (video.videoId != videoId) {
        throw const MusicCatalogException(
            'The server returned another music track.');
      }
      return _track(video, covers, server,
          knownPublic: entry.canRoutePublicly,
          sourceBound: !entry.canRoutePublicly,
          playbackVideo: loadObserver == null
              ? null
              : video.copyWith(
                  formatStreams: video.formatStreams ?? [],
                  adaptiveFormats: video.adaptiveFormats ?? [],
                  playbackConnection: video.playbackConnection ??
                      video.backendPlayback ??
                      connection));
    }, sourceBound: !entry.canRoutePublicly, originatingAccount: account);
  }

  @override
  Future<MusicRecordingAvailability> checkRecordingAvailability(String videoId,
          {required bool Function() isCurrent}) =>
      checkRecordingSource(Video(videoId: videoId), isCurrent: isCurrent);

  @override
  Future<MusicRecordingAvailability> checkRecordingSource(Video entry,
      {required bool Function() isCurrent}) async {
    final videoId = entry.videoId;
    if (_videoId.stringMatch(videoId) != videoId) {
      throw const MusicCatalogException('Invalid music track.');
    }
    final source = entry.watchSource;
    final account = source?.resolve(db);
    if (source != null && account == null) {
      throw const MusicCatalogException('The music source is unavailable.');
    }
    _requireCurrentDiscovery(isCurrent);
    final availability = await _inSession((api, server, check) async {
      _requireCurrentDiscovery(isCurrent);
      try {
        final video =
            await _discoveryVideo(api, server, videoId, isCurrent, check);
        final title = video.title?.trim();
        if (title == null || title.isEmpty) {
          throw const MusicCatalogException(
              'The server returned an invalid music track.');
        }
        return title == privateVideoString
            ? MusicRecordingAvailability.missing
            : MusicRecordingAvailability.available;
      } on InvidiousServiceError catch (error) {
        if (error.isUnavailableMusicRecording) {
          return MusicRecordingAvailability.missing;
        }
        rethrow;
      }
    }, sourceBound: !entry.canRoutePublicly, originatingAccount: account);
    _requireCurrentDiscovery(isCurrent);
    return availability;
  }

  @override
  Future<void> loadSavedSongDetails(Iterable<String> ids,
      {required bool Function() isCurrent,
      required Future<void> Function(String id, MusicLibraryEntry? details)
          onResult}) async {
    if (!isCurrent()) return;
    await _inSession((api, server, check) async {
      final seen = <String>{};
      final sources = {
        for (final entry
            in MusicLibraryService.forProfile(db, server.profileId).entries)
          if (entry.watchSource case final source?) entry.id: source,
      };
      var previousServerFailure = false;
      for (final id in ids.take(musicLibraryMaximumEntries)) {
        if (!isCurrent()) return;
        if (!seen.add(id)) continue;
        await check();
        if (!isCurrent()) return;

        MusicLibraryEntry? details;
        var serverFailure = false;
        final source = sources[id];
        if (_videoId.stringMatch(id) == id &&
            (source == null ||
                source.resolve(db)?.accountId == server.accountId)) {
          try {
            final video = await MusicPlaybackTrace.browsing(() =>
                api.getDiscoveryVideoMetadata(id,
                    serverOverride: server,
                    isCurrent: isCurrent,
                    beforeRequest: check));
            if (video.videoId == id && video.title != privateVideoString) {
              details = _savedSongDetails(video, server);
            }
          } on StateError {
            if (!isCurrent()) return;
            rethrow;
          } on FormatException {
            // Malformed metadata belongs to this entry, not the rest of the batch.
          } on InvidiousServiceError catch (error) {
            final status = error.statusCode;
            final itemError = !error.isGatewayAccessFailure &&
                !error.responseWasHtml &&
                !error.retryAfterIsInvalid &&
                error.retryAfter == null;
            final unavailable = status == 404 ||
                status == 410 ||
                (status != null && status >= 200 && status < 300);
            // Invidious also uses 500 for failures to load individual videos.
            // Continue past one structured error, but stop on a repeated 500.
            serverFailure = status == 500 && error.errorCode != null;
            if (!itemError ||
                !(unavailable || (serverFailure && !previousServerFailure))) {
              rethrow;
            }
          }
        }
        previousServerFailure = serverFailure;
        if (!isCurrent()) return;
        await check();
        if (!isCurrent()) return;
        await onResult(id, details);
      }
    }, sourceBound: true);
  }

  MusicLibraryEntry? _savedSongDetails(Video video, Server server) {
    final title = video.title;
    if (title == null || title.trim().isEmpty) return null;
    final images = stockSongThumbnails(video.videoId, video.videoThumbnails,
        artTrack: video.isStockArtTrack, instanceUrl: server.url);
    final candidates =
        ImageObject.getThumbnailUrlsForSize(images, width: 320, height: 180);
    final credits = video.stockArtTrackCredits;
    return MusicLibraryEntry.tryParse(MusicLibraryEntry(
      kind: MusicLibraryKind.song,
      id: video.videoId,
      title: title,
      subtitle:
          credits.isEmpty ? video.author ?? '' : credits.artistNames.join(', '),
      artistCredits: credits.isNotEmpty
          ? credits
          : [
              if (MusicArtistCredit.forAuthor(
                      video.author, video.authorId, video.authorUrl)
                  case final credit?)
                credit,
            ],
      uploaderChannelId:
          musicUploaderChannelId(video.authorId, video.authorUrl),
      album: video.stockArtTrackAlbum,
      durationSeconds: video.lengthSeconds,
      thumbnails: [
        for (final url in candidates.take(2))
          images.firstWhere((image) => image.url == url)
      ],
      usesVideoThumbnails: true,
      isArtTrack: video.isStockArtTrack,
    ).toJson());
  }

  @override
  Future<MusicArtistPage> getArtist(String id) =>
      _getArtist(id, deferUploads: false);

  @override
  Future<MusicArtistPage> getArtistOverview(String id,
          {String? artistName, Server? expectedServer}) =>
      _getArtist(id,
          deferUploads: true,
          artistName: artistName,
          expectedServer: expectedServer);

  @override
  Future<MusicArtistPage> getArtistOverviewWithPreview(String id,
          {String? artistName,
          bool fromSong = false,
          Server? expectedServer,
          required bool Function() isCurrent,
          required void Function(MusicArtistPage, Duration validFor)
              onPreview}) =>
      _getArtist(id,
          deferUploads: true,
          artistName: artistName,
          fromSong: fromSong,
          expectedServer: expectedServer,
          isCurrent: isCurrent,
          onPreview: onPreview);

  Future<MusicArtistPage> _getArtist(String id,
      {required bool deferUploads,
      bool fromSong = false,
      String? artistName,
      Server? expectedServer,
      bool Function()? isCurrent,
      void Function(MusicArtistPage, Duration validFor)? onPreview}) {
    if (!_channelId.hasMatch(id)) {
      throw const MusicCatalogException('Invalid music artist.');
    }
    return _inSession((api, server, checkSession) async {
      Future<void> check() => _checkDiscovery(checkSession, isCurrent);
      Future<Channel> loadChannel(String channelId) async {
        final channel = await api.getMusicChannel(channelId, server, check);
        await check();
        if (channel.authorId != channelId) {
          throw const MusicCatalogException(
            'The server returned another artist channel.',
          );
        }
        return channel;
      }

      Future<Channel?> loadOfficialArtist(
          String officialId, String topicName) async {
        final Channel? official;
        try {
          official = await api.getMusicArtistChannel(officialId, server, check);
        } on FormatException {
          throw const MusicCatalogException('Invalid music artist response.');
        }
        await check();
        if (official == null ||
            official.autoGenerated ||
            '${_artistLabel(official.author)}$_topicSuffix' !=
                _artistLabel(topicName)) {
          return null;
        }
        return official;
      }

      var requestedTopic = false;
      Future<MusicArtistPage> page(MusicArtist artist,
          {String? description, List<Video>? latest}) async {
        final recent = requestedTopic
            ? _ownedUploads(artist.id, latest ?? const [], server,
                songsOnly: fromSong)
            : null;
        final uploads = deferUploads
            ? null
            : await _artistUploadsPage(artist.id, api, server, check,
                topicRecentUploads: recent);
        return MusicArtistPage(
          artist: artist,
          description: _nonBlank(description),
          loadsUploadsSeparately: deferUploads,
          topicRecentUploads: recent,
          songs: uploads?.songs ?? const [],
        );
      }

      Future<MusicArtistPage> fetch() async {
        Channel channel;
        try {
          channel = await loadChannel(id);
        } on InvidiousServiceError catch (error) {
          if (!isUnavailableArtistProfile(error)) rethrow;
          final match =
              await _findTopicArtist(id, artistName, api, server, check);
          if (match == null) rethrow;
          requestedTopic = true;
          final officialId = match.officialId;
          if (officialId == null) return page(match.topic);
          try {
            final official =
                await loadOfficialArtist(officialId, match.topic.name);
            if (official == null) return page(match.topic);
            channel = official;
          } on InvidiousServiceError catch (officialError) {
            if (!isUnavailableArtistProfile(officialError)) rethrow;
            return page(match.topic);
          }
        }
        if (channel.authorId == id &&
            channel.author.trim().toLowerCase().endsWith(_topicSuffix)) {
          requestedTopic = true;
          try {
            final match = await _findTopicArtist(
                id, channel.author, api, server, check,
                confirmedTopic:
                    channel.autoGenerated ? _searchArtist(channel) : null);
            final officialId = match?.officialId;
            if (officialId != null) {
              channel = await loadOfficialArtist(officialId, channel.author) ??
                  channel;
            }
          } on InvidiousServiceError catch (error) {
            if (error.blocksFurtherFeedRequests ||
                musicDiscoveryMustStop(error)) {
              rethrow;
            }
            await check();
          }
        }
        return page(_searchArtist(channel),
            description: channel.description,
            latest: requestedTopic ? channel.latestVideos : null);
      }

      if (onPreview == null) return fetch();
      return api.musicPages.artist(
          id: id,
          server: server,
          checkCurrent: check,
          fetch: fetch,
          onCached: onPreview,
          allowSnapshot: (value) => !requestedTopic && value.artist.id == id);
    }, expectedServer: expectedServer);
  }

  static const _topicSuffix = ' - topic';

  static String _artistLabel(String name) =>
      name.trim().replaceAll(RegExp(r'\s+'), ' ').toLowerCase();

  static MusicArtist _searchRowArtist(
          String id, String name, Object? thumbnails, Server server) =>
      MusicArtist(
        id: id,
        name: name.trim(),
        thumbnails: [
          if (thumbnails is List<Object?>)
            for (final image in thumbnails)
              if (image
                  case {
                    'url': final String url,
                    'width': final int width,
                    'height': final int height,
                  }
                  when url.isNotEmpty &&
                      width > 0 &&
                      height > 0 &&
                      invidiousImageUrl(url, server) != null)
                ImageObject(null, url, width, height),
        ],
      );

  Future<({MusicArtist topic, String? officialId})?> _findTopicArtist(
    String topicId,
    String? artistName,
    Service api,
    Server server,
    Future<void> Function() check, {
    MusicArtist? confirmedTopic,
  }) async {
    String normalizeName(String name) =>
        name.trim().replaceAll(RegExp(r'\s+'), ' ');
    MusicArtist? indexedTopic(List<Object?> rows, {String? expectedLabel}) {
      for (final row in rows) {
        if (row
            case {
              'type': 'channel',
              'authorId': final String id,
              'author': final String author,
              'autoGenerated': true,
            } when id == topicId) {
          final label = _artistLabel(author);
          if (label.endsWith(_topicSuffix) &&
              (expectedLabel == null || label == expectedLabel)) {
            return _searchRowArtist(
                id, author, row['authorThumbnails'], server);
          }
        }
      }
      return null;
    }

    Future<List<Object?>> search(String label) async {
      final rows = await api.searchMusicPage(label, SearchType.channel, 1,
          server: server, beforeRequest: check);
      await check();
      return rows;
    }

    // Pasted links carry only the UC ID. A search row for that same ID can
    // identify the Topic even when the channel endpoint cannot load it.
    MusicArtist? topic;
    if (artistName == null || artistName.trim().isEmpty) {
      topic = indexedTopic(await search(topicId));
      if (topic == null) return null;
      artistName = topic.name;
    }
    var query = normalizeName(artistName);
    if (query.toLowerCase().endsWith(_topicSuffix)) {
      query = query.substring(0, query.length - _topicSuffix.length);
    }
    if (query.isEmpty || query.length > 1024) return null;
    final name = query.toLowerCase();
    final rows = await search(query);
    final matches = <String, MusicArtistMatch>{};
    for (final row in rows) {
      if (row
          case {
            'type': 'channel',
            'authorId': final String id,
            'author': final String author,
            'autoGenerated': final bool autoGenerated,
          }) {
        final label = _artistLabel(author);
        if (id != topicId &&
            label == name &&
            !autoGenerated &&
            row['authorVerified'] == true &&
            _channelId.hasMatch(id)) {
          matches.putIfAbsent(id, () {
            final subCount = row['subCount'];
            return MusicArtistMatch(
              artist:
                  _searchRowArtist(id, author, row['authorThumbnails'], server),
              subscriberCount:
                  subCount is int && subCount >= 0 ? subCount : null,
            );
          });
        }
      }
    }
    // The artist search can rank a secondary Topic channel off the first page.
    // Check its full label before trusting an otherwise plausible artist match.
    final topicLabel = '$name$_topicSuffix';
    topic ??= indexedTopic(rows, expectedLabel: topicLabel);
    topic ??=
        indexedTopic(await search('$query - Topic'), expectedLabel: topicLabel);
    topic ??= confirmedTopic;
    if (topic == null) return null;
    // A display name alone cannot resolve two verified channel identities.
    if (matches.length > 1) {
      throw MusicArtistChoiceRequired(List.unmodifiable(matches.values));
    }
    return (topic: topic, officialId: matches.keys.firstOrNull);
  }

  @override
  Future<List<MusicTrack>> getArtistUploads(
    String id, {
    bool Function()? isCurrent,
  }) =>
      getArtistUploadsPage(id, isCurrent: isCurrent).then((page) => page.songs);

  @override
  Future<MusicArtistUploads> getArtistUploadsPage(
    String id, {
    String? continuation,
    Server? expectedServer,
    List<MusicTrack>? topicRecentUploads,
    String? songArtist,
    bool Function()? isCurrent,
  }) {
    if (!_channelId.hasMatch(id)) {
      throw const MusicCatalogException('Invalid music artist.');
    }
    if (continuation != null && !_validArtistCursor(continuation)) {
      throw const MusicCatalogException('Invalid artist uploads continuation.');
    }
    _requireCurrentDiscovery(isCurrent);
    return _inSession(
      (api, server, check) async {
        final query = songArtist?.trim();
        MusicArtistUploads page;
        try {
          page = await _artistUploadsPage(
            id,
            api,
            server,
            check,
            continuation: continuation,
            topicRecentUploads: topicRecentUploads,
            fromSong: songArtist != null,
            isCurrent: isCurrent,
          );
        } on InvidiousServiceError catch (error) {
          if (continuation != null ||
              query == null ||
              !isUnavailableArtistProfile(error)) {
            rethrow;
          }
          page = const MusicArtistUploads(topicUploadsUnavailable: true);
        }
        if (continuation != null ||
            page.songs.isNotEmpty ||
            page.continuation != null ||
            page.loadMorePlaylist != null ||
            query == null ||
            query.isEmpty ||
            query.length > 1024 ||
            ContentLink.completeWebAddress(query) != null) {
          return page;
        }
        Future<void> current() => _checkDiscovery(check, isCurrent);
        await current();
        // A Topic can be absent from channel listings while its recordings
        // are still indexed. A matching display name alone is not enough.
        final results = await _artistUploadsCooldown.request(
            server,
            _now,
            current,
            () => api.searchMusic(query, SearchType.video, server, current));
        await current();
        final songs =
            _ownedUploads(id, results.videos, server, songsOnly: true);
        return songs.isEmpty ? page : MusicArtistUploads(songs: songs);
      },
      expectedServer: expectedServer,
    );
  }

  static bool _validArtistCursor(String token) =>
      token.isNotEmpty &&
      token.length <= 8192 &&
      !RegExp(r'[\s\x00-\x1f\x7f]').hasMatch(token);

  Future<MusicArtistUploads> _artistUploadsPage(
    String id,
    Service api,
    Server server,
    Future<void> Function() checkSession, {
    String? continuation,
    List<MusicTrack>? topicRecentUploads,
    bool fromSong = false,
    bool Function()? isCurrent,
  }) async {
    Future<void> check() => _checkDiscovery(checkSession, isCurrent);
    await check();
    final canRecover = continuation == null && topicRecentUploads != null;
    var emptyPopularPage = false;
    try {
      late List<Video> source;
      final videos = await _artistUploadsCooldown.request(
          server,
          _now,
          checkSession,
          () => api.getMusicChannelVideos(id, server, check,
              continuation: continuation,
              onSourceVideos: (videos) => source = videos));
      await check();
      final covers = _savedCovers(server);
      final next = videos.continuation;
      final page = MusicArtistUploads(
        songs: fromSong
            ? _ownedUploads(id, videos.videos, server, songsOnly: true)
            : [
                for (final video in videos.videos)
                  _track(video, covers, server,
                      knownPublic: _belongsToArtist(video, id))
              ],
        sourceSignature:
            _artistPageSignature(source.map((video) => video.videoId)),
        continuation: source.isNotEmpty &&
                next != null &&
                next != continuation &&
                _validArtistCursor(next)
            ? next
            : null,
      );
      if (!canRecover || page.songs.isNotEmpty || page.continuation != null) {
        return page;
      }
      emptyPopularPage = true;
    } on InvidiousServiceError catch (error) {
      final missingTab = fromSong &&
          error.statusCode == 404 &&
          error.responseWasHtml &&
          !error.isGatewayResponse &&
          !error.blocksFurtherFeedRequests &&
          error.retryAfter == null;
      if (!canRecover || !(missingTab || isUnavailableArtistProfile(error))) {
        rethrow;
      }
    }
    await check();
    if (topicRecentUploads.isNotEmpty) {
      return MusicArtistUploads(songs: topicRecentUploads, recent: true);
    }
    // Auto-generated channels can lack both a profile and a Videos tab while
    // their standard uploads playlist still contains playable recordings.
    try {
      return await _topicUploadsPlaylistPage(id, api, server, checkSession, 1,
          songsOnly: fromSong, isCurrent: isCurrent);
    } on InvidiousServiceError catch (error) {
      await check();
      if (isUnavailableArtistProfile(error) &&
          const {404, 410}.contains(error.statusCode)) {
        return MusicArtistUploads(topicUploadsUnavailable: !emptyPopularPage);
      }
      rethrow;
    }
  }

  Future<MusicArtistUploads> _topicUploadsPlaylistPage(String id, Service api,
      Server server, Future<void> Function() check, int page,
      {required bool songsOnly,
      int? expectedCount,
      Set<String> seenVideos = const {},
      Set<String> seenPages = const {},
      bool Function()? isCurrent}) async {
    Future<void> checkPage() => _checkDiscovery(check, isCurrent);
    await checkPage();
    final uploadsId = 'UU${id.substring(2)}';
    late List<Video> source;
    final playlist = await _artistUploadsCooldown.request(
        server,
        _now,
        check,
        () => api.getMusicPlaylistPage(uploadsId, page, server, checkPage,
            onSourceVideos: (videos) => source = videos));
    await checkPage();
    if (playlist.playlistId != uploadsId ||
        (playlist.authordId?.isNotEmpty == true && playlist.authordId != id)) {
      throw const MusicCatalogException(
          'The server returned another uploads playlist.');
    }
    final count = playlist.videoCount;
    if (count < 0 || (expectedCount != null && count != expectedCount)) {
      throw const MusicCatalogException(
          'The uploads playlist changed. Reopen the artist to reload it.');
    }
    // Invidious can overlap pages and filters can remove the last recording.
    // Source positions are zero-based; missing positions fall back to distinct
    // upload IDs, a terminal empty page, or a repeated source window.
    final videos = {
      ...seenVideos,
      for (final video in source)
        if (_videoId.hasMatch(video.videoId)) video.videoId
    };
    final signature =
        _artistPageSignature(source.map((video) => video.videoId));
    final reachedCount = count > 0 &&
        (source.any((video) => video.index == count - 1) ||
            videos.length >= count);
    final done = source.isEmpty ||
        reachedCount ||
        seenPages.contains(signature) ||
        page >= _maximumPlaylistPages;
    return MusicArtistUploads(
      songs: _ownedUploads(id, playlist.videos, server,
          songsOnly: songsOnly,
          sourceBound:
              playlist.isListed == false || playlist.type == invidiousPlaylist),
      sourceSignature: signature,
      recent: true,
      loadMorePlaylist: done
          ? null
          : (current) => _topicUploadsPlaylistPage(
                id,
                api,
                server,
                check,
                page + 1,
                songsOnly: songsOnly,
                expectedCount: count,
                seenVideos: videos,
                seenPages: {...seenPages, signature},
                isCurrent: current,
              ),
    );
  }

  static String _artistPageSignature(Iterable<String> ids) {
    final sorted = ids.toSet().toList()..sort();
    return sha256.convert(utf8.encode(jsonEncode(sorted))).toString();
  }

  List<MusicTrack> _ownedUploads(String id, List<Video> videos, Server server,
      {bool sourceBound = false, bool songsOnly = false}) {
    final seen = <String>{};
    final covers = _savedCovers(server);
    return [
      for (final video in videos)
        if (_videoId.hasMatch(video.videoId) &&
            video.title?.trim().isNotEmpty == true &&
            _belongsToArtist(video, id) &&
            (!songsOnly ||
                automaticMusicCandidate(video) &&
                    (video.genre?.trim().isNotEmpty != true ||
                        _hasMusicGenre(video))) &&
            musicVideoAllowed(video) &&
            seen.add(video.videoId))
          _track(video, covers, server,
              knownPublic: !sourceBound, sourceBound: sourceBound),
    ];
  }

  static bool _belongsToArtist(Video video, String id) =>
      (normalizeChannelId(video.authorId) ??
          channelIdFromAuthorUrl(video.authorUrl)) ==
      id;

  @override
  Future<MusicArtistSongSearchPage> searchArtistSongs(
    String artistId,
    String query,
    int page, {
    Server? expectedServer,
    bool Function()? isCurrent,
  }) async {
    if (!Service.canSearchChannel(artistId)) {
      throw const MusicCatalogException('Invalid music artist.');
    }
    if (page < 1 || page > Service.channelSearchMaximumPage) {
      throw ArgumentError.value(page, 'page');
    }
    _requireCurrentDiscovery(isCurrent);
    final text = query.trim();
    if (text.isEmpty) return const MusicArtistSongSearchPage();
    return _inSession((api, server, checkSession) async {
      Future<void> check() => _checkDiscovery(checkSession, isCurrent);
      final sourceIds = <String>{};
      final result = await api.searchChannelVideos(artistId, text,
          server: server,
          page: page,
          beforeRequest: check, onSourceRows: (rows) {
        for (final row in rows.whereType<Map<String, Object?>>()) {
          if (_searchIdentity(row) case (final type, final id)) {
            sourceIds.add(MusicCatalogSearchHit.keyFor(type, id));
          }
        }
      });
      await check();
      final covers = _savedCovers(server);
      return MusicArtistSongSearchPage(
        songs: [
          for (final video in result.videos)
            if (video.title?.trim().isNotEmpty == true &&
                musicVideoAllowed(video) &&
                (normalizeChannelId(video.authorId) ??
                        channelIdFromAuthorUrl(video.authorUrl)) ==
                    artistId)
              _track(video, covers, server, knownPublic: true),
        ],
        hasMore: result.rawCount > 0 && page < Service.channelSearchMaximumPage,
        sourceIds: {
          ...sourceIds,
          // Some channel instances omit the type on ordinary video rows.
          for (final video in result.videos)
            MusicCatalogSearchHit.keyFor(
                MusicCatalogSearchType.songs, video.videoId),
        }.toList(),
      );
    }, expectedServer: expectedServer);
  }

  @override
  Future<MusicArtistReleases> getArtistReleases(String id,
      {String? continuation,
      Server? expectedServer,
      bool Function()? isCurrent}) {
    if (!_channelId.hasMatch(id)) {
      throw const MusicCatalogException('Invalid music artist.');
    }
    if (continuation != null && !_validArtistCursor(continuation)) {
      throw const MusicCatalogException(
          'Invalid artist releases continuation.');
    }
    _requireCurrentDiscovery(isCurrent);
    return _inSession((api, server, checkSession) async {
      Future<void> check() => _checkDiscovery(checkSession, isCurrent);
      await check();
      Map<String, dynamic> data;
      try {
        data = await _artistReleaseCooldown.request(
            server,
            _now,
            checkSession,
            () => api.getMusicChannelReleases(id, server, check,
                continuation: continuation));
      } on InvidiousServiceError catch (error) {
        await check();
        // Older instances may omit the route. Genuine access failures and
        // cooldowns must remain visible to callers.
        if (!musicDiscoveryMustStop(error) &&
            (error.statusCode == 404 || error.statusCode == 501)) {
          return const MusicArtistReleases();
        }
        rethrow;
      }
      await check();
      final releases = <MusicCollection>[];
      final seen = <String>{};
      final source = data['playlists'] as List;
      final sourceIds = <String>[];
      var malformed = false;
      for (final entry in source) {
        final raw = entry is Map<String, dynamic> ? entry['playlistId'] : null;
        if (raw is String) sourceIds.add(raw);
        if (entry case {'isListed': false} || {'type': invidiousPlaylist}) {
          continue;
        }
        if (raw is! String) {
          malformed = true;
          continue;
        }
        final playlistId = raw.startsWith('VL') ? raw.substring(2) : raw;
        if (playlistId.startsWith('RD')) continue;
        final title = entry['title'];
        if (!_playlistId.hasMatch(playlistId) ||
            title is! String ||
            title.trim().isEmpty) {
          malformed = true;
          continue;
        }
        if (!seen.add(playlistId)) continue;
        final author = entry['author'];
        final image = entry['playlistThumbnail'];
        final count = entry['videoCount'];
        final authorName = author is String ? _nonBlank(author) : null;
        releases.add(MusicCollection(
          id: playlistId,
          title: title,
          isListed: entry['isListed'] == true ? true : null,
          artists: [if (authorName != null) authorName],
          thumbnails: [
            if (image is String &&
                image.isNotEmpty &&
                invidiousImageUrl(image, server) != null)
              ImageObject(null, image, 0, 0),
          ],
          videoCount: count is int && count >= 0 ? count : null,
        ));
      }
      final next = data['continuation'];
      final cursor =
          next is String && _validArtistCursor(next) && next != continuation
              ? next
              : null;
      // A damaged response is not proof that an artist lost every release.
      if (releases.isEmpty &&
          cursor == null &&
          (malformed || (next != null && next != ''))) {
        throw const MusicCatalogException('Invalid artist releases.');
      }
      return MusicArtistReleases(
        releases: releases,
        sourceSignature: malformed && releases.isEmpty
            ? null
            : _artistPageSignature(sourceIds),
        continuation: cursor,
      );
    }, expectedServer: expectedServer);
  }

  static String? _nonBlank(String? value) {
    final text = value?.trim();
    return text == null || text.isEmpty ? null : text;
  }

  @override
  Map<String, String> genreChartsForMarket(String market) =>
      market.toUpperCase() == 'US' ? usMusicGenreCharts : const {};

  @override
  bool hasGenreList(String market, String genre) =>
      super.hasGenreList(market, genre) ||
      market.toUpperCase() == 'US' && usMusicGenrePlaylists.containsKey(genre);

  @override
  Future<List<MusicTrack>> getChartSongs(String playlistId,
      {bool Function()? isCurrent,
      void Function(List<MusicTrack>)? onPartialResults}) {
    if (!musicCharts.any((chart) => chart.playlistId == playlistId) &&
        !usMusicGenreCharts.containsValue(playlistId)) {
      throw const MusicCatalogException('Invalid music chart.');
    }
    _requireCurrentDiscovery(isCurrent);
    return _inSession((api, server, checkSession) async {
      Future<void> check() => _checkDiscovery(checkSession, isCurrent);
      final chart = await _chartCollection(api, server, playlistId, check,
          yieldToPlayback: true,
          onProgress: onPartialResults == null
              ? null
              : (page) => onPartialResults(page.tracks));
      return chart.tracks;
    }, speculative: true, speculationCurrent: isCurrent);
  }

  Future<MusicCollection> _chartCollection(Service api, Server server,
      String playlistId, Future<void> Function() checkSession,
      {void Function(MusicCollection)? onProgress,
      bool yieldToPlayback = false,
      bool allowUnrankedFallback = false}) async {
    String currentRegion() => db.getSettings(browsingCountry)?.value ?? 'US';
    final region = currentRegion();
    final genreChart = usMusicGenreCharts.containsValue(playlistId);
    Future<void> check() async {
      await checkSession();
      if (currentRegion() != region) {
        throw const MusicCatalogException('The chart region changed.');
      }
    }

    Playlist? first;
    final positions = _PlaylistSourcePositions.chart();
    final recordings = <String, ({Video ranked, Video? timed})>{};
    final awaitingDuration = <String, List<Video>>{};
    final collections = <String>{};
    Video higherRanked(Video video, Video? previous) {
      if (previous == null) return video;
      final rank = video.index;
      final previousRank = previous.index;
      final better = rank != null &&
          rank >= 0 &&
          (previousRank == null || previousRank < 0 || rank < previousRank);
      return better ? video : previous;
    }

    final candidates = recordings.values.map((entry) {
      final (:ranked, :timed) = entry;
      return timed == null || identical(timed, ranked)
          ? ranked
          : ranked.copyWith(lengthSeconds: timed.lengthSeconds);
    }).where((video) {
      final seconds = video.lengthSeconds;
      if (seconds == null || seconds <= 0) return true;
      final fragments = awaitingDuration[video.videoId];
      return fragments == null ||
          !fragments.any((row) =>
              isGenreRecordingCollection(row.copyWith(lengthSeconds: seconds)));
    });
    final covers = _savedCovers(server);
    final account = WatchVideoAccount.fromServer(server);

    MusicCollection collection(Playlist playlist, {required bool complete}) {
      final conflicts = positions.conflicts;
      // Some instances stamp every row with zero. Keep those songs as an
      // unranked partial list. Otherwise omit only the disputed positions.
      final ranked = candidates.indexed.toList();
      final unranked = conflicts.contains(0) &&
          ranked.length > 1 &&
          ranked.every((row) => row.$2.index == 0);
      if (conflicts.isNotEmpty && !unranked) {
        ranked.removeWhere((row) => conflicts.contains(row.$2.index));
      }
      if (ranked.every((row) => (row.$2.index ?? -1) >= 0)) {
        ranked.sort((a, b) {
          final order = a.$2.index!.compareTo(b.$2.index!);
          return order != 0 ? order : a.$1.compareTo(b.$1);
        });
      }
      final top = ranked
          .take(genreChart ? musicGenreCollectionLimit : _maximumChartTracks);
      final ready = [
        for (final (_, video) in top)
          if ((video.lengthSeconds ?? 0) > 0)
            unranked ? video.copyWith(index: null) : video,
      ];
      // Keep gaps in the source ranking. An eligible row without a duration
      // cannot confirm a complete chart, even if other rows are usable.
      final finished =
          complete && conflicts.isEmpty && ready.length == top.length;
      final tracks = [
        for (final video in ready)
          _track(video, covers, server,
              isGenreListing: genreChart,
              playlistEntry: true,
              provisionalPlaylistOrigin: true),
      ];
      final author = _nonBlank(playlist.author);
      return MusicCollection(
        id: playlistId,
        title: playlist.title,
        artists: [if (author != null) author],
        playlistAuthor: author == null
            ? null
            : MusicArtistCredit(
                name: author, id: normalizeChannelId(playlist.authordId)),
        description: _nonBlank(playlist.description),
        thumbnails: _playlistPreview(ready, server),
        tracks: tracks,
        videoCount: finished ? tracks.length : playlist.videoCount,
        updated: playlist.updated,
        loadingComplete: finished,
        catalogAccount: account,
        isListed: true,
      );
    }

    var published = const <MusicTrack>[];
    for (var pageNumber = 1; pageNumber <= _maximumChartPages; pageNumber++) {
      await check();
      List<Video> source = const [];
      Future<Playlist> read() => api.getMusicChartPlaylistPage(
          playlistId, pageNumber, server, region, check,
          onSourceVideos: (rows) => source = rows);
      final page = yieldToPlayback
          ? await MusicStartupPriority.runBackground(
              checkCurrent: check, read: read)
          : await read();
      await check();
      if (page.playlistId != playlistId) {
        throw const MusicCatalogException('The server returned another chart.');
      }
      if (page.isListed == false ||
          page.type == invidiousPlaylist ||
          genreChart &&
              (page.authordId != musicChartPublisher ||
                  page.isListed != true)) {
        throw const MusicPlaylistAccessChanged();
      }
      final sourceCount = page.videos.length + page.removedByFilter;
      first ??= page;
      final repeated = !positions.add(source, sourceCount);
      for (final video in page.videos) {
        if (!_videoId.hasMatch(video.videoId) ||
            video.title?.trim().isNotEmpty != true ||
            video.hasRestrictedDownloadVisibility ||
            !musicVideoAvailable(video)) {
          continue;
        }
        // Playlist projection drops chapters and descriptions. Inspect them
        // before taking the first 50 songs, even on an overlapping page.
        final previous = recordings[video.videoId];
        if (collections.contains(video.videoId) ||
            repeated && previous == null) {
          continue;
        }
        if (isGenreRecordingCollection(video)) {
          collections.add(video.videoId);
          recordings.remove(video.videoId);
          awaitingDuration.remove(video.videoId);
          continue;
        }
        final measured = (video.lengthSeconds ?? 0) > 0;
        if (!measured) {
          if (!musicVideoAllowed(video)) continue;
          (awaitingDuration[video.videoId] ??= []).add(video);
        }
        if (repeated) continue;
        recordings[video.videoId] = (
          ranked: higherRanked(video, previous?.ranked),
          timed:
              measured ? higherRanked(video, previous?.timed) : previous?.timed,
        );
      }
      final expected = first.videoCount.clamp(0, _maximumChartTracks);
      final lastPage = positions.received >= expected;
      final snapshot = collection(first, complete: !repeated && lastPage);
      if (snapshot.loadingComplete) return snapshot;
      // For You only needs songs. A complete single page with a placeholder
      // index can supply them without ever confirming a ranked chart.
      if (allowUnrankedFallback &&
          pageNumber == 1 &&
          source.length == first.videoCount &&
          source.length == sourceCount &&
          source.every((video) => video.index == 0) &&
          positions.conflicts.contains(0) &&
          snapshot.tracks.length == candidates.length) {
        return snapshot;
      }
      if (sourceCount == 0) throw MusicChartIncomplete(snapshot.tracks);
      final tracks = snapshot.tracks;
      if (tracks.length != published.length ||
          !repeated && tracks.isNotEmpty ||
          published.indexed
              .any((row) => row.$2.videoId != tracks[row.$1].videoId)) {
        onProgress?.call(snapshot);
        published = tracks;
      }
      if (repeated || lastPage || pageNumber == _maximumChartPages) {
        throw MusicChartIncomplete(snapshot.tracks);
      }
    }
    throw const MusicCatalogException('The chart could not finish loading.');
  }

  @override
  Future<MusicCollection> getPlaylist(String id) => _loadPlaylist(id);

  @override
  Future<MusicCollection> getPlaylistProgressively(String id,
          {required void Function(MusicCollection) onProgress,
          required bool Function() isCurrent}) =>
      _loadPlaylist(id, onProgress: onProgress, isCurrent: isCurrent);

  @override
  Future<MusicCollection> getPublicPlaylistProgressively(String id,
          {required void Function(MusicCollection) onProgress,
          required bool Function() isCurrent}) =>
      _loadPlaylist(id,
          onProgress: onProgress, isCurrent: isCurrent, knownPublic: true);

  @override
  Future<MusicCollection> getPublicPlaylistWithPreview(String id,
          {required void Function(MusicCollection, Duration validFor) onPreview,
          required void Function(MusicCollection) onProgress,
          required bool Function() isCurrent}) =>
      _loadPlaylist(id,
          onPreview: onPreview,
          onProgress: onProgress,
          isCurrent: isCurrent,
          knownPublic: true);

  Future<MusicCollection> _loadPlaylist(String id,
      {void Function(MusicCollection, Duration validFor)? onPreview,
      void Function(MusicCollection)? onProgress,
      bool Function()? isCurrent,
      bool knownPublic = false,
      Server? expectedServer}) {
    final playlistId = id.startsWith('VL') ? id.substring(2) : id;
    if (!_playlistId.hasMatch(playlistId)) {
      throw const MusicCatalogException('Invalid music playlist.');
    }
    if (knownPublic &&
        (musicCharts.any((chart) => chart.playlistId == playlistId) ||
            usMusicGenreCharts.containsValue(playlistId))) {
      _requireCurrentDiscovery(isCurrent);
      return _inSession((api, server, checkSession) async {
        Future<void> check() => _checkDiscovery(checkSession, isCurrent);
        await check();
        final owner = db;
        final source = owner.getAccount(server.accountId) ?? server;
        final country = owner.getSettings(browsingCountry)?.value ?? 'US';
        final filters = MusicDiscoverCache.filterFingerprint(owner);
        final proxy = NetworkProxy.instance.config;
        final cache = MusicDiscoverCache.forProfile(owner, source.profileId,
            source: source, country: country, filters: filters, proxy: proxy);
        final reverifyDiscover =
            expectedServer != null && cache.discoveryChartDenied;
        final access = cache.chartAccess(playlistId);
        final accessRevision = access.value;
        bool accessCurrent() => access.value == accessRevision;
        Future<void> checkChart() async {
          await check();
          if (!accessCurrent()) throw const MusicPlaylistAccessChanged();
        }

        bool cacheAccessCurrent() =>
            identical(owner, db) &&
            owner.profileId == source.profileId &&
            owner.getAccount(source.accountId) == source &&
            identical(NetworkProxy.instance.config, proxy);
        bool cacheScopeCurrent() =>
            cacheAccessCurrent() &&
            (owner.getSettings(browsingCountry)?.value ?? 'US') == country &&
            MusicDiscoverCache.filterFingerprint(owner) == filters;

        final cached = cache.readChart(playlistId);
        if (cached != null) {
          onProgress?.call(MusicCollection(
            id: playlistId,
            title: 'Top 100',
            tracks: cached,
            videoCount: cached.length,
            loadingComplete: false,
            isCachedSnapshot: true,
            catalogAccount: WatchVideoAccount.fromServer(server),
            isListed: true,
          ));
        }
        final MusicCollection collection;
        try {
          collection = await _chartCollection(
              api, server, playlistId, checkChart,
              allowUnrankedFallback: expectedServer != null &&
                  playlistId == musicCharts.first.playlistId &&
                  !reverifyDiscover, onProgress: (snapshot) {
            if (accessCurrent() && (cached == null || cached.isEmpty)) {
              onProgress?.call(snapshot);
            }
          });
          if (!accessCurrent()) throw const MusicPlaylistAccessChanged();
        } on MusicPlaylistAccessChanged {
          if (accessCurrent()) {
            await cache.invalidateChart(playlistId,
                isCurrent: cacheAccessCurrent);
          }
          rethrow;
        }
        if (!collection.loadingComplete) return collection;
        final cacheWrite = cache.writeChart(playlistId, collection.tracks,
            isCurrent: () =>
                isCurrent?.call() != false &&
                accessCurrent() &&
                cacheScopeCurrent());
        if (reverifyDiscover) {
          await cacheWrite;
          await checkChart();
        } else {
          unawaited(cacheWrite);
        }
        return collection;
      }, expectedServer: expectedServer);
    }
    return _inPlaylistSession(playlistId, knownPublic,
        (api, server, checkSession) async {
      Future<void> check() async {
        await checkSession();
        if (isCurrent?.call() == false) {
          throw const MusicCatalogException('The music request was cancelled.');
        }
      }

      var cacheable = false;
      Future<MusicCollection> fetch() async {
        final result = await _fetchPlaylist(playlistId, api, server, check,
            onProgress: onProgress, knownPublic: knownPublic);
        cacheable = result.cacheable;
        return result.collection;
      }

      final library = MusicLibraryService.forProfile(db, server.profileId);
      if (onPreview == null ||
          !knownPublic ||
          (!isMusicPlaylistOverlapCandidate(playlistId) &&
              validMusicAlbumPlaylistId(playlistId) == null) ||
          library.restrictedPlaylistSource(playlistId) != null) {
        return fetch();
      }
      return api.musicPages.collection(
          id: playlistId,
          server: server,
          checkCurrent: check,
          fetch: fetch,
          onCached: onPreview,
          allowSnapshot: (_) =>
              cacheable &&
              library.restrictedPlaylistSource(playlistId) == null);
    });
  }

  Future<T> _inPlaylistSession<T>(String id, bool knownPublic,
      Future<T> Function(Service, Server, Future<void> Function()) load) {
    final library = MusicLibraryService.forProfile(db, db.profileId);
    WatchVideoAccount? binding() =>
        library.restrictedPlaylistSource(id, includeUnverified: !knownPublic);
    final restricted = binding();
    final origin = restricted?.resolve(db);
    if (restricted != null && origin == null) {
      throw const MusicPlaylistAccessChanged();
    }
    return _inSession((api, server, checkSession) async {
      final selected = WatchVideoAccount.fromServer(server);
      Future<void> check() async {
        await checkSession();
        final latest = binding();
        if (latest != null && latest != selected) {
          throw const MusicPlaylistAccessChanged();
        }
      }

      await check();
      final result = await load(api, server, check);
      await check();
      return result;
    },
        sourceBound: restricted != null || !knownPublic,
        originatingAccount: origin);
  }

  @override
  Future<MusicCollection> getSavedPlaylistProgressively(String id,
      {required void Function(MusicCollection) onProgress,
      required bool Function() isCurrent,
      bool forceRefresh = false}) async {
    final playlistId = id.startsWith('VL') ? id.substring(2) : id;
    if (!isMusicPlaylistOverlapCandidate(playlistId)) {
      return getPlaylistProgressively(id,
          onProgress: onProgress, isCurrent: isCurrent);
    }
    final knownPublic = MusicLibraryService.forProfile(db, db.profileId)
        .entries
        .any((entry) =>
            entry.kind == MusicLibraryKind.playlist &&
            entry.id == playlistId &&
            entry.isListed == true);

    void checkCaller() {
      if (!isCurrent()) {
        throw const MusicCatalogException('The music request was cancelled.');
      }
    }

    checkCaller();
    return _inPlaylistSession(playlistId, knownPublic,
        (api, server, checkSession) async {
      final owner = db;
      final proxyRevision = NetworkProxy.instance.revision;
      final revision = api.sessionRevision;
      final library = MusicLibraryService.forProfile(owner, server.profileId);
      final _PlaylistGatewayIdentity? gateway;
      try {
        gateway = await _playlistGatewayIdentity(server);
      } on MusicPlaylistAccessChanged {
        await checkSession();
        _savedPlaylists?.dispose();
        _savedPlaylists = null;
        rethrow;
      }
      await checkSession();
      checkCaller();

      final key = (
        owner: owner,
        api: api,
        sessionRevision: revision,
        proxyRevision: proxyRevision,
        connection: _playlistConnection(server),
        gateway: gateway,
      );
      final scope = _savedPlaylists;
      if (scope != null && scope.key != key) {
        scope.dispose();
        _savedPlaylists = null;
      }
      if (!library.contains(MusicLibraryKind.playlist, playlistId)) {
        return (await _fetchPlaylist(playlistId, api, server, () async {
          await checkSession();
          checkCaller();
        }, onProgress: onProgress, knownPublic: knownPublic))
            .collection;
      }

      final cache = _savedPlaylists ??= _SavedPlaylistScope(key, library);
      final entry = cache.entry(playlistId, knownPublic: knownPublic);
      Future<void> check() async {
        try {
          await checkSession();
          if (gateway != null) {
            final currentGateway = await _playlistGatewayIdentity(server);
            await checkSession();
            if (currentGateway != gateway) {
              throw const MusicPlaylistAccessChanged();
            }
          }
          if (cache.canFinish(playlistId, entry)) {
            return;
          }
        } on MusicCatalogException {
          // A retired connection cannot continue displaying its snapshot.
        }
        throw const MusicPlaylistAccessChanged();
      }

      final previous = entry.snapshot;
      if (previous != null) {
        final age = _now().difference(previous.time);
        if (!forceRefresh &&
            entry.request == null &&
            !age.isNegative &&
            age < _SavedPlaylistScope.freshness) {
          return previous.collection;
        }
        onProgress(previous.collection);
      }

      final pending = entry.request ??= _SavedPlaylistRequest();
      void progress(MusicCollection collection) {
        if (isCurrent()) onProgress(collection);
      }

      // A refresh stages every page until it can replace the complete list.
      // Cold opens can still display the same progressive prefixes as before.
      if (previous == null) pending.observers.add(progress);
      try {
        if (pending.result == null) {
          pending.result = _refreshSavedPlaylist(playlistId, api, server, check,
              cache, entry, pending, knownPublic);
        } else if (previous == null && pending.prefix != null) {
          progress(pending.prefix!);
        }
        final collection = await pending.result!;
        await check();
        checkCaller();
        return collection;
      } finally {
        pending.observers.remove(progress);
      }
    });
  }

  Future<MusicCollection> _refreshSavedPlaylist(
      String id,
      Service api,
      Server server,
      Future<void> Function() check,
      _SavedPlaylistScope cache,
      _SavedPlaylistEntry entry,
      _SavedPlaylistRequest request,
      bool knownPublic) async {
    final replacingSnapshot = entry.snapshot != null;
    try {
      final result = await _fetchPlaylist(id, api, server, check,
          knownPublic: knownPublic,
          requireComplete: replacingSnapshot,
          onProgress: request.publish, onFirstPage: (page) {
        if (replacingSnapshot &&
            (page.isListed == false || page.type == invidiousPlaylist)) {
          throw const MusicPlaylistAccessChanged();
        }
      });
      await check();
      cache.store(
          id, entry, result.cacheable ? result.collection : null, _now());
      return result.collection;
    } catch (error) {
      if (_retiresSavedPlaylist(error)) {
        cache.store(id, entry, null, _now());
        throw const MusicPlaylistAccessChanged();
      }
      rethrow;
    } finally {
      entry.request = null;
      cache.removeEmpty(id, entry);
    }
  }

  MusicMixContinuation _mixContinuation(
      String id, bool knownPublic, Service sourceApi, Server sourceServer) {
    final database = db;
    final route = BackendPlayback(sourceServer);
    final sessionRevision = sourceApi.sessionRevision;
    final proxyRevision = NetworkProxy.instance.revision;
    return (tailVideoId, {required isCurrent}) async {
      void checkSource() {
        if (!isCurrent() ||
            !identical(database, db) ||
            database.profileId != sourceServer.profileId ||
            !identical(_service ?? service, sourceApi) ||
            sessionRevision != sourceApi.sessionRevision ||
            proxyRevision != NetworkProxy.instance.revision ||
            NetworkProxy.instance.isChanging) {
          throw const MusicPlaylistAccessChanged();
        }
      }

      checkSource();
      if (!_videoId.hasMatch(tailVideoId)) {
        throw const MusicCatalogException('Invalid mix continuation.');
      }
      return _inPlaylistSession(id, knownPublic,
          (api, server, checkSession) async {
        Future<void> check() async {
          checkSource();
          await checkSession();
          checkSource();
          if (!route.matchesConnection(server) ||
              sourceServer.gatewayEnabled != server.gatewayEnabled) {
            throw const MusicPlaylistAccessChanged();
          }
        }

        await check();
        final mix = await api.getMix(id,
            continuation: tailVideoId,
            serverOverride: server,
            enrichResults: false,
            beforeRequest: check);
        await check();
        final covers = _savedCovers(server);
        return [
          for (final video in mix.videos)
            _track(video, covers, server, playlistEntry: true).toVideo()
        ];
      });
    };
  }

  Future<({MusicCollection collection, bool cacheable})> _fetchPlaylist(
      String playlistId,
      Service api,
      Server server,
      Future<void> Function() check,
      {void Function(MusicCollection)? onProgress,
      void Function(Playlist)? onFirstPage,
      bool requireComplete = false,
      bool knownPublic = false}) async {
    final covers = _savedCovers(server);
    if (playlistId.startsWith('RD')) {
      final mix = await api.getMix(playlistId,
          serverOverride: server, enrichResults: false, beforeRequest: check);
      return (
        collection: MusicCollection(
          id: playlistId,
          title: mix.title,
          artists: mix.author.isEmpty ? [] : [mix.author],
          thumbnails: _playlistPreview(mix.videos, server),
          tracks: [
            for (final video in mix.videos)
              _track(video, covers, server, playlistEntry: true)
          ],
          videoCount: mix.videoCount,
          updated: mix.updated,
          catalogAccount: WatchVideoAccount.fromServer(server),
          isListed: knownPublic ? true : null,
          continueMix: _mixContinuation(playlistId, knownPublic, api, server),
        ),
        cacheable: false
      );
    }
    final first = await api.getMusicPlaylistPage(playlistId, 1, server, check);
    bool sourceOnly(Playlist page) =>
        page.isListed == false || page.type == invidiousPlaylist;
    final sourceBound = sourceOnly(first);
    final library = MusicLibraryService.forProfile(db, server.profileId);
    Future<void> restrictSource() async {
      await check();
      await library.restrictPlaylist(
          playlistId, WatchVideoAccount.fromServer(server));
    }

    if (first.playlistId != playlistId) {
      throw const MusicCatalogException(
          'The server returned another playlist.');
    }
    if (sourceBound) {
      await restrictSource();
      if (knownPublic) throw const MusicPlaylistAccessChanged();
    }
    if (onFirstPage != null) {
      await check();
      onFirstPage(first);
    }
    final author = _nonBlank(first.author);
    final authorId = normalizeChannelId(first.authordId) ??
        channelIdFromAuthorUrl(first.authorUrl);
    final albumId = validMusicAlbumPlaylistId(playlistId);
    final albumTitle =
        albumId != null && first.title.trim().isNotEmpty ? first.title : null;
    var thumbnails = const <ImageObject>[];
    var page = first;
    var hasFilteredEntries = false;
    var removed = 0;
    final tracks = <MusicTrack>[];
    final signatures = <String>{};
    final identities = <String>{};
    MusicCollection snapshot({required bool complete}) => MusicCollection(
          id: playlistId,
          title: first.title,
          artists: [if (author != null) author],
          playlistAuthor: author == null
              ? null
              : MusicArtistCredit(name: author, id: authorId),
          description: _nonBlank(first.description),
          thumbnails: thumbnails,
          tracks: List.unmodifiable(tracks),
          videoCount: first.videoCount,
          updated: first.updated,
          loadingComplete: complete,
          catalogAccount: WatchVideoAccount.fromServer(server),
          isListed: sourceBound
              ? false
              : first.isListed ?? (knownPublic ? true : null),
        );

    for (var pageNumber = 1;
        pageNumber <= _maximumPlaylistPages;
        pageNumber++) {
      await check();
      if (pageNumber > 1 &&
          page.playlistId == playlistId &&
          !sourceBound &&
          sourceOnly(page)) {
        await restrictSource();
        throw const MusicPlaylistAccessChanged();
      }
      if (page.playlistId != playlistId ||
          page.videoCount != first.videoCount) {
        throw const MusicCatalogException(
            'The music playlist changed while loading. Retry the request.');
      }
      final signature = jsonEncode([
        for (final video in page.videos)
          [video.videoId, video.indexId, video.index],
        page.removedByFilter,
      ]);
      if (page.videoCount < 0 ||
          page.removedByFilter < 0 ||
          (page.videos.isNotEmpty && !signatures.add(signature))) {
        throw const MusicCatalogException(
            'The server returned an invalid music playlist page.');
      }
      final provisionalPlaylistOrigin = !sourceBound &&
          (knownPublic || first.isListed == true) &&
          library.restrictedPlaylistSource(playlistId) == null;
      if (thumbnails.isEmpty) {
        thumbnails = _playlistPreview(page.videos, server);
      }
      for (final video in page.videos) {
        final identity = playlistSourceEntryId(video);
        if (identity == null || identities.add(identity)) {
          tracks.add(_track(video, covers, server,
              albumPlaylistId: albumId,
              albumTitle: albumTitle,
              playlistEntry: true,
              sourceBound: sourceBound,
              provisionalPlaylistOrigin: provisionalPlaylistOrigin));
        }
      }
      // Invidious pages can overlap. Filtered entries have already lost their
      // source identities, so adding their counts could finish too early.
      // When filtering occurred, wait for the server's terminal empty page.
      // A final lookback-only window may precede it; the repeated-page and
      // page-budget guards still bound that traversal.
      hasFilteredEntries |= page.removedByFilter > 0;
      removed += page.removedByFilter;
      if ((!hasFilteredEntries && tracks.length >= first.videoCount) ||
          (page.videos.isEmpty && page.removedByFilter == 0)) {
        if (requireComplete &&
            (tracks.length > first.videoCount ||
                tracks.length + removed < first.videoCount)) {
          throw const MusicCatalogException(
              'The music playlist could not finish loading.');
        }
        return (
          collection: snapshot(complete: true),
          cacheable: first.isListed == true &&
              first.type != invidiousPlaylist &&
              !hasFilteredEntries &&
              tracks.length == first.videoCount,
        );
      }
      onProgress?.call(snapshot(complete: false));
      if (pageNumber == _maximumPlaylistPages) break;
      page = await api.getMusicPlaylistPage(
          playlistId, pageNumber + 1, server, check);
    }
    throw const MusicCatalogException(
        'The music playlist could not finish loading.');
  }
}

/// Counts positions before filtering, without publishing hidden rows.
class _PlaylistSourcePositions {
  _PlaylistSourcePositions() : _chartSlots = null;
  _PlaylistSourcePositions.chart() : _chartSlots = {};

  final Map<int, String>? _chartSlots;
  final conflicts = <int>{};
  final _windows = <String>{};
  final _occurrences = <String>{};
  int _known = 0;
  int _minimumUnknown = 0;

  int get received => _known + _minimumUnknown;

  /// Returns false if the server repeated a window.
  bool add(List<Video> source, int sourceCount) {
    var unknown = sourceCount - source.length;
    final window = jsonEncode([
      for (final video in source) [video.videoId, video.indexId, video.index],
      unknown,
    ]);
    if (source.isNotEmpty && !_windows.add(window)) return false;
    for (final video in source) {
      // Keep occurrence IDs even on repeated slots. A later window may omit
      // the rank and carry only the entry ID.
      final occurrence = playlistSourceEntryId(video);
      final fresh = occurrence == null || _occurrences.add(occurrence);
      // On a chart, a published position counts once even if the server
      // rotates its entry ID. Different occupants make that rank unreliable.
      final rank = video.index;
      if (_chartSlots != null && rank != null && rank >= 0) {
        final occupant = _chartSlots[rank];
        if (occupant != null) {
          if (occupant != video.videoId) conflicts.add(rank);
          continue;
        }
        _chartSlots[rank] = video.videoId;
      }
      if (occurrence == null &&
          (video.title == Video.privatePlaceholderTitle ||
              !InvidiousMusicCatalogService._videoId.hasMatch(video.videoId))) {
        unknown++;
      } else if (fresh) {
        _known++;
      }
    }
    // Unreadable rows may overlap too. Only the largest single-page count
    // is guaranteed distinct when there is no occurrence metadata.
    _minimumUnknown = max(_minimumUnknown, unknown);
    return true;
  }
}

class _GenreProgress {
  _GenreProgress(this.scope);

  final Object scope;
  final songs = <MusicTrack>[];
  final inconclusive = <MusicTrack>{};
  final seen = <String>{};
  int attempt = 0;
  List<_GenreSearch>? sources;
  int pagesRead = 0;
  final unfinished = <_GenrePage>[];
  final replay = <_GenrePage>[];

  void commitUnfinished() {
    for (final page in unfinished) {
      songs.addAll(page.ready.nonNulls);
    }
    unfinished.clear();
  }

  Iterable<_GenrePage> get pages sync* {
    yield* unfinished;
    yield* replay;
    if (sources?.firstOrNull?.page case final page?) yield page;
  }

  Iterable<MusicTrack> get rows =>
      songs.followedBy(pages.expand((page) => page.ready.nonNulls));
  Iterable<MusicTrack> get retained => inconclusive.isEmpty
      ? rows
      : rows.where((track) => !inconclusive.contains(track));

  void remove(MusicTrack track) {
    if (songs.remove(track)) return;
    for (final page in pages) {
      final index = page.ready.indexOf(track);
      if (index >= 0) page.ready[index] = null;
    }
  }
}

class _GenreSearch {
  _GenreSearch(this.query);

  final String query;
  _GenrePage? page;
  int nextPage = 1;
  int stalledPages = 0;
}

class _GenrePage {
  _GenrePage(
      List<String> ids, this.musicEvidence, this.publishers, this.rowCount)
      : pending = List<String?>.of(ids),
        ready = List<MusicTrack?>.filled(ids.length, null);

  _GenrePage.tail(_GenrePage page, int start, int end)
      : pending = page.pending.sublist(start, end),
        ready = page.ready.sublist(start, end),
        musicEvidence = page.musicEvidence,
        publishers = page.publishers,
        rowCount = end - start;

  // Workers can finish out of order. Clear a slot only after verification and
  // admission, so suspended and failed requests leave their IDs for retry.
  final List<String?> pending;
  final List<MusicTrack?> ready;
  int offset = 0;
  int started = 0;
  int gained = 0;
  final int rowCount;
  final awaitingAdmission = <int, List<MusicTrack>>{};
  final bool Function(Video, bool)? musicEvidence;
  final Map<String, String> publishers;
}

/// Keep each artist endpoint's Retry-After across listings on that connection.
class _ArtistPageCooldown {
  ({Object owner, BackendPlayback route, DateTime until})? _cooldown;

  DateTime? _deadline(Server server) {
    final cooldown = _cooldown;
    return cooldown != null &&
            identical(cooldown.owner, db) &&
            cooldown.route.matchesConnection(server)
        ? cooldown.until
        : null;
  }

  Future<T> request<T>(Server server, DateTime Function() now,
      Future<void> Function() checkSession, Future<T> Function() load) async {
    final remaining = _deadline(server)?.difference(now());
    if (remaining != null && remaining > Duration.zero) {
      throw InvidiousServiceError('The artist endpoint is cooling down.',
          statusCode: 429, retryAfter: remaining);
    }
    try {
      return await load();
    } on InvidiousServiceError catch (error) {
      await checkSession();
      final delay = error.localRetryAfterFor(server.url);
      if (delay != null && delay > Duration.zero) {
        final until = now().add(delay);
        if (_deadline(server)?.isAfter(until) != true) {
          _cooldown = (owner: db, route: BackendPlayback(server), until: until);
        }
      }
      rethrow;
    }
  }
}
