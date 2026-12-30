part of '../../service.dart';

// Keep playback URLs out of catalog rows, persisted history and the browse
// cache. A raw detail can instead be handed to one new, admitted primary
// request. No transport, credentials, route budget or approval is transferred.
typedef _MusicMetadataHandoff = ({
  Future<Video?> ready,
  bool Function() isPending,
  void Function() used,
});

typedef _MusicDetailScope = (IDbClient, int, int, int, Server);

class _MusicDetail {
  static const lifetime = Duration(seconds: 30);
  static const joinWindow = Duration(milliseconds: 200);
  // A selected Discover lookup is already on the wire. Give it a bounded
  // head start while Android initializes the decoder, then race a stalled
  // response against the normal foreground request.
  static const selectedProbeWindow = Duration(milliseconds: 1200);
  static const limit = 16;
  final _MusicDetailScope scope;
  final DateTime started;
  final int privacyRevision = musicHistoryPrivacyRevision.value;
  final bool shareWithProbe;
  DateTime? until;
  Video? video;
  bool? discoveryAuthorVerified;
  Object? source;
  Timer? expiry;
  _MusicBrowseLookup? browse;
  MusicPreloadMeasurement? measurement;
  PreparedMusicSource? handoffSource;
  VoidCallback? onOpeningReady;
  bool claimed = false;
  bool usedForOpening = false;

  _MusicDetail(this.scope, this.started, {required this.shareWithProbe});

  bool isFresh(DateTime now, _MusicDetailScope? current) =>
      current == scope &&
      privacyRevision == musicHistoryPrivacyRevision.value &&
      !now.isBefore(started) &&
      now.isBefore(until ?? started.add(lifetime));

  bool hasOpening(DateTime now, _MusicDetailScope? current) =>
      handoffSource != null &&
      !claimed &&
      video != null &&
      isFresh(now, current);
}

// Only a sent browse request may finish under selection rather than row
// liveness. Every dispatch, including a redirect, keeps the original guards.
class _MusicBrowseLookup {
  final bool Function() isCurrent;
  final bool Function() canHandoff;
  final bool Function()? onDispatch;
  final _MusicDetail detail;
  // A Discover tap may take over a request that has already been sent.
  // This does not permit another dispatch or redirect after the row retires.
  bool Function()? selected;
  final bool recommendation;
  VoidCallback? abandonRequest;
  final done = Completer<void>();
  bool sent = false;

  _MusicBrowseLookup(
      this.isCurrent, this.canHandoff, this.onDispatch, this.detail,
      {this.recommendation = false});

  bool get canAcceptResponse => sent && !done.isCompleted && canHandoff();

  Future<void> waitForResponse() async {
    final probe = HttpRequestCancellation.current;
    if (probe == null) return done.future;
    final cancelled = Completer<void>();
    final detach = probe.onCancel(cancelled.complete);
    try {
      await Future.any([done.future, cancelled.future]);
      probe.throwIfCancelled();
    } finally {
      detach();
    }
  }

  void dispatch() {
    if (!isCurrent() || onDispatch?.call() == false) {
      throw StateError('The Music preload was cancelled.');
    }
    sent = true;
    if (!recommendation) detail.measurement = MusicPlaybackTrace.startPreload();
  }

  void finish() {
    if (!done.isCompleted) done.complete();
  }

  void retire() {
    finish();
    abandonRequest?.call();
  }
}

extension PreparedMusicMetadata on Service {
  /// Keep the first visible songs recent while checking later recordings.
  /// Moving the same entries preserves their expiry and single-use handoff.
  void prioritizePreparedMusic(Iterable<String> videoIds) {
    if (_preparedMusic.isEmpty) return;
    final now = _now();
    _MusicDetailScope? current;
    for (final id in videoIds.take(1 + defaultMusicQueuePrefetchCount)) {
      final detail = _preparedMusic[id];
      if (detail == null ||
          detail.video == null ||
          detail.claimed ||
          detail.handoffSource != null ||
          !detail.isFresh(
              now, current ??= _musicDetailScope(detail.scope.$5))) {
        continue;
      }
      _preparedMusic.remove(id);
      _preparedMusic[id] = detail;
    }
  }

