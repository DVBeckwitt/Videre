import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:sembast/sembast.dart' show DatabaseException;

import '../../globals.dart' as globals;
import '../../network/activity_instance_route.dart';
import '../../network/http_request_cancellation.dart';
import '../../network/media_companion.dart';
import '../../network/network_proxy.dart';
import '../../network/tor_browser.dart';
import '../../player/media_source.dart';
import '../../player/models/audio_stream_sources.dart';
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
import '../models/music_similar_radio_preferences.dart';
import '../models/music_track.dart';
import 'browse_music_opening.dart';
import 'music_catalog_service.dart'
    show
        isMusicGatewayAccessFailure,
        isMusicBrowseConnectionFailure,
        isMusicRateLimit;
import 'music_genre_recording.dart';
import 'music_playability_probe.dart';
import 'music_video_match.dart';

enum MusicPlayabilityOutcome { played, decoderFailure, unavailable }

enum MusicPlayabilityPreference { rejected, unknown, verifiedOpening, played }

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
typedef _Observation = ({
  bool? playable,
  bool excludedFromDiscovery,
  bool collection,
  bool metadataOnly,
  bool metadataServerError,
  DateTime until,
  int? historyRevision,
  ({MusicAudioQuality quality, DateTime at})? opening,
});

/// Ephemeral evidence for recommendation admission. Playback always resolves
/// and authorizes its own request. No stream URLs, credentials, or media are
/// saved with the evidence.
final class MusicRecommendationPlayability {
  static final _profiles =
      Expando<Map<String, MusicRecommendationPlayability>>();
  static final _testOverrides = Expando<
      ({
        MusicRecommendationPreflight? preflight,
        MusicRecommendationPreflight? decodedPreflight,
        DateTime Function()? clock,
        Server primary,
        bool respectStartupPriority,
      })>();
  static final _id = RegExp(r'^[A-Za-z0-9_-]{11}$');
  static const _maximumEvidence = 256;
  static const maximumBatchProbes = 8;
  static const maximumConcurrent = 2;
  static const _deadline = Duration(seconds: 5);
  static const _verifiedLifetime = Duration(minutes: 8);
  static const _playedLifetime = Duration(hours: 6);
  static const _failedLifetime = Duration(minutes: 15);
  static const _retryLifetime = Duration(minutes: 2);
  static const unknownLifetime = Duration(seconds: 15);
  static const _slowLifetime = Duration(seconds: 30);
  static const _openingLifetime = Duration(minutes: 2);

  static int verificationConcurrency(String? serverUrl) {
    if (NetworkProxy.instance.config.enabled ||
        serverUrl != null && TorBrowser.isOnionAddress(Uri.parse(serverUrl))) {
      return 1;
    }
    return maximumConcurrent;
  }

  factory MusicRecommendationPlayability.forProfile(
    IDbClient database,
    String profileId,
  ) {
    final injected = _testOverrides[database];
    return (_profiles[database] ??= {}).putIfAbsent(
        profileId,
        () => MusicRecommendationPlayability._(database, profileId,
            preflight: injected?.preflight,
            decodedPreflight: injected?.decodedPreflight,
            clock: injected?.clock,
            testPrimary: injected?.primary.copyWith(profileId: profileId),
            respectStartupPriority: injected?.respectStartupPriority ?? true));
  }

  @visibleForTesting
  static MusicRecommendationPlayability installForTesting(IDbClient database,
      {required MusicRecommendationPreflight? preflight,
      MusicRecommendationPreflight? decodedPreflight,
      DateTime Function()? clock,
      Server? primary,
      bool respectStartupPriority = true}) {
    _testOverrides[database] = (
      preflight: preflight,
      decodedPreflight: decodedPreflight,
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
      MusicRecommendationPreflight? decodedPreflight,
      DateTime Function()? clock,
      Server? testPrimary,
      required bool respectStartupPriority})
      : _owner = _database.forProfile(_profile),
        _testPreflight = preflight,
        _testDecodedPreflight = decodedPreflight,
        _testPrimary = testPrimary,
        _respectStartupPriority = respectStartupPriority,
        _clock = clock ?? DateTime.now;

  final IDbClient _database;
  final IDbClient _owner;
  final String _profile;
  final MusicRecommendationPreflight? _testPreflight;
  final MusicRecommendationPreflight? _testDecodedPreflight;
  final Server? _testPrimary;
  final bool _respectStartupPriority;
  bool get waitingForSelectedPlayback =>
      _respectStartupPriority && MusicStartupPriority.active.value;
  final DateTime Function() _clock;
  final _evidence = <_Recording, _Observation>{};
  final _decoderEvidence = <_Recording, _Observation>{};
  // Transfer a fresh proof from catalog matching to queue admission. Copies
  // of the metadata, other routes and later radio sessions must decode again.
  final _decodedOpenings =
      Expando<({_Scope scope, int consent, DateTime until})>();
  final _inFlight = <_Recording, _PendingProbe>{};
  final _probeClients = MusicProbeClients();
  ({_Scope scope, DateTime at})? _slowOpening;
  late final _revision = _PlayabilityChanges(_scheduleExpiry);
  Timer? _expiryTimer;
  Server? _primary;
  String? _lastCollectionAccount;
  bool _waitingToNotify = false;
  int _routeFailureRevision = 0;
  bool _routeFailureTransient = false;
  bool _routeFailureRateLimited = false;
  Duration? _routeFailureRetryAfter;

