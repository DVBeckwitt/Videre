import '../../content_filter/community_filter.dart';
import '../../globals.dart' show db;
import '../models/music_search_text.dart';
import '../../utils/video_post_processing.dart' show privateVideoString;
import '../../videos/models/video.dart';
import '../../videos/models/music_metadata.dart';
import 'music_recording_matcher.dart' show musicRecordingLabel;

bool musicVideoAvailable(Video video) =>
    video.title?.trim() != privateVideoString &&
    video.title?.trim() != '[Deleted video]' &&
    video.liveNow != true &&
    video.isUpcoming != true &&
    (video.premiereTimestamp ?? 0) <=
        DateTime.now().millisecondsSinceEpoch ~/ 1000;

/// Missing duration is common in search snippets. An explicit zero-length,
/// restricted or upcoming recording cannot be an automatic Music pick.
bool automaticMusicCandidate(Video video, {bool allowMasked = false}) =>
    musicVideoAvailable(video) &&
    !video.hasRestrictedDownloadVisibility &&
    (video.lengthSeconds == null || video.lengthSeconds! > 0) &&
    (!video.filtered || allowMasked) &&
    !video.filterHide;

bool hasIncompleteMusicMetadata(Video video) =>
    video.hasIncompletePlaybackMetadata &&
    (video.genre?.trim().isEmpty ?? true) &&
    musicVideoAllowed(video);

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
    if (suffix == null) break;
    final preceding = title.substring(0, suffix.start).trimRight();
    if (audio && suffix[0]!.toLowerCase().contains('remaster')) {
      // A trailing HD or 4K remaster describes the picture when it directly
      // follows video branding. Otherwise retain the recording edition.
      final branding = _uploadSuffix.firstMatch(preceding);
      if (branding == null || !_videoLabel.hasMatch(branding[0]!)) break;
    }
    title = preceding;
  }
  return title.replaceAll(_whitespace, ' ');
}

String _titleKey(String text) => text.toLowerCase().replaceAll('’', "'");

/// Preserve the provider's order across different recordings with equal
/// relevance. Only comparable artist/title/version rows compete on source.
List<Video> rankAutomaticMusicVideos(
  Iterable<Video> videos, {
  String query = '',
  String artist = '',
  String title = '',
  bool Function(String)? recentlyPlayed,
}) {
  String spoken(String text) => normalizeMusicSearchText(text)
      .replaceAll(RegExp(r'[\s()\[\]\-–—|]+'), ' ')
      .trim();
  final request = spoken(query);
  final requestedArtist = spoken(artist);
  final requestedTitle = spoken(title);
  final rows = <({
    Video video,
    int index,
    int relevance,
    int source,
    bool played,
    (String, String) identity
  })>[];
  for (final (index, video) in videos.indexed) {
    if (!automaticMusicCandidate(video)) continue;
    final music = video.musicMetadata;
    final credits = music?.artistCredits ?? video.stockArtTrackCredits;
    final name = (credits.isNotEmpty
            ? credits.map((credit) => credit.name).join(', ')
            : music?.artist ?? video.author ?? '')
        .trim()
        .replaceFirst(_channelSuffix, '');
    final names = {
      _artistKey(name),
      for (final credit in credits) _artistKey(credit.name)
    };
    final recording =
        _recordingTitle(music?.title ?? video.title ?? '', names, audio: true);
    final label = spoken(recording);
    final performers = {
      spoken(name),
      for (final credit in credits)
        spoken(credit.name.trim().replaceFirst(_channelSuffix, ''))
    }..remove('');
    final artistMatch =
        requestedArtist.isEmpty || performers.contains(requestedArtist);
    final titleMatch = requestedTitle.isEmpty || label == requestedTitle;
    final precise = request.isNotEmpty &&
        (label == request ||
            performers.any((artist) =>
                request == '$artist $label' ||
                request == '$label $artist' ||
                request == '$label by $artist'));
    final explicitMatch =
        (requestedTitle.isNotEmpty || requestedArtist.isNotEmpty) &&
            artistMatch &&
            titleMatch;
    if (requestedArtist.isNotEmpty &&
        requestedTitle.isNotEmpty &&
        !explicitMatch) {
      continue;
    }
    final uploader = normalizeChannelId(video.authorId) ??
        channelIdFromAuthorUrl(video.authorUrl);
    final linked = uploader != null &&
        (credits.isEmpty ||
            credits.any((credit) => normalizeChannelId(credit.id) == uploader));
    final audio = music?.isArtTrack == true ||
        video.isStockArtTrack ||
        _officialAudioLabel.hasMatch(video.title ?? '') ||
        (video.author ?? '').toLowerCase().endsWith(' - topic');
    rows.add((
      video: video,
      index: index,
      relevance: precise
          ? 2
          : explicitMatch
              ? 1
              : 0,
      source: linked ? (audio ? 2 : 1) : 0,
      played: recentlyPlayed?.call(video.videoId) == true,
      identity: (
        performers.isEmpty ? video.videoId : _artistKey(name),
        _titleKey(recording)
      )
    ));
  }
  final groups = <(String, String), List<int>>{};
  for (var index = 0; index < rows.length; index++) {
    (groups[rows[index].identity] ??= []).add(index);
  }
  for (final indices in groups.values.where((group) => group.length > 1)) {
    final group = [for (final index in indices) rows[index]];
    final durations =
        group.map((row) => row.video.lengthSeconds).nonNulls.toList()..sort();
    final albums = {
      for (final row in group)
        if (row.video.musicMetadata?.album ?? row.video.stockArtTrackAlbum
            case final album? when album.trim().isNotEmpty)
          _titleKey(album.trim()),
    };
    if (durations.length != group.length ||
        durations.last - durations.first > 2 ||
        albums.length > 1) {
      continue;
    }
    group.sort((a, b) {
      if (a.relevance != b.relevance) {
        return b.relevance.compareTo(a.relevance);
      }
      if (a.played != b.played) return a.played ? -1 : 1;
      if (a.source != b.source) return b.source.compareTo(a.source);
      return a.index.compareTo(b.index);
    });
    for (final (offset, index) in indices.indexed) {
      rows[index] = group[offset];
    }
  }
  return [
    for (final relevance in [2, 1, 0])
      for (final row in rows)
        if (row.relevance == relevance) row.video
  ];
}

