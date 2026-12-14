part of 'invidious_music_catalog_service.dart';

extension on InvidiousMusicCatalogService {
  Future<MusicAlternateUploadResult> _prepareAlternate(
    Video original,
    Server? expectedServer,
    bool Function() isCurrent, {
    bool allowMissingDuration = false,
  }) async {
    const exhausted = MusicAlternateUploadResult(
      MusicAlternateUploadStatus.exhausted,
    );
    const cancelled = MusicAlternateUploadResult(
      MusicAlternateUploadStatus.cancelled,
    );
    if (!isCurrent()) return cancelled;
    final recording = MusicVideoRecording.fromSong(original,
        allowMissingDuration: allowMissingDuration);
    if (recording == null ||
        !InvidiousMusicCatalogService._videoId.hasMatch(original.videoId) ||
        original.downloadPlaybackOnly ||
        original.explicitMusicDownload != null ||
        CachedMusicPlayback.of(original) != null ||
        original.playbackSourceId is MusicAlternateUpload ||
        !musicVideoAllowed(original)) {
      return exhausted;
    }

    Future<MusicAlternateUploadResult> guarded(bool Function() current,
        Future<MusicAlternateUploadResult> Function() resolve) async {
      try {
        if (!current()) return cancelled;
        final result = await resolve();
        if (!current()) return cancelled;
        if (!musicVideoAllowed(original)) return exhausted;
        if (result.automatic case final upload?) {
          if (!musicVideoAllowed(upload)) return exhausted;
        }
        if (result.status == MusicAlternateUploadStatus.choose) {
          final allowed = result.choices.where(musicVideoAllowed).toList();
          return allowed.isEmpty
              ? exhausted
              : MusicAlternateUploadResult(MusicAlternateUploadStatus.choose,
                  choices: List.unmodifiable(allowed));
        }
        return result;
      } on MusicCatalogException {
        // _inSession and _checkDiscovery revoke an account or occurrence.
        return cancelled;
      } catch (error) {
        if (!current()) return cancelled;
        final status = classifyMusicAlternateFailure(error);
        // Even a structured 404 on the search endpoint says nothing about
        // the requested recording. Item refusals are consumed above on details.
        return MusicAlternateUploadResult(
          status == MusicAlternateUploadStatus.exhausted
              ? MusicAlternateUploadStatus.instanceUnavailable
              : status,
          failure: error,
        );
      }
    }

    final budget = MusicStartupBudget.current;
    return guarded(isCurrent, () async {
      final connection =
          original.backendPlayback ?? original.playbackConnection;
      final source = original.watchSource;
      final account = source?.resolve(db);
      if (source != null && account == null) return cancelled;
      return _inSession((api, selected, checkSession) async {
        final activity = connection == null &&
                (original.canRoutePublicly || account != null)
            ? await ActivityInstanceRoute.resolve(db, InstanceActivity.music,
                publicContent: original.canRoutePublicly,
                originatingAccount: account)
            : null;
        await checkSession();
        if (activity != null &&
            !BackendPlayback(selected).matchesConnection(activity.primary)) {
          return cancelled;
        }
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
            isOfficialYoutubeUrl(origin)) {
          return const MusicAlternateUploadResult(
            MusicAlternateUploadStatus.blockedOrigin,
          );
        }
        Future<void> checkWith(bool Function() current) async {
          await InvidiousMusicCatalogService._checkDiscovery(
            checkSession,
            current,
          );
          if (!musicVideoAllowed(original)) {
            throw const MusicCatalogException(
                'The Music recording is no longer allowed.');
          }
          final cooldown = _alternateCooldown;
          if (cooldown != null &&
              identical(cooldown.owner, db) &&
              cooldown.route.matchesConnection(selected)) {
            final remaining = cooldown.until.difference(_now());
            if (remaining > Duration.zero) {
              throw InvidiousServiceError(
                'The instance requested a cooldown.',
                statusCode: 429,
                retryAfter: remaining,
              );
            }
          }
        }

        Future<T> withCooldown<T>(Future<T> Function() request) async {
          try {
            return await request();
          } on InvidiousServiceError catch (error) {
            await checkSession();
            final delay = error.localRetryAfterFor(server.url);
            if (delay != null && delay > Duration.zero) {
              final until = _now().add(delay);
              final previous = _alternateCooldown;
              if (previous == null ||
                  !identical(previous.owner, db) ||
                  !previous.route.matchesConnection(selected) ||
                  until.isAfter(previous.until)) {
                _alternateCooldown = (owner: db, route: route, until: until);
              }
            }
            rethrow;
          }
        }

        // Rank at most one search page. Inspect details sequentially so a
        // refusal or cooldown can stop the very next candidate lookup.
        Future<void> checkSearch() => checkWith(isCurrent);
        await checkSearch();
        final results = await withCooldown(() => MusicPlaybackTrace.withRole(
            MusicRequestRole.alternate,
            () => api.searchMusic(
                  '${recording.artist} ${recording.title}',
                  SearchType.video,
                  server,
                  checkSearch,
                )));
        await checkSearch();
        // Restoring the saved original has its own scoped metadata/decoder
        // attempt. The replacement page must never schedule it a second time.
        final savedOriginal = original.musicMetadata?.versionOrigin?.originalId;
        final playability =
            MusicRecommendationPlayability.forProfile(db, db.profileId);
        MusicPlayabilityPreference preference(Video video) =>
            playability.preferenceFor(
                video.isListed == null &&
                        video.hasPublicWatchOrigin(fromPublicListing: true)
                    ? video.copyWith(isListed: true)
                    : video,
                route);
        final eligible = results.videos.take(12).where((row) =>
            row.videoId != original.videoId &&
            row.videoId != savedOriginal &&
            InvidiousMusicCatalogService._videoId.hasMatch(row.videoId) &&
            musicVideoAllowed(row) &&
            preference(row) != MusicPlayabilityPreference.rejected);
        final ranked = {
          for (final row in recording.rankAudioSearchRows(eligible,
              preferredPlayback: (row) => preference(row).index))
            row.videoId,
        }.take(3).toList(growable: false);
        final choices = <Video>[];
        var blocked = false;
        var index = 0;
        Future<MusicAlternateUploadResult> inspect(
            bool Function() current) async {
          Future<void> check() => checkWith(current);
          while (index < ranked.length) {
            final id = ranked[index++];
            await check();
            final Video detail;
            try {
              detail = await withCooldown(() => MusicPlaybackTrace.withRole(
                  MusicRequestRole.alternate,
                  () => api.getCatalogSongVideo(id, server, null, check),
                  candidate: index));
            } on InvidiousServiceError catch (error) {
              if (classifyMusicAlternateFailure(error) !=
                  MusicAlternateUploadStatus.exhausted) {
                rethrow;
              }
              continue;
            } on FormatException {
              // Details that identify another video cannot verify this row.
              continue;
            }
            await check();
            if (detail.videoId != id || !musicVideoAllowed(detail)) continue;
            final match = recording.matchAudio(detail, fullMetadata: true);
            if (match == AudioUploadMatch.rejected) continue;
            final streams = collectAudioStreamSources(detail, (candidate) {
              final url = alternateMusicAudioUrl(candidate, server);
              if (url == null) blocked = true;
              return url;
            }, music: true, includeCombined: false);
            if (streams.adaptive.isEmpty) continue;
            final upload = detail.copyWith(
              adaptiveFormats: [
                for (final entry in streams.adaptive.entries)
                  AdaptiveFormat.fromJson(
                      {...entry.value.toJson(), 'url': entry.key}),
              ],
              formatStreams: null,
              hlsUrl: null,
              dashUrl: null,
              playbackConnection: route,
              backendPlayback: original.backendPlayback,
              playbackSourceId: MusicUploadCandidate(index),
            );
            if (preference(upload) == MusicPlayabilityPreference.rejected) {
              continue;
            }
            if (match == AudioUploadMatch.preferred) {
              return MusicAlternateUploadResult(
                MusicAlternateUploadStatus.ready,
                automatic: upload,
                remainingCandidates: index == ranked.length && choices.isEmpty
                    ? null
                    : MusicAlternateUploadCursor((active) {
                        Future<MusicAlternateUploadResult> resume() =>
                            guarded(active, () => inspect(active));
                        return budget == null ? resume() : budget.run(resume);
                      }),
              );
            }
            choices.add(upload);
          }
          await check();
          if (choices.isNotEmpty) {
            return MusicAlternateUploadResult(
              MusicAlternateUploadStatus.choose,
              choices: List.unmodifiable(choices),
            );
          }
          return blocked
              ? const MusicAlternateUploadResult(
                  MusicAlternateUploadStatus.blockedOrigin,
                )
              : exhausted;
        }

        return inspect(isCurrent);
      },
          expectedServer: expectedServer,
          playbackSource: connection,
          sourceBound: !original.canRoutePublicly,
          originatingAccount: account);
    });
  }
}
