import 'package:clipious/l10n/generated/app_localizations.dart';
import 'package:clipious/music/models/music_card_origin.dart';
import 'package:clipious/music/models/music_charts.dart';
import 'package:clipious/music/models/music_track.dart';
import 'package:clipious/utils.dart';
import 'package:clipious/utils/views/components/thumbnail.dart';
import 'package:flutter/material.dart';

import 'community_music_artwork.dart';
import 'music_card_playback.dart';
import 'music_selection_row.dart';
import 'music_song_hold.dart';

String musicChartMarketLabel(AppLocalizations locals, MusicChart chart) =>
    chart.countryCode == null
        ? locals.musicChartWorldwide
        : getCountryFromCode(chart.countryCode!).name;

String musicChartTypeLabel(AppLocalizations locals, MusicChart chart) =>
    chart.type == MusicChartType.songs
        ? locals.musicChartTopSongs
        : locals.musicChartTopVideos;

class MusicTopChartHeader extends StatelessWidget {
  final MusicChart chart;
  final VoidCallback onChooseChart;
  final VoidCallback onOpenChart;
  final VoidCallback? onRefresh;

  const MusicTopChartHeader({
    super.key,
    required this.chart,
    required this.onChooseChart,
    required this.onOpenChart,
    this.onRefresh,
  });

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final colors = theme.colorScheme;
    final locals = AppLocalizations.of(context)!;
    return DecoratedBox(
      decoration: BoxDecoration(
        borderRadius: BorderRadius.circular(20),
        gradient: LinearGradient(
          begin: AlignmentDirectional.topStart,
          end: AlignmentDirectional.bottomEnd,
          colors: [
            colors.surfaceContainerHighest,
            Color.alphaBlend(colors.primary.withValues(alpha: 0.12),
                colors.surfaceContainerHigh),
          ],
        ),
      ),
      child: Padding(
        padding: const EdgeInsets.fromLTRB(18, 16, 18, 12),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Semantics(
              header: true,
              child: Text(locals.musicTopCharts,
                  style: theme.textTheme.headlineSmall
                      ?.copyWith(fontWeight: FontWeight.w700)),
            ),
            const SizedBox(height: 4),
            Text(musicChartTypeLabel(locals, chart),
                style: theme.textTheme.bodyMedium
                    ?.copyWith(color: colors.onSurfaceVariant)),
            const SizedBox(height: 12),
            Wrap(
              spacing: 8,
              runSpacing: 4,
              crossAxisAlignment: WrapCrossAlignment.center,
              children: [
                FilledButton.icon(
                  key: const ValueKey('music-home-open-chart'),
                  onPressed: onOpenChart,
                  icon: const Icon(Icons.list_rounded, size: 18),
                  label: Text(locals.musicOpenPlaylist),
                ),
                FilledButton.tonalIcon(
                  key: const ValueKey('music-home-choose-chart'),
                  onPressed: onChooseChart,
                  icon: const Icon(Icons.public, size: 18),
                  label: Text(musicChartMarketLabel(locals, chart)),
                ),
                IconButton.filledTonal(
                  key: const ValueKey('music-home-fresh-refresh'),
                  tooltip: locals.refresh,
                  onPressed: onRefresh,
                  icon: const Icon(Icons.refresh_rounded),
                ),
              ],
            ),
          ],
        ),
      ),
    );
  }
}

class MusicTopChartList extends StatelessWidget {
  final int itemCount;
  final IndexedWidgetBuilder itemBuilder;

  const MusicTopChartList({
    super.key,
    required this.itemCount,
    required this.itemBuilder,
  });

  @override
  Widget build(BuildContext context) {
    final colors = Theme.of(context).colorScheme;
    return Material(
      color: colors.surfaceContainerLow,
      shape: RoundedRectangleBorder(
        borderRadius: BorderRadius.circular(16),
        side: BorderSide(color: colors.outlineVariant),
      ),
      clipBehavior: Clip.antiAlias,
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          for (var index = 0; index < itemCount; index++) ...[
            if (index > 0)
              Divider(
                height: 1,
                indent: 12,
                endIndent: 12,
                color: colors.outlineVariant,
              ),
            itemBuilder(context, index),
          ],
        ],
      ),
    );
  }
}

class MusicTopChartTrack extends StatefulWidget {
  final MusicTrack track;
  final MusicCardOrigin cardOrigin;
  final VoidCallback onOpen;
  final VoidCallback onSelect;
  final VoidCallback? onHold;
  final Widget trailing;
  final bool? selected;

  const MusicTopChartTrack({
    super.key,
    required this.track,
    required this.cardOrigin,
    required this.onOpen,
    required this.onSelect,
    this.onHold,
    required this.trailing,
    this.selected,
  });

  @override
  State<MusicTopChartTrack> createState() => _MusicTopChartTrackState();
}

class _MusicTopChartTrackState extends State<MusicTopChartTrack> {
  bool _focused = false;

