import 'package:bloc/bloc.dart';
import 'package:clipious/videos/models/video.dart';
import 'package:freezed_annotation/freezed_annotation.dart';
import 'package:clipious/downloads/models/downloaded_video.dart';

import '../../globals.dart';
import '../models/db/progress.dart';
import '../services/watch_history.dart';

part 'video_in_list.freezed.dart';

class VideoProgressReader {
  final _database = db.forProfile(db.profileId);
  late final _watch = WatchRepository.forDatabase(_database);

  ({double progress, bool watched}) read(String id) {
    final value = _database.getVideoProgress(id);
    final progress = value.isFinite ? value.clamp(0.0, 1.0).toDouble() : 0.0;
    final watched = _watch?.isWatched(id, progress: progress) ??
        progress >= watchedProgressThreshold;
    return (progress: progress, watched: watched);
  }
}

class VideoInListCubit extends Cubit<VideoInListState> {
  late final _history = VideoProgressReader();

  VideoInListCubit(super.initialState) {
    if (state.video == null) return;
    playbackHistoryRevision.addListener(updateProgress);
    updateProgress();
  }

  void updateProgress() {
    final id = state.video?.videoId;
    if (id == null) return;
    final status = _history.read(id);
    if (status.progress != state.progress || status.watched != state.watched) {
      emit(state.copyWith(progress: status.progress, watched: status.watched));
    }
  }

  @override
  Future<void> close() {
    playbackHistoryRevision.removeListener(updateProgress);
    return super.close();
  }

  void showVideoDetails() {
    if (state.video != null) {
      var video = state.video?.copyWith(filtered: false);
      emit(state.copyWith(video: video));
    }
  }
}

@freezed
sealed class VideoInListState with _$VideoInListState {
  @Assert('video == null || offlineVideo == null',
      'cannot provide both video and offline video')
  const factory VideoInListState(
      {@Default(0) double progress,
      @Default(false) bool watched,
      Video? video,
      DownloadedVideo? offlineVideo}) = _VideoInListState;
}
