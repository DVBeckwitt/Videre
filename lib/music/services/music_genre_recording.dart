import 'dart:convert';

import '../../utils/models/media_timestamp.dart';
import '../../videos/models/video.dart';
import '../../videos/models/video_chapter.dart';
import 'music_discovery_sources.dart';
import 'music_video_match.dart';

const _dash = r'[-‐‑‒–—]';
final _dashes = RegExp('\\s*$_dash+\\s*');
final _collection = RegExp(
    r'\b(?:full (?:album|ep|mixtape)|album (?:stream|mix)|(?:continuous|non ?stop|multi track|\d+\s*(?:hours?|hrs?))'
    r'(?: [\p{L}]+){0,3} mix|dj ?(?:set|mix)|mega ?mix|compilation|full concert|full set)\b',
    unicode: true,
    caseSensitive: false);
// A song may be called "White Noise" or "24/7". Require a loop,
// advertised running time, or stream description as additional evidence.
final _noiseLoop = RegExp(
    r'\b(?:white|pink|brown|green) noise\b.*\b(?:loop(?:able)?|for sleeping|\d+\s*(?:minutes?|hours?))\b',
    caseSensitive: false);
final _continuousChannel = RegExp(r'\b24\s*/\s*7\b', caseSensitive: false);
final _channelLabel = RegExp(
    r'\b(?:live stream|livestream|beats to|study music|sleep music|relaxing .{0,48}music)\b',
    caseSensitive: false);
final _collectionHint = RegExp(
    r'\b(?:mix|yearmix|mixtape|playlist|greatest hits|study music|sleep music|'
    r'(?:all|top) songs|music videos|(?:instrumental|music) collection|'
    r'(?:songs|concert) .*jukebox|songs\s*\|[^|]*& more|'
    r'\d+\s*(?:hours?|hrs?) of|(?:one|two|three|four|\d+)\s*hours?\b'
    r'.{0,64}\b(?:songs|music|hits|tracks)|(?:sacred|vocal|choral) works|'
    r'(?:[2-9]|[1-9]\d)\s+(?:sonatas|concertos|symphonies))\b',
    caseSensitive: false);
final _countdown = RegExp(
    r'\btop \d+ (?:countdown|favou?rites?)\b|^(?:the )?best of \S+\s+[\p{L}\d]',
    unicode: true,
    caseSensitive: false);
final _series =
    RegExp(r'\b(?:vol(?:ume)?\.?|episode)\s*\d+\b', caseSensitive: false);
// A long dance listing may identify a series or venue instead of saying
// "mix". Keep these weaker signals away from e.g. numbered symphonies.
final _danceStyle = RegExp(
    r'\b(?:trance|techno|dubstep|drum\s*(?:&|and)\s*bass|dnb|d&b|(?:deep|tech|progressive) house)\b',
    caseSensitive: false);
final _setHint = RegExp(
    r'(?:\s@\s|#\d+\b|\b(?:live at|vol(?:ume)?\.?\s*\d+|episode \d+|'
    r'classics|selection|rarities|\d+\s*(?:hours?|hrs?)|'
    r'set(?=\s*(?:$|\d{4}\b|[|:,])))\b)',
    caseSensitive: false);
final _mixChannel = RegExp(r'\bmixes\b', caseSensitive: false);
// Subtitles advertising the whole release, e.g. "At the festival | Full Show".
// The same words in the name of a song do not establish that it is a set.
const _completeLabel =
    r'\s*(?:full live set|full show|[áa]lbum completo|concert int[ée]gral|'
    r'フルアルバム|полный концерт|经典歌曲合集)\s*';
final _completeRelease = RegExp(
    '\\($_completeLabel\\)|\\[$_completeLabel\\]|【$_completeLabel】|（$_completeLabel）|\\|$_completeLabel\$',
    caseSensitive: false);
final _countedRecordings = RegExp(
    r'\b(?:[2-9]|[1-9]\d{1,3})[\s\p{Pd}]+(?<modifier>[\p{L}-]+[\s\p{Pd}]+){0,4}'
    r'(?<noun>songs|tracks|hits|pieces|recordings|anthems)\b',
    unicode: true,
    caseSensitive: false);
final _packagingEnd = RegExp(r'\s*(?:$|[|:\[\]()–—-])');
final _topCount = RegExp(r'\btop\s*$', caseSensitive: false);
const _threeInOne = r'3(?:\s*-\s*|\s+)(?:in|en|em)(?:\s*-\s*|\s+)1';
final _bundleSuffix = RegExp(
    '(?:\\|\\s*$_threeInOne|\\[$_threeInOne\\]|\\($_threeInOne\\))\\s*\$',
    caseSensitive: false);
