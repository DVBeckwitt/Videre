import 'package:clipious/search/views/components/voice_search_field.dart';
import 'package:clipious/app/states/app.dart';
import 'package:clipious/globals.dart';
import 'package:clipious/l10n/generated/app_localizations.dart';
import 'package:clipious/player/states/player.dart';
import 'package:clipious/player/views/components/player_modal_back_handler.dart';
import 'package:clipious/utils.dart';
import 'package:clipious/utils/models/media_timestamp.dart';
import 'package:clipious/utils/motion.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_bloc/flutter_bloc.dart';

import '../../models/video_chapter.dart';

class WatchChapterList extends StatelessWidget {
  final PlayerCubit player;
  final List<VideoChapter> chapters;
  final bool Function() isCurrent;
  final bool tv;
  final bool closeOnJump;

  const WatchChapterList({
    super.key,
    required this.player,
    required this.chapters,
    required this.isCurrent,
    this.tv = false,
    this.closeOnJump = true,
  });

  static Future<void> showOffline(BuildContext context,
      {bool tv = false}) async {
    final player = context.read<PlayerCubit>();
    if (!player.canOpenOfflineChapters) return;
    // The existing offline mini-player picker stays open for repeated jumps.
    await showCurrent(context, tv: tv, closeOnJump: tv);
  }

  static Future<void> showCurrent(BuildContext context,
      {bool tv = false, bool closeOnJump = true}) async {
    final player = context.read<PlayerCubit>();
    if (!player.canOpenWatchChapters) return;
    final app = player.settings.appCubit;
    final database = db;
    final profile = database.profileId;
    final appProfile = app.state.profileId;
    final revision = app.state.sessionRevision;
    final videoId = player.state.currentlyPlaying?.videoId;
    final occurrence = player.playbackOccurrenceRevision;
    final queueId = player.state.currentQueueId;
    final download = player.state.offlineCurrentlyPlaying;
    final chapters = player.watchChapters;

    bool sameSession() =>
        !app.isClosed &&
        identical(db, database) &&
        database.profileId == profile &&
        app.state.profileId == appProfile &&
        app.state.sessionRevision == revision &&
        !app.state.globalLoading &&
        !app.state.sessionRecoveryRequired;
    if (!sameSession()) return;
    final panel = BlocListener<AppCubit, AppState>(
      bloc: app,
      listener: (context, _) {
        if (sameSession()) return;
        final route = ModalRoute.of(context);
        if (route != null && route.isActive) {
          route.navigator!.removeRoute(route);
        }
      },
      child: WatchChapterList(
        player: player,
        chapters: chapters,
        isCurrent: () =>
            !player.isClosed &&
            sameSession() &&
            player.state.currentlyPlaying?.videoId == videoId &&
            player.playbackOccurrenceRevision == occurrence &&
            player.state.currentQueueId == queueId &&
            player.state.offlineCurrentlyPlaying == download &&
            player.canUseWatchChapters(chapters),
        tv: tv,
        closeOnJump: closeOnJump,
      ),
    );

    if (tv) {
      await showDialog<void>(
        context: context,
        useRootNavigator: false,
        animationStyle: AppMotion.dialogStyle(context),
        builder: (context) => PlayerModalBackHandler(
          child: Focus(
            canRequestFocus: false,
            onKeyEvent: (_, event) {
              if (!isOk(event.logicalKey,
                  physicalKeyboardKey: event.physicalKey)) {
                return KeyEventResult.ignored;
              }
              // Activate on release so the transport cannot receive the
              // closing dialog's Select and immediately reopen it.
              if (event is KeyUpEvent) {
                final focused = FocusManager.instance.primaryFocus?.context;
                if (focused != null) {
                  Actions.maybeInvoke(focused, const ActivateIntent());
                }
              }
              return KeyEventResult.handled;
            },
            child: Dialog(
              child: SizedBox(
                width: 440,
                height: MediaQuery.sizeOf(context).height * .65,
                child: MediaQuery(data: MediaQuery.of(context), child: panel),
              ),
            ),
          ),
        ),
      );
    } else {
      await showSafeModalBottomSheet<void>(
        context: context,
        isScrollControlled: true,
        showDragHandle: true,
        builder: (context) => PlayerModalBackHandler(
          child: Padding(
            padding: EdgeInsets.only(
                bottom: MediaQuery.viewInsetsOf(context).bottom),
            child: SizedBox(
              height: MediaQuery.sizeOf(context).height * .72,
              child: panel,
            ),
          ),
        ),
      );
    }
  }

