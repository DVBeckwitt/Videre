import 'package:clipious/utils/motion.dart';
import 'package:clipious/app/views/components/session_focus_guard.dart';
import 'package:clipious/app/views/components/startup_storage.dart';
import 'package:clipious/utils/motion_binding.dart';
import 'dart:async';
import 'dart:io';
import 'music/services/local_music_library.dart';
import 'music/services/music_prefetch_network_policy.dart';
import 'music/views/screens/music.dart';
import 'content_filter/community_filter.dart';
import 'network/instance_certificates.dart';
import 'network/linux_media_route.dart';
import 'network/network_proxy.dart';
import 'player/linux_audio.dart';
import 'playback_sync/playback_sync.dart';
import 'package:videre_recommendations/videre_recommendations.dart';
import 'package:clipious/utils/upstream_licenses.dart';

import 'package:dynamic_color/dynamic_color.dart';
import 'package:auto_route/auto_route.dart' show StackRouter;
import 'package:media_kit/media_kit.dart' show MediaKit;
import 'package:river_player/river_player.dart' show LinuxVideoPlayer;
import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_bloc/flutter_bloc.dart';
import 'package:flutter_displaymode/flutter_displaymode.dart';
import 'package:clipious/l10n/app_languages.dart';
import 'package:clipious/l10n/generated/app_localizations.dart';
import 'package:clipious/app/states/app.dart';
import 'package:clipious/downloads/services/download_notifications.dart';
import 'package:clipious/downloads/states/download_manager.dart';
import 'package:clipious/downloads/views/components/download_host_approval.dart';
import 'package:clipious/globals.dart';
import 'package:clipious/http_overrides.dart';
import 'package:clipious/home/views/components/home_feed_warm_host.dart';
import 'package:clipious/media_handler.dart';
import 'package:clipious/music/views/components/music_library_actions.dart';
import 'package:clipious/notifications/notifications.dart';
import 'package:clipious/player/android_audio_service.dart';
import 'package:clipious/player/models/media_event.dart';
import 'package:clipious/player/states/player.dart';
import 'package:clipious/player/views/components/music_skip_notice.dart';
import 'package:clipious/podcasts/services/podcast_downloads.dart';
import 'package:clipious/podcasts/services/podcast_background_refresh.dart';
import 'package:clipious/router.dart';
import 'package:clipious/settings/states/settings.dart';
import 'package:clipious/settings/views/components/app_updates.dart';
import 'package:clipious/utils.dart';
import 'package:clipious/utils/sembast_sqflite_database.dart';
import 'package:clipious/workmanager.dart';
import 'package:clipious/downloads/services/offline_discovery_refresh.dart';
import 'package:logging/logging.dart';
import 'package:package_info_plus/package_info_plus.dart';

import 'settings/models/db/app_logs.dart';
import 'settings/models/db/settings.dart';
import 'settings/models/theme_palette.dart';
import 'feedback/views/feedback_screenshot.dart';
import 'music/views/components/music_screen_privacy.dart';

final scaffoldKey = GlobalKey<ScaffoldMessengerState>();
bool isTv = false;

late MediaHandler mediaHandler;

final Logger log = Logger('main');

