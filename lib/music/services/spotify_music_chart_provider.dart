import 'dart:async';
import 'dart:convert';

import 'package:html/parser.dart' as html;

import '../../network/http_request_cancellation.dart';
import '../models/ranked_music_chart.dart';
import 'music_chart_http.dart';

class SpotifyMusicChartProvider implements RankedMusicChartProvider {
  SpotifyMusicChartProvider({MusicChartHttp? transport})
      : _transport = transport ??
            MusicChartHttp(allowedOrigins: const {'https://open.spotify.com'});

  static const _host = 'open.spotify.com';
  static const _playlistIds = {
    'GLOBAL': '37i9dQZEVXbMDoHDwVN2tF',
    'AU': '37i9dQZEVXbJPcfkRz0wJ0',
    'BR': '37i9dQZEVXbMXbN3EUUhlg',
    'CA': '37i9dQZEVXbKj23U1GF4IR',
    'DE': '37i9dQZEVXbJiZcmkrIHGU',
    'FR': '37i9dQZEVXbIPWwFssbupI',
    'GB': '37i9dQZEVXbLnolsZ8PSNw',
    'IN': '37i9dQZEVXbLZ52XmnySJg',
    'JP': '37i9dQZEVXbKXQ4mDTEBXq',
    'KR': '37i9dQZEVXbNxXF4SkHj9F',
    'MX': '37i9dQZEVXbO3qyFxbkOE1',
    'SG': '37i9dQZEVXbK4gjvS1FjPY',
    'TR': '37i9dQZEVXbIVYVBNw9D5K',
    'US': '37i9dQZEVXbLRQDuF5jeBp',
  };
  static final _trackUri = RegExp(r'^spotify:track:([A-Za-z0-9]{22})$');
  final MusicChartHttp _transport;

  static bool isPublishedTrack(MusicChartEntry entry) {
    final id = entry.id;
    return id != null &&
        _trackUri.hasMatch('spotify:track:$id') &&
        entry.sourceUrl == Uri.https(_host, '/track/$id');
  }

  @override
  MusicChartProvider get provider => MusicChartProvider.spotify;

  String? _playlistId(String market) =>
      _playlistIds[market.trim().toUpperCase()];

  @override
  bool supportsMarket(String countryCode) => _playlistId(countryCode) != null;

  @override
  Uri? sourcePage(String countryCode) => switch (_playlistId(countryCode)) {
        final id? => Uri.https(_host, '/playlist/$id'),
        null => null,
      };

  @override
  String? editionLabel(String countryCode) => null;

  @override
  Future<List<MusicChartEntry>> fetch(String countryCode,
      {int limit = musicChartDefaultLimit,
      required bool Function() isCurrent}) async {
    if (!isCurrent()) throw const HttpRequestCancelled();
    final playlistId = _playlistId(countryCode);
    if (playlistId == null) {
      throw const MusicChartUnavailable(MusicChartFailure.unsupportedMarket);
    }
    if (limit <= 0) return const [];

    // The public Spotify Top 50 embed publishes the ordered track list as
    // page data. Read the metadata already used to render the ranked rows.
    Future<List<MusicChartEntry>> read() async {
      final page = await _transport.read(
        Uri.https(_host, '/embed/playlist/$playlistId'),
        accept: 'text/html',
        contentTypes: const {'text/html'},
        isCurrent: isCurrent,
      );
      if (!isCurrent()) throw const HttpRequestCancelled();
      return _readChart(page, playlistId, limit);
    }

    final first = await read();
    if (limit < musicChartMaximumLimit ||
        first.length == musicChartMaximumLimit) {
      return first;
    }
    // Two editions can disagree on rank. Never splice them or cache a
    // truncated playlist as a completed Top 50.
    final List<MusicChartEntry> second;
    try {
      second = await read();
    } on MusicChartUnavailable catch (error) {
      throw MusicChartUnavailable(error.reason, partial: first);
    }
    if (second.length == musicChartMaximumLimit) return second;
    throw MusicChartUnavailable(MusicChartFailure.unavailable,
        partial: second.length >= first.length ? second : first);
  }

  // The Top 50 embed has track IDs but no covers. Only visible rows
  // request their own public oEmbed metadata, independently of playback.
  final _loadingCovers = <Future<void>>{};
  static const _coverConcurrency = 3;

  Future<MusicChartArtwork?> Function(bool Function()) _cover(String id) {
    MusicChartArtwork? cached;
    return (current) async {
      while (current() &&
          cached == null &&
          _loadingCovers.length >= _coverConcurrency) {
        await Future.any(_loadingCovers);
      }
      if (!current() || cached != null) return cached;
      final done = Completer<void>();
      _loadingCovers.add(done.future);
      try {
        final uri = Uri.https(_host, '/oembed', {
          'url': Uri.https(_host, '/track/$id').toString(),
        });
        final raw = await _transport.read(uri,
            accept: 'application/json',
            contentTypes: const {'application/json'},
            isCurrent: current);
        if (!current()) return null;
        if (jsonDecode(raw)
            case {
              'provider_name': 'Spotify',
              'type': 'rich',
              'thumbnail_url': final url,
            }) {
          cached = MusicChartArtwork.spotify(url);
        }
        return cached;
      } finally {
        _loadingCovers.remove(done.future);
        done.complete();
      }
    };
  }

  List<MusicChartEntry> _readChart(String page, String playlistId, int limit) {
    const invalid = MusicChartUnavailable(MusicChartFailure.invalidResponse);
    final data = html
        .parse(page)
        .querySelector('script#__NEXT_DATA__[type="application/json"]')
        ?.text;
    if (data == null) throw invalid;

    final Object? state;
    try {
      state = jsonDecode(data);
    } on FormatException {
      throw invalid;
    }
    if (state
        case {
          'props': {
            'pageProps': {
              'state': {
                'data': {
                  'entity': {
                    'type': 'playlist',
                    'uri': String uri,
                    'name': String name,
                    'subtitle': 'Spotify',
                    'trackList': List<Object?> tracks,
                  }
                }
              }
            }
          }
        }
        when uri == 'spotify:playlist:$playlistId' &&
            name.startsWith('Top 50 - ') &&
            tracks.isNotEmpty &&
            tracks.length <= musicChartMaximumLimit) {
      final ranked = <MusicChartEntry>[];
      for (final (index, track) in tracks.take(limit).indexed) {
        if (track
            case {
              'uri': String uri,
              'title': String title,
              'subtitle': String artists,
            } when title.trim().isNotEmpty && artists.trim().isNotEmpty) {
          if (_trackUri.firstMatch(uri)?.group(1) case final id?) {
            ranked.add(MusicChartEntry(
              rank: index + 1,
              id: id,
              title: title.trim(),
              artist: artists.trim(),
              sourceUrl: Uri.https(_host, '/track/$id'),
              lookupArtwork: _cover(id),
              durationSeconds: switch (track) {
                {'duration': final int milliseconds}
                    when milliseconds >= 1000 =>
                  milliseconds ~/ 1000,
                _ => null,
              },
            ));
            continue;
          }
        }
        throw invalid;
      }
      return List.unmodifiable(ranked);
    }
    throw invalid;
  }
}
