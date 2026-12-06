import 'dart:async';

import 'package:clipious/content_filter/community_models.dart';
import 'package:clipious/utils/extensions/list_unique.dart';
import 'package:clipious/utils/models/item_with_continuation.dart';
import 'package:clipious/videos/models/video.dart';
import 'package:flutter/foundation.dart';
import '../../network/network_proxy.dart';
import '../../player/models/backend_playback.dart';
import '../../settings/models/db/server.dart';
import '../../settings/models/db/settings.dart';
import '../../settings/models/errors/no_server_selected.dart';
import '../../subscription_management/services/subscription_account.dart';
import '../../videos/models/db/progress.dart';
import '../../videos/models/watch_video_selection.dart';

import '../../globals.dart';

const _done = "NO_MORE_VIDEOS";

abstract class PaginatedList<T> {
  /// Reapply local visibility rules without refetching pages or losing cursors.
  Listenable? get changes => null;

  /// Retire displayed items and fetch from page one after the source changes.
  Listenable? get sourceChanges => null;

  List<T> visibleItems(List<T> items) => items;

  Future<List<T>> getItems();

  Future<List<T>> getMoreItems();

  Future<List<T>> refresh();

  bool hasRefresh();

  bool getHasMore();
}

/// Paginated video list that uses the continuation concept
class ContinuationList<T> extends PaginatedList<T> {
  String? continuation;
  Future<ItemtWithContinuation<T>> Function(String? continuation) serviceCall;

  ContinuationList(this.serviceCall);

  @override
  bool getHasMore() {
    return continuation != null;
  }

  @override
  Future<List<T>> getMoreItems() async {
    return getItems();
  }

  @override
  Future<List<T>> getItems() async {
    ItemtWithContinuation<T> videos = await serviceCall(continuation);

    continuation = videos.continuation;
    return videos.getItems();
  }

  @override
  bool hasRefresh() {
    return true;
  }

  @override
  Future<List<T>> refresh() async {
    final previous = continuation;
    continuation = null;
    try {
      return await getItems();
    } catch (_) {
      continuation = previous;
      rethrow;
    }
  }
}

/// Video list with one endpoint call, no pagination or continuation
class SingleEndpointList<T> extends PaginatedList<T> {
  Future<List<T>> Function() serviceCall;

  SingleEndpointList(this.serviceCall);

  @override
  bool getHasMore() {
    return false;
  }

  @override
  Future<List<T>> getMoreItems() async {
    return [];
  }

  @override
  Future<List<T>> getItems() async {
    return serviceCall();
  }

  @override
  Future<List<T>> refresh() async {
    return getItems();
  }

  @override
  bool hasRefresh() {
    return true;
  }
}

enum PublicVideoFeed { popular, trending }

class PublicVideoFeedList extends SingleEndpointList<Video> {
  final PublicVideoFeed feed;

  PublicVideoFeedList(this.feed)
      : super(feed == PublicVideoFeed.popular
            ? service.getPopular
            : service.getTrending);
}

/// List of videos with no service calls, just a plain list
/// sounds too simple to use this but it is to have a standard component to handle item lists
class FixedItemList<T> extends PaginatedList<T> {
  List<T> items;

  FixedItemList(this.items);

  @override
  bool getHasMore() {
    return false;
  }

  @override
  Future<List<T>> getMoreItems() async {
    return [];
  }

  @override
  Future<List<T>> getItems() async {
    return items;
  }

  @override
  Future<List<T>> refresh() async {
    return items;
  }

  @override
  bool hasRefresh() {
    return false;
  }
}

typedef SubscriptionChannelFilter = ({Set<String> channelIds, bool exclude});

class _SubscriptionFeedChanged extends StateError {
  _SubscriptionFeedChanged() : super('The subscription source changed.');
}

/// A page has one shared deadline, so a large on-device subscription list
/// cannot turn several individually bounded requests into a very long wait.
class _SubscriptionPageOperation {
  final Duration sourceTimeout;
  final _retired = Completer<void>();
  final _workExpired = Completer<void>();
  final _batchExpired = Completer<void>();
  late final Timer _workTimer;
  late final Timer _batchTimer;

  _SubscriptionPageOperation(this.sourceTimeout, Duration batchTimeout) {
    // Reserve part of the page budget for the final account validation, even
    // when a stalled channel has used the entire request budget.
    final fraction = batchTimeout ~/ 10;
    final reserve = fraction < const Duration(seconds: 1)
        ? fraction
        : const Duration(seconds: 1);
    _workTimer = Timer(batchTimeout - reserve, _workExpired.complete);
    _batchTimer = Timer(batchTimeout, _batchExpired.complete);
  }

