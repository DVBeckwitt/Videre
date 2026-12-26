import 'package:auto_route/auto_route.dart';
import 'package:clipious/videos/models/video.dart';
import 'package:clipious/downloads/states/download_manager.dart';
import 'package:clipious/downloads/models/download_source_plan.dart';
import 'package:clipious/videos/views/components/download_modal_sheet.dart';
import 'package:flutter/material.dart';
import 'package:flutter_bloc/flutter_bloc.dart';
import 'package:clipious/l10n/generated/app_localizations.dart';
import 'package:clipious/notifications/views/components/bell_icon.dart';
import 'package:clipious/player/states/player.dart';
import 'package:clipious/playlists/views/components/playlist_inner_view.dart';
import 'package:clipious/playlists/views/tablet/playlist_inner_view.dart';
import 'package:clipious/settings/models/errors/invidious_service_error.dart';
import 'package:clipious/utils.dart';

import '../../../globals.dart';
import '../../../music/models/deleted_music_playlist.dart';
import '../../../settings/models/db/server.dart';
import '../../../utils/models/sharelink.dart';
import '../../../utils/views/components/device_widget.dart';
import '../../../utils/views/components/selected_server.dart';
import '../../../videos/models/watch_video_selection.dart';
import '../../models/playlist.dart';
import '../../models/playlist_reference.dart';
import '../../states/playlist.dart';
import '../components/playlist_bookmark_button.dart';
import '../components/playlist_information.dart';
import '../components/playlist_playback_actions.dart';

@RoutePage()
class PlaylistViewScreen extends StatelessWidget {
  final Playlist playlist;
  final bool canDeleteVideos;
  final PlaylistReference? reference;
  final PlaylistReference? bookmarkOwner;

  const PlaylistViewScreen(
      {super.key,
      required this.playlist,
      required this.canDeleteVideos,
      this.reference,
      this.bookmarkOwner});

  static final _pendingDownload = Expando<bool>();

  // Playlist routes can sit inside the Home navigator under a root dialog.
  static bool _isVisible(ModalRoute<dynamic> route) {
    ModalRoute<dynamic>? current = route;
    while (current != null) {
      if (!current.isCurrent) return false;
      final navigator = current.navigator;
      current = navigator == null ? null : ModalRoute.of(navigator.context);
    }
    return true;
  }

  /// Cached previews need the same owner as fresh metadata, including before
  /// the first page arrives. A missing owner must not use the selected backend.
  Widget scopeArtwork(PlaylistReference? source, Widget child) {
    if (source?.kind != PlaylistSourceKind.account) return child;
    Server? owner;
    if (source!.profileId == db.profileId) {
      try {
        owner = source.resolveServer(db);
      } on StateError {
        // Deleted or moved accounts leave the detail view without artwork.
      }
    }
    return ServerScope(server: owner, child: child);
  }

  void deletePlayList(BuildContext context) {
    final route = ModalRoute.of(context);
    if (route == null || !_isVisible(route)) return;
    var cubit = context.read<PlaylistCubit>();
    var locals = AppLocalizations.of(context)!;
    final source = cubit.bookmarkOwner ?? cubit.reference;
    final recoverable = source?.kind == PlaylistSourceKind.local &&
        source!.profileId == db.profileId &&
        service.canRecoverMusicPlaylist(source.playlistId);
    final notice = recoverable
        ? locals.musicDeletedPlaylistRetention(
            musicPlaylistRecoveryRetention.inDays)
        : locals.irreversibleAction;
    okCancelDialog(context, locals.deletePlayListQ, notice, () async {
      try {
        await cubit.deletePlaylist();
        if (context.mounted && _isVisible(route)) route.navigator?.pop();
      } catch (error) {
        if (context.mounted && _isVisible(route)) {
          showAlertDialog(context, locals.error, [
            Text(error is InvidiousServiceError ? error.message : locals.error)
          ]);
        }
      }
    });
  }

  Future<void> openVideo(BuildContext context, Video video) {
    final playlist = context.read<PlaylistCubit>();
    final id = video.queueEntryId;
    if (id != null &&
        playlist.reference != null &&
        playlist.player.isSkippedMusicVersionTarget(id, video.videoId,
            playlist: playlist.reference)) {
      return showPlaylistEntryActions(context, video);
    }
    return playlist.playEntry(video);
  }

