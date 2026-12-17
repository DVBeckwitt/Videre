part of 'music_playback_trace.dart';

enum MusicStartupDecoder { standby, prewarmed, fresh, unknown }

enum MusicStartupProvider {
  dvBeckwitt,
  chocolateMooUS,
  chocolateMooEU,
  nerdVpn,
  nadeko,
  custom
}

/// Custom instances are identified only by their position in the Music plan
/// at the time of the attempt. Position zero is the first choice.
typedef MusicStartupInstance = ({MusicStartupProvider provider, int? position});
typedef MusicStartupCooldown = ({MusicStartupInstance instance, int seconds});

MusicStartupInstance _instanceLabel(Server server, int? position) {
  final provider = switch (server.url.replaceFirst(RegExp(r'/$'), '')) {
    'https://invidious.dvbeckwitt.duckdns.org' =>
      MusicStartupProvider.dvBeckwitt,
    chocolateMooInstanceUrl => MusicStartupProvider.chocolateMooUS,
    'https://eu.yt.chocolatemoo53.com' => MusicStartupProvider.chocolateMooEU,
    'https://invidious.nerdvpn.de' => MusicStartupProvider.nerdVpn,
    'https://inv.nadeko.net' => MusicStartupProvider.nadeko,
    _ => MusicStartupProvider.custom,
  };
  return (
    provider: provider,
    position: provider == MusicStartupProvider.custom ? position : null
  );
}

MusicStartupInstance? _confirmedBackup(BackendPlayback? route) {
  if (route == null || !route.isInstanceFallback) return null;
  final index = route.activityRoute?.backups.indexWhere((candidate) =>
      candidate.profileId == route.server.profileId &&
      candidate.accountId == route.server.accountId);
  return _instanceLabel(
      route.server, index != null && index >= 0 ? index + 1 : null);
}

typedef MusicStartupLatency = ({
  int count,
  int? averageMs,
  int? medianMs,
  int? p95Ms
});

typedef MusicPreloadCounts = ({
  int started,
  int readyUsed,
  int joined,
  int joinedUsed,
  int unused,
  int pending,
});

typedef MusicStartupSummary = ({
  int completed,
  int failed,
  int abandoned,
  int endedWithoutProgress,
  MusicStartupLatency progress,
  MusicStartupLatency ready,
  Map<MusicStartupDecoder, MusicStartupLatency> byDecoder,
  Map<MusicStartupInstance, MusicStartupLatency> recoveredBy,
  Map<MusicPlaybackFault, int> failures,
  int encounteredCooldown,
  MusicPreloadCounts preloads,
});

/// Opt-in measurements for the current profile and process. The recent
/// window holds completed attempts. Preload counts span the current session.
class MusicStartupMeasurements {
  static const _sampleLimit = 120;
  static MusicStartupMeasurements? _active;

  final bool Function() _permitted;
  final _recent = Queue<
      ({
        MusicPlaybackOutcome outcome,
        int progressMs,
        int? readyMs,
        MusicStartupDecoder decoder,
        MusicStartupInstance? recoveredBy,
        MusicPlaybackFault? failure,
        bool encounteredCooldown,
      })>();
  int _preloadsStarted = 0;
  int _preloadsJoined = 0;
  int _preloadsUsedReady = 0;
  int _preloadsUsedJoined = 0;
  int _preloadsUnused = 0;

  MusicStartupMeasurements._(this._permitted);

  static MusicStartupMeasurements? get _current {
    refreshPrivacy();
    return _active;
  }

  static bool get available => _allowed(MusicPlaybackTrace._privacyGate());

  static bool start() {
    if (_current != null) return true;
    final permitted = MusicPlaybackTrace._privacyGate();
    if (!_allowed(permitted)) return false;
    _active = MusicStartupMeasurements._(permitted);
    playbackHistoryRevision.addListener(refreshPrivacy);
    return true;
  }

  static void stop() {
    _active?._recent.clear();
    _active = null;
    playbackHistoryRevision.removeListener(refreshPrivacy);
  }

  /// Called after profile selection and changes to history privacy.
  static void refreshPrivacy() {
    final active = _active;
    if (active != null && !_allowed(active._permitted)) stop();
  }

  static MusicStartupSummary? get summary => _current?._summarize();

  /// Snapshot only the existing playback holds for this profile's Music plan.
  /// Do not select an account or probe any server to fill in missing data.
  static Future<List<MusicStartupCooldown>?> cooldowns() async {
    final session = _current;
    if (session == null) return null;
    try {
      final owner = db.forProfile(db.profileId);
      final accounts = await owner.getServers();
      if (!identical(session, _current)) return null;
      const activity = InstanceActivity.music;
      final primary = InstanceActivityPreferences.resolvePrimary(owner,
          activity, accounts.where((server) => server.inUse).firstOrNull);
      if (primary == null) return null;
      final backups = InstanceActivityPreferences.resolveBackups(
          owner, activity, primary, accounts,
          allowSharedPlayback: true);
      return [
        for (final (position, server) in [primary, ...backups].indexed)
          if (service.recordingRetryCooldown(server) case final remaining?
              when remaining > Duration.zero)
            (
              instance: _instanceLabel(server, position),
              seconds:
                  (remaining.inMicroseconds / Duration.microsecondsPerSecond)
                      .ceil()
            ),
      ];
    } on Object {
      // A missing account or a retiring profile must not block diagnostics.
      return null;
    }
  }

