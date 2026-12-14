import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_bloc/flutter_bloc.dart';
import 'package:auto_route/auto_route.dart';

import '../../../app/states/app.dart';
import '../../../l10n/generated/app_localizations.dart';
import '../../../network/network_proxy.dart';
import '../../../router.dart';
import '../../../settings/models/errors/invidious_service_error.dart';
import '../../../utils/interfaces/db.dart';
import '../../../utils/views/components/external_link.dart';
import '../../../videos/models/video.dart';
import '../../models/music_card_origin.dart';
import '../../services/music_catalog_service.dart';
import '../../services/music_chart_playback.dart';
import '../../services/music_chart_providers.dart';
import '../../services/music_video_match.dart';
import '../screens/music.dart';
import 'music_card_playback.dart';
import 'music_top_chart.dart';

/// Render the provider's own ranks, including gaps left by its data or a filter.
class MusicRankedChartRows extends StatefulWidget {
  final List<MusicChartEntry> entries;
  final IDbClient database;
  final String profileId;
  final String chartId;
  final String title;
  final bool Function() isCurrent;
  final bool scrollable;
  final Map<int, Video> catalogRecordings;

  const MusicRankedChartRows({
    super.key,
    required this.entries,
    required this.database,
    required this.profileId,
    required this.chartId,
    required this.title,
    required this.isCurrent,
    this.scrollable = false,
    this.catalogRecordings = const {},
  });

  @override
  State<MusicRankedChartRows> createState() => _MusicRankedChartRowsState();
}

class _MusicRankedChartRowsState extends State<MusicRankedChartRows> {
  MusicChartEntry? _opening;
  int _revision = 0;

  Future<void> _play(MusicChartEntry entry, MusicCardOrigin origin) async {
    if (!widget.isCurrent()) return;
    final catalog = musicCatalogService;
    final route = ModalRoute.of(context);
    final revision = ++_revision;
    bool current() =>
        mounted &&
        revision == _revision &&
        route?.isCurrent != false &&
        widget.isCurrent() &&
        widget.entries.contains(entry) &&
        identical(catalog, musicCatalogService);
    setState(() => _opening = entry);
    try {
      final direct = widget.catalogRecordings[entry.rank];
      Video? song;
      if (direct == null) {
        try {
          song = await resolveRankedMusicChartEntry(entry,
              database: widget.database,
              profileId: widget.profileId,
              catalog: catalog,
              isCurrent: current);
        } on MusicCatalogException {
          // The listener can still choose from their normal Music search.
        } on InvidiousServiceError {
          // Leave search on the selected instance as an explicit action.
        }
      } else if (musicVideoAllowed(direct)) {
        song = direct;
      }
      if (!mounted || !current()) return;
      if (song == null) {
        final locals = AppLocalizations.of(context)!;
        final search = await showDialog<bool>(
          context: context,
          builder: (context) => Shortcuts(
            shortcuts: const {
              SingleActivator(LogicalKeyboardKey.select): ActivateIntent(),
            },
            child: AlertDialog(
              title: Text(entry.title),
              content: Text(locals.musicChartRecordingUnavailable),
              actions: [
                TextButton(
                  onPressed: () => Navigator.of(context).pop(false),
                  child:
                      Text(MaterialLocalizations.of(context).closeButtonLabel),
                ),
                FilledButton(
                  onPressed: () => Navigator.of(context).pop(true),
                  child: Text(locals.musicChartSearchCatalog),
                )
              ],
            ),
          ),
        );
        if (!mounted || !current() || search != true) return;
        await context.router.push<void>(
            MusicRoute(initialQuery: musicChartCatalogQuery(entry)));
        return;
      }
      await MusicScreen.openSongFromRow(context,
          queue: [song],
          queueTitle: widget.title,
          startIndex: 0,
          occurrence: musicCardOccurrence(origin, entry.title),
          cardOrigin: origin);
    } catch (_) {
      if (mounted && current()) {
        ScaffoldMessenger.of(context).showSnackBar(SnackBar(
            content: Text(AppLocalizations.of(context)!.musicPlaybackError)));
      }
    } finally {
      if (mounted && revision == _revision) setState(() => _opening = null);
    }
  }

