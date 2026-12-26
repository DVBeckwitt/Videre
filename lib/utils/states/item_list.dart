import 'dart:async';

import 'package:bloc/bloc.dart';
import 'package:flutter/foundation.dart' show setEquals;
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

ItemListErrors _feedError(Object err) {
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
  // A channel group may be absent from several account-feed pages. Bound the
  // search per action; the explicit Load more control remains available.
  static const _additionalGroupPages = 3;
  final ScrollController scrollController = ScrollController();
  Timer? _loadMoreTimer;
  bool _loading = false;
  bool _sourceReloadPending = false;
  int _sourceRevision = 0;
  Completer<void>? _loadComplete;
  Future<List<T>> Function()? _failedLoad;
  bool _failedLoadAppends = false;
  late List<T> _items;
  List<T>? _partial;
  SubscriptionChannelFilter? _lastChannelFilter;
  int _filterRevision = 0;

  SubscriptionVideoList? get _subscriptionList {
    final list = state.itemList;
    return list is SubscriptionVideoList ? list as SubscriptionVideoList : null;
  }

  ItemListCubit(super.initialState) {
    _items = state.items;
    _lastChannelFilter = _subscriptionList?.channelFilter?.value;
    state.itemList.changes?.addListener(_visibilityChanged);
    state.itemList.sourceChanges?.addListener(_sourceChanged);
    onReady();
  }

  void _visibilityChanged() {
    if (isClosed) return;
    final filter = _subscriptionList?.channelFilter?.value;
    final previous = _lastChannelFilter;
    final changed = previous?.exclude != filter?.exclude ||
        !setEquals(previous?.channelIds, filter?.channelIds);
    _lastChannelFilter = filter;
    if (changed) _filterRevision++;
    final items = state.itemList.visibleItems(_partial ?? _items);
    emit(state.copyWith(items: items));
    if (changed &&
        items.isEmpty &&
        !_loading &&
        !_sourceReloadPending &&
        state.error == ItemListErrors.none &&
        _subscriptionList?.canAutomaticallyPage == true) {
      // This action starts with an additional page rather than page one.
      unawaited(loadItems(state.itemList.getMoreItems,
          appends: true, additionalGroupPages: _additionalGroupPages - 1));
    }
  }

  void _sourceChanged() {
    if (isClosed) return;
    final revision = ++_sourceRevision;
    _sourceReloadPending = true;
    _loadMoreTimer?.cancel();
    _items = [];
    _partial = null;
    _failedLoad = null;
    emit(state.copyWith(items: [], loading: true, error: ItemListErrors.none));
    unawaited(_reloadSource(revision));
  }

  Future<void> _reloadSource(int revision) async {
    await _loadComplete?.future;
    if (!isClosed && revision == _sourceRevision) {
      _sourceReloadPending = false;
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
    _loadMoreTimer?.cancel();
    if (!isClosed &&
        !_loading &&
        _failedLoad == null &&
        !_sourceReloadPending &&
        _subscriptionList?.isNamedGroup != true &&
        state.itemList.getHasMore()) {
      final position = metrics ??
          (scrollController.hasClients ? scrollController.position : null);
      if (position == null) return;
      if (position.maxScrollExtent * 0.9 < position.pixels) {
        _loadMoreTimer = Timer(const Duration(milliseconds: 500), getMoreItems);
      }
    }
  }

  Future<void> getMoreItems() async {
    if (!isClosed &&
        !_loading &&
        !_sourceReloadPending &&
        state.itemList.getHasMore()) {
      await loadItems(state.itemList.getMoreItems, appends: true);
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
    if (request != null) {
      await loadItems(request, appends: _failedLoadAppends);
    }
  }

  Future<void> loadItems(Future<List<T>> Function() refreshFunction,
      {bool appends = false,
      int additionalGroupPages = _additionalGroupPages}) async {
    if (isClosed || _loading || _sourceReloadPending) return;
    _loadMoreTimer?.cancel();
    _loading = true;
    _failedLoad = null;
    final completion = _loadComplete = Completer<void>();
    final revision = _sourceRevision;
    final filterRevision = _filterRevision;
    final list = state.itemList;
    final preview = list.pagePreview;
    var failedRequest = refreshFunction;
    var failedRequestAppends = appends;
    bool current() => !isClosed && revision == _sourceRevision;
    List<T> combined(List<T> rows) =>
        failedRequestAppends ? list.appendPage(_items, rows) : rows;
    void publish() {
      final rows = preview?.value;
      if (current() && rows != null) {
        // A first response during refresh covers only some sources. Keep the
        // accepted cards until the replacement page completes. An empty view
        // can still show its first matching uploads immediately.
        if (!failedRequestAppends &&
            list is SubscriptionVideoList &&
            list.visibleItems(_items).isNotEmpty) {
          return;
        }
        _partial = combined(rows);
        emit(state.copyWith(items: list.visibleItems(_partial!)));
      }
    }

    emit(state.copyWith(error: ItemListErrors.none, loading: true));
    preview?.addListener(publish);
    try {
      var pageItems = await refreshFunction();
      if (!current()) return;
      _partial = null;
      _items = combined(pageItems);
      bool hasNewMatches() {
        // If the user changed groups during this request, search for any rows
        // belonging to the new selection, including previously loaded pages.
        return list
            .visibleItems(
                filterRevision == _filterRevision ? pageItems : _items)
            .isNotEmpty;
      }

      for (var i = 0;
          i < additionalGroupPages &&
              _subscriptionList?.canAutomaticallyPage == true &&
              !hasNewMatches();
          i++) {
        // Successful pages stay retained, even if a later page fails.
        emit(state.copyWith(items: state.itemList.visibleItems(_items)));
        failedRequest = list.getMoreItems;
        failedRequestAppends = true;
        pageItems = await failedRequest();
        if (!current()) return;
        _partial = null;
        _items = combined(pageItems);
      }
      if (current()) {
        emit(state.copyWith(
            loading: false, items: state.itemList.visibleItems(_items)));
      }
    } catch (err) {
      late ItemListErrors error;
      if (err is NerdVpnAccessRequired && err.state == 'waiting') {
        error = ItemListErrors.nerdVpnApprovalPending;
      } else if (err is InvidiousServiceError &&
          (err.message == 'Invalid scope' ||
              err.errorCode == 'Invalid scope')) {
        error = ItemListErrors.invalidScope;
      } else if (state.itemList is PublicVideoFeedList ||
          state.itemList is SubscriptionVideoList) {
        error = _feedError(err);
      } else {
        error = ItemListErrors.couldNotFetchItems;
      }
      if (current()) {
        _failedLoad = failedRequest;
        _failedLoadAppends = failedRequestAppends;
        emit(state.copyWith(
            error: error, loading: false, items: list.visibleItems(_items)));
      }
    } finally {
      preview?.removeListener(publish);
      _partial = null;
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
