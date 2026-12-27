import 'dart:async';

import 'package:clipious/app/states/app.dart';
import 'package:clipious/downloads/models/download_playback_provenance.dart';
import 'package:clipious/downloads/models/downloaded_video.dart';
import 'package:clipious/downloads/services/download_storage.dart';
import 'package:clipious/downloads/services/explicit_music_download.dart';
import 'package:clipious/downloads/states/download_manager.dart';
import 'package:clipious/globals.dart';
import 'package:clipious/home/models/db/home_layout.dart';
import 'package:clipious/l10n/generated/app_localizations.dart';
import 'package:clipious/main.dart' as app_globals;
import 'package:clipious/music/models/on_device_music_entry.dart';
import 'package:clipious/music/services/cached_music.dart';
import 'package:clipious/music/views/components/cached_music_library.dart';
import 'package:clipious/music/views/screens/music_offline.dart';
import 'package:clipious/player/models/music_selection_feedback.dart';
import 'package:clipious/player/states/player.dart';
import 'package:clipious/settings/models/db/server.dart';
import 'package:clipious/utils/sembast_sqflite_database.dart';
import 'package:clipious/videos/models/music_metadata.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_bloc/flutter_bloc.dart';
import 'package:flutter_test/flutter_test.dart';

import '../test_player_cubit.dart';

const _firstAccount = Server(url: 'https://example.test', id: 'first');
const _secondAccount = Server(url: 'https://example.test', id: 'second');
const _cache = MethodChannel('videre/proxy');

class _App extends AppCubit {
  _App() : super(AppState(0, _firstAccount, HomeLayout())) {
    intentDataStreamSubscription = const Stream.empty().listen((_) {});
  }

  @override
  void onReady() {}

  @override
  void initState() {}

  void select(Server? server) => emit(state.copyWith(
        server: server,
        sessionRevision: state.sessionRevision + 1,
      ));
}

class _CountingProvenance implements DownloadPlaybackProvenance {
  int serializations = 0;

  @override
  Map<String, Object?> toJson() {
    serializations++;
    return const {};
  }

  @override
  dynamic noSuchMethod(Invocation invocation) => throw UnimplementedError();
}

class _Storage extends DownloadStorage {
  final proofs = <String, String>{};
  Completer<void>? hold;

  @override
  Future<List<MusicFileProbe>> probeMusicFiles(
      String profileId, Iterable<DownloadedVideo> downloads,
      {bool includeFileDates = false}) async {
    await hold?.future;
    return [
      for (final file in downloads)
        if (proofs[file.videoId] case final proof?)
          (
            download: file,
            uri: 'file:///tmp/\${file.videoId}.flac',
            identity: proof,
            byteLength: 93,
            dateAdded: null,
            dateModified: null,
          ),
    ];
  }
}

class _Downloads extends Cubit<DownloadManagerState>
    implements DownloadManagerCubit {
  _Downloads() : super(const DownloadManagerState());

  @override
  final _Storage storage = _Storage();

  void show(List<DownloadedVideo> files) => emit(state.copyWith(videos: files));

  @override
  dynamic noSuchMethod(Invocation invocation) => throw UnimplementedError();
}

class _Player extends Cubit<PlayerState>
    with TestMusicRowSelection
    implements PlayerCubit {
  _Player() : super(PlayerState.init(null));

  final selections = <({List<String> ids, int index, String proof})>[];

  @override
  bool get ownsAudioDecoder => true;

  @override
  final musicSelectionFailureRevision = ValueNotifier(0);

  @override
  Future<void> close() {
    musicSelectionFailureRevision.dispose();
    return super.close();
  }

  @override
  bool canEnqueueOnDeviceMusic(List<OnDeviceMusicEntry> tracks) => false;

  bool Function()? ownsRequest;

  @override
  Future<void> selectMusicOccurrence(MusicSelectionOccurrence occurrence,
          Future<void> Function(bool Function() current) play,
          {bool Function()? isCurrent,
          bool showOpeningPlayer = false,
          Route<dynamic>? openingRoute}) =>
      super.selectMusicOccurrence(occurrence, (current) {
        ownsRequest = current;
        return play(current);
      },
          isCurrent: isCurrent,
          showOpeningPlayer: showOpeningPlayer,
          openingRoute: openingRoute);

  @override
  Future<void> playCachedMusicSongs(List<CachedMusicSong> songs,
      {required int startIndex,
      required Server server,
      required String queueTitle,
      required bool Function() isCurrent}) async {
    expect(server.accountId, _firstAccount.accountId);
    expect(isCurrent(), isTrue);
    selections.add((
      ids: songs.map((s) => s.videoId).toList(),
      index: startIndex,
      proof: songs[startIndex].rendition
    ));
  }

  @override
  Future<void> playOnDeviceMusic(List<OnDeviceMusicEntry> songs,
      {int startIndex = 0,
      String? queueTitle,
      bool songTap = false,
      bool collectionDetail = false,
      bool retainQueueOrder = false,
      bool Function()? isCurrent}) async {
    expect(isCurrent?.call(), isTrue);
    expect(songTap, isFalse);
    selections.add((
      ids: songs.map((s) => s.download!.videoId).toList(),
      index: startIndex,
      proof: songs[startIndex].downloadFileProof!
    ));
  }

  @override
  dynamic noSuchMethod(Invocation invocation) => throw UnimplementedError();
}

