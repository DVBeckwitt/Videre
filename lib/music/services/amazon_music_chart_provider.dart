import 'package:html/parser.dart' as html;
import 'package:intl/intl.dart';

import '../../network/http_request_cancellation.dart';
import '../models/ranked_music_chart.dart';
import 'music_chart_http.dart';

class AmazonMusicChartProvider implements RankedMusicChartProvider {
  AmazonMusicChartProvider({MusicChartHttp? transport})
      : _transport = transport ??
            MusicChartHttp(allowedOrigins: const {'https://soundcharts.com'});

  static final _global =
      Uri.https('soundcharts.com', '/en/charts/amazon/worldwide');
  static final _week = DateFormat("'Week of' MMMM d, yyyy", 'en_US');
  static final _songPath = RegExp(
    r'^/en/song/([0-9a-f]{8}(?:-[0-9a-f]{4}){3}-[0-9a-f]{12})$',
  );
  static final _masked = RegExp(r'^\?+$');

  final MusicChartHttp _transport;
  String? _publishedWeek;

  @override
  MusicChartProvider get provider => MusicChartProvider.amazonMusic;

  @override
  bool supportsMarket(String countryCode) =>
      countryCode.trim().toUpperCase() == 'GLOBAL';

  @override
  Uri? sourcePage(String countryCode) =>
      supportsMarket(countryCode) ? _global : null;

  @override
  String? editionLabel(String countryCode) {
    if (!supportsMarket(countryCode)) return null;
    final week = _publishedWeek;
    return week == null ? 'via Soundcharts' : '$week · via Soundcharts';
  }

  @override
  Future<List<MusicChartEntry>> fetch(String countryCode,
      {int limit = musicChartDefaultLimit,
      required bool Function() isCurrent}) async {
    if (!isCurrent()) throw const HttpRequestCancelled();
    if (!supportsMarket(countryCode)) {
      throw const MusicChartUnavailable(MusicChartFailure.unsupportedMarket);
    }
    if (limit <= 0) return const [];
    final page = await _transport.read(
      _global,
      accept: 'text/html',
      contentTypes: const {'text/html'},
      isCurrent: isCurrent,
    );
    if (!isCurrent()) throw const HttpRequestCancelled();
    const invalid = MusicChartUnavailable(MusicChartFailure.invalidResponse);
    final doc = html.parse(page);
    final header = doc.querySelector('.chart-hero__body');
    final heading = header?.querySelector('h1')?.text.trim();
    final week = header?.querySelector('.chart-page__subtitle')?.text.trim();
    if (heading != 'Amazon Charts - Global' ||
        week == null ||
        _week.tryParseStrict(week) == null) {
      throw invalid;
    }

    final list = doc.querySelector('.chart-panel__list');
    final rows = list?.querySelectorAll('a.rank');
    if (rows == null || rows.isEmpty) throw invalid;
    final entries = <MusicChartEntry>[];
    for (final row in rows.take(limit.clamp(1, musicChartMaximumLimit))) {
      final rank =
          int.tryParse(row.querySelector('.rank__position')?.text.trim() ?? '');
      final title = row.querySelector('.rank__name')?.text.trim();
      final artist = row.querySelector('.rank__artists')?.text.trim();
      final path = row.attributes['href'] ?? '';
      final id = _songPath.firstMatch(path)?.group(1);
      if (rank == null ||
          rank != entries.length + 1 ||
          title == null ||
          title.isEmpty ||
          _masked.hasMatch(title) ||
          artist == null ||
          artist.isEmpty ||
          _masked.hasMatch(artist) ||
          id == null) {
        throw invalid;
      }
      entries.add(MusicChartEntry(
        rank: rank,
        title: title,
        artist: artist,
        id: id,
        sourceUrl: _global.resolve(path),
      ));
    }
    _publishedWeek = week;
    return List.unmodifiable(entries);
  }
}
