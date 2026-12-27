import 'package:clipious/app/states/app.dart';
import 'package:clipious/downloads/states/download_manager.dart';
import 'package:clipious/music/services/local_music_library.dart';
import 'package:clipious/player/models/playback_queue.dart';
import 'package:clipious/player/states/player.dart';
import 'package:clipious/settings/states/settings.dart';
import 'package:clipious/utils/motion.dart';
import 'package:clipious/videos/models/ided_video.dart';
import 'package:flutter/gestures.dart';
import 'package:flutter/material.dart';
import 'package:flutter_bloc/flutter_bloc.dart';

String? _occurrence(IdedVideo? entry) =>
    entry == null ? null : playbackQueueId(entry);

typedef _SwipeOwner = ((String, int), PlayerCubit, int, String?);

(String, int) _session(AppCubit app) =>
    (app.state.profileId, app.state.sessionRevision);

_SwipeOwner _owner((String, int) session, PlayerCubit player) => (
      session,
      player,
      player.playlistGeneration,
      _occurrence(player.openingMusicEntry) ?? player.state.currentQueueId,
    );

/// A swipe selects an adjacent occurrence in playback order. Taps and vertical
/// gestures remain available to the underlying controls and scrolling surface.
class MusicTrackSwipe extends StatelessWidget {
  final Widget child;
  final bool compact;
  final Widget Function(IdedVideo)? buildPreview;

  const MusicTrackSwipe(
      {super.key,
      required this.child,
      this.compact = false,
      this.buildPreview});

  @override
  Widget build(BuildContext context) {
    final policies = context.select((SettingsCubit? settings) =>
        !compact && settings?.state.musicArtworkSwipe == false
            ? null
            : (
                settings?.state.playerRepeatMode,
                settings?.state.musicPreviousTrackPolicy
              ));
    final enabled = policies != null;
    final session = context.select(_session);
    context.select((PlayerCubit player) => (
          _owner(session, player),
          enabled
              ? (
                  player.musicQueueRevision,
                  player.musicPreviousRestartsCurrent,
                  player.isMusicAudio,
                  player.state.isClosing,
                  player.state.isHidden,
                )
              : null,
        ));
    final player = context.read<PlayerCubit>();
    if (enabled) context.select(downloadRecords);
    return ListenableBuilder(
      listenable: Listenable.merge([
        player.playlistLoadingRevision,
        if (enabled) player.musicRequestRevision,
        if (enabled) LocalMusicLibrary.instance,
      ]),
      builder: (context, _) {
        final owner = _owner(session, player);
        return LayoutBuilder(
          builder: (context, constraints) => _TrackSwipeGesture(
            key: ValueKey((owner, constraints.maxWidth)),
            owner: owner,
            previous: enabled
                ? player.adjacentMusicEntry(
                    previous: true, applyPreviousPolicy: true)
                : null,
            next: enabled ? player.adjacentMusicEntry(previous: false) : null,
            width: constraints.maxWidth,
            enabled: enabled,
            compact: compact,
            buildPreview: buildPreview,
            child: child,
          ),
        );
      },
    );
  }
}

class _TrackSwipeGesture extends StatefulWidget {
  final _SwipeOwner owner;
  final IdedVideo? previous;
  final IdedVideo? next;
  final double width;
  final bool enabled;
  final bool compact;
  final Widget Function(IdedVideo)? buildPreview;
  final Widget child;

  const _TrackSwipeGesture(
      {super.key,
      required this.owner,
      required this.previous,
      required this.next,
      required this.width,
      required this.enabled,
      required this.buildPreview,
      required this.compact,
      required this.child});

  @override
  State<_TrackSwipeGesture> createState() => _TrackSwipeGestureState();
}

class _TrackSwipeGestureState extends State<_TrackSwipeGesture> {
  double _distance = 0;
  bool _dragging = false;
  Key? _gestureKey;
  ({IdedVideo entry, Widget child})? _preview;

  @override
  void didUpdateWidget(_TrackSwipeGesture oldWidget) {
    super.didUpdateWidget(oldWidget);
    // The parent can change the cover or its styling for the same occurrence.
    _preview = null;
    // A changed target must retire even a pointer below the drag threshold.
    // Toggling swipes alone should leave the current artwork mounted.
    if (oldWidget.enabled &&
        (!widget.enabled ||
            _occurrence(oldWidget.previous) != _occurrence(widget.previous) ||
            _occurrence(oldWidget.next) != _occurrence(widget.next))) {
      if (widget.enabled) _gestureKey = UniqueKey();
      _distance = 0;
      _dragging = false;
    }
  }

  void _reset() => setState(() {
        _distance = 0;
        _dragging = false;
      });

  bool _previous(double distance) =>
      (distance > 0) == (Directionality.of(context) == TextDirection.ltr);

