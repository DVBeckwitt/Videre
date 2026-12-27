import 'package:flutter/material.dart';
import 'package:auto_route/auto_route.dart';

import '../../../globals.dart';
import '../../../l10n/generated/app_localizations.dart';
import '../../../main.dart' show isTv;
import '../../../network/nerdvpn_access.dart';
import '../../../router.dart';
import '../../../settings/models/db/server.dart';
import '../../../settings/views/screens/add_server.dart';
import '../../../settings/views/screens/network_proxy.dart';
import '../../../utils.dart' show wrapPlayerDialog;
import '../../models/backend_recovery.dart';
import '../../models/media_event.dart';
import '../../models/playback_recovery.dart';
import '../../models/recording_playback_failure.dart';
import 'backend_retry_notice.dart';
import 'instance_web_player.dart';

void revealFocusedRetry(bool focused) {
  if (!focused) return;
  final button = FocusManager.instance.primaryFocus?.context;
  if (button != null && button.mounted) {
    Scrollable.ensureVisible(button,
        alignmentPolicy: ScrollPositionAlignmentPolicy.keepVisibleAtEnd);
  }
}

String backendRecoveryFailureText(
        AppLocalizations locals, BackendRecovery recovery) =>
    recovery.alternativeIndex > 0
        ? locals.backendRecoveryFailedAfter(recovery.alternativeIndex)
        : locals.backendRecoveryFailed;

String playbackFailureText(
    AppLocalizations locals, PlaybackFailureReason? reason,
    {BackendRecovery? recovery,
    RecordingPlaybackFailure? failure,
    bool music = false}) {
  if (reason == PlaybackFailureReason.networkOffline) {
    return locals.playbackNetworkOffline;
  }
  if (reason == PlaybackFailureReason.nadekoMediaRefused &&
      failure?.stage != RecordingFailureStage.metadata) {
    return locals.playbackNadekoMediaRefusal;
  }
  if (reason == PlaybackFailureReason.separateMediaHost &&
      failure?.stage != RecordingFailureStage.metadata) {
    return locals.playbackSeparateMediaHost;
  }
  if (failure != null) {
    final message = getRecordingFailureMessage(locals, failure.error,
        instance: playbackInstanceLabel(locals, failure.instance),
        stage: failure.stage);
    return failure.showsNadekoAdvice
        ? '$message\n\n${locals.playbackNadekoContext}'
        : message;
  }
  if (recovery != null) return backendRecoveryFailureText(locals, recovery);
  return music ? locals.musicPlaybackError : locals.couldntLoadVideo;
}

List<Widget> recordingFailureActions(RecordingPlaybackFailure failure) => [
      RecordingFailureDetailsButton(failure: failure),
      RecordingMediaHostButton(failure: failure),
      RecordingConnectionActionButton(failure: failure),
    ];

class RecordingFailureDetailsButton extends StatelessWidget {
  final RecordingPlaybackFailure failure;
  final bool compact;
  final bool autofocus;

  const RecordingFailureDetailsButton(
      {super.key,
      required this.failure,
      this.compact = false,
      this.autofocus = false});

  @override
  Widget build(BuildContext context) {
    final locals = AppLocalizations.of(context)!;
    void showDetails() {
      showDialog<void>(
        context: context,
        builder: (context) => wrapPlayerDialog(AlertDialog(
          scrollable: true,
          title: Text(locals.playbackFailureDetails),
          content: Text(
              recordingFailureDetails(locals, failure.error, failure.stage)),
          actions: [
            TextButton(
                autofocus: true,
                onPressed: () => Navigator.of(context).pop(),
                child:
                    Text(MaterialLocalizations.of(context).closeButtonLabel)),
          ],
        )),
      );
    }

    return compact
        ? IconButton(
            tooltip: locals.playbackFailureDetails,
            onPressed: showDetails,
            icon: const Icon(Icons.info_outline))
        : TextButton(
            autofocus: autofocus,
            onPressed: showDetails,
            child: Text(locals.playbackFailureDetails));
  }
}

class RecordingConnectionHelpButton extends StatelessWidget {
  final RecordingPlaybackFailure? failure;
  final Server? fallback;

  const RecordingConnectionHelpButton({super.key, this.failure, this.fallback});

  @override
  Widget build(BuildContext context) => TextButton.icon(
        onPressed: () => AddServerScreen.showConnectionHelp(context,
            failedInstance: failure?.instance ?? fallback,
            videoId:
                failure?.instance == null ? null : failure?.webPlayerVideoId),
        icon: const Icon(Icons.wifi_find),
        label: Text(AppLocalizations.of(context)!.connectionHelp),
      );
}

