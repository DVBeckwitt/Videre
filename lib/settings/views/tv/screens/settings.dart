import 'package:auto_route/auto_route.dart';
import 'package:clipious/music/views/components/takeout_import_dialog.dart';
import 'package:clipious/music/views/components/local_music_folder.dart';
import 'package:clipious/music/views/screens/music_layout_editor.dart';
import 'package:clipious/settings/views/components/profile_picker.dart';
import 'package:clipious/app/states/app.dart';
import 'package:clipious/globals.dart';
import 'package:clipious/home/views/screens/home_tabs_editor.dart';
import 'package:clipious/extensions.dart';
import 'package:clipious/router.dart';
import 'package:clipious/utils.dart';
import 'package:clipious/utils/views/tv/components/tv_button.dart';
import 'package:clipious/utils/views/tv/components/tv_overscan.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_bloc/flutter_bloc.dart';
import 'package:clipious/l10n/generated/app_localizations.dart';
import '../../components/app_language_picker.dart';
import 'package:logging/logging.dart';

import '../../../../feedback/views/open_feedback.dart';
import '../../../../downloads/views/components/download_folder.dart';
import '../../../states/settings.dart';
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

var log = Logger('TvSettings');

@RoutePage()
class TVSettingsScreen extends StatelessWidget {
  const TVSettingsScreen({super.key});

