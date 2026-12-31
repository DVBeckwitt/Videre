import 'package:flutter/foundation.dart';
import 'package:uuid/uuid.dart';
import 'package:freezed_annotation/freezed_annotation.dart'
    show DeepCollectionEquality;
import 'package:just_audio/just_audio.dart';

import '../downloads/models/downloaded_video.dart';
import '../downloads/services/download_playback_source.dart';
import '../downloads/services/download_storage.dart';
import '../downloads/services/explicit_music_download.dart';
import '../globals.dart';
import '../music/models/device_playlist_track.dart';
import '../music/models/music_alternate_upload.dart';
import '../music/services/browse_music_opening.dart';
import '../music/services/cached_music.dart';
import '../music/services/music_chart_playback.dart';
import '../music/services/local_music_library.dart';
import '../music/services/music_local_source.dart';
import '../music/services/music_recommendation_playability.dart';
import '../music/services/music_saved_source.dart';
import '../music/models/replay_gain.dart';
import '../music/models/local_music_track.dart';
import '../network/media_companion.dart';
import '../network/nerdvpn_access.dart';
import '../network/tor_browser.dart';
import '../network/network_proxy.dart';
import '../videos/models/adaptive_format.dart';
import '../videos/models/ided_video.dart';
import '../videos/models/video.dart';
import 'media_source.dart';
import 'models/audio_stream_sources.dart';
import 'models/backend_playback.dart';
import 'models/local_music_playback.dart';
import 'models/music_audio_quality.dart';
import 'models/playback_cache_identity.dart';
import 'models/playback_queue.dart';
import 'models/playback_recovery.dart';
import 'models/watch_audio_track.dart';
import 'watch_dash_manifest.dart';

typedef LocalMusicSourceTag = ({String occurrenceId, ReplayGain? replayGain});

// A new metadata response receives a fresh playbackSourceId. Only that
// admitted response and its copies may share an unidentified rendition
// between the prefetch reader, standby, and foreground player.
final _musicCacheSessions = Expando<String>();

String _musicCacheSession(Video video) {
  final source = video.playbackSourceId;
  final key = source == null ||
          source is String ||
          source is num ||
          source is bool ||
          source is Record
      ? video
      : source;
  return _musicCacheSessions[key] ??= const Uuid().v4();
}

String? editedDownloadSourcePin(AudioSource? source) => switch (source) {
      ProgressiveAudioSource(tag: (:final String editedPin)) => editedPin,
      _ => null,
    };

/// The same ordered, admitted renditions are used for playback and preloading.
typedef AudioPlaybackSources = ({
  List<AudioSource> sources,
  BackendPlayback? playbackRoute,
  BackendPlayback? menuRoute,
  Set<MusicAudioQuality> qualities,
  Map<AudioSource, MusicAudioQuality> sourceQualities,
  Set<AudioSource> audioOnlySources,
  MusicStreamingQuality streamingQuality,
  List<WatchAudioTrack> watchTracks,
  Map<AudioSource, String> watchTrackIds,
  Map<AudioSource, Future<AudioSource> Function()> watchManifestPreparations,
});

String? explicitAudioDownloadFingerprint(IdedVideo? entry) => switch (entry) {
      Video(:final explicitMusicDownload) ||
      DownloadedVideo(:final explicitMusicDownload) =>
        explicitMusicDownload,
      _ => null,
    };

bool audioPlaybackRouteIsCurrent(BackendPlayback route) => route.isAdmitted(db);

bool isAutomaticMusicFile(Video? video) =>
    video?.playbackSourceId is MatchedMusicFile ||
    video?.playbackSourceId is SavedMusicFile;

AudioSource _localMusicSource(IdedVideo entry, LocalMusicTrack track) {
  // A provider's document name is opaque. Even a misleading suffix
  // must never select a playlist decoder that opens nested URLs.
  final tag =
      (occurrenceId: playbackQueueId(entry), replayGain: track.replayGain);
  final source = ProgressiveAudioSource(Uri.parse(track.uri), tag: tag);
  final start = track.cueStartUs;
  final end = track.cueEndUs;
  return start == null
      ? source
      : ClippingAudioSource(
          child: source,
          start: Duration(microseconds: start),
          end: end == null ? null : Duration(microseconds: end),
          tag: tag);
}

bool samePreparedAudioSource(
        AudioPlaybackSources? prepared, AudioPlaybackSources active,
        {int index = 0}) =>
    _sameAudioSource(prepared?.sources.elementAtOrNull(index),
        active.sources.elementAtOrNull(index));

bool _usesNetworkOnlyPlaybackCache(UriAudioSource source) {
  final cache = switch (source) {
    ProgressiveAudioSource(:final playbackCache) => playbackCache,
    DashAudioSource(:final playbackCache) => playbackCache,
    HlsAudioSource(:final playbackCache) => playbackCache,
    _ => null,
  };
  return cache?['networkOnly'] == true;
}

