import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:http/http.dart' as http;
import 'package:http/io_client.dart';

import '../../globals.dart';
import '../../network/direct_http_client.dart';
import '../../network/network_proxy.dart';
import '../../network/reloadable_http_client.dart';
import '../../videos/models/music_metadata.dart';
import '../models/music_lyrics.dart';
import '../models/music_lyrics_match.dart';
import '../models/music_search_text.dart';
import 'lrc_lyrics.dart';
import 'music_lyrics_preferences.dart';

const _source = 'LRCLIB';
const _host = 'lrclib.net';
const _searchPath = '/api/search';
const _maxSearchResponseBytes = 2 * 1024 * 1024;
const _maxSearchResults = 20;
const _maxCandidateDuration = Duration(days: 365);
const _timeout = Duration(seconds: 12);
final _videoId = RegExp(r'^[a-zA-Z0-9_-]{11}$');
final _lrclib = LrclibMusicLyricsService();

Future<MusicLyrics> loadMusicLyrics(
    MusicMetadata track, int? durationSeconds, String videoId,
    {bool Function()? isPlaybackCurrent, Future<void>? retired}) {
  return _withLrclibConsent(
    const MusicLyrics.unavailable(),
    () => _videoId.hasMatch(videoId) && (isPlaybackCurrent?.call() ?? true),
    (isCurrent) => _lrclib.load(track, durationSeconds,
        isCurrent: isCurrent, retired: retired),
  );
}

Future<List<MusicLyricsMatch>> searchMusicLyrics({
  required String trackName,
  required String artistName,
  required String albumName,
  required int? durationSeconds,
  required bool Function() isCurrent,
  MusicMetadata? originalTrack,
}) {
  return _withLrclibConsent(
    const <MusicLyricsMatch>[],
    isCurrent,
    (isCurrent) => _lrclib.search(
      trackName: trackName,
      artistName: artistName,
      albumName: albumName,
      durationSeconds: durationSeconds,
      isCurrent: isCurrent,
      originalTrack: originalTrack,
    ),
  );
}

Future<T> _withLrclibConsent<T>(
  T unavailable,
  bool Function() isRequestCurrent,
  Future<T> Function(bool Function()) run,
) async {
  if (!isRequestCurrent() || !isLrclibEnabled()) return unavailable;
  final database = db;
  final profile = database.profileId;
  final consent = lrclibPreferenceRevision.value;
  final proxy = NetworkProxy.instance;
  final config = proxy.config;
  return run(() {
    return isRequestCurrent() &&
        identical(db, database) &&
        db.profileId == profile &&
        lrclibPreferenceRevision.value == consent &&
        !proxy.isChanging &&
        identical(proxy.config, config) &&
        isLrclibEnabled();
  });
}

void _validateDestination(Uri uri) {
  if (uri.scheme != 'https' ||
      uri.host != _host ||
      uri.port != 443 ||
      uri.path != _searchPath ||
      uri.userInfo.isNotEmpty ||
      uri.hasFragment) {
    throw const MusicLyricsRequestException();
  }
}

http.Client _client() => IOClient(ReloadableHttpClient(() {
      final client = createDirectHttpClient()..connectionTimeout = _timeout;
      NetworkProxy.instance.configureClient(client,
          validateDestination: _validateDestination,
          requireValidCertificate: true);
      return client;
    }));

/// Safe to show as a generic retry state. Provider URLs and bodies stay out of
/// diagnostics. The provider sees only the recording's public music metadata.
class MusicLyricsRequestException implements Exception {
  const MusicLyricsRequestException();
}

class LrclibMusicLyricsService {
  final http.Client Function() _createClient;
  final DateTime Function() _now;
  Completer<void>? _active;
  DateTime? _retryAfter;

  LrclibMusicLyricsService({
    http.Client Function()? createClient,
    DateTime Function()? now,
  })  : _createClient = createClient ?? _client,
        _now = now ?? DateTime.now;

