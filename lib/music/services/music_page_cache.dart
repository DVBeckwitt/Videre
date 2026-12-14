import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:http/http.dart';

import '../../content_filter/community_filter.dart';
import '../../globals.dart';
import '../../network/activity_instance_route.dart';
import '../../network/gateway_context.dart';
import '../../network/gateway_session_bridge.dart';
import '../../network/nerdvpn_access.dart';
import '../../network/network_proxy.dart';
import '../../player/models/backend_playback.dart';
import '../../settings/models/db/server.dart';
import '../../settings/models/db/settings.dart';
import '../../settings/models/instance_activity_preferences.dart';
import '../../utils/invidious_image.dart';
import '../../utils/interfaces/db.dart';
import '../../utils/models/image_object.dart';
import '../../videos/models/db/progress.dart';
import '../../videos/models/watch_video_selection.dart';
import '../models/music_album.dart';
import '../models/music_artist.dart';
import '../models/music_artist_page.dart';
import '../models/music_catalog_search.dart';
import '../models/music_collection.dart';
import '../models/music_playlist.dart';
import '../models/music_track.dart';
import 'music_video_match.dart';

typedef _PageScope = ({
  IDbClient owner,
  String profile,
  int session,
  int proxy,
  int preference,
  int privacy,
  int community,
  String region,
  String filters,
  String connection,
});

typedef _GatewayScope = (bool, int?, int?, int?);
typedef _PageKey = (_PageScope, Object);

/// Short-lived catalog previews for an ordinary primary connection read. The
/// original operation always refreshes the page, including its dependencies.
final class MusicPageCache {
  static const _maximumPages = 12;
  static const _maximumRows = 256;
  static const _defaultFreshness = Duration(seconds: 30);
  static const _maximumFreshness = Duration(seconds: 60);
  static final _artworkPath = RegExp(
      r'^/(vi|vi_webp|s_p|pl_c|tvfilm_banner|ggpht)/([A-Za-z0-9._=,-]+/)*[A-Za-z0-9._=,-]+$');
  static const _captureKey = #musicPageRefresh;

  final DateTime Function() _now;
  final int Function() _sessionRevision;
  final _entries = <_PageKey, _PageSnapshot>{};
  final _refreshes = <_PageKey, Object>{};
  bool _listening = false;

  MusicPageCache(
      {required DateTime Function() now,
      required int Function() sessionRevision})
      : _now = now,
        _sessionRevision = sessionRevision;

  Future<MusicCatalogSearchPage> search({
    required String query,
    required MusicCatalogSearchType type,
    required bool verifySongs,
    required Server server,
    required Future<void> Function() checkCurrent,
    required Future<MusicCatalogSearchPage> Function() fetch,
    required void Function(MusicCatalogSearchPage, Duration) onCached,
  }) =>
      _refresh(
          selector: ('search', query, type, verifySongs),
          server: server,
          checkCurrent: checkCurrent,
          fetch: fetch,
          onCached: onCached,
          project: (page, publicPlaylists) =>
              _searchSnapshot(page, server, publicPlaylists));

  Future<MusicCollection> collection({
    required String id,
    required Server server,
    required Future<void> Function() checkCurrent,
    required Future<MusicCollection> Function() fetch,
    required void Function(MusicCollection, Duration) onCached,
    bool Function(MusicCollection)? allowSnapshot,
  }) =>
      _refresh(
          selector: ('collection', id),
          server: server,
          checkCurrent: checkCurrent,
          fetch: fetch,
          onCached: onCached,
          allowSnapshot: allowSnapshot,
          project: (page, _) => page.id == id && !id.startsWith('RD')
              ? _collectionSnapshot(page, server)
              : null);

  Future<MusicArtistPage> artist({
    required String id,
    required Server server,
    required Future<void> Function() checkCurrent,
    required Future<MusicArtistPage> Function() fetch,
    required void Function(MusicArtistPage, Duration) onCached,
    bool Function(MusicArtistPage)? allowSnapshot,
  }) =>
      _refresh(
          selector: ('artist', id),
          server: server,
          checkCurrent: checkCurrent,
          fetch: fetch,
          onCached: onCached,
          allowSnapshot: allowSnapshot,
          project: (page, _) =>
              page.artist.id == id ? _artistSnapshot(page, server) : null);

