import 'package:clipious/utils/motion.dart';
import 'package:auto_route/auto_route.dart';
import 'package:flutter/material.dart';
import 'package:flutter_bloc/flutter_bloc.dart';
import 'package:clipious/l10n/generated/app_localizations.dart';
import 'package:clipious/globals.dart';
import 'package:clipious/playlists/models/playlist.dart';
import 'package:clipious/playlists/states/playlist_in_list.dart';
import 'package:clipious/playlists/views/components/playlist_thumbnail.dart';
import 'package:clipious/router.dart';
import 'package:clipious/utils.dart';
import 'package:clipious/utils/views/components/selected_server.dart';

import '../../states/playlist_list.dart';
import '../../models/playlist_reference.dart';
import '../../../app/states/app.dart';
import '../../../videos/models/video.dart';

const smallPlaylistAspectRatio = 1.54;

class PlaylistInList extends StatelessWidget {
  final Playlist playlist;
  final bool canDeleteVideos;
  final bool isTv;
  final bool small;
  final bool isTablet;
  final double thumbnailsHeight;
  final PlaylistReference? reference;
  final PlaylistReference? bookmarkOwner;
  final bool saved;

  const PlaylistInList(
      {super.key,
      required this.playlist,
      required this.canDeleteVideos,
      this.isTv = false,
      this.small = false,
      this.thumbnailsHeight = 95,
      this.isTablet = false,
      this.reference,
      this.bookmarkOwner,
      this.saved = false});

  Future<void> openPlayList(BuildContext context) async {
    final cubit = context.read<PlaylistListCubit?>();
    final PageRouteInfo route;
    if (isTv) {
      route = TvPlaylistRoute(
          playlist: playlist,
          reference: reference,
          bookmarkOwner: bookmarkOwner,
          canDeleteVideos: false);
    } else {
      route = PlaylistViewRoute(
          playlist: playlist,
          reference: reference,
          bookmarkOwner: bookmarkOwner,
          canDeleteVideos: canDeleteVideos);
    }
    await AutoRouter.of(context).push(route);
    if ((canDeleteVideos || bookmarkOwner != null) &&
        cubit != null &&
        !cubit.isClosed) {
      await cubit.refreshPlaylists();
    }
  }

