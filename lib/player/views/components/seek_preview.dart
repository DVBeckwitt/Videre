import 'dart:math' as math;

import 'package:cached_network_image/cached_network_image.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';

import '../../../globals.dart';
import '../../../settings/models/db/server.dart';
import '../../../utils.dart';
import '../../../utils/invidious_image.dart';
import '../../../utils/views/components/selected_server.dart';
import '../../../videos/models/storyboard.dart';
import '../../../videos/models/video.dart';

/// Mounted only during seeking, so idle playback never downloads storyboards.
class SeekPreview extends StatelessWidget {
  final Video? video;
  final Duration position, duration;
  final String? chapterTitle;

  /// Maximum width of the entire preview card.
  final double width;

  const SeekPreview(
      {super.key,
      required this.video,
      required this.position,
      required this.duration,
      this.chapterTitle,
      this.width = 320});

  @override
  Widget build(BuildContext context) {
    final item = video;
    final title = chapterTitle?.trim() ?? '';
    return IgnorePointer(
      child: ConstrainedBox(
        constraints: BoxConstraints(maxWidth: width),
        child: DecoratedBox(
          decoration: BoxDecoration(
            color: const Color(0xFF212226),
            border: Border.all(color: Colors.white24),
            borderRadius: BorderRadius.circular(12),
          ),
          child: Padding(
            padding: const EdgeInsets.all(6),
            child: Column(mainAxisSize: MainAxisSize.min, children: [
              if (item != null &&
                  !item.downloadPlaybackOnly &&
                  item.storyboards.isNotEmpty)
                SelectedServerBuilder(builder: (context, selected) {
                  final route = item.playbackConnection ?? item.backendPlayback;
                  final owner = item.watchSource;
                  final server = route != null
                      ? (route.isAdmitted(db) ? route.server : null)
                      : owner != null
                          ? owner.resolve(db)
                          : selected;
                  if (server == null) return const SizedBox.shrink();
                  bool permitsSheet() =>
                      route?.isAdmitted(db) ??
                      (server.profileId == db.profileId &&
                          db.getAccount(server.accountId) == server);
                  return LayoutBuilder(
                      builder: (context, constraints) => _StoryboardStrip(
                            key: ValueKey(item.videoId),
                            boards: item.storyboards,
                            server: server,
                            permitsSheet: permitsSheet,
                            position: position,
                            duration: duration,
                            width: constraints.maxWidth,
                            pixelRatio: MediaQuery.devicePixelRatioOf(context),
                          ));
                }),
              Padding(
                padding: const EdgeInsets.symmetric(horizontal: 4, vertical: 2),
                child: Row(mainAxisSize: MainAxisSize.min, children: [
                  Text(prettyDurationCustom(position),
                      style: const TextStyle(
                        color: Colors.white,
                        fontSize: 13,
                        fontWeight: FontWeight.w600,
                        fontFeatures: [FontFeature.tabularFigures()],
                      )),
                  if (title.isNotEmpty) ...[
                    const SizedBox(width: 8),
                    Flexible(
                        child: Text(title,
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                            style: const TextStyle(
                                color: Colors.white70, fontSize: 13))),
                  ],
                ]),
              ),
            ]),
          ),
        ),
      ),
    );
  }
}

class _StoryboardStrip extends StatefulWidget {
  const _StoryboardStrip(
      {super.key,
      required this.boards,
      required this.server,
      required this.permitsSheet,
      required this.position,
      required this.duration,
      required this.width,
      required this.pixelRatio});
  final List<Storyboard> boards;
  final Server server;
  final bool Function() permitsSheet;
  final Duration position, duration;
  final double width, pixelRatio;

  @override
  State<_StoryboardStrip> createState() => _StoryboardStripState();
}

