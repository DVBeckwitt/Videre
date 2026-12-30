import 'dart:async';
import 'dart:convert';

import 'package:clipious/app/states/app.dart';
import 'package:clipious/globals.dart';
import 'package:clipious/home/models/db/home_layout.dart';
import 'package:clipious/l10n/generated/app_localizations.dart';
import 'package:clipious/music/models/music_charts.dart';
import 'package:clipious/music/models/music_track.dart';
import 'package:clipious/music/services/invidious_music_catalog_service.dart';
import 'package:clipious/music/services/music_catalog_service.dart';
import 'package:clipious/music/services/music_recommendation_playability.dart';
import 'package:clipious/music/views/components/music_genre_collection.dart';
import 'package:clipious/music/views/components/music_recommendation_collection.dart';
import 'package:clipious/network/activity_instance_route.dart';
import 'package:clipious/network/gateway_session_bridge.dart';
import 'package:clipious/network/http_request_cancellation.dart';
import 'package:clipious/network/nerdvpn_access.dart';
import 'package:clipious/network/network_proxy.dart';
import 'package:clipious/player/models/backend_playback.dart';
import 'package:clipious/player/models/music_startup_priority.dart';
import 'package:clipious/recommendations/recommendation_service.dart';
import 'package:clipious/service.dart';
import 'package:clipious/settings/models/db/server.dart';
import 'package:clipious/settings/models/errors/invidious_service_error.dart';
import 'package:clipious/settings/models/instance_activity_preferences.dart';
import 'package:clipious/utils/sembast_sqflite_database.dart';
import 'package:clipious/videos/models/db/progress.dart';
import 'package:clipious/videos/models/video.dart';
import 'package:flutter/material.dart';
import 'package:flutter_bloc/flutter_bloc.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';

const _server = Server(url: 'https://music.example', inUse: true);
const _song = MusicTrack(
    videoId: 'abcdefghijk',
    title: 'Song',
    durationSeconds: 210,
    isListed: true);

class _App extends Cubit<AppState> implements AppCubit {
  _App(Server server)
      : super(AppState(0, server, HomeLayout(), profileId: db.profileId));

  @override
  dynamic noSuchMethod(Invocation invocation) => throw UnimplementedError();
}

class _Catalog extends MusicCatalogService {
  final inspected = <String>[];
  Future<void> Function(String)? onProbe;
  final unavailable = <String>{};
  final attempts = <MusicGenreContinuation?>[];
  Object? failure;
  bool probe = false;
  int completed = 0;
  Object? chartFailure;
  int invalidations = 0;
  List<MusicTrack> editorial = const [];
  int playlistReads = 0;
  int visibleRows = 0;
  Object? nextPageError;
  int? counted;
  int emptyFilters = 0;

  List<MusicTrack> filterRows(Iterable<MusicTrack> songs) {
    final rows = songs.toList();
    if (rows.isEmpty) emptyFilters++;
    return rows;
  }

  @override
  Future<List<MusicTrack>> getEditorialGenreSongs(String genre,
      {required bool Function() isCurrent,
      bool retainPageSpares = false,
      Future<bool> Function(List<MusicTrack>)? hasEnoughRecordings,
      void Function(List<MusicTrack>)? onPartialResults}) async {
    playlistReads++;
    if (nextPageError case final failure?) {
      await hasEnoughRecordings?.call(editorial);
      throw failure;
    }
    return editorial;
  }

  @override
  Future<List<MusicTrack>> getChartSongs(String playlistId,
      {bool Function()? isCurrent,
      void Function(List<MusicTrack>)? onPartialResults}) async {
    throw chartFailure!;
  }

  @override
  Future<List<MusicTrack>> getGenreCollection(String genre,
      {required bool Function() isCurrent,
      MusicGenreContinuation? continuation,
      Future<List<MusicTrack>> Function(List<MusicTrack>)? filterBatch,
      int Function(Iterable<MusicTrack>)? countSlots,
      void Function(List<MusicTrack>)? onPartialResults}) async {
    attempts.add(continuation);
    if (failure case final error?) throw error;
    counted = countSlots?.call(const []);
    if (probe) await filterBatch!([_song]);
    completed++;
    return const [];
  }
}

class _UnavailableService extends Service {
  final probeIds = <String>[];
  int get probes => probeIds.length;
  int status = 503;
  Video? metadata;
  Future<void> Function(int)? onProbe;

  @override
  Future<Video> getMusicRecommendationMetadata(String videoId,
      {required Server serverOverride,
      required bool Function() isCurrent}) async {
    probeIds.add(videoId);
    await onProbe?.call(probes);
    if (metadata case final detail?) return detail;
    throw InvidiousServiceError('Unavailable', statusCode: status);
  }
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  late _Catalog catalog;
  late _UnavailableService api;
  late MusicCatalogService previousCatalog;
  late Service previousService;
  final retry = find.byKey(const ValueKey('music-genre-collection-retry'));

  setUp(() async {
    db = await SembastSqfDb.createInMemory();
    await NetworkProxy.instance.initialize(saved: '{}', configureNative: false);
    await db.upsertServer(_server);
    previousCatalog = musicCatalogService;
    previousService = service;
    musicCatalogService = catalog = _Catalog();
    service = api = _UnavailableService();
  });

  tearDown(() async {
    musicCatalogService = previousCatalog;
    service = previousService;
    await db.close();
  });

  Future<void> show(WidgetTester tester,
      {bool visible = true,
      bool requirePlayable = false,
      String? chartId,
      String genre = 'jazz',
      List<MusicTrack> Function(Iterable<MusicTrack>)? visibleTracks,
      List<MusicTrack> previews = const [],
      List<MusicTrack> recent = const [],
      bool verifyPreviews = true,
      Server server = _server}) async {
    final policy = catalog.probe
        ? MusicRecommendationPlayability.forProfile(db, db.profileId)
        : MusicRecommendationPlayability.installForTesting(db, primary: server,
            preflight: (video, _, current) async {
            catalog.inspected.add(video.videoId);
            await catalog.onProbe?.call(video.videoId);
            return current() && !catalog.unavailable.contains(video.videoId);
          });
    if (verifyPreviews && previews.isNotEmpty) {
      await policy.filter(previews, toVideo: (song) => song.toVideo());
    }
    await tester.pumpWidget(MaterialApp(
      localizationsDelegates: AppLocalizations.localizationsDelegates,
      supportedLocales: AppLocalizations.supportedLocales,
      home: BlocProvider<AppCubit>(
          create: (_) => _App(server),
          child: TickerMode(
            enabled: visible,
            child: MusicGenreCollection(
              genre: genre,
              collectionId: 'explore:1',
              title: 'Jazz',
              chart: chartId == null && catalog.chartFailure == null
                  ? null
                  : (
                      id: chartId ?? 'published',
                      invalidate: () async {
                        catalog.invalidations++;
                      },
                    ),
              visiblePlaylistTracks: visibleTracks ??
                  (songs) {
                    final rows = catalog.filterRows(songs);
                    catalog.visibleRows += rows.length;
                    return rows;
                  },
              tracks: previews,
              recent: recent,
              playability: policy,
              isCurrent: () => true,
              eligible: requirePlayable
                  ? (songs) => policy.knownPlayable(
                      visibleTracks?.call(songs) ?? catalog.filterRows(songs),
                      toVideo: (song) => song.toVideo(),
                      preferEquivalentVersions: visibleTracks != null)
                  : catalog.filterRows,
              changes: policy.changes,
              serverUrl: server.url,
            ),
          )),
    ));
    await tester.pumpAndSettle();
  }

  List<MusicTrack> singles(int count) => [
        for (var i = 0; i < count; i++)
          MusicTrack(
              videoId: 'recording${i.toString().padLeft(2, '0')}',
              title: 'Single $i',
              artists: ['Artist $i'],
              durationSeconds: 190,
              isListed: true),
      ];

  for (final ranked in [true, false]) {
    for (final route in ['SOCKS', 'onion']) {
      testWidgets(
          '${ranked ? 'Chart' : 'Editorial'} checks one song at a time on $route',
          (tester) async {
        var server = _server;
        if (route == 'SOCKS') {
          await NetworkProxy.instance
              .initialize(saved: '{"enabled":true}', configureNative: false);
        } else {
          server = const Server(url: 'http://music.example.ONION.');
          await tester.runAsync(() async {
            await db.upsertServer(server);
            await db.useServer(server);
          });
        }
        final rows = singles(3);
        if (ranked) {
          catalog.chartFailure = MusicChartIncomplete(rows);
        } else {
          catalog.editorial = rows;
        }
        final release = Completer<void>();
        catalog.onProbe = (_) => release.future;
        try {
          await show(tester, server: server);
          expect(catalog.inspected, [rows.first.videoId]);
        } finally {
          release.complete();
          await tester.pumpAndSettle();
        }
        expect(catalog.inspected, rows.map((song) => song.videoId));
        expect(catalog.counted, rows.length);
      });
    }

    testWidgets(
        '${ranked ? 'Chart' : 'Editorial'} rows publish songs as probes finish',
        (tester) async {
      final rows = singles(3);
      if (ranked) {
        catalog.chartFailure = MusicChartIncomplete(rows);
      } else {
        catalog.editorial = rows;
      }
      final first = Completer<void>();
      final second = Completer<void>();
      catalog.onProbe = (id) async {
        if (id == rows.first.videoId) await first.future;
        if (id == rows[1].videoId) await second.future;
      };
      try {
        await show(tester);
        expect(catalog.inspected, rows.take(2).map((song) => song.videoId));
        first.complete();
        await tester.pumpAndSettle();
        expect(find.text('Single 0'), findsOneWidget);
        expect(find.text('Single 1'), findsNothing);
        expect(find.text('Single 2'), findsOneWidget);
        expect(catalog.attempts, isEmpty);
      } finally {
        if (!first.isCompleted) first.complete();
        second.complete();
        await tester.pumpAndSettle();
      }
      expect(catalog.inspected, rows.map((song) => song.videoId));
      expect(catalog.counted, 3);
      double top(int i) => tester.getTopLeft(find.text('Single $i')).dy;
      expect(top(0), lessThan(top(1)));
      expect(top(1), lessThan(top(2)));
    });
  }

