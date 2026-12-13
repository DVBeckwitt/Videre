part of '../../service.dart';

// Keep playback URLs out of catalog rows, persisted history and the browse
// cache. A raw detail can instead be handed to one new, admitted primary
// request. No transport, credentials, route budget or approval is transferred.
typedef _MusicDetailScope = (IDbClient, int, int, int, Server);

class _MusicDetail {
  static const lifetime = Duration(seconds: 30);
  static const limit = 16;
  final _MusicDetailScope scope;
  final DateTime started;
  DateTime? until;
  Video? video;
  Object? source;
  Timer? expiry;

  _MusicDetail(this.scope, this.started);

  bool isFresh(DateTime now, _MusicDetailScope? current) =>
      current == scope &&
      !now.isBefore(started) &&
      now.isBefore(until ?? started.add(lifetime));
}

extension _PreparedMusicMetadata on Service {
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

  _MusicDetail? _removeMusicDetail(String id) {
    final entry = _preparedMusic.remove(id);
    entry?.expiry?.cancel();
    return entry;
  }

  void _expireMusicDetail(String id, _MusicDetail detail, Duration duration) {
    detail.expiry?.cancel();
    detail.expiry = Timer(duration, () {
      if (identical(_preparedMusic[id], detail)) _removeMusicDetail(id);
    });
  }

  _MusicDetail? _beginMusicDetail(String id, Server server) {
    if (Service._recordingId.stringMatch(id) != id) return null;
    final scope = _musicDetailScope(server);
    if (scope == null) return null;
    _removeMusicDetail(id);
    if (_preparedMusic.length >= _MusicDetail.limit) {
      _removeMusicDetail(_preparedMusic.keys.first);
    }
    // The marker suppresses redundant focus requests even if a server
    // prohibits reuse. Pending lookups cannot be borrowed by a selection.
    final detail = _preparedMusic[id] = _MusicDetail(scope, _now());
    _expireMusicDetail(id, detail, _MusicDetail.lifetime);
    return detail;
  }

  DateTime? _musicResponseExpiry(Response response) {
    if (response.statusCode != 200 ||
        response.bodyBytes.length > 512 * 1024 ||
        response.headers['pragma']?.toLowerCase().contains('no-cache') ==
            true) {
      return null;
    }
    final policy = _responseCachePolicy(response);
    if (!policy.allowed) return null;
    final age = policy.maxAge;
    return _now().add(age != null && age < _MusicDetail.lifetime
        ? age
        : _MusicDetail.lifetime);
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
  }

  Future<void> _preloadMusicDetail(
      Video entry, bool Function() isCurrent) async {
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
      bool needed() =>
          current() &&
          _preparedMusic[id]?.isFresh(_now(), scope) != true &&
          musicSpeculationCooldown(primary) == null &&
          !_backendHealth.hasRecentInstanceStartupFailure(primary) &&
          !MusicAvailabilityHistory.forConnection(db, primary)
              .recentlyMissing(id);
      if (!needed()) return;
      final owner = musicCacheOwnerDescriptor(primary);
      if (owner == null ||
          await PlaybackCache.musicOpening(owner, id,
                  currentRangesOnly: true) ==
              MusicOpeningState.complete ||
          !needed()) {
        return;
      }
      // Bind this read to just the admitted account. Use the same metadata
      // policy, timeout and redirect guards as playback, with retries off.
      final route = await ActivityInstanceRoute.resolve(
          database, InstanceActivity.music,
          publicContent: false, originatingAccount: primary);
      if (route.primary != primary || !needed()) return;
      final detail = _beginMusicDetail(id, primary);
      if (detail == null) return;
      bool active() => current() && identical(_preparedMusic[id], detail);
      final video = await _getVideoMetadata(id, primary,
          backendRequest: BackendPlayback(primary, activityRoute: route),
          loadObserver: VideoLoadObserver(isCurrent: active, onRetry: () {}),
          preparingMusic: detail,
          metadataRetry: _MetadataRetry.none);
      if (active()) _offerMusicDetail(detail, video);
    } catch (_) {
      // No speculative outcome can fail playback or authorize recovery.
    } finally {
      _preloadingMusic = false;
    }
  }
}
