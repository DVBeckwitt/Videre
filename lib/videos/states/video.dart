import 'dart:async';

import 'package:flutter_bloc/flutter_bloc.dart';
import 'package:freezed_annotation/freezed_annotation.dart';
import 'package:clipious/downloads/models/downloaded_video.dart';
import 'package:logging/logging.dart';

import '../../downloads/services/download_playback_source.dart';
import '../../downloads/states/download_manager.dart';
import '../../globals.dart';
import '../../network/nerdvpn_access.dart';
import '../../network/network_proxy.dart';
import '../../player/models/backend_playback.dart';
import '../../player/models/playback_instance_fallback.dart';
import '../../player/models/playback_recovery.dart';
import '../../player/states/player.dart';
import '../../service.dart';
import '../../settings/models/db/server.dart';
import '../../settings/models/errors/invidious_service_error.dart';
import '../../settings/states/settings.dart';
import '../models/community_video_filter.dart';
import '../models/video.dart';

part 'video.freezed.dart';

const String coulnotLoadVideos = 'cannot-load-videos';
final log = Logger('Video');

class WatchRecordingFailure {
  final Object cause;
  final Server? instance;
  final Server? backup;
  final DateTime? retryAt;

  const WatchRecordingFailure(this.cause, this.instance,
      {this.backup, this.retryAt});
}

class VideoCubit extends Cubit<VideoState> {
  final DownloadManagerCubit downloadManager;
  final PlayerCubit player;
  final SettingsCubit settings;
  final Duration? startAt;
  final bool knownPublicRecording;
  StreamSubscription<DownloadManagerState>? _downloadSubscription;
  StreamSubscription<(bool, String)>? _dislikeSettingsSubscription;
  int _loadGeneration = 0;
  int _dislikeGeneration = 0;
  Server? _origin;
  Timer? _retryTimer;
  final _backupRetryAfter = <(String, String, String), DateTime>{};

