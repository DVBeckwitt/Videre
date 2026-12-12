import '../../content_filter/community_filter.dart';
import '../../globals.dart' show db;
import '../../utils/video_post_processing.dart' show privateVideoString;
import '../../videos/models/video.dart';

bool musicVideoAvailable(Video video) =>
    video.title != privateVideoString &&
    video.liveNow != true &&
    video.isUpcoming != true &&
    (video.premiereTimestamp ?? 0) <=
        DateTime.now().millisecondsSinceEpoch ~/ 1000;

bool musicVideoAllowed(Video video) =>
    !video.filtered &&
    !video.filterHide &&
    musicVideoAvailable(video) &&
    !db.getAllFilters().any((filter) => filter.filterVideo(video)) &&
    !communityFilters
        .match(
            authorId: video.authorId, authorUrl: video.authorUrl, music: true)
        .any((match) => match.action == CommunityAction.hide);

final _videoLabel = RegExp(r'\b(?:official\s+(?:music\s+)?video|music video)\b',
    caseSensitive: false);
final _videoDescription = RegExp(
    r'^(?:the |watch the )?official (?:music )?video (?:for|by|of)\b',
    caseSensitive: false);
final _audioLabel = RegExp(
    r'\b(?:lyrics?|lyric video|visuali[sz]er|audio only|official audio|full album|fan[- ]?(?:made|video|edit))\b|[\[(]\s*audio\s*[\])]|(?:\s[-–—|]\s*audio)$',
    caseSensitive: false);
final _officialAudioLabel =
    RegExp(r'\bofficial\s+audio\b', caseSensitive: false);
final _uploadSuffix = RegExp(
    r'(?:\s*[\[(]\s*(?:official (?:music video|video|audio)|music video|audio|lyrics?(?: video)?|official lyrics?(?: video)?|(?:4k|hd)(?: remaster(?:ed)?)?)\s*[\])]|'
    r'\s+[-–—|]\s*(?:official (?:music video|video|audio)|music video|lyrics?))\s*$',
    caseSensitive: false);
final _audioUploadSuffix = RegExp(
    r'(?:\s*[\[(]\s*(?:audio only|(?:official )?visuali[sz]er)\s*[\])]|'
    r'\s+[-–—|]\s*(?:audio(?: only)?|(?:official )?visuali[sz]er))\s*$',
    caseSensitive: false);
final _artistPrefix = RegExp(r'\s+[-–—]\s+');
final _channelSuffix = RegExp(r'(?:\s+-\s+Topic|VEVO)$', caseSensitive: false);
final _whitespace = RegExp(r'\s+');
final _controls = RegExp(r'[\x00-\x1f\x7f]');

String _artistKey(String? text) => (text ?? '')
    .replaceFirst(_channelSuffix, '')
    .toLowerCase()
    .replaceAll(_whitespace, '')
    .replaceAll('’', "'");

String _recordingTitle(String label, Set<String> artists,
    {bool audio = false}) {
  var title = label.trim();
  final split = _artistPrefix.firstMatch(title);
  if (split != null &&
      artists.contains(_artistKey(title.substring(0, split.start)))) {
    title = title.substring(split.end);
  }
  while (true) {
    final suffix = _uploadSuffix.firstMatch(title) ??
        (audio ? _audioUploadSuffix.firstMatch(title) : null);
    if (suffix == null ||
        (audio && suffix[0]!.toLowerCase().contains('remaster'))) {
      break;
    }
    title = title.substring(0, suffix.start).trimRight();
  }
  return title.replaceAll(_whitespace, ' ');
}

String _titleKey(String text) => text.toLowerCase().replaceAll('’', "'");

enum AudioUploadMatch { rejected, possible, preferred }

/// Stock Invidious does not distinguish moving videos from static uploads by
/// stream type. Both commonly advertise video frames for the entire song.
bool isVisualMusicUpload(Video video) {
  return video.genre?.trim().toLowerCase() == 'music' &&
      hasMusicVideoLabel(video);
}

