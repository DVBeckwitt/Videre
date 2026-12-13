import 'package:clipious/downloads/models/download_formats.dart';
import 'package:clipious/downloads/models/download_playback_provenance.dart';
import 'package:clipious/downloads/models/downloaded_video.dart';
import 'package:clipious/downloads/services/download_playback_source.dart';
import 'package:clipious/globals.dart';
import 'package:clipious/music/services/cached_music.dart';
import 'package:clipious/player/audio_playback_sources.dart';
import 'package:clipious/player/models/music_audio_quality.dart';
import 'package:clipious/settings/models/db/app_logs.dart';
import 'package:clipious/settings/models/db/server.dart';
import 'package:clipious/utils/interfaces/db.dart';
import 'package:clipious/videos/models/adaptive_format.dart';
import 'package:clipious/videos/models/format_stream.dart';
import 'package:clipious/videos/models/music_metadata.dart';
import 'package:clipious/videos/models/video.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:just_audio/just_audio.dart';

const _server = Server(url: 'https://instance.example');
const _song = Video(
    videoId: 'song',
    lengthSeconds: 120,
    musicMetadata: MusicMetadata(title: 'Song', artist: 'Artist'));
const _original =
    AudioTrack(id: 'en.1', displayName: 'English', audioIsDefault: true);
const _dub = AudioTrack(id: 'es.1', displayName: 'Spanish');
const _savedUri = 'content://music.test/downloads/song.webm';

AdaptiveFormat _audio(String path,
        {int bitrate = 128000,
        AudioTrack? track,
        String type = 'audio/webm'}) =>
    AdaptiveFormat(null, '$bitrate', null, '${_server.url}/$path', '251', type,
        '10000', '1700000000000', 'RECTANGULAR', 'webm', 'opus', null, null,
        audioTrack: track);

FormatStream _combined(String path, [AudioTrack? track]) => FormatStream(
    '${_server.url}/$path',
    '18',
    'video/mp4',
    'medium',
    'mp4',
    null,
    null,
    null,
    null,
    audioTrack: track);

List<UriAudioSource> _uris(AudioPlaybackSources plan) =>
    plan.sources.cast<UriAudioSource>();

Iterable<String> _paths(AudioPlaybackSources plan) =>
    _uris(plan).map((source) => source.uri.path);

class _Library extends Fake implements IDbClient {
  DownloadedVideo? downloaded;

  @override
  Future<void> upsertServer(Server server) =>
      throw UnsupportedError('The fixture uses a fixed server');

  @override
  Future<void> insertLogs(AppLog log) =>
      throw UnsupportedError('The fixture has no log store');

  @override
  String get profileId => _server.profileId;

  @override
  Future<Server> getCurrentlySelectedServer() async => _server;

  @override
  IDbClient forProfile(String id) => this;

  @override
  DownloadedVideo? getDownloadByVideoId(String videoId) =>
      downloaded?.videoId == videoId ? downloaded : null;

  void save(Video video, AdaptiveFormat audio) {
    downloaded = DownloadedVideo(
        videoId: video.videoId,
        title: video.musicMetadata!.title,
        musicMetadata: video.musicMetadata,
        lengthSeconds: video.lengthSeconds!,
        quality: 'audio',
        audioOnly: true,
        accountId: _server.accountId,
        container: DownloadContainer.webm,
        storageUri: _savedUri,
        audioTrackId: audio.audioTrack?.id,
        downloadComplete: true,
        playbackProvenance: DownloadPlaybackProvenance.create(
            video: video,
            server: _server,
            audioOnly: true,
            container: DownloadContainer.webm,
            audio: audio,
            byteLength: 10000,
            sha256: 'a' * 64)!);
  }
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  late _Library library;
  setUp(() {
    db = library = _Library();
    debugDefaultTargetPlatformOverride = TargetPlatform.android;
    addTearDown(() => debugDefaultTargetPlatformOverride = null);
  });

  Future<AudioPlaybackSources> resolve(Video video,
          {MusicAudioQuality? preference,
          MusicStreamingQuality streamingQuality =
              MusicStreamingQuality.auto}) async =>
      (await resolveAudioPlaybackSources(
          video: video,
          offlineVideo: null,
          sessionId: 'music-audio-test',
          isCurrent: () => true,
          streamingQualityOverride: streamingQuality,
          qualityPreference: preference))!;

  Future<Video?> prepare(Video video) => prepareDownloadedPlaybackVideo(
      database: library,
      video: video,
      server: _server,
      audioOnly: true,
      isCurrent: () => true);

  test('only the preferred public Music audio can serve an ordinary tap',
      () async {
    final song = _song.copyWith(isListed: true, adaptiveFormats: [
      _audio('high', bitrate: 160000),
      _audio('low', bitrate: 48000),
    ]);
    Iterable<String?> hints(AudioPlaybackSources plan) =>
        plan.sources.cast<ProgressiveAudioSource>().map((source) =>
            (source.playbackCache?['musicSong'] as Map?)?['preference']
                as String?);
    final auto = await resolve(song);
    expect(hints(auto),
        [cachedMusicPreference(_server, MusicStreamingQuality.auto), null]);
    final saver =
        await resolve(song, streamingQuality: MusicStreamingQuality.dataSaver);
    expect(_paths(saver).first, '/low');
    expect(hints(saver), [
      cachedMusicPreference(_server, MusicStreamingQuality.dataSaver),
      null
    ]);
    for (final restricted in [
      song.copyWith(isListed: null),
      song.copyWith(isListed: false),
      song.copyWith(premium: true),
    ]) {
      expect(hints(await resolve(restricted)), everyElement(isNull));
    }
    expect(hints(await resolve(song, preference: auto.qualities.last)),
        everyElement(isNull));
  });

