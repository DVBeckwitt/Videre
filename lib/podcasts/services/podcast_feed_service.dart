import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:crypto/crypto.dart';
import 'package:flutter/foundation.dart';
import 'package:html/dom.dart' as dom;
import 'package:html/parser.dart' as html;
import 'package:http/http.dart' as http;
import 'package:http/io_client.dart';
import 'package:xml/xml.dart';

import '../models/podcast.dart';
import 'podcast_http.dart';

const podcastFeedMaximumBytes = 4 * 1024 * 1024;
const podcastFeedMaximumEpisodes = 1000;
const _contentNamespace = 'http://purl.org/rss/1.0/modules/content/';
const _itunesNamespace = 'http://www.itunes.com/dtds/podcast-1.0.dtd';
const _mediaNamespace = 'http://search.yahoo.com/mrss/';
const _podcastNamespaces = {
  'https://podcastindex.org/namespace/1.0',
  'https://github.com/Podcastindex-org/podcast-namespace/blob/main/docs/1.0.md',
};
typedef _Enclosure = ({Uri url, String mime, int? length});
const _descriptionSourceLimit = 65536;
const _hiddenDescriptionTags = {
  'embed',
  'iframe',
  'noscript',
  'object',
  'script',
  'style',
  'template',
};
const _descriptionBreakTags = {
  'blockquote',
  'br',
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
  'td',
  'th',
};

/// A fresh credential-free publisher client is owned by each fetch. The app's
/// Invidious Service is intentionally not involved in RSS subscriptions.
class PodcastFeedService {
  final http.Client Function() _createClient;
  final Duration timeout;

  PodcastFeedService({
    http.Client Function()? createClient,
    this.timeout = const Duration(seconds: 30),
  }) : _createClient =
            createClient ?? (() => IOClient(createPodcastHttpClient()));

  Future<PodcastFeed> fetch(String link) async {
    final source = PodcastUrlPolicy.parse(link);
    final client = _createClient();
    try {
      return await _fetch(client, source).timeout(timeout);
    } on FormatException {
      rethrow;
    } catch (_) {
      // Private feed URLs may contain tokens. Never expose transport exception
      // text, redirect targets, or response bodies in UI errors or logs.
      throw const FormatException(
          'Could not load this podcast feed. Try again.');
    } finally {
      client.close();
    }
  }

  Future<PodcastFeed> _fetch(http.Client client, Uri source) async {
    var current = source;
    final visited = <Uri>{};
    for (var redirects = 0; redirects <= 5; redirects++) {
      PodcastUrlPolicy.validate(current);
      if (!visited.add(current)) {
        throw const FormatException('The podcast feed redirects in a loop.');
      }
      final request = http.Request('GET', current)
        ..followRedirects = false
        ..headers['Accept'] = 'application/rss+xml, application/xml, text/xml';
      final response = await client.send(request);
      if (const {301, 302, 303, 307, 308}.contains(response.statusCode)) {
        await response.stream.listen(null).cancel();
        final location = response.headers['location'];
        if (location == null || redirects == 5) {
          throw const FormatException(
              'The podcast feed has too many redirects.');
        }
        try {
          current = PodcastUrlPolicy.validate(current.resolve(location));
        } catch (_) {
          throw const FormatException(
              'The podcast feed redirects to a blocked or invalid address.');
        }
        continue;
      }
      if (response.statusCode != 200) {
        await response.stream.listen(null).cancel();
        throw const FormatException(
            'The publisher could not provide this podcast feed.');
      }
      if ((response.contentLength ?? 0) > podcastFeedMaximumBytes) {
        await response.stream.listen(null).cancel();
        throw const FormatException('This podcast feed exceeds 4 MiB.');
      }
      final bytes = BytesBuilder(copy: false);
      await for (final chunk in response.stream) {
        if (bytes.length + chunk.length > podcastFeedMaximumBytes) {
          throw const FormatException('This podcast feed exceeds 4 MiB.');
        }
        bytes.add(chunk);
      }
      String text;
      try {
        text = utf8.decode(bytes.takeBytes());
      } catch (_) {
        throw const FormatException('The podcast feed must use UTF-8 text.');
      }
      return compute(_parseFeed, (
        text,
        source.toString(),
        current.toString(),
        DateTime.now().toUtc()
      ));
    }
    throw const FormatException('The podcast feed has too many redirects.');
  }
}