  VideoCubit(
      super.initialState, this.downloadManager, this.player, this.settings,
      {this.startAt, this.knownPublicRecording = false}) {
    var dislikeSettings = (
      settings.state.useReturnYoutubeDislike,
      settings.state.returnYoutubeDislikeUrl,
    );
    _dislikeSettingsSubscription = settings.stream
        .map((state) =>
            (state.useReturnYoutubeDislike, state.returnYoutubeDislikeUrl))
        .listen((value) {
      if (isClosed || value == dislikeSettings) return;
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
    if (target != null && !_backupCoolingDown(target)) {
      await _loadVideo(explicitBackup: target);
    }
  }

  (String, String, String) _accountKey(Server account) =>
      (account.profileId, account.accountId, account.url);

  bool _backupCoolingDown(Server target) =>
      _backupRetryAfter[_accountKey(target)]?.isAfter(DateTime.now()) == true;

  Future<void> _loadVideo({Server? explicitBackup}) async {
    if (isClosed) return;
    final retryAt = state.recordingFailure?.retryAt;
    if (retryAt != null && retryAt.isAfter(DateTime.now())) return;
    _retryTimer?.cancel();
    final generation = ++_loadGeneration;
    final database = db;
    final profileId = database.profileId;
    final api = service;
    final backupEnabled = PlaybackInstanceFallback.preference(database) != null;
    final serviceRevision = backupEnabled ? api.sessionRevision : null;
    final sessionRevision =
        backupEnabled ? settings.appCubit.state.sessionRevision : null;
    final proxy = NetworkProxy.instance.config;
    final videoId = state.videoId;
    final pinnedOrigin = _origin;
    bool isCurrent() =>
        !isClosed &&
        generation == _loadGeneration &&
        identical(db, database) &&
        database.profileId == profileId;
    bool originSelected() {
      final origin = _origin;
      if (!isCurrent() || origin == null) return false;
      final selected = database.getAccount(origin.accountId);
      return selected != null &&
          selected.inUse &&
          selected.profileId == origin.profileId &&
          selected.url == origin.url;
    }

    bool connectionCurrent() =>
        backupEnabled &&
        originSelected() &&
        identical(service, api) &&
        api.sessionRevision == serviceRevision &&
        settings.appCubit.state.sessionRevision == sessionRevision &&
        !NetworkProxy.instance.isChanging &&
        identical(NetworkProxy.instance.config, proxy) &&
        PlaybackInstanceFallback.preference(database) != null;
    emit(state.copyWith(
        loadingVideo: true,
        retryingVideo: explicitBackup != null,
        error: '',
        recordingFailure: null,
        requestedBackend: null));
    Video? local;
    BackendPlayback? primary;
    bool primaryCurrent() =>
        isCurrent() &&
        (pinnedOrigin == null && primary == null || originSelected());

    try {
      if (pinnedOrigin != null && !originSelected()) {
        throw StateError(
            'The recording’s original account is no longer selected.');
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
      if (explicitBackup == null && download?.playbackProvenance != null) {
        local = await prepareDownloadedPlaybackVideo(
            database: database,
            video: Video(videoId: videoId),
            audioOnly: false,
            preferredQuality: settings.state.rememberVideoQuality
                ? settings.state.lastVideoQuality
                : null,
            isCurrent: primaryCurrent);
        if (!primaryCurrent()) return;
        if (local != null) {
          final selected = await database.getCurrentlySelectedServer();
          if (!primaryCurrent() ||
              (pinnedOrigin != null &&
                  _accountKey(pinnedOrigin) != _accountKey(selected)) ||
              !local.playbackConnection!.matches(selected)) {
            return;
          }
          _origin ??= selected;
          emit(state.copyWith(
              loadingVideo: false, retryingVideo: false, video: local));
          getDownloadStatus();
        }
      }
      // Enrich the details after publishing the playable saved candidate. This
      // request must neither delay playback nor replace it with a load error.
      Object? primaryFailure;
      Video video;
      try {
        if (explicitBackup != null) {
          if (pinnedOrigin == null) {
            throw StateError(
                'The original playback connection is unavailable.');
          }
          final selected = database.getAccount(pinnedOrigin.accountId);
          if (selected == null || !connectionCurrent()) {
            throw StateError(
                'The original playback connection is unavailable.');
          }
          final result = await api.fetchRecordingOnSavedBackup(
              Video(videoId: videoId, isListed: knownPublicRecording),
              primary: selected,
              target: explicitBackup,
              isCurrent: connectionCurrent);
          if (!connectionCurrent()) {
            throw StateError('The recording’s playback connection changed.');
          }
          if (result == null || result.videoId != videoId) {
            throw StateError('The saved backup is no longer available.');
          }
          video = result;
        } else {
          video = await api.getVideo(videoId, onBackendRequest: (request) {
            if (!isCurrent()) return;
            final selected = request.preferredServer;
            final origin = _origin;
            if (origin != null &&
                _accountKey(origin) != _accountKey(selected)) {
              throw StateError('The original account is no longer selected.');
            }
            // Service admits the selected connection before issuing any video
            // request. Pin that account without delaying saved playback.
            _origin ??= selected;
            if (local == null) {
              primary = request;
              emit(state.copyWith(
                  requestedBackend: request, retryingVideo: false));
            }
          },
              loadObserver: VideoLoadObserver(
                  isCurrent: () =>
                      primaryCurrent() &&
                      (local == null ||
                          local.playbackConnection!.matches(
                              local.playbackConnection!.preferredServer)),
                  onRetry: () {
                    if (isCurrent() && state.loadingVideo) {
                      emit(state.copyWith(retryingVideo: true));
                    }
                  }));
        }
      } catch (error, stack) {
        final request = primary;
        if (explicitBackup != null ||
            !knownPublicRecording ||
            !connectionCurrent() ||
            local != null ||
            request == null ||
            request.manualSelection ||
            !isBackendRetryable(error)) {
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
              isCurrent: connectionCurrent);
        } catch (_) {
          Error.throwWithStackTrace(error, stack);
        }
        if (!isCurrent()) return;
        if (!connectionCurrent() ||
            backup == null ||
            backup.videoId != videoId) {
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
      if (!primaryCurrent()) {
        throw StateError('The original account is no longer selected.');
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
        route.allowInitialPlaybackHandoff();
      }
      if (local != null) {
        final selected = await database.getCurrentlySelectedServer();
        if (!isCurrent() || !local.playbackConnection!.matches(selected)) {
          return;
        }
      }
      if (local == null &&
          knownPublicRecording &&
          video.isListed == null &&
          !video.hasRestrictedDownloadVisibility) {
        video = video.copyWith(isListed: true);
      }
      emit(state.copyWith(
          loadingVideo: false,
          retryingVideo: false,
          video: video,
          isLoggedIn: isLoggedIn));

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
      final instance = explicitBackup ?? primary?.server ?? _origin;
      final primaryAccount = primary?.preferredServer ?? _origin;
      Server? backup;
      if (explicitBackup == null &&
          knownPublicRecording &&
          primaryAccount != null &&
          canOfferRecordingBackupFor(err) &&
          primary?.manualSelection != true &&
          connectionCurrent()) {
        try {
          backup =
              await api.savedRecordingBackup(primaryAccount, videoId: videoId);
        } catch (_) {
          // A removed or disabled backup does not replace the primary error.
        }
        if (!connectionCurrent() ||
            (backup != null && _backupCoolingDown(backup))) {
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
      if (explicitBackup != null && cooldown != null) {
        _backupRetryAfter[_accountKey(explicitBackup)] = cooldown;
      }
      final retryAt = explicitBackup == null ? cooldown : null;
      final failure = WatchRecordingFailure(err, instance,
          backup: backup, retryAt: retryAt);
      emit(state.copyWith(
          error: error,
          recordingFailure: failure,
          loadingVideo: false,
          retryingVideo: false));
      if (retryAt != null) {
        _retryTimer = Timer(wait!, () {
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
    try {
      final votes = await service.getDislikes(videoId);
      if (!isClosed &&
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

  void restartVideo(bool? audio) {
    if (state.video != null) {
      player.showBigPlayer();
      player.seek(startAt ?? Duration.zero);
    }
  }

  Future<void> playVideo(bool? audio,
      {bool selectedByUser = true, Duration? startAt}) async {
    if (isClosed) return;
    if (state.video != null) {
      List<Video> videos = [state.video!];
      if (!settings.state.distractionFreeMode &&
          settings.state.playRecommendedNext) {
        videos.addAll(state.video!.recommendedVideos
            .where((video) => !hideCommunityVideo(video)));
      }
      if (selectedByUser) player.noteWatchSelection(state.video!.videoId);
      await player.playVideo(videos,
          audio: audio, startAt: startAt ?? this.startAt);
    }
  }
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
