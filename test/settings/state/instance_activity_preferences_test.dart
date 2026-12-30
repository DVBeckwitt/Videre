import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:clipious/downloads/models/downloaded_video.dart';
import 'package:clipious/network/activity_instance_route.dart';
import 'package:clipious/player/models/playback_instance_fallback.dart';
import 'package:clipious/player/models/playback_reliability.dart';
import 'package:clipious/settings/models/db/server.dart';
import 'package:clipious/settings/models/db/settings.dart';
import 'package:clipious/settings/models/instance_activity_preferences.dart';
import 'package:clipious/utils/interfaces/db.dart';
import 'package:clipious/utils/sembast_sqflite_database.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:sembast/sembast_io.dart';

typedef _Preferences = InstanceActivityPreferences;

const _legacyKey = 'playbackInstanceFallbackAccount';
const _video = InstanceActivity.video;
const _music = InstanceActivity.music;
const _downloads = InstanceActivity.downloads;
const _a = Server(id: 'a', url: 'https://a.example', inUse: true);
const _b = Server(url: 'https://b.example');
const _c = Server(id: 'c', url: 'https://c.example');
const _d = Server(id: 'd', url: 'https://d.example');

class _RouteReads extends Fake implements IDbClient {
  final IDbClient owner;
  int scans = 0;

  _RouteReads(this.owner);

  @override
  String get profileId => owner.profileId;

  @override
  IDbClient forProfile(String id) =>
      id == profileId ? this : owner.forProfile(id);

  @override
  SettingsValue? getSettings(String name) => owner.getSettings(name);

  @override
  Server? getAccount(String accountId) => owner.getAccount(accountId);

  @override
  Future<Never> upsertServer(Server server) async =>
      throw StateError('Route resolution must leave saved accounts unchanged.');

  @override
  Future<List<Server>> getServers() {
    scans++;
    return owner.getServers();
  }
}

Future<void> _saveAccounts(IDbClient owner, List<Server> accounts) async {
  for (final account in accounts) {
    await owner.upsertServer(account.copyWith(profileId: owner.profileId));
  }
}