  _PageScope? _scope(Server server) {
    final owner = db;
    final proxy = NetworkProxy.instance;
    if (proxy.isChanging ||
        owner.musicHistoryRecordingPaused ||
        owner.profileId != server.profileId) {
      return null;
    }
    final primary = ActivityInstanceRoute.primaryFor(
        owner, InstanceActivity.music, server.inUse ? server : null);
    final connection = BackendHealth.connectionFingerprint(server);
    if (primary == null ||
        BackendHealth.connectionFingerprint(primary) != connection) {
      return null;
    }
    final String filters;
    try {
      filters = jsonEncode([
        for (final filter in owner.getAllFilters())
          [filter.toJson(), filter.isTimeAllowed()],
      ]);
    } on Object {
      return null;
    }
    return (
      owner: owner,
      profile: owner.profileId,
      session: _sessionRevision(),
      proxy: proxy.revision,
      preference: InstanceActivityPreferences.revision.value,
      privacy: musicHistoryPrivacyRevision.value,
      community: communityFilters.revision,
      region: owner.getSettings(browsingCountry)?.value ?? 'US',
      filters: filters,
      connection: connection,
    );
  }

  Future<({bool admitted, _GatewayScope? scope})> _gateway(
      Server server) async {
    final nerdVpn = NerdVpnAccess.supports(server);
    if (!server.gatewayEnabled && !nerdVpn) {
      return (admitted: true, scope: null);
    }
    final context = GatewayRequestContext.forAccount(
        server.profileId, server.accountId, server.url);
    if (context == null) return (admitted: false, scope: null);
    try {
      final state = await GatewaySessionBridge.instance
          .resolve(context.encoded, context.origin, readOnly: true)
          .timeout(const Duration(milliseconds: 250));
      if (state.needsSignIn ||
          server.gatewayEnabled && (!state.enabled || state.revision == null) ||
          nerdVpn &&
              (state.accessError != null || state.apiKeyRevision == null)) {
        return (admitted: false, scope: null);
      }
      return (
        admitted: true,
        scope: (
          state.enabled,
          state.revision,
          state.apiKeyRevision,
          state.apiKeyIntent,
        ),
      );
    } on Object {
      return (admitted: false, scope: null);
    }
  }

