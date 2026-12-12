import 'package:clipious/music/models/music_library_entry.dart';
import 'package:clipious/music/models/music_track.dart';
import 'package:clipious/music/services/music_library_service.dart';
import 'package:clipious/service.dart';
import 'package:clipious/settings/models/db/server.dart';
import 'package:clipious/utils/sembast_sqflite_database.dart';
import 'package:clipious/videos/models/video.dart';
import 'package:clipious/videos/models/watch_video_selection.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  test('Music saves and reopens public, provisional, and bound song origins',
      () async {
    final database = await SembastSqfDb.createInMemory();
    addTearDown(database.close);
    const origin = Server(url: 'https://origin.example', id: 'catalog');
    const primary = Server(url: 'https://primary.example', id: 'primary');
    await database.upsertServer(origin);
    await database.upsertServer(primary);
    await database.useServer(primary);

    final unknown = WatchVideoSelection.bindProvisionalPlaylistMember(
        const Video(videoId: 'unknown0001'), origin);
    final songs = [
      MusicTrack(
        videoId: unknown.videoId,
        title: 'Unverified member',
        watchSource: unknown.watchSource,
      ).toVideo(),
      const MusicTrack(
        videoId: 'public00001',
        title: 'Public member',
        isListed: true,
      ).toVideo(),
      MusicTrack(
        videoId: 'bound000001',
        title: 'Account member',
        isListed: true,
        watchSource: WatchVideoAccount.fromServer(origin),
      ).toVideo(),
    ];
    final library =
        MusicLibraryService.forProfile(database, database.profileId);
    for (final song in songs) {
      final entry = MusicLibraryEntry.song(song);
      await library.save(entry);
      await library.setSongLiked(entry, liked: true);
    }
    final service = Service();
    final playlistId = await service.createLocalPlaylistWithEntries(
        'Saved playlist', songs,
        database: database);
    final playlist = service
        .getLocalPlaylists(database: database)
        .singleWhere((item) => item.playlistId == playlistId);

    final reopened = [
      [for (final song in songs) library.savedSong(song.videoId)!.toVideo()],
      [for (final entry in library.likedSongs.reversed) entry.toVideo()],
      playlist.videos,
    ];
    for (final [provisional, public, bound] in reopened) {
      expect(provisional.isListed, isNull);
      expect(provisional.canRoutePublicly, isFalse);
      expect(provisional.watchSource?.isProvisionalPlaylistOrigin, isTrue);
      expect(provisional.watchSource?.resolve(database)?.accountId,
          origin.accountId);
      expect(public.canRoutePublicly, isTrue);
      expect(public.watchSource, isNull);
      expect(bound.canRoutePublicly, isFalse);
      expect(bound.watchSource?.isProvisionalPlaylistOrigin, isFalse);
      expect(bound.watchSource?.resolve(database)?.accountId, origin.accountId);
    }
    expect((await database.getCurrentlySelectedServer()).accountId,
        primary.accountId);
  });
}
