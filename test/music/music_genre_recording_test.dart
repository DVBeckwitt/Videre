import 'package:clipious/music/services/music_genre_recording.dart';
import 'package:clipious/videos/models/video.dart';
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
