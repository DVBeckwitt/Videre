import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import '../../../l10n/generated/app_localizations.dart';

/// The source route may pop and the player may expand after a tap commits.
/// Keep the action on the root overlay for the lifetime of the cubit's offer.
class PreviousMusicQueueAction extends StatefulWidget {
  final ValueListenable<Object?> offers;
  final Future<bool> Function(Object) restore;
  final Widget child;

  const PreviousMusicQueueAction(
      {super.key,
      required this.offers,
      required this.restore,
      required this.child});

  @override
  State<PreviousMusicQueueAction> createState() =>
      _PreviousMusicQueueActionState();
}

class _PreviousMusicQueueActionState extends State<PreviousMusicQueueAction> {
  OverlayEntry? _entry;

  @override
  void initState() {
    super.initState();
    _listen();
  }

  @override
  void didUpdateWidget(PreviousMusicQueueAction oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (!identical(widget.offers, oldWidget.offers)) {
      oldWidget.offers.removeListener(_update);
      _listen();
    }
  }

  void _listen() {
    widget.offers.addListener(_update);
    _update();
  }

  void _remove() {
    _entry?.remove();
    _entry?.dispose();
    _entry = null;
  }

  void _update() {
    _remove();
    final offer = widget.offers.value;
    if (offer == null) return;
    final binding = WidgetsBinding.instance;
    binding.addPostFrameCallback((_) {
      if (mounted && identical(widget.offers.value, offer) && _entry == null) {
        _show(offer);
      }
    });
    binding.ensureVisualUpdate();
  }

  void _show(Object offer) {
    // D-pad traversal stays within the player's route focus scope.
    final playerFocus = FocusScope.of(context);
    final entry = OverlayEntry(
      builder: (context) => Positioned(
        left: 0,
        right: 0,
        bottom: 0,
        child: SafeArea(
          top: false,
          minimum: const EdgeInsets.all(12),
          child: Center(
            child: Semantics(
              liveRegion: true,
              child: Focus(
                parentNode: playerFocus,
                canRequestFocus: false,
                child: Shortcuts(
                  shortcuts: {
                    LogicalKeySet(LogicalKeyboardKey.select):
                        const ActivateIntent(),
                  },
                  child: ElevatedButton.icon(
                    onPressed: () {
                      if (mounted && identical(widget.offers.value, offer)) {
                        unawaited(widget.restore(offer));
                      }
                    },
                    icon: const Icon(Icons.restore),
                    label: Text(AppLocalizations.of(context)!
                        .musicRestorePreviousQueue),
                  ),
                ),
              ),
            ),
          ),
        ),
      ),
    );
    _entry = entry;
    Overlay.of(context, rootOverlay: true).insert(entry);
  }

  @override
  Widget build(BuildContext context) => widget.child;

  @override
  void dispose() {
    widget.offers.removeListener(_update);
    _remove();
    super.dispose();
  }
}
