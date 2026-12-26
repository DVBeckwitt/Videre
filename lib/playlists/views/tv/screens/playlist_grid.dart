import 'package:clipious/utils/motion.dart';
import 'package:auto_route/annotations.dart';
import 'package:flutter/material.dart';
import 'package:flutter_bloc/flutter_bloc.dart';
import 'package:clipious/l10n/generated/app_localizations.dart';
import 'package:clipious/playlists/models/playlist.dart';
import 'package:clipious/playlists/states/playlist_list.dart';
import 'package:clipious/playlists/views/components/playlist_list.dart';
import 'package:clipious/utils/models/paginated_list.dart';
import 'package:clipious/utils/views/components/placeholders.dart';
import 'package:clipious/utils/views/tv/components/tv_overscan.dart';

@RoutePage()
class TvPlaylistGridScreen extends StatelessWidget {
  final PaginatedList<Playlist> playlistList;
  final String? tags;
  final bool includeSavedPlaylists;

  const TvPlaylistGridScreen(
      {super.key,
      required this.playlistList,
      this.tags,
      this.includeSavedPlaylists = false});

  @override
  Widget build(BuildContext context) {
    var locals = AppLocalizations.of(context)!;
    var textTheme = Theme.of(context).textTheme;
    return buildPlaylistList(context, playlistList,
        includeSavedPlaylists: includeSavedPlaylists,
        builder: (context, state, items) {
      final cubit = context.read<PlaylistListCubit>();
      late final indices = {for (final (i, item) in items.indexed) item.key: i};
      return Scaffold(
        body: TvOverscan(
          child: Column(
            children: [
              Row(
                children: [
                  Text(
                    locals.playlists,
                    style: textTheme.titleLarge,
                  ),
                  state.loading
                      ? const Padding(
                          padding: EdgeInsets.all(8.0),
                          child: SizedBox(
                              width: 15,
                              height: 15,
                              child: MotionLoadingIndicator(
                                  child: CircularProgressIndicator(
                                      strokeWidth: 2))),
                        )
                      : const SizedBox.shrink()
                ],
              ),
              Expanded(
                  child: items.isEmpty && state.error.isNotEmpty
                      ? const Center(
                          child: PlaylistListPageAction(autofocus: true))
                      : GridView.builder(
                          controller: cubit.scrollController,
                          gridDelegate:
                              const SliverGridDelegateWithFixedCrossAxisCount(
                                  crossAxisCount: 3, childAspectRatio: 16 / 13),
                          itemCount: items.length + (state.loading ? 10 : 0),
                          findChildIndexCallback: (key) =>
                              key is ValueKey<String>
                                  ? indices[key.value]
                                  : null,
                          itemBuilder: (context, index) => index < items.length
                              ? playlistLibraryCard(items[index], tv: true)
                              : const TvPlaylistPlaceHolder(),
                        )),
              if (items.isNotEmpty || state.error.isEmpty)
                PlaylistListPageAction(autofocus: items.isEmpty),
            ],
          ),
        ),
      );
    });
  }
}
