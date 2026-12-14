import 'dart:async';

import 'package:flutter_bloc/flutter_bloc.dart';
import 'package:freezed_annotation/freezed_annotation.dart';
import 'package:clipious/downloads/models/downloaded_video.dart';
import 'package:logging/logging.dart';

import '../../downloads/services/download_playback_source.dart';
import '../../downloads/states/download_manager.dart';
import '../../globals.dart';
import '../../network/activity_instance_route.dart';
import '../../network/nerdvpn_access.dart';
import '../../network/network_proxy.dart';
import '../../player/models/backend_playback.dart';
import '../../player/models/playback_instance_fallback.dart';
import '../../player/models/playback_recovery.dart';
import '../../player/states/player.dart';
import '../../service.dart';
import '../../settings/models/db/server.dart';
import '../../settings/models/errors/invidious_service_error.dart';
import '../../settings/models/instance_activity_preferences.dart';
import '../../settings/states/settings.dart';
import '../models/community_video_filter.dart';
import '../models/video.dart';
import '../models/watch_video_selection.dart';

part 'video.freezed.dart';

const String coulnotLoadVideos = 'cannot-load-videos';
final log = Logger('Video');

class WatchRecordingFailure {
  final Object cause;
  final Server? instance;
  final Server? backup;
  final DateTime? retryAt;
  // A failed temporary choice can leave the saved Retry destination cooling.
  final Server? retryInstance;

  const WatchRecordingFailure(this.cause, this.instance,
      {this.backup, this.retryAt, this.retryInstance});
}

class VideoCubit extends Cubit<VideoState> {
  final DownloadManagerCubit downloadManager;
  final PlayerCubit player;
  final SettingsCubit settings;
  final Duration? startAt;
  final WatchVideoSelection? selection;
  StreamSubscription<DownloadManagerState>? _downloadSubscription;
  StreamSubscription<(bool, String)>? _dislikeSettingsSubscription;
  int _loadGeneration = 0;
  int _dislikeGeneration = 0;
  final _dislikeDatabase = db;
  final _dislikeProfile = db.profileId;
  BackendPlayback? _origin;
  WatchVideoAccount? _restrictedSource;
  Timer? _retryTimer;
  final _backupRetryAfter = <(String, String, String), DateTime>{};

  VideoCubit(
      super.initialState, this.downloadManager, this.player, this.settings,
      {this.startAt, this.selection}) {
    var dislikeSettings = (
      settings.state.useReturnYoutubeDislike,
      settings.state.returnYoutubeDislikeUrl,
    );
    _dislikeSettingsSubscription = settings.stream
        .map((state) =>
            (state.useReturnYoutubeDislike, state.returnYoutubeDislikeUrl))
        .listen((value) {
      if (isClosed || !_ownsDislikeRequests || value == dislikeSettings) return;
      dislikeSettings = value;
      final generation = ++_dislikeGeneration;
      emit(state.copyWith(dislikes: null, estimatedLikes: null));
      final video = state.video;
      if (value.$1 && !state.loadingVideo && video != null) {
        unawaited(_loadDislikes(video.videoId, _loadGeneration, generation));
      }
    });
    onReady();
  }

  Future<void> onReady() => _loadVideo();

  Future<void> tryRecordingBackup() async {
    final target = state.recordingFailure?.backup;
    if (target != null && !_recordingCoolingDown(target)) {
      await _loadVideo(explicitBackup: target);
    }
  }

  bool canChoosePlaybackInstance(WatchRecordingFailure failure) =>
      !isClosed &&
      !state.loadingVideo &&
      identical(state.recordingFailure, failure) &&
      selection?.publicContent == true &&
      _restrictedSource == null &&
      (failure.instance?.profileId ?? db.profileId) == db.profileId;

  Duration? _remainingCooldown(DateTime? until) {
    final delay = until?.difference(DateTime.now());
    return delay != null && delay > Duration.zero ? delay : null;
  }

  Duration? recordingRetryDelay(
      WatchRecordingFailure failure, Server? current) {
    final previous = _remainingCooldown(failure.retryAt);
    if (!canChoosePlaybackInstance(failure)) return previous;
    final target =
        ActivityInstanceRoute.primaryFor(db, InstanceActivity.video, current);
    if (target == null) return previous;
    final recordedOn = failure.retryInstance ?? failure.instance;
    final currentDelay = _recordingCooldown(target);
    if (previous == null ||
        (recordedOn != null &&
            recordedOn.url != target.url &&
            !InstanceActivityPreferences.sameOrigin(recordedOn, target))) {
      return currentDelay;
    }
    return currentDelay != null && currentDelay > previous
        ? currentDelay
        : previous;
  }

