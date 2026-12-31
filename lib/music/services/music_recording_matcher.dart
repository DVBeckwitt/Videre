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

bool hasMusicRecordingEdition(String album) =>
    _releaseEdition(_label(album)) != null;

final _chartArtistSeparator = RegExp(
    r',\s+|\s+(?:&|x|×|feat\.?|ft\.?|featuring|with)\s+',
    caseSensitive: false);
final _chartGuestCredit = RegExp(
    r'\s*[\[(]\s*(?:feat\.?|ft\.?|featuring|with)\s+[^()\[\]]+[\])]|'
    r'\s+(?:feat\.?|ft\.?|featuring)\s+[^()\[\]]+(?=$|\s+[\[(])',
    caseSensitive: false);
final _chartEdition = RegExp(
    r'\b(?:live|remix|mix|cover|instrumental|acoustic|karaoke|edit|version|sped up|slowed|remaster(?:ed)?)\b',
    caseSensitive: false);
final _chartVideoLabel = RegExp(
    r'[\[(]\s*(?:official )?(?:music )?video\s*[\])]\s*$',
    caseSensitive: false);
final _chartVisualizer = RegExp(
    r'[\[(]\s*(?:official )?visuali[sz]er\s*[\])]\s*$',
    caseSensitive: false);
final _quotedVideo = RegExp(
    r'^(.+?)\s+["“]([^"“”]+)["”](?:\s+official (?:music )?video)?$',
    caseSensitive: false);

final _chartSoundtrack = RegExp(r'\s+[-–—]\s+(from ["“][^"“”]+["”])$');

String _chartLabel(String title) => _label(title)
    .replaceFirstMapped(_chartSoundtrack, (match) => ' (${match[1]})');

final _maskedEnding = RegExp(r'(\*{3,})\p{L}(?=\s|$)', unicode: true);

bool _sameChartTitle(String first, String second) {
  if (first == second) return true;
  if (first.length != second.length ||
      !first.contains('***') ||
      !second.contains('***')) {
    return false;
  }
  String mask(String title) =>
      title.replaceFirstMapped(_maskedEnding, (match) => '${match[1]}*');
  return mask(first) == second || mask(second) == first;
}

String chartPrimaryArtist(String credit) {
  final artist = credit.trim();
  // Spotify separates artists with a nonbreaking space. Preserve any
  // punctuation inside the first structured credit.
  final structured = artist.indexOf(',\u00a0');
  if (structured > 0) return artist.substring(0, structured).trimRight();
  final end = _chartArtistSeparator.firstMatch(artist)?.start;
  return end == null ? artist : artist.substring(0, end).trimRight();
}

String chartSongTitle(String title) => title
    .replaceAllMapped(_chartGuestCredit,
        (match) => _chartEdition.hasMatch(match[0]!) ? match[0]! : '')
    .trim();

bool _sameLead(String credit, String lead) {
  final key = _uploaderKey(lead);
  final primary = _uploaderKey(chartPrimaryArtist(credit));
  return primary == key ||
      _uploaderKey(credit) == key ||
      key == 'the $primary' && primary.contains(' ');
}

bool _chartChannelMatches(String uploader, String lead) {
  final key = _uploaderKey(lead);
  if (key.isEmpty) return false;
  final channel = _uploaderKey(uploader);
  final compact = key.replaceAll(' ', '');
  return _sameLead(uploader, lead) ||
      _matchesUploader(uploader, lead, lead) ||
      channel == '$key official' ||
      channel == 'official $key' ||
      channel == '${compact}music' ||
      channel.startsWith('$key and ');
}

(String, String) chartUploadIdentity(String title, String uploader) {
  final label = chartSongTitle(title);
  final quoted = _quotedVideo.firstMatch(label);
  if (quoted != null &&
      _chartChannelMatches(uploader, chartPrimaryArtist(quoted[1]!))) {
    return (quoted[2]!, quoted[1]!);
  }
  final song = _title(label)
      .replaceFirst(_chartAudioLabel, '')
      .replaceFirst(_chartVisualizer, '')
      .replaceFirst(_chartVideoLabel, '')
      .trim();
  final split = _artistSeparator.firstMatch(song);
  if (split != null) {
    final prefix = song.substring(0, split.start).trim();
    if (_chartChannelMatches(uploader, chartPrimaryArtist(prefix)) ||
        _uploadSuffix.hasMatch(label) ||
        _chartAudioLabel.hasMatch(label) ||
        _chartVisualizer.hasMatch(label)) {
      return (song.substring(split.end).trim(), prefix);
    }
  }
  return (song, uploader.replaceFirst(_topic, '').trim());
}

bool likelyChartRelease(MusicTrack track, String lead) {
  if (track.isArtTrack) {
    final primary = track.artists.firstOrNull;
    return primary != null && _sameLead(primary, lead);
  }
  final uploader = track.uploaderName ?? track.artists.firstOrNull ?? '';
  final (_, prefix) = chartUploadIdentity(track.title, uploader);
  return _chartChannelMatches(uploader, lead) &&
      (_sameLead(prefix, lead) ||
          _uploaderKey(prefix) == _uploaderKey(uploader));
}

