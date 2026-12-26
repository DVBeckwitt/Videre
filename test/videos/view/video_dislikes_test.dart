import 'dart:async';
import 'dart:io';
import 'dart:ui' show SemanticsAction;

import 'package:clipious/app/states/app.dart';
import 'package:clipious/downloads/states/download_manager.dart';
import 'package:clipious/globals.dart';
import 'package:clipious/home/models/db/home_layout.dart';
import 'package:clipious/l10n/generated/app_localizations.dart';
import 'package:clipious/player/models/backend_playback.dart';
import 'package:clipious/player/states/player.dart';
import 'package:clipious/player/views/components/expanded_player.dart';
import 'package:clipious/player/views/tablet/expanded_player.dart';
import 'package:clipious/playlists/models/playlist.dart';
import 'package:clipious/service.dart';
import 'package:clipious/settings/models/db/server.dart';
import 'package:clipious/settings/models/db/settings.dart';
import 'package:clipious/settings/states/settings.dart';
import 'package:clipious/utils.dart';
import 'package:clipious/utils/sembast_sqflite_database.dart';
import 'package:clipious/videos/models/dislike.dart';
import 'package:clipious/videos/models/video.dart';
import 'package:clipious/videos/states/add_to_playlist.dart';
import 'package:clipious/videos/states/video.dart';
import 'package:clipious/videos/views/components/add_to_playlist_button.dart';
import 'package:clipious/videos/views/components/watch_video_actions.dart';
import 'package:clipious/videos/views/components/info.dart';
import 'package:clipious/videos/views/components/video_dislike_metrics.dart';
import 'package:clipious/videos/views/screens/info_tab.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_bloc/flutter_bloc.dart';
import 'package:flutter_test/flutter_test.dart';

import '../../test_app_cubit.dart';
import '../../test_player_cubit.dart';
import '../../test_settings_cubit.dart';

const _video = Video(videoId: 'first', title: 'First video');

Finder _estimatedLikes(int count) =>
    find.text('${compactCurrency.format(count)} (estimated)');

class _DislikeService extends Service {
  final requests = <String>[];
  final responses = <Completer<Dislike>>[];

  @override
  Future<Dislike> getDislikes(String videoId) {
    requests.add(videoId);
    final response = Completer<Dislike>();
    responses.add(response);
    return response.future;
  }

  @override
  Future<bool> isLoggedIn() async => false;

  @override
  Future<Video> getVideo(String videoId,
          {Server? serverOverride,
          VideoLoadObserver? loadObserver,
          void Function(BackendPlayback request)? onBackendRequest}) async =>
      _video;
}

class _LikeService extends Service {
  final firstWrite = Completer<void>();
  final writes = <String>[];
  bool current = true;
  final saved = <Video>[];

  @override
  Future<List<Playlist>> getUserPlaylists({bool postProcessing = true}) async =>
      AccountPlaylistPage([
        Playlist(
            playlistId: 'local:likes',
            title: likePlaylistName,
            author: '',
            videoCount: saved.length,
            videos: saved.toList()),
      ], source: null, isCurrent: () => current);

  @override
  Future<void> addVideoToPlaylist(String playListId, String videoId,
      {Video? video}) async {
    writes.add(videoId);
    if (writes.length == 1) await firstWrite.future;
    saved.add(video!);
  }
}

class _Downloads extends DownloadManagerCubit {
  _Downloads(super.initialState, super.player);

  @override
  Future<void> onReady() async {}
}

class _SelectableVideoInfo extends VideoInfo {
  const _SelectableVideoInfo(this.onChannelOpen)
      : super(
            video: const Video(
                videoId: 'selectable',
                title: 'Selectable title',
                author: 'Selectable channel',
                isListed: false),
            descriptionAndTags: false);

  final VoidCallback onChannelOpen;

  @override
  void openChannel(BuildContext context) => onChannelOpen();
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  late Service previousService;
  late _DislikeService dislikes;
  late TestAppCubit app;
  late TestSettingsCubit settings;
  late TestPlayerCubit player;
  late _Downloads downloads;
  VideoCubit? details;

