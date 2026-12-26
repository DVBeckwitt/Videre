import 'dart:async';
import 'dart:convert';
import 'dart:typed_data' show Float32List;

import 'package:awesome_notifications/awesome_notifications.dart';
import 'package:easy_debounce/easy_debounce.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_bloc/flutter_bloc.dart';
import 'package:clipious/l10n/generated/app_localizations.dart';
import 'package:freezed_annotation/freezed_annotation.dart';
import 'package:clipious/app/states/app.dart';
import 'package:clipious/workmanager.dart';
import 'package:clipious/l10n/app_languages.dart';
import 'package:package_info_plus/package_info_plus.dart';

import '../../globals.dart';
import '../../content_filter/community_filter.dart';
import '../../main.dart' show isTv;
import '../../downloads/states/download_manager.dart';
import '../../home/models/db/home_layout.dart';
import '../../home/models/phone_navigation.dart';
import '../../home/models/content_mode.dart';
import '../../home/models/home_tabs_layout.dart';
import '../../music/models/device_music_artwork_preferences.dart';
import '../../music/models/local_music_browse.dart';
import '../../music/models/music_collection_order.dart';
import '../../music/models/music_background_playback.dart';
import '../../music/models/music_download_order.dart';
import '../../music/models/music_layout.dart';
import '../../music/models/music_mini_player_preferences.dart';
import '../../music/models/music_song_row_swipe_action.dart';
import '../../music/models/music_song_tap_queue_scope.dart';
import '../../music/models/song_transition.dart';
import '../../music/services/music_library_service.dart';
import '../../network/network_proxy.dart';
import '../../network/gateway_session_bridge.dart';
import '../../player/models/music_audio_quality.dart';
import '../../player/models/playback_pitch.dart';
import '../../player/models/video_display_mode.dart';
import '../../player/states/player.dart';
import '../../recommendations/recommendation_service.dart';
import '../../utils.dart';
import '../../utils/motion.dart';
import '../../utils/backup.dart';
import '../../utils/full_backup.dart';
import '../../utils/sembast_sqflite_database.dart';
import '../../utils/interfaces/db.dart';
import '../../utils/models/country.dart';
import '../models/db/settings.dart';
import '../models/music_unavailable_song_action.dart';
import '../models/theme_palette.dart';
import '../models/video_left_hold.dart';
import '../services/app_updates.dart';
import '../views/components/full_backup_dialogs.dart';

part 'settings.freezed.dart';

const skipSteps = [5, 10, 15, 20, 30, 60];
const defaultStep = 10;
const _backgroundRestartDebounce = 'restarting-background-service';

enum MusicPreviousTrackPolicy { previousTrack, restartCurrentAfterThreshold }

enum EnableBackGroundNotificationResponse {
  ok,
  notificationsNotAllowed,
  needBatteryOptimization,
  cancelled;
}

class SettingsCubit extends Cubit<SettingsState> {
  final AppCubit appCubit;
  bool _backupBusy = false;
  final _pendingSettingWrites = <String, Future<void>>{};
  ({Object scope, Future<bool> result})? _checkingUpdate;

  SettingsCubit(super.initialState, this.appCubit) {
    onReady();
  }

  Future<void> reloadForProfile() async {
    if (isClosed) return;
    EasyDebounce.cancel(_backgroundRestartDebounce);
    emit(SettingsState.init().copyWith(packageInfo: state.packageInfo));
    if (!await _getSubscriptionNotification()) return;
    // Periodic work follows the selected person's notification preference.
    // Reuse the saved permission decision; switching never prompts for access.
    await configureBackgroundService(this);
    await setupTasks(this);
  }

  onReady() async {
    await getPackageInfo();
    await _getSubscriptionNotification();
  }

  toggleForceLandscapeFullScreen(bool value) async {
    await setForceLandscapeFullScreen(value);
  }

  Future<void> setThemePalette(ThemePalette value) =>
      _saveSettingInOrder(themePaletteSettingName, () => value.name);

  toggleDash(bool value) async {
    await setUseDash(value);
  }

  toggleAutoplayOnLoad(bool value) async {
    await setAutoplayVideoOnLoad(value);
  }

  Future<void> toggleReturnYoutubeDislike(bool value) =>
      setUseReturnYoutubeDislike(value);

  Future<void> toggleSearchHistory(bool value) async {
    final database = db;
    final profile = database.profileId;
    final owner = database.forProfile(profile);
    final recommendations = RecommendationService.forProfile(database, profile);
    await setUseSearchHistory(value);
    if (!value) {
      await recommendations.clearMusicSearchEvidence();
      await owner.clearSearchHistory();
    }
  }

  toggleRememberPlaybackSpeed(bool value) async {
    await setRememberPlayBackSpeed(value);
  }

  selectOnOpen(int index) async {
    await setOnOpen(index);
  }

  Future<void> selectCountry(String selected) async {
    final country = countryCodes.firstWhere(
        (element) => element.name == selected,
        orElse: () => state.country);
    await _set(browsingCountry, country.code);
  }

  toggleSslVerification(bool value) async {
    await setSkipSslVerification(value);
  }

  getPackageInfo() async {
    emit(state.copyWith(packageInfo: packageInfo!));
  }

  Future<void> setAppUpdateChecks(bool enabled) =>
      _saveSettingInOrder(appUpdateChecksSettingName, enabled.toString);

  @protected
  Future<String?> fetchAppUpdate(String installed) =>
      latestAppUpdate(installed);

  Future<bool> checkForAppUpdate({bool automatic = false}) {
    final owner = db;
    final profile = owner.profileId;
    final session = appCubit.state.sessionRevision;
    final version = state.packageInfo.version;
    final proxy = NetworkProxy.instance;
    final revision = proxy.revision;
    final scope = (owner, profile, session, version, revision);
    bool current() =>
        identical(owner, db) &&
        _isInteractiveSession(profile, session) &&
        !proxy.isChanging &&
        proxy.revision == revision &&
        version == state.packageInfo.version &&
        (!automatic || state.appUpdateChecks);
    if (!current() || version.isEmpty) return Future.value(false);
    final pending = _checkingUpdate;
    if (pending != null && pending.scope == scope) return pending.result;
    final previous = state.appUpdateStatus;
    if (automatic && previous?.due(DateTime.now()) == false) {
      return Future.value(true);
    }

    Future<bool> check() async {
      String? available;
      var failed = false;
      try {
        available = await fetchAppUpdate(version);
      } on Object {
        // An offline check cannot retract an already announced release.
        available = previous?.available;
        failed = true;
      }
      if (!current()) return false;
      final status = AppUpdateStatus(version, DateTime.now(),
          available: available, failed: failed);
      try {
        await saveSetting(
            SettingsValue(appUpdateStatusSettingName, status.encode()));
        return !failed;
      } on Object {
        return false;
      }
    }

    final result = check().whenComplete(() {
      if (_checkingUpdate?.scope == scope) _checkingUpdate = null;
    });
    _checkingUpdate = (scope: scope, result: result);
    return result;
  }

  toggleBlackBackground(bool value) async {
    await setBlackBackground(value);
    appCubit.rebuildApp();
  }

