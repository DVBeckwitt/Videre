import '../../utils/interfaces/db.dart';
import '../../videos/models/video.dart';
import '../../videos/models/watch_video_selection.dart';
import 'music_library_entry.dart';

/// The two catalog identities of a match admitted by the Music decoder.
class MusicRecordingReplacement {
  final Video original;
  final Video upload;

  const MusicRecordingReplacement(this.original, this.upload);

  static final _videoId = RegExp(r'^[A-Za-z0-9_-]{11}$');

  static WatchVideoAccount? _owner(Video video) {
    final server = (video.playbackConnection ?? video.backendPlayback)?.server;
    return video.watchSource ??
        (server != null && !video.canRoutePublicly
            ? WatchVideoAccount.fromServer(server)
            : null);
  }

  bool get usable =>
      original.musicMetadata?.title.trim().isNotEmpty == true &&
      _videoId.hasMatch(original.videoId) &&
      _videoId.hasMatch(upload.videoId) &&
      original.videoId != upload.videoId &&
      (upload.canRoutePublicly || _owner(upload) != null) &&
      (!original.hasRestrictedDownloadVisibility || _owner(original) != null) &&
      (_owner(original) == null ||
          _owner(upload) == null ||
          _owner(original) == _owner(upload));

  bool admittedBy(IDbClient database) =>
      usable &&
      [_owner(original), _owner(upload)]
          .nonNulls
          .every((account) => account.resolve(database) != null);

  bool matches(Video row) {
    if (row.videoId != original.videoId) return false;
    if (row.watchSource != null) return row.watchSource == _owner(original);
    // Legacy public catalog rows omitted isListed. A private/account row must
    // still carry the same owner before it can replace anything.
    return original.watchSource == null &&
        !original.hasRestrictedDownloadVisibility &&
        !row.hasRestrictedDownloadVisibility &&
        (!row.canRoutePublicly || _owner(original) == null);
  }

  /// Keep the saved song's credits, title and album. Only the new recording's
  /// duration, stock artwork and access scope apply to its playback.
  MusicLibraryEntry entryFor(Video row) {
    final music = row.musicMetadata?.title.trim().isNotEmpty == true
        ? row.musicMetadata!
        : original.musicMetadata!;
    final source = _owner(upload) ?? _owner(original);
    final video = Video(
      videoId: upload.videoId,
      title: music.title,
      author: music.artist,
      musicMetadata: music,
      lengthSeconds: upload.lengthSeconds ?? row.lengthSeconds,
      videoThumbnails: upload.videoThumbnails,
      isListed: source == null && upload.canRoutePublicly,
      watchSource: source,
    );
    // Apply the same field/URL filtering as a normal saved catalog entry.
    return MusicLibraryEntry.tryParse(MusicLibraryEntry.song(video).toJson())!;
  }
}
