import 'package:auto_route/auto_route.dart';
import 'package:flutter/material.dart';
import 'package:flutter_bloc/flutter_bloc.dart';
import 'package:clipious/l10n/generated/app_localizations.dart';
import 'package:clipious/app/states/app.dart';
import 'package:clipious/router.dart';
import 'package:clipious/settings/states/settings.dart';
import 'package:clipious/settings/views/components/optional_video_services.dart';
import 'package:clipious/settings/views/screens/add_server.dart';
import 'package:clipious/settings/views/components/profile_picker.dart';
import 'package:clipious/settings/views/tv/components/manage_server_inner.dart';
import 'package:clipious/utils/views/tv/components/tv_button.dart';
import 'package:clipious/utils/views/tv/components/tv_overscan.dart';
import 'package:clipious/welcome_wizard/states/welcome_wizard.dart';

import '../../../../settings/models/db/server.dart';
import '../../../../settings/states/server_list_settings.dart';

@RoutePage()
class TvWelcomeWizardScreen extends StatelessWidget {
  const TvWelcomeWizardScreen({super.key});

  @override
  Widget build(BuildContext context) {
    var locals = AppLocalizations.of(context)!;
    ColorScheme colors = Theme.of(context).colorScheme;
    TextTheme textTheme = Theme.of(context).textTheme;
    final actionStyle = ButtonStyle(
      backgroundColor: WidgetStateProperty.resolveWith((states) =>
          states.contains(WidgetState.focused) ? colors.primary : null),
      foregroundColor: WidgetStateProperty.resolveWith((states) =>
          states.contains(WidgetState.focused) ? colors.onPrimary : null),
    );
    return Scaffold(
      resizeToAvoidBottomInset: false,
      body: TvOverscan(
        child: MultiBlocProvider(
          providers: [
            BlocProvider(create: (context) => WelcomeWizardCubit(null)),
            BlocProvider(
              create: (context) => ServerListSettingsCubit(
                  ServerListSettingsState(dbServers: []),
                  context.read<AppCubit>()),
            )
          ],
          child: BlocListener<ServerListSettingsCubit, ServerListSettingsState>(
            listener: (context, state) {
              context.read<WelcomeWizardCubit>().getSelectedServer();
            },
            child: BlocBuilder<WelcomeWizardCubit, Server?>(
                builder: (context, server) {
              return DefaultTextStyle(
                style: textTheme.bodyLarge!,
                child: Column(
                  children: [
                    Expanded(
                      child: TvManageServersInner(
                        showAdvanced: false,
                        header: Column(
                          children: [
                            Text(
                              locals.addServer,
                              style: textTheme.titleLarge,
                            ),
                            Padding(
                              padding: const EdgeInsets.all(12),
                              child: Text(locals.setupTvDescription),
                            ),
                            TvButton(
                              onPressed: AddServerScreen.openInstanceDirectory,
                              child: Padding(
                                padding: const EdgeInsets.all(8),
                                child: Text(locals.findPublicInstance),
                              ),
                            ),
                            Padding(
                              padding: const EdgeInsets.only(top: 8),
                              child: Row(
                                children: [
                                  Flexible(
                                    child: TvButton(
                                      key: const ValueKey('welcome-profiles'),
                                      onPressed: showProfilePicker,
                                      child: Padding(
                                        padding: const EdgeInsets.all(8),
                                        child: Row(
                                          mainAxisSize: MainAxisSize.min,
                                          children: [
                                            const Icon(Icons.people_outline),
                                            const SizedBox(width: 8),
                                            Flexible(
                                                child: Text(locals.profiles)),
                                          ],
                                        ),
                                      ),
                                    ),
                                  ),
                                  const SizedBox(width: 8),
                                  Flexible(
                                    flex: 2,
                                    child: FilledButton.tonalIcon(
                                      onPressed: () => context
                                          .read<SettingsCubit>()
                                          .backupLibrary(context,
                                              restore: true),
                                      style: actionStyle,
                                      icon: const Icon(Icons.restore),
                                      label: Text(locals.welcomeRestoreBackup),
                                    ),
                                  ),
                                  const SizedBox(width: 8),
                                  Flexible(
                                    flex: 2,
                                    child: FilledButton.tonal(
                                      key: const ValueKey(
                                          'welcome-optional-video-services'),
                                      onPressed: () =>
                                          showOptionalVideoServices(context),
                                      style: actionStyle,
                                      child: Text(locals.optionalVideoServices),
                                    ),
                                  ),
                                ],
                              ),
                            ),
                          ],
                        ),
                      ),
                    ),
                    TvButton(
                      unfocusedColor: server == null ? colors.surface : null,
                      onPressed: server != null
                          ? (context) {
                              AutoRouter.of(context)
                                  .replace(const TvHomeRoute());
                            }
                          : null,
                      child: Padding(
                        padding: const EdgeInsets.all(8.0),
                        child: Text(
                          locals.startUsingClipious,
                          style: textTheme.titleLarge!.copyWith(
                              color: server == null
                                  ? Colors.white.withValues(alpha: 0.5)
                                  : Colors.white),
                        ),
                      ),
                    )
                  ],
                ),
              );
            }),
          ),
        ),
      ),
    );
  }
}