  @override
  Widget build(BuildContext context) {
    final locals = AppLocalizations.of(context)!;
    return BlocSelector<PlayerCubit, PlayerState, ({bool enabled, int active})>(
      bloc: player,
      selector: (state) {
        final enabled = isCurrent();
        return (
          enabled: enabled,
          active: enabled
              ? VideoChapter.activeIndexAt(chapters, state.position)
              : -1,
        );
      },
      builder: (context, selection) {
        final rows = WatchChapterRows(
          chapters: chapters,
          active: selection.active,
          tv: tv,
          onJump: !selection.enabled
              ? null
              : (position) {
                  if (!context.mounted ||
                      ModalRoute.isCurrentOf(context) != true ||
                      !isCurrent()) {
                    return;
                  }
                  player.seekWatchChapter(position, isCurrent: isCurrent);
                  if (closeOnJump) Navigator.of(context).pop();
                },
        );
        final current = selection.active < 0
            ? null
            : Text(
                key: const ValueKey('watch-current-chapter'),
                chapters[selection.active].title,
                maxLines: 2,
                overflow: TextOverflow.ellipsis,
              );
        return Column(
          children: [
            if (MediaQuery.viewInsetsOf(context).bottom == 0)
              ListTile(
                title: Text(locals.videoChapters),
                subtitle: current,
                trailing: IconButton(
                  tooltip: MaterialLocalizations.of(context).closeButtonLabel,
                  icon: const Icon(Icons.close_rounded),
                  onPressed: () => Navigator.of(context).pop(),
                ),
              ),
            Expanded(child: rows),
          ],
        );
      },
    );
  }
}

class WatchChapterRows extends StatefulWidget {
  const WatchChapterRows(
      {super.key,
      required this.chapters,
      required this.active,
      required this.onJump,
      this.inline = false,
      this.tv = false});

  final List<VideoChapter> chapters;
  final int active;
  final ValueChanged<Duration>? onJump;
  final bool inline;
  final bool tv;

  @override
  State<WatchChapterRows> createState() => _WatchChapterRowsState();
}

class _WatchChapterRowsState extends State<WatchChapterRows> {
  // Focus the current chapter when opening, without pulling focus back as
  // playback advances while the viewer is browsing the list.
  late final _initial = widget.active < 0 ? 0 : widget.active;
  ScrollController? _scroll;
  final _search = TextEditingController();
  final _searchFocus = FocusNode();

