import 'dart:async';

import 'package:flutter/foundation.dart' show ValueListenable;
import 'package:flutter/material.dart';
import 'package:flutter_bloc/flutter_bloc.dart';

import '../../../l10n/generated/app_localizations.dart';
import '../../../player/models/music_selection_feedback.dart';
import '../../../player/models/playback_recovery.dart';
import '../../../player/states/player.dart';
import '../../../player/views/components/backend_recovery_notice.dart';
import '../../../player/views/components/player_instance_picker.dart';
import '../../../settings/views/components/profile_picker.dart';
import '../../../utils.dart' show wrapPlayerDialog;
import '../../../videos/models/video.dart';
import 'music_alternate_upload_button.dart';
import 'previous_music_queue_action.dart';
import 'music_playback_backup_button.dart';

String musicSelectionStatusLabel(
    AppLocalizations locals, MusicSelectionStatus selection) {
  if (selection.failure case final failure?) {
    return playbackFailureText(locals, failure.reason,
        failure: failure, music: true);
  }
  return selection.failed
      ? locals.musicSelectionFailed(selection.occurrence.title)
      : locals.musicSelectionLoading(selection.occurrence.title);
}

Future<void> Function()? _chooseMusicSelectionInstance(
    BuildContext context, PlayerCubit player, MusicSelectionStatus selection) {
  final video = player.musicSelectionInstanceEntry(selection);
  if (video == null) return null;
  bool current() =>
      identical(video, player.musicSelectionInstanceEntry(selection));

  if (identical(video, player.state.currentlyPlaying)) {
    return activePlaybackInstanceAction(context, player, isCurrent: current);
  }
  final generation = player.playbackInstanceChoiceGeneration;
  return playbackInstanceAction(context, video,
      audio: true,
      isCurrent: current,
      onSelect: (choice) => player.selectMusicSelectionInstance(
          selection, choice,
          expectedGeneration: generation));
}

void showMusicSelectionRecovery(
    BuildContext context, PlayerCubit player, MusicSelectionStatus expected) {
  final locals = AppLocalizations.of(context)!;
  final chooseInstance =
      _chooseMusicSelectionInstance(context, player, expected);
  final showInstances = expected.failed &&
      chooseInstance == null &&
      expected.backup == null &&
      isOnlineMusicPlaybackEntry(expected.occurrence.entry);
  showDialog<void>(
    context: context,
    builder: (context) => wrapPlayerDialog(AlertDialog(
      scrollable: true,
      title: Text(expected.occurrence.title),
      content: Column(mainAxisSize: MainAxisSize.min, children: [
        Text(musicSelectionStatusLabel(locals, expected)),
        const SizedBox(height: 8),
        Wrap(alignment: WrapAlignment.center, children: [
          if (chooseInstance != null)
            TextButton(
              onPressed: () {
                Navigator.of(context).pop();
                unawaited(chooseInstance());
              },
              child: Text(locals.chooseInstance),
            ),
          if (showInstances) const MusicInstanceSettingsButton(),
          if (expected.failure case final failure?) ...[
            RecordingFailureDetailsButton(failure: failure),
            RecordingMediaHostButton(failure: failure),
            ValueListenableBuilder(
              valueListenable: player.musicSelectionFeedback,
              builder: (context, current, _) =>
                  !player.isClosed && identical(current, expected)
                      ? RecordingConnectionActionButton(failure: failure)
                      : const SizedBox.shrink(),
            ),
          ],
          if (expected.backup case final backup?)
            TextButton(
              onPressed: () {
                Navigator.of(context).pop();
                unawaited(player.tryMusicSelectionBackup(expected));
              },
              child: Text(recordingBackupActionLabel(locals, backup)),
            ),
        ]),
      ]),
      actions: [
        TextButton(
          autofocus: true,
          onPressed: () {
            Navigator.of(context).pop();
            unawaited(player.retryMusicSelection(expected));
          },
          child: Text(locals.retry),
        ),
      ],
    )),
  );
}

/// The requested song can change while transport still controls the active song.
class MusicSelectionNotice extends StatelessWidget {
  const MusicSelectionNotice(
      {super.key,
      this.fallback,
      this.autofocus = false,
      this.compact = false,
      this.failuresOnly = false});

  final Widget? fallback;
  final bool autofocus;
  final bool compact;
  final bool failuresOnly;