  /// Active fallback requests stop if a preflight observes a route-wide
  /// failure. An inconclusive sample from one recording leaves this unchanged.
  int get routeFailureRevision => _routeFailureRevision;
  bool get routeFailureTransient => _routeFailureTransient;
  bool get routeFailureRateLimited => _routeFailureRateLimited;
  Duration? get routeFailureRetryAfter => _routeFailureRetryAfter;

  void _recordRouteFailure(Server server,
      {required bool transient,
      bool rateLimited = false,
      Duration? retryAfter}) {
    final cooldown = globals.service.musicSpeculationCooldown(server);
    _routeFailureRetryAfter =
        retryAfter != null && retryAfter > (cooldown ?? Duration.zero)
            ? retryAfter
            : cooldown;
    _routeFailureTransient = transient && _routeFailureRetryAfter == null;
    _routeFailureRateLimited = rateLimited;
    _routeFailureRevision++;
  }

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

  /// Metadata may appear in Discover before a media opening is confirmed.
  /// This does not grant playback evidence to queues or other surfaces.
  bool canPreviewDiscovery(Video candidate, Server server) =>
      discoveryCandidates([candidate], previewOn: server, toVideo: (v) => v)
          .isNotEmpty;

  /// Filter one synchronous snapshot. A null [previewOn] restores ranking
  /// inputs only, including rows whose playback evidence may change later.
  List<T> discoveryCandidates<T>(Iterable<T> candidates,
      {required Server? previewOn,
      required Video Function(T) toVideo,
      Iterable<T> familiar = const []}) {
    if (previewOn != null &&
        (!_active || (_testPrimary == null && !_routeIsCurrent(previewOn)))) {
      return <T>[];
    }
    final primary = _primary;
    final sameRoute = primary != null && primary == previewOn;
    final previewScope = previewOn == null ? null : _scope(previewOn);
    final collectionScope = previewOn != null && previewScope != null
        ? (previewOn, previewScope)
        : _collectionScope;
    final current = primary != null &&
        ((sameRoute && _testPrimary == null) || _routeIsCurrent(primary));
    final scope = !current
        ? null
        : sameRoute
            ? previewScope
            : _scope(primary);

    // A visible, played copy can stand for a weaker upload of the same
    // recording. Rebuild the index on each call so privacy and expiry apply.
    final played = <(String, String), List<(Video, MusicVideoRecording)>>{};
    if (scope != null && primary != null) {
      for (final item in familiar) {
        final copy = toVideo(item);
        if (_preference((scope, copy.videoId)) !=
                MusicPlayabilityPreference.played ||
            _isCollectionUpload(copy, (primary, scope))) {
          continue;
        }
        final other = _versionIdentity(copy, primary);
        if (other != null) {
          (played[_recordingKey(other)] ??= []).add((copy, other));
        }
      }
    }

    return candidates.where((item) {
      final video = toVideo(item);
      if (_isCollectionUpload(video, collectionScope)) return false;
      if (previewOn != null && previewScope != null) {
        if (!_admitted(video, previewOn)) return false;
        // Taps may have failed on the preview route before _primary was set.
        final observation = _recent((previewScope, video.videoId));
        if (observation?.excludedFromDiscovery == true) return false;
        if (primary == null || (current && sameRoute)) {
          if (observation?.playable == false) return false;
        } else if (scope != null &&
            _admitted(video, primary) &&
            _recent((scope, video.videoId))?.playable == false) {
          return false;
        }
      }
      if (played.isEmpty || primary == null || scope == null) return true;
      final recording = _versionIdentity(video, primary);
      if (recording == null) return true;
      final matches = played[_recordingKey(recording)];
      return matches == null ||
          _preference((scope, video.videoId)) ==
              MusicPlayabilityPreference.played ||
          !matches.any(
              (copy) => _sameRecording(video, recording, copy.$1, copy.$2));
    }).toList(growable: false);
  }

  bool excludedFromDiscovery(Video song) {
    final scope = _collectionScope;
    return _isCollectionUpload(song, scope) ||
        scope != null &&
            _boundTo(song, scope.$1) &&
            _recent((scope.$2, song.videoId))?.excludedFromDiscovery == true;
  }

  (Server, _Scope)? get _collectionScope {
    final primary = _primary;
    if (primary != null && _routeIsCurrent(primary)) {
      return (primary, _scope(primary));
    }
    // Selected playback can supply details before Discover has checked a row.
    final account = _lastCollectionAccount;
    if (account == null || !_active) return null;
    final route = _owner.getAccount(account);
    return route != null && _routeIsCurrent(route)
        ? (route, _scope(route))
        : null;
  }

  // Decoder success can supersede an opening check for playback, but its
  // full metadata may still disqualify a playlist snippet from a genre.
  bool _isCollectionUpload(Video candidate, (Server, _Scope)? scope) {
    if (isGenreRecordingCollection(candidate)) return true;
    return scope != null &&
        _knownCollection((scope.$2, candidate.videoId)) &&
        _boundTo(candidate, scope.$1);
  }

  bool _knownCollection(_Recording key) {
    final response = _evidence[key];
    if (response != null &&
        response.collection &&
        _clock().isBefore(response.until)) {
      return true;
    }
    return _decoderEvidence[key]?.collection == true &&
        _recent(key)?.historyRevision != null;
  }