  Future<T> _refresh<T extends Object>({
    required Object selector,
    required Server server,
    required Future<void> Function() checkCurrent,
    required Future<T> Function() fetch,
    required void Function(T, Duration) onCached,
    required T? Function(T, Set<String>) project,
    bool Function(T)? allowSnapshot,
  }) async {
    final scope = _scope(server);
    if (scope == null) return _runFetch(server, fetch);
    final gateway = server.gatewayEnabled || NerdVpnAccess.supports(server)
        ? _gateway(server)
        : null;
    final key = (scope, selector);
    final token = _refreshes[key] = Object();
    final capture = _PageCapture(this, server);
    bool owns() => identical(_refreshes[key], token);
    bool current() => owns() && _scope(server) == scope;
    void finish() {
      if (owns()) _refreshes.remove(key);
    }

    Future<void> preview(_GatewayScope? verified) async {
      final entry = _entries[key];
      if (entry == null) return;
      await checkCurrent();
      if (!current() || capture.hasReply || !capture.active) return;
      final now = _now();
      if (entry.value is T &&
          entry.gateway == verified &&
          !now.isBefore(entry.saved) &&
          now.isBefore(entry.until)) {
        if (project(entry.value as T, entry.playlists) case final copy?) {
          onCached(copy, entry.until.difference(now));
        }
      } else {
        _remove(key);
      }
    }

    var checkingGateway = false;
    try {
      if (gateway == null) {
        await preview(null);
      } else if (_entries.containsKey(key)) {
        // Run the read-only native check alongside the ordinary refresh.
        // A live response takes precedence over the cached preview.
        unawaited(gateway.then((access) async {
          if (access.admitted) await preview(access.scope);
        }).catchError((Object _) {}));
      }
      final result = await _runFetch(server, fetch, capture: capture);
      await checkCurrent();
      if (!owns()) return result;
      _remove(key);
      final until = capture.until;
      if (!current() ||
          capture.blocked ||
          until == null ||
          !_now().isBefore(until) ||
          allowSnapshot?.call(result) == false) {
        return result;
      }

      void remember(_GatewayScope? verified) {
        if (current() && _now().isBefore(until)) {
          if (project(result, capture.publicPlaylists) case final safe?) {
            _store(key, safe, until, capture.publicPlaylists, verified);
          }
        }
      }

      if (gateway == null) {
        remember(null);
      } else {
        checkingGateway = true;
        Future<void> verifyAndRemember() async {
          try {
            final before = await gateway;
            if (!before.admitted || !current()) return;
            final after = await _gateway(server);
            // The live page has already passed the caller's operation check.
            // Its UI can finish that operation before this local proof arrives.
            if (after == before) remember(after.scope);
          } on Object {
            // An optional snapshot has no effect on a completed live read.
          } finally {
            finish();
          }
        }

        unawaited(verifyAndRemember());
      }
      return result;
    } catch (_) {
      if (owns()) _remove(key);
      rethrow;
    } finally {
      if (!checkingGateway) finish();
    }
  }

  Future<T> _runFetch<T>(Server server, Future<T> Function() fetch,
      {_PageCapture? capture}) async {
    final operation = capture ?? _PageCapture(this, server);
    try {
      return await runZoned(fetch, zoneValues: {_captureKey: operation});
    } finally {
      operation.active = false;
    }
  }

  _PageCapture? _capture(Server? server) {
    final capture = Zone.current[_captureKey];
    return capture is _PageCapture &&
            capture.active &&
            identical(capture.owner, this) &&
            capture.server == server
        ? capture
        : null;
  }

  bool isRefreshing(Server? server) => _capture(server) != null;

  void observe(Server? server, Response response,
      ({bool allowed, Duration? maxAge}) Function() policy) {
    final capture = _capture(server);
    if (capture == null || capture.blocked) return;
    capture.hasReply = true;
    final until = _deadline(response, policy);
    if (until == null || !capture.accept(response, until)) {
      capture.blocked = true;
    }
  }

  void noteSearchRows(Server? server, List<Object?> rows) {
    final capture = _capture(server);
    if (capture == null || capture.blocked || rows.length > _maximumRows) {
      return;
    }
    for (final row in rows) {
      if (row
          case {
            'type': 'playlist',
            'playlistId': final String id,
            'isListed': true,
          }) {
        capture.publicPlaylists.add(id.startsWith('VL') ? id.substring(2) : id);
      }
    }
  }

  DateTime? _deadline(Response response,
      ({bool allowed, Duration? maxAge}) Function() readPolicy) {
    final headers = response.headers;
    final control = headers['cache-control']?.toLowerCase() ?? '';
    if (response.statusCode != 200 ||
        control.contains('private') ||
        headers['pragma']?.toLowerCase().contains('no-cache') == true ||
        headers.containsKey('set-cookie')) {
      return null;
    }
    final policy = readPolicy();
    if (!policy.allowed) return null;
    final now = _now();
    final age = int.tryParse(headers['age']?.trim() ?? '0');
    if (age == null || age < 0 || age >= 86400) return null;
    var apparent = Duration(seconds: age);
    if (headers['date'] case final date?) {
      try {
        final dateAge = now.difference(HttpDate.parse(date));
        if (dateAge > apparent) apparent = dateAge;
      } on Object {
        return null;
      }
    }
    final Duration freshness;
    if (control.contains('max-age')) {
      freshness = (policy.maxAge ?? Duration.zero) -
          (apparent - Duration(seconds: age));
    } else if (headers.containsKey('expires')) {
      freshness = policy.maxAge ?? Duration.zero;
    } else {
      freshness = _defaultFreshness - apparent;
    }
    return freshness <= Duration.zero
        ? null
        : now
            .add(freshness < _maximumFreshness ? freshness : _maximumFreshness);
  }

