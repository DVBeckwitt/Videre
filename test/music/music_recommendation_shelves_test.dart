import 'package:clipious/music/models/music_track.dart';
import 'package:clipious/music/models/music_artist.dart';
import 'package:clipious/music/views/components/music_recommendation_shelves.dart';
import 'package:clipious/recommendations/recommendation_models.dart';
import 'package:flutter_test/flutter_test.dart';

MusicTrack song(String id, [String? title]) =>
    MusicTrack(videoId: id, title: title ?? id);
RecommendedItem<MusicTrack> ranked(String id) =>
    RecommendedItem(song(id), score: 1, reason: 'Picked $id');

void main() {
  test(
      'subscription rotation retains followed songs and drops revoked channels',
      () {
    MusicTrack upload(String id, String channel) =>
        MusicTrack(videoId: id, title: id, uploaderChannelId: channel);
    final old = [for (var i = 0; i < 6; i++) upload('old$i', 'followed')];
    final fresh = [for (var i = 0; i < 6; i++) upload('new$i', 'followed')];
    List<String> refresh(List<MusicTrack> previous) => musicSubscriptionPicks(
            previous: previous,
            incoming: fresh,
            channels: const {'followed': 'Artist'})
        .map((song) => song.videoId)
        .toList();
    expect(refresh(old), ['old0', 'old1', 'old2', 'old3', 'old4', 'new0']);
    expect(refresh([upload('hidden', 'revoked'), ...old.skip(1)]),
        ['old1', 'old2', 'old3', 'old4', 'old5', 'new0']);
  });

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

  test('Quick Picks spreads credited artists and keeps rank for spare slots',
      () {
    const artist =
        MusicArtistCredit(name: 'Singer', id: 'UC0000000000000000000001');
    const label = MusicArtistCredit(
        name: 'Label',
        id: 'UC0000000000000000000002',
        inferredFromUploader: true);
    RecommendedItem<MusicTrack> pick(String id, MusicArtistCredit credit) =>
        RecommendedItem(
            MusicTrack(
                videoId: id,
                title: id,
                artistCredits: [credit],
                uploaderChannelId: label.id),
            score: 1,
            reason: id);
    final singer = [for (var i = 0; i < 12; i++) pick('s$i', artist)];
    final unknown = [for (var i = 0; i < 9; i++) pick('u$i', label)];
    List<String> ids(List<RecommendedItem<MusicTrack>> rows) => musicHomeTracks(
            recent: const [], onRepeat: const [], local: const [], ranked: rows)
        .discover
        .map((item) => item.track.videoId)
        .toList();
    expect(ids([...singer, ...unknown]),
        ['s0', 's1', 's2', for (var i = 0; i < 9; i++) 'u$i']);
    expect(ids([...singer, unknown.first]),
        [for (var i = 0; i < 11; i++) 's$i', 'u0']);
    final narrow = [...singer.take(5), unknown.first, singer.last];
    expect(ids(narrow), narrow.map((row) => row.item.videoId));
    expect(ids([...singer, pick('last', artist)]),
        singer.map((row) => row.item.videoId));
    final other = pick(
        'other',
        const MusicArtistCredit(
            name: 'Singer', id: 'UC0000000000000000000003'));
    expect(
        ids([...singer, other]), [for (var i = 0; i < 11; i++) 's$i', 'other']);
    final history = singer.map((row) => row.item).toList();
    final familiar = musicHomeTracks(
        recent: history,
        onRepeat: const [],
        local: const [],
        ranked: [...singer, other]);
    expect(familiar.listenNow.map((row) => row.track), history);
    expect(familiar.discover.single.track, same(other.item));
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
