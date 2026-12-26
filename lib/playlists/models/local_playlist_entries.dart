import 'dart:convert';

import 'package:uuid/uuid.dart';

import '../../videos/models/video.dart';
import '../../music/models/music_version_origin.dart';
import '../../videos/models/watch_video_selection.dart';
import 'playlist.dart';
import 'playlist_reference.dart';

final _storedEntryId = RegExp(r'^[A-Za-z0-9_-]{1,128}$');
final _migratedEntryId = RegExp(r'^legacy-[a-f0-9-]{36}$');

/// Local settings keep account references separate from remote playlist JSON.
Playlist decodeStoredLocalPlaylist(Map<String, dynamic> row) {
  final playlist = Playlist.fromJson(row);
  final videos = row['videos'];
  if (!playlist.isLocal || videos is! List) return playlist;
  final decoded = playlist.videos;
  List<Video>? restored;
  for (var index = 0; index < videos.length; index++) {
    final stored = videos[index] as Map;
    final source = stored['watchSource'];
    final origin = stored['versionOrigin'];
    if (source == null && origin == null) continue;
    final video = decoded[index];
    restored ??= decoded.toList(growable: false);
    restored[index] = video.copyWith(
        musicMetadata: origin == null
            ? video.musicMetadata
            : video.musicMetadata?.withVersionOrigin(
                MusicVersionOrigin.decode(origin, video.videoId)),
        watchSource: WatchVideoAccount.tryParse(source));
  }
  return restored == null ? playlist : playlist.copyWith(videos: restored);
}

Map<String, Object?> encodeStoredLocalPlaylist(Playlist playlist) => {
      ...playlist.toJson(),
      'videos': [
        for (final video in playlist.videos)
          {
            ...video.toJson(),
            if (video.musicMetadata?.versionOrigin case final origin?)
              'versionOrigin': origin.encode(),
            if (video.watchSourceForStorage case final source?)
              'watchSource': source.toJson(),
          },
      ],
    };

String _migrateEntryId(String playlistId, String oldQueueKey, [int salt = 0]) =>
    'legacy-${const Uuid().v5(Namespace.url.value, jsonEncode([
              playlistId,
              oldQueueKey,
              salt
            ]))}';

String? _usableEntryId(Object? id, Object? videoId) =>
    id is String && id != videoId && _storedEntryId.hasMatch(id) ? id : null;

/// Check already-migrated entries without constructing and copying each Video.
/// Unrecognized rows go through the normal playlist decoder and migration.
bool storedPlaylistEntriesHaveIds(Map<String, dynamic> playlist) {
  final videos = playlist['videos'];
  if (videos == null) return true;
  if (videos is! List) return false;
  final seen = <String>{};
  for (final video in videos) {
    if (video is! Map || video['videoId'] is! String) return false;
    final id = _usableEntryId(video['indexId'], video['videoId']);
    if (id == null || !seen.add(id)) return false;
  }
  return true;
}

/// Persist one unique indexId per local occurrence. Deriving legacy IDs from
/// the full original order lets older saved queue keys identify the same copy.
Playlist normalizeLocalPlaylistEntries(Playlist playlist) {
  if (!playlist.isLocal) return playlist;
  // Old portable backups assigned the recording ID to every copy.
  String? usableId(Video video) => _usableEntryId(video.indexId, video.videoId);

  final reserved = playlist.videos.map(usableId).nonNulls.toSet();
  final seen = <String>{};
  List<Video>? originalQueue;
  var migrated = false;
  final videos = <Video>[];
  for (final (index, video) in playlist.videos.indexed) {
    final current = usableId(video);
    if (current != null && seen.add(current)) {
      videos.add(video);
      continue;
    }
    originalQueue ??= assignPlaylistEntryIds(playlist.videos.map(
        (v) => v.queueEntryId == null ? v : v.copyWith(queueEntryId: null)));
    final oldQueueKey = originalQueue[index].queueEntryId!;
    var salt = 0;
    var id = _migrateEntryId(playlist.playlistId, oldQueueKey);
    while (!reserved.add(id)) {
      id = _migrateEntryId(playlist.playlistId, oldQueueKey, ++salt);
    }
    migrated = true;
    videos.add(video.copyWith(indexId: id, queueEntryId: null));
  }
  return migrated ? playlist.copyWith(videos: videos) : playlist;
}

/// Match the current key or the key saved before a legacy row was migrated.
bool matchesLocalPlaylistEntryKey(
    String playlistId, Video candidate, String videoId, String? queueKey,
    {bool followReplacedRecording = false}) {
  if (queueKey == null ||
      candidate.videoId != videoId && !followReplacedRecording) {
    return false;
  }
  if ((candidate.queueEntryId ?? playlistSourceEntryId(candidate)) ==
      queueKey) {
    return true;
  }
  final id = candidate.indexId;
  if (followReplacedRecording &&
      id != null &&
      playlistSourceEntryId(Video(videoId: videoId, indexId: id)) == queueKey) {
    return true;
  }
  return id != null &&
      _migratedEntryId.hasMatch(id) &&
      queueKey.startsWith('playlist:') &&
      id == _migrateEntryId(playlistId, queueKey);
}

/// Preserve destination order and merge explicit identities. A historical
/// backup lacks original identities, so use each unmatched destination copy
/// once when comparing its repeated recordings.
Playlist mergeLocalPlaylistEntries(
    Playlist existing, Playlist imported, Set<String> unidentifiedIds) {
  final existingIds = existing.videos.map((video) => video.indexId!).toSet();
  final incomingIds = imported.videos.map((video) => video.indexId!).toSet();
  final unmatched = <String, int>{};
  for (final video in existing.videos) {
    if (!incomingIds.contains(video.indexId)) {
      unmatched.update(video.videoId, (count) => count + 1, ifAbsent: () => 1);
    }
  }
  final videos = [...existing.videos];
  for (final video in imported.videos) {
    final id = video.indexId!;
    if (existingIds.contains(id)) continue;
    final count = unmatched[video.videoId] ?? 0;
    if (count > 0 && unidentifiedIds.contains(id)) {
      unmatched[video.videoId] = count - 1;
      continue;
    }
    videos.add(video);
  }
  return existing.copyWith(videos: videos, videoCount: videos.length);
}
