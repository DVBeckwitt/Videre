import 'dart:convert';

import 'package:clipious/music/services/music_playlist_versions.dart';
import 'package:clipious/playlists/models/playlist.dart';
import 'package:clipious/playlists/models/playlist_reference.dart';
import 'package:clipious/settings/models/db/server.dart';
import 'package:clipious/settings/models/db/settings.dart';
import 'package:clipious/utils/sembast_sqflite_database.dart';
import 'package:clipious/videos/models/music_metadata.dart';
import 'package:clipious/videos/models/video.dart';
import 'package:clipious/videos/models/watch_video_selection.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:sembast/sembast_memory.dart';

void main() {
  const original = Video(
    videoId: 'original001',
    isListed: true,
    title: 'My song',
    musicMetadata: MusicMetadata(title: 'My song', artist: 'Artist'),
    index: 8,
    queueEntryId: 'occurrence-8',
    hlsUrl: 'https://example.test/old-stream',
  );
  final match = original.copyWith(videoId: 'matched0001', lengthSeconds: 123);
  final next = match.copyWith(videoId: 'matched0002');

  test('reopening uses a scoped match and keeps upstream order and identity',
      () async {
    final factory = newDatabaseFactoryMemory();
    var db = SembastSqfDb(await factory.openDatabase('playlist-versions'));
    await db.getProfiles();
    final other = await db.createProfile('Another listener');
    final source = PlaylistReference(
        kind: PlaylistSourceKind.public,
        playlistId: 'PLsource',
        profileId: db.profileId);
    var store = MusicPlaylistVersions(db);
    await store.remember(source, original, match,
        playedId: original.videoId, isCurrent: () => true);
    await db.close();
    db = SembastSqfDb(await factory.openDatabase('playlist-versions'));
    addTearDown(db.close);
    await db.getProfiles();
    store = MusicPlaylistVersions(db);
    final played = store.forPlayback(source, original);
    expect(played.videoId, match.videoId);
    expect(played.musicMetadata, original.musicMetadata);
    expect(played.hlsUrl, isNull);
    expect(played.lengthSeconds, 123);
    expect(played.index, 8);
    expect(played.queueEntryId, 'occurrence-8');
    final duplicate =
        original.copyWith(index: 11, queueEntryId: 'occurrence-11');
    expect(store.forPlayback(source, duplicate).queueEntryId, 'occurrence-11');
    expect(store.forPlayback(source, duplicate).videoId, match.videoId);
    final otherList = PlaylistReference(
        kind: PlaylistSourceKind.public,
        playlistId: 'PLother',
        profileId: db.profileId);
    expect(store.forPlayback(otherList, original), same(original));
    expect(
        MusicPlaylistVersions(db.forProfile(other.id)).forPlayback(
            PlaylistReference(
                kind: PlaylistSourceKind.public,
                playlistId: source.playlistId,
                profileId: other.id),
            original),
        same(original));
    expect(
        store
            .forPlayback(source, original.copyWith(videoId: 'newentry001'))
            .videoId,
        'newentry001');
    // A later real playback can replace the same source choice. A stale
    // callback for the original, or an interrupted admission, cannot overwrite it.
    await store.remember(source, original, next,
        playedId: match.videoId, isCurrent: () => false);
    expect(store.forPlayback(source, original).videoId, match.videoId);
    await store.remember(source, original, next,
        playedId: match.videoId, isCurrent: () => true);
    await store.remember(source, original, match,
        playedId: original.videoId, isCurrent: () => true);
    expect(store.forPlayback(source, original).videoId, next.videoId);
  });

  test('private rows stay with the same account and endpoint', () async {
    final db = await SembastSqfDb.createInMemory();
    addTearDown(db.close);
    final a =
        Server(profileId: db.profileId, id: 'A', url: 'https://same.example');
    final b = a.copyWith(id: 'B');
    await db.upsertServer(a);
    await db.upsertServer(b);
    final source = PlaylistReference(
        kind: PlaylistSourceKind.public,
        playlistId: 'PLunknown',
        profileId: db.profileId);
    final owner = WatchVideoAccount.fromServer(a);
    final first = original.copyWith(isListed: null, watchSource: owner);
    final store = MusicPlaylistVersions(db);
    await store.remember(source, first, match.copyWith(watchSource: owner),
        playedId: first.videoId, isCurrent: () => true);
    final reopened = store.forPlayback(source, first);
    expect(reopened.videoId, match.videoId);
    expect(reopened.watchSource, owner);
    expect(reopened.canRoutePublicly, isFalse);
    final other = first.copyWith(watchSource: WatchVideoAccount.fromServer(b));
    expect(store.forPlayback(source, other), same(other));
    expect(store.forPlayback(source, original), same(original));
    await db.deleteServerById(a);
    expect(store.forPlayback(source, first), same(first));
    expect(db.getSettings('music-playlist-versions-v1')!.value,
        isNot(contains('old-stream')));
  });

  test('a locked local list can remember a version without editing the list',
      () async {
    final db = await SembastSqfDb.createInMemory();
    addTearDown(db.close);
    const id = 'local:locked';
    final legacy = original.copyWith(isListed: null);
    final playlist = Playlist(
        title: 'Locked',
        author: '',
        playlistId: id,
        localEditLocked: true,
        videoCount: 1,
        videos: [legacy]);
    final raw = jsonEncode([playlist.toJson()]);
    await db.saveSetting(SettingsValue(localPlaylistsSetting, raw));
    final ref = PlaylistReference.forPlaylist(playlist, db);
    final store = MusicPlaylistVersions(db);
    await store.remember(ref, legacy, match,
        playedId: legacy.videoId, isCurrent: () => true);
    expect(store.forPlayback(ref, legacy).videoId, match.videoId);
    final restricted = legacy.copyWith(isListed: false);
    expect(store.forPlayback(ref, restricted), same(restricted));
    expect(db.getSettings(localPlaylistsSetting)!.value, raw);
  });
}
