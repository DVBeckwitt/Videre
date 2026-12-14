import 'package:clipious/downloads/models/downloaded_video.dart';
import 'package:clipious/utils/interfaces/db.dart';
import 'package:clipious/videos/models/music_metadata.dart';
import 'package:clipious/videos/models/video.dart';
import 'package:json_annotation/json_annotation.dart';

import '../../../globals.dart';
import '../../../playlists/models/playlist_reference.dart';
import '../../../settings/models/db/server.dart';
import '../../../utils/models/image_object.dart';
import '../watch_video_selection.dart';

part 'history_video_cache.g.dart';

/// The Videre section in which a playback entry was selected.
enum PlaybackHistoryOrigin { video, music }

/// A pending play may fill its history row once, unless a later edit cancels it.
/// Music events can keep the write open to checkpoint observed playback.
class PlaybackHistoryWrite {
  final String profileId;
  final PlaybackHistoryOrigin origin;
  final String videoId;
  final Future<bool> Function(
      HistoryVideoCache, PlaylistReference?, bool, bool Function()) _store;
  final Future<void> Function(Duration, bool Function())? _storeListeningTime;
  final void Function(PlaybackHistoryWrite)? _onFinish;
  bool _cancelled = false;
  bool _started = false;
  Future<bool>? _listeningStart;

  PlaybackHistoryWrite(this.profileId, this.origin, this.videoId, this._store,
      {Future<void> Function(Duration, bool Function())? storeListeningTime,
      void Function(PlaybackHistoryWrite)? onFinish})
      : _storeListeningTime = storeListeningTime,
        _onFinish = onFinish;

  Future<void> record(HistoryVideoCache entry,
      {PlaylistReference? playlist, bool trackElapsed = false}) async {
    if (_cancelled || _started) return;
    _started = true;
    final tracksElapsed = trackElapsed && _storeListeningTime != null;
    var keepOpen = false;
    try {
      if (entry.videoId != videoId) {
        throw ArgumentError('Playback history belongs to another video.');
      }
      final stored = _store(entry, playlist, tracksElapsed, () => !_cancelled);
      if (tracksElapsed) _listeningStart = stored;
      keepOpen = await stored && tracksElapsed;
    } finally {
      if (!keepOpen) cancel();
    }
  }

  /// Checkpoint the total observed playback since this occurrence started.
  Future<void> recordListeningTime(Duration elapsed) async {
    final start = _listeningStart;
    final store = _storeListeningTime;
    if (_cancelled ||
        start == null ||
        store == null ||
        elapsed <= Duration.zero) {
      return;
    }
    if (await start && !_cancelled) {
      await store(elapsed, () => !_cancelled);
    }
  }

  void cancel() {
    if (_cancelled) return;
    _cancelled = true;
    _onFinish?.call(this);
  }
}

@JsonSerializable(explicitToJson: true)
class HistoryVideoCache {
  String title;
  String? author;
  String? authorId;
  int? lengthSeconds;
  // Preserve catalog artwork routing and reopen listened songs as Music.
  MusicMetadata? musicMetadata;

  final bool playedFromDownload;
  final String? downloadAccountId;
  @JsonKey(includeFromJson: false, includeToJson: false)
  PlaybackHistoryOrigin? origin;
  WatchVideoAccount? _watchSource;
  bool _publicRecording = false;
  bool _isShort = false;

  String videoId;
  DateTime created = DateTime.now();

  String thumbnail;

  HistoryVideoCache(this.videoId, this.title, this.author, this.thumbnail,
      {this.authorId,
      this.lengthSeconds,
      this.musicMetadata,
      this.playedFromDownload = false,
      this.downloadAccountId});

  factory HistoryVideoCache.fromJson(Map<String, dynamic> json) =>
      _$HistoryVideoCacheFromJson(json)
        .._watchSource = WatchVideoAccount.tryParse(json['watchSource'])
        .._isShort = json['isShort'] == true
        .._publicRecording =
            json['publicRecording'] == true && !json.containsKey('watchSource');

