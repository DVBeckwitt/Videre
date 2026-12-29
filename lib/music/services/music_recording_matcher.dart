import 'dart:math' as math;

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
final _chartAudioLabel = RegExp(
    r'[\[(]\s*(?:audio|(?:official )?lyrics?(?: video)?)\s*[\])]\s*$',
    caseSensitive: false);
final _soundtrackLabel = RegExp(r'\s+\(from [^()]+\)$', caseSensitive: false);
final _terminalPunctuation = RegExp(r'[.!]+$');
final _editionSuffix = RegExp(r'\s*(?:[-–—]\s*|[\[(])' + _qualifier + r'\b.*$',
    caseSensitive: false);
// Only a mastering credit, with an optional year. A performance qualifier
// such as live, remix or re-recorded cannot be hidden in this suffix.
final _studioRemasterSuffix = RegExp(
    r'\s*(?:[\[(]\s*|[-\u2013\u2014]\s+)(?:\d{4}\s+)?remaster(?:ed)?(?:\s+\d{4})?\s*[\])]?$',
    caseSensitive: false);
const _qualifier =
    r'(?:live|remix|(?:\d{4} )?remaster(?:ed)?|instrumental|karaoke|acoustic|unplugged|re-?recorded|sped up|slowed|radio edit|single version|clean|explicit|cover)';
final _editionEnd = RegExp('(?:\\s+[-–—]\\s+($_qualifier\\b[^()\\[\\]]*)|'
    '\\s*\\(($_qualifier\\b[^()]*)\\)|\\s*\\[($_qualifier\\b[^\\[\\]]*)\\])\$');
// These labels describe a whole release. Require the complete label so that
// words in ordinary album names never establish a different performance.
const _albumOnly = r'(?:instrumentals|remixes|demos?|en vivo|ライブ盤)';
const _remixerWord = r"[\p{L}\p{N}][\p{L}\p{M}\p{N}'.-]*";
const _namedRemix = '$_remixerWord(?:(?: | ?& ?)$_remixerWord)* remix';
RegExp _delimitedEdition(String edition) => RegExp(
    '(?:\\s+[-–—]\\s+($edition)|\\s*\\(($edition)\\)|\\s*\\[($edition)\\])\$',
    unicode: true);
final _albumEnd = _delimitedEdition(_albumOnly);
final _namedRemixEnd = _delimitedEdition(_namedRemix);
final _namedRemixLabel = RegExp('^$_namedRemix\$', unicode: true);
final _fullwidthAlbumEnd = RegExp(r'\s*(?:（([^（）]+)）|［([^［］]+)］)$');
final _albumEdition = RegExp('^(?:mtv unplugged\\b|$_albumOnly\$|'
    r'(?:live|remaster(?:ed)?) \d{4}$|'
    '($_qualifier)(?:\$| (?:album|record|version|edition)\$| (?:at|from|in) .+))');
final _deluxeEdition = RegExp(
    r'\s*(?:\(deluxe edition\)|\[deluxe edition\]|（deluxe edition）|［deluxe edition］)$');

RegExpMatch? _remixSuffix(String label) {
  if (!label.endsWith(' remix)') &&
      !label.endsWith(' remix]') &&
      !label.endsWith(' remix')) {
    return null;
  }
  final match = _namedRemixEnd.firstMatch(label);
  return match?.start == 0 ? null : match;
}

bool _albumQualifier(String edition) =>
    _albumEdition.hasMatch(edition) ||
    edition.endsWith(' remix') && _namedRemixLabel.hasMatch(edition);

({String base, String edition})? _titledEdition(String label,
    {bool album = false}) {
  final suffix = _editionEnd.firstMatch(label) ??
      _remixSuffix(label) ??
      (album ? _albumEnd.firstMatch(label) : null);
  final match = suffix ??
      (album && (label.endsWith('）') || label.endsWith('］'))
          ? _fullwidthAlbumEnd.firstMatch(label)
          : null);
  if (match == null || match.start == 0) return null;
  final edition = (match[1] ?? match[2] ?? match[3]!).trim();
  if (suffix == null && !_albumQualifier(edition)) return null;
  return (base: label.substring(0, match.start).trimRight(), edition: edition);
}

String? _releaseEdition(String album) {
  final release = album.replaceFirst(_deluxeEdition, '');
  final edition = _titledEdition(release, album: true)?.edition;
  if (edition != null && (release == album || _albumQualifier(edition))) {
    return edition;
  }
  return _albumEdition.hasMatch(release) ? release : null;
}

String _label(String text) => unicode.nfc(
    text.trim().replaceAll(_spaces, ' ').replaceAll('’', "'").toLowerCase());

String _uploaderKey(String text) => _label(text
    .trim()
    .replaceFirst(_topic, '')
    .replaceFirst(_vevo, '')
    .trim()
    .replaceFirst(_terminalPunctuation, ''));

