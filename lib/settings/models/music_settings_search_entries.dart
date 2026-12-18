import 'package:flutter/foundation.dart';
import 'package:flutter/widgets.dart';

import '../../l10n/generated/app_localizations.dart';
import '../../music/views/components/music_screen_privacy.dart';
import '../views/screens/instances.dart';
import '../views/screens/music_settings.dart';
import 'instance_activity_preferences.dart';
import 'music_settings_group.dart';
import 'settings_search_entry.dart';

List<SettingsSearchEntry> musicSettingsSearchEntries(
  AppLocalizations locals, {
  required bool television,
  required TextDirection direction,
  required bool showTransitionDuration,
  bool showVolumeRise = false,
  bool showReplayGain = false,
  bool showDownloadFolder = false,
}) {
  final android = !kIsWeb && defaultTargetPlatform == TargetPlatform.android;
  final rtl = direction == TextDirection.rtl;
  const playback = MusicSettingsGroup.playbackAndSound;
  const queue = MusicSettingsGroup.queueAndControls;
  const appearance = MusicSettingsGroup.playerAppearance;
  const library = MusicSettingsGroup.libraryAndPrivacy;
  const downloads = MusicSettingsGroup.downloadsAndStorage;

  SettingsSearchEntry setting(
    MusicSettingsGroup group,
    String id,
    String title, {
    String? description,
    List<String> keywords = const [],
  }) =>
      SettingsSearchEntry(
        id: id,
        title: title,
        category: '${locals.music} · ${group.title(locals)}',
        description: description,
        keywords: [locals.ytMusicSettings, ...keywords],
        destination: (_, focusNode) => MusicSettingsScreen(
          television: television,
          initialGroup: group,
          focusedSetting: id,
          settingFocusNode: focusNode,
        ),
      );

  SettingsSearchEntry instanceEditor(String id, String title,
          InstanceActivity activity, MusicSettingsGroup group) =>
      SettingsSearchEntry(
        id: id,
        title: title,
        category: '${locals.music} · ${group.title(locals)}',
        keywords: [locals.ytMusicSettings, locals.instances],
        destination: (_, __) =>
            InstancesScreen(television: television, activity: activity),
      );

  final songTapOptions = [
    locals.musicSongTapCollection,
    locals.musicSongTapSongOnly,
    locals.musicSongTapAllSongs,
    locals.musicSongTapAlbum,
    locals.musicSongTapArtist,
    locals.musicSongTapGenre,
  ];

  return [
    SettingsSearchEntry(
      id: 'music-settings',
      title: locals.music,
      category: locals.settings,
      description: television
          ? locals.musicSettingsSummaryWithoutDownloads
          : locals.musicSettingsSummary,
      keywords: [locals.ytMusicSettings],
      destination: (_, __) => MusicSettingsScreen(television: television),
    ),
    instanceEditor('music-instance-setting', locals.musicSettingsInstance,
        InstanceActivity.music, playback),
    setting(playback, 'music-streaming-quality-setting',
        locals.musicStreamingQualitySetting,
        keywords: [
          locals.musicAudioQualityDataSaver,
          locals.musicAudioQualityHighest,
        ]),
    if (showReplayGain) ...[
      setting(playback, 'music-replaygain-setting', locals.musicReplayGain,
          description: locals.musicReplayGainHelp,
          keywords: [locals.settingsSearchReplayGainKeywords]),
      setting(playback, 'music-preamp-setting', locals.musicTaggedPreamp,
          keywords: [locals.settingsSearchPreampKeywords]),
      setting(
          playback, 'music-untagged-preamp-setting', locals.musicUntaggedPreamp,
          keywords: [locals.settingsSearchPreampKeywords]),
    ],
    setting(playback, 'music-audio-focus-return-setting',
        locals.musicAudioFocusReturnSetting,
        keywords: [
          locals.settingsSearchAudioFocusKeywords,
          locals.musicAudioFocusStayPaused,
        ]),
    if (android)
      setting(
          playback, 'music-volume-zero-setting', locals.musicVolumeZeroSetting,
          description: locals.musicVolumeZeroPauseHelp,
          keywords: [locals.settingsSearchZeroVolumeKeywords]),
    if (android && showVolumeRise)
      setting(
          playback, 'music-volume-rise-setting', locals.musicVolumeRiseSetting,
          description: locals.musicVolumeRiseHelp,
          keywords: [locals.settingsSearchZeroVolumeKeywords]),
    setting(playback, 'music-reconnect-setting', locals.musicReconnectSetting,
        keywords: [
          locals.settingsSearchReconnectKeywords,
          locals.musicReconnectAuto,
          locals.musicReconnectManual,
        ]),
    if (android) ...[
      setting(playback, 'music-bluetooth-reconnect-setting',
          locals.musicBluetoothReconnectSetting,
          description: locals.musicBluetoothReconnectHelp),
      if (!television)
        setting(playback, 'music-wired-headset-autoplay-setting',
            locals.musicWiredHeadsetAutoplay,
            description: locals.musicWiredHeadsetAutoplayHelp),
      setting(playback, 'music-task-removal-setting',
          locals.musicTaskRemovalSetting,
          description: locals.musicTaskRemovalKeepPlayingHelp,
          keywords: [locals.settingsSearchTaskRemovalKeywords]),
      setting(playback, 'music-audio-offload-setting',
          locals.musicAudioOffloadSetting,
          description: locals.musicAudioOffloadWhenSupportedHelp),
      setting(playback, 'music-android-notifications-setting',
          locals.musicAndroidNotificationSettings,
          description: locals.musicAndroidNotificationSettingsHelp,
          keywords: [locals.notifications]),
      setting(playback, 'music-android-battery-setting',
          locals.musicAndroidBatterySettings,
          description: locals.musicAndroidBatterySettingsHelp),
    ],
    setting(playback, 'music-transition-setting', locals.musicTransitionSetting,
        description: locals.musicTransitionCrossfadeHelp,
        keywords: [
          locals.musicTransitionCrossfade,
          locals.musicTransitionFade,
          locals.musicTransitionPause,
          locals.musicTransitionSeamless,
        ]),
    if (showTransitionDuration) ...[
      setting(playback, 'music-transition-duration-setting',
          locals.musicTransitionDuration,
          keywords: [
            locals.musicTransitionCrossfade,
            locals.musicTransitionFade,
            locals.musicTransitionPause,
          ]),
      setting(playback, 'music-preserve-album-transitions-setting',
          locals.musicPreserveAlbumTransitions,
          description: locals.musicPreserveAlbumTransitionsHelp),
    ],
    setting(playback, 'music-manual-ready-crossfade-setting',
        locals.musicManualReadyCrossfade,
        description: locals.musicManualReadyCrossfadeHelp,
        keywords: [
          locals.musicTransitionSetting,
          locals.musicTransitionCrossfade,
          locals.settingsSearchManualCrossfadeKeywords
        ]),
    setting(playback, 'music-manual-loading-crossfade-setting',
        locals.musicManualLoadingCrossfade,
        description: locals.musicManualLoadingCrossfadeHelp,
        keywords: [
          locals.musicTransitionSetting,
          locals.musicTransitionCrossfade,
          locals.settingsSearchManualCrossfadeKeywords
        ]),
    setting(
        queue, 'music-song-tap-queue-setting', locals.musicSongTapQueueSetting,
        description: locals.musicSongTapDeviceScopeHelp,
        keywords: songTapOptions),
    setting(queue, 'music-collection-detail-song-tap-setting',
        locals.musicCollectionDetailSongTapSetting,
        description: locals.musicSongTapDeviceScopeHelp,
        keywords: [
          locals.musicCollectionDetailSongTapInherit,
          ...songTapOptions
        ]),
    setting(
        queue, 'music-similar-radio-setting', locals.musicSimilarRadioSetting,
        description: locals.musicSimilarRadioHelp),
    setting(queue, 'music-retain-shuffle-on-song-tap-setting',
        locals.musicRetainShuffleOnSongTap,
        description: locals.musicRetainShuffleOnSongTapHelp),
    setting(queue, 'music-skip-unavailable-setting',
        locals.musicUnavailableSongSetting,
        description: locals.musicUnavailableSongHelp,
        keywords: [
          locals.musicFindAndPlayAnotherVersion,
          locals.musicSkipToNextSong
        ]),
    setting(
        queue, 'music-queue-prefetch-setting', locals.musicQueuePrefetchSetting,
        description: locals.musicQueuePrefetchHelp),
    setting(
        queue, 'music-browse-preload-setting', locals.musicBrowsePreloadSetting,
        description: locals.musicBrowsePreloadHelp),
    setting(queue, 'music-browse-openings-preload-setting',
        locals.musicBrowseOpeningsPreloadSetting,
        description: locals.musicBrowseOpeningsPreloadHelp),
    if (android)
      setting(queue, 'music-browse-companion-openings-preload-setting',
          locals.musicBrowseCompanionOpeningsPreloadSetting,
          description: locals.musicBrowseCompanionOpeningsPreloadHelp,
          keywords: [locals.mediaCompanionHosts]),
    if (android)
      setting(queue, 'music-paused-preload-setting',
          locals.preloadPausedMusicSetting,
          description: locals.preloadPausedMusicHelp,
          keywords: [locals.preloadPausedMusicPrerequisites]),
    setting(queue, 'music-remember-queue-after-restart-setting',
        locals.musicRememberQueueAfterRestartSetting,
        description: locals.musicRememberQueueAfterRestartHelp,
        keywords: [locals.settingsSearchRememberQueueKeywords]),
    setting(queue, 'music-previous-track-policy-setting',
        locals.musicPreviousTrackPolicy,
        keywords: [
          locals.musicPreviousTrackAlways,
          locals.musicPreviousTrackRestart,
        ]),
    setting(queue, 'music-pause-at-repeat-setting', locals.musicPauseAtRepeat,
        description: locals.musicPauseAtRepeatHelp),
    setting(queue, 'music-keep-paused-on-skip-setting',
        locals.musicKeepPausedOnSkip),
    setting(appearance, 'music-now-playing-style-setting',
        locals.musicNowPlayingStyle,
        keywords: [
          locals.musicNowPlayingClassic,
          locals.musicNowPlayingLargeArtwork,
          locals.musicNowPlayingCompact,
        ]),
    setting(appearance, 'music-player-background-setting',
        locals.musicPlayerBackground,
        keywords: [
          locals.musicPlayerBackgroundArtwork,
          locals.musicPlayerBackgroundSolid,
          locals.musicPlayerBackgroundGradient,
          locals.musicPlayerBackgroundMovingArtwork,
        ]),
    setting(
        appearance, 'music-scrubber-style-setting', locals.musicScrubberStyle,
        keywords: [
          locals.settingsSearchScrubberKeywords,
          locals.musicScrubberWave,
        ]),
    if (!television) ...[
      setting(appearance, 'music-mini-player-layout-setting',
          locals.musicMiniPlayerLayout,
          keywords: [
            locals.musicMiniPlayerCompact,
            locals.musicMiniPlayerTransport,
          ]),
      setting(appearance, 'music-mini-player-shortcut-setting',
          locals.musicMiniPlayerShortcut,
          keywords: [
            locals.musicMiniPlayerNext,
            locals.musicMiniPlayerRepeat,
            locals.musicShuffle,
          ]),
      setting(appearance, 'music-mini-player-lyrics-setting',
          locals.musicMiniPlayerLyrics,
          description: locals.musicMiniPlayerLyricsHelp),
      setting(
          appearance, 'music-artwork-swipe-setting', locals.musicArtworkSwipe),
      setting(appearance, 'music-artwork-double-tap-seek-setting',
          locals.musicArtworkDoubleTapSeek,
          description: locals.musicArtworkDoubleTapSeekHelp),
      setting(appearance, 'music-song-swipe-end-setting',
          rtl ? locals.musicSongRowSwipeLeft : locals.musicSongRowSwipeRight,
          keywords: [locals.playNext, locals.addToQueueList]),
      setting(appearance, 'music-song-swipe-start-setting',
          rtl ? locals.musicSongRowSwipeRight : locals.musicSongRowSwipeLeft,
          keywords: [locals.playNext, locals.addToQueueList]),
    ],
    setting(appearance, 'music-cover-corners-setting', locals.musicCoverCorners,
        keywords: [
          locals.musicCoverCornersRounded,
          locals.musicCoverCornersSquare,
        ]),
    setting(
        library, 'music-history-privacy-setting', locals.musicHistoryPrivacy,
        keywords: [
          locals.settingsSearchHistoryPrivacyKeywords,
          locals.musicHistoryPauseRecording,
          locals.musicHistoryRecommendationLearning,
        ]),
    setting(library, 'route-rss-by-media-type', locals.rssFeedRouting,
        description: locals.rssFeedRoutingHelp, keywords: [locals.podcasts]),
    setting(
        library, 'music-starter-artists-setting', locals.musicStarterArtists,
        description: locals.musicStarterArtistsHint),
    if (supportsMusicScreenPrivacy)
      setting(library, 'music-screen-privacy-setting',
          locals.musicScreenPrivacySetting,
          description: locals.musicScreenPrivacyHelp),
    setting(library, 'music-lrclib-setting', locals.musicLrclibSetting,
        description: locals.musicLrclibSettingHelp),
    setting(library, 'music-community-cover-setting',
        locals.musicCommunityCoverSetting,
        description: locals.musicCommunityCoverSettingHelp),
    setting(library, 'music-artwork-cache-setting', locals.musicArtworkCache,
        description: locals.musicArtworkCacheHint,
        keywords: [
          locals.musicArtworkCacheLimit,
          locals.musicArtworkCacheClear,
        ]),
    if (android) ...[
      setting(library, 'music-device-artwork-cache-setting',
          locals.musicDeviceArtworkCache,
          description: locals.musicDeviceArtworkCacheHint),
      setting(library, 'music-notification-artwork-cache-setting',
          locals.musicNotificationArtworkCache,
          description: locals.musicNotificationArtworkCacheHint),
    ],
    setting(library, 'device-music-artwork-loading-setting',
        locals.deviceMusicArtworkLoading,
        description: locals.deviceMusicArtworkLoadingHelp),
    setting(library, 'device-music-artwork-source-setting',
        locals.deviceMusicArtworkSource,
        description: locals.deviceMusicArtworkPreferFolderHelp,
        keywords: [locals.deviceMusicArtworkEmbeddedOnly]),
    setting(library, 'device-music-artwork-quality-setting',
        locals.deviceMusicArtworkQuality),
    setting(library, 'device-music-artwork-crop-setting',
        locals.deviceMusicArtworkFit,
        keywords: [
          locals.deviceMusicArtworkFill,
          locals.deviceMusicArtworkFitWhole,
        ]),
    setting(downloads, 'music-download-format-setting',
        locals.musicDownloadFormatSetting,
        description: locals.musicDownloadOpusHelp,
        keywords: [locals.musicDownloadOpusBestQuality]),
    if (showDownloadFolder)
      setting(downloads, 'music-download-folder-setting', locals.downloadFolder,
          description: locals.downloadFolderSummary),
    instanceEditor(
        'music-downloads-instance-setting',
        locals.musicSettingsDownloadsInstance,
        InstanceActivity.downloads,
        downloads),
  ];
}
