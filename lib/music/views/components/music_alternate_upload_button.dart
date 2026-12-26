import 'package:flutter/material.dart';
import 'package:flutter_bloc/flutter_bloc.dart';

import '../../../l10n/generated/app_localizations.dart';
import '../../../player/states/player.dart';
import '../../../player/views/components/player_modal_back_handler.dart';
import '../../../playlists/models/playlist_reference.dart';
import '../../../videos/models/video.dart';
import '../../models/music_alternate_upload.dart';
import 'package:clipious/utils/media_duration.dart';

class MusicAlternateUploadButton extends StatelessWidget {
  final PlayerCubit player;

  const MusicAlternateUploadButton({super.key, required this.player});

  @override
  Widget build(BuildContext context) => ValueListenableBuilder<List<Video>>(
        valueListenable: player.alternateMusicUploadChoices,
        builder: (context, choices, _) => choices.isEmpty
            ? const SizedBox.shrink()
            : TextButton.icon(
                onPressed: () =>
                    showMusicAlternateUploads(context, player, choices),
                icon: const Icon(Icons.library_music_outlined),
                label: Text(
                    AppLocalizations.of(context)!.musicChooseAnotherVersion),
              ),
      );
}

class SkippedMusicVersionButton extends StatefulWidget {
  final String occurrenceId;
  final String videoId;
  final PlaylistReference? playlist;

  const SkippedMusicVersionButton({
    super.key,
    required this.occurrenceId,
    required this.videoId,
    this.playlist,
  });

  @override
  State<SkippedMusicVersionButton> createState() =>
      _SkippedMusicVersionButtonState();
}

class _SkippedMusicVersionButtonState extends State<SkippedMusicVersionButton> {
  bool _searching = false;

  Future<void> _find() async {
    if (_searching) return;
    final player = context.read<PlayerCubit>();
    final id = widget.occurrenceId;
    final videoId = widget.videoId;
    final playlist = widget.playlist;
    bool current() =>
        mounted &&
        widget.occurrenceId == id &&
        widget.videoId == videoId &&
        widget.playlist == playlist;
    final locals = AppLocalizations.of(context)!;
    setState(() => _searching = true);
    try {
      final result = await player.findSkippedMusicVersion(id, videoId,
          playlist: playlist, isCurrent: current, choose: (choices) {
        if (!current()) return Future.value(null);
        return showDialog<Video>(
            context: context,
            builder: (_) => BlocBuilder<PlayerCubit, PlayerState>(
                bloc: player,
                builder: (context, _) => _uploadDialog(
                    context,
                    current() &&
                            player.isSkippedMusicVersionTarget(id, videoId,
                                playlist: playlist)
                        ? choices
                        : const [])));
      });
      if (!mounted || !current()) return;
      final message = switch (result) {
        MusicAlternateUploadStatus.exhausted => locals.musicNoOtherVersion,
        MusicAlternateUploadStatus.rateLimited =>
          locals.instanceRateLimitedHelp,
        MusicAlternateUploadStatus.blockedOrigin =>
          locals.playbackSeparateMediaHost,
        MusicAlternateUploadStatus.instanceUnavailable =>
          locals.musicSourceUnavailable,
        _ => null,
      };
      if (message != null) {
        ScaffoldMessenger.maybeOf(context)
            ?.showSnackBar(SnackBar(content: Text(message)));
      }
    } finally {
      if (mounted) setState(() => _searching = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final visible = context.select((PlayerCubit? player) =>
        player != null &&
        player.state.videos.isNotEmpty &&
        player.isSkippedMusicVersionTarget(widget.occurrenceId, widget.videoId,
            playlist: widget.playlist));
    if (!visible) return const SizedBox.shrink();
    return TextButton.icon(
        onPressed: _searching ? null : _find,
        icon: _searching
            ? const SizedBox.square(
                dimension: 16, child: CircularProgressIndicator(strokeWidth: 2))
            : const Icon(Icons.search),
        label: Text(AppLocalizations.of(context)!.musicFindAnotherVersion));
  }
}

Future<void> showMusicAlternateUploads(
    BuildContext context, PlayerCubit player, List<Video> choices) async {
  final offered = player.alternateMusicUploadChoices;
  if (player.isClosed || !identical(offered.value, choices)) return;
  final choice = await showDialog<Video>(
    context: context,
    builder: (context) => ValueListenableBuilder<List<Video>>(
        valueListenable: offered,
        builder: (context, current, _) => _uploadDialog(
            context, identical(current, choices) ? choices : const [])),
  );
  if (player.isClosed || !identical(offered.value, choices)) return;
  if (choice == null) {
    player.dismissAlternateMusicUploadChoice();
  } else {
    await player.playAlternateMusicUpload(choice);
  }
}

Widget _uploadDialog(BuildContext context, List<Video> choices) {
  final locals = AppLocalizations.of(context)!;
  return PlayerModalBackHandler(
      child: SimpleDialog(
    title: Text(locals.musicChooseAnotherVersion),
    children: [
      if (choices.isNotEmpty)
        for (final video in choices)
          ListTile(
            autofocus: identical(video, choices.first),
            title: Text(video.title ?? video.videoId),
            subtitle: Text([
              if (video.author case final author?) author,
              if (video.lengthSeconds case final seconds?)
                formatMediaDuration(seconds),
            ].join(' · ')),
            onTap: () => Navigator.pop(context, video),
          )
      else
        Padding(
          padding: const EdgeInsets.symmetric(horizontal: 24),
          child: Text(locals.musicSourceUnavailable),
        ),
      SimpleDialogOption(
        onPressed: () => Navigator.pop(context),
        child: Text(locals.cancel),
      ),
    ],
  ));
}
