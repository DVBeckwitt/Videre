import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_bloc/flutter_bloc.dart';
import 'package:auto_route/auto_route.dart';
import 'package:visibility_detector/visibility_detector.dart';

import '../../../app/states/app.dart';
import '../../../l10n/generated/app_localizations.dart';
import '../../../main.dart' show isTv;
import '../../../network/network_proxy.dart';
import '../../../player/models/music_startup_priority.dart';
import '../../../player/states/player.dart';
import '../../../router.dart';
import '../../../settings/views/components/profile_picker.dart';
import '../../../utils/interfaces/db.dart';
import '../../../utils/media_duration.dart' show prettyDurationCustom;
import '../../../utils/views/components/external_link.dart';
import '../../../utils/views/route_visibility.dart';
import '../../../videos/models/video.dart';
import '../../models/music_artist.dart';
import '../../models/music_card_origin.dart';
import '../../services/music_catalog_service.dart';
import '../../services/music_chart_playback.dart';
import '../../services/music_chart_providers.dart';
import '../../services/music_video_match.dart';
import '../screens/music.dart';
import 'music_browse_preload.dart';
import 'music_card_playback.dart';
import 'music_discovery_song_selection.dart';
import 'music_library_actions.dart';
import 'music_list_scroll_physics.dart';
import 'music_song_artists.dart';
import 'music_song_hold.dart';
import 'music_song_selection_bar.dart';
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
  final bool Function()? canDisplay;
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
    this.canDisplay,
    this.scrollable = false,
    this.sliver = false,
    this.selection,
    this.catalogRecordings = const {},
  });

  @override
  State<MusicRankedChartRows> createState() => _MusicRankedChartRowsState();
}

enum _ChartRecoveryAction { retry, versions, search, instances }

typedef _ChartActionTarget = ({MusicDiscoverySelectionRows rows, int index});
typedef _ChartRowId = (String, int, String?, (String, String), String?);

class _MusicRankedChartRowsState extends State<MusicRankedChartRows> {
  final _opening = <_ChartRowId, bool Function()>{};
  ({
    _ChartRowId id,
    MusicChartPreparationResult? result,
    bool Function() isCurrent,
    _ChartActionTarget? target,
  })? _failure;
  final _recoveryAnchor = GlobalKey();
  int _revision = 0;

  _ChartRowId _rowId(MusicChartEntry entry) => (
        widget.chartId,
        entry.rank,
        entry.id,
        rankedChartRecordingIdentity(entry),
        entry.album,
      );

  MusicChartPreparation get _preparation => MusicChartPreparation.forProfile(
      widget.database, widget.profileId, musicCatalogService);