  @override
  void initState() {
    super.initState();
    if (!widget.inline) return;
    _searchFocus.addListener(_focusChanged);
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted) return;
      final position =
          Scrollable.maybeOf(context, axis: Axis.vertical)?.position;
      final panel = context.findRenderObject();
      if (position == null || panel is! RenderBox) return;
      position.ensureVisible(panel,
          alignmentPolicy: panel.size.height > position.viewportDimension
              ? ScrollPositionAlignmentPolicy.explicit
              : ScrollPositionAlignmentPolicy.keepVisibleAtEnd,
          duration: AppMotion.duration(context));
    });
  }

  void _focusChanged() => setState(() {});

  static String _searchText(String text) =>
      MediaTimestamp.stripLayout(text).toLowerCase();

  void _filter(String value) {
    if (_scroll?.hasClients == true) _scroll!.jumpTo(0);
    setState(() {});
  }

  @override
  void dispose() {
    _searchFocus.dispose();
    _scroll?.dispose();
    _search.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final colors = Theme.of(context).colorScheme;
    final searchable = widget.chapters.length >= 8;
    final extent = widget.tv || searchable
        ? 24 + 3 * MediaQuery.textScalerOf(context).scale(16)
        : null;
    if (extent != null) {
      _scroll ??= ScrollController(
          keepScrollOffset: false, initialScrollOffset: _initial * extent);
    }
    final query = _searchText(_search.text);
    final clock = MediaTimestamp.normalize(query);
    final second = MediaTimestamp.tryParseNormalized(clock)?.inSeconds;
    final matches = query.isEmpty
        ? null
        : [
            for (final (index, chapter) in widget.chapters.indexed)
              if (_searchText(chapter.title).contains(query) ||
                  chapter.start.inSeconds == second ||
                  prettyDurationCustom(chapter.start).contains(clock))
                index,
          ];
    final rows = ListView.builder(
      key: const ValueKey('watch-chapter-list'),
      controller: _scroll,
      itemExtent: extent,
      shrinkWrap: widget.inline,
      primary: widget.inline ? false : null,
      physics: widget.inline && !searchable
          ? const NeverScrollableScrollPhysics()
          : null,
      padding: EdgeInsets.zero,
      itemCount: matches?.length ?? widget.chapters.length,
      itemBuilder: (context, position) {
        final index = matches?[position] ?? position;
        final chapter = widget.chapters[index];
        final jump = widget.onJump;
        return ListTile(
          autofocus: widget.tv && query.isEmpty && index == _initial,
          title: extent == null
              ? Text(chapter.title)
              : Tooltip(
                  message: chapter.title,
                  excludeFromSemantics: true,
                  child: Text(chapter.title,
                      maxLines: 2, overflow: TextOverflow.ellipsis)),
          trailing: Text(prettyDurationCustom(chapter.start)),
          selected: index == widget.active,
          selectedColor: colors.onSecondaryContainer,
          selectedTileColor: colors.secondaryContainer,
          enabled: jump != null,
          onTap: jump == null
              ? null
              : () {
                  if ((widget.inline && _searchFocus.hasFocus) ||
                      _search.text.isNotEmpty) {
                    FocusScope.of(context).unfocus();
                  }
                  jump(chapter.start);
                },
        );
      },
    );
    if (!searchable) return rows;
    final bottomInset = widget.inline && _searchFocus.hasFocus
        ? MediaQuery.viewInsetsOf(context).bottom
        : 0.0;
    final locals = AppLocalizations.of(context)!;
    final results = Stack(children: [
      rows,
      if (matches?.isEmpty == true)
        Center(
            heightFactor: widget.inline ? 1 : null,
            child: Padding(
                padding: const EdgeInsets.all(16),
                child: Text(locals.musicNoResults))),
    ]);
    final field = Padding(
      padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 4),
      child: VoiceSearchField(
        scope: widget.chapters,
        fieldKey: const ValueKey('watch-chapter-search'),
        controller: _search,
        focusNode: _searchFocus,
        scrollPadding: EdgeInsets.fromLTRB(
            20,
            20,
            20,
            widget.inline
                ? kMinInteractiveDimension + extent! + bottomInset
                : 20),
        onChanged: _filter,
        textInputAction: TextInputAction.search,
        decoration: InputDecoration(
          isDense: true,
          hintText: locals.search,
          prefixIcon: const Icon(Icons.search_rounded),
          suffixIcon: _search.text.isEmpty
              ? null
              : IconButton(
                  tooltip: MaterialLocalizations.of(context).clearButtonTooltip,
                  icon: const Icon(Icons.clear_rounded),
                  onPressed: () {
                    _search.clear();
                    _filter('');
                  },
                ),
        ),
      ),
    );
    if (widget.inline) {
      return Column(mainAxisSize: MainAxisSize.min, children: [
        field,
        ConstrainedBox(
            constraints: BoxConstraints(maxHeight: 4 * extent!),
            child: results),
        SizedBox(height: bottomInset),
      ]);
    }
    return LayoutBuilder(builder: (context, constraints) {
      // Keep a result tappable when a landscape keyboard leaves little height.
      final beside = !widget.tv &&
          MediaQuery.viewInsetsOf(context).bottom > 0 &&
          constraints.maxWidth >= 480 &&
          constraints.maxHeight < extent! + kMinInteractiveDimension;
      return Flex(
          direction: beside ? Axis.horizontal : Axis.vertical,
          children: [
            SizedBox(
                width: beside ? constraints.maxWidth * .4 : null, child: field),
            Expanded(child: results),
          ]);
    });
  }
}
