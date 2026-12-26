part of 'invidious_music_catalog_service.dart';

/// Keep the default Music audio track on the selected instance, including
/// compatible muxed renditions when the provider omits audio-only streams.
Video? prepareAlternateMusicRenditions(Video detail, Server server,
    {void Function()? onBlocked}) {
  final normalized = <String, String?>{};
  final streams = collectAudioStreamSources(
      detail,
      (raw) => normalized.putIfAbsent(raw, () {
            final url = alternateMusicAudioUrl(raw, server);
            if (url == null) onBlocked?.call();
            return url;
          }),
      music: true);
  if (streams.adaptive.isEmpty && streams.combined.isEmpty) return null;
  final copied = <String>{};
  return detail.copyWith(
    adaptiveFormats: [
      for (final entry in streams.adaptive.entries)
        AdaptiveFormat.fromJson({...entry.value.toJson(), 'url': entry.key}),
    ],
    formatStreams: streams.combined.isEmpty
        ? null
        : [
            for (final stream in detail.formatStreams ?? const <FormatStream>[])
              if (normalized[stream.url] case final url?
                  when !stream.isLegacyHd720 &&
                      streams.combined.contains(url) &&
                      copied.add(url))
                FormatStream.fromJson({...stream.toJson(), 'url': url}),
          ],
    hlsUrl: null,
    dashUrl: null,
  );
}