Future<void> main() async {
  var databaseReady = false;
  Logger.root.level =
      kDebugMode ? Level.FINEST : Level.INFO; // defaults to Level.INFO
  Logger.root.onRecord.listen((record) async {
    debugPrint(
        '[${record.level.name}] [${record.loggerName}] ${record.message}');
    // we don't want debug
    if (databaseReady &&
        (record.level == Level.INFO || record.level == Level.SEVERE)) {
      await db.insertLogs(AppLog(
          logger: record.loggerName,
          level: record.level.name,
          time: record.time,
          message: record.message,
          stacktrace: record.stackTrace?.toString()));
    }
  });

  HttpOverrides.global = MyHttpOverrides();

  VidereWidgetsBinding();
  if (Platform.isAndroid) AndroidAudioService.install();
  if (Platform.isLinux) {
    MediaKit.ensureInitialized();
    initializeLinuxAudio();
    LinuxVideoPlayer.openMedia =
        (uri, headers, isCurrent, inlineManifest, podcast) async {
      final route = await LinuxMediaRoute.open(
          uri: uri,
          headers: headers,
          isCurrent: isCurrent,
          inlineManifest: inlineManifest,
          podcast: podcast);
      return (
        uri: route.uri,
        close: route.close,
        isRetryableFailure: route.isRetryableFailure
      );
    };
  }
  VidereRecommendations.registerLicenses();
  registerUpstreamUiLicenses();

  final startup = await prepareStartupSession(
    prepareStorage: () async {
      packageInfo ??= await PackageInfo.fromPlatform();
      if (!databaseReady) {
        db = await SembastSqfDb.create();
        databaseReady = true;
      }
      await fileDb.syncOnStartup();
      await NetworkProxy.instance.initialize();
      if (Platform.isAndroid || Platform.isLinux) {
        await InstanceCertificates.instance.initialize();
      }
    },
    selectServer: () => db.getCurrentlySelectedServer(),
    detectTelevision: isDeviceTv,
  );
  PlaybackSync.start(db);
  unawaited(communityFilters.reloadForProfile());

  final selectedServer = startup.server;
  final hasServer = selectedServer != null;
  isTv = startup.television;
  appRouter = AppRouter(
      hasServer: hasServer,
      restoredLibrary:
          db.getSettings(restoredLibrarySettingName)?.value == 'true');

  late final SettingsCubit settings;
  AppLocalizations notificationLocale() =>
      lookupAppLocalizations(parseSavedLocale(settings.state.locale) ??
          basicLocaleListResolution(
              WidgetsBinding.instance.platformDispatcher.locales,
              AppLocalizations.supportedLocales));
  void startNotifications() =>
      unawaited(initializeNotifications(notificationLocale()));

  // Start the shared controller with the engine. Android can ask the media
  // session to play while there is no Activity to build the provider tree.
  final app = AppCubit(
      AppState(0, selectedServer, db.getHomeLayout(), profileId: db.profileId),
      onResume: () {
    unawaited(communityFilters.refreshIfStale());
    unawaited(reloadPodcastSubscriptions());
    startNotifications();
  });
  settings = SettingsCubit(SettingsState.init(), app);
  final player = PlayerCubit(PlayerState.init(null), settings,
      ownAudioDecoder: Platform.isAndroid || Platform.isLinux);
  final downloads = DownloadManagerCubit(const DownloadManagerState(), player,
      musicPrefetchPolicy: MusicPrefetchNetworkPolicy.instance,
      requestDownloadHostApproval: (origin, cancelled) async {
    final context = appRouter.navigatorKey.currentState?.overlay?.context;
    if (context == null ||
        !context.mounted ||
        WidgetsBinding.instance.lifecycleState != AppLifecycleState.resumed ||
        app.isClosed ||
        app.state.globalLoading ||
        app.state.sessionRecoveryRequired) {
      return null;
    }
    return showDownloadHostApproval(context, origin, cancelled: cancelled);
  });
  unawaited(startOfflineDiscoveryRefresh(downloads));
  final downloadNotifications = switch (defaultTargetPlatform) {
    TargetPlatform.android => DownloadNotifications.android(notificationLocale),
    TargetPlatform.linux =>
      createLinuxDownloadNotifications(notificationLocale),
    _ => null
  };
  if (downloadNotifications != null) {
    void syncDownloadNotifications(DownloadManagerState state) {
      if (notificationChannelsReady.value &&
          !app.isClosed &&
          !app.state.globalLoading &&
          !app.state.sessionRecoveryRequired &&
          app.state.profileId == db.profileId) {
        downloadNotifications.observe(state, db.profileId);
      }
    }

    notificationChannelsReady
        .addListener(() => syncDownloadNotifications(downloads.state));
    downloads.stream.listen(syncDownloadNotifications);
    app.stream.listen((_) => syncDownloadNotifications(downloads.state));
    NotificationController.onDownloadRetry =
        downloads.retryDownloadFromNotification;
  }

  app.scheduleStartupSessionCheck();
  WidgetsBinding.instance.addPostFrameCallback((_) {
    unawaited(configureBackgroundService(settings));
    unawaited(startPodcastBackgroundRefresh());
    if (Platform.isAndroid) unawaited(_setHighRefreshRate());
  });
  runApp(VidereFeedbackHost(
    child: MultiBlocProvider(providers: [
      BlocProvider.value(value: app),
      BlocProvider.value(value: settings),
      BlocProvider.value(value: player),
      BlocProvider.value(value: downloads),
    ], child: MyApp(downloadNotifications: downloadNotifications)),
  ));
  // Notification services can wait on native replies while the app opens.
  startNotifications();
}

Future<void> _setHighRefreshRate() async {
  try {
    await FlutterDisplayMode.setHighRefreshRate();
  } catch (error) {
    log.severe('Failed to set high refresh mode', error);
  }
}

