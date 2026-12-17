import 'dart:convert';
import 'dart:io';

import 'package:clipious/network/socks_proxy.dart';
import 'package:clipious/recommendations/recommendation_service.dart';
import 'package:clipious/recommendations/recommendation_snapshot.dart';
import 'package:clipious/recommendations/video_for_you_cache.dart';
import 'package:clipious/settings/models/db/server.dart';
import 'package:clipious/settings/models/db/settings.dart';
import 'package:clipious/utils/models/image_object.dart';
import 'package:clipious/utils/sembast_sqflite_database.dart';
import 'package:clipious/videos/models/db/history_video_cache.dart';
import 'package:clipious/videos/models/video.dart';
import 'package:clipious/videos/models/watch_video_selection.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:sembast/sembast_io.dart';

void main() {
  const account = Server(
      url: 'https://example.invalid',
      id: 'private-account',
      authToken: 'private-session',
      customHeaders: {'X-Private': 'private-header'});
  const id = 'listed00001';
  const creator = 'UCaaaaaaaaaaaaaaaaaaaaaa';
  final now = DateTime.utc(2026, 12, 17);
  final public = Video(
      videoId: id,
      isListed: true,
      title: 'Public video',
      authorId: creator,
      author: 'Uploader',
      lengthSeconds: 125,
      authorUrl: '/@Uploader?private-name',
      description: 'private-description',
      videoThumbnails: [
        ImageObject(
            'private-label',
            'https://example.invalid/vi/$id/hqdefault.jpg?private-signature',
            480,
            360)
      ],
      hlsUrl: 'https://example.invalid/private-playback');
  late SembastSqfDb database;
  late Directory directory;
  late String path;
  VideoForYouCache cache(
          {String region = 'US', SocksProxyConfig? proxy, Server? server}) =>
      VideoForYouCache(database.forProfile(database.profileId),
          server ?? account, region, proxy ?? SocksProxyConfig());
  Future<void> save({List<Video>? videos, bool Function()? current}) =>
      cache().save((
        refreshed: now,
        nextQuery: 2,
        pages: {VideoForYouCache.queryKey('private-query'): 3},
        videos: videos ?? [public]
      ), isCurrent: current ?? () => true);

  setUp(() async {
    directory = await Directory.systemTemp.createTemp('videre-video-home-');
    path = '${directory.path}/for-you.db';
    database = SembastSqfDb(await databaseFactoryIo.openDatabase(path));
    await database.getProfiles();
    await database.upsertServer(account);
    await database.useServer(account);
  });
  tearDown(() async {
    await database.close();
    await directory.delete(recursive: true);
  });

  test(
      'only bounded public previews survive closing and reopening the database',
      () async {
    await save(videos: [
      public,
      public.copyWith(videoId: 'paid0000001', paid: true),
      public.copyWith(videoId: 'hide0000001', filtered: true),
      public.copyWith(videoId: 'live0000001', liveNow: true),
      public.copyWith(videoId: 'none0000001', isListed: null),
      public.copyWith(videoId: 'priv0000001', isListed: false),
      public.copyWith(
          videoId: 'bind0000001',
          watchSource: WatchVideoAccount.fromServer(account)),
    ]);
    final encoded = database.getSettings(videoForYouCacheSettingName)!.value;
    expect(encoded, isNot(contains('private-')));
    expect(encoded, isNot(contains('example.invalid')));
    expect(database.getAllSettings().map((s) => s.name),
        isNot(contains(videoForYouCacheSettingName)));
    expect(jsonEncode((await database.exportFullBackup()).payload),
        isNot(contains(videoForYouCacheSettingName)));
    await database.close();
    database = SembastSqfDb(await databaseFactoryIo.openDatabase(path));
    await database.getProfiles();
    final page = cache().read(now)!;
    expect(page.nextQuery, 2);
    expect(page.pages.values.single, 3);
    final preview = page.videos.single;
    expect(preview.videoId, id);
    expect(preview.canRoutePublicly, isTrue);
    expect(preview.authorId, creator);
    expect(preview.authorUrl, '/@uploader');
    expect(preview.lengthSeconds, 125);
    expect(preview.hlsUrl, isNull);
    expect(preview.videoThumbnails.single.url, '/vi/$id/hqdefault.jpg');
  });

  test(
      'a page is isolated by credentials, proxy, country, source account and profile',
      () async {
    await save();
    expect(cache().read(now), isNotNull);
    expect(cache(region: 'GB').read(now), isNull);
    expect(cache(proxy: SocksProxyConfig(enabled: true)).read(now), isNull);
    final replaced = account.copyWith(authToken: 'replacement');
    await database.upsertServer(replaced);
    expect(cache().read(now), isNull);
    expect(cache(server: replaced).read(now), isNull);
    await database.upsertServer(account);
    expect(cache().read(now), isNotNull);
    await database.saveSetting(
        SettingsValue(subscriptionAccountSetting, account.accountId));
    expect(cache().read(now), isNull);
    await database.deleteSetting(subscriptionAccountSetting);
    final stored = database.getSettings(videoForYouCacheSettingName)!;
    final profile = await database.createProfile('New viewer');
    await database.useProfile(profile.id);
    final other = account.copyWith(profileId: profile.id);
    await database.upsertServer(other);
    await database.useServer(other);
    await database.saveSetting(stored);
    expect(cache(server: other).read(now), isNull);
  });

  test(
      'opt-out, epoch changes, interest edits and clear history invalidate a page',
      () async {
    const domain = RecommendationDomain.video;
    final name = recommendationSettingName(domain);
    await save();
    for (final snapshot in const [
      RecommendationSnapshot(enabled: false),
      RecommendationSnapshot(learningEpoch: 1),
      RecommendationSnapshot(explicitInterests: ['space']),
    ]) {
      await database.saveSetting(SettingsValue(name, snapshot.encode()));
      expect(cache().read(now), isNull);
    }
    await database.deleteSetting(name);
    expect(cache().read(now), isNotNull);
    await database.clearPlaybackHistory(PlaybackHistoryOrigin.video);
    expect(database.getSettings(videoForYouCacheSettingName), isNull);
    await save();
    await database.clearLocalHistory();
    expect(database.getSettings(videoForYouCacheSettingName), isNull);
    await save();
    final engine =
        RecommendationService.forProfile(database, database.profileId);
    addTearDown(engine.dispose);
    await engine.reset(domain);
    expect(database.getSettings(videoForYouCacheSettingName), isNull);
    await save();
    expect(cache().read(now), isNotNull);
    await engine.setLearningEnabled(domain, false);
    expect(database.getSettings(videoForYouCacheSettingName), isNull);
    await save();
    expect(database.getSettings(videoForYouCacheSettingName), isNull);
  });

  test('late writes and malformed or future-dated pages are ignored', () async {
    var current = true;
    final pending = save(current: () => current);
    current = false;
    await pending;
    expect(cache().read(now), isNull);
    await save();
    expect(cache().read(now), isNotNull);
    expect(cache().read(now.subtract(const Duration(seconds: 1))), isNull);
    final data =
        jsonDecode(database.getSettings(videoForYouCacheSettingName)!.value)
            as Map;
    (data['videos'] as List).single['id'] = '../sensitive';
    await database.saveSetting(
        SettingsValue(videoForYouCacheSettingName, jsonEncode(data)));
    expect(cache().read(now), isNull);
    await database.saveSetting(SettingsValue(videoForYouCacheSettingName, '{'));
    expect(cache().read(now), isNull);
  });
}
