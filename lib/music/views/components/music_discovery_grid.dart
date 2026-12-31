import 'dart:math' as math;

import 'package:flutter/material.dart';

import '../../../desktop/platform.dart';
import '../../../l10n/generated/app_localizations.dart';
import '../../../utils/motion.dart';
import 'music_catalog_cards.dart';

const musicDiscoveryPageSize = 9;
const musicDiscoveryPageCount = 5;
double get _maximumGridWidth => isLinuxDesktop ? 1728 : 608;

double musicDiscoveryHorizontalPadding(double width) => width < 600 ? 12 : 24;

({int columns, double gap, double width}) _gridLayout(double available) {
  final gap = available < 420 ? 10.0 : 16.0;
  const minimumDesktopCard = 164.0;
  final columns = isLinuxDesktop
      ? ((available + gap) / (minimumDesktopCard + gap))
          .floor()
          .clamp(3, musicDiscoveryPageSize)
      : 3;
  return (
    columns: columns,
    gap: gap,
    width: (available - (columns - 1) * gap) / columns
  );
}

double musicDiscoveryArtworkSize(double width, double ratio) {
  final available = width - 2 * musicDiscoveryHorizontalPadding(width);
  return _gridLayout(math.min(_maximumGridWidth, available)).width * ratio;
}

/// A horizontal pager of compact catalog cards. Only pages with verified
/// songs are reachable, even while the next recordings are being checked.
class MusicDiscoveryGrid extends StatefulWidget {
  const MusicDiscoveryGrid({
    super.key,
    required this.itemCount,
    required this.itemBuilder,
    required this.onPageChanged,
    required this.loading,
    required this.source,
    this.initialPage = 0,
  }) : assert(itemCount > 0 &&
            itemCount <= musicDiscoveryPageSize * musicDiscoveryPageCount);

  final int itemCount;
  final IndexedWidgetBuilder itemBuilder;
  final ValueChanged<int> onPageChanged;
  final bool loading;
  final Object source;
  final int initialPage;

  @override
  State<MusicDiscoveryGrid> createState() => _MusicDiscoveryGridState();
}

class _MusicDiscoveryGridState extends State<MusicDiscoveryGrid> {
  late int _page = _initialPage;
  late final _controller = PageController(initialPage: _page, keepPage: false);
  int get _initialPage => widget.initialPage.clamp(0, _pages - 1);
  int get _pages => (widget.itemCount - 1) ~/ musicDiscoveryPageSize + 1;

  @override
  void didUpdateWidget(MusicDiscoveryGrid oldWidget) {
    super.didUpdateWidget(oldWidget);
    final next = oldWidget.source != widget.source
        ? _initialPage
        : math.min(_page, _pages - 1);
    if (_page == next && oldWidget.source == widget.source) return;
    _page = next;
    final source = widget.source;
    // PageView can correct a shrinking scroll extent during layout without
    // emitting onPageChanged. Inform the owner after the new page is built.
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted || source != widget.source || _page != next) return;
      if (_controller.hasClients && _controller.page != next) {
        _controller.jumpToPage(next);
      }
      widget.onPageChanged(next);
    });
  }

  @override
  void dispose() {
    _controller.dispose();
    super.dispose();
  }

  void _showPage(int page) {
    if (AppMotion.allowsMovement(context)) {
      _controller.animateToPage(page,
          duration: const Duration(milliseconds: 220), curve: Curves.easeOut);
    } else {
      _controller.jumpToPage(page);
    }
  }

  @override
  Widget build(BuildContext context) => Center(
        child: ConstrainedBox(
          constraints: BoxConstraints(maxWidth: _maximumGridWidth),
          child: LayoutBuilder(builder: (context, constraints) {
            final (:columns, :gap, :width) = _gridLayout(constraints.maxWidth);
            final height = MusicCatalogCard.compactHeight(context, width);
            final rows = (math.min(widget.itemCount, musicDiscoveryPageSize) +
                    columns -
                    1) ~/
                columns;
            return Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                SizedBox(
                  height: rows * height + (rows - 1) * gap,
                  child: PageView.builder(
                    key: ValueKey(widget.source),
                    controller: _controller,
                    // Keep swipes on the grid at either edge and while the
                    // first page is still filling inside the app's own pager.
                    physics: const AlwaysScrollableScrollPhysics(),
                    itemCount: _pages,
                    onPageChanged: (page) {
                      if (_page == page) return;
                      setState(() => _page = page);
                      widget.onPageChanged(page);
                    },
                    itemBuilder: (context, page) {
                      final start = page * musicDiscoveryPageSize;
                      final end = math.min(
                          widget.itemCount, start + musicDiscoveryPageSize);
                      return ExcludeFocus(
                        excluding: page != _page,
                        child: Wrap(
                          spacing: gap,
                          runSpacing: gap,
                          children: [
                            for (var i = start; i < end; i++)
                              SizedBox(
                                width: width,
                                height: height,
                                child: widget.itemBuilder(context, i),
                              ),
                          ],
                        ),
                      );
                    },
                  ),
                ),
                if (_pages > 1 || widget.loading) _navigation(context),
              ],
            );
          }),
        ),
      );

  Widget _navigation(BuildContext context) {
    final theme = Theme.of(context);
    final colors = theme.colorScheme;
    final material = MaterialLocalizations.of(context);
    final first = _page * musicDiscoveryPageSize;
    return Row(
      mainAxisAlignment: MainAxisAlignment.center,
      children: [
        if (_pages > 1)
          IconButton(
            tooltip: material.previousPageTooltip,
            icon: const Icon(Icons.chevron_left),
            onPressed: _page > 0 ? () => _showPage(_page - 1) : null,
          ),
        Flexible(
          child: Column(mainAxisSize: MainAxisSize.min, children: [
            if (_pages > 1)
              Semantics(
                liveRegion: true,
                label: material.pageRowsInfoTitle(
                    first + 1,
                    math.min(widget.itemCount, first + musicDiscoveryPageSize),
                    widget.itemCount,
                    widget.loading),
                child: Row(mainAxisSize: MainAxisSize.min, children: [
                  for (var i = 0; i < _pages; i++)
                    Container(
                      width: i == _page ? 20 : 6,
                      height: 6,
                      margin: const EdgeInsets.all(4),
                      decoration: ShapeDecoration(
                        color:
                            i == _page ? colors.primary : colors.outlineVariant,
                        shape: const StadiumBorder(),
                      ),
                    ),
                ]),
              ),
            if (widget.loading)
              Text(
                AppLocalizations.of(context)?.musicDiscoverLoading ??
                    material.refreshIndicatorSemanticLabel,
                style: theme.textTheme.labelMedium
                    ?.copyWith(color: colors.onSurfaceVariant),
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
              ),
          ]),
        ),
        if (_pages > 1)
          IconButton(
            tooltip: material.nextPageTooltip,
            icon: const Icon(Icons.chevron_right),
            onPressed: _page + 1 < _pages ? () => _showPage(_page + 1) : null,
          ),
      ],
    );
  }
}
