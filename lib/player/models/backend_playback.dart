import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:crypto/crypto.dart';
import 'package:flutter/foundation.dart';

import '../../network/activity_instance_route.dart';
import '../../network/media_companion.dart';
import '../../network/native_proxy_http_client.dart';
import '../../network/network_proxy.dart';
import '../../settings/models/db/server.dart';
import '../../settings/models/errors/invidious_service_error.dart';
import '../../utils/interfaces/db.dart';
import '../../videos/models/db/progress.dart' show musicHistoryPrivacyRevision;
import 'playback_instance_fallback.dart';
import 'playback_reliability.dart';

/// A classified transport failure, without URLs, cookies or native messages.
class BackendPlaybackFailure implements Exception {
  const BackendPlaybackFailure();
}

bool isUnavailableBackend(InvidiousServiceError error) {
  if (error.statusCode != 500 || error.responseWasHtml) return false;
  final code =
      error.errorCode?.trim().replaceAll(RegExp(r'\s+'), ' ').toLowerCase();
  // An explicit Companion message can identify a backend condition even with
  // HTTP 500, which would otherwise be an unclassified server error.
  // Match complete structured messages. Arbitrary 500s keep their error path,
  // and BackendPlayback still requires automatic fallback.
  return const {
    'this backend is still starting and not yet available. '
        'please wait for a short time or use another backend.',
    'this backend is blocked by youtube. please wait '
        'until it has refreshed itself or switch to another backend.',
  }.contains(code);
}

bool isRetryablePlaybackConnectionFailure(Object error) =>
    error is TimeoutException ||
    error is NativeConnectionFailure ||
    error is SocketException && error.osError != null;

bool isBackendRetryable(Object error) =>
    error is BackendPlaybackFailure ||
    isRetryablePlaybackConnectionFailure(error) ||
    (error is InvidiousServiceError &&
        !error.isGatewayAccessFailure &&
        // A cooldown belongs to the instance, including its other backends.
        // Invalid values must not become permission to dispatch immediately.
        !error.retryAfterIsInvalid &&
        (error.retryAfter ?? Duration.zero) <= Duration.zero &&
        (const [502, 503, 504].contains(error.statusCode) ||
            isUnavailableBackend(error)));

enum _BackendResult {
  success(Duration(minutes: 5)),
  upstreamError(Duration(seconds: 30)),
  unavailable(Duration(minutes: 2));

  final Duration lifetime;
  const _BackendResult(this.lifetime);
}

typedef _BackendObservation = ({
  _BackendResult result,
  DateTime time,
  int attempt
});

typedef _MetadataRoute = (InstanceActivity activity, String scope, int option);

/// Passive observations from this service session. A route with no recent
/// evidence keeps its advertised order. Only explicit Companion outages
/// quarantine a backend; an item, account or network failure says nothing
/// about whether that backend can serve the next video.
class BackendHealth {
  static const coldHeaderDeadline = Duration(seconds: 6);
  static const _maximumEntries = 256;
  static const _latencyLifetime = Duration(minutes: 5);
  static const _latencyMinimumSamples = 3;
  static const _latencyMaximumSamples = 7;
  static const _outageWindow = Duration(seconds: 90);
  static const _automaticOption = -2;

  final DateTime Function() _now;
  Expando<Map<(String, int), _BackendObservation>>? _byProxy = Expando();
  final _metadataLatencies = <_MetadataRoute, List<(DateTime, int)>>{};
  final _metadataOutages = <_MetadataRoute, List<DateTime>>{};
  final _companionDecoderOutcomes =
      <(String, int), ({DateTime time, int attempt, bool success})>{};
  int _metadataProxyRevision = -1;
  int _companionDecoderProxyRevision = -1;
  int _companionDecoderPrivacyRevision = -1;
  int _musicPrivacyRevision = -1;
  int _attempt = 0;

  BackendHealth({DateTime Function()? now}) : _now = now ?? DateTime.now;