bool _sameAudioSource(AudioSource? first, AudioSource? next) {
  if (first is ClippingAudioSource && next is ClippingAudioSource) {
    return first.start == next.start &&
        first.end == next.end &&
        _sameAudioSource(first.child, next.child);
  }
  if (first is! UriAudioSource ||
      next is! UriAudioSource ||
      first.runtimeType != next.runtimeType ||
      first.sourceUrl != next.sourceUrl ||
      _usesNetworkOnlyPlaybackCache(first) !=
          _usesNetworkOnlyPlaybackCache(next) ||
      !mapEquals(first.headers, next.headers) ||
      !const DeepCollectionEquality()
          .equals(first.mediaCompanions, next.mediaCompanions)) {
    return false;
  }
  if (first is DashAudioSource && next is DashAudioSource) {
    return first.inlineDashManifest == next.inlineDashManifest &&
        first.preferredAudioLanguage == next.preferredAudioLanguage &&
        first.preferredAudioLabel == next.preferredAudioLabel &&
        first.preferredAudioAdaptationSetId ==
            next.preferredAudioAdaptationSetId;
  }
  if (first is HlsAudioSource && next is HlsAudioSource) {
    return first.preferredAudioLanguage == next.preferredAudioLanguage &&
        first.preferredAudioLabel == next.preferredAudioLabel;
  }
  if (first is ProgressiveAudioSource && next is ProgressiveAudioSource) {
    if (editedDownloadSourcePin(first) != editedDownloadSourcePin(next)) {
      return false;
    }
    final firstCached = first.playbackCache?['cachedMusic'] as Map?;
    final nextCached = next.playbackCache?['cachedMusic'] as Map?;
    if (firstCached != null || nextCached != null) {
      return mapEquals(firstCached, nextCached);
    }
    final firstDownload = first.playbackCache?['download'] as Map?;
    final nextDownload = next.playbackCache?['download'] as Map?;
    return mapEquals(firstDownload, nextDownload);
  }
  return true;
}

