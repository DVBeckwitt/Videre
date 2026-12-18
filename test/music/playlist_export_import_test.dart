import 'dart:convert';

import 'package:clipious/globals.dart' as globals;
import 'package:clipious/music/models/music_track.dart';
import 'package:clipious/music/services/music_catalog_service.dart';
import 'package:clipious/music/services/music_recommendation_playability.dart';
import 'package:clipious/music/services/playlist_export.dart';
import 'package:clipious/music/services/playlist_import_matcher.dart';
import 'package:clipious/service.dart';
import 'package:clipious/utils/sembast_sqflite_database.dart';
import 'package:flutter_test/flutter_test.dart';

const _spotify = '''
{"playlists":[{"name":"Fixture","items":[
 {"track":{"trackName":"Title","artistName":"Artist","albumName":"Record","trackUri":"spotify:track:a"}},
 {"track":{"trackName":"Title","artistName":"Artist","albumName":"Record","trackUri":"spotify:track:a"}},
 {"track":{"trackName":"Title","artistName":"Other","albumName":"Other record","trackUri":"spotify:track:b"}},
 {"track":{"trackName":"Title (Live)","artistName":"Artist","albumName":"Live record","trackUri":"spotify:track:c"}},
 {"episode":{"episodeName":"An episode"},"track":null}
]}]}''';

const _apple = '''
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0"><dict>
<key>Tracks</key><dict>
<key>1</key><dict><key>Name</key><string>Title</string><key>Artist</key><string>Artist</string>
<key>Album</key><string>Record</string><key>Total Time</key><integer>195000</integer></dict>
<key>2</key><dict><key>Name</key><string>Title (Live)</string><key>Artist</key><string>Artist</string>
<key>Album</key><string>Live record</string><key>Total Time</key><integer>195000</integer></dict>
<key>3</key><dict><key>Name</key><string>Title</string><key>Artist</key><string>Other</string>
<key>Album</key><string>Other record</string><key>Total Time</key><integer>195000</integer></dict>
</dict><key>Playlists</key><array><dict>
<key>Name</key><string>Fixture</string><key>Playlist Items</key><array>
<dict><key>Track ID</key><integer>1</integer></dict>
<dict><key>Track ID</key><integer>1</integer></dict>
<dict><key>Track ID</key><integer>3</integer></dict>
<dict><key>Track ID</key><integer>2</integer></dict>
<dict><key>Track ID</key><integer>4</integer></dict>
</array></dict></array></dict></plist>
''';

const _failed = MusicTrack(
    videoId: 'firstupload',
    title: 'Title',
    artists: ['Artist'],
    albumTitle: 'Record',
    durationSeconds: 195,
    isArtTrack: true,
    isListed: true);
const _studio = MusicTrack(
    videoId: 'good_upload',
    title: 'Title',
    artists: ['Artist'],
    albumTitle: 'Record',
    durationSeconds: 195,
    isArtTrack: true,
    isListed: true);
const _other = MusicTrack(
    videoId: 'otherartist',
    title: 'Title',
    artists: ['Other'],
    albumTitle: 'Other record',
    durationSeconds: 195,
    isArtTrack: true,
    isListed: true);
const _live = MusicTrack(
    videoId: 'liveversion',
    title: 'Title (Live)',
    artists: ['Artist'],
    albumTitle: 'Live record',
    durationSeconds: 195,
    isArtTrack: true,
    isListed: true);

class _Catalog extends MusicCatalogService {
  final List<MusicTrack> tracks;

  _Catalog(this.tracks);

  @override
  Future<List<MusicTrack>> searchChartRecordingCandidates(
          String query, bool Function() isCurrent,
          {required bool Function(MusicTrack) isPlausible}) async =>
      tracks.where(isPlausible).toList();
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  for (final (provider, fixture) in [
    ('Spotify', _spotify),
    ('Apple Music', _apple)
  ]) {
    test('$provider preserves source occurrences through the playlist writer',
        () async {
      final exported = PlaylistExport.parse(fixture).single;
      expect(exported.tracks[0], exported.tracks[1]);
      expect(exported.tracks.map((row) => row.artist),
          ['Artist', 'Artist', 'Other', 'Artist', null]);
      expect(exported.tracks.map((row) => row.title),
          ['Title', 'Title', 'Title', 'Title (Live)', null]);
      final db = globals.db = await SembastSqfDb.createInMemory();
      addTearDown(db.close);
      final checked = <String>[];
      MusicRecommendationPlayability.installForTesting(db,
          preflight: (video, _, __) async {
        checked.add(video.videoId);
        return video.videoId != _failed.videoId;
      });
      final matcher = PlaylistImportMatcher(
          catalog: _Catalog([_failed, _other, _live, _studio]),
          database: db,
          profileId: db.profileId,
          isCurrent: () => true);
      final matches = [
        for (final row in exported.tracks) await matcher.match(row),
      ];
      expect(checked, containsAll([_failed.videoId, _studio.videoId]));
      expect(matches.last.status, PlaylistMatchStatus.unavailable);
      final accepted = [
        for (final result in matches)
          if (result.selected case final video?) video,
      ];
      final service = Service();
      final before = service.getLocalPlaylists(database: db);
      final id = await service.createLocalPlaylistWithEntries(
          exported.name, accepted,
          database: db.forProfile(db.profileId));
      final after = service.getLocalPlaylists(database: db);
      expect(after, hasLength(before.length + 1));
      final saved = after.singleWhere((playlist) => playlist.playlistId == id);
      expect(saved.videos.map((video) => video.videoId), [
        _studio.videoId,
        _studio.videoId,
        _other.videoId,
        _live.videoId,
      ]);
      expect(saved.videos[0].indexId, isNot(saved.videos[1].indexId));
    });
  }

