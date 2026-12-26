import 'package:unorm_dart/unorm_dart.dart' as unicode;

import '../models/music_track.dart';

final _spaces = RegExp(r'\s+');
final _uploadSuffix = RegExp(
    r'(?:\s*[\[(]\s*(?:official (?:music )?(?:video|audio)|(?:official )?lyric video|official visuali[sz]er|music video)\s*[\])]|'
    r'\s+[-–—|]\s+official (?:audio|(?:music )?video))\s*$',
    caseSensitive: false);
final _artistSeparator = RegExp(r'\s+[-–—]\s+');
final _topic = RegExp(r'\s+[-–—]\s+Topic$', caseSensitive: false);
final _vevo = RegExp(r'vevo$', caseSensitive: false);
final _officialAudio = RegExp(r'\bofficial audio\b', caseSensitive: false);
final _terminalPunctuation = RegExp(r'[.!]+$');
final _editionSuffix = RegExp(
    r'\s*(?:[-\u2013\u2014]\s*|[\[(])(?:live|remix|remaster(?:ed)?|cover|instrumental|karaoke|acoustic|re-?recorded|sped up|slowed|radio edit|single version)\b.*$',
    caseSensitive: false);
// Only a mastering credit, with an optional year. A performance qualifier
// such as live, remix or re-recorded cannot be hidden in this suffix.
final _studioRemasterSuffix = RegExp(
    r'\s*(?:[\[(]\s*|[-\u2013\u2014]\s+)(?:\d{4}\s+)?remaster(?:ed)?(?:\s+\d{4})?\s*[\])]?$',
    caseSensitive: false);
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

/// Stock music videos may include an artist credit before an upload label.
/// Keep the row's title and uploader unchanged. Only use the alias when the
/// prefix is corroborated by the uploader or by explicit video packaging.
(String, String) musicRecordingIdentity(
    String sourceTitle, String sourceArtist) {
  final artist = sourceArtist.replaceFirst(_topic, '').trim();
  final title = _title(sourceTitle);
  final separator = _artistSeparator.firstMatch(title);
  if (separator != null) {
    final prefix = title.substring(0, separator.start).trim();
    final recording = title.substring(separator.end).trim();
    if (prefix.isNotEmpty &&
        recording.isNotEmpty &&
        (_uploaderKey(prefix) == _uploaderKey(artist) ||
            _uploadSuffix.hasMatch(sourceTitle))) {
      return (recording, prefix);
    }
  }
  return (title, artist);
}

bool _sameCredits(List<String> artists, String expected) {
  final credit = _label(expected);
  if (const [', ', ' & ', ' and ', ' x ']
      .any((separator) => _label(artists.join(separator)) == credit)) {
    return true;
  }
  // Chart labels often use a conjunction only before the final artist.
  // Render the ordered credits, never split punctuation within a band name.
  if (artists.length < 3) return false;
  final first = artists.take(artists.length - 1).join(', ');
  return const [' & ', ' and ', ', & ', ', and ']
      .any((separator) => _label('$first$separator${artists.last}') == credit);
}

String musicRecordingLabel(String value) => _label(value);

bool plausibleMusicRecordingTitle(MusicTrack track, String expected) {
  final uploader = track.uploaderName ?? track.artists.singleOrNull ?? '';
  final (title, _) = musicRecordingIdentity(track.title, uploader);
  return _label(title) == _label(_title(expected));
}

/// Spend the first detail requests on likely artist releases. The same
/// listing is reconsidered with other publishers and editions on fallback.
bool likelyChartRelease(MusicTrack track, String artist, int? durationSeconds) {
  final duration = track.durationSeconds;
  if (durationSeconds != null &&
      duration != null &&
      (duration - durationSeconds).abs() > 3) {
    return false;
  }
  if (track.isArtTrack) return _sameCredits(track.artists, artist);
  final uploader = track.uploaderName ?? track.artists.singleOrNull ?? '';
  if (_uploaderKey(uploader) != _uploaderKey(artist)) return false;
  // Without a chart duration an official video cannot establish the
  // requested audio edition. A bare artist listing can resolve to a Topic
  // recording even when the search row doesn't mention Topic.
  return durationSeconds != null ||
      !_uploadSuffix.hasMatch(track.title) ||
      _officialAudio.hasMatch(track.title) ||
      _topic.hasMatch(uploader);
}