  setUp(() async {
    db = await SembastSqfDb.createInMemory();
    previousService = service;
    service = dislikes = _DislikeService();
    app = TestAppCubit(AppState(0, null, HomeLayout()));
    app.intentDataStreamSubscription =
        const Stream<void>.empty().listen((_) {});
    await app.initState();
    settings = TestSettingsCubit(SettingsState.init(), app);
    await settings.setDistractionFreeMode(true);
    player = TestPlayerCubit(
        PlayerState.init(null)
            .copyWith(currentlyPlaying: _video, isMini: false),
        settings);
    downloads = _Downloads(const DownloadManagerState(), player);
  });

  tearDown(() async {
    await details?.close();
    details = null;
    await downloads.close();
    await player.close();
    await settings.close();
    await app.close();
    await db.close();
    service = previousService;
  });

  Future<void> show(WidgetTester tester, Widget child) async {
    await tester.pumpWidget(MultiBlocProvider(
      providers: [
        BlocProvider<PlayerCubit>.value(value: player),
        BlocProvider<SettingsCubit>.value(value: settings),
        if (details != null) BlocProvider<VideoCubit>.value(value: details!),
      ],
      child: MaterialApp(
        localizationsDelegates: AppLocalizations.localizationsDelegates,
        supportedLocales: AppLocalizations.supportedLocales,
        home: Scaffold(body: child),
      ),
    ));
    await tester.pumpAndSettle();
  }

  Future<void> optInToDislikes(WidgetTester tester) async {
    await tester.runAsync(() => settings.setUseReturnYoutubeDislike(true));
  }

  Widget likeButton({bool watch = false, Video video = _video}) =>
      BlocProvider<AppCubit>.value(
        value: app,
        child: watch
            ? WatchVideoActions(
                video: video, inPlayer: true, layout: (slots) => slots.ratings)
            : AddToPlayListButton(videoId: video.videoId, video: video),
      );

  Future<void> retryLike(WidgetTester tester, Finder button) async {
    // Recommendation feedback completes a database transaction before the
    // refreshed playlist is published.
    final cubit = tester.element(button).read<AddToPlaylistCubit>();
    await tester.runAsync(() async {
      final saved = cubit.stream.firstWhere((state) => !state.loading);
      await tester.tap(button);
      await saved.timeout(const Duration(seconds: 5));
    });
    await tester.pumpAndSettle();
  }

  for (final watch in [true, false]) {
    final site = watch ? 'Watch' : 'app bar';
    testWidgets(
        '$site Like write failure shows a localized message and allows retry',
        (tester) async {
      final backend = _LikeService();
      service = backend;
      await show(tester, likeButton(watch: watch));
      final button = watch
          ? find.byKey(const ValueKey('watch-like'))
          : find.byIcon(Icons.favorite_border);
      final message =
          AppLocalizations.of(tester.element(button))!.playlistExportSaveFailed;
      await tester.tap(button);
      await tester.pump();
      backend.firstWrite.completeError(StateError('write rejected'));
      await tester.pumpAndSettle();
      expect(find.text(message), findsOneWidget);
      await retryLike(tester, button);
      expect(backend.writes, ['first', 'first']);
      expect(
          find.byIcon(watch ? Icons.thumb_up : Icons.favorite), findsOneWidget);
    });
  }

  testWidgets(
      'app bar Like button follows a replacement video and ignores the old failure',
      (tester) async {
    final backend = _LikeService();
    service = backend;
    await show(tester, likeButton());
    final button = find.byIcon(Icons.favorite_border);
    await tester.tap(button);
    await tester.pump();
    await show(tester, likeButton(video: const Video(videoId: 'second')));
    backend.firstWrite.completeError(StateError('old video'));
    await tester.pumpAndSettle();
    await retryLike(tester, button);
    expect(backend.writes, ['first', 'second']);
    expect(find.byType(SnackBar), findsNothing);
  });