  testWidgets('a pending opening reserves the last genre slot', (tester) async {
    final rows = catalog.editorial = singles(51);
    final first = Completer<void>();
    catalog.onProbe = (id) async {
      if (id == rows.first.videoId) await first.future;
    };
    try {
      await show(tester);
      expect(find.text('49 songs'), findsOneWidget);
      expect(catalog.inspected, rows.take(50).map((song) => song.videoId));
      catalog.unavailable.add(rows.first.videoId);
    } finally {
      first.complete();
      await tester.pumpAndSettle();
    }
    expect(find.text('50 songs'), findsOneWidget);
    expect(catalog.inspected, rows.map((song) => song.videoId));
    expect(catalog.attempts, isEmpty);
  });

  testWidgets('closing a genre retires both playlist checks', (tester) async {
    final rows = catalog.editorial = singles(4);
    final release = Completer<void>();
    catalog.onProbe = (_) => release.future;
    await show(tester);
    await tester.pumpWidget(const SizedBox());
    release.complete();
    await tester.pumpAndSettle();
    expect(catalog.inspected, rows.take(2).map((song) => song.videoId));
    expect(catalog.attempts, isEmpty);
  });

  testWidgets('a denied opening stops both genre workers', (tester) async {
    catalog.probe = true;
    catalog.editorial = singles(5);
    api.status = 403;
    final first = Completer<void>();
    final second = Completer<void>();
    api.onProbe = (index) => index == 1 ? first.future : second.future;
    try {
      await show(tester);
      expect(api.probes, 2);
      first.complete();
      await tester.pumpAndSettle();
      expect(retry, findsOneWidget);
    } finally {
      if (!first.isCompleted) first.complete();
      second.complete();
      await tester.pumpAndSettle();
    }
    await tester.pump(const Duration(minutes: 1));
    expect(api.probes, 2);
    expect(catalog.attempts, isEmpty);
  });

  Iterable<String> displayedIds(WidgetTester tester) {
    final collection = tester.widget<MusicRecommendationCollection>(
        find.byType(MusicRecommendationCollection));
    return collection.eligible(collection.tracks).map((track) => track.videoId);
  }

  for (final ranked in [true, false]) {
    testWidgets(
        'a trusted ${ranked ? "chart" : "playlist"} lists 50 songs without per-row media checks',
        (tester) async {
      final genre = ranked ? 'jazz' : 'classical';
      final source = usMusicGenrePlaylists[genre];
      final id = ranked ? usMusicGenreCharts[genre]! : source!.id;
      final songs = singles(ranked ? 50 : 52);
      final calls = <String>[];
      final client = MockClient((request) async {
        calls.add(request.url.path);
        return http.Response.bytes(
            utf8.encode(jsonEncode({
              'type': 'playlist',
              'playlistId': id,
              'title': '$genre essentials',
              'author': 'Curator',
              'authorId': ranked ? musicChartPublisher : source!.publisher,
              'videoCount': songs.length,
              'isListed': true,
              'videos': [
                for (final (i, song) in songs.indexed)
                  {
                    'type': 'video',
                    'index': i,
                    'videoId': song.videoId,
                    'title': song.title,
                    if (i != 0) 'author': song.artists.single,
                    'lengthSeconds': song.durationSeconds
                  }
              ],
            })),
            200,
            request: request,
            headers: {'content-type': 'application/json'});
      });
      addTearDown(client.close);
      musicCatalogService =
          InvidiousMusicCatalogService(api: Service(httpClient: client));
      final hold = Completer<void>();
      catalog.onProbe = (_) => hold.future;
      try {
        await show(tester,
            requirePlayable: true,
            genre: genre,
            chartId: ranked ? id : null,
            visibleTracks: (tracks) => tracks
                .where((song) => ranked || song.videoId != songs[10].videoId)
                .toList());
        final expected = songs
            .where((song) => ranked || song != songs[10])
            .map((song) => song.videoId);
        expect(displayedIds(tester), expected.take(50));
        expect(find.text('Finding music…'), findsNothing);
        expect(catalog.inspected, isEmpty);
        final policy =
            MusicRecommendationPlayability.forProfile(db, db.profileId);
        expect(policy.isKnownPlayable(songs.first.toVideo()), isFalse);
        final view = tester.widget<MusicRecommendationCollection>(
            find.byType(MusicRecommendationCollection));
        final first = view.eligible(view.tracks).first.toVideo();
        expect(first.watchSource?.isProvisionalPlaylistOrigin, isTrue);
        if (!ranked) {
          policy.recordPlayback(first, BackendPlayback(_server),
              MusicPlayabilityOutcome.decoderFailure);
          await tester.pumpAndSettle();
          expect(displayedIds(tester), expected.skip(1).take(50));
        }
        expect(calls, ['/api/v1/playlists/$id']);
      } finally {
        await tester.pumpWidget(const SizedBox.shrink());
        hold.complete();
        await tester.pumpAndSettle();
      }
    });
  }

  test('warm playback belongs to the configured Music primary', () async {
    const music = Server(url: 'https://primary.example');
    await db.upsertServer(music);
    await InstanceActivityPreferences.save(
        db,
        InstanceActivity.music,
        InstanceActivityPreference(
            primaryChoice: InstanceActivityPreferences.choiceId(music)));
    final policy = MusicRecommendationPlayability.forProfile(db, db.profileId);
    final song = _song.toVideo();
    policy.recordPlayback(
        song, BackendPlayback(_server), MusicPlayabilityOutcome.played);
    expect(policy.exactEvidenceForTesting(song.videoId, _server), isTrue);
    expect(policy.isKnownPlayable(song), isFalse);

    final route = await ActivityInstanceRoute.resolve(
        db, InstanceActivity.music,
        publicContent: true);
    policy.recordPlayback(
        song,
        BackendPlayback(route.primary, activityRoute: route),
        MusicPlayabilityOutcome.played);
    expect(policy.isKnownPlayable(song), isTrue);
  });

  for (final chart in [true, false]) {
    testWidgets(
        'warm ${chart ? 'chart' : 'editorial'} songs appear behind two held probes',
        (tester) async {
      final rows = singles(musicGenreCollectionLimit + 2);
      final ranked = rows.take(musicGenreCollectionLimit);
      final previews =
          chart ? rows.skip(ranked.length).toList() : <MusicTrack>[];
      if (chart) {
        catalog.chartFailure = MusicChartIncomplete(ranked.toList());
      } else {
        catalog.editorial = rows;
      }
      catalog.probe = true;
      final release = Completer<void>();
      final policy = MusicRecommendationPlayability.installForTesting(db,
          primary: _server, preflight: (video, _, current) async {
        catalog.inspected.add(video.videoId);
        await release.future;
        return current();
      });
      final route = BackendPlayback(_server);
      for (final song in ranked.skip(2).followedBy(previews)) {
        policy.recordPlayback(
            song.toVideo(), route, MusicPlayabilityOutcome.played);
      }
      final first = ranked.map((song) => song.videoId);
      try {
        await show(tester, previews: previews);
        expect(catalog.inspected, first.take(2));
        expect(displayedIds(tester),
            [...first.skip(2), ...previews.map((song) => song.videoId)]);
        expect(find.text(chart ? '50 songs' : '48 songs'), findsOneWidget);
        if (chart) {
          musicHistoryPrivacyRevision.value++;
          await tester.pumpAndSettle();
          expect(displayedIds(tester), isEmpty);
        }
      } finally {
        release.complete();
        await tester.pumpAndSettle();
      }
      expect(displayedIds(tester), first);
      expect(catalog.inspected, chart ? first : first.take(2));
      expect(catalog.attempts, isEmpty);
    });
  }

  // Cover transport timeouts both before and after the opening deadline.
  for (final seconds in [1, 15]) {
    testWidgets(
        'a ${seconds}s editorial timeout leaves room for a verified spare',
        (tester) async {
      final rows = singles(50);
      catalog.probe = true;
      catalog.editorial = [
        ...rows.take(21),
        const MusicTrack(
            videoId: 'slowopening',
            title: 'Extended Performance',
            durationSeconds: 686,
            isListed: true),
        ...rows.skip(21),
      ];
      final policy =
          MusicRecommendationPlayability.forProfile(db, db.profileId);
      final revision = policy.routeFailureRevision;
      final route = BackendPlayback(_server);
      for (final track in rows) {
        policy.recordPlayback(
            track.toVideo(), route, MusicPlayabilityOutcome.played);
      }
      api.onProbe = (_) async {
        await Future<void>.delayed(Duration(seconds: seconds));
        throw TimeoutException('Slow metadata');
      };

      await show(tester);
      expect(displayedIds(tester), rows.take(49).map((song) => song.videoId));
      await tester.pump(const Duration(seconds: 5));
      await tester.pumpAndSettle();
      expect(displayedIds(tester), rows.map((song) => song.videoId));
      await tester.pump(const Duration(seconds: 15));
      await tester.pumpAndSettle();
      expect(policy.routeFailureRevision, revision);
      expect(api.probes, 1);
      expect(catalog.attempts, isEmpty);
      expect(find.text('50 songs'), findsOneWidget);
    });
  }

  testWidgets('an exhausted empty genre can be refreshed from its first source',
      (tester) async {
    await show(tester, requirePlayable: true);
    expect(catalog.playlistReads, 1);
    final first = catalog.attempts.single;
    final refresh =
        find.byKey(const ValueKey('music-genre-collection-refresh'));
    expect(refresh, findsOneWidget);
    catalog.editorial = singles(2);
    await tester.ensureVisible(refresh);
    await tester.tap(refresh);
    await tester.pumpAndSettle();
    expect(catalog.playlistReads, 2);
    expect(catalog.attempts, hasLength(2));
    expect(catalog.attempts.last, isNot(same(first)));
    expect(find.text('Single 0'), findsOneWidget);
    expect(refresh, findsNothing);
  });

  testWidgets('empty genre sources skip profile filters', (tester) async {
    catalog.editorial = singles(50);
    await show(tester);
    expect(displayedIds(tester), catalog.editorial.map((song) => song.videoId));
    expect(catalog.emptyFilters, 0);
  });

  MusicTrack version(String id, String label,
          {String? release = 'OLAK5uy_first', bool video = false}) =>
      MusicTrack(
          videoId: id,
          title: 'The Band - Night $label',
          artists: [video ? 'TheBandVEVO' : 'The Band'],
          uploaderChannelId: 'UC0123456789012345678901',
          verifiedRecordingPublisher: true,
          albumPlaylistId: release,
          durationSeconds: video ? 222 : 216,
          isListed: true);

