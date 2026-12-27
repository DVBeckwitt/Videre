import 'dart:async';

import 'package:clipious/app/states/app.dart';
import 'package:clipious/downloads/states/download_manager.dart';
import 'package:clipious/downloads/models/download_formats.dart';
import 'package:clipious/downloads/models/download_source_plan.dart';
import 'package:clipious/downloads/models/music_offline_policy.dart';
import 'package:clipious/globals.dart';
import 'package:clipious/music/models/music_collection.dart';
import 'package:clipious/home/models/db/home_layout.dart';
import 'package:clipious/l10n/generated/app_localizations.dart';
import 'package:clipious/main.dart' as app_main;
import 'package:clipious/player/states/player.dart';
import 'package:clipious/playlists/models/playlist.dart';
import 'package:clipious/playlists/models/playlist_reference.dart';
import 'package:clipious/playlists/services/playlist_load_session.dart';
import 'package:clipious/playlists/services/playlist_progress.dart';
import 'package:clipious/playlists/states/playlist.dart';
import 'package:clipious/playlists/views/components/add_to_playlist_list.dart';
import 'package:clipious/playlists/views/components/playlist_information.dart';
import 'package:clipious/playlists/views/components/playlist_inner_view.dart';
import 'package:clipious/playlists/views/components/playlist_list.dart';
import 'package:clipious/playlists/views/components/playlist_playback_actions.dart';
import 'package:clipious/playlists/views/screens/playlist.dart';
import 'package:clipious/playlists/views/tablet/playlist_inner_view.dart';
import 'package:clipious/service.dart';
import 'package:clipious/settings/states/settings.dart';
import 'package:clipious/settings/models/db/server.dart';
import 'package:clipious/settings/models/db/settings.dart';
import 'package:clipious/utils/models/paginated_list.dart';
import 'package:clipious/utils/sembast_sqflite_database.dart';
import 'package:clipious/videos/models/dearrow.dart';
import 'package:clipious/videos/models/video.dart';
import 'package:clipious/videos/models/watch_video_selection.dart';
import 'package:clipious/videos/views/components/add_to_playlist_dialog.dart';
import 'package:flutter/material.dart';
import 'package:flutter_bloc/flutter_bloc.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:visibility_detector/visibility_detector.dart';

import '../test_app_cubit.dart';
import '../test_player_cubit.dart';
import '../test_settings_cubit.dart';

const _reference = PlaylistReference(
    kind: PlaylistSourceKind.local,
    playlistId: 'local:layout-test',
    profileId: 'default');
const _first = Video(
    videoId: 'repeated',
    queueEntryId: 'occurrence-1',
    title: 'First occurrence',
    author: 'Creator',
    lengthSeconds: 1200);
const _second = Video(
    videoId: 'repeated',
    queueEntryId: 'occurrence-2',
    title: 'Second occurrence',
    author: 'Creator',
    lengthSeconds: 1200);
const _playlist = Playlist(
    title: 'Layout test',
    playlistId: 'local:layout-test',
    author: '',
    videoCount: 2,
    videos: [_first, _second]);
const _origin = Server(url: 'https://playlist-owner.test');
const _choice = Server(id: 'other', name: 'Other', url: 'https://other.test');

class _PlaylistProbe extends Service {
  final requests = <Video>[];
  final branding = <String, Completer<DeArrow?>>{};
  bool confirmed = true;

  @override
  Future<DeArrow?> getDeArrow(String videoId) =>
      (branding[videoId] ??= Completer<DeArrow?>()).future;

  @override
  Future<Video> verifyPlaylistMemberVisibility(Video video,
      {required bool Function() isCurrent}) async {
    requests.add(video);
    return confirmed && isCurrent()
        ? video.copyWith(isListed: true, watchSource: null)
        : video;
  }
}

class _PendingCreate extends Service {
  final result = Completer<String?>();
  final names = <String>[];

  @override
  Future<bool> isLoggedIn() async => false;

  @override
  Future<String?> createPlayList(String name, String type) {
    names.add(name);
    return result.future;
  }
}

class _SkippedSongPlayer extends TestPlayerCubit {
  _SkippedSongPlayer(super.initialState, super.settings);

  void markSecondOccurrenceSkipped() =>
      emit(PlayerState.init(_playlist.videos));

  final instanceRequests = <String?>[];
  final instanceStarts =
      <(List<Video>, Server, PlaylistReference, int, PlaylistLoadSession?)>[];
  List<Server> instanceChoices = const [];

  @override
  Future<List<Server>> playbackInstanceChoicesForVideo(Video video) async {
    instanceRequests.add(video.queueEntryId);
    return instanceChoices;
  }

  @override
  Future<void> playPlaylistOnInstance(List<Video> entries, Server choice,
      {required PlaylistReference reference,
      required int startIndex,
      required int expectedGeneration,
      PlaylistLoadSession? playlistLoader,
      MusicMixContinuation? continueMix,
      bool? audio,
      Duration? startAt,
      bool Function()? isCurrent}) async {
    if (isCurrent?.call() != false) {
      instanceStarts
          .add((entries, choice, reference, startIndex, playlistLoader));
    }
  }

  @override
  bool isSkippedMusicVersionTarget(String occurrenceId, String videoId,
          {PlaylistReference? playlist}) =>
      state.videos.isNotEmpty &&
      playlist == _reference &&
      occurrenceId == _second.queueEntryId &&
      videoId == _second.videoId;
}

class _Playlist extends PlaylistCubit {
  final PlaylistResumeTarget? target;
  bool readyToPlay;
  final starts = <bool?>[];
  final resumes = <bool>[];
  var retries = 0;
  var checkpointReads = 0;

  _Playlist(super.initialState, super.player,
      {this.target, this.readyToPlay = true, super.loadSession})
      : super(reference: _reference);

  Completer<void>? deleting;

