import 'package:clipious/globals.dart';
import 'package:clipious/l10n/generated/app_localizations.dart';
import 'package:clipious/player/states/player.dart';
import 'package:clipious/settings/states/settings.dart';
import 'package:clipious/videos/models/video.dart';
import 'package:clipious/videos/views/components/video_transcript_button.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter_bloc/flutter_bloc.dart';

import 'playback_speed_controls.dart';

/// Visible playback actions for Flow's expanded watch information surface.
/// Commands continue to reach the mounted Videre decoder through PlayerCubit.
class WatchPlaybackActions extends StatelessWidget {
  final Video video;
  final List<Widget> trailingActions;

  const WatchPlaybackActions({
    super.key,
    required this.video,
    this.trailingActions = const [],
  });

  @override
  Widget build(BuildContext context) {
    final player = context.read<PlayerCubit>();
    final state = context.watch<PlayerCubit>().state;
    final settings = context.watch<SettingsCubit>();
    final locals = AppLocalizations.of(context)!;
    final colors = Theme.of(context).colorScheme;
    final profile = db.profileId;
    final generation = player.backendPlaybackGeneration;
    final queueId = state.currentQueueId;
    final audio = state.isAudio;

    bool current() =>
        !player.isClosed &&
        db.profileId == profile &&
        player.backendPlaybackGeneration == generation &&
        player.state.currentQueueId == queueId &&
        player.state.currentlyPlaying?.videoId == video.videoId &&
        player.state.isAudio == audio &&
        !player.state.isHidden &&
        !player.state.isClosing;

    final enabled = current();
    final pitchSupported =
        !kIsWeb && defaultTargetPlatform == TargetPlatform.android;
    final repeat = settings.state.playerRepeatMode;

    void openRate() => showPlaybackSpeedSheet(
          context,
          initialSpeed: player.state.speed,
          onChanged: (value) {
            if (current()) player.setSpeed(value);
          },
          initialPitchSemitones: player.state.pitchSemitones,
          onPitchChanged: pitchSupported
              ? (value) {
                  if (current()) player.setPitchSemitones(value);
                }
              : null,
        );

    final modeLabel = audio ? locals.audio : locals.watchVideo;
    final modeIcon = audio ? Icons.audiotrack : Icons.ondemand_video;
    final switchMode = enabled && video.liveNow != true
        ? () {
            if (current()) player.requestAudioMode(!audio);
          }
        : null;
    final actions = [
      VideoTranscriptButton(video: video, enabled: enabled, isCurrent: current),
      IconButton(
        key: const ValueKey('watch-speed-open'),
        tooltip:
            '${pitchSupported ? locals.playbackSpeedAndPitch : locals.playbackSpeed} · ${state.speed}×',
        icon: const Icon(Icons.speed),
        onPressed: enabled
            ? () {
                if (current()) openRate();
              }
            : null,
      ),
      IconButton(
        key: const ValueKey('watch-repeat'),
        tooltip: switch (repeat) {
          PlayerRepeat.noRepeat => locals.musicRepeatOff,
          PlayerRepeat.repeatAll => locals.musicRepeatAll,
          PlayerRepeat.repeatOne => locals.watchRepeatOne,
        },
        isSelected: repeat != PlayerRepeat.noRepeat,
        style: repeat == PlayerRepeat.noRepeat
            ? null
            : IconButton.styleFrom(backgroundColor: colors.secondaryContainer),
        icon: Icon(
            repeat == PlayerRepeat.repeatOne ? Icons.repeat_one : Icons.repeat),
        onPressed: enabled
            ? () {
                if (current()) settings.setNextRepeatMode();
              }
            : null,
      ),
      ...trailingActions,
    ];
    return LayoutBuilder(builder: (_, constraints) {
      final modeWidth =
          constraints.maxWidth - actions.length * kMinInteractiveDimension;
      final labelStyle = Theme.of(context).textTheme.labelMedium;
      final label = TextPainter(
        text: TextSpan(text: modeLabel, style: labelStyle),
        textDirection: Directionality.of(context),
        textScaler: MediaQuery.textScalerOf(context),
        maxLines: 1,
      )..layout();
      final showModeLabel = modeWidth >= label.width + 50;
      label.dispose();
      final mode = MergeSemantics(
        child: Semantics(
          toggled: audio,
          child: showModeLabel
              ? FilledButton.tonalIcon(
                  key: const ValueKey('watch-mode-toggle'),
                  style: FilledButton.styleFrom(
                    backgroundColor: colors.surfaceContainerHighest,
                    foregroundColor: colors.onSurface,
                    padding:
                        const EdgeInsets.symmetric(horizontal: 10, vertical: 6),
                    minimumSize: const Size(48, 32),
                    tapTargetSize: MaterialTapTargetSize.padded,
                    visualDensity: VisualDensity.standard,
                    textStyle: labelStyle,
                  ),
                  onPressed: switchMode,
                  icon: Icon(modeIcon, size: 18),
                  label: Text(modeLabel,
                      maxLines: 1, overflow: TextOverflow.ellipsis),
                )
              : IconButton.filledTonal(
                  key: const ValueKey('watch-mode-toggle'),
                  tooltip: modeLabel,
                  onPressed: switchMode,
                  icon: Icon(modeIcon, size: 20),
                ),
        ),
      );
      final targets = [
        for (final action in actions)
          SizedBox.square(dimension: kMinInteractiveDimension, child: action),
      ];
      const key = ValueKey('watch-playback-actions');
      if (modeWidth < kMinInteractiveDimension) {
        return Wrap(
          key: key,
          crossAxisAlignment: WrapCrossAlignment.center,
          children: [
            SizedBox.square(dimension: kMinInteractiveDimension, child: mode),
            ...targets,
          ],
        );
      }
      return Row(key: key, children: [
        Expanded(
          child: Align(
            alignment: AlignmentDirectional.centerStart,
            child: mode,
          ),
        ),
        ...targets,
      ]);
    });
  }
}