  bool isCollectionUpload(Video candidate) =>
      _isCollectionUpload(candidate, _collectionScope);

  Iterable<MusicTrack> genreSingles(Iterable<MusicTrack> tracks) sync* {
    late final scope = _collectionScope;
    for (final song in tracks) {
      if (!_isCollectionUpload(song.toVideo(), scope)) yield song;
    }
  }

  List<MusicTrack> individualGenreSongs(Iterable<MusicTrack> tracks) =>
      genreSingles(tracks).toList();

  bool isKnownPlayable(Video candidate) => _known(candidate)?.playable == true;

  /// Never create evidence during playback. A hint can only promote a
  /// rendition advertised again on this exact admitted Music connection.
  static MusicOpeningAdvice? openingAdviceForPlayback(
      IDbClient database, Video video, Server server) {
    final profile = _profiles[database]?[database.profileId];
    if (profile == null ||
        profile._primary == null ||
        !profile._routeIsCurrent(server) ||
        !profile._admitted(video, server)) {
      return null;
    }
    return profile._openingAdvice(server, video.videoId);
  }

  MusicOpeningAdvice? _openingAdvice(Server server, String videoId) {
    final scope = _scope(server);
    if (scope.quality != MusicStreamingQuality.auto) return null;
    final now = _clock();
    bool fresh(DateTime at, Duration lifetime) =>
        !now.isBefore(at) && now.difference(at) < lifetime;
    final opening = _recent((scope, videoId))?.opening;
    final slow = _slowOpening;
    return (
      verified: opening != null && fresh(opening.at, _openingLifetime)
          ? opening.quality
          : null,
      slow:
          slow != null && slow.scope == scope && fresh(slow.at, _slowLifetime),
    );
  }

  bool isKnownUnplayable(Video candidate) =>
      _known(candidate)?.playable == false;

  bool hasInconclusiveEvidence(Video candidate) {
    final observation = _known(candidate, discovery: true);
    return observation != null && observation.playable == null;
  }

  Duration? remainingMetadataBackoff(Video candidate) {
    final observation = _known(candidate, discovery: true);
    if (observation == null || !observation.metadataServerError) return null;
    final remaining = observation.until.difference(_clock());
    return remaining > Duration.zero ? remaining : null;
  }

  /// Project only the currently admitted copies. Apply eligibility (including
  /// feedback and account visibility) before comparing equivalent recordings.
  List<T> knownPlayable<T>(
    Iterable<T> candidates, {
    required Video Function(T) toVideo,
    bool preferEquivalentVersions = false,
  }) {
    // One synchronous projection shares the same account, proxy and quality.
    // Check again on the next update, including after every probe completion.
    final primary = _primary;
    if (primary == null || !_routeIsCurrent(primary)) return <T>[];
    final scope = _scope(primary);
    if (preferEquivalentVersions) {
      return _preferredVersions(
          candidates.toList(growable: false), toVideo, primary, scope,
          onlyPlayable: true);
    }
    return candidates.where((value) {
      final video = toVideo(value);
      return _admitted(video, primary) &&
          _recent((scope, video.videoId))?.playable == true;
    }).toList();
  }

  /// Retain the caller's order and unused candidates for a future check.
  /// A preferred copy occupies the first eligible slot of its recording.
  List<T> preferKnownCopies<T>(Iterable<T> candidates,
      {required Video Function(T) toVideo}) {
    final primary = _primary;
    final supplied = candidates.toList(growable: false);
    return primary != null && _routeIsCurrent(primary)
        ? _preferredVersions(supplied, toVideo, primary, _scope(primary))
        : supplied;
  }

  _Observation? _known(Video candidate, {bool discovery = false}) {
    final primary = _primary;
    if (primary == null ||
        !_routeIsCurrent(primary) ||
        !_admitted(candidate, primary)) {
      return null;
    }
    return _recent((_scope(primary), candidate.videoId), discovery: discovery);
  }

  /// Caller has already established recording identity and admitted the route.
  MusicPlayabilityPreference preferenceFor(
      Video candidate, BackendPlayback route) {
    if (!_active ||
        !route.isAdmitted(_database) ||
        !_admitted(candidate, route.server)) {
      return MusicPlayabilityPreference.unknown;
    }
    return _preference((_scope(route.server), candidate.videoId));
  }

  bool hasConfirmedPlayback(Video candidate) =>
      _classify(_known(candidate)) == MusicPlayabilityPreference.played;

  MusicPlayabilityPreference _preference(_Recording key) =>
      _classify(_recent(key));

  MusicPlayabilityPreference _classify(_Observation? observation) {
    return switch (observation?.playable) {
      false => MusicPlayabilityPreference.rejected,
      true when observation?.historyRevision != null =>
        MusicPlayabilityPreference.played,
      true => MusicPlayabilityPreference.verifiedOpening,
      null => MusicPlayabilityPreference.unknown,
    };
  }

  /// Verify the prepared upload's exact renditions on their admitted route.
  /// A catalog preview may have played through a different media origin.
  Future<bool> verifyPreparedOpening(Video video, BackendPlayback route,
          {required bool Function() isCurrent}) =>
      _verifyOpening(video, route,
          isCurrent: isCurrent, probe: _testPreflight ?? _probePrepared);

