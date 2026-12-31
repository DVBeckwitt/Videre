import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:clipious/downloads/models/download_formats.dart';
import 'package:clipious/downloads/models/download_host_approval.dart';
import 'package:clipious/downloads/models/downloaded_video.dart';
import 'package:clipious/downloads/models/download_playback_provenance.dart';
import 'package:clipious/downloads/models/music_download_format.dart';
import 'package:clipious/downloads/models/music_offline_policy.dart';
import 'package:clipious/downloads/services/download_mux.dart';
import 'package:clipious/downloads/services/download_space.dart';
import 'package:clipious/downloads/states/download_manager.dart';
import 'package:clipious/downloads/services/download_rename.dart';
import 'package:clipious/downloads/services/download_storage.dart';
import 'package:clipious/globals.dart';
import 'package:clipious/music/services/cached_music.dart';
import 'package:clipious/music/services/music_prefetch_network_policy.dart';
import 'package:clipious/network/network_proxy.dart';
import 'package:clipious/downloads/services/download_stop_pending.dart';
import 'package:clipious/network/connectivity.dart';
import 'package:clipious/network/gateway_session_bridge.dart';
import 'package:clipious/network/gateway_http_client.dart';
import 'package:clipious/network/nerdvpn_access.dart';
import 'package:clipious/network/socks_proxy.dart';
import 'package:clipious/player/states/player.dart';
import 'package:clipious/player/models/backend_playback.dart';
import 'package:clipious/player/models/playback_instance_fallback.dart';
import 'package:clipious/playlists/models/playlist.dart';
import 'package:clipious/service.dart';
import 'package:clipious/settings/models/backend_selector.dart';
import 'package:clipious/settings/models/db/server.dart';
import 'package:clipious/settings/models/db/settings.dart';
import 'package:clipious/settings/models/instance_activity_preferences.dart';
import 'package:clipious/settings/models/errors/invidious_service_error.dart';
import 'package:clipious/settings/services/media_companion_downloads.dart';
import 'package:clipious/settings/states/settings.dart';
import 'package:clipious/utils/sembast_sqflite_database.dart';
import 'package:clipious/utils/models/image_object.dart';
import 'package:clipious/videos/models/adaptive_format.dart';
import 'package:clipious/videos/models/caption.dart';
import 'package:clipious/videos/models/format_stream.dart';
import 'package:clipious/videos/models/db/dearrow_cache.dart';
import 'package:clipious/videos/models/video.dart';
import 'package:clipious/videos/models/video_chapter.dart';
import 'package:clipious/videos/models/music_metadata.dart';
import 'package:clipious/videos/models/sponsor_segment.dart';
import 'package:clipious/videos/models/sponsor_segment_types.dart';
import 'package:clipious/videos/states/video.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:flutter/services.dart';
import 'package:flutter/foundation.dart';
import 'package:dio/dio.dart';
import 'package:downloadsfolder/downloadsfolder_platform_interface.dart';
import 'package:crypto/crypto.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:path/path.dart' as p;
import 'package:sembast/sembast.dart';
import 'package:sembast/sembast_io.dart' show databaseFactoryIo;

import '../support/fake_linux_network_manager.dart';
import '../support/media_companion_transport.dart';

class _Player extends Fake implements PlayerCubit {
  final playback = <List<DownloadedVideo>>[];

  @override
  Future<void> playOfflineVideos(List<DownloadedVideo> videos,
          {int startIndex = 0,
          bool fromMusic = false,
          bool songTap = false}) async =>
      playback.add(videos);
}

class _TestDownloadFolder extends DownloadsfolderPlatform {
  final Directory directory;
  _TestDownloadFolder(this.directory);

  @override
  Future<bool> copyFileIntoDownloadFolder(String filePath, String fileName,
      {File? file, String? desiredExtension}) async {
    await File(filePath).copy(p.join(directory.path, fileName));
    return true;
  }
}

class _Settings extends Fake implements SettingsCubit {
  @override
  SettingsState get state => SettingsState.init();

  @override
  Stream<SettingsState> get stream => const Stream.empty();
}

class _DownloadTestBinding extends AutomatedTestWidgetsFlutterBinding {
  @override
  bool get overrideHttpClient => false;
}

class _DirectHttpOverrides extends HttpOverrides {}

class _ArtworkDeadline implements Timer {
  _ArtworkDeadline(this.remaining, this.onTimeout);
  Duration remaining;
  final void Function() onTimeout;

  @override
  bool isActive = true;
  @override
  int tick = 0;
  @override
  void cancel() => isActive = false;

  void elapse(Duration elapsed) {
    if (!isActive) return;
    remaining -= elapsed;
    if (remaining > Duration.zero) return;
    isActive = false;
    tick++;
    onTimeout();
  }
}

/// Route this test's one public HTTPS media origin to its loopback fixture.
class _FixtureMediaClient extends GatewayHttpClient {
  final HttpClient client;
  final int port;

  _FixtureMediaClient(this.client, this.port) : super(client);

  @override
  Future<HttpClientRequest> openUrl(String method, Uri url) {
    if (url.origin != 'https://watch.example') {
      throw StateError('Unexpected download destination');
    }
    return client.openUrl(
        method, url.replace(scheme: 'http', host: '127.0.0.1', port: port));
  }
}

class _DownloadService extends Service {
  final Future<Video> Function(String) fetch;
  final void Function(Server?)? onServer;
  final void Function(String?)? onRetryAfter;
  final Future<String> Function(String, Caption, Server)? captions;
  final Future<List<SponsorSegment>> Function(String, List<SponsorSegmentType>)?
      sponsors;

  _DownloadService(this.fetch,
      {this.onServer,
      this.onRetryAfter,
      this.sponsors,
      this.captions,
      super.httpClient});

  @override
  Duration? retryAfterDelay(String? header) {
    onRetryAfter?.call(header);
    return super.retryAfterDelay(header);
  }

  @override
  Future<Video> getDownloadVideo(String videoId,
      {required BackendPlayback route, required void Function() checkCurrent}) {
    checkCurrent();
    onServer?.call(route.server);
    return fetch(videoId);
  }

  @override
  Future<String> getPlaybackCaptions(String videoId, Caption caption,
          {required Server server}) =>
      captions!(videoId, caption, server);

  @override
  Future<Video> getVideo(String videoId,
      {Server? serverOverride,
      void Function(BackendPlayback request)? onBackendRequest,
      VideoLoadObserver? loadObserver}) {
    onServer?.call(serverOverride);
    return fetch(videoId);
  }

  @override
  Future<Video> getMusicVideo(String videoId,
          {Server? serverOverride,
          void Function(BackendPlayback request)? onBackendRequest,
          VideoLoadObserver? loadObserver}) =>
      getVideo(videoId,
          serverOverride: serverOverride,
          onBackendRequest: onBackendRequest,
          loadObserver: loadObserver);

  @override
  Future<List<SponsorSegment>> getSponsorSegments(
          String videoId, List<SponsorSegmentType> categories) =>
      sponsors?.call(videoId, categories) ?? Future.value([]);

  @override
  Future<List<SponsorSegment>> fetchSponsorSegments(
          String videoId, List<SponsorSegmentType> categories) =>
      sponsors?.call(videoId, categories) ?? Future.value([]);
}

class _VideoCubit extends VideoCubit {
  _VideoCubit(DownloadManagerCubit manager)
      : super(
            VideoState(
                videoId: 'abcdefghijk',
                isLoggedIn: false,
                video: Video(videoId: 'abcdefghijk')),
            manager,
            _Player(),
            _Settings());

  @override
  Future<void> onReady() async => getDownloadStatus();
}

class _AndroidDownloadStorage extends DownloadStorage {
  @override
  bool get supportsSharedMusic => true;
}

/// Exercises the manager's profile and availability wiring with real files.
class _PrivateMusicProbeStorage extends _AndroidDownloadStorage {
  @override
  Future<List<MusicFileProbe>> probeMusicFiles(
      String profileId, Iterable<DownloadedVideo> downloads,
      {bool includeFileDates = false}) async {
    final probes = <MusicFileProbe>[];
    for (final download in downloads) {
      if (download.profileId != profileId ||
          !download.audioOnly ||
          !download.downloadComplete ||
          download.downloadFailed ||
          download.storageFailed ||
          download.authenticationRequired) {
        continue;
      }
      final file = File(await download.effectivePath);
      if (!await file.exists()) continue;
      final bytes = await file.readAsBytes();
      if (bytes.isEmpty) continue;
      probes.add((
        download: download,
        uri: file.uri.toString(),
        identity: sha256.convert(bytes).toString(),
        byteLength: bytes.length,
        dateAdded: null,
        dateModified: null,
      ));
    }
    return probes;
  }
}

void main() {
  _DownloadTestBinding();
  const pathProvider = MethodChannel('plugins.flutter.io/path_provider');
  const storageChannel = MethodChannel('videre/download_storage');
  const folder = 'content://documents/tree/primary%3AVidere';
  const document = '$folder/document/primary%3AVidere%2Fvideo.webm';
  final messenger =
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
  late Service originalService;
  late DownloadManagerCubit manager;
  late Directory documentsDirectory;
  HttpServer? mediaServer;
  const video = DownloadedVideo(
      videoId: 'abcdefghijk',
      title: 'A video',
      lengthSeconds: 12,
      quality: '720p');

  test('malformed download IDs cannot delete files outside the download folder',
      () async {
    await manager.addDownloads([]);
    final sentinel = File('${documentsDirectory.path}/outside.webm');
    await sentinel.writeAsString('preserve');
    final malicious = video.copyWith(videoId: '../outside', audioOnly: true);
    await expectLater(
        manager.deleteVideo(malicious), throwsA(isA<FormatException>()));
    expect(await sentinel.readAsString(), 'preserve');
  });

  test('untrusted download IDs are rejected before queueing or building paths',
      () async {
    for (final id in [
      '../escape',
      r'..\escape',
      '/absolute',
      'a/b',
      'a:b',
      '',
      'a' * 129,
      'line\nbreak',
      'trailing\n'
    ]) {
      expect(await manager.addDownload(id), isFalse);
      expect(db.getDownloadByVideoId(id), isNull);
      final invalid = video.copyWith(videoId: id);
      expect(() => invalid.fileName, throwsA(isA<FormatException>()));
      await expectLater(invalid.downloadPath, throwsA(isA<FormatException>()));
      await expectLater(invalid.thumbnailPath, throwsA(isA<FormatException>()));
    }
  });

  Future<void> openManager() async {
    // Keep Wi-Fi-only jobs queued even on a connected Android test device.
    manager = DownloadManagerCubit(const DownloadManagerState(), _Player(),
        wifiConnected: () async => false);
    await manager.addDownloads([]); // Wait for saved preferences to load.
  }

  Future<void> reopenWifiManager(Stream<bool> changes) async {
    await manager.close();
    manager = DownloadManagerCubit(const DownloadManagerState(), _Player(),
        wifiConnected: () async => false,
        wifiChanges: changes,
        encodeMusic: (
            {required input,
            required output,
            required video,
            required token,
            inputFormat,
            sourceCodec}) async {
          await File(input).copy(output);
        });
    await manager.addDownloads([]);
  }

  Future<void> openAndroidStorageManager(
      {List<MusicDownloadFormat>? encodings,
      AudioExportProbe audioExportProbe = probeAudioExport,
      Future<void> Function(List<String>, CancelToken) audioExportMux =
          runDownloadMux}) async {
    await manager.close();
    manager = DownloadManagerCubit(const DownloadManagerState(), _Player(),
        storage: _AndroidDownloadStorage(),
        audioExportProbe: audioExportProbe,
        audioExportMux: audioExportMux, encodeMusic: (
            {required input,
            required output,
            required video,
            required token,
            inputFormat,
            sourceCodec}) async {
      encodings?.add(video.musicFormat!);
      await File(output).writeAsBytes(
          [video.musicFormat!.index, ...await File(input).readAsBytes()]);
    });
    await manager.addDownloads([]);
  }

  // Allow loopback HTTP, retry delays, and filesystem work to finish alongside
  // other test files. Timing-sensitive cases supply their own deadlines.
  Future<void> waitFor(bool Function(DownloadManagerState) predicate,
      {Duration timeout = const Duration(seconds: 15)}) async {
    if (predicate(manager.state)) return;
    final caller = StackTrace.current;
    await manager.stream.firstWhere(predicate).timeout(timeout, onTimeout: () {
      final state = manager.state;
      final phases =
          state.downloadProgresses.values.map((job) => job.phase.name);
      final failures = state.videos.where((file) => file.downloadFailed).map(
          (file) => (
                file.downloadFailureReason?.name,
                file.downloadFailureHttpStatus
              ));
      Error.throwWithStackTrace(
          TimeoutException(
              'complete=${state.videos.where((file) => file.downloadComplete).length}/${state.videos.length}, '
              'active=$phases, failures=$failures, paused=${state.pausedVideoIds.length}, '
              'online=${state.networkConnected}, waitingForWifi=${state.waitingForWifi}',
              timeout),
          caller);
    });
  }

  Video downloadRendition(String videoId, Server route,
      {String revision = '1'}) {
    return Video(videoId: videoId, adaptiveFormats: [
      AdaptiveFormat(null, '128000', null, '${route.url}/audio', '251',
          'audio/webm', '8', revision, '', 'webm', 'opus', null, null),
    ]);
  }

  Future<Video> audioVideo(String videoId,
      {void Function(HttpRequest)? onRequest}) async {
    const bytes = [0, 1, 2, 3, 4, 5, 6, 7];
    mediaServer!.listen((request) async {
      onRequest?.call(request);
      request.response.add(bytes);
      await request.response.close();
    });
    return Video(videoId: videoId, title: 'Resolved title', adaptiveFormats: [
      AdaptiveFormat(
          null,
          '128000',
          null,
          'http://127.0.0.1:${mediaServer!.port}/audio',
          '251',
          'audio/webm',
          '${bytes.length}',
          '1',
          '',
          'webm',
          'opus',
          null,
          null)
    ]);
  }

  Future<Video> audioVideoWithArtwork({
    required Future<void> Function(HttpRequest) onArtwork,
    void Function(HttpRequest)? onAudio,
    Duration audioDelay = Duration.zero,
  }) async {
    const bytes = [0, 1, 2, 3, 4, 5, 6, 7];
    mediaServer!.listen((request) async {
      try {
        if (request.uri.path.startsWith('/vi/') ||
            request.uri.path.startsWith('/ggpht/')) {
          await onArtwork(request);
        } else {
          onAudio?.call(request);
          await Future<void>.delayed(audioDelay);
          request.response.add(bytes);
          await request.response.close();
        }
      } on IOException {
        // Cancellation intentionally closes an in-flight response.
      }
    });
    final origin = 'http://127.0.0.1:${mediaServer!.port}';
    final server = Server(
        url: origin, customHeaders: {'X-Instance-Key': 'artwork-instance'});
    await db.upsertServer(server);
    await db.useServer(server);
    return Video(
        videoId: video.videoId,
        title: 'Resolved title',
        videoThumbnails: [
          ImageObject('default',
              'https://i.ytimg.com/vi/${video.videoId}/default.jpg', 320, 180)
        ],
        adaptiveFormats: [
          AdaptiveFormat(
              null,
              '128000',
              null,
              '$origin/audio',
              '251',
              'audio/webm',
              '${bytes.length}',
              '1',
              '',
              'webm',
              'opus',
              null,
              null)
        ]);
  }

  setUp(() async {
    originalService = service;
    documentsDirectory =
        await Directory.systemTemp.createTemp('videre-download-manager-test-');
    mediaServer = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
    // These fixtures serve binary media unless a case declares another MIME.
    // Dart's HttpServer otherwise labels even byte-array responses text/plain.
    mediaServer!.defaultResponseHeaders.contentType = ContentType.binary;
    messenger.setMockMethodCallHandler(
        pathProvider, (_) async => documentsDirectory.path);
    db = await SembastSqfDb.createInMemory();
    await db.saveSetting(SettingsValue(useSponsorBlockSettingName, 'true'));
    await db.upsertServer(
        Server(url: 'http://127.0.0.1:${mediaServer!.port}', inUse: true));
    await db.saveSetting(SettingsValue('downloads-wifi-only', 'true'));
    await db.upsertDownload(video);
    await openManager();
  });

  tearDown(() async {
    await manager.close();
    await mediaServer?.close(force: true);
    await db.close();
    messenger.setMockMethodCallHandler(pathProvider, null);
    messenger.setMockMethodCallHandler(storageChannel, null);
    await documentsDirectory.delete(recursive: true);
    service = originalService;
  });

  test('interrupted jobs remain queued and respect Wi-Fi-only after restart',
      () {
    expect(manager.state.videos.single.downloadFailed, false);
    expect(manager.state.videos.single.downloadComplete, false);
    expect(manager.state.wifiOnly, true);
    expect(manager.state.waitingForWifi, true);
    expect(manager.state.downloadProgresses, isEmpty);
    expect(manager.state.totalProgress, 0);
  });

  test('Linux downloads and Music prefetch observe the primary connection',
      () async {
    await manager.close();
    await db.deleteDownload(video);
    final network = FakeLinuxNetworkManager();
    final policy = MusicPrefetchNetworkPolicy();
    addTearDown(policy.dispose);
    manager = DownloadManagerCubit(const DownloadManagerState(), _Player(),
        musicPrefetchPolicy: policy);
    addTearDown(manager.close);
    await manager.stream.firstWhere((state) => state.waitingForWifi);
    expect(manager.state.waitingForWifi, isTrue);
    expect(policy.value, MusicPrefetchAdmission.waitingForWifi);
    final resumed = manager.stream.firstWhere((state) => state.wifiConnected);
    network.setType('802-11-wireless');
    await resumed;
    expect(manager.state.waitingForWifi, isFalse);
    expect(policy.value, MusicPrefetchAdmission.allowed);
    final paused = manager.stream.firstWhere((state) => state.waitingForWifi);
    network.setType('802-3-ethernet');
    await paused;
    expect(policy.value, MusicPrefetchAdmission.waitingForWifi);
  });

  test('Music prefetch follows live Wi-Fi and the active profile preference',
      () async {
    await manager.close();
    await db.deleteDownload(video);
    final changes =
        StreamController<DownloadConnectivity>.broadcast(sync: true);
    addTearDown(changes.close);
    final initialRead = Completer<DownloadConnectivity>();
    final policy = MusicPrefetchNetworkPolicy();
    addTearDown(policy.dispose);
    manager = DownloadManagerCubit(const DownloadManagerState(), _Player(),
        musicPrefetchPolicy: policy,
        readConnectivity: () => initialRead.future,
        connectivityChanges: changes.stream);
    const wifi = (wifi: true, online: true);
    const mobile = (wifi: false, online: true);
    expect(policy.value, MusicPrefetchAdmission.unavailable);
    expect(policy.wifiAvailable.value, isFalse);
    changes.add(wifi);
    expect(policy.value, MusicPrefetchAdmission.allowed);
    expect(policy.wifiAvailable.value, isTrue);
    changes.add(mobile);
    expect(policy.value, MusicPrefetchAdmission.waitingForWifi);
    expect(policy.wifiAvailable.value, isFalse);
    // A slow startup read cannot replace a newer native event.
    initialRead.complete(wifi);
    await Future<void>.delayed(Duration.zero);
    expect(policy.value, MusicPrefetchAdmission.waitingForWifi);
    changes.add(wifi);
    expect(policy.value, MusicPrefetchAdmission.allowed);

    changes.add(mobile);
    await manager.setWifiOnly(false);
    expect(policy.value, MusicPrefetchAdmission.allowed);
    expect(policy.wifiAvailable.value, isFalse);
    final wifiEvents = <bool>[];
    policy.wifiAvailable
        .addListener(() => wifiEvents.add(policy.wifiAvailable.value));
    changes.add(wifi);
    expect(policy.value, MusicPrefetchAdmission.allowed);
    changes.add(mobile);
    expect(policy.value, MusicPrefetchAdmission.allowed);
    expect(wifiEvents, [true, false]);
    changes.add((wifi: true, online: false));
    expect(policy.value, MusicPrefetchAdmission.unavailable);
    expect(policy.wifiAvailable.value, isFalse);
    changes.add(mobile);
    await manager.setWifiOnly(true);
    expect(policy.value, MusicPrefetchAdmission.waitingForWifi);

    changes.add(wifi);
    expect(policy.wifiAvailable.value, isTrue);
    final firstProfile = db.profileId;
    final pausing = manager.pauseForProfileSwitch();
    expect(policy.value, MusicPrefetchAdmission.unavailable);
    expect(policy.wifiAvailable.value, isFalse);
    changes.add(wifi);
    expect(policy.value, MusicPrefetchAdmission.unavailable);
    expect(policy.wifiAvailable.value, isFalse);
    await pausing;
    final other = await db.createProfile('Another listener');
    await db.useProfile(other.id);
    changes.add(mobile);
    await manager.reloadForProfile();
    expect(policy.value, MusicPrefetchAdmission.allowed);
    await manager.pauseForProfileSwitch();
    await db.useProfile(firstProfile);
    await manager.reloadForProfile();
    expect(policy.value, MusicPrefetchAdmission.waitingForWifi);
    await manager.close();
    changes.add(wifi);
    expect(policy.value, MusicPrefetchAdmission.unavailable);
  });

  test('Music admissions keep Watch downloads and seed Music job labels',
      () async {
    final watch = video.copyWith(downloadComplete: true);
    await db.upsertDownload(watch);
    final original = File(await watch.downloadPath);
    await original.writeAsBytes([2, 4, 8]);
    expect(
        await manager.addDownload(watch.videoId,
            audioOnly: true,
            quality: highestAudioDownloadQuality,
            video: Video(videoId: watch.videoId, title: 'Music result')),
        isFalse);
    expect(db.getDownloadByVideoId(watch.videoId), watch);
    expect(await original.readAsBytes(), [2, 4, 8]);

    final song = Video(
        videoId: 'new-music', title: 'Catalog title', author: 'Catalog artist');
    expect(
        await manager.addDownload(song.videoId,
            audioOnly: true, quality: highestAudioDownloadQuality, video: song),
        isTrue);
    final queued =
        manager.state.videos.singleWhere((row) => row.videoId == song.videoId);
    expect(queued.musicMetadata?.title, 'Catalog title');
    expect(queued.musicMetadata?.artist, 'Catalog artist');
    expect(queued.notificationTicket, isNotEmpty);
    expect(queued.downloadComplete, isFalse);
    expect(manager.state.waitingForWifiFor(queued), isTrue);
  });

  test('legacy Music jobs with failed metadata requests recover visible labels',
      () async {
    final failed = video.copyWith(
        videoId: 'old-music',
        audioOnly: true,
        title: 'Old Music',
        author: 'Old artist',
        quality: highestAudioDownloadQuality,
        downloadFailed: true);
    final generic = video.copyWith(videoId: 'watch-audio', audioOnly: true);
    await db.upsertDownload(failed);
    await db.upsertDownload(generic);
    manager.setVideos();

    final visible = manager.state.videos
        .singleWhere((row) => row.videoId == failed.videoId);
    expect(visible.musicMetadata?.title, 'Old Music');
    expect(visible.musicMetadata?.artist, 'Old artist');
    expect(visible.downloadFailed, isTrue);
    expect(db.getDownloadByVideoId(failed.videoId)?.musicMetadata, isNotNull);
    expect(db.getDownloadByVideoId(generic.videoId)?.musicMetadata, isNull);
  });

  test(
      'adopting completed audio preserves its file and has no notification ticket',
      () async {
    final original = video.copyWith(
        audioOnly: true,
        downloadComplete: true,
        container: DownloadContainer.webm);
    await db.upsertDownload(original);
    final file = File(await original.downloadPath);
    await file.writeAsBytes([1, 2, 3]);
    final song = Video(
        videoId: original.videoId,
        musicMetadata:
            const MusicMetadata(title: 'Catalog song', artist: 'Artist'));
    expect(
        await manager.addDownload(song.videoId,
            audioOnly: true, quality: highestAudioDownloadQuality, video: song),
        isTrue);
    final adopted = db.getDownloadByVideoId(song.videoId)!;
    expect(adopted.musicMetadata?.title, 'Catalog song');
    expect(adopted.title, original.title);
    expect(adopted.quality, original.quality);
    expect(adopted.container, original.container);
    expect(adopted.downloadComplete, isTrue);
    expect(adopted.notificationTicket, isNull);
    expect(await file.readAsBytes(), [1, 2, 3]);
    expect(manager.state.videos.single.musicMetadata?.title, 'Catalog song');
  });

  test(
      'an in-flight audio worker preserves adopted labels and ticket when finishing',
      () async {
    final snapshot = video.copyWith(audioOnly: true, folderUri: folder);
    await db.upsertDownload(snapshot);
    final song = Video(
        videoId: snapshot.videoId,
        musicMetadata:
            const MusicMetadata(title: 'Adopted song', artist: 'Artist'));
    expect(
        await manager.addDownload(song.videoId,
            audioOnly: true, quality: highestAudioDownloadQuality, video: song),
        isTrue);
    final ticket = db.getDownloadByVideoId(song.videoId)!.notificationTicket;
    expect(ticket, isNotEmpty);

    // The transfer holds a snapshot from before the Music request.
    await db.upsertDownload(snapshot.copyWith(
        accountId: (await db.getCurrentlySelectedServer()).accountId,
        storageUri: document,
        container: DownloadContainer.webm,
        downloadComplete: true));
    final saved = db.getDownloadByVideoId(song.videoId)!;
    expect(saved.downloadComplete, isTrue);
    expect(saved.storageUri, document);
    expect(saved.musicMetadata?.title, 'Adopted song');
    expect(saved.notificationTicket, ticket);
  });

  group('Keep cached Music', () {
    const proxyChannel = MethodChannel('videre/proxy');
    const bytes = [0x1a, 0x45, 0xdf, 0xa3, 1, 2, 3, 4];
    final song = CachedMusicSong(
        videoId: 'cached-song',
        title: 'Cached title',
        artist: 'Cached artist',
        lengthSeconds: 27,
        rendition: 'a' * 64);
    late Server server;
    late File snapshot;

    setUp(() async {
      final previousPlatform = debugDefaultTargetPlatformOverride;
      debugDefaultTargetPlatformOverride = TargetPlatform.android;
      addTearDown(() {
        debugDefaultTargetPlatformOverride = previousPlatform;
        messenger.setMockMethodCallHandler(proxyChannel, null);
      });
      server = await db.getCurrentlySelectedServer();
      snapshot = File(p.join(documentsDirectory.path, 'cached-song.part'));
    });

    Map<String, Object> readable([int? length]) => {
          song.videoId: {
            'identity': 'a' * 64,
            'byteLength': length ?? bytes.length
          },
        };

    test('saves offline with the configured format, owner, and policy',
        () async {
      await MusicDownloadFormat.opus.save(db);
      await manager.close();
      final policy = MusicOfflinePolicy(
          quality: MusicOfflineQuality.dataSaver, wifiOnly: true);
      var encoded = 0;
      manager = DownloadManagerCubit(const DownloadManagerState(), _Player(),
          encodeMusic: (
              {required input,
              required output,
              required video,
              required token,
              inputFormat,
              sourceCodec}) async {
        expect(video.container, DownloadContainer.webm);
        expect(video.musicFormat, MusicDownloadFormat.opus);
        expect(video.musicPolicy, policy);
        expect(db.getDownloadByVideoId(song.videoId), isNull);
        expect(await File(input).readAsBytes(), bytes);
        await File(input).copy(output);
        encoded++;
      });
      var copied = 0;
      messenger.setMockMethodCallHandler(proxyChannel, (call) async {
        expect(call.method, 'copyCachedMusicSong');
        expect(call.arguments, {
          'profileId': server.profileId,
          'accountId': server.accountId,
          'origin': Uri.parse(server.url).origin,
          'contentId': song.videoId,
          'rendition': song.rendition,
        });
        await snapshot.writeAsBytes(bytes);
        copied++;
        return snapshot.path;
      });
      messenger.setMockMethodCallHandler(storageChannel, (call) async {
        expect(call.method, 'probeMusicFiles');
        return readable();
      });

      final started = DateTime.now().toUtc();
      expect(await manager.keepCachedMusicSong(server, song, policy: policy),
          KeepCachedMusicResult.saved);
      final saved = db.getDownloadByVideoId(song.videoId)!;
      expect(saved.musicMetadata?.title, song.title);
      expect(saved.musicMetadata?.artist, song.artist);
      expect(saved.musicPolicy, policy);
      expect(saved.downloadComplete, isTrue);
      expect(saved.completedAt!.isUtc, isTrue);
      expect(saved.completedAt!.isBefore(started), isFalse);
      expect(saved.completedAt!.isAfter(DateTime.now().toUtc()), isFalse);
      expect(saved.accountId, server.accountId);
      expect(saved.profileId, server.profileId);
      expect(saved.musicFormat, MusicDownloadFormat.opus);
      expect(manager.isMusicDownloadPlaylistOnly(song.videoId), isFalse);
      expect(await File(await saved.downloadPath).readAsBytes(), bytes);
      expect(await snapshot.exists(), isFalse);
      expect(await manager.keepCachedMusicSong(server, song),
          KeepCachedMusicResult.alreadySaved);
      expect(copied, 1);
      expect(encoded, 1);
    });

    test('promotes a playable playlist copy and preserves conflicting copies',
        () async {
      final pinned = DownloadedVideo(
        videoId: song.videoId,
        title: song.title,
        musicMetadata: MusicMetadata(title: song.title, artist: song.artist),
        profileId: server.profileId,
        accountId: server.accountId,
        audioOnly: true,
        downloadComplete: true,
        lengthSeconds: song.lengthSeconds,
        quality: highestAudioDownloadQuality,
      );
      await db.insertPlaylistOwnedMusicDownload(pinned);
      var probes = 0;
      var available = false;
      messenger.setMockMethodCallHandler(storageChannel, (call) async {
        expect(call.method, 'probeMusicFiles');
        probes++;
        return available ? readable() : <String, Object>{};
      });
      messenger.setMockMethodCallHandler(proxyChannel, (call) async {
        fail('Unexpected cache copy for an existing download');
      });

      expect(await manager.keepCachedMusicSong(server, song),
          KeepCachedMusicResult.conflictingDownload);
      expect(manager.isMusicDownloadPlaylistOnly(song.videoId), isTrue);
      available = true;
      expect(await manager.keepCachedMusicSong(server, song),
          KeepCachedMusicResult.saved);
      expect(manager.isMusicDownloadPlaylistOnly(song.videoId), isFalse);
      final foreign = pinned.copyWith(accountId: 'different-account');
      await db.upsertDownload(foreign);
      expect(await manager.keepCachedMusicSong(server, song),
          KeepCachedMusicResult.conflictingDownload);
      expect(db.getDownloadByVideoId(song.videoId)?.toJson(), foreign.toJson());
      final partial = pinned.copyWith(downloadComplete: false);
      await db.upsertDownload(partial);
      expect(await manager.keepCachedMusicSong(server, song),
          KeepCachedMusicResult.conflictingDownload);
      expect(db.getDownloadByVideoId(song.videoId)?.toJson(), partial.toJson());
      expect(probes, 2);
    });

    test('leaves no download after a cache miss or an account transition',
        () async {
      messenger.setMockMethodCallHandler(proxyChannel, (_) async => null);
      expect(await manager.keepCachedMusicSong(server, song),
          KeepCachedMusicResult.unavailable);
      expect(db.getDownloadByVideoId(song.videoId), isNull);

      final started = Completer<void>();
      final copied = Completer<String>();
      messenger.setMockMethodCallHandler(proxyChannel, (_) {
        started.complete();
        return copied.future;
      });
      final keeping = manager.keepCachedMusicSong(server, song);
      await started.future;
      final switching = manager.pauseForProfileSwitch();
      await snapshot.writeAsBytes(bytes);
      copied.complete(snapshot.path);
      expect(await keeping, KeepCachedMusicResult.unavailable);
      await switching;
      expect(db.getDownloadByVideoId(song.videoId), isNull);
      expect(await snapshot.exists(), isFalse);
    });

    test('cleans failed and short shared writes and can retry safely',
        () async {
      await openAndroidStorageManager();
      const mp4Header = [0, 0, 0, 8, 0x66, 0x72, 0x65, 0x65];
      messenger.setMockMethodCallHandler(proxyChannel, (call) async {
        expect(call.method, 'copyCachedMusicSong');
        await snapshot.writeAsBytes(mp4Header);
        return snapshot.path;
      });
      var failWrite = true;
      var shortWrite = true;
      final removed = <String>[];
      messenger.setMockMethodCallHandler(storageChannel, (call) async {
        switch (call.method) {
          case 'sharedMusicFolder':
            return folder;
          case 'prepareDocument':
            expect(call.arguments['existing'], isNull);
            return document;
          case 'writeDocument':
            expect(db.getDownloadByVideoId(song.videoId), isNull);
            if (failWrite) throw PlatformException(code: 'DOWNLOAD_STORAGE');
            final output = File(call.arguments['source'] as String);
            expect(await output.length(), bytes.length + 1);
          case 'deleteDocument':
            removed.add(call.arguments['uri'] as String);
          case 'probeMusicFiles':
            expect((call.arguments['files'] as List).single['uri'], document);
            return readable(shortWrite ? bytes.length : bytes.length + 1);
          default:
            fail('Unexpected method ${call.method}');
        }
        return null;
      });
      expect(await manager.keepCachedMusicSong(server, song),
          KeepCachedMusicResult.failed);
      expect(db.getDownloadByVideoId(song.videoId), isNull);
      expect(await snapshot.exists(), isFalse);
      expect(removed, [document]);

      failWrite = false;
      expect(await manager.keepCachedMusicSong(server, song),
          KeepCachedMusicResult.failed);
      expect(db.getDownloadByVideoId(song.videoId), isNull);
      expect(await snapshot.exists(), isFalse);
      expect(removed, [document, document]);

      shortWrite = false;
      expect(await manager.keepCachedMusicSong(server, song),
          KeepCachedMusicResult.saved);
      final saved = db.getDownloadByVideoId(song.videoId);
      expect(saved?.storageUri, document);
      expect(saved?.container, DownloadContainer.mp4);
      expect(await snapshot.exists(), isFalse);
      expect(removed, [document, document]);
    });
  });

  test('a Wi-Fi-only Music job leaves an unrestricted download runnable',
      () async {
    const restrictedId = 'a-wifi-only-song';
    const unrestrictedId = 'b-unrestricted';
    final metadataRequests = <String>[];
    final remote = await audioVideo(unrestrictedId);
    service = _DownloadService((id) async {
      metadataRequests.add(id);
      return remote.copyWith(videoId: id);
    });
    await db.deleteDownload(video);
    await reopenWifiManager(const Stream.empty());
    expect(
        await manager.addDownload(restrictedId,
            audioOnly: true,
            quality: highestAudioDownloadQuality,
            musicPolicy: const MusicOfflinePolicy(wifiOnly: true)),
        isTrue);
    expect(await manager.addDownload(unrestrictedId, audioOnly: true), isTrue);
    expect(manager.state.videos.map((job) => job.videoId),
        [restrictedId, unrestrictedId]);
    expect(metadataRequests, isEmpty);

    await manager.setWifiOnly(false);
    await waitFor((state) => state.videos
        .any((job) => job.videoId == unrestrictedId && job.downloadComplete));

    final restricted = db.getDownloadByVideoId(restrictedId)!;
    expect(manager.state.waitingForWifi, isFalse);
    expect(manager.state.waitingForWifiFor(restricted), isTrue);
    expect(restricted.downloadComplete, isFalse);
    expect(restricted.downloadFailed, isFalse);
    expect(manager.state.pausedVideoIds, isEmpty);
    expect(metadataRequests, [unrestrictedId]);
  });

  test('retry after restart preserves Music quality and waits for Wi-Fi',
      () async {
    const policy = MusicOfflinePolicy(
        quality: MusicOfflineQuality.dataSaver, wifiOnly: true);
    await db.deleteDownload(video);
    expect(
        await manager.addDownload(video.videoId,
            audioOnly: true,
            quality: highestAudioDownloadQuality,
            musicPolicy: policy),
        isTrue);
    final queued = db.getDownloadByVideoId(video.videoId)!;
    await db.upsertDownload(queued.copyWith(downloadFailed: true));
    await db.saveSetting(SettingsValue('downloads-wifi-only', 'false'));
    final metadataRequests = <String>[];
    service = _DownloadService((id) async {
      metadataRequests.add(id);
      return Video(videoId: id);
    });
    await reopenWifiManager(const Stream.empty());
    expect(manager.state.videos.single.downloadFailed, isTrue);

    await manager.retryDownload(queued);

    final retried = db.getDownloadByVideoId(video.videoId)!;
    expect(retried.musicPolicy?.quality, policy.quality);
    expect(retried.musicPolicy?.wifiOnly, isTrue);
    expect(retried.downloadFailed, isFalse);
    expect(manager.state.waitingForWifiFor(retried), isTrue);
    expect(manager.state.downloadProgresses, isEmpty);
    expect(manager.state.pausedVideoIds, isEmpty);
    expect(metadataRequests, isEmpty);
  });

  group('Keep playlist offline', () {
    Video song(String id) => Video(
        videoId: id, musicMetadata: MusicMetadata(title: id, artist: 'Artist'));

    Playlist playlist(String id) => service
        .getLocalPlaylists()
        .singleWhere((playlist) => playlist.playlistId == id);

    test('reconciles local membership changes live and across restart',
        () async {
      final id = (await service.createPlayList('Trip', 'local'))!;
      final first = song('offline0001');
      final added = song('offline0002');
      final afterRestart = song('offline0003');
      await service.addVideoToPlaylist(id, first.videoId, video: first);
      const policy = MusicOfflinePolicy(
          quality: MusicOfflineQuality.balanced, wifiOnly: true);
      expect(await manager.setPlaylistKeptOffline(id, true, policy: policy),
          isTrue);
      expect(manager.isMusicDownloadPlaylistOnly(first.videoId), isTrue);

      await service.addVideoToPlaylist(id, added.videoId, video: added);
      await waitFor((state) =>
          state.videos.any((download) => download.videoId == added.videoId));
      final pending = manager.playlistOfflineProgress(playlist(id))!;
      expect(pending.total, 2);
      expect(pending.complete, 0);
      expect(pending.needsAttention, 0);
      expect(pending.waitingForWifi, isTrue);
      expect(pending.progress, 0);

      final download = db.getDownloadByVideoId(first.videoId)!;
      final partial = File('${await download.stagingPath}.audio.part');
      await partial.writeAsString('partial audio');
      await db.upsertDownload(download.copyWith(downloadFailed: true));
      manager.setVideos();
      final failure = manager.playlistOfflineProgress(playlist(id))!;
      expect(failure.complete, 0);
      expect(failure.needsAttention, 1);

      await service.deleteUserPlaylistVideo(id, first.videoId);
      await waitFor((state) =>
          state.videos.every((download) => download.videoId != first.videoId));
      expect(await partial.exists(), isFalse);

      await manager.close();
      await service.addVideoToPlaylist(id, afterRestart.videoId,
          video: afterRestart);
      await service.deleteUserPlaylistVideo(id, added.videoId);
      await openManager();
      await waitFor((state) {
        final ids = state.videos.map((download) => download.videoId).toSet();
        return ids.contains(afterRestart.videoId) &&
            !ids.contains(added.videoId);
      });
      expect(manager.isMusicDownloadPlaylistOnly(afterRestart.videoId), isTrue);
      expect(
          db.getDownloadByVideoId(afterRestart.videoId)!.musicPolicy, policy);
      expect(manager.playlistOfflineProgress(playlist(id))!.total, 1);
      expect(manager.state.waitingForWifi, isTrue);
    });

    test('deduplicates overlapping pins and retains explicit download files',
        () async {
      final firstId = (await service.createPlayList('Trip', 'local'))!;
      final secondId = (await service.createPlayList('Commute', 'local'))!;
      final shared = song('offline0011');
      final explicit = song('offline0012');
      final legacy = song('offline0013');
      final legacyRecord = video.copyWith(
          videoId: legacy.videoId,
          audioOnly: true,
          musicMetadata: legacy.musicMetadata,
          downloadComplete: true);
      await db.upsertDownload(legacyRecord);
      for (final track in [shared, explicit, legacy]) {
        await service.addVideoToPlaylist(firstId, track.videoId, video: track);
      }
      await service.addVideoToPlaylist(secondId, shared.videoId, video: shared);
      await db.saveSetting(SettingsValue(
          localPlaylistsSetting,
          jsonEncode([
            for (final stored in service.getLocalPlaylists())
              if (stored.playlistId == firstId)
                stored.copyWith(videos: [
                  ...stored.videos,
                  shared.copyWith(indexId: 'duplicate-occurrence'),
                ], videoCount: stored.videoCount + 1).toJson()
              else
                stored.toJson(),
          ])));

      expect(await manager.setPlaylistKeptOffline(firstId, true), isTrue);
      expect(await manager.setPlaylistKeptOffline(secondId, true), isTrue);
      expect(manager.playlistOfflineProgress(playlist(firstId))!.total, 3);
      expect(manager.playlistOfflineProgress(playlist(secondId))!.total, 1);
      expect(db.getPlaylistOwnedMusicDownloadIds(),
          {shared.videoId, explicit.videoId});

      final sharedRecord = db.getDownloadByVideoId(shared.videoId)!;
      final explicitRecord = db.getDownloadByVideoId(explicit.videoId)!;
      expect(
          await manager.addDownload(explicit.videoId,
              audioOnly: true,
              quality: highestAudioDownloadQuality,
              video: explicit),
          isTrue);
      final promoted = db.getDownloadByVideoId(explicit.videoId)!;
      expect(explicitRecord.notificationTicket, isNull);
      expect(
          promoted.notificationTicket,
          matches(RegExp(
              r'^[0-9a-f]{8}-[0-9a-f]{4}-4[0-9a-f]{3}-[89ab][0-9a-f]{3}-[0-9a-f]{12}$')));
      expect(promoted.copyWith(notificationTicket: null).toJson(),
          explicitRecord.toJson());
      expect(manager.isMusicDownloadPlaylistOnly(explicit.videoId), isFalse);
      expect(manager.isMusicDownloadPlaylistOnly(legacy.videoId), isFalse);

      final sharedFile = File(await sharedRecord.downloadPath);
      final explicitFile = File(await explicitRecord.downloadPath);
      final legacyFile = File(await legacyRecord.downloadPath);
      await sharedFile.writeAsString('shared');
      await explicitFile.writeAsString('explicit');
      await legacyFile.writeAsString('legacy');
      await db.upsertDownload(sharedRecord.copyWith(downloadComplete: true));
      await db.upsertDownload(explicitRecord.copyWith(downloadComplete: true));
      expect(db.getDownloadByVideoId(explicit.videoId)!.notificationTicket,
          promoted.notificationTicket);
      await manager.deleteVideo(sharedRecord);
      expect(await sharedFile.readAsString(), 'shared');
      expect(await manager.setPlaylistKeptOffline(firstId, false), isTrue);
      expect(await sharedFile.readAsString(), 'shared');
      expect(await manager.setPlaylistKeptOffline(secondId, false), isTrue);
      expect(db.getDownloadByVideoId(shared.videoId), isNull);
      expect(await sharedFile.exists(), isFalse);
      expect(await explicitFile.readAsString(), 'explicit');
      expect(await legacyFile.readAsString(), 'legacy');
      expect(db.getPlaylistOwnedMusicDownloadIds(), isEmpty);
    });

    test('retries failed owned-document cleanup after restart', () async {
      final id = (await service.createPlayList('Trip', 'local'))!;
      final track = song('offline0021');
      await service.addVideoToPlaylist(id, track.videoId, video: track);
      expect(await manager.setPlaylistKeptOffline(id, true), isTrue);
      final row = db.getDownloadByVideoId(track.videoId)!;
      await db.upsertDownload(row.copyWith(
          folderUri: folder, storageUri: document, downloadComplete: true));
      var allowDeletion = false;
      final deletedUris = <String>[];
      messenger.setMockMethodCallHandler(storageChannel, (call) async {
        expect(call.method, 'deleteDocument');
        deletedUris.add(call.arguments['uri'] as String);
        if (!allowDeletion) throw PlatformException(code: 'DOWNLOAD_STORAGE');
        return null;
      });

      expect(await manager.setPlaylistKeptOffline(id, false), isTrue);
      expect(deletedUris, isNotEmpty);
      expect(db.isPlaylistOwnedMusicDownload(track.videoId), isTrue);

      await manager.close();
      allowDeletion = true;
      await openManager();
      await waitFor((state) =>
          state.videos.every((download) => download.videoId != track.videoId));
      expect(db.getDownloadByVideoId(track.videoId), isNull);
      expect(deletedUris.toSet(), {document});
      expect(manager.playlistOfflineProgress(playlist(id)), isNull);
    });
  });

  group('Keep discovery offline', () {
    Video song(String id) => Video(
        videoId: id, musicMetadata: MusicMetadata(title: id, artist: 'Artist'));

    Future<void> reopenDiscoveryManager(
        {Future<int> Function()? budget}) async {
      await manager.close();
      manager = DownloadManagerCubit(const DownloadManagerState(), _Player(),
          storage: _PrivateMusicProbeStorage(),
          wifiConnected: () async => false,
          discoveryBudgetBytes: budget ?? () async => 1024 * 1024,
          encodeMusic: ({
            required input,
            required output,
            required video,
            required token,
            inputFormat,
            sourceCodec,
          }) async {
            final bytes = await File(input).readAsBytes();
            await File(output).writeAsBytes([7, ...bytes]);
          });
      await manager.addDownloads([]);
      await manager.setWifiOnly(true);
    }

    Future<File> completeSong(Video track) async {
      final row = db.getDownloadByVideoId(track.videoId)!;
      final file = File(await row.downloadPath);
      await file.writeAsString(track.videoId);
      await db.upsertDownload(row.copyWith(downloadComplete: true));
      manager.setVideos();
      return file;
    }

    Future<List<String>> availableIds(String profileId) async =>
        (await manager.probeOfflineDiscovery(profileId))
            .map((file) => file.download.videoId)
            .toList();

    test('bulk removal leaves playlist and Discover offline jobs intact',
        () async {
      await reopenDiscoveryManager();
      final profile = db.profileId;
      final pinned = song('offline0100');
      final discovered = song('discovery10');
      final playlist = (await service.createPlayList('Trip', 'local'))!;
      await service.addVideoToPlaylist(playlist, pinned.videoId, video: pinned);
      await manager.usePrivateFolder(audioOnly: true);
      expect(await manager.setPlaylistKeptOffline(playlist, true), isTrue);
      expect(await manager.setOfflineDiscovery(profile, [discovered]), isTrue);
      final pinnedFile = await completeSong(pinned);
      final discoveredFile = await completeSong(discovered);
      expect(await manager.waitForOfflineDiscovery(profile), isTrue);
      expect(manager.state.videos.map((job) => job.videoId),
          unorderedEquals([video.videoId, pinned.videoId, discovered.videoId]));

      final approval = manager.captureDownloadDeletion(manager.state.videos);
      expect(approval.count, 1);
      expect(
          await manager.deleteDownloadSelection(approval,
              isCurrent: () => true),
          1);
      expect(db.getAllDownloads().map((job) => job.videoId),
          unorderedEquals([pinned.videoId, discovered.videoId]));
      expect(await pinnedFile.readAsString(), pinned.videoId);
      expect(await discoveredFile.readAsString(), discovered.videoId);
      expect(manager.isMusicDownloadRequiredByPlaylist(pinned.videoId), isTrue);
      expect(manager.offlineDiscoveryIds(profile), [discovered.videoId]);
    });

    test('opt-in waits for Wi-Fi and opt-out preserves other owners', () async {
      await db.deleteDownload(video);
      await reopenDiscoveryManager();
      final profileId = db.profileId;
      final discoveryOnly = song('discovery01');
      final playlistFirst = song('discovery02');
      final discoveryFirst = song('discovery03');
      final promoted = song('discovery04');
      final legacy = song('discovery05');
      final firstPin = (await service.createPlayList('Trip', 'local'))!;
      final secondPin = (await service.createPlayList('Commute', 'local'))!;
      await service.addVideoToPlaylist(firstPin, playlistFirst.videoId,
          video: playlistFirst);
      await service.addVideoToPlaylist(secondPin, discoveryFirst.videoId,
          video: discoveryFirst);
      await manager.usePrivateFolder(audioOnly: true);
      expect(await manager.setPlaylistKeptOffline(firstPin, true), isTrue);
      await manager.useDefaultFolder(audioOnly: true);
      messenger.setMockMethodCallHandler(
          storageChannel, (call) async => fail('Unexpected ${call.method}'));

      await db.upsertDownload(video.copyWith(
          videoId: legacy.videoId,
          musicMetadata: legacy.musicMetadata,
          audioOnly: true,
          downloadComplete: true));
      final legacyFile = await completeSong(legacy);
      expect(manager.offlineDiscoveryIds(profileId), isEmpty);
      expect(db.getDownloadByVideoId(discoveryOnly.videoId), isNull);

      expect(
          await manager.setOfflineDiscovery(profileId, [
            discoveryOnly,
            playlistFirst,
            discoveryFirst,
            promoted,
            legacy,
            discoveryOnly,
          ]),
          isTrue);
      expect(manager.offlineDiscoveryIds(profileId), isEmpty);
      expect(manager.offlineDiscoveryStatus(profileId).refreshing, isTrue);
      final queued = db.getDownloadByVideoId(discoveryOnly.videoId)!;
      expect(manager.state.waitingForWifiFor(queued), isTrue);
      expect(queued.musicPolicy?.quality, MusicOfflineQuality.dataSaver);
      expect(queued.folderUri, isNull);
      expect(await availableIds(profileId), isEmpty);

      expect(await manager.setPlaylistKeptOffline(secondPin, true), isTrue);
      final discoveryOnlyFile = await completeSong(discoveryOnly);
      final playlistFirstFile = await completeSong(playlistFirst);
      final discoveryFirstFile = await completeSong(discoveryFirst);
      final promotedFile = await completeSong(promoted);
      expect(await manager.waitForOfflineDiscovery(profileId), isTrue);
      expect(await availableIds(profileId), [
        discoveryOnly.videoId,
        playlistFirst.videoId,
        discoveryFirst.videoId,
        promoted.videoId,
        legacy.videoId,
      ]);
      expect(
          await manager.addDownload(promoted.videoId,
              audioOnly: true,
              quality: highestAudioDownloadQuality,
              video: promoted),
          isTrue);
      expect(await manager.setPlaylistKeptOffline(firstPin, false), isTrue);
      expect(await playlistFirstFile.readAsString(), playlistFirst.videoId);
      expect(await availableIds(profileId),
          unorderedEquals(manager.offlineDiscoveryIds(profileId)));

      expect(await manager.setOfflineDiscovery(profileId, []), isTrue);
      expect(manager.offlineDiscoveryIds(profileId), isEmpty);
      expect(await availableIds(profileId), isEmpty);
      expect(db.getDownloadByVideoId(discoveryOnly.videoId), isNull);
      expect(await discoveryOnlyFile.exists(), isFalse);
      expect(await playlistFirstFile.exists(), isFalse);
      expect(await discoveryFirstFile.readAsString(), discoveryFirst.videoId);
      expect(await promotedFile.readAsString(), promoted.videoId);
      expect(await legacyFile.readAsString(), legacy.videoId);

      expect(await manager.setPlaylistKeptOffline(secondPin, false), isTrue);
      expect(await discoveryFirstFile.exists(), isFalse);
      expect(db.getAllDownloads().map((download) => download.videoId),
          unorderedEquals([promoted.videoId, legacy.videoId]));
    });

    test('applies the byte limit to source transfer and encoded output',
        () async {
      await db.deleteDownload(video);
      var budget = 23;
      await reopenDiscoveryManager(budget: () async => budget);
      final fit = song('quota_song1');
      final outputTooLarge = song('quota_song2');
      final inputTooLarge = song('quota_song3');
      final media = {
        fit.videoId: List.filled(7, 1),
        outputTooLarge.videoId: List.filled(8, 2),
        inputTooLarge.videoId: List.filled(16, 3),
      };
      final requests = <String>[];
      mediaServer!.listen((request) async {
        final id = request.uri.pathSegments.single;
        requests.add(id);
        request.response.add(media[id]!);
        await request.response.close();
      });
      final origin = 'http://127.0.0.1:${mediaServer!.port}';
      service = _DownloadService((id) async {
        final length = media[id]!.length;
        return song(id).copyWith(adaptiveFormats: [
          AdaptiveFormat(null, '64000', null, '$origin/$id', '251',
              'audio/webm', '$length', '1', '', 'webm', 'opus', null, null),
        ]);
      });

      expect(
          await manager.setOfflineDiscovery(
              db.profileId, [fit, outputTooLarge, inputTooLarge]),
          isTrue);
      expect(requests, isEmpty);
      await manager.setWifiOnly(false);
      expect(await manager.waitForOfflineDiscovery(db.profileId), isTrue);

      expect(requests, [fit.videoId, outputTooLarge.videoId]);
      expect(await availableIds(db.profileId), [fit.videoId]);
      final completed = db.getDownloadByVideoId(fit.videoId)!;
      expect(completed.completedAt!.isUtc, isTrue);
      expect(await File(await completed.effectivePath).length(), 8);
      for (final track in [outputTooLarge, inputTooLarge]) {
        expect(db.getDownloadByVideoId(track.videoId), isNull);
      }

      await manager.usePrivateFolder(audioOnly: true);
      expect(
          await manager.addDownload(inputTooLarge.videoId,
              audioOnly: true,
              quality: highestAudioDownloadQuality,
              video: inputTooLarge),
          isTrue);
      await waitFor((state) => state.videos.any((row) =>
          row.videoId == inputTooLarge.videoId && row.downloadComplete));

      budget = 7;
      await manager.reconcileOfflineDiscoveryBudget();
      expect(await availableIds(db.profileId), isEmpty);
      expect(await File(await completed.effectivePath).exists(), isFalse);
      expect(manager.offlineDiscoveryIds(db.profileId), [fit.videoId]);
    });

    test('retains the old mix across restart and coalesces competing refreshes',
        () async {
      await db.deleteDownload(video);
      await reopenDiscoveryManager();
      final profile = db.profileId;
      final kept = song('retained001');
      final old = song('retained002');
      final replacement = song('staging0001');
      final outstanding = song('staging0002');
      final duplicate = song('staging0003');
      final playlist = (await service.createPlayList('Shared', 'local'))!;
      await service.addVideoToPlaylist(playlist, kept.videoId, video: kept);
      await manager.usePrivateFolder(audioOnly: true);
      expect(await manager.setPlaylistKeptOffline(playlist, true), isTrue);
      expect(await manager.setOfflineDiscovery(profile, [old, kept]), isTrue);
      final oldFile = await completeSong(old);
      final keptFile = await completeSong(kept);
      expect(await manager.waitForOfflineDiscovery(profile), isTrue);
      final firstRefresh = manager.offlineDiscoveryStatus(profile).lastRefresh;
      expect(firstRefresh, isNotNull);

      expect(
          await manager
              .setOfflineDiscovery(profile, [replacement, outstanding]),
          isTrue);
      expect(await manager.setOfflineDiscovery(profile, [duplicate]), isTrue);
      expect(db.getDownloadByVideoId(duplicate.videoId), isNull);
      final stagedFile = await completeSong(replacement);
      expect(await availableIds(profile), [old.videoId, kept.videoId]);

      // Changing engines must recover the journal before any unused-file sweep.
      await reopenDiscoveryManager();
      expect(manager.offlineDiscoveryStatus(profile).refreshing, isTrue);
      expect(manager.offlineDiscoveryStatus(profile).lastRefresh, firstRefresh);
      expect(await availableIds(profile), [old.videoId, kept.videoId]);
      expect(await stagedFile.readAsString(), replacement.videoId);
      final finished = await completeSong(outstanding);

      expect(await manager.waitForOfflineDiscovery(profile), isTrue);
      expect(await availableIds(profile),
          [replacement.videoId, outstanding.videoId]);
      expect(await oldFile.exists(), isFalse);
      expect(await keptFile.readAsString(), kept.videoId);
      expect(await finished.readAsString(), outstanding.videoId);
    });

    test('discards a discovery journal interrupted before admission completed',
        () async {
      await db.deleteDownload(video);
      await reopenDiscoveryManager();
      final profile = db.profileId;
      final old = song('old_mix0001');
      final admitted = song('admit000001');
      final interrupted = song('admit000002');
      expect(await manager.setOfflineDiscovery(profile, [old]), isTrue);
      final retained = await completeSong(old);
      expect(await manager.waitForOfflineDiscovery(profile), isTrue);
      final before = manager.offlineDiscoveryStatus(profile).lastRefresh;

      expect(await manager.setOfflineDiscovery(profile, [admitted]), isTrue);
      await manager.close();
      final row = db.getDownloadByVideoId(admitted.videoId)!;
      final staged = File(await row.effectivePath);
      await staged.writeAsString(admitted.videoId);
      await db.upsertDownload(row.copyWith(downloadComplete: true));
      // A kill after writing the plan and one row leaves the other absent.
      // A file that happened to be readable cannot seal the missing plan.
      await db.saveSetting(SettingsValue(
          'music-offline-discovery',
          jsonEncode({
            'ids': [old.videoId],
            'pending': [admitted.videoId, interrupted.videoId],
            'lastRefresh': before!.toIso8601String(),
          })));
      // This opens a new manager after the simulated process death without
      // allowing the old one to observe or settle the injected journal.
      manager = DownloadManagerCubit(const DownloadManagerState(), _Player(),
          storage: _PrivateMusicProbeStorage(),
          wifiConnected: () async => false);
      expect(await manager.waitForOfflineDiscovery(profile), isTrue);
      expect(await availableIds(profile), [old.videoId]);
      expect(await retained.readAsString(), old.videoId);
      expect(await staged.exists(), isFalse);
      expect(db.getDownloadByVideoId(admitted.videoId), isNull);
      expect(manager.offlineDiscoveryStatus(profile).lastRefresh, before);
    });

    test('a partial replacement fills its missing slot from the old mix',
        () async {
      await db.deleteDownload(video);
      await reopenDiscoveryManager();
      final profile = db.profileId;
      final old = song('last_mix001');
      final other = song('last_mix002');
      final usable = song('next_mix001');
      final failed = song('next_mix002');

      expect(await manager.setOfflineDiscovery(profile, [old, other]), isTrue);
      final retained = await completeSong(old);
      final obsolete = await completeSong(other);
      expect(await manager.waitForOfflineDiscovery(profile), isTrue);

      expect(
          await manager.setOfflineDiscovery(profile, [usable, failed]), isTrue);
      final saved = await completeSong(usable);
      await db.upsertDownload(db
          .getDownloadByVideoId(failed.videoId)!
          .copyWith(downloadFailed: true));
      manager.setVideos();

      expect(await manager.waitForOfflineDiscovery(profile), isTrue);
      expect(await availableIds(profile), [usable.videoId, old.videoId]);
      expect(await saved.readAsString(), usable.videoId);
      expect(await retained.readAsString(), old.videoId);
      expect(await obsolete.exists(), isFalse);
      expect(db.getDownloadByVideoId(failed.videoId), isNull);
    });

    test('discovery cleanup resumes after a crash between commit and deletion',
        () async {
      await db.deleteDownload(video);
      await reopenDiscoveryManager();
      final profile = db.profileId;
      final current = song('journal0001');
      final retired = song('journal0002');
      expect(await manager.setOfflineDiscovery(profile, [current, retired]),
          isTrue);
      await completeSong(current);
      final released = await completeSong(retired);
      expect(await manager.waitForOfflineDiscovery(profile), isTrue);

      await db.saveSetting(SettingsValue(
          'music-offline-discovery',
          jsonEncode({
            'ids': [current.videoId],
            'retired': [retired.videoId],
            'lastRefresh': DateTime.utc(2026).toIso8601String(),
          })));
      await reopenDiscoveryManager();
      expect(await manager.waitForOfflineDiscovery(profile), isTrue);
      expect(await availableIds(profile), [current.videoId]);
      expect(manager.offlineDiscoveryStatus(profile).lastRefresh,
          DateTime.utc(2026));
      expect(await released.exists(), isFalse);
      expect(db.getDownloadByVideoId(retired.videoId), isNull);
    });

    test('keeps a full shelf and reports required staging space', () async {
      await db.deleteDownload(video);
      final kept = song('cap_full001');
      final replacement = song('cap_full002').copyWith(lengthSeconds: 1);
      await reopenDiscoveryManager(budget: () async => kept.videoId.length);
      final profile = db.profileId;
      expect(await manager.setOfflineDiscovery(profile, [kept]), isTrue);
      final old = await completeSong(kept);
      expect(await manager.waitForOfflineDiscovery(profile), isTrue);
      final before = manager.offlineDiscoveryStatus(profile).lastRefresh;

      expect(await manager.setAutomaticOfflineDiscovery(profile, true), isTrue);
      expect(await manager.setOfflineDiscovery(profile, [replacement]), isTrue);
      await manager.setWifiOnly(false);
      expect(await manager.waitForOfflineDiscovery(profile), isTrue);
      expect(await availableIds(profile), [kept.videoId]);
      expect(await old.readAsString(), kept.videoId);
      expect(db.getDownloadByVideoId(replacement.videoId), isNull);
      final state = manager.offlineDiscoveryStatus(profile);
      expect(state.lastRefresh, before);
      expect(state.spaceNeededBytes, greaterThan(0));
      expect(state.automatic, isTrue);
      expect(state.refreshing, isFalse);
    });

    test('Opting out cancels a scheduled replacement and keeps the shelf',
        () async {
      await db.deleteDownload(video);
      await reopenDiscoveryManager();
      final profile = db.profileId;
      final old = song('kept_auto01');
      final incoming = song('next_auto01');
      expect(await manager.setOfflineDiscovery(profile, [old]), isTrue);
      final local = await completeSong(old);
      expect(await manager.waitForOfflineDiscovery(profile), isTrue);
      final last = manager.offlineDiscoveryStatus(profile).lastRefresh;

      await manager.close();
      manager = DownloadManagerCubit(const DownloadManagerState(), _Player(),
          storage: _PrivateMusicProbeStorage(),
          wifiConnected: () async => true,
          discoveryBudgetBytes: () async => 1024 * 1024);
      final requested = Completer<void>();
      final response = Completer<Video>();
      service = _DownloadService((id) {
        expect(id, incoming.videoId);
        requested.complete();
        return response.future;
      });

      expect(await manager.setAutomaticOfflineDiscovery(profile, true), isTrue);
      expect(
          await manager.setOfflineDiscovery(profile, [incoming],
              automatic: true),
          isTrue);
      await requested.future.timeout(const Duration(seconds: 2));
      expect(await availableIds(profile), [old.videoId]);

      expect(
          await manager.setAutomaticOfflineDiscovery(profile, false), isTrue);
      expect(manager.offlineDiscoveryStatus(profile).automatic, isFalse);
      expect(manager.offlineDiscoveryStatus(profile).refreshing, isFalse);
      expect(manager.offlineDiscoveryStatus(profile).lastRefresh, last);
      expect(db.getDownloadByVideoId(incoming.videoId), isNull);
      expect(await local.readAsString(), old.videoId);
      await reopenDiscoveryManager();
      expect(manager.offlineDiscoveryStatus(profile).automatic, isFalse);
      expect(await availableIds(profile), [old.videoId]);
    });

    test('reload scopes selection and readable files to the active profile',
        () async {
      await db.deleteDownload(video);
      await reopenDiscoveryManager();
      final originalId = db.profileId;
      final track = song('discovery06');
      expect(await manager.setOfflineDiscovery(originalId, [track]), isTrue);
      final original = await completeSong(track);
      expect(await manager.waitForOfflineDiscovery(originalId), isTrue);
      expect(await availableIds(originalId), [track.videoId]);
      await original.delete();
      expect(db.getDownloadByVideoId(track.videoId)?.downloadComplete, isTrue);
      expect(await availableIds(originalId), isEmpty);
      await original.writeAsString('original');

      await manager.pauseForProfileSwitch();
      final other = await db.createProfile('Other');
      await db.useProfile(other.id);
      await db.useServer(Server(
          profileId: other.id,
          id: 'other-account',
          url: 'https://instance.invalid'));
      final otherRecord = video.copyWith(
          videoId: track.videoId,
          title: 'Other download',
          profileId: other.id,
          musicMetadata: track.musicMetadata,
          audioOnly: true,
          downloadComplete: true);
      final otherFile = File(await otherRecord.downloadPath);
      await otherFile.writeAsString('other');
      await db.upsertDownload(otherRecord);
      await manager.reloadForProfile();

      expect(manager.offlineDiscoveryIds(other.id), isEmpty);
      expect(manager.offlineDiscoveryIds(originalId), isEmpty);
      expect(await availableIds(originalId), isEmpty);
      expect(await manager.setOfflineDiscovery(originalId, []), isFalse);
      expect(await original.readAsString(), 'original');
      expect(await otherFile.readAsString(), 'other');

      await manager.pauseForProfileSwitch();
      await db.useProfile(originalId);
      await manager.reloadForProfile();
      expect(manager.offlineDiscoveryIds(originalId), [track.videoId]);
      expect(await availableIds(originalId), [track.videoId]);
      expect(await manager.setOfflineDiscovery(originalId, []), isTrue);
      expect(await original.exists(), isFalse);
      expect(await otherFile.readAsString(), 'other');
    });
  });

  test(
      'local file rename updates completed download references across profiles',
      () async {
    const libraryTree = 'content://documents/tree/primary%3AMusic';
    const downloadTree = 'content://documents/tree/primary%3AMusic%2FVidere';
    const beforeId = 'primary%3AMusic%2FVidere%2FOld.mp3';
    const middleId = 'primary%3AMusic%2FVidere%2FMid.mp3';
    const afterId = 'primary%3AMusic%2FVidere%2FNew%20name.mp3';
    const saved = '$downloadTree/document/$beforeId';
    const renamed = '$downloadTree/document/$afterId';
    final library = db;
    final profile = await library.createProfile('Other');
    final other = library.forProfile(profile.id);
    final managed = video.copyWith(
        downloadComplete: true, folderUri: downloadTree, storageUri: saved);
    await library.upsertDownload(managed);
    final pending =
        managed.copyWith(videoId: 'pending', downloadComplete: false);
    await library.upsertDownload(pending);
    final foreign = managed.copyWith(
        videoId: 'foreign',
        storageUri: saved.replaceFirst('documents', 'other'));
    await library.upsertDownload(foreign);
    final exported = managed.copyWith(
        profileId: profile.id,
        folderUri: null,
        storageUri: null,
        exportedMusic: const ExportedMusicCopy(
            downloadTree, saved, MusicDownloadFormat.mp3,
            complete: true));
    await other.upsertDownload(exported);

    final liveUpdate = manager.stream.firstWhere((state) => state.videos.any(
        (download) =>
            download.videoId == managed.videoId &&
            download.storageUri == renamed));
    await reconcileLocalMusicDownloadRename(
        '$libraryTree/document/$beforeId', '$libraryTree/document/$middleId');
    await reconcileLocalMusicDownloadRename(
        '$libraryTree/document/$middleId', '$libraryTree/document/$afterId');
    await liveUpdate;
    // A journal acknowledgement can be interrupted after the transaction.
    await reconcileLocalMusicDownloadRename(
        '$libraryTree/document/$middleId', '$libraryTree/document/$afterId');

    expect(library.getDownloadByVideoId(managed.videoId),
        managed.copyWith(storageUri: renamed));
    expect(library.getDownloadByVideoId(pending.videoId), pending);
    expect(library.getDownloadByVideoId(foreign.videoId), foreign);
    expect(
        other.getDownloadByVideoId(exported.videoId)?.exportedMusic,
        const ExportedMusicCopy(downloadTree, renamed, MusicDownloadFormat.mp3,
            complete: true));
  });

  test('folder selection persists, cancellation and reset preserve old jobs',
      () async {
    messenger.setMockMethodCallHandler(
        storageChannel, (_) async => {'uri': folder, 'name': 'Videre'});
    await manager.chooseFolder();
    await manager.addDownload('12345678901');
    expect(db.getDownloadByVideoId(video.videoId)!.folderUri, isNull);
    expect(db.getDownloadByVideoId('12345678901')!.folderUri, folder);
    await manager.close();
    await openManager();
    expect(manager.state.folderName, 'Videre');
    expect(manager.state.folderUri, folder);
    messenger.setMockMethodCallHandler(storageChannel, (_) async => null);
    await manager.chooseFolder();
    expect(manager.state.folderUri, folder);
    await manager.usePrivateFolder();
    expect(manager.state.folderUri, isNull);
    expect(manager.state.usePrivateStorage, isTrue);
    await manager.close();
    await openManager();
    expect(manager.state.usePrivateStorage, isTrue);
    await manager.useDefaultFolder();
    expect(manager.state.usePrivateStorage, isFalse);
    expect(db.getSettings(downloadFolderSetting), isNull);
    expect(db.getDownloadByVideoId('12345678901')!.folderUri, folder);
  });

  test('only Music defaults to shared storage and legacy picker is cancellable',
      () async {
    const shared = 'content://media/external_primary/audio/media';
    var modern = true;
    var approve = false;
    var picks = 0;
    messenger.setMockMethodCallHandler(storageChannel, (call) async {
      if (call.method == 'sharedMusicFolder') return modern ? shared : null;
      if (call.method == 'pickFolder') {
        picks++;
        return approve ? {'uri': folder, 'name': 'My songs'} : null;
      }
      fail('Unexpected ${call.method}');
    });
    await openAndroidStorageManager();
    Future<bool> queue(String id) => manager.addDownload(id,
        audioOnly: true,
        quality: highestAudioDownloadQuality,
        video: Video(
            videoId: id,
            musicMetadata:
                const MusicMetadata(title: 'Song', artist: 'Artist')));
    expect(await queue('modern'), isTrue);
    expect(db.getDownloadByVideoId('modern')!.folderUri, shared);
    expect(db.getDownloadByVideoId('modern')!.musicFormat,
        MusicDownloadFormat.mp3);
    expect(await manager.addDownload('watch', audioOnly: true), isTrue);
    expect(db.getDownloadByVideoId('watch')!.folderUri, isNull);
    expect(picks, 0);
    modern = false;
    expect(await queue('cancel'), isFalse);
    expect(db.getDownloadByVideoId('cancel'), isNull);
    approve = true;
    expect(await manager.prepareMusicDownloads(), isTrue);
    expect(await queue('approved'), isTrue);
    expect(db.getDownloadByVideoId('approved')!.folderUri, folder);
    await openAndroidStorageManager();
    expect(await queue('another'), isTrue);
    expect(db.getDownloadByVideoId('another')!.folderUri, folder);
    expect(picks, 2);
    expect(manager.state.folderUri, isNull);
  });

  group('separate video and audio download folders', () {
    const clips = {'uri': folder, 'name': 'Clips'};
    const songs = {
      'uri': 'content://documents/tree/primary%3ASongs',
      'name': 'Songs',
    };
    const sharedMusic = 'content://media/external_primary/audio/media';

    Future<void> queueMusic(String id) async {
      expect(
          await manager.addDownload(id,
              audioOnly: true, quality: highestAudioDownloadQuality),
          isTrue);
    }

    String? queuedFolder(String id) => db.getDownloadByVideoId(id)!.folderUri;

    test('both media types capture their own folder when queued', () async {
      final picks = [clips, songs];
      messenger.setMockMethodCallHandler(storageChannel, (call) async {
        expect(call.method, 'pickFolder');
        return picks.removeAt(0);
      });
      await openAndroidStorageManager();
      await manager.chooseFolder();
      await manager.chooseFolder(audioOnly: true);
      await openAndroidStorageManager();
      expect(manager.state.folderName, 'Clips');
      expect(manager.state.audioFolderName, 'Songs');
      expect(await manager.addDownload('clip'), isTrue);
      expect(await manager.addDownload('soundtrack', audioOnly: true), isTrue);
      expect(await manager.prepareMusicDownloads(), isTrue);
      await queueMusic('song');
      expect(queuedFolder('clip'), clips['uri']);
      expect(queuedFolder('soundtrack'), songs['uri']);
      expect(queuedFolder('song'), songs['uri']);

      final paused = db.getDownloadByVideoId('soundtrack')!;
      await manager.pauseDownload(paused);
      final completed = paused.copyWith(
          videoId: 'finished',
          storageUri: "${songs['uri']}/document/finished",
          downloadComplete: true);
      await db.upsertDownload(completed);
      await manager.usePrivateFolder(audioOnly: true);
      expect(await manager.addDownload('voice', audioOnly: true), isTrue);
      await queueMusic('private-song');
      await openAndroidStorageManager();
      expect(manager.state.usePrivateAudioStorage, isTrue);
      expect(manager.state.folderUri, clips['uri']);
      expect(manager.state.pausedVideoIds, contains('soundtrack'));
      expect(db.getDownloadByVideoId('soundtrack'), paused);
      expect(db.getDownloadByVideoId('finished'), completed);
      expect(queuedFolder('song'), songs['uri']);
      expect(queuedFolder('voice'), isNull);
      expect(queuedFolder('private-song'), isNull);
    });

    for (final legacy in [clips, 'private']) {
      test(
          'legacy ${legacy is String ? 'private' : 'custom'} applies to both '
          'until each type changes', () async {
        final encoded = jsonEncode(legacy);
        await db.saveSetting(SettingsValue(downloadFolderSetting, encoded));
        await openAndroidStorageManager();
        final originalUri = legacy is String ? null : folder;
        expect(manager.state.folderUri, originalUri);
        expect(manager.state.audioFolderUri, originalUri);
        expect(manager.state.usePrivateStorage, legacy == 'private');
        expect(manager.state.usePrivateAudioStorage, legacy == 'private');
        expect(db.getSettings(downloadFolderSetting)?.value, encoded);

        messenger.setMockMethodCallHandler(storageChannel, (call) async {
          expect(call.method, 'sharedMusicFolder');
          return sharedMusic;
        });
        await manager.useDefaultFolder(audioOnly: true);
        await openAndroidStorageManager();
        expect(manager.state.folderUri, originalUri);
        expect(manager.state.usePrivateStorage, legacy == 'private');
        expect(manager.state.audioFolderUri, isNull);
        expect(manager.state.usePrivateAudioStorage, isFalse);
        expect(await manager.addDownload('clip'), isTrue);
        expect(await manager.addDownload('voice', audioOnly: true), isTrue);
        await queueMusic('song');
        expect(queuedFolder('clip'), originalUri);
        expect(queuedFolder('voice'), isNull);
        expect(queuedFolder('song'), sharedMusic);
      });
    }

    test('old Android Music grant survives Video edits until Audio is reset',
        () async {
      const replacement = {
        'uri': 'content://documents/tree/primary%3ANewMusic',
        'name': 'New Music'
      };
      await db.saveSetting(SettingsValue(
          downloadFolderSetting, jsonEncode({'musicFolder': songs})));
      await openAndroidStorageManager();
      var picks = 0;
      messenger.setMockMethodCallHandler(storageChannel, (call) async {
        if (call.method == 'sharedMusicFolder') return null;
        expect(call.method, 'pickFolder');
        picks++;
        return picks == 1 ? clips : replacement;
      });
      await manager.chooseFolder();
      await openAndroidStorageManager();
      expect(manager.state.audioFolderUri, isNull);
      expect(await manager.prepareMusicDownloads(), isTrue);
      await queueMusic('song');
      expect(await manager.addDownload('voice', audioOnly: true), isTrue);
      expect(await manager.addDownload('clip'), isTrue);
      expect(queuedFolder('song'), songs['uri']);
      expect(queuedFolder('voice'), isNull);
      expect(queuedFolder('clip'), clips['uri']);
      expect(picks, 1);

      await manager.useDefaultFolder(audioOnly: true);
      await openAndroidStorageManager();
      await queueMusic('new-song');
      expect(picks, 2);
      expect(queuedFolder('new-song'), replacement['uri']);
      expect(queuedFolder('song'), songs['uri']);
      expect(manager.state.folderUri, clips['uri']);
    });

    test('an invalid Audio destination falls back to private independently',
        () async {
      await db.saveSetting(SettingsValue(
          downloadFolderSetting,
          jsonEncode({
            'video': clips,
            'audio': {'uri': 'file:///external/invalid', 'name': 'Invalid'},
          })));
      await openAndroidStorageManager();
      expect(manager.state.folderUri, folder);
      expect(manager.state.audioFolderUri, isNull);
      expect(manager.state.usePrivateAudioStorage, isTrue);
      expect(await manager.addDownload('clip'), isTrue);
      await queueMusic('song');
      expect(queuedFolder('clip'), folder);
      expect(queuedFolder('song'), isNull);
    });

    test('a delayed legacy picker merges with a simultaneous Video change',
        () async {
      final opened = Completer<void>();
      final selected = Completer<Map<String, String>>();
      messenger.setMockMethodCallHandler(storageChannel, (call) async {
        if (call.method == 'sharedMusicFolder') return null;
        expect(call.method, 'pickFolder');
        expect(opened.isCompleted, isFalse);
        opened.complete();
        return selected.future;
      });
      await openAndroidStorageManager();
      final preparing = manager.prepareMusicDownloads();
      await opened.future;
      final videoChange = manager.usePrivateFolder();
      selected.complete(songs);
      expect(await preparing, isTrue);
      await videoChange;
      await openAndroidStorageManager();
      expect(manager.state.usePrivateStorage, isTrue);
      expect(manager.state.usePrivateAudioStorage, isFalse);
      await queueMusic('song');
      expect(queuedFolder('song'), songs['uri']);
    });

    test('resetting Audio discards an older pending Music picker result',
        () async {
      final opened = Completer<void>();
      final stale = Completer<Map<String, String>>();
      var picks = 0;
      messenger.setMockMethodCallHandler(storageChannel, (call) async {
        if (call.method == 'sharedMusicFolder') return null;
        expect(call.method, 'pickFolder');
        if (++picks == 1) {
          opened.complete();
          return stale.future;
        }
        return songs;
      });
      await openAndroidStorageManager();
      final preparing = manager.prepareMusicDownloads();
      await opened.future;
      await manager.useDefaultFolder(audioOnly: true);
      stale.complete(clips);
      expect(await preparing, isFalse);
      await queueMusic('song');
      expect(queuedFolder('song'), songs['uri']);
      expect(picks, 2);
    });

    test('concurrent independent edits persist together across profiles',
        () async {
      await Future.wait([
        manager.usePrivateFolder(),
        manager.usePrivateFolder(audioOnly: true)
      ]);
      await manager.pauseForProfileSwitch();
      final next = await db.createProfile('Second downloader');
      await db.useProfile(next.id);
      await manager.reloadForProfile();
      expect(manager.state.usePrivateStorage, isTrue);
      expect(manager.state.usePrivateAudioStorage, isTrue);
      expect(manager.state.videos, isEmpty);
      await manager.useDefaultFolder(audioOnly: true);
      await manager.pauseForProfileSwitch();
      await db.useProfile('default');
      await manager.reloadForProfile();
      expect(manager.state.usePrivateStorage, isTrue);
      expect(manager.state.usePrivateAudioStorage, isFalse);
      expect(manager.state.videos.single.videoId, video.videoId);
    });
  });

  test(
      'existing private Music export reuses a pending document and preserves the source',
      () async {
    const shared = 'content://media/external_primary/audio/media';
    const row = '$shared/42';
    final encodings = <MusicDownloadFormat>[];
    final previousDestinations = <String?>[];
    final written = <int>[];
    final removed = <String>[];
    var checkedPending = false;
    var failWrite = true;
    messenger.setMockMethodCallHandler(storageChannel, (call) async {
      switch (call.method) {
        case 'sharedMusicFolder':
          return shared;
        case 'prepareDocument':
          expect(call.arguments['folder'], shared);
          expect(call.arguments['name'], endsWith('.mp3'));
          expect(call.arguments['mime'], 'audio/mpeg');
          previousDestinations.add(call.arguments['existing'] as String?);
          return row;
        case 'writeDocument':
          expect(call.arguments['pendingOnly'], isTrue);
          if (failWrite) throw PlatformException(code: 'DOWNLOAD_STORAGE');
          written.addAll(
              await File(call.arguments['source'] as String).readAsBytes());
          return null;
        case 'exportExists':
          if (written.isEmpty) {
            checkedPending = true;
            if (call.arguments['provisional'] != true) {
              throw PlatformException(code: 'DOWNLOAD_STORAGE');
            }
            return false;
          }
          return true;
        case 'deleteDocument':
          removed.add(call.arguments['uri'] as String);
          return null;
        default:
          fail('Unexpected ${call.method}');
      }
    });
    await openAndroidStorageManager(encodings: encodings);
    final original = video.copyWith(
        audioOnly: true,
        downloadComplete: true,
        musicMetadata: const MusicMetadata(title: 'Song', artist: 'Artist'));
    await db.upsertDownload(original);
    final file = File(await original.effectivePath);
    await file.writeAsBytes([9, 8]);
    await expectLater(
        manager.exportMusic(original), throwsA(isA<PlatformException>()));
    expect(db.getDownloadByVideoId(original.videoId)!.exportedMusic!.complete,
        isFalse);
    await openAndroidStorageManager(encodings: encodings);
    failWrite = false;
    expect(
        await Future.wait(
            [manager.exportMusic(original), manager.exportMusic(original)]),
        [true, true]);
    expect(await manager.exportMusic(original), isTrue);
    expect(previousDestinations, [null, row]);
    expect(checkedPending, isTrue);
    expect(encodings, [MusicDownloadFormat.mp3, MusicDownloadFormat.mp3]);
    expect(written, [0, 9, 8]);
    expect(await file.readAsBytes(), [9, 8]);
    expect(db.getDownloadByVideoId(original.videoId)!.storageUri, isNull);
    await manager.deleteVideo(original);
    expect(removed, isEmpty);
  });

  for (final action in ['retry', 'delete', 'change format']) {
    test('interrupted export keeps a published song on $action', () async {
      const shared = 'content://media/external_primary/audio/media';
      const row = '$shared/41';
      const next = '$shared/42';
      final change = action == 'change format';
      final written = <String>[];
      final removed = <String>[];
      messenger.setMockMethodCallHandler(storageChannel, (call) async {
        switch (call.method) {
          case 'sharedMusicFolder':
            return shared;
          case 'exportExists':
            expect(call.arguments['uri'], row);
            return true;
          case 'deleteDocument':
            if (call.arguments['pendingOnly'] != true) {
              removed.add(call.arguments['uri'] as String);
            }
            return null;
          case 'prepareDocument':
            expect(call.arguments['existing'], isNull);
            return next;
          case 'writeDocument':
            written.add(call.arguments['uri'] as String);
            return null;
          default:
            fail('Unexpected ${call.method}');
        }
      });
      await openAndroidStorageManager();
      final original = video.copyWith(
          audioOnly: true,
          downloadComplete: true,
          musicFormat: MusicDownloadFormat.mp3,
          musicMetadata: const MusicMetadata(title: 'Song', artist: 'Artist'),
          exportedMusic: ExportedMusicCopy(shared, row,
              change ? MusicDownloadFormat.m4a : MusicDownloadFormat.mp3));
      await db.upsertDownload(original);
      await File(await original.effectivePath).writeAsBytes([1, 2]);
      if (action == 'delete') {
        expect(await manager.deleteVideo(original), isTrue);
      } else {
        expect(await manager.exportMusic(original), isTrue);
        final copy = db.getDownloadByVideoId(original.videoId)!.exportedMusic!;
        expect(copy.complete, isTrue);
        expect(copy.uri, change ? next : row);
      }
      expect(written, [if (change) next]);
      expect(removed, isEmpty);
    });
  }

  test('export retries only create a copy after confirming it is missing',
      () async {
    const shared = 'content://media/external_primary/audio/media';
    const previous = ExportedMusicCopy(
        shared, '$shared/42', MusicDownloadFormat.mp3,
        complete: true);
    const replacement = '$shared/43';
    bool? exists;
    var creates = 0;
    var writes = 0;
    messenger.setMockMethodCallHandler(storageChannel, (call) async {
      switch (call.method) {
        case 'sharedMusicFolder':
          return shared;
        case 'exportExists':
          expect(call.arguments['uri'], previous.uri);
          expect(call.arguments['folderUri'], shared);
          if (exists == null) throw PlatformException(code: 'DOWNLOAD_STORAGE');
          return exists;
        case 'prepareDocument':
          expect(call.arguments['existing'], isNull);
          creates++;
          return replacement;
        case 'writeDocument':
          expect(call.arguments['uri'], replacement);
          writes++;
          return null;
        default:
          fail('Unexpected ${call.method}');
      }
    });
    await openAndroidStorageManager();
    final original = video.copyWith(
        audioOnly: true,
        musicFormat: MusicDownloadFormat.mp3,
        downloadComplete: true,
        musicMetadata: const MusicMetadata(title: 'Song', artist: 'Artist'),
        exportedMusic: previous);
    await db.upsertDownload(original);
    await File(await original.effectivePath).writeAsBytes([1, 2]);
    await expectLater(
        manager.exportMusic(original), throwsA(isA<PlatformException>()));
    expect(db.getDownloadByVideoId(original.videoId)!.exportedMusic, previous);
    exists = true;
    expect(await manager.exportMusic(original), isTrue);
    expect(creates, 0);
    expect(writes, 0);
    exists = false;
    expect(await manager.exportMusic(original), isTrue);
    expect(creates, 1);
    expect(writes, 1);
    expect(db.getDownloadByVideoId(original.videoId)!.exportedMusic!.uri,
        replacement);
  });

  test(
      'export reads legacy granted documents without modifying or fetching the source',
      () async {
    const shared = 'content://media/external_primary/audio/media';
    const row = '$shared/49';
    final encodings = <MusicDownloadFormat>[];
    String? localInput;
    messenger.setMockMethodCallHandler(storageChannel, (call) async {
      switch (call.method) {
        case 'sharedMusicFolder':
          return shared;
        case 'readDocument':
          expect(call.arguments['uri'], document);
          expect(call.arguments['folderUri'], folder);
          localInput = call.arguments['destination'] as String;
          await File(localInput!).writeAsBytes([4, 6]);
          return null;
        case 'prepareDocument':
          expect(call.arguments['name'], endsWith('.m4a'));
          expect(call.arguments['mime'], 'audio/mp4');
          return row;
        case 'writeDocument':
          expect(call.arguments['uri'], row);
          expect(await File(call.arguments['source'] as String).readAsBytes(),
              [2, 4, 6]);
          return null;
        default:
          fail('Unexpected ${call.method}');
      }
    });
    await openAndroidStorageManager(encodings: encodings);
    await MusicDownloadFormat.m4a.save(db);
    final original = video.copyWith(
        audioOnly: true,
        downloadComplete: true,
        folderUri: folder,
        storageUri: document,
        musicMetadata: const MusicMetadata(title: 'Song', artist: 'Artist'));
    await db.upsertDownload(original);
    expect(await manager.exportMusic(original), isTrue);
    expect(db.getDownloadByVideoId(original.videoId)!.storageUri, document);
    expect(encodings, [MusicDownloadFormat.m4a]);
    expect(await File(localInput!).exists(), isFalse);
  });

  test(
      'edited export verifies audio and keeps a receipt separate from the original',
      () async {
    const shared = 'content://media/external_primary/audio/media';
    final names = <String>[];
    final destinations = <String>[];
    final written = <List<int>>[];
    final removed = <String>[];
    var muxes = 0;
    var outputDuration = const Duration(seconds: 10);
    var stagingCapacity = 1;
    var destinationCapacity = 1000;
    messenger.setMockMethodCallHandler(storageChannel, (call) async {
      switch (call.method) {
        case 'sharedMusicFolder':
          return shared;
        case 'downloadCapacity':
          return {
            'volume': 'volume',
            'availableBytes': call.arguments['pathOrUri'] == shared
                ? destinationCapacity
                : stagingCapacity,
          };
        case 'inspectDocument':
          final index = destinations.indexOf(call.arguments['uri'] as String);
          if (index < 0) return null;
          return {
            'byteLength': written[index].length,
            'sha256': sha256.convert(written[index]).toString(),
          };
        case 'prepareDocument':
          expect(call.arguments['existing'], isNull);
          names.add(call.arguments['name'] as String);
          return '$shared/${names.length}';
        case 'writeDocument':
          destinations.add(call.arguments['uri'] as String);
          written.add(
              await File(call.arguments['source'] as String).readAsBytes());
          return null;
        case 'exportExists':
          return true;
        case 'deleteDocument':
          removed.add(call.arguments['uri'] as String);
          return null;
        default:
          fail('Unexpected ${call.method}');
      }
    });
    await openAndroidStorageManager(
        audioExportProbe: (input, audio, token) async {
      expect(await File(input).exists(), isTrue);
      return (
        duration: input.endsWith('.part')
            ? const Duration(seconds: 10)
            : outputDuration,
        codec: 'mp3',
        streamCount: 1,
      );
    }, audioExportMux: (args, token) async {
      muxes++;
      expect(
          args, containsAllInOrder(['-map', '[edited]', '-c:a', 'libmp3lame']));
      await File(args.last).writeAsBytes([1, 2]);
    });
    final original = video.copyWith(
        audioOnly: true,
        downloadComplete: true,
        musicFormat: MusicDownloadFormat.mp3,
        musicMetadata: const MusicMetadata(title: 'Song', artist: 'Artist'),
        sponsorSegments: [
          SponsorSegment('skip', [2, 5], SponsorSegmentType.sponsor),
        ]);
    await db.upsertDownload(original);
    final file = File(await original.effectivePath);
    await file.writeAsBytes([9, 8]);

    await expectLater(manager.exportMusicWithoutSponsorSegments(original),
        throwsA(isA<DownloadInsufficientSpace>()));
    expect(muxes, 0);
    expect(names, isEmpty);
    stagingCapacity = 1000;

    // Leaving the full duration on output must fail before allocating any copy.
    await expectLater(manager.exportMusicWithoutSponsorSegments(original),
        throwsFormatException);
    expect(names, isEmpty);
    expect(
        db.getDownloadByVideoId(original.videoId)!.editedMusicExport, isNull);

    outputDuration = const Duration(seconds: 7);
    destinationCapacity = 1;
    await expectLater(manager.exportMusicWithoutSponsorSegments(original),
        throwsA(isA<DownloadInsufficientSpace>()));
    expect(names, isEmpty);
    destinationCapacity = 1000;
    expect(await manager.exportMusicWithoutSponsorSegments(original), isTrue);
    final firstEdit =
        db.getDownloadByVideoId(original.videoId)!.editedMusicExport!;
    expect(firstEdit.complete, isTrue);
    expect(firstEdit.editSignature, isNotEmpty);
    expect(db.getDownloadByVideoId(original.videoId)!.exportedMusic, isNull);
    expect(await manager.exportMusic(original), isTrue);
    expect(await manager.exportMusicWithoutSponsorSegments(original), isTrue);
    final originalReceipt =
        db.getDownloadByVideoId(original.videoId)!.exportedMusic!;
    expect(originalReceipt.complete, isTrue);
    expect(originalReceipt.editSignature, isNull);
    expect(names, [contains('_sponsorblock-'), original.fileName]);
    expect(written, [
      [1, 2],
      [9, 8]
    ]);
    expect(muxes, 3);
    expect(await file.readAsBytes(), [9, 8]);

    // A legacy download's bytes can change without a row metadata update.
    // An old receipt cannot suppress creation of an edit of the new input.
    await file.writeAsBytes([9, 7]);
    expect(await manager.exportMusicWithoutSponsorSegments(original), isTrue);
    final latest = db.getDownloadByVideoId(original.videoId)!;
    expect(latest.exportedMusic, originalReceipt);
    expect(latest.editedMusicExport!.editSignature,
        isNot(firstEdit.editSignature));
    expect(names.last, isNot(names.first));
    expect(destinations, ['$shared/1', '$shared/2', '$shared/3']);
    expect(
        await File('${await original.stagingPath}.export-input.part').exists(),
        isFalse);
    expect(await File('${await original.stagingPath}.export.mp3').exists(),
        isFalse);
    expect(await file.readAsBytes(), [9, 7]);
    await manager.deleteVideo(original);
    expect(removed, isEmpty);
  });

  for (final differentRecipe in [false, true]) {
    test(
        'shared audio repairs a published edit (different recipe: $differentRecipe)',
        () async {
      const shared = 'content://media/external_primary/audio/media';
      const source = '$shared/1';
      const partial = '$shared/2';
      const shortWrite = '$shared/3';
      const nextEdit = '$shared/4';
      final previousDestinations = <String?>[];
      final removed = <String>[];
      final written = <String>[];
      var failWrite = true;
      final documents = <String, List<int>>{};
      String? stageInput;
      messenger.setMockMethodCallHandler(storageChannel, (call) async {
        switch (call.method) {
          case 'sharedMusicFolder':
            return shared;
          case 'documentSize':
            expect(call.arguments['uri'], source);
            return 2;
          case 'downloadCapacity':
            return null;
          case 'readDocument':
            expect(call.arguments['uri'], source);
            expect(call.arguments['folderUri'], shared);
            stageInput = call.arguments['destination'] as String;
            await File(stageInput!).writeAsBytes([8, 9]);
            return null;
          case 'prepareDocument':
            expect(call.arguments['name'], contains('_sponsorblock-'));
            previousDestinations.add(call.arguments['existing'] as String?);
            return switch (previousDestinations.length) {
              1 => partial,
              2 => shortWrite,
              _ => nextEdit,
            };
          case 'writeDocument':
            final uri = call.arguments['uri'] as String;
            written.add(uri);
            if (failWrite) throw PlatformException(code: 'DOWNLOAD_STORAGE');
            expect(await File(call.arguments['source'] as String).readAsBytes(),
                [1, 2]);
            documents[uri] = uri == shortWrite ? [1] : [1, 2];
            return null;
          case 'inspectDocument':
            final bytes = documents[call.arguments['uri'] as String];
            if (bytes == null) return null;
            return {
              'byteLength': bytes.length,
              'sha256': sha256.convert(bytes).toString()
            };
          case 'deleteDocument':
            final uri = call.arguments['uri'] as String;
            removed.add(uri);
            documents.remove(uri);
            return null;
          default:
            fail('Unexpected ${call.method}');
        }
      });
      await openAndroidStorageManager(
          audioExportProbe: (input, audio, token) async {
        final isSource = input.endsWith('.part');
        expect(await File(input).readAsBytes(), isSource ? [8, 9] : [1, 2]);
        return (
          duration: Duration(seconds: isSource ? 10 : 7),
          codec: 'mp3',
          streamCount: 1,
        );
      }, audioExportMux: (args, token) async {
        await File(args.last).writeAsBytes([1, 2]);
      });
      final original = video.copyWith(
        audioOnly: true,
        downloadComplete: true,
        musicFormat: MusicDownloadFormat.mp3,
        folderUri: shared,
        storageUri: source,
        musicMetadata: const MusicMetadata(title: 'Song', artist: 'Artist'),
        sponsorSegments: [
          SponsorSegment('skip', [2, 5], SponsorSegmentType.sponsor)
        ],
      );
      await db.upsertDownload(original);
      expect(await manager.exportMusic(original), isFalse);
      await expectLater(manager.exportMusicWithoutSponsorSegments(original),
          throwsA(isA<PlatformException>()));
      final pending =
          db.getDownloadByVideoId(original.videoId)!.incompleteMusicEdit!;
      expect(pending.uri, partial);
      expect(pending.complete, isFalse);
      expect(removed, [partial]);

      failWrite = false;
      await expectLater(manager.exportMusicWithoutSponsorSegments(original),
          throwsFormatException);
      expect(removed, [partial, partial, shortWrite]);
      final afterShortWrite = db.getDownloadByVideoId(original.videoId)!;
      expect(afterShortWrite.incompleteMusicEdit?.uri, shortWrite);
      expect(afterShortWrite.editedMusicExport, isNull);

      // Restore the filesystem state at the boundary after a complete provider
      // write but before its pending receipt was marked complete.
      documents[shortWrite] = [1, 2];
      if (differentRecipe) {
        await db.upsertDownload(afterShortWrite.copyWith(sponsorSegments: [
          SponsorSegment('skip', [3, 6], SponsorSegmentType.sponsor),
        ]));
      }
      expect(await manager.exportMusicWithoutSponsorSegments(original), isTrue);
      final latest = db.getDownloadByVideoId(original.videoId)!;
      expect(latest.editedMusicExport?.uri,
          differentRecipe ? nextEdit : shortWrite);
      expect(latest.editedMusicExport?.complete, isTrue);
      expect(
          latest.editedMusicExport?.editSignature,
          differentRecipe
              ? isNot(pending.editSignature)
              : pending.editSignature);
      expect(documents[shortWrite], [1, 2]);
      expect(latest.exportedMusic, isNull);
      expect(latest.storageUri, source);
      expect(latest.incompleteMusicEdit, isNull);
      expect(previousDestinations, [null, null, if (differentRecipe) null]);
      expect(written, [partial, shortWrite, if (differentRecipe) nextEdit]);
      expect(removed, [partial, partial, shortWrite]);
      expect(await File(stageInput!).exists(), isFalse);
    });
  }

  test('deleting a source can clean up a still pending Android edit', () async {
    const shared = 'content://media/external_primary/audio/media';
    const edited = '$shared/13';
    final removed = <String>[];
    messenger.setMockMethodCallHandler(storageChannel, (call) async {
      switch (call.method) {
        case 'inspectDocument':
          throw PlatformException(code: 'DOWNLOAD_STORAGE');
        case 'exportExists':
          if (call.arguments['provisional'] == true) return false;
          throw PlatformException(code: 'DOWNLOAD_STORAGE');
        case 'deleteDocument':
          removed.add(call.arguments['uri'] as String);
          return null;
        default:
          fail('Unexpected ${call.method}');
      }
    });
    await openAndroidStorageManager();
    final original = video.copyWith(
        audioOnly: true,
        downloadComplete: true,
        musicFormat: MusicDownloadFormat.mp3,
        musicMetadata: const MusicMetadata(title: 'Song', artist: 'Artist'),
        pendingEditedMusicExport: ExportedMusicCopy(
            shared, edited, MusicDownloadFormat.mp3,
            editSignature: 'saved-recipe',
            outputSha256: sha256.convert([1, 2]).toString()));
    await db.upsertDownload(original);
    expect(await manager.deleteVideo(original), isTrue);
    expect(removed, [edited]);
  });

  test('deleting a source preserves an already published provisional edit',
      () async {
    const shared = 'content://media/external_primary/audio/media';
    const source = '$shared/12';
    const edited = '$shared/13';
    final removed = <String>[];
    final digest = sha256.convert([1, 2]).toString();
    var canRead = false;
    messenger.setMockMethodCallHandler(storageChannel, (call) async {
      switch (call.method) {
        case 'inspectDocument':
          expect(call.arguments['uri'], edited);
          expect(call.arguments['folderUri'], shared);
          if (!canRead) throw PlatformException(code: 'DOWNLOAD_STORAGE');
          return {'byteLength': 2, 'sha256': digest};
        case 'exportExists':
          return true;
        case 'deleteDocument':
          removed.add(call.arguments['uri'] as String);
          return null;
        default:
          fail('Unexpected ${call.method}');
      }
    });
    await openAndroidStorageManager();
    final original = video.copyWith(
        folderUri: shared,
        storageUri: source,
        audioOnly: true,
        downloadComplete: true,
        musicFormat: MusicDownloadFormat.mp3,
        musicMetadata: const MusicMetadata(title: 'Song', artist: 'Artist'),
        pendingEditedMusicExport: ExportedMusicCopy(
            shared, edited, MusicDownloadFormat.mp3,
            editSignature: 'saved-recipe', outputSha256: digest));
    await db.upsertDownload(original);

    await expectLater(
        manager.deleteVideo(original), throwsA(isA<PlatformException>()));
    expect(removed, isEmpty);
    canRead = true;
    expect(await manager.deleteVideo(original), isTrue);
    expect(removed, [source]);
    expect(db.getDownloadByVideoId(original.videoId), isNull);
  });

  test(
      'edited receipt commits only for the same saved audio and pending recipe',
      () async {
    const folder = 'content://media/external_primary/audio/media';
    final original = video.copyWith(
        audioOnly: true,
        downloadComplete: true,
        musicMetadata: const MusicMetadata(title: 'Song', artist: 'Artist'));
    final changed = original.copyWith(audioTrackId: 'different');
    const pending = ExportedMusicCopy(
        folder, '$folder/1', MusicDownloadFormat.mp3,
        editSignature: 'first');
    const stale = ExportedMusicCopy(
        folder, '$folder/1', MusicDownloadFormat.mp3,
        editSignature: 'stale', complete: true);
    const finished = ExportedMusicCopy(
        folder, '$folder/1', MusicDownloadFormat.mp3,
        editSignature: 'first', complete: true);
    await db.upsertDownload(original);
    await db.saveDownloadExport(original.videoId, pending,
        expectedSource: original);
    await expectLater(
        db.saveDownloadExport(original.videoId, stale,
            expectedSource: original),
        throwsStateError);
    expect(db.getDownloadByVideoId(original.videoId)!.incompleteMusicEdit,
        pending);
    await db.upsertDownload(changed);
    await expectLater(
        db.saveDownloadExport(original.videoId, finished,
            expectedSource: original),
        throwsStateError);
    expect(
        db.getDownloadByVideoId(original.videoId)!.editedMusicExport, isNull);

    await db.saveDownloadExport(original.videoId, pending,
        expectedSource: changed);
    await db.saveDownloadExport(original.videoId, finished,
        expectedSource: changed);
    expect(
        db.getDownloadByVideoId(original.videoId)!.editedMusicExport, finished);
    expect(
        db.getDownloadByVideoId(original.videoId)!.incompleteMusicEdit, isNull);
    const second = ExportedMusicCopy(
        folder, '$folder/2', MusicDownloadFormat.mp3,
        editSignature: 'second', outputSha256: 'verified');
    await db.saveDownloadExport(original.videoId, second,
        expectedSource: changed);
    final row = db.getDownloadByVideoId(original.videoId)!;
    expect(row.incompleteMusicEdit, second);
    expect(row.editedMusicExport, finished);
    expect(row.exportedMusic, isNull);
  });

  test('audio-only MP4 saves selected language as M4A across a restart',
      () async {
    final paths = <String>[];
    mediaServer!.listen((request) async {
      paths.add(request.uri.path);
      request.response.add([1, 2, 3, 4]);
      await request.response.close();
    });
    final origin = 'http://127.0.0.1:${mediaServer!.port}';
    AdaptiveFormat audio(String language, String type, String encoding) =>
        AdaptiveFormat(null, '128000', null, '$origin/$language', '140', type,
            '4', '1', '', null, encoding, null, null,
            audioTrack: AudioTrack(
                id: language,
                displayName: language,
                audioIsDefault: language == 'en'));
    service =
        _DownloadService((id) async => Video(videoId: id, adaptiveFormats: [
              audio('en', 'audio/webm', 'opus'),
              audio('en', 'audio/mp4', 'aac'),
              audio('es', 'audio/mp4', 'aac')
            ]));
    await manager.deleteVideo(video);
    await manager.addDownloads([video.videoId],
        audioOnly: true, container: DownloadContainer.mp4, audioTrackId: 'es');
    await manager.close();
    await openManager();
    expect(manager.state.videos.single.audioTrackId, 'es');
    await manager.setWifiOnly(false);
    await waitFor((state) => state.videos.single.downloadComplete);
    final completed = db.getDownloadByVideoId(video.videoId)!;
    expect(paths, ['/es']);
    expect(completed.extension, 'm4a');
    expect(completed.mimeType, 'audio/mp4');
    expect(completed.playbackProvenance?.audioOnly, isTrue);
    expect(completed.playbackProvenance?.byteLength, 4);
    expect(completed.playbackProvenance?.sha256,
        sha256.convert([1, 2, 3, 4]).toString());
    expect(completed.playbackProvenance?.defaultAudioTrack, isFalse);
    expect(
        await File(await completed.effectivePath).readAsBytes(), [1, 2, 3, 4]);
  });

  for (final (music, trackId, expected) in [
    (true, null, 'original'),
    (true, 'es.1', 'spanish'),
    (false, null, 'unlabelled'),
  ]) {
    test('audio job selects $expected with Music=$music and track=$trackId',
        () async {
      final paths = <String>[];
      mediaServer!.listen((request) async {
        paths.add(request.uri.path);
        request.response.add([1, 2, 3, 4]);
        await request.response.close();
      });
      final origin = 'http://127.0.0.1:${mediaServer!.port}';
      AdaptiveFormat audio(String path, int bitrate, [AudioTrack? track]) =>
          AdaptiveFormat(null, '$bitrate', null, '$origin/$path', '251',
              'audio/webm', '4', '1', '', null, 'opus', null, null,
              audioTrack: track);
      service = _DownloadService((id) async => Video(
            videoId: id,
            adaptiveFormats: [
              audio('unlabelled', 192000),
              audio(
                  'original',
                  128000,
                  const AudioTrack(
                      id: 'en.1',
                      displayName: 'English',
                      audioIsDefault: true)),
              audio('spanish', 160000,
                  const AudioTrack(id: 'es.1', displayName: 'Spanish')),
            ],
          ));
      await manager.deleteVideo(video);
      await openAndroidStorageManager();
      await manager.usePrivateFolder(audioOnly: true);
      expect(
          await manager.addDownload(video.videoId,
              audioOnly: true,
              quality: music ? highestAudioDownloadQuality : video.quality,
              audioTrackId: trackId),
          isTrue);
      await manager.setWifiOnly(false);
      await waitFor((state) =>
          state.videos.single.downloadComplete ||
          state.videos.single.downloadFailed);

      expect(manager.state.videos.single.downloadComplete, isTrue);
      expect(paths, ['/$expected']);
    });
  }

  for (final (name, hasOriginal, hasProgressive, container) in [
    ('resumes the locked unlabelled track', true, false, DownloadContainer.mp4),
    ('resumes the automatic unlabelled track', true, false, null),
    (
      'rejects a labelled adaptive replacement',
      false,
      false,
      DownloadContainer.mp4
    ),
    (
      'rejects a labelled progressive replacement',
      false,
      true,
      DownloadContainer.mp4
    ),
  ]) {
    test('Music $name after restarting the download queue', () async {
      final requests = <(String, String?)>[];
      mediaServer!.listen((request) async {
        final range = request.headers.value(HttpHeaders.rangeHeader);
        requests.add((request.uri.path, range));
        if (request.uri.path == '/unlabelled' && range == 'bytes=2-') {
          request.response
            ..statusCode = HttpStatus.partialContent
            ..headers.set(HttpHeaders.contentRangeHeader, 'bytes 2-3/4')
            ..add([3, 4]);
        } else {
          request.response.add([9, 9, 9, 9]);
        }
        await request.response.close();
      });
      final account = await db.getCurrentlySelectedServer();
      const labelledDefault =
          AudioTrack(id: 'en.1', displayName: 'English', audioIsDefault: true);
      AdaptiveFormat audio(String path, [AudioTrack? track]) => AdaptiveFormat(
          null,
          '128000',
          null,
          '${account.url}/$path',
          '140',
          'audio/mp4',
          '4',
          '1',
          '',
          'mp4',
          'aac',
          null,
          null,
          audioTrack: track);
      final original = audio('unlabelled');
      final remote = Video(videoId: video.videoId, adaptiveFormats: [
        if (hasOriginal) original,
        if (!hasProgressive) audio('labelled', labelledDefault),
      ], formatStreams: [
        if (hasProgressive)
          FormatStream('${account.url}/combined', '18', 'video/mp4', 'medium',
              'mp4', 'h264', '360p', '360p', null,
              audioTrack: labelledDefault),
      ]);
      service = _DownloadService((_) async => remote);
      await manager.deleteVideo(video);
      await openAndroidStorageManager();
      await manager.usePrivateFolder(audioOnly: true);
      final selection = downloadRenditionSelection(
          DownloadContainer.mp4, null, original, null);
      expect(
          await manager.addDownload(video.videoId,
              audioOnly: true,
              quality: highestAudioDownloadQuality,
              container: container,
              renditionSelection: selection),
          isTrue);
      final queued = db.getDownloadByVideoId(video.videoId)!;
      final part = File('${await queued.stagingPath}.audio.part');
      await part.writeAsBytes([1, 2]);
      final rendition = RenditionIdentity.fromSelection(
          remote.copyWith(adaptiveFormats: [original]), original, account)!;
      await File('${part.path}.identity').writeAsString(jsonEncode([
        queued.profileId,
        account.accountId,
        Uri.parse(account.url).origin,
        queued.videoId,
        rendition.toJson(),
      ]));

      await openAndroidStorageManager();
      await manager.setWifiOnly(false);
      await waitFor((state) =>
          state.videos.single.downloadComplete ||
          state.videos.single.downloadFailed);

      final saved = db.getDownloadByVideoId(video.videoId)!;
      expect(saved.renditionSelection, selection);
      expect(saved.audioTrackId, isNull);
      expect(saved.container, DownloadContainer.mp4);
      expect(saved.downloadComplete, hasOriginal);
      if (hasOriginal) {
        expect(requests, [('/unlabelled', 'bytes=2-')]);
        expect(await File(await saved.effectivePath).readAsBytes(),
            [MusicDownloadFormat.mp3.index, 1, 2, 3, 4]);
      } else {
        expect(requests, isEmpty);
        expect(saved.downloadFailureReason, DownloadFailureReason.formats);
        expect(await part.readAsBytes(), [1, 2]);
      }
    });
  }

  for (final (name, outputFormat, opusBitrate, requested, expected) in const [
    (
      'Music automatic picks higher-bitrate AAC for default MP3 output',
      MusicDownloadFormat.mp3,
      96000,
      null,
      DownloadContainer.mp4
    ),
    (
      'Music automatic picks higher-bitrate Opus for Ogg output',
      MusicDownloadFormat.opus,
      192000,
      null,
      DownloadContainer.webm
    ),
    (
      'explicit M4A source preserves lower-bitrate AAC for M4A output',
      MusicDownloadFormat.m4a,
      192000,
      DownloadContainer.mp4,
      DownloadContainer.mp4
    ),
    (
      'Video audio-only retains WebM with Music metadata',
      null,
      96000,
      null,
      DownloadContainer.webm
    ),
  ]) {
    test('$name after restarting the download queue', () async {
      const media = {
        '/aac': [140],
        '/opus': [251]
      };
      final paths = <String>[];
      mediaServer!.listen((request) async {
        final path = request.uri.path;
        paths.add(path);
        final bytes = media[path];
        if (bytes == null) {
          request.response.statusCode = HttpStatus.notFound;
        } else {
          request.response.add(bytes);
        }
        await request.response.close();
      });
      final origin = 'http://127.0.0.1:${mediaServer!.port}';
      final track = Video(
          videoId: video.videoId,
          musicMetadata: const MusicMetadata(title: 'Song', artist: 'Artist'),
          adaptiveFormats: [
            AdaptiveFormat(null, '160000', null, '$origin/aac', '140',
                'audio/mp4', '1', '1', '', null, 'aac', null, null),
            AdaptiveFormat(null, '$opusBitrate', null, '$origin/opus', '251',
                'audio/webm', '1', '1', '', null, 'opus', null, null),
          ]);
      service = _DownloadService((_) async => track);
      await manager.deleteVideo(video);
      await manager.usePrivateFolder(audioOnly: true);
      final preference = outputFormat ?? MusicDownloadFormat.m4a;
      if (preference != MusicDownloadFormat.mp3) await preference.save(db);
      final added = outputFormat != null
          ? await manager.addDownload(track.videoId,
              audioOnly: true,
              quality: highestAudioDownloadQuality,
              container: requested,
              video: track)
          : await manager.addDownload(track.videoId,
              audioOnly: true, video: track);
      expect(added, isTrue);
      await manager.close();
      final nextPreference = preference == MusicDownloadFormat.mp3
          ? MusicDownloadFormat.m4a
          : MusicDownloadFormat.mp3;
      await nextPreference.save(db);
      final encoderInputs = <List<int>>[];
      final encoderCodecs = <String?>[];
      final encoderArguments = <List<String>>[];
      manager = DownloadManagerCubit(const DownloadManagerState(), _Player(),
          encodeMusic: ({
        required input,
        required output,
        required video,
        required token,
        inputFormat,
        sourceCodec,
      }) async {
        final bytes = await File(input).readAsBytes();
        encoderInputs.add(bytes);
        encoderCodecs.add(sourceCodec);
        encoderArguments.add(musicMuxArguments(
            input: input,
            output: output,
            video: video,
            inputFormat: inputFormat,
            sourceCodec: sourceCodec));
        await File(output).writeAsBytes([7, ...bytes]);
      });
      await manager.addDownloads([]);
      final queued = manager.state.videos.single;
      expect(queued.quality,
          outputFormat != null ? highestAudioDownloadQuality : '720p');
      expect(queued.musicFormat, outputFormat);
      expect(queued.container, requested);
      await manager.setWifiOnly(false);
      await waitFor((state) =>
          state.videos.single.downloadComplete ||
          state.videos.single.downloadFailed);

      final completed = db.getDownloadByVideoId(track.videoId)!;
      final expectedPath = expected == DownloadContainer.mp4 ? '/aac' : '/opus';
      expect(completed.downloadComplete, isTrue);
      expect(paths, [expectedPath]);
      expect(completed.container, expected);
      expect(completed.musicFormat, outputFormat);
      final bytes = media[expectedPath]!;
      if (outputFormat == null) {
        expect(encoderInputs, isEmpty);
      } else {
        expect(encoderInputs, [bytes]);
        expect(encoderCodecs,
            [expected == DownloadContainer.mp4 ? 'aac' : 'opus']);
        expect(
            encoderArguments.single,
            containsAllInOrder([
              '-f',
              expected == DownloadContainer.mp4 ? 'mov' : 'matroska',
              '-i'
            ]));
      }
      final extension = switch (outputFormat) {
        null => 'webm',
        MusicDownloadFormat.mp3 => 'mp3',
        MusicDownloadFormat.opus => 'ogg',
        MusicDownloadFormat.m4a => 'm4a',
      };
      final file = File(await completed.effectivePath);
      expect(file.path, endsWith('.$extension'));
      expect(await file.readAsBytes(),
          outputFormat == null ? bytes : [7, ...bytes]);
    });
  }

  for (final (music, missingAdaptive, fixedMp4) in [
    (false, false, false),
    (true, false, false),
    (true, true, false),
    (false, false, true),
    (true, true, true),
  ]) {
    test(
        'extracts only audio from the selected instance progressive MP4 (Music=$music, unavailable adaptive=$missingAdaptive, fixed MP4=$fixedMp4)',
        () async {
      final requests = <String>[];
      mediaServer!.listen((request) async {
        requests.add(request.uri.path);
        if (request.uri.path == '/unavailable') {
          request.response.statusCode = HttpStatus.gone;
        } else {
          request.response.headers.contentType = ContentType('video', 'mp4');
          request.response.add([1, 2, 3, 4]);
        }
        await request.response.close();
      });
      final origin = 'http://127.0.0.1:${mediaServer!.port}';
      final remote = Video(
          videoId: video.videoId,
          dashUrl: '$origin/manifest',
          adaptiveFormats: [
            if (missingAdaptive)
              AdaptiveFormat(
                  null,
                  '128000',
                  null,
                  '$origin/unavailable',
                  fixedMp4 ? '140' : '251',
                  fixedMp4 ? 'audio/mp4' : 'audio/webm',
                  '4',
                  '1',
                  '',
                  fixedMp4 ? 'mp4' : 'webm',
                  fixedMp4 ? 'aac' : 'opus',
                  null,
                  null),
            if (fixedMp4)
              AdaptiveFormat(
                  null,
                  '96000',
                  null,
                  '$origin/other-container',
                  '251',
                  'audio/webm',
                  '4',
                  '1',
                  '',
                  'webm',
                  'opus',
                  null,
                  null),
          ],
          formatStreams: [
            FormatStream('$origin/combined', '18', 'video/mp4', 'medium', 'mp4',
                'h264', '360p', '360p', null),
          ]);
      final manifestRequests = <Uri>[];
      service = _DownloadService((_) async => remote,
          httpClient: MockClient((request) async {
        manifestRequests.add(request.url);
        return http.Response('No DASH manifest', 404, request: request);
      }));

      const mux = MethodChannel('flutter.arthenica.com/ffmpeg_kit');
      const events = MethodChannel('flutter.arthenica.com/ffmpeg_kit_event');
      late List<String> args;
      messenger.setMockMethodCallHandler(events, (_) async => null);
      messenger.setMockMethodCallHandler(mux, (call) async {
        switch (call.method) {
          case 'ffmpegSession':
            args = List<String>.from(call.arguments['arguments'] as List);
            return {'sessionId': 1};
          case 'ffmpegSessionExecute':
            await File(args.last).writeAsBytes([9, 8]);
            return null;
          case 'abstractSessionGetReturnCode':
            return 0;
          default:
            return null;
        }
      });
      addTearDown(() {
        messenger.setMockMethodCallHandler(events, null);
        messenger.setMockMethodCallHandler(mux, null);
      });
      await manager.deleteVideo(video);
      await manager.usePrivateFolder(audioOnly: true);
      await manager.addDownload(video.videoId,
          audioOnly: true,
          quality: music ? highestAudioDownloadQuality : '720p',
          container: fixedMp4 ? DownloadContainer.mp4 : null,
          musicPolicy: const MusicOfflinePolicy(removeSponsorSegments: false),
          video: music
              ? remote.copyWith(
                  musicMetadata:
                      const MusicMetadata(title: 'Song', artist: 'Artist'))
              : null);
      await manager.setWifiOnly(false);
      await waitFor((state) =>
          state.videos.single.downloadComplete ||
          state.videos.single.downloadFailed);
      final completed = manager.state.videos.single;
      expect(completed.downloadComplete, isTrue);
      expect(completed.extension, music ? 'mp3' : 'm4a');
      expect(completed.playbackProvenance, isNull);
      if (missingAdaptive || fixedMp4) {
        expect(manifestRequests, isEmpty);
      } else {
        expect(manifestRequests.single.origin, origin);
        expect(manifestRequests.single.queryParameters['local'], 'true');
      }
      expect(requests, [if (missingAdaptive) '/unavailable', '/combined']);
      expect(
          args,
          containsAllInOrder([
            '-protocol_whitelist',
            'file',
            '-f',
            'mov',
            '-i',
            '-map',
            '0:a:0',
            '-c:a',
            music ? 'libmp3lame' : 'copy'
          ]));
      expect(await File(await completed.effectivePath).readAsBytes(), [9, 8]);
    });
  }

  test('default audio discovered only in DASH remains downloadable', () async {
    final paths = <String>[];
    mediaServer!.listen((request) async {
      paths.add(request.uri.path);
      request.response.add([1, 2, 3, 4]);
      await request.response.close();
    });
    final origin = 'http://127.0.0.1:${mediaServer!.port}';
    var discoveries = 0;
    service = _DownloadService(
        (id) async => Video(videoId: id, dashUrl: '$origin/manifest'),
        httpClient: MockClient((request) async {
      discoveries++;
      return http.Response('''
<MPD type="static"><Period>
  <AdaptationSet mimeType="audio/mp4" lang="en" label="English">
    <Role value="main"/>
    <Representation id="140" codecs="mp4a.40.2" bandwidth="128000">
      <BaseURL>$origin/audio?clen=4</BaseURL>
      <SegmentBase indexRange="2-3"><Initialization range="0-1"/></SegmentBase>
    </Representation>
  </AdaptationSet>
</Period></MPD>
''', 200, request: request);
    }));
    await manager.deleteVideo(video);
    await manager.addDownload(video.videoId, audioOnly: true);
    await manager.setWifiOnly(false);
    await waitFor((state) =>
        state.videos.single.downloadComplete ||
        state.videos.single.downloadFailed);
    final completed = db.getDownloadByVideoId(video.videoId)!;
    expect(completed.downloadComplete, isTrue);
    expect(discoveries, 1);
    expect(paths, ['/audio']);
    expect(completed.extension, 'm4a');
    expect(
        await File(await completed.effectivePath).readAsBytes(), [1, 2, 3, 4]);
  });

  for (final container in DownloadContainer.values) {
    test(
        'subtitles and chapters are embedded in $container and staging is removed',
        () async {
      const muxChannel = MethodChannel('flutter.arthenica.com/ffmpeg_kit');
      const muxEvents = MethodChannel('flutter.arthenica.com/ffmpeg_kit_event');
      const vtt = 'WEBVTT\n\n00:00:00.000 --> 00:00:01.000\nHola\n';
      final origin = 'http://127.0.0.1:${mediaServer!.port}';
      mediaServer!.listen((request) async {
        request.response.add([1, 2, 3, 4]);
        await request.response.close();
      });
      final isMp4 = container == DownloadContainer.mp4;
      AdaptiveFormat track(bool audio) => AdaptiveFormat(
          null,
          '128000',
          null,
          '$origin/${audio ? 'audio' : 'video'}',
          audio ? '140' : '137',
          '${audio ? 'audio' : 'video'}/${container.name}',
          '4',
          '1',
          '',
          null,
          audio ? (isMp4 ? 'aac' : 'opus') : (isMp4 ? 'h264' : 'vp9'),
          audio ? null : '720p',
          null);
      service = _DownloadService(
          (id) async => Video(
              videoId: id,
              lengthSeconds: 60,
              description: '0:00 Description intro\n0:15 Description topic',
              chapters: isMp4
                  ? const [
                      VideoChapter(
                          title: 'Server chapter',
                          start: Duration(seconds: 10)),
                    ]
                  : const [],
              adaptiveFormats: [track(true), track(false)],
              captions: [Caption('Spanish', 'es', '/captions')]),
          captions: (id, caption, server) async {
        expect(id, video.videoId);
        expect(caption.label, 'Spanish');
        expect(server.url, origin);
        return vtt;
      });
      late List<String> arguments;
      String? subtitlePath;
      String? chapterPath;
      messenger.setMockMethodCallHandler(muxEvents, (_) async => null);
      messenger.setMockMethodCallHandler(muxChannel, (call) async {
        switch (call.method) {
          case 'ffmpegSession':
            arguments = List<String>.from(call.arguments['arguments'] as List);
            subtitlePath =
                arguments.firstWhere((arg) => arg.endsWith('.caption.vtt'));
            expect(await File(subtitlePath!).readAsString(), vtt);
            chapterPath = arguments
                .firstWhere((arg) => arg.endsWith('.chapters.ffmetadata'));
            final metadata = await File(chapterPath!).readAsString();
            expect(
                metadata,
                isMp4
                    ? contains('START=10000\nEND=60000\ntitle=Server chapter')
                    : contains(
                        'START=15000\nEND=60000\ntitle=Description topic'));
            return {'sessionId': 1};
          case 'ffmpegSessionExecute':
            await File(arguments.last).writeAsBytes([1, 2, 3, 4]);
            return null;
          case 'abstractSessionGetReturnCode':
            return 0;
          default:
            return null;
        }
      });
      addTearDown(() {
        messenger.setMockMethodCallHandler(muxEvents, null);
        messenger.setMockMethodCallHandler(muxChannel, null);
      });
      await manager.deleteVideo(video);
      await manager.addDownload(video.videoId,
          container: container, captionLabel: 'Spanish');
      await manager.setWifiOnly(false);
      await waitFor((state) =>
          state.videos.single.downloadComplete &&
          state.downloadProgresses.isEmpty);
      expect(
          arguments,
          containsAllInOrder([
            '-map',
            '0:v:0',
            '-map',
            '1:a:0',
            '-map',
            '2:s:0',
            '-c:s',
            isMp4 ? 'mov_text' : 'webvtt',
          ]));
      expect(arguments, containsAllInOrder(['-map_chapters', '3']));
      expect(await File(subtitlePath!).exists(), isFalse);
      expect(await File(chapterPath!).exists(), isFalse);
      final saved = db.getDownloadByVideoId(video.videoId)!;
      expect(
          saved.chapters!
              .map((chapter) => (chapter.start.inSeconds, chapter.title)),
          isMp4
              ? [(10, 'Server chapter')]
              : [(0, 'Description intro'), (15, 'Description topic')]);
      final offlineSubtitles = File(await saved.subtitlePath);
      expect(await offlineSubtitles.readAsString(), vtt);
      await manager.deleteVideo(saved);
      expect(await offlineSubtitles.exists(), isFalse);
    });
  }

  test('missing selected language fails without downloading a default track',
      () async {
    var requests = 0;
    service =
        _DownloadService((id) => audioVideo(id, onRequest: (_) => requests++));
    await manager.deleteVideo(video);
    await manager.addDownload(video.videoId,
        audioOnly: true, audioTrackId: 'es');
    await manager.setWifiOnly(false);
    await waitFor((state) => state.videos.single.downloadFailed);
    expect(requests, 0);
    expect(manager.state.videos.single.downloadComplete, isFalse);
    expect(manager.state.videos.single.downloadFailureReason,
        DownloadFailureReason.formats);
  });

  test('failed metadata persists only the failure stage and HTTP status',
      () async {
    service = _DownloadService((_) async => throw InvidiousServiceError(
        'upstream-detail-not-for-storage',
        statusCode: 404));
    await manager.setWifiOnly(false);
    await waitFor((state) => state.videos.single.downloadFailed);
    await manager.close();
    await openManager();
    final saved = manager.state.videos.single;
    expect(saved.downloadFailureReason, DownloadFailureReason.metadata);
    expect(saved.downloadFailureHttpStatus, 404);
    expect(saved.toJson().toString(),
        isNot(contains('upstream-detail-not-for-storage')));
  });

  for (final knownSize in [true, false]) {
    test(
        'audio transfer reports received bytes and file preparation, known size: $knownSize',
        () async {
      final finishTransfer = Completer<void>();
      final phases = <DownloadPhase>[];
      final listener = manager.stream.listen((state) {
        final progress = state.downloadProgresses[video.videoId];
        if (progress != null && phases.lastOrNull != progress.phase) {
          phases.add(progress.phase);
        }
      });
      final job = video.copyWith(audioOnly: true);
      await db.upsertDownload(job);
      mediaServer!.listen((request) async {
        request.response.bufferOutput = false;
        if (knownSize) request.response.contentLength = 8;
        request.response.add([1, 2, 3, 4]);
        await request.response.flush();
        await finishTransfer.future;
        request.response.add([5, 6, 7, 8]);
        await request.response.close();
      });
      service =
          _DownloadService((id) async => Video(videoId: id, adaptiveFormats: [
                AdaptiveFormat(
                    null,
                    '128000',
                    null,
                    'http://127.0.0.1:${mediaServer!.port}/audio',
                    '251',
                    'audio/webm',
                    knownSize ? '8' : '',
                    '1',
                    '',
                    'webm',
                    'opus',
                    null,
                    null),
              ]));
      try {
        await manager.setWifiOnly(false);
        await waitFor(
            (state) => state.downloadProgresses[job.videoId]?.count == 4);
        final sample = manager.state.downloadProgresses[job.videoId]!;
        expect(sample.phase, DownloadPhase.transferring);
        expect(sample.percent, knownSize ? 50 : null);
        expect(sample.total, knownSize ? 8 : 0);
      } finally {
        finishTransfer.complete();
      }
      await waitFor((state) =>
          state.videos.single.downloadComplete &&
          state.downloadProgresses.isEmpty);
      await listener.cancel();
      expect(phases, [
        DownloadPhase.preparing,
        DownloadPhase.transferring,
        DownloadPhase.finishing
      ]);
    });
  }

  test('missing selected subtitle fails without discarding the requested track',
      () async {
    var requests = 0;
    service = _DownloadService((id) async {
      final source = await audioVideo(id, onRequest: (_) => requests++);
      return source.copyWith(adaptiveFormats: [
        ...source.adaptiveFormats!,
        AdaptiveFormat(
            null,
            '128000',
            null,
            'http://127.0.0.1:${mediaServer!.port}/video',
            '247',
            'video/webm',
            '8',
            '1',
            '',
            null,
            'vp9',
            '720p',
            null)
      ]);
    });
    await manager.deleteVideo(video);
    await manager.addDownload(video.videoId, captionLabel: 'Spanish');
    await manager.setWifiOnly(false);
    await waitFor((state) => state.videos.single.downloadFailed);
    expect(requests, 0);
    expect(manager.state.videos.single.captionLabel, 'Spanish');
  });

  test('completed external media keeps its URI and frees private staging files',
      () async {
    final audio = video.copyWith(audioOnly: true, folderUri: folder);
    await db.upsertDownload(audio);
    final remote = await audioVideo(audio.videoId);
    service = _DownloadService((_) async => remote);
    List<int>? savedBytes;
    String? deleted;
    messenger.setMockMethodCallHandler(storageChannel, (call) async {
      if (call.method == 'prepareDocument') {
        expect(call.arguments['folder'], folder);
        expect(call.arguments['mime'], 'audio/webm');
        expect(call.arguments['existing'], isNull);
        return document;
      }
      if (call.method == 'writeDocument') {
        expect(db.getDownloadByVideoId(video.videoId)!.storageUri, document);
        expect(
            db.getDownloadByVideoId(video.videoId)!.downloadComplete, isFalse);
        savedBytes =
            await File(call.arguments['source'] as String).readAsBytes();
      }
      if (call.method == 'deleteDocument') {
        deleted = call.arguments['uri'] as String;
      }
      if (call.method == 'inspectDocument') {
        expect(call.arguments['uri'], document);
        expect(call.arguments['folderUri'], folder);
        return {
          'byteLength': savedBytes!.length,
          'sha256': sha256.convert(savedBytes!).toString(),
        };
      }
      return null;
    });
    await manager.setWifiOnly(false);
    await waitFor((state) =>
        state.videos.single.downloadComplete &&
        state.downloadProgresses.isEmpty);
    final completed = db.getDownloadByVideoId(video.videoId)!;
    expect(savedBytes, [0, 1, 2, 3, 4, 5, 6, 7]);
    expect(await completed.effectivePath, document);
    expect(completed.playbackProvenance?.sha256,
        sha256.convert(savedBytes!).toString());
    expect(await File(await audio.downloadPath).exists(), isFalse);
    expect(
        await File('${await audio.downloadPath}.mux.webm').exists(), isFalse);
    await manager.close();
    await openManager();
    expect(await manager.state.videos.single.effectivePath, document);
    await manager.deleteVideo(manager.state.videos.single);
    expect(deleted, document);
    expect(manager.state.videos, isEmpty);
  });

  for (final deleting in [false, true]) {
    test(
        'cancels the active mux and joins it before cleanup (delete: $deleting)',
        () async {
      const muxChannel = MethodChannel('flutter.arthenica.com/ffmpeg_kit');
      const muxEvents = MethodChannel('flutter.arthenica.com/ffmpeg_kit_event');
      final started = Completer<void>();
      final cancelled = Completer<void>();
      final finished = Completer<void>();
      final origin = 'http://127.0.0.1:${mediaServer!.port}';
      mediaServer!.listen((request) async {
        request.response.add([1, 2, 3, 4]);
        await request.response.close();
      });
      AdaptiveFormat track(bool audio) => AdaptiveFormat(
          null,
          '128000',
          null,
          '$origin/${audio ? 'audio' : 'video'}',
          audio ? '251' : '243',
          '${audio ? 'audio' : 'video'}/webm',
          '4',
          '1',
          '',
          'webm',
          audio ? 'opus' : 'vp9',
          audio ? null : '720p',
          null);
      service = _DownloadService((id) async =>
          Video(videoId: id, adaptiveFormats: [track(true), track(false)]));
      late List<String> arguments;
      final cancelledSessions = <int>[];
      messenger.setMockMethodCallHandler(muxEvents, (_) async => null);
      messenger.setMockMethodCallHandler(muxChannel, (call) async {
        switch (call.method) {
          case 'ffmpegSession':
            arguments = List<String>.from(call.arguments['arguments'] as List);
            return {'sessionId': 42};
          case 'ffmpegSessionExecute':
            await File(arguments.last).writeAsBytes([1, 2]);
            started.complete();
            await finished.future;
            return null;
          case 'cancelSession':
            cancelledSessions.add(call.arguments['sessionId'] as int);
            if (!cancelled.isCompleted) cancelled.complete();
            return null;
          case 'cancel':
            fail('A download must not cancel unrelated FFmpeg sessions');
          case 'abstractSessionGetReturnCode':
            return 255;
          default:
            return null;
        }
      });
      Future<void>? stopping;
      try {
        await manager.setWifiOnly(false);
        await started.future.timeout(const Duration(seconds: 5));
        var stopped = false;
        stopping = (deleting
                ? manager.deleteVideo(video)
                : manager.pauseForProfileSwitch())
            .then((_) => stopped = true);
        await cancelled.future.timeout(const Duration(seconds: 1));
        expect(cancelledSessions, isNotEmpty);
        expect(cancelledSessions, everyElement(42));
        expect(stopped, isFalse);
        expect(await File(arguments.last).exists(), isTrue);
        expect(await File('${await video.stagingPath}.audio.part').exists(),
            isTrue);
        finished.complete();
        await stopping.timeout(const Duration(seconds: 2));
        if (deleting) {
          expect(db.getDownloadByVideoId(video.videoId), isNull);
          expect(await File(arguments.last).exists(), isFalse);
        } else {
          final saved = db.getDownloadByVideoId(video.videoId)!;
          expect(saved.downloadComplete, isFalse);
          expect(saved.downloadFailed, isFalse);
          expect(manager.state.pausedVideoIds, contains(video.videoId));
          expect(await File('${await video.stagingPath}.audio.part').exists(),
              isTrue);
        }
      } finally {
        if (!finished.isCompleted) finished.complete();
        await stopping;
        await waitFor((state) => state.downloadProgresses.isEmpty);
        messenger.setMockMethodCallHandler(muxEvents, null);
        messenger.setMockMethodCallHandler(muxChannel, null);
      }
    });
  }

  test('cancellation survives a mux starting after the first cancel request',
      () async {
    const muxChannel = MethodChannel('flutter.arthenica.com/ffmpeg_kit');
    const muxEvents = MethodChannel('flutter.arthenica.com/ffmpeg_kit_event');
    final queued = Completer<void>();
    final start = Completer<void>();
    final finished = Completer<void>();
    final origin = 'http://127.0.0.1:${mediaServer!.port}';
    mediaServer!.listen((request) async {
      request.response.add([1, 2, 3, 4]);
      await request.response.close();
    });
    AdaptiveFormat track(bool audio) => AdaptiveFormat(
        null,
        '128000',
        null,
        '$origin/${audio ? 'audio' : 'video'}',
        audio ? '251' : '243',
        '${audio ? 'audio' : 'video'}/webm',
        '4',
        '1',
        '',
        'webm',
        audio ? 'opus' : 'vp9',
        audio ? null : '720p',
        null);
    service = _DownloadService((id) async =>
        Video(videoId: id, adaptiveFormats: [track(true), track(false)]));
    var running = false;
    var cancellations = 0;
    var cancellationsAfterStart = 0;
    messenger.setMockMethodCallHandler(muxEvents, (_) async => null);
    messenger.setMockMethodCallHandler(muxChannel, (call) async {
      switch (call.method) {
        case 'ffmpegSession':
          return {'sessionId': 44};
        case 'ffmpegSessionExecute':
          queued.complete();
          await start.future;
          // The native executor resets its cancellation flag on startup.
          running = true;
          await finished.future;
          running = false;
          return null;
        case 'cancelSession':
          expect(call.arguments['sessionId'], 44);
          cancellations++;
          if (running) {
            cancellationsAfterStart++;
            if (!finished.isCompleted) finished.complete();
          } else if (!start.isCompleted) {
            start.complete();
          }
          return null;
        case 'cancel':
          fail('A download must not cancel unrelated FFmpeg sessions');
        case 'abstractSessionGetReturnCode':
          return 255;
        default:
          return null;
      }
    });
    Future<void>? stopping;
    try {
      await manager.setWifiOnly(false);
      await queued.future.timeout(const Duration(seconds: 5));
      stopping = manager.pauseForProfileSwitch();
      await stopping.timeout(const Duration(seconds: 2));
      expect(cancellationsAfterStart, greaterThan(0));
      expect(db.getDownloadByVideoId(video.videoId)!.downloadFailed, isFalse);
      expect(manager.state.pausedVideoIds, contains(video.videoId));
      final completedCancellations = cancellations;
      await Future<void>.delayed(const Duration(milliseconds: 250));
      expect(cancellations, completedCancellations,
          reason: 'A joined mux must not leave cancellation retries running');
    } finally {
      if (!start.isCompleted) start.complete();
      if (!finished.isCompleted) finished.complete();
      await stopping;
      await waitFor((state) => state.downloadProgresses.isEmpty);
      messenger.setMockMethodCallHandler(muxEvents, null);
      messenger.setMockMethodCallHandler(muxChannel, null);
    }
  });

  test('cancellation while creating a mux session prevents its execution',
      () async {
    const muxChannel = MethodChannel('flutter.arthenica.com/ffmpeg_kit');
    const muxEvents = MethodChannel('flutter.arthenica.com/ffmpeg_kit_event');
    final creating = Completer<void>();
    final created = Completer<void>();
    final origin = 'http://127.0.0.1:${mediaServer!.port}';
    mediaServer!.listen((request) async {
      request.response.add([1, 2, 3, 4]);
      await request.response.close();
    });
    AdaptiveFormat track(bool audio) => AdaptiveFormat(
        null,
        '128000',
        null,
        '$origin/${audio ? 'audio' : 'video'}',
        audio ? '251' : '243',
        '${audio ? 'audio' : 'video'}/webm',
        '4',
        '1',
        '',
        'webm',
        audio ? 'opus' : 'vp9',
        audio ? null : '720p',
        null);
    service = _DownloadService((id) async =>
        Video(videoId: id, adaptiveFormats: [track(true), track(false)]));
    var executions = 0;
    messenger.setMockMethodCallHandler(muxEvents, (_) async => null);
    messenger.setMockMethodCallHandler(muxChannel, (call) async {
      switch (call.method) {
        case 'ffmpegSession':
          creating.complete();
          await created.future;
          return {'sessionId': 43};
        case 'ffmpegSessionExecute':
          executions++;
          return null;
        case 'abstractSessionGetReturnCode':
          return 255;
        default:
          return null;
      }
    });
    try {
      await manager.setWifiOnly(false);
      await creating.future.timeout(const Duration(seconds: 5));
      await manager.pauseDownload(video);
      created.complete();
      await waitFor((state) => state.downloadProgresses.isEmpty);
      expect(executions, 0);
      expect(db.getDownloadByVideoId(video.videoId)!.downloadFailed, isFalse);
    } finally {
      if (!created.isCompleted) created.complete();
      await waitFor((state) => state.downloadProgresses.isEmpty);
      messenger.setMockMethodCallHandler(muxEvents, null);
      messenger.setMockMethodCallHandler(muxChannel, null);
    }
  });

  test('HD MP4 uses AAC and saves a matching external document across reloads',
      () async {
    const muxChannel = MethodChannel('flutter.arthenica.com/ffmpeg_kit');
    const muxEvents = MethodChannel('flutter.arthenica.com/ffmpeg_kit_event');
    const mp4 = '$folder/document/primary%3AVidere%2Fvideo.mp4';
    const mediaBytes = [1, 2, 3, 4];
    final requests = <String>[];
    mediaServer!.listen((request) async {
      requests.add(request.uri.path);
      request.response.add(mediaBytes);
      await request.response.close();
    });
    final origin = 'http://127.0.0.1:${mediaServer!.port}';
    AdaptiveFormat track(String id, String type, String encoding,
            [String? quality]) =>
        AdaptiveFormat(null, '128000', null, '$origin/$id', id, type,
            '${mediaBytes.length}', '1', '', null, encoding, quality, quality);
    service = _DownloadService((id) async =>
        Video(videoId: id, title: 'Resolved title', adaptiveFormats: [
          track('251', 'audio/webm', 'opus'),
          track('140', 'audio/mp4', 'aac'),
          track('243', 'video/webm', 'vp9', '360p'),
          track('137', 'video/mp4', 'h264', '1080p'),
        ]));

    late List<String> muxArguments;
    messenger.setMockMethodCallHandler(muxEvents, (_) async => null);
    messenger.setMockMethodCallHandler(muxChannel, (call) async {
      switch (call.method) {
        case 'ffmpegSession':
          muxArguments = List<String>.from(call.arguments['arguments'] as List);
          return {'sessionId': 1};
        case 'ffmpegSessionExecute':
          await File(muxArguments.last).writeAsBytes(mediaBytes);
          return null;
        case 'abstractSessionGetReturnCode':
          return 0;
        default:
          return null;
      }
    });
    addTearDown(() {
      messenger.setMockMethodCallHandler(muxEvents, null);
      messenger.setMockMethodCallHandler(muxChannel, null);
    });
    messenger.setMockMethodCallHandler(storageChannel, (call) async {
      switch (call.method) {
        case 'pickFolder':
          return {'uri': folder, 'name': 'Videre'};
        case 'prepareDocument':
          expect(call.arguments['name'], endsWith('.mp4'));
          expect(call.arguments['mime'], 'video/mp4');
          return mp4;
        case 'writeDocument':
          expect(call.arguments['uri'], mp4);
          final saved = db.getDownloadByVideoId(video.videoId)!;
          expect(saved.container, DownloadContainer.mp4);
          expect(saved.downloadComplete, isFalse);
          expect(await File(call.arguments['source'] as String).readAsBytes(),
              mediaBytes);
          return null;
        default:
          return null;
      }
    });

    await manager.deleteVideo(video);
    await manager.chooseFolder();
    expect(await manager.addDownload(video.videoId, quality: '1080p'), isTrue);
    await manager.setWifiOnly(false);
    await waitFor((state) =>
        state.videos.single.downloadComplete &&
        state.downloadProgresses.isEmpty);

    expect(requests, ['/140', '/137']);
    expect(muxArguments.last, endsWith('.mux.mp4'));
    expect(await File(muxArguments.last).exists(), isFalse);
    await manager.close();
    await openManager();
    final completed = manager.state.videos.single;
    expect(completed.container, DownloadContainer.mp4);
    expect(await completed.effectivePath, mp4);
  });

  test('failed folder writes retry the same document instead of duplicating it',
      () async {
    final audio = video.copyWith(audioOnly: true, folderUri: folder);
    await db.upsertDownload(audio);
    final remote = await audioVideo(audio.videoId);
    service = _DownloadService((_) async => remote);
    var writes = 0;
    final previousUris = <String?>[];
    messenger.setMockMethodCallHandler(storageChannel, (call) async {
      if (call.method == 'prepareDocument') {
        previousUris.add(call.arguments['existing'] as String?);
        return document;
      }
      if (call.method == 'writeDocument' && ++writes == 1) {
        throw PlatformException(code: 'DOWNLOAD_STORAGE');
      }
      return null;
    });
    await manager.setWifiOnly(false);
    await waitFor((state) =>
        state.videos.single.downloadFailed && state.downloadProgresses.isEmpty);
    expect(manager.state.videos.single.storageFailed, isTrue);
    expect(manager.state.videos.single.storageUri, document);
    await manager.retryDownload(manager.state.videos.single);
    await waitFor((state) => state.videos.single.downloadComplete);
    expect(previousUris, [null, document]);
    expect(manager.state.videos.single.storageFailed, isFalse);
  });

  test(
      'failed external deletion preserves the record and local files for retry',
      () async {
    final completed = video.copyWith(
        folderUri: folder, storageUri: document, downloadComplete: true);
    await db.upsertDownload(completed);
    manager.setVideos();
    final artwork = File(await completed.thumbnailPath);
    final staging = File('${await completed.downloadPath}.mux.webm');
    await artwork.writeAsBytes([1, 2]);
    await staging.writeAsBytes([3, 4]);
    messenger.setMockMethodCallHandler(storageChannel, (call) async {
      expect(call.method, 'deleteDocument');
      expect(call.arguments['uri'], document);
      throw PlatformException(code: 'DOWNLOAD_STORAGE');
    });

    await expectLater(
        manager.deleteVideo(completed), throwsA(isA<PlatformException>()));
    expect(db.getDownloadByVideoId(video.videoId), completed);
    expect(manager.state.videos.single, completed);
    expect(await artwork.readAsBytes(), [1, 2]);
    expect(await staging.readAsBytes(), [3, 4]);

    messenger.setMockMethodCallHandler(storageChannel, (_) async => null);
    await manager.deleteVideo(completed);
    expect(db.getDownloadByVideoId(video.videoId), isNull);
    expect(manager.state.videos, isEmpty);
    expect(await artwork.exists(), isFalse);
    expect(await staging.exists(), isFalse);
  });

  test('lost folder access fails before fetching media and preserves the job',
      () async {
    await db.upsertDownload(video.copyWith(folderUri: folder));
    var fetched = false;
    service = _DownloadService((_) async {
      fetched = true;
      return Video(videoId: video.videoId);
    });
    messenger.setMockMethodCallHandler(storageChannel,
        (_) async => throw PlatformException(code: 'DOWNLOAD_STORAGE'));
    await manager.setWifiOnly(false);
    await waitFor((state) => state.videos.single.storageFailed);
    expect(fetched, isFalse);
    expect(manager.state.videos.single.downloadComplete, isFalse);
    expect(manager.state.videos.single.folderUri, folder);
  });

  test(
      'delete cancels an external write and removes its newly recorded document',
      () async {
    final audio = video.copyWith(audioOnly: true, folderUri: folder);
    await db.upsertDownload(audio);
    service = _DownloadService((_) => audioVideo(audio.videoId));
    final started = Completer<void>(), cancelled = Completer<void>();
    String? deleted;
    messenger.setMockMethodCallHandler(storageChannel, (call) async {
      if (call.method == 'prepareDocument') return document;
      if (call.method == 'writeDocument') {
        started.complete();
        await cancelled.future;
        throw PlatformException(code: 'DOWNLOAD_STORAGE');
      }
      if (call.method == 'cancelWrite') cancelled.complete();
      if (call.method == 'deleteDocument') {
        deleted = call.arguments['uri'] as String;
      }
      return null;
    });
    await manager.setWifiOnly(false);
    await started.future.timeout(const Duration(seconds: 5));
    await manager.deleteVideo(audio).timeout(const Duration(seconds: 5));
    expect(deleted, document);
    expect(manager.state.videos, isEmpty);
    expect(
        await File('${await audio.downloadPath}.mux.webm').exists(), isFalse);
  });

  for (final (action, stalledMethod) in [
    ('pause', 'writeDocument'),
    ('delete', 'inspectDocument'),
    ('profile', 'writeDocument'),
    ('proxy', 'inspectDocument'),
  ]) {
    test('a held document operation preserves its owner during $action',
        () async {
      final audio = video.copyWith(audioOnly: true, folderUri: folder);
      await db.upsertDownload(audio);
      final remote = await audioVideo(audio.videoId);
      service = _DownloadService((_) async => remote);
      final started = Completer<void>();
      final release = Completer<void>();
      final cancelled = <String>[];
      String? heldId;
      var writes = 0;
      var deletes = 0;
      messenger.setMockMethodCallHandler(storageChannel, (call) async {
        if (call.method == 'prepareDocument') return document;
        if (call.method == 'writeDocument') writes++;
        if (call.method == 'deleteDocument') deletes++;
        if (call.method == 'cancelWrite') {
          cancelled.add(call.arguments['id'] as String);
        }
        if (call.method == stalledMethod && !started.isCompleted) {
          heldId = call.arguments['id'] as String;
          started.complete();
          await release.future;
        }
        return null;
      });
      final owner = db.profileId;
      final proxy = NetworkProxy.instance;
      if (action == 'proxy') {
        await proxy.initialize(saved: '{}', configureNative: false);
      }
      try {
        await manager.setWifiOnly(false);
        await started.future.timeout(const Duration(seconds: 5));
        final Future<dynamic> stop = switch (action) {
          'pause' => manager.pauseDownload(audio),
          'delete' => manager.deleteVideo(audio),
          'profile' => manager.pauseForProfileSwitch(),
          _ => proxy.apply(SocksProxyConfig(enabled: true)),
        };
        await expectLater(stop.timeout(const Duration(seconds: 4)),
            throwsA(isA<DownloadStopPending>()));
        expect(cancelled, contains(heldId));
        expect(db.profileId, owner);
        expect(
            db.getDownloadByVideoId(audio.videoId)!.downloadComplete, isFalse);
        expect(writes, 1);
        expect(deletes, 0);
        release.complete();
        await waitFor((state) => state.downloadProgresses.isEmpty);
        expect(manager.state.pausedVideoIds, contains(audio.videoId));
        expect(manager.state.videos.single.downloadComplete, isFalse);
        if (action == 'proxy') {
          await proxy.apply(SocksProxyConfig(enabled: true));
        }
        if (action == 'delete') {
          expect(await manager.deleteVideo(audio), isTrue);
          expect(deletes, 1);
        } else {
          // Retry explicitly after the late native completion. Only this run
          // may publish the completed record.
          await manager.retryDownload(audio);
          await waitFor((state) => state.videos.single.downloadComplete);
          expect(writes, 2);
        }
      } finally {
        if (!release.isCompleted) release.complete();
        if (action == 'proxy') {
          await proxy.initialize(saved: '{}', configureNative: false);
        }
      }
    });
  }

  test(
      'a delete queued behind a stalled removal expires before touching its file',
      () async {
    final first = video.copyWith(
        downloadComplete: true, folderUri: folder, storageUri: document);
    final second = first.copyWith(videoId: 'next', storageUri: '$document-2');
    await db.upsertDownload(first);
    await db.upsertDownload(second);
    final started = Completer<void>();
    final release = Completer<void>();
    final deleted = <String>[];
    messenger.setMockMethodCallHandler(storageChannel, (call) async {
      if (call.method == 'deleteDocument') {
        deleted.add(call.arguments['uri'] as String);
        if (!started.isCompleted) {
          started.complete();
          await release.future;
        }
      }
      return null;
    });
    try {
      final firstWait = expectLater(
          manager.deleteVideo(first), throwsA(isA<DownloadStopPending>()));
      await started.future;
      final queuedWait = expectLater(
          manager.deleteVideo(second), throwsA(isA<DownloadStopPending>()));
      await Future.wait([firstWait, queuedWait]);
      expect(deleted, [document]);
      release.complete();
      await waitFor(
          (state) => state.videos.every((row) => row.videoId != first.videoId));
      expect(db.getDownloadByVideoId(second.videoId), isNotNull);
      expect(await manager.deleteVideo(second), isTrue);
      expect(deleted, [document, second.storageUri]);
    } finally {
      if (!release.isCompleted) release.complete();
    }
  });

  test('legacy downloads keep their private path and filenames stay portable',
      () async {
    final legacy = DownloadedVideo.fromJson({
      'videoId': video.videoId,
      'title': video.title,
      'lengthSeconds': 12,
      'quality': '720p',
      'downloadComplete': true,
    });
    expect(legacy.storageUri, isNull);
    expect(legacy.folderUri, isNull);
    expect(legacy.musicPolicy, isNull);
    expect(legacy.toJson()['sponsorSegments'], isEmpty);
    expect(await legacy.effectivePath, endsWith('${video.videoId}.mp4'));
    await File(await legacy.downloadPath).writeAsBytes([1]);
    expect(await legacy.effectivePath, await legacy.downloadPath);
    expect(video.copyWith(title: '../Title: a/b').fileName,
        '.._Title_ a_b_${video.videoId}.webm');
    expect(video.copyWith(title: List.filled(200, '🙂').join()).fileName.length,
        lessThan(150));
  });

  final savedSong = video.copyWith(
      audioOnly: true,
      downloadComplete: true,
      accountId: 'original-account',
      musicMetadata: const MusicMetadata(title: 'Saved song', artist: 'Artist'),
      sponsorSegments: [
        SponsorSegment('skip', [0, 2], SponsorSegmentType.musicOffTopic)
      ]);

  test('missing completed private audio becomes an explicit retry', () async {
    await db.upsertDownload(savedSong);
    manager.setVideos();

    expect(await manager.verifyPlaybackFile(savedSong), isFalse);
    final unavailable =
        savedSong.copyWith(downloadComplete: false, downloadFailed: true);
    expect(manager.state.videos.single.toJson(), unavailable.toJson());
    expect(manager.canPlayAll(), isFalse);

    await manager.retryDownload(unavailable);
    expect(manager.state.videos.single.toJson(),
        unavailable.copyWith(downloadFailed: false).toJson());
    expect(manager.state.waitingForWifi, isTrue);
  });

  test('missing shared media becomes retryable and keeps its document owner',
      () async {
    final saved = savedSong.copyWith(folderUri: folder, storageUri: document);
    await db.upsertDownload(saved);
    manager.setVideos();
    messenger.setMockMethodCallHandler(storageChannel, (call) async {
      expect(call.method, 'isDocumentPlayable');
      expect(call.arguments, {'uri': document, 'folderUri': folder});
      return false;
    });

    expect(await manager.verifyPlaybackFile(saved), isFalse);
    final failed = manager.state.videos.single;
    expect(failed.downloadComplete, isFalse);
    expect(failed.downloadFailed, isTrue);
    expect(failed.folderUri, folder);
    expect(failed.storageUri, document);
    expect(failed.accountId, saved.accountId);
    await manager.retryDownload(failed);
    expect(manager.state.videos.single.downloadFailed, isFalse);
  });

  test('missing public Music files retry in their original collection',
      () async {
    const collection = 'content://media/external_primary/audio/media';
    final song = savedSong.copyWith(storageUri: '$collection/42');
    await db.upsertDownload(song);
    manager.setVideos();
    messenger.setMockMethodCallHandler(storageChannel, (_) async => false);
    expect(await manager.verifyPlaybackFile(song), isFalse);
    final retryable = db.getDownloadByVideoId(song.videoId)!;
    expect(retryable.downloadFailed, isTrue);
    expect(retryable.folderUri, collection);
    expect(retryable.storageUri, isNull);
  });

  test('retry recovers the encoded folder of a legacy shared download',
      () async {
    const tree = 'content://storage.provider/tree/primary%3AMusic%2FSaved';
    const uri = '$tree/document/primary%3AMusic%2FSaved%2Fsong.m4a';
    final saved = savedSong.copyWith(storageUri: uri);
    await db.upsertDownload(saved);
    manager.setVideos();
    messenger.setMockMethodCallHandler(storageChannel, (call) async {
      expect(call.method, 'isDocumentPlayable');
      expect(call.arguments, {'uri': uri, 'folderUri': null});
      return false;
    });

    expect(await manager.verifyPlaybackFile(saved), isFalse);
    final retryable = db.getDownloadByVideoId(saved.videoId)!;
    expect(retryable.downloadFailed, isTrue);
    expect(retryable.folderUri, tree);
    expect(retryable.storageUri, uri);
    await manager.retryDownload(retryable);
    expect(manager.state.videos.single.folderUri, tree);
  });

  test(
      'unavailable document provider preserves completed media for another try',
      () async {
    final saved = savedSong.copyWith(folderUri: folder, storageUri: document);
    await db.upsertDownload(saved);
    manager.setVideos();
    messenger.setMockMethodCallHandler(storageChannel,
        (_) async => throw PlatformException(code: 'DOWNLOAD_STORAGE'));
    await expectLater(
        manager.verifyPlaybackFile(saved), throwsA(isA<PlatformException>()));
    expect(db.getDownloadByVideoId(saved.videoId)?.toJson(), saved.toJson());
    messenger.setMockMethodCallHandler(storageChannel, (_) async => true);
    expect(await manager.verifyPlaybackFile(saved), isTrue);
  });

  test('late shared-file check cannot invalidate a replacement record',
      () async {
    final saved = savedSong.copyWith(folderUri: folder, storageUri: document);
    await db.upsertDownload(saved);
    manager.setVideos();
    final started = Completer<void>();
    final missing = Completer<bool>();
    messenger.setMockMethodCallHandler(storageChannel, (_) async {
      started.complete();
      return missing.future;
    });
    final checking = manager.verifyPlaybackFile(saved);
    await started.future;
    final replacement = saved.copyWith(storageUri: '${document}2');
    await db.upsertDownload(replacement);
    missing.complete(false);
    expect(await checking, isFalse);
    expect(
        db.getDownloadByVideoId(saved.videoId)?.toJson(), replacement.toJson());
  });

  for (final interrupted in [false, true]) {
    test('verify missing files publishes one update (interrupted $interrupted)',
        () async {
      final rows = [
        for (final id in ['lost-one', 'lost-two', 'ready'])
          video.copyWith(videoId: id, downloadComplete: true),
      ];
      for (final row in rows) {
        await db.upsertDownload(row);
      }
      await File(await rows.last.effectivePath).writeAsBytes([1]);
      manager.setVideos();
      final updates = <int>[];
      final listener = manager.stream.listen((state) =>
          updates.add(state.videos.where((row) => row.downloadFailed).length));
      addTearDown(listener.cancel);

      Iterable<DownloadedVideo> requested() sync* {
        yield* rows;
        if (interrupted) throw StateError('Selection interrupted');
      }

      var lookups = 0;
      messenger.setMockMethodCallHandler(pathProvider, (_) async {
        lookups++;
        return documentsDirectory.path;
      });
      final result = manager.availableForPlayback(requested());
      if (interrupted) {
        await expectLater(result, throwsStateError);
      } else {
        expect((await result).single.videoId, 'ready');
      }
      await Future<void>.delayed(Duration.zero);
      expect(updates, [2]);
      expect(lookups, 1);
      expect(
          manager.state.videos
              .singleWhere((row) => row.videoId == 'ready')
              .downloadComplete,
          isTrue);
    });
  }

  test('Play All continues past an unavailable shared-folder provider',
      () async {
    final local = savedSong.copyWith(videoId: 'local-file');
    await db.upsertDownload(
        savedSong.copyWith(folderUri: folder, storageUri: document));
    await db.upsertDownload(local);
    await File(await local.effectivePath).writeAsBytes([1, 2]);
    manager.setVideos();
    messenger.setMockMethodCallHandler(storageChannel,
        (_) async => throw PlatformException(code: 'DOWNLOAD_STORAGE'));
    await manager.playAll();
    expect(
        (manager.player as _Player)
            .playback
            .single
            .map((item) => item.toJson()),
        [local.toJson()]);
    expect(
        db.getDownloadByVideoId(savedSong.videoId)?.downloadComplete, isTrue);
  });

  test('exporting a missing private file reports that nothing was copied',
      () async {
    await db.upsertDownload(savedSong);
    manager.setVideos();
    expect(await manager.copyToDownloadFolder(savedSong), isFalse);
  });

  test('a legacy Downloads selection follows chapters backfilled by Watch',
      () async {
    final saved = video.copyWith(downloadComplete: true);
    await db.upsertDownload(saved);
    final file = File(await saved.effectivePath);
    await file.writeAsBytes([1, 2, 3]);
    manager.setVideos();
    final snapshot = manager.state.videos.single;
    expect(snapshot.chapters, isNull);
    const chapters = [VideoChapter(title: 'Intro', start: Duration.zero)];
    await db.backfillDownloadChapters(snapshot, chapters);
    expect(await manager.verifyPlaybackFile(snapshot), isTrue);
    final selection = snapshot.copyWith(
        queueEntryId: 'second-occurrence',
        explicitMusicDownload: 'selected-rendition');
    final ready = (await manager.availableForPlayback([selection])).single;
    expect(ready.queueEntryId, selection.queueEntryId);
    expect(ready.explicitMusicDownload, selection.explicitMusicDownload);
    expect(ready.chapters?.single.title, 'Intro');
    final destination =
        await Directory(p.join(documentsDirectory.path, 'export')).create();
    final platform = DownloadsfolderPlatform.instance;
    DownloadsfolderPlatform.instance = _TestDownloadFolder(destination);
    addTearDown(() => DownloadsfolderPlatform.instance = platform);
    expect(await manager.copyToDownloadFolder(snapshot), isTrue);
    final copy = destination.listSync().whereType<File>().single;
    expect(await copy.readAsBytes(), [1, 2, 3]);
    await manager.playAll();
    final played = (manager.player as _Player).playback.single.single;
    expect(played.chapters?.single.title, 'Intro');
    expect(db.getDownloadByVideoId(saved.videoId)?.chapters?.single.title,
        'Intro');

    // Losing the file must retain the metadata Watch already stored.
    await file.delete();
    expect(await manager.verifyPlaybackFile(snapshot), isFalse);
    final missing = db.getDownloadByVideoId(saved.videoId)!;
    expect(missing.downloadFailed, isTrue);
    expect(missing.chapters?.single.title, 'Intro');
  });

  for (final replace in [false, true]) {
    test(
        replace
            ? 'a missing-file write queued behind a replacement leaves it playable'
            : 'a missing-file write queued behind Watch keeps the committed chapters',
        () async {
      final saved = video.copyWith(
          downloadComplete: true, folderUri: folder, storageUri: document);
      await db.upsertDownload(saved);
      manager.setVideos();
      final snapshot = manager.state.videos.single;
      final checking = Completer<void>();
      final playable = Completer<bool>();
      messenger.setMockMethodCallHandler(storageChannel, (_) {
        checking.complete();
        return playable.future;
      });
      final verifying = manager.verifyPlaybackFile(snapshot);
      await checking.future;

      final holding = Completer<void>();
      final release = Completer<void>();
      final lock = (db as SembastSqfDb).db.transaction((_) async {
        holding.complete();
        await release.future;
      });
      await holding.future;
      final replacement = saved.copyWith(storageUri: '${document}2');
      final change = replace
          ? db.upsertDownload(replacement)
          : db.backfillDownloadChapters(snapshot,
              const [VideoChapter(title: 'Intro', start: Duration.zero)]);
      playable.complete(false);
      // Let the mocked platform response enqueue the missing-file write.
      await Future<void>.delayed(Duration.zero);
      release.complete();
      await lock;
      await change;
      expect(await verifying, isFalse);
      final current = db.getDownloadByVideoId(saved.videoId)!;
      if (replace) {
        expect(current.toJson(), replacement.toJson());
      } else {
        expect(current.downloadFailed, isTrue);
        expect(current.chapters?.single.title, 'Intro');
      }
    });
  }

  test('a conflicting known chapter list is a different Downloads selection',
      () async {
    final old = video.copyWith(
        downloadComplete: true,
        chapters: const [VideoChapter(title: 'Old', start: Duration.zero)]);
    await db.upsertDownload(old);
    await File(await old.effectivePath).writeAsBytes([1]);
    manager.setVideos();
    final snapshot = manager.state.videos.single;
    await db.upsertDownload(old.copyWith(
        chapters: const [VideoChapter(title: 'New', start: Duration.zero)]));
    expect(await manager.verifyPlaybackFile(snapshot), isFalse);
    expect(db.getDownloadByVideoId(old.videoId)?.chapters?.single.title, 'New');
  });

  test('Play all skips missing private media and keeps valid legacy files',
      () async {
    final legacyMp4 =
        video.copyWith(videoId: 'legacy-mp4', downloadComplete: true);
    final song = savedSong.copyWith(videoId: 'saved-song');
    final external = video.copyWith(
        videoId: 'external', downloadComplete: true, storageUri: document);
    messenger.setMockMethodCallHandler(storageChannel, (call) async {
      expect(call.method, 'isDocumentPlayable');
      expect(call.arguments['uri'], document);
      return true;
    });
    for (final download in [savedSong, legacyMp4, external]) {
      await db.upsertDownload(download);
    }
    final database = db as SembastSqfDb;
    await database.downloadedVideosStore
        .record(song.videoId)
        .put(database.db, song.copyWith(videoId: 'old-embedded-id').toJson());
    await File(await legacyMp4.effectivePath).writeAsBytes([1]);
    await File(await song.effectivePath).writeAsBytes([1]);
    manager.setVideos();

    expect(await manager.verifyPlaybackFile(song), isTrue);
    await manager.playAll();

    final player = manager.player as _Player;
    expect(
        player.playback.single.map((item) => item.toJson()),
        unorderedEquals(
            [legacyMp4.toJson(), song.toJson(), external.toJson()]));
    expect(db.getDownloadByVideoId(savedSong.videoId)?.downloadFailed, isTrue);
  });

  test('a private file check cannot mark a replacement record missing',
      () async {
    await db.upsertDownload(savedSong);
    manager.setVideos();
    final requestedPath = Completer<void>();
    final providePath = Completer<String>();
    messenger.setMockMethodCallHandler(pathProvider, (_) {
      requestedPath.complete();
      return providePath.future;
    });

    final pending = manager.verifyPlaybackFile(savedSong);
    await requestedPath.future.timeout(const Duration(seconds: 2));
    final replacement = savedSong.copyWith(
        musicMetadata:
            const MusicMetadata(title: 'Replacement', artist: 'Artist'));
    await db.upsertDownload(replacement);
    providePath.complete(documentsDirectory.path);

    expect(await pending, isFalse);
    expect(
        db.getDownloadByVideoId(video.videoId)?.toJson(), replacement.toJson());
  });

  test('different people keep separate files for the same video', () async {
    final other = video.copyWith(profileId: 'another-person');
    final originalMedia = File(await video.downloadPath);
    final otherMedia = File(await other.downloadPath);
    expect(otherMedia.path, isNot(originalMedia.path));
    expect(await other.thumbnailPath, isNot(await video.thumbnailPath));
    await originalMedia.writeAsString('original');
    await otherMedia.writeAsString('other');
    await otherMedia.delete();
    expect(await originalMedia.readAsString(), 'original');

    for (final id in ['../outside', r'..\outside', '', 'a' * 129]) {
      await expectLater(video.copyWith(profileId: id).downloadPath,
          throwsA(isA<FormatException>()));
    }
  });

  test('pause survives restart and resume keeps the queued job', () async {
    await manager.pauseDownload(video);
    await manager.close();
    await openManager();
    expect(manager.state.pausedVideoIds, contains(video.videoId));
    await manager.retryDownload(video);
    expect(manager.state.pausedVideoIds, isEmpty);
    expect(manager.state.videos.single, video);
    expect(manager.state.waitingForWifi, true);
  });

  test('stale retry actions preserve completed downloads', () async {
    final completed = video.copyWith(
        title: 'Resolved title', downloadComplete: true, audioOnly: true);
    await db.upsertDownload(completed);
    manager.setVideos();

    await manager.retryDownload(video);

    expect(db.getDownloadByVideoId(video.videoId), completed);
    expect(manager.state.videos.single, completed);
  });

  test('stale retry actions cannot recreate deleted downloads', () async {
    await manager.deleteVideo(video);

    await manager.retryDownload(video);

    expect(db.getDownloadByVideoId(video.videoId), isNull);
    expect(manager.state.videos, isEmpty);
  });

  test('stale pause cannot stall a removed download on re-add', () async {
    await reopenWifiManager(const Stream.empty());
    expect(await manager.deleteVideo(video), isTrue);
    await manager.pauseDownload(video);
    await reopenWifiManager(const Stream.empty());
    expect(await manager.addDownload(video.videoId), isTrue);
    expect(manager.state.pausedVideoIds, isEmpty);
  });

  test('download controls expire on profile reload', () async {
    await reopenWifiManager(const Stream.empty());
    final beforeReload = manager.captureDownloadControl(video);
    expect(beforeReload(), isTrue);
    await manager.reloadForProfile();
    expect(beforeReload(), isFalse);
    expect(manager.captureDownloadControl(video)(), isTrue);
  });

  for (final action in ['pause', 'retry']) {
    test('stale $action cannot change a replacement Music job', () async {
      await reopenWifiManager(const Stream.empty());
      final old = video.copyWith(audioOnly: true, notificationTicket: 'old');
      await db.upsertDownload(old);
      final replacement = old.copyWith(
          notificationTicket: 'new', downloadFailed: action == 'retry');
      await db.upsertDownload(replacement);
      manager.setVideos();
      if (action == 'pause') {
        await manager.pauseDownload(old);
      } else {
        await manager.retryDownload(old);
      }
      expect(manager.state.pausedVideoIds, isEmpty);
      expect(db.getDownloadByVideoId(video.videoId), replacement);
    });
  }

  group('single download deletion', () {
    test('account binding preserves new labels and never revives deleted jobs',
        () async {
      // This test owns the claim. Keep Android's Wi-Fi worker paused.
      await reopenWifiManager(const Stream.empty());
      final updated = video.copyWith(title: 'New title');
      await db.upsertDownload(updated);
      final claimed = updated.copyWith(accountId: 'first');
      expect(await db.bindQueuedDownloadAccount(video, 'first'), claimed);
      expect(await db.bindQueuedDownloadAccount(video, 'second'), isNull);
      expect(db.getDownloadByVideoId(video.videoId), claimed);
      await db.deleteDownload(claimed);
      expect(await db.bindQueuedDownloadAccount(video, 'first'), isNull);
      expect(db.getDownloadByVideoId(video.videoId), isNull);
    });

    test('resuming a legacy job cannot overwrite a completed replacement',
        () async {
      final wifi = StreamController<bool>(sync: true);
      addTearDown(wifi.close);
      await reopenWifiManager(wifi.stream);
      await waitFor((s) => s.waitingForWifi);
      var requests = 0;
      mediaServer!.listen((request) {
        requests++;
        request.response.statusCode = HttpStatus.forbidden;
        unawaited(request.response.close());
      });
      final published = video.copyWith(
          downloadComplete: true, completedAt: DateTime.utc(2026, 1, 2));
      // Start account resolution, then queue a newer write before it returns.
      wifi.add(true);
      expect(manager.state.downloadProgresses, contains(video.videoId));
      await db.upsertDownload(published);
      await waitFor((s) => s.downloadProgresses.isEmpty);
      expect(requests, 0);
      expect(db.getDownloadByVideoId(video.videoId), published);
      expect(manager.state.videos, [published]);
    });

    test('a menu cannot delete an identical job re-enqueued while open',
        () async {
      const catalog = Video(videoId: 'another-video', title: 'Another video');
      Future<bool> enqueue() =>
          manager.addDownload(catalog.videoId, video: catalog);
      expect(await enqueue(), isTrue);
      final original = db.getDownloadByVideoId(catalog.videoId)!;
      final remove = manager.captureVideoDeletion(original);
      final current = manager.captureDownloadControl(original);
      expect(current(), isTrue);
      expect(await manager.deleteVideo(original), isTrue);
      expect(await enqueue(), isTrue);
      final replacement = db.getDownloadByVideoId(catalog.videoId)!;
      expect(replacement.toJson(), original.toJson());

      expect(current(), isFalse);
      expect(manager.captureDownloadControl(replacement)(), isTrue);
      expect(await remove(), isFalse);
      expect(db.getDownloadByVideoId(catalog.videoId), replacement);
      expect(await manager.captureVideoDeletion(replacement)(), isTrue);
    });

    test('a menu still removes the same job after publication', () async {
      final queued = video.copyWith(folderUri: folder);
      await db.upsertDownload(queued);
      final remove = manager.captureVideoDeletion(queued);
      final completed = queued.copyWith(
          title: 'Resolved',
          downloadComplete: true,
          completedAt: DateTime.utc(2026, 1, 2),
          storageUri: document);
      await db.upsertDownload(completed);
      manager.setVideos();
      final removed = <String>[];
      messenger.setMockMethodCallHandler(storageChannel, (call) async {
        expect(call.method, 'deleteDocument');
        removed.add(call.arguments['uri'] as String);
        return null;
      });

      expect(await remove(), isTrue);
      expect(removed, [document]);
      expect(db.getDownloadByVideoId(video.videoId), isNull);
    });

    test('a stale completed row cannot remove the replacement document',
        () async {
      final first = video.copyWith(
          downloadComplete: true,
          completedAt: DateTime.utc(2026, 1, 1),
          folderUri: folder,
          storageUri: document);
      await db.upsertDownload(first);
      manager.setVideos();
      final stale = manager.state.videos.single;
      final remove = manager.captureVideoDeletion(stale);
      final replacement = first.copyWith(
          completedAt: DateTime.utc(2026, 1, 2),
          storageUri: '$document.replacement');
      await db.upsertDownload(replacement);
      manager.setVideos();
      final removed = <String>[];
      messenger.setMockMethodCallHandler(storageChannel, (call) async {
        expect(call.method, 'deleteDocument');
        removed.add(call.arguments['uri'] as String);
        return null;
      });

      expect(await remove(), isFalse);
      expect(await manager.deleteVideo(stale), isFalse);
      expect(removed, isEmpty);
      expect(db.getDownloadByVideoId(video.videoId), replacement);
      expect(manager.state.videos, [replacement]);
      expect(await manager.deleteVideo(replacement), isTrue);
      expect(removed, [replacement.storageUri]);
    });

    test('a stale private download cannot remove new bytes at the same path',
        () async {
      final first = video.copyWith(
          downloadComplete: true, completedAt: DateTime.utc(2026, 1, 1));
      final replacement = first.copyWith(completedAt: DateTime.utc(2026, 1, 2));
      await db.upsertDownload(replacement);
      manager.setVideos();
      final media = File(await replacement.downloadPath);
      await media.writeAsBytes([4, 5, 6]);

      expect(await manager.deleteVideo(first), isFalse);
      expect(await media.readAsBytes(), [4, 5, 6]);
      expect(db.getDownloadByVideoId(video.videoId), replacement);
    });
  });

  group('deleteDownloadSelection', () {
    test('removes confirmed finished and paused downloads and keeps new jobs',
        () async {
      final completed = video.copyWith(downloadComplete: true);
      final queued = video.copyWith(videoId: 'queued-audio', audioOnly: true);
      final finishing =
          video.copyWith(videoId: 'finishing-video', folderUri: folder);
      await db.upsertDownload(completed);
      await db.upsertDownload(queued);
      await db.upsertDownload(finishing);
      manager.setVideos();
      await manager.pauseDownload(queued);
      expect(manager.state.pausedVideoIds, contains(queued.videoId));

      final media = File(await completed.downloadPath);
      final partial = File('${await queued.stagingPath}.audio.part');
      await media.writeAsBytes([1, 2, 3]);
      await partial.writeAsBytes([4, 5]);
      final approval = manager.captureDownloadDeletion([
        completed,
        queued,
        queued,
        queued.copyWith(profileId: 'other'),
        finishing,
      ]);
      expect(approval.count, 3);

      await db.upsertDownload(
          finishing.copyWith(downloadComplete: true, storageUri: document));
      final added = video.copyWith(videoId: 'added-after-prompt');
      await db.upsertDownload(added);
      manager.setVideos();
      final removedDocuments = <String>[];
      messenger.setMockMethodCallHandler(storageChannel, (call) async {
        expect(call.method, 'deleteDocument');
        removedDocuments.add(call.arguments['uri'] as String);
        return null;
      });
      expect(
          await manager.deleteDownloadSelection(approval,
              isCurrent: () => true),
          3);
      expect(removedDocuments, [document]);
      expect(db.getAllDownloads(), [added]);
      expect(manager.state.videos, [added]);
      expect(manager.state.pausedVideoIds, isEmpty);
      expect(await media.exists(), isFalse);
      expect(await partial.exists(), isFalse);
    });

    test('cannot remove an identical Watch job re-added after approval',
        () async {
      const catalog = Video(videoId: 'another-video', title: 'Another video');
      Future<bool> enqueue() =>
          manager.addDownload(catalog.videoId, video: catalog);
      expect(await enqueue(), isTrue);
      final first = db.getDownloadByVideoId(catalog.videoId)!;
      final approval = manager.captureDownloadDeletion([first, video]);
      expect(approval.count, 2);

      expect(await manager.deleteVideo(first), isTrue);
      expect(await enqueue(), isTrue);
      final replacement = db.getDownloadByVideoId(catalog.videoId)!;
      expect(replacement.toJson(), first.toJson());

      expect(
          await manager.deleteDownloadSelection(approval,
              isCurrent: () => true),
          1);
      expect(db.getAllDownloads(), [replacement]);
      expect(manager.state.videos, [replacement]);
    });
  });

  group('deleteMusicSelection', () {
    final song = video.copyWith(
        audioOnly: true,
        musicMetadata: const MusicMetadata(title: 'Song', artist: 'Artist'),
        musicFormat: MusicDownloadFormat.mp3,
        downloadComplete: true);

    test(
        'removes completed, failed and paused Music jobs and keeps exported copies',
        () async {
      const exported = 'content://documents/exports/song.mp3';
      final complete = song.copyWith(
          folderUri: folder,
          storageUri: document,
          exportedMusic: const ExportedMusicCopy(
              folder, exported, MusicDownloadFormat.mp3,
              complete: true));
      final failed = song.copyWith(
          videoId: 'failed', downloadComplete: false, downloadFailed: true);
      final paused = song.copyWith(videoId: 'paused', downloadComplete: false);
      final spoken = paused.copyWith(videoId: 'speech', musicMetadata: null);
      for (final entry in [complete, failed, paused, spoken]) {
        await db.upsertDownload(entry);
      }
      await manager.pauseDownload(paused);
      final removedDocuments = <String>[];
      messenger.setMockMethodCallHandler(storageChannel, (call) async {
        expect(call.method, 'deleteDocument');
        removedDocuments.add(call.arguments['uri'] as String);
        return null;
      });
      final refreshed = complete.copyWith(
          musicMetadata:
              const MusicMetadata(title: 'Renamed', artist: 'Artist'));
      await db.upsertDownload(refreshed);

      expect(
          await manager.deleteMusicSelection(
              manager.captureMusicDeletion(
                  [complete, failed, paused, paused, spoken]),
              isCurrent: () => true),
          3);
      expect(removedDocuments, [document]);
      expect(manager.state.pausedVideoIds, isEmpty);
      expect(db.getAllDownloads().map((v) => v.videoId), [spoken.videoId]);
    });

    test('rechecks each persisted identity after the previous removal',
        () async {
      final first = song.copyWith(folderUri: folder, storageUri: document);
      final next = song.copyWith(
          videoId: 'next',
          folderUri: folder,
          storageUri: 'content://documents/previous');
      final later = song.copyWith(videoId: 'later');
      await db.upsertDownload(first);
      await db.upsertDownload(next);
      await db.upsertDownload(later);
      final replacement =
          next.copyWith(storageUri: 'content://documents/replacement');
      messenger.setMockMethodCallHandler(storageChannel, (call) async {
        expect(call.arguments['uri'], document);
        await db.upsertDownload(replacement);
        return null;
      });

      expect(
          await manager.deleteMusicSelection(
              manager.captureMusicDeletion([
                first,
                next,
                later.copyWith(profileId: 'other'),
                later.copyWith(videoId: 'gone')
              ]),
              isCurrent: () => true),
          1);
      expect(db.getDownloadByVideoId(next.videoId)?.storageUri,
          replacement.storageUri);
      expect(db.getDownloadByVideoId(later.videoId), isNotNull);
    });

    test('stops when ownership changes and a failed removal can be retried',
        () async {
      final failed = song.copyWith(folderUri: folder, storageUri: document);
      final completed = song.copyWith(
          videoId: 'completed',
          folderUri: folder,
          storageUri: 'content://documents/completed');
      final remaining = song.copyWith(videoId: 'remaining');
      for (final entry in [failed, completed, remaining]) {
        await db.upsertDownload(entry);
      }
      var current = true;
      messenger.setMockMethodCallHandler(storageChannel, (call) async {
        if (call.arguments['uri'] == document) {
          throw PlatformException(code: 'DOWNLOAD_STORAGE');
        }
        current = false;
        return null;
      });

      expect(
          await manager.deleteMusicSelection(
              manager.captureMusicDeletion([failed, completed, remaining]),
              isCurrent: () => current),
          1);
      expect(db.getDownloadByVideoId(failed.videoId), isNotNull);
      expect(db.getDownloadByVideoId(completed.videoId), isNull);
      expect(db.getDownloadByVideoId(remaining.videoId), isNotNull);

      messenger.setMockMethodCallHandler(storageChannel, (_) async => null);
      expect(
          await manager.deleteMusicSelection(
              manager.captureMusicDeletion([failed, remaining]),
              isCurrent: () => true),
          2);
      expect(db.getAllDownloads(), isEmpty);
    });

    test('a confirmed private job cannot remove an identical re-added job',
        () async {
      final catalog =
          Video(videoId: 'private-song', musicMetadata: song.musicMetadata);
      Future<bool> enqueue() =>
          manager.addDownload(catalog.videoId, audioOnly: true, video: catalog);
      expect(await enqueue(), isTrue);
      final first = db.getDownloadByVideoId(catalog.videoId)!;
      final approval = manager.captureMusicDeletion([first]);
      await manager.deleteVideo(first);
      expect(await enqueue(), isTrue);
      final replacement = db.getDownloadByVideoId(catalog.videoId)!;
      expect(replacement.storageUri, isNull);
      expect(replacement.toJson(), first.toJson());

      expect(
          await manager.deleteMusicSelection(approval, isCurrent: () => true),
          0);
      expect(db.getDownloadByVideoId(catalog.videoId), isNotNull);
      expect(
          await manager.deleteMusicSelection(
              manager.captureMusicDeletion([replacement]),
              isCurrent: () => true),
          1);
    });

    test('an active job resumes after its removal approval expires', () async {
      final pending = song.copyWith(downloadComplete: false);
      await db.upsertDownload(pending);
      final started = Completer<void>();
      final restarted = Completer<void>();
      final metadata = Completer<Video>();
      service = _DownloadService((_) {
        if (!started.isCompleted) {
          started.complete();
        } else {
          restarted.complete();
        }
        return metadata.future;
      });
      await manager.setWifiOnly(false);
      await started.future.timeout(const Duration(seconds: 2));
      final original =
          manager.state.downloadProgresses[pending.videoId]!.cancelToken;
      final current = db.getDownloadByVideoId(pending.videoId)!;
      final approval = manager.captureMusicDeletion([current]);
      try {
        expect(
            await manager.deleteMusicSelection(approval,
                isCurrent: () => !original.isCancelled),
            0);
        await restarted.future.timeout(const Duration(seconds: 2));
        expect(
            manager.state.downloadProgresses[pending.videoId]!.cancelToken
                .isCancelled,
            isFalse);
        expect(db.getDownloadByVideoId(pending.videoId), isNotNull);
      } finally {
        await manager.setWifiOnly(true);
        metadata.complete(Video(videoId: pending.videoId));
      }
    });
  });

  test('a failed deletion does not leave the download permanently blocked',
      () async {
    final failed = video.copyWith(downloadFailed: true);
    await db.upsertDownload(failed);
    manager.setVideos();
    messenger.setMockMethodCallHandler(pathProvider,
        (_) async => throw PlatformException(code: 'storage-unavailable'));

    await expectLater(
        manager.deleteVideo(failed), throwsA(isA<PlatformException>()));
    messenger.setMockMethodCallHandler(
        pathProvider, (_) async => documentsDirectory.path);
    await manager.retryDownload(failed);

    expect(manager.state.videos.single.downloadFailed, isFalse);
  });

  test('retry clears failure on the saved job without restoring stale metadata',
      () async {
    final failed = video.copyWith(
        title: 'Resolved title',
        downloadFailed: true,
        audioOnly: true,
        downloadFailureReason: DownloadFailureReason.transfer,
        downloadFailureHttpStatus: 503);
    await db.upsertDownload(failed);
    manager.setVideos();

    await manager.retryDownload(video);

    final expected = failed.copyWith(
        downloadFailed: false,
        downloadFailureReason: null,
        downloadFailureHttpStatus: null);
    expect(db.getDownloadByVideoId(video.videoId), expected);
    expect(manager.state.videos.single, expected);
  });

  test('batch queues unique jobs and skips existing videos', () async {
    final added = await manager.addDownloads(
        ['abcdefghijk', '12345678901', '12345678901', 'zyxwvutsrqp'],
        audioOnly: true);
    expect(added, 2);
    expect(manager.state.videos, hasLength(3));
    expect(manager.state.videos.where((v) => v.audioOnly), hasLength(2));
  });

  test(
      'music audio download keeps catalog metadata through restart and hydration',
      () async {
    await manager.deleteVideo(video);
    const music = MusicMetadata(
        title: 'Catalog song',
        artist: 'Catalog artist',
        album: 'Catalog album');
    const song = Video(
        videoId: '12345678901',
        title: 'Catalog song',
        lengthSeconds: 180,
        musicMetadata: music);
    final remote = await audioVideo(song.videoId);
    service = _DownloadService((_) async => remote);
    expect(
        await manager.addDownload(song.videoId, audioOnly: true, video: song),
        isTrue);
    final queued = db.getDownloadByVideoId(song.videoId)!;
    expect(queued.audioOnly, isTrue);
    expect(queued.title, music.title);
    expect(queued.author, music.artist);
    expect(DownloadedVideo.fromJson(queued.toJson()).musicMetadata?.toJson(),
        music.toJson());

    await manager.close();
    await openManager();
    expect(manager.state.videos.single.musicMetadata?.toJson(), music.toJson());
    await manager.setWifiOnly(false);
    await waitFor((state) => state.videos.single.downloadComplete);

    final downloaded = db.getDownloadByVideoId(song.videoId)!;
    expect(downloaded.musicMetadata?.toJson(), music.toJson());
    expect(downloaded.title, music.title);
    expect(downloaded.author, music.artist);
    expect(downloaded.lengthSeconds, song.lengthSeconds);
    expect(downloaded.audioOnly, isTrue);
  });

  test('an imported ID-only song keeps its resolved artist on download',
      () async {
    await manager.deleteVideo(video);
    const id = '12345678901';
    const channel = 'UC1234567890123456789012';
    const song =
        Video(videoId: id, musicMetadata: MusicMetadata(title: id, artist: ''));
    final remote = (await audioVideo(id))
        .copyWith(author: 'Recording artist', authorId: channel);
    service = _DownloadService((_) async => remote);
    expect(await manager.addDownload(id, audioOnly: true, video: song), isTrue);
    await manager.setWifiOnly(false);
    await waitFor((state) => state.videos.single.downloadComplete);

    final downloaded = db.getDownloadByVideoId(id)!;
    expect(downloaded.title, remote.title);
    expect(downloaded.author, remote.author);
    expect(downloaded.musicMetadata!.artistCredits.single.id, channel);
  });

  for (final remove in [true, false]) {
    test('Watch audio publishes the selected SponsorBlock cut ($remove)',
        () async {
      final cuts = [
        SponsorSegment('skip', [2, 5], SponsorSegmentType.sponsor)
      ];
      final remote = await audioVideo(video.videoId);
      var lookups = 0;
      service = _DownloadService((_) async => remote,
          sponsors: (id, categories) async {
        lookups++;
        expect(categories, contains(SponsorSegmentType.sponsor));
        return cuts;
      });
      await openAndroidStorageManager(
          audioExportProbe: (path, audio, token) async => (
                duration: Duration(seconds: path.endsWith('.part') ? 12 : 9),
                codec: 'opus',
                streamCount: 1
              ),
          audioExportMux: (args, token) async {
            expect(
                args, containsAllInOrder(['-map', '[edited]', '-f', 'webm']));
            await File(args.last).writeAsBytes([9, 9, 9]);
          });
      await db.upsertDownload(video.copyWith(
          audioOnly: true,
          musicPolicy: MusicOfflinePolicy(removeSponsorSegments: remove)));
      await manager.setWifiOnly(false);
      await waitFor((state) => state.videos.single.downloadComplete);
      final saved = db.getDownloadByVideoId(video.videoId)!;
      expect(lookups, remove ? 1 : 0);
      expect(saved.sponsorSegmentsRemoved, remove);
      expect(saved.playbackSponsorSegments, isEmpty);
      expect(saved.lengthSeconds, remove ? 9 : 12);
      final expectedBytes = remove ? [9, 9, 9] : [0, 1, 2, 3, 4, 5, 6, 7];
      expect(saved.sponsorEditSignature,
          remove ? 'v2:sha256:${sha256.convert(expectedBytes)}' : isNull);
      expect(saved.verifiedEditedSha256,
          remove ? sha256.convert(expectedBytes).toString() : isNull);
      expect(saved.playbackProvenance?.sha256,
          sha256.convert(expectedBytes).toString());
      expect(
          await File(await saved.effectivePath).readAsBytes(), expectedBytes);
      expect(DownloadedVideo.fromJson(saved.toJson()).sponsorEditSignature,
          saved.sponsorEditSignature);
    });
  }

  test('a Music download makes no SponsorBlock request before consent',
      () async {
    await db.deleteSetting(useSponsorBlockSettingName);
    await db.deleteDownload(video);
    final remote = (await audioVideo(video.videoId)).copyWith(
        musicMetadata: const MusicMetadata(title: 'Song', artist: 'Artist'));
    var lookups = 0;
    service = _DownloadService((_) async => remote, sponsors: (_, __) async {
      lookups++;
      return [
        SponsorSegment('skip', [2, 5], SponsorSegmentType.sponsor)
      ];
    });
    expect(
        await manager.addDownload(video.videoId,
            audioOnly: true,
            video: remote,
            musicPolicy: const MusicOfflinePolicy()),
        isTrue);
    await manager.setWifiOnly(false);
    await waitFor((state) => state.videos.single.downloadComplete);
    final saved = db.getDownloadByVideoId(video.videoId)!;
    expect(lookups, 0);
    expect(saved.musicPolicy?.removeSponsorSegments, isFalse);
    expect(saved.sponsorSegments, isEmpty);
    expect(saved.sponsorSegmentsRemoved, isFalse);
  });

  test('disabling SponsorBlock during an edited download allows a full retry',
      () async {
    final remote = await audioVideo(video.videoId);
    final lookupStarted = Completer<void>();
    final segments = Completer<List<SponsorSegment>>();
    service = _DownloadService((_) async => remote, sponsors: (_, __) {
      lookupStarted.complete();
      return segments.future;
    });
    await db.upsertDownload(video.copyWith(
        audioOnly: true, musicPolicy: const MusicOfflinePolicy()));
    await manager.setWifiOnly(false);
    await lookupStarted.future.timeout(const Duration(seconds: 5));
    await db.saveSetting(SettingsValue(useSponsorBlockSettingName, 'false'));
    segments.complete([
      SponsorSegment('skip', [2, 5], SponsorSegmentType.sponsor),
    ]);
    await waitFor((state) =>
        state.videos.single.downloadFailed && state.downloadProgresses.isEmpty);
    final failed = db.getDownloadByVideoId(video.videoId)!;
    expect(failed.canRetryWithoutSponsorBlock, isTrue);
    await manager.retryWithoutSponsorBlock(failed);
    await waitFor((state) => state.videos.single.downloadComplete);
    final saved = db.getDownloadByVideoId(video.videoId)!;
    expect(saved.musicPolicy?.removeSponsorSegments, isFalse);
    expect(saved.sponsorSegmentsRemoved, isFalse);
  });

  test(
      'an edited download requires the published document to match the verified output',
      () async {
    final remote = await audioVideo(video.videoId);
    service = _DownloadService((_) async => remote,
        sponsors: (_, __) async => [
              SponsorSegment('skip', [2, 5], SponsorSegmentType.sponsor)
            ]);
    messenger.setMockMethodCallHandler(storageChannel, (call) async {
      if (call.method == 'prepareDocument') return document;
      if (call.method == 'inspectDocument') {
        return {
          'byteLength': 3,
          'sha256': sha256.convert([4, 4, 4]).toString()
        };
      }
      return null;
    });
    await openAndroidStorageManager(
        audioExportProbe: (path, audio, token) async => (
              duration: Duration(seconds: path.endsWith('.part') ? 12 : 9),
              codec: 'opus',
              streamCount: 1
            ),
        audioExportMux: (args, token) =>
            File(args.last).writeAsBytes([9, 9, 9]));
    await db.upsertDownload(video.copyWith(
        audioOnly: true,
        folderUri: folder,
        musicPolicy: const MusicOfflinePolicy()));
    await manager.setWifiOnly(false);
    await waitFor((state) => state.videos.single.downloadFailed);
    final saved = db.getDownloadByVideoId(video.videoId)!;
    expect(saved.downloadFailureReason, DownloadFailureReason.save);
    expect(saved.downloadComplete, isFalse);
    expect(saved.sponsorEditSignature, isNull);
  });

  test('legacy offline policies keep their original audio and avoid edits', () {
    expect(const MusicOfflinePolicy().removeSponsorSegments, isTrue);
    expect(
        MusicOfflinePolicy.fromJson({'quality': 'balanced', 'wifiOnly': true}),
        const MusicOfflinePolicy(
            quality: MusicOfflineQuality.balanced,
            wifiOnly: true,
            removeSponsorSegments: false));
  });

  test(
      'a checked download retries a failed SponsorBlock lookup and accepts no marks',
      () async {
    final remote = await audioVideo(video.videoId);
    var lookups = 0;
    service =
        _DownloadService((_) async => remote, sponsors: (id, categories) async {
      if (++lookups == 1) {
        throw http.ClientException('fixture lookup unavailable');
      }
      return [];
    });
    await db.upsertDownload(video.copyWith(
        audioOnly: true, musicPolicy: const MusicOfflinePolicy()));
    await manager.setWifiOnly(false);
    await waitFor((state) =>
        state.videos.single.downloadFailed && state.downloadProgresses.isEmpty);
    final failed = db.getDownloadByVideoId(video.videoId)!;
    expect(failed.downloadFailureReason, DownloadFailureReason.sponsorEdit);
    expect(await File(await failed.effectivePath).exists(), isFalse);
    await manager.retryDownload(failed);
    await waitFor((state) => state.videos.single.downloadComplete);
    final full = db.getDownloadByVideoId(video.videoId)!;
    expect(lookups, 2);
    expect(full.sponsorSegmentsRemoved, isFalse);
    expect(full.downloadFailureReason, isNull);
    expect(await File(await full.effectivePath).readAsBytes(),
        [0, 1, 2, 3, 4, 5, 6, 7]);
  });

  test(
      'retry without SponsorBlock preserves transferred media and the new choice on restart',
      () async {
    var mediaRequests = 0;
    final remote =
        await audioVideo(video.videoId, onRequest: (_) => mediaRequests++);
    var lookups = 0;
    service = _DownloadService((_) async => remote, sponsors: (_, __) async {
      lookups++;
      throw http.ClientException('lookup unavailable');
    });
    await db.upsertDownload(video.copyWith(
        audioOnly: true, musicPolicy: const MusicOfflinePolicy()));
    await manager.setWifiOnly(false);
    await waitFor((state) =>
        state.videos.single.downloadFailed && state.downloadProgresses.isEmpty);
    final failed = db.getDownloadByVideoId(video.videoId)!;
    expect(failed.canRetryWithoutSponsorBlock, isTrue);
    expect(mediaRequests, 1);
    // The retry keeps its new choice even if the job cannot run immediately.
    await manager.setWifiOnly(true);
    await manager.retryWithoutSponsorBlock(failed);
    await manager.close();
    await openManager();
    final queued = db.getDownloadByVideoId(video.videoId)!;
    expect(queued.musicPolicy?.removeSponsorSegments, isFalse);
    expect(queued.downloadFailed, isFalse);
    await manager.setWifiOnly(false);
    await waitFor((state) => state.videos.single.downloadComplete);
    final saved = db.getDownloadByVideoId(video.videoId)!;
    expect(await File(await saved.effectivePath).readAsBytes(),
        [0, 1, 2, 3, 4, 5, 6, 7]);
    expect(saved.sponsorSegmentsRemoved, isFalse);
    expect(lookups, 1);
    expect(mediaRequests, 1);
    await manager.retryWithoutSponsorBlock(failed);
    expect(db.getDownloadByVideoId(video.videoId), saved);
  });

  test(
      'duplicate SponsorBlock choices distinguish checked jobs with no marks from unverified full copies',
      () {
    final legacy = video.copyWith(audioOnly: true, downloadComplete: true);
    final noMarks = legacy.copyWith(musicPolicy: const MusicOfflinePolicy());
    final edited = noMarks.copyWith(sponsorEditSignature: 'edited');
    expect(legacy.conflictsWithSponsorChoice(true), isTrue);
    expect(noMarks.conflictsWithSponsorChoice(true), isFalse);
    expect(noMarks.conflictsWithSponsorChoice(false), isFalse);
    expect(edited.conflictsWithSponsorChoice(false), isTrue);
    expect(
        noMarks
            .copyWith(downloadComplete: false)
            .conflictsWithSponsorChoice(false),
        isTrue);
  });

  test('a Music download refuses to publish an unverified SponsorBlock cut',
      () async {
    final remote = await audioVideo(video.videoId);
    service = _DownloadService((_) async => remote,
        sponsors: (id, categories) async => [
              SponsorSegment('skip', [2, 5], SponsorSegmentType.sponsor)
            ]);
    await openAndroidStorageManager(
        audioExportProbe: (path, audio, token) async => (
              duration: const Duration(seconds: 12),
              codec: 'mp3',
              streamCount: 1
            ),
        audioExportMux: (args, token) => File(args.last).writeAsBytes([1, 2]));
    await db.upsertDownload(video.copyWith(
        audioOnly: true,
        musicFormat: MusicDownloadFormat.mp3,
        musicPolicy: const MusicOfflinePolicy()));
    await manager.setWifiOnly(false);
    await waitFor((state) => state.videos.single.downloadFailed);
    final saved = db.getDownloadByVideoId(video.videoId)!;
    expect(saved.downloadComplete, isFalse);
    expect(saved.sponsorSegmentsRemoved, isFalse);
    expect(await File(await saved.effectivePath).exists(), isFalse);
  });

  test('music download caches enabled SponsorBlock data across restart',
      () async {
    final music = video.copyWith(
        audioOnly: true,
        musicMetadata: const MusicMetadata(title: 'Song', artist: 'Artist'));
    await db.upsertDownload(music);
    await db.saveSetting(
        SettingsValue(SponsorSegmentType.sponsor.settingsName(), 'false'));
    await db.saveSetting(
        SettingsValue(SponsorSegmentType.musicOffTopic.settingsName(), 'true'));
    await db.saveSetting(
        SettingsValue(SponsorSegmentType.intro.settingsName(), 'true'));
    final segments = [
      SponsorSegment('skip', [1.25, 2.75], SponsorSegmentType.musicOffTopic),
      SponsorSegment('mute', [3, 4], SponsorSegmentType.intro),
    ];
    final calls = <String>[];
    List<SponsorSegmentType>? requestedCategories;
    service = _DownloadService((_) => audioVideo(music.videoId),
        sponsors: (id, categories) async {
      calls.add(id);
      requestedCategories = categories;
      return [
        ...segments,
        SponsorSegment('skip', [double.nan, 7], SponsorSegmentType.intro),
      ];
    });

    await manager.setWifiOnly(false);
    await waitFor((state) => state.videos.single.downloadComplete);

    expect(calls, [music.videoId]);
    expect(requestedCategories,
        [SponsorSegmentType.intro, SponsorSegmentType.musicOffTopic]);
    final downloaded = db.getDownloadByVideoId(music.videoId)!;
    final expected = segments.map((segment) => segment.toJson()).toList();
    expect(downloaded.toJson()['sponsorSegments'], expected);
    final roundTrip = DownloadedVideo.fromJson(
        jsonDecode(jsonEncode(downloaded.toJson())) as Map<String, dynamic>);
    expect(roundTrip.toJson()['sponsorSegments'], expected);
    await manager.close();
    await openManager();
    expect(manager.state.videos.single.toJson()['sponsorSegments'], expected);
    expect(calls, [music.videoId]);
  });

  for (final nonMusicOptOut in [false, true]) {
    test(
        'Music download caches default categories (non-music opt-out: $nonMusicOptOut)',
        () async {
      final music = video.copyWith(
          audioOnly: true,
          musicMetadata: const MusicMetadata(title: 'Song', artist: 'Artist'));
      await db.upsertDownload(music);
      if (nonMusicOptOut) {
        await db.saveSetting(SettingsValue(
            SponsorSegmentType.musicOffTopic.settingsName(), 'false'));
      }
      final segments = [
        SponsorSegment('skip', [1, 2], SponsorSegmentType.sponsor),
        if (!nonMusicOptOut)
          SponsorSegment('skip', [3, 4], SponsorSegmentType.musicOffTopic),
      ];
      List<SponsorSegmentType>? requestedCategories;
      service = _DownloadService((_) => audioVideo(music.videoId),
          sponsors: (_, categories) async {
        requestedCategories = categories;
        return segments;
      });

      await manager.setWifiOnly(false);
      await waitFor((state) => state.videos.single.downloadComplete);

      expect(requestedCategories, [
        SponsorSegmentType.sponsor,
        if (!nonMusicOptOut) SponsorSegmentType.musicOffTopic,
      ]);
      expect(
          db.getDownloadByVideoId(music.videoId)!.toJson()['sponsorSegments'],
          segments.map((segment) => segment.toJson()).toList());
    });
  }

  for (final musicEnabled in [true, false]) {
    test(
        musicEnabled
            ? 'music download does not fetch disabled SponsorBlock categories'
            : 'ordinary download does not fetch Music SponsorBlock cache',
        () async {
      final audio = video.copyWith(
          audioOnly: true,
          musicMetadata: musicEnabled
              ? const MusicMetadata(title: 'Song', artist: 'Artist')
              : null);
      await db.upsertDownload(audio);
      if (musicEnabled) {
        await db.saveSetting(
            SettingsValue(SponsorSegmentType.sponsor.settingsName(), 'false'));
        await db.saveSetting(SettingsValue(
            SponsorSegmentType.musicOffTopic.settingsName(), 'false'));
      }
      var calls = 0;
      service = _DownloadService((_) => audioVideo(audio.videoId),
          sponsors: (_, __) async {
        calls++;
        return [];
      });

      await manager.setWifiOnly(false);
      await waitFor((state) => state.videos.single.downloadComplete);

      expect(calls, 0);
      expect(db.getDownloadByVideoId(audio.videoId)!.sponsorSegments, isEmpty);
    });
  }

  for (final timeout in [false, true]) {
    test(
        'SponsorBlock ${timeout ? 'timeout' : 'failure'} does not fail Music download',
        () async {
      final previous = timeout
          ? <SponsorSegment>[]
          : [
              SponsorSegment('skip', [1, 2], SponsorSegmentType.sponsor)
            ];
      final music = video.copyWith(
          audioOnly: true,
          musicMetadata: const MusicMetadata(title: 'Song', artist: 'Artist'),
          sponsorSegments: previous);
      await db.upsertDownload(music);
      final requested = Completer<void>();
      final response = Completer<List<SponsorSegment>>();
      var calls = 0;
      String? requestedId;
      List<SponsorSegmentType>? requestedCategories;
      service = _DownloadService((_) => audioVideo(music.videoId),
          sponsors: (id, categories) {
        calls++;
        if (!requested.isCompleted) requested.complete();
        requestedId = id;
        requestedCategories = categories;
        if (!timeout) throw StateError('Optional SponsorBlock unavailable');
        return response.future;
      });

      await manager.setWifiOnly(false);
      await requested.future.timeout(const Duration(seconds: 5));
      await waitFor((state) => state.videos.single.downloadComplete);

      expect(calls, 1);
      expect(requestedId, music.videoId);
      expect(requestedCategories,
          [SponsorSegmentType.sponsor, SponsorSegmentType.musicOffTopic]);
      final expected = previous.map((segment) => segment.toJson()).toList();
      expect(
          db.getDownloadByVideoId(music.videoId)!.toJson()['sponsorSegments'],
          expected);
      expect(manager.state.videos.single.downloadFailed, isFalse);
      if (timeout) {
        response.complete([
          SponsorSegment('skip', [5, 6], SponsorSegmentType.sponsor),
        ]);
        await Future<void>.delayed(Duration.zero);
        expect(
            db.getDownloadByVideoId(music.videoId)!.sponsorSegments, isEmpty);
      }
    });
  }

  test('SponsorBlock HTTP failure preserves previously cached Music segments',
      () async {
    final previous =
        SponsorSegment('skip', [1.25, 2.75], SponsorSegmentType.sponsor);
    final music = video.copyWith(
        audioOnly: true,
        musicMetadata: const MusicMetadata(title: 'Song', artist: 'Artist'),
        sponsorSegments: [previous]);
    await db.upsertDownload(music);
    final requests = <Uri>[];
    final client = MockClient((request) async {
      requests.add(request.url);
      return http.Response('temporarily unavailable', 503);
    });
    addTearDown(client.close);
    final sponsorService = Service(httpClient: client);
    service = _DownloadService((_) => audioVideo(music.videoId),
        sponsors: sponsorService.getSponsorSegments);

    await manager.setWifiOnly(false);
    await waitFor((state) => state.videos.single.downloadComplete);

    expect(requests, hasLength(1));
    expect(requests.single.host, 'sponsor.ajay.app');
    expect(requests.single.queryParameters['videoID'], music.videoId);
    expect(requests.single.queryParameters['categories'],
        '["sponsor","music_offtopic"]');
    final downloaded = db.getDownloadByVideoId(music.videoId)!;
    expect(downloaded.downloadFailed, isFalse);
    expect(downloaded.toJson()['sponsorSegments'], [previous.toJson()]);
  });

  for (final action in ['delete', 'profile switch', 'close']) {
    test('pending Music SponsorBlock lookup does not block $action', () async {
      final music = video.copyWith(
          audioOnly: true,
          musicMetadata: const MusicMetadata(title: 'Song', artist: 'Artist'));
      await db.upsertDownload(music);
      final ownerLibrary = db.forProfile(db.profileId);
      final response = Completer<List<SponsorSegment>>();
      final started = Completer<void>(), mediaReceived = Completer<void>();
      List<SponsorSegmentType>? requestedCategories;
      final remote = await audioVideo(music.videoId,
          onRequest: (_) => mediaReceived.complete());
      service =
          _DownloadService((_) async => remote, sponsors: (_, categories) {
        requestedCategories = categories;
        started.complete();
        return response.future;
      });

      await manager.setWifiOnly(false);
      await started.future;
      await mediaReceived.future;
      expect(requestedCategories,
          [SponsorSegmentType.sponsor, SponsorSegmentType.musicOffTopic]);
      switch (action) {
        case 'delete':
          await manager.deleteVideo(music).timeout(const Duration(seconds: 2));
        case 'profile switch':
          await manager
              .pauseForProfileSwitch()
              .timeout(const Duration(seconds: 2));
          final person = await db.createProfile('Another person');
          await db.useProfile(person.id);
          await db.saveSetting(SettingsValue(
              SponsorSegmentType.musicOffTopic.settingsName(), 'true'));
          await manager.reloadForProfile();
        case 'close':
          await manager.close().timeout(const Duration(seconds: 2));
      }
      response.complete([
        SponsorSegment('skip', [5, 6], SponsorSegmentType.sponsor),
      ]);
      await Future<void>.delayed(Duration.zero);

      final saved = ownerLibrary.getDownloadByVideoId(music.videoId);
      if (action == 'delete') {
        expect(saved, isNull);
      } else {
        expect(saved!.downloadComplete, isFalse);
        expect(saved.downloadFailed, isFalse);
        expect(saved.sponsorSegments, isEmpty);
      }
      if (action == 'profile switch') {
        expect(manager.state.videos, isEmpty);
        expect(db.getAllDownloads(), isEmpty);
      }
      expect(await File(await music.downloadPath).exists(), isFalse);
    });
  }

  test('download metadata cannot be attached to a different video ID',
      () async {
    expect(
        await manager.addDownload('12345678901',
            audioOnly: true, video: const Video(videoId: 'different01')),
        isFalse);
    expect(db.getDownloadByVideoId('12345678901'), isNull);
  });

  test('concurrent duplicate requests create just one job', () async {
    final results = await Future.wait([
      manager.addDownload('12345678901'),
      manager.addDownload('12345678901')
    ]);
    expect(results.where((accepted) => accepted), hasLength(1));
    expect(manager.state.videos, hasLength(2));
  });

  test('pausing a metadata request prevents transfer and resume completes it',
      () async {
    final audio = video.copyWith(audioOnly: true);
    await db.upsertDownload(audio);
    manager.setVideos();
    var requests = 0;
    final remote =
        await audioVideo(audio.videoId, onRequest: (_) => requests++);
    final metadata = Completer<Video>();
    final metadataStarted = Completer<void>();
    var fetches = 0;
    service = _DownloadService((_) {
      fetches++;
      if (fetches == 1) metadataStarted.complete();
      return fetches == 1 ? metadata.future : Future.value(remote);
    });
    await manager.setWifiOnly(false);
    await metadataStarted.future;
    await manager.pauseDownload(audio);
    metadata.complete(remote);
    await waitFor((state) => state.downloadProgresses.isEmpty);
    expect(requests, 0);
    expect(manager.state.videos.single.downloadFailed, false);

    await manager.retryDownload(manager.state.videos.single);
    await waitFor((state) => state.videos.single.downloadComplete);
    expect(fetches, 2);
    expect(requests, 1);
    expect(await File(await audio.downloadPath).readAsBytes(),
        [0, 1, 2, 3, 4, 5, 6, 7]);
  });

  test('switching servers during metadata keeps the original transfer headers',
      () async {
    final audio = video.copyWith(audioOnly: true);
    await db.upsertDownload(audio);
    manager.setVideos();
    final receivedKeys = <String?>[];
    final remote = await audioVideo(audio.videoId,
        onRequest: (request) =>
            receivedKeys.add(request.headers.value('X-Instance-Key')));
    final originalServer = Server(
        url: 'http://127.0.0.1:${mediaServer!.port}',
        customHeaders: {'X-Instance-Key': 'original-instance'});
    final nextServer = Server(
        url: 'http://localhost:${mediaServer!.port}',
        customHeaders: {'X-Instance-Key': 'next-instance'});
    await db.upsertServer(originalServer);
    await db.useServer(originalServer);
    final metadata = Completer<Video>();
    final metadataStarted = Completer<void>();
    Server? metadataServer;
    service = _DownloadService((_) {
      metadataStarted.complete();
      return metadata.future;
    }, onServer: (server) => metadataServer = server);

    await manager.setWifiOnly(false);
    await metadataStarted.future;
    await db.useServer(nextServer);
    metadata.complete(remote);
    await waitFor((state) =>
        state.videos.single.downloadComplete ||
        state.videos.single.downloadFailed);

    expect(manager.state.videos.single.downloadComplete, isTrue);
    expect(receivedKeys, ['original-instance']);
    expect(metadataServer?.url, originalServer.url);
    expect(metadataServer?.customHeaders, originalServer.customHeaders);
    expect((await db.getCurrentlySelectedServer()).url, nextServer.url);
    expect(await File(await audio.downloadPath).readAsBytes(),
        [0, 1, 2, 3, 4, 5, 6, 7]);
  });

  for (final proxyVideos in [false, true]) {
    test('download ignores legacy proxy=$proxyVideos and stays on its instance',
        () async {
      final audio = video.copyWith(audioOnly: true);
      await db.upsertDownload(audio);
      final received = <(String, Uri, String?)>[];
      final remote = await audioVideo(audio.videoId, onRequest: (request) {
        received.add(
            ('instance', request.uri, request.headers.value('X-Instance-Key')));
      });
      const source = 'https://r1---sn-test.googlevideo.com/videoplayback'
          '?sig=signed%2Bvalue&itag=251&duplicate=first&duplicate=second';
      remote.adaptiveFormats!.single.url = source;
      final original = Server(
          url: 'http://127.0.0.1:${mediaServer!.port}/proxy',
          customHeaders: {'X-Instance-Key': 'original-instance'});
      final other = Server(
          url: 'http://localhost:${mediaServer!.port}/other',
          customHeaders: {'X-Instance-Key': 'other-instance'});
      await db.useServer(original);
      await db.saveSetting(
          SettingsValue(useProxySettingName, proxyVideos.toString()));
      service = _DownloadService((_) async {
        await db.useServer(other);
        return remote;
      });

      final destinations = <Uri>[];
      await HttpOverrides.runZoned(() async {
        await manager.setWifiOnly(false);
        await waitFor((state) =>
            state.videos.single.downloadComplete ||
            state.videos.single.downloadFailed);
      }, createHttpClient: (context) {
        return _DirectHttpOverrides().createHttpClient(context)
          ..connectionFactory = (uri, _, __) {
            destinations.add(uri);
            // A legacy direct setting must not reach a Google connection at
            // all. Never resolve or open an official endpoint in this test.
            expect(uri.host, '127.0.0.1');
            return Socket.startConnect(
                InternetAddress.loopbackIPv4, mediaServer!.port);
          };
      });

      expect(manager.state.videos.single.downloadComplete, isTrue);
      expect(destinations, hasLength(1));
      expect(received, hasLength(1));
      expect(received.single.$1, 'instance');
      expect(received.single.$3, 'original-instance');
      expect(destinations.single.host, '127.0.0.1');
      expect(received.single.$2.path, '/proxy/videoplayback');
      expect(received.single.$2.queryParameters['sig'], 'signed+value');
      expect(received.single.$2.queryParametersAll['duplicate'],
          ['first', 'second']);
      expect(received.single.$2.queryParameters['host'],
          'r1---sn-test.googlevideo.com');
      expect(await File(await audio.downloadPath).readAsBytes(),
          [0, 1, 2, 3, 4, 5, 6, 7]);
    });
  }

  for (final (destination, allowed) in [
    ('/file', true),
    ('https://www.youtube.com/file', false),
    ('https://media.example/file', false),
  ]) {
    test('queued audio restricts redirect $destination to its instance',
        () async {
      const bytes = [0, 1, 2, 3];
      final owner = Server(
          id: 'redirect-owner',
          url: 'http://127.0.0.1:${mediaServer!.port}',
          customHeaders: {'X-Instance-Key': 'fixture'});
      const backup = Server(url: 'https://media.example');
      await db.useServer(owner);
      await db.upsertServer(backup);
      await PlaybackInstanceFallback.save(db, backup.accountId);
      final job = video.copyWith(accountId: owner.accountId, audioOnly: true);
      await db.upsertDownload(job);
      final metadataAccounts = <String?>[];
      service = _DownloadService(
          (id) async => Video(videoId: id, adaptiveFormats: [
                AdaptiveFormat(
                    null,
                    '128000',
                    null,
                    '${owner.url}/audio',
                    '251',
                    'audio/webm',
                    '${bytes.length}',
                    '1',
                    '',
                    'webm',
                    'opus',
                    null,
                    null),
              ]),
          onServer: (server) => metadataAccounts.add(server?.accountId));

      final requests = <(String, String?)>[];
      mediaServer!.listen((request) async {
        requests
            .add((request.uri.path, request.headers.value('X-Instance-Key')));
        if (request.uri.path == '/audio') {
          request.response.statusCode = HttpStatus.found;
          request.response.headers.set(HttpHeaders.locationHeader, destination);
        } else {
          request.response.add(bytes);
        }
        await request.response.close();
      });
      final origins = <String>[];
      await HttpOverrides.runZoned(() async {
        await manager.setWifiOnly(false);
        await waitFor((state) =>
            state.videos.single.downloadComplete ||
            state.videos.single.downloadFailed);
      }, createHttpClient: (context) {
        final client = _DirectHttpOverrides().createHttpClient(context);
        client.findProxy = (_) => 'DIRECT';
        client.connectionFactory = (uri, _, __) {
          origins.add(uri.origin);
          if (uri.origin != owner.url) {
            throw StateError('Unexpected connection outside the fixture');
          }
          return Socket.startConnect(
              InternetAddress.loopbackIPv4, mediaServer!.port);
        };
        return GatewayHttpClient(client);
      });

      final saved = db.getDownloadByVideoId(job.videoId)!;
      expect(metadataAccounts, [owner.accountId]);
      expect(origins, isNotEmpty);
      expect(origins, everyElement(owner.url));
      expect(
          requests, [('/audio', 'fixture'), if (allowed) ('/file', 'fixture')]);
      expect(saved.downloadComplete, allowed);
      expect(saved.downloadFailed, !allowed);
      if (allowed) {
        expect(await File(await saved.downloadPath).readAsBytes(), bytes);
      } else {
        expect(saved.downloadFailureReason, DownloadFailureReason.origin);
        expect(await File(await saved.downloadPath).exists(), isFalse);
      }
    });
  }

  for (final (enabled, direct) in [
    (false, false),
    (true, false),
    (true, true)
  ]) {
    test(
        'queued audio checks companion download consent (enabled=$enabled, direct=$direct)',
        () async {
      mockMediaCompanionTransport();
      const tls =
          'submodules/flutter/packages/flutter_tools/test/data/asset_test/tls_cert';
      final fixture = await HttpServer.bindSecure(
          InternetAddress.loopbackIPv4,
          0,
          SecurityContext()
            ..useCertificateChain('$tls/dummy-cert.pem')
            ..usePrivateKey('$tls/dummy-key.pem'));
      addTearDown(() => fixture.close(force: true));
      final server = Server(
          id: 'companion-download',
          url: 'https://watch.example:${fixture.port}',
          customHeaders: {
            'X-Instance-Key': 'fixture',
            HttpHeaders.userAgentHeader: 'Instance agent',
          });
      final companion = 'https://media.example:${fixture.port}';
      await db.useServer(server);
      await db.setMediaCompanionOrigin(server, companion, enabled: true);
      if (enabled) {
        await setMediaCompanionDownloads(db, server, enabled: true);
      }
      final job = video.copyWith(accountId: server.accountId, audioOnly: true);
      await db.upsertDownload(job);
      const bytes = [32, 12, 23, 34];
      final destinations = <String>[];
      final headers = <(String?, String?, String?, String?)>[];
      fixture.listen((request) async {
        final host = request.headers.value(HttpHeaders.hostHeader)!;
        destinations.add(host);
        headers.add((
          request.headers.value('X-Instance-Key'),
          request.headers.value(HttpHeaders.cookieHeader),
          request.headers.value(HttpHeaders.userAgentHeader),
          request.headers.value(HttpHeaders.acceptEncodingHeader)
        ));
        if (host.startsWith('watch.example')) {
          request.response.statusCode = HttpStatus.temporaryRedirect;
          request.response.headers
              .set(HttpHeaders.locationHeader, '$companion/videoplayback');
        } else if (request.headers.value(HttpHeaders.userAgentHeader) ==
            'Videre') {
          request.response.headers.contentType = ContentType('audio', 'webm');
          request.response.add(bytes);
        } else {
          request.response.statusCode = HttpStatus.forbidden;
        }
        await request.response.close();
      });
      service = _DownloadService((id) async => Video(
            videoId: id,
            adaptiveFormats: [
              AdaptiveFormat(
                  null,
                  '128000',
                  null,
                  '${direct ? companion : server.url}/videoplayback',
                  '251',
                  'audio/webm',
                  '4',
                  '1',
                  '',
                  'webm',
                  'opus',
                  null,
                  null)
            ],
          ));

      var prompts = 0;
      await manager.close();
      manager = DownloadManagerCubit(const DownloadManagerState(), _Player(),
          requestDownloadHostApproval: (_, __) async {
        prompts++;
        return DownloadHostApproval.once;
      });
      await HttpOverrides.runZoned(() async {
        await manager.setWifiOnly(false);
        await waitFor((state) =>
            state.videos.single.downloadComplete ||
            state.videos.single.downloadFailed);
      }, createHttpClient: (context) {
        final client = _DirectHttpOverrides().createHttpClient(context);
        client.findProxy = (_) => 'DIRECT';
        client.connectionFactory = (uri, _, __) async {
          expect(uri.port, fixture.port);
          expect(uri.host, isIn(['watch.example', 'media.example']));
          final socket = await Socket.startConnect(
              InternetAddress.loopbackIPv4, fixture.port);
          return ConnectionTask.fromSocket(
              socket.socket.then((value) => SecureSocket.secure(value,
                  host: uri.host, onBadCertificate: (_) => true)),
              socket.cancel);
        };
        return GatewayHttpClient(client,
            resolve: (_, __) async => const GatewayResolvedSession(
                enabled: true, needsSignIn: false, cookies: 'SID=fixture'),
            updateSessionFromResponse: false);
      });

      final saved = db.getDownloadByVideoId(job.videoId)!;
      expect(prompts, 0);
      expect(
          destinations,
          [
            if (!direct) 'watch.example:${fixture.port}',
            if (enabled) 'media.example:${fixture.port}',
          ],
          reason: '${saved.downloadFailureReason}');
      expect(headers, [
        if (!direct) ('fixture', 'SID=fixture', 'Instance agent', 'identity'),
        if (enabled) (null, null, 'Videre', 'identity'),
      ]);
      expect(saved.downloadComplete, enabled);
      if (enabled) {
        expect(await File(await saved.downloadPath).readAsBytes(), bytes);
      } else {
        expect(saved.downloadFailureReason, DownloadFailureReason.origin);
        expect(await File(await saved.downloadPath).exists(), isFalse);
      }
    });
  }

  for (final (decision, direct, audioOnly, reconnect) in [
    (null, false, true, false),
    (DownloadHostApproval.once, false, true, false),
    (DownloadHostApproval.once, true, true, false),
    (DownloadHostApproval.once, false, false, false),
    (DownloadHostApproval.once, false, true, true),
    (DownloadHostApproval.always, false, true, false),
  ]) {
    test(
        'manual download asks before opening the media host ($decision, direct=$direct, audioOnly=$audioOnly, reconnect=$reconnect)',
        () async {
      await manager.close();
      await db.deleteDownload(video);
      const tls =
          'submodules/flutter/packages/flutter_tools/test/data/asset_test/tls_cert';
      final fixture = await HttpServer.bindSecure(
          InternetAddress.loopbackIPv4,
          0,
          SecurityContext()
            ..useCertificateChain('$tls/dummy-cert.pem')
            ..usePrivateKey('$tls/dummy-key.pem'));
      addTearDown(() => fixture.close(force: true));
      final authorization =
          'Basic ${base64Encode(utf8.encode('fixture-user:fixture-password'))}';
      final server =
          Server(url: 'https://watch.example:${fixture.port}', customHeaders: {
        'X-Instance-Key': 'fixture',
        HttpHeaders.authorizationHeader: authorization,
      });
      final companion = Uri.parse('https://media.example:${fixture.port}');
      final other = Uri.parse('https://other.example:${fixture.port}');
      const nextId = 'second-job';
      const otherId = 'different-host';
      const bytes = [32, 12, 23, 34];
      await db.useServer(server);
      final account = await db.getCurrentlySelectedServer();
      final requests = <(String, String?, String?, String?)>[];
      final mediaParts = <String>[];
      final mediaRanges = <String?>[];
      final releasePartial = Completer<void>();
      final network = StreamController<DownloadConnectivity>.broadcast();
      addTearDown(() async {
        if (!releasePartial.isCompleted) releasePartial.complete();
        await network.close();
      });
      final instance = Uri.parse(server.url).authority;
      fixture.listen((request) async {
        final host = request.headers.value(HttpHeaders.hostHeader)!;
        final part = request.uri.queryParameters['part']!;
        final destination =
            request.uri.pathSegments.last == otherId ? other : companion;
        requests.add((
          host,
          request.headers.value('X-Instance-Key'),
          request.headers.value(HttpHeaders.cookieHeader),
          request.headers.value(HttpHeaders.authorizationHeader),
        ));
        try {
          if (host == instance) {
            final response = request.response;
            if (request.headers.value(HttpHeaders.authorizationHeader) ==
                authorization) {
              response.statusCode = HttpStatus.temporaryRedirect;
              response.headers.set(HttpHeaders.locationHeader,
                  '${destination.origin}/videoplayback?signature=fixture&part=$part');
            } else {
              response.statusCode = HttpStatus.unauthorized;
              response.headers.set(
                  HttpHeaders.wwwAuthenticateHeader, 'Basic realm="Fixture"');
            }
          } else {
            mediaParts.add(part);
            final range = request.headers.value(HttpHeaders.rangeHeader);
            mediaRanges.add(range);
            final response = request.response;
            response.headers.contentType =
                ContentType(part == '251' ? 'audio' : 'video', 'webm');
            if (reconnect && mediaRanges.length == 1) {
              response.bufferOutput = false;
              response.add(bytes.take(2).toList());
              await response.flush();
              await releasePartial.future;
              response.add(bytes.skip(2).toList());
            } else if (reconnect && range == 'bytes=2-') {
              response.statusCode = HttpStatus.partialContent;
              response.headers
                  .set(HttpHeaders.contentRangeHeader, 'bytes 2-3/4');
              response.add(bytes.skip(2).toList());
            } else {
              response.add(bytes);
            }
          }
          await request.response.close();
        } on IOException {
          if (!reconnect) rethrow;
        }
      });
      service = _DownloadService((id) async {
        final base = direct ? companion.origin : server.url;
        AdaptiveFormat track(String itag, String type, String encoding,
                [String? quality]) =>
            AdaptiveFormat(
                null,
                '128000',
                null,
                '$base/videoplayback/$id?signature=fixture&part=$itag',
                itag,
                '$type/webm',
                '${bytes.length}',
                '1',
                '',
                'webm',
                encoding,
                quality,
                quality);
        return Video(videoId: id, adaptiveFormats: [
          track('251', 'audio', 'opus'),
          if (!audioOnly) track('243', 'video', 'vp9', '720p'),
        ]);
      });
      if (!audioOnly) {
        const mux = MethodChannel('flutter.arthenica.com/ffmpeg_kit');
        const events = MethodChannel('flutter.arthenica.com/ffmpeg_kit_event');
        late String output;
        messenger.setMockMethodCallHandler(events, (_) async => null);
        messenger.setMockMethodCallHandler(mux, (call) async {
          switch (call.method) {
            case 'ffmpegSession':
              output = (call.arguments['arguments'] as List).last as String;
              return {'sessionId': 1};
            case 'ffmpegSessionExecute':
              await File(output).writeAsBytes(bytes);
              return null;
            case 'abstractSessionGetReturnCode':
              return 0;
            default:
              return null;
          }
        });
        addTearDown(() {
          messenger.setMockMethodCallHandler(mux, null);
          messenger.setMockMethodCallHandler(events, null);
        });
      }

      final firstPrompt = Completer<void>();
      final firstAnswer = Completer<DownloadHostApproval?>();
      final prompts = <Uri>[];
      final connections = <String>[];
      await HttpOverrides.runZoned(() async {
        manager = DownloadManagerCubit(const DownloadManagerState(), _Player(),
            readConnectivity: () async => (wifi: false, online: true),
            connectivityChanges: network.stream,
            requestDownloadHostApproval: (origin, cancelled) async {
              prompts.add(origin);
              if (prompts.length == 1) {
                firstPrompt.complete();
                return Future.any([
                  firstAnswer.future,
                  cancelled.then<DownloadHostApproval?>((_) => null)
                ]);
              }
              return DownloadHostApproval.once;
            });
        await manager.setWifiOnly(false);
        expect(await manager.addDownload(video.videoId, audioOnly: audioOnly),
            isTrue);
        await firstPrompt.future.timeout(const Duration(seconds: 5));
        expect(prompts, [companion]);
        expect(connections, direct ? isEmpty : ['watch.example']);
        firstAnswer.complete(decision);

        if (reconnect) {
          await waitFor((state) => state.totalProgress > 0);
          network.add((wifi: false, online: false));
          await waitFor((state) =>
              !state.networkConnected && state.downloadProgresses.isEmpty);
          expect(mediaRanges, [null]);
          releasePartial.complete();
          network.add((wifi: false, online: true));
        }

        Future<void> waitForCompleted(String id) async {
          await waitFor((state) => state.videos
              .any((row) => row.videoId == id && row.downloadComplete));
          final result = db.getDownloadByVideoId(id)!;
          expect(await File(await result.downloadPath).readAsBytes(), bytes);
        }

        if (decision == null) {
          await waitFor((state) =>
              state.pausedVideoIds.contains(video.videoId) &&
              state.downloadProgresses.isEmpty);
          expect(connections, ['watch.example']);
          final paused = db.getDownloadByVideoId(video.videoId)!;
          expect(paused.downloadComplete, isFalse);
          expect(paused.downloadFailed, isFalse);
          expect(await File(await paused.downloadPath).exists(), isFalse);
          await manager.retryDownload(paused);
          await waitForCompleted(video.videoId);
          expect(prompts, [companion, companion]);
        } else {
          await waitForCompleted(video.videoId);
          if (reconnect) {
            expect(mediaRanges, [null, 'bytes=2-']);
            expect(prompts, [companion]);
          }
          expect(allowsMediaCompanionDownloadUrl(db, account, companion),
              decision == DownloadHostApproval.always);
          expect(
              await manager.addDownload(nextId, audioOnly: audioOnly), isTrue);
          await waitForCompleted(nextId);
          expect(prompts, [
            companion,
            if (decision != DownloadHostApproval.always) companion,
          ]);
          if (decision == DownloadHostApproval.always) {
            expect(
                allowsMediaCompanionDownloadUrl(db, account, other), isFalse);
            expect(await manager.addDownload(otherId, audioOnly: true), isTrue);
            await waitForCompleted(otherId);
            expect(prompts, [companion, other]);
          }
          if (!audioOnly) {
            expect(mediaParts, ['251', '243', '251', '243']);
          }
        }
        final outside = requests.where((request) => request.$1 != instance);
        expect(requests.where((request) => request.$1 == instance),
            everyElement((instance, 'fixture', 'SID=fixture', authorization)));
        expect(outside, isNotEmpty);
        for (final request in outside) {
          expect(request.$2, isNull);
          expect(request.$3, isNull);
          expect(request.$4, isNull);
        }
      }, createHttpClient: (context) {
        final client = _DirectHttpOverrides().createHttpClient(context);
        client.findProxy = (_) => 'DIRECT';
        client.connectionFactory = (uri, _, __) async {
          expect(uri.port, fixture.port);
          expect(uri.host,
              isIn(['watch.example', 'media.example', 'other.example']));
          connections.add(uri.host);
          final socket = await Socket.startConnect(
              InternetAddress.loopbackIPv4, fixture.port);
          return ConnectionTask.fromSocket(
              socket.socket.then((value) => SecureSocket.secure(value,
                  host: uri.host, onBadCertificate: (_) => true)),
              socket.cancel);
        };
        return GatewayHttpClient(client,
            resolve: (_, __) async => const GatewayResolvedSession(
                enabled: true, needsSignIn: false, cookies: 'SID=fixture'),
            updateSessionFromResponse: false);
      });
    });
  }

  test('download rejects an unrelated media origin before opening a connection',
      () async {
    await db.upsertDownload(video.copyWith(audioOnly: true));
    var requests = 0;
    final remote =
        await audioVideo(video.videoId, onRequest: (_) => requests++);
    remote.adaptiveFormats!.single.url =
        'http://localhost:${mediaServer!.port}/unrelated';
    service = _DownloadService((_) async => remote);
    await manager.setWifiOnly(false);
    await waitFor((state) =>
        state.videos.single.downloadComplete ||
        state.videos.single.downloadFailed);
    expect(manager.state.videos.single.downloadFailed, isTrue);
    expect(requests, 0);
  });

  test('download ranks only tracks that can use the selected instance',
      () async {
    await db.upsertDownload(video.copyWith(audioOnly: true));
    final requests = <String>[];
    final remote = await audioVideo(video.videoId,
        onRequest: (request) => requests.add(request.uri.path));
    final mixed = remote.copyWith(adaptiveFormats: [
      ...remote.adaptiveFormats!,
      AdaptiveFormat(null, '256000', null, 'https://unrelated.example/audio',
          '252', 'audio/webm', '8', '1', '', 'webm', 'opus', null, null),
    ]);
    service = _DownloadService((_) async => mixed);

    await manager.setWifiOnly(false);
    await waitFor((state) =>
        state.videos.single.downloadComplete ||
        state.videos.single.downloadFailed);
    expect(manager.state.videos.single.downloadComplete, isTrue);
    expect(requests, ['/audio']);
    expect(
        await File(await video.copyWith(audioOnly: true).downloadPath)
            .readAsBytes(),
        [0, 1, 2, 3, 4, 5, 6, 7]);
  });

  for (final outcome in [
    'third succeeds',
    'third succeeds after HTTP 500 metadata',
    'video succeeds with backup chapters',
    'budget exhausted',
    'format differs'
  ]) {
    test('download source routing after restart when $outcome', () async {
      await manager.deleteVideo(video);
      final primary = Server(
          id: 'download-b',
          url: 'http://127.0.0.1:${mediaServer!.port}',
          customHeaders: const {'X-Download-Account': 'primary'});
      const backup = Server(id: 'backup-a', url: 'https://backup-a.invalid');
      const current = Server(id: 'new-current', url: 'https://current.invalid');
      final thirdServer =
          await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
      addTearDown(() => thirdServer.close(force: true));
      thirdServer.defaultResponseHeaders.contentType = ContentType.binary;
      final third = Server(
          id: 'backup-c',
          url: 'http://127.0.0.1:${thirdServer.port}',
          customHeaders: const {'X-Download-Account': 'third'});
      await db.upsertServer(primary);
      await db.upsertServer(backup);
      await db.upsertServer(third);
      final needsChoice = outcome == 'format differs';
      final withVideo = outcome == 'video succeeds with backup chapters';
      final backupReturns500 =
          outcome == 'third succeeds after HTTP 500 metadata';
      final succeeds =
          outcome == 'third succeeds' || backupReturns500 || withVideo;
      await InstanceActivityPreferences.save(
          db,
          InstanceActivity.downloads,
          InstanceActivityPreference(
              primaryChoice: InstanceActivityPreferences.choiceId(primary),
              backups: [
                InstanceActivityPreferences.choiceId(backup),
                if (!needsChoice) InstanceActivityPreferences.choiceId(third),
              ]));
      const contentId = 'abcdefghijk';
      Video renditionFrom(Server source) {
        final audio = downloadRendition(contentId, source);
        if (!withVideo) return audio;
        return audio.copyWith(lengthSeconds: 60, chapters: [
          VideoChapter(
              title: source.accountId == primary.accountId
                  ? 'Failed primary'
                  : 'Winning backup',
              start: const Duration(seconds: 7))
        ], adaptiveFormats: [
          ...audio.adaptiveFormats!,
          AdaptiveFormat(null, '256000', null, '${source.url}/video', '247',
              'video/webm', '8', '1', '', 'webm', 'vp9', '720p', null)
        ]);
      }

      final remote = renditionFrom(primary);
      expect(
          await manager.addDownload(contentId,
              audioOnly: !withVideo,
              quality: '720p',
              container: DownloadContainer.webm,
              video: const Video(videoId: contentId, isListed: true)),
          isTrue);
      final queued = db.getDownloadByVideoId(contentId)!;
      final plan = queued.sourcePlan!;
      expect(plan.accounts.map((account) => account.accountId), [
        primary.accountId,
        backup.accountId,
        if (!needsChoice) third.accountId
      ]);
      final part = File('${await queued.stagingPath}.audio.part');
      await part.writeAsBytes([7, 7, 7]);
      final rendition = RenditionIdentity.fromSelection(
          remote, remote.adaptiveFormats!.first, primary)!;
      await File('${part.path}.identity').writeAsString(jsonEncode([
        queued.profileId,
        primary.accountId,
        Uri.parse(primary.url).origin,
        contentId,
        rendition.toJson(),
      ]));
      await manager.close();
      await db.useServer(current);
      await InstanceActivityPreferences.save(
          db, InstanceActivity.downloads, InstanceActivityPreference());
      await openManager();

      final firstRequests = <(String?, String?)>[];
      mediaServer!.listen((request) async {
        firstRequests.add((
          request.headers.value(HttpHeaders.rangeHeader),
          request.headers.value('X-Download-Account'),
        ));
        request.response.statusCode = HttpStatus.serviceUnavailable;
        await request.response.close();
      });
      final thirdRequests = <(String?, String?)>[];
      const bytes = [10, 11, 12, 13, 14, 15, 16, 17];
      thirdServer.listen((request) async {
        thirdRequests.add((
          request.headers.value(HttpHeaders.rangeHeader),
          request.headers.value('X-Download-Account'),
        ));
        request.response.add(bytes);
        await request.response.close();
      });
      final metadataAccounts = <Server>[];
      service = _DownloadService((id) async {
        final selected = metadataAccounts.last;
        if (selected.accountId == primary.accountId) return remote;
        if (succeeds && selected.accountId == third.accountId) {
          return renditionFrom(selected);
        }
        if (needsChoice) {
          return Video(videoId: id, adaptiveFormats: [
            AdaptiveFormat(null, '128000', null, '${backup.url}/audio', '140',
                'audio/mp4', '8', '1', '', 'mp4', 'aac', null, null),
          ]);
        }
        throw InvidiousServiceError('Temporary outage',
            statusCode: backupReturns500 ? 500 : 503);
      }, onServer: (account) => metadataAccounts.add(account!));

      if (withVideo) {
        const muxChannel = MethodChannel('flutter.arthenica.com/ffmpeg_kit');
        const muxEvents =
            MethodChannel('flutter.arthenica.com/ffmpeg_kit_event');
        late String output;
        messenger.setMockMethodCallHandler(muxEvents, (_) async => null);
        messenger.setMockMethodCallHandler(muxChannel, (call) async {
          switch (call.method) {
            case 'ffmpegSession':
              final arguments =
                  List<String>.from(call.arguments['arguments'] as List);
              final metadata = arguments
                  .firstWhere((arg) => arg.endsWith('.chapters.ffmetadata'));
              expect(
                  await File(metadata).readAsString(),
                  allOf(contains('Winning backup'),
                      isNot(contains('Failed primary'))));
              output = arguments.last;
              return {'sessionId': 1};
            case 'ffmpegSessionExecute':
              await File(output).writeAsBytes(bytes);
              return null;
            case 'abstractSessionGetReturnCode':
              return 0;
          }
          return null;
        });
        addTearDown(() {
          messenger.setMockMethodCallHandler(muxEvents, null);
          messenger.setMockMethodCallHandler(muxChannel, null);
        });
      }
      await manager.setWifiOnly(false);
      await waitFor((state) =>
          (state.videos.single.downloadComplete ||
              state.videos.single.downloadFailed) &&
          state.downloadProgresses.isEmpty);
      final saved = db.getDownloadByVideoId(contentId)!;
      expect(metadataAccounts.map((account) => account.accountId), [
        primary.accountId,
        backup.accountId,
        if (!needsChoice) third.accountId
      ]);
      expect(saved.attemptedSourceIds,
          metadataAccounts.map((account) => account.accountId));
      expect(firstRequests, [('bytes=3-', 'primary')]);
      expect(
          (await db.getCurrentlySelectedServer()).accountId, current.accountId);
      if (succeeds) {
        expect(saved.downloadComplete, isTrue);
        expect(
            thirdRequests, [(null, 'third'), if (withVideo) (null, 'third')]);
        expect(await File(await saved.downloadPath).readAsBytes(), bytes);
        expect(saved.accountId, third.accountId);
        expect(saved.playbackProvenance?.accountId, third.accountId);
        expect(
            saved.chapters?.single.title, withVideo ? 'Winning backup' : null);
      } else {
        expect(saved.downloadFailed, isTrue);
        expect(saved.accountId, primary.accountId);
        expect(thirdRequests, isEmpty);
        expect(await part.readAsBytes(), [7, 7, 7]);
        if (needsChoice) {
          final choices = manager.formatChoiceSource(saved)!;
          expect(choices.accountAt(db, choices.startIndex)?.accountId,
              backup.accountId);
          await manager.setWifiOnly(true);
          expect(
              await manager.changeDownloadFormat(saved,
                  sourcePlan: choices,
                  container: DownloadContainer.mp4,
                  quality: saved.quality,
                  renditionSelection: downloadRenditionSelection(
                      DownloadContainer.mp4, null, null, null)),
              isTrue);
          final revised = db.getDownloadByVideoId(contentId)!;
          expect(revised.accountId, backup.accountId);
          expect(revised.container, DownloadContainer.mp4);
          expect(revised.downloadFailed, isFalse);
          expect(await part.exists(), isFalse);
        }
      }
    });
  }

  test('upcoming Music jobs keep the initiating account and origin', () async {
    await manager.deleteVideo(video);
    final initiating =
        (await db.getCurrentlySelectedServer()).copyWith(id: 'queue-account');
    await db.useServer(initiating);
    final policy = MusicOfflinePolicy(
        queueRequest: (sourceOwner: cachedMusicOwner(initiating)!, order: 1));
    Future<bool> queue() => manager.addDownload(video.videoId,
        audioOnly: true,
        quality: highestAudioDownloadQuality,
        musicPolicy: policy);

    await db.useServer(initiating.copyWith(id: 'other-account'));
    expect(await queue(), isFalse);
    expect(db.getDownloadByVideoId(video.videoId), isNull);

    await db.useServer(initiating);
    expect(await Future.wait([queue(), queue()]), [true, false]);
    final job = manager.state.videos.single;
    expect(job.accountId, initiating.accountId);
    expect(job.musicPolicy, policy);
    expect(job.musicPolicy!.removeSponsorSegments, isTrue);
    expect(manager.state.waitingForWifiFor(job), isTrue);
    await manager.close();
    await db.upsertServer(initiating.copyWith(url: 'https://changed.invalid'));
    await openManager();

    var requests = 0;
    service = _DownloadService((_) async {
      requests++;
      throw StateError('Unexpected metadata request');
    });
    await manager.setWifiOnly(false);
    await waitFor((state) => state.videos.single.downloadFailed);
    expect(manager.state.videos.single.downloadFailureReason,
        DownloadFailureReason.origin);
    expect(requests, 0);
  });

  for (final revokeQueueOwner in [false, true]) {
    test(
        revokeQueueOwner
            ? 'restart rejects a removed upcoming queue account before transfer'
            : 'restart transfers a Music queue selection through Downloads',
        () async {
      await manager.close();
      await db.close();
      final path = p.join(documentsDirectory.path, 'upcoming-queue.db');
      db = SembastSqfDb(await databaseFactoryIo.openDatabase(path));
      await db.getProfiles();
      await db.saveSetting(SettingsValue('downloads-wifi-only', 'true'));
      await openManager();
      const queueAccount = Server(id: 'music-c', url: 'https://music.invalid');
      const current = Server(id: 'current-a', url: 'https://current.invalid');
      final transfer = Server(
          id: 'download-b',
          url: 'http://127.0.0.1:${mediaServer!.port}',
          customHeaders: const {'X-Selection': 'download-original'});
      await db.upsertServer(queueAccount);
      await db.upsertServer(transfer);
      await db.useServer(current);
      await InstanceActivityPreferences.save(
          db,
          InstanceActivity.music,
          InstanceActivityPreference(
              primaryChoice:
                  InstanceActivityPreferences.choiceId(queueAccount)));
      await InstanceActivityPreferences.save(
          db,
          InstanceActivity.downloads,
          InstanceActivityPreference(
              primaryChoice: InstanceActivityPreferences.choiceId(transfer)));
      final policy = MusicOfflinePolicy(
        wifiOnly: true,
        removeSponsorSegments: false,
        queueAccountId: queueAccount.accountId,
        queueRequest: (sourceOwner: cachedMusicOwner(queueAccount)!, order: 7),
      );
      final listed = Video(videoId: video.videoId, isListed: true);
      expect(
          await manager.addDownload(listed.videoId,
              audioOnly: true,
              quality: highestAudioDownloadQuality,
              musicPolicy: policy.copyWith(queueAccountId: current.accountId),
              video: listed),
          isFalse);
      expect(db.getDownloadByVideoId(listed.videoId), isNull);
      expect(
          await manager.addDownload(listed.videoId,
              audioOnly: true,
              quality: highestAudioDownloadQuality,
              musicPolicy: policy,
              video: listed),
          isTrue);
      final queued = db.getDownloadByVideoId(listed.videoId)!;
      expect(queued.accountId, transfer.accountId);
      expect(queued.musicPolicy, policy);
      expect(manager.state.waitingForWifiFor(queued), isTrue);
      await manager.close();

      await InstanceActivityPreferences.save(
          db,
          InstanceActivity.downloads,
          InstanceActivityPreference(
              primaryChoice: InstanceActivityPreferences.choiceId(current)));
      await db.upsertServer(transfer
          .copyWith(customHeaders: const {'X-Selection': 'download-current'}));
      if (revokeQueueOwner) await db.deleteServer(queueAccount);
      await db.close();
      db = SembastSqfDb(await databaseFactoryIo.openDatabase(path));
      final requests = <String>[];
      final metadataSources = <String>[];
      final remote = await audioVideo(listed.videoId, onRequest: (request) {
        requests.add(request.headers.value('X-Selection') ?? '');
      });
      service = _DownloadService((_) async => remote,
          onServer: (server) => metadataSources.add(server!.accountId));
      final connectivity = StreamController<bool>.broadcast();
      addTearDown(connectivity.close);
      await reopenWifiManager(connectivity.stream);
      await waitFor((state) => state.videos.isNotEmpty);
      expect(manager.state.videos.single.musicPolicy, policy);
      expect(manager.state.videos.single.accountId, transfer.accountId);
      connectivity.add(true);

      await waitFor((state) {
        final row = state.videos.single;
        return row.downloadComplete || row.downloadFailed;
      });
      final result = manager.state.videos.single;
      if (revokeQueueOwner) {
        expect(result.downloadFailureReason, DownloadFailureReason.origin);
        expect(metadataSources, isEmpty);
        expect(requests, isEmpty);
      } else {
        expect(result.downloadComplete, isTrue);
        expect(result.accountId, transfer.accountId);
        expect(metadataSources, [transfer.accountId]);
        expect(requests, ['download-current']);
        expect(await File(await result.effectivePath).readAsBytes(),
            [0, 1, 2, 3, 4, 5, 6, 7]);
      }
      expect(
          (await db.getCurrentlySelectedServer()).accountId, current.accountId);
    });
  }

  test('waiting upcoming songs retain their transfer order after restart',
      () async {
    await manager.deleteVideo(video);
    final owner = cachedMusicOwner(await db.getCurrentlySelectedServer())!;
    const ids = ['z-song', 'a-song', 'm-song'];
    for (final (order, id) in ids.indexed) {
      await manager.addDownload(id,
          audioOnly: true,
          quality: highestAudioDownloadQuality,
          musicPolicy: MusicOfflinePolicy(
              queueRequest: (sourceOwner: owner, order: order)));
    }
    await manager.close();
    await openManager();
    final requests = <String>[];
    service = _DownloadService((id) async {
      requests.add(id);
      throw StateError('Unavailable song');
    });
    await manager.setWifiOnly(false);
    await waitFor((state) => state.videos.every((row) => row.downloadFailed));
    expect(requests, ids);
  });

  test('a queued download retains its account after a same-server switch',
      () async {
    await manager.deleteVideo(video);
    final remote = await audioVideo(video.videoId);
    final original = Server(
        id: 'first-account',
        url: 'http://127.0.0.1:${mediaServer!.port}',
        authToken: 'first');
    final other = Server(
        id: 'second-account',
        url: 'http://127.0.0.1:${mediaServer!.port}',
        authToken: 'second');
    await db.useServer(original);
    await manager.addDownload(video.videoId, audioOnly: true);
    await db.useServer(other);
    await manager.close();
    await openManager();
    Server? requestedAccount;
    service = _DownloadService((_) async => remote,
        onServer: (server) => requestedAccount = server);

    await manager.setWifiOnly(false);
    await waitFor((state) => state.videos.single.downloadComplete);

    expect(requestedAccount?.accountId, original.accountId);
    expect(requestedAccount?.authToken, original.authToken);
    expect(
        db.getDownloadByVideoId(video.videoId)!.accountId, original.accountId);
    expect((await db.getCurrentlySelectedServer()).accountId, other.accountId);
  });

  test('download retries cannot move to a different account on the same server',
      () async {
    final remote = await audioVideo(video.videoId);
    final original = Server(
        id: 'retry-original',
        url: 'http://127.0.0.1:${mediaServer!.port}',
        authToken: 'first');
    final other = Server(
        id: 'retry-other',
        url: 'http://127.0.0.1:${mediaServer!.port}',
        authToken: 'second');
    await db.useServer(original);
    await db.upsertDownload(video.copyWith(audioOnly: true));
    final requests = <String>[];
    var attempts = 0;
    service = _DownloadService((_) async {
      if (++attempts == 1) {
        await db.useServer(other);
        throw const SocketException('Temporary failure');
      }
      return remote;
    }, onServer: (server) => requests.add(server!.accountId));

    await manager.setWifiOnly(false);
    await waitFor((state) => state.videos.single.downloadComplete);

    expect(requests, [original.accountId, original.accountId]);
    expect(
        db.getDownloadByVideoId(video.videoId)!.accountId, original.accountId);
  });

  Future<Server> queueDownloadWithBackends() async {
    final origin = 'http://127.0.0.1:${mediaServer!.port}';
    final selector = BackendSelector(
        'ROUTE',
        const [
          BackendOption('one', 'First'),
          BackendOption('two', 'Second'),
          BackendOption('three', 'Third'),
        ],
        automaticFallback: true);
    final owner = selector.withSelection(
        Server(
            id: 'download-owner',
            url: origin,
            customHeaders: {'X-Account': 'original'}),
        'one');
    await db.upsertServer(owner);
    await db.upsertDownload(
        video.copyWith(accountId: owner.accountId, audioOnly: true));
    await db.useServer(Server(
        id: 'another-account',
        url: origin,
        customHeaders: {'X-Account': 'other'}));
    return owner;
  }

  for (final status in [
    HttpStatus.notFound,
    HttpStatus.gone,
    HttpStatus.forbidden
  ]) {
    test(
        'audio transfer HTTP $status preserves the route and the requested language',
        () async {
      final owner = await queueDownloadWithBackends();
      await db.upsertDownload(
          db.getDownloadByVideoId(video.videoId)!.copyWith(audioTrackId: 'en'));
      final paths = <String>[];
      mediaServer!.listen((request) async {
        paths.add(request.uri.path);
        if (request.uri.path == '/high') {
          request.response.statusCode = status;
        } else {
          request.response.add([8, 7, 6, 5]);
        }
        await request.response.close();
      });
      final routes = <Server>[];
      AdaptiveFormat track(
              String path, String itag, String bitrate, String language) =>
          AdaptiveFormat(null, bitrate, null, '${owner.url}/$path', itag,
              'audio/webm', '4', '1', '', 'webm', 'opus', null, null,
              audioTrack: AudioTrack(id: language, displayName: language));
      service = _DownloadService(
          (id) async => Video(videoId: id, adaptiveFormats: [
                track('high', '251', '128000', 'en'),
                track('wrong-language', '251', '192000', 'es'),
                track('lower', '250', '80000', 'en'),
              ]),
          onServer: (server) => routes.add(server!));

      await manager.setWifiOnly(false);
      await waitFor((state) =>
          state.videos.single.downloadComplete ||
          state.videos.single.downloadFailed);
      final denied = status == HttpStatus.forbidden;
      expect(paths, denied ? ['/high'] : ['/high', '/lower']);
      expect(routes.map((route) => route.accountId),
          everyElement(owner.accountId));
      expect(routes.map((route) => route.backendSelector!.selectedValue(route)),
          denied ? ['one'] : ['one', 'one']);
      final row = manager.state.videos.single;
      expect(row.downloadComplete, !denied);
      if (denied) {
        expect(row.downloadFailureHttpStatus, HttpStatus.forbidden);
      } else {
        expect(await File(await row.effectivePath).readAsBytes(), [8, 7, 6, 5]);
      }
    });
  }

  test('a playback grant edit preserves an active same-origin download',
      () async {
    mockMediaCompanionTransport();
    const owner = Server(url: 'https://watch.example', id: 'download-owner');
    await db.upsertServer(owner);
    final job = video.copyWith(accountId: owner.accountId, audioOnly: true);
    await db.upsertDownload(job);
    manager.setVideos();
    service = _DownloadService((id) async => downloadRendition(id, owner));
    final started = Completer<void>();
    final finish = Completer<void>();
    const bytes = [0, 1, 2, 3, 4, 5, 6, 7];
    var requests = 0;
    mediaServer!.listen((request) async {
      requests++;
      expect(request.uri.path, '/audio');
      if (!started.isCompleted) started.complete();
      await finish.future;
      request.response.add(bytes);
      await request.response.close();
    });

    await HttpOverrides.runZoned(() async {
      await manager.setWifiOnly(false);
      try {
        await started.future.timeout(const Duration(seconds: 5));
        await db.setMediaCompanionOrigin(owner, 'https://media.example',
            enabled: true);
      } finally {
        finish.complete();
      }
      await waitFor((state) =>
          state.videos.single.downloadComplete ||
          state.videos.single.downloadFailed);
    },
        createHttpClient: (context) => _FixtureMediaClient(
            _DirectHttpOverrides().createHttpClient(context),
            mediaServer!.port));

    expect(requests, 1);
    expect(db.getDownloadByVideoId(job.videoId)!.downloadComplete, isTrue);
    expect(await File(await job.downloadPath).readAsBytes(), bytes);
  });

  test(
      'failed transfer changes backend on the saved account and restarts a changed rendition',
      () async {
    final owner = await queueDownloadWithBackends();
    const replacement = [41, 42, 43, 44, 45, 46, 47, 48];
    final transfers = <(String?, String?, String?)>[];
    mediaServer!.listen((request) async {
      final cookie = request.headers.value(HttpHeaders.cookieHeader);
      final range = request.headers.value(HttpHeaders.rangeHeader);
      transfers.add((cookie, range, request.headers.value('X-Account')));
      if (cookie == 'ROUTE=two') {
        request.response.add(replacement);
      } else if (transfers.length == 1) {
        request.response.statusCode = HttpStatus.partialContent;
        request.response.headers
            .set(HttpHeaders.contentRangeHeader, 'bytes 0-2/8');
        request.response.add([1, 2, 3]);
      } else {
        request.response.statusCode = HttpStatus.serviceUnavailable;
      }
      await request.response.close();
    });
    final requested = <Server>[];
    service = _DownloadService((id) async {
      final route = requested.last;
      final alternate = route.backendSelector!.selectedValue(route) == 'two';
      if (!alternate) return downloadRendition(id, route);
      final refreshed = manager.state.downloadProgresses[id]!;
      expect(refreshed.phase, DownloadPhase.preparing);
      expect(refreshed.count, 0);
      expect(refreshed.fraction, isNull);
      expect(refreshed.bytesPerSecond, isNull);
      return Video(videoId: id, adaptiveFormats: [
        AdaptiveFormat(null, '128000', null, '${route.url}/audio', '140',
            'audio/mp4', '8', '2', '', 'mp4', 'aac', null, null),
      ]);
    }, onServer: (server) => requested.add(server!));

    await manager.setWifiOnly(false);
    await waitFor((state) =>
        state.videos.single.downloadComplete ||
        state.videos.single.downloadFailed);

    expect(requested.map((route) => route.accountId),
        everyElement(owner.accountId));
    expect(
        requested.map((route) => route.backendSelector!.selectedValue(route)),
        ['one', 'two']);
    expect(transfers, [
      ('ROUTE=one', null, 'original'),
      ('ROUTE=one', 'bytes=3-', 'original'),
      ('ROUTE=two', null, 'original'),
    ]);
    final saved = db.getDownloadByVideoId(video.videoId)!;
    expect(saved.downloadComplete, isTrue);
    expect(saved.container, DownloadContainer.mp4);
    expect(await File(await saved.downloadPath).readAsBytes(), replacement);
    final storedOwner = db.getAccount(owner.accountId)!;
    expect(storedOwner.backendSelector!.selectedValue(storedOwner), 'one');
    expect(
        (await db.getCurrentlySelectedServer()).accountId, 'another-account');
  });

  test(
      'a long media Retry-After pauses downloads across backends and queued jobs',
      () async {
    final owner = await queueDownloadWithBackends();
    final next = video.copyWith(
        videoId: 'next-download', accountId: owner.accountId, audioOnly: true);
    await db.upsertDownload(next);
    final cookies = <String?>[];
    mediaServer!.listen((request) async {
      cookies.add(request.headers.value(HttpHeaders.cookieHeader));
      request.response.statusCode = HttpStatus.tooManyRequests;
      request.response.headers.set(HttpHeaders.retryAfterHeader, '120');
      await request.response.close();
    });
    final requested = <Server>[];
    Service freshService() =>
        _DownloadService((id) async => downloadRendition(id, requested.last),
            onServer: (server) => requested.add(server!));
    service = freshService();

    await manager.setWifiOnly(false);
    bool bothPaused(DownloadManagerState state) =>
        state.pausedVideoIds.containsAll([video.videoId, next.videoId]) &&
        state.downloadProgresses.isEmpty;
    await waitFor(bothPaused);
    await manager.retryDownload(db.getDownloadByVideoId(video.videoId)!);
    await waitFor(bothPaused);
    await manager.close();
    service = freshService();
    await openManager();
    await manager.retryDownload(db.getDownloadByVideoId(next.videoId)!);
    await waitFor(bothPaused);

    expect(requested.map((route) => route.accountId), [owner.accountId]);
    expect(cookies, ['ROUTE=one']);
    for (final saved in db.getAllDownloads()) {
      expect(saved.downloadComplete, isFalse);
      expect(saved.downloadFailed, isFalse);
      expect(saved.authenticationRequired, isFalse);
    }
  });

  test('a short media Retry-After waits before requesting the same backend',
      () async {
    await queueDownloadWithBackends();
    const bytes = [0, 1, 2, 3, 4, 5, 6, 7];
    final cookies = <String?>[];
    final cooldown = Stopwatch();
    mediaServer!.listen((request) async {
      cookies.add(request.headers.value(HttpHeaders.cookieHeader));
      if (cookies.length == 1) {
        request.response.statusCode = HttpStatus.tooManyRequests;
        request.response.headers.set(HttpHeaders.retryAfterHeader, '1');
        cooldown.start();
      } else {
        request.response.add(bytes);
      }
      await request.response.close();
    });
    final requested = <Server>[];
    Duration? beforeSecondMetadata;
    service = _DownloadService((id) async {
      if (requested.length == 2) beforeSecondMetadata = cooldown.elapsed;
      return downloadRendition(id, requested.last);
    }, onServer: (server) => requested.add(server!));

    await manager.setWifiOnly(false);
    await waitFor((state) =>
        state.videos.single.downloadComplete ||
        state.videos.single.downloadFailed ||
        state.pausedVideoIds.contains(video.videoId));

    expect(manager.state.videos.single.downloadComplete, isTrue);
    expect(
        beforeSecondMetadata, greaterThanOrEqualTo(const Duration(seconds: 1)));
    expect(cookies, ['ROUTE=one', 'ROUTE=one']);
    expect(await File(await video.downloadPath).readAsBytes(), bytes);
  });

  test(
      'pausing during a short media Retry-After cancels the wait and keeps the job paused',
      () async {
    await queueDownloadWithBackends();
    final cooldownRead = Completer<void>();
    final cookies = <String?>[];
    mediaServer!.listen((request) async {
      cookies.add(request.headers.value(HttpHeaders.cookieHeader));
      request.response.statusCode = HttpStatus.tooManyRequests;
      request.response.headers.set(HttpHeaders.retryAfterHeader, '2');
      await request.response.close();
    });
    final requested = <Server>[];
    service =
        _DownloadService((id) async => downloadRendition(id, requested.last),
            onServer: (server) => requested.add(server!),
            onRetryAfter: (header) {
              if (header == '2' && !cooldownRead.isCompleted) {
                cooldownRead.complete();
              }
            });

    await manager.setWifiOnly(false);
    await cooldownRead.future.timeout(const Duration(seconds: 5));
    final job = db.getDownloadByVideoId(video.videoId)!;
    await manager.pauseDownload(job);
    await waitFor((state) => state.downloadProgresses.isEmpty,
        timeout: const Duration(seconds: 1));
    await Future<void>.delayed(const Duration(milliseconds: 2100));

    expect(requested, hasLength(1));
    expect(cookies, ['ROUTE=one']);
    await manager.close();
    await openManager();
    expect(manager.state.pausedVideoIds, contains(job.videoId));
    expect(manager.state.videos.single.downloadFailed, isFalse);
    expect(manager.state.videos.single.downloadComplete, isFalse);
  });

  test(
      'a later download skips a recently blocked alternate for the one that completed',
      () async {
    final owner = await queueDownloadWithBackends();
    final next = video.copyWith(
        videoId: 'another-download',
        accountId: owner.accountId,
        audioOnly: true);
    await db.upsertDownload(next);
    final transfers = <String?>[];
    mediaServer!.listen((request) async {
      transfers.add(request.headers.value(HttpHeaders.cookieHeader));
      request.response.add([0, 1, 2, 3, 4, 5, 6, 7]);
      await request.response.close();
    });
    late Server route;
    final metadata = <(String, String?)>[];
    service = _DownloadService((id) async {
      final selected = route.backendSelector!.selectedValue(route);
      metadata.add((id, selected));
      if (selected == 'one') {
        throw InvidiousServiceError('Temporary outage', statusCode: 503);
      }
      if (selected == 'two') {
        throw InvidiousServiceError('Blocked backend',
            statusCode: 500,
            errorCode: 'This backend is blocked by YouTube. Please wait '
                'until it has refreshed itself or switch to another backend.');
      }
      return downloadRendition(id, route);
    }, onServer: (server) => route = server!);

    await manager.setWifiOnly(false);
    await waitFor((state) =>
        state.videos.length == 2 &&
        state.videos
            .every((job) => job.downloadComplete || job.downloadFailed));

    final first = metadata.first.$1;
    final second = first == video.videoId ? next.videoId : video.videoId;
    expect(metadata, [
      (first, 'one'),
      (first, 'two'),
      (first, 'three'),
      (second, 'one'),
      (second, 'three'),
    ]);
    expect(transfers, ['ROUTE=three', 'ROUTE=three']);
    expect(db.getAllDownloads().every((job) => job.downloadComplete), isTrue);
  });

  test(
      'a new job tries only its preference when all alternatives reported blocked',
      () async {
    final owner = await queueDownloadWithBackends();
    final second = video.copyWith(
        videoId: 'second-blocked', accountId: owner.accountId, audioOnly: true);
    await db.upsertDownload(second);
    final metadata = <String, List<String?>>{};
    service = Service(httpClient: MockClient((request) async {
      final routes =
          metadata.putIfAbsent(request.url.pathSegments.last, () => []);
      routes.add(request.headers[HttpHeaders.cookieHeader]);
      return http.Response(
          jsonEncode({
            'error': 'This backend is blocked by YouTube. Please wait '
                'until it has refreshed itself or switch to another backend.'
          }),
          500,
          headers: {'content-type': 'application/json'});
    }));
    await manager.setWifiOnly(false);
    await waitFor((state) => state.videos.every((job) => job.downloadFailed));
    expect(metadata.values, [
      ['ROUTE=one', 'ROUTE=two', 'ROUTE=three'],
      ['ROUTE=one']
    ]);
  });

  for (final mime in ['text/html', 'text/plain', 'image/png', 'audio/mp4']) {
    test('a declared $mime response cannot become a WebM audio download',
        () async {
      await queueDownloadWithBackends();
      var requests = 0;
      mediaServer!.listen((request) async {
        requests++;
        request.response.headers.contentType = ContentType.parse(mime);
        request.response.add(List.filled(8, 42));
        await request.response.close();
      });
      late Server route;
      service = _DownloadService((id) async {
        final metadata = downloadRendition(id, route);
        if (mime == 'text/html') metadata.adaptiveFormats!.single.clen = '';
        return metadata;
      }, onServer: (server) => route = server!);
      await manager.setWifiOnly(false);
      await waitFor((state) =>
          state.videos.single.downloadFailed ||
          state.videos.single.downloadComplete);
      expect(db.getDownloadByVideoId(video.videoId)!.downloadFailed, isTrue);
      expect(requests, 1);
      expect(await File(await video.downloadPath).exists(), isFalse);
    });
  }

  test('a refreshed ambiguous rendition starts at byte zero on the alternate',
      () async {
    await queueDownloadWithBackends();
    const replacement = [11, 12, 13, 14, 15, 16, 17, 18];
    final requests = <(String?, String?)>[];
    mediaServer!.listen((request) async {
      final cookie = request.headers.value(HttpHeaders.cookieHeader);
      final range = request.headers.value(HttpHeaders.rangeHeader);
      requests.add((cookie, range));
      if (cookie == 'ROUTE=one' && range != null) {
        request.response.statusCode = HttpStatus.serviceUnavailable;
      } else if (cookie == 'ROUTE=one') {
        request.response.statusCode = HttpStatus.partialContent;
        request.response.headers
            .set(HttpHeaders.contentRangeHeader, 'bytes 0-2/8');
        request.response.add([1, 2, 3]);
      } else if (range != null) {
        request.response.statusCode = HttpStatus.partialContent;
        request.response.headers
            .set(HttpHeaders.contentRangeHeader, 'bytes 3-7/8');
        request.response.add(replacement.sublist(3));
      } else {
        request.response.add(replacement);
      }
      await request.response.close();
    });
    late Server route;
    service = _DownloadService((id) async {
      final metadata = downloadRendition(id, route);
      final conflicting = downloadRendition(id, route).adaptiveFormats!.single
        ..itag = '250'
        ..bitrate = '64000';
      return metadata.copyWith(
          adaptiveFormats: [...metadata.adaptiveFormats!, conflicting]);
    }, onServer: (server) => route = server!);
    await manager.setWifiOnly(false);
    await waitFor((state) => state.videos.single.downloadComplete);
    expect(requests,
        [('ROUTE=one', null), ('ROUTE=one', 'bytes=3-'), ('ROUTE=two', null)]);
    expect(await File(await video.downloadPath).readAsBytes(), replacement);
  });

  test(
      'expired signed media renews once on the saved backend and keeps the opted-in title',
      () async {
    await queueDownloadWithBackends();
    await db.saveSetting(SettingsValue(dearrowSettingName, 'true'));
    await db.upsertDeArrowCache(
        DeArrowCache(video.videoId)..title = 'Edited title');
    final routes = <String?>[];
    mediaServer!.listen((request) async {
      routes.add(request.headers.value(HttpHeaders.cookieHeader));
      if (routes.length == 1) {
        request.response.statusCode = HttpStatus.forbidden;
      } else {
        request.response.add(List.filled(8, 9));
      }
      await request.response.close();
    });
    late Server route;
    service = _DownloadService((id) async {
      final result = downloadRendition(id, route);
      final format = result.adaptiveFormats!.single;
      if (routes.isEmpty) format.url = '${format.url}?expire=1';
      return result;
    }, onServer: (server) => route = server!);
    await manager.setWifiOnly(false);
    await waitFor((state) => state.videos.single.downloadComplete);
    expect(routes, ['ROUTE=one', 'ROUTE=one']);
    expect(db.getDownloadByVideoId(video.videoId)!.title, 'Edited title');
  });

  for (final (description, finalQuery, canRenew) in [
    ('expired', 'expire=1', true),
    ('current', 'expire=4102444800', false),
    ('ambiguous', 'expire=4102444800&expire=1', false),
  ]) {
    test('redirected signed media checks the $description final URL', () async {
      final owner = await queueDownloadWithBackends();
      final routes = <Server>[];
      final paths = <String>[];
      mediaServer!.listen((request) async {
        paths.add(request.uri.path);
        switch (request.uri.path) {
          case '/audio':
            request.response.statusCode = HttpStatus.found;
            request.response.headers
                .set(HttpHeaders.locationHeader, '/signed?$finalQuery');
          case '/signed':
            request.response.statusCode = HttpStatus.forbidden;
          case '/fresh':
            request.response.add(List.filled(8, 9));
          default:
            request.response.statusCode = HttpStatus.notFound;
        }
        await request.response.close();
      });
      service = _DownloadService((id) async {
        final result = downloadRendition(id, routes.last);
        result.adaptiveFormats!.single.url = routes.length == 1
            ? '${owner.url}/audio?expire=${canRenew ? 4102444800 : 1}'
            : '${owner.url}/fresh';
        return result;
      }, onServer: (server) => routes.add(server!));

      await HttpOverrides.runZoned(() async {
        await manager.setWifiOnly(false);
        await waitFor((state) =>
            state.videos.single.downloadComplete ||
            state.videos.single.downloadFailed);
      },
          createHttpClient: (context) => GatewayHttpClient(
              _DirectHttpOverrides().createHttpClient(context)));

      expect(paths, ['/audio', '/signed', if (canRenew) '/fresh']);
      expect(routes.map((route) => route.accountId),
          everyElement(owner.accountId));
      expect(routes.map((route) => route.backendSelector!.selectedValue(route)),
          ['one', if (canRenew) 'one']);
      final saved = db.getDownloadByVideoId(video.videoId)!;
      expect(saved.downloadComplete, canRenew);
      expect(saved.downloadFailed, !canRenew);
    });
  }

  for (final removeOriginal in [false, true]) {
    test(
        'a legacy download ${removeOriginal ? 'rejects a replacement account' : 'retains its existing account'} at the same URL',
        () async {
      await manager.deleteVideo(video);
      final remote = await audioVideo(video.videoId);
      final original = Server(
          url: 'http://127.0.0.1:${mediaServer!.port}',
          authToken: 'legacy-account');
      final replacement = Server(
          id: 'replacement-account',
          url: 'http://127.0.0.1:${mediaServer!.port}',
          authToken: 'replacement-account');
      await db.upsertServer(original);
      await db.useServer(original);
      await manager.addDownload(video.videoId, audioOnly: true);
      final queued = db.getDownloadByVideoId(video.videoId)!;
      final partial = File('${await queued.downloadPath}.audio.part');
      await partial.writeAsBytes([0, 1, 2]);
      await db.upsertServer(replacement);
      await db.useServer(replacement);
      if (removeOriginal) await db.deleteServer(original);
      final requests = <Server>[];
      service = _DownloadService((_) async => remote,
          onServer: (server) => requests.add(server!));

      await manager.setWifiOnly(false);
      await waitFor((state) =>
          state.videos.single.downloadComplete ||
          state.videos.single.downloadFailed);

      final saved = db.getDownloadByVideoId(video.videoId)!;
      expect(saved.accountId, original.accountId);
      if (removeOriginal) {
        expect(requests, isEmpty);
        expect(saved.downloadFailed, isTrue);
        expect(saved.downloadComplete, isFalse);
        expect(await partial.readAsBytes(), [0, 1, 2]);
      } else {
        expect(requests.single.accountId, original.accountId);
        expect(requests.single.authToken, original.authToken);
        expect(saved.downloadComplete, isTrue);
      }
      expect((await db.getCurrentlySelectedServer()).accountId,
          replacement.accountId);
    });
  }

  for (final wrapped in [false, true]) {
    test('expired gateway pauses a download across restart (Dio: $wrapped)',
        () async {
      await db.upsertDownload(video.copyWith(audioOnly: true));
      final partial = File('${await video.downloadPath}.audio.part');
      await partial.writeAsBytes([0, 1, 2]);
      var requests = 0;
      service = _DownloadService((_) async {
        requests++;
        if (wrapped) {
          throw DioException(
              requestOptions: RequestOptions(path: '/audio'),
              error: const GatewayAuthenticationRequired());
        }
        throw const GatewayAuthenticationRequired();
      });

      await manager.setWifiOnly(false);
      await waitFor((state) =>
          state.videos.single.authenticationRequired &&
          state.downloadProgresses.isEmpty);
      expect(requests, 1);
      expect(manager.state.videos.single.downloadFailed, isFalse);
      expect(manager.state.pausedVideoIds, contains(video.videoId));
      expect(await partial.readAsBytes(), [0, 1, 2]);
      await manager.close();
      await openManager();
      expect(manager.state.videos.single.authenticationRequired, isTrue);
      expect(requests, 1);

      final remote = await audioVideo(video.videoId);
      service = _DownloadService((_) async => remote);
      await manager.retryDownload(manager.state.videos.single);
      await waitFor((state) => state.videos.single.downloadComplete);
      expect(manager.state.videos.single.authenticationRequired, isFalse);
      expect(manager.state.pausedVideoIds, isEmpty);
    });
  }

  for (final (label, failure, signInRequired) in <(String, Object, bool)>[
    ('missing key', const NerdVpnAccessRequired('missing'), true),
    ('expired key', const NerdVpnAccessRequired('signInRequired'), true),
    ('waiting', const NerdVpnAccessRequired('waiting'), false),
    ('disabled', const NerdVpnAccessRequired('disabled'), false),
    ('denied', const NerdVpnAccessRequired('denied'), false),
    ('cooldown', const NerdVpnAccessRequired('unavailable'), false),
    (
      'Dio disabled',
      DioException(
          requestOptions: RequestOptions(path: '/audio'),
          error: const NerdVpnAccessRequired('disabled')),
      false
    ),
    (
      'gateway disabled',
      InvidiousServiceError('API access disabled',
          statusCode: 403,
          errorCode: 'access_disabled',
          isGatewayResponse: true),
      false
    ),
    (
      'gateway expired key',
      InvidiousServiceError('Invalid API key',
          statusCode: 401,
          errorCode: 'invalid_credentials',
          isGatewayResponse: true),
      true
    ),
    (
      'gateway cooldown',
      InvidiousServiceError('Try later',
          statusCode: 429, errorCode: 'rate_limited', isGatewayResponse: true),
      false
    ),
  ]) {
    test('NerdVPN $label pauses without download retries across restart',
        () async {
      await db.upsertDownload(video.copyWith(audioOnly: true));
      final partial = File('${await video.downloadPath}.audio.part');
      await partial.writeAsBytes([0, 1, 2]);
      var requests = 0;
      service = _DownloadService((_) async {
        requests++;
        throw failure;
      });

      await manager.setWifiOnly(false);
      await waitFor((state) =>
          state.downloadProgresses.isEmpty &&
          (state.videos.single.downloadFailed ||
              state.pausedVideoIds.contains(video.videoId)));
      expect(requests, 1);
      expect(manager.state.videos.single.downloadFailed, isFalse);
      expect(
          manager.state.videos.single.authenticationRequired, signInRequired);
      expect(manager.state.pausedVideoIds, contains(video.videoId));
      expect(await partial.readAsBytes(), [0, 1, 2]);
      await manager.close();
      await openManager();
      expect(
          manager.state.videos.single.authenticationRequired, signInRequired);
      expect(manager.state.pausedVideoIds, contains(video.videoId));
      expect(requests, 1);

      final remote = await audioVideo(video.videoId);
      service = _DownloadService((_) async => remote);
      await manager.retryDownload(manager.state.videos.single);
      await waitFor((state) => state.videos.single.downloadComplete);
      expect(manager.state.videos.single.authenticationRequired, isFalse);
      expect(manager.state.pausedVideoIds, isEmpty);
    });
  }

  test('switching people cancels metadata and ignores its late completion',
      () async {
    final originalLibrary = db.forProfile(db.profileId);
    final metadata = Completer<Video>();
    final started = Completer<void>();
    service = _DownloadService((_) {
      started.complete();
      return metadata.future;
    });
    await manager.setWifiOnly(false);
    await started.future;
    await manager.pauseForProfileSwitch().timeout(const Duration(seconds: 2));
    final person = await db.createProfile('Another person');
    await db.useProfile(person.id);
    await db.useServer(Server(
        profileId: person.id,
        id: 'another-account',
        url: 'https://instance.invalid'));
    await manager.reloadForProfile();
    metadata.complete(Video(videoId: video.videoId, title: 'Late result'));
    await Future<void>.delayed(Duration.zero);

    expect(manager.state.videos, isEmpty);
    expect(db.getAllDownloads(), isEmpty);
    expect(originalLibrary.getAllDownloads(), hasLength(1));
    expect(originalLibrary.getAllDownloads().single.downloadFailed, isFalse);
    expect(originalLibrary.getSettings('downloads-paused')!.value,
        contains(video.videoId));
    expect(await File(await video.downloadPath).exists(), isFalse);
  });

  test('stale actions cannot delete or resume another person\'s matching video',
      () async {
    final original = video.copyWith(downloadComplete: true);
    await db.upsertDownload(original);
    await File(await original.downloadPath).writeAsString('original');
    await manager.pauseForProfileSwitch();
    final person = await db.createProfile('Another person');
    await db.useProfile(person.id);
    await db.saveSetting(SettingsValue('downloads-wifi-only', 'true'));
    final other = video.copyWith(
        profileId: person.id, title: 'Other', downloadComplete: true);
    await db.upsertDownload(other);
    await File(await other.downloadPath).writeAsString('other');
    await manager.reloadForProfile();

    await manager.deleteVideo(original);
    await manager.retryDownload(original);
    await manager.pauseDownload(original);

    expect(db.getAllDownloads(), [other]);
    expect(manager.state.videos, [other]);
    expect(manager.state.pausedVideoIds, isEmpty);
    expect(await File(await other.downloadPath).readAsString(), 'other');
    expect(await File(await original.downloadPath).readAsString(), 'original');
  });

  test('a profile switch preserves an active partial and resumes its owner',
      () async {
    const originalBytes = [0, 1, 2, 3, 4, 5, 6, 7];
    const otherBytes = [8, 9, 10, 11, 12, 13, 14, 15];
    final releaseFirstResponse = Completer<void>();
    addTearDown(() {
      if (!releaseFirstResponse.isCompleted) releaseFirstResponse.complete();
    });
    final ranges = <String?>[];
    var originalRequests = 0;
    mediaServer!.listen((request) async {
      try {
        if (request.uri.queryParameters['person'] != 'default') {
          request.response.add(otherBytes);
        } else {
          ranges.add(request.headers.value(HttpHeaders.rangeHeader));
          if (++originalRequests == 1) {
            request.response.bufferOutput = false;
            request.response.add(originalBytes.take(3).toList());
            await request.response.flush();
            await releaseFirstResponse.future;
            request.response.add(originalBytes.skip(3).toList());
          } else {
            request.response.statusCode = HttpStatus.partialContent;
            request.response.headers
                .set(HttpHeaders.contentRangeHeader, 'bytes 3-7/8');
            request.response.add(originalBytes.skip(3).toList());
          }
        }
        await request.response.close();
      } on SocketException {
        // The profile switch intentionally closes the first response early.
      } on HttpException {
        // A cancelled connection can reject the remaining response bytes.
      }
    });
    Server? requestedAccount;
    service = _DownloadService((_) async {
      return Video(videoId: video.videoId, adaptiveFormats: [
        AdaptiveFormat(
            null,
            '128000',
            null,
            'http://127.0.0.1:${mediaServer!.port}/audio?person=${requestedAccount!.profileId}',
            '251',
            'audio/webm',
            '8',
            '1',
            '',
            'webm',
            'opus',
            null,
            null)
      ]);
    }, onServer: (server) => requestedAccount = server);
    await db.upsertDownload(video.copyWith(audioOnly: true));
    await manager.setWifiOnly(false);
    await waitFor((state) => state.totalProgress > 0).onError<TimeoutException>(
        (_, __) =>
            throw StateError('First transfer did not start: ${manager.state}'));
    await manager.pauseForProfileSwitch().timeout(const Duration(seconds: 2));
    releaseFirstResponse.complete();
    final originalLibrary = db.forProfile('default');
    final partial = File('${await video.downloadPath}.audio.part');
    expect(await partial.readAsBytes(), originalBytes.take(3).toList());

    final person = await db.createProfile('Other downloader');
    await db.useProfile(person.id);
    await db.useServer(Server(
        profileId: person.id,
        id: 'other-download-account',
        url: 'http://127.0.0.1:${mediaServer!.port}'));
    await manager.reloadForProfile();
    await manager.addDownload(video.videoId, audioOnly: true);
    await waitFor((state) => state.videos.single.downloadComplete)
        .onError<TimeoutException>((_, __) => throw StateError(
            'Other transfer did not complete: ${manager.state}'));
    final other = manager.state.videos.single;
    expect(await File(await other.downloadPath).readAsBytes(), otherBytes);
    expect(originalLibrary.getAllDownloads().single.downloadComplete, isFalse);
    expect(await partial.readAsBytes(), originalBytes.take(3).toList());

    await manager.pauseForProfileSwitch();
    await db.useProfile('default');
    await manager.reloadForProfile();
    await manager.close();
    await openManager();
    expect(manager.state.pausedVideoIds, contains(video.videoId));
    await manager.retryDownload(manager.state.videos.single);
    await waitFor((state) => state.videos.single.downloadComplete)
        .onError<TimeoutException>((_, __) => throw StateError(
            'Original resume did not complete: ${manager.state}'));
    expect(ranges, [null, 'bytes=3-']);
    expect(await File(await video.downloadPath).readAsBytes(), originalBytes);
    expect(await File(await other.downloadPath).readAsBytes(), otherBytes);
  });

  test('losing Wi-Fi cancels and later resumes a partial Music transfer',
      () async {
    const bytes = [0, 1, 2, 3, 4, 5, 6, 7];
    final changes = StreamController<bool>.broadcast();
    final releaseFirstResponse = Completer<void>();
    addTearDown(() async {
      if (!releaseFirstResponse.isCompleted) releaseFirstResponse.complete();
      await changes.close();
    });
    final ranges = <String?>[];
    mediaServer!.listen((request) async {
      try {
        ranges.add(request.headers.value(HttpHeaders.rangeHeader));
        if (ranges.length == 1) {
          request.response.bufferOutput = false;
          request.response.add(bytes.take(3).toList());
          await request.response.flush();
          await releaseFirstResponse.future;
        } else {
          request.response.statusCode = HttpStatus.partialContent;
          request.response.headers
              .set(HttpHeaders.contentRangeHeader, 'bytes 3-7/8');
        }
        request.response.add(bytes.skip(3).toList());
        await request.response.close();
      } on IOException {
        // Losing Wi-Fi intentionally closes the first response early.
      }
    });
    final owner = await db.getCurrentlySelectedServer();
    service = _DownloadService((id) async => downloadRendition(id, owner));
    await db.deleteDownload(video);
    await db.saveSetting(SettingsValue('downloads-wifi-only', 'false'));
    await reopenWifiManager(changes.stream);
    expect(
        await manager.addDownload(video.videoId,
            audioOnly: true,
            quality: highestAudioDownloadQuality,
            musicPolicy: const MusicOfflinePolicy(wifiOnly: true)),
        isTrue);
    final queued = manager.state.videos.single;
    expect(manager.state.waitingForWifiFor(queued), isTrue);
    expect(ranges, isEmpty);

    changes.add(true);
    await waitFor((state) => state.totalProgress > 0);
    final token = manager.state.downloadProgresses[queued.videoId]!.cancelToken;
    changes.add(false);
    await waitFor((state) =>
        state.waitingForWifiFor(queued) && state.downloadProgresses.isEmpty);

    expect(token.isCancelled, isTrue);
    expect(manager.state.pausedVideoIds, isEmpty);
    expect(manager.state.videos.single.downloadFailed, isFalse);
    final partial = File('${await queued.stagingPath}.audio.part');
    expect(await partial.readAsBytes(), bytes.take(3).toList());
    releaseFirstResponse.complete();

    changes.add(true);
    await waitFor((state) => state.videos.single.downloadComplete);

    final saved = manager.state.videos.single;
    expect(ranges, [null, 'bytes=3-']);
    expect(await File(await saved.downloadPath).readAsBytes(), bytes);
    expect(saved.musicPolicy?.wifiOnly, isTrue);
  });

  for (final pauseWhileOffline in [false, true]) {
    test(
        'network loss resumes compatible bytes (manual pause: $pauseWhileOffline)',
        () async {
      const bytes = [0, 1, 2, 3, 4, 5, 6, 7];
      final changes = StreamController<DownloadConnectivity>.broadcast();
      final releaseFirstResponse = Completer<void>();
      addTearDown(() async {
        if (!releaseFirstResponse.isCompleted) releaseFirstResponse.complete();
        await changes.close();
      });
      final ranges = <String?>[];
      mediaServer!.listen((request) async {
        try {
          ranges.add(request.headers.value(HttpHeaders.rangeHeader));
          if (ranges.length == 1) {
            request.response.bufferOutput = false;
            request.response.add(bytes.take(3).toList());
            await request.response.flush();
            await releaseFirstResponse.future;
          } else {
            request.response.statusCode = HttpStatus.partialContent;
            request.response.headers
                .set(HttpHeaders.contentRangeHeader, 'bytes 3-7/8');
          }
          request.response.add(bytes.skip(3).toList());
          await request.response.close();
        } on IOException {
          // Going offline interrupts the first response.
        }
      });
      final owner = await db.getCurrentlySelectedServer();
      service = _DownloadService((id) async => downloadRendition(id, owner));
      final queued =
          video.copyWith(audioOnly: true, accountId: owner.accountId);
      await manager.close();
      await db.upsertDownload(queued);
      await db.saveSetting(SettingsValue('downloads-wifi-only', 'false'));
      manager = DownloadManagerCubit(const DownloadManagerState(), _Player(),
          readConnectivity: () async => (wifi: false, online: false),
          connectivityChanges: changes.stream);
      await manager.addDownloads([]);
      expect(manager.state.waitingForNetworkFor(queued), isTrue);
      expect(ranges, isEmpty);

      changes.add((wifi: false, online: true));
      await waitFor((state) => state.totalProgress > 0);
      changes.add((wifi: false, online: false));
      await waitFor((state) => state.waitingForNetworkFor(queued));
      final partial = File('${await queued.stagingPath}.audio.part');
      expect(await partial.readAsBytes(), bytes.take(3).toList());
      expect(db.getDownloadByVideoId(queued.videoId)!.downloadFailed, isFalse);
      expect(manager.state.pausedVideoIds, isEmpty);
      releaseFirstResponse.complete();

      if (pauseWhileOffline) await manager.pauseDownload(queued);
      changes.add((wifi: false, online: true));
      if (pauseWhileOffline) {
        await waitFor((state) => state.networkConnected);
        expect(manager.state.pausedVideoIds, {queued.videoId});
        expect(manager.state.downloadProgresses, isEmpty);
        expect(ranges, [null]);
        await manager.retryDownload(queued);
      }
      await waitFor((state) => state.videos.single.downloadComplete);
      expect(ranges, [null, 'bytes=3-']);
      expect(await File(await queued.downloadPath).readAsBytes(), bytes);
    });
  }

  test('a compatible part lowers the space needed to resume and mux', () async {
    const bytes = [0, 1, 2, 3, 4, 5, 6, 7];
    final queued = video.copyWith(audioOnly: true);
    final owner = await db.getCurrentlySelectedServer();
    final remote = downloadRendition(queued.videoId, owner);
    service = _DownloadService((_) async => remote);
    await db.upsertDownload(queued.copyWith(accountId: owner.accountId));
    final part = File('${await queued.stagingPath}.audio.part');
    await part.writeAsBytes(bytes.take(3).toList());
    final rendition = RenditionIdentity.fromSelection(
        remote, remote.adaptiveFormats!.single, owner)!;
    final marker = jsonEncode([
      queued.profileId,
      owner.accountId,
      Uri.parse(owner.url).origin,
      queued.videoId,
      rendition.toJson()
    ]);
    await File('${part.path}.identity').writeAsString(marker);
    var available = 12;
    messenger.setMockMethodCallHandler(storageChannel, (call) async {
      if (call.method == 'downloadCapacity') {
        return {'volume': 'internal', 'availableBytes': available};
      }
      return null;
    });
    final ranges = <String?>[];
    mediaServer!.listen((request) async {
      ranges.add(request.headers.value(HttpHeaders.rangeHeader));
      request.response
        ..statusCode = HttpStatus.partialContent
        ..headers.set(HttpHeaders.contentRangeHeader, 'bytes 3-7/8')
        ..add(bytes.skip(3).toList());
      await request.response.close();
    });

    await manager.setWifiOnly(false);
    await waitFor((state) =>
        state.waitingForSpaceFor(queued) && state.downloadProgresses.isEmpty);
    expect(ranges, isEmpty);
    expect(await part.readAsBytes(), bytes.take(3).toList());
    expect(await File('${part.path}.identity').readAsString(), marker);
    expect(db.getDownloadByVideoId(queued.videoId)!.downloadFailed, isFalse);

    available = 13; // Five bytes remaining plus an eight-byte staged output.
    await manager.retryDownload(queued);
    await waitFor((state) =>
        state.videos.single.downloadComplete &&
        state.downloadProgresses.isEmpty);
    expect(ranges, ['bytes=3-']);
    expect(await File(await queued.downloadPath).readAsBytes(), bytes);
    expect(await part.exists(), isFalse);
  });

  test('external publication budgets a second copy on a shared volume',
      () async {
    final queued = video.copyWith(audioOnly: true, folderUri: folder);
    await db.upsertDownload(queued);
    var mediaRequests = 0;
    final remote =
        await audioVideo(queued.videoId, onRequest: (_) => mediaRequests++);
    service = _DownloadService((_) async => remote);
    var destinationVolume = 'internal';
    var destinationAvailable = 20;
    List<int>? written;
    messenger.setMockMethodCallHandler(storageChannel, (call) async {
      switch (call.method) {
        case 'downloadCapacity':
          final target = (call.arguments as Map).values.single as String;
          final external = target == folder;
          return {
            'volume': external ? destinationVolume : 'internal',
            'availableBytes': external ? destinationAvailable : 20
          };
        case 'prepareDocument':
          return document;
        case 'writeDocument':
          written =
              await File(call.arguments['source'] as String).readAsBytes();
      }
      return null;
    });
    await manager.setWifiOnly(false);
    await waitFor((state) =>
        state.waitingForSpaceFor(queued) && state.downloadProgresses.isEmpty);
    expect(mediaRequests, 0); // The same volume needs twenty-four bytes.

    destinationVolume = 'external';
    destinationAvailable = 7;
    await manager.retryDownload(queued);
    await waitFor((state) =>
        state.waitingForSpaceFor(queued) && state.downloadProgresses.isEmpty);
    expect(mediaRequests, 0); // A separate volume still needs eight bytes.

    destinationAvailable = 8;
    await manager.retryDownload(queued);
    await waitFor((state) =>
        state.videos.single.downloadComplete &&
        state.downloadProgresses.isEmpty);
    expect(mediaRequests, 1);
    expect(written, [0, 1, 2, 3, 4, 5, 6, 7]);
    expect(manager.state.videos.single.storageUri, document);
  });

  test('an incompatible part cannot block space for its replacement', () async {
    final queued = video.copyWith(audioOnly: true);
    final remote = await audioVideo(queued.videoId);
    service = _DownloadService((_) async => remote);
    await db.upsertDownload(queued);
    final part = File('${await queued.stagingPath}.audio.part');
    await part.writeAsBytes(List.filled(8, 1));
    await File('${part.path}.identity').writeAsString('stale rendition');
    messenger.setMockMethodCallHandler(storageChannel, (call) async {
      if (call.method == 'downloadCapacity') {
        final stale = await part.exists() &&
            await File('${part.path}.identity').readAsString() ==
                'stale rendition';
        return {'volume': 'internal', 'availableBytes': stale ? 12 : 20};
      }
      return null;
    });

    await manager.setWifiOnly(false);
    await waitFor((state) => state.videos.single.downloadComplete);
    expect(await File(await queued.downloadPath).readAsBytes(),
        [0, 1, 2, 3, 4, 5, 6, 7]);
  });

  test(
      'a provider with unknown capacity can report disk full during publication',
      () async {
    final queued = video.copyWith(audioOnly: true, folderUri: folder);
    var mediaRequests = 0;
    final remote =
        await audioVideo(queued.videoId, onRequest: (_) => mediaRequests++);
    service = _DownloadService((_) async => remote);
    await db.upsertDownload(queued);
    final existing = <Object?>[];
    var writeAttempts = 0;
    messenger.setMockMethodCallHandler(storageChannel, (call) async {
      switch (call.method) {
        case 'prepareDocument':
          existing.add(call.arguments['existing']);
          return document;
        case 'writeDocument':
          if (++writeAttempts == 1) {
            throw PlatformException(code: 'download_no_space');
          }
          expect(await File(call.arguments['source'] as String).readAsBytes(),
              [0, 1, 2, 3, 4, 5, 6, 7]);
      }
      return null;
    });
    await manager.setWifiOnly(false);
    await waitFor((state) =>
        state.waitingForSpaceFor(queued) && state.downloadProgresses.isEmpty);
    final waiting = db.getDownloadByVideoId(queued.videoId)!;
    expect(waiting.storageUri, document);
    expect(waiting.downloadFailed, isFalse);
    expect(waiting.storageFailed, isFalse);
    expect(await File('${await queued.stagingPath}.audio.part').length(), 8);

    await manager.retryDownload(waiting);
    await waitFor((state) => state.videos.single.downloadComplete);
    expect(existing, [null, document]);
    expect(mediaRequests, 1);
  });

  test('malformed image error bodies cannot fail the media download', () async {
    final audio = video.copyWith(audioOnly: true);
    await db.upsertDownload(audio);
    manager.setVideos();
    var mediaRequests = 0;
    final remote = await audioVideoWithArtwork(
        audioDelay: const Duration(milliseconds: 200),
        onAudio: (_) => mediaRequests++,
        onArtwork: (request) async {
          request.response.statusCode = 502;
          request.response.headers.contentType = ContentType.json;
          request.response.write('upstream gateway unavailable');
          await request.response.close();
        });
    service = _DownloadService((_) async => remote);

    await manager.setWifiOnly(false);
    await waitFor((state) => state.downloadProgresses.isEmpty);

    expect(manager.state.videos.single.downloadFailed, isFalse);
    expect(manager.state.videos.single.downloadComplete, isTrue);
    expect(mediaRequests, 1);
    expect(await File(await audio.downloadPath).readAsBytes(),
        [0, 1, 2, 3, 4, 5, 6, 7]);
    final cover = await audio.thumbnailPath;
    expect(await File(cover).exists(), isFalse);
    expect(await File('$cover.part').exists(), isFalse);
  });

  test('music audio download saves its proxied cover with instance headers',
      () async {
    const coverPath = '/ggpht/music-cover';
    final requests = <(String, String?)>[];
    final remote = await audioVideoWithArtwork(onArtwork: (request) async {
      requests.add((request.uri.path, request.headers.value('X-Instance-Key')));
      request.response.add([10, 11, 12]);
      await request.response.close();
    }, onAudio: (request) {
      requests.add((request.uri.path, request.headers.value('X-Instance-Key')));
    });
    const cover = 'https://lh3.googleusercontent.com/music-cover';
    final audio = video.copyWith(
        audioOnly: true,
        musicMetadata: MusicMetadata(
            title: 'Song',
            artist: 'Artist',
            thumbnails: [ImageObject(null, cover, 500, 500)]));
    // The generic path can belong to a video thumbnail left by an older
    // version. A new cover must be independently fetched and stored.
    final poster = File(await audio.thumbnailPath);
    await poster.writeAsBytes([1, 2]);
    await db.upsertDownload(audio);
    manager.setVideos();
    service = _DownloadService((_) async => remote);

    await manager.setWifiOnly(false);
    await waitFor((state) => state.videos.single.downloadComplete);

    expect(
        requests,
        unorderedEquals(
            [(coverPath, 'artwork-instance'), ('/audio', 'artwork-instance')]));
    final saved = manager.state.videos.single;
    final localCover = (await saved.existingSongCover)!;
    expect(await localCover.readAsBytes(), [10, 11, 12]);
    final stockPoster = (await saved.stockSongPosterFile)!;
    await stockPoster.writeAsBytes([3]);
    expect((await saved.existingSongArtwork)?.path, localCover.path);
    expect(await poster.readAsBytes(), [1, 2]);
    expect(await saved.copyWith(accountId: 'other-account').existingSongCover,
        isNull);
    expect(await saved.copyWith(profileId: 'other-profile').existingSongCover,
        isNull);
    expect(
        await saved
            .copyWith(
                musicMetadata: MusicMetadata(
                    title: 'Song',
                    artist: 'Artist',
                    thumbnails: [
                  ImageObject(
                      null, 'https://lh3.googleusercontent.com/other', 500, 500)
                ]))
            .existingSongCover,
        isNull);
    await manager.deleteVideo(saved);
    expect(await localCover.exists(), isFalse);
    expect(await (await saved.songCoverDirectory).exists(), isFalse);
  });

  test('unsupported Google cover is skipped without delaying audio download',
      () async {
    final remote = await audioVideoWithArtwork(onArtwork: (_) async {
      fail('Unsupported artwork must not start a transfer');
    });
    final audio = video.copyWith(
        audioOnly: true,
        musicMetadata:
            MusicMetadata(title: 'Song', artist: 'Artist', thumbnails: [
          ImageObject(null, 'https://s.ytimg.com/yts/img/cover.png', 500, 500)
        ]));
    await db.upsertDownload(audio);
    manager.setVideos();
    service =
        _DownloadService((_) async => remote.copyWith(videoThumbnails: []));
    final destinations = <Uri>[];
    await HttpOverrides.runZoned(() async {
      await manager.setWifiOnly(false);
      await waitFor((state) =>
          state.videos.single.downloadComplete ||
          state.videos.single.downloadFailed);
    },
        createHttpClient: (context) => _DirectHttpOverrides()
            .createHttpClient(context)
          ..connectionFactory = (uri, _, __) {
            destinations.add(uri);
            if (uri.host != '127.0.0.1') {
              throw const SocketException('Unexpected artwork connection');
            }
            return Socket.startConnect(InternetAddress.loopbackIPv4, uri.port);
          });
    expect(manager.state.videos.single.downloadComplete, isTrue);
    expect(destinations.map((uri) => uri.path), ['/audio']);
    expect(await File(await audio.thumbnailPath).exists(), isFalse);
  });

  for (final source in ['music', 'video', 'video fallback']) {
    test('download chooses usable artwork from $source', () async {
      final paths = <String>[];
      final audioPaths = <String>[];
      final remote = await audioVideoWithArtwork(onArtwork: (request) async {
        paths.add(request.uri.path);
        expect(request.headers.value('X-Instance-Key'), 'artwork-instance');
        request.response.add([10, 11, 12]);
        await request.response.close();
      }, onAudio: (request) {
        audioPaths.add(request.uri.path);
        expect(request.headers.value('X-Instance-Key'), 'artwork-instance');
      });
      final unsupported = ImageObject(
          null, 'https://s.ytimg.com/yts/img/cover.png', 1000, 1000);
      final supported = ImageObject(
          null,
          source == 'music'
              ? 'https://lh3.googleusercontent.com/music-cover'
              : 'https://i.ytimg.com/vi/music-cover/cover.jpg',
          100,
          100);
      final audio = video.copyWith(
          audioOnly: true,
          musicMetadata: source == 'video'
              ? null
              : MusicMetadata(title: 'Song', artist: 'Artist', thumbnails: [
                  unsupported,
                  if (source == 'music') supported,
                ]));
      await db.upsertDownload(audio);
      manager.setVideos();
      service = _DownloadService((_) async => source == 'video'
          ? remote.copyWith(videoThumbnails: [unsupported, supported])
          : remote);
      final destinations = <Uri>[];

      await HttpOverrides.runZoned(() async {
        await manager.setWifiOnly(false);
        await waitFor((state) =>
            state.videos.single.downloadComplete ||
            state.videos.single.downloadFailed);
      },
          createHttpClient: (context) => _DirectHttpOverrides()
              .createHttpClient(context)
            ..connectionFactory = (uri, _, __) {
              destinations.add(uri);
              if (uri.host != '127.0.0.1') {
                throw const SocketException('Unexpected artwork connection');
              }
              return Socket.startConnect(
                  InternetAddress.loopbackIPv4, uri.port);
            });

      expect(manager.state.videos.single.downloadComplete, isTrue);
      expect(paths, [
        if (source == 'music') '/ggpht/music-cover',
        if (source == 'video') '/vi/music-cover/cover.jpg',
        if (source == 'video fallback') '/vi/${video.videoId}/default.jpg',
      ]);
      expect(audioPaths, ['/audio']);
      // Both HTTP transfers may share one loopback keep-alive connection.
      expect(destinations, isNotEmpty);
      expect(destinations.every((uri) => uri.host == '127.0.0.1'), isTrue);
      expect(await File(await audio.downloadPath).readAsBytes(),
          [0, 1, 2, 3, 4, 5, 6, 7]);
      final poster = File(await audio.thumbnailPath);
      if (source == 'video') {
        expect(await poster.readAsBytes(), [10, 11, 12]);
      } else {
        expect(await poster.exists(), isFalse);
        final cover = await manager.state.videos.single.existingSongCover;
        if (source == 'music') {
          expect(await cover!.readAsBytes(), [10, 11, 12]);
        } else {
          expect(cover, isNull);
          final saved = manager.state.videos.single;
          final stock = (await saved.stockSongPosterFile)!;
          expect((await saved.existingSongArtwork)?.path, stock.path);
          expect(await stock.readAsBytes(), [10, 11, 12]);
          expect(await saved.copyWith(accountId: 'other').existingSongArtwork,
              isNull);
          expect(await saved.copyWith(profileId: 'other').existingSongArtwork,
              isNull);
          await manager.deleteVideo(saved);
          expect(await stock.exists(), isFalse);
        }
      }
    });
  }

  for (final relative in [false, true]) {
    test(
        'old queued Music frame is saved as a stock poster (relative=$relative)',
        () async {
      final headers = <String?>[];
      final remote = await audioVideoWithArtwork(onArtwork: (request) async {
        headers.add(request.headers.value('X-Instance-Key'));
        if (headers.last != 'artwork-instance') {
          request.response.statusCode = HttpStatus.unauthorized;
        } else {
          request.response.add([10, 11, 12]);
        }
        await request.response.close();
      });
      final cover = relative
          ? '/vi/${video.videoId}/default.jpg'
          : 'http://127.0.0.1:${mediaServer!.port}/vi/${video.videoId}/default.jpg';
      final fallback = ImageObject(null, cover, 320, 180);
      final audio = video.copyWith(
          audioOnly: true,
          musicMetadata: MusicMetadata(
              title: 'Song', artist: 'Artist', thumbnails: [fallback]));
      // Model a queued download saved by older bookmarks, which copied the
      // backend fallback into MusicMetadata without its source information.
      await db.upsertDownload(audio);
      manager.setVideos();
      service = _DownloadService(
          (_) async => remote.copyWith(videoThumbnails: [fallback]));

      await manager.setWifiOnly(false);
      await waitFor((state) => state.videos.single.downloadComplete);

      expect(headers, ['artwork-instance']);
      expect(await File(await audio.thumbnailPath).exists(), isFalse);
      final saved = manager.state.videos.single;
      expect(saved.musicMetadata!.thumbnails, isEmpty);
      expect(await saved.existingSongCover, isNull);
      expect(
          await (await saved.existingSongArtwork)!.readAsBytes(), [10, 11, 12]);
    });
  }

  test('missing catalog and HD covers use the available Art Track rendition',
      () async {
    final paths = <String>[];
    final remote = await audioVideoWithArtwork(onArtwork: (request) async {
      paths.add(request.uri.path);
      expect(request.headers.value('X-Instance-Key'), 'artwork-instance');
      if (request.uri.path.startsWith('/ggpht/') ||
          request.uri.path.endsWith('/maxresdefault.jpg')) {
        request.response.statusCode = HttpStatus.notFound;
      } else {
        request.response.add([1, 2, 3]);
      }
      await request.response.close();
    });
    final audio = video.copyWith(
        audioOnly: true,
        musicMetadata:
            MusicMetadata(title: 'Song', artist: 'Artist', thumbnails: [
          ImageObject(
              null, 'https://lh3.googleusercontent.com/missing', 500, 500),
        ]));
    await db.upsertDownload(audio);
    manager.setVideos();
    service = _DownloadService((_) async => remote.copyWith(
            author: 'Artist - Topic',
            title: 'Song',
            genre: 'Music',
            description:
                'Provided to YouTube by Label\n\nSong · Artist\n\nAlbum\n\n℗ Label\n\nAuto-generated by YouTube.',
            videoThumbnails: [
              ImageObject(null, '/vi/${video.videoId}/default.jpg', 1280, 720),
              ImageObject(
                  null, '/vi/${video.videoId}/maxresdefault.jpg', 1280, 720),
              ImageObject(null, '/vi/${video.videoId}/hqdefault.jpg', 480, 360),
              ImageObject(null, '/vi/wrongSongID/maxres.jpg', 2560, 1440),
            ]));
    await manager.setWifiOnly(false);
    await waitFor((state) => state.videos.single.downloadComplete);
    final saved = manager.state.videos.single;
    expect(saved.musicMetadata!.isArtTrack, isTrue);
    expect(saved.musicMetadata!.album, 'Album');
    expect(paths, [
      '/ggpht/missing',
      '/vi/${video.videoId}/maxresdefault.jpg',
      '/vi/${video.videoId}/hqdefault.jpg'
    ]);
    expect(await saved.existingSongCover, isNull);
    expect(await (await saved.existingSongArtwork)!.readAsBytes(), [1, 2, 3]);
  });

  test('media starts while artwork is pending and artwork is committed whole',
      () async {
    final audio = video.copyWith(audioOnly: true);
    await db.upsertDownload(audio);
    manager.setVideos();
    final artworkStarted = Completer<void>();
    final mediaStarted = Completer<void>();
    final releaseArtwork = Completer<void>();
    addTearDown(() {
      if (!releaseArtwork.isCompleted) releaseArtwork.complete();
    });
    final headers = <String?>[];
    final remote = await audioVideoWithArtwork(onArtwork: (request) async {
      headers.add(request.headers.value('X-Instance-Key'));
      request.response.add([10, 11]);
      await request.response.flush();
      artworkStarted.complete();
      await releaseArtwork.future;
      request.response.add([12, 13]);
      await request.response.close();
    }, onAudio: (request) {
      headers.add(request.headers.value('X-Instance-Key'));
      mediaStarted.complete();
    });
    service = _DownloadService((_) async => remote);

    await manager.setWifiOnly(false);
    await artworkStarted.future.timeout(const Duration(seconds: 2));
    await mediaStarted.future.timeout(const Duration(seconds: 2));
    final artwork = File(await audio.thumbnailPath);
    expect(await artwork.exists(), isFalse);
    expect(manager.state.videos.single.downloadComplete, isFalse);
    releaseArtwork.complete();
    await waitFor((state) => state.videos.single.downloadComplete);

    expect(headers, ['artwork-instance', 'artwork-instance']);
    expect(await artwork.readAsBytes(), [10, 11, 12, 13]);
    expect(await File('${artwork.path}.part').exists(), isFalse);
    expect(await File(await audio.downloadPath).readAsBytes(),
        [0, 1, 2, 3, 4, 5, 6, 7]);
  });

  test('stalled artwork has a deadline and does not retry completed media',
      () async {
    final audio = video.copyWith(audioOnly: true);
    await db.upsertDownload(audio);
    manager.setVideos();
    final artworkStarted = Completer<void>();
    final releaseArtwork = Completer<void>();
    addTearDown(() {
      if (!releaseArtwork.isCompleted) releaseArtwork.complete();
    });
    var mediaRequests = 0;
    var metadataRequests = 0;
    var artworkRequests = 0;
    final remote = await audioVideoWithArtwork(
        onArtwork: (request) async {
          artworkRequests++;
          request.response.add([10, 11]);
          await request.response.flush();
          if (!artworkStarted.isCompleted) artworkStarted.complete();
          await releaseArtwork.future;
          await request.response.close();
        },
        onAudio: (_) => mediaRequests++);
    service = _DownloadService((_) async {
      metadataRequests++;
      return remote;
    });

    const deadline = Duration(seconds: 5);
    const watchdog = Duration(seconds: 8);
    final scheduled = <_ArtworkDeadline>[];
    final timers = ZoneSpecification(
        createTimer: (self, delegate, zone, duration, callback) {
      if (duration != deadline) {
        return delegate.createTimer(zone, duration, callback);
      }
      // This private audio job schedules one five-second timer. Its real
      // cancellation callback still runs in the download's original zone.
      final timer = _ArtworkDeadline(duration, zone.bindCallback(callback));
      scheduled.add(timer);
      return timer;
    });
    Future<void> finishDownload() async {
      await runZoned(() => manager.setWifiOnly(false),
          zoneSpecification: timers);
      await artworkStarted.future;
      await waitFor((state) =>
          state.downloadProgresses[audio.videoId]?.phase ==
          DownloadPhase.finishing);
      final timer = scheduled.single;
      timer.elapse(deadline - const Duration(milliseconds: 1));
      expect(timer.isActive, isTrue);
      expect(manager.state.videos.single.downloadComplete, isFalse);
      timer.elapse(const Duration(milliseconds: 1));
      expect(timer.tick, 1);
      await waitFor((state) => state.videos.single.downloadComplete,
          timeout: watchdog);
    }

    await finishDownload().timeout(watchdog);

    expect(metadataRequests, 1);
    expect(mediaRequests, 1);
    expect(artworkRequests, 1);
    expect(scheduled, hasLength(1));
    expect(manager.state.videos.single.downloadFailed, isFalse);
    expect(await File(await audio.downloadPath).readAsBytes(),
        [0, 1, 2, 3, 4, 5, 6, 7]);
    final path = await audio.thumbnailPath;
    expect(await File(path).exists(), isFalse);
    expect(await File('$path.part').exists(), isFalse);
  });

  test('deleting during artwork transfer joins cleanup before removing files',
      () async {
    final audio = video.copyWith(audioOnly: true);
    await db.upsertDownload(audio);
    manager.setVideos();
    final artworkStarted = Completer<void>();
    final releaseArtwork = Completer<void>();
    addTearDown(() {
      if (!releaseArtwork.isCompleted) releaseArtwork.complete();
    });
    final remote = await audioVideoWithArtwork(onArtwork: (request) async {
      request.response.add([10, 11]);
      await request.response.flush();
      artworkStarted.complete();
      await releaseArtwork.future;
      request.response.add([12, 13]);
      await request.response.close();
    });
    service = _DownloadService((_) async => remote);

    await manager.setWifiOnly(false);
    await artworkStarted.future;
    await manager.deleteVideo(audio).timeout(const Duration(seconds: 2));
    releaseArtwork.complete();

    expect(db.getDownloadByVideoId(audio.videoId), isNull);
    expect(manager.state.videos, isEmpty);
    expect(manager.state.downloadProgresses, isEmpty);
    expect(await File(await audio.downloadPath).exists(), isFalse);
    final path = await audio.thumbnailPath;
    expect(await File(path).exists(), isFalse);
    expect(await File('$path.part').exists(), isFalse);
  });

  for (final music in [false, true]) {
    test(
        'pausing partial artwork retries it without keeping partial cover data (Music: $music)',
        () async {
      final audio = video.copyWith(
          audioOnly: true,
          musicMetadata: music
              ? MusicMetadata(title: 'Song', artist: 'Artist', thumbnails: [
                  ImageObject(
                      null, 'https://lh3.googleusercontent.com/album', 300, 300)
                ])
              : null);
      await db.upsertDownload(audio);
      manager.setVideos();
      final artworkStarted = Completer<void>();
      final releaseFirstArtwork = Completer<void>();
      addTearDown(() {
        if (!releaseFirstArtwork.isCompleted) releaseFirstArtwork.complete();
      });
      var artworkRequests = 0;
      final remote = await audioVideoWithArtwork(onArtwork: (request) async {
        artworkRequests++;
        if (artworkRequests == 1) {
          request.response.add([99]);
          await request.response.flush();
          artworkStarted.complete();
          await releaseFirstArtwork.future;
        } else {
          request.response.add([10, 11, 12]);
        }
        await request.response.close();
      });
      service = _DownloadService((_) async => remote);

      await manager.setWifiOnly(false);
      await artworkStarted.future;
      await manager.pauseDownload(audio);
      await waitFor((state) => state.downloadProgresses.isEmpty);
      final saved = manager.state.videos.single;
      final artwork = music
          ? (await saved.songCoverFile)!
          : File(await saved.thumbnailPath);
      expect(await artwork.exists(), isFalse);
      expect(await File('${artwork.path}.part').exists(), isFalse);
      releaseFirstArtwork.complete();
      await manager.retryDownload(manager.state.videos.single);
      await waitFor((state) => state.videos.single.downloadComplete);

      expect(artworkRequests, 2);
      expect(await artwork.readAsBytes(), [10, 11, 12]);
    });
  }

  test('deleting a download does not wait for its pending metadata request',
      () async {
    final metadata = Completer<Video>();
    final metadataStarted = Completer<void>();
    service = _DownloadService((_) {
      metadataStarted.complete();
      return metadata.future;
    });
    await manager.setWifiOnly(false);
    await metadataStarted.future;
    final deleting = manager.deleteVideo(video);
    try {
      await deleting.timeout(const Duration(seconds: 2));
    } finally {
      metadata.complete(Video(videoId: video.videoId, adaptiveFormats: []));
      await deleting;
    }
    expect(manager.state.videos, isEmpty);
    expect(db.getDownloadByVideoId(video.videoId), isNull);
    expect(manager.state.downloadProgresses, isEmpty);
  });

  test('proxy change cancels downloads before a slower consumer finishes',
      () async {
    final proxy = NetworkProxy.instance;
    await proxy.initialize(saved: '{}', configureNative: false);
    // Model playback being created before the downloads tab is first opened.
    await manager.close();
    final slowStarted = Completer<void>();
    final releaseSlow = Completer<void>();
    Future<void> stopSlowConsumer() {
      slowStarted.complete();
      return releaseSlow.future;
    }

    proxy.addBeforeApply(stopSlowConsumer);
    await openManager();
    final metadata = Completer<Video>();
    final metadataStarted = Completer<void>();
    var fetches = 0;
    service = _DownloadService((_) {
      fetches++;
      metadataStarted.complete();
      return metadata.future;
    });
    Future<void>? applying;
    try {
      await manager.setWifiOnly(false);
      await metadataStarted.future;
      final token =
          manager.state.downloadProgresses[video.videoId]!.cancelToken;
      var applied = false;
      applying = proxy
          .apply(SocksProxyConfig(enabled: true))
          .then((_) => applied = true);
      // Cancellation is synchronous; no other listener's native disposal can
      // delay it. A connection failure after this point must not retry/fail.
      expect(token.isCancelled, isTrue);
      await slowStarted.future;
      await waitFor((state) => state.pausedVideoIds.contains(video.videoId));
      metadata.completeError(const SocketException('Connection reset'));
      await waitFor((state) => state.downloadProgresses.isEmpty);
      expect(fetches, 1);
      expect(manager.state.videos.single.downloadFailed, isFalse);
      expect(manager.state.videos.single.downloadComplete, isFalse);
      expect(applied, isFalse);
      releaseSlow.complete();
      await applying;
      expect(applied, isTrue);
    } finally {
      if (!metadata.isCompleted) {
        metadata.completeError(const SocketException('Test cleanup'));
      }
      if (!releaseSlow.isCompleted) releaseSlow.complete();
      await applying;
      proxy.removeBeforeApply(stopSlowConsumer);
      await proxy.initialize(saved: '{}', configureNative: false);
    }
  });

  test('a failed job does not block the next queued audio download', () async {
    const nextId = 'zyxwvutsrqp';
    final remote = await audioVideo(nextId);
    service = _DownloadService((id) async {
      if (id == video.videoId) throw StateError('No downloadable streams');
      return remote;
    });
    await manager.addDownload(nextId, audioOnly: true);
    await manager.setWifiOnly(false);
    await waitFor((state) => state.videos
        .any((item) => item.videoId == nextId && item.downloadComplete));
    expect(db.getDownloadByVideoId(video.videoId)!.downloadFailed, true);
    expect(db.getDownloadByVideoId(nextId)!.downloadFailed, false);
  });

  test('notification retry only affects the matching failed Music job',
      () async {
    final failed = video.copyWith(
        audioOnly: true, downloadFailed: true, notificationTicket: 'ticket');
    await db.upsertDownload(failed);
    manager.setVideos();

    await manager.retryDownloadFromNotification(
        'another-profile', failed.videoId, 'ticket');
    await manager.retryDownloadFromNotification(
        failed.profileId, failed.videoId, 'old-ticket');
    expect(db.getDownloadByVideoId(failed.videoId), failed);

    await manager.retryDownloadFromNotification(
        failed.profileId, failed.videoId, 'ticket');
    final queued = failed.copyWith(downloadFailed: false);
    expect(db.getDownloadByVideoId(failed.videoId), queued);
    expect(manager.state.videos.single, queued);

    await manager.pauseDownload(queued);
    await manager.retryDownloadFromNotification(
        failed.profileId, failed.videoId, 'ticket');
    expect(manager.state.pausedVideoIds, contains(failed.videoId));
  });

  test('video details observe queued jobs through failure and completion',
      () async {
    final viewer = _VideoCubit(manager);
    expect(viewer.state.downloadedVideo, video);
    expect(viewer.state.downloading, false);
    final failed = viewer.stream.firstWhere((state) => state.downloadFailed);
    await db.upsertDownload(video.copyWith(downloadFailed: true));
    manager.setVideos();
    await failed;
    final complete = viewer.stream
        .firstWhere((state) => state.downloadedVideo?.downloadComplete == true);
    await db.upsertDownload(video.copyWith(downloadComplete: true));
    manager.setVideos();
    await complete;
    expect(viewer.state.downloadFailed, false);
    expect(viewer.state.downloadProgress, 1);
    await viewer.close();
    manager.setVideos();
  });
}
