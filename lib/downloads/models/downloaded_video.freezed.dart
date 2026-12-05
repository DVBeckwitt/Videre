// GENERATED CODE - DO NOT MODIFY BY HAND
// coverage:ignore-file
// ignore_for_file: type=lint
// ignore_for_file: unused_element, deprecated_member_use, deprecated_member_use_from_same_package, use_function_type_syntax_for_parameters, unnecessary_const, avoid_init_to_null, invalid_override_different_default_values_named, prefer_expression_function_bodies, annotate_overrides, invalid_annotation_target, unnecessary_question_mark

part of 'downloaded_video.dart';

// **************************************************************************
// FreezedGenerator
// **************************************************************************

// dart format off
T _$identity<T>(T value) => value;

/// @nodoc
mixin _$DownloadedVideo {
  String
      get videoId; // Identifies a playback occurrence only. Database records and file paths
// always use the original videoId.
  @JsonKey(includeFromJson: false, includeToJson: false)
  String?
      get queueEntryId; // An explicit collection action pins this occurrence to a rendition.
// Only the playback session stores this fingerprint.
  @JsonKey(includeFromJson: false, includeToJson: false)
  String? get explicitMusicDownload;
  String? get notificationTicket;
  String get title;
  String get profileId;
  String? get accountId;
  @JsonKey(
      fromJson: DownloadSourcePlan.tryFromJson,
      toJson: _downloadSourcePlanToJson)
  DownloadSourcePlan? get sourcePlan;
  List<String> get attemptedSourceIds;
  int get downloadAttemptsUsed; // The source-independent selection verified before byte transfer.
  String? get renditionSelection;
  String? get author;
  String? get authorUrl;
  @_MusicMetadataConverter()
  MusicMetadata? get musicMetadata;
  @_SponsorSegmentConverter()
  List<SponsorSegment>
      get sponsorSegments; // Null marks an older download. An empty list records that the source
// supplied no usable chapters when the file was saved.
  @_VideoChaptersConverter()
  List<VideoChapter>?
      get chapters; // Older downloads stored a hash of the retained intervals here.
// Keep it verbatim because saved playback fingerprints include this value.
  String? get sponsorEditSignature;
  bool get downloadComplete;
  @JsonKey(fromJson: _readDownloadDate, toJson: _writeDownloadDate)
  DateTime?
      get completedAt; // Provider Date Added from an indexed row verified to be this file.
  @JsonKey(fromJson: _readDownloadDate, toJson: _writeDownloadDate)
  DateTime?
      get providerAddedAt; // The first reliable file timestamp observed for a legacy Music download.
  @JsonKey(fromJson: _readDownloadDate, toJson: _writeDownloadDate)
  DateTime? get estimatedAddedAt;
  bool get downloadFailed;
  @JsonKey(unknownEnumValue: JsonKey.nullForUndefinedEnumValue)
  DownloadFailureReason? get downloadFailureReason;
  @JsonKey(fromJson: downloadHttpStatus)
  int? get downloadFailureHttpStatus;
  bool get authenticationRequired;
  bool get storageFailed;
  String? get folderUri;
  String? get storageUri;
  @_PlaybackProvenanceConverter()
  DownloadPlaybackProvenance? get playbackProvenance;
  bool get audioOnly;
  MusicDownloadFormat? get musicFormat;
  @_MusicOfflinePolicyConverter()
  MusicOfflinePolicy? get musicPolicy;
  @_MusicCopyConverter()
  ExportedMusicCopy? get exportedMusic;
  @_MusicCopyConverter()
  ExportedMusicCopy? get editedMusicExport;
  @_MusicCopyConverter()
  ExportedMusicCopy? get pendingEditedMusicExport;
  DownloadContainer? get container;
  String? get audioTrackId;
  String? get captionLabel;
  int get lengthSeconds;
  String get quality;

  /// Create a copy of DownloadedVideo
  /// with the given fields replaced by the non-null parameter values.
  @JsonKey(includeFromJson: false, includeToJson: false)
  @pragma('vm:prefer-inline')
  $DownloadedVideoCopyWith<DownloadedVideo> get copyWith =>
      _$DownloadedVideoCopyWithImpl<DownloadedVideo>(
          this as DownloadedVideo, _$identity);

  /// Serializes this DownloadedVideo to a JSON map.
  Map<String, dynamic> toJson();

  @override
  bool operator ==(Object other) {
    return identical(this, other) ||
        (other.runtimeType == runtimeType &&
            other is DownloadedVideo &&
            (identical(other.videoId, videoId) || other.videoId == videoId) &&
            (identical(other.queueEntryId, queueEntryId) ||
                other.queueEntryId == queueEntryId) &&
            (identical(other.explicitMusicDownload, explicitMusicDownload) ||
                other.explicitMusicDownload == explicitMusicDownload) &&
            (identical(other.notificationTicket, notificationTicket) ||
                other.notificationTicket == notificationTicket) &&
            (identical(other.title, title) || other.title == title) &&
            (identical(other.profileId, profileId) ||
                other.profileId == profileId) &&
            (identical(other.accountId, accountId) ||
                other.accountId == accountId) &&
            (identical(other.sourcePlan, sourcePlan) ||
                other.sourcePlan == sourcePlan) &&
            const DeepCollectionEquality()
                .equals(other.attemptedSourceIds, attemptedSourceIds) &&
            (identical(other.downloadAttemptsUsed, downloadAttemptsUsed) ||
                other.downloadAttemptsUsed == downloadAttemptsUsed) &&
            (identical(other.renditionSelection, renditionSelection) ||
                other.renditionSelection == renditionSelection) &&
            (identical(other.author, author) || other.author == author) &&
            (identical(other.authorUrl, authorUrl) ||
                other.authorUrl == authorUrl) &&
            (identical(other.musicMetadata, musicMetadata) ||
                other.musicMetadata == musicMetadata) &&
            const DeepCollectionEquality()
                .equals(other.sponsorSegments, sponsorSegments) &&
            const DeepCollectionEquality().equals(other.chapters, chapters) &&
            (identical(other.sponsorEditSignature, sponsorEditSignature) ||
                other.sponsorEditSignature == sponsorEditSignature) &&
            (identical(other.downloadComplete, downloadComplete) ||
                other.downloadComplete == downloadComplete) &&
            (identical(other.completedAt, completedAt) ||
                other.completedAt == completedAt) &&
            (identical(other.providerAddedAt, providerAddedAt) ||
                other.providerAddedAt == providerAddedAt) &&
            (identical(other.estimatedAddedAt, estimatedAddedAt) ||
                other.estimatedAddedAt == estimatedAddedAt) &&
            (identical(other.downloadFailed, downloadFailed) ||
                other.downloadFailed == downloadFailed) &&
            (identical(other.downloadFailureReason, downloadFailureReason) ||
                other.downloadFailureReason == downloadFailureReason) &&
            (identical(other.downloadFailureHttpStatus,
                    downloadFailureHttpStatus) ||
                other.downloadFailureHttpStatus == downloadFailureHttpStatus) &&
            (identical(other.authenticationRequired, authenticationRequired) ||
                other.authenticationRequired == authenticationRequired) &&
            (identical(other.storageFailed, storageFailed) ||
                other.storageFailed == storageFailed) &&
            (identical(other.folderUri, folderUri) ||
                other.folderUri == folderUri) &&
            (identical(other.storageUri, storageUri) ||
                other.storageUri == storageUri) &&
            (identical(other.playbackProvenance, playbackProvenance) ||
                other.playbackProvenance == playbackProvenance) &&
            (identical(other.audioOnly, audioOnly) ||
                other.audioOnly == audioOnly) &&
            (identical(other.musicFormat, musicFormat) ||
                other.musicFormat == musicFormat) &&
            (identical(other.musicPolicy, musicPolicy) ||
                other.musicPolicy == musicPolicy) &&
            (identical(other.exportedMusic, exportedMusic) ||
                other.exportedMusic == exportedMusic) &&
            (identical(other.editedMusicExport, editedMusicExport) ||
                other.editedMusicExport == editedMusicExport) &&
            (identical(
                    other.pendingEditedMusicExport, pendingEditedMusicExport) ||
                other.pendingEditedMusicExport == pendingEditedMusicExport) &&
            (identical(other.container, container) ||
                other.container == container) &&
            (identical(other.audioTrackId, audioTrackId) ||
                other.audioTrackId == audioTrackId) &&
            (identical(other.captionLabel, captionLabel) ||
                other.captionLabel == captionLabel) &&
            (identical(other.lengthSeconds, lengthSeconds) ||
                other.lengthSeconds == lengthSeconds) &&
            (identical(other.quality, quality) || other.quality == quality));
  }

  @JsonKey(includeFromJson: false, includeToJson: false)
  @override
  int get hashCode => Object.hashAll([
        runtimeType,
        videoId,
        queueEntryId,
        explicitMusicDownload,
        notificationTicket,
        title,
        profileId,
        accountId,
        sourcePlan,
        const DeepCollectionEquality().hash(attemptedSourceIds),
        downloadAttemptsUsed,
        renditionSelection,
        author,
        authorUrl,
        musicMetadata,
        const DeepCollectionEquality().hash(sponsorSegments),
        const DeepCollectionEquality().hash(chapters),
        sponsorEditSignature,
        downloadComplete,
        completedAt,
        providerAddedAt,
        estimatedAddedAt,
        downloadFailed,
        downloadFailureReason,
        downloadFailureHttpStatus,
        authenticationRequired,
        storageFailed,
        folderUri,
        storageUri,
        playbackProvenance,
        audioOnly,
        musicFormat,
        musicPolicy,
        exportedMusic,
        editedMusicExport,
        pendingEditedMusicExport,
        container,
        audioTrackId,
        captionLabel,
        lengthSeconds,
        quality
      ]);

  @override
  String toString() {
    return 'DownloadedVideo(videoId: $videoId, queueEntryId: $queueEntryId, explicitMusicDownload: $explicitMusicDownload, notificationTicket: $notificationTicket, title: $title, profileId: $profileId, accountId: $accountId, sourcePlan: $sourcePlan, attemptedSourceIds: $attemptedSourceIds, downloadAttemptsUsed: $downloadAttemptsUsed, renditionSelection: $renditionSelection, author: $author, authorUrl: $authorUrl, musicMetadata: $musicMetadata, sponsorSegments: $sponsorSegments, chapters: $chapters, sponsorEditSignature: $sponsorEditSignature, downloadComplete: $downloadComplete, completedAt: $completedAt, providerAddedAt: $providerAddedAt, estimatedAddedAt: $estimatedAddedAt, downloadFailed: $downloadFailed, downloadFailureReason: $downloadFailureReason, downloadFailureHttpStatus: $downloadFailureHttpStatus, authenticationRequired: $authenticationRequired, storageFailed: $storageFailed, folderUri: $folderUri, storageUri: $storageUri, playbackProvenance: $playbackProvenance, audioOnly: $audioOnly, musicFormat: $musicFormat, musicPolicy: $musicPolicy, exportedMusic: $exportedMusic, editedMusicExport: $editedMusicExport, pendingEditedMusicExport: $pendingEditedMusicExport, container: $container, audioTrackId: $audioTrackId, captionLabel: $captionLabel, lengthSeconds: $lengthSeconds, quality: $quality)';
  }
}

