import 'package:clipious/utils/motion.dart';
import 'package:auto_route/auto_route.dart';
import 'package:flutter/material.dart';
import 'package:clipious/app/states/app.dart';
import 'package:clipious/music/services/music_online_recents.dart';
import 'package:clipious/recommendations/views/recommendation_settings.dart';
import 'package:flutter_bloc/flutter_bloc.dart';
import 'package:clipious/l10n/generated/app_localizations.dart';
import 'package:clipious/globals.dart';
import 'package:clipious/router.dart';
import 'package:clipious/settings/states/settings.dart';
import 'package:clipious/settings/views/screens/settings.dart';
import '../components/app_language_picker.dart';
import 'package:settings_ui/settings_ui.dart';

import '../../../utils/views/components/select_list_dialog.dart';
import '../../../utils.dart';
import '../components/app_customizer.dart';
import '../../../home/views/screens/home_tabs_editor.dart';
import '../../../music/views/screens/music_layout_editor.dart';
import 'community_filter_settings.dart';

@RoutePage()
class BrowsingSettingsScreen extends StatelessWidget {
  final FocusNode? _refreshOnActiveTabTapFocus;
  final FocusNode? _subscriptionGroupsFocus;

  const BrowsingSettingsScreen({super.key})
      : _refreshOnActiveTabTapFocus = null,
        _subscriptionGroupsFocus = null;

  const BrowsingSettingsScreen.focused(FocusNode focusNode, {super.key})
      : _refreshOnActiveTabTapFocus = focusNode,
        _subscriptionGroupsFocus = null;

  const BrowsingSettingsScreen.subscriptionGroups(FocusNode focusNode,
      {super.key})
      : _refreshOnActiveTabTapFocus = null,
        _subscriptionGroupsFocus = focusNode;

  customizeApp(BuildContext context) {
    if (getDeviceType() == DeviceType.phone) {
      showDialog(
          animationStyle: AppMotion.dialogStyle(context),
          context: context,
          useRootNavigator: false,
          builder: (context) => Dialog.fullscreen(
              child: Scaffold(
                  appBar: AppBar(
                      title: Text(
                          AppLocalizations.of(context)!.phoneNavigationTitle)),
                  body: const AppCustomizer())));
      return;
    }
    showDialog(
        animationStyle: AppMotion.dialogStyle(context),
        barrierDismissible: true,
        useRootNavigator: false,
        context: context,
        builder: (context) => const AlertDialog(
            content: SizedBox(width: 300, child: AppCustomizer())));
  }

  customRydInstanceDialog(BuildContext context) async {
    SettingsCubit cubit = context.read<SettingsCubit>();
    final controller =
        TextEditingController(text: cubit.state.returnYoutubeDislikeUrl);
    final formKey = GlobalKey<FormState>();

    var locals = AppLocalizations.of(context)!;
    String? newUrl = await showDialog<String>(
        animationStyle: AppMotion.dialogStyle(context),
        context: context,
        useRootNavigator: false,
        builder: (BuildContext context) => Dialog(
              child: Form(
                key: formKey,
                child: SizedBox(
                  width: 400,
                  child: Padding(
                    padding: const EdgeInsets.all(8.0),
                    child: Column(
                      mainAxisSize: MainAxisSize.min,
                      mainAxisAlignment: MainAxisAlignment.center,
                      children: <Widget>[
                        const Text('URL'),
                        const SizedBox(
                          height: 10,
                        ),
                        Text(locals.rydCustomInstanceDescription),
                        TextFormField(
                          validator: (value) {
                            if (value == null || value.trim().isEmpty) {
                              return null;
                            }
                            final trimmed = value.trim();
                            if (!trimmed.startsWith("http://") &&
                                !trimmed.startsWith("https://")) {
                              return locals.returnYoutubeUrlValidation;
                            }

                            return null;
                          },
                          controller: controller,
                          autocorrect: false,
                          enableSuggestions: false,
                          enableIMEPersonalizedLearning: false,
                        ),
                        Row(
                          mainAxisAlignment: MainAxisAlignment.end,
                          children: [
                            TextButton(
                              onPressed: () {
                                Navigator.of(context).pop();
                              },
                              child: Text(locals.cancel),
                            ),
                            TextButton(
                              onPressed: () async {
                                if (formKey.currentState!.validate()) {
                                  Navigator.of(context).pop(controller.text);
                                }
                              },
                              child: Text(locals.add),
                            ),
                          ],
                        ),
                      ],
                    ),
                  ),
                ),
              ),
            ));

    if (newUrl != null) {
      newUrl = newUrl.trim();
      if (newUrl.isNotEmpty && !newUrl.endsWith("/")) {
        newUrl += "/";
      }

      cubit.setReturnYoutubeDislikeUrl(newUrl);
    }
  }

  List<String> getCategories(BuildContext context) {
    var locals = AppLocalizations.of(context)!;
    return [
      locals.popular,
      locals.trending,
      locals.subscriptions,
      locals.playlists,
      locals.history
    ];
  }

