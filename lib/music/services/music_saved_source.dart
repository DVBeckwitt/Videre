import 'dart:convert';

import 'package:crypto/crypto.dart';

import '../../downloads/models/downloaded_video.dart';
import '../../downloads/services/download_storage.dart';
import '../../downloads/services/explicit_music_download.dart';
import '../../player/media_source.dart';
import '../../player/models/backend_playback.dart';
import '../../settings/models/db/server.dart';
import '../../utils/interfaces/db.dart';
import '../../videos/models/video.dart';
import 'linux_music_folders.dart';
import 'music_video_match.dart';

/// Pins a complete file without giving its account ownership of the queue.
final class SavedMusicFile {
  SavedMusicFile._(this._fingerprint, this._descriptor);

  final String _fingerprint;
  final String _descriptor;
  bool _verified = false;

  bool sameFile(SavedMusicFile other) =>
      other._fingerprint == _fingerprint && other._descriptor == _descriptor;

  String get resumeIdentity => sha256
      .convert(utf8.encode(jsonEncode([_fingerprint, _descriptor])))
      .toString();
}

final _catalogId = RegExp(r'^[a-zA-Z0-9_-]{11}$');

DownloadedVideo? _savedFile(IDbClient database, Video video, Server primary,
    {String? fingerprint}) {
  if (primary.profileId != database.profileId ||
      !video.canRoutePublicly ||
      !automaticMusicCandidate(video) ||
      video.musicMetadata == null ||
      video.explicitMusicDownload != null ||
      !_catalogId.hasMatch(video.videoId)) {
    return null;
  }
  final file =
      readyMusicDownload(database, video.videoId, fingerprint: fingerprint);
  final proof = file?.playbackProvenance;
  if (file == null ||
      proof == null ||
      file.sponsorSegmentsRemoved ||
      file.container != proof.container ||
      file.accountId != proof.accountId ||
      file.accountId == primary.accountId ||
      (video.lengthSeconds != null &&
          file.lengthSeconds != video.lengthSeconds)) {
    return null;
  }
  final owner = database.getAccount(proof.accountId);
  final primaryUrl = parseMediaUrl(primary.url);
  final track = file.audioTrackId;
  if (owner == null ||
      owner.profileId != database.profileId ||
      primaryUrl == null ||
      Uri.parse(primaryUrl).origin == proof.origin ||
      !proof.matchesScope(
          server: owner, contentId: video.videoId, audioOnly: true) ||
      (track != null &&
          sha256.convert(utf8.encode(track)).toString() !=
              proof.audio.audioTrackSha256)) {
    return null;
  }
  return file;
}

Future<Video?> prepareSavedMusicSource({
  required IDbClient database,
  required Video video,
  required Server primary,
  required bool Function() isCurrent,
}) async {
  final route = video.playbackConnection ?? video.backendPlayback;
  if (!supportsLocalMusicFiles ||
      !isCurrent() ||
      video.downloadPlaybackOnly ||
      video.playbackSourceId != null ||
      video.adaptiveFormats?.isNotEmpty == true ||
      video.formatStreams?.isNotEmpty == true ||
      route?.manualSelection == true ||
      route?.isInstanceFallback == true ||
      route?.activityRoute?.isPlaybackChoice == true) {
    return null;
  }
  final file = _savedFile(database, video, primary);
  if (file == null) return null;
  final fingerprint = musicDownloadFingerprint(file);
  final descriptor = await DownloadStorage().audioFileProof(file);
  if (descriptor == null ||
      !isCurrent() ||
      _savedFile(database, video, primary, fingerprint: fingerprint) == null) {
    return null;
  }
  return video.copyWith(
      downloadPlaybackOnly: true,
      playbackSourceId: SavedMusicFile._(fingerprint, descriptor),
      playbackConnection: BackendPlayback(primary),
      backendPlayback: null,
      adaptiveFormats: null,
      formatStreams: null,
      hlsUrl: null,
      dashUrl: null);
}

Future<Uri?> resolveSavedMusicFile(Video video, IDbClient database,
    {bool verifyCompletion = true}) async {
  final marker = video.playbackSourceId;
  final route = video.playbackConnection;
  if (marker is! SavedMusicFile ||
      !video.downloadPlaybackOnly ||
      route == null ||
      route.isInstanceFallback ||
      route.activityRoute?.isPlaybackChoice == true ||
      !route.isAdmitted(database)) {
    return null;
  }
  DownloadedVideo? current() => _savedFile(database, video, route.server,
      fingerprint: marker._fingerprint);
  final file = current();
  if (file == null) return null;
  final descriptor = await DownloadStorage().audioFileProof(file,
      verifyCompletion: verifyCompletion || !marker._verified);
  if (descriptor != marker._descriptor) return null;
  final Uri? uri;
  try {
    uri = file.storageUri == null
        ? Uri.file(await file.effectivePath)
        : Uri.tryParse(file.storageUri!);
  } on Exception {
    return null;
  }
  if (uri == null ||
      (file.storageUri == null || usesLinuxMusicFolders
          ? !LinuxMusicFolders.validFileUri(uri)
          : uri.scheme != 'content' || uri.host.isEmpty) ||
      !route.isAdmitted(database) ||
      current() == null) {
    return null;
  }
  marker._verified = true;
  return uri;
}