/// Search rows usually omit the genre. Prefer clearly labeled candidates,
/// then verify their full metadata before admitting a video.
bool hasMusicVideoLabel(Video video) {
  final title = video.title ?? '';
  final author = (video.author ?? '').trim();
  return video.musicMetadata?.isArtTrack != true &&
      !video.isStockArtTrack &&
      !author.toLowerCase().endsWith(' - topic') &&
      !_audioLabel.hasMatch(title) &&
      (_videoLabel.hasMatch(title) ||
          _videoDescription.hasMatch((video.description ?? '').trimLeft()) ||
          author.toUpperCase().endsWith('VEVO'));
}

/// Recording identity shared by visual accompaniment and audio recovery.
/// Each caller applies the admission rules appropriate to its use of the upload.
class MusicVideoRecording {
  final String title;
  final String artist;
  final Set<String> _artistNames;
  final Set<String> _channelIds;
  final Video _song;

  MusicVideoRecording._(
      this.title, this.artist, this._artistNames, this._channelIds, this._song);

  static MusicVideoRecording? fromSong(Video song,
      {bool allowMissingDuration = false}) {
    final music = song.musicMetadata;
    final seconds = song.lengthSeconds;
    if (music == null || (!allowMissingDuration && (seconds ?? 0) <= 0)) {
      return null;
    }
    final artist = music.artist.trim().replaceFirst(_channelSuffix, '').trim();
    if (artist.isEmpty ||
        artist.length > 240 ||
        music.title.length > 320 ||
        _controls.hasMatch(artist) ||
        _controls.hasMatch(music.title)) {
      return null;
    }
    final names = {
      _artistKey(artist),
      for (final credit in music.artistCredits) _artistKey(credit.name),
    }..remove('');
    final title = _recordingTitle(music.title, names);
    if (title.isEmpty || title == song.videoId) return null;
    return MusicVideoRecording._(
        title,
        artist,
        names,
        {
          if (song.authorId?.isNotEmpty == true) song.authorId!,
          for (final credit in music.artistCredits)
            if (credit.id?.isNotEmpty == true) credit.id!,
        },
        song);
  }

  bool matches(Video candidate, {required bool fullMetadata}) {
    final label = candidate.title?.trim() ?? '';
    final seconds = candidate.lengthSeconds;
    final originalSeconds = _song.lengthSeconds;
    if (originalSeconds == null ||
        originalSeconds <= 0 ||
        label.isEmpty ||
        (candidate.author ?? '').trim().toLowerCase().endsWith(' - topic') ||
        _audioLabel.hasMatch(label) ||
        (seconds == null
            ? fullMetadata
            : (seconds - originalSeconds).abs() > 2)) {
      return false;
    }
    final uploader = _artistKey(candidate.author);
    if (!_artistNames.contains(uploader) &&
        !_channelIds.contains(candidate.authorId)) {
      return false;
    }
    return _titleKey(_recordingTitle(label, {..._artistNames, uploader})) ==
        _titleKey(title);
  }

  /// Order candidates for detail verification within each search match tier.
  List<Video> rankAudioSearchRows(Iterable<Video> candidates) {
    final ranked = <({
      Video video,
      int index,
      AudioUploadMatch match,
      int channel,
      num difference,
      int audio
    })>[];
    for (final (index, video) in candidates.indexed) {
      final match = matchAudio(video, fullMetadata: false);
      if (match == AudioUploadMatch.rejected) continue;
      final artistChannel = _matchesArtistChannel(video);
      ranked.add((
        video: video,
        index: index,
        match: match,
        channel: artistChannel ? 1 : 0,
        difference: _audioDurationDifference(video) ?? double.infinity,
        audio: artistChannel ? _audioUploadEvidence(video) : 0,
      ));
    }
    ranked.sort((a, b) {
      if (a.match != b.match) return b.match.index.compareTo(a.match.index);
      if (a.channel != b.channel) return b.channel.compareTo(a.channel);
      if (a.difference != b.difference) {
        return a.difference.compareTo(b.difference);
      }
      if (a.audio != b.audio) return b.audio.compareTo(a.audio);
      return a.index.compareTo(b.index);
    });
    return [for (final row in ranked) row.video];
  }