/// @nodoc
abstract mixin class $DownloadedVideoCopyWith<$Res> {
  factory $DownloadedVideoCopyWith(
          DownloadedVideo value, $Res Function(DownloadedVideo) _then) =
      _$DownloadedVideoCopyWithImpl;
  @useResult
  $Res call(
      {String videoId,
      @JsonKey(includeFromJson: false, includeToJson: false)
      String? queueEntryId,
      @JsonKey(includeFromJson: false, includeToJson: false)
      String? explicitMusicDownload,
      String? notificationTicket,
      String title,
      String profileId,
      String? accountId,
      @JsonKey(
          fromJson: DownloadSourcePlan.tryFromJson,
          toJson: _downloadSourcePlanToJson)
      DownloadSourcePlan? sourcePlan,
      List<String> attemptedSourceIds,
      int downloadAttemptsUsed,
      String? renditionSelection,
      String? author,
      String? authorUrl,
      @_MusicMetadataConverter() MusicMetadata? musicMetadata,
      @_SponsorSegmentConverter() List<SponsorSegment> sponsorSegments,
      @_VideoChaptersConverter() List<VideoChapter>? chapters,
      String? sponsorEditSignature,
      bool downloadComplete,
      @JsonKey(fromJson: _readDownloadDate, toJson: _writeDownloadDate)
      DateTime? completedAt,
      @JsonKey(fromJson: _readDownloadDate, toJson: _writeDownloadDate)
      DateTime? providerAddedAt,
      @JsonKey(fromJson: _readDownloadDate, toJson: _writeDownloadDate)
      DateTime? estimatedAddedAt,
      bool downloadFailed,
      @JsonKey(unknownEnumValue: JsonKey.nullForUndefinedEnumValue)
      DownloadFailureReason? downloadFailureReason,
      @JsonKey(fromJson: downloadHttpStatus) int? downloadFailureHttpStatus,
      bool authenticationRequired,
      bool storageFailed,
      String? folderUri,
      String? storageUri,
      @_PlaybackProvenanceConverter()
      DownloadPlaybackProvenance? playbackProvenance,
      bool audioOnly,
      MusicDownloadFormat? musicFormat,
      @_MusicOfflinePolicyConverter() MusicOfflinePolicy? musicPolicy,
      @_MusicCopyConverter() ExportedMusicCopy? exportedMusic,
      @_MusicCopyConverter() ExportedMusicCopy? editedMusicExport,
      @_MusicCopyConverter() ExportedMusicCopy? pendingEditedMusicExport,
      DownloadContainer? container,
      String? audioTrackId,
      String? captionLabel,
      int lengthSeconds,
      String quality});
}