  searchCountry(BuildContext context, SettingsState controller) {
    var locals = AppLocalizations.of(context)!;
    var cubit = context.read<SettingsCubit>();
    var colors = Theme.of(context).colorScheme;

    SelectList.show(context,
        values: countryCodes.map((e) => e.name).toList(),
        value: controller.country.name,
        searchFilter: (filter, value) =>
            value.toLowerCase().contains(filter.toLowerCase()),
        itemBuilder: (value, selected) => Text(
              value,
              style: TextStyle(color: selected ? colors.primary : null),
            ),
        onSelect: cubit.selectCountry,
        title: locals.selectBrowsingCountry);
  }

  openVideoFilterSettings(BuildContext context) {
    AutoRouter.of(context).push(const VideoFilterSettingsRoute());
  }

  openSearchHistorySettings(BuildContext context) {
    AutoRouter.of(context).push(const SearchHistorySettingsRoute());
  }

  openDearrowSettings(BuildContext context) {
    AutoRouter.of(context).push(const DeArrowSettingsRoute());
  }

  @override
  Widget build(BuildContext context) {
    ColorScheme colorScheme = Theme.of(context).colorScheme;
    var locals = AppLocalizations.of(context)!;
    SettingsThemeData theme = settingsTheme(colorScheme);

    return Scaffold(
      appBar: AppBar(
        title: Text(locals.browsing),
      ),
      body: SafeArea(child:
          BlocBuilder<SettingsCubit, SettingsState>(builder: (context, state) {
        var cubit = context.read<SettingsCubit>();
        var filterCount = db.getAllFilters().length;
        return DefaultTabController(
          length: 2,
          child: SettingsList(
            lightTheme: theme,
            darkTheme: theme,
            sections: [
              SettingsSection(
                tiles: [
                  SettingsTile.navigation(
                    leading: const Icon(Icons.auto_awesome_outlined),
                    title: Text(locals.localRecommendations),
                    description: Text(locals.recommendationLearningHint),
                    onPressed: showRecommendationSettings,
                  ),
                  CustomSettingsTile(
                    child: SwitchListTile.adaptive(
                      key: const ValueKey('refresh-on-active-tab-tap'),
                      focusNode: _refreshOnActiveTabTapFocus,
                      contentPadding:
                          const EdgeInsetsDirectional.only(start: 24, end: 8),
                      secondary: const Icon(Icons.refresh),
                      title: Text(locals.refreshOnActiveTabTap),
                      subtitle: Text(locals.refreshOnActiveTabTapDescription),
                      value: state.refreshOnActiveTabTap,
                      onChanged: cubit.setRefreshOnActiveTabTap,
                    ),
                  ),
                  SettingsTile(
                    leading: const Icon(Icons.public),
                    title: Text(locals.country),
                    value: Text(state.country.name),
                    onPressed: (ctx) => searchCountry(ctx, state),
                  ),
                  SettingsTile(
                    leading: const Icon(Icons.app_settings_alt),
                    title: Text(locals.customizeAppLayout),
                    value: Text((getDeviceType() == DeviceType.phone
                            ? state.phoneNavigation.bottom
                                .map((item) => item.label(locals))
                            : state.appLayout
                                .where((e) => e.route != null)
                                .map((e) => e.getLabel(locals)))
                        .join(', ')),
                    onPressed: (ctx) => customizeApp(ctx),
                  ),
                  SettingsTile.navigation(
                    leading: const Icon(Icons.library_music_outlined),
                    title: Text(locals.customizeMusicLayout),
                    onPressed: MusicLayoutEditor.open,
                  ),
                  SettingsTile.navigation(
                    leading: const Icon(Icons.tab_outlined),
                    title: Text(locals.homeTabs),
                    description: Text(locals.homeTabsDescription),
                    onPressed: (ctx) => Navigator.of(ctx).push(
                      MaterialPageRoute<void>(
                        builder: (_) => const HomeTabsEditorScreen(),
                      ),
                    ),
                  ),
                  SettingsTile.switchTile(
                    leading: const Icon(Icons.self_improvement_outlined),
                    title: Text(locals.distractionFreeMode),
                    description: Text(locals.distractionFreeModeDescription),
                    initialValue: state.distractionFreeMode,
                    onToggle: cubit.setDistractionFreeMode,
                  ),
                  SettingsTile.switchTile(
                    leading: const Icon(Icons.chat_bubble_outline),
                    title: Text(locals.hideCommentsByDefault),
                    description: Text(locals.hideCommentsByDefaultDescription),
                    initialValue: state.hideCommentsByDefault,
                    onToggle: cubit.setHideCommentsByDefault,
                  ),
                  SettingsTile(
                    leading: const Icon(Icons.language),
                    title: Text(locals.appLanguage),
                    value: Text(
                        cubit.getLocaleDisplayName() ?? locals.followSystem),
                    onPressed: showAppLanguagePicker,
                  ),
                  SettingsTile.navigation(
                    leading: const Icon(Icons.manage_search),
                    title: Text(locals.searchHistory),
                    description: Text(state.useSearchHistory
                        ? locals.enabled
                        : locals.searchHistoryDescription),
                    onPressed: (context) => openSearchHistorySettings(context),
                  ),
                  const CustomSettingsTile(child: _MusicOnlineRecentsTile()),
                  SettingsTile.navigation(
                    leading: const Icon(Icons.rule_sharp),
                    title: Text(locals.videoFilters),
                    description: Text(
                        '${locals.videoFiltersSettingTileDescriptions}${filterCount > 0 ? '\n${locals.nFilters(filterCount)}' : ''}'),
                    onPressed: openVideoFilterSettings,
                  ),
                  SettingsTile.navigation(
                    leading: const Icon(Icons.filter_alt_outlined),
                    title: Text(locals.communityFilters),
                    description: Text(locals.communityFiltersSummary),
                    onPressed: showCommunityFilterSettings,
                  ),
                  SettingsTile.switchTile(
                    leading: const Icon(Icons.visibility_off_outlined),
                    title: Text(locals.hideWatchedSubscriptions),
                    description:
                        Text(locals.hideWatchedSubscriptionsDescription),
                    initialValue: state.hideWatchedSubscriptions,
                    onToggle: cubit.setHideWatchedSubscriptions,
                  ),
                  CustomSettingsTile(
                    child: SwitchListTile.adaptive(
                      key: const ValueKey('show-subscription-groups'),
                      focusNode: _subscriptionGroupsFocus,
                      contentPadding:
                          const EdgeInsetsDirectional.only(start: 24, end: 8),
                      secondary: const Icon(Icons.folder_outlined),
                      title: Text(locals.showSubscriptionGroups),
                      subtitle: Text(locals.showSubscriptionGroupsDescription),
                      value: state.showSubscriptionGroups,
                      onChanged: cubit.setShowSubscriptionGroups,
                    ),
                  ),
                  SettingsTile.navigation(
                    leading: const Icon(Icons.adjust),
                    title: const Text('DeArrow'),
                    description: Text(state.dearrow
                        ? locals.enabled
                        : locals.deArrowSettingDescription),
                    onPressed: openDearrowSettings,
                  ),
                ],
              ),
              SettingsSection(
                  title: const Text('Return YouTube Dislike'),
                  tiles: [
                    SettingsTile.switchTile(
                      leading: const Icon(Icons.thumb_down),
                      title: Text(locals.enabled),
                      description:
                          Text(locals.returnYoutubeDislikeDataDisclosure),
                      initialValue: state.useReturnYoutubeDislike,
                      onToggle: cubit.toggleReturnYoutubeDislike,
                    ),
                    SettingsTile(
                      enabled: state.useReturnYoutubeDislike,
                      leading: const Icon(Icons.network_ping),
                      title: Text(locals.rydCustomInstance),
                      description: Text(
                          '${state.returnYoutubeDislikeUrl.isNotEmpty ? '${locals.currentServer(state.returnYoutubeDislikeUrl)}\n' : ''}${locals.rydCustomInstanceDescription}'),
                      onPressed: (context) => customRydInstanceDialog(context),
                    )
                  ])
            ],
          ),
        );
      })),
    );
  }
}