  Future<MusicLyrics> load(MusicMetadata track, int? playbackSeconds,
      {required bool Function() isCurrent, Future<void>? retired}) async {
    const unavailable = MusicLyrics.unavailable();
    final artists =
        _lyricsArtists(track.artist, track.artistCredits.map((c) => c.name));
    final title =
        _lyricsTitle(track.title, track.artist, artists.firstOrNull ?? '');
    if (title.isEmpty) return unavailable;
    final album = _label(track.album);
    final duration =
        playbackSeconds != null && playbackSeconds > 0 ? playbackSeconds : null;
    final matches = _AutomaticLyricsMatch(title, artists, album, duration);
    var readerRetired = false;
    retired?.then((_) => readerRetired = true);
    bool current() => !readerRetired && isCurrent();
    final queries = _lyricsQueries(title, artists, track.artist, album);
    final songOnly = _searchUri(title, '', '');
    for (final uri in [
      if (artists.isNotEmpty) queries.first,
      songOnly,
      if (artists.isNotEmpty) ...queries.skip(1),
    ]) {
      if (!current()) return unavailable;
      final bySongOnly = uri == songOnly;
      try {
        await _request<void>(uri, _maxSearchResponseBytes, null, current,
            (json) => matches.consider(json, bySongOnly: bySongOnly),
            retired: retired);
      } on MusicLyricsRequestException {
        if (matches.lyrics.kind == MusicLyricsKind.unavailable) rethrow;
        break;
      }
      if (matches.canStop || (bySongOnly && matches.canUseSongOnlyMatch)) break;
    }
    return current() ? matches.lyrics : unavailable;
  }

  Future<List<MusicLyricsMatch>> search({
    required String trackName,
    required String artistName,
    required String albumName,
    required int? durationSeconds,
    required bool Function() isCurrent,
    MusicMetadata? originalTrack,
  }) async {
    const unavailable = <MusicLyricsMatch>[];
    // Only the unchanged artist field represents the catalog credits.
    final credits = originalTrack != null &&
            artistName.trim().isNotEmpty &&
            artistName == originalTrack.artist
        ? originalTrack.artistCredits.map((credit) => credit.name)
        : const <String>[];
    final artists = _lyricsArtists(artistName, credits);
    final lead = artists.firstOrNull ?? '';
    final title = _lyricsTitle(trackName, artistName, lead);
    final album = _label(albumName);
    if (title.isEmpty) return unavailable;
    final titleKey = _key(title);
    final albumKey = _key(album);
    final artistMatch = _LyricsArtistMatch(artists);
    final ids = <int>{};
    final choices = <({MusicLyricsMatch match, List<num> rank})>[];
    var confirmed = false;

    void consider(Object json) {
      if (json is! List) throw const MusicLyricsRequestException();
      for (final entry in json.take(_maxSearchResults)) {
        if (entry is! Map<String, dynamic>) continue;
        final result = _recordMetadata(entry);
        if (result == null ||
            result.duration > _maxCandidateDuration.inSeconds ||
            ids.contains(result.id)) {
          continue;
        }
        final distance = durationSeconds == null
            ? null
            : (result.duration - durationSeconds).abs();
        final canSync = distance != null && distance <= 2;
        final lyrics = _parseLyrics(entry, canSync ? durationSeconds : null);
        if (lyrics.kind == MusicLyricsKind.unavailable) continue;
        ids.add(result.id);
        final sameTitle =
            _key(_lyricsTitle(result.title, result.artist, lead)) == titleKey;
        final creditRank = artistMatch.rank(result.artist);
        final sameAlbum = albumKey.isNotEmpty && _key(result.album) == albumKey;
        final related = sameTitle || creditRank != null;
        if (sameTitle &&
            (artists.isEmpty || creditRank == 0) &&
            (album.isEmpty || sameAlbum) &&
            (distance == null || canSync)) {
          confirmed = true;
        }
        choices.add((
          match: MusicLyricsMatch(
            id: result.id,
            trackName: result.title,
            artistName: result.artist,
            albumName: result.album,
            duration: Duration(
                microseconds:
                    (result.duration * Duration.microsecondsPerSecond).round()),
            lyrics: lyrics,
          ),
          // Within the right song and lead, prefer a matching length and
          // release, then the full credits. Break ties in provider order.
          rank: [
            sameTitle ? 0 : 1,
            creditRank == 1 ? 0 : creditRank ?? 3,
            related && distance != null && !canSync ? 1 : 0,
            related && album.isNotEmpty && !sameAlbum ? 1 : 0,
            creditRank ?? 3,
            related ? distance ?? 0 : 0,
            choices.length,
          ],
        ));
      }
    }

    final queries = artists.isEmpty
        ? [_searchUri(title, '', album)]
        : _lyricsQueries(title, artists, artistName, album);
    for (final uri in queries) {
      if (!isCurrent()) return unavailable;
      try {
        await _request<void>(
            uri, _maxSearchResponseBytes, null, isCurrent, consider);
      } on MusicLyricsRequestException {
        if (choices.isEmpty) rethrow;
        break;
      }
      if (confirmed) break;
    }
    if (!isCurrent()) return unavailable;
    choices.sort((a, b) {
      for (var index = 0; index < a.rank.length; index++) {
        final order = a.rank[index].compareTo(b.rank[index]);
        if (order != 0) return order;
      }
      return 0;
    });
    return List.unmodifiable(
        choices.take(_maxSearchResults).map((choice) => choice.match));
  }