final _bundleList = RegExp(
    r'^[ \t]*lista de (?:canciones|faixas)[ \t]*:?[ \t]*\r?$',
    multiLine: true,
    caseSensitive: false);
final _variousArtists = RegExp(r'\bvarious artists\b', caseSensitive: false);
const _mixEdition =
    r'(?:original|extended|club|radio|dub|vocal|instrumental|alternate|'
    r'extended (?:trance|techno|house|dubstep|dnb)) mix';
final _mixSuffix =
    RegExp('\\s$_dash\\s+$_mixEdition\\s*\$', caseSensitive: false);
final _singleMix = RegExp(
    '\\b$_mixEdition\\b|'
    r'[\[(][^()\[\]]{1,80}\bmix[\])]',
    caseSensitive: false);
final _tracklist = RegExp(
    r'^[ \t]*(?:track[ \t]*list(?:ing)?|set[ \t]*list)[ \t]*:?[ \t]*\r?$',
    multiLine: true,
    caseSensitive: false);
const _time = MediaTimestamp.pattern;
const _wrappedTime = MediaTimestamp.wrappedPattern;
final _timeLast = RegExp(r'^(.+?)\s+' '($_wrappedTime)' r'$');
final _listNumber = RegExp(r'^(?:\d{1,3}[.)]|[-*•])\s+');
final _numbered = RegExp(r'^(\d{1,3})[.)]\s+(\S.*)$');
final _clockHint = RegExp(r'\d:[0-5]\d');
final _listHint = RegExp(r'\b(?:track|set)\s*list', caseSensitive: false);
final _creditLink = RegExp(r'^(?:https?://|www\.)\S+$', caseSensitive: false);
final _artistSeparator = RegExp(r'\s+[-–—]\s+');
final _topic = RegExp(r'\s+[-–—]\s+topic$', caseSensitive: false);
final _section = RegExp(
    r'^(?:[ivxlcdm]+\.?|\d+[.)]?)$|^(?:[ivxlcdm]+|\d+)[.)]\s+|'
    r'\b(?:act|part|movement|section|chapter|verse|chorus)\b',
    caseSensitive: false);
final _songSection = RegExp(
    r'^(?:intro(?:duction)?|outro|bridge|reprise|coda|finale|(?:guitar |drum |piano )?solo|'
    r'allegro|adagio|andante|largo|lento|moderato|scherzo|presto|vivace|rondo)\b',
    caseSensitive: false);
final _named = RegExp(r'[\p{L}\p{N}]', unicode: true);
final _partSeparator = RegExp(r'\s*[:(\[–—#-]');

bool _isTrackName(String title) =>
    _named.hasMatch(title) &&
    !_creditLink.hasMatch(title) &&
    !MediaTimestamp.clockLabel.hasMatch(title) &&
    !_section.hasMatch(title) &&
    !_songSection.hasMatch(title);

(String?, String)? _recordingCredit(String title) {
  final separator = _artistSeparator.firstMatch(title);
  final artist = separator == null
      ? null
      : title.substring(0, separator.start).replaceFirst(_listNumber, '');
  final song = separator == null ? title : title.substring(separator.end);
  if (artist != null && !_isTrackName(artist) || !_isTrackName(song)) {
    return null;
  }
  return (artist, song);
}

bool _creditedChapters(List<VideoChapter> chapters, Video video,
    {bool explicit = false}) {
  if (chapters.length < (explicit ? 2 : 3)) return false;
  final artists = <String>{};
  final titles = <(String?, String)>{};
  String? label(String? value) => value == null || value.length > 512
      ? null
      : MediaTimestamp.normalize(value).trim().toLowerCase();
  final uploader = label(video.author)?.replaceFirst(_topic, '');
  final artist = label(video.musicMetadata?.artist)?.replaceFirst(_topic, '');
  final work = label(video.musicMetadata?.title ?? video.title);
  bool partOfWork(String title) =>
      work != null &&
      work.isNotEmpty &&
      title.startsWith(work) &&
      _partSeparator.matchAsPrefix(title, work.length) != null;
  final duration = video.lengthSeconds;
  var previous = const Duration(microseconds: -1);
  for (final chapter in chapters.take(128)) {
    if (chapter.start <= previous ||
        duration != null && chapter.start.inSeconds >= duration) {
      continue;
    }
    final title = label(chapter.title);
    if (title == null) continue;
    previous = chapter.start;
    final credit = _recordingCredit(title);
    if (credit == null) continue;
    final (name, song) = credit;
    if (partOfWork(song) || partOfWork(title)) continue;
    if (explicit) {
      titles.add(credit);
      if (titles.length >= 2) return true;
      continue;
    }
    if (name == null) continue;
    artists.add(name);
    if (artists.length >= 3) return true;
    if (name == uploader || name == artist) {
      // Without a tracklist heading, require eight different song titles
      // credited to the actual artist before treating their album as a set.
      titles.add(credit);
      if (titles.length >= 8) return true;
    }
  }
  return false;
}

