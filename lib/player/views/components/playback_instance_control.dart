import 'package:flutter/material.dart';
import 'package:flutter_bloc/flutter_bloc.dart';

import '../../../globals.dart' show db;
import '../../../l10n/generated/app_localizations.dart';
import '../../../music/models/music_alternate_upload.dart';
import '../../../music/services/cached_music.dart';
import '../../../settings/models/db/server.dart';
import '../../../utils.dart' show selectKeyShortcuts;
import '../../../utils/motion.dart';
import '../../../videos/models/ided_video.dart';
import '../../../videos/models/video.dart';
import '../../../videos/states/video.dart';
import '../../models/local_music_playback.dart';
import '../../models/playback_instance_fallback.dart';
import '../../models/playback_queue.dart';
import '../../models/playback_recovery.dart';
import '../../states/player.dart';
import 'player_instance_picker.dart';
import 'player_modal_back_handler.dart';

typedef PlaybackInstanceMenuAction = ({
  String label,
  String? detail,
  Future<void> Function() run,
});

bool _playsFile(Video? video, {required bool offline}) =>
    offline ||
    video?.downloadPlaybackOnly == true ||
    video?.explicitMusicDownload != null ||
    isLocalMusicPlaybackId(video?.videoId) ||
    CachedMusicPlayback.of(video) != null;

String _unavailableReason(AppLocalizations locals, Video? video) {
  if (video?.playbackSourceId is MusicAlternateUpload) {
    return locals.playbackInstanceAlternateUpload;
  }
  if (video != null &&
      (video.hasRestrictedDownloadVisibility ||
          video.title == Video.privatePlaceholderTitle)) {
    return locals.playbackInstanceAccountLimited;
  }
  if (video?.watchSource?.isProvisionalPlaylistOrigin == true) {
    return locals.playbackInstanceVerifyHelp;
  }
  if (video?.watchSource != null) return locals.playbackInstanceAccountLimited;
  return locals.playbackInstanceTemporarilyUnavailable;
}

({String? current, String? reason, IconData icon}) _activeInstance(
    PlayerCubit player, AppLocalizations locals) {
  final state = player.state;
  final video = state.currentlyPlaying;
  if (player.openingMusicEntry != null) {
    return (
      current: null,
      reason: locals.playbackInstanceTemporarilyUnavailable,
      icon: Icons.language,
    );
  }
  if (_playsFile(video, offline: state.offlineCurrentlyPlaying != null)) {
    return (
      current: locals.onDevice,
      reason: locals.playbackInstanceLocal,
      icon: Icons.offline_pin_outlined,
    );
  }
  if (player.activePodcast != null) {
    return (
      current: null,
      reason: locals.playbackInstanceProvider,
      icon: Icons.language,
    );
  }

  // The connection records the admitted route even when the settings or the
  // next backend attempt point at another saved instance.
  final route = video?.playbackConnection ?? video?.backendPlayback;
  final request = state.requestedBackend?.server;
  final failure = player.recordingPlaybackFailure?.instance;
  final profileId = db.profileId;
  final Server? server;
  if (route != null) {
    server = route.server.profileId == profileId || route.isAdmitted(db)
        ? route.server
        : null;
  } else {
    server = failure?.profileId == profileId
        ? failure
        : request?.profileId == profileId
            ? request
            : video?.watchSource?.resolve(db);
  }
  return (
    current: server == null
        ? null
        : locals.playbackInstanceCurrent(playbackInstanceLabel(locals, server)),
    reason: player.canChangePlaybackInstance
        ? null
        : _unavailableReason(locals, video),
    icon: Icons.language,
  );
}

Future<void> _showReason(BuildContext context, String reason) {
  final locals = AppLocalizations.of(context)!;
  return showDialog<void>(
    context: context,
    useRootNavigator: false,
    animationStyle: AppMotion.dialogStyle(context),
    builder: (dialogContext) => PlayerModalBackHandler(
      child: Shortcuts(
        shortcuts: selectKeyShortcuts,
        child: AlertDialog(
          title: Text(locals.switchPlaybackInstance),
          content: Text(reason),
          actions: [
            TextButton(
              autofocus: true,
              onPressed: () => Navigator.of(dialogContext).pop(),
              child: Text(
                  MaterialLocalizations.of(dialogContext).closeButtonLabel),
            ),
          ],
        ),
      ),
    ),
  );
}