  /// Retained player snapshots may outlive the service session that admitted
  /// them. Those snapshots can no longer read or publish health observations.
  void retire() {
    _byProxy = null;
    _metadataLatencies.clear();
    _metadataOutages.clear();
    _companionDecoderOutcomes.clear();
  }

  // Store a fingerprint and an advertised option index. The table never
  // retains credentials, raw headers, URLs, content IDs or proxy settings.
  static String connectionFingerprint(Server server) {
    final headers = server.customHeaders.entries.toList()
      ..sort((a, b) => a.key.compareTo(b.key));
    return sha256
        .convert(utf8.encode(jsonEncode([
          server.profileId,
          server.accountId,
          server.url,
          server.gatewayEnabled,
          server.authToken,
          server.sidCookie,
          for (final entry in headers) [entry.key, entry.value],
          server.backendSelector?.toJson(),
        ])))
        .toString();
  }

  static String _companionDecoderScope(Server server) => sha256
      .convert(utf8.encode(jsonEncode([
        connectionFingerprint(server),
        trustedMediaCompanionOrigins(server).toList()..sort(),
      ])))
      .toString();

  void _checkCompanionDecoderScope() {
    final revision = NetworkProxy.instance.revision;
    final privacy = musicHistoryPrivacyRevision.value;
    if (_companionDecoderProxyRevision != revision ||
        _companionDecoderPrivacyRevision != privacy) {
      _companionDecoderProxyRevision = revision;
      _companionDecoderPrivacyRevision = privacy;
      _companionDecoderOutcomes.clear();
    }
    final now = _now();
    _companionDecoderOutcomes.removeWhere((_, outcome) {
      final age = now.difference(outcome.time);
      return age.isNegative || age >= _latencyLifetime;
    });
  }

  void _recordCompanionDecoder(Server server, int index, int attempt,
      {required bool success}) {
    if (_byProxy == null) return;
    _checkCompanionDecoderScope();
    final key = (_companionDecoderScope(server), index);
    final previous = _companionDecoderOutcomes[key];
    if (previous != null &&
        (attempt < previous.attempt ||
            attempt == previous.attempt && !previous.success)) {
      return;
    }
    _companionDecoderOutcomes.remove(key);
    _companionDecoderOutcomes[key] = (
      time: _now(),
      attempt: attempt,
      success: success,
    );
    if (_companionDecoderOutcomes.length > _maximumEntries) {
      _companionDecoderOutcomes.remove(_companionDecoderOutcomes.keys.first);
    }
  }

  String? _provenCompanion(Server server) {
    if (_byProxy == null) return null;
    _checkCompanionDecoderScope();
    final scope = _companionDecoderScope(server);
    final health = _recent(NetworkProxy.instance.config);
    final connection = connectionFingerprint(server);
    String? best;
    var newest = -1;
    for (final (index, option) in server.backendSelector!.options.indexed) {
      final outcome = _companionDecoderOutcomes[(scope, index)];
      final result = health?[(connection, index)]?.result;
      if (outcome == null ||
          !outcome.success ||
          result == _BackendResult.unavailable ||
          result == _BackendResult.upstreamError ||
          outcome.attempt <= newest) {
        continue;
      }
      best = option.value;
      newest = outcome.attempt;
    }
    return best;
  }

  Map<(String, int), _BackendObservation>? _recent(Object proxy) {
    final tables = _byProxy;
    if (tables == null) return null;
    final entries = tables[proxy] ??= {};
    final now = _now();
    entries.removeWhere((_, value) {
      final age = now.difference(value.time);
      return age.isNegative || age >= value.result.lifetime;
    });
    return entries;
  }

  void recordInstanceStartupFailure(Server server) {
    if (NetworkProxy.instance.isChanging) return;
    _record(NetworkProxy.instance.config, connectionFingerprint(server), -1,
        ++_attempt, _BackendResult.upstreamError);
  }

  bool hasRecentInstanceStartupFailure(Server server) =>
      _recent(NetworkProxy.instance.config)?[(
        connectionFingerprint(server),
        -1
      )]
          ?.result ==
      _BackendResult.upstreamError;