  Future<void> _open(MusicChartEntry entry, MusicCardOrigin origin,
      {_ChartActionTarget? target,
      Video? preferred,
      bool toggleIfPlaying = false,
      bool versions = false,
      bool retry = false}) async {
    if (!mounted) return;
    final rowId = _rowId(entry);
    final direct = widget.catalogRecordings[entry.id];
    final database = widget.database;
    final profileId = widget.profileId;
    bool listed() =>
        identical(database, widget.database) &&
        database.profileId == profileId &&
        widget.profileId == profileId &&
        widget.catalogRecordings[entry.id]?.videoId == direct?.videoId &&
        widget.entries
            .any((row) => row.rank == entry.rank && _rowId(row) == rowId);
    final routes =
        enclosingRoutes(ModalRoute.of(context)).toList(growable: false);
    bool visible() =>
        routes.every((route) => route.isCurrent) && widget.isCurrent();
    if (!visible() || !listed()) return;
    final catalog = musicCatalogService;
    final preparation = _preparation;
    final scope = target != null ? preparation.warmScope : null;
    final selecting =
        target != null && target.rows.selected(target.index) != null;
    final selection = widget.selection;
    if (!selecting) {
      _revision++;
      if (selection != null) selection._revision++;
    }
    final revision = _revision;
    final choice = selection?._revision;
    final player = context.read<PlayerCubit?>();
    if (_failure != null) setState(() => _failure = null);
    if (toggleIfPlaying && player != null && player.toggleMusicCard(origin)) {
      if (player.musicCardPlaying(origin) != null) {
        player.cancelPendingMusicSelection();
      }
      if (_opening.isNotEmpty) setState(_opening.clear);
      preparation.discardObsoleteRequests();
      return;
    }
    var playbackRevision = player?.musicSelectionRequestRevision;
    void retirePendingSelection() {
      if (target != null) return;
      player?.cancelPendingMusicSelection();
      playbackRevision = player?.musicSelectionRequestRevision;
    }

    bool ownsRow() =>
        mounted &&
        revision == _revision &&
        identical(selection, widget.selection) &&
        selection?._revision == choice &&
        target?.rows.isCurrent() != false &&
        identical(catalog, musicCatalogService) &&
        listed();
    bool current() =>
        ownsRow() &&
        player?.musicSelectionRequestRevision == playbackRevision &&
        visible();
    Future<void> recover([MusicChartPreparationResult? result]) =>
        _recover(entry, origin,
            result: result, isCurrent: current, target: target);
    setState(() {
      if (!selecting) _opening.clear();
      _opening[rowId] = ownsRow;
    });
    try {
      Video? song;
      if (direct != null) {
        if (musicVideoAllowed(direct)) song = direct;
      } else {
        retirePendingSelection();
        final result = versions
            ? await preparation.versions(entry, isCurrent: current)
            : await preparation.prepare(entry,
                isCurrent: current, retry: retry, forMenu: target != null);
        if (!current() || result == null) return;
        Video? selected = preferred ?? preparation.selectedFor(entry);
        final metadata =
            target != null && !versions && !result.instanceUnavailable
                ? result.menuRecording
                : null;
        if (metadata == null &&
            result.equivalents.isEmpty &&
            result.alternatives.isEmpty) {
          await recover(result);
          return;
        }
        final replaced = preferred != null &&
            !result.equivalents
                .followedBy(result.alternatives)
                .any((candidate) => candidate.videoId == preferred.videoId);
        if (versions ||
            replaced ||
            selected == null && result.preferred == null && metadata == null) {
          setState(() => _opening.remove(rowId));
          selected = await _chooseVersion(result, selected ?? result.preferred);
          if (!current() || selected == null) return;
          preparation.selectVersion(entry, selected);
          setState(() => _opening[rowId] = ownsRow);
        }
        if (target != null) {
          song = selected ?? result.preferred ?? metadata;
        } else {
          final candidates = await preparation.playbackCandidates(entry,
              isCurrent: current, preferred: selected);
          if (!current()) return;
          song = candidates.firstOrNull;
        }
        if (song == null) {
          await recover(result);
          return;
        }
      }
      if (!current()) return;
      if (song == null || !preparation.allowsRecording(song)) {
        if (direct != null) retirePendingSelection();
        await recover();
        return;
      }
      if (!mounted) return;
      if (target != null) {
        final recording = song;
        bool admitted(Video video) =>
            (direct == null || video.videoId == entry.id) &&
            preparation.allowsSongMenu(video);

        if (preparation.warmScope != scope) return;
        if (!admitted(recording)) {
          await recover();
          return;
        }
        setState(() => _opening.remove(rowId));
        void select() => target.rows.selectResolved(target.index, recording);
        if (target.rows.selected(target.index) != null) {
          select();
          return;
        }
        // Opening a mix can cover the chart and advance the player revision.
        await MusicLibraryActions.showSongMenu(context, recording,
            onSelectSong: select,
            isCurrent: () =>
                ownsRow() &&
                routes.every((route) => route.isActive) &&
                (widget.canDisplay ?? widget.isCurrent)() &&
                preparation.warmScope == scope &&
                admitted(widget.catalogRecordings[entry.id] ?? recording),
            onPlay: () => _open(entry, origin,
                preferred: recording,
                retry: direct == null &&
                    preparation.resultFor(entry)?.recordingUnavailable ==
                        true));
        return;
      }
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
        await recover(unavailable
            ? MusicChartPreparationResult(routeUnavailable: true)
            : MusicChartPreparationResult.recordingFailure());
      }
    } finally {
      if (mounted && identical(_opening[rowId], ownsRow)) {
        setState(() => _opening.remove(rowId));
      }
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
                      if (video.lengthSeconds case final seconds?
                          when seconds > 0)
                        prettyDurationCustom(Duration(seconds: seconds)),
                      video.author ?? video.musicMetadata?.artist ?? '',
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
      required bool Function() isCurrent,
      required _ChartActionTarget? target}) async {
    if (!isCurrent()) return;
    setState(() {
      _opening.remove(_rowId(entry));
      if (!isTv) {
        _failure = (
          id: _rowId(entry),
          result: result,
          isCurrent: isCurrent,
          target: target
        );
      }
    });
    if (!isTv) {
      WidgetsBinding.instance.addPostFrameCallback((_) {
        final target = _recoveryAnchor.currentContext;
        if (target != null && isCurrent()) {
          Scrollable.ensureVisible(target,
              alignmentPolicy: ScrollPositionAlignmentPolicy.keepVisibleAtEnd);
        }
      });
      return;
    }
    final action = await showDialog<_ChartRecoveryAction>(
      context: context,
      builder: (context) {
        final (message, actions) = _recoveryActions(
            entry, result, (action) => Navigator.of(context).pop(action));
        return Shortcuts(
          shortcuts: const {
            SingleActivator(LogicalKeyboardKey.select): ActivateIntent(),
          },
          child: AlertDialog(
              title: Text(entry.title),
              content: Text(message),
              actions: actions),
        );
      },
    );
    if (mounted && isCurrent() && action != null) {
      await _runRecovery(entry, origin, action, target: target);
    }
  }

  (String, List<Widget>) _recoveryActions(
      MusicChartEntry entry,
      MusicChartPreparationResult? result,
      ValueChanged<_ChartRecoveryAction?> select) {
    final locals = AppLocalizations.of(context)!;
    final preparation = _preparation;
    final unavailable =
        result?.instanceUnavailable == true || !preparation.canRetryRoute;
    final incomplete = result?.incompleteMetadata == true;
    final message = unavailable
        ? locals.musicChartInstanceUnavailable
        : incomplete
            ? locals.musicChartIncomplete
            : result?.unconfirmedAudio == true
                ? locals.musicChartAudioUnconfirmed
                : result?.recordingUnavailable == true
                    ? locals.musicChartRecordingUnavailable
                    : locals.musicChartNoMatchingRecording;
    return (
      message,
      [
        if (!unavailable && preparation.canCheckVersions(entry))
          TextButton(
              onPressed: () => select(_ChartRecoveryAction.versions),
              child: Text(isTv
                  ? locals.musicChartVersions
                  : locals.musicOtherPerformances)),
        if (incomplete || unavailable)
          TextButton(
              onPressed: () => select(_ChartRecoveryAction.instances),
              child: Text(locals.instances)),
        if (result != null && preparation.canRetryRoute)
          TextButton(
              onPressed: () => select(_ChartRecoveryAction.retry),
              child: Text(locals.retry)),
        if (!unavailable)
          FilledButton.tonal(
              onPressed: () => select(_ChartRecoveryAction.search),
              child: Text(locals.musicChartSearchCatalog)),
        TextButton(
            onPressed: () => select(null),
            child: Text(MaterialLocalizations.of(context).closeButtonLabel)),
      ]
    );
  }

  Widget _inlineRecovery(MusicChartEntry entry, MusicCardOrigin origin,
      MusicChartPreparationResult? result, bool Function() isCurrent,
      {required _ChartActionTarget? target}) {
    final (message, actions) = _recoveryActions(entry, result, (action) {
      if (!mounted || !isCurrent()) return;
      setState(() => _failure = null);
      if (action != null) {
        unawaited(_runRecovery(entry, origin, action, target: target));
      }
    });
    final theme = Theme.of(context);
    return Semantics(
      key: _recoveryAnchor,
      liveRegion: true,
      container: true,
      child: Container(
        key: ValueKey('music-chart-recovery-${entry.rank}'),
        margin: const EdgeInsets.fromLTRB(8, 0, 8, 8),
        padding: const EdgeInsets.fromLTRB(12, 12, 12, 4),
        decoration: BoxDecoration(
          color: theme.colorScheme.surfaceContainerHigh,
          borderRadius: BorderRadius.circular(12),
        ),
        child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
          Text(message, style: theme.textTheme.bodyMedium),
          Wrap(
              spacing: 4,
              crossAxisAlignment: WrapCrossAlignment.center,
              children: actions),
        ]),
      ),
    );
  }

  Future<void> _runRecovery(MusicChartEntry entry, MusicCardOrigin origin,
      _ChartRecoveryAction action,
      {required _ChartActionTarget? target}) async {
    switch (action) {
      case _ChartRecoveryAction.instances:
        await showPlaybackBackupSetting(context);
      case _ChartRecoveryAction.retry:
        await _open(entry, origin, retry: true, target: target);
      case _ChartRecoveryAction.versions:
        await _open(entry, origin, versions: true, target: target);
      case _ChartRecoveryAction.search:
        await _searchCatalog(entry);
    }
  }

  void _cancelOpening() {
    _revision++;
    if (widget.selection case final selection?) selection._revision++;
    setState(() {
      _opening.clear();
      _failure = null;
    });
    _preparation.discardObsoleteRequests();
  }

  Future<void> _searchCatalog(MusicChartEntry entry) async {
    if (!widget.isCurrent() || !widget.entries.contains(entry)) return;
    _cancelOpening();
    await context.router
        .push<void>(MusicRoute(initialQuery: musicChartCatalogQuery(entry)));
  }

  Widget _row(
      BuildContext context, int index, MusicDiscoverySelectionRows selection) {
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
    final opening = _opening[rowId]?.call() == true;
    final selected = selection.selected(index);
    final locals = AppLocalizations.of(context)!;
    late final preparation = _preparation;
    final route = ModalRoute.of(context);
    Widget row([MusicChartArtwork? cover]) {
      final result = direct ? null : preparation.resultFor(entry);
      final preferred =
          direct ? null : preparation.selectedFor(entry) ?? result?.preferred;
      final alternate = preferred != null &&
          result?.alternatives
                  .any((candidate) => candidate.videoId == preferred.videoId) ==
              true;
      final source = preferred == null
          ? null
          : [
              locals.musicChartPreparedSource,
              if (alternate)
                locals.musicChartAlternateRecording
              else if (preferred.musicMetadata?.isArtTrack == true)
                locals.musicChartOfficialAudio,
              if (preferred.musicMetadata?.title case final title?
                  when title != entry.title)
                title,
            ].join(' · ');
      String? tvStatus() {
        if (direct) return null;
        if (source != null) return source;
        if (result == null || result.needsSelectedLookup) {
          return opening || preparation.isPending(entry)
              ? locals.musicChartResolvingRecording
              : locals.musicChartFindRecording;
        }
        if (result.unconfirmedAudio) return locals.musicChartAudioUnconfirmed;
        if (result.recordingUnavailable) {
          return locals.musicPlaylistEntryCheckFailed;
        }
        if (result.instanceUnavailable) {
          return locals.musicChartInstanceUnavailable;
        }
        return result.alternatives.isEmpty
            ? locals.musicChartNoMatchingRecording
            : locals.musicChartVersions;
      }

      final showVersions = result != null &&
          (result.equivalents.isNotEmpty ||
              result.alternatives.isNotEmpty ||
              result.probeBudgetExhausted &&
                  preparation.canCheckVersions(entry));
      final showSearch = !direct &&
          !showVersions &&
          result?.instanceUnavailable != true &&
          preparation.canRetryRoute;
      final song = recording ?? preferred;
      final credits = song?.musicMetadata?.artistNavigationCredits ??
          const <MusicArtistCredit>[];
      final matches =
          credits.map((credit) => credit.songArtistName).join(', ') ==
              entry.artist;
      final failure = _failure;
      final status = isTv
          ? tvStatus()
          : alternate
              ? source
              : null;
      final subtitle = ListTileTheme.of(context).subtitleTextStyle ??
          Theme.of(context).textTheme.bodyMedium!;
      bool retry() =>
          result?.routeUnavailable == true ||
          !direct && result == null && preparation.warmRetryDelay != null;
      void choose() {
        if (selected == true) {
          selection.toggle(index)();
          return;
        }
        unawaited(_open(entry, origin,
            target: (rows: selection, index: index), retry: retry()));
      }

      final hold = opening || selected != null ? null : choose;
      final tile = ListTile(
        key: ValueKey('music-ranked-chart-${entry.rank}'),
        contentPadding: const EdgeInsetsDirectional.only(start: 6, end: 4),
        horizontalTitleGap: 10,
        leading: Row(mainAxisSize: MainAxisSize.min, children: [
          SizedBox(
              width: 28,
              child: Center(
                  child: Text('${entry.rank}',
                      style: Theme.of(context).textTheme.labelLarge))),
          if (!isTv)
            SizedBox.square(
                dimension: 44,
                child: MusicChartRowArtwork(
                    title: entry.title,
                    cover: cover,
                    song: song,
                    source: source)),
        ]),
        title: Text(entry.title, maxLines: 2, overflow: TextOverflow.ellipsis),
        subtitle: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            if (isTv || selected != null)
              Text(entry.artist, maxLines: 2, overflow: TextOverflow.ellipsis)
            else
              MusicSongArtists(
                credits:
                    matches ? credits : [MusicArtistCredit(name: entry.artist)],
                style: Theme.of(context).textTheme.bodyMedium?.copyWith(
                    color: Theme.of(context).colorScheme.onSurfaceVariant),
                isCurrent: () =>
                    mounted &&
                    widget.isCurrent() &&
                    widget.entries.contains(entry),
                onNavigate: _cancelOpening,
              ),
            if (status != null)
              ConstrainedBox(
                constraints: BoxConstraints(
                    minHeight: isTv
                        ? 2 *
                            MediaQuery.textScalerOf(context)
                                .scale(subtitle.fontSize ?? 14) *
                            (subtitle.height ?? 1)
                        : 0),
                child:
                    Text(status, maxLines: 2, overflow: TextOverflow.ellipsis),
              ),
          ],
        ),
        selected: selected == true,
        trailing: selected != null && !opening
            ? MusicSongSelectButton(selected: selected, onPressed: choose)
            : Row(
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
                                  : () => _open(entry, origin, versions: true),
                            )
                          : showSearch
                              ? IconButton(
                                  tooltip: locals.musicChartSearchCatalog,
                                  icon: const Icon(Icons.search_rounded),
                                  onPressed: () => _searchCatalog(entry),
                                )
                              : null,
                    ),
                ],
              ),
        onTap: opening
            ? null
            : selected != null
                ? choose
                : () =>
                    _open(entry, origin, toggleIfPlaying: true, retry: retry()),
        onLongPress: hold,
      );
      final interactive =
          MusicSongHold(key: ValueKey(rowId), onHold: hold, child: tile);
      if (failure == null || failure.id != rowId || !failure.isCurrent()) {
        return interactive;
      }
      return Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
        interactive,
        _inlineRecovery(entry, origin, failure.result, failure.isCurrent,
            target: failure.target),
      ]);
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
            selected == null &&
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
          selected == null &&
          widget.isCurrent() &&
          route?.isCurrent != false &&
          widget.entries.contains(entry) &&
          identical(preparation, _preparation),
      warm: (current) => preparation.warm(entry, isCurrent: current),
      preparation: preparation,
      entry: entry,
      builder: (cover) => ListenableBuilder(
        listenable: preparation,
        builder: (_, __) => row(cover),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    if (!(widget.canDisplay ?? widget.isCurrent)()) {
      return widget.sliver
          ? const SliverToBoxAdapter()
          : const SizedBox.shrink();
    }
    final preparation = _preparation;
    final scope = preparation.warmScope;
    return MusicDiscoverySongSelection.withLookup(
      source: (widget.chartId, widget.profileId, scope),
      sliver: widget.sliver,
      fill: widget.scrollable && !widget.sliver,
      lookup: (
        keys: widget.entries.map(_rowId).toList(growable: false),
        direct: (index) => widget.catalogRecordings[widget.entries[index].id],
        allowed: (index, video) {
          final id = widget.entries[index].id;
          final direct = widget.catalogRecordings[id];
          return (direct == null ||
                  direct.videoId == video.videoId && id == video.videoId) &&
              preparation.allowsSongMenu(direct ?? video);
        },
      ),
      isCurrent: () =>
          widget.database.profileId == widget.profileId &&
          preparation.warmScope == scope &&
          (widget.canDisplay ?? widget.isCurrent)(),
      builder: _buildRows,
    );
  }

  Widget _buildRows(
      BuildContext context, MusicDiscoverySelectionRows selection) {
    Widget row(BuildContext context, int index) =>
        _row(context, index, selection);
    if (widget.sliver) {
      return SliverList.builder(
          itemCount: widget.entries.length,
          itemBuilder: (_, index) =>
              Builder(builder: (context) => row(context, index)));
    }
    return Shortcuts(
      shortcuts: const {
        SingleActivator(LogicalKeyboardKey.select): ActivateIntent(),
      },
      child: widget.scrollable
          ? ListView.builder(
              itemCount: widget.entries.length,
              itemBuilder: (_, index) =>
                  Builder(builder: (context) => row(context, index)))
          : MusicTopChartList(
              key: const ValueKey('music-home-ranked-chart'),
              itemCount: widget.entries.length,
              itemBuilder: row),
    );
  }
}

