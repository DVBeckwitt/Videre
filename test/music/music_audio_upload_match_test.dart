import 'package:clipious/music/models/music_artist.dart';
import 'package:clipious/music/services/music_video_match.dart';
import 'package:clipious/videos/models/music_metadata.dart';
import 'package:clipious/videos/models/video.dart';
import 'package:flutter_test/flutter_test.dart';

const _artistId = 'UC0123456789012345678901';
const _otherId = 'UC1123456789012345678901';
const _song = Video(
    videoId: 'original001',
    musicMetadata: MusicMetadata(
        title: 'Lights (Live)',
        artist: 'The Band',
        artistCredits: [MusicArtistCredit(name: 'The Band', id: _artistId)]),
    lengthSeconds: 187);
const _upload = Video(
    videoId: 'alternate01',
    title: 'The Band — Lights (Live) (Official Audio)',
    genre: 'Music',
    author: 'The Band - Topic',
    authorId: _artistId,
    lengthSeconds: 189);

void main() {
  final recording = MusicVideoRecording.fromSong(_song)!;
  AudioUploadMatch detail(Video video) =>
      recording.matchAudio(video, fullMetadata: true);

  test('admits same-version artist and Topic channels with linked identity',
      () {
    expect(detail(_upload), AudioUploadMatch.preferred);
    expect(
        detail(_upload.copyWith(title: 'Lights (Live) [Official Visualizer]')),
        AudioUploadMatch.preferred);
    expect(detail(_upload.copyWith(author: 'TheBandVEVO')),
        AudioUploadMatch.preferred);
    expect(
        detail(
            _upload.copyWith(authorId: null, authorUrl: '/channel/$_artistId')),
        AudioUploadMatch.preferred);
  });

  test('offers plausible but uncertain uploads only as manual choices', () {
    for (final candidate in [
      _upload.copyWith(authorId: _otherId),
      _upload.copyWith(author: 'A fan', authorId: _otherId),
      _upload.copyWith(lengthSeconds: 191),
      _upload.copyWith(genre: null),
    ]) {
      expect(detail(candidate), AudioUploadMatch.possible);
    }
    expect(detail(_upload.copyWith(author: 'A fan', title: 'Lights (Live)')),
        AudioUploadMatch.rejected);
  });

  test('checks both detail labels and duration despite a promising search row',
      () {
    final sparse = _upload.copyWith(genre: null, lengthSeconds: null);
    expect(recording.matchAudio(sparse, fullMetadata: false),
        AudioUploadMatch.preferred);
    expect(detail(sparse), AudioUploadMatch.rejected);
    expect(
        detail(_upload.copyWith(
            musicMetadata:
                const MusicMetadata(title: 'Lights', artist: 'The Band'))),
        AudioUploadMatch.rejected);
  });

  test('excludes alternate performances, edits, unavailable and hidden uploads',
      () {
    for (final candidate in [
      _upload.copyWith(title: 'Lights'),
      _upload.copyWith(title: 'Lights (Live) (Piano Version)'),
      _upload.copyWith(title: 'Lights (Live) [HD Remastered]'),
      _upload.copyWith(title: 'Lights (Live) (Nightcore Remix)'),
      _upload.copyWith(title: 'Lights (Live) (Cover)'),
      _upload.copyWith(videoId: _song.videoId),
      _upload.copyWith(lengthSeconds: 205),
      _upload.copyWith(liveNow: true),
      _upload.copyWith(isUpcoming: true),
      _upload.copyWith(filtered: true),
      _upload.copyWith(filterHide: true),
      _upload.copyWith(paid: true),
    ]) {
      expect(detail(candidate), AudioUploadMatch.rejected);
    }
  });

  test('a source uploader unrelated to the credited artist cannot verify it',
      () {
    final curated = _song.copyWith(author: 'Curator', authorId: _otherId);
    expect(
        MusicVideoRecording.fromSong(curated)!.matchAudio(
            _upload.copyWith(authorId: _otherId),
            fullMetadata: true),
        AudioUploadMatch.possible);
  });
}
