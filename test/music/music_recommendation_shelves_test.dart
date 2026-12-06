import 'package:clipious/music/models/music_track.dart';
import 'package:clipious/music/views/components/music_recommendation_shelves.dart';
import 'package:clipious/recommendations/recommendation_models.dart';
import 'package:flutter_test/flutter_test.dart';

MusicTrack song(String id, [String? title]) =>
    MusicTrack(videoId: id, title: title ?? id);
RecommendedItem<MusicTrack> ranked(String id) =>
    RecommendedItem(song(id), score: 1, reason: 'Picked $id');

void main() {
  test('interleaves recent and repeat tracks and shows each recording once',
      () {
    final tracks = musicHomeTracks(
      recent: [song('recent'), song('both')],
      onRepeat: [song('repeat'), song('recent')],
      local: [song('both'), song('saved', 'Saved title'), song('other')],
      ranked: [
        ranked('fresh'),
        ranked('saved'),
        ranked('fresh'),
        ranked('both'),
      ],
    );
    expect(tracks.listenNow.map((item) => item.track.videoId),
        ['recent', 'repeat', 'both', 'saved', 'other']);
    expect(tracks.listenNow[3].track.title, 'Saved title');
    expect(tracks.listenNow[3].reason, 'Picked saved');
    expect(tracks.listenNow.first.reason, isNull);
    expect(tracks.discover.map((item) => item.track.videoId), ['fresh']);
    expect(tracks.discover.single.reason, 'Picked fresh');
  });

  test('a full Listen now row never reclassifies a familiar song as discovery',
      () {
    final recent = List.generate(15, (index) => song('song-$index'));
    final tracks = musicHomeTracks(
      recent: recent,
      onRepeat: const [],
      local: const [],
      ranked: [ranked('song-14'), ranked('new')],
    );
    expect(tracks.listenNow.length, 12);
    expect(tracks.discover.map((item) => item.track.videoId), ['new']);
  });

  test('recent and saved songs remain available without a ranking', () {
    final tracks = musicHomeTracks(
      recent: [song('recent')],
      onRepeat: const [],
      local: [song('saved'), song('recent')],
      ranked: const [],
    );
    expect(tracks.listenNow.map((item) => item.track.videoId),
        ['recent', 'saved']);
    expect(tracks.discover, isEmpty);
  });
}
