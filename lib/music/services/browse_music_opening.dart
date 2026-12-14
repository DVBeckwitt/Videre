import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:just_audio/just_audio.dart';
import 'package:videre_proxy/videre_proxy.dart';

import '../../globals.dart';
import '../../network/media_companion.dart';
import '../../network/network_proxy.dart';
import '../../player/audio_playback_sources.dart';
import '../../player/media_source.dart';
import '../../player/models/music_startup_budget.dart';
import '../../player/models/music_startup_priority.dart';
import '../../player/models/playback_recovery.dart';
import '../../settings/models/instance_activity_preferences.dart';
import '../../videos/models/db/progress.dart';
import '../../videos/models/video.dart';
import 'music_availability_history.dart';
import 'music_video_match.dart';

/// The route owns this handle until its candidate loses admission.
final class BrowseMusicOpeningRequest {
  BrowseMusicOpeningRequest._();

  late final Future<void> done;
  bool _cancelled = false;
  int? _requestId;

  void cancel() {
    if (_cancelled) return;
    _cancelled = true;
    final id = _requestId;
    if (id != null) unawaited(_cancelNative(id));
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

  BrowseMusicOpeningRequest? start(Video prepared,
      {required bool Function() isCurrent}) {
    if (!PlaybackCache.supported ||
        MusicStartupPriority.active.value ||
        _active != null ||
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
        prepared.playbackSourceId is! PreparedMusicSource ||
        prepared.musicMetadata == null ||
        !isKnownPublicRecording(prepared) ||
        !automaticMusicCandidate(prepared)) {
      return null;
    }
    final owner = db;
    final api = service;
    final revision = api.sessionRevision;
    final server = route.server;
    final request = BrowseMusicOpeningRequest._();
    bool admitted() =>
        !request._cancelled &&
        !MusicStartupPriority.active.value &&
        isCurrent() &&
        identical(db, owner) &&
        identical(service, api) &&
        api.sessionRevision == revision &&
        !owner.musicHistoryRecordingPaused &&
        activity.hasCurrentPreference &&
        activity.isCurrentPrimary() &&
        route.isAdmitted(owner);

    if (!admitted() ||
        owner.getDownloadByVideoId(prepared.videoId) != null ||
        !musicVideoAllowed(prepared) ||
        api.musicSpeculationCooldown(server) != null ||
        MusicAvailabilityHistory.forConnection(owner, server)
            .recentlyMissing(prepared.videoId)) {
      return null;
    }
    _active = request;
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
    request.done = (() async {
      try {
        Future<AudioPlaybackSources?> resolve(
                {required bool selectedOriginOnly}) =>
            resolveAudioPlaybackSources(
                video: prepared,
                offlineVideo: null,
                sessionId: 'browse-opening',
                isCurrent: admitted,
                skipDownload: true,
                selectedOriginOnly: selectedOriginOnly);

        final plan = await resolve(selectedOriginOnly: true);
        final first = plan?.sources.firstOrNull;
        if (!admitted() ||
            first is! ProgressiveAudioSource ||
            plan?.audioOnlySources.contains(first) != true ||
            first.mediaCompanions != null ||
            validatedMediaUrl(first.sourceUrl, server) == null) {
          return;
        }
        final cache = first.playbackCache;
        if (cache == null ||
            (cache['musicSong'] is! Map && cache['musicOpening'] is! Map)) {
          return;
        }
        // An approved companion can change which rendition playback prefers.
        // Only warm a same-origin rendition that playback would open first.
        if (trustedMediaCompanionOrigins(server).isNotEmpty) {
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
        _starts.add(_elapsed());
        final id =
            request._requestId = PlaybackCache.nextMusicOpeningRequestId();
        await PlaybackCache.warmMusicOpening(
          uri: first.sourceUrl,
          playbackCache: cache,
          headers: first.headers,
          requestId: id,
          wifiOnlyIfIdle: true,
        );
      } on PlatformException catch (error) {
        if (error.code == 'MUSIC_PREFETCH_RETRY' &&
            error.details is int &&
            admitted()) {
          api.rememberMusicMediaCooldown(
              server, Duration(milliseconds: error.details as int));
        }
      } on Object {
        // The selected route can disappear while resolving its audio format.
      } finally {
        for (final gate in gates) {
          gate.removeListener(gateChanged);
        }
        request._requestId = null;
        _active = null;
      }
    })();
    return request;
  }
}
