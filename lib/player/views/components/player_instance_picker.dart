import 'package:flutter/material.dart';
import 'package:flutter_bloc/flutter_bloc.dart';

import '../../../app/states/app.dart';
import '../../../globals.dart' show service;
import '../../../l10n/generated/app_localizations.dart';
import '../../../main.dart' show isTv;
import '../../../settings/models/db/server.dart';
import '../../../settings/models/instance_activity_preferences.dart';
import '../../../settings/views/components/saved_account_setting.dart';
import '../../../settings/views/screens/instances.dart';
import '../../../utils.dart' show selectKeyShortcuts;
import '../../../utils/motion.dart';
import '../../../videos/models/video.dart';
import '../../models/playback_instance_fallback.dart';
import '../../states/player.dart';
import 'player_modal_back_handler.dart';

Future<void> showPlayerInstancePicker(BuildContext context,
    {required PlayerCubit player, bool Function()? isCurrent}) async {
  if (!player.canChangePlaybackInstance || isCurrent?.call() == false) return;
  final route = ModalRoute.of(context);
  final generation = player.playbackInstanceChoiceGeneration;
  final occurrence = player.playbackOccurrenceRevision;
  final queueId = player.state.currentQueueId;
  final video = player.state.currentlyPlaying;
  final connection = video?.playbackConnection ?? video?.backendPlayback;
  final current = connection?.server ??
      player.recordingPlaybackFailure?.instance ??
      player.state.requestedBackend?.server;

  bool ownerCurrent() =>
      context.mounted &&
      !player.isClosed &&
      player.playbackOccurrenceRevision == occurrence &&
      player.state.currentQueueId == queueId &&
      isCurrent?.call() != false;

  bool stillCurrent() =>
      ownerCurrent() &&
      route?.isCurrent != false &&
      player.canChangePlaybackInstance &&
      player.playbackInstanceChoiceGeneration == generation;

  if (!stillCurrent()) return;
  var submitted = false;
  try {
    final verifying = video?.watchSource?.isProvisionalPlaylistOrigin == true;
    final pending = verifying
        ? showPlaybackInstanceVerification(
            context, player.playbackInstanceChoices)
        : player.playbackInstanceChoices();
    final choices = await pending;
    if (!context.mounted || !stillCurrent()) return;
    if (verifying && choices.isEmpty) {
      showPlaybackInstanceUnavailable(context);
      return;
    }
    final origin = current ?? choices.firstOrNull;
    final hasAlternative = origin != null &&
        choices.any((choice) =>
            PlaybackInstanceFallback.eligibleBackup(origin, choice));
    var manage = false;
    final choice = await pickPlaybackInstance(context,
        choices: choices,
        current: current,
        onManage: hasAlternative ? null : () => manage = true);
    if (!context.mounted || !stillCurrent()) return;
    if (manage) {
      final activity = connection?.activityRoute?.activity ??
          (player.isMusicAudio
              ? InstanceActivity.music
              : InstanceActivity.video);
      await openInstancesSettings(context,
          television: isTv, activity: choices.length <= 1 ? activity : null);
      return;
    }
    if (choice == null) return;
    submitted = true;
    await player.selectPlaybackInstance(choice, expectedGeneration: generation);
  } catch (_) {
    if (context.mounted && (submitted ? ownerCurrent() : stillCurrent())) {
      _showInstanceChangeFailed(context);
    }
  }
}

Future<void> Function()? activePlaybackInstanceAction(
  BuildContext context,
  PlayerCubit player, {
  bool Function()? isCurrent,
}) {
  if (!player.canChangePlaybackInstance) return null;
  final generation = player.playbackInstanceChoiceGeneration;
  return () async {
    if (!context.mounted ||
        player.isClosed ||
        player.playbackInstanceChoiceGeneration != generation) {
      return;
    }
    await showPlayerInstancePicker(context,
        player: player, isCurrent: isCurrent);
  };
}

/// Capture the target when its menu opens, before a picker can outlive the row.
Future<void> Function()? playbackInstanceAction(
  BuildContext context,
  Video video, {
  bool audio = false,
  bool Function()? isCurrent,
  Future<void> Function(Server)? onSelect,
}) =>
    _playbackInstanceAction(context, video,
        audio: audio, isCurrent: isCurrent, onSelect: onSelect);

