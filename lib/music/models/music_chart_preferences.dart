import 'dart:convert';

import '../../settings/models/db/settings.dart';
import '../../utils/interfaces/db.dart';
import '../services/music_chart_providers.dart';

String musicChartProviderLabel(MusicChartProvider provider) =>
    switch (provider) {
      MusicChartProvider.youtubeMusic => 'YouTube Music',
      MusicChartProvider.spotify => 'Spotify',
      MusicChartProvider.appleMusic => 'Apple Music',
      MusicChartProvider.amazonMusic => 'Amazon Music',
    };

/// A profile's explicit chart source and last market at each external source.
/// The YouTube Music chart continues to follow the normal browsing country.
final class MusicChartPreferences {
  static const settingName = 'music-chart-preferences-v1';
  static const globalMarket = 'GLOBAL';
  static final _marketCode = RegExp(r'^(?:[A-Z]{2}|GLOBAL)$');

  final MusicChartProvider provider;
  final Map<MusicChartProvider, String> markets;
  final Map<MusicChartProvider, String> genres;

  const MusicChartPreferences(
      {this.provider = MusicChartProvider.youtubeMusic,
      this.markets = const {},
      this.genres = const {}});

  factory MusicChartPreferences.read(IDbClient owner) {
    final saved = owner.getSettings(settingName)?.value;
    if (saved == null || saved.length > 512) {
      return const MusicChartPreferences();
    }
    try {
      final value = jsonDecode(saved);
      if (value is Map) {
        final rawMarkets = value['markets'];
        final rawGenres = value['genres'];
        return MusicChartPreferences(
          provider: MusicChartProvider.values
                  .where((source) => source.name == value['provider'])
                  .firstOrNull ??
              MusicChartProvider.youtubeMusic,
          markets: {
            if (rawMarkets is Map)
              for (final source in MusicChartProvider.values)
                if (rawMarkets[source.name] case final String code
                    when _marketCode.hasMatch(code))
                  source: code,
          },
          genres: {
            if (rawGenres is Map)
              for (final source in MusicChartProvider.values)
                if (rawGenres[source.name] case final String genre
                    when genre.trim().isNotEmpty && genre.length <= 80)
                  source: genre,
          },
        );
      }
    } on FormatException {
      // An invalid optional setting falls back to the existing stock chart.
    }
    return const MusicChartPreferences();
  }

  MusicChartPreferences choose(MusicChartProvider source, {String? market}) =>
      MusicChartPreferences(
        provider: source,
        markets: {
          ...markets,
          if (market != null && _marketCode.hasMatch(market)) source: market,
        },
        genres: genres,
      );

  MusicChartPreferences chooseGenre(String? genre) => MusicChartPreferences(
        provider: provider,
        markets: markets,
        genres: {
          ...genres,
          if (genre != null) provider: genre,
        }..removeWhere((source, _) => source == provider && genre == null),
      );

  String? marketFor(RankedMusicChartProvider source, String browsingCountry) =>
      [
        if (markets[source.provider] case final market?) market,
        browsingCountry,
        globalMarket,
        'US',
      ].where(source.supportsMarket).firstOrNull;

  Future<void> save(IDbClient owner) => owner.saveSetting(SettingsValue(
      settingName,
      jsonEncode({
        'provider': provider.name,
        'markets': {
          for (final entry in markets.entries) entry.key.name: entry.value,
        },
        if (genres.isNotEmpty)
          'genres': {
            for (final entry in genres.entries) entry.key.name: entry.value,
          },
      })));
}
