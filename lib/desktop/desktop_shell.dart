import 'dart:async';

import 'package:auto_route/auto_route.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_bloc/flutter_bloc.dart';

import '../app/states/app.dart';
import '../music/views/components/music_home_warm_host.dart';
import '../music/views/components/music_selection_feedback.dart';
import '../music/views/screens/music_mode.dart';
import '../player/states/interfaces/media_player.dart';
import '../player/states/player.dart';
import '../player/views/components/player.dart';
import '../player/views/components/video_retry_notice.dart';
import '../podcasts/views/podcast_player_controls.dart';
import '../router.dart';
import '../settings/states/settings.dart';
import '../settings/views/components/profile_picker.dart';
import 'desktop_frame.dart';
import 'desktop_navigation.dart';
import 'desktop_queue.dart';
import 'desktop_shortcuts.dart';
import 'desktop_transport.dart';

class DesktopShell extends StatefulWidget {
  const DesktopShell({super.key, required this.child});
  final Widget child;

  @override
  State<DesktopShell> createState() => _DesktopShellState();
}

class _DesktopShellState extends State<DesktopShell> {
  static const _window = MethodChannel('videre/desktop');
  bool _queueOpen = false;

  void _toggleQueue() => setState(() => _queueOpen = !_queueOpen);

  bool _command(DesktopCommand command) {
    final player = context.read<PlayerCubit>();
    final state = player.state;
    final podcasts = player.podcasts;
    final active = state.hasVideo && !state.isHidden && !state.isClosing;
    final full = state.fullScreenState == FullScreenState.fullScreen;
    switch (command) {
      case DesktopCommand.search:
        _search();
      case DesktopCommand.queue:
        if (podcasts.active) return false;
        if (full) player.setFullScreen(FullScreenState.notFullScreen);
        _toggleQueue();
      case DesktopCommand.settings:
        _select(const SettingsRoute());
      case DesktopCommand.shortcuts:
        unawaited(showDesktopShortcuts(context));
      case DesktopCommand.back:
      case DesktopCommand.closePanel:
        if (full) {
          player.setFullScreen(FullScreenState.notFullScreen);
        } else if (_queueOpen) {
          _toggleQueue();
        } else if (active && !state.isMini) {
          player.showMiniPlayer();
        } else if (context.router.canPop()) {
          context.router.maybePop();
        } else {
          return false;
        }
      case DesktopCommand.fullscreen:
        if (!active || state.isAudio) return false;
        if (state.isMini) player.showBigPlayer();
        player.setFullScreen(
            full ? FullScreenState.notFullScreen : FullScreenState.fullScreen);
      case DesktopCommand.playPause:
        if (podcasts.active) {
          unawaited(podcasts.canPause ? podcasts.pause() : podcasts.resume());
        } else if (active) {
          player.toggleFromControls();
        } else {
          return false;
        }
      case DesktopCommand.seekBack:
      case DesktopCommand.seekForward:
        final delta =
            Duration(seconds: command == DesktopCommand.seekForward ? 10 : -10);
        if (podcasts.active) {
          unawaited(podcasts.seek(podcasts.position + delta));
        } else if (active && player.canSeekCurrentMedia) {
          final target = (state.position + delta)
              .inMilliseconds
              .clamp(0, player.duration.inMilliseconds);
          player.seek(Duration(milliseconds: target));
        } else {
          return false;
        }
      case DesktopCommand.quieter:
      case DesktopCommand.louder:
        if (podcasts.active) return false;
        final step = command == DesktopCommand.louder ? 0.05 : -0.05;
        player.setDesktopVolume(player.desktopVolume.value + step);
    }
    return true;
  }

  void _browse() {
    final player = context.read<PlayerCubit>();
    if (!player.state.isHidden && !player.state.isMini) player.showMiniPlayer();
  }

