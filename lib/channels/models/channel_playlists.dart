import 'package:clipious/playlists/models/playlist.dart';
import 'package:clipious/utils/models/item_with_continuation.dart';
import 'package:json_annotation/json_annotation.dart';

part 'channel_playlists.g.dart';

@JsonSerializable()
class ChannelPlaylists extends ItemtWithContinuation<Playlist> {
  List<Playlist> playlists;

  ChannelPlaylists(this.playlists, String? continuation) : super(continuation);

  factory ChannelPlaylists.fromInstance(Object? data) {
    if (data is! Map<String, dynamic> || data['playlists'] is! List) {
      throw const FormatException('Expected channel playlists');
    }
    final rows = data['playlists'] as List;
    final playlists = rows.map(Playlist.tryParseListing).nonNulls.toList();
    if (rows.isNotEmpty && playlists.isEmpty) {
      throw const FormatException('No readable channel playlists');
    }
    final cursor = data['continuation'];
    return ChannelPlaylists(playlists,
        cursor is String && cursor.trim().isNotEmpty ? cursor : null);
  }

  factory ChannelPlaylists.fromJson(Map<String, dynamic> json) =>
      _$ChannelPlaylistsFromJson(json);

  Map<String, dynamic> toJson() => _$ChannelPlaylistsToJson(this);

  @override
  List<Playlist> getItems() {
    return playlists;
  }
}
