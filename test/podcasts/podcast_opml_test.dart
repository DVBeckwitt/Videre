import 'package:clipious/podcasts/services/podcast_opml.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  test('preserves depth-first feed order and ignores non-feed outlines', () {
    final entries = parsePodcastOpml('''
      <opml version="2.0"><body>
        <outline type="link" text="External OPML" url="https://example.test/other.opml"/>
        <outline text="Folder">
          <outline text="Label" title="Title" xmlUrl="https://PUBLISHER.example/rss?a=1&amp;b=2"/>
          <outline text="Duplicate" xmlUrl="https://publisher.example/rss?a=1&amp;b=2"/>
          <outline text="Group"><outline text="Blocked" xmlUrl="https://feedburner.com/rss"/></outline>
        </outline>
        <outline text="Second" xmlUrl="https://other.example"/>
      </body></opml>
    ''');
    expect(entries.map((item) => item.title), ['Title', 'Blocked', 'Second']);
    expect(entries.map((item) => item.feed?.toString()), [
      'https://publisher.example/rss?a=1&b=2',
      null,
      'https://other.example/',
    ]);
  });

  test('accepts a UTF-8 BOM and empty feed list', () {
    expect(parsePodcastOpml('\uFEFF<?xml version="1.0"?><opml><body/></opml>'),
        isEmpty);
  });

  test('rejects non-OPML, document types and oversized files', () {
    for (final content in [
      '<rss><channel/></rss>',
      '<opml/>',
      '<!DOCTYPE opml SYSTEM "file:///example"><opml><body/></opml>',
      '<opml><body>${'x' * (1024 * 1024)}</body></opml>',
    ]) {
      expect(() => parsePodcastOpml(content), throwsFormatException);
    }
  });
}
