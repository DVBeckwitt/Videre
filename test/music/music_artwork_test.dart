import 'dart:ui' as ui;

import 'package:cached_network_image/cached_network_image.dart';
import 'package:clipious/globals.dart';
import 'package:clipious/music/models/music_track.dart';
import 'package:clipious/music/services/music_artwork_cache.dart';
import 'package:clipious/music/views/components/music_catalog_cards.dart';
import 'package:clipious/music/views/components/music_playback_artwork.dart';
import 'package:clipious/network/activity_instance_route.dart';
import 'package:clipious/network/gateway_context.dart';
import 'package:clipious/player/models/backend_playback.dart';
import 'package:clipious/settings/models/db/server.dart';
import 'package:clipious/settings/models/db/settings.dart';
import 'package:clipious/settings/models/instance_activity_preferences.dart';
import 'package:clipious/utils/models/image_object.dart';
import 'package:clipious/utils/invidious_image.dart';
import 'package:clipious/utils/sembast_sqflite_database.dart';
import 'package:clipious/utils/views/components/channel_avatar.dart';
import 'package:clipious/utils/views/components/selected_server.dart';
import 'package:clipious/utils/views/components/thumbnail.dart';
import 'package:clipious/videos/models/video.dart';
import 'package:clipious/videos/views/components/video_thumbnail.dart';
import 'package:file/file.dart';
import 'package:file/memory.dart';
import 'package:flutter/material.dart';
import 'package:flutter_bloc/flutter_bloc.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter_cache_manager/flutter_cache_manager.dart' as cache;
import 'package:flutter_test/flutter_test.dart';

import '../network/fixtures/instance_tls.dart';
import '../support/media_companion_transport.dart';

class _ArtworkCache extends Fake implements cache.BaseCacheManager {
  _ArtworkCache(this.file);

  final File file;
  final requests = <({String url, Map<String, String>? headers})>[];
  final failUrls = <String>{};

  @override
  Stream<cache.FileResponse> getFileStream(String url,
      {String? key,
      Map<String, String>? headers,
      bool withProgress = false}) async* {
    requests.add((url: url, headers: headers));
    if (failUrls.contains(url)) {
      throw cache.HttpExceptionWithStatus(302, 'Unavailable private artwork',
          uri: Uri.parse(url));
    }
    yield cache.FileInfo(file, cache.FileSource.Cache, DateTime.utc(2100), url);
  }
}

class _MusicCache extends Fake implements MusicArtworkCache {
  _MusicCache(this.manager);

  final cache.BaseCacheManager manager;
  final profiles = <String>{};

  @override
  cache.BaseCacheManager catalogManager(String profileId) {
    profiles.add(profileId);
    return manager;
  }
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  const sourceUrl = 'https://lh3.googleusercontent.com/album=w512-h512';
  const server = Server(
      url: 'https://instance.example',
      customHeaders: {'X-Test': 'music-artwork'});
  const boundaryKey = ValueKey('artwork-render');
  late File artwork;
  late cache.BaseCacheManager previousCache;
  late _ArtworkCache imageCache;
  late _MusicCache musicCache;

  setUpAll(() async {
    final recorder = ui.PictureRecorder();
    ui.Canvas(recorder).drawColor(const Color(0xff14b45a), ui.BlendMode.src);
    final picture = recorder.endRecording();
    final image = await picture.toImage(16, 16);
    final bytes = await image.toByteData(format: ui.ImageByteFormat.png);
    artwork = MemoryFileSystem.test().file('album.png')
      ..writeAsBytesSync(bytes!.buffer.asUint8List());
    image.dispose();
    picture.dispose();
    // Avoid creating the plugin-backed default cache in this offline test isolate.
    CachedNetworkImageProvider.defaultCacheManager = _ArtworkCache(artwork);
  });

  setUp(() async {
    db = await SembastSqfDb.createInMemory();
    previousCache = CachedNetworkImageProvider.defaultCacheManager;
    imageCache = _ArtworkCache(artwork);
    musicCache = _MusicCache(imageCache);
    CachedNetworkImageProvider.defaultCacheManager = imageCache;
    PaintingBinding.instance.imageCache.clear();
    PaintingBinding.instance.imageCache.clearLiveImages();
  });

