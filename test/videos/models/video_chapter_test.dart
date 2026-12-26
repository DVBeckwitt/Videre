import 'package:clipious/downloads/models/downloaded_video.dart';
import 'package:clipious/videos/models/video.dart';
import 'package:clipious/videos/models/video_chapter.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  const duration = Duration(seconds: 60);
  const description = '0:00 Creator intro\n0:10 Creator middle';
  test(
    'normalizes selected-instance chapters before using the description',
    () {
      final video = Video.fromJson({
        'videoId': 'chaptered',
        'description': description,
        'chapters': [
          {'title': ' Middle ', 'startTimeSeconds': '30.25'},
          {'title': 'Intro', 'startTimeSeconds': 0},
          {'title': 'Duplicate', 'startTimeSeconds': 30.25},
          {'title': 'At the end', 'startTimeSeconds': 60},
          {'title': 'Past the end', 'startTimeSeconds': 100},
          {'title': '', 'startTimeSeconds': 10},
          for (final invalid in [
            -0.001,
            '-1e-999',
            'NaN',
            'Infinity',
            'wrong',
            1e100
          ])
            {'title': 'Malformed', 'startTimeSeconds': invalid},
          false,
        ],
      });

      final chapters = video.chaptersFor(duration);
      expect(chapters.map((chapter) => chapter.title), ['Intro', 'Middle']);
      expect(chapters.map((chapter) => chapter.start), [
        Duration.zero,
        const Duration(milliseconds: 30250),
      ]);
      final restored = Video.fromJson(video.toJson());
      expect(restored.chaptersFor(duration).last.start, chapters.last.start);
    },
  );

  test(
    'uses creator chapters when supplied metadata has no playable entries',
    () {
      for (final metadata in [
        null,
        'incomplete',
        [
          {'title': 'After the video', 'startTimeSeconds': 100},
        ],
      ]) {
        final video = Video.fromJson({
          'videoId': 'chaptered',
          'description': description,
          'chapters': metadata,
        });

        expect(video.chaptersFor(duration).map((chapter) => chapter.title), [
          'Creator intro',
          'Creator middle',
        ]);
      }
    },
  );

  test('reads structured clocks and explicit units without guessing offsets',
      () {
    final video = Video.fromJson({
      'videoId': 'chaptered',
      'description': description,
      'chapters': [
        {
          'chapterRenderer': {
            'title': {
              'runs': [
                {'text': 'Field '},
                {'text': 'notes'}
              ]
            },
            'timeRangeStartMillis': '12500',
          }
        },
        {'title': 'Introduction', 'startTimeMs': 0},
        {'title': 'Duplicate', 'startTimeSeconds': 12.5},
        {
          'title': {'simpleText': ' Setup '},
          'startSeconds': '5.75'
        },
        {'name': 'Demonstration', 'startTime': '00:00:31'},
        {
          'macroMarkersListItemRenderer': {
            'title': {'simpleText': 'Closing'},
            'timeDescription': {'simpleText': '0:45'},
          },
        },
        {'title': 'Not a timestamp', 'startTime': '1:60'},
        {'title': 'Negative', 'startTimeMs': -1},
        {'title': 'Overflow', 'startTimeMs': 1e100},
        {'title': 'Ambiguous units', 'start': 34},
        {'title': 'Invalid', 'startTimeSeconds': 'NaN', 'startTimeMs': 9},
        {'title': 'End', 'startTimeMilliseconds': 60000},
      ],
    });
    final expected = [
      ('Introduction', 0),
      ('Setup', 5750),
      ('Field notes', 12500),
      ('Demonstration', 31000),
      ('Closing', 45000),
    ];
    for (final copy in [video, Video.fromJson(video.toJson())]) {
      expect(
          copy
              .chaptersFor(duration)
              .map((c) => (c.title, c.start.inMilliseconds)),
          expected);
    }
  });

  test('reads structured RTL clocks without a description', () {
    final video = Video.fromJson({
      'videoId': 'chaptered',
      'chapters': [
        {'title': 'الفصل ٢', 'startTime': '\u2067۰：١５\u2069'},
        {
          'macroMarkersListItemRenderer': {
            'title': {'simpleText': 'مقدمة'},
            'timeDescription': {'simpleText': '\u200f٠:٠٠\u200f'},
          }
        },
        {'title': 'خاتمة', 'startTime': '\u061c٠:٣٠'},
        {'title': 'Malformed', 'startTime': '\u200f٠:٦٠\u200f'},
      ],
    });
    final chapters = video.chaptersFor(const Duration(minutes: 2));
    expect(chapters.map((c) => (c.title, c.start.inSeconds)),
        [('مقدمة', 0), ('الفصل ٢', 15), ('خاتمة', 30)]);
  });

  test('structured placeholders cannot mask creator chapters or named rows',
      () {
    final placeholders = [
      {'title': '（０：００）', 'startTimeSeconds': 0},
      {'title': '\u200f٠:١٠\u200f', 'startTimeSeconds': 10},
      {'title': 'https://example.invalid/', 'startTimeSeconds': 20},
    ];
    final video = {'videoId': 'chaptered', 'description': description};
    final fallback = Video.fromJson({...video, 'chapters': placeholders});
    expect(fallback.chaptersFor(duration).map((c) => c.title),
        ['Creator intro', 'Creator middle']);
    final named = Video.fromJson({
      ...video,
      'chapters': [
        ...placeholders,
        {'title': '1984', 'startTimeSeconds': 0},
        {'title': 'Track 02', 'startTimeSeconds': 10},
        {'title': '0:15 の解説', 'startTimeSeconds': 20},
      ],
    });
    expect(named.chaptersFor(duration).map((c) => c.title),
        ['1984', 'Track 02', '0:15 の解説']);
    expect(named.chaptersAfterRefresh(fallback), named.chapters);
  });

  test('saved chapter titles survive stricter provider validation', () {
    const saved = DownloadedVideo(
      videoId: 'saved',
      title: 'Saved video',
      quality: '720p',
      lengthSeconds: 60,
      chapters: [
        VideoChapter(title: '０：００', start: Duration.zero),
        VideoChapter(
            title: 'https://example.invalid/', start: Duration(seconds: 10)),
      ],
    );
    expect(DownloadedVideo.fromJson(saved.toJson()).chapters, saved.chapters);
  });

  test('reads numbered and title-first chapter lists in creator order', () {
    for (final text in [
      '1. 0:00 Opening\n2) [0:15] Details\n3. 0:30 Closing',
      '▶️ 0:00 Opening\n▶️ 0:15 Details\n▶️ 0:30 Closing',
      '#1 0:00 Opening\n[02] 0:15 Details\n03 - 0:30 Closing',
      '01. Opening [00:00]\n02. Details (00:15)\n03. Closing — 00:30',
      'Opening 0:00\nDetails 0:15\nClosing 0:30',
      'Opening | 00:00\nDetails: 00:15\nClosing – 00:30',
      '００：００｜Opening\n００：１５：Details\n【００：３０】Closing',
      'Opening [00:00]\nDetails [0:15]\nOld [0:14]\nAgain [0:15]\n'
          'Closing [0:30]\nEnd [1:00]',
    ]) {
      final video = Video(videoId: 'chaptered', description: text);
      expect(
          video.chaptersFor(duration).map((c) => (c.title, c.start.inSeconds)),
          [('Opening', 0), ('Details', 15), ('Closing', 30)],
          reason: text);
    }
  });

  test('reads Unicode clocks and layout marks without changing titles', () {
    const video = Video(
      videoId: 'chaptered',
      description: '\u200e【００：００】はじめに\u2028'
          '•\u00a0(٠:١٥)\u00a0—\u00a0التمهيد\u2029'
          '［０：３０］｜第３章\n'
          '\u200f۰:۴۵\u200f | پایان',
    );
    expect(video.chaptersFor(duration).map((c) => (c.title, c.start.inSeconds)),
        [('はじめに', 0), ('التمهيد', 15), ('第３章', 30), ('پایان', 45)]);
  });

  test('only a strong numbered chapter list can start after zero', () {
    const video = Video(
      videoId: 'chaptered',
      description: 'Credits\nChapters:\n1. 0:04 Arrival\n2. 0:20 Middle\n'
          '3. 0:40 Departure\n4. 1:00 End\n0:00 Recap',
    );
    expect(video.chaptersFor(duration).map((c) => (c.title, c.start.inSeconds)),
        [('Arrival', 4), ('Middle', 20), ('Departure', 40)]);
  });

  test('ignores incidental references and malformed alternate formats', () {
    for (final text in [
      '0:00 Intro\nWatch again at: 0:20',
      '0:00 Intro\nSkip ahead to: 0:20',
      '0:00 Intro\nSee the example at 0:20',
      'Opening 0:00\nRead the notes below\nMore details 0:20',
      'Opening 0:00\nWatch again at 0:20',
      '0:00 Intro\nWatch again at (0:20)',
      '0:00 Intro\n0:20 0:40',
      '0:00 Intro\nhttps://example.invalid/#t=0:20',
      'Intro [0:00]\nMiddle [0:20)',
      'Intro [0:00]\nMiddle [0:60]',
      'Intro [0:00]\nMiddle (0:20:99)',
      '0:00 Intro\n--- [0:20]',
      '1. 0:04 First\n2. 0:20 Second\n3. 0:40 Third',
      'Chapters:\n1. 0:04 First\n2. 0:20 Second',
      'Chapters:\n1. 0:04 First\n2. 0:20 Second\n4. 0:40 Fourth',
      'Chapters:\n1. 0:04 First\n2. 0:20 Second\n3. 0:20 Duplicate',
    ]) {
      final video = Video(videoId: 'chaptered', description: text);
      expect(video.chaptersFor(duration), isEmpty, reason: text);
    }
  });

  test('clock-only labels do not make a named chapter', () {
    for (final row in ['0:10 （０：２０）', '0:10 – ٠:٢٠', '[0:10] [0:20]']) {
      final video = Video(videoId: 'chaptered', description: '0:00 開始\n$row');
      expect(video.chaptersFor(duration), isEmpty, reason: row);
    }
  });

  test('link-only labels do not mask the full HTML chapter list', () {
    const video = Video(
      videoId: 'chaptered',
      description: '0:00 開始\n0:10 https://example.invalid/one\n'
          'www.example.invalid/two [0:20]',
      descriptionHtml: '<a>0:00</a> 開始<br>'
          '<a>0:15</a> 実演 https://example.invalid/demo<br>'
          '<a>0:30</a> 0:15 の解説',
    );
    expect(video.chaptersFor(duration).map((c) => (c.title, c.start.inSeconds)),
        [('開始', 0), ('実演 https://example.invalid/demo', 15), ('0:15 の解説', 30)]);
  });

  test(
    'reads timestamp lists in HTML when the plain response is abbreviated',
    () {
      const video = Video(
        videoId: 'chaptered',
        description: 'Presentation notes…',
        descriptionHtml: '<ul><li><a>0:00</a> One &amp; two</li>'
            '<li>0:14 Example</li></ul><script>0:17 Hidden</script>',
      );
      expect(video.displayDescription, video.description);
      expect(video.chaptersFor(duration).map((c) => c.title),
          ['One & two', 'Example']);
      expect(
          video
              .copyWith(description: description)
              .chaptersFor(duration)
              .first
              .title,
          'Creator intro');
    },
  );

  test('extends a visibly truncated chapter index only with matching HTML', () {
    const video = Video(
      videoId: 'chaptered',
      description: '0:00 Opening\n0:10 Dem…',
      descriptionHtml: '0:00 Opening<br>0:10 Demo<br>0:40 Closing',
    );
    List<String> titles(Video source) =>
        source.chaptersFor(duration).map((c) => c.title).toList();
    expect(titles(video), ['Opening', 'Demo', 'Closing']);
    expect(titles(video.copyWith(description: '0:00 Opening\n0:10 Demo...')),
        ['Opening', 'Demo', 'Closing']);
    expect(titles(video.copyWith(description: '0:00 Opening\n0:10 Demo')),
        ['Opening', 'Demo']);
    expect(titles(video.copyWith(description: '0:00 Opening\n0:12 Dem…')),
        ['Opening', 'Dem…']);
    expect(titles(video.copyWith(description: '0:00 Opening\n0:10 Different…')),
        ['Opening', 'Different…']);
  });

  test(
    'reads chronological named markers and skips invalid description rows',
    () {
      const video = Video(
        videoId: 'chaptered',
        description: '0:15 Standalone timestamp\r\nChapters\r\n'
            '[0:00] – Intro\r\n'
            '0:02 Refer to the introduction\r\n'
            '0:01 Out of order\r\n'
            '0:02 Duplicate\r\n'
            '0:60 Invalid seconds\r\n'
            '5:00:90 Invalid hours and minutes timestamp\r\n'
            '0:12 -\r\n'
            '0:14 --\r\n'
            '12:00\r\n'
            'See 20:00 for a link\r\n'
            '• (1:00:00) — Demonstration\r\n'
            '1:01:00 Out of range',
      );

      final chapters = video.chaptersFor(const Duration(minutes: 61));
      expect(chapters.map((chapter) => (chapter.title, chapter.start)), [
        ('Intro', Duration.zero),
        ('Refer to the introduction', const Duration(seconds: 2)),
        ('Demonstration', const Duration(hours: 1)),
      ]);
    },
  );

  test(
    'requires a zero-based index with multiple named rows and a duration',
    () {
      for (final invalid in [
        '0:00 Intro\nSee 0:20 for a link',
        '0:05 Introduction\n0:30 Middle',
        '0:00 Intro\n1:00 End',
        '-0:00 Negative\n0:20 Middle',
        '0:00 Intro\n[0:30) Mismatched delimiters',
        '0:00 Intro\n0:02:99 Malformed',
      ]) {
        final video = Video(videoId: 'chaptered', description: invalid);
        expect(video.chaptersFor(duration), isEmpty, reason: invalid);
      }
      final video = Video(videoId: 'chaptered', description: description);
      expect(video.chaptersFor(Duration.zero), isEmpty);
    },
  );
}