typedef PlaylistInstanceSelection = Future<void> Function(Video video,
    Server choice, int expectedGeneration, bool Function() isCurrent);

String? playlistPlaybackInstanceDetail(AppLocalizations locals, Video video) {
  if (video.canRoutePublicly) return null;
  if (video.watchSource?.isProvisionalPlaylistOrigin == true) {
    return locals.playbackInstanceVerifyHelp;
  }
  return video.watchSource != null || video.hasRestrictedDownloadVisibility
      ? locals.playbackInstanceAccountLimited
      : locals.playbackInstanceTemporarilyUnavailable;
}

Future<void> Function()? playlistPlaybackInstanceAction(
  BuildContext context,
  Video video, {
  required bool Function() isCurrent,
  required PlaylistInstanceSelection onSelect,
}) =>
    _playbackInstanceAction(context, video,
        isCurrent: isCurrent, onPlaylistSelect: onSelect);

Future<void> Function()? _playbackInstanceAction(
  BuildContext context,
  Video video, {
  bool audio = false,
  bool Function()? isCurrent,
  Future<void> Function(Server)? onSelect,
  PlaylistInstanceSelection? onPlaylistSelect,
}) {
  final player = context.read<PlayerCubit?>();
  if (player == null ||
      (onPlaylistSelect == null && !player.canPlayVideoOnInstance(video))) {
    return null;
  }
  final generation = player.playbackInstanceChoiceGeneration;
  final app = context.read<AppCubit?>();
  final opened = app?.state;

  bool ownerCurrent() =>
      context.mounted &&
      !player.isClosed &&
      identical(context.read<PlayerCubit?>(), player) &&
      (app == null ||
          (!app.isClosed &&
              !app.state.globalLoading &&
              !app.state.sessionRecoveryRequired &&
              app.state.profileId == opened!.profileId &&
              app.state.sessionRevision == opened.sessionRevision &&
              app.state.server == opened.server)) &&
      isCurrent?.call() != false;

  bool stillCurrent() =>
      ownerCurrent() &&
      player.playbackInstanceChoiceGeneration == generation &&
      (onPlaylistSelect != null || player.canPlayVideoOnInstance(video));

  var running = false;
  return () async {
    if (running || !stillCurrent()) return;
    final route = ModalRoute.of(context);
    bool viewCurrent() => stillCurrent() && route?.isCurrent != false;
    if (!viewCurrent()) return;
    running = true;
    var submitted = false;
    try {
      var entry = video;
      final verifying = entry.watchSource?.isProvisionalPlaylistOrigin == true;
      if (onPlaylistSelect != null && !entry.canRoutePublicly) {
        if (verifying) {
          entry = await showPlaybackInstanceVerification(
              context,
              () => service.verifyPlaylistMemberVisibility(video,
                  isCurrent: viewCurrent));
        }
        if (!context.mounted || !viewCurrent()) return;
        if (!entry.canRoutePublicly) {
          final locals = AppLocalizations.of(context)!;
          _showInstanceMessage(
              context,
              entry.watchSource?.isProvisionalPlaylistOrigin == true
                  ? locals.playbackInstanceTemporarilyUnavailable
                  : playlistPlaybackInstanceDetail(locals, entry)!);
          return;
        }
      }
      if (onPlaylistSelect != null && !player.canPlayVideoOnInstance(entry)) {
        showPlaybackInstanceUnavailable(context);
        return;
      }
      if (!context.mounted || !viewCurrent()) return;
      final pending = verifying && onPlaylistSelect == null
          ? showPlaybackInstanceVerification(
              context, () => player.playbackInstanceChoicesForVideo(entry))
          : player.playbackInstanceChoicesForVideo(entry);
      final choices = await pending;
      if (!context.mounted || !viewCurrent()) return;
      if (verifying && onPlaylistSelect == null && choices.isEmpty) {
        showPlaybackInstanceUnavailable(context);
        return;
      }
      final choice = await pickPlaybackInstance(context, choices: choices);
      if (choice == null || !viewCurrent()) return;
      submitted = true;
      if (onPlaylistSelect != null) {
        await onPlaylistSelect(entry, choice, generation, ownerCurrent);
      } else if (onSelect != null) {
        await onSelect(choice);
      } else {
        await player.playVideoOnInstance(video, choice,
            expectedGeneration: generation,
            audio: audio,
            isCurrent: ownerCurrent);
      }
    } catch (_) {
      if (context.mounted && (submitted ? ownerCurrent() : viewCurrent())) {
        _showInstanceChangeFailed(context);
      }
    } finally {
      running = false;
    }
  };
}

