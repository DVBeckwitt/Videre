import 'package:clipious/music/models/music_album.dart';
import 'package:clipious/music/models/music_artist.dart';
import 'package:clipious/music/models/music_collection.dart';
import 'package:clipious/music/models/music_track.dart';

class MusicArtistPage {
  final MusicArtist artist;
  final String? description;
  final List<MusicTrack> songs;

  /// A Topic profile may have recent uploads even without a working Videos tab.
  /// Null for profiles without an identified Topic origin.
  final List<MusicTrack>? topicRecentUploads;
  final bool loadsUploadsSeparately;
  final List<MusicAlbum> albums;
  final List<MusicAlbum> singles;

  const MusicArtistPage({
    required this.artist,
    this.description,
    this.songs = const [],
    this.topicRecentUploads,
    this.loadsUploadsSeparately = false,
    this.albums = const [],
    this.singles = const [],
  });
}

/// A verified artist channel offered when the Topic identity is ambiguous.
class MusicArtistMatch {
  final MusicArtist artist;
  final int? subscriberCount;

  const MusicArtistMatch({required this.artist, this.subscriberCount});
}

class MusicArtistChoiceRequired implements Exception {
  final List<MusicArtistMatch> matches;

  const MusicArtistChoiceRequired(this.matches);
}

/// One page of uploads exposed by the artist's channel.
class MusicArtistUploads {
  final List<MusicTrack> songs;

  /// Identifies this page's source recordings before visibility filters.
  final String? sourceSignature;
  final String? continuation;
  final bool recent;
  final bool topicUploadsUnavailable;
  final MusicArtistUploadsLoader? loadMorePlaylist;

  const MusicArtistUploads(
      {this.songs = const [],
      this.sourceSignature,
      this.continuation,
      this.recent = false,
      this.topicUploadsUnavailable = false,
      this.loadMorePlaylist});
}

typedef MusicArtistUploadsLoader = Future<MusicArtistUploads> Function(
    bool Function() isCurrent);

/// A page of public release playlists from the artist's channel.
class MusicArtistReleases {
  final List<MusicCollection> releases;

  /// Identifies this page's source playlists before release validation.
  final String? sourceSignature;
  final String? continuation;

  const MusicArtistReleases(
      {this.releases = const [], this.sourceSignature, this.continuation});
}

class MusicArtistSongSearchPage {
  final List<MusicTrack> songs;
  final bool hasMore;

  /// Provider result identities, including rows that cannot appear as artist songs.
  final List<String>? sourceIds;

  const MusicArtistSongSearchPage(
      {this.songs = const [], this.hasMore = false, this.sourceIds});
}