  tearDown(() async {
    CachedNetworkImageProvider.defaultCacheManager = previousCache;
    PaintingBinding.instance.imageCache.clear();
    PaintingBinding.instance.imageCache.clearLiveImages();
    await db.close();
  });

  Widget card() => MusicCatalogCard(
        title: 'Album',
        subtitle: 'Artist',
        thumbnails: [ImageObject(null, sourceUrl, 512, 512)],
        onOpen: () {},
      );

  Widget thumbnail(String url,
          {bool useInvidiousProxy = false, bool musicArtwork = false}) =>
      SizedBox.square(
        dimension: 56,
        child: Thumbnail(
          musicArtwork: musicArtwork,
          images: [ImageObject(null, url, 512, 512)],
          decoration: const BoxDecoration(),
          useInvidiousProxy: useInvidiousProxy,
        ),
      );

  Future<void> pumpArtwork(WidgetTester tester) async {
    for (var attempt = 0; attempt < 20; attempt++) {
      await tester.runAsync(
          () => Future<void>.delayed(const Duration(milliseconds: 10)));
      await tester.pump(const Duration(milliseconds: 50));
    }
    expect(tester.takeException(), isNull);
  }

  Future<void> show(WidgetTester tester, Widget child) async {
    await tester.pumpWidget(RepositoryProvider<MusicArtworkCache>.value(
        value: musicCache,
        child: MaterialApp(
          home: Scaffold(
            body: RepaintBoundary(
              key: boundaryKey,
              child: SizedBox(
                width: 400,
                height: 400,
                child: Align(alignment: Alignment.topLeft, child: child),
              ),
            ),
          ),
        )));
    await pumpArtwork(tester);
  }

  Future<void> expectArtworkPixels(WidgetTester tester) async {
    final bounds = tester.getRect(find.byType(Thumbnail));
    expect(bounds.width, greaterThan(0));
    expect(bounds.height, greaterThan(0));
    final boundary =
        tester.renderObject<RenderRepaintBoundary>(find.byKey(boundaryKey));
    final offset = bounds.topLeft - boundary.localToGlobal(Offset.zero);
    final pixels = await tester.runAsync(() async {
      final image = await boundary.toImage(pixelRatio: 1);
      final bytes = await image.toByteData(format: ui.ImageByteFormat.rawRgba);
      final colors = <List<int>>[];
      for (final fraction in [0.2, 0.5, 0.8]) {
        final x = (offset.dx + bounds.width * fraction).floor();
        final y = (offset.dy + bounds.height * fraction).floor();
        final index = (y * image.width + x) * 4;
        colors.add(
            List.generate(4, (channel) => bytes!.getUint8(index + channel)));
      }
      image.dispose();
      return colors;
    });
    expect(pixels, everyElement([20, 180, 90, 255]));
    expect(find.byType(CircularProgressIndicator), findsNothing);
    expect(find.byIcon(Icons.error_outline), findsNothing);
  }

  Widget avatar(List<ImageObject>? images, {String name = 'DVBeckwitt'}) =>
      MediaQuery(
        data: const MediaQueryData(devicePixelRatio: 1),
        child: ChannelAvatar(name: name, images: images, size: 56),
      );

  List<ImageObject> avatarImages() => [
        ImageObject(null, 'https://yt3.ggpht.com/channel=s88', 88, 88),
        ImageObject(null, 'https://yt3.ggpht.com/channel=s176', 176, 176),
        ImageObject(null, 'https://yt3.ggpht.com/channel=s900', 900, 900),
      ];

  Future<void> selectServer(WidgetTester tester) async {
    await tester.runAsync(() async {
      await db.upsertServer(server);
      await db.useServer(server);
    });
  }

  void expectAvatarInitial() {
    expect(find.text('D'), findsOneWidget);
    expect(find.byIcon(Icons.error_outline), findsNothing);
    expect(find.byType(CircularProgressIndicator), findsNothing);
  }

