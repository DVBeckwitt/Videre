import 'dart:async';
import 'dart:collection';

import 'package:just_audio/just_audio.dart';
import 'package:logging/logging.dart';

import '../../globals.dart';
import '../../music/models/music_alternate_upload.dart';
import '../../network/media_companion.dart';
import '../../settings/models/db/server.dart';
import '../../settings/models/errors/invidious_service_error.dart';
import '../../settings/models/instance_activity_preferences.dart';
import '../../videos/models/db/progress.dart';
import '../../videos/models/ided_video.dart';
import '../../videos/models/video.dart';
import 'backend_playback.dart';
import 'media_event.dart';
import 'manual_music_preparation.dart';
import 'music_startup_budget.dart';
import 'playback_recovery.dart';

part 'music_startup_measurements.dart';

enum MusicRequestRole { browse, prefetch, selected, alternate, preview }

enum MusicPlaybackStage {
  selection,
  request,
  metadata,
  httpResponse,
  streams,
  admission,
  nativeInitStart,
  nativeInitReady,
  nativeInitReused,
  nativeInitFallback,
  decoder,
  ready,
  firstProgress,
}

enum MusicPlaybackRoute { primary, backend, backup, manual }

enum MusicPlaybackCache {
  network,
  browseCache,
  preparedMusic,
  recentMusic,
  sharedRequest,
  downloaded,
  cachedMusic,
  device,
  standby
}

enum MusicPlaybackFault {
  missingRecording,
  unknownNotFound,
  access,
  cooldown,
  unavailableRoute,
  invalidMetadata,
  noRendition,
  blockedOrigin,
  openTimeout,
  noProgress,
  budgetExhausted,
  chooseVersion,
  decoder,
  unknown,
}

enum MusicPlaybackOutcome { played, failed, cancelled, endedWithoutProgress }

int? musicCandidateOrdinal(IdedVideo? entry) => switch (entry) {
      Video(playbackSourceId: MusicAlternateUpload(:final candidateOrdinal)) =>
        candidateOrdinal,
      _ => null,
    };

MusicPlaybackRoute musicPlaybackRoute(BackendPlayback? route) {
  if (route?.isInstanceFallback == true) return MusicPlaybackRoute.backup;
  if (route?.manualSelection == true ||
      route?.activityRoute?.isPlaybackChoice == true) {
    return MusicPlaybackRoute.manual;
  }
  if ((route?.retryIndex ?? 0) > 0) return MusicPlaybackRoute.backend;
  return MusicPlaybackRoute.primary;
}

MusicPlaybackFault musicPlaybackFault(Object error) {
  if (error is MusicStartupBudgetExceeded) {
    return MusicPlaybackFault.budgetExhausted;
  }
  if (error is ManualMusicSourceFailure) {
    return musicPlaybackFault(
        error.reason == PlaybackFailureReason.uploadUnavailable
            ? error.cause
            : error.reason ?? error.cause);
  }
  if (isUnavailableMusicVideo(error)) {
    return MusicPlaybackFault.missingRecording;
  }
  if (error is PrivateRecordingPlaceholder ||
      recordingRequiresSignIn(error, RecordingFailureStage.metadata)) {
    return MusicPlaybackFault.access;
  }
  if (error is InvidiousServiceError) {
    if (error.isRateLimited ||
        error.retryAfter != null ||
        error.retryAfterIsInvalid) {
      return MusicPlaybackFault.cooldown;
    }
    if (error.isGatewayAccessFailure ||
        const {401, 403}.contains(error.statusCode)) {
      return MusicPlaybackFault.access;
    }
    if (const {404, 410}.contains(error.statusCode)) {
      return MusicPlaybackFault.unknownNotFound;
    }
    if ((error.statusCode ?? 0) >= 500) {
      return MusicPlaybackFault.unavailableRoute;
    }
    if ((error.statusCode ?? 0) >= 200 && error.statusCode! < 300) {
      return MusicPlaybackFault.invalidMetadata;
    }
  }
  if (error is PlayerException) {
    if (error.hasInstanceCooldown) return MusicPlaybackFault.cooldown;
    if (error.mediaOriginBlocked) return MusicPlaybackFault.blockedOrigin;
    if (error.mediaAccessRefused) return MusicPlaybackFault.access;
    if (error.renditionUnplayable) return MusicPlaybackFault.noRendition;
    if (error.backendRetryable) return MusicPlaybackFault.unavailableRoute;
    if (error.uploadUnavailable) return MusicPlaybackFault.missingRecording;
    return MusicPlaybackFault.decoder;
  }
  if (error is NoPlayableMusicRendition) return MusicPlaybackFault.noRendition;
  if (error is FormatException || error is TypeError) {
    return MusicPlaybackFault.invalidMetadata;
  }
  if (error is PlaybackFailureReason) {
    return switch (error) {
      PlaybackFailureReason.separateMediaHost =>
        MusicPlaybackFault.blockedOrigin,
      PlaybackFailureReason.rateLimited => MusicPlaybackFault.cooldown,
      PlaybackFailureReason.nadekoMediaRefused => MusicPlaybackFault.access,
      // The queue also uses this presentation reason when an existing upload
      // has no compatible audio. Only typed metadata or a native missing-media
      // response identifies a missing recording. Retain that observed fault.
      PlaybackFailureReason.uploadUnavailable => MusicPlaybackFault.unknown,
      PlaybackFailureReason.chooseMusicUpload =>
        MusicPlaybackFault.chooseVersion,
      PlaybackFailureReason.networkOffline ||
      PlaybackFailureReason.instanceUnavailable ||
      PlaybackFailureReason.temporaryStreamFailure =>
        MusicPlaybackFault.unavailableRoute,
    };
  }
  if (isBackendRetryable(error)) return MusicPlaybackFault.unavailableRoute;
  return MusicPlaybackFault.unknown;
}