  void _record(Object proxy, String scope, int option, int attempt,
      _BackendResult result,
      {InstanceActivity? metadataActivity, Duration? metadataLatency}) {
    final entries = _recent(proxy);
    if (entries == null) return;
    final key = (scope, option);
    final previous = entries[key];
    // A slow, older request must not erase an outage reported by a newer
    // one. An outage after metadata success on the same attempt wins too.
    if (previous != null &&
        (attempt < previous.attempt ||
            (attempt == previous.attempt &&
                previous.result.index >= result.index) ||
            (previous.result == _BackendResult.unavailable &&
                result == _BackendResult.upstreamError))) {
      return;
    }
    entries.remove(key);
    final now = _now();
    entries[key] = (result: result, time: now, attempt: attempt);
    if (entries.length > _maximumEntries) entries.remove(entries.keys.first);
    if (metadataActivity != null &&
        metadataLatency != null &&
        metadataLatency.inMilliseconds > 0 &&
        metadataLatency <= const Duration(seconds: 15)) {
      _checkMetadataScope();
      final route = (metadataActivity, scope, option);
      final samples = _metadataLatencies.remove(route) ?? [];
      if (samples.length == _latencyMaximumSamples) samples.removeAt(0);
      samples.add((now, metadataLatency.inMilliseconds));
      _metadataLatencies[route] = samples;
      if (_metadataLatencies.length > _maximumEntries) {
        _metadataLatencies.remove(_metadataLatencies.keys.first);
      }
    }
  }

  void _checkMetadataScope() {
    final revision = NetworkProxy.instance.revision;
    if (_metadataProxyRevision != revision) {
      _metadataProxyRevision = revision;
      _metadataLatencies.clear();
      _metadataOutages.clear();
    }
    final privacy = musicHistoryPrivacyRevision.value;
    if (_musicPrivacyRevision != privacy) {
      _musicPrivacyRevision = privacy;
      _metadataLatencies
          .removeWhere((route, _) => route.$1 == InstanceActivity.music);
      _metadataOutages
          .removeWhere((route, _) => route.$1 == InstanceActivity.music);
    }
  }

  void _recordMetadataOutage(_MetadataRoute route) {
    if (_byProxy == null) return;
    _checkMetadataScope();
    final times = _metadataOutages.remove(route) ?? [];
    if (times.length == 2) times.removeAt(0);
    times.add(_now());
    _metadataOutages[route] = times;
    if (_metadataOutages.length > _maximumEntries) {
      _metadataOutages.remove(_metadataOutages.keys.first);
    }
  }

  int _metadataDeadlineMs(_MetadataRoute route, int upper) =>
      upper * 2 + (route.$1 == InstanceActivity.music ? 250 : 350);

  Duration? _coldHeaderDeadline(_MetadataRoute route) {
    if (_byProxy == null || _metadataLatencyBand(route) != null) return null;
    final samples = _metadataLatencies[route];
    if (samples != null &&
        samples.any((sample) =>
            _metadataDeadlineMs(route, sample.$2) >
            coldHeaderDeadline.inMilliseconds)) {
      return null;
    }
    return coldHeaderDeadline;
  }

  Duration? _metadataSoftDeadline(_MetadataRoute route) {
    if (_byProxy == null) return null;
    final music = route.$1 == InstanceActivity.music;
    final band = _metadataLatencyBand(route);
    if (band != null) {
      // Wait at least twice the recent upper band plus dispatch and parse
      // headroom. When the primary is consistently slow, retain its original
      // request budget instead of treating its normal latency as an outage.
      final deadline = _metadataDeadlineMs(route, band.upper);
      if (deadline > (music ? 3000 : 4500)) return null;
      return Duration(milliseconds: deadline.clamp(music ? 750 : 1100, 4500));
    }
    final recentOutages = _metadataOutages[route];
    final now = _now();
    if (recentOutages?.length == 2 &&
        recentOutages!.every((time) {
          final age = now.difference(time);
          return !age.isNegative && age < _outageWindow;
        })) {
      return Duration(milliseconds: music ? 1500 : 2200);
    }
    return null;
  }

