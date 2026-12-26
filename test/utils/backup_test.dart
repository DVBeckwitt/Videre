import 'dart:convert';
import 'dart:io';
import 'package:clipious/home/models/home_tabs_layout.dart';
import 'package:clipious/home/models/phone_navigation.dart';
import 'package:clipious/music/models/device_music_artwork_preferences.dart';
import 'package:clipious/music/models/music_artwork_cache.dart';
import 'package:clipious/music/models/music_layout.dart';
import 'package:clipious/music/models/music_library_entry.dart';
import 'package:clipious/music/services/music_catalog_artwork_cache.dart';
import 'package:clipious/music/services/music_library_service.dart';

import 'package:clipious/offline_subscriptions/models/offline_subscription.dart';
import 'package:clipious/downloads/services/download_storage.dart';
import 'package:clipious/playlists/models/playlist.dart';
import 'package:clipious/playlists/models/playlist_reference.dart';
import 'package:clipious/playlists/models/saved_playlist.dart';
import 'package:clipious/playlists/services/playlist_library_service.dart';
import 'package:clipious/playlists/services/playlist_progress.dart';
import 'package:clipious/player/models/playback_session.dart';
import 'package:clipious/player/models/video_display_mode.dart';
import 'package:clipious/settings/models/db/server.dart';
import 'package:clipious/settings/models/db/settings.dart';
import 'package:clipious/settings/models/db/video_filter.dart';
import 'package:clipious/utils/backup.dart';
import 'package:clipious/utils/invidious_image.dart';
import 'package:clipious/utils/sembast_sqflite_database.dart';
import 'package:clipious/utils/models/image_object.dart';
import 'package:clipious/videos/models/db/history_video_cache.dart';
import 'package:clipious/videos/models/db/progress.dart';
import 'package:clipious/videos/models/music_metadata.dart';
import 'package:clipious/videos/models/video.dart';
import 'package:clipious/videos/services/watch_history.dart';
import 'package:flutter/services.dart' show MethodChannel;
import 'package:flutter_cache_manager/flutter_cache_manager.dart'
    show Config, JsonCacheInfoRepository;
import 'package:flutter_test/flutter_test.dart';