  final audio = version('nightsong01', '(Official Audio)');
  final video = version('nightsong02', '(Official Music Video)', video: true);
  final release =
      version('nightsong03', '(Official Audio)', release: 'OLAK5uy_other');
  final live = version('nightsong04', '(Live) (Official Audio)');

  testWidgets('search counts a verified audio and video pair as one genre slot',
      (tester) async {
    await show(tester, previews: [audio, video, release, live]);
    expect(catalog.counted, 3);
    expect(
        displayedIds(tester), [audio.videoId, release.videoId, live.videoId]);
  });

  testWidgets('an unidentified video cannot merge two known releases',
      (tester) async {
    final first = version('nightsong05', '(Official Music Video)',
        video: true, release: null);
    await show(tester, previews: [first, audio, release]);
    expect(displayedIds(tester), [first.videoId, release.videoId]);
    expect(catalog.counted, 2);
  });

  testWidgets('a verified alternate video leaves room for the 50th recording',
      (tester) async {
    final spares = singles(49);
    catalog.editorial = [
      audio,
      spares.first,
      video,
      release,
      live,
      ...spares.skip(1)
    ];
    await show(tester);
    expect(find.text('50 songs'), findsOneWidget);
    expect(displayedIds(tester), [
      audio.videoId,
      spares.first.videoId,
      release.videoId,
      live.videoId,
      ...spares.skip(1).take(46).map((song) => song.videoId),
    ]);
    expect(catalog.inspected,
        catalog.editorial.take(51).map((song) => song.videoId));
    expect(catalog.attempts, isEmpty);
    expect(catalog.visibleRows, lessThan(10 * musicGenreCollectionLimit));
  });

  for (final chart in [true, false]) {
    testWidgets(
        'renewed metadata displaces a playable mix with a spare (chart: $chart)',
        (tester) async {
      final rows = singles(51);
      if (chart) {
        catalog.chartFailure = MusicChartIncomplete(rows);
      } else {
        catalog.editorial = rows;
      }
      catalog.probe = true;
      final policy =
          MusicRecommendationPlayability.forProfile(db, db.profileId);
      void recordPlayable() {
        final route = BackendPlayback(_server);
        for (final track in rows) {
          policy.recordPlayback(
              track.toVideo(), route, MusicPlayabilityOutcome.played);
        }
      }

      recordPlayable();
      await show(tester);
      expect(displayedIds(tester), rows.take(50).map((song) => song.videoId));
      expect(api.probes, 0);
      // Refresh the opening evidence while the cached publisher list is
      // still mounted. A later successful decode does not make a mix a song.
      musicHistoryPrivacyRevision.value++;
      final cached = rows.first.toVideo();
      api.metadata = cached.copyWith(
          title: 'House Mix 2026 - DJ Set', lengthSeconds: 7200);
      await policy.filter([cached], toVideo: (song) => song, discovery: true);
      expect(api.probes, 1);
      recordPlayable();
      expect(policy.isCollectionUpload(cached), isTrue);
      expect(policy.isKnownPlayable(cached), isTrue);
      await tester.pumpAndSettle();
      expect(find.text('50 songs'), findsOneWidget);
      expect(displayedIds(tester), rows.skip(1).map((song) => song.videoId));
      expect(catalog.attempts, isEmpty);
    });
  }

  testWidgets('only verified individual recordings count toward 50 genre slots',
      (tester) async {
    final rows = [
      for (var i = 0; i < 54; i++)
        MusicTrack(
            videoId: 'slot${i.toString().padLeft(7, '0')}',
            title: i == 0 ? 'House Mix 2026 - DJ Set' : 'Single $i',
            artists: ['Artist $i'],
            durationSeconds: i == 0 ? 7200 : 191,
            isListed: true),
    ];
    catalog.chartFailure = MusicChartIncomplete(rows.take(50).toList());
    catalog.editorial = rows.skip(49).toList();
    catalog.unavailable.add(rows[1].videoId);
    await show(tester);
    expect(find.text('50 songs'), findsOneWidget);
    expect(find.text('Single 2'), findsOneWidget);
    expect(find.text('Single 1'), findsNothing);
    expect(catalog.inspected, rows.skip(1).take(51).map((e) => e.videoId));
    expect(catalog.attempts, isEmpty);
    expect(catalog.visibleRows, lessThan(10 * musicGenreCollectionLimit),
        reason: 'Do not refilter all prior songs for every opening check.');
  });

  testWidgets('an interrupted second playlist page keeps verified songs',
      (tester) async {
    catalog.editorial = const [_song];
    catalog.nextPageError = InvidiousServiceError('Busy', statusCode: 429);
    await show(tester);
    expect(find.text('Song'), findsOneWidget);
    expect(retry, findsOneWidget);
    expect(find.textContaining('too many requests'), findsOneWidget);
    expect(catalog.attempts, isEmpty);
    catalog.nextPageError = const MusicPlaylistAccessChanged();
    await tester.tap(retry);
    await tester.pumpAndSettle();
    expect(find.text('Song'), findsNothing);
    expect(find.textContaining('too many requests'), findsNothing);
    expect(catalog.attempts, isEmpty);
  });

  for (final (label, failure) in [
    (
      'server error',
      InvidiousServiceError('Playlist unavailable', statusCode: 500)
    ),
    ('timeout', TimeoutException('Slow optional playlist')),
    ('temporary outage', InvidiousServiceError('Try again', statusCode: 503)),
  ]) {
    testWidgets(
        'an isolated chart $label falls through to verified editorial songs',
        (tester) async {
      catalog.chartFailure = failure;
      catalog.editorial = singles(50);
      await show(tester);
      expect(catalog.playlistReads, 1);
      expect(catalog.attempts, isEmpty);
      expect(catalog.inspected, hasLength(50));
      expect(find.text('Single 0'), findsOneWidget);
      expect(find.text('Could not load this section.'), findsNothing);
      expect(retry, findsNothing);
    });
  }

  testWidgets(
      'a slow second editorial page preserves checked rows and continues the genre search',
      (tester) async {
    catalog.editorial = const [_song];
    catalog.nextPageError = TimeoutException('Slow optional page');
    await show(tester);
    expect(catalog.completed, 1);
    expect(catalog.counted, 1);
    expect(find.text('Song'), findsOneWidget);
    expect(find.text('Could not load this section.'), findsNothing);
  });

  for (final (label, failure) in [
    ('access', InvidiousServiceError('Forbidden', statusCode: 403)),
    ('invalid scope', InvidiousServiceError('Invalid scope', statusCode: 500)),
    (
      'gateway',
      InvidiousServiceError('Gateway', statusCode: 503, isGatewayResponse: true)
    ),
    (
      'HTML',
      InvidiousServiceError('Gateway', statusCode: 500, responseWasHtml: true)
    ),
    (
      'invalid delay',
      InvidiousServiceError('Wait', statusCode: 503, retryAfterIsInvalid: true)
    ),
    ('rate limit', InvidiousServiceError('Busy', statusCode: 429)),
  ]) {
    testWidgets('an optional playlist $label failure stops genre fallback',
        (tester) async {
      catalog.chartFailure = failure;
      await show(tester);
      await tester.pump(const Duration(minutes: 1));
      expect(catalog.playlistReads, 0);
      expect(catalog.attempts, isEmpty);
      expect(retry, findsOneWidget);
    });
  }

  testWidgets('a missing genre playlist still permits instance search',
      (tester) async {
    catalog.chartFailure = InvidiousServiceError('Missing', statusCode: 404);
    await show(tester);
    expect(catalog.completed, 1);
    expect(catalog.invalidations, 0);
  });

  testWidgets('a missing later page retains approved rows for search fallback',
      (tester) async {
    catalog.editorial = const [_song];
    catalog.nextPageError = InvidiousServiceError('Missing', statusCode: 404);
    await show(tester);
    expect(catalog.completed, 1);
    expect(catalog.counted, 1);
    expect(find.text('Song'), findsOneWidget);
    expect(retry, findsNothing);
  });

  testWidgets('the single scheduled retry waits for a covered genre to return',
      (tester) async {
    catalog.failure = const MusicCatalogConnectionFailure('Offline');
    await show(tester);
    await show(tester, visible: false);
    await tester.pump(const Duration(seconds: 20));
    expect(catalog.attempts, hasLength(1));
    catalog.failure = null;
    await show(tester);
    expect(catalog.attempts, hasLength(2));
    expect(catalog.completed, 1);
    expect(retry, findsNothing);
  });

  testWidgets('verified previews stay ahead of editorial spares',
      (tester) async {
    catalog.editorial = [
      for (var i = 0; i < 55; i++)
        MusicTrack(
            videoId: 'fill${i.toString().padLeft(7, '0')}',
            title: 'Spare $i',
            durationSeconds: 193,
            isListed: true),
    ];
    await show(tester, previews: const [_song]);
    expect(find.text('50 songs'), findsOneWidget);
    expect(find.text(_song.title), findsOneWidget);
    expect(catalog.attempts, isEmpty);
  });

  testWidgets('pagination counts the same previews and spares as the list',
      (tester) async {
    catalog.editorial = const [
      _song,
      MusicTrack(
          videoId: 'opqrstuvwxy',
          title: 'Extra',
          durationSeconds: 197,
          isListed: true),
    ];
    await show(tester, previews: const [_song]);
    expect(find.text('2 songs'), findsOneWidget);
    expect(catalog.counted, 2);
  });

  testWidgets('a filtered chart slot fills from the editorial playlist',
      (tester) async {
    final tracks = [
      for (var i = 0; i < 55; i++)
        MusicTrack(
            videoId: 'fill${i.toString().padLeft(7, '0')}',
            title: 'Song $i',
            durationSeconds: 193,
            isListed: true),
    ];
    catalog.chartFailure = MusicChartIncomplete(tracks.take(49).toList());
    catalog.editorial = tracks.skip(48).toList();
    await show(tester);
    expect(find.text('50 songs'), findsOneWidget);
    expect(catalog.playlistReads, 1);
    expect(catalog.attempts, isEmpty);
  });

  testWidgets('a revoked genre playlist clears its chart without searching',
      (tester) async {
    catalog.chartFailure = const MusicPlaylistAccessChanged();
    await show(tester);
    expect(catalog.attempts, isEmpty);
    expect(catalog.invalidations, 1);
    expect(catalog.playlistReads, 0);
  });

