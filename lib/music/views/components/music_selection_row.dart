import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_bloc/flutter_bloc.dart';

import '../../../app/states/app.dart';
import '../../../l10n/generated/app_localizations.dart';
import '../../../main.dart' show isTv;
import '../../../player/models/music_selection_feedback.dart';
import '../../../player/states/player.dart';
import 'music_selection_feedback.dart';

export '../../../player/models/music_selection_feedback.dart'
    show MusicSelectionOccurrence;

// TV browse routes have no player until they open Now Playing. Keep the
// launching occurrence on its source route during that handoff.
final _routeSelections = Expando<_RouteMusicSelection>();

class _RouteMusicSelection extends ValueNotifier<MusicSelectionStatus?> {
  _RouteMusicSelection(Route<dynamic> route) : super(null) {
    route.popped.then((_) {
      onDeparture?.call(true);
      clear();
    });
  }

  void Function(bool popped)? onDeparture;
  VoidCallback? retry;
  StreamSubscription<AppState>? sessionChanges;

  void clear() {
    sessionChanges?.cancel();
    sessionChanges = null;
    retry = null;
    value = null;
  }
}

_RouteMusicSelection _selectionFor(Route<dynamic> route) =>
    _routeSelections[route] ??= _RouteMusicSelection(route);

void retireMusicSelectionOnRouteDeparture(Route<dynamic>? route) {
  if (route != null) {
    _routeSelections[route]?.onDeparture?.call(!route.isActive);
  }
}

/// A source route layered above the active player can present its own opening.
abstract interface class MusicSelectionPlayerRoute {}

Future<void> selectMusicRow(
  BuildContext context,
  MusicSelectionOccurrence occurrence,
  Future<void> Function(bool Function() current) play, {
  bool Function()? isCurrent,
  bool opensRoute = false,
}) async {
  final route = ModalRoute.of(context);
  final openingRoute =
      !opensRoute && route is MusicSelectionPlayerRoute ? route : null;
  var submitted = false;
  final player = context.read<PlayerCubit?>();
  bool current() {
    // A popped browse route can no longer veto a recording that it submitted.
    // The player still verifies the request, session, and source at admission.
    if (submitted && player != null && route != null && !route.isActive) {
      return true;
    }
    return context.mounted &&
        (opensRoute || (isTv && openingRoute == null)
                ? route?.isActive
                : route?.isCurrent) !=
            false &&
        isCurrent?.call() != false;
  }

  if (!current()) return;
  if (player != null) {
    return player.selectMusicOccurrence(occurrence, (ownsRequest) {
      submitted = true;
      if (!opensRoute && (!isTv || openingRoute != null) && route != null) {
        final feedback = player.musicSelectionFeedback;
        final selection = _selectionFor(route);
        void release() {
          if (identical(feedback.value?.occurrence, occurrence)) return;
          selection.onDeparture = null;
          feedback.removeListener(release);
        }

        selection.onDeparture = (popped) {
          if (popped) {
            player.dismissMusicOpeningPlayer(minimize: openingRoute == null);
          } else {
            player.cancelPendingMusicSelection();
          }
        };
        feedback.addListener(release);
      }
      return play(ownsRequest);
    },
        isCurrent: current,
        showOpeningPlayer: !opensRoute && !isTv && openingRoute == null,
        openingRoute: openingRoute);
  }
  if (route == null) return play(current);
  final selection = _selectionFor(route);
  final pending = selection.value;
  if (pending != null && !pending.failed && pending.occurrence == occurrence) {
    return;
  }
  final request = MusicSelectionStatus(occurrence);
  selection.clear();
  final app = context.read<AppCubit?>();
  final session = app?.state;
  bool sameSession(AppState state) =>
      !state.globalLoading &&
      !state.sessionRecoveryRequired &&
      state.profileId == session?.profileId &&
      state.sessionRevision == session?.sessionRevision &&
      state.server == session?.server;
  if (app != null && !sameSession(app.state)) return;
  selection.sessionChanges = app?.stream.listen((state) {
    if (!sameSession(state)) selection.clear();
  });
  selection.value = request;
  bool ownsRequest() =>
      identical(selection.value, request) &&
      (app == null || sameSession(app.state)) &&
      current();
  try {
    await play(ownsRequest);
  } catch (_) {
    if (!ownsRequest()) return;
    final failed = MusicSelectionStatus(occurrence, failed: true);
    selection.retry = () {
      if (!identical(selection.value, failed) ||
          !current() ||
          !route.isCurrent ||
          (app != null && !sameSession(app.state))) {
        return;
      }
      unawaited(selectMusicRow(context, occurrence, play,
          isCurrent: isCurrent, opensRoute: opensRoute));
    };
    selection.value = failed;
  } finally {
    if (identical(selection.value, request)) selection.clear();
  }
}

/// Replaces the requested row's artwork/number with its selection status.
class MusicSelectionRowIndicator extends StatelessWidget {
  const MusicSelectionRowIndicator({
    super.key,
    required this.occurrence,
    required this.child,
    this.preserveChild = false,
  });

  final MusicSelectionOccurrence occurrence;
  final Widget child;
  final bool preserveChild;

  Widget _loading(String label) => Semantics(
        liveRegion: true,
        label: label,
        child: const ExcludeSemantics(
          child: SizedBox.square(
              dimension: 24, child: CircularProgressIndicator(strokeWidth: 2)),
        ),
      );

  @override
  Widget build(BuildContext context) {
    final player = context.read<PlayerCubit?>();
    final route = ModalRoute.of(context);
    final routeSelection =
        player == null && route != null ? _selectionFor(route) : null;
    final feedback = player?.musicSelectionFeedback ?? routeSelection;
    final locals = AppLocalizations.of(context)!;
    if (feedback == null) return child;
    return ValueListenableBuilder(
      valueListenable: feedback,
      child: child,
      builder: (context, status, idle) {
        if (status == null || status.occurrence != occurrence) return idle!;
        final label = musicSelectionStatusLabel(locals, status);
        final indicator = !status.failed
            ? _loading(label)
            : Semantics(
                liveRegion: true,
                label: label,
                child: IconButton(
                  tooltip: status.failure == null || player == null
                      ? locals.retry
                      : locals.playbackFailureDetails,
                  icon: Icon(status.failure == null || player == null
                      ? Icons.refresh
                      : Icons.info_outline),
                  onPressed: player == null
                      ? routeSelection?.retry
                      : status.failure == null
                          ? () => player.retryMusicSelection(status)
                          : () => showMusicSelectionRecovery(
                              context, player, status),
                ),
              );
        return preserveChild
            ? Row(mainAxisSize: MainAxisSize.min, children: [
                indicator,
                const SizedBox(width: 8),
                Flexible(child: idle!),
              ])
            : indicator;
      },
    );
  }
}
