import 'package:flutter/widgets.dart';
import 'package:flutter_bloc/flutter_bloc.dart';

import '../../../videos/models/video.dart';
import '../../../videos/views/components/feed_video_branding.dart';
import '../../models/playlist.dart';
import '../../models/playlist_reference.dart';
import '../../states/playlist.dart';

/// Wait for the playlist's source before requesting optional public artwork.
/// The per-card loader also requires the member's own public visibility.
Widget playlistEntryBranding(
    BuildContext context, Video video, Widget Function(Video) builder) {
  final cubit = context.read<PlaylistCubit>();
  return cubit.canPlayEntries &&
          cubit.reference?.kind == PlaylistSourceKind.public &&
          !cubit.loader.isSourceRestricted &&
          cubit.state.playlist.allowsPublicMemberBranding
      ? FeedVideoBranding(video: video, builder: builder)
      : builder(video);
}
