import '../../downloads/services/download_storage.dart';
import '../../player/models/backend_playback.dart';
import '../../player/models/local_music_playback.dart';
import '../../settings/models/db/server.dart';
import '../../settings/models/db/settings.dart';
import '../../utils/interfaces/db.dart';
import '../../videos/models/video.dart';
import '../models/local_music_track.dart';
import 'local_music_library.dart';
import 'music_local_match.dart';

String _serverKey(String videoId) => 'music.preferServer.$videoId';

bool prefersServerForSong(IDbClient database, String videoId) =>
    database.getSettings(_serverKey(videoId))?.value == 'true';

bool musicPrefersServer(IDbClient database, Video video) =>
    video.musicMetadata != null &&
    video.explicitMusicDownload == null &&
    !isLocalMusicPlaybackId(video.videoId) &&
    prefersServerForSong(database, video.videoId);

Future<void> setMusicPrefersServer(
    IDbClient database, Video video, bool preferServer) async {
  final key = _serverKey(video.videoId);
  if (preferServer) {
    await database.saveSetting(SettingsValue(key, 'true'));
  } else {
    await database.deleteSetting(key);
  }
}

/// A device match keeps the online song's ID, metadata and queue occurrence.
class MatchedMusicFile {
  const MatchedMusicFile(this.track);
  final LocalMusicTrack track;
}

Future<void> warmMusicLibrary() async {
  if (!supportsLocalMusicFiles) return;
  final library = LocalMusicLibrary.instance;
  await library.initialize();
  if (library.enabled &&
      !library.unavailable &&
      !library.loaded &&
      !library.busy) {
    await library.refresh();
  }
}

// Shared downloads can also appear in MediaStore under another URI. Do not
// bypass the saved rendition checks by matching the same bytes by title.
Future<bool> _unmanagedTrack(IDbClient database, LocalMusicLibrary library,
    LocalMusicTrack track, bool Function() current) async {
  final possible = database.getAllDownloads().where((file) {
    if (file.storageUri == null || !file.audioOnly) return false;
    if (file.storageUri == track.uri) return true;
    if (!file.downloadComplete) return false;
    final length = file.playbackProvenance?.byteLength;
    return length == null ||
        track.sizeBytes == null ||
        length == track.sizeBytes;
  }).toList();
  if (possible.isEmpty) return true;
  if (possible.any((file) => file.storageUri == track.uri)) return false;
  final probes = await DownloadStorage()
      .probeSharedAudioFiles(database.profileId, possible);
  if (!current() || probes.length != possible.length) return false;
  final aliases =
      await library.verifiedDownloadAliases(probes, isCurrent: current);
  return aliases != null &&
      !aliases.values.any((tracks) => tracks.contains(track));
}

Future<Video?> prepareMatchedMusicFile({
  required IDbClient database,
  required Video video,
  required Server primary,
  required bool Function() isCurrent,
}) async {
  if (!supportsLocalMusicFiles ||
      !isCurrent() ||
      primary.profileId != database.profileId) {
    return null;
  }
  final library = LocalMusicLibrary.instance;
  if (!library.loaded || library.scanning) return null;
  final track = matchLocalMusic(video, library.visibleTracks);
  if (track == null || !isCurrent()) return null;
  final root = library.approvedRootForTrack(track);
  if (root == null || library.isProviderUnreachable(root)) return null;
  if (usesLinuxMusicFolders && !await library.fileIsCurrent(track)) return null;
  if (!await _unmanagedTrack(database, library, track, isCurrent) ||
      !isCurrent()) {
    return null;
  }
  if (root.isDocumentProvider && !await library.canSeekProviderTrack(track)) {
    return null;
  }
  if (!isCurrent() ||
      !identical(library.visibleTrackById(track.playbackId), track) ||
      library.approvedRootForTrack(track) == null) {
    return null;
  }
  return video.copyWith(
      downloadPlaybackOnly: true,
      playbackSourceId: MatchedMusicFile(track),
      playbackConnection: BackendPlayback(primary),
      backendPlayback: null,
      adaptiveFormats: null,
      formatStreams: null,
      hlsUrl: null,
      dashUrl: null);
}

Future<LocalMusicTrack?> resolveMatchedMusicFile(
    Video video, IDbClient database) async {
  final marker = video.playbackSourceId;
  if (marker is! MatchedMusicFile ||
      !video.downloadPlaybackOnly ||
      musicPrefersServer(database, video) ||
      video.playbackConnection?.isAdmitted(database) != true) {
    return null;
  }
  final library = LocalMusicLibrary.instance;
  final track = marker.track;
  if (usesLinuxMusicFolders && !await library.fileIsCurrent(track)) return null;
  final root = library.approvedRootForTrack(track);
  return root != null &&
          !library.isProviderUnreachable(root) &&
          identical(library.visibleTrackById(track.playbackId), track)
      ? track
      : null;
}
