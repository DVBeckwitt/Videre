import 'dart:convert';
import 'dart:io';

import 'package:clipious/home/models/db/home_layout.dart';
import 'package:clipious/music/models/music_layout.dart';
import 'package:clipious/music/models/music_library_entry.dart';
import 'package:clipious/music/services/music_library_service.dart';
import 'package:clipious/player/models/playback_instance_fallback.dart';
import 'package:clipious/playlists/models/playlist_reference.dart';
import 'package:clipious/settings/models/db/server.dart';
import 'package:clipious/settings/models/db/settings.dart';
import 'package:clipious/settings/models/instance_activity_preferences.dart';
import 'package:clipious/settings/services/backup_files.dart';
import 'package:clipious/utils/backup.dart';
import 'package:clipious/utils/full_backup.dart';
import 'package:clipious/utils/sembast_sqflite_database.dart';
import 'package:clipious/videos/models/music_metadata.dart';
import 'package:clipious/videos/models/video.dart';
import 'package:clipious/videos/models/watch_video_selection.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:path/path.dart' as p;

void main() {
  late SembastSqfDb source;
  late SembastSqfDb target;

  setUp(() async {
    source = await SembastSqfDb.createInMemory();
    target = await SembastSqfDb.createInMemory();
  });

  tearDown(() async {
    await source.close();
    await target.close();
  });

  group('Linux backup files', () {
    late Directory temporary;
    late File selected;
    late BackupFiles files;
    setUp(() async {
      debugDefaultTargetPlatformOverride = TargetPlatform.linux;
      temporary = await Directory.systemTemp.createTemp('videre backup ');
      selected = File(p.join(temporary.path, 'backup.json'));
      files = BackupFiles(pick: (_) async => selected);
    });
    tearDown(() async {
      debugDefaultTargetPlatformOverride = null;
      await temporary.delete(recursive: true);
    });

    test(
        'encrypted profiles and library JSON round-trip without a mobile picker',
        () async {
      const password = 'synthetic backup phrase';
      const server =
          Server(url: 'https://backup.example', id: 'backup-account');
      await source.upsertServer(server);
      final archive = await source.exportFullBackup();
      final encrypted = await archive.encrypt(password);
      expect(
          await files.save('videre-full.json', encrypted, () => true), isTrue);
      final saved = (await files.open(() => true))!;
      expect(saved, encrypted);
      expect(saved, isNot(contains(server.url)));
      final imported = await target
          .restoreFullBackup(await FullBackup.decrypt(saved, password));
      expect(
          target
              .forProfile(imported.activeProfileId)
              .getAccount(server.accountId)
              ?.url,
          server.url);
      final library = await source.exportBackup();
      expect(await files.save('videre.json', library.encode(), () => true),
          isTrue);
      expect(UserBackup.parse((await files.open(() => true))!).itemCount,
          library.itemCount);
    });

    test('cancelled or superseded saves leave existing archives untouched',
        () async {
      await selected.writeAsString('previous');
      final cancelled = BackupFiles(pick: (_) async => null);
      expect(await cancelled.open(() => true), isNull);
      expect(await cancelled.save('export.json', 'new', () => true), isFalse);
      var checks = 0;
      expect(
          await files.save('export.json', 'new', () => ++checks == 1), isFalse);
      expect(await selected.readAsString(), 'previous');
      expect(await temporary.list().length, 1);
    });

    test('oversized and invalid UTF-8 imports are refused before parsing',
        () async {
      final output = await selected.open(mode: FileMode.write);
      await output.truncate(UserBackup.maxBytes + 1);
      await output.close();
      await expectLater(files.open(() => true), throwsFormatException);
      await selected.writeAsBytes([0xff, 0xfe]);
      await expectLater(files.open(() => true), throwsFormatException);
    });
  });

  test('full backups restore account settings and keep existing profiles',
      () async {
    final another = await source.createProfile('Second listener');
    const selected = Server(
      url: 'https://same.example/invidious',
      id: 'selected',
      name: 'Cookie account',
      sidCookie: 'SID=synthetic-session',
      customHeaders: {'X-Fixture': 'synthetic-header'},
      inUse: true,
    );
    final other = Server(
      url: selected.url,
      profileId: another.id,
      id: 'other',
      name: 'API account',
      authToken: 'synthetic-token',
      gatewayEnabled: true,
      inUse: true,
    );
    await source.upsertServer(selected);
    await source.forProfile(another.id).upsertServer(other);
    await source.renameProfile(source.profileId, 'First listener');
    await source.saveSetting(SettingsValue(localeSettingName, 'en'));
    await source
        .saveSetting(SettingsValue(musicLibraryGridViewSettingName, 'true'));
    await source.saveSetting(SettingsValue('download-folder', 'local-uri'));
    await source.saveSetting(SettingsValue(
        'instanceActivityPreference.video',
        jsonEncode({
          'version': 1,
          'primary': PlaybackInstanceFallback.explicitChoiceId(selected),
          'backups': [PlaybackInstanceFallback.explicitChoiceId(other)],
        })));
    await source.upsertHomeLayout(HomeLayout()..showBigSource = false);

    final pin = PlaylistReference(
      kind: PlaylistSourceKind.account,
      playlistId: 'IVPtest',
      profileId: source.profileId,
      accountId: selected.accountId,
      origin: Uri.parse(selected.url).origin,
    );
    final layout = const MusicLayout.defaults().copyWith(homePins: [pin]);
    await source
        .saveSetting(SettingsValue(musicLayoutSettingName, layout.encode()));
    await source.saveSetting(SettingsValue(
        'music-collection-playlist-order:${pin.key}', 'by-title'));
    final library = MusicLibraryService.forProfile(source, source.profileId);
    await library.save(MusicLibraryEntry(
      kind: MusicLibraryKind.song,
      id: 'abcdefghijk',
      title: 'Saved recording',
      watchSource: WatchVideoAccount.fromServer(selected),
      isListed: false,
    ));
    await library.save(MusicLibraryEntry.song(
      WatchVideoSelection.bindProvisionalPlaylistMember(
        const Video(
            videoId: 'provisional',
            musicMetadata:
                MusicMetadata(title: 'Playlist member', artist: 'Artist')),
        selected,
      ),
    ));
    await source.useProfile(another.id);

    final existing = Server(
      url: selected.url,
      id: 'selected',
      authToken: 'existing-target-token',
      inUse: true,
    );
    await target.upsertServer(existing);
    await target.saveSetting(SettingsValue(localeSettingName, 'fr'));
    await target
        .saveSetting(SettingsValue(musicLibraryGridViewSettingName, 'false'));
    await target.saveSetting(SettingsValue('download-folder', 'target-uri'));

    final backup = await source.exportFullBackup();
    final result = await target.restoreFullBackup(backup);
    final firstId = result.profileIds['default']!;
    final secondId = result.profileIds[another.id]!;
    expect(firstId, isNot('default'));
    expect(result.activeProfileId, secondId);
    expect(target.profileId, 'default');
    expect(target.getSettings(localeSettingName)?.value, 'fr');
    expect(target.getSettings(musicLibraryGridViewSettingName)?.value, 'false');
    expect(target.getSettings('download-folder')?.value, 'target-uri');
    expect(await target.getCurrentlySelectedServer(), existing);

    final first = target.forProfile(firstId);
    final second = target.forProfile(secondId);
    final firstServer = await first.getCurrentlySelectedServer();
    final secondServer = await second.getCurrentlySelectedServer();
    expect(firstServer.url, selected.url);
    expect(firstServer.sidCookie, selected.sidCookie);
    expect(firstServer.customHeaders, selected.customHeaders);
    expect(firstServer.profileId, firstId);
    expect(secondServer.authToken, other.authToken);
    expect(secondServer.gatewayEnabled, isTrue);
    expect(secondServer.profileId, secondId);
    expect(first.getSettings(localeSettingName)?.value, 'en');
    expect(first.getSettings(restoredLibrarySettingName)?.value, 'true');
    expect(first.getHomeLayout().showBigSource, isFalse);
    expect((await target.getProfiles()).map((profile) => profile.name),
        unorderedEquals(['Default', 'First listener', 'Second listener']));

    final route =
        InstanceActivityPreferences.preference(first, InstanceActivity.video);
    expect(route.primaryChoice,
        PlaybackInstanceFallback.explicitChoiceId(firstServer));
    expect(route.backups,
        [PlaybackInstanceFallback.explicitChoiceId(secondServer)]);
    final restoredLayout =
        MusicLayout.decode(first.getSettings(musicLayoutSettingName)?.value);
    expect(restoredLayout.homePins.single.resolveServer(first), firstServer);
    expect(
        first
            .getSettings(
                'music-collection-playlist-order:${restoredLayout.homePins.single.key}')
            ?.value,
        'by-title');
    final restoredLibrary = MusicLibraryService.forProfile(target, firstId);
    final saved = restoredLibrary.savedSong('abcdefghijk')!;
    expect(saved.title, 'Saved recording');
    expect(saved.watchSource?.resolve(first), firstServer);
    expect(saved.watchSource?.isProvisionalPlaylistOrigin, isFalse);
    final provisional = restoredLibrary.savedSong('provisional')!.toVideo();
    expect(provisional.watchSource?.resolve(first), firstServer);
    expect(provisional.watchSource?.isProvisionalPlaylistOrigin, isTrue);
    expect(provisional.canRoutePublicly, isFalse);
  });

  test('full backups require fresh consent to preload paused players',
      () async {
    const settings = [
      preloadPausedMusicSettingName,
      preloadPausedVideoSettingName
    ];
    for (final name in settings) {
      await source.saveSetting(SettingsValue(name, 'true'));
    }

    final backup = await source.exportFullBackup();
    final payload =
        jsonDecode(jsonEncode(backup.payload)) as Map<String, Object?>;
    final profiles = payload['profiles'] as List;
    final exported = profiles.single['stores']['settings'] as List;
    for (final name in settings) {
      expect(exported.where((row) => row['key'] == name), isEmpty);
      exported
          .add({'key': name, 'value': SettingsValue(name, 'true').toJson()});
    }
    final restored =
        await target.restoreFullBackup(FullBackup.fromPayload(payload));
    for (final name in settings) {
      expect(target.forProfile(restored.activeProfileId).getSettings(name),
          isNull);
    }
  });

  test('an invalid instance leaves all target profiles and settings intact',
      () async {
    final later = await source.createProfile('Second listener');
    await source.forProfile(later.id).upsertServer(Server(
        url: 'https://instance.example',
        profileId: later.id,
        id: 'instance',
        sidCookie: 'SID=synthetic-session',
        inUse: true));
    final backup = await source.exportFullBackup();
    final payload =
        jsonDecode(jsonEncode(backup.payload)) as Map<String, Object?>;
    final profiles = payload['profiles'] as List;
    final profile = profiles
        .cast<Map<String, dynamic>>()
        .singleWhere((row) => row['id'] == later.id);
    final servers =
        (profile['stores'] as Map<String, dynamic>)['serviers'] as List;
    (servers.single['value'] as Map<String, dynamic>)['url'] =
        'file:///fixture';

    await target.saveSetting(SettingsValue(localeSettingName, 'fr'));
    final originalProfiles = await target.getProfiles();
    await expectLater(target.restoreFullBackup(FullBackup.fromPayload(payload)),
        throwsFormatException);
    expect(await target.getProfiles(), originalProfiles);
    expect(target.profileId, 'default');
    expect(target.getSettings(localeSettingName)?.value, 'fr');
    expect(target.getSettings(restoredLibrarySettingName), isNull);
  });

  test('restored legacy local playlists acquire distinct stored occurrence IDs',
      () async {
    const key = 'local-playlists';
    final legacy = jsonEncode([
      {
        'playlistId': 'local:restored',
        'title': 'Legacy',
        'author': '',
        'videoCount': 2,
        'videos': [
          {'videoId': 'repeated', 'indexId': 'repeated'},
          {'videoId': 'repeated', 'indexId': 'repeated'}
        ]
      }
    ]);
    final payload = (await source.exportFullBackup()).payload;
    final profile = (payload['profiles'] as List).single;
    final rows = profile['stores']['settings'] as List;
    rows.add({'key': key, 'value': SettingsValue(key, legacy).toJson()});
    final restored =
        await target.restoreFullBackup(FullBackup.fromPayload(payload));
    final imported = target.forProfile(restored.activeProfileId);
    expect(imported.getSettings(key)?.value, legacy);
    await target.getProfiles();
    final saved = jsonDecode(imported.getSettings(key)!.value) as List;
    final videos = saved.single['videos'] as List;
    final ids = videos.map((video) => video['indexId']).toSet();
    expect(ids, hasLength(2));
    expect(ids, everyElement(startsWith('legacy-')));
    expect(target.getSettings(key), isNull);
  });

  test('a captured profile cannot read or import every person’s data',
      () async {
    final backup = await source.exportFullBackup();
    final captured = source.forProfile(source.profileId);
    await expectLater(captured.exportFullBackup(), throwsStateError);
    await expectLater(captured.restoreFullBackup(backup), throwsStateError);
  });
}