  static bool _allowed(bool Function() permitted) {
    try {
      return permitted();
    } on Object {
      return false;
    }
  }

  void _record(MusicPlaybackOutcome outcome, int progressMs, int? readyMs,
      MusicStartupDecoder decoder,
      {required MusicPlaybackFault? failure,
      required bool encounteredCooldown,
      required BackendPlayback? confirmedRoute}) {
    if (!identical(this, _current)) return;
    if (_recent.length == _sampleLimit) _recent.removeFirst();
    _recent.addLast((
      outcome: outcome,
      progressMs: progressMs,
      readyMs: readyMs,
      decoder: decoder,
      recoveredBy: outcome == MusicPlaybackOutcome.played
          ? _confirmedBackup(confirmedRoute)
          : null,
      failure: outcome == MusicPlaybackOutcome.failed
          ? failure ?? MusicPlaybackFault.unknown
          : null,
      encounteredCooldown: encounteredCooldown,
    ));
  }

  MusicStartupSummary _summarize() {
    final starts = _recent
        .where((attempt) => attempt.outcome == MusicPlaybackOutcome.played);
    int count(MusicPlaybackOutcome outcome) =>
        _recent.where((attempt) => attempt.outcome == outcome).length;
    final failures = <MusicPlaybackFault, int>{};
    final recoveries = <MusicStartupInstance, List<int>>{};
    for (final attempt in _recent) {
      if (attempt.failure case final fault?) {
        failures.update(fault, (value) => value + 1, ifAbsent: () => 1);
      }
      if (attempt.recoveredBy case final instance?) {
        (recoveries[instance] ??= []).add(attempt.progressMs);
      }
    }

    return (
      completed: _recent.length,
      failed: count(MusicPlaybackOutcome.failed),
      abandoned: count(MusicPlaybackOutcome.cancelled),
      endedWithoutProgress: count(MusicPlaybackOutcome.endedWithoutProgress),
      progress: _latency(starts.map((attempt) => attempt.progressMs)),
      ready:
          _latency(starts.map((attempt) => attempt.readyMs).whereType<int>()),
      recoveredBy: Map.unmodifiable({
        for (final entry in recoveries.entries)
          entry.key: _latency(entry.value),
      }),
      failures: Map.unmodifiable(failures),
      encounteredCooldown:
          _recent.where((attempt) => attempt.encounteredCooldown).length,
      byDecoder: Map.unmodifiable({
        for (final decoder in MusicStartupDecoder.values)
          decoder: _latency(starts
              .where((attempt) => attempt.decoder == decoder)
              .map((attempt) => attempt.progressMs)),
      }),
      preloads: (
        started: _preloadsStarted,
        readyUsed: _preloadsUsedReady,
        joined: _preloadsJoined,
        joinedUsed: _preloadsUsedJoined,
        unused: _preloadsUnused,
        pending: _preloadsStarted -
            _preloadsUsedReady -
            _preloadsUsedJoined -
            _preloadsUnused,
      ),
    );
  }

  static MusicStartupLatency _latency(Iterable<int> times) {
    final sorted = times.toList()..sort();
    final count = sorted.length;
    if (count == 0) {
      return (count: 0, averageMs: null, medianMs: null, p95Ms: null);
    }
    final totalMs = sorted.fold(0, (sum, time) => sum + time);
    return (
      count: count,
      averageMs: (totalMs / count).round(),
      medianMs: (sorted[(count - 1) ~/ 2] + sorted[count ~/ 2]) ~/ 2,
      p95Ms: sorted[(count * 95 + 99) ~/ 100 - 1],
    );
  }
}

/// Tracks one admitted preload using counts alone. Joining a request and
/// returning its response to playback are separate observations.
class MusicPreloadMeasurement {
  final MusicStartupMeasurements _measurements;
  bool _joined = false;
  bool _closed = false;

  MusicPreloadMeasurement._(this._measurements);

  bool get _current =>
      identical(_measurements, MusicStartupMeasurements._current);

  void joined() {
    if (_closed || _joined || !_current) return;
    _joined = true;
    _measurements._preloadsJoined++;
  }

  void usedReady() {
    if (_closed || !_current) return;
    _closed = true;
    if (_joined) {
      _measurements._preloadsUsedJoined++;
    } else {
      _measurements._preloadsUsedReady++;
    }
  }

  void unused() {
    if (_closed || !_current) return;
    _closed = true;
    _measurements._preloadsUnused++;
  }
}
