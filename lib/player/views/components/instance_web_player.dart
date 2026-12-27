import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_bloc/flutter_bloc.dart';

import '../../../app/states/app.dart';
import '../../../globals.dart' show db, service;
import '../../../l10n/generated/app_localizations.dart';
import '../../../network/network_proxy.dart';
import '../../../network/tor_browser.dart';
import '../../../settings/states/add_server.dart';
import '../../../utils.dart' show wrapPlayerDialog;
import '../../../utils/motion.dart';
import '../../../utils/views/components/external_link.dart';
import '../../models/playback_recovery.dart';
import '../../models/recording_playback_failure.dart';

class InstanceWebPlayerButton extends StatelessWidget {
  static const _channel = OptionalMethodChannel('videre/instance_player');
  static final _publicId = RegExp(r'^[a-zA-Z0-9_-]{11}$');
  final RecordingPlaybackFailure failure;

  const InstanceWebPlayerButton({super.key, required this.failure});

  @override
  Widget build(BuildContext context) {
    final account = failure.instance;
    final id = failure.webPlayerVideoId;
    if (kIsWeb ||
        defaultTargetPlatform != TargetPlatform.android ||
        account == null ||
        id == null ||
        !_publicId.hasMatch(id) ||
        failure.stage == RecordingFailureStage.metadata) {
      return const SizedBox.shrink();
    }
    final server = AddServerCubit.normalizeUrl(account.url);
    if (server == null ||
        !server.startsWith('https://') ||
        TorBrowser.isOnionAddress(Uri.parse(server))) {
      return const SizedBox.shrink();
    }
    final proxy = NetworkProxy.instance;
    final revision = proxy.revision;
    final database = db;
    final session = context.read<AppCubit?>();
    final opened = session?.state.sessionRevision;
    bool current() =>
        context.mounted &&
        proxy.directConnectionReady &&
        proxy.revision == revision &&
        identical(db, database) &&
        database.profileId == account.profileId &&
        database.getAccount(account.accountId)?.url == account.url &&
        (session == null ||
            (!session.isClosed &&
                !session.state.globalLoading &&
                !session.state.sessionRecoveryRequired &&
                session.state.sessionRevision == opened)) &&
        service.recordingRetryCooldown(account) == null;
    if (!current()) return const SizedBox.shrink();
    final audio = failure.stage == RecordingFailureStage.audio;
    final uri = Uri.parse(
        '$server/watch?v=$id&quality=sabr&local=true${audio ? '&listen=1' : ''}');
    final locals = AppLocalizations.of(context)!;
    return TextButton.icon(
      icon: const Icon(Icons.open_in_browser),
      label: Text(locals.instanceWebPlayer),
      onPressed: () async {
        final route = ModalRoute.of(context);
        if (!current() || route?.isCurrent == false) return;
        final accepted = await showDialog<bool>(
          context: context,
          useRootNavigator: false,
          animationStyle: AppMotion.dialogStyle(context),
          builder: (dialog) => wrapPlayerDialog(AlertDialog(
            scrollable: true,
            title: Text(locals.openInBrowser),
            content: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(locals.instanceWebPlayerWarning),
                const SizedBox(height: 12),
                Text(uri.toString(), textDirection: TextDirection.ltr),
              ],
            ),
            actions: [
              TextButton(
                  autofocus: true,
                  onPressed: () => Navigator.of(dialog).pop(),
                  child: Text(locals.cancel)),
              TextButton(
                  onPressed: () => Navigator.of(dialog).pop(true),
                  child: Text(locals.instanceWebPlayerOnce)),
            ],
          )),
        );
        if (accepted != true || !current() || route?.isCurrent == false) return;
        try {
          if (await _channel.invokeMethod<bool>(
                  'open', {'server': server, 'videoId': id, 'audio': audio}) ==
              true) {
            return;
          }
        } on PlatformException {
          // Devices without a compatible browser can still show the link.
        }
        if (!context.mounted || !current() || route?.isCurrent == false) return;
        await openExternalLink(context, uri,
            isCurrent: current,
            dialogWrapper: wrapPlayerDialog,
            help:
                '${locals.instanceWebPlayerUnavailable} ${locals.instanceBrowserHelp}');
      },
    );
  }
}
