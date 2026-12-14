import 'package:clipious/l10n/generated/app_localizations.dart';
import 'package:clipious/globals.dart' show countryCodes;
import 'package:clipious/music/models/music_chart_preferences.dart';
import 'package:clipious/music/models/music_charts.dart';
import 'package:clipious/music/services/music_chart_providers.dart';
import 'package:clipious/utils/motion.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import 'music_top_chart.dart';

Future<String?> showExternalChartMarketPicker(BuildContext context,
    {required RankedMusicChartProvider source,
    required String current,
    required String browsingCountry}) {
  final locals = AppLocalizations.of(context)!;
  final markets = {
    current,
    browsingCountry,
    MusicChartPreferences.globalMarket,
    ...countryCodes.map((country) => country.code),
  }.where(source.supportsMarket);
  return _showChartChoice(context, locals.musicChartMarket, markets, current,
      (code) => musicChartCountryLabel(locals, code));
}

Future<T?> _showChartChoice<T>(BuildContext context, String title,
        Iterable<T> values, T selected, String Function(T) label) =>
    showDialog<T>(
      context: context,
      animationStyle: AppMotion.dialogStyle(context),
      builder: (context) => Shortcuts(
        shortcuts: const {
          SingleActivator(LogicalKeyboardKey.select): ActivateIntent(),
        },
        child: SimpleDialog(
          title: Text(title),
          children: [
            for (final value in values)
              ListTile(
                autofocus: value == selected,
                selected: value == selected,
                title: Text(label(value)),
                trailing: value == selected ? const Icon(Icons.check) : null,
                onTap: () => Navigator.of(context).pop(value),
              ),
          ],
        ),
      ),
    );

Future<String?> showMusicChartPicker(BuildContext context,
    {required String browsingCountry}) {
  final charts = [
    ...musicCharts.where((chart) => chart.countryCode == browsingCountry),
    ...musicCharts.where((chart) => chart.countryCode != browsingCountry),
  ];
  final locals = AppLocalizations.of(context)!;
  final colors = Theme.of(context).colorScheme;
  return showDialog<String>(
    context: context,
    animationStyle: AppMotion.dialogStyle(context),
    builder: (context) => Shortcuts(
      shortcuts: const {
        SingleActivator(LogicalKeyboardKey.select): ActivateIntent(),
      },
      child: SimpleDialog(
        title: Row(
          children: [
            Icon(Icons.leaderboard_outlined, color: colors.primary),
            const SizedBox(width: 12),
            Expanded(child: Text(locals.musicTopCharts)),
          ],
        ),
        children: [
          for (final (index, chart) in charts.indexed)
            Padding(
              padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 2),
              child: ListTile(
                shape: RoundedRectangleBorder(
                    borderRadius: BorderRadius.circular(12)),
                autofocus: index == 0,
                leading: CircleAvatar(
                  backgroundColor: colors.secondaryContainer,
                  foregroundColor: colors.onSecondaryContainer,
                  child: Icon(chart.type == MusicChartType.songs
                      ? Icons.music_note_outlined
                      : Icons.music_video_outlined),
                ),
                title: Text(musicChartMarketLabel(locals, chart)),
                subtitle: Text(musicChartTypeLabel(locals, chart)),
                trailing: const ExcludeSemantics(
                    child: Icon(Icons.chevron_right_rounded)),
                onTap: () => Navigator.of(context).pop(chart.playlistId),
              ),
            ),
        ],
      ),
    ),
  );
}
