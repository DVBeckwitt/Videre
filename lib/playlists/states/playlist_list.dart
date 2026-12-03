import 'dart:async';

import 'package:bloc/bloc.dart';
import 'package:flutter/material.dart';
import 'package:freezed_annotation/freezed_annotation.dart';
import 'package:clipious/utils/models/paginated_list.dart';

import '../models/playlist.dart';

part 'playlist_list.freezed.dart';

const couldNotGetPlaylits = 'could-not-get-playlists';

class PlaylistListCubit extends Cubit<PlaylistListState> {
  final ScrollController scrollController = ScrollController();
  Timer? _loadMoreTimer;
  final Listenable? accountChanges;
  Completer<void>? _loadComplete;
  bool get _loading => _loadComplete != null;
  Future<List<Playlist>> Function()? _failedLoad;
  PlaylistListCubit(super.initialState, {this.accountChanges}) {
    accountChanges?.addListener(_accountChanged);
    onReady();
  }

  void _accountChanged() {
    if (isClosed) return;
    // A response holding the previous login may still be in flight.
    _loadComplete = null;
    emit(state.copyWith(
        playlists:
            state.playlists.where((playlist) => playlist.isLocal).toList(),
        loading: true,
        error: ''));
    unawaited(getPlaylists());
  }

  void onReady() {
    scrollController.addListener(onScrollEvent);
    getPlaylists();
  }

  void onScrollEvent([ScrollMetrics? metrics]) {
    if (isClosed ||
        _loading ||
        _failedLoad != null ||
        !state.paginatedList.getHasMore()) {
      return;
    }
    final position = metrics ??
        (scrollController.hasClients ? scrollController.position : null);
    if (position == null) return;
    if (position.pixels >= position.maxScrollExtent * 0.9) {
      _loadMoreTimer?.cancel();
      _loadMoreTimer =
          Timer(const Duration(milliseconds: 500), getMorePlaylists);
    }
  }

  Future<void> getMorePlaylists() async {
    if (!isClosed && state.paginatedList.getHasMore()) {
      await loadPlaylist(() async {
        final playlists = await state.paginatedList.getMoreItems();
        return [...state.playlists, ...playlists];
      });
    }
  }

  Future<void> refreshPlaylists() async {
    await _loadComplete?.future;
    await loadPlaylist(state.paginatedList.refresh);
  }

  Future<void> getPlaylists() async {
    await loadPlaylist(state.paginatedList.getItems);
  }

  Future<void> retry() async {
    final request = _failedLoad;
    if (request != null) await loadPlaylist(request);
  }

  Future<void> loadPlaylist(
      Future<List<Playlist>> Function() refreshFunction) async {
    if (_loading || isClosed) return;
    _failedLoad = null;
    final completed = _loadComplete = Completer<void>();
    bool current() => !isClosed && identical(_loadComplete, completed);
    _loadMoreTimer?.cancel();
    emit(state.copyWith(error: '', loading: true));
    try {
      final playlists = await refreshFunction();
      if (current()) {
        emit(state.copyWith(playlists: playlists, loading: false));
      }
    } catch (error) {
      if (current()) {
        _failedLoad = refreshFunction;
        emit(state.copyWith(
            playlists: error is AccountPlaylistAccessDenied
                ? error.localPlaylists
                : state.playlists,
            error: couldNotGetPlaylits,
            loading: false));
      }
    } finally {
      if (identical(_loadComplete, completed)) _loadComplete = null;
      completed.complete();
    }
  }

  @override
  Future<void> close() {
    accountChanges?.removeListener(_accountChanged);
    _loadMoreTimer?.cancel();
    _failedLoad = null;
    scrollController.dispose();
    return super.close();
  }
}

@freezed
sealed class PlaylistListState with _$PlaylistListState {
  const factory PlaylistListState(
      {required PaginatedList<Playlist> paginatedList,
      @Default([]) List<Playlist> playlists,
      @Default(true) bool loading,
      @Default('') String error}) = _PlaylistListState;
}
