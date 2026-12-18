import '../../utils/interfaces/db.dart';
import '../../videos/models/video.dart';
import '../models/music_track.dart';
import '../models/music_version_origin.dart';
import 'music_catalog_service.dart';
import 'music_recommendation_playability.dart';
import 'music_recording_matcher.dart';
import 'music_video_match.dart';
import 'playlist_export.dart';

enum PlaylistMatchStatus { matched, review, unavailable, skipped }

typedef PlaylistImportMatch = ({
  PlaylistMatchStatus status,
  Video? selected,
  List<MusicTrack> alternates,
});

class PlaylistImportMatcher {
  final MusicCatalogService catalog;
  final MusicRecommendationPlayability _playability;
  final bool Function() isCurrent;

  PlaylistImportMatcher({
    required this.catalog,
    required IDbClient database,
    required String profileId,
    required this.isCurrent,
  }) : _playability =
            MusicRecommendationPlayability.forProfile(database, profileId);

  Future<PlaylistImportMatch> match(PlaylistExportTrack row,
      {bool retry = false}) async {
    final alternatives = <String, MusicTrack>{};
    PlaylistImportMatch result(PlaylistMatchStatus status, [Video? selected]) =>
        (
          status: status,
          selected: selected,
          alternates: alternatives.values.toList()
        );

    final title = row.title;
    final artist = row.artist;
    if (title == null || artist == null || !isCurrent()) {
      return result(PlaylistMatchStatus.unavailable);
    }
    final query = '$title $artist';
    final attempted = <String>{};
    MusicTrack? release;
    var conflict = false;
    for (final search in [
      query,
      if (row.album case final album?) '$query $album',
      '$query Topic',
    ]) {
      if (!isCurrent() || attempted.length >= 4) break;
      final List<MusicTrack> tracks;
      try {
        tracks = await catalog.searchChartRecordingCandidates(search, isCurrent,
            isPlausible: (track) =>
                plausibleMusicRecordingAlternate(track, title));
      } on MusicChartRecordingAmbiguous {
        conflict = true;
        continue;
      }
      if (!isCurrent()) return result(PlaylistMatchStatus.unavailable);
      final visible = tracks.where((track) =>
          plausibleMusicRecordingAlternate(track, title) &&
          musicVideoAllowed(track.toVideo()));
      for (final track in visible) {
        if (alternatives.length >= 8) break;
        alternatives[track.videoId] = track;
      }
      final matches = visible
          .where((track) => matchesMusicRecording(track,
              title: title,
              artist: artist,
              album: row.album,
              durationSeconds: row.durationSeconds,
              requireAlbumEditionProof: true))
          .toList();
      final album = row.album;
      final sameAlbum = album == null
          ? const <MusicTrack>[]
          : matches
              .where((track) =>
                  musicRecordingLabel(track.albumTitle ?? '') ==
                  musicRecordingLabel(album))
              .toList();
      final preferred = sameAlbum.isEmpty ? matches : sameAlbum;
      if (preferred.isEmpty) continue;

      final previous = release;
      final anchor = previous ??
          preferred.firstWhere((track) => track.albumPlaylistId != null,
              orElse: () => preferred.first);
      if (conflict ||
          preferred.any((track) => !sameMusicRecordingRelease(anchor, track))) {
        conflict = true;
        continue;
      }
      release = anchor;
      final copies = [
        for (final track in preferred)
          if (attempted.length < 4 && attempted.add(track.videoId)) track,
      ];
      final playable = await _playability.pickPreferred(copies,
          toVideo: (track) => track.toVideo(),
          isCurrent: isCurrent,
          retryFailedProbes: retry);
      if (!isCurrent()) return result(PlaylistMatchStatus.unavailable);
      if (playable != null) {
        return result(PlaylistMatchStatus.matched, playable.toVideo());
      }
    }
    return result(
        conflict || alternatives.keys.any((id) => !attempted.contains(id))
            ? PlaylistMatchStatus.review
            : PlaylistMatchStatus.unavailable);
  }

  Future<Video?> choose(MusicTrack candidate) async {
    final selected = await _playability.pickPreferred([candidate.toVideo()],
        toVideo: (video) => video,
        isCurrent: isCurrent,
        retryFailedProbes: true);
    if (selected == null) return null;
    return selected.copyWith(
        musicMetadata: selected.musicMetadata!
            .withVersionOrigin(const MusicVersionOrigin.manual()));
  }
}