  Future<void> changeSkipStep({required bool increase}) =>
      _saveSettingInOrder(skipStepSettingName, () {
        final current = state.skipStep;
        final steps = increase ? skipSteps : skipSteps.reversed;
        for (final step in steps) {
          if (increase ? step > current : step < current)
            return step.toString();
        }
        return null;
      });

  Future<void> changeSubtitleSize({required bool increase}) =>
      _updateSubtitleSize((current) => current + (increase ? 1 : -1));

  Future<void> setSubtitleSize(int value) =>
      _updateSubtitleSize((_) => value.toDouble());

  toggleRememberSubtitles(bool value) async {
    await setRememberSubtitles(value);
  }

  Future<void> changeSearchHistoryLimit({required bool increase}) =>
      _updateHistoryLimit((current) => current + (increase ? 1 : -1));

  Future<void> setHistoryLimit(int value) => _updateHistoryLimit((_) => value);

  Future<void> _updateHistoryLimit(int Function(int) update) {
    var reducing = false;
    return _saveSettingInOrder(searchHistoryLimitSettingName, () {
      final current = state._storedHistoryLimit;
      final next = update(current ?? searchHistoryDefaultLength);
      final limit = next < 1 ? 1 : next;
      // Older backups can exceed 30. Still allow one step down at a time.
      if (limit == current ||
          (limit > maxSearchHistoryLimit && limit > (current ?? 0))) {
        return null;
      }
      reducing = current == null || limit < current;
      return limit.toString();
    }, persist: (owner, setting) async {
      await owner.saveSetting(setting);
      if (reducing) await owner.clearExcessSearchHistory();
    });
  }

  String getThemeLabel(AppLocalizations locals, ThemeMode theme) {
    switch (theme) {
      case ThemeMode.dark:
        return locals.themeDark;
      case ThemeMode.light:
        return locals.themeLight;
      case ThemeMode.system:
        return locals.followSystem;
    }
  }

  setThemeMode(ThemeMode? theme) async {
    if (theme != null) {
      await _setThemeMode(theme);
    }
    updateApp();
  }

  Future<void> setLocale(Locale? locale) async {
    final key = locale?.toString();
    final background = fileDb.forProfile(db.profileId);
    await _set(localeSettingName, key);
    await background.setLocale(key);
    updateApp();
  }

  updateApp() {
    appCubit.rebuildApp();
  }

  Future<void> setShuffle(bool value) =>
      _saveSettingInOrder(playerShuffle, value.toString);

  Future<void> setRepeatMode(PlayerRepeat repeat) =>
      _saveSettingInOrder(playerRepeat, () => repeat.index.toString());

  Future<void> setNextRepeatMode() => _saveSettingInOrder(playerRepeat, () {
        final next =
            (state.playerRepeatMode.index + 1) % PlayerRepeat.values.length;
        return next.toString();
      });

  Future<void> setLastSubtitle(String value) => _set(lastSubtitle, value);

  String? getLocaleDisplayName() {
    final locale = parseSavedLocale(state.locale);
    return locale == null
        ? null
        : lookupAppLocalizations(locale).nativeLanguageName;
  }

  Future<EnableBackGroundNotificationResponse> setBackgroundNotifications(
      bool enabled) async {
    final profile = db.profileId;
    final session = appCubit.state.sessionRevision;
    bool current() => _isInteractiveSession(profile, session);
    if (!current()) return EnableBackGroundNotificationResponse.cancelled;

    if (enabled) {
      final notifications = AwesomeNotifications();
      final alreadyAllowed = await notifications.isNotificationAllowed();
      if (!current()) return EnableBackGroundNotificationResponse.cancelled;
      if (!alreadyAllowed) {
        final allowed =
            await notifications.requestPermissionToSendNotifications();
        if (!current()) return EnableBackGroundNotificationResponse.cancelled;
        if (!allowed) {
          return EnableBackGroundNotificationResponse.notificationsNotAllowed;
        }
      }
    } else {
      EasyDebounce.cancel(_backgroundRestartDebounce);
    }

    await _set(backgroundNotificationsSettingName, enabled);
    if (!current()) return EnableBackGroundNotificationResponse.cancelled;
    if (enabled) {
      await configureBackgroundService(this);
      if (!current()) return EnableBackGroundNotificationResponse.cancelled;
      await setupTasks(this);
    } else {
      await stopTasks();
    }
    return current()
        ? EnableBackGroundNotificationResponse.ok
        : EnableBackGroundNotificationResponse.cancelled;
  }

  Future<void> setBackgroundCheckFrequency(int hours) async {
    if (hours < 1 || hours > 24) return;
    final profile = db.profileId;
    final session = appCubit.state.sessionRevision;
    bool current() => _isInteractiveSession(profile, session);
    if (!current()) return;
    await setBackgroundNotificationFrequency(hours);
    if (!current() || !state.backgroundNotifications) return;
    EasyDebounce.debounce(
        _backgroundRestartDebounce, const Duration(seconds: 2), () {
      if (current() && state.backgroundNotifications) setupTasks(this);
    });
  }

  copySettingsAsJson(BuildContext context) {
    var encoder = const JsonEncoder.withIndent('    ');
    String json = encoder.convert(state.settings);
    Clipboard.setData(ClipboardData(text: json));
  }

