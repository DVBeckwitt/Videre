import 'dart:async';
import 'dart:convert';

import 'package:clipious/app/states/app.dart';
import 'package:clipious/globals.dart';
import 'package:clipious/home/models/db/home_layout.dart';
import 'package:clipious/l10n/generated/app_localizations.dart';
import 'package:clipious/playback_sync/checkpoint.dart';
import 'package:clipious/playback_sync/playback_sync.dart';
import 'package:clipious/player/states/player.dart';
import 'package:clipious/podcasts/models/podcast.dart';
import 'package:clipious/podcasts/services/podcast_directory.dart';
import 'package:clipious/podcasts/services/podcast_downloads.dart';
import 'package:clipious/podcasts/services/podcast_feed_service.dart';
import 'package:clipious/podcasts/services/podcast_library_service.dart';
import 'package:clipious/podcasts/services/podcast_player.dart';
import 'package:clipious/podcasts/services/podcast_progress_store.dart';
import 'package:clipious/podcasts/views/podcast_library.dart';
import 'package:clipious/podcasts/views/podcast_transcript_action.dart';
import 'package:clipious/utils/sembast_sqflite_database.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_bloc/flutter_bloc.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:river_player/river_player.dart';
import 'package:sembast/sembast.dart' hide Finder;

const _episode = PodcastEpisode(
    id: 'aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa',
    title: 'Local episode',
    mediaUrl: 'https://publisher.example/episode.mp3',
    mimeType: 'audio/mpeg',
    durationSeconds: 123);
final _transcriptSources = [
  PodcastTranscriptSource(
    url: Uri.parse('https://publisher.example/transcript.vtt'),
    mimeType: 'text/vtt',
  ),
];
const _feed = PodcastFeed(
    id: 'bbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbb',
    feedUrl: 'https://publisher.example/feed.xml',
    title: 'Local podcast',
    author: 'Publisher',
    episodes: [_episode]);

class _App extends AppCubit {
  _App() : super(AppState(0, null, HomeLayout())) {
    intentDataStreamSubscription = const Stream.empty().listen((_) {});
  }
  @override
  onReady() {}
  @override
  initState() {}
  void changeSession() =>
      emit(state.copyWith(sessionRevision: state.sessionRevision + 1));
}

class _Feeds extends PodcastFeedService {
  final calls = <String>[];
  Future<PodcastFeed> Function() result = () async => _feed;
  Future<PodcastFeed> Function(String)? byLink;
  @override
  Future<PodcastFeed> fetch(String link) {
    calls.add(link);
    return byLink?.call(link) ?? result();
  }
}

class _Downloads extends ChangeNotifier implements PodcastDownloads {
  final _entries = <PodcastDownload>[];
  int entryReads = 0;
  @override
  List<PodcastDownload> get entries {
    entryReads++;
    return _entries;
  }

  void reportProgress(int received) {
    activeId = _episode.id;
    progress[_episode.id] = PodcastDownloadProgress(received, 100);
    notifyListeners();
  }

  @override
  final progress = <String, PodcastDownloadProgress>{};
  @override
  final errors = <String, String>{};
  @override
  String? activeId;
  String? path;
  Future<String?> Function(String)? resolvePath;
  int started = 0;
  @override
  bool hasEpisode(PodcastEpisode episode) => entries.any((entry) =>
      entry.episode.id == episode.id &&
      entry.episode.isVideo == episode.isVideo);
  @override
  Future<String?> localEpisodePath(PodcastEpisode episode) =>
      localPath(episode.id);
  @override
  Future<String?> localPath(String episodeId) async =>
      resolvePath == null ? path : await resolvePath!(episodeId);
  @override
  Future<void> download(PodcastFeed feed, PodcastEpisode episode) async {
    started++;
    entries.add(PodcastDownload(
        feedId: feed.id, feedTitle: feed.title, episode: episode, bytes: 100));
    path = '/private/podcast.audio';
    notifyListeners();
  }

  @override
  Future<void> remove(String id) async {
    entries.removeWhere((item) => item.episode.id == id);
    path = null;
    notifyListeners();
  }

  @override
  dynamic noSuchMethod(Invocation invocation) => throw UnimplementedError();
}

class _Podcasts extends ChangeNotifier implements PodcastPlayer {
  final calls = <(String, String?, String)>[];
  PodcastEpisode? lastPlayed;
  @override
  Listenable get episodeChanges => this;
  @override
  bool get active => false;
  @override
  Future<void> playEpisode(
      {required PodcastEpisode episode,
      required String feedTitle,
      required String profileId,
      String? localPath}) async {
    lastPlayed = episode;
    calls.add((episode.id, localPath, profileId));
  }

