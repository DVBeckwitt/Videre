import 'package:auto_route/auto_route.dart';
import 'package:clipious/videos/models/video.dart';
import 'package:clipious/videos/views/components/subscriptions.dart';
import 'package:copy_with_extension/copy_with_extension.dart';
import 'package:flutter/material.dart';
import 'package:flutter_bloc/flutter_bloc.dart';
import 'package:clipious/l10n/generated/app_localizations.dart';
import 'package:freezed_annotation/freezed_annotation.dart';
import 'package:clipious/router.dart';

import '../../../downloads/states/download_manager.dart';
import '../../../globals.dart';
import '../../../main.dart';
import '../../../playlists/views/components/playlist_list.dart';
import '../../../settings/states/settings.dart';
import '../../../utils/models/paginated_list.dart';
import '../../../videos/models/db/history_video_cache.dart';
import '../../../videos/views/components/history.dart';
import '../../../videos/views/components/video_list.dart';
import '../../views/components/active_tab_refresh.dart';
import '../../views/components/home.dart';
import '../../views/components/home_feed_warm_host.dart';

part 'home_layout.g.dart';

enum HomeDataSourceAppearance { tv, phone, both }

enum HomeDataSource {
  home(
      big: false,
      small: false,
      route: HomeRoute(),
      showOn: HomeDataSourceAppearance.phone), // used for app layout set-up
  popular(route: PopularRoute()),
  trending(route: TrendingRoute()),
  subscription(route: SubscriptionRoute()),
  history(route: HistoryRoute()),
  playlist(route: PlaylistsRoute()),
  downloads(showOn: HomeDataSourceAppearance.phone, route: DownloadsRoute()),
  searchHistory(
      showOn: HomeDataSourceAppearance.phone, route: SearchHistoryRoute()),
  search(showOn: HomeDataSourceAppearance.tv);

  final bool small;
  final bool big;
  final HomeDataSourceAppearance showOn;
  final PageRouteInfo? route;

  const HomeDataSource(
      {this.small = true,
      this.big = true,
      this.route,
      this.showOn = HomeDataSourceAppearance.both});

  static List<HomeDataSource> defaultSettings() {
    return isTv
        ? [search, subscription, history, playlist, popular, trending]
        : [home, subscription, playlist, history];
  }

  String getLabel(AppLocalizations locals) {
    return switch (this) {
      (HomeDataSource.trending) => locals.trending,
      (HomeDataSource.popular) => locals.popular,
      (HomeDataSource.playlist) => locals.playlists,
      (HomeDataSource.history) => locals.history,
      (HomeDataSource.downloads) => locals.downloads,
      (HomeDataSource.searchHistory) => locals.searchHistory,
      (HomeDataSource.subscription) => locals.subscriptions,
      (HomeDataSource.home) => locals.home,
      (HomeDataSource.search) => locals.search,
    };
  }

  IconData getIcon() {
    return switch (this) {
      (HomeDataSource.trending) => Icons.trending_up,
      (HomeDataSource.popular) => Icons.local_fire_department,
      (HomeDataSource.playlist) => Icons.playlist_play,
      (HomeDataSource.history) => Icons.history,
      (HomeDataSource.downloads) => Icons.download,
      (HomeDataSource.searchHistory) => Icons.saved_search,
      (HomeDataSource.subscription) => Icons.subscriptions,
      (HomeDataSource.home) => Icons.home,
      (HomeDataSource.search) => Icons.search,
    };
  }

  bool isPermitted(BuildContext context) =>
      this != HomeDataSource.searchHistory ||
      context
          .select((SettingsCubit settings) => settings.state.useSearchHistory);

