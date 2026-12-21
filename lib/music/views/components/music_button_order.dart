import 'package:flutter/material.dart';

import '../../../l10n/generated/app_localizations.dart';

class MusicButtonOrder<T> extends StatelessWidget {
  final String keyPrefix;
  final List<T> items;
  final String Function(T) label;
  final String Function(T) itemKey;
  final bool enabled;
  final bool scrollable;
  final ValueChanged<List<T>> onChanged;
  final void Function(T item, bool show)? onToggle;
  final bool Function(T item)? isChecked;
  final bool Function(T item)? canToggle;
  final Widget? header;
  final Widget? footer;
  final EdgeInsets? padding;

  const MusicButtonOrder({
    super.key,
    required this.keyPrefix,
    required this.items,
    required this.label,
    required this.itemKey,
    required this.enabled,
    required this.onChanged,
    this.scrollable = false,
    this.onToggle,
    this.isChecked,
    this.canToggle,
    this.header,
    this.footer,
    this.padding,
  });

  void _move(int from, int to) {
    if (!enabled || from == to) return;
    final result = List.of(items);
    result.insert(to, result.removeAt(from));
    onChanged(result);
  }

  @override
  Widget build(BuildContext context) {
    final locals = AppLocalizations.of(context)!;
    return ReorderableListView.builder(
      shrinkWrap: !scrollable,
      primary: scrollable ? null : false,
      physics: scrollable ? null : const NeverScrollableScrollPhysics(),
      buildDefaultDragHandles: false,
      header: header,
      footer: footer,
      padding: padding,
      itemCount: items.length,
      onReorder: (from, to) => _move(from, to > from ? to - 1 : to),
      itemBuilder: (context, index) {
        final item = items[index];
        final key = '$keyPrefix-${itemKey(item)}';
        return Row(key: ValueKey(key), children: [
          ReorderableDragStartListener(
            index: index,
            enabled: enabled,
            child: Padding(
                padding: const EdgeInsets.all(12),
                child: Icon(Icons.drag_handle,
                    semanticLabel: locals.phoneNavigationMove)),
          ),
          Expanded(
              child: onToggle == null || canToggle?.call(item) == false
                  ? ListTile(
                      contentPadding: EdgeInsets.zero, title: Text(label(item)))
                  : SwitchListTile(
                      key: ValueKey('$key-toggle'),
                      contentPadding: EdgeInsets.zero,
                      title: Text(label(item)),
                      value: isChecked?.call(item) ?? true,
                      onChanged:
                          enabled ? (show) => onToggle!(item, show) : null,
                    )),
          PopupMenuButton<bool>(
            key: ValueKey('$key-move'),
            enabled: enabled && items.length > 1,
            tooltip: '${locals.phoneNavigationMove} · ${label(item)}',
            onSelected: (earlier) =>
                _move(index, earlier ? index - 1 : index + 1),
            itemBuilder: (_) => [
              if (index > 0)
                PopupMenuItem(
                    value: true, child: Text(locals.phoneNavigationEarlier)),
              if (index < items.length - 1)
                PopupMenuItem(
                    value: false, child: Text(locals.phoneNavigationLater)),
            ],
          ),
        ]);
      },
    );
  }
}
