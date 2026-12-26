import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_bloc/flutter_bloc.dart';

import '../../../app/states/app.dart';
import '../../../downloads/models/music_download_format.dart';
import '../../../globals.dart';
import '../../../l10n/generated/app_localizations.dart';
import '../../../main.dart' show isTv;
import '../../../music/models/device_music_artwork_preferences.dart';
import '../../../music/models/music_background_playback.dart';
import '../../../music/models/music_cover_corners.dart';
import '../../../music/models/music_mini_player_preferences.dart';
import '../../../music/models/music_song_row_swipe_action.dart';
import '../../../music/models/music_song_tap_queue_scope.dart';
import '../../../music/models/music_player_appearance.dart';
import '../../../music/models/music_similar_radio_preferences.dart';
import '../../../music/models/song_transition.dart';
import '../../../music/services/music_community_cover_preferences.dart';
import '../../../music/services/music_lyrics_preferences.dart';
import '../../../music/views/components/music_history_privacy.dart';
import '../../../music/views/components/music_replay_gain_controls.dart';
import '../../../music/views/components/music_screen_privacy.dart';
import '../../../music/views/components/music_starter_artists.dart';
import '../../../player/models/music_audio_quality.dart';
import '../../../player/states/player.dart';
import '../../models/music_unavailable_song_action.dart';
import '../../../utils.dart' show selectKeyShortcuts;
import '../../models/db/settings.dart' show musicQueuePrefetchCounts;
import '../../models/music_settings_group.dart';
import '../../states/settings.dart';
import 'music_artwork_cache_settings.dart';

typedef _ChoiceTarget = ({String id, FocusNode? focusNode});

class MusicProviderSettings extends StatelessWidget {
  const MusicProviderSettings({
    super.key,
    this.group,
    this.focusedSetting,
    this.settingFocusNode,
    this.television,
  });

  final MusicSettingsGroup? group;
  final String? focusedSetting;
  final FocusNode? settingFocusNode;
  final bool? television;

  FocusNode? _focusFor(String setting) =>
      focusedSetting == setting ? settingFocusNode : null;

  _ChoiceTarget _choiceTarget(String id) =>
      (id: id, focusNode: _focusFor('$id-setting'));

  @override
  Widget build(BuildContext context) => Shortcuts(
        shortcuts: selectKeyShortcuts,
        // Retire the old group's selectors even if the new group has none.
        child: Builder(key: ValueKey(group), builder: _buildRows),
      );

