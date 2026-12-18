import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:freezed_annotation/freezed_annotation.dart'
    show DeepCollectionEquality;
import 'package:just_audio/just_audio.dart';
import 'package:videre_proxy/videre_proxy.dart';

import '../../globals.dart';
import '../../network/gateway_context.dart';
import '../../network/http_request_cancellation.dart';
import '../../network/media_companion.dart';
import '../../network/network_proxy.dart';
import '../../player/audio_playback_sources.dart';
import '../../player/media_source.dart';
import '../../player/models/music_audio_quality.dart';
import '../../player/models/music_startup_budget.dart';
import '../../player/models/music_startup_priority.dart';
import '../../player/models/playback_recovery.dart';
import '../../settings/models/instance_activity_preferences.dart';
import '../../videos/models/db/progress.dart';
import '../../videos/models/video.dart';
import 'music_availability_history.dart';
import 'music_video_match.dart';

// The URL alone does not establish that the decoder will read the same span.
Object? _openingCacheIdentity(ProgressiveAudioSource source) {
  final cache = source.playbackCache;
  if (cache == null || cache['networkOnly'] == true) return null;
  final resources = cache['resources'];
  final resource = resources is List ? resources.firstOrNull : null;
  if (resource is! Map ||
      resource['url'] != source.sourceUrl ||
      resource['key'] is! String) {
    return null;
  }
  final companion = cache['companionMusicOpening'];
  return (
    cache['profileId'],
    cache['accountId'],
    cache['origin'],
    cache['contentId'],
    cache['gatewayContext'],
    cache['sessionId'],
    companion is Map ? companion['byteLength'] : null,
    resource['key'],
    resource['persistent']
  );
}

/// Internal route markers are the only headers allowed on a source bound
/// to an anonymous companion prefetch. The prefetch sends no such headers.
bool hasAnonymousCompanionHeaders(ProgressiveAudioSource source) {
  final cache = source.playbackCache;
  return source.headers?.entries.every((header) => switch (header.key) {
            gatewayContextHeader => header.value == cache?['gatewayContext'],
            instanceOriginHeader => header.value == cache?['origin'],
            _ => false,
          }) ??
      true;
}

typedef _BrowseOpeningSource = ({
  String uri,
  Object cacheIdentity,
  bool Function(Video) isCurrent,
});

enum PausedMusicHandoffFailure {
  preparationFailed,
  expired,
  cancelled,
  consentRevoked,
  routeChanged,
  responseChanged,
  selectionChanged,
  qualityChanged,
  renditionChanged,
  cacheIdentityChanged,
  decoderNotReady,
  decoderChanged,
  requestedSeek,
  nativeReservationRejected,
  nativeReadyRejected,
  nativePromotionRejected,
  nativePromotionError,
}

/// An exact rendition whose browse reader has already supplied opening bytes.
final class BrowseMusicDecoderOffer {
  final Video video;
  final AudioPlaybackSources plan;
  final ProgressiveAudioSource source;
  final bool Function(Video) isAdmitted;

  BrowseMusicDecoderOffer(this.video, this.plan, this.source, this.isAdmitted);

  bool ownsEntry(Video entry, MusicStreamingQuality quality) =>
      identical(entry.playbackSourceId, video.playbackSourceId) &&
      isAdmitted(entry) &&
      plan.streamingQuality == quality;

  bool matchesSource(ProgressiveAudioSource active) {
    final identity = _openingCacheIdentity(source);
    return identity != null &&
        identity == _openingCacheIdentity(active) &&
        source.sourceUrl == active.sourceUrl &&
        mapEquals(source.headers, active.headers) &&
        const DeepCollectionEquality()
            .equals(source.mediaCompanions, active.mediaCompanions);
  }

