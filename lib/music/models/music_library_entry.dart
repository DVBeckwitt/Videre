import 'package:clipious/content_filter/community_models.dart';
import 'package:clipious/downloads/models/downloaded_video.dart';
import 'package:clipious/music/models/local_music_track.dart';
import 'package:clipious/music/models/music_artist.dart';
import 'package:clipious/music/models/music_version_origin.dart';
import 'package:clipious/music/models/music_collection.dart';
import 'package:clipious/music/models/song_artwork.dart';
import 'package:clipious/player/models/local_music_playback.dart';
import 'package:clipious/utils/models/image_object.dart';
import 'package:clipious/utils/invidious_image.dart';
import 'package:clipious/videos/models/ided_video.dart';
import 'package:clipious/videos/models/music_metadata.dart';
import 'package:clipious/videos/models/video.dart';
import 'package:clipious/videos/models/watch_video_selection.dart';

enum MusicLibraryKind { song, album, artist, playlist }

const musicLibraryMaximumBytes = 5 * 1024 * 1024;
const musicLibraryMaximumEntries = 10000;
const savedSongTitleMaximumLength = 1024;

List<MusicArtistCredit> playingArtistCredits(
    MusicMetadata music, IdedVideo? entry) {
  final credits = music.artistNavigationCredits;
  // Playback can copy the saved byline over a different uploader's name.
  return switch (entry) {
    Video() when entry.author != music.artist =>
      credits.withTopicUploader(entry.author, entry.authorId, entry.authorUrl),
    DownloadedVideo() when entry.author != music.artist =>
      credits.withTopicUploader(entry.author, null, entry.authorUrl),
    _ => credits,
  };
}

Video? catalogMusicVideoForPlayback(IdedVideo entry) {
  if (isLocalMusicPlaybackId(entry.videoId)) return null;
  return switch (entry) {
    Video(:final musicMetadata) when musicMetadata != null => entry,
    DownloadedVideo(:final musicMetadata, :final lengthSeconds)
        when musicMetadata != null =>
      Video(
          videoId: entry.videoId,
          title: musicMetadata.title,
          author: musicMetadata.artist,
          lengthSeconds: lengthSeconds,
          musicMetadata: musicMetadata,
          videoThumbnails: musicMetadata.thumbnails),
    _ => null,
  };
}

String? normalizeSavedSongTitle(Object? value) {
  if (value is! String) return null;
  final clean = value.replaceAll(RegExp(r'[\x00-\x1f\x7f-\x9f]'), ' ').trim();
  return clean.isEmpty || clean.runes.length > savedSongTitleMaximumLength
      ? null
      : clean;
}

/// Display metadata and public catalog identities, never playback responses.
class MusicLibraryEntry {
  final MusicLibraryKind kind;
  final String id;
  final String title;
  final String? savedTitle;
  final String subtitle;
  final List<MusicArtistCredit> artistCredits;
  final String? uploaderChannelId;
  final String? album;
  final String? albumPlaylistId;
  final int? durationSeconds;
  final List<ImageObject> thumbnails;
  final bool usesVideoThumbnails;
  final bool isArtTrack;
  final bool? isListed;
  final WatchVideoAccount? watchSource;
  final MusicVersionOrigin? versionOrigin;

  String get displayTitle => savedTitle ?? title;

  List<ImageObject> get coverThumbnails =>
      kind == MusicLibraryKind.song && !usesVideoThumbnails
          ? songCovers(thumbnails)
          : const [];

  List<ImageObject> get displayThumbnails => kind != MusicLibraryKind.song
      ? thumbnails
      : displaySongThumbnails(
          id, usesVideoThumbnails ? const [] : thumbnails, thumbnails,
          artTrack: isArtTrack);

  const MusicLibraryEntry({
    required this.kind,
    required this.id,
    required this.title,
    this.savedTitle,
    this.subtitle = '',
    this.artistCredits = const [],
    this.uploaderChannelId,
    this.album,
    this.albumPlaylistId,
    this.durationSeconds,
    this.thumbnails = const [],
    this.usesVideoThumbnails = false,
    this.isArtTrack = false,
    this.isListed,
    this.watchSource,
    this.versionOrigin,
  });