  testWidgets('a root dialog suppresses a nested Watch Like failure',
      (tester) async {
    final backend = _LikeService();
    service = backend;
    await show(
        tester,
        Navigator(
            onGenerateRoute: (_) => MaterialPageRoute<void>(
                builder: (_) => likeButton(watch: true))));
    final button = find.byKey(const ValueKey('watch-like'));
    await tester.tap(button);
    await tester.pump();
    expect(backend.writes, ['first']);
    unawaited(showDialog<void>(
        context: tester.element(button),
        builder: (_) => const AlertDialog(title: Text('Root dialog'))));
    await tester.pumpAndSettle();
    backend.firstWrite.completeError(StateError('write rejected'));
    await tester.pumpAndSettle();
    Navigator.pop(tester.element(find.text('Root dialog')));
    await tester.pumpAndSettle();
    expect(find.byType(SnackBar), findsNothing);
    await retryLike(tester, button);
    expect(backend.writes, ['first', 'first']);
    expect(find.byIcon(Icons.thumb_up), findsOneWidget);
  });

  for (final retireAccount in [false, true]) {
    final change = retireAccount ? 'account retirement' : 'session switch';
    testWidgets('Watch Like write failure stays silent after $change',
        (tester) async {
      final backend = _LikeService();
      service = backend;
      await show(tester, likeButton(watch: true));
      await tester.tap(find.byKey(const ValueKey('watch-like')));
      await tester.pump();
      if (retireAccount) {
        backend.current = false;
      } else {
        app.setGlobalLoading(true);
      }
      backend.firstWrite.completeError(StateError('old account'));
      await tester.pumpAndSettle();
      expect(backend.writes, ['first']);
      expect(find.byType(SnackBar), findsNothing);
    });
  }

  testWidgets('video title and channel support selection and channel taps',
      (tester) async {
    var channelOpens = 0;
    final info = _SelectableVideoInfo(() => channelOpens++);
    final copied = <String>[];
    final messenger = tester.binding.defaultBinaryMessenger;
    messenger.setMockMethodCallHandler(SystemChannels.platform, (call) async {
      if (call.method == 'Clipboard.hasStrings') return {'value': false};
      if (call.method == 'Clipboard.setData') {
        copied.add((call.arguments as Map)['text'] as String);
      }
      return null;
    });
    addTearDown(() =>
        messenger.setMockMethodCallHandler(SystemChannels.platform, null));
    await show(tester, info);

    for (final text in ['Selectable title', 'Selectable channel']) {
      final target = find.widgetWithText(SelectableText, text);
      await tester.longPress(target);
      await tester.pumpAndSettle();
      final editable = tester.state<EditableTextState>(
          find.descendant(of: target, matching: find.byType(EditableText)));
      editable.selectAll(SelectionChangedCause.toolbar);
      editable.showToolbar();
      await tester.pumpAndSettle();
      await tester.tap(find.text('Copy'));
      await tester.pumpAndSettle();
      expect(copied.last, text);
      expect(channelOpens, 0);
    }

    await tester.tap(find.widgetWithText(SelectableText, 'Selectable channel'));
    expect(channelOpens, 1);
  });

  testWidgets('channel name exposes one accessible navigation target',
      (tester) async {
    final semantics = tester.ensureSemantics();
    try {
      var channelOpens = 0;
      await show(tester, _SelectableVideoInfo(() => channelOpens++));

      final channel = find.semantics.byValue('Selectable channel');
      expect(channel.evaluate(), hasLength(1));
      tester.semantics.tap(channel);
      expect(channelOpens, 1);
      expect(find.semantics.byLabel('Selectable channel').evaluate(), isEmpty);
    } finally {
      semantics.dispose();
    }
  });

