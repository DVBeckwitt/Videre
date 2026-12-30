// ignore_for_file: invalid_annotation_target

import 'package:clipious/music/models/music_artist.dart';
import 'package:clipious/music/models/song_artwork.dart';
import 'package:clipious/settings/models/db/server.dart';
import 'package:clipious/player/models/backend_playback.dart';
import 'package:clipious/settings/models/db/video_filter.dart';
import 'package:clipious/utils/models/sharelink.dart';
import 'package:clipious/videos/models/ided_video.dart';
import 'package:freezed_annotation/freezed_annotation.dart';
import 'package:html/dom.dart' as dom;
import 'package:html/parser.dart' as html;

import '../../utils/models/image_object.dart';
import '../../utils/models/media_timestamp.dart';
import 'adaptive_format.dart';
import 'caption.dart';
import 'format_stream.dart';
import 'music_metadata.dart';
import 'storyboard.dart';
import 'video_chapter.dart';
import 'watch_video_selection.dart';

part 'video.freezed.dart';
part 'video.g.dart';

/// Depending on versions, the published field can be a full formatted date or a timestamp
/// sometimes the published field is like this
///
///   "published": 1738022400,
///
/// sometimes it is:
///
///       "published": "2025-01-28T19:00:26Z",
int? _parsePublished(dynamic published) {
  if (published == null) return null;

  if (published is int) {
    return published;
  } else if (published is String) {
    try {
      return DateTime.parse(published).millisecondsSinceEpoch ~/ 1000;
    } catch (e) {
      return null;
    }
  }

  return null;
}

List<T>? _parseMediaRows<T>(
  Object? value,
  T Function(Map<String, dynamic>) parse,
) {
  if (value is! List) return null;

  final rows = <T>[];
  for (final item in value) {
    if (item is! Map) continue;
    try {
      rows.add(parse(Map<String, dynamic>.from(item)));
    } catch (_) {
      // One incomplete format or caption must not make the video unplayable.
    }
  }
  return rows;
}

List<AdaptiveFormat>? _parseAdaptiveFormats(Object? value) =>
    _parseMediaRows(value, AdaptiveFormat.fromJson);

List<FormatStream>? _parseFormatStreams(Object? value) =>
    _parseMediaRows(value, FormatStream.fromJson);

bool _parseIsShort(Object? value) => value == true;