  factory MusicLibraryEntry.song(Video video) {
    final metadata = video.musicMetadata;
    if (metadata == null) throw ArgumentError('A music song is required');
    final server = (video.playbackConnection ?? video.backendPlayback)?.server;
    final instanceUrl = server?.url;
    final source = video.watchSourceForStorage ??
        (!video.canRoutePublicly && server != null
            ? WatchVideoAccount.fromServer(server)
            : null);
    final covers = songCovers(metadata.thumbnails);
    final frames = stockSongThumbnails(video.videoId, video.videoThumbnails,
        artTrack: metadata.isArtTrack, instanceUrl: instanceUrl);
    final useFrames =
        metadata.thumbnails.isEmpty || (covers.isEmpty && frames.isNotEmpty);
    final List<ImageObject> images;
    if (covers.isNotEmpty && frames.isNotEmpty) {
      // Bookmarks retain eight images. Reserve one slot for a supplied frame
      // in case none of the catalog cover renditions can be loaded later.
      final frame = metadata.isArtTrack
          ? frames.first
          : ImageObject.getBestThumbnail(frames)!;
      images = [...covers.take(7), frame];
    } else if (useFrames) {
      images = instanceUrl == null ? video.videoThumbnails : frames;
    } else {
      images = metadata.thumbnails;
    }
    return MusicLibraryEntry(
        kind: MusicLibraryKind.song,
        id: video.videoId,
        versionOrigin: metadata.versionOrigin,
        title: metadata.title,
        subtitle: metadata.artist,
        artistCredits: metadata.artistCredits,
        uploaderChannelId:
            musicUploaderChannelId(video.authorId, video.authorUrl),
        album: metadata.album,
        albumPlaylistId: metadata.albumPlaylistId,
        durationSeconds: video.lengthSeconds,
        isArtTrack: metadata.isArtTrack,
        isListed:
            video.hasRestrictedDownloadVisibility ? false : video.isListed,
        watchSource: source,
        usesVideoThumbnails: useFrames,
        thumbnails: images);
  }

  factory MusicLibraryEntry.deviceSong(LocalMusicTrack track) =>
      MusicLibraryEntry(
          kind: MusicLibraryKind.song,
          id: track.playbackId,
          title: track.title,
          subtitle: track.artist ?? '',
          album: track.album,
          durationSeconds: track.durationMs ~/ 1000);

  factory MusicLibraryEntry.collection(MusicCollection collection,
          {required bool album}) =>
      MusicLibraryEntry(
          kind: album ? MusicLibraryKind.album : MusicLibraryKind.playlist,
          id: collection.id,
          title: collection.title,
          isListed: collection.isListed,
          watchSource:
              collection.isListed == true ? null : collection.catalogAccount,
          subtitle: collection.artists.join(', '),
          thumbnails: collection.thumbnails);

  factory MusicLibraryEntry.artist(MusicArtist artist) => MusicLibraryEntry(
      kind: MusicLibraryKind.artist,
      id: artist.id,
      title: artist.name,
      thumbnails: artist.thumbnails);

  MusicLibraryEntry withSavedTitle(String? savedTitle) => _copy(savedTitle);

  MusicLibraryEntry restrictedTo(WatchVideoAccount source) =>
      _copy(savedTitle, restrictedSource: source);

  MusicLibraryEntry withUploaderChannelId(String uploader) =>
      _copy(savedTitle, uploader: uploader);

  MusicLibraryEntry _copy(String? savedTitle,
          {WatchVideoAccount? restrictedSource, String? uploader}) =>
      MusicLibraryEntry(
        kind: kind,
        id: id,
        title: title,
        savedTitle: savedTitle,
        versionOrigin: versionOrigin,
        subtitle: subtitle,
        artistCredits: artistCredits,
        uploaderChannelId: uploader ?? uploaderChannelId,
        album: album,
        albumPlaylistId: albumPlaylistId,
        durationSeconds: durationSeconds,
        thumbnails: thumbnails,
        usesVideoThumbnails: usesVideoThumbnails,
        isArtTrack: isArtTrack,
        isListed: restrictedSource == null ? isListed : false,
        watchSource: restrictedSource ?? watchSource,
      );

