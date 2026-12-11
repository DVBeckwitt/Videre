import 'dart:convert';
import 'dart:io' show ContentType;
import 'dart:typed_data';

import 'package:flutter/foundation.dart';
import 'package:html/dom.dart' as dom;
import 'package:html/parser.dart' as html;
import 'package:http/http.dart' as http;
import 'package:http/io_client.dart';

import '../../network/network_proxy.dart';
import '../../videos/models/video_transcript.dart';
import '../models/podcast.dart';
import 'podcast_http.dart';

const podcastTranscriptMaximumBytes = 4 * 1024 * 1024;
const _redirectStatuses = {301, 302, 303, 307, 308};
const _unavailable = FormatException('Could not load this podcast transcript.');

/// Retrieves publisher-supplied text only when requested. Each alternative
/// owns a fresh publisher client, so instance credentials are never involved.
class PodcastTranscriptService {
  final http.Client Function() _createClient;
  final Duration timeout;

  PodcastTranscriptService({
    http.Client Function()? createClient,
    this.timeout = const Duration(seconds: 30),
  }) : _createClient =
            createClient ?? (() => IOClient(createPodcastHttpClient()));

  /// Prefer an exact language match, then a base-language match. Preserve feed
  /// order within each group and try the other offerings if one fails.
  Future<String?> load(PodcastEpisode episode,
      {String? languageCode, bool Function()? isCurrent}) async {
    final revision = NetworkProxy.instance.revision;
    bool active() =>
        isCurrent?.call() != false &&
        !NetworkProxy.instance.isChanging &&
        revision == NetworkProxy.instance.revision;
    final elapsed = Stopwatch()..start();
    var failed = false;
    final preferred = _language(languageCode);
    final sources =
        episode.transcripts.take(PodcastTranscriptSource.maximumSources);
    int priority(PodcastTranscriptSource source) {
      final language = _language(source.language);
      if (language == preferred) return 0;
      if (language.split('-').first == preferred.split('-').first) return 1;
      return language.isEmpty ? 2 : 3;
    }

    final ordered = preferred.isEmpty
        ? sources
        : [
            for (var order = 0; order < 4; order++)
              ...sources.where((source) => priority(source) == order),
          ];
    for (final source in ordered) {
      if (!active()) return null;
      final remaining = timeout - elapsed.elapsed;
      if (remaining <= Duration.zero) throw _unavailable;
      http.Client? client;
      var open = true;
      try {
        final url = PodcastUrlPolicy.validate(source.url);
        client = _createClient();
        // Leave time for an alternative when a publisher endpoint stalls.
        const attemptLimit = Duration(seconds: 12);
        final result =
            await _fetch(client, url, source.mimeType, () => open && active())
                .timeout(remaining < attemptLimit ? remaining : attemptLimit);
        if (!active()) return null;
        if (result != null && result.isNotEmpty) return result;
      } catch (_) {
        if (!active()) return null;
        // Private transcript URLs may carry tokens. Do not pass through
        // transport/parser details, response text, or redirect targets.
        failed = true;
      } finally {
        open = false;
        client?.close();
      }
    }
    if (failed) throw _unavailable;
    return null;
  }

  static String _language(String? value) =>
      (value ?? '').trim().toLowerCase().replaceAll('_', '-');

  static Future<String?> _fetch(http.Client client, Uri url, String mimeType,
      bool Function() active) async {
    final visited = <Uri>{};
    for (var redirects = 0; redirects <= 5; redirects++) {
      if (!active()) return null;
      if (!visited.add(url)) throw _unavailable;
      final request = http.Request('GET', url)
        ..followRedirects = false
        ..headers['Accept'] = mimeType;
      final response = await client.send(request);
      if (!active()) {
        await response.stream.listen(null).cancel();
        return null;
      }
      if (_redirectStatuses.contains(response.statusCode)) {
        await response.stream.listen(null).cancel();
        final location = response.headers['location'];
        if (location == null || location.trim().isEmpty || redirects == 5) {
          throw _unavailable;
        }
        url = PodcastUrlPolicy.validate(url.resolve(location));
        continue;
      }
      final contentType =
          _responseContentType(response.headers['content-type']);
      final responseType = contentType?.mimeType;
      if (response.statusCode != 200 ||
          (response.contentLength ?? 0) > podcastTranscriptMaximumBytes ||
          (mimeType != 'text/html' && responseType == 'text/html')) {
        await response.stream.listen(null).cancel();
        throw _unavailable;
      }
      final bytes = BytesBuilder(copy: false);
      await for (final chunk in response.stream) {
        if (!active()) return null;
        if (bytes.length + chunk.length > podcastTranscriptMaximumBytes) {
          throw _unavailable;
        }
        bytes.add(chunk);
      }
      if (!active()) return null;
      return compute(_decodeTranscript,
          (mimeType, contentType?.charset, bytes.takeBytes()));
    }
    throw _unavailable;
  }
}

