import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import '../../../l10n/generated/app_localizations.dart';
import '../../../utils/views/components/thumbnail.dart';
import '../../models/music_card_origin.dart';
import '../../models/music_track.dart';
import '../../services/music_visibility.dart';
import '../screens/music.dart';
import 'community_music_artwork.dart';
import 'music_card_playback.dart';
import 'music_browse_preload.dart';
import 'music_list_scroll_physics.dart';
import 'music_collection_panes.dart';
import 'music_discovery_snooze.dart';
import 'music_discovery_song_selection.dart';
import 'music_library_actions.dart';
import 'music_selection_row.dart';
import 'music_song_hold.dart';
import 'music_status_title.dart';
import 'music_song_row_swipe.dart';
import 'music_song_selection_bar.dart';
import 'music_screen_privacy.dart';

/// A recommendation shelf opens as a playable collection with no catalog
/// playlist ID.
class MusicRecommendationCollection extends StatefulWidget {
  final String title;
  final String? collectionId;
  final List<MusicTrack> tracks;
  final bool Function() isCurrent;
  final List<MusicTrack> Function(Iterable<MusicTrack>) eligible;
  final Listenable changes;
  final MusicVisibility? snooze;
  final Widget? Function(int visibleCount)? statusForCount;
  final Object? selectionSource;

  const MusicRecommendationCollection({
    super.key,
    required this.title,
    this.collectionId,
    required this.tracks,
    required this.isCurrent,
    required this.eligible,
    required this.changes,
    this.snooze,
    this.statusForCount,
    this.selectionSource,
  });

  @override
  State<MusicRecommendationCollection> createState() =>
      _MusicRecommendationCollectionState();
}