  test('conflicting recordings are offered for review and opt-in verification',
      () async {
    final db = globals.db = await SembastSqfDb.createInMemory();
    addTearDown(db.close);
    MusicRecommendationPlayability.installForTesting(db,
        preflight: (_, __, ___) async => true);
    final matcher = PlaylistImportMatcher(
        catalog: _Catalog([_live, _other]),
        database: db,
        profileId: db.profileId,
        isCurrent: () => true);
    final result =
        await matcher.match(PlaylistExport.parse(_spotify).single.tracks[0]);
    expect(result.status, PlaylistMatchStatus.review);
    expect(result.selected, isNull);
    expect(result.alternates, [_live, _other]);
    expect((await matcher.choose(_live))?.videoId, _live.videoId);
  });

  test('only the explicitly chosen copy stays pinned after playlist import',
      () async {
    final db = globals.db = await SembastSqfDb.createInMemory();
    addTearDown(db.close);
    MusicRecommendationPlayability.installForTesting(db,
        preflight: (video, _, __) async => video.videoId == _studio.videoId);
    final matcher = PlaylistImportMatcher(
        catalog: _Catalog([_studio]),
        database: db,
        profileId: db.profileId,
        isCurrent: () => true);
    final row = PlaylistExport.parse(_spotify).single.tracks.first;
    final automatic = (await matcher.match(row)).selected!;
    expect(await matcher.choose(_failed), isNull);
    final chosen = (await matcher.choose(_studio))!;
    expect(jsonEncode(chosen), jsonEncode(automatic));

    final service = Service();
    final id = await service.createLocalPlaylistWithEntries(
        'Copies', [automatic, chosen],
        database: db.forProfile(db.profileId));
    final saved = service
        .getLocalPlaylists(database: db)
        .singleWhere((playlist) => playlist.playlistId == id)
        .videos;
    expect(saved, hasLength(2));
    expect(saved.first.indexId, isNot(saved.last.indexId));
    expect(saved.first.musicMetadata!.versionOrigin, isNull);
    expect(saved.last.musicMetadata!.versionOrigin?.manual, isTrue);
    expect(saved.last.videoId, _studio.videoId);
    expect(saved.last.musicMetadata!.toJson(), _studio.musicMetadata.toJson());
    expect(saved.last.lengthSeconds, _studio.durationSeconds);
  });

  test('retry verifies an upload that failed the first probe', () async {
    final db = globals.db = await SembastSqfDb.createInMemory();
    addTearDown(db.close);
    var available = false;
    MusicRecommendationPlayability.installForTesting(db,
        preflight: (_, __, ___) async => available);
    final matcher = PlaylistImportMatcher(
        catalog: _Catalog([_studio]),
        database: db,
        profileId: db.profileId,
        isCurrent: () => true);
    final row = PlaylistExport.parse(_spotify).single.tracks.first;
    expect((await matcher.match(row)).status, PlaylistMatchStatus.unavailable);
    available = true;
    expect((await matcher.match(row, retry: true)).selected?.videoId,
        _studio.videoId);
  });

  test('a profile change during verification discards the pending match',
      () async {
    final db = globals.db = await SembastSqfDb.createInMemory();
    addTearDown(db.close);
    final originatingProfile = db.profileId;
    final other = await db.createProfile('Other listener');
    MusicRecommendationPlayability.installForTesting(db,
        preflight: (_, __, ___) async {
      await db.useProfile(other.id);
      return true;
    });
    final matcher = PlaylistImportMatcher(
        catalog: _Catalog([_studio]),
        database: db,
        profileId: originatingProfile,
        isCurrent: () => db.profileId == originatingProfile);
    final row = PlaylistExport.parse(_spotify).single.tracks.first;
    expect((await matcher.match(row)).selected, isNull);
    for (final owner in [db, db.forProfile(originatingProfile)]) {
      expect(
          Service()
              .getLocalPlaylists(database: owner)
              .map((playlist) => playlist.playlistId),
          ['local:watch-later']);
    }
  });
}