void main() {
  late SembastSqfDb source, target;
  const id = 'abcdefghijk';
  const channel = 'UCabcdefghijklmnopqrstuv';

  test('precise playback survives backup after the watched threshold',
      () async {
    await source.saveProgress(
        Progress(1, id, positionSeconds: 95, durationSeconds: 100));
    final backup = UserBackup.parse((await source.exportBackup()).encode());
    await target.restoreBackup(backup);
    expect(target.getVideoPlaybackProgress(id).resumePosition(),
        const Duration(seconds: 95));
    await target.saveProgress(
        Progress(0.5, id, positionSeconds: 50, durationSeconds: 100));
    await target.restoreBackup(backup);
    expect(target.getVideoPlaybackProgress(id).positionSeconds, 50);
    await target.restoreBackup(backup, replace: true);
    expect(target.getVideoPlaybackProgress(id).positionSeconds, 95);
  });

  test('old progress remains readable and malformed precise time is rejected',
      () async {
    final raw = jsonDecode((await source.exportBackup()).encode())
        as Map<String, dynamic>;
    raw.remove('savedPlaylists');
    await target.restoreBackup(UserBackup.parse(jsonEncode(raw)));
    expect(
        target
            .getVideoPlaybackProgress(id)
            .resumePosition(durationSeconds: 100),
        const Duration(seconds: 40));
    for (final value in [-1, 1.5, '95', maximumPlaybackSeconds + 1]) {
      for (final field in ['positionSeconds', 'durationSeconds']) {
        raw['progress'] = [
          {'videoId': id, 'progress': 0.4, field: value}
        ];
        expect(() => UserBackup.parse(jsonEncode(raw)), throwsFormatException);
      }
    }
  });

  for (final clearAll in [false, true]) {
    for (final replace in [false, true]) {
      test(
          'restore after history ${clearAll ? 'clear' : 'deletion'} does not revive an old playback revision (replace=$replace)',
          () async {
        final sourceWatch = WatchRepository(source);
        final sourceRevision = await sourceWatch.beginPlayback(id);
        await sourceWatch.recordPlayback(id, 1, sourceRevision,
            positionSeconds: 95, durationSeconds: 100);
        final backup = await source.exportBackup();
        final targetWatch = WatchRepository(target);
        final oldRevision = await targetWatch.beginPlayback(id);
        if (clearAll) {
          await target.clearLocalHistory();
        } else {
          await target.deleteLocalHistory(id);
        }
        await target.restoreBackup(backup, replace: replace);
        final importedRevision = targetWatch.status(id).revision;
        expect(importedRevision, greaterThan(oldRevision));
        expect(
            await targetWatch.recordPlayback(id, 0.96, oldRevision,
                positionSeconds: 96, durationSeconds: 100),
            isFalse);
        expect(target.getVideoPlaybackProgress(id).positionSeconds, 95);
        await targetWatch.saveSessionIfCurrent(
            id,
            oldRevision,
            SettingsValue(
                playbackSessionSetting,
                const PlaybackSession(
                        videos: [Video(videoId: id)],
                        currentId: id,
                        seconds: 96)
                    .encode()));
        expect(target.getSettings(playbackSessionSetting), isNull);
        final checkpoints =
            PlaylistProgressService.forProfile(target, target.profileId);
        final reference = PlaylistReference(
            kind: PlaylistSourceKind.public,
            playlistId: 'PLrestored',
            profileId: target.profileId);
        expect(
            await checkpoints.save(reference, const Video(videoId: id),
                watchRevision: oldRevision),
            isFalse);
        expect(checkpoints.get(reference), isNull);
        final newRevision = await targetWatch.beginPlayback(id);
        expect(newRevision, greaterThan(importedRevision));
        expect(
            await targetWatch.recordPlayback(id, 0.2, newRevision,
                positionSeconds: 20, durationSeconds: 100),
            isTrue);
      });
    }
  }

  test('saved playlist backups remap public saves and exclude account access',
      () async {
    final library = PlaylistLibraryService.forProfile(source, source.profileId);
    final saved = SavedPlaylist(
      reference: PlaylistReference(
          kind: PlaylistSourceKind.public,
          playlistId: 'PLpublic',
          profileId: source.profileId),
      title: 'Public collection',
      videoCount: 2,
      previews: const [Video(videoId: id, title: 'First video')],
    );
    await library.save(saved);
    await library.save(SavedPlaylist(
      reference: PlaylistReference(
          kind: PlaylistSourceKind.account,
          playlistId: 'IVPLprivate',
          profileId: source.profileId,
          accountId: 'private-account',
          origin: 'https://private-instance.example'),
      title: 'Private collection',
      videoCount: 1,
    ));
    final encoded = (await source.exportBackup()).encode();
    expect(encoded, isNot(contains('private-account')));
    expect(encoded, isNot(contains('private-instance')));
    expect(encoded, isNot(contains('IVPLprivate')));
    final person = await target.createProfile('Playlist destination');
    final destination = target.forProfile(person.id);
    await destination.restoreBackup(UserBackup.parse(encoded));
    final restored =
        PlaylistLibraryService.forProfile(target, person.id).entries.single;
    expect(restored.reference.profileId, person.id);
    expect(restored.reference.playlistId, saved.reference.playlistId);
    expect(restored.title, saved.title);
    expect(restored.previews.single.videoId, id);
    expect(PlaylistLibraryService.forProfile(target, target.profileId).entries,
        isEmpty);
  });

  test('saved playlist merge retains existing titles and replace imports saves',
      () async {
    SavedPlaylist bookmark(String title, String playlistId) => SavedPlaylist(
          reference: PlaylistReference(
              kind: PlaylistSourceKind.public,
              playlistId: playlistId,
              profileId: source.profileId),
          title: title,
          videoCount: 0,
        );
    final from = PlaylistLibraryService.forProfile(source, source.profileId);
    final to = PlaylistLibraryService.forProfile(target, target.profileId);
    await from.save(bookmark('Incoming title', 'PLsame'));
    await from.save(bookmark('Incoming second', 'PLsecond'));
    await to.save(bookmark('Existing title', 'PLsame'));
    final backup = await source.exportBackup();
    await target.restoreBackup(backup);
    expect(to.entries.map((entry) => entry.title),
        ['Existing title', 'Incoming second']);
    await target.restoreBackup(backup, replace: true);
    expect(to.entries.map((entry) => entry.title),
        ['Incoming second', 'Incoming title']);
  });

  test('saved playlist backup preserves the displayed duplicate metadata',
      () async {
    SavedPlaylist bookmark(String playlistId, String title, int count) =>
        SavedPlaylist(
            reference: PlaylistReference(
                kind: PlaylistSourceKind.public,
                playlistId: playlistId,
                profileId: source.profileId),
            title: title,
            author: '$title creator',
            videoCount: count,
            previews: [Video(videoId: id, title: '$title preview')]);
    final old = bookmark('PLsame', 'Old title', 1);
    final other = bookmark('PLother', 'Other playlist', 2);
    final updated = bookmark('PLsame', 'Updated title', 3);
    await source.saveSetting(SettingsValue(
        playlistLibrarySettingName,
        jsonEncode({
          'version': 1,
          'entries': [old.toJson(), other.toJson(), updated.toJson()],
        })));
    final displayed =
        PlaylistLibraryService.forProfile(source, source.profileId).entries;
    expect(displayed.map((entry) => entry.title),
        ['Updated title', 'Other playlist']);
    final backup = UserBackup.parse((await source.exportBackup()).encode());
    expect(backup.sections['savedPlaylists'],
        displayed.map(UserBackup.portablePlaylist).toList());
    await target.restoreBackup(backup);
    expect(
        PlaylistLibraryService.forProfile(target, target.profileId)
            .entries
            .map((entry) => entry.toJson())
            .toList(),
        displayed.map((entry) => entry.toJson()).toList());
  });

  test('Music mode survives backup with only supported values', () async {
    for (final mode in ['videos', 'music']) {
      await source.saveSetting(SettingsValue('home-content-mode', mode));
      await target.restoreBackup(await source.exportBackup(), replace: true);
      expect(target.getSettings('home-content-mode')?.value, mode);
    }
    expect(UserBackup.validSetting(SettingsValue('home-content-mode', 'other')),
        isFalse);
  });

  test('home experience backup preserves Music saves in every supported mode',
      () async {
    const song = MusicLibraryEntry(
        kind: MusicLibraryKind.song, id: id, title: 'Saved music');
    final library = MusicLibraryService.forProfile(source, source.profileId);
    await library.save(song);
    await library.markLocalPlaylist('local:empty-music');
    final storedLibrary = source.getSettings(musicLibrarySettingName)!.value;
    for (final experience in ['videosAndMusic', 'videosOnly', 'musicOnly']) {
      await source.saveSetting(SettingsValue('home-experience', experience));
      await target.restoreBackup(
          UserBackup.parse((await source.exportBackup()).encode()),
          replace: true);
      expect(target.getSettings('home-experience')?.value, experience);
      expect(target.getSettings(musicLibrarySettingName)?.value, storedLibrary);
      expect(
          MusicLibraryService.forProfile(target, target.profileId)
              .entries
              .single
              .id,
          song.id);
    }
    for (final invalid in ['videos', 'music', 'other', '']) {
      expect(UserBackup.validSetting(SettingsValue('home-experience', invalid)),
          isFalse);
    }
  });

  test('larger Music library backups preserve every bookmark and empty list',
      () async {
    final library = MusicLibraryService.forProfile(source, source.profileId);
    await Future.wait([
      for (var index = 0; index < 30; index++)
        library.save(MusicLibraryEntry(
            kind: MusicLibraryKind.song,
            id: 'song${index.toString().padLeft(7, '0')}',
            title: 'Saved song $index',
            subtitle: 'Artist',
            album: 'Album')),
      library.save(const MusicLibraryEntry(
          kind: MusicLibraryKind.album, id: 'MPREalbum', title: 'Saved album')),
      library.save(const MusicLibraryEntry(
          kind: MusicLibraryKind.artist, id: channel, title: 'Saved artist')),
      library.save(const MusicLibraryEntry(
          kind: MusicLibraryKind.playlist,
          id: 'PLpublic',
          title: 'Public playlist')),
    ]);
    await library.markLocalPlaylist('local:empty-music');
    final stored = source.getSettings(musicLibrarySettingName)!;
    expect(stored.value.length, greaterThan(2048));
    final backup = UserBackup.parse((await source.exportBackup()).encode());
    await target.restoreBackup(backup);
    expect(target.getSettings(musicLibrarySettingName)?.value, stored.value);
    final restored = MusicLibraryService.forProfile(target, target.profileId);
    expect(restored.entries, hasLength(33));
    expect(
        restored.isMusicPlaylist(const Playlist(
            title: 'Empty Music',
            playlistId: 'local:empty-music',
            author: '',
            videoCount: 0)),
        isTrue);
  });

  test('Music library restore respects merge, replace and target profile',
      () async {
    const incoming = MusicLibraryEntry(
        kind: MusicLibraryKind.song, id: id, title: 'Incoming song');
    const existing = MusicLibraryEntry(
        kind: MusicLibraryKind.song, id: '12345678901', title: 'Existing song');
    final original = MusicLibraryService.forProfile(target, target.profileId);
    await original.save(existing);
    await MusicLibraryService.forProfile(source, source.profileId)
        .save(incoming);
    final backup = await source.exportBackup();
    await target.restoreBackup(backup);
    expect(
        original.entries.map((entry) => entry.id), [existing.id, incoming.id]);

    final next = await target.createProfile('Import destination');
    final fixedTarget = target.forProfile(next.id);
    final destination = MusicLibraryService.forProfile(target, next.id);
    await target.useProfile(next.id);
    await fixedTarget.restoreBackup(backup, replace: true);
    expect(destination.entries.single.id, incoming.id);
    expect(
        original.entries.map((entry) => entry.id), [existing.id, incoming.id]);

    await destination.save(existing);
    await fixedTarget.restoreBackup(backup, replace: true);
    expect(destination.entries.single.id, incoming.id);
    expect(
        original.entries.map((entry) => entry.id), [existing.id, incoming.id]);
  });

  test(
      'Music merge keeps existing bookmarks and imports distinct saves and empty playlists',
      () async {
    const existing = MusicLibraryEntry(
        kind: MusicLibraryKind.song, id: id, title: 'Existing title');
    const duplicate = MusicLibraryEntry(
        kind: MusicLibraryKind.song, id: id, title: 'Imported title');
    const incoming = [
      MusicLibraryEntry(
          kind: MusicLibraryKind.song, id: '12345678901', title: 'New song'),
      MusicLibraryEntry(
          kind: MusicLibraryKind.album, id: 'MPREalbum', title: 'New album'),
      MusicLibraryEntry(
          kind: MusicLibraryKind.artist, id: channel, title: 'New artist'),
      MusicLibraryEntry(
          kind: MusicLibraryKind.playlist,
          id: 'PLpublic',
          title: 'New playlist'),
    ];
    const oldPlaylist = Playlist(
        playlistId: 'local:old-music',
        title: 'Old Music',
        author: '',
        videoCount: 0);
    const newPlaylist = Playlist(
        playlistId: 'local:new-music',
        title: 'New Music',
        author: '',
        videoCount: 0);
    final library = MusicLibraryService.forProfile(target, target.profileId);
    final importLibrary =
        MusicLibraryService.forProfile(source, source.profileId);
    await library.save(existing);
    await library.markLocalPlaylist(oldPlaylist.playlistId);
    await target.saveSetting(
        SettingsValue('local-playlists', jsonEncode([oldPlaylist.toJson()])));
    await importLibrary.save(duplicate);
    for (final entry in incoming) {
      await importLibrary.save(entry);
    }
    await importLibrary.markLocalPlaylist(newPlaylist.playlistId);
    await importLibrary.markLocalPlaylist(oldPlaylist.playlistId);
    await source.saveSetting(
        SettingsValue('local-playlists', jsonEncode([newPlaylist.toJson()])));
    final backup = await source.exportBackup();

    await target.restoreBackup(backup);
    expect(library.entries.first.toJson(), existing.toJson());
    expect(
        library.entries.map((entry) => entry.toJson()),
        unorderedEquals(
            [existing, ...incoming].map((entry) => entry.toJson())));
    final playlists = (jsonDecode(target.getSettings('local-playlists')!.value)
            as List)
        .map((row) => Playlist.fromJson(Map<String, dynamic>.from(row as Map)))
        .toList();
    expect(playlists.map((playlist) => playlist.playlistId),
        [oldPlaylist.playlistId, newPlaylist.playlistId]);
    expect(playlists.every(library.isMusicPlaylist), isTrue);
    final firstMerge = target.getSettings(musicLibrarySettingName)!.value;
    await target.restoreBackup(backup);
    expect(target.getSettings(musicLibrarySettingName)!.value, firstMerge);
  });

  test('backup merges Likes separately and keeps existing metadata and order',
      () async {
    const sameSong = MusicLibraryEntry(
        kind: MusicLibraryKind.song, id: id, title: 'Existing Like');
    const incomingDuplicate = MusicLibraryEntry(
        kind: MusicLibraryKind.song, id: id, title: 'Incoming Like label');
    const savedOnly = MusicLibraryEntry(
        kind: MusicLibraryKind.song, id: '11111111111', title: 'Saved only');
    const likedOnly = MusicLibraryEntry(
        kind: MusicLibraryKind.song, id: '22222222222', title: 'Liked only');
    final deviceSong = MusicLibraryEntry(
        kind: MusicLibraryKind.song,
        id: 'device:${'b' * 64}',
        title: 'Device song');
    final original = MusicLibraryService.forProfile(source, source.profileId);
    final destination =
        MusicLibraryService.forProfile(target, target.profileId);
    await original.save(savedOnly);
    await original.setSongLiked(incomingDuplicate, liked: true);
    await original.setSongLiked(likedOnly, liked: true);
    await destination.setSongLiked(sameSong, liked: true);
    await destination.setSongLiked(deviceSong, liked: true);
    final destinationOrder =
        destination.likedSongs.map((entry) => entry.toJson()).toList();

    final backup = UserBackup.parse((await source.exportBackup()).encode());
    await target.restoreBackup(backup);
    expect(destination.entries.map((entry) => entry.id), [savedOnly.id]);
    expect(destination.likedSongs.map((entry) => entry.toJson()),
        [...destinationOrder, likedOnly.toJson()]);
    final merged = target.getSettings(musicLibrarySettingName)!.value;
    await target.restoreBackup(backup);
    expect(target.getSettings(musicLibrarySettingName)!.value, merged);

    final thirdProfile = await target.createProfile('Round trip');
    final third = target.forProfile(thirdProfile.id);
    final mergedBackup =
        UserBackup.parse((await target.exportBackup()).encode());
    await third.restoreBackup(mergedBackup);
    final restored = MusicLibraryService.forProfile(target, thirdProfile.id);
    expect(restored.entries.single.id, savedOnly.id);
    expect(restored.likedSongs.map((entry) => entry.toJson()),
        destination.likedSongs.map((entry) => entry.toJson()));
  });

  for (final bound in [
    'bookmarks',
    'Likes',
    'playlist markers',
    'UTF-8 bytes'
  ]) {
    test('Music merge exceeding $bound rolls back the entire restore',
        () async {
      String musicData({required bool incoming}) {
        final count = switch (bound) {
          'bookmarks' => incoming ? 1 : musicLibraryMaximumEntries,
          'UTF-8 bytes' => 700,
          _ => 0,
        };
        final prefix = incoming ? 'incoming' : 'existing';
        return jsonEncode({
          'version': 1,
          'entries': [
            for (var index = 0; index < count; index++)
              MusicLibraryEntry(
                      kind: MusicLibraryKind.song,
                      id: '$prefix-$index',
                      title:
                          bound == 'UTF-8 bytes' ? '🎵' * 1024 : 'Saved song')
                  .toJson(),
          ],
          if (bound == 'Likes')
            'likes': [
              for (var index = 0;
                  index < (incoming ? 1 : musicLibraryMaximumEntries);
                  index++)
                MusicLibraryEntry(
                        kind: MusicLibraryKind.song,
                        id: '${incoming ? 'b' : 'a'}${index.toString().padLeft(10, '0')}',
                        title: 'Liked song')
                    .toJson(),
            ],
          'playlists': [
            if (bound == 'playlist markers')
              for (var index = 0;
                  index < (incoming ? 1 : musicLibraryMaximumEntries);
                  index++)
                'local:$prefix-$index',
          ],
        });
      }

      await source.saveSetting(SettingsValue('home-content-mode', 'music'));
      await source.saveSetting(
          SettingsValue(musicLibrarySettingName, musicData(incoming: true)));
      await target.saveSetting(
          SettingsValue(musicLibrarySettingName, musicData(incoming: false)));
      await target.saveSetting(SettingsValue(useDashSettingName, 'true'));
      await target
          .saveSetting(SettingsValue('playback-session', 'keep session'));
      await target.saveProgress(Progress(0.8, id));
      await target.upsertHistoryVideo(
          HistoryVideoCache(id, 'Existing video', 'Existing creator', ''));
      await target.addOfflineSubscription(const OfflineSubscription(
          channelId: 'UC1234567890123456789012',
          channelName: 'Existing channel'));
      await target.saveFilter(VideoFilter(value: 'existing filter'));
      final before = (await target.exportBackup()).encode();
      final backup = await source.exportBackup();
      expect(
          UserBackup.validSetting(source.getSettings(musicLibrarySettingName)!),
          isTrue);
      expect(
          UserBackup.validSetting(target.getSettings(musicLibrarySettingName)!),
          isTrue);

      await expectLater(target.restoreBackup(backup), throwsFormatException);
      expect((await target.exportBackup()).encode(), before);
      expect(target.getSettings('home-content-mode'), isNull);
      expect(target.getSettings('playback-session')?.value, 'keep session');
    });
  }

  test('only canonical Music artwork cache limits travel with a profile',
      () async {
    const key = musicArtworkCacheLimitSettingName;
    final person = await target.createProfile('Listener');
    final destination = target.forProfile(person.id);
    await target.saveSetting(SettingsValue(key, '32'));
    for (final size in ['16', '32', '64', '128', '256', '512']) {
      await source.saveSetting(SettingsValue(key, size));
      final backup = UserBackup.parse((await source.exportBackup()).encode());
      final exported =
          backup.sections['settings']!.singleWhere((row) => row['name'] == key);
      expect(exported['value'], size);
      await destination.restoreBackup(backup, replace: true);
      expect(destination.getSettings(key)?.value, size);
      expect(target.getSettings(key)?.value, '32');
    }
    for (final invalid in ['0', '17', '1024', '016', '64.0', ' 128']) {
      final setting = SettingsValue(key, invalid);
      await source.saveSetting(setting);
      final exported = await source.exportBackup();
      expect(exported.sections['settings']!.map((row) => row['name']),
          isNot(contains(key)));
      final raw = jsonDecode(exported.encode()) as Map<String, dynamic>;
      expect(
          () => UserBackup.parse(jsonEncode({
                ...raw,
                'settings': [
                  ...exported.sections['settings']!,
                  setting.toJson()
                ]
              })),
          throwsFormatException);
    }
  });

  test('device artwork choices restore to the selected profile', () async {
    final person = await target.createProfile('Listener');
    final destination = target.forProfile(person.id);
    await DeviceMusicArtworkPreferences.setLoadCovers(source, false);
    await DeviceMusicArtworkPreferences.setSource(
        source, DeviceMusicArtworkSource.embeddedOnly);
    await DeviceMusicArtworkPreferences.setQuality(
        source, DeviceMusicArtworkQuality.high);
    await DeviceMusicArtworkPreferences.setCrop(
        source, DeviceMusicArtworkCrop.fit);

    final backup = UserBackup.parse((await source.exportBackup()).encode());
    await destination.restoreBackup(backup, replace: true);
    final restored = DeviceMusicArtworkPreferences.forDatabase(destination);
    expect(restored.loadCovers, isFalse);
    expect(restored.source, DeviceMusicArtworkSource.embeddedOnly);
    expect(restored.quality, DeviceMusicArtworkQuality.high);
    expect(restored.crop, DeviceMusicArtworkCrop.fit);
    final defaults = DeviceMusicArtworkPreferences.forDatabase(target);
    expect(defaults.loadCovers, isTrue);
    expect(defaults.source, DeviceMusicArtworkSource.preferAdjacent);
    expect(defaults.quality, DeviceMusicArtworkQuality.balanced);
    expect(defaults.crop, DeviceMusicArtworkCrop.crop);
    for (final key in [
      deviceMusicArtworkLoadingSettingName,
      deviceMusicArtworkSourceSettingName,
      deviceMusicArtworkQualitySettingName,
      deviceMusicArtworkCropSettingName,
    ]) {
      expect(UserBackup.validSetting(SettingsValue(key, 'unknown')), isFalse);
    }
  });

  test(
      'viewing online Music artwork adds no cache files or URLs to the portable backup',
      () async {
    TestWidgetsFlutterBinding.ensureInitialized();
    final directory =
        await Directory.systemTemp.createTemp('videre-backup-artwork-');
    const paths = MethodChannel('plugins.flutter.io/path_provider');
    final messenger =
        TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
    messenger.setMockMethodCallHandler(paths, (_) async => directory.path);
    final cache = MusicCatalogArtworkCache(source.profileId,
        configFactory: (namespace) => Config(namespace,
            repo: JsonCacheInfoRepository.withFile(
                File('${directory.path}/catalog.json'))));
    addTearDown(() async {
      await cache.dispose();
      messenger.setMockMethodCallHandler(paths, null);
      await directory.delete(recursive: true);
    });
    await source
        .saveSetting(SettingsValue(musicArtworkCacheLimitSettingName, '256'));
    final before = (await source.exportBackup()).encode();
    const url =
        'https://artwork.example/private/album-cover.png?signature=cache-only';
    final bytes = base64Decode(
        'iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAQAAAC1HAwCAAAAC0lEQVR42mP8/x8AAwMCAO+ip1sAAAAASUVORK5CYII=');
    final manager = cache.manager;
    final file = await manager.putFile(url, bytes, fileExtension: 'png');
    expect(await file.readAsBytes(), bytes);
    expect((await manager.getFileFromCache(url))?.originalUrl, url);
    expect((await cache.entries()).single.bytes, bytes.length);
    expect((await source.exportBackup()).encode(), before);
  });

  test('sanitized Music artwork remains canonical through backup round trips',
      () async {
    final library = MusicLibraryService.forProfile(source, source.profileId);
    await library.save(MusicLibraryEntry(
        kind: MusicLibraryKind.album,
        id: 'MPREalbum',
        title: 'Artwork album',
        thumbnails: [
          ImageObject(
              'high',
              'https://IMAGES.example:443/covers/%E2%99%AB%20album.png?token=private#part',
              512,
              512),
        ]));
    final saved = library.entries.single;
    expect(
        MusicLibraryEntry.tryParse(saved.toJson())?.toJson(), saved.toJson());
    expect(
        UserBackup.validSetting(source.getSettings(musicLibrarySettingName)!),
        isTrue);
    final first = (await source.exportBackup()).encode();
    await target.restoreBackup(UserBackup.parse(first));
    final restored = MusicLibraryService.forProfile(target, target.profileId);
    expect(restored.entries.single.toJson(), saved.toJson());
    expect((await target.exportBackup()).encode(), isNot(contains('private')));
  });

  test('Music history backup keeps safe covers and strips unsafe URLs',
      () async {
    const cover = 'https://catalog.example/covers/%E2%99%AB%20cover.jpg';
    await source.upsertHistoryVideo(HistoryVideoCache(
        id, 'Song', 'Artist', cover,
        musicMetadata:
            MusicMetadata(title: 'Song', artist: 'Artist', thumbnails: [
          ImageObject(null, '$cover?token=private-cover#hidden', 120, 120),
          ImageObject(null, 'file:///data/cover.jpg', 120, 120),
          ImageObject(
              null, 'https://user:secret@catalog.example/cover.jpg', 120, 120),
        ])));

    final backup = (await source.exportBackup()).encode();
    expect(backup, isNot(contains('private-cover')));
    expect(backup, isNot(contains('#hidden')));
    await target.restoreBackup(UserBackup.parse(backup));

    final restored = target.getHistoryVideoByVideoId(id)!.musicMetadata!;
    expect(restored.title, 'Song');
    expect(restored.thumbnails.map((image) => image.url), [cover]);
  });

  test('portable video artwork resolves against the restored profile server',
      () async {
    const fallback = '/vi/$id/default.jpg';
    const rawFallback = '$fallback?token=private-art#hidden';
    const server = Server(url: 'https://target.example/invidious');
    await source.upsertHistoryVideo(HistoryVideoCache(
      id,
      'Saved song',
      'Artist',
      rawFallback,
      musicMetadata: const MusicMetadata(title: 'Saved song', artist: 'Artist'),
    ));
    final playlist = Playlist(
      playlistId: 'local:artwork',
      title: 'Artwork',
      author: '',
      videoCount: 1,
      videos: [
        Video(
          videoId: id,
          videoThumbnails: [
            ImageObject('default', rawFallback, 120, 90),
            ImageObject(null, '//other.example$fallback', 120, 90),
            ImageObject(null, '/api/v1/private$fallback', 120, 90),
            ImageObject(null, '/ggpht/%2Fapi%2Fv1%2Fprivate', 120, 90),
          ],
        ),
      ],
    );
    await source.saveSetting(
        SettingsValue(localPlaylistsSetting, jsonEncode([playlist.toJson()])));

    final backup = (await source.exportBackup()).encode();
    expect(backup, isNot(contains('private')));
    expect(backup, isNot(contains('other.example')));
    await target.restoreBackup(UserBackup.parse(backup));

    final history = target.getHistoryVideoByVideoId(id)!;
    final restored = Playlist.fromJson(
        (jsonDecode(target.getSettings(localPlaylistsSetting)!.value) as List)
            .single as Map<String, dynamic>);
    expect(history.musicMetadata?.thumbnails, isEmpty);
    expect(history.thumbnail, fallback);
    expect(restored.videos.single.videoThumbnails.single.url, fallback);
    expect(invidiousImageUrl(history.thumbnail, server),
        'https://target.example/invidious$fallback');
    expect((await target.exportBackup()).encode(), backup);
  });

  test('old Music backups restore songs with instance artwork', () async {
    // A v1 backup created before artwork source was saved.
    final setting = SettingsValue(
        musicLibrarySettingName,
        jsonEncode({
          'version': 1,
          'entries': [
            {
              'kind': 'song',
              'id': id,
              'title': 'Saved song',
              'subtitle': 'Artist',
              'thumbnails': [
                ImageObject(null, 'https://instance.example/vi/$id/default.jpg',
                        120, 90)
                    .toJson()
              ],
            },
          ],
          'playlists': [],
        }));
    final backup = jsonDecode((await source.exportBackup()).encode()) as Map;

    await target.restoreBackup(UserBackup.parse(jsonEncode({
      ...backup,
      'settings': [setting.toJson()],
    })));

    final library = MusicLibraryService.forProfile(target, target.profileId);
    final restored = library.entries.single;
    expect(library.likedSongs, isEmpty);
    expect(restored.id, id);
    expect(restored.usesVideoThumbnails, isTrue);
    expect(restored.toVideo().musicMetadata!.thumbnails, isEmpty);
    expect(restored.toVideo().videoThumbnails.single.url,
        'https://instance.example/vi/$id/default.jpg');
  });

  test('Music backup rejects unknown fields, invalid IDs and unsafe artwork',
      () async {
    const entry = MusicLibraryEntry(
        kind: MusicLibraryKind.song, id: id, title: 'Saved song');
    final row = entry.toJson();
    final valid = {
      'version': 1,
      'entries': [row],
      'playlists': ['local:music'],
    };
    final invalidRows = [
      {...row, 'usesVideoThumbnails': 'true'},
      {...row, 'dashUrl': 'https://stream.example/private'},
      {...row, 'authToken': 'private'},
      {...row, 'id': '../file'},
      {...row, 'title': 42},
      {...row, 'durationSeconds': -1},
      {
        ...row,
        'thumbnails': [
          ImageObject(null, 'https://user:secret@example.com/cover', 1, 1)
              .toJson()
        ],
      },
      {
        ...row,
        'thumbnails': [
          ImageObject(null, 'https://images.example/cover?token=secret', 1, 1)
              .toJson()
        ],
      },
      {
        ...row,
        'thumbnails': [
          ImageObject(null, 'file:///private/cover', 1, 1).toJson()
        ],
      },
      {
        ...row,
        'thumbnails': [
          {
            'quality': null,
            'url': 'https://images.example/cover',
            'width': 0.0,
            'height': 0,
          },
        ],
      },
    ];
    final deviceSong = {
      ...row,
      'id': 'device:${'b' * 64}',
      'title': 'Device song',
    };
    final withLikes = {
      ...valid,
      'likes': [row, deviceSong],
    };
    final data = jsonDecode((await source.exportBackup()).encode()) as Map;
    for (final invalid in [
      for (final invalidRow in invalidRows)
        {
          ...valid,
          'entries': [invalidRow]
        },
      for (final invalidRow in invalidRows)
        {
          ...valid,
          'likes': [invalidRow],
        },
      {...valid, 'likes': null},
      {
        ...valid,
        'likes': [
          {...row, 'kind': 'artist'},
        ],
      },
      {
        ...valid,
        'likes': [row, row],
      },
      {
        ...valid,
        'likes': [
          {...deviceSong, 'id': 'device:${'B' * 64}'},
        ],
      },
      {
        ...valid,
        'likes': [
          {...deviceSong, 'uri': 'content://media/external/audio/media/1'},
        ],
      },
      {
        ...valid,
        'entries': [deviceSong],
      },
      {...valid, 'stream': 'private'},
      {...valid, 'version': 2},
      {...valid, 'version': 1.0},
      {
        ...valid,
        'playlists': ['remote']
      },
      {
        ...valid,
        'entries': [row, row]
      },
    ]) {
      final setting =
          SettingsValue(musicLibrarySettingName, jsonEncode(invalid));
      expect(UserBackup.validSetting(setting), isFalse);
      expect(
          () => UserBackup.parse(jsonEncode({
                ...data,
                'settings': [setting.toJson()],
              })),
          throwsFormatException);
    }
    expect(
        UserBackup.validSetting(
            SettingsValue(musicLibrarySettingName, jsonEncode(valid))),
        isTrue);
    expect(
        UserBackup.validSetting(
            SettingsValue(musicLibrarySettingName, jsonEncode(withLikes))),
        isTrue);
    expect(target.getSettings(musicLibrarySettingName), isNull);
  });

  test('Music backup rejects values beyond its explicit size and count bounds',
      () {
    SettingsValue setting(Object value) =>
        SettingsValue(musicLibrarySettingName, jsonEncode(value));
    expect(
        UserBackup.validSetting(setting({
          'version': 1,
          'entries': List.filled(musicLibraryMaximumEntries + 1, {}),
          'playlists': [],
        })),
        isFalse);
    expect(
        UserBackup.validSetting(setting({
          'version': 1,
          'entries': [],
          'playlists':
              List.filled(musicLibraryMaximumEntries + 1, 'local:music'),
        })),
        isFalse);
    expect(
        UserBackup.validSetting(SettingsValue(
            musicLibrarySettingName, ' ' * (musicLibraryMaximumBytes + 1))),
        isFalse);
  });

  test('Home tabs backup preserves order, all-off and optional resume shelf',
      () async {
    for (final layout in [
      HomeTabsLayout(enabledOrder: [
        HomeTabsLayout.forYou,
        HomeTabsLayout.topicId('saved-topic'),
        HomeTabsLayout.yourFeeds,
      ], continueWatching: true),
      HomeTabsLayout(enabledOrder: const []),
      HomeTabsLayout(enabledOrder: [
        for (var index = 0; index < 5; index++)
          HomeTabsLayout.topicId('$index${'x' * 500}'),
      ]),
    ]) {
      await source.saveSetting(
          SettingsValue(homeTabsLayoutSettingName, layout.encode()));
      await target.restoreBackup(
          UserBackup.parse((await source.exportBackup()).encode()),
          replace: true);
      expect(target.getSettings(homeTabsLayoutSettingName)?.value,
          layout.encode());
    }
    // Older backups can contain Discover as the only personalized tab.
    final legacy = SettingsValue(
        homeTabsLayoutSettingName,
        jsonEncode({
          'version': 1,
          'enabledOrder': ['yourFeeds', 'discover', 'topic:saved'],
          'continueWatching': true,
        }));
    final payload = jsonDecode((await source.exportBackup()).encode()) as Map;
    payload['settings'] = [legacy.toJson()];
    await target.restoreBackup(UserBackup.parse(jsonEncode(payload)),
        replace: true);
    final restored = HomeTabsLayout(
        enabledOrder: ['yourFeeds', 'forYou', 'topic:saved'],
        continueWatching: true);
    expect(target.getSettings(homeTabsLayoutSettingName)?.value,
        restored.encode());
    for (final invalid in [
      '{}',
      '{"version":1,"enabledOrder":["unknown"],"continueWatching":false}',
      '{"version":1,"enabledOrder":false,"continueWatching":false}',
    ]) {
      expect(
          UserBackup.validSetting(
              SettingsValue(homeTabsLayoutSettingName, invalid)),
          isFalse);
    }
  });

  test('Music layout backup retains category order, visibility and shortcuts',
      () async {
    final local = PlaylistReference(
        kind: PlaylistSourceKind.local,
        playlistId: 'local:mix',
        profileId: source.profileId,
        displayTitle: 'My mix');
    final remote = PlaylistReference(
        kind: PlaylistSourceKind.account,
        playlistId: 'IVPprivate',
        profileId: source.profileId,
        accountId: 'original-account',
        origin: 'https://music.example');
    final layout = MusicLayout(
      destinations: [
        MusicDestination.library,
        MusicDestination.home,
        MusicDestination.search,
      ],
      shortcuts: [],
      libraryCategories: MusicLibraryCategory.values.reversed.toList(),
      hiddenLibraryCategories: {MusicLibraryCategory.channels},
      homeSections: [
        MusicHomeSection.playlist(remote),
        MusicHomeSection.playlist(local),
        const MusicHomeSection.listenNow(),
      ],
      homePins: [remote, local],
    );
    expect(
        UserBackup.validSetting(SettingsValue(
            musicLayoutSettingName,
            jsonEncode({
              'version': 1,
              'destinations': ['library', 'home', 'search'],
              'shortcuts': [],
            }))),
        isTrue);
    await source
        .saveSetting(SettingsValue(musicLayoutSettingName, layout.encode()));
    final exported = await source.exportBackup();
    expect(exported.encode(), isNot(contains('IVPprivate')));
    expect(exported.encode(), isNot(contains('original-account')));
    final profile = await target.createProfile('Music layout destination');
    final previous = target.forProfile(target.profileId);
    await target.useProfile(profile.id);
    await target.restoreBackup(UserBackup.parse(exported.encode()),
        replace: true);
    final restored = MusicLayout.tryDecode(
        target.getSettings(musicLayoutSettingName)?.value);
    expect(restored, layout.forPortableProfile(profile.id));
    expect(restored?.homeSections.first.playlistRef?.profileId, profile.id);
    expect(restored?.homePins.single.displayTitle, 'My mix');
    expect(previous.getSettings(musicLayoutSettingName), isNull);

    final invalid = jsonDecode(exported.encode()) as Map<String, dynamic>;
    invalid['settings'] = [
      SettingsValue(musicLayoutSettingName, '{}').toJson()
    ];
    expect(() => UserBackup.parse(jsonEncode(invalid)), throwsFormatException);
  });

  test('backup restores motion choices and rejects invalid values', () async {
    for (final value in ['system', 'reduced', 'off']) {
      await source
          .saveSetting(SettingsValue(motionPreferenceSettingName, value));
      await target.restoreBackup(
          UserBackup.parse((await source.exportBackup()).encode()),
          replace: true);
      expect(target.getSettings(motionPreferenceSettingName)?.value, value);
    }
    expect(
        UserBackup.validSetting(
            SettingsValue(motionPreferenceSettingName, 'invalid')),
        isFalse);
  });

  setUp(() async {
    source = await SembastSqfDb.createInMemory();
    target = await SembastSqfDb.createInMemory();
    await source.addOfflineSubscription(
        const OfflineSubscription(channelId: channel, channelName: 'Example'));
    await source.saveSetting(SettingsValue(useDashSettingName, 'false'));
    await source
        .saveSetting(SettingsValue('playback-session', 'private session'));
    await source.saveProgress(Progress(0.4, id));
    await source.upsertHistoryVideo(
        HistoryVideoCache(id, 'Example video', 'Creator', ''));
    await source.saveFilter(VideoFilter(value: 'spoiler'));
    await source.upsertServer(
        const Server(url: 'https://example.com', authToken: 'secret'));
  });

  tearDown(() async {
    await source.close();
    await target.close();
  });

  test('portable backup restores local data without credentials or sessions',
      () async {
    final backup = await source.exportBackup();
    expect(backup.encode(), isNot(contains('secret')));
    expect(backup.encode(), isNot(contains('private session')));
    await target.restoreBackup(UserBackup.parse(backup.encode()));
    expect((await target.getOfflineSubscriptions()).single.channelId, channel);
    expect(target.getVideoProgress(id), 0.4);
    expect(target.getLocalHistory().single.title, 'Example video');
    expect(target.getAllFilters().single.value, 'spoiler');
    expect(target.getSettings(useDashSettingName)?.value, 'false');
    expect(await target.getServers(), isEmpty);
  });

  test('history backup keeps independent plays and legacy entries', () async {
    const video = PlaybackHistoryOrigin.video;
    const music = PlaybackHistoryOrigin.music;
    final watch = HistoryVideoCache(id, 'Watched in Videos', 'Creator', '')
      ..created = DateTime.utc(2026, 1, 1);
    final listen = HistoryVideoCache(id, 'Heard in Music', 'Artist', '')
      ..created = DateTime.utc(2026, 1, 2);
    await source.recordPlaybackHistory(video, watch);
    await source.recordPlaybackHistory(music, listen);
    final backup = UserBackup.parse((await source.exportBackup()).encode());
    expect(backup.sections['history']!.single['title'], 'Example video');
    expect(backup.sections['videoHistory']!.single, watch.toJson());
    expect(backup.sections['musicHistory']!.single, listen.toJson());

    await target.recordPlaybackHistory(
        video, HistoryVideoCache(id, 'Existing watch', 'Creator', ''));
    await target.restoreBackup(backup);
    expect(target.getPlaybackHistory(video).single.title, 'Existing watch');
    expect(target.getPlaybackHistory(music).single.toJson(), listen.toJson());
    await target.restoreBackup(backup, replace: true);
    expect(target.getPlaybackHistory(video).single.toJson(), watch.toJson());
    expect(target.getPlaybackHistory(music).single.toJson(), listen.toJson());

    final oldBackup = jsonDecode(backup.encode()) as Map<String, dynamic>
      ..remove('videoHistory')
      ..remove('musicHistory');
    await target.restoreBackup(UserBackup.parse(jsonEncode(oldBackup)),
        replace: true);
    expect(target.getPlaybackHistory(video), isEmpty);
    expect(target.getPlaybackHistory(music), isEmpty);
    expect(target.getLocalHistory().single.title, 'Example video');
  });

  test(
      'portable history leaves the saved file and account on its original device',
      () async {
    await source.recordPlaybackHistory(
        PlaybackHistoryOrigin.music,
        HistoryVideoCache(id, 'Saved music', 'Artist', '',
            playedFromDownload: true,
            downloadAccountId: 'private-download-owner'));
    final backup = await source.exportBackup();
    expect(backup.encode(), isNot(contains('private-download-owner')));
    expect(backup.sections['musicHistory']!.single,
        isNot(contains('playedFromDownload')));
    await target.restoreBackup(backup);
    expect(
        target
            .getPlaybackHistory(PlaybackHistoryOrigin.music)
            .single
            .playedFromDownload,
        isFalse);
  });

  test('scoped history rejects device IDs when importing a portable backup',
      () async {
    final raw = jsonDecode((await source.exportBackup()).encode())
        as Map<String, dynamic>;
    final device = HistoryVideoCache('device:track', 'Local', '', '').toJson();
    for (final section in ['videoHistory', 'musicHistory']) {
      expect(
          () => UserBackup.parse(jsonEncode({
                ...raw,
                section: [device],
              })),
          throwsFormatException);
    }
  });

  test('merge keeps existing values; replace preserves target accounts',
      () async {
    await target.saveSetting(SettingsValue(useDashSettingName, 'true'));
    await target.saveProgress(Progress(0.8, id));
    await target.upsertServer(
        const Server(url: 'https://target.example', authToken: 'keep'));
    final backup = await source.exportBackup();
    await target.restoreBackup(backup);
    expect(target.getSettings(useDashSettingName)?.value, 'true');
    expect(target.getVideoProgress(id), 0.8);
    await target.restoreBackup(backup, replace: true);
    expect(target.getSettings(useDashSettingName)?.value, 'false');
    expect(target.getVideoProgress(id), 0.4);
    expect((await target.getServers()).single.authToken, 'keep');
  });

  test('legacy speed and independent speed and pitch survive backup restore',
      () async {
    const preferences = {
      remeberPlaybackSpeed: 'true',
      lastSpeedSettingName: '1.75',
      videoSpeedSettingName: '1.5',
      musicSpeedSettingName: '0.85',
      videoPitchSettingName: '-12',
      musicPitchSettingName: '12',
    };
    for (final entry in preferences.entries) {
      await source.saveSetting(SettingsValue(entry.key, entry.value));
    }
    await target.restoreBackup(
        UserBackup.parse((await source.exportBackup()).encode()));
    for (final entry in preferences.entries) {
      expect(target.getSettings(entry.key)?.value, entry.value);
    }
    for (final key in [videoPitchSettingName, musicPitchSettingName]) {
      for (final invalid in ['-13', '13', '0.5']) {
        expect(UserBackup.validSetting(SettingsValue(key, invalid)), isFalse);
      }
    }
    for (final key in [videoSpeedSettingName, musicSpeedSettingName]) {
      for (final invalid in ['0', '-1', '11', 'NaN', 'Infinity']) {
        expect(UserBackup.validSetting(SettingsValue(key, invalid)), isFalse);
      }
    }
  });

  test('quality preference and opt-out survive backup restore', () async {
    await source
        .saveSetting(SettingsValue(rememberVideoQualitySettingName, 'false'));
    await source
        .saveSetting(SettingsValue(lastVideoQualitySettingName, '1080'));
    await target.restoreBackup(
        UserBackup.parse((await source.exportBackup()).encode()));
    expect(target.getSettings(rememberVideoQualitySettingName)?.value, 'false');
    expect(target.getSettings(lastVideoQualitySettingName)?.value, '1080');
    expect(
        UserBackup.validSetting(
            SettingsValue(lastVideoQualitySettingName, '0')),
        isTrue);
    expect(
        UserBackup.validSetting(
            SettingsValue(lastVideoQualitySettingName, '-1')),
        isFalse);
    expect(
        UserBackup.validSetting(
            SettingsValue(lastVideoQualitySettingName, '99999')),
        isFalse);
  });

  test('new and legacy video display preferences survive backup restore',
      () async {
    await source.saveSetting(SettingsValue(fillFullScreen, 'true'));
    await source.saveSetting(SettingsValue(
        videoDisplayModeSettingName, VideoDisplayMode.ratio3x2.name));
    await target.restoreBackup(
        UserBackup.parse((await source.exportBackup()).encode()));
    expect(target.getSettings(fillFullScreen)?.value, 'true');
    expect(target.getSettings(videoDisplayModeSettingName)?.value,
        VideoDisplayMode.ratio3x2.name);
    expect(
        UserBackup.validSetting(
            SettingsValue(videoDisplayModeSettingName, 'unknown')),
        isFalse);
  });

  test(
      'queue autoplay opt-out survives backup without accepting invalid values',
      () async {
    await source.saveSetting(SettingsValue(playerAutoplayQueue, 'false'));
    await target.restoreBackup(
        UserBackup.parse((await source.exportBackup()).encode()));
    expect(target.getSettings(playerAutoplayQueue)?.value, 'false');
    expect(UserBackup.validSetting(SettingsValue(playerAutoplayQueue, 'yes')),
        isFalse);
  });

  test('phone navigation placement and startup survive backup restore',
      () async {
    final layout = PhoneNavigation.defaults()
        .move(PhoneNavigationItem.music, NavigationArea.bottom,
            before: PhoneNavigationItem.home)!
        .startAt(PhoneNavigationItem.music);
    await source.saveSetting(
        SettingsValue(phoneNavigationSettingName, layout.encode()));
    await target.restoreBackup(
        UserBackup.parse((await source.exportBackup()).encode()));
    expect(
        target.getSettings(phoneNavigationSettingName)?.value, layout.encode());
  });

  test('TV history opt-out and empty layout survive backup restore', () async {
    for (final layout in ['search,playlist,trending', 'history,search', '']) {
      await source.saveSetting(SettingsValue(tvAppLayoutSettingName, layout));
      await target.restoreBackup(
          UserBackup.parse((await source.exportBackup()).encode()),
          replace: true);
      expect(target.getSettings(tvAppLayoutSettingName)?.value, layout);
    }
    for (final invalid in ['history,history', 'search,unknown', 'home', ',']) {
      expect(
          UserBackup.validSetting(
              SettingsValue(tvAppLayoutSettingName, invalid)),
          isFalse);
    }
  });

  test('hiding comments survives a portable backup restore', () async {
    await source
        .saveSetting(SettingsValue(hideCommentsByDefaultSettingName, 'true'));
    await target.restoreBackup(
        UserBackup.parse((await source.exportBackup()).encode()));
    expect(target.getSettings(hideCommentsByDefaultSettingName)?.value, 'true');
  });

  test('Watch suggested video visibility survives portable backup restore',
      () async {
    for (final value in ['true', 'false']) {
      await source
          .saveSetting(SettingsValue(hideSuggestedVideosSettingName, value));
      final backup = UserBackup.parse((await source.exportBackup()).encode());
      await target.restoreBackup(backup, replace: true);
      expect(target.getSettings(hideSuggestedVideosSettingName)?.value, value);
    }
    expect(
        UserBackup.validSetting(
            SettingsValue(hideSuggestedVideosSettingName, 'yes')),
        isFalse);
  });

  test('watched subscription visibility survives backup restore', () async {
    for (final value in ['true', 'false']) {
      await source.saveSetting(
          SettingsValue(hideWatchedSubscriptionsSettingName, value));
      await target.restoreBackup(await source.exportBackup(), replace: true);
      expect(target.getSettings(hideWatchedSubscriptionsSettingName)?.value,
          value);
    }
    expect(
        UserBackup.validSetting(
            SettingsValue(hideWatchedSubscriptionsSettingName, 'invalid')),
        isFalse);
  });

  for (final split in [false, true]) {
    test('download grants stay on their device during backup (split=$split)',
        () async {
      String preferences(String device) {
        final audio =
            DownloadFolder('content://$device/tree/audio', 'Audio').toJson();
        if (!split) return jsonEncode(audio);
        return jsonEncode({
          'audio': audio,
          'video':
              DownloadFolder('content://$device/tree/video', 'Video').toJson(),
          'musicFolder':
              DownloadFolder('content://$device/tree/music', 'Music').toJson(),
        });
      }

      final local = preferences('target');
      final incoming =
          SettingsValue(downloadFolderSetting, preferences('source'));
      await source.saveSetting(incoming);
      await target.saveSetting(SettingsValue(downloadFolderSetting, local));
      final backup = await source.exportBackup();
      expect(UserBackup.validSetting(incoming), isFalse);
      expect(backup.encode(), isNot(contains('content://source')));
      for (final replace in [false, true]) {
        await target.restoreBackup(backup, replace: replace);
        expect(target.getSettings(downloadFolderSetting)?.value, local);
      }
    });
  }

  test('backup preserves destination notification permission and scheduling',
      () async {
    await source
        .saveSetting(SettingsValue(backgroundNotificationsSettingName, 'true'));
    await source.saveSetting(SettingsValue(backgroundCheckFrequency, '12'));
    final backup = await source.exportBackup();
    expect(backup.sections['settings']!.map((setting) => setting['name']),
        isNot(contains(backgroundNotificationsSettingName)));
    expect(backup.sections['settings']!.map((setting) => setting['name']),
        isNot(contains(backgroundCheckFrequency)));
    await target.saveSetting(SettingsValue(backgroundCheckFrequency, '3'));
    for (final enabled in ['true', 'false']) {
      await target.saveSetting(
          SettingsValue(backgroundNotificationsSettingName, enabled));
      for (final replace in [false, true]) {
        await target.restoreBackup(backup, replace: replace);
        expect(target.getSettings(backgroundNotificationsSettingName)?.value,
            enabled);
        expect(target.getSettings(backgroundCheckFrequency)?.value, '3');
      }
    }
    final data = jsonDecode(backup.encode()) as Map<String, dynamic>;
    expect(
        () => UserBackup.parse(jsonEncode({
              ...data,
              'settings': [
                SettingsValue(backgroundNotificationsSettingName, 'true')
                    .toJson()
              ]
            })),
        throwsFormatException);
  });

  test('invalid version, settings and progress fail before changing data',
      () async {
    final data = jsonDecode((await source.exportBackup()).encode())
        as Map<String, dynamic>;
    expect(() => UserBackup.parse(jsonEncode({...data, 'version': 99})),
        throwsFormatException);
    expect(
        () => UserBackup.parse(jsonEncode({
              ...data,
              'settings': [
                {'name': playerRepeat, 'value': '99'}
              ]
            })),
        throwsFormatException);
    expect(
        () => UserBackup.parse(jsonEncode({
              ...data,
              'progress': [
                {'videoId': id, 'progress': 2}
              ]
            })),
        throwsFormatException);
    expect(target.getAllSettings(), isEmpty);
  });

  test('NewPipe imports deduplicate and replace only subscriptions', () async {
    final row = {
      'service_id': 0,
      'url': 'https://www.youtube.com/channel/$channel',
      'name': 'Example'
    };
    final backup = UserBackup.parse(jsonEncode({
      'subscriptions': [row, row]
    }));
    expect(backup.subscriptionsOnly, isTrue);
    expect(backup.itemCount, 1);
    await target.saveProgress(Progress(0.7, id));
    await target.restoreBackup(backup, replace: true);
    expect((await target.getOfflineSubscriptions()).length, 1);
    expect(target.getVideoProgress(id), 0.7);
    expect(
        () => UserBackup.parse(jsonEncode({
              'subscriptions': [
                {...row, 'url': 'https://evil.example/channel/$channel'}
              ]
            })),
        throwsFormatException);
  });

  test('rejects filters and layouts that would break browsing', () async {
    final data = jsonDecode((await source.exportBackup()).encode())
        as Map<String, dynamic>;
    for (final filter in [
      VideoFilter(value: '['),
      VideoFilter(value: 'not a number')..type = FilterType.length,
    ]) {
      expect(
          () => UserBackup.parse(jsonEncode({
                ...data,
                'filters': [
                  {...filter.toJson(), 'uuid': 'test'}
                ]
              })),
          throwsFormatException);
    }
    expect(
        () => UserBackup.parse(jsonEncode({
              ...data,
              'settings': [
                SettingsValue(appLayoutSettingName, 'home,home').toJson()
              ]
            })),
        throwsFormatException);
  });

  test('local playlist merge preserves both lists of videos and strips streams',
      () async {
    Map<String, dynamic> playlist(String videoId) => {
          'playlistId': 'local:watch-later',
          'title': 'Watch Later',
          'author': '',
          'videoCount': 1,
          'videos': [
            {
              'videoId': videoId,
              'title': 'Saved',
              'authorId': 'UC1234567890123456789012',
              'dashUrl': 'https://secret.example/stream'
            }
          ],
        };
    await source.saveSetting(
        SettingsValue('local-playlists', jsonEncode([playlist(id)])));
    await target.saveSetting(SettingsValue(
        'local-playlists', jsonEncode([playlist('12345678901')])));
    final backup = await source.exportBackup();
    expect(backup.encode(), isNot(contains('secret.example')));
    expect(backup.sections['playlists']!.single['videos'].single['authorId'],
        'UC1234567890123456789012');
    await target.restoreBackup(backup);
    final lists =
        jsonDecode(target.getSettings('local-playlists')!.value) as List;
    expect(lists.single['videoCount'], 2);
  });

  group('local playlist entry identities', () {
    const playlistId = 'local:repeated';
    const firstEntry = '25d60a0b-4b7e-411f-a106-4275a8fb3fec';
    const secondEntry = '2fcb3feb-e1b9-496c-8590-1a432901f28a';
    const thirdEntry = '94653a52-184e-4be8-afae-aee72522605a';
    const otherVideo = '12345678901';

    Playlist playlist(List<Video> videos) => Playlist(
        playlistId: playlistId,
        title: 'Repeated recordings',
        author: '',
        videoCount: videos.length,
        videos: videos);

    Future<void> save(SembastSqfDb db, List<Video> videos) =>
        db.saveSetting(SettingsValue(
            localPlaylistsSetting, jsonEncode([playlist(videos).toJson()])));

    Playlist stored(SembastSqfDb db) => Playlist.fromJson(
        (jsonDecode(db.getSettings(localPlaylistsSetting)!.value) as List)
            .single as Map<String, dynamic>);

    test('backup round-trip preserves distinct IDs for repeated uploads',
        () async {
      await save(source, const [
        Video(videoId: id, indexId: firstEntry, title: 'First copy'),
        Video(videoId: id, indexId: secondEntry, title: 'Second copy'),
      ]);
      final backup = UserBackup.parse((await source.exportBackup()).encode());

      await target.restoreBackup(backup, replace: true);

      expect(stored(target).videos.map((video) => video.indexId),
          [firstEntry, secondEntry]);
      expect(stored(target).videos.map((video) => video.videoId), [id, id]);

      await save(target, const [
        Video(videoId: id, indexId: firstEntry, title: 'Existing first copy'),
        Video(videoId: id, indexId: thirdEntry, title: 'Existing third copy'),
      ]);
      await target.restoreBackup(backup);
      expect(stored(target).videos.map((video) => video.indexId),
          [firstEntry, thirdEntry, secondEntry]);
      expect(stored(target).videos.first.title, 'Existing first copy');

      await target.restoreBackup(backup);
      expect(stored(target).videos.map((video) => video.indexId),
          [firstEntry, thirdEntry, secondEntry]);
    });

    test('legacy duplicate rows merge by multiplicity and retain entry IDs',
        () async {
      final raw = jsonDecode((await source.exportBackup()).encode())
          as Map<String, dynamic>;
      raw['playlists'] = [
        playlist(const [
          Video(videoId: id, title: 'Legacy first copy'),
          Video(videoId: id, indexId: id, title: 'Legacy second copy'),
          Video(videoId: id, indexId: id, title: 'Legacy third copy'),
        ]).toJson()
      ];
      final legacy = jsonEncode(raw);

      await save(target, const [
        Video(videoId: id, indexId: firstEntry, title: 'Existing first copy'),
        Video(videoId: otherVideo, indexId: secondEntry, title: 'Another song'),
        Video(videoId: id, indexId: thirdEntry, title: 'Existing third copy'),
      ]);
      await target.restoreBackup(UserBackup.parse(legacy));
      final merged = stored(target);
      final ids = merged.videos.map((video) => video.indexId).toList();
      expect(merged.videoCount, 4);
      expect(merged.videos.map((video) => video.videoId),
          [id, otherVideo, id, id]);
      expect(ids.take(3), [firstEntry, secondEntry, thirdEntry]);
      expect(ids.last, isNot(anyOf(isNull, isEmpty, id)));
      expect(ids.toSet(), hasLength(4));

      await target.restoreBackup(UserBackup.parse(legacy));
      expect(stored(target).videos.map((video) => video.indexId), ids);

      await source.restoreBackup(UserBackup.parse(legacy), replace: true);
      final adopted = stored(source);
      expect(adopted.videos.map((video) => video.title),
          ['Legacy first copy', 'Legacy second copy', 'Legacy third copy']);
      expect(adopted.videos.map((video) => video.indexId),
          everyElement(isNot(anyOf(isNull, isEmpty, id))));
      expect(
          adopted.videos.map((video) => video.indexId).toSet(), hasLength(3));
      await source.restoreBackup(UserBackup.parse(legacy), replace: true);
      expect(stored(source).videos.map((video) => video.indexId),
          adopted.videos.map((video) => video.indexId));
    });
  });

  test('history deletion also removes saved progress and resume queue',
      () async {
    await source.deleteLocalHistory(id);
    expect(source.getLocalHistory(), isEmpty);
    expect(source.getAllProgress(), isEmpty);
    expect(source.getSettings('playback-session'), isNull);
  });

  test('local playlist merge allows 10000 occurrences and rolls back excess',
      () async {
    String videoId(int index) => index.toString().padLeft(11, '0');
    Future<void> saveList(SembastSqfDb database, Iterable<int> indices) {
      final videos = [
        for (final index in indices) {'videoId': id, 'indexId': videoId(index)}
      ];
      return database.saveSetting(SettingsValue(
          localPlaylistsSetting,
          jsonEncode([
            {
              'playlistId': localWatchLaterId,
              'title': 'Watch Later',
              'author': '',
              'videos': videos,
              'videoCount': videos.length,
            }
          ])));
    }

    await saveList(target, Iterable.generate(9999));
    await saveList(source, [9998, 9999]);
    await target.restoreBackup(await source.exportBackup());
    final before = (await target.exportBackup()).encode();
    final merged = UserBackup.parse(before).sections['playlists']!.single;
    expect(merged['videoCount'], 10000);
    expect((merged['videos'] as List).map((video) => video['indexId']),
        Iterable.generate(10000, videoId));

    await saveList(source, [9999, 10000]);
    await source.saveSetting(SettingsValue(themeModeSettingName, 'dark'));
    final incoming = await source.exportBackup();
    await expectLater(
        target.restoreBackup(incoming),
        throwsA(isA<FormatException>()
            .having((error) => error.message, 'message', contains('10,000'))));
    expect(target.getSettings(themeModeSettingName), isNull);
    expect((await target.exportBackup()).encode(), before);
  });

  test('local playlist backup restores updated dates and legacy unknown dates',
      () async {
    const updated = 1776425400;
    const dates = <String, num?>{
      'dated': updated,
      'legacy': null,
      'negative': -1,
      'out-of-range': 8640000000000,
      'fractional': 1.5,
    };
    await source.saveSetting(SettingsValue(
        localPlaylistsSetting,
        jsonEncode([
          for (final entry in dates.entries)
            {
              'playlistId': 'local:${entry.key}',
              'title': 'Playlist',
              'author': '',
              'videoCount': 0,
              if (entry.value != null) 'updated': entry.value,
            }
        ])));
    final portable = UserBackup.parse((await source.exportBackup()).encode());
    await target.restoreBackup(portable, replace: true);
    final playlists =
        (jsonDecode(target.getSettings(localPlaylistsSetting)!.value) as List)
            .map((row) => Playlist.fromJson(row));
    expect({
      for (final playlist in playlists) playlist.playlistId: playlist.updated
    }, {
      'local:dated': updated,
      'local:legacy': null,
      'local:negative': null,
      'local:out-of-range': null,
      'local:fractional': null,
    });
  });

  test('playlist backup retains long names and safe display metadata',
      () async {
    final title = List.filled(201, 'a').join();
    final playlist = Playlist(
        title: title,
        playlistId: 'local:test',
        author: '',
        videoCount: 1,
        videos: [
          Video(
            videoId: id,
            title: 'Saved',
            author: 'Creator',
            authorId: channel,
            authorUrl: 'https://www.youtube.com/channel/$channel',
            videoThumbnails: [
              ImageObject('high', 'https://example.com/image.jpg', 1280, 720),
              ImageObject('high', 'https://user:password@example.com/image.jpg',
                  1280, 720),
              ImageObject('high', 'file:///private/image.jpg', 1280, 720),
              ImageObject('high', 'https:/missing-host.jpg', 1280, 720),
            ],
          )
        ]);
    await source.saveSetting(
        SettingsValue(localPlaylistsSetting, jsonEncode([playlist.toJson()])));
    final backup = UserBackup.parse((await source.exportBackup()).encode());
    await target.restoreBackup(backup);
    final restored = Playlist.fromJson(
        (jsonDecode(target.getSettings(localPlaylistsSetting)!.value) as List)
            .single);
    expect(restored.title, title);
    final video = restored.videos.single;
    expect(video.author, 'Creator');
    expect(video.authorId, channel);
    expect(video.authorUrl, 'https://www.youtube.com/channel/$channel');
    expect(video.videoThumbnails.single.url, 'https://example.com/image.jpg');
    expect(video.indexId, isNot(anyOf(isNull, isEmpty, id)));
  });

  test('Music playlist export and restore retains sanitized catalog metadata',
      () async {
    final cover =
        ImageObject(null, 'https://lh3.googleusercontent.com/cover', 512, 512);
    final music = MusicMetadata(
        title: 'Catalog song',
        artist: 'Catalog artist',
        album: 'Catalog album',
        thumbnails: [
          cover,
          ImageObject(
              null, 'https://user:music-secret@example.com/cover', 512, 512),
          ImageObject(null, 'file:///private/cover.jpg', 512, 512),
          ImageObject(null, 'https:/missing-host.jpg', 512, 512),
        ]);
    final song = Video(
        videoId: id,
        title: 'Upload title',
        author: 'Upload author',
        lengthSeconds: 180,
        musicMetadata: music);
    const ordinary = Video(videoId: '12345678901', title: 'Ordinary video');
    final playlist = Playlist(
        playlistId: 'local:music',
        title: 'Mixed library',
        author: '',
        videoCount: 2,
        videos: [song, ordinary]);
    await source.saveSetting(SettingsValue(
        localPlaylistsSetting,
        jsonEncode([
          {
            ...playlist.toJson(),
            'videos': [
              {
                ...song.toJson(),
                'versionOrigin': 'manual',
                'dashUrl': 'https://private-stream.invalid/media',
                'musicMetadata': {
                  ...music.toJson(),
                  'accountId': 'private-music-account',
                  'authToken': 'private-music-token',
                },
              },
              ordinary.toJson(),
            ],
          },
        ])));

    final encoded = (await source.exportBackup()).encode();
    await target.restoreBackup(UserBackup.parse(encoded));
    final restored = Playlist.fromJson(
        (jsonDecode(target.getSettings(localPlaylistsSetting)!.value) as List)
            .single);

    final stored =
        jsonDecode(target.getSettings(localPlaylistsSetting)!.value) as List;
    expect(stored.single['videos'].first['versionOrigin'], 'manual');
    final restoredMusic = restored.videos.first.musicMetadata;
    expect(restoredMusic, isNotNull);
    expect(restoredMusic!.toJson(), {
      'title': music.title,
      'artist': music.artist,
      'album': music.album,
      'thumbnails': [cover.toJson()],
    });
    expect(restored.videos.first.lengthSeconds, 180);
    expect(restored.videos.last.musicMetadata, isNull);
    expect(restored.videos.map((video) => video.videoId),
        [song.videoId, ordinary.videoId]);
    for (final private in [
      'music-secret',
      'private-music-account',
      'private-music-token',
      'private-stream',
      'file:///',
      'https:/missing-host',
    ]) {
      expect(encoded, isNot(contains(private)));
    }
  });
}
