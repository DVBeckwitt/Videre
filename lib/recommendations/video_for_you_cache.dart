import 'dart:convert';

import 'package:crypto/crypto.dart';

import '../content_filter/community_models.dart';
import '../network/socks_proxy.dart';
import '../player/models/backend_playback.dart';
import '../settings/models/db/server.dart';
import '../settings/models/db/settings.dart';
import '../utils/interfaces/db.dart';
import '../utils/models/image_object.dart';
import '../videos/models/video.dart';
import 'candidate_sources.dart';
import 'recommendation_models.dart';
import 'recommendation_snapshot.dart';

typedef VideoForYouPage = ({
  DateTime refreshed,
  int nextQuery,
  Map<String, int> pages,
  List<Video> videos,
});

/// Last published public previews for one profile. The route must still check
/// current follows, watch membership, filters and feedback before publication.
/// Local history, private rows, search terms and playback sources stay out.
class VideoForYouCache {
  VideoForYouCache(this.owner, this.server, this.region, this.proxy);

  final IDbClient owner;
  final Server server;
  final String region;
  final SocksProxyConfig proxy;

  static String _digest(Object value) =>
      sha256.convert(utf8.encode(jsonEncode(value))).toString();

  static String queryKey(String query) => _digest(query);

  String? _scope() {
    final current = owner.getAccount(server.accountId);
    if (current == null ||
        !current.inUse ||
        !BackendPlayback(server).matchesConnection(current)) {
      return null;
    }
    final preference = owner.getSettings(subscriptionAccountSetting)?.value;
    final source = preference == null ? current : owner.getAccount(preference);
    if (source == null) return null;
    const domain = RecommendationDomain.video;
    final snapshot = RecommendationSnapshot.tryParse(
        owner.getSettings(recommendationSettingName(domain))?.value,
        domain: domain);
    if (snapshot == null || !snapshot.enabled) return null;
    return _digest([
      owner.profileId,
      BackendHealth.connectionFingerprint(current),
      preference,
      BackendHealth.connectionFingerprint(source),
      region,
      if (proxy.enabled) proxy.toJson(),
      snapshot.learningEpoch,
      snapshot.explicitInterests,
      snapshot.subscriptionInterests,
      // Topic exclusions are evaluated only by the native ranker.
      snapshot.state['blockedTopics'] ?? const [],
    ]);
  }

  static const _limit =
      RecommendationCandidates.maximumVideoDiscoveryCandidates;
  static const _maxSize = 128 * 1024;
  static final _id = RegExp(r'^[a-zA-Z0-9_-]{11}$');
  static final _digestKey = RegExp(r'^[a-f0-9]{64}$');
  static final _unsafe = RegExp(r'[\x00-\x1f\x7f]|://');

  static bool _validPages(Map<String, int> pages) =>
      pages.length <= 12 &&
      pages.entries.every((e) =>
          _digestKey.stringMatch(e.key) == e.key &&
          e.value >= 1 &&
          e.value <= 1000);

  static bool _safe(Video v) =>
      v.canRoutePublicly &&
      !v.filtered &&
      !v.filterHide &&
      !v.downloadPlaybackOnly &&
      v.isUpcoming != true &&
      v.liveNow != true &&
      _id.stringMatch(v.videoId) == v.videoId &&
      v.title?.trim().isNotEmpty == true &&
      v.title!.length <= 512 &&
      !_unsafe.hasMatch(v.title!) &&
      (v.author?.length ?? 0) <= 256 &&
      !_unsafe.hasMatch(v.author ?? '') &&
      (v.lengthSeconds ?? 0) >= 0 &&
      (v.lengthSeconds ?? 0) <= 604800 &&
      (v.viewCount ?? 0) >= 0 &&
      (v.published ?? 0) >= 0 &&
      (v.published ?? 0) <= 253402300799;

