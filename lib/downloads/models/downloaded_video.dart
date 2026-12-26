// ignore_for_file: invalid_annotation_target

import 'dart:convert';
import 'dart:io';

import 'package:clipious/downloads/models/download_formats.dart';
import 'package:clipious/downloads/models/music_download_format.dart';
import 'package:clipious/downloads/models/music_offline_policy.dart';
import 'package:clipious/downloads/models/download_playback_provenance.dart';
import 'package:clipious/downloads/models/download_source_plan.dart';
import 'package:clipious/music/models/song_artwork.dart';
import 'package:clipious/utils/models/image_object.dart';
import 'package:clipious/videos/models/ided_video.dart';
import 'package:clipious/videos/models/music_metadata.dart';
import 'package:clipious/videos/models/sponsor_segment.dart';
import 'package:clipious/videos/models/video_chapter.dart';
import 'package:freezed_annotation/freezed_annotation.dart';
import 'package:path_provider/path_provider.dart';
import 'package:path/path.dart' as p;
import 'package:crypto/crypto.dart' show sha256;

part 'downloaded_video.freezed.dart';

part 'downloaded_video.g.dart';

/// Safe failure details for saved jobs. Never persist request URLs or headers.
enum DownloadFailureReason {
  metadata,
  formats,
  transfer,
  unexpectedMedia,
  incompleteMedia,
  invalidRange,
  connection,
  origin,
  encoding,
  sponsorEdit,
  save,
}

Map<String, Object?>? _downloadSourcePlanToJson(DownloadSourcePlan? plan) =>
    plan?.toJson();

int? downloadHttpStatus(Object? value) =>
    value is int && value >= 400 && value <= 599 ? value : null;

DateTime? _readDownloadDate(Object? value) =>
    value is String ? DateTime.tryParse(value)?.toUtc() : null;

String? _writeDownloadDate(DateTime? value) => value?.toUtc().toIso8601String();

/// The default profile keeps the original, unscoped download directory.
List<String> privateDownloadFolderSegments(String profileId) {
  if (!DownloadedVideo.isSafeFileId(profileId)) {
    throw const FormatException('Invalid download profile ID');
  }
  return [
    'downloads',
    if (profileId != 'default') ...['profiles', profileId]
  ];
}

/// Relative to the historical `<videoId>.webm` staging prefix.
const downloadStagingSuffixes = [
  '.audio.part',
  '.audio.part.identity',
  '.video.part',
  '.video.part.identity',
  '.caption.vtt',
  '.chapters.ffmetadata',
  '.mux.webm',
  '.mux.mp4',
  '.mux.m4a',
  '.mux.mp3',
  '.mux.ogg',
  '.export-input.part',
  '.export.mp3',
  '.export.ogg',
  '.export.m4a',
];

class _PlaybackProvenanceConverter
    implements JsonConverter<DownloadPlaybackProvenance?, Object?> {
  const _PlaybackProvenanceConverter();

  @override
  DownloadPlaybackProvenance? fromJson(Object? json) =>
      DownloadPlaybackProvenance.tryFromJson(json);

  @override
  Object? toJson(DownloadPlaybackProvenance? value) => value?.toJson();
}

class _MusicMetadataConverter
    implements JsonConverter<MusicMetadata?, Map<String, dynamic>?> {
  const _MusicMetadataConverter();

  @override
  MusicMetadata? fromJson(Map<String, dynamic>? json) =>
      json == null ? null : MusicMetadata.fromJson(json);

  @override
  Map<String, dynamic>? toJson(MusicMetadata? metadata) => metadata?.toJson();
}

class _SponsorSegmentConverter
    implements JsonConverter<SponsorSegment, Map<String, dynamic>> {
  const _SponsorSegmentConverter();

  @override
  SponsorSegment fromJson(Map<String, dynamic> json) =>
      SponsorSegment.fromJson(json);

  @override
  Map<String, dynamic> toJson(SponsorSegment segment) => segment.toJson();
}

class _VideoChaptersConverter
    implements JsonConverter<List<VideoChapter>?, Object?> {
  const _VideoChaptersConverter();

  @override
  List<VideoChapter>? fromJson(Object? json) =>
      json is List ? VideoChapter.parseList(json) : null;

  @override
  Object? toJson(List<VideoChapter>? chapters) =>
      chapters == null ? null : VideoChapter.writeList(chapters);
}

