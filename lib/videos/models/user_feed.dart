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

  static final _channelId = RegExp(r'^UC[A-Za-z0-9_-]{22}$');
  static final _videoId = RegExp(r'^[A-Za-z0-9_-]{11}$');

  static List<Video> _parseUploads(List<dynamic> rows) => Video.parseFeedRows([
        for (final row in rows)
          if (row is Map<String, dynamic>) _withUploadVisibility(row),
      ]);

  static Map<String, dynamic> _withUploadVisibility(Map<String, dynamic> row) {
    final restrictedVisibility = [row['visibility'], row['privacy']].any(
        (value) =>
            value != null &&
            (value is! String || value.trim().toLowerCase() != 'public'));
    if (restrictedVisibility ||
        row['isPrivate'] == true ||
        row['isUnlisted'] == true ||
        row['membersOnly'] == true ||
        row['isMembersOnly'] == true) {
      return {...row, 'isListed': false};
    }
    // Invidious serializes both feed lists from its shared ChannelVideo table,
    // populated from public channel uploads. Those rows omit isListed.
    if (row
        case {
          'type': 'video' || 'shortVideo',
          'videoId': final String id,
          'authorId': final String author,
          'authorUrl': final String authorUrl,
        }
        when row['isListed'] == null &&
            _videoId.hasMatch(id) &&
            _channelId.hasMatch(author) &&
            Uri.tryParse(authorUrl)?.path == '/channel/$author') {
      return {...row, 'isListed': true};
    }
    return row;
  }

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
        notifications is List ? _parseUploads(notifications) : <Video>[];
    final uploads = videos is List ? _parseUploads(videos) : <Video>[];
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
