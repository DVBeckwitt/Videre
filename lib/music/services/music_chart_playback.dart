import 'package:unorm_dart/unorm_dart.dart' as unicode;

import '../../recommendations/recommendation_service.dart';
import '../../utils/interfaces/db.dart';
import '../../videos/models/video.dart';
import '../models/music_track.dart';
import '../models/ranked_music_chart.dart';
import 'music_catalog_service.dart';
import 'music_recommendation_playability.dart';
import 'music_video_match.dart';

final _spaces = RegExp(r'\s+');
final _uploadSuffix = RegExp(
    r'\s*[\[(]\s*(?:official (?:music )?(?:video|audio)|(?:official )?lyric video|official visuali[sz]er|music video)\s*[\])]\s*$',
    caseSensitive: false);
final _artistSeparator = RegExp(r'\s+[-–—]\s+');
final _topic = RegExp(r'\s+[-–—]\s+Topic$', caseSensitive: false);
final _vevo = RegExp(r'vevo$', caseSensitive: false);
final _officialAudio = RegExp(r'\bofficial audio\b', caseSensitive: false);
final _terminalPunctuation = RegExp(r'[.!]+$');
final _edition = RegExp(
    r'\b(?:live|remix|remaster(?:ed)?|instrumental|karaoke|acoustic|re-?recorded|sped up|slowed|radio edit|single version)\b',
    caseSensitive: false);

String _label(String text) => unicode.nfc(
    text.trim().replaceAll(_spaces, ' ').replaceAll('’', "'").toLowerCase());

String _uploaderKey(String text) => _label(text
        .trim()
        .replaceFirst(_topic, '')
        .replaceFirst(_vevo, '')
        .trim()
        .replaceFirst(_terminalPunctuation, ''))
    .replaceAll(_spaces, '');

String _title(String text) => text.replaceFirst(_uploadSuffix, '').trim();

/// Stock chart videos may include an artist credit before an upload label.
/// Keep the row's title and uploader unchanged. Only use the alias when the
/// prefix is corroborated by the uploader or by explicit video packaging.
(String, String) stockChartRecordingIdentity(MusicChartEntry entry) {
  final artist = entry.artist.replaceFirst(_topic, '').trim();
  final title = _title(entry.title);
  final separator = _artistSeparator.firstMatch(title);
  if (separator != null) {
    final prefix = title.substring(0, separator.start).trim();
    final recording = title.substring(separator.end).trim();
    if (prefix.isNotEmpty &&
        recording.isNotEmpty &&
        (_uploaderKey(prefix) == _uploaderKey(artist) ||
            _uploadSuffix.hasMatch(entry.title))) {
      return (recording, prefix);
    }
  }
  return (title, artist);
}

String musicChartCatalogQuery(MusicChartEntry entry) =>
    '${entry.title} ${entry.artist}'.trim();

bool _sameCredits(List<String> artists, String expected) {
  final credit = _label(expected);
  return const [', ', ' & ', ' and ', ' x ']
      .any((separator) => _label(artists.join(separator)) == credit);
}

bool _plausibleRecording(MusicTrack track, MusicChartEntry entry) {
  final uploader = track.uploaderName ?? track.artists.singleOrNull ?? '';
  final (title, _) = stockChartRecordingIdentity(
      MusicChartEntry(title: track.title, artist: uploader, rank: entry.rank));
  return _label(title) == _label(_title(entry.title));
}

bool _matchesRecording(MusicTrack track, MusicChartEntry entry) {
  final uploader = track.uploaderName ?? track.artists.singleOrNull ?? '';
  final upload =
      MusicChartEntry(title: track.title, artist: uploader, rank: entry.rank);
  final (title, prefix) = stockChartRecordingIdentity(upload);
  final duration = track.durationSeconds;
  final expectedDuration = entry.durationSeconds;
  final durationMatches = duration != null &&
      expectedDuration != null &&
      (duration - expectedDuration).abs() <= 3;
  if (_label(title) != _label(_title(entry.title)) ||
      (duration != null && expectedDuration != null && !durationMatches)) {
    return false;
  }
  final album = track.albumTitle;
  final expectedAlbum = entry.album;
  if (expectedAlbum != null &&
      album != null &&
      _label(album) != _label(expectedAlbum) &&
      (!durationMatches ||
          _edition.hasMatch(album) ||
          _edition.hasMatch(expectedAlbum))) {
    return false;
  }

  if (track.isArtTrack) {
    return _sameCredits(track.artists, entry.artist);
  }
  // A verified uploader can establish the artist on instances that omit
  // the Music category. Video editions still need corroborating duration.
  final artist = _uploaderKey(entry.artist);
  final audio =
      _topic.hasMatch(uploader) || _officialAudio.hasMatch(track.title);
  return track.verifiedRecordingPublisher &&
      artist.isNotEmpty &&
      _uploaderKey(uploader) == artist &&
      _uploaderKey(prefix) == artist &&
      (audio || durationMatches && _uploadSuffix.hasMatch(track.title));
}

