import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_bloc/flutter_bloc.dart';

import '../../../../app/states/app.dart';
import '../../../../globals.dart';
import '../../../../l10n/generated/app_localizations.dart';
import '../../../../settings/models/db/server.dart';
import '../../../../utils/motion.dart';
import '../../../../utils/states/item_list.dart';
import '../../../../utils/views/tv/components/tv_button.dart';
import '../../../../utils/views/tv/components/tv_overscan.dart';
import '../../../models/video.dart';
import '../../../models/watch_video_selection.dart';
import '../../../states/video_in_list.dart';
import '../../../states/history.dart';
import '../../components/history_video.dart';
import '../../components/video_thumbnail.dart';
import '../components/video_item.dart';

class TvHistoryScreen extends StatefulWidget {
  final Future<void> Function(BuildContext context, Video video)? onOpenVideo;

  final bool music;

  const TvHistoryScreen({super.key, this.onOpenVideo, this.music = false});

  @override
  State<TvHistoryScreen> createState() => _TvHistoryScreenState();
}

class _TvHistoryScreenState extends State<TvHistoryScreen> {
  HistorySource? selected;

  @override
  Widget build(BuildContext context) {
    final loggedIn = context.select((AppCubit app) => app.isLoggedIn);
    final (sessionRevision, server) = context.select(
        (AppCubit app) => (app.state.sessionRevision, app.state.server));
    final source = HistorySource.forView(selected,
        music: widget.music, signedIn: loggedIn);
    final locals = AppLocalizations.of(context)!;
    return BlocProvider(
      // Discard in-flight account requests when changing source or account.
      key: ValueKey((source, sessionRevision, ObjectKey(server), db.profileId)),
      create: (_) => ItemListCubit<String>(ItemListState(
        itemList: HistoryPages(
          getItemsFunc: (page, size) =>
              source.page(page, size, account: server),
        ),
      )),
      child: Scaffold(
        body: TvOverscan(
          child: BlocBuilder<ItemListCubit<String>, ItemListState<String>>(
            builder: (context, state) {
              final list = context.read<ItemListCubit<String>>();
              final hasError = state.error != ItemListErrors.none;
              return Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(
                      widget.music
                          ? locals.musicPlaybackHistory
                          : locals.history,
                      style: Theme.of(context).textTheme.titleLarge),
                  Padding(
                    padding: const EdgeInsets.symmetric(vertical: 12),
                    child: SingleChildScrollView(
                        scrollDirection: Axis.horizontal,
                        child: Wrap(
                          spacing: 12,
                          children: [
                            if (!widget.music)
                              for (final item in [
                                HistorySource.video,
                                HistorySource.device,
                                if (loggedIn) HistorySource.server,
                              ])
                                _action(
                                  key: ValueKey(
                                      'tv-history-${item == HistorySource.video ? "local" : item.name}'),
                                  label: item.label(locals),
                                  icon: item == source
                                      ? Icons.check
                                      : item == HistorySource.server
                                          ? Icons.cloud_outlined
                                          : Icons.tv,
                                  autofocus: item == source,
                                  onPressed: (_) =>
                                      setState(() => selected = item),
                                ),
                            _action(
                              key: const ValueKey('tv-history-refresh'),
                              label: locals.refresh,
                              autofocus: widget.music,
                              icon: Icons.refresh,
                              onPressed: (_) {
                                if (!state.loading) {
                                  if (!widget.music) {
                                    unawaited(service.syncHistory());
                                  }
                                  list.refreshItems();
                                }
                              },
                            ),
                          ],
                        )),
                  ),
                  if (state.loading)
                    const SizedBox(
                      height: 3,
                      child: MotionLoadingIndicator(
                          child: LinearProgressIndicator()),
                    )
                  else
                    const SizedBox(height: 3),
                  Expanded(
                    child: state.items.isEmpty
                        ? Center(
                            child: Text(!state.loading && !hasError
                                ? (widget.music
                                    ? locals.noMusicPlaybackHistory
                                    : locals.noHistory)
                                : ''),
                          )
                        : GridView.builder(
                            controller: list.scrollController,
                            gridDelegate: TvVideoGridDelegate(context),
                            itemCount: state.items.length,
                            findChildIndexCallback: (key) {
                              final index = state.items
                                  .indexOf((key as ValueKey<String>).value);
                              return index < 0 ? null : index;
                            },
                            itemBuilder: (context, index) => _HistoryVideo(
                              key: ValueKey(state.items[index]),
                              videoId: state.items[index],
                              source: source,
                              historyAccount: server,
                              onOpen: (cardContext, video) async {
                                if (source == HistorySource.server &&
                                    !service.isCurrentServerHistoryAccount(
                                        server)) {
                                  return;
                                }
                                final oldIndex =
                                    list.state.items.indexOf(video.videoId);
                                final rowHeight = cardContext.size?.height;
                                if (widget.onOpenVideo != null) {
                                  await widget.onOpenVideo!(cardContext, video);
                                } else {
                                  await openHistoryEntry(
                                      cardContext, source, video,
                                      television: true);
                                }
                                if (cardContext.mounted) {
                                  cardContext
                                      .read<VideoInListCubit>()
                                      .updateProgress();
                                }
                                if (list.isClosed) return;
                                await list.refreshItems();
                                if (list.isClosed) return;
                                final newIndex =
                                    list.state.items.indexOf(video.videoId);
                                if (newIndex >= 0 &&
                                    newIndex != oldIndex &&
                                    rowHeight != null &&
                                    list.scrollController.hasClients) {
                                  // Playback moves local history to the front.
                                  // Move the viewport before the refreshed grid
                                  // lays out, keeping its focused child alive.
                                  list.scrollController.jumpTo(((newIndex ~/
                                              TvVideoGridDelegate.columns) *
                                          rowHeight)
                                      .clamp(
                                          0,
                                          list.scrollController.position
                                              .maxScrollExtent));
                                }
                              },
                            ),
                          ),
                  ),
                  if (hasError)
                    Padding(
                      padding: const EdgeInsets.symmetric(vertical: 8),
                      child: Text(switch (state.error) {
                        ItemListErrors.nerdVpnApprovalPending =>
                          locals.nerdVpnAccessPendingShort,
                        ItemListErrors.invalidScope =>
                          locals.itemListErrorInvalidScope,
                        _ => locals.itemlistErrorGeneric,
                      }),
                    ),
                  if (hasError || list.state.itemList.getHasMore())
                    _action(
                      key: const ValueKey('tv-history-more'),
                      label: hasError ? locals.retry : locals.loadMore,
                      icon: hasError ? Icons.refresh : Icons.expand_more,
                      onPressed: (_) {
                        if (!state.loading) {
                          hasError ? list.retryItems() : list.getMoreItems();
                        }
                      },
                    ),
                ],
              );
            },
          ),
        ),
      ),
    );
  }
}

