import 'dart:async';
import 'dart:io';

import 'package:clipious/downloads/models/downloaded_video.dart';
import 'package:clipious/music/models/local_music_album.dart';
import 'package:clipious/music/services/linux_music_folders.dart';
import 'package:clipious/music/services/local_music_library.dart';
import 'package:clipious/music/services/music_local_match.dart';
import 'package:clipious/music/views/components/local_music_folder.dart';
import 'package:clipious/videos/models/music_metadata.dart';
import 'package:clipious/videos/models/video.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:path/path.dart' as p;

const _song = Video(
  videoId: 'SavedSong01',
  isListed: true,
  lengthSeconds: 120,
  musicMetadata: MusicMetadata(title: 'Blue Sky', artist: 'Band', album: 'Sky'),
);
const _metadata = {
  'format': {
    'duration': '120.125',
    'tags': {
      'TITLE': 'Blue Sky',
      'artist': 'Band',
      'album': 'Sky',
      'track': '3/12',
      'disc': '1',
      'genre': 'Instrumental'
    }
  },
  'streams': [
    {'codec_type': 'audio'},
    {
      'codec_type': 'video',
      'disposition': {'attached_pic': 1}
    }
  ]
};

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  late Directory workspace;
  late Directory music;
  late File song;
  late String? selected;
  late LocalMusicLibrary library;
  late int probes;
  Completer<void>? hold;
  Completer<void>? started;

  LocalMusicLibrary open() {
    final folders = LinuxMusicFolders(
      supportDirectory: () async => workspace,
      pick: (_) async => selected,
      probe: (path) async {
        probes++;
        if (started case final start? when !start.isCompleted) start.complete();
        await hold?.future;
        if (path.endsWith('invalid.mp3')) return null;
        if (path.endsWith('video.webm')) {
          return {
            ..._metadata,
            'streams': [
              {'codec_type': 'audio'},
              {'codec_type': 'video'}
            ]
          };
        }
        return _metadata;
      },
    );
    final instance = LocalMusicLibrary(linuxFolders: folders);
    addTearDown(instance.dispose);
    return instance;
  }

  setUp(() async {
    debugDefaultTargetPlatformOverride = TargetPlatform.linux;
    addTearDown(() => debugDefaultTargetPlatformOverride = null);
    workspace = await Directory.systemTemp.createTemp('videre-linux-music-');
    addTearDown(() => workspace.delete(recursive: true));
    music = await Directory(p.join(workspace.path, 'Music #1')).create();
    selected = music.path;
    song = File(p.join(music.path, 'Band', 'Sky', '03 - blue #1.flac'));
    await song.parent.create(recursive: true);
    await song.writeAsBytes([1, 2, 3, 4]);
    probes = 0;
    hold = null;
    started = null;
    library = open();
  });

  test('approval, nested tags, persisted roots, and opt-out', () async {
    expect(supportsLocalMusicFolders, isTrue);
    await library.initialize();
    expect(library.enabled, isFalse);
    expect(probes, 0);
    expect(await library.chooseFolder(), isTrue);
    expect(library.error, isNull);
    final track = library.tracks.single;
    expect(track.uri, song.uri.toString());
    expect(track.sourceUri, music.uri);
    expect(track.durationMs, 120125);
    expect(track.discNumber, 1);
    expect(track.trackNumber, 3);
    expect(track.genres, ['Instrumental']);
    expect(groupLocalMusicAlbums(library.visibleTracks).single.title, 'Sky');
    expect(track.folderLocations.last.label, 'Music #1 / Band / Sky');
    expect(track.canEditTags, isFalse);
    expect(track.canRename, isFalse);
    expect(await library.fileIsCurrent(track), isTrue);
    expect(matchLocalMusic(_song, library.visibleTracks), same(track));
    final id = library.selectionId;
    expect(id, isNotNull);
    expect(await library.setAutomaticScan(true), isTrue);
    final reopened = open();
    await reopened.initialize();
    expect(reopened.selectionId, id);
    expect(reopened.automaticScan, isTrue);
    expect(probes, 1);
    await reopened.refresh();
    expect(reopened.tracks.single.playbackId, track.playbackId);
    await reopened.disable();
    expect(reopened.tracks, isEmpty);
    final after = open();
    await after.initialize();
    expect(after.enabled, isFalse);
    expect(await song.readAsBytes(), [1, 2, 3, 4]);
  });

  test('cached rows cannot admit changed files or a missing directory',
      () async {
    await library.chooseFolder();
    final old = library.tracks.single;
    await library.refresh();
    expect(probes, 1);
    expect(library.tracks.single, same(old));
    await library.refresh(force: true);
    expect(probes, 2);
    final fresh = library.tracks.single;
    await song.writeAsBytes([5, 6, 7, 8, 9]);
    expect(await library.fileIsCurrent(fresh), isFalse);
    await library.refresh();
    expect(probes, 3);
    expect(library.tracks.single.visibilityKey, isNot(old.visibilityKey));
    await music.rename(p.join(workspace.path, 'Gone'));
    await library.revalidate();
    expect(library.unavailable, isTrue);
    expect(library.tracks, isEmpty);
  });

  test(
      'declines duplicates, playlists and video streams, reports unreadable files',
      () async {
    for (final name in ['invalid.mp3', 'set.m3u', 'video.webm']) {
      await File(p.join(music.path, name)).writeAsBytes([1]);
    }
    await library.chooseFolder();
    expect(library.tracks, hasLength(1));
    expect(library.scanReport!.locations.single.skippedCount, 3);
    expect(probes, 3);
    final extra = await Directory(p.join(workspace.path, 'Extra')).create();
    await song.copy(p.join(extra.path, 'same.flac'));
    selected = extra.path;
    await library.chooseFolder();
    expect(library.roots, hasLength(2));
    expect(library.tracks, hasLength(2));
    expect(matchLocalMusic(_song, library.visibleTracks), isNull);
    selected = null;
    expect(await library.chooseFolder(), isFalse);
    expect(await library.removeRoot(library.roots.last), isTrue);
    expect(library.tracks.single.uri, song.uri.toString());
    final reopened = open();
    await reopened.initialize();
    expect(reopened.roots.single.uri, music.uri);
  });

  test('shared downloads only alias the same file', () async {
    final other = await song.copy(p.join(music.path, 'same size.flac'));
    await library.chooseFolder();
    final local =
        library.tracks.firstWhere((track) => track.uri == song.uri.toString());
    final aliases = await library.verifiedDownloadAliases([
      (
        download: DownloadedVideo(
            videoId: _song.videoId,
            title: 'Blue Sky',
            storageUri: local.uri,
            folderUri: song.parent.uri.toString(),
            audioOnly: true,
            quality: 'audio',
            lengthSeconds: 120),
        uri: local.uri,
        identity: local.visibilityKey!,
        byteLength: local.sizeBytes!,
        dateAdded: null,
        dateModified: local.dateModified
      )
    ]);
    expect(aliases![_song.videoId], [local]);
    expect(other.uri.toString(), isNot(local.uri));
  });

  test('cancelled rescans do not replace the approved library', () async {
    await library.chooseFolder();
    final first = library.tracks.single;
    hold = Completer<void>();
    started = Completer<void>();
    final scanning = library.refresh(force: true);
    await started!.future;
    await library.cancelScan();
    hold!.complete();
    await scanning;
    expect(library.tracks.single, same(first));
    expect(library.scanning, isFalse);
  });
}