  Widget _row(BuildContext context, int index) {
    final entry = widget.entries[index];
    final origin = (
      surface: MusicCardSurface.chart,
      collectionId: widget.chartId,
      entryId: '${entry.rank}',
    );
    final playing = watchMusicCardPlaying(context, origin);
    final opening = identical(_opening, entry);
    final locals = AppLocalizations.of(context)!;
    return ListTile(
      key: ValueKey('music-ranked-chart-${entry.rank}'),
      leading: SizedBox(width: 36, child: Center(child: Text('${entry.rank}'))),
      title: Text(entry.title, maxLines: 2, overflow: TextOverflow.ellipsis),
      subtitle:
          Text(entry.artist, maxLines: 2, overflow: TextOverflow.ellipsis),
      trailing: opening
          ? SizedBox.square(
              dimension: 22,
              child: CircularProgressIndicator(
                  strokeWidth: 2,
                  semanticsLabel: locals.musicChartResolvingRecording))
          : musicCardPlaybackIcon(playing),
      onTap: opening
          ? null
          : () =>
              activateMusicCard(context, origin, () => _play(entry, origin)),
    );
  }

  @override
  Widget build(BuildContext context) {
    if (!widget.isCurrent()) return const SizedBox.shrink();
    return Shortcuts(
      shortcuts: const {
        SingleActivator(LogicalKeyboardKey.select): ActivateIntent(),
      },
      child: widget.scrollable
          ? ListView.builder(
              itemCount: widget.entries.length,
              itemBuilder: (_, index) =>
                  Builder(builder: (context) => _row(context, index)))
          : MusicTopChartList(
              key: const ValueKey('music-home-ranked-chart'),
              itemCount: widget.entries.length,
              itemBuilder: _row),
    );
  }
}

class MusicRankedChartPage extends StatelessWidget {
  final String attribution;
  final String market;
  final String? genre;
  final bool publishedGenre;
  final String? appleGenreMarket;
  final Uri? sourcePage;
  final MusicRankedChartRows rows;

  const MusicRankedChartPage({
    super.key,
    required this.attribution,
    required this.market,
    this.genre,
    this.publishedGenre = false,
    this.appleGenreMarket,
    this.sourcePage,
    required this.rows,
  });

  @override
  Widget build(BuildContext context) {
    context.watch<AppCubit>();
    final locals = AppLocalizations.of(context)!;
    return Scaffold(
      appBar: AppBar(title: Text(locals.musicTopCharts), actions: [
        if (sourcePage case final source?
            when source.scheme == 'https' && source.host.isNotEmpty)
          IconButton(
            tooltip: locals.musicChartViewSource,
            onPressed: rows.isCurrent()
                ? () =>
                    openExternalLink(context, source, isCurrent: rows.isCurrent)
                : null,
            icon: const Icon(Icons.open_in_new),
          ),
      ]),
      body: SafeArea(
        child: ListenableBuilder(
          listenable: NetworkProxy.instance.changes,
          builder: (context, _) => !rows.isCurrent()
              ? const SizedBox.shrink()
              : Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    ListTile(
                      title: Text(attribution),
                      subtitle: Text(genre == null
                          ? market
                          : '$market · ${musicChartGenreLabel(genre!)}'),
                    ),
                    if (genre != null)
                      Padding(
                        padding: const EdgeInsets.symmetric(horizontal: 16),
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            Text(publishedGenre
                                ? locals.musicChartPublishedGenre
                                : locals.musicChartGenreFilter),
                            if (appleGenreMarket case final storefront?)
                              Text(locals.musicChartAppleGenres(storefront)),
                          ],
                        ),
                      ),
                    Expanded(child: rows),
                  ],
                ),
        ),
      ),
    );
  }
}
