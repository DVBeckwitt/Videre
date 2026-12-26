import 'dart:async';

import 'package:flutter/material.dart';
import 'package:clipious/app/states/app.dart';
import 'package:flutter_bloc/flutter_bloc.dart';
import 'package:clipious/l10n/generated/app_localizations.dart';
import 'package:clipious/globals.dart';
import 'package:clipious/utils/states/item_list.dart';
import 'package:clipious/utils/motion.dart';
import 'package:clipious/utils/views/components/top_loading.dart';
import 'package:clipious/videos/views/components/history_video.dart';

import '../../../home/views/components/active_tab_refresh.dart';
import '../../../utils/views/components/placeholders.dart';
import '../../states/history.dart';

class HistoryView extends StatefulWidget {
  final bool nestedScroll;
  final bool music;

  const HistoryView({super.key, this.nestedScroll = false, this.music = false});

  @override
  State<HistoryView> createState() => _HistoryViewState();
}

class _HistoryViewState extends State<HistoryView> {
  HistorySource? selected;

  Future<void> _confirmRemoval(
      BuildContext context, HistoryCubit history, String? videoId,
      {String? displayedTitle}) async {
    final locals = AppLocalizations.of(context)!;
    final profile = db.profileId;
    final app = context.read<AppCubit>();
    final session = app.state.sessionRevision;
    final server = app.state.server;
    bool current() =>
        context.mounted &&
        !history.isClosed &&
        !app.isClosed &&
        db.profileId == profile &&
        app.state.sessionRevision == session &&
        app.state.server == server &&
        !app.state.globalLoading &&
        !app.state.sessionRecoveryRequired;
    if (!current() ||
        history.source == HistorySource.server &&
            !service.isCurrentServerHistoryAccount(server)) {
      return;
    }
    final confirmed = await showDialog<bool>(
      context: context,
      useRootNavigator: false,
      animationStyle: AppMotion.dialogStyle(context),
      builder: (context) => AlertDialog(
        title:
            Text(videoId == null ? locals.clearHistoryQuestion : locals.delete),
        content: Text(videoId == null
            ? switch (history.source) {
                HistorySource.music => locals.clearMusicPlaybackHistory,
                HistorySource.video => locals.clearVideoPlaybackHistory,
                HistorySource.device => locals.localHistoryClearDescription,
                HistorySource.server => locals.clearHistoryQuestionExplanation,
              }
            : displayedTitle ?? videoId),
        actions: [
          TextButton(
              onPressed: () => Navigator.pop(context, false),
              child: Text(locals.cancel)),
          TextButton(
              onPressed: () => Navigator.pop(context, true),
              child: Text(videoId == null ? locals.ok : locals.delete)),
        ],
      ),
    );
    // Both row and bulk deletion belong to the original source and person,
    // even if that list or session changes while its confirmation is open.
    if (confirmed != true || !current()) return;
    try {
      await history.remove(videoId: videoId, account: server);
    } catch (_) {
      if (!context.mounted || !current()) return;
      ScaffoldMessenger.maybeOf(context)?.showSnackBar(SnackBar(
        content: Text(
            videoId == null ? locals.error : locals.flowRemoveFromHistoryError),
      ));
    }
  }