  testWidgets('channel name retains keyboard traversal and activation',
      (tester) async {
    var channelOpens = 0;
    await show(
        tester,
        Column(children: [
          TextButton(
              autofocus: true, onPressed: () {}, child: const Text('Before')),
          _SelectableVideoInfo(() => channelOpens++),
          TextButton(onPressed: () {}, child: const Text('After')),
        ]));

    // The avatar remains the first target, followed by the named channel.
    await tester.sendKeyEvent(LogicalKeyboardKey.tab);
    await tester.sendKeyEvent(LogicalKeyboardKey.tab);
    await tester.pump();
    final channel = find.widgetWithText(SelectableText, 'Selectable channel');
    expect(Focus.maybeOf(tester.element(channel))?.hasPrimaryFocus, isTrue);
    await tester.sendKeyEvent(LogicalKeyboardKey.enter);
    await tester.pump();
    expect(channelOpens, 1);

    await tester.sendKeyEvent(LogicalKeyboardKey.tab);
    await tester.pump();
    final instanceLabel = find.descendant(
        of: find.byKey(const ValueKey('watch-details-instance-quick')),
        matching: find.text('Play on another instance…'));
    expect(
        Focus.maybeOf(tester.element(instanceLabel))?.hasPrimaryFocus, isTrue);
    await tester.sendKeyEvent(LogicalKeyboardKey.enter);
    await tester.pumpAndSettle();
    expect(
      find.descendant(
        of: find.byType(AlertDialog),
        matching: find
            .text('This item is limited to its original instance or account.'),
      ),
      findsOneWidget,
    );
    expect(channelOpens, 1);
  });

  testWidgets('phone expanded player displays delayed reactions once',
      (tester) async {
    await optInToDislikes(tester);
    const widget = ExpandedPlayer();
    await show(tester, widget);
    expect(dislikes.requests, ['first']);
    final metadata = find.byKey(const ValueKey('watch-metadata-line'));
    final ratings = find.descendant(
        of: metadata, matching: find.byKey(const ValueKey('watch-ratings')));
    final like = find.descendant(
        of: ratings, matching: find.byKey(const ValueKey('watch-like')));
    final dislike = find.descendant(
        of: ratings,
        matching: find.byKey(const ValueKey('watch-dislike-count')));
    final locals = AppLocalizations.of(tester.element(like))!;
    expect(
        find.descendant(of: like, matching: find.byType(Text)), findsNothing);
    expect(find.descendant(of: dislike, matching: find.byType(Text)),
        findsNothing);
    expect(
        find.descendant(
            of: dislike, matching: find.byIcon(Icons.thumb_down_outlined)),
        findsOneWidget);
    expect(find.descendant(of: dislike, matching: find.byType(IconButton)),
        findsNothing);
    expect(find.byTooltip(locals.watchDislikes), findsOneWidget);

    dislikes.responses.single.complete(Dislike(71, likes: 123));
    await tester.pumpAndSettle();
    expect(find.descendant(of: dislike, matching: find.text('71')),
        findsOneWidget);
    expect(
        find.descendant(of: like, matching: find.text('123')), findsOneWidget);
    expect(_estimatedLikes(123), findsNothing);
    expect(find.byTooltip('${locals.watchDislikes}, 71'), findsOneWidget);
    final likeDescription =
        '${locals.watchLikeVideo}, ${locals.watchEstimatedLikeCount('123')}';
    expect(find.byTooltip(likeDescription), findsOneWidget);
    final semantics = tester.ensureSemantics();
    try {
      await tester.pump();
      final likeNodes = find.semantics.byLabel(likeDescription).evaluate();
      expect(likeNodes, hasLength(1));
      final likeSemantics = likeNodes.single.getSemanticsData();
      expect(likeSemantics.flagsCollection.isButton, isTrue);
      expect(likeSemantics.hasAction(SemanticsAction.tap), isTrue);
    } finally {
      semantics.dispose();
    }

    await show(tester, widget);
    expect(dislikes.requests, ['first']);
    expect(tester.takeException(), isNull);
  });

  testWidgets('tablet expanded player displays delayed reactions once',
      (tester) async {
    await optInToDislikes(tester);
    const widget = TabletExpandedPlayer();
    await show(tester, widget);
    expect(dislikes.requests, ['first']);
    expect(find.byIcon(Icons.thumb_down), findsNothing);
    expect(_estimatedLikes(123), findsNothing);

    dislikes.responses.single.complete(Dislike(71, likes: 123));
    await tester.pumpAndSettle();
    expect(find.byIcon(Icons.thumb_down), findsOneWidget);
    expect(find.text('71'), findsOneWidget);
    expect(_estimatedLikes(123), findsOneWidget);

    await show(tester, widget);
    expect(dislikes.requests, ['first']);
    expect(tester.takeException(), isNull);
  });

