import 'dart:async';
import 'dart:convert';

import 'package:clipious/app/states/app.dart';
import 'package:clipious/globals.dart';
import 'package:clipious/home/models/db/home_layout.dart';
import 'package:clipious/l10n/generated/app_localizations.dart';
import 'package:clipious/music/models/music_track.dart';
import 'package:clipious/music/services/music_catalog_service.dart';
import 'package:clipious/music/services/music_recommendation_playability.dart';
import 'package:clipious/music/views/components/playlist_export_import.dart';
import 'package:clipious/network/http_request_cancellation.dart';
import 'package:clipious/network/nerdvpn_access.dart';
import 'package:clipious/network/network_proxy.dart';
import 'package:clipious/player/models/playback_instance_fallback.dart';
import 'package:clipious/service.dart';
import 'package:clipious/settings/models/db/server.dart';
import 'package:clipious/settings/models/errors/invidious_service_error.dart';
import 'package:clipious/utils/sembast_sqflite_database.dart';
import 'package:clipious/videos/models/video.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_bloc/flutter_bloc.dart';
import 'package:flutter_test/flutter_test.dart';

const _server = Server(url: 'https://music.fixture.invalid', inUse: true);

class _App extends Cubit<AppState> implements AppCubit {
  _App() : super(AppState(0, _server, HomeLayout(), profileId: db.profileId));

  void changeSession() =>
      emit(state.copyWith(sessionRevision: state.sessionRevision + 1));

  @override
  dynamic noSuchMethod(Invocation invocation) => throw UnimplementedError();
}

class _Catalog extends MusicCatalogService {
  final queries = <String>[];
  Future<void> Function(String)? beforeSearch;

  @override
  Future<List<MusicTrack>> searchChartRecordingCandidates(
      String query, bool Function() isCurrent,
      {MusicChartSearchPage? listings,
      required bool Function(MusicTrack) isPlausible}) async {
    queries.add(query);
    await beforeSearch?.call(query);
    final title = query.split(' ').first;
    return [
      MusicTrack(
        videoId: title.padRight(11, '0'),
        title: title,
        artists: const ['Artist'],
        albumTitle: 'Record',
        durationSeconds: 195,
        isArtTrack: true,
        isListed: true,
      )
    ];
  }
}

class _BlockedProbe extends Service {
  int probes = 0;

  @override
  Future<Video> getMusicRecommendationMetadata(String videoId,
      {required Server serverOverride,
      required bool Function() isCurrent}) async {
    probes++;
    throw InvidiousServiceError('Blocked',
        statusCode: 429, retryAfter: const Duration(seconds: 8));
  }
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  const channel = MethodChannel('videre/files');
  final messenger =
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
  late _Catalog catalog;
  late MusicCatalogService previousCatalog;
  late Service previousService;
  late _BlockedProbe api;

  setUp(() async {
    db = await SembastSqfDb.createInMemory();
    await NetworkProxy.instance.initialize(saved: '{}', configureNative: false);
    await db.upsertServer(_server);
    previousCatalog = musicCatalogService;
    previousService = service;
    musicCatalogService = catalog = _Catalog();
    service = api = _BlockedProbe();
    messenger.setMockMethodCallHandler(channel, (call) async {
      expect(call.method, 'openPlaylistExport');
      return jsonEncode({
        'playlists': [
          {
            'name': 'Fixture',
            'items': [
              for (final title in ['Alpha', 'Bravo', 'Charlie'])
                {
                  'track': {
                    'trackName': title,
                    'artistName': 'Artist',
                    'albumName': 'Record',
                    'durationMs': 195000,
                  }
                },
            ]
          },
        ]
      });
    });
  });

  tearDown(() async {
    messenger.setMockMethodCallHandler(channel, null);
    musicCatalogService = previousCatalog;
    service = previousService;
    await db.close();
  });

  Future<void> start(WidgetTester tester,
      {bool blockProbe = false,
      MusicRecommendationPreflight? preflight}) async {
    if (!blockProbe) {
      MusicRecommendationPlayability.installForTesting(db,
          preflight: preflight ?? (_, __, ___) async => true);
    }
    await tester.pumpWidget(BlocProvider<AppCubit>(
      create: (_) => _App(),
      child: MaterialApp(
        localizationsDelegates: AppLocalizations.localizationsDelegates,
        supportedLocales: AppLocalizations.supportedLocales,
        home: Scaffold(
          body: Builder(
            builder: (context) => TextButton(
              onPressed: () => showPlaylistExportImport(context),
              child: const Text('Open import'),
            ),
          ),
        ),
      ),
    ));
    await tester.tap(find.text('Open import'));
    await tester.pumpAndSettle();
    await tester.runAsync(() => tester.tap(find.text('Choose export file')));
    final findMatches = find.text('Find matches');
    for (var i = 0; i < 200 && findMatches.evaluate().isEmpty; i++) {
      await tester.runAsync(
          () => Future<void>.delayed(const Duration(milliseconds: 10)));
      await tester.pump();
    }
    await tester.ensureVisible(findMatches);
    await tester.pumpAndSettle();
    await tester.tap(findMatches);
    await tester.pump();
  }

