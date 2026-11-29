import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_bloc/flutter_bloc.dart';

import '../../../l10n/generated/app_localizations.dart';
import '../../../player/states/player.dart';
import '../../../settings/views/components/profile_picker.dart';

/// Shows a failed song selection above both the browsing route and the player.
/// The expanded phone player sits over the Navigator's page Scaffolds, while
/// a TV artist route can sit above the Scaffold that owns its player.
class MusicSelectionFeedback extends StatefulWidget {
  final Widget child;

  const MusicSelectionFeedback(
      {super.key, this.child = const SizedBox.shrink()});

  @override
  State<MusicSelectionFeedback> createState() => _MusicSelectionFeedbackState();
}

class _MusicSelectionFeedbackState extends State<MusicSelectionFeedback> {
  ValueNotifier<int>? _failures;
  OverlayEntry? _notice;
  Timer? _dismiss;

  void _show() {
    _removeNotice();
    final locals = AppLocalizations.of(context)!;
    final player = context.read<PlayerCubit>();
    final message = locals.musicPlaybackError;
    if (player.canConfigureMusicSelectionBackup) {
      final app = player.settings.appCubit;
      final session = app.state.sessionRevision;
      final profile = app.state.profileId;
      final entry = OverlayEntry(
          builder: (_) => Positioned(
                left: 0,
                right: 0,
                bottom: 0,
                child: SafeArea(
                    top: false,
                    child: Semantics(
                      liveRegion: true,
                      child: MaterialBanner(
                        content: Text(message),
                        actions: [
                          TextButton(
                            onPressed: () {
                              _removeNotice();
                              if (!app.isClosed &&
                                  app.state.sessionRevision == session &&
                                  app.state.profileId == profile) {
                                unawaited(showPlaybackBackupSetting(context));
                              }
                            },
                            child: Text(locals.playbackBackupInstance),
                          ),
                          IconButton(
                              onPressed: _removeNotice,
                              icon: const Icon(Icons.close),
                              tooltip: MaterialLocalizations.of(context)
                                  .closeButtonLabel),
                        ],
                      ),
                    )),
              ));
      _notice = entry;
      Overlay.of(context, rootOverlay: true).insert(entry);
      if (!MediaQuery.accessibleNavigationOf(context)) {
        _dismiss = Timer(const Duration(seconds: 8), _removeNotice);
      }
      return;
    }
    var shown = false;
    late final OverlayEntry entry;
    entry = OverlayEntry(
        builder: (_) => ExcludeFocus(
              child: IgnorePointer(child: ScaffoldMessenger(
                child: Builder(builder: (context) {
                  if (!shown) {
                    shown = true;
                    final messenger = ScaffoldMessenger.of(context);
                    WidgetsBinding.instance.addPostFrameCallback((_) {
                      if (!identical(entry, _notice)) return;
                      messenger
                          .showSnackBar(
                            SnackBar(
                                content: Text(message),
                                behavior: SnackBarBehavior.floating),
                          )
                          .closed
                          .then((_) {
                        if (identical(entry, _notice)) _removeNotice();
                      });
                    });
                  }
                  return const Scaffold(backgroundColor: Colors.transparent);
                }),
              )),
            ));
    _notice = entry;
    Overlay.of(context, rootOverlay: true).insert(entry);
  }

  void _removeNotice() {
    _dismiss?.cancel();
    _dismiss = null;
    final entry = _notice;
    _notice = null;
    entry?.remove();
    entry?.dispose();
  }

  @override
  void dispose() {
    _failures?.removeListener(_show);
    _removeNotice();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final failures = context
        .select((PlayerCubit player) => player.musicSelectionFailureRevision);
    if (!identical(failures, _failures)) {
      _failures?.removeListener(_show);
      _removeNotice();
      _failures = failures..addListener(_show);
    }
    return widget.child;
  }
}
