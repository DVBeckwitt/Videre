import 'dart:convert';
import 'dart:io';

import 'package:clipious/globals.dart';
import 'package:clipious/http_overrides.dart';
import 'package:clipious/music/models/music_charts.dart';
import 'package:clipious/music/services/invidious_music_catalog_service.dart';
import 'package:clipious/music/services/music_catalog_service.dart';
import 'package:clipious/music/services/music_video_match.dart';
import 'package:clipious/network/media_companion.dart';
import 'package:clipious/network/network_proxy.dart';
import 'package:clipious/network/socks_proxy.dart';
import 'package:clipious/playlists/models/playlist.dart' show invidiousPlaylist;
import 'package:clipious/service.dart';
import 'package:clipious/settings/models/db/server.dart';
import 'package:clipious/settings/models/db/settings.dart';
import 'package:clipious/utils/sembast_sqflite_database.dart';
import 'package:clipious/videos/models/video.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';

class _LiveNetworkBinding extends AutomatedTestWidgetsFlutterBinding {
  @override
  bool get overrideHttpClient => false;
}

Uri _instanceUri(String value) {
  final uri = Uri.tryParse(value.trim());
  final host = uri?.host.toLowerCase().replaceFirst(RegExp(r'\.+$'), '') ?? '';
  final officialHost = const [
        'youtube.com',
        'youtu.be',
        'youtube-nocookie.com',
        'google.com',
        'g.co',
        'googleapis.com',
        'googlevideo.com',
        'googleusercontent.com',
        'gstatic.com',
        'ytimg.com',
        'ggpht.com',
      ].any((domain) => host == domain || host.endsWith('.$domain')) ||
      RegExp(r'(^|\.)(google|youtube)\.[a-z.]+$').hasMatch(host);
  if (uri == null ||
      !const {'http', 'https'}.contains(uri.scheme) ||
      host.isEmpty ||
      uri.userInfo.isNotEmpty ||
      uri.hasQuery ||
      uri.hasFragment ||
      officialHost) {
    throw const FormatException(
        'VIDERE_LIVE_MUSIC_INSTANCE must be an HTTP(S) Invidious address '
        'without credentials, query parameters, or a fragment.');
  }
  return uri.replace(path: uri.path.replaceFirst(RegExp(r'/+$'), ''));
}

class _DiscoveryEvidence {
  static final _recording = RegExp(r'/api/v1/videos/([^/]+)$');
  static final _songsChart =
      '/api/v1/playlists/${musicCharts.first.playlistId}';
  final _details = <String, ({Video video, bool verified})>{};
  final _publishers = <String, String>{};
  final _chartRecordings = <String>{};

  bool _isDiscoverySearch(Uri uri) =>
      uri.path.endsWith('/api/v1/search') &&
      const {'official audio', 'official music video'}
          .contains(uri.queryParameters['q']) &&
      uri.queryParameters['type'] == 'video';

  bool observes(Uri uri) =>
      _isDiscoverySearch(uri) ||
      uri.path.endsWith(_songsChart) ||
      _recording.hasMatch(uri.path);

  Video? _video(Map<String, dynamic> row) {
    try {
      return Video.fromJson(row);
    } on TypeError {
      return null;
    } on FormatException {
      return null;
    }
  }

  void record(Uri uri, Object? response) {
    if (_isDiscoverySearch(uri) && response is List) {
      for (final row in response.whereType<Map<String, dynamic>>()) {
        if (row['type'] != 'video' || row['authorVerified'] != true) continue;
        final video = _video(row);
        final publisher = video?.authorId;
        if (video != null && publisher != null && hasMusicVideoLabel(video)) {
          _publishers[video.videoId] = publisher;
        }
      }
    } else if (response is Map<String, dynamic>) {
      final id = _recording.firstMatch(uri.path)?.group(1);
      if (id != null && response['videoId'] == id) {
        final video = _video(response);
        if (video != null) {
          _details[id] =
              (video: video, verified: response['authorVerified'] == true);
        }
      } else if (uri.path.endsWith(_songsChart) &&
          response['playlistId'] == musicCharts.first.playlistId &&
          response['isListed'] != false &&
          response['type'] != invidiousPlaylist &&
          response['videos'] is List) {
        for (final row
            in (response['videos'] as List).whereType<Map<String, dynamic>>()) {
          final video = _video(row);
          if (video != null &&
              musicVideoAvailable(video) &&
              !video.hasRestrictedDownloadVisibility &&
              video.title?.trim().isNotEmpty == true &&
              (video.lengthSeconds ?? 0) > 0) {
            _chartRecordings.add(video.videoId);
          }
        }
      }
    }
  }