  openSelectCountry(BuildContext context) {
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

  List<String> getCategories(BuildContext context) {
    var locals = AppLocalizations.of(context)!;
    return [
      locals.popular,
      locals.trending,
      locals.subscriptions,
      locals.playlists
    ];
  }

  openSponsorBlockSettings(BuildContext context) {
    AutoRouter.of(context).push(const TvSponsorBlockSettingsRoute());
  }

  openDearrowSettings(BuildContext context) {
    AutoRouter.of(context).push(const TvDearrowSettingsRoute());
  }

  openSearchHistorySettings(BuildContext context) {
    AutoRouter.of(context).push(const TvSearchHistorySettingsRoute());
  }

  openAppLayout(BuildContext context) {
    AutoRouter.of(context).push(const TvAppLayoutSettingsRoute());
  }

  selectTheme(BuildContext context) {
    var locals = AppLocalizations.of(context)!;
    var cubit = context.read<SettingsCubit>();
    AutoRouter.of(context).push(TvSelectFromListRoute(
      title: locals.themeBrightness,
      options:
          ThemeMode.values.map((e) => cubit.getThemeLabel(locals, e)).toList(),
      selected: cubit.getThemeLabel(locals, cubit.state.themeMode),
      onSelect: (String selected) {
        ThemeMode? theme = ThemeMode.values.firstWhereOrNull(
            (element) => cubit.getThemeLabel(locals, element) == selected);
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

  showCustomRydUrl(BuildContext context) {
    var locals = AppLocalizations.of(context)!;
    var cubit = context.read<SettingsCubit>();
    final controller =
        TextEditingController(text: cubit.state.returnYoutubeDislikeUrl);

    FocusNode focusNode = FocusNode();
    showTvDialog(
      title: 'URL',
      context: context,
      actions: [
        TvButton(
          onPressed: (context) {
            Navigator.pop(context);
          },
          child: Padding(
            padding: const EdgeInsets.symmetric(vertical: 8.0, horizontal: 16),
            child: Text(locals.cancel),
          ),
        ),
        TvButton(
          onPressed: (context) async {
            String newUrl = controller.text.trim();

            if (newUrl.isNotEmpty &&
                !newUrl.startsWith("http://") &&
                !newUrl.startsWith("https://")) {
              showTvAlertdialog(context, locals.error,
                  [Text(locals.customizeAppLayoutExplanation)]);
              return;
            }

            newUrl = newUrl.trim();
            if (newUrl.isNotEmpty && !newUrl.endsWith("/")) {
              newUrl += "/";
            }

            cubit.setReturnYoutubeDislikeUrl(newUrl);
            Navigator.of(context).pop();
          },
          child: Padding(
            padding: const EdgeInsets.symmetric(vertical: 8.0, horizontal: 16),
            child: Text(locals.save),
          ),
        ),
      ],
      builder: (BuildContext context) => [
        Padding(
          padding: const EdgeInsets.all(8.0),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            mainAxisAlignment: MainAxisAlignment.start,
            crossAxisAlignment: CrossAxisAlignment.start,
            children: <Widget>[
              TextField(
                autofocus: true,
                focusNode: focusNode,
                textInputAction: TextInputAction.next,
                controller: controller,
                autocorrect: false,
                enableSuggestions: false,
                enableIMEPersonalizedLearning: false,
              ),
              const Row(
                mainAxisAlignment: MainAxisAlignment.end,
                children: [],
              ),
            ],
          ),
        )
      ],
    );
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
                  shortcuts: {
                    for (final key in selectKeys)
                      SingleActivator(key): const ActivateIntent(),
                  },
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
                  onSelected: (context) => openAppLayout(context),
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
                  onSelected: (context) => openSelectCountry(context),
                ),
                SettingsTile(
                  title: locals.appLanguage,
                  description:
                      cubit.getLocaleDisplayName() ?? locals.followSystem,
                  onSelected: (context) =>
                      showAppLanguagePicker(context, television: true),
                ),
                SettingsTile(
                  title: 'Return YouTube Dislike',
                  description: locals.returnYoutubeDislikeDataDisclosure,
                  onSelected: (context) => cubit.toggleReturnYoutubeDislike(
                      !state.useReturnYoutubeDislike),
                  trailing: ExcludeFocus(
                    child: Switch(
                        onChanged: cubit.toggleReturnYoutubeDislike,
                        value: state.useReturnYoutubeDislike),
                  ),
                ),
                SettingsTile(
                  title: locals.rydCustomInstance,
                  description:
                      '${state.returnYoutubeDislikeUrl.isNotEmpty ? '${locals.currentServer(state.returnYoutubeDislikeUrl)}\n' : ''}${locals.rydCustomInstanceDescription}',
                  enabled: state.useReturnYoutubeDislike,
                  onSelected: (context) => showCustomRydUrl(context),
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
                SettingsTile(
                  title: locals.hideWatchedSubscriptions,
                  description: locals.hideWatchedSubscriptionsDescription,
                  onSelected: (context) => cubit.setHideWatchedSubscriptions(
                      !state.hideWatchedSubscriptions),
                  trailing: Switch(
                      onChanged: (value) {},
                      value: state.hideWatchedSubscriptions),
                ),
                SettingsTile(
                  key: const ValueKey('show-subscription-groups'),
                  title: locals.showSubscriptionGroups,
                  description: locals.showSubscriptionGroupsDescription,
                  onSelected: (_) => cubit
                      .setShowSubscriptionGroups(!state.showSubscriptionGroups),
                  trailing: ExcludeFocus(
                    child: Switch(
                        onChanged: cubit.setShowSubscriptionGroups,
                        value: state.showSubscriptionGroups),
                  ),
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
                SettingsTile(
                  title: locals.useDash,
                  description: locals.useDashDescription,
                  onSelected: (context) => cubit.toggleDash(!state.useDash),
                  trailing: Switch(onChanged: (value) {}, value: state.useDash),
                ),
                AdjustmentSettingTile(
                  title: locals.skipStep,
                  value: state.skipStep.floor(),
                  description: locals.skipStepDescription,
                  possibleValues: skipSteps,
                  onNewValue: cubit.setSkipStep,
                ),
                SettingsTile(
                  title: locals.exponentialSkip,
                  description: locals.exponentialSkipDescription,
                  onSelected: (context) =>
                      cubit.setSkipExponentially(!state.skipExponentially),
                  trailing: Switch(
                      onChanged: (value) {}, value: state.skipExponentially),
                ),
                AdjustmentSettingTile(
                  title: locals.subtitleFontSize,
                  value: state.subtitleSize.floor(),
                  step: 1,
                  description: locals.subtitleFontSizeDescription,
                  onNewValue: cubit.setSubtitleSize,
                ),
                SettingsTile(
                  title: locals.subtitlesBackground,
                  description: locals.subtitlesBackgroundDescription,
                  onSelected: (context) =>
                      cubit.setSubtitlesBackground(!state.subtitlesBackground),
                  trailing: Switch(
                      onChanged: (value) {}, value: state.subtitlesBackground),
                ),
                SettingsTile(
                  title: locals.rememberSubtitleLanguage,
                  description: locals.rememberSubtitleLanguageDescription,
                  onSelected: (context) =>
                      cubit.toggleRememberSubtitles(!state.rememberSubtitles),
                  trailing: Switch(
                      onChanged: (value) {}, value: state.rememberSubtitles),
                ),
                SettingsTile(
                  title: locals.rememberPlaybackSpeedAndPitch,
                  description: locals.rememberPlaybackSpeedAndPitchDescription,
                  onSelected: (context) => cubit.toggleRememberPlaybackSpeed(
                      !state.rememberPlayBackSpeed),
                  trailing: Switch(
                      onChanged: (value) {},
                      value: state.rememberPlayBackSpeed),
                ),
                SettingsTile(
                  title: locals.autoplayVideoOnLoad,
                  description: locals.autoplayVideoOnLoadDescription,
                  onSelected: (context) =>
                      cubit.toggleAutoplayOnLoad(!state.autoplayVideoOnLoad),
                  trailing: Switch(
                      onChanged: (value) {}, value: state.autoplayVideoOnLoad),
                ),
                SettingsTile(
                  title: locals.autoplayQueue,
                  description: locals.autoplayQueueDescription,
                  onSelected: (context) =>
                      cubit.setAutoplayQueue(!state.autoplayQueue),
                  trailing:
                      Switch(onChanged: (value) {}, value: state.autoplayQueue),
                ),
                SettingsTile(
                  key: const ValueKey('video-sponsorblock-settings'),
                  title: 'SponsorBlock',
                  description: locals.sponsorBlockSharedCategories,
                  onSelected: openSponsorBlockSettings,
                ),
                SettingsTile(
                  title: locals.rememberVideoQuality,
                  description: locals.rememberVideoQualityDescription,
                  onSelected: (context) => cubit
                      .setRememberVideoQuality(!state.rememberVideoQuality),
                  trailing: Switch(
                      onChanged: (value) {}, value: state.rememberVideoQuality),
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
                  onSelected: (context) => selectTheme(context),
                ),
                SettingsTile(
                  title: locals.blackBackground,
                  description: locals.blackBackgroundDescription,
                  onSelected: (context) =>
                      cubit.toggleBlackBackground(!state.blackBackground),
                  trailing: Switch(
                      onChanged: (value) {}, value: state.blackBackground),
                ),
                SettingsTile(
                  title: locals.forceTvUi,
                  description: locals.forceTvUiExplanation,
                  onSelected: (context) => cubit.setForceTvUi(!state.forceTvUi),
                  trailing:
                      Switch(onChanged: (value) {}, value: state.forceTvUi),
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
  final int? step;
  final List<int>? possibleValues;
  final String? description;
  final Function(int) onNewValue;

  const AdjustmentSettingTile(
      {super.key,
      required this.onNewValue,
      required this.title,
      this.description,
      required this.value,
      this.possibleValues,
      this.step})
      : assert(step == null || possibleValues == null,
            'Can\' have both step and possible values');

  onKeyEvent(FocusNode node, KeyEvent event, BuildContext ctx) {
    if (event is KeyUpEvent) {
      log.fine('onTvSelect, ${event.logicalKey}, $event');
      if (event.logicalKey == LogicalKeyboardKey.arrowLeft) {
        if (step != null) {
          onNewValue(value - step!);
        } else if (possibleValues != null) {
          int index = possibleValues!.indexOf(value);
          if (index > 0) {
            onNewValue(possibleValues![index - 1]);
          }
        }
        return KeyEventResult.handled;
      }
      if (event.logicalKey == LogicalKeyboardKey.arrowRight) {
        if (step != null) {
          onNewValue(value + step!);
        } else if (possibleValues != null) {
          int index = possibleValues!.indexOf(value);
          if (index < possibleValues!.length - 1) {
            onNewValue(possibleValues![index + 1]);
          }
        }
        return KeyEventResult.handled;
      }
    }

    return KeyEventResult.ignored;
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
            padding: EdgeInsets.only(right: 8.0),
            child: Padding(
              padding: EdgeInsets.all(8.0),
              child: Icon(Icons.chevron_left),
            ),
          ),
          Text(
            value.floor().toString(),
            style: textTheme.bodyLarge,
          ),
          const Padding(
            padding: EdgeInsets.only(left: 8.0),
            child: Padding(
              padding: EdgeInsets.all(8.0),
              child: Icon(Icons.chevron_right),
            ),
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
