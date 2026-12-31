import 'package:clipious/downloads/models/downloaded_video.dart';
import 'package:clipious/l10n/generated/app_localizations.dart';
import 'package:clipious/music/models/music_alternate_upload.dart';
import 'package:clipious/music/views/components/music_playback_artwork.dart';
import 'package:clipious/music/views/components/music_player.dart';
import 'package:clipious/player/models/backend_recovery.dart';
import 'package:clipious/player/models/media_event.dart';
import 'package:clipious/player/states/player.dart';
import 'package:clipious/utils/media_duration.dart';
import 'package:clipious/videos/models/video.dart';
import 'package:clipious/videos/views/components/offline_video_thumbnail.dart';
import 'package:clipious/videos/views/components/video_thumbnail.dart';
import 'package:flutter/material.dart';
import 'package:flutter_bloc/flutter_bloc.dart';

class DesktopTransport extends StatelessWidget {
  const DesktopTransport({
    super.key,
    required this.onExpand,
    required this.onToggleQueue,
    required this.queueOpen,
    required this.volume,
    required this.onVolumeChanged,
  });

  static const height = 104.0;
  final VoidCallback onExpand;
  final VoidCallback onToggleQueue;
  final bool queueOpen;
  final double volume;
  final ValueChanged<double> onVolumeChanged;

  @override
  Widget build(BuildContext context) {
    final player = watchMusicTransport(context);
    final state = player.state;
    final active = !state.isHidden && !state.isClosing;
    final pending = player.openingMusicEntry;
    final entry = active
        ? pending ?? state.currentlyPlaying ?? state.offlineCurrentlyPlaying
        : null;
    final enabled = entry != null && pending == null;
    final locals = AppLocalizations.of(context)!;
    final theme = Theme.of(context);
    final colors = theme.colorScheme;
    final timeline = _Timeline(
      key: ValueKey((
        player.playlistGeneration,
        state.currentQueueId,
        player.playbackPositionGeneration
      )),
      enabled: enabled,
    );
    final metadata = _NowPlaying(
      video: entry is Video ? entry : null,
      offline: entry is DownloadedVideo ? entry : null,
      audio: state.isAudio,
      onExpand: entry == null ? null : onExpand,
    );
    final queue = IconButton(
      tooltip: '${locals.desktopToggleQueue}  Ctrl+J',
      onPressed: onToggleQueue,
      isSelected: queueOpen,
      selectedIcon: Icon(Icons.queue_music_rounded, color: colors.primary),
      icon: const Icon(Icons.queue_music_rounded),
    );

    return Material(
      color: colors.surfaceContainer,
      child: DecoratedBox(
        decoration: BoxDecoration(
          border: Border(top: BorderSide(color: colors.outlineVariant)),
        ),
        child: SizedBox(
          height: height,
          child: SliderTheme(
            data: SliderTheme.of(context).copyWith(
              trackHeight: 4,
              thumbShape: const RoundSliderThumbShape(enabledThumbRadius: 6),
              overlayShape: const RoundSliderOverlayShape(overlayRadius: 12),
            ),
            child: LayoutBuilder(builder: (context, bounds) {
              final compact = bounds.maxWidth < 700;
              final actions = _PlaybackButtons(enabled: enabled);
              final sound = _VolumeControl(
                volume: volume,
                onChanged: onVolumeChanged,
                showSlider: bounds.maxWidth >= 520,
              );
              return Padding(
                padding: EdgeInsets.symmetric(horizontal: compact ? 8 : 16),
                child: compact
                    ? Column(children: [
                        Expanded(
                            child: Row(children: [
                          Expanded(child: metadata),
                          actions,
                          sound,
                          queue,
                        ])),
                        SizedBox(height: 40, child: timeline),
                      ])
                    : Row(children: [
                        Expanded(flex: 3, child: metadata),
                        Expanded(
                            flex: 5,
                            child: Center(
                              child: ConstrainedBox(
                                constraints:
                                    const BoxConstraints(maxWidth: 700),
                                child: Column(
                                  mainAxisSize: MainAxisSize.min,
                                  children: [
                                    actions,
                                    SizedBox(height: 40, child: timeline),
                                  ],
                                ),
                              ),
                            )),
                        Expanded(
                            flex: 3,
                            child: Row(
                              mainAxisAlignment: MainAxisAlignment.end,
                              children: [Flexible(child: sound), queue],
                            )),
                      ]),
              );
            }),
          ),
        ),
      ),
    );
  }
}

class _NowPlaying extends StatelessWidget {
  const _NowPlaying(
      {this.video, this.offline, required this.audio, this.onExpand});

  final Video? video;
  final DownloadedVideo? offline;
  final bool audio;
  final VoidCallback? onExpand;

