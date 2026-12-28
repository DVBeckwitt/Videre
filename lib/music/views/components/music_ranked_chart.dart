import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_bloc/flutter_bloc.dart';
import 'package:auto_route/auto_route.dart';
import 'package:visibility_detector/visibility_detector.dart';

import '../../../app/states/app.dart';
import '../../../l10n/generated/app_localizations.dart';
import '../../../network/network_proxy.dart';
import '../../../player/states/player.dart';
import '../../../router.dart';
import '../../../settings/views/components/profile_picker.dart';
import '../../../utils/interfaces/db.dart';
import '../../../utils/views/components/external_link.dart';
import '../../../videos/models/video.dart';
import '../../models/music_card_origin.dart';
import '../../services/music_catalog_service.dart';
import '../../services/music_chart_playback.dart';
import '../../services/music_chart_providers.dart';
import '../../services/music_video_match.dart';
import '../screens/music.dart';
import 'music_browse_preload.dart';
import 'music_card_playback.dart';
import 'music_top_chart.dart';

/// All ranked sections on one page share the user's most recent choice.
final class MusicChartSelection {
  int _revision = 0;
}

/// Render the provider's own ranks, including gaps left by its data or a filter.
class MusicRankedChartRows extends StatefulWidget {
  final List<MusicChartEntry> entries;
  final IDbClient database;
  final String profileId;
  final String chartId;
  final String title;
  final bool Function() isCurrent;
  final bool scrollable;
  final bool sliver;
  final MusicChartSelection? selection;
  final Map<String, Video> catalogRecordings;

  const MusicRankedChartRows({
    super.key,
    required this.entries,
    required this.database,
    required this.profileId,
    required this.chartId,
    required this.title,
    required this.isCurrent,
    this.scrollable = false,
    this.sliver = false,
    this.selection,
    this.catalogRecordings = const {},
  });

  @override
  State<MusicRankedChartRows> createState() => _MusicRankedChartRowsState();
}

enum _ChartRecoveryAction { retry, versions, search, instances }

typedef _ChartRowId = (String, int, String?, String, String, String?, int?);

class _MusicRankedChartRowsState extends State<MusicRankedChartRows> {
  _ChartRowId? _opening;
  int _revision = 0;

  _ChartRowId _rowId(MusicChartEntry entry) => (
        widget.chartId,
        entry.rank,
        entry.id,
        entry.title,
        entry.artist,
        entry.album,
        entry.durationSeconds,
      );

  MusicChartPreparation get _preparation => MusicChartPreparation.forProfile(
      widget.database, widget.profileId, musicCatalogService);

