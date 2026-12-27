import 'package:flutter/material.dart';
import 'package:flutter_bloc/flutter_bloc.dart';

import '../../../l10n/generated/app_localizations.dart';
import '../../states/video_in_list.dart';

/// The compact thumbnail uses the same profile-owned progress and watched
/// decisions as full-size video cards. It never issues a network request.
class VideoWatchProgress extends StatefulWidget {
  final String videoId;

  const VideoWatchProgress({super.key, required this.videoId});

  @override
  State<VideoWatchProgress> createState() => _VideoWatchProgressState();
}

class _VideoWatchProgressState extends State<VideoWatchProgress> {
  VideoProgressReader? _history;

  void _refresh() => setState(() {});

  @override
  void dispose() {
    _history?.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final card = context.select((VideoInListCubit? cubit) {
      final state = cubit?.state;
      return state?.video?.videoId == widget.videoId ? state : null;
    });
    if (card != null) {
      _history?.dispose();
      _history = null;
      return _indicator(context, card.progress, card.watched);
    }
    final status =
        (_history ??= VideoProgressReader(_refresh)).watch(widget.videoId);
    return _indicator(context, status.progress, status.watched);
  }

  Widget _indicator(BuildContext context, double progress, bool watched) {
    if (!watched && progress == 0) return const SizedBox.shrink();
    final locals = AppLocalizations.of(context)!;
    final colors = Theme.of(context).colorScheme;
    return IgnorePointer(
      child: Semantics(
        label: watched
            ? locals.watchedStatus
            : locals.videoWatchProgress((progress * 100).round()),
        excludeSemantics: true,
        child: Stack(
          fit: StackFit.expand,
          children: [
            if (watched)
              Positioned(
                left: 4,
                top: 4,
                child: DecoratedBox(
                  key: ValueKey('video-watched-${widget.videoId}'),
                  decoration: BoxDecoration(
                    color: colors.primaryContainer,
                    shape: BoxShape.circle,
                  ),
                  child: Padding(
                    padding: const EdgeInsets.all(2),
                    child: Icon(Icons.check,
                        size: 12, color: colors.onPrimaryContainer),
                  ),
                ),
              ),
            if (progress > 0)
              Positioned(
                left: 0,
                right: 0,
                bottom: 0,
                child: LinearProgressIndicator(
                  key: ValueKey('video-watch-progress-${widget.videoId}'),
                  value: progress,
                  minHeight: 3,
                  backgroundColor: colors.secondaryContainer,
                  color: colors.primary,
                ),
              ),
          ],
        ),
      ),
    );
  }
}
