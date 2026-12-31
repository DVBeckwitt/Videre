import '../../player/models/playback_recovery.dart';
import '../../videos/models/video.dart';
import '../models/local_music_track.dart';
import 'music_recording_matcher.dart';
import 'music_video_match.dart';

const _durationTolerance = Duration(seconds: 3);
const _unknownLabels = {
  '',
  '<unknown>',
  'unknown',
  'unknown artist',
  'unknown title',
  'untitled',
  'various artists',
};
const _alternateReleases = {
  LocalMusicReleaseKind.demo,
  LocalMusicReleaseKind.live,
  LocalMusicReleaseKind.djMix,
  LocalMusicReleaseKind.remix,
};

/// Matches only a unique recording in the caller's visible, unmanaged files.
/// The playback path must still verify the active grant and open the file.
LocalMusicTrack? matchLocalMusic(
    Video video, Iterable<LocalMusicTrack> tracks) {
  if (!isKnownPublicRecording(video) ||
      !automaticMusicCandidate(video) ||
      video.musicMetadata?.versionOrigin?.manual == true) {
    return null;
  }
  final song = MusicVideoRecording.fromSong(video);
  if (song == null) return null;
  final title = musicRecordingLabel(song.audioTitle);
  final artist = musicRecordingLabel(song.artist);
  if (_unknownLabels.contains(title) || _unknownLabels.contains(artist)) {
    return null;
  }
  final album = musicRecordingLabel(video.musicMetadata?.album ?? '');
  final durationMs = video.lengthSeconds! * Duration.millisecondsPerSecond;

  LocalMusicTrack? match;
  for (final track in tracks) {
    if (track.durationMs <= 0 ||
        (durationMs - track.durationMs).abs() >
            _durationTolerance.inMilliseconds ||
        track.isCueTrack ||
        track.isRecording ||
        track.sizeBytes == 0 ||
        track.uri.isEmpty ||
        _alternateReleases.contains(track.releaseKind)) {
      continue;
    }
    final credit = track.artists.join(', ');
    if (musicRecordingLabel(credit) != artist) continue;
    final local =
        MusicVideoRecording.fromArtistTitle(title: track.title, artist: credit);
    if (local == null || musicRecordingLabel(local.audioTitle) != title) {
      continue;
    }
    final release = musicRecordingLabel(track.album ?? '');
    if (album != release &&
        (album.isNotEmpty && release.isNotEmpty ||
            hasMusicRecordingEdition(album) ||
            hasMusicRecordingEdition(release))) {
      continue;
    }
    if (match != null) return null;
    match = track;
  }
  return match;
}