  IdedVideo? _neighbor(double distance) =>
      _previous(distance) ? widget.previous : widget.next;

  void _finish(DragEndDetails details) {
    final distance = _distance;
    final velocity = details.primaryVelocity ?? 0;
    final width = context.size!.width;
    final flick = distance.abs() >= kTouchSlop &&
        velocity.abs() >= 400 &&
        velocity.sign == distance.sign;
    if (!_dragging ||
        _neighbor(distance) == null ||
        (!flick && distance.abs() < width * (widget.compact ? 0.15 : 0.25))) {
      _reset();
      return;
    }
    final player = context.read<PlayerCubit>();
    final app = context.read<AppCubit>();
    if (player.isClosed ||
        player.state.isMini != widget.compact ||
        (!widget.compact &&
            context.read<SettingsCubit?>()?.state.musicArtworkSwipe == false) ||
        app.state.globalLoading ||
        app.state.sessionRecoveryRequired ||
        _owner(_session(app), player) != widget.owner ||
        !TickerMode.of(context)) {
      _reset();
      return;
    }
    final previous = _previous(distance);
    final expected = _occurrence(_neighbor(distance));
    if (_occurrence(player.adjacentMusicEntry(
            previous: previous, applyPreviousPolicy: true)) !=
        expected) {
      _reset();
      return;
    }
    if (previous) {
      player.playPrevious();
    } else {
      player.playNext();
    }
    // An accepted skip gives the new occurrence its own centered gesture
    // widget. Only a rejected or cancelled gesture returns the old card.
    if (_owner(_session(app), player) == widget.owner) {
      _reset();
    }
  }

  @override
  Widget build(BuildContext context) {
    final width = widget.width.isFinite ? widget.width : 1.0;
    final distance = _neighbor(_distance) != null
        ? _distance.clamp(-width, width).toDouble()
        : widget.buildPreview == null
            ? 0.0
            : (_distance * 0.2).clamp(-width * 0.12, width * 0.12).toDouble();
    final showHint =
        distance.abs() * MediaQuery.devicePixelRatioOf(context) > 50;
    final enabled = widget.enabled &&
        (widget.next != null ||
            widget.previous != null ||
            widget.buildPreview != null);
    final gesture = GestureDetector(
      key: _gestureKey,
      behavior: HitTestBehavior.opaque,
      // Buttons and focus navigation remain the accessible alternatives.
      excludeFromSemantics: true,
      dragStartBehavior: DragStartBehavior.down,
      onHorizontalDragStart: !enabled
          ? null
          : (_) => setState(() {
                _dragging = true;
                _distance = 0;
              }),
      onHorizontalDragUpdate: !enabled
          ? null
          : (details) => setState(() => _distance += details.delta.dx),
      onHorizontalDragEnd: !enabled ? null : _finish,
      onHorizontalDragCancel: enabled ? _reset : null,
      child: ClipRect(
        child: Stack(
            fit: widget.compact ? StackFit.loose : StackFit.passthrough,
            alignment: Alignment.center,
            children: [
              if (widget.compact && showHint)
                Positioned(
                  left: distance > 0 ? 16 : null,
                  right: distance < 0 ? 16 : null,
                  child: ExcludeSemantics(
                      child: Icon(
                          _previous(distance)
                              ? Icons.skip_previous_rounded
                              : Icons.skip_next_rounded,
                          color: const Color(0xfff0f0f0))),
                ),
              TweenAnimationBuilder<double>(
                tween: Tween(end: distance),
                duration: _dragging || !widget.enabled
                    ? Duration.zero
                    : AppMotion.duration(
                        context, const Duration(milliseconds: 300)),
                curve: Curves.easeOutCubic,
                child: widget.child,
                builder: (context, offset, child) {
                  // Only move the visible cover during drag and snap-back.
                  final neighbor = offset == 0 ? null : _neighbor(offset);
                  if (neighbor == null || widget.buildPreview == null) {
                    _preview = null;
                  } else if (!identical(neighbor, _preview?.entry)) {
                    _preview = (
                      entry: neighbor,
                      child: widget.buildPreview!(neighbor),
                    );
                  }
                  return Stack(fit: StackFit.passthrough, children: [
                    if (_preview case final preview?)
                      Positioned.fill(
                        child: ExcludeSemantics(
                            child: IgnorePointer(
                          child: Transform.translate(
                            offset:
                                Offset(offset - offset.sign * (width + 12), 0),
                            child: preview.child,
                          ),
                        )),
                      ),
                    Transform.translate(
                        offset: Offset(offset, 0), child: child),
                  ]);
                },
              ),
            ]),
      ),
    );
    // The pinned SDK signals the end of an accepted drag even when Android
    // cancels the pointer. Retire it before that callback can commit a skip.
    return Listener(
        onPointerCancel: (_) {
          if (_dragging) _reset();
        },
        child: gesture);
  }
}