  @override
  dynamic noSuchMethod(Invocation invocation) => throw UnimplementedError();
}

class _Player extends Cubit<PlayerState> implements PlayerCubit {
  @override
  final _Podcasts podcasts = _Podcasts();
  final videoHandoff = Completer<void>();
  bool holdVideoHandoff = true;
  VoidCallback? closeVideo;
  @override
  Future<void> prepareForPodcastVideo(VoidCallback close) {
    closeVideo = close;
    return holdVideoHandoff ? videoHandoff.future : Future<void>.value();
  }

  @override
  void releasePodcastVideo(VoidCallback close) {
    if (closeVideo == close) closeVideo = null;
  }

  _Player() : super(PlayerState.init(null));
  @override
  dynamic noSuchMethod(Invocation invocation) => throw UnimplementedError();
}

class _PodcastVideoPlatform extends VideoPlayerPlatform {
  final events = StreamController<VideoEvent>.broadcast();
  final seeks = <Duration?>[];
  int plays = 0;
  DataSource? source;

  @override
  Future<void> init() async {}

  @override
  Future<int?> create(
          {BetterPlayerBufferingConfiguration? bufferingConfiguration}) async =>
      1;

  @override
  Future<void> setDataSource(int? textureId, DataSource source) async {
    this.source = source;
  }

  void reportInitialized() {
    events.add(VideoEvent(
        eventType: VideoEventType.initialized,
        key: source!.key,
        duration: const Duration(seconds: 180),
        size: const Size(1280, 720)));
  }

  @override
  Stream<VideoEvent> videoEventsFor(int? textureId) => events.stream;

  @override
  Future<void> dispose(int? textureId) => events.close();

  @override
  Future<void> play(int? textureId) async => plays++;

  @override
  Future<void> pause(int? textureId) async {}

  @override
  Future<void> seekTo(int? textureId, Duration? position) async =>
      seeks.add(position);

  @override
  Future<void> setVolume(int? textureId, double volume) async {}

  @override
  Future<void> setLooping(int? textureId, bool looping) async {}

  @override
  Future<void> setTrackParameters(
      int? textureId, int? width, int? height, int? bitrate) async {}

  @override
  Future<Duration> getPosition(int? textureId) async => Duration.zero;

  @override
  Future<DateTime?> getAbsolutePosition(int? textureId) async => null;

  @override
  Widget buildView(int? textureId) => const SizedBox.expand();
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  late _App app;
  late _Player player;
  late _Feeds feeds;
  late _Downloads downloads;
  late PodcastLibraryService library;

  setUp(() async {
    db = await SembastSqfDb.createInMemory();
    app = _App();
    player = _Player();
    feeds = _Feeds();
    downloads = _Downloads();
    library =
        PodcastLibraryService.forProfile(db, db.profileId, feedService: feeds);
  });
  tearDown(() async {
    downloads.dispose();
    player.podcasts.dispose();
    await player.close();
    await app.close();
    await db.close();
  });

  Future<void> show(WidgetTester tester, {PodcastDirectory? directory}) async {
    await tester.pumpWidget(MultiBlocProvider(
        providers: [
          BlocProvider<AppCubit>.value(value: app),
          BlocProvider<PlayerCubit>.value(value: player),
        ],
        child: MaterialApp(
            localizationsDelegates: AppLocalizations.localizationsDelegates,
            supportedLocales: AppLocalizations.supportedLocales,
            home: Scaffold(
                body: PodcastLibraryPage(
                    library: library,
                    downloads: downloads,
                    directory: directory)))));
    await tester.pumpAndSettle();
  }

