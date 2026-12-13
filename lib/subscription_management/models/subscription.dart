import 'package:json_annotation/json_annotation.dart';

part 'subscription.g.dart';

@JsonSerializable()
class Subscription {
  String author;
  String authorId;

  Subscription(this.author, this.authorId);

  /// A follow belongs to its channel ID even if the display name is absent.
  factory Subscription.fromInstance(Map<String, dynamic> row) {
    final id = row['authorId'] as String;
    final name = row['author'];
    return Subscription(
        name is String && name.trim().isNotEmpty ? name : id, id);
  }

  factory Subscription.fromJson(Map<String, dynamic> json) =>
      _$SubscriptionFromJson(json);

  Map<String, dynamic> toJson() => _$SubscriptionToJson(this);
}
