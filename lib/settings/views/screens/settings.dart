import 'package:auto_route/auto_route.dart';
import 'package:clipious/music/views/components/takeout_import_dialog.dart';
import 'package:clipious/music/views/components/local_music_folder.dart';
import 'package:clipious/settings/views/components/profile_picker.dart';
import 'package:flutter/material.dart';
import 'package:flutter_bloc/flutter_bloc.dart';
import 'package:clipious/l10n/generated/app_localizations.dart';
import 'package:clipious/app/states/app.dart';
import 'package:clipious/router.dart';
import 'package:clipious/utils/views/components/app_icon.dart';
import 'package:settings_ui/settings_ui.dart';

import '../../../feedback/views/open_feedback.dart';
import '../../../downloads/views/components/download_folder.dart';
import '../../states/settings.dart';
import 'app_updates.dart';
import 'instances.dart';
import 'music_settings.dart';
import 'network_proxy.dart';
import 'playback_sync_settings.dart';
import 'release_notes.dart';
import 'settings_search.dart';

settingsTheme(ColorScheme colorScheme) => SettingsThemeData(
    settingsSectionBackground: colorScheme.surface,
    settingsListBackground: colorScheme.surface,
    titleTextColor: colorScheme.primary,
    dividerColor: colorScheme.onSurface,
    tileDescriptionTextColor: colorScheme.secondary,
    leadingIconsColor: colorScheme.secondary,
    tileHighlightColor: colorScheme.secondaryContainer);

@RoutePage()
class SettingsScreen extends StatelessWidget {
  const SettingsScreen({super.key});

  openAppLogs(BuildContext context) {
    AutoRouter.of(context).push(const AppLogsRoute());
  }

  openNotificationSettings(BuildContext context) {
    AutoRouter.of(context).push(const NotificationSettingsRoute());
  }

  openBrowsingSettings(BuildContext context) {
    AutoRouter.of(context).push(const BrowsingSettingsRoute());
  }

  openVideoPlayerSettings(BuildContext context) {
    AutoRouter.of(context).push(const VideoPlayerSettingsRoute());
  }

  openAppearanceSettings(BuildContext context) {
    AutoRouter.of(context).push(const AppearanceSettingsRoute());
  }