  @override
  Widget build(BuildContext context) {
    final player = context.select((PlayerCubit? player) => player);
    if (player == null) return fallback ?? const SizedBox.shrink();
    final locals = AppLocalizations.of(context)!;
    return ValueListenableBuilder(
      valueListenable: player.musicSelectionFeedback,
      builder: (context, selection, _) {
        if (selection == null || (failuresOnly && !selection.failed)) {
          return fallback ?? const SizedBox.shrink();
        }
        final label = musicSelectionStatusLabel(locals, selection);
        final failure = selection.failure;
        final backup = selection.backup;
        final chooseInstance = selection.failed
            ? _chooseMusicSelectionInstance(context, player, selection)
            : null;
        final showBackup = !compact &&
            selection.failed &&
            backup == null &&
            player.canConfigureMusicSelectionBackup;
        final showInstances = selection.failed &&
            chooseInstance == null &&
            backup == null &&
            !showBackup &&
            isOnlineMusicPlaybackEntry(selection.occurrence.entry);
        final Widget notice;
        if (selection.failed && failure != null) {
          notice = Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              Semantics(
                  liveRegion: true,
                  child: Text(label, textAlign: TextAlign.center)),
              Wrap(
                alignment: WrapAlignment.center,
                children: [
                  TextButton(
                    autofocus: autofocus,
                    onFocusChange: autofocus ? revealFocusedRetry : null,
                    onPressed: () => player.retryMusicSelection(selection),
                    child: Text(locals.retry),
                  ),
                  if (chooseInstance != null)
                    TextButton(
                      onPressed: chooseInstance,
                      child: Text(locals.chooseInstance),
                    ),
                  if (showInstances)
                    MusicInstanceSettingsButton(compact: compact),
                  if (backup != null)
                    TextButton(
                      onPressed: () =>
                          player.tryMusicSelectionBackup(selection),
                      child: Text(recordingBackupActionLabel(locals, backup)),
                    ),
                  RecordingFailureDetailsButton(failure: failure),
                  RecordingMediaHostButton(failure: failure),
                  RecordingConnectionActionButton(failure: failure),
                  if (showBackup) const MusicPlaybackBackupButton(),
                ],
              ),
            ],
          );
        } else {
          notice = Row(children: [
            if (!selection.failed)
              const ExcludeSemantics(
                child: SizedBox.square(
                    dimension: 18,
                    child: CircularProgressIndicator(strokeWidth: 2)),
              ),
            const SizedBox(width: 8),
            Expanded(
              child: Semantics(
                liveRegion: true,
                child: Text(label,
                    maxLines: compact ? 1 : 3, overflow: TextOverflow.ellipsis),
              ),
            ),
            if (selection.failed)
              IconButton(
                  autofocus: autofocus,
                  tooltip: locals.retry,
                  icon: const Icon(Icons.refresh),
                  onPressed: () => player.retryMusicSelection(selection)),
            if (showInstances) MusicInstanceSettingsButton(compact: compact),
            if (showBackup) const Flexible(child: MusicPlaybackBackupButton()),
          ]);
        }
        return Material(
          color: Theme.of(context).colorScheme.surfaceContainerHigh,
          child: SingleChildScrollView(
            primary: false,
            padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 4),
            child: notice,
          ),
        );
      },
    );
  }
}

/// Shows a failed song selection above both the browsing route and the player.
/// The expanded phone player sits over the Navigator's page Scaffolds, while
/// a TV artist route can sit above the Scaffold that owns its player.
class MusicSelectionFeedback extends StatefulWidget {
  final Widget child;

  const MusicSelectionFeedback(
      {super.key, this.child = const SizedBox.shrink()});

  @override
  State<MusicSelectionFeedback> createState() => _MusicSelectionFeedbackState();
}

class _MusicSelectionFeedbackState extends State<MusicSelectionFeedback> {
  ValueNotifier<int>? _failures;
  ValueListenable<List<Video>>? _choices;
  OverlayEntry? _notice;
  bool _showingChoice = false;
  Timer? _dismiss;

  void _choicesChanged() {
    final player = context.read<PlayerCubit>();
    if (player.hasStagedAlternateMusicUploadChoice &&
        player.alternateMusicUploadChoices.value.isNotEmpty) {
      _show();
    } else if (_showingChoice) {
      _removeNotice();
    }
  }

