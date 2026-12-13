import 'dart:convert';

import 'package:crypto/crypto.dart';

import '../../globals.dart' show service;
import '../../playlists/models/local_playlist_entries.dart';
import '../../playlists/models/playlist.dart';
import '../../playlists/models/playlist_reference.dart';
import '../../settings/models/db/settings.dart';
import '../../utils/interfaces/db.dart';
import '../../utils/sembast_sqflite_database.dart';
import '../../videos/models/video.dart';
import '../../videos/models/watch_video_selection.dart';
import '../models/music_library_entry.dart';
import '../models/music_version_origin.dart';
import 'cached_music.dart';

/// A local choice for a playlist row that Videre cannot edit at its source.
/// The source playlist and its occurrence IDs stay intact on subsequent loads.
class MusicPlaylistVersions {
  static const _setting = 'music-playlist-versions-v1';
  static final _stores = Expando<Map<String, MusicPlaylistVersions>>();
  static final _songId = RegExp(r'^[A-Za-z0-9_-]{11}$');
  final IDbClient _owner;
  String? _stored;
  Map<String, dynamic> _rows = {};
  Future<void> _writes = Future.value();

  factory MusicPlaylistVersions(IDbClient database) {
    final owner = database is SembastSqfDb ? database.db : database;
    return (_stores[owner] ??= {}).putIfAbsent(database.profileId,
        () => MusicPlaylistVersions._(database.forProfile(database.profileId)));
  }

  MusicPlaylistVersions._(this._owner);

  Map<String, dynamic> _read() {
    final value = _owner.getSettings(_setting)?.value;
    if (value == _stored) return _rows;
    _stored = value;
    _rows = {};
    if (value == null || value.length > musicLibraryMaximumBytes) return _rows;
    try {
      final rows = jsonDecode(value);
      if (rows is Map<String, dynamic> &&
          rows.length <= musicLibraryMaximumEntries) {
        _rows = rows;
      }
    } on FormatException {
      // Damaged preferences leave the original recordings playable.
    }
    return _rows;
  }

  ({String key, String? legacyProvisional})? _keys(
      PlaylistReference reference, Video song) {
    if (!reference.matchesOwner(_owner) ||
        (song.musicMetadata == null &&
            song.genre?.trim().toLowerCase() != 'music') ||
        song.explicitMusicDownload != null ||
        song.downloadPlaybackOnly ||
        CachedMusicPlayback.of(song) != null ||
        song.musicMetadata?.versionOrigin?.manual == true ||
        !_songId.hasMatch(song.videoId)) {
      return null;
    }
    final source = song.watchSource;
    if (source != null && source.resolve(_owner) == null) return null;
    if (reference.kind == PlaylistSourceKind.account) {
      final accountId = reference.accountId;
      final account = accountId == null ? null : _owner.getAccount(accountId);
      if (account == null ||
          Uri.tryParse(account.url)?.origin != reference.origin ||
          source != null &&
              source.asBound() != WatchVideoAccount.fromServer(account)) {
        return null;
      }
    } else if (source == null &&
        !song.canRoutePublicly &&
        (reference.kind != PlaylistSourceKind.local ||
            song.hasRestrictedWatchVisibility)) {
      return null;
    }
    // The original ID and playlist/account identifiers never enter the saved key.
    String hash(List<String>? sourceIdentity) => sha256
        .convert(utf8
            .encode(jsonEncode([reference.key, sourceIdentity, song.videoId])))
        .toString();
    final identity = source?.asBound().toJson();
    return (
      key: hash(identity),
      // An earlier beta included the marker in this key. Prefer that row if
      // both exist because it is the choice written after the stable release.
      legacyProvisional:
          identity == null ? null : hash([...identity, 'playlist'])
    );
  }