  @override
  Widget build(BuildContext context) {
    ColorScheme colors = Theme.of(context).colorScheme;
    var textTheme = Theme.of(context).textTheme;
    var locals = AppLocalizations.of(context)!;
    final title = playlist.playlistId == localWatchLaterId
        ? locals.watchLater
        : playlist.title;
    late final count = locals.nVideos(playlist.videoCount);
    late final detail = saved
        ? '${locals.playlistSavedOnDevice} · $count'
        : playlist.isLocal
            ? '${locals.onDevice} · $count'
            : canDeleteVideos || bookmarkOwner != null
                ? '${locals.onServer} · $count'
                : count;

    final owner = bookmarkOwner ?? reference;
    final scoped = owner?.kind == PlaylistSourceKind.account;
    final server = scoped ? owner!.artworkServer(db) : null;
    final selected = scoped ? context.watch<AppCubit>().state.server : null;
    final visible = !scoped ||
        (server != null &&
            server.accountId == selected?.accountId &&
            server.profileId == selected?.profileId &&
            server.url == selected?.url);
    final needsPreview = visible &&
        PlaylistInListCubit.needsPreview(playlist, reference, bookmarkOwner);
    final revision = needsPreview && bookmarkOwner != null
        ? context.read<PlaylistListCubit?>()?.previewRevision
        : null;
    final card = BlocProvider(
      key: ValueKey(
          (playlist.playlistId, bookmarkOwner, needsPreview, revision)),
      create: (context) => PlaylistInListCubit(playlist,
          reference: reference,
          bookmarkOwner: needsPreview ? bookmarkOwner : null),
      child: BlocBuilder<PlaylistInListCubit, Playlist>(
        builder: (context, state) {
          final preview = needsPreview ? state.videos : playlist.videos;
          final publicArtwork = reference == null &&
              playlist.allowsPublicMemberBranding &&
              state.allowsPublicMemberBranding;
          final videos = visible ? preview : const <Video>[];
          if (isTablet) {
            return InkWell(
              borderRadius: BorderRadius.circular(10),
              onTap: () => openPlayList(context),
              child: Padding(
                padding: const EdgeInsets.all(8.0),
                child: Column(
                  mainAxisAlignment: MainAxisAlignment.start,
                  crossAxisAlignment: CrossAxisAlignment.center,
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    SizedBox(
                        height: thumbnailsHeight,
                        child: Padding(
                          padding: const EdgeInsets.all(8.0),
                          child: PlaylistThumbnails(
                            videos: videos,
                            publicPlaylist: publicArtwork,
                          ),
                        )),
                    Text(
                      title,
                      overflow: TextOverflow.ellipsis,
                      maxLines: 2,
                      style: TextStyle(color: colors.primary),
                    ),
                    Text(detail),
                  ],
                ),
              ),
            );
          } else if (isTv) {
            return Focus(
              onKeyEvent: (node, event) =>
                  onTvSelect(event, context, (_) => openPlayList(context)),
              autofocus: false,
              child: AspectRatio(
                aspectRatio: 16 / 13,
                child: Padding(
                    padding: const EdgeInsets.all(8.0),
                    child: Builder(builder: (ctx) {
                      final bool hasFocus = Focus.of(ctx).hasFocus;

                      return GestureDetector(
                        child: AnimatedScale(
                            curve: Curves.easeInOutQuad,
                            duration: AppMotion.duration(
                                context, animationDuration ~/ 2),
                            scale: hasFocus ? 1 : 0.9,
                            child: AnimatedContainer(
                              decoration: BoxDecoration(
                                borderRadius: BorderRadius.circular(15),
                                color: hasFocus
                                    ? colors.primaryContainer
                                    : colors.surface,
                              ),
                              duration: AppMotion.duration(context),
                              child: Padding(
                                padding: const EdgeInsets.all(8.0),
                                child: Column(
                                  crossAxisAlignment: CrossAxisAlignment.center,
                                  children: [
                                    // Allocate the title and count before
                                    // giving the artwork its remaining space.
                                    Flexible(
                                      child: SizedBox(
                                        height: 140,
                                        child: PlaylistThumbnails(
                                          videos: videos,
                                          publicPlaylist: publicArtwork,
                                        ),
                                      ),
                                    ),
                                    Text(
                                      title,
                                      maxLines: 2,
                                      overflow: TextOverflow.ellipsis,
                                      style: textTheme.titleLarge
                                          ?.copyWith(color: colors.primary),
                                    ),
                                    Padding(
                                      padding:
                                          const EdgeInsets.only(bottom: 8.0),
                                      child: Text(
                                        detail,
                                        maxLines: 2,
                                        overflow: TextOverflow.ellipsis,
                                      ),
                                    ),
                                  ],
                                ),
                              ),
                            )),
                      );
                    })),
              ),
            );
          } else if (small) {
            return AspectRatio(
              aspectRatio: smallPlaylistAspectRatio,
              child: InkWell(
                borderRadius: BorderRadius.circular(10),
                onTap: () => openPlayList(context),
                child: Column(
                  mainAxisAlignment: MainAxisAlignment.start,
                  crossAxisAlignment: CrossAxisAlignment.center,
                  children: [
                    PlaylistThumbnails(
                      videos: videos,
                      publicPlaylist: publicArtwork,
                    ),
                    Text(
                      title,
                      overflow: TextOverflow.ellipsis,
                      maxLines: 1,
                      style:
                          textTheme.labelSmall?.copyWith(color: colors.primary),
                    ),
                  ],
                ),
              ),
            );
          } else {
            return InkWell(
              borderRadius: BorderRadius.circular(10),
              onTap: () => openPlayList(context),
              child: Padding(
                padding: const EdgeInsets.all(8.0),
                child: Row(
                  mainAxisAlignment: MainAxisAlignment.start,
                  crossAxisAlignment: CrossAxisAlignment.center,
                  children: [
                    SizedBox(
                        height: 95,
                        child: Padding(
                          padding: const EdgeInsets.all(8.0),
                          child: PlaylistThumbnails(
                            videos: videos,
                            publicPlaylist: publicArtwork,
                          ),
                        )),
                    Expanded(
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        mainAxisAlignment: MainAxisAlignment.spaceEvenly,
                        children: [
                          Text(
                            title,
                            overflow: TextOverflow.ellipsis,
                            maxLines: 2,
                            style: TextStyle(color: colors.primary),
                          ),
                          Text(detail),
                        ],
                      ),
                    )
                  ],
                ),
              ),
            );
          }
        },
      ),
    );
    return scoped
        ? ServerScope(server: server, requireExactEndpoint: true, child: card)
        : card;
  }
}