  testWidgets('import pauses on 429 and retries only the unfinished rows',
      (tester) async {
    catalog.beforeSearch = (query) async {
      if (query == 'Bravo Artist') {
        throw InvidiousServiceError('Blocked',
            statusCode: 429, retryAfter: const Duration(seconds: 8));
      }
    };
    await start(tester);
    expect(catalog.queries, ['Alpha Artist', 'Bravo Artist']);
    expect(find.text('Checked 1 of 3 tracks'), findsOneWidget);
    expect(find.textContaining('8 seconds'), findsOneWidget);
    final retry = find.text('Retry');
    await tester.tap(retry);
    await tester.pump(const Duration(seconds: 9));
    expect(catalog.queries, hasLength(2));
    catalog.beforeSearch = null;
    await tester.tap(retry);
    await tester.pumpAndSettle();
    expect(catalog.queries,
        ['Alpha Artist', 'Bravo Artist', 'Bravo Artist', 'Charlie Artist']);
    expect(find.textContaining('3 matched'), findsOneWidget);
    await tester.tap(find.text('Save playlist'));
    await tester.pumpAndSettle();
    final saved =
        api.getLocalPlaylists().singleWhere((list) => list.title == 'Fixture');
    expect(saved.videos.map((video) => video.videoId),
        ['Alpha000000', 'Bravo000000', 'Charlie0000']);
  });

  testWidgets('an access failure interrupts matching until explicit retry',
      (tester) async {
    catalog.beforeSearch = (_) async =>
        throw InvidiousServiceError('Unauthorized', statusCode: 401);
    await start(tester);
    await tester.pump(const Duration(minutes: 1));
    expect(catalog.queries, ['Alpha Artist']);
    expect(find.textContaining('requires authorization'), findsOneWidget);
    expect(find.text('Checked 0 of 3 tracks'), findsOneWidget);
    catalog.beforeSearch = null;
    await tester.tap(find.text('Retry'));
    await tester.pumpAndSettle();
    expect(find.textContaining('3 matched'), findsOneWidget);
  });

  final locals = lookupAppLocalizations(const Locale('en'));
  for (final (failure, advice) in [
    (
      InvidiousServiceError('private detail',
          statusCode: 401,
          isGatewayResponse: true,
          errorCode: 'credentials_required'),
      locals.instanceProbeNerdVpnKeyRejected
    ),
    (
      InvidiousServiceError('private detail',
          statusCode: 403, isGatewayResponse: true, errorCode: 'access_denied'),
      locals.nerdVpnAccessDenied
    ),
    (const NerdVpnAccessRequired('proxyRequired'), locals.nerdVpnProxyRequired),
    (const NerdVpnAccessRequired('unknown'), locals.nerdVpnAccessUnavailable),
    (
      InvidiousServiceError('private detail',
          statusCode: 403, errorCode: 'access_denied'),
      locals.instanceForbiddenHelp
    ),
    (
      InvidiousServiceError('private detail',
          statusCode: 503, retryAfterIsInvalid: true),
      locals.instanceRateLimitedHelp
    ),
    (
      InvidiousServiceError('private detail',
          statusCode: 403,
          isGatewayResponse: true,
          errorCode: 'access_denied',
          retryAfter: const Duration(milliseconds: 2500)),
      locals.instanceRetryAfterHelp(3)
    ),
  ]) {
    testWidgets(
        'import explains the access failure without probe text ($advice)',
        (tester) async {
      catalog.beforeSearch = (_) async => throw failure;
      await start(tester);
      expect(catalog.queries, ['Alpha Artist']);
      expect(find.text(advice), findsOneWidget);
      expect(find.textContaining('private detail'), findsNothing);
      await tester.tap(find.byType(CloseButton));
      await tester.pumpAndSettle();
    });
  }

  testWidgets('a route refusal during preflight stops the next catalog query',
      (tester) async {
    await start(tester, blockProbe: true);
    expect(api.probes, 1);
    expect(catalog.queries, ['Alpha Artist']);
    expect(find.textContaining('8 seconds'), findsOneWidget);
    await tester.tap(find.byType(CloseButton));
    await tester.pumpAndSettle();
  });

