import 'dart:convert';
import 'dart:io';

import 'package:archive/archive.dart';
import 'package:clipious/music/services/linux_takeout.dart';
import 'package:clipious/music/services/m3u_documents.dart';
import 'package:clipious/music/services/m3u_playlist.dart';
import 'package:clipious/music/services/takeout_import.dart';
import 'package:clipious/podcasts/services/podcast_opml.dart';
import 'package:clipious/utils/linux_files.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:path/path.dart' as p;

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  final messenger =
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
  const channel = MethodChannel('plugins.flutter.io/file_selector');
  late Directory work;
  File? picked;
  String? suggested;

  setUp(() async {
    debugDefaultTargetPlatformOverride = TargetPlatform.linux;
    work = await Directory.systemTemp.createTemp('videre files ');
    picked = null;
    suggested = null;
    messenger.setMockMethodCallHandler(channel, (call) async {
      switch (call.method) {
        case 'openFile':
          return picked == null ? null : [picked!.path];
        case 'getSavePath':
          suggested = call.arguments['suggestedName'] as String;
          return picked?.path;
        default:
          throw MissingPluginException(call.method);
      }
    });
  });

  tearDown(() async {
    debugDefaultTargetPlatformOverride = null;
    messenger.setMockMethodCallHandler(channel, null);
    await work.delete(recursive: true);
  });

  test('transfers Unicode text, handles cancellation and enforces byte limits',
      () async {
    const text = 'música';
    expect(await LinuxFiles.openText(['txt']), isNull);
    expect(await LinuxFiles.saveText('notes.txt', text, () => true), isFalse);
    final file = picked = File(p.join(work.path, 'notes.txt'));
    expect(await LinuxFiles.saveText('notes.txt', text, () => true), isTrue);
    expect(suggested, 'notes.txt');
    expect(await LinuxFiles.openText(['txt']), text);
    expect(await LinuxFiles.openBytes(['txt']), utf8.encode(text));
    await expectLater(
        LinuxFiles.read(file, maxBytes: text.length), throwsFormatException);
    var checks = 0;
    expect(await LinuxFiles.write(file, [9], () => ++checks == 1), isFalse);
    expect(await file.readAsString(), text);
    expect(await work.list().length, 1);
  });

  test('Linux OPML reads the chosen feed list only', () async {
    final file = picked = File(p.join(work.path, 'Subscriptions.opml'));
    await file.writeAsString('<opml><body><outline text="Show" '
        'xmlUrl="https://podcast.example/feed.xml"/></body></opml>');
    final text = await pickPodcastOpml();
    expect(parsePodcastOpml(text!).single.feed?.host, 'podcast.example');
    await file.writeAsBytes(Uint8List(1024 * 1024 + 1));
    await expectLater(pickPodcastOpml(), throwsFormatException);
  });

  test('M3U uses the selected location and only commits a current export',
      () async {
    final file = picked = File(p.join(work.path, 'List.m3u8'));
    await file.writeAsString('previous');
    final cancelled = (await M3uDocuments.create('List'))!;
    await M3uDocuments.discard(cancelled);
    expect(await file.readAsString(), 'previous');
    final stale = (await M3uDocuments.create('List'))!;
    await expectLater(
        M3uDocuments.write(stale, ['invalid'], isCurrent: () => false),
        throwsStateError);
    expect(await file.readAsString(), 'previous');
    final output = (await M3uDocuments.create('List'))!;
    expect(suggested, 'List.m3u8');
    final target = File(p.join(work.path, 'Music', 'Song.flac'));
    final index = M3uTrackIndex([], {'linux': ''});
    final path =
        index.exportPath(linuxM3uLocation(target.uri)!, output.location);
    expect(path, 'Music/Song.flac');
    await M3uDocuments.write(output, [path!, path], isCurrent: () => true);
    final opened = (await M3uDocuments.open())!;
    expect(opened.location, output.location);
    expect(M3uDocument.parse(opened.text).entries, [path, path]);
  });

  test('Takeout reads playlist CSVs in memory and ignores unrelated exports',
      () async {
    const csv =
        'Video ID,Song Title,Artist Name\nabc12345678,Silence,Example\n';
    final file = picked = File(p.join(work.path, 'playlist.csv'));
    await file.writeAsString(csv);
    expect((await LinuxTakeout.read(file.path)).single.text, csv);
    final archive = Archive()
      ..add(ArchiveFile.string('YouTube/Playlists/Queue.csv', csv))
      ..add(ArchiveFile.string('Other/export.csv', 'Other data'));
    final zip = picked = File(p.join(work.path, 'Takeout.zip'));
    await zip.writeAsBytes(ZipEncoder().encodeBytes(archive));
    final selected = (await LinuxTakeout.pick())!;
    expect(selected.single.text, csv);
    expect(TakeoutImport.parse(selected).single.songs.single.id, 'abc12345678');
    expect(await work.list().length, 2);
  });

  test('rejects incomplete and invalid Takeout archives', () async {
    final file = File(p.join(work.path, 'broken.zip'));
    await file.writeAsBytes([0x50, 0x4b, 3, 4]);
    await expectLater(LinuxTakeout.read(file.path), throwsFormatException);
    final archive = Archive()
      ..add(ArchiveFile.string('../outside.csv', 'invalid'));
    await file.writeAsBytes(ZipEncoder().encodeBytes(archive));
    await expectLater(LinuxTakeout.read(file.path), throwsFormatException);
  });
}
