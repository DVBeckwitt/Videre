import 'dart:async';

import 'package:flutter/material.dart';

import '../../../l10n/generated/app_localizations.dart';

typedef MusicSortChange<T> = Future<void> Function(
    {T? field, bool? descending});

/// [onOpen] captures the active session when the menu opens. Only a selection
/// runs its command, even if the button rebuilds while the menu is visible.
Widget musicSortPopup<T extends Enum>(
  BuildContext context, {
  Key? key,
  required bool enabled,
  required bool compact,
  required List<T> fields,
  required T field,
  required bool descending,
  required String Function(T) label,
  required MusicSortChange<T>? Function() onOpen,
}) {
  final locals = AppLocalizations.of(context)!;
  return PopupMenuButton<Future<void> Function()>(
    useRootNavigator: true,
    key: key,
    enabled: enabled,
    tooltip: locals.searchSortBy,
    onSelected: (command) => unawaited(command()),
    itemBuilder: (_) {
      final change = onOpen();
      if (change == null) return [];
      return [
        for (final option in fields)
          CheckedPopupMenuItem(
            checked: option == field,
            value: () => change(field: option),
            child: Text(label(option)),
          ),
        const PopupMenuDivider(),
        for (final down in [false, true])
          CheckedPopupMenuItem(
            checked: down == descending,
            value: () => change(descending: down),
            child: Text(down
                ? locals.localMusicDescending
                : locals.localMusicAscending),
          ),
      ];
    },
    icon: compact ? const Icon(Icons.sort) : null,
    child: compact
        ? null
        : Padding(
            padding: const EdgeInsets.symmetric(vertical: 12),
            child: Row(mainAxisSize: MainAxisSize.min, children: [
              Flexible(
                child: Text(label(field),
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: Theme.of(context).textTheme.titleSmall),
              ),
              const SizedBox(width: 8),
              Icon(
                  descending
                      ? Icons.arrow_downward_rounded
                      : Icons.arrow_upward_rounded,
                  size: 16),
            ]),
          ),
  );
}
