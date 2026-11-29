import 'dart:async';
import 'package:clipious/network/nerdvpn_access.dart';
import 'package:clipious/settings/models/errors/invidious_service_error.dart';
import 'package:clipious/videos/models/video.dart';

import 'package:clipious/utils/models/paginated_list.dart';
import 'package:clipious/utils/states/item_list.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

class _Pages extends PaginatedList<int> {
  int moreCalls = 0;
  Future<List<int>> Function() initial = () async => [1];
  Future<List<int>> Function() more = () async => [2];

  @override
  Future<List<int>> getItems() => initial();

  @override
  Future<List<int>> getMoreItems() {
    moreCalls++;
    return more();
  }

  @override
  bool getHasMore() => true;

  @override
  bool hasRefresh() => true;

  @override
  Future<List<int>> refresh() => initial();
}

Future<ItemListCubit<int>> _loaded(_Pages pages) async {
  final cubit = ItemListCubit<int>(ItemListState(itemList: pages));
  await cubit.stream.firstWhere((state) => !state.loading);
  return cubit;
}

class _VisibilityNotifier extends ValueNotifier<bool> {
  _VisibilityNotifier() : super(false);

  bool get isObserved => hasListeners;
}

class _FilteredPages extends _Pages {
  @override
  final _VisibilityNotifier changes = _VisibilityNotifier();

  @override
  List<int> visibleItems(List<int> items) =>
      changes.value ? items.where((item) => item.isEven).toList() : items;
}

