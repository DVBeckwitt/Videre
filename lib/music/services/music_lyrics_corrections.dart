import 'dart:convert';

import '../../settings/models/db/settings.dart';
import '../../utils/interfaces/db.dart';
import '../models/music_lyrics.dart';
import '../models/music_lyrics_match.dart';
import 'lrc_lyrics.dart';
import 'music_lyric_word_codec.dart';

final _videoId = RegExp(r'^[a-zA-Z0-9_-]{11}$');
const _lrclib = 'LRCLIB';
const _maxRecordLength = maxLyricsCharacters * 12 + maxLrcCues * 48 + 256;

/// Device-local overrides keyed by recording in an already scoped profile.
class MusicLyricsCorrections {
  static const settingPrefix = 'music-lyrics-correction-';

  final IDbClient _owner;

  MusicLyricsCorrections(this._owner);

  /// Null follows automatic matching. Unavailable records an explicit discard.
  MusicLyricsCorrection? read(String videoId) {
    if (!_validVideoId(videoId)) return null;
    final value = _owner.getSettings(_key(videoId))?.value;
    if (value == null || value.length > _maxRecordLength) return null;
    try {
      final record = jsonDecode(value);
      if (record is! Map<String, dynamic>) return null;
      final source = record['source'] == _lrclib ? _lrclib : null;
      final edited = record['edited'] == true;
      switch (record['kind']) {
        case 'unavailable':
          return const MusicLyricsCorrection(MusicLyrics.unavailable());
        case 'instrumental':
          return MusicLyricsCorrection(MusicLyrics.instrumental(source: source),
              edited: edited);
        case 'plain' when record['text'] is String:
          final clean = cleanLyricsText(record['text'] as String);
          return clean.isEmpty
              ? null
              : MusicLyricsCorrection(MusicLyrics.plain(clean, source: source),
                  edited: edited);
      }
      final lyrics =
          decodeStoredLyricCues(record, source: source, cleanLines: true);
      return lyrics == null
          ? null
          : MusicLyricsCorrection(lyrics, edited: edited);
    } on FormatException {
      return null;
    }
  }

  Future<void> save(String videoId, MusicLyricsCorrection correction) async {
    final key = _key(videoId);
    final lyrics = correction.lyrics;
    final text = lyrics.text;
    if ((text != null && text.length > maxLyricsCharacters) ||
        lyrics.cues.length + lyrics.breakStarts.length > maxLrcCues) {
      throw const FormatException('Lyric correction is too large');
    }
    final lineIndexes = <String, int>{};
    final cues = <List<int>>[];
    var textLength = 0;
    for (final cue in lyrics.cues) {
      // LRC may repeat a single long line at many timestamps.
      final index = lineIndexes.putIfAbsent(cue.text, () {
        textLength += cue.text.length;
        if (textLength > maxLyricsCharacters) {
          throw const FormatException('Lyric correction is too large');
        }
        return lineIndexes.length;
      });
      cues.add([cue.start.inMicroseconds, index]);
    }
    final words = encodeStoredLyricWords(lyrics.wordsByCue);
    final displayText = encodeStoredLyricDisplayText(lyrics.displayTextByCue);
    await _owner.saveSetting(SettingsValue(
        key,
        jsonEncode({
          'kind': lyrics.kind.name,
          if (lyrics.source == _lrclib) 'source': _lrclib,
          if (correction.edited) 'edited': true,
          if (text != null) 'text': text,
          if (cues.isNotEmpty) 'lines': lineIndexes.keys.toList(),
          if (cues.isNotEmpty) 'cues': cues,
          if (words.isNotEmpty) 'words': words,
          if (displayText.isNotEmpty) 'displayText': displayText,
          if (lyrics.breakStarts.isNotEmpty)
            'breaks': [
              for (final start in lyrics.breakStarts) start.inMicroseconds
            ],
        })));
  }

  Future<void> clear(String videoId) async {
    await _owner.deleteSetting(_key(videoId));
  }

  static bool _validVideoId(String videoId) =>
      videoId.length == 11 && _videoId.hasMatch(videoId);

  static String _key(String videoId) {
    if (!_validVideoId(videoId)) {
      throw ArgumentError('A YouTube video ID is required');
    }
    return '$settingPrefix$videoId';
  }
}
