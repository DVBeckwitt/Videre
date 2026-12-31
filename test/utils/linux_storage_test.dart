import 'dart:convert';
import 'dart:io';

import 'package:clipious/downloads/models/downloaded_video.dart';
import 'package:clipious/downloads/services/music_download_storage.dart';
import 'package:clipious/globals.dart' as globals;
import 'package:clipious/settings/models/db/person_profile.dart';
import 'package:clipious/settings/models/db/server.dart';
import 'package:clipious/settings/models/db/settings.dart';
import 'package:clipious/utils/file_db.dart';
import 'package:clipious/utils/sembast_sqflite_database.dart';
import 'package:clipious/videos/models/music_metadata.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:path/path.dart' as p;

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  const paths = MethodChannel('plugins.flutter.io/path_provider');
  final messenger =
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
  late Directory root;
  late Directory support;
  late Directory documents;

  setUp(() async {
    debugDefaultTargetPlatformOverride = TargetPlatform.linux;
    root = await Directory.systemTemp.createTemp('videre-storage-');
    support = await Directory(p.join(root.path, 'App Data')).create();
    documents = Directory(p.join(root.path, 'Documents'));
    messenger.setMockMethodCallHandler(
        paths,
        (call) async => switch (call.method) {
              'getApplicationSupportDirectory' => support.path,
              'getApplicationDocumentsDirectory' => documents.path,
              _ => throw MissingPluginException(call.method),
            });
  });

  tearDown(() async {
    debugDefaultTargetPlatformOverride = null;
    messenger.setMockMethodCallHandler(paths, null);
    await root.delete(recursive: true);
  });

  test(
      'Linux reopens the SQLite journal with the selected profile and preferences',
      () async {
    const original = Server(id: 'original', url: 'https://original.example');
    final database = await SembastSqfDb.create();
    late PersonProfile second;
    try {
      await database.upsertServer(original);
      await database.useServer(original);
      await database.saveSetting(SettingsValue(localeSettingName, 'en'));
      second = await database.createProfile('Another listener');
      await database.useProfile(second.id);
      final account = Server(
          id: 'second', profileId: second.id, url: 'https://music.example');
      await database.upsertServer(account);
      await database.useServer(account);
      await database.saveSetting(SettingsValue(localeSettingName, 'fr'));
      await database
          .saveSetting(SettingsValue('music.preferServer.abc12345678', 'true'));
      globals.db = database;
      await FileDB().syncOnStartup();
    } finally {
      await database.close();
    }
    final file = File(p.join(support.path, 'clipious.db'));
    expect(await file.openRead(0, 16).transform(ascii.decoder).join(),
        'SQLite format 3\u0000');
    expect(
        await File(p.join(support.path, 'fileDb', 'generic_settings.json'))
            .exists(),
        isTrue);
    expect(await documents.exists(), isFalse);

    final reopened = await SembastSqfDb.create();
    try {
      expect(reopened.profileId, second.id);
      expect(await reopened.getProfiles(), contains(second));
      expect((await reopened.getCurrentlySelectedServer()).accountId, 'second');
      expect(reopened.getSettings(localeSettingName)?.value, 'fr');
      expect(reopened.getSettings('music.preferServer.abc12345678')?.value,
          'true');
      final first = reopened.forProfile(PersonProfile.defaultId);
      expect((await first.getCurrentlySelectedServer()).accountId,
          original.accountId);
      expect(first.getSettings(localeSettingName)?.value, 'en');
      expect(first.getSettings('music.preferServer.abc12345678'), isNull);
    } finally {
      await reopened.close();
    }
  });

  const song = DownloadedVideo(
      profileId: 'listener',
      videoId: 'abc12345678',
      audioOnly: true,
      quality: 'highest-audio',
      title: 'Song',
      musicMetadata: MusicMetadata(title: 'Song', artist: 'Artist'),
      lengthSeconds: 180);

  test('Linux private downloads and usage share the profile data directory',
      () async {
    final file = File(await song.downloadPath);
    expect(file.parent.path,
        p.join(support.path, 'downloads', 'profiles', song.profileId));
    await file.writeAsBytes([1, 2, 3]);
    final usage =
        await measureMusicDownloadStorage([song], profileId: song.profileId);
    expect(usage, (bytes: 3, incomplete: false));
    expect(await documents.exists(), isFalse);
  });

  test('Android retains its original documents directory', () async {
    debugDefaultTargetPlatformOverride = TargetPlatform.android;
    final file = File(
        await song.copyWith(profileId: PersonProfile.defaultId).downloadPath);
    expect(file.parent.path, p.join(documents.path, 'downloads'));
  });
}