@freezed
sealed class Video with _$Video implements ShareLinks, IdedVideo {
  @Implements<ShareLinks>()
  @Implements<IdedVideo>()
  const factory Video(
      {required String videoId,
      int? viewCount,
      @JsonKey(fromJson: _parsePublished) int? published,
      int? index,
      String? indexId,
      String? publishedText,
      bool? isUpcoming,
      int? premiereTimestamp,
      String? dashUrl,
      String? description,
      String? descriptionHtml,
      @Default([]) List<String> keywords,
      int? likeCount,
      int? dislikeCount,
      bool? paid,
      bool? premium,
      bool? isFamilyFriendly,
      @Default([]) List<String> allowedRegions,
      String? genre,
      String? genreUrl,
      @Default([]) List<ImageObject> authorThumbnails,
      String? subCountText,
      @Default(false) bool allowRatings,
      double? rating,
      bool? isListed,
      // A credential-free account binding from Videre's originating context.
      // API metadata cannot set or replace it.
      @JsonKey(includeFromJson: false, includeToJson: false)
      WatchVideoAccount? watchSource,
      bool? liveNow,
      String? hlsUrl,
      @JsonKey(fromJson: _parseAdaptiveFormats)
      List<AdaptiveFormat>? adaptiveFormats,
      @JsonKey(fromJson: _parseFormatStreams) List<FormatStream>? formatStreams,
      @Default([]) List<Caption> captions,
      @JsonKey(fromJson: Storyboard.parseList)
      @Default([])
      List<Storyboard> storyboards,
      @JsonKey(fromJson: VideoChapter.parseList, toJson: VideoChapter.writeList)
      @Default([])
      List<VideoChapter> chapters,
      @Default([]) List<Video> recommendedVideos,
      String? title,
      // Positive evidence from a Shorts listing, link or explicit API flag.
      @JsonKey(fromJson: _parseIsShort) @Default(false) bool isShort,
      int? lengthSeconds,
      String? author,
      String? authorId,
      String? authorUrl,
      @Default([]) List<ImageObject> videoThumbnails,
      MusicMetadata? musicMetadata,
      // Queue occurrences are local playback state, never Invidious metadata.
      @JsonKey(includeFromJson: false, includeToJson: false)
      String? queueEntryId,
      @JsonKey(includeFromJson: false, includeToJson: false)
      @Default(false)
      bool filtered,
      @JsonKey(includeFromJson: false, includeToJson: false)
      @Default([])
      List<VideoFilter> matchedFilters,
      @JsonKey(includeFromJson: false, includeToJson: false)
      @Default(false)
      bool filterHide,
      @JsonKey(includeFromJson: false, includeToJson: false)
      @Default(false)
      bool deArrowed,
      @JsonKey(includeFromJson: false, includeToJson: false)
      String? deArrowThumbnailUrl,
      @JsonKey(includeFromJson: false, includeToJson: false)
      BackendPlayback? backendPlayback,
      // Connection admission also applies to instances without backend selectors.
      @JsonKey(includeFromJson: false, includeToJson: false)
      BackendPlayback? playbackConnection,
      // Copies retain this token; fresh metadata creates a new native source.
      @JsonKey(includeFromJson: false, includeToJson: false)
      Object? playbackSourceId,
      // A verified saved rendition can start before online metadata exists.
      // The source cubit fetches real metadata lazily if local opening fails.
      @JsonKey(includeFromJson: false, includeToJson: false)
      @Default(false)
      bool downloadPlaybackOnly,
      // An explicit saved song remains local in a catalog-owned queue.
      // Only PlaybackSession persists the fingerprint.
      @JsonKey(includeFromJson: false, includeToJson: false)
      String? explicitMusicDownload,
      String? viewCountText}) = _Video;

  const Video._();

  Video withDeferredWatchDetails(Video details) => copyWith(
        title: details.title ?? title,
        authorThumbnails: details.authorThumbnails,
        description: details.description ?? description,
        descriptionHtml: details.descriptionHtml ?? descriptionHtml,
        keywords: details.keywords,
        deArrowed: details.deArrowed,
        deArrowThumbnailUrl: details.deArrowThumbnailUrl,
        recommendedVideos: details.recommendedVideos,
      );

  static const privatePlaceholderTitle = '[Private video]';

  bool get hasRestrictedDownloadVisibility =>
      isListed == false || paid == true || premium == true;

  bool get hasRestrictedWatchVisibility =>
      hasRestrictedDownloadVisibility || title == privatePlaceholderTitle;

  WatchVideoAccount? get watchSourceForStorage =>
      hasRestrictedWatchVisibility ? watchSource?.asBound() : watchSource;

  bool get canRoutePublicly => hasPublicWatchOrigin();

  bool hasPublicWatchOrigin({bool fromPublicListing = false}) =>
      watchSource == null &&
      !hasRestrictedWatchVisibility &&
      (isListed == true || fromPublicListing);

  factory Video.fromJson(Map<String, Object?> json) {
    Video video;
    try {
      video = _decodeVideo(json);
    } on TypeError {
      // Retry only mixed thumbnail lists. Keep all other fields strict.
      Map<String, Object?>? repaired;
      for (final key in const ['videoThumbnails', 'authorThumbnails']) {
        final images = json[key];
        if (images is! List || images.length < 2) continue;
        final valid = _parseMediaRows(images, ImageObject.fromJson)!;
        if (valid.isEmpty) rethrow;
        if (valid.length == images.length) continue;
        repaired ??= Map.of(json);
        repaired[key] = valid.map((image) => image.toJson()).toList();
      }
      if (repaired == null) rethrow;
      video = _decodeVideo(repaired);
    }
    return _restoreMusicArtwork(video);
  }

