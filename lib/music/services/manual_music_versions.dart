part of 'invidious_music_catalog_service.dart';

extension on InvidiousMusicCatalogService {
  Future<List<Video>> _findMusicVersions(
      Video original,
      bool Function() isCurrent,
      void Function(List<Video>)? onPartialResults) async {
    if (!isCurrent() ||
        !canFindMusicVersions(original) ||
        !musicVideoAllowed(original)) {
      return const [];
    }
    final recording =
        MusicVideoRecording.fromSong(original, allowMissingDuration: true)!;
    final connection = original.backendPlayback ?? original.playbackConnection;
    final source = original.watchSource;
    final account = source?.resolve(db);
    if (source != null && account == null) return const [];
    return _inSession((api, selected, checkSession) async {
      final activity = connection == null
          ? await ActivityInstanceRoute.resolve(db, InstanceActivity.music,
              publicContent: original.canRoutePublicly,
              originatingAccount: account,
              allowSharedBackups: false)
          : null;
      await checkSession();
      final route = connection ??
          BackendPlayback(selected,
              activityRoute:
                  activity?.requiresScopedPlayback == true ? activity : null);
      final server = route.server;
      final origin = Uri.tryParse(server.url);
      if (origin == null ||
          !const {'http', 'https'}.contains(origin.scheme) ||
          origin.host.isEmpty ||
          origin.userInfo.isNotEmpty ||
          isOfficialYoutubeUrl(origin) ||
          account != null && !route.matchesConnection(account)) {
        return const <Video>[];
      }
      final playability =
          MusicRecommendationPlayability.forProfile(db, db.profileId);
      final routeFailureRevision = playability.routeFailureRevision;
      final seen = {original.videoId, musicTimelineId(original)};
      final choices = <Video?>[];
      var stopped = false;
      bool current() =>
          !stopped &&
          isCurrent() &&
          musicVideoAllowed(original) &&
          (source == null || source.resolve(db) != null) &&
          route.isAdmitted(db);

      Future<void> check() async {
        await InvidiousMusicCatalogService._checkDiscovery(
            checkSession, current);
        if (playability.routeFailureRevision != routeFailureRevision) {
          throw const MusicCatalogConnectionFailure(
              'The Music connection could not verify another opening.');
        }
        final delay = api.musicSpeculationCooldown(server);
        final recovery = _alternateCooldown;
        final savedDelay = recovery != null &&
                identical(recovery.owner, db) &&
                recovery.route.matchesConnection(server)
            ? recovery.until.difference(_now())
            : null;
        final remaining =
            (savedDelay ?? Duration.zero) > (delay ?? Duration.zero)
                ? savedDelay
                : delay;
        if (remaining != null && remaining > Duration.zero) {
          throw InvidiousServiceError('The instance requested a cooldown.',
              statusCode: 429, retryAfter: remaining);
        }
      }

      bool matches(Video video, {required bool detail}) {
        if (!automaticMusicCandidate(video) || !musicVideoAllowed(video)) {
          return false;
        }
        if (recording.matchRecovery(video, fullMetadata: detail) !=
            MusicRecoveryMatch.rejected) {
          return true;
        }
        // Topic search rows can omit the distributor metadata. Read details
        // for an exact title, then require an actual Art Track by this performer.
        final music = video.musicMetadata;
        final art = video.isStockArtTrack || music?.isArtTrack == true;
        if (!art &&
            (detail ||
                video.author?.toLowerCase().endsWith(' - topic') != true)) {
          return false;
        }
        return plausibleMusicRecordingTitle(
            MusicTrack(
              videoId: video.videoId,
              title: music?.title ?? video.title ?? '',
              uploaderName: video.author,
            ),
            recording.title);
      }

      List<Video> snapshot() =>
          List.unmodifiable(choices.nonNulls.where(musicVideoAllowed));

      try {
        for (final query in [
          '${recording.artist} ${recording.title}',
          '${recording.title} cover'
        ]) {
          await check();
          final page =
              await api.searchMusic(query, SearchType.video, server, check);
          await check();
          final rows = page.videos
              .take(20)
              .where((row) =>
                  InvidiousMusicCatalogService._videoId.hasMatch(row.videoId) &&
                  !seen.contains(row.videoId) &&
                  matches(row, detail: false) &&
                  seen.add(row.videoId))
              .take(6)
              .toList();
          final offset = choices.length;
          choices.addAll(List<Video?>.filled(rows.length, null));
          var next = 0;
          Future<void> inspect() async {
            try {
              while (next < rows.length && current()) {
                final index = next++;
                final id = rows[index].videoId;
                await check();
                final Video detail;
                try {
                  detail =
                      await api.getCatalogSongVideo(id, server, null, check);
                } on InvidiousServiceError catch (error) {
                  if (classifyMusicAlternateFailure(error) !=
                      MusicAlternateUploadStatus.exhausted) {
                    rethrow;
                  }
                  continue;
                } on FormatException {
                  continue;
                }
                await check();
                if (detail.videoId != id || !matches(detail, detail: true)) {
                  continue;
                }
                final prepared =
                    prepareAlternateMusicRenditions(detail, server);
                if (prepared == null) continue;
                final track = _track(detail, const {}, server,
                    knownPublic: rows[index].canRoutePublicly,
                    sourceBound: detail.watchSource != null);
                final upload = prepared.copyWith(
                    isListed: track.isListed,
                    watchSource: track.watchSource,
                    musicMetadata: detail.resolveMusicMetadata(
                        detail.musicMetadata ?? track.musicMetadata),
                    playbackConnection: route,
                    backendPlayback: original.backendPlayback);
                if (!await playability.verifyPreparedOpening(upload, route,
                    isCurrent: () => current() && musicVideoAllowed(upload))) {
                  continue;
                }
                await check();
                choices[offset + index] = upload;
                onPartialResults?.call(snapshot());
              }
            } catch (_) {
              stopped = true;
              rethrow;
            }
          }

          await Future.wait(
              [for (var i = 0; i < 2 && i < rows.length; i++) inspect()],
              eagerError: true);
        }
        await check();
        return snapshot();
      } on InvidiousServiceError catch (error) {
        final delay = error.localRetryAfterFor(server.url);
        if (delay != null && delay > Duration.zero) {
          api.rememberMusicMediaCooldown(server, delay);
        }
        rethrow;
      }
    },
        playbackSource: connection,
        sourceBound: !original.canRoutePublicly,
        originatingAccount: account);
  }
}
