import 'dart:math';

import 'package:flutter/material.dart';

import '../../../player/views/components/player_modal_back_handler.dart';

/// A bounded notes panel for a Watch page or its active player.
class WatchNotesPane extends StatelessWidget {
  final String title;
  final VoidCallback onClose;
  final Widget child;

  const WatchNotesPane({
    super.key,
    required this.title,
    required this.onClose,
    required this.child,
  });

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    return PlayerModalBackHandler(
      onBack: onClose,
      child: Material(
        color: theme.colorScheme.surface,
        child: LayoutBuilder(
          builder: (context, constraints) => Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              SizedBox(
                height:
                    min(kMinInteractiveDimension, constraints.maxHeight / 3),
                child: Padding(
                  padding: const EdgeInsets.only(left: 16, right: 4),
                  child: Row(
                    children: [
                      Expanded(
                        child: Text(
                          title,
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: theme.textTheme.titleMedium,
                        ),
                      ),
                      IconButton(
                        tooltip:
                            MaterialLocalizations.of(context).closeButtonLabel,
                        onPressed: onClose,
                        icon: const Icon(Icons.close_rounded),
                      ),
                    ],
                  ),
                ),
              ),
              Expanded(child: child),
            ],
          ),
        ),
      ),
    );
  }
}
