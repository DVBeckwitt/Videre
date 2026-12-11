import 'package:flutter/material.dart';
import 'package:flutter_bloc/flutter_bloc.dart';

import '../../../app/states/app.dart';
import '../../../l10n/generated/app_localizations.dart';
import '../../../settings/models/db/server.dart';
import '../../../settings/views/components/saved_account_setting.dart';
import '../../../utils.dart' show selectKeys;
import '../../../utils/motion.dart';
import '../../../videos/models/video.dart';
import '../../states/player.dart';
import 'player_modal_back_handler.dart';

Future<void> showPlayerInstancePicker(BuildContext context,
    {required PlayerCubit player, bool Function()? isCurrent}) async {
  if (!player.canChangePlaybackInstance || isCurrent?.call() == false) return;
  final generation = player.playbackInstanceChoiceGeneration;
  final occurrence = player.playbackOccurrenceRevision;
  final queueId = player.state.currentQueueId;
  final video = player.state.currentlyPlaying;
  final current = player.recordingPlaybackFailure?.instance ??
      video?.playbackConnection?.server ??
      player.state.requestedBackend?.server;

  bool ownerCurrent() =>
      context.mounted &&
      !player.isClosed &&
      player.playbackOccurrenceRevision == occurrence &&
      player.state.currentQueueId == queueId &&
      isCurrent?.call() != false;

  bool stillCurrent() =>
      ownerCurrent() &&
      player.canChangePlaybackInstance &&
      player.playbackInstanceChoiceGeneration == generation;

  var submitted = false;
  try {
    final choices = await player.playbackInstanceChoices();
    if (!context.mounted || !stillCurrent()) return;
    final choice =
        await pickPlaybackInstance(context, choices: choices, current: current);
    if (choice == null || !stillCurrent()) return;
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
}) {
  final player = context.read<PlayerCubit?>();
  if (player == null || !player.canPlayVideoOnInstance(video)) return null;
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
      player.canPlayVideoOnInstance(video);

  return () async {
    if (!stillCurrent()) return;
    var submitted = false;
    try {
      final choices = await player.playbackInstanceChoicesForVideo(video);
      if (!context.mounted || !stillCurrent()) return;
      final choice = await pickPlaybackInstance(context, choices: choices);
      if (choice == null || !stillCurrent()) return;
      submitted = true;
      if (onSelect != null) {
        await onSelect(choice);
      } else {
        await player.playVideoOnInstance(video, choice,
            expectedGeneration: generation,
            audio: audio,
            isCurrent: ownerCurrent);
      }
    } catch (_) {
      if (context.mounted && (submitted ? ownerCurrent() : stillCurrent())) {
        _showInstanceChangeFailed(context);
      }
    }
  };
}

void _showInstanceChangeFailed(BuildContext context) {
  ScaffoldMessenger.maybeOf(context)?.showSnackBar(SnackBar(
    content: Text(AppLocalizations.of(context)!.playbackInstanceChangeFailed),
  ));
}

Future<Server?> pickPlaybackInstance(
  BuildContext context, {
  required List<Server> choices,
  Server? current,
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
            shortcuts: {
              for (final key in selectKeys)
                SingleActivator(key): const ActivateIntent(),
            },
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