  testWidgets('a genre playlist cooldown cannot trigger the fallback search',
      (tester) async {
    catalog.chartFailure = InvidiousServiceError('Unavailable',
        statusCode: 404, retryAfter: const Duration(seconds: 20));
    await show(tester);
    expect(catalog.attempts, isEmpty);
    expect(tester.widget<TextButton>(retry).onPressed, isNull);
    await tester.pump(const Duration(seconds: 21));
    expect(catalog.attempts, isEmpty);
    expect(catalog.playlistReads, 0);
  });

  testWidgets('repeated metadata 500s pause only the selected genre',
      (tester) async {
    catalog.probe = true;
    catalog.editorial = singles(50);
    api.status = 500;
    final policy = MusicRecommendationPlayability.forProfile(db, db.profileId);
    final route = policy.routeFailureRevision;
    await show(tester);
    // Two lanes can have one more lookup outstanding when the third fails.
    expect(api.probes, inInclusiveRange(3, 4));
    expect(catalog.attempts, isEmpty);
    expect(tester.widget<TextButton>(retry).onPressed, isNull);
    final first = api.probes;
    await tester.pump(const Duration(seconds: 16));
    await tester.pumpAndSettle();
    expect(api.probes - first, inInclusiveRange(3, 4));
    final resumed = api.probes;
    await tester.pump(const Duration(minutes: 1));
    expect(api.probes, resumed);
    expect(tester.widget<TextButton>(retry).onPressed, isNotNull);
    expect(policy.routeFailureRevision, route);
  });

  for (final wait in [
    const Duration(seconds: 1),
    const Duration(seconds: 15)
  ]) {
    testWidgets(
        'consecutive metadata timeouts pause and resume the genre once ($wait)',
        (tester) async {
      await NetworkProxy.instance
          .initialize(saved: '{"enabled":true}', configureNative: false);
      catalog.probe = true;
      catalog.editorial = singles(50);
      final policy =
          MusicRecommendationPlayability.forProfile(db, db.profileId);
      final route = policy.routeFailureRevision;
      api.onProbe = (_) async {
        await Future<void>.delayed(wait);
        throw TimeoutException('Metadata timed out');
      };
      final step =
          wait < const Duration(seconds: 5) ? wait : const Duration(seconds: 5);
      Future<void> finishThree() async {
        for (var i = 0; i < 3; i++) {
          await tester.pump(step);
          await tester.pumpAndSettle();
        }
      }

      await show(tester);
      await finishThree();
      expect(api.probes, 3);
      expect(tester.widget<TextButton>(retry).onPressed, isNull);
      await tester.pump(MusicRecommendationPlayability.unknownLifetime);
      await tester.pumpAndSettle();
      await finishThree();
      expect(api.probes, 6);
      expect(catalog.attempts, isEmpty);
      expect(policy.routeFailureRevision, route);
      await tester.pump(const Duration(minutes: 1));
      await tester.pumpAndSettle();
      expect(api.probes, 6);
      expect(tester.widget<TextButton>(retry).onPressed, isNotNull);
      await tester.tap(retry);
      await tester.pumpAndSettle();
      expect(api.probes, 7);
      await tester.pumpWidget(const SizedBox());
      await tester.pump(wait);
      await tester.pump(const Duration(seconds: 5));
    });
  }

  testWidgets('only consecutive ordinary metadata 500s pause a genre',
      (tester) async {
    catalog.probe = true;
    final rows = singles(9);
    catalog.chartFailure = MusicChartIncomplete(rows);
    api.status = 500;
    api.onProbe = (index) async {
      if (index == 3) {
        throw InvidiousServiceError('Missing',
            statusCode: 500, errorCode: 'This video is unavailable');
      }
      if (index == 6) {
        throw InvidiousServiceError('HTML',
            statusCode: 500, responseWasHtml: true);
      }
      if (index == 9) {
        throw InvidiousServiceError('Gateway',
            statusCode: 500, isGatewayResponse: true);
      }
    };
    await show(tester);
    expect(api.probes, 10);
    expect(catalog.completed, 1);
    expect(retry, findsNothing);
    final policy = MusicRecommendationPlayability.forProfile(db, db.profileId);
    final route = BackendPlayback(_server);
    expect(policy.preferenceFor(rows[2].toVideo(), route),
        MusicPlayabilityPreference.rejected);
    expect(policy.preferenceFor(rows.last.toVideo(), route),
        MusicPlayabilityPreference.unknown);
  });

  for (final denial in [
    for (final status in [401, 403])
      InvidiousServiceError('HTML', statusCode: status, responseWasHtml: true),
    for (final status in [500, 503])
      InvidiousServiceError('Denied',
          statusCode: status, errorCode: 'Invalid scope'),
  ]) {
    testWidgets(
        'metadata ${denial.errorCode ?? 'HTML'} ${denial.statusCode} stops the genre until manual retry',
        (tester) async {
      catalog.probe = true;
      catalog.editorial = singles(8);
      api.onProbe = (_) async => throw denial;
      await show(tester);
      final probes = api.probes;
      expect(
          probes,
          inInclusiveRange(
              1, MusicRecommendationPlayability.maximumConcurrent));
      expect(tester.widget<TextButton>(retry).onPressed, isNotNull);
      await tester.pump(const Duration(minutes: 1));
      await tester.pumpAndSettle();
      expect(api.probes, probes);
      expect(catalog.attempts, isEmpty);
    });
  }

  testWidgets('a pending denial overrides repeated metadata 500s',
      (tester) async {
    catalog.probe = true;
    catalog.editorial = singles(8);
    api.status = 500;
    final denial = Completer<void>();
    api.onProbe = (index) async {
      if (index == 3) {
        await denial.future;
        throw InvidiousServiceError('Denied', statusCode: 403);
      }
    };
    try {
      await show(tester);
      expect(api.probes, 4);
      expect(retry, findsNothing);
    } finally {
      denial.complete();
    }
    await tester.pumpAndSettle();
    expect(tester.widget<TextButton>(retry).onPressed, isNotNull);
    await tester.pump(const Duration(minutes: 1));
    await tester.pumpAndSettle();
    expect(api.probes, 4);
  });

  testWidgets('editorial metadata denial overrides a sibling 503',
      (tester) async {
    catalog.probe = true;
    catalog.editorial = singles(8);
    final unavailable = Completer<void>();
    final denied = Completer<void>();
    api.onProbe = (index) => index == 1 ? unavailable.future : denied.future;
    await show(tester);
    expect(api.probes, 2);
    unavailable.completeError(InvidiousServiceError('Busy', statusCode: 503));
    await tester.pumpAndSettle();
    denied.completeError(InvidiousServiceError('Denied', statusCode: 403));
    await tester.pumpAndSettle();
    expect(tester.widget<TextButton>(retry).onPressed, isNotNull);
    await tester.pump(const Duration(minutes: 1));
    await tester.pumpAndSettle();
    expect(api.probes, 2);
  });

  testWidgets('a transient probe preserves its slot for exactly one retry',
      (tester) async {
    catalog.probe = true;
    await show(tester);
    expect(api.probes, 1);
    expect(catalog.completed, 0);
    await tester.pump(const Duration(seconds: 16));
    await tester.pumpAndSettle();
    expect(catalog.attempts, hasLength(2));
    expect(catalog.attempts.last, same(catalog.attempts.first));
    expect(api.probes, 2);
    expect(catalog.completed, 0);
    await tester.pump(const Duration(minutes: 1));
    expect(catalog.attempts, hasLength(2));
    expect(retry, findsOneWidget);
  });

  testWidgets('a valid instance cooldown resumes only after the stated delay',
      (tester) async {
    catalog.failure = InvidiousServiceError('Busy',
        statusCode: 429, retryAfter: const Duration(seconds: 5));
    await show(tester);
    expect(tester.widget<TextButton>(retry).onPressed, isNull);
    catalog.failure = null;
    await tester.pump(const Duration(seconds: 4));
    expect(catalog.attempts, hasLength(1));
    await tester.pump(const Duration(seconds: 1));
    await tester.pumpAndSettle();
    expect(catalog.completed, 1);
    expect(retry, findsNothing);
  });

  testWidgets(
      'a metadata rate limit explains the stop and retains verified rows',
      (tester) async {
    final rows = singles(50);
    catalog.probe = true;
    catalog.editorial = rows;
    final policy = MusicRecommendationPlayability.forProfile(db, db.profileId);
    final route = BackendPlayback(_server);
    for (final track in rows.take(41)) {
      policy.recordPlayback(
          track.toVideo(), route, MusicPlayabilityOutcome.played);
    }
    api.status = 429;
    await show(tester);
    expect(displayedIds(tester), rows.take(41).map((r) => r.videoId));
    expect(find.textContaining('too many requests'), findsOneWidget);
    final calls = api.probes;
    expect(calls,
        inInclusiveRange(1, MusicRecommendationPlayability.maximumConcurrent));
    await tester.pump(const Duration(minutes: 1));
    await tester.pumpAndSettle();
    expect(api.probes, calls);
    expect(catalog.attempts, isEmpty);
    expect(tester.widget<TextButton>(retry).onPressed, isNotNull);

    // A later permission error must not inherit the rate-limit explanation.
    api.status = 403;
    await tester.tap(retry);
    await tester.pumpAndSettle();
    expect(api.probes, greaterThan(calls));
    expect(find.textContaining('too many requests'), findsNothing);
    expect(displayedIds(tester), rows.take(41).map((r) => r.videoId));
  });

  for (final (name, error, limited) in [
    ('native rate limit', const NerdVpnAccessRequired('rateLimited'), true),
    ('native refusal', const NerdVpnAccessRequired('denied'), false),
    ('unavailable gateway', const GatewayTransportUnavailable(), false),
  ]) {
    for (final opening in [false, true]) {
      testWidgets(
          '$name requires manual retry in genre loading (opening=$opening)',
          (tester) async {
        if (opening) {
          catalog.probe = true;
          api.onProbe = (_) async => throw error;
        } else {
          catalog.failure = error;
        }
        await show(tester);
        expect(find.textContaining('too many requests'),
            limited ? findsOneWidget : findsNothing);
        await tester.pump(const Duration(minutes: 1));
        await tester.pumpAndSettle();
        expect(catalog.attempts, hasLength(1));
        expect(api.probes, opening ? 1 : 0);
        expect(tester.widget<TextButton>(retry).onPressed, isNotNull);
      });
    }
  }