  bool supports(String id, {required bool chocolateMoo}) {
    if (chocolateMoo && _chartRecordings.contains(id)) return true;
    final details = _details[id];
    if (details == null || !musicVideoAvailable(details.video)) return false;
    final video = details.video;
    final genre = video.genre?.trim().toLowerCase() ?? '';
    if (genre == 'music') return true;
    return chocolateMoo &&
        genre.isEmpty &&
        video.authorId?.isNotEmpty == true &&
        hasMusicVideoLabel(video) &&
        (details.verified || _publishers[id] == video.authorId);
  }
}

/// Service's redirect wrapper sends each hop through this guard. A server
/// redirect cannot silently turn this live check into a Google catalog request.
class _OriginOnlyClient extends http.BaseClient {
  final Uri instance;
  final http.Client _inner;
  int requests = 0;
  _DiscoveryEvidence? discoveryEvidence;

  _OriginOnlyClient(this.instance, this._inner);

  @override
  Future<http.StreamedResponse> send(http.BaseRequest request) async {
    if (request.url.origin != instance.origin ||
        request.url.userInfo.isNotEmpty) {
      throw StateError('Music request escaped the selected Invidious origin.');
    }
    requests++;
    const deadline = Duration(seconds: 60);
    final response = await _inner.send(request).timeout(deadline);
    final evidence = discoveryEvidence;
    if (response.statusCode != 200 ||
        evidence == null ||
        !evidence.observes(request.url)) {
      return response;
    }
    final bytes = await response.stream.toBytes().timeout(deadline);
    try {
      evidence.record(request.url, jsonDecode(utf8.decode(bytes)));
    } on FormatException {
      // Return the original response so the service reports malformed JSON.
    }
    return http.StreamedResponse(Stream.value(bytes), response.statusCode,
        contentLength: response.contentLength,
        request: response.request,
        headers: response.headers,
        isRedirect: response.isRedirect,
        persistentConnection: response.persistentConnection,
        reasonPhrase: response.reasonPhrase);
  }

  @override
  void close() => _inner.close();
}

