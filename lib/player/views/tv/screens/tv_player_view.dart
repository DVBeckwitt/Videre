import 'package:auto_route/annotations.dart';
import 'package:clipious/downloads/models/downloaded_video.dart';
import 'package:clipious/l10n/generated/app_localizations.dart';
import 'package:clipious/player/models/media_event.dart';
import 'package:clipious/utils/motion.dart';
import 'package:clipious/videos/models/video.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_bloc/flutter_bloc.dart';
import 'package:clipious/player/states/player.dart';
import 'package:clipious/player/views/components/video_retry_notice.dart';
import 'package:clipious/player/views/components/video_player.dart';
import 'package:clipious/player/views/components/remote_control.dart';
import 'package:clipious/settings/states/settings.dart';

import '../../../../main.dart';
import '../../../../music/views/components/music_selection_feedback.dart';
import '../../../../music/views/screens/music.dart';
import '../../../../playlists/models/playlist_reference.dart';
import '../../../../playlists/services/playlist_load_session.dart';
import '../../../../router.dart';
import '../../../../settings/models/db/server.dart';

@RoutePage()
class TvPlayerScreen extends StatefulWidget {
  final List<Video> videos;
  final bool resumeSession;
  final Duration? startAt;
  final bool receiveRemote;
  final PlaylistReference? playlistReference;
  final PlaylistLoadSession? playlistLoader;
  final int startIndex;
  final bool skipUnavailableOnStart;
  final bool? audio;
  final DownloadedVideo? _download;
  final Server? _instance;
  final bool _fromMusic;
  final PlayerCubit? musicOwner;

  const TvPlayerScreen(
      {super.key,
      required this.videos,
      this.resumeSession = false,
      this.startAt,
      this.playlistReference,
      this.playlistLoader,
      this.startIndex = 0,
      this.skipUnavailableOnStart = true,
      this.audio,
      this.receiveRemote = false})
      : musicOwner = null,
        _download = null,
        _instance = null,
        _fromMusic = false;

  const TvPlayerScreen.download(
      {super.key,
      required DownloadedVideo download,
      required bool fromMusic,
      this.musicOwner})
      : assert(musicOwner == null || fromMusic),
        _download = download,
        _instance = null,
        _fromMusic = fromMusic,
        videos = const [],
        resumeSession = false,
        startAt = null,
        receiveRemote = false,
        playlistReference = null,
        playlistLoader = null,
        startIndex = 0,
        skipUnavailableOnStart = true,
        audio = null;

  const TvPlayerScreen._onInstance({
    required this.videos,
    required Server choice,
    this.playlistReference,
    this.playlistLoader,
    this.startIndex = 0,
    this.startAt,
    this.audio = false,
  })  : musicOwner = null,
        _instance = choice,
        _download = null,
        _fromMusic = false,
        resumeSession = false,
        receiveRemote = false,
        skipUnavailableOnStart = false;

  static Future<void> playOnInstance(
          BuildContext context, Video video, Server choice) =>
      Navigator.of(context).push<void>(MaterialPageRoute(
        settings: const RouteSettings(name: TvPlayerRoute.name),
        builder: (_) =>
            TvPlayerScreen._onInstance(videos: [video], choice: choice),
      ));

  static Future<void> playPlaylistOnInstance(
    BuildContext context,
    List<Video> videos,
    Server choice, {
    required PlaylistReference reference,
    required PlaylistLoadSession loader,
    required int startIndex,
    Duration? startAt,
    bool? audio,
  }) =>
      Navigator.of(context).push<void>(MaterialPageRoute(
        settings: const RouteSettings(name: TvPlayerRoute.name),
        builder: (_) => TvPlayerScreen._onInstance(
          videos: videos,
          choice: choice,
          playlistReference: reference,
          playlistLoader: loader,
          startIndex: startIndex,
          startAt: startAt,
          audio: audio,
        ),
      ));

  @override
  State<TvPlayerScreen> createState() => _TvPlayerScreenState();
}

class _TvPlayerScreenState extends State<TvPlayerScreen> {
  bool _openedReceiver = false;

  Widget _providePlayer(BuildContext context, {required Widget child}) {
    if (widget.musicOwner case final owner?) {
      return BlocProvider.value(value: owner, child: child);
    }
    final settings = context.read<SettingsCubit>();
    return BlocProvider(
      create: (context) => PlayerCubit(
          PlayerState.init(widget.videos).copyWith(
              startAt: widget.startAt,
              offlineVideos: [if (widget._download case final item?) item]),
          settings,
          resume: widget.resumeSession,
          fromMusic: widget._fromMusic,
          playlistReference: widget.playlistReference,
          playlistLoader: widget.playlistLoader,
          startIndex: widget.startIndex,
          skipUnavailableOnStart: widget.skipUnavailableOnStart,
          initialPlaybackInstance: widget._instance,
          playlistAudio: widget.audio),
      child: child,
    );
  }

  @override
  Widget build(BuildContext context) {
    return _providePlayer(
      context,
      child: Theme(
        data: ThemeData(useMaterial3: true, colorScheme: darkColorScheme),
        child: Shortcuts(
          shortcuts: {
            LogicalKeySet(LogicalKeyboardKey.select): const ActivateIntent(),
          },
          child: Scaffold(
            body: Stack(
              fit: StackFit.passthrough,
              children: [
                BlocBuilder<PlayerCubit, PlayerState>(
                  buildWhen: (before, after) =>
                      !identical(
                          before.currentlyPlaying, after.currentlyPlaying) ||
                      !identical(before.offlineCurrentlyPlaying,
                          after.offlineCurrentlyPlaying) ||
                      before.isAudio != after.isAudio ||
                      before.startAt != after.startAt ||
                      !after.hasVideo &&
                          before.mediaEvent.state != after.mediaEvent.state,
                  builder: (context, state) {
                    if (widget.receiveRemote && !_openedReceiver) {
                      _openedReceiver = true;
                      WidgetsBinding.instance.addPostFrameCallback((_) {
                        if (context.mounted) {
                          RemoteControlButton.show(
                              context, context.read<PlayerCubit>(),
                              startReceiving: true);
                        }
                      });
                    }
                    if (!state.hasVideo) {
                      if (widget._download != null ||
                          widget._instance != null) {
                        return Center(
                          child: state.mediaEvent.state == MediaState.error
                              ? Text(widget._instance != null
                                  ? AppLocalizations.of(context)!
                                      .playbackInstanceChangeFailed
                                  : AppLocalizations.of(context)!
                                      .couldntLoadVideo)
                              : const MotionLoadingIndicator(
                                  child: CircularProgressIndicator()),
                        );
                      }
                      return Center(
                          child: RemoteControlButton(
                              player: context.read<PlayerCubit>()));
                    }
                    return SizedBox.expand(
                      child: state.isAudio
                          ? MusicScreen.tvAudio(
                              video: state.currentlyPlaying,
                              offlineVideo: state.offlineCurrentlyPlaying,
                            )
                          : VideoPlayer(
                              video: state.currentlyPlaying,
                              offlineVideo: state.offlineCurrentlyPlaying,
                              startAt: state.startAt,
                              miniPlayer: false,
                              playNow: true,
                              disableControls: true,
                            ),
                    );
                  },
                ),
                const Positioned.fill(child: PlayerRetryIndicator()),
                const MusicSelectionFeedback(),
              ],
            ),
          ),
        ),
      ),
    );
  }
}
