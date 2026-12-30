import 'package:flutter/widgets.dart';
import 'package:flutter_bloc/flutter_bloc.dart';

import '../../../app/states/app.dart';
import '../../../globals.dart';
import '../../../settings/models/db/server.dart';
import '../../../videos/models/video.dart';
import '../../../videos/views/components/feed_video_branding.dart';
import '../../../videos/views/components/video_thumbnail.dart';
import '../../models/playlist.dart';
import '../../models/playlist_reference.dart';
import '../../states/playlist.dart';

Server? playlistArtworkServer(BuildContext context) {
  final source = context.read<PlaylistCubit>().reference;
  if (source?.kind == PlaylistSourceKind.account) {
    return source!.artworkServer(db);
  }
  return context.select<AppCubit?, Server?>((app) => app?.state.server);
}

/// Wait for the playlist's source before requesting optional public artwork.
/// The per-card loader also requires the member's own public visibility.
Widget playlistEntryBranding(
    BuildContext context, Video video, Widget Function(Video) builder) {
  final cubit = context.read<PlaylistCubit>();
  if (cubit.state.playlist.isLocal && video.watchSource != null) {
    return WatchArtworkScope(video: video, child: builder(video));
  }
  return cubit.canPlayEntries &&
          cubit.reference?.kind == PlaylistSourceKind.public &&
          !cubit.loader.isSourceRestricted &&
          cubit.state.playlist.allowsPublicMemberBranding
      ? FeedVideoBranding(video: video, builder: builder)
      : builder(video);
}