  void _store(_PageKey key, Object value, DateTime until, Set<String> playlists,
      _GatewayScope? gateway) {
    while (_entries.length >= _maximumPages) {
      _remove(_entries.keys.first);
    }
    final entry = _PageSnapshot(
        value, _now(), until, Set.unmodifiable(playlists), gateway);
    _entries[key] = entry;
    entry.timer = Timer(until.difference(entry.saved), () {
      if (identical(_entries[key], entry)) _remove(key);
    });
    if (!_listening) {
      musicHistoryPrivacyRevision.addListener(clear);
      _listening = true;
    }
  }

  void _remove(_PageKey key) {
    _entries.remove(key)?.timer.cancel();
    if (_entries.isEmpty && _listening) {
      musicHistoryPrivacyRevision.removeListener(clear);
      _listening = false;
    }
  }

  void clear() {
    for (final entry in _entries.values) {
      entry.timer.cancel();
    }
    _entries.clear();
    _refreshes.clear();
    if (_listening) {
      musicHistoryPrivacyRevision.removeListener(clear);
      _listening = false;
    }
  }

  static MusicCatalogSearchPage? _searchSnapshot(
      MusicCatalogSearchPage page, Server server, Set<String> publicPlaylists) {
    if (page.hits.length > _maximumRows) return null;
    final hits = <MusicCatalogSearchHit>[];
    for (final hit in page.hits) {
      switch (hit) {
        case MusicCatalogSongHit(:final track):
          if (_publicTrack(track)) {
            hits.add(MusicCatalogSongHit(_track(track, server)));
          }
        case MusicCatalogArtistHit(:final artist):
          hits.add(MusicCatalogArtistHit(_artist(artist, server)));
        case MusicCatalogAlbumHit(:final album):
          if (publicPlaylists.contains(album.id)) {
            hits.add(MusicCatalogAlbumHit(_album(album, server)));
          }
        case MusicCatalogPlaylistHit(:final playlist):
          if (playlist.id.startsWith('PL') &&
              publicPlaylists.contains(playlist.id)) {
            hits.add(MusicCatalogPlaylistHit(MusicPlaylist(
                id: playlist.id,
                title: playlist.title,
                author: playlist.author,
                thumbnails: _images(playlist.thumbnails, server))));
          }
      }
    }
    return hits.isEmpty
        ? null
        : MusicCatalogSearchPage(
            hits: List.unmodifiable(hits),
            rawKeys: List.unmodifiable(hits.map((hit) => hit.key)));
  }

  static MusicCollection? _collectionSnapshot(
      MusicCollection page, Server server) {
    if (page.isListed != true ||
        !page.loadingComplete ||
        page.tracks.length > _maximumRows ||
        page.tracks.any((track) => !_publicCollectionTrack(track, server))) {
      return null;
    }
    return MusicCollection(
      id: page.id,
      title: page.title,
      artists: List.unmodifiable(page.artists),
      artistLinks: List.unmodifiable(
          page.artistLinks.map((artist) => _artist(artist, server))),
      playlistAuthor: page.playlistAuthor,
      thumbnails: _images(page.thumbnails, server),
      tracks:
          List.unmodifiable(page.tracks.map((track) => _track(track, server))),
      videoCount: page.videoCount,
      updated: page.updated,
      isListed: true,
    );
  }

  static MusicArtistPage? _artistSnapshot(MusicArtistPage page, Server server) {
    if (page.songs.length + (page.topicRecentUploads?.length ?? 0) >
        _maximumRows) {
      return null;
    }
    return MusicArtistPage(
      artist: _artist(page.artist, server),
      songs: List.unmodifiable(
          page.songs.where(_publicTrack).map((track) => _track(track, server))),
      topicRecentUploads: page.topicRecentUploads == null
          ? null
          : List.unmodifiable(page.topicRecentUploads!
              .where(_publicTrack)
              .map((track) => _track(track, server))),
      loadsUploadsSeparately: page.loadsUploadsSeparately,
    );
  }