/// Limit preparation to rows actually shown by the scroll viewport.
class _VisibleChartRow extends StatefulWidget {
  final bool Function() canWarm;
  final Future<MusicChartPreparationResult?>? Function(bool Function()) warm;
  final MusicChartPreparation preparation;
  final MusicChartEntry entry;
  final Widget Function(MusicChartArtwork?) builder;

  const _VisibleChartRow({
    super.key,
    required this.canWarm,
    required this.warm,
    required this.preparation,
    required this.entry,
    required this.builder,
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
  MusicChartArtwork? _cover;
  int? _coverAttempt;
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

  void _startupChanged() {
    if (!MusicStartupPriority.active.value && _visible && !_completed) {
      _scheduleVisibility();
      WidgetsBinding.instance.ensureVisualUpdate();
    }
  }

  Future<void> _loadCover() async {
    final lookup = widget.entry.lookupArtwork;
    final epoch = _visibilityEpoch;
    if (isTv || lookup == null || _cover != null || _coverAttempt == epoch) {
      return;
    }
    _coverAttempt = epoch;
    bool current() => _current() && epoch == _visibilityEpoch;
    try {
      final image = await lookup(current);
      if (current() && image != null) setState(() => _cover = image);
    } on Exception {
      // The matched recording still has its instance artwork.
    }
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
    if (eligible && !MusicStartupPriority.active.value) unawaited(_loadCover());
    if (!eligible ||
        _completed ||
        _attempt != null ||
        MusicStartupPriority.active.value) {
      return;
    }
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
    MusicStartupPriority.active.addListener(_startupChanged);
    widget.preparation.addListener(_scheduleVisibility);
  }

  @override
  void didUpdateWidget(covariant _VisibleChartRow oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (widget.entry != oldWidget.entry) {
      _cover = null;
      _resetAttempt();
    }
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
    MusicStartupPriority.active.removeListener(_startupChanged);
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
      child: widget.builder(widget.entry.artwork ?? _cover),
    );
  }
}

class MusicRankedChartPage extends StatefulWidget {
  final String attribution;
  final String market;
  final String? genre;
  final String? partialNotice;
  final String? appleGenreMarket;
  final Uri? sourcePage;
  final MusicRankedChartRows rows;
  final MusicRankedChartRows? appleRows;
  final Uri? appleSourcePage;
  final MusicRankedChartRows? storeRows;
  final Widget? discovery;
  final Uri? storeSourcePage;