/// @nodoc
class _$DownloadedVideoCopyWithImpl<$Res>
    implements $DownloadedVideoCopyWith<$Res> {
  _$DownloadedVideoCopyWithImpl(this._self, this._then);

  final DownloadedVideo _self;
  final $Res Function(DownloadedVideo) _then;

  /// Create a copy of DownloadedVideo
  /// with the given fields replaced by the non-null parameter values.
  @pragma('vm:prefer-inline')
  @override
  $Res call({
    Object? videoId = null,
    Object? queueEntryId = freezed,
    Object? explicitMusicDownload = freezed,
    Object? notificationTicket = freezed,
    Object? title = null,
    Object? profileId = null,
    Object? accountId = freezed,
    Object? sourcePlan = freezed,
    Object? attemptedSourceIds = null,
    Object? downloadAttemptsUsed = null,
    Object? renditionSelection = freezed,
    Object? author = freezed,
    Object? authorUrl = freezed,
    Object? musicMetadata = freezed,
    Object? sponsorSegments = null,
    Object? chapters = freezed,
    Object? sponsorEditSignature = freezed,
    Object? downloadComplete = null,
    Object? completedAt = freezed,
    Object? providerAddedAt = freezed,
    Object? estimatedAddedAt = freezed,
    Object? downloadFailed = null,
    Object? downloadFailureReason = freezed,
    Object? downloadFailureHttpStatus = freezed,
    Object? authenticationRequired = null,
    Object? storageFailed = null,
    Object? folderUri = freezed,
    Object? storageUri = freezed,
    Object? playbackProvenance = freezed,
    Object? audioOnly = null,
    Object? musicFormat = freezed,
    Object? musicPolicy = freezed,
    Object? exportedMusic = freezed,
    Object? editedMusicExport = freezed,
    Object? pendingEditedMusicExport = freezed,
    Object? container = freezed,
    Object? audioTrackId = freezed,
    Object? captionLabel = freezed,
    Object? lengthSeconds = null,
    Object? quality = null,
  }) {
    return _then(_self.copyWith(
      videoId: null == videoId
          ? _self.videoId
          : videoId // ignore: cast_nullable_to_non_nullable
              as String,
      queueEntryId: freezed == queueEntryId
          ? _self.queueEntryId
          : queueEntryId // ignore: cast_nullable_to_non_nullable
              as String?,
      explicitMusicDownload: freezed == explicitMusicDownload
          ? _self.explicitMusicDownload
          : explicitMusicDownload // ignore: cast_nullable_to_non_nullable
              as String?,
      notificationTicket: freezed == notificationTicket
          ? _self.notificationTicket
          : notificationTicket // ignore: cast_nullable_to_non_nullable
              as String?,
      title: null == title
          ? _self.title
          : title // ignore: cast_nullable_to_non_nullable
              as String,
      profileId: null == profileId
          ? _self.profileId
          : profileId // ignore: cast_nullable_to_non_nullable
              as String,
      accountId: freezed == accountId
          ? _self.accountId
          : accountId // ignore: cast_nullable_to_non_nullable
              as String?,
      sourcePlan: freezed == sourcePlan
          ? _self.sourcePlan
          : sourcePlan // ignore: cast_nullable_to_non_nullable
              as DownloadSourcePlan?,
      attemptedSourceIds: null == attemptedSourceIds
          ? _self.attemptedSourceIds
          : attemptedSourceIds // ignore: cast_nullable_to_non_nullable
              as List<String>,
      downloadAttemptsUsed: null == downloadAttemptsUsed
          ? _self.downloadAttemptsUsed
          : downloadAttemptsUsed // ignore: cast_nullable_to_non_nullable
              as int,
      renditionSelection: freezed == renditionSelection
          ? _self.renditionSelection
          : renditionSelection // ignore: cast_nullable_to_non_nullable
              as String?,
      author: freezed == author
          ? _self.author
          : author // ignore: cast_nullable_to_non_nullable
              as String?,
      authorUrl: freezed == authorUrl
          ? _self.authorUrl
          : authorUrl // ignore: cast_nullable_to_non_nullable
              as String?,
      musicMetadata: freezed == musicMetadata
          ? _self.musicMetadata
          : musicMetadata // ignore: cast_nullable_to_non_nullable
              as MusicMetadata?,
      sponsorSegments: null == sponsorSegments
          ? _self.sponsorSegments
          : sponsorSegments // ignore: cast_nullable_to_non_nullable
              as List<SponsorSegment>,
      chapters: freezed == chapters
          ? _self.chapters
          : chapters // ignore: cast_nullable_to_non_nullable
              as List<VideoChapter>?,
      sponsorEditSignature: freezed == sponsorEditSignature
          ? _self.sponsorEditSignature
          : sponsorEditSignature // ignore: cast_nullable_to_non_nullable
              as String?,
      downloadComplete: null == downloadComplete
          ? _self.downloadComplete
          : downloadComplete // ignore: cast_nullable_to_non_nullable
              as bool,
      completedAt: freezed == completedAt
          ? _self.completedAt
          : completedAt // ignore: cast_nullable_to_non_nullable
              as DateTime?,
      providerAddedAt: freezed == providerAddedAt
          ? _self.providerAddedAt
          : providerAddedAt // ignore: cast_nullable_to_non_nullable
              as DateTime?,
      estimatedAddedAt: freezed == estimatedAddedAt
          ? _self.estimatedAddedAt
          : estimatedAddedAt // ignore: cast_nullable_to_non_nullable
              as DateTime?,
      downloadFailed: null == downloadFailed
          ? _self.downloadFailed
          : downloadFailed // ignore: cast_nullable_to_non_nullable
              as bool,
      downloadFailureReason: freezed == downloadFailureReason
          ? _self.downloadFailureReason
          : downloadFailureReason // ignore: cast_nullable_to_non_nullable
              as DownloadFailureReason?,
      downloadFailureHttpStatus: freezed == downloadFailureHttpStatus
          ? _self.downloadFailureHttpStatus
          : downloadFailureHttpStatus // ignore: cast_nullable_to_non_nullable
              as int?,
      authenticationRequired: null == authenticationRequired
          ? _self.authenticationRequired
          : authenticationRequired // ignore: cast_nullable_to_non_nullable
              as bool,
      storageFailed: null == storageFailed
          ? _self.storageFailed
          : storageFailed // ignore: cast_nullable_to_non_nullable
              as bool,
      folderUri: freezed == folderUri
          ? _self.folderUri
          : folderUri // ignore: cast_nullable_to_non_nullable
              as String?,
      storageUri: freezed == storageUri
          ? _self.storageUri
          : storageUri // ignore: cast_nullable_to_non_nullable
              as String?,
      playbackProvenance: freezed == playbackProvenance
          ? _self.playbackProvenance
          : playbackProvenance // ignore: cast_nullable_to_non_nullable
              as DownloadPlaybackProvenance?,
      audioOnly: null == audioOnly
          ? _self.audioOnly
          : audioOnly // ignore: cast_nullable_to_non_nullable
              as bool,
      musicFormat: freezed == musicFormat
          ? _self.musicFormat
          : musicFormat // ignore: cast_nullable_to_non_nullable
              as MusicDownloadFormat?,
      musicPolicy: freezed == musicPolicy
          ? _self.musicPolicy
          : musicPolicy // ignore: cast_nullable_to_non_nullable
              as MusicOfflinePolicy?,
      exportedMusic: freezed == exportedMusic
          ? _self.exportedMusic
          : exportedMusic // ignore: cast_nullable_to_non_nullable
              as ExportedMusicCopy?,
      editedMusicExport: freezed == editedMusicExport
          ? _self.editedMusicExport
          : editedMusicExport // ignore: cast_nullable_to_non_nullable
              as ExportedMusicCopy?,
      pendingEditedMusicExport: freezed == pendingEditedMusicExport
          ? _self.pendingEditedMusicExport
          : pendingEditedMusicExport // ignore: cast_nullable_to_non_nullable
              as ExportedMusicCopy?,
      container: freezed == container
          ? _self.container
          : container // ignore: cast_nullable_to_non_nullable
              as DownloadContainer?,
      audioTrackId: freezed == audioTrackId
          ? _self.audioTrackId
          : audioTrackId // ignore: cast_nullable_to_non_nullable
              as String?,
      captionLabel: freezed == captionLabel
          ? _self.captionLabel
          : captionLabel // ignore: cast_nullable_to_non_nullable
              as String?,
      lengthSeconds: null == lengthSeconds
          ? _self.lengthSeconds
          : lengthSeconds // ignore: cast_nullable_to_non_nullable
              as int,
      quality: null == quality
          ? _self.quality
          : quality // ignore: cast_nullable_to_non_nullable
              as String,
    ));
  }
}

