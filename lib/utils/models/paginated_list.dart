import 'dart:async';

import 'package:clipious/channels/models/channel.dart';
import 'package:clipious/content_filter/community_models.dart';
import 'package:clipious/playlists/models/playlist.dart';
import 'package:clipious/utils/models/item_with_continuation.dart';
import 'package:clipious/videos/models/video.dart';
import 'package:flutter/foundation.dart';
import '../../network/nerdvpn_access.dart';
import '../../recommendations/subscription_revision.dart';
import '../../network/network_proxy.dart';
import '../../notifications/models/db/subscription_notifications.dart';
import '../../player/models/backend_playback.dart';
import '../../settings/models/db/server.dart';
import '../../settings/models/db/settings.dart';
import '../../settings/models/errors/invidious_service_error.dart';
import '../../settings/models/errors/no_server_selected.dart';
import '../../subscription_management/services/subscription_account.dart';
import '../../subscription_management/services/account_feed_fallback.dart';
import '../../videos/models/db/progress.dart';
import '../../videos/models/watch_video_selection.dart';

import '../../globals.dart';

const _done = "NO_MORE_VIDEOS";

typedef EndPaging = ({bool Function() canLoad, Listenable visibility});

abstract class PaginatedList<T> {
  EndPaging? get endPaging => null;

  /// Reapply local visibility rules without refetching pages or losing cursors.
  Listenable? get changes => null;

  /// Retire displayed items and fetch from page one after the source changes.
  Listenable? get sourceChanges => null;

  List<T> visibleItems(List<T> items) => items;

  /// Fresh page rows available before every source has settled.
  ValueListenable<List<T>?>? get pagePreview => null;

  List<T> appendPage(List<T> previous, List<T> page) => [...previous, ...page];

  Future<List<T>> getItems();

  Future<List<T>> getMoreItems();

  Future<List<T>> refresh();

  bool hasRefresh();

  bool getHasMore();
}