class _MusicOnlineRecentsTile extends StatelessWidget {
  const _MusicOnlineRecentsTile();

  @override
  Widget build(BuildContext context) {
    final app = context.watch<AppCubit?>();
    final session = app?.state;
    final database = db;
    final locals = AppLocalizations.of(context)!;

    bool current() {
      if (!context.mounted ||
          app == null ||
          session == null ||
          app.isClosed ||
          !identical(db, database)) {
        return false;
      }
      final active = app.state;
      return !active.globalLoading &&
          !active.sessionRecoveryRequired &&
          active.profileId == session.profileId &&
          database.profileId == session.profileId &&
          active.sessionRevision == session.sessionRevision;
    }

    SettingsTile tile(
            {bool enabled = false, Future<void> Function(bool)? onToggle}) =>
        SettingsTile.switchTile(
          key: const ValueKey('music-online-recents-setting'),
          leading: const Icon(Icons.history),
          title: Text(locals.musicSearchRecentTitle),
          description: Text(locals.musicSearchRecentDescription),
          initialValue: enabled,
          enabled: onToggle != null,
          onToggle: onToggle,
        );

    if (session == null || !current()) return tile();
    final recents = MusicOnlineRecents.forProfile(database, session.profileId);
    return ListenableBuilder(
      listenable: recents,
      builder: (context, _) => tile(
        enabled: recents.enabled,
        onToggle: (enabled) async {
          if (!current()) return;
          try {
            await recents.setEnabled(enabled, isCurrent: current);
          } catch (_) {
            if (context.mounted && current()) {
              ScaffoldMessenger.maybeOf(context)
                  ?.showSnackBar(SnackBar(content: Text(locals.error)));
            }
          }
        },
      ),
    );
  }
}
