import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:sembast/sembast.dart' show DatabaseException;

import '../../globals.dart' as globals;
import '../../network/activity_instance_route.dart';
import '../../network/http_request_cancellation.dart';
import '../../network/media_companion.dart';
import '../../network/network_proxy.dart';
import '../../player/models/backend_playback.dart';
import '../../player/models/music_audio_quality.dart';
import '../../player/models/music_startup_budget.dart';
import '../../player/models/music_startup_priority.dart';
import '../../player/models/playback_recovery.dart';
import '../../settings/models/db/server.dart';
import '../../settings/models/errors/invidious_service_error.dart';
import '../../settings/models/instance_activity_preferences.dart';
import '../../utils/interfaces/db.dart';
import '../../videos/models/db/progress.dart';
import '../../videos/models/video.dart';
import 'music_playability_probe.dart';
import 'music_video_match.dart';

enum MusicPlayabilityOutcome { played, decoderFailure, unavailable }

typedef MusicRecommendationPreflight = Future<bool?> Function(
  Video candidate,
  Server server,
  bool Function() isCurrent,
);
typedef _Scope = ({
  String connection,
  String companions,
  int proxy,
  int session,
  int preference,
  MusicStreamingQuality quality,
});
typedef _Recording = (_Scope, String);
typedef _Observation = ({bool? playable, DateTime until, int? historyRevision});

/// Ephemeral evidence for recommendation admission. Playback always resolves
/// and authorizes its own request. No stream URLs, credentials, or media are
/// saved with the evidence.
final class MusicRecommendationPlayability {
  static final _profiles =
      Expando<Map<String, MusicRecommendationPlayability>>();
  static final _testOverrides = Expando<
      ({
        MusicRecommendationPreflight preflight,
        DateTime Function()? clock,
        Server primary,
        bool respectStartupPriority,
      })>();
  static final _id = RegExp(r'^[A-Za-z0-9_-]{11}$');
  static const _maximumEvidence = 256;
  static const _maximumBatchProbes = 8;
  static const _maximumConcurrent = 2;
  static const _deadline = Duration(seconds: 5);
  static const _verifiedLifetime = Duration(minutes: 8);
  static const _playedLifetime = Duration(hours: 6);
  static const _failedLifetime = Duration(minutes: 15);
  static const _retryLifetime = Duration(minutes: 2);
  static const _unknownLifetime = Duration(seconds: 15);

  factory MusicRecommendationPlayability.forProfile(
    IDbClient database,
    String profileId,
  ) {
    final injected = _testOverrides[database];
    return (_profiles[database] ??= {}).putIfAbsent(
        profileId,
        () => MusicRecommendationPlayability._(database, profileId,
            preflight: injected?.preflight,
            clock: injected?.clock,
            testPrimary: injected?.primary.copyWith(profileId: profileId),
            respectStartupPriority: injected?.respectStartupPriority ?? true));
  }

  @visibleForTesting
  static MusicRecommendationPlayability installForTesting(IDbClient database,
      {required MusicRecommendationPreflight preflight,
      DateTime Function()? clock,
      Server? primary,
      bool respectStartupPriority = true}) {
    _testOverrides[database] = (
      preflight: preflight,
      clock: clock,
      primary: primary ??
          const Server(url: 'https://music.fixture.invalid', inUse: true),
      respectStartupPriority: respectStartupPriority,
    );
    _profiles[database] = {};
    return MusicRecommendationPlayability.forProfile(
        database, database.profileId);
  }

  MusicRecommendationPlayability._(this._database, this._profile,
      {MusicRecommendationPreflight? preflight,
      DateTime Function()? clock,
      Server? testPrimary,
      required bool respectStartupPriority})
      : _owner = _database.forProfile(_profile),
        _testPreflight = preflight,
        _testPrimary = testPrimary,
        _respectStartupPriority = respectStartupPriority,
        _clock = clock ?? DateTime.now;

  final IDbClient _database;
  final IDbClient _owner;
  final String _profile;
  final MusicRecommendationPreflight? _testPreflight;
  final Server? _testPrimary;
  final bool _respectStartupPriority;
  bool get waitingForSelectedPlayback =>
      _respectStartupPriority && MusicStartupPriority.active.value;
  final DateTime Function() _clock;
  final _evidence = <_Recording, _Observation>{};
  final _decoderEvidence = <_Recording, _Observation>{};
  final _inFlight = <_Recording, _PendingProbe>{};
  late final _revision = _PlayabilityChanges(_scheduleExpiry);
  Timer? _expiryTimer;
  Server? _primary;
  bool _waitingToNotify = false;