  Future<void> backupLibrary(BuildContext context,
      {bool restore = false}) async {
    if (isClosed || _backupBusy) return;
    _backupBusy = true;
    final locals = AppLocalizations.of(context)!;
    const files = MethodChannel('videre/files');
    final source = db;
    final profile = source.profileId;
    final session = appCubit.state.sessionRevision;
    bool isCurrent() => _isInteractiveSession(profile, session);
    var fullBackup = false;
    try {
      if (!restore) {
        final kind = await chooseBackupExport(context);
        if (kind == null || !isCurrent() || !context.mounted) return;
        fullBackup = kind == BackupExportKind.full;
        final String? encoded;
        if (fullBackup) {
          if (source is! SembastSqfDb) throw FullBackupError.unsupported;
          encoded = await _exportFullBackup(context, source, isCurrent);
        } else {
          encoded = (await source.forProfile(profile).exportBackup()).encode();
        }
        if (encoded == null || !isCurrent() || !context.mounted) return;
        final date = DateTime.now().toIso8601String().split('T').first;
        final name =
            fullBackup ? 'videre-full-$date.json' : 'videre-$date.json';
        final saved = await files.invokeMethod<bool>('save', {
          'name': name,
          'text': encoded,
        });
        if (saved == true && isCurrent() && context.mounted) {
          ScaffoldMessenger.of(context)
              .showSnackBar(SnackBar(content: Text(locals.backupSaved)));
        }
        return;
      }
      final text = await files.invokeMethod<String>('open');
      if (text == null || !isCurrent() || !context.mounted) return;
      fullBackup = FullBackup.isEncrypted(text);
      if (fullBackup) {
        if (source is! SembastSqfDb) throw FullBackupError.unsupported;
        await _restoreFullBackup(
            context, source, text, profile, session, isCurrent);
        return;
      }
      final backup = UserBackup.parse(text);
      final replace = await showDialog<bool>(
          animationStyle: AppMotion.dialogStyle(context),
          context: context,
          builder: (context) => AlertDialog(
                scrollable: true,
                title: Text(locals.importBackup),
                content: Text(locals.backupPreview(backup.itemCount)),
                actions: [
                  TextButton(
                      onPressed: () => Navigator.pop(context),
                      child: Text(locals.cancel)),
                  TextButton(
                      onPressed: () => Navigator.pop(context, true),
                      child: Text(locals.replaceBackup)),
                  FilledButton(
                      onPressed: () => Navigator.pop(context, false),
                      child: Text(locals.mergeBackup)),
                ],
              ));
      if (replace == null || !isCurrent() || !context.mounted) return;
      final player = context.read<PlayerCubit>();
      if (player.state.hasVideo) {
        showAlertDialog(
            context, locals.importBackup, [Text(locals.backupStopPlayback)]);
        return;
      }
      final downloads = backup.subscriptionsOnly
          ? null
          : context.read<DownloadManagerCubit>();
      final messenger = ScaffoldMessenger.of(context);
      final restored = await appCubit.restoreLibrary(
        profileId: profile,
        sessionRevision: session,
        restore: (database) async {
          if (downloads == null) {
            await database.restoreBackup(backup, replace: replace);
            return;
          }
          await player.prepareForProfileSwitch();
          try {
            await RecommendationService.forProfile(source, profile)
                .restoreBackup(
                    () => database.restoreBackup(backup, replace: replace));
            DeviceMusicArtworkPreferences.notifySettingsReloaded();
            MusicLibraryService.forProfile(source, profile).notifyChanged();
            unawaited(communityFilters.reloadForProfile());
            await downloads.setWifiOnly(
                database.getSettings('downloads-wifi-only')?.value == 'true');
            if (!isClosed) {
              emit(state.copyWith(settings: {
                for (final setting in database.getAllSettings())
                  setting.name: setting,
              }));
            }
          } finally {
            await player.reloadForProfile();
          }
        },
      );
      if (restored && messenger.mounted) {
        messenger.showSnackBar(SnackBar(content: Text(locals.backupRestored)));
      }
    } catch (error) {
      if (isCurrent() && context.mounted) {
        final message = fullBackup
            ? _fullBackupError(locals, error)
            : error is PlatformException
                ? error.message ?? error.code
                : error.toString();
        showAlertDialog(context, locals.error, [Text(message)]);
      }
    } finally {
      _backupBusy = false;
    }
  }

  Future<String?> _exportFullBackup(BuildContext context, SembastSqfDb source,
      bool Function() isCurrent) async {
    final password = await requestBackupPassword(context, creating: true);
    if (password == null || !isCurrent() || !context.mounted) return null;
    return withFullBackupProgress(context, () async {
      final archive = await source.exportFullBackup();
      final sessions = <Map<String, Object?>>[];
      for (final account in archive.accounts) {
        if (!isCurrent()) return null;
        final session =
            await GatewaySessionBridge.instance.exportBackup(account);
        if (session.isNotEmpty) {
          sessions.add({
            'profileId': account.profileId,
            'accountId': account.accountId,
            'serverUrl': account.url,
            'session': session,
          });
        }
      }
      if (!isCurrent()) return null;
      return archive.withNativeSessions(sessions).encrypt(password);
    });
  }

  Future<void> _restoreFullBackup(
      BuildContext context,
      SembastSqfDb source,
      String text,
      String profile,
      int session,
      bool Function() isCurrent) async {
    final locals = AppLocalizations.of(context)!;
    final password = await requestBackupPassword(context, creating: false);
    if (password == null || !isCurrent() || !context.mounted) return;
    final archive = await withFullBackupProgress(
        context, () => FullBackup.decrypt(text, password));
    if (!isCurrent() || !context.mounted) return;
    final confirmed =
        await confirmFullBackupRestore(context, archive.profileCount);
    if (!confirmed || !isCurrent() || !context.mounted) return;
    final messenger = ScaffoldMessenger.of(context);
    var signInIncomplete = false;
    final restored = await appCubit.restoreProfiles(
      profileId: profile,
      sessionRevision: session,
      importProfiles: () async {
        final imported = await source.restoreFullBackup(archive);
        for (final entry in archive.nativeSessions) {
          final id = imported.profileIds[entry.server.profileId];
          final account = id == null
              ? null
              : source.forProfile(id).getAccount(entry.server.accountId);
          if (account == null ||
              account.url != entry.server.url ||
              !await GatewaySessionBridge.instance
                  .restoreBackup(account, entry.session)) {
            signInIncomplete = true;
          }
        }
        return imported.activeProfileId;
      },
    );
    if (restored != ProfileRestoreResult.cancelled && messenger.mounted) {
      messenger.showSnackBar(SnackBar(
        content: Text([
          signInIncomplete
              ? locals.fullBackupSignInIncomplete
              : locals.fullBackupRestored,
          if (restored == ProfileRestoreResult.importedOnly)
            locals.fullBackupOpenLater,
        ].join(' ')),
      ));
    }
  }

  String _fullBackupError(AppLocalizations locals, Object error) =>
      switch (error) {
        FullBackupError.authentication => locals.fullBackupAuthenticationFailed,
        FullBackupError.unsupported => locals.fullBackupUnsupported,
        FullBackupError.tooLarge => locals.fullBackupTooLarge,
        _ => locals.fullBackupInvalid,
      };

  bool _isCurrentSession(String profile, int session) =>
      !isClosed &&
      db.profileId == profile &&
      appCubit.state.sessionRevision == session;

  bool _isInteractiveSession(String profile, int session) =>
      _isCurrentSession(profile, session) &&
      !appCubit.state.globalLoading &&
      !appCubit.state.sessionRecoveryRequired;

  void _publishSettings(Iterable<SettingsValue> saved) {
    emit(state.copyWith(settings: {
      ...state.settings,
      for (final setting in saved) setting.name: setting,
    }));
  }

  Future<void> saveSetting(SettingsValue setting) async {
    final profile = db.profileId;
    final session = appCubit.state.sessionRevision;
    await db.forProfile(profile).saveSetting(setting);
    if (_isCurrentSession(profile, session)) _publishSettings([setting]);
  }

  setOnOpen(int i) async => await _set(onOpenSettingName, i);

  setBlackBackground(bool b) async => await _set(blackBackgroundSettingName, b);

  setRememberSubtitles(bool b) async => await _set(rememberLastSubtitle, b);

  setRememberPlayBackSpeed(bool b) async => await _set(remeberPlaybackSpeed, b);

  Future<void> setRememberVideoQuality(bool value) =>
      _set(rememberVideoQualitySettingName, value);

  Future<void> setLastVideoQuality(int height) async {
    if (height < 0 || height > 16384) return;
    await _set(lastVideoQualitySettingName, height);
  }

  Future<void> setVideoDisplayMode(VideoDisplayMode mode) =>
      _savePlaybackPreference(
          SettingsValue(videoDisplayModeSettingName, mode.name));

  setForceTvUi(bool b) async => await _set(forceTvUiSettingName, b);

  Future<void> setLastSpeed(double value, {bool music = false}) =>
      _savePlaybackPreference(SettingsValue(
          music ? musicSpeedSettingName : videoSpeedSettingName,
          value.toString()));