  bool get retired => _retired.isCompleted;
  bool get workExpired => _workExpired.isCompleted;

  void retire() {
    if (!retired) _retired.complete();
  }

  Future<T> run<T>(Future<T> Function() work,
      {bool finalCheck = false, VoidCallback? onSourceTimeout}) async {
    final deadline = finalCheck ? _batchExpired : _workExpired;
    if (retired) throw _SubscriptionFeedChanged();
    if (deadline.isCompleted) {
      throw TimeoutException('Subscription page expired.');
    }
    final sourceExpired = Completer<void>();
    final timer = Timer(sourceTimeout, () {
      onSourceTimeout?.call();
      sourceExpired.complete();
    });
    try {
      return await Future.any<T>([
        Future.sync(work),
        _retired.future.then<T>((_) => throw _SubscriptionFeedChanged()),
        deadline.future.then<T>(
            (_) => throw TimeoutException('Subscription page expired.')),
        sourceExpired.future.then<T>(
            (_) => throw TimeoutException('Subscription source expired.')),
      ]);
    } finally {
      timer.cancel();
    }
  }

  void close() {
    retire();
    _workTimer.cancel();
    _batchTimer.cancel();
  }
}

/// The account feed and on-device subscriptions share the same page cursors.
class SubscriptionVideoList extends PaginatedList<Video> {
  final ValueListenable<SubscriptionChannelFilter?>? channelFilter;
  final Duration sourceTimeout;
  final Duration batchTimeout;
  static const _maximumConcurrentChannels = 4;
  final maxResults = 50;
  int page = 1;
  bool hasMoreOnline = true;
  bool _retryOnlinePage = false;
  bool _lastLoadHadPartialFailure = false;
  Set<String> _seenVideoIds = {};
  final _artworkAccounts = Expando<WatchVideoAccount>();
  Map<String, String?> continuations = {};
  List<String> _deferredChannels = [];

  SubscriptionVideoList({
    this.channelFilter,
    this.sourceTimeout = const Duration(seconds: 22),
    this.batchTimeout = const Duration(seconds: 30),
  });

  /// Public uploads can play on another instance but their artwork came from
  /// the account feed. Local follows retain the default artwork route.
  WatchVideoAccount? artworkAccount(Video video) => _artworkAccounts[video];

  /// An automatic search through hidden pages may advance healthy sources,
  /// but should never repeatedly retry a partial failure or an empty group.
  bool get canAutomaticallyPage {
    final filter = channelFilter?.value;
    return filter != null &&
        (filter.exclude || filter.channelIds.isNotEmpty) &&
        !_lastLoadHadPartialFailure &&
        getHasMore();
  }

  @override
  late final Listenable changes =
      Listenable.merge([playbackHistoryRevision, channelFilter]);

  @override
  Listenable get sourceChanges => SubscriptionAccount.revision;

  static String? _channelId(Video video) {
    final authorId = video.authorId;
    return authorId != null && authorId.isNotEmpty
        ? authorId
        : channelIdFromAuthorUrl(video.authorUrl);
  }

  @override
  List<Video> visibleItems(List<Video> items) {
    final filter = channelFilter?.value;
    final hideWatched =
        db.getSettings(hideWatchedSubscriptionsSettingName)?.value == 'true';
    if (filter == null && !hideWatched) return items;

    // Keep the unfiltered results in ItemListCubit. Hidden items still count
    // toward the source's page size and can reappear when a chip changes.
    return items.where((video) {
      if (filter != null &&
          filter.channelIds.contains(_channelId(video)) == filter.exclude) {
        return false;
      }
      return !hideWatched || !service.isVideoWatched(video.videoId);
    }).toList();
  }

