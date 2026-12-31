import 'dart:math' as math;
import 'package:flutter/material.dart';

import '../l10n/generated/app_localizations.dart';
import '../music/views/components/music_player.dart' show MusicQueueHost;

class DesktopFrame extends StatefulWidget {
  const DesktopFrame({
    super.key,
    required this.sidebar,
    required this.content,
    required this.transport,
    required this.queue,
    required this.fullscreen,
    required this.onCloseQueue,
  });

  final Widget Function(bool compact, VoidCallback? toggle) sidebar;
  final Widget content;
  final Widget transport;
  final Widget? queue;
  final bool fullscreen;
  final VoidCallback onCloseQueue;

  @override
  State<DesktopFrame> createState() => _DesktopFrameState();
}

class _DesktopFrameState extends State<DesktopFrame> {
  static const _minContent = 520.0;
  static const _minQueue = 320.0;
  static const _sidebar = 224.0;
  static const _rail = 68.0;
  static const _handle = 8.0;
  double _queue = 352;
  bool _collapsed = false;

  @override
  Widget build(BuildContext context) {
    final colors = Theme.of(context).colorScheme;
    return Material(
      color: colors.surface,
      child: LayoutBuilder(builder: (context, box) {
        final queueOpen = widget.queue != null && !widget.fullscreen;
        final dock = queueOpen &&
            box.maxWidth >= _minContent + _rail + _minQueue + _handle;
        final allowLabels = box.maxWidth >=
            _sidebar + _minContent + (dock ? _minQueue + _handle : 0);
        final compact = _collapsed || !allowLabels;
        final navigation =
            widget.fullscreen ? 0.0 : (compact ? _rail : _sidebar);
        final available = box.maxWidth - navigation;
        final maxQueue = math.max(_minQueue, available - _minContent - _handle);
        final width = dock
            ? _queue.clamp(_minQueue, maxQueue)
            : math.min(available, _queue.clamp(_minQueue, 420.0));
        final direction =
            Directionality.of(context) == TextDirection.ltr ? 1 : -1;
        void resize(double delta) => setState(() {
              _queue = (width + delta).clamp(_minQueue, maxQueue);
            });
        return Column(children: [
          Expanded(
            child:
                Row(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
              SizedBox(
                width: navigation,
                child: widget.fullscreen
                    ? null
                    : widget.sidebar(
                        compact,
                        allowLabels
                            ? () => setState(() => _collapsed = !_collapsed)
                            : null),
              ),
              Expanded(
                child: Stack(fit: StackFit.expand, children: [
                  PositionedDirectional(
                    top: 0,
                    bottom: 0,
                    start: 0,
                    end: dock ? width + _handle : 0,
                    child: LayoutBuilder(
                        builder: (context, viewport) => MediaQuery(
                              data: MediaQuery.of(context)
                                  .copyWith(size: viewport.biggest),
                              child: MusicQueueHost(
                                  enabled: !widget.fullscreen,
                                  child: widget.content),
                            )),
                  ),
                  if (queueOpen && !dock)
                    ModalBarrier(
                        color: colors.scrim.withValues(alpha: 0.4),
                        semanticsLabel: MaterialLocalizations.of(context)
                            .modalBarrierDismissLabel,
                        onDismiss: widget.onCloseQueue),
                  if (dock)
                    PositionedDirectional(
                      end: width,
                      top: 0,
                      bottom: 0,
                      width: _handle,
                      child: Semantics(
                        label: AppLocalizations.of(context)!.desktopResizeQueue,
                        onIncrease: () => resize(24),
                        onDecrease: () => resize(-24),
                        child: MouseRegion(
                          cursor: SystemMouseCursors.resizeColumn,
                          child: GestureDetector(
                            key: const ValueKey('desktop-queue-splitter'),
                            behavior: HitTestBehavior.opaque,
                            onHorizontalDragUpdate: (drag) =>
                                resize(-direction * drag.delta.dx),
                            child:
                                Stack(alignment: Alignment.center, children: [
                              VerticalDivider(
                                  width: 1, color: colors.outlineVariant),
                              Container(
                                  width: 3,
                                  height: 36,
                                  decoration: BoxDecoration(
                                      color: colors.outline,
                                      borderRadius: BorderRadius.circular(3))),
                            ]),
                          ),
                        ),
                      ),
                    ),
                  if (queueOpen)
                    PositionedDirectional(
                      key: const ValueKey('desktop-queue-pane'),
                      end: 0,
                      top: 0,
                      bottom: 0,
                      width: width,
                      child: Material(
                          color: colors.surfaceContainerLow,
                          child: widget.queue),
                    ),
                ]),
              ),
            ]),
          ),
          if (!widget.fullscreen) widget.transport,
        ]);
      }),
    );
  }
}