/// Paginated video list that uses the continuation concept
class ContinuationList<T> extends PaginatedList<T> {
  String? continuation;
  Set<String> _requested = {};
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
    final cursor = continuation;
    final videos = await serviceCall(cursor);
    if (cursor != null) _requested.add(cursor);
    final next = videos.continuation;
    continuation =
        next == null || next.trim().isEmpty || _requested.contains(next)
            ? null
            : next;
    return videos.getItems();
  }

  @override
  bool hasRefresh() {
    return true;
  }

  @override
  Future<List<T>> refresh() async {
    final previous = continuation;
    final previousRequests = _requested;
    continuation = null;
    _requested = {};
    try {
      return await getItems();
    } catch (_) {
      continuation = previous;
      _requested = previousRequests;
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
            ? () => service.getPopular(enrichResults: false)
            : () => service.getTrending(enrichResults: false));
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
  final Set<String>? namedGroupChannelIds;
  Set<String>? _groupAccountMembers;
  Set<String> _groupLocalMembers = {};
  Set<String> _failedLocal = {};
  Set<String> _failedFollowed = {};
  Set<String> _stalled = {};
  Map<(bool, String), Set<String>> _requestedCursors = {};
  Map<(bool, String), Set<String>> _groupChannelSeen = {};
  Set<String> _accountSeen = {};
  bool groupAccountFailed = false;

  bool groupHadHiddenVideos = false;

  bool get isNamedGroup => namedGroupChannelIds != null;
  bool get _membersFailed =>
      _failedLocal.isNotEmpty || _failedFollowed.isNotEmpty;
  bool get hasGroupFailures => groupAccountFailed || _membersFailed;

  // A channel followed locally and on another server still counts once.
  static int _channelCount(Set<String> a, Set<String> b) {
    if (a.length > b.length) return _channelCount(b, a);
    var count = b.length;
    for (final id in a) {
      if (!b.contains(id)) count++;
    }
    return count;
  }

  int get groupFailedChannelCount =>
      _channelCount(_failedLocal, _failedFollowed);
  int get groupStalledChannelCount => _stalled.length;
  int? get groupEligibleChannelCount => _groupAccountMembers == null
      ? null
      : _channelCount(_groupLocalMembers, _groupAccountMembers!);
  bool get groupFallbackPending =>
      isNamedGroup &&
      !hasMoreOnline &&
      (_groupAccountMembers == null ||
          _groupAccountMembers!
              .any((id) => _accountChannelCursors[id] != _done));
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
  Map<String, String?> _accountChannelCursors = {};
  List<String> _fallbackOrder = [];
  final bool Function()? isCurrent;
  final bool Function()? _isVisible;
  final SubscriptionVideoList? _seed;
  final _preview = ValueNotifier<List<Video>?>(null);
  SubscriptionVideoList? _warmWorker;
  Future<List<Video>>? _warmRequest;
  DateTime? _warmCompleted;
  bool _initialPageRead = false;
  bool Function() _pageCurrent = () => true;
  List<_SubscriptionReadMarkers> _markers = [];

  SubscriptionVideoList({
    this.channelFilter,
    Set<String>? namedGroupChannelIds,
    bool Function()? isVisible,
    this.isCurrent,
    this.sourceTimeout = const Duration(seconds: 22),
    this.batchTimeout = const Duration(seconds: 30),
  })  : namedGroupChannelIds = namedGroupChannelIds == null
            ? null
            : Set.unmodifiable(namedGroupChannelIds),
        _seed = null,
        _isVisible = isVisible;

  SubscriptionVideoList._consumer(
      SubscriptionVideoList seed, this._isVisible, this.channelFilter)
      : namedGroupChannelIds = seed.namedGroupChannelIds,
        _seed = seed,
        isCurrent = seed.isCurrent,
        sourceTimeout = seed.sourceTimeout,
        batchTimeout = seed.batchTimeout;

  SubscriptionVideoList fork(
          {bool Function()? isVisible,
          ValueListenable<SubscriptionChannelFilter?>? channelFilter}) =>
      isNamedGroup
          ? SubscriptionVideoList(
              namedGroupChannelIds: namedGroupChannelIds,
              isCurrent: isCurrent,
              isVisible: isVisible,
              sourceTimeout: sourceTimeout,
              batchTimeout: batchTimeout)
          : SubscriptionVideoList._consumer(
              _seed ?? this, isVisible, channelFilter ?? this.channelFilter);

  Future<void> prewarm() async => await (_seed ?? this)._prepareFirstPage();

  Future<List<Video>> _prepareFirstPage() {
    final completed = _warmCompleted;
    final pending = _warmRequest;
    final worker = _warmWorker;
    if (pending != null &&
        worker != null &&
        worker._pageCurrent() &&
        (completed == null ||
            DateTime.now().difference(completed) <
                const Duration(minutes: 2))) {
      return pending;
    }
    // Retain only scheduling order after failure so a retry can reach healthy
    // channels that were deferred. Completed pages expire independently.
    final loader = _warmWorker =
        completed == null && worker != null && worker._pageCurrent()
            ? worker
            : SubscriptionVideoList(
                sourceTimeout: sourceTimeout,
                batchTimeout: batchTimeout,
                isCurrent: isCurrent);
    _warmCompleted = null;
    return _warmRequest = loader._loadPage(deferRead: true).then((rows) {
      if (identical(_warmWorker, loader)) _warmCompleted = DateTime.now();
      return rows;
    }, onError: (Object error, StackTrace trace) {
      if (identical(_warmWorker, loader)) _warmRequest = null;
      Error.throwWithStackTrace(error, trace);
    });
  }

  @override
  ValueListenable<List<Video>?> get pagePreview => _preview;

  @override
  List<Video> appendPage(List<Video> previous, List<Video> page) =>
      isNamedGroup ? [...previous, ...page] : _sorted([...previous, ...page]);

  static List<Video> _sorted(List<Video> videos) {
    mergeSort(videos,
        compare: (a, b) => (b.published ?? 0).compareTo(a.published ?? 0));
    return videos;
  }

  // A load may have finished while foreground checks hid the accepted rows.
  // Reapply filters when the same view becomes visible again.
  late final _visibilityRevision = ValueNotifier<int>(0);

  Future<void> becameVisible() {
    _visibilityRevision.value++;
    return acknowledgeVisible();
  }

  Future<void> acknowledgeVisible() async {
    bool visible() {
      try {
        return (_isVisible?.call() ?? true) &&
            (isCurrent?.call() ?? true) &&
            _pageCurrent();
      } catch (_) {
        // The owner can close its database while an optional receipt is queued.
        return false;
      }
    }

    for (final markers in List.of(_markers)) {
      if (!visible()) return;
      await markers.acknowledge(visible);
      if (markers.pending.isEmpty) _markers.remove(markers);
    }
  }

  Future<List<Video>> _consumeFirstPage(SubscriptionVideoList seed) async {
    final result = seed._prepareFirstPage();
    final worker = seed._warmWorker!;
    void check() {
      if (!(isCurrent?.call() ?? true) || !worker._pageCurrent()) {
        throw _SubscriptionFeedChanged();
      }
    }

    void copyArtwork(List<Video> videos) {
      for (final video in videos) {
        final account = worker.artworkAccount(video);
        if (account != null) _artworkAccounts[video] = account;
      }
    }

    void publish() {
      final partial = worker._preview.value;
      if (partial != null &&
          (isCurrent?.call() ?? true) &&
          worker._pageCurrent()) {
        _pageCurrent = worker._pageCurrent;
        copyArtwork(partial);
        _preview.value = partial;
      }
    }

    worker._preview.addListener(publish);
    try {
      publish();
      final rows = await result;
      check();
      page = worker.page;
      hasMoreOnline = worker.hasMoreOnline;
      _retryOnlinePage = worker._retryOnlinePage;
      _lastLoadHadPartialFailure = worker._lastLoadHadPartialFailure;
      _seenVideoIds = Set.of(worker._seenVideoIds);
      _accountSeen = Set.of(worker._accountSeen);
      continuations = Map.of(worker.continuations);
      _deferredChannels = List.of(worker._deferredChannels);
      _accountChannelCursors = Map.of(worker._accountChannelCursors);
      _fallbackOrder = List.of(worker._fallbackOrder);
      _markers = List.of(worker._markers);
      copyArtwork(rows);
      _initialPageRead = true;
      _pageCurrent = worker._pageCurrent;
      unawaited(acknowledgeVisible());
      return rows;
    } finally {
      worker._preview.removeListener(publish);
      _preview.value = null;
    }
  }

  /// Public uploads can play on another instance but their artwork came from
  /// the account feed. Local follows retain the default artwork route.
  WatchVideoAccount? artworkAccount(Video video) => _artworkAccounts[video];

  /// An automatic search through hidden pages may advance healthy sources,
  /// but should never repeatedly retry a partial failure or an empty group.
  bool get canAutomaticallyPage {
    final filter = channelFilter?.value;
    return !isNamedGroup &&
        filter != null &&
        (filter.exclude || filter.channelIds.isNotEmpty) &&
        !_lastLoadHadPartialFailure &&
        getHasMore();
  }

  @override
  late final Listenable changes = Listenable.merge(
      [playbackHistoryRevision.entries, channelFilter, _visibilityRevision]);

  @override
  late final Listenable sourceChanges = isNamedGroup
      ? Listenable.merge(
          [SubscriptionAccount.revision, recommendationSubscriptionRevision])
      : SubscriptionAccount.revision;

  static String? _channelId(Video video) {
    final authorId = video.authorId;
    return authorId != null && authorId.isNotEmpty
        ? authorId
        : channelIdFromAuthorUrl(video.authorUrl);
  }

  @override
  List<Video> visibleItems(List<Video> items) {
    if (!(isCurrent?.call() ?? true) || !_pageCurrent()) return [];
    final filter = channelFilter?.value;
    final hideWatched =
        db.getSettings(hideWatchedSubscriptionsSettingName)?.value == 'true';
    if (isNamedGroup) {
      groupHadHiddenVideos = hideWatched &&
          items.any((video) =>
              namedGroupChannelIds!.contains(_channelId(video)) &&
              service.isVideoWatched(video.videoId));
    }
    if (filter == null && !isNamedGroup && !hideWatched) return items;

    // Keep the unfiltered results in ItemListCubit. Hidden items still count
    // toward the source's page size and can reappear when a chip changes.
    return items.where((video) {
      if (isNamedGroup && !namedGroupChannelIds!.contains(_channelId(video))) {
        return false;
      }
      if (filter != null &&
          filter.channelIds.contains(_channelId(video)) == filter.exclude) {
        return false;
      }
      return !hideWatched || !service.isVideoWatched(video.videoId);
    }).toList();
  }

  @override
  Future<List<Video>> getItems() async {
    final seed =
        isNamedGroup ? null : _seed ?? (_warmRequest == null ? null : this);
    if (!_initialPageRead && seed != null) return _consumeFirstPage(seed);
    return _loadPage();
  }

  Future<List<Video>> _loadPage({bool deferRead = false}) async {
    _lastLoadHadPartialFailure = true;
    final database = db;
    final profileId = database.profileId;
    final owner = database.forProfile(profileId);
    final api = service;
    final session = api.sessionRevision;
    final revision = SubscriptionAccount.revision.value;
    final membershipRevision = recommendationSubscriptionRevision.value;
    final proxyRevision = NetworkProxy.instance.revision;
    bool current() =>
        (isCurrent?.call() ?? true) &&
        identical(db, database) &&
        database.profileId == profileId &&
        identical(service, api) &&
        session == api.sessionRevision &&
        revision == SubscriptionAccount.revision.value &&
        (!isNamedGroup ||
            membershipRevision == recommendationSubscriptionRevision.value) &&
        !NetworkProxy.instance.isChanging &&
        proxyRevision == NetworkProxy.instance.revision;
    final operation = _SubscriptionPageOperation(sourceTimeout, batchTimeout);
    final readStartedAt = DateTime.now().millisecondsSinceEpoch;
    Future<void> retireForProxy() async => operation.retire();
    SubscriptionAccount.revision.addListener(operation.retire);
    if (isNamedGroup) {
      recommendationSubscriptionRevision.addListener(operation.retire);
    }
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
      final subscriptionRoute =
          account == null ? null : BackendPlayback(account);
      final playbackRoute = playback == null ? null : BackendPlayback(playback);
      bool stillSaved(BackendPlayback? route, {bool selected = false}) {
        if (route == null) return true;
        final saved = owner.getAccount(route.preferredServer.accountId);
        return saved != null &&
            (!selected || saved.inUse) &&
            route.preferredServer.gatewayEnabled == saved.gatewayEnabled &&
            route.matchesConnection(saved);
      }

      bool pageCurrent() =>
          current() &&
          stillSaved(subscriptionRoute) &&
          stillSaved(playbackRoute, selected: true);
      _pageCurrent = pageCurrent;
      final offlineIds = {
        if (playback != null)
          for (final sub in offlineSubs)
            if (!isNamedGroup || namedGroupChannelIds!.contains(sub.channelId))
              sub.channelId,
      };
      final nextContinuations = {
        for (final id in offlineIds) id: continuations[id]
      };
      final filter = channelFilter?.value;
      final preferred = filter == null || filter.exclude
          ? const <String>{}
          : filter.channelIds;
      final retryMembers = isNamedGroup && _membersFailed;
      final retryAccount = isNamedGroup && groupAccountFailed;
      final retryGroup = retryMembers || retryAccount;
      final queued = {
        ..._deferredChannels
            .where((id) => offlineIds.contains(id) && preferred.contains(id)),
        ..._deferredChannels.where(offlineIds.contains),
        ...offlineIds.where(preferred.contains),
        ...offlineIds,
      }
          .where((id) =>
              continuations[id] != _done &&
              (!retryGroup || _failedLocal.contains(id)))
          .toList();
      final accountVideos = <Video>[];
      final localUploads = <String, List<Video>>{};
      final followedUploads = <String, List<Video>>{};
      final nextAccountCursors = isNamedGroup
          ? Map<String, String?>.of(_accountChannelCursors)
          : <String, String?>{};
      final failedLocal = Set<String>.of(_failedLocal);
      final failedFollowed = Set<String>.of(_failedFollowed);
      final stalled = Set<String>.of(_stalled);
      final requestedCursors = <(bool, String), String>{};
      final channelSeen = {
        for (final entry in _groupChannelSeen.entries)
          entry.key: Set<String>.of(entry.value)
      };
      var accountMembers = _groupAccountMembers;
      if (account == null || namedGroupChannelIds?.isEmpty == true) {
        accountMembers = {};
      }
      final markers = <Server, _SubscriptionReadMarkers>{};
      final deferredRead = deferRead || _seed != null;
      void record(Server source, String? channelId, String videoId) {
        if (deferredRead) {
          (markers[source] ??= _SubscriptionReadMarkers(source, readStartedAt))
              .pending[channelId] = videoId;
        }
      }

      List<Video> merged() {
        final ids = <String>{};
        return _sorted([
          for (final row in [
            ...accountVideos,
            for (final id in nextAccountCursors.keys) ...?followedUploads[id],
            for (final id in offlineIds) ...?localUploads[id]
          ])
            if (ids.add(row.videoId)) row,
        ]);
      }

      var previewQueued = false;
      void publish() {
        if (previewQueued) return;
        previewQueued = true;
        scheduleMicrotask(() {
          previewQueued = false;
          if (!operation.retired && pageCurrent()) {
            final rows = merged()
                .where((row) => !_seenVideoIds.contains(row.videoId))
                .toList();
            if (rows.isNotEmpty) _preview.value = rows;
          }
        });
      }

      var nextHasMoreOnline = account != null && hasMoreOnline;
      var accountRepeated = false;
      var retryAccountPage = false;
      Object? remoteError;
      StackTrace? remoteStack;
      Object? channelError;
      StackTrace? channelStack;
      // A page can read local follows and account follows on different
      // instances. Stop new channel requests only on the blocked connection.
      final blockedChannelAccounts = <String>{};
      var nextChannel = 0;

      Future<bool> loadChannel(String id, Server source,
          {required bool followed}) async {
        final previous =
            followed ? _accountChannelCursors[id] : continuations[id];
        var active = true;
        Future<void> guard() async {
          if (!active ||
              !pageCurrent() ||
              operation.retired ||
              operation.workExpired) {
            throw _SubscriptionFeedChanged();
          }
          if (followed) await check(source);
          if (!active ||
              !pageCurrent() ||
              operation.retired ||
              operation.workExpired) {
            throw _SubscriptionFeedChanged();
          }
        }

        try {
          final response = await operation.run(
              () => api.getSubscriptionChannelVideos(id, previous,
                  serverOverride: source,
                  beforeRequest: guard,
                  // The account-feed fallback is a transport choice. It must
                  // not acknowledge unrelated per-channel notification bells.
                  saveLastSeen: !deferredRead && !followed && !isNamedGroup),
              onSourceTimeout: () => active = false);
          if (!pageCurrent() || operation.retired) {
            throw _SubscriptionFeedChanged();
          }
          final rows = [
            for (final video in response.videos)
              _channelId(video) == null ? video.copyWith(authorId: id) : video,
          ];
          final next = response.continuation;
          final key = (followed, id);
          if (previous != null) requestedCursors[key] = previous;
          // Account-feed overlap is expected. Only uploads repeated by this
          // member on this source can indicate a stuck channel cursor.
          final seen = isNamedGroup
              ? channelSeen.putIfAbsent((followed, id), () => {})
              : const <String>{};
          final repeated = next != null &&
              (next == previous ||
                  _requestedCursors[key]?.contains(next) == true ||
                  (isNamedGroup &&
                      previous != null &&
                      rows.isNotEmpty &&
                      rows.every((row) => seen.contains(row.videoId))));
          final cursor =
              next == null || next.isEmpty || repeated ? _done : next;
          if (isNamedGroup) {
            seen.addAll(rows.map((row) => row.videoId));
            if (repeated) stalled.add(id);
            (followed ? failedFollowed : failedLocal).remove(id);
          }
          if (followed) {
            final artwork = WatchVideoAccount.fromServer(source);
            followedUploads[id] = [
              for (final row in rows)
                row.canRoutePublicly || row.watchSource != null
                    ? row
                    : WatchVideoSelection.bind(row, source),
            ];
            for (final row in followedUploads[id]!) {
              _artworkAccounts[row] = artwork;
            }
            nextAccountCursors[id] = cursor;
          } else {
            localUploads[id] = rows;
            nextContinuations[id] = cursor;
          }
          if (!isNamedGroup &&
              !followed &&
              previous == null &&
              rows.isNotEmpty) {
            record(source, id, rows.first.videoId);
          }
          publish();
          return true;
        } on _SubscriptionFeedChanged {
          operation.retire();
          rethrow;
        } catch (error, stack) {
          if (isNamedGroup) (followed ? failedFollowed : failedLocal).add(id);
          if (error is NerdVpnAccessRequired ||
              error is InvidiousServiceError &&
                  error.blocksFurtherFeedRequests) {
            // Surface a route-wide block even if another channel failed first.
            if (blockedChannelAccounts.isEmpty) {
              channelError = error;
              channelStack = stack;
            }
            blockedChannelAccounts.add(source.accountId);
          } else {
            channelError ??= error;
            channelStack ??= stack;
          }
          return error is! TimeoutException;
        } finally {
          active = false;
        }
      }

      Future<void> loadLocalChannels() async {
        while (nextChannel < queued.length &&
            !operation.workExpired &&
            !blockedChannelAccounts.contains(playback?.accountId)) {
          if (!pageCurrent() || operation.retired) {
            throw _SubscriptionFeedChanged();
          }
          if (!await loadChannel(queued[nextChannel++], playback!,
              followed: false)) {
            return;
          }
        }
      }

      Future<void> fallback(Server source, Object feedError) async {
        var active = true;
        Future<void> guard() async {
          if (!active || operation.retired || operation.workExpired) {
            throw _SubscriptionFeedChanged();
          }
          await check(source);
          if (!active || operation.retired || operation.workExpired) {
            throw _SubscriptionFeedChanged();
          }
        }

        final follows = await operation.run(
            () => accountFeedFallbackChannels(
                api: api,
                server: source,
                feedError: feedError,
                checkCurrent: guard),
            onSourceTimeout: () => active = false);
        // When the playback instance differs, the two upload reads must keep
        // their own credentials, cursors and artwork even for the same UC ID.
        final sameSource = playback != null &&
            BackendPlayback(source).matchesConnection(playback);
        final followIds = {
          for (final id in follows)
            if ((!isNamedGroup || namedGroupChannelIds!.contains(id)) &&
                (!sameSource || !offlineIds.contains(id)))
              id
        };
        if (isNamedGroup) accountMembers = followIds;
        for (final id in followIds) {
          nextAccountCursors[id] = _accountChannelCursors[id];
        }
        final order = {
          ..._fallbackOrder.where(followIds.contains),
          ...followIds.where(preferred.contains),
          ...followIds,
        }.where((id) => _accountChannelCursors[id] != _done).toList();
        var dispatched = 0;
        var unproductive = 0;
        var foundUploads = false;
        // Keep hidden rows for later filter changes, but don't let them
        // end the search for a visible upload. They share the failed-channel
        // budget so a watched-only roster cannot trigger a full scan.
        Future<void> loadNextFollow() async {
          while (dispatched < order.length &&
              !foundUploads &&
              !blockedChannelAccounts.contains(source.accountId) &&
              unproductive < 2 * _maximumConcurrentChannels &&
              !operation.workExpired) {
            final id = order[dispatched++];
            final released = await loadChannel(id, source, followed: true);
            final uploads = followedUploads[id];
            if (uploads == null) {
              unproductive++;
            } else if (uploads.isNotEmpty) {
              if (visibleItems(uploads).any((row) =>
                  !row.filterHide && !_seenVideoIds.contains(row.videoId))) {
                foundUploads = true;
              } else {
                unproductive++;
              }
            }
            if (!released) return;
          }
        }

        await Future.wait([
          for (var i = 0;
              i < order.length && i < _maximumConcurrentChannels;
              i++)
            loadNextFollow(),
        ]);
        _fallbackOrder = [...order.skip(dispatched), ...order.take(dispatched)];
        // Revisit the original account page once after a fallback success.
        // No untried channels and an exhausted retry are a genuine end.
        nextHasMoreOnline = order.isNotEmpty;
        retryAccountPage = nextHasMoreOnline;
      }

      Future<void> loadAccount() async {
        if (!nextHasMoreOnline ||
            account == null ||
            (retryMembers && !retryAccount) ||
            namedGroupChannelIds?.isEmpty == true) {
          if (namedGroupChannelIds?.isEmpty == true) nextHasMoreOnline = false;
          return;
        }
        var active = true;
        try {
          final feed = await operation.run(
              () => api.getUserFeed(
                  page: page,
                  maxResults: maxResults,
                  serverOverride: account,
                  enrichResults: false,
                  saveLastSeen: !deferredRead && !isNamedGroup,
                  beforeRequest: (requested) async {
                    void guard() {
                      if (!active ||
                          operation.retired ||
                          operation.workExpired) {
                        throw _SubscriptionFeedChanged();
                      }
                    }

                    guard();
                    await check(requested);
                    guard();
                    admittedAccount = requested;
                  }),
              onSourceTimeout: () => active = false);
          final source = admittedAccount!;
          await operation.run(() => check(source));
          accountVideos.addAll([...?feed.notifications, ...?feed.videos]);
          final artwork = WatchVideoAccount.fromServer(source);
          for (final video in accountVideos) {
            _artworkAccounts[video] = artwork;
          }
          if (!isNamedGroup && page == 1 && accountVideos.isNotEmpty) {
            record(source, null, accountVideos.first.videoId);
          }
          // Account rows can overlap local uploads. Only compare with earlier
          // account pages, and don't infer repetition from a filtered subset.
          final received = feed.receivedCount ?? accountVideos.length;
          accountRepeated = page > 1 &&
              received == accountVideos.length &&
              accountVideos
                  .every((video) => _accountSeen.contains(video.videoId));
          nextHasMoreOnline = received >= maxResults && !accountRepeated;
          publish();
        } on _SubscriptionFeedChanged {
          operation.retire();
          rethrow;
        } catch (error, stack) {
          if (!canUseAccountFeedFallback(error)) {
            remoteError = error;
            remoteStack = stack;
            retryAccountPage = true;
            return;
          }
          try {
            await fallback(admittedAccount ?? account, error);
          } on _SubscriptionFeedChanged {
            operation.retire();
            rethrow;
          } catch (fallbackError, trace) {
            remoteError = fallbackError;
            remoteStack = trace;
            retryAccountPage = true;
          }
        } finally {
          active = false;
        }
      }

      _preview.value = null;
      await Future.wait([
        loadAccount(),
        for (var i = 0;
            i < queued.length && i < _maximumConcurrentChannels;
            i++)
          loadLocalChannels(),
      ]);
      final loadGroupUploads = isNamedGroup &&
          _initialPageRead &&
          account != null &&
          remoteError == null &&
          (!hasMoreOnline || accountRepeated || failedFollowed.isNotEmpty) &&
          (!retryGroup || failedFollowed.isNotEmpty);
      // Determine eligibility on the first settled account page. This does
      // not request any member's uploads or acknowledge any notification.
      if (isNamedGroup &&
          account != null &&
          accountMembers == null &&
          remoteError == null) {
        var rosterActive = true;
        try {
          final follows = await operation.run(
              () => api.getAccountFollows(
                  server: account,
                  beforeRequest: () async {
                    if (!rosterActive || !pageCurrent()) {
                      throw _SubscriptionFeedChanged();
                    }
                    await check(account);
                    if (!rosterActive || !pageCurrent()) {
                      throw _SubscriptionFeedChanged();
                    }
                  }),
              onSourceTimeout: () => rosterActive = false);
          if (follows.rawCount > 0 && follows.follows.isEmpty) {
            throw const FormatException('Invalid subscription roster');
          }
          final sameSource = playback != null &&
              BackendPlayback(account).matchesConnection(playback);
          accountMembers = {
            for (final follow in follows.follows)
              if (namedGroupChannelIds!.contains(follow.authorId) &&
                  (!sameSource || !offlineIds.contains(follow.authorId)))
                follow.authorId,
          };
        } on _SubscriptionFeedChanged {
          rethrow;
        } catch (error, stack) {
          if (loadGroupUploads) {
            remoteError = error;
            remoteStack = stack;
          }
        } finally {
          rosterActive = false;
        }
      }
      // A short or repeating account page may be a latest-only feed. On
      // explicit demand, continue through the currently followed group members.
      if (loadGroupUploads && accountMembers != null) {
        try {
          final members = accountMembers!;
          final order = {
            ..._fallbackOrder.where(members.contains),
            ...members,
          }
              .where((id) =>
                  nextAccountCursors[id] != _done &&
                  (!retryGroup || failedFollowed.contains(id)))
              .toList();
          for (final id in order) {
            nextAccountCursors.putIfAbsent(id, () => null);
          }
          var dispatched = 0;
          // Bound each explicit action, rotating the channels that have not
          // yet been attempted to the front of the next action.
          Future<void> loadNextGroupMember() async {
            if (dispatched >= order.length ||
                operation.workExpired ||
                blockedChannelAccounts.contains(account.accountId)) {
              return;
            }
            final id = order[dispatched++];
            await loadChannel(id, account, followed: true);
          }

          await Future.wait([
            for (var i = 0;
                i < order.length && i < _maximumConcurrentChannels;
                i++)
              loadNextGroupMember(),
          ]);
          // Preserve rotation and append inactive members once, in roster order.
          _fallbackOrder = {
            ...order.skip(dispatched),
            ...order.take(dispatched),
            ...members,
          }.toList();
        } on _SubscriptionFeedChanged {
          rethrow;
        } catch (error, stack) {
          remoteError = error;
          remoteStack = stack;
        }
      }
      if (admittedAccount case final admitted?) {
        await operation.run(() => check(admitted), finalCheck: true);
      }
      if (!pageCurrent() || operation.retired) throw _SubscriptionFeedChanged();
      final videos = merged();
      final deferred = queued.skip(nextChannel).toList();
      _deferredChannels = deferred;
      final partialFailure =
          remoteError != null || channelError != null || deferred.isNotEmpty;
      if (partialFailure &&
          videos.isEmpty &&
          (!isNamedGroup || remoteError != null || !_initialPageRead)) {
        if (remoteError != null) {
          Error.throwWithStackTrace(remoteError!, remoteStack!);
        }
        if (channelError != null) {
          Error.throwWithStackTrace(channelError!, channelStack!);
        }
        throw TimeoutException('Subscription channels were deferred.');
      }
      if (isNamedGroup) {
        failedLocal.addAll(deferred);
        _groupAccountMembers = accountMembers;
        _groupLocalMembers = offlineIds;
        _failedLocal = failedLocal;
        _failedFollowed = failedFollowed;
        _stalled = stalled;
        _groupChannelSeen = channelSeen;
        groupAccountFailed = remoteError != null;
      }
      // Commit pagination history only after the source checks succeed.
      for (final entry in requestedCursors.entries) {
        (_requestedCursors[entry.key] ??= {}).add(entry.value);
      }
      _accountSeen.addAll(accountVideos.map((video) => video.videoId));
      hasMoreOnline = nextHasMoreOnline;
      _retryOnlinePage = retryAccountPage;
      continuations = nextContinuations;
      _accountChannelCursors = nextAccountCursors;
      _lastLoadHadPartialFailure = partialFailure;
      _initialPageRead = true;
      if (deferredRead) {
        _markers.addAll(markers.values);
        if (!deferRead) unawaited(acknowledgeVisible());
      }
      return videos.where((video) => _seenVideoIds.add(video.videoId)).toList();
    } finally {
      SubscriptionAccount.revision.removeListener(operation.retire);
      if (isNamedGroup) {
        recommendationSubscriptionRevision.removeListener(operation.retire);
      }
      NetworkProxy.instance.removeBeforeApply(retireForProxy);
      operation.close();
      if (!deferRead) _preview.value = null;
    }
  }

  @override
  Future<List<Video>> getMoreItems() async {
    if (!getHasMore()) return [];
    final previousPage = page;
    if (hasMoreOnline &&
        !_retryOnlinePage &&
        (!isNamedGroup || !hasGroupFailures)) {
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
    final previousAccountCursors = _accountChannelCursors;
    final previousMarkers = _markers;
    final oldGroupMembers = _groupAccountMembers;
    final oldGroupLocal = _groupLocalMembers;
    final oldFailedLocal = _failedLocal;
    final oldFailedFollowed = _failedFollowed;
    final oldStalled = _stalled;
    final oldRequested = _requestedCursors;
    final oldChannelSeen = _groupChannelSeen;
    final oldAccountSeen = _accountSeen;
    final oldAccountFailed = groupAccountFailed;
    final wasInitiallyRead = _initialPageRead;
    if (isNamedGroup) {
      _groupAccountMembers = null;
      _groupLocalMembers = {};
      _failedLocal = {};
      _failedFollowed = {};
      _stalled = {};
      _groupChannelSeen = {};
      groupAccountFailed = false;
      _initialPageRead = false;
      groupHadHiddenVideos = false;
    }
    page = 1;
    hasMoreOnline = true;
    _retryOnlinePage = false;
    _seenVideoIds = {};
    _requestedCursors = {};
    _accountSeen = {};
    continuations = {};
    _accountChannelCursors = {};
    _markers = [];
    // Scheduling priority is not a cursor. Keep it across failed refreshes so
    // retry can reach channels deferred behind permanently stalled requests.
    try {
      return await _loadPage();
    } catch (_) {
      page = previousPage;
      hasMoreOnline = previousHasMoreOnline;
      _retryOnlinePage = previousRetryOnlinePage;
      _seenVideoIds = previousSeenVideoIds;
      continuations = previousContinuations;
      _accountChannelCursors = previousAccountCursors;
      _markers = previousMarkers;
      _groupAccountMembers = oldGroupMembers;
      _groupLocalMembers = oldGroupLocal;
      _failedLocal = oldFailedLocal;
      _failedFollowed = oldFailedFollowed;
      _stalled = oldStalled;
      _requestedCursors = oldRequested;
      _groupChannelSeen = oldChannelSeen;
      _accountSeen = oldAccountSeen;
      groupAccountFailed = oldAccountFailed;
      _initialPageRead = wasInitiallyRead;
      rethrow;
    }
  }

  @override
  bool getHasMore() {
    if (isNamedGroup &&
        (namedGroupChannelIds!.isEmpty ||
            (_groupLocalMembers.isEmpty &&
                _groupAccountMembers?.isEmpty == true))) {
      return false;
    }
    return hasMoreOnline ||
        groupFallbackPending ||
        hasGroupFailures ||
        continuations.values.any((v) => v != _done);
  }

  @override
  bool hasRefresh() {
    return true;
  }
}

