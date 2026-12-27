import 'package:auto_route/auto_route.dart';
import 'package:clipious/music/views/components/takeout_import_dialog.dart';
import 'package:clipious/music/views/components/local_music_folder.dart';
import 'package:clipious/music/views/screens/music_layout_editor.dart';
import 'package:clipious/settings/views/components/profile_picker.dart';
import 'package:clipious/app/states/app.dart';
import 'package:clipious/globals.dart';
import 'package:clipious/home/views/screens/home_tabs_editor.dart';
import 'package:clipious/router.dart';
import 'package:clipious/utils.dart';
import '../../components/dislike_server_dialog.dart';
import 'package:clipious/utils/views/tv/components/tv_overscan.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_bloc/flutter_bloc.dart';
import 'package:clipious/l10n/generated/app_localizations.dart';
import '../../components/app_language_picker.dart';

import '../../../../feedback/views/open_feedback.dart';
import '../../../../downloads/views/components/download_folder.dart';
import '../../../states/settings.dart';
import '../../../models/db/settings.dart' show hideSuggestedVideosSettingName;
import '../../../models/theme_palette.dart';
import '../../screens/community_filter_settings.dart';
import '../../screens/app_updates.dart';
import '../../screens/instances.dart';
import '../../screens/music_settings.dart';
import '../../screens/network_proxy.dart';
import '../../screens/playback_sync_settings.dart';
import '../../screens/release_notes.dart';
import '../../screens/settings_search.dart';
import '../../../../utils/motion.dart';
import '../../../../recommendations/views/recommendation_settings.dart';
import '../../components/playback_cache_settings.dart';

@RoutePage()
class TVSettingsScreen extends StatelessWidget {
  const TVSettingsScreen({super.key});

  void openSelectCountry(BuildContext context) {
    AppLocalizations locals = AppLocalizations.of(context)!;
    var cubit = context.read<SettingsCubit>();
    var countryNames = countryCodes.map((e) => e.name).toList();
    countryNames.sort();
    AutoRouter.of(context).push(TvSelectFromListRoute(
      title: locals.selectBrowsingCountry,
      options: countryNames,
      selected: cubit.state.country.name,
      onSelect: cubit.selectCountry,
    ));
  }

  void openSponsorBlockSettings(BuildContext context) {
    AutoRouter.of(context).push(const TvSponsorBlockSettingsRoute());
  }

  void openDearrowSettings(BuildContext context) {
    AutoRouter.of(context).push(const TvDearrowSettingsRoute());
  }

  void openSearchHistorySettings(BuildContext context) {
    AutoRouter.of(context).push(const TvSearchHistorySettingsRoute());
  }

  void openAppLayout(BuildContext context) {
    AutoRouter.of(context).push(const TvAppLayoutSettingsRoute());
  }

  void selectTheme(BuildContext context) {
    var locals = AppLocalizations.of(context)!;
    var cubit = context.read<SettingsCubit>();
    AutoRouter.of(context).push(TvSelectFromListRoute(
      title: locals.themeBrightness,
      options:
          ThemeMode.values.map((e) => cubit.getThemeLabel(locals, e)).toList(),
      selected: cubit.getThemeLabel(locals, cubit.state.themeMode),
      onSelect: (String selected) {
        final theme = ThemeMode.values
            .where(
                (element) => cubit.getThemeLabel(locals, element) == selected)
            .firstOrNull;
        cubit.setThemeMode(theme);
      },
    ));
  }

  void selectMotion(BuildContext context) {
    final locals = AppLocalizations.of(context)!;
    final cubit = context.read<SettingsCubit>();
    AutoRouter.of(context).push(TvSelectFromListRoute(
      title: locals.animations,
      options:
          MotionPreference.values.map((value) => value.label(locals)).toList(),
      selected: cubit.state.motionPreference.label(locals),
      onSelect: (String selected) => cubit.setMotionPreference(MotionPreference
          .values
          .firstWhere((value) => value.label(locals) == selected)),
    ));
  }