/// @nodoc
@JsonSerializable()
class _DownloadedVideo extends DownloadedVideo implements IdedVideo {
  const _DownloadedVideo(
      {required this.videoId,
      @JsonKey(includeFromJson: false, includeToJson: false) this.queueEntryId,
      @JsonKey(includeFromJson: false, includeToJson: false)
      this.explicitMusicDownload,
      this.notificationTicket,
      required this.title,
      this.profileId = 'default',
      this.accountId,
      @JsonKey(
          fromJson: DownloadSourcePlan.tryFromJson,
          toJson: _downloadSourcePlanToJson)
      this.sourcePlan,
      final List<String> attemptedSourceIds = const [],
      this.downloadAttemptsUsed = 0,
      this.renditionSelection,
      this.author,
      this.authorUrl,
      @_MusicMetadataConverter() this.musicMetadata,
      @_SponsorSegmentConverter()
      final List<SponsorSegment> sponsorSegments = const [],
      @_VideoChaptersConverter() final List<VideoChapter>? chapters,
      this.sponsorEditSignature,
      this.downloadComplete = false,
      @JsonKey(fromJson: _readDownloadDate, toJson: _writeDownloadDate)
      this.completedAt,
      @JsonKey(fromJson: _readDownloadDate, toJson: _writeDownloadDate)
      this.providerAddedAt,
      @JsonKey(fromJson: _readDownloadDate, toJson: _writeDownloadDate)
      this.estimatedAddedAt,
      this.downloadFailed = false,
      @JsonKey(unknownEnumValue: JsonKey.nullForUndefinedEnumValue)
      this.downloadFailureReason,
      @JsonKey(fromJson: downloadHttpStatus) this.downloadFailureHttpStatus,
      this.authenticationRequired = false,
      this.storageFailed = false,
      this.folderUri,
      this.storageUri,
      @_PlaybackProvenanceConverter() this.playbackProvenance,
      this.audioOnly = false,
      this.musicFormat,
      @_MusicOfflinePolicyConverter() this.musicPolicy,
      @_MusicCopyConverter() this.exportedMusic,
      @_MusicCopyConverter() this.editedMusicExport,
      @_MusicCopyConverter() this.pendingEditedMusicExport,
      this.container,
      this.audioTrackId,
      this.captionLabel,
      required this.lengthSeconds,
      required this.quality})
      : _attemptedSourceIds = attemptedSourceIds,
        _sponsorSegments = sponsorSegments,
        _chapters = chapters,
        super._();
  factory _DownloadedVideo.fromJson(Map<String, dynamic> json) =>
      _$DownloadedVideoFromJson(json);