  testWidgets(
      'Music and Video can load the same instance image into separate caches',
      (tester) async {
    await selectServer(tester);
    final ordinaryCache = _ArtworkCache(artwork);
    CachedNetworkImageProvider.defaultCacheManager = ordinaryCache;
    await show(
        tester,
        Row(children: [
          thumbnail(sourceUrl, useInvidiousProxy: true, musicArtwork: true),
          thumbnail(sourceUrl, useInvidiousProxy: true),
        ]));
    final widgets =
        tester.widgetList<CachedNetworkImage>(find.byType(CachedNetworkImage));
    final music =
        widgets.singleWhere((image) => image.cacheManager == imageCache);
    final video = widgets.singleWhere((image) => image.cacheManager == null);
    const url = 'https://instance.example/ggpht/album=w512-h512';
    expect(music.imageUrl, url);
    expect(video.imageUrl, url);
    final owner = await tester.runAsync(db.getCurrentlySelectedServer);
    expect(video.cacheKey, invidiousImageCacheKey(url, owner!));
    expect(music.cacheKey, 'music-artwork:${video.cacheKey}');
    expect(music.memCacheWidth, video.memCacheWidth);
    expect(music.memCacheHeight, video.memCacheHeight);
    expect(imageCache.requests.single.url, ordinaryCache.requests.single.url);
    expect(imageCache.requests.single.headers,
        ordinaryCache.requests.single.headers);
    expect(imageCache.requests.single.headers,
        containsPair('X-Test', 'music-artwork'));
    expect(musicCache.profiles, {db.profileId});
    await tester.pumpWidget(const SizedBox.shrink());
  });

  testWidgets(
      'DeArrow replacement falls back to instance artwork when thumbnails are off',
      (tester) async {
    const replacement =
        'https://dearrow-thumb.ajay.app/api/v1/getThumbnail?videoID=stockSong01';
    const original = 'https://instance.example/vi/stockSong01/preferred.jpg';
    await selectServer(tester);
    await tester.runAsync(() => db.saveSettings([
          SettingsValue(dearrowSettingName, 'true'),
          SettingsValue(dearrowThumbnailsSettingName, 'true'),
        ]));
    final view = SizedBox(
      width: 200,
      child: VideoThumbnailView(
        videoId: 'stockSong01',
        deArrowThumbnail: replacement,
        images: [ImageObject(null, original, 512, 288)],
      ),
    );
    await show(tester, view);
    expect(imageCache.requests.single.url, replacement);
    expect(imageCache.requests.single.headers, isNull);

    await tester.runAsync(() =>
        db.saveSetting(SettingsValue(dearrowThumbnailsSettingName, 'false')));
    await show(tester, const SizedBox.shrink());
    await show(tester, view);
    expect(imageCache.requests.map((request) => request.url),
        [replacement, original]);
    await tester.pumpWidget(const SizedBox.shrink());
  });

  testWidgets(
      'public Music artwork uses its profile cache and a stale scope cannot request it',
      (tester) async {
    const url = 'https://art.example/picture.png';
    await selectServer(tester);
    final first = db.profileId;
    await show(tester, thumbnail(url, musicArtwork: true));
    final original =
        tester.widget<CachedNetworkImage>(find.byType(CachedNetworkImage));
    expect(original.imageUrl, url);
    expect(original.httpHeaders, isNull);
    await tester.pumpWidget(const SizedBox.shrink());
    await tester.runAsync(() async {
      final other = await db.createProfile('Other');
      await db.useProfile(other.id);
      final selected = server.copyWith(profileId: other.id);
      await db.upsertServer(selected);
      await db.useServer(selected);
    });
    await show(tester, thumbnail(url, musicArtwork: true));
    final other =
        tester.widget<CachedNetworkImage>(find.byType(CachedNetworkImage));
    expect(other.imageUrl, url);
    expect(other.cacheKey, isNot(original.cacheKey));
    expect(imageCache.requests, hasLength(2));
    expect(musicCache.profiles, {first, db.profileId});
    await show(tester,
        ServerScope(server: server, child: thumbnail(url, musicArtwork: true)));
    expect(find.byType(CachedNetworkImage), findsNothing);
    expect(imageCache.requests, hasLength(2));
    await tester.pumpWidget(const SizedBox.shrink());
  });

