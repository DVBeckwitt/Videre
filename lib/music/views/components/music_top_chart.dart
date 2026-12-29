import 'package:clipious/l10n/generated/app_localizations.dart';
import 'package:clipious/music/models/music_card_origin.dart';
import 'package:clipious/music/models/music_chart_preferences.dart';
import 'package:clipious/music/models/music_charts.dart';
import 'package:clipious/music/models/music_track.dart';
import 'package:clipious/music/services/music_catalog_service.dart'
    show musicGenreCollectionLimit;
import 'package:clipious/music/services/music_chart_providers.dart';
import 'package:clipious/utils.dart';
import 'package:clipious/utils/views/components/thumbnail.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import 'community_music_artwork.dart';
import 'music_card_playback.dart';
import 'music_selection_row.dart';
import 'music_song_artists.dart';
import 'music_song_hold.dart';

String musicChartMarketLabel(AppLocalizations locals, MusicChart chart) =>
    musicChartCountryLabel(locals, chart.countryCode);

String musicChartCountryLabel(AppLocalizations locals, String? countryCode) =>
    countryCode == null || countryCode == 'GLOBAL'
        ? locals.musicChartWorldwide
        : getCountryFromCode(countryCode).name;

String musicChartTypeLabel(AppLocalizations locals, MusicChart chart) =>
    usMusicGenreCharts.containsValue(chart.playlistId)
        ? locals.musicChartGenreVideos
        : chart.type == MusicChartType.songs
            ? locals.musicChartTopSongs
            : locals.musicChartTopVideos;

class MusicTopChartHeader extends StatelessWidget {
  final MusicChart? chart;
  final bool compact;
  final MusicChartProvider provider;
  final Map<MusicChartProvider, FocusNode> sourceFocusNodes;
  final String market;
  final String? edition;
  final String? genre;
  final bool publishedGenre;
  final List<String> genres;
  final bool genreLoading;
  final String? appleGenreMarket;
  final ValueChanged<MusicChartProvider> onChooseProvider;
  final ValueChanged<String?> onChooseGenre;
  final VoidCallback? onExploreGenre;
  final VoidCallback onChooseChart;
  final VoidCallback? onOpenChart;
  final VoidCallback? onRefresh;

  const MusicTopChartHeader({
    super.key,
    this.chart,
    this.compact = false,
    required this.provider,
    this.sourceFocusNodes = const {},
    required this.market,
    this.edition,
    this.genre,
    this.publishedGenre = false,
    this.genres = const [],
    this.genreLoading = false,
    this.appleGenreMarket,
    required this.onChooseProvider,
    required this.onChooseGenre,
    this.onExploreGenre,
    required this.onChooseChart,
    required this.onOpenChart,
    this.onRefresh,
  });

  Future<void> _pickGenre(BuildContext context, AppLocalizations locals) async {
    final selected = await showDialog<String>(
      context: context,
      builder: (context) => Shortcuts(
        shortcuts: const {
          SingleActivator(LogicalKeyboardKey.select): ActivateIntent(),
        },
        child: SimpleDialog(
          title: Text(locals.musicChartGenre),
          children: [
            SimpleDialogOption(
              key: const ValueKey('music-chart-genre-all'),
              onPressed: () => Navigator.of(context).pop(''),
              child: Text(locals.musicChartAllGenres),
            ),
            for (final available in genres)
              SimpleDialogOption(
                key: ValueKey('music-chart-genre-$available'),
                onPressed: () => Navigator.of(context).pop(available),
                child: Text(musicChartGenreLabel(available)),
              )
          ],
        ),
      ),
    );
    if (context.mounted && selected != null) {
      onChooseGenre(selected.isEmpty ? null : selected);
    }
  }