  @override
  Widget build(BuildContext context) => MusicPlaybackTitles(
        builder: (context, labels) {
          final locals = AppLocalizations.of(context)!;
          final theme = Theme.of(context);
          final song =
              audio ? video?.musicMetadata ?? offline?.musicMetadata : null;
          final rendition = video?.soundingMusicVersion;
          final entry = rendition ?? offline;
          final metadata =
              song == null ? null : rendition?.musicMetadata ?? song;
          final title = metadata == null
              ? video?.title ??
                  offline?.title ??
                  video?.videoId ??
                  locals.desktopNothingPlaying
              : labels.titleOverride(entry) ?? metadata.title;
          final subtitle = metadata == null
              ? video?.author ?? offline?.author ?? ''
              : labels.artistByline(entry, metadata.artist);

          Widget artwork() {
            if (song != null) {
              return MusicPlaybackArtwork(
                  music: song,
                  video: video,
                  offline: offline,
                  placeholderSize: 24);
            }
            if (offline case final download?) {
              return OfflineVideoThumbnail(video: download);
            }
            if (video case final item?
                when item.videoThumbnails.isNotEmpty ||
                    item.deArrowThumbnailUrl != null) {
              return WatchArtworkScope(
                  video: item,
                  child: VideoThumbnailView(
                    videoId: item.videoId,
                    images: item.videoThumbnails,
                    deArrowThumbnail: item.deArrowThumbnailUrl,
                    playbackSource:
                        item.playbackConnection ?? item.backendPlayback,
                    decoration: const BoxDecoration(),
                  ));
            }
            return ColoredBox(
              color: theme.colorScheme.surfaceContainerHighest,
              child: Icon(
                  audio ? Icons.music_note_rounded : Icons.movie_outlined,
                  color: theme.colorScheme.onSurfaceVariant),
            );
          }

          return Tooltip(
            message: onExpand == null
                ? title
                : '${locals.desktopExpandPlayer}\n$title',
            child: InkWell(
              onTap: onExpand,
              borderRadius: BorderRadius.circular(12),
              child: Padding(
                padding: const EdgeInsets.all(6),
                child: LayoutBuilder(builder: (context, bounds) {
                  final wide = bounds.maxWidth >= 240;
                  return Row(children: [
                    if (bounds.maxWidth >= 154) ...[
                      ClipRRect(
                        borderRadius: BorderRadius.circular(8),
                        child: SizedBox(
                          width: wide && !audio && video != null ? 88 : 50,
                          height: 50,
                          child: artwork(),
                        ),
                      ),
                      const SizedBox(width: 12),
                    ],
                    Expanded(
                      child: Column(
                        mainAxisSize: MainAxisSize.min,
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Flexible(
                              child: Text(title,
                                  maxLines: 1,
                                  overflow: TextOverflow.ellipsis,
                                  style: theme.textTheme.titleSmall
                                      ?.copyWith(fontWeight: FontWeight.w600))),
                          if (subtitle.isNotEmpty)
                            Flexible(
                                child: Text(subtitle,
                                    maxLines: 1,
                                    overflow: TextOverflow.ellipsis,
                                    style: theme.textTheme.bodySmall?.copyWith(
                                        color: theme
                                            .colorScheme.onSurfaceVariant))),
                        ],
                      ),
                    ),
                    if (wide && onExpand != null)
                      const Icon(Icons.keyboard_arrow_up_rounded, size: 20),
                  ]);
                }),
              ),
            ),
          );
        },
      );
}

class _PlaybackButtons extends StatelessWidget {
  const _PlaybackButtons({required this.enabled});

  final bool enabled;

  @override
  Widget build(BuildContext context) {
    final locals = AppLocalizations.of(context)!;
    final player = context.read<PlayerCubit>();
    final state = player.state;
    final failed = player.playbackStatus == MediaState.error ||
        state.backendRecovery?.phase == BackendRecoveryPhase.failed;
    final action = failed
        ? locals.retry
        : state.isPlaying
            ? locals.musicPause
            : locals.musicPlay;
    return Row(mainAxisSize: MainAxisSize.min, children: [
      IconButton(
        tooltip: locals.desktopPrevious,
        onPressed: enabled && state.hasQueue ? player.playPrevious : null,
        icon: const Icon(Icons.skip_previous_rounded),
      ),
      Stack(alignment: Alignment.center, children: [
        IconButton.filled(
          tooltip: failed ? action : '$action  Space',
          iconSize: 28,
          onPressed: !enabled
              ? null
              : failed
                  ? player.retryCurrentVideo
                  : player.toggleFromControls,
          icon: Icon(failed
              ? Icons.refresh_rounded
              : state.isPlaying
                  ? Icons.pause_rounded
                  : Icons.play_arrow_rounded),
        ),
        if (!failed && player.playbackStatus.isWaiting)
          const IgnorePointer(
              child: SizedBox.square(
                  dimension: 44,
                  child: CircularProgressIndicator(strokeWidth: 2))),
      ]),
      ListenableBuilder(
        listenable: Listenable.merge(
            [player.musicRequestRevision, player.playlistLoadingRevision]),
        builder: (context, child) => IconButton(
          tooltip: locals.musicMiniPlayerNext,
          onPressed: enabled &&
                  (state.hasQueue ||
                      player.hasMusicRequestSuccessor ||
                      !player.playlistComplete)
              ? player.playNext
              : null,
          icon: child!,
        ),
        child: const Icon(Icons.skip_next_rounded),
      ),
    ]);
  }
}

