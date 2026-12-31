import 'dart:async';
import 'dart:collection';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:flutter/foundation.dart';
import 'package:html/parser.dart' as html;
import 'package:http/http.dart' as http;
import 'package:http/http.dart';
import 'package:clipious/player/dash_manifest_resolver.dart';
import 'package:clipious/player/media_source.dart';
import 'package:clipious/player/watch_dash_manifest.dart';
import 'package:clipious/channels/models/channel_sort_by.dart';
import 'package:clipious/extensions.dart';
import 'package:clipious/globals.dart';
import 'package:clipious/playlists/models/local_playlist_entries.dart';
import 'package:clipious/playlists/models/playlist.dart';
import 'package:clipious/playlists/models/playlist_reference.dart';
import 'package:clipious/playlists/services/playlist_library_service.dart';
import 'package:clipious/search/models/search_date.dart';
import 'package:clipious/search/models/search_duration.dart';
import 'package:clipious/search/models/search_results.dart';
import 'package:clipious/search/models/search_sort_by.dart';
import 'package:clipious/search/models/search_type.dart';
import 'package:clipious/settings/models/db/settings.dart';
import 'package:clipious/settings/models/db/video_filter.dart';
import 'package:clipious/settings/models/errors/cannot_add_server_error.dart';
import 'package:clipious/settings/models/errors/instance_connection_probe_failure.dart';
import 'package:clipious/settings/models/errors/invidious_service_error.dart';
import 'package:clipious/settings/models/errors/missing_software_key.dart';
import 'package:clipious/utils/request_cookies.dart';
import 'package:clipious/utils/invidious_image.dart' show isDeArrowThumbnailUrl;
import 'package:clipious/player/models/backend_playback.dart';
import 'package:clipious/player/models/audio_stream_sources.dart';
import 'package:clipious/player/models/music_playback_trace.dart';
import 'package:clipious/player/models/music_startup_budget.dart';
import 'package:clipious/player/models/playback_instance_fallback.dart';
import 'package:clipious/network/activity_instance_route.dart';
import 'package:clipious/network/playback_network_handoff.dart';
import 'package:clipious/settings/models/instance_activity_preferences.dart'
    show InstanceActivityPreferences;
import 'package:clipious/player/models/playback_recovery.dart';
import 'package:clipious/player/models/watch_audio_track.dart';
import 'package:clipious/utils/video_post_processing.dart';
import 'package:clipious/videos/models/db/history_video_cache.dart';
import 'package:clipious/videos/models/db/progress.dart';
import 'package:clipious/videos/models/caption.dart';
import 'package:clipious/videos/models/dearrow.dart';
import 'package:clipious/videos/models/dislike.dart';
import 'package:clipious/videos/models/sponsor_segment.dart';
import 'package:clipious/videos/models/user_feed.dart';
import 'package:clipious/videos/models/video.dart';
import 'package:clipious/videos/models/video_transcript.dart';
import 'package:logging/logging.dart';
import 'package:uuid/uuid.dart';
import 'package:sembast/sembast.dart';
import 'package:videre_proxy/videre_proxy.dart'
    show MusicOpeningState, PlaybackCache;

import 'channels/models/channel.dart';
import 'channels/models/channel_playlists.dart';
import 'channels/models/channel_videos.dart';
import 'content_filter/community_models.dart' show channelIdFromAuthorUrl;
import 'http_overrides.dart';
import 'comments/models/video_comments.dart';
import 'comments/services/watch_comment_pages.dart';
import 'music/models/deleted_music_playlist.dart';
import 'music/models/music_recording_replacement.dart';
import 'music/models/music_version_origin.dart';
import 'music/services/cached_music.dart'
    show ReusedMusicAudio, musicCacheOwnerDescriptor, reuseCachedMusicAudio;
import 'music/services/music_availability_history.dart';
import 'player/models/music_audio_quality.dart';
import 'music/services/music_video_match.dart'
    show automaticMusicCandidate, hasIncompleteMusicMetadata, musicVideoAllowed;
import 'music/services/music_library_service.dart';
import 'music/services/music_page_cache.dart';
import 'music/services/music_playlist_covers.dart';
import 'music/models/device_playlist_track.dart';
import 'notifications/models/db/subscription_notifications.dart';
import 'network/content_link.dart';
import 'network/media_companion.dart';
import 'network/native_proxy_http_client.dart';
import 'network/network_proxy.dart';
import 'network/origin_scoped_http_client.dart';
import 'network/gateway_context.dart';
import 'network/gateway_http_client.dart';
import 'network/gateway_session_bridge.dart';
import 'network/http_request_cancellation.dart';
import 'network/nerdvpn_access.dart';
import 'network/youtube_privacy.dart';
import 'recommendations/subscription_revision.dart';
import 'subscription_management/services/subscription_roster_cache.dart';
import 'settings/services/gateway_auth.dart';
import 'settings/services/media_companion_probe.dart';
import 'search/models/search_suggestion.dart';
import 'settings/models/db/server.dart';
import 'subscription_management/models/subscription.dart';
import 'subscription_management/services/subscription_account.dart';
import 'videos/models/sponsor_segment_types.dart';
import 'videos/models/music_metadata.dart';
import 'videos/models/watch_video_selection.dart';
import 'videos/services/watch_history.dart';
import 'utils/interfaces/db.dart';
import 'utils/sembast_sqflite_database.dart';

part 'music/services/prepared_music_metadata.dart';
part 'music/services/recent_music_metadata.dart';
part 'videos/services/watch_details.dart';

const urlGetVideo = '/api/v1/videos/:id';
const urlGetTranscript = '/api/v1/transcripts/:id';
const urlGetCaptions = '/api/v1/captions/:id';
const urlGetTrending = '/api/v1/trending';
const urlGetPopular = '/api/v1/popular';
const urlGetUserFeed = '/api/v1/auth/feed';
const urlSearchSuggestions = '/api/v1/search/suggestions';
const urlSearch = '/api/v1/search';
const urlResolveContent = '/api/v1/resolveurl';
const urlStats = '/api/v1/stats';
const urlGetSubscriptions = '/api/v1/auth/subscriptions';
const urlAddDeleteSubscriptions = '/api/v1/auth/subscriptions/:ucid';
const urlGetComments = '/api/v1/comments/:id';
const urlGetChannel = '/api/v1/channels/:id';
const urlGetChannelVideos = '/api/v1/channels/:id/videos';
const urlGetChannelSearch = '/api/v1/channels/:id/search';
const urlGetChannelStreams = '/api/v1/channels/:id/streams';
const urlGetChannelShorts = '/api/v1/channels/:id/shorts';
const urlGetSponsorSegments = 'https://sponsor.ajay.app/api/skipSegments';
const urlGetDeArrow = 'https://sponsor.ajay.app/api/branding?videoID=:id';
const urlGetUserPlaylists = '/api/v1/auth/playlists';
const urlGetUserPlaylist = '/api/v1/auth/playlists/:id';
const urlPostUserPlaylists = '/api/v1/auth/playlists';
const urlGetChannelPlaylists = '/api/v1/channels/:id/playlists';
const urlGetChannelReleases = '/api/v1/channels/:id/releases';
const urlPostUserPlaylistVideo = '/api/v1/auth/playlists/:id/videos';
const urlDeleteUserPlaylist = '/api/v1/auth/playlists/:id';
const urlDeleteUserPlaylistVideo = '/api/v1/auth/playlists/:id/videos/:index';
const urlGetPublicPlaylist = '/api/v1/playlists/:id';
const urlGetMix = '/api/v1/mixes/:id';
const urlGetDislikes = 'https://returnyoutubedislikeapi.com/votes?videoId=';
const urlGetClearHistory = '/api/v1/auth/history';
const urlAddDeleteHistory = '/api/v1/auth/history/:id';

/// The caller owns the visible lifetime of an interactive video load.
class VideoLoadObserver {
  final bool Function() isCurrent;
  final void Function() onRetry;

  /// Signals that the owner may have retired. A shared read continues while
  /// another admitted observer still needs it.
  final Listenable? admissionChanges;
  final bool playbackOnly;
  final bool restrictedWatch;
  final bool directWatch;

  /// Opts initial Watch playback into an independent, deferred details load.
  /// The caller can start it once playback progresses or settles.
  final void Function(WatchDetailsLoader)? onWatchDetails;

  /// A direct link has no public listing proof until the full response arrives.
  final void Function(WatchDetailsLoader)? onDirectWatchBranding;

  /// An exact confirmed Watch selection may carry its ready decoder metadata.
  final Video? Function(BackendPlayback request)? preparedWatch;

  /// Runs at the first dispatch of a fresh interactive read and reports
  /// whether a matching browse read is still pending. The optional cleanup
  /// runs when this read settles or a competing response wins.
  final void Function()? Function(bool racingBrowse)? onFreshRequest;

  /// Public Music selections can join a lookup. An initial queue prefetch
  /// can consume a ready response. Retries and route changes read afresh.
  final bool usePreparedMusic;
  final bool useRecentMusic;

  const VideoLoadObserver(
      {required this.isCurrent,
      required this.onRetry,
      this.playbackOnly = false,
      this.restrictedWatch = false,
      this.directWatch = false,
      this.onWatchDetails,
      this.onDirectWatchBranding,
      this.preparedWatch,
      this.usePreparedMusic = false,
      this.useRecentMusic = false,
      this.onFreshRequest,
      this.admissionChanges});
}

/// Shares the active occurrence's default-network evidence with its metadata
/// reads. Background preparation never inherits a foreground retry allowance.
class PlaybackNetworkMetadataScope {
  static PlaybackNetworkMetadataScope? get current {
    if (MusicStartupBudget.speculative) return null;
    final scope = Zone.current[PlaybackNetworkMetadataScope]
        as PlaybackNetworkMetadataScope?;
    return scope?._retired == true ? null : scope;
  }

  final PlaybackNetworkHandoff handoff;
  final Object occurrence;
  final bool Function() isCurrent;
  final Set<Object> _checkedErrors = HashSet.identity();
  bool _retired = false;

  void retire() => _retired = true;

  PlaybackNetworkMetadataScope(this.handoff, this.occurrence, this.isCurrent);

  T run<T>(T Function() operation) => runZoned(operation, zoneValues: {
        PlaybackNetworkMetadataScope: this,
      });

  Future<bool> waitForRecentTransition() =>
      handoff.waitForRecentTransition(occurrence, isCurrent);

  Future<bool> shouldRefresh(Object error) async {
    if (error is! TimeoutException &&
        error is! SocketException &&
        error is! HttpException &&
        error is! http.ClientException) {
      return false;
    }
    if (!_checkedErrors.add(error)) return false;
    final result = await handoff.recover(
        occurrence: occurrence, transportFailure: true, isCurrent: isCurrent);
    switch (result) {
      case PlaybackNetworkRecovery.retry:
        return true;
      case PlaybackNetworkRecovery.offline:
        throw const PlaybackNetworkOffline();
      case PlaybackNetworkRecovery.stale:
        throw _MetadataCancelled();
      case PlaybackNetworkRecovery.inProgress:
        throw const PlaybackNetworkRecoveryInProgress();
      case PlaybackNetworkRecovery.unchanged:
        return false;
    }
  }
}

class _RefreshMetadataAfterNetworkHandoff implements Exception {
  const _RefreshMetadataAfterNetworkHandoff();
}

enum _MetadataRetry { sameRoute, preferAlternate, none }

typedef _SelectedMetadataFailover = ({
  bool Function() canAdvance,
  Duration? Function() softDeadline,
  Duration? Function() coldHeaderDeadline,
  void Function()? recordOutage,
  bool trackMusicBody,
  _WatchMetadataHedge? watchHedge,
});

typedef _WatchMetadataReply = ({
  Video video,
  BackendPlayback? backup,
  Map<String, dynamic>? details,
});

enum _WatchPlaybackAvailability { playable, blockedOrigin, missing }

class _InvalidVideoMetadata extends InvidiousServiceError {
  _InvalidVideoMetadata(int status)
      : super(
            'The server returned incomplete or invalid video details. '
            'Try again later or choose another server.',
            statusCode: status);
}

bool _isInvalidWatchMetadata(Object error) =>
    error is FormatException ||
    error is _InvalidVideoMetadata &&
        (error.statusCode ?? 0) >= 200 &&
        (error.statusCode ?? 0) < 300;

/// A single public Watch backup may start after a soft deadline. Keep both
/// reads admitted until one returns usable metadata, or the primary refuses
/// access. The losing observer retires before it can publish a late result.
class _WatchMetadataHedge {
  final Future<_WatchMetadataReply?> Function() loadBackup;
  final _WatchPlaybackAvailability Function(_WatchMetadataReply) availability;
  final void Function(Server) restoreUnusedBackup;
  final changes = ValueNotifier(false);
  final _winner = Completer<_WatchMetadataReply>();
  bool started = false;
  bool _backupFinished = false;
  bool _primaryBlockedBackup = false;
  bool _retainUnusedBackup = false;
  _WatchMetadataReply? _backup;
  _WatchMetadataReply? _primary;
  (Object, StackTrace)? _primaryFailure;

  _WatchMetadataHedge({
    required this.loadBackup,
    required this.availability,
    required this.restoreUnusedBackup,
  });

  bool get current => !_winner.isCompleted;

  void _restoreIfUnused(_WatchMetadataReply? reply) {
    final server = reply?.backup?.server;
    if (_retainUnusedBackup && server != null) restoreUnusedBackup(server);
  }

  void _complete(_WatchMetadataReply reply) {
    if (!current) return;
    _retainUnusedBackup = reply.backup == null;
    _restoreIfUnused(_backup);
    _winner.complete(reply);
    changes.value = true;
  }

  void _fail(Object error, StackTrace stack) {
    if (!current) return;
    _retainUnusedBackup = canOfferRecordingBackupFor(error);
    _restoreIfUnused(_backup);
    _winner.completeError(error, stack);
    changes.value = true;
  }

  void _settle() {
    if (!current) return;
    if (_backup != null && !_primaryBlockedBackup) {
      _complete(_backup!);
    } else if (_backupFinished) {
      if (_primary case final reply?) {
        _complete(reply);
      } else if (_primaryFailure case (final error, final stack)) {
        _fail(error, stack);
      }
    }
  }

  void holdBackup(bool blocked) {
    _primaryBlockedBackup = blocked;
    _settle();
  }

  void start() {
    if (started || !current) return;
    started = true;
    unawaited(Future<_WatchMetadataReply?>.sync(loadBackup).then((reply) {
      final usable = reply != null &&
          availability(reply) == _WatchPlaybackAvailability.playable;
      if (!current) {
        if (usable) _restoreIfUnused(reply);
        return;
      }
      _backupFinished = true;
      if (usable) _backup = reply;
      _settle();
    }, onError: (Object _, StackTrace __) {
      if (!current) return;
      _backupFinished = true;
      _settle();
    }));
  }

  Future<_WatchMetadataReply> race(Future<_WatchMetadataReply> primary) {
    unawaited(primary.then((reply) {
      if (!current) return;
      if (!started ||
          reply.video.hasRestrictedWatchVisibility ||
          reply.video.isUpcoming == true ||
          availability(reply) != _WatchPlaybackAvailability.missing) {
        _complete(reply);
      } else {
        _primary = reply;
        _primaryBlockedBackup = false;
        _settle();
      }
    }, onError: (Object failure, StackTrace stack) {
      if (!current) return;
      final error =
          failure is _AdvanceSelectedMetadata ? failure.cause : failure;
      if (!started ||
          error is PrivateRecordingPlaceholder ||
          !isPlaybackMetadataRetryable(error) &&
              !_isInvalidWatchMetadata(error)) {
        _fail(failure, stack);
      } else {
        _primaryFailure = (failure, stack);
        _primaryBlockedBackup = false;
        _settle();
      }
    }));
    return _winner.future;
  }
}

/// A slow foreground read was interrupted while another route was available.
class _MetadataSoftTimeout extends TimeoutException {
  _MetadataSoftTimeout(Duration duration)
      : super('The selected metadata route is slow.', duration);
}

class _AdvanceSelectedMetadata implements Exception {
  final Object cause;

  const _AdvanceSelectedMetadata(this.cause);
}

/// The foreground read settled before its already-dispatched browse peer.
class _RetiredBrowseResponse implements Exception {
  const _RetiredBrowseResponse();
}

class _MetadataCancelled extends StateError {
  _MetadataCancelled() : super('The metadata load was cancelled.');
}

typedef _VideoMetadata = ({
  Video video,
  int httpStatus,
  bool authorVerified,
  DateTime? reusableUntil,
  DateTime? recentUntil,
  Map<String, dynamic>? watchDetails,
});

_VideoMetadata _musicMetadataFromPrepared(Video video) => (
      video: video,
      httpStatus: 200,
      authorVerified: false,
      reusableUntil: null,
      recentUntil: null,
      watchDetails: null,
    );

typedef _SubscriptionScope = ({
  IDbClient database,
  String profile,
  int session,
  int revision,
  String? preference,
  int proxyRevision,
  Server server,
});

typedef _SubscriptionRoute = ({
  IDbClient owner,
  _SubscriptionScope scope,
  bool Function() current,
  Future<void> Function(Server) check,
});

typedef _SubscriptionList = ({List<Subscription> entries, Set<String> ids});

class _SubscriptionRead {
  final _SubscriptionScope scope;
  final superseded = Completer<_SubscriptionList?>();
  late final Future<_SubscriptionList?> result;

  _SubscriptionRead(this.scope);
}

/// A recommendations reader and a Subscriptions reader can share the HTTP
/// response. Either may independently lose permission while the other waits.
class _AccountFollowRead {
  final readers = <Future<void> Function()>{};
  late final Future<Response> response;
  void Function(Future<void> Function())? _checkJoiningReader;

  void join(Future<void> Function() reader) {
    readers.add(reader);
    _checkJoiningReader?.call(reader);
  }

  Future<void> checkBeforeSend() async {
    if (readers.isEmpty) throw StateError('The follow lookup ended.');
    final admitted = Completer<void>();
    var checking = 0;
    Object failure = StateError('The follow lookup ended.');
    StackTrace? failureStack;
    Future<void> check(Future<void> Function() reader) async {
      checking++;
      try {
        await reader();
        if (!admitted.isCompleted && readers.contains(reader)) {
          admitted.complete();
        }
      } catch (error, trace) {
        failure = error;
        failureStack = trace;
      } finally {
        if (--checking == 0 && !admitted.isCompleted) {
          admitted.completeError(failure, failureStack);
        }
      }
    }

    _checkJoiningReader = check;
    try {
      for (final reader in readers.toList()) {
        unawaited(check(reader));
      }
      await admitted.future;
    } finally {
      _checkJoiningReader = null;
    }
  }
}

class _InteractiveVideoRequest {
  _InteractiveVideoRequest(this.cancellable);

  final bool cancellable;
  final _observers = <({VideoLoadObserver observer, bool music}), int>{};
  final musicUnavailable = Completer<InvidiousServiceError>();
  final abandoned = Completer<void>();
  HttpRequestCancellation? _transport;
  VoidCallback? onAbandoned;

  bool get hasAbandoned => abandoned.isCompleted;

  Iterable<VideoLoadObserver> get observers => _observers.keys
      .where((entry) => !entry.music || !musicUnavailable.isCompleted)
      .map((entry) => entry.observer);

  void add(VideoLoadObserver observer, {required bool music}) => _observers
      .update((observer: observer, music: music), (count) => count + 1,
          ifAbsent: () => 1);

  void remove(VideoLoadObserver observer, {required bool music}) {
    final key = (observer: observer, music: music);
    final count = _observers[key];
    if (count == null) return;
    if (count == 1) {
      _observers.remove(key);
    } else {
      _observers[key] = count - 1;
    }
  }

  Future<T> read<T>(Future<T> Function() request) async {
    if (hasAbandoned) throw const HttpRequestCancelled();
    if (!cancellable) return request();
    final transport = _transport = HttpRequestCancellation();
    final releaseParent =
        HttpRequestCancellation.current?.onCancel(transport.cancel);
    try {
      return await transport.run(request);
    } finally {
      releaseParent?.call();
      if (identical(_transport, transport)) _transport = null;
    }
  }

  void abortTransport() => _transport?.cancel();

  void abandon() {
    if (!cancellable || hasAbandoned) return;
    abandoned.complete();
    abortTransport();
    onAbandoned?.call();
  }

  late final Future<_VideoMetadata> result;
  bool retrying = false;

  bool get hasActiveObserver => observers.any((observer) {
        try {
          return observer.isCurrent();
        } on Object {
          return false;
        }
      });

  void announceRetry() {
    retrying = true;
    for (final observer in observers.toSet()) {
      if (observer.isCurrent()) observer.onRetry();
    }
  }
}

/// The original positions and payloads needed to undo one bulk removal.
class LocalPlaylistRemovalUndo {
  final PlaylistReference _source;
  final List<String> _originalOrder;
  final Map<String, Video> _removed;

  LocalPlaylistRemovalUndo._(this._source, this._originalOrder, this._removed);
}

// The account owns this brief history across catalog and Service instances.
// Never retain credentials, queries, or a database after its owner goes away.
final class _NerdCatalogPacing {
  DateTime? retryAt;
  DateTime? nextRead;

  Duration reserve(DateTime now) {
    // Space concurrent Discover workers even when the server answers quickly.
    // This is a local pacing interval, not an assumed server quota.
    const interval = Duration(seconds: 2);
    final next = nextRead;
    final start = next != null && next.isAfter(now) ? next : now;
    final delay = start.difference(now);
    // Do not leave a backlog beyond the catalog GET's 15-second deadline.
    if (delay >= const Duration(seconds: 15)) {
      throw InvidiousServiceError('Music discovery is busy. Try again later.',
          retryAfter: delay);
    }
    nextRead = start.add(interval);
    return delay;
  }

  void defer(DateTime now, Duration? delay) {
    // A missing or malformed delay gets the existing speculative backoff.
    final until = now.add(delay ?? const Duration(seconds: 30));
    if (retryAt == null || until.isAfter(retryAt!)) retryAt = until;
  }
}

class Service {
  final log = Logger('Service');
  final Client httpClient;
  final bool _usesDefaultTransport;
  late final _mediaMetadataClient = NativeProxyHttpClient();
  late final Client _sameOriginClient =
      OriginScopedHttpClient(httpClient, sameOriginOnly: true);
  Client _instanceReader(Future<void> Function()? beforeRedirect) =>
      beforeRedirect == null
          ? _sameOriginClient
          : OriginScopedHttpClient(httpClient,
              sameOriginOnly: true, beforeRedirect: beforeRedirect);
  late final dashManifestResolver = DashManifestResolver(httpClient);
  final DateTime Function() _now;
  late BackendHealth _backendHealth = BackendHealth(now: _now);
  BackendHealth get backendHealth => _backendHealth;
  final Future<void> Function(Duration) _wait;
  final _getRequests = <Object, Future<Response>>{};
  final _interactiveVideoRequests = <(
    String,
    Server,
    Object,
    int,
    bool,
    _MetadataRetry,
    ActivityInstanceRoute?,
    bool,
    Object?,
    Object?
  ),
      _InteractiveVideoRequest>{};
  final _browseCache = <String, ({DateTime expires, Response response})>{};
  final _preparedMusic = <String, _MusicDetail>{};
  final _recentMusic = <String, _RecentMusicDetail>{};
  late final musicPages =
      MusicPageCache(now: _now, sessionRevision: () => _sessionRevision);
  int _recentMusicRequest = 0;
  VoidCallback? _clearRecentMusicOnPrivacyChange;
  bool _preloadingMusic = false;
  static final _subscriptionRevalidationRequired = RegExp(
      r'(?:^|,)\s*(?:no-cache\b|max-age\s*=\s*"?0+"?\s*(?=,|$))',
      caseSensitive: false);
  _SubscriptionRead? _subscriptionRead;
  int _rosterRequest = 0;
  final _rosterReplies = <(String, String), int>{};
  final _accountFollowReads = <(_SubscriptionScope, int), _AccountFollowRead>{};
  ({
    _SubscriptionScope scope,
    DateTime expires,
    _SubscriptionList list
  })? _subscriptionMembership;
  int _subscriptionWriteRevision = 0;
  static final _shortPreviewVideoId = RegExp(r'^[A-Za-z0-9_-]{11}$');
  static const _shortPreviewConcurrency = 3;
  static const _shortPreviewCacheSize = 192;
  final _shortPreviewDurations = <(IDbClient, Server, int, String), int>{};
  final _shortPreviewRequests = <Future<void>>{};
  final _recordingCooldowns =
      <(Object, String, String), ({DateTime started, Duration delay})>{};
  // A successful full Watch response can prove that an instance needs
  // this exact projection omitted. Never cache a recording or its URLs.
  final _watchFullResponseUntil =
      <(Server, _PlaybackMetadataProjection, int), DateTime>{};
  // The same directive can reach the reader at headers and at decoded error.
  final _recordingRetryUntil = Expando<DateTime>();
  final _musicSearchOrigins = <String,
      ({
    IDbClient owner,
    int proxyRevision,
    int preferenceRevision,
    String connection,
    DateTime observed,
    bool verified,
  })>{};
  int _sessionRevision = 0;
  (IDbClient, String, String, WatchVideoAccount?, String?)? _commentSelection;
  int _commentVisit = 0;
  int _mountedCommentsRevision = 0;

  /// Changes when instance-scoped requests and caches are retired.
  int get sessionRevision => _sessionRevision;
  Future<void> _localPlaylistWrite = Future.value();
  final Map<String, int> _authenticationAttempts = {};
  final Map<String, Future<Server>> _keyMigrations = {};
  String _accountKey(Server server) =>
      jsonEncode([server.profileId, server.accountId]);
  int _beginAuthentication(Server server) => _authenticationAttempts
      .update(_accountKey(server), (value) => value + 1, ifAbsent: () => 1);

  Future<Server?> _storeCredentials(Server original, int generation,
      {String? authToken,
      String? sidCookie,
      bool? gatewayEnabled,
      bool clearApiKeyHeader = false}) async {
    final database = db;
    final owner = database.forProfile(original.profileId);
    bool unchanged(Server? saved) =>
        saved != null &&
        saved.url == original.url &&
        saved.authToken == original.authToken &&
        saved.sidCookie == original.sidCookie &&
        (_authenticationAttempts[_accountKey(original)] ?? 0) == generation;
    Server updated(Server saved) => saved.copyWith(
        authToken: authToken,
        sidCookie: sidCookie,
        gatewayEnabled: gatewayEnabled ?? saved.gatewayEnabled,
        customHeaders: clearApiKeyHeader
            ? (Map<String, String>.from(saved.customHeaders)
              ..removeWhere((name, _) => NerdVpnAccess.isKeyHeader(name)))
            : saved.customHeaders);
    final Server? result;
    if (owner is SembastSqfDb) {
      result = await owner.db.transaction((txn) async {
        final record = owner.serversStore.record(original.accountId);
        final data = await record.get(txn);
        final saved = data == null ? null : Server.fromJson(data);
        if (!unchanged(saved)) return null;
        final result = updated(saved!);
        await record.put(txn, result.toJson());
        return result;
      });
    } else {
      final saved = owner.getAccount(original.accountId);
      if (!unchanged(saved)) return null;
      result = updated(saved!);
      await owner.upsertServer(result);
    }
    if (result != null && identical(database, db)) {
      SubscriptionAccount.credentialsChanged(database, original, result);
      PlaylistLibraryService.credentialsChanged(database, original, result);
    }
    return result;
  }

  void clearSessionCaches({bool keepMountedComments = false}) {
    _sessionRevision++;
    if (!keepMountedComments) {
      _mountedCommentsRevision++;
      _commentSelection = null;
    }
    _backendHealth.retire();
    _backendHealth = BackendHealth(now: _now);
    _getRequests.clear();
    for (final request in _interactiveVideoRequests.values) {
      request.abandon();
    }
    _interactiveVideoRequests.clear();
    _watchFullResponseUntil.clear();
    _speculativeFailures.clear();
    _musicSearchOrigins.clear();
    for (final id in _preparedMusic.keys.toList()) {
      _removeMusicDetail(id);
    }
    _clearRecentMusicDetails();
    musicPages.clear();
    _browseCache.clear();
    _rosterReplies.clear();
    _clearSubscriptionReads();
    _shortPreviewDurations.clear();
  }

  Service(
      {Client? httpClient,
      DateTime Function()? now,
      Future<void> Function(Duration)? wait})
      // Android's worker transport already scopes redirects natively, with a
      // single timeout for the entire chain rather than one timeout per hop.
      : httpClient = _scopedClient(httpClient),
        _usesDefaultTransport = httpClient == null,
        _now = now ?? DateTime.now,
        _wait = wait ?? Future<void>.delayed;

  static Client _scopedClient([Client? client]) =>
      client is NativeProxyHttpClient
          ? client
          : OriginScopedHttpClient(client ?? http.Client());

  Future<Set<String>> findMediaCompanions(Server server,
      {required bool Function() isCurrent}) async {
    final database = db;
    final owner = database.forProfile(server.profileId);
    final revision = _sessionRevision;
    final proxy = NetworkProxy.instance.config;
    bool sessionCurrent() =>
        isCurrent() &&
        identical(db, database) &&
        database.profileId == server.profileId &&
        revision == _sessionRevision &&
        !NetworkProxy.instance.isChanging &&
        identical(proxy, NetworkProxy.instance.config);
    if (!sessionCurrent()) throw StateError('Media host check cancelled');
    // Secure key import can remove a legacy header from this account.
    // Compare the prepared connection with the saved record after migration.
    final prepared = await preparePlaybackServer(serverOverride: server);
    final connection = BackendPlayback(prepared);
    Server? currentAccount() {
      if (!sessionCurrent()) return null;
      final saved = owner.getAccount(server.accountId);
      return saved != null && connection.matchesConnection(saved)
          ? saved
          : null;
    }

    bool current() => currentAccount() != null;

    final Video video;
    try {
      video = await _getScopedVideoMetadata(setupSampleVideoId, prepared, () {
        if (!current()) throw StateError('Media host check cancelled');
      });
    } catch (_) {
      final saved = currentAccount();
      if (saved != null) {
        final candidates = knownMediaCompanionCandidates(saved);
        if (candidates.isNotEmpty) return candidates;
      }
      rethrow;
    }
    return _probeMediaCompanions(prepared, video,
        isCurrent: current, reportUnavailable: true);
  }

  Future<Set<String>> discoverMediaCompanionsForSetup(
          Server server, Video video, {required bool Function() isCurrent}) =>
      _probeMediaCompanions(server, video,
          isCurrent: isCurrent, reportUnavailable: false);

  Future<Set<String>> _probeMediaCompanions(Server server, Video video,
      {required bool Function() isCurrent,
      required bool reportUnavailable}) async {
    // The foreground transport can own and abort its optional request without
    // closing the main service's pool. Preserve injected and worker routing.
    final owned = _usesDefaultTransport ? _scopedClient() : null;
    try {
      return await discoverSetupMediaCompanions(
          server, video, owned ?? httpClient,
          isCurrent: isCurrent, reportUnavailable: reportUnavailable);
    } finally {
      owned?.close();
    }
  }

  Duration? _retryAfter(http.BaseResponse response) =>
      retryAfterDelay(response.headers['retry-after']);

  Duration? retryAfterDelay(String? header) {
    final value = header?.trim();
    if (value == null) return null;
    final seconds =
        RegExp(r'^\d+$').hasMatch(value) ? int.tryParse(value) : null;
    if (seconds != null) {
      final delay = Duration(seconds: seconds);
      return seconds >= 0 && delay.inSeconds == seconds ? delay : null;
    }
    try {
      final delay = HttpDate.parse(value).difference(_now());
      return delay.isNegative ? Duration.zero : delay;
    } catch (_) {
      // HttpDate also throws HttpException/RangeError for malformed input.
      return null;
    }
  }

  // Background reads defer during a sustained outage. A deliberate selection
  // can still test the route, subject to any server-issued Retry-After.
  final _speculativeFailures =
      <(Object, String, String, String), ({int count, DateTime until})>{};

  // A server-issued Retry-After applies to every URL alias at this origin.
  // Keep the selected proxy and profile distinct. The speculative outage
  // counter below also distinguishes accounts for its heuristic backoff.
  (Object, String, String)? _recordingCooldownScope(Server server) {
    final origin = _recordingOrigin(server);
    return origin == null
        ? null
        : (NetworkProxy.instance.config, server.profileId, origin);
  }

  (Object, String, String, String)? _speculativeMusicScope(Server server) {
    final origin = _recordingOrigin(server);
    return origin == null
        ? null
        : (
            NetworkProxy.instance.config,
            server.profileId,
            server.accountId,
            origin
          );
  }

  /// Only call after an admitted, current, same-instance media read.
  void rememberMusicMediaCooldown(Server server, Duration delay) {
    _rememberRecordingCooldown(
        server,
        InvidiousServiceError('Music stream deferred.',
            statusCode: 429, retryAfter: delay));
  }

  static final _nerdCatalog =
      Expando<Map<(Object, String, String, String), _NerdCatalogPacing>>();

  _NerdCatalogPacing? _nerdPacing(Server server, {bool create = false}) {
    if (!isNerdVpnUrl(server.url)) return null;
    final key = _speculativeMusicScope(server);
    if (key == null) return null;
    if (!create) return _nerdCatalog[db]?[key];
    final accounts = _nerdCatalog[db] ??= {};
    final now = _now();
    accounts.removeWhere((_, value) =>
        value.nextRead?.isAfter(now) != true &&
        value.retryAt?.isAfter(now) != true);
    return accounts.putIfAbsent(key, _NerdCatalogPacing.new);
  }

  Duration? musicSpeculationCooldown(Server server) {
    var retry = recordingRetryCooldown(server);
    final advice = _nerdPacing(server)?.retryAt?.difference(_now());
    if (advice != null && advice > (retry ?? Duration.zero)) retry = advice;
    final failure = _speculativeFailures[_speculativeMusicScope(server)];
    if (failure == null || failure.count < 2) return retry;
    final remaining = failure.until.difference(_now());
    return remaining > (retry ?? Duration.zero) ? remaining : retry;
  }

  void _observeSpeculativeResult((Object, String, String, String)? key,
      ({int count, DateTime until})? recent, int status, Duration? retryAfter) {
    if (key == null) return;
    if (status >= 200 && status < 300 && recent == _speculativeFailures[key]) {
      _speculativeFailures.remove(key);
    }
    if ((const {502, 503, 504}.contains(status) || status == 429) &&
        retryAfter == null) {
      final now = _now();
      _speculativeFailures
          .removeWhere((_, previous) => !previous.until.isAfter(now));
      final previous = _speculativeFailures.remove(key);
      if (_speculativeFailures.length >= 64) {
        _speculativeFailures.remove(_speculativeFailures.keys.first);
      }
      _speculativeFailures[key] = (
        count: status == 429 ? 2 : (previous?.count ?? 0) + 1,
        until: now.add(const Duration(seconds: 30)),
      );
    }
  }

  Future<Response> _readInstance(
      ServerRequest request, Future<void> Function()? beforeRedirect,
      {void Function()? onDispatch,
      bool playbackMetadata = false,
      void Function(http.BaseResponse, bool provisional)? beforeBody,
      VoidCallback? onSuccessBodyChunk,
      void Function(Response)? beforeResponse}) async {
    final budget = MusicStartupBudget.current;
    final speculative = MusicStartupBudget.speculative;
    final server = request.server;
    // A completed public detail GET can leave the same Android socket ready
    // for Media3. Header-sensitive races must still see refusals immediately,
    // before the native bridge has buffered the complete JSON response.
    final sharePool = playbackMetadata &&
        beforeBody == null &&
        _usesDefaultTransport &&
        NetworkProxy.instance.nativePolicyReady &&
        request.canShareMediaConnection;
    Client reader(Future<void> Function()? check) => sharePool
        ? OriginScopedHttpClient(_mediaMetadataClient,
            sameOriginOnly: true, beforeRedirect: check)
        : _instanceReader(check);
    final headers = sharePool
        ? {...request.headers, 'User-Agent': MyHttpOverrides.userAgent}
        : request.headers;
    if ((!speculative &&
            budget == null &&
            beforeResponse == null &&
            beforeBody == null) ||
        server == null) {
      MusicPlaybackTrace.event(MusicPlaybackStage.request,
          cache: MusicPlaybackCache.network);
      final client = reader(beforeRedirect);
      onDispatch?.call();
      // An explicit retry remains a fresh request. Only background work
      // inherits NerdVPN's guidance, including from a foreground search.
      final watch = server != null && isNerdVpnUrl(server.url);
      final owner = watch ? db : null;
      final revision = _sessionRevision;
      final key = watch ? _speculativeMusicScope(server) : null;
      final account =
          owner?.forProfile(server!.profileId).getAccount(server.accountId);
      final response = await client.get(request.uri, headers: headers);
      if (response.statusCode == 429 &&
          watch &&
          identical(owner, db) &&
          revision == _sessionRevision &&
          !NetworkProxy.instance.isChanging &&
          key == _speculativeMusicScope(server) &&
          owner!.forProfile(server.profileId).getAccount(server.accountId) ==
              account) {
        _nerdPacing(server, create: true)?.defer(_now(), _retryAfter(response));
      }
      musicPages.observe(
          server, response, () => _responseCachePolicy(response));
      beforeResponse?.call(response);
      MusicPlaybackTrace.event(MusicPlaybackStage.httpResponse,
          status: response.statusCode);
      return response;
    }
    final key = _speculativeMusicScope(server);
    final recent = _speculativeFailures[key];
    final owner = db;
    final profile = owner.profileId;
    final accountOwner = owner.forProfile(server.profileId);
    final account = accountOwner.getAccount(server.accountId);
    final revision = _sessionRevision;
    void checkScope() {
      if (!identical(db, owner) ||
          owner.profileId != profile ||
          NetworkProxy.instance.isChanging ||
          revision != _sessionRevision ||
          key != _speculativeMusicScope(server) ||
          accountOwner.getAccount(server.accountId) != account) {
        throw StateError('The Music request connection changed.');
      }
    }

    void reserve() {
      checkScope();
      final delay = speculative
          ? musicSpeculationCooldown(server)
          : recordingRetryCooldown(server);
      if (delay != null) throw RecordingRetryCooldown(delay);
      budget?.reserveRequest();
      MusicPlaybackTrace.event(MusicPlaybackStage.request,
          cache: MusicPlaybackCache.network);
    }

    if (speculative &&
        !playbackMetadata &&
        MusicPlaybackTrace.role == MusicRequestRole.browse &&
        isNerdVpnUrl(server.url)) {
      final cooldown = musicSpeculationCooldown(server);
      if (cooldown != null) throw RecordingRetryCooldown(cooldown);
      final delay = _nerdPacing(server, create: true)?.reserve(_now());
      if (delay != null && delay > Duration.zero) {
        await _wait(delay);
        HttpRequestCancellation.current?.throwIfCancelled();
        await beforeRedirect?.call();
      }
    }
    reserve();
    final client = reader(() async {
      await beforeRedirect?.call();
      reserve();
    });
    onDispatch?.call();
    final nerdVpn = isNerdVpnUrl(server.url);
    DateTime? retryUntil;
    Future<Response> receive() async {
      final outgoing = http.Request('GET', request.uri)
        ..headers.addAll(headers);
      final head = beforeBody == null
          ? await client.send(outgoing)
          : await GatewayHttpClient.withMusicResponseHeaders(
              () => client.send(outgoing), (status, url, headers) {
              try {
                checkScope();
              } on StateError {
                return;
              }
              // The signed gateway can inspect/recover its body internally
              // before returning a final response stream to the API client.
              beforeBody(
                  Response('', status,
                      request: http.Request('GET', url), headers: headers),
                  true);
            });
      try {
        // A valid directive applies even if this body is about to be
        // cancelled. Retired accounts must never cool down their successors.
        checkScope();
        final status = head.statusCode;
        if (status == 429 || status == 503) {
          final delay = _retryAfter(head);
          if (status == 429 && nerdVpn) {
            _nerdPacing(server, create: true)?.defer(_now(), delay);
          }
          if (delay != null) retryUntil = _now().add(delay);
          if (status == 429 || !nerdVpn) {
            _rememberRecordingCooldown(
                server,
                InvidiousServiceError('Music request deferred.',
                    statusCode: status, retryAfter: delay),
                observedUntil: retryUntil);
          }
        }
        beforeBody?.call(head, false);
      } catch (_) {
        await head.stream.listen(null).cancel();
        rethrow;
      }
      if (onSuccessBodyChunk != null &&
          head.statusCode >= 200 &&
          head.statusCode < 300) {
        final bytes = await http.ByteStream(head.stream.map((chunk) {
          if (chunk.isNotEmpty) onSuccessBodyChunk();
          return chunk;
        })).toBytes();
        return Response.bytes(bytes, head.statusCode,
            request: head.request,
            headers: head.headers,
            isRedirect: head.isRedirect,
            persistentConnection: head.persistentConnection,
            reasonPhrase: head.reasonPhrase);
      }
      return Response.fromStream(head);
    }

    final pending = receive();
    final response = budget == null
        ? await pending
        : await pending.timeout(budget.remaining, onTimeout: () {
            HttpRequestCancellation.current?.cancel();
            throw const MusicStartupBudgetExceeded();
          });
    checkScope();
    _recordingRetryUntil[response] = retryUntil;
    final status = response.statusCode;
    final retryAfter = _retryAfter(response);
    try {
      beforeResponse?.call(response);
    } catch (_) {
      // NerdVPN's gateway 503s do not cool down the instance. A late reply
      // otherwise skips metadata decoding, so classify only this directive.
      if (nerdVpn && status == 503 && retryAfter != null) {
        try {
          _handleResponse(response, logRoute: urlGetVideo);
        } on InvidiousServiceError catch (error) {
          if (!error.isGatewayAccessFailure) {
            _rememberRecordingCooldown(server, error,
                observedUntil: retryUntil);
          }
        }
      }
      rethrow;
    }
    musicPages.observe(server, response, () => _responseCachePolicy(response));
    MusicPlaybackTrace.event(MusicPlaybackStage.httpResponse, status: status);
    _observeSpeculativeResult(key, recent, status, retryAfter);
    return response;
  }

  Future<Response> _sendGet(ServerRequest request,
      {Future<void> Function()? beforeRequest}) async {
    if (beforeRequest != null) await beforeRequest();
    var response = await _readInstance(request, beforeRequest);
    if (response.statusCode == 429 && !isNerdVpnUrl(request.uri.toString())) {
      final delay = _retryAfter(response);
      // A long server cooldown belongs in the UI, not a hidden retry loop.
      if (delay != null && delay <= const Duration(seconds: 2)) {
        HttpRequestCancellation.current?.throwIfCancelled();
        MusicStartupBudget.current?.checkRequestAfter(delay);
        if (delay > Duration.zero) await _wait(delay);
        HttpRequestCancellation.current?.throwIfCancelled();
        if (beforeRequest != null) await beforeRequest();
        response = await _readInstance(request, beforeRequest);
      }
    }
    return response;
  }

  Future<Response> _get(ServerRequest request,
      {bool cache = false,
      bool coalesce = false,
      Server? sharedPlaybackOwner,
      Object? coalescingScope,
      Future<void> Function()? beforeRequest}) async {
    final key = request._cacheKey;
    final freshCatalogRead = musicPages.isRefreshing(request.server);
    if (cache && !freshCatalogRead) {
      _browseCache.removeWhere((_, entry) => !entry.expires.isAfter(_now()));
      final cached = _browseCache[key];
      if (cached != null) {
        if (beforeRequest != null) await beforeRequest();
        MusicPlaybackTrace.event(MusicPlaybackStage.metadata,
            cache: MusicPlaybackCache.browseCache);
        return cached.response;
      }
    }
    Future<Response> send({bool individuallyOwned = false}) {
      const timeout = Duration(seconds: 15);
      final parent = individuallyOwned ? HttpRequestCancellation.current : null;
      if (beforeRequest == null && parent == null) {
        return _sendGet(request).timeout(timeout);
      }
      // A catalog operation can own several parallel GETs. Expiring this
      // one must neither cancel its siblings nor close the shared client.
      final transport = parent == null ? null : HttpRequestCancellation();
      final detach =
          transport == null ? null : parent?.onCancel(transport.cancel);
      var expired = false;
      Future<Response> read() => _sendGet(request, beforeRequest: () async {
            await beforeRequest?.call();
            if (expired) throw TimeoutException('Request expired.');
          });
      final response = transport?.run(read) ?? read();
      return response.timeout(timeout, onTimeout: () {
        expired = true;
        transport?.cancel();
        throw TimeoutException('Request expired.');
      }).whenComplete(() => detach?.call());
    }

    // Operation-specific cancellation must not govern another caller. Plain
    // playback reads share the same saved account and connection lifetime.
    if (freshCatalogRead ||
        beforeRequest != null && sharedPlaybackOwner == null) {
      return send(individuallyOwned: sharedPlaybackOwner == null);
    }
    if (coalesce || cache) {
      // Share only the HTTP work. Each caller decodes and applies its settings.
      final ownerKey = sharedPlaybackOwner == null
          ? key
          : (
              key,
              sharedPlaybackOwner,
              db,
              NetworkProxy.instance.config,
              _sessionRevision,
              coalescingScope
            );
      final admission = MusicStartupBudget.requestScope;
      final requestKey = admission == null ? ownerKey : (ownerKey, admission);
      return _getRequests.putIfAbsent(requestKey, () {
        late final Future<Response> pending;
        pending = send().whenComplete(() {
          if (identical(_getRequests[requestKey], pending)) {
            _getRequests.remove(requestKey);
          }
        });
        return pending;
      });
    }
    return _sendGet(request);
  }

  bool _mayRetainResponse(Response response) =>
      !(response.headers['cache-control'] ?? '')
          .toLowerCase()
          .contains('no-store');

  void _cacheBrowse(ServerRequest request, Response response, Iterable results,
      int revision) {
    if (revision != _sessionRevision ||
        results.isEmpty ||
        response.statusCode != 200 ||
        (response.headers['content-type'] ?? '')
            .toLowerCase()
            .contains('html') ||
        !_mayRetainResponse(response)) {
      return;
    }
    // Store only successfully decoded browsing data, never playback URLs.
    _browseCache.putIfAbsent(
        request._cacheKey,
        () => (
              expires: _now().add(const Duration(seconds: 15)),
              response: response
            ));
    if (_browseCache.length > 20) _browseCache.remove(_browseCache.keys.first);
  }

  String urlFormatForLog(Uri? uri) {
    if (uri?.path.endsWith(urlSearchSuggestions) == true) {
      return urlSearchSuggestions;
    }
    return kDebugMode ? uri.toString() : '${uri?.replace(host: 'xxxxxxxxxx')}';
  }

  bool _looksLikeJson(String body, String contentType) {
    return contentType.contains('json') ||
        body.startsWith('{') ||
        body.startsWith('[');
  }

  dynamic _decodeJsonResponse(
    String body,
    String contentType,
    int statusCode,
  ) {
    if (body.isEmpty || !_looksLikeJson(body, contentType)) return null;

    try {
      return jsonDecode(body);
    } on FormatException {
      if (statusCode >= 200 && statusCode < 300) {
        throw InvidiousServiceError(
          'The server returned malformed JSON',
          statusCode: statusCode,
        );
      }
      return null;
    }
  }

  String _errorMessage(dynamic json, bool isHtml, int statusCode) {
    if (json is Map && json['error'] != null) {
      return json['error'].toString();
    }
    if (isHtml) {
      return 'The reverse proxy returned HTML instead of Invidious JSON';
    }
    return 'Request failed with HTTP $statusCode';
  }

  dynamic handleResponse(Response response) => _handleResponse(response);

  dynamic _handleResponse(Response response,
      {bool privateSuggestion = false, String? logRoute}) {
    final body = utf8
        .decode(response.bodyBytes, allowMalformed: response.statusCode >= 400)
        .trim();
    final contentType = response.headers['content-type']?.toLowerCase() ?? '';
    final isSuccessful =
        response.statusCode >= 200 && response.statusCode < 300;
    final isHtml = contentType.contains('html') || body.startsWith('<');

    // Redirect targets can carry signed queries or private path segments.
    // Keep the original API route available for diagnostics.
    final publicRoute = privateSuggestion ? urlSearchSuggestions : logRoute;
    final safeRoute = publicRoute ??
        (MusicPlaybackTrace.role == null ? null : 'Music request');
    final routeForLog = safeRoute == null
        ? '${response.request?.method} ${urlFormatForLog(response.request?.url)}'
        : 'GET $safeRoute';
    log.info('Response from $routeForLog, status: ${response.statusCode}');

    final json = _decodeJsonResponse(
      body,
      contentType,
      response.statusCode,
    );
    final errorCode =
        !privateSuggestion && json is Map && json['error'] is String
            ? json['error'] as String
            : null;
    final isGatewayResponse = response.request != null &&
        isNerdVpnUrl(response.request!.url.toString());
    final retryAfter = _retryAfter(response);
    final retryAfterIsInvalid =
        response.headers.containsKey('retry-after') && retryAfter == null;

    if (response.statusCode == 429) {
      final seconds =
          retryAfter == null ? null : (retryAfter.inMilliseconds / 1000).ceil();
      throw InvidiousServiceError(
        seconds != null && seconds > 0
            ? 'Too many requests. Try again in $seconds seconds.'
            : 'Too many requests. Try again later.',
        statusCode: 429,
        responseWasHtml: isHtml,
        retryAfter: retryAfter,
        retryAfterIsInvalid: retryAfterIsInvalid,
        errorCode: errorCode,
        isGatewayResponse: isGatewayResponse,
      );
    }

    if (!isSuccessful) {
      final message = _errorMessage(
          publicRoute != null ? null : json, isHtml, response.statusCode);

      log.severe(MusicPlaybackTrace.role == null
          ? message
          : 'HTTP ${response.statusCode}');
      throw InvidiousServiceError(
        message,
        statusCode: response.statusCode,
        responseWasHtml: isHtml,
        retryAfter: retryAfter,
        retryAfterIsInvalid: retryAfterIsInvalid,
        errorCode: errorCode,
        isGatewayResponse: isGatewayResponse,
      );
    }

    if (body.isEmpty) return null;
    if (json != null) return json;

    if (isHtml) {
      throw InvidiousServiceError(
        'The reverse proxy returned HTML instead of Invidious JSON',
        statusCode: response.statusCode,
        responseWasHtml: true,
      );
    }

    throw InvidiousServiceError(
        publicRoute != null
            ? 'Expected a JSON response.'
            : 'Expected JSON but received '
                '${contentType.isEmpty ? 'an unknown content type' : contentType}',
        statusCode: response.statusCode);
  }

  Future<ServerRequest> buildRequest(String baseUrl,
          {Map<String, String>? pathParams,
          Map<String, String?>? query,
          bool authenticated = false,
          String accept = 'application/json',
          bool forceJson = false,
          Server? serverOverride}) =>
      _buildRequest(baseUrl,
          pathParams: pathParams,
          query: query,
          authenticated: authenticated,
          accept: accept,
          forceJson: forceJson,
          serverOverride: serverOverride);

  Future<ServerRequest> _buildRequest(String baseUrl,
      {Map<String, String>? pathParams,
      Map<String, String?>? query,
      bool authenticated = false,
      String accept = 'application/json',
      bool forceJson = false,
      bool migrateNerdVpnKey = true,
      Server? serverOverride}) async {
    try {
      final selected = serverOverride ?? await db.getCurrentlySelectedServer();
      final server =
          migrateNerdVpnKey ? await _migrateNerdVpnKey(selected) : selected;
      // Stored accounts can predate the address normalization in setup.
      final base = baseUrl.startsWith('/')
          ? server.url.replaceFirst(RegExp(r'/+$'), '')
          : server.url;
      String url = '$base$baseUrl';

      pathParams?.forEach((key, value) {
        url = url.replaceAll(key, value);
      });

      var uri = Uri.parse(url);
      final queryParameters = <String, dynamic>{
        ...uri.queryParametersAll,
        for (final entry in query?.entries ?? <MapEntry<String, String?>>[])
          if (entry.value != null) entry.key: entry.value,
        // Playback stays on Invidious even for profiles/backups that used to
        // disable media proxying. There is no direct YouTube transport mode.
        'local': 'true',
      };
      final companion =
          baseUrl == urlGetVideo ? selectedChocolateMooCompanion(server) : null;
      if (companion != null) {
        // Explicit selection bypasses ChocolateMoo's shared metadata cache.
        queryParameters['companion'] = companion.toString();
      }
      if (queryParameters.isNotEmpty) {
        uri = uri.replace(queryParameters: queryParameters);
      }
      if (baseUrl == urlSearch || baseUrl == urlGetVideo) {
        log.info('calling $baseUrl');
      } else if (MusicPlaybackTrace.role != null) {
        log.info('calling Music request');
      } else {
        final logUri =
            baseUrl == urlGetChannelSearch || baseUrl == urlResolveContent
                ? uri.replace(query: '')
                : uri;
        log.info('calling ${urlFormatForLog(logUri)}');
      }

      var headers = Map<String, String>.from(server.customHeaders);
      if (!headers.keys.any((name) => name.toLowerCase() == 'accept')) {
        headers['Accept'] = accept;
      }

      if (authenticated) {
        for (final header in getAuthenticationHeaders(server).entries) {
          if (header.key.toLowerCase() == 'cookie') {
            headers = mergeRequestCookies(headers, header.value);
          } else {
            headers[header.key] = header.value;
          }
        }
      }

      if (forceJson) {
        headers['Content-Type'] = 'application/json';
      }

      return ServerRequest(
          uri: uri,
          headers: gatewayContextHeaders(
              profileId: server.profileId,
              accountId: server.accountId,
              serverUrl: server.url,
              targetUrl: uri.toString(),
              headers: headers),
          server: server);
    } catch (err) {
      log.severe(
          'Couldn\'t build url',
          const {urlSearchSuggestions, urlSearch, urlGetVideo}.contains(baseUrl)
              ? null
              : err);
      rethrow;
    }
  }

  /// Resolve opaque YouTube identifiers through the captured instance only.
  /// The original address is a query value, never a network destination.
  Future<ContentLink?> resolveContentLink(ContentLink link,
      {required Server server, bool Function()? isCurrent}) async {
    final owner = db;
    final profileId = owner.profileId;
    final revision = _sessionRevision;
    final proxy = NetworkProxy.instance.config;
    bool current() =>
        isCurrent?.call() != false &&
        identical(owner, db) &&
        owner.profileId == profileId &&
        revision == _sessionRevision &&
        !NetworkProxy.instance.isChanging &&
        identical(proxy, NetworkProxy.instance.config);
    if (!current()) return null;
    final source = Uri.tryParse(link.id);
    final instance = Uri.tryParse(server.url);
    if (link.kind != ContentLinkKind.unresolved ||
        source == null ||
        source.scheme != 'https' ||
        !youtubeHosts.contains(source.host) ||
        source.userInfo.isNotEmpty ||
        source.port != 443 ||
        ContentLink.parse(source)?.kind != ContentLinkKind.unresolved ||
        instance == null ||
        !const {'http', 'https'}.contains(instance.scheme) ||
        instance.host.isEmpty ||
        instance.userInfo.isNotEmpty ||
        isOfficialYoutubeUrl(instance)) {
      return null;
    }
    try {
      final request = await buildRequest(urlResolveContent,
          query: {'url': link.id},
          authenticated: hasHistoryAccount(server),
          serverOverride: server);
      if (!current()) return null;
      final get = http.Request('GET', request.uri)..followRedirects = false;
      get.headers.addAll(request.headers);
      final response = await _sameOriginClient
          .send(get)
          .then(Response.fromStream)
          .timeout(const Duration(seconds: 15));
      if (!current() || response.statusCode != 200) return null;
      // Do not log a resolver response: its URL and error body may echo a
      // person's original address. Only validated identifiers leave here.
      return ContentLink.fromResolution(
          link, jsonDecode(utf8.decode(response.bodyBytes)));
    } on Exception {
      // Not every instance implements resolution or can resolve every page.
      // Let the caller keep the user inside Videre with its landing fallback.
      return null;
    }
  }

  /// Normalize stored credentials before a caller freezes its playback route.
  /// Migration keeps the original server snapshot and may not admit a newer
  /// account, profile, session, or proxy configuration while it is pending.
  Future<Server> preparePlaybackServer({Server? serverOverride}) async {
    final owner = db;
    final profileId = owner.profileId;
    final sessionRevision = _sessionRevision;
    final proxy = NetworkProxy.instance.config;
    bool current() =>
        identical(db, owner) &&
        owner.profileId == profileId &&
        _sessionRevision == sessionRevision &&
        !NetworkProxy.instance.isChanging &&
        identical(NetworkProxy.instance.config, proxy);
    final selected = serverOverride ?? await owner.getCurrentlySelectedServer();
    if (!current()) throw StateError('The playback connection changed.');
    final server = await _migrateNerdVpnKey(selected);
    if (!current()) throw StateError('The playback connection changed.');
    if (serverOverride == null) {
      final selectedNow = await owner.getCurrentlySelectedServer();
      if (!current() ||
          !BackendPlayback(server).matchesConnection(selectedNow)) {
        throw StateError('The playback connection changed.');
      }
    }
    return server;
  }

  /// Discovery inspects categories without enriching the video or its related
  /// videos. Keep its bounded lookup budget entirely on the selected instance.
  Future<Video> getDiscoveryVideoMetadata(String videoId,
          {required Server serverOverride,
          bool Function()? isCurrent,
          Future<void> Function()? beforeRequest,
          void Function(bool)? onAuthorVerified}) =>
      _getDiscoveryVideoMetadata(videoId,
          serverOverride: serverOverride,
          isCurrent: isCurrent,
          beforeRequest: beforeRequest,
          onAuthorVerified: onAuthorVerified,
          singleAttempt: false);

  /// The audio preflight needs at most one metadata read on its admitted account.
  Future<Video> getMusicRecommendationMetadata(String videoId,
          {required Server serverOverride,
          required bool Function() isCurrent}) =>
      _getDiscoveryVideoMetadata(videoId,
          serverOverride: serverOverride,
          isCurrent: isCurrent,
          singleAttempt: true);

  bool canRetainMusicRequest(Video song) =>
      song.musicMetadata != null &&
      isKnownPublicRecording(song) &&
      musicVideoAllowed(song) &&
      song.playbackSourceId == null &&
      db.getDownloadByVideoId(song.videoId) == null;

  /// Keep only this song's dispatched metadata request through the switch
  /// from background checks to selection. Playback still admits its own
  /// route and consumes an eligible response at most once.
  VoidCallback? retainMusicRecommendation(Video song,
      {required bool Function() isCurrent}) {
    final detail = _preparedMusic[song.videoId];
    final lookup = detail?.browse;
    if (detail == null ||
        lookup == null ||
        !lookup.recommendation ||
        lookup.selected != null ||
        detail.claimed ||
        !lookup.canAcceptResponse ||
        !isCurrent() ||
        !canRetainMusicRequest(song)) {
      return null;
    }
    lookup.selected = isCurrent;
    return () {
      lookup.selected = null;
      if (!lookup.done.isCompleted &&
          identical(_preparedMusic[song.videoId], detail)) {
        _removeMusicDetail(song.videoId);
      }
    };
  }

  Future<Video> _getDiscoveryVideoMetadata(String videoId,
      {required Server serverOverride,
      bool Function()? isCurrent,
      Future<void> Function()? beforeRequest,
      void Function(bool)? onAuthorVerified,
      required bool singleAttempt}) async {
    final owner = db;
    final profileId = owner.profileId;
    final revision = _sessionRevision;
    final proxy = NetworkProxy.instance.config;
    bool current() =>
        isCurrent?.call() != false &&
        identical(owner, db) &&
        owner.profileId == profileId &&
        revision == _sessionRevision &&
        !NetworkProxy.instance.isChanging &&
        identical(proxy, NetworkProxy.instance.config);
    final server = await preparePlaybackServer(serverOverride: serverOverride);
    final route = BackendPlayback(server);
    Future<void> check() async {
      if (!current()) throw StateError('The discovery connection changed.');
      await beforeRequest?.call();
      final saved = owner.getAccount(server.accountId);
      if (!current() ||
          server.profileId != profileId ||
          saved == null ||
          !route.matchesConnection(saved)) {
        throw StateError('The discovery connection changed.');
      }
    }

    await check();
    if (singleAttempt) {
      // A visible row can win the race with Discover's background check.
      // Its response may also supply the cache writer for this probe.
      final existing = _preparedMusic[videoId];
      final browse = existing?.browse;
      if (existing != null &&
          existing.shareWithProbe &&
          !existing.claimed &&
          browse != null &&
          !browse.recommendation &&
          browse.canAcceptResponse &&
          existing.isFresh(_now(), _musicDetailScope(server))) {
        await browse.waitForResponse();
        await check();
        if (existing.claimed ||
            !identical(existing, _preparedMusic[videoId]) ||
            !existing.isFresh(_now(), _musicDetailScope(server))) {
          throw const HttpRequestCancelled();
        }
      }
      HttpRequestCancellation.current?.throwIfCancelled();
      final delay = musicSpeculationCooldown(server);
      if (delay != null) throw RecordingRetryCooldown(delay);
      final prepared = _discoveryDetailForProbe(videoId, server);
      if (prepared != null) return prepared;
    }
    final detail =
        _beginMusicDetail(videoId, server, shareWithProbe: !singleAttempt);
    try {
      if (singleAttempt && detail != null && MusicStartupBudget.speculative) {
        return await _readRecommendationForHandoff(
            videoId, server, detail, current, check);
      }
      late final Video video;
      try {
        video = await _getVideoMetadata(videoId, server,
            preparingMusic: detail,
            beforeRequest: check, onAuthorVerified: (value) {
          detail?.discoveryAuthorVerified = value;
          onAuthorVerified?.call(value);
        },
            rejectPrivatePlaceholder: singleAttempt,
            metadataRetry:
                singleAttempt ? _MetadataRetry.none : _MetadataRetry.sameRoute);
      } finally {
        await check();
      }
      _offerMusicDetail(detail, video);
      return video;
    } catch (_) {
      if (detail != null && identical(_preparedMusic[videoId], detail)) {
        _removeMusicDetail(videoId);
      }
      rethrow;
    }
  }

  /// Match a browse opening to the one still-admitted metadata response.
  /// A URL or recording ID on its own cannot establish byte identity.
  PreparedMusicSource? musicOpeningSource(String id,
      {Video? response, Video? selection}) {
    final detail = _preparedMusic[id];
    if (detail == null ||
        !detail.hasOpening(_now(), _musicDetailScope(detail.scope.$5)) ||
        (selection != null &&
            (selection.videoId != id || !canRetainMusicRequest(selection))) ||
        (response != null && !identical(response, detail.video))) {
      return null;
    }
    return detail.handoffSource;
  }

  /// A focused public row can prepare its first Music metadata request.
  /// [onDispatch] can veto the first HTTP dispatch, after local cache checks.
  /// [canHandoff] allows the existing response to finish under selection
  /// feedback. [isCurrent] still gates the actual request and every redirect.
  Future<void> preloadMusicMetadata(Video entry,
          {required bool Function() isCurrent,
          bool Function()? onDispatch,
          bool Function()? canHandoff,
          void Function(Video, Server)? onPrepared,
          Listenable? admissionChanges}) =>
      MusicStartupBudget.speculate(() => MusicPlaybackTrace.withRole(
          MusicRequestRole.prefetch,
          () => _preloadMusicDetail(entry, isCurrent, onDispatch, canHandoff,
              onPrepared, admissionChanges)));

  /// A failed preview/open must not seed a later tap. An obsolete decoder
  /// cannot remove newer details for the same recording.
  void discardPreparedMusic(Video video) {
    final source = video.playbackSourceId;
    if (source != null &&
        identical(_preparedMusic[video.videoId]?.source, source)) {
      _removeMusicDetail(video.videoId);
    }
    _discardRecentMusicDetail(video);
  }

  /// Promote freshly fetched details only after the current audio advances.
  void confirmRecentMusicMetadata(Video video) {
    final detail = _recentMusic[video.videoId];
    final route = video.playbackConnection ?? video.backendPlayback;
    if (detail == null || !identical(detail.source, video.playbackSourceId)) {
      return;
    }
    if (!_recentMusicDetailIsCurrent(detail, route) ||
        !isKnownPublicRecording(video)) {
      _removeRecentMusicDetail(video.videoId);
      return;
    }
    detail.confirmed = true;
  }

  /// Resolve the exact duration for a visible Shorts preview on its instance.
  Future<int?> getShortPreviewDuration(String videoId,
      {Server? expectedServer, bool Function()? isCurrent}) async {
    if (!_shortPreviewVideoId.hasMatch(videoId)) return null;
    final owner = db;
    final profile = owner.profileId;
    final revision = _sessionRevision;
    final proxy = NetworkProxy.instance;
    final proxyRevision = proxy.revision;
    bool current() =>
        isCurrent?.call() != false &&
        identical(owner, db) &&
        owner.profileId == profile &&
        revision == _sessionRevision &&
        !proxy.isChanging &&
        proxy.revision == proxyRevision;
    try {
      if (!current()) return null;
      final selected = await owner.getCurrentlySelectedServer();
      if (!current() ||
          selected.profileId != profile ||
          (expectedServer != null &&
              (!BackendPlayback(expectedServer).matchesConnection(selected) ||
                  expectedServer.gatewayEnabled != selected.gatewayEnabled))) {
        return null;
      }
      final server = await preparePlaybackServer(serverOverride: selected);
      final route = BackendPlayback(server);
      void check() {
        final saved = owner.getAccount(server.accountId);
        if (!current() ||
            saved == null ||
            !saved.inUse ||
            saved.gatewayEnabled != server.gatewayEnabled ||
            !route.matchesConnection(saved)) {
          throw StateError('The Shorts preview connection changed.');
        }
      }

      final key = (owner, server, proxyRevision, videoId);
      while (true) {
        check();
        final cached = _shortPreviewDurations[key];
        if (cached != null) return cached;
        if (_shortPreviewRequests.length < _shortPreviewConcurrency) break;
        await Future.any(_shortPreviewRequests);
      }
      final finished = Completer<void>();
      _shortPreviewRequests.add(finished.future);
      try {
        var cacheable = false;
        final metadata = await _getScopedVideoMetadata(videoId, server, check,
            fields: 'videoId,lengthSeconds',
            timeout: const Duration(seconds: 8),
            onCacheableResponse: () => cacheable = true);
        check();
        final seconds = metadata.lengthSeconds ?? 0;
        if (seconds <= 0) return null;
        if (cacheable) {
          _shortPreviewDurations[key] = seconds;
          if (_shortPreviewDurations.length > _shortPreviewCacheSize) {
            _shortPreviewDurations.remove(_shortPreviewDurations.keys.first);
          }
        }
        return seconds;
      } finally {
        _shortPreviewRequests.remove(finished.future);
        finished.complete();
      }
    } catch (_) {
      // Optional preview metadata must never block browsing.
      return null;
    }
  }

  /// Performs one metadata request for a format picker or queued download.
  /// The caller owns its retry budget and its saved account may be unselected.
  Future<Video> getDownloadVideo(String videoId,
          {required BackendPlayback route,
          required void Function() checkCurrent}) =>
      _getScopedVideoMetadata(videoId, route.server, checkCurrent);

  Future<Video> _getScopedVideoMetadata(
      String videoId, Server server, void Function() checkCurrent,
      {bool authenticated = false,
      String? fields,
      Duration timeout = const Duration(seconds: 15),
      void Function()? onCacheableResponse}) async {
    final revision = _sessionRevision;
    var expired = false;
    void check() {
      checkCurrent();
      if (expired || _sessionRevision != revision) {
        throw StateError('The metadata connection changed.');
      }
    }

    check();
    final request = await buildRequest(urlGetVideo,
        pathParams: {':id': videoId},
        query: fields == null ? null : {'fields': fields},
        serverOverride: server,
        authenticated: authenticated);
    check();
    final response = await _readInstance(request, () async => check())
        .timeout(timeout, onTimeout: () {
      expired = true;
      throw TimeoutException('Video metadata request expired.');
    });
    check();
    final video = _decodeVideoMetadata(response).video;
    if (video.videoId != videoId) {
      throw const FormatException('The server returned another video.');
    }
    if (onCacheableResponse != null && _mayRetainResponse(response)) {
      onCacheableResponse();
    }
    return video;
  }

  /// A playlist row may omit visibility while still remembering exactly
  /// which account returned it. Request just enough metadata on that account
  /// to allow public routing. Any inconclusive response leaves it bound.
  Future<Video> verifyPlaylistMemberVisibility(Video video,
      {required bool Function() isCurrent}) async {
    final source = video.watchSource;
    if (source?.isProvisionalPlaylistOrigin != true ||
        video.hasRestrictedWatchVisibility ||
        video.downloadPlaybackOnly ||
        video.explicitMusicDownload != null) {
      return video;
    }
    final proof = await _listingVisibility(video.videoId, source!,
        isCurrent: isCurrent, timeout: const Duration(seconds: 10));
    if (proof == null || !isCurrent()) return video;
    return proof
        ? video.copyWith(isListed: true, watchSource: null)
        : video.copyWith(isListed: false, watchSource: source.asBound());
  }

  /// Related rows often omit isListed. Check only their originating
  /// Invidious account before a visible card shares its ID with DeArrow.
  /// This authorizes display metadata only, never a change of playback route.
  Future<bool> canBrandWatchRecommendation(
          String videoId, WatchVideoAccount source,
          {required bool Function() isCurrent}) async =>
      !source.isProvisionalPlaylistOrigin &&
      await _listingVisibility(videoId, source,
              isCurrent: isCurrent, timeout: const Duration(seconds: 4)) ==
          true;

  // An inconclusive lookup must not mark an unknown row as unlisted.
  Future<bool?> _listingVisibility(String videoId, WatchVideoAccount source,
      {required bool Function() isCurrent, required Duration timeout}) async {
    if (_recordingId.stringMatch(videoId) != videoId || !isCurrent()) {
      return null;
    }
    final owner = db;
    final account = source.resolve(owner);
    if (account == null || _recordingCooldown(account) != null) return null;
    final origin = Uri.tryParse(account.url);
    if (origin == null ||
        !const {'http', 'https'}.contains(origin.scheme) ||
        origin.host.isEmpty ||
        origin.userInfo.isNotEmpty ||
        origin.hasQuery ||
        origin.hasFragment ||
        isOfficialYoutubeUrl(origin)) {
      return null;
    }
    final revision = _sessionRevision;
    final proxy = NetworkProxy.instance;
    final proxyRevision = proxy.revision;
    final connection = BackendPlayback(account);
    bool current() {
      if (!isCurrent() ||
          !identical(owner, db) ||
          _sessionRevision != revision ||
          proxy.isChanging ||
          proxy.revision != proxyRevision) {
        return false;
      }
      final live = source.resolve(owner);
      return live != null &&
          live.gatewayEnabled == account.gatewayEnabled &&
          connection.matchesConnection(live);
    }

    if (!current()) return null;
    try {
      final request = await _buildRequest(urlGetVideo,
          serverOverride: account,
          migrateNerdVpnKey: false,
          pathParams: {':id': videoId},
          query: const {'fields': 'videoId,isListed,title,paid,premium'});
      if (!current() || request.uri.origin != origin.origin) return null;
      final probe = Request('GET', request.uri)
        ..followRedirects = false
        ..headers.addAll(request.headers)
        ..headers[HttpHeaders.cacheControlHeader] = 'no-cache';
      final response = await _sameOriginClient
          .send(probe)
          .then(Response.fromStream)
          .timeout(timeout);
      if (!current() ||
          response.request != null && response.request!.url != request.uri) {
        return null;
      }
      final proof = _decodeVideoMetadata(response).video;
      if (proof.videoId != videoId) return null;
      if (proof.hasRestrictedWatchVisibility) return false;
      return proof.canRoutePublicly ? true : null;
    } on InvidiousServiceError catch (error) {
      if (current() && const {429, 503}.contains(error.statusCode)) {
        _rememberRecordingCooldown(account, error);
      }
      return null;
    } catch (_) {
      return null;
    }
  }

  Future<Video> getVideo(String videoId,
          {Server? serverOverride,
          void Function(BackendPlayback request)? onBackendRequest,
          VideoLoadObserver? loadObserver}) =>
      _getPlaybackVideo(videoId,
          enrichResults: true,
          serverOverride: serverOverride,
          onBackendRequest: onBackendRequest,
          loadObserver: loadObserver);

  /// Music uses the same playback admission and retries, with the original
  /// metadata from the selected instance on every route.
  Future<Video> getMusicVideo(String videoId,
          {Server? serverOverride,
          void Function(BackendPlayback request)? onBackendRequest,
          VideoLoadObserver? loadObserver}) =>
      _getPlaybackVideo(videoId,
          enrichResults: false,
          serverOverride: serverOverride,
          onBackendRequest: onBackendRequest,
          loadObserver: loadObserver);

  Future<Video> getCatalogSongVideo(String videoId, Server server,
          VideoLoadObserver? observer, Future<void> Function() beforeRequest) =>
      MusicPlaybackTrace.browsing(() async {
        final route = observer == null
            ? null
            : await ActivityInstanceRoute.resolve(db, InstanceActivity.music,
                publicContent: false, originatingAccount: server);
        return _getPlaybackVideo(videoId,
            enrichResults: false,
            serverOverride: route == null ? server : null,
            activityRoute: route,
            loadObserver: observer,
            beforeRequest: beforeRequest,
            catalogSong: true);
      });

  Future<Video> getActivityVideo(String videoId, ActivityInstanceRoute route,
          {void Function(BackendPlayback request)? onBackendRequest,
          VideoLoadObserver? loadObserver}) =>
      _getPlaybackVideo(videoId,
          enrichResults: route.activity != InstanceActivity.music,
          activityRoute: route,
          onBackendRequest: onBackendRequest,
          loadObserver: loadObserver);

  Future<Video> _getPlaybackVideo(String videoId,
      {required bool enrichResults,
      Server? serverOverride,
      void Function(BackendPlayback request)? onBackendRequest,
      VideoLoadObserver? loadObserver,
      Future<void> Function()? beforeRequest,
      ActivityInstanceRoute? activityRoute,
      bool catalogSong = false}) async {
    if (videoId.startsWith('device:')) {
      throw StateError('Device files have no online playback source');
    }
    final observer =
        serverOverride == null || catalogSong ? loadObserver : null;
    final playbackOnly = observer?.playbackOnly == true;
    final recentHistoryRevision = musicHistoryPrivacyRevision.value;
    final originalDb = db;
    final profileId = originalDb.profileId;
    final interactivePlayback = activityRoute != null ||
        (serverOverride == null &&
            (observer != null || onBackendRequest != null));
    final reliabilityOwner =
        interactivePlayback ? originalDb.forProfile(profileId) : null;
    final backendRetries = reliabilityOwner == null
        ? PlaybackInstanceFallback.defaultBackendRetries
        : PlaybackInstanceFallback.backendRetries(reliabilityOwner);
    final sessionRevision = _sessionRevision;
    final proxy = NetworkProxy.instance.config;
    bool connectionCurrent() =>
        identical(db, originalDb) &&
        originalDb.profileId == profileId &&
        _sessionRevision == sessionRevision &&
        !NetworkProxy.instance.isChanging &&
        identical(NetworkProxy.instance.config, proxy);
    bool active() =>
        (serverOverride != null && !catalogSong) ||
        (connectionCurrent() && (observer?.isCurrent() ?? true));
    // Import legacy credentials before freezing the admitted header snapshot.
    // Keep the original context across that await; migration must not bless a
    // concurrent profile, session, or proxy change as a new playback request.
    if (activityRoute != null && !activityRoute.reserveAttempt()) {
      throw const BackendPlaybackFailure();
    }
    final server = await preparePlaybackServer(
        serverOverride: activityRoute?.primary ?? serverOverride);
    if (beforeRequest != null) await beforeRequest();
    if (!connectionCurrent()) {
      throw StateError('The playback connection changed.');
    }
    if (!enrichResults && beforeRequest == null && serverOverride != null) {
      // Downloads can belong to an unselected account. Keep that account and
      // its proxy policy across rate-limit waits, including after a deletion.
      final owner = originalDb.forProfile(server.profileId);
      final route = BackendPlayback(server);
      beforeRequest = () async {
        final saved = owner.getAccount(server.accountId);
        if (!connectionCurrent() ||
            saved == null ||
            !route.matchesConnection(saved)) {
          throw StateError('The download connection changed.');
        }
      };
    }
    final onWatchDetails = enrichResults ? observer?.onWatchDetails : null;
    final confirmedPublicPlayback = activityRoute?.publicContent ??
        (onWatchDetails != null || observer?.usePreparedMusic == true);
    final selectedWatch = onWatchDetails != null &&
        !playbackOnly &&
        activityRoute?.activity == InstanceActivity.video &&
        activityRoute?.isPlaybackChoice == false;
    final observeMusic = !enrichResults &&
        !catalogSong &&
        !playbackOnly &&
        (observer != null || activityRoute != null) &&
        (MusicPlaybackTrace.role == null ||
            MusicPlaybackTrace.role == MusicRequestRole.selected) &&
        reliabilityOwner?.musicHistoryRecordingPaused == false;
    // Explicit callers (downloads and connection tests) own their server snapshot
    // and subsequent request headers. Only normal playback may change routes.
    final initialRequest = serverOverride == null
        ? BackendPlayback(server,
            health: backendHealth,
            backendRetries: backendRetries,
            reliabilityOwner: reliabilityOwner,
            activityRoute: activityRoute,
            metadataActivity: selectedWatch
                ? InstanceActivity.video
                : observeMusic
                    ? InstanceActivity.music
                    : null)
        : null;
    final connection = initialRequest ?? BackendPlayback(server);
    var playback = server.backendSelector == null ? null : initialRequest;
    var considerProvenCompanion = confirmedPublicPlayback &&
        !catalogSong &&
        !playbackOnly &&
        observer != null &&
        (enrichResults || !originalDb.musicHistoryRecordingPaused) &&
        (MusicPlaybackTrace.role == null ||
            MusicPlaybackTrace.role == MusicRequestRole.selected) &&
        _recordingId.stringMatch(videoId) == videoId;
    ({Duration elapsed, int historyRevision})? metadataLatency;
    final prepare = !enrichResults &&
        !playbackOnly &&
        activityRoute?.isPlaybackChoice != true &&
        (MusicPlaybackTrace.role == MusicRequestRole.prefetch ||
            MusicPlaybackTrace.role == MusicRequestRole.preview);
    final reuse = prepare &&
        MusicPlaybackTrace.role == MusicRequestRole.prefetch &&
        observer?.usePreparedMusic == true &&
        _preparedMusic[videoId]?.isFresh(_now(), _musicDetailScope(server)) ==
            true;
    final detail =
        prepare && !reuse ? _beginMusicDetail(videoId, server) : null;
    final selectedMusic = observer != null &&
        MusicPlaybackTrace.role == MusicRequestRole.selected &&
        !enrichResults &&
        !catalogSong &&
        !playbackOnly &&
        activityRoute?.isPlaybackChoice != true;
    if ((selectedWatch || selectedMusic) &&
        activityRoute?.usesRankedBackup == true &&
        activityRoute!.publicContent &&
        activityRoute.hasCurrentPreference) {
      await activityRoute
          .refreshUnavailableRankedBackup(_rankedRecordingBackupAvailable);
      if (!active()) throw _MetadataCancelled();
    }
    // Only a verified public Watch selection has a populated saved-backup
    // route before fetching details. An incomplete reply cannot establish
    // public visibility for an unbound link or a restricted recording.
    final recoverInvalidWatch = enrichResults &&
        !playbackOnly &&
        observer != null &&
        activityRoute?.activity == InstanceActivity.video &&
        activityRoute?.isPlaybackChoice == false &&
        activityRoute!.backups.isNotEmpty &&
        _recordingId.stringMatch(videoId) == videoId;
    // Scoped plans expose backup destinations only after public admission.
    bool backupAvailable() =>
        (selectedMusic || selectedWatch || recoverInvalidWatch) &&
        _recordingId.stringMatch(videoId) == videoId &&
        activityRoute?.activity ==
            (selectedWatch || recoverInvalidWatch
                ? InstanceActivity.video
                : InstanceActivity.music) &&
        _hasEligibleBackup(activityRoute!);
    final musicStartup = !enrichResults &&
        interactivePlayback &&
        !catalogSong &&
        !playbackOnly &&
        (selectedMusic || prepare);
    final projection = onWatchDetails != null
        ? _PlaybackMetadataProjection.watch
        : musicStartup
            ? _PlaybackMetadataProjection.music
            : null;
    Map<String, dynamic>? watchDetails;
    final selectedScope = selectedMusic ? _musicDetailScope(server) : null;
    final recentScope = observer?.useRecentMusic == true ? selectedScope : null;
    if (selectedScope != null &&
        recentScope == null &&
        _recentMusic[videoId]?.scope == selectedScope) {
      _removeRecentMusicDetail(videoId);
    }
    final recentRequest = recentScope == null ? 0 : ++_recentMusicRequest;
    DateTime? recentUntil;
    BackendPlayback? instanceFallback;
    var watchHedgeStarted = false;
    Video video;
    while (true) {
      if (!active()) throw StateError('The video load was cancelled.');
      if (onWatchDetails != null &&
          !playbackOnly &&
          activityRoute?.isPlaybackChoice != true &&
          initialRequest != null &&
          _recordingCooldown(server) == null) {
        final prepared = observer?.preparedWatch?.call(initialRequest);
        if (prepared != null &&
            prepared.videoId == videoId &&
            prepared.playbackConnection?.server == server &&
            isKnownPublicRecording(prepared) &&
            (!recoverInvalidWatch ||
                _watchPlaybackAvailability(prepared, server) !=
                    _WatchPlaybackAvailability.missing)) {
          onBackendRequest?.call(initialRequest);
          video = prepared;
          break;
        }
      }
      if (considerProvenCompanion) {
        considerProvenCompanion = false;
        // Already prepared public metadata owns its original route. Prefer a
        // demonstrated companion only when dispatching a fresh selection.
        final scope = selectedScope;
        final hasPrepared = observer?.usePreparedMusic == true &&
            (_preparedMusic[videoId]?.isFresh(_now(), scope) == true ||
                scope != null &&
                    observer?.useRecentMusic == true &&
                    _hasRecentMusicDetail(videoId, scope));
        if (!hasPrepared) playback = playback?.preferProvenCompanion();
      }
      final availability = !enrichResults &&
              MusicPlaybackTrace.role != MusicRequestRole.preview &&
              (catalogSong || interactivePlayback)
          ? MusicAvailabilityHistory.forConnection(
              originalDb, playback?.server ?? server)
          : null;
      final check = availability?.beginCheck();
      try {
        final primary = (playback?.retryIndex ?? 0) == 0;
        final attempt = playback ?? initialRequest;
        final _WatchMetadataHedge? watchHedge;
        if (selectedWatch &&
            !watchHedgeStarted &&
            attempt != null &&
            (attempt.metadataSoftDeadline ??
                    attempt.coldMetadataHeaderDeadline) !=
                null &&
            backupAvailable()) {
          late final _WatchMetadataHedge hedge;
          hedge = _WatchMetadataHedge(
              restoreUnusedBackup: activityRoute!.restoreLoadedWatchBackup,
              availability: (reply) => _watchPlaybackAvailability(
                  reply.video, reply.backup?.server ?? attempt.server),
              loadBackup: () async {
                watchHedgeStarted = true;
                Map<String, dynamic>? backupDetails;
                final backup = await _fetchNextPlaybackInstanceMetadata(
                    videoId, attempt, () => active() && hedge.current,
                    playbackOnly: false,
                    projection: projection,
                    onWatchDetails: (details) => backupDetails = details,
                    onBackendRequest: (_) => observer?.onRetry(),
                    admissionChanges: Listenable.merge([
                      hedge.changes,
                      observer?.admissionChanges,
                    ]),
                    singleWatchHedge: true,
                    requireWatchPlaybackSource: true);
                if (backup == null) return null;
                return (
                  video: backup.video,
                  backup: backup.route,
                  details: backupDetails,
                );
              });
          watchHedge = hedge;
        } else {
          watchHedge = null;
        }
        final _SelectedMetadataFailover? metadataFailover =
            (selectedMusic || selectedWatch) && attempt != null
                ? (
                    canAdvance: () {
                      if (!active() ||
                          !attempt.isAdmitted(originalDb) ||
                          attempt.activityRoute?.hasCurrentPreference ==
                              false ||
                          _recordingCooldown(attempt.server) != null ||
                          ((selectedWatch || !attempt.canRetry) &&
                              !backupAvailable())) {
                        return false;
                      }
                      return _hasMetadataRequestBudget();
                    },
                    softDeadline: () => selectedWatch && watchHedge == null
                        ? null
                        : attempt.metadataSoftDeadline,
                    coldHeaderDeadline: () =>
                        selectedMusic || watchHedge != null
                            ? attempt.coldMetadataHeaderDeadline
                            : null,
                    recordOutage: attempt.recordMetadataOutage,
                    trackMusicBody: selectedMusic,
                    watchHedge: watchHedge,
                  )
                : null;
        ({Duration elapsed, int historyRevision})? freshLatency;
        final requestObserver = attempt?.observesMetadataLatency == true
            ? VideoLoadObserver(
                isCurrent: () =>
                    (watchHedge?.current ?? true) &&
                    (observer?.isCurrent() ?? active()),
                admissionChanges: watchHedge == null
                    ? observer?.admissionChanges
                    : Listenable.merge([
                        watchHedge.changes,
                        observer?.admissionChanges,
                      ]),
                onWatchDetails: observer?.onWatchDetails,
                usePreparedMusic: observer?.usePreparedMusic ?? false,
                useRecentMusic: observer?.useRecentMusic ?? false,
                onRetry: () {
                  freshLatency = null;
                  observer?.onRetry();
                },
                onFreshRequest: (racingBrowse) {
                  final finish = observer?.onFreshRequest?.call(racingBrowse);
                  final historyRevision = playbackHistoryRevision.value;
                  final started = attempt!.observesMetadataLatency && active()
                      ? _now()
                      : null;
                  return () {
                    if (started != null) {
                      freshLatency = (
                        elapsed: _now().difference(started),
                        historyRevision: historyRevision,
                      );
                    }
                    finish?.call();
                  };
                })
            : observer;
        Map<String, dynamic>? primaryDetails;
        final loading = _getVideoMetadata(videoId, playback?.server ?? server,
            music: !enrichResults,
            preparingMusic: primary ? detail : null,
            onRecentMusicExpiry: primary && recentScope != null
                ? (until) => recentUntil = until
                : null,
            usePreparedMusic: primary &&
                (!prepare || reuse) &&
                !enrichResults &&
                !playbackOnly &&
                observer?.usePreparedMusic == true &&
                activityRoute?.isPlaybackChoice != true,
            rejectPrivatePlaceholder: serverOverride == null &&
                (!enrichResults || interactivePlayback),
            backendRequest: playback ?? initialRequest,
            onBackendRequest: onBackendRequest,
            loadObserver: requestObserver,
            beforeRequest: beforeRequest,
            playbackOnly: playbackOnly,
            projection: projection,
            onWatchDetails: (details) => primaryDetails = details,
            metadataFailover: metadataFailover,
            metadataRetry: (playback?.retryIndex ?? 0) == 0
                ? playback?.canRetry == true
                    ? _MetadataRetry.preferAlternate
                    : _MetadataRetry.sameRoute
                : _MetadataRetry.none);
        if (watchHedge == null) {
          video = await loading;
          watchDetails = primaryDetails;
        } else {
          final winner = await watchHedge.race(loading.then((video) => (
                video: video,
                backup: null,
                details: primaryDetails,
              )));
          video = winner.video;
          watchDetails = winner.details;
          instanceFallback = winner.backup;
        }
        if (recoverInvalidWatch &&
            instanceFallback == null &&
            !video.hasRestrictedWatchVisibility &&
            video.isUpcoming != true &&
            _watchPlaybackAvailability(video, attempt!.server) ==
                _WatchPlaybackAvailability.missing) {
          throw _InvalidVideoMetadata(200);
        }
        metadataLatency = freshLatency;
        break;
      } catch (failure, stack) {
        final error =
            failure is _AdvanceSelectedMetadata ? failure.cause : failure;
        final advance = failure is _AdvanceSelectedMetadata ||
            failure is _MetadataSoftTimeout;
        if (error is HttpRequestCancelled ||
            error is _MetadataCancelled ||
            error is PlaybackNetworkOffline ||
            error is PlaybackNetworkRecoveryInProgress) {
          rethrow;
        }
        if (connectionCurrent() && active() && check != null) {
          availability!.recordFailure(videoId, error, check: check);
        }
        final attempt = playback ?? initialRequest;
        if (recoverInvalidWatch && _isInvalidWatchMetadata(error)) {
          if (active() &&
              attempt != null &&
              attempt.isAdmitted(originalDb) &&
              _recordingCooldown(attempt.server) == null &&
              backupAvailable()) {
            try {
              final backup = await _fetchNextPlaybackInstanceMetadata(
                  videoId, attempt, active,
                  playbackOnly: false,
                  projection: projection,
                  onWatchDetails: (details) => watchDetails = details,
                  onBackendRequest: (_) => observer.onRetry(),
                  admissionChanges: observer.admissionChanges,
                  requireWatchPlaybackSource: true);
              if (backup != null) {
                video = backup.video;
                instanceFallback = backup.route;
                break;
              }
            } catch (_) {
              // Recovery must preserve the original incomplete-details error.
            }
          }
          Error.throwWithStackTrace(error, stack);
        }
        if (!active() ||
            !isBackendRetryable(error) ||
            (!advance && playback == null) ||
            attempt == null ||
            !await _playbackRouteIsCurrent(attempt, originalDb) ||
            !active()) {
          Error.throwWithStackTrace(error, stack);
        }
        final next = playback?.nextAfterMetadataFailure(error);
        if (next != null) {
          playback = next;
          continue;
        }
        // Watch's caller owns the saved-backup handoff and its error state.
        if (advance &&
            selectedMusic &&
            _recordingCooldown(attempt.server) == null &&
            backupAvailable()) {
          final backup = await _fetchNextPlaybackInstanceMetadata(
              videoId, attempt, active,
              playbackOnly: false,
              projection: projection,
              onBackendRequest: onBackendRequest,
              admissionChanges: observer.admissionChanges);
          if (backup != null) {
            video = backup.video;
            instanceFallback = backup.route;
            break;
          }
        }
        Error.throwWithStackTrace(error, stack);
      }
    }
    if (!active()) throw StateError('The video load was cancelled.');
    final admitted = video.copyWith(
        backendPlayback: instanceFallback == null ? playback : null,
        playbackConnection: instanceFallback ?? playback ?? connection,
        playbackSourceId: video.playbackSourceId is PreparedMusicSource
            ? video.playbackSourceId
            : Object());
    final restricted = observer?.restrictedWatch == true;
    final directBranding = observer?.onDirectWatchBranding;
    final needsListing = observer?.directWatch == true ||
        directBranding != null ||
        (observer != null &&
            activityRoute?.activity == InstanceActivity.video &&
            !activityRoute!.publicContent);
    final allowBranding = enrichResults &&
        !restricted &&
        (!needsListing ||
            admitted.videoId == videoId &&
                _recordingId.stringMatch(videoId) == videoId &&
                isKnownPublicRecording(admitted));
    final mayDefer = directBranding != null &&
        allowBranding &&
        !playbackOnly &&
        projection == null &&
        (activityRoute == null ||
            activityRoute.activity == InstanceActivity.video &&
                !activityRoute.isPlaybackChoice &&
                activityRoute.hasCurrentPreference &&
                activityRoute.isCurrentPrimary()) &&
        instanceFallback == null &&
        originalDb.getSettings(dearrowSettingName)?.value == 'true' &&
        !admitted.hasIncompletePlaybackMetadata &&
        hasWatchStreams(admitted, audio: false) &&
        _watchPlaybackAvailability(
                admitted, admitted.playbackConnection!.server) ==
            _WatchPlaybackAvailability.playable;
    final cached =
        mayDefer ? DeArrow.cachedMetadata(originalDb, videoId) : null;
    final deferBranding = mayDefer &&
        (cached == null ||
            DeArrow.thumbnailsEnabled(originalDb) &&
                (cached.url == null || !isDeArrowThumbnailUrl(cached.url!)));
    final initial = deferBranding && cached?.title != null
        ? admitted.copyWith(title: cached!.title, deArrowed: true)
        : admitted;
    final processed = playbackOnly || projection != null
        ? admitted
        : await _processVideo(initial,
            enrichResults: allowBranding && !deferBranding);
    final admittedRoute = instanceFallback ?? initialRequest;
    if (admittedRoute != null &&
        !await _playbackRouteIsCurrent(admittedRoute, originalDb)) {
      throw StateError(
          'The playback connection changed while loading this video.');
    }
    if (!active()) throw StateError('The video load was cancelled.');
    (instanceFallback ?? playback ?? initialRequest)
        ?.setPublicRecordingForDecoder(!restricted &&
            !processed.hasRestrictedWatchVisibility &&
            (enrichResults || !originalDb.musicHistoryRecordingPaused) &&
            (confirmedPublicPlayback || isKnownPublicRecording(processed)));
    // Prepared metadata can win after foreground dispatch. A change to
    // history between dispatch and admission also invalidates the timing.
    _recordPlayableBackend(
        instanceFallback == null ? playback ?? initialRequest : null, processed,
        music: !enrichResults,
        metadataLatency: video.playbackSourceId is! PreparedMusicSource &&
                metadataLatency?.historyRevision ==
                    playbackHistoryRevision.value
            ? metadataLatency?.elapsed
            : null);
    if (instanceFallback == null && (playback?.retryIndex ?? 0) == 0) {
      _offerMusicDetail(detail, video, source: processed.playbackSourceId);
    }
    if (instanceFallback == null &&
        recentScope != null &&
        recentUntil != null &&
        recentHistoryRevision == musicHistoryPrivacyRevision.value) {
      _stageRecentMusicDetail(video, processed.playbackSourceId!,
          playback ?? connection, recentScope, recentRequest, recentUntil!);
    }
    if (onWatchDetails != null) {
      onWatchDetails(_watchDetailsLoader(admitted, watchDetails));
    } else if (deferBranding) {
      final route = processed.playbackConnection!;
      final preference = InstanceActivityPreferences.revision.value;
      final proxyRevision = NetworkProxy.instance.revision;
      directBranding(({required isCurrent}) async {
        bool current() =>
            isCurrent() &&
            connectionCurrent() &&
            identical(service, this) &&
            InstanceActivityPreferences.revision.value == preference &&
            NetworkProxy.instance.revision == proxyRevision &&
            (activityRoute == null ||
                activityRoute.publicContent &&
                    activityRoute.hasCurrentPreference &&
                    activityRoute.isCurrentPrimary()) &&
            route.isAdmitted(originalDb);
        if (!current() ||
            !await _playbackRouteIsCurrent(route, originalDb) ||
            !current()) {
          return null;
        }
        final branded = await DeArrow.processVideos([processed],
            owner: originalDb.forProfile(profileId),
            timeout: const Duration(seconds: 2),
            isCurrent: current);
        return current() ? branded.single : null;
      });
    }
    return processed;
  }

  /// A player-side choice uses a transient routing snapshot while retaining the
  /// saved server as its admission baseline. It never bypasses proxy/auth checks.
  Future<Video> getVideoForBackend(String videoId, BackendPlayback request,
          {void Function(BackendPlayback request)? onBackendRequest,
          bool Function()? isCurrent,
          bool playbackOnly = false}) =>
      _getVideoForBackend(videoId, request,
          enrichResults: true,
          onBackendRequest: onBackendRequest,
          isCurrent: isCurrent,
          playbackOnly: playbackOnly);

  Future<Video> getMusicVideoForBackend(String videoId, BackendPlayback request,
          {void Function(BackendPlayback request)? onBackendRequest,
          bool Function()? isCurrent}) =>
      _getVideoForBackend(videoId, request,
          enrichResults: false,
          onBackendRequest: onBackendRequest,
          isCurrent: isCurrent);

  Future<Video> _getVideoForBackend(String videoId, BackendPlayback request,
      {required bool enrichResults,
      void Function(BackendPlayback request)? onBackendRequest,
      bool Function()? isCurrent,
      bool playbackOnly = false}) async {
    if (request.activityRoute?.reserveAttempt() == false) {
      throw const BackendPlaybackFailure();
    }
    var playback = request;
    final database = db;
    final revision = _sessionRevision;
    bool active() =>
        identical(db, database) &&
        _sessionRevision == revision &&
        (isCurrent?.call() ?? true);
    while (true) {
      if (!active() || !await _playbackRouteIsCurrent(playback, database)) {
        throw StateError('The playback connection changed.');
      }
      if (!active()) throw StateError('The video changed.');
      Video loaded;
      try {
        loaded = await _getVideoMetadata(videoId, playback.server,
            music: !enrichResults,
            rejectPrivatePlaceholder: true,
            backendRequest: playback,
            onBackendRequest: onBackendRequest,
            playbackOnly: playbackOnly,
            metadataRetry: playback.canRetry
                ? _MetadataRetry.preferAlternate
                : _MetadataRetry.sameRoute,
            beforeRequest: () => _requirePlaybackRoute(playback, active));
      } catch (error) {
        if (!active() || !isBackendRetryable(error)) {
          rethrow;
        }
        if (!await _playbackRouteIsCurrent(playback, database) || !active()) {
          rethrow;
        }
        final next = playback.nextAfterMetadataFailure(error);
        if (next == null) rethrow;
        playback = next;
        continue;
      }
      final admitted = loaded.copyWith(
          backendPlayback: playback,
          playbackConnection: playback,
          playbackSourceId: Object());
      final processed = playbackOnly
          ? admitted
          : await _processVideo(admitted, enrichResults: enrichResults);
      if (!active() ||
          !await _playbackRouteIsCurrent(playback, database) ||
          !active()) {
        throw StateError('The playback connection changed.');
      }
      playback.setPublicRecordingForDecoder(
          !processed.hasRestrictedWatchVisibility &&
              (enrichResults || !database.musicHistoryRecordingPaused) &&
              (isKnownPublicRecording(processed) ||
                  playback.activityRoute?.publicContent == true));
      _recordPlayableBackend(playback, processed, music: !enrichResults);
      return processed;
    }
  }

  Future<void> _requirePlaybackRoute(
      BackendPlayback route, bool Function() active) async {
    if (!active() ||
        NetworkProxy.instance.isChanging ||
        !await _playbackRouteIsCurrent(route, db) ||
        !active() ||
        NetworkProxy.instance.isChanging) {
      throw StateError('The playback connection changed.');
    }
  }

  Future<bool> _playbackRouteIsCurrent(
          BackendPlayback route, IDbClient owner) async =>
      route.activityRoute != null
          ? route.isAdmitted(owner)
          : route.matchesPlaybackConnection(
              owner, await owner.getCurrentlySelectedServer());

  _WatchPlaybackAvailability _watchPlaybackAvailability(
      Video video, Server server) {
    if (video.hasRestrictedWatchVisibility || video.isUpcoming == true) {
      return _WatchPlaybackAvailability.missing;
    }
    var blockedOrigin = false;
    String? admit(String? url, {bool adaptive = false}) =>
        proxiedPlaybackMediaUrl(url, server,
            adaptive: adaptive,
            onBlockedMediaOrigin: () => blockedOrigin = true);
    try {
      if (admit(video.hlsUrl, adaptive: true) != null ||
          (video.formatStreams?.any((stream) =>
                  !stream.isLegacyHd720 &&
                  stream.type.toLowerCase().startsWith('video/') &&
                  admit(stream.url) != null) ??
              false)) {
        return _WatchPlaybackAvailability.playable;
      }
      final dash = admit(video.dashUrl, adaptive: true);
      // The Watch player deliberately omits ChocolateMoo's published VOD
      // DASH when its required byte-range indexes cannot be built.
      if (dash != null) {
        final source = chocolateMooWatchIndexes(video, server, dash,
            allowStandardAudio: isChocolateMooInstance(server) &&
                db
                        .getSettings(watchAudioTrackSetting)
                        ?.value
                        .trim()
                        .isNotEmpty !=
                    true);
        if (source == null ||
            buildWatchDashManifest(source, server, Uri.parse(dash),
                    allowCompanionTracks: mediaCompanionContext(server) != null,
                    onBlockedMediaOrigin: () => blockedOrigin = true) !=
                null) {
          return _WatchPlaybackAvailability.playable;
        }
      }
      if (!blockedOrigin &&
          server.profileId == db.profileId &&
          fallbackWatchDashManifest(video, server,
                  onBlockedMediaOrigin: () => blockedOrigin = true) !=
              null) {
        return _WatchPlaybackAvailability.playable;
      }
    } on Object {
      // An invalid media description cannot win a race or strand its peer.
    }
    return blockedOrigin
        ? _WatchPlaybackAvailability.blockedOrigin
        : _WatchPlaybackAvailability.missing;
  }

  void _recordPlayableBackend(BackendPlayback? route, Video video,
      {required bool music, Duration? metadataLatency}) {
    if (route == null ||
        route.server.backendSelector == null && metadataLatency == null ||
        music && video.hasIncompletePlaybackMetadata) {
      return;
    }
    if (route.activityRoute?.activity == InstanceActivity.video &&
        route.observesMetadataLatency) {
      if (_watchPlaybackAvailability(video, route.server) ==
          _WatchPlaybackAvailability.playable) {
        route.recordSuccess(metadataLatency: metadataLatency);
      }
      return;
    }
    bool admits(String? candidate, {bool manifest = false}) {
      final url = resolveMediaReference(candidate, route.server);
      return url != null &&
          validatedMediaUrl(
                  proxyMediaUrl(url, route.server, adaptive: manifest),
                  route.server) !=
              null;
    }

    if (admits(video.hlsUrl, manifest: true) ||
        admits(video.dashUrl, manifest: true) ||
        (video.formatStreams?.any((stream) =>
                !stream.isLegacyHd720 &&
                (stream.type.startsWith('video/') ||
                    stream.type.startsWith('audio/')) &&
                admits(stream.url)) ??
            false) ||
        (video.adaptiveFormats?.any((format) =>
                format.type.startsWith('audio/') && admits(format.url)) ??
            false)) {
      route.recordSuccess(metadataLatency: metadataLatency);
    }
  }

  // On instances that support field selection, keep the playback response
  // small. Title and visibility still participate in source admission.
  static const _playbackMetadataFields =
      'videoId,title,isListed,paid,premium,isUpcoming,premiereTimestamp,liveNow,'
      'lengthSeconds,dashUrl,hlsUrl,formatStreams,adaptiveFormats,captions,'
      'storyboards';

  Future<Video> _getVideoMetadata(String videoId, Server server,
      {BackendPlayback? backendRequest,
      bool music = false,
      _MusicDetail? preparingMusic,
      bool usePreparedMusic = false,
      bool rejectPrivatePlaceholder = false,
      void Function(BackendPlayback request)? onBackendRequest,
      VideoLoadObserver? loadObserver,
      Future<void> Function()? beforeRequest,
      void Function(bool)? onAuthorVerified,
      void Function(DateTime)? onRecentMusicExpiry,
      bool playbackOnly = false,
      _PlaybackMetadataProjection? projection,
      void Function(Map<String, dynamic>?)? onWatchDetails,
      _SelectedMetadataFailover? metadataFailover,
      _MetadataRetry metadataRetry = _MetadataRetry.sameRoute}) async {
    late _VideoMetadata metadata;
    final cooldownScope = _recordingCooldownScope(server);
    final revision = _sessionRevision;
    if (preparingMusic == null && !usePreparedMusic) {
      _removeMusicDetail(videoId);
    }
    Future<_VideoMetadata> load({bool afterHandoff = false}) =>
        _loadVideoMetadata(videoId, server,
            music: music,
            usePreparedMusic: !afterHandoff && usePreparedMusic,
            browseLookup: afterHandoff ? null : preparingMusic?.browse,
            backendRequest: backendRequest,
            onBackendRequest: onBackendRequest,
            loadObserver: loadObserver,
            beforeRequest: beforeRequest,
            playbackOnly: playbackOnly,
            projection: projection ??
                (preparingMusic?.browse?.recommendation == false
                    ? _PlaybackMetadataProjection.musicBrowse
                    : null),
            metadataFailover: afterHandoff ? null : metadataFailover,
            metadataRetry: afterHandoff ? _MetadataRetry.none : metadataRetry);
    try {
      try {
        metadata = await load();
      } catch (error) {
        final scope = PlaybackNetworkMetadataScope.current;
        final refresh = error is _RefreshMetadataAfterNetworkHandoff ||
            (scope != null && await scope.shouldRefresh(error));
        if (!refresh) rethrow;
        if (scope?.isCurrent() != true || loadObserver?.isCurrent() == false) {
          throw _MetadataCancelled();
        }
        loadObserver?.onRetry();
        metadata = await load(afterHandoff: true);
      }
    } on _RetiredBrowseResponse {
      rethrow;
    } on _MetadataCancelled {
      rethrow;
    } on HttpRequestCancelled {
      rethrow;
    } on _AdvanceSelectedMetadata catch (transition) {
      final error = transition.cause;
      MusicPlaybackTrace.event(MusicPlaybackStage.metadata,
          error: error,
          route: musicPlaybackRoute(backendRequest),
          status: error is InvidiousServiceError ? error.statusCode : null);
      rethrow;
    } on InvidiousServiceError catch (error) {
      MusicPlaybackTrace.event(MusicPlaybackStage.metadata,
          error: error,
          route: musicPlaybackRoute(backendRequest),
          status: error.statusCode);
      if ((backendRequest != null ||
              MusicStartupBudget.speculative ||
              MusicStartupBudget.current != null) &&
          revision == _sessionRevision &&
          !NetworkProxy.instance.isChanging &&
          cooldownScope == _recordingCooldownScope(server) &&
          (error.statusCode == 429 ||
              (error.statusCode == 503 && !error.isGatewayAccessFailure))) {
        _rememberRecordingCooldown(server, error);
      }
      rethrow;
    } catch (error) {
      MusicPlaybackTrace.event(MusicPlaybackStage.metadata,
          error: error, route: musicPlaybackRoute(backendRequest));
      rethrow;
    }
    final video = metadata.video;
    // A successful HTTP response can still belong to another cache key. Reject
    // it before source admission, post-processing, or any backend retry.
    if (video.videoId != videoId) {
      MusicPlaybackTrace.event(MusicPlaybackStage.metadata,
          failure: MusicPlaybackFault.invalidMetadata,
          route: musicPlaybackRoute(backendRequest));
      throw const FormatException('The server returned another video.');
    }
    // Some instances return this exact placeholder in a successful response.
    // Browsing may inspect it. Playback reports the placeholder separately
    // from a server error and keeps the actual HTTP status for Details.
    if (rejectPrivatePlaceholder && video.title == privateVideoString) {
      MusicPlaybackTrace.event(MusicPlaybackStage.metadata,
          failure: MusicPlaybackFault.access,
          route: musicPlaybackRoute(backendRequest));
      throw PrivateRecordingPlaceholder(metadata.httpStatus);
    }
    onWatchDetails?.call(metadata.watchDetails);
    onAuthorVerified?.call(metadata.authorVerified);
    if (metadata.recentUntil case final until?) {
      onRecentMusicExpiry?.call(until);
    }
    preparingMusic?.until = metadata.reusableUntil;
    final prepared = video.playbackSourceId is PreparedMusicSource;
    MusicPlaybackTrace.event(MusicPlaybackStage.metadata,
        route: musicPlaybackRoute(backendRequest),
        status: prepared ? null : metadata.httpStatus,
        cache: video.playbackSourceId is RecentMusicSource
            ? MusicPlaybackCache.recentMusic
            : prepared
                ? MusicPlaybackCache.preparedMusic
                : null);
    return video;
  }

  String? _recordingOrigin(Server server) {
    final uri = Uri.tryParse(server.url);
    return uri != null &&
            uri.host.isNotEmpty &&
            (uri.scheme == 'http' || uri.scheme == 'https')
        ? uri.origin
        : null;
  }

  /// Time remaining before playback metadata can be requested on this origin.
  Duration? recordingRetryCooldown(Server server) => _recordingCooldown(server);

  Duration? _recordingCooldown(Server server) {
    final key = _recordingCooldownScope(server);
    final cooldown = _recordingCooldowns[key];
    if (cooldown == null) return null;
    final remaining = cooldown.delay - _now().difference(cooldown.started);
    if (remaining > Duration.zero) return remaining;
    _recordingCooldowns.remove(key);
    return null;
  }

  bool _rankedRecordingBackupAvailable(Server account) =>
      _recordingCooldown(account) == null &&
      !backendHealth.hasRecentInstanceStartupFailure(account);

  bool _hasEligibleBackup(ActivityInstanceRoute plan) =>
      plan.peekNextBackup(
          eligible: plan.usesRankedBackup
              ? _rankedRecordingBackupAvailable
              : (account) => _recordingCooldown(account) == null) !=
      null;

  bool _hasMetadataRequestBudget() {
    try {
      MusicStartupBudget.current?.checkRequestAfter(Duration.zero);
      return true;
    } on MusicStartupBudgetExceeded {
      return false;
    }
  }

  void _rememberRecordingCooldown(Server server, InvidiousServiceError error,
      {DateTime? observedUntil}) {
    final key = _recordingCooldownScope(server);
    final offered = error.localRetryAfterFor(server.url);
    final until = observedUntil ?? _recordingRetryUntil[error];
    final now = _now();
    final delay = offered == null ? null : until?.difference(now) ?? offered;
    if (key == null ||
        delay == null ||
        delay <= (_recordingCooldown(server) ?? Duration.zero)) {
      return;
    }
    _recordingCooldowns.removeWhere(
        (_, entry) => now.difference(entry.started) >= entry.delay);
    if (_recordingCooldowns.length >= 64) {
      _recordingCooldowns.remove(_recordingCooldowns.keys.first);
    }
    _recordingCooldowns[key] = (started: now, delay: delay);
  }

  _VideoMetadata _decodeVideoMetadata(Response response,
      {_PlaybackMetadataProjection? projection, bool fullResponse = false}) {
    InvidiousServiceError invalidMetadata({String? explicitError}) {
      final invalid = _InvalidVideoMetadata(response.statusCode);
      final html =
          response.headers['content-type']?.toLowerCase().contains('html') ==
                  true ||
              utf8
                  .decode(response.bodyBytes, allowMalformed: true)
                  .trimLeft()
                  .startsWith('<');
      if (explicitError == null &&
          !html &&
          !response.headers.containsKey('retry-after')) {
        return invalid;
      }
      return InvidiousServiceError(invalid.message,
          statusCode: response.statusCode,
          responseWasHtml: html,
          errorCode: explicitError);
    }

    final Object? json;
    try {
      json = _handleResponse(response, logRoute: urlGetVideo);
    } on InvidiousServiceError catch (error) {
      _recordingRetryUntil[error] = _recordingRetryUntil[response];
      if (response.statusCode < 200 ||
          response.statusCode >= 300 ||
          error.responseWasHtml) {
        rethrow;
      }
      throw invalidMetadata();
    } on FormatException {
      throw invalidMetadata();
    }
    // Empty responses are valid for mutations, but a video load requires an
    // object. Keep its actual status and distinguish an explicit error from
    // incomplete data on a verified public Watch route.
    if (json is! Map<String, dynamic>) throw invalidMetadata();
    if (json['error'] is String) {
      throw invalidMetadata(explicitError: json['error'] as String);
    }
    try {
      Map<String, dynamic>? watchDetails;
      final details = switch (projection) {
        _PlaybackMetadataProjection.watch ||
        _PlaybackMetadataProjection.playbackOnly =>
          _watchOptionalMetadataFields,
        _PlaybackMetadataProjection.music ||
        _PlaybackMetadataProjection.musicBrowse =>
          const {'recommendedVideos'},
        null => const <String>{},
      };
      if (projection == _PlaybackMetadataProjection.watch &&
          (fullResponse || details.any(json.containsKey))) {
        watchDetails = {
          for (final key in details)
            if (json.containsKey(key)) key: json[key],
        };
      }
      final video = Video.fromJson(details.isEmpty
          ? json
          : (Map.of(json)..removeWhere((key, _) => details.contains(key))));
      bool rejectedStreams(Object? value, List<Object?>? parsed) {
        return value != null &&
            (value is! List || value.isNotEmpty && parsed?.isEmpty == true);
      }

      if (rejectedStreams(json['adaptiveFormats'], video.adaptiveFormats) ||
          rejectedStreams(json['formatStreams'], video.formatStreams)) {
        MusicPlaybackTrace.event(MusicPlaybackStage.streams,
            failure: MusicPlaybackFault.invalidMetadata);
      }
      return (
        video: video,
        httpStatus: response.statusCode,
        authorVerified: json['authorVerified'] == true,
        reusableUntil: _preparedMusic.containsKey(video.videoId)
            ? _musicResponseExpiry(response)
            : null,
        recentUntil: MusicPlaybackTrace.role == MusicRequestRole.selected
            ? _recentMusicResponseExpiry(response)
            : null,
        watchDetails: watchDetails,
      );
    } on TypeError {
      throw invalidMetadata();
    } on FormatException {
      throw invalidMetadata();
    }
  }

  Future<_VideoMetadata> _loadVideoMetadata(String videoId, Server server,
      {BackendPlayback? backendRequest,
      required bool music,
      bool usePreparedMusic = false,
      _MusicBrowseLookup? browseLookup,
      void Function(BackendPlayback request)? onBackendRequest,
      VideoLoadObserver? loadObserver,
      Future<void> Function()? beforeRequest,
      required bool playbackOnly,
      _PlaybackMetadataProjection? projection,
      _SelectedMetadataFailover? metadataFailover,
      required _MetadataRetry metadataRetry}) async {
    final originalDb = db;
    final profileId = originalDb.profileId;
    final sessionRevision = _sessionRevision;
    final proxy = NetworkProxy.instance.config;
    final sharedBackup = backendRequest?.isInstanceFallback == true &&
        server.profileId != profileId;
    // Retry and refresh request fewer fields than the first Watch load.
    // Keep the projection so an explicit rejection gets the same bounded
    // full-response fallback on the original route.
    if (playbackOnly && !music) {
      projection ??= _PlaybackMetadataProjection.playbackOnly;
    }
    final fields =
        projection?.fields ?? (playbackOnly ? _playbackMetadataFields : null);
    final query = fields == null ? null : {'fields': fields};
    final request = sharedBackup
        ? await _buildRequest(urlGetVideo,
            pathParams: {':id': videoId},
            query: query,
            migrateNerdVpnKey: false,
            serverOverride: server)
        : await buildRequest(urlGetVideo,
            pathParams: {':id': videoId}, query: query, serverOverride: server);
    Server? sharedPlaybackOwner;
    if (backendRequest != null) {
      final callerBeforeRequest = beforeRequest;
      bool connectionCurrent() =>
          identical(db, originalDb) &&
          originalDb.profileId == profileId &&
          _sessionRevision == sessionRevision &&
          !NetworkProxy.instance.isChanging &&
          identical(NetworkProxy.instance.config, proxy);
      Future<bool> unchanged() async {
        if (!connectionCurrent() ||
            !await _playbackRouteIsCurrent(backendRequest, originalDb)) {
          return false;
        }
        await callerBeforeRequest?.call();
        return connectionCurrent();
      }

      Future<void> checkConnection() async {
        if (!await unchanged()) {
          throw StateError('The playback connection changed.');
        }
      }

      void checkObserver() {
        if (loadObserver?.isCurrent() == false) {
          throw StateError('The video load was cancelled.');
        }
      }

      void checkCooldown() {
        final cooldown = _recordingCooldown(server);
        if (cooldown != null) throw RecordingRetryCooldown(cooldown);
      }

      await checkConnection();
      checkObserver();
      onBackendRequest?.call(backendRequest);
      checkCooldown();
      if (loadObserver != null || backendRequest.activityRoute != null) {
        Future<_VideoMetadata> interactive(_MusicMetadataHandoff? handoff) =>
            _getInteractiveVideoMetadata(
                request,
                backendRequest,
                loadObserver ??
                    VideoLoadObserver(isCurrent: () => true, onRetry: () {}),
                videoId: videoId,
                unchanged: unchanged,
                retry: metadataRetry,
                music: music,
                projection: projection,
                metadataFailover: metadataFailover,
                browseLookup: browseLookup,
                handoff: handoff);
        if (usePreparedMusic) {
          if (loadObserver?.useRecentMusic == true) {
            final recent = _reuseRecentMusicDetail(videoId, backendRequest);
            if (recent != null) {
              _removeMusicDetail(videoId);
              return _musicMetadataFromPrepared(recent);
            }
          }
          return _withMusicDetail(videoId, server, () async {
            await checkConnection();
            checkObserver();
            checkCooldown();
          }, interactive);
        }
        return interactive(null);
      }
      if (beforeRequest == null) {
        beforeRequest = checkConnection;
        sharedPlaybackOwner = backendRequest.preferredServer;
      }
    }
    if (browseLookup?.recommendation == true) {
      // The selection can accept this response but cannot extend its
      // lifetime, retry it, or dispatch a new request on the row's behalf.
      await beforeRequest?.call();
      final response = await _readInstance(request, beforeRequest,
              playbackMetadata: true, onDispatch: browseLookup!.dispatch)
          .timeout(const Duration(seconds: 15));
      return _decodeVideoMetadata(response);
    }
    Future<Response> get() => _get(request,
        coalesce: true,
        sharedPlaybackOwner: sharedPlaybackOwner,
        beforeRequest: beforeRequest);
    if (!isNerdVpnUrl(request.uri.toString())) {
      final response = await get();
      return _decodeVideoMetadata(response);
    }
    final owner = originalDb.forProfile(server.profileId);
    // Unsaved connection tests are allowed, but deleting or changing a saved
    // account must not dispatch another request with its old credentials.
    final account = owner.getAccount(server.accountId);
    final selected = (await originalDb.getServers())
        .where((account) => account.inUse)
        .firstOrNull;
    Future<bool> unchanged() async {
      final currentSelected = (await originalDb.getServers())
          .where((account) => account.inUse)
          .firstOrNull;
      return identical(db, originalDb) &&
          originalDb.profileId == profileId &&
          _sessionRevision == sessionRevision &&
          !NetworkProxy.instance.isChanging &&
          identical(NetworkProxy.instance.config, proxy) &&
          currentSelected == selected &&
          owner.getAccount(server.accountId) == account;
    }

    const budget = Duration(seconds: 15);
    final started = _now();
    var expired = false;
    Duration remaining() => budget - _now().difference(started);

    Future<_VideoMetadata> load() async {
      final response = await get();
      try {
        return _decodeVideoMetadata(response);
      } on InvidiousServiceError catch (error) {
        // NerdVPN uses 500 for this transient companion startup response.
        // Do not turn arbitrary 500s, gateway failures or other instances into
        // retries. Keep the same account, backend cookie and metadata URL.
        if (response.request?.url.origin != request.uri.origin ||
            error.statusCode != 500 ||
            error.responseWasHtml ||
            error.retryAfterIsInvalid ||
            error.errorCode !=
                'This backend is still starting and not yet available. '
                    'Please wait for a short time or use another backend.') {
          rethrow;
        }
        final delay = error.retryAfter ?? const Duration(seconds: 1);
        if (expired ||
            delay > const Duration(seconds: 2) ||
            remaining() <= delay) {
          rethrow;
        }
        if (!await unchanged()) {
          throw StateError('The playback connection changed.');
        }
        // Playback can switch immediately on a confirmed backend outage.
        // An instance cooldown still applies across all its backends.
        if (metadataRetry == _MetadataRetry.none ||
            (metadataRetry == _MetadataRetry.preferAlternate &&
                isBackendRetryable(error))) {
          rethrow;
        }
        MusicStartupBudget.current?.checkRequestAfter(delay);
        if (delay > Duration.zero) await _wait(delay);
        if (!await unchanged()) {
          throw StateError('The playback connection changed.');
        }
        if (beforeRequest != null) await beforeRequest();
        if (expired || remaining() <= Duration.zero) {
          throw TimeoutException('Video metadata request expired.');
        }
        // One additional request only, even if it returns another retryable
        // status. Do not restart the usual GET retry or its timeout budget.
        final retried =
            await _readInstance(request, beforeRequest).timeout(remaining());
        if (!await unchanged()) {
          throw StateError('The playback connection changed.');
        }
        return _decodeVideoMetadata(retried);
      }
    }

    return load().timeout(budget, onTimeout: () {
      expired = true;
      throw TimeoutException('Video metadata request expired.');
    });
  }

  Future<_VideoMetadata> _getInteractiveVideoMetadata(
      ServerRequest request, BackendPlayback route, VideoLoadObserver observer,
      {required String videoId,
      required Future<bool> Function() unchanged,
      required _MetadataRetry retry,
      required bool music,
      _PlaybackMetadataProjection? projection,
      _SelectedMetadataFailover? metadataFailover,
      _MusicBrowseLookup? browseLookup,
      _MusicMetadataHandoff? handoff}) async {
    final watchFields = !music &&
        (projection == _PlaybackMetadataProjection.watch ||
            projection == _PlaybackMetadataProjection.playbackOnly);
    final key = (
      request._cacheKey,
      route.preferredServer,
      NetworkProxy.instance.config,
      _sessionRevision,
      watchFields,
      retry,
      route.activityRoute,
      metadataFailover != null,
      handoff?.ready ?? MusicStartupBudget.requestScope,
      PlaybackNetworkMetadataScope.current,
    );
    final saved = _interactiveVideoRequests[key];
    final existing = saved?.hasAbandoned == true ? null : saved;
    if (existing != null) {
      MusicPlaybackTrace.event(MusicPlaybackStage.metadata,
          cache: MusicPlaybackCache.sharedRequest,
          route: musicPlaybackRoute(route));
    }
    final cancellable = metadataFailover?.softDeadline() != null ||
        (metadataFailover?.canAdvance() == true &&
            metadataFailover!.coldHeaderDeadline() != null) ||
        browseLookup != null ||
        handoff != null ||
        observer.admissionChanges != null ||
        observer.usePreparedMusic ||
        MusicStartupBudget.current != null;
    final pending = existing ?? _InteractiveVideoRequest(cancellable);
    pending.add(observer, music: music);
    if (existing == null) {
      _interactiveVideoRequests[key] = pending;
      browseLookup?.abandonRequest = pending.abandon;
      pending.result = _loadInteractiveVideoMetadata(request, pending,
              watchVideoId: watchFields ? videoId : null,
              unchanged: unchanged,
              retry: retry,
              route: route.activityRoute,
              projection: projection,
              metadataFailover: metadataFailover,
              browseLookup: browseLookup,
              handoff: handoff,
              onFreshRequest: observer.onFreshRequest)
          .whenComplete(() {
        pending.onAbandoned = null;
        browseLookup?.abandonRequest = null;
        if (identical(_interactiveVideoRequests[key], pending)) {
          _interactiveVideoRequests.remove(key);
        }
      });
    }

    final detached = Completer<void>();
    final owner = db;
    final profile = owner.profileId;
    final proxy = NetworkProxy.instance.config;
    final session = _sessionRevision;
    bool stillAdmitted() {
      try {
        return identical(db, owner) &&
            owner.profileId == profile &&
            session == _sessionRevision &&
            !NetworkProxy.instance.isChanging &&
            identical(proxy, NetworkProxy.instance.config) &&
            route.isAdmitted(owner);
      } on Object {
        return false;
      }
    }

    bool observerCurrent() {
      try {
        return browseLookup?.sent == true
            ? browseLookup!.canAcceptResponse
            : observer.isCurrent();
      } on Object {
        return false;
      }
    }

    void admissionChanged() {
      if (!stillAdmitted()) {
        pending.abandon();
        return;
      }
      if (observerCurrent()) return;
      if (!detached.isCompleted) detached.complete();
      if (browseLookup != null || !pending.hasActiveObserver) {
        pending.abandon();
      }
    }

    final signals = {
      if (pending.cancellable) ...[
        NetworkProxy.instance.changes,
        InstanceActivityPreferences.revision,
        if (browseLookup != null) playbackHistoryRevision,
      ],
      if (observer.admissionChanges case final signal?) signal,
    };
    for (final signal in signals) {
      signal.addListener(admissionChanged);
    }
    Future<_VideoMetadata> cancelled(Future<void> signal) =>
        signal.then((_) => throw _MetadataCancelled());

    try {
      if (music && pending.musicUnavailable.isCompleted) {
        throw await pending.musicUnavailable.future;
      }
      if (pending.retrying && observer.isCurrent()) observer.onRetry();
      final video = pending.cancellable || music
          ? await Future.any<_VideoMetadata>([
              pending.result,
              if (music)
                pending.musicUnavailable.future.then((error) => throw error),
              if (pending.cancellable) ...[
                cancelled(pending.abandoned.future),
                cancelled(detached.future),
              ],
            ])
          : await pending.result;
      if (!(browseLookup?.canAcceptResponse ?? observer.isCurrent())) {
        throw StateError('The video load was cancelled.');
      }
      return video;
    } on HttpRequestCancelled {
      if (pending.hasAbandoned || detached.isCompleted) {
        throw _MetadataCancelled();
      }
      rethrow;
    } finally {
      for (final signal in signals) {
        signal.removeListener(admissionChanged);
      }
      pending.remove(observer, music: music);
    }
  }

  Future<_VideoMetadata> _loadInteractiveVideoMetadata(
      ServerRequest request, _InteractiveVideoRequest pending,
      {required Future<bool> Function() unchanged,
      String? watchVideoId,
      required _MetadataRetry retry,
      required ActivityInstanceRoute? route,
      _PlaybackMetadataProjection? projection,
      _SelectedMetadataFailover? metadataFailover,
      _MusicBrowseLookup? browseLookup,
      _MusicMetadataHandoff? handoff,
      void Function()? Function(bool racingBrowse)? onFreshRequest}) {
    const budget = Duration(seconds: 15);
    final started = _now();
    final server = request.server;
    final watchScope =
        watchVideoId != null && server != null && projection != null
            ? (server, projection, NetworkProxy.instance.revision)
            : null;
    final useFullResponse = watchScope != null &&
        _watchFullResponseUntil[watchScope]?.isAfter(started) == true;
    final initial = useFullResponse ? request.withoutVideoFields() : request;
    var expired = false;
    Duration remaining() => budget - _now().difference(started);
    final winner = handoff == null ? null : Completer<_VideoMetadata>();
    var browseWon = false;
    var blocksHandoff = false;
    var checkingFreshReply = false;
    var verifyingErrorReply = false;
    var receivingSuccessBody = false;
    var provisionalGatewayReply = false;
    Object Function()? incompleteRefusal;
    Video? ready;
    final admitted = metadataFailover?.canAdvance() == true;
    final adaptiveDeadline = admitted ? metadataFailover!.softDeadline() : null;
    final coldHeaderDeadline = admitted && adaptiveDeadline == null
        ? metadataFailover!.coldHeaderDeadline()
        : null;
    final softDeadline = adaptiveDeadline ?? coldHeaderDeadline;
    final musicBodyIdle =
        softDeadline != null && metadataFailover?.trackMusicBody == true
            ? Stopwatch()
            : null;
    final canRotate = route?.hasBackups == true;
    final monitorReply = handoff != null ||
        softDeadline != null ||
        metadataFailover?.trackMusicBody == true ||
        canRotate;
    final watchHedge = metadataFailover?.watchHedge;
    final softStop = softDeadline == null || watchHedge != null
        ? null
        : Completer<Response>();
    Timer? softTimer;
    _MetadataSoftTimeout? softTimeout;
    void Function()? finishFreshRequest;
    void stopFreshRequest() {
      softTimer?.cancel();
      softTimer = null;
      final finish = finishFreshRequest;
      finishFreshRequest = null;
      try {
        finish?.call();
      } on Object {
        // The optional native warmup cleanup cannot change a metadata result.
      }
    }

    pending.onAbandoned = stopFreshRequest;

    void useBrowseIfReady() {
      final prepared = ready;
      if (winner == null ||
          winner.isCompleted ||
          prepared == null ||
          checkingFreshReply ||
          blocksHandoff ||
          provisionalGatewayReply ||
          !pending.hasActiveObserver) {
        return;
      }
      browseWon = true;
      pending.abortTransport();
      stopFreshRequest();
      handoff?.used();
      winner.complete(_musicMetadataFromPrepared(prepared));
    }

    void beforeBody(http.BaseResponse head, bool provisional) {
      final status = head.statusCode;
      final success = !provisional && status >= 200 && status < 300;
      if (success) {
        musicBodyIdle?.reset();
        musicBodyIdle?.start();
      }
      final coldWatch = coldHeaderDeadline != null && watchHedge != null;
      if (coldHeaderDeadline != null && (!success || musicBodyIdle == null)) {
        softTimer?.cancel();
        softTimer = null;
      }
      verifyingErrorReply = status >= 400;
      // A late primary may still return a refusal or a private placeholder.
      watchHedge?.holdBackup(verifyingErrorReply || coldWatch);
      receivingSuccessBody = success;
      provisionalGatewayReply = provisional && verifyingErrorReply;
      if (!provisional &&
          (status >= 400 && status < 500 ||
              status >= 400 && head.headers.containsKey('retry-after'))) {
        blocksHandoff = true;
      }
      incompleteRefusal = null;
      if (metadataFailover == null && !canRotate) return;
      final uri = head.request?.url ?? request.uri;
      final gateway = isNerdVpnUrl(uri.toString());
      if (status == 503 && gateway) {
        // A completed gateway 503 still needs its body to distinguish access
        // errors from a backend outage. An unfinished body proves neither.
        incompleteRefusal = () => const GatewayTransportUnavailable();
        return;
      }
      if (status < 400 ||
          ((status >= 500 || status == 408) &&
              !head.headers.containsKey('retry-after'))) {
        return;
      }
      final retryAfter = _retryAfter(head);
      final retryAt = retryAfter == null ? null : _now().add(retryAfter);
      final isHtml =
          head.headers['content-type']?.toLowerCase().contains('html') == true;
      incompleteRefusal = () {
        final left = retryAt?.difference(_now());
        return InvidiousServiceError(
          status == 429
              ? 'Too many requests. Try again later.'
              : _errorMessage(null, isHtml, status),
          statusCode: status,
          responseWasHtml: isHtml,
          retryAfter: left?.isNegative == true ? Duration.zero : left,
          retryAfterIsInvalid:
              retryAfter == null && head.headers.containsKey('retry-after'),
          isGatewayResponse: gateway,
        );
      };
    }

    void beforeResponse(Response response) {
      if (browseLookup?.done.isCompleted == true) {
        throw const _RetiredBrowseResponse();
      }
      if (browseWon ||
          softTimeout != null ||
          pending.hasAbandoned ||
          (browseLookup == null && !pending.hasActiveObserver)) {
        throw const HttpRequestCancelled();
      }
      // A foreground response that already arrived keeps priority while its
      // connection and message are checked, including a private placeholder.
      checkingFreshReply = true;
    }

    Future<void> checkCurrent({bool acceptingResponse = false}) async {
      bool active() =>
          !browseWon &&
          !pending.hasAbandoned &&
          (acceptingResponse && browseLookup != null
              ? browseLookup.canAcceptResponse
              : pending.hasActiveObserver);
      if (browseWon || pending.hasAbandoned) throw const HttpRequestCancelled();
      if (!active() || !await unchanged() || !active()) {
        throw StateError('The video or playback connection changed.');
      }
      if (expired || remaining() <= Duration.zero) {
        throw TimeoutException('Video metadata request expired.');
      }
    }

    void onForegroundDispatch() {
      finishFreshRequest = onFreshRequest?.call(handoff?.isPending() ?? false);
      final deadline = softDeadline;
      if (deadline == null ||
          deadline >= remaining() ||
          metadataFailover?.canAdvance() != true) {
        return;
      }
      const bodyGrace = Duration(milliseconds: 400);
      void armSoftTimeout(Duration wait, {required bool usedBodyGrace}) {
        softTimer = Timer(wait, () async {
          try {
            await checkCurrent();
            final currentDeadline = metadataFailover?.softDeadline() ??
                metadataFailover?.coldHeaderDeadline();
            if (softTimer == null ||
                checkingFreshReply ||
                blocksHandoff ||
                verifyingErrorReply ||
                currentDeadline == null ||
                currentDeadline > deadline ||
                metadataFailover?.canAdvance() != true) {
              return;
            }
          } on Object {
            return;
          }
          final scope = PlaybackNetworkMetadataScope.current;
          var hasHandoff = false;
          try {
            hasHandoff = scope != null && await scope.waitForRecentTransition();
            await checkCurrent();
          } on Object {
            return;
          }
          if (softTimer == null ||
              checkingFreshReply ||
              blocksHandoff ||
              verifyingErrorReply ||
              pending.hasAbandoned ||
              metadataFailover?.canAdvance() != true) {
            return;
          }
          if (hasHandoff) {
            if (remaining() > bodyGrace) {
              armSoftTimeout(bodyGrace, usedBodyGrace: true);
            }
            return;
          }
          if (receivingSuccessBody && musicBodyIdle != null) {
            // A Music body may take several windows to finish. Bound silence
            // between nonempty chunks under the original hard request limit.
            final idleRemaining = deadline - musicBodyIdle.elapsed;
            if (idleRemaining > Duration.zero) {
              armSoftTimeout(idleRemaining, usedBodyGrace: false);
              return;
            }
          } else if (receivingSuccessBody && !usedBodyGrace) {
            if (remaining() > bodyGrace) {
              armSoftTimeout(bodyGrace, usedBodyGrace: true);
            }
            return;
          }
          if (watchHedge != null) {
            watchHedge.start();
            return;
          }
          expired = true;
          final timeout = softTimeout = _MetadataSoftTimeout(
              usedBodyGrace ? deadline + bodyGrace : deadline);
          pending.abortTransport();
          softStop!.completeError(timeout);
        });
      }

      armSoftTimeout(deadline, usedBodyGrace: false);
    }

    _VideoMetadata decode(Response reply, {bool fullResponse = false}) {
      final metadata = _decodeVideoMetadata(reply,
          projection: projection, fullResponse: fullResponse);
      final server = request.server;
      if (handoff != null && server != null) {
        final cooldown = _recordingCooldown(server);
        if (cooldown != null) throw RecordingRetryCooldown(cooldown);
      }
      return metadata;
    }

    Future<Response> read(ServerRequest candidate,
        {required bool first}) async {
      // Each dispatch owns its response headers, including a same-route retry.
      incompleteRefusal = null;
      try {
        return await pending.read(() => _readInstance(candidate, checkCurrent,
            playbackMetadata: true,
            beforeBody: monitorReply ? beforeBody : null,
            onSuccessBodyChunk: first ? musicBodyIdle?.reset : null,
            beforeResponse: (first
                    ? handoff != null ||
                        browseLookup != null ||
                        softDeadline != null
                    : handoff != null)
                ? beforeResponse
                : null,
            onDispatch:
                first ? browseLookup?.dispatch ?? onForegroundDispatch : null));
      } catch (error, stack) {
        final refusal = incompleteRefusal;
        if (refusal != null &&
            (error is TimeoutException ||
                error is SocketException ||
                error is HttpException ||
                error is http.ClientException ||
                error is MusicStartupBudgetExceeded)) {
          Error.throwWithStackTrace(refusal(), stack);
        }
        rethrow;
      }
    }

    Future<_VideoMetadata> load() async {
      await checkCurrent();
      Response? response;
      var requestedFullResponse = false;
      try {
        try {
          final network = read(initial, first: true);
          response = softStop == null
              ? await network
              : await Future.any([network, softStop.future]);
        } finally {
          stopFreshRequest();
        }
        await checkCurrent(acceptingResponse: true);
        final reply = response!;
        if (projection == null || useFullResponse) {
          return decode(reply, fullResponse: useFullResponse);
        }
        try {
          return decode(reply);
        } on InvidiousServiceError catch (error) {
          // Partial metadata can be valid. Only explicit field-selection
          // rejection warrants another request on the same route.
          if (!_rejectsVideoFieldSelection(error)) rethrow;
        }
        if ((reply.request?.url.origin ?? request.uri.origin) !=
                request.uri.origin ||
            reply.headers.containsKey('retry-after')) {
          return decode(reply);
        }
        await checkCurrent();
        if (route?.reserveSameInstanceRetry() == false) return decode(reply);
        MusicStartupBudget.current?.checkRequestAfter(Duration.zero);
        requestedFullResponse = true;
        pending.announceRetry();
        final full = request.withoutVideoFields();
        final complete = await read(full, first: false);
        await checkCurrent(acceptingResponse: true);
        final result = decode(complete, fullResponse: true);
        if (watchScope != null &&
            complete.statusCode == 200 &&
            !complete.headers.containsKey('retry-after') &&
            (reply.request?.url ?? request.uri) == request.uri &&
            (complete.request?.url ?? full.uri) == full.uri &&
            result.video.videoId == watchVideoId &&
            _recordingCooldown(watchScope.$1) == null &&
            _watchPlaybackAvailability(result.video, watchScope.$1) ==
                _WatchPlaybackAvailability.playable) {
          final now = _now();
          _watchFullResponseUntil.removeWhere((_, end) => !end.isAfter(now));
          if (_watchFullResponseUntil.length >= 32) {
            _watchFullResponseUntil.remove(_watchFullResponseUntil.keys.first);
          }
          _watchFullResponseUntil[watchScope] =
              now.add(const Duration(minutes: 5));
        }
        return result;
      } catch (error) {
        if (softTimeout case final timeout?) throw timeout;
        if (browseWon ||
            pending.hasAbandoned ||
            error is HttpRequestCancelled) {
          rethrow;
        }
        final scope = PlaybackNetworkMetadataScope.current;
        if (scope != null &&
            retry != _MetadataRetry.none &&
            await scope.shouldRefresh(error)) {
          throw const _RefreshMetadataAfterNetworkHandoff();
        }
        if (requestedFullResponse) rethrow;
        if (error is NerdVpnAccessRequired ||
            error is GatewayAuthenticationRequired ||
            error is GatewayTransportUnavailable ||
            error is InvidiousServiceError && error.blocksFurtherFeedRequests) {
          blocksHandoff = true;
        }
        final reply = response;
        final recordOutage = metadataFailover?.recordOutage;
        if (recordOutage != null &&
            reply != null &&
            error is InvidiousServiceError &&
            const {502, 503, 504}.contains(error.statusCode) &&
            isBackendRetryable(error) &&
            !reply.headers.containsKey('retry-after') &&
            (reply.request?.url.origin ?? request.uri.origin) ==
                request.uri.origin) {
          recordOutage();
          if (metadataFailover!.canAdvance()) {
            throw _AdvanceSelectedMetadata(error);
          }
        }
        if (isRetryablePlaybackConnectionFailure(error) &&
            recordOutage != null &&
            route != null &&
            route.publicContent &&
            _hasEligibleBackup(route) &&
            metadataFailover!.canAdvance()) {
          throw _AdvanceSelectedMetadata(error);
        }
        // Share the initial request. A Music caller can move on immediately
        // even when a concurrent Watch caller needs its normal HTTP 500 retry.
        if (error is InvidiousServiceError &&
            error.statusCode == 500 &&
            error.isUnavailableMusicRecording) {
          pending.musicUnavailable.complete(error);
          if (!pending.hasActiveObserver) rethrow;
        }
        // The already-running saved backup owns recovery from a transient
        // primary failure. Do not launch another primary GET alongside it.
        if (watchHedge?.started == true &&
            isPlaybackMetadataRetryable(error) &&
            reply?.headers.containsKey('retry-after') != true) {
          rethrow;
        }
        final delay = retry == _MetadataRetry.none
            ? null
            : _videoRetryDelay(error, response, request, retry);
        if (expired || delay == null || remaining() <= delay) rethrow;
        checkingFreshReply = false;
        useBrowseIfReady();
        await checkCurrent();
        if (route?.reserveSameInstanceRetry() == false) rethrow;
        MusicStartupBudget.current?.checkRequestAfter(delay);
        pending.announceRetry();
        if (delay > Duration.zero) await _wait(delay);
        await checkCurrent();
        // Keep one budget for transient failures and rate limits. The follow-up
        // uses the exact original request, with no second retry wrapper.
        final retried = await read(initial, first: false);
        await checkCurrent();
        return decode(retried, fullResponse: useFullResponse);
      }
    }

    final network = load().timeout(budget, onTimeout: () {
      expired = true;
      pending.abortTransport();
      stopFreshRequest();
      throw incompleteRefusal?.call() ??
          TimeoutException('Video metadata request expired.');
    });
    if (handoff == null || winner == null) return network;

    unawaited(handoff.ready.then((prepared) {
      ready = prepared;
      useBrowseIfReady();
    }));

    // Only malformed metadata or a transport failure merits a brief chance
    // for the parallel response after the foreground read has already ended.
    // Explicit unavailability, permission and rate-limit replies report as
    // usual, with no added wait.
    Future<void> allowPendingReply() async {
      if (blocksHandoff || winner.isCompleted || expired) return;
      checkingFreshReply = false;
      ready = await handoff.ready
          .timeout(_MusicDetail.joinWindow, onTimeout: () => null);
      useBrowseIfReady();
    }

    bool lacksUsableMetadata(Video video) {
      if (video.videoId != request.uri.pathSegments.last) return true;
      final server = request.server;
      if (server == null ||
          video.title == privateVideoString ||
          !isKnownPublicRecording(video) ||
          !automaticMusicCandidate(video) ||
          !musicVideoAllowed(video)) {
        return false;
      }
      final streams = collectAudioStreamSources(
          video, (url) => proxiedPlaybackMediaUrl(url, server),
          music: true);
      return streams.adaptive.isEmpty && streams.combined.isEmpty;
    }

    unawaited(network.then((metadata) async {
      if (winner.isCompleted) return;
      try {
        if (lacksUsableMetadata(metadata.video)) await allowPendingReply();
      } on Object catch (error, stack) {
        // A retired profile can invalidate the policy check after decoding.
        // Always settle the foreground read, even when validation fails.
        if (!winner.isCompleted) winner.completeError(error, stack);
        return;
      }
      if (!winner.isCompleted) winner.complete(metadata);
    }, onError: (Object failure, StackTrace stack) async {
      final error =
          failure is _AdvanceSelectedMetadata ? failure.cause : failure;
      if (error is TimeoutException ||
          error is SocketException ||
          error is http.ClientException ||
          error is FormatException ||
          error is InvidiousServiceError &&
              (error.statusCode ?? 0) >= 200 &&
              (error.statusCode ?? 0) < 300) {
        await allowPendingReply();
      }
      if (!winner.isCompleted) winner.completeError(failure, stack);
    }));
    return winner.future;
  }

  Duration? _videoRetryDelay(Object error, Response? response,
      ServerRequest request, _MetadataRetry retry) {
    const defaultDelay = Duration(seconds: 1);
    if (isRetryablePlaybackConnectionFailure(error)) return defaultDelay;
    if (error is! InvidiousServiceError ||
        error.isGatewayAccessFailure ||
        response == null ||
        (response.request?.url.origin ?? request.uri.origin) !=
            request.uri.origin ||
        !const {408, 429, 500, 502, 503, 504}.contains(error.statusCode) ||
        (error.statusCode == 500 && error.responseWasHtml)) {
      return null;
    }
    // An explicit backend failure can advance playback immediately when the
    // playback attempt has an alternate. The caller owns the fallback budget.
    if (retry == _MetadataRetry.preferAlternate &&
        isUnavailableBackend(error) &&
        isBackendRetryable(error)) {
      return null;
    }
    final delay = error.localRetryAfterFor(request.uri.toString());
    if (delay != null) {
      return delay <= const Duration(seconds: 2) ? delay : null;
    }
    return error.statusCode == 429 ||
            response.headers.containsKey('retry-after')
        ? null
        : defaultDelay;
  }

  /// Hint from an explicitly selected public Music search backup. Keep no
  /// search text, credentials, media URL or durable playback selection.
  void rememberMusicSearchOrigin(Server server, Iterable<String> publicIds,
      {required bool verified}) {
    if (server.profileId != db.profileId || NetworkProxy.instance.isChanging) {
      return;
    }
    final now = _now();
    final proxyRevision = NetworkProxy.instance.revision;
    final preferenceRevision = InstanceActivityPreferences.revision.value;
    final connection = BackendHealth.connectionFingerprint(server);
    _musicSearchOrigins.removeWhere((_, hint) =>
        !identical(db, hint.owner) ||
        hint.proxyRevision != proxyRevision ||
        hint.preferenceRevision != preferenceRevision ||
        now.isBefore(hint.observed) ||
        now.difference(hint.observed) >= const Duration(minutes: 5));
    for (final id in publicIds) {
      if (!_recordingId.hasMatch(id)) continue;
      if (!verified && _musicSearchOrigins[id]?.verified == true) continue;
      _musicSearchOrigins.remove(id);
      _musicSearchOrigins[id] = (
        owner: db,
        proxyRevision: proxyRevision,
        preferenceRevision: preferenceRevision,
        connection: connection,
        observed: now,
        verified: verified,
      );
      if (_musicSearchOrigins.length > 128) {
        _musicSearchOrigins.remove(_musicSearchOrigins.keys.first);
      }
    }
  }

  /// Try the original recording with the failed request's remaining route
  /// budget. Only definitive misses can subsequently justify a replacement.
  Future<Video?> recoverMissingMusicMetadata(
      Video original, BackendPlayback request,
      {required bool Function() isCurrent}) async {
    final plan = request.activityRoute;
    if (original.musicMetadata == null ||
        !isKnownPublicRecording(original) ||
        request.manualSelection ||
        request.isInstanceFallback ||
        plan?.isPlaybackChoice == true) {
      return null;
    }
    final owner = db;
    final revision = _sessionRevision;
    final preference = InstanceActivityPreferences.revision.value;
    bool current() =>
        isCurrent() &&
        identical(db, owner) &&
        revision == _sessionRevision &&
        preference == InstanceActivityPreferences.revision.value &&
        request.isAdmitted(owner) &&
        (plan == null ||
            plan.hasCurrentPreference &&
                (plan.hasExplicitPrimary ||
                    owner.getAccount(plan.primary.accountId)?.inUse == true));
    void check() {
      if (!current()) {
        throw StateError('The Music playback connection changed.');
      }
    }

    check();
    final hint = _musicSearchOrigins[original.videoId];
    final now = _now();
    final preferBackup = hint != null &&
        identical(hint.owner, owner) &&
        hint.proxyRevision == NetworkProxy.instance.revision &&
        hint.preferenceRevision == preference &&
        !now.isBefore(hint.observed) &&
        now.difference(hint.observed) < const Duration(minutes: 5) &&
        plan?.preferUntriedMusicBackup((server) =>
                server.profileId == owner.profileId &&
                _recordingCooldown(server) == null &&
                hint.connection ==
                    BackendHealth.connectionFingerprint(server)) ==
            true;
    final failed = original.copyWith(
        playbackConnection: request,
        backendPlayback:
            request.server.backendSelector == null ? null : request);
    final missing = MissingMusicPlaybackRecovery()
      ..hasUnconfirmedRoute = request.hadMetadataOutage;
    Object? transportFailure;
    Future<Video?> backups() async {
      if (plan?.hasBackups != true) return null;
      try {
        final found = await fetchPlaybackInstanceFallback(failed,
            isCurrent: current, missingMusic: missing);
        if (found == null) missing.hasUnconfirmedRoute = true;
        return found;
      } catch (error) {
        if (isUnavailableMusicVideo(error)) return null;
        if (!isPlaybackMetadataRetryable(error)) rethrow;
        missing.hasUnconfirmedRoute = true;
        transportFailure = error;
        return null;
      }
    }

    if (preferBackup) {
      final found = await backups();
      check();
      if (found != null) return found;
    }
    if (request.canRetry) {
      try {
        final found = await retryVideoBackend(failed,
            isCurrent: current, missingMusic: missing);
        check();
        if (found != null) return found;
      } catch (error) {
        if (!isPlaybackMetadataRetryable(error)) rethrow;
        transportFailure = error;
        missing.hasUnconfirmedRoute = true;
      }
    }
    if (!preferBackup) {
      final found = await backups();
      check();
      if (found != null) return found;
    }
    if (transportFailure case final failure?) throw failure;
    if (missing.hasUnconfirmedRoute) throw const BackendPlaybackFailure();
    return null;
  }

  /// Recovery changes only the server snapshot on this video, never the saved
  /// preference. Instances may still choose a different extraction backend.
  Future<Video?> retryVideoBackend(Video video,
      {required bool Function() isCurrent,
      void Function(BackendPlayback request)? onRetry,
      MissingMusicPlaybackRecovery? missingMusic}) async {
    var playback = video.backendPlayback;
    final database = db;
    final revision = _sessionRevision;
    bool active() =>
        identical(db, database) && _sessionRevision == revision && isCurrent();
    if (playback == null || !active() || !playback.acquireRecovery()) {
      return null;
    }
    final original = playback;
    final keepWatch =
        video.musicMetadata == null && video.hasOnlinePlaybackDetails;
    try {
      while (active() && await _playbackRouteIsCurrent(playback!, database)) {
        if (!active()) return null;
        final next =
            playback.next(beforePlayback: video.hasIncompletePlaybackMetadata);
        if (next == null) return null;
        playback = next;
        Video loaded;
        try {
          loaded = await _getVideoMetadata(video.videoId, next.server,
              music: video.musicMetadata != null,
              rejectPrivatePlaceholder: true,
              backendRequest: next,
              onBackendRequest: onRetry,
              playbackOnly: keepWatch,
              metadataRetry: next.canRetry
                  ? _MetadataRetry.preferAlternate
                  : _MetadataRetry.sameRoute,
              beforeRequest: () => _requirePlaybackRoute(next, active));
        } catch (error) {
          final missing =
              missingMusic != null && isUnavailableMusicVideo(error);
          if (missingMusic != null && !missing) {
            missingMusic.hasUnconfirmedRoute = true;
          }
          if (!missing && !isBackendRetryable(error)) rethrow;
          if (!active() ||
              !await _playbackRouteIsCurrent(next, database) ||
              !active()) {
            missingMusic?.hasUnconfirmedRoute = true;
            return null;
          }
          if (missing) continue;
          next.recordFailure(error);
          // An outage on the last Music backend does not establish that the
          // recording is missing there. Preserve the metadata error for the
          // decoder so it can try a saved instance or report the outage.
          if (video.musicMetadata != null && !next.canRetry) rethrow;
          continue;
        }
        if (!active() || !await _playbackRouteIsCurrent(next, database)) {
          return null;
        }
        final admitted = loaded.copyWith(
            backendPlayback: next,
            playbackConnection: next,
            playbackSourceId: Object());
        final processed = keepWatch
            ? video.withPlaybackSourceFrom(admitted)
            : await _processVideo(admitted,
                enrichResults: video.musicMetadata == null);
        if (!active() ||
            !await _playbackRouteIsCurrent(next, database) ||
            !active()) {
          return null;
        }
        _recordPlayableBackend(next, processed,
            music: video.musicMetadata != null);
        final preserved = _preservePlaybackVisibility(processed, video);
        next.setPublicRecordingForDecoder(isKnownPublicRecording(preserved) &&
            (video.musicMetadata == null ||
                !database.musicHistoryRecordingPaused));
        return preserved;
      }
      missingMusic?.hasUnconfirmedRoute = true;
      return null;
    } finally {
      original.releaseRecovery();
    }
  }

  /// Resolves an opted-in backup for the named recording recovery action.
  /// This lookup is local. It does not validate or contact the destination.
  Future<Server?> savedRecordingBackup(Server primary,
      {required String videoId}) async {
    if (_recordingId.stringMatch(videoId) != videoId ||
        NetworkProxy.instance.isChanging) {
      return null;
    }
    final owner = db;
    final revision = _sessionRevision;
    final route = BackendPlayback(primary);
    final accounts = await owner.getServers();
    final selected = accounts.where((account) => account.inUse).firstOrNull;
    if (!identical(db, owner) ||
        _sessionRevision != revision ||
        NetworkProxy.instance.isChanging ||
        selected == null ||
        primary.gatewayEnabled != selected.gatewayEnabled ||
        !route.matchesPlaybackConnection(owner, selected)) {
      return null;
    }
    final target = PlaybackInstanceFallback.target(owner, selected, accounts,
        recentlyFailed: (account) => !_rankedRecordingBackupAvailable(account));
    return target != null && _recordingCooldown(target) == null ? target : null;
  }

  bool _usesLegacyRecordingBackup(
      IDbClient owner, InstanceActivity activity, String legacy) {
    final effective = InstanceActivityPreferences.preference(owner, activity);
    return effective.primaryChoice == null &&
        effective.backups.length == 1 &&
        effective.backups.single == legacy;
  }

  bool _sameRecordingConnection(Server expected, Server actual) =>
      expected.gatewayEnabled == actual.gatewayEnabled &&
      BackendPlayback(expected).matches(actual);

  /// Inspect the next eligible destination without spending an attempt or
  /// making a request. The click must still carry this operation's connection.
  Future<Server?> savedRecordingBackupFor(BackendPlayback primaryRequest,
      {required String videoId,
      InstanceActivity activity = InstanceActivity.video}) async {
    final plan = primaryRequest.activityRoute;
    if (_recordingId.stringMatch(videoId) != videoId ||
        primaryRequest.manualSelection ||
        primaryRequest.isInstanceFallback) return null;
    if (plan == null) {
      final legacy = PlaybackInstanceFallback.preference(db);
      if (legacy != null && !_usesLegacyRecordingBackup(db, activity, legacy)) {
        return null;
      }
      return savedRecordingBackup(primaryRequest.preferredServer,
          videoId: videoId);
    }
    final owner = db;
    final revision = _sessionRevision;
    if (!primaryRequest.isAdmitted(owner)) return null;
    await plan.refreshUnavailableRankedBackup(_rankedRecordingBackupAvailable);
    if (!identical(db, owner) ||
        _sessionRevision != revision ||
        !primaryRequest.isAdmitted(owner)) {
      return null;
    }
    return plan.peekNextBackup(
        eligible: (account) => _recordingCooldown(account) == null);
  }

  /// Revalidate the exact backup offered to the user. Public visibility comes
  /// from the initiating surface, and a bare recording ID proves no visibility.
  Future<Video?> fetchRecordingOnSavedBackup(Video original,
          {required Server primary,
          required Server target,
          required bool Function() isCurrent}) =>
      _fetchPlaybackInstanceFallback(original,
          isCurrent: isCurrent,
          expectedPrimary: primary,
          expectedTarget: target);

  /// Opens a fresh source for this recording on the profile's opted-in backup.
  /// Only the playback caller can authorize one attempt after primary recovery.
  Future<Video?> fetchPlaybackInstanceFallback(Video original,
          {required bool Function() isCurrent,
          MissingMusicPlaybackRecovery? missingMusic}) =>
      _fetchPlaybackInstanceFallback(original,
          isCurrent: isCurrent, missingMusic: missingMusic);

  /// A Watch selection that has no loaded display details can defer them
  /// on the admitted backup just as it does on the primary.
  Future<Video?> fetchWatchPlaybackInstanceFallback(Video original,
          {required bool Function() isCurrent,
          required void Function(WatchDetailsLoader) onWatchDetails}) =>
      _fetchPlaybackInstanceFallback(original,
          isCurrent: isCurrent, onWatchDetails: onWatchDetails);

  static final _recordingId = RegExp(r'^[A-Za-z0-9_-]{11}$');

  Future<Video?> _fetchPlaybackInstanceFallback(Video original,
      {required bool Function() isCurrent,
      Server? expectedPrimary,
      Server? expectedTarget,
      void Function(WatchDetailsLoader)? onWatchDetails,
      MissingMusicPlaybackRecovery? missingMusic}) async {
    final source = original.playbackConnection ?? original.backendPlayback;
    if (!isKnownPublicRecording(original) ||
        source?.manualSelection == true ||
        _recordingId.stringMatch(original.videoId) != original.videoId) {
      return null;
    }
    if (source?.activityRoute != null) {
      if (expectedPrimary != null &&
          (source!.isInstanceFallback ||
              !_sameRecordingConnection(
                  expectedPrimary, source.preferredServer))) {
        return null;
      }
      return _fetchNextPlaybackInstance(original, source!, isCurrent,
          expectedTarget: expectedTarget,
          onWatchDetails: onWatchDetails,
          missingMusic: missingMusic);
    }
    if (source?.isInstanceFallback == true) return null;
    final owner = db;
    final profile = owner.profileId;
    final sessionRevision = _sessionRevision;
    final proxy = NetworkProxy.instance.config;
    bool active() =>
        isCurrent() &&
        identical(db, owner) &&
        owner.profileId == profile &&
        _sessionRevision == sessionRevision &&
        !NetworkProxy.instance.isChanging &&
        identical(NetworkProxy.instance.config, proxy);

    final activity = original.musicMetadata == null
        ? InstanceActivity.video
        : InstanceActivity.music;
    final legacy = PlaybackInstanceFallback.preference(owner);
    if (!active() ||
        legacy == null ||
        !_usesLegacyRecordingBackup(owner, activity, legacy)) {
      return null;
    }
    final accounts = await owner.getServers();
    final selected = accounts.where((account) => account.inUse).firstOrNull;
    if (!active() ||
        selected == null ||
        (expectedPrimary != null &&
            (!BackendPlayback(expectedPrimary).matches(selected) ||
                expectedPrimary.gatewayEnabled != selected.gatewayEnabled)) ||
        (source != null &&
            !source.matchesPlaybackConnection(owner, selected))) {
      return null;
    }
    final target = expectedTarget == null
        ? PlaybackInstanceFallback.target(owner, selected, accounts,
            recentlyFailed: (account) =>
                !_rankedRecordingBackupAvailable(account))
        : PlaybackInstanceFallback.admittedTarget(owner, selected,
            PlaybackInstanceFallback.choiceId(owner, expectedTarget));
    if (target == null || _recordingCooldown(target) != null) return null;
    if (expectedTarget != null &&
        (!BackendPlayback(expectedTarget).matches(target) ||
            expectedTarget.gatewayEnabled != target.gatewayEnabled)) {
      return null;
    }
    // Sharing authorizes playback with the destination credentials, not
    // migration or background mirroring of the other profile's account.
    final server = target.profileId == profile
        ? await preparePlaybackServer(serverOverride: target)
        : target;
    final route = BackendPlayback.instanceFallback(selected, server);
    bool admitted() {
      if (!active() || !_usesLegacyRecordingBackup(owner, activity, legacy)) {
        return false;
      }
      final current = owner.getAccount(selected.accountId);
      return current != null && route.matchesPlaybackConnection(owner, current);
    }

    if (!admitted()) return null;
    final Video loaded;
    Map<String, dynamic>? watchDetails;
    try {
      loaded = await _getVideoMetadata(original.videoId, server,
          rejectPrivatePlaceholder: true,
          backendRequest: route,
          playbackOnly: original.musicMetadata == null &&
              original.hasOnlinePlaybackDetails,
          projection:
              onWatchDetails == null ? null : _PlaybackMetadataProjection.watch,
          onWatchDetails: (details) => watchDetails = details,
          loadObserver: VideoLoadObserver(isCurrent: admitted, onRetry: () {}),
          metadataRetry: _MetadataRetry.none);
    } catch (error) {
      if (missingMusic != null && !admitted()) return null;
      if (isBackendRetryable(error) && admitted()) {
        backendHealth.recordInstanceStartupFailure(target);
        route.recordDecoderOutcome(owner, success: false);
      }
      rethrow;
    }
    if (!admitted() ||
        loaded.isUpcoming == true ||
        loaded.hasRestrictedDownloadVisibility) {
      return null;
    }
    final video = _videoOnBackup(original, loaded, route);
    onWatchDetails
        ?.call(_watchDetailsLoader(video, watchDetails, publicProof: loaded));
    return video;
  }

  Future<Video?> _fetchNextPlaybackInstance(
      Video original, BackendPlayback source, bool Function() isCurrent,
      {Server? expectedTarget,
      void Function(WatchDetailsLoader)? onWatchDetails,
      MissingMusicPlaybackRecovery? missingMusic}) async {
    final owner = db;
    final revision = _sessionRevision;
    Map<String, dynamic>? watchDetails;
    final result = await _fetchNextPlaybackInstanceMetadata(
        original.videoId, source, isCurrent,
        playbackOnly:
            original.musicMetadata == null && original.hasOnlinePlaybackDetails,
        expectedTarget: expectedTarget,
        projection:
            onWatchDetails == null ? null : _PlaybackMetadataProjection.watch,
        onWatchDetails: (details) => watchDetails = details,
        missingMusic: missingMusic);
    if (result == null ||
        !identical(db, owner) ||
        revision != _sessionRevision ||
        !isCurrent() ||
        !result.route.isAdmitted(owner)) {
      return null;
    }
    final video = _videoOnBackup(original, result.video, result.route);
    onWatchDetails?.call(
        _watchDetailsLoader(video, watchDetails, publicProof: result.video));
    return video;
  }

  Future<({Video video, BackendPlayback route})?>
      _fetchNextPlaybackInstanceMetadata(
          String videoId, BackendPlayback source, bool Function() isCurrent,
          {required bool playbackOnly,
          _PlaybackMetadataProjection? projection,
          void Function(Map<String, dynamic>?)? onWatchDetails,
          Server? expectedTarget,
          MissingMusicPlaybackRecovery? missingMusic,
          void Function(BackendPlayback request)? onBackendRequest,
          Listenable? admissionChanges,
          bool singleWatchHedge = false,
          bool requireWatchPlaybackSource = false}) async {
    final plan = source.activityRoute!;
    final checkWatchSource = requireWatchPlaybackSource ||
        projection == _PlaybackMetadataProjection.watch;
    final owner = db;
    final revision = _sessionRevision;
    bool active() =>
        identical(db, owner) &&
        _sessionRevision == revision &&
        !NetworkProxy.instance.isChanging &&
        isCurrent();

    if (!active() ||
        !source.isAdmitted(owner) ||
        !plan.acquireInstanceRecovery()) {
      return null;
    }
    bool available(Server account) {
      final eligible = _recordingCooldown(account) == null;
      if (!eligible) missingMusic?.hasUnconfirmedRoute = true;
      return eligible;
    }

    Object? missingFailure;
    var reservedHedge = false;
    try {
      while (active()) {
        if (expectedTarget == null) {
          await plan
              .refreshUnavailableRankedBackup(_rankedRecordingBackupAvailable);
          if (!active() || !source.isAdmitted(owner)) return null;
        }
        final target = expectedTarget == null
            ? plan.takeNextBackup(eligible: available)
            : plan.takeNamedBackup(expectedTarget, eligible: available);
        if (target == null) {
          if (missingFailure != null &&
              missingMusic?.hasUnconfirmedRoute == false &&
              active() &&
              source.isAdmitted(owner) &&
              plan.hasCurrentPreference &&
              plan.backups.every(plan.accountIsCurrent)) {
            throw missingFailure;
          }
          return null;
        }
        reservedHedge = singleWatchHedge;
        if (expectedTarget != null &&
            !_sameRecordingConnection(expectedTarget, target)) return null;
        // Shared playback does not authorize editing its saved credentials.
        final server = target.profileId == owner.profileId
            ? await preparePlaybackServer(serverOverride: target)
            : target;
        final route = source.nextInstance(server);
        bool admitted() => active() && route.isAdmitted(owner);
        if (!active()) return null;
        if (!admitted()) {
          missingMusic?.hasUnconfirmedRoute = true;
          if (expectedTarget != null || singleWatchHedge) return null;
          continue;
        }
        final Video loaded;
        Map<String, dynamic>? watchDetails;
        bool canAdvanceBackup() =>
            admitted() &&
            _recordingCooldown(server) == null &&
            (plan.activity != InstanceActivity.music ||
                !owner.musicHistoryRecordingPaused) &&
            _hasEligibleBackup(plan) &&
            _hasMetadataRequestBudget();
        try {
          loaded = await _getVideoMetadata(videoId, server,
              rejectPrivatePlaceholder: true,
              backendRequest: route,
              metadataFailover: expectedTarget == null &&
                      !singleWatchHedge &&
                      plan.publicContent &&
                      plan.hasBackups
                  ? (
                      canAdvance: canAdvanceBackup,
                      softDeadline: () => null,
                      coldHeaderDeadline: () =>
                          BackendHealth.coldHeaderDeadline,
                      recordOutage: null,
                      trackMusicBody: false,
                      watchHedge: null,
                    )
                  : null,
              playbackOnly: playbackOnly,
              projection: projection,
              onWatchDetails: (details) => watchDetails = details,
              onBackendRequest: onBackendRequest,
              loadObserver: VideoLoadObserver(
                  isCurrent: admitted,
                  onRetry: () {},
                  admissionChanges: admissionChanges),
              metadataRetry: _MetadataRetry.none);
        } catch (error) {
          if (expectedTarget == null && error is RecordingRetryCooldown) {
            missingMusic?.hasUnconfirmedRoute = true;
            plan.releaseUndispatchedBackup();
            reservedHedge = false;
            if (singleWatchHedge) return null;
            continue;
          }
          if (!active()) return null;
          if (!admitted()) {
            missingMusic?.hasUnconfirmedRoute = true;
            if (expectedTarget != null || singleWatchHedge) return null;
            continue;
          }
          if (isUnavailableMusicVideo(error) &&
              (missingMusic != null ||
                  (expectedTarget == null &&
                      plan.activity == InstanceActivity.music))) {
            // A miss on a backup after a primary outage is not proof the
            // recording is unavailable everywhere. Try the remaining choices.
            if (missingMusic != null) missingFailure = error;
            continue;
          }
          missingMusic?.hasUnconfirmedRoute = true;
          if (checkWatchSource && _isInvalidWatchMetadata(error)) {
            if (singleWatchHedge) return null;
            continue;
          }
          if (!isPlaybackMetadataRetryable(error)) {
            if (singleWatchHedge) plan.stopWatchBackups();
            rethrow;
          }
          if (error is! _MetadataSoftTimeout) {
            backendHealth.recordInstanceStartupFailure(target);
            route.recordDecoderOutcome(owner, success: false);
          }
          if (expectedTarget != null) rethrow;
          if (singleWatchHedge) return null;
          continue;
        }
        if (!admitted()) {
          missingMusic?.hasUnconfirmedRoute = true;
          if (expectedTarget != null || singleWatchHedge) return null;
          continue;
        }
        if (loaded.hasRestrictedDownloadVisibility ||
            loaded.title == privateVideoString) {
          if (singleWatchHedge) plan.stopWatchBackups();
          return null;
        }
        if (loaded.isUpcoming == true) {
          missingMusic?.hasUnconfirmedRoute = true;
          // This instance cannot play the known public recording yet.
          if (expectedTarget != null || singleWatchHedge) return null;
          continue;
        }
        if (checkWatchSource) {
          final availability = _watchPlaybackAvailability(loaded, server);
          if (availability == _WatchPlaybackAvailability.blockedOrigin &&
              requireWatchPlaybackSource) {
            if (singleWatchHedge) plan.stopWatchBackups();
            return null;
          }
          if (availability == _WatchPlaybackAvailability.missing) {
            if (singleWatchHedge) return null;
            continue;
          }
        }
        onWatchDetails?.call(watchDetails);
        return (video: loaded, route: route);
      }
      return null;
    } finally {
      // A backup canceled because the primary won may still serve later
      // decoder recovery. Its dispatched attempt remains charged to the cap.
      if (reservedHedge && !active()) plan.restoreCancelledBackup();
      plan.releaseInstanceRecovery();
    }
  }

  Video _preservePlaybackVisibility(Video loaded, Video selection) =>
      loaded.preservingMusicMetadataFrom(selection);

  Video _videoOnBackup(Video original, Video loaded, BackendPlayback route) {
    final admitted = loaded.copyWith(
        lengthSeconds: loaded.lengthSeconds ?? original.lengthSeconds,
        backendPlayback: null,
        playbackConnection: route,
        playbackSourceId: Object());
    if (original.musicMetadata == null && original.hasOnlinePlaybackDetails) {
      return original.withPlaybackSourceFrom(admitted);
    }
    return _preservePlaybackVisibility(
        admitted.copyWith(
            recommendedVideos: loaded.recommendedVideos
                .map((video) => _bindAccountListing(video, route.server))
                .toList()),
        original);
  }

  /// Refresh one admitted source without stacking metadata or backend retries.
  Future<Video> refreshPlaybackVideo(Video video,
          {required bool Function() isCurrent}) =>
      _refreshPlaybackVideo(video, isCurrent: isCurrent, automaticRetry: true);

  /// Refresh the exact admitted transport after the phone changed network.
  /// This neither consumes a backend/source attempt nor records a failure
  /// against the instance. The caller owns the bounded handoff allowance.
  Future<Video> refreshNetworkHandoffPlayback(Video video,
          {required bool Function() isCurrent}) =>
      _refreshPlaybackVideo(video,
          isCurrent: isCurrent, automaticRetry: false, networkHandoff: true);

  /// Load choices on the same route after the user opens the quality picker.
  Future<Video> loadCachedMusicQualityDetails(Video video,
      {required bool Function() isCurrent}) async {
    final route = video.playbackConnection;
    if (video.playbackSourceId is! ReusedMusicAudio ||
        !video.canRoutePublicly ||
        route == null ||
        route.isInstanceFallback) {
      throw StateError('The cached Music route is unavailable.');
    }
    return _refreshPlaybackVideo(video,
        isCurrent: () =>
            isCurrent() && route.activityRoute?.hasCurrentPreference != false,
        automaticRetry: false);
  }

  Future<Video> _refreshPlaybackVideo(Video video,
      {required bool Function() isCurrent,
      required bool automaticRetry,
      bool networkHandoff = false}) async {
    final connection = video.playbackConnection ?? video.backendPlayback;
    if (connection == null) {
      throw StateError('The original playback connection is unavailable.');
    }
    final originalDb = db;
    final sessionRevision = _sessionRevision;
    bool active() =>
        isCurrent() &&
        identical(db, originalDb) &&
        _sessionRevision == sessionRevision &&
        !NetworkProxy.instance.isChanging;
    Future<void> check() async {
      if (!active() ||
          !await _playbackRouteIsCurrent(connection, originalDb) ||
          !active()) {
        throw StateError('The video or playback connection changed.');
      }
    }

    await check();
    if (automaticRetry || networkHandoff) _discardRecentMusicDetail(video);
    if (automaticRetry &&
        connection.activityRoute?.reserveSameInstanceRetry() == false) {
      throw const BackendPlaybackFailure();
    }
    final Video loaded;
    try {
      loaded = await _getVideoMetadata(video.videoId, connection.server,
          rejectPrivatePlaceholder: true,
          backendRequest: connection,
          playbackOnly:
              video.musicMetadata == null && video.hasOnlinePlaybackDetails,
          loadObserver: VideoLoadObserver(isCurrent: active, onRetry: () {}),
          metadataRetry: _MetadataRetry.none);
    } catch (error) {
      await check();
      if (automaticRetry &&
          error is! PlaybackNetworkOffline &&
          error is! PlaybackNetworkRecoveryInProgress) {
        connection.recordFailure(error);
      }
      rethrow;
    }
    await check();
    if (loaded.videoId != video.videoId) {
      throw const FormatException('The server returned another video.');
    }
    if (automaticRetry) {
      _recordPlayableBackend(connection, loaded,
          music: video.musicMetadata != null);
    }
    // A refresh can narrow this occurrence's known visibility. Missing fields
    // retain prior evidence, and newly public flags cannot authorize backups.
    final refreshed = video
        .copyWith(
            isListed: loaded.isListed == false ? false : video.isListed,
            paid: loaded.paid == true ? true : video.paid,
            premium: loaded.premium == true ? true : video.premium,
            watchSource: video.watchSource ??
                (loaded.hasRestrictedDownloadVisibility
                    ? WatchVideoAccount.fromServer(connection.server)
                    : null),
            downloadPlaybackOnly: false,
            formatStreams: loaded.formatStreams,
            adaptiveFormats: loaded.adaptiveFormats,
            dashUrl: loaded.dashUrl,
            hlsUrl: loaded.hlsUrl,
            captions: loaded.captions,
            storyboards: loaded.storyboards,
            chapters: video.chaptersAfterRefresh(loaded),
            lengthSeconds: loaded.lengthSeconds ?? video.lengthSeconds,
            isShort: loaded.isShort || video.isShort,
            playbackConnection: connection,
            playbackSourceId: Object())
        .withFreshPlaybackMedia();
    connection.setPublicRecordingForDecoder(isKnownPublicRecording(refreshed) &&
        (video.musicMetadata == null ||
            !originalDb.musicHistoryRecordingPaused));
    return refreshed;
  }

  Future<Video> _processVideo(Video video,
      {required bool enrichResults}) async {
    if (enrichResults) video = (await DeArrow.processVideos([video]))[0];
    final allowed =
        await postProcessVideos(video.recommendedVideos, enrichResults: false);
    final source = video.playbackConnection?.server;
    video = video.copyWith(
        recommendedVideos:
            allowed.map((item) => _bindAccountListing(item, source)).toList());
    return video;
  }

  Future<VideoTranscript> getTranscript(
    String videoId,
    Caption caption, {
    Server? serverOverride,
    bool Function()? isCurrent,
  }) async {
    final server = serverOverride ?? await db.getCurrentlySelectedServer();
    _checkCaptionScope(isCurrent);
    if (server.profileId != db.profileId) {
      throw StateError('The transcript belongs to a different profile.');
    }
    try {
      return await _getTranscript(videoId, caption,
          serverOverride: server, sharedPlaybackCurrent: isCurrent);
    } catch (error) {
      if (_captionAccessFailure(error)) rethrow;
      return _getWatchCaptionTranscript(videoId, caption, server,
          sharedPlaybackCurrent: isCurrent);
    }
  }

  /// Load a list entry's transcript without entering the playback pipeline.
  Future<VideoTranscript?> getVideoCardTranscript(
    Video video,
    WatchVideoSelection selection, {
    required String lastSubtitleLabel,
    required String languageCode,
    required bool Function() isCurrent,
  }) async {
    final database = db;
    final profile = database.profileId;
    final revision = sessionRevision;
    final proxyRevision = NetworkProxy.instance.revision;
    final preferenceRevision = InstanceActivityPreferences.revision.value;
    final playback = video.playbackConnection ?? video.backendPlayback;
    final source = selection.source;
    final account = source?.resolve(database);
    final requiresSelectedAccount = account == null &&
        (!selection.publicContent ||
            InstanceActivityPreferences.preference(
                        database, InstanceActivity.video)
                    .primaryChoice ==
                null);
    if ((source != null && account == null) ||
        (playback != null &&
            (playback.server.profileId != profile ||
                playback.preferredServer.profileId != profile ||
                (account != null &&
                    (playback.server.accountId != account.accountId ||
                        playback.server.url != account.url))))) {
      throw StateError('The original transcript account is unavailable.');
    }

    bool scopeCurrent() =>
        isCurrent() &&
        identical(db, database) &&
        profile == database.profileId &&
        revision == sessionRevision &&
        !NetworkProxy.instance.isChanging &&
        proxyRevision == NetworkProxy.instance.revision &&
        (playback?.isAdmitted(database) ?? true) &&
        (!selection.publicContent ||
            preferenceRevision == InstanceActivityPreferences.revision.value);

    _checkCaptionScope(scopeCurrent);
    final origin = playback?.server ??
        (await ActivityInstanceRoute.resolve(
          database,
          InstanceActivity.video,
          publicContent: selection.publicContent,
          originatingAccount: account,
          allowSharedBackups: false,
        ))
            .primary;
    _checkCaptionScope(scopeCurrent);
    final server = await preparePlaybackServer(serverOverride: origin);
    final connection = BackendPlayback(server);
    bool current() {
      if (!scopeCurrent() || server.profileId != profile) return false;
      if (playback != null) return true;
      final saved = database.getAccount(server.accountId);
      return saved != null &&
          saved.gatewayEnabled == server.gatewayEnabled &&
          connection.matchesConnection(saved) &&
          (!requiresSelectedAccount || saved.inUse);
    }

    void check() => _checkCaptionScope(current);
    check();
    // Only captions with known provenance may bypass metadata discovery.
    final metadata = video.captions.isNotEmpty &&
            (playback != null || video.watchSource != null)
        ? video
        : await _getScopedVideoMetadata(video.videoId, server, check);
    check();
    if (metadata.title == Video.privatePlaceholderTitle ||
        (selection.publicContent && metadata.hasRestrictedDownloadVisibility)) {
      throw StateError('The recording is unavailable on this instance.');
    }
    if (metadata.captions.isEmpty) return null;
    final index = Caption.preferredIndex(metadata.captions,
        lastLabel: lastSubtitleLabel, languageCode: languageCode);
    final transcript = await getTranscript(
        video.videoId, metadata.captions[index],
        serverOverride: server, isCurrent: current);
    check();
    return transcript;
  }

  ///Loads the selected track through the same account and extraction backend
  ///as the playing video. The structured endpoint avoids instances whose
  ///timedtext-backed captions endpoint returns an empty successful response.
  Future<String> getPlaybackCaptions(
    String videoId,
    Caption caption, {
    required Server server,
  }) =>
      _getPlaybackCaptions(videoId, caption, server: server);

  Future<String> getSharedPlaybackCaptions(
    String videoId,
    Caption caption, {
    required Server server,
    required bool Function() isCurrent,
  }) =>
      _getPlaybackCaptions(videoId, caption,
          server: server, sharedPlaybackCurrent: isCurrent);

  Future<String> _getPlaybackCaptions(
    String videoId,
    Caption caption, {
    required Server server,
    bool Function()? sharedPlaybackCurrent,
  }) async {
    try {
      return (await _getTranscript(videoId, caption,
              serverOverride: server,
              forPlayback: true,
              sharedPlaybackCurrent: sharedPlaybackCurrent))
          .toWebVtt();
    } catch (error) {
      if (_captionAccessFailure(error)) rethrow;
      return (await _getWatchCaptionTranscript(videoId, caption, server,
              forPlayback: true, sharedPlaybackCurrent: sharedPlaybackCurrent))
          .toWebVtt();
    }
  }

  Future<ServerRequest> _buildCaptionRequest(String path,
      {required Server server,
      bool Function()? sharedPlaybackCurrent,
      Map<String, String>? pathParams,
      Map<String, String?>? query,
      String accept = 'application/json'}) {
    if (sharedPlaybackCurrent == null) {
      return buildRequest(path,
          pathParams: pathParams,
          query: query,
          accept: accept,
          serverOverride: server);
    }
    _checkCaptionScope(sharedPlaybackCurrent);
    return _buildRequest(path,
        pathParams: pathParams,
        query: query,
        accept: accept,
        migrateNerdVpnKey: false,
        serverOverride: server);
  }

  void _checkCaptionScope(bool Function()? isCurrent) {
    if (isCurrent?.call() == false) {
      throw StateError('The playback connection changed.');
    }
  }

  bool _captionAccessFailure(Object error) =>
      error is NerdVpnAccessRequired ||
      error is GatewayAuthenticationRequired ||
      error is GatewayTransportUnavailable ||
      error is StateError ||
      error is HandshakeException ||
      (error is SocketException && error.osError == null) ||
      (error is InvidiousServiceError &&
          (error.isGatewayAccessFailure ||
              error.retryAfterIsInvalid ||
              (error.retryAfter ?? Duration.zero) > Duration.zero ||
              const {401, 403, 429}.contains(error.statusCode)));

  Future<void> _cancelResponseRead(Future<void> Function() cancel) async {
    try {
      await cancel();
    } catch (_) {
      // Cleanup cannot replace an HTTP refusal or timeout.
    }
  }

  Future<Response> _captionResponse(ServerRequest request,
      {bool Function()? sharedPlaybackCurrent}) {
    const timeout = Duration(seconds: 15);
    const maxBodyBytes = 4 * 1024 * 1024;
    var expired = false;
    StreamIterator<List<int>>? activeBody;

    Future<Response> read() async {
      _checkCaptionScope(sharedPlaybackCurrent);
      final get = http.Request('GET', request.uri)..followRedirects = false;
      get.headers.addAll(request.headers);
      final response = await _sameOriginClient.send(get);
      final retryAfter = _retryAfter(response);
      final retryAfterIsInvalid =
          response.headers.containsKey('retry-after') && retryAfter == null;
      final refused = const {401, 403, 429}.contains(response.statusCode) ||
          (response.statusCode >= 400 &&
              (retryAfterIsInvalid ||
                  (retryAfter ?? Duration.zero) > Duration.zero));
      if (expired || refused || sharedPlaybackCurrent?.call() == false) {
        // A refusal or a response whose headers arrived after the deadline
        // never needs its body. Do not wait for stream cleanup to finish.
        unawaited(_cancelResponseRead(() => response.stream
            .listen(null, onError: (Object _, StackTrace __) {})
            .cancel()));
        _checkCaptionScope(sharedPlaybackCurrent);
        if (expired) throw TimeoutException('Caption request expired', timeout);
        throw InvidiousServiceError('Caption request refused',
            statusCode: response.statusCode,
            retryAfter: retryAfter,
            retryAfterIsInvalid: retryAfterIsInvalid);
      }
      final body = StreamIterator(response.stream);
      activeBody = body;
      final bytes = BytesBuilder(copy: false);
      try {
        while (await body.moveNext()) {
          _checkCaptionScope(sharedPlaybackCurrent);
          final chunk = body.current;
          if (chunk.length > maxBodyBytes - bytes.length) {
            throw InvidiousServiceError('Caption response is too large');
          }
          bytes.add(chunk);
        }
        _checkCaptionScope(sharedPlaybackCurrent);
        return Response.bytes(bytes.takeBytes(), response.statusCode,
            request: response.request, headers: response.headers);
      } finally {
        activeBody = null;
        unawaited(_cancelResponseRead(body.cancel));
      }
    }

    return read().timeout(timeout, onTimeout: () {
      expired = true;
      final body = activeBody;
      if (body != null) unawaited(_cancelResponseRead(body.cancel));
      throw TimeoutException('Caption request expired', timeout);
    });
  }

  Future<VideoTranscript> _getWatchCaptionTranscript(
      String videoId, Caption caption, Server server,
      {bool forPlayback = false,
      bool Function()? sharedPlaybackCurrent}) async {
    try {
      final watch = await _buildCaptionRequest('/watch',
          query: {'v': videoId},
          accept: 'text/html',
          server: server,
          sharedPlaybackCurrent: sharedPlaybackCurrent);
      final page = await _captionResponse(watch,
          sharedPlaybackCurrent: sharedPlaybackCurrent);
      if (page.statusCode != 200) {
        throw InvidiousServiceError('The instance caption page is unavailable',
            statusCode: page.statusCode, retryAfter: _retryAfter(page));
      }
      final origin = Uri.parse(server.url);
      final prefix = origin.path.replaceFirst(RegExp(r'/$'), '');
      final paths = {
        '$prefix/api/v1/captions/$videoId',
        '$prefix/companion/api/v1/captions/$videoId',
      };
      final candidates = <Uri>{};
      final document = html.parse(utf8.decode(page.bodyBytes));
      final tracks = document
          .querySelectorAll('video#player track')
          .where((track) =>
              const {'captions', 'subtitles'}
                  .contains(track.attributes['kind']) &&
              track.attributes['label'] == caption.label)
          .toList();
      for (final track in tracks) {
        final language = track.attributes['srclang'];
        // Some instance player pages omit srclang. Infer it from the exact
        // selected label only when no other same-label track can conflict,
        // including tracks whose URL will fail admission below.
        if (language == null
            ? tracks.length != 1
            : language.isEmpty || language != caption.languageCode) {
          continue;
        }
        final src = track.attributes['src'];
        if (src == null || src.trim().isEmpty) continue;
        final target = Uri.tryParse(src);
        if (target == null) continue;
        final resolved = watch.uri.resolveUri(target);
        if (!const {'http', 'https'}.contains(resolved.scheme) ||
            resolved.userInfo.isNotEmpty ||
            resolved.origin != origin.origin ||
            !paths.contains(resolved.path)) {
          continue;
        }
        candidates.add(resolved.removeFragment());
      }
      if (candidates.length != 1) {
        throw const FormatException('No unambiguous instance caption track');
      }
      final headers = Map<String, String>.from(watch.headers)
        ..removeWhere((name, _) => name.toLowerCase() == 'accept')
        ..['Accept'] = 'text/vtt';
      // This is the one track advertised by this video's player page. Keep its
      // signed query intact, never log/cache it, and never follow redirects.
      final response = await _captionResponse(
          ServerRequest(
              uri: candidates.single, headers: headers, server: watch.server),
          sharedPlaybackCurrent: sharedPlaybackCurrent);
      final transcript = _webVttTranscript(response, caption,
          preserveRepeatedLines: forPlayback);
      if (transcript.lines.isEmpty) {
        throw const FormatException('Transcript has no usable lines');
      }
      if (forPlayback) transcript.toWebVtt();
      return transcript;
    } catch (error) {
      if (_captionAccessFailure(error) || error is InvidiousServiceError) {
        rethrow;
      }
      throw InvidiousServiceError(
          'Could not load instance captions (${error.runtimeType})');
    }
  }

  Future<VideoTranscript> _getTranscript(
    String videoId,
    Caption caption, {
    Server? serverOverride,
    bool forPlayback = false,
    bool Function()? sharedPlaybackCurrent,
  }) async {
    // Keep the fallback on the original account if the selection changes while
    // a request is pending.
    final server = serverOverride ?? await db.getCurrentlySelectedServer();
    final query = {'label': caption.label};

    VideoTranscript validate(VideoTranscript transcript) {
      if (transcript.lines.isEmpty) {
        throw const FormatException('Transcript has no usable lines');
      }
      if (forPlayback) transcript.toWebVtt();
      return transcript;
    }

    try {
      final request = await _buildCaptionRequest(
        urlGetTranscript,
        pathParams: {':id': videoId},
        query: query,
        server: server,
        sharedPlaybackCurrent: sharedPlaybackCurrent,
      );
      final response = await _captionResponse(request,
          sharedPlaybackCurrent: sharedPlaybackCurrent);
      return validate(VideoTranscript.fromJson(handleResponse(response),
          preserveRepeatedLines: forPlayback));
    } catch (error) {
      if (_captionAccessFailure(error)) rethrow;
      log.warning(
        'Structured transcript unavailable; trying caption fallback '
        '(${error.runtimeType})',
      );
    }

    try {
      final canonicalRequest = await _buildCaptionRequest(
        urlGetCaptions,
        pathParams: {':id': videoId},
        query: query,
        accept: 'text/vtt',
        server: server,
        sharedPlaybackCurrent: sharedPlaybackCurrent,
      );
      final request = _playbackCaptionRequest(canonicalRequest, caption,
          requireMatchingTrack: !forPlayback);
      final response = await _captionResponse(request,
          sharedPlaybackCurrent: sharedPlaybackCurrent);
      return validate(_webVttTranscript(response, caption,
          preserveRepeatedLines: forPlayback));
    } on InvidiousServiceError {
      rethrow;
    } catch (error) {
      if (_captionAccessFailure(error)) rethrow;
      throw InvidiousServiceError(
        'Could not load transcript (${error.runtimeType})',
      );
    }
  }

  VideoTranscript _webVttTranscript(Response response, Caption caption,
      {required bool preserveRepeatedLines}) {
    final body = utf8.decode(response.bodyBytes);
    final contentType = response.headers['content-type']?.toLowerCase() ?? '';
    final isHtml =
        contentType.contains('html') || body.trimLeft().startsWith('<');
    if (response.statusCode < 200 || response.statusCode >= 300 || isHtml) {
      throw InvidiousServiceError(
        isHtml
            ? 'The reverse proxy returned HTML instead of WebVTT'
            : 'Request failed with HTTP ${response.statusCode}',
        statusCode: response.statusCode,
        responseWasHtml: isHtml,
        retryAfter: _retryAfter(response),
      );
    }
    return VideoTranscript.fromWebVtt(body,
        label: caption.label,
        languageCode: caption.languageCode,
        preserveRepeatedLines: preserveRepeatedLines);
  }

  ServerRequest _playbackCaptionRequest(
      ServerRequest canonical, Caption caption,
      {bool requireMatchingTrack = false}) {
    try {
      final origin = Uri.parse(canonical.server!.url);
      final base =
          Uri.parse(origin.toString().endsWith('/') ? '$origin' : '$origin/');
      final advertised = base.resolve(caption.url);
      if (caption.url.trim().isEmpty ||
          advertised.userInfo.isNotEmpty ||
          !const {'http', 'https'}.contains(advertised.scheme) ||
          advertised.origin != origin.origin) {
        return canonical;
      }
      if (requireMatchingTrack) {
        final prefix = origin.path.replaceFirst(RegExp(r'/$'), '');
        final companionPath = canonical.uri.path.replaceFirst(
            '$prefix/api/v1/captions/', '$prefix/companion/api/v1/captions/');
        final query = advertised.queryParametersAll;
        final labels = query['label'];
        if (!{canonical.uri.path, companionPath}.contains(advertised.path) ||
            labels == null ||
            labels.length != 1 ||
            labels.single != caption.label) {
          return canonical;
        }
        for (final key in ['lang', 'tlang']) {
          final languages = query[key];
          if (languages != null &&
              (languages.length != 1 ||
                  caption.languageCode?.isNotEmpty != true ||
                  languages.single != caption.languageCode)) {
            return canonical;
          }
        }
      }
      // Some instances supply a companion path or signed query. Preserve it
      // only on this video's instance; captions never fall back to Google or
      // another origin with account credentials.
      return ServerRequest(
        uri: advertised.removeFragment(),
        headers: canonical.headers,
        server: canonical.server,
      );
    } on FormatException {
      return canonical;
    }
  }

  Future<String> loginWithCookies(
      String serverUrl, String username, String password,
      {Map<String, String>? headers}) async {
    try {
      String url = '$serverUrl/login?type=invidious';
      var map = {'email': username, 'password': password};

      final response = await _sameOriginClient.post(Uri.parse(url),
          body: map, headers: headers);
      if (response.statusCode == 302 &&
          response.headers.containsKey('set-cookie')) {
        // we have a cookie to parse
        return response.headers['set-cookie']!
            .split(';')
            .firstWhere((element) => element.startsWith('SID='));
      } else {
        throw InvidiousServiceError(
            'Unexpected login response (HTTP ${response.statusCode}) or missing session cookie');
      }
    } on TlsException {
      rethrow;
    } catch (err, stacktrace) {
      if (err is InvidiousServiceError) {
        log.severe('Failed to log in with cookies: \n ${err.message}', err,
            stacktrace);
      }
      throw InvidiousServiceError('Wrong username or password');
    }
  }

  Future<String?> _browserToken(Server original,
      {bool Function()? isCurrent}) async {
    if (isCurrent?.call() == false) return null;
    final origin = Uri.tryParse(original.url);
    if (origin == null ||
        !const {'http', 'https'}.contains(origin.scheme) ||
        origin.host.isEmpty ||
        origin.userInfo.isNotEmpty ||
        isOfficialYoutubeUrl(origin)) {
      throw InvidiousServiceError('Select an Invidious instance to sign in.');
    }
    final access = NerdVpnAccess.supports(original)
        ? await NerdVpnAccess.instance.status(original)
        : null;
    // A logout or newer sign-in can finish while native access is being read.
    // Reject it before a browser launch, not only when its token comes back.
    if (isCurrent?.call() == false) return null;
    final retryAt = access?.retryAt;
    if (retryAt != null && retryAt.isAfter(_now())) {
      throw NerdVpnSignInFailed(NerdVpnSignInProblem.cooldown, retryAt);
    }
    if (kIsWeb ||
        defaultTargetPlatform != TargetPlatform.android ||
        GatewayRequestContext.forAccount(
                original.profileId, original.accountId, original.url) ==
            null) {
      throw const GatewayUnsupported();
    }
    // Token login uses the same guarded native browser as protected login,
    // without turning an ordinary account into a persistent gateway session.
    return GatewayAuth.signIn(original,
        persistSession: original.gatewayEnabled,
        title: 'Sign in to Invidious',
        help:
            'Sign in, then authorize this Invidious account. Page scripts are '
            'disabled for privacy; sign-in pages that require JavaScript are unsupported.');
  }

  /// Used before a newly added account has a database record. Pending access is
  /// saved in the native account store, and the caller saves the returned token.
  Future<Server?> authenticateNerdVpn(Server original) async {
    if (!NerdVpnAccess.supports(original)) {
      throw ArgumentError('This server does not support NerdVPN sign-in');
    }
    if (isNerdVpnOnionUrl(original.url)) {
      // Onion gateway cookies remain account-owned alongside the API token.
      return authenticateProtected(original);
    }
    final intent = await NerdVpnAccess.instance.beginAuth(original);
    final token = await _browserToken(original);
    if (token == null) return null;
    final authenticated = original.copyWith(authToken: token, sidCookie: null);
    await NerdVpnAccess.instance
        .authorize(authenticated, token, intent: intent);
    return authenticated;
  }

  Future<String?> logIn(String accountId, {String? profileId}) async {
    final owner = db.forProfile(profileId ?? db.profileId);
    final original = owner.getAccount(accountId);
    if (original == null) {
      throw InvidiousServiceError('Account no longer exists');
    }
    if (NerdVpnAccess.supports(original) && isNerdVpnOnionUrl(original.url)) {
      return (await logInProtected(original))?.authToken;
    }
    final generation = _beginAuthentication(original);
    bool isCurrent() {
      final saved = owner.getAccount(original.accountId);
      return _authenticationAttempts[_accountKey(original)] == generation &&
          saved != null &&
          saved.url == original.url &&
          saved.authToken == original.authToken &&
          saved.sidCookie == original.sidCookie;
    }

    final intent = NerdVpnAccess.supports(original)
        ? await NerdVpnAccess.instance.beginAuth(original)
        : null;
    final token = await _browserToken(original, isCurrent: isCurrent);

    if (token == null) return null;

    Server? server = owner.getAccount(original.accountId);

    if (server != null) {
      if (!isCurrent()) {
        throw InvidiousServiceError('This sign-in was superseded');
      }
      if (token.isEmpty) {
        throw InvidiousServiceError('Sign-in did not return an account token');
      }
      if (intent != null) {
        await NerdVpnAccess.instance.authorize(server, token, intent: intent);
      }
      // queryParameters has already decoded the callback value.
      server = await _storeCredentials(original, generation, authToken: token);
      if (server == null) {
        throw InvidiousServiceError('This sign-in was superseded');
      }
      if (server.inUse) {
        await fileDb.refreshAccount(server);
      }
      await syncAccountHistory(server, database: owner, force: true);

      return server.authToken;
    } else {
      throw InvidiousServiceError('logging in to deleted server');
    }
  }

  Future<Server?> authenticateProtected(Server server) async {
    final intent = NerdVpnAccess.supports(server)
        ? await NerdVpnAccess.instance.beginAuth(server)
        : null;
    final token = await GatewayAuth.signIn(server);
    if (token == null) return null;
    if (token.isEmpty) {
      throw InvidiousServiceError(
          'Protected sign-in did not return an account token');
    }
    final authenticated = server.copyWith(
        authToken: token, sidCookie: null, gatewayEnabled: true);
    if (intent != null) {
      await NerdVpnAccess.instance
          .authorize(authenticated, token, intent: intent);
    }
    return authenticated;
  }

  /// Protected setup creates account-scoped native credentials before the
  /// add-server route can save its new account. A failed save may already have
  /// committed, so only clear a session whose account is verifiably absent.
  Future<void> discardUnsavedSetupSession(Server server) async {
    if (server.id == null ||
        (!server.gatewayEnabled && !NerdVpnAccess.supports(server))) {
      return;
    }
    Future<void> clear() async {
      _beginAuthentication(server);
      try {
        await NerdVpnAccess.instance.clear(server);
      } finally {
        await GatewayAuth.signOut(server);
      }
    }

    if ((await db.getProfiles())
        .any((profile) => profile.id == server.profileId)) {
      final owner = db.forProfile(server.profileId);
      if (owner is SembastSqfDb) {
        // Serialize with another pending save of the same account.
        await owner.db.transaction((txn) async {
          if (!await owner.serversStore.record(server.accountId).exists(txn)) {
            await clear();
          }
        });
        return;
      }
      if (owner.getAccount(server.accountId) != null) return;
    }
    await clear();
  }

  Future<Server?> logOutProtected(Server server) async {
    final generation = _beginAuthentication(server);
    await NerdVpnAccess.instance.clear(server);
    await GatewayAuth.signOut(server);
    final saved = await _storeCredentials(server, generation,
        gatewayEnabled: false,
        clearApiKeyHeader: NerdVpnAccess.supports(server));
    if (saved != null && saved.inUse) {
      await fileDb.refreshAccount(saved);
    }
    return saved;
  }

  Future<Server?> logInAccountWithCookie(
      Server original, String username, String password) async {
    if (NerdVpnAccess.supports(original)) {
      throw InvidiousServiceError(
          'Use browser sign-in for this NerdVPN account');
    }
    final generation = _beginAuthentication(original);
    final cookie = await loginWithCookies(original.url, username, password,
        headers: original.headersForUrl(original.url));
    final saved =
        await _storeCredentials(original, generation, sidCookie: cookie);
    if (saved == null) {
      throw InvidiousServiceError('This sign-in was superseded');
    }
    if (saved.inUse) await fileDb.refreshAccount(saved);
    await syncAccountHistory(saved, force: true);
    return saved;
  }

  Future<Server?> logInProtected(Server original) async {
    final owner = db.forProfile(original.profileId);
    final generation = _beginAuthentication(original);
    final authenticated = await authenticateProtected(original);
    if (authenticated == null) return null;
    final latest = owner.getAccount(original.accountId);
    if (latest == null) {
      await GatewayAuth.signOut(original);
      throw InvidiousServiceError('Account was removed during sign-in');
    }
    if (_authenticationAttempts[_accountKey(original)] != generation ||
        latest.authToken != original.authToken ||
        latest.sidCookie != original.sidCookie) {
      throw InvidiousServiceError('This sign-in was superseded');
    }
    final saved = await _storeCredentials(original, generation,
        authToken: authenticated.authToken, gatewayEnabled: true);
    if (saved == null) {
      throw InvidiousServiceError('This sign-in was superseded');
    }
    if (saved.inUse) await fileDb.refreshAccount(saved);
    await syncAccountHistory(saved, database: owner, force: true);
    return saved;
  }

  Map<String, String> getAuthenticationHeaders(Server s) {
    if (s.authToken != null && s.authToken!.isNotEmpty) {
      log.fine('logged in with token');
      return {'Authorization': 'Bearer ${s.authToken}'};
    } else if (s.sidCookie != null && s.sidCookie!.isNotEmpty) {
      log.fine('logged in with cookie');
      return {'Cookie': s.sidCookie!};
    } else {
      throw InvidiousServiceError(
          'No authentication method provided to access authenticated endpoint');
    }
  }

  Future<List<Video>> _getPublicVideoFeed(String endpoint,
      {Map<String, String>? query, required bool enrichResults}) async {
    final revision = _sessionRevision;
    final req = await buildRequest(endpoint, query: query);
    final response = await _get(req, cache: true);
    final data = handleResponse(response);
    if (data is! List) {
      throw InvidiousServiceError('Expected a list of feed videos',
          statusCode: response.statusCode);
    }
    final videos = Video.parseFeedRows(data);
    if (data.isNotEmpty && videos.isEmpty) {
      throw InvidiousServiceError('The feed contained no readable videos',
          statusCode: response.statusCode);
    }
    if (videos.length == data.length) {
      _cacheBrowse(req, response, videos, revision);
    }
    return postProcessVideos(
        videos.map(WatchVideoSelection.fromPublicListing).toList(),
        enrichResults: enrichResults);
  }

  Future<List<Video>> getTrending({String? type, bool enrichResults = true}) =>
      _getPublicVideoFeed(urlGetTrending, enrichResults: enrichResults, query: {
        'region': db.getSettings(browsingCountry)?.value ?? 'US',
        if (type != null) 'type': type,
      });

  Future<List<Video>> getPopular({bool enrichResults = true}) =>
      _getPublicVideoFeed(urlGetPopular, enrichResults: enrichResults);

  Future<SearchResults> search(String query,
          {SearchType? type,
          int? page,
          SearchSortBy? sortBy,
          SearchDate date = SearchDate.any,
          SearchDuration duration = SearchDuration.any,
          Server? serverOverride,
          bool enrichResults = true}) =>
      _search(query,
          type: type,
          page: page,
          sortBy: sortBy,
          date: date,
          duration: duration,
          serverOverride: serverOverride,
          enrichResults: enrichResults);

  Future<SearchResults> searchMusic(String query, SearchType type,
          Server server, Future<void> Function() beforeRequest) =>
      _search(query,
          type: type,
          serverOverride: server,
          enrichResults: false,
          beforeRequest: beforeRequest);

  /// Music paging uses wire order and counts unsupported rows as page progress.
  Future<List<Object?>> searchMusicPage(
    String query,
    SearchType type,
    int page, {
    required Server server,
    required Future<void> Function() beforeRequest,
  }) {
    Future<List<Object?>> load() => _searchMusicPage(query, type, page,
        server: server, beforeRequest: beforeRequest);
    return MusicPlaybackTrace.browsing(load);
  }

  Future<List<Object?>> _searchMusicPage(
      String query, SearchType type, int page,
      {required Server server,
      required Future<void> Function() beforeRequest}) async {
    final owner = db;
    final revision = _sessionRevision;
    final region = owner.getSettings(browsingCountry)?.value ?? 'US';
    Future<void> check() async {
      await beforeRequest();
      if (revision != _sessionRevision ||
          !identical(db, owner) ||
          (owner.getSettings(browsingCountry)?.value ?? 'US') != region) {
        throw StateError('The music search connection changed.');
      }
    }

    await check();
    final request = await _searchRequest(query,
        type: type, page: page, region: region, serverOverride: server);
    final response = await _get(request, cache: true, beforeRequest: check);
    await check();
    final data = _handleResponse(response, logRoute: urlSearch);
    if (data is! List<Object?>) {
      throw const FormatException('Invalid music search results.');
    }
    musicPages.noteSearchRows(request.server, data);
    // A mixed page may contain malformed rows the Music adapter skips.
    // Keep those responses out of the shared typed browse cache.
    return data;
  }

  Future<ServerRequest> _searchRequest(String query,
          {SearchType? type,
          int? page,
          SearchSortBy? sortBy,
          SearchDate date = SearchDate.any,
          SearchDuration duration = SearchDuration.any,
          Server? serverOverride,
          required String region}) =>
      buildRequest(urlSearch, serverOverride: serverOverride, query: {
        'q': query,
        'type': type?.name,
        'page': page?.toString() ?? '1',
        'sort': sortBy?.name,
        'region': region,
        'date': date != SearchDate.any ? date.name : null,
        'duration': duration != SearchDuration.any ? duration.name : null,
      });

  Future<SearchResults> _search(String query,
      {SearchType? type,
      int? page,
      SearchSortBy? sortBy,
      SearchDate date = SearchDate.any,
      SearchDuration duration = SearchDuration.any,
      Server? serverOverride,
      required bool enrichResults,
      Future<void> Function()? beforeRequest}) async {
    final revision = _sessionRevision;
    final owner = db;
    final profile = owner.profileId;
    final proxy = NetworkProxy.instance;
    final proxyRevision = proxy.revision;
    final req = await _searchRequest(query,
        type: type,
        page: page,
        sortBy: sortBy,
        date: date,
        duration: duration,
        serverOverride: serverOverride,
        region: db.getSettings(browsingCountry)?.value ?? 'US');
    final selected = beforeRequest == null && serverOverride?.inUse == true
        ? req.server
        : null;
    Future<void> Function()? checkSelected;
    if (selected != null) {
      final connection = BackendPlayback(selected);
      checkSelected = () async {
        if (!identical(db, owner) ||
            owner.profileId != profile ||
            revision != _sessionRevision ||
            proxy.isChanging ||
            proxy.revision != proxyRevision) {
          throw const HttpRequestCancelled();
        }
        final saved = owner.getAccount(selected.accountId);
        if (saved == null ||
            !saved.inUse ||
            saved.gatewayEnabled != selected.gatewayEnabled ||
            !connection.matchesConnection(saved)) {
          throw const HttpRequestCancelled();
        }
      };
    }

    final response = await _get(req,
        cache: true,
        sharedPlaybackOwner: selected,
        coalescingScope: selected == null ? null : proxyRevision,
        beforeRequest: checkSelected ?? beforeRequest);
    if (checkSelected != null) await checkSelected();
    final rows = _handleResponse(response, logRoute: urlSearch);
    if (rows is! List) throw const FormatException('Expected search results');
    final results = SearchResults(rawCount: rows.length);
    var malformed = false;
    for (final e in rows) {
      if (e is! Map<String, dynamic>) {
        malformed = true;
        continue;
      }
      try {
        switch (e['type']) {
          case 'video':
            final video = Video.fromJson(e);
            if (video.videoId.trim().isEmpty) {
              malformed = true;
            } else {
              results.videos.add(WatchVideoSelection.fromPublicListing(video));
            }
          case 'playlist':
            final playlist = Playlist.tryParseListing(e);
            if (playlist == null) {
              malformed = true;
            } else {
              results.playlists.add(playlist);
            }
          case 'channel':
            results.channels.add(Channel.fromListing(e));
        }
      } on TypeError {
        malformed = true;
      } on FormatException {
        malformed = true;
      }
    }
    final parsed = [
      ...results.videos,
      ...results.playlists,
      ...results.channels
    ];
    if (malformed && parsed.isEmpty) {
      throw const FormatException('No readable search results');
    }
    if (!malformed) _cacheBrowse(req, response, parsed, revision);

    results.videos = enrichResults
        ? await postProcessVideos(results.videos)
        : await VideoFilter.filterVideos(results.videos
            .where((video) => video.title != privateVideoString)
            .toList());
    return results;
  }

  /// One admitted Invidious request for a recommendation pool. The guard runs
  /// immediately before dispatch, including on an HTTP 429 retry.
  Future<List<Video>> getVideoRecommendationCandidates({
    required Server server,
    required Future<void> Function() beforeRequest,
    String? query,
    String? channelId,
    int page = 1,
  }) async {
    assert(query == null || channelId == null);
    var expired = false;
    Future<void> check() async {
      await beforeRequest();
      if (expired) throw TimeoutException('Discovery request expired.');
    }

    Future<List<Video>> load() async {
      final request = query != null
          ? await buildRequest(urlSearch, serverOverride: server, query: {
              'q': query,
              'type': SearchType.video.name,
              'page': page.toString(),
              'region': db.getSettings(browsingCountry)?.value ?? 'US',
            })
          : channelId != null
              ? await buildRequest(urlGetChannelVideos,
                  pathParams: {':id': channelId}, serverOverride: server)
              : await buildRequest(urlGetUserFeed,
                  authenticated: true,
                  serverOverride: server,
                  query: {'max_results': '20', 'page': '1'});
      final response = await _get(request, beforeRequest: check);
      await check();
      final data = handleResponse(response);
      if (query != null) {
        if (data is! List) {
          throw const FormatException('Invalid search results.');
        }
        final rows = data
            .whereType<Map<String, dynamic>>()
            .where((row) => row['type'] == 'video')
            .toList();
        return Video.parseFeedRows(rows, requireReadable: true)
            .map(WatchVideoSelection.fromPublicListing)
            .toList();
      }
      if (channelId != null) {
        return VideosWithContinuation.fromInstance(data)
            .videos
            .take(20)
            .map(WatchVideoSelection.fromPublicListing)
            .toList();
      }
      final feed = UserFeed.fromInstance(data);
      return [
        for (final video in [...?feed.notifications, ...?feed.videos])
          _bindAccountListing(video, server),
      ];
    }

    await check();
    return load().timeout(const Duration(seconds: 6), onTimeout: () {
      expired = true;
      throw TimeoutException('Discovery request expired.');
    });
  }

  // A subscription source must finish even if request construction, optional
  // enrichment, or notification storage stalls. The expiry guard prevents a
  // late response from starting another request or advancing a feed cursor.
  Future<T> _boundedFeedRead<T>(Future<T> Function(void Function()) read) {
    final database = db;
    final profile = database.profileId;
    final session = _sessionRevision;
    final proxy = NetworkProxy.instance.revision;
    var expired = false;
    void checkDeadline() {
      if (expired) throw TimeoutException('Feed request expired.');
      if (!identical(database, db) ||
          profile != database.profileId ||
          session != _sessionRevision ||
          NetworkProxy.instance.isChanging ||
          proxy != NetworkProxy.instance.revision) {
        throw StateError('The feed connection changed.');
      }
    }

    return read(checkDeadline).timeout(const Duration(seconds: 21),
        onTimeout: () {
      expired = true;
      throw TimeoutException('Feed request expired.');
    });
  }

  Future<List<Video>> _postProcessFeedVideos(List<Video> rows, IDbClient owner,
      {required bool enrichResults}) async {
    final filtered = await postProcessVideos(rows, enrichResults: false);
    if (!enrichResults) return filtered;
    return _enrichDisplayRows(filtered, owner);
  }

  Future<List<Video>> _enrichDisplayRows(
      List<Video> rows, IDbClient owner) async {
    try {
      // Optional title and thumbnail metadata must not hide usable uploads.
      return await DeArrow.processVideos(rows,
          owner: owner, timeout: const Duration(seconds: 4));
    } catch (_) {
      return rows;
    }
  }

  Video _bindAccountListing(Video video, Server? server) =>
      video.canRoutePublicly || video.watchSource != null
          ? video
          : WatchVideoSelection.bind(video, server);

  Future<void> _saveFeedCursor(Future<void> Function() save) async {
    try {
      await save().timeout(const Duration(seconds: 1));
    } catch (error) {
      // Notification bookkeeping is independent of whether this page has
      // usable videos. An unavailable store must not discard the page.
      log.warning(
          'Could not save feed notification cursor: ${error.runtimeType}');
    }
  }

  UserFeed _readAccountFeed(Response response) {
    String? rejection;
    try {
      final data = handleResponse(response);
      if (data case {'error': final String message}) {
        rejection = message;
        throw FormatException(message);
      }
      return UserFeed.fromInstance(data);
    } catch (error) {
      if (response.statusCode < 200 ||
          response.statusCode >= 300 ||
          (error is! InvidiousServiceError && error is! FormatException)) {
        rethrow;
      }
      final message = error is InvidiousServiceError
          ? error.message
          : (error as FormatException).message;
      final html = (error is InvidiousServiceError && error.responseWasHtml) ||
          (response.headers['content-type'] ?? '')
              .toLowerCase()
              .contains('html');
      final retryAfter = _retryAfter(response);
      final invalidDelay =
          response.headers.containsKey('retry-after') && retryAfter == null;
      if (rejection != null ||
          html ||
          invalidDelay ||
          (retryAfter ?? Duration.zero) > Duration.zero) {
        throw InvidiousServiceError(message,
            statusCode: response.statusCode,
            responseWasHtml: html,
            retryAfter: retryAfter,
            retryAfterIsInvalid: invalidDelay,
            errorCode: rejection,
            isGatewayResponse: response.request != null &&
                isNerdVpnUrl(response.request!.url.toString()));
      }
      // A successful response can contain truncated JSON or an unusable
      // envelope. The account's authoritative follow list can still work.
      if (error is FormatException) rethrow;
      throw FormatException(message);
    }
  }

  Future<UserFeed> getUserFeed(
          {int? maxResults,
          int? page,
          bool saveLastSeen = true,
          bool enrichResults = true,
          Server? serverOverride,
          Future<void> Function(Server)? beforeRequest}) =>
      _boundedFeedRead((checkDeadline) async {
        final readStartedAt = DateTime.now().millisecondsSinceEpoch;
        final owner = db.forProfile(db.profileId);
        if (beforeRequest != null && serverOverride != null) {
          await beforeRequest(serverOverride);
        }
        checkDeadline();
        final req = await buildRequest(urlGetUserFeed,
            query: {
              'max_results': maxResults?.toString(),
              'page': page?.toString()
            },
            authenticated: true,
            serverOverride: serverOverride);

        Future<void> check() async {
          checkDeadline();
          if (beforeRequest != null) await beforeRequest(req.server!);
          checkDeadline();
        }

        final rosterRequest = ++_rosterRequest;
        final response = await _get(req, beforeRequest: check);
        await check();
        final feed = await _readSubscriptionResponse(
            owner, req.server, rosterRequest, response, _readAccountFeed);
        final processed = await Future.wait([
          _postProcessFeedVideos(feed.videos ?? [], owner,
              enrichResults: enrichResults),
          _postProcessFeedVideos(feed.notifications ?? [], owner,
              enrichResults: enrichResults),
        ]);
        feed.videos = processed[0]
            .map((video) => _bindAccountListing(video, req.server))
            .toList();
        feed.notifications = processed[1]
            .map((video) => _bindAccountListing(video, req.server))
            .toList();
        await check();

        // A later page cannot advance the notification cursor.
        if (saveLastSeen && (page ?? 1) == 1) {
          final latest =
              feed.notifications?.firstOrNull ?? feed.videos?.firstOrNull;
          if (latest != null && req.server != null) {
            final toSave = SubscriptionNotification(
                latest.videoId, DateTime.now().millisecondsSinceEpoch);
            await _saveFeedCursor(() => fileDb
                .forAccount(req.server!)
                .setLastSubscriptionNotification(toSave,
                    ifNotNewerThan: readStartedAt));
            await check();
          }
        }

        return feed;
      });

  Future<List<SponsorSegment>> getSponsorSegments(
      String videoId, List<SponsorSegmentType> categories) async {
    try {
      return await fetchSponsorSegments(videoId, categories);
    } catch (_) {
      return [];
    }
  }

  /// A download needs to distinguish a missing recording from a failed lookup.
  Future<List<SponsorSegment>> fetchSponsorSegments(
      String videoId, List<SponsorSegmentType> categories) async {
    final uri = Uri.parse(urlGetSponsorSegments).replace(queryParameters: {
      'videoID': videoId,
      if (categories.isNotEmpty)
        'categories': jsonEncode(categories.map((e) => e.segmentName).toList()),
    });
    final response = await _sameOriginClient.get(uri);
    if (response.statusCode == 404) return [];
    if (response.statusCode != 200) {
      throw HttpException('SponsorBlock returned HTTP ${response.statusCode}');
    }
    final Object? entries;
    try {
      entries = jsonDecode(utf8.decode(response.bodyBytes));
    } on FormatException {
      throw const FormatException('SponsorBlock returned malformed JSON');
    }
    if (entries is! List) {
      throw const FormatException('Expected a list of SponsorBlock segments');
    }
    final segments = <SponsorSegment>[];
    for (final entry in entries) {
      if (entry is! Map<String, dynamic>) continue;
      try {
        segments.add(SponsorSegment.fromJson(entry));
      } catch (_) {
        // Keep usable segments if one entry is malformed or unsupported.
      }
    }
    if (entries.isNotEmpty && segments.isEmpty) {
      throw const FormatException('Could not read any SponsorBlock segments');
    }
    return segments;
  }

  Future<DeArrow?> getDeArrow(String videoId) async {
    try {
      String url = urlGetDeArrow.replaceAll(":id", videoId);

      log.fine("calling $url");
      final response = await httpClient
          .get(Uri.parse(url))
          .timeout(const Duration(seconds: 3));
      var body = utf8.decode(response.bodyBytes);
      var deArrow = DeArrow.fromJson(jsonDecode(body));
      deArrow.videoId = videoId;
      return deArrow;
    } catch (err) {
      return null;
    }
  }

  Future<bool> testDeArrowThumbnail(String? url) async {
    if (url == null) return false;
    try {
      final response = await httpClient
          .head(Uri.parse(url))
          .timeout(const Duration(seconds: 3));
      return response.statusCode == 200;
    } on Exception {
      return false;
    }
  }

  Future<SearchSuggestion> getSearchSuggestion(String query) =>
      _getSearchSuggestion(query);

  Future<SearchSuggestion> getMusicSearchSuggestion(String query,
      {required Server server,
      required Future<void> Function() beforeRequest}) {
    final owner = db;
    final revision = _sessionRevision;
    return _getSearchSuggestion(query, server: server, beforeRequest: () async {
      await beforeRequest();
      if (revision != _sessionRevision || !identical(db, owner)) {
        throw StateError('The music search connection changed.');
      }
    });
  }

  Future<SearchSuggestion> _getSearchSuggestion(String query,
      {Server? server, Future<void> Function()? beforeRequest}) async {
    if (query.isEmpty) return SearchSuggestion(query, []);
    await beforeRequest?.call();
    try {
      final request = await buildRequest(urlSearchSuggestions,
          query: {'q': query}, serverOverride: server);
      final response = await _get(request, beforeRequest: beforeRequest);
      await beforeRequest?.call();
      final search = SearchSuggestion.fromJson(
          _handleResponse(response, privateSuggestion: true));
      // Suggestions are text. Escape literal markup before decoding entities.
      search.suggestions = search.suggestions
          .map((suggestion) => suggestion.contains('&')
              ? html.parseFragment(suggestion.replaceAll('<', '&lt;')).text ??
                  suggestion
              : suggestion)
          .toList();
      return search;
    } on InvidiousServiceError {
      rethrow;
    } catch (_) {
      await beforeRequest?.call();
      // Transport and parsing errors can contain the draft in a URI or body.
      throw InvidiousServiceError('Search suggestions are unavailable.');
    }
  }

  /// Checks the instance's stats and the requested video's metadata on the
  /// same account. A probe performs fresh reads without playback side effects.
  Future<InstanceConnectionProbeResult> probeInstanceConnection(Server server,
      {required String videoId,
      required bool Function() isCurrent,
      String? proposedNerdVpnKey,
      int? expectedNerdVpnRevision}) async {
    final database = db;
    final revision = _sessionRevision;
    final network = NetworkProxy.instance;
    final proxyRevision = network.revision;
    final keyOnly =
        proposedNerdVpnKey != null || expectedNerdVpnRevision != null;
    var keyRevision = expectedNerdVpnRevision;
    void check() {
      if (!isCurrent() ||
          !identical(db, database) ||
          database.profileId != server.profileId ||
          revision != _sessionRevision ||
          network.isChanging ||
          proxyRevision != network.revision) {
        throw const InstanceConnectionProbeCancelled();
      }
    }

    Future<Response> read(
        Server requestServer, Uri uri, Map<String, String>? headers) async {
      final request = Request('GET', uri)..followRedirects = false;
      request.headers.addAll(headers ?? const {});
      request.headers.putIfAbsent('Accept', () => 'application/json');
      request.headers['Cache-Control'] = 'no-cache';
      var expired = false;
      StreamIterator<List<int>>? activeBody;
      void checkRequest() {
        check();
        if (expired) throw TimeoutException('Request expired.');
      }

      Future<Response> send() async {
        const maxBodyBytes = 4 * 1024 * 1024;
        final response = await httpClient.send(request);
        try {
          checkRequest();
        } catch (_) {
          unawaited(_cancelResponseRead(() => response.stream
              .listen(null, onError: (Object _, StackTrace __) {})
              .cancel()));
          rethrow;
        }
        final body = activeBody = StreamIterator(response.stream);
        final bytes = BytesBuilder(copy: false);
        try {
          while (await body.moveNext()) {
            checkRequest();
            if (body.current.length > maxBodyBytes - bytes.length) {
              throw InvidiousServiceError('The response was too large.',
                  statusCode: response.statusCode,
                  retryAfter: _retryAfter(response),
                  responseWasHtml: response.headers['content-type']
                          ?.toLowerCase()
                          .contains('html') ==
                      true);
            }
            bytes.add(body.current);
          }
          checkRequest();
          return Response.bytes(bytes.takeBytes(), response.statusCode,
              request: request, headers: response.headers);
        } finally {
          activeBody = null;
          unawaited(_cancelResponseRead(body.cancel));
        }
      }

      checkRequest();
      final response = await GatewayHttpClient.withConnectionProbe(
          requestServer, uri, send,
          checkCurrent: checkRequest,
          keyOnly: keyOnly,
          proposedNerdVpnKey: proposedNerdVpnKey,
          checkNerdVpnRevision: (revision) {
        if (keyRevision != null && keyRevision != revision) {
          throw const InstanceConnectionProbeCancelled();
        }
        keyRevision = revision;
      }).timeout(const Duration(seconds: 15), onTimeout: () {
        expired = true;
        final body = activeBody;
        if (body != null) unawaited(_cancelResponseRead(body.cancel));
        throw TimeoutException('Request expired.');
      });
      checkRequest();
      return response;
    }

    var stage = InstanceConnectionProbeStage.stats;
    Response? lastResponse;
    try {
      check();
      if (proposedNerdVpnKey != null &&
          !NerdVpnAccess.isValidKey(proposedNerdVpnKey)) {
        throw ArgumentError('Invalid NerdVPN API key.');
      }
      if (isNerdVpnOnionUrl(server.url) && !network.config.enabled) {
        throw const NerdVpnAccessRequired('proxyRequired');
      }
      var requestServer = server;
      if (keyOnly) {
        // Test the key independently of any existing WebView or Basic Auth
        // login. Rebuild the selected backend cookie without its co-cookies.
        requestServer = server.copyWith(customHeaders: {
          if (proposedNerdVpnKey == null && expectedNerdVpnRevision == 0)
            for (final entry in server.customHeaders.entries)
              if (NerdVpnAccess.isKeyHeader(entry.key) &&
                  NerdVpnAccess.isValidKey(entry.value))
                entry.key: entry.value,
        });
        final selector = server.backendSelector;
        final selected = selector?.selectedValue(server);
        if (selector != null &&
            (selector.cookieName == 'COMPANION_ID' ||
                selector.preferenceField == 'current_companion') &&
            selector.labelFor(selected) != null) {
          requestServer = selector.withSelection(requestServer, selected);
        }
      }
      final base = server.url.replaceFirst(RegExp(r'/+$'), '');
      final statsUri = Uri.parse('$base$urlStats');
      final stats = await read(
          requestServer, statsUri, requestServer.headersForUrl('$statsUri'));
      lastResponse = stats;
      if (!_isInvidiousStatistics(_handleResponse(stats, logRoute: urlStats))) {
        throw InvidiousServiceError('Invalid Invidious statistics.',
            statusCode: stats.statusCode);
      }

      stage = InstanceConnectionProbeStage.videoMetadata;
      lastResponse = null;
      final request = await _buildRequest(urlGetVideo,
          pathParams: {':id': Uri.encodeComponent(videoId)},
          migrateNerdVpnKey: false,
          serverOverride: requestServer);
      final response = await read(requestServer, request.uri, request.headers);
      lastResponse = response;
      final video = _decodeVideoMetadata(response).video;
      if (video.videoId != videoId) {
        throw InvidiousServiceError('The instance returned a different video.',
            statusCode: response.statusCode);
      }
      if (video.hasIncompletePlaybackMetadata) {
        return InstanceConnectionProbeResult.incomplete;
      }
      if (video.hasEmptyPlaybackFormats &&
          (video.dashUrl?.trim().isEmpty ?? true)) {
        return InstanceConnectionProbeResult.noStreams;
      }
      return InstanceConnectionProbeResult.reachable;
    } on InstanceConnectionProbeCancelled {
      rethrow;
    } catch (error) {
      check();
      if (error is NerdVpnAccessRequired && error.state == 'superseded') {
        throw const InstanceConnectionProbeCancelled();
      }
      throw InstanceConnectionProbeFailure(
          stage,
          error is FormatException && lastResponse != null
              ? InvidiousServiceError('The instance returned invalid data.',
                  statusCode: lastResponse.statusCode)
              : error);
    }
  }

  bool _isInvidiousStatistics(Object? value) =>
      value is Map<String, dynamic> &&
      value['software'] is Map &&
      value['software']['name'] == 'invidious';

  Future<void> validateServer(
      String serverUrl, Map<String, String>? headers) async {
    try {
      String url = serverUrl + urlStats;
      log.info('Calling $url');
      final requestHeaders = Map<String, String>.from(headers ?? {});
      if (!requestHeaders.keys.any((name) => name.toLowerCase() == 'accept')) {
        requestHeaders['Accept'] = 'application/json';
      }
      final response = await _get(
          ServerRequest(uri: Uri.parse(url), headers: requestHeaders));
      final json = handleResponse(response);
      if (json is! Map<String, dynamic>) {
        throw InvidiousServiceError('The instance returned invalid statistics.',
            statusCode: response.statusCode);
      }

      if (_isInvidiousStatistics(json)) {
        return;
      } else {
        throw MissingSoftwareKeyError(jsonEncode(json));
      }
    } catch (err) {
      if (err is InvidiousServiceError ||
          err is CannotAddServerError ||
          err is NerdVpnAccessRequired) {
        rethrow;
      } else {
        throw CannotAddServerError(error: err.toString());
      }
    }
  }

  Future<bool> isLoggedIn() async {
    final owner = db.forProfile(db.profileId);
    return await _authenticatedAccount(owner) != null;
  }

  Future<Server?> _authenticatedAccount(IDbClient owner) async {
    final account = await owner.getCurrentlySelectedServer();
    return hasHistoryAccount(account) ? account : null;
  }

  Future<bool> validateCurrentSession() async {
    final owner = db.forProfile(db.profileId);
    final server = await _authenticatedAccount(owner);
    if (server == null) return false;
    return _validateSession(server);
  }

  /// Validate the account admitted for playback even when another instance is
  /// selected for the rest of the profile.
  Future<bool> validatePlaybackSession(BackendPlayback route,
      {required bool Function() isCurrent}) async {
    final database = db;
    final revision = _sessionRevision;
    bool active() =>
        identical(db, database) && _sessionRevision == revision && isCurrent();
    Future<void> check() => _requirePlaybackRoute(route, active);
    if (!hasHistoryAccount(route.server)) return false;
    await check();
    return _validateSession(route.server, beforeRequest: check);
  }

  Future<bool> _validateSession(Server server,
      {Future<void> Function()? beforeRequest}) async {
    final generation = _authenticationAttempts[_accountKey(server)] ?? 0;
    final rosterRequest = ++_rosterRequest;
    final database = db;
    final owner = database.forProfile(server.profileId);
    final session = _sessionRevision;
    final rosterRevision = recommendationSubscriptionRevision.value;
    final proxyRevision = NetworkProxy.instance.revision;
    bool current() =>
        identical(db, database) &&
        db.profileId == server.profileId &&
        session == _sessionRevision &&
        recommendationSubscriptionRevision.value == rosterRevision &&
        NetworkProxy.instance.revision == proxyRevision &&
        !NetworkProxy.instance.isChanging &&
        generation == (_authenticationAttempts[_accountKey(server)] ?? 0);
    try {
      final req = await buildRequest(urlGetSubscriptions,
          authenticated: true, serverOverride: server);
      // Startup must remain usable when the instance stalls. Bound the response
      // before handling it so a late rejection cannot clear saved credentials.
      final response = await _get(req, beforeRequest: beforeRequest)
          .timeout(const Duration(seconds: 5));
      if (beforeRequest != null) await beforeRequest();
      final selected =
          current() ? await SubscriptionAccount.resolve(owner) : null;
      final source = req.server ?? server;
      final cacheable = selected != null &&
          current() &&
          BackendPlayback(source).matchesConnection(selected);
      final subscriptions = cacheable
          ? await _readSubscriptionResponse(
              owner, source, rosterRequest, response, handleResponse)
          : handleResponse(response);
      if (subscriptions is! Iterable) {
        throw InvidiousServiceError(
          'The subscriptions endpoint returned an unexpected response',
          statusCode: response.statusCode,
        );
      }
      if (cacheable &&
          current() &&
          subscriptions is List &&
          _admitRosterReply(source, rosterRequest)) {
        final follows = _accountFollowRows(subscriptions);
        await _rememberRoster(
            owner, source, follows, _responseCachePolicy(response),
            rosterRequest: rosterRequest,
            complete: follows.length == subscriptions.length &&
                follows.every((row) => canSearchChannel(row.authorId)));
      }
      return true;
    } on InvidiousServiceError catch (error, stackTrace) {
      // Legacy scope failures and unknown gateway responses do not establish
      // that NerdVPN rejected the stored account token.
      if (NerdVpnAccess.supports(server)) rethrow;
      if (!error.isAuthenticationFailure) rethrow;

      // A newer authorized subscriptions read can finish while this startup
      // probe is waiting. Its success also protects the saved login.
      if ((_rosterReplies[(server.profileId, server.accountId)] ?? 0) >
          rosterRequest) {
        return false;
      }
      await _clearAuthentication(server, generation);
      log.warning(
        'Cleared credentials rejected by the Invidious subscriptions endpoint',
        error,
        stackTrace,
      );
      return false;
    }
  }

  Future<void> validateCurrentSessionSafely() async {
    try {
      await validateCurrentSession();
    } catch (error, stackTrace) {
      log.warning(
        'Unable to validate the stored Invidious session',
        error,
        stackTrace,
      );
    }
  }

  Future<void> _clearAuthentication(Server server, int generation) async {
    // A gateway challenge cannot establish that Invidious rejected its token.
    final gateway = await GatewayAuth.status(server);
    if (gateway.enabled) return;
    final loggedOutServer = await _storeCredentials(server, generation);
    if (loggedOutServer == null) return;
    if (!loggedOutServer.inUse) return;

    try {
      await fileDb.refreshAccount(loggedOutServer);
    } catch (error, stackTrace) {
      log.warning(
        'Failed to mirror invalidated credentials to the file database',
        error,
        stackTrace,
      );
    }
  }

  Future<({NerdVpnAccessStatus status, bool verified})> checkNerdVpnAccess(
      Server server,
      {required bool Function() isCurrent}) async {
    final current = _nerdVpnProbeGuard(isCurrent);
    _requireCurrentNerdVpnProbe(current);
    server = await _migrateNerdVpnKey(server);
    final access = NerdVpnAccess.instance;
    var status = await access.status(server);
    _requireCurrentNerdVpnProbe(current);
    if (!status.hasKey) {
      status = await access.check(server);
      _requireCurrentNerdVpnProbe(current);
    }
    var verified = false;
    if (status.hasKey && status.retryAt?.isAfter(_now()) != true) {
      await _verifyNerdVpnKey(server, status, current);
      status = await access.markKeyChecked(server, status);
      verified = status.ready;
    }
    _requireCurrentNerdVpnProbe(current);
    if (status.ready && hasHistoryAccount(server)) {
      await syncAccountHistory(server, force: true);
      _requireCurrentNerdVpnProbe(current);
    }
    return (status: status, verified: verified);
  }

  Future<void> replaceNerdVpnKey(Server server, String key,
      {required bool Function() isCurrent,
      required Future<void> Function(Future<void> Function() commit)
          withAccountChange}) async {
    if (!NerdVpnAccess.isValidKey(key)) {
      throw const FormatException('Enter the complete NerdVPN API key.');
    }
    final current = _nerdVpnProbeGuard(isCurrent);
    _requireCurrentNerdVpnProbe(current);
    final access = NerdVpnAccess.instance;
    final initial = await access.status(server);
    _requireCurrentNerdVpnProbe(current);
    if (initial.retryAt?.isAfter(_now()) == true) {
      throw NerdVpnAccessRequired(initial.state, retryAt: initial.retryAt);
    }
    await _verifyNerdVpnKey(server, initial, current, proposedKey: key.trim());
    await withAccountChange(() async {
      _requireCurrentNerdVpnProbe(current);
      final status = await access.replaceKey(server, key, initial);
      if (!status.ready) throw NerdVpnAccessRequired(status.state);
      _requireCurrentNerdVpnProbe(current);
    });
  }

  bool Function() _nerdVpnProbeGuard(bool Function() isCurrent) {
    final database = db;
    final sessionRevision = _sessionRevision;
    final proxy = NetworkProxy.instance;
    final proxyRevision = proxy.revision;
    return () =>
        identical(db, database) &&
        _sessionRevision == sessionRevision &&
        !proxy.isChanging &&
        proxy.revision == proxyRevision &&
        isCurrent();
  }

  void _requireCurrentNerdVpnProbe(bool Function() isCurrent) {
    if (!isCurrent()) throw const InstanceConnectionProbeCancelled();
  }

  Future<void> _verifyNerdVpnKey(
      Server server, NerdVpnAccessStatus initial, bool Function() isCurrent,
      {String? proposedKey}) async {
    try {
      await probeInstanceConnection(server,
          videoId: setupSampleVideoId,
          proposedNerdVpnKey: proposedKey,
          expectedNerdVpnRevision: initial.revision,
          isCurrent: isCurrent);
    } on InstanceConnectionProbeFailure {
      _requireCurrentNerdVpnProbe(isCurrent);
      final latest = await NerdVpnAccess.instance.status(server);
      _requireCurrentNerdVpnProbe(isCurrent);
      if (latest.revision != initial.revision ||
          latest.authIntent != initial.authIntent) {
        throw const InstanceConnectionProbeCancelled();
      }
      rethrow;
    }
    _requireCurrentNerdVpnProbe(isCurrent);
  }

  Future<Server> _migrateNerdVpnKey(Server original) async {
    if (!NerdVpnAccess.supports(original)) return original;
    final legacyKeys = original.customHeaders.entries
        .where((entry) => NerdVpnAccess.isKeyHeader(entry.key))
        .toList();
    if (legacyKeys.isEmpty) return original;
    final key = jsonEncode([
      original.profileId,
      original.accountId,
      Uri.parse(original.url).origin
    ]);
    final active = _keyMigrations[key];
    if (active != null) {
      final migrated = await active;
      if (migrated.customHeaders.keys.any(NerdVpnAccess.isKeyHeader)) {
        return original;
      }
      return original.copyWith(
          customHeaders: Map<String, String>.from(original.customHeaders)
            ..removeWhere((name, _) => NerdVpnAccess.isKeyHeader(name)));
    }
    final pending = () async {
      final status = await NerdVpnAccess.instance.status(original);
      if (status.state == 'missing' && (status.revision ?? 0) == 0) {
        final imported = await NerdVpnAccess.instance
            .setKey(original, legacyKeys.last.value, expectedRevision: 0);
        if (!imported.ready) return original;
      } else if (!status.ready) {
        // Preserve an existing manual credential until secure storage has
        // accepted it or already holds a working replacement.
        return original;
      }
      final owner = db.forProfile(original.profileId);
      Server strip(Server saved) => saved.copyWith(
          customHeaders: Map<String, String>.from(saved.customHeaders)
            ..removeWhere((name, value) => legacyKeys
                .any((entry) => entry.key == name && entry.value == value)));
      if (owner is SembastSqfDb) {
        await owner.db.transaction((txn) async {
          final record = owner.serversStore.record(original.accountId);
          final data = await record.get(txn);
          if (data == null) return;
          final saved = Server.fromJson(data);
          if (saved.url == original.url) {
            await record.put(txn, strip(saved).toJson());
          }
        });
      } else {
        final saved = owner.getAccount(original.accountId);
        if (saved != null && saved.url == original.url) {
          await owner.upsertServer(strip(saved));
        }
      }
      final saved = owner.getAccount(original.accountId);
      if (saved != null && saved.inUse && saved.url == original.url) {
        await fileDb.refreshAccount(saved);
      }
      return strip(original);
    }();
    _keyMigrations[key] = pending;
    try {
      return await pending;
    } finally {
      if (identical(_keyMigrations[key], pending)) _keyMigrations.remove(key);
    }
  }

  Future<bool> hasSubscriptionAccount() async {
    final owner = db.forProfile(db.profileId);
    return await SubscriptionAccount.resolve(owner) != null;
  }

  /// Captures the owning profile and the source preference for one operation.
  /// A later switch cannot silently send an earlier action to another account.
  Future<_SubscriptionRoute?> _subscriptionRoute() async {
    final database = db;
    final profileId = database.profileId;
    final owner = database.forProfile(profileId);
    final revision = SubscriptionAccount.revision.value;
    final preference = owner.getSettings(subscriptionAccountSetting)?.value;
    final session = _sessionRevision;
    final proxyRevision = NetworkProxy.instance.revision;
    bool current() =>
        identical(db, database) &&
        database.profileId == profileId &&
        session == _sessionRevision &&
        revision == SubscriptionAccount.revision.value &&
        preference == owner.getSettings(subscriptionAccountSetting)?.value &&
        !NetworkProxy.instance.isChanging &&
        proxyRevision == NetworkProxy.instance.revision;

    Future<void> check(Server requested) async {
      if (!current()) throw StateError('The subscription account changed.');
      final latest = await SubscriptionAccount.resolve(owner);
      if (!current() ||
          latest == null ||
          !BackendPlayback(requested).matchesConnection(latest)) {
        throw StateError('The subscription account changed.');
      }
    }

    final server = await SubscriptionAccount.resolve(owner);
    if (!current()) throw StateError('The subscription account changed.');
    if (server == null) {
      _clearSubscriptionReads();
      return null;
    }
    await check(server);
    return (
      owner: owner,
      scope: (
        database: database,
        profile: profileId,
        session: session,
        revision: revision,
        preference: preference,
        proxyRevision: proxyRevision,
        server: server,
      ),
      current: current,
      check: check,
    );
  }

  Future<bool> subscribe(String channelId) =>
      _writeSubscription(channelId, subscribe: true);

  Future<bool> unSubscribe(String channelId) =>
      _writeSubscription(channelId, subscribe: false);

  Future<bool> _writeSubscription(String channelId,
      {required bool subscribe}) async {
    final route = await _subscriptionRoute();
    if (route == null) return false;
    final server = route.scope.server;
    final req = await buildRequest(urlAddDeleteSubscriptions,
        pathParams: {":ucid": channelId},
        authenticated: true,
        serverOverride: server);
    await route.check(req.server ?? server);
    final response = subscribe
        ? await _sameOriginClient.post(req.uri, headers: req.headers)
        : await _sameOriginClient.delete(req.uri, headers: req.headers);
    handleResponse(response);
    // A read admitted before the successful write cannot confirm its result.
    if (route.current()) {
      _subscriptionWriteRevision++;
      _clearSubscriptionReads();
    }
    await invalidateStoredSubscriptionRecommendations(route.owner);
    await route.check(req.server ?? server);
    if (!route.current()) throw StateError('The subscription account changed.');
    final changed = SubscriptionAccount.membershipChanged;
    changed.value = (
      profile: route.scope.profile,
      session: route.scope.session,
      revision: route.scope.revision,
      preference: route.scope.preference,
      accountId: server.accountId,
      channelId: channelId,
      change: (changed.value?.change ?? 0) + 1,
    );
    return true;
  }

  Future<bool> isSubscribedToChannel(String channelId) async {
    final route = await _subscriptionRoute();
    if (route == null) {
      throw StateError('The subscription account is unavailable.');
    }
    return _readCurrentSubscriptions(route,
        useSnapshot: true, result: (list) => list.ids.contains(channelId));
  }

  Future<List<Subscription>> getSubscriptions() async {
    final route = await _subscriptionRoute();
    if (route == null) return [];
    return _readCurrentSubscriptions(route,
        result: (list) => [
              for (final entry in list.entries)
                Subscription(entry.author, entry.authorId),
            ]);
  }

  void _clearSubscriptionReads() {
    _subscriptionRead?.superseded.complete(null);
    _subscriptionRead = null;
    _subscriptionMembership = null;
  }

  Future<T> _readCurrentSubscriptions<T>(
    _SubscriptionRoute route, {
    bool useSnapshot = false,
    required T Function(_SubscriptionList) result,
  }) async {
    while (route.current()) {
      final cached = _subscriptionMembership;
      if (useSnapshot &&
          cached != null &&
          cached.scope == route.scope &&
          cached.expires.isAfter(_now())) {
        return result(cached.list);
      }
      final revision = _subscriptionWriteRevision;
      try {
        final list = await _readSubscriptions(route, revision);
        if (list != null &&
            route.current() &&
            revision == _subscriptionWriteRevision) {
          return result(list);
        }
      } on Object {
        if (!route.current() || revision == _subscriptionWriteRevision) {
          rethrow;
        }
      }
      // Share the replacement read after a write, but keep the original owner.
      await route.check(route.scope.server);
    }
    throw StateError('The subscription account changed.');
  }

  void _checkSubscriptionRead(_SubscriptionRoute route, int revision) {
    if (!route.current()) throw StateError('The subscription account changed.');
    if (revision != _subscriptionWriteRevision) {
      throw StateError('The subscriptions changed during the read.');
    }
  }

  Future<_SubscriptionList?> _readSubscriptions(
      _SubscriptionRoute route, int revision) {
    final active = _subscriptionRead;
    if (active != null && active.scope == route.scope) return active.result;
    _subscriptionMembership = null;
    final read = _SubscriptionRead(route.scope);
    _subscriptionRead = read;
    return read.result = Future.any([
      read.superseded.future,
      _fetchSubscriptions(route, read, revision).whenComplete(() {
        if (identical(_subscriptionRead, read)) _subscriptionRead = null;
      }),
    ]);
  }

  Future<_SubscriptionList> _fetchSubscriptions(
      _SubscriptionRoute route, _SubscriptionRead read, int revision) async {
    final rosterRequest = ++_rosterRequest;
    final server = route.scope.server;
    final req = await buildRequest(urlGetSubscriptions,
        authenticated: true, serverOverride: server);
    Future<void> check() async {
      await route.check(req.server ?? server);
      _checkSubscriptionRead(route, revision);
    }

    final response = await _get(req, beforeRequest: check);
    await check();
    _checkSubscriptionRead(route, revision);
    final Iterable result = await _readSubscriptionResponse<dynamic>(
        route.owner, server, rosterRequest, response, handleResponse);
    await check();
    final entries =
        result.map((entry) => Subscription.fromInstance(entry)).toList();
    final list =
        (entries: entries, ids: {for (final entry in entries) entry.authorId});
    final policy = _responseCachePolicy(response);
    final useSnapshot = _admitRosterReply(server, rosterRequest);
    if (useSnapshot) {
      if (identical(_subscriptionRead, read) && policy.allowed) {
        const brief = Duration(seconds: 15);
        final ttl = policy.maxAge;
        _subscriptionMembership = (
          scope: route.scope,
          expires: _now().add(ttl != null && ttl < brief ? ttl : brief),
          list: list,
        );
      }
      await _rememberRoster(route.owner, server, entries, policy,
          complete: entries.every((row) => canSearchChannel(row.authorId)),
          rosterRequest: rosterRequest);
    }
    await check();
    return list;
  }

  // A late denial cannot erase a more recent success, and a late success
  // cannot restore membership rejected by a newer request.
  bool _admitRosterReply(Server server, int request) {
    final key = (server.profileId, server.accountId);
    if (request < (_rosterReplies[key] ?? 0)) return false;
    _rosterReplies[key] = request;
    return true;
  }

  Future<T> _readSubscriptionResponse<T>(IDbClient owner, Server? server,
      int request, Response response, T Function(Response) read) async {
    try {
      return read(response);
    } on InvidiousServiceError catch (error) {
      final denied = error.statusCode == 401 ||
          error.statusCode == 403 ||
          error.errorCode == 'Invalid scope' ||
          error.message == 'Invalid scope' ||
          (error.isGatewayAccessFailure &&
              const {
                'credentials_required',
                'invalid_credentials',
                'not_yet_eligible',
                'access_disabled',
                'access_denied'
              }.contains(error.errorCode));
      if (denied && server != null && _admitRosterReply(server, request)) {
        final cached = _subscriptionMembership;
        if (cached?.scope.profile == server.profileId &&
            cached?.scope.server.accountId == server.accountId) {
          _subscriptionMembership = null;
        }
        if (SubscriptionRosterCache.read(owner, server) != null) {
          await writeSubscriptionRecommendationCache(owner, null);
        }
      }
      rethrow;
    }
  }

  ({bool allowed, Duration? maxAge}) _responseCachePolicy(Response response) {
    final headers = response.headers;
    final control = (headers['cache-control'] ?? '').toLowerCase();
    const blocked = (allowed: false, maxAge: null);
    if (!_mayRetainResponse(response) ||
        _subscriptionRevalidationRequired.hasMatch(control) ||
        control.contains('must-revalidate') ||
        headers['vary']?.trim() == '*') {
      return blocked;
    }
    Duration? maxAge;
    if (control.contains('max-age')) {
      final match = RegExp(r'(?:^|,)\s*max-age\s*=\s*"?(\d+)"?\s*(?=,|$)')
          .firstMatch(control);
      final seconds = int.tryParse(match?[1] ?? '');
      final age = int.tryParse(headers['age'] ?? '0');
      if (seconds == null || age == null || age < 0 || age >= seconds) {
        return blocked;
      }
      maxAge = Duration(
          seconds: (seconds - age)
              .clamp(0, SubscriptionRosterCache.maximumAge.inSeconds));
    } else if (headers['expires'] case final expires?) {
      final DateTime expiration;
      try {
        expiration = HttpDate.parse(expires);
      } catch (_) {
        // Invalid HTTP dates can throw either HttpException or RangeError.
        return blocked;
      }
      maxAge = expiration.difference(_now());
      if (maxAge <= Duration.zero) return blocked;
    }
    return (allowed: true, maxAge: maxAge);
  }

  Future<void> _rememberRoster(IDbClient owner, Server server,
      List<Subscription> rows, ({bool allowed, Duration? maxAge}) policy,
      {required bool complete,
      void Function(bool Function(), Duration?)? onCachePolicy,
      required int rosterRequest}) async {
    onCachePolicy?.call(
        () =>
            policy.allowed &&
            complete &&
            _rosterReplies[(server.profileId, server.accountId)] ==
                rosterRequest,
        policy.maxAge);
    if (!policy.allowed) {
      // A fresh no-store/no-cache response supersedes any previously reusable one.
      try {
        await writeSubscriptionRecommendationCache(owner, null);
      } on Object {
        // This private response never enters the cache.
      }
    } else if (complete && onCachePolicy == null) {
      await SubscriptionRosterCache.write(
          owner, server, SubscriptionRosterCache.channelNames(rows), _now(),
          maxAge: policy.maxAge);
    }
  }

  List<String>? savedFeedRoster(Server server, {required bool recent}) {
    if (db.profileId != server.profileId) return null;
    final owner = db.forProfile(server.profileId);
    final saved = owner.getAccount(server.accountId);
    if (saved == null || !BackendPlayback(server).matchesConnection(saved)) {
      return null;
    }
    final roster = SubscriptionRosterCache.read(owner, server);
    if (roster == null || !roster.complete || roster.channels.isEmpty) {
      return null;
    }
    final now = _now();
    final age = now.difference(roster.at);
    final limit = recent
        ? const Duration(seconds: 15)
        : SubscriptionRosterCache.maximumAge;
    if (age.isNegative ||
        age >= limit ||
        (roster.expires != null && !now.isBefore(roster.expires!))) {
      return null;
    }
    return roster.channels.keys.toList();
  }

  static List<Subscription> _accountFollowRows(List<dynamic> data) => [
        for (final entry in data)
          if (entry is Map<String, dynamic> &&
              entry['authorId'] is String &&
              (entry['authorId'] as String).trim().isNotEmpty)
            Subscription.fromInstance(entry),
      ];

  Future<List<Subscription>> getRecommendationSubscriptions({
    required Server server,
    required Future<void> Function() beforeRequest,
    void Function(bool Function(), Duration?)? onCachePolicy,
  }) async =>
      (await getAccountFollows(
              server: server,
              beforeRequest: beforeRequest,
              onCachePolicy: onCachePolicy))
          .follows;

  /// The raw count distinguishes an empty account from unreadable rows.
  /// Check the admitted account before dispatch, retries and delivery.
  Future<({List<Subscription> follows, int rawCount})> getAccountFollows({
    required Server server,
    required Future<void> Function() beforeRequest,
    void Function(bool Function(), Duration?)? onCachePolicy,
  }) async {
    if (!hasHistoryAccount(server)) {
      return (follows: const <Subscription>[], rawCount: 0);
    }
    final rosterRequest = ++_rosterRequest;
    final database = db;
    final scope = (
      database: database,
      profile: database.profileId,
      session: _sessionRevision,
      revision: SubscriptionAccount.revision.value,
      preference: database.getSettings(subscriptionAccountSetting)?.value,
      proxyRevision: NetworkProxy.instance.revision,
      server: server,
    );
    final rosterRevision = recommendationSubscriptionRevision.value;
    final writeRevision = _subscriptionWriteRevision;
    final key = (scope, writeRevision);
    _AccountFollowRead? joinedRead;
    var expired = false;
    Future<void> check() async {
      await beforeRequest();
      if (expired) throw TimeoutException('Subscription request expired.');
      if (!identical(db, database) ||
          scope.profile != server.profileId ||
          database.profileId != scope.profile ||
          _sessionRevision != scope.session ||
          SubscriptionAccount.revision.value != scope.revision ||
          database.getSettings(subscriptionAccountSetting)?.value !=
              scope.preference ||
          NetworkProxy.instance.isChanging ||
          NetworkProxy.instance.revision != scope.proxyRevision ||
          _subscriptionWriteRevision != writeRevision) {
        throw StateError('The subscription account changed.');
      }
    }

    Future<({List<Subscription> follows, int rawCount})> load() async {
      await check();
      final active = _accountFollowReads[key];
      final read = joinedRead = active ?? _AccountFollowRead();
      read.join(check);
      if (active == null) {
        _accountFollowReads[key] = read;
        read.response = buildRequest(urlGetSubscriptions,
                authenticated: true, serverOverride: server)
            .then(
                (request) => _get(request, beforeRequest: read.checkBeforeSend))
            .whenComplete(() {
          if (identical(_accountFollowReads[key], read)) {
            _accountFollowReads.remove(key);
          }
        });
      }
      final response = await read.response;
      await check();
      final owner = database.forProfile(scope.profile);
      final data = await _readSubscriptionResponse(
          owner, server, rosterRequest, response, handleResponse);
      await check();
      if (data is! List) {
        throw const FormatException('Invalid Invidious subscriptions.');
      }
      final follows = _accountFollowRows(data);
      if (recommendationSubscriptionRevision.value == rosterRevision &&
          _admitRosterReply(server, rosterRequest)) {
        await _rememberRoster(
            owner, server, follows, _responseCachePolicy(response),
            rosterRequest: rosterRequest,
            complete: follows.length == data.length &&
                follows.every((row) => canSearchChannel(row.authorId)),
            onCachePolicy: onCachePolicy);
        await check();
      } else {
        onCachePolicy?.call(() => false, null);
      }
      return (follows: follows, rawCount: data.length);
    }

    try {
      return await load().timeout(const Duration(seconds: 6));
    } finally {
      expired = true;
      final read = joinedRead;
      if (read != null) {
        read.readers.remove(check);
        if (read.readers.isEmpty && identical(_accountFollowReads[key], read)) {
          _accountFollowReads.remove(key);
        }
      }
    }
  }

  Future<VideoComments> getComments(String videoId,
          {String? continuation, String? sortBy, String? source}) =>
      _getComments(videoId,
          continuation: continuation, sortBy: sortBy, source: source);

  Future<VideoComments> getPlaybackComments(Video video,
          {String? continuation, String? sortBy, String? source}) =>
      _getComments(video.videoId,
          continuation: continuation,
          sortBy: sortBy,
          source: source,
          playback: video);

  Future<VideoComments> _getComments(String videoId,
      {String? continuation,
      String? sortBy,
      String? source,
      Video? playback}) async {
    final owner = db;
    final profile = owner.profileId;
    final proxy = NetworkProxy.instance.config;
    final route = playback?.playbackConnection ?? playback?.backendPlayback;
    final followsMountedAccount = route?.server.profileId == profile &&
        route?.preferredServer.profileId == profile;
    int revision() =>
        followsMountedAccount ? _mountedCommentsRevision : _sessionRevision;
    final startingRevision = revision();
    // A shared playback grant does not grant access to another profile's comments.
    final server = route == null
        ? playback?.watchSource?.resolve(owner)
        : route.server.profileId == profile
            ? route.server
            : route.preferredServer;
    if (playback != null && server == null) {
      throw StateError('The recording account is unavailable.');
    }
    final pages =
        (source == null || source == 'youtube') && owner is SembastSqfDb
            ? WatchCommentPages(owner)
            : null;
    // Select before resolving the server. An older request finishing after
    // A -> B -> A may still return to its caller, but cannot replace this visit.
    if (pages != null) {
      final selection = (
        owner,
        profile,
        videoId,
        server == null ? null : WatchVideoAccount.fromServer(server),
        server == null ? null : WatchCommentPages.connectionKey(server),
      );
      if (selection != _commentSelection) {
        _commentSelection = selection;
        _commentVisit++;
      }
    }
    final visit = _commentVisit;
    Map<String, String> queryStr = {};
    if (continuation != null) {
      queryStr.putIfAbsent('continuation', () => continuation);
    }
    if (sortBy != null) queryStr.putIfAbsent('sort_by', () => sortBy);
    if (source != null) queryStr.putIfAbsent('source', () => source);

    final req = await _buildRequest(urlGetComments,
        pathParams: {':id': videoId},
        query: queryStr,
        serverOverride: server,
        migrateNerdVpnKey: server == null);
    final account = req.server!;
    final connection = BackendPlayback(account);
    void check() {
      if (!identical(db, owner) ||
          owner.profileId != profile ||
          startingRevision != revision() ||
          NetworkProxy.instance.isChanging ||
          !identical(proxy, NetworkProxy.instance.config)) {
        throw StateError('The recording account changed.');
      }
      if (route != null) {
        if (route.isInstanceFallback) {
          if (!route.isAdmitted(owner)) {
            throw StateError('The recording account changed.');
          }
          if (route.server.profileId == profile) return;
        } else {
          // Comments use the mounted frontend even when browsing moves or
          // the account's allowed media hosts change.
          final activity = route.activityRoute;
          final saved = activity == null
              ? owner.getAccount(route.preferredServer.accountId)
              : activity.liveAccount(route.preferredServer);
          if (saved == null ||
              saved.profileId != profile ||
              saved.gatewayEnabled != route.preferredServer.gatewayEnabled ||
              !route.matchesConnection(saved)) {
            throw StateError('The recording account changed.');
          }
          return;
        }
      }
      final saved = owner.getAccount(account.accountId);
      if (saved == null ||
          (playback == null && !saved.inUse) ||
          saved.gatewayEnabled != account.gatewayEnabled ||
          !connection.matchesConnection(saved)) {
        throw StateError('The recording account changed.');
      }
    }

    bool currentVisit() {
      if (_commentVisit != visit) return false;
      check();
      return true;
    }

    check();
    final sort = sortBy ?? 'top';
    Future<Response> fetch() => _get(req,
        coalesce: pages != null,
        sharedPlaybackOwner: pages == null ? null : account,
        coalescingScope: visit,
        beforeRequest: () async => check());
    Future<Response>? loading;
    String? generation;
    final savedAccount = owner.getAccount(account.accountId);
    if (pages != null && savedAccount != null) {
      try {
        final cold = !pages.mayHaveThread(videoId);
        final opening =
            pages.open(savedAccount, account, videoId, isCurrent: currentVisit);
        if (cold) {
          // Overlap the first GET with retiring the previous thread. The
          // response can fail before the write finishes, so listen immediately.
          loading = fetch()..ignore();
        }
        generation = await opening;
        if (!cold && generation != null && currentVisit()) {
          final saved = pages.read(generation, sort, continuation);
          if (saved != null) return saved;
        }
      } catch (error) {
        // An unavailable local cache must still allow an admitted live request.
        log.fine('Could not read saved comments: ${error.runtimeType}');
      }
    }
    check();
    final response = await (loading ?? fetch());
    check();
    final data = handleResponse(response);
    final page = VideoComments.fromJson(data);
    if (page.videoId != null && page.videoId != videoId) {
      throw const FormatException(
          'The server returned comments for another video.');
    }
    if (generation != null &&
        data['comments'] is List &&
        _mayRetainResponse(response) &&
        currentVisit()) {
      try {
        await pages!.save(generation, sort, continuation, page,
            isCurrent: currentVisit);
      } catch (error) {
        log.fine('Could not save loaded comments: ${error.runtimeType}');
      }
    }
    check();
    return page;
  }

  Future<Channel> getChannel(String channelId,
          {bool saveLastSeen = true, Server? serverOverride}) =>
      _getChannel(channelId,
          saveLastSeen: saveLastSeen, serverOverride: serverOverride);

  Future<Channel> getMusicChannel(String channelId, Server server,
          Future<void> Function() beforeRequest) =>
      _getChannel(channelId,
          saveLastSeen: false,
          serverOverride: server,
          beforeRequest: beforeRequest);

  Future<Channel?> getMusicArtistChannel(String channelId, Server server,
      Future<void> Function() beforeRequest) async {
    final request = await buildRequest(urlGetChannel,
        pathParams: {':id': channelId},
        query: {
          'fields': 'author,authorId,authorUrl,authorThumbnails,'
              'subCount,autoGenerated,description,tabs'
        },
        serverOverride: server);
    final data =
        handleResponse(await _get(request, beforeRequest: beforeRequest));
    await beforeRequest();
    if (data is! Map<String, dynamic> || data['authorId'] != channelId) {
      throw const FormatException('Unexpected artist channel response.');
    }
    final author = data['author'];
    if (author is! String || author.trim().isEmpty) return null;
    // Invidious reports general and Official Artist badges with the same
    // authorVerified bit. Use music-specific evidence from the matching ID.
    final tabs = data['tabs'];
    final releases = tabs is List && tabs.contains('releases');
    final topic =
        data['autoGenerated'] == true && author.trim().endsWith(' - Topic');
    return releases || topic ? Channel.fromJson(data) : null;
  }

  Future<Map<String, dynamic>> getMusicChannelReleases(
      String channelId, Server server, Future<void> Function() beforeRequest,
      {String? continuation}) async {
    final req = await buildRequest(urlGetChannelReleases,
        pathParams: {':id': channelId},
        query: {'continuation': continuation},
        serverOverride: server);
    final data = handleResponse(await _get(req, beforeRequest: beforeRequest));
    if (data is! Map<String, dynamic> || data['playlists'] is! List) {
      throw InvidiousServiceError('The server returned invalid releases');
    }
    return data;
  }

  Future<Channel> _getChannel(String channelId,
      {required bool saveLastSeen,
      required Server? serverOverride,
      Future<void> Function()? beforeRequest}) async {
    // sometimes the api gives the channel with /channel/<channelid> format
    final readStartedAt = DateTime.now().millisecondsSinceEpoch;
    channelId = channelId.replaceAll("/channel/", '');
    var req = await buildRequest(urlGetChannel,
        pathParams: {':id': channelId}, serverOverride: serverOverride);

    final response = await _get(req, beforeRequest: beforeRequest);

    var channel = Channel.fromListing(handleResponse(response));
    channel.latestVideos = (await postProcessVideos(
            (channel.latestVideos ?? [])
                .map(WatchVideoSelection.fromPublicListing)
                .toList(),
            enrichResults: false))
        .cast();

    if (saveLastSeen &&
        channel.authorId == channelId &&
        channel.latestVideos!.isNotEmpty) {
      await _saveFeedCursor(() => fileDb
          .forAccount(req.server!)
          .setChannelNotificationLastViewedVideo(
              channelId, channel.latestVideos!.first.videoId,
              ifNotNewerThan: readStartedAt));
    }
    return channel;
  }

  Future<VideosWithContinuation> getChannelVideos(
          String channelId, String? continuation,
          {bool saveLastSeen = true,
          bool enrichResults = true,
          Server? serverOverride,
          Future<void> Function()? beforeRequest,
          ChannelSortBy sortBy = ChannelSortBy.newest}) =>
      _boundedFeedRead((checkDeadline) => _getChannelVideos(
          channelId, continuation,
          saveLastSeen: saveLastSeen,
          serverOverride: serverOverride,
          sortBy: sortBy,
          enrichResults: enrichResults,
          beforeRequest: beforeRequest,
          feedDeadline: checkDeadline));

  Future<VideosWithContinuation> getMusicChannelVideos(String channelId,
          Server server, Future<void> Function() beforeRequest,
          {String? continuation, void Function(List<Video>)? onSourceVideos}) =>
      _getChannelVideos(channelId, continuation,
          saveLastSeen: false,
          serverOverride: server,
          sortBy: ChannelSortBy.popular,
          enrichResults: false,
          beforeRequest: beforeRequest,
          onSourceVideos: onSourceVideos);

  /// Some instances serve the channel overview while the uploads tab is down.
  /// Its latest uploads are a first page with no continuation.
  Future<VideosWithContinuation> getSubscriptionChannelVideos(
      String channelId, String? continuation,
      {required Server serverOverride,
      required Future<void> Function() beforeRequest,
      required bool saveLastSeen}) async {
    final readStartedAt = DateTime.now().millisecondsSinceEpoch;
    try {
      return await getChannelVideos(channelId, continuation,
          serverOverride: serverOverride,
          beforeRequest: beforeRequest,
          saveLastSeen: saveLastSeen,
          enrichResults: false);
    } on InvidiousServiceError catch (error) {
      if (continuation != null ||
          !canSearchChannel(channelId) ||
          !error.allowsAlternateFeedEndpoint) {
        rethrow;
      }
      await beforeRequest();
      final request = await buildRequest(urlGetChannel,
          pathParams: {':id': channelId},
          query: {'fields': 'authorId,latestVideos'},
          serverOverride: serverOverride);
      final response = await _get(request, beforeRequest: beforeRequest);
      await beforeRequest();
      final overview = handleResponse(response);
      if (overview is! Map<String, dynamic> ||
          overview['authorId'] != channelId ||
          overview['latestVideos'] is! List) {
        rethrow;
      }
      final entries = overview['latestVideos'] as List;
      final rows = [
        for (final row in Video.parseFeedRows(entries))
          if ((row.authorId ??
                  channelIdFromAuthorUrl(row.authorUrl) ??
                  channelId) ==
              channelId)
            WatchVideoSelection.fromPublicListing(row),
      ];
      if (entries.isNotEmpty && rows.isEmpty) rethrow;
      final videos = await postProcessVideos(rows, enrichResults: false);
      await beforeRequest();
      if (saveLastSeen && videos.isNotEmpty) {
        await _saveFeedCursor(() => fileDb
            .forAccount(request.server!)
            .setChannelNotificationLastViewedVideo(
                channelId, videos.first.videoId,
                ifNotNewerThan: readStartedAt));
        await beforeRequest();
      }
      return VideosWithContinuation(videos, null);
    }
  }

  Future<VideosWithContinuation> _getChannelVideos(
      String channelId, String? continuation,
      {required bool saveLastSeen,
      required Server? serverOverride,
      required ChannelSortBy sortBy,
      required bool enrichResults,
      Future<void> Function()? beforeRequest,
      void Function()? feedDeadline,
      void Function(List<Video>)? onSourceVideos}) async {
    final owner = feedDeadline == null ? null : db.forProfile(db.profileId);
    final readStartedAt = DateTime.now().millisecondsSinceEpoch;
    Future<void> check() async {
      feedDeadline?.call();
      if (beforeRequest != null) await beforeRequest();
      feedDeadline?.call();
    }

    if (feedDeadline != null) await check();
    final req = await buildRequest(urlGetChannelVideos,
        pathParams: {':id': channelId},
        query: {
          'continuation': continuation,
          'sort_by': sortBy.name,
        },
        serverOverride: serverOverride);
    final response = await _get(req,
        beforeRequest: feedDeadline == null ? beforeRequest : check);
    if (feedDeadline != null) await check();

    final data = handleResponse(response);
    if (feedDeadline == null &&
        !enrichResults &&
        data is Map<String, dynamic> &&
        data['continuation'] is! String) {
      // Keep usable Music uploads even if the instance supplied an invalid
      // cursor. The catalog validates opaque string cursors before reuse.
      data.remove('continuation');
    }
    var videosWithContinuation = feedDeadline == null
        ? VideosWithContinuation.fromJson(data)
        : VideosWithContinuation.fromInstance(data);
    onSourceVideos?.call(videosWithContinuation.videos);
    final listed = videosWithContinuation.videos
        .map(WatchVideoSelection.fromPublicListing)
        .toList();
    videosWithContinuation.videos = owner != null
        ? await _postProcessFeedVideos(listed, owner,
            enrichResults: enrichResults)
        : await postProcessVideos(listed, enrichResults: enrichResults);
    if (feedDeadline != null) await check();

    if (saveLastSeen &&
        continuation == null &&
        sortBy == ChannelSortBy.newest &&
        videosWithContinuation.videos.isNotEmpty) {
      await _saveFeedCursor(() => fileDb
          .forAccount(req.server!)
          .setChannelNotificationLastViewedVideo(
              channelId, videosWithContinuation.videos.first.videoId,
              ifNotNewerThan: readStartedAt));
      if (feedDeadline != null) await check();
    }
    return videosWithContinuation;
  }

  static const channelSearchMaximumPage = 20;
  static final _channelSearchId = RegExp(r'^UC[A-Za-z0-9_-]{22}$');

  static bool canSearchChannel(String channelId) =>
      _channelSearchId.hasMatch(channelId);

  /// The channel endpoint can return a mixed page containing playlist rows.
  /// Count the raw page so skipping those rows or hiding videos keeps paging.
  Future<({List<Video> videos, int rawCount})> searchChannelVideos(
    String channelId,
    String query, {
    required Server server,
    required int page,
    required Future<void> Function() beforeRequest,
    void Function(List<Object?> rows)? onSourceRows,
  }) async {
    if (!canSearchChannel(channelId) ||
        query.trim().isEmpty ||
        query.runes.length > 200 ||
        page < 1 ||
        page > channelSearchMaximumPage) {
      throw ArgumentError('Invalid channel search parameters.');
    }
    final revision = _sessionRevision;
    Future<void> check() async {
      await beforeRequest();
      if (revision != _sessionRevision) {
        throw StateError('The channel search connection changed.');
      }
    }

    await check();
    final request = await buildRequest(urlGetChannelSearch,
        pathParams: {':id': channelId},
        serverOverride: server,
        query: {'q': query.trim(), 'page': page.toString()});
    final response = await _get(request, beforeRequest: check);
    await check();
    final data = handleResponse(response);
    if (data is! List) {
      throw const FormatException('Invalid channel search results.');
    }
    onSourceRows?.call(data);
    final videoId = RegExp(r'^[A-Za-z0-9_-]{11}$');
    final rows = [
      for (final row in data)
        if (row is Map<String, dynamic> &&
            row['videoId'] is String &&
            videoId.hasMatch(row['videoId'] as String) &&
            row['title'] != privateVideoString)
          row,
    ];
    final videos = Video.parseFeedRows(rows, requireReadable: true)
        .map(WatchVideoSelection.fromPublicListing)
        .toList();
    final filtered = await VideoFilter.filterVideos(videos);
    await check();
    return (videos: filtered, rawCount: data.length);
  }

  Future<VideosWithContinuation> getChannelStreams(
      String channelId, String? continuation) async {
    final req = await buildRequest(urlGetChannelStreams,
        pathParams: {':id': channelId}, query: {'continuation': continuation});
    final response = await _get(req);

    var videosWithContinuation =
        VideosWithContinuation.fromInstance(handleResponse(response));
    videosWithContinuation.videos = (await postProcessVideos(
            videosWithContinuation.videos
                .map(WatchVideoSelection.fromPublicListing)
                .toList(),
            enrichResults: false))
        .cast();
    return videosWithContinuation;
  }

  Future<VideosWithContinuation> getChannelShorts(
      String channelId, String? continuation) async {
    final req = await buildRequest(urlGetChannelShorts,
        pathParams: {':id': channelId}, query: {'continuation': continuation});
    final response = await _get(req);

    var videosWithContinuation =
        VideosWithContinuation.fromInstance(handleResponse(response));
    videosWithContinuation.videos = (await postProcessVideos(
            videosWithContinuation.videos
                .map((video) => WatchVideoSelection.fromPublicListing(
                    video.copyWith(isShort: true)))
                .toList(),
            enrichResults: false))
        .cast();
    return videosWithContinuation;
  }

  Future<List<Playlist>> getUserPlaylists({bool postProcessing = true}) async {
    final database = db;
    final owner = database.forProfile(database.profileId);
    final session = _sessionRevision;
    final proxy = NetworkProxy.instance.revision;
    bool currentProfile() =>
        identical(db, database) &&
        db.profileId == owner.profileId &&
        session == _sessionRevision &&
        proxy == NetworkProxy.instance.revision &&
        !NetworkProxy.instance.isChanging;
    bool Function() current = currentProfile;
    Object? source;
    // Start the account read before filtering yields so both halves belong to
    // the same person/account even if the active session changes meanwhile.
    final pendingAccount = _historyAccount(owner);
    var local = getLocalPlaylists(database: owner);
    if (postProcessing) {
      local = await Future.wait(local.map((p) async =>
          p.copyWith(videos: await VideoFilter.filterVideos(p.videos))));
    }
    try {
      final account = await pendingAccount;
      if (account == null) {
        return AccountPlaylistPage(local, source: null, isCurrent: current);
      }
      final selected = account.copyWith(inUse: true);
      current = () =>
          currentProfile() && owner.getAccount(account.accountId) == selected;
      source = (database, owner.profileId, session, proxy, selected);
      final req = await buildRequest(urlGetUserPlaylists,
          authenticated: true, serverOverride: account);
      final requestAccount = req.server ?? account;
      final connection = BackendPlayback(requestAccount);
      void requireAccount() {
        final saved = owner.getAccount(account.accountId);
        if (saved == null ||
            saved.gatewayEnabled != requestAccount.gatewayEnabled ||
            !connection.matchesConnection(saved)) {
          throw StateError('The playlist account changed.');
        }
      }

      try {
        final response =
            await _get(req, beforeRequest: () async => requireAccount());
        final rows = handleResponse(response);
        if (rows is! List) throw const FormatException('Invalid playlist list');
        final list = <Playlist>[];
        final ids = <String>{};
        for (final row in rows) {
          final summary = Playlist.tryParseListing(row);
          if (summary == null || !ids.add(summary.playlistId)) {
            continue;
          }
          var playlist = summary.copyWith(type: invidiousPlaylist);
          if (postProcessing) {
            requireAccount();
            playlist = playlist.copyWith(
                videos: await postProcessVideos(playlist.videos,
                    enrichResults: false));
          }
          list.add(playlist);
        }
        if (list.isEmpty && rows.isNotEmpty) {
          throw const FormatException('No readable account playlists');
        }
        return AccountPlaylistPage(
            [...local, ...list.sortByReversed((e) => e.updated ?? 0)],
            source: _mayRetainResponse(response) &&
                    !_subscriptionRevalidationRequired
                        .hasMatch(response.headers['cache-control'] ?? '')
                ? source
                : null,
            isCurrent: current);
      } finally {
        // A queued request may outlive a logout or a new sign-in in the same slot.
        requireAccount();
      }
    } catch (error) {
      // The native transport can reject a missing grant before sending HTTP.
      final accessDenied = switch (error) {
        InvidiousServiceError(statusCode: 401 || 403) => true,
        GatewayAuthenticationRequired() => true,
        NerdVpnAccessRequired(:final state) => const {
            'missing',
            'signInRequired',
            'waiting',
            'disabled',
            'denied'
          }.contains(state),
        _ => false,
      };
      if (postProcessing && accessDenied) {
        throw AccountPlaylistAccessDenied(local);
      }
      final recoverable = error is TimeoutException ||
          error is FormatException ||
          error is SocketException ||
          error is http.ClientException ||
          (error is InvidiousServiceError && error.allowsAlternateFeedEndpoint);
      return AccountPlaylistPage(local,
          source: recoverable && current() ? source : null,
          isCurrent: current,
          unavailable: true);
    }
  }

  Future<void> replaceLocalDevicePlaylistEntries(
      String playlistId, List<Video> reviewed, List<Video> tracks,
      {required IDbClient database,
      required bool Function() isCurrent,
      String? Function(String)? resolveDeviceId}) {
    if (!playlistId.startsWith('local:') ||
        playlistId == localWatchLaterId ||
        tracks.isEmpty ||
        [...reviewed, ...tracks]
            .any((entry) => devicePlaylistFileProof(entry.videoId) == null)) {
      throw ArgumentError('An editable device playlist is required');
    }
    final expected = [
      for (final entry in reviewed) (entry.videoId, entry.indexId),
    ];
    final requested = List<Video>.of(tracks);
    return _updateLocalPlaylists((playlists) {
      if (!isCurrent()) throw StateError('The active device source changed');
      final index = playlists.indexWhere((p) => p.playlistId == playlistId);
      if (index < 0) throw StateError('Playlist no longer exists');
      final playlist = playlists[index];
      if (!listEquals(expected, [
        for (final entry in playlist.videos) (entry.videoId, entry.indexId),
      ])) {
        throw StateError('Playlist entries changed during review');
      }
      final remaining = <String, Queue<Video>>{};
      for (final entry in playlist.videos) {
        final resolved = resolveDeviceId?.call(entry.videoId) ?? entry.videoId;
        (remaining[resolved] ??= Queue()).add(entry);
      }
      final entries = <Video>[];
      for (final track in requested) {
        final earlier = remaining[track.videoId];
        final matched =
            earlier == null || earlier.isEmpty ? null : earlier.removeFirst();
        final entry = _newLocalPlaylistEntry(track);
        entries.add(matched == null
            ? entry
            : entry.copyWith(
                videoId: matched.videoId,
                indexId: matched.indexId ?? entry.indexId));
      }
      playlists[index] = playlist.copyWith(
          videos: entries,
          videoCount: entries.length,
          updated: DateTime.now().millisecondsSinceEpoch ~/ 1000);
      return true;
    }, database: database);
  }

  List<Playlist> getLocalPlaylists({IDbClient? database}) =>
      _localPlaylistsFromSetting(
          (database ?? db).getSettings(localPlaylistsSetting)?.value,
          withQueueIds: true);

  static List<Playlist> _localPlaylistsFromSetting(String? stored,
      {required bool withQueueIds}) {
    final playlists = stored == null
        ? <Playlist>[]
        : (jsonDecode(stored) as List)
            .map((item) =>
                decodeStoredLocalPlaylist(Map<String, dynamic>.from(item)))
            .map(normalizeLocalPlaylistEntries)
            .map((playlist) => withQueueIds
                ? playlist.copyWith(
                    videos: assignPlaylistEntryIds(playlist.videos))
                : playlist)
            .toList();
    if (!playlists.any((p) => p.playlistId == localWatchLaterId)) {
      playlists.insert(
          0,
          const Playlist(
              title: 'Watch Later',
              playlistId: localWatchLaterId,
              author: '',
              videoCount: 0));
    }
    return playlists;
  }

  Future<void> _updateLocalPlaylists(bool Function(List<Playlist>) update,
          {IDbClient? database, String? unlockingPlaylistId}) =>
      _updateLocalPlaylistStorage((playlists, _, __) => update(playlists),
          database: database, unlockingPlaylistId: unlockingPlaylistId);

  Future<void> _updateLocalPlaylistStorage(
      bool Function(List<Playlist>, List<DeletedMusicPlaylist>, DateTime)
          update,
      {IDbClient? database,
      bool Function()? isCurrent,
      String? unlockingPlaylistId}) async {
    final owner = database ?? db.forProfile(db.profileId);
    final profileId = owner.profileId;
    var recoveryChanged = false;
    Map<String, String?> apply(String? storedPlaylists, String? storedDeleted) {
      if (isCurrent?.call() == false) return {};
      // Writes still migrate index IDs. Occurrence checks derive queue keys
      // from those IDs on demand, and storage never serializes queue keys.
      final playlists =
          _localPlaylistsFromSetting(storedPlaylists, withQueueIds: false);
      final activeIds =
          playlists.map((playlist) => playlist.playlistId).toSet();
      final now = _now().toUtc();
      final stored = DeletedMusicPlaylist.decode(storedDeleted);
      final deleted = _retainedMusicPlaylists(stored, activeIds, now);
      final playlistsChanged = _applyLocalPlaylistUpdate(
          playlists, (items) => update(items, deleted, now),
          unlockingPlaylistId: unlockingPlaylistId);
      recoveryChanged = !listEquals(stored, deleted);

      final purged = {
        for (final entry in stored)
          if (!now.isBefore(entry.expiresAt) &&
              !activeIds.contains(entry.playlist.playlistId))
            entry.playlist.playlistId,
        if (playlistsChanged)
          ...activeIds.difference({
            for (final playlist in playlists) playlist.playlistId,
            for (final entry in deleted) entry.playlist.playlistId,
          }),
      };
      return {
        if (playlistsChanged)
          localPlaylistsSetting:
              jsonEncode(playlists.map(encodeStoredLocalPlaylist).toList()),
        if (recoveryChanged) deletedMusicPlaylistsSetting: jsonEncode(deleted),
        for (final id in purged.where(MusicPlaylistCovers.supports))
          MusicPlaylistCovers.settingName(id): null,
      };
    }

    if (owner is SembastSqfDb) {
      await owner.updateLocalPlaylistStorage(apply);
    } else {
      await (_localPlaylistWrite =
          _localPlaylistWrite.catchError((_) {}).then((_) async {
        final values = apply(owner.getSettings(localPlaylistsSetting)?.value,
            owner.getSettings(deletedMusicPlaylistsSetting)?.value);
        final saved = <SettingsValue>[];
        for (final entry in values.entries) {
          if (entry.value case final value?) {
            saved.add(SettingsValue(entry.key, value));
          }
        }
        if (saved.length == 1) await owner.saveSetting(saved.single);
        if (saved.length > 1) await owner.saveSettings(saved);
        for (final entry in values.entries) {
          if (entry.value == null && owner.getSettings(entry.key) != null) {
            await owner.deleteSetting(entry.key);
          }
        }
      }));
    }
    if (recoveryChanged) {
      MusicLibraryService.forProfile(owner, profileId).notifyChanged();
    }
  }

  List<DeletedMusicPlaylist> _retainedMusicPlaylists(
      List<DeletedMusicPlaylist> stored, Set<String> activeIds, DateTime now) {
    if (stored.isEmpty) return [];
    final retained = <DeletedMusicPlaylist>[];
    var dropped = 0;
    for (final entry in stored) {
      if (!now.isBefore(entry.expiresAt) ||
          activeIds.contains(entry.playlist.playlistId)) {
        dropped++;
      } else {
        retained.add(dropped == 0
            ? entry
            : entry.atPosition(
                (entry.position - dropped).clamp(0, entry.position)));
      }
    }
    return retained;
  }

  List<DeletedMusicPlaylist> getRecentlyDeletedMusicPlaylists(
      {IDbClient? database}) {
    final owner = database ?? db.forProfile(db.profileId);
    final deleted = DeletedMusicPlaylist.decode(
        owner.getSettings(deletedMusicPlaylistsSetting)?.value);
    if (deleted.isEmpty) return deleted;
    final activeIds = getLocalPlaylists(database: owner)
        .map((playlist) => playlist.playlistId)
        .toSet();
    return _retainedMusicPlaylists(deleted, activeIds, _now())
      ..sort((a, b) => b.deletedAt.compareTo(a.deletedAt));
  }

  bool _isRecoverableMusicPlaylist(Playlist playlist, IDbClient owner) =>
      playlist.playlistId != localWatchLaterId &&
      MusicLibraryService.forProfile(owner, owner.profileId)
          .isMusicPlaylist(playlist);

  bool canRecoverMusicPlaylist(String playlistId, {IDbClient? database}) {
    if (!playlistId.startsWith('local:') || playlistId == localWatchLaterId) {
      return false;
    }
    final owner = database ?? db.forProfile(db.profileId);
    return getLocalPlaylists(database: owner).any((playlist) =>
        playlist.playlistId == playlistId &&
        _isRecoverableMusicPlaylist(playlist, owner));
  }

  Future<bool> deleteMusicPlaylist(String playlistId,
          {required bool Function() isCurrent}) =>
      _deleteLocalPlaylist(playlistId,
          database: db.forProfile(db.profileId),
          requireMusic: true,
          isCurrent: isCurrent);

  Future<bool> _deleteLocalPlaylist(String playlistId,
      {required IDbClient database,
      bool requireMusic = false,
      bool Function()? isCurrent}) async {
    if (!playlistId.startsWith('local:') || playlistId == localWatchLaterId) {
      return false;
    }
    var removed = false;
    await _updateLocalPlaylistStorage((playlists, deleted, now) {
      final index = playlists.indexWhere((p) => p.playlistId == playlistId);
      if (index < 0) return false;
      final playlist = playlists[index];
      final recoverable = _isRecoverableMusicPlaylist(playlist, database);
      if (requireMusic && !recoverable) return false;
      var position = index;
      var slot = 0;
      while (slot < deleted.length && deleted[slot].position <= position) {
        position++;
        slot++;
      }
      if (recoverable) {
        deleted.insert(
            slot,
            DeletedMusicPlaylist(
                playlist: playlist,
                deletionId: const Uuid().v4(),
                deletedAt: now,
                position: position));
      } else {
        // Permanent deletion closes this slot for later restorations.
        for (var i = slot; i < deleted.length; i++) {
          deleted[i] = deleted[i].atPosition(deleted[i].position - 1);
        }
      }
      playlists.removeAt(index);
      removed = true;
      return true;
    }, database: database, isCurrent: isCurrent);
    return removed;
  }

  Future<bool> restoreMusicPlaylist(DeletedMusicPlaylist selection,
      {required bool Function() isCurrent}) async {
    var restored = false;
    await _updateLocalPlaylistStorage((playlists, deleted, _) {
      final index = deleted
          .indexWhere((entry) => entry.deletionId == selection.deletionId);
      if (index < 0) return false;
      final entry = deleted.removeAt(index);
      final position = (entry.position - index).clamp(0, playlists.length);
      playlists.insert(position, entry.playlist);
      restored = true;
      return true;
    }, isCurrent: isCurrent);
    return restored;
  }

  static bool _applyLocalPlaylistUpdate(
      List<Playlist> playlists, bool Function(List<Playlist>) update,
      {String? unlockingPlaylistId}) {
    final locked =
        playlists.where((playlist) => playlist.isEditLocked).toList();
    if (!update(playlists)) return false;
    if (locked.isEmpty) return true;

    final updated = {
      for (final playlist in playlists) playlist.playlistId: playlist
    };
    for (final before in locked) {
      final allowed = before.playlistId == unlockingPlaylistId
          ? before.copyWith(localEditLocked: false)
          : before;
      if (updated[before.playlistId] != allowed) {
        throw StateError('Playlist editing is locked');
      }
    }
    return true;
  }

  Future<bool> setLocalPlaylistEditLocked(PlaylistReference source,
      {required bool locked, required bool Function() isCurrent}) async {
    if (!_canEditLocalPlaylist(source)) return false;
    final owner = db.forProfile(source.profileId);
    var found = false;
    await _updateLocalPlaylists((playlists) {
      if (!_canEditLocalPlaylist(source) || !isCurrent()) return false;
      final index = playlists
          .indexWhere((p) => p.isLocal && p.playlistId == source.playlistId);
      if (index < 0) return false;
      found = true;
      final playlist = playlists[index];
      if (playlist.isEditLocked == locked) return false;
      playlists[index] = playlist.copyWith(localEditLocked: locked);
      return true;
    }, database: owner, unlockingPlaylistId: locked ? null : source.playlistId);
    return found;
  }

  /// Commit a permutation only if the draft still describes the stored list.
  Future<bool> reorderLocalPlaylist(PlaylistReference source,
      {required List<String> expectedOrder,
      required List<String> order,
      required bool Function() isCurrent}) async {
    if (!_canEditLocalPlaylist(source)) return false;
    final expected = List.of(expectedOrder);
    final proposed = List.of(order);
    if (listEquals(expected, proposed) ||
        proposed.length != expected.length ||
        proposed.toSet().length != expected.length) {
      return false;
    }

    final owner = db.forProfile(source.profileId);
    var moved = false;
    await _updateLocalPlaylists((playlists) {
      if (!_canEditLocalPlaylist(source) || !isCurrent()) return false;
      final index = playlists
          .indexWhere((p) => p.isLocal && p.playlistId == source.playlistId);
      if (index < 0) return false;
      final playlist = playlists[index];
      if (playlist.isEditLocked ||
          !listEquals(expected,
              playlist.videos.map((video) => video.indexId).toList())) {
        return false;
      }
      final byId = {for (final video in playlist.videos) video.indexId: video};
      if (!proposed.every(byId.containsKey)) return false;
      playlists[index] = playlist.copyWith(
        videos: [for (final id in proposed) byId[id]!],
        updated: DateTime.now().millisecondsSinceEpoch ~/ 1000,
      );
      moved = true;
      return true;
    }, database: owner);
    return moved;
  }

  /// Remove the selected Music occurrences together, or leave the list intact.
  /// When supplied, [expectedEntries] must still match the preview's ordered
  /// occurrence and recording identities.
  Future<LocalPlaylistRemovalUndo?> removeLocalPlaylistSongs(
    PlaylistReference source, {
    required Set<String> entryIds,
    required bool Function() isCurrent,
    List<Video>? expectedEntries,
  }) async {
    if (entryIds.isEmpty || !_canEditLocalPlaylist(source)) return null;
    (String?, String, bool) entryIdentity(Video entry) =>
        (entry.indexId, entry.videoId, entry.musicMetadata != null);
    final expected = expectedEntries?.map(entryIdentity).toList();
    final selected = Set.of(entryIds);
    final owner = db.forProfile(source.profileId);
    LocalPlaylistRemovalUndo? undo;
    await _updateLocalPlaylists((playlists) {
      if (!_canEditLocalPlaylist(source) || !isCurrent()) return false;
      final index = playlists
          .indexWhere((p) => p.isLocal && p.playlistId == source.playlistId);
      if (index < 0) return false;
      final playlist = playlists[index];
      if (playlist.isEditLocked ||
          (expected != null &&
              !listEquals(
                  expected, playlist.videos.map(entryIdentity).toList()))) {
        return false;
      }

      final removed = <String, Video>{
        for (final video in playlist.videos)
          if (selected.contains(video.indexId) && video.musicMetadata != null)
            video.indexId!: video,
      };
      if (removed.length != selected.length) return false;
      final kept = playlist.videos
          .where((video) => !removed.containsKey(video.indexId))
          .toList();
      playlists[index] = playlist.copyWith(
        videos: kept,
        videoCount: kept.length,
        updated: DateTime.now().millisecondsSinceEpoch ~/ 1000,
      );
      undo = LocalPlaylistRemovalUndo._(
        source,
        [for (final video in playlist.videos) video.indexId!],
        removed,
      );
      return true;
    }, database: owner);
    return undo;
  }

  /// Restore only if membership and order still match the removal's result.
  Future<bool> undoLocalPlaylistSongRemoval(
    LocalPlaylistRemovalUndo undo, {
    required bool Function() isCurrent,
  }) async {
    final source = undo._source;
    if (!_canEditLocalPlaylist(source)) return false;
    final expected = undo._originalOrder
        .where((id) => !undo._removed.containsKey(id))
        .toList();
    final owner = db.forProfile(source.profileId);
    var restored = false;
    await _updateLocalPlaylists((playlists) {
      if (!_canEditLocalPlaylist(source) || !isCurrent()) return false;
      final index = playlists
          .indexWhere((p) => p.isLocal && p.playlistId == source.playlistId);
      if (index < 0) return false;
      final playlist = playlists[index];
      if (playlist.isEditLocked ||
          !listEquals(
              expected, [for (final video in playlist.videos) video.indexId])) {
        return false;
      }

      final byId = {
        ...undo._removed,
        for (final video in playlist.videos) video.indexId!: video,
      };
      playlists[index] = playlist.copyWith(
        videos: [for (final id in undo._originalOrder) byId[id]!],
        videoCount: undo._originalOrder.length,
        updated: DateTime.now().millisecondsSinceEpoch ~/ 1000,
      );
      restored = true;
      return true;
    }, database: owner);
    return restored;
  }

  bool _canEditLocalPlaylist(PlaylistReference source) =>
      source.kind == PlaylistSourceKind.local &&
      source.playlistId != localWatchLaterId &&
      source.matchesOwner(db);

  Future<ChannelPlaylists> getChannelPlaylists(String channelId,
      {String? continuation}) async {
    final req = await buildRequest(urlGetChannelPlaylists,
        pathParams: {':id': channelId}, query: {'continuation': continuation});

    final response = await _get(req);
    var channelPlaylists =
        ChannelPlaylists.fromInstance(handleResponse(response));
    for (int i = 0; i < channelPlaylists.playlists.length; i++) {
      var pl = channelPlaylists.playlists[i];
      pl = pl.copyWith(
          videos: await postProcessVideos(pl.videos, enrichResults: false));
      channelPlaylists.playlists[i] = pl;
    }
    return channelPlaylists;
  }

  Future<String?> createPlayList(String name, String type) async {
    if (type == 'local') {
      return createLocalPlaylistWithEntries(name, const []);
    }
    name = name.trim();
    if (name.isEmpty) throw ArgumentError('Enter a playlist name');
    return createServerPlaylist(
        name, type, await db.getCurrentlySelectedServer());
  }

  /// Save an ordered playlist and its initial occurrences in one write.
  Future<String?> createLocalPlaylistWithEntries(
      String title, List<Video> videos,
      {IDbClient? database, bool Function()? isCurrent}) async {
    final name = title.trim();
    if (name.isEmpty) throw ArgumentError('Enter a playlist name');
    final id = 'local:${const Uuid().v4()}';
    final entries = videos.map(_newLocalPlaylistEntry).toList();
    var created = false;
    await _updateLocalPlaylists((playlists) {
      if (isCurrent?.call() == false) return false;
      playlists.add(Playlist(
          title: name,
          playlistId: id,
          author: '',
          videos: entries,
          videoCount: entries.length,
          updated: DateTime.now().millisecondsSinceEpoch ~/ 1000));
      created = true;
      return true;
    }, database: database);
    return created ? id : null;
  }

  Future<String> createServerPlaylist(
      String name, String privacy, Server server) async {
    var req = await buildRequest(urlPostUserPlaylists,
        authenticated: true, forceJson: true, serverOverride: server);

    Map<String, String> body = {
      'title': name,
      'privacy': privacy,
    };

    final response = await _sameOriginClient.post(req.uri,
        headers: req.headers, body: jsonEncode(body));
    Map<String, dynamic> playlist = handleResponse(response);
    return playlist['playlistId'] as String;
  }

  Future<void> addVideoToPlaylist(String playListId, String videoId,
      {Video? video}) async {
    final owner = db.forProfile(db.profileId);
    if (playListId.startsWith('local:')) {
      final cached = video ??
          owner.getHistoryVideoByVideoId(videoId)?.toVideo() ??
          getLocalPlaylists(database: owner)
              .expand((p) => p.videos)
              .where((v) => v.videoId == videoId)
              .firstOrNull;
      final savedVideo = cached ??
          await getVideo(videoId,
              serverOverride: await owner.getCurrentlySelectedServer());
      await appendLocalPlaylistEntries(
          playListId, [savedVideo.copyWith(videoId: videoId)],
          database: owner);
      return;
    }
    await addVideoToServerPlaylist(
        playListId, videoId, await owner.getCurrentlySelectedServer());
  }

  /// Append in source order with a fresh identity for each admitted copy.
  /// When requested, Music can label an existing video in place if no copy has
  /// Music metadata. The result counts appended and enriched entries.
  Future<int> appendLocalPlaylistEntries(String playlistId, List<Video> videos,
          {bool allowDuplicates = false,
          bool enrichExistingMusic = false,
          IDbClient? database,
          bool Function()? isCurrent}) async =>
      (await appendLocalPlaylistEntriesWithResult(playlistId, videos,
              allowDuplicates: allowDuplicates,
              enrichExistingMusic: enrichExistingMusic,
              database: database,
              isCurrent: isCurrent))
          .changed;

  /// Only a new occurrence counts as a playlist add for Music recommendations.
  Future<({int changed, int appended})> appendLocalPlaylistEntriesWithResult(
      String playlistId, List<Video> videos,
      {bool allowDuplicates = false,
      bool enrichExistingMusic = false,
      IDbClient? database,
      bool Function()? isCurrent}) async {
    if (!playlistId.startsWith('local:')) {
      throw ArgumentError('Choose a local playlist');
    }
    final requested = List<Video>.of(videos);
    var result = (changed: 0, appended: 0);
    await _updateLocalPlaylists((playlists) {
      result = (changed: 0, appended: 0);
      if (isCurrent?.call() == false) return false;
      final index = playlists.indexWhere((p) => p.playlistId == playlistId);
      if (index < 0) throw StateError('Playlist no longer exists');
      final playlist = playlists[index];
      final entries = [...playlist.videos];
      final positions = <String, int>{};
      for (final (position, entry) in entries.indexed) {
        if (entry.musicMetadata != null ||
            !positions.containsKey(entry.videoId)) {
          positions[entry.videoId] = position;
        }
      }
      var enriched = 0;
      for (final video in requested) {
        final position = positions[video.videoId];
        final music = video.musicMetadata;
        if (allowDuplicates || position == null) {
          positions[video.videoId] = entries.length;
          entries.add(_newLocalPlaylistEntry(video));
        } else if (enrichExistingMusic &&
            music != null &&
            entries[position].musicMetadata == null) {
          entries[position] = entries[position].copyWith(musicMetadata: music);
          if (position < playlist.videos.length) enriched++;
        }
      }
      final appended = entries.length - playlist.videos.length;
      result = (changed: appended + enriched, appended: appended);
      if (result.changed == 0) return false;
      playlists[index] = playlist.copyWith(
          videos: entries,
          videoCount: entries.length,
          updated: DateTime.now().millisecondsSinceEpoch ~/ 1000);
      return true;
    }, database: database);
    return result;
  }

  /// Apply only the requested memberships against the latest local playlists.
  /// An addition admits one copy if absent. A removal deletes every copy.
  Future<({int changed, int skipped, Set<String> added})>
      updateLocalPlaylistMemberships(Video song, Map<String, bool> memberships,
          {required IDbClient database,
          required bool Function() isCurrent}) async {
    final requested = Map<String, bool>.of(memberships);
    if (requested.isEmpty) {
      return (changed: 0, skipped: 0, added: const <String>{});
    }

    final profileId = database.profileId;
    bool current() => db.profileId == profileId && isCurrent();
    if (!current()) {
      return (changed: 0, skipped: requested.length, added: const <String>{});
    }
    final owner = database.forProfile(profileId);

    var changed = 0;
    var skipped = 0;
    final added = <String>{};
    await _updateLocalPlaylists((playlists) {
      changed = 0;
      skipped = 0;
      added.clear();
      if (!current()) {
        skipped = requested.length;
        return false;
      }
      final updated = DateTime.now().millisecondsSinceEpoch ~/ 1000;
      final destinations = <String, (int, Playlist)?>{};
      for (final entry in playlists.indexed) {
        final id = entry.$2.playlistId;
        if (requested.containsKey(id)) {
          // Duplicate IDs are ambiguous, even if just one copy is editable.
          destinations[id] = destinations.containsKey(id) ? null : entry;
        }
      }
      for (final request in requested.entries) {
        final match = destinations[request.key];
        if (match == null || !match.$2.isLocal || match.$2.isEditLocked) {
          skipped++;
          continue;
        }
        final (index, playlist) = match;
        bool matchesSong(Video entry) => entry.videoId == song.videoId;
        if (request.value == playlist.videos.any(matchesSong)) continue;
        final videos = request.value
            ? [...playlist.videos, _newLocalPlaylistEntry(song)]
            : playlist.videos.where((entry) => !matchesSong(entry)).toList();
        playlists[index] = playlist.copyWith(
            videos: videos, videoCount: videos.length, updated: updated);
        if (request.value) added.add(request.key);
        changed++;
      }
      return changed > 0;
    }, database: owner);
    return (changed: changed, skipped: skipped, added: added);
  }

  // Persist display metadata only. Obtain transport URLs at playback.
  static Video _newLocalPlaylistEntry(Video video, {String? indexId}) {
    if (video.videoId.startsWith('device:')) {
      final music = video.musicMetadata;
      if (devicePlaylistFileProof(video.videoId) == null ||
          music == null ||
          music.title.trim().isEmpty) {
        throw ArgumentError('Invalid device playlist entry');
      }
      return Video(
        videoId: video.videoId,
        indexId: indexId ?? const Uuid().v4(),
        title: music.title,
        author: music.artist,
        lengthSeconds: video.lengthSeconds,
        musicMetadata: MusicMetadata(
            title: music.title, artist: music.artist, album: music.album),
      );
    }
    final origin =
        (video.playbackConnection ?? video.backendPlayback)?.preferredServer;
    final watchSource = video.watchSourceForStorage ??
        (!video.canRoutePublicly && origin != null
            ? WatchVideoAccount.fromServer(origin)
            : null);
    return Video(
      videoId: video.videoId,
      indexId: indexId ?? const Uuid().v4(),
      title: video.title,
      author: video.author,
      authorId: video.authorId,
      authorUrl: video.authorUrl,
      lengthSeconds: video.lengthSeconds,
      videoThumbnails: video.videoThumbnails,
      musicMetadata: video.musicMetadata,
      isListed: video.isListed,
      paid: video.paid,
      premium: video.premium,
      watchSource: watchSource,
    );
  }

  Future<void> addVideoToServerPlaylist(
      String playListId, String videoId, Server server) async {
    if (videoId.startsWith('device:')) {
      throw ArgumentError('Device files can only be saved in local playlists');
    }
    var req = await buildRequest(urlPostUserPlaylistVideo,
        pathParams: {":id": playListId},
        authenticated: true,
        forceJson: true,
        serverOverride: server);

    Map<String, String> body = {
      'videoId': videoId,
    };

    final response = await _sameOriginClient.post(req.uri,
        headers: req.headers, body: jsonEncode(body));
    handleResponse(response);
  }

  Future<void> deleteUserPlaylist(String playListId,
      {IDbClient? database, Server? serverOverride}) async {
    final owner = database ?? db.forProfile(db.profileId);
    if (playListId.startsWith('local:')) {
      await _deleteLocalPlaylist(playListId, database: owner);
      return;
    }
    var req = await buildRequest(urlDeleteUserPlaylist,
        pathParams: {":id": playListId},
        authenticated: true,
        forceJson: true,
        serverOverride:
            serverOverride ?? await owner.getCurrentlySelectedServer());

    final response =
        await _sameOriginClient.delete(req.uri, headers: req.headers);
    handleResponse(response);
  }

  Future<bool> renameLocalPlaylist(PlaylistReference source, String name,
      {required bool Function() isCurrent}) async {
    final title = name.trim();
    if (title.isEmpty) throw ArgumentError('Enter a playlist name');
    if (source.kind != PlaylistSourceKind.local ||
        source.playlistId == localWatchLaterId ||
        !source.matchesOwner(db)) {
      return false;
    }
    final owner = db.forProfile(source.profileId);
    var found = false;
    await _updateLocalPlaylists((playlists) {
      if (!source.matchesOwner(db) || !isCurrent()) return false;
      final index =
          playlists.indexWhere((item) => item.playlistId == source.playlistId);
      if (index < 0) return false;
      found = true;
      final playlist = playlists[index];
      if (playlist.title == title) return false;
      playlists[index] = playlist.copyWith(title: title);
      return true;
    }, database: owner);
    return found;
  }

  Future<void> deleteUserPlaylistVideo(String playListId, String indexId,
      {IDbClient? database, Server? serverOverride}) async {
    final owner = database ?? db.forProfile(db.profileId);
    if (playListId.startsWith('local:')) {
      await _updateLocalPlaylists((playlists) {
        final index = playlists.indexWhere((p) => p.playlistId == playListId);
        if (index < 0) return true;
        final videos =
            playlists[index].videos.where((v) => v.videoId != indexId).toList();
        playlists[index] = playlists[index].copyWith(
            videos: videos,
            videoCount: videos.length,
            updated: DateTime.now().millisecondsSinceEpoch ~/ 1000);
        return true;
      }, database: owner);
      return;
    }
    final req = await buildRequest(urlDeleteUserPlaylistVideo,
        pathParams: {':id': playListId, ':index': indexId},
        authenticated: true,
        forceJson: true,
        serverOverride:
            serverOverride ?? await owner.getCurrentlySelectedServer());

    final response =
        await _sameOriginClient.delete(req.uri, headers: req.headers);
    handleResponse(response);
  }

  /// The stored local playlist must contain exactly this source occurrence.
  Playlist? getLocalPlaylistWithUniqueEntry(
      PlaylistReference source, Video entry) {
    if (source.kind != PlaylistSourceKind.local || !source.matchesOwner(db)) {
      return null;
    }
    return _findLocalPlaylistOccurrence(
            getLocalPlaylists(database: db.forProfile(source.profileId)),
            source.playlistId,
            entry)
        ?.$1;
  }

  static (Playlist, Video)? _findLocalPlaylistOccurrence(
      List<Playlist> playlists, String id, Video entry) {
    final candidates = playlists
        .where((playlist) => playlist.isLocal && playlist.playlistId == id);
    final playlist = candidates.singleOrNull;
    if (playlist == null) return null;
    final saved = playlist.videos
        .where((video) => matchesLocalPlaylistEntryKey(
            id, video, entry.videoId, entry.queueEntryId))
        .singleOrNull;
    return saved == null ? null : (playlist, saved);
  }

  /// Update existing editable local Music memberships without changing their order.
  Future<bool> replaceLocalMusicRecording(MusicRecordingReplacement match,
      {required IDbClient database,
      PlaylistReference? playingPlaylist,
      Video? playingEntry,
      required bool Function() isCurrent}) async {
    var changed = false;
    await _updateLocalPlaylists((playlists) {
      if (!isCurrent() || !match.admittedBy(database)) return false;
      for (final (i, playlist) in playlists.indexed) {
        if (!playlist.isLocal || playlist.isEditLocked) continue;
        List<Video>? updated;
        for (final (j, row) in playlist.videos.indexed) {
          if (!match.matches(row)) continue;
          // An ordinary playlist row only becomes a Music song when Listen
          // explicitly admitted this occurrence into the current Music queue.
          if (row.musicMetadata == null &&
              !(playingPlaylist?.kind == PlaylistSourceKind.local &&
                  playingPlaylist?.profileId == database.profileId &&
                  playingPlaylist?.playlistId == playlist.playlistId &&
                  playingEntry != null &&
                  matchesLocalPlaylistEntryKey(playlist.playlistId, row,
                      playingEntry.videoId, playingEntry.queueEntryId))) {
            continue;
          }
          updated ??= List.of(playlist.videos);
          updated[j] = _newLocalPlaylistEntry(match.entryFor(row).toVideo(),
              indexId:
                  row.indexId == match.upload.videoId ? null : row.indexId);
        }
        if (updated != null) {
          playlists[i] = playlist.copyWith(
              videos: updated, updated: _now().millisecondsSinceEpoch ~/ 1000);
          changed = true;
        }
      }
      return changed;
    }, database: database);
    if (changed) {
      MusicLibraryService.forProfile(database, database.profileId)
          .notifyChanged();
    }
    return changed;
  }

  /// Replaces the reviewed recording in its current source occurrence.
  Future<bool> replaceLocalPlaylistMusicEntry(
      PlaylistReference source, Video entry, Video replacement,
      {required bool Function() isCurrent}) async {
    if (entry.musicMetadata == null) return false;
    return _replaceLocalPlaylistMusic(source, (playlist) {
      final match =
          _findLocalPlaylistOccurrence([playlist], source.playlistId, entry);
      if (match == null) return null;
      return {playlist.videos.indexOf(match.$2): replacement};
    }, isCurrent: isCurrent);
  }

  /// Apply the entire review to the exact saved snapshot in one write. A
  /// recording can occur more than once with different decisions on each row.
  Future<bool> replaceLocalPlaylistMusicEntries(
    PlaylistReference source, {
    required Playlist expected,
    required Map<int, Video> replacements,
    required bool Function() isCurrent,
  }) {
    final selected = Map.of(replacements);
    final snapshot = jsonEncode(encodeStoredLocalPlaylist(expected));
    return _replaceLocalPlaylistMusic(
        source,
        (playlist) =>
            jsonEncode(encodeStoredLocalPlaylist(playlist)) == snapshot
                ? selected
                : null,
        isCurrent: isCurrent);
  }

  Future<bool> _replaceLocalPlaylistMusic(
      PlaylistReference source, Map<int, Video>? Function(Playlist) review,
      {required bool Function() isCurrent}) async {
    if (!_canEditLocalPlaylist(source)) return false;
    final owner = db.forProfile(source.profileId);
    var replaced = false;
    await _updateLocalPlaylists((playlists) {
      if (!_canEditLocalPlaylist(source) || !isCurrent()) return false;
      final playlist = playlists
          .where((item) => item.isLocal && item.playlistId == source.playlistId)
          .singleOrNull;
      if (playlist == null || playlist.isEditLocked) return false;
      final selected = review(playlist);
      if (selected == null || selected.isEmpty) return false;
      final videos = List<Video>.of(playlist.videos);
      for (final MapEntry(key: index, value: replacement) in selected.entries) {
        if (index < 0 || index >= videos.length) return false;
        final saved = videos[index];
        // An index equal to the new recording ID would be remapped on read.
        if (saved.musicMetadata == null ||
            replacement.musicMetadata == null ||
            saved.videoId == replacement.videoId ||
            saved.indexId == replacement.videoId) {
          return false;
        }
        videos[index] = _newLocalPlaylistEntry(
            replacement.copyWith(
                musicMetadata: replacement.musicMetadata!
                    .withVersionOrigin(const MusicVersionOrigin.manual())),
            indexId: saved.indexId);
      }
      playlists[playlists.indexOf(playlist)] = playlist.copyWith(
          videos: videos,
          updated: DateTime.now().millisecondsSinceEpoch ~/ 1000);
      replaced = true;
      return true;
    }, database: owner);
    return replaced;
  }

  /// Keeps the final membership and player checks inside the playlist write.
  Future<bool> removeUniqueLocalPlaylistEntry(
      PlaylistReference source, Video entry, String expectedTitle,
      {required bool Function() isCurrent}) async {
    if (source.kind != PlaylistSourceKind.local || !source.matchesOwner(db)) {
      return false;
    }
    return _removeLocalPlaylistEntry(source.playlistId, entry,
        database: db.forProfile(source.profileId),
        expectedTitle: expectedTitle,
        isCurrent: () => source.matchesOwner(db) && isCurrent());
  }

  Future<bool> removeLocalPlaylistEntry(String playlistId, Video entry,
          {IDbClient? database, bool Function()? isCurrent}) =>
      _removeLocalPlaylistEntry(playlistId, entry,
          database: database, isCurrent: isCurrent);

  Future<bool> _removeLocalPlaylistEntry(String playlistId, Video entry,
      {IDbClient? database,
      String? expectedTitle,
      bool Function()? isCurrent}) async {
    if (!playlistId.startsWith('local:')) {
      throw ArgumentError('Choose a local playlist');
    }
    var removed = false;
    await _updateLocalPlaylists((playlists) {
      if (isCurrent?.call() == false) return false;
      final match = _findLocalPlaylistOccurrence(playlists, playlistId, entry);
      if (match == null) return false;
      final (playlist, saved) = match;
      if (expectedTitle != null && playlist.title != expectedTitle) {
        return false;
      }
      final videos = playlist.videos
          .where((video) => video.indexId != saved.indexId)
          .toList();
      playlists[playlists.indexOf(playlist)] = playlist.copyWith(
          videos: videos,
          videoCount: videos.length,
          updated: DateTime.now().millisecondsSinceEpoch ~/ 1000);
      removed = true;
      return true;
    }, database: database);
    return removed;
  }

  Future<List<String>> getUserHistory(int page, int maxResults) async {
    final owner = db.forProfile(db.profileId);
    final account = await _historyAccount(owner);
    if (account == null) {
      return _localHistoryPage(owner, page, maxResults);
    }
    return _getHistoryPageFromServer(account, page, maxResults);
  }

  /// Explicit server-history browsing stays scoped to the displayed account.
  Future<List<String>> getServerHistoryPage(
      Server account, int page, int maxResults) async {
    final owner = db.forProfile(db.profileId);
    return _getHistoryPageFromServer(account, page, maxResults,
        requireCurrent: _serverHistoryGuard(owner, account));
  }

  Future<Video> getServerHistoryVideo(String videoId, Server account) async {
    final owner = db.forProfile(db.profileId);
    final current = _serverHistoryGuard(owner, account);
    final video = await _getScopedVideoMetadata(
        videoId, account, () => current(account),
        authenticated: true);
    current(account);
    if (!video.canRoutePublicly) return video;
    final display = await _enrichDisplayRows([video], owner);
    current(account);
    return display.single;
  }

  Future<List<String>> _getHistoryPageFromServer(
      Server account, int page, int maxResults,
      {void Function(Server?)? requireCurrent}) async {
    final req = await buildRequest(urlGetClearHistory,
        query: {'page': page.toString(), 'max_results': maxResults.toString()},
        authenticated: true,
        serverOverride: account);

    final response = await _get(req,
        beforeRequest: requireCurrent == null
            ? null
            : () async => requireCurrent(req.server));
    requireCurrent?.call(req.server);
    Iterable i = handleResponse(response);

    return List<String>.from(i.map((e) => e as String));
  }

  Future<List<String>> getLocalHistoryPage(int page, int maxResults) async =>
      _localHistoryPage(db.forProfile(db.profileId), page, maxResults);

  Future<List<String>> getPlaybackHistoryPage(
          PlaybackHistoryOrigin origin, int page, int maxResults) async =>
      _localHistoryPage(db.forProfile(db.profileId), page, maxResults,
          origin: origin);

  List<String> _localHistoryPage(IDbClient owner, int page, int maxResults,
          {PlaybackHistoryOrigin? origin}) =>
      (origin == null
              ? owner.getLocalHistory()
              : owner.getPlaybackHistory(origin))
          .skip((page - 1) * maxResults)
          .take(maxResults)
          .map((v) => v.videoId)
          .toList();

  final Map<String, WatchHistorySync> _watchSynchronizers = {};

  bool isVideoWatched(String videoId) =>
      WatchRepository.forDatabase(db)?.isWatched(videoId) ??
      db.getVideoProgress(videoId) >= watchedProgressThreshold;

  Future<void> markVideoWatched(Video video, bool watched) async {
    final database = db.forProfile(db.profileId);
    final repository = WatchRepository.forDatabase(database);
    if (repository == null) throw StateError('Watch storage is unavailable');
    Server? account;
    try {
      final source = video.watchSource;
      account = source == null
          ? await database.getCurrentlySelectedServer()
          : source.resolve(database);
    } catch (_) {
      // A person's local library also works before an instance is configured.
    }
    await repository.mark(video.videoId, watched, account: account);
    if (account != null) {
      unawaited(syncAccountHistory(account, database: database, pull: false));
    }
  }

  Future<void> syncHistory() async {
    final database = db.forProfile(db.profileId);
    try {
      final account = await database.getCurrentlySelectedServer();
      await syncAccountHistory(account, database: database);
    } catch (_) {
      // Startup without a configured server is an ordinary local-only state.
    }
  }

  Future<void> syncAccountHistory(Server account,
      {IDbClient? database,
      bool force = false,
      bool pull = true,
      bool retryKey = false}) async {
    final source = database ?? db;
    if (source is SembastSqfDb && !source.profileExists(account.profileId)) {
      return;
    }
    final owner = source.forProfile(account.profileId);
    try {
      if (NerdVpnAccess.supports(account)) {
        account = await _migrateNerdVpnKey(account);
        if (owner is SembastSqfDb && !owner.isProfileAvailable) return;
        final access = await NerdVpnAccess.instance.status(account);
        if (!access.ready && !(retryKey && access.state == 'rateLimited')) {
          return;
        }
      }
      if (owner is SembastSqfDb && !owner.isProfileAvailable) return;
      final worker = _watchSynchronizer(account, database: owner);
      await worker?.run(account, force: force, pull: pull);
    } on NerdVpnAccessRequired {
      return;
    } on StateError {
      // A late background reply after deletion is cancellation. Other storage
      // errors still surface instead of being mistaken for an absent person.
      if (owner is! SembastSqfDb || owner.isProfileAvailable) rethrow;
    }
  }

  WatchHistorySync? _watchSynchronizer(Server account, {IDbClient? database}) {
    final source = database ?? db;
    if (source is SembastSqfDb && !source.profileExists(account.profileId)) {
      return null;
    }
    final scoped = source.forProfile(account.profileId);
    if (scoped is! SembastSqfDb || !hasHistoryAccount(account)) return null;
    final key = '${identityHashCode(scoped.db)}:${account.profileId}';
    return _watchSynchronizers.putIfAbsent(
        key,
        () => WatchHistorySync(
              repository: WatchRepository(scoped),
              readPage: (server, page, size) async {
                final req = await buildRequest(urlGetClearHistory,
                    query: {'page': '$page', 'max_results': '$size'},
                    authenticated: true,
                    serverOverride: server);
                final response = await _get(req);
                return List<String>.from(handleResponse(response) as List);
              },
              changeHistory: (server, videoId, present) async {
                final req = await buildRequest(urlAddDeleteHistory,
                    pathParams: {':id': videoId},
                    authenticated: true,
                    forceJson: true,
                    serverOverride: server);
                final response = present
                    ? await _sameOriginClient.post(req.uri,
                        headers: req.headers)
                    : await _sameOriginClient.delete(req.uri,
                        headers: req.headers);
                handleResponse(response);
              },
              accountIsCurrent: (server) async {
                final saved = (await scoped.getServers())
                    .where(
                        (candidate) => candidate.accountId == server.accountId)
                    .firstOrNull;
                return saved != null &&
                    saved.url == server.url &&
                    saved.authToken == server.authToken &&
                    saved.sidCookie == server.sidCookie &&
                    mapEquals(saved.customHeaders, server.customHeaders);
              },
            ));
  }

  Future<void> clearUserHistory() async {
    final owner = db.forProfile(db.profileId);
    final account = await _historyAccount(owner);
    if (account == null) return owner.clearLocalHistory();
    await _deleteHistoryFromServer(owner, account);
  }

  Future<void> deleteFromUserHistory(String videoId) async {
    final owner = db.forProfile(db.profileId);
    final account = await _historyAccount(owner);
    if (account == null) return owner.deleteLocalHistory(videoId);
    await _deleteHistoryFromServer(owner, account, videoId: videoId);
  }

  /// Runs an explicit server-history action against its captured account.
  Future<void> deleteServerHistory(Server expected, {String? videoId}) async {
    final owner = db.forProfile(db.profileId);
    await _deleteHistoryFromServer(owner, expected,
        videoId: videoId, requireCurrent: _serverHistoryGuard(owner, expected));
  }

  bool isCurrentServerHistoryAccount(Server? account) {
    if (account == null ||
        account.profileId != db.profileId ||
        NetworkProxy.instance.isChanging) {
      return false;
    }
    final selected = db.getAccount(account.accountId);
    return selected != null &&
        selected.inUse &&
        hasHistoryAccount(selected) &&
        account.gatewayEnabled == selected.gatewayEnabled &&
        BackendPlayback(account).matches(selected);
  }

  void Function(Server?) _serverHistoryGuard(IDbClient owner, Server expected) {
    final currentDatabase = db;
    final revision = _sessionRevision;
    final proxy = NetworkProxy.instance.config;
    void requireCurrent(Server? used) {
      if (!identical(db, currentDatabase) ||
          currentDatabase.profileId != owner.profileId ||
          _sessionRevision != revision ||
          !identical(proxy, NetworkProxy.instance.config) ||
          used?.accountId != expected.accountId ||
          !isCurrentServerHistoryAccount(used)) {
        throw StateError('The selected history account changed.');
      }
    }

    requireCurrent(expected);
    return requireCurrent;
  }

  Future<void> _deleteHistoryFromServer(IDbClient owner, Server account,
      {String? videoId, void Function(Server?)? requireCurrent}) async {
    Future<void> deleteRemote() async {
      requireCurrent?.call(account);
      final req = await buildRequest(
          videoId == null ? urlGetClearHistory : urlAddDeleteHistory,
          pathParams: videoId == null ? null : {':id': videoId},
          authenticated: true,
          forceJson: true,
          serverOverride: account);
      requireCurrent?.call(req.server);
      final response =
          await _sameOriginClient.delete(req.uri, headers: req.headers);
      handleResponse(response);
    }

    final worker = _watchSynchronizer(account, database: owner);
    if (worker == null) return deleteRemote();
    await worker.deleteHistory(account,
        videoId: videoId, deleteRemote: deleteRemote);
  }

  Future<Server?> _historyAccount(IDbClient owner) async {
    try {
      return await _authenticatedAccount(owner);
    } catch (_) {
      return null;
    }
  }

  /// A dynamic mix returns a current batch, without a total or playlist author.
  /// Request its native endpoint instead of parsing the playlist redirect as a
  /// finite public playlist.
  Future<Playlist> getMix(String mixId,
      {Server? serverOverride,
      String? continuation,
      bool enrichResults = true,
      Future<void> Function()? beforeRequest}) async {
    final req = await buildRequest(urlGetMix,
        pathParams: {':id': mixId},
        query: {'continuation': continuation},
        serverOverride: serverOverride);
    final data = handleResponse(await _get(req, beforeRequest: beforeRequest));
    if (data is! Map<String, dynamic> ||
        data['mixId'] != mixId ||
        data['title'] is! String ||
        (data['title'] as String).trim().isEmpty ||
        data['videos'] is! List) {
      throw InvidiousServiceError('The server returned an invalid mix');
    }
    final source = (data['videos'] as List)
        .map((value) => Video.fromJson(Map<String, dynamic>.from(value as Map)))
        .toList();
    final videos =
        await postProcessVideos(source, enrichResults: enrichResults);
    return Playlist(
        playlistId: mixId,
        title: data['title'] as String,
        author: '',
        videoCount: source.length,
        videos: videos,
        removedByFilter: source.length - videos.length);
  }

  Future<Playlist> getPublicPlaylists(String playlistId,
          {int? page,
          bool saveLastSeen = true,
          Server? serverOverride,
          bool enrichResults = false}) =>
      _getPublicPlaylists(playlistId,
          page: page,
          saveLastSeen: saveLastSeen,
          serverOverride: serverOverride,
          enrichResults: enrichResults,
          markPlaylistOrigins: true);

  Future<Playlist> getMusicPlaylistPage(String playlistId, int page,
          Server server, Future<void> Function() beforeRequest,
          {void Function(List<Video>)? onSourceVideos}) =>
      _getPublicPlaylists(playlistId,
          page: page,
          saveLastSeen: false,
          serverOverride: server,
          enrichResults: false,
          beforeRequest: beforeRequest,
          onSourceVideos: onSourceVideos);

  Future<Playlist> getMusicChartPlaylistPage(String playlistId, int page,
          Server server, String region, Future<void> Function() beforeRequest,
          {void Function(List<Video>)? onSourceVideos}) =>
      _getPublicPlaylists(playlistId,
          page: page,
          saveLastSeen: false,
          serverOverride: server,
          enrichResults: false,
          beforeRequest: beforeRequest,
          onSourceVideos: onSourceVideos,
          chartRegion: region);

  /// Some instances redirect an editorial playlist to its native mix.
  /// Keep the response shape explicit. Mixes have no playlist size or
  /// listing flag, and resume with a video ID instead of a page number.
  Future<({Playlist page, bool mix})> getMusicEditorialPage(
      String id, Server server, String region, Future<void> Function() check,
      {String? continuation,
      void Function(List<Video>)? onSourceVideos}) async {
    var mix = false;
    final page = await _getPublicPlaylists(id,
        page: 1,
        saveLastSeen: false,
        serverOverride: server,
        enrichResults: false,
        beforeRequest: check,
        chartRegion: region,
        onSourceVideos: onSourceVideos,
        onEditorialMix: () => mix = true,
        mixContinuation: continuation);
    return (page: page, mix: mix);
  }

  Future<Playlist> _getPublicPlaylists(String playlistId,
      {int? page,
      required bool saveLastSeen,
      Server? serverOverride,
      required bool enrichResults,
      Future<void> Function()? beforeRequest,
      void Function(List<Video>)? onSourceVideos,
      String? chartRegion,
      void Function()? onEditorialMix,
      String? mixContinuation,
      bool markPlaylistOrigins = false}) async {
    if (playlistId.startsWith('local:')) {
      return getUserPlaylist(playlistId, serverOverride: serverOverride);
    }
    final readStartedAt = DateTime.now().millisecondsSinceEpoch;
    final req = await buildRequest(
        mixContinuation == null ? urlGetPublicPlaylist : urlGetMix,
        pathParams: {':id': playlistId},
        query: {
          if (mixContinuation == null)
            'page': page?.toString()
          else
            'continuation': mixContinuation,
          if (chartRegion != null) 'region': chartRegion,
        },
        serverOverride: serverOverride);

    final response = await _get(req, beforeRequest: beforeRequest);
    final data = handleResponse(response);
    final Playlist parsed;
    final int sourceCount;
    if (chartRegion != null) {
      if (data is! Map<String, dynamic>) {
        throw const FormatException('Invalid music chart response.');
      }
      final mix = onEditorialMix != null &&
          playlistId.startsWith('RDCLAK5uy_') &&
          data['playlistId'] == null &&
          data['mixId'] is String;
      if (mix) onEditorialMix();
      final responseId = mix ? data['mixId'] : data['playlistId'];
      if (responseId is String &&
          (data['isListed'] == false || data['type'] == invidiousPlaylist)) {
        return Playlist(
            title: '',
            playlistId: responseId,
            author: '',
            videoCount: 0,
            isListed: false);
      }
      if (data['videos'] is! List) {
        throw const FormatException('Invalid music chart response.');
      }
      final rows = data['videos'] as List;
      sourceCount = rows.length;
      // Keep the wire row count for pagination. A private placeholder or a
      // malformed video should not make the rest of a public chart disappear.
      final metadata = Playlist.fromJson({
        ...data,
        if (mix) ...{
          'playlistId': responseId,
          'author': '',
          'videoCount': sourceCount,
        },
        'videos': const <Object>[],
      });
      if (metadata.videoCount < 0 ||
          (metadata.videoCount == 0 && rows.isNotEmpty)) {
        throw const FormatException('Invalid music chart count.');
      }
      final videos = Video.parseFeedRows([
        for (final row in rows.whereType<Map<String, dynamic>>())
          {
            ...row,
            if (row['index'] case final String index)
              'index': int.tryParse(index),
            if (row['lengthSeconds'] case final String duration)
              'lengthSeconds': int.tryParse(duration),
          },
      ], deduplicate: false);
      final hasRecognizableRow = videos.any((video) =>
              _recordingId.hasMatch(video.videoId) &&
              video.title?.trim().isNotEmpty == true &&
              ((video.lengthSeconds ?? -1) >= 0 ||
                  video.liveNow == true ||
                  video.isUpcoming == true)) ||
          rows.whereType<Map<String, dynamic>>().any((row) =>
              row['title'] == privateVideoString || row['isListed'] == false);
      if (rows.isNotEmpty && !hasRecognizableRow) {
        throw const FormatException(
            'The music chart contains no readable rows.');
      }
      parsed = metadata.copyWith(
        videos: videos,
      );
    } else {
      parsed = markPlaylistOrigins
          ? Playlist.parseDetailPage(data, playlistId)
          : Playlist.fromJson(data);
      sourceCount = parsed.videos.length + parsed.removedByFilter;
    }
    var playlist = parsed;
    // The public endpoint writes authorId. Keep the model's older internal
    // spelling for persisted playlists and decode this endpoint's wire key.
    if (data['authorId'] case final String authorId) {
      playlist = playlist.copyWith(authordId: authorId);
    }
    onSourceVideos?.call(playlist.videos);
    final videos =
        await postProcessVideos(playlist.videos, enrichResults: enrichResults);
    final publicSource = markPlaylistOrigins &&
        playlist.playlistId == playlistId &&
        !playlistId.startsWith('IVP') &&
        playlist.isListed != false &&
        playlist.type != invidiousPlaylist;
    playlist = playlist.copyWith(
        videos: publicSource
            ? videos
                .map((video) =>
                    WatchVideoSelection.bindProvisionalPlaylistMember(
                        video, req.server!))
                .toList()
            : videos,
        removedByFilter: sourceCount - videos.length);

    if (saveLastSeen && (page ?? 1) == 1 && playlist.playlistId == playlistId) {
      await _saveFeedCursor(() => fileDb
          .forAccount(req.server!)
          .setPlaylistNotificationLastViewedVideo(
              playlistId, playlist.videoCount,
              ifNotNewerThan: readStartedAt));
    }

    return playlist;
  }

  Future<Playlist> getUserPlaylist(String playlistId,
      {int? page, Server? serverOverride}) async {
    if (playlistId.startsWith('local:')) {
      final playlist = getLocalPlaylists(
              database: serverOverride == null
                  ? null
                  : db.forProfile(serverOverride.profileId))
          .firstWhere((p) => p.playlistId == playlistId);
      return playlist.copyWith(
          videos: await VideoFilter.filterVideos(playlist.videos));
    }
    final data = await _getServerPlaylistData(playlistId,
        page: page, serverOverride: serverOverride);
    final playlist = Playlist.parseDetailPage(data, playlistId)
        .copyWith(type: invidiousPlaylist);
    final sourceCount = playlist.videos.length + playlist.removedByFilter;
    final videos =
        await postProcessVideos(playlist.videos, enrichResults: false);
    return playlist.copyWith(
        videos: videos, removedByFilter: sourceCount - videos.length);
  }

  /// Read exact server entries when reconciling a partially completed copy.
  Future<Playlist> getServerPlaylist(String playlistId,
      {int? page, Server? serverOverride}) async {
    final data = await _getServerPlaylistData(playlistId,
        page: page, serverOverride: serverOverride);
    return Playlist.fromJson(data).copyWith(type: invidiousPlaylist);
  }

  Future<Map<String, dynamic>> _getServerPlaylistData(String playlistId,
      {int? page, Server? serverOverride}) async {
    final req = await buildRequest(urlGetUserPlaylist,
        pathParams: {':id': playlistId},
        query: {'page': page?.toString()},
        authenticated: true,
        serverOverride: serverOverride);

    final response = await _get(req);
    final data = handleResponse(response);
    if (data is! Map<String, dynamic>) {
      throw const FormatException('Expected an account playlist');
    }
    return data;
  }

  Future<Dislike> getDislikes(String videoId) async {
    final customUrl =
        db.getSettings(returnYoutubeDislikeUrlSettingName)?.value ?? '';

    Uri uri = Uri.parse((customUrl.trim().isNotEmpty
            ? '${customUrl}votes?videoId='
            : urlGetDislikes) +
        videoId);

    // Don't let the dislike service hold up the video.
    final response =
        await httpClient.get(uri).timeout(const Duration(seconds: 3));
    return Dislike.fromJson(handleResponse(response));
  }
}

class ServerRequest {
  final Uri uri;
  final Server? server;
  final Map<String, String> headers;
  final String _cacheKey;

  /// Scope the shared Android pool to anonymous HTTPS playback metadata.
  /// A signed-in account, custom identity or managed gateway keeps its
  /// existing Dart API transport, including its session and retry behavior.
  bool get canShareMediaConnection {
    final account = server;
    if (account == null ||
        account.gatewayEnabled ||
        account.authToken != null ||
        account.sidCookie != null ||
        uri.scheme != 'https' ||
        uri.userInfo.isNotEmpty ||
        uri.host.isEmpty ||
        !uri.path.contains('/api/v1/videos/') ||
        uri.host.endsWith('.onion') ||
        isNerdVpnUrl(account.url) ||
        uri.queryParametersAll['local']?.singleOrNull != 'true') {
      return false;
    }
    // The selector's canonical PREFS cookie carries only the route number.
    // Extra cookies, preferences or request headers retain their own client.
    final companion = selectedChocolateMooCompanion(account);
    if (companion != null) {
      if (uri.queryParametersAll['companion']?.singleOrNull != '$companion') {
        return false;
      }
      final route = account.backendSelector!.withSelection(
          account.copyWith(customHeaders: const {}),
          (companion - 1).toString());
      if (!mapEquals(account.customHeaders, route.customHeaders) ||
          headers['Cookie'] != route.customHeaders['Cookie']) {
        return false;
      }
    } else if (account.customHeaders.isNotEmpty ||
        uri.queryParameters.containsKey('companion')) {
      return false;
    }
    if (!headers.keys.every((key) =>
        key == 'Accept' ||
        key == gatewayContextHeader ||
        companion != null && key == 'Cookie')) {
      return false;
    }
    final scope = GatewayRequestContext.forAccount(
        account.profileId, account.accountId, account.url);
    return scope != null &&
        scope.allows(uri) &&
        headers[gatewayContextHeader] == scope.encoded;
  }

  ServerRequest(
      {required this.uri, required Map<String, String> headers, this.server})
      : headers = Map.unmodifiable(headers),
        _cacheKey = jsonEncode([
          uri.toString(),
          server?.profileId,
          server?.accountId,
          server?.authToken,
          server?.sidCookie,
          SplayTreeMap.of({
            for (final entry in headers.entries)
              entry.key.toLowerCase(): entry.value,
          })
        ]);
}