  Widget _buildRows(BuildContext context) {
    final locals = AppLocalizations.of(context)!;
    final settings = context.read<SettingsCubit>();
    final appCubit = context.watch<AppCubit>();
    final app = appCubit.state;
    final database = db;
    bool canChangePreference() {
      if (!context.mounted || appCubit.isClosed || !identical(db, database)) {
        return false;
      }
      final current = appCubit.state;
      return database.profileId == app.profileId &&
          current.profileId == app.profileId &&
          current.sessionRevision == app.sessionRevision &&
          !current.globalLoading &&
          !current.sessionRecoveryRequired;
    }

    ValueChanged<bool>? onPreferenceChanged(Future<void> Function(bool) save) {
      if (!canChangePreference()) return null;
      return (enabled) async {
        if (!canChangePreference()) return;
        try {
          await save(enabled);
        } catch (_) {
          if (context.mounted && canChangePreference()) {
            ScaffoldMessenger.of(context)
                .showSnackBar(SnackBar(content: Text(locals.error)));
          }
        }
      };
    }

    Widget toggle(
      String id, {
      required IconData icon,
      required String title,
      String? help,
      required bool value,
      required Future<void> Function(bool) save,
    }) =>
        SwitchListTile(
          key: ValueKey(id),
          focusNode: _focusFor(id),
          secondary: Icon(icon),
          title: Text(title),
          subtitle: help == null ? null : Text(help),
          value: value,
          onChanged: onPreferenceChanged(save),
        );

    Widget providerToggle(
      String id, {
      required IconData icon,
      required String title,
      required String help,
      required ValueListenable<int> revision,
      required bool Function() read,
      required Future<void> Function(bool, {String? expectedProfileId}) write,
    }) =>
        ValueListenableBuilder<int>(
          valueListenable: revision,
          builder: (context, _, child) => toggle(
            id,
            icon: icon,
            title: title,
            help: help,
            value: database.profileId == app.profileId && read(),
            save: (value) => write(value, expectedProfileId: app.profileId),
          ),
        );

    Widget manualCrossfadeChoice({
      required String id,
      required String title,
      required String help,
      required int seconds,
      required Future<void> Function(int) save,
    }) =>
        _MusicChoice<int>(
          target: _choiceTarget(id),
          icon: Icons.multitrack_audio_rounded,
          title: title,
          dialogHelp: help,
          values: [
            manualCrossfadeOffSeconds,
            for (var value = minSongTransitionSeconds;
                value <= maxSongTransitionSeconds;
                value++)
              value,
          ],
          read: () => seconds,
          label: (value) => value == manualCrossfadeOffSeconds
              ? locals.musicQueuePrefetchOff
              : locals.musicTransitionSeconds(value),
          save: save,
        );

    String modeLabel(SongTransitionMode value) => switch (value) {
          SongTransitionMode.seamless => locals.musicTransitionSeamless,
          SongTransitionMode.pause => locals.musicTransitionPause,
          SongTransitionMode.fade => locals.musicTransitionFade,
          SongTransitionMode.crossfade => locals.musicTransitionCrossfade,
        };
    String songTapLabel(MusicSongTapQueueScope value) => switch (value) {
          MusicSongTapQueueScope.collection => locals.musicSongTapCollection,
          MusicSongTapQueueScope.songOnly => locals.musicSongTapSongOnly,
          MusicSongTapQueueScope.allSongs => locals.musicSongTapAllSongs,
          MusicSongTapQueueScope.album => locals.musicSongTapAlbum,
          MusicSongTapQueueScope.artist => locals.musicSongTapArtist,
          MusicSongTapQueueScope.genre => locals.musicSongTapGenre,
        };
    final rows = <Widget>[];
    if (group == null || group == MusicSettingsGroup.playbackAndSound) {
      final musicSound = context.read<PlayerCubit?>()?.musicSound;
      final playback = context.select((SettingsCubit cubit) {
        final state = cubit.state;
        return (
          mode: state.songTransitionMode,
          seconds: state.songTransitionSeconds,
          preserveAlbumTransitions: state.preserveAlbumTransitions,
          manualReadySeconds: state.manualReadyCrossfadeSeconds,
          manualLoadingSeconds: state.manualLoadingCrossfadeSeconds,
          quality: state.musicStreamingQuality,
          resumeAfterAudioFocusLoss: state.musicResumeAfterAudioFocusLoss,
          pauseAtZeroVolume: state.musicPauseAtZeroVolume,
          resumeOnVolumeRise: state.musicResumeOnVolumeRise,
          autoReconnect: state.musicAutoReconnect,
          resumeOnBluetoothReconnect: state.musicResumeOnBluetoothReconnect,
          taskRemoval: state.musicTaskRemoval,
          audioOffload: state.musicAudioOffload,
          wiredHeadsetAutoplay: state.musicWiredHeadsetAutoplay,
        );
      });
      rows.addAll([
        _MusicChoice<MusicStreamingQuality>(
          target: _choiceTarget('music-streaming-quality'),
          icon: Icons.high_quality_outlined,
          title: locals.musicStreamingQualitySetting,
          values: MusicStreamingQuality.values,
          read: () => playback.quality,
          label: (value) => switch (value) {
            MusicStreamingQuality.auto => locals.musicAudioQualityAuto,
            MusicStreamingQuality.dataSaver =>
              locals.musicAudioQualityDataSaver,
            MusicStreamingQuality.highest => locals.musicAudioQualityHighest,
          },
          save: settings.setMusicStreamingQuality,
        ),
        if (musicSound != null && musicSound.replayGainSupported)
          MusicReplayGainControls(
            key: const ValueKey('music-replaygain-setting'),
            controller: musicSound,
            isCurrent: canChangePreference,
            replayGainFocusNode: _focusFor('music-replaygain-setting'),
            preampFocusNode: _focusFor('music-preamp-setting'),
            untaggedPreampFocusNode: _focusFor('music-untagged-preamp-setting'),
          ),
        _MusicChoice<bool>(
          target: _choiceTarget('music-audio-focus-return'),
          icon: Icons.pause_circle_outline,
          title: locals.musicAudioFocusReturnSetting,
          values: const [true, false],
          read: () => playback.resumeAfterAudioFocusLoss,
          label: (resume) => resume
              ? locals.musicAudioFocusResume
              : locals.musicAudioFocusStayPaused,
          save: settings.setMusicResumeAfterAudioFocusLoss,
        ),
        if (!kIsWeb && defaultTargetPlatform == TargetPlatform.android)
          _MusicChoice<bool>(
            target: _choiceTarget('music-volume-zero'),
            icon: Icons.volume_off_outlined,
            title: locals.musicVolumeZeroSetting,
            values: const [false, true],
            read: () => playback.pauseAtZeroVolume,
            label: (pause) => pause
                ? locals.musicVolumeZeroPause
                : locals.musicVolumeZeroPlay,
            description: (pause) =>
                pause ? locals.musicVolumeZeroPauseHelp : null,
            save: settings.setMusicPauseAtZeroVolume,
          ),
        if (!kIsWeb &&
            defaultTargetPlatform == TargetPlatform.android &&
            playback.pauseAtZeroVolume)
          _MusicChoice<bool>(
            target: _choiceTarget('music-volume-rise'),
            icon: Icons.volume_up_outlined,
            title: locals.musicVolumeRiseSetting,
            values: const [false, true],
            read: () => playback.resumeOnVolumeRise,
            label: (resume) => resume
                ? locals.musicAudioFocusResume
                : locals.musicAudioFocusStayPaused,
            description: (resume) => resume ? locals.musicVolumeRiseHelp : null,
            save: settings.setMusicResumeOnVolumeRise,
          ),
        _MusicChoice<bool>(
          target: _choiceTarget('music-reconnect'),
          icon: Icons.sync_outlined,
          title: locals.musicReconnectSetting,
          values: const [true, false],
          read: () => playback.autoReconnect,
          label: (automatic) => automatic
              ? locals.musicReconnectAuto
              : locals.musicReconnectManual,
          save: settings.setMusicAutoReconnect,
        ),
        if (!kIsWeb && defaultTargetPlatform == TargetPlatform.android)
          _MusicChoice<bool>(
            target: _choiceTarget('music-bluetooth-reconnect'),
            icon: Icons.bluetooth_audio,
            title: locals.musicBluetoothReconnectSetting,
            values: const [false, true],
            read: () => playback.resumeOnBluetoothReconnect,
            label: (resume) => resume
                ? locals.musicAudioFocusResume
                : locals.musicAudioFocusStayPaused,
            description: (resume) =>
                resume ? locals.musicBluetoothReconnectHelp : null,
            save: settings.setMusicResumeOnBluetoothReconnect,
          ),
        _MusicChoice<SongTransitionMode>(
          target: _choiceTarget('music-transition'),
          icon: Icons.multitrack_audio_rounded,
          title: locals.musicTransitionSetting,
          subtitle: locals.musicTransitionSummary(modeLabel(playback.mode)),
          values: SongTransitionMode.values,
          read: () => playback.mode,
          label: modeLabel,
          description: (value) => value == SongTransitionMode.crossfade
              ? locals.musicTransitionCrossfadeHelp
              : null,
          save: settings.setSongTransitionMode,
        ),
        if (playback.mode != SongTransitionMode.seamless) ...[
          _MusicChoice<int>(
            target: _choiceTarget('music-transition-duration'),
            icon: Icons.timer_outlined,
            title: locals.musicTransitionDuration,
            values: [
              for (var value = minSongTransitionSeconds;
                  value <= maxSongTransitionSeconds;
                  value++)
                value
            ],
            read: () => playback.seconds,
            label: locals.musicTransitionSeconds,
            optionKey: (value) => ValueKey('music-transition-seconds-$value'),
            save: settings.setSongTransitionSeconds,
          ),
          toggle(
            'music-preserve-album-transitions-setting',
            icon: Icons.album_outlined,
            title: locals.musicPreserveAlbumTransitions,
            help: locals.musicPreserveAlbumTransitionsHelp,
            value: playback.preserveAlbumTransitions,
            save: settings.setPreserveAlbumTransitions,
          ),
        ],
        manualCrossfadeChoice(
          id: 'music-manual-ready-crossfade',
          title: locals.musicManualReadyCrossfade,
          help: locals.musicManualReadyCrossfadeHelp,
          seconds: playback.manualReadySeconds,
          save: settings.setManualReadyCrossfadeSeconds,
        ),
        manualCrossfadeChoice(
          id: 'music-manual-loading-crossfade',
          title: locals.musicManualLoadingCrossfade,
          help: locals.musicManualLoadingCrossfadeHelp,
          seconds: playback.manualLoadingSeconds,
          save: settings.setManualLoadingCrossfadeSeconds,
        ),
        if (!kIsWeb &&
            defaultTargetPlatform == TargetPlatform.android &&
            !(television ?? isTv))
          toggle(
            'music-wired-headset-autoplay-setting',
            icon: Icons.headphones_outlined,
            title: locals.musicWiredHeadsetAutoplay,
            help: locals.musicWiredHeadsetAutoplayHelp,
            value: playback.wiredHeadsetAutoplay,
            save: settings.setMusicWiredHeadsetAutoplay,
          ),
        if (!kIsWeb && defaultTargetPlatform == TargetPlatform.android) ...[
          _MusicChoice<MusicTaskRemoval>(
            target: _choiceTarget('music-task-removal'),
            icon: Icons.app_shortcut_outlined,
            title: locals.musicTaskRemovalSetting,
            values: MusicTaskRemoval.values,
            read: () => playback.taskRemoval,
            label: (value) => switch (value) {
              MusicTaskRemoval.stop => locals.musicTaskRemovalStop,
              MusicTaskRemoval.keepPlaying =>
                locals.musicTaskRemovalKeepPlaying,
            },
            description: (value) => value == MusicTaskRemoval.keepPlaying
                ? locals.musicTaskRemovalKeepPlayingHelp
                : null,
            save: settings.setMusicTaskRemoval,
          ),
          _MusicChoice<MusicAudioOffload>(
            target: _choiceTarget('music-audio-offload'),
            icon: Icons.battery_saver_outlined,
            title: locals.musicAudioOffloadSetting,
            values: MusicAudioOffload.values,
            read: () => playback.audioOffload,
            label: (value) => switch (value) {
              MusicAudioOffload.disabled => locals.musicAudioOffloadDisabled,
              MusicAudioOffload.whenSupported =>
                locals.musicAudioOffloadWhenSupported,
            },
            description: (value) => value == MusicAudioOffload.whenSupported
                ? locals.musicAudioOffloadWhenSupportedHelp
                : null,
            save: settings.setMusicAudioOffload,
          ),
          _MusicAndroidSettingsTile(
            key: const ValueKey('music-android-notifications-setting'),
            focusNode: _focusFor('music-android-notifications-setting'),
            method: 'openNotifications',
            icon: Icons.notifications_outlined,
            title: locals.musicAndroidNotificationSettings,
            description: locals.musicAndroidNotificationSettingsHelp,
            fallback: locals.musicAndroidNotificationSettingsFallback,
          ),
          _MusicAndroidSettingsTile(
            key: const ValueKey('music-android-battery-setting'),
            focusNode: _focusFor('music-android-battery-setting'),
            method: 'openBattery',
            icon: Icons.battery_charging_full_outlined,
            title: locals.musicAndroidBatterySettings,
            description: locals.musicAndroidBatterySettingsHelp,
            fallback: locals.musicAndroidBatterySettingsFallback,
          ),
        ],
      ]);
    }
    if (group == null || group == MusicSettingsGroup.queueAndControls) {
      final queue = context.select((SettingsCubit cubit) {
        final state = cubit.state;
        return (
          prefetchCount: state.musicQueuePrefetchCount,
          preloadWhileBrowsing: state.preloadMusicWhileBrowsing,
          preloadOpeningsWhileBrowsing: state.preloadMusicOpeningsWhileBrowsing,
          preloadCompanionOpeningsWhileBrowsing:
              state.preloadMusicCompanionOpeningsWhileBrowsing,
          canPreloadOpeningsWhileBrowsing:
              state.canPreloadMusicOpeningsWhileBrowsing,
          preloadPausedMusic: state.preloadPausedMusic,
          songTapScope: state.musicSongTapQueueScope,
          collectionDetailTapScope:
              state.musicCollectionDetailSongTapQueueScope,
          retainShuffle: state.musicRetainShuffleOnSongTap,
          previousTrack: state.musicPreviousTrackPolicy,
          pauseAtRepeat: state.musicPauseAtRepeat,
          keepPausedOnSkip: state.musicKeepPausedOnSkip,
          unavailableSongAction: state.musicUnavailableSongAction,
          rememberQueueAfterRestart: state.musicRememberQueueAfterRestart,
        );
      });
      rows.addAll([
        _MusicChoice<MusicSongTapQueueScope>(
          target: _choiceTarget('music-song-tap-queue'),
          icon: Icons.queue_music,
          title: locals.musicSongTapQueueSetting,
          values: MusicSongTapQueueScope.values,
          read: () => queue.songTapScope,
          label: songTapLabel,
          dialogHelp: locals.musicSongTapDeviceScopeHelp,
          save: settings.setMusicSongTapQueueScope,
        ),
        _MusicChoice<({MusicSongTapQueueScope? scope})>(
          target: _choiceTarget('music-collection-detail-song-tap'),
          icon: Icons.album_outlined,
          title: locals.musicCollectionDetailSongTapSetting,
          values: [
            (scope: null),
            for (final scope in MusicSongTapQueueScope.values) (scope: scope),
          ],
          read: () => (scope: queue.collectionDetailTapScope),
          label: (value) => switch (value.scope) {
            final scope? => songTapLabel(scope),
            null => locals.musicCollectionDetailSongTapInherit,
          },
          dialogHelp: locals.musicSongTapDeviceScopeHelp,
          optionKey: (value) => ValueKey(
              'music-collection-detail-song-tap-${value.scope?.name ?? 'inherit'}'),
          save: (value) =>
              settings.setMusicCollectionDetailSongTapQueueScope(value.scope),
        ),
        toggle(
          'music-retain-shuffle-on-song-tap-setting',
          icon: Icons.shuffle,
          title: locals.musicRetainShuffleOnSongTap,
          help: locals.musicRetainShuffleOnSongTapHelp,
          value: queue.retainShuffle,
          save: settings.setMusicRetainShuffleOnSongTap,
        ),
        providerToggle(
          'music-similar-radio-setting',
          icon: Icons.radio_outlined,
          title: locals.musicSimilarRadioSetting,
          help: locals.musicSimilarRadioHelp,
          revision: MusicSimilarRadioPreferences.revision,
          read: () => MusicSimilarRadioPreferences.enabled(db),
          write: (value, {expectedProfileId}) =>
              MusicSimilarRadioPreferences.setEnabled(db, value,
                  expectedProfileId: expectedProfileId),
        ),
        _MusicChoice<MusicUnavailableSongAction>(
          target: _choiceTarget('music-skip-unavailable'),
          icon: Icons.playlist_play,
          title: locals.musicUnavailableSongSetting,
          values: MusicUnavailableSongAction.values,
          read: () => queue.unavailableSongAction,
          label: (action) => switch (action) {
            MusicUnavailableSongAction.findAnotherVersion =>
              locals.musicFindAndPlayAnotherVersion,
            MusicUnavailableSongAction.skip => locals.musicSkipToNextSong,
          },
          dialogHelp: locals.musicUnavailableSongHelp,
          optionKey: (action) =>
              ValueKey('music-unavailable-song-${action.name}'),
          save: settings.setMusicUnavailableSongAction,
        ),
        _MusicChoice<int>(
          target: _choiceTarget('music-queue-prefetch'),
          icon: Icons.playlist_play_rounded,
          title: locals.musicQueuePrefetchSetting,
          dialogHelp: locals.musicQueuePrefetchHelp,
          values: musicQueuePrefetchCounts,
          read: () => queue.prefetchCount,
          label: (value) => value == 0
              ? locals.musicQueuePrefetchOff
              : locals.musicTrackCount(value),
          save: settings.setMusicQueuePrefetchCount,
        ),
        toggle(
          'music-browse-preload-setting',
          icon: Icons.manage_search,
          title: locals.musicBrowsePreloadSetting,
          help: queue.prefetchCount == 0
              ? '${locals.musicBrowsePreloadPaused}\n${locals.musicBrowsePreloadHelp}'
              : locals.musicBrowsePreloadHelp,
          value: queue.preloadWhileBrowsing,
          save: settings.setPreloadMusicWhileBrowsing,
        ),
        toggle(
          'music-browse-openings-preload-setting',
          icon: Icons.wifi,
          title: locals.musicBrowseOpeningsPreloadSetting,
          help: !queue.preloadWhileBrowsing || queue.prefetchCount == 0
              ? '${locals.musicBrowseOpeningsPreloadPaused}\n${locals.musicBrowseOpeningsPreloadHelp}'
              : locals.musicBrowseOpeningsPreloadHelp,
          value: queue.preloadOpeningsWhileBrowsing,
          save: settings.setPreloadMusicOpeningsWhileBrowsing,
        ),
        if (!kIsWeb && defaultTargetPlatform == TargetPlatform.android)
          toggle(
            'music-browse-companion-openings-preload-setting',
            icon: Icons.cloud_outlined,
            title: locals.musicBrowseCompanionOpeningsPreloadSetting,
            help: queue.canPreloadOpeningsWhileBrowsing
                ? locals.musicBrowseCompanionOpeningsPreloadHelp
                : '${locals.musicBrowseCompanionOpeningsPreloadPaused}\n${locals.musicBrowseCompanionOpeningsPreloadHelp}',
            value: queue.preloadCompanionOpeningsWhileBrowsing,
            save: settings.setPreloadMusicCompanionOpeningsWhileBrowsing,
          ),
        if (!kIsWeb && defaultTargetPlatform == TargetPlatform.android)
          toggle(
            'music-paused-preload-setting',
            icon: Icons.pause_circle_outline,
            title: locals.preloadPausedMusicSetting,
            help:
                '${locals.preloadPausedMusicHelp} ${locals.preloadPausedMusicPrerequisites}',
            value: queue.preloadPausedMusic,
            save: settings.setPreloadPausedMusic,
          ),
        toggle(
          'music-remember-queue-after-restart-setting',
          icon: Icons.queue_music,
          title: locals.musicRememberQueueAfterRestartSetting,
          help: locals.musicRememberQueueAfterRestartHelp,
          value: queue.rememberQueueAfterRestart,
          save: settings.setMusicRememberQueueAfterRestart,
        ),
        _MusicChoice<MusicPreviousTrackPolicy>(
          target: _choiceTarget('music-previous-track-policy'),
          icon: Icons.skip_previous_outlined,
          title: locals.musicPreviousTrackPolicy,
          values: MusicPreviousTrackPolicy.values,
          read: () => queue.previousTrack,
          label: (value) => switch (value) {
            MusicPreviousTrackPolicy.previousTrack =>
              locals.musicPreviousTrackAlways,
            MusicPreviousTrackPolicy.restartCurrentAfterThreshold =>
              locals.musicPreviousTrackRestart,
          },
          optionKey: (value) => ValueKey('music-previous-track-${value.name}'),
          save: settings.setMusicPreviousTrackPolicy,
        ),
        toggle(
          'music-pause-at-repeat-setting',
          icon: Icons.repeat_rounded,
          title: locals.musicPauseAtRepeat,
          help: locals.musicPauseAtRepeatHelp,
          value: queue.pauseAtRepeat,
          save: settings.setMusicPauseAtRepeat,
        ),
        toggle(
          'music-keep-paused-on-skip-setting',
          icon: Icons.pause_rounded,
          title: locals.musicKeepPausedOnSkip,
          value: queue.keepPausedOnSkip,
          save: settings.setMusicKeepPausedOnSkip,
        ),
      ]);
    }
    if (group == null || group == MusicSettingsGroup.playerAppearance) {
      rows.addAll([
        _MusicChoice<MusicNowPlayingStyle>(
          target: _choiceTarget('music-now-playing-style'),
          icon: Icons.dashboard_outlined,
          title: locals.musicNowPlayingStyle,
          values: MusicNowPlayingStyle.values,
          read: () => MusicNowPlayingStyle.forDatabase(db),
          label: (value) => switch (value) {
            MusicNowPlayingStyle.classic => locals.musicNowPlayingClassic,
            MusicNowPlayingStyle.largeArtwork =>
              locals.musicNowPlayingLargeArtwork,
            MusicNowPlayingStyle.compact => locals.musicNowPlayingCompact,
          },
          save: (value) => value.save(db),
        ),
        _MusicChoice<MusicPlayerBackground>(
          target: _choiceTarget('music-player-background'),
          icon: Icons.wallpaper_outlined,
          title: locals.musicPlayerBackground,
          values: MusicPlayerBackground.values,
          read: () => MusicPlayerBackground.forDatabase(db),
          label: (value) => switch (value) {
            MusicPlayerBackground.artwork =>
              locals.musicPlayerBackgroundArtwork,
            MusicPlayerBackground.solid => locals.musicPlayerBackgroundSolid,
            MusicPlayerBackground.gradient =>
              locals.musicPlayerBackgroundGradient,
            MusicPlayerBackground.movingArtwork =>
              locals.musicPlayerBackgroundMovingArtwork,
          },
          save: (value) => value.save(db),
        ),
        _MusicChoice<MusicScrubberStyle>(
          target: _choiceTarget('music-scrubber-style'),
          icon: Icons.linear_scale_outlined,
          title: locals.musicScrubberStyle,
          values: MusicScrubberStyle.values,
          read: () => MusicScrubberStyle.forDatabase(db),
          label: (value) => switch (value) {
            MusicScrubberStyle.gapped => locals.musicScrubberGapped,
            MusicScrubberStyle.continuous => locals.musicScrubberContinuous,
            MusicScrubberStyle.wave => locals.musicScrubberWave,
          },
          save: (value) => value.save(db),
        ),
        _MusicChoice<MusicCoverCorners>(
          target: _choiceTarget('music-cover-corners'),
          icon: Icons.crop_square_outlined,
          title: locals.musicCoverCorners,
          values: MusicCoverCorners.values,
          read: () => MusicCoverCorners.forDatabase(db),
          label: (corners) => switch (corners) {
            MusicCoverCorners.rounded => locals.musicCoverCornersRounded,
            MusicCoverCorners.square => locals.musicCoverCornersSquare,
          },
          save: (corners) => corners.save(db),
        ),
      ]);
      if (!(television ?? isTv)) {
        final (
          miniLayout,
          miniShortcut,
          miniLyrics,
          artworkSwipe,
          artworkDoubleTapSeek
        ) = context.select((SettingsCubit settings) => (
              settings.state.musicMiniPlayerLayout,
              settings.state.musicMiniPlayerShortcut,
              settings.state.musicMiniPlayerLyrics,
              settings.state.musicArtworkSwipe,
              settings.state.musicArtworkDoubleTapSeek,
            ));
        final (swipeTowardEnd, swipeTowardStart) =
            context.select((SettingsCubit settings) => (
                  settings.state.musicSongSwipeTowardEnd,
                  settings.state.musicSongSwipeTowardStart,
                ));
        final rtl = Directionality.of(context) == TextDirection.rtl;
        String rowSwipeLabel(MusicSongRowSwipeAction action) =>
            switch (action) {
              MusicSongRowSwipeAction.off => locals.musicSongRowSwipeOff,
              MusicSongRowSwipeAction.playNext => locals.playNext,
              MusicSongRowSwipeAction.addToQueue => locals.addToQueueList,
            };
        rows.addAll([
          _MusicChoice<MusicMiniPlayerLayout>(
            target: _choiceTarget('music-mini-player-layout'),
            icon: Icons.view_compact_outlined,
            title: locals.musicMiniPlayerLayout,
            values: MusicMiniPlayerLayout.values,
            read: () => miniLayout,
            label: (value) => switch (value) {
              MusicMiniPlayerLayout.automatic => locals.downloadAutomatic,
              MusicMiniPlayerLayout.compact => locals.musicMiniPlayerCompact,
              MusicMiniPlayerLayout.transport =>
                locals.musicMiniPlayerTransport,
            },
            save: settings.setMusicMiniPlayerLayout,
          ),
          _MusicChoice<MusicMiniPlayerShortcut>(
            target: _choiceTarget('music-mini-player-shortcut'),
            icon: Icons.touch_app_outlined,
            title: locals.musicMiniPlayerShortcut,
            values: MusicMiniPlayerShortcut.values,
            read: () => miniShortcut,
            label: (value) => switch (value) {
              MusicMiniPlayerShortcut.automatic => locals.downloadAutomatic,
              MusicMiniPlayerShortcut.next => locals.musicMiniPlayerNext,
              MusicMiniPlayerShortcut.repeat => locals.musicMiniPlayerRepeat,
              MusicMiniPlayerShortcut.shuffle => locals.musicShuffle,
              MusicMiniPlayerShortcut.like => locals.musicLikeSong,
            },
            save: settings.setMusicMiniPlayerShortcut,
          ),
          toggle(
            'music-mini-player-lyrics-setting',
            icon: Icons.lyrics_outlined,
            title: locals.musicMiniPlayerLyrics,
            help: locals.musicMiniPlayerLyricsHelp,
            value: miniLyrics,
            save: settings.setMusicMiniPlayerLyrics,
          ),
          toggle(
            'music-artwork-swipe-setting',
            icon: Icons.swipe_outlined,
            title: locals.musicArtworkSwipe,
            value: artworkSwipe,
            save: settings.setMusicArtworkSwipe,
          ),
          toggle(
            'music-artwork-double-tap-seek-setting',
            icon: Icons.touch_app_outlined,
            title: locals.musicArtworkDoubleTapSeek,
            help: locals.musicArtworkDoubleTapSeekHelp,
            value: artworkDoubleTapSeek,
            save: settings.setMusicArtworkDoubleTapSeek,
          ),
          _MusicChoice<MusicSongRowSwipeAction>(
            target: _choiceTarget('music-song-swipe-end'),
            icon: rtl ? Icons.swipe_left_outlined : Icons.swipe_right_outlined,
            title: rtl
                ? locals.musicSongRowSwipeLeft
                : locals.musicSongRowSwipeRight,
            values: MusicSongRowSwipeAction.values,
            read: () => swipeTowardEnd,
            label: rowSwipeLabel,
            save: settings.setMusicSongSwipeTowardEnd,
          ),
          _MusicChoice<MusicSongRowSwipeAction>(
            target: _choiceTarget('music-song-swipe-start'),
            icon: rtl ? Icons.swipe_right_outlined : Icons.swipe_left_outlined,
            title: rtl
                ? locals.musicSongRowSwipeRight
                : locals.musicSongRowSwipeLeft,
            values: MusicSongRowSwipeAction.values,
            read: () => swipeTowardStart,
            label: rowSwipeLabel,
            save: settings.setMusicSongSwipeTowardStart,
          ),
        ]);
      }
    }
    if (group == null || group == MusicSettingsGroup.libraryAndPrivacy) {
      rows.addAll([
        MusicHistoryPrivacy(
            focusNode: _focusFor('music-history-privacy-setting')),
        toggle(
          'route-rss-by-media-type',
          icon: Icons.rss_feed,
          title: locals.rssFeedRouting,
          help: locals.rssFeedRoutingHelp,
          value: context.select(
              (SettingsCubit settings) => settings.state.routeRssByMediaType),
          save: settings.setRouteRssByMediaType,
        ),
        MusicStarterArtistsSection.settings(
            focusNode: _focusFor('music-starter-artists-setting')),
        if (supportsMusicScreenPrivacy)
          toggle(
            'music-screen-privacy-setting',
            icon: Icons.privacy_tip_outlined,
            title: locals.musicScreenPrivacySetting,
            help: locals.musicScreenPrivacyHelp,
            value: context.select(
                (SettingsCubit settings) => settings.state.musicScreenPrivacy),
            save: settings.setMusicScreenPrivacy,
          ),
        providerToggle(
          'music-lrclib-setting',
          icon: Icons.lyrics_outlined,
          title: locals.musicLrclibSetting,
          help: locals.musicLrclibSettingHelp,
          revision: lrclibPreferenceRevision,
          read: isLrclibEnabled,
          write: setLrclibEnabled,
        ),
        providerToggle(
          'music-community-cover-setting',
          icon: Icons.album_outlined,
          title: locals.musicCommunityCoverSetting,
          help: locals.musicCommunityCoverSettingHelp,
          revision: communityCoverArtPreferenceRevision,
          read: isCommunityCoverArtEnabled,
          write: setCommunityCoverArtEnabled,
        ),
        MusicArtworkCacheSettings(
          focusNode: _focusFor('music-artwork-cache-setting'),
        ),
        MusicDeviceArtworkSettings(
          deviceFocusNode: _focusFor('music-device-artwork-cache-setting'),
          notificationFocusNode:
              _focusFor('music-notification-artwork-cache-setting'),
        ),
        ValueListenableBuilder<int>(
          valueListenable: DeviceMusicArtworkPreferences.revision,
          builder: (context, _, child) {
            final current = db;
            final artwork = DeviceMusicArtworkPreferences.forDatabase(current);
            return Column(mainAxisSize: MainAxisSize.min, children: [
              toggle(
                'device-music-artwork-loading-setting',
                icon: Icons.image_outlined,
                title: locals.deviceMusicArtworkLoading,
                help: locals.deviceMusicArtworkLoadingHelp,
                value: current.profileId == app.profileId && artwork.loadCovers,
                save: (value) => DeviceMusicArtworkPreferences.setLoadCovers(
                    database, value,
                    expectedProfileId: app.profileId),
              ),
              _MusicChoice<DeviceMusicArtworkSource>(
                target: _choiceTarget('device-music-artwork-source'),
                icon: Icons.folder_outlined,
                title: locals.deviceMusicArtworkSource,
                values: DeviceMusicArtworkSource.values,
                displayValue: artwork.source,
                read: () =>
                    DeviceMusicArtworkPreferences.forDatabase(db).source,
                label: (value) => switch (value) {
                  DeviceMusicArtworkSource.preferAdjacent =>
                    locals.deviceMusicArtworkPreferFolder,
                  DeviceMusicArtworkSource.embeddedOnly =>
                    locals.deviceMusicArtworkEmbeddedOnly,
                },
                description: (value) =>
                    value == DeviceMusicArtworkSource.preferAdjacent
                        ? locals.deviceMusicArtworkPreferFolderHelp
                        : null,
                save: (value) =>
                    DeviceMusicArtworkPreferences.setSource(db, value),
              ),
              _MusicChoice<DeviceMusicArtworkQuality>(
                target: _choiceTarget('device-music-artwork-quality'),
                icon: Icons.high_quality_outlined,
                title: locals.deviceMusicArtworkQuality,
                values: DeviceMusicArtworkQuality.values,
                displayValue: artwork.quality,
                read: () =>
                    DeviceMusicArtworkPreferences.forDatabase(db).quality,
                label: (value) => switch (value) {
                  DeviceMusicArtworkQuality.balanced =>
                    locals.deviceMusicArtworkQualityBalanced,
                  DeviceMusicArtworkQuality.high =>
                    locals.deviceMusicArtworkQualityHigh,
                },
                save: (value) =>
                    DeviceMusicArtworkPreferences.setQuality(db, value),
              ),
              _MusicChoice<DeviceMusicArtworkCrop>(
                target: _choiceTarget('device-music-artwork-crop'),
                icon: Icons.crop_outlined,
                title: locals.deviceMusicArtworkFit,
                values: DeviceMusicArtworkCrop.values,
                displayValue: artwork.crop,
                read: () => DeviceMusicArtworkPreferences.forDatabase(db).crop,
                label: (value) => switch (value) {
                  DeviceMusicArtworkCrop.crop => locals.deviceMusicArtworkFill,
                  DeviceMusicArtworkCrop.fit =>
                    locals.deviceMusicArtworkFitWhole,
                },
                save: (value) =>
                    DeviceMusicArtworkPreferences.setCrop(db, value),
              ),
            ]);
          },
        ),
      ]);
    }
    if (group == null || group == MusicSettingsGroup.downloadsAndStorage) {
      rows.add(_MusicChoice<MusicDownloadFormat>(
        target: _choiceTarget('music-download-format'),
        icon: Icons.audio_file_outlined,
        title: locals.musicDownloadFormatSetting,
        values: MusicDownloadFormat.values,
        read: () => MusicDownloadFormat.forDatabase(db),
        label: (format) => format == MusicDownloadFormat.opus
            ? locals.musicDownloadOpusBestQuality
            : format.label,
        description: (format) => format == MusicDownloadFormat.opus
            ? locals.musicDownloadOpusHelp
            : null,
        save: (format) => format.save(db),
      ));
    }
    return Column(mainAxisSize: MainAxisSize.min, children: rows);
  }
}