  ({int lower, int upper})? _metadataLatencyBand(_MetadataRoute route) {
    _checkMetadataScope();
    final now = _now();
    final samples = _metadataLatencies[route];
    if (samples == null) return null;
    samples.removeWhere((sample) {
      final age = now.difference(sample.$1);
      return age.isNegative || age >= _latencyLifetime;
    });
    if (samples.length < _latencyMinimumSamples) return null;
    final sorted = samples.map((sample) => sample.$2).toList()..sort();
    final upper = sorted.length * 3 ~/ 4;
    return (lower: sorted[sorted.length - 1 - upper], upper: sorted[upper]);
  }

  bool _musicBackendIsFaster(String scope, int option, int incumbent) {
    final contender =
        _metadataLatencyBand((InstanceActivity.music, scope, option));
    final current =
        _metadataLatencyBand((InstanceActivity.music, scope, incumbent));
    // Require separation between the two recent timing bands by both a
    // meaningful absolute margin and a relative margin.
    return contender != null &&
        current != null &&
        contender.upper <= current.lower - 250 &&
        contender.upper * 5 <= current.lower * 4;
  }
}

class _BackendRetryBudget {
  final BackendHealth? health;
  final String? healthScope;
  final int limit;
  final IDbClient? reliabilityOwner;
  final InstanceActivity? metadataActivity;
  final int proxyRevision = NetworkProxy.instance.revision;
  final int musicPrivacyRevision = musicHistoryPrivacyRevision.value;
  final attempted = <String>{};
  int retries = 0;
  bool busy = false;
  bool initialPlaybackHandoff = false;
  bool hadMetadataOutage = false;
  bool publicCompanionDecoder = false;

  _BackendRetryBudget(Server server, this.health,
      {int retries = PlaybackInstanceFallback.defaultBackendRetries,
      this.reliabilityOwner,
      this.metadataActivity})
      : limit = retries.clamp(0, PlaybackInstanceFallback.maxBackendRetries),
        healthScope = health == null ||
                server.backendSelector == null && metadataActivity == null
            ? null
            : BackendHealth.connectionFingerprint(server);
}

/// Ephemeral per-video routing. Returned videos retain an immutable server
/// snapshot; only the bounded attempt budget is shared across their retries.
/// Never serialize this object: it contains the instance's request credentials.
class BackendPlayback {
  final Server preferredServer;
  final Server server;
  final _BackendRetryBudget _budget;
  final Object _proxyConfiguration;
  final int _healthAttempt;
  final bool _freshMedia;

  /// True for a player-side choice, including its bounded fallback attempts.
  final bool manualSelection;
  final bool isInstanceFallback;
  final ActivityInstanceRoute? activityRoute;

  /// The attempt represented by this snapshot, independent of later retries.
  final int retryIndex;
  final bool isFirstPlaybackAttempt;

  factory BackendPlayback(Server server,
      {BackendHealth? health,
      int backendRetries = PlaybackInstanceFallback.defaultBackendRetries,
      IDbClient? reliabilityOwner,
      ActivityInstanceRoute? activityRoute,
      InstanceActivity? metadataActivity}) {
    final budget = _BackendRetryBudget(server, health,
        retries: backendRetries,
        reliabilityOwner: reliabilityOwner,
        metadataActivity: metadataActivity);
    final selected = server.backendSelector?.selectedValue(server);
    if (selected != null) budget.attempted.add(selected);
    return BackendPlayback._(
        server, server, budget, NetworkProxy.instance.config,
        activityRoute: activityRoute,
        freshMedia: activityRoute?.isPlaybackChoice == true &&
            isChocolateMooInstance(server));
  }

