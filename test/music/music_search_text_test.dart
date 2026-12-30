import 'package:clipious/music/models/music_search_text.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  for (final (query, title, artist) in [
    ('vouge', 'VOGUE', 'Don Toliver'),
    ('donn tolivr vouge', 'VOGUE', 'Don Toliver'),
    ('bille eilsh wildflowr', 'WILDFLOWER', 'Billie Eilish'),
    ('dream draem', 'Dream Dreams', 'Band'),
    ('light figth', 'Fight Night', 'Band'),
    ('voge', 'Vogue', 'Madonna'),
    ('bohemien rapsody', 'Bohemian Rhapsody', 'Queen'),
    ('rhapsdy queeen', 'Bohemian Rhapsody', 'Queen'),
    ('deja vu olivai', 'Déjà Vu', 'Olivia Rodrigo'),
    ("dont stya", 'Don’t Stay', 'Déjà Vu'),
    ('siénna spiRo wednseDay', 'Wednesday', 'Sienna Spiro'),
    ('Вечре', 'Вечер', 'Луна'),
    ('the wekend', 'Blinding Lights', 'The Weeknd'),
  ]) {
    test('manual song search includes $query', () {
      final matcher = MusicSongSearchMatcher(query);
      expect(matcher.matchesLoosely([title, artist]), isTrue);
      expect(
          matcher.matchesTokens(
              MusicSongSearchMatcher.tokens([title, null, artist])),
          isTrue);
    });
  }

  for (final (query, title) in [
    ('', 'VOGUE'),
    ('vu', 'VOGUE'),
    ('live', 'Love'),
    ('1989', '1984'),
    ('blue sky', 'Blue Boy'),
    ('sng', 'Song'),
    ('vogue vogue', 'Vogue'),
    ('voguu moon', 'Vogue Sun'),
    ('12345', '12346'),
    ('https://example.com/vouge', 'example com Vogue https'),
    ('love abuse', 'Love'),
    ('abcdef', 'abzzef'),
    ('zellow moon', 'Hello Noon'),
    ('toll', 'Tol'),
    ('song 1989', 'Song 1988'),
    ('bille eilsh live', 'Billie Eilish Love'),
    ('a' * 2048, 'a' * 2047),
  ]) {
    test(
        'avoids broad fuzzy results for ${query.length > 60 ? 'long text' : query}',
        () {
      expect(MusicSongSearchMatcher(query).matchesLoosely([title]), isFalse);
    });
  }

  test('whole words distinguish a song, a close spelling, and embedded text',
      () {
    final matcher = MusicSongSearchMatcher('vouge');
    expect(matcher.songDistance('Vouge', ['Artist']), 0);
    expect(matcher.songDistance('VOGUE', ['Don Toliver']), 1);
    expect(matcher.songDistance('My VougeDance routine', ['Dancers']), isNull);
    expect(
        MusicSongSearchMatcher('vouge by don tolivr')
            .songDistance('VOGUE', ['Don Toliver']),
        2);
    expect(
        MusicSongSearchMatcher('Stand By Me')
            .songDistance('Stand Me', ['Ben E King']),
        isNull);
    expect(
        MusicSongSearchMatcher('Stand By Me')
            .songDistance('Stand By Me', ['Ben E King']),
        0);
  });

  test(
      'only a close spelling with the same words can expand a submitted search',
      () {
    final matcher = MusicSongSearchMatcher('vouge don tolivr');
    expect(matcher.correction(['VOGUE Don Toliver music', 'Vogue Don Toliver']),
        'Vogue Don Toliver');
    expect(
        matcher.correction([
          'VOGUE',
          'Vogue Madonna',
          'https://example.com',
          'Vogue Don Toliver lyrics'
        ]),
        isNull);
    expect(MusicSongSearchMatcher('love').correction(['live']), isNull);
    expect(
        MusicSongSearchMatcher('bille eilsh wildflowr')
            .correction(['billie eilish wildflower']),
        'billie eilish wildflower');
    expect(
        MusicSongSearchMatcher('donn tolivr vouge')
            .correction(['don toliver vogue']),
        'don toliver vogue');
    expect(
        MusicSongSearchMatcher('song 1998').correction(['song 1989']), isNull);
    expect(MusicSongSearchMatcher('VOGUE').correction(['vogue', 'VOGUE!']),
        isNull);
  });
}