  Future<void> addDialog(WidgetTester tester) async {
    await tester.tap(find.text('Add podcast'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Paste RSS link'));
    await tester.pumpAndSettle();
    await tester.enterText(find.byType(TextField), _feed.feedUrl);
  }

  Future<void> submit(WidgetTester tester) async {
    await tester.runAsync(() async {
      await tester.tap(find.text('Add'));
      await Future<void>.delayed(const Duration(milliseconds: 30));
    });
    await tester.pumpAndSettle();
  }

  testWidgets('add saves locally, shows episodes and does not refresh on open',
      (tester) async {
    await show(tester);
    expect(feeds.calls, isEmpty);
    await addDialog(tester);
    expect(find.textContaining('Subscriptions stay on this device'),
        findsOneWidget);
    await submit(tester);
    expect(library.feeds.single.title, 'Local podcast');
    expect(find.text('Local episode'), findsOneWidget);
    expect(feeds.calls, [_feed.feedUrl]);
    await tester.tap(find.byTooltip('Back'));
    await tester.pumpAndSettle();
    await addDialog(tester);
    await submit(tester);
    expect(library.feeds, hasLength(1));
    expect(feeds.calls, hasLength(1));
  });

  testWidgets('feed settings show and change the automatic update interval',
      (tester) async {
    await show(tester);
    await addDialog(tester);
    await submit(tester);
    final setting = find.text('Automatic updates');
    expect(find.text('Every hour'), findsOneWidget);

    Focus.of(tester.element(setting)).requestFocus();
    await tester.pumpAndSettle();
    await tester.sendKeyEvent(LogicalKeyboardKey.select);
    await tester.pumpAndSettle();
    final dialog = find.byType(SimpleDialog);
    Finder choice(String value) =>
        find.descendant(of: dialog, matching: find.text(value));
    for (final label in [
      'Manual',
      'Every 15 minutes',
      'Every 30 minutes',
      'Every hour',
      'Every 3 hours',
      'Every 6 hours',
      'Every 12 hours',
      'Every 24 hours',
    ]) {
      expect(choice(label), findsOneWidget);
    }
    expect(
        Focus.of(tester.element(choice('Every hour'))).hasPrimaryFocus, isTrue);
    await tester.sendKeyEvent(LogicalKeyboardKey.arrowUp);
    await tester.pumpAndSettle();

    await tester.sendKeyEvent(LogicalKeyboardKey.select);
    await tester.pumpAndSettle();
    expect(find.text('Every 30 minutes'), findsOneWidget);
    expect(library.feeds.single.refreshIntervalMinutes, 30);

    await tester.tap(setting);
    await tester.pumpAndSettle();
    await tester.tap(choice('Manual'));
    await tester.pumpAndSettle();
    expect(find.text('Manual'), findsOneWidget);
    expect(library.feeds.single.refreshIntervalMinutes, 0);
    expect(feeds.calls, [_feed.feedUrl]);
  });

  testWidgets('cancel during fetch leaves the local library unchanged',
      (tester) async {
    final pending = Completer<PodcastFeed>();
    feeds.result = () => pending.future;
    await show(tester);
    await addDialog(tester);
    await tester.tap(find.text('Add'));
    await tester.pump();
    await tester.tap(find.text('Cancel'));
    // Finish while the dismissing dialog is still mounted: it must neither
    // commit the feed nor pop the underlying screen during its exit animation.
    await tester.runAsync(() async {
      pending.complete(_feed);
      await Future<void>.delayed(const Duration(milliseconds: 20));
    });
    await tester.pumpAndSettle();
    expect(library.feeds, isEmpty);
    expect(tester.takeException(), isNull);
  });

  testWidgets('profile change during add cannot write its fetched feed',
      (tester) async {
    final pending = Completer<PodcastFeed>();
    feeds.result = () => pending.future;
    await show(tester);
    await addDialog(tester);
    await tester.tap(find.text('Add'));
    await tester.pump();
    app.changeSession();
    await tester.runAsync(() async {
      pending.complete(_feed);
      await Future<void>.delayed(const Duration(milliseconds: 20));
    });
    await tester.pumpAndSettle();
    expect(library.feeds, isEmpty);
  });

  for (final succeeds in [true, false]) {
    testWidgets(
        'covered add dialog handles ${succeeds ? 'success' : 'failure'} without losing navigation',
        (tester) async {
      final pending = Completer<PodcastFeed>();
      feeds.result = () => pending.future;
      await show(tester);
      await addDialog(tester);
      await tester.tap(find.text('Add'));
      await tester.pump();
      final navigator = Navigator.of(tester.element(find.byType(AlertDialog)));
      unawaited(navigator.push<void>(MaterialPageRoute(
          builder: (_) => const Scaffold(body: Text('Linked page')))));
      await tester.pumpAndSettle();
      await tester.runAsync(() async {
        if (succeeds) {
          pending.complete(_feed);
        } else {
          pending.completeError(StateError('offline'));
        }
        await Future<void>.delayed(const Duration(milliseconds: 30));
      });
      await tester.pumpAndSettle();
      expect(find.text('Linked page'), findsOneWidget);
      navigator.pop();
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 500));
      expect(find.byType(LinearProgressIndicator), findsNothing);
      if (succeeds) {
        expect(library.feeds, hasLength(1));
        expect(find.byType(AlertDialog), findsNothing);
        expect(find.text('Local episode'), findsOneWidget);
      } else {
        expect(library.feeds, isEmpty);
        expect(find.textContaining('Could not add this feed'), findsOneWidget);
        await tester.tap(find.text('Cancel'));
        await tester.pumpAndSettle();
      }
      expect(tester.takeException(), isNull);
    });
  }

