import 'dart:async';
import 'dart:convert';
import 'dart:typed_data';

import 'package:http/http.dart' as http;
import 'package:http/io_client.dart';
import 'package:unorm_dart/unorm_dart.dart' as unicode;

import '../../network/direct_http_client.dart';
import '../../network/http_request_cancellation.dart';
import '../../network/network_proxy.dart';

/// Flow's SimilarRadioSongs, MusicSimilarity and OpenMusicSource at 80a3ee12.
typedef SimilarRecording = ({String artist, String title});

String _matchKey(String value) => unicode
    .nfd(value.trim().toLowerCase())
    .replaceAll(RegExp(r'\p{Mn}+', unicode: true), '')
    .replaceAll(RegExp(r'\s+'), ' ');

SimilarRecording _key(SimilarRecording song) =>
    (artist: _matchKey(song.artist), title: _matchKey(song.title));

List<SimilarRecording> similarRadioCandidates(Iterable<SimilarRecording> songs,
    {required Iterable<SimilarRecording> known,
    required Iterable<String> hiddenArtists}) {
  final seen = known.map(_key).toSet();
  final hidden = hiddenArtists.map(_matchKey).toSet();
  return songs
      .where((song) =>
          !hidden.contains(_matchKey(song.artist)) && seen.add(_key(song)))
      .take(3)
      .toList();
}

typedef _LabsRecording = ({String mbid, SimilarRecording song});

String? _text(Object? value) =>
    value is String && value.trim().isNotEmpty && value.length <= 512
        ? value.trim()
        : null;

List<_LabsRecording> _labsRecordings(Object? json) {
  if (json is! List) throw const FormatException('Invalid recordings.');
  return [
    for (final row in json.whereType<Map>().take(256))
      if ((_text(row['artist_credit_name']), _text(row['recording_name']))
          case (final String artist, final String title))
        (
          mbid: _text(row['recording_mbid']) ?? '',
          song: (artist: artist, title: title)
        )
  ];
}

List<SimilarRecording> _spreadByArtist(
    Iterable<SimilarRecording> songs, int limit) {
  final seen = <SimilarRecording>{};
  final groups = <String, List<SimilarRecording>>{};
  for (final song in songs) {
    final key = _key(song);
    if (seen.add(key)) (groups[key.artist] ??= []).add(song);
  }
  final result = <SimilarRecording>[];
  for (var round = 0; result.length < limit; round++) {
    final before = result.length;
    for (final group in groups.values) {
      if (round < group.length) result.add(group[round]);
      if (result.length == limit) break;
    }
    if (result.length == before) break;
  }
  return result;
}

typedef _LookupKey = ({Object scope, SimilarRecording seed, int proxy});
typedef _CachedSongs = ({List<SimilarRecording> songs, DateTime at});

final class _SimilarLookup {
  final listeners = <bool Function()>{};
  late final Future<List<SimilarRecording>> result;
  bool get current => listeners.any((check) => check());
}

/// Only names and public recording identifiers cross this boundary. External
/// requests use a dedicated client without Invidious cookies or credentials.
final class MusicSimilarityProvider {
  static const _labs = 'labs.api.listenbrainz.org';
  static const _lastFm = 'ws.audioscrobbler.com';
  static const _algorithm =
      'session_based_days_7500_session_300_contribution_5_threshold_15_limit_50_skip_30_top_n_listeners_1000';
  final String _lastFmKey;
  final http.Client Function() _createClient;
  final DateTime Function() _now;
  final Duration _timeout;
  final _entries = <_LookupKey, _CachedSongs>{};
  final _pending = <_LookupKey, _SimilarLookup>{};

  MusicSimilarityProvider({
    String lastFmKey = const String.fromEnvironment('VIDERE_LASTFM_API_KEY'),
    http.Client Function()? createClient,
    DateTime Function()? now,
    Duration timeout = const Duration(seconds: 5),
  })  : _lastFmKey = lastFmKey.trim(),
        _now = now ?? DateTime.now,
        _timeout = timeout,
        _createClient = createClient ?? _client;

  static void _validate(Uri uri) {
    if (uri.scheme != 'https' ||
        uri.port != 443 ||
        uri.userInfo.isNotEmpty ||
        uri.hasFragment ||
        !const {_labs, _lastFm}.contains(uri.host)) {
      throw const FormatException('Unknown similarity service.');
    }
  }

  static http.Client _client() {
    final client = createDirectHttpClient();
    NetworkProxy.instance.configureClient(client,
        requireValidCertificate: true, validateDestination: _validate);
    return IOClient(client);
  }