  testWidgets('incomplete genre details explain why checking stopped',
      (tester) async {
    catalog.failure = MusicDiscoveryIncomplete();
    await show(tester);
    expect(find.textContaining('incomplete song details'), findsOneWidget);
    expect(tester.widget<TextButton>(retry).onPressed, isNotNull);
    catalog.failure = null;
    await tester.tap(retry);
    await tester.pumpAndSettle();
    expect(catalog.completed, 1);
    expect(find.textContaining('incomplete song details'), findsNothing);
  });

  testWidgets('a denied probe waits for Retry and rechecks the same song',
      (tester) async {
    api.status = 403;
    catalog.probe = true;
    await show(tester);
    expect(api.probes, 1);
    expect(catalog.completed, 0);
    // Retry before the normal 15-second inconclusive evidence expiry.
    await tester.tap(retry);
    await tester.pumpAndSettle();
    expect(api.probes, 2);
    expect(catalog.completed, 0);
    await tester.pump(const Duration(minutes: 1));
    expect(catalog.attempts, hasLength(2));
  });

  testWidgets('a hidden genre does not retry a connection failure',
      (tester) async {
    catalog.failure = const MusicCatalogConnectionFailure('Offline');
    await show(tester);
    await show(tester, visible: false);
    await tester.pump(const Duration(minutes: 1));
    expect(catalog.attempts, hasLength(1));
  });

  for (final (name, error) in [
    ('bare rate limit', InvidiousServiceError('Busy', statusCode: 429)),
    (
      'access denial',
      InvidiousServiceError('Denied',
          statusCode: 403, retryAfter: const Duration(seconds: 5))
    ),
    (
      'invalid delay',
      InvidiousServiceError('Invalid',
          statusCode: 503, retryAfterIsInvalid: true)
    ),
    ('cancellation', const HttpRequestCancelled()),
  ]) {
    testWidgets('$name requires manual retry', (tester) async {
      catalog.failure = error;
      await show(tester);
      await tester.pump(const Duration(minutes: 1));
      expect(catalog.attempts, hasLength(1));
      catalog.failure = null;
      await tester.tap(retry);
      await tester.pumpAndSettle();
      expect(catalog.completed, 1);
    });
  }

  const editorialId = 'RDCLAK5uy_mv1P2oVguxLCIDXavV-jcDG1lQyukfSpo';
  List<String> serveEditorialPage(List<MusicTrack> rows) {
    final listing = {
      'type': 'playlist',
      'playlistId': editorialId,
      'title': 'Jazz Essentials',
      'author': 'YouTube Music',
      'authorId': youtubeMusicPublisher,
      'videoCount': rows.length,
      'isListed': true,
    };
    final calls = <String>[];
    final client = MockClient((request) async {
      final path = request.url.path;
      calls.add(request.url.queryParameters['type'] ?? path);
      final body = switch (path) {
        '/api/v1/playlists/$editorialId' => {
            ...listing,
            'videos': [
              for (final (index, song) in rows.indexed)
                {
                  'type': 'video',
                  'index': index,
                  'videoId': song.videoId,
                  'title': song.title,
                  'author': song.isArtTrack
                      ? '${song.artists.single} - Topic'
                      : song.artists.single,
                  if (song.isArtTrack) ...{
                    'authorId': 'UC0123456789012345678901',
                    'genre': 'Music',
                    'description': 'Provided to YouTube by Test label\n\n'
                        '${song.title} · ${song.artists.single}\n\n'
                        'Test album\n\n℗ Test label\n\nAuto-generated by YouTube.',
                  },
                  'lengthSeconds': song.durationSeconds,
                },
            ],
          },
        '/api/v1/search'
            when request.url.queryParameters['type'] == 'playlist' =>
          [listing],
        _ => [],
      };
      return http.Response.bytes(utf8.encode(jsonEncode(body)), 200,
          request: request, headers: {'content-type': 'application/json'});
    });
    addTearDown(client.close);
    musicCatalogService =
        InvidiousMusicCatalogService(api: Service(httpClient: client));
    return calls;
  }

  List<String> serveSearchPage(List<MusicTrack> tracks,
      {Future<int> Function(String)? detailStatus,
      int? pageSize,
      Future<void> Function()? beforeNextPage}) {
    final rows = {
      for (final track in tracks)
        track.videoId: {
          'type': 'video',
          'videoId': track.videoId,
          'title': track.title,
          'author': '${track.artists.single} - Topic',
          'authorId': 'UC0123456789012345678901',
          'genre': 'Music',
          'lengthSeconds': track.durationSeconds,
          'description': 'Provided to YouTube by Test label\n\n'
              '${track.title} · ${track.artists.single}\n\n'
              'Test album\n\n℗ Test label\n\nAuto-generated by YouTube.',
        },
    };
    final calls = <String>[];
    final client = MockClient((request) async {
      final query = request.url.queryParameters;
      final key = query['type'] ?? request.url.pathSegments.last;
      calls.add(key);
      if (key == 'video' && query['page'] == '2' && beforeNextPage != null) {
        await beforeNextPage!();
        beforeNextPage = null;
      }
      final size = pageSize ?? rows.length;
      final body = key == 'video'
          ? rows.values
              .skip((int.parse(query['page']!) - 1) * size)
              .take(size)
              .toList()
          : rows[key] ?? [];
      final status =
          rows.containsKey(key) ? await detailStatus?.call(key) ?? 200 : 200;
      return http.Response.bytes(
          utf8.encode(jsonEncode(status == 200 ? body : {'error': 'Denied'})),
          status,
          request: request,
          headers: {'content-type': 'application/json'});
    });
    addTearDown(client.close);
    musicCatalogService =
        InvidiousMusicCatalogService(api: Service(httpClient: client));
    return calls;
  }

  for (final search in [false, true]) {
    testWidgets(
        'genre ${search ? 'search' : 'playlists'} keeps the Play all prefix '
        'through 50 verified songs', (tester) async {
      final rows = singles(51);
      if (search) {
        serveSearchPage(rows);
      } else {
        catalog.chartFailure =
            MusicChartIncomplete([rows.first, audio, rows[1], video]);
        catalog.editorial = rows.skip(2).toList();
      }
      catalog.unavailable.add(rows.first.videoId);
      final reads = <String>[];
      final client = MockClient((request) async {
        final id = request.url.pathSegments.last;
        reads.add(id);
        return http.Response(
            '{"videoId":"$id","title":"Song","isListed":true,'
            '"adaptiveFormats":[{"itag":140,"type":"audio/mp4",'
            '"url":"/videoplayback?id=$id"}]}',
            200,
            request: request);
      });
      var now = DateTime.utc(2026);
      service = Service(httpClient: client, now: () => now);
      catalog.onProbe = (id) async {
        await service.getDiscoveryVideoMetadata(id, serverOverride: _server);
      };
      try {
        await show(tester, requirePlayable: true);
        final displayed = displayedIds(tester).toList();
        expect(displayed, hasLength(50));
        expect(displayed.take(4), [
          if (!search) audio.videoId,
          ...rows.skip(1).take(search ? 4 : 3).map((song) => song.videoId),
        ]);
        expect(reads, unorderedEquals(catalog.inspected));
        now = now.add(const Duration(seconds: 14));
        final tap = VideoLoadObserver(
            isCurrent: () => true, onRetry: () {}, usePreparedMusic: true);
        for (final id in displayed.take(4)) {
          final song = await service.getMusicVideo(id, loadObserver: tap);
          expect(song.adaptiveFormats!.single.url, '/videoplayback?id=$id');
        }
        expect(reads, unorderedEquals(catalog.inspected));
      } finally {
        service.clearSessionCaches();
        client.close();
        await tester.pump(const Duration(minutes: 1));
      }
    });
  }

  testWidgets('genre search skips playback probes for hidden songs',
      (tester) async {
    final rows = singles(51);
    serveSearchPage(rows);
    final hidden = rows.first.videoId;
    await show(tester,
        requirePlayable: true,
        visibleTracks: (songs) =>
            songs.where((song) => song.videoId != hidden).toList());
    final visible = rows.skip(1).map((song) => song.videoId);
    expect(displayedIds(tester), visible);
    expect(catalog.inspected, unorderedEquals(visible));
    await tester.pump(const Duration(minutes: 1));
  });

  testWidgets('genre search reuses verified previews with matching listings',
      (tester) async {
    final rows = singles(50);
    final calls = serveSearchPage(rows);
    final previews = await musicCatalogService.getGenreSongs('jazz');
    final warm = previews.map((song) => song.videoId).toSet();
    expect(warm, isNotEmpty);
    calls.clear();
    await show(tester, previews: previews, requirePlayable: true);
    final ids = rows.map((song) => song.videoId).toSet();
    expect(displayedIds(tester), unorderedEquals(ids));
    expect(catalog.inspected, unorderedEquals(ids));
    expect(calls.where(ids.contains), unorderedEquals(ids.difference(warm)));
    await tester.pump(const Duration(minutes: 1));
  });

  testWidgets('a reopened genre reuses proven matching songs on later pages',
      (tester) async {
    final rows = singles(8);
    serveSearchPage(rows);
    final recent = await musicCatalogService.getGenreSongs('jazz');
    expect(recent.length, greaterThan(2));
    catalog.probe = true;
    final policy = MusicRecommendationPlayability.installForTesting(db,
        primary: _server, preflight: (video, _, current) async => current());
    await policy.filter(recent, toVideo: (song) => song.toVideo());
    final calls = serveSearchPage(rows, pageSize: 2);
    await show(tester, recent: recent, requirePlayable: true);
    final ids = rows.map((song) => song.videoId).toSet();
    expect(displayedIds(tester), unorderedEquals(ids));
    expect(
        calls.where(ids.contains),
        unorderedEquals(
            ids.difference(recent.map((row) => row.videoId).toSet())));
    await tester.pump(const Duration(minutes: 1));
  });

  testWidgets('genre search refreshes filtered or mismatched preview metadata',
      (tester) async {
    final rows = singles(2);
    final calls = serveSearchPage(rows);
    final previews = await musicCatalogService.getGenreSongs('jazz');
    final filtered = previews.first;
    final other = previews.last;
    final changed = MusicTrack(
        videoId: other.videoId,
        title: other.title,
        artists: other.artists,
        uploaderName: other.uploaderName,
        uploaderChannelId: 'UCbbbbbbbbbbbbbbbbbbbbbb',
        durationSeconds: other.durationSeconds,
        isArtTrack: other.isArtTrack,
        isListed: true);
    calls.clear();
    await show(tester,
        previews: [filtered, changed],
        requirePlayable: true,
        visibleTracks: (songs) =>
            songs.where((song) => song != filtered).toList());
    final ids = rows.map((song) => song.videoId);
    expect(calls.where(ids.contains), unorderedEquals(ids));
    expect(displayedIds(tester), ids);
    await tester.pump(const Duration(minutes: 1));
  });