bool _matchesUploader(String uploader, String artist, String prefix) {
  final key = _uploaderKey(artist);
  if (key.isEmpty || _uploaderKey(prefix) != key) return false;
  final channel = _uploaderKey(uploader);
  return channel == key ||
      (_vevo.hasMatch(uploader.trim()) && channel == key.replaceAll(' ', ''));
}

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
        (_matchesUploader(artist, prefix, prefix) ||
            _uploadSuffix.hasMatch(sourceTitle))) {
      return (recording, prefix);
    }
  }
  return (title, artist);
}

const _creditSeparators = [', ', ' & ', ' and ', ' x '];
const _featureSeparators = [' feat. ', ' featuring '];

bool _sameCredits(List<String> artists, String expected) {
  final credit = _label(expected);
  if (_creditSeparators
      .any((separator) => _label(artists.join(separator)) == credit)) {
    return true;
  }
  if (artists.length >= 2) {
    final guests = artists.skip(1).join(', ');
    if (_featureSeparators
        .any((marker) => _label('${artists.first}$marker$guests') == credit)) {
      return true;
    }
  }
  // Chart labels often use a conjunction only before the final artist.
  // Render the ordered credits, never split punctuation within a band name.
  if (artists.length < 3) return false;
  final first = artists.take(artists.length - 1).join(', ');
  return const [' & ', ' and ', ', & ', ', and ']
      .any((separator) => _label('$first$separator${artists.last}') == credit);
}

String musicRecordingLabel(String value) => _label(value);

bool hasChartAudioLabel(String title) => _chartAudioLabel.hasMatch(title);

bool matchesMusicArtistUploader(String uploader, String artist) =>
    _matchesUploader(uploader, artist, artist);

/// Publisher uploads can be offered for review without establishing that
/// they are the chart edition. Require the full credited title on the upload.
bool isCreditedChartAlternative(
    MusicTrack track, String title, String artist, int? durationSeconds,
    {required bool fullMetadata}) {
  if (track.isArtTrack) return false;
  final label = _label(track.title);
  final prefix = _artistSeparator.firstMatch(label);
  final credit = _label(artist);
  if (prefix == null || label.substring(0, prefix.start) != credit) {
    return false;
  }
  final song = label.substring(prefix.end);
  final expected = _label(title);
  if (_soundtrackLabel.hasMatch(song) &&
      song.replaceFirst(_soundtrackLabel, '') == expected) {
    final publisher = track.uploaderName ?? '';
    final uploader = _uploaderKey(publisher);
    return _matchesUploader(publisher, artist, credit) ||
        uploader.endsWith(' and $credit') ||
        uploader.endsWith(' & $credit');
  }
  final length = track.durationSeconds;
  return (!fullMetadata || track.verifiedRecordingPublisher) &&
      durationSeconds != null &&
      length != null &&
      (length - durationSeconds).abs() <= 3 &&
      hasChartAudioLabel(song) &&
      song.replaceFirst(_chartAudioLabel, '').trimRight() == expected;
}

String chartUploadTitleLabel(String title) =>
    _label(title.replaceFirst(_chartAudioLabel, ''));

String _recordingLabel(MusicTrack track, String title, bool rankedChart) =>
    rankedChart && !track.isArtTrack
        ? chartUploadTitleLabel(title)
        : _label(title);

bool plausibleMusicRecordingTitle(MusicTrack track, String expected,
    {bool rankedChart = false}) {
  final uploader = track.uploaderName ?? track.artists.singleOrNull ?? '';
  final (title, _) = musicRecordingIdentity(track.title, uploader);
  final actual = _recordingLabel(track, title, rankedChart);
  final target = _label(_title(expected));
  final edition = _titledEdition(target);
  return actual == target ||
      edition != null && _titledEdition(actual) == edition;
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
  final (_, prefix) = musicRecordingIdentity(track.title, uploader);
  if (!_matchesUploader(uploader, artist, prefix)) {
    // A Topic snippet may name only the lead. Require all credits in details.
    if (!_topic.hasMatch(uploader)) return false;
    final lead = _label(prefix);
    final credit = _label(artist);
    return lead.isNotEmpty &&
        lead == _label(uploader.replaceFirst(_topic, '')) &&
        const [..._creditSeparators, ..._featureSeparators]
            .any((separator) => credit.startsWith('$lead$separator'));
  }
  // Without a chart duration an official video cannot establish the
  // requested audio edition. A bare artist listing can resolve to a Topic
  // recording even when the search row doesn't mention Topic.
  return durationSeconds != null ||
      !_uploadSuffix.hasMatch(track.title) ||
      _officialAudio.hasMatch(track.title) ||
      hasChartAudioLabel(track.title) ||
      _topic.hasMatch(uploader);
}