  testWidgets(
      'Info tab observes delayed state without changing route arguments',
      (tester) async {
    await optInToDislikes(tester);
    details = VideoCubit(
        VideoState.init(videoId: _video.videoId), downloads, player, settings);
    await show(tester, const VideoInfoTab(video: _video));
    expect(find.byIcon(Icons.thumb_down), findsNothing);
    expect(dislikes.requests, ['first']);

    dislikes.responses.single.complete(Dislike(0, likes: 123));
    await tester.pumpAndSettle();
    expect(find.byIcon(Icons.thumb_down), findsOneWidget);
    expect(find.text('0'), findsOneWidget);
    expect(_estimatedLikes(123), findsOneWidget);

    await tester.runAsync(() => settings.setUseReturnYoutubeDislike(false));
    await tester.pumpAndSettle();
    expect(find.byIcon(Icons.thumb_down), findsNothing);
    expect(_estimatedLikes(123), findsNothing);
    await tester.runAsync(() => settings.setUseReturnYoutubeDislike(true));
    await tester.pumpAndSettle();
    expect(dislikes.requests, ['first', 'first']);
    dislikes.responses.last.complete(Dislike(82));
    await tester.pumpAndSettle();
    expect(find.text('82'), findsOneWidget);
    expect(find.byIcon(Icons.thumb_up), findsNothing);
    expect(tester.takeException(), isNull);
  });

  testWidgets('Watch prefers current instance likes including a real zero',
      (tester) async {
    await optInToDislikes(tester);
    const zero = Video(videoId: 'first', likeCount: 0);
    await show(tester, const VideoDislikeMetrics(video: zero));
    dislikes.responses.single.complete(Dislike(71, likes: 123));
    await tester.pumpAndSettle();
    expect(find.text(compactCurrency.format(0)), findsOneWidget);
    expect(_estimatedLikes(123), findsNothing);
    expect(find.text('71'), findsOneWidget);

    const present = Video(videoId: 'first', likeCount: 25);
    await show(tester, const VideoDislikeMetrics(video: present));
    expect(find.text(compactCurrency.format(25)), findsOneWidget);
    expect(_estimatedLikes(123), findsNothing);

    await show(tester, const VideoDislikeMetrics(video: _video));
    expect(_estimatedLikes(123), findsOneWidget);
    expect(dislikes.requests, ['first']);

    await show(tester, const VideoDislikeMetrics(video: present));
    expect(find.text(compactCurrency.format(25)), findsOneWidget);
    expect(_estimatedLikes(123), findsNothing);
    expect(dislikes.requests, ['first']);
  });

  testWidgets('fresh metrics wait for opt-in and ignore results after opt-out',
      (tester) async {
    expect(settings.state.useReturnYoutubeDislike, isFalse);
    await show(tester, const VideoDislikeMetrics(video: _video));
    expect(dislikes.requests, isEmpty);

    await optInToDislikes(tester);
    await tester.pumpAndSettle();
    expect(dislikes.requests, ['first']);
    await tester.runAsync(() => settings.setUseReturnYoutubeDislike(false));
    await tester.pumpAndSettle();
    dislikes.responses.first.complete(Dislike(71, likes: 123));
    await tester.pumpAndSettle();
    expect(find.byIcon(Icons.thumb_down), findsNothing);
    expect(_estimatedLikes(123), findsNothing);
    expect(dislikes.requests, ['first']);

    await optInToDislikes(tester);
    await tester.pumpAndSettle();
    expect(dislikes.requests, ['first', 'first']);
    dislikes.responses.last.complete(Dislike(0, likes: 0));
    await tester.pumpAndSettle();
    expect(find.text('0'), findsOneWidget);
    expect(find.byIcon(Icons.thumb_down), findsOneWidget);
    expect(_estimatedLikes(0), findsOneWidget);
  });