  for (final expired in [false, true]) {
    testWidgets(
        'genre search rechecks an ${expired ? 'expired' : 'unverified'} preview',
        (tester) async {
      final calls = serveSearchPage(singles(1));
      final previews = await musicCatalogService.getGenreSongs('jazz');
      final song = previews.single;
      catalog.probe = true;
      final policy = MusicRecommendationPlayability.installForTesting(db,
          primary: _server, clock: tester.binding.clock.now,
          preflight: (video, _, current) async {
        catalog.inspected.add(video.videoId);
        return current();
      });
      if (expired) {
        await policy.filter(previews, toVideo: (track) => track.toVideo());
        expect(policy.isKnownPlayable(song.toVideo()), isTrue);
        await tester.pump(const Duration(minutes: 9));
      }
      expect(policy.isKnownPlayable(song.toVideo()), isFalse);
      catalog.inspected.clear();
      calls.clear();
      await show(tester,
          previews: previews, verifyPreviews: false, requirePlayable: true);
      expect(calls.where((key) => key == song.videoId), hasLength(1));
      expect(catalog.inspected, [song.videoId]);
      expect(displayedIds(tester), [song.videoId]);
      await tester.pump(const Duration(minutes: 1));
    });
  }

  testWidgets('search fallback resumes a timed out admission from its details',
      (tester) async {
    await NetworkProxy.instance
        .initialize(saved: '{"enabled":true}', configureNative: false);
    final rows = singles(8);
    final ids = rows.map((song) => song.videoId).toList();
    final calls = serveSearchPage(rows);
    catalog.probe = true;
    final policy = MusicRecommendationPlayability.installForTesting(db,
        primary: _server, preflight: null, clock: tester.binding.clock.now);
    api.onProbe = (_) async => throw TimeoutException('Metadata timed out');
    await show(tester);
    expect(api.probeIds, ids.take(3), reason: '$calls');
    expect(tester.widget<TextButton>(retry).onPressed, isNull);
    await tester.pump(MusicRecommendationPlayability.unknownLifetime);
    await tester.pumpAndSettle();
    expect(api.probeIds, [...ids.take(3), ...ids.take(3)]);
    expect(calls.where(ids.contains), ids.take(3));
    expect(calls.where((key) => key == 'video'), hasLength(1));
    await tester.pump(const Duration(minutes: 1));
    await tester.pumpAndSettle();
    expect(api.probes, 6);
    expect(tester.widget<TextButton>(retry).onPressed, isNotNull);
    for (final track in rows) {
      policy.recordPlayback(track.toVideo(), BackendPlayback(_server),
          MusicPlayabilityOutcome.played);
    }
    await tester.tap(retry);
    await tester.pumpAndSettle();
    expect(displayedIds(tester), ids);
    await tester.pump(const Duration(minutes: 1));
    expect(calls.where(ids.contains), ids);
    expect(api.probes, 6);
  });

  testWidgets('search restores every timed out song when all 50 recover',
      (tester) async {
    await NetworkProxy.instance
        .initialize(saved: '{"enabled":true}', configureNative: false);
    final rows = singles(50);
    final ids = rows.map((song) => song.videoId).toList();
    final calls = serveSearchPage(rows);
    catalog.probe = true;
    final policy = MusicRecommendationPlayability.installForTesting(db,
        primary: _server, preflight: null, clock: tester.binding.clock.now);
    api.onProbe = (_) async => throw TimeoutException('Metadata timed out');
    await show(tester);
    expect(api.probeIds, ids.take(3));
    expect(tester.widget<TextButton>(retry).onPressed, isNull);
    for (final track in rows) {
      policy.recordPlayback(track.toVideo(), BackendPlayback(_server),
          MusicPlayabilityOutcome.played);
    }
    await tester.pump(MusicRecommendationPlayability.unknownLifetime);
    await tester.pumpAndSettle();
    expect(displayedIds(tester), ids);
    expect(calls.where(ids.contains), ids);
    expect(calls.where((key) => key == 'video'), hasLength(1));
    expect(api.probes, 3);
    await tester.pump(const Duration(minutes: 1));
  });

  testWidgets('playable search results interrupt the metadata failure streak',
      (tester) async {
    await NetworkProxy.instance
        .initialize(saved: '{"enabled":true}', configureNative: false);
    final rows = singles(8);
    final warm = [rows[2], rows[5]];
    serveSearchPage(rows);
    catalog.probe = true;
    final policy = MusicRecommendationPlayability.forProfile(db, db.profileId);
    for (final track in warm) {
      policy.recordPlayback(track.toVideo(), BackendPlayback(_server),
          MusicPlayabilityOutcome.played);
    }
    api.onProbe = (_) async => throw TimeoutException('Metadata timed out');
    await show(tester);
    expect(displayedIds(tester), warm.map((song) => song.videoId));
    expect(retry, findsNothing);
    expect(api.probes, 6);
    await tester.pump(const Duration(minutes: 1));
  });

  MusicRecommendationPlayability timedProbes(WidgetTester tester) {
    catalog.probe = true;
    return MusicRecommendationPlayability.installForTesting(db,
        primary: _server, preflight: null, clock: tester.binding.clock.now);
  }

  for (final recovered in [false, true]) {
    testWidgets(
        'a 49-song genre revisits only its timed out row once (recovered: $recovered)',
        (tester) async {
      final rows = singles(50);
      final calls = serveSearchPage(rows);
      final policy = timedProbes(tester);
      final route = BackendPlayback(_server);
      final stalled = rows[1];
      final warm = rows.where((song) => song != stalled);
      for (final song in warm) {
        policy.recordPlayback(
            song.toVideo(), route, MusicPlayabilityOutcome.played);
      }
      api.onProbe = (_) async => throw TimeoutException('Metadata timed out');
      await show(tester, requirePlayable: true);
      expect(displayedIds(tester), warm.map((song) => song.videoId));
      expect(retry, findsNothing);
      expect(api.probeIds, [stalled.videoId]);
      final originalCalls = calls.toList();
      await tester.pump(MusicRecommendationPlayability.unknownLifetime ~/ 2);
      expect(api.probes, 1);
      if (recovered) {
        policy.recordPlayback(
            stalled.toVideo(), route, MusicPlayabilityOutcome.played);
      } else {
        await show(tester, visible: false, requirePlayable: true);
      }
      await tester.pump(MusicRecommendationPlayability.unknownLifetime);
      await tester.pumpAndSettle();
      if (!recovered) {
        expect(api.probes, 1);
        await show(tester, requirePlayable: true);
      }
      expect(displayedIds(tester),
          (recovered ? rows : warm).map((song) => song.videoId));
      expect(api.probes, recovered ? 1 : 2);
      await tester.pump(const Duration(minutes: 1));
      await tester.pumpAndSettle();
      expect(api.probes, recovered ? 1 : 2);
      expect(calls, originalCalls);
    });
  }

  for (final count in [3, 51]) {
    testWidgets('a completed genre with $count candidates stays idle',
        (tester) async {
      final rows = singles(count);
      final calls = serveSearchPage(rows);
      final policy = timedProbes(tester);
      final short = count < 50;
      final warm = short ? rows : rows.skip(1);
      for (final song in warm) {
        policy.recordPlayback(song.toVideo(), BackendPlayback(_server),
            MusicPlayabilityOutcome.played);
      }
      api.onProbe = (_) async => throw TimeoutException('Metadata timed out');
      await show(tester, requirePlayable: true);
      expect(displayedIds(tester), warm.map((song) => song.videoId));
      final originalCalls = calls.toList();
      await tester.pump(const Duration(minutes: 1));
      await tester.pumpAndSettle();
      expect(api.probeIds, [if (!short) rows.first.videoId]);
      expect(calls, originalCalls);
    });
  }

  for (final (denied, duringSearch) in [
    (false, false),
    (true, false),
    (true, true)
  ]) {
    testWidgets(
        'an isolated metadata timeout respects other shelves (denied: $denied, during search: $duringSearch)',
        (tester) async {
      final rows = singles(2);
      final policy = timedProbes(tester);
      Future<void> checkOtherShelf(MusicTrack song) async {
        await policy
            .filter([song], discovery: true, toVideo: (song) => song.toVideo());
      }

      Future<void> denyOtherShelf() async {
        api.onProbe = (_) async => throw InvidiousServiceError('Denied',
            statusCode: 403,
            retryAfter: duringSearch ? const Duration(seconds: 5) : null);
        await checkOtherShelf(rows.last);
      }

      final calls = serveSearchPage([rows.first],
          beforeNextPage: duringSearch ? denyOtherShelf : null);
      api.onProbe = (_) async => throw TimeoutException('Metadata timed out');
      if (!denied) await checkOtherShelf(rows.first);
      await show(tester, requirePlayable: true);
      expect(api.probeIds,
          [rows.first.videoId, if (duringSearch) rows.last.videoId]);
      if (duringSearch) {
        expect(tester.widget<TextButton>(retry).onPressed, isNull);
      }
      if (denied && !duringSearch) await denyOtherShelf();
      await tester.pump(MusicRecommendationPlayability.unknownLifetime);
      await tester.pumpAndSettle();
      expect(api.probeIds,
          [rows.first.videoId, (denied ? rows.last : rows.first).videoId]);
      expect(retry, denied ? findsOneWidget : findsNothing);
      if (denied) expect(tester.widget<TextButton>(retry).onPressed, isNotNull);
      await tester.pump(const Duration(minutes: 1));
      await tester.pumpAndSettle();
      expect(api.probes, 2);
      if (duringSearch) {
        expect(calls.where((key) => key == 'video'), hasLength(2));
      }
    });
  }

