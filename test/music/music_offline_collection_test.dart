import 'package:clipious/app/states/app.dart';
import 'package:clipious/downloads/models/download_formats.dart';
import 'package:clipious/downloads/models/download_playback_provenance.dart';
import 'package:clipious/downloads/models/downloaded_video.dart';
import 'package:clipious/downloads/services/explicit_music_download.dart';
import 'package:clipious/globals.dart';
import 'package:clipious/home/models/db/home_layout.dart';
import 'package:clipious/music/services/cached_music.dart';
import 'package:clipious/music/services/music_offline_collection.dart';
import 'package:clipious/music/views/components/music_library_actions.dart';
import 'package:clipious/music/views/components/music_offline_filter.dart';
import 'package:clipious/settings/models/db/server.dart';
import 'package:clipious/settings/models/instance_activity_preferences.dart';
import 'package:clipious/utils/sembast_sqflite_database.dart';
import 'package:clipious/videos/models/adaptive_format.dart';
import 'package:clipious/videos/models/format_stream.dart';
import 'package:clipious/videos/models/ided_video.dart';
import 'package:clipious/videos/models/music_metadata.dart';
import 'package:clipious/videos/models/video.dart';
import 'package:clipious/videos/models/watch_video_selection.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_bloc/flutter_bloc.dart';
import 'package:flutter_test/flutter_test.dart';

const _server = Server(url: 'https://example.test', id: 'first', inUse: true);
const _folder = 'content://documents/tree/primary%3AMusic';
const _uri = '$_folder/document/primary%3AMusic%2Ffixture.webm';
const _metadata = MusicMetadata(title: 'Saved title', artist: 'An artist');
const _song = Video(
    videoId: 'exact-song', title: 'Saved title', musicMetadata: _metadata);
final _sha = 'a' * 64;
final _fileIdentity = 'b' * 64;