  factory BackendPlayback.manual(Server preferredServer, String? value,
      {BackendHealth? health,
      int backendRetries = PlaybackInstanceFallback.defaultBackendRetries,
      IDbClient? reliabilityOwner,
      ActivityInstanceRoute? activityRoute}) {
    final selector = preferredServer.backendSelector;
    if (selector == null) throw StateError('No backend selector is available');
    final selected = selector.withSelection(preferredServer, value);
    final budget = _BackendRetryBudget(preferredServer, health,
        retries: backendRetries, reliabilityOwner: reliabilityOwner);
    if (value != null) budget.attempted.add(value);
    return BackendPlayback._(
        preferredServer, selected, budget, NetworkProxy.instance.config,
        manualSelection: true, activityRoute: activityRoute);
  }

  factory BackendPlayback.instanceFallback(Server selected, Server target) =>
      BackendPlayback._(selected, target, _BackendRetryBudget(target, null),
          NetworkProxy.instance.config,
          isInstanceFallback: true);

  BackendPlayback nextInstance(Server target) => BackendPlayback._(
      preferredServer,
      target,
      _BackendRetryBudget(target, null,
          retries: _budget.limit, reliabilityOwner: _budget.reliabilityOwner),
      _proxyConfiguration,
      isInstanceFallback: true,
      activityRoute: activityRoute);

  BackendPlayback._(
      this.preferredServer, this.server, this._budget, this._proxyConfiguration,
      {this.manualSelection = false,
      this.isFirstPlaybackAttempt = true,
      this.isInstanceFallback = false,
      this.activityRoute,
      bool freshMedia = false,
      int? attemptIndex})
      : _freshMedia = freshMedia,
        retryIndex = attemptIndex ?? _budget.retries,
        _healthAttempt =
            _budget.health == null ? 0 : ++_budget.health!._attempt;

  int get retries => _budget.retries;
  int get backendRetryLimit => _budget.limit;

  bool get refreshesCompanionMedia =>
      (manualSelection || retryIndex > 0) &&
      hasChocolateMooCompanionSelector(server);

  /// Bypass previously admitted media bytes while keeping the same route.
  bool get requiresFreshMedia => _freshMedia || refreshesCompanionMedia;

  /// An initial public selection can reuse recent successful decoder evidence
  /// for a discovered ChocolateMoo backend without changing the saved Auto
  /// preference. The server's own selection remains the default until proven.
  BackendPlayback preferProvenCompanion() {
    final selector = preferredServer.backendSelector;
    final owner = _budget.reliabilityOwner;
    if (selector == null ||
        !hasChocolateMooCompanionSelector(preferredServer) ||
        !selector.automaticFallback ||
        selector.selectedValue(preferredServer) != null ||
        _budget.limit == 0 ||
        retryIndex != 0 ||
        manualSelection ||
        isInstanceFallback ||
        activityRoute?.isPlaybackChoice == true ||
        activityRoute?.hasCurrentPreference == false ||
        owner == null ||
        _budget.proxyRevision != NetworkProxy.instance.revision ||
        !isAdmitted(owner)) {
      return this;
    }
    final value = _budget.health?._provenCompanion(preferredServer);
    if (value == null) return this;
    try {
      final selected = selector.withSelection(server, value);
      _budget.attempted.add(value);
      return BackendPlayback._(
          preferredServer, selected, _budget, _proxyConfiguration,
          activityRoute: activityRoute);
    } on FormatException {
      // An invalid saved PREFS cookie is never overwritten by learning.
      return this;
    }
  }

  void setPublicRecordingForDecoder(bool publicContent) {
    _budget.publicCompanionDecoder = publicContent;
  }

  BackendPlayback withFreshMedia() {
    if (requiresFreshMedia || !isChocolateMooInstance(server)) return this;
    return BackendPlayback._(
        preferredServer, server, _budget, _proxyConfiguration,
        manualSelection: manualSelection,
        isInstanceFallback: isInstanceFallback,
        activityRoute: activityRoute,
        freshMedia: true,
        isFirstPlaybackAttempt: isFirstPlaybackAttempt,
        attemptIndex: retryIndex);
  }