  static Video _decodeVideo(Map<String, Object?> json) {
    final captions = json['captions'];
    if (captions == null || captions is List && captions.isEmpty) {
      return _$VideoFromJson(json);
    }
    final video = _$VideoFromJson(Map.of(json)..remove('captions'));
    return video.copyWith(
        captions: _parseMediaRows(captions, Caption.fromJson) ?? const []);
  }

  /// Some instances return the description only as HTML.
  String get displayDescription {
    final plain = description;
    if (plain != null && plain.trim().isNotEmpty) return plain;
    return _descriptionFromHtml;
  }

  String get _descriptionFromHtml {
    final markup = descriptionHtml;
    if (markup == null || markup.isEmpty) return '';

    final fragment = html.parseFragment(markup);
    final text = StringBuffer();
    final blockEnd = dom.Text('');
    final pending = fragment.nodes.reversed.toList();
    // A block boundary and an adjacent <br> share a single line break.
    var blockBreak = false;
    var endsWithBreak = true;
    while (pending.isNotEmpty) {
      final node = pending.removeLast();
      if (identical(node, blockEnd)) {
        blockBreak = true;
      } else if (node is dom.Text) {
        final value = node.data;
        if (value.isEmpty || (blockBreak && value.trim().isEmpty)) continue;
        if (blockBreak && !endsWithBreak && !value.startsWith('\n')) {
          text.writeln();
        }
        text.write(value);
        blockBreak = false;
        endsWithBreak = value.endsWith('\n');
      } else if (node is dom.Element) {
        final tag = node.localName;
        if (const {'script', 'style', 'template'}.contains(tag)) continue;
        if (tag == 'br') {
          text.writeln();
          blockBreak = false;
          endsWithBreak = true;
          continue;
        }
        if (tag == 'p' || tag == 'div' || tag == 'li') {
          blockBreak = true;
          pending.add(blockEnd);
        }
        pending.addAll(node.nodes.reversed);
      }
    }
    return text.toString().trim();
  }

  /// Feed cards use the video ID as their widget key. Keep the first readable
  /// occurrence and let incomplete rows fail independently.
  static List<Video> parseFeedRows(List<dynamic> rows,
      {bool deduplicate = true, bool requireReadable = false}) {
    final videos = <Video>[];
    final ids = <String>{};
    for (final row in rows) {
      if (row is! Map<String, dynamic>) continue;
      try {
        final video = Video.fromJson(row);
        if (video.videoId.trim().isNotEmpty &&
            (!deduplicate || ids.add(video.videoId))) {
          videos.add(video);
        }
      } on TypeError {
        continue;
      } on FormatException {
        continue;
      }
    }
    if (requireReadable && rows.isNotEmpty && videos.isEmpty) {
      throw const FormatException('No readable videos in the listing');
    }
    return videos;
  }

  static Video _restoreMusicArtwork(Video video) {
    final music = video.musicMetadata;
    if (music == null) return video;
    final restored =
        music.withoutVideoThumbnailFallbacks(video.videoThumbnails);
    return identical(music, restored)
        ? video
        : video.copyWith(musicMetadata: restored);
  }

  static final _truncation = RegExp(r'(?:…|\.{3})\s*$');

  String? expandedChapterDescription(bool Function(String) mayContainChapters,
      {bool requireMatchingPrefix = true}) {
    final markup = descriptionHtml;
    if (markup == null || markup.isEmpty) return null;
    var prefix = '';
    if (requireMatchingPrefix) {
      final plain = description?.trim() ?? '';
      if (plain.isNotEmpty) {
        final marker = _truncation.firstMatch(plain);
        if (marker == null || marker.start == 0) return null;
        prefix = plain.substring(0, marker.start).trimRight();
      }
    }
    if (!mayContainChapters(markup)) return null;
    final expanded = _descriptionFromHtml;
    return expanded.length > prefix.length && expanded.startsWith(prefix)
        ? expanded
        : null;
  }