  Future<void> downloadPlaylist(BuildContext context) async {
    final cubit = context.read<PlaylistCubit>();
    final state = cubit.state;
    if (state.loading || !cubit.canPlayEntries || !cubit.loader.complete) {
      return;
    }
    final route = ModalRoute.of(context);
    if (route == null ||
        !_isVisible(route) ||
        _pendingDownload[cubit] == true) {
      return;
    }
    final locals = AppLocalizations.of(context)!;
    _pendingDownload[cubit] = true;
    try {
      final videos = {
        for (final video in state.playlist.videos)
          if (!video.filterHide) video.videoId: video,
      };
      if (videos.isEmpty) return;
      final owner = db.forProfile(db.profileId);
      bool stillRequested() =>
          context.mounted &&
          cubit.canPlayEntries &&
          db.profileId == owner.profileId;

      final sourcePlans = <String, DownloadSourcePlan>{};
      final boundPlans = <WatchVideoAccount?, DownloadSourcePlan>{};
      DownloadSourcePlan? publicPlan;
      for (final video in videos.values) {
        final source = video.watchSource;
        final plan = video.canRoutePublicly
            ? publicPlan ??= await DownloadSourcePlan.forVideo(owner, video)
            : boundPlans[source] ??=
                await DownloadSourcePlan.forVideo(owner, video);
        if (!stillRequested()) return;
        sourcePlans[video.videoId] = plan;
      }
      if (!context.mounted || !_isVisible(route)) return;
      final options = await DownloadModalSheet.showPlaylistOptions(context,
          sourcePlan: sourcePlans.values.first);
      if (options == null ||
          !context.mounted ||
          !stillRequested() ||
          !_isVisible(route)) {
        return;
      }
      final count = await context.read<DownloadManagerCubit>().addDownloads(
          videos.keys,
          quality: options.quality,
          audioOnly: options.audioOnly,
          musicPolicy: options.audioOnly ? options.musicPolicy : null,
          container: options.container,
          videosById: videos,
          sourcePlansById: sourcePlans,
          stillRequested: stillRequested);
      if (context.mounted && stillRequested() && _isVisible(route)) {
        final conflicts = options.audioOnly
            ? videos.keys
                .where((id) =>
                    owner.getDownloadByVideoId(id)?.conflictsWithSponsorChoice(
                        options.musicPolicy.removeSponsorSegments) ==
                    true)
                .length
            : 0;
        final message = [
          if (count > 0 || conflicts == 0)
            '${locals.downloadQueued}: ${locals.nVideos(count)}',
          if (conflicts > 0) locals.downloadExistingSponsorChoice(conflicts),
        ].join(' ');
        ScaffoldMessenger.of(context)
            .showSnackBar(SnackBar(content: Text(message)));
      }
    } catch (error) {
      if (context.mounted && _isVisible(route)) {
        showAlertDialog(context, locals.error, [Text(error.toString())]);
      }
    } finally {
      _pendingDownload[cubit] = null;
    }
  }

  Future<void> removeVideoFromPlayList(BuildContext context, Video v) async {
    if (canDeleteVideos) {
      var locals = AppLocalizations.of(context)!;
      var cubit = context.read<PlaylistCubit>();
      try {
        await cubit.removeVideoFromPlayList(v);
      } catch (err) {
        if (context.mounted) {
          showAlertDialog(context, locals.error, [
            Text(err is InvidiousServiceError ? err.message : locals.error)
          ]);
        }
      }
    }
  }

  @override
  Widget build(BuildContext context) {
    ColorScheme colors = Theme.of(context).colorScheme;
    var locals = AppLocalizations.of(context)!;
    var player = context.read<PlayerCubit>();
    return BlocProvider(
      create: (context) => PlaylistCubit(
          PlaylistState(playlist: playlist), player,
          reference: reference, bookmarkOwner: bookmarkOwner),
      child: BlocBuilder<PlaylistCubit, PlaylistState>(
        builder: (context, playlistState) {
          final cubit = context.read<PlaylistCubit>();
          final source = cubit.reference;
          final canRemove =
              canDeleteVideos && !playlistState.playlist.isEditLocked;
          final hasEntries = playlistState.loading ||
              playlistState.error.isNotEmpty ||
              playlistState.playlist.videos.isNotEmpty;
          final headerActions = <Widget>[
            IconButton(
              tooltip: locals.downloadPlaylist,
              onPressed: playlistState.loading ||
                      !cubit.canPlayEntries ||
                      !cubit.loader.complete ||
                      playlistState.playlist.videos.isEmpty
                  ? null
                  : () => downloadPlaylist(context),
              icon: const Icon(Icons.download),
            ),
            if (!canDeleteVideos && source != null)
              PlaylistBookmarkButton(
                playlist: playlistState.playlist,
                reference: source,
                compact: true,
              ),
            if (source?.kind == PlaylistSourceKind.public)
              IconButton(
                tooltip: locals.share,
                onPressed: () => showSharingSheet(
                    context, PublicPlaylistShareLinks(source!.playlistId)),
                icon: const Icon(Icons.share_outlined),
              ),
            if ((canRemove || bookmarkOwner != null) &&
                playlist.playlistId != localWatchLaterId)
              IconButton(
                tooltip: locals.delete,
                onPressed: () => deletePlayList(context),
                icon: const Icon(Icons.delete_outline),
              ),
            if (!canDeleteVideos && !playlist.isLocal)
              BellIcon(
                  itemId: playlist.playlistId, type: BellIconType.playlist),
          ];
          return scopeArtwork(
              source,
              Scaffold(
                  appBar: AppBar(
                    title: hasEntries
                        ? null
                        : Text(playlist.playlistId == localWatchLaterId
                            ? locals.watchLater
                            : playlistState.playlist.title),
                  ),
                  backgroundColor: colors.surface,
                  body: SafeArea(
                      bottom: false,
                      child: hasEntries
                          ? DeviceWidget(
                              phone: PlaylistInnerView(
                                canDeleteVideos: canRemove,
                                openVideo: openVideo,
                                headerActions: headerActions,
                                removeVideoFromPlaylist:
                                    removeVideoFromPlayList,
                              ),
                              tablet: TabletPlaylistInnerView(
                                canDeleteVideos: canRemove,
                                openVideo: openVideo,
                                headerActions: headerActions,
                                removeVideoFromPlaylist:
                                    removeVideoFromPlayList,
                              ))
                          : ListView(
                              padding: const EdgeInsets.symmetric(
                                  horizontal: innerHorizontalPadding),
                              children: [
                                  const PlaylistInformation(),
                                  Wrap(children: headerActions),
                                  Center(child: Text(locals.noVideoInPlayList)),
                                ]))));
        },
      ),
    );
  }
}