  Future<List<Server>> playbackInstanceChoices(
      WatchRecordingFailure failure) async {
    if (!canChoosePlaybackInstance(failure)) return const [];
    final database = db;
    final profileId = database.profileId;
    final accounts = await database.getServers();
    if (!identical(db, database) ||
        database.profileId != profileId ||
        !canChoosePlaybackInstance(failure)) {
      return const [];
    }
    return accounts
        .where((account) => !_recordingCoolingDown(account))
        .toList();
  }

  Future<void> selectPlaybackInstance(
      Server choice, WatchRecordingFailure failure) async {
    if (!canChoosePlaybackInstance(failure) || _recordingCoolingDown(choice)) {
      throw StateError('The recording or playback connection changed.');
    }
    final route = ActivityInstanceRoute.forPlaybackChoice(
        db, InstanceActivity.video, choice);
    await _loadVideo(explicitChoice: route);
  }

  (String, String, String) _accountKey(Server account) =>
      (account.profileId, account.accountId, account.url);

  Duration? _recordingCooldown(Server target) {
    final remote = service.recordingRetryCooldown(target);
    final local = _remainingCooldown(_backupRetryAfter[_accountKey(target)]);
    return remote == null || (local != null && local > remote) ? local : remote;
  }

  bool _recordingCoolingDown(Server target) =>
      _recordingCooldown(target) != null;