  /// Select usable instance chapters, falling back to creator timestamps.
  List<VideoChapter> chaptersFor(Duration duration) {
    if (duration <= Duration.zero) return const [];
    final playableChapters = [
      for (final chapter in chapters)
        if (chapter.start >= Duration.zero && chapter.start < duration) chapter,
    ];
    if (playableChapters.isNotEmpty) return playableChapters;
    final plain = VideoChapter.fromDescription(description, duration);
    final expanded = expandedChapterDescription(
        MediaTimestamp.possibleClock.hasMatch,
        requireMatchingPrefix: plain.isNotEmpty);
    if (expanded == null) return plain;
    final full = VideoChapter.fromDescription(expanded, duration);
    return full.length > plain.length ? full : plain;
  }

  /// Stock Invidious has no Art Track flag. Require the Topic channel and
  /// both ends of the distributor-generated description on a Music video.
  /// Abbreviated search descriptions keep using ordinary upload artwork.
  bool get isStockArtTrack {
    if (genre?.trim().toLowerCase() != 'music' ||
        author?.trim().endsWith(_topicSuffix) != true ||
        liveNow == true ||
        isUpcoming == true) {
      return false;
    }
    final text = description?.trim();
    if (text == null || !text.startsWith('Provided to YouTube by ')) {
      return false;
    }
    final firstBreak = text.indexOf('\n');
    if (firstBreak < 0 ||
        text
            .substring('Provided to YouTube by '.length, firstBreak)
            .trim()
            .isEmpty) {
      return false;
    }
    final footer = text.substring(text.lastIndexOf('\n') + 1).trim();
    return footer == 'Auto-generated by YouTube.' ||
        footer == 'Auto-generated by YouTube';
  }

  /// Known distributor descriptions place a single album line between the
  /// exact recording-title/artist credit and the copyright notice. If that
  /// layout changes, the stock poster remains available without an album label.
  String? get stockArtTrackAlbum => _stockArtTrackLabels?.album;

  static const _topicSuffix = ' - Topic';

  /// Keep unlinked recording credits as supplied by the distributor. The
  /// stock topic channel can identify only the matching credited artist.
  List<MusicArtistCredit> get stockArtTrackCredits {
    final artists = _stockArtTrackLabels?.artists;
    if (artists == null || artists.length > 64) return const [];
    final invalidName = RegExp(r'[\x00-\x1f\x7f]');
    if (artists.any((name) =>
        name.isEmpty || name.length > 1024 || invalidName.hasMatch(name))) {
      return const [];
    }
    final topic = author!.trim();
    final topicName = topic.substring(0, topic.length - _topicSuffix.length);
    final channel =
        MusicArtistCredit.forAuthor(author, authorId, authorUrl)?.id;
    final matchingNames = artists.where((name) => name == topicName).length;
    return [
      for (final name in artists)
        MusicArtistCredit(
            name: name,
            id: matchingNames == 1 && name == topicName ? channel : null),
    ];
  }

  ({String album, List<String> artists})? get _stockArtTrackLabels {
    if (!isStockArtTrack) return null;
    final blocks =
        description!.trim().replaceAll('\r', '').split(RegExp(r'\n[ \t]*\n'));
    if (blocks.length < 5) return null;
    final credits = blocks[1].trim().split(' · ');
    final album = blocks[2].trim();
    if (credits.length < 2 ||
        credits.first != title?.trim() ||
        credits[1].trim().isEmpty ||
        album.isEmpty ||
        album.length > 256 ||
        album.contains('\n') ||
        !RegExp(r'^[℗©]').hasMatch(blocks[3].trim())) {
      return null;
    }
    return (
      album: album,
      artists: credits.skip(1).map((name) => name.trim()).toList()
    );
  }