  /// A selected chart row can spend part of its remaining lookup on a
  /// different backend of the same account. Never cache that reply as primary.
  Future<Video?> selectedChartMetadata(
      String id, Server server, Duration remaining,
      {required bool refresh,
      required bool Function() isCurrent,
      required Future<void> Function() check,
      required void Function(bool) onAuthorVerified,
      required void Function() onAlternate}) async {
    if (!isCurrent() || remaining <= Duration.zero) return null;
    final owner = db;
    final selector = server.backendSelector;
    final retries = PlaybackInstanceFallback.backendRetries(owner);
    BackendPlayback? alternate;
    if (selector?.automaticFallback == true && retries > 0) {
      final route = await ActivityInstanceRoute.resolve(
          owner, InstanceActivity.music,
          publicContent: true, allowSharedBackups: false);
      await check();
      if (!isCurrent() || route.primary != server) return null;
      final primary = BackendPlayback(server,
          health: backendHealth,
          activityRoute: route,
          backendRetries: retries,
          reliabilityOwner: route.owner,
          metadataActivity: route.owner.musicHistoryRecordingPaused
              ? null
              : InstanceActivity.music);
      if (!primary.isAdmitted(owner)) return null;
      alternate = primary.next(beforePlayback: true);
    }

    Future<Video> primary() => getDiscoveryVideoMetadata(id,
        serverOverride: server,
        isCurrent: isCurrent,
        beforeRequest: check,
        onAuthorVerified: onAuthorVerified);

    final next = alternate;
    if (next == null && !refresh) return primary();
    if (!isCurrent() || musicSpeculationCooldown(server) != null) return null;
    if (next == null && (retries == 0 || selector != null)) return null;

    Future<Video?> bounded(
        Future<Video> Function() read, Duration timeout) async {
      final cancel = HttpRequestCancellation();
      final parent = HttpRequestCancellation.current;
      final detach = parent?.onCancel(cancel.cancel);
      try {
        return await cancel.run<Video?>(read).timeout(timeout, onTimeout: () {
          cancel.cancel();
          return null;
        });
      } finally {
        detach?.call();
        parent?.throwIfCancelled();
      }
    }

    final perAttempt = remaining ~/ 2;
    if (next == null) return bounded(primary, perAttempt);
    if (!refresh) {
      final first = await bounded(primary, perAttempt);
      if (first != null) return first;
    }
    var backend = next;
    var attempts = 0;
    final deadline = _now().add(refresh ? remaining : perAttempt);
    while (true) {
      await check();
      final left = deadline.difference(_now());
      if (!isCurrent() ||
          !backend.isAdmitted(owner) ||
          attempts >= PlaybackInstanceFallback.backendRetries(owner) ||
          musicSpeculationCooldown(server) != null ||
          left <= Duration.zero) {
        return null;
      }
      onAlternate();
      attempts++;
      final route = backend;
      final allowance = route.canRetry ? left ~/ 2 : left;
      final video = await bounded(
          () => _getVideoMetadata(id, route.server,
              backendRequest: route,
              music: true,
              beforeRequest: check,
              onAuthorVerified: onAuthorVerified,
              rejectPrivatePlaceholder: true,
              metadataRetry: _MetadataRetry.none),
          allowance < perAttempt ? allowance : perAttempt);
      await check();
      if (!isCurrent() || !route.isAdmitted(owner)) return null;
      if (video != null &&
          (video.videoId != id ||
              video.isListed != true ||
              !hasIncompleteMusicMetadata(video))) {
        return video;
      }
      final fallback = route.next(beforePlayback: true);
      if (fallback == null) return video;
      backend = fallback;
    }
  }

  (Video, bool)? preparedChartRecording(String id, Server server) {
    final detail = _preparedMusic[id];
    final video = detail?.video;
    final verified = detail?.discoveryAuthorVerified;
    if (detail == null ||
        video == null ||
        verified == null ||
        detail.claimed ||
        !detail.isFresh(_now(), _musicDetailScope(server)) ||
        !musicVideoAllowed(video) ||
        musicSpeculationCooldown(server) != null) {
      return null;
    }
    return (video, verified);
  }

  _MusicDetailScope? _musicDetailScope(Server server) {
    final proxy = NetworkProxy.instance;
    if (proxy.isChanging ||
        db.musicHistoryRecordingPaused ||
        server.profileId != db.profileId ||
        db.getAccount(server.accountId) != server ||
        ActivityInstanceRoute.primaryFor(
                db, InstanceActivity.music, server.inUse ? server : null) !=
            server) {
      return null;
    }
    return (
      db,
      _sessionRevision,
      proxy.revision,
      InstanceActivityPreferences.revision.value,
      server
    );
  }