  PausedMusicHandoffFailure? matchFailure(
      Video entry, AudioPlaybackSources active) {
    if (!identical(entry.playbackSourceId, video.playbackSourceId)) {
      return PausedMusicHandoffFailure.responseChanged;
    }
    if (!isAdmitted(entry)) return PausedMusicHandoffFailure.routeChanged;
    if (plan.streamingQuality != active.streamingQuality) {
      return PausedMusicHandoffFailure.qualityChanged;
    }
    final first = active.sources.firstOrNull;
    if (first is! ProgressiveAudioSource ||
        !samePreparedAudioSource(plan, active)) {
      return PausedMusicHandoffFailure.renditionChanged;
    }
    if (!matchesSource(first)) {
      return PausedMusicHandoffFailure.cacheIdentityChanged;
    }
    return null;
  }

  bool matches(Video entry, AudioPlaybackSources active) =>
      matchFailure(entry, active) == null;
}

/// The route owns this handle until its candidate loses admission.
final class BrowseMusicOpeningRequest {
  BrowseMusicOpeningRequest._(this._source);

  final PreparedMusicSource _source;
  late final Future<void> done;
  final _released = Completer<void>();
  Future<void> get released => _released.future;

  bool _cancelled = false;
  Map<String, Object?>? _companionGrant;
  bool get usesCompanion => _companionGrant != null;
  PlatformException? _failure;
  int? _requestId;
  _BrowseOpeningSource? _opening;
  Uint8List? _prefix;
  bool Function()? _selected;
  Timer? _expiry;

  // An exact tap can take ownership of a dispatched request. Closing the
  // viewport then stops only unrelated work. Route and consent still apply.
  void leaveViewport() {
    if (_selected?.call() != true) cancel();
  }

  void cancel() {
    if (_cancelled) return;
    _cancelled = true;
    _expiry?.cancel();
    final id = _requestId;
    if (id != null) unawaited(_cancelNative(id));
    _release();
  }

  void _release() {
    if (!_released.isCompleted) _released.complete();
  }

  static Future<void> _cancelNative(int id) async {
    try {
      await PlaybackCache.cancelMusicOpening(id);
    } on PlatformException {
      // A revoked browse request has no user-visible outcome.
    }
  }
}

/// A low-priority read of the opening of a previously admitted Music response.
final class BrowseMusicOpening {
  static final _clock = Stopwatch()..start();
  static final instance = BrowseMusicOpening._(() => _clock.elapsed);

  BrowseMusicOpening._(this._elapsed);

  @visibleForTesting
  BrowseMusicOpening.forTesting(this._elapsed);

  final Duration Function() _elapsed;
  final _starts = <Duration>[];
  BrowseMusicOpeningRequest? _active;
  BrowseMusicOpeningRequest? _queued;
  BrowseMusicOpeningRequest? _companion;
  final _completed = Expando<_BrowseOpeningSource>();

  /// Prefer proven bytes from the same admitted response. A tap can also
  /// retain its already dispatched writer while the decoder is being created.
  String? preferredSource(Video video) {
    final source = video.playbackSourceId;
    if (source is! PreparedMusicSource) return null;
    final active = _active;
    final opening = identical(active?._source, source) &&
            active?._selected?.call() == true &&
            active?._cancelled == false &&
            active?.usesCompanion == false
        ? active?._opening
        : _completed[source];
    return opening?.isCurrent(video) == true ? opening?.uri : null;
  }

  BrowseMusicOpeningRequest? _selectedCompanion(Video video) {
    final request = _companion;
    if (request == null ||
        !identical(request._source, video.playbackSourceId) ||
        request._cancelled ||
        request._selected?.call() != true ||
        request._opening?.isCurrent(video) != true) {
      return null;
    }
    return request;
  }

  String? selectedCompanionSource(Video video) =>
      _selectedCompanion(video)?._opening?.uri;

  int? companionLeaseFor(Video video, ProgressiveAudioSource source) {
    final request = _selectedCompanion(video);
    if (request == null ||
        !hasAnonymousCompanionHeaders(source) ||
        request._opening?.uri != source.sourceUrl ||
        request._opening?.cacheIdentity != _openingCacheIdentity(source) ||
        !const DeepCollectionEquality()
            .equals(request._companionGrant, source.mediaCompanions)) {
      return null;
    }
    return request._requestId;
  }