  Future<void> _loadVideo(
      {Server? explicitBackup, ActivityInstanceRoute? explicitChoice}) async {
    if (isClosed) return;
    final failure = state.recordingFailure;
    if (explicitChoice == null && failure != null) {
      if (explicitBackup != null || !canChoosePlaybackInstance(failure)) {
        if (_remainingCooldown(failure.retryAt) != null) return;
      } else {
        final database = db;
        final profile = database.profileId;
        Server? current;
        try {
          final preference = InstanceActivityPreferences.preference(
              database, InstanceActivity.video);
          if (preference.primaryChoice == null) {
            current = await database.getCurrentlySelectedServer();
          }
        } catch (_) {
          // If no selection is available, the normal load can report it.
        }
        if (isClosed ||
            !identical(db, database) ||
            database.profileId != profile ||
            !identical(state.recordingFailure, failure) ||
            recordingRetryDelay(failure, current) != null) {
          return;
        }
      }
    }
    _retryTimer?.cancel();
    final generation = ++_loadGeneration;
    final previousVideo = state.video;
    final database = db;
    final profileId = database.profileId;
    final api = service;
    final source = _restrictedSource ?? selection?.source;
    final publicContent = selection?.publicContent == true && source == null;
    final activityPreference = InstanceActivityPreferences.preference(
        database, InstanceActivity.video);
    final useFirstChoice =
        source == null && activityPreference.primaryChoice != null;
    final useUnboundActivityRoute = source == null &&
        (useFirstChoice ||
            (activityPreference.backups.isNotEmpty &&
                InstanceActivityPreferences.isConfigured(
                    database, InstanceActivity.video)));
    final serviceRevision =
        publicContent || useUnboundActivityRoute || source != null
            ? api.sessionRevision
            : null;
    final proxy = NetworkProxy.instance.config;
    final videoId = state.videoId;
    // A failed unbound Watch page follows the new first choice after an
    // instance settings edit. A named backup belongs to its original failure.
    if (explicitChoice != null ||
        (explicitBackup == null &&
            (_origin?.activityRoute?.isPlaybackChoice == true ||
                ((publicContent ||
                        useFirstChoice ||
                        (source == null &&
                            _origin?.activityRoute?.hasExplicitPrimary ==
                                true)) &&
                    state.recordingFailure != null &&
                    _origin?.preferredServer.profileId == profileId)))) {
      _origin = null;
    }
    final pinnedOrigin = _origin;
    bool isCurrent() =>
        !isClosed &&
        generation == _loadGeneration &&
        identical(db, database) &&
        database.profileId == profileId;
    bool originSelected() {
      final request = _origin;
      if (!isCurrent() || request == null) return false;
      if (request.activityRoute != null) return request.isAdmitted(database);
      final origin = request.preferredServer;
      final selected = database.getAccount(origin.accountId);
      return selected != null &&
          selected.inUse &&
          selected.profileId == origin.profileId &&
          selected.url == origin.url;
    }

    bool connectionCurrent() =>
        isCurrent() &&
        identical(service, api) &&
        (serviceRevision == null || api.sessionRevision == serviceRevision) &&
        !NetworkProxy.instance.isChanging &&
        identical(NetworkProxy.instance.config, proxy);
    Future<bool> savedConnectionCurrent(BackendPlayback route) async {
      try {
        final admitted = route.activityRoute != null
            ? route.isAdmitted(database)
            : route.matches(await database.getCurrentlySelectedServer());
        return admitted && connectionCurrent();
      } catch (_) {
        // A missing or inaccessible account makes only the local candidate
        // unavailable. The normal metadata path can still handle the selection.
        return false;
      }
    }

    emit(state.copyWith(
        loadingVideo: true,
        retryingVideo: explicitBackup != null || explicitChoice != null,
        error: '',
        recordingFailure: null,
        requestedBackend: null));
    Video? local;
    BackendPlayback? primary;
    bool primaryCurrent() =>
        connectionCurrent() &&
        (pinnedOrigin == null && primary == null || originSelected());
    void pinOrigin(BackendPlayback request) {
      final previous = _origin;
      if (previous != null &&
          _accountKey(previous.preferredServer) !=
              _accountKey(request.preferredServer)) {
        throw StateError('The original playback account changed.');
      }
      _origin = request;
    }

    try {
      if (pinnedOrigin != null && !originSelected()) {
        throw StateError('The original playback account is unavailable.');
      }
      final originatingAccount = source?.resolve(database);
      if (source != null && originatingAccount == null) {
        throw StateError('The original recording account is unavailable.');
      }
      final activityRoute = explicitChoice ??
          (explicitBackup != null
              ? pinnedOrigin?.activityRoute
              : publicContent ||
                      useUnboundActivityRoute ||
                      originatingAccount != null
                  ? await ActivityInstanceRoute.resolve(
                      database, InstanceActivity.video,
                      publicContent: publicContent,
                      originatingAccount: originatingAccount,
                      captureUnboundWatchRoute: useUnboundActivityRoute,
                      recentlyFailed:
                          api.backendHealth.hasRecentInstanceStartupFailure)
                  : null);
      final scoped =
          activityRoute?.requiresScopedPlayback == true ? activityRoute : null;
      if (!isCurrent()) return;
      if (!primaryCurrent() ||
          (pinnedOrigin != null &&
              activityRoute != null &&
              _accountKey(pinnedOrigin.preferredServer) !=
                  _accountKey(activityRoute.primary))) {
        throw StateError('The playback connection changed.');
      }
      Video bindSelection(Video candidate) {
        if (!candidate.isShort &&
            candidate.videoId == videoId &&
            (selection?.isShort == true ||
                (previousVideo?.videoId == videoId && previousVideo!.isShort) ||
                (local?.videoId == videoId && local!.isShort))) {
          candidate = candidate.copyWith(isShort: true);
        }
        if (_restrictedSource != null) {
          return candidate.copyWith(watchSource: _restrictedSource);
        }
        final selected = selection?.applyTo(candidate) ?? candidate;
        return selected.canRoutePublicly || selected.watchSource != null
            ? selected
            : WatchVideoSelection.bind(selected,
                originatingAccount ?? selected.playbackConnection?.server);
      }

      // The details route loads metadata before PlayerCubit receives a normal
      // tap. Prime its existing optional cache now so initial skips can be ready
      // with that metadata, without delaying either local or online playback.
      if (explicitBackup == null) {
        try {
          unawaited(player
              .prepareSponsorSegments(videoId)
              .onError((_, stackTrace) => []));
        } catch (_) {
          // Optional preparation cannot turn a usable metadata/local load into
          // an error, including a synchronous settings/cache lookup failure.
        }
      }
      // Ordinary video taps reach this route before the player. Restore saved
      // metadata here so a compatible completed download can start without an
      // online metadata request. Legacy or unavailable records remain optional.
      DownloadedVideo? download;
      try {
        download = database.getDownloadByVideoId(videoId);
      } catch (_) {}
      if (explicitBackup == null &&
          explicitChoice == null &&
          download?.playbackProvenance != null) {
        final saved = await prepareDownloadedPlaybackVideo(
            database: database,
            video: Video(videoId: videoId),
            server: scoped?.primary,
            audioOnly: false,
            requireSelectedAccount: scoped == null,
            preferredQuality: settings.state.rememberVideoQuality
                ? settings.state.lastVideoQuality
                : null,
            isCurrent: connectionCurrent);
        if (!isCurrent()) return;
        if (saved != null && connectionCurrent()) {
          final connection = scoped == null
              ? saved.playbackConnection!
              : BackendPlayback(scoped.primary,
                  health: api.backendHealth,
                  backendRetries:
                      PlaybackInstanceFallback.backendRetries(database),
                  reliabilityOwner: scoped.owner,
                  activityRoute: scoped);
          if (await savedConnectionCurrent(connection)) {
            pinOrigin(connection);
            connection.allowInitialPlaybackHandoff();
            local =
                bindSelection(saved.copyWith(playbackConnection: connection));
            emit(state.copyWith(
                loadingVideo: false, retryingVideo: false, video: local));
            getDownloadStatus();
          }
        }
      }
      // Enrich the details after publishing the playable saved candidate. This
      // request must neither delay playback nor replace it with a load error.
      Object? primaryFailure;
      Video video;
      try {
        void requested(BackendPlayback request) {
          if (!isCurrent()) return;
          pinOrigin(request);
          if (local == null) {
            primary = request;
            emit(state.copyWith(
                requestedBackend: request, retryingVideo: false));
          }
        }

        if (explicitBackup != null) {
          if (!publicContent || pinnedOrigin == null || !primaryCurrent()) {
            throw StateError(
                'The original playback connection is unavailable.');
          }
          final result = await api.fetchRecordingOnSavedBackup(
              Video(
                  videoId: videoId,
                  isListed: true,
                  playbackConnection: pinnedOrigin),
              primary: pinnedOrigin.preferredServer,
              target: explicitBackup,
              isCurrent: primaryCurrent);
          if (!primaryCurrent() ||
              result == null ||
              result.videoId != videoId) {
            throw StateError('The saved backup is no longer available.');
          }
          video = result;
        } else {
          final observer = VideoLoadObserver(isCurrent: () {
            if (!primaryCurrent()) return false;
            final route = local?.playbackConnection;
            return route == null ||
                (route.activityRoute != null
                    ? route.isAdmitted(database)
                    : route.matches(route.preferredServer));
          }, onRetry: () {
            if (primaryCurrent() && state.loadingVideo) {
              emit(state.copyWith(retryingVideo: true));
            }
          });
          video = scoped != null
              ? await api.getActivityVideo(videoId, scoped,
                  onBackendRequest: requested, loadObserver: observer)
              : await api.getVideo(videoId,
                  onBackendRequest: requested, loadObserver: observer);
        }
      } catch (error, stack) {
        final request = primary;
        if (explicitBackup != null ||
            !primaryCurrent() ||
            !publicContent ||
            activityRoute?.hasBackups != true ||
            local != null ||
            request == null ||
            request.manualSelection ||
            !isPlaybackMetadataRetryable(error)) {
          rethrow;
        }
        emit(state.copyWith(retryingVideo: true));
        final Video? backup;
        try {
          backup = await api.fetchPlaybackInstanceFallback(
              Video(
                  videoId: videoId,
                  isListed: true,
                  playbackConnection: request),
              isCurrent: primaryCurrent);
        } catch (_) {
          Error.throwWithStackTrace(error, stack);
        }
        if (!isCurrent()) return;
        if (!primaryCurrent() || backup == null || backup.videoId != videoId) {
          rethrow;
        }
        primaryFailure = error;
        video = backup;
      }
      if (!isCurrent()) return;
      if (!primaryCurrent()) {
        throw StateError('The original account is no longer selected.');
      }
      final isLoggedIn = await api.isLoggedIn();
      if (!isCurrent()) return;
      final connection = video.playbackConnection;
      if (!primaryCurrent() ||
          (connection != null &&
              connection.activityRoute != null &&
              !connection.isAdmitted(database))) {
        throw StateError('The playback connection changed.');
      }
      if (primaryFailure != null || explicitBackup != null) {
        final route = video.playbackConnection;
        final selected = route != null
            ? database.getAccount(route.preferredServer.accountId)
            : null;
        if (!connectionCurrent() ||
            route == null ||
            !route.isInstanceFallback ||
            selected == null ||
            !route.matchesPlaybackConnection(database, selected)) {
          throw primaryFailure ??
              StateError('The saved backup is no longer available.');
        }
      }
      if (local?.playbackConnection case final saved?) {
        if (!await savedConnectionCurrent(saved)) return;
      }
      video = bindSelection(video);
      if (useUnboundActivityRoute &&
          !publicContent &&
          isKnownPublicRecording(video)) {
        video.playbackConnection?.activityRoute?.confirmPublicWatch();
      }
      if (publicContent || useUnboundActivityRoute) {
        _restrictedSource = video.watchSource;
      }
      if (primaryFailure != null || explicitBackup != null || scoped != null) {
        video.playbackConnection?.allowInitialPlaybackHandoff();
      }
      emit(state.copyWith(
          loadingVideo: false,
          retryingVideo: false,
          video: video,
          isLoggedIn: isLoggedIn));
      final saved = admittedMusicDownload(local);
      if (saved != null && saved.canBackfillChapters) {
        unawaited(player.rememberWatchDownloadChapters(video, saved));
      }

      getDownloadStatus();
      if (settings.state.useReturnYoutubeDislike) {
        unawaited(
            _loadDislikes(video.videoId, generation, ++_dislikeGeneration));
      }
    } catch (err) {
      if (local != null) return;
      late String error;
      if (err is InvidiousServiceError) {
        error = (err).message;
      } else if (err is NerdVpnAccessRequired) {
        error = err.toString();
      } else {
        error = coulnotLoadVideos;
      }
      final alternative = explicitBackup ?? explicitChoice?.primary;
      final instance =
          alternative ?? primary?.server ?? _origin?.preferredServer;
      if (isCurrent() &&
          (publicContent || useUnboundActivityRoute) &&
          alternative == null &&
          instance != null &&
          isPrivateRecordingPlaceholder(err)) {
        _restrictedSource = WatchVideoAccount.fromServer(instance);
      }
      final failedRequest = primary;
      Server? backup;
      if (alternative == null &&
          publicContent &&
          failedRequest != null &&
          canOfferRecordingBackupFor(err) &&
          !failedRequest.manualSelection &&
          primaryCurrent()) {
        try {
          backup = await api.savedRecordingBackupFor(failedRequest,
              videoId: videoId);
        } catch (_) {
          // A removed or disabled backup does not replace the primary error.
        }
        if (!primaryCurrent() ||
            (backup != null && _recordingCoolingDown(backup))) {
          backup = null;
        }
      }
      if (!isCurrent()) return;
      final wait = err is InvidiousServiceError &&
              (err.isRateLimited || err.statusCode == 503)
          ? err.localRetryAfterFor(instance?.url)
          : null;
      final cooldown = wait != null && wait > Duration.zero
          ? DateTime.now().add(wait)
          : null;
      if (alternative != null && cooldown != null) {
        _backupRetryAfter[_accountKey(alternative)] = cooldown;
      }
      var retryAt = alternative == null ? cooldown : null;
      Server? retryInstance;
      if (explicitChoice != null) {
        // Retry returns to the saved Video route. Its cooldown can outlive a
        // separate failure from this temporary instance.
        try {
          final selected = await database.getCurrentlySelectedServer();
          final target = ActivityInstanceRoute.primaryFor(
              database, InstanceActivity.video, selected);
          final delay =
              target == null ? null : api.recordingRetryCooldown(target);
          if (delay != null) {
            retryAt = DateTime.now().add(delay);
            retryInstance = target;
          }
        } catch (_) {
          // A missing saved route cannot replace the temporary choice's error.
        }
        if (!isCurrent()) return;
      }
      final failure = WatchRecordingFailure(err, instance,
          backup: backup, retryAt: retryAt, retryInstance: retryInstance);
      emit(state.copyWith(
          error: error,
          recordingFailure: failure,
          loadingVideo: false,
          retryingVideo: false));
      if (retryAt != null) {
        _retryTimer = Timer(retryAt.difference(DateTime.now()), () {
          if (isCurrent() && identical(state.recordingFailure, failure)) {
            emit(state.copyWith(
                recordingFailure:
                    WatchRecordingFailure(err, instance, backup: backup)));
          }
        });
      }
    }
  }