  const MusicRankedChartPage({
    super.key,
    required this.attribution,
    required this.market,
    this.genre,
    this.partialNotice,
    this.appleGenreMarket,
    this.sourcePage,
    required this.rows,
    this.appleRows,
    this.appleSourcePage,
    this.storeRows,
    this.discovery,
    this.storeSourcePage,
  });

  @override
  State<MusicRankedChartPage> createState() => _MusicRankedChartPageState();
}

class _MusicRankedChartPageState extends State<MusicRankedChartPage> {
  final _selection = MusicDiscoverySelectionOwner();

  @override
  void dispose() {
    _selection.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    context.watch<AppCubit>();
    final rows = widget.rows;
    final locals = AppLocalizations.of(context)!;
    Widget sourceLink(Uri source) => IconButton(
        tooltip: locals.musicChartViewSource,
        onPressed: rows.isCurrent()
            ? () => openExternalLink(context, source, isCurrent: rows.isCurrent)
            : null,
        icon: const Icon(Icons.open_in_new));
    return Scaffold(
      appBar: AppBar(title: Text(locals.musicTopCharts), actions: [
        if (widget.sourcePage case final source?
            when source.scheme == 'https' && source.host.isNotEmpty)
          sourceLink(source),
      ]),
      body: MusicDiscoverySelectionScope(
          owner: _selection,
          child: SafeArea(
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
                        physics: const MusicListScrollPhysics(),
                        key: PageStorageKey(rows.chartId),
                        slivers: [
                          SliverToBoxAdapter(
                              child: ListTile(
                            title: Text(widget.attribution),
                            subtitle: Text([
                              widget.market,
                              if (widget.genre != null)
                                musicChartGenreLabel(widget.genre!),
                              if (widget.genre == null)
                                locals.musicTrackCount(rows.entries.length),
                            ].join(' · ')),
                          )),
                          if (widget.partialNotice case final notice?)
                            SliverToBoxAdapter(
                                child: Padding(
                              padding: const EdgeInsets.fromLTRB(16, 0, 16, 8),
                              child: Text(notice),
                            )),
                          rows,
                          for (final (additional, page, key) in [
                            if (widget.appleRows case final rows?)
                              (
                                rows,
                                widget.appleSourcePage,
                                'music-chart-apple-section'
                              ),
                            if (widget.storeRows case final rows?)
                              (
                                rows,
                                widget.storeSourcePage,
                                'music-chart-store-section'
                              ),
                          ]) ...[
                            SliverToBoxAdapter(
                                child: ListTile(
                              key: ValueKey(key),
                              title: Text(additional.title),
                              subtitle: Text(
                                  widget.appleGenreMarket ?? widget.market),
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
                          if (widget.discovery != null) widget.discovery!,
                        ],
                      ),
                    ),
            ),
          )),
    );
  }
}