  /// A Watch details route can forward its fresh source once when playback
  /// begins. Queue entries and saved state cannot renew this admission.
  void allowInitialPlaybackHandoff({bool preparedPublicWatch = false}) {
    if (isInstanceFallback || activityRoute != null || preparedPublicWatch) {
      _budget.initialPlaybackHandoff = true;
    }
  }

  bool takeInitialPlaybackHandoff() {
    final permitted = _budget.initialPlaybackHandoff;
    _budget.initialPlaybackHandoff = false;
    return permitted;
  }

  bool get observesMetadataLatency {
    final plan = activityRoute;
    final activity = _budget.metadataActivity;
    final owner = _budget.reliabilityOwner;
    return (activity == InstanceActivity.music ||
            activity == InstanceActivity.video) &&
        !manualSelection &&
        !isInstanceFallback &&
        (plan == null || plan.activity == activity && !plan.isPlaybackChoice) &&
        _budget.healthScope != null &&
        !NetworkProxy.instance.isChanging &&
        _budget.proxyRevision == NetworkProxy.instance.revision &&
        owner != null &&
        owner.profileId == preferredServer.profileId &&
        (activity != InstanceActivity.music ||
            !owner.musicHistoryRecordingPaused &&
                _budget.musicPrivacyRevision ==
                    musicHistoryPrivacyRevision.value);
  }

  int get _metadataOption {
    final selector = server.backendSelector;
    final value = selector?.selectedValue(server);
    final index =
        selector?.options.indexWhere((option) => option.value == value);
    return index != null && index >= 0 ? index : BackendHealth._automaticOption;
  }

  _MetadataRoute get _metadataRoute =>
      (_budget.metadataActivity!, _budget.healthScope!, _metadataOption);

  /// A route-local budget signal for foreground metadata. Callers still have
  /// to establish and revalidate the destination that would follow a timeout.
  Duration? get metadataSoftDeadline => observesMetadataLatency
      ? _budget.health!._metadataSoftDeadline(_metadataRoute)
      : null;

  /// Keep the cold deadline while gathering samples, unless even one sample
  /// needs more headroom. A trained route uses only its adaptive deadline.
  Duration? get coldMetadataHeaderDeadline {
    if (!observesMetadataLatency || retryIndex != 0) return null;
    return _budget.health!._coldHeaderDeadline(_metadataRoute);
  }

  void recordMetadataOutage() {
    if (observesMetadataLatency) {
      _budget.health!._recordMetadataOutage(_metadataRoute);
    }
  }

  String? get _nextValue {
    final selector = server.backendSelector;
    if (isInstanceFallback ||
        selector == null ||
        !selector.automaticFallback ||
        _budget.retries >= _budget.limit ||
        activityRoute?.canRetrySameInstance == false ||
        NetworkProxy.instance.isChanging ||
        !identical(NetworkProxy.instance.config, _proxyConfiguration)) {
      return null;
    }
    final recent = _budget.health?._recent(_proxyConfiguration);
    final owner = _budget.reliabilityOwner;
    final compareLatency = recent != null &&
        _budget.metadataActivity == InstanceActivity.music &&
        observesMetadataLatency;
    String? best;
    var bestIndex = -1;
    var bestTier = -1;
    var bestScore = -1.0;
    var bestHasRecentSuccess = false;
    for (final (index, option) in selector.options.indexed) {
      if (_budget.attempted.contains(option.value)) continue;
      final result = recent?[(_budget.healthScope!, index)]?.result;
      if (result == _BackendResult.unavailable) continue;
      // Recent upstream errors take precedence over historical reliability.
      final tier = result == _BackendResult.upstreamError ? 0 : 1;
      if (tier < bestTier) continue;
      final score = owner == null
          ? 0.5
          : PlaybackReliability.backend(owner, preferredServer, index).score;
      final hasRecentSuccess = result == _BackendResult.success;
      final faster = compareLatency &&
          hasRecentSuccess &&
          bestHasRecentSuccess &&
          tier == bestTier &&
          score == bestScore &&
          _budget.health!
              ._musicBackendIsFaster(_budget.healthScope!, index, bestIndex);
      if (tier > bestTier ||
          score > bestScore ||
          score == bestScore && hasRecentSuccess && !bestHasRecentSuccess ||
          faster) {
        best = option.value;
        bestIndex = index;
        bestTier = tier;
        bestScore = score;
        bestHasRecentSuccess = hasRecentSuccess;
      }
    }
    return best;
  }

