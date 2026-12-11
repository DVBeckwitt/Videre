import 'package:flutter/material.dart';
import 'package:flutter_bloc/flutter_bloc.dart';
import 'package:intl/intl.dart';

import '../../app/states/app.dart';
import '../../globals.dart';
import '../../settings/models/db/settings.dart';
import '../../settings/states/settings.dart';
import '../services/podcast_library_service.dart';
import '../services/podcast_progress_store.dart';
import 'play_podcast_episode.dart';
import 'podcast_transcript_action.dart';

export '../services/podcast_library_service.dart' show PodcastFeedEntry;

class RoutedPodcastEpisodes extends StatefulWidget {
  final bool video;
  final Widget Function(BuildContext context, List<PodcastFeedEntry> entries)
      builder;

  const RoutedPodcastEpisodes(
      {super.key, required this.video, required this.builder});

  @override
  State<RoutedPodcastEpisodes> createState() => _RoutedPodcastEpisodesState();
}

class _RoutedPodcastEpisodesState extends State<RoutedPodcastEpisodes> {
  List<PodcastFeedEntry> _source = const [];
  Set<String> _watched = const {};
  List<PodcastFeedEntry> _visible = const [];

  List<PodcastFeedEntry> _visibleVideos(
      List<PodcastFeedEntry> entries, Set<String> watched) {
    if (!identical(entries, _source) || !identical(watched, _watched)) {
      _source = entries;
      _watched = watched;
      _visible = watched.isEmpty
          ? entries
          : entries
              .where((entry) => !watched.contains(entry.episode.id))
              .toList(growable: false);
    }
    return _visible;
  }

  @override
  Widget build(BuildContext context) {
    final owner = context.select((AppCubit? app) => (
          profile: app?.state.profileId,
          changing: app?.state.globalLoading == true ||
              app?.state.sessionRecoveryRequired == true,
        ));
    final preferences = context.select((SettingsCubit? settings) => (
          route: settings?.state.routeRssByMediaType,
          hideWatched:
              widget.video ? settings?.state.hideWatchedSubscriptions : false,
        ));
    if (owner.changing || preferences.route == false) {
      return widget.builder(context, const []);
    }
    final profileId = db.profileId;
    if (owner.profile != null && owner.profile != profileId) {
      return widget.builder(context, const []);
    }
    if (preferences.route == null &&
        db.getSettings(routeRssByMediaTypeSettingName)?.value == 'false') {
      return widget.builder(context, const []);
    }
    final library = PodcastLibraryService.forProfile(db, profileId);
    final hideWatched = preferences.hideWatched ??
        (db.getSettings(hideWatchedSubscriptionsSettingName)?.value == 'true');
    final progress =
        hideWatched ? PodcastProgressStore.forProfile(db, profileId) : null;
    return ListenableBuilder(
      listenable: progress == null
          ? library.changes
          : Listenable.merge([library.changes, progress.watchedChanges]),
      builder: (context, _) {
        final entries = library.episodesByMediaType(video: widget.video);
        return widget.builder(
            context,
            progress == null
                ? entries
                : _visibleVideos(entries, progress.watchedEpisodeIds));
      },
    );
  }
}

class PodcastFeedEpisodeTile extends StatelessWidget {
  final PodcastFeedEntry entry;
  final bool compact;
  final bool autofocus;

  const PodcastFeedEpisodeTile(
      {super.key,
      required this.entry,
      this.compact = false,
      this.autofocus = false});

  @override
  Widget build(BuildContext context) {
    final episode = entry.episode;
    final date = episode.publishedAt;
    final subtitle = [
      entry.feed.title,
      if (!compact && date != null)
        DateFormat.yMMMd(Localizations.localeOf(context).toLanguageTag())
            .format(date.toLocal()),
    ].join(' · ');
    return ListTile(
      autofocus: autofocus,
      dense: compact,
      leading: Icon(episode.isVideo ? Icons.ondemand_video : Icons.podcasts),
      title: Text(episode.title, maxLines: 2, overflow: TextOverflow.ellipsis),
      subtitle: Text(subtitle, maxLines: 1, overflow: TextOverflow.ellipsis),
      trailing: episode.transcripts.isEmpty
          ? null
          : PodcastTranscriptAction(
              episode: episode, profileId: entry.profileId),
      onTap: () => playPodcastEpisode(context,
          episode: episode,
          feedTitle: entry.feed.title,
          profileId: entry.profileId),
    );
  }
}