  Future<void> setLastPitch(int semitones, {required bool music}) =>
      _savePlaybackPreference(SettingsValue(
          music ? musicPitchSettingName : videoPitchSettingName,
          clampPitchSemitones(semitones).toString()));

  Future<void> setMusicSkipSilence(bool enabled) =>
      _saveSettingInOrder(musicSkipSilenceSettingName, enabled.toString);

  Future<void> _savePlaybackPreference(SettingsValue setting) {
    if (isClosed) return Future.value();
    final name = setting.name;
    final profile = db.profileId;
    final owner = db.forProfile(profile);
    final session = appCubit.state.sessionRevision;
    // Apply playback adjustments immediately while persisting them in order.
    _publishSettings([setting]);
    return _queueSettingWrite(name, () async {
      try {
        await owner.saveSetting(setting);
      } catch (_) {
        if (!isClosed &&
            db.profileId == profile &&
            appCubit.state.sessionRevision == session &&
            identical(state.settings[name], setting)) {
          final saved = owner.getSettings(name);
          final restored = {...state.settings}..remove(name);
          if (saved != null) restored[name] = saved;
          emit(state.copyWith(settings: restored));
        }
        rethrow;
      }
    });
  }

  setPlayRecommendedNext(bool b) async =>
      await _set(playRecommendedNextSettingName, b);

  setUseDash(bool b) async => await _set(useDashSettingName, b);

  setAutoplayVideoOnLoad(bool b) async => await _set(playerAutoplayOnLoad, b);

  Future<void> setAutoplayQueue(bool value) => _set(playerAutoplayQueue, value);

  Future<void> setUseSponsorBlock(bool enabled) =>
      _saveSettingInOrder(useSponsorBlockSettingName, () => '$enabled');

  Future<void> setUseReturnYoutubeDislike(bool enabled) =>
      _saveSettingInOrder(useReturnYoutubeDislikeSettingName, () => '$enabled');

  Future<void> _updateSubtitleSize(double Function(double) update) =>
      _saveSettingInOrder(
          subtitleSizeSettingName,
          () => update(state.subtitleSize)
              .clamp(1.0, maxSubtitleSize.toDouble())
              .toString());

  Future<void> _saveSettingInOrder(String name, String? Function() nextValue,
      {Future<void> Function(IDbClient, SettingsValue)? persist}) {
    final profile = db.profileId;
    final session = appCubit.state.sessionRevision;
    final owner = db.forProfile(profile);

    Future<void> save() async {
      if (!_isCurrentSession(profile, session)) return;
      final value = nextValue();
      if (value == null) return;
      final setting = SettingsValue(name, value);
      if (persist == null) {
        await owner.saveSetting(setting);
      } else {
        await persist(owner, setting);
      }
      if (_isCurrentSession(profile, session)) _publishSettings([setting]);
    }

    return _queueSettingWrite(name, save);
  }

  Future<void> _queueSettingWrite(String name, Future<void> Function() save) {
    // Start idle writes before the caller can close Settings. A queued step
    // still reads the value committed by its predecessor.
    final previous = _pendingSettingWrites[name];
    late final Future<void> tail;
    final saving = (previous == null ? save() : previous.then((_) => save()))
        .whenComplete(() {
      if (identical(_pendingSettingWrites[name], tail)) {
        _pendingSettingWrites.remove(name);
      }
    });
    tail = saving.catchError((Object _) {});
    _pendingSettingWrites[name] = tail;
    return saving;
  }

  setSkipSslVerification(bool b) async =>
      await _set(skipSslVerificationSettingName, b);

  setForceLandscapeFullScreen(bool b) async =>
      await _set(lockOrientationFullScreen, b);

  _setThemeMode(ThemeMode t) async => await _set(themeModeSettingName, t.name);

  Future<void> setMotionPreference(MotionPreference value) async =>
      _set(motionPreferenceSettingName, value.name);

  setUseSearchHistory(bool b) async =>
      await _set(useSearchHistorySettingName, b);

  setAppLayout(List<HomeDataSource> layout) async {
    var layoutToString = layout.map((e) => e.name).join(",");
    await _set(
        isTv ? tvAppLayoutSettingName : appLayoutSettingName, layoutToString);
  }

  Future<void> setAppLayoutAndStartup(
      List<HomeDataSource> layout, int startupIndex) async {
    if (isClosed) return;
    final profile = db.profileId;
    final session = appCubit.state.sessionRevision;
    // Both values belong to the original editor, even if it closes or the
    // active profile/interface changes while the write is pending.
    final settings = [
      SettingsValue(isTv ? tvAppLayoutSettingName : appLayoutSettingName,
          layout.map((source) => source.name).join(',')),
      SettingsValue(onOpenSettingName, startupIndex.toString()),
    ];
    await db.forProfile(profile).saveSettings(settings);
    if (_isCurrentSession(profile, session)) _publishSettings(settings);
  }

  Future<void> setPhoneNavigation(PhoneNavigation layout) =>
      _set(phoneNavigationSettingName, layout.encode());

  Future<void> setSongTransitionMode(SongTransitionMode mode) =>
      _saveSettingInOrder(songTransitionModeSettingName, () => mode.name);

  Future<void> setMusicQueuePrefetchCount(int count) async {
    if (!musicQueuePrefetchCounts.contains(count)) {
      throw ArgumentError.value(count, 'count');
    }
    await _saveSettingInOrder(
      musicQueuePrefetchCountSettingName,
      count.toString,
    );
  }

  Future<void> setPreserveAlbumTransitions(bool enabled) => _saveSettingInOrder(
      preserveAlbumTransitionsSettingName, enabled.toString);

  Future<void> setPreloadMusicWhileBrowsing(bool enabled) =>
      _saveSettingInOrder(
          preloadMusicWhileBrowsingSettingName, enabled.toString);

  Future<void> setPreloadMusicOpeningsWhileBrowsing(bool enabled) =>
      _saveSettingInOrder(
          preloadMusicOpeningsWhileBrowsingSettingName, enabled.toString);

  Future<void> setPreloadMusicCompanionOpeningsWhileBrowsing(bool enabled) =>
      _saveSettingInOrder(preloadMusicCompanionOpeningsWhileBrowsingSettingName,
          enabled.toString);

  Future<void> setPreloadPausedMusic(bool enabled) =>
      _saveSettingInOrder(preloadPausedMusicSettingName, enabled.toString);

  Future<void> setPreloadPausedVideo(bool enabled) =>
      _saveSettingInOrder(preloadPausedVideoSettingName, enabled.toString);

  Future<void> setMusicStreamingQuality(MusicStreamingQuality quality) =>
      _saveSettingInOrder(musicStreamingQualitySettingName, () => quality.name);

  Future<void> setMusicResumeAfterAudioFocusLoss(bool enabled) =>
      _saveSettingInOrder(
          musicResumeAfterAudioFocusLossSettingName, enabled.toString);

  Future<void> setMusicPauseAtZeroVolume(bool enabled) =>
      _saveSettingInOrder(musicPauseAtZeroVolumeSettingName, enabled.toString);

  Future<void> setMusicResumeOnVolumeRise(bool enabled) =>
      _saveSettingInOrder(musicResumeOnVolumeRiseSettingName, enabled.toString);

  Future<void> setMusicAutoReconnect(bool enabled) =>
      _saveSettingInOrder(musicAutoReconnectSettingName, enabled.toString);

