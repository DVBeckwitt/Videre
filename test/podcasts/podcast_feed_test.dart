import 'dart:convert';

import 'package:clipious/podcasts/models/podcast.dart';
import 'package:clipious/podcasts/services/podcast_feed_service.dart';
import 'package:clipious/podcasts/services/podcast_http.dart';
import 'package:flutter_test/flutter_test.dart';

String _feed(String items) => '''<?xml version="1.0" encoding="UTF-8"?>
<rss version="2.0" xmlns:itunes="http://www.itunes.com/dtds/podcast-1.0.dtd"
 xmlns:details="http://purl.org/rss/1.0/modules/content/" xmlns:other="urn:other"
 xmlns:mr="http://search.yahoo.com/mrss/" xmlns:pod="https://podcastindex.org/namespace/1.0">
<channel><title>Local podcast</title><description>Publisher &amp; friends</description>
<itunes:author>Host</itunes:author>$items</channel></rss>''';

String _episode(
        {String guid = 'episode-one',
        String url = '/one.mp3',
        String title = 'Episode one',
        String extra = '',
        String type = 'audio/mpeg'}) =>
    '<item><title>$title</title><guid>$guid</guid>'
    '<enclosure url="$url" type="$type" length="12345"/>$extra</item>';

void main() {
  final source = Uri.parse('https://publisher.example/feed.xml?private=token');
  PodcastFeed parse(String body) => PodcastFeedParser.parse(body,
      feedUrl: source, fetchedAt: DateTime.utc(2026, 11, 15));

  test(
      'RSS reads text, enclosure, iTunes duration and numeric publication zone',
      () {
    final feed = parse(_feed(_episode(
        extra: '<itunes:duration>1:02:03</itunes:duration>'
            '<pubDate>Sun, 15 Nov 2026 10:30:00 -0500</pubDate>'
            '<description><![CDATA[<b>Notes</b><script>ignored()</script> &amp; more]]></description>')));
    final episode = feed.episodes.single;
    expect(feed.title, 'Local podcast');
    expect(feed.author, 'Host');
    expect(feed.description, 'Publisher & friends');
    expect(episode.title, 'Episode one');
    expect(episode.mediaUrl, 'https://publisher.example/one.mp3');
    expect(episode.durationSeconds, 3723);
    expect(episode.lengthBytes, 12345);
    expect(episode.publishedAt, DateTime.utc(2026, 11, 15, 15, 30));
    expect(episode.description, 'Notes & more');
    expect(feed.updatedAt, DateTime.utc(2026, 11, 15));
    expect(feed.toJson(), isNot(contains('artwork')));
  });

  test('RSS publication dates with optional weekdays and publisher zones', () {
    DateTime? episodeDate(String value) =>
        parse(_feed(_episode(extra: '<pubDate>$value</pubDate>')))
            .episodes
            .single
            .publishedAt;

    final examples = <String, DateTime>{
      '6 Dec 2026 10:00:00 +0000': DateTime.utc(2026, 12, 6, 10),
      'Sun, 06 Dec 2026 10:00:00 EST': DateTime.utc(2026, 12, 6, 15),
      '6 Dec 26 00:15 +0530': DateTime.utc(2026, 12, 5, 18, 45),
      '31 Dec 99 23:30 PDT': DateTime.utc(2000, 1, 1, 6, 30),
      'Sun, 06 Dec 2026 10:00:00 GMT': DateTime.utc(2026, 12, 6, 10),
      '2026-12-06T10:00:00Z': DateTime.utc(2026, 12, 6, 10),
    };
    for (final entry in examples.entries) {
      expect(episodeDate(entry.key), entry.value, reason: entry.key);
    }
    for (final invalid in [
      '31 Feb 2026 12:00 GMT',
      '6 Dec 2026 24:15 EST',
      '6 Dec 2026 10:00 +1260',
      '6 Dec 2026 10:00 XYZ',
      'Sun, 6 Dec',
    ]) {
      expect(episodeDate(invalid), isNull, reason: invalid);
    }
  });

  test('RSS xml:base resolves at each level against the redirected document',
      () {
    final feed = PodcastFeedParser.parse('''
<rss version="2.0" xml:base="../shows/">
  <channel xml:base="daily/"><title>Daily show</title>
    <item xml:base="season-two/"><guid>one</guid>
      <enclosure xml:base="audio/" url="one.mp3" type="audio/mpeg"/>
    </item>
    <item><guid>two</guid>
      <enclosure xml:base="https://media.example/" url="two.mp3" type="audio/mpeg"/>
    </item>
    <item><guid>three</guid><enclosure url="three.mp3" type="audio/mpeg"/></item>
  </channel>
</rss>''',
        feedUrl: source,
        documentUrl: Uri.parse('https://cdn.example/feeds/current.xml'));
    expect(feed.episodes.map((episode) => episode.mediaUrl), [
      'https://cdn.example/shows/daily/season-two/audio/one.mp3',
      'https://media.example/two.mp3',
      'https://cdn.example/shows/daily/three.mp3',
    ]);
    expect(feed.feedUrl, source.toString());
  });

  test('RSS xml:base enclosures still use publisher URL admission', () {
    final feed = parse(_feed('''
<item xml:base="https://youtube.com/"><guid>blocked</guid>
  <enclosure url="one.mp3" type="audio/mpeg"/>
</item>
<item><guid>allowed</guid>
  <enclosure xml:base="https://youtube.com/" url="two.mp3" type="audio/mpeg"/>
  <enclosure xml:base="https://media.example/" url="alt.mp3" type="audio/mpeg"/>
</item>
<item xml:base="https://[invalid"><guid>explicit</guid>
  <enclosure url="bad-relative.mp3" type="audio/mpeg"/>
  <enclosure url="https://media.example/absolute.mp3" type="audio/mpeg"/>
</item>'''));
    expect(feed.episodes.map((episode) => episode.mediaUrl), [
      'https://media.example/alt.mp3',
      'https://media.example/absolute.mp3'
    ]);
  });

  test(
      'Media RSS, alternate enclosures and transcripts use their own XML bases',
      () {
    final episodes = parse(_feed('''
<item xml:base="archive/"><guid>media</guid>
  <mr:group xml:base="films/"><mr:content xml:base="2026/" medium="video" url="one.mp4"/></mr:group>
  <pod:transcript xml:base="text/" url="one.vtt" type="text/vtt"/>
</item>
<item xml:base="archive/"><guid>alternate</guid>
  <pod:alternateEnclosure xml:base="films/" type="video/mp4">
    <pod:source xml:base="https://youtube.com/" uri="blocked.mp4"/>
    <pod:source xml:base="2025/" uri="two.mp4"/>
  </pod:alternateEnclosure>
</item>''')).episodes;
    expect(episodes.map((e) => e.mediaUrl), [
      'https://publisher.example/archive/films/2026/one.mp4',
      'https://publisher.example/archive/films/2025/two.mp4',
    ]);
    expect(episodes.first.transcripts.single.url.toString(),
        'https://publisher.example/archive/text/one.vtt');
  });

  test('publisher transcripts load from audio and video episode metadata', () {
    final body = _feed(
      _episode(
            extra:
                '<pod:transcript url="notes/one.txt" type="TEXT/PLAIN; charset=utf-8"/>'
                '<pod:transcript url="https://words.example/one.json" '
                'type="application/json" language="en-US"/>',
          ) +
          _episode(
            guid: 'video-one',
            url: '/video.mp4',
            type: 'video/mp4',
            extra: '<legacy:transcript '
                'xmlns:legacy="https://github.com/Podcastindex-org/podcast-namespace/blob/main/docs/1.0.md" '
                'url="/captions/one.vtt" type="text/vtt" rel="captions"/>'
                '<pod:transcript url="/captions/one.srt" type="application/x-subrip"/>',
          ),
    ).replaceFirst('<channel>', '<channel><language>fr-CA</language>');
    final feed = PodcastFeedParser.parse(body,
        feedUrl: source,
        documentUrl: Uri.parse('https://cdn.example/shows/rss.xml'));
    final audio = feed.episodes.first;
    final video = feed.episodes.last;
    expect(audio.isVideo, isFalse);
    expect(video.isVideo, isTrue);
    expect(
      audio.transcripts.map(
          (track) => (track.url.toString(), track.mimeType, track.language)),
      [
        ('https://cdn.example/shows/notes/one.txt', 'text/plain', 'fr-CA'),
        ('https://words.example/one.json', 'application/json', 'en-US'),
      ],
    );
    expect(
      video.transcripts.map((track) => (track.url.toString(), track.mimeType)),
      [
        ('https://cdn.example/captions/one.vtt', 'text/vtt'),
        ('https://cdn.example/captions/one.srt', 'application/x-subrip'),
      ],
    );
    final restored = PodcastFeed.tryParse(jsonDecode(jsonEncode(feed)));
    expect(restored?.toJson(), feed.toJson());
  });

  test('transcript references reject invalid sources and limit alternatives',
      () {
    final alternatives = [
      '<other:transcript url="/other.txt" type="text/plain"/>',
      '<transcript url="/unnamespaced.txt" type="text/plain"/>',
      '<pod:transcript url="  " type="text/plain"/>',
      '<pod:transcript url="/untyped.txt"/>',
      '<pod:transcript url="/document.pdf" type="application/pdf"/>',
      '<pod:transcript url="https://www.youtube.com/captions" type="text/plain"/>',
      '<pod:transcript url="file:///notes.txt" type="text/plain"/>',
      '<pod:transcript url="https://user:pass@publisher.example/notes.txt" type="text/plain"/>',
      '<pod:transcript url="/captions.html" type="text/html"/>',
      '<pod:transcript url="/captions.html" type="text/plain"/>',
      for (var i = 0; i < PodcastTranscriptSource.maximumSources; i++)
        '<pod:transcript url="/caption-$i.srt" type="application/srt"/>',
    ];
    final episode =
        parse(_feed(_episode(extra: alternatives.join()))).episodes.single;
    expect(
        episode.transcripts, hasLength(PodcastTranscriptSource.maximumSources));
    expect(episode.transcripts.first.url.path, '/captions.html');
    expect(episode.transcripts.first.mimeType, 'text/html');
    expect(episode.transcripts.last.url.path, '/caption-6.srt');

    final stored = episode.toJson();
    stored['transcripts'] = [
      true,
      {'url': '/relative.txt', 'mimeType': 'text/plain'},
      {'url': 'https://youtu.be/blocked', 'mimeType': 'text/plain'},
      episode.transcripts.first.toJson(),
    ];
    final restored = PodcastEpisode.tryParse(stored);
    expect(restored?.transcripts.single.url, episode.transcripts.first.url);

    final legacy = PodcastEpisode.tryParse(stored..remove('transcripts'));
    expect(legacy?.transcripts, isEmpty);
    expect(legacy?.withTranscripts(episode.transcripts).id, episode.id);
    expect(legacy?.withTranscripts(episode.transcripts).transcripts,
        episode.transcripts);
  });

  test('episode notes prefer RSS description and fall back by namespace', () {
    final feed = parse(_feed(_episode(
            extra: '<description>RSS notes</description>'
                '<details:encoded>More details</details:encoded>'
                '<itunes:summary>Short summary</itunes:summary>') +
        _episode(
            guid: 'fallback',
            extra:
                '<description><![CDATA[<script>Skip</script>]]></description>'
                '<details:encoded><![CDATA[<p>First &amp; second</p>'
                '<p>Third<br>fourth <a href="https://publisher.example/secret">link</a>'
                '<iframe src="https://publisher.example/embed">Ignore</iframe></p>]]></details:encoded>'
                '<itunes:summary>Short summary</itunes:summary>') +
        _episode(
            guid: 'summary',
            extra: '<other:encoded>Wrong namespace</other:encoded>'
                '<itunes:summary>Short summary</itunes:summary>')));
    expect(feed.episodes.map((episode) => episode.description), [
      'RSS notes',
      'First & second Third fourth link',
      'Short summary',
    ]);
  });

  test('literal markup in episode notes remains plain text and size bounded',
      () {
    final feed = parse(_feed(_episode(
                extra: '<description><p>First</p><p>Second '
                    '<script>Remove this</script><style>Hide this</style>'
                    '<b>sentence</b></p></description>') +
            _episode(
                guid: 'long',
                extra: '<description>${'😀' * 4097}</description>'))
        .replaceFirst('<description>Publisher &amp; friends</description>',
            '<description><p>Publisher</p><script>Ignore</script><p>News</p></description>'));
    expect(feed.description, 'Publisher News');
    expect(feed.episodes.first.description, 'First Second sentence');
    expect(feed.episodes.last.description, '😀' * 4096);
  });

  test('deep literal notes do not prevent the feed opening', () {
    const depth = 25000;
    final feed = parse(_feed(_episode(
        extra: '<description>${'<p>' * depth}Preserved &lt; sample'
            '${'</p>' * depth}</description>')));
    expect(feed.episodes.single.description, 'Preserved < sample');
  });

  test('stable GUID retains identity when title and media URL change', () {
    final original = parse(_feed(_episode()));
    final updated =
        parse(_feed(_episode(title: 'Corrected', url: '/fresh.mp3')));
    expect(updated.id, original.id);
    expect(updated.episodes.single.id, original.episodes.single.id);
    expect(updated.episodes.single.mediaUrl, endsWith('/fresh.mp3'));
  });

  test('enclosure URL supplies stable identity without GUID', () {
    final first = parse(_feed(_episode(guid: '')));
    final second = parse(_feed(_episode(guid: '', title: 'New title')));
    expect(first.episodes.single.id, second.episodes.single.id);
    final different = parse(_feed(_episode(guid: '', url: '/two.mp3')));
    expect(first.episodes.single.id, isNot(different.episodes.single.id));
  });

  test('prefixed enclosures keep the previously supported audio identity', () {
    final original = parse(_feed(_episode(guid: ''))).episodes.single;
    final prefixed = _episode(guid: '').replaceFirst(
        '<enclosure ', '<rss:enclosure xmlns:rss="urn:publisher:rss" ');
    final audio = parse(_feed(prefixed)).episodes;
    final mixed = parse(_feed(prefixed.replaceFirst('</item>',
            '<enclosure url="/video.mp4" type="video/mp4"/></item>')))
        .episodes
        .single;
    expect(audio, hasLength(1));
    expect(audio.single.mediaUrl, original.mediaUrl);
    expect(audio.single.id, original.id);
    expect(mixed.isVideo, isTrue);
    expect(mixed.id, original.id);
  });

  test('duplicate GUIDs keep first source occurrence', () {
    final feed = parse(_feed(_episode() +
        _episode(title: 'Duplicate') +
        _episode(guid: 'second', title: 'Second')));
    expect(
        feed.episodes.map((entry) => entry.title), ['Episode one', 'Second']);
  });

  test('mixed enclosures route once to video and keep the old audio identity',
      () {
    final legacy = parse(_feed(_episode(guid: ''))).episodes.single;
    final mixed = parse(_feed(_episode(
            guid: '',
            extra:
                '<enclosure type="video/MP4; codecs=avc1" url="movie.mp4" length="700"/>'
                '<enclosure type="video/webm" url="other.webm"/>')))
        .episodes
        .single;
    expect(legacy.isVideo, isFalse);
    expect(mixed.isVideo, isTrue);
    expect(mixed.id, legacy.id);
    expect(mixed.mediaUrl, 'https://publisher.example/movie.mp4');
    expect(mixed.mimeType, 'video/mp4');
    expect(mixed.lengthBytes, 700);
    expect(PodcastEpisode.tryParse(mixed.toJson())?.isVideo, isTrue);
  });

  test('explicit media types win; generic types use recognizable extensions',
      () {
    final episodes = parse(_feed(
            _episode(guid: 'mp4-audio', type: 'audio/mp4', url: '/song.mp4') +
                _episode(
                    guid: 'mp4-video',
                    type: 'application/octet-stream',
                    url: '/video.MP4?file=one.mp3') +
                _episode(guid: 'audio-only', type: '', url: '/ep.m4a') +
                _episode(guid: 'unknown', type: '', url: '/ep?id=movie.mp4') +
                _episode(guid: 'html', type: 'text/html', url: '/ep.mp4')))
        .episodes;
    expect(episodes.map((e) => e.mimeType),
        ['audio/mp4', 'video/mp4', 'audio/mp4']);
  });

  test('Media RSS full episodes and podcast alternate sources honor URL policy',
      () {
    final episodes = parse(_feed(_episode(
                guid: 'group',
                extra:
                    '<mr:group><mr:content medium="video" url="http://youtube.com/movie.mp4"/>'
                    '<mr:content medium="video" url="teaser.mp4" expression="sample"/>'
                    '<mr:content medium="video" fileSize="300" url="/clip?id=1"/></mr:group>') +
            _episode(
                guid: 'alternate',
                extra:
                    '<pod:alternateEnclosure type="video/mp4" rel="commentary"><pod:source uri="/bonus.mp4"/></pod:alternateEnclosure>'
                    '<pod:alternateEnclosure type="video/mp4" length="500">'
                    '<pod:source uri="/other.torrent" contentType="application/x-bittorrent"/>'
                    '<pod:source uri="file:///movie.mp4"/><pod:source uri="/full.mp4"/></pod:alternateEnclosure>') +
            _episode(
                guid: 'audio',
                extra: '<other:content type="video/mp4" url="/wrong.mp4"/>'
                    '<mr:content medium="image" url="/art.mp4"/>'
                    '<enclosure type="video/mp4" url="https://youtu.be/blocked"/>')))
        .episodes;
    expect(episodes.map((e) => e.isVideo), [true, true, false]);
    expect(episodes.map((e) => e.lengthBytes), [300, 500, 12345]);
    expect(episodes[0].mediaUrl, endsWith('/clip?id=1'));
    expect(episodes[1].mediaUrl, endsWith('/full.mp4'));
    expect(PodcastEpisode.tryParse(episodes[0].toJson())?.isVideo, isTrue);
  });

  test('redirect base resolves relative audio while source owns feed identity',
      () {
    final feed = PodcastFeedParser.parse(_feed(_episode()),
        feedUrl: source,
        documentUrl: Uri.parse('https://cdn.example/rss/current.xml'));
    expect(feed.feedUrl, source.toString());
    expect(feed.episodes.single.mediaUrl, 'https://cdn.example/one.mp3');
    expect(feed.id, parse(_feed(_episode())).id);
  });

  test('invalid and blocked enclosures are skipped without losing good audio',
      () {
    final feed = parse(_feed(_episode(guid: 'image', type: 'image/png') +
        _episode(guid: 'youtube', url: 'https://youtube.com/audio.mp3') +
        _episode(guid: 'google', url: 'https://storage.googleapis.com/a.mp3') +
        _episode(
            guid: 'feedburner', url: 'https://feeds.feedburner.com/a.mp3') +
        _episode(
            guid: 'login', url: 'https://user:secret@publisher.example/a.mp3') +
        _episode(guid: 'file', url: 'file:///tmp/audio.mp3') +
        _episode()));
    expect(feed.episodes, hasLength(1));
    expect(feed.episodes.single.title, 'Episode one');
  });

  test('blank enclosure URLs never serve the feed as audio', () {
    final feed = parse(_feed(_episode(guid: 'empty', url: '') +
        _episode(
            guid: 'fallback',
            url: '   ',
            extra: '<enclosure url="valid.mp3" type="audio/mpeg"/>')));
    expect(
        feed.episodes.single.mediaUrl, 'https://publisher.example/valid.mp3');
  });

  test('missing optional metadata is safe and an empty valid feed is accepted',
      () {
    final feed = parse(_feed(_episode(
        title: '',
        extra: '<itunes:duration>bad</itunes:duration>'
            '<pubDate>bad</pubDate>')));
    expect(feed.episodes.single.title, 'Untitled episode');
    expect(feed.episodes.single.durationSeconds, isNull);
    expect(feed.episodes.single.publishedAt, isNull);
    expect(parse(_feed('')).episodes, isEmpty);
    expect(
        parse(_feed(_episode(type: 'image/png', url: ''))).episodes, isEmpty);
  });

  test('malformed XML, HTML and document entities are rejected', () {
    for (final text in [
      '<rss><channel>',
      '<html><title>Page</title></html>',
      '<!DOCTYPE rss [<!ENTITY token SYSTEM "https://google.com/secret">]>'
          '<rss><channel><title>&token;</title></channel></rss>'
    ]) {
      expect(() => parse(text), throwsFormatException);
    }
  });

  test('feed byte bound uses UTF-8 and episode list is bounded', () {
    expect(() => parse('é' * (podcastFeedMaximumBytes ~/ 2 + 1)),
        throwsFormatException);
    final feed = parse(
        _feed([for (var i = 0; i < 1003; i++) _episode(guid: '$i')].join()));
    expect(feed.episodes, hasLength(podcastFeedMaximumEpisodes));
  });

  test('model round trip retains metadata without accepting unsafe URLs', () {
    final feed = parse(_feed(_episode()));
    expect(
        PodcastFeed.tryParse(jsonDecode(jsonEncode(feed.toJson())))?.toJson(),
        feed.toJson());
    final invalid = {
      ...feed.episodes.single.toJson(),
      'mediaUrl': 'https://youtu.be/one'
    };
    expect(PodcastEpisode.tryParse(invalid), isNull);
    expect(
        PodcastFeed.tryParse(
            {...feed.toJson(), 'feedUrl': 'https://google.com/rss'}),
        isNull);
    expect(
        PodcastEpisode.tryParse(
            {...feed.episodes.single.toJson(), 'id': '../path'}),
        isNull);
  });

  test(
      'URL policy blocks Google variants and credentials without leaking inputs',
      () {
    for (final link in [
      'https://youtube.com/rss',
      'https://google.co.uk/rss',
      'https://youtube.com./rss',
      'https://feeds.feedburner.com/rss',
      'https://user:private-token@publisher.example/feed',
      'file:///feed.xml',
      'https://publisher.example/feed#fragment',
      'https://[private-token'
    ]) {
      try {
        PodcastUrlPolicy.parse(link);
        fail('Expected blocked URL');
      } on FormatException catch (error) {
        expect(error.toString(), isNot(contains('private-token')));
      }
    }
    expect(PodcastUrlPolicy.parse(' HTTPS://Publisher.Example ').toString(),
        'https://publisher.example/');
    expect(
        PodcastUrlPolicy.parse('https://youtube.com.publisher.example/feed')
            .host,
        'youtube.com.publisher.example');
  });
}