  Widget _phoneHeader(BuildContext context, AppLocalizations locals) {
    final theme = Theme.of(context);
    final colors = theme.colorScheme;
    final openLabel = chart == null || genre != null
        ? locals.musicOpenChart
        : locals.musicOpenPlaylist;
    final sourceName = musicChartProviderLabel(provider);
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Row(children: [
          Expanded(
              child: Semantics(
                  header: true,
                  child: Text(locals.musicTopCharts,
                      style: theme.textTheme.titleLarge))),
          Flexible(
            child: TextButton(
              key: const ValueKey('music-home-open-chart'),
              onPressed: onOpenChart,
              child: Text(openLabel, textAlign: TextAlign.center),
            ),
          ),
          IconButton(
            key: const ValueKey('music-home-fresh-refresh'),
            tooltip: locals.refresh,
            onPressed: onRefresh,
            icon: const Icon(Icons.refresh_rounded),
          ),
        ]),
        Row(children: [
          Flexible(
            child: PopupMenuButton<MusicChartProvider>(
              key: const ValueKey('music-home-choose-source'),
              useRootNavigator: true,
              tooltip: locals.musicChartSource,
              initialValue: provider,
              position: PopupMenuPosition.under,
              onSelected: (value) {
                if (provider != value) onChooseProvider(value);
              },
              itemBuilder: (context) => [
                for (final source in MusicChartProvider.values)
                  CheckedPopupMenuItem(
                    key: ValueKey('music-chart-source-${source.name}'),
                    value: source,
                    checked: provider == source,
                    child: Text(musicChartProviderLabel(source)),
                  ),
              ],
              child: ConstrainedBox(
                constraints:
                    const BoxConstraints(minHeight: kMinInteractiveDimension),
                child: Center(
                    widthFactor: 1,
                    child: DecoratedBox(
                      decoration: BoxDecoration(
                          color: colors.secondaryContainer,
                          borderRadius: BorderRadius.circular(24)),
                      child: Padding(
                        padding:
                            const EdgeInsetsDirectional.fromSTEB(12, 8, 6, 8),
                        child: Row(mainAxisSize: MainAxisSize.min, children: [
                          Flexible(
                              child: Text(sourceName,
                                  maxLines: 1,
                                  overflow: TextOverflow.ellipsis,
                                  style: theme.textTheme.labelLarge?.copyWith(
                                      color: colors.onSecondaryContainer))),
                          Icon(Icons.expand_more,
                              color: colors.onSecondaryContainer, size: 20),
                        ]),
                      ),
                    )),
              ),
            ),
          ),
          Expanded(
            child: TextButton(
              key: const ValueKey('music-home-choose-chart'),
              onPressed: onChooseChart,
              child: Text(market,
                  textAlign: TextAlign.center,
                  maxLines: 2,
                  overflow: TextOverflow.ellipsis),
            ),
          ),
          IconButton(
            key: const ValueKey('music-home-chart-genres'),
            tooltip: genre == null
                ? locals.musicChartAllGenres
                : musicChartGenreLabel(genre!),
            onPressed:
                genres.isEmpty ? null : () => _pickGenre(context, locals),
            icon: Icon(
                genre == null ? Icons.filter_list : Icons.filter_list_alt,
                color: genre != null ? colors.primary : null),
          ),
        ]),
        if (chart != null || edition != null)
          Text(edition ?? musicChartTypeLabel(locals, chart!),
              style: theme.textTheme.bodyMedium
                  ?.copyWith(color: colors.onSurfaceVariant)),
        ..._genreDetails(theme, locals),
        const SizedBox(height: 8),
      ],
    );
  }

  List<Widget> _genreDetails(ThemeData theme, AppLocalizations locals) => [
        if (genre != null) ...[
          const SizedBox(height: 6),
          Text(
              locals.musicChartFilteredTitle(musicChartGenreLabel(genre!),
                  musicChartProviderLabel(provider)),
              style: theme.textTheme.titleSmall),
          Text(
              publishedGenre
                  ? locals.musicChartPublishedGenre
                  : locals.musicChartGenreFilter,
              style: theme.textTheme.bodySmall),
          if (appleGenreMarket case final storefront? when !publishedGenre)
            Text(locals.musicChartAppleGenres(storefront),
                style: theme.textTheme.bodySmall),
          if (genreLoading) const LinearProgressIndicator(),
          if (onExploreGenre != null)
            TextButton.icon(
              key: const ValueKey('music-chart-explore-genre'),
              onPressed: onExploreGenre,
              icon: const Icon(Icons.explore_outlined, size: 18),
              label: Text(locals.musicChartExploreGenre(
                  musicGenreCollectionLimit, musicChartGenreLabel(genre!))),
            ),
        ],
      ];

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final colors = theme.colorScheme;
    final locals = AppLocalizations.of(context)!;
    if (compact) return _phoneHeader(context, locals);
    return Shortcuts(
      shortcuts: const {
        SingleActivator(LogicalKeyboardKey.select): ActivateIntent(),
      },
      child: DecoratedBox(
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
              if (chart != null || edition != null) ...[
                const SizedBox(height: 4),
                Text(edition ?? musicChartTypeLabel(locals, chart!),
                    style: theme.textTheme.bodyMedium
                        ?.copyWith(color: colors.onSurfaceVariant)),
              ],
              const SizedBox(height: 12),
              Semantics(
                label: locals.musicChartSource,
                child: Wrap(
                  spacing: 8,
                  runSpacing: 4,
                  children: [
                    for (final source in MusicChartProvider.values)
                      _ChartSourceButton(
                        key: ValueKey('music-chart-source-${source.name}'),
                        source: source,
                        focusNode: sourceFocusNodes[source],
                        selected: provider == source,
                        onPressed: () {
                          if (source != provider) onChooseProvider(source);
                        },
                      ),
                  ],
                ),
              ),
              const SizedBox(height: 8),
              Wrap(
                spacing: 8,
                runSpacing: 4,
                crossAxisAlignment: WrapCrossAlignment.center,
                children: [
                  FilledButton.icon(
                    key: const ValueKey('music-home-open-chart'),
                    onPressed: onOpenChart,
                    icon: const Icon(Icons.list_rounded, size: 18),
                    label: Text(chart == null || genre != null
                        ? locals.musicOpenChart
                        : locals.musicOpenPlaylist),
                  ),
                  FilledButton.tonalIcon(
                    key: const ValueKey('music-home-choose-chart'),
                    onPressed: onChooseChart,
                    icon: const Icon(Icons.public, size: 18),
                    label: Text(market),
                  ),
                  FilledButton.tonalIcon(
                    key: const ValueKey('music-home-chart-genres'),
                    onPressed: genres.isEmpty
                        ? null
                        : () => _pickGenre(context, locals),
                    icon: const Icon(Icons.filter_list, size: 18),
                    label: Text(genre == null
                        ? locals.musicChartAllGenres
                        : musicChartGenreLabel(genre!)),
                  ),
                  IconButton.filledTonal(
                    key: const ValueKey('music-home-fresh-refresh'),
                    tooltip: locals.refresh,
                    onPressed: onRefresh,
                    icon: const Icon(Icons.refresh_rounded),
                  ),
                ],
              ),
              ..._genreDetails(theme, locals),
            ],
          ),
        ),
      ),
    );
  }
}