  late final Listenable changes = Listenable.merge([
    _revision,
    NetworkProxy.instance.changes,
    InstanceActivityPreferences.revision,
    musicHistoryPrivacyRevision,
  ]);

  void _scheduleExpiry() {
    _expiryTimer?.cancel();
    _expiryTimer = null;
    if (!_revision.observed) return;
    final now = _clock();
    final expires = _evidence.values
        .followedBy(_decoderEvidence.values)
        .where((row) => row.playable == true && row.until.isAfter(now))
        .map((row) => row.until)
        .fold<DateTime?>(
            null,
            (earlier, next) =>
                earlier == null || next.isBefore(earlier) ? next : earlier);
    if (expires == null) return;
    _expiryTimer = Timer(expires.difference(now), () {
      _revision.changed();
      _scheduleExpiry();
    });
  }

  void _notifyAfterStartup() {
    if (_waitingToNotify || !waitingForSelectedPlayback) return;
    _waitingToNotify = true;
    void resume() {
      if (waitingForSelectedPlayback) return;
      MusicStartupPriority.active.removeListener(resume);
      _waitingToNotify = false;
      if (_active) _revision.changed();
    }

    MusicStartupPriority.active.addListener(resume);
  }

  bool get _active {
    try {
      return (_testPreflight != null || identical(globals.db, _database)) &&
          _database.profileId == _profile &&
          !NetworkProxy.instance.isChanging;
    } on StateError {
      return false;
    } on DatabaseException catch (error) {
      if (error.code != DatabaseException.errDatabaseClosed) rethrow;
      return false;
    }
  }

  _Scope _scope(Server server) => (
        connection: BackendHealth.connectionFingerprint(server),
        companions: (trustedMediaCompanionOrigins(
          server,
        ).toList()
              ..sort())
            .join(' '),
        proxy: NetworkProxy.instance.revision,
        session: _testPreflight == null ? globals.service.sessionRevision : 0,
        preference: InstanceActivityPreferences.revision.value,
        quality: MusicStreamingQuality.forDatabase(_owner),
      );

  bool _routeIsCurrent(Server primary) {
    if (!_active) return false;
    final preference = InstanceActivityPreferences.preference(
      _owner,
      InstanceActivity.music,
    );
    final live = _owner.getAccount(primary.accountId);
    if (live == null &&
        primary == _testPrimary &&
        preference.primaryChoice == null) {
      return true;
    }
    return live?.copyWith(name: primary.name, inUse: primary.inUse) ==
            primary &&
        (preference.primaryChoice == null
            ? live?.inUse == true
            : preference.primaryChoice ==
                InstanceActivityPreferences.choiceId(primary));
  }

  bool _boundTo(Video candidate, Server server) {
    final source = candidate.watchSource;
    if (source == null) return true;
    final account = source.resolve(_owner);
    return account?.accountId == server.accountId && account?.url == server.url;
  }

  bool _admitted(Video video, Server primary) =>
      _id.stringMatch(video.videoId) == video.videoId &&
      automaticMusicCandidate(video) &&
      !video.downloadPlaybackOnly &&
      video.explicitMusicDownload == null &&
      _boundTo(video, primary) &&
      (video.watchSource != null ||
          video.canRoutePublicly ||
          // Old, unbound rows without listing proof stay on their selected account.
          _owner.getAccount(primary.accountId)?.inUse == true ||
          primary == _testPrimary);

  bool isKnownPlayable(Video candidate) => _known(candidate) == true;

  bool isKnownUnplayable(Video candidate) => _known(candidate) == false;

  bool? _known(Video candidate) {
    final primary = _primary;
    if (primary == null ||
        !_routeIsCurrent(primary) ||
        !_admitted(candidate, primary)) {
      return null;
    }
    return _recent((_scope(primary), candidate.videoId))?.playable;
  }

  @visibleForTesting
  bool? exactEvidenceForTesting(String videoId, Server server) =>
      _recent((_scope(server), videoId))?.playable;

  _Observation? _recent(_Recording key) {
    final now = _clock();
    final decoder = _decoderEvidence[key];
    if (decoder != null &&
        !_owner.musicHistoryRecordingPaused &&
        decoder.historyRevision == musicHistoryPrivacyRevision.value &&
        now.isBefore(decoder.until)) {
      return decoder;
    }
    final observation = _evidence[key];
    return observation != null && now.isBefore(observation.until)
        ? observation
        : null;
  }