  testWidgets('invalid Google feed is blocked before a publisher fetch',
      (tester) async {
    await show(tester);
    await addDialog(tester);
    await tester.enterText(
        find.byType(TextField), 'https://youtube.com/feed.xml');
    await submit(tester);
    expect(feeds.calls, isEmpty);
    expect(library.feeds, isEmpty);
    expect(find.textContaining('Could not add this feed'), findsOneWidget);
  });

  testWidgets('directory search is explicit and disambiguates publishers',
      (tester) async {
    final queries = <Uri>[];
    final directory = PodcastDirectory(
        createClient: () => MockClient((request) async {
              queries.add(request.url);
              expect(request.followRedirects, isFalse);
              return http.Response(
                  jsonEncode({
                    'results': [
                      {
                        'collectionName': 'Same name',
                        'artistName': 'First publisher',
                        'feedUrl': 'https://first.example/rss',
                      },
                      {
                        'collectionName': 'Same name',
                        'artistName': 'Second publisher',
                        'feedUrl': _feed.feedUrl,
                      },
                      {
                        'collectionName': 'Blocked show',
                        'feedUrl': 'https://feeds.feedburner.com/test',
                      },
                    ],
                  }),
                  200);
            }));
    await show(tester, directory: directory);
    await tester.tap(find.text('Add podcast'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Search shows'));
    await tester.pumpAndSettle();
    await tester.enterText(find.byType(TextField), ' Same name ');
    expect(queries, isEmpty);
    expect(feeds.calls, isEmpty);
    await tester.tap(find.byTooltip('Search shows'));
    await tester.pumpAndSettle();
    expect(queries.single.host, 'itunes.apple.com');
    expect(queries.single.queryParameters['term'], 'Same name');
    expect(queries.single.queryParameters['media'], 'podcast');
    expect(find.text('Same name'), findsNWidgets(2));
    expect(find.text('First publisher'), findsOneWidget);
    expect(find.text('Blocked show'), findsNothing);
    expect(find.text(_feed.feedUrl), findsOneWidget);
    expect(feeds.calls, isEmpty);
    final second = find.ancestor(
        of: find.text('Second publisher'), matching: find.byType(ListTile));
    await tester.runAsync(() async {
      await tester
          .tap(find.descendant(of: second, matching: find.byTooltip('Add')));
      await Future<void>.delayed(const Duration(milliseconds: 30));
    });
    await tester.pumpAndSettle();
    expect(feeds.calls, [_feed.feedUrl]);
    expect(library.feeds.single.feedUrl, _feed.feedUrl);
  });

  const brokenLink = 'https://retry.example/rss';
  const skippedLink = 'https://skip.example/rss';
  const opml = '<opml version="2.0"><body>'
      '<outline text="Folder"><outline text="Subfolder">'
      '<outline text="Existing feed" xmlUrl="https://PUBLISHER.example/feed.xml"/>'
      '<outline text="Duplicate" xmlUrl="https://publisher.example/feed.xml"/>'
      '<outline text="Retry example" xmlUrl="$brokenLink"/>'
      '<outline text="Skip example" xmlUrl="$skippedLink"/>'
      '</outline></outline></body></opml>';
  const picker = MethodChannel('videre/files');

  Future<void> openOpml(WidgetTester tester) async {
    final messenger =
        TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
    messenger.setMockMethodCallHandler(picker, (call) async {
      expect(call.method, 'openOpml');
      return opml;
    });
    addTearDown(() => messenger.setMockMethodCallHandler(picker, null));
    await show(tester);
    await tester.tap(find.text('Add podcast'));
    await tester.pumpAndSettle();
    await tester.runAsync(() async {
      await tester.tap(find.text('Import OPML'));
      await tester.pump();
      await Future<void>.delayed(const Duration(milliseconds: 100));
    });
    await tester.pumpAndSettle();
  }

  testWidgets('nested OPML previews, skips and retries selected feeds once',
      (tester) async {
    await tester.runAsync(() => library.subscribe(_feed.feedUrl));
    feeds.byLink = (link) async {
      if (link != brokenLink) throw StateError('Unexpected feed');
      if (feeds.calls.where((url) => url == brokenLink).length == 1) {
        throw StateError('Publisher offline');
      }
      return const PodcastFeed(
          id: 'cccccccccccccccccccccccccccccccccccccccccccccccccccccccccccccccc',
          feedUrl: brokenLink,
          title: 'Recovered',
          episodes: []);
    };
    await openOpml(tester);
    expect(find.text('Already subscribed'), findsOneWidget);
    expect(find.text('Duplicate'), findsNothing);
    final skip = find.text('Skip example');
    await tester.ensureVisible(skip);
    await tester.tap(skip);
    await tester.pumpAndSettle();
    await tester.runAsync(() async {
      await tester.tap(find.text('Import selected'));
      await Future<void>.delayed(const Duration(milliseconds: 30));
    });
    await tester.pumpAndSettle();
    expect(feeds.calls, [_feed.feedUrl, brokenLink]);
    final retry = find.byTooltip('Retry feed');
    await tester.ensureVisible(retry);
    await tester.runAsync(() async {
      await tester.tap(retry);
      await Future<void>.delayed(const Duration(milliseconds: 30));
    });
    await tester.pumpAndSettle();
    expect(find.text('Imported'), findsOneWidget);
    expect(find.byTooltip('Retry feed'), findsNothing);
    expect(feeds.calls, [_feed.feedUrl, brokenLink, brokenLink]);
    expect(
        library.feeds.map((feed) => feed.feedUrl), [_feed.feedUrl, brokenLink]);
  });

  testWidgets('profile switch stops OPML writes and later publisher requests',
      (tester) async {
    final pending = Completer<PodcastFeed>();
    feeds.byLink = (_) => pending.future;
    await openOpml(tester);
    await tester.tap(find.text('Import selected'));
    await tester.pump();
    expect(feeds.calls, [_feed.feedUrl]);
    app.changeSession();
    await tester.runAsync(() async {
      pending.complete(_feed);
      await Future<void>.delayed(const Duration(milliseconds: 30));
    });
    await tester.pumpAndSettle();
    expect(feeds.calls, [_feed.feedUrl]);
    expect(library.feeds, isEmpty);
  });
  testWidgets('cached feeds stay visible when a refresh fails', (tester) async {
    await tester.runAsync(() => library.subscribe(_feed.feedUrl));
    feeds.calls.clear();
    await show(tester);
    expect(find.text('Local podcast'), findsOneWidget);
    expect(feeds.calls, isEmpty);
    await tester.tap(find.text('Local podcast'));
    await tester.pumpAndSettle();
    feeds.result = () async => throw StateError('offline');
    await tester.tap(find.byTooltip('Refresh'));
    await tester.pumpAndSettle();
    expect(find.text('Local episode'), findsOneWidget);
    expect(find.textContaining('Could not refresh this feed'), findsOneWidget);
    expect(library.feeds, hasLength(1));
  });

  testWidgets('switching profile cancels a pending publisher video route',
      (tester) async {
    const title = 'Publisher video';
    feeds.result = () async => PodcastFeed(
            id: _feed.id,
            feedUrl: _feed.feedUrl,
            title: _feed.title,
            episodes: [
              PodcastEpisode(
                  id: _episode.id,
                  title: title,
                  mediaUrl: 'https://publisher.example/episode.mp4',
                  mimeType: 'video/mp4',
                  transcripts: _transcriptSources)
            ]);
    await tester.runAsync(() => library.subscribe(_feed.feedUrl));
    await show(tester);
    await tester.tap(find.text(_feed.title));
    await tester.pumpAndSettle();
    await tester.tap(find.text(title));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 400));
    expect(find.descendant(of: find.byType(AppBar), matching: find.text(title)),
        findsOneWidget);
    expect(
        find.descendant(
            of: find.byType(AppBar),
            matching: find.byTooltip('Copy transcript')),
        findsOneWidget);
    expect(player.closeVideo, isNotNull);
    expect(player.podcasts.calls, isEmpty);
    app.changeSession();
    await tester.pump();
    await tester.pumpAndSettle();
    expect(player.closeVideo, isNull);
    player.videoHandoff.complete();
    await tester.pumpAndSettle();
    expect(find.descendant(of: find.byType(AppBar), matching: find.text(title)),
        findsNothing);
    expect(tester.takeException(), isNull);
  });