PodcastFeed _parseFeed((String, String, String, DateTime) input) =>
    PodcastFeedParser.parse(input.$1,
        feedUrl: Uri.parse(input.$2),
        documentUrl: Uri.parse(input.$3),
        fetchedAt: input.$4);

class PodcastFeedParser {
  static PodcastFeed parse(String source,
      {required Uri feedUrl, Uri? documentUrl, DateTime? fetchedAt}) {
    feedUrl = PodcastUrlPolicy.validate(feedUrl);
    final base = PodcastUrlPolicy.validate(documentUrl ?? feedUrl);
    if (source.length > podcastFeedMaximumBytes ||
        utf8.encode(source).length > podcastFeedMaximumBytes) {
      throw const FormatException('This podcast feed exceeds 4 MiB.');
    }
    if (RegExp(r'<!\s*(?:DOCTYPE|ENTITY)', caseSensitive: false)
        .hasMatch(source)) {
      throw const FormatException(
          'Podcast feeds with document entities are not supported.');
    }
    late XmlDocument document;
    try {
      document = XmlDocument.parse(source);
    } catch (_) {
      throw const FormatException(
          'This link does not contain a valid RSS feed.');
    }
    final root = document.rootElement;
    final channel = root.name.local == 'rss' ? _child(root, 'channel') : null;
    if (channel == null) {
      throw const FormatException('Choose an RSS podcast feed link.');
    }
    final title = _text(_child(channel, 'title'), 512);
    if (title.isEmpty) {
      throw const FormatException('The podcast feed is missing its title.');
    }
    final feedId = _hash(feedUrl.toString());
    final language = _child(channel, 'language')?.innerText;
    final episodes = <String, PodcastEpisode>{};
    var missingRecordingUrl = false;
    for (final item
        in channel.childElements.where((node) => node.name.local == 'item')) {
      if (episodes.length >= podcastFeedMaximumEpisodes) break;
      _Enclosure? selected;
      Uri? legacyAudioUrl;
      for (final (element, resolved) in _mediaSources(item, base)) {
        final url = _recordingUrl(resolved);
        if (url == null) {
          final type = element.getAttribute('type') ?? '';
          final medium = element.getAttribute('medium')?.trim().toLowerCase();
          missingRecordingUrl |= PodcastEpisode.isAudioMime(type) ||
              PodcastEpisode.isVideoMime(type) ||
              medium == 'audio' ||
              medium == 'video';
          continue;
        }
        final enclosure = _enclosure(element, url);
        if (enclosure == null) continue;
        if (element.name.local == 'enclosure' &&
            PodcastEpisode.isAudioMime(element.getAttribute('type') ?? '')) {
          // Preserve keys used by older downloads and progress for GUID-less items.
          legacyAudioUrl ??= enclosure.url;
        }
        if (selected == null ||
            (!PodcastEpisode.isVideoMime(selected.mime) &&
                PodcastEpisode.isVideoMime(enclosure.mime))) {
          selected = enclosure;
        }
      }
      if (selected == null) continue;
      final guid = podcastText(_child(item, 'guid')?.innerText, limit: 4096);
      final id = _hash(
          '$feedId\n${guid.isEmpty ? legacyAudioUrl ?? selected.url : guid}');
      final name = _text(_child(item, 'title'), 512);
      final media = selected;
      episodes.putIfAbsent(
          id,
          () => PodcastEpisode(
              id: id,
              title: name.isEmpty ? 'Untitled episode' : name,
              mediaUrl: media.url.toString(),
              mimeType: media.mime,
              description: _episodeDescription(item),
              durationSeconds: _duration(_child(item, 'duration')?.innerText),
              lengthBytes: media.length,
              publishedAt: _published(_child(item, 'pubDate')?.innerText),
              transcripts: PodcastTranscriptSource.parseList(item.childElements
                  .where((node) =>
                      node.name.local == 'transcript' &&
                      _podcastNamespaces.contains(node.namespaceUri))
                  .map((node) => {
                        'url':
                            _referenceAt(node, node.getAttribute('url'), base)
                                ?.toString(),
                        'mimeType': node.getAttribute('type'),
                        'language': node.getAttribute('language') ?? language,
                      }))));
    }
    if (episodes.isEmpty && missingRecordingUrl) {
      // Enclosure URLs can temporarily be missing or invalid. Preserve the
      // cached library through the same failure path as an incomplete document.
      throw const FormatException(
          'The podcast feed has no usable recording URLs.');
    }
    return PodcastFeed(
        id: feedId,
        feedUrl: feedUrl.toString(),
        title: title,
        description: _descriptionText(_child(channel, 'description')),
        author: _text(
            _child(channel, 'author') ?? _child(channel, 'managingEditor'),
            512),
        episodes: List.unmodifiable(episodes.values),
        updatedAt: fetchedAt ?? DateTime.now().toUtc());
  }