void main() {
  late SembastSqfDb database;

  setUp(() async {
    database = await SembastSqfDb.createInMemory();
    await _saveAccounts(database, [_a, _b, _c, _d]);
  });

  tearDown(() => database.close());

  test('Watch scans saved accounts only for ranked backups', () async {
    final reads = _RouteReads(database.forProfile(database.profileId));
    Future<ActivityInstanceRoute> route(List<String> backups) async {
      await _Preferences.save(
          database,
          _video,
          InstanceActivityPreference(
              primaryChoice: _Preferences.choiceId(_a), backups: backups));
      return ActivityInstanceRoute.resolve(reads, _video, publicContent: true);
    }

    final named =
        await route([_Preferences.choiceId(_d), _Preferences.choiceId(_b)]);
    expect(named.backups, [_d, _b]);
    expect(reads.scans, 0);
    final ranked = await route([_Preferences.rankedSaved]);
    expect(ranked.backups, unorderedEquals([_b, _c, _d]));
    expect(reads.scans, 1);
  });

  test('explicit Music Off cannot fall back to an older playback choice',
      () async {
    await database.saveSetting(SettingsValue(_legacyKey, _b.accountId));
    await _Preferences.save(database, _music, InstanceActivityPreference());
    final music = await ActivityInstanceRoute.resolve(database, _music,
        publicContent: true);
    final watch = await ActivityInstanceRoute.resolve(database, _video,
        publicContent: true);
    expect(music.requiresScopedPlayback, isTrue);
    expect(music.peekNextBackup(), isNull);
    expect(watch.peekNextBackup()?.accountId, _b.accountId);
  });

  test('a named retry uses exactly the offered account and one attempt',
      () async {
    await _Preferences.save(
        database,
        _music,
        InstanceActivityPreference(
            backups: [_Preferences.choiceId(_b), _Preferences.choiceId(_c)]));
    final route = await ActivityInstanceRoute.resolve(database, _music,
        publicContent: true);
    final offered = route.peekNextBackup()!;
    expect(offered.accountId, _b.accountId);
    expect(route.peekNextBackup(), offered);
    expect(route.takeNamedBackup(_c), isNull);

    bool skipB(Server account) => account.accountId != _b.accountId;
    expect(route.takeNamedBackup(offered, eligible: skipB), isNull);
    expect(route.peekNextBackup(eligible: skipB)?.accountId, _c.accountId);

    await _Preferences.save(database, _music,
        InstanceActivityPreference(backups: [_Preferences.choiceId(_c)]));
    expect(route.peekNextBackup(), isNull);
    expect(route.takeNamedBackup(offered), isNull);
    await _Preferences.save(
        database,
        _music,
        InstanceActivityPreference(
            backups: [_Preferences.choiceId(_b), _Preferences.choiceId(_c)]));

    await database.upsertServer(_b.copyWith(gatewayEnabled: true));
    expect(route.takeNamedBackup(offered), isNull);
    expect(route.takeNamedBackup(route.peekNextBackup()!)?.accountId,
        _b.accountId);
    expect(route.takeNamedBackup(offered), isNull);
    expect(route.peekNextBackup()?.accountId, _c.accountId);
    var remainingAttempts = 0;
    while (route.reserveAttempt()) {
      remainingAttempts++;
    }
    expect(remainingAttempts, 5);
    expect(route.peekNextBackup(), isNull);
    expect(route.takeNamedBackup(_c), isNull);
  });

  test(
      'revoking a named backup during handoff preserves ordinary route snapshots',
      () async {
    final order = [_Preferences.choiceId(_b), _Preferences.choiceId(_c)];
    await _Preferences.save(
        database, _video, InstanceActivityPreference(backups: order));
    final named = await ActivityInstanceRoute.resolve(database, _video,
        publicContent: true);
    final automatic = await ActivityInstanceRoute.resolve(database, _video,
        publicContent: true);
    final chosen = named.takeNamedBackup(named.peekNextBackup()!)!;
    final ordinary = automatic.takeNextBackup()!;
    expect(chosen.accountId, _b.accountId);
    expect(ordinary.accountId, _b.accountId);
    expect(named.accountIsCurrent(chosen), isTrue);
    await _Preferences.save(database, _video,
        InstanceActivityPreference(backups: [_Preferences.choiceId(_c)]));
    expect(named.accountIsCurrent(chosen), isFalse);
    expect(automatic.accountIsCurrent(ordinary), isTrue);
    expect(automatic.takeNextBackup()?.accountId, _c.accountId);
  });

  test(
      'missing and explicit Off legacy preferences follow the current instance',
      () async {
    for (final off in [null, '']) {
      if (off != null) {
        await database.saveSetting(SettingsValue(_legacyKey, off));
      }
      for (final activity in InstanceActivity.values) {
        final preference = _Preferences.preference(database, activity);
        expect(preference.primaryChoice, isNull);
        expect(preference.backups, isEmpty);
        expect(_Preferences.resolvePrimary(database, activity, _a), _a);
        expect(_Preferences.resolveBackups(database, activity, _a, [_a, _b]),
            isEmpty);
      }
    }
    expect(
        database.getAllSettings().where((setting) =>
            setting.name.startsWith('instanceActivityPreference.')),
        isEmpty);
  });

  test('legacy named backup is read through per activity and profile',
      () async {
    await database.saveSetting(SettingsValue(_legacyKey, _b.accountId));
    final other = await database.createProfile('Other');
    final otherOwner = database.forProfile(other.id);
    await _saveAccounts(otherOwner, [_a, _c]);
    await otherOwner.saveSetting(SettingsValue(_legacyKey, _c.accountId));

    for (var read = 0; read < 2; read++) {
      expect(_Preferences.preference(database, _video).backups, [_b.accountId]);
      expect(_Preferences.preference(database, _music).backups, [_b.accountId]);
      expect(_Preferences.preference(database, _downloads).backups, isEmpty);
    }
    await _Preferences.save(database, _downloads,
        InstanceActivityPreference(primaryChoice: _Preferences.choiceId(_c)));
    expect(_Preferences.preference(database, _video).backups, [_b.accountId]);
    expect(_Preferences.preference(database, _music).backups, [_b.accountId]);
    expect(_Preferences.preference(otherOwner, _video).backups, [_c.accountId]);
    expect(
        _Preferences.preference(otherOwner, _downloads).primaryChoice, isNull);

    await _Preferences.save(database, _music, InstanceActivityPreference());
    expect(_Preferences.preference(database, _music).backups, isEmpty);
    expect(_Preferences.preference(database, _video).backups, [_b.accountId]);
    expect(database.getSettings(_legacyKey)?.value, _b.accountId);
    expect(_Preferences.resolvePrimary(database, _downloads, _d), _c);
    expect(_Preferences.resolvePrimary(database, _video, _d), _d);
  });

  test(
      'dynamic current instance refreshes credentials and requires an exact account',
      () async {
    final updated = _a.copyWith(authToken: 'updated-token');
    await database.upsertServer(updated);
    expect(_Preferences.resolvePrimary(database, _video, _a), updated);

    await database.deleteServerById(_a);
    await database.upsertServer(_a.copyWith(id: 'replacement'));
    expect(_Preferences.resolvePrimary(database, _video, _a), isNull);
  });

  test(
      'Best saved ranks one live local account and manual order takes priority',
      () async {
    await database
        .saveSetting(SettingsValue(_legacyKey, _Preferences.bestSaved));
    final other = await database.createProfile('Other');
    final owner = database.forProfile(other.id);
    await _saveAccounts(owner, [_d]);
    final shared = _d.copyWith(profileId: other.id);
    await PlaybackInstanceFallback.saveSharing(owner, true);

    // An observed success beats an otherwise equally eligible local route.
    final revision = PlaybackReliability.revision;
    final changed = Completer<void>();
    void observe() => changed.complete();
    revision.addListener(observe);
    try {
      PlaybackReliability.record(database, _c, success: true);
      await changed.future.timeout(const Duration(seconds: 3));
    } finally {
      revision.removeListener(observe);
    }

    final accounts = [_a, _b, _c, shared];
    expect(_Preferences.preference(database, _video).backups,
        [_Preferences.bestSaved]);
    expect(
        _Preferences.resolveBackups(database, _video, _a, accounts,
            allowSharedPlayback: true),
        [_c]);
    expect(
        _Preferences.resolveBackups(database, _music, _a, accounts,
            recentlyFailed: (account) => account.accountId == _c.accountId),
        [_b]);
    expect(_Preferences.resolveBackups(database, _downloads, _a, accounts),
        isEmpty);
    final mixed = InstanceActivityPreference(
        backups: [_Preferences.bestSaved, _Preferences.choiceId(_b)]);
    expect(
        _Preferences.resolveBackups(database, _video, _a, accounts,
            preference: mixed),
        [_b]);
  });

  test('multiple automatic backups rank eligible local origins only', () async {
    final other = await database.createProfile('Other');
    final owner = database.forProfile(other.id);
    final shared = Server(
        id: 'also-shared', profileId: other.id, url: 'https://shared.example');
    await owner.upsertServer(shared);
    await PlaybackInstanceFallback.saveSharing(owner, true);
    final duplicate = _b.copyWith(id: 'alias', url: '${_b.url}/alias');
    await _saveAccounts(database, [
      duplicate,
      _a.copyWith(id: 'duplicate-a', url: '${_a.url}:443/', inUse: false),
    ]);
    final changed = Completer<void>();
    void observe() => changed.complete();
    PlaybackReliability.revision.addListener(observe);
    try {
      PlaybackReliability.record(database, _b, success: true);
      await changed.future.timeout(const Duration(seconds: 3));
    } finally {
      PlaybackReliability.revision.removeListener(observe);
    }

    final ranked =
        InstanceActivityPreference(backups: [_Preferences.rankedSaved]);
    final accounts = [...await database.getServers(), shared];
    for (final activity in [_video, _music]) {
      await _Preferences.save(database, activity, ranked);
      expect(
          _Preferences.preference(database, activity).backups, ranked.backups);
      expect(
          _Preferences.resolveBackups(database, activity, _a, accounts,
              allowSharedPlayback: true),
          [_b, _c, _d]);
      expect(
          _Preferences.resolveBackups(database, activity, _a, accounts,
              recentlyFailed: (server) => server == _c),
          [_b, _d]);
      expect(
          _Preferences.revalidateBackup(database, activity, _a, shared,
              allowSharedPlayback: true),
          isNull);
      final private = await ActivityInstanceRoute.resolve(database, activity,
          publicContent: false, originatingAccount: _a);
      expect(private.hasBackups, isFalse);
    }
    expect(_Preferences.preference(owner, _music).backups, isEmpty);
    await expectLater(
        _Preferences.save(database, _downloads, ranked), throwsStateError);
    expect(
        _Preferences.resolveBackups(database, _downloads, _a, accounts,
            preference: ranked),
        isEmpty);
    await expectLater(
        _Preferences.save(
            database,
            _music,
            InstanceActivityPreference(backups: [
              _Preferences.rankedSaved,
              _Preferences.choiceId(_b),
            ])),
        throwsStateError);
  });

  test('ranked routes skip late holds, retain the budget and respect opt-out',
      () async {
    await _Preferences.save(database, _music,
        InstanceActivityPreference(backups: [_Preferences.rankedSaved]));
    final route = await ActivityInstanceRoute.resolve(database, _music,
        publicContent: true);
    expect(route.usesRankedBackup, isTrue);
    expect(route.backups, [_c, _d, _b]);
    for (var i = 0; i < 4; i++) {
      expect(route.reserveSameInstanceRetry(), isTrue);
    }
    expect(route.reserveSameInstanceRetry(), isFalse);
    expect(route.acquireInstanceRecovery(), isTrue);
    expect(route.takeNextBackup(), _c);
    route.releaseUndispatchedBackup();
    expect(route.takeNextBackup(), _d);
    expect(route.accountIsCurrent(_d), isTrue);
    expect(route.takeNextBackup(), _b);
    expect(route.hasAttempt, isFalse);
    route.releaseInstanceRecovery();
    final restarted = route.restart();
    expect(restarted.takeNextBackup(), _c);
    await restarted.refreshUnavailableRankedBackup((server) => server != _d);
    expect(restarted.peekNextBackup(), _b);
    await _Preferences.save(database, _music, InstanceActivityPreference());
    expect(restarted.takeNextBackup(), isNull);
    expect(restarted.accountIsCurrent(_c), isFalse);
  });

  test('shared legacy backup stops immediately after grant revocation',
      () async {
    final other = await database.createProfile('Other');
    final owner = database.forProfile(other.id);
    final shared = _b.copyWith(
        profileId: other.id, id: 'shared', url: 'https://other.example');
    await _saveAccounts(owner, [shared]);
    await PlaybackInstanceFallback.saveSharing(owner, true);
    final id = PlaybackInstanceFallback.choiceId(database, shared);
    await database.saveSetting(SettingsValue(_legacyKey, id));
    final preference = _Preferences.preference(database, _music);
    final admitted = _Preferences.resolveBackups(
      database,
      _music,
      _a,
      await database.getServers(),
      preference: preference,
      allowSharedPlayback: true,
    ).single;

    expect(admitted.accountId, shared.accountId);
    expect(admitted.profileId, other.id);
    expect(
        _Preferences.resolveBackups(database, _music, _a, [_a, _b]), isEmpty);
    expect(
        _Preferences.resolvePrimary(database, _music, _a,
            preference: InstanceActivityPreference(primaryChoice: id)),
        isNull);
    await expectLater(
        _Preferences.save(
            database, _downloads, InstanceActivityPreference(backups: [id])),
        throwsStateError);
    expect(
        _Preferences.revalidateBackup(database, _music, _a, admitted,
            preference: preference, allowSharedPlayback: true),
        admitted);

    await PlaybackInstanceFallback.saveSharing(owner, false);
    expect(_Preferences.preference(database, _music).backups, [id]);
    expect(_Preferences.resolveChoice(database, id, allowSharedPlayback: true),
        isNull);
    expect(
        _Preferences.revalidateBackup(database, _music, _a, admitted,
            preference: preference, allowSharedPlayback: true),
        isNull);
    expect(
        await _Preferences.backupChoices(database, _music, _a),
        isNot(contains(
            isA<Server>().having((s) => s.profileId, 'profile', other.id))));
  });

  test('saved choices distinguish exact accounts and reject duplicate origins',
      () async {
    final duplicateA =
        _a.copyWith(id: 'alt-a', url: '${_a.url}:443/legacy', inUse: false);
    final duplicateB = _b.copyWith(id: 'alt-b', url: '${_b.url}/legacy');
    await _saveAccounts(database, [duplicateA, duplicateB]);
    final duplicate = InstanceActivityPreference(backups: [
      _Preferences.choiceId(_b),
      _Preferences.choiceId(duplicateB),
    ]);
    await expectLater(
        _Preferences.save(database, _video, duplicate), throwsStateError);
    await expectLater(
        _Preferences.save(
            database,
            _video,
            InstanceActivityPreference(
                backups: [_Preferences.choiceId(duplicateA)])),
        throwsStateError);
    expect(
        _Preferences.resolveBackups(database, _video, _a, [],
            preference: duplicate),
        [_b]);

    final pinned = InstanceActivityPreference(
        primaryChoice: _Preferences.choiceId(duplicateA),
        backups: [_Preferences.choiceId(_d), _Preferences.choiceId(_b)]);
    await _Preferences.save(database, _video, pinned);
    expect(_Preferences.resolvePrimary(database, _video, _c), duplicateA);
    expect(_Preferences.resolveBackups(database, _video, duplicateA, []),
        [_d, _b]);

    await database.deleteServerById(_b);
    expect(_Preferences.resolveBackups(database, _video, duplicateA, []), [_d]);
    expect(_Preferences.resolveChoice(database, _b.accountId), isNull);
    expect(_Preferences.resolveChoice(database, _Preferences.choiceId(_b)),
        isNull);
    expect(_Preferences.preference(database, _video).backups, pinned.backups);
  });

  test('an unavailable preference is repairable without widening access',
      () async {
    await database
        .saveSetting(SettingsValue(_legacyKey, _Preferences.rankedSaved));
    expect(
        _Preferences.resolveBackups(database, _music, _a, [_b, _c]), isEmpty);
    await database.saveSetting(SettingsValue(_legacyKey, '@profile:invalid'));
    expect(_Preferences.preference(database, _video).backups,
        ['@profile:invalid']);
    expect(_Preferences.resolveBackups(database, _video, _a, [_b]), isEmpty);
    const key = 'instanceActivityPreference.video';
    await database.saveSetting(SettingsValue(
        key,
        jsonEncode({
          'version': 1,
          'primary': false,
          'backups': [12, _Preferences.choiceId(_c)],
        })));
    expect(_Preferences.preference(database, _video).backups,
        ['', _Preferences.choiceId(_c)]);
    expect(_Preferences.resolvePrimary(database, _video, _a), isNull);
    await database.saveSetting(SettingsValue(key, '{"version":2}'));
    expect(_Preferences.preference(database, _video).primaryChoice, '');
    expect(_Preferences.preference(database, _video).backups, isEmpty);
    await _Preferences.save(database, _video, InstanceActivityPreference());
    expect(_Preferences.resolvePrimary(database, _video, _a), _a);
    expect(_Preferences.preference(database, _video).backups, isEmpty);
    expect(_Preferences.preference(database, _music).backups,
        ['@profile:invalid']);
  });

  test(
      'reopening the database keeps an existing paused download and file record',
      () async {
    final directory =
        await Directory.systemTemp.createTemp('videre-instance-upgrade-');
    final path = '${directory.path}/upgrade.db';
    var owner = SembastSqfDb(await databaseFactoryIo.openDatabase(path));
    try {
      await owner.getProfiles();
      await _saveAccounts(owner, [_a, _b, _c, _d]);
      await owner.saveSetting(SettingsValue(_legacyKey, _b.accountId));
      // The paused release row has its original legacy account key. A
      // completed, older row can still be unbound.
      const paused = DownloadedVideo(
          videoId: 'abcdefghijk',
          title: 'Paused',
          lengthSeconds: 60,
          quality: '720p',
          accountId: 'https://b.example');
      const completed = DownloadedVideo(
          videoId: 'lmnopqrstuv',
          title: 'Saved',
          lengthSeconds: 60,
          quality: '360p',
          downloadComplete: true);
      await owner.upsertDownload(paused);
      await owner.upsertDownload(completed);
      await owner.saveSetting(
          SettingsValue('downloads-paused', jsonEncode([paused.videoId])));
      await owner.close();
      owner = SembastSqfDb(await databaseFactoryIo.openDatabase(path));
      await _Preferences.save(owner, _downloads,
          InstanceActivityPreference(primaryChoice: _Preferences.choiceId(_c)));
      await owner.close();
      owner = SembastSqfDb(await databaseFactoryIo.openDatabase(path));
      expect(owner.getDownloadByVideoId(paused.videoId), paused);
      expect(owner.getDownloadByVideoId(completed.videoId), completed);
      expect(jsonDecode(owner.getSettings('downloads-paused')!.value),
          [paused.videoId]);
      expect(_Preferences.resolvePrimary(owner, _downloads, _a), _c);
      expect(_Preferences.preference(owner, _video).backups, [_b.accountId]);
      expect(_Preferences.preference(owner, _music).backups, [_b.accountId]);
    } finally {
      await owner.close();
      await directory.delete(recursive: true);
    }
  });
}