  Video toVideo() {
    if (kind != MusicLibraryKind.song || _deviceId.hasMatch(id)) {
      throw StateError('Only catalog songs can be played as videos');
    }
    final covers = coverThumbnails;
    final frames = covers.isEmpty
        ? const <ImageObject>[]
        : stockSongThumbnails(id, thumbnails, artTrack: isArtTrack);
    return Video(
        videoId: id,
        title: title,
        author: subtitle,
        authorId: uploaderChannelId,
        lengthSeconds: durationSeconds,
        isListed: isListed,
        watchSource: watchSource,
        videoThumbnails: frames.isNotEmpty ? frames : thumbnails,
        musicMetadata: MusicMetadata(
            title: title,
            artist: subtitle,
            artistCredits: artistCredits,
            album: album,
            albumPlaylistId: albumPlaylistId,
            thumbnails: covers,
            isArtTrack: isArtTrack,
            versionOrigin: versionOrigin));
  }

  Map<String, dynamic> toJson() => {
        'kind': kind.name,
        'id': id,
        if (versionOrigin != null && kind == MusicLibraryKind.song)
          'versionOrigin': versionOrigin!.encode(),
        'title': title,
        if (kind == MusicLibraryKind.song && savedTitle != null)
          'savedTitle': savedTitle,
        'subtitle': subtitle,
        if (artistCredits.isNotEmpty && kind == MusicLibraryKind.song)
          'artistCredits':
              artistCredits.map((credit) => credit.toJson()).toList(),
        if (kind == MusicLibraryKind.song)
          if (normalizeChannelId(uploaderChannelId) case final uploader?)
            'uploaderChannelId': uploader,
        if (album != null) 'album': album,
        if (kind == MusicLibraryKind.song &&
            validMusicAlbumPlaylistId(albumPlaylistId) != null)
          'albumPlaylistId': albumPlaylistId,
        if (durationSeconds != null) 'durationSeconds': durationSeconds,
        'thumbnails': thumbnails.map((image) => image.toJson()).toList(),
        if (usesVideoThumbnails) 'usesVideoThumbnails': true,
        if (isArtTrack && kind == MusicLibraryKind.song) 'isArtTrack': true,
        if (kind != MusicLibraryKind.artist && isListed != null)
          'isListed': isListed,
        if (kind != MusicLibraryKind.artist && watchSource != null)
          'watchSource': watchSource!.toJson(),
      };

  bool get needsSongDetails =>
      kind == MusicLibraryKind.song &&
      _songId.stringMatch(id) == id &&
      (title == id ||
          subtitle.isEmpty ||
          durationSeconds == null ||
          thumbnails.isEmpty);

  static final _id = RegExp(r'^[A-Za-z0-9_-]{1,128}$');
  static final _songId = RegExp(r'^[A-Za-z0-9_-]{11}$');
  static final _deviceId = RegExp(r'^device:[0-9a-f]{64}$');

  /// Skip malformed rows individually so one damaged bookmark cannot hide the
  /// rest of a person's library. Copy only the explicitly supported fields.
  static MusicLibraryEntry? tryParse(Object? value) => _tryParse(value);

  /// Device Likes retain only the catalog's stable ID and display text.
  static MusicLibraryEntry? tryParseLikedSong(Object? value) {
    if (value is! Map || value['kind'] != MusicLibraryKind.song.name) {
      return null;
    }
    return _tryParse(value, allowDevice: true);
  }

