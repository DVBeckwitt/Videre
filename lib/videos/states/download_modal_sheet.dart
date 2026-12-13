import 'dart:async';

import 'package:bloc/bloc.dart';
import 'package:clipious/downloads/models/download_formats.dart';
import 'package:clipious/downloads/models/download_source_plan.dart';
import 'package:clipious/downloads/models/downloaded_video.dart';
import 'package:clipious/downloads/services/download_failure.dart';
import 'package:clipious/downloads/services/download_recovery.dart';
import 'package:clipious/videos/models/video.dart';
import 'package:freezed_annotation/freezed_annotation.dart';
import 'package:clipious/globals.dart';
import 'package:clipious/service.dart';
import 'package:clipious/settings/models/db/server.dart';
import 'package:clipious/settings/models/errors/invidious_service_error.dart';
import 'package:clipious/settings/services/media_companion_downloads.dart';
import 'package:clipious/utils/interfaces/db.dart';
import 'package:clipious/utils/video_post_processing.dart'
    show privateVideoString;
import 'package:clipious/videos/models/adaptive_format.dart';
import 'package:clipious/videos/models/caption.dart';
import 'package:clipious/videos/services/download_audio_tracks.dart';
import 'package:dio/dio.dart';

part 'download_modal_sheet.freezed.dart';

class DownloadModalSheetCubit extends Cubit<DownloadModalSheetState> {
  final Video video;
  final bool lockVideoOnly;
  late final IDbClient _source;
  late final IDbClient _owner;
  late final Service _client;
  late final Future<DownloadSourcePlan> _sourcePlan;
  late final bool _requiresSelectedAccount;
  final _token = CancelToken();
  DownloadRecovery? _loadedRecovery;
  DownloadSourcePlan? transferPlan;
  Server? get account => _loadedRecovery?.account;
  bool _pending = false;
  Video? _metadata;
  bool _hasProgressiveAudio = false;
  DownloadFailureDetails? _failure;
  DownloadFailureDetails? get failure => _failure;

  DownloadModalSheetCubit(super.initialState, this.video,
      {DownloadSourcePlan? sourcePlan, this.lockVideoOnly = false}) {
    _source = db;
    _owner = db.forProfile(db.profileId);
    _client = service;
    _requiresSelectedAccount = sourcePlan == null &&
        !video.canRoutePublicly &&
        video.watchSource == null &&
        video.playbackConnection == null &&
        video.backendPlayback == null;
    _sourcePlan = sourcePlan == null
        ? Future.sync(() => DownloadSourcePlan.forVideo(_owner, video))
        : Future.value(sourcePlan);
    unawaited(init());
  }

  bool get _current =>
      !isClosed &&
      !_token.isCancelled &&
      identical(db, _source) &&
      db.profileId == _owner.profileId;

  bool _isCurrentAccount(Server account) =>
      _current &&
      (!_requiresSelectedAccount ||
          _owner.getAccount(account.accountId)?.inUse == true);

  Future<bool> canStartDownload() async {
    try {
      final recovery = _loadedRecovery;
      if (recovery == null || !_isCurrentAccount(recovery.account)) {
        return false;
      }
      recovery.checkCurrent();
      return true;
    } catch (_) {
      return false;
    }
  }