  /// Verification may share an already authorized read, never initiate one.
  /// A declined speculative read falls back to the ordinary bounded probe.
  Future<Uint8List?>? verification(PreparedMusicSource? source, String uri) {
    if (source == null) return null;
    final request = _active?._source == source ? _active : _queued;
    if (request == null ||
        !identical(request._source, source) ||
        request.usesCompanion) {
      return null;
    }
    return request.done.then((_) {
      if (request.usesCompanion || request._opening?.uri != uri) return null;
      if (request._cancelled) {
        throw const HttpRequestCancelled();
      }
      if (request._failure case final error?) throw error;
      return request._prefix;
    });
  }

  /// Keep the existing Wi-Fi request only for the response selected by
  /// this tap. Queued work has no bytes in flight and gets no exception.
  VoidCallback? retain(PreparedMusicSource? source,
      {required bool Function() isCurrent}) {
    final request = identical(_active?._source, source) ? _active : _companion;
    if (request == null ||
        !identical(request._source, source) ||
        request._requestId == null ||
        request._cancelled ||
        request._selected != null ||
        !isCurrent()) {
      return null;
    }
    request._selected = isCurrent;
    // An active writer gets a bounded tap handoff. A completed companion
    // lease already has the expiry mirrored from the native worker.
    request._expiry ??= Timer(const Duration(seconds: 2), request.cancel);
    return request.cancel;
  }

  /// A Media3 reader bypasses an open cache writer. Give that writer a
  /// bounded chance to commit its span before submitting the same source.
  Future<void>? joinSelected(Video video, ProgressiveAudioSource source) {
    final request = _active;
    if (request == null ||
        request._selected == null ||
        !identical(request._source, video.playbackSourceId)) {
      return null;
    }
    final opening = request._opening;
    if (request._cancelled ||
        !request._selected!() ||
        opening == null ||
        !opening.isCurrent(video) ||
        opening.uri != source.sourceUrl ||
        opening.cacheIdentity != _openingCacheIdentity(source) ||
        (request.usesCompanion &&
            source.playbackCache?['companionOpeningRequestId'] !=
                request._requestId)) {
      request.cancel();
      return null;
    }
    return request.done
        .timeout(const Duration(milliseconds: 200), onTimeout: request.cancel);
  }

