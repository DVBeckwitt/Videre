import 'package:flutter/material.dart';

import '../../l10n/generated/app_localizations.dart';
import '../../utils/motion.dart';
import '../recommendation_service.dart';

Future<void> showIgnoredMusicSongs(
        BuildContext context, RecommendationService service) =>
    showDialog<void>(
      context: context,
      useRootNavigator: false,
      animationStyle: AppMotion.dialogStyle(context),
      builder: (_) => _IgnoredMusicSongs(service),
    );

class _IgnoredMusicSongs extends StatefulWidget {
  final RecommendationService service;

  const _IgnoredMusicSongs(this.service);

  @override
  State<_IgnoredMusicSongs> createState() => _IgnoredMusicSongsState();
}

class _IgnoredMusicSongsState extends State<_IgnoredMusicSongs> {
  bool _busy = false;
  bool _failed = false;

  Future<void> _restore(IgnoredMusicSong song) async {
    if (_busy || !widget.service.isCurrent) return;
    setState(() {
      _busy = true;
      _failed = false;
    });
    try {
      await widget.service.restoreMusicSongLearning(song);
    } on Object {
      if (mounted) setState(() => _failed = true);
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final locals = AppLocalizations.of(context)!;
    final material = MaterialLocalizations.of(context);
    return ListenableBuilder(
      listenable: widget.service.changes,
      builder: (context, _) {
        final songs = widget.service.ignoredMusicSongs;
        final since = widget.service.exactMusicUndoSince;
        return AlertDialog(
          title: Text(locals.musicIgnoredSongs),
          content: SizedBox(
            width: 440,
            height: MediaQuery.sizeOf(context).height * 0.4,
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                Text(since == null
                    ? locals.musicIgnoredSongsNoReplay
                    : locals.musicIgnoredSongsExactSince(
                        material.formatMediumDate(since),
                        material
                            .formatTimeOfDay(TimeOfDay.fromDateTime(since)))),
                const SizedBox(height: 12),
                if (_busy) const LinearProgressIndicator(),
                if (_failed) Text(locals.recommendationError),
                if (songs.isEmpty)
                  Text(locals.musicIgnoredSongsEmpty)
                else
                  Expanded(
                    child: ListView.builder(
                      itemCount: songs.length,
                      itemBuilder: (context, index) {
                        final song = songs[index];
                        return ListTile(
                          key: ValueKey(song.recording.id),
                          contentPadding: EdgeInsets.zero,
                          title: Text(song.title.isEmpty
                              ? song.recording.id
                              : song.title),
                          subtitle:
                              song.artist.isEmpty ? null : Text(song.artist),
                          trailing: IconButton(
                            tooltip: locals.musicRestoreRecommendationLearning,
                            icon: const Icon(Icons.restore),
                            onPressed: _busy || !widget.service.isCurrent
                                ? null
                                : () => _restore(song),
                          ),
                        );
                      },
                    ),
                  ),
              ],
            ),
          ),
          actions: [
            TextButton(
              onPressed: () => Navigator.pop(context),
              child: Text(material.closeButtonLabel),
            ),
          ],
        );
      },
    );
  }
}