/// Include a clearly labeled edition in review without accepting it as the
/// requested recording.
bool plausibleMusicRecordingAlternate(MusicTrack track, String expected) {
  final uploader = track.uploaderName ?? track.artists.singleOrNull ?? '';
  final (title, _) = musicRecordingIdentity(track.title, uploader);
  String baseTitle(String value) {
    final base = _label(value.replaceFirst(_editionSuffix, ''));
    final remix = _remixSuffix(base);
    return remix == null ? base : base.substring(0, remix.start).trimRight();
  }

  return baseTitle(title) == baseTitle(_title(expected));
}

bool matchesMusicRecording(
  MusicTrack track, {
  required String title,
  required String artist,
  String? album,
  int? durationSeconds,
  bool requireAlbumEditionProof = false,
  bool rankedChart = false,
}) {
  final uploader = track.uploaderName ?? track.artists.singleOrNull ?? '';
  final (uploadTitle, prefix) = musicRecordingIdentity(track.title, uploader);
  final duration = track.durationSeconds;
  final expectedDuration = durationSeconds;
  final durationMatches = duration != null &&
      expectedDuration != null &&
      (duration - expectedDuration).abs() <= 3;
  final actualTitle = _recordingLabel(track, uploadTitle, rankedChart);
  final expectedTitle = _label(_title(title));
  final edition = _titledEdition(expectedTitle);
  final expectedAlbum = _label(album ?? '');
  final uploadAlbum = _label(track.albumTitle ?? '');
  final requestedRelease = _titledEdition(expectedAlbum, album: true);
  final albumMatches = expectedAlbum.isNotEmpty &&
      (uploadAlbum == expectedAlbum ||
          (durationMatches &&
              requestedRelease != null &&
              _titledEdition(uploadAlbum, album: true) == requestedRelease));
  if (duration != null && expectedDuration != null && !durationMatches) {
    return false;
  }
  if (actualTitle != expectedTitle &&
      (edition == null ||
          _titledEdition(actualTitle) != edition ||
          !(durationMatches || albumMatches))) {
    return false;
  }
  final actualEdition = _releaseEdition(uploadAlbum);
  final expectedEdition = _releaseEdition(expectedAlbum);
  if (requireAlbumEditionProof &&
      !albumMatches &&
      ((actualEdition != null && actualEdition != edition?.edition) ||
          (expectedEdition != null && expectedEdition != edition?.edition))) {
    return false;
  }
  if (expectedAlbum.isNotEmpty &&
      uploadAlbum.isNotEmpty &&
      !albumMatches &&
      (!durationMatches || actualEdition != null || expectedEdition != null)) {
    return false;
  }

  if (track.isArtTrack) {
    return _sameCredits(track.artists, artist);
  }
  // A verified uploader can establish the artist on instances that omit
  // the Music category. Video editions still need corroborating duration.
  final audio = _topic.hasMatch(uploader) ||
      _officialAudio.hasMatch(track.title) ||
      rankedChart && hasChartAudioLabel(track.title);
  return track.verifiedRecordingPublisher &&
      _matchesUploader(uploader, artist, prefix) &&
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
      _titledEdition(_label(expectedTitle)) != null ||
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
  if (_releaseEdition(_label(expectedAlbum)) != null ||
      _releaseEdition(_label(baseAlbum)) != null ||
      (expectedAlbum.isNotEmpty &&
          uploadAlbum.isNotEmpty &&
          _label(baseAlbum) != _label(expectedAlbum))) {
    return false;
  }

  if (track.isArtTrack) return _sameCredits(track.artists, artist);
  return track.verifiedRecordingPublisher &&
      _matchesUploader(uploader, artist, prefix) &&
      _sameCredits(track.artists, artist) &&
      (_topic.hasMatch(uploader) || _officialAudio.hasMatch(track.title));
}

bool sameMusicRecordingRelease(MusicTrack first, MusicTrack second) =>
    first.videoId == second.videoId ||
    shareMusicRecordingRelease([first, second]);

/// Tests release compatibility across uploads with distinct video IDs.
bool shareMusicRecordingRelease(List<MusicTrack> uploads) {
  if (uploads.length < 2) return true;
  assert(
      uploads.map((track) => track.videoId).toSet().length == uploads.length);
  final duration = uploads.first.durationSeconds;
  if (duration == null) return false;
  var shortest = duration, longest = duration;
  String? releaseId;
  var needsAlbumTitle = false;
  for (final track in uploads) {
    final seconds = track.durationSeconds;
    if (seconds == null) return false;
    shortest = math.min(shortest, seconds);
    longest = math.max(longest, seconds);
    if (longest - shortest > 3) return false;
    final id = track.albumPlaylistId;
    if (id == null) {
      needsAlbumTitle = true;
    } else if (releaseId != null && releaseId != id) {
      return false;
    } else {
      releaseId = id;
    }
  }
  if (!needsAlbumTitle) return true;
  String? album;
  for (final track in uploads) {
    if (!track.isArtTrack) return false;
    final label = _label(track.albumTitle ?? '');
    if (label.isEmpty || album != null && label != album) return false;
    album = label;
  }
  return true;
}