  @override
  Future<void> deletePlaylist() => deleting?.future ?? super.deletePlaylist();

  @override
  void onReady() {}

  @override
  bool get canPlayEntries => readyToPlay;

  void replaceEntries(List<Video> videos) =>
      emit(state.copyWith(playlist: state.playlist.copyWith(videos: videos)));

  @override
  PlaylistCheckpoint? get checkpoint {
    checkpointReads++;
    return super.checkpoint;
  }

  @override
  PlaylistResumeDetails get resumeDetails => target == null
      ? super.resumeDetails
      : (
          checkpoint: checkpoint,
          target: target,
          position: const Duration(minutes: 12, seconds: 34)
        );

  @override
  Future<void> play(bool? isAudio) async => starts.add(isAudio);

  @override
  Future<void> resume({bool acceptMissing = false}) async =>
      resumes.add(acceptMissing);

  @override
  Future<void> getAllVideos() async => retries++;
}

class _SnapshotLoader extends Fake implements PlaylistLoadSession {
  @override
  final bool complete;

  @override
  final bool hasWatchSource;

  @override
  bool get isSourceRestricted => false;

  @override
  final List<Video> videos;

  _SnapshotLoader(
      {required this.complete,
      this.hasWatchSource = false,
      this.reference = _reference,
      this.videos = const []});

  @override
  Video? currentEntry(Video video) => videos
      .where((row) =>
          row.videoId == video.videoId &&
          row.queueEntryId == video.queueEntryId)
      .firstOrNull;

  @override
  Video watchEntry(Video video) => video;

  @override
  final PlaylistReference reference;
  @override
  Future<void> get ready async {}

  @override
  Stream<PlaylistLoadSnapshot> get changes => const Stream.empty();

  @override
  void release() {}
}

