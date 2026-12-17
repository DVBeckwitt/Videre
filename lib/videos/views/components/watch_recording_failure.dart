import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_bloc/flutter_bloc.dart';

import '../../../app/states/app.dart';
import '../../../l10n/generated/app_localizations.dart';
import '../../../player/models/playback_recovery.dart';
import '../../../player/models/recording_playback_failure.dart';
import '../../../player/views/components/backend_recovery_notice.dart';
import '../../../player/views/components/player_instance_picker.dart';
import '../../../settings/models/errors/invidious_service_error.dart';
import '../../../settings/models/instance_activity_preferences.dart';
import '../../../settings/views/screens/add_server.dart';
import '../../states/video.dart';

class WatchRecordingFailureView extends StatefulWidget {
  final VideoCubit cubit;
  final VideoState state;
  final bool autofocus;

  const WatchRecordingFailureView({
    super.key,
    required this.cubit,
    required this.state,
    this.autofocus = false,
  });

  @override
  State<WatchRecordingFailureView> createState() =>
      _WatchRecordingFailureViewState();
}

class _WatchRecordingFailureViewState extends State<WatchRecordingFailureView> {
  Timer? _retryTimer;

  void _refreshRetry() => setState(() {});

  @override
  void initState() {
    super.initState();
    InstanceActivityPreferences.revision.addListener(_refreshRetry);
  }

  @override
  void dispose() {
    InstanceActivityPreferences.revision.removeListener(_refreshRetry);
    _retryTimer?.cancel();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final locals = AppLocalizations.of(context)!;
    final cubit = widget.cubit;
    final autofocus = widget.autofocus;
    final current = context.select((AppCubit? app) => app?.state.server);
    final failure = widget.state.recordingFailure;
    final retryDelay = failure == null ||
            (failure.retryAt == null &&
                !cubit.canChoosePlaybackInstance(failure))
        ? null
        : cubit.recordingRetryDelay(failure, current);
    _retryTimer?.cancel();
    final retryAvailable = retryDelay == null;
    if (retryDelay != null) _retryTimer = Timer(retryDelay, _refreshRetry);

    Future<void> chooseInstance(WatchRecordingFailure failure) async {
      try {
        final choices = await cubit.playbackInstanceChoices(failure);
        if (!context.mounted || !cubit.canChoosePlaybackInstance(failure))
          return;
        final choice = await pickPlaybackInstance(context,
            choices: choices, current: failure.instance);
        if (!context.mounted ||
            choice == null ||
            !cubit.canChoosePlaybackInstance(failure)) {
          return;
        }
        await cubit.selectPlaybackInstance(choice, failure);
      } catch (_) {
        if (!context.mounted || !cubit.canChoosePlaybackInstance(failure))
          return;
        ScaffoldMessenger.maybeOf(context)?.showSnackBar(
            SnackBar(content: Text(locals.playbackInstanceChangeFailed)));
      }
    }

    final backup = failure?.backup;
    final cause = failure?.cause;
    final receipt = cause == null
        ? null
        : RecordingPlaybackFailure(
            error: cause,
            instance: failure?.instance,
            stage: RecordingFailureStage.metadata);
    final showConnectionHelp = cause == null ||
        !(isUnexplainedRecordingNotFound(cause) ||
            isPrivateRecordingPlaceholder(cause) ||
            (cause is InvidiousServiceError &&
                (cause.isUnavailableRecording || cause.isRateLimited)));
    final connectionHelp = showConnectionHelp
        ? TextButton.icon(
            onPressed: () => AddServerScreen.showConnectionHelp(context,
                failedInstance: failure?.instance),
            icon: const Icon(Icons.wifi_find),
            label: Text(locals.connectionHelp),
          )
        : null;
    return SingleChildScrollView(
      padding: const EdgeInsets.all(16),
      child: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          Semantics(
            liveRegion: true,
            child: Text(
              receipt == null
                  ? locals.couldntLoadVideo
                  : playbackFailureText(locals, null, failure: receipt),
              textAlign: TextAlign.center,
            ),
          ),
          Wrap(
            alignment: WrapAlignment.center,
            children: [
              TextButton.icon(
                autofocus: autofocus && retryAvailable,
                onPressed: retryAvailable ? cubit.onReady : null,
                icon: const Icon(Icons.refresh),
                label: Text(locals.retry),
              ),
              if (backup != null)
                TextButton.icon(
                  onPressed: cubit.tryRecordingBackup,
                  icon: const Icon(Icons.dns_outlined),
                  label: Text(recordingBackupActionLabel(locals, backup)),
                ),
              if (failure != null && cubit.canChoosePlaybackInstance(failure))
                TextButton.icon(
                  onPressed: () => chooseInstance(failure),
                  icon: const Icon(Icons.dns_outlined),
                  label: Text(locals.chooseInstance),
                ),
              if (receipt != null) ...[
                RecordingFailureDetailsButton(
                    failure: receipt, autofocus: autofocus && !retryAvailable),
                RecordingConnectionActionButton(
                    failure: receipt,
                    fallback: connectionHelp ?? const SizedBox.shrink()),
              ] else if (connectionHelp != null)
                connectionHelp,
            ],
          ),
        ],
      ),
    );
  }
}