  Future<void> _play(MusicChartEntry entry, MusicCardOrigin origin,
      {bool toggleIfPlaying = false,
      bool versions = false,
      bool retry = false}) async {
    if (!mounted) return;
    final rowId = _rowId(entry);
    bool listed() =>
        widget.isCurrent() &&
        widget.entries
            .any((row) => row.rank == entry.rank && _rowId(row) == rowId);
    if (!listed()) return;
    final catalog = musicCatalogService;
    final preparation = _preparation;
    final route = ModalRoute.of(context);
    final revision = ++_revision;
    final selection = widget.selection;
    final choice = selection == null ? null : ++selection._revision;
    final player = context.read<PlayerCubit?>();
    if (toggleIfPlaying && player != null && player.toggleMusicCard(origin)) {
      if (player.musicCardPlaying(origin) != null) {
        player.cancelPendingMusicSelection();
      }
      if (_opening != null) setState(() => _opening = null);
      preparation.discardObsoleteRequests();
      return;
    }
    var playbackRevision = player?.musicSelectionRequestRevision;
    void retirePendingSelection() {
      player?.cancelPendingMusicSelection();
      playbackRevision = player?.musicSelectionRequestRevision;
    }

    bool current() =>
        mounted &&
        revision == _revision &&
        selection?._revision == choice &&
        player?.musicSelectionRequestRevision == playbackRevision &&
        route?.isCurrent != false &&
        listed() &&
        identical(catalog, musicCatalogService);
    setState(() => _opening = rowId);
    try {
      final direct = widget.catalogRecordings[entry.id];
      Video? song;
      if (direct != null) {
        if (musicVideoAllowed(direct)) song = direct;
      } else {
        retirePendingSelection();
        final result = versions
            ? await preparation.versions(entry, isCurrent: current)
            : await preparation.prepare(entry,
                isCurrent: current, retry: retry);
        if (!current() || result == null) return;
        Video? selected = preparation.selectedFor(entry);
        if (result.equivalents.isEmpty && result.alternatives.isEmpty) {
          await _recover(entry, origin, result: result, isCurrent: current);
          return;
        }
        if (versions || selected == null && result.preferred == null) {
          setState(() => _opening = null);
          selected = await _chooseVersion(result, selected ?? result.preferred);
          if (!current() || selected == null) return;
          preparation.selectVersion(entry, selected);
          setState(() => _opening = rowId);
        }
        final candidates = await preparation.playbackCandidates(entry,
            isCurrent: current, preferred: selected);
        if (!current()) return;
        song = candidates.firstOrNull;
        if (song == null) {
          await _recover(entry, origin, result: result, isCurrent: current);
          return;
        }
      }
      if (!current()) return;
      if (song == null || !preparation.allowsRecording(song)) {
        if (direct != null) retirePendingSelection();
        await _recover(entry, origin, isCurrent: current);
        return;
      }
      if (!mounted) return;
      await MusicScreen.openSongFromRow(context,
          queue: [song],
          queueTitle: widget.title,
          startIndex: 0,
          occurrence: musicCardOccurrence(origin, entry.title),
          cardOrigin: origin);
    } catch (error) {
      if (current()) {
        final unavailable = musicDiscoveryMustStop(error) ||
            isMusicGatewayAccessFailure(error) ||
            isMusicBrowseConnectionFailure(error);
        await _recover(entry, origin,
            result: unavailable
                ? MusicChartPreparationResult(routeUnavailable: true)
                : MusicChartPreparationResult.recordingFailure(),
            isCurrent: current);
      }
    } finally {
      if (mounted && revision == _revision) setState(() => _opening = null);
    }
  }

  Future<Video?> _chooseVersion(
      MusicChartPreparationResult result, Video? selected) {
    final locals = AppLocalizations.of(context)!;
    return showDialog<Video>(
      context: context,
      builder: (context) => Shortcuts(
        shortcuts: const {
          SingleActivator(LogicalKeyboardKey.select): ActivateIntent(),
        },
        child: AlertDialog(
          title: Text(locals.musicChartVersions),
          content: SizedBox(
            width: 420,
            child: ListView(
              shrinkWrap: true,
              children: [
                for (final video in [
                  ...result.equivalents,
                  ...result.alternatives
                ])
                  ListTile(
                    autofocus: video.videoId == selected?.videoId,
                    title:
                        Text(video.musicMetadata?.title ?? video.title ?? ''),
                    subtitle: Text([
                      video.musicMetadata?.artist ?? video.author ?? '',
                      if (video.musicMetadata?.album case final album?) album,
                      if (result.alternatives.contains(video))
                        locals.musicChartAlternateRecording,
                    ].where((label) => label.isNotEmpty).join(' · ')),
                    trailing: video.videoId == selected?.videoId
                        ? const Icon(Icons.check)
                        : null,
                    onTap: () => Navigator.of(context).pop(video),
                  ),
              ],
            ),
          ),
          actions: [
            TextButton(
              onPressed: () => Navigator.of(context).pop(),
              child: Text(MaterialLocalizations.of(context).closeButtonLabel),
            ),
          ],
        ),
      ),
    );
  }