class _MusicChoice<T extends Object> extends StatefulWidget {
  final _ChoiceTarget target;
  final IconData icon;
  final String title;
  final String? subtitle;
  final String? dialogHelp;
  final List<T> values;
  // A shared snapshot can supply the subtitle. Opening the dialog always reads again.
  final T? displayValue;
  final T Function() read;
  final String Function(T) label;
  final String? Function(T)? description;
  final Key Function(T)? optionKey;
  final Future<void> Function(T) save;

  const _MusicChoice(
      {required this.target,
      required this.icon,
      required this.title,
      this.subtitle,
      this.dialogHelp,
      required this.values,
      this.displayValue,
      required this.read,
      required this.label,
      this.description,
      this.optionKey,
      required this.save});

  Key keyFor(T value) =>
      optionKey?.call(value) ??
      ValueKey('${target.id}-${value is Enum ? value.name : value}');

  @override
  State<_MusicChoice<T>> createState() => _MusicChoiceState<T>();
}

class _MusicChoiceState<T extends Object> extends State<_MusicChoice<T>> {
  Future<void> _select() async {
    final app = context.read<AppCubit>();
    final database = db;
    final profile = database.profileId;
    final session = app.state.sessionRevision;
    bool isCurrent() =>
        mounted &&
        !app.isClosed &&
        identical(db, database) &&
        db.profileId == profile &&
        app.state.profileId == profile &&
        app.state.sessionRevision == session &&
        !app.state.globalLoading &&
        !app.state.sessionRecoveryRequired;
    if (!isCurrent()) return;
    final current = widget.read();
    final options = widget;
    final locals = AppLocalizations.of(context)!;
    final selected = await showDialog<T>(
      context: context,
      builder: (context) => Shortcuts(
        shortcuts: selectKeyShortcuts,
        child: SimpleDialog(
          title: Text(options.title),
          children: [
            if (options.dialogHelp case final help?)
              Padding(
                padding: const EdgeInsetsDirectional.fromSTEB(24, 0, 24, 8),
                child: Text(help),
              ),
            for (final value in options.values)
              ListTile(
                key: options.keyFor(value),
                autofocus: value == current,
                selected: value == current,
                title: Text(options.label(value)),
                subtitle: switch (options.description?.call(value)) {
                  final String text => Text(text),
                  null => null,
                },
                trailing: value == current ? const Icon(Icons.check) : null,
                onTap: () => Navigator.pop(context, value),
              ),
            Align(
                alignment: AlignmentDirectional.centerEnd,
                child: TextButton(
                    onPressed: () => Navigator.pop(context),
                    child: Text(locals.cancel))),
          ],
        ),
      ),
    );
    if (selected == null || selected == current || !isCurrent()) return;
    try {
      await options.save(selected);
      if (isCurrent()) setState(() {});
    } catch (_) {
      if (mounted && isCurrent()) {
        ScaffoldMessenger.of(context)
            .showSnackBar(SnackBar(content: Text(locals.error)));
      }
    }
  }

