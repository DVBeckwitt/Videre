import 'dart:convert';

import '../../globals.dart';
import '../../network/activity_instance_route.dart';
import '../../network/network_proxy.dart';
import '../../playlists/models/playlist_reference.dart';
import '../../settings/models/instance_activity_preferences.dart';
import '../../videos/models/video.dart';
import '../../videos/models/watch_video_selection.dart';
import '../models/music_alternate_upload.dart';
import '../models/music_collection.dart';
import '../models/music_version_origin.dart';
import 'cached_music.dart';
import 'music_catalog_service.dart';
import 'music_recommendation_playability.dart';
import 'music_video_match.dart';
import 'music_visibility.dart';

/// A scan never changes membership. Indices refer to the complete source order,
/// including non-song entries, so repeated songs can be approved independently.
class MusicPlaylistRepair {
  final PlaylistReference reference;
  final List<Video> songs;
  final bool Function() isCurrent;
  final Future<bool> Function(Video, bool Function()) hasOfflineSource;
  final _catalog = musicCatalogService;
  final _api = service;
  final _database = db;
  final _revision = service.sessionRevision;
  final _proxy = NetworkProxy.instance.revision;
  final _activity = InstanceActivityPreferences.revision.value;
  final _playability =
      MusicRecommendationPlayability.forProfile(db, db.profileId);
  final _visibility = MusicVisibility.forProfile(db, db.profileId);
  late final _failures = _playability.routeFailureRevision;
  late final ActivityInstanceRoute _route;
  ActivityInstanceRoute? _legacyRoute;
  final _proposals = <int, Video?>{};

  MusicPlaylistRepair(this.reference, this.songs,
      {required this.isCurrent, required this.hasOfflineSource});

  static final _songId = RegExp(r'^[A-Za-z0-9_-]{11}$');

  static bool eligible(Video song) =>
      _songId.hasMatch(song.videoId) &&
      song.musicMetadata != null &&
      !song.hasRestrictedWatchVisibility &&
      song.watchSource?.isProvisionalPlaylistOrigin != false &&
      song.explicitMusicDownload == null &&
      !song.downloadPlaybackOnly &&
      CachedMusicPlayback.of(song) == null &&
      musicVideoAllowed(song);

  bool _visible(Video song) =>
      !_visibility.isHiddenInPlaylist(reference, song.videoId);

  bool get current =>
      isCurrent() &&
      identical(_database, db) &&
      identical(service, _api) &&
      identical(musicCatalogService, _catalog) &&
      reference.matchesOwner(db) &&
      service.sessionRevision == _revision &&
      !NetworkProxy.instance.isChanging &&
      NetworkProxy.instance.revision == _proxy &&
      InstanceActivityPreferences.revision.value == _activity;

  bool _active() =>
      current &&
      _route.isCurrentPrimary() &&
      _route.hasCurrentPreference &&
      _legacyRoute?.isCurrentPrimary() != false;

  bool _deferred(Video? song) {
    final primary = song?.canRoutePublicly == false
        ? _legacyRoute?.primary ?? _route.primary
        : _route.primary;
    final destination = song?.playbackConnection?.server ??
        song?.watchSource?.resolve(db) ??
        primary;
    return _playability.routeFailureRevision != _failures ||
        _api.musicSpeculationCooldown(destination) != null;
  }

  void _check([Video? song]) {
    if (!_active() || song != null && !_visible(song)) {
      throw const MusicPlaylistAccessChanged();
    }
    if (song?.watchSource != null && song!.watchSource!.resolve(db) == null) {
      throw const MusicPlaylistAccessChanged();
    }
    if (_deferred(song)) {
      throw const MusicCatalogConnectionFailure('Music verification deferred.');
    }
  }

  Future<bool> _missing(Video song) async {
    _check(song);
    final status =
        await _catalog.checkRecordingSource(song, isCurrent: _active);
    _check(song);
    if (status != MusicRecordingAvailability.missing) return false;
    final offline = await hasOfflineSource(song, _active);
    _check(song);
    return !offline;
  }