  /// Fill missing catalog labels from this recording's instance metadata.
  MusicMetadata resolveMusicMetadata(MusicMetadata music) {
    final songTitle = music.title == videoId && title?.trim().isNotEmpty == true
        ? title!
        : music.title;
    final songArtist =
        music.artist.trim().isEmpty && author?.trim().isNotEmpty == true
            ? author!
            : music.artist;
    final artTrack = music.isArtTrack || isStockArtTrack;
    final album = music.album ?? stockArtTrackAlbum;
    var artistCredits = music.artistCredits;
    if (artistCredits.isEmpty) {
      final responseMusic = musicMetadata;
      if (responseMusic != null && responseMusic.artist == songArtist) {
        artistCredits = responseMusic.artistCredits;
      } else if (responseMusic == null &&
          !downloadPlaybackOnly &&
          author == songArtist) {
        final credit = MusicArtistCredit.forAuthor(author, authorId, authorUrl);
        if (credit != null) artistCredits = [credit];
      }
    }
    if (!downloadPlaybackOnly && musicMetadata?.artist != author) {
      artistCredits = artistCredits
          .withTopicUploader(author, authorId, authorUrl, fallback: songArtist);
    }
    return songTitle == music.title &&
            songArtist == music.artist &&
            identical(artistCredits, music.artistCredits) &&
            artTrack == music.isArtTrack &&
            album == music.album
        ? music
        : MusicMetadata(
            title: songTitle,
            artist: songArtist,
            artistCredits: artistCredits,
            album: album,
            albumPlaylistId: music.albumPlaylistId,
            thumbnails: music.thumbnails,
            isArtTrack: artTrack,
            versionOrigin: music.versionOrigin,
          );
  }

  bool get hasOnlinePlaybackDetails =>
      !downloadPlaybackOnly &&
      (playbackSourceId != null &&
              (playbackConnection != null || backendPlayback != null) ||
          formatStreams != null ||
          adaptiveFormats != null);

  bool get hasEmptyPlaybackFormats =>
      isUpcoming != true &&
      liveNow != true &&
      formatStreams?.isEmpty == true &&
      adaptiveFormats?.isEmpty == true &&
      (hlsUrl?.trim().isEmpty ?? true);

  /// Invidious can return listing data after a failed player request. The
  /// advertised DASH manifest may still work independently.
  bool get hasIncompletePlaybackMetadata =>
      lengthSeconds == 0 &&
      canRoutePublicly &&
      hasEmptyPlaybackFormats &&
      dashUrl?.trim().isNotEmpty == true;

  /// A playback refresh can return an empty list or only end markers.
  /// Keep the existing index until a source offers a usable replacement.
  List<VideoChapter> chaptersAfterRefresh(Video source) {
    final end = source.lengthSeconds ?? lengthSeconds;
    final fresh = source.chapters;
    if (fresh.isEmpty) return chapters;
    if (end == null || end <= 0) return fresh;
    final limit = Duration(seconds: end);
    return fresh.any((chapter) => chapter.start < limit) ? fresh : chapters;
  }

  /// The player already has the Watch presentation for this recording.
  /// Install the fresh source while retaining its loaded presentation.
  Video withPlaybackSourceFrom(Video source) {
    if (source.videoId != videoId) return source;
    final origin = watchSource ?? source.watchSource;
    return copyWith(
      title: title?.isNotEmpty == true ? title : source.title ?? title,
      formatStreams: source.formatStreams,
      adaptiveFormats: source.adaptiveFormats,
      dashUrl: source.dashUrl,
      hlsUrl: source.hlsUrl,
      captions: source.captions,
      storyboards: source.storyboards,
      chapters: chaptersAfterRefresh(source),
      lengthSeconds: source.lengthSeconds ?? lengthSeconds,
      isShort: isShort || source.isShort,
      liveNow: source.liveNow ?? liveNow,
      isUpcoming: source.isUpcoming ?? isUpcoming,
      premiereTimestamp: source.premiereTimestamp ?? premiereTimestamp,
      paid: paid == true ? true : source.paid,
      premium: premium == true ? true : source.premium,
      isListed: isListed == false ? false : source.isListed ?? isListed,
      backendPlayback: source.backendPlayback,
      playbackConnection: source.playbackConnection,
      playbackSourceId: source.playbackSourceId,
      downloadPlaybackOnly: source.downloadPlaybackOnly,
      watchSource:
          hasRestrictedWatchVisibility || source.hasRestrictedWatchVisibility
              ? origin?.asBound()
              : origin,
    );
  }

