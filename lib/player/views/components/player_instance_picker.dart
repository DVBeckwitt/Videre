import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import '../../../l10n/generated/app_localizations.dart';
import '../../../settings/models/db/server.dart';
import '../../../settings/views/components/saved_account_setting.dart';
import '../../../utils.dart' show selectKeys;
import '../../../utils/motion.dart';
import '../../states/player.dart';
import 'player_modal_back_handler.dart';

Future<void> showPlayerInstancePicker(BuildContext context,
    {required PlayerCubit player}) async {
  if (!player.canChangePlaybackInstance) return;
  final generation = player.playbackInstanceChoiceGeneration;
  final video = player.state.currentlyPlaying;
  final current = player.recordingPlaybackFailure?.instance ??
      video?.playbackConnection?.server ??
      player.state.requestedBackend?.server;

  bool isCurrent() =>
      context.mounted &&
      !player.isClosed &&
      player.canChangePlaybackInstance &&
      player.playbackInstanceChoiceGeneration == generation;

  try {
    final choices = await player.playbackInstanceChoices();
    if (!isCurrent()) return;
    final choice =
        await pickPlaybackInstance(context, choices: choices, current: current);
    if (choice == null || !isCurrent()) return;
    await player.selectPlaybackInstance(choice, expectedGeneration: generation);
  } catch (_) {
    if (!isCurrent()) return;
    ScaffoldMessenger.maybeOf(context)?.showSnackBar(SnackBar(
      content: Text(AppLocalizations.of(context)!.playbackInstanceChangeFailed),
    ));
  }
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
