import 'package:clipious/music/services/music_genre_search.dart';
import 'package:clipious/videos/models/music_metadata.dart';
import 'package:clipious/videos/models/video.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  const recording = Video(videoId: 'testTrack01', title: 'First Light');

  test('artist names alone cannot qualify a recording for a genre', () {
    for (final video in [
      recording.copyWith(author: 'House - Topic'),
      recording.copyWith(
          author: 'Label', title: 'House — First Light (Official Video)'),
      recording.copyWith(
          musicMetadata:
              const MusicMetadata(title: 'First Light', artist: 'House')),
    ]) {
      expect(
          genreSearchEvidence(video, 'house'), GenreSearchEvidence.titleOnly);
      expect(genreSearchEvidence(video.copyWith(keywords: ['house']), 'house'),
          GenreSearchEvidence.titleOnly);
      expect(
          genreSearchEvidence(
              video.copyWith(keywords: ['house music']), 'house'),
          GenreSearchEvidence.match);
      expect(
          genreSearchEvidence(
              video.copyWith(description: 'Genre: House'), 'house'),
          GenreSearchEvidence.match);
    }
    expect(
        genreSearchEvidence(
            recording
                .copyWith(author: 'House of Dawn - Topic', keywords: ['house']),
            'house'),
        GenreSearchEvidence.match);
  });

  for (final (field, genre) in [
    ('Jazz Music', 'jazz'),
    ('Hip-Hop', 'hip-hop/rap'),
    ('Rap Music', 'hip-hop/rap'),
    ('R&B', 'r&b/soul'),
    ('Lo Fi', 'lo-fi'),
    ('Afro Beats', 'afrobeats'),
    ("Children's Music", 'children’s music'),
  ]) {
    test('a declared $field style outweighs a conflicting search keyword', () {
      final video = recording
          .copyWith(description: 'Genre: $field', keywords: ['Trance Music']);
      expect(
          genreSearchEvidence(video, 'trance'), GenreSearchEvidence.conflict);
      expect(genreSearchEvidence(video, genre), GenreSearchEvidence.match);
    });
  }

  test(
      'multi-style fields allow any declared match and leave unknown styles open',
      () {
    final video =
        recording.copyWith(description: 'Genres: Jazz Music; RnB | Rap,');
    expect(genreSearchEvidence(video, 'trance'), GenreSearchEvidence.conflict);
    expect(genreSearchEvidence(video, 'r&b/soul'), GenreSearchEvidence.match);
    expect(
        genreSearchEvidence(video, 'hip-hop/rap'), GenreSearchEvidence.match);
    expect(
        genreSearchEvidence(
            recording.copyWith(description: 'Genres: Jazz Music; Dream Trance'),
            'trance'),
        GenreSearchEvidence.unknown);
    expect(
        genreSearchEvidence(recording, 'trance'), GenreSearchEvidence.unknown);
  });
}