  void selectPalette(BuildContext context) {
    final locals = AppLocalizations.of(context)!;
    final cubit = context.read<SettingsCubit>();
    AutoRouter.of(context).push(TvSelectFromListRoute(
      title: locals.themePalette,
      options: ThemePalette.values.map((value) => value.label(locals)).toList(),
      selected: cubit.state.themePalette.label(locals),
      onSelect: (selected) => cubit.setThemePalette(ThemePalette.values
          .firstWhere((value) => value.label(locals) == selected)),
    ));
  }

  @override
  Widget build(BuildContext context) {
    AppLocalizations locals = AppLocalizations.of(context)!;

    TextTheme textTheme = Theme.of(context).textTheme;
    return Scaffold(
      body: TvOverscan(
        child: BlocBuilder<SettingsCubit, SettingsState>(
            builder: (context, state) {
          var cubit = context.read<SettingsCubit>();
          return DefaultTextStyle(
            style: textTheme.bodyLarge!,
            child: ListView(
              children: [
                SettingsTile(
                  key: const ValueKey('open-settings-search'),
                  autofocus: true,
                  leading: const Icon(Icons.search),
                  title: locals.settingsSearch,
                  onSelected: (context) =>
                      openSettingsSearch(context, television: true),
                ),
                Shortcuts(
                  shortcuts: selectKeyShortcuts,
                  child: ListTile(
                    key: const ValueKey('open-music-settings'),
                    leading: const Icon(Icons.music_note_outlined),
                    title: Text(locals.music, style: textTheme.headlineSmall),
                    subtitle: Text(locals.musicSettingsSummaryWithoutDownloads,
                        style: textTheme.bodyLarge),
                    trailing: const Icon(Icons.chevron_right),
                    onTap: () => openMusicSettings(context, television: true),
                  ),
                ),
                SettingsTile(
                  leading: const Icon(Icons.system_update_alt_outlined),
                  title: locals.appUpdates,
                  description: appUpdatesSummary(locals, state),
                  onSelected: (context) =>
                      openAppUpdates(context, television: true),
                ),
                SettingsTitle(title: locals.browsing),
                _switchSetting(
                  locals.distractionFreeMode,
                  locals.distractionFreeModeDescription,
                  state.distractionFreeMode,
                  cubit.setDistractionFreeMode,
                ),
                _switchSetting(
                  locals.hideSuggestedVideos,
                  state.distractionFreeMode
                      ? locals.hideSuggestedVideosOverride
                      : locals.hideSuggestedVideosTvDescription,
                  !state.showSuggestedVideos,
                  state.distractionFreeMode
                      ? null
                      : cubit.setHideSuggestedVideos,
                  key: const ValueKey(hideSuggestedVideosSettingName),
                ),
                SettingsTile(
                  title: locals.localRecommendations,
                  description: locals.recommendationLearningHint,
                  onSelected: showRecommendationSettings,
                ),
                SettingsTile(
                  title: locals.playbackCache,
                  description: locals.playbackCacheHint,
                  onSelected: showPlaybackCacheSettings,
                ),
                SettingsTile(
                  title: locals.customizeAppLayout,
                  description:
                      state.appLayout.map((e) => e.getLabel(locals)).join(", "),
                  onSelected: openAppLayout,
                ),
                SettingsTile(
                  title: locals.customizeMusicLayout,
                  onSelected: (context) => MusicLayoutEditor.open(context,
                      includeSearchShortcut: true),
                ),
                SettingsTile(
                  title: locals.homeTabs,
                  onSelected: (context) => Navigator.of(context).push(
                    MaterialPageRoute<void>(
                      builder: (_) =>
                          const HomeTabsEditorScreen(includeYourFeeds: false),
                    ),
                  ),
                ),
                SettingsTile(
                  title: locals.country,
                  description: state.country.name,
                  onSelected: openSelectCountry,
                ),
                SettingsTile(
                  title: locals.appLanguage,
                  description:
                      cubit.getLocaleDisplayName() ?? locals.followSystem,
                  onSelected: (context) =>
                      showAppLanguagePicker(context, television: true),
                ),
                _switchSetting(
                  'Return YouTube Dislike',
                  locals.returnYoutubeDislikeDataDisclosure,
                  state.useReturnYoutubeDislike,
                  cubit.toggleReturnYoutubeDislike,
                ),
                SettingsTile(
                  title: locals.rydCustomInstance,
                  description:
                      '${state.returnYoutubeDislikeUrl.isNotEmpty ? '${locals.currentServer(state.returnYoutubeDislikeUrl)}\n' : ''}${locals.rydCustomInstanceDescription}',
                  enabled: state.useReturnYoutubeDislike,
                  onSelected: (context) =>
                      showDislikeServerDialog(context, television: true),
                ),
                SettingsTile(
                  title: locals.searchHistory,
                  description: locals.searchHistoryDescription,
                  onSelected: openSearchHistorySettings,
                ),
                SettingsTile(
                  title: 'DeArrow',
                  description: state.dearrow
                      ? locals.enabled
                      : locals.deArrowSettingDescription,
                  onSelected: openDearrowSettings,
                ),
                SettingsTile(
                  title: locals.videoFilters,
                  description: locals.videoFiltersSettingTileDescriptions,
                  onSelected: (context) => AutoRouter.of(context)
                      .push(const TvFilterListSettingsRoute()),
                ),
                SettingsTile(
                  title: locals.communityFilters,
                  description: locals.communityFiltersSummary,
                  onSelected: (context) =>
                      showCommunityFilterSettings(context, tv: true),
                ),
                _switchSetting(
                  locals.hideWatchedSubscriptions,
                  locals.hideWatchedSubscriptionsDescription,
                  state.hideWatchedSubscriptions,
                  cubit.setHideWatchedSubscriptions,
                ),
                _switchSetting(
                  locals.showSubscriptionGroups,
                  locals.showSubscriptionGroupsDescription,
                  state.showSubscriptionGroups,
                  cubit.setShowSubscriptionGroups,
                  key: const ValueKey('show-subscription-groups'),
                ),
                SettingsTitle(title: locals.servers),
                SettingsTile(
                  title: locals.profiles,
                  description: locals.profileLibraryHelp,
                  leading: const Icon(Icons.account_circle_outlined),
                  onSelected: showProfilePicker,
                ),
                SettingsTile(
                  leading: const Icon(Icons.sync),
                  title: locals.playbackSyncTitle,
                  onSelected: openPlaybackSyncSettings,
                ),
                BlocBuilder<AppCubit, AppState>(
                    buildWhen: (previous, current) =>
                        previous.server != current.server,
                    builder: (context, app) {
                      return SettingsTile(
                          key: const ValueKey('open-instances-settings'),
                          leading: const Icon(Icons.cloud_queue),
                          title: locals.instances,
                          description: app.server != null
                              ? locals.currentServer(app.server!.url)
                              : locals.instancesSummary,
                          onSelected: (context) =>
                              openInstancesSettings(context, television: true));
                    }),
                SettingsTile(
                  title: locals.networkProxy,
                  description: locals.networkProxySummary,
                  onSelected: (context) => Navigator.of(context).push(
                      MaterialPageRoute<void>(
                          builder: (_) => const NetworkProxySettingsScreen())),
                ),
                SettingsTitle(title: locals.videoPlayer),
                _switchSetting(
                  locals.useDash,
                  locals.useDashDescription,
                  state.useDash,
                  cubit.toggleDash,
                ),
                AdjustmentSettingTile(
                  title: locals.skipStep,
                  value: state.skipStep,
                  description: locals.skipStepDescription,
                  onAdjust: cubit.changeSkipStep,
                ),
                _switchSetting(
                  locals.exponentialSkip,
                  locals.exponentialSkipDescription,
                  state.skipExponentially,
                  cubit.setSkipExponentially,
                ),
                AdjustmentSettingTile(
                  title: locals.subtitleFontSize,
                  value: state.subtitleSize.floor(),
                  description: locals.subtitleFontSizeDescription,
                  onAdjust: cubit.changeSubtitleSize,
                ),
                _switchSetting(
                  locals.subtitlesBackground,
                  locals.subtitlesBackgroundDescription,
                  state.subtitlesBackground,
                  cubit.setSubtitlesBackground,
                ),
                _switchSetting(
                  locals.rememberSubtitleLanguage,
                  locals.rememberSubtitleLanguageDescription,
                  state.rememberSubtitles,
                  cubit.toggleRememberSubtitles,
                ),
                _switchSetting(
                  locals.rememberPlaybackSpeedAndPitch,
                  locals.rememberPlaybackSpeedAndPitchDescription,
                  state.rememberPlayBackSpeed,
                  cubit.toggleRememberPlaybackSpeed,
                ),
                _switchSetting(
                  locals.autoplayVideoOnLoad,
                  locals.autoplayVideoOnLoadDescription,
                  state.autoplayVideoOnLoad,
                  cubit.toggleAutoplayOnLoad,
                ),
                _switchSetting(
                  locals.autoplayQueue,
                  locals.autoplayQueueDescription,
                  state.autoplayQueue,
                  cubit.setAutoplayQueue,
                ),
                SettingsTile(
                  key: const ValueKey('video-sponsorblock-settings'),
                  title: 'SponsorBlock',
                  description: locals.sponsorBlockSharedCategories,
                  onSelected: openSponsorBlockSettings,
                ),
                _switchSetting(
                  locals.rememberVideoQuality,
                  locals.rememberVideoQualityDescription,
                  state.rememberVideoQuality,
                  cubit.setRememberVideoQuality,
                ),
                SettingsTile(
                  title: locals.downloadFolder,
                  description: locals.downloadFolderSummary,
                  onSelected: showDownloadFolder,
                ),
                if (supportsLocalMusicFolders)
                  const LocalMusicFolder.settings(),
                SettingsTitle(title: locals.appearance),
                SettingsTile(
                  title: locals.themePalette,
                  description: state.themePalette.label(locals),
                  onSelected: selectPalette,
                ),
                SettingsTile(
                  title: locals.animations,
                  description:
                      '${state.motionPreference.label(locals)}\n${locals.animationsDescription}',
                  onSelected: selectMotion,
                ),
                SettingsTile(
                  title: locals.themeBrightness,
                  description: cubit.getThemeLabel(locals, state.themeMode),
                  onSelected: selectTheme,
                ),
                _switchSetting(
                  locals.blackBackground,
                  locals.blackBackgroundDescription,
                  state.blackBackground,
                  cubit.toggleBlackBackground,
                ),
                _switchSetting(
                  locals.forceTvUi,
                  locals.forceTvUiExplanation,
                  state.forceTvUi,
                  cubit.setForceTvUi,
                ),
                SettingsTitle(title: locals.about),
                SettingsTile(
                  title: locals.releaseNotes,
                  onSelected: (context) => openReleaseNotes(
                      context, state.packageInfo.version,
                      television: true),
                ),
                SettingsTile(
                  title: MaterialLocalizations.of(context).licensesPageTitle,
                  onSelected: (context) => showLicensePage(
                    context: context,
                    applicationName: state.packageInfo.appName,
                    applicationVersion: state.packageInfo.version,
                  ),
                ),
                SettingsTile(
                  title: locals.feedbackFormTitle,
                  description: locals.feedbackFormSummary,
                  onSelected: openFeedbackForm,
                ),
                SettingsTile(
                  title: locals.exportBackup,
                  description: locals.backupDescription,
                  onSelected: (context) => cubit.backupLibrary(context),
                ),
                SettingsTile(
                  title: locals.takeoutImport,
                  description: locals.takeoutImportDescription,
                  onSelected: (context) => showTakeoutImport(context),
                ),
                SettingsTile(
                  title: locals.importBackup,
                  description: locals.importBackupDescription,
                  onSelected: (context) =>
                      cubit.backupLibrary(context, restore: true),
                ),
                SettingsTile(
                  title: '${locals.name}: ${state.packageInfo.appName}',
                  description:
                      '${locals.package}: ${state.packageInfo.packageName}',
                  onSelected: (context) {},
                ),
                SettingsTile(
                  title: '${locals.version}: ${state.packageInfo.version}',
                  description:
                      '${locals.build}: ${state.packageInfo.buildNumber}',
                  onSelected: (context) {},
                )
              ],
            ),
          );
        }),
      ),
    );
  }
}