  testWidgets('a new profile opt-in does not trigger lookups for old routes',
      (tester) async {
    const pathProvider = MethodChannel('plugins.flutter.io/path_provider');
    final messenger =
        TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
    final documents = await tester.runAsync(
        () => Directory.systemTemp.createTemp('videre-dislikes-profile-'));
    messenger.setMockMethodCallHandler(
        pathProvider, (_) async => documents!.path);
    addTearDown(() async {
      messenger.setMockMethodCallHandler(pathProvider, null);
      await documents?.delete(recursive: true);
    });
    final profile = await tester.runAsync(() async {
      final profile = await db.createProfile('Opted-in viewer');
      await db.forProfile(profile.id).saveSetting(
          SettingsValue(useReturnYoutubeDislikeSettingName, 'true'));
      return profile;
    });

    details = VideoCubit(
        VideoState.init(videoId: _video.videoId), downloads, player, settings);
    await show(tester, const VideoDislikeMetrics(video: _video));
    expect(dislikes.requests, isEmpty);

    await tester.runAsync(() async {
      await db.useProfile(profile!.id);
      await settings.reloadForProfile();
    });
    await tester.pumpAndSettle();
    expect(settings.state.useReturnYoutubeDislike, isTrue);
    expect(dislikes.requests, isEmpty);

    await show(
        tester,
        const VideoDislikeMetrics(
          video: Video(videoId: 'second'),
          key: ValueKey('new-profile-metrics'),
        ));
    expect(dislikes.requests, ['second']);
  });

  testWidgets('details discard pending results after changing the RYD endpoint',
      (tester) async {
    await optInToDislikes(tester);
    details = VideoCubit(
        VideoState.init(videoId: _video.videoId), downloads, player, settings);
    await show(tester, const VideoInfoTab(video: _video));
    await tester.runAsync(
        () => settings.setReturnYoutubeDislikeUrl('https://ryd.example/'));
    await tester.pumpAndSettle();
    expect(dislikes.requests, ['first', 'first']);

    dislikes.responses.first.complete(Dislike(71, likes: 123));
    await tester.pumpAndSettle();
    expect(find.byIcon(Icons.thumb_down), findsNothing);
    expect(_estimatedLikes(123), findsNothing);
    dislikes.responses.last.complete(Dislike(82, likes: 124));
    await tester.pumpAndSettle();
    expect(find.text('82'), findsOneWidget);
    expect(_estimatedLikes(124), findsOneWidget);
    expect(tester.takeException(), isNull);
  });

  testWidgets('video switches and endpoint changes discard previous counts',
      (tester) async {
    await optInToDislikes(tester);
    await show(tester, const VideoDislikeMetrics(video: _video));
    const second = Video(videoId: 'second');
    await show(tester, const VideoDislikeMetrics(video: second));
    dislikes.responses.first.complete(Dislike(71, likes: 123));
    await tester.pumpAndSettle();
    expect(find.byIcon(Icons.thumb_down), findsNothing);
    expect(_estimatedLikes(123), findsNothing);
    dislikes.responses.last.complete(Dislike(82, likes: 124));
    await tester.pumpAndSettle();
    expect(find.text('82'), findsOneWidget);
    expect(_estimatedLikes(124), findsOneWidget);

    await tester.runAsync(
        () => settings.setReturnYoutubeDislikeUrl('https://ryd.example/'));
    await tester.pumpAndSettle();
    expect(dislikes.requests, ['first', 'second', 'second']);
    expect(find.text('82'), findsNothing);
    expect(_estimatedLikes(124), findsNothing);
    dislikes.responses.last.complete(Dislike(93, likes: 125));
    await tester.pumpAndSettle();
    expect(find.text('93'), findsOneWidget);
    expect(_estimatedLikes(125), findsOneWidget);
  });

  testWidgets('failed and disposed requests do not show a false zero',
      (tester) async {
    await optInToDislikes(tester);
    await show(tester, const VideoDislikeMetrics(video: _video));
    dislikes.responses.first.completeError(StateError('RYD unavailable'));
    await tester.pumpAndSettle();
    expect(find.byIcon(Icons.thumb_down), findsNothing);
    expect(tester.takeException(), isNull);

    await show(
        tester, const VideoDislikeMetrics(video: Video(videoId: 'second')));
    await show(tester, const SizedBox.shrink());
    dislikes.responses.last.complete(Dislike(71));
    await tester.pumpAndSettle();
    expect(tester.takeException(), isNull);
  });
}
