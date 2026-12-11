import 'dart:async';

import 'package:clipious/downloads/models/downloaded_video.dart';
import 'package:clipious/l10n/generated/app_localizations.dart';
import 'package:clipious/main.dart' show isTv;
import 'package:clipious/player/models/local_music_playback.dart';
import 'package:clipious/player/states/player.dart';
import 'package:clipious/utils.dart' show prettyDurationCustom;
import 'package:clipious/videos/models/video.dart';
import 'package:flutter/material.dart';
import 'package:flutter/scheduler.dart';
import 'package:flutter_bloc/flutter_bloc.dart';

import '../../services/local_music_library.dart';
import '../screens/music.dart';
import 'music_playback_artwork.dart';

/// Shows the saved Music occurrence while Watch still owns the player.
class SuspendedMusicControls extends StatefulWidget {
  const SuspendedMusicControls({super.key});

  @override
  State<SuspendedMusicControls> createState() => _SuspendedMusicControlsState();
}

class _SuspendedMusicControlsState extends State<SuspendedMusicControls> {
  bool _busy = false;
  Listenable? _revision;
  bool _refreshScheduled = false;
  (LocalMusicLibrary, String)? _requestedDeviceTrack;

  void _refreshPreview() {
    // Closing a TV route captures its queue while Flutter unmounts its player.
    // The checkpoint is already available; rebuild the preview after disposal.
    if (WidgetsBinding.instance.schedulerPhase ==
        SchedulerPhase.persistentCallbacks) {
      if (_refreshScheduled) return;
      _refreshScheduled = true;
      WidgetsBinding.instance.addPostFrameCallback((_) {
        _refreshScheduled = false;
        if (mounted) setState(() {});
      });
    } else {
      setState(() {});
    }
  }

  @override
  void dispose() {
    _revision?.removeListener(_refreshPreview);
    super.dispose();
  }

  Future<void> _play(PlayerCubit player) async {
    if (_busy) return;
    setState(() => _busy = true);
    try {
      if (isTv) {
        await MusicScreen.resumeSuspendedOnTv(context, player);
      } else if (!await player.resumeSuspendedMusic() && mounted) {
        ScaffoldMessenger.of(context).showSnackBar(SnackBar(
            content: Text(AppLocalizations.of(context)!.musicPlaybackError)));
      }
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final player = context.select((PlayerCubit? player) => player);
    final revision = player?.suspendedMusicRevision;
    if (!identical(_revision, revision)) {
      _revision?.removeListener(_refreshPreview);
      _revision = revision;
      revision?.addListener(_refreshPreview);
    }
    if (player == null) return const SizedBox.shrink();
    final visible = TickerMode.of(context);
    final session = player.suspendedMusicSession;
    if (session == null) {
      _requestedDeviceTrack = null;
      return const SizedBox.shrink();
    }
    if (session.currentDeviceId case final id?) {
      final library = LocalMusicLibrary.instance;
      final track = (library, id);
      if (visible &&
          _requestedDeviceTrack != track &&
          player.suspendedMusicEntry == null) {
        _requestedDeviceTrack = track;
        unawaited(library.loadForPlayback([localMusicTrackId(id)]));
      }
      return ListenableBuilder(
        listenable: library,
        builder: (context, _) => _buildRow(context, player),
      );
    }
    return _buildRow(context, player);
  }

  Widget _buildRow(BuildContext context, PlayerCubit player) {
    final session = player.suspendedMusicSession;
    if (session == null) return const SizedBox.shrink();
    final entry = player.suspendedMusicEntry;
    final video = entry is Video ? entry : null;
    final download = entry is DownloadedVideo ? entry : null;
    final metadata = video?.musicMetadata ?? download?.musicMetadata;
    final locals = AppLocalizations.of(context)!;
    final collection = session.queueTitle ?? metadata?.album;
    final title =
        metadata?.title ?? video?.title ?? download?.title ?? collection;
    final artist = metadata?.artist.trim() ?? '';
    final details = [
      if (artist.isNotEmpty) artist,
      if (collection != null && collection != title && collection != artist)
        collection,
      if (artist.isEmpty &&
          collection == null &&
          isLocalMusicPlaybackId(entry?.videoId ?? session.currentDeviceId))
        locals.onDevice,
      if (session.position > Duration.zero)
        prettyDurationCustom(session.position),
    ];
    return Padding(
      padding: const EdgeInsets.fromLTRB(12, 4, 12, 4),
      child: Material(
        key: const ValueKey('suspended-music'),
        color: Theme.of(context).colorScheme.surfaceContainerHigh,
        borderRadius: BorderRadius.circular(12),
        child: ListTile(
          contentPadding: const EdgeInsetsDirectional.only(start: 8, end: 4),
          leading: ClipRRect(
            borderRadius: BorderRadius.circular(6),
            child: SizedBox.square(
              dimension: 44,
              child: MusicPlaybackArtwork(
                music: metadata,
                video: video,
                offline: download,
                placeholderSize: 24,
              ),
            ),
          ),
          title: Text(title ?? locals.musicResume,
              maxLines: 1, overflow: TextOverflow.ellipsis),
          subtitle: details.isEmpty
              ? null
              : Text(details.join(' · '),
                  maxLines: 1, overflow: TextOverflow.ellipsis),
          trailing: Row(mainAxisSize: MainAxisSize.min, children: [
            IconButton(
              key: const ValueKey('suspended-music-play'),
              tooltip: locals.musicResume,
              onPressed: _busy ? null : () => _play(player),
              icon: _busy
                  ? const SizedBox.square(
                      dimension: 22,
                      child: CircularProgressIndicator(strokeWidth: 2),
                    )
                  : const Icon(Icons.play_arrow),
            ),
            IconButton(
              key: const ValueKey('suspended-music-dismiss'),
              tooltip: MaterialLocalizations.of(context).closeButtonTooltip,
              onPressed: _busy ? null : player.discardSuspendedMusic,
              icon: const Icon(Icons.close),
            ),
          ]),
        ),
      ),
    );
  }
}