/// Joint uploads can have a verified byline but no single channel ID in
/// search. Require the same video and lead credit on its own channel.
bool verifiedJointChartUpload(
    MusicTrack listing, String videoId, String title, String uploader) {
  if (listing.videoId != videoId ||
      !listing.verifiedRecordingPublisher ||
      listing.uploaderChannelId != null) {
    return false;
  }
  final byline = _label(listing.uploaderName ?? '');
  final separator = _artistSeparator.firstMatch(listing.title);
  if (separator == null) return false;
  final lead = chartPrimaryArtist(listing.title.substring(0, separator.start));
  if (lead.isEmpty ||
      !byline.startsWith('${_label(lead)} and ') ||
      !_chartChannelMatches(uploader, lead)) {
    return false;
  }
  final (song, credit) = chartUploadIdentity(title, uploader);
  final (listed, _) = chartUploadIdentity(listing.title, byline);
  return _sameLead(credit, lead) && _chartLabel(song) == _chartLabel(listed);
}

enum ChartRecordingSource { studio, audio, visualizer, artist, video }

ChartRecordingSource chartRecordingSource(MusicTrack track) {
  if (track.isArtTrack || _topic.hasMatch(track.uploaderName ?? '')) {
    return ChartRecordingSource.studio;
  }
  final title = chartSongTitle(track.title);
  if (_officialAudio.hasMatch(title) || _chartAudioLabel.hasMatch(title)) {
    return ChartRecordingSource.audio;
  }
  if (_chartVisualizer.hasMatch(title)) return ChartRecordingSource.visualizer;
  if (_chartVideoLabel.hasMatch(title) || _quotedVideo.hasMatch(title)) {
    return ChartRecordingSource.video;
  }
  return _artistSeparator.hasMatch(title)
      ? ChartRecordingSource.artist
      : ChartRecordingSource.studio;
}

/// A publisher's upload may identify the performer without being the
/// performer's own release. Keep this choice in Versions.
bool isCreditedChartAlternative(MusicTrack track, String title, String artist,
    {required bool fullMetadata}) {
  if (track.isArtTrack) return false;
  final label = _label(chartSongTitle(track.title));
  final prefix = _artistSeparator.firstMatch(label);
  if (prefix == null || !_sameLead(label.substring(0, prefix.start), artist)) {
    return false;
  }
  final song = label.substring(prefix.end);
  final expected = _label(title);
  if (_soundtrackLabel.hasMatch(song) &&
      song.replaceFirst(_soundtrackLabel, '') == expected) {
    final publisher = track.uploaderName ?? '';
    final uploader = _uploaderKey(publisher);
    final credit = _label(artist);
    return _chartChannelMatches(publisher, artist) ||
        uploader.endsWith(' and $credit') ||
        uploader.endsWith(' & $credit');
  }
  return (!fullMetadata || track.verifiedRecordingPublisher) &&
      _chartAudioLabel.hasMatch(song) &&
      song.replaceFirst(_chartAudioLabel, '').trimRight() == expected;
}

(String, String) _trackIdentity(MusicTrack track, bool rankedChart) {
  final uploader = track.uploaderName ?? track.artists.singleOrNull ?? '';
  if (!rankedChart) return musicRecordingIdentity(track.title, uploader);
  if (track.isArtTrack) return (chartSongTitle(track.title), uploader);
  return chartUploadIdentity(track.title, uploader);
}

bool plausibleMusicRecordingTitle(MusicTrack track, String expected,
    {bool rankedChart = false}) {
  final (title, _) = _trackIdentity(track, rankedChart);
  final actual = rankedChart ? _chartLabel(title) : _label(title);
  final target =
      rankedChart ? _chartLabel(_title(expected)) : _label(_title(expected));
  final edition = _titledEdition(target);
  return (rankedChart ? _sameChartTitle(actual, target) : actual == target) ||
      edition != null && _titledEdition(actual) == edition;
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
  final (uploadTitle, prefix) = _trackIdentity(track, rankedChart);
  final duration = track.durationSeconds;
  final expectedDuration = rankedChart ? null : durationSeconds;
  final durationMatches = duration != null &&
      expectedDuration != null &&
      (duration - expectedDuration).abs() <= 3;
  final actualTitle =
      rankedChart ? _chartLabel(uploadTitle) : _label(uploadTitle);
  final expectedTitle =
      rankedChart ? _chartLabel(_title(title)) : _label(_title(title));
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
  final titleMatches = rankedChart
      ? _sameChartTitle(actualTitle, expectedTitle)
      : actualTitle == expectedTitle;
  if (!titleMatches &&
      (edition == null ||
          _titledEdition(actualTitle) != edition ||
          !(rankedChart || durationMatches || albumMatches))) {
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

  if (rankedChart) {
    return (track.isArtTrack || track.verifiedRecordingPublisher) &&
        likelyChartRelease(track, artist);
  }
  if (track.isArtTrack) {
    return _sameCredits(track.artists, artist);
  }
  // A verified uploader can establish the artist on instances that omit
  // the Music category. Video editions still need corroborating duration.
  final audio =
      _topic.hasMatch(uploader) || _officialAudio.hasMatch(track.title);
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
}) {
  final expectedTitle = _title(title);
  final uploader = track.uploaderName ?? track.artists.firstOrNull ?? '';
  final (uploadTitle, _) = _trackIdentity(track, true);
  final remasteredTitle = uploadTitle.replaceFirst(_studioRemasterSuffix, '');
  if (remasteredTitle == uploadTitle ||
      _titledEdition(_label(expectedTitle)) != null ||
      _label(remasteredTitle) != _label(expectedTitle)) {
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

  return likelyChartRelease(track, artist) &&
      (track.isArtTrack ||
          track.verifiedRecordingPublisher &&
              (_topic.hasMatch(uploader) ||
                  _officialAudio.hasMatch(track.title)));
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