Widget _switchSetting(
    String title, String description, bool value, ValueChanged<bool>? onChanged,
    {Key? key}) {
  void toggle() => onChanged?.call(!value);
  return MergeSemantics(
    child: GestureDetector(
      behavior: HitTestBehavior.opaque,
      onTap: onChanged == null ? null : toggle,
      child: SettingsTile(
        key: key,
        title: title,
        description: description,
        enabled: onChanged != null,
        onSelected: (_) => toggle(),
        trailing: ExcludeFocus(
          child: Switch(value: value, onChanged: onChanged),
        ),
      ),
    ),
  );
}

class SettingsTitle extends StatelessWidget {
  final String title;

  const SettingsTitle({super.key, required this.title});

  @override
  Widget build(BuildContext context) {
    var textTheme = Theme.of(context).textTheme;
    return Padding(
      padding: const EdgeInsets.only(
        left: 16.0,
        top: 32,
      ),
      child: Text(
        title,
        style: textTheme.titleMedium,
      ),
    );
  }
}

class AdjustmentSettingTile extends StatelessWidget {
  final String title;
  final int value;
  final String? description;
  final void Function({required bool increase}) onAdjust;

  const AdjustmentSettingTile({
    super.key,
    required this.onAdjust,
    required this.title,
    this.description,
    required this.value,
  });