  bool get canRetry => _nextValue != null;

  /// An outage on an earlier backend cannot establish that a recording is
  /// missing there, even if another backend subsequently returns a 404.
  bool get hadMetadataOutage => _budget.hadMetadataOutage;

  BackendPlayback? nextAfterMetadataFailure(Object error) {
    recordFailure(error);
    final attempt = next(beforePlayback: true);
    if (attempt != null) _budget.hadMetadataOutage = true;
    return attempt;
  }

  void recordSuccess({Duration? metadataLatency}) => _record(
        _BackendResult.success,
        metadataLatency: metadataLatency != null && observesMetadataLatency
            ? metadataLatency
            : null,
      );

  /// Decoder evidence is separate from metadata health, which remains advisory.
  void recordDecoderOutcome(IDbClient owner, {required bool success}) {
    try {
      if (owner.profileId != preferredServer.profileId ||
          NetworkProxy.instance.isChanging) {
        return;
      }
      final selected = owner.getAccount(preferredServer.accountId);
      if (selected == null ||
          (activityRoute == null && !selected.inUse) ||
          !matchesPlaybackConnection(owner, selected)) {
        return;
      }
      final account = activityRoute != null
          ? activityRoute!.liveAccount(isInstanceFallback ? server : selected)
          : isInstanceFallback
              ? PlaybackInstanceFallback.admittedTarget(owner, selected,
                  PlaybackInstanceFallback.choiceId(owner, server))
              : selected;
      if (account == null) return;
      final selector = server.backendSelector;
      final value = selector?.selectedValue(server);
      final index =
          selector?.options.indexWhere((option) => option.value == value);
      if (_budget.publicCompanionDecoder &&
          hasChocolateMooCompanionSelector(preferredServer) &&
          !isInstanceFallback &&
          activityRoute?.hasCurrentPreference != false &&
          (activityRoute?.activity != InstanceActivity.music &&
                  _budget.metadataActivity != InstanceActivity.music ||
              !owner.musicHistoryRecordingPaused &&
                  _budget.musicPrivacyRevision ==
                      musicHistoryPrivacyRevision.value) &&
          _budget.proxyRevision == NetworkProxy.instance.revision &&
          index != null &&
          index >= 0) {
        _budget.health?._recordCompanionDecoder(
            preferredServer, index, _healthAttempt,
            success: success);
      }
      PlaybackReliability.record(owner, account,
          backendIndex: index,
          success: success,
          accountOwner: account.profileId == owner.profileId
              ? null
              : owner.forProfile(account.profileId));
    } on Object {
      // Losing the settings store cannot interrupt a decoder.
    }
  }

  void recordFailure(Object error) {
    if (error is! InvidiousServiceError ||
        error.isGatewayAccessFailure ||
        error.retryAfter != null ||
        error.retryAfterIsInvalid) {
      return;
    }
    if (isUnavailableBackend(error)) {
      _record(_BackendResult.unavailable);
    } else if (const [502, 503, 504].contains(error.statusCode)) {
      // An upstream error may affect the entire instance. Prefer an untested
      // route on the next item, but keep this one eligible if none remain.
      _record(_BackendResult.upstreamError);
    }
  }