class _Timeline extends StatefulWidget {
  const _Timeline({super.key, required this.enabled});

  final bool enabled;

  @override
  State<_Timeline> createState() => _TimelineState();
}

class _TimelineState extends State<_Timeline> {
  double? _preview;

  @override
  Widget build(BuildContext context) {
    final player = context.read<PlayerCubit>();
    final (position, buffered, duration, seekable) = context.select(
      (PlayerCubit p) => (
        p.state.position,
        p.state.bufferedPosition,
        p.duration,
        p.canSeekCurrentMedia
      ),
    );
    final locals = AppLocalizations.of(context)!;
    final owner = (
      player.playlistGeneration,
      player.state.currentQueueId,
      player.playbackPositionGeneration
    );
    final live =
        widget.enabled && player.state.currentlyPlaying?.liveNow == true;
    final end = widget.enabled && !live && duration > Duration.zero
        ? duration.inMilliseconds.toDouble()
        : 0.0;
    final enabled = end > 0 && seekable;
    final max = end > 0 ? end : 1.0;
    final value = enabled && _preview != null
        ? _preview!.clamp(0.0, max)
        : position.inMilliseconds.toDouble().clamp(0.0, end);
    String label(double ms) => formatMediaDuration(ms ~/ 1000);
    final theme = Theme.of(context);
    final style = theme.textTheme.labelSmall?.copyWith(
        color: theme.colorScheme.onSurfaceVariant,
        fontFeatures: const [FontFeature.tabularFigures()]);

    void seek(double target) {
      if (!mounted) return;
      setState(() => _preview = null);
      if (player.isClosed ||
          player.state.isHidden ||
          player.state.isClosing ||
          player.openingMusicEntry != null ||
          !player.canSeekCurrentMedia ||
          owner !=
              (
                player.playlistGeneration,
                player.state.currentQueueId,
                player.playbackPositionGeneration
              )) {
        return;
      }
      player.seek(Duration(milliseconds: target.round()));
    }

    return Row(children: [
      Flexible(child: Text(label(value), maxLines: 1, style: style)),
      Expanded(
          flex: 5,
          child: Tooltip(
            message: '${locals.musicPosition}  ← / →',
            child: Slider(
              max: max,
              value: value,
              secondaryTrackValue:
                  buffered.inMilliseconds.toDouble().clamp(0.0, end),
              semanticFormatterCallback: label,
              onChanged: enabled ? (v) => setState(() => _preview = v) : null,
              onChangeEnd: enabled ? seek : null,
            ),
          )),
      Flexible(
          child: Text(live ? locals.streamIsLive : label(end),
              maxLines: 1, style: style)),
    ]);
  }
}

class _VolumeControl extends StatefulWidget {
  const _VolumeControl(
      {required this.volume,
      required this.onChanged,
      required this.showSlider});

  final double volume;
  final ValueChanged<double> onChanged;
  final bool showSlider;

  @override
  State<_VolumeControl> createState() => _VolumeControlState();
}

class _VolumeControlState extends State<_VolumeControl> {
  double _beforeMute = 1;

  @override
  Widget build(BuildContext context) {
    final locals = AppLocalizations.of(context)!;
    final muted = context.select((PlayerCubit p) => p.state.muted);
    final value = muted ? 0.0 : widget.volume;
    final silent = value == 0;

    return Row(mainAxisSize: MainAxisSize.min, children: [
      IconButton(
        tooltip: silent ? locals.desktopUnmute : locals.desktopMute,
        onPressed: () {
          if (!silent) _beforeMute = value;
          widget.onChanged(
              silent ? (widget.volume > 0 ? widget.volume : _beforeMute) : 0);
        },
        icon: Icon(silent
            ? Icons.volume_off_rounded
            : value < 0.5
                ? Icons.volume_down_rounded
                : Icons.volume_up_rounded),
      ),
      if (widget.showSlider)
        Flexible(
            child: SizedBox(
          width: 110,
          child: Tooltip(
            message:
                '${locals.desktopVolume}  ${(value * 100).round()}%  ↑ / ↓',
            child: Slider(
              value: value,
              onChanged: widget.onChanged,
              semanticFormatterCallback: (v) => '${(v * 100).round()}%',
            ),
          ),
        )),
    ]);
  }
}
