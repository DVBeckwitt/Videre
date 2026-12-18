part of '../../service.dart';

class _RecentMusicDetail {
  static const lifetime = Duration(minutes: 2);
  static const limit = 6;
  final _MusicDetailScope scope;
  final Video video;
  final int request;
  final DateTime staged;
  final DateTime until;
  Object source;
  bool confirmed = false;
  late final Timer expiry;

  _RecentMusicDetail(this.scope, this.video, this.request, this.staged,
      this.until, this.source);

  bool isFresh(DateTime now) => !now.isBefore(staged) && now.isBefore(until);
}

final _playbackPathExpiry =
    RegExp(r'/expires?[=/]([^/]*)', caseSensitive: false);

/// Bound reuse by the original signed URLs, leaving time for a foreground open.
DateTime? _playbackStreamExpiry(
    Iterable<String> urls, DateTime until, DateTime now) {
  for (final url in urls) {
    final uri = Uri.tryParse(url);
    if (uri == null) return null;
    final Map<String, List<String>> query;
    try {
      query = uri.queryParametersAll;
    } on FormatException {
      return null;
    }
    final expiries = [
      for (final field in query.entries)
        if (const {'expire', 'expires'}.contains(field.key.toLowerCase()))
          ...field.value,
      for (final match in _playbackPathExpiry.allMatches(uri.path)) match[1]!,
    ];
    for (final expiry in expiries) {
      final seconds = int.tryParse(expiry);
      if (seconds == null ||
          seconds <= now.millisecondsSinceEpoch ~/ 1000 + 5) {
        return null;
      }
      if (seconds <= until.millisecondsSinceEpoch ~/ 1000 + 5) {
        until = DateTime.fromMillisecondsSinceEpoch((seconds - 5) * 1000,
            isUtc: true);
      }
    }
  }
  return until;
}

extension _RecentMusicMetadata on Service {
  DateTime? _recentMusicResponseExpiry(Response response) {
    if (response.headers['cache-control']?.toLowerCase().contains('private') ==
        true) {
      return null;
    }
    return _musicResponseExpiry(response, maximum: _RecentMusicDetail.lifetime);
  }

  bool _recentMusicRouteIsCurrent(
          BackendPlayback? route, _MusicDetailScope scope) =>
      route != null &&
      route.retryIndex == 0 &&
      !route.isInstanceFallback &&
      !route.manualSelection &&
      route.activityRoute?.isPlaybackChoice != true &&
      route.activityRoute?.hasCurrentPreference != false &&
      route.isAdmitted(db) &&
      _musicDetailScope(route.server) == scope;

  bool _recentMusicDetailIsCurrent(
          _RecentMusicDetail detail, BackendPlayback? route) =>
      detail.isFresh(_now()) &&
      _recentMusicRouteIsCurrent(route, detail.scope) &&
      musicVideoAllowed(detail.video);

  bool _hasRecentMusicDetail(String id, _MusicDetailScope scope) {
    final detail = _recentMusic[id];
    return detail != null &&
        detail.confirmed &&
        detail.scope == scope &&
        detail.isFresh(_now()) &&
        musicVideoAllowed(detail.video);
  }

  void _removeRecentMusicDetail(String id) {
    _recentMusic.remove(id)?.expiry.cancel();
    if (_clearRecentMusicOnPrivacyChange case final listener?
        when _recentMusic.isEmpty) {
      musicHistoryPrivacyRevision.removeListener(listener);
      _clearRecentMusicOnPrivacyChange = null;
    }
  }

  void _clearRecentMusicDetails() {
    for (final id in _recentMusic.keys.toList()) {
      _removeRecentMusicDetail(id);
    }
  }

  void _discardRecentMusicDetail(Video video) {
    final detail = _recentMusic[video.videoId];
    if (detail != null && identical(detail.source, video.playbackSourceId)) {
      _removeRecentMusicDetail(video.videoId);
    }
  }

  DateTime? _recentMusicStreamExpiry(
      Video video, Server server, DateTime until, DateTime now) {
    final streams = collectAudioStreamSources(
        video, (url) => proxiedPlaybackMediaUrl(url, server),
        music: true);
    if (streams.adaptive.isEmpty && streams.combined.isEmpty) return null;
    return _playbackStreamExpiry(
        streams.adaptive.keys.followedBy(streams.combined), until, now);
  }

  void _stageRecentMusicDetail(
      Video video,
      Object source,
      BackendPlayback route,
      _MusicDetailScope scope,
      int request,
      DateTime responseUntil) {
    final id = video.videoId;
    final now = _now();
    if ((_recentMusic[id]?.request ?? 0) > request ||
        !_recentMusicRouteIsCurrent(route, scope) ||
        !isKnownPublicRecording(video) ||
        video.title?.trim().isNotEmpty != true ||
        !automaticMusicCandidate(video) ||
        !musicVideoAllowed(video) ||
        !now.isBefore(responseUntil)) {
      return;
    }
    final until =
        _recentMusicStreamExpiry(video, route.server, responseUntil, now);
    if (until == null) return;
    _removeRecentMusicDetail(id);
    if (_recentMusic.length >= _RecentMusicDetail.limit) {
      _removeRecentMusicDetail(_recentMusic.keys.first);
    }
    final detail =
        _RecentMusicDetail(scope, video, request, now, until, source);
    _recentMusic[id] = detail;
    detail.expiry = Timer(until.difference(now), () {
      if (identical(_recentMusic[id], detail)) _removeRecentMusicDetail(id);
    });
    if (_clearRecentMusicOnPrivacyChange == null) {
      final clear = _clearRecentMusicDetails;
      _clearRecentMusicOnPrivacyChange = clear;
      musicHistoryPrivacyRevision.addListener(clear);
    }
  }

  Video? _reuseRecentMusicDetail(String id, BackendPlayback route) {
    final detail = _recentMusic[id];
    if (detail == null) return null;
    if (!_recentMusicDetailIsCurrent(detail, route) ||
        MusicAvailabilityHistory.forConnection(db, route.server)
            .recentlyMissing(id)) {
      _removeRecentMusicDetail(id);
      return null;
    }
    if (!detail.confirmed) {
      _removeRecentMusicDetail(id);
      return null;
    }
    final source = detail.source = RecentMusicSource();
    return detail.video.copyWith(playbackSourceId: source);
  }
}