  void _record(_BackendResult result, {Duration? metadataLatency}) {
    final health = _budget.health;
    final scope = _budget.healthScope;
    if (health == null ||
        scope == null ||
        NetworkProxy.instance.isChanging ||
        !identical(NetworkProxy.instance.config, _proxyConfiguration)) {
      return;
    }
    final index = _metadataOption;
    // The instance can automatically choose a backend without identifying it.
    // Such a read can inform the instance deadline, but cannot rank a named
    // backend.
    if (index >= 0 || metadataLatency != null) {
      health._record(_proxyConfiguration, scope, index, _healthAttempt, result,
          metadataActivity: _budget.metadataActivity,
          metadataLatency: metadataLatency);
    }
  }

  bool acquireRecovery() {
    if (_budget.busy || !canRetry) return false;
    _budget.busy = true;
    return true;
  }

  void releaseRecovery() => _budget.busy = false;

  bool matches(Server current) =>
      matchesConnection(current) &&
      setEquals(trustedMediaCompanionOrigins(preferredServer),
          trustedMediaCompanionOrigins(current));

  /// Frontend-only requests never use the player's media companion grants.
  bool matchesConnection(Server current) =>
      !isInstanceFallback && _matchesPreferred(current);

  bool _matchesPreferred(Server current) =>
      identical(NetworkProxy.instance.config, _proxyConfiguration) &&
      _sameConnection(preferredServer, current);

  /// Backup playback must still own the selected account and the
  /// separately authorized transport account on each admission.
  bool matchesPlaybackConnection(IDbClient owner, Server selected) {
    if (activityRoute != null) return isAdmitted(owner);
    if (!isInstanceFallback) return matches(selected);
    if (!_matchesPreferred(selected) || NetworkProxy.instance.isChanging) {
      return false;
    }
    final target = PlaybackInstanceFallback.admittedTarget(
        owner, selected, PlaybackInstanceFallback.choiceId(owner, server));
    return selected.inUse &&
        selected.gatewayEnabled == preferredServer.gatewayEnabled &&
        target != null &&
        target.gatewayEnabled == server.gatewayEnabled &&
        _sameConnection(server, target) &&
        setEquals(trustedMediaCompanionOrigins(server),
            trustedMediaCompanionOrigins(target));
  }

  bool isAdmitted(IDbClient owner) {
    if (owner.profileId != preferredServer.profileId ||
        NetworkProxy.instance.isChanging ||
        !identical(NetworkProxy.instance.config, _proxyConfiguration)) {
      return false;
    }
    final activity = activityRoute;
    if (activity != null) {
      final target = isInstanceFallback ? server : preferredServer;
      final saved = activity.liveAccount(target);
      return saved != null &&
          target.gatewayEnabled == saved.gatewayEnabled &&
          _sameConnection(target, saved) &&
          setEquals(trustedMediaCompanionOrigins(target),
              trustedMediaCompanionOrigins(saved));
    }
    final selected = owner.getAccount(preferredServer.accountId);
    return selected != null &&
        selected.inUse &&
        matchesPlaybackConnection(owner, selected);
  }

  static bool _sameConnection(Server expected, Server current) =>
      expected.url == current.url &&
      expected.profileId == current.profileId &&
      expected.accountId == current.accountId &&
      expected.authToken == current.authToken &&
      expected.sidCookie == current.sidCookie &&
      expected.backendSelector == current.backendSelector &&
      mapEquals(expected.customHeaders, current.customHeaders);

  BackendPlayback? next({bool beforePlayback = false}) {
    final value = _nextValue;
    if (value == null) return null;
    if (activityRoute?.reserveSameInstanceRetry() == false) return null;
    // Reserve before awaiting anything, including a metadata request. Failed
    // attempts and repeated native error notifications cannot reset the limit.
    _budget.attempted.add(value);
    _budget.retries++;
    final nextServer = server.backendSelector!.withSelection(server, value);
    return BackendPlayback._(
        preferredServer, nextServer, _budget, _proxyConfiguration,
        isFirstPlaybackAttempt: beforePlayback && isFirstPlaybackAttempt,
        manualSelection: manualSelection,
        activityRoute: activityRoute);
  }

  String get label {
    final selector = server.backendSelector!;
    return selector.labelFor(selector.selectedValue(server)) ?? '';
  }
}
