import 'package:bloc/bloc.dart';
import 'package:clipious/videos/models/video.dart';
import 'package:freezed_annotation/freezed_annotation.dart';
import 'package:logging/logging.dart';
import 'package:clipious/recommendations/recommendation_service.dart';

import '../../globals.dart';
import '../../playlists/models/playlist.dart';

part 'add_to_playlist.freezed.dart';

const String likePlaylistName = '❤️';

class AddToPlaylistCubit extends Cubit<AddToPlaylistController> {
  final log = Logger('AddToPlaylistcubit');
  final Video? video;
  bool accountListUnavailable = false;
  bool Function()? listOwnerCurrent;
  int _load = 0;
  bool _liking = false;

  AddToPlaylistCubit(super.initialState, {this.video}) {
    onReady();
  }

  Future<void> addToPlaylist(String playlistId) async {
    if (isClosed || listOwnerCurrent?.call() == false) {
      throw StateError('The playlist account changed.');
    }
    final owner = RecommendationService.forProfile(db, db.profileId);
    final generation = owner.generation(_recommendationDomain);
    final alreadySaved = state.playlists.any((playlist) =>
        playlist.playlistId == playlistId &&
        playlist.videos.any((item) => item.videoId == state.videoId));
    await service.addVideoToPlaylist(playlistId, state.videoId, video: video);
    if (!alreadySaved) {
      await _recordPreference(owner, RecommendationFeedback.save, generation);
    }
    await onReady();
  }

  RecommendationDomain get _recommendationDomain => video?.musicMetadata == null
      ? RecommendationDomain.video
      : RecommendationDomain.music;

  Future<void> _recordPreference(RecommendationService owner,
      RecommendationFeedback feedback, int generation) async {
    final item = video;
    if (item == null || !owner.learningEnabled(_recommendationDomain)) return;
    try {
      await owner.feedback(item, _recommendationDomain, feedback,
          expectedGeneration: generation);
    } catch (_) {
      log.fine('Local recommendation learning unavailable');
    }
  }

  Future<List<Playlist>?> _playlists() async {
    try {
      return await service.getUserPlaylists(postProcessing: false);
    } catch (_) {
      return null;
    }
  }

  bool Function()? _ownerCheck(AccountPlaylistPage? page) {
    if (page == null) return null;
    return () {
      try {
        return page.isCurrent();
      } on StateError {
        // A fixed-profile database throws if the profile was deleted.
        return false;
      }
    };
  }

  void _publish(List<Playlist>? rows) {
    final page = rows is AccountPlaylistPage ? rows : null;
    if (rows != null) listOwnerCurrent = _ownerCheck(page);
    final current = rows != null && listOwnerCurrent?.call() != false;
    accountListUnavailable = !current || page?.unavailable == true;
    final playlists = current ? rows : const <Playlist>[];
    var count = 0;
    bool? liked;
    for (final playlist in playlists) {
      final contains =
          playlist.videos.any((item) => item.videoId == state.videoId);
      if (contains) count++;
      // Only the first matching playlist owns the Like button.
      if (playlist.title == likePlaylistName) liked ??= contains;
    }
    emit(state.copyWith(
        playlists: playlists,
        playListCount: count,
        isVideoLiked: liked ?? false,
        loading: false));
  }

  Future<void> onReady() async {
    if (isClosed || _liking) return;
    final load = ++_load;
    emit(state.copyWith(loading: true));
    final rows = await _playlists();
    if (!isClosed && load == _load) _publish(rows);
  }

  Future<void> toggleLike() async {
    if (isClosed || state.loading) return;
    final originalOwner = listOwnerCurrent;
    if (originalOwner?.call() == false) {
      _publish(null);
      return;
    }
    final database = db;
    final owner =
        RecommendationService.forProfile(database, database.profileId);
    final generation = owner.generation(_recommendationDomain);
    bool Function()? pageCurrent;
    bool current() =>
        !isClosed &&
        identical(database, db) &&
        database.profileId == owner.profileId &&
        originalOwner?.call() != false &&
        pageCurrent?.call() != false;

    _liking = true;
    emit(state.copyWith(loading: true));
    List<Playlist>? rows;
    try {
      rows = await _playlists();
      if (rows == null) return;
      final page = rows is AccountPlaylistPage ? rows : null;
      pageCurrent = _ownerCheck(page);
      if (!current()) return;
      final likes = rows.where((p) => p.title == likePlaylistName).firstOrNull;
      if (likes == null && page?.unavailable == true) return;
      final occurrence = likes?.videos
          .where((item) => item.videoId == state.videoId)
          .firstOrNull;
      if (likes != null && occurrence != null) {
        final id = likes.isLocal ? occurrence.videoId : occurrence.indexId;
        if (id == null) return;
        await service.deleteUserPlaylistVideo(likes.playlistId, id);
      } else {
        final id = likes?.playlistId ??
            await service.createPlayList(likePlaylistName, 'local');
        if (id == null || !current()) return;
        await service.addVideoToPlaylist(id, state.videoId, video: video);
        if (current()) {
          await _recordPreference(
              owner, RecommendationFeedback.like, generation);
        }
      }
      if (current()) rows = await _playlists();
    } finally {
      _liking = false;
      if (!isClosed) _publish(current() ? rows : null);
    }
  }

  Future<void> saveVideoToPlaylist(String selectedPlaylistId) async {
    await addToPlaylist(selectedPlaylistId);
  }
}

@freezed
sealed class AddToPlaylistController with _$AddToPlaylistController {
  const factory AddToPlaylistController(String videoId,
      {@Default([]) List<Playlist> playlists,
      @Default(0) int playListCount,
      @Default(false) bool isVideoLiked,
      @Default(true) bool loading,
      @Default(false) bool isLoggedIn}) = _AddToPlaylistController;
}