  Future<void> _recover(MusicChartEntry entry, MusicCardOrigin origin,
      {MusicChartPreparationResult? result,
      required bool Function() isCurrent}) async {
    final locals = AppLocalizations.of(context)!;
    final preparation = _preparation;
    final unavailable =
        result?.instanceUnavailable == true || !preparation.canRetryRoute;
    final recordingUnavailable =
        !unavailable && result?.recordingUnavailable == true;
    final incomplete =
        recordingUnavailable && result?.incompleteMetadata == true;
    setState(() => _opening = null);
    final action = await showDialog<_ChartRecoveryAction>(
      context: context,
      builder: (context) => Shortcuts(
        shortcuts: const {
          SingleActivator(LogicalKeyboardKey.select): ActivateIntent(),
        },
        child: AlertDialog(
          title: Text(entry.title),
          content: Text(unavailable
              ? locals.musicChartInstanceUnavailable
              : incomplete
                  ? locals.musicDiscoverIncomplete
                  : recordingUnavailable
                      ? locals.musicChartRecordingUnavailable
                      : locals.musicChartNoMatchingRecording),
          actions: [
            TextButton(
              onPressed: () => Navigator.of(context).pop(),
              child: Text(MaterialLocalizations.of(context).closeButtonLabel),
            ),
            if (!unavailable && preparation.canCheckVersions(entry))
              TextButton(
                onPressed: () =>
                    Navigator.of(context).pop(_ChartRecoveryAction.versions),
                child: Text(locals.musicChartVersions),
              ),
            if (incomplete || unavailable)
              TextButton(
                onPressed: () =>
                    Navigator.of(context).pop(_ChartRecoveryAction.instances),
                child: Text(locals.instances),
              ),
            if (recordingUnavailable)
              TextButton(
                onPressed: () =>
                    Navigator.of(context).pop(_ChartRecoveryAction.retry),
                child: Text(locals.retry),
              ),
            if (!unavailable || preparation.canRetryRoute)
              FilledButton(
                onPressed: () => Navigator.of(context).pop(unavailable
                    ? _ChartRecoveryAction.retry
                    : _ChartRecoveryAction.search),
                child: Text(unavailable
                    ? locals.retry
                    : locals.musicChartSearchCatalog),
              ),
          ],
        ),
      ),
    );
    if (!mounted || !isCurrent() || action == null) return;
    switch (action) {
      case _ChartRecoveryAction.instances:
        await showPlaybackBackupSetting(context);
      case _ChartRecoveryAction.retry:
        await _play(entry, origin, retry: true);
      case _ChartRecoveryAction.versions:
        await _play(entry, origin, versions: true);
      case _ChartRecoveryAction.search:
        await context.router.push<void>(
            MusicRoute(initialQuery: musicChartCatalogQuery(entry)));
    }
  }

