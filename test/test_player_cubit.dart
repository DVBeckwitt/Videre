import 'dart:async';

import 'package:clipious/player/models/media_event.dart';
import 'package:clipious/player/models/music_selection_feedback.dart';
import 'package:clipious/player/models/named_music_queue.dart';
import 'package:clipious/player/states/player.dart';
import 'package:clipious/settings/models/db/settings.dart';
import 'package:clipious/utils/sembast_sqflite_database.dart';
import 'package:clipious/videos/models/ided_video.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/widgets.dart' show Route;
import 'package:flutter_bloc/flutter_bloc.dart';

/// Opens a current-format database before a widget test constructs its player.
/// Migration tests should open an unseeded database and supply legacy data.
Future<SembastSqfDb> createPlayerTestDatabase() async {
  final database = await SembastSqfDb.createInMemory();
  await database.saveSetting(SettingsValue(
      namedMusicQueuesSetting, NamedMusicQueue.encodeAll(const [])));
  return database;
}

class TestPlayerCubit extends PlayerCubit {
  TestPlayerCubit(super.initialState, super.settings,
      {super.learningTimeMicroseconds, super.fromMusic});

  @override
  Future<void> onReady() async {}

  @override
  void mapMediaEventToMediaHandler(MediaEvent event) {}
}

/// Gives widget fixtures that record play calls observable pending state.
/// Player handoff and cancellation are exercised with the real PlayerCubit.
mixin TestMusicRowSelection on Cubit<PlayerState> {
  final musicSelectionFeedback = ValueNotifier<MusicSelectionStatus?>(null);
  IdedVideo? get selectedMusicOpeningEntry => null;
  Future<void> Function()? _retry;
  Future<void>? _pending;

  Future<void> selectMusicOccurrence(MusicSelectionOccurrence occurrence,
      Future<void> Function(bool Function() current) play,
      {bool Function()? isCurrent,
      bool showOpeningPlayer = false,
      Route<dynamic>? openingRoute}) async {
    if (isCurrent?.call() == false) return;
    final active = musicSelectionFeedback.value;
    if (active != null && !active.failed && active.occurrence == occurrence) {
      await _pending;
      return;
    }
    final done = Completer<void>();
    _pending = done.future;
    final request = MusicSelectionStatus(occurrence,
        showOpeningPlayer: showOpeningPlayer, openingRoute: openingRoute);
    bool current() =>
        !isClosed &&
        identical(request, musicSelectionFeedback.value) &&
        isCurrent?.call() != false;
    musicSelectionFeedback.value = request;
    _retry = null;
    try {
      await play(current);
    } catch (_) {
      if (current()) {
        musicSelectionFeedback.value = MusicSelectionStatus(occurrence,
            failed: true,
            showOpeningPlayer: showOpeningPlayer,
            openingRoute: openingRoute);
        _retry = () => selectMusicOccurrence(occurrence, play,
            isCurrent: isCurrent,
            showOpeningPlayer: showOpeningPlayer,
            openingRoute: openingRoute);
      }
    } finally {
      if (!isClosed && identical(request, musicSelectionFeedback.value)) {
        musicSelectionFeedback.value = null;
      }
      if (identical(_pending, done.future)) _pending = null;
      done.complete();
    }
  }

  Future<void> retryMusicSelection(MusicSelectionStatus expected) async {
    if (identical(expected, musicSelectionFeedback.value)) await _retry?.call();
  }

  void cancelPendingMusicSelection() {
    _retry = null;
    musicSelectionFeedback.value = null;
  }

  @override
  Future<void> close() {
    musicSelectionFeedback.dispose();
    return super.close();
  }
}