  testWidgets('losing an admitted song cannot bypass a pending route refusal',
      (tester) async {
    final rows = singles(3);
    serveSearchPage(rows.take(2).toList());
    final policy = timedProbes(tester);
    final first = rows.first.toVideo();
    final route = BackendPlayback(_server);
    policy.recordPlayback(first, route, MusicPlayabilityOutcome.played);
    api.onProbe = (_) async => throw TimeoutException('Metadata timed out');
    await show(tester, requirePlayable: true);
    expect(displayedIds(tester), [rows.first.videoId]);
    api.onProbe =
        (_) async => throw InvidiousServiceError('Denied', statusCode: 403);
    await policy.filter([rows.last],
        discovery: true, toVideo: (song) => song.toVideo());
    policy.recordPlayback(first, route, MusicPlayabilityOutcome.decoderFailure);
    await tester.pumpAndSettle();
    await tester.pump(const Duration(minutes: 1));
    await tester.pumpAndSettle();
    expect(api.probeIds, [rows[1].videoId, rows.last.videoId]);
    expect(tester.widget<TextButton>(retry).onPressed, isNotNull);
  });

  testWidgets('an isolated metadata retry leaves other inconclusive rows alone',
      (tester) async {
    final rows = singles(2);
    serveSearchPage(rows);
    timedProbes(tester);
    api.onProbe = (index) async {
      if (api.probeIds[index - 1] == rows.first.videoId) {
        throw const FormatException('Malformed detail');
      }
      throw TimeoutException('Metadata timed out');
    };
    await show(tester, requirePlayable: true);
    final previous = api.probes;
    expect(previous, 2);
    await tester.pump(MusicRecommendationPlayability.unknownLifetime);
    await tester.pumpAndSettle();
    expect(api.probeIds.skip(previous), [rows.last.videoId]);
    await tester.pump(const Duration(minutes: 1));
    await tester.pumpAndSettle();
    expect(api.probes, previous + 1);
  });

  testWidgets(
      'an isolated metadata retry renews expired songs after a hidden visit',
      (tester) async {
    final rows = singles(2);
    final calls = serveSearchPage(rows);
    final policy = timedProbes(tester);
    void confirmFirst() => policy.recordPlayback(rows.first.toVideo(),
        BackendPlayback(_server), MusicPlayabilityOutcome.played);
    confirmFirst();
    api.onProbe = (index) async {
      if (api.probeIds[index - 1] == rows.first.videoId) confirmFirst();
      throw TimeoutException('Metadata timed out');
    };
    await show(tester, requirePlayable: true);
    expect(displayedIds(tester), [rows.first.videoId]);
    final originalCalls = calls.toList();
    await show(tester, visible: false, requirePlayable: true);
    await tester.pump(const Duration(hours: 7));
    await tester.pumpAndSettle();
    expect(api.probeIds, [rows.last.videoId]);
    expect(policy.isKnownPlayable(rows.first.toVideo()), isFalse);
    await show(tester, requirePlayable: true);
    expect(api.probeIds,
        [rows.last.videoId, rows.first.videoId, rows.last.videoId]);
    expect(displayedIds(tester), [rows.first.videoId]);
    await tester.pump(const Duration(minutes: 1));
    await tester.pumpAndSettle();
    expect(api.probes, 3);
    expect(calls, originalCalls);
  });

  testWidgets(
      'an isolated metadata deadline shared with another shelf retries once',
      (tester) async {
    final rows = singles(1);
    serveSearchPage(rows);
    final policy = timedProbes(tester);
    final pending = Completer<void>();
    api.onProbe = (index) async {
      if (index == 1) await pending.future;
      throw TimeoutException('Metadata timed out');
    };
    await show(tester, requirePlayable: true);
    expect(api.probes, 1);
    final joined =
        policy.filter(rows, discovery: true, toVideo: (song) => song.toVideo());
    await tester.pump();
    await tester.pump(const Duration(seconds: 5));
    pending.complete();
    await tester.pumpAndSettle();
    expect(await joined, isEmpty);
    expect(policy.remainingMetadataBackoff(rows.single.toVideo()), isNull);
    expect(api.probes, 1);
    await tester.pump(MusicRecommendationPlayability.unknownLifetime);
    await tester.pumpAndSettle();
    expect(api.probes, 2);
    await tester.pump(const Duration(minutes: 1));
    await tester.pumpAndSettle();
    expect(api.probes, 2);
  });

  for (final recovered in [0, 9]) {
    testWidgets(
        'recovered search spare $recovered fills the collection before more retries',
        (tester) async {
      await NetworkProxy.instance
          .initialize(saved: '{"enabled":true}', configureNative: false);
      final rows = singles(54);
      final spares = {rows[0], rows[3], rows[6], rows[9]};
      final calls = serveSearchPage(rows);
      catalog.probe = true;
      final policy = MusicRecommendationPlayability.installForTesting(db,
          primary: _server, preflight: null, clock: tester.binding.clock.now);
      final route = BackendPlayback(_server);
      for (final song in rows.where((song) => !spares.contains(song))) {
        policy.recordPlayback(
            song.toVideo(), route, MusicPlayabilityOutcome.played);
      }
      api.onProbe = (_) async => throw TimeoutException('Metadata timed out');
      await show(tester, requirePlayable: true);
      expect(displayedIds(tester), hasLength(50));
      expect(api.probeIds, spares.map((song) => song.videoId));
      await tester.pump(MusicRecommendationPlayability.unknownLifetime);
      policy.recordPlayback(
          rows[recovered].toVideo(), route, MusicPlayabilityOutcome.played);
      policy.recordPlayback(
          rows.last.toVideo(), route, MusicPlayabilityOutcome.decoderFailure);
      await tester.pumpAndSettle();
      expect(
          displayedIds(tester),
          rows
              .where((song) =>
                  song == rows[recovered] ||
                  !spares.contains(song) && song != rows.last)
              .map((song) => song.videoId));
      expect(api.probes, 4);
      expect(calls.where((key) => key == 'video'), hasLength(1));
      await tester.pump(const Duration(minutes: 1));
    });
  }

  testWidgets('an early manual retry retains a cached inconclusive opening',
      (tester) async {
    await NetworkProxy.instance
        .initialize(saved: '{"enabled":true}', configureNative: false);
    final rows = singles(50);
    var denied = true;
    final calls = serveSearchPage(rows,
        detailStatus: (id) async =>
            denied && id == rows[1].videoId ? 403 : 200);
    catalog.probe = true;
    final policy = MusicRecommendationPlayability.installForTesting(db,
        primary: _server, preflight: null, clock: tester.binding.clock.now);
    api.onProbe = (_) async => throw TimeoutException('Metadata timed out');
    await show(tester, requirePlayable: true);
    expect(api.probeIds, [rows.first.videoId]);
    await tester.tap(retry);
    await tester.pumpAndSettle();
    expect(api.probes, 1);
    denied = false;
    for (final track in rows) {
      policy.recordPlayback(track.toVideo(), BackendPlayback(_server),
          MusicPlayabilityOutcome.played);
    }
    await tester.tap(retry);
    await tester.pumpAndSettle();
    expect(displayedIds(tester), rows.map((track) => track.videoId));
    expect(calls.where((key) => key == rows.first.videoId), hasLength(1));
    expect(api.probes, 1);
    await tester.pump(const Duration(minutes: 1));
  });

  testWidgets('expired search proofs retain each inconclusive admission',
      (tester) async {
    final rows = singles(50);
    final calls = serveSearchPage(rows);
    catalog.probe = true;
    var now = DateTime.utc(2026);
    final policy = MusicRecommendationPlayability.installForTesting(db,
        primary: _server, preflight: null, clock: () => now);
    final route = BackendPlayback(_server);
    void confirmAll() {
      for (final song in rows) {
        policy.recordPlayback(
            song.toVideo(), route, MusicPlayabilityOutcome.played);
      }
    }

    confirmAll();
    api.onProbe = (_) async => throw TimeoutException('Metadata timed out');
    await show(tester, requirePlayable: true);
    final ids = rows.map((song) => song.videoId);
    expect(displayedIds(tester), ids);
    now = now.add(const Duration(hours: 7));
    policy.recordPlayback(
        _song.toVideo(), route, MusicPlayabilityOutcome.played);
    await tester.pumpAndSettle();
    expect(api.probes, inInclusiveRange(3, 4));
    expect(tester.widget<TextButton>(retry).onPressed, isNull);
    confirmAll();
    await tester.pump(MusicRecommendationPlayability.unknownLifetime);
    await tester.pumpAndSettle();
    expect(displayedIds(tester), ids);
    expect(calls.where(ids.contains), ids);
    await tester.pump(const Duration(minutes: 1));
  });

  testWidgets('a pending search detail denial overrides admission timeouts',
      (tester) async {
    final rows = singles(8);
    final denied = Completer<int>();
    final calls = serveSearchPage(rows,
        detailStatus: (id) async =>
            id == rows[1].videoId ? await denied.future : 200);
    catalog.probe = true;
    api.onProbe = (_) async => throw TimeoutException('Metadata timed out');
    try {
      await show(tester);
      expect(api.probes, 3, reason: '$calls');
      expect(retry, findsNothing);
    } finally {
      denied.complete(403);
    }
    await tester.pumpAndSettle();
    expect(tester.widget<TextButton>(retry).onPressed, isNotNull);
    await tester.pump(const Duration(minutes: 1));
    await tester.pumpAndSettle();
    expect(api.probes, 3);
    expect(calls.where((key) => key == rows[1].videoId), hasLength(1));
  });

  testWidgets('a failed search scope retires its outstanding playability probe',
      (tester) async {
    final rows = singles(4);
    final detail = Completer<int>();
    final opening = Completer<void>();
    serveSearchPage(rows,
        detailStatus: (id) async =>
            id == rows.first.videoId ? await detail.future : 200);
    catalog.probe = true;
    api.onProbe = (_) => opening.future;
    final policy = MusicRecommendationPlayability.forProfile(db, db.profileId);
    await show(tester);
    expect(api.probes, 1);
    detail.complete(403);
    await tester.pumpAndSettle();
    expect(tester.widget<TextButton>(retry).onPressed, isNotNull);
    final revision = policy.routeFailureRevision;
    opening.complete();
    await tester.pumpAndSettle();
    expect(policy.routeFailureRevision, revision);
    await tester.pump(const Duration(minutes: 1));
    expect(api.probes, 1);
  });

