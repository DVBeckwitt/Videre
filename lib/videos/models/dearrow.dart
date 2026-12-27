import 'dart:async';

import 'package:clipious/globals.dart';
import 'package:clipious/videos/models/db/dearrow_cache.dart';
import 'package:clipious/videos/models/video.dart';
import 'package:json_annotation/json_annotation.dart';

import '../../settings/models/db/settings.dart';
import '../../utils/interfaces/db.dart';
import '../../utils/invidious_image.dart';

part 'dearrow.g.dart';

class _EnrichmentDeadline {
  final _expired = Completer<void>();

  bool get expired => _expired.isCompleted;

  void expire() => _expired.complete();

  Future<T?> wait<T>(Future<T> work) =>
      Future.any<T?>([work, _expired.future.then<T?>((_) => null)]);
}

@JsonSerializable()
class DeArrow {
  final List<DeArrowTitle> titles;
  final List<DeArrowThumbnail> thumbnails;

  @JsonKey(includeFromJson: false, includeToJson: false)
  late final String videoId;

  String? get thumbnailUrl => thumbnails.isNotEmpty
      ? 'https://dearrow-thumb.ajay.app/api/v1/getThumbnail?videoID=:id&time=:time'
          .replaceAll(':id', videoId)
          .replaceAll(":time", thumbnails.first.timestamp.toString())
      : null;

  DeArrow({required this.titles, required this.thumbnails});

  factory DeArrow.fromJson(Map<String, dynamic> json) =>
      _$DeArrowFromJson(json);

  Map<String, dynamic> toJson() => _$DeArrowToJson(this);

  static bool thumbnailsEnabled(IDbClient owner) =>
      owner.getSettings(dearrowSettingName)?.value == 'true' &&
      owner.getSettings(dearrowThumbnailsSettingName)?.value == 'true';

  static DeArrowCache? cachedMetadata(IDbClient owner, String videoId) {
    try {
      return owner.getDeArrowCache(videoId);
    } catch (_) {
      // An unreadable optional cache entry can be fetched again.
      return null;
    }
  }

  static Future<List<Video>> processVideos(List<Video>? videos,
      {IDbClient? owner, Duration? timeout, bool Function()? isCurrent}) async {
    final database = db;
    final library = owner ?? database.forProfile(database.profileId);
    final profile = library.profileId;
    final api = service;
    bool current() =>
        isCurrent?.call() != false &&
        identical(db, database) &&
        database.profileId == profile &&
        identical(service, api) &&
        library.getSettings(dearrowSettingName)?.value == 'true';
    if (videos != null && current()) {
      final doThumbnails = thumbnailsEnabled(library);
      final deadline = timeout == null ? null : _EnrichmentDeadline();
      final timer = deadline == null ? null : Timer(timeout!, deadline.expire);
      try {
        // Let each row keep the metadata it already received when the shared
        // budget ends, even when another row or an optional thumbnail stalls.
        return await Future.wait(videos.map((video) =>
            _deArrowVideo(video, doThumbnails, library, deadline, current)
                .catchError((Object _) => video)));
      } finally {
        timer?.cancel();
      }
    } else {
      return videos ?? [];
    }
  }

  static Future<Video> _deArrowVideo(
      Video video,
      bool doThumbnails,
      IDbClient library,
      _EnrichmentDeadline? deadline,
      bool Function() current) async {
    if (video.hasRestrictedWatchVisibility) return video;
    final cache = cachedMetadata(library, video.videoId);
    var result = video;
    if (cache != null) {
      if (cache.title != null) {
        result = result.copyWith(title: cache.title, deArrowed: true);
      }
      if (!doThumbnails) return result;
      if (cache.url != null && isDeArrowThumbnailUrl(cache.url!)) {
        return result.copyWith(deArrowThumbnailUrl: cache.url, deArrowed: true);
      }
    }

    final api = service;
    final lookup = api.getDeArrow(video.videoId);
    final deArrow =
        deadline == null ? await lookup : await deadline.wait(lookup);
    if (!current()) return video;
    if (deadline?.expired == true) return result;
    final title = deArrow?.titles.firstOrNull?.title;
    if (title != null) {
      result = result.copyWith(title: title, deArrowed: true);
    }
    String? verifiedThumbnail;
    final thumbnail = doThumbnails && thumbnailsEnabled(library)
        ? deArrow?.thumbnailUrl
        : null;
    if (thumbnail != null && isDeArrowThumbnailUrl(thumbnail)) {
      final check = api.testDeArrowThumbnail(thumbnail);
      final available =
          deadline == null ? await check : await deadline.wait(check);
      if (!current()) return video;
      if (deadline?.expired == true) return result;
      if (available == true && thumbnailsEnabled(library)) {
        verifiedThumbnail = thumbnail;
        result =
            result.copyWith(deArrowThumbnailUrl: thumbnail, deArrowed: true);
      }
    }

    final newCache = DeArrowCache(video.videoId)
      ..title = title ?? cache?.title
      ..url = verifiedThumbnail;
    if (newCache.title != null || newCache.url != null) {
      try {
        final write = library
            .upsertDeArrowCache(newCache)
            .timeout(const Duration(seconds: 1));
        if (deadline == null) {
          await write;
        } else {
          await deadline.wait(write);
        }
      } catch (_) {
        // Once metadata is ready, a cache failure can leave it usable.
      }
    }
    if (!current()) return video;
    return verifiedThumbnail != null && !thumbnailsEnabled(library)
        ? result.copyWith(deArrowThumbnailUrl: null)
        : result;
  }
}

@JsonSerializable()
class DeArrowTitle {
  final String? title;
  final bool original;
  final int votes;
  final bool locked;
  @JsonKey(name: 'UUID')
  final String? uuid;

  DeArrowTitle(
      {this.title,
      this.original = false,
      this.votes = 0,
      this.locked = false,
      this.uuid});

  factory DeArrowTitle.fromJson(Map<String, dynamic> json) =>
      _$DeArrowTitleFromJson(json);

  Map<String, dynamic> toJson() => _$DeArrowTitleToJson(this);
}

@JsonSerializable()
class DeArrowThumbnail {
  final double? timestamp;
  final bool original;
  final int votes;
  final bool locked;
  @JsonKey(name: 'UUID')
  final String? uuid;

  DeArrowThumbnail(
      {this.timestamp,
      this.original = false,
      this.votes = 0,
      this.locked = false,
      this.uuid});

  factory DeArrowThumbnail.fromJson(Map<String, dynamic> json) =>
      _$DeArrowThumbnailFromJson(json);

  Map<String, dynamic> toJson() => _$DeArrowThumbnailToJson(this);
}
