import '../../player/models/local_music_playback.dart';
import '../models/local_music_track.dart';
import '../models/music_lyrics.dart';
import 'local_music_library.dart';
import 'local_music_lyrics_authoring.dart';
import 'lrc_lyrics.dart';

/// Decodes the structured sidecar returned by the Android library.
MusicLyrics? decodeLocalTimedLyrics(Object? value, {required String source}) {
  if (value is! List || value.isEmpty) return null;
  final cues = <MusicLyricCue>[];
  final wordsByCue = <int, List<MusicLyricWord>>{};
  final metadataByCue = <int, MusicLyricCueMetadata>{};
  for (final item in value) {
    if (item is! Map || item['startMs'] is! int || item['text'] is! String) {
      return null;
    }
    final milliseconds = item['startMs'] as int;
    final text = item['text'] as String;
    final start = Duration(milliseconds: milliseconds);
    if (milliseconds < 0 ||
        text.trim().isEmpty ||
        (cues.isNotEmpty && start < cues.last.start)) {
      return null;
    }
    final end = item['endMs'];
    if (end != null && (end is! int || end <= milliseconds)) return null;

    final words = _decodeWords(item['words'], text, start);
    if (words.isNotEmpty) wordsByCue[cues.length] = words;
    metadataByCue[cues.length] = MusicLyricCueMetadata(
      end: end is int ? Duration(milliseconds: end) : null,
      language: _nonemptyString(item['language']),
      voice: _nonemptyString(item['voice']),
      role: _nonemptyString(item['role']),
      translations: _decodeTranslations(item['translations']),
    );
    cues.add((start: start, text: text));
  }
  return MusicLyrics.synced(
    cues,
    source: source,
    wordsByCue: wordsByCue,
    metadataByCue: metadataByCue,
  );
}

List<MusicLyricWord> _decodeWords(
    Object? value, String text, Duration cueStart) {
  if (value is! List) return const [];
  final words = <MusicLyricWord>[];
  for (final item in value) {
    if (item is! Map) continue;
    final milliseconds = item['startMs'];
    final from = item['startOffset'];
    final to = item['endOffset'];
    if (milliseconds is! int ||
        from is! int ||
        to is! int ||
        from < 0 ||
        to <= from ||
        to > text.length) {
      continue;
    }
    final start = Duration(milliseconds: milliseconds);
    if (start < cueStart ||
        (words.isNotEmpty &&
            (start < words.last.start || from < words.last.endOffset))) {
      continue;
    }
    words.add((start: start, startOffset: from, endOffset: to));
  }
  return words;
}

List<MusicLyricTranslation> _decodeTranslations(Object? value) {
  if (value is! List) return const [];
  final translations = <MusicLyricTranslation>[];
  for (final item in value) {
    if (item is! Map) continue;
    final text = _nonemptyString(item['text']);
    if (text == null) continue;
    translations.add((text: text, language: _nonemptyString(item['language'])));
  }
  return translations;
}

String? _nonemptyString(Object? value) =>
    value is String && value.trim().isNotEmpty ? value : null;

/// A grant captured for the actual file being played. Revalidate it before
/// showing words after an asynchronous read or a library change.
typedef LocalMusicLyricSource = ({
  LocalMusicTrack track,
  LocalMusicRoot root,
  bool Function() mayRead,
});

LocalMusicLyricSource? localMusicLyricSource(String id, String? storageUri) {
  final library = LocalMusicLibrary.instance;
  final track = localMusicTrackForPlayback(id);
  if (track == null || track.isCueTrack || track.uri != storageUri) return null;
  final root = library.approvedRootForTrack(track);
  final selection = library.selectionId;
  if (root == null || !library.acceptsSessionSelection(selection)) return null;
  bool mayRead() {
    final current = localMusicTrackForPlayback(id);
    if (current == null ||
        current.playbackId != track.playbackId ||
        current.uri != track.uri) {
      return false;
    }
    final grant = library.approvedRootForTrack(current);
    return library.acceptsSessionSelection(selection) &&
        grant != null &&
        grant.uri == root.uri &&
        grant.selectionId == root.selectionId;
  }

  return (track: track, root: root, mayRead: mayRead);
}

Future<MusicLyrics> loadLocalMusicLyrics(
  LocalMusicTrack? track,
  Duration? duration, {
  required LocalMusicLyricsAuthoring? authoring,
  String authoredSource = '',
  String authoredPlainSource = '',
  String sidecarSource = '',
  String embeddedSource = '',
}) async {
  if (track == null) return const MusicLyrics.unavailable();
  final lyrics = await LocalMusicLibrary.instance
      .readTrackLyrics(track)
      .onError<TypeError>((_, __) => null); // Malformed platform payload.
  if (lyrics == null) return const MusicLyrics.unavailable();
  final authored = authoring?.load(source: authoredSource);
  if (authored != null) return authored;
  if (authoring?.readPlainDraft() case final plain?) {
    return MusicLyrics.plain(plain, source: authoredPlainSource);
  }
  final timedSidecar = decodeLocalTimedLyrics(
    lyrics.timedSidecar,
    source: sidecarSource,
  );
  if (timedSidecar != null) return timedSidecar;
  for (final (text, source) in [
    (lyrics.sidecar, sidecarSource),
    (lyrics.embedded, embeddedSource),
  ]) {
    final parsed = parseLocalLrc(text, playbackDuration: duration);
    final cues = parsed.cues;
    if (duration != null && cues.isNotEmpty && cues.last.start <= duration) {
      return MusicLyrics.synced(cues,
          source: source,
          wordsByCue: parsed.wordsByCue,
          displayTextByCue: parsed.displayTextByCue,
          breakStarts: parsed.breakStarts);
    }
    if (parsed.plain.isNotEmpty) {
      return MusicLyrics.plain(parsed.plain, source: source);
    }
  }
  return const MusicLyrics.unavailable();
}
