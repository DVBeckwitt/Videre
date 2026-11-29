import 'package:clipious/videos/models/video.dart';
import 'package:json_annotation/json_annotation.dart';

part 'user_feed.g.dart';

@JsonSerializable()
class UserFeed {
  List<Video>? notifications = [];
  List<Video>? videos = [];

  // The server paginates before malformed, duplicate, or hidden rows are removed.
  @JsonKey(includeFromJson: false, includeToJson: false)
  final int? receivedCount;

  UserFeed(this.notifications, this.videos, {this.receivedCount});

  factory UserFeed.fromInstance(Object? data) {
    if (data is! Map<String, dynamic>) {
      throw const FormatException('Expected an account feed');
    }
    final notifications = data['notifications'];
    final videos = data['videos'];
    if (notifications is! List && videos is! List) {
      throw const FormatException('Expected account feed entries');
    }
    final notices =
        notifications is List ? Video.parseFeedRows(notifications) : <Video>[];
    final uploads = videos is List ? Video.parseFeedRows(videos) : <Video>[];
    final count = (notifications is List ? notifications.length : 0) +
        (videos is List ? videos.length : 0);
    if (notices.isEmpty &&
        uploads.isEmpty &&
        (count > 0 ||
            (notifications != null && notifications is! List) ||
            (videos != null && videos is! List))) {
      throw const FormatException(
          'The account feed contained no readable videos');
    }
    return UserFeed(notices, uploads, receivedCount: count);
  }

  factory UserFeed.fromJson(Map<String, dynamic> json) =>
      _$UserFeedFromJson(json);

  Map<String, dynamic> toJson() => _$UserFeedToJson(this);
}