class _Downloads extends Cubit<DownloadManagerState>
    implements DownloadManagerCubit {
  final queued = <List<String>>[];
  Map<String, DownloadSourcePlan> queuedSourcePlans = {};
  MusicOfflinePolicy? queuedAudioPolicy;
  bool Function()? batchCurrent;

  _Downloads() : super(const DownloadManagerState());

  @override
  Future<int> addDownloads(Iterable<String> videoIds,
      {String quality = '720p',
      bool audioOnly = false,
      MusicOfflinePolicy? musicPolicy,
      DownloadContainer? container,
      String? audioTrackId,
      String? captionLabel,
      Map<String, Video> videosById = const {},
      DownloadSourcePlan? sourcePlan,
      Map<String, DownloadSourcePlan> sourcePlansById = const {},
      bool publicContent = false,
      Server? originatingAccount,
      bool Function()? stillRequested}) async {
    batchCurrent = stillRequested;
    queued.add(videoIds.toList());
    queuedSourcePlans = sourcePlansById;
    if (audioOnly) queuedAudioPolicy = musicPolicy;
    return videoIds.length;
  }

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  late TestAppCubit app;
  late TestSettingsCubit settings;
  late _SkippedSongPlayer player;
  late _Downloads downloads;
  _Playlist? playlist;

  setUp(() async {
    app_main.darkColorScheme = const ColorScheme.dark();
    db = await SembastSqfDb.createInMemory();
    app = TestAppCubit(AppState(0, null, HomeLayout()));
    await app.initState();
    app.intentDataStreamSubscription =
        const Stream<void>.empty().listen((_) {});
    settings = TestSettingsCubit(SettingsState.init(), app);
    player = _SkippedSongPlayer(PlayerState.init(null), settings);
    downloads = _Downloads();
  });

  tearDown(() async {
    await playlist?.close();
    playlist = null;
    await downloads.close();
    await player.close();
    await settings.close();
    await app.close();
    await db.close();
  });

  Future<void> pump(WidgetTester tester, Widget child,
      {Size size = const Size(390, 650),
      bool loading = false,
      String error = '',
      bool readyToPlay = true,
      Playlist data = _playlist,
      PlaylistLoadSession? loadSession,
      PlaylistResumeTarget? resume}) async {
    tester.view.devicePixelRatio = 1;
    tester.view.physicalSize = size;
    addTearDown(tester.view.resetDevicePixelRatio);
    addTearDown(tester.view.resetPhysicalSize);
    playlist = _Playlist(
        PlaylistState(
            playlist: data,
            loading: loading,
            loadingProgress: loading ? 0.5 : 1,
            error: error),
        player,
        target: resume,
        readyToPlay: readyToPlay,
        loadSession: loadSession);
    await tester.pumpWidget(MultiBlocProvider(
      providers: [
        BlocProvider<AppCubit>.value(value: app),
        BlocProvider<SettingsCubit>.value(value: settings),
        BlocProvider<PlayerCubit>.value(value: player),
        BlocProvider<DownloadManagerCubit>.value(value: downloads),
        BlocProvider<PlaylistCubit>.value(value: playlist!),
      ],
      child: MaterialApp(
        localizationsDelegates: AppLocalizations.localizationsDelegates,
        supportedLocales: AppLocalizations.supportedLocales,
        home: Scaffold(body: child),
      ),
    ));
    await tester.pump(const Duration(milliseconds: 400));
    addTearDown(() async => tester.pumpWidget(const SizedBox.shrink()));
  }

  _PendingCreate delayCreation() {
    final previous = service;
    final pending = _PendingCreate();
    service = pending;
    addTearDown(() => service = previous);
    return pending;
  }

  Future<void> submitCreate(WidgetTester tester) async {
    await tester.pumpAndSettle();
    await tester.enterText(find.byType(TextField), 'New playlist');
    await tester.tap(find.widgetWithText(TextButton, 'Add'));
    await tester.pump();
  }

  Future<void> openPicker(WidgetTester tester,
      {required Future<void> Function(String) onAdd,
      bool Function()? isCurrent,
      bool nested = false}) async {
    final button = Builder(
        builder: (context) => TextButton(
              onPressed: () => AddToPlaylistDialog.showAddToPlaylistDialog(
                  context,
                  videoId: 'new-item',
                  playlists: const [_playlist],
                  isCurrent: isCurrent,
                  onAdd: onAdd),
              child: const Text('Open picker'),
            ));
    await pump(
        tester,
        nested
            ? Navigator(
                onGenerateRoute: (_) =>
                    MaterialPageRoute<void>(builder: (_) => button))
            : button);
    await tester.tap(find.text('Open picker'));
    await tester.pumpAndSettle();
  }

  Future<List<String>> createFromPicker(WidgetTester tester,
      {bool Function()? isCurrent, bool nested = false}) async {
    final additions = <String>[];
    await openPicker(tester,
        isCurrent: isCurrent,
        nested: nested,
        onAdd: (id) async => additions.add(id));
    await tester.tap(find.text('Create new playlist'));
    await submitCreate(tester);
    return additions;
  }

  testWidgets('current playlist save allows retry and confirms exactly once',
      (tester) async {
    var attempts = 0;
    await openPicker(tester, onAdd: (id) async {
      expect(id, _playlist.playlistId);
      if (++attempts == 1) throw StateError('Add failed');
    });
    final target = find.text(_playlist.title);
    final locals = AppLocalizations.of(tester.element(target))!;
    await tester.tap(target);
    await tester.pumpAndSettle();
    expect(find.text(locals.errorAddingVideoToPlaylist), findsOneWidget);
    expect(target.hitTestable(), findsOneWidget);
    await tester.pump(const Duration(seconds: 4));
    await tester.pumpAndSettle();
    await tester.tap(target);
    await tester.pumpAndSettle();
    expect(attempts, 2);
    expect(find.byType(AddToPlaylistDialog), findsNothing);
    expect(find.text(locals.videoAddedToPlaylist), findsOneWidget);
  });

  for (final covered in [false, true]) {
    for (final fails in [false, true]) {
      testWidgets(
          'late playlist save keeps feedback on its own sheet (covered: $covered, failure: $fails)',
          (tester) async {
        final pending = Completer<void>();
        var attempts = 0;
        await openPicker(tester, nested: covered, onAdd: (id) {
          attempts++;
          return pending.future;
        });
        await tester.tap(find.text(_playlist.title));
        await tester.pump();
        expect(attempts, 1);
        final sheet = tester.element(find.byType(AddToPlaylistDialog));
        if (covered) {
          unawaited(showDialog<void>(
              context: sheet,
              builder: (_) => const AlertDialog(title: Text('Newer dialog'))));
          await tester.pumpAndSettle();
        } else {
          Navigator.of(sheet).pop();
        }
        if (fails) {
          pending.completeError(StateError('Add failed'));
        } else {
          pending.complete();
        }
        await tester.pumpAndSettle();
        expect(find.byType(SnackBar, skipOffstage: false), findsNothing);
        expect(
            find.text(covered ? 'Newer dialog' : 'Open picker').hitTestable(),
            findsOneWidget);
        if (covered) {
          Navigator.pop(tester.element(find.text('Newer dialog')));
          await tester.pumpAndSettle();
          expect(find.byType(AddToPlaylistDialog),
              fails ? findsOneWidget : findsNothing);
        }
        expect(tester.takeException(), isNull);
      });
    }
  }

  for (final fails in [false, true]) {
    testWidgets(
        'cancelled playlist creation keeps the Save picker (failure: $fails)',
        (tester) async {
      final pending = delayCreation();
      final additions = await createFromPicker(tester);
      expect(pending.names, ['New playlist']);
      await tester.tap(find.widgetWithText(TextButton, 'Cancel'));
      // Finish the request before the dismissed form's exit animation ends.
      if (fails) {
        pending.result.completeError(StateError('Create failed'));
      } else {
        pending.result.complete('local:new');
      }
      await tester.pumpAndSettle();
      expect(find.text('Create new playlist').hitTestable(), findsOneWidget);
      expect(additions, isEmpty);
      expect(find.byType(AlertDialog), findsNothing);
      expect(tester.takeException(), isNull);
    });
  }

  for (final stillCurrent in [true, false]) {
    testWidgets(
        'playlist creation adds the video only for the current owner ($stillCurrent)',
        (tester) async {
      final pending = delayCreation();
      var current = true;
      final additions =
          await createFromPicker(tester, isCurrent: () => current);
      current = stillCurrent;
      pending.result.complete('local:new');
      await tester.pumpAndSettle();
      expect(additions, stillCurrent ? ['local:new'] : isEmpty);
      expect(find.byType(AddPlayListForm), findsNothing);
      expect(find.byType(AddToPlaylistDialog),
          stillCurrent ? findsNothing : findsOneWidget);
    });
  }

  for (final fails in [false, true]) {
    testWidgets(
        'a covered playlist creation leaves the newer dialog active (failure: $fails)',
        (tester) async {
      final pending = delayCreation();
      final additions = await createFromPicker(tester, nested: true);
      final form = tester.element(find.byType(AddPlayListForm));
      unawaited(showDialog<void>(
          context: form,
          builder: (_) => const AlertDialog(title: Text('Newer dialog'))));
      await tester.pumpAndSettle();
      if (fails) {
        pending.result.completeError(StateError('Create failed'));
      } else {
        pending.result.complete('local:new');
      }
      await tester.pumpAndSettle();
      expect(find.text('Newer dialog').hitTestable(), findsOneWidget);
      expect(additions, isEmpty);
      Navigator.pop(tester.element(find.text('Newer dialog')));
      await tester.pumpAndSettle();
      expect(
          find.byType(AddPlayListForm), fails ? findsOneWidget : findsNothing);
    });
  }

  testWidgets(
      'cancelled playlist creation refreshes the library after a commit',
      (tester) async {
    final pending = delayCreation();
    var reads = 0;
    final pages = SingleEndpointList<Playlist>(() async {
      reads++;
      return pending.result.isCompleted ? [_playlist] : [];
    });
    await pump(
        tester, PlaylistList(paginatedList: pages, canDeleteVideos: true));
    await tester.tap(find.byType(AddPlayListButton));
    await submitCreate(tester);
    expect(pending.names, ['New playlist']);
    await tester.tap(find.widgetWithText(TextButton, 'Cancel'));
    await tester.pumpAndSettle();
    expect(find.byType(AddPlayListForm), findsNothing);
    expect(reads, 1);
    pending.result.complete(_playlist.playlistId);
    await tester.pumpAndSettle();
    expect(reads, 2);
    expect(find.text(_playlist.title), findsOneWidget);
  });

  testWidgets('playlist total duration includes more than 24 hours',
      (tester) async {
    await pump(tester, const PlaylistPlaybackActions(),
        data: _playlist.copyWith(videos: [
          _first.copyWith(lengthSeconds: 86400),
          _second.copyWith(lengthSeconds: 3600),
        ]),
        loadSession: _SnapshotLoader(complete: true));
    expect(find.text('Total duration 25:00:00'), findsOneWidget);
    expect(find.text('2 videos'), findsOneWidget);
    expect(find.text('Update date unavailable'), findsOneWidget);
    expect(tester.takeException(), isNull);
  });

  testWidgets(
      'public playlist entries stay usable during visible-card branding',
      (tester) async {
    final api = _PlaylistProbe();
    final previousService = service;
    service = api;
    final controller = VisibilityDetectorController.instance;
    final previousInterval = controller.updateInterval;
    controller.updateInterval = Duration.zero;
    addTearDown(() {
      controller.updateInterval = previousInterval;
      service = previousService;
    });
    await tester.runAsync(() async => settings.setDearrow(true));
    const reference = PlaylistReference(
        kind: PlaylistSourceKind.public,
        playlistId: 'PLwatch',
        profileId: 'default');
    final data = _playlist.copyWith(playlistId: reference.playlistId, videos: [
      _first.copyWith(videoId: 'public', isListed: true),
      _second.copyWith(videoId: 'private', isListed: false),
    ]);
    final opened = <Video>[];
    await pump(
        tester,
        PlaylistInnerView(
            canDeleteVideos: false,
            removeVideoFromPlaylist: (_, video) {},
            openVideo: (_, video) => opened.add(video)),
        data: data,
        size: const Size(480, 1100),
        loadSession: _SnapshotLoader(complete: true, reference: reference));
    expect(api.branding.keys, ['public']);
    await tester.tap(find.text('First occurrence'));
    expect(opened.single.queueEntryId, _first.queueEntryId);
    api.branding['public']!.complete(DeArrow(titles: [
      DeArrowTitle(title: 'New title', original: false, votes: 1, locked: false)
    ], thumbnails: []));
    await tester.pumpAndSettle();
    expect(find.text('New title'), findsOneWidget);
    expect(find.text('Second occurrence'), findsOneWidget);
    expect(api.branding.keys, ['public']);
  });

  testWidgets('partial playlist duration is labeled as known duration',
      (tester) async {
    await pump(tester, const PlaylistPlaybackActions(),
        data: _playlist.copyWith(videoCount: 3),
        loadSession: _SnapshotLoader(complete: false));
    expect(find.text('Known duration 40:00'), findsOneWidget);
    expect(find.textContaining('Total duration'), findsNothing);
    expect(tester.takeException(), isNull);
  });

  testWidgets('empty playlist screen retains information and server copy',
      (tester) async {
    await pump(
        tester,
        const PlaylistViewScreen(
            playlist: Playlist(
                title: 'Empty playlist',
                playlistId: 'local:empty',
                author: '',
                videoCount: 0),
            canDeleteVideos: true));
    await tester.pumpAndSettle();
    expect(find.text('No videos'), findsOneWidget);
    expect(find.text('Total duration 00:00'), findsOneWidget);
    expect(find.text('Update date unavailable'), findsOneWidget);
    expect(find.text('No video in playlist'), findsOneWidget);
    expect(find.byKey(const ValueKey('playlist-save-server')), findsOneWidget);
    expect(tester.takeException(), isNull);
  });

  for (final (id, kind) in [
    ('PLshare', PlaylistSourceKind.public),
    ('IVPprivate', PlaylistSourceKind.account),
    ('local:share', PlaylistSourceKind.local),
  ]) {
    testWidgets('share action for ${kind.name} playlists', (tester) async {
      await tester.runAsync(() =>
          db.upsertServer(const Server(url: 'https://playlist-owner.test')));
      await pump(
          tester,
          PlaylistViewScreen(
              playlist: Playlist(
                  title: 'Playlist', playlistId: id, author: '', videoCount: 0),
              canDeleteVideos: kind != PlaylistSourceKind.public));
      await tester.pumpAndSettle();
      final detail = tester.element(find.byType(PlaylistInformation));
      expect(detail.read<PlaylistCubit>().reference?.kind, kind);
      final share = find.byTooltip('Share');
      if (kind == PlaylistSourceKind.public) {
        await tester.tap(share);
        await tester.pumpAndSettle();
        expect(find.text('Share Invidious link'), findsOneWidget);
      } else {
        expect(share, findsNothing);
      }
      expect(tester.takeException(), isNull);
    });
  }

  testWidgets('loaded entries remain playable during metadata paging',
      (tester) async {
    await pump(tester, const PlaylistPlaybackActions(), loading: true);
    expect(playlist!.starts, isEmpty);
    await tester
        .tap(find.byKey(const ValueKey('playlist-play-from-beginning')));
    await tester.pump();
    expect(playlist!.starts, [null]);
    expect(find.byType(LinearProgressIndicator), findsOneWidget);
    expect(tester.takeException(), isNull);
  });

  testWidgets(
      'each header refresh and resume request reads one current checkpoint',
      (tester) async {
    final progress = PlaylistProgressService.forProfile(db, db.profileId);
    await tester.runAsync(() => progress.save(_reference, _second,
        entries: _playlist.videos, audio: false));
    await pump(tester, const PlaylistPlaybackActions(),
        loadSession: _SnapshotLoader(complete: true, videos: _playlist.videos));
    final cubit = playlist!;
    cubit.checkpointReads = 0;
    playbackHistoryRevision.value++;
    await tester.pump();
    final headerReads = cubit.checkpointReads;
    expect(find.textContaining('Second occurrence ·'), findsOneWidget);

    // A tap must use a checkpoint saved after the header was drawn.
    await tester.runAsync(() => progress.save(_reference, _first,
        entries: _playlist.videos, audio: true));
    cubit.checkpointReads = 0;
    final request = await cubit.playbackRequest(resume: true);
    expect(request?.startIndex, 0);
    expect(request?.audio, isTrue);
    expect([headerReads, cubit.checkpointReads], [1, 1]);
  });

  testWidgets('resume shows its time and stays distinct from start over',
      (tester) async {
    await pump(tester, const PlaylistPlaybackActions(),
        resume: const PlaylistResumeTarget(1, _second));
    expect(find.text('Second occurrence · 12:34'), findsOneWidget);
    await tester.tap(find.byKey(const ValueKey('playlist-resume')));
    await tester.pump();
    expect(playlist!.resumes, [false]);
    expect(playlist!.starts, isEmpty);
    expect(tester.takeException(), isNull);
  });

  testWidgets('locating a saved entry keeps play from beginning available',
      (tester) async {
    await tester.runAsync(() =>
        PlaylistProgressService.forProfile(db, db.profileId)
            .save(_reference, _second, entries: _playlist.videos));
    await pump(tester, const PlaylistPlaybackActions(connected: true),
        loading: true, loadSession: _SnapshotLoader(complete: false));
    expect(find.text('Finding where you left off…'), findsOneWidget);
    expect(find.text('Play from beginning'), findsOneWidget);
    expect(find.byKey(const ValueKey('playlist-resume')), findsNothing);
    expect(find.byKey(const ValueKey('playlist-retry')), findsNothing);
    expect(find.textContaining('no longer available'), findsNothing);
  });

  testWidgets('failed resume lookup offers one retry without starting playback',
      (tester) async {
    await tester.runAsync(() =>
        PlaylistProgressService.forProfile(db, db.profileId)
            .save(_reference, _second, entries: _playlist.videos));
    await pump(tester, const PlaylistPlaybackActions(autofocus: true),
        error: 'offline', loadSession: _SnapshotLoader(complete: false));
    expect(find.text('Couldn’t load your saved place.'), findsOneWidget);
    expect(find.textContaining('no longer available'), findsNothing);
    await tester.tap(find.byKey(const ValueKey('playlist-retry')));
    await tester.pump();
    expect(playlist!.retries, 1);
    expect(playlist!.resumes, isEmpty);
    expect(playlist!.starts, isEmpty);
  });

  testWidgets('shared playback actions honor TV callbacks and audio mode',
      (tester) async {
    final starts = <bool?>[];
    final resumes = <bool>[];
    await pump(
        tester,
        PlaylistPlaybackActions(
          onPlayFromBeginning: (audio) async => starts.add(audio),
          onResume: (missing) async => resumes.add(missing),
        ),
        resume: const PlaylistResumeTarget(1, _second, missing: true));
    await tester.tap(find.byIcon(Icons.audiotrack));
    await tester
        .tap(find.byKey(const ValueKey('playlist-play-from-beginning')));
    await tester.tap(find.byKey(const ValueKey('playlist-resume')));
    await tester.pump();
    expect(starts, [true, null]);
    expect(resumes, [true]);
    expect(playlist!.starts, isEmpty);
    expect(playlist!.resumes, isEmpty);
    expect(tester.takeException(), isNull);
  });

  testWidgets('checkpoint refresh rechecks playback and queue eligibility',
      (tester) async {
    await pump(tester, const PlaylistPlaybackActions());
    expect(find.byIcon(Icons.playlist_add), findsOneWidget);
    playlist!.readyToPlay = false;
    playbackHistoryRevision.value++;
    await tester.pump();
    final start = tester.widget<OutlinedButton>(
        find.byKey(const ValueKey('playlist-play-from-beginning')));
    expect(start.onPressed, isNull);
    expect(find.byIcon(Icons.playlist_add), findsNothing);
    expect(tester.takeException(), isNull);
  });

  testWidgets('missing resume asks through a separate next available action',
      (tester) async {
    await pump(tester, const PlaylistPlaybackActions(),
        resume: const PlaylistResumeTarget(1, _second, missing: true));
    expect(find.text('Continue with next available'), findsOneWidget);
    expect(find.textContaining('no longer available'), findsOneWidget);
    expect(playlist!.resumes, isEmpty);
    await tester.tap(find.byKey(const ValueKey('playlist-resume')));
    await tester.pump();
    expect(playlist!.resumes, [true]);
    expect(tester.takeException(), isNull);
  });

  testWidgets('playlist failure offers retry while retaining play action',
      (tester) async {
    await pump(tester, const PlaylistPlaybackActions(), error: 'offline');
    await tester.tap(find.byKey(const ValueKey('playlist-retry')));
    await tester.pump();
    expect(playlist!.retries, 1);
    await tester
        .tap(find.byKey(const ValueKey('playlist-play-from-beginning')));
    await tester.pump();
    expect(playlist!.starts, [null]);
    expect(tester.takeException(), isNull);
  });

  testWidgets('phone preserves repeated entries and scrolls on a short screen',
      (tester) async {
    final selected = <String?>[];
    await pump(
      tester,
      PlaylistInnerView(
        canDeleteVideos: false,
        openVideo: (_, video) => selected.add(video.queueEntryId),
        removeVideoFromPlaylist: (_, __) {},
      ),
      size: const Size(390, 360),
    );
    await tester.scrollUntilVisible(find.text('Second occurrence'), 100);
    await tester.tap(find.text('Second occurrence'));
    await tester.pump();
    expect(selected, ['occurrence-2']);
    expect(find.byKey(const ValueKey('playlist-entry-occurrence-1')),
        findsOneWidget);
    expect(find.byKey(const ValueKey('playlist-entry-occurrence-2')),
        findsOneWidget);
    expect(tester.takeException(), isNull);
  });

  testWidgets('playlist row holds expose removal without destructive swipes',
      (tester) async {
    final removed = <String?>[];
    await pump(
        tester,
        PlaylistInnerView(
          canDeleteVideos: true,
          openVideo: (_, __) {},
          removeVideoFromPlaylist: (_, video) =>
              removed.add(video.queueEntryId),
        ));
    final row = find.byKey(const ValueKey('playlist-entry-occurrence-2'));
    await tester.scrollUntilVisible(row, 100);
    await tester.drag(row, const Offset(-340, 0));
    await tester.pumpAndSettle();
    await tester.drag(row, const Offset(340, 0));
    await tester.pumpAndSettle();
    expect(removed, isEmpty);
    await tester.longPress(row);
    await tester.pumpAndSettle();
    expect(find.text('Remove from playlist'), findsOneWidget);
    expect(removed, isEmpty);
    await tester.tap(find.text('Remove from playlist'));
    await tester.pumpAndSettle();
    expect(removed, ['occurrence-2']);
    expect(tester.takeException(), isNull);
  });

  for (final tablet in [false, true]) {
    testWidgets(
        'the ${tablet ? 'tablet' : 'phone'} finder belongs to the skipped occurrence',
        (tester) async {
      player.markSecondOccurrenceSkipped();
      const screen =
          PlaylistViewScreen(playlist: _playlist, canDeleteVideos: false);
      await pump(
          tester,
          tablet
              ? TabletPlaylistInnerView(
                  canDeleteVideos: false,
                  openVideo: screen.openVideo,
                  removeVideoFromPlaylist: (_, __) {})
              : PlaylistInnerView(
                  canDeleteVideos: false,
                  openVideo: screen.openVideo,
                  removeVideoFromPlaylist: (_, __) {}),
          size: tablet ? const Size(1024, 500) : const Size(390, 650));
      final row = find.byKey(
          ValueKey(tablet ? 'occurrence-2' : 'playlist-entry-occurrence-2'));
      if (!tablet) await tester.scrollUntilVisible(row, 100);
      expect(
          find.descendant(of: row, matching: find.text('Find another version')),
          findsOneWidget);
      expect(find.text('Find another version'), findsOneWidget);
      await tester.tap(find.text('Second occurrence'));
      await tester.pumpAndSettle();
      expect(
          find.descendant(
              of: find.byType(BottomSheet),
              matching: find.text('Find another version')),
          findsOneWidget);
      expect(tester.takeException(), isNull);
    });
  }

  testWidgets('tablet keeps duplicate occurrences independently selectable',
      (tester) async {
    final selected = <Video>[];
    await pump(
      tester,
      TabletPlaylistInnerView(
        canDeleteVideos: false,
        openVideo: (_, video) => selected.add(video),
        removeVideoFromPlaylist: (_, __) {},
      ),
      size: const Size(1024, 500),
      loading: true,
    );
    await tester.tap(find.text('First occurrence'));
    await tester.tap(find.text('Second occurrence'));
    await tester.pump();
    expect(selected.map((item) => item.queueEntryId),
        ['occurrence-1', 'occurrence-2']);
    final refreshed = _first.copyWith(title: 'Updated first');
    playlist!.replaceEntries([refreshed, _second]);
    await tester.pump();
    await tester.tap(find.text(refreshed.title!));
    expect(selected.last, refreshed);
    expect(tester.takeException(), isNull);
  });

  for (final tablet in [false, true]) {
    testWidgets(
        '${tablet ? 'tablet' : 'phone'} playlist chooser verifies and opens the selected occurrence in its queue',
        (tester) async {
      final selected = <String?>[];
      final originalService = service;
      final probe = _PlaylistProbe();
      service = probe;
      addTearDown(() => service = originalService);
      player.instanceChoices = [_choice];
      final restricted =
          WatchVideoSelection.bind(_first.copyWith(isListed: false), _origin);
      final provisional =
          WatchVideoSelection.bindProvisionalPlaylistMember(_second, _origin);
      final entries = [restricted, provisional];
      final loader = _SnapshotLoader(
          complete: true, hasWatchSource: true, videos: entries);
      await pump(
          tester,
          tablet
              ? TabletPlaylistInnerView(
                  canDeleteVideos: false,
                  openVideo: (_, video) => selected.add(video.queueEntryId),
                  removeVideoFromPlaylist: (_, __) {})
              : PlaylistInnerView(
                  canDeleteVideos: false,
                  openVideo: (_, video) => selected.add(video.queueEntryId),
                  removeVideoFromPlaylist: (_, __) {}),
          size: tablet ? const Size(1024, 500) : const Size(390, 650),
          data: _playlist.copyWith(videos: entries),
          loadSession: loader);
      final choose = find.text('Play on another instance…');
      final second = find.text('Second occurrence');
      if (!tablet) await tester.scrollUntilVisible(second, 100);
      probe.confirmed = false;
      await tester.longPress(second);
      await tester.pumpAndSettle();
      expect(choose, findsOneWidget);
      expect(probe.requests, isEmpty);
      await tester.tap(choose);
      await tester.pumpAndSettle();
      await tester.pump(const Duration(seconds: 3));
      await tester.pumpAndSettle();
      expect(
          find.text(
              'Instance switching is temporarily unavailable. Try again shortly.'),
          findsOneWidget);
      expect(find.byType(AlertDialog), findsNothing);
      expect(player.instanceRequests, isEmpty);
      expect(probe.requests, [provisional]);

      await tester.pump(const Duration(seconds: 4));
      await tester.pumpAndSettle();
      probe.confirmed = true;
      await tester.longPress(second);
      await tester.pumpAndSettle();
      expect(choose, findsOneWidget);
      expect(probe.requests, [provisional]);
      await tester.tap(choose);
      await tester.pumpAndSettle();
      expect(find.byType(AlertDialog), findsOneWidget);
      expect(selected, isEmpty);
      expect(probe.requests, [provisional, provisional]);
      expect(player.instanceRequests, ['occurrence-2']);
      await tester
          .tap(find.byKey(const ValueKey(('playback-instance-choice', 0))));
      await tester.pumpAndSettle();
      final (started, instance, reference, index, scope) =
          player.instanceStarts.single;
      expect(started, [restricted, _second.copyWith(isListed: true)]);
      expect(instance, _choice);
      expect(reference, _reference);
      expect(index, 1);
      expect(scope, same(loader));

      final first = find.text('First occurrence');
      await tester.ensureVisible(first);
      await tester.longPress(first);
      await tester.pumpAndSettle();
      expect(choose, findsOneWidget);
      expect(
          find.text(
              'This item is limited to its original instance or account.'),
          findsOneWidget);
      await tester.tap(choose);
      await tester.pumpAndSettle();
      expect(find.byType(AlertDialog), findsNothing);
      expect(probe.requests, [provisional, provisional]);
      expect(player.instanceStarts, hasLength(1));
      expect(tester.takeException(), isNull);
    });
  }

  testWidgets(
      'tablet reveals a filtered entry before playing its revealed copy',
      (tester) async {
    final selected = <Video>[];
    await pump(
      tester,
      TabletPlaylistInnerView(
        canDeleteVideos: false,
        openVideo: (_, video) => selected.add(video),
        removeVideoFromPlaylist: (_, __) {},
      ),
      size: const Size(1024, 500),
      data: _playlist
          .copyWith(videos: [_first.copyWith(filtered: true), _second]),
    );

    await tester.tap(find.text('Tap to reveal'));
    await tester.pump();
    expect(selected, isEmpty);
    expect(find.text('Tap to reveal'), findsNothing);

    await tester.tap(find.text('First occurrence'));
    await tester.pump();
    expect(selected, hasLength(1));
    expect(selected.single.queueEntryId, 'occurrence-1');
    expect(selected.single.filtered, isFalse);
    expect(playlist!.state.playlist.videos.first.filtered, isTrue);
    expect(tester.takeException(), isNull);
  });

  for (final snapshot in [
    (
      name: 'cached previews after refresh fails',
      ready: false,
      complete: false
    ),
    (name: 'partial pages after loading fails', ready: true, complete: false),
  ]) {
    testWidgets('playlist download rejects ${snapshot.name}', (tester) async {
      late BuildContext context;
      await pump(tester, Builder(builder: (value) {
        context = value;
        return const SizedBox.shrink();
      }),
          error: 'offline',
          readyToPlay: snapshot.ready,
          loadSession: _SnapshotLoader(complete: snapshot.complete));

      await const PlaylistViewScreen(
              playlist: _playlist, canDeleteVideos: false)
          .downloadPlaylist(context);
      await tester.pump();
      expect(downloads.queued, isEmpty);
      expect(tester.takeException(), isNull);
    });
  }

  for (final nested in [false, true]) {
    testWidgets(
        'pending playlist download keeps a newer dialog in front (nested: $nested)',
        (tester) async {
      await tester.runAsync(() => db.upsertServer(_origin));
      late BuildContext context;
      final origin = Builder(builder: (value) {
        context = value;
        return const SizedBox.shrink();
      });
      await pump(
          tester,
          nested
              ? Navigator(
                  onGenerateRoute: (_) =>
                      MaterialPageRoute<void>(builder: (_) => origin))
              : origin,
          loadSession: _SnapshotLoader(complete: true));
      const screen =
          PlaylistViewScreen(playlist: _playlist, canDeleteVideos: false);
      final download = screen.downloadPlaylist(context);
      unawaited(showDialog<void>(
          context: context,
          builder: (_) => const AlertDialog(title: Text('Newer dialog'))));
      await tester.pumpAndSettle();
      expect(find.byType(BottomSheet), findsNothing);
      expect(find.text('Newer dialog').hitTestable(), findsOneWidget);
      expect(downloads.queued, isEmpty);
      await download;
    });
  }

  testWidgets('two playlist download requests present only one options sheet',
      (tester) async {
    await tester.runAsync(() => db.upsertServer(_origin));
    late BuildContext context;
    await pump(tester, Builder(builder: (value) {
      context = value;
      return const SizedBox.shrink();
    }), loadSession: _SnapshotLoader(complete: true));
    const screen =
        PlaylistViewScreen(playlist: _playlist, canDeleteVideos: false);
    final requests = [
      screen.downloadPlaylist(context),
      screen.downloadPlaylist(context)
    ];
    await tester.pumpAndSettle();
    expect(find.byType(BottomSheet, skipOffstage: false), findsOneWidget);
    Navigator.pop(tester.element(find.byType(BottomSheet)));
    await tester.pumpAndSettle();
    await Future.wait(requests);
    expect(downloads.queued, isEmpty);
    // Cancelling a picker permits a fresh request. Once confirmed, covering
    // the playlist must not revoke the callback used between batch entries.
    final confirmed = screen.downloadPlaylist(context);
    await tester.pumpAndSettle();
    await tester.tap(find.text('Download'));
    await tester.pumpAndSettle();
    await confirmed;
    unawaited(showDialog<void>(
        context: context,
        builder: (_) => const AlertDialog(title: Text('Later dialog'))));
    await tester.pumpAndSettle();
    expect(downloads.batchCurrent!(), isTrue);
    expect(downloads.queued, hasLength(1));
  });

  for (final fails in [false, true]) {
    testWidgets(
        'late playlist deletion preserves a newer dialog (failure: $fails)',
        (tester) async {
      late BuildContext context;
      await pump(tester, Builder(builder: (value) {
        context = value;
        return const SizedBox.shrink();
      }), loadSession: _SnapshotLoader(complete: true));
      final deleting = playlist!.deleting = Completer<void>();
      const PlaylistViewScreen(playlist: _playlist, canDeleteVideos: true)
          .deletePlayList(context);
      await tester.pumpAndSettle();
      final ok = AppLocalizations.of(context)!.ok;
      await tester.tap(find.widgetWithText(TextButton, ok));
      await tester.pumpAndSettle();
      unawaited(showDialog<void>(
          context: context,
          builder: (_) => const AlertDialog(title: Text('Newer dialog'))));
      await tester.pumpAndSettle();
      if (fails) {
        deleting.completeError(StateError('Failed'));
      } else {
        deleting.complete();
      }
      await tester.pumpAndSettle();
      expect(find.byType(AlertDialog), findsOneWidget);
      expect(find.text('Newer dialog').hitTestable(), findsOneWidget);
    });
  }

  testWidgets('complete playlist download queues each video once',
      (tester) async {
    await tester.runAsync(() async {
      await db
          .upsertServer(const Server(url: 'https://playlist-download.test'));
      await db.saveSetting(SettingsValue(useSponsorBlockSettingName, 'true'));
    });
    late BuildContext context;
    await pump(tester, Builder(builder: (value) {
      context = value;
      return const SizedBox.shrink();
    }), loadSession: _SnapshotLoader(complete: true));

    final downloading =
        const PlaylistViewScreen(playlist: _playlist, canDeleteVideos: false)
            .downloadPlaylist(context);
    await tester.pumpAndSettle();
    expect(find.text('Remove SponsorBlock segments'), findsNothing);
    await tester.tap(find.text('Audio only'));
    await tester.pumpAndSettle();
    final sponsorChoice =
        find.widgetWithText(CheckboxListTile, 'Remove SponsorBlock segments');
    expect(tester.widget<CheckboxListTile>(sponsorChoice).value, isTrue);
    await tester.tap(sponsorChoice);
    await tester.pumpAndSettle();
    await tester.tap(find.text('Download'));
    await tester.pumpAndSettle();
    await downloading;
    await tester.pump();
    expect(downloads.queued, [
      ['repeated']
    ]);
    expect(downloads.queuedAudioPolicy?.removeSponsorSegments, isFalse);
    expect(tester.takeException(), isNull);
  });

  testWidgets('read-only playlist entries retain details and queue actions',
      (tester) async {
    await pump(
      tester,
      PlaylistInnerView(
        canDeleteVideos: false,
        openVideo: (_, __) {},
        removeVideoFromPlaylist: (_, __) {},
      ),
    );
    await tester.tap(find.byType(PlaylistEntryMenu).first);
    await tester.pumpAndSettle();
    expect(find.text('View details'), findsOneWidget);
    expect(find.byIcon(Icons.playlist_add), findsWidgets);
    expect(find.byIcon(Icons.delete_outline), findsNothing);
    expect(tester.takeException(), isNull);
  });

  testWidgets('bulk options keep each captured account after selection changes',
      (tester) async {
    const first = Server(url: 'https://playlist-download.test', id: 'first');
    const second = Server(url: 'https://playlist-download.test', id: 'second');
    await tester.runAsync(() async {
      await db.upsertServer(first);
      await db.upsertServer(second);
    });
    final data = _playlist.copyWith(videos: [
      WatchVideoSelection.bind(_first, first),
      WatchVideoSelection.bind(_second.copyWith(videoId: 'another'), second),
    ]);
    late BuildContext context;
    await pump(tester, Builder(builder: (value) {
      context = value;
      return const SizedBox.shrink();
    }), data: data, loadSession: _SnapshotLoader(complete: true));

    final downloading =
        PlaylistViewScreen(playlist: data, canDeleteVideos: false)
            .downloadPlaylist(context);
    await tester.pumpAndSettle();
    await tester.runAsync(() => db.useServer(second));
    await tester.tap(find.text('Download'));
    await tester.pumpAndSettle();
    await downloading;
    expect(
        downloads.queuedSourcePlans.values
            .map((plan) => plan.accounts[plan.startIndex].accountId),
        [first.accountId, second.accountId]);
  });

  testWidgets('cached previews wait for refresh before playback or queuing',
      (tester) async {
    final selected = <String?>[];
    await pump(
      tester,
      PlaylistInnerView(
        canDeleteVideos: false,
        openVideo: (_, video) => selected.add(video.queueEntryId),
        removeVideoFromPlaylist: (_, __) {},
      ),
      loading: true,
      readyToPlay: false,
    );
    final play = tester.widget<OutlinedButton>(
        find.byKey(const ValueKey('playlist-play-from-beginning')));
    expect(play.onPressed, isNull);
    await tester.tap(find.text('First occurrence'));
    expect(selected, isEmpty);
    await tester.tap(find.byType(PlaylistEntryMenu).first);
    await tester.pump(const Duration(milliseconds: 400));
    final queueItem = tester.widget<ListTile>(find.ancestor(
        of: find.byIcon(Icons.playlist_add), matching: find.byType(ListTile)));
    expect(queueItem.enabled, isFalse);
    expect(tester.takeException(), isNull);
  });
}
