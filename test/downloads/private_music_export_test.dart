import 'dart:async';
import 'dart:collection';
import 'dart:io';
import 'dart:ui' show PointerDeviceKind;

import 'package:clipious/app/states/app.dart';
import 'package:clipious/downloads/models/download_formats.dart';
import 'package:clipious/downloads/models/downloaded_video.dart';
import 'package:clipious/downloads/models/music_download_format.dart';
import 'package:clipious/downloads/models/music_offline_policy.dart';
import 'package:clipious/downloads/states/download_manager.dart';
import 'package:clipious/downloads/services/download_mux.dart';
import 'package:clipious/downloads/services/download_stop_pending.dart';
import 'package:clipious/downloads/views/components/download_folder.dart';
import 'package:clipious/downloads/views/components/downloaded_video.dart';
import 'package:clipious/downloads/views/screens/download_manager.dart';
import 'package:clipious/globals.dart';
import 'package:clipious/home/models/db/home_layout.dart';
import 'package:clipious/l10n/generated/app_localizations.dart';
import 'package:clipious/music/views/components/music_offline_filter.dart';
import 'package:clipious/player/states/player.dart';
import 'package:clipious/utils/sembast_sqflite_database.dart';
import 'package:clipious/videos/models/ided_video.dart';
import 'package:clipious/videos/models/music_metadata.dart';
import 'package:clipious/videos/models/sponsor_segment.dart';
import 'package:clipious/videos/models/sponsor_segment_types.dart';
import 'package:clipious/videos/models/video_chapter.dart';
import 'package:clipious/videos/views/components/compact_video.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_bloc/flutter_bloc.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:dio/dio.dart';

const _song = DownloadedVideo(
  videoId: 'abcdefghijk',
  title: 'Test song',
  musicMetadata: MusicMetadata(title: 'Test song', artist: 'Artist'),
  audioOnly: true,
  downloadComplete: true,
  lengthSeconds: 180,
  quality: 'audio',
);

class _App extends AppCubit {
  _App() : super(AppState(0, null, HomeLayout())) {
    intentDataStreamSubscription = const Stream.empty().listen((_) {});
  }

  @override
  void initState() {}

  @override
  void onReady() {}
}

class _Player extends Cubit<PlayerState> implements PlayerCubit {
  _Player() : super(PlayerState.init(null));

  final plays = <List<DownloadedVideo>>[];

  @override
  int get playlistGeneration => 0;

  @override
  int musicSelectionRequestRevision = 0;

  @override
  bool canAddMusicRequest(IdedVideo entry) => false;

  @override
  Future<void> playOfflineVideos(
    List<DownloadedVideo> videos, {
    int startIndex = 0,
    bool fromMusic = false,
    bool songTap = false,
  }) async {
    plays.add(videos);
  }

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

class _RemovalApproval extends Fake implements MusicDownloadDeletionApproval {
  _RemovalApproval(List<DownloadedVideo> rows) : rows = List.unmodifiable(rows);

  final List<DownloadedVideo> rows;
}

class _CountingFiles extends UnmodifiableListView<DownloadedVideo> {
  _CountingFiles(super.source);
  int reads = 0;

