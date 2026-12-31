import 'dart:async';
import 'dart:convert';

import 'package:clipious/l10n/generated/app_localizations_en.dart';
import 'package:clipious/playback_sync/checkpoint.dart';
import 'package:clipious/playback_sync/playback_sync.dart';
import 'package:clipious/playback_sync/webdav.dart';
import 'package:clipious/podcasts/models/podcast.dart';
import 'package:clipious/podcasts/services/podcast_progress_store.dart';
import 'package:clipious/settings/models/db/server.dart';
import 'package:clipious/settings/models/general_settings_search_entries.dart';
import 'package:clipious/settings/models/settings_search_entry.dart';
import 'package:clipious/utils/sembast_sqflite_database.dart';
import 'package:clipious/videos/models/db/progress.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:sembast/sembast.dart';

import '../support/media_companion_transport.dart';

class _WebDavStore {
  List<int>? encrypted;
  int revision = 0;
  bool online = true;
  bool rejectNextWrite = false;
  int preconditionFailures = 0;

  String? get etag => encrypted == null ? null : '"$revision"';

  PlaybackWebDav connect(WebDavPlaybackConfig config) =>
      _Connection(config, this);
}

class _Connection extends PlaybackWebDav {
  final _WebDavStore server;
  _Connection(super.config, this.server);

  @override
  Future<void> test() async {
    if (!server.online) throw PlaybackSyncProblem.connection;
  }

  @override
  Future<WebDavFile?> read() async {
    if (!server.online) throw PlaybackSyncProblem.connection;
    final bytes = server.encrypted;
    return bytes == null ? null : (etag: server.etag!, bytes: [...bytes]);
  }

  @override
  Future<bool> put(List<int> bytes, {String? etag}) async {
    if (!server.online) throw PlaybackSyncProblem.connection;
    if (server.etag != etag || server.rejectNextWrite) {
      server.rejectNextWrite = false;
      server.preconditionFailures++;
      return false;
    }
    server.encrypted = [...bytes];
    server.revision++;
    return true;
  }
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  late SembastSqfDb first;
  late SembastSqfDb second;
  late PlaybackSync deviceA;
  late PlaybackSync deviceB;
  late _WebDavStore server;
  late WebDavPlaybackConfig config;
  final secure = <String, String>{};
  Future<String?>? Function(String profile)? readOverride;
  const channel = MethodChannel('videre/playback_sync');
  final messenger =
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;

  Future<PlaybackSync> connectDevice(SembastSqfDb db, String name) async {
    final profile = await db.createProfile(name);
    await db.useProfile(profile.id);
    final sync = PlaybackSync.forDatabase(db, transport: server.connect)!;
    await sync.enable(config);
    await sync.syncNow();
    return sync;
  }

  setUp(() async {
    secure.clear();
    readOverride = null;
    messenger.setMockMethodCallHandler(channel, (call) async {
      final arguments = call.arguments as Map;
      final id = arguments['profileId'] as String;
      switch (call.method) {
        case 'read':
          return readOverride?.call(id) ?? secure[id];
        case 'write':
          secure[id] = arguments['value'] as String;
        case 'remove':
          secure.remove(id);
      }
      return null;
    });
    first = await SembastSqfDb.createInMemory(path: 'first');
    second = await SembastSqfDb.createInMemory(path: 'second');
    server = _WebDavStore();
    config = WebDavPlaybackConfig('https://example.invalid/dav', 'sync-user',
        'private-pass', PlaybackPairing.create());
    deviceA = await connectDevice(first, 'Device A');
    deviceB = await connectDevice(second, 'Device B');
  });

  tearDown(() async {
    await first.close();
    await second.close();
    messenger.setMockMethodCallHandler(channel, null);
  });

  const id = 'watch:known-video';
  const mediaLength = 900000;