  void _select(PageRouteInfo destination) {
    _browse();
    final router = context.router;
    final sections = desktopSections(context.read<SettingsCubit>().state);
    final music = destination.routeName == MainMusicRoute.name;
    final index = music
        ? sections.length
        : sections
            .indexWhere((s) => s.route!.routeName == destination.routeName);
    if (index < 0) {
      router.navigate(destination);
      return;
    }
    if (music) MusicHomeWarmHost.prepareForNavigation(context);
    final tabs = router.innerRouterOf<TabsRouter>(MainContentRoute.name);
    if (tabs != null &&
        index < tabs.pageCount &&
        router.current.name == MainContentRoute.name) {
      tabs.setActiveIndex(index);
    } else {
      router.navigate(MainContentRoute(children: [destination]));
    }
  }

  void _search() {
    _browse();
    final router = context.router;
    final tabs = router.innerRouterOf<TabsRouter>(MainContentRoute.name);
    if (router.current.name == MainContentRoute.name &&
        tabs != null &&
        tabs.current.name == MainMusicRoute.name) {
      unawaited(MainMusicTab.openSearch(tabs));
    } else {
      router.navigate(SearchRoute());
    }
  }

  @override
  Widget build(BuildContext context) {
    final router = context.watchRouter;
    final player = context.read<PlayerCubit>();
    final podcasts = player.podcasts;
    final loading = context.select((AppCubit app) => app.state.globalLoading);
    final fullscreen = context.select((PlayerCubit p) =>
        p.state.fullScreenState == FullScreenState.fullScreen);
    final sections =
        context.select((SettingsCubit s) => desktopSections(s.state));
    return BlocListener<PlayerCubit, PlayerState>(
      listenWhen: (a, b) => a.fullScreenState != b.fullScreenState,
      listener: (_, state) => unawaited(_window.invokeMethod<void>(
          'setFullscreen',
          state.fullScreenState == FullScreenState.fullScreen)),
      child: DesktopShortcuts(
          onCommand: loading ? (_) => false : _command,
          child: ListenableBuilder(
            listenable: Listenable.merge(
                [podcasts.episodeChanges, player.musicSelectionFeedback]),
            builder: (context, _) {
              final podcast = podcasts.active &&
                  player.musicSelectionFeedback.value?.showOpeningPlayer !=
                      true;
              return Stack(children: [
                DesktopFrame(
                  fullscreen: fullscreen,
                  sidebar: (compact, toggle) => ListenableBuilder(
                    listenable: router.root,
                    builder: (context, _) => DesktopSidebar(
                      compact: compact,
                      sections: sections,
                      current: router.current.name == SearchRoute.name
                          ? SearchRoute.name
                          : router.topRoute.name,
                      onToggle: toggle,
                      onSelect: _select,
                      onSearch: _search,
                      onProfiles: () => showProfilePicker(context),
                      onShortcuts: () => showDesktopShortcuts(context),
                    ),
                  ),
                  onCloseQueue: _toggleQueue,
                  queue: _queueOpen && !podcast
                      ? DesktopQueue(onClose: _toggleQueue)
                      : null,
                  transport: podcast
                      ? PodcastPlaybackBar(controller: podcasts)
                      : ValueListenableBuilder<double>(
                          valueListenable: player.desktopVolume,
                          builder: (context, volume, _) => DesktopTransport(
                            onExpand: player.showBigPlayer,
                            onToggleQueue: _toggleQueue,
                            queueOpen: _queueOpen,
                            volume: volume,
                            onVolumeChanged: player.setDesktopVolume,
                          ),
                        ),
                  content: LayoutBuilder(
                      builder: (context, box) =>
                          Stack(fit: StackFit.expand, children: [
                            widget.child,
                            if (!podcast)
                              Player(box.maxHeight,
                                  key: const ValueKey('main-player'),
                                  suppressMini: true),
                            if (!podcast && !loading)
                              const Positioned.fill(
                                  child: PlayerRetryIndicator()),
                            const MusicSelectionFeedback(),
                          ])),
                ),
                if (loading)
                  const Positioned.fill(
                      child: ColoredBox(
                          color: Colors.black38,
                          child: Center(child: CircularProgressIndicator()))),
              ]);
            },
          )),
    );
  }
}
