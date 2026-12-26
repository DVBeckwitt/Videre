import 'dart:async';
import 'dart:collection';

import 'package:clipious/player/models/media_event.dart';
import 'package:clipious/player/models/music_selection_feedback.dart';
import 'package:clipious/player/models/named_music_queue.dart';
import 'package:clipious/player/states/player.dart';
import 'package:clipious/settings/models/db/settings.dart';
import 'package:clipious/utils/sembast_sqflite_database.dart';
import 'package:clipious/videos/models/ided_video.dart';
import 'package:clipious/videos/models/video.dart';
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

class CountingVideoQueue extends ListBase<Video> {
  CountingVideoQueue(this.entries);
  final List<Video> entries;
  int visits = 0;

  @override
  int get length => entries.length;
  @override
  set length(int value) => throw UnsupportedError('Read only');
  @override
  Video operator [](int index) {
    visits++;
    return entries[index];
  }

  @override
  void operator []=(int index, Video value) =>
      throw UnsupportedError('Read only');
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
  // These recording fixtures use widget-owned decoders.
  bool get ownsAudioDecoder => false;
  VoidCallback? prepareDiscoveryPlayer() => null;
  int musicSelectionPresentationRevision = 0;
  final _selectionZone = Object();
  bool get ownsOriginatingMusicSelection {
    final active = _activeRequest;
    return active != null && identical(Zone.current[_selectionZone], active);
  }

  final musicSelectionFeedback = ValueNotifier<MusicSelectionStatus?>(null);
  IdedVideo? get selectedMusicOpeningEntry => null;
  Future<void> Function()? _retry;
  Future<void>? _pending;
  MusicSelectionStatus? _activeRequest;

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
    _activeRequest = request;
    bool current() =>
        !isClosed &&
        identical(request, _activeRequest) &&
        isCurrent?.call() != false;
    musicSelectionFeedback.value = request;
    _retry = null;
    try {
      await runZoned(() => play(current),
          zoneValues: {_selectionZone: request});
    } catch (_) {
      if (current() && identical(request, musicSelectionFeedback.value)) {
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
      if (identical(_activeRequest, request)) _activeRequest = null;
      if (identical(_pending, done.future)) _pending = null;
      done.complete();
    }
  }

  Future<void> retryMusicSelection(MusicSelectionStatus expected) async {
    if (identical(expected, musicSelectionFeedback.value)) await _retry?.call();
  }

  void dismissMusicOpeningPlayer({bool minimize = true}) {
    musicSelectionPresentationRevision++;
    musicSelectionFeedback.value = null;
  }

  void cancelPendingMusicSelection() {
    _activeRequest = null;
    _retry = null;
    musicSelectionFeedback.value = null;
  }

  @override
  Future<void> close() {
    musicSelectionFeedback.dispose();
    return super.close();
  }
}
