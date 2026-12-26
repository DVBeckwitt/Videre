import 'dart:convert';

import 'package:clipious/globals.dart' as globals;
import 'package:clipious/music/models/music_artist.dart';
import 'package:clipious/music/models/music_track.dart';
import 'package:clipious/music/services/music_catalog_service.dart';
import 'package:clipious/music/services/music_recommendation_playability.dart';
import 'package:clipious/music/services/playlist_export.dart';
import 'package:clipious/music/services/playlist_import_matcher.dart';
import 'package:clipious/player/models/backend_playback.dart';
import 'package:clipious/service.dart';
import 'package:clipious/settings/models/db/server.dart';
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

MusicTrack _track(
  String id, {
  String title = 'Title',
  List<String> artists = const ['Artist'],
  List<MusicArtistCredit> artistCredits = const [],
  String album = 'Record',
  String? albumPlaylistId,
  int seconds = 195,
}) =>
    MusicTrack(
      videoId: id,
      title: title,
      artists: artistCredits.isEmpty ? artists : const [],
      artistCredits: artistCredits,
      albumTitle: album,
      albumPlaylistId: albumPlaylistId,
      durationSeconds: seconds,
      isArtTrack: true,
      isListed: true,
    );

final _failed = _track('firstupload');
final _studio = _track('good_upload');
final _other =
    _track('otherartist', artists: const ['Other'], album: 'Other record');
final _live =
    _track('liveversion', title: 'Title (Live)', album: 'Live record');

Future<SembastSqfDb> _openDatabase() async {
  final db = await SembastSqfDb.createInMemory();
  globals.db = db;
  addTearDown(db.close);
  return db;
}

PlaylistImportMatcher _matcher(SembastSqfDb db, _Catalog catalog) =>
    PlaylistImportMatcher(
        catalog: catalog,
        database: db,
        profileId: db.profileId,
        isCurrent: () => true);

class _Catalog extends MusicCatalogService {
  final List<MusicTrack> Function(String) lookup;
  final queries = <String>[];

  _Catalog(List<MusicTrack> tracks) : lookup = ((_) => tracks);

  _Catalog.byQuery(this.lookup);

  @override
  Future<List<MusicTrack>> searchChartRecordingCandidates(
      String query, bool Function() isCurrent,
      {MusicChartSearchPage? listings,
      required bool Function(MusicTrack) isPlausible}) async {
    queries.add(query);
    return lookup(query).where(isPlausible).toList();
  }
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  for (final (known, hasSingle) in [
    (true, true),
    (false, true),
    (false, false)
  ]) {
    test(
        'playlist import avoids a confirmed set ${known ? "before" : "during"} opening '
        '${hasSingle ? "with a playable single" : "when only the set is available"}',
        () async {
      final db = await _openDatabase();
      final server = Server(
          url: 'https://music.fixture.invalid',
          inUse: true,
          profileId: db.profileId);
      await db.upsertServer(server);
      late MusicRecommendationPlayability policy;
      void confirmSet() => policy.recordPlayback(
          _failed.toVideo().copyWith(title: 'Artist – Full DJ Set'),
          BackendPlayback(server),
          MusicPlayabilityOutcome.played);
      policy = MusicRecommendationPlayability.installForTesting(db,
          primary: server, preflight: (candidate, _, __) async {
        if (candidate.videoId == _failed.videoId) confirmSet();
        return true;
      });
      if (known) {
        confirmSet();
        expect(policy.isCollectionUpload(_failed.toVideo()), isTrue);
      }
      final matcher = _matcher(db, _Catalog([_failed, if (hasSingle) _studio]));
      final result =
          await matcher.match(PlaylistExport.parse(_apple).single.tracks.first);
      expect(policy.isCollectionUpload(_failed.toVideo()), isTrue);
      expect(result.selected?.videoId, hasSingle ? _studio.videoId : null);
      expect(result.status,
          hasSingle ? PlaylistMatchStatus.matched : PlaylistMatchStatus.review);
      expect(result.alternates, contains(_failed));
      expect(
          (await matcher.choose(_failed))?.musicMetadata?.versionOrigin?.manual,
          isTrue);
    });
  }