  Future<void> _loadDislikes(
      String videoId, int generation, int dislikeGeneration) async {
    if (!_canRequestDislikes) return;
    try {
      final votes = await service.getDislikes(videoId);
      if (!isClosed &&
          _canRequestDislikes &&
          generation == _loadGeneration &&
          dislikeGeneration == _dislikeGeneration) {
        emit(state.copyWith(
            dislikes: votes.dislikes ?? state.dislikes,
            estimatedLikes: votes.likes));
      }
    } catch (_) {
      log.info('Failed to get dislikes for video $videoId');
    }
  }

  bool get _ownsDislikeRequests =>
      identical(db, _dislikeDatabase) && db.profileId == _dislikeProfile;

  bool get _canRequestDislikes =>
      _ownsDislikeRequests &&
      settings.state.useReturnYoutubeDislike &&
      SettingsState.hasReturnYoutubeDislikeConsent(_dislikeDatabase);

  getDownloadStatus() {
    _downloadSubscription ??= downloadManager.stream.listen(_setDownloadStatus);
    _setDownloadStatus(downloadManager.state);
  }

  void initStreamListener() => getDownloadStatus();

  void _setDownloadStatus(DownloadManagerState downloads) {
    if (isClosed) return;
    final video =
        downloads.videos.where((v) => v.videoId == state.videoId).firstOrNull;
    final progress = downloads.downloadProgresses[state.videoId];
    emit(state.copyWith(
        downloadedVideo: video,
        downloading: progress != null &&
            !(video == null
                ? downloads.waitingForWifi
                : downloads.waitingForWifiFor(video)) &&
            !downloads.pausedVideoIds.contains(state.videoId),
        downloadProgress: video?.downloadComplete == true
            ? 1
            : progress != null && progress.total > 0
                ? progress.count / progress.total
                : 0));
  }

