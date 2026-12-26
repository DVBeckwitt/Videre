import 'package:flutter/foundation.dart';

import 'package:clipious/content_filter/community_filter.dart';
import 'package:clipious/l10n/generated/app_localizations.dart';
import 'package:clipious/settings/models/db/settings.dart'
    show hideSuggestedVideosSettingName;
import 'package:clipious/settings/models/search_history_control.dart';
import 'package:clipious/settings/models/settings_search_entry.dart';
import 'package:clipious/settings/views/screens/app_updates.dart';
import 'package:clipious/settings/views/components/community_filter_choice.dart';
import 'package:clipious/settings/views/components/video_preload_setting.dart';
import 'package:clipious/settings/views/screens/browsing.dart';
import 'package:clipious/settings/views/screens/community_filter_settings.dart';
import 'package:clipious/settings/views/screens/instances.dart';
import 'package:clipious/settings/views/screens/network_proxy.dart';
import 'package:clipious/settings/views/screens/playback_sync_settings.dart';
import 'package:clipious/settings/views/screens/search_history_settings.dart';
import 'package:clipious/settings/views/screens/sponsor_block_settings.dart';
import 'package:clipious/settings/views/screens/video_left_hold.dart';
import 'package:clipious/settings/views/tv/screens/search_history_settings.dart';
import 'package:clipious/settings/views/tv/screens/sponsor_block_settings.dart';
import 'package:clipious/videos/models/sponsor_segment_types.dart';