final _controlCharacters = RegExp(r'[\x00-\x08\x0b\x0c\x0e-\x1f\x7f]');
final _captionsBlockBreak = RegExp(r'\n[ \t]*\n');
final _webVttMetadata = RegExp(r'^(?:NOTE(?:[ \t]|$)|STYLE$|REGION$)');
final _webVttVoice = RegExp(r'^([ \t]*)<v[ \t]+([^>\n]+)>', multiLine: true);

ContentType? _responseContentType(String? value) {
  if (value == null) return null;
  try {
    return ContentType.parse(value);
  } on FormatException {
    return null;
  }
}

String _decodeTranscript((String, String?, Uint8List) input) {
  final encoding = switch (input.$1) {
    'text/vtt' || 'application/json' => utf8,
    _ => Encoding.getByName(input.$2) ?? utf8,
  };
  final body = encoding
      .decode(input.$3)
      .replaceAll('\r\n', '\n')
      .replaceAll('\r', '\n')
      .replaceAll(_controlCharacters, '')
      .trim();
  if (body.isEmpty) return '';
  return switch (input.$1) {
    'text/plain' => body,
    'text/html' => _htmlTranscript(body),
    'application/json' => _jsonTranscript(body),
    'text/vtt' ||
    'application/x-subrip' ||
    'application/srt' =>
      _captionTranscript(body, webVtt: input.$1 == 'text/vtt'),
    _ => throw _unavailable,
  };
}

String _captionTranscript(String body, {required bool webVtt}) {
  if (webVtt) {
    body = body
        .split(_captionsBlockBreak)
        .where((block) =>
            !_webVttMetadata.hasMatch(block.split('\n').first.trim()))
        .join('\n\n')
        .replaceAllMapped(_webVttVoice, (match) => '${match[1]}${match[2]}: ');
  }
  return VideoTranscript.fromWebVtt(body,
          label: '', preserveRepeatedLines: true)
      .lines
      .map((line) => line.text)
      .join('\n');
}

String _jsonTranscript(String body) {
  final document = jsonDecode(body);
  if (document is! Map || document['segments'] is! List) throw _unavailable;
  final result = StringBuffer();
  String? previousSpeaker;
  for (final segment in document['segments'] as List) {
    if (segment is! Map || segment['body'] is! String) continue;
    final text =
        (segment['body'] as String).replaceAll(_controlCharacters, '').trim();
    if (text.isEmpty) continue;
    final speaker = segment['speaker'] is String
        ? (segment['speaker'] as String)
            .replaceAll(_controlCharacters, '')
            .trim()
        : '';
    if (speaker != previousSpeaker) {
      if (result.isNotEmpty) result.write('\n\n');
      if (speaker.isNotEmpty) result.write('$speaker: ');
    } else {
      result.write(' ');
    }
    result.write(text);
    previousSpeaker = speaker;
  }
  return result.toString();
}

const _htmlHidden = {
  'embed',
  'iframe',
  'noscript',
  'object',
  'script',
  'style',
  'template',
  'time',
};
const _htmlBreak = {
  'article',
  'blockquote',
  'br',
  'cite',
  'dd',
  'div',
  'dt',
  'h1',
  'h2',
  'h3',
  'h4',
  'h5',
  'h6',
  'hr',
  'li',
  'p',
  'pre',
  'section',
  'td',
  'th',
};

String _htmlTranscript(String body) {
  final nodes = html.parse(body).body?.nodes;
  if (nodes == null) return '';
  // Walk the parsed document without loading its links or embedded media.
  final pending = nodes.reversed.toList();
  final result = StringBuffer();
  final separator = dom.Text('\n');
  final whitespace = RegExp(r'\s+');
  while (pending.isNotEmpty) {
    final node = pending.removeLast();
    if (identical(node, separator)) {
      result.writeln();
    } else if (node is dom.Text) {
      result.write(node.data.replaceAll(whitespace, ' '));
    } else if (node is dom.Element) {
      if (_htmlHidden.contains(node.localName) ||
          node.attributes.containsKey('hidden')) {
        continue;
      }
      if (_htmlBreak.contains(node.localName)) {
        result.writeln();
        pending.add(separator);
      }
      pending.addAll(node.nodes.reversed);
    }
  }
  return result
      .toString()
      .split('\n')
      .map((line) => line.trim())
      .where((line) => line.isNotEmpty)
      .join('\n');
}