  void _store(_Recording key, bool? playable, Duration lifetime,
      {bool fromDecoder = false}) {
    final wasPlayable = _recent(key)?.playable == true;
    final now = _clock();
    final observations = fromDecoder ? _decoderEvidence : _evidence;
    // A failed exact decoder contradicts any older opening check. Successful
    // openings remain independently useful when listening history is paused.
    if (fromDecoder && playable == false) _evidence.remove(key);
    observations
      ..remove(key)
      ..removeWhere((_, row) => !now.isBefore(row.until));
    observations[key] = (
      playable: playable,
      until: now.add(lifetime),
      historyRevision: fromDecoder ? musicHistoryPrivacyRevision.value : null,
    );
    if (observations.length > _maximumEvidence) {
      observations.remove(observations.keys.first);
    }
    if (playable != true && wasPlayable) _revision.changed();
    _scheduleExpiry();
  }

  void recordPlayback(
    Video video,
    BackendPlayback route,
    MusicPlayabilityOutcome outcome, {
    MusicStreamingQuality? playbackQuality,
  }) {
    if (!_active ||
        _owner.musicHistoryRecordingPaused ||
        (playbackQuality != null &&
            playbackQuality != MusicStreamingQuality.forDatabase(_owner)) ||
        _id.stringMatch(video.videoId) != video.videoId ||
        !automaticMusicCandidate(video) ||
        !_boundTo(video, route.server) ||
        video.explicitMusicDownload != null ||
        video.downloadPlaybackOnly ||
        !route.isAdmitted(_database) ||
        route.server.profileId != _profile) {
      return;
    }
    final key = (_scope(route.server), video.videoId);
    // The earlier response cannot undo newer decoder evidence.
    _inFlight.remove(key)?.cancel.cancel();
    _store(
        key,
        outcome == MusicPlayabilityOutcome.played,
        switch (outcome) {
          MusicPlayabilityOutcome.played => _playedLifetime,
          MusicPlayabilityOutcome.decoderFailure => _retryLifetime,
          MusicPlayabilityOutcome.unavailable => _failedLifetime,
        },
        fromDecoder: true);
  }

  /// A small verification window for online candidates in caller order.
  /// Duplicates share the same current probe, including across surfaces.
  Future<List<T>> filter<T>(
    Iterable<T> candidates, {
    required Video Function(T) toVideo,
    bool Function()? isCurrent,
  }) async {
    bool active() => isCurrent?.call() != false && _active;
    if (!active()) return const [];
    final Server? primary;
    try {
      final selected =
          (await _owner.getServers()).where((row) => row.inUse).firstOrNull;
      primary = ActivityInstanceRoute.primaryFor(
              _owner, InstanceActivity.music, selected) ??
          (selected == null &&
                  InstanceActivityPreferences.preference(
                              _owner, InstanceActivity.music)
                          .primaryChoice ==
                      null
              ? _testPrimary
              : null);
    } on StateError {
      return const [];
    } on DatabaseException catch (error) {
      if (error.code != DatabaseException.errDatabaseClosed) rethrow;
      return const [];
    }
    if (!active() || primary == null || !_routeIsCurrent(primary)) {
      return const [];
    }
    final connection = primary;
    _primary = connection;
    final scope = _scope(connection);
    final elapsed = Stopwatch()..start();
    final values = candidates.toList(growable: false);
    bool current() =>
        active() && _routeIsCurrent(connection) && _scope(connection) == scope;

    final attempted = <String>{};
    bool needsProbe(Video video) =>
        _admitted(video, connection) &&
        _recent((scope, video.videoId)) == null &&
        !attempted.contains(video.videoId);

    while (current() && elapsed.elapsed < _deadline) {
      if (waitingForSelectedPlayback) {
        if (!values.map(toVideo).any(needsProbe)) break;
        final remaining = _deadline - elapsed.elapsed;
        final resumed = Completer<void>();
        void changed() {
          if ((!waitingForSelectedPlayback || !current()) &&
              !resumed.isCompleted) {
            resumed.complete();
          }
        }

        final gates = Listenable.merge([MusicStartupPriority.active, changes]);
        gates.addListener(changed);
        try {
          changed();
          await resumed.future.timeout(remaining, onTimeout: () {});
        } finally {
          gates.removeListener(changed);
        }
        continue;
      }
      var needsSlot = false;
      for (final value in values) {
        if (attempted.length >= _maximumBatchProbes) break;
        final video = toVideo(value);
        final key = (scope, video.videoId);
        if (!needsProbe(video)) continue;
        if (_inFlight.containsKey(key)) {
          attempted.add(video.videoId);
        } else if (_inFlight.length < _maximumConcurrent) {
          attempted.add(video.videoId);
          _start(video, connection, key,
              () => elapsed.elapsed < _deadline && current());
        } else {
          needsSlot = true;
        }
      }
      final waiting = needsSlot
          ? _inFlight.values.map((probe) => probe.done).toList()
          : [
              for (final id in attempted)
                if (_inFlight[(scope, id)] case final probe?) probe.done,
            ];
      final remaining = _deadline - elapsed.elapsed;
      if (waiting.isEmpty || remaining <= Duration.zero) break;
      await Future.any(waiting).timeout(remaining, onTimeout: () {});
    }
    if (!current()) return const [];
    if (waitingForSelectedPlayback && values.map(toVideo).any(needsProbe)) {
      _notifyAfterStartup();
    }
    return [
      for (final value in values)
        if (isKnownPlayable(toVideo(value))) value,
    ];
  }