  Video forPlayback(PlaylistReference reference, Video original) {
    final rows = _read();
    if (rows.isEmpty) return original;
    final keys = _keys(reference, original);
    if (keys == null) return original;
    final row = rows[keys.legacyProvisional] ?? rows[keys.key];
    if (row is! Map || row['id'] is! String) return original;
    final id = row['id'] as String;
    if (!_songId.hasMatch(id) || id == original.videoId) return original;
    var source = WatchVideoAccount.tryParse(row['source']);
    if (row.containsKey('source') &&
        (source == null || source.resolve(_owner) == null)) {
      return original;
    }
    final songOwner = _songOwner(reference, original);
    if (songOwner != null && songOwner.asBound() != source?.asBound()) {
      return original;
    }
    if (original.hasRestrictedWatchVisibility ||
        songOwner?.isProvisionalPlaylistOrigin == false) {
      source = source?.asBound();
    }
    final storedOrigin = MusicVersionOrigin.decode(row['origin'], id);
    final origin = row['manual'] == true
        ? const MusicVersionOrigin.manual()
        : storedOrigin != null && storedOrigin.originalId == original.videoId
            ? storedOrigin
            : MusicVersionOrigin.automatic(original.videoId,
                publiclyListed: original.canRoutePublicly,
                account:
                    songOwner ?? (original.canRoutePublicly ? null : source));
    // Start a fresh metadata lookup for this ID. Transport, timed metadata and
    // old decoder/download tokens belong to the original upload.
    return Video(
        videoId: id,
        musicMetadata: original.musicMetadata?.withVersionOrigin(origin),
        title: original.title,
        author: original.author,
        lengthSeconds: row['seconds'] is int ? row['seconds'] as int : null,
        videoThumbnails: original.videoThumbnails,
        queueEntryId: original.queueEntryId,
        index: original.index,
        indexId: original.indexId,
        isListed: source == null,
        watchSource: source);
  }

  /// During the first repaired playback, the queue still holds the original
  /// row while its editable local playlist already contains the new upload.
  Video? savedRecording(
      PlaylistReference reference, Video original, String playedId) {
    final projected = forPlayback(reference, original);
    if (projected.videoId == playedId) return projected;
    if (reference.kind != PlaylistSourceKind.local ||
        !reference.matchesOwner(_owner) ||
        original.queueEntryId == null) {
      return null;
    }
    final playlist = service
        .getLocalPlaylists(database: _owner)
        .where((list) =>
            list.playlistId == reference.playlistId && !list.isEditLocked)
        .firstOrNull;
    final row = playlist?.videos
        .where((entry) =>
            entry.videoId == playedId &&
            matchesLocalPlaylistEntryKey(reference.playlistId, entry,
                original.videoId, original.queueEntryId,
                followReplacedRecording: true))
        .firstOrNull;
    if (row == null ||
        (row.watchSource != null && row.watchSource!.resolve(_owner) == null) ||
        (original.watchSource != null &&
            original.watchSource != row.watchSource)) {
      return null;
    }
    return row.copyWith(queueEntryId: original.queueEntryId);
  }

  WatchVideoAccount? _songOwner(PlaylistReference reference, Video original) {
    if (original.watchSource != null ||
        reference.kind != PlaylistSourceKind.account) {
      return original.watchSource;
    }
    final account = reference.resolveServer(_owner);
    return account == null ? null : WatchVideoAccount.fromServer(account);
  }

  Future<void> remember(
      PlaylistReference reference, Video original, Video replacement,
      {required String playedId, required bool Function() isCurrent}) {
    final write = _writes.then((_) async {
      final keys = _keys(reference, original);
      if (keys == null ||
          !isCurrent() ||
          !_songId.hasMatch(replacement.videoId)) {
        return;
      }
      if (reference.kind == PlaylistSourceKind.local &&
          !service.getLocalPlaylists(database: _owner).any((playlist) =>
              playlist.playlistId == reference.playlistId &&
              playlist.isEditLocked &&
              playlist.videos
                  .any((entry) => entry.videoId == original.videoId))) {
        return;
      }
      final previous = forPlayback(reference, original);
      final manual = replacement.musicMetadata?.versionOrigin?.manual == true;
      if ((!manual && previous.musicMetadata?.versionOrigin?.manual == true) ||
          previous.videoId != playedId ||
          previous.videoId == replacement.videoId) {
        return;
      }
      final songOwner = _songOwner(reference, original);
      final source = replacement.watchSource ?? songOwner;
      if ((source == null && !replacement.canRoutePublicly) ||
          (source != null && source.resolve(_owner) == null) ||
          (songOwner != null && songOwner.asBound() != source?.asBound())) {
        return;
      }
      final rows = Map.of(_read());
      rows.remove(keys.legacyProvisional);
      if (replacement.videoId == original.videoId) {
        rows.remove(keys.key);
      } else {
        rows[keys.key] = {
          'id': replacement.videoId,
          if (manual) 'manual': true,
          if (replacement.musicMetadata?.versionOrigin case final origin?
              when !origin.manual && origin.originalId == original.videoId)
            'origin': origin.encode(),
          if (source != null) 'source': source.toJson(),
          if (replacement.lengthSeconds case final seconds? when seconds > 0)
            'seconds': seconds,
        };
      }
      final encoded = jsonEncode(rows);
      if (rows.length <= musicLibraryMaximumEntries &&
          utf8.encode(encoded).length <= musicLibraryMaximumBytes) {
        await _owner.saveSetting(SettingsValue(_setting, encoded));
      }
    });
    _writes = write.catchError((Object _) {});
    return write;
  }
}