class _StoryboardStripState extends State<_StoryboardStrip> {
  static const _gap = 4.0;
  static const _maxTileHeight = 120.0;
  late List<Storyboard> _levels = _rankLevels();
  List<int?> _indices = const [];
  final _failedSheets = <(Storyboard, String)>{};
  Widget? _strip;

  double get _targetWidth => (widget.width - 2 * _gap) * .44;
  List<Storyboard> _rankLevels() => Storyboard.preferredLevels(
      widget.boards, _targetWidth * widget.pixelRatio,
      maxHeight: _maxTileHeight * widget.pixelRatio);

  @override
  void didUpdateWidget(_StoryboardStrip oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.boards != widget.boards ||
        oldWidget.server != widget.server) {
      _failedSheets.clear();
    }
    if (oldWidget.boards != widget.boards ||
        oldWidget.width != widget.width ||
        oldWidget.pixelRatio != widget.pixelRatio) {
      _levels = _rankLevels();
      _strip = null;
    }
    if (oldWidget.server != widget.server ||
        oldWidget.duration != widget.duration) {
      _strip = null;
    }
  }

  @override
  Widget build(BuildContext context) {
    if (_targetWidth <= 0) return const SizedBox.shrink();
    // The timestamp follows every drag update. Rebuild crops and account-scoped
    // image keys only when a tile or its source actually changes.
    final indices = [
      for (final board in _levels)
        board.indexAt(widget.position, widget.duration)
    ];
    if (_strip == null || !listEquals(indices, _indices)) {
      _indices = indices;
      _strip = _level(0);
    }
    return RepaintBoundary(child: _strip!);
  }

  Widget _level(int start, {bool cachedOnly = false}) {
    for (var i = start; i < _levels.length; i++) {
      if (_indices[i] == null) continue;
      final board = _levels[i];
      final center = board.frameAt(widget.position, widget.duration);
      if (center == null) continue;
      final url = invidiousImageUrl(center.url, widget.server);
      if (url == null || url.isEmpty || _failedSheets.contains((board, url))) {
        continue;
      }
      return _filmstrip(center, url, i + 1, cachedOnly: cachedOnly);
    }
    return const SizedBox.shrink();
  }

  Widget _filmstrip(StoryboardFrame center, String url, int next,
      {required bool cachedOnly}) {
    final board = center.storyboard;
    final before = board.frameAt(widget.position, widget.duration, offset: -1);
    final after = board.frameAt(widget.position, widget.duration, offset: 1);
    final width =
        math.min(_targetWidth, _maxTileHeight * board.width / board.height);
    final sideWidth = width * 7 / 11;
    final decodeWidth = math.min(board.width * board.columns,
        (width * board.columns * widget.pixelRatio).ceil());

    Widget neighbor(StoryboardFrame? frame, Widget centerSheet) {
      Widget? crop;
      if (frame != null) {
        if (frame.url == center.url) {
          if (_containsRow(frame, centerSheet)) {
            crop = _tile(frame, sideWidth, centerSheet);
          }
        } else {
          final neighborUrl = invidiousImageUrl(frame.url, widget.server);
          if (neighborUrl != null &&
              neighborUrl.isNotEmpty &&
              !_failedSheets.contains((board, neighborUrl))) {
            crop = _sheet(frame, neighborUrl, decodeWidth,
                (sheet) => _tile(frame, sideWidth, sheet),
                cachedOnly: cachedOnly);
          }
        }
      }
      return SizedBox(width: sideWidth, child: crop);
    }

    return _sheet(
        center,
        url,
        decodeWidth,
        (sheet) =>
            Row(mainAxisSize: MainAxisSize.min, spacing: _gap, children: [
              neighbor(before, sheet),
              DecoratedBox(
                position: DecorationPosition.foreground,
                decoration: BoxDecoration(
                    border: Border.all(color: Colors.white, width: 1.5),
                    borderRadius: BorderRadius.circular(6)),
                child: _tile(center, width, sheet),
              ),
              neighbor(after, sheet),
            ]),
        cachedOnly: cachedOnly,
        missing: () => _level(next, cachedOnly: cachedOnly),
        loading: () => SizedBox(
            width: width + 2 * (_gap + sideWidth),
            height: width * board.height / board.width,
            child: next < _levels.length
                ? FittedBox(child: _level(next, cachedOnly: true))
                : null));
  }

  Widget _sheet(StoryboardFrame frame, String url, int decodeWidth,
      Widget Function(Widget) decoded,
      {Widget Function()? missing,
      Widget Function()? loading,
      bool cachedOnly = false}) {
    if (!widget.permitsSheet()) return const SizedBox.shrink();
    final server = widget.server;
    final board = frame.storyboard;
    final key = invidiousImageCacheKey(url, server);
    Widget unavailable() => missing?.call() ?? const SizedBox.shrink();
    return Image(
      key: ValueKey(key),
      image: _StoryboardImage(
          CachedNetworkImageProvider(url,
              cacheKey: key, headers: server.headersForUrl(url)),
          cachedOnly: cachedOnly,
          width: decodeWidth,
          height: (decodeWidth *
                  board.rows *
                  board.height /
                  (board.columns * board.width))
              .ceil()),
      alignment: Alignment.topLeft,
      fit: BoxFit.fitWidth,
      excludeFromSemantics: true,
      errorBuilder: (_, __, ___) {
        if (!widget.permitsSheet()) return const SizedBox.shrink();
        // Crossing the same boundary again can immediately use the working
        // level. Keep only recent failures for the lifetime of this scrub.
        if (_failedSheets.add((board, url)) && _failedSheets.length > 8) {
          _failedSheets.remove(_failedSheets.first);
        }
        return unavailable();
      },
      frameBuilder: (_, sheet, imageFrame, __) {
        // Permission may change while the central sheet decodes. Check again
        // before displaying it or starting a neighboring request.
        if (!widget.permitsSheet()) return const SizedBox.shrink();
        if (imageFrame == null) {
          return loading?.call() ?? const SizedBox.shrink();
        }
        return _containsRow(frame, sheet) ? decoded(sheet) : unavailable();
      },
    );
  }

  // Short final sheets may omit rows. Allow one decoded pixel of rounding.
  static bool _containsRow(StoryboardFrame frame, Widget sheet) {
    if (sheet is! RawImage || sheet.image == null) return true;
    final board = frame.storyboard;
    final image = sheet.image!;
    return (frame.row + 1) * image.width * board.height <=
        (image.height + 1) * board.columns * board.width;
  }

  static Widget _tile(StoryboardFrame frame, double width, Widget sheet) {
    final board = frame.storyboard;
    final height = width * board.height / board.width;
    final sheetWidth = width * board.columns;
    final sheetHeight = height * board.rows;
    return ClipRRect(
      borderRadius: BorderRadius.circular(6),
      child: SizedBox(
        width: width,
        height: height,
        child: OverflowBox(
          alignment: Alignment.topLeft,
          minWidth: sheetWidth,
          maxWidth: sheetWidth,
          minHeight: sheetHeight,
          maxHeight: sheetHeight,
          child: Transform.translate(
              offset: Offset(-frame.column * width, -frame.row * height),
              child: sheet),
        ),
      ),
    );
  }
}

class _StoryboardImage extends ResizeImage {
  _StoryboardImage(super.imageProvider,
      {required super.width, required super.height, required this.cachedOnly})
      : super(policy: ResizeImagePolicy.fit);

  final bool cachedOnly;

  @override
  void resolveStreamForKey(ImageConfiguration configuration, ImageStream stream,
      ResizeImageKey key, ImageErrorListener handleError) {
    if (cachedOnly && !PaintingBinding.instance.imageCache.containsKey(key)) {
      return;
    }
    super.resolveStreamForKey(configuration, stream, key, handleError);
  }
}