  Future<void> save(PlaybackSync sync, int milliseconds,
          {String mediaId = id,
          PlaybackIntent intent = PlaybackIntent.position}) =>
      sync.owner.db.transaction((txn) async {
        expect(
            await sync.recordInTransaction(txn, mediaId,
                positionMs: milliseconds,
                durationMs: mediaLength,
                intent: intent),
            isTrue);
      });

  test(
      'paired devices resume videos and podcasts from encrypted server checkpoints',
      () async {
    await save(deviceA, 754000);
    await save(deviceA, 754400, mediaId: 'podcast:known-episode');
    await deviceA.syncNow();
    expect(server.encrypted, isNotNull);
    expect(String.fromCharCodes(server.encrypted!),
        isNot(contains('known-video')));
    expect((await deviceB.open(id, mediaLength))?.positionMs, 754000);
    expect(
        (await deviceB.open('podcast:known-episode', mediaLength))?.positionMs,
        754400);
    expect(await deviceB.open(id, mediaLength + 11000), isNull);
    final changed = await deviceB.open(id, mediaLength);
    expect(changed?.positionMs, 754000);
    await save(deviceB, 125000);
    server.rejectNextWrite = true;
    await deviceB.syncNow();
    expect(server.preconditionFailures, 1);
    expect((await deviceA.open(id, mediaLength))?.positionMs, 125000);
  });

  test(
      'offline rewind and concurrent completion remain selectable after reconnect',
      () async {
    await save(deviceA, 754000);
    await deviceA.syncNow();
    await deviceB.open(id, mediaLength);
    await deviceA.open(id, mediaLength);

    server.online = false;
    await save(deviceA, 21000);
    await save(deviceB, mediaLength, intent: PlaybackIntent.completed);
    await expectLater(
        deviceA.syncNow(), throwsA(PlaybackSyncProblem.connection));
    server.online = true;
    await Future.wait([deviceA.syncNow(), deviceB.syncNow()]);
    await deviceA.syncNow();
    final points = deviceA.conflicts()[id]!;
    expect(points.map((point) => point.intent),
        unorderedEquals([PlaybackIntent.position, PlaybackIntent.completed]));
    expect((await deviceA.open(id, mediaLength))?.positionMs, 21000);
    expect((await deviceB.open(id, mediaLength))?.intent,
        PlaybackIntent.completed);
    await deviceA.resolve(
        id, points.singleWhere((point) => point.positionMs == 21000), points);
    expect((await deviceB.open(id, mediaLength))?.positionMs, 21000);
    expect(deviceB.conflicts(), isEmpty);
  });

  test('a pull during playback leaves a later local checkpoint independent',
      () async {
    await save(deviceA, 754000);
    await deviceA.syncNow();
    await deviceA.open(id, mediaLength);
    await deviceB.open(id, mediaLength);
    await save(deviceB, 205000);
    await deviceB.syncNow();
    await deviceA.syncNow();
    await save(deviceA, 755000);
    await deviceA.syncNow();
    expect(deviceA.conflicts()[id]!.map((point) => point.positionMs),
        unorderedEquals([205000, 755000]));
  });

  test('offline history clear resets known and remote-only Watch positions',
      () async {
    await save(deviceA, 895000);
    await save(deviceA, 19000, mediaId: 'podcast:known-episode');
    await deviceA.syncNow();
    await deviceB.open(id, mediaLength);
    await save(deviceA, 84000, mediaId: 'watch:remote-only');
    await deviceA.syncNow();
    server.online = false;
    await second.clearLocalHistory();
    server.online = true;
    await deviceB.syncNow();
    expect((await deviceA.open(id, mediaLength))?.intent, PlaybackIntent.reset);
    expect((await deviceA.open('watch:remote-only', mediaLength))?.intent,
        PlaybackIntent.reset);
    expect(
        (await deviceA.open('podcast:known-episode', mediaLength))?.positionMs,
        19000);
  });

