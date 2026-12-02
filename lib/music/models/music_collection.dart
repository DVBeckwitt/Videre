import 'package:clipious/music/models/music_artist.dart';
import 'package:clipious/music/models/music_track.dart';
import 'package:clipious/utils/models/image_object.dart';
import 'package:clipious/videos/models/watch_video_selection.dart';

class MusicCollection {
  final String id;
  final String title;
  final List<String> artists;
  final List<MusicArtist> artistLinks;
  final MusicArtistCredit? playlistAuthor;
  final String? description;
  final List<ImageObject> thumbnails;
  final List<MusicTrack> tracks;
  final int? videoCount;
  final int? updated;
  final bool loadingComplete;
  final WatchVideoAccount? catalogAccount;
  final bool? isListed;

  const MusicCollection({
    required this.id,
    required this.title,
    this.artists = const [],
    this.artistLinks = const [],
    this.playlistAuthor,
    this.description,
    this.thumbnails = const [],
    this.tracks = const [],
    this.videoCount,
    this.updated,
    this.loadingComplete = true,
    this.catalogAccount,
    this.isListed,
  });
}