  Future<void> _start(
    Video video,
    Server primary,
    _Recording key,
    bool Function() current,
  ) {
    final request = _PendingProbe();
    final releaseParent =
        HttpRequestCancellation.current?.onCancel(request.cancel.cancel);
    _inFlight[key] = request;
    bool admitted() =>
        identical(_inFlight[key], request) &&
        !request.cancel.isCancelled &&
        !waitingForSelectedPlayback &&
        current();
    void recheck() {
      if (!admitted()) request.cancel.cancel();
    }

    final gates = [
      NetworkProxy.instance.changes,
      InstanceActivityPreferences.revision,
      musicHistoryPrivacyRevision,
      MusicStartupPriority.active,
    ];
    for (final gate in gates) {
      gate.addListener(recheck);
    }
    final probe = _testPreflight ?? _preflight;
    request.done = () async {
      try {
        final result = await request.cancel
            .run(
          () => MusicStartupBudget.speculate(
            () => probe(video, primary, admitted),
          ),
        )
            .timeout(
          _deadline,
          onTimeout: () {
            request.cancel.cancel();
            return null;
          },
        );
        if (admitted()) {
          _store(
            key,
            result,
            result == true
                ? _verifiedLifetime
                : result == false
                    ? _retryLifetime
                    : _unknownLifetime,
          );
        }
      } on Exception {
        if (admitted()) _store(key, null, _unknownLifetime);
      } on StateError {
        // The route or candidate was revoked while resolving this request.
      } finally {
        releaseParent?.call();
        if (identical(_inFlight[key], request)) _inFlight.remove(key);
        for (final gate in gates) {
          gate.removeListener(recheck);
        }
      }
    }();
    return request.done;
  }

  Future<bool?> _preflight(
    Video candidate,
    Server server,
    bool Function() isCurrent,
  ) async {
    final api = globals.service;
    if (!isCurrent() || api.musicSpeculationCooldown(server) != null) {
      return null;
    }
    final Video detail;
    try {
      detail = await api.getMusicRecommendationMetadata(
        candidate.videoId,
        serverOverride: server,
        isCurrent: isCurrent,
      );
    } on Object catch (error) {
      if (isUnavailableMusicVideo(error) ||
          isPrivateRecordingPlaceholder(error)) {
        return false;
      }
      if (error is Error &&
          error is! StateError &&
          error is! InvidiousServiceError) {
        rethrow;
      }
      return null;
    }
    if (!isCurrent() ||
        detail.videoId != candidate.videoId ||
        !automaticMusicCandidate(detail)) {
      return false;
    }
    return probeMusicRenditions(
      detail,
      server,
      quality: MusicStreamingQuality.forDatabase(_owner),
      isCurrent: isCurrent,
    );
  }
}

final class _PendingProbe {
  final cancel = HttpRequestCancellation();
  late final Future<void> done;
}

final class _PlayabilityChanges extends ChangeNotifier {
  _PlayabilityChanges(this._onListenersChanged);

  final VoidCallback _onListenersChanged;
  bool get observed => hasListeners;

  @override
  void addListener(VoidCallback listener) {
    super.addListener(listener);
    _onListenersChanged();
  }

  @override
  void removeListener(VoidCallback listener) {
    super.removeListener(listener);
    _onListenersChanged();
  }

  void changed() => notifyListeners();
}