  static Iterable<(XmlElement, Uri?)> _mediaSources(
      XmlElement item, Uri base) sync* {
    for (final node in item.findElements('enclosure', namespace: '*')) {
      yield (node, _referenceAt(node, node.getAttribute('url'), base));
    }
    final groups = item.findElements('group', namespace: _mediaNamespace);
    for (final group in [item, ...groups]) {
      for (final node
          in group.findElements('content', namespace: _mediaNamespace)) {
        if ((node.getAttribute('expression') ?? 'full') == 'full') {
          yield (node, _referenceAt(node, node.getAttribute('url'), base));
        }
      }
    }
    for (final namespace in _podcastNamespaces) {
      for (final node
          in item.findElements('alternateEnclosure', namespace: namespace)) {
        if ((node.getAttribute('rel') ?? 'default') != 'default') continue;
        for (final source
            in node.findElements('source', namespace: namespace)) {
          final transport = source.getAttribute('contentType')?.toLowerCase();
          if (transport == null ||
              transport == node.getAttribute('type')?.toLowerCase()) {
            yield (
              node,
              _referenceAt(source, source.getAttribute('uri'), base)
            );
          }
        }
      }
    }
  }

  /// Resolve each reference at the element that owns it, including nested
  /// Media RSS groups and alternate podcast sources. A new absolute reference
  /// can still resolve beneath a malformed inherited base.
  static Uri? _referenceAt(
      XmlElement node, String? reference, Uri documentUrl) {
    if (reference == null || reference.trim().isEmpty) return null;
    Uri? base = documentUrl;
    for (final element in [
      ...node.ancestors.whereType<XmlElement>().toList().reversed,
      node,
    ]) {
      final attribute = element.getAttribute('xml:base');
      if (attribute != null) base = _resolveReference(base, attribute);
    }
    return _resolveReference(base, reference);
  }

  static Uri? _resolveReference(Uri? base, String reference) {
    final uri = Uri.tryParse(reference.trim());
    if (uri == null || uri.hasScheme) return uri;
    return base?.resolveUri(uri);
  }

  static Uri? _recordingUrl(Uri? resolved) {
    if (resolved == null) return null;
    try {
      return PodcastUrlPolicy.validate(resolved);
    } catch (_) {
      return null;
    }
  }