  @override
  Widget build(BuildContext context) {
    ColorScheme colorScheme = Theme.of(context).colorScheme;
    var locals = AppLocalizations.of(context)!;
    SettingsThemeData theme = settingsTheme(colorScheme);

    return BlocBuilder<SettingsCubit, SettingsState>(
      builder: (ctx, state) {
        var cubit = ctx.read<SettingsCubit>();
        return Scaffold(
            extendBody: true,
            bottomNavigationBar: const SizedBox.shrink(),
            appBar: AppBar(
              title: Text(locals.settings),
              actions: [
                IconButton(
                  key: const ValueKey('open-settings-search'),
                  tooltip: locals.settingsSearch,
                  onPressed: () =>
                      openSettingsSearch(context, television: false),
                  icon: const Icon(Icons.search),
                ),
              ],
            ),
            backgroundColor: colorScheme.surface,
            body: SafeArea(
                child: SettingsList(
              lightTheme: theme,
              darkTheme: theme,
              sections: [
                SettingsSection(tiles: [
                  SettingsTile.navigation(
                    leading: const Icon(Icons.account_circle_outlined),
                    title: Text(locals.profiles),
                    description: Text(locals.profileLibraryHelp),
                    onPressed: showProfilePicker,
                  ),
                  SettingsTile.navigation(
                    leading: const Icon(Icons.home_outlined),
                    title: Text(locals.browsing),
                    description: Text(
                      List.of([
                        locals.country,
                        locals.customizeAppLayout,
                        locals.distractionFreeMode,
                        locals.appLanguage,
                        "Return YouTube Dislike",
                        locals.searchHistory,
                        locals.videoFilters,
                        locals.communityFilters,
                        'DeArrow'
                      ]).join(", "),
                      maxLines: 3,
                      overflow: TextOverflow.ellipsis,
                    ),
                    onPressed: openBrowsingSettings,
                  ),
                  SettingsTile.navigation(
                    leading: const Icon(Icons.cloud_queue),
                    key: const ValueKey('open-instances-settings'),
                    title: Text(locals.instances),
                    description: BlocBuilder<AppCubit, AppState>(
                        buildWhen: (previous, current) =>
                            previous.server != current.server,
                        builder: (context, app) => Text(app.server != null
                            ? locals.currentServer(app.server!.url)
                            : locals.instancesSummary)),
                    onPressed: (context) =>
                        openInstancesSettings(context, television: false),
                  ),
                  SettingsTile.navigation(
                    leading: const Icon(Icons.vpn_lock_outlined),
                    title: Text(locals.networkProxy),
                    description: Text(locals.networkProxySummary),
                    onPressed: (context) => Navigator.of(context).push(
                        MaterialPageRoute<void>(
                            builder: (_) =>
                                const NetworkProxySettingsScreen())),
                  ),
                  SettingsTile.navigation(
                    leading: const Icon(Icons.video_settings),
                    title: Text(locals.videoPlayer),
                    description: Text(
                      List.of([
                        locals.useDash,
                        locals.autoplayVideoOnLoad,
                        locals.subtitles,
                        "SponsorBlock",
                        locals.lockFullScreenToLandscape,
                      ]).join(", "),
                      maxLines: 3,
                      overflow: TextOverflow.ellipsis,
                    ),
                    onPressed: openVideoPlayerSettings,
                  ),
                  SettingsTile.navigation(
                    key: const ValueKey('open-music-settings'),
                    leading: const Icon(Icons.music_note_outlined),
                    title: Text(locals.music),
                    description: Text(locals.musicSettingsSummary),
                    onPressed: (context) =>
                        openMusicSettings(context, television: false),
                  ),
                  SettingsTile.navigation(
                    leading: const Icon(Icons.system_update_alt_outlined),
                    title: Text(locals.appUpdates),
                    description: Text(appUpdatesSummary(locals, state)),
                    onPressed: (context) => openAppUpdates(context),
                  ),
                  SettingsTile.navigation(
                    leading: const Icon(Icons.notifications_outlined),
                    title: Text(locals.notifications),
                    description: Text(state.backgroundNotifications
                        ? locals.foregroundServiceNotificationContent(
                            state.backgroundNotificationFrequency.toString())
                        : locals.notificationsDescription),
                    onPressed: openNotificationSettings,
                  ),
                  SettingsTile.navigation(
                    leading: const Icon(Icons.folder_open),
                    title: Text(locals.downloadFolder),
                    description: Text(locals.downloadFolderSummary),
                    onPressed: showDownloadFolder,
                  ),
                  if (supportsLocalMusicFolders)
                    CustomSettingsTile(
                        child: const LocalMusicFolder.settings()),
                  SettingsTile.navigation(
                    leading: const Icon(Icons.palette_outlined),
                    title: Text(locals.appearance),
                    description: Text(
                      List.of([
                        locals.themePalette,
                        locals.themeBrightness,
                        locals.blackBackground,
                        locals.animations,
                        locals.navigationBarStyle
                      ]).join(", "),
                      maxLines: 3,
                      overflow: TextOverflow.ellipsis,
                    ),
                    onPressed: openAppearanceSettings,
                  ),
                  SettingsTile.navigation(
                    leading: const Icon(Icons.sync),
                    title: Text(locals.playbackSyncTitle),
                    onPressed: openPlaybackSyncSettings,
                  ),
                ]),
                SettingsSection(tiles: [
                  SettingsTile(
                    leading: const Icon(Icons.file_upload_outlined),
                    title: Text(locals.takeoutImport),
                    description: Text(locals.takeoutImportDescription),
                    onPressed: (context) => showTakeoutImport(context),
                  ),
                  SettingsTile(
                    leading: const Icon(Icons.save_alt),
                    title: Text(locals.exportBackup),
                    description: Text(locals.backupDescription),
                    onPressed: (context) => cubit.backupLibrary(context),
                  ),
                  SettingsTile(
                    leading: const Icon(Icons.restore),
                    title: Text(locals.importBackup),
                    description: Text(locals.importBackupDescription),
                    onPressed: (context) =>
                        cubit.backupLibrary(context, restore: true),
                  ),
                ]),
                SettingsSection(title: (Text(locals.about)), tiles: [
                  SettingsTile(
                      title: const Center(
                          child: SizedBox(
                              height: 150, width: 150, child: AppIcon()))),
                  SettingsTile(
                    leading: const Icon(Icons.badge_outlined),
                    title: Text('${locals.name}: ${state.packageInfo.appName}'),
                    description: Text(
                        '${locals.package}: ${state.packageInfo.packageName}'),
                  ),
                  SettingsTile(
                    leading: const Icon(Icons.numbers),
                    title:
                        Text('${locals.version}: ${state.packageInfo.version}'),
                    description: Text(
                        '${locals.build}: ${state.packageInfo.buildNumber}'),
                  ),
                  SettingsTile.navigation(
                    leading: const Icon(Icons.history),
                    title: Text(locals.releaseNotes),
                    onPressed: (context) =>
                        openReleaseNotes(context, state.packageInfo.version),
                  ),
                  SettingsTile.navigation(
                    leading: const Icon(Icons.description_outlined),
                    title: Text(
                        MaterialLocalizations.of(context).licensesPageTitle),
                    onPressed: (context) => showLicensePage(
                      context: context,
                      applicationName: state.packageInfo.appName,
                      applicationVersion: state.packageInfo.version,
                    ),
                  ),
                  SettingsTile(
                    leading: const Icon(Icons.toc),
                    title: Text(locals.appLogs),
                    description: Text(locals.appLogsDescription),
                    onPressed: openAppLogs,
                  ),
                  SettingsTile(
                    leading: const Icon(Icons.settings),
                    title: Text(locals.copySettingsAsJson),
                    description: Text(locals.copySettingsAsJsonDescription),
                    onPressed: cubit.copySettingsAsJson,
                  ),
                  SettingsTile.navigation(
                    leading: const Icon(Icons.feedback_outlined),
                    title: Text(locals.feedbackFormTitle),
                    description: Text(locals.feedbackFormSummary),
                    onPressed: openFeedbackForm,
                  )
                ])
              ],
            )));
      },
    );
  }
}