enum AudioUploadMatch { rejected, possible, preferred }

/// Identity of a replacement song, in ascending playback preference.
/// Uncertain matches need an explicit choice. Covers and other performances
/// are different recordings, even when they match the requested composition.
enum MusicRecoveryMatch {
  rejected,
  uncertain,
  creditedCover,
  artistVersion,
  exact,
  preferred
}

enum _RecordingCredits { conflicting, incomplete, consistent }

final _versionSuffix = RegExp(
    r'(?:\s*[\[(]\s*|\s+[-–—|]\s+)(?:'
    r'live(?:\s+(?:version|recording|session|(?:at|from|in|on)\b[^()\[\]]*|\d{4}))?|'
    r'(?:acoustic|unplugged|piano|orchestral|instrumental|studio|single|album|demo)(?:\s+(?:version|session|recording|edit))?|'
    r'radio edit|extended (?:mix|version)|(?:\d{4}\s+)?remaster(?:ed)?(?:\s+\d{4})?|'
    r're-?recorded(?: version)?|(?:4k|hd) remaster(?:ed)?|'
    r"(?:[\w -]+'s|\d{4}|deluxe) version|"
    r"(?:[\w '-]+ )?remix)\s*[\])]?$",
    caseSensitive: false);
final _editionFamily = RegExp(
    r'\b(live|acoustic|unplugged|piano|orchestral|instrumental|demo|edit|extended|remaster(?:ed)?|re-?recorded|remix)\b');
final _unrelatedUpload = RegExp(
    r'\b(?:reactions?|reacts?|reviews?|tribute|karaoke|mash[- ]?up|tutorial|parody|medley|full album|compilation|fan[- ]edit)\b',
    caseSensitive: false);

String _stripVersionQualifiers(String title) {
  var result = title.trim();
  while (true) {
    final suffix = _versionSuffix.firstMatch(result);
    if (suffix == null) return result;
    result = result.substring(0, suffix.start).trimRight();
  }
}

String _baseVersionTitle(String title) =>
    musicRecordingLabel(_stripVersionQualifiers(title));

/// Stock Invidious does not distinguish moving videos from static uploads by
/// stream type. Both commonly advertise video frames for the entire song.
bool isVisualMusicUpload(Video video) {
  return video.genre?.trim().toLowerCase() == 'music' &&
      hasMusicVideoLabel(video);
}

