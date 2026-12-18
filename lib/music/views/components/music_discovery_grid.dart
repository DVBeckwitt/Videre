import 'dart:math' as math;

import 'package:flutter/material.dart';

import '../../../l10n/generated/app_localizations.dart';
import '../../../utils/motion.dart';
import 'music_catalog_cards.dart';

const musicDiscoveryPageSize = 9;
const musicDiscoveryPageCount = 5;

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
  }) : assert(itemCount > 0 &&
            itemCount <= musicDiscoveryPageSize * musicDiscoveryPageCount);

  final int itemCount;
  final IndexedWidgetBuilder itemBuilder;
  final ValueChanged<int> onPageChanged;
  final bool loading;
  final Object source;

  @override
  State<MusicDiscoveryGrid> createState() => _MusicDiscoveryGridState();
}

class _MusicDiscoveryGridState extends State<MusicDiscoveryGrid> {
  final _controller = PageController(keepPage: false);
  int _page = 0;
  int get _pages => (widget.itemCount - 1) ~/ musicDiscoveryPageSize + 1;

  @override
  void didUpdateWidget(MusicDiscoveryGrid oldWidget) {
    super.didUpdateWidget(oldWidget);
    final next =
        oldWidget.source != widget.source ? 0 : math.min(_page, _pages - 1);
    if (_page == next) return;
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
          constraints: const BoxConstraints(maxWidth: 608),
          child: LayoutBuilder(builder: (context, constraints) {
            const columns = 3;
            final gap = constraints.maxWidth < 420 ? 10.0 : 16.0;
            final width = (constraints.maxWidth - 2 * gap) / columns;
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