  testWidgets('channel avatar paints its private image instead of the initial',
      (tester) async {
    await selectServer(tester);
    try {
      await show(tester, avatar(avatarImages()));
      expect(imageCache.requests, hasLength(1));
      expect(imageCache.requests.single.url,
          'https://instance.example/ggpht/channel=s88');
      expect(imageCache.requests.single.headers,
          containsPair('X-Test', 'music-artwork'));
      expect(find.text('D'), findsNothing);
      await expectArtworkPixels(tester);
    } finally {
      await tester.pumpWidget(const SizedBox.shrink());
    }
  });

  testWidgets('watch avatar uses its approved ChocolateMoo companion',
      (tester) async {
    mockMediaCompanionTransport();
    await selectServer(tester);
    const companion = 'https://eu.yt-comp1.chocolatemoo53.com';
    const path = '/ggpht/ytc/channel=s88-c-k-c0x00ffffff-no-rj';
    const url = '$companion$path';
    const owner = Server(
      url: 'https://eu.yt.chocolatemoo53.com',
      id: 'video-account',
      customHeaders: {'X-Test': 'watch-secret'},
    );
    await tester.runAsync(() async {
      await db.upsertServer(owner);
      await db.useServer(owner);
    });
    final playing =
        Video(videoId: 'public', playbackConnection: BackendPlayback(owner));
    await tester.runAsync(() => db.useServer(server));
    imageCache.failUrls.add('${owner.url}$path');
    WatchArtworkScope watch() => WatchArtworkScope(
          video: playing,
          child: avatar([ImageObject(null, url, 88, 88)]),
        );
    await show(tester, watch());
    expectAvatarInitial();
    expect(imageCache.requests.single.url, '${owner.url}$path');

    await tester.runAsync(
        () => db.setMediaCompanionOrigins(owner, {companion}, enabled: true));
    await show(tester, watch());
    expect(imageCache.requests.last.url, url);
    expect(imageCache.requests.last.headers, {instanceOriginHeader: companion});
    expect(imageCache.requests, hasLength(2));
    expect(find.text('D'), findsNothing);
    await expectArtworkPixels(tester);

    await tester.runAsync(
        () => db.setMediaCompanionOrigins(owner, {companion}, enabled: false));
    await show(tester, watch());
    expectAvatarInitial();
    expect(imageCache.requests.where((request) => request.url == url),
        hasLength(1));
  });

  testWidgets('mounted pinned Watch uses the latest companion approval',
      (tester) async {
    mockMediaCompanionTransport();
    await selectServer(tester);
    const companion = 'https://eu.yt-comp1.chocolatemoo53.com';
    const path = '/ggpht/ytc/channel=s88';
    const url = '$companion$path';
    const pinned = Server(
      url: 'https://eu.yt.chocolatemoo53.com',
      id: 'pinned-video',
      customHeaders: {'X-Test': 'only-frontend'},
    );
    final activity = (await tester.runAsync(() async {
      await db.upsertServer(pinned);
      await InstanceActivityPreferences.save(
        db,
        InstanceActivity.video,
        InstanceActivityPreference(
            primaryChoice: InstanceActivityPreferences.choiceId(pinned)),
      );
      return ActivityInstanceRoute.resolve(
        db,
        InstanceActivity.video,
        publicContent: true,
      );
    }))!;
    final connection =
        BackendPlayback(activity.primary, activityRoute: activity);
    expect(activity.primary.inUse, isFalse);
    expect(connection.isAdmitted(db), isTrue);
    imageCache.failUrls.add('${pinned.url}$path');
    await show(
      tester,
      WatchArtworkScope(
        video: Video(videoId: 'public', playbackConnection: connection),
        child: avatar([ImageObject(null, url, 88, 88)]),
      ),
    );
    expectAvatarInitial();
    expect(imageCache.requests.single.url, '${pinned.url}$path');

    await tester.runAsync(
        () => db.setMediaCompanionOrigins(pinned, {companion}, enabled: true));
    // Leave the Watch page and its captured playback route mounted.
    await pumpArtwork(tester);
    expect(connection.isAdmitted(db), isFalse);
    expect(imageCache.requests, hasLength(2));
    expect(imageCache.requests.last.url, url);
    expect(imageCache.requests.last.headers, {instanceOriginHeader: companion});
    await expectArtworkPixels(tester);

    await tester.runAsync(
        () => db.setMediaCompanionOrigins(pinned, {companion}, enabled: false));
    await pumpArtwork(tester);
    expectAvatarInitial();
    expect(imageCache.requests.where((request) => request.url == url),
        hasLength(1));
  });