  @override
  close() async {
    ++_loadGeneration;
    _retryTimer?.cancel();
    await _dislikeSettingsSubscription?.cancel();
    await _downloadSubscription?.cancel();
    return super.close();
  }

  onDownload() {
    emit(state.copyWith(downloading: true, downloadProgress: 0));
  }

  togglePlayRecommendedNext(bool? value) {
    settings.setPlayRecommendedNext(value ?? false);
  }

  bool canRestartVideo(Video? current) {
    final opened = state.video;
    if (current == null ||
        opened == null ||
        current.videoId != opened.videoId) {
      return false;
    }
    final request = opened.playbackConnection ?? opened.backendPlayback;
    if (request != null && player.publicWatchPrimaryChanged(opened, request)) {
      return false;
    }
    final active =
        (current.playbackConnection ?? current.backendPlayback)?.server;
    final requested = request?.server;
    if (active == null || requested == null) {
      return active == requested && current.watchSource == opened.watchSource;
    }
    return active.copyWith(inUse: requested.inUse, name: requested.name) ==
        requested;
  }

  Future<void> playOrRestartVideo(bool? audio) async {
    if (canRestartVideo(player.state.currentlyPlaying)) {
      restartVideo(audio);
      return;
    }
    await playVideo(audio);
  }

  void restartVideo(bool? audio) {
    if (state.video != null) {
      player.showBigPlayer();
      player.seek(startAt ?? Duration.zero);
    }
  }