  Future<List<SimilarRecording>> similarTracks(SimilarRecording seed,
      {required Object scope, required bool Function() isCurrent}) async {
    final proxy = NetworkProxy.instance;
    final revision = proxy.revision;
    final cancellation = HttpRequestCancellation.current;
    bool current() =>
        !proxy.isChanging &&
        proxy.revision == revision &&
        cancellation?.isCancelled != true &&
        isCurrent();
    if (!current() || _text(seed.artist) == null || _text(seed.title) == null) {
      return const [];
    }
    final key = (scope: scope, seed: _key(seed), proxy: revision);
    final cached = _entries.remove(key);
    if (cached != null &&
        _now().difference(cached.at) < const Duration(hours: 6)) {
      _entries[key] = cached;
      return cached.songs;
    }
    final pending = _pending[key];
    if (pending == null && _pending.length >= 4) return const [];
    final lookup = pending ?? _SimilarLookup();
    lookup.listeners.add(current);
    if (pending == null) {
      _pending[key] = lookup;
      lookup.result = _load(seed, () => lookup.current).then((answer) {
        if (answer != null && lookup.current) {
          if (_entries.length >= 64) _entries.remove(_entries.keys.first);
          final songs = List<SimilarRecording>.unmodifiable(answer);
          _entries[key] = (songs: songs, at: _now());
          return songs;
        }
        return const <SimilarRecording>[];
      }).whenComplete(() => _pending.remove(key));
    }
    try {
      final result = await lookup.result;
      return current() ? result : const [];
    } finally {
      lookup.listeners.remove(current);
    }
  }

  Future<List<SimilarRecording>?> _load(
      SimilarRecording seed, bool Function() current) async {
    List<SimilarRecording>? empty;
    if (_lastFmKey.isNotEmpty && current()) {
      try {
        final json = await _request(
            Uri.https(_lastFm, '/2.0/', {
              'method': 'track.getSimilar',
              'artist': seed.artist,
              'track': seed.title,
              'api_key': _lastFmKey,
              'format': 'json',
              'limit': '20',
              'autocorrect': '1'
            }),
            current);
        if (json case {'similartracks': {'track': final List tracks}}) {
          final songs = [
            for (final row in tracks.whereType<Map>().take(20))
              if (row['artist'] case {'name': final String name})
                if ((_text(name), _text(row['name']))
                    case (final String artist, final String title))
                  (artist: artist, title: title)
          ];
          if (songs.isNotEmpty) return songs;
          empty = const [];
        }
      } on Exception {
        // An unavailable optional source falls through to the open dataset.
      }
    }
    if (!current()) return null;
    try {
      final rows = _labsRecordings(await _request(
          Uri.https(_labs, '/recording-search/json',
              {'query': '${seed.artist} ${seed.title}'}),
          current));
      final wanted = _key(seed);
      final artistMatches = rows.where((row) =>
          row.mbid.isNotEmpty &&
          _matchKey(row.song.artist).contains(wanted.artist));
      final match = artistMatches
              .where((row) => _matchKey(row.song.title) == wanted.title)
              .firstOrNull ??
          artistMatches.firstOrNull;
      if (match == null) return const [];
      if (!current()) return null;
      final similar = _labsRecordings(await _request(
          Uri.https(_labs, '/similar-recordings/json'), current,
          body: [
            {
              'recording_mbids': [match.mbid],
              'algorithm': _algorithm
            }
          ]));
      return _spreadByArtist(
          similar.where((row) => row.mbid != match.mbid).map((row) => row.song),
          20);
    } on Exception {
      return empty;
    }
  }

  Future<Object?> _request(Uri uri, bool Function() current,
      {Object? body}) async {
    if (!current()) throw const HttpRequestCancelled();
    _validate(uri);
    final client = _createClient();
    final cancelled = Completer<Object?>();
    final monitor = Timer.periodic(const Duration(milliseconds: 100), (_) {
      if (!current() && !cancelled.isCompleted) {
        cancelled.completeError(const HttpRequestCancelled());
        client.close();
      }
    });
    Future<Object?> read() async {
      final request = http.Request(body == null ? 'GET' : 'POST', uri)
        ..followRedirects = false
        ..headers['accept'] = 'application/json'
        ..headers['user-agent'] =
            'Videre (https://github.com/DVBeckwitt/Videre)';
      if (body != null) {
        request.headers['content-type'] = 'application/json; charset=utf-8';
        request.body = jsonEncode(body);
      }
      if (!current()) throw const HttpRequestCancelled();
      final response = await client.send(request);
      const maxBytes = 256 * 1024;
      if (response.statusCode != 200 ||
          (response.contentLength ?? 0) > maxBytes) {
        throw const FormatException('Similarity service unavailable.');
      }
      final buffer = BytesBuilder(copy: false);
      await for (final chunk in response.stream) {
        if (!current()) throw const HttpRequestCancelled();
        if (buffer.length + chunk.length > maxBytes) {
          throw const FormatException('Similarity response too large.');
        }
        buffer.add(chunk);
      }
      return jsonDecode(utf8.decode(buffer.takeBytes()));
    }

    try {
      return await Future.any([cancelled.future, read()]).timeout(_timeout);
    } finally {
      monitor.cancel();
      client.close();
    }
  }
}