Future<AudioPlaybackSources?> resolveAudioPlaybackSources({
  required Video? video,
  required DownloadedVideo? offlineVideo,
  required String sessionId,
  required bool Function() isCurrent,
  LocalMusicTrack? Function(String)? openedAudioTrack,
  MusicAudioQuality? qualityPreference,
  MusicStreamingQuality? streamingQualityOverride,
  BackendPlayback? qualityRoute,
  WatchAudioPreference? watchAudio,
  bool explicitWatchSelection = false,
  WatchManifestSource? watchManifest,
  bool preferWatchDash = true,
  String? preferredWatchLabel,
  bool skipDownload = false,
  bool selectedOriginOnly = false,
  String? preparedOpening,
  BrowseMusicDecoderOffer? pausedBrowseOffer,
  bool prepareCompanionOpening = false,
  bool adoptCompanionOpening = false,
  bool verifyPinnedCompletion = true,
  void Function()? onBlockedMediaOrigin,
}) async {
  final sources = <AudioSource>[];
  final qualities = <MusicAudioQuality>{};
  final sourceQualities = <AudioSource, MusicAudioQuality>{};
  final audioOnlySources = <AudioSource>{};
  final watchTrackIds = <AudioSource, String>{};
  final watchManifestPreparations =
      <AudioSource, Future<AudioSource> Function()>{};
  List<WatchAudioTrack> watchTracks = const [];
  BackendPlayback? playbackRoute;
  BackendPlayback? menuRoute;
  var streamingQuality = MusicStreamingQuality.auto;
  final entry = offlineVideo ?? video;
  final fingerprint = explicitAudioDownloadFingerprint(entry);
  final reused = switch (video?.playbackSourceId) {
    final ReusedMusicAudio audio => audio,
    _ => null,
  };
  if (reused?.selection ?? CachedMusicPlayback.of(video) case final cached?) {
    final database = db;
    final entry = video!;
    final binding = cached.account ?? entry.watchSource;
    final server = binding == null
        ? await database.getCurrentlySelectedServer()
        : binding.resolve(database);
    if (!isCurrent() || !identical(database, db)) return null;
    if (reused != null) {
      final route = entry.playbackConnection;
      streamingQuality =
          streamingQualityOverride ?? MusicStreamingQuality.forDatabase(db);
      if (server == null ||
          !entry.canRoutePublicly ||
          route == null ||
          !route.isAdmitted(database) ||
          !route.matches(server) ||
          qualityPreference != null ||
          reused.preference !=
              cachedMusicPreference(server, streamingQuality)) {
        throw StateError('Cached playback preference changed');
      }
      playbackRoute = route;
    }
    final identity = server == null
        ? null
        : cached.source(server, entry.videoId, preference: reused?.preference);
    if (identity == null) throw StateError('Cached song is unavailable');
    sources.add(ProgressiveAudioSource(cached.uri, playbackCache: identity));
  } else if (entry != null &&
      (fingerprint != null || offlineVideo?.sponsorSegmentsRemoved == true)) {
    if (!isCurrent()) return null;
    final database = db;
    if (offlineVideo != null && offlineVideo.profileId != database.profileId) {
      throw StateError('Saved Music download belongs to another profile');
    }
    final id = entry.videoId;
    final selected = fingerprint ?? musicDownloadFingerprint(offlineVideo!);
    final lookup =
        fingerprint == null ? readyAudioDownload : readyMusicDownload;
    final saved = lookup(database, id, fingerprint: selected);
    if (saved == null) {
      throw UnavailableLocalMusicSource('Saved Music download unavailable');
    }
    final proof = pinnedMusicDownloadFileProof(selected);
    String? editedPin;
    if (proof != null || saved.sponsorSegmentsRemoved) {
      final available = await DownloadStorage().audioFileProof(saved,
          verifyCompletion: verifyPinnedCompletion || proof == null);
      if (!isCurrent() || !identical(database, db)) return null;
      if (available == null) {
        throw StateError('Saved Music file is unavailable or was replaced');
      }
      if (proof != null && available != proof) {
        throw UnavailableLocalMusicSource(
            'Saved Music file is unavailable or was replaced');
      }
      if (saved.sponsorSegmentsRemoved) {
        editedPin = musicDownloadFileFingerprint(saved, available);
      }
    }
    final path = await saved.effectivePath;
    if (!isCurrent() || !identical(database, db)) return null;
    if (lookup(database, id, fingerprint: selected) == null) {
      throw UnavailableLocalMusicSource('Saved Music download changed');
    }
    final uri = saved.storageUri == null ? Uri.file(path) : Uri.tryParse(path);
    if (uri == null ||
        !(uri.scheme == 'content' && uri.host.isNotEmpty ||
            uri.scheme == 'file' && uri.host.isEmpty && uri.hasAbsolutePath)) {
      throw UnavailableLocalMusicSource(
          'Saved Music download has no local file');
    }
    // A document's name can resemble a streaming manifest. Always open the
    // selected file as a single progressive audio source.
    sources.add(ProgressiveAudioSource(uri,
        tag: editedPin == null ? null : (editedPin: editedPin)));
  } else if (offlineVideo == null &&
      video != null &&
      isAutomaticMusicFile(video)) {
    if (!isCurrent()) return null;
    if (!skipDownload &&
        watchAudio == null &&
        qualityPreference == null &&
        !musicPrefersServer(db, video)) {
      final database = db;
      if (video.playbackSourceId is MatchedMusicFile) {
        final track = await resolveMatchedMusicFile(video, database);
        if (track != null) sources.add(_localMusicSource(video, track));
      } else {
        final uri = await resolveSavedMusicFile(video, database,
            verifyCompletion: verifyPinnedCompletion);
        if (uri != null) sources.add(ProgressiveAudioSource(uri));
      }
      if (!isCurrent() || !identical(db, database)) return null;
      playbackRoute = video.playbackConnection;
    }
  } else if (isLocalMusicPlaybackId(entry?.videoId)) {
    if (!isCurrent()) return null;
    final id = entry!.videoId;
    final track = isOpenedAudioPlaybackId(id)
        ? openedAudioTrack?.call(id)
        : localMusicTrackForPlayback(id);
    if (track == null ||
        (offlineVideo != null && offlineVideo.profileId != db.profileId) ||
        (offlineVideo == null &&
            devicePlaylistFileProof(entry.videoId) == null) ||
        (usesLinuxMusicFolders &&
            !await LocalMusicLibrary.instance.fileIsCurrent(track))) {
      throw StateError('Local music file is unavailable');
    }
    if (!isCurrent()) return null;
    sources.add(_localMusicSource(entry, track));
  } else if (offlineVideo != null) {
    // The local library can rename a managed document while this queue still
    // holds the previous provider URI. Resolve the current owned download on
    // the next decoder open, leaving the mounted audio descriptor alone.
    final managed = offlineVideo.profileId == db.profileId
        ? db.getDownloadByVideoId(offlineVideo.videoId)
        : null;
    if (managed != null &&
        managed.sponsorEditSignature != offlineVideo.sponsorEditSignature) {
      throw UnavailableLocalMusicSource(
          'Saved audio was replaced with a different edit');
    }
    final path = offlineVideo.storageUri != null &&
            managed != null &&
            managed.downloadComplete &&
            managed.storageUri != null &&
            managed.profileId == offlineVideo.profileId &&
            managed.audioOnly == offlineVideo.audioOnly &&
            managed.folderUri == offlineVideo.folderUri
        ? managed.storageUri!
        : await offlineVideo.effectivePath;
    if (!isCurrent()) return null;
    final uri = Uri.tryParse(path);
    // A saved file or document is a single source. Its name must not select
    // a manifest decoder that could follow nested URLs.
    sources.add(ProgressiveAudioSource(uri != null &&
            (uri.scheme == 'content' ||
                (usesLinuxMusicFolders &&
                    uri.scheme == 'file' &&
                    uri.host.isEmpty &&
                    uri.hasAbsolutePath))
        ? uri
        : Uri.file(path)));
  } else {
    final alternate = video?.playbackSourceId;
    final isAlternate = alternate is MusicAlternateUpload;
    final playback = video?.backendPlayback ?? video?.playbackConnection;
    final selectedServer = playback?.activityRoute != null
        ? playback!.preferredServer
        : await db.getCurrentlySelectedServer();
    if (!isCurrent()) return null;
    if (qualityRoute != null &&
        !qualityRoute.matchesPlaybackConnection(db, selectedServer)) {
      return null;
    }
    if (isAlternate &&
        (kIsWeb ||
            defaultTargetPlatform != TargetPlatform.android ||
            NetworkProxy.instance.isChanging ||
            playback == null ||
            playback.isInstanceFallback)) {
      throw StateError('The selected-instance audio transport is unavailable');
    }
    if (playback != null &&
        !playback.matchesPlaybackConnection(db, selectedServer)) {
      throw StateError('Playback context changed');
    }
    final server = playback?.server ?? selectedServer;
    final instanceFallback = playback?.isInstanceFallback == true;
    final crossProfile =
        instanceFallback && server.profileId != selectedServer.profileId;
    final mediaServer = instanceFallback || playback?.activityRoute != null
        ? server
        : selectedServer;
    if (selectedOriginOnly && instanceFallback) return null;
    playbackRoute = playback ?? BackendPlayback(selectedServer);
    final companions = !isAlternate &&
            !selectedOriginOnly &&
            !kIsWeb &&
            defaultTargetPlatform == TargetPlatform.android
        ? mediaCompanionContext(mediaServer)
        : null;
    if (video == null) return null;
    final refreshCompanionMedia = playback?.requiresFreshMedia == true;
    final music = watchAudio == null && video.musicMetadata != null;
    if (music) {
      menuRoute = playbackRoute;
      streamingQuality =
          streamingQualityOverride ?? MusicStreamingQuality.forDatabase(db);
    }
    final local = isAlternate ||
            instanceFallback ||
            playback?.activityRoute?.isPlaybackChoice == true ||
            skipDownload ||
            (music && musicPrefersServer(db, video)) ||
            (refreshCompanionMedia && !video.downloadPlaybackOnly) ||
            qualityPreference != null
        ? null
        : await resolveDownloadPlaybackSource(
            database: db,
            video: video,
            server: server,
            audioOnly: true,
            music: music,
            sessionId: sessionId,
            requireSelectedAccount: playback?.activityRoute == null,
            isCurrent: isCurrent);
    if (!isCurrent()) return null;
    var blockedMediaOrigin = false;
    String? admit(String candidate) {
      if (isAlternate) {
        final url = alternateMusicAudioUrl(candidate, selectedServer);
        if (url == null) blockedMediaOrigin = true;
        return url;
      }
      if (selectedOriginOnly) {
        final url = resolveMediaReference(candidate, mediaServer);
        return url == null
            ? null
            : validatedMediaUrl(
                proxyMediaUrl(url, mediaServer), selectedServer);
      }
      return proxiedPlaybackMediaUrl(candidate, mediaServer,
          onBlockedMediaOrigin: () => blockedMediaOrigin = true);
    }

    final media = alternate is MusicAlternateUpload ? alternate.upload : video;
    final identifyWatchTracks =
        watchAudio != null || (!music && video.liveNow != true);
    final (
      adaptive: audioByUrl,
      :combined,
      tracks: watchMetadata,
      :hasTrackLabels,
    ) = collectAudioStreamSources(media, admit,
        music: music, identifyWatchTracks: identifyWatchTracks);
    final qualityByUrl = <String, MusicAudioQuality>{};
    if (music) {
      for (final entry in audioByUrl.entries) {
        final quality = musicAudioQualityOf(entry.value);
        if (quality != null) {
          qualityByUrl[entry.key] = quality;
          qualities.add(quality);
        }
      }
    }
    // Audio playback should not depend on a combined video stream.
    // Keep combined formats as a fallback for missing usable audio.
    // Ordinary audio can open before the current Watch occurrence supplies a
    // preference. Its labeled renditions still need a language decision.
    final watchPlan =
        watchAudio != null || (identifyWatchTracks && hasTrackLabels)
            ? _watchSources(
                (
                    trackId: explicitWatchSelection
                        ? watchAudio?.trackId
                        : watchAudio?.trackId ?? watchManifest?.trackId,
                    progressiveUrl: watchAudio?.progressiveUrl,
                  ),
                audioByUrl.keys,
                combined,
                watchMetadata,
                explicitWatchSelection
                    ? preferredWatchLabel
                    : preferredWatchLabel ?? watchManifest?.label)
            : null;
    final useAdvice = music &&
        streamingQuality == MusicStreamingQuality.auto &&
        qualityPreference == null &&
        !isAlternate &&
        !instanceFallback &&
        playback?.manualSelection != true &&
        playback?.activityRoute?.isPlaybackChoice != true;
    final openingAdvice = useAdvice
        ? MusicRecommendationPlayability.openingAdviceForPlayback(
            db, video, mediaServer)
        : null;
    final candidates = watchPlan?.urls ??
        {
          // A prepared native source on the same route takes precedence
          // over newer automatic probe advice. Companion grants are handled
          // separately below so a handoff never changes redirect policy.
          if (useAdvice &&
              companions == null &&
              preparedOpening != null &&
              audioByUrl.containsKey(preparedOpening) &&
              validatedMediaUrl(preparedOpening, mediaServer) != null)
            preparedOpening,
          if (music)
            ...musicAudioOrder(audioByUrl,
                quality: streamingQuality,
                selected: qualityPreference,
                advice: openingAdvice)
          else
            ...audioByUrl.keys,
          ...combined,
        };
    if (watchAudio != null && watchPlan != null) watchTracks = watchPlan.tracks;
    if (local != null) {
      final remote = local.remoteUri;
      final useDownloadOnly = video.downloadPlaybackOnly &&
          watchAudio?.trackId == null &&
          watchAudio?.progressiveUrl == null;
      // Track-aware playback can reuse a file whose proven remote rendition
      // is part of the chosen track. Metadata-free download openings still work.
      if (useDownloadOnly ||
          (watchPlan == null && !hasTrackLabels) ||
          candidates.contains(remote)) {
        final source = ProgressiveAudioSource(Uri.parse(local.uri),
            playbackCache: local.playbackCache);
        sources.add(source);
        if (watchPlan?.trackIds[remote] case final id?) {
          watchTrackIds[source] = id;
        }
      }
    }
    // Adaptive details can describe dozens of audio and video renditions.
    // Verify that table once for siblings from the same metadata session.
    final cacheBatch = PlaybackCacheBatch();
    final hasChartBackup = music &&
        !isAlternate &&
        !instanceFallback &&
        video.queueEntryId != null &&
        MusicChartPreparation.hasPlaybackBackup(db, video);
    bool addRemote(String url, Map<String, Object?>? companionGrant,
        {bool adoptLease = false, bool verifyPausedDecoder = false}) {
      final cache = crossProfile
          ? null
          : playbackCacheIdentity(
              batch: cacheBatch,
              video: media,
              server: server,
              sourceUrl: url,
              sessionId: music && audioByUrl[url] != null
                  ? _musicCacheSession(video)
                  : sessionId,
              mediaCompanions: companionGrant != null,
              companionPolicy: refreshCompanionMedia
                  ? PlaybackCacheCompanionPolicy.refresh
                  : PlaybackCacheCompanionPolicy.scoped,
              alternateMusicUpload: isAlternate,
              openingFor: isAlternate ? video : null,
              progressiveMusicAudio:
                  music && !instanceFallback ? audioByUrl[url] : null,
              preferredMusicAudio: music &&
                      !isAlternate &&
                      !instanceFallback &&
                      qualityPreference == null &&
                      url == candidates.firstOrNull &&
                      playback?.manualSelection != true &&
                      playback?.activityRoute?.isPlaybackChoice != true
                  ? cachedMusicPreference(server, streamingQuality)
                  : null,
            );
      final headers = mediaHeaders(server, url);
      final source = AudioSource.network(url,
          headers: headers,
          mediaCompanions: companionGrant,
          playbackCache: cache,
          progressiveOnly: isAlternate);
      // A progressive decoder never requests child manifests or segments.
      // Preserve the selected key after all conflicting aliases were checked,
      // without sending the video's entire ladder over the platform channel.
      if (source is ProgressiveAudioSource && cache != null) {
        final resources = cache['resources'] as List<Map<String, Object?>>;
        if (resources.length > 1) cache['resources'] = [resources.first];
        if (hasChartBackup) cache['hasChartBackup'] = true;
      }
      if (prepareCompanionOpening || adoptLease || verifyPausedDecoder) {
        final audio = audioByUrl[url];
        final byteLength = int.tryParse(audio?.clen ?? '');
        if (music &&
            !isAlternate &&
            companionGrant != null &&
            source is ProgressiveAudioSource &&
            hasAnonymousCompanionHeaders(source) &&
            !server.gatewayEnabled &&
            !isNerdVpnUrl(server.url) &&
            server.authToken == null &&
            server.sidCookie == null &&
            cache != null &&
            cache['networkOnly'] != true &&
            validatedMediaUrl(url, server) != null &&
            byteLength != null &&
            byteLength > 0) {
          cache['companionMusicOpening'] = {'byteLength': byteLength};
          if (adoptLease) {
            final lease =
                BrowseMusicOpening.instance.companionLeaseFor(video, source);
            if (lease == null) return false;
            cache['companionOpeningRequestId'] = lease;
          }
          if (verifyPausedDecoder &&
              pausedBrowseOffer?.matchesSource(source) != true) {
            return false;
          }
        } else if (adoptLease || verifyPausedDecoder) {
          return false;
        }
      }
      sources.add(source);
      if (audioByUrl.containsKey(url)) audioOnlySources.add(source);
      final quality = qualityByUrl[url];
      if (quality != null) sourceQualities[source] = quality;
      if (watchPlan?.trackIds[url] case final id?) watchTrackIds[source] = id;
      return true;
    }

    // A leased companion response only goes to the retained tap's decoder
    // with its current grant. A native miss still opens this same source.
    String? companionPrepared;
    if (adoptCompanionOpening &&
        music &&
        !instanceFallback &&
        companions != null &&
        qualityPreference == null &&
        sources.isEmpty) {
      // The detached decoder has already claimed its native companion body.
      // Rebuild and compare its byte identity using current foreground metadata
      // and consent, without requiring the old browse request to remain alive.
      final offer = pausedBrowseOffer;
      if (offer != null &&
          offer.source.mediaCompanions != null &&
          offer.ownsEntry(video, streamingQuality) &&
          candidates.contains(offer.source.sourceUrl) &&
          addRemote(offer.source.sourceUrl, companions,
              verifyPausedDecoder: true)) {
        companionPrepared = offer.source.sourceUrl;
      } else {
        final offered =
            BrowseMusicOpening.instance.selectedCompanionSource(video);
        if (offered != null &&
            candidates.contains(offered) &&
            addRemote(offered, companions, adoptLease: true)) {
          companionPrepared = offered;
        }
      }
    }
    final companionAdopted = companionPrepared != null;

    // On promotion keep the prepared source's redirect restrictions and byte
    // cache key. A foreground open still has the account's normal fallbacks.
    final prepared = preparedOpening;
    if (!companionAdopted &&
        music &&
        !instanceFallback &&
        companions != null &&
        prepared != null &&
        candidates.contains(prepared) &&
        (qualityPreference == null ||
            qualityByUrl[prepared] == qualityPreference) &&
        validatedMediaUrl(prepared, selectedServer) != null) {
      addRemote(prepared, null);
    }
    const sourceLimit = 10;
    // Watch's adaptive sources use the same admitted manifests as Video. A
    // native audio decoder selects only the soundtrack, so the video tracks in
    // the manifest never need to be opened.
    final manifests = <AudioSource>[];
    if ((watchAudio != null ||
            watchManifest != null ||
            video.liveNow == true && !music) &&
        !video.downloadPlaybackOnly &&
        !isAlternate &&
        !kIsWeb &&
        defaultTargetPlatform == TargetPlatform.android) {
      String? admitManifest(String? candidate) {
        if (candidate == null) return null;
        if (selectedOriginOnly) {
          final target = resolveMediaReference(candidate, server);
          return target == null
              ? null
              : validatedMediaUrl(
                  proxyMediaUrl(target, server, adaptive: true), server);
        }
        return proxiedPlaybackMediaUrl(candidate, server,
            adaptive: true,
            onBlockedMediaOrigin: () => blockedMediaOrigin = true);
      }

      final dash = admitManifest(video.dashUrl);
      final hls = admitManifest(video.hlsUrl);
      final requestedId = watchAudio?.trackId;
      final selectedId = watchPlan?.trackIds[candidates.firstOrNull];
      final knownId = selectedId ??
          requestedId ??
          (explicitWatchSelection ? null : watchManifest?.trackId);
      final label = watchPlan?.tracks
          .where((track) => track.id == knownId)
          .firstOrNull
          ?.label;
      final activeMatchesChoice = !explicitWatchSelection &&
          (requestedId == null ||
              requestedId == watchManifest?.trackId ||
              selectedId != null && selectedId == watchManifest?.trackId);
      final explicitChoice = requestedId != null &&
          ((watchPlan?.tracks.isEmpty ?? true) ||
              selectedId != null &&
                  preferredWatchAudioTrack(requestedId, watchPlan!.tracks,
                          preferredLabel: preferredWatchLabel) ==
                      selectedId);
      final language = activeMatchesChoice && watchManifest?.language != null
          ? watchManifest!.language
          : explicitChoice
              ? watchAudioLanguage(knownId)
              : null;
      final preferredLabel = activeMatchesChoice && watchManifest?.label != null
          ? watchManifest!.label
          : explicitChoice
              ? label ?? preferredWatchLabel
              : null;
      final adaptiveTrackIds = watchAdaptiveAudioIds(video);
      final canGenerate = adaptiveTrackIds.length <= 1 &&
          (knownId == null || adaptiveTrackIds.contains(knownId)) &&
          video.liveNow != true;
      final manifestCompanions =
          companions == null ? null : mediaCompanionContext(server);
      final seenManifests = <({String url, String? body, bool defaultTrack})>{};

      Future<WatchManifestAudio?> selectManifestAudio(String? body) async {
        if (body == null || watchAudio == null) return null;
        final options = await watchManifestAudioOptions(body);
        if (!isCurrent() || options.isEmpty) return null;
        final choices = options.map((option) => option.choice).toList();
        final chosenId = preferredWatchAudioTrack(requestedId, choices,
            preferredLabel: preferredWatchLabel ?? watchManifest?.label);
        if (explicitWatchSelection && requestedId != null && chosenId == null) {
          throw PlayerException(-1, 'Unavailable Watch audio rendition', null,
              renditionUnplayable: true);
        }
        return options
                .where((option) => option.choice.id == chosenId)
                .singleOrNull ??
            defaultWatchManifestAudio(options);
      }

      Future<void> addManifest(String url,
          {required bool dash,
          String? inline,
          bool generated = false,
          bool resolved = false,
          bool defaultTrack = false}) async {
        if (!seenManifests
            .add((url: url, body: inline, defaultTrack: defaultTrack))) {
          return;
        }

        AudioSource build(String target, String? manifest, bool generated,
            WatchManifestAudio? selected) {
          final cache = crossProfile
              ? null
              : playbackCacheIdentity(
                  video: video,
                  server: server,
                  sourceUrl: target,
                  batch: cacheBatch,
                  sessionId: sessionId,
                  mediaCompanions: manifestCompanions != null,
                  companionPolicy: refreshCompanionMedia
                      ? PlaybackCacheCompanionPolicy.refresh
                      : PlaybackCacheCompanionPolicy.scoped);
          final headers = mediaHeaders(server, target);
          final preferredLanguage = generated || defaultTrack
              ? null
              : selected?.track.language ?? language;
          final trackLabel = generated || defaultTrack
              ? null
              : selected?.track.label ?? preferredLabel;
          return dash
              ? DashAudioSource.network(target,
                  headers: headers,
                  mediaCompanions: manifestCompanions,
                  playbackCache: cache,
                  inlineDashManifest: manifest,
                  preferredAudioAdaptationSetId:
                      defaultTrack ? null : selected?.track.adaptationSetId,
                  preferredAudioLanguage: preferredLanguage,
                  preferredAudioLabel: trackLabel)
              : HlsAudioSource.network(target,
                  headers: headers,
                  mediaCompanions: manifestCompanions,
                  playbackCache: cache,
                  preferredAudioLanguage: preferredLanguage,
                  preferredAudioLabel: trackLabel);
        }

        WatchManifestAudio? selected;
        if (dash && !generated && !defaultTrack && inline != null) {
          try {
            selected = await selectManifestAudio(inline);
          } on PlayerException {
            return;
          }
        }
        final source = build(url, inline, generated, selected);
        manifests.add(source);
        final candidateId = selected?.choice.id ?? knownId;
        if (!defaultTrack && candidateId != null) {
          watchTrackIds[source] = candidateId;
        }
        if (!dash ||
            resolved ||
            inline != null ||
            allowsMediaCompanion(server, Uri.parse(url))) {
          return;
        }
        // Signing and origin admission are performed only if the opening loop
        // reaches this candidate. An earlier manifest or file can open without
        // starting another request (especially on a cold Tor route).
        watchManifestPreparations[source] = () async {
          final database = db;
          bool current() =>
              isCurrent() &&
              identical(db, database) &&
              playbackRoute!
                  .matchesPlaybackConnection(database, selectedServer);
          if (!current()) throw StateError('Watch source changed');
          String? downloaded;
          var missingCheck = false;
          var blockedRedirect = false;
          int? manifestHttpStatus;
          final target = await service.dashManifestResolver.resolve(
              url, video.videoId, server,
              hasNativeCompanionContext: manifestCompanions != null,
              onRecoverableHttpFailure: (failure) {
                if (isBackendRetryable(failure)) {
                  manifestHttpStatus = failure.statusCode;
                }
              },
              onMissingCheck: () => missingCheck = true,
              onMediaOriginBlocked: () => blockedRedirect = true,
              onManifest: video.liveNow == true
                  ? null
                  : (content) => downloaded = content,
              isCurrent: current);
          if (!current()) throw StateError('Watch source changed');
          if (target != null) {
            final choice =
                defaultTrack ? null : await selectManifestAudio(downloaded);
            if (choice != null) watchTrackIds[source] = choice.choice.id;
            return build(target, downloaded, false, choice);
          }
          if (manifestHttpStatus == null &&
              canGenerate &&
              (missingCheck || blockedRedirect)) {
            final indexes = buildWatchDashManifest(
                video, server, Uri.parse(url),
                allowCompanionTracks:
                    blockedRedirect && manifestCompanions != null);
            if (indexes != null) return build(url, indexes, true, null);
          }
          throw PlayerException(-1, 'Unavailable Watch DASH manifest', null,
              backendRetryable: manifestHttpStatus != null,
              manifestHttpStatus: manifestHttpStatus,
              mediaOriginBlocked: blockedRedirect,
              renditionUnplayable:
                  manifestHttpStatus == null && !blockedRedirect);
        };
      }

      final active = watchManifest;
      final activeUrl = active != null &&
              (!active.generated || activeMatchesChoice) &&
              (!selectedOriginOnly ||
                  validatedMediaUrl(active.url, server) != null) &&
              (resolveMediaReference(active.url, server) == active.url) &&
              validatedPlaybackMediaUrl(active.url, server) != null
          ? active.url
          : null;
      if (activeUrl != null) {
        await addManifest(activeUrl,
            dash: active!.dash,
            inline: active.inlineDashManifest,
            generated: active.generated,
            resolved: true);
      }

      final chocolateSource = chocolateMooWatchIndexes(video, server, dash,
          allowStandardAudio: knownId == null && playback?.server == server);
      final avoidPublishedDash =
          chocolateSource != null && video.canRoutePublicly;
      final dashFirst = preferWatchDash &&
          video.canRoutePublicly &&
          video.liveNow != true &&
          video.isUpcoming != true &&
          !server.gatewayEnabled &&
          !NerdVpnAccess.supports(server) &&
          !TorBrowser.isOnionAddress(Uri.parse(server.url)) &&
          !crossProfile;

      Future<void> addDash() async {
        if (dash == null) return;
        final uri = Uri.parse(dash);
        final ordinaryIndexes = dashFirst &&
            uri.path == '/api/manifest/dash/id/${video.videoId}' &&
            validatedMediaUrl(dash, server) != null &&
            playback != null &&
            playback.server == server &&
            !playback.isInstanceFallback &&
            !playback.requiresFreshMedia &&
            !isChocolateMooInstance(server) &&
            !isNadekoPlaybackOrigin(server) &&
            server.backendSelector == null &&
            knownId == null &&
            video.adaptiveFormats?.any((f) => f.audioTrack != null) == false &&
            video.formatStreams?.any((f) => f.audioTrack != null) != true;
        final chocolateIndexes = chocolateSource != null &&
            playback?.server == server &&
            (avoidPublishedDash ||
                selectedChocolateMooCompanion(server) != null);
        final onionIndexes = isNerdVpnOnionUrl(server.url);
        final indexes =
            canGenerate && (ordinaryIndexes || chocolateIndexes || onionIndexes)
                ? buildWatchDashManifest(chocolateSource ?? video, server, uri,
                    allowCompanionTracks:
                        chocolateIndexes && manifestCompanions != null,
                    instanceIndexesOnly: ordinaryIndexes,
                    onBlockedMediaOrigin: () => blockedMediaOrigin = true)
                : null;
        if (indexes != null) {
          await addManifest(dash, dash: true, inline: indexes, generated: true);
        }
        if (!avoidPublishedDash && !(onionIndexes && indexes != null)) {
          await addManifest(dash, dash: true);
        }
      }

      Future<void> addHls() async {
        if (hls != null) {
          await addManifest(hls, dash: false);
        }
      }

      if (dashFirst) await addDash();
      await addHls();
      if (!dashFirst) await addDash();
      // A saved track may have disappeared from this manifest-only response.
      // Allow its native default on automatic playback, without admitting it
      // as the explicitly requested rendition in the track-selection menu.
      if (!explicitWatchSelection &&
          candidates.isEmpty &&
          (language != null || preferredLabel != null)) {
        if (activeUrl != null && !active!.generated) {
          await addManifest(activeUrl,
              dash: active.dash,
              inline: active.inlineDashManifest,
              resolved: true,
              defaultTrack: true);
        }
        if (dash != null && !avoidPublishedDash) {
          await addManifest(dash, dash: true, defaultTrack: true);
        }
        if (hls != null) {
          await addManifest(hls, dash: false, defaultTrack: true);
        }
      }
      if (activeUrl != null ||
          watchAudio?.progressiveUrl == null &&
              (preferWatchDash || hls != null)) {
        sources.addAll(manifests);
        manifests.clear();
      }
    }
    final musicManifests = <AudioSource>[];
    if (music &&
        isChocolateMooInstance(server) &&
        streamingQuality == MusicStreamingQuality.auto &&
        qualityPreference == null &&
        !isAlternate &&
        !crossProfile &&
        !selectedOriginOnly &&
        !prepareCompanionOpening) {
      final plan = chocolateMooMusicManifestSources(video, server,
          onBlockedMediaOrigin: () => blockedMediaOrigin = true);
      final manifestCompanions =
          companions == null ? null : mediaCompanionContext(server);
      Map<String, Object?>? manifestCache(String url) => playbackCacheIdentity(
          video: video,
          server: server,
          sourceUrl: url,
          batch: cacheBatch,
          sessionId: sessionId,
          mediaCompanions: manifestCompanions != null,
          companionPolicy: refreshCompanionMedia
              ? PlaybackCacheCompanionPolicy.refresh
              : PlaybackCacheCompanionPolicy.scoped);
      // When the admission plan identified one Music track among labeled
      // variants, ask the HLS decoder to select that same track. A metadata
      // response with no track identity uses the manifest's media default.
      final selectedTracks = watchMetadata[candidates.firstOrNull]
          ?.whereType<AudioTrack>()
          .toList();
      final selectedIds = selectedTracks?.map(watchAudioTrackId).toSet();
      final selectedId = selectedIds?.singleOrNull;
      final alternateTracks = watchMetadata.values
          .expand((tracks) => tracks)
          .map(watchAudioTrackId)
          .toSet();
      final preserveTrack = selectedId != null && alternateTracks.length > 1;
      if (plan.hlsUrl case final url?) {
        musicManifests.add(HlsAudioSource.network(url,
            headers: mediaHeaders(server, url),
            mediaCompanions: manifestCompanions,
            playbackCache: manifestCache(url),
            preferredAudioLanguage:
                preserveTrack ? watchAudioLanguage(selectedId) : null,
            preferredAudioLabel:
                preserveTrack ? selectedTracks!.first.displayName : null));
      }
      if (plan.dashUrl case final url?) {
        musicManifests.add(DashAudioSource.network(url,
            headers: mediaHeaders(server, url),
            mediaCompanions: manifestCompanions,
            playbackCache: manifestCache(url),
            inlineDashManifest: plan.inlineDashManifest));
      }
    }
    final verifiedDirect = openingAdvice?.verified;
    final combinedFallback = music ? combined.firstOrNull : null;
    for (final url in candidates) {
      if (companionAdopted && url == companionPrepared) continue;
      // Keep one combined fallback even when the selected track advertises
      // enough audio-only renditions to fill the bounded retry list.
      final directLimit =
          sourceLimit - manifests.length - musicManifests.length;
      if (sources.length == directLimit - 1 &&
          combinedFallback != null &&
          !combined.contains(url)) {
        addRemote(combinedFallback, companions);
        break;
      }
      addRemote(url, companions);
      // Preserve the first good progressive opening and any verified direct
      // alternative. When that opening fails, try the admitted manifest before
      // waiting on a long ladder of unverified itags from the same companion.
      if (musicManifests.isNotEmpty &&
          (verifiedDirect == null ||
              qualityByUrl[url] == verifiedDirect ||
              !qualityByUrl.containsValue(verifiedDirect))) {
        sources.addAll(musicManifests);
        musicManifests.clear();
      }
      if (sources.length >=
          sourceLimit - manifests.length - musicManifests.length) {
        break;
      }
    }
    sources.addAll(musicManifests);
    sources.addAll(manifests);
    if (sources.isEmpty && blockedMediaOrigin) onBlockedMediaOrigin?.call();
  }
  return (
    sources: sources,
    playbackRoute: playbackRoute,
    menuRoute: menuRoute,
    qualities: qualities,
    sourceQualities: sourceQualities,
    audioOnlySources: audioOnlySources,
    streamingQuality: streamingQuality,
    watchTracks: watchTracks,
    watchTrackIds:
        watchAudio == null ? const <AudioSource, String>{} : watchTrackIds,
    watchManifestPreparations: watchManifestPreparations,
  );
}