  test('history and credentials stay tied to the selected local profile',
      () async {
    await save(deviceA, 754000);
    await deviceA.syncNow();
    final other = await first.createProfile('Unsynced');
    await first.useProfile(other.id);
    final unsynced =
        PlaybackSync.forDatabase(first, transport: server.connect)!;
    expect(unsynced.enabled, isFalse);
    expect(await unsynced.open(id, mediaLength), isNull);
    await first.deleteProfile(deviceA.profileId);
    expect(secure, isNot(contains(deviceA.profileId)));
    expect(deviceA.enabled, isFalse);
    expect(await deviceA.open(id, mediaLength), isNull);
    expect((await deviceB.open(id, mediaLength))?.positionMs, 754000);
  });

  test('pairing data cannot be read with a different authenticated key',
      () async {
    await save(deviceA, 754000);
    await deviceA.syncNow();
    final otherKey = PlaybackPairing.create().encode().split('.').last;
    final pairing =
        PlaybackPairing.parse('v1.${config.pairing.collectionId}.$otherKey');
    final wrong =
        WebDavPlaybackConfig(config.directory.toString(), '', '', pairing);
    await expectLater(
        deviceB.test(wrong), throwsA(PlaybackSyncProblem.unreadable));
  });
  test('backups exclude playback sync state, key, and connection credentials',
      () async {
    await save(deviceA, 754123, mediaId: 'watch:sync-only-id');
    await deviceA.syncNow();
    final full = jsonEncode((await first.exportFullBackup()).payload);
    final portable = (await first.exportBackup()).encode();
    for (final backup in [full, portable]) {
      expect(backup, isNot(contains('playbackSync')));
      expect(backup, isNot(contains('sync-only-id')));
      expect(backup, isNot(contains(config.username)));
      expect(backup, isNot(contains(config.password)));
      expect(backup, isNot(contains(config.pairing.encode())));
    }
  });

  test('an RSS enclosure change creates a separate synchronized timeline', () {
    const original = PodcastEpisode(
        id: 'known-episode',
        title: 'Original title',
        mediaUrl: 'https://publisher.example/original.mp3',
        mimeType: 'audio/mpeg');
    const renamed = PodcastEpisode(
        id: 'known-episode',
        title: 'Updated title',
        mediaUrl: 'https://publisher.example/original.mp3',
        mimeType: 'audio/mpeg');
    const edited = PodcastEpisode(
        id: 'known-episode',
        title: 'Updated title',
        mediaUrl: 'https://publisher.example/edited.mp3',
        mimeType: 'audio/mpeg');
    final identity = PodcastProgressStore.syncTimelineId(original);
    expect(PodcastProgressStore.syncTimelineId(renamed), identity);
    expect(PodcastProgressStore.syncTimelineId(edited), isNot(identity));
  });
  test('refused native profile revocation preserves pairing credentials',
      () async {
    debugDefaultTargetPlatformOverride = TargetPlatform.android;
    addTearDown(() => debugDefaultTargetPlatformOverride = null);
    var refuse = false;
    mockMediaCompanionTransport(onSetOrigins: (_) async {
      if (refuse) throw PlatformException(code: 'fixture-denied');
    });
    final account = Server(
        id: 'fixture-account',
        url: 'https://watch.example',
        profileId: deviceA.profileId);
    await deviceA.owner.upsertServer(account);
    await deviceA.owner.setMediaCompanionOrigins(
        account, {'https://media.example'},
        enabled: true);
    final other = await first.createProfile('Other');
    await first.useProfile(other.id);
    refuse = true;
    await expectLater(first.deleteProfile(deviceA.profileId),
        throwsA(isA<PlatformException>()));
    expect(deviceA.enabled, isTrue);
    expect(
        (await deviceA.configuration())?.pairing.encode() ==
            config.pairing.encode(),
        isTrue);
    refuse = false;
    await first.deleteProfile(deviceA.profileId);
    expect(secure.containsKey(deviceA.profileId), isFalse);
  });