extension on InvidiousMusicCatalogService {
  Future<MusicAlternateUploadResult> _prepareAlternate(
    Video original,
    Server? expectedServer,
    bool Function() isCurrent, {
    bool manualSearch = false,
    bool savedSong = false,
    bool exactOnly = false,
  }) async {
    const exhausted = MusicAlternateUploadResult(
      MusicAlternateUploadStatus.exhausted,
    );
    const cancelled = MusicAlternateUploadResult(
      MusicAlternateUploadStatus.cancelled,
    );
    if (!isCurrent()) return cancelled;
    final allowVersions = !manualSearch &&
        !exactOnly &&
        original.canRoutePublicly &&
        !MusicStartupBudget.speculative;
    var includeVersions = !savedSong && allowVersions;
    final publicCopies = savedSong || includeVersions || exactOnly;
    final recording = MusicVideoRecording.fromSong(original,
        allowMissingDuration: manualSearch || publicCopies);
    if (recording == null ||
        (exactOnly && !original.canRoutePublicly) ||
        (savedSong &&
            (original.musicMetadata?.versionOrigin?.manual == true ||
                original.watchSource?.isProvisionalPlaylistOrigin == true)) ||
        !InvidiousMusicCatalogService._videoId.hasMatch(original.videoId) ||
        (!manualSearch && original.hasRestrictedWatchVisibility) ||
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

        // Recovery already tried the earlier original. A fresh saved-song
        // lookup may reconsider it only when it was a public listing.
        final version = original.musicMetadata?.versionOrigin;
        final savedOriginal = savedSong && version?.publiclyListed == true
            ? null
            : version?.originalId;
        final history = savedSong
            ? MusicAvailabilityHistory.forConnection(db, server)
            : null;
        final playability =
            MusicRecommendationPlayability.forProfile(db, db.profileId);
        MusicPlayabilityPreference preference(Video video) =>
            playability.preferenceFor(
                video.isListed == null &&
                        video.hasPublicWatchOrigin(fromPublicListing: true)
                    ? video.copyWith(isListed: true)
                    : video,
                route);
        MusicRecoveryMatch match(Video row, {required bool fullMetadata}) {
          if (publicCopies && !exactOnly) {
            return recording.matchRecovery(row, fullMetadata: fullMetadata);
          }
          return switch (
              recording.matchAudio(row, fullMetadata: fullMetadata)) {
            AudioUploadMatch.preferred => MusicRecoveryMatch.preferred,
            AudioUploadMatch.possible => MusicRecoveryMatch.uncertain,
            AudioUploadMatch.rejected => MusicRecoveryMatch.rejected,
          };
        }

        final ranked = <({String id, MusicRecoveryMatch estimate})>[];
        final seen = <String>{};
        List<Video>? deferredVersions = savedSong && allowVersions ? [] : null;
        void rankPage(List<Video> page, {bool coversOnly = false}) {
          final candidates = page
              .where((row) =>
                  row.videoId != original.videoId &&
                  row.videoId != savedOriginal &&
                  InvidiousMusicCatalogService._videoId.hasMatch(row.videoId) &&
                  musicVideoAllowed(row) &&
                  (!publicCopies ||
                      row.hasPublicWatchOrigin(fromPublicListing: true)) &&
                  history?.recentlyMissing(row.videoId) != true)
              .toList();
          final evidence = {
            for (final row in candidates) row.videoId: preference(row),
          };
          final eligible = candidates.where((row) =>
              evidence[row.videoId] != MusicPlayabilityPreference.rejected);
          // Thin imported rows often lack an artist channel or duration.
          // Among comparable releases prefer proved playback and official
          // audio before consulting full details for a bounded shortlist.
          final ordered = savedSong
              ? rankAutomaticMusicVideos(eligible,
                  recentlyPlayed: (id) =>
                      history!.recentlyPlayed(id) ||
                      evidence[id] == MusicPlayabilityPreference.played ||
                      evidence[id] ==
                          MusicPlayabilityPreference.verifiedOpening)
              : eligible;
          final counts = <MusicRecoveryMatch, int>{};
          for (final row in recording.rankAudioSearchRows(ordered,
              includeRecoveryVersions: publicCopies && !exactOnly,
              preferredPlayback: (row) => evidence[row.videoId]!.index)) {
            if (seen.contains(row.videoId)) continue;
            final estimate = match(row, fullMetadata: false);
            if (savedSong &&
                !includeVersions &&
                (estimate == MusicRecoveryMatch.artistVersion ||
                    estimate == MusicRecoveryMatch.creditedCover)) {
              deferredVersions?.add(row);
              continue;
            }
            if (coversOnly && estimate != MusicRecoveryMatch.creditedCover) {
              continue;
            }
            seen.add(row.videoId);
            // Reserve room for versions and covers even when several copies of
            // the requested release turn out to have no usable audio.
            final group = switch (estimate) {
              MusicRecoveryMatch.creditedCover ||
              MusicRecoveryMatch.artistVersion =>
                estimate,
              _ => MusicRecoveryMatch.exact,
            };
            final count = counts[group] ?? 0;
            if (count >= 3) continue;
            counts[group] = count + 1;
            ranked.add((id: row.videoId, estimate: estimate));
          }
        }

        Future<void> search(String query, bool Function() current,
            {bool coversOnly = false}) async {
          Future<void> check() => checkWith(current);
          await check();
          final results = await withCooldown(() => MusicPlaybackTrace.withRole(
              MusicRequestRole.alternate,
              () => api.searchMusic(query, SearchType.video, server, check)));
          await check();
          final page = results.videos.take(12).toList();
          rankPage(page, coversOnly: coversOnly);
        }

        await search('${recording.artist} ${recording.title}', isCurrent);
        var maySearchCovers = includeVersions;
        final choices = <Video>[];
        final prepared = <({Video video, MusicRecoveryMatch match})>[];
        var blocked = false;
        var index = 0;
        bool sameRecording(MusicRecoveryMatch match) =>
            match == MusicRecoveryMatch.preferred ||
            savedSong && !includeVersions && match == MusicRecoveryMatch.exact;
        Future<MusicAlternateUploadResult> inspect(bool Function() current,
            {bool? allowOtherPerformances}) async {
          Future<void> check() => checkWith(current);
          // A successful open discards this cursor. Only an upload-specific
          // failure may unlock the saved page's other performances.
          MusicAlternateUploadCursor remaining() =>
              MusicAlternateUploadCursor.onFailure((active, allowOthers) {
                Future<MusicAlternateUploadResult> resume() => guarded(active,
                    () => inspect(active, allowOtherPerformances: allowOthers));
                return budget == null ? resume() : budget.run(resume);
              });
          await check();
          if (allowOtherPerformances == false) {
            prepared.removeWhere((item) => !sameRecording(item.match));
          }
          while (index < ranked.length) {
            if (prepared.isNotEmpty &&
                prepared.first.match.index >= ranked[index].estimate.index) {
              break;
            }
            final candidate = ranked[index++];
            if (allowOtherPerformances == false &&
                (candidate.estimate == MusicRecoveryMatch.artistVersion ||
                    candidate.estimate == MusicRecoveryMatch.creditedCover)) {
              continue;
            }
            final id = candidate.id;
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
            if (detail.videoId != id ||
                !musicVideoAllowed(detail) ||
                (!manualSearch && isGenreRecordingCollection(detail)) ||
                (savedSong && (detail.lengthSeconds ?? 0) <= 0) ||
                (publicCopies &&
                    !detail.hasPublicWatchOrigin(fromPublicListing: true))) {
              continue;
            }
            final verified = match(detail, fullMetadata: true);
            if (verified == MusicRecoveryMatch.rejected ||
                ((savedSong && !includeVersions ||
                        allowOtherPerformances == false ||
                        exactOnly) &&
                    !sameRecording(verified)) ||
                (!maySearchCovers &&
                    includeVersions &&
                    verified != MusicRecoveryMatch.creditedCover)) {
              continue;
            }
            final playable = prepareAlternateMusicRenditions(detail, server,
                onBlocked: () => blocked = true);
            if (playable == null) continue;
            final upload = playable.copyWith(
              isListed: publicCopies ? true : detail.isListed,
              playbackConnection: route,
              backendPlayback: original.backendPlayback,
              playbackSourceId: MusicUploadCandidate(index),
            );
            if (preference(upload) == MusicPlayabilityPreference.rejected) {
              continue;
            }
            if (verified == MusicRecoveryMatch.uncertain) {
              choices.add(upload);
            } else {
              final better = prepared
                  .indexWhere((item) => item.match.index < verified.index);
              prepared.insert(better < 0 ? prepared.length : better,
                  (video: upload, match: verified));
            }
          }
          await check();
          if (prepared.isNotEmpty) {
            if (deferredVersions?.isEmpty == true) deferredVersions = null;
            final best = prepared.removeAt(0);
            return MusicAlternateUploadResult(
              MusicAlternateUploadStatus.ready,
              automatic: best.video,
              sameRecording: sameRecording(best.match),
              remainingCandidates: index == ranked.length &&
                      prepared.isEmpty &&
                      choices.isEmpty &&
                      deferredVersions == null &&
                      (!maySearchCovers || blocked)
                  ? null
                  : remaining(),
            );
          }
          if (allowOtherPerformances != false && maySearchCovers && !blocked) {
            // On a selected public song, try one targeted query only after
            // the original page has yielded no further playable rendition.
            maySearchCovers = false;
            await search(
                '${recording.artist} ${recording.workTitle} cover', current,
                coversOnly: true);
            return inspect(current);
          }
          if (choices.isNotEmpty) {
            return MusicAlternateUploadResult(
              MusicAlternateUploadStatus.choose,
              choices: List.unmodifiable(choices),
            );
          }
          if (blocked) {
            return const MusicAlternateUploadResult(
                MusicAlternateUploadStatus.blockedOrigin);
          }
          // Only the player can authorize performance recovery, after the
          // requested upload actually fails. Keep the same page and seen IDs.
          final page = deferredVersions;
          if (page == null || allowOtherPerformances == false) return exhausted;
          if (allowOtherPerformances == null) {
            return MusicAlternateUploadResult(
                MusicAlternateUploadStatus.exhausted,
                remainingCandidates: remaining());
          }
          deferredVersions = null;
          includeVersions = maySearchCovers = true;
          rankPage(page);
          return inspect(current, allowOtherPerformances: true);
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