  Future<T> _request<T>(
    Uri uri,
    int maxResponseBytes,
    T unavailable,
    bool Function() isCurrent,
    T Function(Object) decode, {
    Future<void>? retired,
  }) async {
    if (!isCurrent()) return unavailable;
    // A replacement reader can mount before the previous one is disposed.
    while (_active != null && retired != null) {
      final canceled = await Future.any([
        _active!.future.then((_) => false),
        retired.then((_) => true),
      ]);
      if (canceled || !isCurrent()) return unavailable;
    }
    final retryAfter = _retryAfter;
    if (_active != null ||
        (retryAfter != null && _now().isBefore(retryAfter))) {
      throw const MusicLyricsRequestException();
    }
    final active = _active = Completer<void>();
    http.Client? client;
    try {
      _validateDestination(uri);
      if (!isCurrent()) return unavailable;
      client = _createClient();
      final request = _get(client, uri, maxResponseBytes, isCurrent);
      final response = retired == null
          ? request
          : Future.any([request, retired.then((_) => null)]);
      final payload = await response.timeout(_timeout);
      return !isCurrent() || payload == null ? unavailable : decode(payload);
    } catch (_) {
      if (!isCurrent()) return unavailable;
      throw const MusicLyricsRequestException();
    } finally {
      client?.close();
      _active = null;
      active.complete();
    }
  }

  Future<Object?> _get(http.Client client, Uri uri, int maxResponseBytes,
      bool Function() isCurrent) async {
    final request = http.Request('GET', uri)
      ..followRedirects = false
      ..headers['accept'] = 'application/json'
      ..headers['user-agent'] =
          'Videre/${packageInfo?.version ?? 'development'} (https://github.com/DVBeckwitt/Videre)';
    final response = await client.send(request);
    if (response.statusCode == 429 || response.statusCode == 503) {
      _recordCooldown(response.headers['retry-after']);
    }
    if (!isCurrent() ||
        response.statusCode != 200 ||
        (response.contentLength ?? 0) > maxResponseBytes ||
        response.headers['content-type']
                ?.split(';')
                .first
                .trim()
                .toLowerCase() !=
            'application/json') {
      await response.stream.listen(null).cancel();
      if (!isCurrent() || response.statusCode == 404) return null;
      throw const MusicLyricsRequestException();
    }
    final bytes = BytesBuilder(copy: false);
    await for (final chunk in response.stream) {
      if (!isCurrent()) return null;
      if (bytes.length + chunk.length > maxResponseBytes) {
        throw const MusicLyricsRequestException();
      }
      bytes.add(chunk);
    }
    final json = jsonDecode(utf8.decode(bytes.takeBytes()));
    if (json == null) {
      throw const MusicLyricsRequestException();
    }
    return json;
  }

  void _recordCooldown(String? header) {
    final now = _now();
    int? seconds;
    if (header != null) {
      seconds = int.tryParse(header.trim());
      if (seconds == null) {
        try {
          seconds = HttpDate.parse(header).difference(now).inSeconds + 1;
        } catch (_) {
          // Use a short delay even if the provider omits a usable value.
        }
      }
    }
    _retryAfter = now.add(Duration(seconds: (seconds ?? 5).clamp(1, 31536000)));
  }
}

