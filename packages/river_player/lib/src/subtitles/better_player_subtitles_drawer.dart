import 'dart:async';
import 'dart:math' as math;

import 'package:flutter/material.dart';
import 'package:flutter_widget_from_html_core/flutter_widget_from_html_core.dart';
import 'package:river_player/river_player.dart';
import 'package:river_player/src/subtitles/better_player_subtitle.dart';

class BetterPlayerSubtitlesDrawer extends StatefulWidget {
  final List<BetterPlayerSubtitle> subtitles;
  final BetterPlayerController betterPlayerController;
  final BetterPlayerSubtitlesConfiguration? betterPlayerSubtitlesConfiguration;
  final Stream<bool> playerVisibilityStream;

  const BetterPlayerSubtitlesDrawer({
    Key? key,
    required this.subtitles,
    required this.betterPlayerController,
    this.betterPlayerSubtitlesConfiguration,
    required this.playerVisibilityStream,
  }) : super(key: key);

  @override
  _BetterPlayerSubtitlesDrawerState createState() =>
      _BetterPlayerSubtitlesDrawerState();
}

class _BetterPlayerSubtitlesDrawerState
    extends State<BetterPlayerSubtitlesDrawer> {
  int _firstPossibleCue = 0;
  Duration? _lastPosition;
  BetterPlayerSubtitle? _shown;
  late TextStyle _innerTextStyle;
  late TextStyle _outerTextStyle;

  BetterPlayerSubtitlesConfiguration get _configuration =>
      widget.betterPlayerSubtitlesConfiguration ?? setupDefaultConfiguration();
  bool _playerVisible = false;

  late StreamSubscription<bool> _visibilityStreamSubscription;
  Listenable? _nativePlayer;

  @override
  void initState() {
    super.initState();
    _listenToVisibility();
    _attachController(widget.betterPlayerController);
    _updateNativePlayer();
    _updateTextStyles();
  }

  void _listenToVisibility() {
    _playerVisible = false;
    _visibilityStreamSubscription = widget.playerVisibilityStream.listen(
      (visible) => setState(() => _playerVisible = visible),
    );
  }

  void _updateNativePlayer() {
    final player = widget.betterPlayerController.videoPlayerController;
    if (identical(player, _nativePlayer)) return;
    _nativePlayer?.removeListener(_onPlaybackTick);
    _nativePlayer = player;
    _nativePlayer?.addListener(_onPlaybackTick);
  }

  void _attachController(BetterPlayerController controller) {
    _firstPossibleCue = 0;
    controller.addEventsListener(_onPlayerEvent);
    controller.subtitleFontSize.addListener(_onFontSizeChanged);
    controller.subtitleControlInsets.addListener(_updateState);
    controller.subtitleOffset.addListener(_updateState);
  }

  void _detachController(BetterPlayerController controller) {
    controller.removeEventsListener(_onPlayerEvent);
    controller.subtitleFontSize.removeListener(_onFontSizeChanged);
    controller.subtitleControlInsets.removeListener(_updateState);
    controller.subtitleOffset.removeListener(_updateState);
  }

  void _onFontSizeChanged() {
    if (mounted) setState(_updateTextStyles);
  }

  void _updateTextStyles() {
    final fontSize = widget.betterPlayerController.subtitleFontSize.value ??
        _configuration.fontSize;
    _outerTextStyle = TextStyle(
        fontSize: fontSize,
        fontFamily: _configuration.fontFamily,
        foreground: Paint()
          ..style = PaintingStyle.stroke
          ..strokeWidth = _configuration.outlineSize
          ..color = _configuration.outlineColor);

    _innerTextStyle = TextStyle(
        fontFamily: _configuration.fontFamily,
        color: _configuration.fontColor,
        fontSize: fontSize);
  }

  @override
  void didUpdateWidget(BetterPlayerSubtitlesDrawer oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.playerVisibilityStream != widget.playerVisibilityStream) {
      _visibilityStreamSubscription.cancel();
      _listenToVisibility();
    }
    final changedController =
        oldWidget.betterPlayerController != widget.betterPlayerController;
    if (changedController) {
      _detachController(oldWidget.betterPlayerController);
      _attachController(widget.betterPlayerController);
    }
    _updateNativePlayer();
    if (changedController ||
        oldWidget.betterPlayerSubtitlesConfiguration !=
            widget.betterPlayerSubtitlesConfiguration) {
      _updateTextStyles();
    }
  }

  @override
  void dispose() {
    _nativePlayer?.removeListener(_onPlaybackTick);
    _detachController(widget.betterPlayerController);
    _visibilityStreamSubscription.cancel();
    super.dispose();
  }

  void _onPlaybackTick() {
    if (mounted && _shown != _getSubtitleAtCurrentPosition()) _updateState();
  }

  void _updateState() {
    if (mounted) setState(() {});
  }

  void _onPlayerEvent(BetterPlayerEvent event) {
    if (event.betterPlayerEventType == BetterPlayerEventType.changedSubtitles ||
        event.betterPlayerEventType == BetterPlayerEventType.setupDataSource) {
      _firstPossibleCue = 0;
      // A remembered track can finish loading while playback is paused, with
      // no native position event to redraw its first cue.
      _updateState();
    }
  }

  @override
  Widget build(BuildContext context) {
    _shown = _getSubtitleAtCurrentPosition();
    widget.betterPlayerController.renderedSubtitle = _shown;
    final subtitles = _shown?.texts ?? const <String>[];
    if (subtitles.isEmpty) return const SizedBox.shrink();

    final insets = widget.betterPlayerController.subtitleControlInsets.value;
    final bottom = insets == null
        ? _configuration.bottomPadding + (_playerVisible ? 30 : 0)
        : math.max(_configuration.bottomPadding, insets.bottom);
    return IgnorePointer(
      // A cue is display-only, including HTML content and transparent fills.
      child: LayoutBuilder(builder: (context, constraints) {
        final lineHeight =
            MediaQuery.textScalerOf(context).scale(_innerTextStyle.fontSize!) *
                1.5;
        final top = insets?.top ?? 0.0;
        // Keep one line available even when a compact player cannot fit the
        // whole cue above the controls. Tall cues clip from their upper edge.
        final roomForInsets = math.max(0.0, constraints.maxHeight - lineHeight);
        final bottomPadding = math.min(bottom, roomForInsets);
        return Padding(
          padding: EdgeInsets.only(
            top: math.min(top, roomForInsets - bottomPadding),
            bottom: bottomPadding,
            left: _configuration.leftPadding + (insets?.left ?? 0),
            right: _configuration.rightPadding + (insets?.right ?? 0),
          ),
          child: ClipRect(
            child: OverflowBox(
              alignment: Alignment.bottomCenter,
              minHeight: 0,
              maxHeight: double.infinity,
              child: Column(
                mainAxisSize: MainAxisSize.min,
                children: subtitles.map(_buildSubtitleTextWidget).toList(),
              ),
            ),
          ),
        );
      }),
    );
  }

  BetterPlayerSubtitle? _getSubtitleAtCurrentPosition() {
    final value = widget.betterPlayerController.videoPlayerController?.value;
    if (value == null) {
      return null;
    }

    final Duration position =
        value.position - widget.betterPlayerController.subtitleOffset.value;
    final cues = widget.betterPlayerController.subtitlesLines;
    if (_lastPosition != null && position < _lastPosition!) {
      _firstPossibleCue = 0;
    }
    _lastPosition = position;
    // Only skip an expired prefix. Overlapping cues and segments appended
    // out of order must still prefer the first active cue in track order.
    for (var i = _firstPossibleCue; i < cues.length; i++) {
      final cue = cues[i];
      if (cue.end! <= position) {
        if (i == _firstPossibleCue) _firstPossibleCue++;
      } else if (cue.start! <= position) {
        return cue;
      }
    }
    return null;
  }

  Widget _buildSubtitleTextWidget(String subtitleText) {
    return Row(children: [
      Expanded(
        child: Align(
          alignment: _configuration.alignment,
          child: _getTextWithStroke(subtitleText),
        ),
      ),
    ]);
  }

  Widget _getTextWithStroke(String subtitleText) {
    return Container(
      color: _configuration.backgroundColor,
      child: Stack(
        children: [
          if (_configuration.outlineEnabled)
            ExcludeSemantics(
                child: _buildHtmlWidget(subtitleText, _outerTextStyle))
          else
            const SizedBox(),
          _buildHtmlWidget(subtitleText, _innerTextStyle)
        ],
      ),
    );
  }

  Widget _buildHtmlWidget(String text, TextStyle textStyle) {
    return HtmlWidget(
      text,
      textStyle: textStyle,
    );
  }

  BetterPlayerSubtitlesConfiguration setupDefaultConfiguration() {
    return const BetterPlayerSubtitlesConfiguration();
  }
}