  // Store an allowlist, never Video.toJson(). Reconstruct stock artwork on
  // the selected instance so even a signed thumbnail URL cannot survive.
  static Map<String, Object?>? _preview(Video v) {
    if (!_safe(v)) return null;
    final channel =
        normalizeChannelId(v.authorId) ?? channelIdFromAuthorUrl(v.authorUrl);
    final handle = channelHandleFromAuthorUrl(v.authorUrl);
    if (channel == null &&
        ((v.authorId ?? '').isNotEmpty ||
            (handle == null && (v.authorUrl ?? '').isNotEmpty))) {
      return null;
    }
    return {
      'id': v.videoId,
      'title': v.title,
      'author': v.author,
      'channel': channel,
      'handle': handle,
      'seconds': v.lengthSeconds,
      'published': v.published,
      'views': v.viewCount,
      'short': v.isShort,
      'art': v.videoThumbnails.isNotEmpty,
    };
  }

  static Video? _restore(Map<String, dynamic> row) {
    final id = row['id'] as String;
    final channel = row['channel'] as String?;
    final handle = row['handle'] as String?;
    if (row.length != 10 ||
        normalizeChannelId(channel) != channel ||
        normalizeChannelHandle(handle) != handle) {
      return null;
    }
    final video = Video(
      videoId: id,
      isListed: true,
      title: row['title'] as String,
      author: row['author'] as String?,
      authorId: channel,
      authorUrl: handle != null
          ? '/@$handle'
          : channel == null
              ? null
              : '/channel/$channel',
      lengthSeconds: row['seconds'] as int?,
      published: row['published'] as int?,
      viewCount: row['views'] as int?,
      isShort: row['short'] as bool,
      videoThumbnails: [
        if (row['art'] as bool)
          ImageObject('hqdefault', '/vi/$id/hqdefault.jpg', 480, 360),
      ],
    );
    return _safe(video) ? video : null;
  }

  VideoForYouPage? read(DateTime now) {
    try {
      final raw = owner.getSettings(videoForYouCacheSettingName)?.value;
      if (raw == null || raw.length > _maxSize) return null;
      final data = jsonDecode(raw) as Map;
      final scope = _scope();
      if (scope == null || data['scope'] != scope) return null;
      final refreshed = DateTime.fromMillisecondsSinceEpoch(
          data['refreshed'] as int,
          isUtc: true);
      final nextQuery = data['nextQuery'] as int;
      final rows = data['videos'] as List;
      final pages = Map<String, int>.from(data['pages'] as Map);
      if (refreshed.isAfter(now) ||
          nextQuery < 0 ||
          rows.isEmpty ||
          rows.length > _limit ||
          !_validPages(pages)) {
        return null;
      }
      final videos = <Video>[];
      final ids = <String>{};
      for (final row in rows) {
        final video = _restore(row as Map<String, dynamic>);
        if (video == null || !ids.add(video.videoId)) return null;
        videos.add(video);
      }
      return (
        refreshed: refreshed,
        nextQuery: nextQuery,
        pages: pages,
        videos: videos
      );
    } on Object {
      // Damaged snapshots and retired profiles are ordinary cache misses.
      return null;
    }
  }

  Future<void> save(VideoForYouPage page,
      {required bool Function() isCurrent}) async {
    try {
      if (!isCurrent() || !_validPages(page.pages)) return;
      final scope = _scope();
      if (scope == null) return;
      final rows = page.videos.map(_preview).nonNulls.take(_limit).toList();
      final encoded = rows.isEmpty
          ? null
          : jsonEncode({
              'scope': scope,
              'refreshed': page.refreshed.millisecondsSinceEpoch,
              'nextQuery': page.nextQuery,
              'pages': page.pages,
              'videos': rows,
            });
      if (encoded != null && utf8.encode(encoded).length > _maxSize) return;
      await owner.updateSettingAtomically<bool>(videoForYouCacheSettingName,
          (old) {
        if (!isCurrent() || _scope() != scope) return (old, false);
        return (encoded, true);
      });
    } on Object {
      // A cache write must never turn a successful ranking into a feed error.
    }
  }
}