/// Local diagnostic fields are all closed enums or bounded integers. A trace
/// holds no recording, URL, account, or native error. Async request roles are
/// zone-local so background work cannot inherit another tap's identity.
class MusicPlaybackTrace {
  static final _log = Logger('MusicPlayback');
  static int _sequence = 0;
  static final _candidateKey = Object();
  static final _rolePrivacyKey = Object();
  final int _id = ++_sequence;
  final Stopwatch _clock;
  final bool Function() _permitted;
  final void Function(String) _write;
  final MusicStartupMeasurements? _measurements =
      MusicStartupMeasurements._current;
  int _events = 0;
  bool _closed = false;
  bool _muted = false;
  MusicPlaybackFault? _lastFault;
  bool _encounteredCooldown = false;
  MusicStartupDecoder _nativeInit = MusicStartupDecoder.unknown;
  bool _readyFromStandby = false;
  int? _firstReadyMs;

  MusicPlaybackTrace(
      {bool Function()? permitted,
      void Function(String)? write,
      Stopwatch? clock})
      : _permitted = permitted ?? _privacyGate(),
        _write = write ?? _log.info,
        _clock = (clock ?? Stopwatch())..start() {
    _emit(MusicPlaybackStage.selection);
  }

  static bool Function() _privacyGate() {
    try {
      final owner = db;
      final profile = owner.profileId;
      var allowed = !owner.musicHistoryRecordingPaused;
      return () => allowed = allowed &&
          identical(db, owner) &&
          owner.profileId == profile &&
          !owner.musicHistoryRecordingPaused;
    } catch (_) {
      return () => false;
    }
  }

  static MusicPlaybackTrace? get current =>
      Zone.current[MusicPlaybackTrace] as MusicPlaybackTrace?;
  static MusicRequestRole? get role =>
      Zone.current[MusicRequestRole] as MusicRequestRole?;
  bool get closed => _closed;

  T run<T>(T Function() work) => runZoned(work, zoneValues: {
        MusicPlaybackTrace: this,
        MusicRequestRole: MusicRequestRole.selected,
        _candidateKey: null,
      });

  static T withRole<T>(MusicRequestRole role, T Function() work,
      {int? candidate}) {
    final detached = role == MusicRequestRole.prefetch ||
        role == MusicRequestRole.browse ||
        role == MusicRequestRole.preview;
    return runZoned(work, zoneValues: {
      MusicRequestRole: role,
      MusicPlaybackTrace: detached ? null : current,
      _rolePrivacyKey: Zone.current[_rolePrivacyKey] ??
          current?._permitted ??
          _privacyGate(),
      _candidateKey: candidate,
    });
  }

  static T browsing<T>(T Function() work) =>
      role == null ? withRole(MusicRequestRole.browse, work) : work();

  /// Call when an admitted speculative metadata request is actually sent.
  static MusicPreloadMeasurement? startPreload() {
    if (role != MusicRequestRole.prefetch) return null;
    final measurements = MusicStartupMeasurements._current;
    final permitted = Zone.current[_rolePrivacyKey] as bool Function()?;
    if (measurements == null ||
        permitted == null ||
        !MusicStartupMeasurements._allowed(permitted)) {
      return null;
    }
    measurements._preloadsStarted++;
    return MusicPreloadMeasurement._(measurements);
  }