/// Remembers the owned destination across retries. A finished exported copy
/// belongs to the user independently of the original Videre download.
@JsonSerializable()
class ExportedMusicCopy {
  final String folder;
  final String uri;
  final MusicDownloadFormat format;
  final bool complete;
  final String? editSignature;
  final String? outputSha256;
  const ExportedMusicCopy(this.folder, this.uri, this.format,
      {this.complete = false, this.editSignature, this.outputSha256});
  factory ExportedMusicCopy.fromJson(Map<String, dynamic> json) =>
      _$ExportedMusicCopyFromJson(json);
  Map<String, dynamic> toJson() => _$ExportedMusicCopyToJson(this);

  @override
  bool operator ==(Object other) =>
      other is ExportedMusicCopy &&
      folder == other.folder &&
      uri == other.uri &&
      format == other.format &&
      complete == other.complete &&
      editSignature == other.editSignature &&
      outputSha256 == other.outputSha256;

  @override
  int get hashCode =>
      Object.hash(folder, uri, format, complete, editSignature, outputSha256);
}

class _MusicCopyConverter
    implements JsonConverter<ExportedMusicCopy?, Map<String, dynamic>?> {
  const _MusicCopyConverter();
  @override
  ExportedMusicCopy? fromJson(Map<String, dynamic>? value) =>
      value == null ? null : ExportedMusicCopy.fromJson(value);
  @override
  Map<String, dynamic>? toJson(ExportedMusicCopy? copy) => copy?.toJson();
}

class _MusicOfflinePolicyConverter
    implements JsonConverter<MusicOfflinePolicy?, Object?> {
  const _MusicOfflinePolicyConverter();

  @override
  MusicOfflinePolicy? fromJson(Object? json) =>
      json == null ? null : MusicOfflinePolicy.fromJson(json);

  @override
  Object? toJson(MusicOfflinePolicy? policy) => policy?.toJson();
}

@freezed
sealed class DownloadedVideo with _$DownloadedVideo implements IdedVideo {
  @Implements<IdedVideo>()
  const factory DownloadedVideo(
      {required String videoId,
      // Identifies a playback occurrence only. Database records and file paths
      // always use the original videoId.
      @JsonKey(includeFromJson: false, includeToJson: false)
      String? queueEntryId,
      // An explicit collection action pins this occurrence to a rendition.
      // Only the playback session stores this fingerprint.
      @JsonKey(includeFromJson: false, includeToJson: false)
      String? explicitMusicDownload,
      String? notificationTicket,
      required String title,
      @Default('default') String profileId,
      String? accountId,
      @JsonKey(
          fromJson: DownloadSourcePlan.tryFromJson,
          toJson: _downloadSourcePlanToJson)
      DownloadSourcePlan? sourcePlan,
      @Default([]) List<String> attemptedSourceIds,
      @Default(0) int downloadAttemptsUsed,
      // The source-independent selection verified before byte transfer.
      String? renditionSelection,
      String? author,
      String? authorUrl,
      @_MusicMetadataConverter() MusicMetadata? musicMetadata,
      @_SponsorSegmentConverter()
      @Default([])
      List<SponsorSegment> sponsorSegments,
      // Null marks an older download. An empty list records that the source
      // supplied no usable chapters when the file was saved.
      @_VideoChaptersConverter() List<VideoChapter>? chapters,
      // Older downloads stored a hash of the retained intervals here.
      // Keep it verbatim because saved playback fingerprints include this value.
      String? sponsorEditSignature,
      @Default(false) bool downloadComplete,
      @JsonKey(fromJson: _readDownloadDate, toJson: _writeDownloadDate)
      DateTime? completedAt,
      // Provider Date Added from an indexed row verified to be this file.
      @JsonKey(fromJson: _readDownloadDate, toJson: _writeDownloadDate)
      DateTime? providerAddedAt,
      // The first reliable file timestamp observed for a legacy Music download.
      @JsonKey(fromJson: _readDownloadDate, toJson: _writeDownloadDate)
      DateTime? estimatedAddedAt,
      @Default(false) bool downloadFailed,
      @JsonKey(unknownEnumValue: JsonKey.nullForUndefinedEnumValue)
      DownloadFailureReason? downloadFailureReason,
      @JsonKey(fromJson: downloadHttpStatus) int? downloadFailureHttpStatus,
      @Default(false) bool authenticationRequired,
      @Default(false) bool storageFailed,
      String? folderUri,
      String? storageUri,
      @_PlaybackProvenanceConverter()
      DownloadPlaybackProvenance? playbackProvenance,
      @Default(false) bool audioOnly,
      MusicDownloadFormat? musicFormat,
      @_MusicOfflinePolicyConverter() MusicOfflinePolicy? musicPolicy,
      @_MusicCopyConverter() ExportedMusicCopy? exportedMusic,
      @_MusicCopyConverter() ExportedMusicCopy? editedMusicExport,
      @_MusicCopyConverter() ExportedMusicCopy? pendingEditedMusicExport,
      DownloadContainer? container,
      String? audioTrackId,
      String? captionLabel,
      required int lengthSeconds,
      required String quality}) = _DownloadedVideo;