  void _removeMusicDetail(String id) {
    final entry = _preparedMusic.remove(id);
    entry?.onOpeningReady = null;
    entry?.expiry?.cancel();
    entry?.browse?.retire();
    entry?.measurement?.unused();
  }

  void _expireMusicDetail(String id, _MusicDetail detail, Duration duration) {
    detail.expiry?.cancel();
    detail.expiry = Timer(duration, () {
      if (identical(_preparedMusic[id], detail)) _removeMusicDetail(id);
    });
  }

  _MusicDetail? _beginMusicDetail(String id, Server server,
      {bool shareWithProbe = false}) {
    if (Service._recordingId.stringMatch(id) != id) return null;
    final scope = _musicDetailScope(server);
    if (scope == null) return null;
    _removeMusicDetail(id);
    final now = _now();
    if (_preparedMusic.length >= _MusicDetail.limit) {
      final entries = _preparedMusic.entries;
      final oldest = entries.firstWhere(
          (entry) => !entry.value.hasOpening(now, scope),
          orElse: () => entries.first);
      _removeMusicDetail(oldest.key);
    }
    // Suppress redundant focus requests even if a server prohibits reuse.
    final detail = _preparedMusic[id] =
        _MusicDetail(scope, now, shareWithProbe: shareWithProbe);
    _expireMusicDetail(id, detail, _MusicDetail.lifetime);
    return detail;
  }

  // Discovery or an opted-in visible row already admitted the response.
  // The first probe can inspect it without consuming the tap handoff. If a
  // later check needs to retry, fetch fresh streams from this same account.
  Video? _discoveryDetailForProbe(String id, Server server) {
    final detail = _preparedMusic[id];
    if (detail == null ||
        (!detail.shareWithProbe && detail.handoffSource == null) ||
        detail.claimed ||
        detail.usedForOpening ||
        !detail.isFresh(_now(), _musicDetailScope(server))) {
      return null;
    }
    final video = detail.video;
    if (video == null || !musicVideoAllowed(video)) return null;
    detail.usedForOpening = true;
    return video;
  }

  Future<Video> _readRecommendationForHandoff(
      String id,
      Server server,
      _MusicDetail detail,
      bool Function() current,
      Future<void> Function() check) async {
    final transport = HttpRequestCancellation();
    final parent = HttpRequestCancellation.current;
    bool admitted() =>
        identical(_preparedMusic[id], detail) &&
        detail.isFresh(_now(), _musicDetailScope(server));
    late final _MusicBrowseLookup lookup;
    lookup = _MusicBrowseLookup(
        () => current() && admitted(),
        () => admitted() && (lookup.selected?.call() == true || current()),
        null,
        detail,
        recommendation: true);
    detail.browse = lookup;
    lookup.abandonRequest = transport.cancel;
    final detach = parent?.onCancel(() {
      if (!lookup.sent || lookup.selected?.call() != true) transport.cancel();
    });
    try {
      final video = await transport.run(() => _getVideoMetadata(id, server,
          preparingMusic: detail,
          beforeRequest: check,
          onAuthorVerified: (value) => detail.discoveryAuthorVerified = value,
          rejectPrivatePlaceholder: true,
          metadataRetry: _MetadataRetry.none));
      transport.throwIfCancelled();
      if (!lookup.canAcceptResponse) throw const HttpRequestCancelled();
      detail.usedForOpening = true;
      _offerMusicDetail(detail, video);
      return video;
    } finally {
      detach?.call();
      transport.cancel();
      lookup.abandonRequest = null;
      detail.browse = null;
      lookup.finish();
    }
  }

