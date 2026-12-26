import 'dart:async';
import 'dart:convert';

import 'package:clipious/music/models/device_playlist_track.dart';
import 'package:clipious/music/models/device_music_artwork_preferences.dart';
import 'package:clipious/music/models/local_music_scan_report.dart';
import 'package:clipious/music/models/local_music_track.dart';
import 'package:clipious/music/models/music_content_advisory.dart';
import 'package:clipious/music/services/local_music_library.dart';
import 'package:clipious/utils/sembast_sqflite_database.dart';
import 'package:crypto/crypto.dart';
import 'package:flutter/services.dart';
import 'package:flutter/widgets.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:sembast/sembast_memory.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  const channel = MethodChannel('com.github.dvbeckwitt.videre/local_music');
  const codec = StandardMethodCodec();
  const tree = 'content://documents/tree/primary%3AMusic';
  const secondTree = 'content://documents/tree/1234%3AAlbums';
  const folder = {'uri': tree, 'name': 'Music'};
  const secondFolder = {
    'uri': secondTree,
    'name': 'Albums',
    'selectionId': 'albums-grant',
  };
  const uri = '$tree/document/primary%3AMusic%2Ftrack.flac';
  const secondUri = '$secondTree/document/1234%3AAlbums%2Ftrack.flac';
  const doc = {
    'uri': uri,
    'title': 'Title',
    'artist': 'Artist',
    'album': 'Album',
    'durationMs': 12345,
    'artPath': '/data/cache/art.jpg',
    'adjacentArtPath': '/data/cache/adjacent.jpg',
  };
  Map<String, Object> scanned(
    List<Map<String, Object?>> skipped, {
    int? count,
    bool partial = false,
  }) =>
      {
        'tracks': [doc],
        'skippedFiles': skipped,
        'skippedCount': count ?? skipped.length,
        'partial': partial,
      };
  Map<String, Object> selection(List<Map<String, String>> roots) => {
        'roots': roots,
        'selectionId': 'library-session',
      };
  final messenger =
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
  late LocalMusicLibrary library;
  late List<String> calls;
  Map<String, Object?>? saved;
  Map<String, Object?>? choice;
  late Future<Object?> Function() scan;
  Map<String, Object?>? repairs;
  List<Object?> indexedPlaylists = const [];
  Future<void> Function()? waitForRepairs;
  Map<String, Object?>? confirmed;
  Object? confirmationArguments;
  late Future<bool?> Function() checkAccess;
  Future<void> Function()? pickerWait;
  int? scanId;
  int? watchId;
  int? cancelledScanId;
  bool forceScan = false;
  bool savedAutomaticScan = false;
  Object? renamed;
  Future<Object?> Function(MethodCall)? resolveAudio;
  bool denySystem = false;
  String? pickerInitialUri;
  bool? providerCanSeek;
  Future<void> emitBatch(List<Object?> documents, {int? id}) async {
    await messenger.handlePlatformMessage(
      channel.name,
      codec.encodeMethodCall(MethodCall('trackBatch', {
        'scanId': id ?? scanId,
        'tracks': documents,
      })),
      null,
    );
  }

  Future<void> emitChange(int id) async {
    await messenger.handlePlatformMessage(
      channel.name,
      codec.encodeMethodCall(
          MethodCall('libraryChanged', {'watchId': id, 'treeUri': tree})),
      null,
    );
  }

  setUp(() {
    library = LocalMusicLibrary();
    calls = [];
    saved = null;
    choice = null;
    pickerWait = null;
    scanId = null;
    watchId = null;
    cancelledScanId = null;
    forceScan = false;
    savedAutomaticScan = false;
    renamed = null;
    resolveAudio = null;
    denySystem = false;
    pickerInitialUri = null;
    providerCanSeek = null;
    repairs = null;
    indexedPlaylists = const [];
    waitForRepairs = null;
    confirmed = null;
    confirmationArguments = null;
    scan = () async => [doc];
    checkAccess = () async => true;
    messenger.setMockMethodCallHandler(channel, (call) async {
      calls.add(call.method);
      switch (call.method) {
        case 'getFolder':
          if (call.arguments?['includeScanPreference'] == true) {
            return {'folder': saved, 'automaticScan': savedAutomaticScan};
          }
          return saved;
        case 'pickFolder' || 'pickProviderFolder' || 'pickSystem':
          if (call.method == 'pickSystem' && denySystem) {
            throw PlatformException(code: 'AUDIO_PERMISSION_DENIED');
          }
          pickerInitialUri = call.arguments['initialUri'] as String?;
          await pickerWait?.call();
          if (choice != null) saved = choice;
          return choice;
        case 'listTracks':
          expect(call.arguments['treeUri'], saved?['uri']);
          expect(call.arguments['detailed'], true);
          scanId = call.arguments['scanId'] as int?;
          forceScan = call.arguments['force'] == true;
          return scan();
        case 'cancelScan':
          cancelledScanId = call.arguments['scanId'] as int?;
          return null;
        case 'setAutomaticScan':
          savedAutomaticScan = call.arguments['enabled'] as bool;
          return null;
        case 'watchLibrary':
          watchId = call.arguments['watchId'] as int?;
          return null;
        case 'listIndexedPlaylists':
          return indexedPlaylists;
        case 'listMovedFileRepairs':
          await waitForRepairs?.call();
          return repairs ?? {};
        case 'confirmMovedFileRepair':
          confirmationArguments = call.arguments;
          return confirmed;
        case 'renameTrack':
          expect(call.arguments['treeUri'], saved?['uri']);
          return renamed;
        case 'resolveOpenedAudio':
          return resolveAudio?.call(call);
        case 'checkFolderAccess':
          expect(call.arguments['treeUri'], saved?['uri']);
          return checkAccess();
        case 'canSeekProviderTrack':
          expect(call.arguments, {
            'treeUri': tree,
            'selectionId': 'provider-grant',
            'uri': uri,
          });
          return providerCanSeek;
        case 'forgetFolder':
          expect(call.arguments['treeUri'], saved?['uri']);
          saved = null;
          return null;
      }
      throw MissingPluginException();
    });
  });
  tearDown(() {
    library.dispose();
    messenger.setMockMethodCallHandler(channel, null);
  });

  test('forced refresh rereads tags and retains a partial result', () async {
    saved = folder;
    await library.refresh();
    expect(forceScan, isFalse);
    final original = library.tracks.single;

    scan = () async => {
          'tracks': [
            {...doc, 'title': 'Retagged'},
          ],
          'partial': true,
        };
    await library.refresh(force: true);
    expect(forceScan, isTrue);
    expect(library.loaded, isTrue);
    expect(library.error, 'SCAN_PARTIAL');
    expect(library.tracks.single.title, 'Retagged');
    expect(library.tracks.single.playbackId, original.playbackId);

    scan = () async => {
          'tracks': [doc],
          'partial': false
        };
    await library.refresh();
    expect(forceScan, isFalse);
    expect(library.error, isNull);
  });

  test('cancel during repairs keeps the previous Android playlists and tracks',
      () async {
    const system = 'content://media/external/audio/media';
    saved = {'uri': system, 'name': 'Android', 'selectionId': 'a'};
    var id = 1;
    scan = () async => [
          {...doc, 'uri': '$system/$id'}
        ];
    void setPlaylist() {
      indexedPlaylists = [
        {
          'name': 'Mix $id',
          'id': id,
          'memberUris': ['$system/$id']
        }
      ];
    }

    void checkPlaylist(int expected) {
      final playlist = library.indexedPlaylists.single;
      expect(playlist.id, expected);
      expect(library.indexedPlaylistTracks(playlist).single.uri,
          '$system/$expected');
    }

    setPlaylist();
    await library.refresh();
    checkPlaylist(1);
    id = 2;
    setPlaylist();
    final entered = Completer<void>();
    final release = Completer<void>();
    waitForRepairs = () {
      entered.complete();
      return release.future;
    };
    final refresh = library.refresh();
    await entered.future;
    await library.cancelScan();
    release.complete();
    await refresh;
    checkPlaylist(1);
    waitForRepairs = null;
    await library.refresh();
    checkPlaylist(2);
  });

  testWidgets(
      'burst scan batches retain a prompt first row and the latest tags',
      (tester) async {
    saved = folder;
    final pending = Completer<List<Object?>>();
    final started = Completer<void>();
    scan = () {
      started.complete();
      return pending.future;
    };
    final refresh = library.refresh();
    await started.future;
    var updates = 0;
    library.addListener(() => updates++);
    await emitBatch([doc]);
    expect(library.tracks.single.title, 'Title');
    for (var i = 0; i < 32; i++) {
      await emitBatch([
        {...doc, 'title': 'Tag $i'}
      ]);
    }
    await tester.pump(const Duration(milliseconds: 100));
    expect(library.tracks.single.title, 'Tag 31');
    expect(updates, lessThanOrEqualTo(2));
    await emitBatch([doc]);
    pending.complete([
      {...doc, 'title': 'Final'}
    ]);
    await refresh;
    await tester.pump(const Duration(milliseconds: 150));
    expect(library.tracks.single.title, 'Final');
  });

  test('cancel restores the previous catalog and ignores late batches',
      () async {
    saved = folder;
    await library.refresh();
    final completed = Completer<Object?>();
    final started = Completer<void>();
    scan = () {
      started.complete();
      return completed.future;
    };
    final refresh = library.refresh();
    await started.future;
    await emitBatch([
      {...doc, 'title': 'Provisional'},
    ]);
    expect(library.tracks.single.title, 'Provisional');
    expect(library.canCancelScan, isTrue);

    await library.cancelScan();
    expect(cancelledScanId, scanId);
    expect(library.canCancelScan, isFalse);
    await emitBatch([
      {...doc, 'title': 'Late'},
    ]);
    expect(library.tracks.single.title, 'Provisional');
    completed.complete([
      {...doc, 'title': 'Ignored'},
    ]);
    await refresh;
    expect(library.tracks.single.title, 'Title');
    expect(library.scanning, isFalse);
    expect(library.error, isNull);
  });

  test('revocation supersedes cancellation and clears playable membership',
      () async {
    saved = folder;
    await library.refresh();
    final playbackId = library.tracks.single.playbackId;
    final completed = Completer<Object?>();
    final started = Completer<void>();
    scan = () {
      started.complete();
      return completed.future;
    };
    final refresh = library.refresh(force: true);
    await started.future;
    await library.cancelScan();
    checkAccess = () async => false;
    await library.revalidate();
    completed.complete([doc]);
    await refresh;
    expect(library.unavailable, isTrue);
    expect(library.error, 'FOLDER_UNAVAILABLE');
    expect(library.trackById(playbackId), isNull);
    expect(library.acceptsSessionSelection(null), isFalse);
  });

  testWidgets('automatic scanning follows changes and foreground access',
      (tester) async {
    saved = folder;
    await library.initialize();
    expect(library.automaticScan, isFalse);
    await tester.pump(const Duration(seconds: 1));
    expect(calls, isNot(contains('listTracks')));

    expect(await library.setAutomaticScan(true), isTrue);
    final foregroundWatch = watchId!;
    expect(savedAutomaticScan, isTrue);
    await emitChange(foregroundWatch);
    await emitChange(foregroundWatch);
    await tester.pump(const Duration(seconds: 1));
    expect(calls.where((call) => call == 'listTracks'), hasLength(1));
    expect(forceScan, isFalse);

    library.didChangeAppLifecycleState(AppLifecycleState.paused);
    await tester.pump();
    expect(watchId, isNull);
    await emitChange(foregroundWatch);
    await tester.pump(const Duration(seconds: 2));
    expect(calls.where((call) => call == 'listTracks'), hasLength(1));

    library.didChangeAppLifecycleState(AppLifecycleState.resumed);
    await tester.pump();
    expect(watchId, isNot(foregroundWatch));
    await tester.pump(const Duration(seconds: 1));
    expect(calls.where((call) => call == 'listTracks'), hasLength(2));

    expect(await library.setAutomaticScan(false), isTrue);
    expect(savedAutomaticScan, isFalse);
    expect(watchId, isNull);
    checkAccess = () async => false;
    library.didChangeAppLifecycleState(AppLifecycleState.resumed);
    await tester.pump(const Duration(seconds: 1));
    expect(library.unavailable, isTrue);
    expect(calls.where((call) => call == 'listTracks'), hasLength(2));
  });

  test('device ReplayGain is optional and filters invalid numeric values', () {
    final source = Uri.parse(tree);
    final legacy = LocalMusicTrack.fromDocument(doc, source)!;
    final tagged = LocalMusicTrack.fromDocument({
      ...doc,
      'replayGain': {
        'trackGainDb': -7.25,
        'albumGainDb': double.nan,
        'trackPeak': 0.825,
        'albumPeak': 0,
      },
    }, source)!;

    expect(legacy.replayGain, isNull);
    expect(tagged.playbackId, legacy.playbackId);
    expect(tagged.replayGain?.trackGainDb, -7.25);
    expect(tagged.replayGain?.trackPeak, 0.825);
    expect(tagged.replayGain?.albumGainDb, isNull);
    expect(tagged.replayGain?.albumPeak, isNull);
  });

  for (final seekable in [null, false, true]) {
    test(
        'opening a granted file does not enable or populate the library, '
        'seekable=$seekable', () async {
      final opened = Uri.parse('content://files/document/file%3A1');
      resolveAudio = (call) async {
        expect(
            call.arguments, {'uri': opened.toString(), 'allowIndexed': false});
        return {
          'uri': opened.toString(),
          'title': 'File.flac',
          if (seekable != null) 'seekable': seekable
        };
      };
      final file =
          await library.resolveOpenedAudio(opened, isCurrent: () => true);
      expect(file, (
        uri: opened,
        title: 'File.flac',
        indexedTrack: null,
        seekable: seekable == true
      ));
      expect(library.enabled, isFalse);
      expect(library.tracks, isEmpty);
      expect(calls, ['getFolder', 'resolveOpenedAudio']);
    });
  }

  test('opening an indexed alias uses the catalog row and its playback ID',
      () async {
    saved = folder;
    final opened =
        Uri.parse('content://documents/document/primary%3AMusic%2Ftrack.flac');
    resolveAudio = (call) async {
      expect(call.arguments['treeUri'], tree);
      expect(call.arguments['uri'], opened.toString());
      return {
        'uri': opened.toString(),
        'title': 'track.flac',
        'indexedUri': uri
      };
    };
    final file =
        await library.resolveOpenedAudio(opened, isCurrent: () => true);
    expect(file?.indexedTrack, same(library.tracks.single));
    expect(file?.indexedTrack?.title, 'Title');
    expect(file?.indexedTrack?.uri, uri);
    expect(calls, [
      'getFolder',
      'resolveOpenedAudio',
      'listTracks',
      'listMovedFileRepairs',
    ]);
  });

  test('a superseded grant response cannot open audio', () async {
    final opened = Uri.parse('content://files/document/file%3A1');
    var current = true;
    resolveAudio = (_) async {
      current = false;
      return {'uri': opened.toString(), 'title': 'File.flac'};
    };
    expect(await library.resolveOpenedAudio(opened, isCurrent: () => current),
        isNull);
  });

  test('a known hidden indexed row cannot reopen as a temporary file',
      () async {
    final database = await SembastSqfDb.createInMemory();
    library.dispose();
    library = LocalMusicLibrary(visibilityDatabase: () => database);
    saved = folder;
    scan = () async => [
          {...doc, 'visibilityKey': 'a' * 64},
        ];
    await library.refresh();
    expect(await library.hideTrack(library.tracks.single), isNotNull);
    final opened =
        Uri.parse('content://documents/document/primary%3AMusic%2Ftrack.flac');
    resolveAudio = (_) async =>
        {'uri': opened.toString(), 'title': 'File', 'indexedUri': uri};

    expect(await library.resolveOpenedAudio(opened, isCurrent: () => true),
        isNull);
  });

  test('an unavailable Android grant does not fall back to playback', () async {
    final opened = Uri.parse('content://files/document/file%3A1');
    resolveAudio = (_) async => null;

    expect(await library.resolveOpenedAudio(opened, isCurrent: () => true),
        isNull);
    expect(calls, ['getFolder', 'resolveOpenedAudio']);
  });

  test(
      'album navigation metadata is optional and does not alter track identity',
      () {
    final source = Uri.parse(tree);
    final original = LocalMusicTrack.fromDocument(doc, source)!;
    final key = 'c' * 64;
    final tagged = LocalMusicTrack.fromDocument(
        {...doc, 'albumKey': key, 'albumArtist': 'Compilation'}, source)!;
    expect(tagged.albumKey, key);
    expect(tagged.albumArtist, 'Compilation');
    expect(tagged.playbackId, original.playbackId);
    expect(original.albumKey, isNull);
    for (final value in ['content://private/path', 42, 'f' * 65]) {
      final track =
          LocalMusicTrack.fromDocument({...doc, 'albumKey': value}, source)!;
      expect(track.playbackId, original.playbackId);
      expect(track.albumKey, isNull);
    }
  });

  test(
    'review is explicit and preserves both IDs for a chosen duplicate',
    () async {
      final oldId = 'device:${'a' * 64}';
      final newId = 'device:${'b' * 64}';
      final otherId = 'device:${'c' * 64}';
      final newerAlias = 'device:${'d' * 64}';
      final playlistProof = 'e' * 64;
      final memberId = 'device:playlist:$playlistProof';
      saved = {...folder, 'selectionId': 'authorized'};
      scan = () async => [
            {...doc, 'identityKey': 'b' * 64},
            {
              ...doc,
              'identityKey': 'c' * 64,
              'uri': '$tree/document/another%2Ftrack.flac',
            },
          ];
      repairs = {
        'missing': [
          {
            'id': oldId,
            'title': 'Title',
            'fileName': 'track.flac',
            'folder': 'Music / Old',
            'candidates': [
              {'id': newId, 'reason': 'revision'},
              {'id': otherId, 'reason': 'tags'},
              {'id': 'device:${'f' * 64}', 'reason': 'revision'},
            ],
          },
        ],
        'missingAliases': {newerAlias: oldId},
        'missingPlaylistIds': {playlistProof: oldId},
      };
      await library.refresh();
      final pending = library.movedFileRepairs.single;
      expect(pending.candidates.map((candidate) => candidate.id), [
        newId,
        otherId,
      ]);
      expect(library.missingTrackById(newerAlias), same(pending));
      expect(library.trackById(oldId), isNull);
      expect(library.playlistTrackById(memberId), isNull);
      expect(library.missingTrackById(memberId), same(pending));
      expect(confirmationArguments, isNull);

      confirmed = {
        'missing': [],
        'aliases': {oldId: otherId, newerAlias: otherId},
        'playlistAliases': {playlistProof: otherId},
      };
      expect(
        await library.confirmMovedFileRepair(
          pending,
          pending.candidates.last,
          isCurrent: () => false,
        ),
        isFalse,
      );
      expect(confirmationArguments, isNull);
      expect(
        await library.confirmMovedFileRepair(pending, pending.candidates.last),
        isTrue,
      );
      expect(confirmationArguments, {
        'treeUri': tree,
        'selectionId': 'authorized',
        'missingId': oldId,
        'candidateId': otherId,
      });
      expect(library.movedFileRepairs, isEmpty);
      expect(library.trackById(oldId), same(library.trackById(otherId)));
      expect(library.trackById(newerAlias), same(library.trackById(otherId)));
      expect(library.playlistTrackById(memberId),
          same(library.trackById(otherId)));
      expect(library.missingTrackById(memberId), isNull);
      expect(library.visibleTrackById(oldId)?.playbackId, otherId);
      expect(library.tracks.map((track) => track.playbackId), [newId, otherId]);

      checkAccess = () async => false;
      await library.revalidate();
      expect(library.trackById(oldId), isNull);
      expect(library.movedFileRepairs, isEmpty);
    },
  );

  test('a refreshed or rejected match cannot publish a stale alias', () async {
    final oldId = 'device:${'a' * 64}';
    final newId = 'device:${'b' * 64}';
    saved = folder;
    scan = () async => [
          {...doc, 'identityKey': 'b' * 64},
        ];
    repairs = {
      'missing': [
        {
          'id': oldId,
          'title': 'Old',
          'candidates': [
            {'id': newId, 'reason': 'revision'},
          ],
        },
      ],
    };
    await library.refresh();
    final stale = library.movedFileRepairs.single;
    await library.refresh();
    expect(
      await library.confirmMovedFileRepair(stale, stale.candidates.single),
      isFalse,
    );
    expect(confirmationArguments, isNull);
    final current = library.movedFileRepairs.single;
    expect(
      await library.confirmMovedFileRepair(current, current.candidates.single),
      isFalse,
    );
    expect(confirmationArguments, isNotNull);
    expect(library.trackById(oldId), isNull);
    expect(library.missingTrackById(oldId), same(current));
  });

  test('uses only recognized advisory codes from authorized metadata', () {
    final source = Uri.parse(tree);
    for (final (code, expected) in <(Object?, MusicContentAdvisory?)>[
      (1, MusicContentAdvisory.explicit),
      (2, MusicContentAdvisory.clean),
      (null, null),
      (4, null),
      (1.0, null),
      ('1', null),
      ('explicit', null),
    ]) {
      final track = LocalMusicTrack.fromDocument({
        ...doc,
        'title': 'Explicit Title',
        'contentAdvisory': code,
      }, source);
      expect(track?.contentAdvisory, expected, reason: 'Platform code: $code');
    }
  });

  test('explicit visibility is opt-in and persists per profile', () async {
    final database = await SembastSqfDb.createInMemory();
    addTearDown(database.close);
    await database.getProfiles();
    final owner = database.profileId;
    final other = await database.createProfile('Other listener');
    LocalMusicLibrary createLibrary() =>
        LocalMusicLibrary(visibilityDatabase: () => database);
    library.dispose();
    library = createLibrary();
    saved = folder;
    const cleanUri = '$tree/document/primary%3AMusic%2Fclean.m4a';
    const untaggedUri = '$tree/document/primary%3AMusic%2Funtagged.m4a';
    scan = () async => [
          {
            ...doc,
            'uri': '$tree/document/primary%3AMusic%2Fexplicit.m4a',
            'title': 'Advisory QA Alpha',
            'contentAdvisory': 1,
          },
          {
            ...doc,
            'uri': cleanUri,
            'title': 'Advisory QA Bravo Explicit',
            'contentAdvisory': 2,
          },
          {
            ...doc,
            'uri': untaggedUri,
            'title': 'Advisory QA Charlie Explicit',
          },
        ];
    await library.refresh();
    final explicit = library.tracks.first;
    expect(library.hideExplicitTracks, isFalse);
    expect(library.visibleTracks, hasLength(3));
    var notifications = 0;
    library.addListener(() => notifications++);
    expect(await library.setHideExplicitTracks(true), isTrue);
    expect(await library.setHideExplicitTracks(true), isFalse);
    expect(notifications, 1);
    expect(library.visibleTracks.map((track) => track.uri), [
      cleanUri,
      untaggedUri,
    ]);
    expect(library.visibleTrackById(explicit.playbackId), isNull);
    expect(library.trackById(explicit.playbackId), same(explicit));

    library.dispose();
    library = createLibrary();
    await library.refresh();
    expect(library.hideExplicitTracks, isTrue);
    expect(library.visibleTracks, hasLength(2));

    await database.useProfile(other.id);
    library.visibilityProfileChanged();
    expect(library.hideExplicitTracks, isFalse);
    expect(library.visibleTracks, hasLength(3));

    await database.useProfile(owner);
    library.visibilityProfileChanged();
    expect(library.visibleTracks, hasLength(2));
    expect(await library.setHideExplicitTracks(false), isTrue);
    expect(library.visibleTracks, hasLength(3));
  });

  test('saved tag separators refresh approvals without changing track identity',
      () async {
    var separators = ';';
    messenger.setMockMethodCallHandler(channel, (call) async {
      calls.add(call.method);
      switch (call.method) {
        case 'getFolder':
          return {
            ...selection([folder]),
            'tagSeparators': separators
          };
        case 'listTracks':
          return [
            {
              ...doc,
              'artist': 'Duo; Guest',
              'artists': separators.isEmpty ? ['Duo; Guest'] : ['Duo', 'Guest'],
              'genres': ['Rock', 'Pop'],
            }
          ];
        case 'setTagSeparators':
          separators = call.arguments['separators'] as String;
          return true;
      }
      throw MissingPluginException();
    });

    await library.refresh();
    expect(library.tagSeparators, ';');
    final original = library.tracks.single;
    expect(original.artists, ['Duo', 'Guest']);
    expect(await library.setTagSeparators(''), isTrue);
    final updated = library.tracks.single;
    expect(updated.artists, ['Duo; Guest']);
    expect(updated.genres, ['Rock', 'Pop']);
    expect(updated.playbackId, original.playbackId);
    expect(calls, [
      'getFolder',
      'listTracks',
      'listMovedFileRepairs',
      'setTagSeparators',
      'listTracks',
      'listMovedFileRepairs',
    ]);
  });

  test('fresh installs and cancellation never scan or grant access', () async {
    expect(library.enabled, isFalse);
    await library.initialize();
    await library.refresh();
    await library.revalidate();
    expect(calls, ['getFolder']);
    expect(await library.chooseFolder(), isFalse);
    expect(library.enabled, isFalse);
    expect(library.tracks, isEmpty);
    expect(calls, ['getFolder', 'pickFolder']);
  });

  test('cover opt-out restarts an active scan and re-enable restores covers',
      () async {
    final database = await SembastSqfDb.createInMemory();
    addTearDown(database.close);
    library.dispose();
    library = LocalMusicLibrary(visibilityDatabase: () => database);
    final first = Completer<int>();
    final firstResult = Completer<List<Object?>>();
    final pickerOpened = Completer<void>();
    final pickerClosed = Completer<void>();
    final policies = <bool>[];
    final cancelled = <int>[];
    messenger.setMockMethodCallHandler(channel, (call) async {
      switch (call.method) {
        case 'getFolder':
          return folder;
        case 'pickFolder':
          pickerOpened.complete();
          await pickerClosed.future;
          return null;
        case 'listTracks':
          final loadCovers = call.arguments['loadCovers'] as bool;
          policies.add(loadCovers);
          if (!first.isCompleted) {
            first.complete(call.arguments['scanId'] as int);
            return firstResult.future;
          }
          return [
            if (loadCovers)
              doc
            else
              {...doc, 'artPath': null, 'adjacentArtPath': null},
          ];
        case 'cancelTrackScan':
          cancelled.add(call.arguments['scanId'] as int);
          return null;
      }
      throw MissingPluginException();
    });

    final scanning = library.refresh();
    final initialId = await first.future.timeout(const Duration(seconds: 5));
    await DeviceMusicArtworkPreferences.setLoadCovers(database, false);
    expect(cancelled, [initialId]);
    await emitBatch([doc], id: initialId);
    expect(library.tracks, isEmpty);
    firstResult.completeError(PlatformException(code: 'SCAN_CANCELLED'));
    await scanning;
    expect(policies, [true, false]);
    expect(library.error, isNull);
    final track = library.tracks.single;
    expect(track.artPath, isNull);
    expect(track.adjacentArtPath, isNull);

    final restored = Completer<void>();
    library.addListener(() {
      if (!restored.isCompleted &&
          !library.scanning &&
          library.tracks.singleOrNull?.artPath != null) {
        restored.complete();
      }
    });
    final choosing = library.chooseFolder();
    await pickerOpened.future.timeout(const Duration(seconds: 5));
    await DeviceMusicArtworkPreferences.setLoadCovers(database, true);
    expect(policies, [true, false]);
    pickerClosed.complete();
    expect(await choosing, isFalse);
    await restored.future.timeout(const Duration(seconds: 5));
    expect(policies, [true, false, true]);
    expect(library.tracks.single.playbackId, track.playbackId);
    expect(library.tracks.single.artPath, doc['artPath']);
    expect(library.tracks.single.adjacentArtPath, doc['adjacentArtPath']);
  });

  test('provider selection and reconnect use the provider picker', () async {
    await library.initialize();
    expect(await library.chooseProviderFolder(), isFalse);
    expect(calls, ['getFolder', 'pickProviderFolder']);

    choice = {
      ...folder,
      'selectionId': 'provider-grant',
      'isDocumentProvider': true,
    };
    scan = () async => [
          {...doc, 'canRename': true},
        ];
    expect(await library.chooseProviderFolder(), isTrue);
    final root = library.roots.single;
    final track = library.tracks.single;
    expect(root.isDocumentProvider, isTrue);
    expect(track.isDocumentProvider, isTrue);
    expect(track.canRename, isFalse);
    expect(await library.canSeekProviderTrack(track), isFalse);
    providerCanSeek = true;
    expect(await library.canSeekProviderTrack(track), isTrue);

    checkAccess = () async => false;
    await library.revalidate();
    expect(library.isRootUnavailable(root), isTrue);
    expect(library.tracks, isEmpty);
    expect(await library.canSeekProviderTrack(track), isFalse);
    expect(calls.last, 'checkFolderAccess');
    checkAccess = () async => true;
    expect(await library.chooseFolder(reconnect: root), isTrue);
    expect(pickerInitialUri, tree);
    expect(calls.skip(calls.length - 2), ['pickProviderFolder', 'listTracks']);
    expect(library.isRootUnavailable(root), isFalse);
  });

  test('outage keeps confirmed provider rows until a successful retry',
      () async {
    saved = {...folder, 'isDocumentProvider': true};
    await library.refresh();
    final root = library.roots.single;
    final track = library.tracks.single;
    final started = Completer<void>();
    final pending = Completer<List<Object?>>();
    scan = () {
      started.complete();
      return pending.future;
    };
    final scanning = library.refresh();
    await started.future;
    const otherUri = '$tree/document/other.mp3';
    await emitBatch([
      {...doc, 'uri': otherUri},
    ]);
    expect(library.containsUri(otherUri), isFalse);
    pending.completeError(PlatformException(code: 'SCAN_UNAVAILABLE'));
    await scanning;
    expect(library.isProviderUnreachable(root), isTrue);
    expect(library.isRootUnavailable(root), isFalse);
    expect(library.tracks.single, same(track));
    expect(calls.where((method) => method.startsWith('pick')), isEmpty);

    scan = () async => [
          {...doc, 'uri': otherUri},
        ];
    await library.refresh();
    expect(library.isProviderUnreachable(root), isFalse);
    expect(library.tracks.single.uri, otherUri);
  });

  test('skipped files come only from the latest detailed scan result',
      () async {
    saved = folder;
    await library.refresh();
    expect(library.scanReport, isNull);
    expect(library.tracks.single.title, 'Title');

    scan = () async => scanned([
          {'name': 'playlist.m3u', 'reason': 'playlist'},
          {'name': null, 'reason': 'missingDetails'},
          {'name': 'new-format.aac', 'reason': 'futureReason'},
        ], count: 4);
    await library.refresh();
    final result = library.scanReport!.locations.single;
    expect(result.root, same(library.roots.single));
    expect(result.files.map((file) => file.name),
        ['playlist.m3u', null, 'new-format.aac']);
    expect(result.files.map((file) => file.reason), [
      LocalMusicSkipReason.playlist,
      LocalMusicSkipReason.missingDetails,
      LocalMusicSkipReason.unknown,
    ]);
    expect(result.skippedCount, 4);
    expect(library.tracks.single.title, 'Title');

    final started = Completer<void>();
    final response = Completer<Object?>();
    scan = () {
      started.complete();
      return response.future;
    };
    final refreshing = library.refresh();
    await started.future;
    expect(library.scanReport, isNull);
    response.complete(scanned([]));
    await refreshing;
    expect(library.scanReport!.locations.single.skippedCount, 0);
    expect(library.scanReport!.partial, isFalse);
  });

  test('root access loss redacts that location even during a multi-root scan',
      () async {
    var lost = false;
    final startedSecond = Completer<void>();
    final secondResult = Completer<Object?>();
    messenger.setMockMethodCallHandler(channel, (call) async {
      final root = (call.arguments as Map?)?['treeUri'];
      switch (call.method) {
        case 'getFolder':
          return selection([folder, secondFolder]);
        case 'listTracks':
          if (root == tree) {
            return scanned([
              {'name': 'private.m3u', 'reason': 'playlist'}
            ]);
          }
          startedSecond.complete();
          return secondResult.future;
        case 'checkFolderAccess':
          return !lost || root != tree;
      }
      throw MissingPluginException();
    });

    final refreshing = library.refresh();
    await startedSecond.future;
    expect(library.scanReport, isNull);
    lost = true;
    await library.revalidate();
    secondResult.complete(scanned([]));
    await refreshing;

    expect(library.scanReport!.partial, isTrue);
    expect(
        library.scanReport!.locations.single.root.uri, Uri.parse(secondTree));
  });

  test('provider failure leaves a partial report from other available roots',
      () async {
    var lost = false;
    messenger.setMockMethodCallHandler(channel, (call) async {
      final root = (call.arguments as Map?)?['treeUri'];
      switch (call.method) {
        case 'getFolder':
          return selection([folder, secondFolder]);
        case 'listTracks':
          if (root == tree) return scanned([]);
          throw PlatformException(code: 'SCAN_UNAVAILABLE');
        case 'checkFolderAccess':
          return !lost || root != tree;
      }
      throw MissingPluginException();
    });

    await library.refresh();
    expect(library.scanReport!.partial, isTrue);
    expect(library.scanReport!.locations.single.root.uri, Uri.parse(tree));
    lost = true;
    await library.revalidate();
    expect(library.scanReport, isNull);
  });

  test('a profile switch discards pending and published scan reports',
      () async {
    final factory = newDatabaseFactoryMemory();
    final database =
        SembastSqfDb(await factory.openDatabase('device-music-scan-report'));
    addTearDown(database.close);
    await database.getProfiles();
    final original = database.profileId;
    final other = await database.createProfile('Another listener');
    library.dispose();
    library = LocalMusicLibrary(visibilityDatabase: () => database);
    saved = folder;
    final skipped = scanned([
      {'name': 'private.m3u', 'reason': 'playlist'}
    ]);
    scan = () async => skipped;
    await library.refresh();
    expect(library.scanReport, isNotNull);

    final started = Completer<void>();
    final response = Completer<Object?>();
    scan = () {
      started.complete();
      return response.future;
    };
    final refreshing = library.refresh();
    await started.future;
    await database.useProfile(other.id);
    library.visibilityProfileChanged();
    await database.useProfile(original);
    library.visibilityProfileChanged();
    response.complete(skipped);
    await refreshing;
    expect(library.scanReport, isNull);

    scan = () async => skipped;
    await library.refresh();
    expect(library.scanReport, isNotNull);
    await database.useProfile(other.id);
    expect(library.scanReport, isNull);
    library.visibilityProfileChanged();
  });

  test('overlapping SAF roots show one file and keep it hidden after removal',
      () async {
    const nestedTree = 'content://documents/tree/primary%3AMusic%2FJazz';
    const documentId = 'primary%3AMusic%2FJazz%2Ftrack.flac';
    final grants = [
      folder,
      {'uri': nestedTree, 'name': 'Jazz'}
    ];
    final factory = newDatabaseFactoryMemory();
    final database =
        SembastSqfDb(await factory.openDatabase('overlapping-saf'));
    addTearDown(database.close);
    await database.getProfiles();
    library.dispose();
    library = LocalMusicLibrary(visibilityDatabase: () => database);

    messenger.setMockMethodCallHandler(channel, (call) async {
      final root = (call.arguments as Map?)?['treeUri'];
      switch (call.method) {
        case 'getFolder':
          return selection(grants);
        case 'listTracks':
          final uri = '$root/document/$documentId';
          const modified = 1234567;
          const size = 800;
          final proof = ['document', uri, '$modified', '$size']
              .map((part) => '${part.length}:$part')
              .join();
          return [
            {
              ...doc,
              'uri': uri,
              'modifiedMs': modified,
              'sizeBytes': size,
              'visibilityKey': sha256.convert(utf8.encode(proof)).toString(),
            },
          ];
        case 'forgetFolder':
          grants.removeWhere((grant) => grant['uri'] == root);
          return selection(grants);
      }
      throw MissingPluginException();
    });

    await library.refresh();
    expect(library.visibleTracks.single.sourceUri, Uri.parse(tree));
    final playlistId =
        devicePlaylistVideo(library.visibleTracks.single)!.videoId;
    final hidden = await library.hideTrack(library.visibleTracks.single);
    expect(hidden, isNotNull);
    expect(await library.removeRoot(library.roots.first), isTrue);
    expect(library.tracks.single.sourceUri, Uri.parse(nestedTree));
    expect(devicePlaylistVideo(library.tracks.single)!.videoId, playlistId);
    expect(library.playlistTrackById(playlistId)?.sourceUri,
        Uri.parse(nestedTree));
    expect(library.visibleTracks, isEmpty);
    expect(library.hiddenTracks.single.isAvailable, isTrue);
    expect(await library.restoreTrack(library.hiddenTracks.single), isTrue);
    expect(library.visibleTracks.single.sourceUri, Uri.parse(nestedTree));
  });

  test('pick, resume and forget a folder without storing track paths in IDs',
      () async {
    choice = folder;
    expect(await library.chooseFolder(), isTrue);
    expect(library.folderName, 'Music');
    expect(library.loaded, isTrue);
    final track = library.tracks.single;
    expect(track.playbackId, matches(RegExp(r'^device:[0-9a-f]{64}$')));
    expect(library.trackById(track.playbackId), same(track));
    expect(library.containsUri(uri), isTrue);
    expect(track.artist, 'Artist');
    expect(track.album, 'Album');
    expect(track.durationMs, 12345);
    expect(track.artPath, '/data/cache/art.jpg');
    expect(track.adjacentArtPath, '/data/cache/adjacent.jpg');
    choice = null;
    expect(await library.chooseFolder(), isFalse);
    expect(library.trackById(track.playbackId), same(track));

    library.dispose();
    library = LocalMusicLibrary();
    calls.clear();
    await library.initialize();
    expect(library.enabled, isTrue);
    expect(library.loaded, isFalse);
    expect(library.containsUri(uri), isFalse);
    expect(calls, ['getFolder']);
    await library.refresh();
    expect(library.trackById(track.playbackId)?.uri, uri);
    final forgetting = library.disable();
    expect(library.enabled, isFalse);
    expect(library.containsUri(uri), isFalse);
    expect(library.trackById(track.playbackId), isNull);
    await forgetting;
    expect(saved, isNull);
  });

  test('device playlist metadata persists a file proof without storage paths',
      () {
    final proof = 'a' * 64;
    final track = LocalMusicTrack.fromDocument(
        {...doc, 'visibilityKey': proof}, Uri.parse(tree))!;
    final entry = devicePlaylistVideo(track)!;

    expect(entry.videoId, 'device:playlist:$proof');
    expect(entry.title, 'Title');
    expect(entry.author, 'Artist');
    expect(entry.lengthSeconds, 12);
    expect(entry.musicMetadata?.album, 'Album');
    expect(jsonEncode(entry.toJson()),
        allOf(isNot(contains('content://')), isNot(contains(track.artPath!))));
  });

  test('device playlist lookup rejects missing and replaced files', () async {
    final proof = 'a' * 64;
    saved = folder;
    scan = () async => [
          {...doc, 'visibilityKey': proof},
        ];
    await library.refresh();
    final original = library.tracks.single;
    final id = devicePlaylistVideo(original)!.videoId;
    expect(library.playlistTrackById(id), same(original));

    scan = () async => [];
    await library.refresh();
    expect(library.playlistTrackById(id), isNull);

    scan = () async => [
          {...doc, 'visibilityKey': 'b' * 64},
        ];
    await library.refresh();
    final replacement = library.tracks.single;
    expect(replacement.uri, original.uri);
    expect(replacement.playbackId, original.playbackId);
    expect(library.playlistTrackById(id), isNull);
    expect(library.playlistTrackById(devicePlaylistVideo(replacement)!.videoId),
        same(replacement));

    scan = () async => [doc];
    await library.refresh();
    final unverified = library.tracks.single;
    expect(devicePlaylistVideo(unverified), isNull);
    expect(library.playlistTrackById(unverified.playbackId), isNull);
    expect(library.playlistTrackById(id), isNull);
  });

  test('device playlist lookup requires a live grant and reconnects by proof',
      () async {
    final proof = 'a' * 64;
    saved = {...folder, 'selectionId': 'original-grant'};
    scan = () async => [
          {...doc, 'visibilityKey': proof},
        ];
    await library.refresh();
    final id = devicePlaylistVideo(library.tracks.single)!.videoId;

    checkAccess = () async => false;
    await library.revalidate();
    expect(library.playlistTrackById(id), isNull);

    checkAccess = () async => true;
    choice = {...folder, 'selectionId': 'new-grant'};
    expect(await library.chooseFolder(), isTrue);
    expect(library.selectionId, 'new-grant');
    expect(library.playlistTrackById(id), same(library.tracks.single));
  });

  test('only valid documents in the granted tree enter the library', () async {
    saved = folder;
    scan = () async => [
          doc,
          doc,
          {...doc, 'uri': 'https://example.org/song'},
          {...doc, 'uri': 'content://other/tree/primary%3AMusic/document/song'},
          {...doc, 'uri': 'content://documents/tree/other/document/song'},
          {
            ...doc,
            'uri': '$tree/document/other',
            'artPath': 'https://x/y.jpg',
            'adjacentArtPath': '//example.org/cover.jpg',
          },
          7,
        ];
    await library.refresh();
    expect(library.tracks.length, 2);
    expect(library.tracks.last.artPath, isNull);
    expect(library.tracks.last.adjacentArtPath, isNull);
  });

  test('granted CUE tracks retain separate clip identities on one document',
      () async {
    final first = {
      ...doc,
      'title': 'Opening',
      'identityKey': 'a' * 64,
      'visibilityKey': '1' * 64,
      'cueStartUs': 13333,
      'cueEndUs': 1026666,
      'canRename': true,
    };
    final last = {
      ...doc,
      'title': 'Finale',
      'identityKey': 'b' * 64,
      'cueStartUs': 1026666,
    };
    saved = folder;
    scan = () async => [
          doc,
          first,
          last,
          {...first, 'identityKey': null},
          {...first, 'identityKey': 'c' * 64, 'cueEndUs': 13333},
          {...first, 'identityKey': 'd' * 64, 'cueStartUs': -1},
          {...first, 'identityKey': 'e' * 64, 'cueStartUs': null},
          {...last, 'identityKey': 'f' * 64, 'uri': 'content://elsewhere/file'},
        ];
    await library.initialize();
    await library.refresh();

    expect(library.tracks.map((track) => track.title), [
      'Title',
      'Opening',
      'Finale',
    ]);
    expect(library.tracks.every((track) => track.uri == uri), isTrue);
    expect(library.tracks.first.isCueTrack, isFalse);
    final opening = library.trackById('device:${'a' * 64}')!;
    expect(opening.cueStartUs, 13333);
    expect(opening.cueEndUs, 1026666);
    expect(opening.canRename, isFalse);
    expect(opening.documentIdentity, isNull);
    expect(opening.documentVisibilityKey, isNull);
    final playlistTrack = devicePlaylistVideo(opening)!;
    expect(library.playlistTrackById(playlistTrack.videoId), same(opening));
    expect(await library.shareTrack(opening), isFalse);
    expect(await library.readTrackLyrics(opening), isNull);
    expect(library.trackById('device:${'b' * 64}')!.cueEndUs, isNull);
    expect(
      LocalMusicTrack.fromDocument(
        {...first, 'uri': 'content://media/external/audio/media/1'},
        LocalMusicTrack.systemSource,
      ),
      isNull,
    );
  });

  test('lost permission clears membership and picker can reconnect', () async {
    choice = folder;
    await library.chooseFolder();
    scan = () async => throw PlatformException(code: 'FOLDER_UNAVAILABLE');
    await library.refresh();
    expect(library.unavailable, isTrue);
    expect(library.tracks, isEmpty);
    expect(library.containsUri(uri), isFalse);
    scan = () async => [doc];
    expect(await library.chooseFolder(), isTrue);
    expect(library.unavailable, isFalse);
    expect(library.containsUri(uri), isTrue);
  });

  test('disable discards even a successful in-flight scan', () async {
    saved = folder;
    await library.refresh();
    final entered = Completer<void>();
    final blocked = Completer<List<Object?>>();
    scan = () {
      entered.complete();
      return blocked.future;
    };
    final refreshing = library.refresh();
    await entered.future;
    await library.disable();
    expect(saved, isNull);
    blocked.complete([doc]);
    await refreshing;
    expect(library.tracks, isEmpty);
    expect(library.enabled, isFalse);
  });

  test('external loss clears the library and invalidates an older scan',
      () async {
    saved = folder;
    await library.refresh();
    final track = library.tracks.single;
    final entered = Completer<void>();
    final blocked = Completer<List<Object?>>();
    scan = () {
      entered.complete();
      return blocked.future;
    };
    final scanning = library.refresh();
    await entered.future;
    checkAccess = () async => false;
    await library.revalidate();
    expect(library.unavailable, isTrue);
    expect(library.folderName, 'Music');
    expect(library.trackById(track.playbackId), isNull);
    blocked.complete([doc]);
    await scanning;
    expect(library.tracks, isEmpty);
    expect(calls.where((c) => c == 'pickFolder'), isEmpty);
    expect(calls.where((c) => c == 'listTracks'), hasLength(2));
  });

  test('temporary provider failure preserves confirmed membership', () async {
    saved = folder;
    await library.refresh();
    final track = library.tracks.single;
    checkAccess = () async => null;
    await library.revalidate();
    expect(library.trackById(track.playbackId), same(track));
    expect(library.unavailable, isFalse);
    expect(calls, [
      'getFolder',
      'listTracks',
      'listMovedFileRepairs',
      'checkFolderAccess'
    ]);
  });

  test('an interrupted child scan preserves the current queue source and art',
      () async {
    saved = folder;
    await library.refresh();
    final track = library.tracks.single;
    scan = () async => throw PlatformException(code: 'SCAN_UNAVAILABLE');
    await library.refresh();
    expect(library.error, 'SCAN_UNAVAILABLE');
    expect(library.unavailable, isFalse);
    expect(library.loaded, isTrue);
    expect(library.trackById(track.playbackId), same(track));
    expect(library.containsUri(track.uri), isTrue);
    expect(library.tracks.single.artPath, doc['artPath']);
    scan = () async => [doc];
    await library.refresh();
    expect(library.error, isNull);
  });

  test('switching folders removes old tracks before the replacement scan',
      () async {
    saved = folder;
    await library.refresh();
    const nextTree = 'content://documents/tree/SD';
    const nextUri = '$nextTree/document/track2';
    choice = {'uri': nextTree, 'name': 'SD'};
    final entered = Completer<void>();
    final blocked = Completer<List<Object?>>();
    scan = () {
      entered.complete();
      return blocked.future;
    };
    final selecting = library.chooseFolder();
    await entered.future;
    expect(library.folderName, 'SD');
    expect(library.containsUri(uri), isFalse);
    expect(library.trackById('device:missing'), isNull);
    blocked.complete([
      {...doc, 'uri': nextUri}
    ]);
    expect(await selecting, isTrue);
    expect(library.containsUri(nextUri), isTrue);
  });

  test('an open picker cannot re-enable the library after disable', () async {
    choice = folder;
    final entered = Completer<void>();
    final blocked = Completer<void>();
    pickerWait = () {
      entered.complete();
      return blocked.future;
    };
    final choosing = library.chooseFolder();
    await entered.future;
    final forgetting = library.disable();
    blocked.complete();
    expect(await choosing, isFalse);
    await forgetting;
    expect(saved, isNull);
    expect(library.enabled, isFalse);
    expect(calls, isNot(contains('listTracks')));
  });

  test('a batch supplies playable tracks before refresh finishes', () async {
    saved = folder;
    final entered = Completer<void>();
    final blocked = Completer<List<Object?>>();
    scan = () {
      entered.complete();
      return blocked.future;
    };
    final id = const LocalMusicTrack(uri: uri, title: 'Title').playbackId;
    final restoring = library.loadForPlayback([id]);
    await entered.future;
    expect(library.scanning, isTrue);
    final refreshing = library.refresh();
    await emitBatch([doc]);
    final track = library.tracks.single;
    await restoring;
    expect(library.loaded, isFalse);
    expect(library.containsUri(uri), isTrue);
    blocked.complete([
      {...doc, 'title': 'Enriched title'}
    ]);
    await refreshing;
    expect(library.scanning, isFalse);
    expect(library.trackById(track.playbackId)?.title, 'Enriched title');
  });

  test('refresh batches retain prior members until the final result', () async {
    saved = folder;
    await library.refresh();
    final entered = Completer<void>();
    final blocked = Completer<List<Object?>>();
    scan = () {
      entered.complete();
      return blocked.future;
    };
    final refreshing = library.refresh();
    await entered.future;
    final another = {...doc, 'uri': '$tree/document/another'};
    await emitBatch([another]);
    expect(library.tracks, hasLength(2));
    blocked.complete([another]);
    await refreshing;
    expect(library.tracks.single.uri, another['uri']);
    expect(library.containsUri(uri), isFalse);
    await emitBatch([doc]);
    expect(library.containsUri(uri), isFalse);
  });

  test('system music admits only MediaStore audio item URIs', () async {
    const system = 'content://media/external/audio/media';
    choice = {
      'uri': system,
      'name': 'Android music library',
      'selectionId': 'a'
    };
    scan = () async => [
          {
            ...doc,
            'uri': 'content://media/external_primary/audio/media/125',
            'fileName': 'track.flac',
            'addedMs': 12345,
            'modifiedMs': 23456,
            'canRename': true,
          },
          {...doc, 'uri': '$system/not-an-id'},
          {...doc, 'uri': '$system/1?limit=5'},
          {...doc, 'uri': 'content://media/external/video/media/1'},
          {...doc, 'uri': 'content://media/internal/audio/media/1'},
          doc,
        ];
    expect(await library.chooseSystem(), isTrue);
    expect(library.isSystem, isTrue);
    final track = library.tracks.single;
    expect(track.fileName, 'track.flac');
    expect(track.dateAdded?.millisecondsSinceEpoch, 12345);
    expect(track.dateModified?.millisecondsSinceEpoch, 23456);
    expect(track.canRename, isTrue);
    expect(library.acceptsSessionSelection('a'), isTrue);
  });

  test('recording exclusion is opt-in and requires a positive MediaStore label',
      () async {
    final database = await SembastSqfDb.createInMemory();
    addTearDown(database.close);
    library.dispose();
    library = LocalMusicLibrary(visibilityDatabase: () => database);
    const system = 'content://media/external/audio/media';
    saved = {'uri': system, 'name': 'Android music library'};
    final indexed = {
      ...doc,
      'uri': 'content://media/external_primary/audio/media/1',
      'isRecording': true,
    };
    scan = () async => [
          indexed,
          {
            'uri': '$system/2',
            'title': 'Voice memo',
            'fileName': 'Voice memo.mp3',
            'isMusic': false,
          },
          {'uri': '$system/3', 'title': 'Untagged audio', 'isRecording': null},
          {...indexed, 'uri': '$system/4', 'isRecording': false},
          {...indexed, 'uri': '$system/5', 'isRecording': 'true'},
        ];
    await library.refresh();
    final recording = library.tracks.first;
    expect(recording.isRecording, isTrue);
    expect(library.tracks.skip(1).every((track) => !track.isRecording), isTrue);
    final safClaim = LocalMusicTrack.fromDocument(
        {...doc, 'isRecording': true}, Uri.parse(tree));
    expect(safClaim!.isRecording, isFalse);
    expect(library.excludesRecordings, isFalse);
    expect(library.visibleTracks, hasLength(5));

    await library.setExcludeRecordings(true);
    expect(library.excludesRecordings, isTrue);
    expect(library.excludedTracks.map((track) => track.uri), [recording.uri]);
    expect(library.visibleTracks.map((track) => track.uri),
        ['$system/2', '$system/3', '$system/4', '$system/5']);
    expect(library.visibleTrackById(recording.playbackId), isNull);
    expect(library.trackById(recording.playbackId), same(recording));
    expect(library.containsUri(recording.uri), isTrue);
    expect(library.hiddenTracks, isEmpty);

    await library.setExcludeRecordings(false);
    expect(library.excludedTracks, isEmpty);
    expect(library.visibleTracks, hasLength(5));
    expect(calls.where((method) => method == 'listTracks'), hasLength(1));
  });

  test(
      'folder ancestry and exact Keep overrides survive reopen for one profile',
      () async {
    final factory = newDatabaseFactoryMemory();
    const path = 'device-music-exclusions';
    var database = SembastSqfDb(await factory.openDatabase(path));
    addTearDown(() => database.close());
    await database.getProfiles();
    final owner = database.profileId;
    final other = await database.createProfile('Another listener');
    library.dispose();
    library = LocalMusicLibrary(visibilityDatabase: () => database);
    saved = folder;
    final selectedFolder = {'key': 'a' * 64, 'label': 'Music / Voice'};
    final nestedFolder = {'key': 'b' * 64, 'label': 'Music / Voice / Drafts'};
    final nearFolder = {'key': 'c' * 64, 'label': 'Music / VoiceArchive'};
    final sameLabelFolder = {'key': 'd' * 64, 'label': 'Music / Voice'};
    const childUri = '$tree/document/opaque-a4';
    const siblingUri = '$tree/document/opaque-f1';
    const sameLabelUri = '$tree/document/opaque-c9';
    const unprovenUri = '$tree/document/opaque-e6';
    final selected = {
      ...doc,
      'visibilityKey': 'e' * 64,
      'folderLocations': [selectedFolder],
    };
    final descendantsAndOtherFiles = [
      {
        ...doc,
        'uri': childUri,
        'visibilityKey': 'f' * 64,
        'folderLocations': [selectedFolder, nestedFolder],
      },
      {
        ...doc,
        'uri': siblingUri,
        'folderLocations': [nearFolder]
      },
      {
        ...doc,
        'uri': sameLabelUri,
        'folderLocations': [sameLabelFolder]
      },
      {
        ...doc,
        'uri': unprovenUri,
        'folderLocations': [
          selectedFolder,
          {'label': 'Unverified folder'},
        ],
      },
    ];
    scan = () async => [selected, ...descendantsAndOtherFiles];
    await library.refresh();
    final original = library.tracks.first;
    final location = original.folderLocations.single;
    expect(library.tracks.last.folderLocations, isEmpty);
    expect(library.visibleTracks, hasLength(5));

    await library.setFolderExcluded(location, true);
    expect(library.isFolderExcluded(location), isTrue);
    expect(library.excludedTracks.map((track) => track.uri), [uri, childUri]);
    const unaffected = [siblingUri, sameLabelUri, unprovenUri];
    expect(library.visibleTracks.map((track) => track.uri), unaffected);
    expect(library.canKeepExcludedTrack(original), isTrue);
    await library.setExclusionOverride(original, true);
    expect(library.hasExclusionOverride(original), isTrue);
    expect(
        library.visibleTracks.map((track) => track.uri), [uri, ...unaffected]);
    expect(library.excludedTracks.single.uri, childUri);
    await library.setExcludeRecordings(true);

    library.dispose();
    await database.close();
    database = SembastSqfDb(await factory.openDatabase(path));
    await database.getProfiles();
    library = LocalMusicLibrary(visibilityDatabase: () => database);
    await library.refresh();
    final reopened = library.trackById(original.playbackId)!;
    expect(library.excludesRecordings, isTrue);
    expect(library.isFolderExcluded(location), isTrue);
    expect(library.hasExclusionOverride(reopened), isTrue);
    expect(
        library.visibleTracks.map((track) => track.uri), [uri, ...unaffected]);

    await database.useProfile(other.id);
    library.visibilityProfileChanged();
    expect(library.excludesRecordings, isFalse);
    expect(library.isFolderExcluded(location), isFalse);
    expect(library.hasExclusionOverride(reopened), isFalse);
    expect(library.visibleTracks, hasLength(5));
    await database.useProfile(owner);
    library.visibilityProfileChanged();

    final hidden = (await library.hideTrack(reopened))!;
    expect(library.visibleTrackById(reopened.playbackId), isNull);
    expect(library.trackById(reopened.playbackId), same(reopened));
    expect(library.hiddenTracks.single.id, hidden.id);
    await library.restoreTrack(hidden);
    expect(library.visibleTrackById(reopened.playbackId), same(reopened));

    scan = () async => [
          {...selected, 'visibilityKey': '0' * 64},
          ...descendantsAndOtherFiles,
        ];
    await library.refresh();
    final replacement = library.tracks.first;
    expect(replacement.uri, uri);
    expect(library.hasExclusionOverride(replacement), isFalse);
    expect(library.visibleTracks.map((track) => track.uri), unaffected);
    await library.setFolderExcluded(location, false);
    expect(library.visibleTracks, hasLength(5));
  });

  test(
      'added locations share a session and losing one keeps the other playable',
      () async {
    final configured = [folder];
    final scans = <String>[];
    final secondScanStarted = Completer<void>();
    final pending = Completer<List<Object?>>();
    var revokeSecond = false;
    var pauseSecond = false;
    messenger.setMockMethodCallHandler(channel, (call) async {
      switch (call.method) {
        case 'getFolder':
          return selection(configured);
        case 'pickFolder':
          if (!configured.contains(secondFolder)) configured.add(secondFolder);
          return selection(configured);
        case 'listTracks':
          final source = call.arguments['treeUri'] as String;
          scans.add(source);
          if (source == tree) {
            return pauseSecond
                ? [
                    {...doc, 'title': 'Refreshed'}
                  ]
                : [doc];
          }
          expect(source, secondTree);
          if (pauseSecond) {
            scanId = call.arguments['scanId'] as int;
            secondScanStarted.complete();
            return pending.future;
          }
          return [
            const {'uri': secondUri, 'title': 'Other'}
          ];
        case 'checkFolderAccess':
          return !(revokeSecond && call.arguments['treeUri'] == secondTree);
        case 'cancelScan':
          expect(call.arguments['scanId'], scanId);
          return null;
        case 'listMovedFileRepairs':
          return const <String, Object?>{};
        case 'shareTrack' || 'readTrackLyrics':
          expect(call.arguments['treeUri'], secondTree);
          expect(call.arguments['selectionId'], 'albums-grant');
          expect(call.arguments['trackId'], library.tracks.last.playbackId);
          if (call.method == 'shareTrack') {
            expect(call.arguments['uri'], secondUri);
            return true;
          }
          expect(call.arguments['trackUri'], secondUri);
          return {'sidecar': 'Approved lyrics'};
        case 'forgetFolder':
          expect(call.arguments['treeUri'], secondTree);
          configured.remove(secondFolder);
          return selection(configured);
        case 'forgetFolders':
          configured.clear();
          return {'roots': [], 'selectionId': null};
        default:
          fail('Unexpected ${call.method}');
      }
    });

    await library.initialize();
    final session = library.selectionId;
    expect(library.roots.map((root) => root.uri.toString()), [tree]);
    expect(library.roots.single.selectionId, isNull);
    expect(scans, isEmpty);
    await library.refresh();
    final originalId = library.tracks.single.playbackId;

    expect(await library.chooseFolder(), isTrue);
    expect(library.acceptsSessionSelection(session), isTrue);
    expect(
        library.roots.map((root) => root.uri.toString()), [tree, secondTree]);
    expect(library.tracks.map((track) => track.uri), [uri, secondUri]);
    expect(library.tracks.map((track) => track.sourceUri.toString()),
        [tree, secondTree]);
    expect(scans, [tree, tree, secondTree]);
    final secondTrack = library.tracks.last;
    expect(await library.shareTrack(secondTrack), isTrue);
    expect((await library.readTrackLyrics(secondTrack))?.sidecar,
        'Approved lyrics');

    pauseSecond = true;
    final refresh = library.refresh();
    await secondScanStarted.future;
    await library.cancelScan();
    revokeSecond = true;
    await library.revalidate();
    final secondRoot = library.roots.last;
    expect(library.isRootUnavailable(secondRoot), isTrue);
    expect(library.unavailable, isFalse);
    expect(library.acceptsSessionSelection(session), isTrue);
    expect(library.trackById(originalId)?.uri, uri);
    expect(library.containsUri(secondUri), isFalse);

    const staleDocument = {'uri': secondUri, 'title': 'Stale'};
    await emitBatch([staleDocument]);
    pending.complete([staleDocument]);
    await refresh;
    expect(library.tracks.map((track) => track.uri), [uri]);
    expect(library.tracks.single.title, 'Refreshed');
    expect(await library.shareTrack(secondTrack), isFalse);
    expect(await library.readTrackLyrics(secondTrack), isNull);

    expect(await library.removeRoot(secondRoot), isTrue);
    expect(library.roots.map((root) => root.uri.toString()), [tree]);
    expect(library.acceptsSessionSelection(session), isTrue);
    expect(library.trackById(originalId)?.uri, uri);
    await library.disable();
    expect(configured, isEmpty);
    expect(library.roots, isEmpty);
    expect(library.acceptsSessionSelection(session), isFalse);
  });

  test('inclusions and exact hides persist per profile across library reopen',
      () async {
    final database = await SembastSqfDb.createInMemory();
    addTearDown(database.close);
    await database.getProfiles();
    final owner = database.profileId;
    final other = await database.createProfile('Other profile');
    final included = {'key': 'a' * 64, 'label': 'Music'};
    final nested = {'key': 'b' * 64, 'label': 'Music / Live'};
    final otherFolder = {'key': 'c' * 64, 'label': 'Albums'};
    const nestedUri = '$tree/document/primary%3AMusic%2FLive%2Ftrack.flac';
    final documents = {
      tree: [
        {
          ...doc,
          'visibilityKey': '1' * 64,
          'folderLocations': [included],
        },
        {
          ...doc,
          'uri': nestedUri,
          'visibilityKey': '2' * 64,
          'folderLocations': [included, nested],
        },
      ],
      secondTree: [
        {
          ...doc,
          'uri': secondUri,
          'visibilityKey': '3' * 64,
          'folderLocations': [otherFolder],
        },
      ],
    };
    messenger.setMockMethodCallHandler(channel, (call) async {
      switch (call.method) {
        case 'getFolder':
          return selection([folder, secondFolder]);
        case 'listTracks':
          return documents[call.arguments['treeUri']];
        case 'listMovedFileRepairs':
          return const <String, Object?>{};
        default:
          fail('Unexpected ${call.method}');
      }
    });
    library.dispose();
    library = LocalMusicLibrary(visibilityDatabase: () => database);
    await library.refresh();
    final parent = library.tracks.first.folderLocations.single;
    final child = library.tracks[1].folderLocations.last;
    final outside = library.tracks.last;

    expect(await library.setFolderIncluded(parent, true), isTrue);
    expect(library.visibleTracks.map((track) => track.uri), [uri, nestedUri]);
    expect(library.isExcludedByInclusion(outside), isTrue);
    expect(await library.setFolderExcluded(child, true), isTrue);
    expect(library.visibleTracks.map((track) => track.uri), [uri]);
    expect(await library.setExclusionOverride(outside, true), isTrue);
    expect(await library.hideTrack(outside), isNotNull);
    expect(library.visibleTracks.map((track) => track.uri), [uri]);

    library.dispose();
    library = LocalMusicLibrary(visibilityDatabase: () => database);
    await library.refresh();
    expect(library.inclusionFolders.single.key, parent.key);
    expect(library.visibleTracks.map((track) => track.uri), [uri]);
    expect(library.hiddenTracks.single.isAvailable, isTrue);

    await database.useProfile(other.id);
    library.visibilityProfileChanged();
    expect(library.roots, hasLength(2));
    expect(library.inclusionFolders, isEmpty);
    expect(library.hiddenTracks, isEmpty);
    expect(library.visibleTracks.map((track) => track.uri),
        [uri, nestedUri, secondUri]);

    await database.useProfile(owner);
    library.visibilityProfileChanged();
    expect(library.visibleTracks.map((track) => track.uri), [uri]);
    expect(await library.restoreTrack(library.hiddenTracks.single), isTrue);
    expect(library.visibleTracks.map((track) => track.uri), [uri, secondUri]);
  });

  test('denying the Android library preserves a selected folder', () async {
    saved = folder;
    await library.refresh();
    final track = library.tracks.single;
    denySystem = true;
    expect(await library.chooseSystem(), isFalse);
    expect(library.error, 'AUDIO_PERMISSION_DENIED');
    expect(library.isSystem, isFalse);
    expect(library.folderName, 'Music');
    expect(library.trackById(track.playbackId), same(track));
    expect(calls.where((method) => method == 'listTracks'), hasLength(1));
  });

  test('provider rename replaces the live URI and preserves playback identity',
      () async {
    saved = folder;
    scan = () async => [
          {...doc, 'fileName': 'track.flac', 'canRename': true},
        ];
    await library.refresh();
    final original = library.tracks.single;
    const newUri = '$tree/document/primary%3AMusic%2Fnew.flac';
    renamed = {
      ...doc,
      'uri': newUri,
      'identityUri': uri,
      'fileName': 'new.flac',
      'canRename': true,
    };
    expect(await library.renameTrack(original, 'new.flac'), isTrue);
    expect(library.containsUri(uri), isFalse);
    expect(library.trackById(original.playbackId)?.uri, newUri);
    expect(library.tracks.single.title, 'Title');
  });

  test('device visibility survives database and library reopen per profile',
      () async {
    final factory = newDatabaseFactoryMemory();
    const path = 'hidden-device-music';
    var database = SembastSqfDb(await factory.openDatabase(path));
    addTearDown(() => database.close());
    await database.getProfiles();
    final originalProfile = database.profileId;
    final other = await database.createProfile('Another listener');
    library.dispose();
    library = LocalMusicLibrary(visibilityDatabase: () => database);

    saved = folder;
    const copyUri = '$tree/document/primary%3AMusic%2Fcopy.flac';
    scan = () async => [
          {...doc, 'visibilityKey': 'a' * 64},
          {...doc, 'uri': copyUri, 'visibilityKey': 'b' * 64},
        ];
    await library.refresh();
    final original = library.tracks.first;
    final playlistId = devicePlaylistVideo(original)!.videoId;
    expect(library.tracks.map((track) => track.title), ['Title', 'Title']);
    final hidden = (await library.hideTrack(original))!;
    expect(library.playlistTrackById(playlistId), same(original));
    expect(library.playlistTrackById(playlistId, visibleOnly: true), isNull);
    expect(library.visibleTracks.map((track) => track.uri), [copyUri]);
    expect(library.hiddenTracks.single.title, 'Title');
    expect(library.trackById(original.playbackId), same(original));
    expect(library.containsUri(uri), isTrue);

    library.dispose();
    await database.close();
    database = SembastSqfDb(await factory.openDatabase(path));
    await database.getProfiles();
    library = LocalMusicLibrary(visibilityDatabase: () => database);
    await library.refresh();
    expect(library.visibleTracks.map((track) => track.uri), [copyUri]);
    expect(library.hiddenTracks.single.id, hidden.id);
    expect(library.hiddenTracks.single.isAvailable, isTrue);

    final storedHidden = library.hiddenTracks.single;
    await database.useProfile(other.id);
    library.visibilityProfileChanged();
    expect(library.playlistTrackById(playlistId, visibleOnly: true)?.uri, uri);
    expect(library.visibleTracks.map((track) => track.uri), [uri, copyUri]);
    expect(library.hiddenTracks, isEmpty);
    expect(await library.restoreTrack(storedHidden), isFalse);
    final otherHidden = (await library.hideTrack(library.tracks.last))!;
    expect(library.visibleTracks.map((track) => track.uri), [uri]);

    await database.useProfile(originalProfile);
    library.visibilityProfileChanged();
    expect(library.visibleTracks.map((track) => track.uri), [copyUri]);
    expect(await library.restoreTrack(otherHidden), isFalse);
    expect(await library.restoreTrack(library.hiddenTracks.single), isTrue);
    expect(library.hiddenTracks, isEmpty);
    expect(library.visibleTracks.map((track) => track.uri), [uri, copyUri]);
    expect(calls, isNot(contains('forgetFolder')));
  });

  test(
      'hiding survives a verified rename and grant loss without hiding a replacement',
      () async {
    final database = await SembastSqfDb.createInMemory();
    addTearDown(database.close);
    library.dispose();
    library = LocalMusicLibrary(visibilityDatabase: () => database);
    saved = folder;
    final proof = 'a' * 64;
    final originalDocument = {
      ...doc,
      'canRename': true,
      'fileName': 'track.flac',
      'visibilityKey': proof,
    };
    const unverifiedUri = '$tree/document/unverified';
    final unverifiedDocument = {...doc, 'uri': unverifiedUri};
    scan = () async => [originalDocument, unverifiedDocument];
    await library.refresh();
    final original = library.tracks.first;
    expect(library.canHideTrack(library.tracks.last), isFalse);
    expect(await library.hideTrack(library.tracks.last), isNull);
    expect(await library.hideTrack(original), isNotNull);

    const newUri = '$tree/document/primary%3AMusic%2Fnew.flac';
    final renamedDocument = {
      ...originalDocument,
      'uri': newUri,
      'identityUri': uri,
      'fileName': 'new.flac',
    };
    renamed = renamedDocument;
    expect(await library.renameTrack(original, 'new.flac'), isTrue);
    expect(library.hiddenTracks.single.fileName, 'new.flac');
    expect(library.visibleTracks.map((track) => track.uri), [unverifiedUri]);
    expect(library.trackById(original.playbackId)?.uri, newUri);
    expect(library.containsUri(newUri), isTrue);

    checkAccess = () async => false;
    await library.revalidate();
    expect(library.unavailable, isTrue);
    expect(library.hiddenTracks.single.isAvailable, isFalse);
    expect(library.visibleTracks, isEmpty);
    expect(library.trackById(original.playbackId), isNull);

    choice = folder;
    checkAccess = () async => true;
    scan = () async => [renamedDocument, unverifiedDocument];
    expect(await library.chooseFolder(), isTrue);
    expect(library.hiddenTracks.single.isAvailable, isTrue);
    expect(library.visibleTracks.map((track) => track.uri), [unverifiedUri]);

    scan = () async => [
          {...renamedDocument, 'visibilityKey': 'b' * 64},
          unverifiedDocument,
        ];
    await library.refresh();
    expect(library.hiddenTracks.single.isAvailable, isFalse);
    expect(library.visibleTracks.map((track) => track.uri),
        [newUri, unverifiedUri]);
    expect(await library.restoreTrack(library.hiddenTracks.single), isTrue);
    expect(library.hiddenTracks, isEmpty);
    expect(library.visibleTracks.map((track) => track.uri),
        [newUri, unverifiedUri]);
  });
}
