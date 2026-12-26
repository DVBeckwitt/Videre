import 'dart:async';
import 'dart:io';
import 'dart:convert';
import 'dart:isolate';

import 'package:clipious/globals.dart' as globals;
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:clipious/notifications/models/db/channel_notifications.dart';
import 'package:clipious/notifications/models/db/playlist_notifications.dart';
import 'package:clipious/notifications/models/db/subscription_notifications.dart';
import 'package:clipious/settings/models/db/server.dart';
import 'package:clipious/settings/models/db/settings.dart';
import 'package:clipious/settings/models/errors/no_server_selected.dart';
import 'package:clipious/utils/file_db.dart';
import 'package:clipious/utils/file_db_lock.dart';
import 'package:clipious/utils/sembast_sqflite_database.dart';
import 'package:logging/logging.dart';
import 'package:path/path.dart' as p;

Future<void> _contendForRetiredFile(List<Object> arguments) async {
  final output = arguments[0] as SendPort;
  final folder = arguments[1] as String;
  output.send('started');
  try {
    await withFileDbLock(File(p.join(folder, 'profile.lock')), () async {
      output.send('entered');
      if (await File(p.join(folder, 'profile_deleted.marker')).exists()) {
        output.send('retired');
        return;
      }
      await File(p.join(folder, 'notification_cursors.json'))
          .writeAsString('unexpected stale write');
    });
    output.send('finished');
  } catch (error) {
    output.send('failed: $error');
  }
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  const pathProvider = MethodChannel('plugins.flutter.io/path_provider');
  final messenger =
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
  late Directory documentsDirectory;
  late SembastSqfDb database;

  Future<Object?> documentsPath(MethodCall _) async => documentsDirectory.path;

  setUp(() async {
    documentsDirectory =
        await Directory.systemTemp.createTemp('videre-file-db-test-');
    messenger.setMockMethodCallHandler(pathProvider, documentsPath);
    database = await SembastSqfDb.createInMemory();
    globals.db = database;
  });

  tearDown(() async {
    messenger.setMockMethodCallHandler(pathProvider, null);
    await database.close();
    if (await documentsDirectory.exists()) {
      await documentsDirectory.delete(recursive: true);
    }
  });

  ({Future<void> entered, void Function() release}) blockNextDocumentsLookup() {
    final entered = Completer<void>();
    final release = Completer<void>();
    var pending = true;
    messenger.setMockMethodCallHandler(pathProvider, (_) async {
      if (pending) {
        pending = false;
        entered.complete();
        await release.future;
      }
      return documentsDirectory.path;
    });
    addTearDown(() {
      if (!release.isCompleted) release.complete();
    });
    return (entered: entered.future, release: release.complete);
  }

  test('subscription notification file db', () async {
    FileDB db = FileDB();

    var n = await db.getLastSubscriptionNotification();
    expect(n == null, true);

    await db
        .setLastSubscriptionNotification(SubscriptionNotification("abc", 123));
    n = await db.getLastSubscriptionNotification();
    expect(n != null, true);
    expect(n!.lastSeenVideoId, "abc");
    expect(n.timestamp, 123);
  });

  test('a bell read resolves its directory once and rechecks retirement',
      () async {
    final files = FileDB();
    await files.upsertChannelNotification(
        ChannelNotification('channel', 'A channel', 'newest', 123));
    var lookups = 0;
    messenger.setMockMethodCallHandler(pathProvider, (call) {
      lookups++;
      return documentsPath(call);
    });
    final bell = await files.getChannelNotification('channel');
    expect(bell?.lastSeenVideoId, 'newest');
    expect(lookups, 1);
    await File(
            p.join(documentsDirectory.path, 'fileDb', 'profile_deleted.marker'))
        .create();
    await expectLater(
        files.getChannelNotification('channel'), throwsStateError);
    expect(lookups, 2);
  });

  test('background metadata never enables legacy direct playback', () {
    expect(FileDB().getSettings(useProxySettingName)?.value, 'true');
  });

  test('unchanged startup preserves both files and repairs a missing archive',
      () async {
    final files = FileDB();
    const account = Server(url: 'https://example.invalid', id: 'current');
    await database.upsertServer(account);
    await files.syncOnStartup();
    await files.syncOnStartup();
    final folder = p.join(documentsDirectory.path, 'fileDb');
    final mirror = File(p.join(folder, 'generic_settings.json'));
    final archive = File(p.join(folder, 'profile_settings.json'));
    final original = await mirror.readAsString();
    expect(await archive.readAsString(), original);
    final stamp = DateTime.utc(2001);
    await mirror.setLastModified(stamp);
    await archive.setLastModified(stamp);
    await files.syncOnStartup();
    expect(await mirror.lastModified(), stamp.toLocal());
    expect(await archive.lastModified(), stamp.toLocal());

    await archive.delete();
    await files.syncOnStartup();
    expect(await archive.readAsString(), original);
    expect(await mirror.lastModified(), stamp.toLocal());

    await database.saveSetting(SettingsValue(localeSettingName, 'fr'));
    await files.syncOnStartup();
    expect(jsonDecode(await mirror.readAsString())['locale'], 'fr');
    expect(await archive.readAsString(), original);
    await files.syncOnStartup();
    expect(await archive.readAsString(), await mirror.readAsString());
  });

  test('startup reports an unreadable archive and retries after repair',
      () async {
    final files = FileDB();
    await files.syncOnStartup();
    final path =
        p.join(documentsDirectory.path, 'fileDb', 'profile_settings.json');
    final blocked = await Directory(path).create();
    await expectLater(
        files.syncOnStartup(), throwsA(isA<FileSystemException>()));
    await blocked.delete();
    await files.syncOnStartup();
    expect(await File(path).exists(), isTrue);
  });

  test('startup repairs individual malformed fields in the notification mirror',
      () async {
    final files = FileDB();
    const account = Server(url: 'https://example.invalid', id: 'current');
    await database.upsertServer(account);
    await database.useServer(account);
    await files.useServer(account);
    final mirror = File(
        p.join(documentsDirectory.path, 'fileDb', 'generic_settings.json'));
    for (final flag in [null, 'true', 1, true]) {
      await mirror.writeAsString(jsonEncode({
        'profileId': 'default',
        if (flag != null) 'subscriptionNotifications': flag,
        'locale': 123,
        'legacyNotificationAccountId': false,
        'server': {'url': 12},
      }));
      await files.syncWithDb();
      final settings = await files.getGenericSettings();
      expect(settings.profileId, 'default');
      expect(settings.server?.accountId, 'current');
      expect(settings.subscriptionNotifications, flag == true);
      expect(settings.locale, isNull);
      expect(settings.legacyNotificationAccountId, isNull);
    }
  });

  test('startup recovers an unowned mirror from the selected profile only',
      () async {
    final files = FileDB();
    await files.setSubscriptionNotifications(true);
    final person = await database.createProfile('Second');
    await database.useProfile(person.id);
    await files.useProfile(person.id);
    final account =
        Server(profileId: person.id, url: 'https://example.invalid', id: 'two');
    await database.upsertServer(account);
    await database.useServer(account);
    await files.useServer(account);
    final mirror = File(
        p.join(documentsDirectory.path, 'fileDb', 'generic_settings.json'));
    final defaultArchive = File(
        p.join(documentsDirectory.path, 'fileDb', 'profile_settings.json'));
    final original = await defaultArchive.readAsString();
    for (final damaged in [
      '{',
      '{}',
      for (final owner in [null, 0, ''])
        jsonEncode({
          'profileId': owner,
          'subscriptionNotifications': true,
          'server': const Server(url: 'https://other.invalid').toJson(),
        }),
    ]) {
      await mirror.writeAsString(damaged);
      await files.syncWithDb();
      final settings = await files.getGenericSettings();
      expect(settings.profileId, person.id);
      expect(settings.server?.accountId, 'two');
      expect(settings.subscriptionNotifications, isFalse);
      expect(await defaultArchive.readAsString(), original);
    }
  });

  test('notification account mirrors preserve login without playback grants',
      () async {
    final fileDb = FileDB();
    const account = Server(
        url: 'https://frontend.example',
        id: 'notifications',
        authToken: 'fixture-token',
        customHeaders: {'X-Instance': 'fixture'},
        mediaCompanionOrigins: ['https://companion.example']);
    final notificationAccount = account.copyWith(mediaCompanionOrigins: []);
    await fileDb.useServer(account);
    expect(await fileDb.getCurrentlySelectedServer(), notificationAccount);
    expect(await fileDb.forAccount(account).getCurrentlySelectedServer(),
        notificationAccount);
    final mirror = File(
        p.join(documentsDirectory.path, 'fileDb', 'generic_settings.json'));
    final json =
        jsonDecode(await mirror.readAsString()) as Map<String, dynamic>;
    final saved = json['server'] as Map<String, dynamic>;
    expect(saved.containsKey('mediaCompanionOrigins'), isFalse);

    // Older or malformed snapshots cannot grant playback or break checks for new uploads.
    saved['mediaCompanionOrigins'] = [1, 'https://old.example'];
    await mirror.writeAsString(jsonEncode(json));
    expect(await fileDb.getCurrentlySelectedServer(), notificationAccount);
  });

  for (final channel in [true, false]) {
    final kind = channel ? 'channel' : 'playlist';
    test('one unreadable $kind does not disable other notification bells',
        () async {
      final folder = Directory(p.join(documentsDirectory.path, 'fileDb'));
      await folder.create(recursive: true);
      final file = File(p.join(folder.path, '${kind}_notifications.json'));
      final original = jsonEncode({
        'broken': {'${kind}Id': 'broken'},
        'ok': channel
            ? ChannelNotification('ok', 'Channel', 'last', 12).toJson()
            : PlaylistNotification('ok', 3, 12, 'Playlist').toJson(),
      });
      await file.writeAsString(original);
      final files = FileDB();
      if (channel) {
        expect(
            (await files.getChannelNotification('ok'))?.channelName, 'Channel');
        expect(await files.getChannelNotification('missing'), isNull);
        expect(
            (await files.getAllChannelNotifications()).single.channelId, 'ok');
      } else {
        expect((await files.getPlaylistNotification('ok'))?.playlistName,
            'Playlist');
        expect(await files.getPlaylistNotification('missing'), isNull);
        expect((await files.getAllPlaylistNotifications()).single.playlistId,
            'ok');
      }
      expect(await file.readAsString(), original);
    });
  }

  test('test playlist notifications file db', () async {
    FileDB db = FileDB();

    var notifs = await db.getAllPlaylistNotifications();
    expect(notifs.isEmpty, true);

    await db.upsertPlaylistNotification(
        PlaylistNotification("abc", 5, 1234, "My playlist"));
    notifs = await db.getAllPlaylistNotifications();
    expect(notifs.length, 1);

    var n = await db.getPlaylistNotification("abc");
    expect(n != null, true);
    expect(n!.playlistId, "abc");
    expect(n.lastVideoCount, 5);
    expect(n.timestamp, 1234);
    expect(n.playlistName, "My playlist");

    // we shouldn't be able to change the playlistId
    n.lastVideoCount = 6;
    n.timestamp = 1235;
    n.playlistName = "new name";

    await db.upsertPlaylistNotification(n);

    // making sure we're not creating new entries on edit
    notifs = await db.getAllPlaylistNotifications();
    expect(notifs.length, 1);

    n = await db.getPlaylistNotification("abc");
    expect(n != null, true);
    expect(n!.playlistId, "abc");
    expect(n.lastVideoCount, 6);
    expect(n.timestamp, 1235);
    expect(n.playlistName, "new name");

    // testing the method to directly set video count
    await db.setPlaylistNotificationLastViewedVideo("abc", 7);
    n = await db.getPlaylistNotification("abc");
    expect(n != null, true);
    expect(n!.playlistId, "abc");
    expect(n.lastVideoCount, 7);
    // not testing timestamp as it is set by the method
    expect(n.playlistName, "new name");

    // i can have more than one notifications
    var newNotif = PlaylistNotification("123", 123, 123, "another playlist");
    await db.upsertPlaylistNotification(newNotif);

    notifs = await db.getAllPlaylistNotifications();
    expect(notifs.length, 2);

    //we should be able to get notifications separately if there are more than one
    n = await db.getPlaylistNotification("123");
    expect(n != null, true);
    expect(n!.playlistId, "123");

    n = await db.getPlaylistNotification("abc");
    expect(n != null, true);
    expect(n!.playlistId, "abc");

    // we remove everything to test
    await db.deletePlaylistNotification(n);
    await db.deletePlaylistNotification(newNotif);

    notifs = await db.getAllPlaylistNotifications();
    expect(notifs.length, 0);

    // i should be able to try to delete something that doesn't exist without problem
    await db.deletePlaylistNotification(
        PlaylistNotification("anotherid", 123, 123, "oops"));
  });

  test('Channel notifications', () async {
    FileDB db = FileDB();

    var notifs = await db.getAllChannelNotifications();
    expect(notifs.isEmpty, true);

    await db.upsertChannelNotification(
        ChannelNotification("abc", "channel1", "abc", 123));
    notifs = await db.getAllChannelNotifications();
    expect(notifs.length, 1);

    var n = await db.getChannelNotification("abc");
    expect(n != null, true);
    expect(n!.channelId, "abc");
    expect(n.lastSeenVideoId, "abc");
    expect(n.timestamp, 123);
    expect(n.channelName, "channel1");

    // we shouldn't be able to change the playlistId
    n.lastSeenVideoId = "def";
    n.timestamp = 1235;
    n.channelName = "new channel1";

    await db.upsertChannelNotification(n);

    // making sure we're not creating new entries on edit
    notifs = await db.getAllChannelNotifications();
    expect(notifs.length, 1);

    n = await db.getChannelNotification("abc");
    expect(n != null, true);
    expect(n!.channelId, "abc");
    expect(n.lastSeenVideoId, "def");
    expect(n.timestamp, 1235);
    expect(n.channelName, "new channel1");

    // testing the method to directly set video count
    await db.setChannelNotificationLastViewedVideo("abc", "aaa");
    n = await db.getChannelNotification("abc");
    expect(n != null, true);
    expect(n!.channelId, "abc");
    expect(n.lastSeenVideoId, "aaa");
    expect(n.channelName, "new channel1");

    // i can have more than one notifications
    var newNotif = ChannelNotification("abcd", "channel1", "abc", 123);
    await db.upsertChannelNotification(newNotif);

    // i should be able to get all notifs properly if there's more than 1
    n = await db.getChannelNotification("abcd");
    expect(n != null, true);
    expect(n!.channelId, "abcd");

    // we try the first one again
    n = await db.getChannelNotification("abc");
    expect(n != null, true);
    expect(n!.channelId, "abc");

    notifs = await db.getAllChannelNotifications();
    expect(notifs.length, 2);

    // we remove everything to test
    await db.deleteChannelNotification(n);
    await db.deleteChannelNotification(newNotif);

    notifs = await db.getAllChannelNotifications();
    expect(notifs.length, 0);

    // i should be able to try to delete something that doesn't exist without problem
    await db.deleteChannelNotification(
        ChannelNotification("fdafa", "channelNamefdsfas", "fsdfsdf", 1313));
  });

  test('generic settings logs exclude credentials', () async {
    const credential = 'credential-marker-42';
    final previousLevel = Logger.root.level;
    final records = <LogRecord>[];
    Logger.root.level = Level.ALL;
    final subscription = Logger.root.onRecord.listen(records.add);
    addTearDown(() async {
      Logger.root.level = previousLevel;
      await subscription.cancel();
    });

    await FileDB().updateGenericSettings(FileDbGenericSettings()
      ..server = const Server(
        url: 'https://inv.example',
        authToken: credential,
        sidCookie: credential,
        customHeaders: {'Authorization': credential},
      ));

    final messages = records.map((record) => record.message).join('\n');
    expect(messages, contains('Writing json to'));
    expect(messages, isNot(contains(credential)));
  });

  test('concurrent generic settings changes preserve unrelated fields',
      () async {
    const server = Server(url: 'https://inv.example');
    await Future.wait([
      FileDB().setLocale('fr'),
      FileDB().setSubscriptionNotifications(true),
      FileDB().useServer(server),
    ]);

    final settings = await FileDB().getGenericSettings();
    expect(settings.locale, 'fr');
    expect(settings.subscriptionNotifications, isTrue);
    expect(settings.server, server);
  });

  test('profile snapshots survive restart and new people have no account',
      () async {
    final storage = FileDB();
    const original = Server(url: 'https://inv.example', authToken: 'original');
    await storage.useServer(original);
    await storage.setLocale('fr');
    await storage.setSubscriptionNotifications(true);
    await storage.upsertChannelNotification(
        ChannelNotification('channel', 'Original channel', 'first', 1));

    await storage.useProfile('second');
    final restarted = FileDB();
    expect((await restarted.getGenericSettings()).profileId, 'second');
    expect(restarted.profileId, 'second');
    expect(await restarted.getServers(), isEmpty);
    await expectLater(restarted.getCurrentlySelectedServer(),
        throwsA(isA<NoServerSelected>()));
    expect(await restarted.getLocale(), isNull);
    expect(await restarted.getSubscriptionNotifications(), isFalse);
    expect(await restarted.getAllChannelNotifications(), isEmpty);

    const second = Server(
        url: 'https://inv.example',
        profileId: 'second',
        id: 'second-account',
        authToken: 'second');
    await restarted.useServer(second);
    await restarted.setLocale('de');
    await restarted.upsertChannelNotification(
        ChannelNotification('channel', 'Second channel', 'second', 2));
    await restarted.useProfile('default');

    expect(await FileDB().getCurrentlySelectedServer(), original);
    expect(await FileDB().getLocale(), 'fr');
    expect(await FileDB().getSubscriptionNotifications(), isTrue);
    expect((await FileDB().getChannelNotification('channel'))!.channelName,
        'Original channel');
    expect(await restarted.forProfile('second').getCurrentlySelectedServer(),
        second);
    expect(await restarted.forProfile('second').getLocale(), 'de');
  });

  test('fixed profile updates cannot change the active person', () async {
    final storage = FileDB();
    const first = Server(url: 'https://first.example', authToken: 'first');
    const second = Server(
        url: 'https://second.example',
        profileId: 'second',
        id: 'second-account',
        authToken: 'second');
    await storage.useServer(first);
    final captured = storage.forProfile('default');
    await storage.useProfile('second');
    await storage.useServer(second);
    await captured.useServer(first.copyWith(authToken: 'refreshed'));
    await captured.setLocale('es');
    await captured.upsertPlaylistNotification(
        PlaylistNotification('playlist', 3, 1, 'First playlist'));

    expect(await storage.getCurrentlySelectedServer(), second);
    expect(await storage.getLocale(), isNull);
    expect(await storage.getAllPlaylistNotifications(), isEmpty);
    expect(
        (await captured.getCurrentlySelectedServer()).authToken, 'refreshed');
    expect(await captured.getLocale(), 'es');
    expect(() => captured.useServer(second), throwsStateError);
    expect(() => captured.useProfile('second'), throwsStateError);
  });

  test('queued credential refresh cannot reselect a superseded account',
      () async {
    final storage = FileDB();
    const first =
        Server(url: 'https://inv.example', id: 'first', authToken: 'a');
    const second =
        Server(url: 'https://inv.example', id: 'second', authToken: 'b');
    await database.upsertServer(first);
    await database.upsertServer(second);
    await storage.useServer(first);

    final gate = blockNextDocumentsLookup();
    final switching = storage.useServer(second);
    await gate.entered;
    final staleRefresh = storage.forProfile('default').refreshAccount(first);
    await database.useServer(second);
    gate.release();
    await Future.wait([switching, staleRefresh]);

    expect((await storage.getCurrentlySelectedServer()).accountId, 'second');
    expect((await storage.getCurrentlySelectedServer()).authToken, 'b');
  });

  test('queued credential refresh mirrors the latest saved tokens', () async {
    final storage = FileDB();
    const account =
        Server(url: 'https://inv.example', id: 'account', authToken: 'old');
    await database.upsertServer(account);
    await storage.useServer(account);

    final gate = blockNextDocumentsLookup();
    final preceding = storage.setLocale('fr');
    await gate.entered;
    final refresh = storage.refreshAccount(account);
    await database.upsertServer(
        database.getServer('account')!.copyWith(authToken: 'latest'));
    gate.release();
    await Future.wait([preceding, refresh]);

    expect((await storage.getCurrentlySelectedServer()).authToken, 'latest');
    expect(await storage.getLocale(), 'fr');
  });

  test('refresh of a deleted legacy account cannot mirror its URL replacement',
      () async {
    final storage = FileDB();
    const legacy = Server(url: 'https://inv.example', authToken: 'legacy');
    const replacement = Server(
        url: 'https://inv.example', id: 'replacement', authToken: 'other');
    await database.upsertServer(legacy);
    await storage.useServer(legacy);
    await database.upsertServer(replacement);
    await database.deleteServerById(legacy);
    await database.useServer(replacement);

    await storage.refreshAccount(legacy);

    expect((await storage.getCurrentlySelectedServer()).accountId,
        legacy.accountId);
    expect((await storage.getCurrentlySelectedServer()).authToken, 'legacy');
    // Selection synchronization, rather than the stale authentication result,
    // remains responsible for moving the mirror to another saved account.
    await storage.syncWithDb();
    expect((await storage.getCurrentlySelectedServer()).accountId,
        replacement.accountId);
    expect((await storage.getCurrentlySelectedServer()).authToken, 'other');
  });

  test('queued credential refresh cannot change a newly selected person',
      () async {
    final storage = FileDB();
    const account = Server(
        url: 'https://inv.example', id: 'account', authToken: 'original');
    await database.upsertServer(account);
    await storage.useServer(account);
    final person = await database.createProfile('Second person');

    final gate = blockNextDocumentsLookup();
    final switching = storage.useProfile(person.id);
    await gate.entered;
    final staleRefresh = storage.forProfile('default').refreshAccount(account);
    await database.useProfile(person.id);
    gate.release();
    await Future.wait([switching, staleRefresh]);

    final active = await storage.getGenericSettings();
    expect(active.profileId, person.id);
    expect(active.server, isNull);
  });

  test('queued full synchronization resolves the current account and tokens',
      () async {
    final storage = FileDB();
    const first =
        Server(url: 'https://inv.example', id: 'first', authToken: 'a');
    const second =
        Server(url: 'https://inv.example', id: 'second', authToken: 'old-b');
    await database.upsertServer(first);
    await database.upsertServer(second);
    await storage.useServer(first);

    final gate = blockNextDocumentsLookup();
    final preceding = storage.setLocale('fr');
    await gate.entered;
    final syncing = storage.syncWithDb();
    await database.useServer(second);
    await database.upsertServer(
        database.getServer('second')!.copyWith(authToken: 'latest-b'));
    gate.release();
    await Future.wait([preceding, syncing]);

    final selected = await storage.getCurrentlySelectedServer();
    expect(selected.accountId, 'second');
    expect(selected.authToken, 'latest-b');
  });

  test('queued empty-profile synchronization keeps a newly added first account',
      () async {
    final storage = FileDB();
    final gate = blockNextDocumentsLookup();
    final preceding = storage.setLocale('fr');
    await gate.entered;
    final syncing = storage.syncWithDb();
    const account = Server(
        url: 'https://inv.example', id: 'first-account', authToken: 'new');
    await database.upsertServer(account);
    gate.release();
    await Future.wait([preceding, syncing]);

    final selected = await storage.getCurrentlySelectedServer();
    expect(selected.accountId, 'first-account');
    expect(selected.authToken, 'new');
  });

  test('stale or already initialized receipts do not rewrite the cursor file',
      () async {
    final storage = FileDB();
    await storage.setLastSubscriptionNotification(
        SubscriptionNotification('new subscription video', 100));
    await storage.upsertChannelNotification(
        ChannelNotification('channel', 'Title', 'new channel video', 100));
    await storage.upsertPlaylistNotification(
        PlaylistNotification('playlist', 3, 100, 'Title'));
    final cursors = File(
        p.join(documentsDirectory.path, 'fileDb', 'notification_cursors.json'));
    final stamp = DateTime.utc(2001);
    await cursors.setLastModified(stamp);
    final contents = await cursors.readAsString();

    await storage.setLastSubscriptionNotification(
        SubscriptionNotification('old subscription video', 20),
        ifNotNewerThan: 20);
    await storage.setChannelNotificationLastViewedVideo('channel', 'old',
        ifNotNewerThan: 20);
    await storage.setChannelNotificationLastViewedVideo('channel', 'baseline',
        onlyIfUninitialized: true);
    await storage.setPlaylistNotificationLastViewedVideo('playlist', 1,
        ifUnchanged: PlaylistNotification('playlist', 2, 100, 'Title'));
    expect(await cursors.readAsString(), contents);
    expect(await cursors.lastModified(), stamp.toLocal());

    await storage.setPlaylistNotificationLastViewedVideo('playlist', 4,
        ifUnchanged: PlaylistNotification('playlist', 3, 100, 'Title'));
    expect(
        (await storage.getPlaylistNotification('playlist'))?.lastVideoCount, 4);
  });

  test('same-person accounts have independent notification cursors', () async {
    final storage = FileDB();
    const first = Server(url: 'https://inv.example', id: 'first');
    const second = Server(url: 'https://inv.example', id: 'second');
    await storage.useServer(first);
    await storage.upsertChannelNotification(
        ChannelNotification('channel', 'Shared channel', 'first-video', 1));
    await storage.upsertPlaylistNotification(
        PlaylistNotification('playlist', 4, 1, 'Shared playlist'));
    await storage.setLastSubscriptionNotification(
        SubscriptionNotification('first-subscription', 1));
    final captured = storage.forAccount(first);

    await storage.useServer(second);
    expect((await storage.getChannelNotification('channel'))!.lastSeenVideoId,
        isEmpty);
    expect(
        (await storage.getPlaylistNotification('playlist'))!.lastVideoCount, 0);
    expect(await storage.getLastSubscriptionNotification(), isNull);
    await storage.setChannelNotificationLastViewedVideo(
        'channel', 'second-video');
    await storage.setPlaylistNotificationLastViewedVideo('playlist', 8);
    await storage.setLastSubscriptionNotification(
        SubscriptionNotification('second-subscription', 2));
    await captured.setChannelNotificationLastViewedVideo(
        'channel', 'late-first-video');
    await captured.setLastSubscriptionNotification(
        SubscriptionNotification('late-first-subscription', 3));

    expect(await captured.getCurrentlySelectedServer(), first);
    expect(await storage.getCurrentlySelectedServer(), second);
    expect((await storage.getChannelNotification('channel'))!.lastSeenVideoId,
        'second-video');
    expect((await captured.getChannelNotification('channel'))!.lastSeenVideoId,
        'late-first-video');
    expect((await captured.getPlaylistNotification('playlist'))!.lastVideoCount,
        4);
    expect((await storage.getLastSubscriptionNotification())!.lastSeenVideoId,
        'second-subscription');
    expect((await captured.getLastSubscriptionNotification())!.lastSeenVideoId,
        'late-first-subscription');
  });

  test('legacy notification cursors belong only to the old selected account',
      () async {
    const legacy = Server(url: 'https://legacy.example', authToken: 'legacy');
    final folder = Directory(p.join(documentsDirectory.path, 'fileDb'));
    await folder.create(recursive: true);
    await File(p.join(folder.path, 'generic_settings.json'))
        .writeAsString(jsonEncode({
      'server': {'url': legacy.url, 'authToken': legacy.authToken},
      'subscriptionNotifications': true,
      'locale': 'en'
    }));
    await File(p.join(folder.path, 'subscription_notifications.json'))
        .writeAsString(jsonEncode(
            SubscriptionNotification('legacy-subscription', 1).toJson()));
    await File(p.join(folder.path, 'channel_notifications.json'))
        .writeAsString(jsonEncode({
      'channel':
          ChannelNotification('channel', 'Legacy channel', 'legacy-video', 1)
              .toJson()
    }));
    await File(p.join(folder.path, 'playlist_notifications.json'))
        .writeAsString(jsonEncode({
      'playlist':
          PlaylistNotification('playlist', 5, 1, 'Legacy playlist').toJson()
    }));

    final storage = FileDB();
    expect((await storage.getLastSubscriptionNotification())!.lastSeenVideoId,
        'legacy-subscription');
    await storage.useServer(
        const Server(url: 'https://legacy.example', id: 'new-account'));
    expect(await FileDB().getLastSubscriptionNotification(), isNull);
    expect((await storage.getChannelNotification('channel'))!.lastSeenVideoId,
        isEmpty);
    expect(
        (await storage.getPlaylistNotification('playlist'))!.lastVideoCount, 0);
    // Editing the configuration for a new account must not replace the old
    // account's legacy cursor when its notification preference is retained.
    await storage.upsertChannelNotification(
        ChannelNotification('channel', 'Renamed channel', 'new-video', 2));
    await storage.useServer(legacy);
    expect((await FileDB().getLastSubscriptionNotification())!.lastSeenVideoId,
        'legacy-subscription');
    expect((await storage.getChannelNotification('channel'))!.lastSeenVideoId,
        'legacy-video');
    expect(
        (await storage.getPlaylistNotification('playlist'))!.lastVideoCount, 5);
  });

  test('clearing one profile leaves other notification files and accounts',
      () async {
    final storage = FileDB();
    const original = Server(url: 'https://original.example');
    await storage.useServer(original);
    await storage.upsertChannelNotification(
        ChannelNotification('channel', 'Original channel', 'first', 1));
    await storage.useProfile('second');
    await storage.useServer(const Server(
        url: 'https://second.example', profileId: 'second', id: 'second'));
    await storage.upsertChannelNotification(
        ChannelNotification('channel', 'Second channel', 'second', 2));
    await storage.clearDb();
    expect(await storage.getAllChannelNotifications(), isEmpty);
    expect(await storage.getServers(), isEmpty);
    await storage.useProfile('default');
    expect(await storage.getCurrentlySelectedServer(), original);
    expect((await storage.getChannelNotification('channel'))!.channelName,
        'Original channel');
  });

  test('concurrent channel notification edits preserve other entries',
      () async {
    final first = ChannelNotification('first', 'First', 'old', 1);
    final second = ChannelNotification('second', 'Second', 'old', 1);
    final third = ChannelNotification('third', 'Third', 'old', 1);
    await Future.wait([
      FileDB().upsertChannelNotification(first),
      FileDB().upsertChannelNotification(second),
    ]);
    expect(
        (await FileDB().getAllChannelNotifications()).map((n) => n.channelId),
        unorderedEquals(['first', 'second']));

    await Future.wait([
      FileDB().deleteChannelNotification(first),
      FileDB().setChannelNotificationLastViewedVideo('second', 'new'),
      FileDB().upsertChannelNotification(third),
    ]);
    final notifications = await FileDB().getAllChannelNotifications();
    expect(notifications.map((n) => n.channelId),
        unorderedEquals(['second', 'third']));
    expect(
        notifications
            .firstWhere((n) => n.channelId == 'second')
            .lastSeenVideoId,
        'new');

    await Future.wait([
      FileDB().deleteChannelNotification(second),
      FileDB().setChannelNotificationLastViewedVideo('second', 'late'),
    ]);
    expect(await FileDB().getChannelNotification('second'), isNull);
  });

  test('concurrent playlist notification edits preserve other entries',
      () async {
    final first = PlaylistNotification('first', 1, 1, 'First');
    final second = PlaylistNotification('second', 1, 1, 'Second');
    final third = PlaylistNotification('third', 1, 1, 'Third');
    await Future.wait([
      FileDB().upsertPlaylistNotification(first),
      FileDB().upsertPlaylistNotification(second),
    ]);
    expect(
        (await FileDB().getAllPlaylistNotifications()).map((n) => n.playlistId),
        unorderedEquals(['first', 'second']));

    await Future.wait([
      FileDB().deletePlaylistNotification(first),
      FileDB().setPlaylistNotificationLastViewedVideo('second', 2),
      FileDB().upsertPlaylistNotification(third),
    ]);
    final notifications = await FileDB().getAllPlaylistNotifications();
    expect(notifications.map((n) => n.playlistId),
        unorderedEquals(['second', 'third']));
    expect(
        notifications
            .firstWhere((n) => n.playlistId == 'second')
            .lastVideoCount,
        2);

    await Future.wait([
      FileDB().deletePlaylistNotification(second),
      FileDB().setPlaylistNotificationLastViewedVideo('second', 3),
    ]);
    expect(await FileDB().getPlaylistNotification('second'), isNull);
  });

  test('a failed file update does not prevent later updates', () async {
    var requests = 0;
    messenger.setMockMethodCallHandler(pathProvider, (_) async {
      if (requests++ == 0) throw PlatformException(code: 'unavailable');
      return documentsDirectory.path;
    });

    final failed = expectLater(
        FileDB().setLocale('fr'), throwsA(isA<PlatformException>()));
    final successful = FileDB().setSubscriptionNotifications(true);
    await Future.wait([failed, successful]);

    expect(await FileDB().getSubscriptionNotifications(), isTrue);
  });

  test('viewing items without notifications does not write notification files',
      () async {
    await FileDB().setChannelNotificationLastViewedVideo('unwatched', 'new');
    await FileDB().setPlaylistNotificationLastViewedVideo('unwatched', 2);

    final files = await Directory(p.join(documentsDirectory.path, 'fileDb'))
        .list()
        .toList();
    expect(files, isEmpty);
  });

  test('clearDb reports deletion failures', () async {
    final invalidFile = Directory(p.join(
      documentsDirectory.path,
      'fileDb',
      'channel_notifications.json',
    ));
    await invalidFile.create(recursive: true);

    await expectLater(FileDB().clearDb(), throwsA(isA<FileSystemException>()));
  });

  test('clearDb ignores missing files', () async {
    await FileDB().clearDb();
  });

  test('profile deletion refuses the active mirror and captured views',
      () async {
    final storage = FileDB();
    await storage.setLocale('fr');
    await expectLater(storage.deleteProfile('default'), throwsStateError);
    await expectLater(
        storage.forProfile('second').deleteProfile('second'), throwsStateError);
    expect(await storage.getLocale(), 'fr');
    expect(
        await File(p.join(
                documentsDirectory.path, 'fileDb', 'profile_deleted.marker'))
            .exists(),
        isFalse);
  });

  test('default deletion clears only owned files and preserves the survivor',
      () async {
    final storage = FileDB();
    const first =
        Server(url: 'https://inv.example', authToken: 'fixture-token');
    const survivor = Server(
        url: 'https://other.example', profileId: 'second', id: 'survivor');
    await storage.useServer(first);
    await storage.upsertChannelNotification(
        ChannelNotification('channel', 'Channel', 'old', 1));
    await storage.upsertPlaylistNotification(
        PlaylistNotification('playlist', 1, 1, 'Playlist'));
    await storage
        .setLastSubscriptionNotification(SubscriptionNotification('old', 1));
    final captured = storage.forAccount(first);
    final folder = Directory(p.join(documentsDirectory.path, 'fileDb'));
    await File(p.join(folder.path, 'subscription_notifications.json'))
        .writeAsString('{}');
    await File(p.join(folder.path, 'unrelated.json')).writeAsString('keep');
    final media = File(p.join(documentsDirectory.path, 'download.fixture'));
    await media.writeAsString('keep downloaded media');
    await storage.useProfile('second');
    await storage.useServer(survivor);
    await storage.setLocale('de');
    final generic = File(p.join(folder.path, 'generic_settings.json'));
    final before = await generic.readAsString();

    await storage.deleteProfile('default');

    for (final name in [
      'channel_notifications.json',
      'playlist_notifications.json',
      'subscription_notifications.json',
      'profile_settings.json',
      'notification_cursors.json',
    ]) {
      expect(await File(p.join(folder.path, name)).exists(), isFalse,
          reason: name);
    }
    expect(await generic.readAsString(), before);
    expect(await File(p.join(folder.path, 'unrelated.json')).readAsString(),
        'keep');
    expect(await media.readAsString(), 'keep downloaded media');
    expect(await storage.getCurrentlySelectedServer(), survivor);
    expect(await storage.getLocale(), 'de');
    expect(await File(p.join(folder.path, 'profile_deleted.marker')).exists(),
        isTrue);
    await expectLater(captured.getGenericSettings(), throwsStateError);
    await expectLater(captured.getCurrentlySelectedServer(), throwsStateError);
    await expectLater(
        captured.setLastSubscriptionNotification(
            SubscriptionNotification('late', 2)),
        throwsStateError);
    await expectLater(captured.useServer(first), throwsStateError);
    await expectLater(storage.useProfile('default'), throwsStateError);
    expect((await FileDB().getGenericSettings()).profileId, 'second');
  });

  test('scoped deletion is durable and cannot affect the default mirror',
      () async {
    final storage = FileDB();
    await storage.setLocale('en');
    await storage.useProfile('retired');
    await storage.setLocale('fr');
    final captured = storage.forProfile('retired');
    await storage.useProfile('default');

    await storage.deleteProfile('retired');
    await FileDB().deleteProfile('retired');

    expect(await storage.getLocale(), 'en');
    await expectLater(captured.setLocale('de'), throwsStateError);
    await expectLater(
        FileDB().forProfile('retired').getGenericSettings(), throwsStateError);
    await expectLater(FileDB().useProfile('retired'), throwsStateError);
    expect((await storage.getGenericSettings()).profileId, 'default');
  });

  test('partial deletion leaves revocation intact and cleanup can be retried',
      () async {
    final storage = FileDB();
    const account = Server(url: 'https://inv.example', authToken: 'fixture');
    await storage.useServer(account);
    final captured = storage.forAccount(account);
    await storage.useProfile('second');
    final invalid = Directory(p.join(
        documentsDirectory.path, 'fileDb', 'channel_notifications.json'));
    await invalid.create();

    await expectLater(
        storage.deleteProfile('default'), throwsA(isA<FileSystemException>()));
    await expectLater(captured.getCurrentlySelectedServer(), throwsStateError);
    await expectLater(captured.setLocale('fr'), throwsStateError);
    await invalid.delete();
    await storage.deleteProfile('default');
    await expectLater(storage.useProfile('default'), throwsStateError);
    expect((await storage.getGenericSettings()).profileId, 'second');
  });

  test('startup ignores a stale mirror left by a retired profile', () async {
    final storage = FileDB();
    await storage.setSubscriptionNotifications(true);
    final folder = p.join(documentsDirectory.path, 'fileDb');
    final mirror = File(p.join(folder, 'generic_settings.json'));
    final stale = await mirror.readAsBytes();
    final next = await database.createProfile('Survivor');
    await database.useProfile(next.id);
    await storage.useProfile(next.id);
    await storage.deleteProfile('default');
    await mirror.writeAsBytes(stale);

    await storage.syncOnStartup();
    final current = await storage.getGenericSettings();
    expect(current.profileId, next.id);
    expect(current.subscriptionNotifications, isFalse);
    expect(
        await File(p.join(folder, 'profile_settings.json')).exists(), isFalse);
    expect(
        await File(p.join(folder, 'profile_deleted.marker')).exists(), isTrue);
  });

  for (final lock in ['generic_settings.lock', 'profile.lock']) {
    test('startup abandons a busy $lock without a late write', () async {
      final storage = FileDB();
      await storage.setSubscriptionNotifications(true);
      final folder = p.join(documentsDirectory.path, 'fileDb');
      final mirror = File(p.join(folder, 'generic_settings.json'));
      final original = await mirror.readAsBytes();
      await withFileDbLock(File(p.join(folder, lock)), () async {
        await expectLater(
            storage.syncOnStartup().timeout(const Duration(seconds: 8),
                onTimeout: () =>
                    fail('Startup waited for the full worker lock')),
            throwsA(isA<TimeoutException>()));
        expect(await mirror.readAsBytes(), original);
      });
      await storage.syncOnStartup();
      expect((await storage.getGenericSettings()).subscriptionNotifications,
          isTrue);
    });
  }

  test('FileDB OS lock releases after an action throws', () async {
    final lock = File(p.join(documentsDirectory.path, 'fixture.lock'));
    await expectLater(
        withFileDbLock<void>(lock, () async => throw StateError('fixture')),
        throwsStateError);
    var entered = false;
    await withFileDbLock(lock, () async => entered = true);
    expect(entered, isTrue);
  });

  test('FileDB OS lock serializes another isolate before retirement commit',
      () async {
    final folder =
        await Directory(p.join(documentsDirectory.path, 'locking')).create();
    final port = ReceivePort();
    final started = Completer<void>();
    final finished = Completer<void>();
    final messages = <String>[];
    final subscription = port.listen((message) {
      messages.add(message as String);
      if (message == 'started') started.complete();
      if (message == 'finished' || message.startsWith('failed:')) {
        finished.complete();
      }
    });
    Isolate? worker;
    try {
      await withFileDbLock(File(p.join(folder.path, 'profile.lock')), () async {
        worker = await Isolate.spawn(
            _contendForRetiredFile, <Object>[port.sendPort, folder.path]);
        await started.future.timeout(const Duration(seconds: 5));
        await Future<void>.delayed(const Duration(milliseconds: 100));
        expect(messages, ['started']);
        await File(p.join(folder.path, 'profile_deleted.marker'))
            .writeAsString('', flush: true);
      });
      await finished.future.timeout(const Duration(seconds: 5));
      expect(messages, ['started', 'entered', 'retired', 'finished']);
      expect(
          await File(p.join(folder.path, 'notification_cursors.json')).exists(),
          isFalse);
    } finally {
      worker?.kill(priority: Isolate.immediate);
      await subscription.cancel();
      port.close();
    }
  });

  test('storage clients report unavailable app storage', () async {
    messenger.setMockMethodCallHandler(
      pathProvider,
      (_) async => throw PlatformException(code: 'unavailable'),
    );
    final unavailable = throwsA(isA<PlatformException>()
        .having((error) => error.code, 'code', 'unavailable'));

    await expectLater(FileDB().getGenericSettings(), unavailable);
    await expectLater(SembastSqfDb.create(), unavailable);
  });
}