  Future<void> init() async {
    if (_pending || !_current) return;
    _pending = true;
    _loadedRecovery = null;
    transferPlan = null;
    _failure = null;
    var stage = DownloadFailureReason.metadata;
    emit(state.copyWith(loading: true, failed: false, retryAt: null));
    Server? account;
    try {
      final plan = await _sourcePlan;
      final selected = account = plan.accountAt(_owner, plan.startIndex);
      if (selected == null) {
        throw StateError('The download instance is unavailable.');
      }
      if (!_isCurrentAccount(selected)) return;
      final recovery = await DownloadRecovery.start(
          _client, _owner, selected, _token,
          plan: plan, sourceIndex: plan.startIndex);
      void checkSelected() {
        if (!_isCurrentAccount(selected)) {
          throw StateError('The selected download account changed.');
        }
        recovery.checkCurrent();
      }

      var sourceCanChange = true;
      final (
        vid,
        audioTrackDiscoveryFailed,
        hasProgressiveAudio
      ) = await recovery.run(
          (route) async {
            stage = DownloadFailureReason.metadata;
            checkSelected();
            var vid = await _client.getDownloadVideo(video.videoId,
                route: route, checkCurrent: checkSelected);
            checkSelected();
            if (vid.hasRestrictedDownloadVisibility ||
                vid.title == privateVideoString) {
              sourceCanChange = false;
            }
            stage = DownloadFailureReason.formats;
            bool admitsCompanion(Uri target) =>
                mediaCompanionDownloadConsentOrigin(
                    _owner, route.server, target) !=
                null;
            vid = vid.copyWith(
                adaptiveFormats: vid.adaptiveFormats
                    ?.where((format) =>
                        downloadMediaUrl(format.url, route.server,
                            admitsCompanion: admitsCompanion) !=
                        null)
                    .toList());
            var discoveryFailed = false;
            try {
              vid = await loadDownloadAudioTracks(vid, route.server,
                  client: _client.httpClient,
                  admitsCompanion: admitsCompanion,
                  checkCurrent: checkSelected);
            } catch (error) {
              // Instance-wide cooldowns and gateway refusals apply to the download
              // too, even if the original metadata has a playable audio track.
              if (error is InvidiousServiceError &&
                  (error.isGatewayAccessFailure ||
                      error.isRateLimited ||
                      error.retryAfterIsInvalid ||
                      (error.retryAfter ?? Duration.zero) > Duration.zero)) {
                rethrow;
              }
              if (DownloadFormats(vid.adaptiveFormats).audioContainer == null) {
                rethrow;
              }
              discoveryFailed = true;
            }
            checkSelected();
            final hasAdaptiveAudio =
                DownloadFormats(vid.adaptiveFormats).audioContainer != null;
            final hasProgressiveAudio = !hasAdaptiveAudio &&
                progressiveDownloadAudio(vid, route.server,
                        admitsCompanion: admitsCompanion) !=
                    null;
            if (!hasAdaptiveAudio && !hasProgressiveAudio) {
              throw const DownloadFormatsUnavailable();
            }
            if (lockVideoOnly &&
                DownloadFormats(vid.adaptiveFormats).videoOptions().isEmpty) {
              throw const DownloadFormatsUnavailable();
            }
            return (vid, discoveryFailed, hasProgressiveAudio);
          },
          canSwitchInstance: () => sourceCanChange,
          onWaiting: (retryAt) {
            if (_isCurrentAccount(selected)) {
              emit(state.copyWith(retryAt: retryAt));
            }
          });
      checkSelected();
      _loadedRecovery = recovery;
      transferPlan = sourceCanChange
          ? plan.startingAt(recovery.sourceIndex)
          : plan.stayingAt(recovery.sourceIndex);

      _metadata = vid;
      _hasProgressiveAudio = hasProgressiveAudio;
      final formats = DownloadFormats(vid.adaptiveFormats);
      final qualities = formats.videoOptions();
      emit(state.copyWith(
          audioTrackDiscoveryFailed: audioTrackDiscoveryFailed,
          audioTracks: formats.audioTracks,
          captions: vid.captions,
          availableQualities: qualities,
          loading: false,
          failed: false,
          retryAt: null,
          audioOnly: qualities.isEmpty || state.audioOnly,
          quality: qualities.lastOrNull?.qualityLabel ?? state.quality));
      _refreshFormats();
    } catch (error) {
      if (_current && (account == null || _isCurrentAccount(account))) {
        _failure = describeDownloadFailure(error, stage);
        emit(state.copyWith(
            loading: false,
            failed: true,
            retryAt: error is DownloadCooldown ? error.retryAt : null,
            availableQualities: []));
      }
    } finally {
      _pending = false;
    }
  }

  DownloadContainer? get resolvedContainer {
    final formats = DownloadFormats(_metadata?.adaptiveFormats,
        audioTrackId: state.audioTrackId);
    final selected =
        formats.videoFor(state.quality, container: state.container);
    return state.container ??
        (state.audioOnly
            ? formats.audioContainer ??
                (_hasProgressiveAudio ? DownloadContainer.mp4 : null)
            : selected == null
                ? null
                : DownloadContainer.forVideo(selected));
  }

