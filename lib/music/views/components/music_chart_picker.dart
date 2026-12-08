import 'package:clipious/l10n/generated/app_localizations.dart';
import 'package:clipious/music/models/music_charts.dart';
import 'package:clipious/utils/motion.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import 'music_top_chart.dart';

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