  testWidgets('channel avatar tries another private size after a failed image',
      (tester) async {
    await selectServer(tester);
    imageCache.failUrls.add('https://instance.example/ggpht/channel=s88');
    try {
      await show(tester, avatar(avatarImages()));
      expect(imageCache.requests.map((request) => request.url), [
        'https://instance.example/ggpht/channel=s88',
        'https://instance.example/ggpht/channel=s900',
      ]);
      expect(imageCache.requests.map((request) => request.headers),
          everyElement(containsPair('X-Test', 'music-artwork')));
      expect(find.text('D'), findsNothing);
      await expectArtworkPixels(tester);
    } finally {
      await tester.pumpWidget(const SizedBox.shrink());
    }
  });

  testWidgets('exhausted channel avatars retain their initial without a loop',
      (tester) async {
    await selectServer(tester);
    imageCache.failUrls.addAll([
      'https://instance.example/ggpht/channel=s88',
      'https://instance.example/ggpht/channel=s176',
      'https://instance.example/ggpht/channel=s900',
    ]);
    try {
      await show(tester, avatar(avatarImages()));
      expectAvatarInitial();
      expect(imageCache.requests.map((request) => request.url), [
        'https://instance.example/ggpht/channel=s88',
        'https://instance.example/ggpht/channel=s900',
        'https://instance.example/ggpht/channel=s176',
      ]);
      await show(tester, avatar(avatarImages()));
      expectAvatarInitial();
      expect(imageCache.requests, hasLength(3));
    } finally {
      await tester.pumpWidget(const SizedBox.shrink());
    }
  });

  for (final source in ['missing', 'blank', 'unsupported']) {
    testWidgets('$source channel artwork uses an initial without a request',
        (tester) async {
      await selectServer(tester);
      try {
        await show(
            tester,
            avatar(switch (source) {
              'missing' => null,
              'blank' => [ImageObject(null, '  ', 0, 0)],
              _ => [
                  ImageObject(
                      null, 'https://s.ytimg.com/yts/img/channel.png', 512, 512)
                ]
            }));
        expectAvatarInitial();
        expect(imageCache.requests, isEmpty);
        if (source != 'unsupported') {
          expect(find.byType(SelectedServerBuilder), findsNothing);
        }
      } finally {
        await tester.pumpWidget(const SizedBox.shrink());
      }
    });
  }

  testWidgets(
      'remounting a failed channel avatar can recover its private image',
      (tester) async {
    await selectServer(tester);
    const url = 'https://instance.example/ggpht/channel=s88';
    imageCache.failUrls.add(url);
    try {
      await show(tester, avatar([avatarImages().first]));
      expectAvatarInitial();
      expect(imageCache.requests, hasLength(1));
      await tester.pumpWidget(const SizedBox.shrink());
      imageCache.failUrls.clear();

      await show(tester, avatar([avatarImages().first]));
      expect(imageCache.requests.map((request) => request.url), [url, url]);
      expect(find.text('D'), findsNothing);
      await expectArtworkPixels(tester);
    } finally {
      await tester.pumpWidget(const SizedBox.shrink());
    }
  });

