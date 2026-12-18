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
import '../music/services/music_recommendation_playability.dart';
import '../music/models/replay_gain.dart';
import '../music/models/local_music_track.dart';
import '../network/media_companion.dart';
import '../network/nerdvpn_origin.dart';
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
import 'models/watch_audio_track.dart';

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
});

String? explicitAudioDownloadFingerprint(IdedVideo? entry) => switch (entry) {
      Video(:final explicitMusicDownload) ||
      DownloadedVideo(:final explicitMusicDownload) =>
        explicitMusicDownload,
      _ => null,
    };

bool audioPlaybackRouteIsCurrent(BackendPlayback route) => route.isAdmitted(db);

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
  } else if (isLocalMusicPlaybackId(entry?.videoId)) {
    if (!isCurrent()) return null;
    final id = entry!.videoId;
    final track = isOpenedAudioPlaybackId(id)
        ? openedAudioTrack?.call(id)
        : localMusicTrackForPlayback(id);
    if (track == null ||
        (offlineVideo != null && offlineVideo.profileId != db.profileId) ||
        (offlineVideo == null &&
            devicePlaylistFileProof(entry.videoId) == null)) {
      throw StateError('Local music file is unavailable');
    }
    // A provider's document name is opaque. Even a misleading suffix
    // must never select a playlist decoder that opens nested URLs.
    final tag =
        (occurrenceId: playbackQueueId(entry), replayGain: track.replayGain);
    final source = ProgressiveAudioSource(Uri.parse(track.uri), tag: tag);
    final start = track.cueStartUs;
    final end = track.cueEndUs;
    sources.add(start == null
        ? source
        : ClippingAudioSource(
            child: source,
            start: Duration(microseconds: start),
            end: end == null ? null : Duration(microseconds: end),
            tag: tag));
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
    sources.add(ProgressiveAudioSource(
        uri != null && uri.scheme == 'content' ? uri : Uri.file(path)));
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
            ? _watchSources(watchAudio ?? (trackId: null, progressiveUrl: null),
                audioByUrl.keys, combined, watchMetadata, preferredWatchLabel)
            : null;
    final useAdvice = music &&
        streamingQuality == MusicStreamingQuality.auto &&
        qualityPreference == null &&
        !isAlternate &&
        !instanceFallback &&
        playback?.manualSelection != true &&
        playback?.activityRoute?.isPlaybackChoice != true;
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
                advice: useAdvice
                    ? MusicRecommendationPlayability.openingAdviceForPlayback(
                        db, video, mediaServer)
                    : null)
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
    final combinedFallback = music ? combined.firstOrNull : null;
    for (final url in candidates) {
      if (companionAdopted && url == companionPrepared) continue;
      // Keep one combined fallback even when the selected track advertises
      // enough audio-only renditions to fill the bounded retry list.
      if (sources.length == sourceLimit - 1 &&
          combinedFallback != null &&
          !combined.contains(url)) {
        addRemote(combinedFallback, companions);
        break;
      }
      addRemote(url, companions);
      if (sources.length >= sourceLimit) break;
    }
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
      defaults.singleOrNull;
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