class _SubscriptionReadMarkers {
  final Server? server;
  final int _readStartedAt;
  final pending = <String?, String>{};
  Future<void>? _writing;
  _SubscriptionReadMarkers(this.server, this._readStartedAt);

  Future<void> acknowledge(bool Function() visible) async {
    final active = _writing;
    if (active != null) {
      await active;
      if (pending.isNotEmpty && visible()) await acknowledge(visible);
    } else if (visible() && pending.isNotEmpty) {
      final writing = _writing = _write(visible);
      try {
        await writing;
      } finally {
        _writing = null;
      }
    }
  }

  Future<void> _write(bool Function() visible) async {
    final account = server;
    if (account == null) return;
    final files = fileDb.forAccount(account);
    for (final key in pending.keys.toList()) {
      if (!visible()) return;
      final videoId = pending.remove(key);
      if (videoId == null) continue;
      try {
        if (key == null) {
          await files.setLastSubscriptionNotification(
              SubscriptionNotification(
                  videoId, DateTime.now().millisecondsSinceEpoch),
              ifNotNewerThan: _readStartedAt);
        } else {
          await files.setChannelNotificationLastViewedVideo(key, videoId,
              ifNotNewerThan: _readStartedAt);
        }
      } catch (_) {
        // Read receipts are optional. Keep the media page usable after I/O failures.
        pending.putIfAbsent(key, () => videoId);
      }
    }
  }
}

