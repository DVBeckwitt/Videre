import 'dart:convert';
import 'dart:typed_data';

import 'package:http/http.dart' as http;
import 'package:http/io_client.dart';

import 'podcast_http.dart';

typedef PodcastShow = ({String title, String publisher, Uri feed});

/// The only directory request sends the submitted search terms to Apple.
class PodcastDirectory {
  final http.Client Function() _createClient;

  PodcastDirectory({http.Client Function()? createClient})
      : _createClient =
            createClient ?? (() => IOClient(createPodcastHttpClient()));

  Future<List<PodcastShow>> search(String query) async {
    final term = query.trim();
    if (term.isEmpty) return const [];
    if (term.length > 200) throw const FormatException('Search is too long.');
    final client = _createClient();
    try {
      return await _search(client, term).timeout(const Duration(seconds: 20));
    } finally {
      client.close();
    }
  }

  Future<List<PodcastShow>> _search(http.Client client, String term) async {
    const limit = 25;
    final uri = Uri.https('itunes.apple.com', '/search', {
      'term': term,
      'media': 'podcast',
      'entity': 'podcast',
      'limit': '$limit',
    });
    final response = await client.send(http.Request('GET', uri)
      ..followRedirects = false
      ..headers['Accept'] = 'application/json');
    const maxBytes = 1024 * 1024;
    if (response.statusCode != 200 ||
        (response.contentLength ?? 0) > maxBytes) {
      await response.stream.listen(null).cancel();
      throw const FormatException('The podcast directory is unavailable.');
    }
    final bytes = BytesBuilder(copy: false);
    await for (final chunk in response.stream) {
      if (bytes.length + chunk.length > maxBytes) {
        throw const FormatException('The directory response is too large.');
      }
      bytes.add(chunk);
    }
    final data = jsonDecode(utf8.decode(bytes.takeBytes()));
    if (data is! Map || data['results'] is! List) {
      throw const FormatException('Invalid podcast directory response.');
    }
    final shows = <Uri, PodcastShow>{};
    for (final row in (data['results'] as List).take(limit)) {
      if (row is! Map || row['feedUrl'] is! String) continue;
      final title = _label(row['collectionName']);
      final publisher = _label(row['artistName']);
      if (title.isEmpty) continue;
      try {
        final feed = PodcastUrlPolicy.parse(row['feedUrl'] as String);
        shows.putIfAbsent(
            feed, () => (title: title, publisher: publisher, feed: feed));
      } on FormatException {
        // Directory entries can list feeds that Videre can't use.
      }
    }
    return List.unmodifiable(shows.values);
  }

  static String _label(Object? value) =>
      value is String ? String.fromCharCodes(value.trim().runes.take(300)) : '';
}