class _ChartSourceButton extends StatelessWidget {
  const _ChartSourceButton({
    super.key,
    required this.source,
    required this.focusNode,
    required this.selected,
    required this.onPressed,
  });

  final MusicChartProvider source;
  final FocusNode? focusNode;
  final bool selected;
  final VoidCallback onPressed;

  @override
  Widget build(BuildContext context) {
    final colors = Theme.of(context).colorScheme;
    final name = musicChartProviderLabel(source);
    final asset = switch (source) {
      MusicChartProvider.youtubeMusic => 'youtube_music',
      MusicChartProvider.spotify => 'spotify',
      MusicChartProvider.appleMusic => 'apple_music',
      MusicChartProvider.amazonMusic => 'amazon_music',
    };
    return Tooltip(
      message: name,
      excludeFromSemantics: true,
      child: IconButton.outlined(
        focusNode: focusNode,
        isSelected: selected,
        onPressed: onPressed,
        style: IconButton.styleFrom(
          fixedSize: const Size.square(48),
          padding: EdgeInsets.zero,
          backgroundColor:
              selected ? colors.secondaryContainer : colors.surface,
          side: BorderSide(
            color: selected ? colors.primary : colors.outlineVariant,
            width: selected ? 2 : 1,
          ),
        ),
        icon: Semantics(
          label: name,
          child: ClipRRect(
            borderRadius: BorderRadius.circular(6),
            child: Image.asset('assets/chart_providers/$asset.webp',
                width: 28, height: 28, excludeFromSemantics: true),
          ),
        ),
      ),
    );
  }
}

String musicChartGenreLabel(String genre) =>
    genre.isEmpty ? genre : '${genre[0].toUpperCase()}${genre.substring(1)}';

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
  final int? rank;
  final bool Function()? canOpenArtists;

  const MusicTopChartTrack({
    super.key,
    required this.track,
    required this.cardOrigin,
    required this.onOpen,
    required this.onSelect,
    this.onHold,
    required this.trailing,
    this.selected,
    this.rank,
    this.canOpenArtists,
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
                      if (widget.rank case final rank?)
                        SizedBox(width: 30, child: Text('$rank')),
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
                              if (selected == null &&
                                  widget.canOpenArtists != null &&
                                  track.artistCredits.isNotEmpty)
                                MusicSongArtists(
                                  credits: track.artistCredits,
                                  style: theme.textTheme.bodySmall
                                      ?.copyWith(color: secondary),
                                  isCurrent: widget.canOpenArtists!,
                                )
                              else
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