  Future<void> playVideo(bool? audio,
      {bool selectedByUser = true, Duration? startAt}) async {
    final video = state.video;
    if (isClosed || video == null) return;
    if (selectedByUser) player.noteWatchSelection(video.videoId);
    await player.playVideo(playbackQueue(video),
        audio: audio, startAt: startAt ?? this.startAt);
  }

  List<Video> playbackQueue(Video video) => [
        video,
        if (!settings.state.distractionFreeMode &&
            settings.state.playRecommendedNext)
          ...video.recommendedVideos
              .where((item) => !item.filterHide && !hideCommunityVideo(item)),
      ];
}

@freezed
sealed class VideoState with _$VideoState {
  const factory VideoState(
      {Video? video,
      BackendPlayback? requestedBackend,
      int? dislikes,
      int? estimatedLikes,
      @Default(true) loadingVideo,
      @Default(false) bool retryingVideo,
      required String videoId,
      required bool isLoggedIn,
      @Default(false) bool downloading,
      @Default(0) double downloadProgress,
      DownloadedVideo? downloadedVideo,
      @Default(1) double opacity,
      WatchRecordingFailure? recordingFailure,
      @Default('') String error}) = _VideoState;

  const VideoState._();

  static VideoState init({required String videoId}) {
    return VideoState(videoId: videoId, isLoggedIn: false);
  }

  bool get downloadFailed => downloadedVideo?.downloadFailed ?? false;

  bool get isDownloaded {
    if (video != null) {
      return downloadedVideo != null;
    } else {
      return false;
    }
  }
}