  @override
  Widget build(BuildContext context) {
    var locals = AppLocalizations.of(context)!;
    final loggedIn = context.select((AppCubit app) => app.isLoggedIn);
    final source = HistorySource.forView(selected,
        music: widget.music, signedIn: loggedIn);
    final session = context.select((AppCubit app) =>
        (app.state.profileId, app.state.sessionRevision, app.state.server));
    return MultiBlocProvider(
      key: ValueKey((source, session.$1, session.$2, ObjectKey(session.$3))),
      providers: [
        BlocProvider(
            create: (BuildContext context) => ItemListCubit<String>(
                ItemListState<String>(
                    itemList: HistoryPages(source, account: session.$3)))),
        BlocProvider(
          create: (context) => HistoryCubit(
              null, context.read<ItemListCubit<String>>(),
              source: source),
        )
      ],
      child: Column(children: [
        if (!widget.music)
          DropdownButton<HistorySource>(
            key: const ValueKey('history-source'),
            isExpanded: true,
            value: source,
            items: [
              for (final item in [
                HistorySource.video,
                HistorySource.device,
                if (loggedIn) HistorySource.server,
              ])
                DropdownMenuItem(
                    value: item,
                    child: Text(item.label(locals),
                        overflow: TextOverflow.ellipsis)),
            ],
            onChanged: (value) {
              if (value != null) setState(() => selected = value);
            },
          ),
        Expanded(child:
            BlocBuilder<ItemListCubit<String>, ItemListState<String>>(
                builder: (context, state) {
          final listCubit = context.read<ItemListCubit<String>>();
          final historyCubit = context.read<HistoryCubit>();
          final error = switch (state.error) {
            ItemListErrors.none => null,
            ItemListErrors.nerdVpnApprovalPending =>
              locals.nerdVpnAccessPendingShort,
            ItemListErrors.invalidScope => locals.itemListErrorInvalidScope,
            _ => locals.itemlistErrorGeneric,
          };
          final hasMore = state.itemList.getHasMore();
          final extraRows =
              state.loading ? 5 : (error != null || hasMore ? 1 : 0);
          Future<void> refresh() {
            if (!widget.music) unawaited(service.syncHistory());
            return listCubit.refreshItems();
          }

          // Keep server rows and their metadata requests when a refresh moves them.
          late final serverRowIndices = {
            for (final (index, id) in state.items.indexed) id: index,
          };
          final list = Stack(
            children: [
              if (!state.loading && state.items.isEmpty && error == null)
                Center(
                    child: Column(mainAxisSize: MainAxisSize.min, children: [
                  Text(widget.music
                      ? locals.noMusicPlaybackHistory
                      : locals.noHistory),
                  IconButton(
                      icon: const Icon(Icons.refresh),
                      tooltip: locals.refresh,
                      onPressed: listCubit.refreshItems),
                ]))
              else
                RefreshIndicator(
                  onRefresh: refresh,
                  child: NotificationListener<ScrollUpdateNotification>(
                    onNotification: (notice) {
                      if (widget.nestedScroll && notice.depth == 0) {
                        listCubit.onScrollEvent(notice.metrics);
                      }
                      return false;
                    },
                    child: ListView.builder(
                      physics: const AlwaysScrollableScrollPhysics(),
                      controller: widget.nestedScroll
                          ? null
                          : listCubit.scrollController,
                      primary: widget.nestedScroll ? true : null,
                      padding: const EdgeInsets.only(top: 3, bottom: 70),
                      itemCount: state.items.length + extraRows,
                      findChildIndexCallback: source == HistorySource.server
                          ? (key) => key is ValueKey<String>
                              ? serverRowIndices[key.value]
                              : null
                          : null,
                      itemBuilder: (context, index) {
                        if (index < state.items.length) {
                          final id = state.items[index];
                          return HistoryVideoView(
                            key: ValueKey(id),
                            videoId: id,
                            source: source,
                            historyAccount: session.$3,
                            onLongPress: (title) => _confirmRemoval(
                                context, historyCubit, id,
                                displayedTitle: title),
                          );
                        }
                        if (state.loading) {
                          return const CompactVideoPlaceHolder();
                        }
                        return Column(
                          children: [
                            if (error != null) Text(error),
                            TextButton(
                              onPressed: error == null
                                  ? listCubit.getMoreItems
                                  : listCubit.retryItems,
                              child: Text(error == null
                                  ? locals.loadMore
                                  : locals.retry),
                            ),
                          ],
                        );
                      },
                    ),
                  ),
                ),
              if (state.loading) const TopListLoading(),
              Positioned(
                  bottom: 15,
                  right: 15,
                  child: FloatingActionButton(
                    heroTag: null,
                    tooltip: locals.clearHistoryQuestion,
                    onPressed: () =>
                        _confirmRemoval(context, historyCubit, null),
                    child: const Icon(Icons.delete),
                  ))
            ],
          );
          return ActiveTabRefresh(
            scrollController:
                widget.nestedScroll ? null : listCubit.scrollController,
            onRefresh: refresh,
            child: list,
          );
        })),
      ]),
    );
  }
}
