import '../../videos/models/video.dart';
import '../models/music_artist.dart';
import 'music_recording_matcher.dart';
import 'music_video_match.dart';

final _topic = RegExp(r'\s+[-–—]\s+topic$', caseSensitive: false);
final _audio = RegExp(r'\bofficial audio\b', caseSensitive: false);
final _channelSuffix = RegExp(r'(?:vevo| and \d+ more)$', caseSensitive: false);
final _extraArtists = RegExp(r' and \d+ more$', caseSensitive: false);
final _packaging = RegExp(
    r'\s*[\[(]\s*(?:official (?:music )?(?:audio|video)|music video)\s*[\])](?=\s*(?:$|(?:ft|feat)\.?\s))',
    caseSensitive: false);
final _edition = RegExp(
    r'\b(?:clean|explicit|live|cover|remix|remaster(?:ed)?|deluxe|radio edit|instrumental|acoustic|karaoke|re-?recorded|single version|sped up|slowed)\b',
    caseSensitive: false);

String _artistLabel(String text) => musicRecordingLabel(
    text.trim().replaceFirst(_topic, '').replaceFirst(_channelSuffix, ''));

String _artistKey(String text) => _artistLabel(text).replaceAll(' ', '');

/// The set contains video IDs with a verified publisher in this live response.
/// A title or a channel ending in "Topic" alone establishes no such authority.
int discoverySourcePriority(Video video,
    {required Set<String> verifiedPublishers}) {
  final uploader = musicUploaderChannelId(video.authorId, video.authorUrl);
  final name = video.author?.trim() ?? '';
  if (uploader == null || name.isEmpty) return 0;
  final music = video.musicMetadata;
  if (music?.isArtTrack == true || video.isStockArtTrack) {
    final credits = music?.artistCredits.isNotEmpty == true
        ? music!.artistCredits
        : video.stockArtTrackCredits;
    final credited = credits.any((credit) =>
        credit.id == uploader && _artistKey(credit.name) == _artistKey(name));
    if (credited ||
        (credits.isEmpty &&
            music?.isArtTrack == true &&
            _artistKey(music!.artist) == _artistKey(name))) {
      return 4;
    }
  }
  if (!verifiedPublishers.contains(video.videoId)) return 0;
  if (_topic.hasMatch(name)) return 3;
  if (_audio.hasMatch(video.title ?? '')) return 2;
  return hasMusicVideoLabel(video) ? 1 : 0;
}

bool _matchesArtist(Video video, String requested) {
  final music = video.musicMetadata;
  if (music?.artistCredits.isNotEmpty == true) {
    return music!.artistCredits
        .any((credit) => _artistKey(credit.name) == requested);
  }
  final credits = video.stockArtTrackCredits;
  if (credits.isNotEmpty) {
    return credits.any((credit) => _artistKey(credit.name) == requested);
  }
  return _artistKey(music?.artist ?? video.author ?? '') == requested;
}

/// Keep a saved artist ahead of other performers and preserve provider order
/// within each tier. Lower choices remain available for fallback.
List<Video> rankDiscoverySources(Iterable<Video> candidates,
    {required Set<String> verifiedPublishers, String artist = ''}) {
  final requested = _artistKey(artist);
  final matches = List.generate(5, (_) => <Video>[]);
  final others = List.generate(5, (_) => <Video>[]);
  for (final video in candidates) {
    final tiers = requested.isEmpty || _matchesArtist(video, requested)
        ? matches
        : others;
    final priority =
        discoverySourcePriority(video, verifiedPublishers: verifiedPublishers);
    tiers[priority].add(video);
  }
  return [
    for (final tier in matches.reversed) ...tier,
    for (final tier in others.reversed) ...tier,
  ];
}

typedef DiscoveryRecordingIdentity = ({
  String artist,
  String channel,
  String title,
  String album
});

/// Identity for grouping possible duplicates before checking the source,
/// duration and edition with [sameDiscoveryRecording].
DiscoveryRecordingIdentity? discoveryRecordingIdentity(Video video) {
  final music = video.musicMetadata;
  final uploader = musicUploaderChannelId(video.authorId, video.authorUrl);
  final author = video.author?.trim() ?? '';
  final title = video.title?.trim() ?? '';
  if (uploader == null || author.isEmpty || title.isEmpty) return null;
  final credits = music?.artistCredits.isNotEmpty == true
      ? music!.artistCredits
      : video.stockArtTrackCredits;
  // Without a complete credit match, keep collaborations separate.
  if (credits.length > 1) return null;
  final credit = credits.singleOrNull;
  final artist = _artistKey(credit?.name ?? music?.artist ?? author);
  if (artist.isEmpty ||
      artist != _artistKey(author) ||
      (music != null && artist != _artistKey(music.artist))) {
    return null;
  }
  (String, String)? track(String label) {
    final (song, performer) = musicRecordingIdentity(
        label.replaceFirst(_packaging, ''),
        author.replaceFirst(_extraArtists, ''));
    if (_artistKey(performer) != artist || song.isEmpty) return null;
    return (musicRecordingLabel(song), _artistLabel(performer));
  }

  final song = track(title);
  if (song == null || (music != null && track(music.title)?.$1 != song.$1)) {
    return null;
  }
  final performer = song.$2;
  if ([
    if (music != null) music.artist,
    if (credit != null) credit.name,
  ].any((name) =>
      musicRecordingLabel(name) != musicRecordingLabel(author) &&
      _artistLabel(name) != performer)) {
    return null;
  }
  return (
    artist: performer,
    channel: credit?.inferredFromUploader == true
        ? uploader
        : musicUploaderChannelId(credit?.id, null) ?? uploader,
    title: song.$1,
    album: musicRecordingLabel(music?.album ?? video.stockArtTrackAlbum ?? '')
  );
}

/// Only merge a known edition. A labeled video may contain a short intro or
/// outro, while two audio uploads retain the stricter duration tolerance.
bool sameDiscoveryRecording(Video first, Video second,
    {required Set<String> verifiedPublishers}) {
  if (first.videoId == second.videoId) return first.videoId.isNotEmpty;
  final left = first.lengthSeconds;
  final right = second.lengthSeconds;
  if (left == null || right == null || left <= 0 || right <= 0) return false;
  final a =
      discoverySourcePriority(first, verifiedPublishers: verifiedPublishers);
  final b =
      discoverySourcePriority(second, verifiedPublishers: verifiedPublishers);
  if (a == 0 || b == 0) return false;
  final difference = (left - right).abs();
  if (difference > 2) {
    final longer = left > right ? first : second;
    if (difference > 8 ||
        (left > right ? a : b) != 1 ||
        (left > right ? b : a) <= 1 ||
        !hasMusicVideoLabel(longer, allowPublisherName: false)) {
      return false;
    }
  }
  final x = discoveryRecordingIdentity(first);
  final y = discoveryRecordingIdentity(second);
  if (x == null ||
      y == null ||
      x.artist != y.artist ||
      x.title != y.title ||
      x.channel != y.channel) {
    return false;
  }
  final firstRelease = first.musicMetadata?.albumPlaylistId;
  final secondRelease = second.musicMetadata?.albumPlaylistId;
  if (firstRelease != null &&
      secondRelease != null &&
      firstRelease != secondRelease) {
    return false;
  }
  if (x.album == y.album) return true;
  return (x.album.isEmpty || y.album.isEmpty) &&
      !_edition.hasMatch(x.album) &&
      !_edition.hasMatch(y.album);
}
