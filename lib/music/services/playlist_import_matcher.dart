import '../../content_filter/community_models.dart' show normalizeChannelId;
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

bool _conflictingPerformerIds(List<MusicTrack> tracks) {
  if (tracks.length < 2) return false;
  final performers = <int, String>{};
  for (final track in tracks) {
    for (final (position, credit) in track.artistCredits.indexed) {
      if (credit.inferredFromUploader) continue;
      final id = normalizeChannelId(credit.id);
      if (id == null) continue;
      final previous = performers[position];
      if (previous != null && previous != id) return true;
      performers[position] = id;
    }
  }
  return false;
}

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
    final matches = <String, MusicTrack>{};
    final sameAlbum = <String, MusicTrack>{};
    PlaylistImportMatch result(PlaylistMatchStatus status, [Video? selected]) =>
        (
          status: status,
          selected: selected,
          alternates: [
            for (final id in {
              ...sameAlbum.keys,
              ...matches.keys,
              ...alternatives.keys
            }.take(8))
              sameAlbum[id] ?? matches[id] ?? alternatives[id]!
          ]
        );

    final title = row.title;
    final artist = row.artist;
    if (title == null || artist == null || !isCurrent()) {
      return result(PlaylistMatchStatus.unavailable);
    }
    final query = '$title $artist';
    final listings = MusicChartSearchPage(query);
    final topicQuery = '$query Topic';
    final album = row.album;
    final albumLabel = album == null ? null : musicRecordingLabel(album);
    final attempted = <String>{};
    final conflictingCredits = <String>{};
    bool individual(MusicTrack track) =>
        !_playability.isCollectionUpload(track.toVideo());
    var openedCollection = false;
    var crowded = false;
    for (final search in {
      query,
      if (album != null) '$query $album',
      topicQuery,
    }) {
      if (!isCurrent() || attempted.length >= 4) break;
      final List<MusicTrack> tracks;
      try {
        tracks = await catalog.searchChartRecordingCandidates(search, isCurrent,
            listings: listings,
            isPlausible: (track) =>
                plausibleMusicRecordingAlternate(track, title));
      } on MusicChartRecordingAmbiguous {
        crowded = true;
        continue;
      }
      if (!isCurrent()) return result(PlaylistMatchStatus.unavailable);
      for (final track in tracks) {
        final id = track.videoId;
        final visible = plausibleMusicRecordingAlternate(track, title) &&
            musicVideoAllowed(track.toVideo());
        if (visible) {
          alternatives[id] = track;
        } else {
          alternatives.remove(id);
        }
        // A later search can return revised details for the same upload.
        // Its current credits and release must still support an automatic match.
        final matchesRow = visible &&
            matchesMusicRecording(track,
                title: title,
                artist: artist,
                album: album,
                durationSeconds: row.durationSeconds,
                requireAlbumEditionProof: true);
        final previous = matches[id];
        if (matchesRow &&
            previous != null &&
            !identical(previous, track) &&
            _conflictingPerformerIds([previous, track])) {
          conflictingCredits.add(id);
        }
        if (!matchesRow || conflictingCredits.contains(id)) {
          matches.remove(id);
          sameAlbum.remove(id);
          continue;
        }
        matches[id] = track;
        if (albumLabel != null &&
            musicRecordingLabel(track.albumTitle ?? '') == albumLabel) {
          sameAlbum[id] = track;
        } else {
          sameAlbum.remove(id);
        }
      }
      // A crowded search supplies no release evidence. A verified exact album
      // can resolve it. Weaker matches need every search to finish unambiguously.
      final exactAlbum = sameAlbum.values.where(individual).toList();
      if (exactAlbum.isEmpty &&
          (crowded || album != null && search != topicQuery)) {
        continue;
      }
      final preferred = exactAlbum.isEmpty
          ? matches.values.where(individual).toList()
          : exactAlbum;
      if (preferred.isEmpty) continue;

      // Two cuts can each be within three seconds of the export while
      // disagreeing with each other. Check the whole bounded release group.
      if (_conflictingPerformerIds(preferred) ||
          preferred.any((track) => preferred
              .any((other) => !sameMusicRecordingRelease(track, other)))) {
        continue;
      }
      final copies = [
        for (final track in preferred)
          if (attempted.length < 4 && attempted.add(track.videoId)) track,
      ];
      var retryOpening = retry;
      while (copies.isNotEmpty) {
        final playable = await _playability.pickPreferred(copies,
            toVideo: (track) => track.toVideo(),
            isCurrent: isCurrent,
            retryFailedProbes: retryOpening);
        retryOpening = false;
        if (!isCurrent()) return result(PlaylistMatchStatus.unavailable);
        if (playable == null) break;
        if (individual(playable)) {
          return result(PlaylistMatchStatus.matched, playable.toVideo());
        }
        // Opening details can identify a set that its catalog row did not.
        // Give the remaining verified copies their turn within the same budget.
        openedCollection = true;
        copies.remove(playable);
      }
    }
    return result(openedCollection ||
            alternatives.keys.any(
                (id) => !attempted.contains(id) || !matches.containsKey(id))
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