  @override
  Widget build(BuildContext context) {
    final app = context.watch<AppCubit>().state;
    return Semantics(
        container: true,
        child: ListTile(
          key: ValueKey('${widget.target.id}-setting'),
          focusNode: widget.target.focusNode,
          leading: Icon(widget.icon),
          title: Text(widget.title),
          subtitle: Text(widget.subtitle ??
              widget.label(widget.displayValue ?? widget.read())),
          onTap: db.profileId == app.profileId &&
                  !app.globalLoading &&
                  !app.sessionRecoveryRequired
              ? _select
              : null,
        ));
  }
}

class _MusicAndroidSettingsTile extends StatelessWidget {
  const _MusicAndroidSettingsTile({
    super.key,
    required this.focusNode,
    required this.method,
    required this.icon,
    required this.title,
    required this.description,
    required this.fallback,
  });

  static const _channel = MethodChannel('videre/music_android_settings');
  final FocusNode? focusNode;
  final String method, title, description, fallback;
  final IconData icon;

  Future<bool> _tryOpen(String method) async {
    try {
      return await _channel.invokeMethod<bool>(method) == true;
    } on MissingPluginException {
      return false;
    } on PlatformException {
      return false;
    }
  }

  Future<void> _open(BuildContext context) async {
    if (await _tryOpen(method) || !context.mounted) return;
    final locals = AppLocalizations.of(context)!;
    final openAppInfo = await showDialog<bool>(
      context: context,
      builder: (dialogContext) => AlertDialog(
        title: Text(title),
        content: Text(fallback),
        actions: [
          TextButton(
            onPressed: () => Navigator.of(dialogContext).pop(false),
            child: Text(locals.cancel),
          ),
          TextButton(
            onPressed: () => Navigator.of(dialogContext).pop(true),
            child: Text(locals.musicAndroidOpenAppInfo),
          ),
        ],
      ),
    );
    if (openAppInfo != true || !context.mounted) return;
    if (await _tryOpen('openAppDetails') || !context.mounted) return;
    ScaffoldMessenger.of(context).showSnackBar(
      SnackBar(content: Text(locals.musicAndroidAppInfoUnavailable)),
    );
  }

  @override
  Widget build(BuildContext context) => ListTile(
        focusNode: focusNode,
        leading: Icon(icon),
        title: Text(title),
        subtitle: Text(description),
        trailing: const Icon(Icons.open_in_new),
        onTap: () => _open(context),
      );
}
