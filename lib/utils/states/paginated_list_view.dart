import 'dart:async';

import 'package:bloc/bloc.dart';
import 'package:freezed_annotation/freezed_annotation.dart';
import 'package:clipious/utils/models/paginated_list.dart';
import 'package:logging/logging.dart';

import 'pagination_scroll_controller.dart';

part 'paginated_list_view.freezed.dart';

class PaginatedListCubit<T> extends Cubit<PaginatedListViewController<T>> {
  final scrollController =
      PaginationScrollController(delay: const Duration(milliseconds: 250));
  final _log = Logger('PaginatedListCubit');
  bool _loading = false;
  int _sourceRevision = 0;
  bool _reloadPending = false;
  late List<T> _items;
  List<T>? _partial;
  Future<List<T>> Function()? _failedLoad;
  bool _failedLoadAppends = false;

  PaginatedListCubit(super.initialState) {
    _items = state.items;
    state.paginatedList.changes?.addListener(_visibilityChanged);
    state.paginatedList.sourceChanges?.addListener(_sourceChanged);
    onInit();
  }

  void _visibilityChanged() {
    if (!isClosed) {
      emit(state.copyWith(
          items: state.paginatedList.visibleItems(_partial ?? _items)));
    }
  }

  void _sourceChanged() {
    if (isClosed) return;
    _sourceRevision++;
    scrollController.cancelPage();
    _failedLoad = null;
    _items = [];
    _partial = null;
    emit(state.copyWith(items: [], loading: true, hasError: false));
    if (_loading) {
      _reloadPending = true;
    } else {
      unawaited(_loadItems(state.paginatedList.refresh));
    }
  }

  void onInit() {
    scrollController.addListener(getMore);
    getItems();
  }

  @override
  Future<void> close() {
    state.paginatedList.changes?.removeListener(_visibilityChanged);
    state.paginatedList.sourceChanges?.removeListener(_sourceChanged);
    _failedLoad = null;
    scrollController.dispose();
    return super.close();
  }

  Future<void> getItems() => _loadItems(state.paginatedList.getItems);

  Future<void> retry() async {
    final load = _failedLoad;
    if (load != null) await _loadItems(load, append: _failedLoadAppends);
  }

  Future<void> getMoreItems() async {
    if (!isClosed && state.paginatedList.getHasMore()) {
      await _loadItems(state.paginatedList.getMoreItems, append: true);
    }
  }

  void getMore() {
    final list = state.paginatedList;
    final enabled = !isClosed &&
        !_loading &&
        _failedLoad == null &&
        !(list is SubscriptionVideoList &&
            (list as SubscriptionVideoList).isNamedGroup) &&
        list.getHasMore();
    scrollController.schedulePage(enabled ? getMoreItems : null);
  }

  Future<void> _loadItems(Future<List<T>> Function() load,
      {bool append = false}) async {
    if (_loading || isClosed) return;
    _loading = true;
    scrollController.cancelPage();
    _failedLoad = null;
    final revision = _sourceRevision;
    bool current() => !isClosed && revision == _sourceRevision;
    final list = state.paginatedList;
    final preview = list.pagePreview;
    List<T> combined(List<T> rows) =>
        append ? list.appendPage(_items, rows) : rows;
    void publish() {
      final rows = preview?.value;
      if (current() && rows != null) {
        _partial = combined(rows);
        _visibilityChanged();
      }
    }

    emit(state.copyWith(loading: true, hasError: false));
    preview?.addListener(publish);
    try {
      final items = await load();
      if (current()) {
        _items = combined(items);
        emit(state.copyWith(loading: false, items: list.visibleItems(_items)));
      }
    } catch (error) {
      _log.warning('Unable to load items', error);
      if (current()) {
        _failedLoad = load;
        _failedLoadAppends = append;
        emit(state.copyWith(
            loading: false, hasError: true, items: list.visibleItems(_items)));
      }
    } finally {
      preview?.removeListener(publish);
      _partial = null;
      _loading = false;
      if (_reloadPending && !isClosed) {
        _reloadPending = false;
        unawaited(_loadItems(state.paginatedList.refresh));
      }
    }
  }
}

@freezed
sealed class PaginatedListViewController<T>
    with _$PaginatedListViewController<T> {
  const factory PaginatedListViewController(
      {required PaginatedList<T> paginatedList,
      @Default([]) List<T> items,
      @Default(false) bool hasError,
      @Default(false) bool loading}) = _PaginatedListViewController<T>;

  static PaginatedListViewController<V> init<V>(
      {required PaginatedList<V> paginatedList, List<V>? startItems}) {
    return PaginatedListViewController<V>(
        paginatedList: paginatedList, items: startItems ?? []);
  }
}