  /// A fresh audio frame from the same admitted upload is required for each
  /// externally suggested radio track, even if its metadata was seen before.
  Future<Video?> prepareDecodedOpening(Video video, BackendPlayback route,
      {required bool Function() isCurrent}) async {
    final scope = _scope(route.server);
    final consent = MusicSimilarRadioPreferences.revision.value;
    bool current() =>
        isCurrent() &&
        _active &&
        MusicSimilarRadioPreferences.revision.value == consent &&
        route.isAdmitted(_database) &&
        _admitted(video, route.server) &&
        _scope(route.server) == scope;
    if (!current()) return null;
    final receipt = _decodedOpenings[video];
    _decodedOpenings[video] = null;
    if (receipt != null &&
        receipt.scope == scope &&
        receipt.consent == consent &&
        receipt.until.isAfter(_clock()) &&
        _preference((scope, video.videoId)) !=
            MusicPlayabilityPreference.rejected) {
      return video;
    }
    String? decodedUrl;
    final verified = await _verifyOpening(video, route,
        isCurrent: current,
        probe: _testDecodedPreflight ??
            (upload, server, current) => _probePrepared(upload, server, current,
                onDecodedRendition: (url) => decodedUrl = url));
    if (!verified || !current()) return null;
    var prepared = video;
    if (_testDecodedPreflight == null) {
      if (decodedUrl == null) return null;
      bool matches(String url) =>
          proxiedPlaybackMediaUrl(url, route.server) == decodedUrl;
      prepared = video.copyWith(
        adaptiveFormats:
            video.adaptiveFormats?.where((f) => matches(f.url)).toList() ??
                const [],
        formatStreams:
            video.formatStreams?.where((f) => matches(f.url)).toList() ??
                const [],
        hlsUrl: null,
        dashUrl: null,
      );
    }
    _decodedOpenings[prepared] = (
      scope: scope,
      consent: consent,
      until: _clock().add(const Duration(seconds: 30))
    );
    return prepared;
  }

  Future<bool> _verifyOpening(Video video, BackendPlayback route,
      {required bool Function() isCurrent,
      required MusicRecommendationPreflight probe}) async {
    final server = route.server;
    final scope = _scope(server);
    final key = (scope, video.videoId);
    bool admitted() =>
        isCurrent() &&
        _active &&
        route.isAdmitted(_database) &&
        _admitted(video, server) &&
        _scope(server) == scope;
    if (waitingForSelectedPlayback) {
      await MusicStartupPriority.waitForBackground(checkCurrent: () async {
        if (!admitted()) throw const HttpRequestCancelled();
      });
    }
    final elapsed = Stopwatch()..start();
    while (admitted() && elapsed.elapsed < _deadline) {
      if (_preference(key) == MusicPlayabilityPreference.rejected) return false;
      final pending = _inFlight[key];
      if (pending != null) {
        await pending.done;
      } else if (_inFlight.length < maximumConcurrent) {
        bool? verified;
        await _start(video, server, key, admitted,
            preparedProbe: (upload, destination, current) async {
          final result = await probe(upload, destination, current);
          verified = current() ? result : null;
          return verified;
        });
        return admitted() && verified == true;
      } else {
        await Future.any(_inFlight.values.map((request) => request.done));
      }
    }
    return false;
  }

  /// Pick only among uploads already verified as versions of one recording.
  /// A current decoder or byte observation avoids another opening request.
  Future<T?> pickPreferred<T>(
    Iterable<T> candidates, {
    required Video Function(T) toVideo,
    required bool Function() isCurrent,
    bool retryFailedProbes = false,
    int? maximumUnknownProbes,
    bool stopAfterFirstPlayable = false,
    void Function(String)? onProbeConsidered,
  }) async {
    if (!isCurrent() || !_active) return null;
    final primary = await _resolvePrimary();
    if (!isCurrent() || primary == null || !_routeIsCurrent(primary)) {
      return null;
    }
    _primary = primary;
    final scope = _scope(primary);
    final unknown = <T>[];
    T? verified;
    for (final candidate in candidates) {
      final video = toVideo(candidate);
      if (!_admitted(video, primary)) continue;
      final key = (scope, video.videoId);
      if (retryFailedProbes &&
          _evidence[key]?.playable != true &&
          _evidence[key]?.metadataOnly != true) {
        _evidence.remove(key);
      }
      switch (_preference(key)) {
        case MusicPlayabilityPreference.played:
          return candidate;
        case MusicPlayabilityPreference.verifiedOpening:
          verified ??= candidate;
        case MusicPlayabilityPreference.unknown:
          unknown.add(candidate);
        case MusicPlayabilityPreference.rejected:
          break;
      }
    }
    if (verified != null || unknown.isEmpty || maximumUnknownProbes == 0) {
      return verified;
    }
    final pending = maximumUnknownProbes == null
        ? unknown
        : unknown
            .where((candidate) =>
                _recent((scope, toVideo(candidate).videoId)) == null)
            .take(maximumUnknownProbes);
    final playable = await filter(pending,
        toVideo: toVideo,
        stopAfterFirstPlayable: stopAfterFirstPlayable,
        onProbeConsidered: onProbeConsidered,
        isCurrent: () =>
            isCurrent() &&
            _routeIsCurrent(primary) &&
            _scope(primary) == scope);
    return playable.firstOrNull;
  }

  @visibleForTesting
  bool? exactEvidenceForTesting(String videoId, Server server) =>
      _recent((_scope(server), videoId))?.playable;