  Future<void> setMusicResumeOnBluetoothReconnect(bool enabled) =>
      _saveSettingInOrder(
          musicResumeOnBluetoothReconnectSettingName, enabled.toString);

  Future<void> setMusicUnavailableSongAction(
          MusicUnavailableSongAction action) =>
      _saveSettingInOrder(skipUnavailableSongsDuringAutoplaySettingName,
          () => (action == MusicUnavailableSongAction.skip).toString());

  Future<void> setMusicRememberQueueAfterRestart(bool enabled) =>
      _saveSettingInOrder(
          musicRememberQueueAfterRestartSettingName, enabled.toString,
          persist: PlayerCubit.saveMusicQueueRestartPreference);

  Future<void> setMusicTaskRemoval(MusicTaskRemoval behavior) =>
      _saveSettingInOrder(musicTaskRemovalSettingName, () => behavior.name);

  Future<void> setMusicAudioOffload(MusicAudioOffload mode) =>
      _saveSettingInOrder(musicAudioOffloadSettingName, () => mode.name);

  Future<void> setMusicWiredHeadsetAutoplay(bool enabled) =>
      _saveSettingInOrder(
          musicWiredHeadsetAutoplaySettingName, enabled.toString);

  Future<void> setSongTransitionSeconds(int seconds) {
    RangeError.checkValueInInterval(
        seconds, minSongTransitionSeconds, maxSongTransitionSeconds, 'seconds');
    return _saveSettingInOrder(
        songTransitionSecondsSettingName, seconds.toString);
  }

  Future<void> setManualReadyCrossfadeSeconds(int seconds) =>
      _setManualCrossfadeSeconds(
          manualReadyCrossfadeSecondsSettingName, seconds);

  Future<void> setManualLoadingCrossfadeSeconds(int seconds) =>
      _setManualCrossfadeSeconds(
          manualLoadingCrossfadeSecondsSettingName, seconds);

  Future<void> _setManualCrossfadeSeconds(String name, int seconds) {
    RangeError.checkValueInInterval(seconds, manualCrossfadeOffSeconds,
        maxSongTransitionSeconds, 'seconds');
    return _saveSettingInOrder(name, seconds.toString);
  }

  Future<void> setMusicLayout(MusicLayout layout) =>
      updateMusicLayout((_) => layout);

  Future<void> updateMusicLayout(MusicLayout Function(MusicLayout) update) =>
      _saveSettingInOrder(
          musicLayoutSettingName, () => update(state.musicLayout).encode());

  Future<void> toggleMusicLibraryGridView() => _saveSettingInOrder(
      musicLibraryGridViewSettingName,
      () => (!state.musicLibraryGridView).toString());

  Future<void> setRouteRssByMediaType(bool enabled) =>
      _saveSettingInOrder(routeRssByMediaTypeSettingName, enabled.toString);

  Future<void> setMusicCollectionPreference(String name, String value) =>
      _saveSettingInOrder(name, () => value);

  Future<void> updateLocalMusicCategoryOrder(String name,
          {LocalMusicCategorySort? field, bool? descending}) =>
      _saveSettingInOrder(name, () {
        final current =
            LocalMusicCategoryOrder.fromValue(state.settings[name]?.value);
        return LocalMusicCategoryOrder(
                field ?? current.field, descending ?? current.descending)
            .value;
      });

  Future<void> updateMusicCollectionOrder(String name,
          {MusicCollectionSortField? field, bool? descending}) =>
      _saveSettingInOrder(name, () {
        final current =
            MusicCollectionOrder.decode(state.settings[name]?.value);
        return MusicCollectionOrder(
                field: field ?? current.field,
                descending: descending ?? current.descending)
            .encode();
      });

  Future<void> setMusicDownloadOrder(MusicDownloadOrder order) =>
      _saveSettingInOrder(musicDownloadOrderSettingName, order.encode);

  Future<void> updateMusicDownloadOrder(
          {MusicDownloadSortField? field, bool? descending}) =>
      _saveSettingInOrder(musicDownloadOrderSettingName, () {
        final current = state.musicDownloadOrder;
        return MusicDownloadOrder(
                field: field ?? current.field,
                descending: descending ?? current.descending)
            .encode();
      });

  Future<void> setMusicArtworkSwipe(bool enabled) =>
      _saveSettingInOrder(musicArtworkSwipeSettingName, enabled.toString);

  Future<void> setMusicArtworkDoubleTapSeek(bool enabled) =>
      _saveSettingInOrder(
          musicArtworkDoubleTapSeekSettingName, enabled.toString);

  Future<void> setMusicSongSwipeTowardEnd(MusicSongRowSwipeAction action) =>
      _saveSettingInOrder(
          musicSongSwipeTowardEndSettingName, () => action.name);

  Future<void> setMusicSongSwipeTowardStart(MusicSongRowSwipeAction action) =>
      _saveSettingInOrder(
          musicSongSwipeTowardStartSettingName, () => action.name);

  Future<void> setMusicPreviousTrackPolicy(MusicPreviousTrackPolicy policy) =>
      _saveSettingInOrder(
          musicPreviousTrackPolicySettingName, () => policy.name);

  Future<void> setMusicPauseAtRepeat(bool enabled) =>
      _saveSettingInOrder(musicPauseAtRepeatSettingName, enabled.toString);

  Future<void> setMusicKeepPausedOnSkip(bool enabled) =>
      _saveSettingInOrder(musicKeepPausedOnSkipSettingName, enabled.toString);

  Future<void> setMusicPlaybackVolume(double volume) => _saveSettingInOrder(
      musicPlaybackVolumeSettingName,
      () => (volume.isFinite ? volume.clamp(0.0, 1.0) : 1.0).toString());

  Future<void> setMusicScreenPrivacy(bool enabled) =>
      _saveSettingInOrder(musicScreenPrivacySettingName, enabled.toString);

  Future<void> setMusicMiniPlayerLayout(MusicMiniPlayerLayout layout) =>
      _saveSettingInOrder(musicMiniPlayerLayoutSettingName, () => layout.name);

  Future<void> setMusicMiniPlayerShortcut(MusicMiniPlayerShortcut shortcut) =>
      _saveSettingInOrder(
          musicMiniPlayerShortcutSettingName, () => shortcut.name);

  Future<void> setMusicSongTapQueueScope(MusicSongTapQueueScope scope) =>
      _saveSettingInOrder(musicSongTapQueueScopeSettingName, () => scope.name);

  Future<void> setMusicCollectionDetailSongTapQueueScope(
          MusicSongTapQueueScope? scope) =>
      _saveSettingInOrder(musicCollectionDetailSongTapQueueScopeSettingName,
          () => scope?.name ?? 'inherit');

  Future<void> setMusicRetainShuffleOnSongTap(bool enabled) =>
      _saveSettingInOrder(
          musicRetainShuffleOnSongTapSettingName, enabled.toString);

  Future<void> setMusicMiniPlayerLyrics(bool enabled) =>
      _saveSettingInOrder(musicMiniPlayerLyricsSettingName, enabled.toString);

  Future<void> setHomeTabsLayout(HomeTabsLayout layout) =>
      _set(homeTabsLayoutSettingName, layout.encode());