  test('an original adaptive rendition has only same-track backups', () async {
    final video = _song.copyWith(adaptiveFormats: [
      _audio('original', track: _original, type: '  AUDIO/WEBM; codecs="opus"'),
      _audio('dub-audio', bitrate: 256000, track: _dub),
      _audio('unknown-audio', bitrate: 320000),
    ], formatStreams: [
      _combined('original-backup',
          const AudioTrack(id: 'en.1', displayName: 'English')),
      _combined('dub-backup', _dub),
      _combined('unknown-backup'),
      _combined('blocked-backup', _original)
        ..url = 'https://unrelated.example/blocked',
    ]);
    final plan = await resolve(video);
    expect(_paths(plan), ['/original', '/original-backup']);
    expect(plan.qualities.map((quality) => quality.trackId), [_original.id]);
    expect(
        (_uris(plan).first as ProgressiveAudioSource)
            .playbackCache?['musicSong'],
        isA<Map>());
  });

  test('combined-only Music prefers the default track', () async {
    final plan = await resolve(_song.copyWith(formatStreams: [
      _combined('original', _original),
      _combined('dub', _dub),
    ]));
    expect(_paths(plan), ['/original']);
  });

  test('untagged Music keeps ordinary adaptive and combined sources', () async {
    final plan = await resolve(_song.copyWith(adaptiveFormats: [
      _audio('ordinary-audio'),
      _audio('dub-audio', bitrate: 256000, track: _dub),
    ], formatStreams: [
      _combined('ordinary-combined'),
      _combined('dub-combined', _dub),
    ]));
    expect(_paths(plan), ['/ordinary-audio', '/ordinary-combined']);
  });

  test('conflicting track descriptions cannot admit a signed URL', () async {
    final plan = await resolve(_song.copyWith(adaptiveFormats: [
      _audio('ambiguous', bitrate: 256000, track: _original),
      _audio('ambiguous', track: _dub),
    ], formatStreams: [
      _combined('original', _original)
    ]));
    expect(_paths(plan), ['/original']);
  });

  test('bitrate preference keeps the same track and bounds backup attempts',
      () async {
    final adaptive = [
      for (var index = 1; index <= 12; index++)
        _audio('audio-$index', bitrate: index * 16000, track: _original),
    ];
    final video = _song.copyWith(
        adaptiveFormats: adaptive,
        formatStreams: [_combined('combined', _original)]);

    final highest = await resolve(video);
    expect(_paths(highest), [
      for (var index = 12; index >= 4; index--) '/audio-$index',
      '/combined',
    ]);

    final dataSaver =
        await resolve(video, streamingQuality: MusicStreamingQuality.dataSaver);
    expect(_paths(dataSaver).first, '/audio-1');
    expect(_paths(dataSaver).last, '/combined');
    expect(dataSaver.sources, hasLength(10));

    final preferred =
        await resolve(video, preference: musicAudioQualityOf(adaptive[3]));
    expect(_paths(preferred).first, '/audio-4');
    expect(_paths(preferred).last, '/combined');
    expect(preferred.sources, hasLength(10));
  });

  test('saved copies must match the online Music track', () async {
    final ordinary = _audio('saved-audio');
    final video = _song.copyWith(
        adaptiveFormats: [ordinary],
        formatStreams: [_combined('ordinary-combined')]);
    library.save(video, ordinary);

    final matching = await resolve(video);
    expect(_uris(matching).first.uri.toString(), _savedUri);
    expect((await prepare(video))!.downloadPlaybackOnly, isTrue);

    final different = video
        .copyWith(formatStreams: [_combined('original-combined', _original)]);
    final plan = await resolve(different);
    expect(_paths(plan), ['/original-combined']);
    expect(await prepare(different), isNull);
    expect(await prepare(different.copyWith(adaptiveFormats: null)), isNull);

    final labelled = _audio('labelled-audio', track: _original);
    final labelledVideo =
        different.copyWith(adaptiveFormats: [ordinary, labelled]);
    expect(_paths(await resolve(labelledVideo)),
        ['/labelled-audio', '/original-combined']);
    library.save(labelledVideo, labelled);
    expect(_uris(await resolve(labelledVideo)).first.uri.toString(), _savedUri);
    expect((await prepare(labelledVideo))!.downloadPlaybackOnly, isTrue);

    final savedOnly = (await prepare(_song))!;
    expect(savedOnly.downloadPlaybackOnly, isTrue);
    final offlinePlan = await resolve(savedOnly);
    expect(_uris(offlinePlan).single.uri.toString(), _savedUri);
  });
}