  static _Enclosure? _enclosure(XmlElement element, Uri url) {
    var mime = (element.getAttribute('type') ?? '')
        .split(';')
        .first
        .trim()
        .toLowerCase();
    final medium = element.getAttribute('medium')?.trim().toLowerCase();
    if (medium != null && medium != 'video' && medium != 'audio') return null;
    if (const {
      '',
      'application/octet-stream',
      'binary/octet-stream',
      'application/mp4',
      'application/ogg'
    }.contains(mime)) {
      final fileName = url.path.split('/').last;
      final extension =
          fileName.contains('.') ? fileName.split('.').last.toLowerCase() : '';
      mime = switch (extension) {
        'mp3' => 'audio/mpeg',
        'm4a' || 'm4b' => 'audio/mp4',
        'aac' => 'audio/aac',
        'wav' => 'audio/wav',
        'flac' => 'audio/flac',
        'oga' => 'audio/ogg',
        'opus' => 'audio/opus',
        'mp4' => medium == 'audio' ? 'audio/mp4' : 'video/mp4',
        'm4v' => 'video/mp4',
        'webm' => medium == 'audio' ? 'audio/webm' : 'video/webm',
        'ogg' => medium == 'video' ? 'video/ogg' : 'audio/ogg',
        'ogv' => 'video/ogg',
        'mov' => 'video/quicktime',
        'mkv' => 'video/x-matroska',
        'mpeg' || 'mpg' => 'video/mpeg',
        '3gp' => 'video/3gpp',
        '3g2' => 'video/3gpp2',
        _ => medium == null ? '' : '$medium/*',
      };
    }
    if (!PodcastEpisode.isVideoMime(mime) &&
        !PodcastEpisode.isAudioMime(mime)) {
      return null;
    }
    final length = int.tryParse(element.getAttribute('length') ??
        element.getAttribute('fileSize') ??
        '');
    return (
      url: url,
      mime: mime,
      length: length != null && length > 0 && length <= 2 * 1024 * 1024 * 1024
          ? length
          : null
    );
  }

  static XmlElement? _child(XmlElement node, String name) =>
      node.childElements.where((child) => child.name.local == name).firstOrNull;

  static String _episodeDescription(XmlElement item) {
    for (final element in [
      item.getElement('description') ?? _child(item, 'description'),
      item.getElement('encoded', namespace: _contentNamespace),
      item.getElement('summary', namespace: _itunesNamespace),
    ]) {
      final text = _descriptionText(element);
      if (text.isNotEmpty) return text;
    }
    return '';
  }

  static String _descriptionText(XmlElement? element) {
    if (element == null) return '';
    final fragment = html.parseFragment(_boundedDescriptionMarkup(element));
    final buffer = StringBuffer();
    final space = dom.Text(' ');
    final pending = fragment.nodes.reversed.toList();
    while (pending.isNotEmpty) {
      final node = pending.removeLast();
      if (node is dom.Text) {
        buffer.write(node.data);
      } else if (node is dom.Element) {
        final name = node.localName?.split(':').last;
        if (_hiddenDescriptionTags.contains(name)) continue;
        if (_descriptionBreakTags.contains(name)) {
          buffer.write(' ');
          pending.add(space);
        }
        pending.addAll(node.nodes.reversed);
      }
    }
    return podcastText(buffer.toString().replaceAll(RegExp(r'\s+'), ' '),
        limit: 4096);
  }

  /// Flatten literal XML iteratively. Recursive serialization can overflow
  /// the stack on a deeply nested description before any size limit applies.
  static String _boundedDescriptionMarkup(XmlElement element) {
    final result = StringBuffer();
    final separator = XmlText(' ');
    final pending = element.children.reversed.toList();
    while (pending.isNotEmpty && result.length < _descriptionSourceLimit) {
      final node = pending.removeLast();
      if (node is XmlElement) {
        final name = node.name.local.toLowerCase();
        if (_hiddenDescriptionTags.contains(name)) continue;
        if (_descriptionBreakTags.contains(name)) {
          result.write(' ');
          pending.add(separator);
        }
        pending.addAll(node.children.reversed);
      } else if (node is XmlText || node is XmlCDATA) {
        final remaining = _descriptionSourceLimit - result.length;
        var text = _descriptionPrefix(node.value ?? '', remaining);
        if (node is XmlText && node.parent != null && node.parent != element) {
          // Within literal XML markup, preserve escaped text as text when
          // the combined RSS description is parsed as HTML below.
          text = const HtmlEscape(HtmlEscapeMode.element).convert(text);
        }
        result.write(_descriptionPrefix(text, remaining));
      }
    }
    return result.toString();
  }