  _Observation? _recent(_Recording key, {bool discovery = false}) {
    final now = _clock();
    final decoder = _decoderEvidence[key];
    if (decoder != null &&
        !_owner.musicHistoryRecordingPaused &&
        decoder.historyRevision == musicHistoryPrivacyRevision.value &&
        now.isBefore(decoder.until)) {
      return decoder;
    }
    final observation = _evidence[key];
    // Only discovery reuses a metadata timeout. A collection verdict remains separate.
    return observation != null &&
            (!observation.metadataOnly ||
                discovery && !observation.collection) &&
            now.isBefore(observation.until)
        ? observation
        : null;
  }

  void _store(Server server, _Recording key, bool? playable, Duration lifetime,
      {bool fromDecoder = false,
      DateTime? observedAt,
      MusicAudioQuality? opening,
      bool? collection,
      bool metadataOnly = false,
      bool metadataServerError = false,
      bool excludedFromDiscovery = false}) {
    final wasPlayable = _recent(key)?.playable == true;
    final wasCollection = _knownCollection(key);
    if (collection == true &&
        server.accountId != _lastCollectionAccount &&
        _routeIsCurrent(server)) {
      _lastCollectionAccount = server.accountId;
    }
    final now = _clock();
    final until = (observedAt ?? now).add(lifetime);
    if (!until.isAfter(now)) return;
    final observations = fromDecoder ? _decoderEvidence : _evidence;
    // A failed exact decoder contradicts any older opening check. Successful
    // openings remain independently useful when listening history is paused.
    if (fromDecoder && playable == false) _evidence.remove(key);
    observations
      ..remove(key)
      ..removeWhere((_, row) => !now.isBefore(row.until));
    observations[key] = (
      playable: playable,
      excludedFromDiscovery: excludedFromDiscovery,
      collection: collection ?? wasCollection,
      metadataOnly: metadataOnly,
      metadataServerError: metadataServerError,
      until: until,
      historyRevision: fromDecoder ? musicHistoryPrivacyRevision.value : null,
      opening: playable == true && opening != null
          ? (quality: opening, at: now)
          : null,
    );
    if (observations.length > _maximumEvidence) {
      observations.remove(observations.keys.first);
    }
    if ((playable != true && wasPlayable) ||
        collection != null && collection != wasCollection ||
        fromDecoder) {
      _revision.changed();
    }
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
    if ((_primary == null || outcome == MusicPlayabilityOutcome.played) &&
        _primary != route.server &&
        !route.isInstanceFallback &&
        !route.manualSelection &&
        route.activityRoute?.isPlaybackChoice != true &&
        _routeIsCurrent(route.server)) {
      _primary = route.server;
    }
    final key = (_scope(route.server), video.videoId);
    // The earlier response cannot undo newer decoder evidence.
    _inFlight.remove(key)?.cancel.cancel();
    _store(
        route.server,
        key,
        outcome == MusicPlayabilityOutcome.played,
        switch (outcome) {
          MusicPlayabilityOutcome.played => _playedLifetime,
          MusicPlayabilityOutcome.decoderFailure => _retryLifetime,
          MusicPlayabilityOutcome.unavailable => _failedLifetime,
        },
        collection: isGenreRecordingCollection(video) ? true : null,
        fromDecoder: true);
  }