  Future<_VideoMetadata> _withMusicDetail(
      String id,
      Server server,
      Future<void> Function() recheck,
      Future<_VideoMetadata> Function(_MusicMetadataHandoff?) fresh) async {
    final detail = _preparedMusic[id];
    if (detail == null) return fresh(null);
    if (MusicPlaybackTrace.role == MusicRequestRole.prefetch &&
        (detail.claimed ||
            detail.browse != null ||
            detail.video == null ||
            !detail.isFresh(_now(), _musicDetailScope(server)))) {
      return fresh(null);
    }
    if (detail.claimed) {
      _removeMusicDetail(id);
      return fresh(null);
    }
    final lookup = detail.browse;
    bool stillMapped() => identical(_preparedMusic[id], detail);
    bool current() =>
        stillMapped() &&
        detail.isFresh(_now(), _musicDetailScope(server)) &&
        lookup?.canHandoff() != false;
    Video? candidate() {
      final prepared = detail.video;
      return prepared != null && current() && musicVideoAllowed(prepared)
          ? prepared.copyWith(
              playbackSourceId: detail.handoffSource ?? PreparedMusicSource())
          : null;
    }

    void used() => detail.measurement?.usedReady();

    try {
      if (lookup != null && current() && lookup.canAcceptResponse) {
        detail.claimed = true;
        detail.measurement?.joined();
        final done = lookup.done.future;
        final wait = lookup.selected != null
            ? _MusicDetail.selectedProbeWindow
            : _MusicDetail.joinWindow;
        final completed =
            await done.then((_) => true).timeout(wait, onTimeout: () => false);
        await recheck();
        if (!completed && stillMapped()) {
          final ready = done.then((_) async {
            try {
              if (!current()) return null;
              await recheck();
              return candidate();
            } on Object {
              // The foreground read handles a retired route or current cooldown.
              return null;
            }
          });
          bool isPending() {
            try {
              return lookup.canAcceptResponse;
            } on Object {
              return false;
            }
          }

          return await fresh((ready: ready, isPending: isPending, used: used));
        }
      }
      final prepared = candidate();
      if (prepared != null) {
        used();
        return _musicMetadataFromPrepared(prepared);
      }
    } finally {
      if (stillMapped()) _removeMusicDetail(id);
    }
    return fresh(null);
  }

  DateTime? _musicResponseExpiry(Response response,
      {Duration maximum = _MusicDetail.lifetime}) {
    if (response.statusCode != 200 ||
        response.bodyBytes.length > 512 * 1024 ||
        response.headers['pragma']?.toLowerCase().contains('no-cache') ==
            true) {
      return null;
    }
    final policy = _responseCachePolicy(response);
    if (!policy.allowed) return null;
    final age = policy.maxAge ?? _MusicDetail.lifetime;
    return _now().add(age < maximum ? age : maximum);
  }

  static final _expiry =
      RegExp(r'[?&/]expires?[=/]([^&#/]*)', caseSensitive: false);

  void _offerMusicDetail(_MusicDetail? detail, Video video, {Object? source}) {
    final id = video.videoId;
    final until = detail?.until;
    if (detail == null ||
        until == null ||
        !identical(_preparedMusic[id], detail) ||
        !isKnownPublicRecording(video) ||
        video.title?.trim().isNotEmpty != true ||
        video.title == privateVideoString ||
        !automaticMusicCandidate(video) ||
        !musicVideoAllowed(video)) {
      return;
    }
    final server = detail.scope.$5;
    if (!detail.isFresh(_now(), _musicDetailScope(server))) return;
    final streams = collectAudioStreamSources(
        video, (url) => proxiedPlaybackMediaUrl(url, server),
        music: true);
    if (streams.adaptive.isEmpty && streams.combined.isEmpty) return;
    // Refuse short-lived or malformed expiries. Preserve the original
    // signed URL verbatim, including repeated fields and parameter order.
    for (final url in streams.adaptive.keys.followedBy(streams.combined)) {
      for (final field in _expiry.allMatches(url)) {
        final seconds = int.tryParse(field[1]!);
        if (seconds == null ||
            seconds <= until.millisecondsSinceEpoch ~/ 1000 + 5) {
          return;
        }
      }
    }
    detail.video = video;
    detail.source = source;
    // Release the URLs even if no further Music requests arrive.
    _expireMusicDetail(id, detail, until.difference(_now()));
    final notify = detail.onOpeningReady;
    detail.onOpeningReady = null;
    notify?.call();
  }