  const DownloadedVideo._();

  static const _editedOutputPrefix = 'v2:sha256:';
  static final _editedOutputHash = RegExp(r'^[0-9a-f]{64}$');

  static String editedOutputSignature(String sha256Digest) =>
      '$_editedOutputPrefix$sha256Digest';

  /// Only versioned markers identify file bytes. Older edits may carry an
  /// independent output digest in their rendition provenance.
  String? get verifiedEditedSha256 {
    final marker = sponsorEditSignature;
    if (marker == null) return null;
    if (marker.startsWith(_editedOutputPrefix)) {
      final digest = marker.substring(_editedOutputPrefix.length);
      if (_editedOutputHash.stringMatch(digest) == digest) return digest;
    }
    return playbackProvenance?.sha256;
  }

  /// A physically shortened file uses a different timeline than its video.
  bool get sponsorSegmentsRemoved => sponsorEditSignature != null;

  bool get canBackfillChapters =>
      chapters == null &&
      !audioOnly &&
      !sponsorSegmentsRemoved &&
      downloadComplete &&
      !downloadFailed &&
      !storageFailed &&
      !authenticationRequired &&
      lengthSeconds > 0;

  bool hasSameChapterSource(DownloadedVideo other) =>
      videoId == other.videoId &&
      profileId == other.profileId &&
      accountId == other.accountId &&
      audioOnly == other.audioOnly &&
      sponsorEditSignature == other.sponsorEditSignature &&
      downloadComplete == other.downloadComplete &&
      lengthSeconds == other.lengthSeconds &&
      folderUri == other.folderUri &&
      storageUri == other.storageUri &&
      container == other.container &&
      quality == other.quality &&
      audioTrackId == other.audioTrackId &&
      captionLabel == other.captionLabel &&
      playbackProvenance == other.playbackProvenance;

  bool conflictsWithSponsorChoice(bool remove) {
    if (!audioOnly) return false;
    if (downloadComplete && !remove) return sponsorSegmentsRemoved;
    // A checked lookup can legitimately yield a full recording with no marks.
    return (sponsorSegmentsRemoved ||
            musicPolicy?.removeSponsorSegments == true) !=
        remove;
  }

  bool get canRetryWithoutSponsorBlock =>
      audioOnly &&
      !downloadComplete &&
      downloadFailed &&
      downloadFailureReason == DownloadFailureReason.sponsorEdit &&
      musicPolicy?.removeSponsorSegments == true;

  bool get needsFormatChoice =>
      downloadFailed &&
      downloadFailureReason == DownloadFailureReason.formats &&
      sourcePlan != null &&
      (attemptedSourceIds.length > 1 || renditionSelection != null);

  List<SponsorSegment> get playbackSponsorSegments =>
      sponsorSegmentsRemoved ? const [] : sponsorSegments;

  factory DownloadedVideo.fromJson(Map<String, Object?> json) =>
      _$DownloadedVideoFromJson(json);