  Map<String, dynamic> toJson() {
    final row = _$HistoryVideoCacheToJson(this);
    if (!playedFromDownload) {
      row.remove('playedFromDownload');
      row.remove('downloadAccountId');
    }
    if (_watchSource case final source?) row['watchSource'] = source.toJson();
    if (_publicRecording) row['publicRecording'] = true;
    if (_isShort) row['isShort'] = true;
    return row;
  }

  /// Watch and Music history keep their existing profile owner. The route
  /// reference only constrains a later replay of a source-bound recording.
  void rememberPlaybackSource(Video? video, {required String profileId}) {
    if (video == null) return;
    final bound = video.watchSourceForStorage;
    final route = video.playbackConnection ?? video.backendPlayback;
    final account = route?.preferredServer;
    _publicRecording = video.canRoutePublicly;
    _isShort = video.isShort;
    _watchSource = bound != null
        ? (bound.profileId == profileId ? bound : null)
        : account != null && account.profileId == profileId && !_publicRecording
            ? WatchVideoAccount.fromServer(account)
            : null;
  }

  /// An explicit offline play can reopen the same profile's saved rendition,
  /// including older downloads which have no online substitution provenance.
  DownloadedVideo? replayDownload(IDbClient database) {
    if (!playedFromDownload) return null;
    final saved = database.getDownloadByVideoId(videoId);
    if (saved == null ||
        saved.profileId != database.profileId ||
        saved.accountId != downloadAccountId ||
        !saved.downloadComplete ||
        saved.downloadFailed ||
        saved.storageFailed ||
        saved.authenticationRequired) {
      return null;
    }
    return saved;
  }

  Video toVideo() {
    return Video(
        title: title,
        videoId: videoId,
        author: author,
        authorId: authorId,
        lengthSeconds: lengthSeconds,
        isShort: _isShort,
        musicMetadata: musicMetadata,
        isListed: _publicRecording ? true : null,
        watchSource: _watchSource,
        videoThumbnails: [ImageObject("high", thumbnail, 1280, 720)]);
  }

  /// A saved account slot can be authorized as a different server user.
  bool get publicRecording => _publicRecording;

  static Future<HistoryVideoCache> fromVideoIdToVideo(String e,
      {bool cacheFetched = true, Server? historyAccount}) async {
    final owner = db.forProfile(db.profileId);
    var cachedVideo = owner.getHistoryVideoByVideoId(e);
    final source = historyAccount == null
        ? null
        : WatchVideoAccount.fromServer(historyAccount);
    final savedAccount = source?.resolve(owner);
    if (source != null && savedAccount == null) {
      throw StateError('The history account is unavailable.');
    }
    if (source != null && cachedVideo?.publicRecording == false) {
      cachedVideo = null;
    }
    if (historyAccount != null &&
        cachedVideo != null &&
        !service.isCurrentServerHistoryAccount(historyAccount)) {
      throw StateError('The selected history account changed.');
    }
    if (cachedVideo == null) {
      final vid = historyAccount != null
          ? await service.getServerHistoryVideo(e, historyAccount)
          : await service.getVideo(e,
              serverOverride: await owner.getCurrentlySelectedServer());
      cachedVideo = HistoryVideoCache(vid.videoId, vid.title ?? '', vid.author,
          ImageObject.getBestThumbnail(vid.videoThumbnails)?.url ?? '',
          authorId: vid.authorId,
          lengthSeconds: vid.lengthSeconds,
          musicMetadata: vid.musicMetadata)
        ..rememberPlaybackSource(vid, profileId: owner.profileId);
      if (cacheFetched && historyAccount == null) {
        await owner.upsertHistoryVideo(cachedVideo);
      }
    }
    return cachedVideo;
  }
}
