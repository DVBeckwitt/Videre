import 'package:clipious/music/services/music_genre_search.dart';
import 'package:clipious/videos/models/video.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  const recording = Video(videoId: 'testTrack01', title: 'First Light');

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
