import 'package:clipious/music/services/music_genre_recording.dart';
import 'package:clipious/videos/models/video.dart';
import 'package:clipious/videos/models/video_chapter.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  const upload = Video(videoId: 'testTrack01', lengthSeconds: 4500);

  test('compact DJ labels need no duration', () {
    for (final title in [
      'Giada Brincè °Melodic Techno DjSet || Luxury Villa on Lake Como°',
      'Winter DJMix',
    ]) {
      expect(hasGenreCollectionLabel(title, null, null), isTrue, reason: title);
    }
  });

  test('long dance listings can advertise a series or location without mix',
      () {
    for (final title in [
      'Deep Progressive Techno #11',
      'BEST JUMP-UP DRUM & BASS 2026 🔥 NONSTOP ENERGY (Vol. 8)',
      'Trance Classics | Moments In Time (1997 - 2001)',
      'Uplifting Trance Energy 2025 | VibezSoulWorld | Vol 15',
      'Late 90s Atmospheric Drum and Bass Selection | pt. 7',
      'Tita Lau LIVE @ Get Closer, 338 London, UK Tech House / House / Techno',
      'Lenzman | Soulful drum & bass @ Liquicity Festival 2023',
      'Deep House Live at Festival 2026',
      '#013 Liquid Love (Vocal Liquid Drum & Bass Mix)',
      'Korolova @ Tulum (Mexico) [Melodic Techno & Progressive House Mix]',
      'A State of Trance Episode 1309 - Top 50 countdown 4 hour Christmas Special',
      'Sweet Release | Deep Liquid DnB 2 Hours',
    ]) {
      expect(
          isGenreRecording(upload.copyWith(title: title),
              trustedGenreList: true),
          isFalse,
          reason: title);
      expect(hasGenreCollectionLabel(title, null, 240), isFalse, reason: title);
    }
  });

  test('a mix channel supports a long dance listing but not a single edition',
      () {
    const channel = 'Best DubStep Mixes';
    expect(hasGenreCollectionLabel('Best Dubstep Ever', channel, 4140), isTrue);
    expect(hasGenreCollectionLabel('Best Dubstep Ever', channel, 180), isFalse);
    expect(hasGenreCollectionLabel('Dubstep (Original Mix)', channel, 4140),
        isFalse);
    expect(hasGenreCollectionLabel('First Light', channel, 4140), isFalse);
  });

  test('a mix subtitle can name a countdown or a numbered dance series', () {
    for (final (title, collection) in [
      ('Quiet Harbour (Top 50 Countdown Mix)', true),
      ('Night Session (Deep House Vol. 8 Mix)', true),
      ('Into the Night (Extended Trance Mix)', false),
      ('Into the Night – Extended Trance Mix', false),
    ]) {
      expect(hasGenreCollectionLabel(title, null, 4500), collection,
          reason: title);
    }
  });

  test('an unlabeled upload can supply a timestamped set list in details', () {
    const title = 'First Light';
    for (final (description, collection) in [
      ('Set list:\n0:00 First Light\n6:18 Second Wind', true),
      ('Setlist coming soon\n0:00 Intro\n6:18 Guitar Solo', false),
      ('Setlist:\n0:00 First Light', false),
    ]) {
      expect(
          isGenreRecordingCollection(
              upload.copyWith(title: title, description: description)),
          collection,
          reason: description);
    }
  });

  test('complete show and album packaging distinguishes ordinary song titles',
      () {
    for (final title in [
      'Selene at Riverside Festival | Full Live Set',
      'Harbor Quartet – Live at Riverside [Full Show]',
      'Isla Norte — Mareas (Álbum completo)',
      'Quatuor des îles – Paris [Concert intégral]',
      '蒼い街【フルアルバム】',
      'Северный свет (Полный концерт)',
      '星河电台【经典歌曲合集】',
      '星河电台（经典歌曲合集）',
    ]) {
      expect(hasGenreCollectionLabel(title, null, 2470), isTrue, reason: title);
      expect(hasGenreCollectionLabel(title, null, 240), isFalse, reason: title);
    }
    for (final title in [
      'Mareas de un álbum completo',
      'Harbor Quartet – Full Show (Official Audio)',
      'The Full Show Must Go On',
      'Selene – After Midnight (Live at Riverside Festival)',
      '蒼い街【ロングリミックス】',
      'Северный свет (Концертная версия)',
      '星河（现场版）',
      '蒼い街【第2楽章】',
      '星河电台【经典歌曲合集）',
    ]) {
      expect(hasGenreCollectionLabel(title, null, 4500), isFalse,
          reason: title);
    }
  });

  test('explicit tracklists can start after an introduction or put times last',
      () {
    for (final (description, collection) in [
      (
        'Tracklist:\n00:41 Iris Lane – Blue Room\n12:02 Coastline – Across the Bay',
        true
      ),
      (
        'Tracklist:\n01. Iris Lane – Blue Room [00:00]\n02. Coastline – Across the Bay [12:02]',
        true
      ),
      (
        'Tracklist:\n01. Iris Lane – Blue Room [12:02]\n02. Coastline – Across the Bay [10:00]',
        false
      ),
      ('Tracklist:\n00:41 Blue Room\n99:00 Across the Bay', false),
      (
        'Tracklist:\nIris Lane – Blue Room [00:00)\nCoastline – Across the Bay [04:12]',
        false
      ),
      (
        'Setlist:\n[0:00] – Iris Lane – Intro\n[4:00] – Iris Lane – Outro',
        false
      ),
      ('Setlist:\n[0:00] ---\n[4:00] ...', false),
      ('Movement notes:\n01. Opening [00:00]\n02. Variation [12:02]', false),
      (
        'Tracklist:\nSee the album booklet.\n\nSong sections:\n00:00 Intro\n14:03 Solo',
        false
      ),
    ]) {
      expect(
          isGenreRecordingCollection(upload.copyWith(description: description)),
          collection,
          reason: description);
    }
  });

  test('song links between timestamps do not hide a multi-song upload', () {
    const first = '0:00 Iris - Shore';
    const second = '2:01 Finch - Winter';
    const link = 'https://artist.example/song';
    for (final (description, collection) in [
      ('Tracklist:\n$first\n$link\n\n$second\n$link', true),
      ('Tracklist:\n$first\n\n$second', true),
      ('$first\n$link\n\n$second\n$link\n\n3:33 Ash - Moss', true),
      ('Tracklist:\n$first\nAnother section:\n\n$second', false),
      ('Tracklist:\n$first\n$link\n\n0:00 Finch - Winter', false),
      ('Tracklist:\n$first\n$link\n\n2:01 Iris - Shore', false),
    ]) {
      expect(
          isGenreRecordingCollection(
              upload.copyWith(lengthSeconds: 601, description: description)),
          collection,
          reason: description);
    }
  });

  test('genre recording checks chapter and description evidence independently',
      () {
    const description =
        '00:00 Iris Lane – Blue Room\n12:02 Coastline – Across the Bay\n27:40 Lake Choir – Winter Sun';
    final chapters = [
      for (final (i, title) in ['Introduction', 'Main stage', 'Finale'].indexed)
        VideoChapter(title: title, start: Duration(minutes: i * 10)),
    ];
    expect(
        isGenreRecordingCollection(
            upload.copyWith(chapters: chapters, description: description)),
        isTrue);
    expect(isGenreRecordingCollection(upload.copyWith(chapters: chapters)),
        isFalse);
  });

  test('unheaded nonzero timestamps need multiple credited recordings', () {
    for (final (description, collection) in [
      (
        '00:41 Iris – Blue Room\n06:17 Coast – Sundown\n11:02 Birch – Wind',
        true
      ),
      ('00:41 Iris – Blue Room\n06:17 Coast – Sundown', false),
      (
        '00:41 Iris – Blue Room\n11:02 Coast – Sundown\n06:17 Birch – Wind',
        false
      ),
      (
        '00:41 I. Allegro – Con brio\n06:17 II. Adagio – Cantabile\n11:02 III. Presto – Con fuoco',
        false
      ),
    ]) {
      expect(
          isGenreRecordingCollection(upload.copyWith(description: description)),
          collection,
          reason: description);
    }
  });

  test('HTML-only descriptions can identify genre tracklists', () {
    const markup = '<p>Tracklist:</p><p>0:41 Blue Room<br>6:17 Sundown</p>';
    expect(isGenreRecordingCollection(upload.copyWith(descriptionHtml: markup)),
        isTrue);
    expect(
        isGenreRecordingCollection(upload.copyWith(
            description: 'Single recording', descriptionHtml: markup)),
        isFalse);
    expect(
        isGenreRecordingCollection(
            upload.copyWith(descriptionHtml: '<script>$markup</script>')),
        isFalse);
  });

  test('long uploads can supply consecutively numbered artist and song credits',
      () {
    const tracks =
        '01. Iris – Blue Room\n02. Coast – Sundown\n03. Birch – Wind';
    final listed = upload.copyWith(description: 'Tracklist:\n$tracks');
    expect(isGenreRecordingCollection(listed), isTrue);
    expect(isGenreRecordingCollection(listed.copyWith(lengthSeconds: 240)),
        isFalse);
    for (final description in [
      'My favorite songs:\n$tracks',
      'Tracklist:\n01. Iris – Blue Room\n03. Coast – Sundown\n04. Birch – Wind',
      'Tracklist:\n01. I. Allegro – Con brio\n02. II. Adagio – Cantabile\n03. III. Presto – Con fuoco',
      'Tracklist:\n01. Iris – Blue Room [99:00]\n02. Coast – Sundown [98:00]\n03. Birch – Wind [97:00]',
    ]) {
      expect(
          isGenreRecordingCollection(listed.copyWith(description: description)),
          isFalse,
          reason: description);
    }
  });

  test(
      'album chapters crediting the same artist preserve movements and song sections',
      () {
    const songs = [
      'Blue Room',
      'Riverside',
      'Winter Sun',
      'After Midnight',
      'Lost and Found',
      'First Light',
      'Two Moons',
      'Sleeping Harbor'
    ];
    bool collection(List<String> chapters,
            {String author = 'Iris Lane - Topic'}) =>
        isGenreRecordingCollection(upload.copyWith(
            author: author,
            title: 'Evening Cycle',
            description: [
              for (final (i, chapter) in chapters.indexed)
                '${i * 5}:00 $chapter',
            ].join('\n')));
    expect(collection([for (final song in songs) 'Iris Lane – $song']), isTrue);
    expect(
        collection(
            [for (final song in songs) 'Iris Lane – Evening Cycle: $song']),
        isFalse);
    expect(
        collection(
            [for (final (i, song) in songs.indexed) '$i. Iris Lane – $song']),
        isTrue);
    expect(collection([for (final song in songs) 'Unverified prefix – $song']),
        isFalse);
    expect(
        collection([for (final _ in songs) 'Iris Lane – Blue Room']), isFalse);
    expect(
        collection([
          'I. Allegro – Con brio',
          'II. Adagio – Cantabile',
          'III. Presto – Con fuoco'
        ]),
        isFalse);
    expect(
        collection([
          for (final title in [
            'Intro',
            'Verse 1',
            'Chorus',
            'Verse 2',
            'Bridge',
            'Guitar Solo',
            'Reprise',
            'Outro'
          ])
            'Iris Lane – $title'
        ]),
        isFalse);
    expect(
        collection([
          for (final tempo in [
            'Allegro',
            'Adagio',
            'Andante',
            'Largo',
            'Moderato',
            'Scherzo',
            'Presto',
            'Finale'
          ])
            'Iris Lane – $tempo'
        ]),
        isFalse);
  });

  test(
      'genre collection parsing bounds descriptions and skips oversized chapter labels',
      () {
    final padding = 'x' * 8500;
    final hidden = upload.copyWith(
        description:
            '$padding\nTracklist:\n0:00 First Light\n4:00 Second Wind');
    expect(isGenreRecordingCollection(hidden), isFalse);
    final video = upload.copyWith(chapters: [
      for (final (i, artist) in ['Iris', 'Birch', 'Fern'].indexed)
        VideoChapter(title: '$artist – $padding', start: Duration(minutes: i)),
    ]);
    expect(isGenreRecordingCollection(video), isFalse);
  });

  test('long collections include songs and jukebox selections outside dance',
      () {
    for (final title in [
      'Every Single Dandy’s World Official Music Videos',
      'ALL SONGS WORLDS (2014-2026)',
      'Top Songs Around The World || Music from Different Cultures',
      'Christmas Punk/Ska Songs | Blink-182, Green Day, & More!',
      'World Music Day Live Concert 2022 Jukebox',
      'Beautiful French & Chinese Instrumental Collection',
    ]) {
      expect(hasGenreCollectionLabel(title, null, 3600), isTrue, reason: title);
    }
  });

  test('long recordings, concert works and single mixes remain eligible', () {
    for (final title in [
      'Symphony #11 (Live @ Royal Albert Hall)',
      'Piano Concerto No. 1 | Live at the Festival 2023',
      'Songs of the Earth (Live)',
      'Trance',
      'DJ Example – Into the Night (Original Mix)',
      'Home (Elena Ferris Mix)',
      'In a Trance (Extended Trance Mix)',
      'Set Me Free (Club Mix)',
      'Deep Progressive Techno',
      'DJ ELECTRA – BLOODLINE (Melodic Techno / Trance) [Official Video]',
    ]) {
      expect(
          isGenreRecording(upload.copyWith(title: title),
              trustedGenreList: true),
          isTrue,
          reason: title);
    }
  });
}