  static MusicLibraryEntry? _tryParse(Object? value,
      {bool allowDevice = false}) {
    if (value is! Map) return null;
    final kind = MusicLibraryKind.values
        .where((kind) => kind.name == value['kind'])
        .firstOrNull;
    final id = value['id'];
    final title = _text(value['title']);
    if (kind == null || id is! String || title == null) {
      return null;
    }
    final device = allowDevice && _deviceId.stringMatch(id) == id;
    if (!device && _id.stringMatch(id) != id) return null;
    final duration = value['durationSeconds'];
    final durationSeconds =
        duration is int && duration >= 0 && duration <= 604800
            ? duration
            : null;
    if (device) {
      return MusicLibraryEntry(
          kind: kind,
          id: id,
          title: title,
          subtitle: _text(value['subtitle']) ?? '',
          album: _text(value['album']),
          durationSeconds: durationSeconds);
    }
    final hasSource =
        kind != MusicLibraryKind.artist && value.containsKey('watchSource');
    final source =
        hasSource ? WatchVideoAccount.tryParse(value['watchSource']) : null;
    if (hasSource && source == null) return null;
    final listed = value['isListed'];
    final uploader = value['uploaderChannelId'];
    final images = value['thumbnails'];
    final thumbnails = [
      if (images is List)
        for (final image in images.take(8))
          if (_image(image) case final image?) image,
    ];
    final usesVideoThumbnails = kind == MusicLibraryKind.song &&
        (value['usesVideoThumbnails'] is bool
            ? value['usesVideoThumbnails'] as bool
            : thumbnails.any((image) => isInvidiousThumbnailUrl(image.url)) &&
                songCovers(thumbnails).isEmpty);
    return MusicLibraryEntry(
        kind: kind,
        id: id,
        title: title,
        versionOrigin: kind == MusicLibraryKind.song
            ? MusicVersionOrigin.decode(value['versionOrigin'], id)
            : null,
        savedTitle: kind == MusicLibraryKind.song
            ? normalizeSavedSongTitle(value['savedTitle'])
            : null,
        subtitle: _text(value['subtitle']) ?? '',
        artistCredits: kind == MusicLibraryKind.song
            ? MusicArtistCredit.parseList(value['artistCredits'])
            : const [],
        uploaderChannelId: kind == MusicLibraryKind.song && uploader is String
            ? normalizeChannelId(uploader)
            : null,
        album: _text(value['album']),
        albumPlaylistId: kind == MusicLibraryKind.song
            ? validMusicAlbumPlaylistId(value['albumPlaylistId'])
            : null,
        durationSeconds: durationSeconds,
        usesVideoThumbnails: usesVideoThumbnails,
        isArtTrack:
            kind == MusicLibraryKind.song && value['isArtTrack'] == true,
        isListed:
            kind != MusicLibraryKind.artist && listed is bool ? listed : null,
        watchSource: source,
        thumbnails: thumbnails);
  }

  static String? _text(Object? value) {
    if (value is! String) return null;
    final clean = value.replaceAll(RegExp(r'[\x00-\x1f\x7f]'), ' ').trim();
    return clean.isEmpty ? null : String.fromCharCodes(clean.runes.take(1024));
  }

  static ImageObject? _image(Object? value) {
    if (value is! Map || value['url'] is! String) return null;
    final url = value['url'] as String;
    final uri = Uri.tryParse(url);
    // Invidious catalog artists and playlists also supply instance image
    // paths. Their bookmark kind must not discard otherwise valid artwork.
    final instanceFallback = isInvidiousThumbnailUrl(url) &&
        uri != null &&
        ((!uri.hasScheme && !uri.hasAuthority) ||
            (uri.scheme == 'http' && uri.host.isNotEmpty));
    if (url.length > 2048 ||
        uri == null ||
        (!instanceFallback && (uri.scheme != 'https' || uri.host.isEmpty)) ||
        uri.userInfo.isNotEmpty) {
      return null;
    }
    // Art does not need request credentials, signed query strings, or fragments.
    final clean = Uri(
            scheme: uri.hasScheme ? uri.scheme : null,
            host: uri.hasAuthority ? uri.host : null,
            port: uri.hasPort ? uri.port : null,
            path: uri.path)
        .toString();
    int size(Object? value) =>
        value is int && value >= 0 && value <= 16384 ? value : 0;
    return ImageObject(
        null, clean, size(value['width']), size(value['height']));
  }
}
