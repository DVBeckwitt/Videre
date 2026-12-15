import 'package:flutter/material.dart';
import 'package:flutter_bloc/flutter_bloc.dart';

import '../../../l10n/generated/app_localizations.dart';
import '../../../main.dart';
import '../../../utils/views/tv/components/tv_overscan.dart';
import '../../states/interfaces/media_player.dart';
import '../../states/player.dart';
import '../../states/video_player.dart';

class SubtitleFailureOverlay extends StatelessWidget {
  final VideoPlayerCubit player;
  final Widget child;
  final bool autofocus;

  const SubtitleFailureOverlay({
    super.key,
    required this.player,
    required this.child,
    this.autofocus = false,
  });

  @override
  Widget build(BuildContext context) {
    final fullscreen = context.select((PlayerCubit? cubit) =>
        cubit?.state.fullScreenState == FullScreenState.fullScreen);
    return LayoutBuilder(builder: (context, constraints) {
      // Keep the controls mounted as the preview grows during a drag. Replacing
      // their parent here discards the gesture before it can settle the player.
      final showNotice =
          constraints.maxWidth >= 280 && constraints.maxHeight >= 100;
      return Stack(
        fit: StackFit.expand,
        children: [
          child,
          if (showNotice)
            Builder(builder: (context) {
              final bottomClearance = isTv ? 120.0 : (fullscreen ? 64.0 : 0.0);
              final notice = Align(
                alignment: Alignment.bottomCenter,
                child: Padding(
                  padding: EdgeInsets.only(bottom: bottomClearance),
                  child: SubtitleFailureNotice(
                      player: player, autofocus: autofocus),
                ),
              );
              if (isTv) return SafeArea(child: TvOverscan(child: notice));
              return fullscreen ? SafeArea(child: notice) : notice;
            }),
        ],
      );
    });
  }
}

/// The interactive notice can be laid out above the transport as a normal row.
class SubtitleFailureNotice extends StatelessWidget {
  final VideoPlayerCubit player;
  final bool autofocus;
  final bool compact;

  const SubtitleFailureNotice({
    super.key,
    required this.player,
    this.autofocus = false,
    this.compact = false,
  });

  @override
  Widget build(BuildContext context) {
    final locals = AppLocalizations.of(context)!;
    return BlocSelector<VideoPlayerCubit, VideoPlayerState, bool>(
      bloc: player,
      selector: (state) => state.subtitleFailed,
      builder: (context, failed) {
        if (!failed) return const SizedBox.shrink();
        return Center(
          heightFactor: 1,
          child: Padding(
            padding:
                EdgeInsets.symmetric(horizontal: 8, vertical: compact ? 4 : 8),
            child: FocusScope(
              autofocus: autofocus,
              child: ConstrainedBox(
                constraints: const BoxConstraints(maxWidth: 600),
                child: Material(
                  color: Colors.black.withValues(alpha: 0.9),
                  borderRadius: BorderRadius.circular(8),
                  child: Row(
                    children: [
                      Expanded(
                        child: Padding(
                          padding: const EdgeInsets.all(8),
                          child: Semantics(
                            liveRegion: true,
                            label: compact ? locals.subtitlesUnavailable : null,
                            excludeSemantics: compact,
                            child: Text(
                              compact
                                  ? locals.subtitlesUnavailableCompact
                                  : locals.subtitlesUnavailable,
                              maxLines: compact ? 1 : null,
                              overflow: compact ? TextOverflow.ellipsis : null,
                              style: const TextStyle(
                                  color: Colors.white, fontSize: 12),
                            ),
                          ),
                        ),
                      ),
                      TextButton(
                        key: const ValueKey('subtitle-retry'),
                        autofocus: autofocus,
                        onPressed: player.retrySubtitles,
                        style: TextButton.styleFrom(
                          foregroundColor: Colors.white,
                          visualDensity: compact ? VisualDensity.compact : null,
                          tapTargetSize:
                              compact ? MaterialTapTargetSize.shrinkWrap : null,
                        ),
                        child: Text(locals.retry),
                      ),
                      IconButton(
                        key: const ValueKey('subtitle-dismiss'),
                        visualDensity: compact ? VisualDensity.compact : null,
                        tooltip: MaterialLocalizations.of(context)
                            .closeButtonTooltip,
                        onPressed: player.dismissSubtitleFailure,
                        icon: const Icon(Icons.close, color: Colors.white),
                      ),
                    ],
                  ),
                ),
              ),
            ),
          ),
        );
      },
    );
  }
}
