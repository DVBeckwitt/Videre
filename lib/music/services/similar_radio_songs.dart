part of 'invidious_music_catalog_service.dart';

SimilarRecording? _similarRecording(Video video) {
  final music = video.musicMetadata;
  if (music == null) return null;
  final artist = music.artistNavigationCredits.firstOrNull?.name.trim();
  final title = music.title.trim();
  if (artist == null || artist.isEmpty || title.isEmpty) return null;
  return (artist: artist, title: title);
}

extension on InvidiousMusicCatalogService {
  Future<List<Video>> _similarRadioSongs(
      Video anchor,
      Iterable<Video> known,
      Set<String> excludeVideoIds,
      Set<String> hiddenArtists,
      bool Function() isCurrent,
      void Function(List<Video>)? onPartialResults) async {
    final owner = db;
    final profile = owner.profileId;
    final consent = MusicSimilarRadioPreferences.revision.value;
    bool enabled() =>
        isCurrent() &&
        identical(owner, db) &&
        owner.profileId == profile &&
        MusicSimilarRadioPreferences.revision.value == consent &&
        MusicSimilarRadioPreferences.enabled(owner);
    final seed = _similarRecording(anchor);
    if (!enabled() ||
        seed == null ||
        !canFindMusicVersions(anchor) ||
        !anchor.canRoutePublicly ||
        !automaticMusicCandidate(anchor) ||
        !musicVideoAllowed(anchor)) {
      return const [];
    }
    final recommendations = RecommendationService.forProfile(owner, profile);
    if (recommendations.eligibleMusicVideos([anchor]).isEmpty) return const [];
    final skip = {
      ...excludeVideoIds,
      anchor.videoId,
      for (final v in known) v.videoId
    };
    final knownRecordings = [seed, ...known.map(_similarRecording).nonNulls];
    final preferenceBlocks =
        recommendations.blockedCreators(RecommendationDomain.music);
    final blocked = {...hiddenArtists, ...preferenceBlocks.map((b) => b.label)};
    final connection = anchor.backendPlayback ?? anchor.playbackConnection;
    return _inSession((api, server, checkSession) async {
      final activity = await ActivityInstanceRoute.resolve(
          owner, InstanceActivity.music,
          publicContent: true,
          recentlyFailed: api.backendHealth.hasRecentInstanceStartupFailure);
      final backendRetries = PlaybackInstanceFallback.backendRetries(owner);
      BackendPlayback newPlaybackRoute() => BackendPlayback(server,
          health: api.backendHealth,
          backendRetries: backendRetries,
          reliabilityOwner: activity.owner,
          activityRoute:
              activity.requiresScopedPlayback ? activity.restart() : null);
      final route = newPlaybackRoute();
      if (!route.matchesConnection(activity.primary)) return const <Video>[];
      final playability =
          MusicRecommendationPlayability.forProfile(owner, profile);
      final failureRevision = playability.routeFailureRevision;
      final session = api.sessionRevision;
      final proxy = NetworkProxy.instance.revision;
      var routeFailed = false;
      bool current() =>
          !routeFailed &&
          enabled() &&
          route.isAdmitted(owner) &&
          api.sessionRevision == session &&
          !NetworkProxy.instance.isChanging &&
          NetworkProxy.instance.revision == proxy &&
          PlaybackInstanceFallback.backendRetries(owner) == backendRetries &&
          playability.routeFailureRevision == failureRevision &&
          api.musicSpeculationCooldown(server) == null;
      Future<void> check() async {
        await InvidiousMusicCatalogService._checkDiscovery(
            checkSession, current);
      }

      if (!current()) return const <Video>[];
      await check();
      final suggestions = await _similarity.similarTracks(seed,
          scope: (owner, profile, consent, server.accountId, session),
          isCurrent: current);
      if (!current() || suggestions.isEmpty) return const <Video>[];
      final names = similarRadioCandidates(suggestions,
          known: knownRecordings, hiddenArtists: blocked);
      final details = <String, Future<Video>>{};
      Future<Video?> resolve(SimilarRecording song) async {
        final recording = MusicVideoRecording.fromArtistTitle(
            artist: song.artist, title: song.title);
        if (recording == null) return null;
        await check();
        final result = await api.searchMusic(
            [song.artist, song.title].join(' '),
            SearchType.video,
            server,
            check);
        await check();
        final hits = result.videos
            .take(20)
            .where((v) =>
                InvidiousMusicCatalogService._videoId.hasMatch(v.videoId) &&
                v.hasPublicWatchOrigin(fromPublicListing: true) &&
                v.title?.isNotEmpty == true &&
                automaticMusicCandidate(v) &&
                musicVideoAllowed(v) &&
                !skip.contains(v.videoId) &&
                plausibleMusicRecordingTitle(
                    _track(v, const {}, server, knownPublic: true), song.title))
            .take(3);
        for (final hit in hits) {
          await check();
          if (skip.contains(hit.videoId)) continue;
          final Video detail;
          try {
            detail = await details.putIfAbsent(
                hit.videoId,
                () =>
                    api.getCatalogSongVideo(hit.videoId, server, null, check));
          } on InvidiousServiceError catch (error) {
            if (classifyMusicAlternateFailure(error) !=
                MusicAlternateUploadStatus.exhausted) {
              rethrow;
            }
            continue;
          }
          await check();
          if (detail.videoId != hit.videoId ||
              detail.title?.isNotEmpty != true ||
              !detail.hasPublicWatchOrigin(fromPublicListing: true) ||
              !automaticMusicCandidate(detail) ||
              !musicVideoAllowed(detail)) {
            continue;
          }
          final track = _track(detail, const {}, server, knownPublic: true);
          final exact = matchesMusicRecording(track,
                  title: song.title, artist: song.artist) ||
              recording.matchRecovery(detail, fullMetadata: true).index >=
                  MusicRecoveryMatch.exact.index;
          if (!exact ||
              recommendations.eligibleMusic([track]).isEmpty ||
              !skip.add(hit.videoId)) {
            continue;
          }
          final prepared = prepareAlternateMusicRenditions(detail, server);
          if (prepared == null) continue;
          // The candidate inherits the active Music preferences with its own
          // playback budget. Its speculative lookup stays on this instance.
          final playbackRoute = newPlaybackRoute();
          final upload = prepared.copyWith(
              isListed: true,
              musicMetadata: detail.resolveMusicMetadata(
                  detail.musicMetadata ?? track.musicMetadata),
              playbackConnection: playbackRoute);
          final playable = await playability.prepareDecodedOpening(
              upload, playbackRoute,
              isCurrent: () => current() && musicVideoAllowed(upload));
          if (playable != null) {
            await check();
            return playable;
          }
        }
        return null;
      }

      final matches = List<Video?>.filled(names.length, null);
      List<Video> snapshot() => List.unmodifiable(
          recommendations.eligibleMusicVideos(matches.nonNulls));
      Future<void> collect(int index) async {
        final Video? playable;
        try {
          playable = await resolve(names[index]);
        } on InvidiousServiceError catch (error) {
          if (classifyMusicAlternateFailure(error) !=
              MusicAlternateUploadStatus.exhausted) {
            routeFailed = true;
          }
          final cooldown = error.localRetryAfterFor(server.url);
          if (cooldown != null && cooldown > Duration.zero) {
            api.rememberMusicMediaCooldown(server, cooldown);
          }
          return;
        } on FormatException {
          return;
        } on TimeoutException {
          return;
        }
        if (playable == null || !current()) return;
        matches[index] = playable;
        onPartialResults?.call(snapshot());
      }

      await Future.wait([for (var i = 0; i < names.length; i++) collect(i)]);
      await check();
      return snapshot();
    },
        speculative: true,
        speculationCurrent: enabled,
        playbackSource: connection);
  }
}
