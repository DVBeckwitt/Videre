import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_bloc/flutter_bloc.dart';
import 'package:clipious/utils/views/components/motion_animation.dart';
import 'package:clipious/l10n/generated/app_localizations.dart';
import 'package:clipious/playlists/models/playlist.dart';
import 'package:clipious/playlists/states/playlist_list.dart';
import 'package:clipious/playlists/views/components/add_to_playlist_list.dart';
import 'package:clipious/playlists/views/components/playlist_in_list.dart';
import 'package:clipious/utils.dart';
import 'package:clipious/utils/models/paginated_list.dart';
import 'package:clipious/utils/views/components/device_widget.dart';
import 'package:clipious/utils/views/components/top_loading.dart';

import '../../../app/states/app.dart';
import '../../../globals.dart';
import '../../../home/views/components/active_tab_refresh.dart';
import '../../../utils/views/components/placeholders.dart';
import '../../models/playlist_reference.dart';
import '../../services/playlist_library_service.dart';

class PlaylistList extends StatelessWidget {
  final PaginatedList<Playlist> paginatedList;
  final bool canDeleteVideos;
  final bool small;
  final bool includeSavedPlaylists;
  final bool nestedScroll;

  const PlaylistList(
      {super.key,
      required this.paginatedList,
      required this.canDeleteVideos,
      this.small = false,
      this.includeSavedPlaylists = false,
      this.nestedScroll = false});

  @override
  Widget build(BuildContext context) {
    final appState =
        includeSavedPlaylists ? context.watch<AppCubit>().state : null;
    final library = includeSavedPlaylists
        ? PlaylistLibraryService.forProfile(db, db.profileId)
        : null;
    return BlocProvider(
      key: includeSavedPlaylists
          ? ValueKey((db.profileId, appState?.sessionRevision))
          : null,
      create: (BuildContext context) => PlaylistListCubit(
          PlaylistListState(paginatedList: paginatedList),
          accountChanges: library?.accountChanges),
      child: BlocBuilder<PlaylistListCubit, PlaylistListState>(
        builder: (context, state) {
          final cubit = context.read<PlaylistListCubit>();
          final refresh =
              state.paginatedList.hasRefresh() ? cubit.refreshPlaylists : null;
          final list = ListenableBuilder(
            listenable:
                Listenable.merge([if (library != null) library.changes]),
            builder: (context, _) {
              final items =
                  library?.merge(state.playlists, server: appState?.server) ??
                      state.playlists.map(PlaylistLibraryItem.new).toList();
              final emptyFailure = items.isEmpty && state.error.isNotEmpty;
              Widget card(PlaylistLibraryItem item, {bool tablet = false}) =>
                  PlaylistInList(
                    key: ValueKey(item.key),
                    playlist: item.playlist,
                    reference: item.reference,
                    bookmarkOwner: item.bookmarkOwner,
                    saved: item.saved,
                    canDeleteVideos: canDeleteVideos &&
                        !item.saved &&
                        item.reference?.kind != PlaylistSourceKind.public,
                    small: small,
                    isTablet: tablet,
                    thumbnailsHeight: tablet ? 160 : 95,
                  );
              return Column(
                children: [
                  Expanded(
                    child: Stack(
                      children: [
                        if (emptyFailure)
                          const Center(child: PlaylistListPageAction())
                        else
                          Padding(
                            padding: const EdgeInsets.all(8.0),
                            child: MotionAnimation.fadeIn(
                              child: RefreshIndicator(
                                onRefresh: () async {
                                  if (!small) await refresh?.call();
                                },
                                child: NotificationListener<ScrollNotification>(
                                  onNotification: (notice) {
                                    if (nestedScroll &&
                                        notice.depth == 0 &&
                                        notice is ScrollUpdateNotification) {
                                      cubit.onScrollEvent(notice.metrics);
                                    }
                                    return false;
                                  },
                                  child: DeviceWidget(
                                    forcedTyped:
                                        small ? DeviceType.phone : null,
                                    phone: ListView.builder(
                                      scrollDirection: small
                                          ? Axis.horizontal
                                          : Axis.vertical,
                                      controller: nestedScroll
                                          ? null
                                          : cubit.scrollController,
                                      primary: nestedScroll ? true : null,
                                      itemCount: items.length +
                                          (state.loading ? 7 : 0),
                                      itemBuilder: (context, index) => index <
                                              items.length
                                          ? card(items[index])
                                          : PlaylistPlaceHolder(small: small),
                                    ),
                                    tablet: GridView.builder(
                                      controller: nestedScroll
                                          ? null
                                          : cubit.scrollController,
                                      primary: nestedScroll ? true : null,
                                      itemCount: items.length,
                                      gridDelegate:
                                          SliverGridDelegateWithFixedCrossAxisCount(
                                        childAspectRatio: 16 / 12,
                                        crossAxisCount: getGridCount(context),
                                      ),
                                      itemBuilder: (context, index) =>
                                          card(items[index], tablet: true),
                                    ),
                                  ),
                                ),
                              ),
                            ),
                          ),
                        if (state.loading && !small) const TopListLoading(),
                        if (!small && canDeleteVideos)
                          const Positioned(
                              bottom: 15,
                              right: 15,
                              child: AddPlayListButton()),
                      ],
                    ),
                  ),
                  if (!emptyFailure) const PlaylistListPageAction(),
                ],
              );
            },
          );
          return ActiveTabRefresh(
            scrollController:
                small || nestedScroll ? null : cubit.scrollController,
            onRefresh: refresh,
            child: list,
          );
        },
      ),
    );
  }
}

class PlaylistListPageAction extends StatelessWidget {
  final bool autofocus;

  const PlaylistListPageAction({super.key, this.autofocus = false});

  @override
  Widget build(BuildContext context) {
    final cubit = context.watch<PlaylistListCubit>();
    final state = cubit.state;
    final failed = state.error.isNotEmpty;
    if (state.loading || (!failed && !state.paginatedList.getHasMore())) {
      return const SizedBox.shrink();
    }
    final locals = AppLocalizations.of(context)!;
    return Shortcuts(
      shortcuts: const {
        SingleActivator(LogicalKeyboardKey.select): ActivateIntent(),
      },
      child: TextButton.icon(
        autofocus: autofocus,
        onPressed: failed ? cubit.retry : cubit.getMorePlaylists,
        icon: Icon(failed ? Icons.refresh : Icons.expand_more),
        label: Text(failed ? locals.retry : locals.loadMore),
      ),
    );
  }
}
