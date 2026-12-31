import 'package:clipious/music/models/local_music_track.dart';
import 'package:clipious/music/models/music_version_origin.dart';
import 'package:clipious/music/services/music_local_match.dart';
import 'package:clipious/videos/models/music_metadata.dart';
import 'package:clipious/videos/models/video.dart';
import 'package:flutter_test/flutter_test.dart';

const _song = Video(
  videoId: 'abc12345678',
  isListed: true,
  lengthSeconds: 180,
  musicMetadata:
      MusicMetadata(title: 'Night’s End', artist: 'Séa', album: 'Sky'),
);

LocalMusicTrack _file({
  String uri = 'content://media/external/audio/media/21',
  String title = "Night's End",
  String? artist = 'Séa',
  List<String>? artists,
  String? album = 'Sky',
  int durationMs = 180000,
  int? sizeBytes,
  bool recording = false,
  int? cueStartUs,
  LocalMusicReleaseKind? kind,
}) =>
    LocalMusicTrack(
      uri: uri,
      title: title,
      artist: artist,
      artists: artists,
      album: album,
      durationMs: durationMs,
      sizeBytes: sizeBytes,
      isRecording: recording,
      cueStartUs: cueStartUs,
      releaseKind: kind,
    );

void main() {
  test('uses catalog credits and preserves the selected file identity', () {
    final song = _song.copyWith(
      title: 'Unrelated video label',
      author: 'Distributor',
      musicMetadata: const MusicMetadata(
        title: 'Séa - Night’s   End (Official Audio)',
        artist: 'Séa - Topic',
      ),
    );
    final match = _file(
        artist: ' SE\u0301A ', title: " NIGHT'S END ", durationMs: 182901);
    expect(matchLocalMusic(song, [_file(artist: 'Other'), match]), same(match));
  });

  test('requires all the credited performers, in order', () {
    final song = _song.copyWith(
        musicMetadata:
            const MusicMetadata(title: 'Night’s End', artist: 'Séa, Sun'));
    final match = _file(artists: ['Séa', 'Sun']);
    expect(
        matchLocalMusic(song, [
          _file(),
          match,
          _file(artists: ['Sun', 'Séa'])
        ]),
        same(match));
  });

  test('never selects by list order when two files qualify', () {
    final first = _file();
    final second = _file(
        uri: 'content://media/external/audio/media/22', durationMs: 179782);
    expect(matchLocalMusic(_song, [first, second]), isNull);
    expect(matchLocalMusic(_song, [second, first]), isNull);
  });

  test('distinguishes audio remasters from remastered video branding', () {
    final song = _song.copyWith(
        musicMetadata: const MusicMetadata(
            title: 'Night’s End (HD Remaster)', artist: 'Séa'));
    final original = _file();
    final remaster = _file(title: 'Night’s End (HD Remaster)');
    expect(matchLocalMusic(song, [original]), isNull);
    expect(matchLocalMusic(_song, [remaster]), isNull);
    expect(matchLocalMusic(song, [original, remaster]), same(remaster));
    final video = _song.copyWith(
        musicMetadata: const MusicMetadata(
            title: 'Night’s End (Official Music Video) [4K Remastered]',
            artist: 'Séa'));
    expect(matchLocalMusic(video, [original]), same(original));
  });

  test('a missing album cannot hide a conflicting performance or remaster', () {
    final song = _song.copyWith(
        musicMetadata:
            const MusicMetadata(title: 'Night’s End', artist: 'Séa'));
    expect(matchLocalMusic(song, [_file(album: 'Live at the River')]), isNull);
    final remaster = _song.copyWith(
        musicMetadata: const MusicMetadata(
            title: 'Night’s End', artist: 'Séa', album: 'Sky (2021 Remaster)'));
    expect(matchLocalMusic(remaster, [_file(album: null)]), isNull);
    final file = _file(album: 'Sky (2021 Remaster)');
    expect(matchLocalMusic(remaster, [file]), same(file));
  });

  test(
      'rejects partial matches, other editions, unusable files and uncertain tags',
      () {
    for (final candidate in [
      _file(title: 'Night'),
      _file(title: 'Night’s End (Live)'),
      _file(title: 'Night’s End - Remix'),
      _file(album: 'Live at the River'),
      _file(kind: LocalMusicReleaseKind.demo),
      _file(artist: null),
      _file(artist: 'Sun', title: 'Séa - Night’s End (Official Audio)'),
      _file(durationMs: 0),
      _file(durationMs: 176999),
      _file(durationMs: 183001),
      _file(sizeBytes: 0),
      _file(uri: ''),
      _file(recording: true),
      _file(cueStartUs: 0),
    ]) {
      expect(matchLocalMusic(_song, [candidate]), isNull,
          reason: candidate.toString());
    }
  });

  test('requires an eligible public Music request with a known duration', () {
    for (final song in [
      _song.copyWith(musicMetadata: null),
      _song.copyWith(videoId: 'device:file'),
      _song.copyWith(isListed: null),
      _song.copyWith(isListed: false),
      _song.copyWith(liveNow: true),
      _song.copyWith(isUpcoming: true),
      _song.copyWith(filtered: true),
      _song.copyWith(filterHide: true),
      _song.copyWith(paid: true),
      _song.copyWith(premium: true),
      _song.copyWith(downloadPlaybackOnly: true),
      _song.copyWith(explicitMusicDownload: 'download'),
      _song.copyWith(lengthSeconds: null),
      _song.copyWith(lengthSeconds: 0),
      _song.copyWith(
          musicMetadata: _song.musicMetadata!
              .withVersionOrigin(const MusicVersionOrigin.manual())),
    ]) {
      expect(matchLocalMusic(song, [_file()]), isNull, reason: song.toString());
    }
  });

  test('placeholder credits cannot establish identity even when both match',
      () {
    final song = _song.copyWith(
        musicMetadata: const MusicMetadata(
            title: 'Night’s End', artist: 'Unknown Artist'));
    expect(matchLocalMusic(song, [_file(artist: 'Unknown Artist')]), isNull);
  });
}