  bool _admitted(Video original, Video upload) {
    final route = upload.playbackConnection;
    final owner = original.watchSource != null
        ? original.watchSource!.resolve(db)
        : original.canRoutePublicly
            ? _route.primary
            : _legacyRoute?.primary;
    return route != null &&
        route.isAdmitted(db) &&
        owner != null &&
        route.matchesConnection(owner) &&
        (upload.watchSource == null ||
            upload.watchSource!.asBound() ==
                WatchVideoAccount.fromServer(route.server)) &&
        _visible(upload) &&
        _songId.hasMatch(upload.videoId) &&
        original.videoId != upload.videoId &&
        original.indexId != upload.videoId &&
        musicVideoAllowed(upload);
  }

  Future<bool> _opens(Video song, Video candidate) async {
    _check(candidate);
    bool valid() => _active() && _admitted(song, candidate);
    if (!valid()) return false;
    final verified = await _playability.verifyPreparedOpening(
        candidate, candidate.playbackConnection!,
        isCurrent: valid);
    _check(candidate);
    return verified && valid();
  }

  Future<Video?> _match(Video song, {Video? reviewed}) async {
    final identity =
        MusicVideoRecording.fromSong(song, allowMissingDuration: true);
    if (identity == null) return null;
    var result = await _catalog.findAlternateUploads(song, isCurrent: _active);
    while (true) {
      _check(song);
      if (result.status == MusicAlternateUploadStatus.exhausted) return null;
      if (result.status != MusicAlternateUploadStatus.ready &&
          result.status != MusicAlternateUploadStatus.choose) {
        throw result.failure ??
            const MusicCatalogConnectionFailure('Music lookup stopped.');
      }
      for (final candidate in [
        if (result.automatic case final upload?) upload,
        ...result.choices
      ]) {
        if (reviewed != null &&
                (candidate.videoId != reviewed.videoId ||
                    candidate.title != reviewed.title ||
                    candidate.author != reviewed.author ||
                    candidate.isListed != reviewed.isListed ||
                    candidate.lengthSeconds != reviewed.lengthSeconds) ||
            !_admitted(song, candidate) ||
            identity.matchAudio(candidate, fullMetadata: true) ==
                AudioUploadMatch.rejected) {
          continue;
        }
        // An unlisted or unknown-origin ID must never become publicly routable
        // just because the matching search itself succeeded.
        final source = song.watchSource ??
            candidate.watchSource ??
            (!candidate.canRoutePublicly
                ? WatchVideoAccount.fromServer(
                    candidate.playbackConnection!.server)
                : null);
        final upload = candidate.copyWith(
          watchSource: source,
          musicMetadata: candidate.resolveMusicMetadata(
              candidate.musicMetadata ?? song.musicMetadata!),
        );
        if (reviewed != null &&
            (upload.watchSource != reviewed.watchSource ||
                upload.musicMetadata?.artist !=
                    reviewed.musicMetadata?.artist ||
                upload.musicMetadata?.album != reviewed.musicMetadata?.album)) {
          return null;
        }
        if (await _opens(song, upload)) return upload;
      }
      final remaining = result.remainingCandidates;
      if (remaining == null || !remaining.hasNext) return null;
      result = await remaining.next(_active);
    }
  }

