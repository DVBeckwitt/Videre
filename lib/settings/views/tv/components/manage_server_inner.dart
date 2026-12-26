import 'package:clipious/utils/motion.dart';
import 'package:auto_route/auto_route.dart';
import 'package:flutter/material.dart';
import 'package:flutter_bloc/flutter_bloc.dart';
import 'package:clipious/l10n/generated/app_localizations.dart';
import 'package:clipious/router.dart';
import 'package:clipious/settings/states/settings.dart';

import '../../../../videos/services/watch_history.dart' show hasHistoryAccount;
import '../../../models/db/server.dart';
import '../../../states/server_list_settings.dart';
import '../../components/server_account_dialogs.dart';
import '../../screens/add_server.dart';
import '../screens/settings.dart';

class TvManageServersInner extends StatelessWidget {
  final bool showAdvanced;
  final Widget? header;

  const TvManageServersInner(
      {super.key, this.showAdvanced = true, this.header});

  Future<void> openServer(BuildContext context, Server s) async {
    var cubit = context.read<ServerListSettingsCubit>();
    await AutoRouter.of(context).push(TvManageSingleServerRoute(server: s));
    await cubit.refreshServers();
  }

  Future<void> addServer(BuildContext context) =>
      AddServerScreen.openSetup(context, television: true);

  @override
  Widget build(BuildContext context) {
    ColorScheme colorScheme = Theme.of(context).colorScheme;
    AppLocalizations locals = AppLocalizations.of(context)!;
    return BlocBuilder<ServerListSettingsCubit, ServerListSettingsState>(
        builder: (context, state) {
      var cubit = context.read<ServerListSettingsCubit>();
      var settings = context.watch<SettingsCubit>();
      return ListView(children: [
        if (header case final controls?) controls,
        if (state.switching)
          const MotionLoadingIndicator(child: LinearProgressIndicator()),
        if (showAdvanced)
          SettingsTile(
            title: locals.skipSslVerification,
            description: locals.skipSslVerification,
            onSelected: (context) => settings
                .toggleSslVerification(!settings.state.skipSslVerification),
            trailing: Switch(
                onChanged: (value) {},
                value: settings.state.skipSslVerification),
          ),
        SettingsTitle(title: locals.yourServers),
        ...state.dbServers.expand((s) => [
              SettingsTile(
                enabled: !state.switching,
                leading: Icon(
                  s.inUse ? Icons.check_circle : Icons.dns_outlined,
                  color: s.inUse ? colorScheme.primary : null,
                ),
                title: s.name.isEmpty ? s.url : s.name,
                description:
                    '${s.name.isEmpty ? '' : '${s.url}\n'}${hasHistoryAccount(s) ? '${locals.loggedIn}, ' : ''}${locals.tapToManage}',
                onSelected: (context) => openServer(context, s),
              ),
              if (!s.inUse)
                SettingsTile(
                  enabled: !state.switching,
                  title: locals.useThisServer,
                  onSelected: (_) => runServerAccountAction(
                      context, () => cubit.switchServer(s),
                      television: true),
                ),
            ]),
        SettingsTile(
          enabled: !state.switching,
          title: locals.instancesAddInstance,
          leading: Padding(
            padding: const EdgeInsets.all(8.0),
            child: Icon(
              Icons.add,
              color: colorScheme.secondary,
            ),
          ),
          onSelected: (context) => addServer(context),
        ),
      ]);
    });
  }
}