DownloadedVideo _download(String id, String title) => DownloadedVideo(
      videoId: id,
      title: title,
      lengthSeconds: 20,
      quality: 'audio',
      musicMetadata: MusicMetadata(title: title, artist: 'Artist'),
      audioOnly: true,
      downloadComplete: true,
    );

Map<String, Object> _song(String id, String title) => {
      'videoId': id,
      'title': title,
      'artist': 'Artist',
      'lengthSeconds': 93,
      'rendition': 'a' * 64,
    };

void main() {
  late _App app;

  setUp(() async {
    db = await SembastSqfDb.createInMemory();
    app = _App();
    await db.upsertServer(_firstAccount);
    await db.upsertServer(_secondAccount);
  });

  tearDown(() async {
    await app.close();
    await db.close();
  });

  testWidgets('download selection uses file proofs and clears on source change',
      (tester) async {
    final downloads = _Downloads();
    addTearDown(downloads.close);
    final first = _download('firstSong', 'First download');
    final middle = _download('middleSong', 'Untouched download');
    final last = _download('lastSong', 'Last download');
    final firstProof = 'a' * 64;
    downloads.storage.proofs
      ..[first.videoId] = firstProof
      ..[middle.videoId] = 'b' * 64
      ..[last.videoId] = 'c' * 64;
    downloads.show([first, middle, last]);
    await tester.pumpWidget(MultiBlocProvider(
      providers: [
        BlocProvider<AppCubit>.value(value: app),
        BlocProvider<DownloadManagerCubit>.value(value: downloads),
      ],
      child: const MaterialApp(
        localizationsDelegates: AppLocalizations.localizationsDelegates,
        supportedLocales: AppLocalizations.supportedLocales,
        home: OfflineMusicPage(),
      ),
    ));
    await tester.pumpAndSettle();

    Finder tile(DownloadedVideo download, String proof) =>
        find.byKey(ValueKey(musicDownloadFileFingerprint(download, proof)!));
    await tester.longPress(tile(first, firstProof));
    await tester.pumpAndSettle();
    expect(find.text('Play'), findsOneWidget);
    expect(find.text('1 selected'), findsNothing);
    await tester.binding.handlePopRoute();
    await tester.pumpAndSettle();
    await tester.tap(find.descendant(
        of: tile(first, firstProof), matching: find.byTooltip('Select song')));
    await tester.pumpAndSettle();
    await tester.tap(tile(last, 'c' * 64));
    await tester.pumpAndSettle();
    expect(find.text('2 selected'), findsOneWidget);
    expect(tester.widget<ListTile>(tile(middle, 'b' * 64)).selected, isFalse);

    final replacement = first.copyWith(title: 'Replaced file');
    final secondProof = 'd' * 64;
    downloads.storage.proofs[first.videoId] = secondProof;
    downloads.show([replacement, middle, last]);
    await tester.pumpAndSettle();
    expect(tile(first, firstProof), findsNothing);
    expect(tester.widget<ListTile>(tile(replacement, secondProof)).selected,
        isFalse);
    expect(find.text('1 selected'), findsOneWidget);

    app.select(_secondAccount);
    await tester.pumpAndSettle();
    expect(find.text('1 selected'), findsNothing);
    expect(tester.widget<ListTile>(tile(last, 'c' * 64)).selected, isFalse);
  });

  testWidgets(
      'downloads fingerprint each fresh probe once and reject changed selections',
      (tester) async {
    final downloads = _Downloads();
    final player = _Player();
    addTearDown(downloads.close);
    addTearDown(player.close);
    final metadata = _CountingProvenance();
    final rows = [
      for (final title in ['First', 'Middle', 'Last'])
        _download(title, title).copyWith(playbackProvenance: metadata),
    ];
    downloads.storage.proofs
        .addAll({'First': 'a' * 64, 'Middle': 'b' * 64, 'Last': 'c' * 64});
    downloads.show(rows);
    await tester.pumpWidget(MultiBlocProvider(
      providers: [
        BlocProvider<AppCubit>.value(value: app),
        BlocProvider<DownloadManagerCubit>.value(value: downloads),
        BlocProvider<PlayerCubit>.value(value: player),
      ],
      child: const MaterialApp(
        localizationsDelegates: AppLocalizations.localizationsDelegates,
        supportedLocales: AppLocalizations.supportedLocales,
        home: OfflineMusicPage(),
      ),
    ));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Last'));
    await tester.pumpAndSettle();
    expect(player.selections.single.ids, ['First', 'Middle', 'Last']);
    expect(player.selections.single.index, 2);

    Future<void> playSelection() async {
      await tester.tap(find.byTooltip('Select song').last);
      await tester.pumpAndSettle();
      await tester.tap(find.text('First'));
      await tester.pumpAndSettle();
      await tester.tap(find.byTooltip('Actions for selected songs'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('Play'));
      await tester.pumpAndSettle();
    }

    await playSelection();
    expect(player.selections.last.ids, ['First', 'Last']);
    expect(player.selections.last.index, 0);
    expect(player.selections.last.proof, 'a' * 64);
    downloads.storage.proofs['Last'] = 'd' * 64;
    await playSelection();
    expect(player.selections, hasLength(2));
    expect(find.text('Could not start this song.'), findsOneWidget);
    expect(metadata.serializations, rows.length * 4);
  });

  for (final cached in [false, true]) {
    for (final switchAccount in [false, true]) {
      final source = cached ? 'cache' : 'download';
      testWidgets(
          'Back during the $source proof preserves the tap only for its owner (switch=$switchAccount)',
          (tester) async {
        final previousTv = app_globals.isTv;
        app_globals.isTv = true;
        addTearDown(() => app_globals.isTv = previousTv);
        final player = _Player();
        final downloads = _Downloads();
        addTearDown(player.close);
        addTearDown(downloads.close);
        final rows = [_download('one', 'First'), _download('two', 'Second')];
        downloads.storage.proofs.addAll({'one': 'a' * 64, 'two': 'b' * 64});
        downloads.show(rows);
        final probe = Completer<void>();
        var nativeReads = 0;
        final messenger = tester.binding.defaultBinaryMessenger;
        messenger.setMockMethodCallHandler(_cache, (call) async {
          expect(call.method, 'cachedMusicSongs');
          if (++nativeReads > 1) await probe.future;
          return [_song('one', 'First'), _song('two', 'Second')];
        });
        addTearDown(() => messenger.setMockMethodCallHandler(_cache, null));
        await tester.pumpWidget(MultiBlocProvider(
          providers: [
            BlocProvider<AppCubit>.value(value: app),
            BlocProvider<DownloadManagerCubit>.value(value: downloads),
            BlocProvider<PlayerCubit>.value(value: player),
          ],
          child: MaterialApp(
            localizationsDelegates: AppLocalizations.localizationsDelegates,
            supportedLocales: AppLocalizations.supportedLocales,
            home: Builder(
                builder: (context) => Scaffold(
                    body: TextButton(
                        onPressed: () => Navigator.of(context).push<void>(
                            MaterialPageRoute(
                                builder: (_) => const OfflineMusicPage())),
                        child: const Text('Open offline')))),
          ),
        ));
        await tester.tap(find.text('Open offline'));
        await tester.pumpAndSettle();
        if (cached) {
          await tester.tap(find.text('Cached songs'));
          await tester.pumpAndSettle();
        } else {
          downloads.storage.hold = probe;
        }
        await tester.tap(find.text('Second'));
        await tester.pump();
        expect(player.musicSelectionFeedback.value, isNotNull);
        expect(player.selections, isEmpty);
        if (cached) expect(nativeReads, 2);
        await tester.binding.handlePopRoute();
        await tester.pumpAndSettle();
        expect(find.text('Open offline').hitTestable(), findsOneWidget);
        if (switchAccount) app.select(_secondAccount);
        probe.complete();
        await tester.pumpAndSettle();
        if (switchAccount) {
          expect(player.selections, isEmpty);
        } else {
          final selected = player.selections.single;
          expect(selected.ids, ['one', 'two']);
          expect(selected.index, 1);
          expect(selected.proof, (cached ? 'a' : 'b') * 64);
        }
        expect(find.text('Open offline').hitTestable(), findsOneWidget);
        expect(tester.takeException(), isNull);
      }, variant: TargetPlatformVariant.only(TargetPlatform.android));
    }
  }

  testWidgets(
      'a cached song stays submitted while its TV player covers the source',
      (tester) async {
    final oldTv = app_globals.isTv;
    app_globals.isTv = true;
    addTearDown(() => app_globals.isTv = oldTv);
    final player = _Player();
    addTearDown(player.close);
    final messenger = tester.binding.defaultBinaryMessenger;
    messenger.setMockMethodCallHandler(
        _cache, (call) async => [_song('one', 'First')]);
    addTearDown(() => messenger.setMockMethodCallHandler(_cache, null));
    final opening = Completer<void>();
    await tester.pumpWidget(MultiBlocProvider(
      providers: [
        BlocProvider<AppCubit>.value(value: app),
        BlocProvider<PlayerCubit>.value(value: player),
      ],
      child: MaterialApp(
        localizationsDelegates: AppLocalizations.localizationsDelegates,
        supportedLocales: AppLocalizations.supportedLocales,
        home: Scaffold(
            body: Builder(
                builder: (context) => CachedMusicLibrary(
                    active: TickerMode.of(context),
                    server: db.getAccount(_firstAccount.accountId),
                    onPlay: (songs,
                        {required startIndex,
                        required server,
                        required queueTitle}) async {
                      final route = Navigator.of(context).push<void>(
                          MaterialPageRoute(
                              builder: (_) =>
                                  const Scaffold(body: Text('TV player'))));
                      await Future.wait<void>([opening.future, route]);
                    }))),
      ),
    ));
    await tester.pumpAndSettle();
    await tester.tap(find.text('First'));
    await tester.pumpAndSettle();
    expect(find.text('TV player').hitTestable(), findsOneWidget);
    expect(player.ownsRequest!(), isTrue);
    await tester.binding.handlePopRoute();
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 400));
    await tester.pump();
    expect(find.text('First').hitTestable(), findsOneWidget);
    expect(player.ownsRequest!(), isTrue);
    opening.complete();
    await tester.pumpAndSettle();
    expect(find.text('TV player'), findsNothing);
    expect(tester.takeException(), isNull);
  }, variant: TargetPlatformVariant.only(TargetPlatform.android));

  testWidgets('Offline Music shows cached songs for the current account',
      (tester) async {
    final previous = Completer<List<Map<String, Object>>>();
    final accounts = <String>[];
    final messenger = tester.binding.defaultBinaryMessenger;
    messenger.setMockMethodCallHandler(_cache, (call) async {
      expect(call.method, 'cachedMusicSongs');
      expect(call.arguments['profileId'], 'default');
      final account = call.arguments['accountId'] as String;
      accounts.add(account);
      return account == _firstAccount.accountId
          ? await previous.future
          : [_song('current', 'Current cached song')];
    });
    addTearDown(() => messenger.setMockMethodCallHandler(_cache, null));

    await tester.pumpWidget(BlocProvider<AppCubit>.value(
      value: app,
      child: const MaterialApp(
        localizationsDelegates: AppLocalizations.localizationsDelegates,
        supportedLocales: AppLocalizations.supportedLocales,
        home: OfflineMusicPage(),
      ),
    ));
    await tester.pumpAndSettle();
    expect(find.text('No playable songs in this collection.'), findsOneWidget);
    expect(accounts, isEmpty);

    await tester.tap(find.text('Cached songs'));
    await tester.pump();
    expect(accounts, ['first']);
    app.select(_secondAccount);
    await tester.pumpAndSettle();
    previous.complete([_song('previous', 'Previous cached song')]);
    await tester.pumpAndSettle();
    expect(accounts, ['first', 'second']);
    expect(find.text('Current cached song'), findsOneWidget);
    expect(find.text('Previous cached song'), findsNothing);

    app.select(null);
    await tester.pumpAndSettle();
    expect(find.text('Playback cache is unavailable on this device.'),
        findsOneWidget);
    expect(find.text('Current cached song'), findsNothing);
  }, variant: TargetPlatformVariant.only(TargetPlatform.android));
}
