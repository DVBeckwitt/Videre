import 'package:clipious/globals.dart';
import 'package:clipious/network/media_companion.dart';
import 'package:clipious/network/network_proxy.dart';
import 'package:clipious/settings/models/db/server.dart';
import 'package:clipious/player/models/backend_playback.dart';
import 'package:clipious/utils/views/components/selected_server.dart';
import 'package:clipious/utils/views/components/thumbnail.dart';
import 'package:clipious/utils/models/image_object.dart';
import 'package:clipious/utils/models/paginated_list.dart';
import 'package:flutter/material.dart';

import '../../models/video.dart';

Widget subscriptionVideoArtwork(
    PaginatedList<Object?> list, Video? video, Widget child) {
  if (list is! SubscriptionVideoList || video == null) return child;
  final account = list.artworkAccount(video);
  return account == null
      ? child
      : ServerScope(
          key: ObjectKey(video),
          server: account.resolve(db),
          requireExactEndpoint: true,
          child: child,
        );
}

/// Keeps relative artwork on the saved account that admitted these details.
class WatchArtworkScope extends StatelessWidget {
  final Video? video;
  final Widget child;

  const WatchArtworkScope(
      {super.key, required this.video, required this.child});

  @override
  Widget build(BuildContext context) {
    final route = video?.playbackConnection ?? video?.backendPlayback;
    final binding = video?.watchSource;
    if (route == null && binding == null) return child;
    return ListenableBuilder(
      listenable: mediaCompanionApprovalRevision,
      child: child,
      builder: (context, child) {
        final owner =
            route == null ? binding?.resolve(db) : _playbackOwner(route);
        return ServerScope(
            server: owner, requireExactEndpoint: true, child: child!);
      },
    );
  }

  Server? _playbackOwner(BackendPlayback route) {
    if (!route.isInstanceFallback) {
      // This frontend connection serves metadata independently of a media
      // attempt. Avatar resolution evaluates its latest companion approval.
      final activity = route.activityRoute;
      final saved = activity == null
          ? db.getAccount(route.preferredServer.accountId)
          : activity.liveAccount(route.preferredServer);
      return saved != null &&
              !NetworkProxy.instance.isChanging &&
              saved.gatewayEnabled == route.preferredServer.gatewayEnabled &&
              route.matchesConnection(saved)
          ? saved
          : null;
    }
    if (!route.isAdmitted(db)) return null;
    return route.server.profileId == db.profileId
        ? route.server
        : route.preferredServer;
  }
}

class VideoThumbnailView extends StatelessWidget {
  final String videoId;
  final List<String> thumbnails;
  final List<ImageObject>? images;
  final String? deArrowThumbnail;
  final List<ImageObject>? musicThumbnails;
  final bool musicArtwork;
  final BackendPlayback? playbackSource;
  final Widget? child;
  final BoxDecoration? decoration;

  const VideoThumbnailView(
      {super.key,
      required this.videoId,
      this.thumbnails = const [],
      this.images,
      this.deArrowThumbnail,
      this.musicThumbnails,
      this.musicArtwork = false,
      this.playbackSource,
      this.child,
      this.decoration});

  @override
  Widget build(BuildContext context) {
    final colors = Theme.of(context).colorScheme;
    final hasMusicArtwork = musicThumbnails?.isNotEmpty == true;
    final shape = decoration ??
        BoxDecoration(
          color: colors.surfaceContainerHighest,
          borderRadius: BorderRadius.circular(16),
        );
    return AspectRatio(
      aspectRatio: 16 / 9,
      child: ClipRRect(
        borderRadius: shape.borderRadius?.resolve(Directionality.of(context)) ??
            BorderRadius.zero,
        child: Stack(
          fit: StackFit.expand,
          children: [
            Thumbnail(
              musicArtwork: musicArtwork,
              playbackSource: playbackSource,
              thumbnails: thumbnails,
              images: hasMusicArtwork
                  ? ImageObject.withFallback(
                      musicThumbnails!,
                      images ??
                          [
                            for (final url in thumbnails)
                              ImageObject(null, url, 0, 0)
                          ])
                  : images,
              deArrowThumbnail: hasMusicArtwork ? null : deArrowThumbnail,
              decoration: shape,
            ),
            if (child != null) child!,
          ],
        ),
      ),
    );
  }
}