/// Capture the current occurrence before a player menu or dialog opens.
PlaybackInstanceMenuAction activePlaybackInstanceMenuAction(
    BuildContext context, PlayerCubit player,
    {bool Function()? isCurrent, AppLocalizations? localizations}) {
  final locals = localizations ?? AppLocalizations.of(context)!;
  final instance = _activeInstance(player, locals);
  final generation = player.playbackInstanceChoiceGeneration;
  final revision = player.playbackOccurrenceRevision;
  final fallbackRevision = PlaybackInstanceFallback.revision.value;
  final queueId = player.state.currentQueueId;

  bool ownerCurrent() =>
      context.mounted &&
      !player.isClosed &&
      !player.state.isClosing &&
      player.playbackOccurrenceRevision == revision &&
      PlaybackInstanceFallback.revision.value == fallbackRevision &&
      player.state.currentQueueId == queueId &&
      isCurrent?.call() != false;

  return (
    label: locals.switchPlaybackInstance,
    detail: instance.reason ??
        (player.state.currentlyPlaying?.watchSource
                    ?.isProvisionalPlaylistOrigin ==
                true
            ? locals.playbackInstanceVerifyHelp
            : instance.current),
    run: () async {
      if (!ownerCurrent() ||
          player.playbackInstanceChoiceGeneration != generation) {
        return;
      }
      final reason = _activeInstance(player, locals).reason;
      if (reason != null) {
        await _showReason(context, reason);
      } else {
        await showPlayerInstancePicker(context,
            player: player, isCurrent: ownerCurrent);
      }
    },
  );
}

/// The occurrence is mounted only after its chosen instance supplies a source.
PlaybackInstanceMenuAction queuedPlaybackInstanceMenuAction(
    BuildContext context, PlayerCubit player, IdedVideo entry,
    {required bool Function() isCurrent}) {
  final locals = AppLocalizations.of(context)!;
  final occurrenceId = playbackQueueId(entry);
  final video = entry is Video ? entry : null;
  final eligible = player.canSelectQueuedPlaybackInstance(occurrenceId);
  final provisional = video?.watchSource?.isProvisionalPlaylistOrigin == true;
  final reason = eligible
      ? null
      : _playsFile(video, offline: video == null)
          ? locals.playbackInstanceLocal
          : _unavailableReason(locals, video);
  final generation = player.playbackInstanceChoiceGeneration;

  bool ownerCurrent() => context.mounted && !player.isClosed && isCurrent();
  bool stillCurrent() =>
      ownerCurrent() &&
      player.playbackInstanceChoiceGeneration == generation &&
      player.canSelectQueuedPlaybackInstance(occurrenceId);

  return (
    label: locals.playOnAnotherInstance,
    detail: reason ?? (provisional ? locals.playbackInstanceVerifyHelp : null),
    run: () async {
      if (!ownerCurrent() ||
          player.playbackInstanceChoiceGeneration != generation) {
        return;
      }
      if (reason != null) {
        await _showReason(context, reason);
        return;
      }
      if (!context.mounted || !stillCurrent()) return;
      var submitted = false;
      try {
        Future<List<Server>> loadChoices() =>
            player.queuedPlaybackInstanceChoices(occurrenceId,
                isCurrent: stillCurrent);
        final pending = provisional
            ? showPlaybackInstanceVerification(context, loadChoices)
            : loadChoices();
        final choices = await pending;
        if (!context.mounted || !stillCurrent()) return;
        if (provisional && choices.isEmpty) {
          showPlaybackInstanceUnavailable(context);
          return;
        }
        final choice = await pickPlaybackInstance(context, choices: choices);
        if (choice == null || !stillCurrent()) return;
        submitted = true;
        await player.selectQueuedPlaybackInstance(occurrenceId, choice,
            expectedGeneration: generation, isCurrent: ownerCurrent);
      } catch (_) {
        if (!context.mounted ||
            !(submitted ? ownerCurrent() : stillCurrent())) {
          return;
        }
        ScaffoldMessenger.maybeOf(context)?.showSnackBar(
            SnackBar(content: Text(locals.playbackInstanceChangeFailed)));
      }
    },
  );
}

/// The Watch details page offers a playback choice before any decoder mounts.
class WatchDetailsInstanceButton extends StatelessWidget {
  final Video video;

  const WatchDetailsInstanceButton({super.key, required this.video});