  /// Holds across metadata updates and ordinary export receipt writes.
  bool hasSameMusicSource(DownloadedVideo other) =>
      videoId == other.videoId &&
      profileId == other.profileId &&
      accountId == other.accountId &&
      audioOnly &&
      other.audioOnly &&
      musicMetadata != null &&
      other.musicMetadata != null &&
      downloadComplete == other.downloadComplete &&
      folderUri == other.folderUri &&
      storageUri == other.storageUri &&
      musicFormat == other.musicFormat &&
      musicPolicy == other.musicPolicy &&
      container == other.container &&
      quality == other.quality &&
      audioTrackId == other.audioTrackId &&
      captionLabel == other.captionLabel &&
      sponsorEditSignature == other.sponsorEditSignature &&
      playbackProvenance == other.playbackProvenance;

  /// Older releases kept the pending edit in the completed slot.
  ExportedMusicCopy? get incompleteMusicEdit =>
      pendingEditedMusicExport ??
      (editedMusicExport?.complete == false ? editedMusicExport : null);

  void validateExportReceipt(ExportedMusicCopy copy,
      {DownloadedVideo? expectedSource}) {
    if (!downloadComplete ||
        (expectedSource != null &&
            (!hasSameMusicSource(expectedSource) || downloadFailed))) {
      throw StateError('The original download is unavailable');
    }
    if (copy.editSignature != null && copy.complete) {
      final pending = incompleteMusicEdit;
      if (pending == null ||
          pending.complete ||
          pending.uri != copy.uri ||
          pending.folder != copy.folder ||
          pending.format != copy.format ||
          pending.editSignature != copy.editSignature ||
          pending.outputSha256 != copy.outputSha256) {
        throw StateError('The edited export destination changed');
      }
    }
  }

  /// Legacy date enrichment can finish while the same saved file is opening.
  bool hasSameSavedData(DownloadedVideo? other) =>
      other != null &&
      const DeepCollectionEquality().equals(
          toJson(),
          other
              .copyWith(
                  providerAddedAt: providerAddedAt,
                  estimatedAddedAt: estimatedAddedAt)
              .toJson());

  /// Keep this queue occurrence when Watch has only enriched a legacy video.
  DownloadedVideo? reconcileSavedChapters(DownloadedVideo? saved) {
    if (saved == null) return null;
    final entry = canBackfillChapters && saved.chapters?.isNotEmpty == true
        ? copyWith(chapters: saved.chapters)
        : this;
    return entry.hasSameSavedData(saved) ? entry : null;
  }

  /// The document may be the only record of a legacy file's destination.
  /// Keep a tree URI for retry. MediaStore retries must publish a fresh row.
  Map<String, Object?> get missingFileUpdate {
    final document = storageUri == null ? null : Uri.parse(storageUri!);
    final tree = document?.pathSegments.firstOrNull == 'tree';
    final folder = folderUri ??
        document
            ?.replace(
                path: document.path.split('/').take(tree ? 3 : 4).join('/'))
            .toString();
    return {
      'folderUri': folder,
      'storageUri': tree ? storageUri : null,
      'downloadComplete': false,
      'downloadFailed': true,
      'downloadFailureReason': null,
      'downloadFailureHttpStatus': null,
      'playbackProvenance': null,
      'completedAt': null,
      'providerAddedAt': null,
      'estimatedAddedAt': null,
    };
  }

  bool wasMarkedMissing(DownloadedVideo? saved) =>
      saved != null &&
      const DeepCollectionEquality()
          .equals({...toJson(), ...missingFileUpdate}, saved.toJson());

  static final _fileIdPattern = RegExp(r'^[A-Za-z0-9_-]{1,128}$');

  /// Remote identifiers must remain a single bounded filesystem component.
  static bool isSafeFileId(String value) =>
      _fileIdPattern.stringMatch(value) == value;

  String get _fileId {
    if (!isSafeFileId(videoId)) {
      throw const FormatException('Invalid download video ID');
    }
    return videoId;
  }

  Future<String> _privatePath(String extension) =>
      PrivateDownloadPaths(profileId)._path(this, extension);

  @JsonKey(includeFromJson: false, includeToJson: false)
  Future<String> get downloadPath => _privatePath(extension);

  // Keep the existing prefix so interrupted jobs can resume after upgrading.
  Future<String> get stagingPath => _privatePath('webm');

  bool get storeAsMusic => audioOnly && musicFormat != null;