  KeyEventResult onKeyEvent(FocusNode node, KeyEvent event, BuildContext ctx) {
    final key = event.logicalKey;
    if (key != LogicalKeyboardKey.arrowLeft &&
        key != LogicalKeyboardKey.arrowRight) {
      return KeyEventResult.ignored;
    }
    if (event is KeyUpEvent) {
      onAdjust(increase: key == LogicalKeyboardKey.arrowRight);
    }
    return KeyEventResult.handled;
  }

  @override
  Widget build(BuildContext context) {
    TextTheme textTheme = Theme.of(context).textTheme;
    return SettingsTile(
      title: title,
      description: description,
      onKeyEvent: onKeyEvent,
      trailing: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          const Padding(
            padding: EdgeInsets.fromLTRB(8, 8, 16, 8),
            child: Icon(Icons.chevron_left),
          ),
          Text(value.toString(), style: textTheme.bodyLarge),
          const Padding(
            padding: EdgeInsets.fromLTRB(16, 8, 8, 8),
            child: Icon(Icons.chevron_right),
          ),
        ],
      ),
    );
  }
}

class SettingsTile extends StatelessWidget {
  final bool? autofocus;
  final FocusNode? focusNode;
  final String title;
  final bool? enabled;
  final String? description;
  final Function(BuildContext context)? onSelected;
  final Widget? trailing;
  final Widget? leading;
  final Function(FocusNode, KeyEvent, BuildContext)? onKeyEvent;