  @override
  Widget build(BuildContext context) {
    final track = widget.track;
    final cardOrigin = widget.cardOrigin;
    final selected = widget.selected;
    final theme = Theme.of(context);
    final colors = theme.colorScheme;
    final locals = AppLocalizations.of(context)!;
    final playing =
        selected == null ? watchMusicCardPlaying(context, cardOrigin) : null;
    final artists = track.artists.join(', ');
    final titleColor =
        selected == true ? colors.onSecondaryContainer : colors.onSurface;
    final secondary = selected == true
        ? colors.onSecondaryContainer
        : colors.onSurfaceVariant;
    final images = track.displayThumbnails;
    final shape = BorderRadius.circular(8);
    final artwork = ClipRRect(
      borderRadius: shape,
      child: CommunityMusicArtwork(
        videoId: track.videoId,
        music: track.musicMetadata,
        durationSeconds: track.durationSeconds,
        fallback: images.isEmpty
            ? ColoredBox(
                color: colors.surfaceContainerHighest,
                child: Center(
                  child: Icon(Icons.album_outlined,
                      size: 24, color: colors.onSurfaceVariant),
                ),
              )
            : Thumbnail(
                images: images,
                musicArtwork: true,
                instanceOnly: true,
                decoration: BoxDecoration(borderRadius: shape),
              ),
      ),
    );
    return Material(
      color: selected == true ? colors.secondaryContainer : Colors.transparent,
      child: Row(
        children: [
          Expanded(
              child: MusicSongHold(
            onHold: widget.onHold,
            child: Semantics(
              button: true,
              selected: selected,
              onTapHint: selected == null
                  ? musicCardPlaybackHint(context, playing) ?? locals.musicPlay
                  : null,
              child: InkWell(
                onTap: selected == null
                    ? () =>
                        activateMusicCard(context, cardOrigin, widget.onOpen)
                    : widget.onSelect,
                onLongPress: widget.onHold,
                onFocusChange: (focused) {
                  setState(() => _focused = focused);
                  if (focused) {
                    Scrollable.ensureVisible(context, alignment: 0.5);
                  }
                },
                focusColor: colors.primary.withValues(alpha: 0.16),
                child: Container(
                  foregroundDecoration: _focused
                      ? BoxDecoration(
                          borderRadius: shape,
                          border: Border.all(color: colors.primary, width: 2),
                        )
                      : null,
                  padding: const EdgeInsetsDirectional.fromSTEB(12, 8, 4, 8),
                  child: Row(
                    children: [
                      SizedBox.square(
                        dimension: 48,
                        child: Center(
                          child: MusicSelectionRowIndicator(
                            occurrence:
                                musicCardOccurrence(cardOrigin, track.title),
                            child: ExcludeSemantics(
                              child: SizedBox.expand(child: artwork),
                            ),
                          ),
                        ),
                      ),
                      const SizedBox(width: 12),
                      Expanded(
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            Text(track.title,
                                maxLines: 2,
                                overflow: TextOverflow.ellipsis,
                                style: theme.textTheme.titleSmall?.copyWith(
                                    color: titleColor,
                                    fontWeight: FontWeight.w600)),
                            if (artists.isNotEmpty) ...[
                              const SizedBox(height: 2),
                              Text(artists,
                                  maxLines: 1,
                                  overflow: TextOverflow.ellipsis,
                                  style: theme.textTheme.bodySmall
                                      ?.copyWith(color: secondary)),
                            ],
                          ],
                        ),
                      ),
                      if (selected == null) ...[
                        const SizedBox(width: 8),
                        ExcludeSemantics(
                          child: Icon(
                              playing == true
                                  ? Icons.pause_rounded
                                  : Icons.play_arrow_rounded,
                              color: secondary,
                              size: 22),
                        ),
                      ],
                    ],
                  ),
                ),
              ),
            ),
          )),
          Padding(
            padding: const EdgeInsetsDirectional.only(end: 4),
            child: widget.trailing,
          ),
        ],
      ),
    );
  }
}

class MusicTopChartLoading extends StatelessWidget {
  const MusicTopChartLoading({super.key});

  @override
  Widget build(BuildContext context) {
    final color = Theme.of(context).colorScheme.surfaceContainerHighest;
    Widget block({double? width, required double height}) => Container(
          width: width,
          height: height,
          decoration: BoxDecoration(
              color: color, borderRadius: BorderRadius.circular(8)),
        );

    return MusicTopChartList(
      itemCount: 3,
      itemBuilder: (_, __) => Padding(
        padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 8),
        child: Row(
          children: [
            block(width: 48, height: 48),
            const SizedBox(width: 12),
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  FractionallySizedBox(
                      widthFactor: 0.65, child: block(height: 12)),
                  const SizedBox(height: 6),
                  FractionallySizedBox(
                      widthFactor: 0.38, child: block(height: 10)),
                ],
              ),
            ),
          ],
        ),
      ),
    );
  }
}