  testWidgets(
      'video podcast hides early Play and ignores a checkpoint after the open deadline',
      (tester) async {
    final platform = _PodcastVideoPlatform();
    final original = VideoPlayerPlatform.instance;
    VideoPlayerPlatform.instance = platform;
    addTearDown(() => VideoPlayerPlatform.instance = original);
    final sharedRead = Completer<String?>();
    var readStarted = false;
    const channel = MethodChannel('videre/playback_sync');
    final messenger =
        TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
    messenger.setMockMethodCallHandler(channel, (call) {
      expect(call.method, 'read');
      readStarted = true;
      return sharedRead.future;
    });
    addTearDown(() => messenger.setMockMethodCallHandler(channel, null));

    const episode = PodcastEpisode(
        id: 'cccccccccccccccccccccccccccccccccccccccccccccccccccccccccccccccc',
        title: 'Synced video podcast',
        mediaUrl: 'https://publisher.example/synced-episode.mp4',
        mimeType: 'video/mp4');
    feeds.result = () async => PodcastFeed(
        id: _feed.id,
        feedUrl: _feed.feedUrl,
        title: _feed.title,
        episodes: [episode]);
    final database = db as SembastSqfDb;
    final sync = PlaybackSync.storeFor(database.profileId);
    await tester.runAsync(() async {
      await library.subscribe(_feed.feedUrl);
      await sync.record('profile').put(database.db, {'enabled': true});
      await sync.record('identity').put(database.db,
          {'device': 'local-device', 'revision': 0, 'group': 'paired'});
    });
    await show(tester);
    await tester.tap(find.text(_feed.title));
    await tester.pumpAndSettle();
    player.holdVideoHandoff = false;
    await tester.tap(find.text(episode.title));
    await tester.pump();
    expect(player.closeVideo, isNotNull);
    expect(PodcastProgressStore.forProfile(db, db.profileId).canSync(episode),
        isTrue);
    for (var frame = 0; frame < 5 && platform.source == null; frame++) {
      await tester.pump(const Duration(milliseconds: 100));
    }
    expect(platform.source, isNotNull,
        reason: 'The route should initialize the test decoder.');
    platform.reportInitialized();
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 400));
    expect(readStarted, isTrue);
    expect(find.byType(CircularProgressIndicator), findsOneWidget);
    expect(find.byType(BetterPlayer), findsNothing);
    expect(platform.plays, 0);

