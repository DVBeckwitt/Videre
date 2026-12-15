import 'dart:convert';

import 'package:crypto/crypto.dart';

import '../../utils/interfaces/db.dart';
import '../models/downloaded_video.dart';

final _downloadHash = RegExp(r'^[a-f0-9]{64}$');
final _fileFingerprint = RegExp(r'^v2:([a-f0-9]{64}):([a-f0-9]{64})$');

/// Pin the file's owner and rendition without putting storage locations or
/// connection details in a playback session.
String musicDownloadFingerprint(DownloadedVideo file) => sha256
    .convert(utf8.encode(jsonEncode([
      file.profileId,
      file.accountId,
      file.videoId,
      file.folderUri,
      file.storageUri,
      file.audioOnly,
      file.musicFormat?.name,
      file.container?.name,
      file.quality,
      file.audioTrackId,
      file.playbackProvenance?.toJson(),
      // Existing sessions keep their fingerprint for the full recording. A
      // different physical edit cannot resume at the previous file's time.
      if (file.sponsorEditSignature != null) file.sponsorEditSignature,
    ])))
    .toString();

/// The device browser also pins the native proof for the file it listed.
String? musicDownloadFileFingerprint(DownloadedVideo file, String proof) =>
    _downloadHash.stringMatch(proof) == proof
        ? 'v2:${musicDownloadFingerprint(file)}:$proof'
        : null;

RegExpMatch? _matchFileFingerprint(String value) {
  final match = _fileFingerprint.firstMatch(value);
  return match?.group(0) == value ? match : null;
}

String? _downloadMetadataFingerprint(String value) =>
    _downloadHash.stringMatch(value) == value
        ? value
        : _matchFileFingerprint(value)?.group(1);

bool isValidOfflineMusicFingerprint(Object? value) =>
    value is String && _downloadMetadataFingerprint(value) != null;

String? pinnedMusicDownloadFileProof(String value) =>
    _matchFileFingerprint(value)?.group(2);

DownloadedVideo? readyMusicDownload(IDbClient database, String id,
    {String? fingerprint}) {
  final file = readyAudioDownload(database, id, fingerprint: fingerprint);
  return file?.musicMetadata?.title.trim().isNotEmpty == true ? file : null;
}

/// Native album transitions require the same completed unedited rendition
/// represented by the queue entry and a verified digest of its published bytes.
DownloadedVideo? verifiedAlbumDownload(
    IDbClient database, DownloadedVideo entry) {
  final album = entry.musicMetadata?.albumPlaylistId;
  final proof = entry.playbackProvenance;
  if (entry.profileId != database.profileId ||
      album == null ||
      proof == null ||
      !proof.audioOnly ||
      proof.profileId != entry.profileId ||
      proof.accountId != entry.accountId ||
      proof.contentId != entry.videoId ||
      entry.sponsorSegmentsRemoved ||
      entry.playbackSponsorSegments.isNotEmpty) {
    return null;
  }
  final file = readyMusicDownload(database, entry.videoId,
      fingerprint: musicDownloadFingerprint(entry));
  return file != null &&
          file.musicMetadata?.albumPlaylistId == album &&
          file.playbackSponsorSegments.isEmpty
      ? file
      : null;
}

/// Watch audio can be downloaded without catalog metadata. It uses the same
/// identity and completion rules when restoring its edited timeline.
DownloadedVideo? readyAudioDownload(IDbClient database, String id,
    {String? fingerprint}) {
  if (!DownloadedVideo.isSafeFileId(id)) return null;
  final DownloadedVideo? file;
  try {
    file = database.getDownloadByVideoId(id);
  } catch (_) {
    return null;
  }
  if (file == null ||
      file.videoId != id ||
      file.profileId != database.profileId ||
      !file.audioOnly ||
      !file.downloadComplete ||
      file.downloadFailed ||
      file.storageFailed ||
      file.authenticationRequired ||
      (fingerprint != null &&
          musicDownloadFingerprint(file) !=
              _downloadMetadataFingerprint(fingerprint))) {
    return null;
  }
  return file;
}