const _uploadLabel =
    r'(?:official(?: music)? (?:video|audio)|music video|official lyrics?(?: video)?|lyrics?(?: video)?|visuali[sz]er|(?:hd|4k)(?: remaster(?:ed)?)?)';
final _uploadSuffix = RegExp(
    r'(?:\s*\(\s*' +
        _uploadLabel +
        r'\s*\)|\s*\[\s*' +
        _uploadLabel +
        r'\s*\]|\s+[-–—|]\s*' +
        _uploadLabel +
        r')\s*$',
    caseSensitive: false);
final _artistSuffix =
    RegExp(r'(?:\s+[-–—]\s+Topic|VEVO)$', caseSensitive: false);
final _featuredByline = RegExp(r'\s+(?:[\[(]\s*)?(?:feat(?:uring)?|ft)\.?\s+',
    caseSensitive: false);
const _creditJoin =
    r'(?:\s*[,;&+]\s*|\s+(?:and|with|x|feat(?:uring)?\.?|ft\.?)\s+)';
final _separator = RegExp(r'\s+[-–—]\s+');
final _spaces = RegExp(r'\s+');
final _dashes = RegExp(r'[‐‑–—−]');
final _releaseVersion = RegExp(
    r'(?:\s*[\[(]\s*|\s+-\s+)(live|acoustic|remix|instrumental|cover|karaoke|demo|sped up|slowed)\b(.*?)\s*[\])]?$');
final _alternateArtist = RegExp(r'\b(?:tribute|karaoke|cover band)\b');
final _creditSeparator = RegExp('(?:${_featuredByline.pattern}|$_creditJoin)');
final _creditCloser = RegExp(r'\s*[\])]$');
final _lyricsWord = RegExp(r'[\p{L}\p{M}\p{N}]+', unicode: true);

String _label(Object? value) => value is String && value.length <= 320
    ? cleanLyricsText(value).replaceAll(_spaces, ' ')
    : '';

String _key(String value) => normalizeMusicSearchText(value)
    .replaceAll('’', "'")
    .replaceAll(_dashes, '-');

Uri _searchUri(String title, String artist, String album) =>
    Uri.https(_host, _searchPath, {
      'track_name': title,
      if (artist.isNotEmpty) 'artist_name': artist,
      if (album.isNotEmpty) 'album_name': album,
    });

(String, String) _recordingLabels(String rawTitle, String rawArtist) {
  var title = _label(rawTitle);
  var artist = _artistLabel(rawArtist);
  while (_uploadSuffix.hasMatch(title)) {
    title = title.replaceFirst(_uploadSuffix, '').trim();
  }
  final separator = _separator.firstMatch(title);
  if (separator != null) {
    final prefix = title.substring(0, separator.start);
    if (_key(prefix).replaceAll(' ', '') == _key(artist).replaceAll(' ', '')) {
      title = title.substring(separator.end).trim();
      artist = prefix.trim();
    }
  }
  return (title, artist);
}

String _lyricsTitle(String rawTitle, String rawByline, String lead) =>
    _recordingLabels(_recordingLabels(rawTitle, rawByline).$1, lead).$1;

String _artistLabel(String value) =>
    _label(value).replaceFirst(_artistSuffix, '').trim();

List<String> _lyricsArtists(String rawByline,
    [Iterable<String> credits = const []]) {
  final names = <String, String>{};
  void add(String value) {
    final label = _artistLabel(value);
    if (label.isNotEmpty) names.putIfAbsent(_key(label), () => label);
  }

  // Catalog and saved tracks can carry up to 64 structured credits.
  for (final credit in credits.take(64)) {
    add(credit);
  }
  final byline = _artistLabel(rawByline);
  final feature = _featuredByline.firstMatch(byline);
  // Some catalogs synthesize a single credit from the flat uploader byline.
  if (names.isNotEmpty &&
      (names.length != 1 ||
          !names.containsKey(_key(byline)) ||
          feature == null)) {
    return names.values.toList(growable: false);
  }
  if (feature == null) {
    add(byline);
  } else {
    names.clear();
    add(byline.substring(0, feature.start));
    var guest = byline.substring(feature.end);
    final marker = feature.group(0)!;
    if ((marker.contains('(') && guest.endsWith(')')) ||
        (marker.contains('[') && guest.endsWith(']'))) {
      guest = guest.substring(0, guest.length - 1);
    }
    add(guest);
  }
  return names.values.toList(growable: false);
}