  @override
  final String videoId;
// Identifies a playback occurrence only. Database records and file paths
// always use the original videoId.
  @override
  @JsonKey(includeFromJson: false, includeToJson: false)
  final String? queueEntryId;
// An explicit collection action pins this occurrence to a rendition.
// Only the playback session stores this fingerprint.
  @override
  @JsonKey(includeFromJson: false, includeToJson: false)
  final String? explicitMusicDownload;
  @override
  final String? notificationTicket;
  @override
  final String title;
  @override
  @JsonKey()
  final String profileId;
  @override
  final String? accountId;
  @override
  @JsonKey(
      fromJson: DownloadSourcePlan.tryFromJson,
      toJson: _downloadSourcePlanToJson)
  final DownloadSourcePlan? sourcePlan;
  final List<String> _attemptedSourceIds;
  @override
  @JsonKey()
  List<String> get attemptedSourceIds {
    if (_attemptedSourceIds is EqualUnmodifiableListView)
      return _attemptedSourceIds;
    // ignore: implicit_dynamic_type
    return EqualUnmodifiableListView(_attemptedSourceIds);
  }

  @override
  @JsonKey()
  final int downloadAttemptsUsed;
// The source-independent selection verified before byte transfer.
  @override
  final String? renditionSelection;
  @override
  final String? author;
  @override
  final String? authorUrl;
  @override
  @_MusicMetadataConverter()
  final MusicMetadata? musicMetadata;
  final List<SponsorSegment> _sponsorSegments;
  @override
  @JsonKey()
  @_SponsorSegmentConverter()
  List<SponsorSegment> get sponsorSegments {
    if (_sponsorSegments is EqualUnmodifiableListView) return _sponsorSegments;
    // ignore: implicit_dynamic_type
    return EqualUnmodifiableListView(_sponsorSegments);
  }

// Null marks an older download. An empty list records that the source
// supplied no usable chapters when the file was saved.
  final List<VideoChapter>? _chapters;
// Null marks an older download. An empty list records that the source
// supplied no usable chapters when the file was saved.
  @override
  @_VideoChaptersConverter()
  List<VideoChapter>? get chapters {
    final value = _chapters;
    if (value == null) return null;
    if (_chapters is EqualUnmodifiableListView) return _chapters;
    // ignore: implicit_dynamic_type
    return EqualUnmodifiableListView(value);
  }

// Older downloads stored a hash of the retained intervals here.
// Keep it verbatim because saved playback fingerprints include this value.
  @override
  final String? sponsorEditSignature;
  @override
  @JsonKey()
  final bool downloadComplete;
  @override
  @JsonKey(fromJson: _readDownloadDate, toJson: _writeDownloadDate)
  final DateTime? completedAt;
// Provider Date Added from an indexed row verified to be this file.
  @override
  @JsonKey(fromJson: _readDownloadDate, toJson: _writeDownloadDate)
  final DateTime? providerAddedAt;
// The first reliable file timestamp observed for a legacy Music download.
  @override
  @JsonKey(fromJson: _readDownloadDate, toJson: _writeDownloadDate)
  final DateTime? estimatedAddedAt;
  @override
  @JsonKey()
  final bool downloadFailed;
  @override
  @JsonKey(unknownEnumValue: JsonKey.nullForUndefinedEnumValue)
  final DownloadFailureReason? downloadFailureReason;
  @override
  @JsonKey(fromJson: downloadHttpStatus)
  final int? downloadFailureHttpStatus;
  @override
  @JsonKey()
  final bool authenticationRequired;
  @override
  @JsonKey()
  final bool storageFailed;
  @override
  final String? folderUri;
  @override
  final String? storageUri;
  @override
  @_PlaybackProvenanceConverter()
  final DownloadPlaybackProvenance? playbackProvenance;
  @override
  @JsonKey()
  final bool audioOnly;
  @override
  final MusicDownloadFormat? musicFormat;
  @override
  @_MusicOfflinePolicyConverter()
  final MusicOfflinePolicy? musicPolicy;
  @override
  @_MusicCopyConverter()
  final ExportedMusicCopy? exportedMusic;
  @override
  @_MusicCopyConverter()
  final ExportedMusicCopy? editedMusicExport;
  @override
  @_MusicCopyConverter()
  final ExportedMusicCopy? pendingEditedMusicExport;
  @override
  final DownloadContainer? container;
  @override
  final String? audioTrackId;
  @override
  final String? captionLabel;
  @override
  final int lengthSeconds;
  @override
  final String quality;

  /// Create a copy of DownloadedVideo
  /// with the given fields replaced by the non-null parameter values.
  @override
  @JsonKey(includeFromJson: false, includeToJson: false)
  @pragma('vm:prefer-inline')
  _$DownloadedVideoCopyWith<_DownloadedVideo> get copyWith =>
      __$DownloadedVideoCopyWithImpl<_DownloadedVideo>(this, _$identity);

  @override
  Map<String, dynamic> toJson() {
    return _$DownloadedVideoToJson(
      this,
    );
  }