    await tester.pump(const Duration(milliseconds: 501));
    await tester.pump();
    expect(find.byType(BetterPlayer), findsOneWidget);
    expect(platform.plays, 1);
    expect(platform.seeks, isEmpty);

    await tester.runAsync(() => sync
            .record('podcast:${PodcastProgressStore.syncTimelineId(episode)}')
            .put(database.db, {
          'checkpoints': [
            const PlaybackCheckpoint(
                    70000, 180000, PlaybackIntent.position, {'other-device': 1})
                .encode()
          ]
        }));
    sharedRead.complete(null);
    await tester.pump();
    expect(platform.seeks, isEmpty);
    await tester.runAsync(() => sync.record('profile').delete(database.db));
    app.changeSession();
    await tester.pumpAndSettle();
  });

  testWidgets(
      'cached feed and episode notes display locally and full notes scroll with the remote',
      (tester) async {
    final description = List.filled(
            40, 'Publisher notes with a detailed account of this episode.')
        .join(' ');
    final episode = PodcastEpisode(
        id: _episode.id,
        title: _episode.title,
        mediaUrl: _episode.mediaUrl,
        mimeType: _episode.mimeType,
        durationSeconds: _episode.durationSeconds,
        description: description);
    feeds.result = () async => PodcastFeed(
          id: _feed.id,
          feedUrl: _feed.feedUrl,
          title: _feed.title,
          author: _feed.author,
          description: 'About this feed',
          episodes: [episode],
        );
    await tester.runAsync(() => library.subscribe(_feed.feedUrl));
    feeds.calls.clear();
    await show(tester);
    await tester.tap(find.text(_feed.title));
    await tester.pumpAndSettle();

    expect(find.text(_feed.author), findsOneWidget);
    expect(find.text('About this feed'), findsOneWidget);
    final row = find.byKey(ValueKey('podcast-episode-${episode.id}'));
    final preview = find.descendant(of: row, matching: find.text(description));
    expect(tester.widget<Text>(preview).maxLines, 2);
    expect(find.descendant(of: row, matching: find.byTooltip('Download')),
        findsOneWidget);
    await tester
        .tap(find.descendant(of: row, matching: find.byTooltip('Description')));
    await tester.pumpAndSettle();

    final dialog = find.byType(AlertDialog);
    final notes = tester.widget<Text>(
        find.descendant(of: dialog, matching: find.text(description)));
    expect(notes.maxLines, isNull);
    final scrollable = tester.state<ScrollableState>(
        find.descendant(of: dialog, matching: find.byType(Scrollable)).first);
    expect(scrollable.position.maxScrollExtent, greaterThan(0));
    await tester.sendKeyEvent(LogicalKeyboardKey.arrowDown);
    await tester.pumpAndSettle();
    expect(scrollable.position.pixels, greaterThan(0));
    await tester.sendKeyEvent(LogicalKeyboardKey.select);
    await tester.pumpAndSettle();
    expect(dialog, findsNothing);
    expect(player.podcasts.calls, isEmpty);

    await tester.tap(find.text(episode.title));
    await tester.pumpAndSettle();
    expect(player.podcasts.calls, [(episode.id, null, db.profileId)]);
    expect(feeds.calls, isEmpty);
  });

  testWidgets('subscription rows ignore download progress until a feed opens',
      (tester) async {
    await tester.runAsync(() => library.subscribe(_feed.feedUrl));
    await show(tester);
    final row = find.byKey(ValueKey('podcast-feed-${_feed.id}'));
    var previous = tester.widget(row);
    var rebuilds = 0;
    for (var i = 1; i <= 4; i++) {
      downloads.reportProgress(i * 10);
      await tester.pump(const Duration(milliseconds: 250));
      final current = tester.widget(row);
      if (!identical(previous, current)) rebuilds++;
      previous = current;
    }
    expect((downloads.entryReads, rebuilds), (0, 0));

    await tester.tap(find.text('Local podcast'));
    await tester.pumpAndSettle();
    final bar = find.byType(LinearProgressIndicator);
    expect(tester.widget<LinearProgressIndicator>(bar).value, 0.4);
    downloads.reportProgress(70);
    await tester.pump();
    expect(tester.widget<LinearProgressIndicator>(bar).value, 0.7);
  });

  testWidgets('downloaded episodes remain playable after unsubscribing',
      (tester) async {
    await tester.runAsync(() => library.subscribe(_feed.feedUrl));
    await downloads.download(
        _feed, _episode.withTranscripts(_transcriptSources));
    await tester.runAsync(() => library.remove(_feed.id));
    feeds.calls.clear();
    await show(tester);
    await tester.tap(find.text('Downloaded episodes'));
    await tester.pumpAndSettle();
    expect(find.text('Copy transcript'), findsOneWidget);
    await tester.tap(find.text('Local episode'));
    await tester.pumpAndSettle();
    expect(player.podcasts.calls,
        [(_episode.id, '/private/podcast.audio', db.profileId)]);
    expect(player.podcasts.lastPlayed?.transcripts.single.url,
        _transcriptSources.single.url);
    expect(feeds.calls, isEmpty);
  });

  testWidgets('a slow local lookup cannot replace the later episode tap',
      (tester) async {
    const second = PodcastEpisode(
        id: 'cccccccccccccccccccccccccccccccccccccccccccccccccccccccccccccccc',
        title: 'Another episode',
        mediaUrl: 'https://publisher.example/another.mp3',
        mimeType: 'audio/mpeg');
    feeds.result = () async => PodcastFeed(
        id: _feed.id,
        feedUrl: _feed.feedUrl,
        title: _feed.title,
        episodes: const [_episode, second]);
    final pending = Completer<String?>();
    downloads.resolvePath =
        (id) => id == _episode.id ? pending.future : Future.value(null);
    await tester.runAsync(() => library.subscribe(_feed.feedUrl));
    await show(tester);
    await tester.tap(find.text(_feed.title));
    await tester.pumpAndSettle();

    await tester.tap(find.text(_episode.title));
    await tester.pump();
    await tester.tap(find.text(second.title));
    await tester.pumpAndSettle();
    expect(player.podcasts.calls, [(second.id, null, db.profileId)]);

    pending.complete('/private/podcast.audio');
    await tester.pumpAndSettle();
    expect(player.podcasts.calls, [(second.id, null, db.profileId)]);
  });

  testWidgets('an older download gets refreshed notes and transcript links',
      (tester) async {
    await tester.runAsync(() => library.subscribe(_feed.feedUrl));
    await downloads.download(_feed, _episode);
    const description = 'Notes cached by the subsequent feed refresh';
    feeds.result = () async => PodcastFeed(
          id: _feed.id,
          feedUrl: _feed.feedUrl,
          title: _feed.title,
          episodes: [
            PodcastEpisode(
                id: _episode.id,
                title: 'Updated publisher title',
                mediaUrl: 'https://publisher.example/updated.mp3',
                mimeType: _episode.mimeType,
                description: description,
                transcripts: _transcriptSources),
          ],
        );
    await tester.runAsync(() => library.refresh(_feed.id));
    feeds.calls.clear();
    await show(tester);
    await tester.tap(find.text('Downloaded episodes'));
    await tester.pumpAndSettle();

    expect(find.text(description), findsOneWidget);
    expect(find.text('Updated publisher title'), findsNothing);
    expect(find.text('Copy transcript'), findsOneWidget);
    await tester.tap(find.byTooltip('Description'));
    await tester.pumpAndSettle();
    final dialog = find.byType(AlertDialog);
    expect(find.descendant(of: dialog, matching: find.text(description)),
        findsOneWidget);
    await tester.tap(find.text('Close'));
    await tester.pumpAndSettle();
    await tester.tap(find.text(_episode.title));
    await tester.pumpAndSettle();
    expect(player.podcasts.calls,
        [(_episode.id, '/private/podcast.audio', db.profileId)]);
    expect(downloads.entries.single.episode, same(_episode));
    expect(player.podcasts.lastPlayed?.transcripts.single.url,
        _transcriptSources.single.url);
    expect(feeds.calls, isEmpty);
  });

  testWidgets(
      'downloaded episodes follow replaced and withdrawn transcript links',
      (tester) async {
    final saved = PodcastEpisode(
      id: _episode.id,
      title: _episode.title,
      mediaUrl: _episode.mediaUrl,
      mimeType: _episode.mimeType,
      description: 'Saved notes',
      transcripts: _transcriptSources,
    );
    var published = saved;
    feeds.result = () async => PodcastFeed(
          id: _feed.id,
          feedUrl: _feed.feedUrl,
          title: _feed.title,
          episodes: [published],
        );
    await tester.runAsync(() => library.subscribe(_feed.feedUrl));
    await downloads.download(_feed, saved);
    await show(tester);
    await tester.tap(find.text('Downloaded episodes'));
    await tester.pumpAndSettle();

    final replacement = PodcastTranscriptSource(
        url: Uri.parse('https://publisher.example/new-transcript.vtt'),
        mimeType: 'text/vtt');
    published = saved.withTranscripts([replacement]);
    await tester.runAsync(() => library.refresh(_feed.id));
    await tester.pumpAndSettle();
    final action = tester
        .widget<PodcastTranscriptAction>(find.byType(PodcastTranscriptAction));
    expect(action.episode.transcripts.single.url, replacement.url);
    await tester.tap(find.text(saved.title));
    await tester.pumpAndSettle();
    expect(player.podcasts.lastPlayed?.transcripts.single.url, replacement.url);

    published = saved.withTranscripts(const []);
    await tester.runAsync(() => library.refresh(_feed.id));
    await tester.pumpAndSettle();
    expect(find.byType(PodcastTranscriptAction), findsNothing);
    await tester.tap(find.text(saved.title));
    await tester.pumpAndSettle();
    expect(player.podcasts.lastPlayed?.transcripts, isEmpty);
    expect(downloads.entries.single.episode, same(saved));
  });

  testWidgets('missing offline file never falls back to streaming',
      (tester) async {
    await downloads.download(_feed, _episode);
    downloads.path = null;
    await show(tester);
    await tester.tap(find.text('Downloaded episodes'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Local episode'));
    await tester.pumpAndSettle();
    expect(player.podcasts.calls, isEmpty);
    expect(
        find.textContaining('downloaded episode is missing'), findsOneWidget);
  });

  testWidgets('episode download action and removal update the offline view',
      (tester) async {
    await tester.runAsync(() => library.subscribe(_feed.feedUrl));
    await show(tester);
    await tester.tap(find.text('Local podcast'));
    await tester.pumpAndSettle();
    await tester.tap(find.byTooltip('Download'));
    await tester.pumpAndSettle();
    expect(downloads.started, 1);
    expect(find.textContaining('On this device'), findsOneWidget);
    await tester.tap(find.byTooltip('Remove downloaded episode'));
    await tester.pumpAndSettle();
    expect(downloads.entries, isEmpty);
    expect(find.byTooltip('Download'), findsOneWidget);
  });
}