/// Search rows usually omit the genre. Prefer clearly labeled candidates,
/// then verify their full metadata before admitting a video.
bool hasMusicVideoLabel(Video video, {bool allowPublisherName = true}) {
  final title = video.title ?? '';
  final author = (video.author ?? '').trim();
  return video.musicMetadata?.isArtTrack != true &&
      !video.isStockArtTrack &&
      !author.toLowerCase().endsWith(' - topic') &&
      !_audioLabel.hasMatch(title) &&
      (_videoLabel.hasMatch(title) ||
          _videoDescription.hasMatch((video.description ?? '').trimLeft()) ||
          allowPublisherName && author.toUpperCase().endsWith('VEVO'));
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

  String get audioTitle =>
      _recordingTitle(_song.musicMetadata!.title, _artistNames, audio: true);

  /// Title of the composition without a labeled performance or release edition.
  String get workTitle => _stripVersionQualifiers(audioTitle);

  /// Chart rows can identify a composition before the catalog supplies its ID.
  static MusicVideoRecording? fromArtistTitle(
          {required String artist,
          required String title,
          int? durationSeconds,
          String? album}) =>
      fromSong(
          Video(
              videoId: '',
              lengthSeconds: durationSeconds,
              musicMetadata:
                  MusicMetadata(title: title, artist: artist, album: album)),
          allowMissingDuration: true);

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
  List<Video> rankAudioSearchRows(Iterable<Video> candidates,
      {int Function(Video)? preferredPlayback,
      bool includeRecoveryVersions = false}) {
    final ranked = <({
      Video video,
      int index,
      int match,
      int playback,
      int edition,
      int channel,
      num difference,
      int audio
    })>[];
    for (final (index, video) in candidates.indexed) {
      final match = includeRecoveryVersions
          ? matchRecovery(video, fullMetadata: false).index
          : matchAudio(video, fullMetadata: false).index;
      if (match == 0) continue;
      final preferred = includeRecoveryVersions
          ? MusicRecoveryMatch.preferred.index
          : AudioUploadMatch.preferred.index;
      final artistChannel = _matchesArtistChannel(video);
      ranked.add((
        video: video,
        index: index,
        match: match,
        playback: match == preferred ? preferredPlayback?.call(video) ?? 0 : 0,
        edition: includeRecoveryVersions ? recoveryEditionDistance(video) : 0,
        channel: artistChannel ? 1 : 0,
        difference: _audioDurationDifference(video) ?? double.infinity,
        audio: artistChannel ? _audioUploadEvidence(video) : 0,
      ));
    }
    ranked.sort((a, b) {
      if (a.match != b.match) return b.match.compareTo(a.match);
      if (a.playback != b.playback) return b.playback.compareTo(a.playback);
      if (a.edition != b.edition) return a.edition.compareTo(b.edition);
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

  _RecordingCredits _recordingCredits(Video candidate) {
    final sourceMusic = _song.musicMetadata!;
    final music = candidate.musicMetadata;
    final sourceCredits = sourceMusic.artistCredits;
    final expectedNames = sourceCredits.isEmpty
        ? {_artistKey(sourceMusic.artist)}
        : sourceCredits.map((credit) => _artistKey(credit.name)).toSet();
    final stockCredits = candidate.stockArtTrackCredits;
    var uncertainCredits = candidate.isStockArtTrack && stockCredits.isEmpty;
    for (final credits in [
      stockCredits,
      if (music != null) music.artistCredits
    ]) {
      if (credits.isEmpty) continue;
      final names = credits.map((credit) => _artistKey(credit.name)).toSet();
      if (!names.any(expectedNames.contains)) {
        return _RecordingCredits.conflicting;
      }
      if (credits.any((credit) {
        final id = normalizeChannelId(credit.id);
        final expectedIds = sourceCredits
            .where(
                (source) => _artistKey(source.name) == _artistKey(credit.name))
            .map((source) => normalizeChannelId(source.id))
            .nonNulls;
        return id != null &&
            expectedIds.isNotEmpty &&
            !expectedIds.contains(id);
      })) {
        return _RecordingCredits.conflicting;
      }
      if (names.length != expectedNames.length ||
          !names.containsAll(expectedNames) ||
          names.length != credits.length ||
          (sourceCredits.isNotEmpty &&
              (sourceCredits.length != credits.length ||
                  _artistKey(sourceCredits.first.name) !=
                      _artistKey(credits.first.name)))) {
        uncertainCredits = true;
      }
    }
    return uncertainCredits
        ? _RecordingCredits.incomplete
        : _RecordingCredits.consistent;
  }

  /// Lower values are closer to the requested performance. Keep a remaster
  /// near its studio original and prefer another live take for a live request.
  int recoveryEditionDistance(Video candidate) {
    String edition(String raw, Set<String> artists) {
      final title =
          musicRecordingLabel(_recordingTitle(raw, artists, audio: true));
      final qualifiers = title.substring(_baseVersionTitle(title).length);
      final family = _editionFamily.firstMatch(qualifiers)?.group(1);
      return switch (family) {
        null || 'remastered' || 'remaster' => 'studio',
        'unplugged' => 'acoustic',
        _ => family,
      };
    }

    final original = _song.musicMetadata!.title;
    final label = candidate.title ?? '';
    final names = {..._artistNames, _artistKey(candidate.author)};
    if (musicRecordingLabel(
            _recordingTitle(original, _artistNames, audio: true)) ==
        musicRecordingLabel(_recordingTitle(label, names, audio: true))) {
      return 0;
    }
    final source = edition(original, _artistNames);
    final target = edition(label, names);
    if (source == target) return 1;
    if (source == 'studio' && (target == 'edit' || target == 'extended')) {
      return 2;
    }
    return 3;
  }

  /// Accept an explicitly credited performance when the exact recording cannot
  /// be played. Strict equivalence consumers continue to use [matchAudio].
  MusicRecoveryMatch matchRecovery(Video candidate,
      {required bool fullMetadata, bool verifiedPublisher = false}) {
    final label = candidate.title?.trim() ?? '';
    if (candidate.videoId == _song.videoId ||
        !automaticMusicCandidate(candidate) ||
        label.isEmpty ||
        label.length > 512 ||
        _controls.hasMatch(label)) {
      return MusicRecoveryMatch.rejected;
    }
    final category = candidate.genre?.trim().toLowerCase();
    if (fullMetadata &&
        category != null &&
        category.isNotEmpty &&
        category != 'music') {
      return MusicRecoveryMatch.rejected;
    }
    final uploader = _artistKey(candidate.author);
    final names = {..._artistNames, uploader};
    String recording(String text) =>
        musicRecordingLabel(_recordingTitle(text, names, audio: true));
    final expected = musicRecordingLabel(
        _recordingTitle(_song.musicMetadata!.title, _artistNames, audio: true));
    final base = _baseVersionTitle(expected);
    final actual = recording(label);
    if (base.isEmpty ||
        _unrelatedUpload.hasMatch(actual.replaceFirst(base, ''))) {
      return MusicRecoveryMatch.rejected;
    }
    final originalArtistLabel = _recordingTitle(label, const {}, audio: true);
    final cover = _isCreditedCover(originalArtistLabel, base, candidate.author);
    final metadata = candidate.musicMetadata;
    final metadataTitle = metadata == null ? null : recording(metadata.title);
    if (metadataTitle != null &&
        metadataTitle != actual &&
        _baseVersionTitle(metadataTitle) != base) {
      return MusicRecoveryMatch.rejected;
    }
    final strict = matchAudio(candidate, fullMetadata: fullMetadata);
    if (cover) {
      final musicEvidence =
          category == 'music' || metadata != null || verifiedPublisher;
      return !fullMetadata || musicEvidence
          ? MusicRecoveryMatch.creditedCover
          : MusicRecoveryMatch.rejected;
    }
    if (_baseVersionTitle(actual) != base) return MusicRecoveryMatch.rejected;
    if (strict == AudioUploadMatch.preferred) {
      return MusicRecoveryMatch.preferred;
    }

    final uncertain = strict == AudioUploadMatch.possible
        ? MusicRecoveryMatch.uncertain
        : MusicRecoveryMatch.rejected;
    final source = _song.musicMetadata!;
    final sourceIds = source.artistCredits
        .map((credit) => normalizeChannelId(credit.id))
        .nonNulls
        .toSet();
    if (_artistNames.contains(_artistKey(_song.author))) {
      final channel = normalizeChannelId(_song.authorId) ??
          channelIdFromAuthorUrl(_song.authorUrl);
      if (channel != null) sourceIds.add(channel);
    }
    final credits = candidate.stockArtTrackCredits.isNotEmpty
        ? candidate.stockArtTrackCredits
        : metadata?.artistCredits ?? candidate.stockArtTrackCredits;
    if (_recordingCredits(candidate) != _RecordingCredits.consistent) {
      return uncertain;
    }
    if (metadata != null &&
        !_artistNames.contains(_artistKey(metadata.artist))) {
      return uncertain;
    }
    if (source.artistCredits.length > 1 &&
        credits.isEmpty &&
        _artistKey(metadata?.artist ?? candidate.author) !=
            _artistKey(source.artist)) {
      return uncertain;
    }
    final linked = _matchesArtistChannel(candidate) ||
        credits
            .any((credit) => sourceIds.contains(normalizeChannelId(credit.id)));
    final artTrack = candidate.isStockArtTrack || metadata?.isArtTrack == true;
    final official =
        hasMusicVideoLabel(candidate) || _audioUploadEvidence(candidate) > 0;
    final namedUploader = _artistNames.contains(uploader);
    if (!linked &&
        !(sourceIds.isEmpty &&
            namedUploader &&
            (artTrack || verifiedPublisher || official))) {
      return uncertain;
    }
    if (fullMetadata &&
        !artTrack &&
        metadata == null &&
        category != 'music' &&
        !(linked && official) &&
        !verifiedPublisher) {
      return uncertain;
    }
    if (actual != expected) return MusicRecoveryMatch.artistVersion;
    final album = source.album?.trim();
    if (album != null &&
        album.isNotEmpty &&
        [candidate.stockArtTrackAlbum, metadata?.album].nonNulls.any((other) =>
            other.trim().isNotEmpty &&
            musicRecordingLabel(other) != musicRecordingLabel(album))) {
      return MusicRecoveryMatch.artistVersion;
    }
    if (source.albumPlaylistId != null &&
        metadata?.albumPlaylistId != null &&
        source.albumPlaylistId != metadata!.albumPlaylistId) {
      return MusicRecoveryMatch.artistVersion;
    }
    final difference = _audioDurationDifference(candidate);
    return difference != null && difference > 5
        ? MusicRecoveryMatch.artistVersion
        : MusicRecoveryMatch.exact;
  }

  bool _isCreditedCover(String label, String base, String? uploader) {
    if (!RegExp(r'\b(?:cover|originally by)\b', caseSensitive: false)
        .hasMatch(label)) {
      return false;
    }
    final raw = musicRecordingLabel(label);
    final song = RegExp.escape(base);
    final names = {
      artist,
      ..._song.musicMetadata!.artistCredits.map((credit) => credit.name)
    }
        .where((name) => name.trim().isNotEmpty && name.length <= 240)
        .map((name) => RegExp.escape(musicRecordingLabel(name)))
        .join('|');
    final original = '(?:$names)';
    const separator = r'\s+[-–—|]\s+';
    const open = r'(?:\s*[\[(]\s*|\s+[-–—|]\s+)';
    const close = r'\s*[\])]?$';
    const style = r'(?:(?:acoustic|piano|guitar|vocal|live|metal|drum) )?';
    final marked = RegExp(
        '^(?:$original$separator$song|$song(?: by |$separator)$original)$open${style}cover(?: by [^()\\[\\]]+)?$close');
    final credited = RegExp(
        '^$song$open(?:$original\'s |$original )${style}cover(?: by [^()\\[\\]]+)?$close');
    final withoutUploader = musicRecordingLabel(
        _recordingTitle(label, {_artistKey(uploader)}, audio: true));
    final originallyBy = RegExp('^$song${open}originally by $original$close');
    return originallyBy.hasMatch(withoutUploader) ||
        marked.hasMatch(raw) ||
        marked.hasMatch(withoutUploader) ||
        credited.hasMatch(raw) ||
        credited.hasMatch(withoutUploader);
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
        candidate.hasRestrictedDownloadVisibility ||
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

    // Distributor and catalog credits describe the recording. A matching
    // uploader cannot override an incompatible credited artist or edition.
    final sourceCredits = sourceMusic.artistCredits;
    final stockCredits = candidate.stockArtTrackCredits;
    final creditsMatch = _recordingCredits(candidate);
    if (creditsMatch == _RecordingCredits.conflicting) {
      return AudioUploadMatch.rejected;
    }
    final album = sourceMusic.album?.trim();
    if (album != null && album.isNotEmpty) {
      for (final other
          in [candidate.stockArtTrackAlbum, music?.album].nonNulls) {
        if (other.trim().isNotEmpty &&
            _titleKey(other.trim()) != _titleKey(album)) {
          return AudioUploadMatch.possible;
        }
      }
    }
    if (sourceMusic.albumPlaylistId != null &&
        music?.albumPlaylistId != null &&
        sourceMusic.albumPlaylistId != music!.albumPlaylistId) {
      return AudioUploadMatch.possible;
    }
    final confirmedMusic = !fullMetadata ||
        candidate.genre?.trim().toLowerCase() == 'music' ||
        music != null;
    if (knownDuration &&
        _matchesArtistChannel(candidate) &&
        namedUploader &&
        creditsMatch == _RecordingCredits.consistent &&
        confirmedMusic &&
        (sourceCredits.length <= 1 ||
            stockCredits.isNotEmpty ||
            music?.artistCredits.isNotEmpty == true ||
            _artistKey(candidate.author) == _artistKey(sourceMusic.artist)) &&
        (difference == null || difference <= 2)) {
      return AudioUploadMatch.preferred;
    }
    return AudioUploadMatch.possible;
  }
}
