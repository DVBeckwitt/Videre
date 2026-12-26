import '../../videos/models/video.dart';
import '../../videos/models/video_chapter.dart';
import 'music_discovery_sources.dart';
import 'music_video_match.dart';

final _dashes = RegExp(r'\s*[-‐‑‒–—]+\s*');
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
    r'\d+\s*(?:hours?|hrs?) of|top \d+ countdown)\b',
    caseSensitive: false);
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
final _countedRecordings = RegExp(
    r'\b(?:[2-9]|[1-9]\d{1,3})\s+(?:[\p{L}-]+\s+){0,4}'
    r'(?:songs|tracks|hits|pieces|recordings|anthems)\b',
    unicode: true,
    caseSensitive: false);
final _variousArtists = RegExp(r'\bvarious artists\b', caseSensitive: false);
final _singleMix = RegExp(
    r'\b(?:original|extended|club|radio|dub|vocal|instrumental|alternate) mix\b|'
    r'[\[(][^()\[\]]{1,80}\bmix[\])]',
    caseSensitive: false);
final _tracklist = RegExp(r'^\s*(?:track\s*list(?:ing)?|set\s*list)\s*:?\s*$',
    multiLine: true, caseSensitive: false);
final _artistSeparator = RegExp(r'\s+[-–—]\s+');
final _section = RegExp(
    r'^(?:[ivxlcdm]+\.?|\d+[.)]?)$|\b(?:act|part|movement|section|chapter|verse|chorus)\b',
    caseSensitive: false);

bool _listsMultipleTracks(Video video) {
  final description = video.description ?? '';
  final explicitTracklist = _tracklist.hasMatch(description);
  final minimumChapters = explicitTracklist ? 2 : 3;
  if (video.chapters.length < minimumChapters && !description.contains(':')) {
    return false;
  }
  final chapters = video.chapters.length >= minimumChapters
      ? video.chapters
      : VideoChapter.fromDescription(
          description, Duration(seconds: video.lengthSeconds ?? 0));
  if (chapters.length < minimumChapters) return false;
  if (explicitTracklist) return true;
  final artists = <String>{};
  for (final chapter in chapters) {
    final separator = _artistSeparator.firstMatch(chapter.title);
    if (separator == null) continue;
    final name =
        chapter.title.substring(0, separator.start).trim().toLowerCase();
    if (_section.hasMatch(name)) continue;
    artists.add(name);
    if (artists.length >= 3) return true;
  }
  return false;
}

/// Chart rows have titles and credits but no description or chapters.
bool hasGenreCollectionLabel(String name, String? artist, int? seconds) {
  final title = name.replaceAll(_dashes, ' ');
  if (_collection.hasMatch(title) ||
      _countedRecordings.hasMatch(title) ||
      _noiseLoop.hasMatch(title) ||
      _continuousChannel.hasMatch(title) && _channelLabel.hasMatch(title)) {
    return true;
  }
  if ((seconds ?? 0) >= 60 * 60 &&
      (_variousArtists.hasMatch(title) ||
          _variousArtists.hasMatch(artist ?? ''))) {
    return true;
  }
  if ((seconds ?? 0) < 20 * 60) return false;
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
