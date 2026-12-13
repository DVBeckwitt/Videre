import 'package:clipious/videos/models/video.dart';
import 'package:json_annotation/json_annotation.dart';

import '../../utils/models/item_with_continuation.dart';

part 'channel_videos.g.dart';

@JsonSerializable()
class VideosWithContinuation extends ItemtWithContinuation<Video> {
  List<Video> videos;

  VideosWithContinuation(this.videos, String? continuation)
      : super(continuation);

  /// Older instances return an upload list without a continuation envelope.
  factory VideosWithContinuation.fromInstance(Object? data) {
    final rows = data is Map<String, dynamic> ? data['videos'] : data;
    if (rows is! List) throw const FormatException('Expected channel uploads');
    final uploads = Video.parseFeedRows(rows, requireReadable: true);
    final cursor = data is Map<String, dynamic> ? data['continuation'] : null;
    return VideosWithContinuation(
        uploads, cursor is String && cursor.trim().isNotEmpty ? cursor : null);
  }

  factory VideosWithContinuation.fromJson(Map<String, dynamic> json) =>
      _$VideosWithContinuationFromJson(json);

  Map<String, dynamic> toJson() => _$VideosWithContinuationToJson(this);

  @override
  List<Video> getItems() {
    return videos;
  }
}