  static void event(MusicPlaybackStage stage,
      {MusicPlaybackTrace? trace,
      MusicPlaybackFault? failure,
      Object? error,
      MusicPlaybackRoute? route,
      MusicPlaybackCache? cache,
      int? candidate,
      int? status}) {
    final attempt = trace ?? current;
    if (attempt == null && role == null) return;
    final fault = failure ?? (error == null ? null : musicPlaybackFault(error));
    if (attempt != null) {
      attempt._emit(stage,
          candidate: candidate,
          fault: fault,
          route: route,
          cache: cache,
          status: status);
    } else {
      try {
        final allowed = Zone.current[_rolePrivacyKey] as bool Function()?;
        if (allowed?.call() == true) {
          _log.info(_fields(stage, role!,
              candidate: candidate ?? Zone.current[_candidateKey] as int?,
              fault: fault,
              route: route,
              cache: cache,
              status: status));
        }
      } on Object {
        // The profile may disappear while a detached read finishes.
      }
    }
  }

  static String _fields(MusicPlaybackStage stage, MusicRequestRole role,
          {MusicPlaybackFault? fault,
          MusicPlaybackRoute? route,
          MusicPlaybackCache? cache,
          int? status,
          int? candidate}) =>
      [
        'role=${role.name}',
        'stage=${stage.name}',
        if (candidate != null) 'candidate=${candidate.clamp(1, 12)}',
        if (route != null) 'route=${route.name}',
        if (cache != null) 'cache=${cache.name}',
        if (fault != null) 'fault=${fault.name}',
        if (status != null && status >= 100 && status <= 599) 'http=$status',
      ].join(' ');

  void _emit(MusicPlaybackStage stage,
      {MusicPlaybackFault? fault,
      int? candidate,
      MusicPlaybackRoute? route,
      MusicPlaybackCache? cache,
      int? status,
      MusicPlaybackOutcome? outcome}) {
    if (_closed || _muted) return;
    if (fault == MusicPlaybackFault.cooldown ||
        stage == MusicPlaybackStage.httpResponse && status == 429) {
      _encounteredCooldown = true;
    }
    if (_measurements != null && fault == null) {
      if (stage == MusicPlaybackStage.nativeInitReused) {
        _nativeInit = MusicStartupDecoder.prewarmed;
      } else if (stage == MusicPlaybackStage.nativeInitFallback) {
        _nativeInit = MusicStartupDecoder.fresh;
      } else if (stage == MusicPlaybackStage.ready) {
        _firstReadyMs ??= _elapsedMs;
        _readyFromStandby = cache == MusicPlaybackCache.standby;
      }
    }
    if (stage == MusicPlaybackStage.ready ||
        stage == MusicPlaybackStage.decoder && fault == null) {
      _lastFault = null;
    }
    // The parent can wrap a native timeout or startup stall in a generic
    // route failure. Preserve the more specific contemporaneous observation.
    final measuredStartupFault = _lastFault == MusicPlaybackFault.openTimeout ||
        _lastFault == MusicPlaybackFault.noProgress;
    if (fault != null &&
        fault != MusicPlaybackFault.unknown &&
        !(measuredStartupFault &&
            (fault == MusicPlaybackFault.unavailableRoute ||
                fault == MusicPlaybackFault.budgetExhausted))) {
      _lastFault = fault;
    }
    if (_events >= 64 && outcome == null) return;
    try {
      if (!_permitted()) {
        _muted = true;
        return;
      }
      _events++;
      final elapsed = _elapsedMs;
      candidate ??=
          identical(current, this) ? Zone.current[_candidateKey] as int? : null;
      final fields = _fields(
          stage,
          candidate != null
              ? MusicRequestRole.alternate
              : identical(current, this)
                  ? role ?? MusicRequestRole.selected
                  : MusicRequestRole.selected,
          candidate: candidate,
          route: route,
          cache: cache,
          status: status,
          fault: outcome == MusicPlaybackOutcome.failed
              ? _lastFault ?? fault
              : fault);
      _write(
          'attempt=$_id $fields elapsedMs=$elapsed${outcome == null ? '' : ' outcome=${outcome.name}'}');
    } on Object {
      // A removed profile or unavailable log sink must not disrupt playback.
      _muted = true;
    }
  }

  int get _elapsedMs =>
      (_clock.elapsedMilliseconds.clamp(0, 180000) ~/ 10) * 10;

  void finish(MusicPlaybackOutcome outcome,
      {Object? error, int? candidate, BackendPlayback? confirmedRoute}) {
    if (_closed) return;
    _clock.stop();
    _emit(
        outcome == MusicPlaybackOutcome.played
            ? MusicPlaybackStage.firstProgress
            : MusicPlaybackStage.selection,
        fault: error == null ? null : musicPlaybackFault(error),
        candidate: candidate,
        outcome: outcome);
    if (!_muted) {
      _measurements?._record(outcome, _elapsedMs, _firstReadyMs,
          _readyFromStandby ? MusicStartupDecoder.standby : _nativeInit,
          failure: _lastFault,
          encounteredCooldown: _encounteredCooldown,
          confirmedRoute: confirmedRoute);
    }
    _closed = true;
  }
}