List<Uri> _lyricsQueries(
    String title, List<String> artists, String rawByline, String album) {
  final lead = artists.firstOrNull ?? '';
  final byline = _artistLabel(rawByline);
  final combined = artists.length < 2
      ? ''
      : _LyricsArtistMatch(artists).rank(byline) == 0
          ? byline
          : _label(artists.join(', '));
  return {
    _searchUri(title, lead, ''),
    if (album.isNotEmpty) _searchUri(title, lead, album),
    if (combined.isNotEmpty && _key(combined) != _key(lead))
      _searchUri(title, combined, ''),
    if (artists.length > 1) _searchUri(title, artists[1], album),
  }.toList(growable: false);
}

class _LyricsArtistMatch {
  _LyricsArtistMatch(List<String> artists)
      : _keys = artists.map(_key).toList(growable: false) {
    _combined = _keys.length > 1 && _keys.join(',').length <= 320
        ? RegExp('^${_keys.map(RegExp.escape).join(_creditJoin)}' r'$')
        : null;
  }

  final List<String> _keys;
  late final RegExp? _combined;

  int? rank(String rawArtist) {
    if (_keys.isEmpty) return null;
    final key = _key(_artistLabel(rawArtist));
    if (_keys.length == 1) return key == _keys.first ? 0 : null;
    if (_combined?.hasMatch(key) == true ||
        _combined?.hasMatch(_lyricsArtists(rawArtist).map(_key).join(', ')) ==
            true) {
      return 0;
    }
    if (key == _keys.first) return 1;
    return _keys.contains(key) ? 2 : null;
  }

  bool conflictsWith(String rawArtist) {
    final key = _key(_artistLabel(rawArtist));
    if (_alternateArtist.hasMatch(key)) return true;
    final separators = _creditSeparator.allMatches(key).toList(growable: false);
    if (separators.isEmpty) return false;
    final ends = <int>{};
    for (final end in [
      for (final separator in separators) separator.start,
      key.length
    ]) {
      ends.add(end);
      if (_creditCloser.firstMatch(key.substring(0, end)) case final closer?) {
        ends.add(closer.start);
      }
    }
    return [
      0,
      for (final separator in separators) separator.end
    ].any((start) => _keys.any((credit) =>
        key.startsWith(credit, start) && ends.contains(start + credit.length)));
  }
}

const _unmatchedArtistRank = 3;
typedef _LyricsRank = ({int album, int artist, num difference});

class _AutomaticLyricsMatch {
  _AutomaticLyricsMatch(
      String title, List<String> artists, String album, this._duration)
      : _titleKey = _key(title),
        _lead = artists.firstOrNull ?? '',
        _hasMultipleArtists = artists.length > 1,
        _artistMatch = _LyricsArtistMatch(artists),
        _albumKey = _key(album);

  final String _titleKey;
  final String _lead;
  final bool _hasMultipleArtists;
  final _LyricsArtistMatch _artistMatch;
  final String _albumKey;
  final int? _duration;
  final _ids = <int>{};
  final _nearbyInstrumentals = <({String artist, bool sameAlbum})>{};
  MusicLyrics _best = const MusicLyrics.unavailable();
  String? _bestArtist;
  _LyricsRank? _rank;
  bool _conflicting = false;
  bool _acceptedSongOnlyMatch = false;

  bool get _ambiguous {
    if (_conflicting) return true;
    final rank = _rank;
    if (rank == null || rank.artist != _unmatchedArtistRank) return false;
    // A near-duration instrumental by a different artist can be the actual
    // recording. The vocal candidate needs a release match to rule it out.
    return _nearbyInstrumentals.any((other) =>
        other.artist != _bestArtist && (rank.album != 0 || other.sameAlbum));
  }

  MusicLyrics get lyrics =>
      _ambiguous ? const MusicLyrics.unavailable() : _best;

