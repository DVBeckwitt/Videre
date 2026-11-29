import 'dart:async';

import 'package:bloc/bloc.dart';
import 'package:flutter/material.dart';
import 'package:freezed_annotation/freezed_annotation.dart';
import 'package:clipious/settings/models/errors/invidious_service_error.dart';
import 'package:clipious/network/nerdvpn_access.dart';

import '../models/paginated_list.dart';

part 'item_list.freezed.dart';

enum ItemListErrors {
  none,
  couldNotFetchItems,
  invalidScope,
  nerdVpnApprovalPending,
  feedDisabled,
  feedAccessDenied,
  feedRateLimited,
  feedInvalid
}

ItemListErrors _publicFeedError(Object err) {
  if (err is NerdVpnAccessRequired) {
    return switch (err.state) {
      'rateLimited' => ItemListErrors.feedRateLimited,
      'missing' ||
      'signInRequired' ||
      'disabled' ||
      'denied' =>
        ItemListErrors.feedAccessDenied,
      _ => ItemListErrors.couldNotFetchItems,
    };
  }
  if (err is FormatException) return ItemListErrors.feedInvalid;
  if (err is! InvidiousServiceError) return ItemListErrors.couldNotFetchItems;
  if (err.statusCode == 403 &&
      err.errorCode == 'Administrator has disabled this endpoint.') {
    return ItemListErrors.feedDisabled;
  }
  return switch (err.statusCode) {
    401 || 403 => ItemListErrors.feedAccessDenied,
    429 => ItemListErrors.feedRateLimited,
    final status? when status >= 200 && status < 300 =>
      ItemListErrors.feedInvalid,
    _ => ItemListErrors.couldNotFetchItems,
  };
}

class ItemListCubit<T> extends Cubit<ItemListState<T>> {
  final ScrollController scrollController = ScrollController();
  Timer? _loadMoreTimer;
  bool _loading = false;
  int _sourceRevision = 0;
  Completer<void>? _loadComplete;
  Future<List<T>> Function()? _failedLoad;
  late List<T> _items;

  ItemListCubit(super.initialState) {
    _items = state.items;
    state.itemList.changes?.addListener(_visibilityChanged);
    state.itemList.sourceChanges?.addListener(_sourceChanged);
    onReady();
  }

  void _visibilityChanged() {
    if (!isClosed) {
      emit(state.copyWith(items: state.itemList.visibleItems(_items)));
    }
  }

  void _sourceChanged() {
    if (isClosed) return;
    final revision = ++_sourceRevision;
    _items = [];
    _failedLoad = null;
    emit(state.copyWith(items: [], loading: true, error: ItemListErrors.none));
    unawaited(_reloadSource(revision));
  }

  Future<void> _reloadSource(int revision) async {
    await _loadComplete?.future;
    if (revision == _sourceRevision) {
      await loadItems(state.itemList.refresh);
    }
  }

  @override
  Future<void> close() {
    state.itemList.changes?.removeListener(_visibilityChanged);
    state.itemList.sourceChanges?.removeListener(_sourceChanged);
    _loadMoreTimer?.cancel();
    _failedLoad = null;
    scrollController.dispose();
    return super.close();
  }

  void onReady() {
    getItems();
    scrollController.addListener(onScrollEvent);
  }

  void onScrollEvent([ScrollMetrics? metrics]) {
    if (!isClosed && !_loading && state.itemList.getHasMore()) {
      final position = metrics ??
          (scrollController.hasClients ? scrollController.position : null);
      if (position == null) return;
      if (position.maxScrollExtent * 0.9 < position.pixels) {
        _loadMoreTimer?.cancel();
        _loadMoreTimer = Timer(const Duration(milliseconds: 500), getMoreItems);
      }
    }
  }

  Future<void> getMoreItems() async {
    if (!isClosed && !_loading && state.itemList.getHasMore()) {
      await loadItems(() async {
        List<T> items = await state.itemList.getMoreItems();
        List<T> currentItems = List.from(_items)..addAll(items);
        return currentItems;
      });
    }
  }

  Future<void> refreshItems() async {
    await _loadComplete?.future;
    await loadItems(state.itemList.refresh);
  }

  Future<void> getItems() async {
    await loadItems(state.itemList.getItems);
  }

  /// Retry the failed request without resetting its page or continuation.
  Future<void> retryItems() async {
    final request = _failedLoad;
    if (request != null) await loadItems(request);
  }

  Future<void> loadItems(Future<List<T>> Function() refreshFunction) async {
    if (isClosed || _loading) return;
    _loadMoreTimer?.cancel();
    _loading = true;
    _failedLoad = null;
    final completion = _loadComplete = Completer<void>();
    final revision = _sourceRevision;
    bool current() => !isClosed && revision == _sourceRevision;
    emit(state.copyWith(error: ItemListErrors.none, loading: true));
    try {
      var items = await refreshFunction();
      if (current()) {
        _items = items;
        emit(state.copyWith(
            loading: false, items: state.itemList.visibleItems(items)));
      }
    } catch (err) {
      late ItemListErrors error;
      if (err is NerdVpnAccessRequired && err.state == 'waiting') {
        error = ItemListErrors.nerdVpnApprovalPending;
      } else if (state.itemList is PublicVideoFeedList) {
        error = _publicFeedError(err);
      } else if (err is InvidiousServiceError &&
          err.message == "Invalid scope") {
        error = ItemListErrors.invalidScope;
      } else {
        error = ItemListErrors.couldNotFetchItems;
      }
      if (current()) {
        _failedLoad = refreshFunction;
        emit(state.copyWith(error: error, loading: false));
      }
    } finally {
      _loading = false;
      _loadComplete = null;
      completion.complete();
    }
  }
}

@freezed
sealed class ItemListState<T> with _$ItemListState<T> {
  const factory ItemListState({
    required PaginatedList<T> itemList,
    @Default([]) List<T> items,
    @Default(true) bool loading,
    @Default(ItemListErrors.none) ItemListErrors error,
  }) = _ItemListState<T>;
}