  String get extension =>
      (audioOnly ? musicFormat?.extension : null) ??
      (container ?? DownloadContainer.webm).extension(audioOnly);

  String get mimeType =>
      (audioOnly ? musicFormat?.mimeType : null) ??
      (container ?? DownloadContainer.webm).mimeType(audioOnly);

  /// Older video downloads can have an MP4 file without a saved container.
  @JsonKey(includeFromJson: false, includeToJson: false)
  Future<String> get effectivePath async =>
      storageUri ?? await PrivateDownloadPaths(profileId).path(this);

  String get fileName {
    final id = _fileId;
    final name = title.replaceAll(RegExp(r'[\\/:*?"<>|\x00-\x1f]'), '_').trim();
    // Android omits dotfiles from its audio index, including in SAF folders.
    final visibleName =
        storeAsMusic ? name.replaceFirst(RegExp(r'^[.\s]+'), '') : name;
    final shortened = String.fromCharCodes(visibleName.runes.take(50));
    return '${shortened.isEmpty ? id : shortened}_$id.$extension';
  }

  @JsonKey(includeFromJson: false, includeToJson: false)
  Future<String> get thumbnailPath => _privatePath('jpg');

  /// Music artwork is private to the download. A stock poster uses a separate
  /// filename so it can never satisfy a verified catalog cover lookup.
  Future<Directory> get songCoverDirectory async =>
      Directory(await _privatePath('song-covers'));

  String? get songCoverUrl => ImageObject.getBestThumbnail(
          songCovers(musicMetadata?.thumbnails ?? const []))
      ?.url;

  Future<File?> get songCoverFile async {
    final cover = songCoverUrl;
    if (cover == null || accountId == null) return null;
    final key = sha256.convert(utf8.encode(jsonEncode([accountId, cover])));
    final directory = await songCoverDirectory;
    return File(p.join(directory.path, '$key.jpg'));
  }

  Future<File?> get stockSongPosterFile async {
    if (musicMetadata == null || accountId == null) return null;
    final key = sha256.convert(utf8.encode(accountId!));
    final directory = await songCoverDirectory;
    return File(p.join(directory.path, 'stock-$key.jpg'));
  }

  Future<File?> get existingSongCover =>
      _existingSongArtwork(allowPoster: false);

  Future<File?> get existingSongArtwork =>
      _existingSongArtwork(allowPoster: true);

  Future<File?> _existingSongArtwork({required bool allowPoster}) async {
    if (!downloadComplete ||
        downloadFailed ||
        storageFailed ||
        authenticationRequired) {
      return null;
    }
    try {
      final cover = await songCoverFile;
      if (cover != null && await cover.exists()) return cover;
      if (!allowPoster) return null;
      final poster = await stockSongPosterFile;
      return poster != null && await poster.exists() ? poster : null;
    } on FileSystemException {
      return null;
    } on FormatException {
      return null;
    }
  }

  /// Retained captions let the Flutter player show subtitles while offline.
  @JsonKey(includeFromJson: false, includeToJson: false)
  Future<String> get subtitlePath => _privatePath('vtt');
}

/// Reuse a successful directory lookup within one profile's file scan.
class PrivateDownloadPaths {
  final String profileId;
  final bool createFolder;
  String? _folder;

  PrivateDownloadPaths(this.profileId, {this.createFolder = true});

  Future<String> _path(DownloadedVideo file, String extension) async {
    if (file.profileId != profileId) {
      throw const FormatException('Mismatched download profile');
    }
    final id = file._fileId;
    final folder = _folder ??= await _resolveFolder();
    return p.join(folder, '$id.$extension');
  }

  Future<String> _resolveFolder() async {
    final segments = privateDownloadFolderSegments(profileId);
    final documents = await getApplicationDocumentsDirectory();
    final dir = Directory(p.joinAll([documents.path, ...segments]));
    if (createFolder && !await dir.exists()) await dir.create(recursive: true);
    return dir.path;
  }

  Future<String> path(DownloadedVideo file) async {
    final path = await _path(file, file.extension);
    if (file.container == null &&
        !file.audioOnly &&
        !await File(path).exists()) {
      return p.setExtension(path, '.mp4');
    }
    return path;
  }

  Future<String> uri(DownloadedVideo file) async =>
      Uri.file(await path(file)).toString();
}