late ColorScheme darkColorScheme;

class MyApp extends StatefulWidget {
  const MyApp({super.key, this.downloadNotifications});

  final DownloadNotifications? downloadNotifications;

  @override
  State<MyApp> createState() => _MyAppState();
}

class _MyAppState extends State<MyApp> {
  Route<void>? _openedAudioPage;
  VoidCallback? _retireOpenedAudio;
  Object? _announcedPlaybackSource;

  @override
  void initState() {
    super.initState();
    if (Platform.isLinux && Platform.environment['VIDERE_LINUX_SMOKE'] == '1') {
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (mounted) debugPrint('Videre Linux ready');
      });
    }
  }

  void _announcePlaybackInstance(BuildContext context, PlayerState state) {
    final video = state.currentlyPlaying;
    final route = video?.playbackConnection;
    final source = video?.playbackSourceId;
    if (source == null ||
        identical(source, _announcedPlaybackSource) ||
        route?.isInstanceFallback != true ||
        !route!.isAdmitted(db)) {
      return;
    }
    final server = route.server;
    final name = server.name.trim();
    final label = name.isEmpty ? Uri.parse(server.url).host : name;
    final messenger = scaffoldKey.currentState;
    if (messenger == null) return;
    _announcedPlaybackSource = source;
    messenger.showSnackBar(SnackBar(
        duration: const Duration(seconds: 3),
        content: Text(AppLocalizations.of(context)!.playingOnInstance(label))));
  }

  Future<void> _openAudio(
      PlayerCubit player, Uri uri, bool Function() isCurrent) async {
    final file = await LocalMusicLibrary.instance
        .resolveOpenedAudio(uri, isCurrent: isCurrent);
    await WidgetsBinding.instance.endOfFrame;
    if (!mounted || !isCurrent() || player.isClosed) return;
    final navigator = appRouter.navigatorKey.currentState;
    if (navigator == null) return;
    if (file == null) {
      final context = navigator.context;
      if (!context.mounted) return;
      scaffoldKey.currentState?.showSnackBar(SnackBar(
          content: Text(AppLocalizations.of(context)!.musicSourceUnavailable)));
      return;
    }
    final hasPlayerSurface = !isTv &&
        appRouter.hasEntries &&
        appRouter.current.name == MainRoute.name;
    if (!hasPlayerSurface && _openedAudioPage?.isActive != true) {
      final page = MaterialPageRoute<void>(
          builder: (_) => OpenedAudioPlaybackPage(television: isTv));
      _openedAudioPage = page;
      unawaited(navigator.push(page).then((_) {
        if (!identical(_openedAudioPage, page)) return;
        _openedAudioPage = null;
        final retire = _retireOpenedAudio;
        _retireOpenedAudio = null;
        retire?.call();
      }));
    }
    final page = _openedAudioPage;
    if (page?.isActive != true) {
      await player.playOpenedAudio(file, isCurrent: isCurrent);
      return;
    }
    bool ownsPage() => identical(_openedAudioPage, page) && page!.isActive;
    final retire = await player.playOpenedAudio(file,
        isCurrent: () => isCurrent() && ownsPage());
    if (retire == null) return;
    if (ownsPage()) {
      _retireOpenedAudio = retire;
    } else {
      retire();
    }
  }

  @override
  Widget build(BuildContext context) {
    final app = context.read<AppCubit>();
    final player = context.read<PlayerCubit>();
    final downloads = context.read<DownloadManagerCubit>();
    final settings = context.read<SettingsCubit>();
    player.saveMusicHomeWidgetSong = (entry, isCurrent) {
      // The widget's Activity can be resuming a retained playback engine.
      WidgetsBinding.instance.addPostFrameCallback((_) {
        final context = appRouter.navigatorKey.currentState?.overlay?.context;
        if (context != null && context.mounted && isCurrent()) {
          unawaited(MusicLibraryActions.savePlayingSong(context, entry,
              isCurrent: isCurrent));
        }
      });
      WidgetsBinding.instance.ensureVisualUpdate();
    };
    MusicPlaylistSaveNotification.onOpen = player.musicMediaSave.open;
    MusicPlaylistSaveNotification.onDismiss = player.musicMediaSave.dismiss;
    app.bindOpenedAudio((uri, current) => _openAudio(player, uri, current));
    NotificationController.canHandleActions = () =>
        !app.isClosed &&
        !app.state.globalLoading &&
        !app.state.sessionRecoveryRequired;
    app.clearSessionNotifications = () async {
      await widget.downloadNotifications?.clear();
      await dismissSessionNotifications();
    };
    app.beforeAccountSwitch = () async {
      await downloads.pauseForProfileSwitch();
      await widget.downloadNotifications?.clear();
      await PodcastDownloads.forProfile(db, db.profileId).cancelAll();
      await player.prepareForProfileSwitch();
      await dismissSessionNotifications();
    };
    app.afterAccountSwitch = () async {
      unawaited(communityFilters.reloadForProfile());
      await settings.reloadForProfile();
      await player.reloadForProfile();
      await downloads.reloadForProfile();
    };
    app.beforeInstanceSwitch =
        () => PlayerCubit.prepareRuntimePlayersForInstanceSwitch(db.profileId);
    app.onInstanceSwitched = () {
      // Discard account-specific pages while leaving the player mounted.
      if (isTv) {
        appRouter.popUntil((route) =>
            route.isFirst ||
            identical(route, _openedAudioPage) ||
            route.settings.name == TvPlayerRoute.name ||
            route.settings.name == MusicRoute.name);
      } else {
        appRouter
            .innerRouterOf<StackRouter>(MainRoute.name)
            ?.popUntil((route) => route.isFirst);
      }
    };
    app.resetNavigation = (openHome) async {
      await appRouter.replaceAll(
          isTv
              ? (openHome
                  ? [const TvHomeRoute()]
                  : [const TvWelcomeWizardRoute()])
              : (openHome ? [const MainRoute()] : [const WelcomeWizardRoute()]),
          updateExistingRoutes: false);
    };
    return BlocBuilder<AppCubit, AppState>(
        buildWhen: (previous, current) =>
            previous.server != current.server ||
            previous.profileId != current.profileId ||
            previous.sessionRevision != current.sessionRevision ||
            previous.globalLoading != current.globalLoading ||
            previous.sessionRecoveryRequired != current.sessionRecoveryRequired,
        // we want to rebuild only when anything other than the navigation index is changed
        builder: (context, state) {
          final palette =
              context.select((SettingsCubit value) => value.state.themePalette);
          bool useBlackBackground = context
              .select((SettingsCubit value) => value.state.blackBackground);
          String? locale =
              context.select((SettingsCubit value) => value.state.locale);
          final motionPreference = context
              .select((SettingsCubit value) => value.state.motionPreference);
          final musicScreenPrivacy = context
              .select((SettingsCubit value) => value.state.musicScreenPrivacy);
          final checkUpdates = context
              .select((SettingsCubit value) => value.state.appUpdateChecks);
          ThemeMode themeMode =
              context.select((SettingsCubit value) => value.state.themeMode);

          var navigationBarBehavior = context
              .select((SettingsCubit s) => s.state.navigationBarLabelBehavior);

          return DynamicColorBuilder(
              builder: (ColorScheme? lightDynamic, ColorScheme? darkDynamic) {
            ColorScheme lightColorScheme;

            if (palette == ThemePalette.dynamicColors &&
                lightDynamic != null &&
                darkDynamic != null) {
              lightColorScheme = lightDynamic.harmonized();
              darkColorScheme = darkDynamic.harmonized();
            } else {
              lightColorScheme = palette.seededScheme(Brightness.light);
              darkColorScheme = palette.seededScheme(Brightness.dark);
            }

            if (useBlackBackground) {
              darkColorScheme = darkColorScheme.copyWith(surface: Colors.black);
            }

            final savedLocale = parseSavedLocale(locale);
            log.fine('Saved locale: $savedLocale');

            var colors = getColorSchemeOutsideOfMaterial(context,
                dark: darkColorScheme, light: lightColorScheme);

            var navigationBarTheme = NavigationBarThemeData(
              elevation: 0,
              backgroundColor: colors.surface,
              labelBehavior: navigationBarBehavior,
            );

            var navigationRailTheme = NavigationRailThemeData(
              elevation: 0,
              backgroundColor: colors.surface,
            );

            var appBarTheme = AppBarTheme(
                backgroundColor: colors.surface,
                elevation: 0,
                scrolledUnderElevation: 0,
                systemOverlayStyle: getUiOverlayStyle(context,
                    dark: darkColorScheme, light: lightColorScheme));

            var sliderTheme =
                const SliderThemeData(inactiveTrackColor: Colors.blue);

            return MaterialApp.router(
              builder: (context, child) => MotionScope(
                  preference: motionPreference,
                  child: Stack(children: [
                    BlocListener<PlayerCubit, PlayerState>(
                        listenWhen: (previous, current) =>
                            !identical(
                                previous.mediaEvent, current.mediaEvent) &&
                            current.mediaEvent.state == MediaState.playing &&
                            current.mediaEvent.type == MediaEventType.play,
                        listener: _announcePlaybackInstance,
                        child: SessionFocusGuard(
                            blocked: state.globalLoading ||
                                state.sessionRecoveryRequired,
                            restoreFocus: isTv,
                            child: MusicScreenPrivacyScope(
                                enabled: musicScreenPrivacy,
                                child: KeyedSubtree(
                                    key: ValueKey(state.routeRevision),
                                    child: HomeFeedWarmHost(child: child!))))),
                    if (!state.globalLoading && !state.sessionRecoveryRequired)
                      const MusicSkipNotice(),
                    if (checkUpdates &&
                        !state.globalLoading &&
                        !state.sessionRecoveryRequired)
                      IdleAppUpdateCheck(
                          key: ValueKey(
                              (state.profileId, state.sessionRevision))),
                    if (state.sessionRecoveryRequired)
                      Positioned.fill(
                        child: Material(
                            color: Theme.of(context).colorScheme.surface,
                            child: SafeArea(
                                child: Center(
                                    child: Padding(
                                        padding: const EdgeInsets.all(24),
                                        child: Column(
                                            mainAxisSize: MainAxisSize.min,
                                            children: [
                                              Text(
                                                  AppLocalizations.of(context)!
                                                      .profileRecoveryRequired,
                                                  textAlign: TextAlign.center),
                                              const SizedBox(height: 16),
                                              Shortcuts(
                                                  shortcuts: {
                                                    LogicalKeySet(
                                                            LogicalKeyboardKey
                                                                .select):
                                                        const ActivateIntent(),
                                                  },
                                                  child: FilledButton(
                                                      autofocus: true,
                                                      onPressed:
                                                          state.globalLoading
                                                              ? null
                                                              : () async {
                                                                  try {
                                                                    await app
                                                                        .retrySessionRecovery();
                                                                  } on SessionRecoveryRequired {
                                                                    // The recovery notice remains visible for another retry.
                                                                  }
                                                                },
                                                      child: Text(
                                                          AppLocalizations.of(
                                                                  context)!
                                                              .retry))),
                                            ]))))),
                      ),
                    if (state.globalLoading)
                      const Positioned.fill(
                          child: AbsorbPointer(
                              child: ColoredBox(
                                  color: Color(0x33000000),
                                  child: Center(
                                      child: CircularProgressIndicator())))),
                  ])),
              routerConfig: appRouter.config(
                  navigatorObservers: () => [MyRouteObserver()],
                  includePrefixMatches: true),
              locale: savedLocale,
              localizationsDelegates: AppLocalizations.localizationsDelegates,
              localeListResolutionCallback: (locales, _) =>
                  savedLocale ?? resolveDeviceAppLocale(locales),
              supportedLocales: AppLocalizations.supportedLocales,
              scaffoldMessengerKey: scaffoldKey,
              debugShowCheckedModeBanner: false,
              themeMode: ThemeMode.values.firstWhere(
                  (element) => element.name == themeMode.name,
                  orElse: () => ThemeMode.system),
              title: 'Videre',
              theme: ThemeData(
                  useMaterial3: true,
                  colorScheme: lightColorScheme,
                  navigationBarTheme: navigationBarTheme,
                  navigationRailTheme: navigationRailTheme,
                  appBarTheme: appBarTheme,
                  sliderTheme: sliderTheme.copyWith(
                      inactiveTrackColor: lightColorScheme.secondaryContainer),
                  progressIndicatorTheme: ProgressIndicatorThemeData(
                      circularTrackColor: lightColorScheme.secondaryContainer
                          .withValues(alpha: 0.8))),
              darkTheme: ThemeData(
                  useMaterial3: true,
                  colorScheme: darkColorScheme,
                  appBarTheme: appBarTheme,
                  navigationBarTheme: navigationBarTheme,
                  navigationRailTheme: navigationRailTheme,
                  sliderTheme: sliderTheme.copyWith(
                      inactiveTrackColor: darkColorScheme.secondaryContainer),
                  progressIndicatorTheme: ProgressIndicatorThemeData(
                      circularTrackColor: darkColorScheme.secondaryContainer
                          .withValues(alpha: 0.8))),
            );
          });
        });
  }
}
