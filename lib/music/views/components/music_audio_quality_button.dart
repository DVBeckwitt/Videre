import 'package:flutter/material.dart';
import 'package:flutter_bloc/flutter_bloc.dart';

import '../../../l10n/generated/app_localizations.dart';
import '../../../player/models/local_music_playback.dart';
import '../../../player/models/music_audio_quality.dart';
import '../../../player/states/player.dart';
import '../../../player/views/components/player_modal_back_handler.dart';
import '../../../utils/motion.dart';

class MusicAudioQualityButton extends StatelessWidget {
  final bool showLabel;

  const MusicAudioQualityButton({super.key, this.showLabel = false});

  static String _label(MusicAudioQuality quality) =>
      '${(quality.bitrate / 1000).round()} kbps · ${quality.codec}';

  static Widget _statusDialog(
      BuildContext context, String title, Widget content) {
    return AlertDialog(
      title: Text(title),
      content: content,
      actions: [
        TextButton(
          autofocus: true,
          onPressed: () => Navigator.pop(context),
          child: Text(MaterialLocalizations.of(context).closeButtonLabel),
        ),
      ],
    );
  }

  Future<void> _open(BuildContext context) async {
    final player = context.read<PlayerCubit>();
    final locals = AppLocalizations.of(context)!;
    final current = player.state.currentlyPlaying;
    if (ModalRoute.of(context)?.isCurrent == false ||
        isLocalMusicPlaybackId(current?.videoId ??
            player.state.offlineCurrentlyPlaying?.videoId)) {
      return;
    }
    final generation = player.backendPlaybackGeneration;
    final occurrence = player.state.currentQueueId;
    bool isCurrent() =>
        context.mounted &&
        !player.isClosed &&
        player.backendPlaybackGeneration == generation &&
        player.state.currentQueueId == occurrence;
    final saved = player.state.offlineCurrentlyPlaying != null ||
        current?.downloadPlaybackOnly == true;
    final menu = player.musicAudioQuality;
    final loading =
        menu == null ? player.loadCachedMusicAudioQuality?.call() : null;
    final result = await showDialog<
        ({MusicAudioQualityMenu menu, MusicAudioQuality? quality})>(
      context: context,
      builder: (context) => PlayerModalBackHandler(
        child: FutureBuilder<MusicAudioQualityMenu?>(
          future: loading,
          initialData: menu,
          builder: (context, snapshot) {
            if (snapshot.connectionState == ConnectionState.waiting) {
              final label =
                  locals.musicSelectionLoading(locals.musicAudioQuality);
              return _statusDialog(
                context,
                locals.musicAudioQuality,
                Semantics(
                  liveRegion: true,
                  child: Row(
                    children: [
                      ExcludeSemantics(
                        child: SizedBox.square(
                          dimension: 24,
                          child: CircularProgressIndicator(
                            strokeWidth: 2,
                            value:
                                AppMotion.allowsMovement(context) ? null : .75,
                          ),
                        ),
                      ),
                      const SizedBox(width: 16),
                      Flexible(child: Text(label)),
                    ],
                  ),
                ),
              );
            }
            final options = snapshot.data;
            if (!isCurrent() ||
                options == null ||
                options.videoId != current?.videoId ||
                options.choices.isEmpty) {
              return _statusDialog(
                context,
                locals.musicAudioQuality,
                Text(saved || options?.saved == true
                    ? locals.musicAudioQualitySaved
                    : locals.musicAudioQualityUnavailable),
              );
            }
            return SimpleDialog(
              title: Text(locals.musicAudioQuality),
              children: [
                for (final choice in [null, ...options.choices])
                  ListTile(
                    autofocus: options.selected == choice,
                    selected: options.selected == choice,
                    title: Text(choice == null
                        ? locals.musicAudioQualityProfileDefault
                        : _label(choice)),
                    subtitle: choice == null && options.selected == null
                        ? options.saved
                            ? Text(locals.musicAudioQualitySaved)
                            : options.effective == null
                                ? null
                                : Text(_label(options.effective!))
                        : null,
                    trailing: options.selected == choice
                        ? const Icon(Icons.check)
                        : null,
                    onTap: () => Navigator.pop(
                        context, (menu: options, quality: choice)),
                  ),
              ],
            );
          },
        ),
      ),
    );
    if (result == null ||
        !isCurrent() ||
        !identical(result.menu, player.musicAudioQuality)) {
      return;
    }
    final switched = await result.menu.select(result.quality);
    if (!switched && context.mounted && isCurrent()) {
      ScaffoldMessenger.maybeOf(context)?.showSnackBar(
          SnackBar(content: Text(locals.musicAudioQualityFailed)));
    }
  }

  @override
  Widget build(BuildContext context) {
    const key = ValueKey('music-player-audio-quality');
    const icon = Icon(Icons.high_quality_outlined);
    final label = AppLocalizations.of(context)!.musicAudioQuality;
    if (showLabel) {
      return ConstrainedBox(
        constraints: const BoxConstraints(maxWidth: 136),
        child: Tooltip(
          message: label,
          excludeFromSemantics: true,
          child: TextButton.icon(
            key: key,
            onPressed: () => _open(context),
            icon: icon,
            label: Text(label, maxLines: 1, overflow: TextOverflow.ellipsis),
          ),
        ),
      );
    }
    return IconButton(
      key: key,
      tooltip: label,
      onPressed: () => _open(context),
      icon: icon,
    );
  }
}