  Future<void> setHomeContentMode(HomeContentMode mode) =>
      _set(homeContentModeSettingName, mode.name);

  setNavigationBarLabelBehavior(
          NavigationDestinationLabelBehavior behavior) async =>
      await _set(navigationBarLabelBehaviorSettingName, behavior.name);

  setDistractionFreeMode(bool b) async =>
      await _set(distractionFreeModeSettingName, b);

  Future<void> setHideCommentsByDefault(bool value) =>
      _saveSettingInOrder(hideCommentsByDefaultSettingName, value.toString);

  Future<void> setHideWatchedSubscriptions(bool value) async {
    await _set(hideWatchedSubscriptionsSettingName, value);
    playbackHistoryRevision.value++;
  }

  Future<void> setShowSubscriptionGroups(bool visible) =>
      _saveSettingInOrder(showSubscriptionGroupsSettingName, visible.toString);

  setBackgroundNotificationFrequency(int i) async =>
      await _set(backgroundCheckFrequency, i);

  setSubtitlesBackground(bool b) async => await _set(subtitleBackground, b);

  setDearrow(bool b) async => await _set(dearrowSettingName, b);

  setDearrowThumbnails(bool b) async =>
      await _set(dearrowThumbnailsSettingName, b);

  Future<void> setSkipStep(int s) =>
      _saveSettingInOrder(skipStepSettingName, s.toString);

  setSkipExponentially(bool b) async =>
      await _set(skipExponentialSettingName, b);

  setFullscreenOnRotate(bool b) async =>
      await _set(fullScreenOnLandscapeSettingName, b);

  setScreenControls(bool b) async => await _set(screenControlsSettingName, b);

  Future<void> setRefreshOnActiveTabTap(bool enabled) =>
      _set(refreshOnActiveTabTapSettingName, enabled);

  Future<void> setVideoLeftHold(VideoLeftHold value) =>
      _set(videoLeftHoldSettingName, value.name);

  Future<void> setVideoRewindAudio(bool enabled) =>
      _saveSettingInOrder(videoRewindAudioSettingName, enabled.toString);

  setReturnYoutubeDislikeUrl(String url) async =>
      await _set(returnYoutubeDislikeUrlSettingName, url);

  Future<void> _set<T>(String name, T value) async {
    if (value == null) {
      final profile = db.profileId;
      final session = appCubit.state.sessionRevision;
      await db.forProfile(profile).deleteSetting(name);
      if (!_isCurrentSession(profile, session)) return;
      final settings = Map<String, SettingsValue>.from(state.settings)
        ..remove(name);
      emit(state.copyWith(settings: settings));
    } else {
      await saveSetting(SettingsValue(name, value.toString()));
    }
  }

  Future<void> setSubscriptionsNotifications(bool value) async {
    final profile = db.profileId;
    final session = appCubit.state.sessionRevision;
    if (!_isInteractiveSession(profile, session)) return;
    await fileDb.forProfile(profile).setSubscriptionNotifications(value);
    if (_isCurrentSession(profile, session)) {
      emit(state.copyWith(subscriptionNotifications: value));
    }
  }

  Future<bool> _getSubscriptionNotification() async {
    final profile = db.profileId;
    final session = appCubit.state.sessionRevision;
    final enabled =
        await fileDb.forProfile(profile).getSubscriptionNotifications();
    if (!_isCurrentSession(profile, session)) return false;
    emit(state.copyWith(subscriptionNotifications: enabled));
    return true;
  }
}

@freezed
sealed class SettingsState with _$SettingsState {
  const factory SettingsState(
      {required Map<String, SettingsValue> settings,
      required PackageInfo packageInfo,
      @Default(false) subscriptionNotifications}) = _SettingsState;

  static SettingsState init() {
    PackageInfo packageInfo =
        PackageInfo(appName: '', packageName: '', version: '', buildNumber: '');
    var allSettings = db.getAllSettings();
    var settings = {for (var s in allSettings) s.name: s};

    return SettingsState(settings: settings, packageInfo: packageInfo);
  }

  int get onOpen => parseStartupIndex(_get(onOpenSettingName)?.value);

  bool get appUpdateChecks => _get(appUpdateChecksSettingName)?.value == 'true';

  AppUpdateStatus? get appUpdateStatus => AppUpdateStatus.read(
      _get(appUpdateStatusSettingName)?.value, this.packageInfo.version);

  bool get blackBackground => _get(blackBackgroundSettingName)?.value == 'true';

  bool get rememberSubtitles => _get(rememberLastSubtitle)?.value == 'true';

  bool get rememberPlayBackSpeed => _get(remeberPlaybackSpeed)?.value == 'true';

  bool get rememberVideoQuality =>
      _get(rememberVideoQualitySettingName)?.value != 'false';

  // Zero represents automatic adaptive quality; null means no saved choice.
  int? get lastVideoQuality {
    final height = int.tryParse(_get(lastVideoQualitySettingName)?.value ?? '');
    return height != null && height >= 0 && height <= 16384 ? height : null;
  }

  VideoDisplayMode get videoDisplayMode =>
      VideoDisplayMode.fromStorage(_get(videoDisplayModeSettingName)?.value) ??
      (_get(fillFullScreen)?.value == 'true'
          ? VideoDisplayMode.crop
          : VideoDisplayMode.fit);

  String? get locale => _get(localeSettingName)?.value;

  int? get _storedHistoryLimit =>
      parseSearchHistoryLimit(_get(searchHistoryLimitSettingName)?.value);

  int get searchHistoryLimit =>
      _storedHistoryLimit ?? searchHistoryDefaultLength;

  double get lastSpeed => playbackSpeed(music: false);

  double playbackSpeed({required bool music}) {
    double? readSpeed(String name) {
      final speed = double.tryParse(_get(name)?.value ?? '');
      if (speed == null || !speed.isFinite || speed <= 0 || speed > 10) {
        return null;
      }
      // Both Android decoders narrow the rate to a 32-bit float.
      return Float32List.fromList([speed]).single > 0 ? speed : null;
    }

    return readSpeed(music ? musicSpeedSettingName : videoSpeedSettingName) ??
        readSpeed(lastSpeedSettingName) ??
        1.0;
  }

  int playbackPitch({required bool music}) {
    final setting = _get(music ? musicPitchSettingName : videoPitchSettingName);
    return clampPitchSemitones(int.tryParse(setting?.value ?? '') ?? 0);
  }

  bool get musicSkipSilence =>
      _get(musicSkipSilenceSettingName)?.value == 'true';

  bool get playerShuffleMode => _get(playerShuffle)?.value == "true";

  bool get musicQueueLocked =>
      _get(musicQueueLockedSettingName)?.value == 'true';

  PlayerRepeat get playerRepeatMode => PlayerRepeat.values[
      _readInt(playerRepeat, 0, min: 0, max: PlayerRepeat.values.length - 1)];

  String get lastSubtitles => _get(lastSubtitle)?.value ?? '';

  bool get playRecommendedNext =>
      _get(playRecommendedNextSettingName)?.value == "true";

  Country get country =>
      getCountryFromCode(_get(browsingCountry)?.value ?? 'US');