  testWidgets('a completed search detail refusal overrides a sibling 503',
      (tester) async {
    final rows = singles(4);
    final unavailable = Completer<int>();
    final denied = Completer<int>();
    final calls = serveSearchPage(rows,
        detailStatus: (id) =>
            id == rows.first.videoId ? unavailable.future : denied.future);
    await show(tester);
    unavailable.complete(503);
    await tester.pumpAndSettle();
    denied.complete(403);
    await tester.pumpAndSettle();
    expect(tester.widget<TextButton>(retry).onPressed, isNotNull);
    await tester.pump(const Duration(minutes: 1));
    await tester.pumpAndSettle();
    expect(calls.where((key) => key == rows.first.videoId), hasLength(1));
  });

  testWidgets('search counts recordings beyond the first 100 uploads',
      (tester) async {
    final rows = [
      for (var i = 0; i < 102; i++)
        MusicTrack(
            videoId: 'searchid${i.toString().padLeft(3, '0')}',
            title: 'Single ${i < 100 ? i % 49 : i}',
            artists: const ['Test artist'],
            isListed: true,
            durationSeconds: 191),
    ];
    final calls = serveSearchPage(rows);
    final recommendations = RecommendationService.forProfile(db, db.profileId);
    addTearDown(recommendations.dispose);
    expect(recommendations.eligibleMusic(rows), hasLength(100));
    await show(tester,
        requirePlayable: true,
        visibleTracks: (songs) =>
            MusicGenreCollection.visibleSongs(recommendations, songs));
    expect(displayedIds(tester), [
      ...rows.take(49).map((song) => song.videoId),
      rows[100].videoId,
    ]);
    await tester.pump(const Duration(minutes: 1));
    expect(calls.where((key) => key == 'video'), hasLength(1));
    expect(catalog.inspected, rows.take(101).map((song) => song.videoId));
  });

  testWidgets('editorial admissions reach past the recommendation window',
      (tester) async {
    await NetworkProxy.instance
        .initialize(saved: '{"enabled":true}', configureNative: false);
    final rows = [
      ...singles(100),
      const MusicTrack(
          videoId: 'lasttrack01',
          title: 'Last track',
          artists: ['Last artist'],
          durationSeconds: 194),
      const MusicTrack(
          videoId: 'hiddensong1',
          title: 'Hidden',
          artists: ['Hidden artist'],
          durationSeconds: 208),
      const MusicTrack(
          videoId: 'lastspare01',
          title: 'Spare',
          artists: ['Another artist'],
          durationSeconds: 205),
    ];
    final calls = serveEditorialPage(rows);
    final recommendations = RecommendationService.forProfile(db, db.profileId);
    addTearDown(recommendations.dispose);
    catalog.probe = true;
    final policy = MusicRecommendationPlayability.installForTesting(db,
        primary: _server, preflight: null, clock: tester.binding.clock.now);
    final playable = [for (var i = 2; i <= 100; i += 2) rows[i]];
    for (final song in playable) {
      policy.recordPlayback(song.toVideo(), BackendPlayback(_server),
          MusicPlayabilityOutcome.played);
    }
    api.onProbe = (_) async => throw TimeoutException('Metadata timed out');
    await show(tester,
        requirePlayable: true,
        visibleTracks: (songs) => MusicGenreCollection.visibleSongs(
            recommendations,
            policy
                .discoveryCandidates(songs,
                    previewOn: _server, toVideo: (song) => song.toVideo())
                .where((song) => song.videoId != 'hiddensong1')));
    expect(displayedIds(tester), playable.map((song) => song.videoId));
    expect(api.probes, 51);
    policy.recordPlayback(rows.last.toVideo(), BackendPlayback(_server),
        MusicPlayabilityOutcome.played);
    policy.recordPlayback(playable.first.toVideo(), BackendPlayback(_server),
        MusicPlayabilityOutcome.decoderFailure);
    await tester.pumpAndSettle();
    expect(displayedIds(tester), [
      ...playable.skip(1).map((song) => song.videoId),
      rows.last.videoId,
    ]);
    expect(api.probes, 51);
    expect(calls, ['playlist', '/api/v1/playlists/$editorialId']);
  });

  testWidgets('editorial replay retries both openings interrupted by startup',
      (tester) async {
    final rows = singles(50);
    final calls = serveEditorialPage(rows);
    final pending = Completer<void>();
    catalog.onProbe = (_) => pending.future;
    await show(tester);
    final ids = rows.map((song) => song.videoId);
    expect(catalog.inspected, ids.take(2), reason: '$calls');
    final owner = Object();
    final request = Object();
    MusicStartupPriority.begin(owner, request);
    try {
      pending.complete();
      await tester.pump();
    } finally {
      MusicStartupPriority.end(owner, request);
    }
    await tester.pumpAndSettle();
    expect(displayedIds(tester), ids);
    expect(catalog.inspected, [...ids.take(2), ...ids]);
    expect(calls, [
      'playlist',
      '/api/v1/playlists/$editorialId',
      'playlist',
      '/api/v1/playlists/$editorialId',
    ]);
  });

  for (final status in [403, 503]) {
    testWidgets('a full genre respects a sibling HTTP $status on refill',
        (tester) async {
      final rows = singles(52);
      final calls = serveEditorialPage(rows.take(51).toList());
      final policy = timedProbes(tester);
      final route = BackendPlayback(_server);
      void confirm(MusicTrack song) => policy.recordPlayback(
          song.toVideo(), route, MusicPlayabilityOutcome.played);
      rows.take(50).forEach(confirm);
      await show(tester, requirePlayable: true);
      expect(displayedIds(tester), rows.take(50).map((song) => song.videoId));
      expect(api.probes, 0);

      api.onProbe = (_) async =>
          throw InvidiousServiceError('Unavailable', statusCode: status);
      await policy.filter([rows.last],
          discovery: true, toVideo: (song) => song.toVideo());
      api.onProbe = (_) async => confirm(rows[50]);
      policy.recordPlayback(
          rows.first.toVideo(), route, MusicPlayabilityOutcome.decoderFailure);
      await tester.pumpAndSettle();
      expect(api.probeIds, [rows.last.videoId]);
      expect(displayedIds(tester),
          rows.skip(1).take(49).map((song) => song.videoId));

      await tester.pump(const Duration(minutes: 1));
      await tester.pumpAndSettle();
      if (status == 403) {
        expect(api.probeIds, [rows.last.videoId]);
        await tester.tap(retry);
        await tester.pumpAndSettle();
      }
      expect(api.probeIds, [rows.last.videoId, rows[50].videoId]);
      expect(displayedIds(tester),
          rows.skip(1).take(50).map((song) => song.videoId));
      expect(retry, findsNothing);
      expect(calls, ['playlist', '/api/v1/playlists/$editorialId']);
    });
  }

  testWidgets('decoder failure uses a spare from the same editorial page',
      (tester) async {
    final rows = singles(51);
    final calls = serveEditorialPage(rows);
    final ids = rows.map((song) => song.videoId);
    await show(tester);
    expect(displayedIds(tester), ids.take(50));
    expect(catalog.inspected, ids.take(50));

    final policy = MusicRecommendationPlayability.forProfile(db, db.profileId);
    policy.recordPlayback(rows.first.toVideo(), BackendPlayback(_server),
        MusicPlayabilityOutcome.decoderFailure);
    await tester.pumpAndSettle();
    expect(displayedIds(tester), ids.skip(1));
    expect(catalog.inspected, ids);
    expect(calls, ['playlist', '/api/v1/playlists/$editorialId']);
  });

  MusicTrack artTrack(String id) => MusicTrack(
      videoId: id,
      title: 'Album track',
      artists: const ['Test artist'],
      durationSeconds: 190,
      isArtTrack: true,
      isListed: true);

  for (final distinctSpare in [false, true]) {
    testWidgets(
        'decoder failure uses a second upload only after distinct spares '
        '(distinct spare: $distinctSpare)', (tester) async {
      final rows = singles(52);
      final primary = artTrack(rows.first.videoId);
      final alternate = artTrack(rows[50].videoId);
      final calls = serveEditorialPage([
        primary,
        alternate,
        ...rows.skip(1).take(49),
        if (distinctSpare) rows.last,
      ]);
      final initial = rows.take(50).map((song) => song.videoId);
      await show(tester);
      expect(displayedIds(tester), initial);
      expect(catalog.inspected, initial);

      final policy =
          MusicRecommendationPlayability.forProfile(db, db.profileId);
      policy.recordPlayback(primary.toVideo(), BackendPlayback(_server),
          MusicPlayabilityOutcome.decoderFailure);
      await tester.pumpAndSettle();
      final spare = distinctSpare ? rows.last.videoId : alternate.videoId;
      expect(displayedIds(tester), [...initial.skip(1), spare]);
      expect(catalog.inspected, [...initial, spare]);
      expect(calls, ['playlist', '/api/v1/playlists/$editorialId']);
    });
  }

  test('distinct and alternate uploads share the same spare window', () async {
    final rows = singles(99);
    final calls = serveEditorialPage([
      artTrack(rows.first.videoId),
      artTrack('alternate01'),
      artTrack('alternate02'),
      ...rows.skip(1),
    ]);
    final retained = await musicCatalogService.getEditorialGenreSongs('jazz',
        isCurrent: () => true,
        retainPageSpares: true,
        hasEnoughRecordings: (songs) async => songs.length >= 50);
    expect(retained.map((song) => song.videoId),
        [...rows.map((song) => song.videoId), 'alternate01']);
    expect(calls, ['playlist', '/api/v1/playlists/$editorialId']);
  });

  test('editorial spares stay within one window without another admission',
      () async {
    final rows = singles(100);
    final calls = serveEditorialPage([
      ...rows.take(50),
      rows.first,
      const MusicTrack(
          videoId: 'collection1',
          title: 'Full Album',
          artists: ['Artist'],
          durationSeconds: 310),
      ...rows.skip(50),
      const MusicTrack(
          videoId: 'lastspare01',
          title: 'Another song',
          artists: ['Another artist'],
          durationSeconds: 205),
    ]);
    final offers = <int>[];
    final snapshots = <int>[];
    final retained = await musicCatalogService.getEditorialGenreSongs('jazz',
        isCurrent: () => true,
        retainPageSpares: true,
        onPartialResults: (songs) => snapshots.add(songs.length),
        hasEnoughRecordings: (songs) async {
          offers.add(songs.length);
          return songs.length >= 50;
        });
    expect(offers, [50]);
    expect(snapshots, [50]);
    expect(
        retained.map((song) => song.videoId), rows.map((song) => song.videoId));
    expect(calls, ['playlist', '/api/v1/playlists/$editorialId']);
  });
}
