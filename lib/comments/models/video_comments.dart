import 'package:json_annotation/json_annotation.dart';

import 'comment.dart';

part 'video_comments.g.dart';

@JsonSerializable()
class VideoComments {
  int? commentCount;
  String? videoId;
  String? continuation;
  List<Comment> comments = [];
  // Shared by the Watch preview and panel; the instance returns raw pages.
  @JsonKey(includeFromJson: false, includeToJson: false)
  final Set<String> consumedContinuations;

  VideoComments(
      this.commentCount, this.videoId, this.continuation, this.comments,
      {this.consumedContinuations = const {}});

  factory VideoComments.fromJson(Map<String, dynamic> json) {
    // Parse the envelope independently. Deleted or malformed siblings must not
    // discard the readable replies, total, or next-page cursor.
    final page = _$VideoCommentsFromJson({...json, 'comments': const []});
    final rows = json['comments'];
    if (rows == null) return page;
    if (rows is! List) throw const FormatException('Invalid comment list.');
    for (final row in rows) {
      if (row is! Map<String, dynamic>) continue;
      try {
        page.comments.add(Comment.fromJson(row));
      } on TypeError {
        continue;
      } on FormatException {
        continue;
      }
    }
    if (rows.isNotEmpty && page.comments.isEmpty) {
      throw const FormatException('Could not read any comments on this page.');
    }
    return page;
  }

  Map<String, dynamic> toJson() => _$VideoCommentsToJson(this);
}
