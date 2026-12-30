import 'dart:collection';

import 'package:clipious/videos/models/video.dart';
import 'package:freezed_annotation/freezed_annotation.dart';

import '../../settings/models/db/server.dart';
import '../../utils/interfaces/db.dart';
import '../../utils/invidious_image.dart';
import '../../utils/models/image_object.dart';

part 'playlist.freezed.dart';

part 'playlist.g.dart';

const youtubePlaylist = "youtubePlayList";
const invidiousPlaylist = "invidiousPlaylist";
const localPlaylistsSetting = 'local-playlists';
const localWatchLaterId = 'local:watch-later';

bool hasPlaylistArtwork(Video video, Server? server,
    {IDbClient? watchDatabase}) {
  if (video.filtered || video.filterHide) return false;
  if (watchDatabase != null && video.watchSource != null) {
    server = video.watchSource!.resolve(watchDatabase);
    if (server == null) return false;
  }
  bool usable(ImageObject image) =>
      image.url.trim().isNotEmpty &&
      (server == null || invidiousImageUrl(image.url, server) != null);
  final music = video.musicMetadata?.thumbnails;
  return video.videoThumbnails.any(usable) ||
      music?.any(usable) == true ||
      ((music == null || music.isEmpty) &&
          isDeArrowThumbnailUrl(video.deArrowThumbnailUrl ?? ''));
}

/// Device playlists remain readable when the account cannot list its playlists.
class AccountPlaylistPage extends UnmodifiableListView<Playlist> {
  final Object? source;
  final bool unavailable;
  final bool Function() isCurrent;

  AccountPlaylistPage(
    super.rows, {
    required this.source,
    required this.isCurrent,
    this.unavailable = false,
  });
}

/// The server declined access to the owned playlists. Device rows still load.
class AccountPlaylistAccessDenied implements Exception {
  final List<Playlist> localPlaylists;

  const AccountPlaylistAccessDenied(this.localPlaylists);
}

extension LocalPlaylist on Playlist {
  bool get isLocal => playlistId.startsWith('local:');
  bool get allowsPublicMemberBranding =>
      !isLocal &&
      !playlistId.startsWith('IVP') &&
      isListed != false &&
      type != invidiousPlaylist;
  bool get isEditLocked =>
      isLocal && playlistId != localWatchLaterId && localEditLocked;
}

@freezed
sealed class Playlist with _$Playlist {
  const factory Playlist(
      {@Default(youtubePlaylist) String type,
      required String title,
      required String playlistId,
      required String author,
      String? authordId,
      String? authorUrl,
      @Default([]) List<ImageObject> authorThumbnails,
      String? description,
      required int videoCount,
      int? viewCount,
      bool? isListed,
      int? updated,
      @Default([]) List<Video> videos,
      @Default(false) bool localEditLocked,
      @JsonKey(includeToJson: false, includeFromJson: false)
      @Default(0)
      int removedByFilter}) = _Playlist;

  factory Playlist.fromJson(Map<String, Object?> json) =>
      _$PlaylistFromJson(json);

  /// Instance listings contain samples, sometimes with unavailable entries.
  /// Keep the advertised size and the order of every readable occurrence.
  static Playlist? tryParseListing(Object? row) {
    if (row is! Map<String, dynamic>) return null;
    final id = row['playlistId'];
    if (id is! String || id.trim().isEmpty || id.startsWith('local:')) {
      return null;
    }
    try {
      final preview = row['videos'];
      final summary = Playlist.fromJson({...row, 'videos': null});
      return preview is List
          ? summary.copyWith(
              videos: Video.parseFeedRows(preview, deduplicate: false))
          : summary;
    } on TypeError {
      return null;
    } on FormatException {
      return null;
    }
  }

  /// Detail pages must contain an actual member list. Count skipped rows so
  /// paging uses the server's total without manufacturing playable entries.
  static Playlist parseDetailPage(Object? data, String expectedId) {
    if (data is! Map<String, dynamic> || data['videos'] is! List) {
      throw const FormatException('Expected playlist entries');
    }
    final rows = data['videos'] as List;
    final page = tryParseListing(data);
    if (page == null || page.playlistId != expectedId) {
      throw const FormatException('Invalid playlist details');
    }
    if (rows.isNotEmpty && page.videos.isEmpty) {
      throw const FormatException('No readable playlist entries');
    }
    return page.copyWith(removedByFilter: rows.length - page.videos.length);
  }
}