  @override
  bool operator ==(Object other) {
    return identical(this, other) ||
        (other.runtimeType == runtimeType &&
            other is _DownloadedVideo &&
            (identical(other.videoId, videoId) || other.videoId == videoId) &&
            (identical(other.queueEntryId, queueEntryId) ||
                other.queueEntryId == queueEntryId) &&
            (identical(other.explicitMusicDownload, explicitMusicDownload) ||
                other.explicitMusicDownload == explicitMusicDownload) &&
            (identical(other.notificationTicket, notificationTicket) ||
                other.notificationTicket == notificationTicket) &&
            (identical(other.title, title) || other.title == title) &&
            (identical(other.profileId, profileId) ||
                other.profileId == profileId) &&
            (identical(other.accountId, accountId) ||
                other.accountId == accountId) &&
            (identical(other.sourcePlan, sourcePlan) ||
                other.sourcePlan == sourcePlan) &&
            const DeepCollectionEquality()
                .equals(other._attemptedSourceIds, _attemptedSourceIds) &&
            (identical(other.downloadAttemptsUsed, downloadAttemptsUsed) ||
                other.downloadAttemptsUsed == downloadAttemptsUsed) &&
            (identical(other.renditionSelection, renditionSelection) ||
                other.renditionSelection == renditionSelection) &&
            (identical(other.author, author) || other.author == author) &&
            (identical(other.authorUrl, authorUrl) ||
                other.authorUrl == authorUrl) &&
            (identical(other.musicMetadata, musicMetadata) ||
                other.musicMetadata == musicMetadata) &&
            const DeepCollectionEquality()
                .equals(other._sponsorSegments, _sponsorSegments) &&
            const DeepCollectionEquality().equals(other._chapters, _chapters) &&
            (identical(other.sponsorEditSignature, sponsorEditSignature) ||
                other.sponsorEditSignature == sponsorEditSignature) &&
            (identical(other.downloadComplete, downloadComplete) ||
                other.downloadComplete == downloadComplete) &&
            (identical(other.completedAt, completedAt) ||
                other.completedAt == completedAt) &&
            (identical(other.providerAddedAt, providerAddedAt) ||
                other.providerAddedAt == providerAddedAt) &&
            (identical(other.estimatedAddedAt, estimatedAddedAt) ||
                other.estimatedAddedAt == estimatedAddedAt) &&
            (identical(other.downloadFailed, downloadFailed) ||
                other.downloadFailed == downloadFailed) &&
            (identical(other.downloadFailureReason, downloadFailureReason) ||
                other.downloadFailureReason == downloadFailureReason) &&
            (identical(other.downloadFailureHttpStatus,
                    downloadFailureHttpStatus) ||
                other.downloadFailureHttpStatus == downloadFailureHttpStatus) &&
            (identical(other.authenticationRequired, authenticationRequired) ||
                other.authenticationRequired == authenticationRequired) &&
            (identical(other.storageFailed, storageFailed) ||
                other.storageFailed == storageFailed) &&
            (identical(other.folderUri, folderUri) ||
                other.folderUri == folderUri) &&
            (identical(other.storageUri, storageUri) ||
                other.storageUri == storageUri) &&
            (identical(other.playbackProvenance, playbackProvenance) ||
                other.playbackProvenance == playbackProvenance) &&
            (identical(other.audioOnly, audioOnly) ||
                other.audioOnly == audioOnly) &&
            (identical(other.musicFormat, musicFormat) ||
                other.musicFormat == musicFormat) &&
            (identical(other.musicPolicy, musicPolicy) ||
                other.musicPolicy == musicPolicy) &&
            (identical(other.exportedMusic, exportedMusic) ||
                other.exportedMusic == exportedMusic) &&
            (identical(other.editedMusicExport, editedMusicExport) ||
                other.editedMusicExport == editedMusicExport) &&
            (identical(
                    other.pendingEditedMusicExport, pendingEditedMusicExport) ||
                other.pendingEditedMusicExport == pendingEditedMusicExport) &&
            (identical(other.container, container) ||
                other.container == container) &&
            (identical(other.audioTrackId, audioTrackId) ||
                other.audioTrackId == audioTrackId) &&
            (identical(other.captionLabel, captionLabel) ||
                other.captionLabel == captionLabel) &&
            (identical(other.lengthSeconds, lengthSeconds) ||
                other.lengthSeconds == lengthSeconds) &&
            (identical(other.quality, quality) || other.quality == quality));
  }

  @JsonKey(includeFromJson: false, includeToJson: false)
  @override
  int get hashCode => Object.hashAll([
        runtimeType,
        videoId,
        queueEntryId,
        explicitMusicDownload,
        notificationTicket,
        title,
        profileId,
        accountId,
        sourcePlan,
        const DeepCollectionEquality().hash(_attemptedSourceIds),
        downloadAttemptsUsed,
        renditionSelection,
        author,
        authorUrl,
        musicMetadata,
        const DeepCollectionEquality().hash(_sponsorSegments),
        const DeepCollectionEquality().hash(_chapters),
        sponsorEditSignature,
        downloadComplete,
        completedAt,
        providerAddedAt,
        estimatedAddedAt,
        downloadFailed,
        downloadFailureReason,
        downloadFailureHttpStatus,
        authenticationRequired,
        storageFailed,
        folderUri,
        storageUri,
        playbackProvenance,
        audioOnly,
        musicFormat,
        musicPolicy,
        exportedMusic,
        editedMusicExport,
        pendingEditedMusicExport,
        container,
        audioTrackId,
        captionLabel,
        lengthSeconds,
        quality
      ]);

  @override
  String toString() {
    return 'DownloadedVideo(videoId: $videoId, queueEntryId: $queueEntryId, explicitMusicDownload: $explicitMusicDownload, notificationTicket: $notificationTicket, title: $title, profileId: $profileId, accountId: $accountId, sourcePlan: $sourcePlan, attemptedSourceIds: $attemptedSourceIds, downloadAttemptsUsed: $downloadAttemptsUsed, renditionSelection: $renditionSelection, author: $author, authorUrl: $authorUrl, musicMetadata: $musicMetadata, sponsorSegments: $sponsorSegments, chapters: $chapters, sponsorEditSignature: $sponsorEditSignature, downloadComplete: $downloadComplete, completedAt: $completedAt, providerAddedAt: $providerAddedAt, estimatedAddedAt: $estimatedAddedAt, downloadFailed: $downloadFailed, downloadFailureReason: $downloadFailureReason, downloadFailureHttpStatus: $downloadFailureHttpStatus, authenticationRequired: $authenticationRequired, storageFailed: $storageFailed, folderUri: $folderUri, storageUri: $storageUri, playbackProvenance: $playbackProvenance, audioOnly: $audioOnly, musicFormat: $musicFormat, musicPolicy: $musicPolicy, exportedMusic: $exportedMusic, editedMusicExport: $editedMusicExport, pendingEditedMusicExport: $pendingEditedMusicExport, container: $container, audioTrackId: $audioTrackId, captionLabel: $captionLabel, lengthSeconds: $lengthSeconds, quality: $quality)';
  }
}

