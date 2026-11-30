import 'package:flutter/material.dart';

import '../../../globals.dart';
import '../../../l10n/generated/app_localizations.dart';
import '../../../network/media_companion.dart';
import '../../../utils/interfaces/db.dart';
import '../../models/db/server.dart';
import '../../services/media_companion_downloads.dart';
import '../tv/screens/settings.dart' as tv;
import 'server_account_dialogs.dart';

class MediaCompanionDownloadTile extends StatefulWidget {
  final Server server;
  final bool television;

  const MediaCompanionDownloadTile(this.server,
      {super.key, this.television = false});

  @override
  State<MediaCompanionDownloadTile> createState() =>
      _MediaCompanionDownloadTileState();
}

class _MediaCompanionDownloadTileState
    extends State<MediaCompanionDownloadTile> {
  late IDbClient database;
  late IDbClient owner;
  Stream<bool>? settingChanges;

  bool hasHosts(Server server) =>
      trustedMediaCompanionOrigins(server).isNotEmpty;

  void bindSetting() {
    database = db;
    owner = database.forProfile(widget.server.profileId);
    settingChanges = hasHosts(widget.server)
        ? watchMediaCompanionDownloads(owner, widget.server)
        : null;
  }

  @override
  void initState() {
    super.initState();
    bindSetting();
  }

  @override
  void didUpdateWidget(MediaCompanionDownloadTile oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (!identical(database, db) ||
        oldWidget.server.profileId != widget.server.profileId ||
        mediaCompanionInstanceAddress(oldWidget.server) !=
            mediaCompanionInstanceAddress(widget.server) ||
        hasHosts(oldWidget.server) != hasHosts(widget.server)) {
      bindSetting();
    }
  }

  @override
  Widget build(BuildContext context) {
    final server = widget.server;
    final television = widget.television;
    final saved = mediaCompanionDownloadsEnabled(owner, server);
    final strings = AppLocalizations.of(context)!;
    final manualSwitch = StreamBuilder<bool>(
      key: ObjectKey(settingChanges),
      stream: settingChanges,
      initialData: saved,
      builder: (context, setting) {
        final enabled = settingChanges == null ? saved : setting.data ?? saved;
        final canChange = enabled || hasHosts(server);
        void change(bool value) => runServerAccountAction(context, () async {
              await setMediaCompanionDownloads(owner, server, enabled: value);
              if (mounted && settingChanges == null) setState(() {});
            }, television: television);
        if (television) {
          return tv.SettingsTile(
            title: strings.mediaCompanionDownloads,
            description: strings.mediaCompanionDownloadsHelp,
            enabled: canChange,
            onSelected: canChange ? (_) => change(!enabled) : null,
            trailing: ExcludeFocus(
                child: Switch(
                    value: enabled, onChanged: canChange ? change : null)),
          );
        }
        return SwitchListTile(
          title: Text(strings.mediaCompanionDownloads),
          subtitle: Text(strings.mediaCompanionDownloadsHelp),
          value: enabled,
          onChanged: canChange ? change : null,
        );
      },
    );
    return ListenableBuilder(
      listenable: mediaCompanionDownloadOriginChanges,
      child: manualSwitch,
      builder: (context, child) {
        final origins = rememberedMediaCompanionDownloadOrigins(owner, server);
        void forget(String origin) => runServerAccountAction(context,
            () => forgetMediaCompanionDownloadOrigin(owner, server, origin),
            television: television);
        return Column(mainAxisSize: MainAxisSize.min, children: [
          child!,
          for (final origin in origins)
            if (television)
              tv.SettingsTile(
                title: strings.mediaCompanionRememberedDownloadHost(origin),
                description: strings.mediaCompanionForgetDownloadHost,
                trailing: const Icon(Icons.delete_outline),
                onSelected: (_) => forget(origin),
              )
            else
              ListTile(
                title:
                    Text(strings.mediaCompanionRememberedDownloadHost(origin)),
                trailing: IconButton(
                  tooltip: strings.mediaCompanionForgetDownloadHost,
                  icon: const Icon(Icons.delete_outline),
                  onPressed: () => forget(origin),
                ),
              ),
        ]);
      },
    );
  }
}
