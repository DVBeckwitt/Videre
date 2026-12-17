import 'package:flutter/material.dart';

import '../../../globals.dart' show db;
import '../../../l10n/generated/app_localizations.dart';
import '../../../network/http_request_cancellation.dart';
import '../../../player/views/components/player_modal_back_handler.dart';
import '../../../utils.dart' show selectKeys;
import '../../../utils/motion.dart';
import '../../models/instance_activity_preferences.dart';
import '../../services/backup_playback_probe.dart';
import 'saved_account_setting.dart' show savedAccountLabel;

class TestAllBackups extends StatelessWidget {
  const TestAllBackups(
      {super.key, required this.activity, required this.enabled});

  final InstanceActivity activity;
  final bool enabled;

  @override
  Widget build(BuildContext context) {
    final locals = AppLocalizations.of(context)!;
    final database = db;
    final profile = database.profileId;
    return ListTile(
        enabled: enabled,
        leading: const Icon(Icons.network_check),
        title: Text(locals.instancesTestBackups),
        subtitle: Text(enabled
            ? locals.instancesTestBackupsHelp
            : locals.instancesTestBackupsSave),
        onTap: !enabled
            ? null
            : () => showDialog<void>(
                context: context,
                useRootNavigator: false,
                animationStyle: AppMotion.dialogStyle(context),
                builder: (_) => _BackupDialog(
                    activity: activity,
                    currentProfile: () =>
                        context.mounted &&
                        identical(db, database) &&
                        database.profileId == profile)));
  }
}

class _BackupDialog extends StatefulWidget {
  const _BackupDialog({required this.activity, required this.currentProfile});
  final InstanceActivity activity;
  final bool Function() currentProfile;
  @override
  State<_BackupDialog> createState() => _BackupDialogState();
}

class _BackupDialogState extends State<_BackupDialog> {
  final _cancellation = HttpRequestCancellation();
  final _rows = <({String label, BackupProbeResult? result})>[];
  bool _done = false;
  bool _changed = false;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted) _run();
    });
  }

  @override
  void dispose() {
    _cancellation.cancel();
    super.dispose();
  }

  Future<void> _run() async {
    final route = ModalRoute.of(context)!;
    final locals = AppLocalizations.of(context)!;
    try {
      await testPlaybackBackups(widget.activity,
          cancellation: _cancellation,
          isCurrent: () =>
              mounted && route.isCurrent && widget.currentProfile(),
          onProgress: (account, result) {
            setState(() {
              if (result != null) _rows.removeLast();
              _rows.add(
                  (label: savedAccountLabel(account, locals), result: result));
            });
          });
    } catch (_) {
      _changed = true;
      _rows.clear();
    } finally {
      if (mounted) setState(() => _done = true);
    }
  }

  void _close() {
    _cancellation.cancel();
    Navigator.of(context).pop();
  }

  String _status(AppLocalizations locals, BackupProbeResult? result) {
    if (result == null) return locals.testingConnection;
    final text = switch (result.outcome) {
      BackupProbeOutcome.decoded => locals.instancesTestBackupsAudio,
      BackupProbeOutcome.inconclusive =>
        locals.instancesTestBackupsInconclusive,
      BackupProbeOutcome.audioFailed => locals.instancesTestBackupsAudioFailed,
      BackupProbeOutcome.metadataFailed =>
        locals.instancesTestBackupsMetadataFailed,
      BackupProbeOutcome.missing => locals.instancesTestBackupsMissing,
      BackupProbeOutcome.cooldown => locals.instancesTestBackupsCooldown,
      BackupProbeOutcome.access => locals.instancesTestBackupsAccess,
      BackupProbeOutcome.timeout => locals.instancesTestBackupsTimeout,
    };
    return result.outcome == BackupProbeOutcome.cooldown
        ? text
        : locals.instancesTestBackupsElapsed(
            text, result.elapsed.inMilliseconds);
  }

  @override
  Widget build(BuildContext context) {
    final locals = AppLocalizations.of(context)!;
    final material = MaterialLocalizations.of(context);
    return PlayerModalBackHandler(
        onBack: _close,
        child: Shortcuts(
            shortcuts: {
              for (final key in selectKeys)
                SingleActivator(key): const ActivateIntent(),
            },
            child: AlertDialog(
              scrollable: true,
              title: Text(locals.instancesTestBackups),
              content: Column(
                  mainAxisSize: MainAxisSize.min,
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(locals.instancesTestBackupsHelp),
                    if (!_done && _rows.isEmpty) Text(locals.testingConnection),
                    if (_done && _rows.isEmpty)
                      Text(_changed
                          ? locals.instancesTestBackupsChanged
                          : locals.instancesTestBackupsEmpty),
                    for (final row in _rows)
                      Padding(
                        padding: const EdgeInsets.only(top: 16),
                        child: Semantics(
                            liveRegion: true,
                            child: Column(
                                crossAxisAlignment: CrossAxisAlignment.start,
                                children: [
                                  Text(row.label,
                                      style: Theme.of(context)
                                          .textTheme
                                          .titleSmall),
                                  Text(_status(locals, row.result)),
                                ])),
                      )
                  ]),
              actions: [
                TextButton(
                    autofocus: true,
                    onPressed: _close,
                    child: Text(_done
                        ? material.closeButtonLabel
                        : material.cancelButtonLabel))
              ],
            )));
  }
}