  @override
  DownloadedVideo operator [](int index) {
    reads++;
    return super[index];
  }
}

class _Downloads extends Cubit<DownloadManagerState>
    implements DownloadManagerCubit {
  _Downloads() : super(const DownloadManagerState());

  final sourceNames = <String, String>{};
  final requests = <DownloadedVideo>[];
  final editedRequests = <DownloadedVideo>[];
  late final editedResult = Completer<bool>();
  late final result = Completer<bool>();
  final destinations = <String>[];
  DateTime? retryAt;
  bool stopPending = false;
  final actions = <String>[];
  final approvedRemovals = <List<DownloadedVideo>>[];

  @override
  String? sourceName(DownloadedVideo video, String accountId) =>
      sourceNames[accountId];

  Object job = Object();

  @override
  bool Function() captureDownloadControl(DownloadedVideo video) {
    final original = job;
    return () => original == job;
  }

  @override
  Future<bool> Function() captureVideoDeletion(DownloadedVideo video) {
    final current = captureDownloadControl(video);
    return () async {
      if (!current()) return false;
      actions.add('delete');
      return true;
    };
  }

  @override
  bool canPlayAll() => false;

  @override
  Future<bool> verifyPlaybackFile(DownloadedVideo video) async => true;

  Completer<List<DownloadedVideo>>? validation;
  List<DownloadedVideo>? validating;

  @override
  Future<List<DownloadedVideo>> availableForPlayback(
      Iterable<DownloadedVideo> rows) {
    validating = rows.toList();
    return validation?.future ?? Future.value(validating!);
  }

  @override
  bool isMusicDownloadRequiredByPlaylist(String videoId) => false;

  @override
  _RemovalApproval captureMusicDeletion(List<DownloadedVideo> selection) =>
      _RemovalApproval(selection);

  @override
  Future<int> deleteMusicSelection(
    MusicDownloadDeletionApproval approval, {
    required bool Function() isCurrent,
  }) async {
    if (!isCurrent()) return 0;
    final selected = (approval as _RemovalApproval).rows;
    approvedRemovals.add(selected);
    emit(
      state.copyWith(
        videos: state.videos.where((row) => !selected.contains(row)).toList(),
      ),
    );
    return selected.length;
  }

  void setPending(DownloadManagerState next) => emit(next);

  @override
  DateTime? retryAtFor(DownloadedVideo video) => retryAt;

  @override
  Future<void> pauseDownload(DownloadedVideo video) async {
    actions.add('pause');
    if (stopPending) throw const DownloadStopPending();
  }

  @override
  Future<void> retryDownload(DownloadedVideo video) async =>
      actions.add('resume');

  @override
  Future<void> retryWithoutSponsorBlock(DownloadedVideo video) async =>
      actions.add('full');

  @override
  Future<void> useDefaultFolder({bool audioOnly = false}) async {
    destinations.add(audioOnly ? 'audio-default' : 'video-default');
    emit(audioOnly
        ? state.copyWith(usePrivateAudioStorage: false)
        : state.copyWith(usePrivateStorage: false));
  }

  @override
  Future<void> usePrivateFolder({bool audioOnly = false}) async {
    destinations.add(audioOnly ? 'audio-private' : 'video-private');
    emit(audioOnly
        ? state.copyWith(usePrivateAudioStorage: true)
        : state.copyWith(usePrivateStorage: true));
  }

  @override
  Future<void> chooseFolder({bool audioOnly = false}) async {
    // A dismissed Android picker leaves the current selection in place.
    destinations.add(audioOnly ? 'audio-picker' : 'video-picker');
  }

  @override
  Future<bool> exportMusicWithoutSponsorSegments(DownloadedVideo video) {
    editedRequests.add(video);
    return editedResult.future;
  }

  @override
  Future<bool> exportMusic(DownloadedVideo video) {
    requests.add(video);
    return result.future;
  }

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  late _Downloads downloads;
  setUp(() async {
    db = await SembastSqfDb.createInMemory();
    downloads = _Downloads();
  });
  tearDown(() async {
    await downloads.close();
    await db.close();
  });

  Future<AppLocalizations> mount(WidgetTester tester, Widget body) async {
    await tester.pumpWidget(BlocProvider<DownloadManagerCubit>.value(
        value: downloads,
        child: MaterialApp(
            localizationsDelegates: AppLocalizations.localizationsDelegates,
            supportedLocales: AppLocalizations.supportedLocales,
            locale: const Locale('en'),
            home: Scaffold(body: body))));
    return AppLocalizations.of(tester.element(find.byType(Scaffold)))!;
  }

  Future<AppLocalizations> openSheet(WidgetTester tester, DownloadedVideo video,
      {bool mountRow = true}) async {
    final row = DownloadedVideoView(video: video);
    final locals = await mount(
        tester,
        mountRow
            ? row
            : Builder(
                builder: (context) => TextButton(
                      onPressed: () => row.openVideoSheet(context),
                      child: const Text('Options'),
                    )));
    await tester.tap(
        mountRow ? find.byTooltip(locals.downloads) : find.text('Options'));
    await tester.pumpAndSettle();
    return locals;
  }

  for (final retry in [false, true]) {
    testWidgets('download options ignore a replaced job (retry=$retry)',
        (tester) async {
      final locals = await openSheet(tester,
          _song.copyWith(downloadComplete: false, downloadFailed: retry));
      downloads.job = Object();
      await tester.tap(find.text(retry ? locals.retry : locals.pauseDownload));
      await tester.pumpAndSettle();
      expect(downloads.actions, isEmpty);
    });
  }

  testWidgets('download options bind Delete to the job present when opened',
      (tester) async {
    final video = _song.copyWith(downloadComplete: false);
    final locals = await openSheet(tester, video);
    downloads.job = Object();
    await tester.tap(find.text(locals.delete));
    await tester.pumpAndSettle();
    expect(downloads.actions, isEmpty);
    expect(find.text(locals.downloadsClearFailed), findsOneWidget);
    expect(find.text(locals.videoDeleted), findsNothing);

    await tester.tap(find.byTooltip(locals.downloads));
    await tester.pumpAndSettle();
    await tester.tap(find.text(locals.delete));
    await tester.pumpAndSettle();
    expect(downloads.actions, ['delete']);
  });

  for (final replaceSource in [false, true]) {
    testWidgets(
        replaceSource
            ? 'download transcript stops when a different source replaces it'
            : 'download options copy the retained captions of a chaptered video',
        (tester) async {
      final video = _song.copyWith(
        audioOnly: false,
        musicMetadata: null,
        accountId: 'original-account',
        container: DownloadContainer.webm,
        quality: '720p',
        captionLabel: 'English',
        chapters: const [
          VideoChapter(title: 'Introduction', start: Duration.zero),
          VideoChapter(title: 'Example', start: Duration(seconds: 20)),
        ],
      );
      final documents =
          Directory.systemTemp.createTempSync('videre-transcript');
      addTearDown(() => documents.deleteSync(recursive: true));
      const paths = MethodChannel('plugins.flutter.io/path_provider');
      final messenger =
          TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
      var replaceDuringLookup = false;
      messenger.setMockMethodCallHandler(paths, (_) async {
        if (replaceDuringLookup) {
          replaceDuringLookup = false;
          await db
              .upsertDownload(video.copyWith(accountId: 'replacement-account'));
        }
        return documents.path;
      });
      final copied = <String>[];
      messenger.setMockMethodCallHandler(SystemChannels.platform, (call) async {
        if (call.method == 'Clipboard.setData') {
          copied.add((call.arguments as Map)['text'] as String);
        }
        return null;
      });
      addTearDown(() {
        messenger.setMockMethodCallHandler(paths, null);
        messenger.setMockMethodCallHandler(SystemChannels.platform, null);
      });
      await tester.runAsync(() async {
        await db.upsertDownload(video);
        await File(await video.subtitlePath).writeAsString(
          'WEBVTT\n\n00:00:01.000 --> 00:00:02.000\nSaved caption.\n',
        );
      });
      final stored = db.getDownloadByVideoId(video.videoId)!;
      final reloaded = db.getDownloadByVideoId(video.videoId)!;
      expect(reloaded.chapters!.map((chapter) => chapter.title),
          ['Introduction', 'Example']);
      expect(reloaded.chapters!.first, isNot(same(stored.chapters!.first)));
      final locals = await openSheet(tester, stored);
      final action = tester.widget<ListTile>(
          find.widgetWithText(ListTile, locals.copyTranscript));
      replaceDuringLookup = replaceSource;
      await tester.runAsync(() async {
        await (action.onTap as Future<void> Function())();
      });
      await tester.pumpAndSettle();
      if (replaceSource) {
        expect(db.getDownloadByVideoId(video.videoId)!.accountId,
            'replacement-account');
        expect(copied, isEmpty);
        expect(find.text(locals.transcriptCopied), findsNothing);
      } else {
        expect(copied, ['Saved caption.']);
        expect(find.text(locals.transcriptCopied), findsOneWidget);
      }
    });
  }

  testWidgets('offline playback checks skip unchanged download records',
      (tester) async {
    final app = _App();
    addTearDown(app.close);
    final files = _CountingFiles(List.filled(500, _song));
    downloads.setPending(DownloadManagerState(videos: files));
    late MusicOfflineView view;
    await mount(
        tester,
        BlocProvider<AppCubit>.value(
            value: app,
            child: MusicOfflineFilter(
                videos: const [],
                builder: (_, current) {
                  view = current;
                  return const SizedBox();
                })));
    view.toggle();
    await tester.pumpAndSettle();
    final current = view.isCurrent;
    files.reads = 0;
    for (var tick = 0; tick < 3; tick++) {
      expect(current(), isTrue);
    }
    expect(files.reads, 0);
    downloads.setPending(downloads.state.copyWith(waitingForWifi: true));
    await tester.pump();
    expect(current(), isTrue);
    expect(files.reads, 0);
    downloads.setPending(downloads.state.copyWith(videos: const [_song]));
    expect(current(), isFalse);
    await tester.pumpAndSettle();
    expect(current(), isFalse);
    expect(view.isCurrent(), isTrue);
  });

  testWidgets('transfer progress only rebuilds its download row',
      (tester) async {
    final app = _App();
    addTearDown(app.close);
    final active = _song.copyWith(downloadComplete: false);
    final files = _CountingFiles([
      active,
      for (var i = 1; i < 500; i++)
        _song.copyWith(videoId: 'song${i.toString().padLeft(7, '0')}'),
    ]);
    downloads.setPending(DownloadManagerState(videos: files));
    await tester.pumpWidget(MultiBlocProvider(
      providers: [
        BlocProvider<AppCubit>.value(value: app),
        BlocProvider<DownloadManagerCubit>.value(value: downloads),
      ],
      child: const MaterialApp(
        localizationsDelegates: AppLocalizations.localizationsDelegates,
        supportedLocales: AppLocalizations.supportedLocales,
        home: DownloadManagerScreen(),
      ),
    ));
    await tester.pumpAndSettle();
    final locals = AppLocalizations.of(
        tester.element(find.byType(DownloadManagerScreen)))!;
    final idle = find.byWidgetPredicate((widget) =>
        widget is CompactVideo &&
        widget.offlineVideo?.videoId == 'song0000001');
    final original = tester.widget<CompactVideo>(idle);
    final token = CancelToken();
    files.reads = 0;
    for (final count in [10, 20, 30, 40]) {
      final progress = DownloadProgress(token, count: count, total: 100);
      downloads.setPending(downloads.state
          .copyWith(downloadProgresses: {active.videoId: progress}));
      await tester.pump();
      await tester.pump();
      expect(find.text(progress.label(locals)), findsOneWidget);
    }
    expect(files.reads, 0);
    expect(tester.widget<CompactVideo>(idle), same(original));
    downloads.setPending(downloads.state.copyWith(
        wifiOnly: true, waitingForWifi: true, downloadProgresses: const {}));
    await tester.pumpAndSettle();
    expect(find.text(locals.downloadsWaitingForWifi), findsNWidgets(2));
    downloads.setPending(const DownloadManagerState());
    await tester.pumpAndSettle();
    expect(find.text(locals.noDownloadedVideos), findsOneWidget);
  });

  Future<(_Player, AppLocalizations)> openDownloads(
      WidgetTester tester, List<DownloadedVideo> songs) async {
    final app = _App();
    final player = _Player();
    addTearDown(app.close);
    addTearDown(player.close);
    await tester.runAsync(() async {
      for (final row in songs) {
        await db.upsertDownload(row);
      }
    });
    downloads.setPending(DownloadManagerState(videos: songs));

    await tester.pumpWidget(
      MultiBlocProvider(
        providers: [
          BlocProvider<AppCubit>.value(value: app),
          BlocProvider<PlayerCubit>.value(value: player),
          BlocProvider<DownloadManagerCubit>.value(value: downloads),
        ],
        child: MaterialApp(
          localizationsDelegates: AppLocalizations.localizationsDelegates,
          supportedLocales: AppLocalizations.supportedLocales,
          locale: const Locale('en'),
          home: Scaffold(
            body: Builder(
              builder: (context) => TextButton(
                onPressed: () => Navigator.of(context).push<void>(
                  MaterialPageRoute(
                    builder: (_) => const DownloadManagerScreen(),
                  ),
                ),
                child: const Text('Open Downloads'),
              ),
            ),
          ),
        ),
      ),
    );
    await tester.tap(find.text('Open Downloads'));
    await tester.pumpAndSettle();
    final locals = AppLocalizations.of(
      tester.element(find.byType(DownloadManagerScreen)),
    )!;
    return (player, locals);
  }

  DownloadedVideo song(String id, String title) => _song.copyWith(
        videoId: id,
        title: title,
        musicMetadata: MusicMetadata(title: title, artist: 'Artist'),
      );

  for (final outcome in [
    'partial',
    'missing',
    'cancel',
    'edit',
    'replace',
    'different job',
    'different folder',
    'new playback'
  ]) {
    testWidgets('Downloads selected playback after file validation ($outcome)',
        (tester) async {
      final first = song('firstsong01', 'First song').copyWith(
          storageUri: 'content://media/external/audio/media/7',
          completedAt: DateTime.utc(2026),
          notificationTicket: 'original');
      final last = song('lastsong001', 'Last song');
      final (player, locals) = await openDownloads(tester, [first, last]);
      final validation =
          downloads.validation = Completer<List<DownloadedVideo>>();
      for (final label in [
        locals.musicQueueSelect,
        locals.musicQueueSelectAll,
        locals.musicPlaylistSelectionActions,
      ]) {
        await tester.tap(find.byTooltip(label));
        await tester.pumpAndSettle();
      }
      await tester.tap(find.text(locals.musicPlay));
      await tester.pumpAndSettle();
      final validating = downloads.validating!;
      expect(
          validating.map((row) => row.videoId), [first.videoId, last.videoId]);

      if (outcome == 'cancel') {
        await tester.binding.handlePopRoute();
      } else if (outcome == 'edit') {
        await tester.tap(find.text(first.title));
      } else if (outcome == 'new playback') {
        player.musicSelectionRequestRevision++;
      }
      DownloadedVideo missing(DownloadedVideo file) => file.copyWith(
          downloadComplete: false,
          downloadFailed: true,
          folderUri: file.storageUri == null
              ? null
              : 'content://media/external/audio/media',
          storageUri: null,
          completedAt: null);
      final rows = [
        switch (outcome) {
          'different job' =>
            missing(first).copyWith(notificationTicket: 'changed'),
          'different folder' => missing(first)
              .copyWith(folderUri: 'content://media/other/audio/media'),
          _ => missing(first),
        },
        switch (outcome) {
          'missing' => missing(last),
          'replace' => last.copyWith(accountId: 'replacement'),
          _ => last,
        },
      ];
      await tester.runAsync(() async {
        for (final row in rows) {
          await db.upsertDownload(row);
        }
      });
      downloads.setPending(DownloadManagerState(videos: rows));
      await tester.pumpAndSettle();
      validation.complete(
          [if (outcome != 'missing' && outcome != 'replace') validating.last]);
      await tester.pumpAndSettle();

      expect(player.plays, [
        if (outcome == 'partial') [validating.last]
      ]);
      expect(find.byType(SnackBar),
          outcome == 'missing' ? findsOneWidget : findsNothing);
    });
  }

  testWidgets(
      'Holding a downloaded song opens actions, explicit selection exits with Back and confirmation '
      'deletes only the chosen songs in display order', (tester) async {
    final first = song('firstsong01', 'First song');
    final middle = song('middlesong1', 'Middle song');
    final last = song('lastsong001', 'Last song');
    final (player, locals) = await openDownloads(tester, [first, middle, last]);

    Future<void> openDelete() async {
      await tester.tap(find.byTooltip(locals.musicPlaylistSelectionActions));
      await tester.pumpAndSettle();
      await tester.tap(find.text(locals.musicRemoveSelectedDownloads));
      await tester.pumpAndSettle();
      expect(find.byType(AlertDialog), findsOneWidget);
    }

    expect(find.byTooltip(locals.musicSongActions), findsNWidgets(3));
    await tester.tap(find.text(middle.title));
    expect(player.plays, [
      [middle],
    ]);

    await tester.longPress(find.text(last.title),
        kind: PointerDeviceKind.mouse);
    await tester.pumpAndSettle();
    expect(find.byKey(const ValueKey('music-song-play')), findsOneWidget);
    expect(find.text(locals.musicQueueSelected(1)), findsNothing);
    await tester.tap(find.text(locals.musicSelectSong));
    await tester.pumpAndSettle();
    expect(find.text(locals.musicQueueSelected(1)), findsOneWidget);
    await tester.tap(find.text(first.title));
    await tester.pumpAndSettle();
    expect(find.text(locals.musicQueueSelected(2)), findsOneWidget);
    expect(player.plays, [
      [middle],
    ]);
    await openDelete();
    await tester.tap(find.text(locals.cancel));
    await tester.pumpAndSettle();
    expect(downloads.approvedRemovals, isEmpty);
    expect(find.text(locals.musicQueueSelected(2)), findsOneWidget);

    await tester.tap(find.text(last.title));
    await tester.pumpAndSettle();
    expect(find.text(locals.musicQueueSelected(1)), findsOneWidget);
    await tester.binding.handlePopRoute();
    await tester.pumpAndSettle();
    expect(find.byType(DownloadManagerScreen), findsOneWidget);
    expect(find.text(locals.musicQueueSelected(1)), findsNothing);
    expect(find.byTooltip(locals.musicQueueSelect), findsOneWidget);

    await tester.tap(find.byTooltip(locals.musicSongActions).last);
    await tester.pumpAndSettle();
    expect(find.byKey(const ValueKey('music-song-play')), findsOneWidget);
    await tester.tap(find.text(locals.musicSelectSong));
    await tester.pumpAndSettle();
    expect(find.text(locals.musicQueueSelected(1)), findsOneWidget);
    await tester.tap(find.byTooltip(locals.musicQueueSelectAll));
    await tester.pumpAndSettle();
    expect(find.text(locals.musicQueueSelected(3)), findsOneWidget);
    await tester.tap(find.text(middle.title));
    await tester.pumpAndSettle();
    expect(find.text(locals.musicQueueSelected(2)), findsOneWidget);
    await openDelete();
    await tester.tap(find.text(locals.musicRemoveSelectedDownloads));
    await tester.pumpAndSettle();
    expect(downloads.approvedRemovals, [
      [first, last],
    ]);
    expect(find.text(first.title), findsNothing);
    expect(find.text(last.title), findsNothing);
    expect(find.text(middle.title), findsOneWidget);
    expect(player.plays, [
      [middle],
    ]);
    await tester.binding.handlePopRoute();
    await tester.pumpAndSettle();
    expect(find.text('Open Downloads'), findsOneWidget);
  });

  testWidgets(
      'audio destination distinguishes default and private and survives picker cancellation',
      (tester) async {
    await mount(
        tester,
        Builder(
            builder: (context) => TextButton(
                  onPressed: () => showDownloadFolder(context),
                  child: const Text('Destination'),
                )));
    await tester.tap(find.text('Destination'));
    await tester.pumpAndSettle();
    Finder audioOption(String name) =>
        find.byKey(ValueKey('download-folder-audio-$name'));
    void expectSelected(String name) {
      expect(
          find.descendant(
              of: audioOption(name),
              matching: find.byIcon(Icons.radio_button_checked)),
          findsOneWidget);
      expect(find.byIcon(Icons.radio_button_checked), findsNWidgets(2));
    }

    Future<void> choose(String name) async {
      final tile = audioOption(name);
      await tester.ensureVisible(tile);
      await tester.tap(tile);
      await tester.pumpAndSettle();
    }

    expectSelected('standard');
    final option = tester.widget(audioOption('standard'));
    downloads.setPending(downloads.state.copyWith(downloadProgresses: {
      _song.videoId: DownloadProgress(CancelToken(), count: 10, total: 100),
    }));
    await tester.pumpAndSettle();
    expect(tester.widget(audioOption('standard')), same(option));
    downloads.setPending(downloads.state.copyWith(
        folderUri: 'content://documents/tree/video', folderName: 'New folder'));
    await tester.pumpAndSettle();
    expect(find.text('New folder'), findsOneWidget);
    await choose('private');
    expectSelected('private');
    await choose('custom');
    expectSelected('private');
    await choose('standard');
    expectSelected('standard');
    expect(downloads.destinations,
        ['audio-private', 'audio-picker', 'audio-default']);
  });

  final export = find.byKey(ValueKey('export-music-${_song.videoId}'));
  for (final (reason, message) in [
    (
      DownloadFailureReason.unexpectedMedia,
      'The selected instance returned a response that Videre could not read as media.'
    ),
    (
      DownloadFailureReason.incompleteMedia,
      'The media transfer ended before Videre received the entire file.'
    ),
    (
      DownloadFailureReason.invalidRange,
      'The selected instance returned an invalid byte range for the media file.'
    ),
    (
      DownloadFailureReason.connection,
      'Could not connect to the selected instance or keep the connection open.'
    ),
  ]) {
    testWidgets(
        'Watch shows the saved ${reason.name} media failure without an HTTP status',
        (tester) async {
      final failed = _song.copyWith(
          downloadComplete: false,
          downloadFailed: true,
          downloadFailureReason: reason);
      final saved = failed.toJson();
      expect(saved['downloadFailureReason'], reason.name);
      final restored = DownloadedVideo.fromJson(saved);
      expect(restored.downloadFailureReason, reason);
      expect(restored.toJson(), saved);
      final locals = await openSheet(tester, restored, mountRow: false);
      expect(find.text(message), findsOneWidget);
      expect(find.text(locals.retry), findsOneWidget);
    });
  }

  testWidgets('failed backup identifies the last attempt and saved data source',
      (tester) async {
    downloads.sourceNames.addAll({'a': 'Primary', 'b': 'Backup'});
    final failed = _song.copyWith(
        downloadComplete: false,
        downloadFailed: true,
        downloadFailureReason: DownloadFailureReason.metadata,
        accountId: 'a',
        attemptedSourceIds: ['a', 'b']);
    await openSheet(tester, failed, mountRow: false);
    expect(find.text('Last attempt: Backup'), findsOneWidget);
    expect(find.text('Source for saved data: Primary'), findsOneWidget);
    expect(find.text('Instances tried: Primary, Backup'), findsOneWidget);

    await tester.tapAt(const Offset(4, 4));
    await tester.pumpAndSettle();
    await openSheet(tester, failed.copyWith(attemptedSourceIds: ['a']),
        mountRow: false);
    expect(find.text('Source: Primary'), findsOneWidget);
    expect(find.textContaining('Last attempt:'), findsNothing);
  });

  testWidgets(
      'Watch offers a separate full-audio retry after a SponsorBlock failure',
      (tester) async {
    final failed = _song.copyWith(
        downloadComplete: false,
        downloadFailed: true,
        downloadFailureReason: DownloadFailureReason.sponsorEdit,
        musicPolicy: const MusicOfflinePolicy());
    final locals = await openSheet(tester, failed);
    expect(find.text(locals.retry), findsOneWidget);
    await tester.tap(find.text(locals.downloadRetryWithoutSponsorBlock));
    await tester.pumpAndSettle();
    expect(downloads.actions, ['full']);
    await openSheet(tester,
        failed.copyWith(downloadFailureReason: DownloadFailureReason.transfer));
    expect(find.text(locals.downloadRetryWithoutSponsorBlock), findsNothing);
    await tester.tap(find.text(locals.retry));
    await tester.pumpAndSettle();
    expect(downloads.actions, ['full', 'resume']);
  });
  testWidgets(
      'a short download cooldown shows automatic retry and permits pause',
      (tester) async {
    final video = _song.copyWith(downloadComplete: false);
    downloads.setPending(DownloadManagerState(downloadProgresses: {
      video.videoId: DownloadProgress(CancelToken(),
          retryAt: DateTime.now().add(const Duration(seconds: 2))),
    }));
    final locals = await openSheet(tester, video);
    expect(find.text(locals.downloadRetryWaiting), findsOneWidget);
    expect(find.byType(CircularProgressIndicator), findsNothing);
    expect(find.text(locals.delete), findsOneWidget);
    await tester.tap(find.text(locals.pauseDownload));
    await tester.pumpAndSettle();
    expect(downloads.actions, ['pause']);
  });

  testWidgets('a download short on space can be retried or manually paused',
      (tester) async {
    final video = _song.copyWith(downloadComplete: false);
    final blocked = DownloadManagerState(
      videos: [video],
      networkConnected: false,
      spaceBlockedVideoIds: {video.videoId},
    );
    downloads.setPending(blocked);
    final locals = await openSheet(tester, video);
    expect(find.text(locals.downloadsWaitingForSpace), findsOneWidget);
    expect(find.text(locals.downloadsWaitingForNetwork), findsNothing);
    expect(find.text(locals.downloadFreeSpaceToResume), findsOneWidget);
    expect(find.text(locals.pauseDownload), findsOneWidget);

    await tester.tap(find.text(locals.downloadCheckSpace));
    await tester.pumpAndSettle();
    expect(downloads.actions, ['resume']);

    await tester.tap(find.byTooltip(locals.downloads));
    await tester.pumpAndSettle();
    await tester.tap(find.text(locals.pauseDownload));
    await tester.pumpAndSettle();
    expect(downloads.actions, ['resume', 'pause']);

    downloads.setPending(blocked.copyWith(pausedVideoIds: {video.videoId}));
    await tester.pumpAndSettle();
    expect(find.text(locals.downloadPaused), findsOneWidget);
    expect(find.text(locals.downloadsWaitingForSpace), findsNothing);
  });

  testWidgets('a stalled pause shows feedback after the options sheet closes',
      (tester) async {
    downloads.stopPending = true;
    final video = _song.copyWith(downloadComplete: false);
    final locals = await openSheet(tester, video);
    await tester.tap(find.text(locals.pauseDownload));
    await tester.pumpAndSettle();
    expect(find.text(locals.downloadStopPending), findsOneWidget);
    expect(downloads.actions, ['pause']);
  });

  testWidgets('a network wait clears when the connection returns',
      (tester) async {
    final video = _song.copyWith(downloadComplete: false);
    final blocked = DownloadManagerState(
      videos: [video],
      networkConnected: false,
    );
    downloads.setPending(blocked);
    final locals = await mount(tester, DownloadedVideoView(video: video));
    expect(find.text(locals.downloadsWaitingForNetwork), findsOneWidget);
    expect(find.byType(CircularProgressIndicator), findsNothing);

    downloads.setPending(blocked.copyWith(networkConnected: true));
    await tester.pump();
    expect(find.text(locals.downloadsWaitingForNetwork), findsNothing);
    expect(find.text(locals.downloadQueued), findsOneWidget);
    expect(downloads.actions, isEmpty);
  });

  testWidgets(
      'the paused row clears its resume deadline without another state change',
      (tester) async {
    final video = _song.copyWith(downloadComplete: false);
    downloads.retryAt = DateTime.now().add(const Duration(minutes: 2));
    downloads.setPending(DownloadManagerState(pausedVideoIds: {video.videoId}));
    final locals = await mount(tester, DownloadedVideoView(video: video));
    expect(find.textContaining('Paused. Resume after'), findsOneWidget);
    await tester.pump(const Duration(minutes: 2));
    expect(find.text(locals.downloadPaused), findsOneWidget);
    expect(find.textContaining('Paused. Resume after'), findsNothing);
    expect(downloads.actions, isEmpty);
  });

  testWidgets(
      'a paused download enables explicit resume when its cooldown ends',
      (tester) async {
    final video = _song.copyWith(downloadComplete: false);
    downloads.retryAt = DateTime.now().add(const Duration(minutes: 2));
    downloads.setPending(DownloadManagerState(pausedVideoIds: {video.videoId}));
    final locals = await openSheet(tester, video);
    ListTile resumeAction() => tester
        .widget<ListTile>(find.widgetWithText(ListTile, locals.resumeDownload));
    expect(find.textContaining('Paused. Resume after'), findsNWidgets(2));
    expect(resumeAction().enabled, isFalse);
    expect(find.text(locals.delete), findsOneWidget);
    await tester.pump(const Duration(minutes: 2));
    expect(resumeAction().enabled, isTrue);
    expect(downloads.actions, isEmpty);
    await tester.tap(find.text(locals.resumeDownload));
    await tester.pumpAndSettle();
    expect(downloads.actions, ['resume']);
  });

  for (final entry in [
    (
      label: 'unfinished music',
      video: _song.copyWith(downloadComplete: false),
      copy: false
    ),
    (
      label: 'published Music document',
      video: _song.copyWith(
          storageUri: 'content://exported/song',
          musicFormat: MusicDownloadFormat.mp3),
      copy: false
    ),
    (
      label: 'private video',
      video: _song.copyWith(audioOnly: false),
      copy: true
    ),
    (
      label: 'private audio without music metadata',
      video: _song.copyWith(musicMetadata: null),
      copy: true
    ),
  ]) {
    testWidgets('Downloads sheet omits song export for ${entry.label}',
        (tester) async {
      // The untagged audio row normally starts a filesystem thumbnail poll.
      // Exercise its same sheet builder without mounting that unrelated image.
      final locals = await openSheet(tester, entry.video,
          mountRow: entry.video.musicMetadata != null);
      expect(export, findsNothing);
      expect(find.text(locals.copyToDownloadFolder),
          entry.copy ? findsOneWidget : findsNothing);
      expect(downloads.requests, isEmpty);
    });
  }

  testWidgets(
      'Original is selected by default and an edit failure offers the original',
      (tester) async {
    final video = _song.copyWith(sponsorSegments: [
      SponsorSegment('skip', [2, 5], SponsorSegmentType.sponsor),
    ]);
    final locals = await openSheet(tester, video);
    await tester.tap(export);
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 400));
    final group = find.byType(RadioGroup<bool>);
    final edit = find.widgetWithText(
        RadioListTile<bool>, locals.musicDownloadExportEdited);
    final confirm =
        find.widgetWithText(FilledButton, locals.musicDownloadExportConfirm);
    expect(tester.widget<RadioGroup<bool>>(group).groupValue, isFalse);
    expect(find.text(locals.musicDownloadExportOriginal), findsOneWidget);
    expect(downloads.requests, isEmpty);
    expect(downloads.editedRequests, isEmpty);
    final originalConfirmLocation = tester.getCenter(confirm);

    await tester.tap(edit);
    await tester.pump();
    expect(tester.widget<RadioGroup<bool>>(group).groupValue, isTrue);
    expect(tester.getCenter(confirm), originalConfirmLocation);
    expect(downloads.editedRequests, isEmpty);
    await tester.tap(confirm);
    await tester.pump();
    expect(downloads.editedRequests, [video]);
    expect(downloads.requests, isEmpty);

    downloads.editedResult.completeError(const NoSponsorAudioSegments());
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 400));
    expect(
        find.text(locals.musicDownloadExportNoSponsorSegments), findsOneWidget);
    expect(downloads.requests, isEmpty);
    await tester.tap(find.text(locals.musicDownloadExportOriginal));
    await tester.pump();
    expect(downloads.requests, [video]);
    downloads.result.complete(true);
    await tester.pumpAndSettle();
    expect(find.text(locals.musicDownloadExported), findsOneWidget);
    expect(tester.takeException(), isNull);
  });

  testWidgets('published Music offers an edit without a duplicate original',
      (tester) async {
    final video = _song.copyWith(
      storageUri: 'content://media/external_primary/audio/media/81',
      folderUri: 'content://media/external_primary/audio/media',
      musicFormat: MusicDownloadFormat.mp3,
      sponsorSegments: [
        SponsorSegment('skip', [2, 5], SponsorSegmentType.sponsor)
      ],
    );
    final locals = await openSheet(tester, video);
    await tester.tap(export);
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 400));
    final dialog = find.byType(AlertDialog);
    final confirm = find.descendant(
        of: dialog, matching: find.text(locals.musicDownloadExportEdited));
    expect(find.text(locals.musicDownloadExportOriginal), findsNothing);
    expect(downloads.editedRequests, isEmpty);
    await tester.tap(confirm);
    await tester.pump();
    expect(downloads.editedRequests, [video]);
    expect(downloads.requests, isEmpty);
    downloads.editedResult.completeError(const FormatException());
    await tester.pumpAndSettle();
    expect(
        find.text(locals.musicDownloadExportSponsorEditFailed), findsOneWidget);
    expect(find.text(locals.musicDownloadExportOriginal), findsNothing);
    expect(downloads.requests, isEmpty);
  });

  testWidgets('edited export choice survives a dialog route rebuild',
      (tester) async {
    final video = _song.copyWith(sponsorSegments: [
      SponsorSegment('skip', [2, 5], SponsorSegmentType.sponsor),
    ]);
    final action = MusicDownloadExportAction(video: video, compact: true);
    final locals = await mount(tester, action);
    await tester.tap(export);
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 400));
    final edit = find.widgetWithText(
        RadioListTile<bool>, locals.musicDownloadExportEdited);
    final group = find.byType(RadioGroup<bool>);
    await tester.tap(edit);
    await tester.pump();
    expect(tester.widget<RadioGroup<bool>>(group).groupValue, isTrue);

    // Updating the root Navigator makes it rebuild the existing dialog page.
    await mount(tester, action);
    await tester.pump();
    expect(tester.widget<RadioGroup<bool>>(group).groupValue, isTrue);
    await tester.tap(
        find.widgetWithText(FilledButton, locals.musicDownloadExportConfirm));
    await tester.pump();
    expect(downloads.editedRequests, [video]);
    expect(downloads.requests, isEmpty);
    downloads.editedResult.complete(true);
    await tester.pumpAndSettle();
    expect(find.text(locals.musicDownloadExportEditedSuccess), findsOneWidget);
  });

  testWidgets('export selection and confirmation fit a small large-text screen',
      (tester) async {
    tester.view.devicePixelRatio = 1;
    tester.view.physicalSize = const Size(320, 420);
    tester.platformDispatcher.textScaleFactorTestValue = 2;
    addTearDown(tester.view.resetDevicePixelRatio);
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.platformDispatcher.clearTextScaleFactorTestValue);
    final video = _song.copyWith(sponsorSegments: [
      SponsorSegment('skip', [2, 5], SponsorSegmentType.sponsor),
    ]);
    final locals = await mount(
        tester, MusicDownloadExportAction(video: video, compact: true));
    await tester.tap(export);
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 400));

    final edit = find.widgetWithText(
        RadioListTile<bool>, locals.musicDownloadExportEdited);
    final radio = find.descendant(of: edit, matching: find.byType(Radio<bool>));
    await tester.ensureVisible(radio);
    await tester.tap(radio);
    await tester.pump();
    expect(
        tester
            .widget<RadioGroup<bool>>(find.byType(RadioGroup<bool>))
            .groupValue,
        isTrue);
    final confirm =
        find.widgetWithText(FilledButton, locals.musicDownloadExportConfirm);
    expect(confirm.hitTestable(), findsOneWidget);
    await tester.tap(confirm);
    await tester.pump();
    expect(downloads.editedRequests, [video]);
    expect(downloads.requests, isEmpty);
    downloads.editedResult.complete(true);
    await tester.pumpAndSettle();
    expect(tester.takeException(), isNull);
  });

  for (final (source, video, outcome) in [
    (
      'legacy shared document',
      _song.copyWith(storageUri: 'content://legacy/song'),
      'success'
    ),
    (
      'tagged private song',
      _song.copyWith(musicFormat: MusicDownloadFormat.mp3),
      'cancel'
    ),
    ('private song', _song, 'error'),
  ]) {
    testWidgets('$source export handles $outcome once', (tester) async {
      final locals = await openSheet(tester, video);
      expect(export, findsOneWidget);
      expect(find.text(locals.exportMusicDownload), findsOneWidget);
      expect(find.text(locals.copyToDownloadFolder), findsNothing);
      await tester.tap(export);
      await tester.pump();
      expect(downloads.requests, [video]);
      expect(tester.widget<ListTile>(export).enabled, isFalse);
      await tester.tap(export, warnIfMissed: false);
      await tester.pump();
      expect(downloads.requests, [video]);
      expect(find.byType(SnackBar), findsNothing);

      if (outcome == 'error') {
        downloads.result.completeError(StateError('private test detail'));
      } else {
        downloads.result.complete(outcome == 'success');
      }
      await tester.pump();
      await tester.pumpAndSettle();
      expect(find.text(locals.musicDownloadExported),
          outcome == 'success' ? findsOneWidget : findsNothing);
      expect(find.text(locals.musicDownloadExportFailed),
          outcome == 'error' ? findsOneWidget : findsNothing);
      if (outcome == 'cancel') expect(find.byType(SnackBar), findsNothing);
      if (outcome != 'error') expect(export, findsNothing);
      expect(tester.takeException(), isNull);
    });
  }
}