  static bool _publicTrack(MusicTrack track) =>
      track.isListed == true &&
      track.watchSource == null &&
      track.versionOrigin == null &&
      track.paid != true &&
      track.premium != true &&
      musicVideoAllowed(track.toVideo());

  static bool _publicCollectionTrack(MusicTrack track, Server server) {
    final source = track.watchSource;
    return track.isListed != false &&
        (source == null ||
            source.isProvisionalPlaylistOrigin &&
                source.asBound() == WatchVideoAccount.fromServer(server)) &&
        track.versionOrigin == null &&
        track.paid != true &&
        track.premium != true &&
        musicVideoAllowed(track.toVideo());
  }

  static MusicTrack _track(MusicTrack track, Server server) {
    final handle = channelHandleFromAuthorUrl(track.uploaderChannelUrl);
    return MusicTrack(
        videoId: track.videoId,
        title: track.title,
        artists: List.unmodifiable(track.artists),
        artistCredits: List.unmodifiable(track.artistCredits),
        uploaderChannelId: track.uploaderChannelId,
        uploaderChannelUrl: handle == null
            ? null
            : Uri(pathSegments: ['', '@$handle']).toString(),
        uploaderName: track.uploaderName,
        albumId: track.albumId,
        albumTitle: track.albumTitle,
        durationSeconds: track.durationSeconds,
        playlistIndex: track.playlistIndex,
        playlistIndexId: track.playlistIndexId,
        thumbnails: _images(track.thumbnails, server),
        videoThumbnails: _images(track.videoThumbnails, server),
        isArtTrack: track.isArtTrack,
        isListed: track.isListed);
  }

  static MusicArtist _artist(MusicArtist artist, Server server) => MusicArtist(
      id: artist.id,
      name: artist.name,
      thumbnails: _images(artist.thumbnails, server));

  static MusicAlbum _album(MusicAlbum album, Server server) => MusicAlbum(
      id: album.id,
      title: album.title,
      artists: List.unmodifiable(album.artists),
      artistLinks: List.unmodifiable(
          album.artistLinks.map((artist) => _artist(artist, server))),
      thumbnails: _images(album.thumbnails, server));

  static List<ImageObject> _images(List<ImageObject> images, Server server) =>
      List.unmodifiable([
        for (final image in images.take(8))
          if (_artwork(image, server) case final safe?) safe,
      ]);

  static ImageObject? _artwork(ImageObject image, Server server) {
    final candidate = invidiousImageUrl(image.url, server);
    final uri = candidate == null ? null : Uri.tryParse(candidate);
    if (uri == null ||
        uri.hasQuery ||
        uri.hasFragment ||
        uri.userInfo.isNotEmpty ||
        !_artworkPath.hasMatch(uri.path)) {
      return null;
    }
    return ImageObject(image.quality, uri.path, image.width, image.height);
  }
}

final class _PageCapture {
  static const _maximumBytes = 4 * 1024 * 1024;
  final MusicPageCache owner;
  final Server server;
  final publicPlaylists = <String>{};
  DateTime? until;
  int _bytes = 0;
  bool active = true;
  bool blocked = false;
  bool hasReply = false;

  _PageCapture(this.owner, this.server);

  bool accept(Response response, DateTime deadline) {
    _bytes += response.bodyBytes.length;
    final previous = until;
    if (previous == null || deadline.isBefore(previous)) {
      until = deadline;
    }
    return _bytes <= _maximumBytes;
  }
}

final class _PageSnapshot {
  final Object value;
  final DateTime saved;
  final DateTime until;
  final Set<String> playlists;
  final _GatewayScope? gateway;
  late final Timer timer;

  _PageSnapshot(
      this.value, this.saved, this.until, this.playlists, this.gateway);
}