  @override
  Future<List<Video>> getItems() async {
    _lastLoadHadPartialFailure = true;
    final database = db;
    final profileId = database.profileId;
    final owner = database.forProfile(profileId);
    final api = service;
    final session = api.sessionRevision;
    final revision = SubscriptionAccount.revision.value;
    final proxyRevision = NetworkProxy.instance.revision;
    bool current() =>
        identical(db, database) &&
        database.profileId == profileId &&
        identical(service, api) &&
        session == api.sessionRevision &&
        revision == SubscriptionAccount.revision.value &&
        !NetworkProxy.instance.isChanging &&
        proxyRevision == NetworkProxy.instance.revision;
    final operation = _SubscriptionPageOperation(sourceTimeout, batchTimeout);
    Future<void> retireForProxy() async => operation.retire();
    SubscriptionAccount.revision.addListener(operation.retire);
    NetworkProxy.instance.addBeforeApply(retireForProxy);

    Future<void> check(Server requested) async {
      if (!current()) throw _SubscriptionFeedChanged();
      final latest = await SubscriptionAccount.resolve(owner);
      if (!current() ||
          latest == null ||
          !BackendPlayback(requested).matchesConnection(latest)) {
        throw _SubscriptionFeedChanged();
      }
    }

    try {
      final account =
          await operation.run(() => SubscriptionAccount.resolve(owner));
      if (!current()) throw _SubscriptionFeedChanged();
      var admittedAccount = account;
      if (account != null) await operation.run(() => check(account));
      Server? playback;
      try {
        playback = await operation.run(owner.getCurrentlySelectedServer);
      } on NoServerSelected {
        // An empty profile has no instance to fetch channel uploads from.
      }
      final offlineSubs = await operation.run(owner.getOfflineSubscriptions);
      if (!current()) throw _SubscriptionFeedChanged();
      var nextHasMoreOnline = account != null && hasMoreOnline;
      Object? remoteError;
      StackTrace? remoteStack;
      final accountVideos = <Video>[];

      Future<void> loadAccount() async {
        if (!nextHasMoreOnline) return;
        var active = true;
        try {
          final feed = await operation.run(
              () => api.getUserFeed(
                  page: page,
                  maxResults: maxResults,
                  serverOverride: account,
                  beforeRequest: (requested) async {
                    void checkActive() {
                      if (!active ||
                          operation.retired ||
                          operation.workExpired) {
                        throw _SubscriptionFeedChanged();
                      }
                    }

                    checkActive();
                    await check(requested);
                    checkActive();
                    admittedAccount = requested;
                  }),
              onSourceTimeout: () => active = false);
          accountVideos.addAll(feed.notifications ?? []);
          accountVideos.addAll(feed.videos ?? []);
          nextHasMoreOnline =
              (feed.receivedCount ?? accountVideos.length) >= maxResults;
        } on _SubscriptionFeedChanged {
          operation.retire();
          rethrow;
        } catch (error, stack) {
          remoteError = error;
          remoteStack = stack;
        } finally {
          active = false;
        }
      }

      final offlineIds = <String>{
        if (playback != null)
          for (final sub in offlineSubs) sub.channelId,
      };
      final nextContinuations = {
        for (final id in offlineIds) id: continuations[id],
      };
      // Prioritize channels not dispatched by the last bounded page so a
      // permanently slow first group cannot starve the rest of the list.
      final filter = channelFilter?.value;
      final preferred = filter == null || filter.exclude
          ? const <String>{}
          : filter.channelIds;
      final queued = {
        ..._deferredChannels
            .where((id) => offlineIds.contains(id) && preferred.contains(id)),
        ..._deferredChannels.where(offlineIds.contains),
        ...offlineIds.where(preferred.contains),
        ...offlineIds,
      }.where((id) => continuations[id] != _done).toList();
      final localUploads = <String, List<Video>>{};
      Object? channelError;
      StackTrace? channelStack;
      var nextChannel = 0;

      Future<void> loadLocalChannels() async {
        while (!operation.workExpired && nextChannel < queued.length) {
          if (!current() || operation.retired) {
            operation.retire();
            throw _SubscriptionFeedChanged();
          }
          final id = queued[nextChannel++];
          try {
            final response = await operation.run(() => api.getChannelVideos(
                id, continuations[id],
                serverOverride: playback));
            nextContinuations[id] = response.continuation ?? _done;
            localUploads[id] = [
              for (final video in response.videos)
                _channelId(video) == null
                    ? video.copyWith(authorId: id)
                    : video,
            ];
          } on _SubscriptionFeedChanged {
            operation.retire();
            rethrow;
          } catch (error, stack) {
            channelError ??= error;
            channelStack ??= stack;
            // The failed source retains its next cursor. Do not reuse a
            // timed-out worker slot during this page: the underlying I/O may
            // still be in flight, and queued channels can be tried next time.
            if (error is TimeoutException) return;
          }
        }
      }

      await Future.wait([
        loadAccount(),
        for (var i = 0;
            i < queued.length && i < _maximumConcurrentChannels;
            i++)
          loadLocalChannels(),
      ]);
      final videos = [
        ...accountVideos,
        for (final id in offlineIds) ...?localUploads[id],
      ].unique((element) => element.videoId);
      videos.sort((a, b) => (b.published ?? 0).compareTo(a.published ?? 0));

      if (admittedAccount case final admitted?) {
        await operation.run(() => check(admitted), finalCheck: true);
      }
      if (!current() || operation.retired) throw _SubscriptionFeedChanged();
      if (admittedAccount case final admitted?) {
        final source = WatchVideoAccount.fromServer(admitted);
        for (final video in accountVideos) {
          _artworkAccounts[video] = source;
        }
      }
      final deferred = queued.skip(nextChannel).toList();
      final partialFailure =
          remoteError != null || channelError != null || deferred.isNotEmpty;
      // A failed page is retried without advancing any cursors when it
      // produced no usable rows. Retain successful account or local rows
      // instead of discarding them because a different source failed.
      _deferredChannels = deferred;
      if (partialFailure && videos.isEmpty) {
        if (remoteError != null) {
          Error.throwWithStackTrace(remoteError!, remoteStack!);
        }
        if (channelError != null) {
          Error.throwWithStackTrace(channelError!, channelStack!);
        }
        throw TimeoutException('Subscription channels were deferred.');
      }

      hasMoreOnline = nextHasMoreOnline;
      _retryOnlinePage = remoteError != null;
      continuations = nextContinuations;
      _lastLoadHadPartialFailure = partialFailure;
      return videos.where((video) => _seenVideoIds.add(video.videoId)).toList();
    } finally {
      SubscriptionAccount.revision.removeListener(operation.retire);
      NetworkProxy.instance.removeBeforeApply(retireForProxy);
      operation.close();
    }
  }