// Live requests require both VIDERE_LIVE_MUSIC_TEST=true and an explicit
// VIDERE_LIVE_MUSIC_INSTANCE=https://your-invidious-instance (no default host).
// The instance must already allow this test client API access. No credentials
// are accepted in defines. This checks metadata routes, not native playback.
// Optional VIDERE_LIVE_MUSIC_SOCKS_PORT=9050 and VIDERE_LIVE_MUSIC_SOCKS_HOST
// exercise the configured transport; VIDERE_LIVE_MUSIC_VERIFY_TOR=true adds
// one explicit check.torproject.org probe through that SOCKS connection.
void main() {
  _LiveNetworkBinding();
  const enabled = bool.fromEnvironment('VIDERE_LIVE_MUSIC_TEST');
  const instanceAddress = String.fromEnvironment('VIDERE_LIVE_MUSIC_INSTANCE');
  const port = int.fromEnvironment('VIDERE_LIVE_MUSIC_SOCKS_PORT');
  const verifyTor = bool.fromEnvironment('VIDERE_LIVE_MUSIC_VERIFY_TOR');
  const pathProvider = MethodChannel('plugins.flutter.io/path_provider');
  const sessions = MethodChannel('videre/gateway_sessions');
  final messenger =
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
  final previousOverrides = HttpOverrides.current;
  final previousService = service;
  SembastSqfDb? database;
  Directory? documents;
  _OriginOnlyClient? transport;
  late InvidiousMusicCatalogService catalog;

  setUpAll(() async {
    if (!enabled) return;
    // Validate before creating a client or making even an optional Tor probe.
    final instance = _instanceUri(instanceAddress);
    documents = await Directory.systemTemp.createTemp('videre-live-music-');
    messenger.setMockMethodCallHandler(
        pathProvider, (_) async => documents!.path);
    messenger.setMockMethodCallHandler(
        sessions,
        (call) async => call.method == 'resolve'
            ? {'enabled': false, 'needsSignIn': false}
            : false);
    db = database = await SembastSqfDb.createInMemory();
    await db.upsertServer(Server(url: instance.toString()));
    await db.saveSetting(SettingsValue(dearrowSettingName, 'false'));
    HttpOverrides.global = MyHttpOverrides();
    final config = SocksProxyConfig(
        enabled: port != 0,
        host: const String.fromEnvironment('VIDERE_LIVE_MUSIC_SOCKS_HOST',
            defaultValue: '127.0.0.1'),
        port: port == 0 ? 9050 : port);
    await NetworkProxy.instance
        .initialize(saved: jsonEncode(config.toJson()), configureNative: false);
    transport = _OriginOnlyClient(instance, http.Client());
    service = Service(httpClient: transport);
    catalog = InvidiousMusicCatalogService(api: service);
    if (verifyTor) {
      expect(config.enabled, isTrue,
          reason: 'Tor verification requires an explicit SOCKS endpoint.');
      final probe = _OriginOnlyClient(
          Uri.parse('https://check.torproject.org'), http.Client());
      try {
        final request = http.Request(
            'GET', Uri.parse('https://check.torproject.org/api/ip'))
          ..followRedirects = false;
        final response =
            await http.Response.fromStream(await probe.send(request))
                .timeout(const Duration(seconds: 60));
        expect(response.statusCode, 200);
        expect(jsonDecode(response.body)['IsTor'], isTrue);
      } finally {
        probe.close();
      }
    }
  });

  tearDownAll(() async {
    if (!enabled) return;
    transport?.close();
    service = previousService;
    await NetworkProxy.instance.initialize(saved: '{}', configureNative: false);
    HttpOverrides.global = previousOverrides;
    messenger.setMockMethodCallHandler(pathProvider, null);
    messenger.setMockMethodCallHandler(sessions, null);
    await database?.close();
    if (documents != null) await documents!.delete(recursive: true);
  });

  test('live instance configuration requires an explicit non-Google origin',
      () {
    for (final invalid in [
      '',
      'file:///tmp/catalog',
      'https://fixture:password@invidious.example',
      'https://invidious.example?key=fixture',
      'https://invidious.example#fragment',
      'https://music.youtube.com',
      'https://music.youtube.com.',
      'https://youtubei.googleapis.com',
      'https://www.google.de',
      'https://www.youtube.co.uk',
      'https://lh3.googleusercontent.com',
    ]) {
      expect(() => _instanceUri(invalid), throwsFormatException);
    }
    expect(_instanceUri('https://invidious.example/').toString(),
        'https://invidious.example');
    expect(_instanceUri('http://127.0.0.1:3000').port, 3000);
  });

  test('live request guard blocks off-instance redirects before transport',
      () async {
    var sent = 0;
    final guarded = _OriginOnlyClient(Uri.parse('https://invidious.example'),
        MockClient((request) async {
      sent++;
      return http.Response('', 302,
          headers: {'location': 'https://music.youtube.com/'},
          request: request);
    }));
    final client = Service(httpClient: guarded).httpClient;
    addTearDown(client.close);
    await expectLater(
        client
            .get(Uri.parse('https://invidious.example/api/v1/search?q=music')),
        throwsStateError);
    expect(sent, 1);
  });

  test('discovery evidence distinguishes verified music from lookalike rows',
      () {
    const id = 'abcdefghijk';
    final recording = Uri.parse('https://invidious.example/api/v1/videos/$id');
    final search = Uri.parse(
        'https://invidious.example/api/v1/search?q=official+music+video&type=video');
    final musicVideo = <String, Object?>{
      'type': 'video',
      'videoId': id,
      'title': 'An Artist - New song (Official Music Video)',
      'authorId': 'publisher',
      'authorVerified': true,
    };
    final evidence = _DiscoveryEvidence();
    bool supported() => evidence.supports(id, chocolateMoo: true);
    evidence.record(recording, {...musicVideo, 'videoId': 'another0001'});
    expect(supported(), isFalse);
    evidence.record(recording, musicVideo);
    expect(supported(), isTrue);
    expect(evidence.supports(id, chocolateMoo: false), isFalse);
    evidence.record(recording, {...musicVideo, 'authorVerified': false});
    expect(supported(), isFalse);
    evidence.record(search, [
      {...musicVideo, 'authorId': 'different-publisher'},
    ]);
    expect(supported(), isFalse);
    evidence.record(search, [musicVideo]);
    expect(supported(), isTrue);
    for (final invalid in [
      {'genre': 'Sports'},
      {'title': 'Fan edit (Official Music Video)'},
      {'title': '[Private video]'},
      {'liveNow': true},
      {'isUpcoming': true},
    ]) {
      evidence.record(recording, {...musicVideo, ...invalid});
      expect(supported(), isFalse, reason: invalid.toString());
    }
    evidence.record(recording, {...musicVideo, 'genre': '  MuSiC  '});
    expect(evidence.supports(id, chocolateMoo: false), isTrue);
  });

  test('discovery chart evidence requires the expected public songs chart', () {
    const id = 'abcdefghijk';
    final chartId = musicCharts.first.playlistId;
    final chart =
        Uri.parse('https://invidious.example/api/v1/playlists/$chartId');
    final playlist = <String, Object?>{
      'playlistId': chartId,
      'videos': [
        {'videoId': id, 'title': 'Song', 'lengthSeconds': 120}
      ],
    };
    final evidence = _DiscoveryEvidence();
    for (final invalid in [
      {'playlistId': 'another-chart'},
      {'isListed': false},
      {'type': invidiousPlaylist},
      {
        'videos': [
          {
            'videoId': id,
            'title': 'Hidden',
            'lengthSeconds': 120,
            'isListed': false
          }
        ],
      }
    ]) {
      evidence.record(chart, {...playlist, ...invalid});
      expect(evidence.supports(id, chocolateMoo: true), isFalse);
    }
    evidence.record(chart, playlist);
    expect(evidence.supports(id, chocolateMoo: true), isTrue);
    expect(evidence.supports(id, chocolateMoo: false), isFalse);
  });

  for (final useMediaProxy in [false, true]) {
    group('Invidious music with legacy proxy preference=$useMediaProxy', () {
      setUp(() async {
        if (!enabled) return;
        await db.saveSetting(
            SettingsValue(useProxySettingName, useMediaProxy.toString()));
        // Each scenario observes fresh requests rather than a prior cache hit.
        service = Service(httpClient: transport);
        catalog = InvidiousMusicCatalogService(api: service);
      });

      test('ambiguous trending is unsupported without a network fallback',
          () async {
        final before = transport!.requests;
        await expectLater(catalog.getTrendingSongs(),
            throwsA(isA<MusicCatalogUnsupported>()));
        expect(transport!.requests, before);
      }, skip: !enabled, timeout: const Timeout(Duration(minutes: 2)));

      test('discovery returns songs with evidence from the selected instance',
          () async {
        final evidence = _DiscoveryEvidence();
        transport!.discoveryEvidence = evidence;
        addTearDown(() => transport!.discoveryEvidence = null);
        final songs = await catalog.getDiscoverySongs();
        expect(songs, isNotEmpty);
        expect(songs.length, lessThanOrEqualTo(6));
        expect(
            songs.map((song) => song.videoId).toSet(), hasLength(songs.length));
        final chocolateMoo =
            isChocolateMooInstance(await db.getCurrentlySelectedServer());
        for (final song in songs) {
          expect(song.playbackVideo, isNull);
          expect(evidence.supports(song.videoId, chocolateMoo: chocolateMoo),
              isTrue,
              reason: '${song.videoId} lacked matching Music category, '
                  'verified music-video publisher, or public Global Songs '
                  'chart evidence.');
        }
      }, skip: !enabled, timeout: const Timeout(Duration(minutes: 3)));

      test('search, recording, artist channel and playlist use the instance',
          () async {
        final before = transport!.requests;
        final songs = await catalog.searchSongs('Daft Punk Get Lucky');
        expect(songs, isNotEmpty);
        final song = await catalog.getSong(songs.first.videoId);
        expect(song.videoId, songs.first.videoId);
        final artists = await catalog.searchArtists('Daft Punk');
        expect(artists, isNotEmpty);
        final artist = await catalog.getArtist(artists.first.id);
        expect(artist.artist.id, artists.first.id);
        expect(artist.songs, isNotEmpty);
        final playlists = await catalog.searchPlaylists('Daft Punk');
        expect(playlists, isNotEmpty);
        final collection = await catalog
            .getPlaylist('OLAK5uy_kNhM2yaBTOVwrcZJepB1C9P3-n5_Sfy5c');
        expect(collection.tracks, isNotEmpty);
        expect(transport!.requests, greaterThan(before));
        // Artwork routing has offline coverage; no original artwork URL is
        // fetched here, and no media stream request is made by this smoke test.
      }, skip: !enabled, timeout: const Timeout(Duration(minutes: 5)));
    });
  }
}