  String? get renditionSelection {
    final container = resolvedContainer;
    if (container == null) return null;
    final formats = DownloadFormats(_metadata?.adaptiveFormats,
        audioTrackId: state.audioTrackId);
    return downloadRenditionSelection(
        container,
        state.audioOnly
            ? null
            : formats.videoFor(state.quality, container: container),
        formats.audioFor(container),
        state.captions
            .where((caption) => caption.label == state.captionLabel)
            .firstOrNull);
  }

  void cancel() => _token.cancel();

  @override
  Future<void> close() {
    cancel();
    return super.close();
  }

  void setAudioOnly(bool value) {
    if (!_current || lockVideoOnly || (!value && !canSelectVideo)) return;
    emit(state.copyWith(
        audioOnly: value, captionLabel: value ? null : state.captionLabel));
    _refreshFormats();
  }

  bool get canSelectVideo => DownloadFormats(_metadata?.adaptiveFormats,
          audioTrackId: state.audioTrackId)
      .videoOptions()
      .isNotEmpty;

  void setContainer(DownloadContainer? container) {
    if (!_current) return;
    emit(state.copyWith(container: container));
    _refreshFormats();
  }

  void setAudioTrack(String? id) {
    if (!_current ||
        (id != null && !state.audioTracks.any((track) => track.id == id))) {
      return;
    }
    emit(state.copyWith(audioTrackId: id));
    _refreshFormats();
  }

  void setCaption(String? label) {
    if (_current &&
        !state.audioOnly &&
        (label == null || state.captions.any((c) => c.label == label))) {
      emit(state.copyWith(captionLabel: label));
    }
  }

  double? estimatedDownloadSize(AdaptiveFormat video) {
    final audio = DownloadFormats(_metadata?.adaptiveFormats,
            audioTrackId: state.audioTrackId)
        .audioFor(DownloadContainer.forVideo(video));
    final videoSize = double.tryParse(video.clen ?? '');
    final audioSize = double.tryParse(audio?.clen ?? '');
    if (videoSize == null ||
        audioSize == null ||
        !videoSize.isFinite ||
        !audioSize.isFinite ||
        videoSize <= 0 ||
        audioSize <= 0) {
      return null;
    }
    final total = videoSize + audioSize;
    return total.isFinite ? total : null;
  }

  void _refreshFormats() {
    final formats = DownloadFormats(_metadata?.adaptiveFormats,
        audioTrackId: state.audioTrackId);
    final audioOnly = state.audioOnly || formats.videoOptions().isEmpty;
    final containers = _hasProgressiveAudio
        ? [DownloadContainer.mp4]
        : DownloadContainer.values
            .where((container) =>
                formats.audioFor(container) != null &&
                (audioOnly ||
                    formats.videoOptions(container: container).isNotEmpty))
            .toList();
    final container =
        containers.contains(state.container) ? state.container : null;
    final qualities = formats.videoOptions(container: container);
    final selected = formats.videoFor(state.quality, container: container);
    emit(state.copyWith(
        container: container,
        audioOnly: audioOnly,
        captionLabel: audioOnly ? null : state.captionLabel,
        availableContainers: containers,
        availableQualities: qualities,
        quality: selected?.qualityLabel ?? state.quality,
        failed: formats.audioContainer == null && !_hasProgressiveAudio));
  }

  void setQuality(String? quality) {
    if (_current &&
        quality != null &&
        state.availableQualities.any((f) => f.qualityLabel == quality)) {
      emit(state.copyWith(quality: quality));
    }
  }
}

@freezed
sealed class DownloadModalSheetState with _$DownloadModalSheetState {
  const factory DownloadModalSheetState(
      {@Default(false) bool audioOnly,
      @Default(false) bool loading,
      @Default(false) bool failed,
      DateTime? retryAt,
      @Default(false) bool audioTrackDiscoveryFailed,
      @Default([]) List<AdaptiveFormat> availableQualities,
      @Default([]) List<DownloadContainer> availableContainers,
      @Default([]) List<AudioTrack> audioTracks,
      @Default([]) List<Caption> captions,
      DownloadContainer? container,
      String? audioTrackId,
      String? captionLabel,
      @Default('720p') String quality}) = _DownloadModalSheetState;
}