/// @nodoc
abstract mixin class _$DownloadedVideoCopyWith<$Res>
    implements $DownloadedVideoCopyWith<$Res> {
  factory _$DownloadedVideoCopyWith(
          _DownloadedVideo value, $Res Function(_DownloadedVideo) _then) =
      __$DownloadedVideoCopyWithImpl;
  @override
  @useResult
  $Res call(
      {String videoId,
      @JsonKey(includeFromJson: false, includeToJson: false)
      String? queueEntryId,
      @JsonKey(includeFromJson: false, includeToJson: false)
      String? explicitMusicDownload,
      String? notificationTicket,
      String title,
      String profileId,
      String? accountId,
      @JsonKey(
          fromJson: DownloadSourcePlan.tryFromJson,
          toJson: _downloadSourcePlanToJson)
      DownloadSourcePlan? sourcePlan,
      List<String> attemptedSourceIds,
      int downloadAttemptsUsed,
      String? renditionSelection,
      String? author,
      String? authorUrl,
      @_MusicMetadataConverter() MusicMetadata? musicMetadata,
      @_SponsorSegmentConverter() List<SponsorSegment> sponsorSegments,
      @_VideoChaptersConverter() List<VideoChapter>? chapters,
      String? sponsorEditSignature,
      bool downloadComplete,
      @JsonKey(fromJson: _readDownloadDate, toJson: _writeDownloadDate)
      DateTime? completedAt,
      @JsonKey(fromJson: _readDownloadDate, toJson: _writeDownloadDate)
      DateTime? providerAddedAt,
      @JsonKey(fromJson: _readDownloadDate, toJson: _writeDownloadDate)
      DateTime? estimatedAddedAt,
      bool downloadFailed,
      @JsonKey(unknownEnumValue: JsonKey.nullForUndefinedEnumValue)
      DownloadFailureReason? downloadFailureReason,
      @JsonKey(fromJson: downloadHttpStatus) int? downloadFailureHttpStatus,
      bool authenticationRequired,
      bool storageFailed,
      String? folderUri,
      String? storageUri,
      @_PlaybackProvenanceConverter()
      DownloadPlaybackProvenance? playbackProvenance,
      bool audioOnly,
      MusicDownloadFormat? musicFormat,
      @_MusicOfflinePolicyConverter() MusicOfflinePolicy? musicPolicy,
      @_MusicCopyConverter() ExportedMusicCopy? exportedMusic,
      @_MusicCopyConverter() ExportedMusicCopy? editedMusicExport,
      @_MusicCopyConverter() ExportedMusicCopy? pendingEditedMusicExport,
      DownloadContainer? container,
      String? audioTrackId,
      String? captionLabel,
      int lengthSeconds,
      String quality});
}

