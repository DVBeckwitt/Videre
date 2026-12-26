import '../../videos/models/video.dart';
import 'music_discovery_sources.dart';
import 'music_video_match.dart';

final _collection = RegExp(
    r'\b(?:full album|album (?:stream|mix)|continuous mix|non[- ]?stop mix|'
    r'dj (?:set|mix)|megamix|compilation|full concert|full set)\b',
    caseSensitive: false);
final _collectionHint = RegExp(
    r'\b(?:mix|mixtape|playlist|best of|greatest hits|study music|sleep music)\b',
    caseSensitive: false);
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
final _tracklist = RegExp(r'^\s*(?:track\s*list(?:ing)?|timestamps)\s*:?\s*$',
    multiLine: true, caseSensitive: false);
final _timestamp =
    RegExp(r'^\s*\d{1,2}:\d{2}(?::\d{2})?\s+\S', multiLine: true);

bool isGenreRecordingCollection(Video video) {
  final title = video.title ?? '';
  if (_collection.hasMatch(title) || _countedRecordings.hasMatch(title)) {
    return true;
  }
  if ((video.lengthSeconds ?? 0) >= 60 * 60 &&
      [title, video.author ?? '', video.musicMetadata?.artist ?? '']
          .any(_variousArtists.hasMatch)) {
    return true;
  }
  final description = video.description ?? '';
  if (_tracklist.hasMatch(description) &&
      _timestamp.allMatches(description).take(3).length == 3) {
    return true;
  }
  return (video.lengthSeconds ?? 0) >= 20 * 60 &&
      _collectionHint.hasMatch(title.replaceAll(_singleMix, ''));
}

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
