import 'dart:async';
import 'dart:convert';
import 'dart:typed_data';

import 'package:clipious/podcasts/models/podcast.dart';
import 'package:clipious/podcasts/services/podcast_transcript_service.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';

PodcastEpisode _episode(List<PodcastTranscriptSource> sources) =>
    PodcastEpisode(
      id: 'episode',
      title: 'Episode',
      mediaUrl: 'https://publisher.example/media.mp3',
      mimeType: 'audio/mpeg',
      transcripts: sources,
    );

PodcastTranscriptSource _source(String mimeType,
        {String path = 'transcript', String? language}) =>
    PodcastTranscriptSource(
        url: Uri.parse('https://publisher.example/$path'),
        mimeType: mimeType,
        language: language);

class _Client extends MockClient {
  bool closed = false;
  _Client(super.handler);

  @override
  void close() {
    closed = true;
    super.close();
  }
}

class _StreamClient extends http.BaseClient {
  bool closed = false;

  @override
  Future<http.StreamedResponse> send(http.BaseRequest request) async =>
      http.StreamedResponse(
          Stream.fromIterable([
            Uint8List(podcastTranscriptMaximumBytes),
            [65],
          ]),
          200);

  @override
  void close() => closed = true;
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  for (final (type, payload, text) in [
    (
      'text/plain',
      '\uFEFFFirst paragraph\r\n\r\nNext paragraph.',
      'First paragraph\n\nNext paragraph.'
    ),
    (
      'text/html',
      '<!DOCTYPE html><html><head><title>Page title</title></head>'
          '<body><cite>Jules:</cite><time>0:00</time>'
          '<p>Welcome &amp; hello.<br>Second line.</p>'
          '<script>alert("invisible")</script><p hidden>Secret element.</p>'
          '<iframe>Embedded content.</iframe><p>Next paragraph.</p></body></html>',
      'Jules:\nWelcome & hello.\nSecond line.\nNext paragraph.'
    ),
    (
      'text/vtt',
      'WEBVTT\n\nNOTE edit notes\n00:00:00.000 --> 00:00:01.000\nDo not copy\n\n'
          '00:00:01.000 --> 00:00:02.000\n<v Alex>Hello &amp; welcome.</v>\n\n'
          '00:00:02.000 --> 00:00:03.000\n<v Alex>Hello &amp; welcome.</v>\n',
      'Alex: Hello & welcome.\nAlex: Hello & welcome.'
    ),
    for (final type in ['application/x-subrip', 'application/srt'])
      (
        type,
        '1\r\n00:00:01,000 --> 00:00:02,000\r\nFirst line.\r\n\r\n'
            '2\r\n00:00:03,000 --> 00:00:05,000\r\n<i>Second line.</i>\r\n',
        'First line.\nSecond line.'
      ),
    (
      'application/json',
      '{"version":"1.0.0","segments":['
          '{"speaker":"Jules","startTime":0,"body":"Hello"},'
          '{"speaker":"Jules","startTime":0.5,"body":"world."},'
          '{"speaker":"Alex","startTime":1,"body":"Welcome!"},'
          '{"body":null}]}',
      'Jules: Hello world.\n\nAlex: Welcome!'
    ),
  ]) {
    test('extracts publisher $type as plain copyable text', () async {
      final client = _Client((_) async => http.Response.bytes(
          utf8.encode(payload), 200,
          headers: {'content-type': type}));
      final result = await PodcastTranscriptService(createClient: () => client)
          .load(_episode([_source(type)]));
      expect(result, text);
      expect(client.closed, isTrue);
    });
  }

  test('reads the declared character set of plain text transcripts', () async {
    final client = _Client((_) async => http.Response.bytes(
        latin1.encode('René: Bonjour !'), 200,
        headers: {'content-type': 'text/plain; charset=iso-8859-1'}));
    expect(
        await PodcastTranscriptService(createClient: () => client)
            .load(_episode([_source('text/plain')])),
        'René: Bonjour !');
  });

