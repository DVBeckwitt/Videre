import 'package:clipious/player/models/backend_playback.dart';
import 'package:clipious/player/services/watch_cast_manifest.dart';
import 'package:clipious/settings/models/db/server.dart';
import 'package:clipious/videos/models/adaptive_format.dart';
import 'package:clipious/videos/models/caption.dart';
import 'package:clipious/videos/models/video.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:xml/xml.dart';

const _videoType = 'video/mp4; codecs="avc1.640028"';
const _audioType = 'audio/mp4; codecs="mp4a.40.2"';
const _instance = Server(url: 'https://instance.example/movies');
const _webVtt = 'WEBVTT\n\n00:00:00.000 --> 00:00:02.000\nCaption\n';

AdaptiveFormat _format(String itag, String type, String url,
        {String? size, String index = '1000-1099', AudioTrack? audioTrack}) =>
    AdaptiveFormat(index, '120000', '0-999', url, itag, type, '10000', null,
        null, null, null, null, null,
        size: size, audioTrack: audioTrack);

Video _video(List<AdaptiveFormat> formats) => Video(
      videoId: 'casting',
      lengthSeconds: 50,
      backendPlayback: BackendPlayback(_instance),
      adaptiveFormats: formats,
      captions: [
        Caption('English', 'en', 'https://untrusted.example/otherwise'),
      ],
    );

void main() {
  test('separated tracks and captions use token-relative receiver URLs',
      () async {
    final video = _video([
      _format('137', _videoType,
          'https://rr1.googlevideo.com/videoplayback?id=v&sig=a%2Bb',
          size: '1920x1080'),
      _format('140', _audioType, '/movies/videoplayback?id=a&account=secret'),
      _format('141', _audioType, 'https://untrusted.example/videoplayback'),
      _format('142', _audioType, 'https://instance.example/account'),
    ]);
    final plan =
        await buildWatchCastAdaptive(video, loadCaption: (caption) async {
      expect(caption.label, 'English');
      expect(caption.url, isEmpty);
      return _webVtt;
    });
    expect(plan, isNotNull);
    expect(plan!.mime, 'application/dash+xml');
    expect(plan.resources.keys, ['media/0', 'media/1']);
    final videoResource = plan.resources['media/0']!;
    expect(videoResource.uri.host, 'instance.example');
    expect(videoResource.uri.path, '/movies/videoplayback');
    expect(videoResource.uri.queryParameters['host'], 'rr1.googlevideo.com');
    expect(videoResource.uri.queryParameters['sig'], 'a+b');
    expect(plan.resources['media/1']!.mime, 'audio/mp4');
    expect(plan.resources['media/1']!.uri.queryParameters['local'], 'true');
    expect(plan.textResources['captions/0.vtt'], _webVtt);
    final doc = XmlDocument.parse(plan.manifest);
    expect(doc.findAllElements('BaseURL').map((url) => url.innerText),
        ['media/0', 'media/1', 'captions/0.vtt']);
    expect(
        doc
            .findAllElements('SegmentBase')
            .map((tag) => tag.getAttribute('indexRange')),
        ['1000-1099', '1000-1099']);
    expect(
        doc
            .findAllElements('Initialization')
            .map((tag) => tag.getAttribute('range')),
        ['0-999', '0-999']);
    expect(plan.manifest, isNot(contains('secret')));
    expect(plan.manifest, isNot(contains('https://')));
  });

  test('no plan for routes or formats outside the indexed H.264/AAC path',
      () async {
    final video = _video([
      _format('137', _videoType, '/movies/videoplayback?id=v',
          size: '1920x1080'),
      _format('140', _audioType, '/movies/videoplayback?id=a'),
    ]);
    expect(await buildWatchCastAdaptive(video.copyWith(liveNow: true)), isNull);
    expect(
        await buildWatchCastAdaptive(video.copyWith(
            backendPlayback:
                BackendPlayback(_instance.copyWith(gatewayEnabled: true)))),
        isNull);
    final audio = video.adaptiveFormats!.last;
    for (final unsupported in [
      _format('248', 'video/webm; codecs="vp9"', '/movies/videoplayback?id=v',
          size: '1920x1080'),
      _format('137', _videoType, '/movies/videoplayback?id=v',
          index: '0-1099', size: '1920x1080'),
      _format('137', _videoType, '/movies/videoplayback?id=v',
          index: '1001-1099', size: '1920x1080'),
      _format('137', _videoType, '/movies/videoplayback?id=v',
          size: '3840x2160'),
      _format(
          '137', _videoType, 'https://instance.example/else/videoplayback?id=v',
          size: '1920x1080'),
    ]) {
      expect(
          await buildWatchCastAdaptive(
              video.copyWith(adaptiveFormats: [unsupported, audio])),
          isNull);
    }
  });

  test('unusable captions preserve media and a stale route drops the plan',
      () async {
    final video = _video([
      _format('137', _videoType, '/movies/videoplayback?id=v',
          size: '1280x720'),
      _format('140', _audioType, '/movies/videoplayback?id=a'),
    ]);
    final oversized = '$_webVtt${'!' * (256 * 1024)}';
    final plan = await buildWatchCastAdaptive(video,
        loadCaption: (_) async => oversized);
    expect(plan?.resources, hasLength(2));
    expect(plan?.textResources, isEmpty);

    var current = true;
    expect(
        await buildWatchCastAdaptive(video,
            isCurrent: () => current,
            loadCaption: (_) async {
              current = false;
              return _webVtt;
            }),
        isNull);
  });
}