  for (final (name, build) in <(String, Widget Function())>[
    (
      'shelf',
      () => MusicCatalogShelf(itemCount: 1, itemBuilder: (_, __) => card())
    ),
    (
      'grid',
      () => MusicCatalogGrid(itemCount: 1, itemBuilder: (_, __) => card())
    ),
    ('fixed artwork', () => thumbnail(sourceUrl, useInvidiousProxy: true)),
  ]) {
    for (final selectedServer in [false, true]) {
      testWidgets(
          '$name routes Music artwork with selectedServer=$selectedServer',
          (tester) async {
        if (selectedServer) {
          await tester.runAsync(() async {
            await db.upsertServer(server);
            await db.useServer(server);
          });
        }
        try {
          await show(tester, build());
          if (selectedServer) {
            expect(imageCache.requests, hasLength(1));
            expect(imageCache.requests.single.url,
                'https://instance.example/ggpht/album=w512-h512');
            expect(imageCache.requests.single.headers,
                containsPair('X-Test', 'music-artwork'));
            await expectArtworkPixels(tester);
          } else {
            expect(imageCache.requests, isEmpty);
          }
        } finally {
          await tester.pumpWidget(const SizedBox.shrink());
        }
      });
    }
  }

  testWidgets('selected backend proxies artwork and supplies its headers',
      (tester) async {
    await tester.runAsync(() async {
      await db.upsertServer(server);
      await db.useServer(server);
    });
    try {
      await show(tester, thumbnail(sourceUrl, useInvidiousProxy: true));
      expect(imageCache.requests, hasLength(1));
      expect(imageCache.requests.single.url,
          'https://instance.example/ggpht/album=w512-h512');
      expect(imageCache.requests.single.headers,
          containsPair('X-Test', 'music-artwork'));
      await expectArtworkPixels(tester);
    } finally {
      await tester.pumpWidget(const SizedBox.shrink());
    }
  });

  for (final artist in [true, false]) {
    testWidgets(
        'Music catalog images stay on the instance with external metadata (artist: $artist)',
        (tester) async {
      await selectServer(tester);
      final images = [
        ImageObject(
            'maxres',
            'https://dearrow-thumb.ajay.app/api/v1/getThumbnail?videoID=stockSong01',
            100,
            100),
        ImageObject(null, sourceUrl, 16, 16),
      ];
      try {
        await show(
            tester,
            SizedBox(
                width: 128,
                child: MusicCatalogCard(
                    title: artist ? 'Artist' : 'Collection',
                    artist: artist,
                    thumbnails: images,
                    onOpen: () {})));
        expect(imageCache.requests.map((r) => r.url),
            ['https://instance.example/ggpht/album=w512-h512']);
      } finally {
        await tester.pumpWidget(const SizedBox.shrink());
      }
    });
  }

  testWidgets(
      'unavailable catalog cover and Art Track still fall through to the same video',
      (tester) async {
    await selectServer(tester);
    const id = 'stockSong01';
    const catalog = 'https://instance.example/ggpht/album=w512-h512';
    const high = 'https://instance.example/vi/$id/maxresdefault.jpg';
    const low = 'https://instance.example/vi/$id/2.jpg';
    imageCache.failUrls.addAll([catalog, high]);
    try {
      await show(
          tester,
          SizedBox(
              width: 160,
              child: MusicCatalogCard(
                  title: 'Song',
                  onOpen: () {},
                  song: MusicTrack(
                      videoId: id,
                      title: 'Song',
                      isArtTrack: true,
                      thumbnails: [
                        ImageObject(null, sourceUrl, 32, 32)
                      ],
                      videoThumbnails: [
                        ImageObject(null, '/vi/$id/2.jpg', 120, 90),
                        ImageObject(
                            null, '/vi/$id/maxresdefault.jpg', 1280, 720),
                      ]))));
      expect(imageCache.requests.map((request) => request.url),
          [catalog, high, low]);
      expect(imageCache.requests.map((request) => request.headers),
          everyElement(containsPair('X-Test', 'music-artwork')));
      await expectArtworkPixels(tester);
    } finally {
      await tester.pumpWidget(const SizedBox.shrink());
    }
  });