  group('import album selection', () {
    final row = PlaylistExport.parse(_apple).single.tracks.first;
    const generic = 'Title Artist';
    const byAlbum = 'Title Artist Record';
    const byTopic = 'Title Artist Topic';
    final reissue = _track('reissuecopy', album: 'Collected Singles');
    final probes = <String>[];
    late _Catalog catalog;
    late PlaylistImportMatcher matcher;

    Future<PlaylistImportMatch> match(List<MusicTrack> Function(String) lookup,
        {PlaylistExportTrack? requested}) async {
      final db = await _openDatabase();
      probes.clear();
      MusicRecommendationPlayability.installForTesting(db,
          preflight: (video, _, __) async {
        probes.add(video.videoId);
        return true;
      });
      catalog = _Catalog.byQuery(lookup);
      matcher = _matcher(db, catalog);
      return matcher.match(requested ?? row);
    }

    test('a declared remaster keeps its year across import title separators',
        () async {
      const requested = (
        title: 'Title - 2019 Remaster',
        artist: 'Artist',
        album: 'Record',
        durationSeconds: 195,
        sourceId: null
      );
      MusicTrack edition(int year) =>
          _track('edition$year', title: 'Title ($year Remaster)');
      final found = await match((_) => [edition(2020), edition(2019)],
          requested: requested);
      expect(found.selected?.videoId, 'edition2019');
      expect(probes, ['edition2019']);
      final different =
          await match((_) => [edition(2020)], requested: requested);
      expect(different.status, PlaylistMatchStatus.review);
      expect(different.selected, isNull);
      expect(probes, isEmpty);
    });

    test('a crowded generic search can resolve against the exact album',
        () async {
      final result = await match((query) {
        if (query == generic) throw const MusicChartRecordingAmbiguous();
        return query == byAlbum ? [_studio] : [];
      });
      expect(result.selected?.videoId, _studio.videoId);
      expect(catalog.queries, [generic, byAlbum]);
      expect(probes, [_studio.videoId]);
    });

    test(
        'a named remix retains its remixer and credits across import separators',
        () async {
      const requested = (
        title: 'Echo - Márble Remix',
        artist: 'L’Orée',
        album: 'Record',
        durationSeconds: 195,
        sourceId: null
      );
      MusicTrack cut(String id, String title,
              {String artist = "L'Orée", String album = 'Record'}) =>
          _track(id, title: title, artists: [artist], album: album);
      final exact = cut('marbleremix', 'Echo (Ma\u0301rble Remix)');
      final other = cut('cedar_remix', 'Echo [Cedar Remix]');
      final wrongArtist = cut('otherartist', exact.title, artist: "L'Oree");
      final concert = cut('concertlive', exact.title, album: 'Record (Live)');
      final otherRelease =
          cut('otherrecord', exact.title, album: 'Record (Cedar Remix)');
      final alternatives = [other, wrongArtist, concert, otherRelease];
      final found =
          await match((_) => [...alternatives, exact], requested: requested);
      expect(found.selected?.videoId, exact.videoId);
      expect(probes, [exact.videoId]);

      final unrelated = cut('other_title', 'Echo - Marble Remix Forever');
      final review = await match((_) => [...alternatives, unrelated],
          requested: requested);
      expect(review.status, PlaylistMatchStatus.review);
      expect(review.alternates, alternatives);
      expect(probes, isEmpty);
    });

    test('an exact album takes priority over a same-duration different release',
        () async {
      final result = await match((query) => switch (query) {
            generic => [reissue],
            byAlbum => [_studio],
            _ => []
          });
      expect(result.selected?.videoId, _studio.videoId);
      expect(catalog.queries, [generic, byAlbum]);
      expect(probes, [_studio.videoId]);
    });

    test('one matching reissue can play when no exact album is found',
        () async {
      final result = await match((query) => query == generic ? [reissue] : []);
      expect(result.selected?.videoId, reissue.videoId);
      expect(catalog.queries, [generic, byAlbum, byTopic]);
      expect(probes, [reissue.videoId]);
    });

    test('fresh contradictory credits replace a deferred import fallback',
        () async {
      final corrected = _track('reissuecopy',
          artists: const ['Another Artist'], album: 'Collected Singles');
      final result =
          await match((query) => [query == generic ? reissue : corrected]);
      expect(result.status, PlaylistMatchStatus.review);
      expect(result.selected, isNull);
      expect(result.alternates, [corrected]);
      expect(probes, isEmpty);
    });

    test('different confirmed performer IDs keep same-name releases in review',
        () async {
      const primary = 'UC1111111111111111111111';
      const other = 'UC2222222222222222222222';
      MusicTrack copy(String id, String? performerId,
              {bool inferred = false}) =>
          _track(id, artistCredits: [
            MusicArtistCredit(
                name: 'Artist', id: performerId, inferredFromUploader: inferred)
          ]);
      final first = copy(_studio.videoId, primary);
      final conflicting = copy(_failed.videoId, other);
      final ambiguous = await match((_) => [first, conflicting]);
      expect(ambiguous.status, PlaylistMatchStatus.review);
      expect(ambiguous.selected, isNull);
      expect(ambiguous.alternates, [first, conflicting]);
      expect(probes, isEmpty);
      for (final compatible in [
        copy(_failed.videoId, primary),
        copy(_failed.videoId, null),
        copy(_failed.videoId, other, inferred: true),
      ]) {
        expect((await match((_) => [first, compatible])).status,
            PlaylistMatchStatus.matched);
      }
    });

    test(
        'one deferred upload cannot supply two different matching performer IDs',
        () async {
      MusicTrack identified(String performer) => _track('reissuecopy',
          album: 'Collected Singles',
          artistCredits: [MusicArtistCredit(name: 'Artist', id: performer)]);
      final first = identified('UC1111111111111111111111');
      final revised = identified('UC2222222222222222222222');
      final result =
          await match((query) => [query == generic ? first : revised]);
      expect(result.status, PlaylistMatchStatus.review);
      expect(result.alternates, [revised]);
      expect(probes, isEmpty);
    });

    for (final (scenario, lastId, expected) in [
      ('conflicting', 'UC2222222222222222222222', PlaylistMatchStatus.review),
      ('compatible', 'UC1111111111111111111111', PlaylistMatchStatus.matched),
    ]) {
      test('unlinked import details between $scenario performer IDs', () async {
        MusicTrack snapshot(String? performerId) =>
            _track('reissuecopy', album: 'Collected Singles', artistCredits: [
              MusicArtistCredit(name: 'Artist', id: performerId)
            ]);
        final last = snapshot(lastId);
        final result = await match((query) => switch (query) {
              generic => [snapshot('UC1111111111111111111111')],
              byAlbum => [snapshot(null)],
              _ => [last],
            });
        expect(catalog.queries, [generic, byAlbum, byTopic]);
        expect(result.status, expected);
        expect(result.alternates, [last]);
        if (expected == PlaylistMatchStatus.matched) {
          expect(result.selected?.videoId, last.videoId);
          expect(probes, [last.videoId]);
        } else {
          expect(result.selected, isNull);
          expect(probes, isEmpty);
        }
      });
    }

    test('import compares confirmed credits across deferred reissue copies',
        () async {
      const firstId = 'UC1111111111111111111111';
      const secondId = 'UC2222222222222222222222';
      MusicTrack copy(String video, String? artistId,
              {bool inferred = false}) =>
          _track(video, album: 'Collected Singles', artistCredits: [
            MusicArtistCredit(
                name: 'Artist', id: artistId, inferredFromUploader: inferred)
          ]);
      final first = copy('reissuecopy', firstId);
      final outcomes = <(PlaylistMatchStatus, bool)>[];
      for (final (updated, otherId) in [
        (copy(first.videoId, null), secondId),
        (copy(first.videoId, secondId, inferred: true), secondId),
        (copy(first.videoId, null), firstId),
      ]) {
        final other = copy('otherreleas', otherId);
        final result = await match((query) => switch (query) {
              generic => [first],
              byAlbum => [updated],
              _ => [updated, other],
            });
        expect(result.alternates, [updated, other]);
        outcomes.add((result.status, probes.isNotEmpty));
      }
      expect(outcomes, [
        (PlaylistMatchStatus.review, false),
        (PlaylistMatchStatus.review, false),
        (PlaylistMatchStatus.matched, true),
      ]);
    });

    test('an album with a different performance remains a review choice',
        () async {
      for (final album in ['Unplugged', 'Record (M&A Remix)']) {
        final alternate = _track('altsongcopy', album: album);
        final result = await match((_) => [alternate]);
        expect(result.status, PlaylistMatchStatus.review, reason: album);
        expect(result.alternates, [alternate]);
        expect(probes, isEmpty);
      }
    });

    test('a live deluxe release stays a manual import choice', () async {
      final concert =
          _track('livedeluxe1', album: 'Record (Live) [Deluxe Edition]');
      final wrong = await match((_) => [concert]);
      expect(wrong.status, PlaylistMatchStatus.review);
      expect(wrong.selected, isNull);
      expect(wrong.alternates, [concert]);
      expect(probes, isEmpty);
      final chosen = await matcher.choose(wrong.alternates.single);
      expect(chosen?.videoId, concert.videoId);
      expect(chosen?.musicMetadata?.versionOrigin?.manual, isTrue);

      final exact =
          await match((query) => query == byAlbum ? [_studio] : [concert]);
      expect(exact.selected?.videoId, _studio.videoId);
      expect(probes, [_studio.videoId]);

      final deluxe = _track('deluxestud1', album: 'Record [Deluxe Edition]');
      final reissue = await match((_) => [deluxe]);
      expect(reissue.selected?.videoId, deluxe.videoId);
    });

    test('fullwidth instrumental album labels keep an import in review',
        () async {
      for (final album in [
        'Record（Instrumental）',
        'Record（Instrumental）［Deluxe Edition］'
      ]) {
        final instrumental = _track('instrelease', album: album);
        final result = await match((_) => [instrumental]);
        expect(result.status, PlaylistMatchStatus.review, reason: album);
        expect(result.alternates, [instrumental]);
        expect(probes, isEmpty);
      }
    });

    test('a crowded search cannot be resolved by a different album', () async {
      final result = await match((query) {
        if (query == generic) throw const MusicChartRecordingAmbiguous();
        return [reissue];
      });
      expect(result.status, PlaylistMatchStatus.review);
      expect(result.alternates, [reissue]);
      expect(probes, isEmpty);
    });

    test('a dated live performance on a deluxe release needs review', () async {
      final concert =
          _track('concert1998', album: 'Record (Live 1998) [Deluxe Edition]');
      final result = await match((_) => [concert]);
      expect(result.status, PlaylistMatchStatus.review);
      expect(result.alternates, [concert]);
      expect(probes, isEmpty);
    });

    test('conflicting releases with the exact album name still need review',
        () async {
      MusicTrack edition(String id) =>
          _track(id, albumPlaylistId: 'OLAK5uy_$id');
      final first = edition(_studio.videoId);
      final second = edition(_failed.videoId);
      final result =
          await match((query) => query == generic ? [first, second] : [first]);
      expect(result.status, PlaylistMatchStatus.review);
      expect(result.selected, isNull);
      expect(result.alternates, containsAll([first, second]));
      expect(probes, isEmpty);
    });

    test('same album uploads that disagree on duration still need review',
        () async {
      final result = await match((_) => [
            _studio,
            _track('shorteredit', seconds: 192),
            _track('longeredits', seconds: 198),
          ]);
      expect(result.status, PlaylistMatchStatus.review);
      expect(probes, isEmpty);
    });

    test('an unlinked release cannot reconcile two conflicting album IDs',
        () async {
      final first = _track('linkedfirst', albumPlaylistId: 'OLAK5uy_first');
      final other = _track('linkedother', albumPlaylistId: 'OLAK5uy_other');
      final result = await match((_) => [_studio, first, other]);
      expect(result.status, PlaylistMatchStatus.review);
      expect(result.alternates, containsAll([_studio, first, other]));
      expect(probes, isEmpty);
    });

    test('exact and genuinely missing recordings keep their existing outcomes',
        () async {
      final exact = await match((_) => [_studio]);
      expect(exact.selected?.videoId, _studio.videoId);
      expect(catalog.queries, [generic]);
      final missing = await match((_) => []);
      expect(missing.status, PlaylistMatchStatus.unavailable);
      expect(missing.alternates, isEmpty);
      expect(probes, isEmpty);
    });
  });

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
      final db = await _openDatabase();
      final checked = <String>[];
      MusicRecommendationPlayability.installForTesting(db,
          preflight: (video, _, __) async {
        checked.add(video.videoId);
        return video.videoId != _failed.videoId;
      });
      final matcher = _matcher(db, _Catalog([_failed, _other, _live, _studio]));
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
    final db = await _openDatabase();
    MusicRecommendationPlayability.installForTesting(db,
        preflight: (_, __, ___) async => true);
    final matcher = _matcher(db, _Catalog([_live, _other]));
    final result =
        await matcher.match(PlaylistExport.parse(_spotify).single.tracks[0]);
    expect(result.status, PlaylistMatchStatus.review);
    expect(result.selected, isNull);
    expect(result.alternates, [_live, _other]);
    expect((await matcher.choose(_live))?.videoId, _live.videoId);
  });

  test('only the explicitly chosen copy stays pinned after playlist import',
      () async {
    final db = await _openDatabase();
    MusicRecommendationPlayability.installForTesting(db,
        preflight: (video, _, __) async => video.videoId == _studio.videoId);
    final matcher = _matcher(db, _Catalog([_studio]));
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
    final db = await _openDatabase();
    var available = false;
    MusicRecommendationPlayability.installForTesting(db,
        preflight: (_, __, ___) async => available);
    final matcher = _matcher(db, _Catalog([_studio]));
    final row = PlaylistExport.parse(_spotify).single.tracks.first;
    expect((await matcher.match(row)).status, PlaylistMatchStatus.unavailable);
    available = true;
    expect((await matcher.match(row, retry: true)).selected?.videoId,
        _studio.videoId);
  });

  test('a profile change during verification discards the pending match',
      () async {
    final db = await _openDatabase();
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