class _MusicRecommendationCollectionState
    extends State<MusicRecommendationCollection> {
  int _playRequest = 0;

  bool get _current =>
      mounted &&
      widget.isCurrent() &&
      (ModalRoute.of(context)?.isCurrent ?? true);

  List<MusicTrack> get _tracks =>
      widget.isCurrent() ? widget.eligible(widget.tracks) : const [];

  MusicCardOrigin? _origin([String? entryId]) {
    final id = widget.collectionId;
    return id == null
        ? null
        : (
            surface: MusicCardSurface.recommendationCollection,
            collectionId: id,
            entryId: entryId,
          );
  }

  Future<void> _play(
      {String? from,
      int ordinal = 0,
      bool shuffle = false,
      MusicSelectionOccurrence? selection}) async {
    if (!_current) return;
    final tracks = _tracks;
    if (tracks.isEmpty) return;
    final videos = [for (final track in tracks) track.toVideo()];
    if (shuffle) videos.shuffle();
    final index = from == null
        ? 0
        : videos.indexed
            .where((row) => row.$2.videoId == from)
            .elementAtOrNull(ordinal)
            ?.$1;
    if (index == null) return;
    final origin = shuffle || ordinal > 0 ? null : _origin(from);
    final request = ++_playRequest;
    if (selection != null) {
      return selectMusicRow(
          context,
          selection,
          (active) => MusicScreen.playResultSong(context, videos[index],
              queueTitle: widget.title, cardOrigin: origin, isCurrent: active),
          isCurrent: widget.isCurrent);
    }
    try {
      await MusicScreen.playTracks(context, videos,
          queueTitle: widget.title, startIndex: index, cardOrigin: origin);
    } catch (_) {
      if (mounted && request == _playRequest && _current) {
        ScaffoldMessenger.of(context).showSnackBar(SnackBar(
            content: Text(AppLocalizations.of(context)!.musicPlaybackError)));
      }
    }
  }

  Widget _art(MusicTrack? track, {required double size, bool songRow = false}) {
    final colors = Theme.of(context).colorScheme;
    final shape = BorderRadius.circular(6);
    final images = track?.displayThumbnails;
    final fallback = images == null || images.isEmpty
        ? DecoratedBox(
            decoration: BoxDecoration(
                color: colors.surfaceContainerHigh, borderRadius: shape),
            child: const Icon(Icons.queue_music_rounded),
          )
        : Thumbnail(
            musicArtwork: true,
            images: images,
            decoration: BoxDecoration(borderRadius: shape));
    return ExcludeSemantics(
      child: SizedBox.square(
        dimension: size,
        child: songRow && track != null
            ? CommunityMusicArtwork(
                videoId: track.videoId,
                music: track.musicMetadata,
                durationSeconds: track.durationSeconds,
                fallback: fallback)
            : fallback,
      ),
    );
  }

  @override
  Widget build(BuildContext context) =>
      MusicScreenPrivacySurface(child: _buildCollection(context));

  Widget _buildCollection(BuildContext context) => Shortcuts(
        shortcuts: {
          LogicalKeySet(LogicalKeyboardKey.select): const ActivateIntent(),
        },
        child: Scaffold(
          appBar: AppBar(title: Text(widget.title)),
          body: SafeArea(
            child: ListenableBuilder(
              listenable: widget.changes,
              builder: (context, _) {
                final locals = AppLocalizations.of(context)!;
                final tracks = _tracks;
                final status = widget.statusForCount?.call(tracks.length);
                final counts = <String, int>{};
                final ordinals = [
                  for (final track in tracks)
                    counts.update(track.videoId, (n) => n + 1,
                        ifAbsent: () => 0)
                ];
                final playAll = _origin();
                final playing = playAll == null
                    ? null
                    : watchMusicCardPlaying(context, playAll);
                final details = Padding(
                  padding: const EdgeInsets.fromLTRB(16, 16, 16, 12),
                  child: Column(children: [
                    if (MediaQuery.sizeOf(context).height >= 480) ...[
                      _art(tracks.firstOrNull, size: 180),
                      const SizedBox(height: 12),
                    ],
                    if (tracks.isNotEmpty) ...[
                      Text(locals.musicTrackCount(tracks.length)),
                      const SizedBox(height: 12),
                      Wrap(
                        alignment: WrapAlignment.center,
                        spacing: 8,
                        runSpacing: 6,
                        children: [
                          FilledButton.icon(
                            key: const ValueKey('music-collection-play'),
                            onPressed: playAll == null
                                ? () => _play()
                                : () => activateMusicCard(
                                    context, playAll, () => _play()),
                            icon: Icon(playing == true
                                ? Icons.pause_rounded
                                : Icons.play_arrow_rounded),
                            label: Text(
                                musicCardPlaybackHint(context, playing) ??
                                    locals.musicPlayAll),
                          ),
                          if (tracks.length > 1)
                            FilledButton.tonalIcon(
                              key: const ValueKey('music-collection-shuffle'),
                              onPressed: () => _play(shuffle: true),
                              icon: const Icon(Icons.shuffle_rounded),
                              label: Text(locals.musicShuffle),
                            ),
                        ],
                      ),
                    ] else if (status == null)
                      Text(locals.musicEmptyCollection),
                    if (status != null) status,
                  ]),
                );
                return MusicDiscoverySongSelection(
                  source: (
                    widget.collectionId,
                    widget.selectionSource ?? widget.tracks
                  ),
                  songs: [for (final track in tracks) track.toVideo()],
                  isCurrent: widget.isCurrent,
                  fill: true,
                  builder: (context, selection) {
                    final songs = SliverList.builder(
                      key: const ValueKey('music-recommendation-tracks'),
                      itemCount: tracks.length,
                      itemBuilder: (_, index) => Builder(builder: (context) {
                        final song = tracks[index];
                        final video = song.toVideo();
                        final artists = song.artists.join(', ');
                        final visibility = widget.snooze;
                        final recommendation = visibility == null
                            ? null
                            : MusicSongRecommendation(
                                isCurrent: () => _current,
                                onSnooze: () => showMusicDiscoverySnooze(
                                    context, visibility, song, () => _current),
                              );
                        final ordinal = ordinals[index];
                        final origin =
                            ordinal == 0 ? _origin(song.videoId) : null;
                        final occurrence = MusicSelectionOccurrence(source: (
                          MusicCardSurface.recommendationCollection,
                          widget.collectionId ?? widget.title
                        ), id: (
                          song.videoId,
                          ordinal
                        ), title: song.title);
                        final playing = origin == null
                            ? null
                            : watchMusicCardPlaying(context, origin);
                        final indicator = musicCardPlaybackIcon(playing);
                        Future<void> tap() => _play(
                            from: song.videoId,
                            ordinal: ordinal,
                            selection: occurrence);
                        void activate() {
                          if (!_current) return;
                          if (origin == null) {
                            tap();
                          } else {
                            activateMusicCard(context, origin, tap);
                          }
                        }

                        final selected = selection.selected(index);
                        final select = selection.toggle(index);
                        final actions = MusicLibraryActions(
                          videos: [video],
                          recommendation: recommendation,
                          onPlay: tap,
                          onSelectSong: select,
                        );
                        final hold = selected == null
                            ? () => actions.openSongMenu(context,
                                isCurrent: () => _current)
                            : null;
                        final tile = Semantics(
                          onTapHint: selected == null
                              ? musicCardPlaybackHint(context, playing)
                              : null,
                          child: ListTile(
                            selected: selected == true,
                            selectedTileColor: Theme.of(context)
                                .colorScheme
                                .secondaryContainer,
                            onTap: selected == null ? activate : select,
                            onLongPress: hold,
                            leading: MusicSelectionRowIndicator(
                                occurrence: occurrence,
                                child: _art(song, size: 48, songRow: true)),
                            title: MusicStatusTitle.song(
                                video: video,
                                child: Text(song.title,
                                    maxLines: 1,
                                    overflow: TextOverflow.ellipsis)),
                            subtitle: artists.isEmpty
                                ? null
                                : Text(artists,
                                    maxLines: 1,
                                    overflow: TextOverflow.ellipsis),
                            trailing:
                                Row(mainAxisSize: MainAxisSize.min, children: [
                              if (selected == null) ...[
                                if (indicator != null) indicator,
                                actions,
                              ] else
                                MusicSongSelectButton(
                                    selected: selected, onPressed: select),
                            ]),
                          ),
                        );
                        return MusicSongRowSwipe(
                          key: ValueKey(ordinal == 0
                              ? 'music-collection-${song.videoId}'
                              : 'music-collection-${song.videoId}-$ordinal'),
                          onAction: selected == null
                              ? (action) => MusicLibraryActions.queueSong(
                                  context, video, action)
                              : null,
                          child: MusicSongHold(
                              onHold: hold,
                              child: MusicBrowsePreload(
                                  song: video,
                                  index: index,
                                  occurrence: occurrence,
                                  isCurrent: () => selected == null && _current,
                                  child: tile)),
                        );
                      }),
                    );
                    return MusicCollectionPanes(
                      details: details,
                      buildTracks: (_, split) => CustomScrollView(
                        physics: const MusicListScrollPhysics(),
                        slivers: [
                          if (!split) SliverToBoxAdapter(child: details),
                          songs,
                        ],
                      ),
                    );
                  },
                );
              },
            ),
          ),
        ),
      );
}