  void _show() {
    _removeNotice();
    final locals = AppLocalizations.of(context)!;
    final player = context.read<PlayerCubit>();
    final message = locals.musicPlaybackError;
    final choices = player.alternateMusicUploadChoices.value;
    final choose =
        choices.isNotEmpty && player.hasStagedAlternateMusicUploadChoice;
    if (!choose && player.musicSelectionFeedback.value != null) return;
    if (choose || player.canConfigureMusicSelectionBackup) {
      final app = player.settings.appCubit;
      final session = app.state.sessionRevision;
      final profile = app.state.profileId;
      final entry = OverlayEntry(
          builder: (_) => Positioned(
                left: 0,
                right: 0,
                bottom: 0,
                child: SafeArea(
                    top: false,
                    child: Semantics(
                      liveRegion: true,
                      child: MaterialBanner(
                        content: Text(message),
                        actions: [
                          if (choose)
                            TextButton(
                              onPressed: () {
                                _removeNotice();
                                unawaited(showMusicAlternateUploads(
                                    context, player, choices));
                              },
                              child: Text(locals.musicChooseAnotherVersion),
                            )
                          else
                            TextButton(
                              onPressed: () {
                                _removeNotice();
                                if (!app.isClosed &&
                                    app.state.sessionRevision == session &&
                                    app.state.profileId == profile) {
                                  unawaited(showPlaybackBackupSetting(context));
                                }
                              },
                              child: Text(locals.playbackBackupInstance),
                            ),
                          IconButton(
                              onPressed: () {
                                _removeNotice();
                                if (choose &&
                                    !player.isClosed &&
                                    identical(
                                        player
                                            .alternateMusicUploadChoices.value,
                                        choices)) {
                                  player.dismissAlternateMusicUploadChoice();
                                }
                              },
                              icon: const Icon(Icons.close),
                              tooltip: MaterialLocalizations.of(context)
                                  .closeButtonLabel),
                        ],
                      ),
                    )),
              ));
      _notice = entry;
      _showingChoice = choose;
      Overlay.of(context, rootOverlay: true).insert(entry);
      if (!choose && !MediaQuery.accessibleNavigationOf(context)) {
        _dismiss = Timer(const Duration(seconds: 8), _removeNotice);
      }
      return;
    }
    var shown = false;
    late final OverlayEntry entry;
    entry = OverlayEntry(
        builder: (_) => ExcludeFocus(
              child: IgnorePointer(child: ScaffoldMessenger(
                child: Builder(builder: (context) {
                  if (!shown) {
                    shown = true;
                    final messenger = ScaffoldMessenger.of(context);
                    WidgetsBinding.instance.addPostFrameCallback((_) {
                      if (!identical(entry, _notice)) return;
                      messenger
                          .showSnackBar(
                            SnackBar(
                                content: Text(message),
                                behavior: SnackBarBehavior.floating),
                          )
                          .closed
                          .then((_) {
                        if (identical(entry, _notice)) _removeNotice();
                      });
                    });
                  }
                  return const Scaffold(backgroundColor: Colors.transparent);
                }),
              )),
            ));
    _notice = entry;
    Overlay.of(context, rootOverlay: true).insert(entry);
  }

  void _removeNotice() {
    _showingChoice = false;
    _dismiss?.cancel();
    _dismiss = null;
    final entry = _notice;
    _notice = null;
    entry?.remove();
    entry?.dispose();
  }

  @override
  void dispose() {
    _failures?.removeListener(_show);
    _choices?.removeListener(_choicesChanged);
    _removeNotice();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final failures = context
        .select((PlayerCubit player) => player.musicSelectionFailureRevision);
    final choices = context
        .select((PlayerCubit player) => player.alternateMusicUploadChoices);
    if (!identical(failures, _failures)) {
      _failures?.removeListener(_show);
      _removeNotice();
      _failures = failures..addListener(_show);
    }
    if (!identical(choices, _choices)) {
      _choices?.removeListener(_choicesChanged);
      _choices = choices..addListener(_choicesChanged);
    }

    final player = context.read<PlayerCubit>();
    return PreviousMusicQueueAction(
        offers: player.previousMusicQueueOffer,
        restore: player.restorePreviousMusicQueue,
        child: widget.child);
  }
}