  Future<void> _preloadMusicDetail(
      Video entry,
      bool Function() isCurrent,
      bool Function()? onDispatch,
      bool Function()? canHandoff,
      void Function(Video, Server)? onPrepared,
      Listenable? admissionChanges) async {
    if (_preloadingMusic) return;
    _preloadingMusic = true;
    try {
      final id = entry.videoId;
      if (!isCurrent() ||
          Service._recordingId.stringMatch(id) != id ||
          entry.musicMetadata == null ||
          entry.playbackSourceId != null ||
          !isKnownPublicRecording(entry) ||
          !automaticMusicCandidate(entry) ||
          !musicVideoAllowed(entry) ||
          db.getDownloadByVideoId(id) != null) {
        return;
      }
      final database = db;
      final profile = db.profileId;
      final revision = _sessionRevision;
      final proxy = NetworkProxy.instance.revision;
      final preference = InstanceActivityPreferences.revision.value;
      final primary = ActivityInstanceRoute.primaryFor(db,
          InstanceActivity.music, await database.getCurrentlySelectedServer());
      if (primary == null) return;
      final scope = (database, revision, proxy, preference, primary);
      bool current() =>
          isCurrent() &&
          db.profileId == profile &&
          _musicDetailScope(primary) == scope;
      bool eligible() =>
          current() &&
          !_hasRecentMusicDetail(id, scope) &&
          musicSpeculationCooldown(primary) == null &&
          !_backendHealth.hasRecentInstanceStartupFailure(primary) &&
          !MusicAvailabilityHistory.forConnection(db, primary)
              .recentlyMissing(id);
      bool needed() =>
          eligible() && _preparedMusic[id]?.isFresh(_now(), scope) != true;
      if (!eligible() || (onPrepared == null && !needed())) return;
      final owner = musicCacheOwnerDescriptor(primary);
      if (owner == null) return;
      final cached = onPrepared == null
          ? await PlaybackCache.musicOpening(owner, id,
                  currentRangesOnly: true) ==
              MusicOpeningState.complete
          : await reuseCachedMusicAudio(entry, primary,
                  MusicStreamingQuality.forDatabase(database)) !=
              null;
      if (cached || !eligible()) return;
      // Bind this read to just the admitted account. Use the same metadata
      // policy, timeout and redirect guards as playback, with retries off.
      final route = await ActivityInstanceRoute.resolve(
          database, InstanceActivity.music,
          publicContent: false, originatingAccount: primary);
      if (route.primary != primary || !eligible()) return;
      final connection = BackendPlayback(primary, activityRoute: route);
      void offer(_MusicDetail detail) {
        final video = detail.video;
        if (onPrepared == null ||
            video == null ||
            detail.claimed ||
            !identical(_preparedMusic[id], detail) ||
            !detail.isFresh(_now(), scope) ||
            !eligible() ||
            !connection.isAdmitted(database) ||
            !musicVideoAllowed(video) ||
            database.getDownloadByVideoId(id) != null) {
          return;
        }
        onPrepared(
            video.preservingMusicMetadataFrom(entry).copyWith(
                playbackConnection: connection,
                playbackSourceId: detail.handoffSource ??=
                    PreparedMusicSource()),
            primary);
      }

      // A recommendation lookup can beat the visible row's dwell timer.
      // Join that exact response without consuming the foreground handoff or
      // issuing a second metadata request. Only a cacheable answer is offered.
      if (!needed()) {
        final existing = _preparedMusic[id];
        if (existing != null && !existing.claimed && onPrepared != null) {
          if (existing.video != null) {
            offer(existing);
          } else if (existing.browse?.recommendation == true) {
            existing.onOpeningReady = () => offer(existing);
          }
        }
        return;
      }
      final detail = _beginMusicDetail(id, primary, shareWithProbe: true);
      if (detail == null) return;
      bool admitted() =>
          identical(_preparedMusic[id], detail) &&
          db.profileId == profile &&
          detail.isFresh(_now(), _musicDetailScope(primary));
      bool active() => admitted() && isCurrent();
      final lookup = detail.browse = _MusicBrowseLookup(
          active,
          () => admitted() && (isCurrent() || canHandoff?.call() == true),
          onDispatch,
          detail);
      try {
        final video = await _getVideoMetadata(id, primary,
            backendRequest: connection,
            loadObserver: VideoLoadObserver(
                isCurrent: active,
                onRetry: () {},
                admissionChanges: admissionChanges),
            preparingMusic: detail,
            metadataRetry: _MetadataRetry.none);
        if (lookup.canAcceptResponse) _offerMusicDetail(detail, video);
        offer(detail);
      } on _MetadataCancelled {
        if (identical(_preparedMusic[id], detail)) _removeMusicDetail(id);
      } on HttpRequestCancelled {
        if (identical(_preparedMusic[id], detail)) _removeMusicDetail(id);
      } finally {
        if (!lookup.sent && identical(_preparedMusic[id], detail)) {
          _removeMusicDetail(id);
        }
        if (detail.video == null) detail.measurement?.unused();
        detail.browse = null;
        lookup.finish();
      }
    } catch (_) {
      // No speculative outcome can fail playback or authorize recovery.
    } finally {
      _preloadingMusic = false;
    }
  }
}