  testWidgets(
      'Music player keeps a working song thumbnail after fresh artwork fails',
      (tester) async {
    await selectServer(tester);
    const id = 'artwork0001';
    const detail = '/vi/$id/maxresdefault.jpg';
    const card = '/vi/$id/mqdefault.jpg';
    final queued = MusicTrack(
        videoId: id,
        title: 'Song',
        artists: const ['Performer'],
        isListed: true,
        videoThumbnails: [ImageObject('medium', card, 320, 180)]).toVideo();
    final song = Video(
            videoId: id,
            videoThumbnails: [ImageObject('maxres', detail, 1280, 720)])
        .preservingMusicMetadataFrom(queued);
    imageCache.failUrls.add('${server.url}$detail');
    await show(
        tester,
        SizedBox.square(
            dimension: 420,
            child:
                MusicPlaybackArtwork(video: song, music: song.musicMetadata)));
    expect(imageCache.requests.map((r) => r.url),
        ['${server.url}$detail', '${server.url}$card']);
    await expectArtworkPixels(tester);
    expect(find.byIcon(Icons.music_note), findsNothing);
    final replacement =
        const MusicTrack(videoId: 'otherSong01', title: 'Other song').toVideo();
    await show(
        tester,
        MusicPlaybackArtwork(
            video: replacement, music: replacement.musicMetadata));
    expect(find.byIcon(Icons.music_note), findsOneWidget);
    expect(imageCache.requests, hasLength(2));
    await tester.pumpWidget(const SizedBox.shrink());
  });

  testWidgets(
      'a replay with only a missing full-size still tries the same upload',
      (tester) async {
    await selectServer(tester);
    const id = 'artwork0002';
    const detail = '/vi/$id/maxresdefault.jpg';
    final song = Video(videoId: id, videoThumbnails: [
      ImageObject('maxres', '$detail?expired=1', 1280, 720),
      ImageObject('medium', '/vi/otherSong01/mqdefault.jpg', 320, 180)
    ]);
    imageCache.failUrls.add('${server.url}$detail');
    await show(
        tester,
        SizedBox.square(
            dimension: 420,
            child:
                MusicPlaybackArtwork(video: song, music: song.musicMetadata)));
    expect(imageCache.requests.map((r) => r.url),
        ['${server.url}$detail', '${server.url}/vi/$id/hqdefault.jpg']);
    await expectArtworkPixels(tester);
    expect(find.byIcon(Icons.music_note), findsNothing);
    await tester.pumpWidget(const SizedBox.shrink());
  });

  testWidgets('video cards prefer catalog art and retain the video fallback',
      (tester) async {
    const videoUrl = 'https://i.ytimg.com/vi/song/hqdefault.jpg';
    await tester.runAsync(() async {
      await db.upsertServer(server);
      await db.useServer(server);
    });
    try {
      await show(
          tester,
          VideoThumbnailView(
            videoId: 'song',
            thumbnails: const [videoUrl],
            images: [ImageObject(null, videoUrl, 480, 360)],
            musicThumbnails: [ImageObject(null, sourceUrl, 512, 512)],
          ));
      expect(imageCache.requests, hasLength(1));
      expect(imageCache.requests.single.url,
          'https://instance.example/ggpht/album=w512-h512');
      expect(imageCache.requests.single.headers,
          containsPair('X-Test', 'music-artwork'));
      await expectArtworkPixels(tester);

      await show(
          tester,
          VideoThumbnailView(
            videoId: 'song',
            thumbnails: const [videoUrl],
            images: [ImageObject(null, videoUrl, 480, 360)],
            musicThumbnails: const [],
          ));
      expect(imageCache.requests, hasLength(2));
      expect(imageCache.requests.last.url,
          'https://instance.example/vi/song/hqdefault.jpg');
      expect(imageCache.requests.last.headers,
          containsPair('X-Test', 'music-artwork'));
      await expectArtworkPixels(tester);
    } finally {
      await tester.pumpWidget(const SizedBox.shrink());
    }
  });