/// Include a clearly labeled edition in review without accepting it as the
/// requested recording.
bool plausibleMusicRecordingAlternate(MusicTrack track, String expected) {
  final uploader = track.uploaderName ?? track.artists.singleOrNull ?? '';
  final (title, _) = musicRecordingIdentity(track.title, uploader);
  String baseTitle(String value) =>
      _label(value.replaceFirst(_editionSuffix, ''));
  return baseTitle(title) == baseTitle(_title(expected));
}

bool matchesMusicRecording(
  MusicTrack track, {
  required String title,
  required String artist,
  String? album,
  int? durationSeconds,
  bool requireAlbumEditionProof = false,
}) {
  final uploader = track.uploaderName ?? track.artists.singleOrNull ?? '';
  final (uploadTitle, prefix) = musicRecordingIdentity(track.title, uploader);
  final duration = track.durationSeconds;
  final expectedDuration = durationSeconds;
  final durationMatches = duration != null &&
      expectedDuration != null &&
      (duration - expectedDuration).abs() <= 3;
  if (_label(uploadTitle) != _label(_title(title)) ||
      (duration != null && expectedDuration != null && !durationMatches)) {
    return false;
  }
  final expectedAlbum = album;
  final uploadAlbum = track.albumTitle;
  if (requireAlbumEditionProof &&
      expectedAlbum == null &&
      uploadAlbum != null &&
      _edition.hasMatch(uploadAlbum) &&
      !_edition.hasMatch(title)) {
    return false;
  }
  if (requireAlbumEditionProof &&
      expectedAlbum != null &&
      _edition.hasMatch(expectedAlbum) &&
      !_edition.hasMatch(title) &&
      (uploadAlbum == null || _label(uploadAlbum) != _label(expectedAlbum))) {
    return false;
  }
  if (expectedAlbum != null &&
      uploadAlbum != null &&
      _label(uploadAlbum) != _label(expectedAlbum) &&
      (!durationMatches ||
          _edition.hasMatch(uploadAlbum) ||
          _edition.hasMatch(expectedAlbum))) {
    return false;
  }

  if (track.isArtTrack) {
    return _sameCredits(track.artists, artist);
  }
  // A verified uploader can establish the artist on instances that omit
  // the Music category. Video editions still need corroborating duration.
  final artistKey = _uploaderKey(artist);
  final audio =
      _topic.hasMatch(uploader) || _officialAudio.hasMatch(track.title);
  return track.verifiedRecordingPublisher &&
      artistKey.isNotEmpty &&
      _uploaderKey(uploader) == artistKey &&
      _uploaderKey(prefix) == artistKey &&
      (audio || durationMatches && _uploadSuffix.hasMatch(track.title));
}

/// An unspecified chart edition may use a corroborated studio remaster of
/// the same performance. This is narrower than generic version recovery.
bool matchesUnspecifiedChartStudioRemaster(
  MusicTrack track, {
  required String title,
  required String artist,
  String? album,
  int? durationSeconds,
}) {
  final expectedTitle = _title(title);
  final uploader = track.uploaderName ?? track.artists.singleOrNull ?? '';
  final (uploadTitle, prefix) = musicRecordingIdentity(track.title, uploader);
  final remasteredTitle = uploadTitle.replaceFirst(_studioRemasterSuffix, '');
  if (remasteredTitle == uploadTitle ||
      _edition.hasMatch(expectedTitle) ||
      _label(remasteredTitle) != _label(expectedTitle)) {
    return false;
  }
  final uploadDuration = track.durationSeconds;
  if (durationSeconds != null &&
      uploadDuration != null &&
      (durationSeconds - uploadDuration).abs() > 3) {
    return false;
  }

  final expectedAlbum = album?.trim() ?? '';
  final uploadAlbum = track.albumTitle?.trim() ?? '';
  final baseAlbum = uploadAlbum.replaceFirst(_studioRemasterSuffix, '');
  if (_edition.hasMatch(expectedAlbum) ||
      _edition.hasMatch(baseAlbum) ||
      (expectedAlbum.isNotEmpty &&
          uploadAlbum.isNotEmpty &&
          _label(baseAlbum) != _label(expectedAlbum))) {
    return false;
  }

  if (track.isArtTrack) return _sameCredits(track.artists, artist);
  final artistKey = _uploaderKey(artist);
  return track.verifiedRecordingPublisher &&
      artistKey.isNotEmpty &&
      _uploaderKey(uploader) == artistKey &&
      _uploaderKey(prefix) == artistKey &&
      _sameCredits(track.artists, artist) &&
      (_topic.hasMatch(uploader) || _officialAudio.hasMatch(track.title));
}

bool sameMusicRecordingRelease(MusicTrack first, MusicTrack second) {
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