  Widget _row(BuildContext context, int index) {
    final entry = widget.entries[index];
    final origin = (
      surface: MusicCardSurface.chart,
      collectionId: widget.chartId,
      entryId: '${entry.rank}:${entry.id ?? musicChartCatalogQuery(entry)}',
    );
    final recording = widget.catalogRecordings[entry.id];
    final direct = recording != null;
    final playing = watchMusicCardPlaying(context, origin);
    final rowId = _rowId(entry);
    final opening = _opening == rowId;
    final locals = AppLocalizations.of(context)!;
    late final preparation = _preparation;
    final route = ModalRoute.of(context);
    final subtitle = ListTileTheme.of(context).subtitleTextStyle ??
        Theme.of(context).textTheme.bodyMedium!;
    final statusHeight = 2 *
        MediaQuery.textScalerOf(context).scale(subtitle.fontSize ?? 14) *
        (subtitle.height ?? 1);
    Widget row() {
      final result = direct ? null : preparation.resultFor(entry);
      final preferred =
          direct ? null : preparation.selectedFor(entry) ?? result?.preferred;
      final status = direct
          ? null
          : preferred != null
              ? [
                  locals.musicChartPreparedSource,
                  if (result?.alternatives.any((candidate) =>
                          candidate.videoId == preferred.videoId) ==
                      true)
                    locals.musicChartAlternateRecording
                  else if (preferred.musicMetadata?.isArtTrack == true)
                    locals.musicChartOfficialAudio,
                  if (preferred.musicMetadata?.title case final title?
                      when title != entry.title)
                    title,
                ].join(' · ')
              : result == null
                  ? opening || preparation.isPending(entry)
                      ? locals.musicChartResolvingRecording
                      : locals.musicChartFindRecording
                  : result.recordingUnavailable
                      ? locals.musicPlaylistEntryCheckFailed
                      : result.instanceUnavailable
                          ? locals.musicChartInstanceUnavailable
                          : result.alternatives.isEmpty
                              ? locals.musicChartNoMatchingRecording
                              : locals.musicChartVersions;
      final showVersions = result != null &&
          (result.equivalents.isNotEmpty ||
              result.alternatives.isNotEmpty ||
              preparation.canCheckVersions(entry));
      return ListTile(
        key: ValueKey('music-ranked-chart-${entry.rank}'),
        leading:
            SizedBox(width: 36, child: Center(child: Text('${entry.rank}'))),
        title: Text(entry.title, maxLines: 2, overflow: TextOverflow.ellipsis),
        subtitle: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text(entry.artist, maxLines: 2, overflow: TextOverflow.ellipsis),
            if (status != null)
              ConstrainedBox(
                constraints: BoxConstraints(minHeight: statusHeight),
                child:
                    Text(status, maxLines: 2, overflow: TextOverflow.ellipsis),
              ),
          ],
        ),
        trailing: Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            if (opening)
              SizedBox.square(
                dimension: 22,
                child: CircularProgressIndicator(
                    strokeWidth: 2,
                    semanticsLabel: locals.musicChartResolvingRecording),
              )
            else if (musicCardPlaybackIcon(playing) case final icon?)
              icon
            else
              const Icon(Icons.play_arrow_rounded),
            if (!direct)
              SizedBox(
                width: kMinInteractiveDimension,
                child: showVersions
                    ? IconButton(
                        tooltip: locals.musicChartVersions,
                        icon: const Icon(Icons.more_vert),
                        onPressed: opening
                            ? null
                            : () => _play(entry, origin, versions: true),
                      )
                    : null,
              ),
          ],
        ),
        onTap: opening
            ? null
            : () => _play(entry, origin,
                toggleIfPlaying: true,
                retry: result?.routeUnavailable == true ||
                    result == null && preparation.warmRetryDelay != null),
      );
    }

    // Two playlist positions can share a reported rank. Each recording
    // still owns its row and must open its own video.
    if (direct) {
      return MusicBrowsePreload(
        key: ValueKey(entry.id),
        song: recording,
        index: index,
        occurrence: musicCardOccurrence(origin, entry.title),
        isCurrent: () =>
            mounted &&
            widget.isCurrent() &&
            widget.chartId == origin.collectionId &&
            widget.entries.elementAtOrNull(index) == entry &&
            widget.catalogRecordings[entry.id] == recording,
        child: row(),
      );
    }
    return _VisibleChartRow(
      key: ValueKey(rowId),
      canWarm: () =>
          mounted &&
          widget.isCurrent() &&
          route?.isCurrent != false &&
          widget.entries.contains(entry) &&
          identical(preparation, _preparation),
      warm: (current) => preparation.warm(entry, isCurrent: current),
      preparation: preparation,
      child: ListenableBuilder(
        listenable: preparation,
        builder: (_, __) => row(),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    if (!widget.isCurrent()) {
      return widget.sliver
          ? const SliverToBoxAdapter()
          : const SizedBox.shrink();
    }
    if (widget.sliver) {
      return SliverList.builder(
          itemCount: widget.entries.length,
          itemBuilder: (_, index) =>
              Builder(builder: (context) => _row(context, index)));
    }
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

/// Limit preparation to rows actually shown by the scroll viewport.
class _VisibleChartRow extends StatefulWidget {
  final bool Function() canWarm;
  final Future<MusicChartPreparationResult?>? Function(bool Function()) warm;
  final MusicChartPreparation preparation;
  final Widget child;

  const _VisibleChartRow({
    super.key,
    required this.canWarm,
    required this.warm,
    required this.preparation,
    required this.child,
  });

  @override
  State<_VisibleChartRow> createState() => _VisibleChartRowState();
}

class _VisibleChartRowState extends State<_VisibleChartRow> {
  final _visibilityKey = UniqueKey();
  ScrollPosition? _position;
  bool _visible = false;
  bool _visibilityScheduled = false;
  bool _eligible = false;
  bool _completed = false;
  bool _retried = false;
  Timer? _retryTimer;
  int _visibilityEpoch = 0;
  Object? _scope;
  Future<MusicChartPreparationResult?>? _attempt;

  bool _current() => mounted && _visible && widget.canWarm();

  void _resetAttempt() {
    _visibilityEpoch++;
    _retryTimer?.cancel();
    _retryTimer = null;
    _retried = false;
    _attempt = null;
    _completed = false;
  }

  void _warm() {
    if (!mounted) return;
    final scope = widget.preparation.warmScope;
    final eligible = _current();
    if (_scope != scope || _eligible != eligible) {
      _scope = scope;
      _eligible = eligible;
      _resetAttempt();
      if (!eligible) {
        scheduleMicrotask(widget.preparation.discardObsoleteRequests);
      }
    }
    if (!eligible || _completed || _attempt != null) return;
    if (_retryTimer != null) {
      if (widget.preparation.warmRetryDelay != null) return;
      // A deliberate retry on another row already restored the route.
      _retryTimer!.cancel();
      _retryTimer = null;
    }

    final epoch = _visibilityEpoch;
    bool current() =>
        _current() &&
        epoch == _visibilityEpoch &&
        _scope == widget.preparation.warmScope;
    bool waitForRoute() {
      final delay = widget.preparation.warmRetryDelay;
      if (delay == null) return false;
      if (_retried) {
        _completed = true;
        return true;
      }
      _retried = true;
      _retryTimer = Timer(delay, () {
        _retryTimer = null;
        if (current()) _warm();
      });
      return true;
    }

    final attempt = widget.warm(current);
    if (attempt == null) {
      waitForRoute();
      return;
    }
    _attempt = attempt;
    attempt.then((result) {
      if (!current() || !identical(_attempt, attempt)) return;
      _attempt = null;
      if (result?.instanceUnavailable == true && waitForRoute()) return;
      // A terminal negative result counts for this exposure even when its
      // cache TTL later expires. A retired/preempted request can still resume.
      _completed = result != null;
      if (!_completed) _scheduleVisibility();
    });
  }

  @override
  void initState() {
    super.initState();
    widget.preparation.addListener(_scheduleVisibility);
  }

  @override
  void didUpdateWidget(covariant _VisibleChartRow oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (!identical(widget.preparation, oldWidget.preparation)) {
      oldWidget.preparation.removeListener(_scheduleVisibility);
      widget.preparation.addListener(_scheduleVisibility);
      _scope = null;
      _resetAttempt();
    }
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    final position = Scrollable.maybeOf(context)?.position;
    if (!identical(position, _position)) {
      _position?.removeListener(_scheduleVisibility);
      _position = position;
      _position?.addListener(_scheduleVisibility);
    }
  }

  void _scheduleVisibility() {
    if (_visibilityScheduled) return;
    _visibilityScheduled = true;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      _visibilityScheduled = false;
      if (!mounted) return;
      VisibilityDetectorController.instance.notifyNow();
      _warm();
    });
  }

  @override
  void dispose() {
    _visible = false;
    _retryTimer?.cancel();
    // Other owners of a shared lookup can still be mounted but deactivated
    // while the chart subtree is unmounting. Check them after this frame.
    scheduleMicrotask(widget.preparation.discardObsoleteRequests);
    _position?.removeListener(_scheduleVisibility);
    widget.preparation.removeListener(_scheduleVisibility);
    VisibilityDetectorController.instance.forget(_visibilityKey);
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    _scheduleVisibility();
    return VisibilityDetector(
      key: _visibilityKey,
      onVisibilityChanged: (info) {
        _visible = info.visibleFraction >= 0.5;
        _warm();
      },
      child: widget.child,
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
  final MusicRankedChartRows? appleRows;
  final Uri? appleSourcePage;
  final MusicRankedChartRows? storeRows;
  final Uri? storeSourcePage;

  const MusicRankedChartPage({
    super.key,
    required this.attribution,
    required this.market,
    this.genre,
    this.publishedGenre = false,
    this.appleGenreMarket,
    this.sourcePage,
    required this.rows,
    this.appleRows,
    this.appleSourcePage,
    this.storeRows,
    this.storeSourcePage,
  });

  @override
  Widget build(BuildContext context) {
    context.watch<AppCubit>();
    final locals = AppLocalizations.of(context)!;
    Widget sourceLink(Uri source) => IconButton(
        tooltip: locals.musicChartViewSource,
        onPressed: rows.isCurrent()
            ? () => openExternalLink(context, source, isCurrent: rows.isCurrent)
            : null,
        icon: const Icon(Icons.open_in_new));
    return Scaffold(
      appBar: AppBar(title: Text(locals.musicTopCharts), actions: [
        if (sourcePage case final source?
            when source.scheme == 'https' && source.host.isNotEmpty)
          sourceLink(source),
      ]),
      body: SafeArea(
        child: ListenableBuilder(
          listenable: NetworkProxy.instance.changes,
          builder: (context, _) => !rows.isCurrent()
              ? const SizedBox.shrink()
              : Shortcuts(
                  shortcuts: const {
                    SingleActivator(LogicalKeyboardKey.select):
                        ActivateIntent(),
                  },
                  child: CustomScrollView(
                    key: PageStorageKey(rows.chartId),
                    slivers: [
                      SliverToBoxAdapter(
                          child: ListTile(
                        title: Text(attribution),
                        subtitle: Text([
                          market,
                          if (genre != null) musicChartGenreLabel(genre!),
                          locals.musicTrackCount(rows.entries.length),
                        ].join(' · ')),
                      )),
                      if (genre != null)
                        SliverToBoxAdapter(
                            child: Padding(
                          padding: const EdgeInsets.symmetric(horizontal: 16),
                          child: Column(
                            crossAxisAlignment: CrossAxisAlignment.start,
                            children: [
                              Text(publishedGenre
                                  ? locals.musicChartPublishedGenre
                                  : locals.musicChartGenreFilter),
                              if (appleGenreMarket case final storefront?
                                  when !publishedGenre)
                                Text(locals.musicChartAppleGenres(storefront)),
                            ],
                          ),
                        )),
                      rows,
                      for (final (additional, page, key) in [
                        if (appleRows case final rows?)
                          (rows, appleSourcePage, 'music-chart-apple-section'),
                        if (storeRows case final rows?)
                          (rows, storeSourcePage, 'music-chart-store-section'),
                      ]) ...[
                        SliverToBoxAdapter(
                            child: ListTile(
                          key: ValueKey(key),
                          title: Text(additional.title),
                          subtitle: Text([
                            appleGenreMarket ?? market,
                            locals.musicTrackCount(additional.entries.length),
                          ].join(' · ')),
                          trailing: switch (page) {
                            final source?
                                when source.scheme == 'https' &&
                                    source.host.isNotEmpty =>
                              sourceLink(source),
                            _ => null,
                          },
                        )),
                        additional,
                      ],
                    ],
                  ),
                ),
        ),
      ),
    );
  }
}
