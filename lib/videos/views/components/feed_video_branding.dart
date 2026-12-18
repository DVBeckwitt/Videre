import 'dart:async';

import 'package:flutter/widgets.dart';
import 'package:flutter_bloc/flutter_bloc.dart';
import 'package:visibility_detector/visibility_detector.dart';

import '../../../app/states/app.dart';
import '../../../globals.dart';
import '../../../network/network_proxy.dart';
import '../../../service.dart';
import '../../../settings/models/db/settings.dart';
import '../../../settings/states/settings.dart';
import '../../../utils/interfaces/db.dart';
import '../../../utils/models/paginated_list.dart';
import '../../models/dearrow.dart';
import '../../models/video.dart';
import '../../models/watch_video_selection.dart';
import 'video_thumbnail.dart';

bool defersFeedBranding(PaginatedList<dynamic> list) =>
    list is PublicVideoFeedList || list is SubscriptionVideoList;

Widget feedVideoCard(PaginatedList<Object?> list, Video video,
        Widget Function(Video) builder, {bool publicRecordingSource = false}) =>
    subscriptionVideoArtwork(
        list,
        video,
        publicRecordingSource || defersFeedBranding(list)
            ? FeedVideoBranding(video: video, builder: builder)
            : builder(video));

typedef _RequestKey = ({
  IDbClient database,
  String profile,
  AppCubit? app,
  int session,
  int proxyRevision,
  int apiRevision,
  Service api,
  bool thumbnails,
  WatchVideoAccount? relatedSource,
  String videoId
});

/// Display the filtered Invidious card immediately. Only visible cards with
/// DeArrow enabled request optional branding.
class FeedVideoBranding extends StatelessWidget {
  final Video video;
  final Widget Function(Video) builder;
  final bool watchRecommendation;

  const FeedVideoBranding(
      {super.key,
      required this.video,
      required this.builder,
      this.watchRecommendation = false});

  @override
  Widget build(BuildContext context) {
    final (enabled, thumbnails) =
        context.select<SettingsCubit?, (bool, bool)>((cubit) => (
              cubit?.state.dearrow ??
                  db.getSettings(dearrowSettingName)?.value == 'true',
              cubit?.state.dearrowThumbnails ??
                  db.getSettings(dearrowThumbnailsSettingName)?.value == 'true'
            ));
    if (!enabled ||
        video.filtered ||
        video.filterHide ||
        video.deArrowed ||
        video.videoId.isEmpty) {
      return builder(video);
    }
    WatchVideoAccount? relatedSource;
    if (!video.canRoutePublicly) {
      if (!watchRecommendation ||
          video.isListed != null ||
          video.hasRestrictedWatchVisibility ||
          video.watchSource == null ||
          video.downloadPlaybackOnly ||
          video.explicitMusicDownload != null) {
        return builder(video);
      }
      relatedSource = video.watchSource;
    }
    final session = context
        .select<AppCubit?, int>((app) => app?.state.sessionRevision ?? 0);
    final key = (
      database: db,
      profile: db.profileId,
      app: context.read<AppCubit?>(),
      session: session,
      proxyRevision: NetworkProxy.instance.revision,
      apiRevision: service.sessionRevision,
      api: service,
      thumbnails: thumbnails,
      relatedSource: relatedSource,
      videoId: video.videoId,
    );
    return _VisibleCard(
        key: ValueKey(key), request: key, video: video, builder: builder);
  }
}

class _VisibleCard extends StatefulWidget {
  final _RequestKey request;
  final Video video;
  final Widget Function(Video) builder;

  const _VisibleCard(
      {super.key,
      required this.request,
      required this.video,
      required this.builder});

  @override
  State<_VisibleCard> createState() => _VisibleCardState();
}

class _VisibleCardState extends State<_VisibleCard> {
  // Lists can share a video on the same screen. Give all visible copies one
  // request and cap simultaneous branding/thumbnail requests across lists.
  static final _wanted = <_RequestKey, Set<_VisibleCardState>>{};
  static final _active = <_RequestKey>{};
  static const _parallelism = 3;

  Video? _branding;
  bool _complete = false;

  static bool _current(_RequestKey key) =>
      _wanted[key]?.isNotEmpty == true &&
      identical(db, key.database) &&
      db.profileId == key.profile &&
      (key.app?.state.sessionRevision ?? 0) == key.session &&
      key.app?.state.globalLoading != true &&
      key.app?.state.sessionRecoveryRequired != true &&
      identical(service, key.api) &&
      key.api.sessionRevision == key.apiRevision &&
      !NetworkProxy.instance.isChanging &&
      NetworkProxy.instance.revision == key.proxyRevision &&
      (key.relatedSource == null || key.relatedSource!.resolve(db) != null) &&
      db.getSettings(dearrowSettingName)?.value == 'true' &&
      (db.getSettings(dearrowThumbnailsSettingName)?.value == 'true') ==
          key.thumbnails;

  static void _drain() {
    while (_active.length < _parallelism) {
      final next =
          _wanted.keys.where((key) => !_active.contains(key)).firstOrNull;
      if (next == null) return;
      _active.add(next);
      unawaited(_load(next));
    }
  }

  static Future<void> _load(_RequestKey key) async {
    Video? branding;
    try {
      final source = key.relatedSource;
      final allowed = source == null ||
          await key.api.canBrandWatchRecommendation(key.videoId, source,
              isCurrent: () => _current(key));
      if (allowed && _current(key)) {
        // Only share provider fields. Different lists can carry different
        // base titles, filters, channel details, or playlist identities.
        final result = await DeArrow.processVideos(
            [Video(videoId: key.videoId)],
            timeout: const Duration(seconds: 4),
            isCurrent: () => _current(key));
        branding = result.single;
      }
      final current = _current(key);
      final cards = _wanted[key];
      if (current && cards != null) {
        for (final card in cards) {
          card._complete = true;
          if (branding?.title != null ||
              branding?.deArrowThumbnailUrl != null) {
            card.setState(() => card._branding = branding);
          }
        }
      }
    } on Object {
      // Optional metadata can be malformed or its database can close during
      // a session change. Keep the original card in either case.
    } finally {
      _wanted.remove(key);
      _active.remove(key);
      _drain();
    }
  }

  void _withdraw() {
    final cards = _wanted[widget.request];
    cards?.remove(this);
    if (cards?.isEmpty == true) _wanted.remove(widget.request);
  }

  @override
  void dispose() {
    _withdraw();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final branding = _branding;
    final video = widget.video;
    return VisibilityDetector(
      key: ObjectKey(this),
      onVisibilityChanged: (info) {
        if (!mounted || _complete) return;
        if (info.visibleFraction > 0) {
          (_wanted[widget.request] ??= {}).add(this);
          _drain();
        } else {
          _withdraw();
        }
      },
      child: widget.builder(branding == null
          ? video
          : video.copyWith(
              title: branding.title ?? video.title,
              deArrowed: true,
              deArrowThumbnailUrl:
                  branding.deArrowThumbnailUrl ?? video.deArrowThumbnailUrl,
            )),
    );
  }
}