void _showInstanceChangeFailed(BuildContext context) => _showInstanceMessage(
    context, AppLocalizations.of(context)!.playbackInstanceChangeFailed);

void showPlaybackInstanceUnavailable(BuildContext context) =>
    _showInstanceMessage(context,
        AppLocalizations.of(context)!.playbackInstanceTemporarilyUnavailable);

Future<T> showPlaybackInstanceVerification<T>(
    BuildContext context, Future<T> Function() verify) {
  _showInstanceMessage(
      context, AppLocalizations.of(context)!.playbackInstanceVerifying,
      duration: const Duration(seconds: 2));
  return verify();
}

void _showInstanceMessage(BuildContext context, String message,
    {Duration duration = const Duration(seconds: 4)}) {
  ScaffoldMessenger.maybeOf(context)?.showSnackBar(SnackBar(
    content: Text(message),
    duration: duration,
  ));
}

Future<Server?> pickPlaybackInstance(
  BuildContext context, {
  required List<Server> choices,
  Server? current,
  VoidCallback? onManage,
}) =>
    showDialog<Server>(
      context: context,
      useRootNavigator: false,
      animationStyle: AppMotion.dialogStyle(context),
      builder: (dialogContext) {
        final locals = AppLocalizations.of(dialogContext)!;
        final currentIndex = choices.indexWhere((choice) =>
            choice.accountId == current?.accountId &&
            choice.profileId == current?.profileId &&
            choice.url == current?.url);
        return PlayerModalBackHandler(
          child: Shortcuts(
            shortcuts: selectKeyShortcuts,
            child: AlertDialog(
              scrollable: true,
              title: Text(locals.chooseInstance),
              content: SizedBox(
                width: 420,
                child: Column(
                  mainAxisSize: MainAxisSize.min,
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [
                    Text(choices.isEmpty
                        ? locals.playbackNoSavedInstances
                        : locals.playbackChooseInstanceHelp),
                    if (choices.isNotEmpty) const SizedBox(height: 12),
                    for (final (index, choice) in choices.indexed)
                      Builder(
                        builder: (tileContext) => ListTile(
                          key: ValueKey(('playback-instance-choice', index)),
                          autofocus:
                              index == (currentIndex < 0 ? 0 : currentIndex),
                          selected: index == currentIndex,
                          leading: ExcludeSemantics(
                            child: Icon(index == currentIndex
                                ? Icons.check
                                : Icons.dns_outlined),
                          ),
                          title: Text(savedAccountLabel(choice, locals)),
                          onFocusChange: (focused) {
                            if (!focused) return;
                            WidgetsBinding.instance.addPostFrameCallback((_) {
                              if (!tileContext.mounted) return;
                              Scrollable.ensureVisible(tileContext,
                                  alignmentPolicy: ScrollPositionAlignmentPolicy
                                      .keepVisibleAtEnd);
                            });
                          },
                          onTap: () => Navigator.of(dialogContext).pop(choice),
                        ),
                      ),
                  ],
                ),
              ),
              actions: [
                if (onManage != null)
                  TextButton(
                    onPressed: () {
                      onManage();
                      Navigator.of(dialogContext).pop();
                    },
                    child: Text(locals.instances),
                  ),
                TextButton(
                    autofocus: choices.isEmpty,
                    onPressed: () => Navigator.of(dialogContext).pop(),
                    child: Text(locals.cancel)),
              ],
            ),
          ),
        );
      },
    );