void main() {
  test('public feed status separates disabled, denied, limited and bad data',
      () async {
    final cases = <(Object, ItemListErrors)>[
      (
        InvidiousServiceError('disabled',
            statusCode: 403,
            errorCode: 'Administrator has disabled this endpoint.'),
        ItemListErrors.feedDisabled
      ),
      (
        InvidiousServiceError('forbidden', statusCode: 403),
        ItemListErrors.feedAccessDenied
      ),
      (
        InvidiousServiceError('sign in', statusCode: 401),
        ItemListErrors.feedAccessDenied
      ),
      (
        InvidiousServiceError('wait', statusCode: 429),
        ItemListErrors.feedRateLimited
      ),
      (
        const NerdVpnAccessRequired('waiting'),
        ItemListErrors.nerdVpnApprovalPending
      ),
      (
        InvidiousServiceError('bad data', statusCode: 200),
        ItemListErrors.feedInvalid
      ),
      (
        InvidiousServiceError('busy', statusCode: 503),
        ItemListErrors.couldNotFetchItems
      ),
    ];
    for (final (error, expected) in cases) {
      final feed = PublicVideoFeedList(PublicVideoFeed.popular)
        ..serviceCall = () async => throw error;
      final cubit = ItemListCubit<Video>(ItemListState(itemList: feed));
      final result = await cubit.stream.firstWhere((state) => !state.loading);
      expect(result.error, expected);
      await cubit.close();
    }
  });

  test('pending approval is retained until a successful explicit retry',
      () async {
    final pages = _Pages()
      ..initial = () async => throw const NerdVpnAccessRequired('waiting');
    final cubit = await _loaded(pages);
    addTearDown(cubit.close);
    expect(cubit.state.error, ItemListErrors.nerdVpnApprovalPending);
    pages.initial = () async => [1];
    await cubit.retryItems();
    expect(cubit.state.error, ItemListErrors.none);
    expect(cubit.state.items, [1]);
  });

  test('unavailable API access is not confused with pending approval',
      () async {
    final pages = _Pages()
      ..initial = () async => throw const NerdVpnAccessRequired('unavailable');
    final cubit = await _loaded(pages);
    addTearDown(cubit.close);
    expect(cubit.state.error, ItemListErrors.couldNotFetchItems);
  });

  test('visibility changes during pagination preserve the unfiltered pages',
      () async {
    final next = Completer<List<int>>();
    final pages = _FilteredPages()..more = () => next.future;
    final cubit = await _loaded(pages);
    final loading = cubit.getMoreItems();
    pages.changes.value = true;
    expect(cubit.state.items, isEmpty);
    next.complete([2, 3]);
    await loading;
    expect(cubit.state.items, [2]);
    pages.changes.value = false;
    expect(cubit.state.items, [1, 2, 3]);
    await cubit.close();
    expect(pages.changes.isObserved, isFalse);
    pages.changes.dispose();
  });

  test('load-more future waits and overlapping requests load one page',
      () async {
    final next = Completer<List<int>>();
    final pages = _Pages()..more = () => next.future;
    final cubit = await _loaded(pages);
    addTearDown(cubit.close);

    var completed = false;
    final loading = cubit.getMoreItems().then((_) => completed = true);
    await cubit.getMoreItems();
    expect(pages.moreCalls, 1);
    expect(completed, isFalse);
    next.complete([2]);
    await loading;
    expect(cubit.state.items, [1, 2]);
    expect(cubit.state.loading, isFalse);
  });

  test('failed next page preserves loaded rows and can be retried', () async {
    final pages = _Pages()..more = () async => throw StateError('offline');
    final cubit = await _loaded(pages);
    addTearDown(cubit.close);

    await cubit.getMoreItems();
    expect(cubit.state.items, [1]);
    expect(cubit.state.error, ItemListErrors.couldNotFetchItems);
    expect(cubit.state.loading, isFalse);
    pages.more = () async => [2];
    await cubit.retryItems();
    expect(cubit.state.items, [1, 2]);
    expect(cubit.state.error, ItemListErrors.none);
  });

  test('initial-load retry does not advance to the next page', () async {
    final pages = _Pages()..initial = () async => throw StateError('offline');
    final cubit = await _loaded(pages);
    addTearDown(cubit.close);
    pages.initial = () async => [3];
    await cubit.retryItems();
    expect(cubit.state.items, [3]);
    expect(cubit.state.error, ItemListErrors.none);
    expect(pages.moreCalls, 0);
  });

  test('failed refresh retries replacement without appending old pages',
      () async {
    final pages = _Pages();
    final cubit = await _loaded(pages);
    addTearDown(cubit.close);
    await cubit.getMoreItems();
    pages.initial = () async => throw StateError('offline');
    await cubit.refreshItems();
    expect(cubit.state.items, [1, 2]);
    pages.initial = () async => [4];
    await cubit.retryItems();
    expect(cubit.state.items, [4]);
    expect(cubit.state.error, ItemListErrors.none);
    expect(pages.moreCalls, 1);
  });

  test('closing a pending initial load ignores a late failure', () async {
    final first = Completer<List<int>>();
    final pages = _Pages()..initial = () => first.future;
    final cubit = ItemListCubit<int>(ItemListState(itemList: pages));
    await cubit.close();
    first.completeError(StateError('offline'));
    await Future<void>.delayed(Duration.zero);
    await cubit.getMoreItems();
    expect(pages.moreCalls, 0);
  });

  test('explicit refresh waits for a pending page and replaces stale rows',
      () async {
    final next = Completer<List<int>>();
    final pages = _Pages()..more = () => next.future;
    final cubit = await _loaded(pages);
    addTearDown(cubit.close);
    final loading = cubit.getMoreItems();
    pages.initial = () async => [3];
    final refresh = cubit.refreshItems();
    next.complete([2]);
    await loading;
    await refresh;
    expect(cubit.state.items, [3]);
  });

  testWidgets('scroll debounce belongs to each mounted list', (tester) async {
    final firstPages = _Pages();
    final secondPages = _Pages();
    final first = await _loaded(firstPages);
    final second = await _loaded(secondPages);
    await tester.pumpWidget(MaterialApp(
      home: Row(
        children: [
          for (final cubit in [first, second])
            Expanded(
              child: ListView.builder(
                controller: cubit.scrollController,
                itemExtent: 100,
                itemCount: 30,
                itemBuilder: (_, index) => Text('$index'),
              ),
            ),
        ],
      ),
    ));
    for (final cubit in [first, second]) {
      cubit.scrollController.jumpTo(
        cubit.scrollController.position.maxScrollExtent,
      );
    }
    await tester.pump(const Duration(milliseconds: 501));
    expect(firstPages.moreCalls, 1);
    expect(secondPages.moreCalls, 1);
    await tester.pumpWidget(const SizedBox.shrink());
    await first.close();
    await second.close();
  });

  testWidgets('closing cancels a pending scroll request', (tester) async {
    final pages = _Pages();
    final cubit = await _loaded(pages);
    await tester.pumpWidget(MaterialApp(
      home: ListView.builder(
        controller: cubit.scrollController,
        itemExtent: 100,
        itemCount: 30,
        itemBuilder: (_, index) => Text('$index'),
      ),
    ));
    cubit.scrollController
        .jumpTo(cubit.scrollController.position.maxScrollExtent);
    await tester.pumpWidget(const SizedBox.shrink());
    await cubit.close();
    await tester.pump(const Duration(milliseconds: 501));
    expect(pages.moreCalls, 0);
    expect(tester.takeException(), isNull);
  });
}