  Video withFreshPlaybackMedia() {
    final connection = playbackConnection?.withFreshMedia();
    final backend = identical(backendPlayback, playbackConnection)
        ? connection
        : backendPlayback?.withFreshMedia();
    return identical(connection, playbackConnection) &&
            identical(backend, backendPlayback)
        ? this
        : copyWith(playbackConnection: connection, backendPlayback: backend);
  }

  /// Retain the queue occurrence, known Watch provenance, and any song catalog
  /// identity when fetching playback streams for the same upload.
  Video preservingMusicMetadataFrom(Video source) {
    final music = source.musicMetadata;
    if (source.videoId != videoId) return this;
    final origin = source.watchSource ?? watchSource;
    final account =
        hasRestrictedWatchVisibility || source.hasRestrictedWatchVisibility
            ? origin?.asBound()
            : origin;
    final listed = source.isListed == false ||
            source.title == privatePlaceholderTitle ||
            title == privatePlaceholderTitle
        ? false
        : isListed ?? source.isListed;
    final short = isShort || source.isShort;
    final keepPaid = source.paid == true ? true : paid;
    final keepPremium = source.premium == true ? true : premium;
    if (music == null) {
      return queueEntryId == source.queueEntryId &&
              account == watchSource &&
              listed == isListed &&
              short == isShort &&
              keepPaid == paid &&
              keepPremium == premium
          ? this
          : copyWith(
              queueEntryId: source.queueEntryId,
              watchSource: account,
              isListed: listed,
              isShort: short,
              paid: keepPaid,
              premium: keepPremium);
    }
    final labels = resolveMusicMetadata(music);
    var frames = videoThumbnails;
    if (source.videoThumbnails.isNotEmpty) {
      final instanceUrl = (playbackConnection ?? backendPlayback)?.server.url;
      final fresh =
          stockSongThumbnails(videoId, frames, instanceUrl: instanceUrl);
      final queued = stockSongThumbnails(videoId, source.videoThumbnails,
          instanceUrl: (source.playbackConnection ?? source.backendPlayback)
                  ?.server
                  .url ??
              instanceUrl);
      if (fresh.isEmpty) {
        if (queued.isNotEmpty) {
          frames = queued;
        } else if (frames.isEmpty) {
          frames = source.videoThumbnails;
        }
      } else if (queued.isNotEmpty) {
        final seen = fresh.map((image) => image.url).toSet();
        final fallback = queued.where((image) => !seen.contains(image.url));
        if (fallback.isNotEmpty) frames = [...fresh, ...fallback];
      }
    }
    return copyWith(
      queueEntryId: source.queueEntryId,
      watchSource: account,
      isListed: listed,
      isShort: short,
      paid: keepPaid,
      premium: keepPremium,
      musicMetadata: labels,
      title: labels.title,
      author: labels.artist,
      videoThumbnails: frames.isEmpty ? music.thumbnails : frames,
    );
  }

  @override
  Uri getInvidiousLink(Server server, int? timestamp) {
    return invidiousShareLink(server, pathSegments: [
      'watch'
    ], queryParameters: {
      'v': videoId,
      if (timestamp != null) 't': timestamp.toString(),
    });
  }

  @override
  Uri getYoutubeLink(int? timestamp) => Uri.https('www.youtube.com', '/watch', {
        'v': videoId,
        if (timestamp != null) 't': timestamp.toString(),
      });

  List<String> get thumbnails {
    return deArrowThumbnailUrl != null
        ? [deArrowThumbnailUrl!]
        : ImageObject.getThumbnailUrlsByPreferredOrder(videoThumbnails);
  }
}