class _OfflineSession extends Cubit<AppState> implements AppCubit {
  _OfflineSession(super.initialState);

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

AdaptiveFormat _unlabelledAudio() => AdaptiveFormat(
    null,
    '128000',
    null,
    '${_server.url}/videoplayback?itag=251',
    '251',
    'audio/webm; codecs="opus"',
    '12345',
    '1700000000000',
    'RECTANGULAR',
    'webm',
    'opus',
    null,
    null);

DownloadedVideo _download() {
  final audio = _unlabelledAudio();
  return DownloadedVideo(
    videoId: _song.videoId,
    title: 'Original title',
    musicMetadata: _metadata,
    accountId: _server.accountId,
    audioOnly: true,
    downloadComplete: true,
    container: DownloadContainer.webm,
    folderUri: _folder,
    storageUri: _uri,
    playbackProvenance: DownloadPlaybackProvenance.create(
      video: _song.copyWith(adaptiveFormats: [audio]),
      server: _server,
      audioOnly: true,
      container: DownloadContainer.webm,
      audio: audio,
      byteLength: 50,
      sha256: _sha,
    )!,
    lengthSeconds: 20,
    quality: 'audio',
  );
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  const downloadChannel = MethodChannel('videre/download_storage');
  const cacheChannel = MethodChannel('videre/proxy');
  const deviceChannel =
      MethodChannel('com.github.dvbeckwitt.videre/local_music');
  final messenger =
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
  late SembastSqfDb database;
  late AppState session;
  late int downloadProbes;
  late String? fileIdentity;
  late List<Object?> cachedSongs;

  setUp(() async {
    debugDefaultTargetPlatformOverride = TargetPlatform.android;
    database = await SembastSqfDb.createInMemory();
    db = database;
    await database.upsertServer(_server);
    session = AppState(0, _server, HomeLayout());
    downloadProbes = 0;
    fileIdentity = _fileIdentity;
    cachedSongs = [];

    messenger.setMockMethodCallHandler(downloadChannel, (call) async {
      expect(call.method, 'probeMusicFiles');
      final args = call.arguments as Map;
      expect(args['profileId'], _server.profileId);
      expect((args['files'] as List).single, {
        'key': _song.videoId,
        'videoId': _song.videoId,
        'uri': _uri,
        'folderUri': _folder,
        'expectedSha256': _sha,
      });
      downloadProbes++;
      return {
        if (fileIdentity case final identity?)
          _song.videoId: {'identity': identity, 'byteLength': 50},
      };
    });
    messenger.setMockMethodCallHandler(cacheChannel, (call) async {
      if (call.method == 'musicOpening') return 'missing';
      expect(call.method, 'cachedMusicSongs');
      return cachedSongs;
    });
  });

  tearDown(() async {
    messenger.setMockMethodCallHandler(downloadChannel, null);
    messenger.setMockMethodCallHandler(cacheChannel, null);
    messenger.setMockMethodCallHandler(deviceChannel, null);
    debugDefaultTargetPlatformOverride = null;
    await database.close();
  });

  Future<List<Video?>> resolve(List<Video> videos,
          {Server? sourceAccount = _server}) =>
      resolveOfflineMusicCollection(
        database: database,
        session: session,
        videos: videos,
        sourceAccount: sourceAccount,
        isCurrent: () => true,
      );

  Future<Set<String>> readyQueue(List<IdedVideo> entries) =>
      verifiedOfflineMusicQueueIds(
        database: database,
        session: session,
        entries: entries,
        sourceAccount: _server,
        isCurrent: () => true,
      );

  test('queue verifies saved files per occurrence and respects source pins',
      () async {
    final file = _download();
    final entries = [
      file,
      file.copyWith(queueEntryId: 'exact-song#1'),
      file.copyWith(queueEntryId: 'exact-song#2', profileId: 'other-profile'),
      file.copyWith(queueEntryId: 'exact-song#3', downloadComplete: false),
      file.copyWith(queueEntryId: 'exact-song#4', storageUri: 'old-document'),
      file.copyWith(
          queueEntryId: 'exact-song#5',
          explicitMusicDownload: musicDownloadFileFingerprint(file, 'c' * 64)),
      _song.copyWith(queueEntryId: 'premiere', isUpcoming: true),
    ];
    await database.upsertDownload(file);
    expect(await readyQueue(entries), {'exact-song', 'exact-song#1'});
    fileIdentity = null;
    expect(await readyQueue(entries), isEmpty);
  });

  test('an explicitly queued legacy file must still be readable', () async {
    final file = _download().copyWith(playbackProvenance: null);
    await database.upsertDownload(file);
    messenger.setMockMethodCallHandler(
        downloadChannel,
        (call) async => {
              if (fileIdentity case final id?)
                _song.videoId: {'identity': id, 'byteLength': 50},
            });
    expect(await readyQueue([file, _song.copyWith(queueEntryId: 'remote')]),
        {_song.videoId});
    fileIdentity = null;
    expect(await readyQueue([file]), isEmpty);
  });

  test('queue counts only complete entries in the native cache catalog',
      () async {
    final rendition = 'e' * 64;
    final pinned = CachedMusicPlayback(cachedMusicOwner(_server)!, 'f' * 64);
    final entries = [
      _song,
      _song.copyWith(queueEntryId: 'repeat'),
      _song.copyWith(queueEntryId: 'filtered', filterHide: true),
      _song.copyWith(queueEntryId: 'different-cache', playbackSourceId: pinned),
    ];
    expect(await readyQueue(entries), isEmpty);
    cachedSongs = [
      {
        'videoId': _song.videoId,
        'title': 'Cached title',
        'artist': 'An artist',
        'lengthSeconds': 20,
        'rendition': rendition,
      },
    ];
    expect(await readyQueue(entries), {_song.videoId, 'repeat'});
  });

  test('playlist repair protects downloads on the Music or origin account',
      () async {
    const selected =
        Server(url: 'https://current.example', id: 'current', inUse: true);
    final music = _server.copyWith(inUse: false);
    await database.upsertServer(music);
    await database.upsertServer(selected);
    await database.upsertDownload(_download());
    await InstanceActivityPreferences.save(
        database,
        InstanceActivity.music,
        InstanceActivityPreference(
            primaryChoice: InstanceActivityPreferences.choiceId(music)));
    final app = _OfflineSession(session.copyWith(server: selected));
    addTearDown(app.close);
    final library = MusicLibrarySession(app);
    expect((await database.getCurrentlySelectedServer()).accountId,
        selected.accountId);
    expect(
        await library.hasOfflineSource(
            _song.copyWith(isListed: true), () => true),
        isTrue);
    await InstanceActivityPreferences.save(
        database, InstanceActivity.music, InstanceActivityPreference());
    expect(
        await library.hasOfflineSource(
            _song.copyWith(isListed: true), () => true),
        isFalse);
    expect(
        await library.hasOfflineSource(
            WatchVideoSelection.bindProvisionalPlaylistMember(_song, music),
            () => true),
        isTrue);
    expect(downloadProbes, 2);
  });

  test('pins a verified complete download and keeps duplicate occurrences',
      () async {
    final file = _download();
    final first = _song.copyWith(queueEntryId: 'first-occurrence');
    final duplicate = _song.copyWith(queueEntryId: 'second-occurrence');
    const onlineOnly = Video(videoId: 'online-only', title: 'Online only');
    final occurrences = [first, onlineOnly, duplicate];

    await database.upsertDownload(file.copyWith(downloadComplete: false));
    expect(await resolve(occurrences), [null, null, null]);
    expect(downloadProbes, 0);

    await database.upsertDownload(file);
    final pin = musicDownloadFileFingerprint(file, _fileIdentity);
    expect(pin, isNotNull);
    expect(await resolve(occurrences), [
      first.copyWith(explicitMusicDownload: pin),
      null,
      duplicate.copyWith(explicitMusicDownload: pin),
    ]);
    expect(downloadProbes, 1);
  });

  test('checks each pinned cache rendition with its playback range policy',
      () async {
    final owner = cachedMusicOwner(_server)!;
    final rendition = 'd' * 64;
    final legacy =
        _song.copyWith(playbackSourceId: CachedMusicPlayback(owner, rendition));
    final guarded = legacy.copyWith(
        queueEntryId: 'guarded',
        playbackSourceId:
            CachedMusicPlayback(owner, rendition, currentRangesOnly: true));
    final calls = <bool>[];
    messenger.setMockMethodCallHandler(cacheChannel, (call) async {
      expect(call.method, 'musicOpening');
      expect(call.arguments['contentId'], _song.videoId);
      expect(call.arguments['rendition'], rendition);
      final currentOnly = call.arguments['currentRangesOnly'] == true;
      calls.add(currentOnly);
      return currentOnly ? 'buffered' : 'complete';
    });
    final repeat = legacy.copyWith(queueEntryId: 'repeat');
    expect(
        await readyQueue([legacy, guarded, repeat]), {_song.videoId, 'repeat'});
    expect(calls, [false, true]);
  });

  test('without a Music primary, verifies only the exact bound or pinned file',
      () async {
    final file = _download();
    await database.upsertDownload(file);
    final pin = musicDownloadFileFingerprint(file, _fileIdentity);
    final bound = WatchVideoSelection.bind(
        _song.copyWith(queueEntryId: 'bound'), _server);
    final pinned =
        _song.copyWith(queueEntryId: 'pinned', explicitMusicDownload: pin);
    expect(await resolve([_song, bound, pinned], sourceAccount: null), [
      null,
      bound.copyWith(explicitMusicDownload: pin),
      pinned,
    ]);
  });

  test('excludes a replaced or revoked pinned file with no cache fallback',
      () async {
    final file = _download();
    await database.upsertDownload(file);
    final pinned = (await resolve([_song])).single!;

    final rendition = 'e' * 64;
    cachedSongs = [
      {
        'videoId': _song.videoId,
        'title': 'Cached title',
        'artist': 'An artist',
        'lengthSeconds': 20,
        'rendition': rendition,
      },
    ];
    fileIdentity = 'c' * 64;
    expect(await resolve([pinned]), [null]);

    fileIdentity = null;
    final result = await resolve([pinned, _song]);
    expect(result.first, isNull);
    expect(CachedMusicPlayback.of(result.last)?.rendition, rendition);
  });

  test('offline-only results pin the verified edited audio and its duration',
      () async {
    // A first-release cut-list hash differs from the real output digest in provenance.
    final edited = _download().copyWith(sponsorEditSignature: 'd' * 64);
    await database.upsertDownload(edited);
    final song = _song.copyWith(lengthSeconds: 30);
    final pinned = (await resolve([song])).single!;
    expect(pinned.explicitMusicDownload,
        musicDownloadFileFingerprint(edited, _fileIdentity));
    expect(pinned.lengthSeconds, edited.lengthSeconds);
    expect(downloadProbes, 1);
    await database
        .upsertDownload(edited.copyWith(sponsorEditSignature: 'c' * 64));
    expect(await resolve([pinned]), [null]);
  });

  testWidgets(
      'offline filter keeps the edited file length and rechecks new track labels',
      (tester) async {
    final edited = _download().copyWith(sponsorEditSignature: 'd' * 64);
    await tester.runAsync(() => database.upsertDownload(edited));
    final app = _OfflineSession(session);
    addTearDown(app.close);
    late MusicOfflineView result;
    Future<void> show(Video song) async {
      await tester.pumpWidget(BlocProvider<AppCubit>.value(
        value: app,
        child: MusicOfflineFilter(
            videos: [song],
            builder: (_, view) {
              result = view;
              return const SizedBox();
            }),
      ));
      await tester.pumpAndSettle();
    }

    final song = _song.copyWith(lengthSeconds: 30);
    await show(song);
    result.toggle();
    await tester.pumpAndSettle();
    expect(result.entries!.single!.lengthSeconds, edited.lengthSeconds);
    expect(downloadProbes, 1);

    final combined = FormatStream('${_server.url}/combined', '18', 'video/mp4',
        'medium', 'mp4', null, null, null, null,
        audioTrack: const AudioTrack(
            id: 'fr.4', displayName: 'French', audioIsDefault: true));
    await show(song.copyWith(formatStreams: [combined]));
    expect(result.entries, [null]);
    debugDefaultTargetPlatformOverride = null;
  });

  test(
      'a labelled original on combined streams excludes older unlabelled audio',
      () async {
    final original = FormatStream('${_server.url}/combined', '18', 'video/mp4',
        'medium', 'mp4', null, null, null, null,
        audioTrack: const AudioTrack(
            id: 'fr.4', displayName: 'French', audioIsDefault: true));
    final file = _download();
    final song = _song.copyWith(formatStreams: [original]);
    final withSeparateAudio =
        song.copyWith(adaptiveFormats: [_unlabelledAudio()]);

    for (final download in [
      file,
      file.copyWith(sponsorEditSignature: 'd' * 64),
    ]) {
      await database.upsertDownload(download);
      expect(await resolve([withSeparateAudio, song]), [null, null]);
      expect(downloadProbes, 0);
    }
  });

  test('drops a device playlist occurrence after its folder grant is revoked',
      () async {
    final deviceProof = 'd' * 64;
    final device = Video(
      videoId: 'device:playlist:$deviceProof',
      title: 'Playlist title',
      queueEntryId: 'device-occurrence',
    );
    var authorized = true;
    var fileReadable = true;
    var grantChecks = 0;
    messenger.setMockMethodCallHandler(deviceChannel, (call) async {
      switch (call.method) {
        case 'getFolder':
          return {'uri': _folder, 'name': 'Music', 'selectionId': 'grant'};
        case 'checkFolderAccess':
          expect(call.arguments['treeUri'], _folder);
          grantChecks++;
          return authorized;
        case 'listTracks':
          expect(call.arguments['treeUri'], _folder);
          return [
            {
              'uri': _uri,
              'title': 'Device title',
              'visibilityKey': deviceProof
            },
          ];
        case 'pendingRenames':
          return [];
        case 'readTrackAudioFormat':
          return fileReadable ? {'codecMimeType': 'audio/opus'} : null;
      }
      throw MissingPluginException();
    });

    expect(await resolve([device]), [device]);
    expect(await readyQueue([device, device.copyWith(queueEntryId: 'copy')]),
        {'device-occurrence', 'copy'});
    fileReadable = false;
    expect(await readyQueue([device]), isEmpty);
    authorized = false;
    expect(await resolve([device]), [null]);
    expect(grantChecks, 4);
  });
}