  BrowseMusicOpeningRequest? start(Video prepared,
      {required bool Function() isCurrent,
      bool Function()? consent,
      bool Function()? companionConsent,
      void Function(BrowseMusicDecoderOffer)? onBuffered,
      bool shareVerification = false}) {
    final previous = _active;
    final source = prepared.playbackSourceId;
    if (!PlaybackCache.supported ||
        MusicStartupPriority.active.value ||
        source is! PreparedMusicSource ||
        _queued != null ||
        previous != null &&
            (!shareVerification || identical(previous._source, source)) ||
        consent?.call() == false ||
        !isCurrent()) {
      return null;
    }
    final now = _elapsed();
    _starts.removeWhere((start) => now - start >= const Duration(minutes: 1));
    if (_starts.length >= 2) return null;

    final route = prepared.backendPlayback ?? prepared.playbackConnection;
    final activity = route?.activityRoute;
    if (route == null ||
        activity == null ||
        activity.activity != InstanceActivity.music ||
        activity.isPlaybackChoice ||
        route.isInstanceFallback ||
        route.manualSelection ||
        route.retryIndex != 0 ||
        prepared.musicMetadata == null ||
        !isKnownPublicRecording(prepared) ||
        !automaticMusicCandidate(prepared)) {
      return null;
    }
    final owner = db;
    final api = service;
    final revision = api.sessionRevision;
    final proxy = NetworkProxy.instance;
    final proxyRevision = proxy.revision;
    final privacy = musicHistoryPrivacyRevision.value;
    final preference = InstanceActivityPreferences.revision.value;
    final server = route.server;
    final videoId = prepared.videoId;
    final request = BrowseMusicOpeningRequest._(source);
    bool routeCurrent() =>
        identical(db, owner) &&
        identical(service, api) &&
        api.sessionRevision == revision &&
        proxy.revision == proxyRevision &&
        musicHistoryPrivacyRevision.value == privacy &&
        !owner.musicHistoryRecordingPaused &&
        InstanceActivityPreferences.revision.value == preference &&
        activity.hasCurrentPreference &&
        activity.isCurrentPrimary() &&
        route.isAdmitted(owner);
    bool admitted() =>
        !request._cancelled &&
        (request._selected?.call() ??
            (!MusicStartupPriority.active.value && isCurrent())) &&
        consent?.call() != false &&
        (!request.usesCompanion || companionConsent?.call() == true) &&
        routeCurrent();

    if (!admitted() ||
        owner.getDownloadByVideoId(prepared.videoId) != null ||
        !musicVideoAllowed(prepared) ||
        api.musicSpeculationCooldown(server) != null ||
        MusicAvailabilityHistory.forConnection(owner, server)
            .recentlyMissing(prepared.videoId)) {
      return null;
    }
    if (previous == null) {
      _active = request;
    } else {
      _queued = request;
    }
    final gates = [
      MusicStartupPriority.active,
      playbackHistoryRevision,
      NetworkProxy.instance.changes,
      InstanceActivityPreferences.revision,
    ];
    void gateChanged() {
      if (!admitted()) request.cancel();
    }

    for (final gate in gates) {
      gate.addListener(gateChanged);
    }
    unawaited(request.released.then((_) {
      for (final gate in gates) {
        gate.removeListener(gateChanged);
      }
      if (identical(_companion, request)) _companion = null;
    }));
    Future<void> readOpening() async {
      var keepCompanion = false;
      try {
        if (previous != null) {
          await previous.done;
          if (!admitted() || _starts.length >= 2) return;
          _queued = null;
          _active = request;
        }
        Future<AudioPlaybackSources?> resolve({
          required bool selectedOriginOnly,
          bool companion = false,
        }) =>
            resolveAudioPlaybackSources(
                video: prepared,
                offlineVideo: null,
                sessionId: 'browse-opening',
                isCurrent: admitted,
                skipDownload: true,
                selectedOriginOnly: selectedOriginOnly,
                prepareCompanionOpening: companion);

        final hasCompanions = trustedMediaCompanionOrigins(server).isNotEmpty;
        final companionPlan = hasCompanions &&
                _companion == null &&
                companionConsent?.call() == true
            ? await resolve(selectedOriginOnly: false, companion: true)
            : null;
        final companionCandidate = companionPlan?.sources.firstOrNull;
        final useCompanion = companionCandidate is ProgressiveAudioSource &&
            companionCandidate.mediaCompanions != null &&
            companionCandidate.playbackCache?['companionMusicOpening'] != null;
        final plan = useCompanion
            ? companionPlan
            : await resolve(selectedOriginOnly: true);
        final first = plan?.sources.firstOrNull;
        if (!admitted() ||
            first is! ProgressiveAudioSource ||
            plan?.audioOnlySources.contains(first) != true ||
            (!useCompanion && first.mediaCompanions != null) ||
            validatedMediaUrl(first.sourceUrl, server) == null) {
          return;
        }
        final cache = first.playbackCache;
        final cacheIdentity = _openingCacheIdentity(first);
        if (cache == null ||
            cacheIdentity == null ||
            (!useCompanion &&
                cache['musicSong'] is! Map &&
                cache['musicOpening'] is! Map)) {
          return;
        }
        // An approved companion can change which rendition playback prefers.
        // Only warm a same-origin rendition that playback would open first.
        if (hasCompanions && !useCompanion) {
          final foreground = await resolve(selectedOriginOnly: false);
          if (foreground?.sources.firstOrNull
              case final ProgressiveAudioSource source) {
            if (source.sourceUrl != first.sourceUrl) return;
          } else {
            return;
          }
        }
        if (!admitted() ||
            owner.getDownloadByVideoId(prepared.videoId) != null ||
            api.musicSpeculationCooldown(server) != null) {
          return;
        }
        final quality = plan!.streamingQuality;
        if (quality != MusicStreamingQuality.forDatabase(owner)) return;
        final grant = useCompanion ? first.mediaCompanions : null;
        if (grant != null) {
          request._companionGrant = grant;
          if (!admitted()) return;
          _companion = request;
        }
        final dispatched = _elapsed();
        _starts.add(dispatched);
        final id =
            request._requestId = PlaybackCache.nextMusicOpeningRequestId();
        final opening = request._opening = (
          uri: first.sourceUrl,
          cacheIdentity: cacheIdentity,
          isCurrent: (video) {
            final playing = video.playbackConnection ?? video.backendPlayback;
            return video.videoId == videoId &&
                playing != null &&
                !playing.manualSelection &&
                playing.retryIndex == 0 &&
                playing.activityRoute?.isPlaybackChoice != true &&
                playing.matches(server) &&
                _elapsed() - dispatched < const Duration(seconds: 30) &&
                routeCurrent() &&
                (!useCompanion || companionConsent?.call() == true) &&
                MusicStreamingQuality.forDatabase(owner) == quality;
          },
        );
        void offerDecoder(ProgressiveAudioSource source) {
          if (!admitted()) return;
          onBuffered?.call(BrowseMusicDecoderOffer(
              prepared, plan, source, opening.isCurrent));
        }

        if (grant != null) {
          final prefix = await PlaybackCache.probeCompanionMusicOpening(
            uri: first.sourceUrl,
            playbackCache: cache,
            mediaCompanions: grant,
            requestId: id,
          );
          if (prefix?.isNotEmpty == true && admitted()) {
            keepCompanion = true;
            request._expiry ??=
                Timer(const Duration(seconds: 8), request.cancel);
            if (onBuffered != null) {
              offerDecoder(AudioSource.network(first.sourceUrl,
                  headers: first.headers,
                  mediaCompanions: grant,
                  playbackCache: {...cache, 'companionOpeningRequestId': id},
                  progressiveOnly: true) as ProgressiveAudioSource);
            }
          } else {
            request.cancel();
          }
          return;
        }
        final bool buffered;
        if (shareVerification) {
          request._prefix = await PlaybackCache.probeMusicOpening(
            uri: first.sourceUrl,
            playbackCache: cache,
            headers: first.headers,
            requestId: id,
          );
          buffered = request._prefix?.isNotEmpty == true;
        } else {
          final state = await PlaybackCache.warmMusicOpening(
            uri: first.sourceUrl,
            playbackCache: cache,
            headers: first.headers,
            requestId: id,
            wifiOnlyIfIdle: true,
          );
          buffered = state == MusicOpeningState.buffered ||
              state == MusicOpeningState.complete;
        }
        if (buffered && admitted()) {
          _completed[source] = opening;
          offerDecoder(first);
        }
      } on PlatformException catch (error) {
        request._failure = error;
        if (error.code == 'MUSIC_PREFETCH_RETRY' &&
            error.details is int &&
            admitted()) {
          api.rememberMusicMediaCooldown(
              server, Duration(milliseconds: error.details as int));
        }
      } on Object {
        request.cancel();
        // The selected route can disappear while resolving its audio format.
      } finally {
        if (!keepCompanion) {
          request._requestId = null;
          request._expiry?.cancel();
          request._selected = null;
          request._release();
        }
        if (identical(_active, request)) _active = null;
        if (identical(_queued, request)) _queued = null;
      }
    }

    request.done = readOpening();
    return request;
  }
}