final _creditTimeLast = RegExp(r'^(.+?\s+[-–—]\s+.+?)\s+' '($_time)' r'$');

VideoChapter? _timedEntry(String line, {required bool explicit}) {
  if (line.length > 512) return null;
  final entry = line.trim().replaceFirst(_listNumber, '');
  final leading = MediaTimestamp.leadingLabelClock.firstMatch(entry);
  final match = leading ??
      (explicit
          ? _timeLast.firstMatch(entry) ?? _creditTimeLast.firstMatch(entry)
          : null);
  if (match == null) return null;
  final stamp = match[leading != null ? 1 : 2]!;
  final time = MediaTimestamp.plainClock.hasMatch(stamp)
      ? stamp
      : stamp.substring(1, stamp.length - 1);
  final start = MediaTimestamp.fromClock(time);
  if (start == null) return null;
  final title = leading == null ? match[1]! : entry.substring(leading.end);
  return title.isEmpty ? null : VideoChapter(title: title, start: start);
}

bool _timedTracklist(String text, Video video, {required bool explicit}) {
  final duration = video.lengthSeconds ?? 0;
  if (duration <= 0 || !_clockHint.hasMatch(text)) return false;
  final chapters = <VideoChapter>[];
  var separators = 0;
  for (final line in LineSplitter.split(text).take(128)) {
    // Some tracklists give each artist a link and a blank line beneath
    // their timestamp. Do not join separate paragraphs of commentary.
    if (chapters.isNotEmpty && separators < 2 && line.length <= 512) {
      final trimmed = line.trim();
      if (trimmed.isEmpty || _creditLink.hasMatch(trimmed)) {
        separators++;
        continue;
      }
    }
    separators = 0;
    final entry = _timedEntry(line, explicit: explicit);
    if (entry == null ||
        entry.start.inSeconds >= duration ||
        chapters.isNotEmpty && entry.start <= chapters.last.start) {
      // Do not join names from unrelated blocks of prose or restart inside
      // a malformed tracklist below an explicit heading.
      if (explicit) break;
      if (_creditedChapters(chapters, video)) return true;
      chapters.clear();
    } else {
      chapters.add(entry);
    }
  }
  return _creditedChapters(chapters, video, explicit: explicit);
}

bool _numberedTracklist(String entries) {
  final artists = <String>{};
  var next = 1;
  for (final line in LineSplitter.split(entries).take(128)) {
    if (line.length > 512 || _clockHint.hasMatch(line)) break;
    final match = _numbered.firstMatch(line.trim());
    if (match == null || int.parse(match[1]!) != next) break;
    final artist = _recordingCredit(match[2]!.toLowerCase())?.$1;
    if (artist == null) break;
    artists.add(artist);
    if (artists.length >= 3) return true;
    next++;
  }
  return false;
}

// Unnumbered titles carry less evidence than timestamps or artist credits.
// Only consider a whole, uninterrupted block directly after a list heading.
final _plainTrackTitle =
    RegExp(r"^[\p{L}\p{M}’'-]+(?:[ \t]+[\p{L}\p{M}’'-]+){0,5}$", unicode: true);

bool _plainTracklist(String entries) {
  final titles = <String>{};
  for (final line in LineSplitter.split(entries).take(128)) {
    final title = line.trim().toLowerCase();
    if (title.isEmpty) break;
    if (line.length > 100 ||
        !_plainTrackTitle.hasMatch(title) ||
        !_isTrackName(title) ||
        !titles.add(title)) {
      return false;
    }
  }
  return titles.length >= 12;
}

