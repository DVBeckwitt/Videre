import 'dart:core';

import 'package:clipious/videos/models/video.dart';

import '../../channels/models/channel.dart';
import '../../playlists/models/playlist.dart';

class SearchResults {
  /// Server row count before discarding private, malformed or unrelated rows.
  final int? rawCount;

  SearchResults({this.rawCount});

  List<Video> videos = [];
  List<Playlist> playlists = [];
  List<Channel> channels = [];

  ({List<T> items, int rawCount}) pageOf<T>(List<T> items) =>
      (items: items, rawCount: rawCount ?? items.length);
}
