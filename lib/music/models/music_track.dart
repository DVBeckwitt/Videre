import 'package:clipious/music/models/music_artist.dart';
import 'package:clipious/music/models/music_version_origin.dart';
import 'package:clipious/music/models/song_artwork.dart';
import 'package:clipious/utils/models/image_object.dart';
import 'package:clipious/videos/models/music_metadata.dart';
import 'package:clipious/videos/models/video.dart';
import 'package:clipious/videos/models/watch_video_selection.dart';

class MusicTrack {
  final String videoId;
  final String title;
  final List<String> _artists;
  final List<MusicArtist> _artistLinks;
  final List<MusicArtistCredit> _savedCredits;
  List<String> get artists =>
      _savedCredits.isEmpty ? _artists : _savedCredits.artistNames;
  List<MusicArtist> get artistLinks =>
      _savedCredits.isEmpty ? _artistLinks : _savedCredits.artistLinks;
  List<MusicArtistCredit> get artistCredits => _savedCredits.isEmpty
      ? MusicArtistCredit.fromCatalog(_artists, _artistLinks)
      : _savedCredits;
  final String? uploaderChannelId;
  final String? uploaderChannelUrl;
  final String? uploaderName;
  final String? albumId;
  String? get albumPlaylistId => validMusicAlbumPlaylistId(albumId);
  final String? albumTitle;
  final int? durationSeconds;
  final int? playlistIndex;
  final String? playlistIndexId;

  /// Catalog art and stock video images have different display roles.
  final List<ImageObject> thumbnails;
  final List<ImageObject> videoThumbnails;
  final bool isArtTrack;

  /// Chart-only evidence from a verified publisher and live details.
  final bool verifiedRecordingPublisher;

  /// Full details advertised an admitted audio source for this chart lookup.
  /// This is not evidence that the player has opened it.
  final bool hasChartAudioSource;

  /// Current genre metadata from a validated playlist or a full recording
  /// with an admitted audio source. Confers no playback or portability proof.
  final bool isGenreListing;

  /// A public Discover listing, without independent recording details.
  final bool discoveryPreview;
  final bool? isListed;
  final bool? isUpcoming;
  final int? premiereTimestamp;
  final bool? liveNow;
  final bool? paid;
  final bool? premium;
  final bool filtered;
  final bool filterHide;
  final WatchVideoAccount? watchSource;
  final MusicVersionOrigin? versionOrigin;

  List<ImageObject> get displayThumbnails =>
      displaySongThumbnails(videoId, thumbnails, videoThumbnails,
          artTrack: isArtTrack);

  MusicMetadata get musicMetadata {
    final names =
        artists.isEmpty ? artistLinks.map((artist) => artist.name) : artists;
    return MusicMetadata(
      title: title,
      versionOrigin: versionOrigin,
      artist: names.join(', '),
      artistCredits: artistCredits,
      album: albumTitle,
      albumPlaylistId: albumPlaylistId,
      thumbnails: songCovers(thumbnails),
      isArtTrack: isArtTrack,
    );
  }

  /// Fresh metadata for immediate playback of an interactive song link.
  /// Ordinary conversion stays catalog-only so later selections and bookmarks
  /// do not reuse expired streams or carry request credentials.
  final Video? playbackVideo;

  const MusicTrack({
    required this.videoId,
    required this.title,
    List<String> artists = const [],
    List<MusicArtist> artistLinks = const [],
    List<MusicArtistCredit> artistCredits = const [],
    this.uploaderChannelId,
    this.uploaderChannelUrl,
    this.uploaderName,
    String? albumId,
    String? albumPlaylistId,
    this.albumTitle,
    this.durationSeconds,
    this.playlistIndex,
    this.playlistIndexId,
    this.thumbnails = const [],
    this.videoThumbnails = const [],
    this.isArtTrack = false,
    this.verifiedRecordingPublisher = false,
    this.hasChartAudioSource = false,
    this.isGenreListing = false,
    this.discoveryPreview = false,
    this.isListed,
    this.isUpcoming,
    this.premiereTimestamp,
    this.liveNow,
    this.paid,
    this.premium,
    this.filtered = false,
    this.filterHide = false,
    this.watchSource,
    this.versionOrigin,
    this.playbackVideo,
  })  : albumId = albumPlaylistId ?? albumId,
        _artists = artists,
        _artistLinks = artistLinks,
        _savedCredits = artistCredits;

  Video toVideo() => Video(
        videoId: videoId,
        title: title,
        author: uploaderName ?? artists.join(', '),
        authorId: uploaderChannelId,
        authorUrl: uploaderChannelUrl,
        lengthSeconds: durationSeconds,
        isListed: isListed,
        isUpcoming: isUpcoming,
        premiereTimestamp: premiereTimestamp,
        liveNow: liveNow,
        paid: paid,
        premium: premium,
        filtered: filtered,
        filterHide: filterHide,
        watchSource: watchSource,
        index: playlistIndex,
        indexId: playlistIndexId,
        videoThumbnails: videoThumbnails.isEmpty ? thumbnails : videoThumbnails,
        musicMetadata: musicMetadata,
      );
}