class PageBasedPaginatedList<T> extends PaginatedList<T> {
  final int maxResults;
  @override
  final EndPaging? endPaging;
  int page = 1;
  bool hasMore = true;
  final Future<({List<T> items, int rawCount})> Function(int page) _getPage;
  final Set<String>? _searchIds;

  PageBasedPaginatedList(
      {required this.maxResults,
      required Future<List<T>> Function(int page, int maxResults) getItemsFunc})
      : endPaging = null,
        _searchIds = null,
        _getPage = ((page) async {
          final items = await getItemsFunc(page, maxResults);
          return (items: items, rawCount: items.length);
        });

  /// Refresh the first page immediately and request later pages as needed.
  /// The endpoint can return more rows than survive parsing or filtering.
  PageBasedPaginatedList.onDemand(
      {required this.maxResults,
      this.endPaging,
      required Future<({List<T> items, int rawCount})> Function(int page)
          getPage})
      : _searchIds = <String>{},
        _getPage = getPage;

  @override
  bool getHasMore() {
    return hasMore;
  }

  Future<List<T>> _loadPage(int requested) async {
    final result = await _getPage(requested);
    page = requested;
    hasMore = result.rawCount >= maxResults;
    final seen = _searchIds;
    if (seen == null) return result.items;
    if (page == 1) seen.clear();

    // A result can move across page boundaries. Keep its first card, without
    // changing the occurrences inside a playlist or in fixed-page history.
    final rows = result.items.where((item) {
      final id = switch (item) {
        Video() => item.videoId,
        Channel() => item.authorId,
        Playlist() => item.playlistId,
        _ => null,
      };
      return id == null || id.isEmpty || seen.add(id);
    }).toList();
    // Only a fully parsed page can establish that every result was repeated.
    if (rows.isEmpty && result.items.length == result.rawCount) hasMore = false;
    return rows;
  }

  @override
  Future<List<T>> getItems() => _loadPage(page);

  @override
  Future<List<T>> getMoreItems() => _loadPage(page + 1);

  @override
  bool hasRefresh() {
    return true;
  }

  @override
  Future<List<T>> refresh() async {
    if (_searchIds != null) return _loadPage(1);
    final items = <T>[];
    var refreshedPage = 1;
    var refreshedHasMore = true;
    // History refreshes all loaded pages.
    while (true) {
      final next = await _getPage(refreshedPage);
      items.addAll(next.items);
      refreshedHasMore = next.rawCount >= maxResults;
      if (!refreshedHasMore || refreshedPage >= page) {
        break;
      }
      refreshedPage++;
    }
    // Preserve the old cursor if any of the requests fail.
    page = refreshedPage;
    hasMore = refreshedHasMore;
    return items;
  }
}