  /// Walk one occurrence at a time. A connection-wide failure stops the scan
  /// instead of turning an outage into a list of replacement suggestions.
  Future<Map<int, Video?>> scan(
      void Function(int checked, int total) progress) async {
    if (!current) throw const MusicPlaylistAccessChanged();
    _route = await ActivityInstanceRoute.resolve(db, InstanceActivity.music,
        publicContent: true, allowSharedBackups: false);
    _check();
    final indices = [
      for (final (index, song) in songs.indexed)
        if (_visible(song) && eligible(song)) index,
    ];
    if (indices.isEmpty) {
      throw const MusicCatalogException('No eligible songs to verify.');
    }
    final seen = <(String, WatchVideoAccount?, bool?), bool>{};
    final matches = <String, Video?>{};
    progress(0, indices.length);
    for (final (checked, index) in indices.indexed) {
      final song = songs[index];
      if (song.watchSource == null && !song.canRoutePublicly) {
        // Legacy playlist members omit listing proof. They must stay on the
        // selected account even when Music has a different public primary.
        _legacyRoute ??= await ActivityInstanceRoute.resolve(
            db, InstanceActivity.music,
            publicContent: false, allowSharedBackups: false);
      }
      _check(song);
      final key = (song.videoId, song.watchSource, song.isListed);
      if (seen[key] ??= await _missing(song)) {
        final label = jsonEncode([
          song.videoId,
          song.watchSource?.toJson(),
          song.isListed,
          song.musicMetadata!.toJson(),
          song.lengthSeconds,
          song.authorId,
        ]);
        if (!matches.containsKey(label)) matches[label] = await _match(song);
        _proposals[index] = matches[label];
      }
      _check(song);
      progress(checked + 1, indices.length);
    }
    return Map.unmodifiable(_proposals);
  }

  Future<Map<int, Video>> recheck(Map<int, Video> approved) async {
    final replacements = <int, Video>{};
    for (final MapEntry(key: index, value: upload) in approved.entries) {
      if (!identical(upload, _proposals[index])) {
        throw const MusicPlaylistAccessChanged();
      }
      final original = songs[index];
      _check(upload);
      if (!eligible(original) ||
          !_admitted(original, upload) ||
          !await _missing(original)) {
        throw const MusicCatalogException('Recording availability changed.');
      }
      // A previously signed audio URL can still open after the upload has
      // changed access, credits or renditions. Repeat the scoped lookup.
      final fresh = await _match(original, reviewed: upload);
      if (fresh == null) {
        throw const MusicCatalogException('The replacement changed.');
      }
      replacements[index] = fresh.copyWith(
          musicMetadata: fresh.musicMetadata!
              .withVersionOrigin(const MusicVersionOrigin.manual()));
    }
    return replacements;
  }

  bool canSave(Map<int, Video> replacements) =>
      _active() &&
      replacements.isNotEmpty &&
      replacements.entries.every((entry) {
        final source = songs[entry.key];
        return _visible(source) &&
            !_deferred(source) &&
            !_deferred(entry.value) &&
            eligible(source) &&
            _admitted(source, entry.value);
      });

  /// Never edit a remote playlist. Before creating a local copy, verify that
  /// the saved public collection still has the same ordered membership.
  Future<void> verifyCollection(MusicCollection expected) async {
    _check();
    final live = await _catalog.getSavedPlaylistProgressively(
        reference.playlistId,
        isCurrent: _active,
        forceRefresh: true,
        onProgress: (_) {});
    _check();
    if (live.id != expected.id ||
        !live.loadingComplete ||
        live.isListed != true ||
        live.catalogAccount != expected.catalogAccount ||
        live.title != expected.title ||
        live.videoCount != expected.videoCount ||
        live.tracks.length != songs.length) {
      throw const MusicPlaylistAccessChanged();
    }
    for (final (index, track) in live.tracks.indexed) {
      final original = songs[index];
      if (!_visible(original) ||
          track.videoId != original.videoId ||
          track.playlistIndexId != original.indexId ||
          track.isListed != original.isListed ||
          track.watchSource != original.watchSource ||
          track.title != original.title ||
          track.musicMetadata.artist != original.musicMetadata?.artist ||
          track.durationSeconds != original.lengthSeconds ||
          track.paid != original.paid ||
          track.premium != original.premium) {
        throw const MusicPlaylistAccessChanged();
      }
    }
  }
}