({Set<String> urls, Map<String, String> trackIds, List<WatchAudioTrack> tracks})
    _watchSources(
        WatchAudioPreference preference,
        Iterable<String> adaptive,
        Set<String> progressive,
        Map<String, List<AudioTrack?>> metadata,
        String? preferredLabel) {
  final ids = <String, String>{};
  final defaults = <String>{};
  final labels = <String, String>{};
  for (final entry in metadata.entries) {
    final candidates = entry.value.map(watchAudioTrackId).toSet();
    // Signed URLs described by contradictory metadata cannot prove a track.
    if (candidates.length != 1 || candidates.single == null) continue;
    final id = candidates.single!;
    ids[entry.key] = id;
    for (final track in entry.value.whereType<AudioTrack>()) {
      if (track.audioIsDefault) defaults.add(id);
      final label = track.displayName.trim();
      if (label.isNotEmpty &&
          label != id &&
          (!labels.containsKey(id) || label.compareTo(labels[id]!) < 0)) {
        labels[id] = label;
      }
    }
  }
  final groups = ids.values.toSet();
  final tracks = [
    for (final id in groups) (id: id, label: labels[id] ?? id),
  ]..sort((a, b) {
      final labels = a.label.toLowerCase().compareTo(b.label.toLowerCase());
      return labels == 0 ? a.id.compareTo(b.id) : labels;
    });

  final prior = preference.progressiveUrl;
  final exact = progressive.contains(prior) ? prior : null;
  Set<String> forTrack(String id) => {
        ...adaptive.where((url) => ids[url] == id),
        ...progressive.where((url) => ids[url] == id),
      };

  final selected = preferredWatchAudioTrack(preference.trackId, tracks,
          preferredLabel: preferredLabel) ??
      (defaults.isNotEmpty
          ? defaults.singleOrNull
          : tracks
              .where((track) => watchAudioIsOriginal(track.label))
              .singleOrNull
              ?.id);
  if (selected != null) {
    return (urls: forTrack(selected), trackIds: ids, tracks: tracks);
  }
  final unknownAudio = adaptive.where((url) => !ids.containsKey(url));
  final sole = groups.singleOrNull;
  final unknownVideo = progressive.where((url) => !ids.containsKey(url));
  if (sole != null && unknownAudio.isNotEmpty) {
    // Some providers identify only the dubbed track. Prefer the untagged
    // original even if Video automatically mounted a tagged rendition.
    return (
      urls: {...unknownAudio, ...unknownVideo},
      trackIds: ids,
      tracks: tracks
    );
  }
  if (exact != null) {
    // A live muxed choice with unreported language is the only source proven
    // to contain the same audio. Do not mix later attempts with other dubs.
    final id = ids[exact];
    return (
      urls: id == null ? {exact} : forTrack(id),
      trackIds: ids,
      tracks: tracks
    );
  }
  if (groups.isEmpty) {
    return (urls: {...adaptive, ...progressive}, trackIds: ids, tracks: tracks);
  }
  if (sole != null) {
    return (urls: forTrack(sole), trackIds: ids, tracks: tracks);
  }
  // An unlabeled muxed stream is a better fallback for ambiguous alternates.
  // If every rendition is tagged, choose one stable ID and retry within it.
  final fallback = unknownVideo.isNotEmpty
      ? unknownVideo.toSet()
      : unknownAudio.isNotEmpty
          ? unknownAudio.toSet()
          : forTrack((groups.toList()..sort()).first);
  return (urls: fallback, trackIds: ids, tracks: tracks);
}