  const SettingsTile(
      {super.key,
      required this.title,
      this.description,
      this.onSelected,
      this.trailing,
      this.autofocus,
      this.focusNode,
      this.leading,
      this.enabled,
      this.onKeyEvent});

  @override
  Widget build(BuildContext context) {
    ColorScheme colors = Theme.of(context).colorScheme;
    TextTheme textTheme = Theme.of(context).textTheme;
    return Focus(
        focusNode: focusNode,
        canRequestFocus: enabled,
        autofocus: autofocus ?? false,
        onKeyEvent: (node, event) => onKeyEvent != null
            ? onKeyEvent!(node, event, context)
            : onTvSelect(event, context,
                onSelected != null ? onSelected! : (context) {}),
        child: Builder(builder: (ctx) {
          final FocusNode focusNode = Focus.of(ctx);
          final bool hasFocus = focusNode.hasFocus;
          return ListTile(
            enabled: enabled ?? true,
            leading: leading,
            trailing: trailing,
            selectedTileColor: colors.secondaryContainer.withValues(alpha: 0.5),
            selected: hasFocus,
            title: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  title,
                  style: textTheme.headlineSmall!.copyWith(
                      color: enabled ?? true
                          ? colors.primary
                          : colors.primary.withValues(alpha: 0.5)),
                ),
                description != null
                    ? Text(
                        description ?? '',
                        style: textTheme.bodyLarge!
                            .copyWith(color: colors.secondary),
                      )
                    : const SizedBox.shrink()
              ],
            ),
          );
        }));
  }
}