  test('phone and TV settings search find WebDAV playback sync', () {
    for (final television in [false, true]) {
      final entries = generalSettingsSearchEntries(AppLocalizationsEn(),
          television: television);
      expect(
          searchSettings('webdav', entries).first.id, 'sync-playback-position');
    }
  });
  test('restored backup marker without secure pairing offers a fresh pairing',
      () async {
    await save(deviceA, 754000);
    await deviceA.syncNow();
    await deviceA.owner.saveProgress(Progress(0.4, 'local-history'));
    final store = PlaybackSync.storeFor(deviceA.profileId);
    final previousWriter =
        store.record('identity').getSync(deviceA.owner.db)?['device'];
    secure.remove(deviceA.profileId);
    expect(deviceA.enabled, isTrue);
    final disabled = deviceA.enabledChanges.firstWhere((enabled) => !enabled);
    expect(await deviceA.configuration(), isNull);
    await disabled;
    expect(deviceA.enabled, isFalse);
    expect(await deviceA.open(id, mediaLength), isNull);
    expect(deviceA.owner.getVideoProgress('local-history'), 0.4);
    expect(store.record('identity').getSync(deviceA.owner.db), isNull);
    await deviceA.enable(config);
    await deviceA.syncNow();
    expect(store.record('identity').getSync(deviceA.owner.db)?['device'],
        isNot(previousWriter));
    expect((await deviceA.open(id, mediaLength))?.positionMs, 754000);
  });

  test('an unavailable Keystore leaves the existing pairing intact', () async {
    readOverride = (_) async => throw PlatformException(code: 'fixture-locked');
    await expectLater(
        deviceA.configuration(), throwsA(isA<PlatformException>()));
    expect(deviceA.enabled, isTrue);
    readOverride = null;
    expect(await deviceA.configuration(), isNotNull);
  });

  test('Linux keyring isolates pairings and preserves a locked profile',
      () async {
    debugDefaultTargetPlatformOverride = TargetPlatform.linux;
    const keyring =
        MethodChannel('plugins.it_nomads.com/flutter_secure_storage');
    final values = <String, String>{};
    var locked = false;
    addTearDown(() {
      debugDefaultTargetPlatformOverride = null;
      messenger.setMockMethodCallHandler(keyring, null);
    });
    messenger.setMockMethodCallHandler(keyring, (call) async {
      if (locked) throw PlatformException(code: 'KeyringLocked');
      final args = call.arguments as Map;
      final key = args['key'] as String;
      switch (call.method) {
        case 'write':
          values[key] = args['value'] as String;
        case 'read':
          return values[key];
        case 'delete':
          values.remove(key);
        default:
          throw MissingPluginException();
      }
      return null;
    });
    final one = await connectDevice(first, 'Linux A');
    final two = await connectDevice(first, 'Linux B');
    expect(values.length, 2);
    expect(secure.containsKey(one.profileId), isFalse);
    expect(await one.configuration(), isNotNull);
    locked = true;
    await expectLater(one.configuration(), throwsA(isA<PlatformException>()));
    await expectLater(one.disable(), throwsA(isA<PlatformException>()));
    expect(one.enabled, isTrue);
    locked = false;
    await first.deleteProfile(one.profileId);
    expect(values.length, 1);
    expect(await two.configuration(), isNotNull);
    await two.disable();
    expect(values.isEmpty, isTrue);
  });

  test('a stale missing result cannot retire a matching newly enabled pairing',
      () async {
    final started = Completer<void>();
    final release = Completer<String?>();
    readOverride = (_) {
      readOverride = null;
      started.complete();
      return release.future;
    };
    final stale = deviceA.configuration();
    await started.future;
    await deviceA.disable();
    await deviceA.enable(config);
    await deviceA.syncNow();
    release.complete();
    expect(await stale, isNull);
    expect(deviceA.enabled, isTrue);
    expect(await deviceA.configuration(), isNotNull);
  });
}