  test('prefers a matching language and falls back to a working transcript',
      () async {
    final visited = <String>[];
    final clients = <_Client>[];
    final transcripts = PodcastTranscriptService(createClient: () {
      final client = _Client((request) async {
        visited.add(request.url.path);
        return switch (request.url.path) {
          '/canadian' => http.Response('', 404),
          '/english' => http.Response('invalid JSON', 200),
          _ => http.Response('Transcript without a language label.', 200),
        };
      });
      clients.add(client);
      return client;
    });

    final result = await transcripts.load(
        _episode([
          _source('text/plain', path: 'french', language: 'fr'),
          _source('text/plain', path: 'unlabelled'),
          _source('application/json', path: 'english', language: 'en'),
          _source('text/plain', path: 'canadian', language: 'en-CA'),
        ]),
        languageCode: 'en_CA');

    expect(visited, ['/canadian', '/english', '/unlabelled']);
    expect(result, 'Transcript without a language label.');
    expect(clients.every((client) => client.closed), isTrue);
  });

  test('follows a safe redirect with no credentials', () async {
    final visited = <String>[];
    final client = _Client((request) async {
      visited.add(request.url.host);
      expect(request.followRedirects, isFalse);
      expect(
          request.headers.keys.map((name) => name.toLowerCase()),
          isNot(anyElement(
              anyOf('authorization', 'cookie', 'x-invidious-token'))));
      return request.url.host == 'publisher.example'
          ? http.Response('', 302,
              headers: {'location': 'https://cdn.example/transcript'})
          : http.Response('Transferred transcript.', 200);
    });
    final result = await PodcastTranscriptService(createClient: () => client)
        .load(_episode([_source('text/plain')]));
    expect(result, 'Transferred transcript.');
    expect(visited, ['publisher.example', 'cdn.example']);
    expect(client.closed, isTrue);
  });

  test('rejects blocked redirects and sanitizes private URL errors', () async {
    var requests = 0;
    final client = _Client((_) async {
      requests++;
      return http.Response('Private body token.', 302, headers: {
        'location': 'https://www.youtube.com/?private=raw-token',
      });
    });
    await expectLater(
        PodcastTranscriptService(createClient: () => client)
            .load(_episode([_source('text/plain', path: 'text?k=feed-token')])),
        throwsA(isA<FormatException>().having((error) => error.toString(),
            'sanitized error', isNot(contains('token')))));
    expect(requests, 1);
    expect(client.closed, isTrue);
  });

  test('rejects oversized bodies without relying on Content-Length', () async {
    final client = _StreamClient();
    await expectLater(
        PodcastTranscriptService(createClient: () => client)
            .load(_episode([_source('text/plain')])),
        throwsFormatException);
    expect(client.closed, isTrue);
  });

  test('ignores a stale response and dispatches no alternatives', () async {
    final started = Completer<void>();
    final delayed = Completer<http.Response>();
    final client = _Client((_) {
      started.complete();
      return delayed.future;
    });
    var active = true;
    final request = PodcastTranscriptService(createClient: () => client).load(
        _episode(
            [_source('text/plain'), _source('text/plain', path: 'backup')]),
        isCurrent: () => active);
    await started.future;
    active = false;
    delayed.complete(http.Response('', 503));
    expect(await request, isNull);
    expect(client.closed, isTrue);
  });

  test('times out stalled bodies and closes the publisher client', () async {
    final delayed = Completer<http.Response>();
    final client = _Client((_) => delayed.future);
    await expectLater(
        PodcastTranscriptService(
                createClient: () => client,
                timeout: const Duration(milliseconds: 20))
            .load(_episode([_source('text/plain')])),
        throwsFormatException);
    expect(client.closed, isTrue);
    delayed.complete(http.Response('Late transcript.', 200));
  });

  test('treats empty transcripts as unavailable without copying filler',
      () async {
    final client = _Client((_) async => http.Response(' \t\n ', 200));
    expect(
        await PodcastTranscriptService(createClient: () => client)
            .load(_episode([_source('text/plain')])),
        isNull);
  });
}