  ThemePalette get themePalette => ThemePalette.values
      .firstWhere((value) => value.name == _get(themePaletteSettingName)?.value,
          orElse: () => switch (_get(dynamicTheme)?.value) {
                'true' => ThemePalette.dynamicColors,
                'false' => ThemePalette.neutral,
                _ => ThemePalette.classicPurple,
              });

  bool get useDash => (_get(useDashSettingName)?.value ?? 'true') == 'true';

  bool get hasDashPreference => _get(useDashSettingName) != null;

  bool get autoplayVideoOnLoad =>
      (_get(playerAutoplayOnLoad)?.value ?? 'true') == 'true';

  bool get autoplayQueue => _get(playerAutoplayQueue)?.value != 'false';

  bool get useSponsorBlock => _get(useSponsorBlockSettingName)?.value == 'true';

  bool get useReturnYoutubeDislike =>
      _get(useReturnYoutubeDislikeSettingName)?.value == 'true';

  static bool hasReturnYoutubeDislikeConsent(IDbClient owner) =>
      owner.getSettings(useReturnYoutubeDislikeSettingName)?.value == 'true';

  String get returnYoutubeDislikeUrl =>
      _get(returnYoutubeDislikeUrlSettingName)?.value ?? '';

  double get subtitleSize {
    final size = double.tryParse(_get(subtitleSizeSettingName)?.value ?? '');
    return size != null && size > 0 && size <= maxSubtitleSize ? size : 14;
  }

  bool get skipSslVerification =>
      _get(skipSslVerificationSettingName)?.value == 'true';

  bool get forceLandscapeFullScreen =>
      _get(lockOrientationFullScreen)?.value == 'true';

  int get skipStep =>
      _readInt(skipStepSettingName, defaultStep, max: maxSkipStep);

  bool get skipExponentially =>
      (_get(skipExponentialSettingName)?.value ?? 'true') == 'true';

  MotionPreference get motionPreference => MotionPreference.values.firstWhere(
      (value) => value.name == _get(motionPreferenceSettingName)?.value,
      orElse: () => MotionPreference.system);

  ThemeMode get themeMode => ThemeMode.values.firstWhere(
      (element) => element.name == _get(themeModeSettingName)?.value,
      orElse: () => ThemeMode.system);

  bool get useSearchHistory =>
      (_get(useSearchHistorySettingName)?.value ?? 'true') == 'true';

  bool get screenControls =>
      (_get(screenControlsSettingName)?.value ?? 'true') == 'true';

  bool get refreshOnActiveTabTap =>
      _get(refreshOnActiveTabTapSettingName)?.value != 'false';

  VideoLeftHold get videoLeftHold =>
      VideoLeftHold.parse(_get(videoLeftHoldSettingName)?.value) ??
      VideoLeftHold.rewind2x;

  bool get videoRewindAudio =>
      _get(videoRewindAudioSettingName)?.value != 'false';

  bool get forceTvUi =>
      (_get(forceTvUiSettingName)?.value ?? 'false') == 'true';

  List<HomeDataSource> get appLayout {
    var savedLayout = _get(appLayoutSettingName)?.value;
    var defaultLayout = HomeDataSource.defaultSettings();
    if (isTv) {
      final tvLayout = _get(tvAppLayoutSettingName)?.value;
      final names = (tvLayout ??
              savedLayout ??
              defaultLayout.map((e) => e.name).join(','))
          .split(',');
      final layout = [
        for (final name in names)
          for (final source in HomeDataSource.values)
            if (source.name == name &&
                source.showOn != HomeDataSourceAppearance.phone)
              source
      ].toSet().toList();
      // Older TV layouts predate History. A TV-specific save makes later
      // opt-outs explicit without changing the phone/tablet layout.
      if (tvLayout == null && !layout.contains(HomeDataSource.history)) {
        layout.add(HomeDataSource.history);
      }
      return layout;
    }
    return (savedLayout ?? defaultLayout.map((e) => e.name).join(","))
        .split(',')
        .where((element) => element.isNotEmpty)
        .map((e) =>
            HomeDataSource.values.firstWhere((element) => element.name == e))
        .toList();
  }

  PhoneNavigation? get savedPhoneNavigation =>
      PhoneNavigation.decode(_get(phoneNavigationSettingName)?.value);

  PhoneNavigation get phoneNavigation =>
      savedPhoneNavigation ?? PhoneNavigation.fromLegacy(appLayout, onOpen);

  HomeTabsLayout get homeTabsLayout =>
      HomeTabsLayout.decode(_get(homeTabsLayoutSettingName)?.value);

  SongTransitionMode get songTransitionMode =>
      SongTransitionMode.fromStorage(
          _get(songTransitionModeSettingName)?.value) ??
      SongTransitionMode.seamless;

  bool get preserveAlbumTransitions =>
      _get(preserveAlbumTransitionsSettingName)?.value == 'true';

  bool get preloadMusicWhileBrowsing =>
      _get(preloadMusicWhileBrowsingSettingName)?.value == 'true';

  bool get preloadMusicOpeningsWhileBrowsing =>
      _get(preloadMusicOpeningsWhileBrowsingSettingName)?.value == 'true';

  bool get canPreloadMusicOpeningsWhileBrowsing =>
      preloadMusicOpeningsWhileBrowsing &&
      preloadMusicWhileBrowsing &&
      musicQueuePrefetchCount > 0;

  bool get preloadMusicCompanionOpeningsWhileBrowsing =>
      _get(preloadMusicCompanionOpeningsWhileBrowsingSettingName)?.value ==
      'true';

  bool get canPreloadMusicCompanionOpeningsWhileBrowsing =>
      canPreloadMusicOpeningsWhileBrowsing &&
      preloadMusicCompanionOpeningsWhileBrowsing;

  bool get preloadPausedMusic =>
      _get(preloadPausedMusicSettingName)?.value == 'true';

  bool get preloadPausedVideo =>
      _get(preloadPausedVideoSettingName)?.value == 'true';

  int get musicQueuePrefetchCount =>
      parseMusicQueuePrefetchCount(
        _get(musicQueuePrefetchCountSettingName)?.value,
      ) ??
      defaultMusicQueuePrefetchCount;

  MusicStreamingQuality get musicStreamingQuality =>
      MusicStreamingQuality.fromStorage(
          _get(musicStreamingQualitySettingName)?.value) ??
      MusicStreamingQuality.auto;

  bool get musicResumeAfterAudioFocusLoss =>
      _get(musicResumeAfterAudioFocusLossSettingName)?.value != 'false';

  bool get musicPauseAtZeroVolume =>
      _get(musicPauseAtZeroVolumeSettingName)?.value == 'true';

  bool get musicResumeOnVolumeRise =>
      _get(musicResumeOnVolumeRiseSettingName)?.value == 'true';

  bool get musicAutoReconnect =>
      _get(musicAutoReconnectSettingName)?.value != 'false';

  bool get musicResumeOnBluetoothReconnect =>
      _get(musicResumeOnBluetoothReconnectSettingName)?.value == 'true';

  MusicUnavailableSongAction get musicUnavailableSongAction =>
      _get(skipUnavailableSongsDuringAutoplaySettingName)?.value == 'true'
          ? MusicUnavailableSongAction.skip
          : MusicUnavailableSongAction.findAnotherVersion;