bool _listsMultipleTracks(Video video) {
  var raw = video.description ?? '';
  final markup = video.descriptionHtml;
  final title = video.title ?? '';
  late final bundle = title.length <= 1024 && _bundleSuffix.hasMatch(title);
  if (markup != null && markup.length <= 16384 && raw.length <= 8192) {
    raw = video.expandedChapterDescription((html) =>
            MediaTimestamp.possibleClock.hasMatch(html) ||
            _listHint.hasMatch(html) ||
            bundle) ??
        raw;
  }
  if (raw.isEmpty) return _creditedChapters(video.chapters, video);
  final description = MediaTimestamp.normalize(raw.length <= 8192
      ? raw
      : raw.substring(0, raw.lastIndexOf('\n', 8192) + 1));
  final duration = video.lengthSeconds ?? 0;
  final header = _tracklist.firstMatch(description) ??
      (bundle ? _bundleList.firstMatch(description) : null);
  final entries =
      header == null ? null : description.substring(header.end).trimLeft();
  if (_creditedChapters(video.chapters, video,
      explicit: entries == '' && description.length == raw.length)) {
    return true;
  }
  if (entries != null &&
      (_timedTracklist(entries, video, explicit: true) ||
          duration >= 20 * 60 && _plainTracklist(entries) ||
          (duration >= 20 * 60 || bundle) && _numberedTracklist(entries))) {
    return true;
  }
  return _timedTracklist(description, video, explicit: false);
}

/// Chart rows have titles and credits but no description or chapters.
bool hasGenreCollectionLabel(String name, String? artist, int? seconds) {
  if (name.length > 1024) {
    name = '${name.substring(0, 512)} … ${name.substring(name.length - 512)}';
  }
  if (artist != null && artist.length > 512) artist = null;
  final short = (seconds ?? 0) < 20 * 60;
  final title = (short ? name.replaceFirst(_mixSuffix, '') : name)
      .replaceAll(_dashes, ' ');
  if (_collection.hasMatch(title) ||
      // "2 Pieces of Me" may be a song. A bare count of pieces on a
      // short upload needs a label boundary or a chart-style prefix.
      _countedRecordings.allMatches(name).any((count) =>
          count.namedGroup('noun')!.toLowerCase() != 'pieces' ||
          count.namedGroup('modifier') != null ||
          !short ||
          _packagingEnd.matchAsPrefix(name, count.end) != null ||
          _topCount.hasMatch(name.substring(0, count.start))) ||
      _noiseLoop.hasMatch(title) ||
      _continuousChannel.hasMatch(title) && _channelLabel.hasMatch(title)) {
    return true;
  }
  if ((seconds ?? 0) >= 60 * 60 &&
      (_variousArtists.hasMatch(title) ||
          _variousArtists.hasMatch(artist ?? ''))) {
    return true;
  }
  if (short) return false;
  if (_completeRelease.allMatches(name.trim()).any(
          (match) => match.start == 0 || match.end == match.input.length) ||
      _countdown.hasMatch(title) ||
      _series.hasMatch(title) && _danceStyle.hasMatch(title)) {
    return true;
  }
  final listing = title.replaceAll(_singleMix, '');
  if (_collectionHint.hasMatch(listing)) return true;
  if (!_danceStyle.hasMatch(title)) return false;
  return _setHint.hasMatch(listing) ||
      listing == title && _mixChannel.hasMatch(artist ?? '');
}

bool isGenreRecordingCollection(Video video) =>
    hasGenreCollectionLabel(
        video.title ?? '', video.author, video.lengthSeconds) ||
    (video.lengthSeconds ?? 0) >= 60 * 60 &&
        _variousArtists.hasMatch(video.musicMetadata?.artist ?? '') ||
    _listsMultipleTracks(video);

bool isGenreRecording(Video video,
    {bool verifiedPublisher = false, bool trustedGenreList = false}) {
  if (!automaticMusicCandidate(video) ||
      (video.lengthSeconds ?? 0) <= 0 ||
      (video.title ?? '').trim().isEmpty ||
      isGenreRecordingCollection(video)) {
    return false;
  }
  final genre = video.genre?.trim().toLowerCase() ?? '';
  if (genre.isNotEmpty && genre != 'music') return false;
  if (trustedGenreList) return true;
  final music = video.musicMetadata;
  if (music != null &&
      music.title.trim().isNotEmpty &&
      music.artist.trim().isNotEmpty &&
      (music.isArtTrack || music.artistCredits.isNotEmpty)) {
    return true;
  }
  return video.isStockArtTrack ||
      discoverySourcePriority(video,
              verifiedPublishers: {if (verifiedPublisher) video.videoId}) >
          0;
}