List<SettingsSearchEntry> generalSettingsSearchEntries(
  AppLocalizations locals, {
  required bool television,
}) {
  return [
    SettingsSearchEntry(
      id: 'app-updates',
      title: locals.appUpdates,
      category: locals.settings,
      description: locals.appUpdatesSummary,
      keywords: [
        locals.appUpdatesAutomatic,
        locals.version,
        locals.releaseNotes
      ],
      destination: (_, focusNode) =>
          AppUpdatesScreen(television: television, focusNode: focusNode),
    ),
    SettingsSearchEntry(
      id: hideSuggestedVideosSettingName,
      title: locals.hideSuggestedVideos,
      category: locals.browsing,
      description: television
          ? locals.hideSuggestedVideosTvDescription
          : locals.hideSuggestedVideosDescription,
      keywords: [
        locals.recommended,
        locals.distractionFreeMode,
        locals.addRecommendedToQueue,
        'Watch',
        'recommendations',
        'suggestions',
      ],
      destination: (_, focusNode) =>
          WatchSuggestionsSetting(focusNode: focusNode, television: television),
    ),
    if (!television)
      SettingsSearchEntry(
        id: 'refresh-on-active-tab-tap',
        title: locals.refreshOnActiveTabTap,
        category: locals.browsing,
        description: locals.refreshOnActiveTabTapDescription,
        keywords: [locals.homeTabs],
        destination: (_, focusNode) =>
            BrowsingSettingsScreen.focused(focusNode),
      ),
    if (!television)
      SettingsSearchEntry(
        id: 'show-subscription-groups',
        title: locals.showSubscriptionGroups,
        category: locals.browsing,
        description: locals.showSubscriptionGroupsDescription,
        keywords: [
          locals.subscriptionGroupsManage,
          locals.hideSubscriptionGroups
        ],
        destination: (_, focusNode) =>
            BrowsingSettingsScreen.subscriptionGroups(focusNode),
      ),
    if (!television &&
        !kIsWeb &&
        defaultTargetPlatform == TargetPlatform.android)
      SettingsSearchEntry(
        id: 'video-paused-preload-setting',
        title: locals.preloadPausedVideoSetting,
        category: locals.videoPlayer,
        description: locals.preloadPausedVideoHelp,
        keywords: [locals.preloadPausedVideoPrerequisites],
        destination: (_, focusNode) =>
            VideoPreloadSetting.searchPage(focusNode),
      ),
    if (!television)
      SettingsSearchEntry(
        id: 'video-left-hold',
        title: locals.videoLeftHold,
        category: locals.videoPlayer,
        description: locals.videoLeftHoldDescription,
        keywords: [
          locals.seeking,
          locals.videoRewindHoldIndicator('2'),
          locals.videoLeftHoldFastForward,
        ],
        destination: (_, focusNode) =>
            VideoLeftHoldSettingsScreen(focusNode: focusNode),
      ),
    if (!television)
      SettingsSearchEntry(
        id: 'video-rewind-audio',
        title: locals.videoRewindAudio,
        category: locals.videoPlayer,
        keywords: [locals.videoLeftHold, locals.seeking],
        destination: (_, focusNode) =>
            VideoLeftHoldSettingsScreen(rewindAudioFocusNode: focusNode),
      ),
    SettingsSearchEntry(
      id: 'instances',
      title: locals.instances,
      category: locals.settings,
      description: locals.instancesSummary,
      keywords: [
        locals.manageServers,
        locals.sharingInstance,
        locals.playbackBackupInstance,
        locals.playbackBackupInstanceBest,
      ],
      destination: (_, __) => InstancesScreen(television: television),
    ),
    SettingsSearchEntry(
      id: 'sync-playback-position',
      title: locals.playbackSyncTitle,
      category: locals.profiles,
      description: locals.playbackSyncSetupHelp,
      keywords: [
        locals.playbackSyncUrl,
        locals.playbackSyncJoin,
        locals.playbackSyncPairDevice
      ],
      destination: PlaybackSyncSettings.fromSearch,
    ),
    SettingsSearchEntry(
      id: 'instances-playback-recovery',
      title: locals.instancesPlaybackRecovery,
      category: locals.instances,
      keywords: [
        locals.playbackBackendRetries,
        locals.playbackReliability,
        locals.playbackBackupSharing,
      ],
      destination: (_, __) =>
          InstancesScreen(television: television, recovery: true),
    ),
    SettingsSearchEntry(
      id: 'sponsorblock-settings',
      title: 'SponsorBlock',
      category: '${locals.ytMusicSettings} · ${locals.videoPlayer}',
      description: locals.sponsorBlockSharedCategories,
      keywords: [
        locals.sponsorBlockDescription,
        for (final type in SponsorSegmentType.values)
          SponsorSegmentType.getLabel(type, locals),
      ],
      destination: (_, focusNode) => television
          ? TvSponsorBlockSettingsScreen.focused(focusNode)
          : SponsorBlockSettingsScreen.focused(focusNode),
    ),
    for (final control in SearchHistoryControl.values)
      SettingsSearchEntry(
        id: control.id,
        title: switch (control) {
          SearchHistoryControl.enable => locals.enableSearchHistory,
          SearchHistoryControl.clear => locals.clearSearchHistory,
        },
        category: locals.searchHistory,
        keywords: [
          locals.browsing,
          switch (control) {
            SearchHistoryControl.enable =>
              locals.settingsSearchEnableSearchHistoryKeywords,
            SearchHistoryControl.clear =>
              locals.settingsSearchClearSearchHistoryKeywords,
          },
        ],
        destination: (_, focusNode) => television
            ? TvSearchHistorySettingsScreen.focused(control, focusNode)
            : SearchHistorySettingsScreen.focused(control, focusNode),
      ),
    SettingsSearchEntry(
      id: NetworkProxyControl.enable.id,
      title: locals.networkProxyEnable,
      category: locals.networkProxy,
      description: locals.networkProxyDescription,
      destination: (_, focusNode) => NetworkProxySettingsScreen.focused(
        NetworkProxyControl.enable,
        focusNode,
      ),
    ),
    SettingsSearchEntry(
      id: NetworkProxyControl.orbot.id,
      title: locals.networkProxyOrbotPreset,
      category: locals.networkProxy,
      description: locals.networkProxyOrbotHelp,
      destination: (_, focusNode) => NetworkProxySettingsScreen.focused(
        NetworkProxyControl.orbot,
        focusNode,
      ),
    ),
    for (final rule in CommunityRule.values)
      SettingsSearchEntry(
        id: 'community-filter-${rule.name}',
        title: communityRuleLabel(locals, rule),
        category: locals.communityFilters,
        description: rule == CommunityRule.music
            ? locals.communityMusicScope
            : locals.communityYoutubeScope,
        keywords: [
          locals.communityFiltersSummary,
          locals.communityActionLabel,
          locals.communityActionHide,
        ],
        destination: (_, focusNode) => CommunityFilterSettingsScreen(
          tv: television,
          focusRule: rule,
          ruleFocusNode: focusNode,
        ),
      ),
  ];
}