  static String _descriptionPrefix(String text, int limit) {
    if (text.length <= limit) return text;
    if (limit > 0) {
      final last = text.codeUnitAt(limit - 1);
      if (last >= 0xd800 && last <= 0xdbff) limit--;
    }
    return text.substring(0, limit);
  }

  static String _text(XmlElement? element, int limit) {
    if (element == null) return '';
    final value = element.innerText;
    final fragment = html.parseFragment(
        value.length > 65536 ? value.substring(0, 65536) : value);
    for (final node in fragment.querySelectorAll('script,style')) {
      node.remove();
    }
    return podcastText(fragment.text, limit: limit);
  }

  static int? _duration(String? value) {
    if (value == null) return null;
    final parts = value.trim().split(':');
    if (parts.isEmpty || parts.length > 3) return null;
    var seconds = 0;
    for (final part in parts) {
      final count = int.tryParse(part);
      if (count == null || count < 0) return null;
      seconds = seconds * 60 + count;
    }
    return seconds > 0 && seconds <= 7 * 86400 ? seconds : null;
  }

  static final _rssDate = RegExp(
      r'^(?:(?:Mon|Tue|Wed|Thu|Fri|Sat|Sun),\s*)?'
      r'(\d{1,2})\s+([a-z]{3})\s+(\d{4}|\d{2})\s+'
      r'(\d{2}):(\d{2})(?::(\d{2}))?\s+([+-]\d{4}|[a-z]{1,3})$',
      caseSensitive: false);
  static const _months = [
    'jan',
    'feb',
    'mar',
    'apr',
    'may',
    'jun',
    'jul',
    'aug',
    'sep',
    'oct',
    'nov',
    'dec',
  ];
  static const _zoneHours = {
    'UT': 0,
    'UTC': 0,
    'GMT': 0,
    'Z': 0,
    'EST': -5,
    'EDT': -4,
    'CST': -6,
    'CDT': -5,
    'MST': -7,
    'MDT': -6,
    'PST': -8,
    'PDT': -7,
  };

  static Duration? _rssOffset(String zone) {
    if (!zone.startsWith('+') && !zone.startsWith('-')) {
      final hours = _zoneHours[zone.toUpperCase()];
      return hours == null ? null : Duration(hours: hours);
    }
    final hours = int.parse(zone.substring(1, 3));
    final minutes = int.parse(zone.substring(3));
    if (hours > 23 || minutes > 59) return null;
    final offset = Duration(hours: hours, minutes: minutes);
    return zone.startsWith('-') ? -offset : offset;
  }

  static DateTime? _published(String? value) {
    if (value == null) return null;
    final text = value.trim();
    final iso = DateTime.tryParse(text);
    if (iso != null) return iso.toUtc();
    final match = _rssDate.firstMatch(text);
    if (match == null) {
      // Retain support for legacy HTTP dates previously accepted from feeds.
      try {
        return HttpDate.parse(text).toUtc();
      } catch (_) {
        return null;
      }
    }
    final day = int.parse(match[1]!);
    final month = _months.indexOf(match[2]!.toLowerCase()) + 1;
    final yearText = match[3]!;
    var year = int.parse(yearText);
    if (yearText.length == 2) year += year < 50 ? 2000 : 1900;
    final hour = int.parse(match[4]!);
    final minute = int.parse(match[5]!);
    final second = int.parse(match[6] ?? '0');
    final offset = _rssOffset(match[7]!);
    if (month == 0 ||
        hour > 23 ||
        minute > 59 ||
        second > 59 ||
        offset == null) {
      return null;
    }
    final wallTime = DateTime.utc(year, month, day, hour, minute, second);
    if (wallTime.day != day) return null;
    return wallTime.subtract(offset);
  }

  static String _hash(String input) =>
      sha256.convert(utf8.encode(input)).toString();
}