class RecordingMediaHostButton extends StatelessWidget {
  final RecordingPlaybackFailure failure;

  const RecordingMediaHostButton({super.key, required this.failure});

  @override
  Widget build(BuildContext context) {
    if (failure.reason != PlaybackFailureReason.separateMediaHost ||
        failure.stage == RecordingFailureStage.metadata) {
      return const SizedBox.shrink();
    }
    final locals = AppLocalizations.of(context)!;
    return _recordingAccountAction(
        context, failure.instance, locals.mediaCompanionHosts,
        showMediaHostsFirst: true);
  }
}

class RecordingConnectionActionButton extends StatelessWidget {
  final RecordingPlaybackFailure failure;
  final Widget fallback;

  const RecordingConnectionActionButton(
      {super.key,
      required this.failure,
      this.fallback = const SizedBox.shrink()});

  @override
  Widget build(BuildContext context) {
    final locals = AppLocalizations.of(context)!;
    if (failure.error case NerdVpnAccessRequired(state: 'proxyRequired')) {
      return TextButton(
        onPressed: () => Navigator.of(context).push<void>(MaterialPageRoute(
            builder: (_) => const NetworkProxySettingsScreen())),
        child: Text(locals.networkProxy),
      );
    }
    if (recordingRequiresSignIn(failure.error, failure.stage)) {
      return _recordingAccountAction(context, failure.instance, locals.logIn,
          fallback: fallback);
    }
    if (failure.webPlayerVideoId == null) return fallback;
    return InstanceWebPlayerButton(key: ObjectKey(failure), failure: failure);
  }
}

Widget _recordingAccountAction(
    BuildContext context, Server? route, String label,
    {Widget fallback = const SizedBox.shrink(),
    bool showMediaHostsFirst = false}) {
  final router = StackRouterScope.of(context)?.controller;
  if (route == null || router == null || route.profileId != db.profileId) {
    return fallback;
  }
  return TextButton(
    onPressed: () {
      if (route.profileId != db.profileId) return;
      final account = db.getAccount(route.accountId);
      if (account == null ||
          account.profileId != route.profileId ||
          account.url != route.url) return;
      if (isTv) {
        router.push(TvManageSingleServerRoute(
            server: account, showMediaHostsFirst: showMediaHostsFirst));
      } else {
        router.push(ManageSingleServerRoute(
            server: account, showMediaHostsFirst: showMediaHostsFirst));
      }
    },
    child: Text(label),
  );
}

class BackendRecoveryNotice extends StatelessWidget {
  final BackendRecovery recovery;
  final bool compact;

  const BackendRecoveryNotice(
      {super.key, required this.recovery, this.compact = false});

  @override
  Widget build(BuildContext context) {
    final locals = AppLocalizations.of(context)!;
    if (recovery.phase == BackendRecoveryPhase.trying) {
      return BackendRetryNotice(
          backendName:
              recovery.label.isEmpty ? locals.backendDefault : recovery.label,
          alternativeIndex: recovery.alternativeIndex,
          alternativeLimit: recovery.request.backendRetryLimit,
          compact: compact);
    }
    final ready = recovery.phase == BackendRecoveryPhase.ready;
    final succeeded = recovery.phase == BackendRecoveryPhase.succeeded;
    return IgnorePointer(
      child: Center(
        child: Padding(
          padding: const EdgeInsets.all(8),
          child: Semantics(
            liveRegion: true,
            child: Container(
              constraints: const BoxConstraints(maxWidth: 400),
              padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 8),
              decoration: BoxDecoration(
                color: Colors.black.withValues(alpha: 0.85),
                borderRadius: BorderRadius.circular(12),
              ),
              child: Row(
                mainAxisSize: MainAxisSize.min,
                children: [
                  Icon(
                      ready
                          ? Icons.pause_circle_outline
                          : succeeded
                              ? Icons.check_circle_outline
                              : Icons.error_outline,
                      color: Colors.white,
                      size: 20),
                  const SizedBox(width: 8),
                  Flexible(
                    child: Text(
                      ready
                          ? locals.backendReadyPaused
                          : succeeded
                              ? locals.backendPlaybackResumed
                              : backendRecoveryFailureText(locals, recovery),
                      maxLines: compact ? 1 : null,
                      overflow:
                          compact ? TextOverflow.ellipsis : TextOverflow.clip,
                      textAlign: TextAlign.center,
                      style: Theme.of(context)
                          .textTheme
                          .bodyMedium
                          ?.copyWith(color: Colors.white),
                    ),
                  ),
                ],
              ),
            ),
          ),
        ),
      ),
    );
  }
}