  @override
  Widget build(BuildContext context) {
    final player = context.watch<PlayerCubit?>();
    if (player == null) return const SizedBox.shrink();
    final details = context.read<VideoCubit?>();
    bool current() =>
        details == null ||
        (!details.isClosed && identical(details.state.video, video));

    final state = player.state;
    final mounted = state.currentlyPlaying;
    final matchesActive = !state.isHidden &&
        !state.isClosing &&
        ((state.offlineCurrentlyPlaying?.videoId == video.videoId) ||
            (mounted?.videoId == video.videoId &&
                mounted?.watchSource == video.watchSource &&
                (!state.isAudio || mounted?.musicMetadata == null)));
    if (matchesActive) {
      return PlaybackInstanceButton(
        key: const ValueKey('watch-details-instance-quick'),
        isCurrent: current,
      );
    }

    final run = playbackInstanceAction(context, video, isCurrent: current);
    final locals = AppLocalizations.of(context)!;
    final reason = _playsFile(video, offline: false)
        ? locals.playbackInstanceLocal
        : _unavailableReason(locals, video);
    return Shortcuts(
      shortcuts: selectKeyShortcuts,
      child: TextButton.icon(
        key: const ValueKey('watch-details-instance-quick'),
        onPressed: run ??
            () async {
              if (current()) await _showReason(context, reason);
            },
        icon: const Icon(Icons.language),
        label: Text(locals.playOnAnotherInstance),
      ),
    );
  }
}

class PlaybackInstanceButton extends StatelessWidget {
  final bool showName;
  final bool compact;
  final FocusNode? focusNode;
  final bool Function()? isCurrent;

  const PlaybackInstanceButton({
    super.key,
    this.showName = true,
    this.compact = false,
    this.focusNode,
    this.isCurrent,
  });

  @override
  Widget build(BuildContext context) {
    final player = context.read<PlayerCubit>();
    context.select((PlayerCubit p) => (
          p,
          p.playbackInstanceChoiceGeneration,
          p.state.currentlyPlaying,
          p.state.offlineCurrentlyPlaying,
          p.state.requestedBackend,
          p.recordingPlaybackFailure?.instance,
          p.openingMusicEntry,
          p.activePodcast,
          p.canChangePlaybackInstance,
        ));
    final locals = AppLocalizations.of(context)!;
    return ValueListenableBuilder<int>(
      valueListenable: PlaybackInstanceFallback.revision,
      builder: (context, revision, _) {
        final instance = _activeInstance(player, locals);
        final menu = activePlaybackInstanceMenuAction(context, player,
            isCurrent: isCurrent);
        if (compact) {
          final tooltip = [
            instance.current ?? menu.label,
            if (instance.reason != null)
              instance.reason!
            else if (instance.current != null)
              menu.label,
          ].join('. ');
          return Shortcuts(
            shortcuts: selectKeyShortcuts,
            child: IconButton(
              tooltip: tooltip,
              focusNode: focusNode,
              onPressed: menu.run,
              icon: Icon(instance.icon),
            ),
          );
        }
        return Shortcuts(
          shortcuts: selectKeyShortcuts,
          child: Tooltip(
            message: instance.reason ?? menu.label,
            child: ConstrainedBox(
              constraints: const BoxConstraints(maxWidth: 280),
              child: TextButton.icon(
                style: TextButton.styleFrom(
                  padding: const EdgeInsets.symmetric(horizontal: 8),
                  iconSize: 18,
                ),
                focusNode: focusNode,
                onPressed: menu.run,
                icon: Icon(instance.icon),
                label: Text(
                  (showName ? instance.current : null) ?? menu.label,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                ),
              ),
            ),
          ),
        );
      },
    );
  }
}

class PlaybackInstanceMenuTile extends StatelessWidget {
  final BuildContext? pickerContext;
  final PlayerCubit? player;
  final bool closeMenu;
  final bool Function()? isCurrent;

  const PlaybackInstanceMenuTile({
    super.key,
    this.pickerContext,
    this.player,
    this.closeMenu = false,
    this.isCurrent,
  });

  @override
  Widget build(BuildContext context) {
    final sourceContext = pickerContext ?? context;
    final player = this.player ?? context.read<PlayerCubit>();
    return BlocBuilder<PlayerCubit, PlayerState>(
      bloc: player,
      builder: (context, state) {
        final item = activePlaybackInstanceMenuAction(sourceContext, player,
            isCurrent: isCurrent, localizations: AppLocalizations.of(context));
        return Shortcuts(
          shortcuts: selectKeyShortcuts,
          child: ListTile(
            leading: const Icon(Icons.language),
            title: Text(item.label),
            subtitle: item.detail == null ? null : Text(item.detail!),
            onTap: () {
              if (closeMenu) Navigator.of(context).pop();
              item.run();
            },
          ),
        );
      },
    );
  }
}
