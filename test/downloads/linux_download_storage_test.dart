import 'dart:io';

import 'package:clipious/downloads/models/downloaded_video.dart';
import 'package:clipious/downloads/models/music_download_format.dart';
import 'package:clipious/downloads/services/download_storage.dart';
import 'package:clipious/downloads/services/music_download_storage.dart';
import 'package:clipious/videos/models/music_metadata.dart';
import 'package:crypto/crypto.dart';
import 'package:dio/dio.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:path/path.dart' as p;

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  final storage = DownloadStorage();
  const provider = MethodChannel('plugins.flutter.io/path_provider');
  final messenger =
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
  late Directory temporary;
  late String folder;
  late File source;
  const bytes = [0, 1, 2, 3, 4];
  final checksum = sha256.convert(bytes).toString();
  const song = DownloadedVideo(
      videoId: 'test-song',
      title: 'Title',
      profileId: 'music-a',
      lengthSeconds: 5,
      quality: 'highest-audio',
      audioOnly: true,
      downloadComplete: true,
      musicMetadata: MusicMetadata(title: 'Title', artist: 'Artist'),
      musicFormat: MusicDownloadFormat.m4a);

  setUp(() async {
    debugDefaultTargetPlatformOverride = TargetPlatform.linux;
    temporary =
        await Directory.systemTemp.createTemp('videre linux downloads ');
    final shared =
        await Directory(p.join(temporary.path, 'Music & audio')).create();
    folder = shared.uri.toString();
    source =
        await File(p.join(temporary.path, 'input.part')).writeAsBytes(bytes);
    messenger.setMockMethodCallHandler(provider, (call) async {
      expect(call.method, 'getApplicationSupportDirectory');
      return temporary.path;
    });
  });

  tearDown(() async {
    debugDefaultTargetPlatformOverride = null;
    messenger.setMockMethodCallHandler(provider, null);
    await temporary.delete(recursive: true);
  });

  test(
      'Linux private downloads stay in the selected profile, outside Documents',
      () async {
    final file = await File(await song.downloadPath).writeAsBytes(bytes);
    expect(
        file.path,
        p.join(temporary.path, 'downloads', 'profiles', 'music-a',
            'test-song.m4a'));
    final proof = await storage.musicFileProof(song);
    expect(proof, hasLength(64));
    expect(await storage.probeMusicFiles('other', [song]), isEmpty);
    expect(await storage.verifyLinuxDownload(song), isTrue);
    final edited = song.copyWith(
        sponsorEditSignature: DownloadedVideo.editedOutputSignature(checksum));
    expect(await storage.audioFileProof(edited, verifyCompletion: true), proof);
    await file.writeAsBytes(bytes.reversed.toList());
    expect(
        await storage.audioFileProof(edited, verifyCompletion: true), isNull);
    await file.delete();
    expect(await storage.verifyLinuxDownload(song), isFalse);
  });

  test('custom folder writes, inspects and reads one completed audio file',
      () async {
    final settings = DownloadFolderPreferences(
        audio: (folder: DownloadFolder(folder, 'Music'), usePrivate: false));
    expect(
        DownloadFolderPreferences.decode(settings.encode()).audio.folder?.uri,
        folder);
    final uri = await storage.prepareDocument(
        folder, null, song.fileName, song.mimeType);
    expect(await storage.isDocumentPlayable(uri, folderUri: folder), isFalse);
    await storage.writeDocument(source.path, uri, CancelToken(),
        folderUri: folder);
    final custom = song.copyWith(folderUri: folder, storageUri: uri);
    final verified =
        (await storage.probeSharedAudioFiles(song.profileId, [custom])).single;
    expect(verified.uri, uri);
    expect(verified.byteLength, bytes.length);
    expect(await storage.inspectDocument(uri, folder),
        (byteLength: bytes.length, sha256: checksum));
    expect(await storage.exportExists(uri, folder), isTrue);
    expect(
        await measureMusicDownloadStorage([custom], profileId: song.profileId),
        (bytes: bytes.length, incomplete: false));
    final destination = p.join(temporary.path, 'output.part');
    await storage.readDocument(uri, folder, destination, CancelToken());
    expect(await File(destination).readAsBytes(), bytes);
    await storage.deleteDocument(uri, folderUri: folder, pendingOnly: true);
    expect(await storage.documentSize(uri, folder), bytes.length);
    await storage.deleteDocument(uri,
        folderUri: folder, expectedSha256: checksum);
    expect(await storage.documentSize(uri, folder), 0);
  });

  test(
      'custom transfers keep existing files, enforce their folder and honor cancellation',
      () async {
    final original = await storage.prepareDocument(
        folder, null, song.fileName, song.mimeType);
    await File.fromUri(Uri.parse(original))
        .writeAsBytes(bytes.reversed.toList());
    final uri = await storage.prepareDocument(
        folder, original, song.fileName, song.mimeType);
    expect(uri, isNot(original));
    final cancel = CancelToken()..cancel();
    await expectLater(
        storage.writeDocument(source.path, uri, cancel, folderUri: folder),
        throwsA(same(cancel.cancelError)));
    expect(await storage.documentSize(uri, folder), 0);
    final denied = throwsA(isA<PlatformException>());
    await expectLater(
        storage.deleteDocument(original,
            folderUri: folder, expectedSha256: checksum),
        denied);
    await expectLater(
        storage.writeDocument(source.path, original, CancelToken(),
            folderUri: folder),
        denied);
    await expectLater(
        storage.deleteDocument(source.uri.toString(), folderUri: folder),
        denied);
    await expectLater(
        storage.prepareDocument(folder, null, '../outside.m4a', song.mimeType),
        denied);
    expect(
        await File.fromUri(Uri.parse(original)).readAsBytes(), bytes.reversed);
    expect(await source.readAsBytes(), bytes);
    expect(
        await storage.probeMusicFiles(song.profileId, [
          song.copyWith(storageUri: source.uri.toString(), folderUri: folder)
        ]),
        isEmpty);
    expect(
        DownloadFolder.fromJson(
            {'uri': 'content://android/music', 'name': 'Tree'}),
        isNull);
  });
}