  int _audioUploadEvidence(Video video) {
    if (video.musicMetadata?.isArtTrack == true || video.isStockArtTrack) {
      return 2;
    }
    return _officialAudioLabel.hasMatch(video.title ?? '') ||
            (video.author ?? '').trim().toLowerCase().endsWith(' - topic')
        ? 1
        : 0;
  }

  int? _audioDurationDifference(Video candidate) {
    final seconds = candidate.lengthSeconds;
    final originalSeconds = _song.lengthSeconds ?? 0;
    return seconds != null && originalSeconds > 0
        ? (seconds - originalSeconds).abs()
        : null;
  }

  bool _matchesArtistChannel(Video candidate) {
    // Display names, including a "- Topic" or VEVO suffix, can be imitated.
    // Match the actual uploader against an artist identity from the queue.
    final uploader = normalizeChannelId(candidate.authorId) ??
        channelIdFromAuthorUrl(candidate.authorUrl);
    if (uploader == null) return false;
    final creditedIds = _song.musicMetadata!.artistCredits
        .map((credit) => normalizeChannelId(credit.id))
        .whereType<String>()
        .toSet();
    if (creditedIds.isNotEmpty) return creditedIds.contains(uploader);
    final sourceUploader = normalizeChannelId(_song.authorId) ??
        channelIdFromAuthorUrl(_song.authorUrl);
    return _artistNames.contains(_artistKey(_song.author)) &&
        uploader == sourceUploader;
  }

  /// Rank search rows, then classify the upload again using its raw detail.
  /// Playback URLs, instance origin and user/community filters are admitted
  /// by the caller before presenting or playing a candidate.
  AudioUploadMatch matchAudio(Video candidate, {required bool fullMetadata}) {
    final label = candidate.title?.trim() ?? '';
    final seconds = candidate.lengthSeconds;
    final knownDuration = (_song.lengthSeconds ?? 0) > 0;
    final difference = _audioDurationDifference(candidate);
    if (candidate.videoId == _song.videoId ||
        candidate.filtered ||
        candidate.filterHide ||
        !musicVideoAvailable(candidate) ||
        candidate.paid == true ||
        candidate.premium == true ||
        label.isEmpty ||
        label.length > 512 ||
        _controls.hasMatch(label) ||
        (seconds == null ? fullMetadata : seconds <= 0) ||
        (difference != null && difference > 5)) {
      return AudioUploadMatch.rejected;
    }

    String key(String text) =>
        _titleKey(_recordingTitle(text, _artistNames, audio: true));
    final sourceMusic = _song.musicMetadata!;
    final songTitle = key(sourceMusic.title);
    if (key(label) != songTitle) return AudioUploadMatch.rejected;
    final namedUploader = _artistNames.contains(_artistKey(candidate.author));
    final prefix = _artistPrefix.firstMatch(label);
    final namedPrefix = prefix != null &&
        _artistNames.contains(_artistKey(label.substring(0, prefix.start)));
    final music = candidate.musicMetadata;
    if (music != null &&
        (key(music.title) != songTitle ||
            _artistKey(music.artist) != _artistKey(sourceMusic.artist))) {
      return AudioUploadMatch.rejected;
    }
    if (!namedUploader && !namedPrefix && music == null) {
      return AudioUploadMatch.rejected;
    }

    final confirmedMusic = !fullMetadata ||
        candidate.genre?.trim().toLowerCase() == 'music' ||
        music != null;
    if (knownDuration &&
        _matchesArtistChannel(candidate) &&
        namedUploader &&
        confirmedMusic &&
        (sourceMusic.artistCredits.length <= 1 ||
            music != null ||
            _artistKey(candidate.author) == _artistKey(sourceMusic.artist)) &&
        (difference == null || difference <= 2)) {
      return AudioUploadMatch.preferred;
    }
    return AudioUploadMatch.possible;
  }
}