  bool get musicRememberQueueAfterRestart =>
      _get(musicRememberQueueAfterRestartSettingName)?.value != 'false';

  MusicTaskRemoval get musicTaskRemoval =>
      MusicTaskRemoval.fromStorage(_get(musicTaskRemovalSettingName)?.value) ??
      MusicTaskRemoval.stop;

  MusicAudioOffload get musicAudioOffload =>
      MusicAudioOffload.fromStorage(
          _get(musicAudioOffloadSettingName)?.value) ??
      MusicAudioOffload.disabled;

  bool get musicWiredHeadsetAutoplay =>
      _get(musicWiredHeadsetAutoplaySettingName)?.value == 'true';

  int get songTransitionSeconds {
    final saved =
        int.tryParse(_get(songTransitionSecondsSettingName)?.value ?? '');
    return saved != null &&
            saved >= minSongTransitionSeconds &&
            saved <= maxSongTransitionSeconds
        ? saved
        : defaultSongTransitionSeconds;
  }

  int get manualReadyCrossfadeSeconds =>
      _manualCrossfadeSeconds(manualReadyCrossfadeSecondsSettingName);

  int get manualLoadingCrossfadeSeconds =>
      _manualCrossfadeSeconds(manualLoadingCrossfadeSecondsSettingName);

  int _manualCrossfadeSeconds(String name) {
    final saved = int.tryParse(_get(name)?.value ?? '');
    return saved != null &&
            saved >= minSongTransitionSeconds &&
            saved <= maxSongTransitionSeconds
        ? saved
        : manualCrossfadeOffSeconds;
  }

  MusicLayout get musicLayout =>
      MusicLayout.decode(_get(musicLayoutSettingName)?.value);

  bool get musicLibraryGridView =>
      _get(musicLibraryGridViewSettingName)?.value == 'true';

  bool get routeRssByMediaType =>
      _get(routeRssByMediaTypeSettingName)?.value != 'false';

  MusicDownloadOrder get musicDownloadOrder =>
      MusicDownloadOrder.fromStorage(
          _get(musicDownloadOrderSettingName)?.value) ??
      const MusicDownloadOrder();

  bool get musicArtworkSwipe =>
      _get(musicArtworkSwipeSettingName)?.value != 'false';

  bool get musicArtworkDoubleTapSeek =>
      _get(musicArtworkDoubleTapSeekSettingName)?.value == 'true';

  MusicSongRowSwipeAction get musicSongSwipeTowardEnd =>
      MusicSongRowSwipeAction.fromStorage(
          _get(musicSongSwipeTowardEndSettingName)?.value) ??
      MusicSongRowSwipeAction.off;

  MusicSongRowSwipeAction get musicSongSwipeTowardStart =>
      MusicSongRowSwipeAction.fromStorage(
          _get(musicSongSwipeTowardStartSettingName)?.value) ??
      MusicSongRowSwipeAction.off;

  MusicPreviousTrackPolicy get musicPreviousTrackPolicy =>
      _get(musicPreviousTrackPolicySettingName)?.value ==
              MusicPreviousTrackPolicy.restartCurrentAfterThreshold.name
          ? MusicPreviousTrackPolicy.restartCurrentAfterThreshold
          : MusicPreviousTrackPolicy.previousTrack;

  bool get musicPauseAtRepeat =>
      _get(musicPauseAtRepeatSettingName)?.value == 'true';

  bool get musicKeepPausedOnSkip =>
      _get(musicKeepPausedOnSkipSettingName)?.value == 'true';

  double get musicPlaybackVolume {
    final saved =
        double.tryParse(_get(musicPlaybackVolumeSettingName)?.value ?? '');
    return saved != null && saved.isFinite ? saved.clamp(0.0, 1.0) : 1.0;
  }

  bool get musicScreenPrivacy =>
      _get(musicScreenPrivacySettingName)?.value == 'true';

  MusicMiniPlayerLayout get musicMiniPlayerLayout =>
      MusicMiniPlayerLayout.fromStorage(
          _get(musicMiniPlayerLayoutSettingName)?.value) ??
      MusicMiniPlayerLayout.automatic;

  MusicMiniPlayerShortcut get musicMiniPlayerShortcut =>
      MusicMiniPlayerShortcut.fromStorage(
          _get(musicMiniPlayerShortcutSettingName)?.value) ??
      MusicMiniPlayerShortcut.automatic;

  MusicSongTapQueueScope get musicSongTapQueueScope =>
      MusicSongTapQueueScope.fromStorage(
          _get(musicSongTapQueueScopeSettingName)?.value);

  MusicSongTapQueueScope? get musicCollectionDetailSongTapQueueScope =>
      MusicSongTapQueueScope.values.asNameMap()[
          _get(musicCollectionDetailSongTapQueueScopeSettingName)?.value];

  MusicSongTapQueueScope resolveMusicSongTapQueueScope(
          {required bool collectionDetail}) =>
      (collectionDetail ? musicCollectionDetailSongTapQueueScope : null) ??
      musicSongTapQueueScope;

  bool get musicRetainShuffleOnSongTap =>
      _get(musicRetainShuffleOnSongTapSettingName)?.value != 'false';

  bool get musicMiniPlayerLyrics =>
      _get(musicMiniPlayerLyricsSettingName)?.value == 'true';

  HomeContentMode get homeContentMode =>
      _get(homeContentModeSettingName)?.value == HomeContentMode.music.name
          ? HomeContentMode.music
          : HomeContentMode.videos;

  NavigationDestinationLabelBehavior get navigationBarLabelBehavior =>
      NavigationDestinationLabelBehavior.values.firstWhere((e) =>
          e.name ==
          (_get(navigationBarLabelBehaviorSettingName)?.value ??
              NavigationDestinationLabelBehavior.onlyShowSelected.name));

  bool get distractionFreeMode =>
      _get(distractionFreeModeSettingName)?.value == "true";

  bool get hideCommentsByDefault =>
      _get(hideCommentsByDefaultSettingName)?.value == 'true';

  bool get hideWatchedSubscriptions =>
      _get(hideWatchedSubscriptionsSettingName)?.value == 'true';

  bool get showSubscriptionGroups =>
      _get(showSubscriptionGroupsSettingName)?.value != 'false';

  bool get backgroundNotifications =>
      _get(backgroundNotificationsSettingName)?.value == 'true';

  int get backgroundNotificationFrequency =>
      _readInt(backgroundCheckFrequency, 1);

  bool get subtitlesBackground => _get(subtitleBackground)?.value == 'true';

  bool get dearrow => _get(dearrowSettingName)?.value == 'true';

  bool get dearrowThumbnails =>
      _get(dearrowThumbnailsSettingName)?.value == 'true';

  bool get fullscreenOnRotate =>
      (_get(fullScreenOnLandscapeSettingName)?.value ?? "true") == "true";

  int _readInt(String name, int fallback, {int min = 1, int? max}) {
    final stored = _get(name)?.value;
    if (stored == null) return fallback;
    final number = int.tryParse(stored);
    return number != null && number >= min && (max == null || number <= max)
        ? number
        : fallback;
  }

  SettingsValue? _get(String settingName) => settings[settingName];

  const SettingsState._();
}