/// @nodoc
class __$DownloadedVideoCopyWithImpl<$Res>
    implements _$DownloadedVideoCopyWith<$Res> {
  __$DownloadedVideoCopyWithImpl(this._self, this._then);

  final _DownloadedVideo _self;
  final $Res Function(_DownloadedVideo) _then;

  /// Create a copy of DownloadedVideo
  /// with the given fields replaced by the non-null parameter values.
  @override
  @pragma('vm:prefer-inline')
  $Res call({
    Object? videoId = null,
    Object? queueEntryId = freezed,
    Object? explicitMusicDownload = freezed,
    Object? notificationTicket = freezed,
    Object? title = null,
    Object? profileId = null,
    Object? accountId = freezed,
    Object? sourcePlan = freezed,
    Object? attemptedSourceIds = null,
    Object? downloadAttemptsUsed = null,
    Object? renditionSelection = freezed,
    Object? author = freezed,
    Object? authorUrl = freezed,
    Object? musicMetadata = freezed,
    Object? sponsorSegments = null,
    Object? chapters = freezed,
    Object? sponsorEditSignature = freezed,
    Object? downloadComplete = null,
    Object? completedAt = freezed,
    Object? providerAddedAt = freezed,
    Object? estimatedAddedAt = freezed,
    Object? downloadFailed = null,
    Object? downloadFailureReason = freezed,
    Object? downloadFailureHttpStatus = freezed,
    Object? authenticationRequired = null,
    Object? storageFailed = null,
    Object? folderUri = freezed,
    Object? storageUri = freezed,
    Object? playbackProvenance = freezed,
    Object? audioOnly = null,
    Object? musicFormat = freezed,
    Object? musicPolicy = freezed,
    Object? exportedMusic = freezed,
    Object? editedMusicExport = freezed,
    Object? pendingEditedMusicExport = freezed,
    Object? container = freezed,
    Object? audioTrackId = freezed,
    Object? captionLabel = freezed,
    Object? lengthSeconds = null,
    Object? quality = null,
  }) {
    return _then(_DownloadedVideo(
      videoId: null == videoId
          ? _self.videoId
          : videoId // ignore: cast_nullable_to_non_nullable
              as String,
      queueEntryId: freezed == queueEntryId
          ? _self.queueEntryId
          : queueEntryId // ignore: cast_nullable_to_non_nullable
              as String?,
      explicitMusicDownload: freezed == explicitMusicDownload
          ? _self.explicitMusicDownload
          : explicitMusicDownload // ignore: cast_nullable_to_non_nullable
              as String?,
      notificationTicket: freezed == notificationTicket
          ? _self.notificationTicket
          : notificationTicket // ignore: cast_nullable_to_non_nullable
              as String?,
      title: null == title
          ? _self.title
          : title // ignore: cast_nullable_to_non_nullable
              as String,
      profileId: null == profileId
          ? _self.profileId
          : profileId // ignore: cast_nullable_to_non_nullable
              as String,
      accountId: freezed == accountId
          ? _self.accountId
          : accountId // ignore: cast_nullable_to_non_nullable
              as String?,
      sourcePlan: freezed == sourcePlan
          ? _self.sourcePlan
          : sourcePlan // ignore: cast_nullable_to_non_nullable
              as DownloadSourcePlan?,
      attemptedSourceIds: null == attemptedSourceIds
          ? _self._attemptedSourceIds
          : attemptedSourceIds // ignore: cast_nullable_to_non_nullable
              as List<String>,
      downloadAttemptsUsed: null == downloadAttemptsUsed
          ? _self.downloadAttemptsUsed
          : downloadAttemptsUsed // ignore: cast_nullable_to_non_nullable
              as int,
      renditionSelection: freezed == renditionSelection
          ? _self.renditionSelection
          : renditionSelection // ignore: cast_nullable_to_non_nullable
              as String?,
      author: freezed == author
          ? _self.author
          : author // ignore: cast_nullable_to_non_nullable
              as String?,
      authorUrl: freezed == authorUrl
          ? _self.authorUrl
          : authorUrl // ignore: cast_nullable_to_non_nullable
              as String?,
      musicMetadata: freezed == musicMetadata
          ? _self.musicMetadata
          : musicMetadata // ignore: cast_nullable_to_non_nullable
              as MusicMetadata?,
      sponsorSegments: null == sponsorSegments
          ? _self._sponsorSegments
          : sponsorSegments // ignore: cast_nullable_to_non_nullable
              as List<SponsorSegment>,
      chapters: freezed == chapters
          ? _self._chapters
          : chapters // ignore: cast_nullable_to_non_nullable
              as List<VideoChapter>?,
      sponsorEditSignature: freezed == sponsorEditSignature
          ? _self.sponsorEditSignature
          : sponsorEditSignature // ignore: cast_nullable_to_non_nullable
              as String?,
      downloadComplete: null == downloadComplete
          ? _self.downloadComplete
          : downloadComplete // ignore: cast_nullable_to_non_nullable
              as bool,
      completedAt: freezed == completedAt
          ? _self.completedAt
          : completedAt // ignore: cast_nullable_to_non_nullable
              as DateTime?,
      providerAddedAt: freezed == providerAddedAt
          ? _self.providerAddedAt
          : providerAddedAt // ignore: cast_nullable_to_non_nullable
              as DateTime?,
      estimatedAddedAt: freezed == estimatedAddedAt
          ? _self.estimatedAddedAt
          : estimatedAddedAt // ignore: cast_nullable_to_non_nullable
              as DateTime?,
      downloadFailed: null == downloadFailed
          ? _self.downloadFailed
          : downloadFailed // ignore: cast_nullable_to_non_nullable
              as bool,
      downloadFailureReason: freezed == downloadFailureReason
          ? _self.downloadFailureReason
          : downloadFailureReason // ignore: cast_nullable_to_non_nullable
              as DownloadFailureReason?,
      downloadFailureHttpStatus: freezed == downloadFailureHttpStatus
          ? _self.downloadFailureHttpStatus
          : downloadFailureHttpStatus // ignore: cast_nullable_to_non_nullable
              as int?,
      authenticationRequired: null == authenticationRequired
          ? _self.authenticationRequired
          : authenticationRequired // ignore: cast_nullable_to_non_nullable
              as bool,
      storageFailed: null == storageFailed
          ? _self.storageFailed
          : storageFailed // ignore: cast_nullable_to_non_nullable
              as bool,
      folderUri: freezed == folderUri
          ? _self.folderUri
          : folderUri // ignore: cast_nullable_to_non_nullable
              as String?,
      storageUri: freezed == storageUri
          ? _self.storageUri
          : storageUri // ignore: cast_nullable_to_non_nullable
              as String?,
      playbackProvenance: freezed == playbackProvenance
          ? _self.playbackProvenance
          : playbackProvenance // ignore: cast_nullable_to_non_nullable
              as DownloadPlaybackProvenance?,
      audioOnly: null == audioOnly
          ? _self.audioOnly
          : audioOnly // ignore: cast_nullable_to_non_nullable
              as bool,
      musicFormat: freezed == musicFormat
          ? _self.musicFormat
          : musicFormat // ignore: cast_nullable_to_non_nullable
              as MusicDownloadFormat?,
      musicPolicy: freezed == musicPolicy
          ? _self.musicPolicy
          : musicPolicy // ignore: cast_nullable_to_non_nullable
              as MusicOfflinePolicy?,
      exportedMusic: freezed == exportedMusic
          ? _self.exportedMusic
          : exportedMusic // ignore: cast_nullable_to_non_nullable
              as ExportedMusicCopy?,
      editedMusicExport: freezed == editedMusicExport
          ? _self.editedMusicExport
          : editedMusicExport // ignore: cast_nullable_to_non_nullable
              as ExportedMusicCopy?,
      pendingEditedMusicExport: freezed == pendingEditedMusicExport
          ? _self.pendingEditedMusicExport
          : pendingEditedMusicExport // ignore: cast_nullable_to_non_nullable
              as ExportedMusicCopy?,
      container: freezed == container
          ? _self.container
          : container // ignore: cast_nullable_to_non_nullable
              as DownloadContainer?,
      audioTrackId: freezed == audioTrackId
          ? _self.audioTrackId
          : audioTrackId // ignore: cast_nullable_to_non_nullable
              as String?,
      captionLabel: freezed == captionLabel
          ? _self.captionLabel
          : captionLabel // ignore: cast_nullable_to_non_nullable
              as String?,
      lengthSeconds: null == lengthSeconds
          ? _self.lengthSeconds
          : lengthSeconds // ignore: cast_nullable_to_non_nullable
              as int,
      quality: null == quality
          ? _self.quality
          : quality // ignore: cast_nullable_to_non_nullable
              as String,
    ));
  }
}

// dart format on
