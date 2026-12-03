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

    try {
      final connection =
          original.backendPlayback ?? original.playbackConnection;
      final source = original.watchSource;
      final account = source?.resolve(db);
      if (source != null && account == null) return cancelled;
      final result = await _inSession((api, selected, checkSession) async {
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
        Future<void> check() async {
          await InvidiousMusicCatalogService._checkDiscovery(
            checkSession,
            isCurrent,
          );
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

        await check();
        try {
          // Rank at most one search page. Inspect details sequentially so a
          // refusal or cooldown can stop the very next candidate lookup.
          final results = await api.searchMusic(
            '${recording.artist} ${recording.title}',
            SearchType.video,
            server,
            check,
          );
          await check();
          final preferred = <String>{};
          final possible = <String>{};
          for (final row in results.videos.take(12)) {
            if (row.videoId == original.videoId ||
                !InvidiousMusicCatalogService._videoId.hasMatch(row.videoId) ||
                !musicVideoAllowed(row)) {
              continue;
            }
            switch (recording.matchAudio(row, fullMetadata: false)) {
              case AudioUploadMatch.preferred:
                preferred.add(row.videoId);
              case AudioUploadMatch.possible:
                possible.add(row.videoId);
              case AudioUploadMatch.rejected:
                break;
            }
          }
          final choices = <Video>[];
          var blocked = false;
          for (final id in {...preferred, ...possible}.take(3)) {
            await check();
            final Video detail;
            try {
              detail = await api.getCatalogSongVideo(id, server, null, check);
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
            final audio = <AdaptiveFormat>[];
            for (final format
                in detail.adaptiveFormats ?? const <AdaptiveFormat>[]) {
              if (!format.type.toLowerCase().startsWith('audio/')) continue;
              final url = alternateMusicAudioUrl(format.url, server);
              if (url == null) {
                blocked = true;
              } else {
                audio.add(
                  AdaptiveFormat.fromJson({...format.toJson(), 'url': url}),
                );
              }
            }
            if (audio.isEmpty) continue;
            final upload = detail.copyWith(
              adaptiveFormats: audio,
              formatStreams: null,
              hlsUrl: null,
              dashUrl: null,
              playbackConnection: route,
              backendPlayback: original.backendPlayback,
              playbackSourceId: Object(),
            );
            if (match == AudioUploadMatch.preferred) {
              return MusicAlternateUploadResult(
                MusicAlternateUploadStatus.ready,
                automatic: upload,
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
      },
          expectedServer: expectedServer,
          playbackSource: connection,
          sourceBound: !original.canRoutePublicly,
          originatingAccount: account);
      if (!isCurrent()) return cancelled;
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
      if (!isCurrent()) return cancelled;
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
}