  testWidgets('a gateway 429 allows fresh manual retry but never auto-retries',
      (tester) async {
    catalog.beforeSearch = (_) async => throw InvidiousServiceError('Blocked',
        statusCode: 429,
        isGatewayResponse: true,
        retryAfter: const Duration(seconds: 120));
    await start(tester);
    await tester.pump(const Duration(seconds: 3));
    expect(catalog.queries, ['Alpha Artist']);
    expect(find.textContaining('120 seconds'), findsOneWidget);
    catalog.beforeSearch = null;
    await tester.tap(find.text('Retry'));
    await tester.pumpAndSettle();
    expect(find.textContaining('3 matched'), findsOneWidget);
  });

  testWidgets(
      'a single-row retry respects server delay and preserves the other matches',
      (tester) async {
    catalog.beforeSearch = (query) async {
      if (query == 'Bravo Artist') throw const FormatException();
    };
    await start(tester);
    expect(find.textContaining('2 matched'), findsOneWidget);
    final menu = find.descendant(
        of: find.widgetWithText(ListTile, 'Bravo'),
        matching: find.byType(PopupMenuButton<VoidCallback>));
    Future<void> retry() async {
      await tester.ensureVisible(menu);
      await tester.tap(menu);
      await tester.pumpAndSettle();
      await tester.tap(find.text('Retry'));
      await tester.pumpAndSettle();
    }

    catalog.beforeSearch = (_) async => throw InvidiousServiceError('Busy',
        statusCode: 503, retryAfter: const Duration(seconds: 8));
    await retry();
    expect(find.textContaining('2 matched'), findsOneWidget);
    await tester.ensureVisible(menu);
    await tester.tap(menu);
    await tester.pumpAndSettle();
    final retryItem = find.widgetWithText(PopupMenuItem<VoidCallback>, 'Retry');
    expect(
        tester.widget<PopupMenuItem<VoidCallback>>(retryItem).enabled, isFalse);
    await tester.tap(find.text('Skip'));
    await tester.pumpAndSettle();
    expect(find.textContaining('1 skipped'), findsOneWidget);
    expect(catalog.queries, hasLength(4));
    await tester.pump(const Duration(seconds: 9));
    catalog.beforeSearch = null;
    await retry();
    expect(find.textContaining('3 matched'), findsOneWidget);
    expect(catalog.queries, [
      'Alpha Artist',
      'Bravo Artist',
      'Charlie Artist',
      'Bravo Artist',
      'Bravo Artist'
    ]);
  });

  for (final shared in [false, true]) {
    testWidgets('close cancels only unshared preflights (shared=$shared)',
        (tester) async {
      final pending = Completer<bool>();
      late Video entry;
      var probes = 0;
      var aborted = false;
      await start(tester, preflight: (video, _, __) {
        probes++;
        entry = video;
        HttpRequestCancellation.current!.onCancel(() => aborted = true);
        return pending.future;
      });
      final proof = MusicRecommendationPlayability.forProfile(db, db.profileId);
      final other = shared
          ? proof
              .pickPreferred([entry], toVideo: (v) => v, isCurrent: () => true)
          : null;
      await tester.pump();
      await tester.tap(find.byType(CloseButton));
      await tester.pump();
      expect(aborted, !shared);
      pending.complete(true);
      await tester.pumpAndSettle();
      if (other != null) expect(await other, entry);
      expect(probes, 1);
      expect(catalog.queries, ['Alpha Artist']);
    });
  }

  for (final exit in ['back', 'close', 'route change', 'session change']) {
    testWidgets('import aborts a pending search on $exit', (tester) async {
      final original = api.getLocalPlaylists();
      final pending = Completer<void>();
      var aborted = false;
      catalog.beforeSearch = (_) {
        HttpRequestCancellation.current?.onCancel(() => aborted = true);
        return pending.future;
      };
      await start(tester);
      expect(catalog.queries, ['Alpha Artist']);
      if (exit == 'back') {
        await tester.binding.handlePopRoute();
      } else if (exit == 'route change') {
        PlaybackInstanceFallback.notifyChanged();
      } else if (exit == 'session change') {
        final context = tester.element(find.byType(CloseButton));
        (context.read<AppCubit>() as _App).changeSession();
        await tester.pumpAndSettle();
      } else {
        await tester.tap(find.byType(CloseButton));
      }
      await tester.pump();
      expect(aborted, isTrue);
      pending.complete();
      await tester.pumpAndSettle();
      expect(api.getLocalPlaylists(), original);
      expect(catalog.queries, ['Alpha Artist']);
      if (exit == 'route change') {
        expect(find.textContaining('Reopen playlist import'), findsOneWidget);
        expect(find.text('Retry'), findsNothing);
      } else {
        expect(find.text('Open import'), findsOneWidget);
      }
    });
  }
}