  bool get canStop {
    final rank = _rank;
    return rank != null &&
        !_conflicting &&
        // A lead-only result can be the solo version of a collaboration.
        (_albumKey.isEmpty
            ? rank.artist == 0
            : rank.album == 0 && rank.artist < 2) &&
        rank.difference <= 2;
  }

  bool get canUseSongOnlyMatch {
    final rank = _rank;
    return _acceptedSongOnlyMatch &&
        rank != null &&
        !_ambiguous &&
        rank.difference <= 2 &&
        // Refine an incomplete byline when there could be a fully credited duet.
        (!_hasMultipleArtists || rank.artist == 0);
  }

  void consider(Object json, {required bool bySongOnly}) {
    if (json is! List) throw const MusicLyricsRequestException();
    var valid = false;
    for (final entry in json.take(_maxSearchResults)) {
      if (entry is! Map<String, dynamic>) continue;
      final record = _recordMetadata(entry);
      if (record == null) continue;
      valid = true;
      _consider(entry, record, bySongOnly: bySongOnly);
    }
    if (json.isNotEmpty && !valid) throw const MusicLyricsRequestException();
  }

  void _consider(Map<String, dynamic> entry, _RecordMetadata record,
      {required bool bySongOnly}) {
    final title = _lyricsTitle(record.title, record.artist, _lead);
    if (_key(title) != _titleKey ||
        _ids.contains(record.id) ||
        record.duration > _maxCandidateDuration.inSeconds) {
      return;
    }
    final artist = _artistMatch.rank(record.artist);
    final album = _key(record.album);
    final sameAlbum = _albumKey.isNotEmpty && album == _albumKey;
    if (!sameAlbum && _differentReleaseVersion(album)) return;
    final duration = _duration;
    final difference =
        duration == null ? null : (duration - record.duration).abs();
    final canSync = difference != null && difference <= 2;
    final instrumental = entry['instrumental'] == true;
    final conflictingArtist =
        artist == null && _artistMatch.conflictsWith(record.artist);
    if (instrumental && canSync && !conflictingArtist) {
      _nearbyInstrumentals.add(
          (artist: _key(_artistLabel(record.artist)), sameAlbum: sameAlbum));
    }
    // A title-only match can recover a catalog listing credited to an uploader.
    // Require the recording's length and exclude conflicting collaborations.
    if (artist == null && (!bySongOnly || !canSync || conflictingArtist)) {
      return;
    }
    // A guest-only listing needs both independent checks to identify the
    // recording. Require the known release for a lead-only alternate byline.
    if ((artist == 2 && (!sameAlbum || !canSync)) ||
        (artist == 1 && _albumKey.isNotEmpty && !sameAlbum)) {
      return;
    }
    if (!canSync &&
        (sameAlbum
            ? difference != null && difference > 5
            : duration != null || _albumKey.isNotEmpty || artist != 0)) {
      return;
    }
    if (instrumental &&
        (artist == null ||
            (!sameAlbum && (_albumKey.isNotEmpty || artist != 0)) ||
            (!canSync && (duration != null || artist != 0 || !sameAlbum)))) {
      return;
    }
    final rank = (
      album: sameAlbum ? 0 : 1,
      artist: artist ?? _unmatchedArtistRank,
      difference: difference ?? 0,
    );
    final previous = _rank;
    final comparison = previous == null ? -1 : _compare(rank, previous);
    if (comparison > 0) return;
    final candidate = _parseLyrics(entry, canSync ? duration : null);
    if (candidate.kind == MusicLyricsKind.unavailable) return;
    _ids.add(record.id);
    if (bySongOnly) _acceptedSongOnlyMatch = true;
    if (comparison == 0) {
      if ((_best.kind == MusicLyricsKind.instrumental) !=
              (candidate.kind == MusicLyricsKind.instrumental) ||
          !_sameLyricWords(_best, candidate)) {
        _conflicting = true;
      }
      if (candidate.kind == MusicLyricsKind.synced) {
        _best = candidate;
        _bestArtist = _key(_artistLabel(record.artist));
      }
    } else {
      _rank = rank;
      _best = candidate;
      _bestArtist = _key(_artistLabel(record.artist));
      _conflicting = false;
    }
  }

