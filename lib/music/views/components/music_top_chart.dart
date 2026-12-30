import 'package:clipious/l10n/generated/app_localizations.dart';
import 'package:clipious/music/models/music_card_origin.dart';
import 'package:clipious/music/models/music_chart_preferences.dart';
import 'package:clipious/music/models/music_charts.dart';
import 'package:clipious/music/models/music_track.dart';
import 'package:clipious/music/models/song_artwork.dart';
import 'package:clipious/music/services/music_chart_providers.dart';
import 'package:clipious/music/services/music_video_match.dart';
import 'package:clipious/utils.dart';
import 'package:clipious/utils/models/image_object.dart';
import 'package:clipious/videos/models/video.dart';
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
  final List<String> genres;
  final bool genreLoading;
  final ValueChanged<MusicChartProvider> onChooseProvider;
  final ValueChanged<String?> onChooseGenre;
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
    this.genres = const [],
    this.genreLoading = false,
    required this.onChooseProvider,
    required this.onChooseGenre,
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

  Widget _sources(AppLocalizations locals) => Semantics(
        label: locals.musicChartSource,
        child: Wrap(
          alignment: compact ? WrapAlignment.spaceEvenly : WrapAlignment.start,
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
                  if (source != provider) {
                    onChooseProvider(source);
                  } else if (source == MusicChartProvider.spotify &&
                      genre != null) {
                    onChooseGenre(null);
                  }
                },
              ),
          ],
        ),
      );

  Widget _phoneHeader(BuildContext context, AppLocalizations locals) {
    final theme = Theme.of(context);
    final genreName = genre == null
        ? locals.musicChartAllGenres
        : musicChartGenreLabel(genre!);
    final openLabel = chart == null || genre != null
        ? locals.musicOpenChart
        : locals.musicOpenPlaylist;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Row(mainAxisAlignment: MainAxisAlignment.spaceBetween, children: [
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
        _sources(locals),
        Row(children: [
          Expanded(
            child: TextButton.icon(
              key: const ValueKey('music-home-choose-chart'),
              onPressed: onChooseChart,
              icon: const Icon(Icons.public, size: 18),
              label: Text(market, maxLines: 2, overflow: TextOverflow.ellipsis),
            ),
          ),
          Expanded(
            child: TextButton.icon(
              key: const ValueKey('music-home-chart-genres'),
              onPressed:
                  genres.isEmpty ? null : () => _pickGenre(context, locals),
              icon: Icon(
                  genre == null ? Icons.filter_list : Icons.filter_list_alt,
                  size: 18),
              label:
                  Text(genreName, maxLines: 2, overflow: TextOverflow.ellipsis),
            ),
          ),
          if (genre != null && provider == MusicChartProvider.spotify)
            IconButton(
              key: const ValueKey('music-chart-clear-genre'),
              tooltip: locals.musicChartAllGenres,
              onPressed: () => onChooseGenre(null),
              icon: const Icon(Icons.close_rounded),
            ),
        ]),
        if (chart != null || edition != null)
          Text(edition ?? musicChartTypeLabel(locals, chart!),
              style: theme.textTheme.bodyMedium
                  ?.copyWith(color: theme.colorScheme.onSurfaceVariant)),
        if (genreLoading) const LinearProgressIndicator(),
        const SizedBox(height: 8),
      ],
    );
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final colors = theme.colorScheme;
    final locals = AppLocalizations.of(context)!;

    return Shortcuts(
      shortcuts: const {
        SingleActivator(LogicalKeyboardKey.select): ActivateIntent(),
      },
      child: compact
          ? _phoneHeader(context, locals)
          : DecoratedBox(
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
                    _sources(locals),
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
                    if (genreLoading) const LinearProgressIndicator(),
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

class MusicChartRowArtwork extends StatelessWidget {
  const MusicChartRowArtwork(
      {super.key,
      required this.title,
      required this.song,
      this.cover,
      this.source});

  final String title;
  final Video? song;
  final MusicChartArtwork? cover;
  final String? source;

  @override
  Widget build(BuildContext context) {
    final song = this.song;
    final cover = this.cover;
    final source = this.source;
    final colors = Theme.of(context).colorScheme;
    final radius = BorderRadius.circular(8);
    final placeholder = ExcludeSemantics(
      child: DecoratedBox(
        decoration: BoxDecoration(
            color: colors.secondaryContainer, borderRadius: radius),
        child: Center(
            child: Text(
                title.trim().characters.take(1).toString().toUpperCase(),
                style: Theme.of(context)
                    .textTheme
                    .titleMedium
                    ?.copyWith(color: colors.onSecondaryContainer))),
      ),
    );
    Widget image = placeholder;
    if (song != null) {
      final music = song.musicMetadata;
      var thumbnails = displaySongThumbnails(
          song.videoId, music?.thumbnails ?? const [], song.videoThumbnails,
          artTrack: music?.isArtTrack == true);
      var fallbackUrl = standardSongThumbnail(song.videoId, thumbnails);
      if (thumbnails.isEmpty &&
          song.canRoutePublicly &&
          automaticMusicCandidate(song) &&
          musicVideoAllowed(song)) {
        final videoId = song.videoId;
        thumbnails = stockSongThumbnails(videoId, [
          ImageObject(null, '/vi/$videoId/hqdefault.jpg', 480, 360),
        ]);
        if (thumbnails.isNotEmpty) fallbackUrl = '/vi/$videoId/mqdefault.jpg';
      }
      image = CommunityMusicArtwork(
        videoId: song.videoId,
        music: music,
        durationSeconds: song.lengthSeconds,
        fallback: thumbnails.isEmpty
            ? placeholder
            : Thumbnail(
                musicArtwork: true,
                instanceOnly: true,
                images: thumbnails,
                fallbackUrl: fallbackUrl,
                fallback: placeholder,
                decoration: BoxDecoration(borderRadius: radius)),
      );
    }
    if (cover != null) {
      image = Thumbnail(
          musicArtwork: true,
          useInvidiousProxy: false,
          images: [ImageObject(null, cover.url, 300, 300)],
          loadingPlaceholder: placeholder,
          fallback: image,
          decoration: BoxDecoration(borderRadius: radius));
    }
    image = ClipRRect(borderRadius: radius, child: image);
    return source == null
        ? image
        : Tooltip(
            message: source,
            triggerMode: TooltipTriggerMode.manual,
            child: image);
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
    final shape = BorderRadius.circular(8);
    final artwork =
        MusicChartRowArtwork(title: track.title, song: track.toVideo());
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
