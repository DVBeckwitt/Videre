import 'package:flutter/material.dart';
import 'package:flutter_bloc/flutter_bloc.dart';

import '../../app/states/app.dart';
import '../../globals.dart';
import '../../l10n/generated/app_localizations.dart';
import '../../player/states/player.dart';
import '../models/podcast.dart';
import '../services/podcast_downloads.dart';
import 'podcast_video.dart';

final _episodeRequests = Expando<int>();

Future<void> playPodcastEpisode(BuildContext context,
    {required PodcastEpisode episode,
    required String feedTitle,
    required String profileId,
    PodcastDownloads? downloads,
    bool requireOffline = false}) async {
  final app = context.read<AppCubit>();
  final revision = app.state.sessionRevision;
  final player = context.read<PlayerCubit>();
  final request = (_episodeRequests[player] ?? 0) + 1;
  _episodeRequests[player] = request;
  bool current() =>
      context.mounted &&
      !app.isClosed &&
      !player.isClosed &&
      !app.state.globalLoading &&
      !app.state.sessionRecoveryRequired &&
      app.state.sessionRevision == revision &&
      app.state.profileId == profileId &&
      db.profileId == profileId &&
      _episodeRequests[player] == request;
  if (!current()) return;
  final locals = AppLocalizations.of(context)!;
  final messages = ScaffoldMessenger.of(context);
  try {
    final files = downloads ?? PodcastDownloads.forProfile(db, profileId);
    final path = await files.localEpisodePath(episode);
    if (!context.mounted || !current()) return;
    if (requireOffline && path == null) {
      messages
          .showSnackBar(SnackBar(content: Text(locals.podcastDownloadMissing)));
      return;
    }
    if (episode.isVideo) {
      await showPodcastVideo(context,
          episode: episode, profileId: profileId, localPath: path);
    } else {
      await player.podcasts.playEpisode(
          episode: episode,
          feedTitle: feedTitle,
          profileId: profileId,
          localPath: path);
    }
  } catch (_) {
    if (current()) {
      messages
          .showSnackBar(SnackBar(content: Text(locals.podcastPlaybackError)));
    }
  }
}
