import '../../downloads/models/downloaded_video.dart';
import '../../downloads/services/explicit_music_download.dart';
import 'local_music_track.dart';

/// A playable library row backed by one authorized device file.
class OnDeviceMusicEntry {
  OnDeviceMusicEntry.device(LocalMusicTrack track)
      : this._indexed(track,
            dateAdded: track.dateAdded,
            dateModified: track.dateModified,
            firstSeen: track.firstSeen,
            dateAddedEstimated: false);

  OnDeviceMusicEntry._indexed(LocalMusicTrack track,
      {required this.dateAdded,
      required this.dateModified,
      required this.firstSeen,
      required this.dateAddedEstimated})
      : deviceTrack = track,
        download = null,
        downloadFileProof = null,
        sizeBytes = track.sizeBytes;

  OnDeviceMusicEntry.download(
    DownloadedVideo file,
    String fileProof, {
    this.sizeBytes,
    this.dateModified,
    DateTime? verifiedAdded,
    DateTime? estimatedAdded,
  })  : deviceTrack = null,
        download = file,
        downloadFileProof = fileProof,
        dateAdded = file.completedAt ??
            verifiedAdded ??
            file.providerAddedAt ??
            file.estimatedAddedAt ??
            estimatedAdded,
        dateAddedEstimated = file.completedAt == null &&
            file.providerAddedAt == null &&
            verifiedAdded == null &&
            (file.estimatedAddedAt != null || estimatedAdded != null),
        firstSeen = false;

  final LocalMusicTrack? deviceTrack;
  final DownloadedVideo? download;
  final String? downloadFileProof;
  final int? sizeBytes;
  final DateTime? dateAdded;
  final DateTime? dateModified;
  final bool firstSeen;
  final bool dateAddedEstimated;

  /// Keep playback and file actions on the exact indexed track while using
  /// the same chronology as its verified managed download.
  OnDeviceMusicEntry indexedAlias(LocalMusicTrack track) =>
      OnDeviceMusicEntry._indexed(track,
          dateAdded: dateAdded,
          dateModified: dateModified ?? track.dateModified,
          dateAddedEstimated: dateAddedEstimated,
          firstSeen: false);

  late final String id = deviceTrack?.playbackId ??
      'download:${musicDownloadFingerprint(download!)}:$downloadFileProof';
  String get title => deviceTrack?.title ?? download!.musicMetadata!.title;
  String? get artist => deviceTrack == null
      ? download!.musicMetadata!.artist
      : deviceTrack!.artist;
  String? get album =>
      deviceTrack == null ? download!.musicMetadata!.album : deviceTrack!.album;
  int get durationMs =>
      deviceTrack?.durationMs ?? download!.lengthSeconds * 1000;
  String? get fileName => deviceTrack?.fileName;
}