  /// A small verification window for online candidates in caller order.
  /// Duplicates share the same current probe, including across surfaces.
  /// [onProbeConsidered] reports IDs whose probe starts or is already running.
  /// [stopAfterFirstPlayable] is for interchangeable copies of one recording.
  Future<List<T>> filter<T>(
    Iterable<T> candidates, {
    required Video Function(T) toVideo,
    bool discovery = false,
    bool Function()? isCurrent,
    bool preferEquivalentVersions = false,
    bool stopAfterFirstPlayable = false,
    void Function(String)? onProbeConsidered,
    VoidCallback? onMetadataServerError,
    void Function(bool incomplete)? onMetadataResult,
    void Function(List<T>)? onProgress,
  }) async {
    bool active() => isCurrent?.call() != false && _active;
    if (!active()) return const [];
    final primary = await _resolvePrimary();
    if (!active() || primary == null || !_routeIsCurrent(primary)) {
      return const [];
    }
    final connection = primary;
    _primary = connection;
    final scope = _scope(connection);
    final elapsed = Stopwatch()..start();
    final supplied = candidates.toList(growable: false);
    final values = preferEquivalentVersions
        ? _preferredVersions(supplied, toVideo, connection, scope)
        : supplied;
    bool current() =>
        active() && _routeIsCurrent(connection) && _scope(connection) == scope;

    final attempted = <String>{};
    final started =
        stopAfterFirstPlayable || discovery ? <_PendingProbe>[] : null;
    final monitored = onMetadataServerError == null && onMetadataResult == null
        ? null
        : <_PendingProbe>[];
    final parent = HttpRequestCancellation.current;
    final routeRevision = _routeFailureRevision;
    DateTime? finishedAt;
    var waitedForAdmission = false;
    bool awaitingResult() =>
        finishedAt == null &&
        parent?.isCancelled != true &&
        elapsed.elapsed < _deadline &&
        current();
    void rememberMetadataTimeout(_Recording key) {
      if (waitedForAdmission ||
          parent?.isCancelled == true ||
          routeRevision != _routeFailureRevision ||
          !current()) {
        return;
      }
      // A shelf can schedule its one retry as soon as the filter returns.
      _store(connection, key, null, unknownLifetime,
          observedAt: finishedAt,
          metadataOnly: true,
          metadataServerError: true);
    }

    bool needsProbe(Video video) =>
        _admitted(video, connection) &&
        (!discovery || !_knownCollection((scope, video.videoId))) &&
        _recent((scope, video.videoId), discovery: discovery) == null &&
        !attempted.contains(video.videoId);

    List<T> playable() => knownPlayable(supplied,
        toVideo: toVideo, preferEquivalentVersions: preferEquivalentVersions);
    List<T> lastPublished = [];
    void publish() {
      if (onProgress == null) return;
      final ready = playable();
      if (listEquals(ready, lastPublished)) return;
      lastPublished = ready;
      onProgress(ready);
    }

    while (current() && elapsed.elapsed < _deadline) {
      publish();
      if (stopAfterFirstPlayable && started != null && playable().isNotEmpty) {
        // Preserve the original ranking and backup when both responses
        // are already queued in this event turn.
        if (started.any(_inFlight.containsValue)) {
          await Future<void>.delayed(Duration.zero);
        }
        // Another surface may have joined a probe we started.
        for (final probe in started) {
          if (_inFlight.containsValue(probe)) probe.cancelIfUnshared();
        }
        break;
      }
      if (waitingForSelectedPlayback) {
        if (!values.map(toVideo).any(needsProbe)) break;
        waitedForAdmission = true;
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
        if (attempted.length >= maximumBatchProbes) break;
        final video = toVideo(value);
        final key = (scope, video.videoId);
        if (!needsProbe(video)) continue;
        if (_inFlight[key] case final pending?) {
          // Neither lookup can supply this opening. Wait for its slot.
          if (pending.cancel.isCancelled ||
              !discovery && pending.metadataOnly) {
            needsSlot = true;
            continue;
          }
          monitored?.add(pending);
          pending.waiters?.add((
            discovery: discovery,
            current: () => awaitingResult() && _admitted(video, connection)
          ));
          attempted.add(video.videoId);
          onProbeConsidered?.call(video.videoId);
        } else if (_inFlight.length < maximumConcurrent) {
          attempted.add(video.videoId);
          _start(video, connection, key, awaitingResult,
              discovery: discovery,
              onMetadataTimeout:
                  discovery ? () => rememberMetadataTimeout(key) : null);
          if (_inFlight[key] case final probe?) {
            started?.add(probe);
            monitored?.add(probe);
          }
          onProbeConsidered?.call(video.videoId);
        } else {
          needsSlot = true;
        }
      }
      if (needsSlot) waitedForAdmission = true;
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
    if (elapsed.elapsed >= _deadline &&
        started?.any(
                (probe) => probe.deferredRevision == _routeFailureRevision) ==
            true &&
        parent?.isCancelled != true &&
        !waitingForSelectedPlayback &&
        current()) {
      _recordRouteFailure(connection, transient: true);
    }
    finishedAt = _clock();
    if (!current()) return const [];
    final expiredDuringProbe =
        !waitedForAdmission && elapsed.elapsed >= _deadline;
    if (monitored != null) {
      for (final probe in monitored) {
        onMetadataResult
            ?.call(probe.metadataFailure == _MetadataFailure.incomplete);
      }
      if (monitored.any((probe) =>
          probe.metadataFailure != null ||
          probe.awaitingMetadata && expiredDuringProbe)) {
        onMetadataServerError?.call();
      }
    }
    if (waitingForSelectedPlayback && values.map(toVideo).any(needsProbe)) {
      _notifyAfterStartup();
    }
    publish();
    return playable();
  }

  MusicVideoRecording? _versionIdentity(Video video, Server server) =>
      video.canRoutePublicly &&
              video.musicMetadata?.versionOrigin?.manual != true &&
              _admitted(video, server)
          ? MusicVideoRecording.fromSong(video)
          : null;

  (String, String) _recordingKey(MusicVideoRecording recording) =>
      (recording.title.toLowerCase(), recording.artist.toLowerCase());

  bool _sameRecording(Video first, MusicVideoRecording firstRecording,
          Video second, MusicVideoRecording secondRecording) =>
      _recordingKey(firstRecording) == _recordingKey(secondRecording) &&
      firstRecording.matchAudio(second, fullMetadata: true) ==
          AudioUploadMatch.preferred &&
      secondRecording.matchAudio(first, fullMetadata: true) ==
          AudioUploadMatch.preferred;

  // A representative occupies the group's first slot. Every pair must match
  // so an unknown edition or a nearby duration cannot join distinct releases.
  List<T> _preferredVersions<T>(
      List<T> values, Video Function(T) toVideo, Server server, _Scope scope,
      {bool onlyPlayable = false}) {
    final videos = values.map(toVideo).toList(growable: false);
    final evidence = [
      for (final video in videos)
        _admitted(video, server)
            ? _preference((scope, video.videoId))
            : MusicPlayabilityPreference.rejected,
    ];
    bool verified(MusicPlayabilityPreference value) =>
        value.index >= MusicPlayabilityPreference.verifiedOpening.index;
    if (!evidence.any(verified)) return onlyPlayable ? <T>[] : values;
    final recordings = <int, MusicVideoRecording>{};
    final buckets = <(String, String), List<List<int>>>{};
    for (final (index, video) in videos.indexed) {
      final recording = _versionIdentity(video, server);
      if (recording == null) continue;
      recordings[index] = recording;
      final versions = buckets.putIfAbsent(_recordingKey(recording), () => []);
      final group = versions
          .where((indices) => indices.every((other) => _sameRecording(
              video, recording, videos[other], recordings[other]!)))
          .firstOrNull;
      if (group == null) {
        versions.add([index]);
      } else {
        group.add(index);
      }
    }
    final chosen = List<int?>.generate(values.length, (index) => index);
    for (final group in buckets.values.expand((groups) => groups)) {
      if (group.length == 1) continue;
      var best = group.first;
      for (final index in group.skip(1)) {
        if (evidence[index].index > evidence[best].index) best = index;
      }
      if (verified(evidence[best])) {
        chosen[group.first] = best;
        for (final index in group.skip(1)) {
          chosen[index] = null;
        }
      }
    }
    return [
      for (final index in chosen)
        if (index != null && (!onlyPlayable || verified(evidence[index])))
          values[index],
    ];
  }

  Future<Server?> _resolvePrimary() async {
    try {
      final selected =
          (await _owner.getServers()).where((row) => row.inUse).firstOrNull;
      return ActivityInstanceRoute.primaryFor(
              _owner, InstanceActivity.music, selected) ??
          (selected == null &&
                  InstanceActivityPreferences.preference(
                              _owner, InstanceActivity.music)
                          .primaryChoice ==
                      null
              ? _testPrimary
              : null);
    } on StateError {
      return null;
    } on DatabaseException catch (error) {
      if (error.code != DatabaseException.errDatabaseClosed) rethrow;
      return null;
    }
  }

  Future<void> _start(
    Video video,
    Server primary,
    _Recording key,
    bool Function() current, {
    MusicRecommendationPreflight? preparedProbe,
    VoidCallback? onMetadataTimeout,
    bool discovery = false,
  }) {
    // A prepared opening is tied to the caller's specific rendition and
    // authorization. Only ordinary catalog probes can outlive their owner.
    final request =
        _PendingProbe(shareable: preparedProbe == null, discovery: discovery);
    final releaseParent =
        HttpRequestCancellation.current?.onCancel(request.cancelIfUnshared);
    _inFlight[key] = request;
    bool admitted() =>
        identical(_inFlight[key], request) &&
        !request.cancel.isCancelled &&
        !waitingForSelectedPlayback &&
        (current() || request.hasWaiters());
    void recheck() {
      if (!admitted()) request.cancel.cancel();
    }

    final gates = [
      NetworkProxy.instance.changes,
      InstanceActivityPreferences.revision,
      musicHistoryPrivacyRevision,
      MusicSimilarRadioPreferences.revision,
      MusicStartupPriority.active,
    ];
    for (final gate in gates) {
      gate.addListener(recheck);
    }
    MusicAudioQuality? opening;
    var excluded = false;
    // Prepared openings may contain only queue metadata. A successful byte
    // check cannot clear an earlier collection verdict for this upload.
    request.collection =
        preparedProbe != null && isGenreRecordingCollection(video)
            ? true
            : null;
    final probe = preparedProbe ?? _testPreflight;
    request.done = () async {
      try {
        final result = await request.cancel
            .run(
          () => MusicStartupBudget.speculate(
            () => probe != null
                ? probe(video, primary, admitted)
                : _preflight(
                    video,
                    primary,
                    admitted,
                    (quality) => opening = quality,
                    discovery ? () => excluded = true : null,
                    request),
          ),
        )
            .timeout(
          _deadline,
          onTimeout: () {
            final timedOut = request.awaitingMetadata;
            if (timedOut) request.metadataFailure = _MetadataFailure.server;
            request.finishMetadata();
            if (timedOut &&
                identical(_inFlight[key], request) &&
                request.waiters?.isEmpty == true &&
                !waitingForSelectedPlayback) {
              onMetadataTimeout?.call();
            }
            request.cancel.cancel();
            return null;
          },
        );
        if (admitted() && (preparedProbe == null || result == true)) {
          _store(
            primary,
            key,
            result,
            result == true || request.metadataOnly
                ? _verifiedLifetime
                : result == false
                    ? _retryLifetime
                    : unknownLifetime,
            opening: opening,
            excludedFromDiscovery: excluded,
            collection: request.collection,
            metadataOnly: request.metadataOnly,
            metadataServerError:
                request.metadataFailure != null && result == null,
          );
        }
      } on Exception {
        if (admitted() && preparedProbe == null) {
          _store(primary, key, null, unknownLifetime,
              collection: request.collection);
        }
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
    void Function(MusicAudioQuality) onAudioOpening,
    void Function()? excludeFromDiscovery,
    _PendingProbe request,
  ) async {
    final api = globals.service;
    if (!isCurrent()) return null;
    if (api.musicSpeculationCooldown(server) != null) {
      _recordRouteFailure(server, transient: false);
      return null;
    }
    final Video detail;
    request.readingMetadata = true;
    try {
      detail = await api.getMusicRecommendationMetadata(
        candidate.videoId,
        serverOverride: server,
        isCurrent: isCurrent,
      );
    } on Object catch (error) {
      if (!isCurrent()) return null;
      if (error is TimeoutException) {
        request.metadataFailure = _MetadataFailure.server;
        return null;
      }
      final instance = error is InvidiousServiceError ? error : null;
      final blocked = instance?.blocksFurtherFeedRequests == true ||
          isMusicGatewayAccessFailure(error);
      if (blocked || isMusicBrowseConnectionFailure(error)) {
        final transient = !blocked && instance?.retryAfter == null;
        // A transient verdict retires the other read. Let a refusal win
        // before that read opens media or the genre schedules a retry.
        if (transient && request.discovery) {
          request.readingMetadata = false;
          final scope = _scope(server);
          final peer = _inFlight.entries
              .where((entry) =>
                  entry.key.$1 == scope &&
                  entry.value.discovery &&
                  entry.value.awaitingMetadata)
              .firstOrNull
              ?.value;
          if (peer != null) {
            request.deferredRevision = _routeFailureRevision;
            peer.afterMetadata = () {
              if (_routeFailureRevision == request.deferredRevision &&
                  isCurrent()) {
                _recordRouteFailure(server, transient: true);
              }
            };
            await peer.done;
            return null;
          }
        }
        _recordRouteFailure(server,
            rateLimited: isMusicRateLimit(error),
            transient: transient,
            retryAfter: instance?.retryAfter);
        return null;
      }
      if (isUnavailableMusicVideo(error) ||
          isPrivateRecordingPlaceholder(error)) {
        return false;
      }
      // A single unexplained 500 is inconclusive for this recording. Let
      // a list detect a run of them without blocking unrelated requests.
      if (instance != null &&
          instance.statusCode == 500 &&
          !instance.isGatewayResponse &&
          !instance.responseWasHtml) {
        request.metadataFailure = _MetadataFailure.server;
      }
      if (error is Error &&
          error is! StateError &&
          error is! InvidiousServiceError) {
        rethrow;
      }
      return null;
    } finally {
      request.finishMetadata();
    }
    if (!isCurrent() || detail.videoId != candidate.videoId) return false;
    if (!automaticMusicCandidate(detail)) {
      if (hasIncompleteMusicMetadata(detail)) {
        request.metadataFailure = _MetadataFailure.incomplete;
        return null;
      }
      return false;
    }
    request.collection = isGenreRecordingCollection(detail);
    // Search may omit the category or shorten the description. A conflict
    // removes the card without reporting an audio or decoder failure.
    if (excludeFromDiscovery != null) {
      if (request.collection == true &&
          !request.hasWaiters(ordinaryOnly: true)) {
        request.metadataOnly = true;
        return null;
      }
      final genre = detail.genre?.trim().toLowerCase();
      if ((genre != null && genre.isNotEmpty && genre != 'music') ||
          _owner.getAllFilters().any((filter) => filter.filterVideo(detail))) {
        excludeFromDiscovery();
        return null;
      }
    }
    return _probePrepared(detail, server, isCurrent,
        onAudioOpening: onAudioOpening,
        clients: _probeClients.forScope(_scope(server)));
  }

  Future<bool?> _probePrepared(
      Video detail, Server server, bool Function() isCurrent,
      {void Function(String url)? onDecodedRendition,
      void Function(MusicAudioQuality)? onAudioOpening,
      MusicProbeRoute? clients}) {
    var rateLimited = false;
    return probeMusicRenditions(
      detail,
      server,
      quality: MusicStreamingQuality.forDatabase(_owner),
      isCurrent: isCurrent,
      onDecodedRendition: onDecodedRendition,
      sharedOpening: clients == null
          ? null
          : (url) => BrowseMusicOpening.instance.verification(
              globals.service
                  .musicOpeningSource(detail.videoId, response: detail),
              url),
      advice: clients == null ? null : _openingAdvice(server, detail.videoId),
      onAudioOpening: onAudioOpening,
      onSlowOpening: clients == null
          ? null
          : () {
              if (isCurrent()) {
                _slowOpening = (scope: _scope(server), at: _clock());
              }
            },
      clients: clients,
      onInstanceRetryAfter: (status, header) {
        // Keep the instance's delay across Discover refreshes. A companion
        // response cannot reach this callback.
        if (!isCurrent()) return;
        rateLimited = status == 429;
        final api = globals.service;
        final delay = api.retryAfterDelay(header) ??
            (status == 429 ? const Duration(seconds: 30) : null);
        if (delay != null && delay > Duration.zero) {
          api.rememberMusicMediaCooldown(server, delay);
        }
      },
      onRouteFailureReason: (transient) {
        if (isCurrent()) {
          _recordRouteFailure(server,
              transient: transient, rateLimited: rateLimited);
        }
      },
    );
  }
}

enum _MetadataFailure { server, incomplete }

final class _PendingProbe {
  _PendingProbe({required bool shareable, required this.discovery})
      : waiters = shareable ? [] : null;

  final cancel = HttpRequestCancellation();
  final bool discovery;
  _MetadataFailure? metadataFailure;
  bool readingMetadata = false;
  int? deferredRevision;
  VoidCallback? afterMetadata;
  bool get awaitingMetadata => readingMetadata && !cancel.isCancelled;
  bool? collection;
  bool metadataOnly = false;
  final List<({bool discovery, bool Function() current})>? waiters;
  late final Future<void> done;

  void finishMetadata() {
    readingMetadata = false;
    afterMetadata?.call();
    afterMetadata = null;
  }

  bool hasWaiters({bool ordinaryOnly = false}) =>
      waiters?.any((waiter) =>
          (!ordinaryOnly || !waiter.discovery) && waiter.current()) ==
      true;

  void cancelIfUnshared() {
    if (!hasWaiters()) cancel.cancel();
  }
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