  Widget build(BuildContext context, bool small, {bool nestedScroll = false}) {
    if (!isPermitted(context)) return const SizedBox.shrink();
    final compactHeight = small ? smallVideoListHeight(context) : null;
    return switch (this) {
      (HomeDataSource.trending) => SizedBox(
          height: compactHeight,
          child: VideoList(
            nestedScroll: nestedScroll,
            scrollDirection: small ? Axis.horizontal : Axis.vertical,
            small: small,
            animateDownload: true,
            communityBrowse: true,
            paginatedVideoList: PublicVideoFeedList(PublicVideoFeed.trending),
          )),
      (HomeDataSource.subscription) when !small =>
        Subscriptions(nestedScroll: nestedScroll),
      (HomeDataSource.subscription) => SizedBox(
          height: compactHeight,
          child: HomeSubscriptionView(
              builder: (feed) => VideoList(
                    nestedScroll: nestedScroll,
                    scrollDirection: small ? Axis.horizontal : Axis.vertical,
                    small: small,
                    animateDownload: true,
                    communityBrowse: true,
                    paginatedVideoList: feed,
                  ))),
      (HomeDataSource.popular) => SizedBox(
          height: compactHeight,
          child: VideoList(
            nestedScroll: nestedScroll,
            scrollDirection: small ? Axis.horizontal : Axis.vertical,
            small: small,
            animateDownload: true,
            communityBrowse: true,
            paginatedVideoList: PublicVideoFeedList(PublicVideoFeed.popular),
          )),
      (HomeDataSource.playlist) => SizedBox(
          height: compactHeight,
          child: PlaylistList(
            nestedScroll: nestedScroll,
            canDeleteVideos: true,
            includeSavedPlaylists: true,
            small: small,
            paginatedList: SingleEndpointList(service.getUserPlaylists),
          )),
      (HomeDataSource.downloads) => SizedBox(
          height: compactHeight,
          child: BlocBuilder<DownloadManagerCubit, DownloadManagerState>(
              buildWhen: (previous, current) =>
                  previous.videos != current.videos,
              builder: (context, downloads) {
                var videos = downloads.videos.reversed
                    .where((e) => e.downloadComplete && !e.downloadFailed)
                    .toList();
                return VideoList(
                  nestedScroll: nestedScroll,
                  key: ValueKey(videos),
                  scrollDirection: small ? Axis.horizontal : Axis.vertical,
                  small: small,
                  animateDownload: true,
                  paginatedVideoList: FixedItemList(videos),
                );
              })),
      (HomeDataSource.searchHistory) => SizedBox(
          height: small ? 40 : null,
          child: _SearchHistoryList(small: small, nestedScroll: nestedScroll)),
      (HomeDataSource.history) => SizedBox(
          height: compactHeight,
          child: small
              ? VideoList(
                  scrollDirection: small ? Axis.horizontal : Axis.vertical,
                  small: small,
                  animateDownload: true,
                  paginatedVideoList: PageBasedPaginatedList<Video>(
                      getItemsFunc: (page, maxResults) => Future.value(db
                          .getPlaybackHistory(PlaybackHistoryOrigin.video)
                          .skip((page - 1) * maxResults)
                          .take(maxResults)
                          .map((entry) => entry.toVideo())
                          .toList()),
                      maxResults: 20),
                )
              : HistoryView(nestedScroll: nestedScroll),
        ),
      (HomeDataSource.home) =>
        small ? const SizedBox.shrink() : const HomeView(),
      (_) => const SizedBox.shrink()
    };
  }
}

class _SearchHistoryList extends StatefulWidget {
  final bool small;
  final bool nestedScroll;

  const _SearchHistoryList({required this.small, required this.nestedScroll});

  @override
  State<_SearchHistoryList> createState() => _SearchHistoryListState();
}

class _SearchHistoryListState extends State<_SearchHistoryList> {
  final _scroll = ScrollController();

  @override
  void dispose() {
    _scroll.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    return ActiveTabRefresh(
      scrollController: widget.small || widget.nestedScroll ? null : _scroll,
      onRefresh: () => setState(() {}),
      child: ListView(
        controller: widget.nestedScroll ? null : _scroll,
        primary: widget.nestedScroll ? true : null,
        scrollDirection: widget.small ? Axis.horizontal : Axis.vertical,
        children: [
          for (final entry in db.getSearchHistory())
            Padding(
              padding: EdgeInsets.symmetric(
                  vertical: 8, horizontal: widget.small ? 8 : 0),
              child: FilledButton.tonal(
                onPressed: () => HomeView.openSearch(context, entry),
                child: Text(entry),
              ),
            ),
        ],
      ),
    );
  }
}

// objectBox
@CopyWith(constructor: "_")
@JsonSerializable()
class HomeLayout {
  @JsonKey(includeFromJson: false, includeToJson: false)
  List<HomeDataSource> smallSources = [HomeDataSource.popular];

  @JsonKey(includeFromJson: false, includeToJson: false)
  HomeDataSource bigSource = HomeDataSource.trending;

  bool showBigSource = true;

  HomeLayout();

  HomeLayout._(this.smallSources, this.bigSource, this.showBigSource);

  String get dbBigSource => bigSource.name;

  set dbBigSource(String value) {
    bigSource = HomeDataSource.values
            .where((element) =>
                element.name == value &&
                element.big &&
                element.showOn != HomeDataSourceAppearance.tv)
            .firstOrNull ??
        HomeDataSource.trending;
  }

  List<String> get dbSmallSources => smallSources.map((e) => e.name).toList();

  set dbSmallSources(List<String> values) {
    final available = {
      for (final source in HomeDataSource.values)
        if (source.small && source.showOn != HomeDataSourceAppearance.tv)
          source.name: source
    };
    smallSources = {
      for (final value in values)
        if (available[value] case final source?) source
    }.toList();
  }

  factory HomeLayout.fromJson(Map<String, dynamic> json) =>
      _$HomeLayoutFromJson(json);

  Map<String, dynamic> toJson() => _$HomeLayoutToJson(this);
}