  bool _differentReleaseVersion(String album) {
    final candidate = _releaseVersion.firstMatch(album);
    final expectedAlbum = _releaseVersion.firstMatch(_albumKey);
    if (candidate == null) return expectedAlbum != null;
    final expected = expectedAlbum ?? _releaseVersion.firstMatch(_titleKey);
    final candidateDetail = candidate.group(2)?.trim() ?? '';
    final expectedDetail = expected?.group(2)?.trim() ?? '';
    return candidate.group(1) != expected?.group(1) ||
        (candidateDetail.isNotEmpty &&
            expectedDetail.isNotEmpty &&
            candidateDetail != expectedDetail);
  }

  static int _compare(_LyricsRank first, _LyricsRank second) {
    final artist = first.artist.compareTo(second.artist);
    if (artist != 0) return artist;
    final album = first.album.compareTo(second.album);
    return album != 0 ? album : first.difference.compareTo(second.difference);
  }
}

Iterable<String> _lyricWords(MusicLyrics lyrics) sync* {
  final text = lyrics.text;
  final lines =
      text == null ? lyrics.cues.map((cue) => cue.text) : text.split('\n');
  for (final line in lines) {
    for (final word in _lyricsWord.allMatches(normalizeMusicSearchText(line))) {
      yield word.group(0)!;
    }
  }
}

bool _sameLyricWords(MusicLyrics first, MusicLyrics second) {
  // Repeated timestamps can share a single cue string. Bound the expanded
  // text before normalizing or walking the words on the UI isolate.
  var remaining = 2 * maxLyricsCharacters;
  for (final lyrics in [first, second]) {
    remaining -= lyrics.text?.length ?? 0;
    for (final cue in lyrics.cues) {
      remaining -= cue.text.length;
    }
    if (remaining < 0) return false;
  }
  final left = _lyricWords(first).iterator;
  final right = _lyricWords(second).iterator;
  while (left.moveNext()) {
    if (!right.moveNext() || left.current != right.current) return false;
  }
  return !right.moveNext();
}

typedef _RecordMetadata = ({
  int id,
  String title,
  String artist,
  String album,
  num duration,
});

_RecordMetadata? _recordMetadata(Map<String, dynamic> record) {
  final id = record['id'];
  final length = record['duration'];
  final title = _label(record['trackName'] ?? record['name']);
  final artist = _label(record['artistName']);
  if (id is! int ||
      id <= 0 ||
      title.isEmpty ||
      artist.isEmpty ||
      length is! num ||
      !length.isFinite ||
      length <= 0 ||
      record['instrumental'] is! bool) {
    return null;
  }
  return (
    id: id,
    title: title,
    artist: artist,
    album: _label(record['albumName']),
    duration: length,
  );
}

MusicLyrics _parseLyrics(Map<String, dynamic> record, int? playbackSeconds) {
  if (record['instrumental'] == true) {
    return const MusicLyrics.instrumental(source: _source);
  }
  final synced = record['syncedLyrics'];
  final (:lines, :wordsByCue, :displayTextByCue, :breakStarts) =
      parseEnhancedLrc(
    synced is String ? synced : null,
    playbackDuration:
        playbackSeconds == null ? null : Duration(seconds: playbackSeconds),
  );
  if (lrcFitsDuration(lines, playbackSeconds)) {
    return MusicLyrics.synced(lines,
        source: _source,
        wordsByCue: wordsByCue,
        displayTextByCue: displayTextByCue,
        breakStarts: breakStarts);
  }
  final plain = record['plainLyrics'];
  final text = cleanLyricsText(plain is String ? plain : null);
  if (text.isNotEmpty) return MusicLyrics.plain(text, source: _source);
  final fallback = lines.isEmpty && synced is String ? parseLrc(synced) : lines;
  if (fallback.isEmpty) return const MusicLyrics.unavailable();
  // Multiple timestamps on one LRC line can repeat a long string thousands
  // of times. Keep all the words while avoiding a large joined allocation.
  var size = fallback.length - 1;
  for (final line in fallback) {
    size += line.text.length;
    if (size > maxLyricsCharacters) {
      return MusicLyrics.plainCues(fallback, source: _source);
    }
  }
  return MusicLyrics.plain(fallback.map((line) => line.text).join('\n'),
      source: _source);
}