  @override
  Future<List<Video>> getMoreItems() async {
    if (!getHasMore()) return [];
    final previousPage = page;
    if (hasMoreOnline && !_retryOnlinePage) {
      page = page + 1;
    }
    try {
      return await getItems();
    } catch (_) {
      page = previousPage;
      rethrow;
    }
  }

  @override
  Future<List<Video>> refresh() async {
    final previousPage = page;
    final previousHasMoreOnline = hasMoreOnline;
    final previousRetryOnlinePage = _retryOnlinePage;
    final previousSeenVideoIds = _seenVideoIds;
    final previousContinuations = continuations;
    page = 1;
    hasMoreOnline = true;
    _retryOnlinePage = false;
    _seenVideoIds = {};
    continuations = {};
    // Scheduling priority is not a cursor. Keep it across failed refreshes so
    // retry can reach channels deferred behind permanently stalled requests.
    try {
      return await getItems();
    } catch (_) {
      page = previousPage;
      hasMoreOnline = previousHasMoreOnline;
      _retryOnlinePage = previousRetryOnlinePage;
      _seenVideoIds = previousSeenVideoIds;
      continuations = previousContinuations;
      rethrow;
    }
  }

  @override
  bool getHasMore() {
    return hasMoreOnline || continuations.values.any((v) => v != _done);
  }

  @override
  bool hasRefresh() {
    return true;
  }
}

class PageBasedPaginatedList<T> extends PaginatedList<T> {
  final int maxResults;
  int page = 1;
  bool hasMore = true;
  final Future<List<T>> Function(int page, int maxResults) getItemsFunc;

  PageBasedPaginatedList(
      {required this.maxResults, required this.getItemsFunc});

  @override
  bool getHasMore() {
    return hasMore;
  }

  @override
  Future<List<T>> getItems() async {
    var list = await getItemsFunc(page, maxResults);
    hasMore = list.length == maxResults;
    return list;
  }

  @override
  Future<List<T>> getMoreItems() async {
    try {
      page++;
      return await getItems();
    } catch (err) {
      page--;
      rethrow;
    }
  }

  @override
  bool hasRefresh() {
    return true;
  }

  @override
  Future<List<T>> refresh() async {
    final items = <T>[];
    var refreshedPage = 1;
    var refreshedHasMore = true;
    // Some endpoints (including search) have a fixed page size. Reload each
    // visible page rather than assuming they honor a larger result limit.
    while (true) {
      final next = await getItemsFunc(refreshedPage, maxResults);
      items.addAll(next);
      refreshedHasMore = next.length == maxResults;
      if (!refreshedHasMore || refreshedPage >= page) break;
      refreshedPage++;
    }
    // Preserve the old cursor if any of the requests fail.
    page = refreshedPage;
    hasMore = refreshedHasMore;
    return items;
  }
}