bool _sameChartRelease(MusicTrack first, MusicTrack second) {
  if (first.videoId == second.videoId) return true;
  final firstDuration = first.durationSeconds;
  final secondDuration = second.durationSeconds;
  if (firstDuration == null ||
      secondDuration == null ||
      (firstDuration - secondDuration).abs() > 3) {
    return false;
  }
  final firstRelease = first.albumPlaylistId;
  final secondRelease = second.albumPlaylistId;
  if (firstRelease != null && secondRelease != null) {
    return firstRelease == secondRelease;
  }

  // A distributor's Art Track tags can identify one release even when the
  // instance has no album ID. An ordinary uploader/title cannot supply that
  // proof on its own.
  final firstAlbum = _label(first.albumTitle ?? '');
  final secondAlbum = _label(second.albumTitle ?? '');
  return first.isArtTrack &&
      second.isArtTrack &&
      firstAlbum.isNotEmpty &&
      firstAlbum == secondAlbum;
}

/// Resolve a compatible and playable recording on the selected Music
/// instance. If distinct copies cannot be tied to one release, leave that
/// choice in the catalog rather than resolving it by reachability alone.
Future<Video?> resolveRankedMusicChartEntry(MusicChartEntry entry,
    {required IDbClient database,
    required String profileId,
    required MusicCatalogService catalog,
    required bool Function() isCurrent}) async {
  bool current() => isCurrent() && database.profileId == profileId;
  if (!current()) return null;
  final recommendations = RecommendationService.forProfile(database, profileId);
  final playability =
      MusicRecommendationPlayability.forProfile(database, profileId);
  final query = musicChartCatalogQuery(entry);
  final attempted = <String>{};
  MusicTrack? release;
  // A failed copy can lead to the same release via a more specific search.
  // Keep the audio work bounded across both existing queries.
  const maximumCopies = 4;
  for (final search in [query, '$query Topic']) {
    if (!current() || attempted.length >= maximumCopies) return null;
    final List<MusicTrack> tracks;
    try {
      tracks = await catalog.searchChartRecordingCandidates(search, current,
          isPlausible: (track) => _plausibleRecording(track, entry));
    } on MusicChartRecordingAmbiguous {
      return null;
    }
    if (!current()) return null;
    final matches = [
      for (final track in recommendations.eligibleMusic(tracks))
        if (_matchesRecording(track, entry) &&
            musicVideoAllowed(track.toVideo()))
          track,
    ];
    if (matches.isEmpty) continue;

    final expectedAlbum = entry.album;
    final albumMatches = expectedAlbum == null
        ? const <MusicTrack>[]
        : matches
            .where((track) =>
                _label(track.albumTitle ?? '') == _label(expectedAlbum))
            .toList();
    final preferred = albumMatches.isEmpty ? matches : albumMatches;
    final prior = release;
    final copies = prior == null
        ? preferred
        : preferred.where((track) => _sameChartRelease(prior, track)).toList();
    if (copies.isEmpty) continue;
    final first = copies.firstWhere((track) => track.albumPlaylistId != null,
        orElse: () => copies.first);
    if (copies.any((track) => !_sameChartRelease(first, track))) return null;
    if (release?.albumPlaylistId == null) release = first;

    final candidates = [
      for (final track in copies)
        if (attempted.length < maximumCopies && attempted.add(track.videoId))
          track,
    ];
    if (candidates.isEmpty) continue;
    final verified = await playability.filter(candidates,
        toVideo: (track) => track.toVideo(), isCurrent: current);
    if (!current()) return null;
    if (verified.firstOrNull case final track?) return track.toVideo();
  }
  return null;
}