Widget _action({
  required Key key,
  required String label,
  required IconData icon,
  required void Function(BuildContext) onPressed,
  bool autofocus = false,
}) =>
    IntrinsicWidth(
        child: TvButton(
      key: key,
      autofocus: autofocus,
      onPressed: onPressed,
      child: Padding(
        padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 10),
        child: Row(mainAxisSize: MainAxisSize.min, children: [
          Icon(icon),
          const SizedBox(width: 8),
          Text(label),
        ]),
      ),
    ));

class _HistoryVideo extends StatefulWidget {
  final String videoId;
  final HistorySource source;
  final Server? historyAccount;
  final Future<void> Function(BuildContext context, Video video) onOpen;

  const _HistoryVideo(
      {super.key,
      required this.videoId,
      required this.source,
      this.historyAccount,
      required this.onOpen});

  @override
  State<_HistoryVideo> createState() => _HistoryVideoState();
}

class _HistoryVideoState extends State<_HistoryVideo> {
  late Future<Video> _video = _loadVideo();

  Future<Video> _loadVideo() async {
    // Viewing server history must not mark its entries watched on this device.
    if (widget.source != HistorySource.server) {
      return widget.source.cached(widget.videoId)?.toVideo() ??
          await service.getVideo(widget.videoId);
    }
    final source = widget.historyAccount == null
        ? null
        : WatchVideoAccount.fromServer(widget.historyAccount!);
    final account = source?.resolve(db);
    if (account == null) {
      throw StateError('The history account is unavailable.');
    }
    final cached = widget.source.cached(widget.videoId);
    if (cached != null &&
        !service.isCurrentServerHistoryAccount(widget.historyAccount)) {
      throw StateError('The selected history account changed.');
    }
    final video = cached?.toVideo() ??
        await service.getServerHistoryVideo(
            widget.videoId, widget.historyAccount!);
    return WatchVideoSelection.bind(video, account);
  }

  @override
  Widget build(BuildContext context) {
    final locals = AppLocalizations.of(context)!;
    return FutureBuilder<Video>(
      future: _video,
      builder: (context, snapshot) {
        if (snapshot.hasError) {
          return Center(
            child: _action(
              key: ValueKey('tv-history-video-retry-${widget.videoId}'),
              label: '${locals.retry}\n${widget.videoId}',
              icon: Icons.refresh,
              onPressed: (_) => setState(() {
                _video = _loadVideo();
              }),
            ),
          );
        }
        final video = snapshot.data;
        if (video == null) {
          return const Center(
            child: MotionLoadingIndicator(child: CircularProgressIndicator()),
          );
        }
        return WatchArtworkScope(
          video: video,
          child: TvVideoItem(
            key: ValueKey(widget.videoId),
            video: video,
            musicArtwork: widget.source == HistorySource.music,
            autoFocus: false,
            onSelect: widget.onOpen,
            playbackInstanceVideo: (_, video) =>
                historyPlaybackInstanceVideo(widget.source, video),
            onFocusChange: (focused) {
              if (focused) {
                Scrollable.ensureVisible(context,
                    duration: AppMotion.duration(context),
                    alignmentPolicy:
                        ScrollPositionAlignmentPolicy.keepVisibleAtEnd);
              }
            },
          ),
        );
      },
    );
  }
}