  testWidgets('video posters survive blocked and failed catalog artwork',
      (tester) async {
    const poster = '/vi/song/hqdefault.jpg';
    const album = 'https://instance.example/ggpht/album=w512-h512';
    await tester.runAsync(() async {
      await db.upsertServer(server);
      await db.useServer(server);
    });
    imageCache.failUrls.add(album);
    await show(
        tester,
        VideoThumbnailView(
          videoId: 'song',
          musicThumbnails: [
            ImageObject(null, 'https://images.example/cover.jpg', 400, 400),
            ImageObject(null, sourceUrl, 512, 512),
          ],
          images: [ImageObject(null, poster, 1280, 720)],
        ));
    expect(
        imageCache.requests.map((r) => r.url), [album, '${server.url}$poster']);
    await expectArtworkPixels(tester);
    await tester.pumpWidget(const SizedBox.shrink());
  });

  testWidgets('failed artwork retries when this instance gains trust',
      (tester) async {
    const poster = '/vi/song/hqdefault.jpg';
    final url = '${server.url}$poster';
    await tester.runAsync(() async {
      await db.upsertServer(server);
      await db.useServer(server);
    });
    imageCache.failUrls.add(url);
    await show(tester, thumbnail(poster, useInvidiousProxy: true));
    expect(find.byIcon(Icons.error_outline), findsOneWidget);
    imageCache.failUrls.clear();
    await trustFixtureOrigin(Uri.parse('${server.url}:8443'));
    await tester.pump();
    expect(imageCache.requests, hasLength(1));
    await trustFixtureOrigin(Uri.parse(server.url));
    await pumpArtwork(tester);
    expect(imageCache.requests.map((r) => r.url), [url, url]);
    await expectArtworkPixels(tester);
    await tester.pumpWidget(const SizedBox.shrink());
  });

  testWidgets('unsupported Google artwork skips to a proxied image candidate',
      (tester) async {
    await tester.runAsync(() async {
      await db.upsertServer(server);
      await db.useServer(server);
    });
    try {
      await show(
          tester,
          MusicCatalogShelf(
            itemCount: 1,
            itemBuilder: (_, __) => MusicCatalogCard(
              title: 'Saved song',
              subtitle: 'Artist',
              thumbnails: [
                ImageObject(
                    null,
                    'https://i.ytimg.com/an_webp/song/mqdefault_6s.webp',
                    512,
                    512),
                ImageObject(null, sourceUrl, 512, 512),
              ],
              onOpen: () {},
            ),
          ));
      expect(imageCache.requests, hasLength(1));
      expect(imageCache.requests.single.url,
          'https://instance.example/ggpht/album=w512-h512');
      await expectArtworkPixels(tester);
    } finally {
      await tester.pumpWidget(const SizedBox.shrink());
    }
  });

  testWidgets('unsupported Google artwork fails without a direct cache request',
      (tester) async {
    await tester.runAsync(() async {
      await db.upsertServer(server);
      await db.useServer(server);
    });
    try {
      await show(
          tester,
          thumbnail('https://s.ytimg.com/yts/img/cover.png',
              useInvidiousProxy: true));
      expect(imageCache.requests, isEmpty);
      expect(find.byIcon(Icons.error_outline), findsOneWidget);
      expect(find.byType(CircularProgressIndicator), findsNothing);
    } finally {
      await tester.pumpWidget(const SizedBox.shrink());
    }
  });

  testWidgets('independent provider opt-out cannot fetch Google artwork',
      (tester) async {
    try {
      await show(tester, thumbnail(sourceUrl));
      expect(imageCache.requests, isEmpty);
      expect(find.byIcon(Icons.error_outline), findsOneWidget);
      expect(find.byType(CircularProgressIndicator), findsNothing);
    } finally {
      await tester.pumpWidget(const SizedBox.shrink());
    }
  });

  testWidgets(
      'relative artwork without a server fails without requesting a URL',
      (tester) async {
    try {
      await show(tester, thumbnail('/ggpht/album=w512-h512'));
      expect(imageCache.requests, isEmpty);
      expect(find.byIcon(Icons.error_outline), findsOneWidget);
      expect(find.byType(CircularProgressIndicator), findsNothing);
    } finally {
      await tester.pumpWidget(const SizedBox.shrink());
    }
  });
}
