import 'dart:async';
import 'dart:collection';
import 'dart:convert';
import 'dart:io' show Platform;
import 'dart:math' as math;

import 'package:audio_service/audio_service.dart';
import 'package:audio_session/audio_session.dart';
import 'package:back_button_interceptor/back_button_interceptor.dart';
import 'package:bloc/bloc.dart';
import 'package:clipious/player/models/sleep_timer.dart';
import 'package:clipious/videos/models/ided_video.dart';
import 'package:clipious/videos/models/music_metadata.dart';
import 'package:flutter/material.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:flutter_volume_controller/flutter_volume_controller.dart';
import 'package:freezed_annotation/freezed_annotation.dart';
import 'package:clipious/globals.dart';
import 'package:clipious/l10n/app_languages.dart';
import 'package:clipious/l10n/generated/app_localizations.dart';
import 'package:clipious/music/models/music_card_origin.dart';
import 'package:clipious/music/models/song_artwork.dart';
import 'package:clipious/music/services/music_media_controls.dart';
import 'package:clipious/music/services/music_media_save.dart';
import 'package:clipious/music/services/android_music_output.dart';
import 'package:clipious/music/services/music_sound_controller.dart';
import 'package:clipious/network/gateway_session_bridge.dart';
import 'package:clipious/network/http_request_cancellation.dart';
import 'package:clipious/network/nerdvpn_access.dart';
import 'package:clipious/network/activity_instance_route.dart';
import 'package:clipious/network/network_proxy.dart';
import 'package:clipious/network/playback_network_handoff.dart';
import 'package:clipious/settings/models/instance_activity_preferences.dart';
import 'package:clipious/recommendations/music_playlist_recommendation_exclusions.dart';
import 'package:clipious/recommendations/recommendation_service.dart';
import 'package:clipious/podcasts/services/podcast_player.dart';
import 'package:clipious/podcasts/services/podcast_progress_store.dart';
import 'package:clipious/player/models/media_command.dart';
import 'package:clipious/player/models/media_event.dart';
import 'package:clipious/player/states/interfaces/media_player.dart';
import 'package:clipious/utils.dart';
import 'package:clipious/utils/invidious_image.dart';
import 'package:clipious/utils/models/image_object.dart';
import 'package:crypto/crypto.dart';
import 'package:logging/logging.dart';
import 'package:simple_pip_mode/simple_pip.dart';
import 'package:uuid/uuid.dart';
import 'package:just_audio/just_audio.dart'
    show PlayerException, ProgressiveAudioSource, setPlaybackAudioSessionActive;
import 'package:videre_proxy/videre_proxy.dart'
    show MusicOpeningState, PlaybackCache;

import '../../content_filter/community_models.dart' show normalizeChannelId;
import '../../app/states/app.dart';
import '../../downloads/models/downloaded_video.dart';
import '../../downloads/services/download_playback_source.dart';
import '../../downloads/services/download_storage.dart';
import '../../downloads/services/explicit_music_download.dart';
import '../../music/services/music_chart_playback.dart';
import '../../music/services/music_genre_recording.dart'
    show isGenreRecordingCollection;
import '../../music/models/device_playlist_track.dart';
import '../../music/models/device_music_artwork_preferences.dart';
import '../../music/models/music_alternate_upload.dart';
import '../../music/models/device_song_tap_queue.dart';
import '../../music/models/local_music_browse.dart';
import '../../music/models/local_music_track.dart';
import '../../music/models/music_background_playback.dart';
import '../../music/models/music_artist.dart';
import '../../music/models/music_collection.dart';
import '../../music/models/music_content_advisory.dart';
import '../../music/models/music_song_tap_queue_scope.dart';
import '../../music/models/music_mix.dart';
import '../../music/models/music_track.dart';
import '../../music/models/music_library_entry.dart';
import '../../music/models/music_current_cue.dart';
import '../../music/models/music_lyrics.dart';
import '../../music/models/on_device_music_entry.dart';
import '../../music/models/song_transition.dart';
import '../../music/services/android_auto_music.dart';
import '../../music/services/browse_music_opening.dart';
import '../../music/services/local_music_library.dart';
import '../../music/services/local_music_lyrics_authoring.dart';
import '../../music/services/local_music_timed_lyrics.dart';
import '../../music/services/music_local_source.dart';
import '../../music/services/music_saved_source.dart';
import '../../music/services/music_lyrics_corrections.dart';
import '../../music/services/music_lyrics_reader_preferences.dart';
import '../../music/services/music_offline_lyrics.dart';
import '../../music/services/music_home_widget.dart';
import '../../music/services/music_library_service.dart';
import '../../music/services/music_visibility.dart';
import '../../music/services/music_playlist_versions.dart';
import '../../music/services/music_availability_history.dart';
import '../../music/models/music_recording_replacement.dart';
import '../../music/services/music_catalog_service.dart';
import '../../music/services/music_recommendation_playability.dart';
import '../../utils/video_post_processing.dart' show privateVideoString;
import '../../music/services/music_video_match.dart'
    show automaticMusicCandidate, musicVideoAllowed;
import '../../music/services/music_song_radio.dart';
import '../../music/models/music_similar_radio_preferences.dart';
import '../../music/services/music_lyrics_widget.dart';
import '../../music/services/music_listening_history.dart';
import '../../music/services/cached_music.dart';
import '../../music/services/music_queue_preparation.dart';
import '../../music/services/music_prefetch_network_policy.dart';
import '../../settings/models/errors/invidious_service_error.dart';
import '../../settings/models/music_unavailable_song_action.dart';
import '../../playlists/models/playlist.dart';
import '../../playlists/models/playlist_reference.dart';
import '../../playlists/services/playlist_load_session.dart';
import '../../playlists/services/playlist_progress.dart';
import '../../main.dart';
import '../../media_handler.dart';
import '../../service.dart'
    show PlaybackNetworkMetadataScope, VideoLoadObserver, WatchDetailsLoader;
import '../../settings/models/db/settings.dart';
import '../../settings/models/db/server.dart';
import '../../utils/interfaces/db.dart';
import '../../videos/services/watch_history.dart';
import '../../playback_sync/checkpoint.dart';
import '../../playback_sync/playback_sync.dart';
import '../../settings/states/settings.dart';
import '../../utils/models/pair.dart';
import '../../videos/models/db/progress.dart' as db_progress;
import '../../videos/models/db/progress.dart' show playbackHistoryRevision;
import '../../videos/models/db/history_video_cache.dart';
import '../../videos/models/sponsor_segment.dart';
import '../../videos/models/sponsor_segment_types.dart';
import '../../videos/models/video.dart';
import '../../videos/models/watch_video_selection.dart';
import '../../videos/models/video_chapter.dart';
import '../models/android_music_resumption.dart';
import '../models/playback_session.dart';
import '../models/playback_session_persistence.dart';
import '../models/sponsor_skip_notice.dart';
import '../models/playback_queue.dart';
import '../models/named_music_queue.dart';
import '../models/manual_music_preparation.dart';
import '../models/music_selection_feedback.dart';
import '../models/playback_pitch.dart';
import '../models/backend_playback.dart';
import '../models/backend_recovery.dart';
import '../models/playback_recovery.dart';
import '../models/recording_playback_failure.dart';
import '../models/playback_learning_clock.dart';
import '../models/music_audio_quality.dart';
import '../models/playback_instance_fallback.dart';
import '../models/music_passage_target.dart';
import '../models/music_ab_repeat.dart';
import '../models/local_music_playback.dart';
import '../models/music_playback_trace.dart';
import '../models/music_startup_budget.dart';
import '../models/music_startup_priority.dart';
import '../models/music_queue_shuffle.dart';
import '../models/watch_audio_track.dart';
import '../models/watch_cast_transport.dart';
import 'audio_player.dart';
import 'runtime_audio_player.dart';
import '../notification_artwork_cache.dart';
import '../audio_playback_sources.dart';
import '../media_source.dart' show validatedMediaUrl;

export '../../videos/models/db/progress.dart' show playbackHistoryRevision;

part 'player.freezed.dart';
part 'adjacent_music.dart';
part 'rolling_music.dart';
part 'rolling_music_queue.dart';
part 'dynamic_music_mix.dart';
part 'alternate_music_upload.dart';
part 'music_requests.dart';
part 'music_song_radio.dart';
part 'music_mix_queue.dart';
part 'music_selection.dart';
part 'music_seek_lyrics.dart';
part 'android_music_resumption.dart';
part 'suspended_music.dart';

typedef _WiredHeadsetResume = ({
  int transportRevision,
  int focusRevision,
  int sessionRevision,
  (int, String?, String, bool) playbackOwner,
});

typedef _MusicStartupBinding = ({
  String occurrence,
  Object? scope,
  MusicStartupBudget budget
});

bool _offlineOnlyMusicOpening(IdedVideo? entry) =>
    entry is DownloadedVideo ||
    entry is Video &&
        (isLocalMusicPlaybackId(entry.videoId) ||
            entry.downloadPlaybackOnly ||
            entry.explicitMusicDownload != null);

typedef _PreparedMusicSelection = ({
  IdedVideo entry,
  Duration position,
  _SponsorInterval? initialSkip,
  List<SponsorSegment> savedSponsors,
});

class _SponsorInterval extends Pair<int> {
  final List<SponsorSegmentType> categories;

  _SponsorInterval(super.first, super.last, Iterable<SponsorSegmentType> types)
      : categories = List.unmodifiable(types);
}

typedef VideoAutoplayCountdown = ({
  IdedVideo next,
  int secondsRemaining,
  Object token,
});

typedef _VideoAutoplayOwner = ({
  int generation,
  int intentRevision,
  String from,
  String to,
});

const double targetHeight = 66;
const stepMultiplier = 1.15;

const maxInt = -1 >>> 1;

bool _hasEditedDownloadTimeline(Video? video, DownloadedVideo? file) {
  final pinned = video?.playbackSourceId;
  return file?.sponsorSegmentsRemoved == true ||
      (video?.explicitMusicDownload != null &&
          pinned is DownloadedVideo &&
          pinned.sponsorSegmentsRemoved);
}

var log = Logger('MiniPlayerController');

enum PlayerRepeat {
  noRepeat(AudioServiceRepeatMode.none),
  repeatAll(AudioServiceRepeatMode.all),
  repeatOne(AudioServiceRepeatMode.one);

  final AudioServiceRepeatMode mediaMode;
  const PlayerRepeat(this.mediaMode);
}

enum _MusicEndWait { selection, replay, skipUnavailable, manualSkip }

/// A short, non-identifying explanation for a Music queue advance.
enum MusicSkipReason { unplayable, stalled }

typedef _MusicHandoff = ({
  int generation,
  int intentRevision,
  String from,
  String? to,
  PlayerRepeat? replay,
  Stopwatch elapsed,
});

class _PreviousMusicQueue {
  final PlaybackSession session;
  final bool playing;
  final bool restoreShufflePreference;
  final Set<String> shuffleAnchors;

  _PreviousMusicQueue(this.session, this.playing, this.restoreShufflePreference,
      this.shuffleAnchors);
}

typedef _VolumePauseOwner = ({
  int intentRevision,
  int selectionRevision,
  int positionGeneration,
  int sessionRevision,
  (int, String?, String, bool) playback,
  Object? source,
});

class _PlaybackRefreshRequest {
  final Video video;
  final int generation;
  final observers = <bool Function()>{};
  late final Future<Video?> result;

  _PlaybackRefreshRequest(this.video, this.generation);

  bool get active => observers.any((observer) => observer());
}

class _RecommendationPlayback {
  final Video? video;
  final Video? requestedMusicSong;
  String? activeRecordingId;
  final String? deviceGenre;
  final String? deviceRecordingId;
  final String? playlistKey;
  final Duration duration;
  final String? occurrence;
  final RecommendationDomain domain;
  final RecommendationService service;
  final int generation;
  final String id;
  final MusicPlaybackSource? musicSource;
  final historyPrivacyRevision = db_progress.musicHistoryPrivacyRevision.value;
  final clock = PlaybackLearningClock();
  Duration lastCheckpoint = Duration.zero;
  bool clickPending;
  bool musicSkipEligible = true;

  _RecommendationPlayback(this.video, this.domain, this.service, this.id,
      this.clickPending, this.duration, this.occurrence,
      {this.deviceGenre,
      this.requestedMusicSong,
      this.musicSource,
      this.deviceRecordingId,
      this.playlistKey})
      : activeRecordingId = video?.videoId,
        generation = service.generation(domain);
}

/// A single, short-lived removal from the current live queue.
class MusicQueueRemovalUndo {
  static const duration = Duration(seconds: 10);

  final int count;
  final Object _token;
  final int _generation;
  final List<_QueueRemovalRun<Video>> _videos;
  final List<_QueueRemovalRun<DownloadedVideo>> _offline;
  final List<_QueueRemovalRun<_QueueTraversalEntry>> _traversal;
  final Map<String, String> _recommendationSources;
  final Set<String> _shuffleAnchors;
  final Set<String> _mixGenerated;
  final Set<String> _newMixRemovals;
  final _age = Stopwatch()..start();

  MusicQueueRemovalUndo._(
    this.count,
    this._token,
    this._generation,
    this._videos,
    this._offline,
    this._traversal,
    this._recommendationSources,
    this._shuffleAnchors,
    this._mixGenerated,
    this._newMixRemovals,
  );
}

typedef _QueueTraversalEntry = ({String id, bool current});
typedef _QueuePositionKey = (String, int);

/// Traversal history can contain repeat visits to the same occurrence.
Iterable<_QueuePositionKey> _queuePositionKeys<T>(
    List<T> entries, String Function(T) idOf) sync* {
  final visits = <String, int>{};
  for (final entry in entries) {
    final id = idOf(entry);
    yield (id, visits.update(id, (count) => count + 1, ifAbsent: () => 0));
  }
}

class _QueueRemovalRun<T> {
  final List<T> entries;
  final _QueuePositionKey? previous;
  final _QueuePositionKey? next;
  final int retainedBefore;

  _QueueRemovalRun(this.entries, this.previous, this.next, this.retainedBefore);

  static List<_QueueRemovalRun<T>> capture<T>(
      List<T> entries, String Function(T) idOf, Set<String> removed) {
    final keys = _queuePositionKeys(entries, idOf).toList();
    final runs = <_QueueRemovalRun<T>>[];
    var retained = 0;
    var index = 0;
    while (index < keys.length) {
      if (!removed.contains(keys[index].$1)) {
        index++;
        retained++;
        continue;
      }
      final start = index++;
      while (index < keys.length && removed.contains(keys[index].$1)) {
        index++;
      }
      runs.add(_QueueRemovalRun(
        entries.sublist(start, index),
        start == 0 ? null : keys[start - 1],
        index == keys.length ? null : keys[index],
        retained,
      ));
    }
    return runs;
  }

  static List<T> restore<T>(List<T> entries, String Function(T) idOf,
      List<_QueueRemovalRun<T>> runs) {
    if (runs.isEmpty) return entries;
    final positions = {
      for (final (index, key) in _queuePositionKeys(entries, idOf).indexed)
        key: index,
    };
    final insertions = <int, List<T>>{};
    for (final run in runs) {
      final previous = positions[run.previous];
      final slot = positions[run.next] ??
          (previous == null
              ? run.retainedBefore.clamp(0, entries.length)
              : previous + 1);
      insertions.putIfAbsent(slot, () => []).addAll(run.entries);
    }
    return [
      for (var i = 0; i <= entries.length; i++) ...[
        ...?insertions[i],
        if (i < entries.length) entries[i],
      ],
    ];
  }
}

class _MusicListeningPlayback {
  _MusicListeningPlayback(this.write, this.started);

  final PlaybackHistoryWrite write;
  final Future<void> started;
  final clock = PlaybackLearningClock();
  Duration lastCheckpoint = Duration.zero;
  Future<void>? pendingCheckpoint;

  Future<void>? checkpoint({required Duration interval}) {
    final played = clock.played;
    final previous = lastCheckpoint;
    if (played <= previous || played - previous < interval) {
      return pendingCheckpoint;
    }
    lastCheckpoint = played;
    final pending =
        write.recordListeningTime(played).catchError((Object error) {
      if (lastCheckpoint == played) lastCheckpoint = previous;
      log.fine('Could not save Music listening time (${error.runtimeType})');
    });
    pendingCheckpoint = pending;
    return pending;
  }
}

typedef _BluetoothRoute = ({String id, int? portId});
typedef _BluetoothPlaybackOwner = ({
  String profileId,
  String? queueId,
  int sourceGeneration,
  int positionGeneration,
  int intentRevision,
});

class _BluetoothReconnectPause {
  final _BluetoothRoute route;
  final _BluetoothPlaybackOwner owner;
  bool disconnected;

  _BluetoothReconnectPause(this.route, this.owner,
      {required this.disconnected});
}

typedef _WatchHandoff = ({
  bool Function() isCurrent,
  void Function(VoidCallback abort) onPreparing,
  VoidCallback onCommitted,
  WatchDetailsLoader? loadDetails,
});

List<Video> watchQueueSuggestions(Video video, SettingsState settings,
    {String? profileId}) {
  if (video.recommendedVideos.isEmpty ||
      !settings.showSuggestedVideos ||
      !settings.playRecommendedNext) {
    return const [];
  }
  return RecommendationService.forProfile(db, profileId ?? db.profileId)
      .eligibleWatchQueue(video);
}

class PlayerCubit extends Cubit<PlayerState> with WidgetsBindingObserver {
  late final _MusicRequests _musicRequests = _MusicRequests(this);

  List<IdedVideo> get musicRequests => _musicRequests.pending;
  ValueListenable<int> get musicRequestRevision => _musicRequests.revision;
  bool get playingMusicRequests => _musicRequests.playing;
  bool get canPlayMusicRequests => _musicRequests.canPlay;
  bool get hasMusicRequestSuccessor => _inMusicQueue && _musicRequests.playing;

  bool canAddMusicRequest(IdedVideo entry) => _musicRequests.canAdd(entry);
  bool addMusicRequest(IdedVideo entry,
      {PlaylistReference? recommendationSource,
      bool inheritCurrentRecommendationSource = false}) {
    final IdedVideo? current =
        state.currentlyPlaying ?? state.offlineCurrentlyPlaying;
    final currentId = state.currentQueueId;
    final sourceKey = inheritCurrentRecommendationSource &&
            current?.videoId == entry.videoId &&
            playbackQueueId(entry) == currentId
        ? _musicRecommendationSources[currentId]
        : null;
    return _musicRequests.add(entry,
        recommendationSource: recommendationSource,
        inheritedSourceKey: sourceKey);
  }

  bool canAddDeviceMusicRequest(OnDeviceMusicEntry entry) =>
      _musicRequests.canAddDevice(entry);
  bool addDeviceMusicRequest(OnDeviceMusicEntry entry,
          {PlaylistReference? recommendationSource}) =>
      _musicRequests.addDevice(entry,
          recommendationSource: recommendationSource);

  void removeMusicRequest(IdedVideo entry) => _musicRequests.remove(entry);

  Future<bool> playMusicRequests() => _musicRequests.start();
  Future<bool> returnFromMusicRequests() => _musicRequests.returnToCollection();

  static PlayerCubit? _sessionOwner;

  ({String value, PlaybackSession? session})? _decodedSuspendedMusic;
  int _sessionHistoryRevision = 0;

  /// A paused Music preview is independent of the mounted Watch transport.
  ValueListenable<int> get suspendedMusicRevision =>
      PlaybackSessionPersistence.revision;

  String? get _suspendedMusicValue {
    final database = _profileDatabase;
    final persistence = database.playbackSessionPersistence;
    if (persistence.resetting) return null;
    return persistence.heldMusic?.value ??
        (_rememberMusicQueue
            ? database.getSettings(suspendedMusicSessionSetting)?.value
            : null);
  }

  PlaybackSession? get suspendedMusicSession {
    if (isClosed || _isDisposing || _switchingProfile) return null;
    final value = _suspendedMusicValue;
    if (value == null || value.isEmpty) return null;
    if (_decodedSuspendedMusic?.value != value) {
      _decodedSuspendedMusic =
          (value: value, session: PlaybackSession.decode(value));
    }
    final saved = _decodedSuspendedMusic?.session;
    if (saved == null ||
        !saved.audio ||
        saved.ownerProfileId != _profileDatabase.profileId) {
      return null;
    }
    return _admittedPlaybackSession(saved);
  }

  IdedVideo? get suspendedMusicEntry {
    final saved = suspendedMusicSession;
    if (saved == null) return null;
    if (saved.currentDeviceId case final id?) {
      final library = LocalMusicLibrary.instance;
      final accepted = library.acceptsSessionSelection(saved.localSelectionId);
      if (!accepted && devicePlaylistFileProof(localMusicTrackId(id)) == null) {
        return null;
      }
      final track = localMusicTrackForPlayback(id);
      return track == null
          ? null
          : localMusicPlaybackEntry(track, _profileDatabase.profileId,
              occurrenceId: id);
    }
    if (saved.currentSavedDownloadId != null) {
      return _sessionOfflineEntries(saved, false)
          .where((entry) => playbackQueueId(entry) == saved.currentId)
          .firstOrNull;
    }
    final video = saved.videos
        .where((entry) => playbackQueueId(entry) == saved.currentId)
        .firstOrNull;
    if (video?.explicitMusicDownload != null &&
        _explicitDownload(video!) == null) {
      return null;
    }
    return video;
  }

  Future<void> discardSuspendedMusic() {
    if (isClosed ||
        _isDisposing ||
        _switchingProfile ||
        _suspendedMusicValue?.isNotEmpty != true) {
      return Future.value();
    }
    return _writeSuspendedMusic('', dismissed: suspendedMusicSession);
  }

  /// Resolve the saved source while Watch stays mounted. Only an admitted
  /// Play request can install a different queue or move media controls to it.
  Future<bool> resumeSuspendedMusic({bool expandPlayer = true}) async {
    final database = _profileDatabase;
    final persistence = database.playbackSessionPersistence;
    final historyRevision = persistence.resetRevision;
    final value = _suspendedMusicValue;
    final saved = suspendedMusicSession;
    final scope = _playbackSessionScope;
    final owner = _sessionOwner;
    if (value == null || saved == null || scope == null) return false;
    final restored = await _restoreMusicPlaybackCheckpoint(saved,
        playing: true,
        namedId: saved.namedQueueId,
        expandPlayer: expandPlayer,
        canCommit: () =>
            identical(database, _profileDatabase) &&
            identical(owner, _sessionOwner) &&
            scope == _playbackSessionScope &&
            historyRevision == persistence.resetRevision &&
            _suspendedMusicValue == value,
        onCommit: () => _musicRequests.restore(saved, suspended: value));
    if (restored) await PlayerCubit._sessionWrite;
    return restored;
  }

  void _claimPlaybackSession() {
    if (identical(_sessionOwner, this)) return;
    _sessionOwner?.cancelPendingMusicSelection();
    _sessionOwner = this;
  }

  final musicMediaSave = MusicMediaSave();
  ({
    MusicMediaControls controls,
    int generation,
    MusicMediaSaveRequest request,
    MusicLibraryEntry? likeSong,
    ({Video seed, String title})? radio,
  })? _musicMediaTarget;
  static final _runtimePlayers = <PlayerCubit>{};
  static PodcastPlayer? _podcastOwner;
  static VoidCallback? _closePodcastVideo;
  static Future<MediaHandler>? _sharedMediaInitialization;
  ({String id, bool music, bool live})? _tuningSource;
  int _nextLocalOccurrence = 1;
  ({String id, LocalMusicTrack track, bool seekable})? _pendingOpenedAudio;
  ({String id, LocalMusicTrack track, bool seekable})? _currentOpenedAudio;
  String? _queuedDeviceSelectionId;
  static Future<void> get _sessionWrite =>
      PlaybackSessionPersistence.pendingWrites;
  final _namedMusicQueuesRevision = ValueNotifier(0);
  String? _activeNamedMusicQueueId;
  String? _namedMusicQueuesValue;
  List<NamedMusicQueue> _namedMusicQueues = const [];
  static const _playbackCheckpointInterval = Duration(seconds: 15);
  final SettingsCubit settings;
  final musicSound = MusicSoundController();
  MusicAudioQualityMenu? musicAudioQuality;
  Future<MusicAudioQualityMenu?> Function()? loadCachedMusicAudioQuality;
  final _musicAbRepeat = ValueNotifier<MusicAbRepeatControls?>(null);
  ValueListenable<MusicAbRepeatControls?> get musicAbRepeat => _musicAbRepeat;

  void reportMusicAbRepeatControls(MusicAbRepeatControls? controls) {
    if (_isDisposing ||
        isClosed ||
        (controls != null &&
            controls.generation != backendPlaybackGeneration)) {
      return;
    }
    _musicAbRepeat.value = controls;
  }

  final _musicContentAdvisory =
      ValueNotifier<PlayingMusicContentAdvisory?>(null);
  ValueListenable<PlayingMusicContentAdvisory?> get musicContentAdvisory =>
      _musicContentAdvisory;
  int? _watchAudioGeneration;
  int? _watchSelectionGeneration;
  String? _requestedWatchAudioTrack;
  String? _effectiveWatchAudioTrack;
  String? _watchProgressiveUrl;
  ({Video video, WatchManifestSource source})? _watchManifest;
  bool _watchUnidentifiedChoice = false;
  final _learningTime = Stopwatch()..start();
  final int Function()? _learningTimeMicroseconds;
  _RecommendationPlayback? _learningPlayback;
  bool _learningOccurrenceExcluded = false;
  int _learningSequence = 0;
  Future<void>? _learningWrite;
  String? _selectedWatchVideoId;
  ({
    int generation,
    int? queueRevision,
    Video source,
    WatchDetailsLoader load,
  })? _watchDetails;
  final PlaylistReference? _initialPlaylistReference;
  final PlaylistReference? _initialRecommendationSource;
  final PlaylistLoadSession? _initialPlaylistLoader;
  final MusicMixContinuation? _initialMixContinuation;
  final int _initialPlaylistIndex;
  final bool? _initialPlaylistAudio;
  final bool _initialPlaylistShuffleOnce;
  final bool _skipUnavailableOnStart;
  final String? _initialQueueTitle;
  final MusicCardOrigin? _initialMusicCardOrigin;
  final ({
    String title,
    int? startIndex,
    bool Function() isCurrent,
    List<PlaylistReference?>? recommendationSources,
  })? _initialMusicCollection;
  final Future<bool?> Function(PlayerCubit)? _initialMusicMix;
  final Future<void> Function(PlayerCubit)? _initialMusicResult;
  final bool _initialFromMusic;
  final bool _initialSongTap;
  final bool _initialCollectionDetail;
  // Origin follows the queue occurrence across mode switches and decoder retries.
  final _musicHistoryEntries = <String>{};
  final _musicRecommendationSources = <String, String>{};
  bool _musicHistoryPlaylist = false;
  PlaybackHistoryWrite? _activeHistoryWrite;
  PlaybackHistoryWrite? _preparingHistoryWrite;
  _MusicListeningPlayback? _musicListeningPlayback;
  Future<void>? _musicListeningFinish;
  final List<LocalMusicTrack>? _initialLocalMusic;
  final List<OnDeviceMusicEntry>? _initialOnDeviceMusic;
  final bool Function()? _initialOnDeviceMusicIsCurrent;
  final bool _retainInitialOnDeviceQueueOrder;
  PlaylistReference? _playlistReference;
  String? _musicQueueTitle;
  MusicMix? get _musicMix => switch (_rollingMusicQueue) {
        final _RollingMusicMix mix => mix.musicMix,
        _ => null,
      };
  MusicMixSteering _musicMixSteering = MusicMixSteering.balanced;
  MusicMixFamiliarity _musicMixFamiliarity = MusicMixFamiliarity.balanced;
  Object? _musicMixRequest;
  final _musicMixGenerated = <String>{};
  final _musicMixRemoved = <String, Object>{};
  MusicCardOrigin? _musicCardOrigin;
  PlaylistLoadSession? _playlistLoader;
  _RollingMusicQueue? _rollingMusicQueue;
  StreamSubscription<PlaylistLoadSnapshot>? _playlistLoadSubscription;
  final _playlistEntries = LinkedHashMap<String, Video>();
  final _musicShuffleAnchors = <String>{};
  bool _playlistMembershipKnown = false;
  int _playlistGeneration = 0;
  String _passageQueueId = const Uuid().v4();
  static const videoAutoplayCountdownSeconds = 5;
  final _videoAutoplayCountdown = ValueNotifier<VideoAutoplayCountdown?>(null);
  Timer? _videoAutoplayTimer;
  StreamSubscription<SettingsState>? _videoAutoplaySettings;
  _VideoAutoplayOwner? _videoAutoplayOwner;
  int? _videoAutoplayEndedGeneration;
  int? _videoAutoplayOpeningGeneration;

  ValueListenable<VideoAutoplayCountdown?> get videoAutoplayCountdown =>
      _videoAutoplayCountdown;

  bool _waitingForPlaylist = false;
  bool _waitingForPlaylistUserSkip = false;
  bool _playlistSourceComplete = true;
  bool _sessionTransitionPending = false;
  Object? _queueRemovalToken;
  String? _playlistCheckpointSignature;
  final playlistLoadingRevision = ValueNotifier(0);

  PlaylistReference? get playlistReference => _playlistReference;

  String? musicRecommendationSourceKeyForOccurrence(String? queueId) =>
      _musicRecommendationSources[queueId];

  PlaylistReference? get musicRecommendationSourceForCurrentEntry {
    final source = _playlistReference;
    final key = _musicRecommendationSourceKey(source);
    return key != null &&
            _musicRecommendationSources[state.currentQueueId] == key
        ? source
        : null;
  }

  String? _musicRecommendationSourceKey(PlaylistReference? source) =>
      source != null && source.matchesOwner(_profileDatabase)
          ? musicPlaylistRecommendationKey(source)
          : null;

  void _assignMusicRecommendationSource(
      Iterable<String> occurrences, PlaylistReference? source,
      {List<PlaylistReference?>? recommendationSources}) {
    final key = _musicRecommendationSourceKey(source);
    for (final (index, occurrence) in occurrences.indexed) {
      final sourceKey = recommendationSources == null
          ? key
          : _musicRecommendationSourceKey(recommendationSources[index]);
      if (sourceKey == null) {
        _musicRecommendationSources.remove(occurrence);
      } else {
        _musicRecommendationSources[occurrence] = sourceKey;
      }
    }
  }

  String? get musicQueueTitle {
    final reference = _playlistReference;
    if (reference == null) return _musicQueueTitle;
    final title = normalizedQueueTitle(_playlistLoader?.playlist.title);
    return title != null && title != reference.playlistId
        ? title
        : reference.displayTitle ?? _musicQueueTitle;
  }

  int _musicQueueRevision = 0;
  int get musicQueueRevision => _musicQueueRevision;
  static const previousMusicQueueOfferDuration = Duration(seconds: 6);
  final _previousMusicQueue = ValueNotifier<_PreviousMusicQueue?>(null);
  ValueListenable<Object?> get previousMusicQueueOffer => _previousMusicQueue;
  int _previousMusicQueueRevision = 0;

  int get playlistGeneration => _playlistGeneration;
  int get playbackOccurrenceRevision => _videoSwitchGeneration;
  int get transportIntentRevision => _transportIntentRevision;

  bool get canPreviewMusic =>
      !isClosed &&
      !_isDisposing &&
      !_switchingProfile &&
      !state.isClosing &&
      !playbackInterrupted &&
      activePodcast == null &&
      !_sessionTransitionPending &&
      openingMusicEntry == null &&
      state.mediaEvent.state != MediaState.loading &&
      state.mediaEvent.state != MediaState.buffering &&
      (!state.isPlaying || state.isAudio) &&
      (!state.hasVideo || state.isPlaying || _requestedPlaying != true);

  /// A local playlist's source entries exclude songs appended to playback.
  Video? get currentLocalPlaylistEntry {
    final source = _playlistReference;
    final entry = _playlistEntries[state.currentQueueId];
    if (!_playlistMembershipKnown ||
        source == null ||
        source.kind != PlaylistSourceKind.local ||
        source.profileId != _profileDatabase.profileId ||
        _switchingProfile ||
        _sessionTransitionPending ||
        entry == null ||
        state.currentlyPlaying?.videoId != entry.videoId ||
        entry.explicitMusicDownload != null) {
      return null;
    }
    return entry;
  }

  bool get isPlaylistLoading => _rollingMusicQueue != null
      ? !_rollingMusicQueue!.complete && _rollingMusicQueue!.loading
      : _playlistLoader?.loading ?? false;
  bool get playlistComplete =>
      _rollingMusicQueue?.complete ??
      (_playlistReference == null ||
          (_playlistLoader?.complete ?? _playlistSourceComplete));
  Object? get playlistLoadingError => _rollingMusicQueue != null
      ? (_rollingMusicQueue!.complete ? null : _rollingMusicQueue!.error)
      : _playlistLoader?.error;
  late IDbClient _profileDatabase;
  WatchRepository? _watchRepository;
  Server? _watchAccount;
  WatchVideoAccount? _watchSource;
  String? _watchVideoId;
  bool _watchLocalOnly = false;
  int? _watchRevision;
  bool _switchingProfile = false;
  MediaHandler? _mediaSessionHandler;
  RuntimeAudioPlayer? _runtimeAudio;
  bool get ownsAudioDecoder => _runtimeAudio != null;
  AudioPlayerCubit? get runtimeAudioDecoder => _runtimeAudio?.decoder;

  Future<Duration?> Function()? _watchPositionReader;
  int _modeRequestRevision = 0;

  void registerWatchPositionReader(Future<Duration?> Function() reader) {
    if (!state.isAudio && _watchPositionReader != null) {
      _retireDecoderPosition();
    }
    _watchPositionReader = reader;
  }

  void unregisterWatchPositionReader(Future<Duration?> Function() reader) {
    if (_watchPositionReader != reader) return;
    if (!state.isAudio) _retireDecoderPosition();
    _watchPositionReader = null;
  }

  VoidCallback? prepareBrowseMusicAudio(BrowseMusicDecoderOffer offer,
      {required bool Function() visible, required bool Function() consent}) {
    if (kIsWeb || defaultTargetPlatform != TargetPlatform.android) return null;
    return _runtimeAudio?.prepareBrowseMusicAudio(offer,
        visible: visible, consent: consent);
  }

  PausedBrowseMusicAudio? takeBrowseMusicAudio(Video video) =>
      _runtimeAudio?.takeBrowseMusicAudio(video);

  VoidCallback? prepareDiscoveryPlayer() {
    if (_musicTap != null ||
        MusicStartupPriority.active.value ||
        !_canPrepareEmptyMusicPlayer()) {
      return null;
    }
    return _runtimeAudio?.prepareForDiscovery();
  }

  bool _canInitializeColdMusicDecoder(_MusicTap tap) =>
      tap.current &&
      !tap.committed &&
      MusicPlaybackTrace.role == MusicRequestRole.selected &&
      _canPrepareEmptyMusicPlayer();

  bool _canPrepareEmptyMusicPlayer() {
    if (kIsWeb ||
        defaultTargetPlatform != TargetPlatform.android ||
        isClosed ||
        _isDisposing ||
        _switchingProfile ||
        _runtimeAudio == null ||
        runtimeAudioDecoder != null ||
        WidgetsBinding.instance.lifecycleState != AppLifecycleState.resumed ||
        activePodcast != null ||
        _closePodcastVideo != null) {
      return false;
    }
    final published = _mediaSessionHandler?.playbackState.value;
    if (published != null &&
        (published.playing ||
            published.processingState != AudioProcessingState.idle)) {
      return false;
    }
    return !_runtimePlayers.any((owner) =>
        !owner.isClosed &&
        !owner._isDisposing &&
        (owner.state.hasVideo || owner._backendSwitchPending));
  }

  Timer? _scheduleColdMusicDecoder(bool Function() active,
      {required bool racingBrowse}) {
    final tap = _originatingMusicTap;
    if (tap == null || !active() || !_canInitializeColdMusicDecoder(tap)) {
      return null;
    }
    // A fast response cancels the timer. With two requests already sent,
    // allow either to finish before allocating a native player.
    final grace = Duration(milliseconds: racingBrowse ? 200 : 60);
    return Timer(grace, () {
      if (active() && _canInitializeColdMusicDecoder(tap)) {
        _runtimeAudio?.initializeColdMusicDecoder(tap.trace);
      }
    });
  }

  AndroidMusicResumption? _androidResumeSource;
  String? _androidRemoteOccurrence;
  int _androidResumeRevision = 0;
  bool _androidResumeSuppressed = false;
  bool _androidResumeStarting = false;
  Timer? _androidResumeStartupTimer;
  StreamSubscription<Object?>? _carBrowseSubscription;
  StreamSubscription<bool>? _carQueueLockSubscription;
  StreamSubscription<(bool, PlayerRepeat, bool)>? _mediaQueueModes;
  Future<void> _mediaShuffleWrite = Future<void>.value();
  late final StreamSubscription<SettingsState> _sponsorBlockSubscription;

  Object? get androidAutoSession => _playbackSessionScope;

  StreamSubscription<AppState>? _selectionSessionChanges;

  void _observeMusicSelectionSession() {
    _stopObservingMusicSelectionSession();
    final scope = _playbackSessionScope;
    _selectionSessionChanges = settings.appCubit.stream.listen((_) {
      if (_playbackSessionScope != scope) cancelPendingMusicSelection();
    });
  }

  void _stopObservingMusicSelectionSession() {
    unawaited(_selectionSessionChanges?.cancel());
    _selectionSessionChanges = null;
  }

  Object? get _playbackSessionScope {
    final app = settings.appCubit.state;
    final proxy = NetworkProxy.instance;
    if (isClosed ||
        _isDisposing ||
        _switchingProfile ||
        app.globalLoading ||
        app.sessionRecoveryRequired ||
        app.profileId != db.profileId ||
        _profileDatabase.profileId != db.profileId ||
        proxy.isChanging) {
      return null;
    }
    return (db, app.profileId, app.sessionRevision, app.server, proxy.config);
  }

  Object? get androidAutoQueueOwner {
    final scope = androidAutoSession;
    if (scope == null || _sessionOwner != this || activePodcast != null) {
      return null;
    }
    return (this, scope, _playlistGeneration);
  }

  Object? get androidAutoEditableQueue {
    if (settings.state.musicQueueLocked ||
        _sessionTransitionPending ||
        _backendSwitchPending ||
        _preparingSelectedSong ||
        _hasPendingMusicHandoff ||
        hasOpeningMusicCrossfade?.call() == true ||
        !state.isAudio ||
        !state.hasVideo ||
        state.isHidden ||
        state.isClosing ||
        !_isMusicEntry(
          state.currentlyPlaying ?? state.offlineCurrentlyPlaying,
        )) {
      return null;
    }
    return androidAutoQueueOwner;
  }

  Set<String> get _androidAutoMusicIds =>
      (state.videos.isNotEmpty ? state.videos : state.offlineVideos)
          .where(_isMusicEntry)
          .map(playbackQueueId)
          .toSet();

  Map<String, Set<AndroidAutoQueueAction>> androidAutoQueueActions(
    Iterable<String> occurrences,
  ) {
    if (androidAutoEditableQueue == null) return const {};
    final music = _androidAutoMusicIds;
    final upcoming = state.playQueue.where(music.contains).toList();
    final indices = {for (final (i, id) in upcoming.indexed) id: i};
    return {
      for (final id in occurrences)
        if (id != state.currentQueueId && music.contains(id))
          id: {
            AndroidAutoQueueAction.removeFromQueue,
            if ((indices[id] ?? 0) > 0) AndroidAutoQueueAction.moveQueueEarlier,
            if (indices.containsKey(id) && indices[id]! + 1 < upcoming.length)
              AndroidAutoQueueAction.moveQueueLater,
          },
    };
  }

  bool editAndroidAutoQueue(
    Object owner,
    String occurrence,
    AndroidAutoQueueAction action,
  ) {
    if (androidAutoEditableQueue != owner ||
        androidAutoQueueActions([occurrence])[occurrence]?.contains(action) !=
            true) {
      return false;
    }
    if (action == AndroidAutoQueueAction.removeFromQueue) {
      return removeInactiveQueueOccurrences({occurrence}) != null;
    }
    final order = state.playQueue.toList();
    final music = _androidAutoMusicIds;
    final upcoming = order.where(music.contains).toList();
    final index = upcoming.indexOf(occurrence);
    if (action == AndroidAutoQueueAction.moveQueueEarlier) {
      moveQueueOccurrence(occurrence, beforeId: upcoming[index - 1]);
    } else {
      // The car omits non-Music rows. Move past the next visible song while
      // leaving any hidden rows in their existing relative order.
      final after = order.indexOf(upcoming[index + 1]) + 1;
      moveQueueOccurrence(
        occurrence,
        beforeId: after < order.length ? order[after] : null,
      );
    }
    return true;
  }

  Future<bool> addToAndroidAutoQueue(
    Object owner, {
    Video? video,
    OnDeviceMusicEntry? device,
  }) {
    bool current() => androidAutoEditableQueue == owner;
    if (!current()) return Future.value(false);
    if (video != null && state.videos.isNotEmpty) {
      return enqueueMusicSongs([video], next: false);
    }
    if (device != null && state.offlineVideos.isNotEmpty) {
      return enqueueOnDeviceMusic([device], next: false, isCurrent: current);
    }
    return Future.value(false);
  }

  PodcastPlayer? _podcasts;
  PodcastPlayer get podcasts => _podcasts ??= PodcastPlayer(
      beforeStart: _prepareForPodcastPlayback,
      profileId: () => db.profileId,
      canPlay: () =>
          !isClosed &&
          !_isDisposing &&
          !_switchingProfile &&
          !NetworkProxy.instance.isChanging &&
          !settings.appCubit.state.globalLoading &&
          !settings.appCubit.state.sessionRecoveryRequired &&
          db.profileId == _profileDatabase.profileId,
      mediaHandler: () => _mediaSessionHandler,
      progressForProfile: (profileId) =>
          PodcastProgressStore.forProfile(db, profileId));
  PodcastPlayer? get activePodcast => _podcastOwner?.active == true
      ? _podcastOwner
      : _podcasts?.active == true
          ? _podcasts
          : null;
  final _beforeProfileSwitch = <AsyncCallback>{};
  Future<void> _watchBinding = Future.value();
  late final AudioSession _audioSession;
  bool _hasAudioSession = false;
  AudioSession get audioSession => _audioSession;
  set audioSession(AudioSession value) {
    _audioSession = value;
    _hasAudioSession = true;
  }

  bool? _requestedPlaying;
  ManualMusicPreparer? manualMusicPreparer;
  VoidCallback? captureManualMusicReadiness;
  ({String occurrence, MusicPlaybackTrace trace})? _pendingMusicTrace;
  ({int generation, MusicPlaybackTrace trace})? _decoderMusicTrace;

  MusicPlaybackTrace? get musicTraceForCurrentSource =>
      _decoderMusicTrace?.generation == backendPlaybackGeneration
          ? _decoderMusicTrace?.trace
          : null;

  void confirmMusicStartup(IdedVideo entry,
      {required int generation,
      bool remote = false,
      BackendPlayback? route,
      MusicStreamingQuality? quality}) {
    if (generation != backendPlaybackGeneration ||
        playbackQueueId(entry) != state.currentQueueId) {
      return;
    }
    BackendPlayback? confirmedRoute;
    if (remote && entry is Video && _currentPlaybackSource(entry)) {
      service.confirmRecentMusicMetadata(entry);
      if (route != null) {
        confirmedRoute = route;
        _recordMusicPlayability(entry, route, MusicPlayabilityOutcome.played,
            quality: quality);
      }
    }
    musicTraceForCurrentSource?.finish(MusicPlaybackOutcome.played,
        confirmedRoute: confirmedRoute,
        candidate: musicCandidateOrdinal(entry));
    finishMusicStartupBudget(entry);
  }

  void reportTerminalMusicAudioFailure(
      Video entry, BackendPlayback route, Object error,
      {required int generation,
      required MusicStreamingQuality quality,
      Video? attempted}) {
    if (generation != backendPlaybackGeneration ||
        !_currentPlaybackSource(entry) ||
        _preparingSelectedSong ||
        !intendsPlayback ||
        playbackInterrupted) {
      return;
    }
    _recordTerminalMusicPlayability(attempted ?? entry, route, error,
        quality: quality);
  }

  void _recordTerminalMusicPlayability(
      Video entry, BackendPlayback route, Object error,
      {MusicStreamingQuality? quality}) {
    if (error is PlaybackNetworkOffline ||
        error is PlaybackNetworkRecoveryInProgress) {
      return;
    }
    final MusicPlayabilityOutcome outcome;
    if (error is NoPlayableMusicRendition || isUnavailableMusicVideo(error)) {
      outcome = MusicPlayabilityOutcome.unavailable;
    } else if (error is PlayerException &&
        !error.backendRetryable &&
        !error.hasInstanceCooldown &&
        !error.mediaOriginBlocked &&
        !error.nadekoMediaRefused &&
        error.retryAfter == null) {
      if (error.uploadUnavailable || error.renditionUnplayable) {
        outcome = MusicPlayabilityOutcome.unavailable;
      } else if (isTemporaryMusicMediaFailure(error)) {
        // Media3 decoder init/query, decode and format failures can invalidate
        // a previous result on this device. They can succeed on a later retry.
        outcome = MusicPlayabilityOutcome.decoderFailure;
      } else {
        return;
      }
    } else {
      return;
    }
    _recordMusicPlayability(entry, route, outcome, quality: quality);
  }

  void _recordMusicPlayability(
      Video entry, BackendPlayback route, MusicPlayabilityOutcome outcome,
      {MusicStreamingQuality? quality}) {
    if (isClosed ||
        _isDisposing ||
        _switchingProfile ||
        _profileDatabase.profileId != db.profileId ||
        _profileDatabase.musicHistoryRecordingPaused ||
        !audioPlaybackRouteIsCurrent(route)) {
      return;
    }
    final source = entry.playbackSourceId;
    final upload = source is MusicAlternateUpload ? source.upload : entry;
    if (!isKnownPublicRecording(upload) ||
        entry.downloadPlaybackOnly ||
        entry.explicitMusicDownload != null ||
        source is ReusedMusicAudio ||
        CachedMusicPlayback.of(entry) != null) {
      return;
    }
    try {
      MusicRecommendationPlayability.forProfile(db, _profileDatabase.profileId)
          .recordPlayback(upload, route, outcome, playbackQuality: quality);
    } on StateError {
      // A confirmed decoder cannot depend on its profile still being writable.
      log.fine('Could not update Music recommendation playability');
    }
  }

  // The audio decoder reserves a successor before a crossfade starts.
  ValueGetter<bool>? hasOpeningMusicCrossfade;
  ({String id, int generation, String uri})? _seekableProviderMedia;

  bool get canSeekCurrentMedia {
    final entry = state.offlineCurrentlyPlaying ?? state.currentlyPlaying;
    if (entry != null &&
        !state.isAudio &&
        (_observedDecoderDuration == Duration.zero ||
            duration <= Duration.zero)) {
      return false;
    }
    if (entry == null || !isLocalMusicPlaybackId(entry.videoId)) return true;
    if (isOpenedAudioPlaybackId(entry.videoId)) {
      final opened = _currentOpenedAudio;
      return opened != null && opened.id == entry.videoId && opened.seekable;
    }
    final track = _authorizedLocalTrack(entry.videoId);
    if (track == null) return false;
    if (!track.isDocumentProvider) return true;
    final occurrence = state.currentQueueId;
    return occurrence != null &&
        state.mediaEvent.state != MediaState.error &&
        _seekableProviderMedia ==
            (
              id: occurrence,
              generation: backendPlaybackGeneration,
              uri: track.uri
            );
  }

  void reportProviderSeekability(String id, int generation, String uri,
      {required bool canSeek}) {
    final entry = state.offlineCurrentlyPlaying ?? state.currentlyPlaying;
    if (isClosed ||
        _isDisposing ||
        generation != backendPlaybackGeneration ||
        id != state.currentQueueId ||
        uri != providerMusicTrackForPlayback(entry?.videoId)?.uri) {
      return;
    }
    _seekableProviderMedia =
        canSeek ? (id: id, generation: generation, uri: uri) : null;
    if (!canSeek) invalidateSponsorReplay();
  }

  bool _preparingSelectedSong = false;
  final musicSelectionFeedback = ValueNotifier<MusicSelectionStatus?>(null);

  // Android has accepted the source. Lay out the controls under the opening
  // view during I/O, before audio focus and the Play request need the UI thread.
  void musicDecoderLoading() {
    final selection = musicSelectionFeedback.value;
    if (selection == null ||
        !selection.deferPlayerSurface ||
        selection.failed ||
        _musicTap?.openingGeneration != _videoSwitchGeneration) {
      return;
    }
    musicSelectionFeedback.value = MusicSelectionStatus(selection.occurrence,
        showOpeningPlayer: selection.showOpeningPlayer,
        openingRoute: selection.openingRoute);
  }

  _MusicTap? _musicTap;
  _MusicEndWait? _musicEndWait;
  int _musicSelectionRequestRevision = 0;
  int get musicSelectionRequestRevision => _musicSelectionRequestRevision;
  ({
    int generation,
    int request,
    MediaCommand command
  })? _committingMusicSelection;
  bool get isCommittingMusicSelection =>
      _committingMusicSelection?.generation == _videoSwitchGeneration &&
      _committingMusicSelection?.request == _musicSelectionRequestRevision;
  bool isManualMusicSelectionCommand(MediaCommand command) =>
      isCommittingMusicSelection &&
      identical(_committingMusicSelection?.command, command);
  final musicSelectionFailureRevision = ValueNotifier<int>(0);
  final _alternateChoices = ValueNotifier<List<Video>>(const []);
  final _alternateReady = ValueNotifier(false);
  MusicAlternateUpload? _persistingMusicMatch;
  _MusicUploadChoice? _alternateChoice;
  PlaybackFailureReason? _musicUploadFailure;

  ValueListenable<List<Video>> get alternateMusicUploadChoices =>
      _alternateChoices;
  ValueListenable<bool> get musicAlternateUploadReady => _alternateReady;
  bool get playingAnotherMusicUpload => _alternateReady.value;
  PlaybackFailureReason? get musicUploadFailureReason => _musicUploadFailure;
  bool get hasStagedAlternateMusicUploadChoice =>
      _alternateChoice?.staged != null;

  void dismissAlternateMusicUploadChoice() {
    if (hasStagedAlternateMusicUploadChoice) _clearMusicUploadChoice();
  }

  Future<void> playAlternateMusicUpload(Video choice) =>
      _playAlternateMusicUpload(choice);

  /// Select a performance from the current song's versions picker.
  bool canBrowseMusicPerformances(Video? original) =>
      original != null && _canBrowseMusicPerformances(original);

  Future<bool> playMusicPerformance(Video original, Video performance,
          {required String occurrenceId}) =>
      _playMusicPerformance(original, performance, occurrenceId);

  Future<bool> recoverMusicUpload(Video source, Object error,
          {required bool Function() isCurrent, Duration? position}) =>
      duringMusicStartup(
          source,
          () => _recoverMusicUpload(source, error,
              isCurrent: isCurrent, position: position));

  void reportMusicUploadReady(Video video) {
    if (video.playbackSourceId is MusicAlternateUpload &&
        _currentPlaybackSource(video)) {
      _alternateReady.value = true;
    }
  }

  /// Retry the original identity of this particular saved or playlist row
  /// before searching for another version. A fresh grant and metadata lookup
  /// are required. Automatic choices stay local to this play.
  Future<Video?> _recoverOriginalMusicVersion(Video failed, Object error,
      Server? expectedServer, bool Function() active) async {
    final version = failed.musicMetadata?.versionOrigin;
    if (version?.manual == true) throw error;
    final originalId = version?.originalId;
    if (originalId == null || !active() || !isUnavailableMusicVideo(error)) {
      return null;
    }
    final owner = _profileDatabase;
    final selectedBinding = failed.watchSource?.asBound();
    if (selectedBinding != null && selectedBinding.resolve(owner) == null) {
      return null;
    }
    WatchVideoAccount? binding = selectedBinding;
    if (!version!.publiclyListed) {
      final accounts = await owner.getServers();
      if (!active()) return null;
      final admitted = accounts
          .map(WatchVideoAccount.fromServer)
          .where(version.admitsAccount)
          .singleOrNull;
      if (admitted == null ||
          selectedBinding != null && selectedBinding != admitted) {
        return null;
      }
      binding = admitted;
    } else if (!failed.canRoutePublicly && binding == null) {
      return null;
    }
    final activity = await ActivityInstanceRoute.resolve(
        db, InstanceActivity.music,
        publicContent: binding == null && version.publiclyListed,
        originatingAccount: binding?.resolve(owner));
    bool current() =>
        active() &&
        activity.hasCurrentPreference &&
        activity.isCurrentPrimary();
    if (!current() ||
        expectedServer != null &&
            !BackendPlayback(expectedServer)
                .matchesConnection(activity.primary)) {
      return null;
    }
    final original = Video(
        videoId: originalId,
        title: failed.title,
        author: failed.author,
        musicMetadata: failed.musicMetadata?.withVersionOrigin(null),
        queueEntryId: failed.queueEntryId,
        watchSource: binding,
        isListed: binding == null);
    try {
      final resolved = await _resolveOriginalPlaybackVideo(original,
          audio: true,
          active: current,
          retainOnFailure: true,
          preserveWatchDetails: false);
      if (!current() || resolved == null) return null;
      final route = resolved.playbackConnection ?? resolved.backendPlayback;
      if (resolved.videoId != originalId ||
          route == null ||
          !route.isAdmitted(db) ||
          (binding != null && binding != resolved.watchSource?.asBound()) ||
          !musicVideoAllowed(resolved)) {
        return null;
      }
      final remaining = MusicAlternateUploadCursor.onFailure(
          (stillCurrent, allowOtherPerformances) {
        bool admitted() =>
            stillCurrent() &&
            activity.hasCurrentPreference &&
            activity.isCurrentPrimary();
        return allowOtherPerformances
            ? musicCatalogService.prepareAlternateUpload(failed,
                expectedServer: activity.primary, isCurrent: admitted)
            : musicCatalogService.prepareSameRecordingUpload(failed,
                expectedServer: activity.primary, isCurrent: admitted);
      });
      return MusicAlternateUpload(resolved,
              confident: true, remainingCandidates: remaining)
          .playbackFor(failed);
    } catch (failure) {
      if (!active() || isUnavailableMusicVideo(failure)) return null;
      rethrow;
    }
  }

  /// Native advancement belongs to the transport recording. A foreground
  /// occurrence can still carry the original ID in its queue and history.
  void reportMusicUploadProgress(Video video) {
    if (video.musicMetadata == null || !_currentPlaybackSource(video)) return;
    final source = video.playbackSourceId;
    final owner = _profileDatabase;
    final upload = source is MusicAlternateUpload ? source.upload : video;
    final route = upload.playbackConnection ?? upload.backendPlayback;
    if (route == null ||
        !route.isAdmitted(db) ||
        _switchingProfile ||
        isClosed ||
        _isDisposing ||
        db.profileId != owner.profileId) {
      return;
    }
    MusicAvailabilityHistory.forConnection(owner, route.server)
        .recordPlayed(upload.videoId);
    if (source is! MusicAlternateUpload ||
        !source.confident ||
        identical(source, _persistingMusicMatch)) {
      return;
    }
    source.remainingCandidates?.discard();
    // An automatic match belongs to this play. Keep the saved recording and
    // its playlist occurrences available for a fresh choice next time.
    if (!source.userSelected ||
        !source.allowSavingMatch ||
        !source.sameRecording) {
      return;
    }
    final match = MusicRecordingReplacement(
        source.original ?? video, source.upload,
        userSelected: source.userSelected);
    bool current() =>
        !isClosed &&
        !_isDisposing &&
        !_switchingProfile &&
        identical(_profileDatabase, owner) &&
        db.profileId == owner.profileId &&
        route.isAdmitted(db) &&
        match.admittedBy(owner);
    if (!current()) return;
    final reference = _playlistReference;
    final row = _playlistMembershipKnown
        ? _playlistEntries[state.currentQueueId]
        : null;
    _persistingMusicMatch = source;
    final library = MusicLibraryService.forProfile(db, owner.profileId);
    unawaited(Future.wait<void>([
      library.replaceSongRecording(match, isCurrent: current),
      service.replaceLocalMusicRecording(match,
          database: owner,
          playingPlaylist: reference,
          playingEntry: row,
          isCurrent: current),
      if (reference != null && row != null)
        MusicPlaylistVersions(owner).remember(
            reference,
            row.musicMetadata == null
                ? row.copyWith(musicMetadata: video.musicMetadata)
                : row,
            match.entryFor(video).toVideo(),
            playedId: video.videoId,
            isCurrent: current),
    ]).then<void>((_) {}, onError: (Object error, StackTrace stack) {
      if (identical(_persistingMusicMatch, source)) {
        _persistingMusicMatch = null;
      }
      log.warning('Could not save the matched Music recording', error, stack);
    }));
  }

  int? _musicSelectionBackupRevision;
  bool get canConfigureMusicSelectionBackup =>
      _musicSelectionBackupRevision == musicSelectionFailureRevision.value;

  static bool supportsPlaybackBackup(IdedVideo? entry) =>
      entry is Video &&
      entry.playbackSourceId is! MusicAlternateUpload &&
      entry.explicitMusicDownload == null &&
      !entry.downloadPlaybackOnly &&
      !isLocalMusicPlaybackId(entry.videoId) &&
      CachedMusicPlayback.of(entry) == null &&
      (entry.playbackConnection ?? entry.backendPlayback)
              ?.activityRoute
              ?.isPlaybackChoice !=
          true &&
      (entry.backendPlayback ?? entry.playbackConnection)?.manualSelection !=
          true;
  bool _playbackInterrupted = false;
  AudioInterruptionType? _audioInterruptionType;
  bool _videoFocusActivationRequired = false;
  final Future<bool> Function()? _activateVideoFocus;
  int _audioFocusRevision = 0;
  bool _resumePlaybackAfterInterruption = false;
  bool _resumeReplacedAudioAfterInterruption = false;
  int _transportIntentRevision = 0;
  int? _interruptionIntentRevision;
  int? _interruptionVideoGeneration;
  StreamSubscription<AudioInterruptionEvent>? _interruptionSubscription;
  int _progressGeneration = 0;
  final _decoderPositionClock = Stopwatch()..start();
  ({
    int generation,
    Duration position,
    Duration sampledAt
  })? _latestDecoderPosition;
  ({
    int generation,
    Duration position,
    bool Function()? canExecute
  })? _pendingDecoderSeek;
  int _videoSwitchGeneration = 0;
  late final _playbackNetworkHandoff = PlaybackNetworkHandoff();
  PlaybackNetworkHandoff get playbackNetworkHandoff =>
      PlaybackNetworkMetadataScope.current?.handoff ?? _playbackNetworkHandoff;
  Object get networkPlaybackOccurrence =>
      PlaybackNetworkMetadataScope.current?.occurrence ??
      _videoSwitchGeneration;
  PlaybackNetworkHandoff get decoderPlaybackNetworkHandoff =>
      _playbackNetworkHandoff;
  Object get decoderNetworkPlaybackOccurrence => _videoSwitchGeneration;

  Future<T> _withStagedNetworkObservation<T>(
      bool Function() isCurrent, Future<T> Function() work) async {
    if (PlaybackNetworkMetadataScope.current != null) return work();
    final handoff = PlaybackNetworkHandoff();
    final occurrence = Object();
    handoff.begin(occurrence);
    final scope = PlaybackNetworkMetadataScope(handoff, occurrence, isCurrent);
    try {
      return await scope.run(work);
    } finally {
      scope.retire();
      handoff.dispose();
    }
  }

  Future<T> _withDecoderNetworkObservation<T>(
      bool Function() isCurrent, Future<T> Function() work) {
    if (PlaybackNetworkMetadataScope.current != null) return work();
    final generation = _videoSwitchGeneration;
    return PlaybackNetworkMetadataScope(_playbackNetworkHandoff, generation,
        () => generation == _videoSwitchGeneration && isCurrent()).run(work);
  }

  int _instanceSelectionRevision = 0;
  Object? _browsedInstanceSelection;
  ({
    int generation,
    int decoderGeneration,
    int decoderPositionGeneration,
    int transportRevision,
    String? queueId,
    String? queueTarget,
    bool audio,
    bool? requestedPlaying,
    bool sponsorTimelineAdmitted,
    MediaEvent event,
  })? _pendingInstanceSelection;
  ({
    int generation,
    int positionRevision,
    int decoderGeneration,
    int decoderPositionGeneration,
  })? _retainedInstanceDecoder;
  bool get _ownsRetainedInstanceDecoder {
    final retained = _retainedInstanceDecoder;
    return retained != null &&
        retained.generation == _videoSwitchGeneration &&
        retained.positionRevision == _progressGeneration;
  }

  (int, int, int, int)? _automaticMusicSwitch;
  (int, int, int, int) get _musicSwitchEpoch => (
        _videoSwitchGeneration,
        _transportIntentRevision,
        _musicSelectionRequestRevision,
        NetworkProxy.instance.revision
      );
  final _unavailableMusicOccurrences = <String>{};
  final _musicSkipNotice = ValueNotifier<MusicSkipReason?>(null);
  ValueListenable<MusicSkipReason?> get musicSkipNotice => _musicSkipNotice;

  ({
    PlaybackFailureReason reason,
    int intentRevision
  })? _waitingForUnavailableSong;

  bool get canSkipUnavailablePlaylistOccurrence =>
      _automaticMusicSwitch == _musicSwitchEpoch && _inMusicQueue;

  bool get skipAlternateMusicUpload =>
      settings.state.musicUnavailableSongAction ==
      MusicUnavailableSongAction.skip;
  ({int generation, IdedVideo entry, String title})? _openingSong;
  late final _adjacentMusic = _AdjacentMusicPreparation(this);
  final ValueListenable<MusicPrefetchAdmission> musicPrefetchNetworkPolicy;

  ValueListenable<Map<String, MusicPreparationStatus>>
      get musicQueuePreparationStatuses => _adjacentMusic.rolling.statuses;

  void prepareUpcomingMusic() =>
      unawaited(_adjacentMusic.rolling.refresh(retry: true));
  void retryMusicPreparation(String occurrenceId) =>
      unawaited(_adjacentMusic.rolling.retry(occurrenceId));

  void setMusicOpeningPlaybackReady(bool ready) {
    if (ready && !shouldStartPlayback) {
      _releaseMusicStartupPriority(_mountedStartupBudget?.budget);
    }
    _adjacentMusic.setPlaybackReady(ready);
  }

  Future<bool> Function(IdedVideo)? awaitMusicStandby;
  bool Function(IdedVideo)? isMusicStandbyBuffered;

  bool admitsMusicStandby(IdedVideo source) =>
      source is! Video ||
      !_playlistKeepsPlaybackOnOrigin(playbackQueueId(source));

  bool isRollingMusicStandby(IdedVideo source) =>
      awaitMusicStandby != null &&
      _adjacentMusic._songs[playbackQueueId(source)]?.stage == true;

  String? preparedMusicOpening(Video? video) {
    if (video == null) return null;
    final browse = BrowseMusicOpening.instance.preferredSource(video);
    if (browse != null) return browse;
    final song = _adjacentMusic._songs[playbackQueueId(video)];
    final prepared = song?.source;
    if (prepared is! Video ||
        prepared.videoId != video.videoId ||
        !(identical(prepared, video) ||
            prepared.playbackSourceId != null &&
                identical(prepared.playbackSourceId, video.playbackSourceId)))
      return null;
    final route = prepared.playbackConnection ?? prepared.backendPlayback;
    return route != null && audioPlaybackRouteIsCurrent(route)
        ? song?.preparedOpening
        : null;
  }

  int _sponsorRequestGeneration = 0;
  final _sponsorSkipNotice = ValueNotifier<SponsorSkipNotice?>(null);
  ValueListenable<SponsorSkipNotice?> get sponsorSkipNotice =>
      _sponsorSkipNotice;
  _SponsorInterval? _initialSponsorSkip;
  SponsorSkipNotice? _replayingSponsor;
  Stopwatch? _awaitingSponsorSeek;
  // Automatic skips must not seek back behind an intentional transport action.
  int _sponsorSkipFloorMs = 0;
  ({int fromMs, int confirmedMs, Stopwatch elapsed})? _sponsorRewind;
  int _sponsorTransportRevision = 0;
  bool _sponsorTimelineAdmitted = false;
  final _sponsorMemory = LinkedHashMap<String,
      ({DateTime expires, List<SponsorSegment> segments})>();
  final _sponsorPending = <String, Future<List<SponsorSegment>>>{};
  static final _sponsorVideoId = RegExp(r'^[A-Za-z0-9_-]{11}$');
  ({String? queueId, List<SponsorSegment> segments})? _savedSponsors;
  String? _requestedBackendVideoId;
  bool _backendSwitchPending = false;
  bool _manualSelectionPending = false;
  Future<void>? _currentVideoRetry;
  int? _currentVideoRetryGeneration;
  PlaybackRecoveryBudget _playbackRecoveryBudget = PlaybackRecoveryBudget();
  // Only the pending selection and still-mounted outgoing occurrence can need
  // startup work at the same time. Their decoders may be in different Zones.
  _MusicStartupBinding? _pendingStartupBudget;
  _MusicStartupBinding? _mountedStartupBudget;
  MusicStartupBudget? _prioritizedMusicStartup;

  void _prioritizeMusicStartup(MusicStartupBudget budget, IdedVideo? entry,
      {bool retry = false}) {
    if (_offlineOnlyMusicOpening(entry)) {
      _releaseMusicStartupPriority(_prioritizedMusicStartup);
      _prioritizedMusicStartup = null;
      return;
    }
    if (identical(budget, _prioritizedMusicStartup)) return;
    _prioritizedMusicStartup = budget;
    _adjacentMusic.promotePendingMetadata(entry, budget, retry: retry);
    MusicStartupPriority.begin(this, budget);
    _adjacentMusic.suspendRolling(entry);
  }

  void _releaseMusicStartupPriority(MusicStartupBudget? budget) {
    if (budget == null) return;
    MusicStartupPriority.end(this, budget);
    _adjacentMusic.releasePendingMetadata(budget);
  }

  MusicStartupBudget? musicStartupBudgetFor(IdedVideo? entry) {
    if (entry == null) return null;
    final occurrence = playbackQueueId(entry);
    final mounted = _mountedStartupBudget;
    final saved = mounted != null &&
            mounted.occurrence == occurrence &&
            state.currentQueueId == occurrence
        ? mounted
        : _pendingStartupBudget;
    if (saved == null ||
        saved.occurrence != occurrence ||
        saved.budget.finished ||
        saved.scope != _playbackSessionScope) {
      return null;
    }
    return saved.budget;
  }

  T duringMusicStartup<T>(IdedVideo? entry, T Function() load) {
    if (entry == null) return load();
    final budget = MusicStartupBudget.current ?? musicStartupBudgetFor(entry);
    final trace = playbackQueueId(entry) == state.currentQueueId
        ? musicTraceForCurrentSource
        : null;
    T observed() => trace == null ||
            trace.closed ||
            identical(trace, MusicPlaybackTrace.current)
        ? load()
        : trace.run(load);
    return budget == null ? observed() : budget.run(observed);
  }

  void finishMusicStartupBudget(IdedVideo? entry) {
    if (entry == null) return;
    final mounted = _mountedStartupBudget;
    if (mounted == null ||
        mounted.occurrence != playbackQueueId(entry) ||
        (entry is Video &&
            state.currentlyPlaying != null &&
            !_samePlaybackSource(entry, state.currentlyPlaying!))) {
      return;
    }
    mounted.budget.finish();
    _releaseMusicStartupPriority(mounted.budget);
    _mountedStartupBudget = null;
  }

  T _withMusicStartupBudget<T>(IdedVideo entry, T Function() load,
      {bool resume = false}) {
    if (MusicStartupBudget.speculative || !_isMusicEntry(entry)) return load();
    final budget = MusicStartupBudget.current ??
        (resume ? musicStartupBudgetFor(entry) : null) ??
        MusicStartupBudget();
    _bindMusicStartupBudget(entry, budget);
    return MusicStartupPriority.runSelected(
        budget, () => budget.run(() => _withMusicTrace(entry, load)));
  }

  void _bindMusicStartupBudget(IdedVideo entry, MusicStartupBudget budget) {
    _prioritizeMusicStartup(budget, entry,
        retry: _originatingMusicTap?.retry == true);
    _pendingStartupBudget = (
      occurrence: playbackQueueId(entry),
      scope: _playbackSessionScope,
      budget: budget
    );
  }

  (int, String)? _playbackInstanceFallbackAttempt;
  _PlaybackRefreshRequest? _playbackRefresh;
  Video? _recoveringVideo;
  Duration? _recoveryProgressPosition;
  final Future<void> Function(Duration) _waitForPlaybackRecovery;
  Timer? _backendSuccessTimer;
  final _timers = <String, Timer>{};
  _MusicHandoff? _musicHandoff;
  ({int generation, Set<String> ids})? _failedMusicPreparationsAtEnd;
  bool _musicAdvanceDeferredForFocus = false;
  Timer? _songGap;
  StreamSubscription<SettingsState>? _gapSettings;
  String? _sleepAtEndQueueId;
  DateTime? _sleepDeadline;
  static const _sleepFadeWindow = Duration(minutes: 1);
  static const _sleepFadeInterval = Duration(milliseconds: 200);
  final _sleepTimerGain = ValueNotifier<double>(1);
  ValueListenable<double> get sleepTimerGain => _sleepTimerGain;

  final _desktopVolume = ValueNotifier<double>(1);
  ValueListenable<double> get desktopVolume => _desktopVolume;

  void setDesktopVolume(double volume) {
    if (!volume.isFinite || _isDisposing || isClosed) return;
    _desktopVolume.value = volume.clamp(0.0, 1.0);
    if (state.muted && volume > 0) setMuted(false);
  }

  bool _sleepFadeEnabled = false;
  Timer? _sleepFadeTicker;
  Duration? _sleepTrackFadeInitialRemaining;
  Object? _sleepFadePause;
  Duration? _backendProgressPosition;
  (int, String?, String, bool)? _playbackStatusOwner;
  MediaEvent _lastPlaybackEvent = const MediaEvent(state: MediaState.idle);
  final _currentMusicLyric = ValueNotifier<String?>(null);
  MusicCurrentCue? _musicCurrentCue;
  Duration? _musicLyricDecoderPosition;
  ({
    MusicLyrics lyrics,
    Duration delay,
    (int, String?, String, bool) owner,
    bool Function() mayRead,
    Listenable sourceChanges,
  })? _resolvedMusicLyrics;
  StreamSubscription<AppState>? _musicLyricsSession;

  /// A passive view of the resolved lyric for the active queue occurrence.
  /// Listeners are notified when the displayed text changes.
  ValueListenable<String?> get currentMusicLyric => _currentMusicLyric;

  ({
    MusicLyrics lyrics,
    Duration delay,
    bool Function() mayRead
  })? _localSeekLyrics;
  var _seekLyricPreferences = const MusicLyricsReaderPreferences();
  ({bool Function() mayRead, Future<MusicLyrics> read})? _pendingSeekLyrics;
  int _seekLyricsRevision = 0;

  void publishResolvedMusicLyrics(
    MusicLyrics? lyrics,
    Duration delay, {
    required bool Function() mayRead,
    required Listenable sourceChanges,
  }) {
    if (isClosed || _isDisposing || !mayRead()) return;
    if (lyrics == null ||
        lyrics.kind != MusicLyricsKind.synced ||
        state.hasEditedDownloadTimeline) {
      _clearResolvedMusicLyrics();
      _musicLyricsWidget?.refresh();
      return;
    }
    if (!identical(_resolvedMusicLyrics?.sourceChanges, sourceChanges)) {
      _resolvedMusicLyrics?.sourceChanges.removeListener(_refreshMusicLyric);
      sourceChanges.addListener(_refreshMusicLyric);
    }
    _musicLyricsSession ??=
        settings.appCubit.stream.listen((_) => _refreshMusicLyric());
    _resolvedMusicLyrics = (
      lyrics: lyrics,
      delay: delay,
      owner: _statusOwner(state),
      mayRead: mayRead,
      sourceChanges: sourceChanges,
    );
    _refreshMusicLyric();
  }

  void _clearResolvedMusicLyrics() {
    _seekLyricsRevision++;
    _localSeekLyrics = null;
    _pendingSeekLyrics = null;
    _resolvedMusicLyrics?.sourceChanges.removeListener(_refreshMusicLyric);
    _resolvedMusicLyrics = null;
    unawaited(_musicLyricsSession?.cancel());
    _musicLyricsSession = null;
    _musicCurrentCue = null;
    _musicLyricDecoderPosition = null;
    _currentMusicLyric.value = null;
  }

  void _refreshMusicLyric() {
    _updateMusicLyric(state);
    _musicLyricsWidget?.refresh();
  }

  /// Uses the admitted decoder's clock before the progress UI throttles it.
  void reportMusicLyricPosition(Duration position) {
    if (_resolvedMusicLyrics == null) return;
    _musicLyricDecoderPosition = position;
    final previous = _musicCurrentCue;
    _updateMusicLyric(state);
    if (_musicCurrentCue != previous) _musicLyricsWidget?.refresh();
  }

  void _updateMusicLyric(PlayerState snapshot) {
    final resolved = _resolvedMusicLyrics;
    if (resolved == null) return;
    if (resolved.owner != _statusOwner(snapshot) ||
        _switchingProfile ||
        snapshot.isClosing ||
        snapshot.isHidden ||
        !resolved.mayRead()) {
      _clearResolvedMusicLyrics();
      return;
    }
    final current = currentMusicCueAt(resolved.lyrics,
        _musicLyricDecoderPosition ?? snapshot.position, resolved.delay);
    _musicCurrentCue = current;
    _currentMusicLyric.value = current?.text;
  }

  /// Decoder status survives presentation events such as minimizing the player.
  /// It belongs only to this queue occurrence, source generation and person.
  MediaEvent get _currentPlaybackEvent {
    if (isClosed || _switchingProfile || state.isClosing || !state.hasVideo) {
      return const MediaEvent(state: MediaState.idle);
    }
    if (_backendSwitchPending) {
      return const MediaEvent(state: MediaState.loading);
    }
    if (_playbackStatusOwner == null) return state.mediaEvent;
    return _playbackStatusOwner == _statusOwner(state)
        ? _lastPlaybackEvent
        : const MediaEvent(state: MediaState.idle);
  }

  MediaState get playbackStatus => _currentPlaybackEvent.state;

  PlaybackFailureReason? get playbackFailureReason {
    final event = _currentPlaybackEvent;
    final value = event.value;
    return event.state == MediaState.error
        ? switch (value) {
            PlaybackFailureReason() => value,
            RecordingPlaybackFailure() => value.reason,
            _ => null,
          }
        : null;
  }

  RecordingPlaybackFailure? get recordingPlaybackFailure {
    final event = _currentPlaybackEvent;
    return event.state == MediaState.error
        ? _recordingFailureFor(event.value)
        : null;
  }

  RecordingPlaybackFailure? _recordingFailureFor(Object? value) {
    if (value is RecordingPlaybackFailure) return value;
    if (value != PlaybackFailureReason.separateMediaHost) return null;
    final video = state.currentlyPlaying;
    final route = video?.playbackConnection ?? video?.backendPlayback;
    return route == null
        ? null
        : RecordingPlaybackFailure(
            error: PlaybackFailureReason.separateMediaHost,
            instance: route.server,
            stage: state.isAudio
                ? RecordingFailureStage.audio
                : RecordingFailureStage.video,
            reason: PlaybackFailureReason.separateMediaHost);
  }

  (int, String?, String, bool) _statusOwner(PlayerState snapshot) => (
        _videoSwitchGeneration,
        snapshot.currentQueueId,
        db.profileId,
        snapshot.isAudio
      );

  void _updatePlaybackStatus(Change<PlayerState> change) {
    final next = change.nextState;
    final owner = _statusOwner(next);
    final changedOwner = _playbackStatusOwner != owner;
    if (changedOwner || !next.hasVideo || next.isClosing || _switchingProfile) {
      _lastPlaybackEvent = const MediaEvent(state: MediaState.idle);
      _playbackStatusOwner = owner;
    }
    final event = next.mediaEvent;
    if (next.hasVideo &&
        !next.isClosing &&
        !_switchingProfile &&
        (event != change.currentState.mediaEvent ||
            changedOwner &&
                (change.currentState.currentQueueId == null ||
                    event.state == MediaState.loading))) {
      if (event.reportsPlaybackStatus) {
        _lastPlaybackEvent = event;
      } else if (event.type == MediaEventType.progress &&
          _lastPlaybackEvent.state != MediaState.error &&
          _lastPlaybackEvent.state != MediaState.completed) {
        _lastPlaybackEvent = const MediaEvent(state: MediaState.playing);
      }
    }
  }

  /// The current user's play/pause intent also applies to a replacement source.
  bool get requestedPlaying => _requestedPlaying ?? state.isPlaying;

  /// New sources start by default once playback is allowed to begin.
  bool get intendsPlayback => _requestedPlaying != false;

  bool get playbackInterrupted =>
      _playbackInterrupted &&
      (!state.isAudio || _audioInterruptionType != AudioInterruptionType.duck);

  bool get _interruptionOwnsTransportIntent =>
      _playbackInterrupted &&
      _interruptionIntentRevision == _transportIntentRevision &&
      _interruptionVideoGeneration == _videoSwitchGeneration;

  bool get shouldStartPlayback =>
      intendsPlayback &&
      !playbackInterrupted &&
      (state.isAudio || !_videoFocusActivationRequired);

  void attachMediaHandler(MediaHandler handler) {
    _mediaSessionHandler = handler;
    _mediaQueueModes ??= settings.stream
        .map((value) => (
              value.playerShuffleMode,
              value.playerRepeatMode,
              value.musicQueueLocked
            ))
        .distinct()
        .listen((_) => _publishMediaQueueModes(state));
    if (handler.controller == this &&
        !kIsWeb &&
        defaultTargetPlatform == TargetPlatform.android) {
      _carQueueLockSubscription ??= settings.stream
          .map((state) => state.musicQueueLocked)
          .distinct()
          .listen((_) => _mediaSessionHandler?.refreshCarQueueBrowseActions());
    }
    _podcasts?.publishMediaSession();
  }

  bool _controlsMediaQueue(PlayerState snapshot) =>
      !isTv &&
      !isClosed &&
      !_isDisposing &&
      !_switchingProfile &&
      !snapshot.isClosing &&
      snapshot.hasVideo &&
      _sessionOwner == this &&
      activePodcast == null;

  bool _offersMediaShuffle(PlayerState snapshot) =>
      snapshot.hasQueue &&
      !(snapshot.isAudio &&
          _isMusicEntry(
              snapshot.currentlyPlaying ?? snapshot.offlineCurrentlyPlaying) &&
          settings.state.musicQueueLocked);

  AudioServiceShuffleMode _mediaShuffleMode(PlayerState snapshot) =>
      (snapshot.musicQueueShuffled ?? settings.state.playerShuffleMode)
          ? AudioServiceShuffleMode.all
          : AudioServiceShuffleMode.none;

  void _publishMediaQueueModes(PlayerState snapshot) {
    final handler = _mediaSessionHandler;
    if (handler == null || !_controlsMediaQueue(snapshot)) return;
    final published = handler.playbackState.value;
    final repeat = _queueRepeatMode.mediaMode;
    final shuffle = _mediaShuffleMode(snapshot);
    final actions = {...published.systemActions}
      ..remove(MediaAction.setShuffleMode)
      ..remove(MediaAction.setRepeatMode);
    if (_offersMediaShuffle(snapshot)) actions.add(MediaAction.setShuffleMode);
    if (!hasMusicRequestSuccessor) actions.add(MediaAction.setRepeatMode);
    if (published.repeatMode == repeat &&
        published.shuffleMode == shuffle &&
        setEquals(published.systemActions, actions)) return;
    handler.playbackState.add(published.copyWith(
        repeatMode: repeat,
        shuffleMode: shuffle,
        systemActions: actions,
        updatePosition: published.position));
  }

  static PlayerCubit? mediaQueueOwner(MediaHandler handler) {
    final owner = _sessionOwner;
    return owner != null &&
            owner._mediaSessionHandler == handler &&
            owner._controlsMediaQueue(owner.state)
        ? owner
        : null;
  }

  Future<void> setMediaRepeatMode(AudioServiceRepeatMode mode) async {
    if (!_controlsMediaQueue(state) || hasMusicRequestSuccessor) return;
    final repeat = PlayerRepeat.values
        .where((value) => value.mediaMode == mode)
        .firstOrNull;
    if (repeat != null) await settings.setRepeatMode(repeat);
  }

  Future<void> setMediaShuffleMode(AudioServiceShuffleMode mode) {
    if (!_controlsMediaQueue(state) ||
        !_offersMediaShuffle(state) ||
        mode == AudioServiceShuffleMode.group) return Future.value();
    final handler = _mediaSessionHandler;
    return _changeQueueShuffle(
        () => _controlsMediaQueue(state) && handler == _mediaSessionHandler,
        enabled: mode == AudioServiceShuffleMode.all);
  }

  Future<void> toggleQueueShuffle() {
    final session = settings.appCubit.state.sessionRevision;
    final occurrence = playbackOccurrenceRevision;
    return _changeQueueShuffle(() =>
        !_sessionTransitionPending &&
        !state.isHidden &&
        _profileDatabase.profileId == db.profileId &&
        occurrence == playbackOccurrenceRevision &&
        session == settings.appCubit.state.sessionRevision);
  }

  // Resolve taps in order with explicit Android commands. A saved video
  // queue reads its shuffle mode from Settings only after the write commits.
  Future<void> _changeQueueShuffle(bool Function() ownsQueue, {bool? enabled}) {
    final generation = _playlistGeneration;
    bool current() =>
        !isClosed &&
        !_isDisposing &&
        !_switchingProfile &&
        !settings.isClosed &&
        !state.isClosing &&
        generation == _playlistGeneration &&
        _offersMediaShuffle(state) &&
        ownsQueue();
    final write = _mediaShuffleWrite.then((_) async {
      if (!current() || musicQueueShuffled == enabled) return;
      final next = enabled ?? !musicQueueShuffled;
      if (_inMusicQueue) {
        await toggleMusicQueueShuffle(expectedShuffled: !next);
      } else {
        await settings.setShuffle(next);
        if (current()) generatePlayQueue();
      }
    });
    _mediaShuffleWrite = write.catchError((Object _) {});
    return write;
  }

  void addBeforeProfileSwitch(AsyncCallback callback) =>
      _beforeProfileSwitch.add(callback);

  void removeBeforeProfileSwitch(AsyncCallback callback) =>
      _beforeProfileSwitch.remove(callback);

  /// Changes before a new video's metadata is awaited, invalidating the old
  /// decoder's pending backend recovery as well as its native callbacks.
  int get backendPlaybackGeneration => _ownsRetainedInstanceDecoder
      ? _retainedInstanceDecoder!.decoderGeneration
      : _videoSwitchGeneration;

  /// Also changes on a mode switch, even when the queue occurrence stays.
  int get playbackPositionGeneration => _ownsRetainedInstanceDecoder
      ? _retainedInstanceDecoder!.decoderPositionGeneration
      : _progressGeneration;
  bool _isDisposing = false;
  bool _playerDragActive = false;
  bool _requestedPortraitFullscreen = false;
  StreamSubscription<void>? _becomingNoisySubscription;
  StreamSubscription<MusicBluetoothOutputEvent>? _bluetoothOutputSubscription;
  StreamSubscription<bool>? _bluetoothSettingsSubscription;
  _BluetoothRoute? _selectedBluetoothOutput;
  _BluetoothReconnectPause? _bluetoothReconnectPause;
  StreamSubscription<double>? _mediaVolumeSubscription;
  double? _lastMediaVolume;
  _VolumePauseOwner? _mediaVolumePause;
  StreamSubscription<bool>? _wiredHeadsetSettingsSubscription;
  StreamSubscription<int>? _wiredHeadsetInsertionSubscription;
  StreamSubscription<int>? _wiredHeadsetRemovalSubscription;
  _WiredHeadsetResume? _wiredHeadsetResume;
  ({
    _WiredHeadsetResume stamp,
    Stopwatch age,
    bool isRemoval
  })? _pendingWiredDisconnect;
  // Android can broadcast becoming-noisy one second before it removes
  // an output. Allow for delivery on separate channels in either order.
  static const _wiredDisconnectWindow = Duration(seconds: 2);
  final bool _resumeOnReady;
  final Server? _initialPlaybackInstance;
  late final Future<void> _playerReady;
  static const _pipChannel = MethodChannel('videre/pip');
  SimplePip? _pip;
  int _windowRevision = 0;
  Size? _boundsAtPipExit;
  MusicHomeWidget? _musicHomeWidget;
  MusicLibraryService? _musicPlaybackLibrary;
  MusicLyricsWidget? _musicLyricsWidget;
  void Function(IdedVideo entry, bool Function() isCurrent)?
      saveMusicHomeWidgetSong;

  PlayerCubit(super.initialState, this.settings,
      {bool resume = false,
      bool ownAudioDecoder = false,
      ValueListenable<MusicPrefetchAdmission>? musicPrefetchNetworkPolicy,
      PlaylistReference? playlistReference,
      PlaylistReference? initialRecommendationSource,
      PlaylistLoadSession? playlistLoader,
      MusicMixContinuation? continueMix,
      List<LocalMusicTrack>? initialLocalMusic,
      List<OnDeviceMusicEntry>? initialOnDeviceMusic,
      bool Function()? initialOnDeviceMusicIsCurrent,
      bool retainInitialOnDeviceQueueOrder = false,
      int startIndex = 0,
      bool? playlistAudio,
      bool playlistShuffleOnce = false,
      bool skipUnavailableOnStart = true,
      String? initialQueueTitle,
      MusicCardOrigin? initialMusicCardOrigin,
      ({
        String title,
        int? startIndex,
        bool Function() isCurrent,
        List<PlaylistReference?>? recommendationSources,
      })? initialMusicCollection,
      Future<bool?> Function(PlayerCubit)? initialMusicMix,
      Future<void> Function(PlayerCubit)? initialMusicResult,
      bool fromMusic = false,
      bool initialSongTap = false,
      bool initialCollectionDetail = false,
      Server? initialPlaybackInstance,
      Future<void> Function(Duration)? playbackRecoveryDelay,
      Future<bool> Function()? videoFocusActivation,
      int Function()? learningTimeMicroseconds})
      : _resumeOnReady = resume,
        _initialPlaybackInstance = initialPlaybackInstance,
        musicPrefetchNetworkPolicy =
            musicPrefetchNetworkPolicy ?? MusicPrefetchNetworkPolicy.instance,
        _initialLocalMusic = initialLocalMusic,
        _initialOnDeviceMusic = initialOnDeviceMusic,
        _initialOnDeviceMusicIsCurrent = initialOnDeviceMusicIsCurrent,
        _retainInitialOnDeviceQueueOrder = retainInitialOnDeviceQueueOrder,
        _learningTimeMicroseconds = learningTimeMicroseconds,
        _activateVideoFocus = videoFocusActivation,
        _waitForPlaybackRecovery =
            playbackRecoveryDelay ?? Future<void>.delayed,
        _initialPlaylistReference = playlistReference,
        _initialRecommendationSource = initialRecommendationSource,
        _initialPlaylistLoader = playlistLoader,
        _initialMixContinuation = continueMix,
        _initialPlaylistIndex = startIndex,
        _initialQueueTitle = initialQueueTitle,
        _initialMusicCardOrigin = initialMusicCardOrigin,
        _initialMusicCollection = initialMusicCollection,
        _initialMusicMix = initialMusicMix,
        _initialMusicResult = initialMusicResult,
        _initialFromMusic = fromMusic,
        _initialPlaylistShuffleOnce = playlistShuffleOnce,
        _skipUnavailableOnStart = skipUnavailableOnStart,
        _initialSongTap = initialSongTap,
        _initialCollectionDetail = initialCollectionDetail,
        _initialPlaylistAudio = playlistAudio {
    _profileDatabase = db.forProfile(db.profileId);
    _playbackNetworkHandoff.begin(_videoSwitchGeneration);
    var sponsorBlockEnabled = settings.state.useSponsorBlock;
    _sponsorBlockSubscription = settings.stream.listen((updated) {
      if (_isDisposing || updated.useSponsorBlock == sponsorBlockEnabled) {
        return;
      }
      sponsorBlockEnabled = updated.useSponsorBlock;
      if (!sponsorBlockEnabled) invalidateSponsorReplay();
      if (_sponsorTimelineAdmitted) unawaited(setSponsorBlock());
    });
    _initializeNamedMusicQueues();
    _runtimePlayers.add(this);
    LocalMusicLibrary.instance.addListener(_localLibraryChanged);
    // Metadata can be pending before any decoder mounts and registers its own
    // native teardown. The parent must invalidate that pending work as well.
    NetworkProxy.instance.addBeforeApply(_proxyChanging);
    if (!kIsWeb && defaultTargetPlatform == TargetPlatform.android && !isTv) {
      _pip = SimplePip(
        onPipEntered: () => _setPip(true),
        onPipExited: () => _setPip(false),
      );
      unawaited(_updateAutoPip(state));
      final musicHomeWidget = MusicHomeWidget(
        readPlayback: _musicHomeWidgetPlayback,
        resolveArtwork: _resolveMusicHomeWidgetArtwork,
        onAction: _handleMusicHomeWidgetAction,
        readShuffle: () => (
          enabled: canToggleMusicQueueShuffle,
          selected: musicQueueShuffled,
          generation: _playlistGeneration,
          selectionRevision: _musicSelectionRequestRevision,
          sessionRevision: settings.appCubit.state.sessionRevision,
        ),
        updates: [stream, settings.stream, settings.appCubit.stream],
      );
      _musicHomeWidget = musicHomeWidget;
      playlistLoadingRevision.addListener(musicHomeWidget.refresh);
      _bindMusicPlaybackLibrary();
      _musicLyricsWidget = MusicLyricsWidget(
        readPlayback: _musicLyricsWidgetPlayback,
        seek: _seekFromLyricsWidget,
        updates: [stream, settings.appCubit.stream],
      );
    }
    if (ownAudioDecoder) _runtimeAudio = RuntimeAudioPlayer(this);
    _playerReady = onReady();
  }

  Future<void> _proxyChanging() async {
    if (isClosed) return;
    _closePodcastVideo?.call();
    _activeHistoryWrite?.cancel();
    _cancelMusicSelection();
    _adjacentMusic.reset(clearCooldown: true);
    _clearSponsorPreparation();
    await Future.wait([_finishLearning(), _finishMusicListening()]);
    final podcast = activePodcast;
    if (podcast != null) await podcast.stop();
    if (state.isHidden && !state.hasVideo) {
      // A restored queue is dormant, not active playback. Invalidate pending
      // intents without clearing it or starting a closing animation.
      _progressGeneration++;
      _videoSwitchGeneration++;
      return;
    }
    hide();
  }

  static bool _remembersMusicQueue(IDbClient database) =>
      database.getSettings(musicRememberQueueAfterRestartSettingName)?.value !=
      'false';

  bool get _rememberMusicQueue => _remembersMusicQueue(_profileDatabase);

  static bool _isMusicSession(PlaybackSession session, IDbClient database,
      {DownloadedVideo? currentDownload}) {
    if (!session.audio) return false;
    if (currentDownload?.musicMetadata != null ||
        session.currentDeviceId != null ||
        session.namedQueueId != null ||
        session.androidResumption != null ||
        session.musicHistoryPlaylist ||
        session.musicHistoryEntries?.contains(session.currentId) == true ||
        session.offlineFingerprints.containsKey(session.currentId) ||
        session.videos.any((video) =>
            playbackQueueId(video) == session.currentId &&
            video.musicMetadata != null)) {
      return true;
    }
    final downloadId = session.currentSavedDownloadId;
    return downloadId != null &&
        database.getDownloadByVideoId(downloadId)?.musicMetadata != null;
  }

  PlaybackSession? get savedSession {
    final saved = PlaybackSession.decode(
        _profileDatabase.getSettings(playbackSessionSetting)?.value);
    if (saved == null ||
        (!_rememberMusicQueue && _isMusicSession(saved, _profileDatabase))) {
      return null;
    }
    return _admittedPlaybackSession(saved);
  }

  PlaybackSession? _admittedPlaybackSession(PlaybackSession saved) {
    for (final video in saved.videos) {
      final cached = CachedMusicPlayback.of(video);
      if (cached == null) continue;
      final binding = cached.account ?? video.watchSource;
      final server = binding == null
          ? settings.appCubit.state.server
          : binding.resolve(_profileDatabase);
      if (server == null || cached.owner != cachedMusicOwner(server)) {
        return null;
      }
    }
    return saved;
  }

  bool _deviceRepairPending(String id) {
    final library = LocalMusicLibrary.instance;
    return library.enabled &&
        !library.unavailable &&
        isLocalMusicPlaybackId(id) &&
        (library.repairCatalogUnavailable ||
            library.missingTrackById(localMusicTrackId(id)) != null);
  }

  void _checkDevicePlaylistQueue() {
    final id = state.currentQueueId;
    final current = state.currentlyPlaying ??
        (id == null ? null : _queueEntry(id)) ??
        openingMusicEntry;
    if (current is Video &&
        _deviceRepairPending(current.videoId) &&
        localMusicTrackForPlayback(current.videoId) == null) {
      _hide(preserveQueue: true);
      _sessionTransitionPending = true;
      _stopLocalDecoder();
      emit(state.copyWith(
          currentlyPlaying: null,
          offlineCurrentlyPlaying: null,
          isPlaying: false));
      return;
    }
    final removed = {
      for (final entry in state.videos)
        if (isLocalMusicPlaybackId(entry.videoId) &&
            localMusicTrackForPlayback(entry.videoId) == null &&
            !_deviceRepairPending(entry.videoId))
          playbackQueueId(entry),
    };
    if (removed.isEmpty) return;
    final remaining = state.copyWith(
      videos: state.videos
          .where((entry) => !removed.contains(playbackQueueId(entry)))
          .toList(),
      playedVideos:
          state.playedVideos.where((id) => !removed.contains(id)).toList(),
      playQueue:
          ListQueue.of(state.playQueue.where((id) => !removed.contains(id))),
    );
    final opening = openingMusicEntry;
    if (removed.contains(state.currentQueueId) ||
        (opening != null && removed.contains(playbackQueueId(opening)))) {
      if (removed.contains(id) && _checkpointMusicAfterDeviceLoss(remaining)) {
        return;
      }
      _sessionTransitionPending = true;
      hide();
      for (final stop in List.of(_beforeProfileSwitch)) {
        unawaited(stop());
      }
      final handler = _mediaSessionHandler;
      if (handler != null && _sessionOwner == this) {
        unawaited(handler.clearSession());
      }
      final database = _profileDatabase;
      unawaited(_queueSessionWrite(() async {
        final saved = PlaybackSession.decode(
            database.getSettings(playbackSessionSetting)?.value);
        if (removed.contains(saved?.currentId)) {
          await database.saveSetting(SettingsValue(playbackSessionSetting, ''));
        }
      }).catchError((Object error) {
        log.warning(
            'Could not clear the unavailable device playlist session', error);
      }));
      emit(state.copyWith(
          videos: [],
          currentlyPlaying: null,
          offlineCurrentlyPlaying: null,
          playedVideos: [],
          playQueue: ListQueue<String>()));
      return;
    }
    emit(remaining);
    unawaited(_saveSession(state));
  }

  bool _checkpointMusicAfterDeviceLoss(PlayerState remaining) {
    if (!_inMusicQueue ||
        _sessionTransitionPending ||
        _playlistEntries.containsKey(state.currentQueueId)) {
      return false;
    }
    final remainingById = {
      for (final video in remaining.videos) playbackQueueId(video): video,
    };
    final replacement = [...remaining.playQueue, ...remainingById.keys]
        .map((id) => remainingById[id])
        .nonNulls
        .where((entry) =>
            _isMusicEntry(entry) &&
            !isLocalMusicPlaybackId(entry.videoId) &&
            _canOpenQueueId(playbackQueueId(entry), remaining))
        .firstOrNull;
    if (replacement == null) return false;
    final id = playbackQueueId(replacement);
    final played =
        remaining.playedVideos.where((entry) => entry != id).toList();
    final upcoming = ListQueue.of(remaining.playQueue)..remove(id);
    // A revoked reader must stop immediately. An explicit Resume can start the
    // next authorized song at zero, without reusing the lost song's playhead.
    unawaited(_saveSession(remaining.copyWith(
      currentlyPlaying: replacement,
      offlineCurrentlyPlaying: null,
      position: Duration.zero,
      playedVideos: played,
      playQueue: upcoming,
    )));
    _sessionTransitionPending = true;
    _hide(preserveQueue: true);
    _stopLocalDecoder();
    emit(state.copyWith(
      videos: remaining.videos,
      currentlyPlaying: null,
      offlineCurrentlyPlaying: null,
      position: Duration.zero,
      playedVideos: played,
      playQueue: upcoming,
    ));
    return true;
  }

  ValueListenable<int> get namedMusicQueuesRevision =>
      _namedMusicQueuesRevision;

  List<NamedMusicQueue> get namedMusicQueues =>
      _readNamedMusicQueues(_profileDatabase);

  String? get activeNamedMusicQueueId => _activeNamedMusicQueueId;

  bool get _canEditNamedMusicQueues =>
      !isClosed &&
      !_isDisposing &&
      !_switchingProfile &&
      _profileDatabase.profileId == db.profileId;

  bool get canSaveNamedMusicQueue =>
      _canEditNamedMusicQueues &&
      !state.isHidden &&
      !state.isClosing &&
      !_sessionTransitionPending &&
      _inMusicQueue &&
      state.currentQueueId != null;

  List<NamedMusicQueue> _readNamedMusicQueues(IDbClient database) {
    final value = database.getSettings(namedMusicQueuesSetting)?.value;
    if (!identical(database, _profileDatabase)) {
      return NamedMusicQueue.decodeAll(value);
    }
    if (value != _namedMusicQueuesValue) {
      _namedMusicQueuesValue = value;
      _namedMusicQueues = NamedMusicQueue.decodeAll(value);
    }
    return _namedMusicQueues;
  }

  void _notifyNamedMusicQueues(IDbClient database) {
    if (!_isDisposing && !isClosed && identical(_profileDatabase, database)) {
      _namedMusicQueuesRevision.value++;
    }
  }

  void _setActiveNamedMusicQueue(String? id) {
    if (_activeNamedMusicQueueId == id) return;
    _activeNamedMusicQueueId = id;
    _notifyNamedMusicQueues(_profileDatabase);
  }

  Future<void> _writeNamedMusicQueues(
      IDbClient database, Iterable<NamedMusicQueue> queues) async {
    await database.saveSetting(SettingsValue(
        namedMusicQueuesSetting, NamedMusicQueue.encodeAll(queues)));
    _notifyNamedMusicQueues(database);
  }

  static Future<T> _queueSessionWrite<T>(Future<T> Function() write) =>
      PlaybackSessionPersistence.enqueue(write);

  static Future<void> saveMusicQueueRestartPreference(
      IDbClient database, SettingsValue preference) async {
    final enabled = preference.value != 'false';
    final persistence = database.playbackSessionPersistence;
    await _queueSessionWrite(() async {
      final wasEnabled = _remembersMusicQueue(database);
      final raw = database.getSettings(playbackSessionSetting)?.value;
      final saved = PlaybackSession.decode(raw);
      final forget = !enabled || !wasEnabled;
      final expired =
          forget && saved != null && _isMusicSession(saved, database)
              ? saved
              : null;
      String? updatedSession;
      if (expired != null) {
        updatedSession = '';
      } else if (forget && saved != null) {
        updatedSession = _MusicRequests.removeFromSession(raw!);
      }
      final held = persistence.heldMusic;
      final pausedValue = held?.value ??
          database.getSettings(suspendedMusicSessionSetting)?.value;
      // Keep the pause until the app closes when restart recovery is off.
      await database.saveSettings([
        preference,
        if (!enabled || held != null)
          SettingsValue(
              suspendedMusicSessionSetting, enabled ? pausedValue ?? '' : ''),
        if (updatedSession != null)
          SettingsValue(playbackSessionSetting, updatedSession),
      ]);
      if (identical(persistence.heldMusic, held)) {
        if (enabled) {
          persistence.heldMusic = null;
        } else if (pausedValue?.isNotEmpty == true) {
          persistence.heldMusic = (write: Object(), value: pausedValue!);
        }
      }
      PlaybackSessionPersistence.revision.value++;
      if (!enabled) {
        for (final player in _runtimePlayers) {
          if (player._profileDatabase.profileId == database.profileId &&
              !player.state.hasVideo) {
            player.cancelPendingAndroidMusicResumption();
            if (expired != null) {
              player._discardDormantMusicQueue(expired.currentId);
            }
          }
        }
      }
    });
    final owner = _sessionOwner;
    if (enabled &&
        owner != null &&
        owner._profileDatabase.profileId == database.profileId &&
        !owner.state.isHidden &&
        owner._inMusicQueue) {
      await owner._saveSession(owner.state);
    }
  }

  void _discardDormantMusicQueue(String occurrence) {
    if (isClosed ||
        _isDisposing ||
        _switchingProfile ||
        !state.isHidden ||
        !state.isAudio ||
        ![...state.videos, ...state.offlineVideos]
            .any((entry) => playbackQueueId(entry) == occurrence)) {
      return;
    }
    _setActiveNamedMusicQueue(null);
    _queuedDeviceSelectionId = null;
    _musicHistoryEntries.clear();
    _musicHistoryPlaylist = false;
    _musicRecommendationSources.clear();
    _bindPlaylist(null, []);
    emit(state.copyWith(
      videos: [],
      offlineVideos: [],
      playedVideos: [],
      playQueue: ListQueue<String>(),
      startAt: null,
      position: Duration.zero,
    ));
  }

  void _initializeNamedMusicQueues() {
    final database = _profileDatabase;
    if (database.getSettings(namedMusicQueuesSetting) != null) return;
    final legacy = savedSession;
    final currentVideo = legacy?.videos
        .where((video) => playbackQueueId(video) == legacy.currentId)
        .firstOrNull;
    final sourceId = legacy?.currentSavedDownloadId;
    final isMusic = legacy != null &&
        legacy.audio &&
        (currentVideo?.musicMetadata != null ||
            legacy.musicHistoryEntries?.contains(legacy.currentId) == true ||
            isLocalMusicPlaybackId(legacy.currentId) ||
            (sourceId != null &&
                readyMusicDownload(database, sourceId) != null));
    unawaited(_queueSessionWrite(() async {
      if (database.getSettings(namedMusicQueuesSetting) != null) return;
      await _writeNamedMusicQueues(database, [
        if (isMusic)
          NamedMusicQueue(const Uuid().v4(), legacy.queueTitle ?? '', legacy),
      ]);
    }).catchError((Object _) {}));
  }

  Future<NamedMusicQueue?> saveNamedMusicQueue(String name) async {
    final title = normalizedQueueTitle(name);
    if (title == null || !canSaveNamedMusicQueue) return null;
    final database = _profileDatabase;
    final generation = _videoSwitchGeneration;
    final id = const Uuid().v4();
    final snapshot = _makeSessionSnapshot(state, namedQueueId: id);
    if (snapshot == null) return null;
    final queue = NamedMusicQueue(id, title, snapshot);
    await _queueSessionWrite(() => _writeNamedMusicQueues(database, [
          ..._readNamedMusicQueues(database),
          queue,
        ]));
    if (_canEditNamedMusicQueues &&
        identical(database, _profileDatabase) &&
        generation == _videoSwitchGeneration &&
        canSaveNamedMusicQueue) {
      _setActiveNamedMusicQueue(id);
      await _saveSession(state);
    }
    return queue;
  }

  Future<bool> renameNamedMusicQueue(String id, String name) async {
    final title = normalizedQueueTitle(name);
    if (title == null || !_canEditNamedMusicQueues) return false;
    final database = _profileDatabase;
    return _queueSessionWrite(() async {
      final queues = _readNamedMusicQueues(database);
      if (queues.every((queue) => queue.id != id)) return false;
      await _writeNamedMusicQueues(database, [
        for (final queue in queues)
          queue.id == id ? NamedMusicQueue(id, title, queue.snapshot) : queue,
      ]);
      return true;
    });
  }

  Future<bool> deleteNamedMusicQueue(String id) async {
    if (!_canEditNamedMusicQueues) return false;
    final database = _profileDatabase;
    return _queueSessionWrite(() async {
      final queues = _readNamedMusicQueues(database);
      if (queues.every((queue) => queue.id != id)) return false;
      await _writeNamedMusicQueues(
          database, queues.where((queue) => queue.id != id));
      if (identical(database, _profileDatabase) &&
          _activeNamedMusicQueueId == id) {
        _setActiveNamedMusicQueue(null);
      }
      return true;
    });
  }

  void _localLibraryChanged() {
    if (isClosed || _isDisposing || _switchingProfile || state.isClosing) {
      return;
    }
    final library = LocalMusicLibrary.instance;
    if (state.videos.any((entry) => isLocalMusicPlaybackId(entry.videoId))) {
      if (!library.scanning || library.unavailable) _checkDevicePlaylistQueue();
      return;
    }
    final entries = state.offlineVideos;
    if (!entries.any((entry) =>
        isLocalMusicPlaybackId(entry.videoId) &&
        !isOpenedAudioPlaybackId(entry.videoId))) {
      return;
    }
    final authorized =
        library.acceptsSessionSelection(_queuedDeviceSelectionId);
    if (authorized && library.scanning) return;
    bool pending(String id) => authorized && _deviceRepairPending(id);

    final removed = entries
        .where((entry) =>
            isLocalMusicPlaybackId(entry.videoId) &&
            !isOpenedAudioPlaybackId(entry.videoId) &&
            (!authorized ||
                (localMusicTrackForPlayback(entry.videoId) == null &&
                    !pending(entry.videoId))))
        .map((entry) => entry.videoId)
        .toSet();
    if (removed.isNotEmpty &&
        (removed.length == entries.length ||
            removed.contains(state.currentQueueId) ||
            (_backendSwitchPending &&
                removed.contains(openingMusicEntry?.videoId)))) {
      // Synchronously invalidate pending opens, then stop any native reader.
      // A forgotten folder must not become the resumable session again.
      _sessionTransitionPending = true;
      hide();
      _stopLocalDecoder();
      emit(state.copyWith(
          offlineVideos: [],
          offlineCurrentlyPlaying: null,
          playedVideos: [],
          playQueue: ListQueue<String>()));
      final database = _profileDatabase;
      unawaited(_queueSessionWrite(() async {
        final saved = PlaybackSession.decode(
            database.getSettings(playbackSessionSetting)?.value);
        if (removed.contains(saved?.currentId)) {
          await database.saveSetting(SettingsValue(playbackSessionSetting, ''));
        }
      }).catchError((Object error) {
        log.warning(
            'Could not clear the unavailable local Music session', error);
      }));
      return;
    }
    DownloadedVideo refresh(DownloadedVideo entry) {
      final track = localMusicTrackForPlayback(entry.videoId);
      if (track == null) {
        return pending(entry.videoId)
            ? entry.copyWith(storageUri: null)
            : entry;
      }
      final updated = localMusicPlaybackEntry(track, entry.profileId,
          occurrenceId: entry.videoId);
      return updated.lengthSeconds == 0 && entry.lengthSeconds != 0
          ? updated.copyWith(lengthSeconds: entry.lengthSeconds)
          : updated;
    }

    final refreshed = [
      for (final entry in entries)
        if (!removed.contains(entry.videoId)) refresh(entry),
    ];
    final current = state.offlineCurrentlyPlaying;
    final updated = current == null ? null : refresh(current);
    if (current != null &&
        pending(current.videoId) &&
        updated?.storageUri == null) {
      // Save the playhead and the full queue before dropping the reader.
      emit(state.copyWith(
        offlineVideos: refreshed,
        playedVideos:
            state.playedVideos.where((id) => !removed.contains(id)).toList(),
        playQueue:
            ListQueue.of(state.playQueue.where((id) => !removed.contains(id))),
      ));
      _hide(preserveQueue: true);
      _sessionTransitionPending = true;
      _stopLocalDecoder();
      emit(state.copyWith(offlineCurrentlyPlaying: null, isPlaying: false));
      return;
    }
    if (!listEquals(refreshed, entries) || updated != current) {
      // Publish better labels and newly authorized URIs. The mounted decoder
      // keeps its open descriptor. The next open resolves the current URI.
      emit(state.copyWith(
        offlineVideos: refreshed,
        offlineCurrentlyPlaying: updated,
        playedVideos: removed.isEmpty
            ? state.playedVideos
            : state.playedVideos.where((id) => !removed.contains(id)).toList(),
        playQueue: removed.isEmpty
            ? state.playQueue
            : ListQueue.of(
                state.playQueue.where((id) => !removed.contains(id))),
      ));
    }
    _musicHomeWidget?.refresh();
    final handler = _mediaSessionHandler;
    final item = handler?.mediaItem.value;
    if (handler != null &&
        item != null &&
        _sessionOwner == this &&
        updated != null &&
        item.id == updated.videoId) {
      final track = localMusicTrackForPlayback(updated.videoId);
      if (track != null) {
        final refreshedItem = _localMediaItem(updated, track);
        // MediaItem equality only compares IDs.
        if (refreshedItem.title != item.title ||
            refreshedItem.artist != item.artist ||
            refreshedItem.album != item.album ||
            refreshedItem.duration != item.duration ||
            refreshedItem.artUri != item.artUri) {
          handler.mediaItem.add(refreshedItem);
        }
      }
    }
  }

  void _stopLocalDecoder() {
    for (final stop in List.of(_beforeProfileSwitch)) {
      unawaited(stop());
    }
    final handler = _mediaSessionHandler;
    if (handler != null && _sessionOwner == this) {
      unawaited(handler.clearSession());
    }
  }

  void _bindPlaylist(PlaylistReference? reference, List<Video> entries,
      {PlaylistLoadSession? loader,
      Iterable<Video>? sourceEntries,
      bool membershipKnown = true,
      bool complete = true,
      String? queueTitle,
      String? passageQueueId,
      MusicCardOrigin? cardOrigin,
      bool retainSleepFade = false}) {
    if (!_isDisposing && !retainSleepFade) _retireSleepFade();
    _mediaSessionHandler?.clearCarQueue();
    _musicMixSteering = MusicMixSteering.balanced;
    _musicMixFamiliarity = MusicMixFamiliarity.balanced;
    _musicMixGenerated.clear();
    _musicMixRemoved.clear();
    _unavailableMusicOccurrences.clear();
    _clearMusicSkipNotice();
    _failedMusicPreparationsAtEnd = null;
    _waitingForUnavailableSong = null;
    _automaticMusicSwitch = null;
    _adjacentMusic.reset();
    // A new request can reuse the loader currently owned only by this player.
    // Retain it before releasing the previous request's ownership.
    loader?.retain();
    _releasePlaylistLoader();
    final generation = _playlistGeneration;
    _playlistLoader = loader;
    _playlistSourceComplete = complete;
    _playlistReference = reference;
    _passageQueueId = passageQueueId ?? const Uuid().v4();
    _playlistMembershipKnown = reference != null && membershipKnown;
    _musicQueueTitle = normalizedQueueTitle(queueTitle);
    _musicCardOrigin = cardOrigin;
    _playlistCheckpointSignature = null;
    _playlistEntries
      ..clear()
      ..addEntries((sourceEntries ?? entries)
          .where((video) => video.explicitMusicDownload == null)
          .map((video) => MapEntry(playbackQueueId(video), video)));
    if (reference != null && loader != null) {
      var restricted = loader.isSourceRestricted;
      _playlistLoadSubscription = loader.changes.listen((snapshot) {
        if (isClosed || generation != _playlistGeneration) return;
        if (!restricted && loader.isSourceRestricted) {
          restricted = true;
          _adjacentMusic.reset();
          _adjacentMusic.schedule();
        }
        appendPlaylistVideos(snapshot.playlist.videos,
            reference: reference, generation: generation);
        if (snapshot.complete) unawaited(_saveSession(state));
        _onQueuePageChanged(complete: snapshot.complete, error: snapshot.error);
      });
    }
    if (!_isDisposing) playlistLoadingRevision.value++;
  }

  void _wakePlaylistWait(PlayerState snapshot, bool Function() isCurrent) {
    bool waiting() => _waitingForPlaylist || _waitingForUnavailableSong != null;
    if (!waiting() || snapshot.playQueue.isEmpty) return;
    // onChange receives the queue edit before Cubit installs the new state.
    scheduleMicrotask(() {
      if (isCurrent() &&
          waiting() &&
          _firstPlayableUpcomingId(state, automatic: _inMusicQueue) != null) {
        _onQueuePageChanged(
            complete: playlistComplete, error: playlistLoadingError);
      }
    });
  }

  void _onQueuePageChanged({required bool complete, Object? error}) {
    playlistLoadingRevision.value++;
    final handoff = _musicHandoff;
    final hasUpcoming = _inMusicQueue
        ? _firstPlayableUpcomingId(state, automatic: true) != null
        : state.playQueue.isNotEmpty;
    if (handoff != null &&
        handoff.to == null &&
        error != null &&
        !hasUpcoming) {
      _clearMusicHandoff(endAudioWait: true);
      _waitingForPlaylist = true;
    }
    if (_waitingForPlaylist &&
        _musicEndWait == _MusicEndWait.manualSkip &&
        error != null &&
        _firstPlayableUpcomingId(state, automatic: _inMusicQueue) == null) {
      _releaseMusicEndWait();
    }
    if (_waitingForUnavailableSong case final wait?) {
      if (wait.intentRevision != _transportIntentRevision ||
          !_canSkipFailedMusicOccurrence(
              afterStall: wait.reason ==
                  PlaybackFailureReason.temporaryStreamFailure)) {
        _waitingForUnavailableSong = null;
      } else if (_nextPlayableQueueId(state, automatic: true) != null ||
          hasMusicRequestSuccessor) {
        _waitingForUnavailableSong = null;
        _musicEndWait = _MusicEndWait.skipUnavailable;
        unawaited(_playNextNow(
            failedSong:
                wait.reason == PlaybackFailureReason.temporaryStreamFailure
                    ? MusicSkipReason.stalled
                    : MusicSkipReason.unplayable));
      } else if (complete || error != null) {
        _waitingForUnavailableSong = null;
        pause();
        setEvent(MediaEvent(state: MediaState.error, value: wait.reason));
      }
      return;
    }
    if (_waitingForPlaylist && (hasUpcoming || complete)) {
      final keepMediaSessionActive = _canKeepAudioActiveForSkip;
      _waitingForPlaylist = false;
      if (_waitingForPlaylistUserSkip) {
        unawaited(_playNextNow(
            userInitiated: true,
            keepMediaSessionActive: keepMediaSessionActive));
      } else if (!state.isAudio) {
        if (settings.state.autoplayQueue &&
            !_maybeStartVideoAutoplayCountdown()) {
          unawaited(_playNextNow());
        }
      } else if (_musicHandoff != null ||
          (_hasAutomaticAudioPageIntent && !playbackInterrupted)) {
        // Receiving a retried page does not restore playback permission
        // lost to a pause, focus change, or disabled queue autoplay.
        _advanceAfterSongEnd();
      }
    }
  }

  void _releasePlaylistLoader() {
    _rollingMusicQueue?.dispose();
    _rollingMusicQueue = null;
    _playlistGeneration++;
    _musicShuffleAnchors.clear();
    _waitingForPlaylist = false;
    unawaited(_playlistLoadSubscription?.cancel());
    _playlistLoadSubscription = null;
    _playlistSourceComplete = playlistComplete;
    _playlistLoader?.release();
    _playlistLoader = null;
  }

  // A Watch playlist may mix recordings with spoken videos. Only catalog
  // songs and uploads identified as Music by their source take the Music path.
  Video _playlistAudioEntry(Video video) {
    if (video.musicMetadata != null ||
        video.genre?.trim().toLowerCase() != 'music') return video;
    return video.copyWith(
        musicMetadata: video.resolveMusicMetadata(
            MusicMetadata(title: video.videoId, artist: '')));
  }

  /// A late page belongs only to the playback request that retained its loader.
  /// Keep all previously seen IDs, including entries removed from the queue,
  /// so an overlapping or retried page cannot restore a removed item.
  bool appendPlaylistVideos(List<Video> videos,
      {required PlaylistReference reference, required int generation}) {
    if (isClosed ||
        _switchingProfile ||
        state.isClosing ||
        generation != _playlistGeneration ||
        _playlistReference != reference ||
        reference.profileId != _profileDatabase.profileId) return false;
    final loader = _playlistLoader;
    var queueVideos = state.videos;
    if (loader?.isSourceRestricted == true) {
      _playlistEntries.updateAll((_, video) => loader!.watchEntry(video));
      var changed = false;
      final rebound = state.videos.map((video) {
        if (!_playlistEntries.containsKey(playbackQueueId(video))) return video;
        final scoped = loader!.watchEntry(video);
        if (scoped.watchSource == video.watchSource) return video;
        changed = true;
        return scoped;
      }).toList();
      if (changed) queueVideos = rebound;
    }
    final additions = <Video>[];
    final byVideo = <String, List<Video>>{};
    for (final entry in _playlistEntries.values) {
      byVideo.putIfAbsent(entry.videoId, () => []).add(entry);
    }
    final occurrences = <String, int>{};
    for (final row in videos) {
      final video = state.isAudio ? _playlistAudioEntry(row) : row;
      final device = isLocalMusicPlaybackId(video.videoId);
      if (device &&
          (!state.isAudio || reference.kind != PlaylistSourceKind.local)) {
        continue;
      }
      final occurrence = occurrences.update(video.videoId, (value) => value + 1,
          ifAbsent: () => 0);
      final id = playbackQueueId(video);
      if (_playlistEntries.containsKey(id)) continue;
      final candidates = byVideo[video.videoId] ?? const <Video>[];
      final stableId = video.indexId;
      final stable = stableId == null
          ? null
          : candidates.where((entry) => entry.indexId == stableId).firstOrNull;
      final ordinal =
          occurrence < candidates.length ? candidates[occurrence] : null;
      // Public playlist indices shift when the source is edited. The saved
      // queue remains a snapshot; refetching its pages must not duplicate those
      // occurrences or resurrect a user-removed item just because its index moved.
      if (stable != null ||
          (ordinal != null && (stableId == null || ordinal.indexId == null)))
        continue;
      _playlistEntries[id] = video;
      if (!video.filtered &&
          !video.filterHide &&
          video.isUpcoming != true &&
          (!device || _localTrackForNewQueue(video.videoId) != null)) {
        additions.add(state.isAudio && video.musicMetadata != null
            ? MusicPlaylistVersions(_profileDatabase)
                .forPlayback(reference, video)
            : video);
      }
    }
    if (additions.isNotEmpty) {
      final next = additions.map(playbackQueueId).toList();
      if (_musicHistoryPlaylist) _musicHistoryEntries.addAll(next);
      _assignMusicRecommendationSource(
          next, _musicHistoryPlaylist ? reference : null);
      if (musicQueueShuffled) next.shuffle();
      emit(state.copyWith(
          videos: [...queueVideos, ...additions],
          playQueue: ListQueue.of([...state.playQueue, ...next])));
    } else if (!identical(queueVideos, state.videos)) {
      emit(state.copyWith(videos: queueVideos));
    }
    return true;
  }

  void retryPlaylistLoading() {
    _rollingMusicQueue?.retry();
    final loader = _playlistLoader;
    if (loader != null) unawaited(loader.retry());
  }

  void _appendGeneratedMusic(List<Video> additions) {
    final ids = additions.map(playbackQueueId).toList();
    _musicHistoryEntries.addAll(ids);
    emit(state.copyWith(
      videos: [...state.videos, ...additions],
      playQueue: ListQueue.of([...state.playQueue, ...ids]),
    ));
  }

  Future<void> _savePlaylistCheckpoint(Video entry,
      {required int generation,
      required int? watchRevision,
      required bool audio,
      bool completed = false}) async {
    final reference = _playlistReference;
    if (reference == null ||
        !_playlistEntries.containsKey(playbackQueueId(entry))) return;
    final signature =
        '${playbackQueueId(entry)}:${entry.videoId}:$completed:$audio:${_playlistEntries.length}:$watchRevision';
    if (_playlistCheckpointSignature == signature) return;
    final repository = _watchRepository;
    bool active() =>
        !isClosed &&
        !_isDisposing &&
        !_switchingProfile &&
        !_sessionTransitionPending &&
        state.isAudio == audio &&
        generation == _playlistGeneration &&
        reference == _playlistReference &&
        (repository == null ||
            watchRevision != null &&
                repository.acceptsPlayback(entry.videoId, watchRevision));
    if (!active()) return;
    _playlistCheckpointSignature = signature;
    try {
      final accepted = await PlaylistProgressService.forProfile(
              _profileDatabase, _profileDatabase.profileId)
          .save(reference, entry,
              entries: _playlistEntries.values.toList(),
              audio: audio,
              completed: completed,
              watchRevision: watchRevision,
              isCurrent: active);
      if (!accepted &&
          generation == _playlistGeneration &&
          reference == _playlistReference &&
          _playlistCheckpointSignature == signature) {
        _playlistCheckpointSignature = null;
      }
    } catch (error) {
      if (generation == _playlistGeneration &&
          reference == _playlistReference &&
          _playlistCheckpointSignature == signature) {
        _playlistCheckpointSignature = null;
      }
      log.warning('Could not save playlist position', error);
    }
  }

  @override
  void onChange(Change<PlayerState> change) {
    _updatePlaybackStatus(change);
    super.onChange(change);
    final before = change.currentState;
    final after = change.nextState;
    final entriesChanged = before.videos != after.videos ||
        before.offlineVideos != after.offlineVideos;
    final tap = _musicTap;
    final selectedId = tap?.occurrence.id;
    if (selectedId is String &&
        tap?.occurrence.source == (this, _playlistGeneration) &&
        entriesChanged) {
      if (_queueEntry(selectedId, before) != null &&
          _queueEntry(selectedId, after) == null) {
        cancelPendingMusicSelection();
      }
    }
    final idChanged = before.currentQueueId != after.currentQueueId;
    final modeChanged = before.isAudio != after.isAudio;
    final occurrenceChanged =
        idChanged || modeChanged || before.isClosing != after.isClosing;
    if (!_isDisposing &&
        (occurrenceChanged ||
            !identical(before.offlineCurrentlyPlaying,
                after.offlineCurrentlyPlaying) ||
            !identical(
                before.currentlyPlaying?.playbackSourceId ??
                    before.currentlyPlaying,
                after.currentlyPlaying?.playbackSourceId ??
                    after.currentlyPlaying) ||
            before.hasEditedDownloadTimeline !=
                after.hasEditedDownloadTimeline)) {
      // A decoder retry or backend fallback can install another rendition of
      // the same unedited online video. Its SponsorBlock lookup is keyed by
      // video ID and categories, while a replay action belongs to the decoder.
      final previous = before.currentlyPlaying;
      final current = after.currentlyPlaying;
      final sameOnlineTimeline = !occurrenceChanged &&
          previous != null &&
          current != null &&
          musicTimelineId(previous) == musicTimelineId(current) &&
          previous.explicitMusicDownload == null &&
          current.explicitMusicDownload == null &&
          CachedMusicPlayback.of(previous) == null &&
          CachedMusicPlayback.of(current) == null &&
          !before.hasEditedDownloadTimeline &&
          !after.hasEditedDownloadTimeline;
      if (!sameOnlineTimeline) {
        _sponsorTimelineAdmitted = false;
        _savedSponsors = null;
        _sponsorRequestGeneration++;
      }
      invalidateSponsorReplay();
    }
    final autoplay = _videoAutoplayOwner;
    if (autoplay != null && !_videoAutoplayIsCurrent(autoplay, after)) {
      _clearVideoAutoplayCountdown();
    }
    if (idChanged) {
      _musicRequests.observe(after);
      _musicMixGenerated.remove(after.currentQueueId);
    }
    if ((_musicShuffleAnchors.isNotEmpty ||
            _unavailableMusicOccurrences.isNotEmpty) &&
        entriesChanged) {
      final entries =
          after.videos.isNotEmpty ? after.videos : after.offlineVideos;
      final ids = entries.map(playbackQueueId).toSet();
      _musicShuffleAnchors.removeWhere((id) => !ids.contains(id));
      _unavailableMusicOccurrences.removeWhere((id) => !ids.contains(id));
    }
    final seeking = before.mediaCommand != after.mediaCommand &&
        after.mediaCommand?.type == MediaCommandType.seek;
    if (seeking) _musicLyricDecoderPosition = null;
    _updateMusicLyric(after);
    final handoff = _musicHandoff;
    if (handoff != null &&
        handoff.generation == _videoSwitchGeneration &&
        !_sessionTransitionPending &&
        (after.isAudio != before.isAudio ||
            after.currentQueueId != handoff.from ||
            (handoff.replay != PlayerRepeat.repeatOne &&
                handoff.to != null &&
                !(handoff.to == _musicRequestsBoundary &&
                    hasMusicRequestSuccessor &&
                    _firstPlayableUpcomingId(after, automatic: true) == null) &&
                _nextPlayableQueueId(after, automatic: true) != handoff.to))) {
      _clearMusicHandoff(endAudioWait: true);
    }
    if (idChanged && after.isAudio) {
      _adjacentMusic.recentlyPlayed = before.currentlyPlaying;
    }
    final sequenceChanged = entriesChanged ||
        before.playQueue != after.playQueue ||
        before.musicQueueShuffled != after.musicQueueShuffled;
    final queueChanged =
        sequenceChanged || before.playedVideos != after.playedVideos;
    if (queueChanged) {
      _musicQueueRevision++;
      // Cancel speculative reads even on edits beyond the visible window.
      // The decoder may still claim an already prepared adjacent source.
      _adjacentMusic.rolling.reset();
    }
    final controlsChanged = queueChanged ||
        modeChanged ||
        before.isHidden != after.isHidden ||
        before.isClosing != after.isClosing;
    if (controlsChanged || idChanged) _rollingMusicQueue?.observe(after);
    if (queueChanged || idChanged || after.isClosing || after.isHidden) {
      _invalidatePreviousMusicQueue();
    }
    if (controlsChanged && !idChanged) {
      _publishMediaQueueModes(after);
      _publishQueueNavigation(after);
    }
    final sourceChanged = before.currentlyPlaying != after.currentlyPlaying ||
        before.offlineCurrentlyPlaying != after.offlineCurrentlyPlaying;
    if (sourceChanged || controlsChanged) _adjacentMusic.schedule();
    if (_autoPipEnabled(before) != _autoPipEnabled(after) ||
        before.aspectRatio != after.aspectRatio) {
      unawaited(_updateAutoPip(after));
    }
    if (after.hasVideo && sourceChanged) _claimPlaybackSession();
    if (sequenceChanged ||
        sourceChanged ||
        modeChanged ||
        (seeking &&
            localMusicTrackForPlayback(after.currentlyPlaying?.videoId ??
                        after.offlineCurrentlyPlaying?.videoId)
                    ?.isCueTrack ==
                true) ||
        ((_activeNamedMusicQueueId != null || _androidResumeSource != null) &&
            ((before.isPlaying && !after.isPlaying) || seeking)) ||
        before.position.inSeconds ~/ 5 != after.position.inSeconds ~/ 5) {
      unawaited(_saveSession(after));
    }
    if (entriesChanged || idChanged) _currentIndex = null;
    if (entriesChanged) {
      _indexedEntries.clear();
      _indexedPrefix = 0;
    }
  }

  Future<void> _saveSession(PlayerState snapshot,
      {String? replacingSuspended}) {
    if (_sessionTransitionPending || _sessionOwner != this) {
      return _sessionWrite;
    }
    final saved = _makeSessionSnapshot(snapshot,
        namedQueueId: snapshot.isAudio ? _activeNamedMusicQueueId : null);
    if (saved == null) return _sessionWrite;
    final id = snapshot.currentlyPlaying?.videoId ??
        snapshot.offlineCurrentlyPlaying!.videoId;
    final database = _profileDatabase;
    final persistence = database.playbackSessionPersistence;
    if (persistence.resetting) return _sessionWrite;
    final historyRevision = _sessionHistoryRevision;
    final watchRepository = _watchRepository;
    final watchRevision = _watchRevision;
    final requests = _musicRequests.captureSessionFields();
    final source = _androidResumeSource;
    final resumeRevision = _androidResumeRevision;
    // An older TV screen may close after its replacement has begun playing.
    return _queueSessionWrite(() async {
      if (_sessionOwner != this) return;
      final namedId = saved.namedQueueId;
      if (namedId != null) {
        final queues = _readNamedMusicQueues(database);
        if (queues.any((queue) => queue.id == namedId)) {
          await _writeNamedMusicQueues(database, [
            for (final queue in queues)
              queue.id == namedId
                  ? NamedMusicQueue(namedId, queue.name, saved)
                  : queue,
          ]);
        }
      }
      if (historyRevision != persistence.resetRevision) return;
      final rememberMusic = _remembersMusicQueue(database);
      final held = persistence.heldMusic;
      final replacePause = replacingSuspended?.isNotEmpty == true &&
          replacingSuspended ==
              (held?.value ??
                  database.getSettings(suspendedMusicSessionSetting)?.value);
      final clearPause = SettingsValue(suspendedMusicSessionSetting, '');
      void finishReplacement() {
        if (replacePause && identical(persistence.heldMusic, held)) {
          persistence.heldMusic = null;
          PlaybackSessionPersistence.revision.value++;
        }
      }

      if (!rememberMusic &&
          _isMusicSession(saved, database,
              currentDownload: snapshot.offlineCurrentlyPlaying)) {
        if (replacePause) {
          await database.saveSetting(clearPause);
          finishReplacement();
        }
        return;
      }
      final json = saved.toJson();
      if (rememberMusic) json.addAll(requests);
      if (rememberMusic &&
          saved.audio &&
          source != null &&
          _isMusicEntry(
              snapshot.currentlyPlaying ?? snapshot.offlineCurrentlyPlaying) &&
          source.occurrence == saved.currentId &&
          resumeRevision == _androidResumeRevision) {
        json['androidResumption'] = source.toJson();
      }
      final setting = SettingsValue(playbackSessionSetting, jsonEncode(json));
      if (!isLocalMusicPlaybackId(id) &&
          watchRepository != null &&
          watchRevision != null) {
        if (!await watchRepository.saveSessionIfCurrent(
            id, watchRevision, setting,
            alsoSave: replacePause ? clearPause : null)) {
          return;
        }
      } else {
        await database.saveSettings([setting, if (replacePause) clearPause]);
      }
      finishReplacement();
    }).catchError((Object _) {});
  }

  PlaybackSession? _makeSessionSnapshot(PlayerState snapshot,
      {String? namedQueueId, bool pinMusicDownloads = false}) {
    final id = snapshot.currentlyPlaying?.videoId ??
        snapshot.offlineCurrentlyPlaying?.videoId;
    final queueId = snapshot.currentQueueId;
    if (id == null ||
        queueId == null ||
        snapshot.offlineVideos
            .any((entry) => isOpenedAudioPlaybackId(entry.videoId))) {
      return null;
    }
    final localTrack = localMusicTrackForPlayback(id);
    if (isLocalMusicPlaybackId(id) && localTrack == null) {
      final library = LocalMusicLibrary.instance;
      final accepted = devicePlaylistFileProof(localMusicTrackId(id)) != null ||
          library.acceptsSessionSelection(_queuedDeviceSelectionId);
      if (!accepted || !_deviceRepairPending(id)) {
        return null;
      }
    }
    // Keep history and recommendation keys only for occurrences still queued.
    final history = <String>{};
    final sources = <String, String>{};
    var found = false;
    String captureId(IdedVideo entry) {
      final key = playbackQueueId(entry);
      if (key == queueId) found = true;
      if (_musicHistoryEntries.contains(key)) history.add(key);
      if (_musicRecommendationSources[key] case final source?) {
        sources[key] = source;
      }
      return key;
    }

    final videos = snapshot.videos.map((entry) {
      final key = captureId(entry);
      // Cold playback may pin a download for the running decoder.
      // Keep the queue entry's original policy and playlist position.
      final video = key == queueId
          ? (snapshot.currentlyPlaying ?? entry).copyWith(
              index: entry.index,
              indexId: entry.indexId,
              explicitMusicDownload: entry.explicitMusicDownload)
          : entry;
      return _playlistKeepsPlaybackOnOrigin(key)
          ? _playlistLoader!.watchEntry(video)
          : video;
    }).toList();
    final offlineIds = snapshot.offlineVideos.map(captureId).toList();
    if (!found) return null;
    return PlaybackSession(
      videos: videos,
      offlineIds: offlineIds,
      offlineFingerprints: {
        for (final entry in snapshot.offlineVideos)
          if (entry.explicitMusicDownload case final fingerprint?)
            playbackQueueId(entry): fingerprint
          else if ((snapshot.isAudio && entry.sponsorSegmentsRemoved) ||
              ((namedQueueId != null || pinMusicDownloads) &&
                  !isLocalMusicPlaybackId(entry.videoId) &&
                  entry.audioOnly &&
                  entry.musicMetadata != null))
            playbackQueueId(entry): musicDownloadFingerprint(entry),
      },
      currentId: queueId,
      localSelectionId: _queuedDeviceSelectionId,
      seconds: snapshot.position.inSeconds,
      positionMilliseconds: snapshot.position.inMilliseconds,
      positionFractionUs: localTrack?.isCueTrack == true
          ? snapshot.position.inMicroseconds % Duration.microsecondsPerSecond
          : 0,
      namedQueueId: namedQueueId,
      ownerProfileId: _profileDatabase.profileId,
      audio: snapshot.isAudio,
      musicQueueShuffled: snapshot.musicQueueShuffled,
      musicHistoryEntries: history,
      musicHistoryPlaylist: _musicHistoryPlaylist,
      musicRecommendationSources: sources,
      played: snapshot.playedVideos,
      next: snapshot.playQueue.toList(),
      playlistReference: _playlistReference,
      playlistEntries: _playlistReference?.kind == PlaylistSourceKind.local &&
              !_playlistMembershipKnown
          ? const []
          : _playlistEntries.values.toList(),
      // A live mix's saved rows are a snapshot. The generic Watch playlist
      // loader cannot resume its Invidious continuation or account.
      playlistComplete: _rollingMusicQueue is _DynamicMusicMix ||
          _playlistLoader?.canReloadOnRestore == false ||
          playlistComplete,
      queueTitle: musicQueueTitle,
      passageQueueId: snapshot.isAudio ? _passageQueueId : null,
    );
  }

  void restoreSession() {
    final saved = savedSession;
    _musicRequests.restore(saved);
    if (saved == null) return;
    final namedId = saved.namedQueueId;
    _setActiveNamedMusicQueue(
        namedMusicQueues.any((queue) => queue.id == namedId) ? namedId : null);
    final library = LocalMusicLibrary.instance;
    final deviceAccepted =
        library.acceptsSessionSelection(saved.localSelectionId);
    final deviceId = saved.currentDeviceId;
    if (deviceId != null &&
        devicePlaylistFileProof(localMusicTrackId(deviceId)) == null &&
        !deviceAccepted) {
      return;
    }
    cancelPendingMusicSelection();
    _sessionTransitionPending = false;
    _bindRestoredSession(saved, deviceAccepted);
    final offline = _sessionOfflineEntries(saved, deviceAccepted);
    // Keep the player hidden until Resume is pressed; restoring must be silent.
    _requestedBackendVideoId = null;
    _clearBackendProgress();
    final position = _savedTimelinePosition(saved);
    emit(_installSessionQueue(state, saved, offline, position).copyWith(
      backendRecovery: null,
      currentlyPlaying: null,
      requestedBackend: null,
      offlineCurrentlyPlaying: null,
      position: position,
      isHidden: true,
    ));
  }

  Duration _savedTimelinePosition(PlaybackSession saved) {
    final position = saved.position;
    if (!saved.audio || position == Duration.zero) return position;
    DownloadedVideo? file;
    if (saved.currentSavedDownloadId case final id?) {
      file = _profileDatabase.getDownloadByVideoId(id);
    } else {
      final video = saved.videos
          .where((entry) => playbackQueueId(entry) == saved.currentId)
          .firstOrNull;
      if (video != null) file = _explicitDownload(video);
    }
    // A legacy cut-list fingerprint identifies the intended edit but cannot
    // prove the bytes presently behind this URI. It can be played from zero.
    return file != null &&
            file.sponsorSegmentsRemoved &&
            file.verifiedEditedSha256 == null
        ? Duration.zero
        : position;
  }

  List<DownloadedVideo> _sessionOfflineEntries(
          PlaybackSession saved, bool deviceAccepted) =>
      saved.offlineIds
          .map((id) {
            if (!isLocalMusicPlaybackId(id)) {
              final sourceId = savedDownloadSourceId(id);
              if (sourceId == null) return null;
              final fingerprint = saved.offlineFingerprints[id];
              if (fingerprint != null) {
                final file = readyAudioDownload(_profileDatabase, sourceId,
                    fingerprint: fingerprint);
                if (file == null) return null;
                final music =
                    file.musicMetadata?.title.trim().isNotEmpty == true;
                if (!music && !file.sponsorSegmentsRemoved) return null;
                return file.copyWith(
                    queueEntryId: id == sourceId ? null : id,
                    explicitMusicDownload: music ? fingerprint : null);
              }
              final download = _profileDatabase.getDownloadByVideoId(sourceId);
              // A legacy checkpoint's offset was recorded on the full file.
              if (download?.sponsorSegmentsRemoved == true &&
                  download?.verifiedEditedSha256 != null &&
                  id == saved.currentId &&
                  saved.position > Duration.zero) {
                return null;
              }
              return id == sourceId
                  ? download
                  : download?.copyWith(queueEntryId: id);
            }
            if (!deviceAccepted) return null;
            final track = localMusicTrackForPlayback(id);
            if (track != null) {
              return localMusicPlaybackEntry(track, _profileDatabase.profileId,
                  occurrenceId: id);
            }
            final library = LocalMusicLibrary.instance;
            final missing = library.missingTrackById(localMusicTrackId(id));
            if (missing == null && !library.repairCatalogUnavailable) {
              return null;
            }
            final title = missing?.title ?? '';
            return DownloadedVideo(
                videoId: id,
                title: title,
                author: missing?.artist,
                profileId: _profileDatabase.profileId,
                musicMetadata: MusicMetadata(
                    title: title,
                    artist: missing?.artist ?? '',
                    album: missing?.album),
                lengthSeconds: (missing?.durationMs ?? 0) ~/ 1000,
                audioOnly: true,
                quality: '');
          })
          .whereType<DownloadedVideo>()
          .where((v) => isLocalMusicPlaybackId(v.videoId) || v.downloadComplete)
          .toList();

  List<Video> _restoredOnlineEntries(PlaybackSession saved) {
    try {
      return saved.playlistReference?.recoverWatchSources(
              _profileDatabase, saved.videos, saved.playlistEntries) ??
          saved.videos;
    } on StateError {
      // Display the saved queue while hidden. Starting playback revalidates
      // the account before using any of its entries.
      return saved.videos;
    }
  }

  PlayerState _installSessionQueue(PlayerState base, PlaybackSession saved,
      List<DownloadedVideo> offline, Duration position) {
    final videos = _restoredOnlineEntries(saved)
        .where((video) =>
            !isLocalMusicPlaybackId(video.videoId) ||
            localMusicTrackForPlayback(video.videoId) != null ||
            _deviceRepairPending(video.videoId))
        .toList();
    final ids = {
      ...videos.map(playbackQueueId),
      ...offline.map(playbackQueueId)
    };
    return base.copyWith(
        videos: videos,
        offlineVideos: offline,
        playedVideos: saved.played.where(ids.contains).toList(),
        playQueue: ListQueue.from(saved.next.where(ids.contains)),
        startAt: position,
        isAudio: saved.audio,
        musicQueueShuffled: saved.musicQueueShuffled);
  }

  void _bindRestoredSession(PlaybackSession saved, bool deviceAccepted,
      {bool reloadPlaylist = false}) {
    _queuedDeviceSelectionId = saved.hasDeviceEntries && deviceAccepted
        ? saved.localSelectionId
        : null;
    _musicHistoryEntries
      ..clear()
      ..addAll(saved.musicHistoryEntries ?? const <String>{});
    _musicHistoryPlaylist = saved.musicHistoryPlaylist;
    final reference = saved.playlistReference;
    final ownedReference =
        reference?.profileId == _profileDatabase.profileId ? reference : null;
    final entries = saved.playlistEntries;
    _musicRecommendationSources
      ..clear()
      ..addAll(saved.musicRecommendationSources);
    if (_musicHistoryPlaylist && saved.musicRecommendationSources.isEmpty) {
      _assignMusicRecommendationSource(
          entries.map(playbackQueueId), ownedReference);
    }
    _bindPlaylist(ownedReference, saved.videos,
        queueTitle: saved.queueTitle,
        passageQueueId: saved.passageQueueId,
        complete: saved.playlistComplete,
        membershipKnown: entries.isNotEmpty,
        sourceEntries: entries.isEmpty ? null : entries,
        loader:
            reloadPlaylist && ownedReference != null && !saved.playlistComplete
                ? _restoredPlaylistLoader(ownedReference, entries)
                : null);
  }

  PlaylistLoadSession _restoredPlaylistLoader(
          PlaylistReference reference, List<Video> entries) =>
      PlaylistLoadSession(
        playlist: Playlist(
            title: reference.playlistId,
            playlistId: reference.playlistId,
            author: '',
            videoCount: entries.length,
            videos: entries),
        database: _profileDatabase,
        reference: reference,
      );

  Future<NamedMusicQueueResumeResult> resumeNamedMusicQueue(String id) async {
    const unavailable = NamedMusicQueueResumeResult.unavailable;
    if (!_canEditNamedMusicQueues || state.isClosing) return unavailable;
    cancelPendingMusicSelection();
    if (id == _activeNamedMusicQueueId &&
        !state.isHidden &&
        state.hasVideo &&
        state.isAudio &&
        !_sessionTransitionPending &&
        state.mediaEvent.state != MediaState.error) {
      showBigPlayer();
      if (!state.isPlaying) play();
      return NamedMusicQueueResumeResult.restored;
    }
    final database = _profileDatabase;
    final generation = _videoSwitchGeneration;
    await _sessionWrite;
    if (!_canEditNamedMusicQueues ||
        !identical(database, _profileDatabase) ||
        generation != _videoSwitchGeneration) {
      return unavailable;
    }
    final saved =
        namedMusicQueues.where((queue) => queue.id == id).firstOrNull?.snapshot;
    if (saved == null) return unavailable;
    final restored = await _restoreMusicPlaybackCheckpoint(saved,
        playing: true,
        namedId: id,
        canCommit: () => namedMusicQueues.any((queue) => queue.id == id));
    return restored ? NamedMusicQueueResumeResult.restored : unavailable;
  }

  /// Capture the current Music occurrence and profile before replacing its queue.
  PlaybackSession? captureMusicPlaybackCheckpoint() => canSaveNamedMusicQueue
      ? _makeSessionSnapshot(state, namedQueueId: _activeNamedMusicQueueId)
      : null;

  void _dismissPreviousMusicQueue() {
    _timers.remove('previous-music-queue')?.cancel();
    _previousMusicQueue.value = null;
  }

  void _invalidatePreviousMusicQueue() {
    _previousMusicQueueRevision++;
    _dismissPreviousMusicQueue();
  }

  void _offerPreviousMusicQueue(_PreviousMusicQueue queue) {
    _debounce('previous-music-queue', previousMusicQueueOfferDuration,
        _dismissPreviousMusicQueue);
    _previousMusicQueue.value = queue;
  }

  Future<bool> restorePreviousMusicQueue(Object offer) async {
    if (offer is! _PreviousMusicQueue ||
        !identical(offer, _previousMusicQueue.value)) return false;
    _dismissPreviousMusicQueue();
    final revision = _previousMusicQueueRevision;
    var installed = false;
    Future<void>? shuffleWrite;
    final restored = await _restoreMusicPlaybackCheckpoint(offer.session,
        playing: offer.playing,
        namedId: offer.session.namedQueueId,
        expandPlayer: false,
        restorePreviousQueue: true,
        canCommit: () => installed || revision == _previousMusicQueueRevision,
        onCommit: () {
          installed = true;
          _musicShuffleAnchors.addAll(offer.shuffleAnchors);
          if (offer.restoreShufflePreference) {
            shuffleWrite = settings.setShuffle(true).catchError((Object error) {
              log.fine(
                  'Could not restore Shuffle setting (${error.runtimeType})');
            });
          }
        });
    await shuffleWrite;
    return restored;
  }

  /// Resolve the target source before replacing playback. [onCommit] runs
  /// synchronously with queue installation, before publishing the player state.
  Future<bool> restoreMusicPlaybackCheckpoint(PlaybackSession checkpoint,
          {required bool playing,
          bool Function()? canCommit,
          VoidCallback? onCommit,
          bool requestedSongSelected = false,
          bool requestedSongSkipped = false,
          bool expandPlayer = false}) =>
      _restoreMusicPlaybackCheckpoint(checkpoint,
          playing: playing,
          namedId: checkpoint.namedQueueId,
          canCommit: canCommit,
          onCommit: onCommit,
          requestedSongSelected: requestedSongSelected,
          requestedSongSkipped: requestedSongSkipped,
          expandPlayer: expandPlayer);

  Future<bool> _restoreMusicPlaybackCheckpoint(PlaybackSession saved,
      {required bool playing,
      String? namedId,
      bool Function()? canCommit,
      VoidCallback? onCommit,
      bool requestedSongSelected = false,
      bool requestedSongSkipped = false,
      bool expandPlayer = true,
      bool restorePreviousQueue = false,
      Future<({IdedVideo entry, Video? resolved})?> Function(
              IdedVideo entry, bool Function() current)?
          resolveSystemSource}) async {
    final systemResume = resolveSystemSource != null;
    if (!_canEditNamedMusicQueues ||
        state.isClosing ||
        !saved.audio ||
        (saved.ownerProfileId != null &&
            saved.ownerProfileId != _profileDatabase.profileId)) {
      return false;
    }
    _cancelMusicSelection(keepEndWait: true);
    final request = _musicSelectionRequestRevision;
    final generation = _videoSwitchGeneration;
    final intent = _transportIntentRevision;
    final database = _profileDatabase;
    final proxy = NetworkProxy.instance.config;
    bool allowed() =>
        _canEditNamedMusicQueues &&
        request == _musicSelectionRequestRevision &&
        identical(database, _profileDatabase) &&
        !NetworkProxy.instance.isChanging &&
        identical(proxy, NetworkProxy.instance.config) &&
        !state.isClosing &&
        (canCommit?.call() ?? true);
    bool current() =>
        allowed() &&
        generation == _videoSwitchGeneration &&
        request == _musicSelectionRequestRevision;
    final library = LocalMusicLibrary.instance;
    try {
      saved.playlistReference?.resolveServer(database);
      if (saved.hasDeviceEntries) {
        await library.initialize();
        await library.revalidate();
        if (!current()) return false;
        if (library.acceptsSessionSelection(saved.localSelectionId) ||
            saved.videos.any(
                (video) => devicePlaylistFileProof(video.videoId) != null)) {
          await library.loadForPlayback(saved.deviceTrackIds);
        }
      }
      if (!current()) return false;
      final deviceAccepted =
          library.acceptsSessionSelection(saved.localSelectionId);
      final offline = _sessionOfflineEntries(saved, deviceAccepted);
      if (restorePreviousQueue && offline.length != saved.offlineIds.length) {
        return false;
      }
      final entries =
          saved.videos.isEmpty ? offline : _restoredOnlineEntries(saved);
      var entry = entries
          .where((item) => playbackQueueId(item) == saved.currentId)
          .firstOrNull;
      if (entry == null) return false;
      Video? systemVideo;
      if (resolveSystemSource != null) {
        final source = await resolveSystemSource(entry, current);
        if (!current() || source == null) return false;
        entry = source.entry;
        systemVideo = source.resolved;
      }

      final shouldPrepare = !systemResume &&
          (_canPrepareMusicSelection ||
              (restorePreviousQueue && manualMusicPreparer != null));
      final position = _savedTimelinePosition(saved);
      final fromMusic =
          saved.musicHistoryEntries?.contains(saved.currentId) ?? true;
      final prepared = shouldPrepare
          ? await _prepareMusicSelection(entry, position,
              fromMusic: fromMusic, exactStartAt: true, canCommit: allowed)
          : null;
      if (!current() || (shouldPrepare && prepared == null)) {
        if (request == _musicSelectionRequestRevision) _abandonMusicSelection();
        return false;
      }
      var sponsors = const <SponsorSegment>[];
      final resolved = systemVideo ??
          (prepared == null && entry is Video
              ? await _withStagedNetworkObservation(
                  current,
                  () => _resolvePlaybackVideo(entry as Video,
                      audio: true,
                      active: current,
                      onPrepared: (source) =>
                          sponsors = source.download.playbackSponsorSegments))
              : null);
      await _playerReady;
      bool sourceStillAvailable() {
        if (!allowed()) return false;
        saved.playlistReference?.resolveServer(database);
        if (entry is Video) {
          if (isLocalMusicPlaybackId(entry.videoId)) {
            return devicePlaylistFileProof(entry.videoId) != null &&
                localMusicTrackForPlayback(entry.videoId) != null;
          }
          return entry.explicitMusicDownload == null ||
              _explicitDownload(entry) != null;
        }
        final available = _sessionOfflineEntries(
            saved, library.acceptsSessionSelection(saved.localSelectionId));
        return (!restorePreviousQueue ||
                available.length == saved.offlineIds.length) &&
            available.any((item) => playbackQueueId(item) == saved.currentId);
      }

      if (!current() ||
          (prepared == null && entry is Video && resolved == null) ||
          !sourceStillAvailable()) {
        if (request == _musicSelectionRequestRevision) _abandonMusicSelection();
        return false;
      }
      unawaited(_saveSession(state));
      var installed = false;
      await _switchToVideo(entry,
          startAt: position,
          musicLearningSource: requestedSongSelected
              ? MusicPlaybackSource.selected
              : MusicPlaybackSource.autoplay,
          intentionalMusicSkip: requestedSongSkipped,
          playing: restorePreviousQueue && intent != _transportIntentRevision
              ? _requestedPlaying
              : playing,
          preparedMusic: prepared,
          resolvedVideo: resolved,
          resolvedSponsors: sponsors,
          audio: true,
          exactStartAt: true,
          historyFromMusic: fromMusic,
          expandPlayer: expandPlayer,
          canInstallQueue: sourceStillAvailable, installQueue: (base) {
        _setActiveNamedMusicQueue(
            namedMusicQueues.any((queue) => queue.id == namedId)
                ? namedId
                : null);
        _bindRestoredSession(saved, deviceAccepted, reloadPlaylist: true);
        onCommit?.call();
        installed = true;
        return _installSessionQueue(base, saved, offline, position).copyWith(
            isClosing: false,
            isHidden: systemResume ? false : base.isHidden,
            isMini: systemResume ? true : base.isMini,
            mediaEvent: const MediaEvent(state: MediaState.loading));
      });
      return installed;
    } catch (error) {
      if (current()) _abandonMusicSelection();
      log.fine('Could not open saved Music queue (${error.runtimeType})');
      return false;
    }
  }

  Future<void> resumeSession({bool? fromMusic}) async {
    _requestedPlaying = null;
    final saved = savedSession;
    if (saved == null) return;
    cancelPendingMusicSelection();
    try {
      saved.playlistReference?.resolveServer(_profileDatabase);
    } on StateError {
      setEvent(const MediaEvent(state: MediaState.error));
      return;
    }
    if (saved.hasDeviceEntries) {
      final deviceId = saved.currentDeviceId;
      final currentIsDevice = deviceId != null;
      final generation = _videoSwitchGeneration;
      final profile = _profileDatabase.profileId;
      final library = LocalMusicLibrary.instance;
      final persistentDevice = deviceId != null &&
          devicePlaylistFileProof(localMusicTrackId(deviceId)) != null;
      final retry = state.mediaEvent.state == MediaState.error;
      if (currentIsDevice) {
        setEvent(const MediaEvent(state: MediaState.loading));
      }
      await library.initialize();
      if (retry) await library.revalidate();
      final accepted = library.acceptsSessionSelection(saved.localSelectionId);
      if (accepted ||
          saved.videos.any((v) => isLocalMusicPlaybackId(v.videoId))) {
        if (currentIsDevice &&
            retry &&
            library.loaded &&
            localMusicTrackForPlayback(deviceId) == null) {
          await library.refresh();
        } else {
          await library.loadForPlayback(saved.deviceTrackIds);
        }
      }
      if (isClosed ||
          _isDisposing ||
          _switchingProfile ||
          generation != _videoSwitchGeneration ||
          profile != db.profileId ||
          savedSession?.currentId != saved.currentId) {
        return;
      }
      if (currentIsDevice &&
          ((!persistentDevice &&
                  !library.acceptsSessionSelection(saved.localSelectionId)) ||
              localMusicTrackForPlayback(deviceId) == null)) {
        if (await _musicRequests
            .resumeCollectionAfterUnavailableRequest(saved)) {
          return;
        }
        if ((persistentDevice ||
                library.acceptsSessionSelection(saved.localSelectionId)) &&
            _deviceRepairPending(deviceId)) {
          restoreSession();
        }
        setEvent(const MediaEvent(state: MediaState.error));
        return;
      }
    }
    restoreSession();
    // Resuming a pre-split queue from Music is a new listening action. A
    // modern queue already records each occurrence's original section.
    if (saved.musicHistoryEntries == null && (fromMusic ?? _initialFromMusic)) {
      _musicHistoryEntries.addAll(
          [...state.videos, ...state.offlineVideos].map(playbackQueueId));
      _musicHistoryPlaylist = _playlistReference != null;
      _assignMusicRecommendationSource(
          saved.playlistEntries.map(playbackQueueId), _playlistReference);
    }
    final videos = state.videos.isNotEmpty ? state.videos : state.offlineVideos;
    final current =
        videos.where((v) => playbackQueueId(v) == saved.currentId).firstOrNull;
    if (current == null) {
      if (await _musicRequests.resumeCollectionAfterUnavailableRequest(saved)) {
        return;
      }
      if (saved.offlineFingerprints.containsKey(saved.currentId)) {
        setEvent(const MediaEvent(state: MediaState.error));
      }
      return;
    }
    if (current is Video &&
        current.explicitMusicDownload != null &&
        _explicitDownload(current) == null) {
      return;
    }
    final reference = _playlistReference;
    if (reference != null && !saved.playlistComplete) {
      final sourceEntries = _playlistEntries.values.toList();
      _bindPlaylist(reference, state.videos,
          queueTitle: saved.queueTitle,
          passageQueueId: _passageQueueId,
          sourceEntries: sourceEntries,
          membershipKnown: _playlistMembershipKnown,
          loader: _restoredPlaylistLoader(reference, sourceEntries));
    }
    showBigPlayer();
    await _switchToVideo(current,
        startAt: _savedTimelinePosition(saved), resumeSyncedWatch: true);
  }

  Future<void> playRemoteVideo(String videoId, int position, bool playing,
      {bool Function()? isActive}) async {
    if (isLocalMusicPlaybackId(videoId)) return;
    final generation = _videoSwitchGeneration;
    final selectionRevision = _instanceSelectionRevision;
    final database = db;
    final profile = database.profileId;
    final api = service;
    final sessionRevision = api.sessionRevision;
    final proxy = NetworkProxy.instance.config;
    final preference = InstanceActivityPreferences.preference(
        database, InstanceActivity.video);
    final configured = InstanceActivityPreferences.isConfigured(
        database, InstanceActivity.video);
    bool current() {
      if (isClosed ||
          _isDisposing ||
          _switchingProfile ||
          selectionRevision != _instanceSelectionRevision ||
          !identical(db, database) ||
          database.profileId != profile ||
          !identical(service, api) ||
          api.sessionRevision != sessionRevision ||
          NetworkProxy.instance.isChanging ||
          !identical(NetworkProxy.instance.config, proxy) ||
          isActive?.call() == false) {
        return false;
      }
      final latest = InstanceActivityPreferences.preference(
          database, InstanceActivity.video);
      return latest.primaryChoice == preference.primaryChoice &&
          listEquals(latest.backups, preference.backups) &&
          InstanceActivityPreferences.isConfigured(
                  database, InstanceActivity.video) ==
              configured;
    }

    bool awaitingLoad() => generation == _videoSwitchGeneration && current();
    ActivityInstanceRoute? route;
    var loading = true;
    Future<Video> load() async {
      if (preference.primaryChoice != null ||
          (configured && preference.backups.isNotEmpty)) {
        route = await ActivityInstanceRoute.resolve(
            database, InstanceActivity.video,
            publicContent: false,
            captureUnboundWatchRoute: true,
            recentlyFailed: api.backendHealth.hasRecentInstanceStartupFailure);
      }
      bool admitted() => loading && awaitingLoad();
      if (!admitted()) throw StateError('The video load was cancelled.');
      final observer = VideoLoadObserver(isCurrent: admitted, onRetry: () {});
      final plan = route;
      return plan == null
          ? api.getVideo(videoId, loadObserver: observer)
          : api.getActivityVideo(videoId, plan, loadObserver: observer);
    }

    if (!awaitingLoad()) return;
    Video video;
    try {
      video = await load().timeout(const Duration(seconds: 10));
    } catch (_) {
      if (awaitingLoad()) rethrow;
      return;
    } finally {
      loading = false;
    }
    if (!awaitingLoad()) return;

    final connection = video.playbackConnection;
    if (route != null && connection?.isAdmitted(database) != true) return;
    if (isKnownPublicRecording(video)) {
      connection?.activityRoute?.confirmPublicWatch();
    } else if (video.watchSource == null) {
      video = WatchVideoSelection.bind(video, connection?.server);
    }
    connection?.allowInitialPlaybackHandoff();
    final queue = [
      video.copyWith(
        formatStreams: video.formatStreams ?? [],
        adaptiveFormats: video.adaptiveFormats ?? [],
      )
    ];
    final startAt = Duration(seconds: position);
    if (isActive == null && route == null) {
      await playVideo(queue, startAt: startAt, playing: playing);
    } else {
      await _playVideoSelection(queue,
          startAt: startAt,
          playing: playing,
          fromMusic: false,
          deferQueue: true,
          isCurrent: () =>
              current() && connection?.isAdmitted(database) != false);
    }
  }

  bool setRequestedBackend(String videoId, BackendPlayback? request) {
    // The old decoder may still report progress while the same video reloads.
    // Until metadata returns, only the new load's observer owns this status.
    if (isClosed ||
        _isDisposing ||
        _backendSwitchPending ||
        state.isClosing ||
        state.offlineCurrentlyPlaying != null ||
        (_requestedBackendVideoId ?? state.currentlyPlaying?.videoId) !=
            videoId) {
      return false;
    }
    _recordBackendRequest(videoId, request);
    return true;
  }

  void _recordBackendRequest(String videoId, BackendPlayback? request) {
    var recovery = state.backendRecovery;
    if (request != null &&
        (request.retryIndex > 0 || request.manualSelection) &&
        !identical(recovery?.request, request) &&
        !identical(state.requestedBackend, request)) {
      _clearBackendProgress();
      recovery = BackendRecovery(
          phase: BackendRecoveryPhase.trying,
          request: request,
          videoId: videoId,
          manual: request.manualSelection);
    }
    emit(state.copyWith(requestedBackend: request, backendRecovery: recovery));
  }

  void _clearBackendProgress() {
    _backendSuccessTimer?.cancel();
    _backendSuccessTimer = null;
    _backendProgressPosition = null;
  }

  bool _isRecoveryAttempt(String videoId, BackendPlayback? request) =>
      !isClosed &&
      !_isDisposing &&
      !_backendSwitchPending &&
      !state.isClosing &&
      state.offlineCurrentlyPlaying == null &&
      state.currentlyPlaying?.videoId == videoId &&
      request != null &&
      identical(state.requestedBackend, request) &&
      identical(state.backendRecovery?.request, request) &&
      state.backendRecovery?.videoId == videoId;

  /// Keep the active metadata with its decoder so switching video/audio modes
  /// starts from the recovered backend instead of the source that failed.
  void reportBackendVideoLoaded(Video video) {
    if (!_isRecoveryAttempt(video.videoId, video.backendPlayback)) return;
    final current = state.currentlyPlaying;
    if (current != null) video = video.preservingMusicMetadataFrom(current);
    emit(state.copyWith(currentlyPlaying: video));
  }

  bool _samePlaybackSource(Video first, Video second) =>
      first.videoId == second.videoId &&
      playbackQueueId(first) == playbackQueueId(second) &&
      (first.playbackSourceId != null
          ? identical(first.playbackSourceId, second.playbackSourceId)
          : identical(first, second));

  bool _currentPlaybackSource(Video video) =>
      !isClosed &&
      !_isDisposing &&
      !_switchingProfile &&
      !_backendSwitchPending &&
      !state.isClosing &&
      !state.isHidden &&
      state.offlineCurrentlyPlaying == null &&
      state.currentlyPlaying != null &&
      _samePlaybackSource(video, state.currentlyPlaying!);

  void _deferWatchDetails(Video source, WatchDetailsLoader load,
      {int? queueRevision}) {
    _watchDetails = (
      generation: _videoSwitchGeneration,
      queueRevision: queueRevision,
      source: source,
      load: load,
    );
  }

  void _loadWatchDetailsAfterProgress() {
    final pending = _watchDetails;
    if (pending == null) return;
    _watchDetails = null;
    bool current() =>
        !state.isAudio &&
        pending.generation == _videoSwitchGeneration &&
        _currentPlaybackSource(pending.source);
    if (!current()) return;
    unawaited(() async {
      try {
        final details = await pending.load(isCurrent: current);
        if (details == null ||
            details.videoId != pending.source.videoId ||
            !current()) {
          return;
        }
        final queueUnedited = pending.queueRevision == _musicQueueRevision;
        final active =
            state.currentlyPlaying!.withDeferredWatchDetails(details);
        emit(state.copyWith(currentlyPlaying: active, videos: [
          for (final video in state.videos)
            if (playbackQueueId(video) == playbackQueueId(active))
              video.withDeferredWatchDetails(details)
            else
              video,
        ]));
        if (queueUnedited) {
          queueVideos(watchQueueSuggestions(details, settings.state,
              profileId: _profileDatabase.profileId));
        }
      } catch (error) {
        log.fine('Could not update Watch details (${error.runtimeType})');
      }
    }());
  }

  bool _reservePlaybackInstanceFallback(Video video) {
    final attempt = (_videoSwitchGeneration, playbackQueueId(video));
    if (_playbackInstanceFallbackAttempt == attempt) return false;
    _playbackInstanceFallbackAttempt = attempt;
    return true;
  }

  Future<Video?> _loadPlaybackInstanceFallback(Video video,
      {required bool Function() isCurrent,
      required bool Function(Video) reserve,
      MissingMusicPlaybackRecovery? missingMusic}) async {
    final database = db;
    final profile = database.profileId;
    final proxy = NetworkProxy.instance.config;
    final route = video.playbackConnection ?? video.backendPlayback;
    final plan = route?.activityRoute;
    bool current() =>
        !isClosed &&
        !_isDisposing &&
        !_switchingProfile &&
        identical(db, database) &&
        database.profileId == profile &&
        !NetworkProxy.instance.isChanging &&
        identical(NetworkProxy.instance.config, proxy) &&
        isCurrent();
    if (!current() ||
        !supportsPlaybackBackup(video) ||
        !isKnownPublicRecording(video) ||
        (plan == null
            ? route?.isInstanceFallback == true ||
                InstanceActivityPreferences.preference(
                        database,
                        video.musicMetadata == null
                            ? InstanceActivity.video
                            : InstanceActivity.music)
                    .backups
                    .isEmpty ||
                !reserve(video)
            : !plan.hasBackups)) {
      return null;
    }
    try {
      final fallback = await _withDecoderNetworkObservation(
          current,
          () => service.fetchPlaybackInstanceFallback(video,
              isCurrent: current, missingMusic: missingMusic));
      return current() ? fallback : null;
    } catch (error) {
      if (current()) {
        if (error is PlaybackNetworkOffline ||
            error is PlaybackNetworkRecoveryInProgress) {
          rethrow;
        }
        if (missingMusic?.hasUnconfirmedRoute == false &&
            isUnavailableMusicVideo(error)) {
          rethrow;
        }
        log.fine('Playback instance fallback failed (${error.runtimeType})');
      }
      return null;
    }
  }

  Future<Video?> tryPlaybackInstanceFallback(Video original,
      {required bool Function() isCurrent,
      MissingMusicPlaybackRecovery? missingMusic}) {
    if (_playlistKeepsPlaybackOnOrigin(playbackQueueId(original))) {
      return Future.value();
    }
    final audio = state.isAudio;
    final parent = state.currentlyPlaying;
    final route = original.playbackConnection ?? original.backendPlayback;
    final parentPlan =
        (parent?.playbackConnection ?? parent?.backendPlayback)?.activityRoute;
    final sameAttempt = parent != null &&
        parentPlan != null &&
        identical(parentPlan, route?.activityRoute) &&
        parent.videoId == original.videoId &&
        playbackQueueId(parent) == playbackQueueId(original);
    return duringMusicStartup(
        original,
        () => _loadPlaybackInstanceFallback(original,
            isCurrent: () =>
                state.isAudio == audio &&
                !_playlistKeepsPlaybackOnOrigin(playbackQueueId(original)) &&
                _currentPlaybackSource(sameAttempt ? parent : original) &&
                isCurrent(),
            reserve: _reservePlaybackInstanceFallback,
            missingMusic: missingMusic));
  }

  bool commitPlaybackInstanceFallback(Video previous, Video fallback) {
    final route = fallback.playbackConnection;
    if (!_currentPlaybackSource(previous) ||
        _playlistKeepsPlaybackOnOrigin(playbackQueueId(previous)) ||
        playbackQueueId(previous) != playbackQueueId(fallback) ||
        previous.videoId != fallback.videoId ||
        route == null ||
        !route.isInstanceFallback) {
      return false;
    }
    if (!route.isAdmitted(db)) {
      return false;
    }
    _clearBackendProgress();
    _clearPlaybackRecovery();
    emit(state.copyWith(
        currentlyPlaying: fallback,
        requestedBackend: null,
        backendRecovery: null));
    return true;
  }

  bool _currentWatchManifestSource(Video video) =>
      (video.musicMetadata == null ||
          _watchSelectionGeneration == _videoSwitchGeneration) &&
      video.explicitMusicDownload == null &&
      !video.downloadPlaybackOnly &&
      !_sessionTransitionPending &&
      db.profileId == _profileDatabase.profileId &&
      _currentPlaybackSource(video);

  bool _currentWatchAudioSource(Video video) =>
      video.liveNow != true && _currentWatchManifestSource(video);

  WatchAudioPreference? watchAudioPreferenceFor(Video video) {
    if (!_currentWatchAudioSource(video)) return null;
    final sameOccurrence = _watchAudioGeneration == _videoSwitchGeneration;
    return (
      trackId: sameOccurrence && _watchUnidentifiedChoice
          ? _requestedWatchAudioTrack
          : (sameOccurrence ? _requestedWatchAudioTrack : null) ??
              savedWatchAudioTrackId ??
              (sameOccurrence ? _effectiveWatchAudioTrack : null),
      progressiveUrl: sameOccurrence ? _watchProgressiveUrl : null,
    );
  }

  String? get savedWatchAudioTrackId {
    final id =
        _profileDatabase.getSettings(watchAudioTrackSetting)?.value.trim();
    return id == null || id.isEmpty ? null : id;
  }

  bool get hasLocalWatchAudioChoice =>
      _watchAudioGeneration == _videoSwitchGeneration &&
      _watchUnidentifiedChoice;

  bool get watchAudioPreferenceIsOriginal =>
      savedWatchAudioTrackId == watchOriginalAudioPreference;

  String? get watchAudioPreferenceId => savedWatchAudioTrackId;

  String? get savedWatchAudioLabel =>
      _profileDatabase.getSettings(watchAudioTrackLabelSetting)?.value;

  Future<void> saveWatchAudioChoice(Video video, String? trackId,
      {String? label}) async {
    if (!_currentWatchAudioSource(video)) return;
    final id = trackId?.trim();
    if (id != null && id.isEmpty) return;
    _ownWatchAudioGeneration();
    _watchUnidentifiedChoice = false;
    _requestedWatchAudioTrack = id;
    if (watchAudioIsLocalId(id)) {
      _watchUnidentifiedChoice = true;
      return;
    }
    if (id == null) {
      _effectiveWatchAudioTrack = null;
      _watchProgressiveUrl = null;
    }
    // The admitted manifest remains usable when Listen changes its preference.
    // Its selected track is refreshed from the decoder's confirmed group.

    await _profileDatabase.saveSettings([
      SettingsValue(watchAudioTrackSetting, id ?? ''),
      SettingsValue(
          watchAudioTrackLabelSetting, id == null ? '' : label?.trim() ?? ''),
    ]);
  }

  void _ownWatchAudioGeneration() {
    if (_watchAudioGeneration == _videoSwitchGeneration) return;
    _watchAudioGeneration = _videoSwitchGeneration;
    _requestedWatchAudioTrack = null;
    _effectiveWatchAudioTrack = null;
    _watchProgressiveUrl = null;
    _watchManifest = null;
    _watchUnidentifiedChoice = false;
  }

  /// Retain the mounted track for returning to Video on this occurrence.
  void rememberWatchAudioTrack(Video video, String? trackId) {
    if (!state.isAudio || !_currentWatchAudioSource(video)) return;
    _ownWatchAudioGeneration();
    if (_watchManifest?.source.trackId != trackId) {
      _watchManifest = null;
    }
    _effectiveWatchAudioTrack = trackId;
  }

  /// Keep exact muxed bytes available for the mode switch when the provider
  /// cannot identify the audio track. These URLs live only in this player.
  void rememberWatchProgressiveAudio(Video video, String url, String? trackId) {
    if (state.isAudio || !_currentWatchAudioSource(video)) return;
    _ownWatchAudioGeneration();
    _effectiveWatchAudioTrack = trackId;
    _watchProgressiveUrl = url;
    _watchManifest = null;
    _watchUnidentifiedChoice = false;
  }

  void rememberWatchManifestAudio(Video video, WatchManifestSource source,
      {bool selectedByUser = false}) {
    if (state.isAudio || !_currentPlaybackSource(video)) return;
    if (!_isMusicHistoryEntry(video)) {
      _watchSelectionGeneration = _videoSwitchGeneration;
    }
    if (!_currentWatchManifestSource(video)) return;
    _ownWatchAudioGeneration();
    _watchProgressiveUrl = null;
    _watchManifest = (video: video, source: source);
    _effectiveWatchAudioTrack = source.trackId;
    if (selectedByUser) {
      _watchUnidentifiedChoice =
          source.trackId == null || watchAudioIsLocalId(source.trackId);
      if (_watchUnidentifiedChoice) _requestedWatchAudioTrack = source.trackId;
    }
  }

  void rememberListenManifestAudio(Video video, WatchManifestSource source) {
    if (!state.isAudio || !_currentWatchManifestSource(video)) return;
    _ownWatchAudioGeneration();
    _watchProgressiveUrl = null;
    _watchManifest = (video: video, source: source);
    _effectiveWatchAudioTrack = source.trackId;
  }

  WatchManifestSource? watchManifestFor(Video video) {
    final mounted = _watchManifest;
    if (!_currentWatchManifestSource(video) ||
        _watchAudioGeneration != _videoSwitchGeneration ||
        mounted == null ||
        !_samePlaybackSource(mounted.video, video) ||
        !identical(mounted.video.backendPlayback, video.backendPlayback) ||
        !identical(
            mounted.video.playbackConnection, video.playbackConnection)) {
      return null;
    }
    return mounted.source;
  }

  void _clearPlaybackRecovery({bool resetBudget = false}) {
    if (resetBudget) _playbackRecoveryBudget = PlaybackRecoveryBudget();
    _recoveringVideo = null;
    _recoveryProgressPosition = null;
    if (!isClosed && state.recoveringPlayback) {
      emit(state.copyWith(recoveringPlayback: false));
    }
  }

  bool _admitsPlaylistRecoveryRoute(Video video, BackendPlayback? route) {
    if (!_playlistKeepsPlaybackOnOrigin(playbackQueueId(video))) return true;
    final origin = _playlistLoader!.watchEntry(video).watchSource;
    return origin != null &&
        route != null &&
        !route.isInstanceFallback &&
        origin == WatchVideoAccount.fromServer(route.server) &&
        origin == WatchVideoAccount.fromServer(route.preferredServer);
  }

  Future<Video?> retryPlaybackBackend(Video video,
      {required bool Function() isCurrent,
      void Function(BackendPlayback)? onRetry,
      MissingMusicPlaybackRecovery? missingMusic}) {
    bool active() =>
        isCurrent() &&
        _admitsPlaylistRecoveryRoute(video, video.backendPlayback);
    if (!active()) return Future.value();
    return duringMusicStartup(
        video,
        () => _withDecoderNetworkObservation(
            active,
            () => service.retryVideoBackend(video,
                isCurrent: active,
                onRetry: onRetry,
                missingMusic: missingMusic)));
  }

  Future<Video> _playlistRefreshSource(Video video,
      {required bool Function() isCurrent}) async {
    if (!_playlistKeepsPlaybackOnOrigin(playbackQueueId(video))) return video;
    final scoped = _playlistLoader!.watchEntry(video);
    final connection = video.playbackConnection ?? video.backendPlayback;
    if (_admitsPlaylistRecoveryRoute(scoped, connection)) return scoped;
    final origin = scoped.watchSource?.resolve(db);
    if (origin == null || !isCurrent()) {
      throw StateError('The playlist’s original instance is unavailable.');
    }
    final activity = connection?.activityRoute?.activity ??
        (video.musicMetadata == null || !state.isAudio
            ? InstanceActivity.video
            : InstanceActivity.music);
    final route = await ActivityInstanceRoute.resolve(db, activity,
        publicContent: false, originatingAccount: origin);
    final source = BackendPlayback(route.primary,
        health: service.backendHealth,
        backendRetries: PlaybackInstanceFallback.backendRetries(route.owner),
        reliabilityOwner: route.owner,
        activityRoute: route);
    return _withoutPlaybackSource(scoped).copyWith(
        backendPlayback: route.primary.backendSelector == null ? null : source,
        playbackConnection: source);
  }

  /// Network handoff refresh owns the same effective route, without spending a
  /// backend or alternate-recording attempt.
  Future<Video> refreshNetworkHandoffPlayback(Video video,
      {required bool Function() isCurrent}) async {
    final route = video.playbackConnection ?? video.backendPlayback;
    final parent = state.currentlyPlaying;
    final generation = _videoSwitchGeneration;
    final staged = PlaybackNetworkMetadataScope.current;
    final parentRoute = parent?.playbackConnection ?? parent?.backendPlayback;
    final samePlan = parent != null &&
        route != null &&
        (route.activityRoute != null &&
                identical(route.activityRoute, parentRoute?.activityRoute) ||
            route.activityRoute == null &&
                route.isInstanceFallback &&
                route.preferredServer == parentRoute?.preferredServer) &&
        parent.videoId == video.videoId &&
        playbackQueueId(parent) == playbackQueueId(video);
    bool current() =>
        !isClosed &&
        !_isDisposing &&
        !_switchingProfile &&
        !NetworkProxy.instance.isChanging &&
        isCurrent() &&
        generation == _videoSwitchGeneration &&
        _admitsPlaylistRecoveryRoute(video, route) &&
        route?.isAdmitted(db) == true &&
        (_currentPlaybackSource(video) ||
            (samePlan && _currentPlaybackSource(parent)) ||
            (staged != null && staged.isCurrent()));
    if (!current()) throw StateError('The playback source changed.');
    final loaded =
        await service.refreshNetworkHandoffPlayback(video, isCurrent: current);
    if (!current()) throw StateError('The playback source changed.');
    final refreshed = loaded.preservingMusicMetadataFrom(video);
    if (_currentPlaybackSource(video)) {
      emit(state.copyWith(currentlyPlaying: refreshed));
    }
    return refreshed;
  }

  /// Refreshes only the admitted source for the current queue occurrence.
  /// Null means the shared automatic budget is exhausted; refusals throw.
  Future<Video?> refreshCurrentPlayback(Video video,
      {required bool Function() isCurrent}) async {
    if (video.playbackSourceId is MusicAlternateUpload ||
        video.explicitMusicDownload != null ||
        CachedMusicPlayback.of(video) != null) {
      return null;
    }
    if (!_currentPlaybackSource(video) || !isCurrent()) {
      throw StateError('The playback source changed.');
    }
    var pending = _playbackRefresh;
    if (pending != null && pending.generation == _videoSwitchGeneration) {
      if (!_samePlaybackSource(pending.video, video)) {
        throw StateError('Another playback recovery is in progress.');
      }
    } else {
      pending = _PlaybackRefreshRequest(video, _videoSwitchGeneration);
      _playbackRefresh = pending;
    }
    final request = pending;
    final first = request.observers.isEmpty;
    request.observers.add(isCurrent);
    if (first) {
      request.result =
          duringMusicStartup(video, () => _refreshCurrentPlayback(request))
              .whenComplete(() {
        if (identical(_playbackRefresh, request)) _playbackRefresh = null;
      });
    }
    try {
      final refreshed = await request.result;
      if (!isCurrent() || request.generation != _videoSwitchGeneration) {
        throw StateError('The playback source changed.');
      }
      return refreshed;
    } finally {
      request.observers.remove(isCurrent);
    }
  }

  Future<Video?> _refreshCurrentPlayback(
      _PlaybackRefreshRequest request) async {
    final video = request.video;
    final database = db;
    final profile = database.profileId;
    var source = video;
    BackendPlayback? route() =>
        source.playbackConnection ?? source.backendPlayback;
    bool active() =>
        request.generation == _videoSwitchGeneration &&
        request.active &&
        identical(db, database) &&
        database.profileId == profile &&
        !NetworkProxy.instance.isChanging &&
        _currentPlaybackSource(video);
    bool sourceCurrent() =>
        active() && _admitsPlaylistRecoveryRoute(source, route());
    Future<void> check() async {
      final connection = route();
      if (connection == null ||
          !sourceCurrent() ||
          !(connection.activityRoute != null
              ? connection.isAdmitted(database)
              : connection.matchesPlaybackConnection(
                  database, await database.getCurrentlySelectedServer())) ||
          !sourceCurrent()) {
        throw StateError('The playback connection changed.');
      }
    }

    try {
      source = await _playlistRefreshSource(source, isCurrent: active);
      await check();
      if (isAutomaticMusicFile(source)) {
        final remote = await _withDecoderNetworkObservation(sourceCurrent,
            () => _loadAfterMusicFileFailure(source, sourceCurrent));
        await check();
        if (remote == null ||
            remote.videoId != video.videoId ||
            remote.downloadPlaybackOnly ||
            remote.playbackConnection == null) {
          throw StateError('The online song could not be opened.');
        }
        emit(state.copyWith(currentlyPlaying: remote));
        return remote;
      }
      if (_playbackRecoveryBudget.hasRemaining &&
          route()?.activityRoute?.canRetrySameInstance == false) {
        throw const BackendPlaybackFailure();
      }
      while (true) {
        final delay = _playbackRecoveryBudget.reserve();
        if (delay == null) {
          _clearPlaybackRecovery();
          return null;
        }
        _clearBackendProgress();
        _recoveringVideo = null;
        _recoveryProgressPosition = null;
        emit(state.copyWith(recoveringPlayback: true, backendRecovery: null));
        try {
          MusicStartupBudget.current?.checkRequestAfter(delay);
          await _waitForPlaybackRecovery(delay);
          source = await _playlistRefreshSource(source, isCurrent: active);
          await check();
          final loaded = await _withDecoderNetworkObservation(
              sourceCurrent,
              () => service.refreshPlaybackVideo(source,
                  isCurrent: sourceCurrent));
          await check();
          if (loaded.videoId != video.videoId ||
              loaded.playbackSourceId == null ||
              loaded.playbackConnection == null) {
            throw StateError('The refreshed playback source was not admitted.');
          }
          final current = state.currentlyPlaying!;
          final scoped =
              _playlistKeepsPlaybackOnOrigin(playbackQueueId(current))
                  ? _playlistLoader!.watchEntry(current)
                  : current;
          final refreshed = loaded.preservingMusicMetadataFrom(scoped);
          _recoveringVideo = refreshed;
          emit(state.copyWith(currentlyPlaying: refreshed));
          return refreshed;
        } catch (error) {
          await check();
          if (MusicStartupBudget.current?.retriedStalledOpening == true ||
              (source.musicMetadata != null &&
                  isUnavailableMusicVideo(error)) ||
              (MusicStartupBudget.current != null &&
                  source.playbackSourceId is PreparedMusicSource) ||
              !isPlaybackRefreshRetryable(error,
                  hasAlternate: source.backendPlayback?.canRetry == true) ||
              route()?.activityRoute?.canRetrySameInstance == false ||
              !_playbackRecoveryBudget.hasRemaining) {
            rethrow;
          }
        }
      }
    } catch (_) {
      if (request.generation == _videoSwitchGeneration) {
        _clearPlaybackRecovery();
      }
      rethrow;
    }
  }

  bool _isPlaybackRecoverySource(Video video) {
    final recovering = _recoveringVideo;
    if (!state.recoveringPlayback ||
        recovering == null ||
        !_samePlaybackSource(recovering, video) ||
        !_currentPlaybackSource(video) ||
        NetworkProxy.instance.isChanging) {
      return false;
    }
    final route = video.playbackConnection ?? video.backendPlayback;
    return route?.isAdmitted(db) == true;
  }

  void reportPlaybackRecoveryReady(Video video, {required bool playing}) {
    if (!playing && _isPlaybackRecoverySource(video)) _clearPlaybackRecovery();
  }

  void reportPlaybackRecoveryProgress(Video video, Duration position,
      {required bool playing}) {
    if (!_isPlaybackRecoverySource(video)) return;
    if (!playing) {
      _recoveryProgressPosition = null;
      return;
    }
    final previous = _recoveryProgressPosition;
    if (previous == null || position < previous) {
      _recoveryProgressPosition = position;
      return;
    }
    if (position - previous >= const Duration(milliseconds: 250)) {
      _clearPlaybackRecovery();
    }
  }

  /// Called only after a native source has initialized. A paused source is ready,
  /// but it has not proved that playback resumed.
  void reportBackendPlaybackReady(String videoId, BackendPlayback? request,
      {required bool playing}) {
    if (!_isRecoveryAttempt(videoId, request) || playing) return;
    final recovery = state.backendRecovery!;
    if (recovery.phase != BackendRecoveryPhase.trying) return;
    _backendProgressPosition = null;
    emit(state.copyWith(
        backendRecovery: recovery.withPhase(BackendRecoveryPhase.ready)));
  }

  /// Native playing samples, not metadata, seek, or generic ready events, prove
  /// recovery. Two advancing samples avoid a resume seek being called success.
  void reportBackendPlaybackProgress(
      String videoId, BackendPlayback? request, Duration position,
      {required bool playing}) {
    if (!_isRecoveryAttempt(videoId, request)) return;
    final recovery = state.backendRecovery!;
    if (recovery.phase != BackendRecoveryPhase.trying &&
        recovery.phase != BackendRecoveryPhase.ready) {
      return;
    }
    if (!playing) {
      _backendProgressPosition = null;
      return;
    }
    if (recovery.phase == BackendRecoveryPhase.ready) {
      emit(state.copyWith(
          backendRecovery: recovery.withPhase(BackendRecoveryPhase.trying)));
    }
    final previous = _backendProgressPosition;
    if (previous == null || position < previous) {
      _backendProgressPosition = position;
      return;
    }
    if (position - previous < const Duration(milliseconds: 250)) return;
    final succeeded = recovery.withPhase(BackendRecoveryPhase.succeeded);
    emit(state.copyWith(backendRecovery: succeeded));
    _backendSuccessTimer?.cancel();
    _backendSuccessTimer = Timer(const Duration(seconds: 4), () {
      if (!isClosed && identical(state.backendRecovery, succeeded)) {
        emit(state.copyWith(backendRecovery: null));
      }
    });
  }

  Video? get _learningVideo {
    final online = state.currentlyPlaying;
    if (online != null) {
      return isLocalMusicPlaybackId(online.videoId) ? null : online;
    }
    final offline = state.offlineCurrentlyPlaying;
    return offline == null || isLocalMusicPlaybackId(offline.videoId)
        ? null
        : Video(
            videoId: offline.videoId,
            title: offline.title,
            author: offline.author,
            lengthSeconds: offline.lengthSeconds,
            musicMetadata: offline.musicMetadata);
  }

  void _beginLearning(Video? video,
      {bool selectedByUser = false, MusicPlaybackSource? musicSource}) {
    if (_learningOccurrenceExcluded ||
        _switchingProfile ||
        _isDisposing ||
        NetworkProxy.instance.isChanging) {
      return;
    }
    final offline = state.offlineCurrentlyPlaying;
    final id = offline?.videoId ?? state.currentlyPlaying?.videoId;
    final device = state.isAudio && isLocalMusicPlaybackId(id)
        ? _authorizedLocalTrack(id!)
        : null;
    final verifiedFile = offline != null
        ? device?.uri == offline.storageUri
        : id != null && devicePlaylistFileProof(localMusicTrackId(id)) != null;
    final tags = device != null &&
            verifiedFile &&
            !_profileDatabase.musicHistoryRecordingPaused
        ? device.genres
        : const <String>[];
    final genre = tags
        .map((tag) => tag.trim().toLowerCase())
        .where(musicExploreGenres.contains)
        .firstOrNull;
    if (video == null && genre == null) {
      _learningPlayback = null;
      return;
    }
    final domain = video == null || video.musicMetadata != null
        ? RecommendationDomain.music
        : RecommendationDomain.video;
    final recommendations = _recommendations;
    final previous = _learningPlayback;
    // The playlist choice applies from the next listen. A pause or backend
    // retry keeps the current occurrence's decision and consumption clock.
    final source = _musicRecommendationSources[state.currentQueueId];
    if (previous == null && source != null) {
      _learningOccurrenceExcluded =
          isMusicPlaylistRecommendationExcluded(_profileDatabase, source);
      if (_learningOccurrenceExcluded) return;
    }
    final upload = video?.playbackSourceId;
    final performance =
        upload is MusicAlternateUpload && !upload.sameRecording ? upload : null;
    final creditedId = performance?.upload.videoId ?? video?.videoId;
    final sameQueueEntry = previous != null &&
        previous.occurrence == state.currentQueueId &&
        previous.deviceGenre == genre &&
        (genre == null ||
            previous.historyPrivacyRevision ==
                db_progress.musicHistoryPrivacyRevision.value) &&
        previous.domain == domain;
    final sameOccurrence =
        sameQueueEntry && previous.activeRecordingId == creditedId;
    // An equivalent upload keeps its clock. A new performance in the same
    // queue slot closes the outgoing recording at its last decoder sample.
    if (sameQueueEntry &&
        previous.generation == recommendations.generation(domain)) {
      if (sameOccurrence) return;
      if (performance != null &&
          previous.video != null &&
          video != null &&
          _sameReleaseRecording(previous.video!, video.soundingMusicVersion)) {
        previous.activeRecordingId = creditedId;
        return;
      }
      unawaited(_finishLearning());
    }
    final requestedMusicSong =
        performance == null ? null : performance.original ?? video;
    if (performance != null && video != null) {
      video = video.soundingMusicVersion;
      musicSource = performance.userSelected
          ? MusicPlaybackSource.selected
          : MusicPlaybackSource.autoplay;
    }
    final duration = genre != null
        ? localMusicCueDuration(device) ??
            Duration(milliseconds: device!.durationMs)
        : Duration(seconds: video?.lengthSeconds ?? 0);
    _learningPlayback = _RecommendationPlayback(
        video,
        domain,
        recommendations,
        '${DateTime.now().microsecondsSinceEpoch}-${identityHashCode(this)}-${++_learningSequence}',
        selectedByUser && domain == RecommendationDomain.video,
        duration,
        state.currentQueueId,
        requestedMusicSong: requestedMusicSong,
        deviceGenre: genre,
        deviceRecordingId: device == null
            ? null
            : devicePlaylistVideo(device)?.videoId ?? device.playbackId,
        playlistKey: source,
        musicSource:
            musicSource ?? (sameOccurrence ? previous.musicSource : null));
  }

  void _observePlaybackClocks(MediaEvent event) {
    if (event.state == MediaState.error ||
        event.type == MediaEventType.seek ||
        event.type == MediaEventType.backendRetry) {
      _learningPlayback?.musicSkipEligible = false;
    }
    if (event.type == MediaEventType.playbackSample &&
        event.value is Duration) {
      if (_sessionTransitionPending) return;
      // A reset or pause/resume of learning starts a fresh clock. Consumption
      // accumulated before that privacy decision cannot reappear afterward.
      _beginLearning(_learningVideo);
      if (event.state == MediaState.playing &&
          requestedPlaying &&
          !playbackInterrupted) {
        final position = event.value as Duration;
        final now = _learningTimeMicroseconds?.call() ??
            _learningTime.elapsedMicroseconds;
        _learningPlayback?.clock.sample(position, now, speed: state.speed);
        _recordConfirmedWatchClick();
        _checkpointLearning();
        final listening = _musicListeningPlayback;
        if (_sessionTransitionPending) {
          listening?.clock.interrupt();
        } else if (listening != null) {
          listening.clock.sample(position, now, speed: state.speed);
          unawaited(
              listening.checkpoint(interval: _playbackCheckpointInterval));
        }
      } else {
        _interruptPlaybackClocks();
      }
    } else if (event.type != MediaEventType.progress &&
        (event.state != MediaState.playing ||
            event.type == MediaEventType.pause ||
            event.type == MediaEventType.seek ||
            event.type == MediaEventType.speedChanged ||
            event.type == MediaEventType.backendRetry)) {
      _interruptPlaybackClocks();
      if (event.type == MediaEventType.pause) _checkpointPlayback();
    }
  }

  void _interruptPlaybackClocks() {
    _learningPlayback?.clock.interrupt();
    _musicListeningPlayback?.clock.interrupt();
  }

  void _checkpointPlayback() {
    _checkpointLearning(force: true);
    unawaited(_musicListeningPlayback?.checkpoint(interval: Duration.zero));
  }

  Future<void> _finishMusicListening() {
    final listening = _musicListeningPlayback;
    _musicListeningPlayback = null;
    final previous = _musicListeningFinish;
    if (listening == null) return previous ?? Future<void>.value();
    final checkpoint = listening.checkpoint(interval: Duration.zero);
    final pending = Future.wait([
      if (previous != null) previous,
      listening.started,
      if (checkpoint != null) checkpoint,
    ]).then((_) => listening.write.cancel());
    _musicListeningFinish = pending;
    unawaited(pending.whenComplete(() {
      if (identical(_musicListeningFinish, pending)) {
        _musicListeningFinish = null;
      }
    }));
    return pending;
  }

  void _recordConfirmedWatchClick() {
    final occurrence = _learningPlayback;
    final video = occurrence?.video;
    if (occurrence == null ||
        video == null ||
        !occurrence.clickPending ||
        occurrence.clock.played <= Duration.zero) {
      return;
    }
    occurrence.clickPending = false;
    unawaited(occurrence.service
        .recordVideoClick(video,
            occurrenceId: occurrence.id,
            expectedGeneration: occurrence.generation)
        .catchError((Object error) {
      log.fine('Could not record local watch selection', error);
    }));
  }

  void _checkpointLearning({bool force = false}) {
    final session = _learningPlayback;
    final video = session?.video;
    if (session == null || video == null) return;
    final played = session.clock.played;
    if (played <= session.lastCheckpoint ||
        (!force &&
            played - session.lastCheckpoint < _playbackCheckpointInterval)) {
      return;
    }
    final previous = session.lastCheckpoint;
    session.lastCheckpoint = played;
    unawaited(session.service
        .checkpointPlayback(video,
            domain: session.domain,
            requestedMusicSong: session.requestedMusicSong,
            played: played,
            duration: session.duration,
            sessionId: session.id,
            musicSource: session.musicSource,
            playlistKey: session.playlistKey,
            expectedGeneration: session.generation)
        .catchError((Object error) {
      if (session.lastCheckpoint == played) {
        session.lastCheckpoint = previous;
      }
      log.fine('Could not checkpoint local playback learning');
    }));
  }

  void _recoverLearning() {
    unawaited(_recommendations.recoverPlayback().catchError((Object error) {
      log.fine('Could not recover local playback learning');
    }));
  }

  Future<void> _finishLearning({bool skipped = false, bool completed = false}) {
    final session = _learningPlayback;
    _learningPlayback = null;
    _learningOccurrenceExcluded = false;
    if (session == null) return _learningWrite ?? Future<void>.value();
    final played = session.clock.played;
    final intentionalSkip = skipped &&
        (session.domain == RecommendationDomain.video ||
            session.musicSkipEligible);
    final write = (_learningWrite ?? Future<void>.value()).then((_) async {
      try {
        if (session.video case final video?) {
          await session.service.recordPlayback(video,
              domain: session.domain,
              requestedMusicSong: session.requestedMusicSong,
              played: played,
              duration: session.duration,
              sessionId: session.id,
              musicSource: session.musicSource,
              playlistKey: session.playlistKey,
              expectedGeneration: session.generation,
              skipped: intentionalSkip,
              completed: completed);
        } else if (session.deviceGenre case final genre?) {
          await session.service.recordDeviceMusicGenre(genre,
              played: played,
              duration: session.duration,
              source: session.musicSource,
              recordingId: session.deviceRecordingId,
              playlistKey: session.playlistKey,
              sessionId: session.id,
              expectedGeneration: session.generation,
              historyPrivacyRevision: session.historyPrivacyRevision);
        }
      } catch (_) {
        // Recommendation persistence is optional and cannot interrupt media.
        log.fine('Could not save local listening preferences');
      }
    });
    _learningWrite = write;
    unawaited(write.whenComplete(() {
      if (identical(_learningWrite, write)) _learningWrite = null;
    }));
    return write;
  }

  final _watchSyncClock = Stopwatch()..start();
  int? _watchSyncGeneration;
  int? _completedPlaybackGeneration;
  Duration? _lastWatchSync;

  void _saveWatchSync(Duration position,
      {bool force = false, bool completed = false}) {
    final current = state.currentlyPlaying ?? state.offlineCurrentlyPlaying;
    final id = _watchVideoId;
    final revision = _watchRevision;
    final length = state.currentlyPlaying?.lengthSeconds ??
        state.offlineCurrentlyPlaying?.lengthSeconds ??
        0;
    if (current == null ||
        id == null ||
        id != current.videoId ||
        revision == null ||
        _watchRepository == null ||
        state.isAudio && _isMusicEntry(current) ||
        state.hasEditedDownloadTimeline ||
        state.currentlyPlaying?.liveNow == true ||
        state.currentlyPlaying?.isUpcoming == true ||
        length <= 0) {
      return;
    }
    final elapsed = _watchSyncClock.elapsed;
    if (!force &&
        _watchSyncGeneration == _videoSwitchGeneration &&
        _lastWatchSync != null &&
        elapsed - _lastWatchSync! < const Duration(seconds: 15)) {
      return;
    }
    _watchSyncGeneration = _videoSwitchGeneration;
    _lastWatchSync = elapsed;
    unawaited(_watchRepository!
        .syncCheckpoint(id, revision, position.inMilliseconds, length * 1000,
            completed: completed)
        .catchError((Object _) {}));
  }

  void setEvent(MediaEvent event) {
    if (isClosed ||
        _isDisposing ||
        _switchingProfile ||
        state.isClosing ||
        activePodcast != null) return;
    // The previous decoder can still emit while replacement metadata loads.
    if (_backendSwitchPending &&
        event.type != MediaEventType.backendRetry &&
        event.type != MediaEventType.metadataRetry) {
      return;
    }
    final tap = _musicTap;
    if (tap != null && tap.openingGeneration == _videoSwitchGeneration) {
      if (event.state == MediaState.error) {
        final failure = _recordingFailureFor(event.value);
        if (failure != null) {
          tap.recordFailure(state.currentlyPlaying, failure);
        } else if (event.value case final PlaybackFailureReason reason
            when reason != PlaybackFailureReason.temporaryStreamFailure &&
                reason != PlaybackFailureReason.instanceUnavailable) {
          tap.failure = null;
          tap.refusedInstanceEntry = null;
        }
        _failMusicTap(tap);
      } else if (event.state == MediaState.ready) {
        _completeMusicTap(tap);
      }
    }
    if (event.state == MediaState.error) {
      final details = event.value;
      _releaseMusicStartupPriority(_mountedStartupBudget?.budget);
      musicTraceForCurrentSource?.finish(MusicPlaybackOutcome.failed,
          error: details is RecordingPlaybackFailure ? details.error : details);
    } else if (event.state == MediaState.completed) {
      _releaseMusicStartupPriority(_mountedStartupBudget?.budget);
      musicTraceForCurrentSource
          ?.finish(MusicPlaybackOutcome.endedWithoutProgress);
    }
    if (event.type == MediaEventType.playbackSample) {
      final rewind = _sponsorRewind;
      final measured = event.value;
      if (event.state == MediaState.playing &&
          measured is Duration &&
          !measured.isNegative &&
          _pendingModeSwitchSeek == null) {
        _rememberDecoderPosition(measured);
        if (measured > (state.startAt ?? Duration.zero)) {
          _loadWatchDetailsAfterProgress();
        }
      }
      if (rewind != null &&
          state.isAudio &&
          event.state == MediaState.playing &&
          measured is Duration &&
          measured.inMilliseconds > rewind.confirmedMs) {
        // Android can skip silence faster than wall time. Its seek-scoped
        // decoder sample confirms that later intervals really are reachable.
        _trackSponsorRewind(rewind.fromMs, measured.inMilliseconds);
      }
      _observePlaybackClocks(event);
      return;
    }
    if (event.state == MediaState.error ||
        event.state == MediaState.completed) {
      _retireDecoderPosition();
      invalidateSponsorReplay();
      _clearPlaybackRecovery();
      _mediaVolumePause = null;
    }
    if (event.type == MediaEventType.backendRetry) {
      _retireDecoderPosition();
    }
    if (event.state == MediaState.error || event.state == MediaState.idle) {
      _alternateReady.value = false;
      _clearVideoAutoplayCountdown();
    }
    final handoff = _musicHandoff;
    if (event.type == MediaEventType.play ||
        event.type == MediaEventType.pause ||
        event.state == MediaState.error ||
        event.state == MediaState.idle ||
        (event.state == MediaState.completed &&
            (_musicEndWait == _MusicEndWait.skipUnavailable ||
                (_musicEndWait == _MusicEndWait.manualSkip &&
                    !_waitingForPlaylist)))) {
      _musicEndWait = null;
    }
    if (event.state == MediaState.error ||
        ((event.type == MediaEventType.play ||
                event.type == MediaEventType.pause) &&
            handoff != null &&
            handoff.generation + 1 == _videoSwitchGeneration &&
            handoff.to == state.currentQueueId)) {
      // The incoming decoder has already consumed its transition. Rebuilding
      // it later in the same song must not trigger a second fade-in.
      _clearMusicHandoff();
    }
    if (event.state == MediaState.completed &&
        (state.backendRecovery?.phase == BackendRecoveryPhase.trying ||
            state.backendRecovery?.phase == BackendRecoveryPhase.ready)) {
      // A short restored tail can end before two native samples prove recovery.
      // End that attempt's notice without presenting unobserved success.
      _clearBackendProgress();
      emit(state.copyWith(backendRecovery: null));
    }
    if (event.state == MediaState.error && state.backendRecovery != null) {
      _clearBackendProgress();
      emit(state.copyWith(
          backendRecovery:
              state.backendRecovery!.withPhase(BackendRecoveryPhase.failed)));
    }
    if (event.type == MediaEventType.seek ||
        event.type == MediaEventType.pause) {
      _backendProgressPosition = null;
      _recoveryProgressPosition = null;
    }
    if (event.type == MediaEventType.seek) {
      _retireDecoderPosition();
      final pending = _pendingDecoderSeek;
      if (event is! DecoderSeekEvent &&
          pending?.generation == _progressGeneration &&
          pending?.position == event.value) {
        _pendingDecoderSeek = null;
      }
    }
    _observePlaybackClocks(event);
    if (event.state == MediaState.completed) {
      _completedPlaybackGeneration = _videoSwitchGeneration;
      _saveWatchSync(state.position, force: true, completed: true);
    } else if (event.type == MediaEventType.pause &&
        _completedPlaybackGeneration != _videoSwitchGeneration) {
      _saveWatchSync(state.position, force: true);
    } else if (event.type == MediaEventType.progress &&
        event.state == MediaState.playing &&
        state.isPlaying &&
        event.value is Duration) {
      final position = event.value as Duration;
      if (_completedPlaybackGeneration != _videoSwitchGeneration ||
          position.inSeconds < duration.inSeconds - 1) {
        _completedPlaybackGeneration = null;
        _saveWatchSync(position);
      }
    }
    handleMediaEvent(event);
    if (event.type == MediaEventType.progress) return;
    mapMediaEventToMediaHandler(event);

    // A control acknowledgement can arrive after the decoder failed. Keep
    // its new setting, but leave the error and Retry action on screen.
    if (state.mediaEvent.state == MediaState.error &&
        (event.state == MediaState.ready ||
            event.state == MediaState.playing) &&
        const {
          MediaEventType.seek,
          MediaEventType.volumeChanged,
          MediaEventType.speedChanged,
          MediaEventType.pitchChanged,
        }.contains(event.type)) {
      return;
    }
    emit(state.copyWith(
        mediaEvent: event, bufferedPosition: _bufferAfter(event)));
  }

  // Android receives the event before the matching PlayerState is emitted.
  Duration _bufferAfter(MediaEvent event) =>
      event.bufferedPositionAfter(state.bufferedPosition);

  void _clearMetadataRetry() {
    if (state.mediaEvent.type == MediaEventType.metadataRetry) {
      // Metadata may be ready while the native source is still initializing.
      emit(state.copyWith(
          mediaEvent: const MediaEvent(state: MediaState.loading)));
    }
  }

  @override
  void didChangeMetrics() {
    // PiP supplies the size of its floating window. Keep the ordinary player
    // orientation so restoring that window does not count as a rotation.
    if (isClosed || _isDisposing || state.isPip) return;
    if (_boundsAtPipExit != null) {
      final view = WidgetsBinding.instance.platformDispatcher.implicitView;
      if (view?.physicalSize == _boundsAtPipExit) return;
      _boundsAtPipExit = null;
    }
    _windowRevision++;
    _updateOrientation(getOrientation());
  }

  void _updateOrientation(Orientation orientation) {
    if (orientation == state.orientation) return;
    emit(state.copyWith(orientation: orientation));
    onOrientationChange(rotated: true);
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState lifecycle) {
    if (isClosed) return;
    if (lifecycle == AppLifecycleState.resumed) {
      // AudioService can outlive the Activity that held these parameters.
      unawaited(_updateAutoPip(state));
      if (!_switchingProfile && !isLocalMusicPlaybackId(state.currentQueueId)) {
        PlaybackSync.forDatabase(_profileDatabase)?.schedule();
        unawaited(service.syncHistory());
      }
    } else {
      _clearMusicSkipNotice();
      _runtimeAudio?.cancelColdMusicDecoder();
      _runtimeAudio?.cancelBrowseMusicAudio();
      _checkpointPlayback();
      unawaited(_saveSession(state));
      final podcast = activePodcast;
      if (podcast != null) unawaited(podcast.saveProgress());
    }
  }

  bool _autoPipEnabled(PlayerState snapshot) =>
      snapshot.hasVideo &&
      snapshot.isPlaying &&
      !snapshot.isAudio &&
      !snapshot.isHidden &&
      !snapshot.isClosing;

  double _pipAspectRatio(PlayerState snapshot) => snapshot.aspectRatio.isFinite
      ? snapshot.aspectRatio.clamp(0.42, 2.39)
      : 16 / 9;

  Future<void> _updateAutoPip(PlayerState snapshot,
      {bool disable = false}) async {
    if (_pip == null) return;
    try {
      await _pipChannel.invokeMethod<void>('configure', {
        'enabled': !disable && _autoPipEnabled(snapshot),
        'aspectRatio': _pipAspectRatio(snapshot),
      });
    } on MissingPluginException {
      // The background engine may currently have no Activity attached.
    } on PlatformException catch (error) {
      log.fine('Could not update picture-in-picture', error);
    }
  }

  void mapMediaEventToMediaHandler(MediaEvent event) {
    if (activePodcast != null) return;
    if (!isTv && event.type != MediaEventType.progress) {
      log.fine("Event state: ${event.state}, ${event.type}");
      final handoff = _musicHandoff;
      if (event.type == MediaEventType.play ||
          event.type == MediaEventType.pause ||
          event.state == MediaState.error ||
          event.state == MediaState.completed) {
        _finishAndroidMusicResumeStart();
      }
      final waitingForSong = (_androidResumeStarting ||
              _musicEndWait != null ||
              (handoff != null && settings.state.autoplayQueue)) &&
          state.isAudio &&
          !state.isHidden &&
          !state.isClosing &&
          shouldStartPlayback &&
          event.type != MediaEventType.pause &&
          event.state != MediaState.idle &&
          event.state != MediaState.error;
      // A buffered-position update does not mean the decoder finished buffering.
      // Keep Android's media service and CPU wake lock until the next song
      // starts, including intentional silence and source preparation.
      final processingState = waitingForSong
          ? AudioProcessingState.buffering
          : event.type == MediaEventType.bufferChanged
              ? mediaHandler.playbackState.value.processingState
              : const {
                    MediaState.idle: AudioProcessingState.idle,
                    MediaState.loading: AudioProcessingState.loading,
                    MediaState.buffering: AudioProcessingState.buffering,
                    MediaState.completed: AudioProcessingState.completed,
                  }[event.state] ??
                  AudioProcessingState.ready;
      final playing = waitingForSong ||
          (state.isPlaying &&
              shouldStartPlayback &&
              event.type != MediaEventType.pause &&
              event.state != MediaState.error &&
              processingState != AudioProcessingState.idle &&
              processingState != AudioProcessingState.completed);
      final carQueueId = mediaHandler.carQueueItemId(state.currentQueueId);
      final canSeek = canSeekCurrentMedia;
      final transport = _transportControls(
        state,
        playing
            ? const [MediaControl.pause, MediaControl.stop]
            : const [MediaControl.play, MediaControl.stop],
        canSeek: canSeek,
      );
      final controls = processingState == AudioProcessingState.idle
          ? transport
          : _musicControlsWithTransport(state, transport, playing: playing);
      final controlsQueue = _controlsMediaQueue(state);
      var playbackState = PlaybackState(
        controls: controls,
        systemActions: {
          if (canSeek) ...{
            MediaAction.seek,
            MediaAction.seekForward,
            MediaAction.seekBackward,
          },
          if (controlsQueue && _offersMediaShuffle(state))
            MediaAction.setShuffleMode,
          if (controlsQueue && !hasMusicRequestSuccessor)
            MediaAction.setRepeatMode,
          if (carQueueId != null) MediaAction.skipToQueueItem,
        },
        androidCompactActionIndices: androidCompactTransportIndices(controls),
        // Android uses a spinner for BUFFERING even when playing is false.
        // Publish PAUSED through ready/false so the lock screen offers Play.
        processingState:
            !playing && processingState == AudioProcessingState.buffering
                ? AudioProcessingState.ready
                : processingState,
        playing: playing,
        updatePosition: state.position,
        bufferedPosition: _bufferAfter(event),
        speed: state.speed,
        queueIndex: carQueueId ?? currentIndex,
        shuffleMode: controlsQueue
            ? _mediaShuffleMode(state)
            : AudioServiceShuffleMode.none,
        repeatMode: controlsQueue
            ? _queueRepeatMode.mediaMode
            : AudioServiceRepeatMode.none,
      );

      mediaHandler.playbackState.add(playbackState);
    }
  }

  void _bindMusicMediaActions(MediaItem? item) {
    _musicMediaTarget = null;
    if (item == null ||
        kIsWeb ||
        defaultTargetPlatform != TargetPlatform.android ||
        !state.isAudio) {
      return;
    }
    final entry = state.currentlyPlaying ?? state.offlineCurrentlyPlaying;
    if (entry == null || !_isMusicEntry(entry)) return;
    final library = LocalMusicLibrary.instance;
    final localTrack = localMusicTrackForPlayback(entry.videoId);
    final deviceId =
        localTrack == null ? null : devicePlaylistVideo(localTrack)?.videoId;
    if (isLocalMusicPlaybackId(entry.videoId) && deviceId == null) return;
    final deviceSelection = library.selectionId;
    final app = settings.appCubit;
    final profile = _profileDatabase.profileId;
    final session = app.state;
    final selectedService = service;
    final selectedCatalog = musicCatalogService;
    bool isCurrent() =>
        !isClosed &&
        !_isDisposing &&
        !_switchingProfile &&
        !app.isClosed &&
        !app.state.globalLoading &&
        !app.state.sessionRecoveryRequired &&
        app.state.profileId == profile &&
        app.state.sessionRevision == session.sessionRevision &&
        app.state.server == session.server &&
        identical(service, selectedService) &&
        identical(musicCatalogService, selectedCatalog) &&
        !NetworkProxy.instance.isChanging &&
        db.profileId == profile &&
        (deviceId == null ||
            (library.visibilityProfile == profile &&
                library.acceptsSessionSelection(deviceSelection) &&
                library.playlistTrackById(deviceId, visibleOnly: true) !=
                    null));
    if (!isCurrent()) return;
    final locale = parseSavedLocale(settings.state.locale) ??
        basicLocaleListResolution(
            WidgetsBinding.instance.platformDispatcher.locales,
            AppLocalizations.supportedLocales);
    final labels = lookupAppLocalizations(locale);
    final candidate = _musicLikeEntry(entry, localTrack);
    final likeSong = candidate == null
        ? null
        : MusicLibraryEntry.tryParseLikedSong(candidate.toJson());
    final radioSeed = entry is Video &&
            canUseOnlineMusicSong(entry) &&
            CachedMusicPlayback.of(entry) == null
        ? entry
        : null;
    _musicMediaTarget = (
      controls: MusicMediaControls(
        labels,
        _musicPlaybackLibrary,
        likeSong,
        canStartRadio: radioSeed != null,
      ),
      generation: _videoSwitchGeneration,
      request: (entry: entry, deviceTrack: localTrack, isCurrent: isCurrent),
      likeSong: likeSong,
      radio: radioSeed == null
          ? null
          : (
              seed: radioSeed,
              title: labels.musicRadioTitle(radioSeed.musicMetadata!.title)
            ),
    );
  }

  bool _hasCurrentMusicMediaTarget(PlayerState snapshot) {
    final target = _musicMediaTarget;
    return target != null &&
        _sessionOwner == this &&
        activePodcast == null &&
        snapshot.isAudio &&
        !snapshot.isHidden &&
        !snapshot.isClosing &&
        !_sessionTransitionPending &&
        !_backendSwitchPending &&
        target.generation == _videoSwitchGeneration &&
        playbackQueueId(target.request.entry) == snapshot.currentQueueId &&
        target.request.isCurrent();
  }

  List<MediaControl> _transportControls(
    PlayerState snapshot,
    List<MediaControl> primary, {
    required bool canSeek,
  }) =>
      [
        if (snapshot.hasQueue)
          MediaControl.skipToPrevious
        else if (canSeek)
          MediaControl.rewind,
        ...primary,
        if (snapshot.hasQueue || hasMusicRequestSuccessor)
          MediaControl.skipToNext
        else if (canSeek)
          MediaControl.fastForward,
      ];

  List<MediaControl> _musicControlsWithTransport(
    PlayerState snapshot,
    List<MediaControl> transport, {
    required bool playing,
  }) =>
      _hasCurrentMusicMediaTarget(snapshot)
          ? _musicMediaTarget!.controls.addTo(transport, playing: playing)
          : transport;

  static Future<void> dispatchMusicMediaAction(
      MediaHandler handler, String action) async {
    final owner = _sessionOwner;
    if (owner == null || owner._mediaSessionHandler != handler) return;
    final target = owner._musicMediaTarget;
    if (target == null) return;
    bool current() =>
        owner._musicMediaTarget?.controls == target.controls &&
        owner._hasCurrentMusicMediaTarget(owner.state) &&
        owner._mediaSessionHandler == handler;
    if (!current()) return;
    final control = handler.playbackState.value.controls
        .where((control) => control.customAction?.name == action)
        .firstOrNull;
    if (control == null) return;
    if (control == target.controls.save) {
      owner.musicMediaSave.request(target.request, control.label);
    } else if (control == target.controls.radio) {
      final radio = target.radio!;
      await owner.playMusicSongRadio(radio.seed,
          queueTitle: radio.title, isCurrent: current);
    } else {
      final like = target.controls.like;
      final song = target.likeSong;
      final library = owner._musicPlaybackLibrary;
      if (like == null ||
          control != like.control ||
          song == null ||
          library == null) {
        return;
      }
      try {
        await library.setSongLiked(song,
            liked: !like.liked,
            isCurrent: () => current() && target.controls.like == like);
      } catch (error, stackTrace) {
        log.warning('Could not update the media Like', error, stackTrace);
      }
    }
  }

  void _publishQueueNavigation(PlayerState snapshot) {
    final current = snapshot.currentQueueId;
    final handler = _mediaSessionHandler;
    final online = snapshot.currentlyPlaying;
    final mediaId = online != null &&
            !isLocalMusicPlaybackId(online.videoId) &&
            online.explicitMusicDownload == null
        ? online.videoId
        : current;
    if (handler == null || _sessionOwner != this || activePodcast != null) {
      return;
    }
    final music = _isMusicEntry(online ?? snapshot.offlineCurrentlyPlaying);
    if (!music ||
        snapshot.isHidden ||
        snapshot.isClosing ||
        !snapshot.isAudio ||
        !snapshot.hasVideo) {
      handler.clearCarQueue();
    }
    if (snapshot.isHidden ||
        snapshot.isClosing ||
        !snapshot.isAudio ||
        !snapshot.hasVideo ||
        handler.mediaItem.value?.id != mediaId) {
      return;
    }
    // Queue edits can happen while the decoder is paused and sends no events.
    // Keep the native transport state intact while refreshing its queue actions.
    final playback = handler.playbackState.value;
    final primary = [
      for (final control in playback.controls)
        if (control != MediaControl.rewind &&
            control != MediaControl.skipToPrevious &&
            control != MediaControl.fastForward &&
            control != MediaControl.skipToNext &&
            !isMusicMediaAction(control.customAction?.name ?? ''))
          control,
    ];
    final transport = primary.isEmpty
        ? primary
        : _transportControls(snapshot, primary, canSeek: canSeekCurrentMedia);
    final controls = transport.isEmpty ||
            playback.processingState == AudioProcessingState.idle
        ? transport
        : _musicControlsWithTransport(snapshot, transport,
            playing: playback.playing);
    final entries =
        snapshot.videos.isNotEmpty ? snapshot.videos : snapshot.offlineVideos;
    if (music) {
      _publishCarQueue(handler, snapshot, current);
    }
    final carQueueId = handler.carQueueItemId(current);
    final index = carQueueId ??
        entries.indexWhere((entry) => playbackQueueId(entry) == current);
    final actions = {
      ...playback.systemActions
          .where((action) => action != MediaAction.skipToQueueItem),
      if (carQueueId != null) MediaAction.skipToQueueItem,
    };
    if (index < 0 ||
        (index == playback.queueIndex &&
            listEquals(playback.controls, controls) &&
            setEquals(playback.systemActions, actions))) {
      return;
    }
    handler.playbackState.add(playback.copyWith(
      // Copying the state also resets the timestamp used to project progress.
      updatePosition: playback.position,
      controls: controls,
      androidCompactActionIndices: androidCompactTransportIndices(controls),
      systemActions: actions,
      queueIndex: index,
    ));
  }

  void _publishCarQueue(
    MediaHandler handler,
    PlayerState snapshot,
    String? current,
  ) {
    final owner = androidAutoQueueOwner;
    if (owner == null) return;
    final items = _musicQueueTimeline(snapshot).where(_isMusicEntry).toList();
    final active = items.indexWhere(
      (entry) => playbackQueueId(entry) == current,
    );
    if (active < 0) return;
    // Bound the media-session transaction while keeping the active row and
    // nearby items accessible even in a very large queue.
    final first = (active - 50).clamp(
      0,
      (items.length - 100).clamp(0, items.length),
    );
    handler.publishCarQueue(
        owner,
        [
          for (final entry in items.skip(first).take(100)) _carQueueRow(entry),
        ],
        musicQueueTitle ?? 'Music',
        current: current);
  }

  CarQueueRow _carQueueRow(IdedVideo entry) {
    final metadata = switch (entry) {
      Video() => entry.musicMetadata!,
      DownloadedVideo() => entry.musicMetadata!,
      _ =>
        throw ArgumentError('Only songs can be included in the music queue.'),
    };
    String label(String? value) =>
        String.fromCharCodes((value ?? '').runes.take(256));
    final occurrence = playbackQueueId(entry);
    return (
      occurrence: occurrence,
      item: MediaItem(
        id: 'car-queue:${sha256.convert(utf8.encode(occurrence))}',
        title: label(metadata.title),
        artist: label(metadata.artist),
        album: label(metadata.album),
      ),
    );
  }

  int? _currentIndex;
  int get currentIndex {
    final id = state.currentQueueId;
    if (id == null) return -1;
    return _currentIndex ??=
        (state.videos.isNotEmpty ? state.videos : state.offlineVideos)
            .indexWhere((entry) => playbackQueueId(entry) == id);
  }

  Future<MediaHandler> _initializeMediaHandler() async {
    final linux = !kIsWeb && defaultTargetPlatform == TargetPlatform.linux;
    final handler = await (_sharedMediaInitialization ??= AudioService.init(
      builder: () => MediaHandler(this),
      cacheManager: !kIsWeb && defaultTargetPlatform == TargetPlatform.android
          ? notificationArtworkCache.manager
          : null,
      config: AudioServiceConfig(
        androidNotificationChannelId:
            linux ? 'Videre' : 'com.github.dvbeckwitt.videre.channel.audio',
        androidNotificationChannelName: linux ? 'Videre' : 'Video playback',
        androidNotificationOngoing: true,
      ),
    ));
    if (!isClosed && !_isDisposing) attachMediaHandler(handler);
    return handler;
  }

  Future<void> onReady() async {
    _recoverLearning();
    var startupGeneration = _videoSwitchGeneration;
    bool startupActive() =>
        !_isDisposing &&
        !isClosed &&
        startupGeneration == _videoSwitchGeneration;
    final startVideos = state.videos;
    final startDownload = state.offlineVideos.firstOrNull;
    if (isTv &&
        !ownsAudioDecoder &&
        (startVideos.isNotEmpty ||
            startDownload != null ||
            _resumeOnReady ||
            _initialLocalMusic != null ||
            _initialOnDeviceMusic != null ||
            _initialMusicResult != null ||
            _initialMusicMix != null)) {
      // A TV Watch or route-owned Music player replaces the engine's Music
      // session. Release its native decoder before this route can start one.
      for (final previous in List.of(_runtimePlayers)) {
        if (previous.ownsAudioDecoder &&
            !previous.isClosed &&
            !previous._isDisposing &&
            (previous._musicTap != null ||
                previous._inMusicQueue && previous.state.hasVideo)) {
          if (!_initialFromMusic) {
            previous._suspendMusicForWatch(liveOnly: true);
          }
          await previous._stopForPodcastPlayback();
          if (!startupActive()) return;
        }
      }
    }
    final instanceSession = settings.appCubit.state.sessionRevision;
    if (startVideos.isEmpty &&
        startDownload == null &&
        _initialLocalMusic == null &&
        _initialOnDeviceMusic == null) {
      restoreSession();
    }
    emit(state.copyWith(
        orientation: getOrientation(),
        forwardStep: settings.state.skipStep,
        rewindStep: settings.state.skipStep));
    Future<void> configureAudioSession() async {
      final session = await AudioSession.instance;
      if (_isDisposing || isClosed) return;
      audioSession = session;
      await session.configure(const AudioSessionConfiguration(
        avAudioSessionCategory: AVAudioSessionCategory.playback,
        avAudioSessionCategoryOptions:
            AVAudioSessionCategoryOptions.allowBluetooth,
        androidAudioAttributes: AndroidAudioAttributes(
          contentType: AndroidAudioContentType.music,
          usage: AndroidAudioUsage.media,
        ),
      ));
    }

    MediaHandler? androidMediaHandler;
    if (!isTv && !kIsWeb && Platform.isAndroid) {
      // Binding the media service is independent of audio-session setup.
      // Initialize both before the first notification is needed. Only the
      // existing playback-state publisher can start the foreground service.
      await Future.wait([
        configureAudioSession(),
        _initializeMediaHandler().then((handler) {
          androidMediaHandler = handler;
        }),
      ]);
    } else {
      await configureAudioSession();
    }
    if (_isDisposing || isClosed) return;
    _interruptionSubscription =
        audioSession.interruptionEventStream.listen(handleAudioInterruption);
    if (!kIsWeb && Platform.isAndroid) {
      _bluetoothSettingsSubscription = _watchOutputPreference(
          (state) => state.musicResumeOnBluetoothReconnect,
          _watchBluetoothOutput);
      _mediaVolumeSubscription =
          FlutterVolumeController.addListener(handleMediaVolumeChange)
            ..onError((Object error) {
              log.fine('Media volume listener failed (${error.runtimeType})');
            });
    }
    WidgetsBinding.instance.addObserver(this);
    if (!isTv) {
      _becomingNoisySubscription = audioSession.becomingNoisyEventStream
          .listen((_) => handleBecomingNoisy());
      if (!kIsWeb && defaultTargetPlatform == TargetPlatform.android) {
        _wiredHeadsetSettingsSubscription = _watchOutputPreference(
            (state) => state.musicWiredHeadsetAutoplay, _watchWiredHeadset);
      }

      final handler = androidMediaHandler ?? await _initializeMediaHandler();
      if (_isDisposing || isClosed) return;
      mediaHandler = handler;
      if (handler.controller == this) {
        handler.refreshCarBrowser();
        _carBrowseSubscription =
            settings.appCubit.stream.listen((_) => handler.refreshCarBrowser());
      }
      BackButtonInterceptor.add(handleBackButton,
          name: 'miniPlayer', zIndex: 2, ifNotYetIntercepted: true);
    } else if (_initialMusicResult case final playResult?
        when startupActive()) {
      await _playInitialMusicTap(startVideos, () => playResult(this));
    } else if (_initialOnDeviceMusic != null && startupActive()) {
      await playOnDeviceMusic(_initialOnDeviceMusic,
          startIndex: _initialPlaylistIndex,
          queueTitle: _initialQueueTitle,
          songTap: _initialSongTap,
          collectionDetail: _initialCollectionDetail,
          retainQueueOrder: _retainInitialOnDeviceQueueOrder,
          isCurrent: _initialOnDeviceMusicIsCurrent);
    } else if (_initialLocalMusic != null && startupActive()) {
      await playLocalMusic(_initialLocalMusic,
          startIndex: _initialPlaylistIndex,
          queueTitle: _initialQueueTitle,
          songTap: _initialSongTap,
          collectionDetail: _initialCollectionDetail);
    } else if (startDownload != null && startupActive()) {
      final owned = db.profileId == startDownload.profileId &&
          _profileDatabase.profileId == startDownload.profileId;
      final download = owned
          ? _profileDatabase.getDownloadByVideoId(startDownload.videoId)
          : null;
      if (download == null ||
          download.profileId != startDownload.profileId ||
          download.accountId != startDownload.accountId ||
          !download.downloadComplete ||
          download.downloadFailed ||
          download.storageFailed ||
          download.authenticationRequired ||
          isLocalMusicPlaybackId(download.videoId)) {
        setEvent(const MediaEvent(state: MediaState.error));
      } else {
        await playOfflineVideos([download], fromMusic: _initialFromMusic);
      }
    } else if (_initialMusicCollection case final collection?
        when startVideos.isNotEmpty && startupActive()) {
      if (!collection.isCurrent()) {
        setEvent(const MediaEvent(state: MediaState.error));
        return;
      }
      await _playInitialMusicTap(
          startVideos,
          () => playMusicCollectionQueue(startVideos,
              queueTitle: collection.title,
              startIndex: collection.startIndex,
              isCurrent: collection.isCurrent,
              songTap: _initialSongTap,
              collectionDetail: _initialCollectionDetail,
              recommendationSources: collection.recommendationSources));
    } else if (_initialMusicMix case final startMix? when startupActive()) {
      await startInitialMusicMix(startMix);
    } else if (_initialPlaybackInstance case final instance?
        when startVideos.isNotEmpty &&
            (_initialPlaylistReference != null || startVideos.length == 1) &&
            startupActive()) {
      setEvent(const MediaEvent(state: MediaState.loading));
      try {
        bool current() =>
            settings.appCubit.state.sessionRevision == instanceSession;
        final generation = playbackInstanceChoiceGeneration;
        if (_initialPlaylistReference case final reference?) {
          await playPlaylistOnInstance(startVideos, instance,
              reference: reference,
              startIndex: _initialPlaylistIndex,
              expectedGeneration: generation,
              audio: _initialPlaylistAudio,
              startAt: state.startAt,
              playlistLoader: _initialPlaylistLoader,
              continueMix: _initialMixContinuation,
              isCurrent: current);
        } else {
          await playVideoOnInstance(startVideos.single, instance,
              expectedGeneration: generation, isCurrent: current);
        }
      } catch (_) {
        // The TV player reports an unsuccessful initial choice in place.
      }
      if (!isClosed &&
          !_isDisposing &&
          !state.hasVideo &&
          state.mediaEvent.state == MediaState.loading) {
        setEvent(const MediaEvent(state: MediaState.error));
      }
    } else if (startVideos.isNotEmpty && startupActive()) {
      final reference = _initialPlaylistReference;
      final origin = _initialMusicCardOrigin;
      final startIndex =
          _initialPlaylistIndex == 0 ? null : _initialPlaylistIndex;
      final position = state.startAt;
      Future<void> startPlayback() {
        if (reference != null) {
          return playPlaylist(startVideos,
              fromMusic: _initialFromMusic,
              songTap: _initialSongTap,
              collectionDetail: _initialCollectionDetail,
              reference: reference,
              startIndex: _initialPlaylistIndex,
              startAt: position,
              audio: _initialPlaylistAudio,
              skipUnavailableOnStart: _skipUnavailableOnStart,
              shuffleOnce: _initialPlaylistShuffleOnce,
              playlistLoader: _initialPlaylistLoader,
              continueMix: _initialMixContinuation);
        }
        if (origin != null) {
          return playMusicFromCard(startVideos,
              origin: origin,
              songTap: _initialSongTap,
              collectionDetail: _initialCollectionDetail,
              startAt: position,
              queueTitle: _initialQueueTitle,
              recommendationSource: _initialRecommendationSource,
              startIndex: startIndex);
        }
        return playVideo(startVideos,
            fromMusic: _initialFromMusic,
            songTap: _initialSongTap,
            collectionDetail: _initialCollectionDetail,
            startAt: position,
            queueTitle: _initialQueueTitle,
            recommendationSource: _initialRecommendationSource,
            startIndex: startIndex);
      }

      final switching = _playInitialMusicTap(startVideos, startPlayback);
      startupGeneration = _videoSwitchGeneration;
      await switching;
      if (!startupActive()) return;
    }
    // Stop and newer play requests can arrive while native services initialize.
    // Finish that setup for future explicit playback, but discard stale autoplay.
    if (_resumeOnReady && startupActive()) await resumeSession();
  }

  Future<void> _playInitialMusicTap(
      List<Video> videos, Future<void> Function() play) {
    final index = _initialPlaylistIndex;
    final video = index < 0 ? null : videos.elementAtOrNull(index);
    if (!_initialFromMusic ||
        !_initialSongTap ||
        video == null ||
        video.musicMetadata == null ||
        isLocalMusicPlaybackId(video.videoId)) {
      return play();
    }
    return selectMusicOccurrence(
        MusicSelectionOccurrence(
            source: this,
            id: index,
            title: video.musicMetadata!.title,
            entry: video),
        (_) => play());
  }

  Future<void> startInitialMusicMix(
      Future<bool?> Function(PlayerCubit) startMix) async {
    final occurrence = playbackOccurrenceRevision;
    setEvent(const MediaEvent(state: MediaState.loading));
    if (await startMix(this) != true &&
        !isClosed &&
        !_isDisposing &&
        !state.isClosing &&
        playbackOccurrenceRevision == occurrence) {
      setEvent(const MediaEvent(state: MediaState.error));
    }
  }

  void handleMediaEvent(MediaEvent event,
      {bool nativeMusicBoundary = false, Video? nativeCachedEntry}) {
    switch (event.state) {
      case MediaState.completed:
        // A repeated EOF cannot restart a pause or advance a second entry.
        if (_hasPendingMusicHandoff ||
            (_waitingForPlaylist &&
                _musicEndWait == _MusicEndWait.manualSkip) ||
            (!state.isAudio &&
                _videoAutoplayEndedGeneration == _videoSwitchGeneration)) {
          return;
        }
        final stopAtEnd = (_sleepAtEndQueueId != null &&
                _sleepAtEndQueueId == state.currentQueueId) ||
            _countFinishedSleepTrack();
        final allowHandoff = !stopAtEnd && _hasAutomaticAudioIntent;
        // Queue mutations during the handoff reset rolling preparation. Keep
        // the failures known at EOF until this advance consumes the queue.
        _failedMusicPreparationsAtEnd = allowHandoff && _hasAutomaticMusicIntent
            ? (
                generation: _videoSwitchGeneration,
                ids: {
                  for (final entry in _adjacentMusic.rolling.value.entries)
                    if (entry.value.canRetry) entry.key,
                },
              )
            : null;
        _rollingMusicQueue?.schedule();
        final replay = allowHandoff &&
                (state.isPlaying ||
                    (_interruptionOwnsTransportIntent &&
                        _resumePlaybackAfterInterruption))
            ? _musicReplayMode
            : null;
        if (replay != null) {
          _musicEndWait = _MusicEndWait.replay;
        } else if (!stopAtEnd &&
            _preparingSelectedSong &&
            state.isPlaying &&
            _inMusicQueue &&
            shouldStartPlayback &&
            _sleepAtEndQueueId == null) {
          _musicEndWait = _MusicEndWait.selection;
        }
        final target = replay != null
            ? state.currentQueueId
            : allowHandoff
                ? _nextMusicBoundaryId
                : null;
        if (replay != null ||
            target != null ||
            (allowHandoff &&
                _hasAutomaticAudioPageIntent &&
                _firstPlayableUpcomingId(state, automatic: true) == null &&
                !playlistComplete &&
                playlistLoadingError == null)) {
          _musicHandoff = (
            generation: _videoSwitchGeneration,
            intentRevision: _transportIntentRevision,
            from: state.currentQueueId!,
            to: target,
            replay: replay,
            elapsed: Stopwatch()..start(),
          );
          if (replay != null) _watchSongWaitSettings();
        }
        unawaited(_finishLearning(completed: true));
        // Manual Play can rewind the same decoder without a new history start.
        unawaited(_musicListeningPlayback?.checkpoint(interval: Duration.zero));
        if (stopAtEnd) {
          cancelSleep();
          pause();
        }
        final length = state.currentlyPlaying?.lengthSeconds ??
            state.offlineCurrentlyPlaying?.lengthSeconds ??
            0;
        if (nativeMusicBoundary) {
          // Media3 already advanced. Save the outgoing occurrence and commit
          // the same queue traversal without publishing Pause or Completed.
          unawaited(saveProgress(length));
          unawaited(_playNextNow(
              nativeMusicBoundary: true, nativeCachedEntry: nativeCachedEntry));
        } else if (_playlistReference != null) {
          unawaited(_completePlaylistEntry(length, advance: !stopAtEnd));
        } else {
          unawaited(saveProgress(length));
          // A repeated EOF after Pause still belongs to the stopped item.
          if (!state.isClosing && !stopAtEnd && intendsPlayback) {
            if (settings.state.autoplayQueue) {
              _advanceAfterSongEnd();
            } else if (!_preparingSelectedSong &&
                !_waitingForPlaylistUserSkip) {
              pause();
            }
          }
        }
        if (!nativeMusicBoundary) _setPlaying(false);
        break;
      default:
        break;
    }

    switch (event.type) {
      case MediaEventType.progress:
        unawaited(onProgress(event.value, event: event));
        break;
      case MediaEventType.play:
        if (event.state == MediaState.playing && intendsPlayback) {
          _failedMusicPreparationsAtEnd = null;
          _unavailableMusicOccurrences.remove(state.currentQueueId);
          _videoAutoplayEndedGeneration = null;
          _clearVideoAutoplayCountdown();
        }
        _setPlaying(_requestedPlaying != false);
        // Source setup can autoplay after a notification or PiP pause request.
        if (_requestedPlaying == false) {
          if (_mediaVolumePause == _volumePauseOwner) {
            // Reassert the existing volume pause if a decoder starts late.
            emit(state.copyWith(
                mediaCommand: MediaCommand(MediaCommandType.pause)));
          } else {
            pause();
          }
        } else if (event.state == MediaState.playing && !playbackInterrupted) {
          _recordMusicListeningStart();
        }
        break;
      case MediaEventType.pause:
        _setPlaying(false);
        unawaited(_saveSession(state));
        playbackHistoryRevision.value++;
        break;
      case MediaEventType.volumeChanged:
        _setMuted(!event.value);
        break;
      case MediaEventType.aspectRatioChanged:
        emit(state.copyWith(aspectRatio: event.value));
        break;
      case MediaEventType.pitchChanged:
        final pitch = event.value;
        if (pitch is int &&
            pitch >= minimumPitchSemitones &&
            pitch <= maximumPitchSemitones) {
          emit(state.copyWith(pitchSemitones: pitch));
        }
        break;
      case MediaEventType.speedChanged:
        final speed = event.value;
        if (speed is num && speed.isFinite && speed > 0) {
          emit(state.copyWith(speed: speed.toDouble()));
        }
        break;
      default:
        break;
    }
  }

  Future<void> _completePlaylistEntry(int length,
      {required bool advance}) async {
    final handoff = _musicHandoff;
    final commandRevision = _transportIntentRevision;
    final generation = _videoSwitchGeneration;
    final playlistGeneration = _playlistGeneration;
    final queueId = state.currentQueueId;
    final profileId = _profileDatabase.profileId;
    try {
      // Advancing invalidates progress callbacks. Finish the source occurrence
      // first, even when the next queued item was added manually.
      await saveProgress(length);
    } catch (error, stack) {
      log.warning('Could not save completed playlist position', error, stack);
    }
    if (!advance ||
        isClosed ||
        _isDisposing ||
        _switchingProfile ||
        state.isClosing ||
        generation != _videoSwitchGeneration ||
        playlistGeneration != _playlistGeneration ||
        queueId != state.currentQueueId ||
        (handoff != null && handoff != _musicHandoff) ||
        commandRevision != _transportIntentRevision ||
        profileId != _profileDatabase.profileId ||
        _requestedPlaying == false) return;
    if (settings.state.autoplayQueue) {
      _advanceAfterSongEnd();
    } else if (!_preparingSelectedSong && !_waitingForPlaylistUserSkip) {
      pause();
    }
  }

  Future<void> _setPip(bool pip) async {
    if (isClosed || _isDisposing) return;
    final revision = ++_windowRevision;
    // An inset notification can repeat these bounds before or after Android
    // returns the restored orientation. Only a new size can supersede it.
    _boundsAtPipExit = pip
        ? null
        : WidgetsBinding.instance.platformDispatcher.implicitView?.physicalSize;
    // Keep the same decoder running when the window closes, including offline.
    emit(state.copyWith(isPip: pip));
    if (pip) return;
    // Restored metrics can arrive before the exit callback, or Flutter can
    // still be reporting the floating window. Android supplies the orientation
    // of the restored Activity in its PiP exit configuration.
    try {
      final restored =
          await _pipChannel.invokeMethod<String>('orientationAfterPip');
      if (isClosed || _isDisposing || _windowRevision != revision) return;
      if (restored == 'portrait') _updateOrientation(Orientation.portrait);
      if (restored == 'landscape') _updateOrientation(Orientation.landscape);
    } on MissingPluginException {
      // A detached Activity can only be reconciled on the next ordinary resize.
    } on PlatformException catch (error) {
      log.fine('Could not read orientation after picture-in-picture', error);
    }
  }

  void _setMuted(bool muted) {
    emit(state.copyWith(muted: muted));
  }

  @override
  close() async {
    if (isTv && _initialFromMusic && _sessionOwner == this && _inMusicQueue) {
      // TV playback owns a route-local controller. Capture its mounted source
      // before disposal so a later Watch route can recover the exact queue.
      _suspendMusicForWatch(liveOnly: true);
    }
    _isDisposing = true;
    _playbackNetworkHandoff.dispose();
    _releaseMusicStartupPriority(_prioritizedMusicStartup);
    _exitFullscreenIfNeeded();
    invalidateSponsorReplay();
    _clearVideoAutoplayCountdown();
    _videoAutoplayCountdown.dispose();
    _stopSleepFadeClock();
    _sleepFadePause = null;
    final musicHomeWidget = _musicHomeWidget;
    Future<void>? closingWidget;
    if (musicHomeWidget != null) {
      playlistLoadingRevision.removeListener(musicHomeWidget.refresh);
      _musicPlaybackLibrary?.changes
          .removeListener(_musicPlaybackLibraryChanged);
      closingWidget = musicHomeWidget.close();
    }
    musicMediaSave.dispose();
    final closingLyricsWidget = _musicLyricsWidget?.close();
    _clearResolvedMusicLyrics();
    _activeHistoryWrite?.cancel();
    _cancelMusicSelection();
    _clearMusicHandoff();
    _adjacentMusic.dispose();
    LocalMusicLibrary.instance.removeListener(_localLibraryChanged);
    await Future.wait([_finishLearning(), _finishMusicListening()]);
    _runtimePlayers.remove(this);
    if (identical(_podcastOwner, _podcasts)) _podcastOwner = null;
    if (_podcasts != null) await _podcasts!.close();
    for (final timer in _timers.values) {
      timer.cancel();
    }
    _timers.clear();
    _clearBackendProgress();
    NetworkProxy.instance.removeBeforeApply(_proxyChanging);
    _progressGeneration++;
    _videoSwitchGeneration++;
    _requestedBackendVideoId = null;
    cancelPendingAndroidMusicResumption();
    await _runtimeAudio?.close();
    await musicSound.resetSession();
    musicSound.dispose();
    await _becomingNoisySubscription?.cancel();
    await _bluetoothOutputSubscription?.cancel();
    await _bluetoothSettingsSubscription?.cancel();
    await _mediaVolumeSubscription?.cancel();
    await _wiredHeadsetSettingsSubscription?.cancel();
    await _wiredHeadsetInsertionSubscription?.cancel();
    await _wiredHeadsetRemovalSubscription?.cancel();
    await _interruptionSubscription?.cancel();
    await _carBrowseSubscription?.cancel();
    await _carQueueLockSubscription?.cancel();
    await _mediaQueueModes?.cancel();
    await _sponsorBlockSubscription.cancel();
    await _updateAutoPip(state, disable: true);
    _pip?.onPipEntered = null;
    _pip?.onPipExited = null;
    await _saveSession(state);
    _bindPlaylist(null, []);
    playlistLoadingRevision.dispose();
    _musicSkipNotice.dispose();
    musicSelectionFailureRevision.dispose();
    _alternateChoices.dispose();
    _alternateReady.dispose();
    musicSelectionFeedback.dispose();
    _previousMusicQueue.dispose();
    _musicRequests.revision.dispose();
    _sleepTimerGain.dispose();
    _desktopVolume.dispose();
    _musicContentAdvisory.dispose();
    _namedMusicQueuesRevision.dispose();
    _musicAbRepeat.dispose();
    _sponsorSkipNotice.dispose();
    _currentMusicLyric.dispose();
    if (_sessionOwner == this) _sessionOwner = null;
    playbackHistoryRevision.value++;
    BackButtonInterceptor.removeByName('miniPlayer');
    WidgetsBinding.instance.removeObserver(this);
    await closingWidget;
    await closingLyricsWidget;
    await super.close();
  }

  bool handleBackButton(bool stopDefaultButtonEvent, RouteInfo info) {
    if (musicSelectionFeedback.value?.showOpeningPlayer == true) {
      dismissMusicOpeningPlayer();
      return true;
    }
    if (_musicTap != null ||
        _preparingSelectedSong ||
        openingSongTitle != null) {
      _dismissMusicPresentation();
    }
    if (state.fullScreenState == FullScreenState.fullScreen) {
      setFullScreen(FullScreenState.notFullScreen);
      return true;
    } else if (!state.isMini) {
      _showMiniPlayerSurface();
      return true;
    } else {
      return false;
    }
  }

  void selectTab(int index) {
    emit(state.copyWith(selectedFullScreenIndex: index));
  }

  int _tabForVideo(PlayerState snapshot, IdedVideo? video) {
    final selected = snapshot.selectedFullScreenIndex;
    if (selected == 1 &&
        video is Video &&
        playbackQueueId(video) != snapshot.currentQueueId &&
        settings.state.hideCommentsByDefault) {
      return 0;
    }
    return selected;
  }

  void setAudio(bool? newValue) {
    final openingWatch = newValue != true && _inMusicQueue;
    if (state.isAudio && newValue != true) {
      _cancelMusicSelection();
      _retireSleepFade();
    }
    emit(state.copyWith(isAudio: newValue ?? false));
    if (openingWatch) onOrientationChange();
  }

  void hide() => _hide();

  void _hide({bool preserveQueue = false}) {
    if (isClosed || state.isClosing) return;
    _releaseMusicStartupPriority(_prioritizedMusicStartup);
    unawaited(revokeAndroidMusicResumption());
    _pendingOpenedAudio = null;
    _currentOpenedAudio = null;
    _playerDragActive = false;
    _exitFullscreenIfNeeded();
    _activeHistoryWrite?.cancel();
    _cancelMusicSelection();
    unawaited(_finishLearning());
    unawaited(_finishMusicListening());
    unawaited(musicSound.resetSession());
    _clearPlaybackRecovery(resetBudget: true);
    _clearMetadataRetry();
    _musicCardOrigin = null;
    // Background playback must stop before the closing animation can run.
    pause();
    _tuningSource = null;
    final generation = ++_progressGeneration;
    _videoSwitchGeneration++;
    _requestedBackendVideoId = null;
    _clearBackendProgress();
    unawaited(_saveSession(state));
    _releasePlaylistLoader();
    playbackHistoryRevision.value++;
    var mediaEvent = MediaEvent(
        state: MediaState.playing,
        type: MediaEventType.miniDisplayChanged,
        value: state.isMini);
    emit(state.copyWith(
        isClosing: true,
        bufferedPosition: Duration.zero,
        requestedBackend: null,
        backendRecovery: null));
    cancelSleep();
    Future.delayed(
      animationDuration * 1.5,
      () {
        if (isClosed || generation != _progressGeneration) return;
        emit(state.copyWith(
            isMini: true,
            mediaEvent: mediaEvent,
            top: null,
            height: targetHeight,
            isHidden: true,
            videos: preserveQueue ? state.videos : [],
            playedVideos: preserveQueue ? state.playedVideos : [],
            currentlyPlaying: null,
            requestedBackend: null,
            offlineCurrentlyPlaying: null,
            offlineVideos: preserveQueue ? state.offlineVideos : [],
            isClosing: false));
        if (preserveQueue) {
          _localLibraryChanged();
        } else {
          _playlistReference = null;
          _musicQueueTitle = null;
          _musicRecommendationSources.clear();
        }
        setEvent(const MediaEvent(state: MediaState.idle));
      },
    );

    if (_hasAudioSession) setPlaybackAudioSessionActive(audioSession, false);
  }

  double get getBottom => state.isHidden ? -targetHeight : 0;

  Future<void> prepareForPodcastVideo(VoidCallback closeVideo) async {
    _closePodcastVideo?.call();
    _closePodcastVideo = closeVideo;
    await activePodcast?.stop();
    if (_closePodcastVideo == closeVideo) await _stopPlayersForPodcast();
  }

  void releasePodcastVideo(VoidCallback closeVideo) {
    if (_closePodcastVideo == closeVideo) _closePodcastVideo = null;
  }

  Future<void> _prepareForPodcastPlayback() async {
    if (isClosed || _isDisposing || _switchingProfile) return;
    _closePodcastVideo?.call();
    final previous = _podcastOwner;
    _podcastOwner = _podcasts;
    if (previous != null && !identical(previous, _podcasts)) {
      await previous.stop();
    }
    if (!identical(_podcastOwner, _podcasts) || _podcasts?.active != true) {
      return;
    }
    // TV routes have their own PlayerCubit. Retire pending setup and decoders
    // across those routes before allowing one publisher source to take over.
    await _stopPlayersForPodcast();
    if (isTv &&
        _mediaSessionHandler == null &&
        identical(_podcastOwner, _podcasts) &&
        _podcasts?.active == true) {
      final handler = await _initializeMediaHandler();
      if (!isClosed && !_isDisposing) mediaHandler = handler;
    }
  }

  static Future<void> _stopPlayersForPodcast() => Future.wait([
        for (final player in List.of(_runtimePlayers))
          if (!player.isClosed && !player._isDisposing)
            player._stopForPodcastPlayback(),
      ]);

  Future<void> _stopForPodcastPlayback() async {
    _mediaSessionHandler?.clearCarQueue();
    if (state.hasVideo || _backendSwitchPending || !state.isHidden) {
      hide();
    } else {
      cancelPendingMusicSelection();
      await revokeAndroidMusicResumption();
      _progressGeneration++;
      _videoSwitchGeneration++;
    }
    // Teardown hooks stop the native decoder now, not after the player overlay's
    // closing animation. The saved music/video queue remains restorable.
    await Future.wait(
        List.of(_beforeProfileSwitch).map((callback) => callback()));
    await _updateAutoPip(state, disable: true);
  }

  /// Explicit credential edits retire only this account's online decoders.
  /// Offline downloads and another person's playback do not depend on them.
  static Future<void> stopForAccountChange(Server account) async {
    for (final player in List.of(_runtimePlayers)) {
      if (player.isClosed ||
          player._isDisposing ||
          player._switchingProfile ||
          player._profileDatabase.profileId != account.profileId ||
          player.state.offlineCurrentlyPlaying != null) continue;
      final generation = player._videoSwitchGeneration;
      Server? selected;
      try {
        final video = player.state.currentlyPlaying;
        selected =
            (video?.playbackConnection ?? video?.backendPlayback)?.server ??
                await player._profileDatabase.getCurrentlySelectedServer();
      } catch (_) {
        continue;
      }
      if (!player.isClosed &&
          !player._isDisposing &&
          generation == player._videoSwitchGeneration &&
          selected.profileId == account.profileId &&
          selected.accountId == account.accountId) {
        await player._stopForPodcastPlayback();
      }
    }
  }

  /// The cached engine can outlive its Activity. Stop the decoder and clear
  /// the native session even when there is no UI to finish a closing animation.
  /// Only removal from Recents can honor the Music keep-playing preference.
  static Future<void> stopMediaSession(MediaHandler handler,
      {required bool taskRemoved}) async {
    final owner = _sessionOwner;
    final players = _runtimePlayers
        .where((p) => !p.isClosed && !p._isDisposing && !p._switchingProfile)
        .where((p) => taskRemoved || p == (owner ?? handler.controller))
        .toList();
    final continuing = taskRemoved &&
            owner != null &&
            players.contains(owner) &&
            owner._keepMusicOnTaskRemoval(handler.playbackState.value)
        ? owner
        : null;
    final audioSession =
        players.where((p) => p._hasAudioSession).firstOrNull?.audioSession;
    bool hasActiveOwner() =>
        _sessionOwner?.state.hasVideo == true ||
        _runtimePlayers.any((player) => player._podcasts?.active == true);
    try {
      await Future.wait([
        for (final player in players)
          if (identical(player, continuing))
            player._saveSession(player.state)
          else
            player._retirePlaybackSession(changingProfile: false),
      ]);
      // Explicit Stop can leave the history and resume shelves on screen.
      if (!taskRemoved) playbackHistoryRevision.value++;
    } finally {
      // Publishing idle can destroy the detached Flutter engine. Finish saving
      // and stopping decoders first, and preserve a newly started session.
      if (!hasActiveOwner()) {
        try {
          if (audioSession != null) {
            await setPlaybackAudioSessionActive(audioSession, false);
          }
        } finally {
          if (!hasActiveOwner()) await handler.clearSession();
        }
      }
    }
  }

  bool _keepMusicOnTaskRemoval(PlaybackState media) =>
      !kIsWeb &&
      defaultTargetPlatform == TargetPlatform.android &&
      settings.state.musicTaskRemoval == MusicTaskRemoval.keepPlaying &&
      activePodcast == null &&
      !state.isHidden &&
      !state.isClosing &&
      state.isAudio &&
      _isMusicEntry(state.currentlyPlaying ?? state.offlineCurrentlyPlaying) &&
      requestedPlaying &&
      media.playing &&
      (media.processingState == AudioProcessingState.ready ||
          media.processingState == AudioProcessingState.buffering ||
          media.processingState == AudioProcessingState.loading);

  Future<void> prepareForProfileSwitch() =>
      _retirePlaybackSession(changingProfile: true);

  static void prepareRuntimePlayersForInstanceSwitch(String profileId) {
    for (final player in List.of(_runtimePlayers)) {
      if (player._profileDatabase.profileId == profileId) {
        player.prepareForInstanceSwitch();
      }
    }
  }

  /// The selected route changed within this profile. Keep the mounted source
  /// and queue, and discard work that could install a source from the old route.
  void prepareForInstanceSwitch() {
    if (isClosed || _isDisposing || _switchingProfile) return;
    _instanceSelectionRevision++;
    cancelPendingAndroidMusicResumption();
    _cancelMusicSelection();
    _adjacentMusic.reset(clearCooldown: true);
    _manualSelectionPending = false;
    final pending = _pendingInstanceSelection;
    _pendingInstanceSelection = null;
    final retryingVideo = _currentVideoRetry != null;
    _currentVideoRetry = null;
    _currentVideoRetryGeneration = null;
    if (pending == null || pending.generation != _videoSwitchGeneration) {
      if (retryingVideo &&
          state.mediaEvent.type == MediaEventType.metadataRetry) {
        emit(state.copyWith(
            mediaEvent: const MediaEvent(state: MediaState.error)));
      }
      return;
    }
    _openingSong = null;
    _backendSwitchPending = false;
    _sessionTransitionPending = false;
    final mounted = state.currentlyPlaying;
    _requestedBackendVideoId = mounted?.videoId;
    _clearBackendProgress();
    if (pending.queueId != state.currentQueueId ||
        pending.audio != state.isAudio) return;
    if (pending.transportRevision == _transportIntentRevision) {
      _requestedPlaying = pending.requestedPlaying;
    }
    _sponsorTimelineAdmitted = pending.sponsorTimelineAdmitted;
    if (state.hasVideo && !state.isHidden && !state.isClosing) {
      _retainedInstanceDecoder = (
        generation: _videoSwitchGeneration,
        positionRevision: _progressGeneration,
        decoderGeneration: pending.decoderGeneration,
        decoderPositionGeneration: pending.decoderPositionGeneration,
      );
    }
    emit(state.copyWith(
        mediaEvent: pending.event,
        bufferedPosition: _bufferAfter(pending.event),
        requestedBackend: mounted?.backendPlayback,
        backendRecovery: null));
  }

  /// Save under the current person and retire decoders without a UI animation.
  Future<void> _retirePlaybackSession({required bool changingProfile}) async {
    if (isClosed) return;
    _releaseMusicStartupPriority(_prioritizedMusicStartup);
    _pendingStartupBudget = null;
    _mountedStartupBudget = null;
    _closePodcastVideo?.call();
    musicMediaSave.clear();
    final revoked = revokeAndroidMusicResumption();
    _playerDragActive = false;
    _pendingOpenedAudio = null;
    _currentOpenedAudio = null;
    _exitFullscreenIfNeeded();
    _activeHistoryWrite?.cancel();
    _cancelMusicSelection();
    _adjacentMusic.reset(clearCooldown: changingProfile);
    _clearSponsorPreparation();
    _selectedWatchVideoId = null;
    final learning = _finishLearning();
    final listening = _finishMusicListening();
    // A pending takeover has its own controller before becoming the global
    // podcast owner. On task removal, each player must stop its own controller.
    final podcast = changingProfile ? activePodcast : _podcasts;
    final stoppingPodcast = podcast?.stop(clearMediaSession: changingProfile);
    final clearingSound = musicSound.resetSession();
    _clearPlaybackRecovery(resetBudget: true);
    _clearMetadataRetry();
    pause();
    final saved = _saveSession(state);
    _watchRepository = null;
    _watchAccount = null;
    _watchSource = null;
    _watchVideoId = null;
    _watchRevision = null;
    _bindPlaylist(null, []);
    _musicRecommendationSources.clear();
    if (changingProfile) _switchingProfile = true;
    _progressGeneration++;
    final generation = ++_videoSwitchGeneration;
    _requestedBackendVideoId = null;
    _backendSwitchPending = false;
    _manualSelectionPending = false;
    _clearBackendProgress();
    cancelSleep();
    _tuningSource = null;
    // Invoke teardown before the empty state removes the decoder widgets.
    // Its synchronous prefix invalidates setup; await native stop below.
    final stopping = Future.wait(
        List.of(_beforeProfileSwitch).map((callback) => callback()));
    // Late decoder events are blocked above. Publish idle explicitly because
    // the UI can dispose before its queued pause event reaches AudioService.
    final clearingSession =
        changingProfile ? _mediaSessionHandler?.clearSession() : null;
    emit(PlayerState.init(null).copyWith(orientation: state.orientation));
    _musicHomeWidget?.refresh();
    await Future.wait([
      learning,
      listening,
      saved,
      revoked,
      stopping,
      clearingSound,
      if (stoppingPodcast != null) stoppingPodcast,
      if (clearingSession != null) clearingSession
    ]);
    if (!changingProfile &&
        (isClosed || generation != _videoSwitchGeneration)) {
      return;
    }
    if (_sessionOwner == this) _sessionOwner = null;
    if (changingProfile) {
      if (_hasAudioSession) {
        await setPlaybackAudioSessionActive(audioSession, false);
      }
      await _updateAutoPip(state, disable: true);
    }
  }

  Future<void> reloadForProfile() async {
    if (isClosed) return;
    _profileDatabase = db.forProfile(db.profileId);
    await revokeAndroidMusicResumption();
    if (isClosed) return;
    _watchBinding = Future.value();
    _switchingProfile = false;
    _setActiveNamedMusicQueue(null);
    _initializeNamedMusicQueues();
    _bindMusicPlaybackLibrary();
    _recoverLearning();
    restoreSession();
    _notifyNamedMusicQueues(_profileDatabase);
    PlaybackSessionPersistence.revision.value++;
  }

  Future<void> _bindWatchSession(String videoId,
      {bool intentional = false,
      bool localOnly = false,
      WatchVideoAccount? source,
      bool Function()? isCurrent}) {
    final database = _profileDatabase;
    final generation = _videoSwitchGeneration;
    bool current() =>
        !_switchingProfile &&
        generation == _videoSwitchGeneration &&
        !isClosed &&
        isCurrent?.call() != false;
    final binding = _watchBinding.then((_) async {
      if (!current()) return;
      if (!intentional &&
          _watchVideoId == videoId &&
          _watchLocalOnly == localOnly &&
          _watchSource == source) {
        if (!localOnly && source != null)
          _watchAccount = source.resolve(database);
        return;
      }
      final repository = WatchRepository.forDatabase(database);
      Server? account;
      try {
        if (!localOnly) {
          account = source != null
              ? source.resolve(database)
              : await database.getCurrentlySelectedServer();
        }
      } catch (_) {
        // Offline/local playback does not require a configured server.
      }
      if (!current()) return;
      final revision = await repository?.beginPlayback(videoId);
      if (!current()) return;
      _watchRepository = repository;
      _watchAccount = account;
      _watchSource = source;
      _watchVideoId = videoId;
      _watchLocalOnly = localOnly;
      _watchRevision = revision;
    });
    // A temporary storage failure must not poison every later playback attempt.
    _watchBinding = binding.then<void>((_) {}, onError: (Object _) {});
    return binding;
  }

  Future<void> saveProgress(int timeInSeconds) async {
    if (isClosed || _isDisposing || _switchingProfile) return;
    final current = state.currentlyPlaying;
    Video? matchedRecording;
    final reference = _playlistReference;
    final member = _playlistEntries[state.currentQueueId];
    if (current?.playbackSourceId case MusicAlternateUpload(:final upload)
        when state.isAudio &&
            reference != null &&
            member != null &&
            identical(_persistingMusicMatch, current?.playbackSourceId)) {
      matchedRecording = MusicPlaylistVersions(_profileDatabase)
          .savedRecording(reference, member, upload.videoId);
    }
    final videoId = matchedRecording?.videoId ??
        current?.videoId ??
        state.offlineCurrentlyPlaying?.videoId;
    if (videoId == null || isLocalMusicPlaybackId(videoId)) return;
    final length = state.isAudio
        ? current?.lengthSeconds ??
            state.offlineCurrentlyPlaying?.lengthSeconds ??
            0
        : duration.inSeconds;
    if (length <= 0) return;
    final playlistGeneration = _playlistGeneration;
    final audio = state.isAudio;
    final entry = reference == null || member == null
        ? null
        : matchedRecording ?? _queueEntry(playbackQueueId(member)) ?? current;
    Future<void> checkpoint(Video video, int? revision) =>
        _savePlaylistCheckpoint(video,
            generation: playlistGeneration,
            watchRevision: revision,
            audio: audio,
            completed: timeInSeconds >= length);

    // The session pins this position to the edited file. Shared Watch progress
    // belongs to the original recording and uses its original timestamps.
    if (state.hasEditedDownloadTimeline) {
      if (entry is Video) await checkpoint(entry, _watchRevision);
      return;
    }
    final position = timeInSeconds.clamp(0, length);
    final fraction = position / length;
    final progress =
        fraction >= db_progress.watchedProgressThreshold ? 1.0 : fraction;
    final generation = _progressGeneration;
    await _bindWatchSession(videoId,
        source: (matchedRecording ?? current)?.watchSource,
        localOnly: matchedRecording != null ||
            _localWatchHistory(current, state.offlineCurrentlyPlaying));
    if (_switchingProfile ||
        generation != _progressGeneration ||
        _watchVideoId != videoId) return;
    final repository = _watchRepository;
    final revision = _watchRevision;
    final database = _profileDatabase;
    final account = _watchAccount;
    if (repository == null || revision == null) {
      await database.saveProgress(db_progress.Progress(progress, videoId,
          positionSeconds: position, durationSeconds: length));
      if (entry is Video) await checkpoint(entry, null);
      return;
    }
    final accepted = await repository.recordPlayback(
        videoId, progress, revision,
        account: account, positionSeconds: position, durationSeconds: length);
    if (!accepted) return;
    if (entry is Video) await checkpoint(entry, revision);
    if (account != null &&
        progress > 0.1 &&
        repository.hasPending(account.accountId)) {
      unawaited(
          service.syncAccountHistory(account, database: database, pull: false));
    }
  }

  // A Video action may reuse a Video occurrence, but a Music occurrence of
  // the same upload keeps its own history when played, replayed, or restored.
  bool _watchOccurrence(Video entry) =>
      !_musicHistoryEntries.contains(playbackQueueId(entry));

  Iterable<Video> get _videoSectionQueue => _musicHistoryEntries.isEmpty
      ? state.videos
      : state.videos.where(_watchOccurrence);

  List<Video> _watchQueueAdditions(List<Video> videos,
      {bool firstOnly = false}) {
    if (videos.isEmpty) return const [];
    // For a single item check the origin only on matching IDs.
    if (videos.length == 1) {
      final video = videos.first;
      if (video.filtered || video.filterHide) return const [];
      final id = video.videoId;
      final index = state.videos.indexWhere(
          (entry) => entry.videoId == id && _watchOccurrence(entry));
      return index < 0 ? videos : const [];
    }
    final queued = _videoSectionQueue.map((video) => video.videoId).toSet();
    final additions = <Video>[];
    for (final video in videos) {
      if (!video.filtered && !video.filterHide && queued.add(video.videoId)) {
        additions.add(video);
        if (firstOnly) break;
      }
    }
    return additions;
  }

  bool canAppendWatchVideos(List<Video> videos) =>
      state.videos.isNotEmpty &&
      _watchQueueAdditions(videos, firstOnly: true).isNotEmpty;

  bool queueVideos(List<Video> videos) {
    final additions = _watchQueueAdditions(videos);
    if (additions.isEmpty) return false;
    final onlineQueue = state.videos.isNotEmpty;
    final queue = assignPlaybackQueueIds([...state.videos, ...additions]);
    final upcoming =
        queue.skip(state.videos.length).map(playbackQueueId).toList();
    _musicHistoryEntries.removeAll(upcoming);
    if (musicQueueShuffled) upcoming.shuffle();
    emit(state.copyWith(
        offlineVideos: [],
        videos: queue,
        playedVideos: onlineQueue ? state.playedVideos : [],
        playQueue: ListQueue.of([
          if (onlineQueue) ...state.playQueue,
          ...upcoming,
        ])));
    return true;
  }

  void showBigPlayer() {
    _playerDragActive = false;
    final opening = state.isHidden ||
        (state.isDragging ? state.dragStartMini : state.isMini);
    var mediaEvent = MediaEvent(
        state: MediaState.playing,
        type: MediaEventType.miniDisplayChanged,
        value: state.isMini);

    emit(state.copyWith(
        isMini: false,
        mediaEvent: mediaEvent,
        top: 0,
        isHidden: false,
        isDragging: false,
        dragDistance: 0,
        showMiniPlaceholder: false));
    if (opening) onOrientationChange();
  }

  void showMiniPlayer() {
    if (_preparingSelectedSong ||
        _musicTap != null ||
        openingSongTitle != null) {
      _dismissMusicPresentation();
    }
    _showMiniPlayerSurface();
  }

  void _showMiniPlayerSurface() {
    _playerDragActive = false;
    if (state.hasVideo || openingSongTitle != null) {
      _exitFullscreenIfNeeded();
      var mediaEvent = MediaEvent(
          state: MediaState.playing,
          type: MediaEventType.miniDisplayChanged,
          value: state.isMini);
      emit(state.copyWith(
        isMini: true,
        mediaEvent: mediaEvent,
        top: null,
        isHidden: false,
        isDragging: false,
        dragDistance: 0,
        showMiniPlaceholder: false,
      ));
    }
  }

  /// The chosen queue entry can be displayed while the decoder opens it.
  IdedVideo? get openingMusicEntry {
    final song = _openingSong;
    if (song == null ||
        song.generation != _videoSwitchGeneration ||
        !_sessionTransitionPending ||
        !state.isAudio ||
        state.isHidden ||
        state.isClosing) {
      return null;
    }
    return song.entry;
  }

  bool get isMusicPlaybackLoading {
    final status = playbackStatus;
    if (status == MediaState.buffering) return true;
    final opening = openingMusicEntry;
    if (opening == null) return status == MediaState.loading;
    final event = state.mediaEvent.type;
    final id = playbackQueueId(opening);
    if (event == MediaEventType.backendRetry ||
        event == MediaEventType.metadataRetry ||
        !isAutomaticMusicHandoffTo(id)) {
      return true;
    }
    final song = _adjacentMusic._songs[id];
    final source = song?.entry == opening ? song?.source ?? opening : opening;
    final route = source is Video
        ? source.playbackConnection ?? source.backendPlayback
        : null;
    return (route != null && !route.isAdmitted(db)) ||
        isMusicStandbyBuffered?.call(source) != true;
  }

  String? get openingSongTitle {
    final opening = openingMusicEntry;
    return opening != null && playbackQueueId(opening) != state.currentQueueId
        ? _openingSong?.title
        : null;
  }

  bool get isMusicAudio => _inMusicQueue;

  bool get _inMusicQueue {
    final current = openingMusicEntry ??
        state.currentlyPlaying ??
        state.offlineCurrentlyPlaying;
    return state.isAudio && _isMusicEntry(current);
  }

  void _bindMusicPlaybackLibrary() {
    final widget = _musicHomeWidget;
    if (widget == null) return;
    _musicPlaybackLibrary?.changes.removeListener(_musicPlaybackLibraryChanged);
    final library =
        MusicLibraryService.forProfile(db, _profileDatabase.profileId);
    _musicPlaybackLibrary = library;
    library.changes.addListener(_musicPlaybackLibraryChanged);
    widget.refresh();
  }

  void _musicPlaybackLibraryChanged() {
    _musicHomeWidget?.refresh();
    if (_hasCurrentMusicMediaTarget(state)) _publishQueueNavigation(state);
  }

  MusicHomeWidgetPlayback? _musicHomeWidgetPlayback() {
    final app = settings.appCubit;
    if (isClosed ||
        _isDisposing ||
        _switchingProfile ||
        _sessionOwner != this ||
        _profileDatabase.profileId != db.profileId ||
        app.isClosed ||
        app.state.globalLoading ||
        app.state.sessionRecoveryRequired ||
        activePodcast != null ||
        state.isHidden ||
        state.isClosing ||
        !state.isAudio) {
      return null;
    }
    final current = state.currentlyPlaying ?? state.offlineCurrentlyPlaying;
    final metadata = switch (current) {
      Video() => current.soundingMusicVersion.musicMetadata,
      DownloadedVideo() => current.musicMetadata,
      _ => null,
    };
    if (current == null || metadata == null) return null;

    final status = switch (playbackStatus) {
      MediaState.error => MusicHomeWidgetStatus.unavailable,
      MediaState.completed => MusicHomeWidgetStatus.ended,
      _ when !shouldStartPlayback => MusicHomeWidgetStatus.paused,
      MediaState.idle || MediaState.loading => MusicHomeWidgetStatus.loading,
      MediaState.buffering => MusicHomeWidgetStatus.buffering,
      _ => state.isPlaying
          ? MusicHomeWidgetStatus.playing
          : MusicHomeWidgetStatus.paused,
    };
    final canSkip = !_sessionTransitionPending && !_backendSwitchPending;
    final onDevice = isLocalMusicPlaybackId(current.videoId);
    final likeId = onDevice
        ? localMusicTrackForPlayback(current.videoId)?.playbackId
        : current.videoId;
    return (
      owner: (
        _profileDatabase.profileId,
        playbackQueueId(current),
        _videoSwitchGeneration
      ),
      title: metadata.title,
      artist: metadata.artist,
      status: status,
      canPrevious: canSkip,
      canNext: canSkip &&
          (state.playQueue.isNotEmpty ||
              !playlistComplete ||
              settings.state.playerRepeatMode != PlayerRepeat.noRepeat),
      canSave: canSkip && !onDevice,
      liked: canSkip && likeId != null
          ? _musicPlaybackLibrary?.isLiked(likeId)
          : null,
      deviceArtworkPath: localMusicTrackForPlayback(current.videoId)?.artPath,
    );
  }

  // These listeners also run in the selected tap's zone, but downloading a
  // remote cover is never a playback prerequisite. Preserve text and controls
  // while the selected stream owns the startup window.
  Future<void> _waitForMusicArtwork() async {
    final priority = MusicStartupPriority.active;
    if (!priority.value) return;
    final released = Completer<void>();
    void changed() {
      if (priority.value) return;
      priority.removeListener(changed);
      released.complete();
    }

    priority.addListener(changed);
    await released.future;
  }

  Future<void> _publishMusicArtwork(MediaHandler handler, String id) async {
    final target = _musicMediaTarget;
    final proxy = NetworkProxy.instance.revision;
    bool current() =>
        !isClosed &&
        !_isDisposing &&
        !_switchingProfile &&
        !MusicStartupPriority.active.value &&
        proxy == NetworkProxy.instance.revision &&
        identical(handler, _mediaSessionHandler) &&
        handler.mediaItem.value?.id == id &&
        identical(target?.controls, _musicMediaTarget?.controls) &&
        _hasCurrentMusicMediaTarget(state);
    try {
      await _waitForMusicArtwork();
      if (!current() || currentIndex < 0) return;
      // Resolve afresh so a decoder duration update isn't overwritten and
      // the route's artwork headers belong to the current account.
      final item = await getMediaItem(currentIndex);
      if (current() && item?.id == id && item?.artUri != null) {
        handler.mediaItem.add(item);
      }
    } catch (error) {
      log.fine('Could not refresh Music artwork (${error.runtimeType})');
    }
  }

  Future<String?> _resolveMusicHomeWidgetArtwork(
    MusicHomeWidgetPlayback playback,
  ) async {
    if (kIsWeb || !Platform.isAndroid) return null;
    if (isLocalMusicPlaybackId(playback.owner.$2)) {
      return playback.deviceArtworkPath;
    }
    final session = settings.appCubit.state.sessionRevision;
    final proxy = NetworkProxy.instance.revision;
    bool current() =>
        !MusicStartupPriority.active.value &&
        !NetworkProxy.instance.isChanging &&
        proxy == NetworkProxy.instance.revision &&
        session == settings.appCubit.state.sessionRevision &&
        _musicHomeWidgetPlayback()?.owner == playback.owner;
    if (MusicStartupPriority.active.value) {
      await _waitForMusicArtwork();
      if (!current()) return null;
    }
    final index = currentIndex;
    if (index < 0) return null;

    final item = await getMediaItem(index);
    if (!current()) return null;
    final uri = item?.artUri;
    if (uri == null) return null;
    if (uri.scheme == 'file') return uri.toFilePath();
    if (uri.scheme != 'http' && uri.scheme != 'https') return null;

    final file = await notificationArtworkCache.manager.getSingleFile(
      uri.toString(),
      headers: item?.artHeaders ?? const {},
    );
    return file.path;
  }

  MusicLyricsWidgetPlayback? _musicLyricsWidgetPlayback() {
    final playback = _musicHomeWidgetPlayback();
    if (playback == null ||
        _sessionTransitionPending ||
        _backendSwitchPending ||
        _preparingSelectedSong) {
      return null;
    }
    final owner = (
      playback.owner,
      settings.appCubit.state.sessionRevision,
      playbackPositionGeneration,
    );
    final resolved = _resolvedMusicLyrics;
    final cue = _musicCurrentCue;
    final seekLimit = _lyricsWidgetSeekLimit;
    if (resolved == null ||
        cue == null ||
        resolved.owner != _statusOwner(state) ||
        !resolved.mayRead() ||
        state.currentlyPlaying?.liveNow == true ||
        seekLimit <= Duration.zero ||
        playbackStatus == MediaState.idle ||
        playbackStatus == MediaState.loading ||
        playback.status == MusicHomeWidgetStatus.unavailable) {
      return (
        owner: owner,
        timeline: null,
        title: playback.title,
        rows: const []
      );
    }
    return (
      owner: owner,
      timeline: (resolved.lyrics, resolved.delay, seekLimit),
      title: playback.title,
      rows: musicLyricsWidgetRows(
        resolved.lyrics.cues,
        anchor: cue.index,
        active: cue.text != null,
        delay: resolved.delay,
        seekLimit: seekLimit,
      ),
    );
  }

  void _handleMusicHomeWidgetAction(MusicHomeWidgetAction action) {
    switch (action) {
      case MusicHomeWidgetAction.play:
        play();
      case MusicHomeWidgetAction.pause:
        pause();
      case MusicHomeWidgetAction.previous:
        playPrevious();
      case MusicHomeWidgetAction.next:
        playNext();
      case MusicHomeWidgetAction.shuffle:
        unawaited(
            toggleMusicQueueShuffle(expectedShuffled: musicQueueShuffled));
      case MusicHomeWidgetAction.save:
        final current = state.currentlyPlaying ?? state.offlineCurrentlyPlaying;
        final owner = _musicHomeWidgetPlayback()?.owner;
        if (current != null && owner != null) {
          saveMusicHomeWidgetSong?.call(current, () {
            final playback = _musicHomeWidgetPlayback();
            return playback?.owner == owner && playback?.canSave == true;
          });
        }
      case MusicHomeWidgetAction.like:
      case MusicHomeWidgetAction.unlike:
        unawaited(
            _setMusicHomeWidgetLiked(action == MusicHomeWidgetAction.like));
    }
  }

  Future<void> _setMusicHomeWidgetLiked(bool liked) async {
    final library = _musicPlaybackLibrary;
    final playback = _musicHomeWidgetPlayback();
    final current = state.currentlyPlaying ?? state.offlineCurrentlyPlaying;
    if (library == null ||
        playback == null ||
        current == null ||
        playback.liked != !liked) {
      return;
    }

    final song =
        _musicLikeEntry(current, localMusicTrackForPlayback(current.videoId));
    if (song == null) return;
    try {
      await library.setSongLiked(song, liked: liked, isCurrent: () {
        final live = _musicHomeWidgetPlayback();
        return live?.owner == playback.owner && live?.liked == !liked;
      });
    } catch (error, stackTrace) {
      log.warning('Could not update the Music widget Like', error, stackTrace);
    }
  }

  MusicLibraryEntry? _musicLikeEntry(IdedVideo entry, LocalMusicTrack? track) {
    if (track != null) return MusicLibraryEntry.deviceSong(track);
    final catalog = catalogMusicVideoForPlayback(entry);
    return catalog == null ? null : MusicLibraryEntry.song(catalog);
  }

  bool _isMusicEntry(IdedVideo? entry) => switch (entry) {
        Video() => entry.musicMetadata != null,
        DownloadedVideo() => entry.musicMetadata != null,
        _ => false,
      };

  IdedVideo? adjacentMusicEntry(
      {required bool previous,
      bool applyPreviousPolicy = false,
      bool automatic = false}) {
    if (!_inMusicQueue || state.isClosing || state.isHidden) return null;
    if (previous && applyPreviousPolicy && musicPreviousRestartsCurrent) {
      return state.currentlyPlaying ?? state.offlineCurrentlyPlaying;
    }
    final current = openingMusicEntry;
    final activeId =
        current == null ? state.currentQueueId : playbackQueueId(current);
    final IdedVideo? target;
    if (previous) {
      target = _previousPlayableEntry()?.entry;
      if (target == null || playbackQueueId(target) == activeId) return null;
    } else {
      final id = _nextPlayableQueueId(state, automatic: automatic);
      if (id == null || id == activeId) return null;
      target = _queueEntry(id);
    }
    return _isMusicEntry(target) ? target : null;
  }

  ({int index, IdedVideo entry})? _previousPlayableEntry() {
    final history = state.playedVideos;
    for (var i = history.length - 1; i >= 0; i--) {
      final entry = _queueEntry(history[i]);
      if (entry != null && _canOpenQueueEntry(entry)) {
        return (index: i, entry: entry);
      }
    }
    return null;
  }

  // Index only the prefix reached so far in the current source list.
  // Queue order and file availability are still checked on each traversal.
  final _indexedEntries = <String, IdedVideo>{};
  int _indexedPrefix = 0;

  IdedVideo? _queueEntry(String id, [PlayerState? snapshot]) {
    final queue = snapshot ?? state;
    final entries =
        queue.videos.isNotEmpty ? queue.videos : queue.offlineVideos;
    // During onChange, state is still the outgoing queue.
    if (!identical(queue, state)) {
      return entries.where((entry) => playbackQueueId(entry) == id).firstOrNull;
    }
    if (_indexedEntries[id] case final cached?) return cached;
    while (_indexedPrefix < entries.length) {
      final entry = entries[_indexedPrefix++];
      final key = playbackQueueId(entry);
      _indexedEntries[key] ??= entry;
      if (key == id) return entry;
    }
    return null;
  }

  PlayerRepeat get _queueRepeatMode => hasMusicRequestSuccessor
      ? PlayerRepeat.noRepeat
      : settings.state.playerRepeatMode;

  bool _canOpenQueueId(String id, [PlayerState? snapshot]) {
    final entry = _queueEntry(id, snapshot);
    return entry != null && _canOpenQueueEntry(entry);
  }

  bool _canOpenQueueEntry(IdedVideo entry) {
    if (isLocalMusicPlaybackId(entry.videoId)) {
      return _authorizedLocalTrack(entry.videoId) != null;
    }
    final fingerprint = switch (entry) {
      Video() => entry.explicitMusicDownload,
      DownloadedVideo() => entry.explicitMusicDownload,
      _ => null,
    };
    return fingerprint == null ||
        readyMusicDownload(_profileDatabase, entry.videoId,
                fingerprint: fingerprint) !=
            null;
  }

  bool _skipUnavailableId(String id, bool automatic) {
    if (!automatic) return false;
    if (_queueEntry(id) case final Video video when state.isAudio) {
      final rolling = _rollingMusicQueue;
      final recommended = _musicMixGenerated.contains(id) ||
          isMusicQueueSuggestion(video) ||
          rolling?._generatedRecordings.contains(video.videoId) == true;
      if (recommended &&
          MusicRecommendationPlayability.forProfile(
                  db, _profileDatabase.profileId)
              .isKnownUnplayable(video)) {
        return true;
      }
    }
    final failed = _failedMusicPreparationsAtEnd;
    return _unavailableMusicOccurrences.contains(id) ||
        failed != null &&
            failed.generation == _videoSwitchGeneration &&
            failed.ids.contains(id);
  }

  bool isMusicQueueOccurrenceUnavailable(String id) =>
      _unavailableMusicOccurrences.contains(id);

  bool isSkippedMusicVersionTarget(String occurrenceId, String videoId,
      {PlaylistReference? playlist}) {
    if (isClosed ||
        _isDisposing ||
        _switchingProfile ||
        db.profileId != _profileDatabase.profileId ||
        !state.isAudio ||
        (playlistReference == null && !_inMusicQueue) ||
        (playlist != null && playlist != playlistReference) ||
        !isMusicQueueOccurrenceUnavailable(occurrenceId)) {
      return false;
    }
    final entry = _queueEntry(occurrenceId);
    return entry is Video &&
        entry.videoId == videoId &&
        supportsPlaybackBackup(entry);
  }

  Future<MusicAlternateUploadStatus> findSkippedMusicVersion(
          String occurrenceId, String videoId,
          {PlaylistReference? playlist,
          required Future<Video?> Function(List<Video>) choose,
          required bool Function() isCurrent}) =>
      _findSkippedMusicVersion(occurrenceId, videoId,
          playlist: playlist, choose: choose, isCurrent: isCurrent);

  String? _firstPlayableQueueId(PlayerState snapshot,
          {bool automatic = false}) =>
      (snapshot.videos.isNotEmpty ? snapshot.videos : snapshot.offlineVideos)
          .map(playbackQueueId)
          .where((id) =>
              !_skipUnavailableId(id, automatic) &&
              _canOpenQueueId(id, snapshot))
          .firstOrNull;

  String? _firstPlayableUpcomingId(PlayerState snapshot,
          {bool automatic = false}) =>
      snapshot.playQueue
          .where((id) =>
              !_skipUnavailableId(id, automatic) &&
              _canOpenQueueId(id, snapshot))
          .firstOrNull;

  String? _nextPlayableQueueId(PlayerState snapshot, {bool automatic = false}) {
    final next = _firstPlayableUpcomingId(snapshot, automatic: automatic);
    if (next != null) return next;
    if (!playlistComplete || _queueRepeatMode != PlayerRepeat.repeatAll) {
      return null;
    }
    return _firstPlayableQueueId(snapshot, automatic: automatic);
  }

  bool get musicPreviousRestartsCurrent =>
      state.position >= const Duration(seconds: 3) &&
      settings.state.musicPreviousTrackPolicy ==
          MusicPreviousTrackPolicy.restartCurrentAfterThreshold &&
      openingMusicEntry == null &&
      _inMusicQueue &&
      canSeekCurrentMedia;

  bool get _keepMusicPausedOnSkip =>
      _inMusicQueue && !intendsPlayback && settings.state.musicKeepPausedOnSkip;

  bool get _pauseAtMusicRepeat =>
      _inMusicQueue &&
      settings.state.musicPauseAtRepeat &&
      (_queueRepeatMode == PlayerRepeat.repeatOne ||
          (_queueRepeatMode == PlayerRepeat.repeatAll &&
              _firstPlayableUpcomingId(state, automatic: true) == null &&
              playlistComplete));

  bool get _hasAutomaticAudioIntent =>
      state.isAudio &&
      state.currentQueueId != null &&
      !_isDisposing &&
      !isClosed &&
      !_switchingProfile &&
      !state.isHidden &&
      !state.isClosing &&
      !NetworkProxy.instance.isChanging &&
      db.profileId == _profileDatabase.profileId &&
      !_sessionTransitionPending &&
      !_backendSwitchPending &&
      intendsPlayback &&
      _sleepAtEndQueueId == null &&
      settings.state.autoplayQueue;

  bool get _hasAutomaticAudioPageIntent =>
      _hasAutomaticAudioIntent && _queueRepeatMode != PlayerRepeat.repeatOne;

  bool get _hasAutomaticMusicIntent =>
      _hasAutomaticAudioPageIntent && _inMusicQueue;

  bool get _mayAdvanceMusic => _hasAutomaticMusicIntent && !playbackInterrupted;

  PlayerRepeat? get _musicReplayMode {
    if (!_inMusicQueue || _waitingForPlaylistUserSkip) return null;
    final mode = _queueRepeatMode;
    return mode == PlayerRepeat.repeatOne ||
            (mode == PlayerRepeat.repeatAll &&
                _nextPlayableQueueId(state, automatic: true) ==
                    state.currentQueueId)
        ? mode
        : null;
  }

  // Keep the Android playback service alive across audio queue boundaries.
  String? get _nextMusicBoundaryId {
    if (!state.isAudio || _queueRepeatMode == PlayerRepeat.repeatOne) {
      return null;
    }
    if (hasMusicRequestSuccessor &&
        _firstPlayableUpcomingId(state, automatic: true) == null) {
      return _musicRequestsBoundary;
    }
    final next = _nextPlayableQueueId(state, automatic: true);
    if (next == null || next == state.currentQueueId) return null;
    final target = _queueEntry(next);
    if (target == null || (target is DownloadedVideo && !target.audioOnly)) {
      return null;
    }
    return next;
  }

  IdedVideo? get _automaticMusicTarget =>
      _mayAdvanceMusic && !_pauseAtMusicRepeat
          ? adjacentMusicEntry(previous: false, automatic: true)
          : null;

  bool get _hasPendingMusicHandoff =>
      _musicHandoff?.generation == _videoSwitchGeneration;

  bool get _canKeepAudioActiveForSkip =>
      (_hasPendingMusicHandoff ||
          (_waitingForPlaylist && _musicEndWait == _MusicEndWait.manualSkip)) &&
      !state.isPlaying &&
      shouldStartPlayback;

  void _takeOverAudioHandoffForSkip({required bool waitForSource}) {
    if (waitForSource) {
      _musicEndWait = _MusicEndWait.manualSkip;
    } else if (_musicEndWait == _MusicEndWait.manualSkip) {
      _releaseMusicEndWait();
    }
    _clearMusicHandoff(endAudioWait: !waitForSource);
  }

  /// The actual automatic traversal, including shuffle and a repeat-all wrap.
  /// The final track of a sleep countdown can play to its end in isolation.
  IdedVideo? get automaticMusicSuccessor =>
      state.isPlaying && state.sleepTracksRemaining != 1
          ? _automaticMusicTarget
          : null;

  IdedVideo? get nativeAlbumSuccessor {
    final current = state.offlineCurrentlyPlaying ?? state.currentlyPlaying;
    final successor = automaticMusicSuccessor;
    if (current == null ||
        successor == null ||
        _backendSwitchPending ||
        _sessionTransitionPending ||
        _preparingSelectedSong ||
        _musicAbRepeat.value?.isActive == true ||
        _queueRepeatMode == PlayerRepeat.repeatOne ||
        _firstPlayableUpcomingId(state, automatic: true) !=
            playbackQueueId(successor) ||
        _hasPendingMusicHandoff) {
      return null;
    }
    final album = _musicAlbumIdentity(current);
    if (album == null ||
        album != _musicAlbumIdentity(successor) ||
        musicTransitionModeTo(successor) != SongTransitionMode.seamless) {
      return null;
    }
    if (current is Video && successor is Video) {
      return nativeCachedAlbumEntry(successor) == null ? null : successor;
    }
    if (current is! DownloadedVideo || successor is! DownloadedVideo) {
      return null;
    }
    final device = isLocalMusicPlaybackId(current.videoId);
    if (device != isLocalMusicPlaybackId(successor.videoId) ||
        (!device &&
            (current.accountId != successor.accountId ||
                current.playbackProvenance?.origin !=
                    successor.playbackProvenance?.origin ||
                verifiedAlbumDownload(_profileDatabase, current) == null ||
                verifiedAlbumDownload(_profileDatabase, successor) == null))) {
      return null;
    }
    return successor;
  }

  Video? nativeCachedAlbumEntry(Video target) {
    final current = state.currentlyPlaying;
    final prepared = _adjacentMusic._songs[playbackQueueId(target)]?.source;
    if (current == null ||
        prepared is! Video ||
        prepared.videoId != target.videoId ||
        current.liveNow == true ||
        target.liveNow == true ||
        target.isUpcoming == true ||
        !target.canRoutePublicly ||
        target.explicitMusicDownload != null ||
        target.downloadPlaybackOnly ||
        current.explicitMusicDownload != null ||
        current.downloadPlaybackOnly ||
        _enabledSponsorTypes.isNotEmpty ||
        !admitsMusicStandby(target)) {
      return null;
    }
    final pin = CachedMusicPlayback.of(prepared);
    final server = pin?.account?.resolve(_profileDatabase);
    if (pin == null ||
        server == null ||
        pin.source(server, target.videoId) == null) {
      return null;
    }
    final currentPin = CachedMusicPlayback.of(current);
    if (currentPin != null) {
      return currentPin.owner == pin.owner && currentPin.account == pin.account
          ? prepared
          : null;
    }
    final route = current.playbackConnection ?? current.backendPlayback;
    return route != null &&
            !route.isInstanceFallback &&
            !route.manualSelection &&
            audioPlaybackRouteIsCurrent(route) &&
            route.matches(server)
        ? prepared
        : null;
  }

  bool advanceNativeAlbumTrack(String successor,
      {required int occurrenceRevision,
      required int queueRevision,
      Video? cachedEntry}) {
    final target = nativeAlbumSuccessor;
    if (target == null ||
        playbackQueueId(target) != successor ||
        occurrenceRevision != playbackOccurrenceRevision ||
        queueRevision != musicQueueRevision) {
      return false;
    }
    if (target is Video &&
        (cachedEntry == null ||
            cachedEntry != nativeCachedAlbumEntry(target))) {
      return false;
    }
    handleMediaEvent(const MediaEvent(state: MediaState.completed),
        nativeMusicBoundary: true, nativeCachedEntry: cachedEntry);
    return true;
  }

  static ({bool device, String id})? _musicAlbumIdentity(IdedVideo? entry) {
    if (entry == null) return null;
    if (isLocalMusicPlaybackId(entry.videoId)) {
      final key = localMusicTrackForPlayback(entry.videoId)?.albumKey;
      return key == null ? null : (device: true, id: key);
    }
    final id = switch (entry) {
      Video() => entry.musicMetadata?.albumPlaylistId,
      DownloadedVideo() => entry.musicMetadata?.albumPlaylistId,
      _ => null,
    };
    return id == null ? null : (device: false, id: id);
  }

  SongTransitionMode musicTransitionModeTo(IdedVideo target) {
    final preferences = settings.state;
    final mode = preferences.songTransitionMode;
    if (mode == SongTransitionMode.seamless ||
        !preferences.preserveAlbumTransitions) {
      return mode;
    }
    final handoff = _musicHandoff;
    final outgoing = handoff != null &&
            handoff.to == playbackQueueId(target) &&
            handoff.from != state.currentQueueId
        ? _queueEntry(handoff.from)
        : state.currentlyPlaying ?? state.offlineCurrentlyPlaying;
    final album = _musicAlbumIdentity(outgoing);
    return album != null && album == _musicAlbumIdentity(target)
        ? SongTransitionMode.seamless
        : mode;
  }

  /// Remains valid across EOF accounting and the incoming decoder's takeover.
  /// A manual selection, even of this same occurrence, starts another handoff.
  bool isAutomaticMusicHandoffTo(String queueId) {
    final handoff = _musicHandoff;
    if (handoff == null ||
        handoff.replay != null ||
        handoff.to != queueId ||
        !_isMusicEntry(_queueEntry(handoff.from)) ||
        _isDisposing ||
        isClosed ||
        _switchingProfile ||
        state.isClosing ||
        state.isHidden ||
        !state.isAudio ||
        playbackInterrupted ||
        _requestedPlaying == false) {
      return false;
    }
    if (handoff.generation == _videoSwitchGeneration) {
      final target = _automaticMusicTarget;
      return handoff.from == state.currentQueueId &&
          target != null &&
          playbackQueueId(target) == queueId;
    }
    final opening = openingMusicEntry;
    return handoff.generation + 1 == _videoSwitchGeneration &&
        (opening == null
            ? _inMusicQueue && state.currentQueueId == queueId
            : playbackQueueId(opening) == queueId);
  }

  void _clearMusicHandoff({bool endAudioWait = false}) {
    final handoff = _musicHandoff;
    if (handoff != null && handoff.to == null) {
      _waitingForPlaylist = false;
    }
    _songGap?.cancel();
    _songGap = null;
    unawaited(_gapSettings?.cancel());
    _gapSettings = null;
    _musicHandoff = null;
    _musicAdvanceDeferredForFocus = false;
    if (handoff != null && endAudioWait) {
      if (handoff.replay != null && _musicEndWait == _MusicEndWait.replay) {
        _musicEndWait = null;
      }
      mapMediaEventToMediaHandler(
          const MediaEvent(state: MediaState.completed));
    }
  }

  bool _canAdvanceMusicHandoff(_MusicHandoff handoff) {
    if (handoff.from != state.currentQueueId ||
        handoff.intentRevision != _transportIntentRevision ||
        !_hasAutomaticAudioIntent) {
      return false;
    }
    final replay = handoff.replay;
    if (replay != null) return replay == _musicReplayMode;
    return handoff.to == null
        ? _hasAutomaticAudioPageIntent
        : handoff.to == _nextMusicBoundaryId;
  }

  bool _maybeStartVideoAutoplayCountdown() {
    if (state.isAudio) return false;
    // An asynchronous playlist checkpoint or duplicate EOF can return after
    // cancellation. Only new playback can arm a countdown on this source again.
    if (_videoAutoplayEndedGeneration == _videoSwitchGeneration) return true;
    if (isTv ||
        !state.isMini ||
        state.isDragging ||
        state.isPip ||
        state.fullScreenState == FullScreenState.fullScreen) {
      return false;
    }
    final from = state.currentQueueId;
    final to = _nextPlayableQueueId(state);
    if (from == null || to == null || to == from) return false;
    final next = _queueEntry(to);
    final owner = (
      generation: _videoSwitchGeneration,
      intentRevision: _transportIntentRevision,
      from: from,
      to: to,
    );
    if (next == null || !_videoAutoplayIsCurrent(owner, state)) return false;

    final token = Object();
    _videoAutoplayEndedGeneration = owner.generation;
    _videoAutoplayOwner = owner;
    _videoAutoplaySettings = settings.stream.listen((updated) {
      if (!updated.autoplayQueue ||
          updated.playerRepeatMode == PlayerRepeat.repeatOne ||
          !_videoAutoplayIsCurrent(owner, state)) {
        _clearVideoAutoplayCountdown();
      }
    });
    _videoAutoplayTimer = Timer.periodic(const Duration(seconds: 1), (timer) {
      if (!_videoAutoplayIsCurrent(owner, state)) {
        _clearVideoAutoplayCountdown();
        return;
      }
      final remaining = videoAutoplayCountdownSeconds - timer.tick;
      if (remaining <= 0) {
        _advanceVideoAutoplay(token);
      } else {
        _videoAutoplayCountdown.value =
            (next: next, secondsRemaining: remaining, token: token);
      }
    });
    _videoAutoplayCountdown.value = (
      next: next,
      secondsRemaining: videoAutoplayCountdownSeconds,
      token: token,
    );
    return true;
  }

  bool _videoAutoplayIsCurrent(
          _VideoAutoplayOwner owner, PlayerState snapshot) =>
      !isClosed &&
      !_isDisposing &&
      !_switchingProfile &&
      !snapshot.isHidden &&
      !snapshot.isClosing &&
      !snapshot.isAudio &&
      !_sessionTransitionPending &&
      shouldStartPlayback &&
      owner.generation == _videoSwitchGeneration &&
      owner.intentRevision == _transportIntentRevision &&
      owner.from == snapshot.currentQueueId &&
      settings.state.autoplayQueue &&
      _queueRepeatMode != PlayerRepeat.repeatOne &&
      owner.to == _nextPlayableQueueId(snapshot);

  void cancelVideoAutoplay(Object token) {
    if (_videoAutoplayCountdown.value?.token == token) {
      _clearVideoAutoplayCountdown();
    }
  }

  void playVideoAutoplayNow(Object token) =>
      _advanceVideoAutoplay(token, userInitiated: true);

  void _advanceVideoAutoplay(Object token, {bool userInitiated = false}) {
    final owner = _videoAutoplayOwner;
    if (owner == null || _videoAutoplayCountdown.value?.token != token) return;
    final advance = _videoAutoplayIsCurrent(owner, state);
    _clearVideoAutoplayCountdown();
    if (advance) {
      playNext(userInitiated: userInitiated);
      _videoAutoplayOpeningGeneration = _videoSwitchGeneration;
    }
  }

  void _clearVideoAutoplayCountdown() {
    if (_videoAutoplayOwner == null) return;
    _videoAutoplayOwner = null;
    _videoAutoplayTimer?.cancel();
    _videoAutoplayTimer = null;
    unawaited(_videoAutoplaySettings?.cancel());
    _videoAutoplaySettings = null;
    _videoAutoplayCountdown.value = null;
  }

  void _advanceAfterSongEnd() {
    if (_maybeStartVideoAutoplayCountdown()) return;
    var handoff = _musicHandoff;
    if (handoff == null || handoff.generation != _videoSwitchGeneration) {
      if (_musicReplayMode == null &&
          ((intendsPlayback && !playbackInterrupted) ||
              (!_inMusicQueue && _nextMusicBoundaryId == null))) {
        playNext(userInitiated: false);
      }
      return;
    }
    if (!_canAdvanceMusicHandoff(handoff)) {
      _clearMusicHandoff(endAudioWait: true);
      return;
    }
    if (playbackInterrupted) {
      _musicAdvanceDeferredForFocus = true;
      _watchSongWaitSettings();
      return;
    }
    _musicAdvanceDeferredForFocus = false;
    if (handoff.replay != null) {
      // Seek/play and a same-entry reload both consume the stored EOF once.
      _clearMusicHandoff();
      _musicEndWait = _MusicEndWait.replay;
      unawaited(_playNextNow());
      return;
    }
    if (handoff.to == null) {
      // A playlist may have reached the end of its loaded page. Count the
      // time already spent awaiting more entries toward the requested gap.
      final target = _nextMusicBoundaryId;
      if (target == null) {
        if (playlistComplete) {
          _clearMusicHandoff(endAudioWait: true);
        } else {
          _watchSongWaitSettings();
        }
        playNext(userInitiated: false);
        return;
      }
      _musicHandoff = handoff = (
        generation: handoff.generation,
        intentRevision: handoff.intentRevision,
        from: handoff.from,
        to: target,
        replay: null,
        elapsed: handoff.elapsed,
      );
    }
    _songGap?.cancel();
    _songGap = null;
    final successor = _automaticMusicTarget;
    final pauseBetweenSongs = handoff.to == _musicRequestsBoundary
        ? settings.state.songTransitionMode == SongTransitionMode.pause
        : successor != null &&
            musicTransitionModeTo(successor) == SongTransitionMode.pause;
    if (pauseBetweenSongs) {
      final remaining =
          Duration(seconds: settings.state.songTransitionSeconds) -
              handoff.elapsed.elapsed;
      if (remaining > Duration.zero) {
        _songGap = Timer(remaining, _advanceAfterSongEnd);
        _watchSongWaitSettings();
        return;
      }
    }
    unawaited(_gapSettings?.cancel());
    _gapSettings = null;
    unawaited(_playNextNow());
  }

  void _watchSongWaitSettings() {
    _gapSettings ??= settings.stream.listen((_) {
      final handoff = _musicHandoff;
      if (handoff == null || handoff.generation != _videoSwitchGeneration) {
        return;
      }
      if (!_canAdvanceMusicHandoff(handoff)) {
        _clearMusicHandoff(endAudioWait: true);
      } else if (_songGap != null) {
        // A known successor needs its configured silence recalculated.
        _advanceAfterSongEnd();
      }
    });
  }

  void addAdjacentMusicListener(ValueChanged<List<IdedVideo>> listener) =>
      _adjacentMusic.add(listener);

  void removeAdjacentMusicListener(ValueChanged<List<IdedVideo>> listener) =>
      _adjacentMusic.remove(listener);

  /// Reconcile only the displayed clock while the failed Music decoder is
  /// replaced. A normal progress event also writes history and runs skips.
  bool correctMusicRecoveryPosition(Duration position,
      {required String occurrence, required int generation}) {
    if (isClosed ||
        _switchingProfile ||
        state.isClosing ||
        !state.isAudio ||
        openingMusicEntry != null ||
        state.currentQueueId != occurrence ||
        playbackPositionGeneration != generation ||
        _pendingModeSwitchSeek != null) {
      return false;
    }
    if (position < state.position) emit(state.copyWith(position: position));
    return true;
  }

  Future<void> onProgress(Duration? position, {MediaEvent? event}) async {
    if (isClosed || _switchingProfile) return;
    _latestDecoderPosition = null;
    final generation = _progressGeneration;
    final sponsorRevision = _sponsorTransportRevision;
    final videoId = state.currentlyPlaying?.videoId ??
        state.offlineCurrentlyPlaying?.videoId;
    final newPosition = position ?? Duration.zero;
    // Pause/background must see the latest position even while storage is busy.
    emit(state.copyWith(
        position: newPosition,
        mediaEvent: event ?? state.mediaEvent,
        bufferedPosition:
            event?.bufferedPositionAfter(state.bufferedPosition) ??
                state.bufferedPosition));
    await saveProgress(newPosition.inSeconds);
    if (isClosed ||
        generation != _progressGeneration ||
        state.position != newPosition ||
        videoId !=
            (state.currentlyPlaying?.videoId ??
                state.offlineCurrentlyPlaying?.videoId)) return;
    log.fine("video progress event");

    final loop = _musicAbRepeat.value;
    final repeatingPassage = state.isAudio &&
        loop?.generation == backendPlaybackGeneration &&
        loop?.isActive == true;
    if (!repeatingPassage && sponsorRevision == _sponsorTransportRevision) {
      _applySponsorSkip(newPosition.inMilliseconds);
    }
  }

  void _clearMusicSkipNotice() {
    _timers.remove('music-skip-notice')?.cancel();
    _musicSkipNotice.value = null;
  }

  void _showMusicSkipNotice(MusicSkipReason reason) {
    if (isClosed ||
        _isDisposing ||
        _switchingProfile ||
        state.isClosing ||
        state.isHidden ||
        state.isPip ||
        WidgetsBinding.instance.lifecycleState != AppLifecycleState.resumed) {
      return;
    }
    // Consecutive failures share one notice, without queueing more messages.
    _musicSkipNotice.value = reason;
    _debounce(
        'music-skip-notice', const Duration(seconds: 3), _clearMusicSkipNotice);
  }

  // History and upcoming change before the new decoder mounts. A second
  // skip must move from the requested occurrence, even on a slow connection.
  String? get _traversalQueueId {
    final opening = openingMusicEntry;
    if (opening != null) return playbackQueueId(opening);
    final pending = _pendingInstanceSelection;
    final target = pending?.queueTarget;
    if (_sessionTransitionPending &&
        pending?.generation == _videoSwitchGeneration &&
        target != null &&
        _queueEntry(target) != null) {
      return target;
    }
    return state.currentQueueId;
  }

  Future<void> _playNextNow(
      {bool userInitiated = false,
      MusicSkipReason? failedSong,
      bool keepMediaSessionActive = false,
      bool nativeMusicBoundary = false,
      Video? nativeCachedEntry}) async {
    _clearVideoAutoplayCountdown();
    final skipUnavailable = failedSong != null;
    final skipped = userInitiated || _waitingForPlaylistUserSkip;
    final skipKnownFailures = !skipped || _inMusicQueue;
    final next = _firstPlayableUpcomingId(state, automatic: skipKnownFailures);
    if (hasMusicRequestSuccessor && next == null) {
      if (keepMediaSessionActive) {
        _takeOverAudioHandoffForSkip(waitForSource: shouldStartPlayback);
      }
      final generation = _videoSwitchGeneration;
      final advanced =
          await _musicRequests.advance(userInitiated: userInitiated);
      if (advanced && failedSong != null) _showMusicSkipNotice(failedSong);
      if (!advanced && generation == _videoSwitchGeneration) {
        if (_musicEndWait == _MusicEndWait.manualSkip) _releaseMusicEndWait();
        _clearMusicHandoff(endAudioWait: true);
        if (!userInitiated) pause();
      }
      return;
    }
    final repeat = skipUnavailable && _queueRepeatMode == PlayerRepeat.repeatOne
        ? PlayerRepeat.noRepeat
        : _queueRepeatMode;
    final skippingRepeatedSong = skipped && _inMusicQueue;
    if (next == null &&
        !playlistComplete &&
        (repeat != PlayerRepeat.repeatOne || skippingRepeatedSong)) {
      _rollingMusicQueue?.schedule();
      if (keepMediaSessionActive) {
        _takeOverAudioHandoffForSkip(
            waitForSource: shouldStartPlayback && playlistLoadingError == null);
      }
      // The end of a loaded page is not the end of the playlist. Keep the
      // current item until more metadata arrives or the user retries a failure.
      _waitingForPlaylist = true;
      _waitingForPlaylistUserSkip = skipped;
      playlistLoadingRevision.value++;
      return;
    }
    _waitingForPlaylistUserSkip = false;
    if (next == null && repeat == PlayerRepeat.noRepeat) {
      if (keepMediaSessionActive) {
        _takeOverAudioHandoffForSkip(waitForSource: false);
      }
      return;
    }
    final pauseAtRepeat = !skipUnavailable && !skipped && _pauseAtMusicRepeat;
    final keepPaused = skipped && _keepMusicPausedOnSkip;
    final repeatsCurrent = repeat == PlayerRepeat.repeatOne &&
        (!skippingRepeatedSong || next == null);
    if (repeatsCurrent || (pauseAtRepeat && _musicReplayMode != null)) {
      if (keepMediaSessionActive) {
        _takeOverAudioHandoffForSkip(waitForSource: false);
      }
      if (pauseAtRepeat) pause();
      final IdedVideo? entry =
          state.currentlyPlaying ?? state.offlineCurrentlyPlaying;
      if (entry != null && _isMusicHistoryEntry(entry)) {
        unawaited(_finishMusicListening());
        _activeHistoryWrite?.cancel();
        _activeHistoryWrite = _beginHistoryWrite(entry, fromMusic: true);
      }
      seek(Duration.zero);
      if (!pauseAtRepeat && !keepPaused) play();
    } else if (state.videos.isNotEmpty || state.offlineVideos.isNotEmpty) {
      unawaited(_finishLearning(skipped: skipped && !skipUnavailable));
      final toPlay = next ??
          (repeat == PlayerRepeat.repeatAll
              ? _firstPlayableQueueId(state, automatic: skipKnownFailures)
              : null);
      if (keepMediaSessionActive) {
        _takeOverAudioHandoffForSkip(
            waitForSource:
                toPlay != null && !keepPaused && shouldStartPlayback);
      }
      if (toPlay == null) return;
      _sessionTransitionPending = true;
      final currentVideoId = _traversalQueueId;
      if (currentVideoId != null) {
        var newPlayedVideos = List<String>.from(state.playedVideos)
          ..add(currentVideoId);
        emit(state.copyWith(playedVideos: newPlayedVideos));
      }

      if (next != null) {
        final remaining = ListQueue.of(state.playQueue)..remove(next);
        final passed = state.playQueue
            .takeWhile((id) => id != next)
            .where((id) => _skipUnavailableId(id, skipKnownFailures))
            .toList();
        if (passed.isNotEmpty) {
          remaining.removeWhere(passed.toSet().contains);
        }
        emit(state.copyWith(
            playQueue: remaining,
            playedVideos: [...state.playedVideos, ...passed]));
        if (failedSong != null ||
            (!skipped && _inMusicQueue && passed.isNotEmpty)) {
          _showMusicSkipNotice(failedSong ?? MusicSkipReason.unplayable);
        }
        await _switchQueueSuccessor(_queueEntry(next)!,
            automatic: !skipped,
            nativeMusicBoundary: nativeMusicBoundary,
            nativeCachedEntry: nativeCachedEntry,
            selectedByUser: skipped && !skipUnavailable,
            playing: keepPaused ? false : null);
      } else if (repeat == PlayerRepeat.repeatAll) {
        // Publish the new cycle before metadata loads. If its first occurrence
        // fails synchronously, the terminal handler sees the new shuffle order.
        final prepareCycle = _inMusicQueue;
        if (failedSong != null) _showMusicSkipNotice(failedSong);
        emit(state.copyWith(
            playedVideos: [],
            playQueue: prepareCycle
                ? _upcomingQueueExcluding({toPlay},
                    shuffled: musicQueueShuffled)
                : ListQueue<String>()));
        final switching = _switchQueueSuccessor(_queueEntry(toPlay)!,
            automatic: !skipped && !pauseAtRepeat,
            selectedByUser: skipped && !skipUnavailable,
            playing: pauseAtRepeat || keepPaused ? false : null);
        final generation = _videoSwitchGeneration;
        await switching;
        if (prepareCycle || isClosed || generation != _videoSwitchGeneration)
          return;
        generatePlayQueue();
      }
    }
  }

  Future<void> _switchQueueSuccessor(IdedVideo target,
      {required bool automatic,
      bool selectedByUser = false,
      bool? playing,
      bool nativeMusicBoundary = false,
      Video? nativeCachedEntry}) {
    final handoff = _musicHandoff;
    if (automatic &&
        handoff != null &&
        handoff.generation == _videoSwitchGeneration &&
        handoff.to == playbackQueueId(target)) {
      return _switchToVideo(target,
          preserveMusicHandoff: true,
          requestedFocus: nativeMusicBoundary,
          nativeMusicBoundary: nativeMusicBoundary,
          resolvedVideo: nativeCachedEntry,
          automatic: true);
    }
    final musicTraversal = state.isAudio && _isMusicEntry(target);
    if (playing != null || musicTraversal) {
      if (target is DownloadedVideo &&
          target.profileId != _profileDatabase.profileId) {
        return Future.value();
      }
      return _switchToVideo(target,
          playing: playing,
          automatic: automatic,
          musicLearningSource: selectedByUser
              ? MusicPlaybackSource.selected
              : MusicPlaybackSource.autoplay,
          skipUnavailable: musicTraversal && playing != false);
    }
    return target is Video
        ? switchToVideo(target)
        : switchToOfflineVideo(target as DownloadedVideo);
  }

  void playNext({bool userInitiated = true}) {
    // Play now and Next can arrive together as the mini countdown disappears.
    // Consume that advance once, but allow Previous to reverse it immediately.
    if (!state.isAudio &&
        _sessionTransitionPending &&
        _videoAutoplayOpeningGeneration == _videoSwitchGeneration) {
      return;
    }
    if (hasMusicRequestSuccessor &&
        _firstPlayableUpcomingId(state) == null &&
        _musicRequests._transitioning) {
      return;
    }
    // A manual skip can take over an EOF handoff without dropping the wake
    // lock. Give it priority over the automatic playlist wait's cooldown.
    final keepMediaSessionActive = userInitiated && _canKeepAudioActiveForSkip;
    if (userInitiated) {
      _failedMusicPreparationsAtEnd = null;
      _cancelMusicSelection();
      if (!keepMediaSessionActive) _clearMusicHandoff();
    }
    // A second manual command can supersede a pending skip. Duplicate
    // completion events still belong to the item we are leaving.
    if (userInitiated || !_sessionTransitionPending) {
      unawaited(_playNextNow(
          userInitiated: userInitiated,
          keepMediaSessionActive: keepMediaSessionActive));
    }
  }

  bool _isUnavailableSong(Object error, {bool includeChoices = true}) => error
          is MusicAlternateUploadResult
      ? error.status == MusicAlternateUploadStatus.exhausted ||
          (includeChoices && error.status == MusicAlternateUploadStatus.choose)
      : isPrivateRecordingPlaceholder(error) ||
          classifyMusicAlternateFailure(error) ==
              MusicAlternateUploadStatus.exhausted;

  bool get _canAdvancePastFailedMusicOccurrence =>
      _nextPlayableQueueId(state, automatic: true) != null ||
      hasMusicRequestSuccessor ||
      (!playlistComplete &&
          (_rollingMusicQueue != null || _playlistLoader != null) &&
          playlistLoadingError == null);

  bool _canSkipFailedMusicOccurrence({required bool afterStall}) =>
      (afterStall || canSkipUnavailablePlaylistOccurrence) &&
      _hasAutomaticAudioIntent &&
      !playbackInterrupted &&
      !_preparingSelectedSong;

  /// Called after source recovery reports a recording-specific failure while
  /// opening the song. Explicit selections retain their opening error.
  bool trySkipUnavailableMusicOccurrence({
    required int generation,
    required String occurrenceId,
  }) =>
      _trySkipFailedMusicOccurrence(
          generation: generation,
          occurrenceId: occurrenceId,
          afterStall: false);

  /// A song that already played can fail after the user starts or resumes its
  /// queue. Keep that queue moving when this occurrence's recovery is exhausted.
  bool trySkipStalledMusicOccurrence({
    required int generation,
    required String occurrenceId,
  }) =>
      _trySkipFailedMusicOccurrence(
          generation: generation, occurrenceId: occurrenceId, afterStall: true);

  bool trySkipStalledLocalMusicOccurrence({
    required int generation,
    required String occurrenceId,
  }) {
    final loop = _musicAbRepeat.value;
    if (!_hasAutomaticMusicIntent ||
        _pauseAtMusicRepeat ||
        (loop?.generation == generation && loop?.isActive == true)) {
      return false;
    }
    return _trySkipFailedMusicOccurrence(
        generation: generation, occurrenceId: occurrenceId, afterStall: true);
  }

  bool _trySkipFailedMusicOccurrence({
    required int generation,
    required String occurrenceId,
    required bool afterStall,
  }) {
    if (isClosed ||
        _isDisposing ||
        _switchingProfile ||
        state.isClosing ||
        state.isHidden ||
        (_sessionOwner != null && _sessionOwner != this) ||
        db.profileId != _profileDatabase.profileId ||
        generation != backendPlaybackGeneration ||
        occurrenceId != state.currentQueueId ||
        !_inMusicQueue) {
      return false;
    }
    if (afterStall && !_canSkipFailedMusicOccurrence(afterStall: true)) {
      return false;
    }
    final newlyUnavailable = _unavailableMusicOccurrences.add(occurrenceId);
    if (afterStall && !_canAdvancePastFailedMusicOccurrence) {
      if (newlyUnavailable) _unavailableMusicOccurrences.remove(occurrenceId);
      return false;
    }
    _rollingMusicQueue?.schedule();
    if (!_canSkipFailedMusicOccurrence(afterStall: afterStall)) return false;
    if (_nextPlayableQueueId(state, automatic: true) == null &&
        !hasMusicRequestSuccessor) {
      if (!_canAdvancePastFailedMusicOccurrence) return false;
      _waitingForUnavailableSong = (
        reason: afterStall
            ? PlaybackFailureReason.temporaryStreamFailure
            : PlaybackFailureReason.uploadUnavailable,
        intentRevision: _transportIntentRevision,
      );
      return true;
    }
    _automaticMusicSwitch = null;
    // Source failures bypass the normal EOF handoff and song-transition gap.
    _musicEndWait = _MusicEndWait.skipUnavailable;
    unawaited(_playNextNow(
        failedSong:
            afterStall ? MusicSkipReason.stalled : MusicSkipReason.unplayable));
    return true;
  }

  void playPrevious() {
    final keepMediaSessionActive = _canKeepAudioActiveForSkip;
    _cancelMusicSelection();
    if (!keepMediaSessionActive) _clearMusicHandoff();
    _waitingForPlaylist = false;
    _waitingForPlaylistUserSkip = false;
    final keepPaused = _keepMusicPausedOnSkip;
    final toPlay =
        musicPreviousRestartsCurrent ? null : _previousPlayableEntry();
    if (keepMediaSessionActive) {
      _takeOverAudioHandoffForSkip(
          waitForSource: toPlay != null && !keepPaused && shouldStartPlayback);
    }
    if (toPlay != null) {
      unawaited(_finishLearning(skipped: true));
      _sessionTransitionPending = true;
      final currentVideoId = _traversalQueueId;
      var playQueue = ListQueue<String>.from(state.playQueue);
      if (currentVideoId != null) {
        playQueue.addFirst(currentVideoId);
      }

      final playedVideos = List<String>.from(state.playedVideos)
        ..removeAt(toPlay.index);
      emit(state.copyWith(playQueue: playQueue, playedVideos: playedVideos));
      unawaited(_switchQueueSuccessor(toPlay.entry,
          automatic: false,
          selectedByUser: true,
          playing: keepPaused ? false : null));
    } else {
      seek(Duration.zero);
      if (!keepPaused) play();
    }
  }

  void _setPlaying(bool playing) {
    emit(state.copyWith(isPlaying: playing));
  }

  void _releaseMusicEndWait() {
    if (_musicEndWait == null) return;
    _musicEndWait = null;
    mapMediaEventToMediaHandler(const MediaEvent(state: MediaState.completed));
  }

  void _abandonMusicSelection({bool keepEndWait = false}) {
    _releaseMusicStartupPriority(_pendingStartupBudget?.budget);
    _preparingHistoryWrite?.cancel();
    _preparingHistoryWrite = null;
    _preparingSelectedSong = false;
    _adjacentMusic.schedule();
    if (!keepEndWait && _musicEndWait == _MusicEndWait.selection) {
      _releaseMusicEndWait();
    }
    manualMusicPreparer?.cancelMusicSelection();
    _musicHomeWidget?.refresh();
  }

  void _cancelMusicSelection(
      {bool keepEndWait = false, bool keepDiscoveryPlayer = false}) {
    if (!keepDiscoveryPlayer || _runtimeAudio?.preparingForDiscovery != true) {
      _runtimeAudio?.cancelColdMusicDecoder();
    }
    if (!keepDiscoveryPlayer) _runtimeAudio?.cancelBrowseMusicAudio();
    _pendingMusicTrace?.trace.finish(MusicPlaybackOutcome.cancelled);
    _pendingMusicTrace = null;
    _decoderMusicTrace?.trace.finish(MusicPlaybackOutcome.cancelled);
    _decoderMusicTrace = null;
    _retireMusicTap();
    _dismissPreviousMusicQueue();
    _musicSelectionRequestRevision++;
    _clearMusicUploadChoice();
    _abandonMusicSelection(keepEndWait: keepEndWait);
  }

  /// Publish the tapped occurrence before route resolution or decoder work.
  Future<void> selectMusicOccurrence(MusicSelectionOccurrence occurrence,
          Future<void> Function(bool Function() current) play,
          {bool Function()? isCurrent,
          bool showOpeningPlayer = false,
          Route<dynamic>? openingRoute}) =>
      _selectMusicOccurrence(occurrence, play,
          isCurrent: isCurrent,
          showOpeningPlayer: showOpeningPlayer,
          openingRoute: openingRoute);

  Future<void> _selectMusicOccurrence(MusicSelectionOccurrence occurrence,
      Future<void> Function(bool Function() current) play,
      {bool Function()? isCurrent,
      bool retry = false,
      _MusicRecordingBackup? backupAttempt,
      ({Video video, Server server})? instanceChoice,
      bool showOpeningPlayer = false,
      Route<dynamic>? openingRoute}) {
    final scope = _playbackSessionScope;
    if (scope == null || isCurrent?.call() == false) return Future.value();
    final pending = _musicTap;
    if (pending != null &&
        pending.current &&
        pending.occurrence == occurrence &&
        musicSelectionFeedback.value?.failed == false) {
      return pending.done.future;
    }
    _cancelMusicSelection(
        keepEndWait: true,
        keepDiscoveryPlayer: occurrence.entry is Video &&
            !_offlineOnlyMusicOpening(occurrence.entry));
    captureManualMusicReadiness?.call();
    _musicSelectionBackupRevision = null;
    final tap = _musicTap = _MusicTap(this, occurrence, play, isCurrent, scope,
        backupAttempt, instanceChoice, showOpeningPlayer, openingRoute,
        retry: retry);
    _preparingSelectedSong = true;
    _observeMusicSelectionSession();
    if (occurrence.entry case final Video song
        when !retry &&
            backupAttempt == null &&
            instanceChoice == null &&
            !_offlineOnlyMusicOpening(song)) {
      tap.releaseRecommendation =
          service.retainMusicRecommendation(song, isCurrent: () => tap.current);
      final openingSource =
          service.musicOpeningSource(song.videoId, selection: song);
      final releaseDecoder = _runtimeAudio?.retainBrowseMusicAudio(
          openingSource, () => tap.current);
      final releaseOpening = BrowseMusicOpening.instance
          .retain(openingSource, isCurrent: () => tap.current);
      if (releaseDecoder != null || releaseOpening != null) {
        tap.releaseOpening = () {
          releaseDecoder?.call();
          releaseOpening?.call();
        };
      }
    } else {
      _runtimeAudio?.cancelBrowseMusicAudio();
    }
    musicSelectionFeedback.value = MusicSelectionStatus(occurrence,
        showOpeningPlayer: showOpeningPlayer,
        deferPlayerSurface: showOpeningPlayer &&
            ownsAudioDecoder &&
            !state.hasVideo &&
            !_offlineOnlyMusicOpening(occurrence.entry),
        openingRoute: openingRoute);
    // Feedback identifies a matching preload for handoff. Its listeners and
    // the ensuing cancellation of background checks can each replace this
    // tap synchronously. Only the latest tap can own priority or start work.
    if (!identical(_musicTap, tap)) return tap.done.future;
    _prioritizeMusicStartup(tap.startupBudget, occurrence.entry,
        retry: tap.retry);
    if (identical(_musicTap, tap)) unawaited(_runMusicTap(tap));
    return tap.done.future;
  }

  Future<void> retryMusicSelection(MusicSelectionStatus expected) {
    final tap = _musicTap;
    if (!expected.failed ||
        tap == null ||
        !identical(expected, musicSelectionFeedback.value)) {
      return Future.value();
    }
    if (!tap.current || tap.isCurrent?.call() == false) {
      cancelPendingMusicSelection();
      return Future.value();
    }
    return _selectMusicOccurrence(tap.occurrence, tap.play,
        isCurrent: tap.isCurrent,
        retry: true,
        instanceChoice: tap.instanceChoice,
        showOpeningPlayer: tap.showOpeningPlayer,
        openingRoute: tap.openingRoute);
  }

  Future<void> tryMusicSelectionBackup(MusicSelectionStatus expected) {
    final tap = _musicTap;
    final backup = tap?.offeredBackup;
    if (tap == null ||
        backup == null ||
        !tap.current ||
        !identical(expected, musicSelectionFeedback.value)) {
      return Future.value();
    }
    tap.offeredBackup = null;
    return _selectMusicOccurrence(tap.occurrence, tap.play,
        isCurrent: tap.isCurrent,
        backupAttempt: backup,
        showOpeningPlayer: tap.showOpeningPlayer,
        openingRoute: tap.openingRoute);
  }

  Video? musicSelectionInstanceEntry(MusicSelectionStatus expected) {
    final tap = _musicTap;
    final video = tap?.refusedInstanceEntry;
    if (tap == null ||
        !tap.current ||
        !identical(expected, musicSelectionFeedback.value) ||
        expected.failure?.offersNadekoInstanceChoice != true ||
        video == null ||
        !video.canRoutePublicly ||
        !canPlayVideoOnInstance(video) ||
        (tap.committed &&
            (!identical(video, state.currentlyPlaying) ||
                !canChangePlaybackInstance))) {
      return null;
    }
    return video;
  }

  Future<void> selectMusicSelectionInstance(
      MusicSelectionStatus expected, Server choice,
      {required int expectedGeneration}) {
    final video = musicSelectionInstanceEntry(expected);
    final tap = _musicTap;
    if (video == null ||
        tap == null ||
        tap.committed ||
        expectedGeneration != playbackInstanceChoiceGeneration) {
      return Future.value();
    }
    return _selectMusicOccurrence(tap.occurrence, tap.play,
        isCurrent: tap.isCurrent,
        instanceChoice: (video: video, server: choice),
        showOpeningPlayer: tap.showOpeningPlayer,
        openingRoute: tap.openingRoute);
  }

  IdedVideo? get selectedMusicOpeningEntry =>
      _musicTap?.openingGeneration == _videoSwitchGeneration
          ? openingMusicEntry
          : null;

  int _musicSelectionPresentationRevision = 0;

  /// Only the callback submitted for this still-current row owns its tap.
  bool get ownsOriginatingMusicSelection =>
      _originatingMusicTap?.current == true;

  /// Async navigation may operate only on the presentation that started it.
  int get musicSelectionPresentationRevision =>
      _musicSelectionPresentationRevision;

  void _dismissMusicPresentation() {
    _musicSelectionPresentationRevision++;
    final tap = _musicTap;
    if (tap == null) return;
    if (musicSelectionFeedback.value?.failed == true) {
      cancelPendingMusicSelection();
      return;
    }
    tap.presentationDismissed = true;
    musicSelectionFeedback.value = null;
  }

  void dismissMusicOpeningPlayer({bool minimize = true}) {
    _dismissMusicPresentation();
    if (minimize) _showMiniPlayerSurface();
  }

  void cancelPendingMusicSelection() {
    final tap = _musicTap;
    if (tap == null) return;
    if (tap.committed && musicSelectionFeedback.value == null) {
      _retireMusicTap();
    } else {
      _cancelMusicSelection();
    }
  }

  bool get _canPrepareMusicSelection =>
      manualMusicPreparer != null &&
      (_inMusicQueue ||
          (_musicTap != null && state.isAudio && state.hasVideo)) &&
      !state.isHidden &&
      !state.isClosing &&
      (state.isPlaying ||
          (_musicTap != null &&
              state.currentQueueId != null &&
              !_backendSwitchPending) ||
          _musicHandoff != null ||
          _musicEndWait != null);

  bool _isMusicHistoryEntry(IdedVideo entry) =>
      isLocalMusicPlaybackId(entry.videoId) ||
      _musicHistoryEntries.contains(playbackQueueId(entry));

  PlaybackHistoryWrite? _beginHistoryWrite(IdedVideo entry, {bool? fromMusic}) {
    if (fromMusic ?? _isMusicHistoryEntry(entry)) {
      return _profileDatabase
          .beginMusicListening(musicListeningTrackId(entry.videoId));
    }
    return _profileDatabase.beginPlaybackHistory(
        PlaybackHistoryOrigin.video, entry.videoId);
  }

  void _recordMusicListeningStart() {
    final write = _activeHistoryWrite;
    if (write == null || write.origin != PlaybackHistoryOrigin.music) return;
    final online = state.currentlyPlaying;
    final offline = state.offlineCurrentlyPlaying;
    final id = online?.videoId ?? offline?.videoId;
    if (id == null || musicListeningTrackId(id) != write.videoId) return;

    // Consume this occurrence before storage yields. Native acknowledgments,
    // seek and ordinary pause/resume can all produce another play event.
    _activeHistoryWrite = null;
    final saved = isLocalMusicPlaybackId(id)
        ? null
        : offline ?? (online == null ? null : _explicitDownload(online));
    final entry = HistoryVideoCache(
      write.videoId,
      online?.title ?? offline?.title ?? '',
      online?.author ?? offline?.author,
      ImageObject.getBestThumbnail(online?.videoThumbnails ?? const [])?.url ??
          '',
      authorId: online?.authorId,
      lengthSeconds: online?.lengthSeconds ?? offline?.lengthSeconds,
      musicMetadata: online?.musicMetadata ?? offline?.musicMetadata,
      playedFromDownload: saved != null,
      downloadAccountId: saved?.accountId,
    )..rememberPlaybackSource(online, profileId: write.profileId);
    final playlist = _playlistEntries.containsKey(state.currentQueueId)
        ? _playlistReference
        : null;
    unawaited(_finishMusicListening());
    final started = write
        .record(entry, playlist: playlist, trackElapsed: true)
        .catchError((Object error) {
      log.fine('Could not record Music history (${error.runtimeType})');
    });
    _musicListeningPlayback = _MusicListeningPlayback(write, started);
  }

  Future<_PreparedMusicSelection?> _prepareMusicSelection(
      IdedVideo entry, Duration startAt,
      {bool? fromMusic,
      bool exactStartAt = false,
      void Function(Object error)? onUnavailable,
      bool Function()? canCommit}) {
    final request = _musicSelectionRequestRevision;
    final database = db;
    final profile = db.profileId;
    final proxy = NetworkProxy.instance.config;
    bool current() =>
        !isClosed &&
        !_isDisposing &&
        !_switchingProfile &&
        request == _musicSelectionRequestRevision &&
        identical(db, database) &&
        profile == db.profileId &&
        identical(proxy, NetworkProxy.instance.config) &&
        !NetworkProxy.instance.isChanging &&
        (canCommit?.call() ?? true);
    return _withStagedNetworkObservation(
        current,
        () => _withMusicStartupBudget(
            entry,
            () => _prepareSelectedEntry(entry, startAt,
                fromMusic: fromMusic,
                exactStartAt: exactStartAt,
                onUnavailable: onUnavailable,
                canCommit: canCommit)));
  }

  Future<_PreparedMusicSelection?> _prepareSelectedEntry(
      IdedVideo entry, Duration startAt,
      {bool? fromMusic,
      bool exactStartAt = false,
      void Function(Object error)? onUnavailable,
      bool Function()? canCommit}) async {
    _preparingHistoryWrite = _beginHistoryWrite(entry, fromMusic: fromMusic);
    _preparingSelectedSong = true;
    _adjacentMusic.suspendRolling(entry);
    _musicHomeWidget?.refresh();
    final request = _musicSelectionRequestRevision;
    final intent = _transportIntentRevision;
    final preparer = manualMusicPreparer!;
    final tap = _originatingMusicTap;
    final database = _profileDatabase;
    final proxy = NetworkProxy.instance.config;
    final occurrenceId = playbackQueueId(entry);
    final originOnly = _playlistKeepsPlaybackOnOrigin(occurrenceId);
    final library = LocalMusicLibrary.instance;
    final localSelection = library.selectionId;
    var triedInstanceFallback = false;
    var retryableStreamFailure = false;
    bool reserveInstanceFallback(Video _) {
      if (triedInstanceFallback) return false;
      triedInstanceFallback = true;
      return true;
    }

    bool current() =>
        !isClosed &&
        !_isDisposing &&
        !_switchingProfile &&
        !state.isClosing &&
        !state.isHidden &&
        state.isAudio &&
        _musicSelectionRequestRevision == request &&
        identical(preparer, manualMusicPreparer) &&
        identical(database, _profileDatabase) &&
        database.profileId == db.profileId &&
        !NetworkProxy.instance.isChanging &&
        identical(proxy, NetworkProxy.instance.config) &&
        originOnly == _playlistKeepsPlaybackOnOrigin(occurrenceId) &&
        (canCommit?.call() ?? true);
    bool mayRecover() =>
        current() &&
        (onUnavailable == null ||
            (intent == _transportIntentRevision && !playbackInterrupted));
    ({
      Video entry,
      BackendPlayback route,
      MusicStreamingQuality quality,
      Object error
    })? terminalAudio;
    void recordTerminalAudio() {
      final observation = terminalAudio;
      if (observation != null &&
          current() &&
          intent == _transportIntentRevision &&
          intendsPlayback &&
          !playbackInterrupted) {
        _recordTerminalMusicPlayability(
            observation.entry, observation.route, observation.error,
            quality: observation.quality);
      }
    }

    try {
      var savedSponsors = const <SponsorSegment>[];
      if (entry is Video) {
        final resolved = await _resolvePlaybackVideo(entry,
            audio: true,
            active: current,
            stagedChoice: onUnavailable == null,
            canFindAlternate: mayRecover,
            reserveInstanceFallback: reserveInstanceFallback,
            onPrepared: (source) {
          savedSponsors = source.download.playbackSponsorSegments;
        });
        if (!current() || resolved == null) return null;
        entry = resolved;
        if (resolved.explicitMusicDownload != null) {
          savedSponsors =
              _explicitDownload(resolved)?.playbackSponsorSegments ?? const [];
        }
      } else if (entry is DownloadedVideo) {
        if (entry.profileId != database.profileId) {
          throw StateError('This audio file belongs to another profile');
        }
        if (isLocalMusicPlaybackId(entry.videoId)) {
          final track = _authorizedLocalTrack(entry.videoId);
          if (track == null) throw StateError('Local music file unavailable');
          entry = localMusicPlaybackEntry(track, database.profileId,
              occurrenceId: entry.videoId);
        }
        savedSponsors = entry.playbackSponsorSegments;
      }
      _SponsorInterval? openingSkip(IdedVideo candidate) {
        if (exactStartAt ||
            (candidate is Video &&
                (candidate.liveNow == true || candidate.isUpcoming == true))) {
          return null;
        }
        final length = candidate is Video
            ? candidate.lengthSeconds
            : (candidate as DownloadedVideo).lengthSeconds;
        final sponsorTypes = _enabledSponsorTypes;
        final cached = candidate is Video &&
                candidate.explicitMusicDownload == null &&
                CachedMusicPlayback.of(candidate) == null
            ? _sponsorMemory[
                _sponsorCacheKey(musicTimelineId(candidate), sponsorTypes)]
            : null;
        final remote = cached != null && cached.expires.isAfter(DateTime.now())
            ? _sponsorIntervals(cached.segments, sponsorTypes,
                videoLength: length ?? 0)
            : const <_SponsorInterval>[];
        final intervals = remote.isEmpty
            ? _sponsorIntervals(savedSponsors, sponsorTypes,
                videoLength: length ?? 0)
            : remote;
        return intervals
            .where((segment) =>
                segment.first <= startAt.inMilliseconds &&
                startAt.inMilliseconds < segment.last)
            .firstOrNull;
      }

      var skipDownload = false;
      Video? primaryWithoutRendition;
      MissingMusicPlaybackRecovery? missingMusic;
      void reportAudioFailure(ManualMusicSourceFailure failure) {
        if (failure.refreshNetworkHandoff ||
            failure.cause is PlaybackNetworkOffline ||
            failure.cause is PlaybackNetworkRecoveryInProgress ||
            failure.reason == PlaybackFailureReason.networkOffline) {
          return;
        }
        final failed = entry;
        if (!current() ||
            failed is! Video ||
            isLocalMusicPlaybackId(failed.videoId) ||
            failed.explicitMusicDownload != null ||
            CachedMusicPlayback.of(failed) != null) {
          return;
        }
        final noRendition = failure.cause is NoPlayableMusicRendition;
        if (noRendition && failed.hasIncompletePlaybackMetadata) {
          (missingMusic ??= MissingMusicPlaybackRecovery())
              .hasUnconfirmedRoute = true;
        }
        final unconfirmed =
            noRendition && missingMusic?.hasUnconfirmedRoute == true;
        if (failure.failedRemoteSource case final source? when !unconfirmed) {
          terminalAudio = (
            entry: failed,
            route: source.route,
            quality: source.quality,
            error: failure.cause
          );
        }
        if (tap == null || !tap.current) return;
        service.discardPreparedMusic(failed);
        final route = failed.playbackConnection ?? failed.backendPlayback;
        final nadekoRefused =
            isNadekoAudioRefusal(failure.cause, route?.server);
        tap.recordFailure(
            failed,
            RecordingPlaybackFailure(
                error: nadekoRefused
                    ? PlaybackFailureReason.nadekoMediaRefused
                    : failure.cause,
                instance: route?.server,
                stage: RecordingFailureStage.audio,
                webPlayerVideoId: noRendition && route != null
                    ? RecordingPlaybackFailure.webPlayerIdFor(failed)
                    : null,
                reason: nadekoRefused
                    ? PlaybackFailureReason.nadekoMediaRefused
                    : unconfirmed
                        ? PlaybackFailureReason.temporaryStreamFailure
                        : failure.reason));
      }

      while (current()) {
        terminalAudio = null;
        if (tap != null && entry is Video) {
          final route = entry.playbackConnection ?? entry.backendPlayback;
          tap.trackNadekoAttempt(
              entry, route?.server, RecordingFailureStage.audio);
        }
        if (entry is Video && entry.playbackSourceId is MusicAlternateUpload) {
          savedSponsors = const [];
          if (!(entry.playbackSourceId as MusicAlternateUpload).sameRecording) {
            startAt = Duration.zero;
          }
        }
        final skip = openingSkip(entry);
        final position =
            skip == null ? startAt : Duration(milliseconds: skip.last);
        retryableStreamFailure = false;
        try {
          final ready = await preparer.prepareMusicSelection(
              entry, position, current,
              skipDownload: skipDownload, onSourceFailure: reportAudioFailure);
          if (!current()) break;
          if (!ready) {
            if (entry is Video) service.discardPreparedMusic(entry);
            if (entry is Video &&
                (entry.playbackSourceId is ReusedMusicAudio ||
                    isAutomaticMusicFile(entry))) {
              throw ManualMusicSourceFailure(
                  StateError('Cached audio could not open'));
            }
            break;
          }
          if (skip != null && !SponsorSegmentType.serviceEnabled(database)) {
            continue;
          }
          if (entry is DownloadedVideo &&
              isLocalMusicPlaybackId(entry.videoId) &&
              ((!isOpenedAudioPlaybackId(entry.videoId) &&
                      !library.acceptsSessionSelection(localSelection)) ||
                  _authorizedLocalTrack(entry.videoId)?.uri !=
                      entry.storageUri)) {
            throw StateError('Local music file unavailable');
          }
          if (entry is Video &&
              isLocalMusicPlaybackId(entry.videoId) &&
              (!library.acceptsSessionSelection(localSelection) ||
                  localMusicTrackForPlayback(entry.videoId) == null)) {
            throw StateError('Device music file unavailable');
          }
          return (
            entry: entry,
            position: position,
            initialSkip: skip,
            savedSponsors: savedSponsors
          );
        } on ManualMusicSourceFailure catch (failure) {
          if (failure.cause is PlaybackNetworkOffline ||
              failure.reason == PlaybackFailureReason.networkOffline) {
            throw const PlaybackNetworkOffline();
          }
          final failed = entry;
          if (failed is Video &&
              current() &&
              (failed.playbackConnection ?? failed.backendPlayback) != null) {
            final cause = failure.cause;
            var retryHandoff = failure.refreshNetworkHandoff;
            if (!retryHandoff &&
                cause is PlayerException &&
                cause.networkTransportFailure) {
              final recovery = await playbackNetworkHandoff.recover(
                  occurrence: networkPlaybackOccurrence,
                  transportFailure: true,
                  isCurrent: current);
              switch (recovery) {
                case PlaybackNetworkRecovery.retry:
                  retryHandoff = true;
                case PlaybackNetworkRecovery.offline:
                  throw const PlaybackNetworkOffline();
                case PlaybackNetworkRecovery.stale:
                case PlaybackNetworkRecovery.inProgress:
                  return null;
                case PlaybackNetworkRecovery.unchanged:
                  break;
              }
            }
            if (retryHandoff) {
              if (!current()) return null;
              terminalAudio = null;
              entry = await refreshNetworkHandoffPlayback(failed,
                  isCurrent: current);
              skipDownload = true;
              continue;
            }
          }
          // The native cache can evict bytes after our probe. Only an ordinary
          // catalog tap may fall back online. Explicit offline pins stay local.
          if (failed is Video &&
              (failed.playbackSourceId is ReusedMusicAudio ||
                  isAutomaticMusicFile(failed)) &&
              current()) {
            final next = isAutomaticMusicFile(failed)
                ? await _loadAfterMusicFileFailure(failed, current)
                : await service.refreshPlaybackVideo(failed,
                    isCurrent: current);
            if (next == null ||
                next.playbackSourceId is ReusedMusicAudio ||
                isAutomaticMusicFile(next)) {
              break;
            }
            skipDownload = skipDownload || isAutomaticMusicFile(failed);
            entry = next;
            continue;
          }
          retryableStreamFailure = failure.canTryInstanceFallback;
          if (onUnavailable != null &&
              (failed is! Video ||
                  isLocalMusicPlaybackId(failed.videoId) ||
                  failed.explicitMusicDownload != null ||
                  CachedMusicPlayback.of(failed) != null) &&
              classifyMusicAlternateFailure(failure.cause) ==
                  MusicAlternateUploadStatus.exhausted) {
            throw failure.cause;
          }
          if (failed is! Video ||
              isLocalMusicPlaybackId(failed.videoId) ||
              failed.explicitMusicDownload != null ||
              CachedMusicPlayback.of(failed) != null ||
              !current()) {
            break;
          }
          reportAudioFailure(failure);
          if (tap?.backupAttempt != null || tap?.instanceChoice != null) break;
          final cause = failure.cause;
          if (isTemporaryMusicMediaFailure(cause) &&
              failure.failedRemoteSource == null) {
            break;
          }
          final refreshPrepared = settings.state.musicAutoReconnect &&
              shouldRefreshPreparedMusic(failed, cause);
          if (failed.playbackSourceId is MusicAlternateUpload) {
            if (isTemporaryMusicMediaFailure(cause)) {
              recordTerminalAudio();
              terminalAudio = null;
            }
            final next = await _alternateAfterFailure(failed, cause,
                active: mayRecover, stagedChoice: onUnavailable == null);
            if (next == null || !current()) break;
            entry = next;
            skipDownload = true;
            continue;
          }
          final canTryBackend = canTryBackendForMissingRendition(failed, cause);
          final canTryBackup = canTryBackupForMissingRendition(failed, cause);
          final uploadExhausted = classifyMusicAlternateFailure(cause) ==
              MusicAlternateUploadStatus.exhausted;
          final route = failed.playbackConnection ?? failed.backendPlayback;
          if (canTryBackup && route?.isInstanceFallback != true) {
            primaryWithoutRendition ??= failed;
          }
          if (canTryBackend || canTryBackup) {
            missingMusic ??= MissingMusicPlaybackRecovery();
          }
          if (refreshPrepared ||
              !uploadExhausted ||
              canTryBackend ||
              canTryBackup) {
            // Refresh on the same admitted route after a saved source fails
            // or a single-format open stalls. The active song stays mounted.
            final canTryInstanceFallback =
                (failure.canTryInstanceFallback || canTryBackup) &&
                    !failed.downloadPlaybackOnly;
            Video? next;
            Object? metadataFailure;
            try {
              if (failed.downloadPlaybackOnly ||
                  failure.refreshStalledOpening ||
                  refreshPrepared) {
                next = await service.refreshPlaybackVideo(failed,
                    isCurrent: current);
              } else if (cause is! PlayerException ||
                  !cause.mediaAccessRefused) {
                next = await service.retryVideoBackend(failed,
                    isCurrent: current,
                    missingMusic: canTryBackend ? missingMusic : null);
              }
            } catch (error) {
              if (!canTryInstanceFallback ||
                  !isPlaybackMetadataRetryable(error)) {
                rethrow;
              }
              metadataFailure = error;
            }
            var backupConfirmedMissing = false;
            if (next == null && canTryInstanceFallback && current()) {
              try {
                next = await _loadPlaybackInstanceFallback(failed,
                    isCurrent: current,
                    reserve: reserveInstanceFallback,
                    missingMusic: canTryBackup ? missingMusic : null);
              } catch (error) {
                if (!canTryBackup || !isUnavailableMusicVideo(error)) rethrow;
                backupConfirmedMissing = true;
              }
            }
            if (!current()) break;
            if (next != null) {
              skipDownload = skipDownload || failed.downloadPlaybackOnly;
              entry = next;
              continue;
            }
            if (metadataFailure != null) throw metadataFailure;
            if (!uploadExhausted ||
                (canTryInstanceFallback && !backupConfirmedMissing) ||
                (canTryBackend && failed.backendPlayback?.canRetry == true)) {
              if (canTryInstanceFallback ||
                  canTryBackend && failed.backendPlayback?.canRetry == true) {
                terminalAudio = null;
              }
              break;
            }
          }
          if (missingMusic?.hasUnconfirmedRoute == true) {
            terminalAudio = null;
            break;
          }
          // When the saved routes all lacked this rendition, the alternate
          // upload still belongs to the original Music connection.
          final original = route?.isInstanceFallback == true &&
                  isMissingMusicPlaybackSource(cause)
              ? primaryWithoutRendition ?? failed
              : failed;
          if (isTemporaryMusicMediaFailure(cause)) {
            recordTerminalAudio();
            terminalAudio = null;
          }
          final alternate = await _alternateAfterFailure(original, cause,
              active: mayRecover, stagedChoice: onUnavailable == null);
          if (alternate == null || !current()) break;
          savedSponsors = const [];
          skipDownload = true;
          entry = alternate;
        }
      }
    } catch (error) {
      if (error is PlaybackNetworkRecoveryInProgress) return null;
      retryableStreamFailure = isBackendRetryable(error);
      if (current()) {
        final offline = error is PlaybackNetworkOffline;
        if (offline || tap?.failure?.webPlayerVideoId != null) {
          terminalAudio = null;
          final failed = entry is Video ? entry : null;
          final route = failed?.playbackConnection ?? failed?.backendPlayback;
          tap?.recordFailure(
              failed,
              RecordingPlaybackFailure(
                  error: error,
                  instance: offline ? null : route?.server,
                  stage: RecordingFailureStage.metadata,
                  reason:
                      offline ? PlaybackFailureReason.networkOffline : null));
        }
        if ((error is MusicAlternateUploadResult &&
                error.status == MusicAlternateUploadStatus.exhausted) ||
            identical(terminalAudio?.error, error)) {
          recordTerminalAudio();
        }
        terminalAudio = null;
        MusicPlaybackTrace.current
            ?.finish(MusicPlaybackOutcome.failed, error: error);
        if (onUnavailable != null && _isUnavailableSong(error)) {
          _abandonMusicSelection();
          onUnavailable(error);
          return null;
        }
        log.fine('Could not prepare selected song (${error.runtimeType})');
      }
    }
    if (current()) {
      recordTerminalAudio();
      MusicPlaybackTrace.current?.finish(MusicPlaybackOutcome.failed);
      _abandonMusicSelection();
      if (retryableStreamFailure &&
          entry is Video &&
          isKnownPublicRecording(entry) &&
          supportsPlaybackBackup(entry)) {
        _musicSelectionBackupRevision = musicSelectionFailureRevision.value + 1;
      }
      musicSelectionFailureRevision.value++;
    } else {
      MusicPlaybackTrace.current?.finish(MusicPlaybackOutcome.cancelled);
    }
    return null;
  }

  Future<void> _playVideos(List<IdedVideo> vids,
      {Duration? startAt,
      bool? playing,
      int startIndex = 0,
      bool fromMusic = false,
      bool songTap = false,
      bool collectionDetail = false,
      bool selectedByUser = false,
      bool skipUnavailableOnStart = false,
      MusicSongTapQueueScope? tapScope,
      bool shuffleOnce = false,
      bool retainQueueOrder = false,
      bool deferQueue = false,
      PlaylistReference? recommendationSource,
      List<PlaylistReference?>? recommendationSources,
      Video? resolvedSelection,
      bool Function()? canCommit,
      VoidCallback? onPlaybackCommitted,
      _WatchHandoff? watchHandoff,
      required bool audio,
      required VoidCallback bindQueue}) async {
    if (vids.isEmpty || canCommit?.call() == false) return;
    RangeError.checkValidIndex(startIndex, vids, 'startIndex');
    final isOffline = vids.first is DownloadedVideo;
    var videos =
        isOffline ? <Video>[] : assignPlaybackQueueIds(vids.cast<Video>());
    var offlineVideos = isOffline
        ? assignDownloadedQueueIds(vids.cast<DownloadedVideo>())
        : <DownloadedVideo>[];
    List<IdedVideo> entries = isOffline ? offlineVideos : videos;
    final collectionSources = {
      if (recommendationSources != null)
        for (final (index, entry) in entries.indexed)
          if (_musicRecommendationSourceKey(recommendationSources[index])
              case final sourceKey?)
            playbackQueueId(entry): sourceKey,
    };
    if (shuffleOnce) entries.shuffle();
    final presentation = musicSelectionPresentationRevision;
    final scope = tapScope ?? _songTapQueueScope(songTap, collectionDetail);
    final tappedEntry = entries[startIndex];
    var selected = tappedEntry;
    final library = LocalMusicLibrary.instance;
    final deviceSelection = library.selectionId;
    final scoped = scope.usesDeviceLibrary && audio && !shuffleOnce
        ? _deviceSongTapQueue(scope, tappedEntry, deviceSelection)
        : null;
    if (scoped != null) {
      final tapped = scoped.tracks[scoped.startIndex];
      // Keep the tapped occurrence even when the target group lists its file
      // once. Saved playlists use a separate ID format from device queues.
      final scopedEntry = tappedEntry is DownloadedVideo
          ? tappedEntry
          : localMusicPlaybackEntry(tapped, _profileDatabase.profileId,
              occurrenceId: devicePlaylistQueueOccurrenceId(tapped.playbackId,
                  tappedEntry.videoId, entries.take(startIndex)));
      startIndex = scoped.startIndex;
      offlineVideos = [
        for (final (index, track) in scoped.tracks.indexed)
          if (index == startIndex)
            scopedEntry
          else
            localMusicPlaybackEntry(track, _profileDatabase.profileId),
      ];
      entries = offlineVideos;
      videos = [];
      selected = entries[startIndex];
    }
    if (scope == MusicSongTapQueueScope.songOnly) {
      // Keep the occurrence ID assigned within the original collection.
      videos = selected is Video ? [selected] : <Video>[];
      offlineVideos =
          selected is DownloadedVideo ? [selected] : <DownloadedVideo>[];
      entries = [selected];
      startIndex = 0;
    }
    final resetShuffle = songTap && !settings.state.musicRetainShuffleOnSongTap;
    final tap = _originatingMusicTap;
    if (tap == null) {
      _cancelMusicSelection(keepEndWait: audio && _isMusicEntry(selected));
      if (songTap || selectedByUser) captureManualMusicReadiness?.call();
    } else if (!tap.current) {
      return;
    }
    final request = _musicSelectionRequestRevision;
    final intent = _transportIntentRevision;
    final displacesQueue = songTap &&
        entries.length == 1 &&
        audio &&
        _isMusicEntry(selected) &&
        activePodcast == null &&
        canSaveNamedMusicQueue &&
        state.videos.length + state.offlineVideos.length > 1;
    final revision = _previousMusicQueueRevision;
    bool canReplace() =>
        request == _musicSelectionRequestRevision &&
        revision == _previousMusicQueueRevision &&
        !isClosed &&
        !_isDisposing &&
        !_switchingProfile &&
        activePodcast == null &&
        _profileDatabase.profileId == db.profileId &&
        canCommit?.call() != false;
    var installed = false;
    _PreparedMusicSelection? prepared;
    var resolved = selected is Video
        ? resolvedSelection?.copyWith(queueEntryId: selected.queueEntryId)
        : null;
    List<SponsorSegment>? resolvedSponsors;
    bool current() =>
        request == _musicSelectionRequestRevision &&
        (tap?.current ?? true) &&
        (canCommit?.call() ?? true) &&
        (!displacesQueue || installed || canReplace());
    final watchSelection =
        !fromMusic && (selectedByUser || watchHandoff != null);
    final traverse = skipUnavailableOnStart &&
        !songTap &&
        tap == null &&
        audio &&
        !watchSelection &&
        _isMusicEntry(selected);
    Object? openingFailure;
    if (resolved == null &&
        audio &&
        !watchSelection &&
        _isMusicEntry(selected) &&
        (_canPrepareMusicSelection ||
            (displacesQueue && manualMusicPreparer != null))) {
      prepared = await _prepareMusicSelection(
          selected, startAt ?? Duration.zero,
          fromMusic: fromMusic,
          onUnavailable: traverse ? (error) => openingFailure = error : null,
          canCommit: current);
      if (request != _musicSelectionRequestRevision) return;
      if (prepared == null &&
          (openingFailure == null || intent != _transportIntentRevision)) {
        if (_preparingSelectedSong) _abandonMusicSelection();
        return;
      }
    } else if (resolved == null &&
        (displacesQueue || tap != null) &&
        selected is Video) {
      try {
        resolved = await _withStagedNetworkObservation(
            current,
            () => _resolvePlaybackVideo(selected as Video,
                audio: audio,
                active: current,
                stagedChoice: true,
                onPrepared: (source) => resolvedSponsors =
                    source.download.playbackSponsorSegments));
      } catch (error) {
        if (error is PlaybackNetworkOffline && current()) {
          tap?.recordFailure(
              selected,
              RecordingPlaybackFailure(
                  error: error,
                  instance: null,
                  stage: RecordingFailureStage.metadata,
                  reason: PlaybackFailureReason.networkOffline));
        }
        log.fine('Could not open selected song (${error.runtimeType})');
      }
      if (resolved == null) {
        if (displacesQueue && current()) musicSelectionFailureRevision.value++;
        return;
      }
    }
    final needsAudioFocus = tap != null &&
        prepared == null &&
        !displacesQueue &&
        !_decoderRequestsMusicFocus(selected, audio: audio);
    if (needsAudioFocus && current()) {
      await _requestPlaybackFocus(audio: audio, current: current);
    }
    if (!current() ||
        (scoped != null &&
            (!library.acceptsSessionSelection(deviceSelection) ||
                !identical(
                    library.visibleCatalogTrack(
                        localMusicTrackId(tappedEntry.videoId)),
                    scoped.tracks[scoped.startIndex]) ||
                scoped.tracks.any((track) => !identical(
                    library.visibleTrackById(track.playbackId), track))))) {
      if (prepared != null) _abandonMusicSelection();
      return;
    }
    final playingAfterPreparation = _requestedPlaying;
    void bindSelection() {
      if (_activeNamedMusicQueueId != null) {
        unawaited(_saveSession(state));
        _setActiveNamedMusicQueue(null);
      }
      if (scoped == null) {
        bindQueue();
      } else {
        final locale = parseSavedLocale(settings.state.locale) ??
            basicLocaleListResolution(
                WidgetsBinding.instance.platformDispatcher.locales,
                AppLocalizations.supportedLocales);
        _bindOfflineQueue(
            queueTitle: scoped.title ?? lookupAppLocalizations(locale).onDevice,
            deviceSelectionId: deviceSelection);
        _requestedPlaying = playing;
      }
      _musicHistoryEntries.clear();
      if (fromMusic) _musicHistoryEntries.addAll(entries.map(playbackQueueId));
      _musicHistoryPlaylist = fromMusic && _playlistReference != null;
      _musicRecommendationSources.clear();
      if (fromMusic) {
        if (scoped != null) {
          _assignMusicRecommendationSource(
              [playbackQueueId(selected)], recommendationSource);
        } else if (recommendationSources == null) {
          _assignMusicRecommendationSource(
              entries.map(playbackQueueId), recommendationSource);
        } else {
          for (final entry in entries) {
            final id = playbackQueueId(entry);
            if (collectionSources[id] case final key?) {
              _musicRecommendationSources[id] = key;
            }
          }
        }
      }
      if (prepared != null && intent != _transportIntentRevision) {
        _requestedPlaying = playingAfterPreparation;
      }
    }

    final stagedSelection = displacesQueue || deferQueue;
    if (!stagedSelection) {
      if (!audio || !_isMusicEntry(selected)) _suspendMusicForWatch();
      bindSelection();
      setAudio(audio);
    }
    final shuffleUpcoming = !shuffleOnce &&
        !retainQueueOrder &&
        !resetShuffle &&
        settings.state.playerShuffleMode;
    final previous = shuffleUpcoming
        ? <String>[]
        : entries.take(startIndex).map(playbackQueueId).toList();
    final next = entries
        .asMap()
        .entries
        .where((entry) =>
            entry.key != startIndex &&
            (shuffleUpcoming || entry.key > startIndex))
        .map((entry) => playbackQueueId(entry.value))
        .toList();
    if (shuffleUpcoming) next.shuffle();
    PlayerState installQueue(PlayerState snapshot) {
      if (stagedSelection) {
        final transport = _requestedPlaying;
        bindSelection();
        if (deferQueue) {
          setAudio(audio);
          snapshot = state;
        }
        _requestedPlaying = transport;
        _sessionTransitionPending = false;
        installed = true;
      }
      return snapshot.copyWith(
          offlineVideos: offlineVideos,
          videos: videos,
          startAt: startAt,
          mediaEvent: const MediaEvent(state: MediaState.loading),
          playedVideos: previous,
          playQueue: ListQueue.of(next),
          musicQueueShuffled:
              audio && _isMusicEntry(selected) ? shuffleUpcoming : null,
          selectedFullScreenIndex: entries.length > 1 ? 3 : 0,
          top: 500);
    }

    final stageQueue = prepared != null || stagedSelection;
    if (!stageQueue) {
      emit(installQueue(state));
      if (tap?.presentationDismissed == true ||
          presentation != musicSelectionPresentationRevision) {
        _showMiniPlayerSurface();
      } else {
        showBigPlayer();
      }
    }
    await _switchToVideo(selected,
        startAt: startAt,
        playing: stagedSelection && intent == _transportIntentRevision
            ? playing
            : _requestedPlaying,
        selectedByUser: selectedByUser,
        watchSelection: watchSelection,
        musicLearningSource: traverse && !songTap
            ? MusicPlaybackSource.autoplay
            : MusicPlaybackSource.selected,
        skipUnavailable: traverse,
        openingFailure: openingFailure,
        preparedMusic: prepared,
        resolvedVideo: resolved,
        resolvedSponsors: resolvedSponsors,
        selectionTap: tap,
        requestedFocus: needsAudioFocus,
        audio: stagedSelection ? audio : null,
        historyFromMusic: stagedSelection
            ? fromMusic || isLocalMusicPlaybackId(selected.videoId)
            : null,
        canInstallQueue: displacesQueue
            ? canReplace
            : deferQueue
                ? canCommit
                : null,
        guardInstallation: deferQueue,
        reportStagedFailure: resolvedSelection != null,
        installQueue: stageQueue ? installQueue : null,
        offerPreviousMusicQueue: displacesQueue,
        resetShuffleOnCommit: resetShuffle,
        expandPlayer: stageQueue,
        selectionPresentation: presentation,
        onPlaybackCommitted: onPlaybackCommitted,
        watchHandoff: watchHandoff);
  }

  MusicSongTapQueueScope _songTapQueueScope(
          bool songTap, bool collectionDetail) =>
      songTap
          ? settings.state
              .resolveMusicSongTapQueueScope(collectionDetail: collectionDetail)
          : MusicSongTapQueueScope.collection;

  DeviceSongTapQueue? _deviceSongTapQueue(
      MusicSongTapQueueScope scope, IdedVideo selected, String? selection) {
    final id = localMusicTrackId(selected.videoId);
    if (!isLocalMusicPlaybackId(id)) return null;
    final library = LocalMusicLibrary.instance;
    if (!library.acceptsSessionSelection(selection)) return null;
    final track = library.visibleCatalogTrack(id);
    if (track == null) return null;
    final sortKey = localMusicSortSetting(localMusicBrowseSourceKey(
        enabled: true, selectionId: selection, system: library.isSystem));
    final values = settings.state.settings;
    return deviceSongTapQueue(
        scope,
        track,
        library.visibleTracks,
        LocalMusicTrackSort.fromValue(
            (values[sortKey] ?? values[legacyLocalMusicSortSetting])?.value));
  }

  /// skip to queue video of index
  /// if we're not shuffling, we also rebuild the playnext and played previously queue
  Future<void> skipToVideo(int index) async {
    var listToCheckAgainst =
        state.videos.isNotEmpty ? state.videos : state.offlineVideos;
    if (index < 0 || index >= listToCheckAgainst.length) {
      return;
    }
    final selected = listToCheckAgainst[index];
    final selectedId = playbackQueueId(selected);
    var currentId = state.currentQueueId;
    final switching = selectedId != currentId;
    var shuffled = musicQueueShuffled;
    _cancelMusicSelection();
    if (!switching && shuffled) return;
    if (switching) captureManualMusicReadiness?.call();
    final request = _musicSelectionRequestRevision;
    _PreparedMusicSelection? prepared;
    if (switching && _isMusicEntry(selected) && _canPrepareMusicSelection) {
      prepared = await _prepareMusicSelection(selected, Duration.zero);
      if (prepared == null || request != _musicSelectionRequestRevision) return;
      listToCheckAgainst =
          state.videos.isNotEmpty ? state.videos : state.offlineVideos;
      currentId = state.currentQueueId;
      shuffled = musicQueueShuffled;
      index = listToCheckAgainst
          .indexWhere((entry) => playbackQueueId(entry) == selectedId);
      if (index < 0 || currentId == selectedId) {
        _abandonMusicSelection();
        return;
      }
    }
    if (switching) {
      unawaited(_finishLearning(skipped: true));
      _sessionTransitionPending = true;
    }

    if (shuffled) {
      emit(state.copyWith(
          playedVideos: [
            ...state.playedVideos
                .where((id) => id != selectedId && id != currentId),
            if (currentId != null) currentId,
          ],
          playQueue:
              ListQueue.of(state.playQueue.where((id) => id != selectedId))));
    } else {
      List<String> played = [];
      List<String> playNext = [];
      for (int i = 0; i < listToCheckAgainst.length; i++) {
        var v = listToCheckAgainst[i];
        if (i < index) {
          played.add(playbackQueueId(v));
        } else if (i > index) {
          playNext.add(playbackQueueId(v));
        }
      }
      emit(state.copyWith(
          playedVideos: played, playQueue: ListQueue.from(playNext)));
    }
    if (switching) {
      await _switchToVideo(selected,
          selectedByUser: true,
          preparedMusic: prepared,
          playing: prepared != null || _keepMusicPausedOnSkip
              ? _requestedPlaying
              : null);
    } else {
      await _saveSession(state);
    }
  }

  Video _normalizeExplicitDownloadQueueId(Video video) {
    if (video.explicitMusicDownload != null &&
        savedDownloadSourceId(playbackQueueId(video)) != video.videoId) {
      // The session stores explicit copies as the underlying ID or ID#ordinal.
      return video.copyWith(queueEntryId: null);
    }
    return video;
  }

  DownloadedVideo? _explicitDownload(Video video) {
    final fingerprint = video.explicitMusicDownload;
    return fingerprint == null
        ? null
        : readyMusicDownload(_profileDatabase, video.videoId,
            fingerprint: fingerprint);
  }

  bool _localWatchHistory(Video? video, DownloadedVideo? offline) =>
      CachedMusicPlayback.of(video) != null ||
      _hasEditedDownloadTimeline(video, offline) ||
      (video?.explicitMusicDownload ?? offline?.explicitMusicDownload) != null;

  Video _withoutPlaybackSource(Video video) => video.copyWith(
      formatStreams: null,
      adaptiveFormats: null,
      dashUrl: null,
      hlsUrl: null,
      captions: const [],
      storyboards: const [],
      backendPlayback: null,
      playbackConnection: null,
      playbackSourceId: null,
      downloadPlaybackOnly: false);

  // A new public Watch start or explicit Retry follows the current Video
  // primary. Private recordings and ongoing decoder recovery keep their route.
  bool publicWatchPrimaryChanged(Video video, BackendPlayback previous) {
    final old = previous.preferredServer;
    if (video.musicMetadata != null ||
        !video.canRoutePublicly ||
        isLocalMusicPlaybackId(video.videoId) ||
        video.explicitMusicDownload != null ||
        old.profileId != db.profileId) return false;
    final saved = db.getAccount(old.accountId);
    final primary = ActivityInstanceRoute.primaryFor(
        db, InstanceActivity.video, saved?.inUse == true ? saved : null);
    return primary?.accountId != old.accountId || primary?.url != old.url;
  }

  Future<Video?> _verifyPlaylistPlaybackVideo(
      Video video, bool Function() active) async {
    final verified =
        await service.verifyPlaylistMemberVisibility(video, isCurrent: active);
    if (!active()) return null;
    return verified.canRoutePublicly && !video.canRoutePublicly
        ? _withoutPlaybackSource(verified)
        : verified;
  }

  // A failed device file hasn't used a network attempt or earned a retry delay.
  Future<Video?> _loadAfterMusicFileFailure(
          Video failed, bool Function() current) =>
      _resolveOriginalPlaybackVideo(_withoutPlaybackSource(failed),
          audio: true,
          active: current,
          retainOnFailure: true,
          preserveWatchDetails: false);

  Future<Video?> _prepareLocalPlayback({
    required IDbClient database,
    required Video video,
    required Server? server,
    required bool requireSelectedAccount,
    required bool audioOnly,
    required bool music,
    required bool Function() isCurrent,
    int? preferredQuality,
    void Function(DownloadPlaybackSource)? onPrepared,
  }) async {
    final exact = await prepareDownloadedPlaybackVideo(
        database: database,
        video: video,
        server: server,
        requireSelectedAccount: requireSelectedAccount,
        audioOnly: audioOnly,
        preferredQuality: preferredQuality,
        onPrepared: onPrepared,
        isCurrent: isCurrent);
    if (exact != null ||
        !music ||
        !isCurrent() ||
        !isKnownPublicRecording(video) ||
        video.musicMetadata == null ||
        !supportsLocalMusicFiles) {
      return exact;
    }
    final hasAudioDownload =
        database.getDownloadByVideoId(video.videoId)?.audioOnly == true;
    if (!hasAudioDownload && !LocalMusicLibrary.instance.loaded) return null;
    final primary = server ?? await database.getCurrentlySelectedServer();
    if (!isCurrent()) return null;
    if (hasAudioDownload) {
      final saved = await prepareSavedMusicSource(
          database: database,
          video: video,
          primary: primary,
          isCurrent: isCurrent);
      if (saved != null || !isCurrent()) return saved;
    }
    return prepareMatchedMusicFile(
        database: database,
        video: video,
        primary: primary,
        isCurrent: isCurrent);
  }

  Future<Video?> _resolveOriginalPlaybackVideo(Video video,
      {required bool audio,
      required bool Function() active,
      bool? preferServer,
      bool retainOnFailure = false,
      bool preserveWatchDetails = true,
      bool fromWatchDetails = false,
      BackendPlayback? backendRequest,
      bool Function(Video)? reserveInstanceFallback,
      void Function(DownloadPlaybackSource)? onPrepared,
      void Function(BackendPlayback)? onBackendRequest,
      VoidCallback? onRetry}) async {
    final loader = fromWatchDetails ? null : _playlistLoader;
    if (loader != null &&
        _playlistEntries.containsKey(playbackQueueId(video))) {
      final restricted = loader.isSourceRestricted;
      final current = active;
      active = () => current() && loader.isSourceRestricted == restricted;
      if (restricted) {
        if (backendRequest != null &&
            (backendRequest.activityRoute?.isPlaybackChoice == true ||
                !_admitsPlaylistRecoveryRoute(video, backendRequest))) {
          return null;
        }
        final scoped = loader.watchEntry(video);
        final route = video.playbackConnection ?? video.backendPlayback;
        final origin = scoped.watchSource?.resolve(db);
        video = route != null &&
                (origin == null ||
                    route.server.accountId != origin.accountId ||
                    route.server.url != origin.url)
            ? _withoutPlaybackSource(scoped)
            : scoped;
      }
    }
    final previous = state.currentlyPlaying;
    final incomingRoute = video.playbackConnection ?? video.backendPlayback;
    final isPlaybackChoice =
        incomingRoute?.activityRoute?.isPlaybackChoice == true;
    final mounted = previous != null && _samePlaybackSource(previous, video);
    final handedOff = !mounted &&
        active() &&
        incomingRoute != null &&
        incomingRoute.takeInitialPlaybackHandoff() &&
        (isPlaybackChoice
            ? video.canRoutePublicly
            : !publicWatchPrimaryChanged(video, incomingRoute));
    final handoffPreferenceChanged = handedOff &&
        !isPlaybackChoice &&
        video.canRoutePublicly &&
        incomingRoute.activityRoute?.hasCurrentPreference == false;
    final useHandoff = handedOff && !handoffPreferenceChanged;
    final temporaryHandoff = useHandoff && isPlaybackChoice;
    final watchDetails =
        preserveWatchDetails && (retainOnFailure || backendRequest != null)
            ? _currentWatchDetailsFor(video)
            : handedOff &&
                    (video.musicMetadata == null || fromWatchDetails) &&
                    video.hasOnlinePlaybackDetails
                ? video
                : null;
    if (!useHandoff &&
        (isPlaybackChoice ||
            (incomingRoute?.isInstanceFallback == true && !mounted))) {
      video = _withoutPlaybackSource(video);
    }
    if (backendRequest?.isInstanceFallback == true) {
      backendRequest = null;
    }
    if (video.playbackSourceId case MusicAlternateUpload(:final upload)) {
      final route = upload.playbackConnection;
      final selected = await db.getCurrentlySelectedServer();
      if (!active()) return null;
      if (!audio ||
          route == null ||
          !route.matchesPlaybackConnection(db, selected) ||
          !musicVideoAllowed(video) ||
          !musicVideoAllowed(upload)) {
        throw StateError('The alternate upload is no longer admitted.');
      }
      return video;
    }
    if (isLocalMusicPlaybackId(video.videoId)) {
      if (!active()) return null;
      final track = audio
          ? LocalMusicLibrary.instance.playlistTrackById(video.videoId)
          : null;
      final current = track == null ? null : devicePlaylistVideo(track);
      if (current == null) {
        throw StateError('Device music file unavailable');
      }
      return video.copyWith(
          title: current.title,
          author: current.author,
          lengthSeconds: current.lengthSeconds,
          musicMetadata: current.musicMetadata);
    }
    if (CachedMusicPlayback.of(video) case final cached?) {
      if (!active()) return null;
      final binding = cached.account ?? video.watchSource;
      final server = binding == null
          ? await db.getCurrentlySelectedServer()
          : binding.resolve(db);
      if (!audio ||
          server == null ||
          cached.source(server, video.videoId) == null) {
        throw StateError('Cached song is unavailable');
      }
      return active() ? video : null;
    }
    if (video.explicitMusicDownload != null) {
      if (!active()) return null;
      final saved = audio ? _explicitDownload(video) : null;
      if (saved == null) throw StateError('Saved song unavailable');
      return video.copyWith(
          title: saved.musicMetadata!.title,
          author: saved.musicMetadata!.artist,
          musicMetadata: saved.musicMetadata,
          playbackSourceId:
              saved.sponsorSegmentsRemoved ? saved : video.playbackSourceId,
          lengthSeconds: saved.lengthSeconds);
    }
    final useActivityRoute = backendRequest == null &&
        (isPlaybackChoice || !mounted || retainOnFailure) &&
        (video.canRoutePublicly || video.watchSource != null);
    final activity = backendRequest?.activityRoute?.activity ??
        (!fromWatchDetails &&
                video.musicMetadata != null &&
                (audio || !_playlistEntries.containsKey(playbackQueueId(video)))
            ? InstanceActivity.music
            : InstanceActivity.video);
    Future<ActivityInstanceRoute?> resolveActivityRoute() async {
      final boundAccount = video.watchSource?.resolve(db);
      if (video.watchSource != null && boundAccount == null) {
        throw StateError('The recording’s original instance is unavailable.');
      }
      final route = await ActivityInstanceRoute.resolve(db, activity,
          publicContent: video.canRoutePublicly,
          originatingAccount: boundAccount,
          recentlyFailed:
              service.backendHealth.hasRecentInstanceStartupFailure);
      return route.requiresScopedPlayback ? route : null;
    }

    var activityRoute = temporaryHandoff
        ? incomingRoute.activityRoute
        : useActivityRoute && !useHandoff
            ? await resolveActivityRoute()
            : null;
    if (!active()) return null;
    final musicAudio = audio && activity == InstanceActivity.music;
    final serverOnly =
        musicAudio && (preferServer ?? musicPrefersServer(db, video));
    if (backendRequest == null &&
        !retainOnFailure &&
        !temporaryHandoff &&
        !serverOnly) {
      final downloadRoute =
          activityRoute ?? (useHandoff ? incomingRoute.activityRoute : null);
      final downloaded = await _prepareLocalPlayback(
          database: db,
          video: video,
          server: downloadRoute?.primary,
          requireSelectedAccount: downloadRoute == null,
          audioOnly: audio,
          music: musicAudio,
          preferredQuality: settings.state.rememberVideoQuality
              ? settings.state.lastVideoQuality
              : null,
          onPrepared: onPrepared,
          isCurrent: active);
      if (!active()) return null;
      final prepared = preferServer == false
          ? downloaded
          : await _adjacentMusic.forPlayback(video, downloaded);
      if (!active()) return null;
      if (prepared != null &&
          (prepared.playbackConnection ?? prepared.backendPlayback)
                  ?.isInstanceFallback !=
              true) {
        final saved = prepared.playbackConnection;
        return prepared.preservingMusicMetadataFrom(video).copyWith(
              playbackConnection: downloadRoute != null &&
                      prepared.downloadPlaybackOnly &&
                      saved?.activityRoute == null &&
                      saved != null
                  ? BackendPlayback(saved.server, activityRoute: downloadRoute)
                  : saved,
            );
      }
      if (preferServer == false) return null;
      if (audio &&
          activity == InstanceActivity.music &&
          PlaybackCache.supported &&
          _originatingMusicTap?.retry != true &&
          video.canRoutePublicly &&
          incomingRoute == null &&
          !video.hasOnlinePlaybackDetails) {
        final database = db;
        final primary = downloadRoute?.primary ??
            await database.getCurrentlySelectedServer();
        if (!active()) return null;
        final route = BackendPlayback(primary,
            activityRoute: downloadRoute,
            health: service.backendHealth,
            reliabilityOwner: database.forProfile(primary.profileId),
            backendRetries: PlaybackInstanceFallback.backendRetries(database));
        final quality = MusicStreamingQuality.forDatabase(database);
        final cached = await reuseCachedMusicAudio(video, primary, quality);
        if (!active() || !identical(db, database)) return null;
        if (cached != null &&
            route.isAdmitted(database) &&
            quality == MusicStreamingQuality.forDatabase(database) &&
            downloadRoute?.hasCurrentPreference != false) {
          return cached.copyWith(
              playbackConnection: route,
              backendPlayback: primary.backendSelector == null ? null : route);
        }
      }
    }
    final connection = video.playbackConnection ?? video.backendPlayback;
    final leasedPlan = connection?.activityRoute;
    final staleActivityRoute = !mounted &&
        !useHandoff &&
        (handoffPreferenceChanged ||
            (activityRoute == null
                ? leasedPlan != null
                : leasedPlan == null ||
                    !activityRoute.sameDestinations(leasedPlan)));
    final oldRetryLimit = connection != null &&
        !connection.isInstanceFallback &&
        !video.downloadPlaybackOnly &&
        (previous == null || !_samePlaybackSource(previous, video)) &&
        connection.backendRetryLimit !=
            PlaybackInstanceFallback.backendRetries(db);

    final watchHandoff =
        useHandoff && (video.musicMetadata == null || fromWatchDetails);
    final playableWatchHandoff =
        watchHandoff && hasWatchStreams(video, audio: audio);
    if (watchHandoff &&
        audio &&
        backendRequest == null &&
        !playableWatchHandoff &&
        (temporaryHandoff || connection?.isInstanceFallback == true) &&
        connection?.isAdmitted(db) == true) {
      // Continue the admitted route and its attempt budget when the Watch
      // instance only supplied a video manifest.
      var candidate = video;
      (Object, StackTrace)? refreshFailure;
      try {
        candidate =
            await service.refreshPlaybackVideo(video, isCurrent: active);
      } catch (error, stack) {
        if (!active()) return null;
        if (!isPlaybackMetadataRetryable(error)) rethrow;
        refreshFailure = (error, stack);
      }
      while (active()) {
        if (hasWatchStreams(candidate, audio: true)) return candidate;
        if (temporaryHandoff) break;
        final fallback = await _loadPlaybackInstanceFallback(candidate,
            isCurrent: active,
            reserve:
                reserveInstanceFallback ?? _reservePlaybackInstanceFallback);
        if (fallback == null) break;
        candidate = fallback;
      }
      if (!active()) return null;
      if (refreshFailure case (final error, final stack)) {
        Error.throwWithStackTrace(error, stack);
      }
      throw StateError('No supported audio source');
    }
    final emptyWatchReply = fromWatchDetails &&
        !audio &&
        !handedOff &&
        video.canRoutePublicly &&
        video.hasEmptyPlaybackFormats &&
        (video.dashUrl?.trim().isEmpty ?? true);
    if (!staleActivityRoute &&
        !oldRetryLimit &&
        !emptyWatchReply &&
        backendRequest == null &&
        (connection?.isInstanceFallback == true ||
            playableWatchHandoff ||
            (video.formatStreams != null && video.adaptiveFormats != null))) {
      if (connection == null ||
          (leasedPlan != null
              ? connection.isAdmitted(db)
              : connection.matchesPlaybackConnection(
                  db, await db.getCurrentlySelectedServer()))) {
        return active() ? video : null;
      }
      if (!active()) return null;
    }
    // An incomplete or outdated handoff still reloads on the Watch route.
    if (useActivityRoute && useHandoff && !temporaryHandoff) {
      activityRoute = await resolveActivityRoute();
      if (!active()) return null;
    }
    final music = activity == InstanceActivity.music;
    final loadVideo = music ? service.getMusicVideo : service.getVideo;
    BackendPlayback? primaryAttempt;
    var resolving = true;
    bool stillResolving() => resolving && active();
    void onRequest(BackendPlayback request) {
      if (!stillResolving()) return;
      primaryAttempt = request;
      onBackendRequest?.call(request);
    }

    final usePreparedMusic = music &&
        !serverOnly &&
        isKnownPublicRecording(video) &&
        MusicPlaybackTrace.role == MusicRequestRole.selected &&
        _originatingMusicTap?.retry != true &&
        !retainOnFailure &&
        backendRequest == null &&
        !isPlaybackChoice &&
        watchDetails == null;
    WatchDetailsLoader? deferred;
    final watchTap = fromWatchDetails &&
        !audio &&
        !music &&
        !retainOnFailure &&
        backendRequest == null &&
        watchDetails == null &&
        !video.hasOnlinePlaybackDetails &&
        !video.hasRestrictedWatchVisibility &&
        video.liveNow != true &&
        (video.canRoutePublicly ||
            video.watchSource != null && activityRoute != null);
    final observer = VideoLoadObserver(
        isCurrent: stillResolving,
        restrictedWatch: video.hasRestrictedWatchVisibility,
        onWatchDetails: watchTap ? (load) => deferred = load : null,
        onRetry: onRetry ?? () {},
        admissionChanges: music ? musicSelectionFeedback : null,
        usePreparedMusic: usePreparedMusic,
        useRecentMusic:
            usePreparedMusic && audio && video.musicMetadata != null,
        playbackOnly: watchDetails != null,
        onFreshRequest:
            audio && music && video.musicMetadata != null && !retainOnFailure
                ? (racingBrowse) => _scheduleColdMusicDecoder(stillResolving,
                        racingBrowse: racingBrowse)
                    ?.cancel
                : null);
    Video bindPlaybackOrigin(Video resolved, Server? server) =>
        resolved.canRoutePublicly || resolved.watchSource != null
            ? resolved
            : WatchVideoSelection.bind(resolved, server);
    final choiceObserver =
        backendRequest?.activityRoute?.isPlaybackChoice == true
            ? onRequest
            : null;
    try {
      final result = backendRequest != null
          ? music
              ? await service.getMusicVideoForBackend(
                  video.videoId, backendRequest,
                  onBackendRequest: choiceObserver, isCurrent: active)
              : await service.getVideoForBackend(video.videoId, backendRequest,
                  onBackendRequest: choiceObserver,
                  isCurrent: active,
                  playbackOnly: watchDetails != null)
          : activityRoute != null
              ? await service.getActivityVideo(video.videoId, activityRoute,
                  onBackendRequest: onRequest, loadObserver: observer)
              : await loadVideo(video.videoId,
                  onBackendRequest: onRequest, loadObserver: observer);
      if (!active()) return null;
      final resolved = (watchDetails?.withPlaybackSourceFrom(result) ?? result)
          .preservingMusicMetadataFrom(video);
      if (backendRequest?.activityRoute?.isPlaybackChoice == true) {
        if (resolved.videoId != video.videoId || !resolved.canRoutePublicly) {
          throw StateError(
              'The chosen instance did not return this public recording.');
        }
      }
      final admitted =
          bindPlaybackOrigin(resolved, result.playbackConnection?.server);
      final route = admitted.playbackConnection;
      if (musicAudio &&
          !serverOnly &&
          !retainOnFailure &&
          !isPlaybackChoice &&
          backendRequest == null &&
          (video.lengthSeconds == null || !video.canRoutePublicly) &&
          isKnownPublicRecording(admitted) &&
          !_playlistKeepsPlaybackOnOrigin(playbackQueueId(video)) &&
          LocalMusicLibrary.instance.loaded &&
          route != null &&
          !route.isInstanceFallback &&
          route.isAdmitted(db)) {
        final matched = await prepareMatchedMusicFile(
            database: db,
            video: admitted,
            primary: route.server,
            isCurrent: active);
        if (!active()) return null;
        if (matched != null && route.isAdmitted(db)) {
          return matched.copyWith(playbackConnection: route);
        }
      }
      if (deferred case final load?) _deferWatchDetails(admitted, load);
      return admitted;
    } catch (error) {
      final attempt = primaryAttempt;
      if (backendRequest == null &&
          attempt != null &&
          audio &&
          music &&
          isUnavailableMusicVideo(error) &&
          isKnownPublicRecording(video) &&
          supportsPlaybackBackup(video) &&
          !skipAlternateMusicUpload &&
          !_playlistKeepsPlaybackOnOrigin(playbackQueueId(video))) {
        final recovered = await service.recoverMissingMusicMetadata(
            video, attempt,
            isCurrent: () =>
                stillResolving() &&
                !skipAlternateMusicUpload &&
                !_playlistKeepsPlaybackOnOrigin(playbackQueueId(video)));
        if (!active()) return null;
        if (recovered != null) {
          return bindPlaybackOrigin(
              recovered, recovered.playbackConnection?.server);
        }
      }
      if (backendRequest != null ||
          attempt == null ||
          (audio && music && isUnavailableMusicVideo(error)) ||
          !isPlaybackMetadataRetryable(error)) {
        rethrow;
      }
      final fallback = await _loadPlaybackInstanceFallback(
          (watchDetails ?? video).copyWith(playbackConnection: attempt),
          isCurrent: active,
          reserve: reserveInstanceFallback ?? _reservePlaybackInstanceFallback);
      if (fallback != null) return fallback;
      rethrow;
    } finally {
      resolving = false;
    }
  }

  Video? _currentWatchDetailsFor(Video video) {
    final current = state.currentlyPlaying;
    return video.musicMetadata == null &&
            current != null &&
            current.musicMetadata == null &&
            current.hasOnlinePlaybackDetails &&
            (!video.canRoutePublicly || current.watchSource == null) &&
            current.videoId == video.videoId &&
            playbackQueueId(current) == playbackQueueId(video)
        ? current
        : null;
  }

  bool _decoderRequestsMusicFocus(IdedVideo entry, {required bool audio}) =>
      !kIsWeb && Platform.isAndroid && audio && _isMusicEntry(entry);

  Future<bool> _activatePlaybackFocus(
      {required bool video, bool Function()? current}) async {
    if (current?.call() == false) return false;
    return (video && _videoFocusActivationRequired
            ? _activateVideoFocus?.call()
            : null) ??
        setPlaybackAudioSessionActive(audioSession, true, canRequest: current);
  }

  Future<void> _requestPlaybackFocus(
      {required bool audio, required bool Function() current}) async {
    final revision = _audioFocusRevision;
    final granted =
        await _activatePlaybackFocus(video: !audio, current: current);
    if (current() && revision == _audioFocusRevision) {
      if (granted || !audio) _videoFocusActivationRequired = !granted;
    }
  }

  /// Select an occurrence, installing a prepared replacement queue atomically.
  Future<void> _switchToVideo(IdedVideo video,
      {Duration? startAt,
      _MusicTap? selectionTap,
      bool requestedFocus = false,
      bool? playing,
      BackendPlayback? backendRequest,
      bool selectedByUser = false,
      bool watchSelection = false,
      MusicPlaybackSource? musicLearningSource,
      bool intentionalMusicSkip = false,
      bool automatic = false,
      bool skipUnavailable = false,
      Object? openingFailure,
      bool preserveMusicHandoff = false,
      bool nativeMusicBoundary = false,
      bool retainOnFailure = false,
      Server? watchOrigin,
      BackendPlayback? watchRequest,
      _PreparedMusicSelection? preparedMusic,
      Video? resolvedVideo,
      List<SponsorSegment>? resolvedSponsors,
      bool? audio,
      bool exactStartAt = false,
      bool resumeSyncedWatch = false,
      bool? historyFromMusic,
      bool Function()? canInstallQueue,
      bool guardInstallation = false,
      bool reportStagedFailure = false,
      PlayerState Function(PlayerState)? installQueue,
      bool offerPreviousMusicQueue = false,
      bool resetShuffleOnCommit = false,
      bool expandPlayer = false,
      int? selectionPresentation,
      VoidCallback? onPlaybackCommitted,
      _WatchHandoff? watchHandoff}) async {
    final instanceRevision = _instanceSelectionRevision;
    bool instanceCurrent() => instanceRevision == _instanceSelectionRevision;
    final incomingRoute = video is Video ? video.playbackConnection : null;
    final occurrenceId = playbackQueueId(video);
    final originOnly =
        watchHandoff == null && _playlistKeepsPlaybackOnOrigin(occurrenceId);
    bool watchRouteCurrent() {
      if (watchHandoff == null &&
          _playlistKeepsPlaybackOnOrigin(occurrenceId) != originOnly) {
        return false;
      }
      if (backendRequest?.activityRoute?.isPlaybackChoice == true &&
          originOnly) {
        return false;
      }
      if (watchOrigin == null) return true;
      if (!_watchOriginIsCurrent(watchOrigin, watchRequest ?? incomingRoute)) {
        return false;
      }
      if (incomingRoute?.isInstanceFallback != true) return true;
      final selected = db.getAccount(watchOrigin.accountId);
      return selected != null &&
          incomingRoute!.matchesPlaybackConnection(db, selected);
    }

    if (isClosed ||
        _switchingProfile ||
        watchHandoff?.isCurrent() == false ||
        !watchRouteCurrent() ||
        canInstallQueue?.call() == false) {
      return;
    }
    if (selectionTap == null) cancelPendingMusicSelection();
    final targetIsMusic = (audio ??
            (video is DownloadedVideo ? video.audioOnly : state.isAudio)) &&
        _isMusicEntry(video);
    if (!targetIsMusic && watchHandoff == null) {
      _releaseMusicStartupPriority(_prioritizedMusicStartup);
      _suspendMusicForWatch();
    } else if (targetIsMusic &&
        (preparedMusic != null ||
            resolvedVideo != null ||
            video is DownloadedVideo)) {
      // Offline and pre-resolved switches can bypass metadata entirely.
      final pending = _pendingStartupBudget;
      final preparedBudget = (preparedMusic != null || resolvedVideo != null) &&
              pending?.occurrence == occurrenceId &&
              pending?.scope == _playbackSessionScope
          ? pending?.budget
          : null;
      final budget = selectionTap?.startupBudget ??
          MusicStartupBudget.current ??
          preparedBudget ??
          (retainOnFailure ? musicStartupBudgetFor(video) : null) ??
          MusicStartupBudget();
      _bindMusicStartupBudget(video, budget);
    }
    if (watchHandoff == null) _clearVideoAutoplayCountdown();
    final stagedQueue = canInstallQueue != null;
    final targetAudio =
        audio ?? (video is DownloadedVideo ? video.audioOnly : state.isAudio);
    final decoderRequestsFocus =
        _decoderRequestsMusicFocus(video, audio: targetAudio);
    if (canInstallQueue != null &&
        preparedMusic == null &&
        !decoderRequestsFocus) {
      // Acquire focus before retiring the mounted occurrence and its playback
      // intent. Staged playback can still be cancelled at this point.
      final generation = _videoSwitchGeneration;
      final intent = _transportIntentRevision;
      final focusRevision = _audioFocusRevision;
      bool current() =>
          instanceCurrent() &&
          generation == _videoSwitchGeneration &&
          !isClosed &&
          !_isDisposing &&
          canInstallQueue();
      try {
        final granted = await _activatePlaybackFocus(
            video: guardInstallation && !targetAudio, current: current);
        if (!current()) return;
        if (focusRevision == _audioFocusRevision && (granted || !targetAudio)) {
          _videoFocusActivationRequired = !granted;
        }
        if (intent != _transportIntentRevision) playing = _requestedPlaying;
      } catch (error) {
        if (!isClosed &&
            !_isDisposing &&
            instanceCurrent() &&
            generation == _videoSwitchGeneration &&
            canInstallQueue()) {
          if (reportStagedFailure) rethrow;
          if (offerPreviousMusicQueue) musicSelectionFailureRevision.value++;
        }
        return;
      }
    }
    var committedQueue = false;
    var resolvingMetadata = false;
    BackendPlayback? metadataAttempt;
    if (preparedMusic != null) {
      _preparingSelectedSong = false;
      if ((_musicHandoff != null || _musicEndWait != null) &&
          !state.isPlaying &&
          shouldStartPlayback) {
        _musicEndWait = _MusicEndWait.selection;
      }
    }
    if (!preserveMusicHandoff && !stagedQueue) _clearMusicHandoff();
    final device = isLocalMusicPlaybackId(video.videoId);
    if (device) {
      final track = _authorizedLocalTrack(video.videoId);
      if (track == null ||
          (video is DownloadedVideo
              ? video.profileId != _profileDatabase.profileId
              : video is! Video ||
                  devicePlaylistFileProof(video.videoId) == null ||
                  !(audio ?? state.isAudio))) {
        if (preparedMusic != null) {
          _abandonMusicSelection();
          musicSelectionFailureRevision.value++;
          _sessionTransitionPending = false;
        } else if (!stagedQueue) {
          setEvent(const MediaEvent(state: MediaState.error));
        }
        return;
      }
      // Data supplied by another caller or an obsolete queue entry grants no
      // read permission and must not supply a URI, title or artwork override.
      if (video is DownloadedVideo) {
        video = localMusicPlaybackEntry(track, _profileDatabase.profileId,
            occurrenceId: video.videoId);
        if (preparedMusic != null &&
            (preparedMusic.entry as DownloadedVideo).storageUri !=
                video.storageUri) {
          _abandonMusicSelection();
          musicSelectionFailureRevision.value++;
          _sessionTransitionPending = false;
          return;
        }
      }
    }
    final queueId = playbackQueueId(video);
    final checkpoint =
        offerPreviousMusicQueue ? captureMusicPlaybackCheckpoint() : null;
    final previousQueue = checkpoint == null
        ? null
        : _PreviousMusicQueue(
            checkpoint,
            intendsPlayback,
            resetShuffleOnCommit && settings.state.playerShuffleMode,
            Set.of(_musicShuffleAnchors));
    if (_pauseForSleepTrackChange(queueId)) playing = false;
    if (_sleepFadeEnabled && !_isMusicEntry(video)) {
      _retireSleepFade();
    } else if (_sleepFadeEnabled &&
        _sleepDeadline == null &&
        state.currentQueueId != queueId) {
      _sleepTrackFadeInitialRemaining = null;
      _sleepTimerGain.value = 1;
    }
    void ownPlaybackHistory() {
      _activeHistoryWrite?.cancel();
      _activeHistoryWrite = preparedMusic == null
          ? _beginHistoryWrite(video, fromMusic: historyFromMusic)
          : _preparingHistoryWrite;
      _preparingHistoryWrite = null;
      unawaited(_finishLearning(skipped: intentionalMusicSkip));
      unawaited(_finishMusicListening());
    }

    if (backendRequest == null && !retainOnFailure) {
      if (watchHandoff == null) ownPlaybackHistory();
    } else {
      _interruptPlaybackClocks();
    }
    _waitingForPlaylist = false;
    _sessionTransitionPending = true;
    _waitingForUnavailableSong = null;
    _adjacentMusic.suspendRolling(video);
    _waitingForPlaylistUserSkip = false;
    // Selecting a song, including advancing the queue, starts it over. Explicit
    // session restoration and backend recovery still supply their own position.
    final music = switch (video) {
      Video() => video.musicMetadata,
      DownloadedVideo() => video.musicMetadata,
      _ => null,
    };
    if (preparedMusic != null) {
      startAt = preparedMusic.position;
    } else if (music != null) {
      startAt ??= Duration.zero;
    }
    final pendingSelection = _pendingInstanceSelection;
    final retained = pendingSelection?.generation == _videoSwitchGeneration
        ? pendingSelection
        : null;
    final retainWatchAudio = _watchAudioGeneration == _videoSwitchGeneration &&
        (retainOnFailure || backendRequest != null) &&
        video is Video &&
        video.videoId == state.currentlyPlaying?.videoId &&
        playbackQueueId(video) == state.currentQueueId;
    final decoderGeneration = backendPlaybackGeneration;
    final decoderPositionGeneration = playbackPositionGeneration;
    final generation = ++_videoSwitchGeneration;
    _playbackNetworkHandoff.begin(generation);
    if (watchSelection ||
        retainWatchAudio && _watchSelectionGeneration == generation - 1) {
      _watchSelectionGeneration = generation;
    }
    _watchDetails = null;
    _pendingInstanceSelection = (
      generation: generation,
      decoderGeneration: retained?.decoderGeneration ?? decoderGeneration,
      decoderPositionGeneration:
          retained?.decoderPositionGeneration ?? decoderPositionGeneration,
      transportRevision:
          retained?.transportRevision ?? _transportIntentRevision,
      queueId: retained == null ? state.currentQueueId : retained.queueId,
      queueTarget: stagedQueue ? null : queueId,
      audio: retained?.audio ?? state.isAudio,
      requestedPlaying:
          retained == null ? _requestedPlaying : retained.requestedPlaying,
      sponsorTimelineAdmitted:
          retained?.sponsorTimelineAdmitted ?? _sponsorTimelineAdmitted,
      event: retained?.event ?? state.mediaEvent,
    );
    void abandonWatchHandoff() {
      final pending = _pendingInstanceSelection;
      if (isClosed ||
          generation != _videoSwitchGeneration ||
          pending?.generation != generation ||
          committedQueue) {
        return;
      }
      _pendingInstanceSelection = null;
      _sessionTransitionPending = false;
      _backendSwitchPending = false;
      _requestedBackendVideoId = state.currentlyPlaying?.videoId;
      _openingSong = null;
      if (pending!.transportRevision == _transportIntentRevision) {
        _requestedPlaying = pending.requestedPlaying;
      }
      _sponsorTimelineAdmitted = pending.sponsorTimelineAdmitted;
      if (state.hasVideo && !state.isHidden && !state.isClosing) {
        _retainedInstanceDecoder = (
          generation: generation,
          positionRevision: _progressGeneration,
          decoderGeneration: pending.decoderGeneration,
          decoderPositionGeneration: pending.decoderPositionGeneration,
        );
      }
    }

    watchHandoff?.onPreparing(abandonWatchHandoff);
    _requestedPlaying = playing;
    _automaticMusicSwitch = (automatic || skipUnavailable) && music != null
        ? _musicSwitchEpoch
        : null;
    _sponsorTimelineAdmitted = false;
    invalidateSponsorReplay();
    if (retainWatchAudio) {
      _watchAudioGeneration = generation;
    } else {
      _ownWatchAudioGeneration();
    }
    _clearMusicUploadChoice();
    _musicUploadFailure = null;
    _persistingMusicMatch = null;
    _alternateReady.value = false;
    _openingSong = music == null
        ? null
        : (generation: generation, entry: video, title: music.title);
    _clearResolvedMusicLyrics();
    _clearPlaybackRecovery(resetBudget: true);
    bool currentOccurrence() =>
        !isClosed &&
        instanceCurrent() &&
        generation == _videoSwitchGeneration &&
        watchRouteCurrent() &&
        (committedQueue || selectionTap?.current != false);
    bool active() =>
        currentOccurrence() &&
        (committedQueue ||
            (watchHandoff?.isCurrent() != false &&
                (!guardInstallation || canInstallQueue?.call() != false)));
    final sponsorTypes = _enabledSponsorTypes;
    List<SponsorSegment>? preparedSponsorSegments;
    var savedSponsorSegments = preparedMusic?.savedSponsors ??
        resolvedSponsors ??
        const <SponsorSegment>[];
    // Start optional community metadata while source metadata and focus are
    // loading. It never delays source setup, even on a failed connection.
    final knownSource = preparedMusic?.entry ?? resolvedVideo ?? video;
    var sponsorId = knownSource is Video
        ? musicTimelineId(knownSource)
        : knownSource.videoId;
    if (knownSource is Video &&
        knownSource.playbackSourceId is MusicAlternateUpload) {
      savedSponsorSegments = const [];
    }
    var sponsorPreparation = switch (knownSource) {
      _ when device => Future.value(const <SponsorSegment>[]),
      DownloadedVideo() => Future.value(knownSource.playbackSponsorSegments),
      Video(explicitMusicDownload: String()) => Future.value(
          _explicitDownload(knownSource)?.playbackSponsorSegments ??
              const <SponsorSegment>[]),
      Video(playbackSourceId: CachedMusicPlayback()) =>
        Future.value(const <SponsorSegment>[]),
      _ => _loadSponsorSegments(sponsorId, sponsorTypes),
    };
    final openingSponsorId = sponsorId;
    unawaited(sponsorPreparation.then((segments) {
      if (active() && sponsorId == openingSponsorId) {
        preparedSponsorSegments = segments;
      }
    }));
    _closePodcastVideo?.call();
    final podcast = activePodcast;
    if (podcast != null) await podcast.stop();
    if (!active()) return;
    _clearMetadataRetry();
    _progressGeneration++;
    _requestedBackendVideoId = video is Video && !device ? video.videoId : null;
    _backendSwitchPending = true;
    _clearBackendProgress();
    // Replacing the video disposes its controls and active gesture recognizer.
    // Settle first, because that disposal does not deliver drag end/cancel.
    videoDragCancelled();
    if (preparedMusic == null && !stagedQueue) {
      emit(state.copyWith(
          isClosing: false, requestedBackend: null, backendRecovery: null));
    }
    if (backendRequest != null && !retainOnFailure) {
      _recordBackendRequest(video.videoId, backendRequest);
    }
    try {
      // we move the existing video to the stack of played video
      Future<({Object error, StackTrace stack})?>? watchFocus;
      if (preparedMusic == null &&
          !requestedFocus &&
          !stagedQueue &&
          !decoderRequestsFocus) {
        final focus =
            _requestPlaybackFocus(audio: targetAudio, current: active);
        if (!kIsWeb && Platform.isAndroid && !targetAudio && video is Video) {
          // Resolve Watch metadata while Android is handling focus. The grant
          // is still required before publishing a new decoder command.
          watchFocus = focus.then((_) => null,
              onError: (Object error, StackTrace stack) {
            return (error: error, stack: stack);
          });
        } else {
          await focus;
          if (!active()) return;
        }
      }
      if (retainOnFailure && backendRequest != null) {
        final admitted = backendRequest.activityRoute != null
            ? backendRequest.isAdmitted(db)
            : backendRequest.matches(await db.getCurrentlySelectedServer());
        if (!active()) return;
        if (admitted) {
          _recordBackendRequest(video.videoId, backendRequest);
        } else if (backendRequest.activityRoute?.isPlaybackChoice == true) {
          throw StateError('The chosen playback connection changed.');
        } else {
          // A changed account or routing policy owns a new connection snapshot.
          backendRequest = null;
        }
      }
      bool isOffline = video is DownloadedVideo;
      // we want to switch to audio mode as soon as we can to prevent problems when switching from audio to video or the other way
      if (isOffline && audio == null) {
        setAudio(video.audioOnly);
      }

      const mediaEvent = MediaEvent(state: MediaState.loading);

      List<Video> videos = List.from(state.videos);
      List<DownloadedVideo> offlineVideos = List.from(state.offlineVideos);
      var currentlyPlaying = state.currentlyPlaying;
      var offlineCurrentlyPlaying = state.offlineCurrentlyPlaying;
      if (isOffline) {
        videos = [];
        currentlyPlaying = null;
      } else {
        offlineVideos = [];
        offlineCurrentlyPlaying = null;
      }

      if (preparedMusic == null && !stagedQueue && !nativeMusicBoundary) {
        emit(state.copyWith(
            mediaEvent: mediaEvent,
            bufferedPosition: Duration.zero,
            videos: videos,
            currentlyPlaying: currentlyPlaying,
            offlineVideos: offlineVideos,
            offlineCurrentlyPlaying: offlineCurrentlyPlaying));
      }
      late MediaCommand mediaCommand;
      if (openingFailure != null) throw openingFailure;
      if (!isOffline) {
        resolvingMetadata = true;
        final Video? resolved = preparedMusic?.entry as Video? ??
            resolvedVideo ??
            await PlaybackNetworkMetadataScope(
                    _playbackNetworkHandoff, generation, active)
                .run(() => _resolvePlaybackVideo(video as Video,
                        audio: audio ?? state.isAudio,
                        active: active,
                        fromWatchDetails:
                            watchHandoff != null || watchSelection,
                        retainOnFailure: retainOnFailure,
                        queueTraversal:
                            (automatic || skipUnavailable) && music != null,
                        backendRequest: backendRequest, onPrepared: (source) {
                      savedSponsorSegments =
                          source.download.playbackSponsorSegments;
                    }, onBackendRequest: (request) {
                      metadataAttempt = request;
                      if (watchHandoff != null) return;
                      _recordBackendRequest(video.videoId, request);
                      if (request.retryIndex > 0 || request.manualSelection) {
                        setEvent(MediaEvent(
                            state: MediaState.loading,
                            type: MediaEventType.backendRetry,
                            value: request.label));
                      }
                    }, onRetry: () {
                      if (!active() || watchHandoff != null) return;
                      setEvent(const MediaEvent(
                          state: MediaState.loading,
                          type: MediaEventType.metadataRetry));
                    }));
        resolvingMetadata = false;
        if (!active() || resolved == null) return;
        final v =
            retainOnFailure ? resolved.withFreshPlaybackMedia() : resolved;
        if (device && localMusicTrackForPlayback(v.videoId) == null) {
          throw StateError('Device music file unavailable');
        }
        _clearMetadataRetry();
        currentlyPlaying = v;
        if (admittedMusicDownload(v) case final mounted?
            when v.chapters.isEmpty && mounted.canBackfillChapters) {
          final saved = _profileDatabase.getDownloadByVideoId(v.videoId);
          final chapters = saved?.chapters;
          if (saved != null &&
              chapters != null &&
              mounted.hasSameChapterSource(saved)) {
            currentlyPlaying = v.copyWith(chapters: chapters);
          }
        }
        final timelineId = musicTimelineId(v);
        if (timelineId != sponsorId) {
          sponsorId = timelineId;
          savedSponsorSegments = const [];
          preparedSponsorSegments = null;
          sponsorPreparation = _loadSponsorSegments(timelineId, sponsorTypes);
          unawaited(sponsorPreparation.then((segments) {
            if (active()) preparedSponsorSegments = segments;
          }));
        }
        if (retainOnFailure && v.playbackSourceId is! MusicAlternateUpload) {
          startAt = state.position;
        }
        if (v.playbackSourceId case MusicAlternateUpload(sameRecording: false)
            when preparedMusic == null &&
                (state.currentlyPlaying == null ||
                    musicTimelineId(state.currentlyPlaying!) != timelineId)) {
          startAt = Duration.zero;
        }
        mediaCommand = MediaCommand(MediaCommandType.switchVideo,
            value: SwitchVideoValue(video: currentlyPlaying, startAt: startAt));
      } else {
        offlineCurrentlyPlaying =
            preparedMusic?.entry as DownloadedVideo? ?? video;
        // The Downloads view can still hold the pre-backfill snapshot.
        if (offlineCurrentlyPlaying.canBackfillChapters) {
          final saved = _profileDatabase.getDownloadByVideoId(video.videoId);
          if (saved != null &&
              saved.chapters != null &&
              offlineCurrentlyPlaying.hasSameChapterSource(saved)) {
            offlineCurrentlyPlaying =
                offlineCurrentlyPlaying.copyWith(chapters: saved.chapters);
          }
        }
        if (retainOnFailure) startAt = state.position;
        mediaCommand = MediaCommand(MediaCommandType.switchToOfflineVideo,
            value: offlineCurrentlyPlaying);
      }

      final length = currentlyPlaying?.lengthSeconds ??
          offlineCurrentlyPlaying?.lengthSeconds ??
          0;
      if (device) {
        _watchRepository = null;
        _watchAccount = null;
        _watchSource = null;
        _watchVideoId = null;
        _watchRevision = null;
      } else if (preparedMusic == null &&
          !stagedQueue &&
          selectionTap == null) {
        await _bindWatchSession(video.videoId,
            intentional: backendRequest == null && !retainOnFailure,
            source: currentlyPlaying?.watchSource,
            isCurrent: active,
            localOnly:
                _localWatchHistory(currentlyPlaying, offlineCurrentlyPlaying));
      }
      if (!active() || _switchingProfile || canInstallQueue?.call() == false) {
        return;
      }
      if (stagedQueue) _clearMusicHandoff();
      final edited =
          _hasEditedDownloadTimeline(currentlyPlaying, offlineCurrentlyPlaying);
      if (edited) {
        preparedSponsorSegments = const [];
        savedSponsorSegments = const [];
      }
      if (!device &&
          !edited &&
          !targetIsMusic &&
          !retainOnFailure &&
          backendRequest == null &&
          currentlyPlaying?.liveNow != true &&
          currentlyPlaying?.isUpcoming != true &&
          length > 0) {
        final sync = PlaybackSync.forDatabase(_profileDatabase);
        final checkpoint = await sync
            ?.open('watch:${video.videoId}', length * 1000)
            .catchError((Object _) => null);
        if (!active() ||
            _switchingProfile ||
            canInstallQueue?.call() == false) {
          return;
        }
        if (checkpoint != null && (startAt == null || resumeSyncedWatch)) {
          startAt = checkpoint.intent == PlaybackIntent.position
              ? Duration(milliseconds: checkpoint.positionMs)
              : Duration.zero;
          if (currentlyPlaying != null) {
            mediaCommand = MediaCommand(MediaCommandType.switchVideo,
                value: SwitchVideoValue(
                    video: currentlyPlaying, startAt: startAt));
          }
        }
      }
      final canResume = !device &&
          !edited &&
          (length > 0 ||
              !targetIsMusic &&
                  currentlyPlaying?.liveNow != true &&
                  currentlyPlaying?.isUpcoming != true);
      var resumeAt = startAt ??
          (canResume
              ? _profileDatabase
                  .getVideoPlaybackProgress(video.videoId)
                  .automaticStart(length)
              : null) ??
          Duration.zero;
      final preparedIntervals = _sponsorIntervals(
          preparedSponsorSegments ?? [], _enabledSponsorTypes,
          videoLength: length);
      final initialSegments = preparedIntervals.isNotEmpty
          ? preparedIntervals
          : _sponsorIntervals(
              offlineCurrentlyPlaying?.playbackSponsorSegments ??
                  savedSponsorSegments,
              _enabledSponsorTypes,
              videoLength: length);
      final initialSkip = currentlyPlaying?.liveNow == true ||
              currentlyPlaying?.isUpcoming == true
          ? null
          : initialSegments
              .where((segment) =>
                  segment.first <= resumeAt.inMilliseconds &&
                  resumeAt.inMilliseconds < segment.last)
              .firstOrNull;
      if (initialSkip != null && preparedMusic == null && !exactStartAt) {
        resumeAt = Duration(milliseconds: initialSkip.last);
        startAt = resumeAt;
        if (currentlyPlaying != null) {
          mediaCommand = MediaCommand(MediaCommandType.switchVideo,
              value:
                  SwitchVideoValue(video: currentlyPlaying, startAt: startAt));
        }
      }
      if (watchFocus != null) {
        final failure = await watchFocus;
        if (!active()) return;
        if (failure != null)
          Error.throwWithStackTrace(failure.error, failure.stack);
      }
      if (watchHandoff != null) {
        _releaseMusicStartupPriority(_prioritizedMusicStartup);
        _suspendMusicForWatch();
        _clearVideoAutoplayCountdown();
        ownPlaybackHistory();
        _watchVideoId = null;
      }
      _claimPlaybackSession();
      final incoming = currentlyPlaying ?? offlineCurrentlyPlaying;
      final readyHandoff = nativeMusicBoundary ||
          preserveMusicHandoff &&
              automatic &&
              incoming != null &&
              isAutomaticMusicHandoffTo(queueId) &&
              isMusicStandbyBuffered?.call(incoming) == true;
      _openingSong = null;
      _backendSwitchPending = false;
      if (currentlyPlaying != null && !stagedQueue) {
        _recordBackendRequest(
            currentlyPlaying.videoId, currentlyPlaying.backendPlayback);
      }
      // A drag can also begin while the replacement metadata is loading.
      videoDragCancelled();
      // The deadline can attach to the old occurrence during source setup.
      _pauseForSleepTrackChange(queueId);
      // Persist only coherent queue/current/context snapshots. A new request
      // may have changed playlist ownership or audio mode before metadata arrived.
      _sessionTransitionPending = false;
      if (!retainOnFailure && backendRequest == null ||
          resolvedVideo?.downloadPlaybackOnly == true) {
        _androidResumeSource = null;
        _androidRemoteOccurrence = null;
      }
      if (isOpenedAudioPlaybackId(video.videoId)) {
        if (_pendingOpenedAudio?.id == video.videoId) {
          _currentOpenedAudio = _pendingOpenedAudio;
        }
      } else {
        _currentOpenedAudio = null;
      }
      final snapshot = installQueue?.call(state) ?? state;
      final persistence = _profileDatabase.playbackSessionPersistence;
      if (!automatic) _sessionHistoryRevision = persistence.resetRevision;
      final replacingSuspended =
          targetIsMusic && _isIntentionalMusicOccurrence(snapshot, video)
              ? _suspendedMusicValue
              : null;
      committedQueue = true;
      _pendingInstanceSelection = null;
      final pendingBudget = _pendingStartupBudget;
      _mountedStartupBudget =
          targetIsMusic && pendingBudget?.occurrence == queueId
              ? pendingBudget
              : null;
      _pendingStartupBudget = null;
      final pendingTrace = _pendingMusicTrace;
      final incomingTrace = targetIsMusic
          ? selectionTap?.trace ??
              (pendingTrace?.occurrence == queueId
                  ? pendingTrace?.trace
                  : null) ??
              MusicPlaybackTrace()
          : null;
      final oldTrace = _decoderMusicTrace?.trace;
      if (!identical(oldTrace, incomingTrace)) {
        oldTrace?.finish(MusicPlaybackOutcome.cancelled);
      }
      _decoderMusicTrace = incomingTrace == null
          ? null
          : (generation: generation, trace: incomingTrace);
      _pendingMusicTrace = null;
      if (selectionTap != null) {
        _preparingSelectedSong = false;
        selectionTap.committed = true;
        selectionTap.openingGeneration = generation;
      }
      if (preparedMusic != null) {
        _committingMusicSelection = (
          generation: generation,
          request: _musicSelectionRequestRevision,
          command: mediaCommand,
        );
      }
      final firstOnlineSong = targetIsMusic &&
          selectionTap != null &&
          currentlyPlaying != null &&
          !state.hasVideo;
      emit(snapshot.copyWith(
          mediaEvent: readyHandoff
              ? const MediaEvent(state: MediaState.ready)
              : snapshot.mediaEvent,
          position: resumeAt,
          bufferedPosition: Duration.zero,
          startAt: startAt,
          sponsorSegments: initialSegments,
          nextSegment: const Pair(0, 0),
          forwardStep: settings.state.skipStep,
          rewindStep: settings.state.skipStep,
          mediaCommand: mediaCommand,
          currentlyPlaying: currentlyPlaying,
          selectedFullScreenIndex: _tabForVideo(snapshot, currentlyPlaying),
          backendRecovery: preparedMusic == null &&
                  !stagedQueue &&
                  currentlyPlaying?.playbackConnection?.isInstanceFallback !=
                      true
              ? snapshot.backendRecovery
              : null,
          requestedBackend: currentlyPlaying?.backendPlayback,
          offlineCurrentlyPlaying: offlineCurrentlyPlaying));
      if (watchHandoff != null) {
        if (watchHandoff.loadDetails case final load?
            when video is Video &&
                currentlyPlaying != null &&
                !state.isAudio &&
                _samePlaybackSource(video, currentlyPlaying)) {
          _deferWatchDetails(currentlyPlaying, load,
              queueRevision: _musicQueueRevision);
        }
        watchHandoff.onCommitted();
      }
      if (!state.isAudio && currentlyPlaying != null) {
        unawaited(
            backfillLegacyDownloadChapters(_profileDatabase, currentlyPlaying)
                .catchError((Object error) {
          log.fine('Could not save download chapters (${error.runtimeType})');
        }));
      }
      if (selectionTap != null && preparedMusic != null) {
        _completeMusicTap(selectionTap);
      }
      // Source preparation can skip an opening interval without a seek
      // command. Wait for decoder progress before offering to replay it.
      _sponsorTimelineAdmitted = true;
      _initialSponsorSkip = preparedMusic != null
          ? preparedMusic.initialSkip
          : exactStartAt
              ? null
              : initialSkip;
      if (selectionTap?.presentationDismissed == true ||
          (selectionPresentation != null &&
              selectionPresentation != musicSelectionPresentationRevision)) {
        // A cold tap may have been minimized before a decoder or queue existed.
        if (state.isHidden || state.isMini) _showMiniPlayerSurface();
      } else if (expandPlayer) {
        showBigPlayer();
      }
      onPlaybackCommitted?.call();
      if (previousQueue != null) _offerPreviousMusicQueue(previousQueue);
      _beginLearning(_learningVideo,
          selectedByUser: selectedByUser,
          musicSource: musicLearningSource ??
              (selectedByUser
                  ? MusicPlaybackSource.selected
                  : backendRequest == null && !retainOnFailure
                      ? MusicPlaybackSource.autoplay
                      : null));
      _savedSponsors = savedSponsorSegments.isEmpty
          ? null
          : (queueId: state.currentQueueId, segments: savedSponsorSegments);
      // The first song always changes the mounted entry. onChange already
      // captured this queue synchronously, before the decoder can consume it.
      if (!firstOnlineSong) unawaited(_saveSession(state));
      if (resetShuffleOnCommit) {
        try {
          await settings.setShuffle(false);
        } catch (error) {
          log.fine('Could not save Shuffle state (${error.runtimeType})');
        }
        if (!active()) return;
      }
      if ((preparedMusic != null || stagedQueue || selectionTap != null) &&
          !device &&
          !retainOnFailure) {
        try {
          await _bindWatchSession(video.videoId,
              intentional: true,
              source: currentlyPlaying?.watchSource,
              isCurrent: active,
              localOnly: _localWatchHistory(
                  currentlyPlaying, offlineCurrentlyPlaying));
        } catch (error) {
          log.fine(
              'Could not record history for selected song (${error.runtimeType})');
        }
        if (!active()) return;
        if (stagedQueue && replacingSuspended?.isNotEmpty != true) {
          await _saveSession(state);
        }
      }
      if (replacingSuspended?.isNotEmpty == true) {
        // Only the admitted Music session may replace the durable pause.
        await _saveSession(state, replacingSuspended: replacingSuspended);
        if (!active()) return;
      }
      if (_playlistReference != null) {
        await saveProgress(resumeAt.inSeconds);
        if (!active()) return;
      }

      final historyVideo = _learningVideo;
      final historyWrite = _activeHistoryWrite;
      if (historyWrite != null &&
          historyWrite.origin == PlaybackHistoryOrigin.video &&
          historyVideo != null) {
        final saved = offlineCurrentlyPlaying ??
            (currentlyPlaying == null
                ? null
                : _explicitDownload(currentlyPlaying));
        await historyWrite.record(HistoryVideoCache(
            historyVideo.videoId,
            historyVideo.title ?? '',
            historyVideo.author,
            ImageObject.getBestThumbnail(historyVideo.videoThumbnails)?.url ??
                '',
            authorId: historyVideo.authorId,
            playedFromDownload: saved != null,
            downloadAccountId: saved?.accountId,
            lengthSeconds: historyVideo.lengthSeconds,
            musicMetadata: historyVideo.musicMetadata)
          ..rememberPlaybackSource(currentlyPlaying ?? historyVideo,
              profileId: historyWrite.profileId));
        if (!active()) return;
        _activeHistoryWrite = null;
        playbackHistoryRevision.value++;
      }

      await setSponsorBlock(
          prepared: sponsorPreparation, preparedTypes: sponsorTypes);
      if (!active()) return;

      if (!isTv) {
        try {
          final item = await getMediaItem(currentIndex);
          if (active()) {
            _bindMusicMediaActions(item);
            final artwork = item?.artUri;
            if (item != null &&
                (artwork?.scheme == 'https' || artwork?.scheme == 'http') &&
                MusicStartupPriority.active.value &&
                identical(mediaHandler, _mediaSessionHandler) &&
                _hasCurrentMusicMediaTarget(state)) {
              mediaHandler.mediaItem.add(item.copyWith(artUri: null));
              unawaited(_publishMusicArtwork(mediaHandler, item.id));
            } else {
              mediaHandler.mediaItem.add(item);
            }
            _publishQueueNavigation(state);
          }
        } catch (error, stack) {
          // Artwork/storage failures must not remove a playable queue item.
          log.warning('Could not update playback notification', error, stack);
        }
      }
    } catch (err, stack) {
      if (!active() || err is PlaybackNetworkRecoveryInProgress) return;
      if (watchHandoff != null) {
        log.warning('Watch handoff failed (${err.runtimeType})', null, stack);
        return;
      }
      if (!committedQueue && targetIsMusic) {
        final budget =
            selectionTap?.startupBudget ?? MusicStartupBudget.current;
        _releaseMusicStartupPriority(budget);
        final pendingTrace = _pendingMusicTrace;
        final trace = selectionTap?.trace ??
            (pendingTrace?.occurrence == queueId ? pendingTrace?.trace : null);
        trace?.finish(MusicPlaybackOutcome.failed, error: err);
      }
      if (stagedQueue && !committedQueue) {
        if (reportStagedFailure) rethrow;
        log.fine('Could not install saved Music queue (${err.runtimeType})');
        return;
      }
      if (preparedMusic != null && isCommittingMusicSelection) {
        log.fine('Could not record selected song details (${err.runtimeType})');
        return;
      }
      _clearMusicHandoff();
      _openingSong = null;
      _clearMetadataRetry();
      _backendSwitchPending = false;
      final repeat = _queueRepeatMode;
      final canAdvance = repeat != PlayerRepeat.repeatOne &&
          (state.playQueue.any((id) => id != queueId && _canOpenQueueId(id)) ||
              !playlistComplete ||
              repeat == PlayerRepeat.repeatAll);
      final lastQueueFailure = state.videos.length > 1 && !canAdvance;
      if (device ||
          err is PlaybackNetworkOffline ||
          openingFailure != null ||
          retainOnFailure ||
          (video is Video &&
              (state.backendRecovery != null ||
                  video.musicMetadata != null ||
                  (video.canRoutePublicly &&
                      state.videos.length == 1 &&
                      isPlaybackMetadataRetryable(err)) ||
                  lastQueueFailure))) {
        if (lastQueueFailure) startAt ??= Duration.zero;
        videoDragCancelled();
        _sessionTransitionPending = false;
        // Retry belongs to this selection, even when metadata never arrived.
        // Do not carry the previous video's position into a newly chosen song.
        final watchDetails = retainOnFailure && video is Video
            ? _currentWatchDetailsFor(video)
            : null;
        emit(state.copyWith(
            currentlyPlaying: watchDetails?.copyWith(
                    formatStreams: null,
                    adaptiveFormats: null,
                    dashUrl: null,
                    hlsUrl: null) ??
                (video is Video ? video : null),
            selectedFullScreenIndex: _tabForVideo(state, video),
            offlineCurrentlyPlaying: video is DownloadedVideo ? video : null,
            isPlaying: false,
            position:
                retainOnFailure ? state.position : startAt ?? state.position,
            startAt:
                retainOnFailure ? state.position : startAt ?? state.startAt));
        final result = err is MusicAlternateUploadResult ? err : null;
        final musicError = video is Video && video.musicMetadata != null;
        if ((resolvingMetadata || openingFailure != null) &&
            _isUnavailableSong(err,
                includeChoices: canSkipUnavailablePlaylistOccurrence) &&
            trySkipUnavailableMusicOccurrence(
                generation: generation, occurrenceId: queueId)) {
          return;
        }
        if (video is Video &&
            result?.status == MusicAlternateUploadStatus.choose) {
          _offerMusicUploadChoices(video, result!.choices);
        }
        if (!_pauseForSleepTrackChange(queueId)) pause();
        final reason = err is PlaybackNetworkOffline
            ? PlaybackFailureReason.networkOffline
            : result != null
                ? musicUploadFailureReasonFor(result.status)
                : supportsPlaybackBackup(video) && isBackendRetryable(err)
                    ? PlaybackFailureReason.temporaryStreamFailure
                    : musicError
                        ? musicUploadFailureReasonFor(
                            classifyMusicAlternateFailure(err))
                        : null;
        final attempt = metadataAttempt;
        final typedMetadataFailure = resolvingMetadata &&
            video is Video &&
            (err is PlaybackNetworkOffline ||
                isUnexplainedRecordingNotFound(err) ||
                isPrivateRecordingPlaceholder(err) ||
                isNadekoPlaybackOrigin(attempt?.server ?? watchOrigin) ||
                !musicError &&
                    (err is InvidiousServiceError ||
                        err is NerdVpnAccessRequired ||
                        err is GatewayAuthenticationRequired ||
                        err is GatewayTransportUnavailable));
        ({Server primary, Server target})? watchBackup;
        if (typedMetadataFailure &&
            !musicError &&
            isKnownPublicRecording(video) &&
            canOfferRecordingBackupFor(err) &&
            attempt != null &&
            !attempt.manualSelection &&
            !attempt.isInstanceFallback &&
            attempt.activityRoute?.isPlaybackChoice != true) {
          final primary = attempt.preferredServer;
          Server? target;
          try {
            target = await service.savedRecordingBackupFor(attempt,
                videoId: video.videoId);
          } catch (_) {
            // The original recording failure still applies if the saved
            // backup no longer resolves.
          }
          if (!active()) return;
          if (target != null) watchBackup = (primary: primary, target: target);
        }
        final failure = typedMetadataFailure
            ? RecordingPlaybackFailure(
                error: err,
                instance: attempt?.server ?? watchOrigin,
                stage: RecordingFailureStage.metadata,
                reason: reason,
                watchBackup: watchBackup,
                watchRequest: watchBackup == null ? null : attempt)
            : reason;
        setEvent(MediaEvent(state: MediaState.error, value: failure));
        return;
      }
      if (state.videos.length == 1) {
        // if we can't get video details, we need to stop everything
        log.severe(
            "Couldn't play video  '${video.videoId}', stopping player to avoid app crash");
        hide();
      } else {
        // if we have more than 1 video
        log.severe(
            "Couldn't play video  '${video.videoId}', removing it from the queue");

        removeVideoFromQueue(playbackQueueId(video));
        _playNextNow();
      }
    } finally {
      if (watchHandoff != null) abandonWatchHandoff();
      if (_pendingInstanceSelection?.generation == generation) {
        _pendingInstanceSelection = null;
      }
      if (watchOrigin != null &&
          !isClosed &&
          !_switchingProfile &&
          instanceCurrent() &&
          generation == _videoSwitchGeneration &&
          !watchRouteCurrent()) {
        _clearMetadataRetry();
        _backendSwitchPending = false;
        _sessionTransitionPending = false;
        setEvent(MediaEvent(
            state: MediaState.error,
            value: RecordingPlaybackFailure(
                error: StateError('The original playback connection changed.'),
                instance: watchOrigin,
                stage: RecordingFailureStage.metadata)));
      }
      if (stagedQueue && !committedQueue && currentOccurrence()) {
        _openingSong = null;
        _backendSwitchPending = false;
        _sessionTransitionPending = false;
        _requestedBackendVideoId = state.currentlyPlaying?.videoId;
        _abandonMusicSelection();
      }
    }
  }

  /// Retry the current video with a user-selected backend. This does not change
  /// the preferred backend unless the picker explicitly asks to save it.
  Future<void> selectBackend(String? value,
      {bool saveAsPreferred = false,
      String? expectedVideoId,
      BackendPlayback? expectedRequest}) async {
    final video = state.currentlyPlaying;
    final request = state.requestedBackend ?? video?.backendPlayback;
    if (isClosed ||
        _isDisposing ||
        _switchingProfile ||
        state.isClosing ||
        _manualSelectionPending ||
        _backendSwitchPending ||
        video == null ||
        video.explicitMusicDownload != null ||
        state.offlineCurrentlyPlaying != null ||
        request == null ||
        request.isInstanceFallback ||
        !_admitsPlaylistRecoveryRoute(video, request) ||
        request.server.backendSelector == null ||
        (expectedVideoId != null && expectedVideoId != video.videoId) ||
        (expectedRequest != null && !identical(expectedRequest, request))) {
      throw StateError('The current video or connection changed.');
    }
    final generation = _videoSwitchGeneration;
    final instanceRevision = _instanceSelectionRevision;
    final source = db;
    final profile = source.profileId;
    final owner = source.forProfile(profile);
    final proxy = NetworkProxy.instance.config;
    final backendRetries = PlaybackInstanceFallback.backendRetries(owner);
    bool sameProfile() => identical(db, source) && source.profileId == profile;
    bool active() =>
        !isClosed &&
        !_isDisposing &&
        !_switchingProfile &&
        !state.isClosing &&
        sameProfile() &&
        !NetworkProxy.instance.isChanging &&
        identical(NetworkProxy.instance.config, proxy) &&
        instanceRevision == _instanceSelectionRevision &&
        generation == _videoSwitchGeneration &&
        state.currentlyPlaying?.videoId == video.videoId &&
        _admitsPlaylistRecoveryRoute(video, request) &&
        identical(
            state.requestedBackend ?? state.currentlyPlaying?.backendPlayback,
            request);
    _manualSelectionPending = true;
    try {
      final route = request.activityRoute;
      var saved = owner.getAccount(request.preferredServer.accountId);
      final expectedSelector = saved?.backendSelector;
      if (!active() ||
          saved == null ||
          expectedSelector == null ||
          saved.gatewayEnabled != request.preferredServer.gatewayEnabled ||
          !request.isAdmitted(source)) {
        throw StateError('The current video or connection changed.');
      }
      if (saveAsPreferred) {
        final updated = await owner.updateBackendPreferences(saved, (latest) {
          final selector = latest.backendSelector;
          if (!active() ||
              selector == null ||
              selector != expectedSelector ||
              latest.gatewayEnabled != request.preferredServer.gatewayEnabled ||
              (route == null && !latest.inUse)) {
            throw StateError('The current video or connection changed.');
          }
          return selector.withSelection(latest, value);
        });
        // A pinned playback account may differ from the app's selection.
        if (sameProfile() && updated.inUse) {
          await fileDb.refreshAccount(updated);
          final app = settings.appCubit;
          final selected =
              sameProfile() ? owner.getAccount(updated.accountId) : null;
          final current = app.state.server;
          if (selected != null &&
              selected.inUse &&
              selected.url == updated.url &&
              !app.isClosed &&
              current?.profileId == profile &&
              current?.accountId == selected.accountId &&
              current?.url == selected.url) {
            app.setServer(selected);
          }
        }
        saved = updated;
      }
      if (!active()) throw StateError('The current video changed.');
      final scope = route == null
          ? null
          : route.isPlaybackChoice
              ? ActivityInstanceRoute.forPlaybackChoice(
                  source, route.activity, saved)
              : await ActivityInstanceRoute.resolve(source, route.activity,
                  publicContent: false, originatingAccount: saved);
      final selection = BackendPlayback.manual(saved, value,
          health: service.backendHealth,
          backendRetries: backendRetries,
          reliabilityOwner: owner,
          activityRoute: scope);
      if (!active() ||
          owner.getAccount(saved.accountId)?.gatewayEnabled !=
              saved.gatewayEnabled ||
          !selection.isAdmitted(source)) {
        throw StateError('The playback connection changed.');
      }
      final startAt = state.position;
      final playing =
          state.mediaEvent.state == MediaState.error ? true : requestedPlaying;
      pause();
      await _switchToVideo(video,
          startAt: startAt, playing: playing, backendRequest: selection);
    } finally {
      if (instanceRevision == _instanceSelectionRevision) {
        _manualSelectionPending = false;
      }
    }
  }

  Future<void> playOfflineVideos(List<DownloadedVideo> offlineVids,
      {int startIndex = 0,
      bool fromMusic = false,
      bool songTap = false}) async {
    _invalidatePreviousMusicQueue();
    if (offlineVids.isEmpty ||
        startIndex < 0 ||
        startIndex >= offlineVids.length ||
        _switchingProfile ||
        offlineVids.any(
            (video) => video.profileId != _profileDatabase.profileId)) return;
    if (offlineVids
        .any((video) => !DownloadedVideo.isSafeFileId(video.videoId))) {
      return;
    }
    log.fine('Playing ${offlineVids.length} offline videos');
    await _playVideos(offlineVids,
        fromMusic: fromMusic,
        songTap: songTap,
        startIndex: startIndex,
        audio: offlineVids[startIndex].audioOnly,
        bindQueue: _bindOfflineQueue);
  }

  void _bindOfflineQueue({String? queueTitle, String? deviceSelectionId}) {
    _queuedDeviceSelectionId = deviceSelectionId;
    _requestedPlaying = null;
    _sessionTransitionPending = true;
    _bindPlaylist(null, [], queueTitle: queueTitle);
  }

  Future<void> shuffleMusicDownloads(List<DownloadedVideo> files,
      {required bool Function() isCurrent}) async {
    final requested = List.of(files);
    List<DownloadedVideo>? resolveFiles() =>
        _resolveCompletedMusicDownloads(requested, isCurrent: isCurrent);
    final ready = resolveFiles();
    if (ready == null) return;
    await _playVideos(ready,
        audio: true,
        fromMusic: true,
        shuffleOnce: true,
        canCommit: () => resolveFiles() != null,
        bindQueue: _bindOfflineQueue);
  }

  List<DownloadedVideo>? _resolveCompletedMusicDownloads(
      List<DownloadedVideo> files,
      {bool Function()? isCurrent,
      bool allowRepeats = false}) {
    if (files.isEmpty ||
        isClosed ||
        _isDisposing ||
        _switchingProfile ||
        state.isClosing ||
        _profileDatabase.profileId != db.profileId ||
        isCurrent?.call() == false) {
      return null;
    }
    final ids = <String>{};
    final result = <DownloadedVideo>[];
    for (final file in files) {
      final saved = readyMusicDownload(_profileDatabase, file.videoId);
      if (saved == null ||
          (!allowRepeats && !ids.add(file.videoId)) ||
          !_sameSavedMusicFile(file, saved)) {
        return null;
      }
      result.add(saved);
    }
    return result;
  }

  bool get canAddMusicDownloadsToQueue {
    if (isClosed ||
        _isDisposing ||
        _switchingProfile ||
        _sessionTransitionPending ||
        _backendSwitchPending ||
        _preparingSelectedSong ||
        state.isClosing ||
        activePodcast != null ||
        _profileDatabase.profileId != db.profileId) {
      return false;
    }
    if (state.isHidden || !state.hasVideo) {
      return state.mediaEvent.state != MediaState.loading;
    }
    final current = state.currentlyPlaying ?? state.offlineCurrentlyPlaying;
    return state.isAudio &&
        _isMusicEntry(current) &&
        [...state.videos, ...state.offlineVideos]
            .any((entry) => playbackQueueId(entry) == state.currentQueueId);
  }

  Future<bool> addMusicDownloadsToQueue(List<DownloadedVideo> files,
      {required bool Function() isCurrent}) async {
    if (!canAddMusicDownloadsToQueue) return false;
    final ready = _resolveCompletedMusicDownloads(files, isCurrent: isCurrent);
    if (ready == null) return false;
    final idle = state.isHidden || !state.hasVideo;
    if (!idle && state.videos.isNotEmpty) {
      _enqueueMusicDownloadVideos(ready, next: false);
      return true;
    }
    final pinned = [
      for (final file in ready)
        file.copyWith(explicitMusicDownload: musicDownloadFingerprint(file)),
    ];
    if (idle) {
      await _playVideos(pinned,
          audio: true,
          fromMusic: true,
          retainQueueOrder: true,
          bindQueue: _bindOfflineQueue);
    } else {
      _insertOfflineMusicEntries(pinned, next: false);
    }
    return true;
  }

  void _enqueueMusicDownloadVideos(List<DownloadedVideo> files,
      {required bool next, PlaylistReference? recommendationSource}) {
    enqueueQueueCopies([
      for (final file in files)
        _musicDownloadQueueVideo(file, '${file.videoId}#1'),
    ], next: next, recommendationSource: recommendationSource);
  }

  Video _musicDownloadQueueVideo(DownloadedVideo file, String occurrence) =>
      Video(
        videoId: file.videoId,
        queueEntryId: occurrence,
        title: file.musicMetadata!.title,
        author: file.musicMetadata!.artist,
        lengthSeconds: file.lengthSeconds,
        musicMetadata: file.musicMetadata,
        explicitMusicDownload:
            file.explicitMusicDownload ?? musicDownloadFingerprint(file),
      );

  List<Video>? _onDeviceCatalogEntries(List<DownloadedVideo> files,
      {required bool preserveOccurrences}) {
    final library = LocalMusicLibrary.instance;
    final entries = <Video>[];
    for (final file in files) {
      if (file.profileId != _profileDatabase.profileId) return null;
      final occurrence = playbackQueueId(file);
      if (isLocalMusicPlaybackId(file.videoId)) {
        final track = localMusicTrackForPlayback(file.videoId);
        final video = track == null ? null : devicePlaylistVideo(track);
        if (video == null ||
            library.playlistTrackById(video.videoId,
                    visibleOnly: !preserveOccurrences) !=
                track) {
          return null;
        }
        entries.add(preserveOccurrences
            ? video.copyWith(
                queueEntryId: occurrence, lengthSeconds: file.lengthSeconds)
            : video);
      } else {
        final fingerprint =
            file.explicitMusicDownload ?? musicDownloadFingerprint(file);
        final saved = readyMusicDownload(_profileDatabase, file.videoId,
            fingerprint: fingerprint);
        if (saved == null &&
            (!preserveOccurrences ||
                file.musicMetadata?.title.trim().isNotEmpty != true)) {
          return null;
        }
        entries.add(_musicDownloadQueueVideo(
            (saved ?? file).copyWith(explicitMusicDownload: fingerprint),
            preserveOccurrences ? occurrence : '${file.videoId}#1'));
      }
    }
    return entries;
  }

  /// Play the visible library order from the requested row. Both source types
  /// share the offline queue, but retain separate playback identities.
  Future<void> playOnDeviceMusic(List<OnDeviceMusicEntry> tracks,
          {int startIndex = 0,
          String? queueTitle,
          bool songTap = false,
          bool collectionDetail = false,
          bool retainQueueOrder = false,
          bool Function()? isCurrent}) =>
      _playOnDeviceMusic(tracks,
          startIndex: startIndex,
          queueTitle: queueTitle,
          songTap: songTap,
          collectionDetail: collectionDetail,
          retainQueueOrder: retainQueueOrder,
          isCurrent: isCurrent);

  Future<void> playOnDeviceResultSong(OnDeviceMusicEntry song,
          {String? queueTitle, bool Function()? isCurrent}) =>
      _playOnDeviceMusic([song],
          startIndex: 0,
          queueTitle: queueTitle,
          songTap: true,
          tapScope: MusicSongTapQueueScope.songOnly,
          isCurrent: isCurrent);

  Future<void> shuffleLocalMusic(List<LocalMusicTrack> tracks,
      {required String queueTitle, required bool Function() isCurrent}) async {
    // A cold launcher request can arrive while Android audio is starting.
    await _playerReady;
    await _playOnDeviceMusic(tracks.map(OnDeviceMusicEntry.device).toList(),
        startIndex: 0,
        queueTitle: queueTitle,
        isCurrent: isCurrent,
        shuffleOnce: true);
  }

  Future<void> _playOnDeviceMusic(List<OnDeviceMusicEntry> tracks,
      {required int startIndex,
      String? queueTitle,
      bool songTap = false,
      MusicSongTapQueueScope? tapScope,
      bool collectionDetail = false,
      bool retainQueueOrder = false,
      bool shuffleOnce = false,
      bool Function()? isCurrent,
      ValueChanged<String>? onQueueBound}) async {
    if (isCurrent?.call() == false) return;
    _invalidatePreviousMusicQueue();
    if (startIndex < 0 || startIndex >= tracks.length) return;
    final requested = List.of(tracks);
    final library = LocalMusicLibrary.instance;
    final selection = library.selectionId;
    final files =
        _resolveOnDeviceMusic(requested, selection, isCurrent: isCurrent);
    if (files == null) {
      if (isCurrent?.call() != false) {
        _reportUnavailableLocalMusic(songTap: songTap);
      }
      return;
    }
    final usesDevice =
        files.any((entry) => isLocalMusicPlaybackId(entry.videoId));
    final entries = _assignDeviceQueueOccurrences(files);
    await _playVideos(entries,
        startIndex: startIndex,
        audio: true,
        fromMusic: true,
        songTap: songTap,
        tapScope: tapScope,
        collectionDetail: collectionDetail,
        retainQueueOrder: retainQueueOrder,
        shuffleOnce: shuffleOnce,
        canCommit: () =>
            _resolveOnDeviceMusic(requested, selection,
                isCurrent: isCurrent, revalidate: files) !=
            null,
        bindQueue: () {
          _bindOfflineQueue(
              queueTitle: queueTitle,
              deviceSelectionId: usesDevice ? selection : null);
          onQueueBound?.call(playbackQueueId(entries[startIndex]));
        });
  }

  List<DownloadedVideo>? _resolveOnDeviceMusic(
      List<OnDeviceMusicEntry> tracks, String? selectionId,
      {bool Function()? isCurrent, List<DownloadedVideo>? revalidate}) {
    if (tracks.isEmpty ||
        isClosed ||
        _isDisposing ||
        _switchingProfile ||
        state.isClosing ||
        _profileDatabase.profileId != db.profileId ||
        isCurrent?.call() == false) {
      return null;
    }
    final library = LocalMusicLibrary.instance;
    // Commit guards must recheck every original row, including moved-file
    // aliases. Only the first pass needs to construct queue entries.
    final resolved = revalidate ?? <DownloadedVideo>[];
    final acceptsDevice = library.acceptsSessionSelection(selectionId);
    for (var i = 0; i < tracks.length; i++) {
      final entry = tracks[i];
      if (entry.deviceTrack != null) {
        if (!acceptsDevice) return null;
        final track = library.visibleTrackById(entry.id);
        if (track == null) return null;
        if (revalidate == null) {
          resolved
              .add(localMusicPlaybackEntry(track, _profileDatabase.profileId));
        }
      } else {
        final download = entry.download!;
        final fingerprint = revalidate == null
            ? musicDownloadFileFingerprint(download, entry.downloadFileProof!)
            : revalidate[i].explicitMusicDownload;
        if (fingerprint == null) return null;
        final saved = readyMusicDownload(_profileDatabase, download.videoId,
            fingerprint: fingerprint);
        if (saved == null) return null;
        if (revalidate == null) {
          resolved.add(saved.copyWith(explicitMusicDownload: fingerprint));
        }
      }
    }
    return resolved;
  }

  List<DownloadedVideo> _assignDeviceQueueOccurrences(
      List<DownloadedVideo> files,
      {Iterable<String> reserved = const []}) {
    final used = reserved.toSet();
    return files.map((entry) {
      final source = entry.videoId;
      if (!isLocalMusicPlaybackId(source) || used.add(source)) return entry;
      final id = _newLocalOccurrence(source, used.contains);
      used.add(id);
      return entry.copyWith(videoId: id);
    }).toList();
  }

  bool _canEnqueueOnDeviceMusic(List<OnDeviceMusicEntry> tracks) {
    if (activePodcast != null || _sessionTransitionPending) return false;
    if (state.isHidden || !state.hasVideo) {
      return state.mediaEvent.state != MediaState.loading;
    }
    final entries =
        state.videos.isNotEmpty ? state.videos : state.offlineVideos;
    return _canEnqueueMusicSelection(tracks) &&
        _inMusicQueue &&
        entries
            .any((entry) => playbackQueueId(entry) == state.currentQueueId) &&
        (!entries.any((entry) => isLocalMusicPlaybackId(entry.videoId)) ||
            LocalMusicLibrary.instance
                .acceptsSessionSelection(_queuedDeviceSelectionId));
  }

  bool canEnqueueOnDeviceMusic(List<OnDeviceMusicEntry> tracks) {
    if (!_canEnqueueOnDeviceMusic(tracks)) return false;
    final files =
        _resolveOnDeviceMusic(tracks, LocalMusicLibrary.instance.selectionId);
    return files != null &&
        (state.isHidden ||
            state.videos.isEmpty ||
            _onDeviceCatalogEntries(files, preserveOccurrences: false) != null);
  }

  Future<bool> enqueueOnDeviceMusic(List<OnDeviceMusicEntry> tracks,
      {required bool next, bool Function()? isCurrent}) async {
    if (!_canEnqueueOnDeviceMusic(tracks)) return false;
    final selection = LocalMusicLibrary.instance.selectionId;
    final files =
        _resolveOnDeviceMusic(tracks, selection, isCurrent: isCurrent);
    if (files == null) return false;
    if (state.isHidden || !state.hasVideo) {
      await playOnDeviceMusic(tracks, isCurrent: isCurrent);
    } else if (state.videos.isNotEmpty) {
      final entries =
          _onDeviceCatalogEntries(files, preserveOccurrences: false);
      if (entries == null) return false;
      if (tracks.any((entry) => entry.deviceTrack != null)) {
        _queuedDeviceSelectionId = selection;
      }
      _enqueueQueueCopies(entries, next: next);
      await _saveSession(state);
    } else {
      if (files.any((entry) => isLocalMusicPlaybackId(entry.videoId))) {
        _queuedDeviceSelectionId = selection;
      }
      _insertOfflineMusicEntries(
          _assignDeviceQueueOccurrences(files,
              reserved: state.offlineVideos.map(playbackQueueId)),
          next: next);
      await _saveSession(state);
    }
    return true;
  }

  void _reportUnavailableLocalMusic({required bool songTap}) {
    if (isClosed ||
        _isDisposing ||
        _switchingProfile ||
        state.isClosing ||
        _profileDatabase.profileId != db.profileId) {
      return;
    }
    final tap = _originatingMusicTap;
    if (tap?.current == false) return;
    if (tap == null) _cancelMusicSelection();
    if (_canPrepareMusicSelection ||
        tap != null ||
        (songTap && canSaveNamedMusicQueue)) {
      musicSelectionFailureRevision.value++;
    } else {
      setEvent(const MediaEvent(state: MediaState.error));
    }
  }

  LocalMusicTrack? _localTrackForNewQueue(String id) {
    final track = localMusicTrackForPlayback(id);
    return track == null ||
            LocalMusicLibrary.instance.isExplicitTrackHidden(track)
        ? null
        : track;
  }

  Future<void> playLocalMusic(List<LocalMusicTrack> tracks,
      {int startIndex = 0,
      String? queueTitle,
      bool songTap = false,
      bool collectionDetail = false}) async {
    if (isClosed ||
        _isDisposing ||
        _switchingProfile ||
        _profileDatabase.profileId != db.profileId) return;
    _invalidatePreviousMusicQueue();
    final entries = <DownloadedVideo>[];
    for (final requested in tracks) {
      final track = _localTrackForNewQueue(requested.playbackId);
      if (track == null) {
        _reportUnavailableLocalMusic(songTap: songTap);
        return;
      }
      entries.add(localMusicPlaybackEntry(track, _profileDatabase.profileId));
    }
    if (startIndex < 0 || startIndex >= entries.length) {
      _reportUnavailableLocalMusic(songTap: songTap);
      return;
    }
    await _playVideos(_assignDeviceQueueOccurrences(entries),
        startIndex: startIndex,
        audio: true,
        songTap: songTap,
        collectionDetail: collectionDetail,
        canCommit: () => entries
            .every((entry) => _localTrackForNewQueue(entry.videoId) != null),
        bindQueue: () => _bindOfflineQueue(
            queueTitle: queueTitle,
            deviceSelectionId: LocalMusicLibrary.instance.selectionId));
  }

  LocalMusicTrack? openedAudioTrack(String id) {
    final pending = _pendingOpenedAudio;
    if (pending?.id == id) return pending?.track;
    final current = _currentOpenedAudio;
    return current?.id == id ? current?.track : null;
  }

  LocalMusicTrack? _authorizedLocalTrack(String id) =>
      isOpenedAudioPlaybackId(id)
          ? openedAudioTrack(id)
          : localMusicTrackForPlayback(id);

  /// Returns a cleanup action scoped to the queue installed for this open.
  Future<VoidCallback?> playOpenedAudio(OpenedMusicFile file,
      {required bool Function() isCurrent}) async {
    if (!isCurrent() || isClosed) return null;
    _invalidatePreviousMusicQueue();
    if (!_hasAudioSession) {
      final session = await AudioSession.instance;
      if (!isClosed && !_hasAudioSession) audioSession = session;
    }
    if (isClosed ||
        _isDisposing ||
        _switchingProfile ||
        _profileDatabase.profileId != db.profileId ||
        !isCurrent()) {
      return null;
    }
    final previous = _sessionOwner;
    if (previous != null &&
        !identical(previous, this) &&
        !previous.isClosed &&
        previous.state.hasVideo) {
      previous.pause();
    }
    ({String id, int generation})? openedQueue;
    void rememberQueue(String id) =>
        openedQueue = (id: id, generation: _playlistGeneration);

    if (file.indexedTrack case final track?) {
      await _playOnDeviceMusic([OnDeviceMusicEntry.device(track)],
          startIndex: 0, isCurrent: isCurrent, onQueueBound: rememberQueue);
    } else {
      final id = 'device:open:${_nextLocalOccurrence++}';
      final track =
          LocalMusicTrack(uri: file.uri.toString(), title: file.title);
      _pendingOpenedAudio = (id: id, track: track, seekable: file.seekable);
      try {
        await _playVideos([
          localMusicPlaybackEntry(track, _profileDatabase.profileId,
              occurrenceId: id),
        ], audio: true, canCommit: isCurrent, bindQueue: () {
          _bindOfflineQueue();
          rememberQueue(id);
        });
      } finally {
        if (_pendingOpenedAudio?.id == id) _pendingOpenedAudio = null;
      }
    }
    final queue = openedQueue;
    if (queue == null) return null;
    bool ownsPlayback() =>
        !isClosed &&
        _sessionOwner == this &&
        _playlistGeneration == queue.generation &&
        state.currentQueueId == queue.id;
    if (!ownsPlayback()) return null;
    return () {
      if (ownsPlayback()) hide();
    };
  }

  String _newLocalOccurrence(String trackId, bool Function(String) isUsed) {
    String id;
    do {
      id = '$trackId#${_nextLocalOccurrence++}';
    } while (isUsed(id));
    return id;
  }

  bool get isLocalMusicSession =>
      !state.isHidden &&
      !state.isClosing &&
      state.offlineVideos.any((entry) => isLocalMusicPlaybackId(entry.videoId));

  bool get isOtherPlaybackSession =>
      activePodcast != null ||
      (!state.isHidden &&
          !state.isClosing &&
          !isLocalMusicSession &&
          (state.hasVideo ||
              state.videos.isNotEmpty ||
              state.offlineVideos.isNotEmpty ||
              state.mediaEvent.state == MediaState.loading));

  Future<void> enqueueLocalMusic(LocalMusicTrack requested,
      {required bool playNext}) async {
    if (isLocalMusicSession) {
      await enqueueLocalMusicCopies([requested], next: playNext);
      return;
    }
    if (isClosed ||
        _isDisposing ||
        _switchingProfile ||
        state.isClosing ||
        _profileDatabase.profileId != db.profileId ||
        isOtherPlaybackSession) {
      return;
    }
    final track = _localTrackForNewQueue(requested.playbackId);
    if (track != null) await playLocalMusic([track]);
  }

  /// Adds occurrences to the current device queue in the caller's display order.
  Future<bool> enqueueLocalMusicCopies(List<LocalMusicTrack> tracks,
      {required bool next}) async {
    if (!_canEnqueueMusicSelection(tracks) ||
        activePodcast != null ||
        !isLocalMusicSession ||
        !LocalMusicLibrary.instance
            .acceptsSessionSelection(_queuedDeviceSelectionId)) {
      return false;
    }
    final entries = state.offlineVideos;
    final profileId = _profileDatabase.profileId;
    final index = entries.indexWhere((entry) =>
        playbackQueueId(entry) == state.currentQueueId &&
        entry.profileId == profileId);
    if (index < 0) return false;
    final resolved = <LocalMusicTrack>[];
    for (final requested in tracks) {
      final track = _localTrackForNewQueue(requested.playbackId);
      if (track == null) return false;
      resolved.add(track);
    }
    final used = entries.map(playbackQueueId).toSet();
    final additions = <DownloadedVideo>[];
    for (final track in resolved) {
      final id = _newLocalOccurrence(track.playbackId, used.contains);
      used.add(id);
      additions
          .add(localMusicPlaybackEntry(track, profileId, occurrenceId: id));
    }
    final ids = additions.map(playbackQueueId);
    final updated = List<DownloadedVideo>.of(entries)
      ..insertAll(next ? index + 1 : entries.length, additions);
    _musicShuffleAnchors.addAll(ids);
    emit(state.copyWith(
        offlineVideos: updated,
        playQueue: ListQueue.of(next
            ? [...ids, ...state.playQueue]
            : [...state.playQueue, ...ids])));
    await _saveSession(state);
    return true;
  }

  /// Paired immediately with playVideo by an explicit watch command. A
  /// preview, restore or automatic advance supplies no marker.
  void noteWatchSelection(String videoId) {
    _selectedWatchVideoId = videoId;
  }

  /// Resolve the details route's selection once. A route that leaves before
  /// the decoder command, or a preparation that never settles, loses admission.
  Future<bool> playWatchFromDetails(List<Video> videos,
      {Duration? startAt,
      required bool selectedByUser,
      required bool Function() isCurrent,
      WatchDetailsLoader? loadDetails}) async {
    if (videos.isEmpty || isClosed || !isCurrent()) return false;
    final result = Completer<bool>();
    VoidCallback? abort;
    void reject() {
      if (result.isCompleted) return;
      abort?.call();
      result.complete(false);
    }

    final deadline = Timer(const Duration(seconds: 4), () {
      reject();
    });
    if (selectedByUser) noteWatchSelection(videos.first.videoId);
    unawaited(_playVideoSelection(videos,
        audio: false,
        startAt: startAt,
        fromMusic: false,
        deferQueue: true,
        watchHandoff: (
          isCurrent: () => !result.isCompleted && isCurrent(),
          onPreparing: (callback) => abort = callback,
          onCommitted: () {
            if (!result.isCompleted) result.complete(true);
          },
          loadDetails: loadDetails,
        )).then<void>((_) {
      reject();
    }, onError: (Object error, StackTrace stack) {
      log.warning('Watch startup failed (${error.runtimeType})', null, stack);
      reject();
    }));
    return result.future.whenComplete(deadline.cancel);
  }

  Future<void> playCachedMusicSongs(List<CachedMusicSong> songs,
      {required int startIndex,
      required Server server,
      required String queueTitle,
      required bool Function() isCurrent}) async {
    final owner = cachedMusicOwner(server);
    if (owner == null || startIndex < 0 || startIndex >= songs.length) return;
    bool active() =>
        !isClosed &&
        !_isDisposing &&
        !_switchingProfile &&
        !state.isClosing &&
        _profileDatabase.profileId == server.profileId &&
        db.profileId == server.profileId &&
        isCurrent();
    if (!active()) return;
    _invalidatePreviousMusicQueue();
    final saved = db.getAccount(server.accountId);
    if (!active() || saved == null || cachedMusicOwner(saved) != owner) return;
    await _playVideos(
      songs.map((song) => song.playbackEntry(owner, server: saved)).toList(),
      startIndex: startIndex,
      fromMusic: true,
      audio: true,
      retainQueueOrder: true,
      canCommit: active,
      bindQueue: () => _bindOfflineQueue(queueTitle: queueTitle),
    );
  }

  Future<void> playVideo(List<Video> v,
          {bool? audio,
          Duration? startAt,
          bool? playing,
          int? startIndex,
          String? queueTitle,
          PlaylistReference? recommendationSource,
          bool fromMusic = false,
          bool songTap = false,
          bool collectionDetail = false}) =>
      _playVideoSelection(v,
          audio: audio,
          startAt: startAt,
          playing: playing,
          startIndex: startIndex,
          queueTitle: queueTitle,
          recommendationSource: recommendationSource,
          fromMusic: fromMusic,
          songTap: songTap,
          collectionDetail: collectionDetail);

  /// Search and discovery select one recording even when a library tap would
  /// expand its matching device file into an album or the entire library.
  Future<void> playMusicResultSong(Video song,
          {Duration? startAt,
          String? queueTitle,
          MusicCardOrigin? cardOrigin,
          bool Function()? isCurrent}) =>
      _playVideoSelection([song],
          fromMusic: true,
          audio: true,
          startIndex: 0,
          startAt: startAt,
          queueTitle: queueTitle,
          cardOrigin: cardOrigin,
          songTap: true,
          tapScope: MusicSongTapQueueScope.songOnly,
          isCurrent: isCurrent);

  Future<void> playAndroidAutoMusic(List<Video> entries, int index,
          String? title, bool Function() current) =>
      _playVideoSelection(entries,
          audio: true,
          startIndex: index,
          queueTitle: title,
          fromMusic: true,
          isCurrent: current);

  /// Starts a Music queue from a card, binding the origin when the queue is
  /// admitted. Transport from that card then operates on the live queue.
  Future<void> playMusicFromCard(List<Video> videos,
          {required MusicCardOrigin origin,
          Duration? startAt,
          int? startIndex,
          String? queueTitle,
          PlaylistReference? recommendationSource,
          bool songTap = false,
          bool collectionDetail = false}) =>
      _playVideoSelection(videos,
          audio: true,
          startAt: startAt,
          startIndex: startIndex,
          queueTitle: queueTitle,
          fromMusic: true,
          recommendationSource: recommendationSource,
          songTap: songTap,
          collectionDetail: collectionDetail,
          cardOrigin: origin);

  Future<void> _playVideoSelection(List<Video> v,
      {bool? audio,
      Duration? startAt,
      bool? playing,
      int? startIndex,
      String? queueTitle,
      required bool fromMusic,
      PlaylistReference? recommendationSource,
      bool songTap = false,
      MusicSongTapQueueScope? tapScope,
      bool collectionDetail = false,
      MusicCardOrigin? cardOrigin,
      bool deferQueue = false,
      Video? resolvedSelection,
      bool Function()? isCurrent,
      _WatchHandoff? watchHandoff}) async {
    if (isCurrent?.call() == false) return;
    _invalidatePreviousMusicQueue();
    final selected = _selectedWatchVideoId;
    _selectedWatchVideoId = null;
    if (isClosed || _switchingProfile || v.isEmpty) return;
    final library = LocalMusicLibrary.instance;
    final selection = library.selectionId;
    bool playable(Video entry) =>
        !entry.filtered &&
        (!isLocalMusicPlaybackId(entry.videoId) ||
            (fromMusic &&
                audio != false &&
                library.playlistTrackById(entry.videoId,
                        excludeExplicit: true) !=
                    null));
    if (startIndex != null) {
      RangeError.checkValidIndex(startIndex, v, 'startIndex');
      if (!playable(v[startIndex])) return;
    }
    final videos = v.where(playable).toList();
    if (videos.isEmpty) return;
    final index =
        startIndex == null ? 0 : v.take(startIndex).where(playable).length;
    final selectedVideo = videos[index];
    final route =
        selectedVideo.playbackConnection ?? selectedVideo.backendPlayback;
    if (route != null &&
        route.activityRoute?.isPlaybackChoice != true &&
        publicWatchPrimaryChanged(selectedVideo, route)) {
      videos[index] = _withoutPlaybackSource(selectedVideo);
    }
    final deviceEntries =
        videos.where((v) => isLocalMusicPlaybackId(v.videoId));
    // TODO: find how to do this with auto router
    log.fine('Playing ${videos.length} videos');

    await _playVideos(videos,
        fromMusic: fromMusic,
        songTap: songTap,
        deferQueue: deferQueue,
        skipUnavailableOnStart: videos.length > 1 && startIndex == null,
        tapScope: tapScope,
        collectionDetail: collectionDetail,
        recommendationSource: recommendationSource,
        startAt: startAt,
        playing: playing,
        startIndex: index,
        resolvedSelection: resolvedSelection,
        watchHandoff: watchHandoff,
        canCommit: () =>
            isCurrent?.call() != false &&
            watchHandoff?.isCurrent() != false &&
            (deviceEntries.isEmpty ||
                (library.acceptsSessionSelection(selection) &&
                    deviceEntries.every(playable))),
        selectedByUser: selected == videos[index].videoId,
        audio: audio ?? (videos[index].musicMetadata != null),
        bindQueue: () {
          _sessionTransitionPending = true;
          _queuedDeviceSelectionId = deviceEntries.isEmpty ? null : selection;
          _bindPlaylist(null, [],
              queueTitle: fromMusic ? queueTitle : null,
              cardOrigin: cardOrigin);
          _requestedPlaying = playing;
        });
  }

  /// Starts a queue with no single collection's playback reference.
  /// An explicit [startIndex] selects an input occurrence before filtering
  /// and plays the collection in order.
  /// Each optional [recommendationSources] item identifies the playlist of the
  /// input row at the same index, including separate copies of a song.
  Future<void> playMusicCollectionQueue(List<Video> tracks,
      {required String queueTitle,
      int? startIndex,
      bool shuffle = false,
      bool songTap = false,
      bool collectionDetail = false,
      bool Function()? isCurrent,
      List<PlaylistReference?>? recommendationSources}) async {
    bool current() =>
        !isClosed &&
        !_isDisposing &&
        !_switchingProfile &&
        _profileDatabase.profileId == db.profileId &&
        isCurrent?.call() != false;
    if (!current() ||
        recommendationSources != null &&
            recommendationSources.length != tracks.length) {
      return;
    }
    _invalidatePreviousMusicQueue();
    final library = LocalMusicLibrary.instance;
    final selection = library.selectionId;
    bool authorized(Video video) =>
        !library.isPlaylistTrackHiddenByAdvisory(video.videoId) &&
        (!isLocalMusicPlaybackId(video.videoId) ||
            library.playlistTrackById(video.videoId, excludeExplicit: true) !=
                null);
    bool isPlayable(Video video) =>
        !video.filtered &&
        !video.filterHide &&
        video.isUpcoming != true &&
        authorized(video);
    if (startIndex != null) {
      RangeError.checkValidIndex(startIndex, tracks, 'startIndex');
      if (!isPlayable(tracks[startIndex])) return;
    }
    final playableRows = [
      for (final (index, video) in tracks.indexed)
        if (isPlayable(video))
          (
            _normalizeExplicitDownloadQueueId(video),
            recommendationSources?[index]
          ),
    ];
    final admittedIndex = startIndex == null
        ? 0
        : tracks.take(startIndex).where(isPlayable).length;
    final playable = [for (final (video, _) in playableRows) video];
    final deviceEntries =
        playable.where((video) => isLocalMusicPlaybackId(video.videoId));
    await _playVideos(playable,
        fromMusic: true,
        songTap: songTap,
        skipUnavailableOnStart: true,
        collectionDetail: collectionDetail,
        startAt: Duration.zero,
        startIndex: admittedIndex,
        audio: true,
        shuffleOnce: shuffle && startIndex == null,
        retainQueueOrder: true,
        recommendationSources: recommendationSources == null
            ? null
            : [for (final (_, source) in playableRows) source],
        canCommit: () =>
            current() &&
            playable.every(authorized) &&
            (deviceEntries.isEmpty ||
                library.acceptsSessionSelection(selection)),
        bindQueue: () {
          _selectedWatchVideoId = null;
          _sessionTransitionPending = true;
          _queuedDeviceSelectionId = deviceEntries.isEmpty ? null : selection;
          _bindPlaylist(null, [], queueTitle: queueTitle);
          _requestedPlaying = null;
        });
  }

  bool isCurrentMusicSongRadioSeed(Video seed) {
    final mounted = state.currentlyPlaying;
    return state.isAudio &&
        mounted != null &&
        mounted.videoId == seed.videoId &&
        playbackQueueId(mounted) == playbackQueueId(seed);
  }

  bool canKeepMountedMusicSongRadioSeed(Video seed) {
    if (activePodcast != null || !isCurrentMusicSongRadioSeed(seed)) {
      return false;
    }
    final account = settings.appCubit.state.server;
    final selected =
        WatchVideoSelection.fromVideo(seed, originatingAccount: account);
    final mounted = WatchVideoSelection.fromVideo(state.currentlyPlaying!,
        originatingAccount: account);
    return selected.source == mounted.source &&
        selected.publicContent == mounted.publicContent &&
        switch (playbackStatus) {
          MediaState.ready ||
          MediaState.playing ||
          MediaState.pause ||
          MediaState.buffering =>
            true,
          _ => false,
        };
  }

  /// Starts the seed independently of the catalog request for its successors.
  Future<void> playMusicSongRadio(Video seed,
      {required String queueTitle,
      bool Function()? isCurrent,
      MusicCatalogService? catalog}) async {
    final scope = _playbackSessionScope;
    bool current() =>
        scope != null &&
        scope == _playbackSessionScope &&
        isCurrent?.call() != false;
    if (!current() || !canUseOnlineMusicSong(seed)) return;
    if (canKeepMountedMusicSongRadioSeed(seed)) {
      await startCurrentMusicSongRadio(seed,
          queueTitle: queueTitle, isCurrent: current, catalog: catalog);
      return;
    }
    _invalidatePreviousMusicQueue();
    await _playVideos([seed],
        fromMusic: true,
        selectedByUser: true,
        audio: true,
        retainQueueOrder: true,
        startAt: Duration.zero,
        canCommit: current, bindQueue: () {
      _selectedWatchVideoId = null;
      _sessionTransitionPending = true;
      _requestedPlaying = null;
      _queuedDeviceSelectionId = null;
      _bindPlaylist(null, [], queueTitle: queueTitle);
      _rollingMusicQueue = _MusicSongRadio(this, seed, scope!, catalog);
    });
  }

  /// Keeps the mounted occurrence, decoder and transport intent intact.
  Future<MusicSongRadioResult> startCurrentMusicSongRadio(
    Video seed, {
    required String queueTitle,
    bool Function()? isCurrent,
    MusicCatalogService? catalog,
  }) async {
    final session = _playbackSessionScope;
    final mounted = state.currentlyPlaying;
    if (session == null ||
        mounted == null ||
        !canKeepMountedMusicSongRadioSeed(seed) ||
        !canUseOnlineMusicSong(seed) ||
        !canUseOnlineMusicSong(mounted) ||
        !_canRebindMountedMusicQueue ||
        isCurrent?.call() == false) {
      return MusicSongRadioResult.superseded;
    }
    final radio = _MusicSongRadio(this, seed, session, catalog);
    _rebindMountedMusicQueue(
        mounted, queueTitle, () => _rollingMusicQueue = radio);
    radio.observe(state);
    return MusicSongRadioResult.started;
  }

  bool get _canRebindMountedMusicQueue =>
      (_sessionOwner == null || _sessionOwner == this) &&
      activePodcast == null &&
      !_sessionTransitionPending &&
      !_backendSwitchPending &&
      !_preparingSelectedSong &&
      !_manualSelectionPending &&
      !_hasPendingMusicHandoff &&
      hasOpeningMusicCrossfade?.call() != true &&
      !state.isHidden &&
      !state.isClosing;

  void _rebindMountedMusicQueue(
      Video mounted, String queueTitle, VoidCallback installSource) {
    final queued = _queueEntry(playbackQueueId(mounted));
    final entry = queued is Video ? queued : mounted;
    if (_activeNamedMusicQueueId != null) {
      unawaited(_saveSession(state));
      _setActiveNamedMusicQueue(null);
    }
    _queuedDeviceSelectionId = null;
    _bindPlaylist(null, [], queueTitle: queueTitle, retainSleepFade: true);
    installSource();
    _musicHistoryEntries
      ..clear()
      ..add(playbackQueueId(entry));
    _musicHistoryPlaylist = false;
    _musicRecommendationSources.clear();
    emit(state.copyWith(
      videos: [entry],
      offlineVideos: [],
      playedVideos: [],
      playQueue: ListQueue(),
      musicQueueShuffled: false,
    ));
  }

  /// Start the selected song, then fill its queue from related recordings.
  /// Returns null for a superseded selection and false if it could not start.
  Future<bool?> playMusicMix(Video seed,
      {required String queueTitle,
      bool keepMountedSeed = false,
      MusicCatalogService? catalog,
      required Future<List<MusicTrack>> Function(bool Function() isCurrent)
          loadCandidates,
      required bool Function() isCurrent}) async {
    if (seed.musicMetadata == null ||
        seed.filtered ||
        seed.filterHide ||
        seed.downloadPlaybackOnly ||
        seed.explicitMusicDownload != null ||
        isLocalMusicPlaybackId(seed.videoId)) {
      return false;
    }
    final scope = _playbackSessionScope;
    if (scope == null || !isCurrent()) return false;
    _invalidatePreviousMusicQueue();
    final request = Object();
    _musicMixRequest = request;
    final occurrence = playbackOccurrenceRevision;
    final queue = playlistGeneration;
    final catalogService = service;
    final serviceRevision = catalogService.sessionRevision;
    final proxyRevision = NetworkProxy.instance.revision;
    final routeRevision = InstanceActivityPreferences.revision.value;
    bool sameScope() =>
        _playbackSessionScope == scope &&
        identical(service, catalogService) &&
        catalogService.sessionRevision == serviceRevision &&
        NetworkProxy.instance.revision == proxyRevision &&
        InstanceActivityPreferences.revision.value == routeRevision;
    bool selecting() =>
        identical(_musicMixRequest, request) &&
        sameScope() &&
        playlistGeneration == queue &&
        playbackOccurrenceRevision == occurrence &&
        isCurrent();
    final source = _RollingMusicMix(this, scope,
        anchor: seed,
        musicMix: MusicMix(seed, const []),
        initialTracks: const [],
        catalog: catalog,
        loadInitial: loadCandidates);

    var started = false;
    try {
      void installMix() {
        _rollingMusicQueue = source;
      }

      if (keepMountedSeed && isCurrentMusicSongRadioSeed(seed)) {
        if (!canKeepMountedMusicSongRadioSeed(seed) ||
            !_canRebindMountedMusicQueue) {
          return false;
        }
        _rebindMountedMusicQueue(
            state.currentlyPlaying!, queueTitle, installMix);
        source.observe(state);
        return true;
      }
      await _playVideos([seed.copyWith(queueEntryId: null)],
          audio: true,
          fromMusic: true,
          selectedByUser: true,
          retainQueueOrder: true,
          canCommit: selecting, bindQueue: () {
        _sessionTransitionPending = true;
        _bindPlaylist(null, [], queueTitle: queueTitle);
        installMix();
        _requestedPlaying = true;
      }, onPlaybackCommitted: () {
        started = true;
        source.observe(state);
      });
      if (started) return true;
      final unavailable = source.attached || selecting();
      _discardUnstartedMusicMix(source);
      return unavailable ? false : null;
    } catch (_) {
      if (started) return true;
      _discardUnstartedMusicMix(source);
      rethrow;
    } finally {
      if (identical(_musicMixRequest, request)) _musicMixRequest = null;
    }
  }

  void _discardUnstartedMusicMix(_RollingMusicMix source) {
    if (!source.attached) return;
    source.dispose();
    _rollingMusicQueue = null;
    if (!isClosed && !_isDisposing) _onQueuePageChanged(complete: true);
  }

  Future<bool?> playArtistMusicMix(List<MusicArtist> artists,
      {required String queueTitle,
      MusicCatalogService? catalog,
      required Future<List<MusicTrack>> Function(bool Function() isCurrent)
          loadCandidates,
      required bool Function() isCurrent}) async {
    final seeds = <String>{};
    for (final artist in artists) {
      final id = normalizeChannelId(artist.id);
      if (id != null) seeds.add(id);
      if (seeds.length == MusicCatalogService.artistMixSeedLimit) break;
    }
    if (seeds.isEmpty) return false;
    final scope = _playbackSessionScope;
    if (scope == null || !isCurrent()) {
      return false;
    }
    _invalidatePreviousMusicQueue();
    final request = Object();
    _musicMixRequest = request;
    final selection = _musicSelectionRequestRevision;
    final occurrence = playbackOccurrenceRevision;
    final queue = playlistGeneration;
    final recommendations = _recommendations;
    final generation = recommendations.generation(RecommendationDomain.music);
    final playbackService = service;
    final serviceRevision = playbackService.sessionRevision;
    final proxyRevision = NetworkProxy.instance.revision;
    final routeRevision = InstanceActivityPreferences.revision.value;
    bool current() =>
        identical(_musicMixRequest, request) &&
        scope == _playbackSessionScope &&
        identical(service, playbackService) &&
        playbackService.sessionRevision == serviceRevision &&
        NetworkProxy.instance.revision == proxyRevision &&
        InstanceActivityPreferences.revision.value == routeRevision &&
        recommendations.generation(RecommendationDomain.music) == generation &&
        playbackOccurrenceRevision == occurrence &&
        playlistGeneration == queue &&
        isCurrent();
    bool loading() => current() && selection == _musicSelectionRequestRevision;

    try {
      List<MusicTrack> candidates;
      try {
        candidates = await loadCandidates(loading);
      } catch (_) {
        if (!loading()) return null;
        rethrow;
      }
      if (!loading()) return null;
      final mix = MusicMix.fromArtists(seeds, candidates);
      final admitted = recommendations.eligibleMusic(mix.candidates
          .where((track) => _RollingMusicQueue.canAdmit(track.toVideo(), db)));
      final playability = MusicRecommendationPlayability.forProfile(
          db, _profileDatabase.profileId);
      final eligible = (await _verifyMusicQueueCandidates(playability, admitted,
              toVideo: (track) => track.toVideo(), isCurrent: loading))
          .toList();
      if (!loading()) return null;
      final anchorIndex = eligible.indexWhere(mix.isSeedTrack);
      if (anchorIndex < 0) return false;
      final anchor = eligible.removeAt(anchorIndex);
      final upcoming =
          eligible.take(_RollingMusicQueue.upcomingTarget).toList();
      final initialTracks = [anchor, ...upcoming];
      final anchorVideo = anchor.toVideo();
      final source = _RollingMusicMix(this, scope,
          anchor: anchorVideo,
          musicMix: mix,
          initialTracks: upcoming,
          catalog: catalog);
      var started = false;
      await _playVideos(
          [anchorVideo, ...upcoming.map((track) => track.toVideo())],
          audio: true,
          fromMusic: true,
          selectedByUser: true,
          retainQueueOrder: true,
          canCommit: () =>
              current() &&
              initialTracks.every((track) =>
                  playability.isKnownPlayable(track.toVideo()) &&
                  _RollingMusicQueue.canAdmit(track.toVideo(), db)) &&
              recommendations.eligibleMusic(initialTracks).length ==
                  initialTracks.length,
          bindQueue: () {
            _sessionTransitionPending = true;
            _bindPlaylist(null, [], queueTitle: queueTitle);
            _rollingMusicQueue = source;
            _musicMixGenerated.addAll(upcoming.map((track) => track.videoId));
            _requestedPlaying = true;
            started = true;
          },
          onPlaybackCommitted: () => source.observe(state));
      if (started) return true;
      return current() ? false : null;
    } finally {
      if (identical(_musicMixRequest, request)) _musicMixRequest = null;
    }
  }

  /// Start the selected occurrence and its surrounding queue as one operation.
  /// The index refers to the supplied playlist before filtered entries are
  /// removed, so filtering cannot silently select a different video.
  /// A one-shot shuffle starts at the first shuffled occurrence and retains
  /// source order for playlist progress.
  Future<void> playPlaylist(List<Video> entries,
          {required PlaylistReference reference,
          bool fromMusic = false,
          bool songTap = false,
          bool collectionDetail = false,
          int startIndex = 0,
          Duration? startAt,
          bool? audio,
          bool? playing,
          bool shuffleOnce = false,
          bool skipUnavailableOnStart = true,
          PlaylistLoadSession? playlistLoader,
          MusicMixContinuation? continueMix}) =>
      _playPlaylist(entries,
          reference: reference,
          fromMusic: fromMusic,
          songTap: songTap,
          collectionDetail: collectionDetail,
          startIndex: startIndex,
          startAt: startAt,
          audio: audio,
          playing: playing,
          shuffleOnce: shuffleOnce,
          skipUnavailableOnStart: skipUnavailableOnStart,
          playlistLoader: playlistLoader,
          continueMix: continueMix);

  Future<void> _playPlaylist(List<Video> entries,
      {required PlaylistReference reference,
      required bool fromMusic,
      bool songTap = false,
      bool collectionDetail = false,
      required int startIndex,
      Duration? startAt,
      bool? audio,
      bool? playing,
      bool shuffleOnce = false,
      bool skipUnavailableOnStart = true,
      Video? resolvedSelection,
      bool Function()? isCurrent,
      PlaylistLoadSession? playlistLoader,
      MusicMixContinuation? continueMix}) async {
    if (isClosed || _switchingProfile || isCurrent?.call() == false) return;
    _invalidatePreviousMusicQueue();
    if (reference.profileId != _profileDatabase.profileId) {
      throw StateError('This playlist belongs to another profile.');
    }
    final restricted = playlistLoader?.isSourceRestricted == true;
    final scoped =
        restricted ? entries.map(playlistLoader!.watchEntry) : entries;
    final assigned = assignPlaylistEntryIds(
        audio == true ? scoped.map(_playlistAudioEntry) : scoped);
    bool visible(Video video) =>
        !video.filtered && !video.filterHide && video.isUpcoming != true;
    if (!shuffleOnce) {
      RangeError.checkValidIndex(startIndex, entries, 'startIndex');
    }
    final selected = shuffleOnce
        ? assigned.where(visible).firstOrNull
        : assigned[startIndex];
    if (selected == null) return;
    final audioMode = audio ?? (selected.musicMetadata != null);
    final library = LocalMusicLibrary.instance;
    final selection = library.selectionId;
    bool playable(Video video) =>
        visible(video) &&
        (!isLocalMusicPlaybackId(video.videoId) ||
            (audioMode &&
                reference.kind == PlaylistSourceKind.local &&
                library.playlistTrackById(video.videoId,
                        excludeExplicit: true) !=
                    null));
    final versions = MusicPlaylistVersions(_profileDatabase);
    final videos = [
      for (final video in assigned.where(playable))
        if (audioMode && video.musicMetadata != null)
          versions.forPlayback(reference, video)
        else
          video,
    ];
    final index = shuffleOnce
        ? 0
        : videos.indexWhere(
            (video) => playbackQueueId(video) == playbackQueueId(selected));
    if (index < 0) {
      throw StateError('This playlist entry is not available for playback.');
    }
    if (videos.isEmpty) return;
    if (resolvedSelection != null &&
        (resolvedSelection.videoId != videos[index].videoId ||
            playbackQueueId(resolvedSelection) !=
                playbackQueueId(videos[index]))) {
      return;
    }
    final deviceEntries =
        videos.where((video) => isLocalMusicPlaybackId(video.videoId));
    final tapScope = _songTapQueueScope(songTap, collectionDetail);
    final loader =
        tapScope == MusicSongTapQueueScope.songOnly ? null : playlistLoader;
    _DynamicMusicMix? dynamicMix;
    int? boundGeneration;
    loader?.retain();
    try {
      await _playVideos(videos,
          fromMusic: fromMusic,
          songTap: songTap,
          skipUnavailableOnStart: skipUnavailableOnStart,
          collectionDetail: collectionDetail,
          recommendationSource: reference,
          startAt: startAt,
          playing: playing,
          startIndex: index,
          shuffleOnce: shuffleOnce,
          deferQueue: resolvedSelection != null,
          resolvedSelection: resolvedSelection,
          canCommit: () =>
              isCurrent?.call() != false &&
              (playlistLoader?.isSourceRestricted == true) == restricted &&
              (deviceEntries.isEmpty ||
                  (library.acceptsSessionSelection(selection) &&
                      deviceEntries.every(playable))),
          audio: audioMode,
          bindQueue: () {
            _sessionTransitionPending = true;
            _requestedPlaying = playing;
            _queuedDeviceSelectionId = deviceEntries.isEmpty ? null : selection;
            _bindPlaylist(
                reference,
                audioMode
                    ? assigned
                    : assigned
                        .where((v) => !isLocalMusicPlaybackId(v.videoId))
                        .toList(),
                loader: loader);
            boundGeneration = _playlistGeneration;
            final scope = _playbackSessionScope;
            if (continueMix != null &&
                scope != null &&
                fromMusic &&
                audioMode &&
                loader == null &&
                reference.kind != PlaylistSourceKind.local &&
                reference.playlistId.startsWith('RD') &&
                tapScope == MusicSongTapQueueScope.collection) {
              _rollingMusicQueue = dynamicMix = _DynamicMusicMix(this, scope,
                  reference: reference,
                  generation: _playlistGeneration,
                  continueMix: continueMix,
                  initialEntries: assigned,
                  initialQueue: videos);
            }
          },
          onPlaybackCommitted: () {
            if (dynamicMix?.attached == true) dynamicMix!.observe(state);
          });
      final generation = boundGeneration;
      if (generation != null &&
          loader != null &&
          identical(_playlistLoader, loader)) {
        appendPlaylistVideos(loader.playlist.videos,
            reference: reference, generation: generation);
      }
    } finally {
      loader?.release();
    }
  }

  Future<void> switchToOfflineVideo(DownloadedVideo video) async {
    if (video.profileId != _profileDatabase.profileId) return;
    cancelPendingMusicSelection();
    _invalidatePreviousMusicQueue();
    await _switchToVideo(video);
  }

  Future<void> switchToVideo(Video video, {Duration? startAt}) async {
    cancelPendingMusicSelection();
    _invalidatePreviousMusicQueue();
    await _switchToVideo(video, startAt: startAt);
  }

  bool _watchOriginIsCurrent(Server origin, BackendPlayback? request) {
    final owner = db;
    if (origin.profileId != owner.profileId ||
        NetworkProxy.instance.isChanging) {
      return false;
    }
    final saved = owner.getAccount(origin.accountId);
    if (saved == null ||
        saved.gatewayEnabled != origin.gatewayEnabled ||
        !BackendPlayback(origin).matches(saved)) return false;
    if (request == null) return saved.inUse;
    return request.preferredServer.accountId == origin.accountId &&
        request.preferredServer.url == origin.url &&
        request.isAdmitted(owner);
  }

  Future<void> tryWatchRecordingBackup(RecordingPlaybackFailure expected) {
    final backup = expected.watchBackup;
    final video = state.currentlyPlaying;
    if (backup == null ||
        video == null ||
        (_currentVideoRetry != null &&
            _currentVideoRetryGeneration == _videoSwitchGeneration) ||
        !identical(recordingPlaybackFailure, expected) ||
        !isKnownPublicRecording(video) ||
        _playlistKeepsPlaybackOnOrigin(playbackQueueId(video)) ||
        !_currentPlaybackSource(video) ||
        !_watchOriginIsCurrent(backup.primary, expected.watchRequest)) {
      return Future.value();
    }
    final generation = _videoSwitchGeneration;
    final audio = state.isAudio;
    final intent = _transportIntentRevision;
    final instanceRevision = _instanceSelectionRevision;
    bool sameOccurrence() =>
        generation == _videoSwitchGeneration &&
        instanceRevision == _instanceSelectionRevision &&
        audio == state.isAudio &&
        _currentPlaybackSource(video);
    bool current() =>
        sameOccurrence() &&
        !_playlistKeepsPlaybackOnOrigin(playbackQueueId(video)) &&
        _watchOriginIsCurrent(backup.primary, expected.watchRequest);
    void reportFailure(Object? error, Server? instance) {
      if (!sameOccurrence()) return;
      setEvent(MediaEvent(
          state: MediaState.error,
          value: RecordingPlaybackFailure(
              error: error,
              instance: instance,
              stage: RecordingFailureStage.metadata)));
    }

    Future<void> open() async {
      try {
        final original = expected.watchRequest == null
            ? video
            : video.copyWith(playbackConnection: expected.watchRequest);
        final fallback = await service.fetchRecordingOnSavedBackup(original,
            primary: backup.primary, target: backup.target, isCurrent: current);
        final route = fallback?.playbackConnection;
        final selected = db.getAccount(backup.primary.accountId);
        if (!current() ||
            fallback == null ||
            route == null ||
            !route.isInstanceFallback ||
            selected == null ||
            !route.matchesPlaybackConnection(db, selected)) {
          reportFailure(expected.error, expected.instance);
          return;
        }
        route.allowInitialPlaybackHandoff();
        await _switchToVideo(fallback,
            startAt: state.position,
            audio: audio,
            playing: !playbackInterrupted &&
                (intent == _transportIntentRevision || requestedPlaying),
            retainOnFailure: true,
            watchOrigin: backup.primary,
            watchRequest: expected.watchRequest);
      } catch (error) {
        reportFailure(error, backup.target);
      }
    }

    // Retire the displayed grant synchronously before contacting the backup.
    setEvent(const MediaEvent(
        state: MediaState.loading, type: MediaEventType.metadataRetry));
    return _trackCurrentVideoRetry(open());
  }

  bool get _canRefetchCurrentOccurrence =>
      !isClosed &&
      !_isDisposing &&
      !_switchingProfile &&
      !state.isClosing &&
      !state.isHidden &&
      !_backendSwitchPending &&
      !_manualSelectionPending;

  bool get canReloadCurrentVideo {
    final video = state.currentlyPlaying;
    return _canRefetchCurrentOccurrence &&
        video != null &&
        video.explicitMusicDownload == null &&
        !isLocalMusicPlaybackId(video.videoId) &&
        CachedMusicPlayback.of(video) == null;
  }

  bool? get preferServerForCurrentMusic {
    final video = state.currentlyPlaying;
    if (video == null ||
        !state.isAudio ||
        video.musicMetadata == null ||
        video.explicitMusicDownload != null ||
        isLocalMusicPlaybackId(video.videoId) ||
        video.playbackSourceId is MusicAlternateUpload ||
        CachedMusicPlayback.of(video) != null) {
      return null;
    }
    if (video.downloadPlaybackOnly &&
        (isAutomaticMusicFile(video) || admittedMusicDownload(video) != null)) {
      return false;
    }
    return musicPrefersServer(_profileDatabase, video) ? true : null;
  }

  bool _changingMusicSource = false;

  Future<bool> setPreferServerForCurrentMusic(bool preferServer) async {
    final original = state.currentlyPlaying;
    if (_changingMusicSource ||
        !canReloadCurrentVideo ||
        original == null ||
        preferServerForCurrentMusic != !preferServer) {
      return false;
    }
    final generation = playbackInstanceChoiceGeneration;
    final database = _profileDatabase;
    bool current() =>
        canReloadCurrentVideo &&
        identical(database, _profileDatabase) &&
        identical(state.currentlyPlaying, original) &&
        generation == playbackInstanceChoiceGeneration;
    final entry = _withoutPlaybackSource(original);
    final budget = MusicStartupBudget();
    var saved = false;
    var committed = false;
    _changingMusicSource = true;
    try {
      final resolved = await budget.run(() => _withMusicStartupBudget(
          entry,
          () => _resolveOriginalPlaybackVideo(entry,
              audio: true,
              active: current,
              preferServer: preferServer,
              retainOnFailure: preferServer,
              preserveWatchDetails: false)));
      if (!current() ||
          resolved == null ||
          resolved.videoId != entry.videoId ||
          resolved.downloadPlaybackOnly == preferServer) {
        return false;
      }
      if (preferServer) {
        final plan = await resolveAudioPlaybackSources(
            video: resolved,
            offlineVideo: null,
            sessionId: 'source-switch:$generation',
            skipDownload: true,
            isCurrent: current);
        if (!current() || plan == null || plan.sources.isEmpty) return false;
      }
      await setMusicPrefersServer(database, entry, preferServer);
      saved = true;
      if (!current()) return false;
      _adjacentMusic.reset(preserveJoined: false);
      await _switchToVideo(entry,
          resolvedVideo: resolved,
          startAt: state.position,
          exactStartAt: true,
          playing: requestedPlaying,
          retainOnFailure: true,
          resolvedSponsors:
              admittedMusicDownload(resolved)?.playbackSponsorSegments,
          onPlaybackCommitted: () => committed = true);
      return committed;
    } catch (error) {
      log.fine('Music source change failed (${error.runtimeType})');
      return false;
    } finally {
      if (!committed) {
        _releaseMusicStartupPriority(budget);
        if (identical(_pendingStartupBudget?.budget, budget)) {
          _pendingStartupBudget = null;
        }
        if (saved) {
          try {
            await setMusicPrefersServer(database, entry, !preferServer);
          } catch (error) {
            log.warning(
                'Could not restore Music preference (${error.runtimeType})');
          }
        }
      }
      _changingMusicSource = false;
    }
  }

  bool _isInstanceChoiceCandidate(Video video) =>
      !isLocalMusicPlaybackId(video.videoId) &&
      video.explicitMusicDownload == null &&
      !video.downloadPlaybackOnly &&
      !video.hasRestrictedDownloadVisibility &&
      video.title != Video.privatePlaceholderTitle &&
      !video.filtered &&
      !video.filterHide &&
      video.isUpcoming != true &&
      video.playbackSourceId is! MusicAlternateUpload &&
      CachedMusicPlayback.of(video) == null;

  bool _canOfferInstanceFor(Video video) =>
      _isInstanceChoiceCandidate(video) &&
      (video.canRoutePublicly ||
          video.watchSource?.isProvisionalPlaylistOrigin == true);

  bool _playlistKeepsPlaybackOnOrigin(String? occurrenceId) =>
      occurrenceId != null &&
      _playlistLoader?.isSourceRestricted == true &&
      _playlistEntries.containsKey(occurrenceId);

  bool get canChangePlaybackInstance =>
      canReloadCurrentVideo &&
      _playbackSessionScope != null &&
      state.offlineCurrentlyPlaying == null &&
      activePodcast == null &&
      !_playlistKeepsPlaybackOnOrigin(state.currentQueueId) &&
      (playbackFailureReason != PlaybackFailureReason.nadekoMediaRefused ||
          state.currentlyPlaying!.canRoutePublicly) &&
      _canOfferInstanceFor(state.currentlyPlaying!);

  /// Any superseding playback, instance, proxy, or profile change expires a
  /// picker. All of these revisions only increase within this player.
  int get playbackInstanceChoiceGeneration =>
      _videoSwitchGeneration +
      _instanceSelectionRevision +
      _musicSelectionRequestRevision +
      NetworkProxy.instance.revision +
      settings.appCubit.state.sessionRevision;

  bool canPlayVideoOnInstance(Video video) =>
      _playbackSessionScope != null &&
      !state.isClosing &&
      _canOfferInstanceFor(video);

  Video? _queuedInstanceEntry(String id) {
    final entry =
        id == state.currentQueueId ? state.currentlyPlaying : _queueEntry(id);
    return entry is Video ? entry : null;
  }

  bool canSelectQueuedPlaybackInstance(String occurrenceId) {
    if (occurrenceId == state.currentQueueId) return canChangePlaybackInstance;
    final entry = _queuedInstanceEntry(occurrenceId);
    return entry != null &&
        _canRefetchCurrentOccurrence &&
        !_sessionTransitionPending &&
        activePodcast == null &&
        !_playlistKeepsPlaybackOnOrigin(occurrenceId) &&
        _canOpenQueueId(occurrenceId) &&
        canPlayVideoOnInstance(entry);
  }

  Future<List<Server>> playbackInstanceChoices() async {
    final video = state.currentlyPlaying;
    if (video == null) return const [];
    return _savedPlaybackInstanceChoices(
        video, () => canChangePlaybackInstance);
  }

  Future<List<Server>> playbackInstanceChoicesForVideo(Video video) =>
      _savedPlaybackInstanceChoices(video, () => canPlayVideoOnInstance(video));

  Future<List<Server>> queuedPlaybackInstanceChoices(String occurrenceId,
      {bool Function()? isCurrent}) async {
    final entry = _queuedInstanceEntry(occurrenceId);
    if (entry == null) return const [];
    return _savedPlaybackInstanceChoices(
        entry,
        () =>
            isCurrent?.call() != false &&
            identical(entry, _queuedInstanceEntry(occurrenceId)) &&
            canSelectQueuedPlaybackInstance(occurrenceId));
  }

  Future<List<Server>> _savedPlaybackInstanceChoices(
      Video video, bool Function() eligible) async {
    final session = _playbackSessionScope;
    final generation = playbackInstanceChoiceGeneration;
    bool current() =>
        session != null &&
        session == _playbackSessionScope &&
        generation == playbackInstanceChoiceGeneration &&
        eligible();
    if (!current()) return const [];
    if (video.watchSource?.isProvisionalPlaylistOrigin == true) {
      final verified = await _verifyPlaylistPlaybackVideo(video, current);
      if (verified?.canRoutePublicly != true) return const [];
    }
    final choices = await _profileDatabase.getServers();
    return current() ? choices : const [];
  }

  /// Start a new queue only after the chosen account supplies its metadata.
  Future<void> playVideoOnInstance(Video video, Server choice,
          {required int expectedGeneration,
          bool audio = false,
          bool Function()? isCurrent}) =>
      _openOnChosenInstance(video, choice,
          expectedGeneration: expectedGeneration,
          audio: audio,
          music: video.musicMetadata != null,
          isCurrent: isCurrent, install: (entry, resolved, admitted) async {
        final music = entry.musicMetadata != null;
        if (!music) noteWatchSelection(entry.videoId);
        await _playVideoSelection([entry],
            audio: audio,
            fromMusic: music,
            deferQueue: true,
            resolvedSelection: resolved,
            isCurrent: admitted);
      });

  /// Open the chosen playlist occurrence while retaining the playlist and its
  /// paging session. A mounted matching playlist keeps its edited queue.
  Future<void> playPlaylistOnInstance(List<Video> entries, Server choice,
      {required PlaylistReference reference,
      required int startIndex,
      required int expectedGeneration,
      PlaylistLoadSession? playlistLoader,
      MusicMixContinuation? continueMix,
      bool? audio,
      Duration? startAt,
      bool Function()? isCurrent}) async {
    if (reference.profileId != _profileDatabase.profileId ||
        playlistLoader?.isSourceRestricted == true ||
        expectedGeneration != playbackInstanceChoiceGeneration ||
        isCurrent?.call() == false) {
      return;
    }
    RangeError.checkValidIndex(startIndex, entries, 'startIndex');
    final playlist = assignPlaylistEntryIds(entries);
    var entry = playlist[startIndex];
    final audioMode = audio ?? (entry.musicMetadata != null);
    if (audioMode) entry = _playlistAudioEntry(entry);
    final music = audioMode && entry.musicMetadata != null;
    final versions = MusicPlaylistVersions(_profileDatabase);
    Video playbackEntry() =>
        music ? versions.forPlayback(reference, entry) : entry;
    final target = playbackEntry();
    bool targetCurrent() {
      if (playlistLoader?.isSourceRestricted == true ||
          isCurrent?.call() == false) {
        return false;
      }
      final live = playbackEntry();
      return live.videoId == target.videoId &&
          live.watchSource == target.watchSource;
    }

    final occurrenceId = playbackQueueId(target);
    final queued = _queuedInstanceEntry(occurrenceId);
    if (_playlistReference == reference &&
        !state.isHidden &&
        state.currentQueueId != null &&
        queued?.videoId == target.videoId) {
      if (!canSelectQueuedPlaybackInstance(occurrenceId)) {
        throw StateError(
            'This recording is not available on another instance.');
      }
      await selectQueuedPlaybackInstance(occurrenceId, choice,
          expectedGeneration: expectedGeneration, isCurrent: targetCurrent);
      return;
    }

    if (!_canOfferInstanceFor(target)) {
      throw StateError('This recording is not available on another instance.');
    }
    await _openOnChosenInstance(target, choice,
        expectedGeneration: expectedGeneration,
        audio: audioMode,
        music: music,
        isCurrent: targetCurrent, install: (_, resolved, admitted) async {
      await _playPlaylist(playlist,
          reference: reference,
          fromMusic: music,
          startIndex: startIndex,
          startAt: startAt,
          audio: audioMode,
          skipUnavailableOnStart: false,
          playlistLoader: playlistLoader,
          continueMix: continueMix,
          resolvedSelection: resolved,
          isCurrent: admitted);
    });
  }

  Future<void> _openOnChosenInstance(Video video, Server choice,
      {required int expectedGeneration,
      required bool audio,
      required bool music,
      bool Function()? isCurrent,
      required Future<void> Function(
              Video entry, Video resolved, bool Function() admitted)
          install}) async {
    final session = _playbackSessionScope;
    if (session == null ||
        expectedGeneration != playbackInstanceChoiceGeneration ||
        !canPlayVideoOnInstance(video) ||
        isCurrent?.call() == false) {
      return;
    }
    final api = service;
    final revision = api.sessionRevision;
    final selection = _browsedInstanceSelection = Object();
    bool current() =>
        identical(_browsedInstanceSelection, selection) &&
        session == _playbackSessionScope &&
        identical(service, api) &&
        revision == api.sessionRevision &&
        !state.isClosing &&
        isCurrent?.call() != false;
    bool loading() =>
        current() && expectedGeneration == playbackInstanceChoiceGeneration;

    var installingQueue = false;
    try {
      final verified = video.watchSource?.isProvisionalPlaylistOrigin == true
          ? await _verifyPlaylistPlaybackVideo(video, loading)
          : video;
      if (verified == null || !loading()) return;
      if (!_canOfferInstanceFor(verified) || !verified.canRoutePublicly) {
        throw StateError(
            'This recording is not available on another instance.');
      }
      final route = ActivityInstanceRoute.forPlaybackChoice(
          db, music ? InstanceActivity.music : InstanceActivity.video, choice);
      final request = _playbackChoiceRequest(route);
      final entry = _withoutPlaybackSource(verified);
      Future<Video?> resolve() => _resolveOriginalPlaybackVideo(entry,
          audio: audio,
          active: loading,
          preserveWatchDetails: false,
          backendRequest: request);
      final resolved = music && audio
          ? await _withMusicStartupBudget(entry, resolve)
          : await resolve();
      if (resolved == null || !loading()) return;
      bool admitted() => current() && request.isAdmitted(db);
      if (!admitted()) {
        throw StateError('The chosen playback connection changed.');
      }
      installingQueue = true;
      await install(entry, resolved, admitted);
    } catch (_) {
      if (installingQueue ? current() : loading()) rethrow;
    } finally {
      if (identical(_browsedInstanceSelection, selection)) {
        _browsedInstanceSelection = null;
      }
    }
  }

  /// Apply a saved instance to this occurrence's playback source.
  Future<void> selectPlaybackInstance(Server choice,
      {required int expectedGeneration}) async {
    final id = state.currentQueueId;
    if (id == null ||
        !canChangePlaybackInstance ||
        expectedGeneration != playbackInstanceChoiceGeneration) {
      throw StateError('The current video or connection changed.');
    }
    await selectQueuedPlaybackInstance(id, choice,
        expectedGeneration: expectedGeneration);
  }

  Future<void> selectQueuedPlaybackInstance(String occurrenceId, Server choice,
      {required int expectedGeneration, bool Function()? isCurrent}) async {
    final entry = _queuedInstanceEntry(occurrenceId);
    if (entry == null ||
        !canSelectQueuedPlaybackInstance(occurrenceId) ||
        expectedGeneration != playbackInstanceChoiceGeneration ||
        isCurrent?.call() == false) {
      return;
    }
    final playlistGeneration = _playlistGeneration;
    final audio = state.isAudio;
    final music = entry.musicMetadata != null &&
        (audio || !_playlistEntries.containsKey(occurrenceId));
    bool rowCurrent() =>
        playlistGeneration == _playlistGeneration &&
        !_playlistKeepsPlaybackOnOrigin(occurrenceId) &&
        identical(entry, _queuedInstanceEntry(occurrenceId)) &&
        state.isAudio == audio &&
        isCurrent?.call() != false;

    if (occurrenceId == state.currentQueueId) {
      final session = _playbackSessionScope;
      final selection = _browsedInstanceSelection = Object();
      bool current() =>
          rowCurrent() &&
          identical(selection, _browsedInstanceSelection) &&
          session != null &&
          session == _playbackSessionScope &&
          expectedGeneration == playbackInstanceChoiceGeneration &&
          canChangePlaybackInstance;
      try {
        final verified = entry.watchSource?.isProvisionalPlaylistOrigin == true
            ? await _verifyPlaylistPlaybackVideo(entry, current)
            : entry;
        if (verified == null || !current()) return;
        if (!verified.canRoutePublicly) {
          throw StateError(
              'This recording is not available on another instance.');
        }
        final route = ActivityInstanceRoute.forPlaybackChoice(db,
            music ? InstanceActivity.music : InstanceActivity.video, choice);
        final operation = _switchToVideo(_withoutPlaybackSource(verified),
            startAt: state.position,
            exactStartAt: true,
            playing:
                state.mediaEvent.state == MediaState.error || requestedPlaying,
            backendRequest: _playbackChoiceRequest(route),
            retainOnFailure: true);
        await _trackCurrentVideoRetry(operation);
      } finally {
        if (identical(_browsedInstanceSelection, selection)) {
          _browsedInstanceSelection = null;
        }
      }
      return;
    }

    await _openOnChosenInstance(entry, choice,
        expectedGeneration: expectedGeneration,
        audio: audio,
        music: music,
        isCurrent: rowCurrent, install: (entry, resolved, admitted) async {
      final timeline = _musicQueueTimeline();
      if (!timeline.any((item) => playbackQueueId(item) == occurrenceId)) {
        return;
      }
      await _switchToVideo(entry,
          startAt: music ? Duration.zero : null,
          playing: _keepMusicPausedOnSkip ? requestedPlaying : null,
          selectedByUser: true,
          resolvedVideo: resolved,
          canInstallQueue: admitted,
          guardInstallation: true,
          reportStagedFailure: true, installQueue: (snapshot) {
        final order =
            _musicQueueTimeline(snapshot).map(playbackQueueId).toList();
        final index = order.indexOf(occurrenceId);
        return snapshot.copyWith(
            mediaEvent: const MediaEvent(state: MediaState.loading),
            playedVideos: order.take(index).toList(),
            playQueue: ListQueue.of(order.skip(index + 1)));
      });
    });
  }

  BackendPlayback _playbackChoiceRequest(ActivityInstanceRoute route) =>
      BackendPlayback(route.primary,
          health: service.backendHealth,
          backendRetries: PlaybackInstanceFallback.backendRetries(route.owner),
          reliabilityOwner: route.owner,
          activityRoute: route);

  /// Retry and reload keep the queue occurrence and share an in-flight refetch.
  Future<void> retryCurrentVideo() => _refetchCurrentVideo(playing: true);

  Future<void> reloadCurrentVideo() => canReloadCurrentVideo
      ? _refetchCurrentVideo(
          playing:
              state.mediaEvent.state == MediaState.error || requestedPlaying)
      : Future.value();

  Future<void> _refetchCurrentVideo({required bool playing}) {
    final pending = _currentVideoRetry;
    if (pending != null &&
        _currentVideoRetryGeneration == _videoSwitchGeneration) {
      return pending;
    }
    if (!_canRefetchCurrentOccurrence) return Future.value();
    final video = state.currentlyPlaying;
    final offline = state.offlineCurrentlyPlaying;
    // Retry/reload is a new user request even when the same queue occurrence
    // retains its failed startup budget or the caller runs in its Zone.
    Future<void> start(Future<void> Function() open) =>
        _trackCurrentVideoRetry(state.isAudio && _isMusicEntry(video ?? offline)
            ? MusicStartupBudget().run(open)
            : open());
    if (video != null &&
        _playlistKeepsPlaybackOnOrigin(playbackQueueId(video)) &&
        CachedMusicPlayback.of(video) == null &&
        video.explicitMusicDownload == null) {
      final scoped = _withoutPlaybackSource(_playlistLoader!.watchEntry(video));
      return start(() => _switchToVideo(scoped,
          startAt: state.position, playing: playing, retainOnFailure: true));
    }
    final previousConnection =
        video?.playbackConnection ?? video?.backendPlayback;
    final attempted = state.requestedBackend;
    final lastChoice = attempted?.activityRoute?.isPlaybackChoice == true
        ? attempted
        : previousConnection?.activityRoute?.isPlaybackChoice == true
            ? previousConnection
            : null;
    final previousWatch = video?.musicMetadata == null && lastChoice == null
        ? previousConnection
        : null;
    final changedPrimary = video != null &&
        previousWatch != null &&
        publicWatchPrimaryChanged(video, previousWatch);
    BackendPlayback? watchRequest;
    if (previousWatch != null && !changedPrimary) {
      // Retry starts a new request on the same account and endpoint, including
      // any credentials or media-host decisions updated since the failure.
      final previous = previousWatch.preferredServer;
      final live = db.getAccount(previous.accountId);
      if (live == null ||
          live.profileId != previous.profileId ||
          live.url != previous.url) return Future.value();
      watchRequest =
          BackendPlayback(live, activityRoute: previousWatch.activityRoute);
      if (!_watchOriginIsCurrent(live, watchRequest)) return Future.value();
    }
    final watchOrigin = watchRequest?.preferredServer;
    final IdedVideo? retry = switch (video) {
      final Video candidate
          when candidate.playbackSourceId is MusicAlternateUpload =>
        state.videos
            .where(
                (entry) => playbackQueueId(entry) == playbackQueueId(candidate))
            .firstOrNull,
      final Video candidate
          when changedPrimary ||
              lastChoice != null ||
              candidate.playbackConnection?.isInstanceFallback == true =>
        _withoutPlaybackSource(candidate),
      final Video candidate =>
        candidate.copyWith(formatStreams: null, adaptiveFormats: null),
      null => offline,
    };
    if (retry == null) return Future.value();
    final previousRoute = lastChoice ?? video?.backendPlayback;
    final selector = previousRoute?.server.backendSelector;
    BackendPlayback? manualRoute;
    if (lastChoice != null) {
      final previous = lastChoice.preferredServer;
      final live = db.getAccount(previous.accountId);
      if (live == null ||
          live.profileId != previous.profileId ||
          live.url != previous.url) {
        return Future.value();
      }
      final route = ActivityInstanceRoute.forPlaybackChoice(
          db, lastChoice.activityRoute!.activity, live);
      final selected = selector?.selectedValue(lastChoice.server);
      manualRoute = lastChoice.manualSelection &&
              live.backendSelector != null &&
              (selected == null ||
                  live.backendSelector!.labelFor(selected) != null)
          ? BackendPlayback.manual(live, selected,
              health: service.backendHealth,
              backendRetries:
                  PlaybackInstanceFallback.backendRetries(route.owner),
              reliabilityOwner: route.owner,
              activityRoute: route)
          : _playbackChoiceRequest(route);
    } else if (!changedPrimary &&
        previousRoute?.manualSelection == true &&
        selector != null) {
      final owner = db.forProfile(db.profileId);
      manualRoute = BackendPlayback.manual(previousRoute!.preferredServer,
          selector.selectedValue(previousRoute.server),
          health: service.backendHealth,
          backendRetries: PlaybackInstanceFallback.backendRetries(owner),
          reliabilityOwner: owner,
          activityRoute: previousRoute.activityRoute?.restart());
    }
    return start(() => _switchToVideo(retry,
        startAt: state.position,
        exactStartAt: lastChoice != null,
        playing: playing,
        backendRequest: manualRoute,
        watchOrigin: watchOrigin,
        watchRequest: watchRequest,
        retainOnFailure: true));
  }

  Future<void> _trackCurrentVideoRetry(Future<void> operation) {
    late final Future<void> result;
    result = operation.whenComplete(() {
      if (identical(_currentVideoRetry, result)) {
        _currentVideoRetry = null;
        _currentVideoRetryGeneration = null;
      }
    });
    _currentVideoRetry = result;
    _currentVideoRetryGeneration = _videoSwitchGeneration;
    return result;
  }

  /// True while playing, false while paused, and null for any other queue.
  bool? musicCardPlaying(MusicCardOrigin origin) {
    if (!_ownsMusicCard(origin) ||
        _sessionTransitionPending ||
        state.isHidden ||
        state.mediaEvent.state == MediaState.error ||
        !_inMusicQueue) {
      return null;
    }
    return state.isPlaying;
  }

  bool _ownsMusicCard(MusicCardOrigin origin) =>
      _musicCardOrigin == origin &&
      !isClosed &&
      !_isDisposing &&
      !_switchingProfile &&
      _profileDatabase.profileId == db.profileId &&
      activePodcast == null &&
      !state.isClosing;

  bool toggleMusicCard(MusicCardOrigin origin) {
    // The live queue can be between occurrences. Do not let a second
    // activation rebuild it while the new occurrence is mounting.
    if (_sessionTransitionPending) return _ownsMusicCard(origin);
    if (musicCardPlaying(origin) == null) return false;
    togglePlaying();
    return true;
  }

  WatchCastTransport? watchCastTransport;

  WatchCastTransport? get _activeWatchCast {
    final output = watchCastTransport;
    return output?.isCurrent == true ? output : null;
  }

  void togglePlaying() {
    (_activeWatchCast?.isPlaying ?? state.isPlaying) ? pause() : play();
  }

  bool get canReplayFromControls {
    if (state.isPlaying || state.currentlyPlaying?.liveNow == true) {
      return false;
    }
    final length = duration;
    // The decoder can finish before its final position sample. A manual
    // pause in the last percent can still leave minutes to watch.
    return length > Duration.zero &&
        (state.position >= length ||
            _completedPlaybackGeneration == _videoSwitchGeneration) &&
        canSeekCurrentMedia;
  }

  void toggleFromControls() {
    if (_activeWatchCast?.isPlaying != true &&
        canReplayFromControls &&
        settings.state.playerRepeatMode == PlayerRepeat.noRepeat) {
      seek(Duration.zero);
    }
    togglePlaying();
  }

  _VolumePauseOwner get _volumePauseOwner => (
        intentRevision: _transportIntentRevision,
        selectionRevision: _musicSelectionRequestRevision,
        positionGeneration: _progressGeneration,
        sessionRevision: settings.appCubit.state.sessionRevision,
        playback: _statusOwner(state),
        source: state.currentlyPlaying?.playbackSourceId,
      );

  bool get _canResumeVolumePause =>
      _sessionOwner == this &&
      !_backendSwitchPending &&
      !_sessionTransitionPending &&
      !_preparingSelectedSong &&
      !_manualSelectionPending &&
      !playbackInterrupted &&
      playbackStatus != MediaState.error &&
      playbackStatus != MediaState.completed &&
      settings.state.musicResumeOnVolumeRise;

  StreamSubscription<bool> _watchOutputPreference(
      bool Function(SettingsState) read, void Function(bool) update) {
    update(read(settings.state));
    return settings.stream.map(read).distinct().listen(update);
  }

  void _watchBluetoothOutput(bool enabled) {
    if (isClosed || _isDisposing) return;
    if (!enabled) {
      unawaited(_bluetoothOutputSubscription?.cancel());
      _bluetoothOutputSubscription = null;
      _selectedBluetoothOutput = null;
      _bluetoothReconnectPause = null;
      return;
    }
    _bluetoothOutputSubscription ??= androidMusicBluetoothOutputs.listen(
      handleBluetoothOutput,
      onError: (Object error) {
        _selectedBluetoothOutput = null;
        _bluetoothReconnectPause = null;
        log.fine('Music output listener failed (${error.runtimeType})');
      },
    );
  }

  bool get _canTrackBluetoothReconnect =>
      !isClosed &&
      !_isDisposing &&
      !_switchingProfile &&
      !_sessionTransitionPending &&
      !_backendSwitchPending &&
      !_preparingSelectedSong &&
      !NetworkProxy.instance.isChanging &&
      _sessionOwner == this &&
      db.profileId == _profileDatabase.profileId &&
      settings.state.musicResumeOnBluetoothReconnect &&
      !state.isHidden &&
      !state.isClosing &&
      state.isAudio &&
      state.currentQueueId != null &&
      activePodcast == null &&
      isMusicAudio &&
      playbackStatus != MediaState.error &&
      playbackStatus != MediaState.completed;

  _BluetoothPlaybackOwner get _bluetoothPlaybackOwner => (
        profileId: _profileDatabase.profileId,
        queueId: state.currentQueueId,
        sourceGeneration: _videoSwitchGeneration,
        positionGeneration: _progressGeneration,
        intentRevision: _transportIntentRevision,
      );

  _BluetoothReconnectPause? get _currentBluetoothPause {
    final pending = _bluetoothReconnectPause;
    if (pending == null) return null;
    if (!_canTrackBluetoothReconnect ||
        pending.owner != _bluetoothPlaybackOwner) {
      _bluetoothReconnectPause = null;
      return null;
    }
    return pending;
  }

  bool _pauseForBluetooth(_BluetoothRoute route, {required bool disconnected}) {
    // just_audio may already have published a decoder pause for the same
    // unplug. Default autoplay has no explicit Play command to fall back to.
    if (!_canTrackBluetoothReconnect || !intendsPlayback) return false;
    pause();
    _bluetoothReconnectPause = _BluetoothReconnectPause(
      route,
      _bluetoothPlaybackOwner,
      disconnected: disconnected,
    );
    return true;
  }

  @visibleForTesting
  void handleBecomingNoisy() {
    if (isClosed || _isDisposing) return;
    if (_currentBluetoothPause != null) return;
    final route = _selectedBluetoothOutput;
    // Android can deliver the noisy event before its device-removal callback.
    // Require physical removal before this provisional pause can resume.
    if (route != null && _pauseForBluetooth(route, disconnected: false)) return;
    pauseForAudioOutputDisconnect();
  }

  @visibleForTesting
  void handleBluetoothOutput(MusicBluetoothOutputEvent event) {
    if (isClosed || _isDisposing) return;
    final id = event.outputId;
    final route = id == null ? null : (id: id, portId: event.portId);
    if (!event.isDisconnect) {
      _selectedBluetoothOutput = route;
      _resumeMusicOnBluetoothReconnect();
      return;
    }
    if (route == null) return;
    final wasSelected = _selectedBluetoothOutput == route;
    if (wasSelected) _selectedBluetoothOutput = null;
    final pending = _currentBluetoothPause;
    if (pending != null && pending.route == route) {
      pending.disconnected = true;
      _resumeMusicOnBluetoothReconnect();
    } else if (wasSelected) {
      _pauseForBluetooth(route, disconnected: true);
    }
  }

  void _resumeMusicOnBluetoothReconnect() {
    final pending = _currentBluetoothPause;
    if (pending == null ||
        !pending.disconnected ||
        playbackInterrupted ||
        _selectedBluetoothOutput?.id != pending.route.id) {
      return;
    }
    _bluetoothReconnectPause = null;
    play();
  }

  @visibleForTesting
  void handleMediaVolumeChange(double volume) {
    final previous = _lastMediaVolume;
    _lastMediaVolume = volume;
    final heldPause = _mediaVolumePause;
    if (volume > 0) _mediaVolumePause = null;
    if (isClosed ||
        _isDisposing ||
        _switchingProfile ||
        db.profileId != _profileDatabase.profileId ||
        state.isHidden ||
        state.isClosing ||
        activePodcast != null ||
        !isMusicAudio ||
        !settings.state.musicPauseAtZeroVolume) {
      return;
    }
    if (previous == 0 && volume > 0) {
      if (_canResumeVolumePause &&
          !intendsPlayback &&
          heldPause == _volumePauseOwner) {
        play();
      }
    } else if (volume == 0 &&
        previous != null &&
        previous > 0 &&
        intendsPlayback) {
      final rememberPause = state.isPlaying && _canResumeVolumePause;
      pause();
      if (rememberPause) _mediaVolumePause = _volumePauseOwner;
    }
  }

  void handleAudioInterruption(AudioInterruptionEvent event) {
    if (isClosed || _isDisposing) return;
    if (event.begin) {
      if (_playbackInterrupted && _audioInterruptionType == event.type) return;
      if (event.type == AudioInterruptionType.pause &&
          !settings.state.musicResumeAfterAudioFocusLoss) {
        _mediaVolumePause = null;
      }
      _interruptPlaybackClocks();
      _checkpointPlayback();
      _audioFocusRevision++;
      // Permanent loss abandons focus and has no promised end event. Cancel
      // automatic playback, while allowing a later explicit Play to ask again.
      final permanent = event.type == AudioInterruptionType.unknown;
      final continuing = !permanent && _interruptionOwnsTransportIntent;
      final resume = continuing
          ? _resumePlaybackAfterInterruption
          : requestedPlaying ||
              (_backendSwitchPending && _requestedPlaying != false);
      _playbackInterrupted = !permanent;
      _audioInterruptionType = event.type;
      if (permanent) {
        _requestedPlaying = false;
        _transportIntentRevision++;
        _videoFocusActivationRequired = true;
      }
      if (permanent || playbackInterrupted) {
        _releaseMusicEndWait();
        if (!permanent && _hasPendingMusicHandoff) {
          // A completed decoder will not send EOF again on focus gain. Keep
          // its queue handoff while reporting the interruption to Android.
          mapMediaEventToMediaHandler(
              const MediaEvent(state: MediaState.completed));
        } else {
          _clearMusicHandoff(endAudioWait: true);
        }
      }
      _recoveryProgressPosition = null;
      // A second temporary focus type belongs to the same interruption. Native
      // Pause reports must not replace the original user intent or forget that
      // a replacement audio decoder mounted while playback was blocked.
      _resumeReplacedAudioAfterInterruption =
          continuing && _resumeReplacedAudioAfterInterruption;
      _interruptionIntentRevision = _transportIntentRevision;
      _interruptionVideoGeneration = _videoSwitchGeneration;
      _resumePlaybackAfterInterruption = !_switchingProfile &&
          !permanent &&
          (state.hasVideo || _backendSwitchPending) &&
          resume &&
          !state.isClosing &&
          !state.isHidden;
      if (event.type == AudioInterruptionType.pause &&
          _resumePlaybackAfterInterruption &&
          isMusicAudio &&
          !settings.state.musicResumeAfterAudioFocusLoss) {
        pause();
        return;
      }
      // just_audio owns ordinary audio focus. Video needs a pause command but
      // the interruption must not overwrite the user's remembered intent.
      if (!_switchingProfile &&
          !state.isAudio &&
          state.hasVideo &&
          !state.isClosing) {
        emit(
            state.copyWith(mediaCommand: MediaCommand(MediaCommandType.pause)));
      }
      return;
    }
    if (!_playbackInterrupted) return;
    _playbackInterrupted = false;
    _audioInterruptionType = null;
    final resumePlayback = _resumePlaybackAfterInterruption &&
        !_switchingProfile &&
        event.type != AudioInterruptionType.unknown &&
        _interruptionIntentRevision == _transportIntentRevision &&
        _interruptionVideoGeneration == _videoSwitchGeneration &&
        _requestedPlaying != false &&
        (!state.isAudio || _resumeReplacedAudioAfterInterruption) &&
        !state.isClosing &&
        !state.isHidden;
    _resumePlaybackAfterInterruption = false;
    _resumeReplacedAudioAfterInterruption = false;
    if (_hasPendingMusicHandoff) {
      if (event.type == AudioInterruptionType.unknown) {
        _clearMusicHandoff(endAudioWait: true);
        return;
      }
      // A playlist may still be saving the completed occurrence. Only resume
      // traversal here if its original advance has already reached a wait.
      if (_musicAdvanceDeferredForFocus ||
          _songGap != null ||
          _waitingForPlaylist) {
        _advanceAfterSongEnd();
      }
      if (_musicHandoff != null) {
        mapMediaEventToMediaHandler(
            const MediaEvent(state: MediaState.completed));
      }
      return;
    }
    if (resumePlayback) {
      // Ordinary audio resumes through just_audio. A decoder mounted during
      // the interruption never received its beginning, so it needs this command.
      if (_videoFocusActivationRequired && !state.isAudio) {
        unawaited(_playVideoAfterFocusLoss(
            _videoSwitchGeneration, _transportIntentRevision));
      } else {
        emit(state.copyWith(mediaCommand: MediaCommand(MediaCommandType.play)));
      }
    }
    if (event.type != AudioInterruptionType.unknown) {
      _resumeMusicOnBluetoothReconnect();
    }
  }

  void _watchWiredHeadset(bool enabled) {
    if (isClosed || _isDisposing) return;
    if (!enabled) {
      unawaited(_wiredHeadsetInsertionSubscription?.cancel());
      unawaited(_wiredHeadsetRemovalSubscription?.cancel());
      _wiredHeadsetInsertionSubscription = null;
      _wiredHeadsetRemovalSubscription = null;
      _wiredHeadsetResume = null;
      _pendingWiredDisconnect = null;
      return;
    }
    _wiredHeadsetInsertionSubscription ??= androidWiredHeadsetInsertions.listen(
        (_) => onWiredHeadsetInserted(),
        onError: _onWiredObserverError);
    _wiredHeadsetRemovalSubscription ??= androidWiredHeadsetRemovals
        .listen((_) => onWiredHeadsetRemoved(), onError: _onWiredObserverError);
  }

  _WiredHeadsetResume? _wiredHeadsetResumeStamp() {
    final app = settings.appCubit.state;
    if (!settings.state.musicWiredHeadsetAutoplay ||
        _sessionOwner != this ||
        isClosed ||
        _isDisposing ||
        _switchingProfile ||
        app.globalLoading ||
        app.sessionRecoveryRequired ||
        app.profileId != _profileDatabase.profileId ||
        db.profileId != _profileDatabase.profileId ||
        state.isHidden ||
        state.isClosing ||
        _sessionTransitionPending ||
        _backendSwitchPending ||
        _playbackInterrupted ||
        activePodcast != null ||
        !_inMusicQueue ||
        playbackStatus == MediaState.error ||
        playbackStatus == MediaState.completed) {
      return null;
    }
    return (
      transportRevision: _transportIntentRevision,
      focusRevision: _audioFocusRevision,
      sessionRevision: app.sessionRevision,
      playbackOwner: _statusOwner(state),
    );
  }

  @visibleForTesting
  void pauseForAudioOutputDisconnect() {
    if (isClosed || _isDisposing) return;
    final beforePause = _wiredHeadsetResumeStamp();
    final wasPlaying = state.isPlaying && requestedPlaying;
    final pending = _pendingWiredDisconnect;
    final confirmed = _wiredHeadsetResume;
    _pendingWiredDisconnect = null;
    _wiredHeadsetResume = null;
    pause();
    if (beforePause == null) return;
    final afterPause = _wiredHeadsetResumeStamp();
    if (afterPause == null) return;
    if (confirmed == beforePause ||
        (wasPlaying &&
            pending != null &&
            pending.isRemoval &&
            pending.stamp == beforePause &&
            pending.age.elapsed <= _wiredDisconnectWindow)) {
      _wiredHeadsetResume = afterPause;
    } else if (wasPlaying) {
      _pendingWiredDisconnect = (
        stamp: afterPause,
        age: Stopwatch()..start(),
        isRemoval: false,
      );
    }
  }

  @visibleForTesting
  void onWiredHeadsetRemoved() {
    final stamp = _wiredHeadsetResumeStamp();
    if (stamp == null) return;
    final pending = _pendingWiredDisconnect;
    if (pending != null &&
        !pending.isRemoval &&
        pending.stamp == stamp &&
        pending.age.elapsed <= _wiredDisconnectWindow) {
      _wiredHeadsetResume = stamp;
      _pendingWiredDisconnect = null;
    } else if (state.isPlaying && requestedPlaying) {
      _pendingWiredDisconnect = (
        stamp: stamp,
        age: Stopwatch()..start(),
        isRemoval: true,
      );
    }
  }

  @visibleForTesting
  void onWiredHeadsetInserted() {
    final resume = _wiredHeadsetResume;
    _wiredHeadsetResume = null;
    _pendingWiredDisconnect = null;
    if (resume != null && resume == _wiredHeadsetResumeStamp()) play();
  }

  void _onWiredObserverError(Object error, StackTrace stackTrace) {
    _wiredHeadsetResume = null;
    _pendingWiredDisconnect = null;
    log.fine('Wired headset observation failed', error, stackTrace);
  }

  void play() {
    final output = _activeWatchCast;
    if (output == null) {
      _play();
    } else {
      output.play();
    }
  }

  void _play({bool Function()? canExecute}) {
    if (_switchingProfile || isClosed || _isDisposing) return;
    _clearVideoAutoplayCountdown();
    _clearMusicHandoff();
    _mediaVolumePause = null;
    _transportIntentRevision++;
    _requestedPlaying = true;
    if (!state.isAudio &&
        _videoFocusActivationRequired &&
        !playbackInterrupted) {
      unawaited(_playVideoAfterFocusLoss(
          _videoSwitchGeneration, _transportIntentRevision, canExecute));
      return;
    }
    if (_playbackInterrupted) {
      _resumePlaybackAfterInterruption = true;
      _interruptionIntentRevision = _transportIntentRevision;
      _interruptionVideoGeneration = _videoSwitchGeneration;
    }
    final recovery = state.backendRecovery;
    emit(state.copyWith(
        backendRecovery:
            recovery != null && recovery.phase == BackendRecoveryPhase.ready
                ? recovery.withPhase(BackendRecoveryPhase.trying)
                : recovery,
        mediaCommand: MediaCommand(
            _playbackInterrupted && !state.isAudio
                ? MediaCommandType.pause
                : MediaCommandType.play,
            canExecute: canExecute)));
  }

  Future<void> _playVideoAfterFocusLoss(int generation, int intentRevision,
      [bool Function()? canExecute]) async {
    final focusRevision = _audioFocusRevision;
    bool granted;
    try {
      granted = await _activatePlaybackFocus(video: true);
    } catch (_) {
      granted = false;
    }
    if (isClosed ||
        _isDisposing ||
        _switchingProfile ||
        generation != _videoSwitchGeneration ||
        intentRevision != _transportIntentRevision ||
        canExecute?.call() == false ||
        focusRevision != _audioFocusRevision ||
        _requestedPlaying != true ||
        state.isAudio ||
        state.isHidden ||
        state.isClosing ||
        playbackInterrupted) {
      return;
    }
    if (!granted) {
      _requestedPlaying = false;
      emit(state.copyWith(mediaCommand: MediaCommand(MediaCommandType.pause)));
      return;
    }
    _videoFocusActivationRequired = false;
    _audioInterruptionType = null;
    _resumePlaybackAfterInterruption = false;
    emit(state.copyWith(
        mediaCommand:
            MediaCommand(MediaCommandType.play, canExecute: canExecute)));
  }

  void pause() {
    final output = _activeWatchCast;
    if (output != null) {
      output.pause();
      return;
    }
    _releaseMusicStartupPriority(_prioritizedMusicStartup);
    _clearVideoAutoplayCountdown();
    _mediaVolumePause = null;
    _releaseMusicEndWait();
    _clearMusicHandoff(endAudioWait: true);
    _interruptPlaybackClocks();
    _checkpointPlayback();
    _transportIntentRevision++;
    _waitingForPlaylist = false;
    _waitingForPlaylistUserSkip = false;
    _requestedPlaying = false;
    emit(state.copyWith(mediaCommand: MediaCommand(MediaCommandType.pause)));
  }

  /// Move an upcoming occurrence in the actual playback order used by Muzza's
  /// queue. The mounted item and played history never enter this reorder.
  void moveQueueOccurrence(String movedId, {String? beforeId}) {
    if (isClosed || _switchingProfile || _sessionTransitionPending) return;
    final order = state.playQueue.toList();
    if (movedId == beforeId ||
        movedId == state.currentQueueId ||
        (beforeId != null && beforeId == state.currentQueueId) ||
        !order.contains(movedId) ||
        (beforeId != null && !order.contains(beforeId))) {
      return;
    }
    final upcoming = order.toSet();
    order.remove(movedId);
    order.insert(
        beforeId == null ? order.length : order.indexOf(beforeId), movedId);
    if (_inMusicQueue) _musicShuffleAnchors.add(movedId);

    List<T> applyOrder<T extends IdedVideo>(List<T> source) {
      if (musicQueueShuffled || source.isEmpty) return source;
      final byId = {for (final item in source) playbackQueueId(item): item};
      if (!upcoming.every(byId.containsKey)) return source;
      var index = 0;
      return [
        for (final item in source)
          if (upcoming.contains(playbackQueueId(item)))
            byId[order[index++]]!
          else
            item,
      ];
    }

    _musicMixGenerated.removeAll([movedId, if (beforeId != null) beforeId]);
    emit(state.copyWith(
        videos: applyOrder(state.videos),
        offlineVideos: applyOrder(state.offlineVideos),
        playQueue: ListQueue.of(order)));
  }

  List<IdedVideo> _musicQueueTimeline([PlayerState? snapshot]) {
    final queue = snapshot ?? state;
    return playbackQueueTraversal<IdedVideo>(
      queue.videos.isNotEmpty ? queue.videos : queue.offlineVideos,
      played: queue.playedVideos,
      current: queue.currentQueueId,
      upcoming: queue.playQueue,
    );
  }

  bool get musicQueueShuffled =>
      state.musicQueueShuffled ?? settings.state.playerShuffleMode;

  bool get canToggleMusicQueueShuffle {
    final app = settings.appCubit;
    return _canEditMusicUpcoming &&
        _inMusicQueue &&
        state.hasQueue &&
        (_sessionOwner == null || _sessionOwner == this) &&
        activePodcast == null &&
        !settings.isClosed &&
        !app.isClosed &&
        !app.state.globalLoading &&
        !app.state.sessionRecoveryRequired;
  }

  Future<void> toggleMusicQueueShuffle({required bool expectedShuffled}) async {
    if (!canToggleMusicQueueShuffle || musicQueueShuffled != expectedShuffled) {
      return;
    }
    final shuffled = !expectedShuffled;
    _generatePlayQueue(shuffled, musicQueueShuffled: shuffled);
    _musicHomeWidget?.refresh();
    try {
      await settings.setShuffle(shuffled);
    } catch (error) {
      log.warning('Could not save the Music shuffle preference', error);
    }
  }

  bool get _canEditMusicUpcoming =>
      !isClosed &&
      !_isDisposing &&
      !_switchingProfile &&
      !_sessionTransitionPending &&
      !_backendSwitchPending &&
      !_preparingSelectedSong &&
      !_hasPendingMusicHandoff &&
      hasOpeningMusicCrossfade?.call() != true &&
      !state.isClosing &&
      !state.isHidden &&
      state.isAudio &&
      state.currentQueueId != null &&
      _profileDatabase.profileId == db.profileId &&
      !settings.state.musicQueueLocked;

  bool get canSortMusicQueueUpcoming =>
      _canEditMusicUpcoming && state.playQueue.length > 1;

  bool get hasActiveMusicMix => _musicMix != null;

  bool get musicMixCanFocusSeedArtist => _musicMix?.hasSeedArtist == true;

  bool get canSteerMusicMix =>
      hasActiveMusicMix &&
      _canEditMusicUpcoming &&
      state.playQueue.any(_musicMixGenerated.contains);

  MusicMixSteering get musicMixSteering => _musicMixSteering;

  MusicMixFamiliarity get musicMixFamiliarity => _musicMixFamiliarity;

  RecommendationService get _recommendations =>
      RecommendationService.forProfile(db, _profileDatabase.profileId);

  bool get musicMixLearningEnabled =>
      _recommendations.learningEnabled(RecommendationDomain.music);

  bool steerMusicMix(MusicMixSteering steering) =>
      _updateMusicMix(steering, _musicMixFamiliarity);

  bool steerMusicMixFamiliarity(MusicMixFamiliarity familiarity) {
    if (familiarity != MusicMixFamiliarity.balanced &&
        !musicMixLearningEnabled) {
      return false;
    }
    return _updateMusicMix(_musicMixSteering, familiarity);
  }

  Set<String> _familiarMusicMixSongIds(List<MusicTrack> candidates) {
    final library =
        MusicLibraryService.forProfile(db, _profileDatabase.profileId);
    final ids = {
      for (final track in candidates)
        if (library.savedSong(track.videoId) != null) track.videoId,
    };
    if (!_profileDatabase.musicHistoryRecordingPaused) {
      try {
        final candidateIds = candidates.map((track) => track.videoId).toSet();
        ids.addAll(_profileDatabase
            .getPlaybackHistory(PlaybackHistoryOrigin.music)
            .map((entry) => entry.videoId)
            .where(candidateIds.contains));
      } on UnsupportedError {
        // Some database implementations only supply saved songs.
      }
    }
    return ids;
  }

  List<MusicTrack> _orderMusicMix(MusicMix mix, List<MusicTrack> candidates) =>
      mix.order(candidates, _musicMixSteering,
          familiarity: _musicMixFamiliarity,
          familiarSongIds:
              _musicMixFamiliarity != MusicMixFamiliarity.balanced &&
                      musicMixLearningEnabled
                  ? _familiarMusicMixSongIds(candidates)
                  : const {});

  bool _updateMusicMix(
      MusicMixSteering steering, MusicMixFamiliarity familiarity) {
    final source = _rollingMusicQueue;
    if (source is! _RollingMusicMix || !canSteerMusicMix) return false;
    final mix = source.musicMix;
    final upcoming = state.playQueue;
    final played = {...state.playedVideos, state.currentQueueId};
    final slots = upcoming
        .where((id) => _musicMixGenerated.contains(id) && !played.contains(id))
        .toList();
    if (slots.isEmpty) return false;
    final replaceableIds = slots.toSet();
    final excluded = {
      ..._musicMixRemoved.keys,
      for (final entry in state.videos)
        if (!replaceableIds.contains(playbackQueueId(entry))) entry.videoId,
    };
    final recommendations = _recommendations;
    final candidates = recommendations.eligibleMusic(mix.candidates.where(
        (track) =>
            !excluded.contains(track.videoId) && source.canQueue(track)));
    _musicMixSteering = steering;
    _musicMixFamiliarity = familiarity;
    final ordered = _orderMusicMix(mix, candidates).take(slots.length).toList();
    if (listEquals(slots, ordered.map((track) => track.videoId).toList())) {
      return false;
    }
    final existing = {
      for (final entry in state.videos) playbackQueueId(entry): entry,
    };
    final replacements = <String, Video?>{
      for (final (index, id) in slots.indexed)
        id: index >= ordered.length
            ? null
            : existing[ordered[index].videoId] ?? ordered[index].toVideo(),
    };
    final regenerated =
        replacements.values.nonNulls.map(playbackQueueId).toSet();
    source.recycleDisplaced(slots
        .where((id) => !regenerated.contains(id))
        .map((id) => existing[id])
        .nonNulls
        .where((entry) => !excluded.contains(entry.videoId)));
    source.recordGenerated(regenerated);
    _musicMixGenerated
      ..removeAll(slots)
      ..addAll(regenerated);
    _musicHistoryEntries
      ..removeAll(slots)
      ..addAll(regenerated);
    emit(state.copyWith(
      videos: [
        for (final entry in state.videos)
          if (!replacements.containsKey(playbackQueueId(entry)))
            entry
          else if (replacements[playbackQueueId(entry)] case final video?)
            video,
      ],
      playQueue: ListQueue.of([
        for (final id in upcoming)
          if (!replacements.containsKey(id))
            id
          else if (replacements[id] case final entry?)
            playbackQueueId(entry),
      ]),
    ));
    return true;
  }

  /// Sort only the scheduled occurrences. The source order stays available
  /// for queue regeneration, and later playlist pages retain their append order.
  void sortMusicQueueUpcoming(MusicQueueSort sort) {
    if (!canSortMusicQueueUpcoming) return;
    final entries =
        state.videos.isNotEmpty ? state.videos : state.offlineVideos;
    final byId = {for (final entry in entries) playbackQueueId(entry): entry};
    final upcoming = state.playQueue.toList();
    if (upcoming.contains(state.currentQueueId) ||
        !upcoming.every(byId.containsKey)) {
      return;
    }
    final sorted = sort.sortUpcoming(upcoming.map((id) => byId[id]!));
    if (!listEquals(upcoming, sorted)) {
      _musicMixGenerated.removeAll(upcoming);
      emit(state.copyWith(playQueue: ListQueue.of(sorted)));
    }
  }

  bool get canShuffleMusicQueueUpcoming =>
      _inMusicQueue && canSortMusicQueueUpcoming;

  /// Shuffle the scheduled Music traversal around explicit queue edits.
  /// The resulting order is saved through the same session path as a drag.
  void shuffleMusicQueueUpcoming(MusicQueueShuffle shuffle) {
    if (!canShuffleMusicQueueUpcoming) return;
    final source = state.videos.isNotEmpty ? state.videos : state.offlineVideos;
    final byId = {
      for (final (index, entry) in source.indexed)
        playbackQueueId(entry): (index: index, entry: entry),
    };
    final upcoming = state.playQueue.toList();
    final active = state.currentQueueId;
    if (upcoming.contains(active) || !upcoming.every(byId.containsKey)) return;

    final library = LocalMusicLibrary.instance;
    final useDeviceMetadata =
        library.acceptsSessionSelection(_queuedDeviceSelectionId);
    final order = <String>[];
    final pending = <String>[];
    var previous = byId[active]?.entry;
    void shufflePending({IdedVideo? following}) {
      if (pending.isEmpty) return;
      final entries = pending.map((id) => byId[id]!).toList()
        ..sort((first, second) => first.index.compareTo(second.index));
      order.addAll(shuffle.shuffleUpcoming(
        entries: entries.map((item) => item.entry),
        previous: previous,
        following: following,
        deviceTrackForId: (id) =>
            useDeviceMetadata ? localMusicTrackForPlayback(id) : null,
      ));
      pending.clear();
    }

    for (final id in upcoming) {
      if (_musicShuffleAnchors.contains(id)) {
        final anchor = byId[id]!.entry;
        shufflePending(following: anchor);
        order.add(id);
        previous = anchor;
      } else {
        pending.add(id);
      }
    }
    shufflePending();
    if (!listEquals(upcoming, order)) {
      emit(state.copyWith(playQueue: ListQueue.of(order)));
    }
  }

  bool canMoveMusicQueueOccurrence(String id) =>
      !isClosed &&
      !_switchingProfile &&
      !_sessionTransitionPending &&
      !state.isClosing &&
      (id != state.currentQueueId || !_preparingSelectedSong);

  /// Moves a song in the Music timeline without switching the mounted item.
  void moveMusicQueueOccurrence(String movedId, {String? beforeId}) {
    if (!canMoveMusicQueueOccurrence(movedId)) return;
    final currentId = state.currentQueueId;
    final currentUpcoming = state.playQueue;
    if (currentId == null) {
      moveQueueOccurrence(movedId, beforeId: beforeId);
      return;
    }
    final timeline = _musicQueueTimeline();
    final ids = timeline.map(playbackQueueId).toList();
    final from = ids.indexOf(movedId);
    final to = beforeId == null ? ids.length : ids.indexOf(beforeId);
    final active = ids.indexOf(currentId);
    if (from < 0 || to < 0 || active < 0 || from == to || from + 1 == to) {
      return;
    }

    final previous = state.playedVideos.toList();
    final upcoming = currentUpcoming.toList();
    if (movedId == currentId) {
      // Only rows that cross the playing song change sides. Keep any
      // unscheduled restored tail and explicit repeats outside that range.
      final earlier = to < from;
      final crossed =
          earlier ? ids.getRange(to, from) : ids.getRange(from + 1, to);
      final crossedIds = crossed.toSet();
      previous.removeWhere(crossedIds.contains);
      if (earlier) {
        upcoming.insertAll(0, crossed);
      } else {
        upcoming.removeWhere(crossedIds.contains);
        previous.addAll(crossed);
      }
    } else {
      // Restored sessions can contain visible tail entries with no saved next
      // slot. Queue only the ones that must precede the explicitly moved song.
      final scheduled = currentUpcoming.toSet();
      final tail = to > active
          ? ids
              .getRange(active + 1, to)
              .where((id) => id != movedId && !scheduled.contains(id))
          : const <String>[];
      if (scheduled.contains(movedId) &&
          beforeId != currentId &&
          (scheduled.contains(beforeId) ||
              (beforeId == null && tail.isEmpty))) {
        moveQueueOccurrence(movedId, beforeId: beforeId);
        return;
      }
      previous.removeWhere((id) => id == movedId);
      upcoming.removeWhere((id) => id == movedId);
      upcoming.addAll(tail);
      final destination = to <= active ? previous : upcoming;
      final slot = beforeId == null || beforeId == currentId
          ? -1
          : destination.indexOf(beforeId);
      destination.insert(slot < 0 ? destination.length : slot, movedId);
    }
    final entry = timeline.removeAt(from);
    timeline.insert(to > from ? to - 1 : to, entry);
    final shuffled = musicQueueShuffled;
    final online = state.videos.isNotEmpty;
    _musicShuffleAnchors.add(movedId);
    _musicMixGenerated.removeAll([movedId, if (beforeId != null) beforeId]);
    emit(state.copyWith(
      videos: shuffled || !online
          ? state.videos
          : timeline.whereType<Video>().toList(),
      offlineVideos: shuffled || online
          ? state.offlineVideos
          : timeline.whereType<DownloadedVideo>().toList(),
      playedVideos: previous,
      playQueue: ListQueue.of(upcoming),
    ));
  }

  (IdedVideo, Duration)? get _musicPassageTarget {
    final entry = state.currentlyPlaying ?? state.offlineCurrentlyPlaying;
    final position = Duration(milliseconds: state.position.inMilliseconds);
    if (entry == null ||
        !_canUseMusicPassages ||
        !_canSeekMusicPassage(entry, position)) {
      return null;
    }
    return (entry, position);
  }

  bool get canCaptureMusicPassage => _musicPassageTarget != null;

  ({String recordingId, String occurrenceId, Duration position})?
      captureMusicPassage() {
    final target = _musicPassageTarget;
    if (target == null) return null;
    final (entry, position) = target;
    return (
      recordingId: musicPassageRecordingId(entry),
      occurrenceId: _musicPassageOccurrence(entry),
      position: position,
    );
  }

  bool get _canUseMusicPassages =>
      !isClosed &&
      !_switchingProfile &&
      !_sessionTransitionPending &&
      !_preparingSelectedSong &&
      _profileDatabase.profileId == db.profileId &&
      state.isAudio &&
      !state.isHidden &&
      !state.isClosing &&
      switch (state.mediaEvent.state) {
        MediaState.idle || MediaState.loading || MediaState.error => false,
        _ => true,
      };

  Duration _musicPassageDuration(IdedVideo entry) {
    final track = localMusicTrackForPlayback(entry.videoId);
    final clipDuration = localMusicCueDuration(track);
    if (clipDuration != null) return clipDuration;
    if (track != null && track.durationMs > 0) {
      return Duration(milliseconds: track.durationMs);
    }
    return Duration(
      seconds: switch (entry) {
        Video() => entry.lengthSeconds ?? 0,
        DownloadedVideo() => entry.lengthSeconds,
        _ => 0,
      },
    );
  }

  bool _canSeekMusicPassage(IdedVideo entry, Duration position) {
    if (!_isMusicEntry(entry) ||
        entry is Video && (entry.liveNow == true || entry.isUpcoming == true) ||
        isLocalMusicPlaybackId(entry.videoId) &&
            localMusicTrackForPlayback(entry.videoId) == null ||
        position.isNegative) {
      return false;
    }
    final end = _musicPassageDuration(entry);
    return end > Duration.zero && position <= end;
  }

  String _musicPassageOccurrence(IdedVideo entry, {bool forceScope = false}) {
    final queueId = playbackQueueId(entry);
    final reference = _playlistReference;
    if (reference != null && _playlistEntries.containsKey(queueId)) {
      return musicPassageOccurrenceId(entry, reference.key);
    }
    final recording = isLocalMusicPlaybackId(entry.videoId)
        ? localMusicTrackId(entry.videoId)
        : entry.videoId;
    final queue = state.videos.isNotEmpty ? state.videos : state.offlineVideos;
    final queueSpecific = forceScope ||
        queueId != recording ||
        queue
                .where(
                  (item) =>
                      item.videoId == entry.videoId ||
                      isLocalMusicPlaybackId(item.videoId) &&
                          localMusicTrackId(item.videoId) == recording,
                )
                .take(2)
                .length >
            1;
    return musicPassageOccurrenceId(
      entry,
      queueSpecific ? _passageQueueId : null,
    );
  }

  bool _matchesMusicPassage(
    IdedVideo entry,
    String recordingId,
    String occurrenceId,
  ) =>
      musicPassageRecordingId(entry) == recordingId &&
      (_musicPassageOccurrence(entry) == occurrenceId ||
          _musicPassageOccurrence(entry, forceScope: true) == occurrenceId);

  IdedVideo? _musicPassageEntry(
    String recordingId,
    String occurrenceId,
    Duration position,
  ) {
    if (!_canUseMusicPassages) return null;
    final current = state.currentlyPlaying ?? state.offlineCurrentlyPlaying;
    if (current == null || musicPassageRecordingId(current) != recordingId) {
      return null;
    }
    bool matches(IdedVideo entry) =>
        _matchesMusicPassage(entry, recordingId, occurrenceId) &&
        _canSeekMusicPassage(entry, position);
    if (matches(current)) return current;
    final queue = state.videos.isNotEmpty ? state.videos : state.offlineVideos;
    return queue.where(matches).firstOrNull;
  }

  bool canJumpToMusicPassage({
    required String recordingId,
    required String occurrenceId,
    required Duration position,
  }) =>
      _musicPassageEntry(recordingId, occurrenceId, position) != null;

  Future<bool> jumpToMusicPassage({
    required String recordingId,
    required String occurrenceId,
    required Duration position,
  }) async {
    final target = _musicPassageEntry(recordingId, occurrenceId, position);
    if (target == null) return false;
    final id = playbackQueueId(target);
    if (id == state.currentQueueId) {
      seek(position);
      return true;
    }
    return _selectQueueOccurrence(
      id,
      startAt: position,
      matches: (entry) =>
          _matchesMusicPassage(entry, recordingId, occurrenceId),
    );
  }

  /// Select a row in the same timeline order displayed by the Music queue.
  Future<void> selectQueueOccurrence(String id) async {
    final entry = _queueEntry(id);
    if (!_inMusicQueue || entry == null || state.currentQueueId == id) {
      await _selectQueueOccurrence(id);
      return;
    }
    final generation = _playlistGeneration;
    await selectMusicOccurrence(musicQueueSelectionOccurrence(entry),
        (current) async {
      if (current()) {
        await _selectQueueOccurrence(id, selectionTap: _originatingMusicTap);
      }
    },
        isCurrent: () =>
            generation == _playlistGeneration &&
            identical(_queueEntry(id), entry) &&
            _canOpenQueueId(id));
  }

  MusicSelectionOccurrence musicQueueSelectionOccurrence(IdedVideo entry) =>
      MusicSelectionOccurrence(
          source: (this, _playlistGeneration),
          id: playbackQueueId(entry),
          title: musicQueueLabels(entry).title,
          entry: entry);

  Future<bool> _selectQueueOccurrence(
    String id, {
    _MusicTap? selectionTap,
    ({Video video, bool Function() current})? alternate,
    Duration? startAt,
    bool Function(IdedVideo)? matches,
  }) async {
    if (isClosed ||
        _switchingProfile ||
        _sessionTransitionPending ||
        state.currentQueueId == null ||
        !_canOpenQueueId(id)) {
      return false;
    }
    if (selectionTap == null && alternate == null) _cancelMusicSelection();
    if (selectionTap?.current == false) return false;
    if (state.currentQueueId == id) return false;
    bool selects(IdedVideo item) =>
        playbackQueueId(item) == id && (matches?.call(item) ?? true);
    var timeline = _musicQueueTimeline();
    var index = timeline.indexWhere(selects);
    if (index < 0) return false;
    final selected = timeline[index];
    if (selected is DownloadedVideo &&
        selected.profileId != _profileDatabase.profileId) {
      return false;
    }
    final request = _musicSelectionRequestRevision;
    _PreparedMusicSelection? prepared;
    Video? resolved;
    List<SponsorSegment>? resolvedSponsors;
    if (_isMusicEntry(selected) && _canPrepareMusicSelection) {
      prepared = await _prepareMusicSelection(
        alternate?.video ?? selected,
        startAt ?? Duration.zero,
        exactStartAt: startAt != null,
        canCommit: alternate?.current ??
            (selectionTap == null ? null : () => selectionTap.current),
      );
      if (prepared == null || request != _musicSelectionRequestRevision) {
        return false;
      }
    } else if (selectionTap != null || alternate != null) {
      bool current() => alternate?.current() ?? selectionTap!.current;
      if (selected is Video) {
        resolved = await _withStagedNetworkObservation(
            current,
            () => _resolvePlaybackVideo(alternate?.video ?? selected,
                audio: true,
                active: current,
                stagedChoice: true,
                onPrepared: (source) => resolvedSponsors =
                    source.download.playbackSponsorSegments));
        if (resolved == null || !current()) return false;
      }
      if (!_decoderRequestsMusicFocus(selected, audio: true)) {
        await _requestPlaybackFocus(audio: true, current: current);
      }
      if (!current()) return false;
    }
    if (prepared != null || selectionTap != null || alternate != null) {
      if (alternate?.current() == false) return false;
      timeline = _musicQueueTimeline();
      index = timeline.indexWhere(selects);
      if (index < 0 || state.currentQueueId == id) {
        _abandonMusicSelection();
        return false;
      }
    }
    unawaited(_finishLearning(skipped: startAt == null && alternate == null));
    _sessionTransitionPending = true;
    emit(
      state.copyWith(
        playedVideos: timeline.take(index).map(playbackQueueId).toList(),
        playQueue: ListQueue.of(timeline.skip(index + 1).map(playbackQueueId)),
      ),
    );
    await _switchToVideo(
      selected,
      startAt: startAt,
      exactStartAt: startAt != null,
      selectedByUser: true,
      preparedMusic: prepared,
      selectionTap: selectionTap,
      resolvedVideo: resolved,
      resolvedSponsors: resolvedSponsors,
      requestedFocus:
          (selectionTap != null || alternate != null) && prepared == null,
      playing: alternate != null
          ? true
          : startAt != null
              ? requestedPlaying
              : prepared != null || _keepMusicPausedOnSkip
                  ? _requestedPlaying
                  : null,
    );
    final actual = state.currentlyPlaying ?? state.offlineCurrentlyPlaying;
    return actual != null &&
        selects(actual) &&
        (startAt == null || state.startAt == startAt) &&
        state.mediaEvent.state != MediaState.error;
  }

  void removeVideoFromQueue(String queueId) {
    var videos = List<Video>.from(state.videos);
    var offlineVideos = List<DownloadedVideo>.from(state.offlineVideos);
    var listToUpdate = videos.isNotEmpty ? videos : offlineVideos;
    if (!listToUpdate.any((video) => playbackQueueId(video) == queueId)) return;
    _rememberMusicMixRemovals({queueId}, Object());
    if (listToUpdate.length == 1) {
      hide();
    } else {
      _musicRecommendationSources.remove(queueId);
      var playQueue = ListQueue<String>.from(state.playQueue)
        ..removeWhere((element) => element == queueId);
      var playedVideos = List<String>.from(state.playedVideos)
        ..removeWhere((element) => element == queueId);
      listToUpdate
          .removeWhere((element) => playbackQueueId(element) == queueId);
      emit(state.copyWith(
          videos: videos,
          offlineVideos: offlineVideos,
          playQueue: playQueue,
          playedVideos: playedVideos));
    }
  }

  List<_QueueTraversalEntry> _queueTraversalWithCurrent(String current) => [
        for (final id in state.playedVideos) (id: id, current: false),
        (id: current, current: true),
        for (final id in state.playQueue) (id: id, current: false),
      ];

  MusicQueueRemovalUndo? removeInactiveQueueOccurrences(
      Set<String> occurrenceIds) {
    if (isClosed ||
        _isDisposing ||
        _switchingProfile ||
        _sessionTransitionPending ||
        state.isClosing) {
      return null;
    }
    final current = state.currentQueueId;
    if (current == null) return null;
    final opening = openingMusicEntry;
    final removed = occurrenceIds.difference({
      current,
      if (opening != null) playbackQueueId(opening),
    });
    bool retain(IdedVideo video) => !removed.contains(playbackQueueId(video));

    final videos = state.videos.where(retain).toList();
    final offline = state.offlineVideos.where(retain).toList();
    final count = state.videos.length -
        videos.length +
        state.offlineVideos.length -
        offline.length;
    if (count == 0) return null;
    final token = _queueRemovalToken = Object();
    final undo = MusicQueueRemovalUndo._(
      count,
      token,
      _playlistGeneration,
      _QueueRemovalRun.capture(state.videos, playbackQueueId, removed),
      _QueueRemovalRun.capture(state.offlineVideos, playbackQueueId, removed),
      _QueueRemovalRun.capture(
          _queueTraversalWithCurrent(current), (entry) => entry.id, removed),
      {
        for (final entry in _musicRecommendationSources.entries)
          if (removed.contains(entry.key)) entry.key: entry.value,
      },
      removed.intersection(_musicShuffleAnchors),
      removed.intersection(_musicMixGenerated),
      _rememberMusicMixRemovals(removed, token),
    );
    _musicRecommendationSources.removeWhere((id, _) => removed.contains(id));
    emit(state.copyWith(
      videos: videos,
      offlineVideos: offline,
      playedVideos:
          state.playedVideos.where((id) => !removed.contains(id)).toList(),
      playQueue:
          ListQueue.of(state.playQueue.where((id) => !removed.contains(id))),
    ));
    return undo;
  }

  /// Restores the latest removal without replacing the mounted occurrence or
  /// changing transport state. The traversal split follows the current song.
  bool undoQueueRemoval(MusicQueueRemovalUndo undo) {
    final current = state.currentQueueId;
    if (isClosed ||
        _isDisposing ||
        _switchingProfile ||
        _sessionTransitionPending ||
        state.isClosing ||
        state.isHidden ||
        current == null ||
        _profileDatabase.profileId != db.profileId ||
        settings.state.musicQueueLocked ||
        undo._token != _queueRemovalToken ||
        undo._generation != _playlistGeneration ||
        (undo._videos.isNotEmpty && state.videos.isEmpty) ||
        (undo._offline.isNotEmpty && state.videos.isNotEmpty) ||
        undo._age.elapsed >= MusicQueueRemovalUndo.duration) {
      return false;
    }
    final ids = {
      ...state.videos.map(playbackQueueId),
      ...state.offlineVideos.map(playbackQueueId),
    };
    if (!ids.contains(current)) return false;
    // A later enqueue can allocate an ID previously held by a removed copy.
    if (<_QueueRemovalRun<IdedVideo>>[...undo._videos, ...undo._offline]
        .expand<IdedVideo>((run) => run.entries)
        .any((entry) => ids.contains(playbackQueueId(entry)))) {
      return false;
    }
    final traversal = _QueueRemovalRun.restore(
      _queueTraversalWithCurrent(current),
      (entry) => entry.id,
      undo._traversal,
    );
    final active = traversal.indexWhere((entry) => entry.current);
    final upcoming = traversal.skip(active + 1).map((entry) => entry.id);
    _queueRemovalToken = null;
    _musicRecommendationSources.addAll(undo._recommendationSources);
    _musicShuffleAnchors.addAll(upcoming.where(undo._shuffleAnchors.contains));
    _musicMixGenerated.addAll(upcoming.where(undo._mixGenerated.contains));
    // Another occurrence of the same song may have been deleted since this
    // undo was offered. Restore only the exclusions owned by this removal.
    for (final videoId in undo._newMixRemovals) {
      if (identical(_musicMixRemoved[videoId], undo._token)) {
        _musicMixRemoved.remove(videoId);
      }
    }
    emit(state.copyWith(
      videos:
          _QueueRemovalRun.restore(state.videos, playbackQueueId, undo._videos),
      offlineVideos: _QueueRemovalRun.restore(
          state.offlineVideos, playbackQueueId, undo._offline),
      playedVideos: traversal.take(active).map((entry) => entry.id).toList(),
      playQueue: ListQueue.of(upcoming),
    ));
    return true;
  }

  Set<String> _rememberMusicMixRemovals(
      Set<String> occurrenceIds, Object token) {
    final newlyRemoved = <String>{};
    if (_musicMix == null) return newlyRemoved;
    for (final entry in state.videos) {
      final id = playbackQueueId(entry);
      if (occurrenceIds.contains(id)) {
        _musicMixGenerated.remove(id);
        if (!_musicMixRemoved.containsKey(entry.videoId)) {
          newlyRemoved.add(entry.videoId);
        }
        _musicMixRemoved[entry.videoId] = token;
      }
    }
    return newlyRemoved;
  }

  /// Muzza QueueSelectionMenu adds new occurrences of the selected songs.
  /// Resolve copies against the current queue before exposing them to playback.
  void enqueueQueueCopies(List<Video> selection,
          {required bool next, PlaylistReference? recommendationSource}) =>
      _enqueueQueueCopies(selection,
          next: next, recommendationSource: recommendationSource);

  void _enqueueQueueCopies(List<Video> selection,
      {required bool next,
      PlaylistReference? recommendationSource,
      List<PlaylistReference?>? recommendationSources,
      List<Video>? promotedEntries}) {
    final entries = promotedEntries ?? state.videos;
    if (isClosed ||
        _isDisposing ||
        _switchingProfile ||
        state.isClosing ||
        selection.isEmpty ||
        entries.isEmpty) return;
    final current = state.currentQueueId;
    final index =
        entries.indexWhere((video) => playbackQueueId(video) == current);
    if (index < 0) return;
    final originalLength = entries.length;
    // A manual copy cannot reuse the identity of an original playlist entry
    // that was removed from the active queue.
    final currentIds = entries.map(playbackQueueId).toSet();
    final reserved = [
      for (final entry in _playlistEntries.entries)
        if (!currentIds.contains(entry.key)) entry.value,
    ];
    final combined = assignPlaybackQueueIds([
      ...reserved,
      ...entries,
      for (final video in selection)
        isMusicQueueSuggestion(video)
            ? video.copyWith(queueEntryId: null)
            : _normalizeExplicitDownloadQueueId(video),
    ]).skip(reserved.length).toList();
    final copies = combined.skip(originalLength).toList();
    final ids = copies.map(playbackQueueId);
    _musicHistoryEntries.addAll(ids);
    if (_inMusicQueue) _musicShuffleAnchors.addAll(ids);
    _assignMusicRecommendationSource(ids, recommendationSource,
        recommendationSources: recommendationSources);
    emit(state.copyWith(
      offlineVideos: promotedEntries == null ? state.offlineVideos : const [],
      videos: next
          ? [
              ...combined.take(index + 1),
              ...copies,
              ...combined.take(originalLength).skip(index + 1),
            ]
          : combined,
      playQueue: ListQueue.of(
          next ? [...ids, ...state.playQueue] : [...state.playQueue, ...ids]),
    ));
  }

  bool _canEnqueueMusicSelection(List<Object> selection) =>
      !isClosed &&
      !_isDisposing &&
      !_switchingProfile &&
      !_sessionTransitionPending &&
      !_backendSwitchPending &&
      !state.isClosing &&
      !state.isHidden &&
      selection.isNotEmpty &&
      (state.isAudio ||
          selection.whereType<Video>().every((entry) =>
              entry.explicitMusicDownload == null &&
              CachedMusicPlayback.of(entry) == null)) &&
      _profileDatabase.profileId == db.profileId &&
      state.currentQueueId != null;

  // The download store rehydrates display metadata on every read. Only the
  // completed file, its owner and its rendition identify a menu's selection.
  bool _sameSavedMusicFile(DownloadedVideo requested, DownloadedVideo saved) =>
      requested.downloadComplete &&
      !requested.downloadFailed &&
      !requested.storageFailed &&
      !requested.authenticationRequired &&
      requested.videoId == saved.videoId &&
      requested.profileId == saved.profileId &&
      requested.accountId == saved.accountId &&
      requested.folderUri == saved.folderUri &&
      requested.storageUri == saved.storageUri &&
      requested.audioOnly == saved.audioOnly &&
      requested.musicFormat == saved.musicFormat &&
      requested.container == saved.container &&
      requested.quality == saved.quality &&
      requested.audioTrackId == saved.audioTrackId &&
      requested.sponsorEditSignature == saved.sponsorEditSignature &&
      requested.playbackProvenance == saved.playbackProvenance;

  DownloadedVideo? _readySavedDownload(String id) {
    if (!DownloadedVideo.isSafeFileId(id)) return null;
    try {
      final saved = _profileDatabase.getDownloadByVideoId(id);
      if (saved != null &&
          saved.videoId == id &&
          saved.downloadComplete &&
          !saved.downloadFailed &&
          !saved.storageFailed &&
          !saved.authenticationRequired &&
          saved.profileId == _profileDatabase.profileId) {
        return saved;
      }
    } catch (_) {
      return null;
    }
    return null;
  }

  List<DownloadedVideo>? _offlineMusicSelection(
      List<Video> selection, List<DownloadedVideo>? downloads) {
    if (state.offlineCurrentlyPlaying == null ||
        !state.offlineVideos
            .any((video) => playbackQueueId(video) == state.currentQueueId)) {
      return null;
    }
    if (downloads != null && downloads.length != selection.length) return null;
    final explicit = <String, ListQueue<DownloadedVideo>>{};
    for (final download in downloads ?? const <DownloadedVideo>[]) {
      explicit.putIfAbsent(download.videoId, ListQueue.new).add(download);
    }
    final result = <DownloadedVideo>[];
    for (final song in selection) {
      if (CachedMusicPlayback.of(song) != null) return null;
      final fingerprint = song.explicitMusicDownload;
      final saved = fingerprint == null
          ? _readySavedDownload(song.videoId)
          : _explicitDownload(song);
      if (saved == null) return null;
      if (downloads != null) {
        final requested = explicit[song.videoId];
        if (requested == null ||
            requested.isEmpty ||
            !_sameSavedMusicFile(requested.removeFirst(), saved)) {
          return null;
        }
      }
      result.add(fingerprint == null
          ? saved
          : saved.copyWith(explicitMusicDownload: fingerprint));
    }
    return result;
  }

  bool _canEnqueueCatalogMusicSelection(List<Video> selection,
      {List<Video>? entries}) {
    entries ??= state.videos;
    if (!state.hasVideo ||
        !entries
            .any((entry) => playbackQueueId(entry) == state.currentQueueId)) {
      return false;
    }
    final device = selection.where((v) => isLocalMusicPlaybackId(v.videoId));
    if (device.isEmpty) return true;
    final library = LocalMusicLibrary.instance;
    return state.isAudio &&
        library.acceptsSessionSelection(library.selectionId) &&
        (!entries.any((v) => isLocalMusicPlaybackId(v.videoId)) ||
            library.acceptsSessionSelection(_queuedDeviceSelectionId)) &&
        device.every((v) =>
            library.playlistTrackById(v.videoId, visibleOnly: true) != null);
  }

  List<Video>? _promotedMusicQueue(List<Video> selection) {
    if (activePodcast != null ||
        !_inMusicQueue ||
        selection.any((entry) =>
            (entry.musicMetadata == null &&
                _readySavedDownload(entry.videoId) == null) ||
            (entry.explicitMusicDownload != null &&
                _explicitDownload(entry) == null))) {
      return null;
    }
    final entries =
        _onDeviceCatalogEntries(state.offlineVideos, preserveOccurrences: true);
    return entries != null &&
            _canEnqueueCatalogMusicSelection(selection, entries: entries)
        ? entries
        : null;
  }

  List<DownloadedVideo>? _catalogMusicDownloadSelection(
      List<Video> selection, List<DownloadedVideo> downloads) {
    if (!canAddMusicDownloadsToQueue || downloads.length != selection.length) {
      return null;
    }
    for (final (index, file) in downloads.indexed) {
      if (file.videoId != selection[index].videoId) return null;
    }
    final files =
        _resolveCompletedMusicDownloads(downloads, allowRepeats: true);
    if (files == null) return null;
    for (final (index, song) in selection.indexed) {
      final fingerprint = song.explicitMusicDownload;
      if (fingerprint == null) continue;
      if (_explicitDownload(song) == null) return null;
      files[index] = files[index].copyWith(explicitMusicDownload: fingerprint);
    }
    return files;
  }

  bool canEnqueueMusicSongs(List<Video> selection,
      {List<DownloadedVideo>? downloads}) {
    if (!_canEnqueueMusicSelection(selection)) return false;
    if (state.videos.isNotEmpty) {
      return _canEnqueueCatalogMusicSelection(selection) &&
          (downloads == null ||
              _catalogMusicDownloadSelection(selection, downloads) != null);
    }
    return _offlineMusicSelection(selection, downloads) != null ||
        (downloads == null && _promotedMusicQueue(selection) != null);
  }

  /// Shared by Muzza-style song menus. The local lookup and insertion are
  /// synchronous so no stale queue/profile snapshot can commit after an await.
  Future<bool> enqueueMusicSongs(List<Video> selection,
          {required bool next,
          List<DownloadedVideo>? downloads,
          PlaylistReference? recommendationSource}) =>
      _enqueueMusicSongs(selection,
          next: next,
          downloads: downloads,
          recommendationSource: recommendationSource);

  /// Appends the resolved collection rows in display order. Playlist sources
  /// align with input positions rather than recording IDs.
  Future<bool> enqueueMusicCollectionQueue(List<Video> tracks,
      {List<PlaylistReference?>? recommendationSources}) {
    if (recommendationSources != null &&
        recommendationSources.length != tracks.length) {
      return Future.value(false);
    }
    final library = LocalMusicLibrary.instance;
    if (tracks.any((video) =>
        isLocalMusicPlaybackId(video.videoId) &&
        library.playlistTrackById(video.videoId) == null)) {
      return Future.value(false);
    }
    return _enqueueMusicSongs(tracks,
        next: false, recommendationSources: recommendationSources);
  }

  Future<bool> _enqueueMusicSongs(List<Video> selection,
      {required bool next,
      List<DownloadedVideo>? downloads,
      PlaylistReference? recommendationSource,
      List<PlaylistReference?>? recommendationSources}) {
    if (!_canEnqueueMusicSelection(selection)) return Future.value(false);
    if (state.videos.isNotEmpty) {
      if (!_canEnqueueCatalogMusicSelection(selection)) {
        return Future.value(false);
      }
      if (downloads == null) {
        if (selection.any((v) => isLocalMusicPlaybackId(v.videoId))) {
          _queuedDeviceSelectionId = LocalMusicLibrary.instance.selectionId;
        }
        _enqueueQueueCopies(selection,
            next: next,
            recommendationSource: recommendationSource,
            recommendationSources: recommendationSources);
      } else {
        final files = _catalogMusicDownloadSelection(selection, downloads);
        if (files == null) return Future.value(false);
        _enqueueMusicDownloadVideos(files,
            next: next, recommendationSource: recommendationSource);
      }
      return Future.value(true);
    }
    final files = _offlineMusicSelection(selection, downloads);
    if (files != null) {
      _insertOfflineMusicEntries(files,
          next: next,
          recommendationSource: recommendationSource,
          recommendationSources: recommendationSources);
      return Future.value(true);
    }
    final promoted = downloads == null ? _promotedMusicQueue(selection) : null;
    if (promoted == null) return Future.value(false);
    if (selection.any((entry) => isLocalMusicPlaybackId(entry.videoId))) {
      _queuedDeviceSelectionId = LocalMusicLibrary.instance.selectionId;
    }
    // Keep the current offline source and command while changing the logical
    // queue. Only choosing the next occurrence should open a different source.
    _enqueueQueueCopies(selection,
        next: next,
        recommendationSource: recommendationSource,
        recommendationSources: recommendationSources,
        promotedEntries: promoted);
    return Future.value(true);
  }

  void _insertOfflineMusicEntries(List<DownloadedVideo> files,
      {required bool next,
      PlaylistReference? recommendationSource,
      List<PlaylistReference?>? recommendationSources}) {
    final existing = state.offlineVideos;
    final additions =
        assignDownloadedQueueIds([...existing, ...files]).skip(existing.length);
    final index = state.offlineVideos
        .indexWhere((video) => playbackQueueId(video) == state.currentQueueId);
    final ids = additions.map(playbackQueueId);
    _assignMusicRecommendationSource(ids, recommendationSource,
        recommendationSources: recommendationSources);
    _musicHistoryEntries.addAll(additions
        .where((entry) => !isLocalMusicPlaybackId(entry.videoId))
        .map(playbackQueueId));
    _musicShuffleAnchors.addAll(ids);
    emit(state.copyWith(
      offlineVideos: next
          ? [
              ...state.offlineVideos.take(index + 1),
              ...additions,
              ...state.offlineVideos.skip(index + 1),
            ]
          : [...state.offlineVideos, ...additions],
      playQueue: ListQueue.of(
          next ? [...ids, ...state.playQueue] : [...state.playQueue, ...ids]),
    ));
  }

  List<DownloadedVideo>? _resolveOfflineMusicEntries(
      List<DownloadedVideo> entries) {
    final library = LocalMusicLibrary.instance;
    final result = <DownloadedVideo>[];
    for (final entry in entries) {
      if (entry.profileId != _profileDatabase.profileId) return null;
      if (isLocalMusicPlaybackId(entry.videoId)) {
        final track = localMusicTrackForPlayback(entry.videoId);
        if (!library.acceptsSessionSelection(_queuedDeviceSelectionId) ||
            track == null) {
          return null;
        }
        result.add(localMusicPlaybackEntry(track, entry.profileId,
            occurrenceId: entry.videoId));
      } else {
        final fingerprint = entry.explicitMusicDownload;
        final saved = fingerprint == null
            ? _readySavedDownload(entry.videoId)
            : readyMusicDownload(_profileDatabase, entry.videoId,
                fingerprint: fingerprint);
        if (saved == null || !_sameSavedMusicFile(entry, saved)) return null;
        result.add(fingerprint == null
            ? saved
            : saved.copyWith(explicitMusicDownload: fingerprint));
      }
    }
    return result;
  }

  bool _canUseOfflineMusicEntries(List<DownloadedVideo> entries,
          {bool allowPromotedQueue = false}) =>
      _canEnqueueMusicSelection(entries) &&
      activePodcast == null &&
      state.isAudio &&
      (state.offlineVideos
              .any((entry) => playbackQueueId(entry) == state.currentQueueId) ||
          (allowPromotedQueue &&
              state.offlineCurrentlyPlaying != null &&
              state.videos.isNotEmpty));

  bool canCopyOfflineMusicEntries(List<DownloadedVideo> entries) {
    if (!_canUseOfflineMusicEntries(entries, allowPromotedQueue: true)) {
      return false;
    }
    final files = _resolveOfflineMusicEntries(entries);
    return files != null &&
        (state.videos.isEmpty ||
            _onDeviceCatalogEntries(files, preserveOccurrences: false) != null);
  }

  Future<bool> enqueueOfflineMusicCopies(List<DownloadedVideo> entries,
      {required bool next}) async {
    if (!_canUseOfflineMusicEntries(entries, allowPromotedQueue: true)) {
      return false;
    }
    final files = _resolveOfflineMusicEntries(entries);
    if (files == null) return false;
    if (state.videos.isNotEmpty) {
      final catalog =
          _onDeviceCatalogEntries(files, preserveOccurrences: false);
      if (catalog == null) return false;
      _enqueueQueueCopies(catalog, next: next);
      return true;
    }
    final existingIds = state.offlineVideos.map(playbackQueueId).toSet();
    final copies = [
      for (final file in files)
        if (isLocalMusicPlaybackId(file.videoId))
          file.copyWith(
              videoId: _newLocalOccurrence(
                  localMusicTrackId(file.videoId), existingIds.contains))
        else
          file,
    ];
    _insertOfflineMusicEntries(copies, next: next);
    return true;
  }

  Future<void> playOfflineMusicSelection(List<DownloadedVideo> entries) async {
    if (!_canUseOfflineMusicEntries(entries)) return;
    final files = _resolveOfflineMusicEntries(entries);
    if (files == null) return;
    final selection = _queuedDeviceSelectionId;
    await _playVideos(files,
        audio: true,
        fromMusic: true,
        retainQueueOrder: true,
        canCommit: () =>
            _queuedDeviceSelectionId == selection &&
            _profileDatabase.profileId == db.profileId &&
            _resolveOfflineMusicEntries(entries) != null,
        bindQueue: () => _bindOfflineQueue(deviceSelectionId: selection));
  }

  void videoDragged(DragUpdateDetails details) {
    if (!_playerDragActive || isClosed || state.isClosing) return;
    // we  change the display mode if there's a big enough drag movement to avoid jittery behavior when dragging slow
    var isMini = state.isMini;
    var mediaEvent = state.mediaEvent;
    if (details.delta.dy.abs() > 3) {
      isMini = details.delta.dy > 0;
      mediaEvent = MediaEvent(
          state: MediaState.playing,
          type: MediaEventType.miniDisplayChanged,
          value: state.isMini);
    }
    var dragDistance = state.dragDistance + details.delta.dy;
    // we're going down, putting threshold high easier to switch to mini player
    emit(state.copyWith(
        isDragging: true,
        showMiniPlaceholder: true,
        top: details.globalPosition.dy - targetHeight / 2,
        dragDistance: dragDistance,
        isMini: isMini,
        mediaEvent: mediaEvent));
  }

  void videoDraggedEnd(DragEndDetails details, {bool compactMusic = false}) {
    if (!_playerDragActive || isClosed || state.isClosing) return;
    var showMini =
        state.dragDistance.abs() > 200 ? state.isMini : state.dragStartMini;
    if (compactMusic && state.dragStartMini) {
      final velocity = details.primaryVelocity ?? 0;
      showMini =
          !(velocity <= -550 || (velocity < 550 && state.dragDistance <= -88));
    }
    // Settle the position and drag state together. A stale absolute top must
    // never survive after the gesture ends or is interrupted by Android.
    if (showMini) {
      showMiniPlayer();
    } else {
      showBigPlayer();
    }
  }

  void videoDragCancelled() {
    _playerDragActive = false;
    if (isClosed || !state.isDragging || state.isClosing) return;
    if (state.dragStartMini) {
      showMiniPlayer();
    } else {
      showBigPlayer();
    }
  }

  void videoDragStarted(DragStartDetails details) {
    if (isClosed || state.isClosing) return;
    _playerDragActive = true;
    emit(state.copyWith(dragDistance: 0, dragStartMini: state.isMini));
  }

  void onQueueReorder(int oldItemIndex, int newItemIndex) {
    var videos = List<Video>.from(state.videos);
    var offlineVideos = List<DownloadedVideo>.from(state.offlineVideos);
    var listToUpdate = videos.isNotEmpty ? videos : offlineVideos;
    if (oldItemIndex < 0 ||
        oldItemIndex >= listToUpdate.length ||
        newItemIndex < 0 ||
        newItemIndex > listToUpdate.length) return;
    // Flutter reports the insertion slot before removing the dragged item.
    if (oldItemIndex < newItemIndex) newItemIndex--;
    if (oldItemIndex == newItemIndex) return;
    var movedItem = listToUpdate.removeAt(oldItemIndex);
    listToUpdate.insert(newItemIndex, movedItem);
    _musicMixGenerated.removeAll([
      playbackQueueId(movedItem),
      if (newItemIndex + 1 < listToUpdate.length)
        playbackQueueId(listToUpdate[newItemIndex + 1]),
    ]);
    var playedVideos = state.playedVideos;
    final currentId = state.currentQueueId;
    final current =
        listToUpdate.indexWhere((video) => playbackQueueId(video) == currentId);
    if (!musicQueueShuffled && current >= 0) {
      // Queue order determines previous/next playback outside shuffle mode.
      playedVideos = listToUpdate.take(current).map(playbackQueueId).toList();
    }
    emit(state.copyWith(
        playedVideos: playedVideos,
        videos: videos,
        offlineVideos: offlineVideos));
    if (musicQueueShuffled) {
      // Move only the requested upcoming occurrence. Preserve the relative
      // shuffled order of every other song and the actual playback history.
      final movedId = playbackQueueId(movedItem);
      final next = state.playQueue.toList();
      if (next.remove(movedId)) {
        final nextVisibleId = listToUpdate
            .skip(newItemIndex + 1)
            .map(playbackQueueId)
            .where(next.contains)
            .firstOrNull;
        final slot =
            nextVisibleId == null ? next.length : next.indexOf(nextVisibleId);
        next.insert(slot, movedId);
        emit(state.copyWith(playQueue: ListQueue.of(next)));
      }
    } else {
      generatePlayQueue();
    }
  }

  void playVideoNext(Video video) {
    if (state.videos.isEmpty) {
      playVideo([video]);
    } else {
      final existing = _videoSectionQueue
              .where((item) => playbackQueueId(item) == playbackQueueId(video))
              .firstOrNull ??
          _videoSectionQueue
              .where((item) => item.videoId == video.videoId)
              .firstOrNull;
      final videos = existing == null
          ? assignPlaybackQueueIds(
              [...state.videos, video.copyWith(queueEntryId: null)])
          : state.videos;
      final queueId = playbackQueueId(existing ?? videos.last);
      _musicMixGenerated.remove(queueId);
      _musicHistoryEntries.remove(queueId);
      if (_inMusicQueue) _musicShuffleAnchors.add(queueId);
      var playQueue = ListQueue<String>.from(state.playQueue)
        ..removeWhere((id) => id == queueId)
        ..addFirst(queueId);
      emit(state.copyWith(videos: videos, playQueue: playQueue));
    }
  }

  List<SponsorSegmentType> get _enabledSponsorTypes =>
      SponsorSegmentType.serviceEnabled(_profileDatabase)
          ? SponsorSegmentType.selectedCategories(_profileDatabase).toList()
          : [];

  void _clearSponsorPreparation() {
    _sponsorTimelineAdmitted = false;
    invalidateSponsorReplay();
    _sponsorMemory.clear();
    _sponsorPending.clear();
    _savedSponsors = null;
  }

  /// Begin the optional lookup before a route waits for video metadata.
  Future<List<SponsorSegment>> prepareSponsorSegments(String videoId) async {
    if (videoId.length != 11 || !_sponsorVideoId.hasMatch(videoId)) return [];
    try {
      return await _loadSponsorSegments(videoId, _enabledSponsorTypes);
    } catch (error) {
      log.fine('SponsorBlock preparation unavailable', error);
      return [];
    }
  }

  String _sponsorCacheKey(String videoId, List<SponsorSegmentType> types) =>
      '${_profileDatabase.profileId}:${identityHashCode(service)}:$videoId:'
      '${types.map((type) => type.index).join(',')}';

  Future<List<SponsorSegment>> _loadSponsorSegments(
      String videoId, List<SponsorSegmentType> types) async {
    if (isLocalMusicPlaybackId(videoId) ||
        types.isEmpty ||
        isClosed ||
        _isDisposing ||
        _switchingProfile ||
        NetworkProxy.instance.isChanging) {
      return [];
    }
    final profile = _profileDatabase.profileId;
    final proxy = NetworkProxy.instance.config;
    final api = service;
    final key = _sponsorCacheKey(videoId, types);
    final cached = _sponsorMemory.remove(key);
    if (cached != null && cached.expires.isAfter(DateTime.now())) {
      _sponsorMemory[key] = cached;
      return cached.segments;
    }
    final existing = _sponsorPending[key];
    if (existing != null) return existing;
    if (_sponsorPending.length >= 32) return [];
    late final Future<List<SponsorSegment>> loading;
    loading = Future<List<SponsorSegment>>.sync(
            () => api.getSponsorSegments(videoId, types))
        .timeout(const Duration(seconds: 3))
        .then((segments) {
      if (!isClosed &&
          !_isDisposing &&
          !_switchingProfile &&
          _profileDatabase.profileId == profile &&
          identical(NetworkProxy.instance.config, proxy) &&
          identical(_sponsorPending[key], loading)) {
        _sponsorMemory[key] = (
          expires: DateTime.now().add(const Duration(minutes: 30)),
          segments: List.unmodifiable(segments)
        );
        while (_sponsorMemory.length > 128) {
          _sponsorMemory.remove(_sponsorMemory.keys.first);
        }
      }
      return segments;
    }).catchError((Object error) {
      log.fine('SponsorBlock unavailable', error);
      return <SponsorSegment>[];
    }).whenComplete(() {
      if (identical(_sponsorPending[key], loading)) {
        _sponsorPending.remove(key);
      }
    });
    _sponsorPending[key] = loading;
    return loading;
  }

  Future<void> setSponsorBlock(
      {Future<List<SponsorSegment>>? prepared,
      List<SponsorSegmentType>? preparedTypes}) async {
    final generation = _videoSwitchGeneration;
    final request = ++_sponsorRequestGeneration;
    final queueId = state.currentQueueId;
    final offline = state.offlineCurrentlyPlaying;
    final online = state.currentlyPlaying;
    final videoId = online == null ? offline?.videoId : musicTimelineId(online);
    final types = _enabledSponsorTypes;
    List<SponsorSegment> segments = [];
    if (videoId != null &&
        types.isNotEmpty &&
        !state.hasEditedDownloadTimeline) {
      if (offline != null) {
        segments = offline.playbackSponsorSegments;
      } else if (online != null && online.explicitMusicDownload != null) {
        segments =
            _explicitDownload(online)?.playbackSponsorSegments ?? const [];
      } else if (CachedMusicPlayback.of(online) == null) {
        segments =
            await ((listEquals(types, preparedTypes) ? prepared : null) ??
                _loadSponsorSegments(videoId, types));
      }
    }
    if (!isClosed &&
        !_isDisposing &&
        !_switchingProfile &&
        generation == _videoSwitchGeneration &&
        request == _sponsorRequestGeneration &&
        state.currentQueueId == queueId &&
        listEquals(types, _enabledSponsorTypes)) {
      final remote = _sponsorIntervals(segments, types);
      final saved = _savedSponsors;
      final next = remote.isEmpty &&
              saved != null &&
              saved.queueId == queueId &&
              online?.playbackSourceId is! MusicAlternateUpload
          ? _sponsorIntervals(saved.segments, types)
          : remote;
      final notice = _sponsorSkipNotice.value;
      if (notice != null && !_hasSponsorInterval(next, notice)) {
        invalidateSponsorReplay();
      }
      final initial = _initialSponsorSkip;
      if (initial != null) {
        _initialSponsorSkip = next
            .where((item) =>
                item.first == initial.first && item.last == initial.last)
            .firstOrNull;
      }
      _sponsorTimelineAdmitted = true;
      emit(state.copyWith(sponsorSegments: next));
    }
  }

  List<_SponsorInterval> _sponsorIntervals(
      List<SponsorSegment> segments, List<SponsorSegmentType> types,
      {int? videoLength}) {
    final length = videoLength ??
        state.currentlyPlaying?.lengthSeconds ??
        state.offlineCurrentlyPlaying?.lengthSeconds ??
        0;
    final intervals = <_SponsorInterval>[];
    for (final segment in segments) {
      if (segment.actionType != 'skip' ||
          !types.contains(segment.category) ||
          segment.segment.length != 2) {
        continue;
      }
      final start = segment.segment[0];
      final end = segment.segment[1];
      if (!start.isFinite ||
          !end.isFinite ||
          start < 0 ||
          end <= start ||
          (length > 0 && start >= length)) {
        continue;
      }
      final boundedEnd = length > 0 ? end.clamp(0, length) : end;
      final startMs = start * 1000;
      final endMs = boundedEnd * 1000;
      if (!startMs.isFinite || !endMs.isFinite || endMs > maxInt) continue;
      final interval =
          _SponsorInterval(startMs.round(), endMs.round(), [segment.category]);
      if (interval.last > interval.first) intervals.add(interval);
    }
    intervals.sort((a, b) => a.first.compareTo(b.first));
    final merged = <_SponsorInterval>[];
    for (final interval in intervals) {
      if (merged.isEmpty || interval.first > merged.last.last) {
        merged.add(interval);
      } else {
        final previous = merged.last;
        merged[merged.length - 1] = _SponsorInterval(
            previous.first,
            math.max(previous.last, interval.last),
            {...previous.categories, ...interval.categories});
      }
    }
    return merged;
  }

  int? _sponsorDecoderGeneration;

  /// Retire samples from the previous decoder. An opening SponsorBlock skip
  /// survives the first mount, but a quality change or retry retires it.
  void beginDecoderPlaybackSource() {
    _retireDecoderPosition();
    if (_sponsorDecoderGeneration == _videoSwitchGeneration) {
      invalidateSponsorReplay();
    }
    _sponsorDecoderGeneration = _videoSwitchGeneration;
  }

  void invalidateSponsorReplay() {
    _sponsorTransportRevision++;
    _initialSponsorSkip = null;
    _replayingSponsor = null;
    _awaitingSponsorSeek = null;
    _sponsorSkipFloorMs = 0;
    _sponsorRewind = null;
    _sponsorSkipNotice.value = null;
  }

  bool _hasSponsorInterval(
          List<Pair<int>> intervals, SponsorSkipNotice notice) =>
      intervals.any((item) =>
          item.first == notice.startMs &&
          item.last == notice.endMs &&
          (item is! _SponsorInterval ||
              setEquals(item.categories.toSet(), notice.categories.toSet())));

  bool _canSeekSponsor(int endMs) =>
      !isClosed &&
      !_isDisposing &&
      !_switchingProfile &&
      !_backendSwitchPending &&
      _sponsorTimelineAdmitted &&
      SponsorSegmentType.serviceEnabled(_profileDatabase) &&
      !state.isClosing &&
      !const {MediaState.completed, MediaState.error}
          .contains(playbackStatus) &&
      state.currentQueueId != null &&
      state.currentlyPlaying?.liveNow != true &&
      state.currentlyPlaying?.isUpcoming != true &&
      !state.hasEditedDownloadTimeline &&
      canSeekCurrentMedia &&
      endMs <= _seekLimit.inMilliseconds;

  void _reportSponsorSkip(Pair<int> interval) {
    _sponsorSkipFloorMs = interval.last;
    final notice = SponsorSkipNotice(
      startMs: interval.first,
      endMs: interval.last,
      categories: interval is _SponsorInterval ? interval.categories : const [],
      canReplay: _canSeekSponsor(interval.last),
      createdAt: DateTime.now(),
    );
    _sponsorSkipNotice.value = notice;
    emit(state.copyWith(
        mediaEvent: MediaEvent(
            state: MediaState.playing,
            type: MediaEventType.sponsorSkipped,
            value: notice)));
  }

  void _trackSponsorRewind(int fromMs, int positionMs) {
    final timer = _sponsorRewind?.elapsed ?? (Stopwatch()..start());
    _sponsorRewind = positionMs < fromMs
        ? (fromMs: fromMs, confirmedMs: positionMs, elapsed: timer..reset())
        : null;
  }

  void _applySponsorSkip(int positionMs) {
    if (!_sponsorTimelineAdmitted ||
        !SponsorSegmentType.serviceEnabled(_profileDatabase)) {
      return;
    }
    final next = state.sponsorSegments
        .where((item) => item.first <= positionMs && positionMs < item.last)
        .firstOrNull;
    final rewind = _sponsorRewind;
    if (rewind != null && positionMs > rewind.confirmedMs) {
      // After a backward seek an old sample may still land in a later sponsor
      // interval. Allow the elapsed time plus one regular progress tick.
      final reachable = rewind.confirmedMs +
          (rewind.elapsed.elapsedMilliseconds +
                  Duration.millisecondsPerSecond) *
              math.max(1.0, state.speed);
      if ((next?.first ?? positionMs) > reachable) return;
      _trackSponsorRewind(rewind.fromMs, positionMs);
    }
    final replay = _replayingSponsor;
    if (replay != null) {
      if (positionMs >= replay.startMs && positionMs < replay.endMs) {
        // Audio publishes the target optimistically before native seek
        // completion. Only an advancing sample confirms it actually landed.
        if (positionMs > replay.startMs) _awaitingSponsorSeek = null;
        return;
      }
      // Before the backward seek lands, a queued tick may still report the
      // forward skip destination. Keep the override inside its own interval.
      if (_awaitingSponsorSeek == null ||
          _awaitingSponsorSeek!.elapsed > const Duration(seconds: 2)) {
        _replayingSponsor = null;
        _awaitingSponsorSeek = null;
      }
    }
    final initial = _initialSponsorSkip;
    if (initial != null && positionMs >= initial.last) {
      _initialSponsorSkip = null;
      if (state.sponsorSegments.any(
          (item) => item.first == initial.first && item.last == initial.last)) {
        _reportSponsorSkip(initial);
      }
    }
    if (next == null || !_canSeekSponsor(next.last)) return;
    // Late progress from an already skipped passage must not reissue a seek
    // or jump back from a later interval. A user seek or new source resets it.
    if (next.last <= _sponsorSkipFloorMs) return;
    final rewindFrom = _sponsorRewind?.fromMs;
    invalidateSponsorReplay();
    final revision = _sponsorTransportRevision;
    _seek(Duration(milliseconds: next.last),
        sponsorTransport: true,
        canExecute: () =>
            revision == _sponsorTransportRevision &&
            _canSeekSponsor(next.last));
    _reportSponsorSkip(next);
    if (rewindFrom != null) _trackSponsorRewind(rewindFrom, next.last);
  }

  void dismissSponsorSkipNotice(SponsorSkipNotice notice) {
    if (identical(notice, _sponsorSkipNotice.value)) {
      _sponsorSkipNotice.value = null;
    }
  }

  bool playSponsorOnce(SponsorSkipNotice notice) {
    if (!identical(notice, _sponsorSkipNotice.value)) return false;
    if (!notice.canReplay ||
        !_canSeekSponsor(notice.endMs) ||
        !_hasSponsorInterval(state.sponsorSegments, notice)) {
      invalidateSponsorReplay();
      return false;
    }
    invalidateSponsorReplay();
    _replayingSponsor = notice;
    _sponsorSkipFloorMs = notice.endMs;
    _awaitingSponsorSeek = Stopwatch()..start();
    final revision = _sponsorTransportRevision;
    bool current() =>
        revision == _sponsorTransportRevision && _canSeekSponsor(notice.endMs);
    _seek(Duration(milliseconds: notice.startMs),
        sponsorTransport: true, canExecute: current);
    _play(canExecute: current);
    return true;
  }

  /// Add late Details metadata to the matching saved file and active player.
  Future<void> rememberWatchDownloadChapters(
      Video metadata, DownloadedVideo expected) async {
    final library = _profileDatabase;
    try {
      await backfillLegacyDownloadChapters(library, metadata,
          expected: expected);
      final current = state.currentlyPlaying;
      if (state.isAudio ||
          current == null ||
          current.chapters.isNotEmpty ||
          !identical(library, _profileDatabase) ||
          !_currentPlaybackSource(current)) {
        return;
      }
      final mounted = admittedMusicDownload(current);
      if (mounted == null || !expected.hasSameChapterSource(mounted)) return;
      final saved = library.getDownloadByVideoId(expected.videoId);
      final chapters = saved?.chapters;
      if (saved != null &&
          chapters != null &&
          chapters.isNotEmpty &&
          expected.hasSameChapterSource(saved)) {
        emit(state.copyWith(
            currentlyPlaying: current.copyWith(chapters: chapters)));
      }
    } catch (error) {
      log.fine('Could not save download chapters (${error.runtimeType})');
    }
  }

  // Description parsing is independent of the playhead. Scope it to the
  // immutable response so new metadata for the same video takes effect.
  final _onlineChapters =
      Expando<({Duration duration, List<VideoChapter> chapters})>();

  List<VideoChapter> get watchChapters {
    if (state.isAudio) return const [];
    final offline = state.offlineCurrentlyPlaying;
    if (offline != null) {
      return offline.audioOnly ? const [] : offline.chapters ?? const [];
    }
    final video = state.currentlyPlaying;
    if (video == null || video.liveNow == true || video.isUpcoming == true) {
      return const [];
    }
    if (video.downloadPlaybackOnly) {
      final saved = admittedMusicDownload(video);
      return saved == null ? const [] : saved.chapters ?? video.chapters;
    }
    final end = duration;
    if (end <= Duration.zero) return const [];
    final cached = _onlineChapters[video];
    if (cached != null && cached.duration == end) return cached.chapters;
    final chapters = List<VideoChapter>.unmodifiable(video.chaptersFor(end));
    _onlineChapters[video] = (duration: end, chapters: chapters);
    return chapters;
  }

  bool get _canSeekWatchChapters =>
      !state.isMini &&
      !state.isPip &&
      !state.isHidden &&
      !state.isClosing &&
      state.backendRecovery == null &&
      state.mediaEvent.state != MediaState.error &&
      canSeekCurrentMedia;

  bool get canOpenWatchChapters =>
      _canSeekWatchChapters && watchChapters.isNotEmpty;

  bool canUseWatchChapters(List<VideoChapter> displayed) {
    if (!_canSeekWatchChapters || displayed.isEmpty) return false;
    final current = watchChapters;
    return current == displayed || listEquals(current, displayed);
  }

  bool get canOpenOfflineChapters =>
      state.offlineCurrentlyPlaying != null && canOpenWatchChapters;

  ({VideoChapter? previous, VideoChapter? next}) get fullscreenChapterTargets {
    if (!_canSeekWatchChapters ||
        (!isTv && state.fullScreenState != FullScreenState.fullScreen)) {
      return (previous: null, next: null);
    }

    final chapters = watchChapters;
    final position = state.position;
    final current = VideoChapter.activeIndexAt(chapters, position);
    // Match Flow: after three seconds, Previous restarts the current chapter.
    final previous = current <= 0 ||
            position - chapters[current].start > const Duration(seconds: 3)
        ? current
        : current - 1;
    final next = current + 1;
    return (
      previous: previous < 0 ? null : chapters[previous],
      next: next < chapters.length ? chapters[next] : null,
    );
  }

  bool skipFullscreenChapter({required bool forward}) {
    final targets = fullscreenChapterTargets;
    final chapter = forward ? targets.next : targets.previous;
    if (chapter == null) return false;
    seek(chapter.start);
    return true;
  }

  void seek(Duration position) => _seek(position);

  void seekWatchChapter(Duration position,
      {required bool Function() isCurrent}) {
    if (!_canSeekWatchChapters || !isCurrent()) return;
    _seek(position, canExecute: isCurrent);
  }

  Duration get _seekLimit {
    final preparer = manualMusicPreparer;
    return (preparer is AudioPlayerCubit
            ? preparer.mountedMusicWaveform?.duration
            : null) ??
        duration;
  }

  Duration get _lyricsWidgetSeekLimit {
    final offline = state.offlineCurrentlyPlaying;
    final track = localMusicTrackForPlayback(offline?.videoId);
    if (track != null &&
        track.uri == offline?.storageUri &&
        track.durationMs > 0) {
      return Duration(milliseconds: track.durationMs);
    }
    return duration;
  }

  bool _seekFromLyricsWidget(Duration position, bool Function() isCurrent) {
    final limit = _lyricsWidgetSeekLimit;
    if (!canSeekCurrentMedia ||
        position.isNegative ||
        position > limit ||
        !isCurrent()) {
      return false;
    }
    _seek(position, canExecute: isCurrent, seekLimit: limit);
    return true;
  }

  void _seek(Duration position,
      {bool Function()? canExecute,
      Duration? seekLimit,
      bool sponsorTransport = false}) {
    if (!canSeekCurrentMedia) return;
    final end = seekLimit ?? _seekLimit;
    if (position.isNegative || end.isNegative) {
      position = Duration.zero;
    } else if (position > end) {
      position = end;
    }
    final output = _activeWatchCast;
    if (output != null) {
      if (canExecute?.call() != false && !sponsorTransport) {
        output.seek(position);
      }
      return;
    }
    if (!sponsorTransport && canExecute?.call() != false) {
      _completedPlaybackGeneration = null;
      _saveWatchSync(position, force: true);
    }
    _prepareSeek(position, sponsorTransport: sponsorTransport);
    _pendingDecoderSeek = (
      generation: _progressGeneration,
      position: position,
      canExecute: canExecute,
    );
    emit(state.copyWith(
        position: position,
        mediaCommand: MediaCommand(MediaCommandType.seek,
            value: position, canExecute: canExecute)));
  }

  /// Publish a seek already applied by the video decoder during a rewind hold.
  void reportVideoRewindPosition(Duration position) {
    if (isClosed || state.isClosing || state.isAudio) return;
    _prepareSeek(position, sponsorTransport: false);
    emit(state.copyWith(position: position));
  }

  void _prepareSeek(Duration position, {required bool sponsorTransport}) {
    _retireDecoderPosition();
    _pendingDecoderSeek = null;
    if (!sponsorTransport) {
      _learningPlayback?.musicSkipEligible = false;
      invalidateSponsorReplay();
    }
    _clearVideoAutoplayCountdown();
    _clearMusicHandoff(endAudioWait: true);
    _interruptPlaybackClocks();
    _recoveryProgressPosition = null;
    if (!sponsorTransport) _sponsorSkipFloorMs = position.inMilliseconds;
    if (position < state.position) {
      _trackSponsorRewind(
          state.position.inMilliseconds, position.inMilliseconds);
    }
  }

  void fastForward() {
    if (!canSeekCurrentMedia) return;
    var newPosition = (_activeWatchCast?.position ?? state.position) +
        Duration(seconds: state.forwardStep);
    seek(newPosition);
    log.info('fast forward $newPosition - step: ${state.forwardStep}');
    emit(state.copyWith(
      totalFastForward: state.totalFastForward + state.forwardStep,
      forwardStep: (state.forwardStep *
              (settings.state.skipExponentially ? stepMultiplier : 1))
          .floor(),
    ));
    _debounce('fast-forward-step', const Duration(seconds: 1), () {
      emit(state.copyWith(
        forwardStep: settings.state.skipStep,
        totalFastForward: 0,
      ));
    });
  }

  void rewind() {
    if (!canSeekCurrentMedia) return;
    seek((_activeWatchCast?.position ?? state.position) -
        Duration(seconds: state.rewindStep));
    emit(state.copyWith(
      totalRewind: state.totalRewind + state.rewindStep,
      rewindStep: (state.rewindStep *
              (settings.state.skipExponentially ? stepMultiplier : 1))
          .floor(),
    ));
    _debounce('fast-rewind-step', const Duration(seconds: 1), () {
      emit(state.copyWith(
        rewindStep: settings.state.skipStep,
        totalRewind: 0,
      ));
    });
  }

  Future<MediaItem?> getMediaItem(int index) async {
    final profile = db.profileId;
    if (state.videos.isNotEmpty) {
      final e = state.videos[index];
      final playing = state.currentlyPlaying;
      final source = playing != null &&
              playing.videoId == e.videoId &&
              playbackQueueId(playing) == playbackQueueId(e)
          ? playing
          : e;
      final music = source.musicMetadata ?? e.musicMetadata;
      Uri? artwork;
      Map<String, String>? artworkHeaders;
      final device = isLocalMusicPlaybackId(source.videoId);
      if (device) {
        final track = localMusicTrackForPlayback(source.videoId);
        if (track == null) return null;
        final path = track.artPath;
        if (path != null) artwork = Uri.file(path);
      } else if (source.explicitMusicDownload != null) {
        final local = _explicitDownload(source);
        if (local?.profileId != profile) return null;
        artwork = (await local?.existingSongArtwork)?.uri;
      } else if (music != null &&
          source.downloadPlaybackOnly &&
          !isAutomaticMusicFile(source)) {
        final local = admittedMusicDownload(source);
        if (local?.profileId == profile) {
          artwork = (await local?.existingSongArtwork)?.uri;
        }
      } else {
        final connection = source.playbackConnection ??
            source.backendPlayback ??
            e.playbackConnection ??
            e.backendPlayback;
        final binding = source.watchSource ?? e.watchSource;
        final scoped = connection?.activityRoute != null;
        final sharedBackup = connection?.isInstanceFallback == true &&
            connection?.server.profileId != db.profileId;
        final Server? owner;
        if (connection != null) {
          owner = scoped && !connection.isAdmitted(db)
              ? null
              : sharedBackup
                  ? db.getAccount(connection.preferredServer.accountId)
                  : connection.server;
        } else if (binding != null) {
          owner = binding.resolve(db);
        } else {
          owner = music == null
              ? null
              : ActivityInstanceRoute.primaryFor(
                  db, InstanceActivity.music, settings.appCubit.state.server);
        }
        final images = music == null
            ? e.videoThumbnails
            : displaySongThumbnails(
                e.videoId,
                music.thumbnails,
                [
                  ...source.videoThumbnails,
                  if (!identical(source, e)) ...e.videoThumbnails,
                ],
                artTrack: music.isArtTrack || source.isStockArtTrack,
                instanceUrl: owner?.url ?? settings.appCubit.state.server?.url);
        final thumbnail = music == null
            ? ImageObject.getBestThumbnail(images)?.url
            : ImageObject.getThumbnailUrlsForSize(images,
                    width: 256, height: 256)
                .firstOrNull;
        // MPRIS publishes artwork URLs on the session bus. Only expose files.
        if ((kIsWeb || defaultTargetPlatform != TargetPlatform.linux) &&
            thumbnail != null &&
            thumbnail.isNotEmpty &&
            (owner != null || !scoped && binding == null)) {
          final server = owner ?? await db.getCurrentlySelectedServer();
          final url = invidiousImageUrl(thumbnail, server);
          if (url != null) {
            artwork = Uri.tryParse(url);
            artworkHeaders = server.headersForUrl(url);
          }
        }
      }
      final seconds = source.lengthSeconds ?? e.lengthSeconds;
      final display = source.soundingMusicVersion.musicMetadata ?? music;
      return MediaItem(
          id: device || e.explicitMusicDownload != null
              ? playbackQueueId(e)
              : e.videoId,
          title: display?.title ?? e.title ?? '',
          artist: display?.artist ?? e.author,
          duration: _decoderDurationFor(e) ??
              (seconds != null && seconds > 0
                  ? Duration(seconds: seconds)
                  : null),
          album: display?.album ?? '',
          artUri: artwork,
          artHeaders: artworkHeaders);
    } else if (state.offlineVideos.isNotEmpty) {
      final e = state.offlineVideos[index];
      if (e.musicMetadata != null && e.profileId != profile) return null;
      if (isLocalMusicPlaybackId(e.videoId)) {
        final track = _authorizedLocalTrack(e.videoId);
        if (track == null) return null;
        return _localMediaItem(e, track);
      }
      final artwork = e.musicMetadata == null
          ? Uri.file(await e.thumbnailPath)
          : (await e.existingSongArtwork)?.uri;
      return MediaItem(
          id: playbackQueueId(e),
          title: e.musicMetadata?.title ?? e.title,
          artist: e.musicMetadata?.artist ?? e.author,
          duration:
              _decoderDurationFor(e) ?? Duration(seconds: e.lengthSeconds),
          album: e.musicMetadata?.album ?? '',
          artUri: artwork);
    }
    return null;
  }

  MediaItem _localMediaItem(DownloadedVideo entry, LocalMusicTrack track) =>
      MediaItem(
          id: entry.videoId,
          title: track.title,
          artist: track.artist,
          album: track.album,
          duration: _decoderDurationFor(entry) ??
              localMusicCueDuration(track) ??
              (track.durationMs > 0
                  ? Duration(milliseconds: track.durationMs)
                  : Duration(seconds: entry.lengthSeconds)),
          artUri: DeviceMusicArtworkPreferences.loadsCovers(_profileDatabase) &&
                  track.artPath != null
              ? Uri.file(track.artPath!)
              : null);

  /// The document provider can omit duration tags on an otherwise seekable
  /// audio file. Publish the decoder's duration only for the admitted song.
  void reportMusicContentAdvisory({
    required String queueId,
    required int generation,
    required MusicContentAdvisory? advisory,
  }) {
    if (isClosed ||
        _isDisposing ||
        _sessionTransitionPending ||
        state.isClosing ||
        !state.isAudio ||
        state.currentQueueId != queueId ||
        backendPlaybackGeneration != generation) {
      return;
    }
    _musicContentAdvisory.value = advisory == null
        ? null
        : (queueId: queueId, generation: generation, advisory: advisory);
  }

  void reportLocalMusicDuration(String id, Duration duration) {
    final track = _authorizedLocalTrack(id);
    final current = state.offlineCurrentlyPlaying;
    if (isClosed ||
        _switchingProfile ||
        state.isClosing ||
        track == null ||
        track.durationMs > 0 ||
        current == null ||
        current.videoId != id ||
        current.lengthSeconds > 0 ||
        duration <= Duration.zero) {
      return;
    }
    final seconds = (duration.inMilliseconds + 999) ~/ 1000;
    final updated = current.copyWith(lengthSeconds: seconds);
    emit(state.copyWith(offlineCurrentlyPlaying: updated, offlineVideos: [
      for (final entry in state.offlineVideos)
        if (entry.videoId == id) updated else entry
    ]));
    final handler = _mediaSessionHandler;
    final item = handler?.mediaItem.value;
    if (_sessionOwner == this && item != null && item.id == id) {
      handler!.mediaItem
          .add(item.copyWith(duration: Duration(seconds: seconds)));
    }
  }

  void setSpeed(double d) {
    _musicListeningPlayback?.clock.interrupt();
    emit(state.copyWith(
        speed: d,
        mediaCommand: MediaCommand(MediaCommandType.speed, value: d)));
  }

  /// A standby decoder can preview an incoming song before it becomes active.
  ({double speed, int pitch}) playbackTuningFor(IdedVideo entry,
      {bool preview = false}) {
    final source = (
      id: entry.videoId,
      music: state.isAudio && _isMusicEntry(entry),
      live: entry is Video && entry.liveNow == true,
    );
    if (_tuningSource == source) {
      return (speed: state.speed, pitch: state.pitchSemitones);
    }
    final remember = !source.live && settings.state.rememberPlayBackSpeed;
    final speed =
        remember ? settings.state.playbackSpeed(music: source.music) : 1.0;
    final pitch =
        remember && !kIsWeb && defaultTargetPlatform == TargetPlatform.android
            ? settings.state.playbackPitch(music: source.music)
            : 0;
    if (!preview) {
      _tuningSource = source;
      emit(state.copyWith(speed: speed, pitchSemitones: pitch));
    }
    return (speed: speed, pitch: pitch);
  }

  void rememberPlaybackTuning(IdedVideo? entry, {double? speed, int? pitch}) {
    if (entry == null || entry is Video && entry.liveNow == true) return;
    final music = state.isAudio && _isMusicEntry(entry);
    void save(Future<void> write) {
      unawaited(write.catchError((Object error, StackTrace stack) {
        log.warning('Could not save playback speed or pitch', error, stack);
      }));
    }

    if (speed != null) save(settings.setLastSpeed(speed, music: music));
    if (pitch != null) save(settings.setLastPitch(pitch, music: music));
  }

  void setPitchSemitones(int semitones) {
    final pitch = clampPitchSemitones(semitones);
    emit(state.copyWith(
        pitchSemitones: pitch,
        mediaCommand: MediaCommand(MediaCommandType.pitch, value: pitch)));
  }

  void _exitFullscreenIfNeeded() {
    if (state.fullScreenState == FullScreenState.fullScreen) {
      setFullScreen(FullScreenState.notFullScreen);
    }
  }

  void setFullScreen(FullScreenState fsState, {bool fromSwipe = false}) {
    _requestedPortraitFullscreen = fsState == FullScreenState.fullScreen &&
        state.orientation == Orientation.portrait &&
        !state.isAudio;
    _applyFullScreen(fsState, fromSwipe: fromSwipe);
  }

  void _applyFullScreen(FullScreenState fsState, {bool fromSwipe = false}) {
    if (state.fullScreenState == fsState) return;
    emit(state.copyWith(
        fullScreenState: fsState,
        mediaCommand: fsState == FullScreenState.notFullScreen
            ? MediaCommand(MediaCommandType.exitFullScreen)
            : MediaCommand<bool>(MediaCommandType.enterFullScreen,
                value: fromSwipe ? true : null),
        mediaEvent: MediaEvent(
            state: state.mediaEvent.state,
            type: MediaEventType.fullScreenChanged,
            value: fsState)));

    switch (fsState) {
      case FullScreenState.fullScreen:
        SystemChrome.setEnabledSystemUIMode(SystemUiMode.manual, overlays: []);
        if (settings.state.forceLandscapeFullScreen && state.aspectRatio > 1) {
          SystemChrome.setPreferredOrientations([
            DeviceOrientation.landscapeLeft,
          ]);
        }
        break;
      default:
        SystemChrome.setEnabledSystemUIMode(SystemUiMode.manual,
            overlays: SystemUiOverlay.values);
        SystemChrome.setPreferredOrientations([]);
        SystemChrome.setSystemUIOverlayStyle(const SystemUiOverlayStyle());
    }
  }

  Future<void> enterPip() async {
    if (_pip == null || !state.hasVideo || state.isAudio) return;
    try {
      if (!await SimplePip.isPipAvailable || isClosed) return;
      await _pip!.enterPipMode(
        aspectRatio: ((_pipAspectRatio(state) * 1000).round(), 1000),
        autoEnter: _autoPipEnabled(state),
      );
    } on MissingPluginException {
      // PiP is optional on Android devices.
    } on PlatformException catch (error) {
      log.fine('Could not enter picture-in-picture', error);
    }
  }

  void setMuted(bool muted) {
    emit(state.copyWith(
        mediaCommand: MediaCommand(
            muted ? MediaCommandType.mute : MediaCommandType.unmute)));
  }

  ({
    String occurrence,
    int generation,
    bool audio,
    Duration value
  })? _decoderDuration;

  void reportMusicDecoderDuration(
          String occurrence, int generation, Duration? value) =>
      _reportDecoderDuration(occurrence, generation, value, audio: true);

  void reportVideoDecoderDuration(
          String occurrence, int generation, Duration? value) =>
      _reportDecoderDuration(occurrence, generation, value, audio: false);

  void _reportDecoderDuration(
      String occurrence, int generation, Duration? value,
      {required bool audio}) {
    final current = state.currentlyPlaying ?? state.offlineCurrentlyPlaying;
    if (isClosed ||
        _switchingProfile ||
        state.isClosing ||
        state.isAudio != audio ||
        generation != playbackPositionGeneration ||
        occurrence != state.currentQueueId ||
        current == null ||
        (audio && !_isMusicEntry(current)) ||
        (current is Video &&
            current.liveNow == true &&
            (audio || (value != null && value > Duration.zero)))) {
      return;
    }
    final previous = duration;
    _decoderDuration = value == null || (audio && value <= Duration.zero)
        ? null
        : (
            occurrence: occurrence,
            generation: generation,
            audio: audio,
            value: value.isNegative ? Duration.zero : value
          );
    final effective = duration;
    if (!audio && previous != effective) {
      setEvent(MediaEvent<Duration>(
          state:
              effective > Duration.zero ? MediaState.ready : MediaState.loading,
          type: MediaEventType.durationChanged,
          value: effective));
    }
    final skipped = _sponsorSkipNotice.value ?? _replayingSponsor;
    if (skipped != null && !_canSeekSponsor(skipped.endMs)) {
      invalidateSponsorReplay();
    }
    final handler = _mediaSessionHandler;
    final item = handler?.mediaItem.value;
    if (handler != null &&
        _sessionOwner == this &&
        item != null &&
        (item.id == occurrence || item.id == current.videoId) &&
        item.duration != effective) {
      handler.mediaItem.add(item.copyWith(duration: effective));
    }
  }

  Duration? _decoderDurationFor(IdedVideo entry) =>
      playbackQueueId(entry) == state.currentQueueId
          ? state.isAudio
              ? observedMusicDuration
              : duration
          : null;

  Duration? get observedMusicDuration =>
      state.isAudio ? _observedDecoderDuration : null;

  Duration? get _observedDecoderDuration {
    final observed = _decoderDuration;
    if (observed != null &&
        observed.audio == state.isAudio &&
        observed.generation == playbackPositionGeneration &&
        observed.occurrence == state.currentQueueId) {
      return observed.value;
    }
    return null;
  }

  Duration get duration {
    final observed = _observedDecoderDuration;
    if (state.isAudio && observed != null) return observed;
    final entry = state.currentlyPlaying ?? state.offlineCurrentlyPlaying;
    if (entry != null && isLocalMusicPlaybackId(entry.videoId)) {
      return _musicPassageDuration(entry);
    }
    final seconds = state.currentlyPlaying?.lengthSeconds ??
        state.offlineCurrentlyPlaying?.lengthSeconds;
    if (!state.isAudio && entry != null && (seconds == null || seconds <= 0)) {
      return observed ?? Duration.zero;
    }
    return Duration(seconds: seconds ?? 1);
  }

  double get progress {
    final length = duration.inMilliseconds;
    return length <= 0
        ? 0
        : (state.position.inMilliseconds / length).clamp(0.0, 1.0);
  }

  Duration? get _pendingModeSwitchSeek {
    final pending = _pendingDecoderSeek;
    if (pending != null &&
        pending.generation == _progressGeneration &&
        pending.canExecute?.call() != false) {
      return pending.position;
    }
    return null;
  }

  void _retireDecoderPosition() {
    _modeRequestRevision++;
    _latestDecoderPosition = null;
  }

  void _rememberDecoderPosition(Duration position) {
    _latestDecoderPosition = (
      generation: _progressGeneration,
      position: position,
      sampledAt: _decoderPositionClock.elapsed,
    );
  }

  Duration get _modeSwitchPosition {
    final seek = _pendingModeSwitchSeek;
    if (seek != null) return seek;
    final sample = _latestDecoderPosition;
    // Music polls native playback every two seconds. A delayed result can
    // arrive after progress has already published a newer position.
    if (sample != null &&
        sample.generation == _progressGeneration &&
        sample.position >= state.position &&
        _decoderPositionClock.elapsed - sample.sampledAt <
            const Duration(seconds: 3)) {
      return sample.position;
    }
    return state.position;
  }

  Future<void> requestAudioMode(bool value) async {
    final request = ++_modeRequestRevision;
    bool active() =>
        !isClosed && !_isDisposing && !_switchingProfile && !state.isClosing;
    if (!active() || value == state.isAudio || state.currentlyPlaying == null) {
      return;
    }
    final reader = value
        ? _watchPositionReader
        : runtimeAudioDecoder?.sampleMusicVideoPosition;
    if (reader != null && _pendingModeSwitchSeek == null) {
      final owner = _statusOwner(state);
      final generation = _progressGeneration;
      final intent = _transportIntentRevision;
      final selection = _musicSelectionRequestRevision;
      Duration? position;
      try {
        position = await reader().timeout(const Duration(milliseconds: 200));
      } on TimeoutException catch (error) {
        log.fine('Decoder position timed out during mode switch', error);
      } on PlatformException catch (error) {
        log.fine('Decoder unavailable during mode switch', error);
      }
      if (!active() ||
          request != _modeRequestRevision ||
          generation != _progressGeneration ||
          intent != _transportIntentRevision ||
          selection != _musicSelectionRequestRevision ||
          owner != _statusOwner(state)) {
        return;
      }
      final limit = _observedDecoderDuration ??
          Duration(seconds: state.currentlyPlaying?.lengthSeconds ?? 0);
      if (position != null &&
          position > _modeSwitchPosition &&
          (limit <= Duration.zero || position <= limit)) {
        _rememberDecoderPosition(position);
      }
    }
    switchAudio(value);
  }

  void switchAudio(bool value) {
    if (!value &&
        (isLocalMusicPlaybackId(state.currentlyPlaying?.videoId) ||
            state.currentlyPlaying?.playbackSourceId is MusicAlternateUpload)) {
      return;
    }
    if (state.currentlyPlaying != null &&
        (value || CachedMusicPlayback.of(state.currentlyPlaying) == null) &&
        !state.isClosing &&
        state.isAudio != value) {
      cancelPendingMusicSelection();
      final resumeVideo = !value &&
          _videoFocusActivationRequired &&
          state.isPlaying &&
          requestedPlaying;
      if (_playbackInterrupted &&
          _interruptionVideoGeneration == _videoSwitchGeneration) {
        _resumeReplacedAudioAfterInterruption =
            value && _audioInterruptionType == AudioInterruptionType.pause;
      }
      final startAt = _modeSwitchPosition;
      _progressGeneration++;
      // The replacement decoder reads its starting position when it mounts.
      videoDragCancelled();
      emit(state.copyWith(
          isAudio: value,
          startAt: startAt,
          position: startAt,
          bufferedPosition: Duration.zero));
      if (resumeVideo) play();
      if (_playlistReference != null) {
        unawaited(saveProgress(state.position.inSeconds));
      }
    }
  }

  void generatePlayQueue() => _generatePlayQueue(musicQueueShuffled);

  ListQueue<String> _upcomingQueueExcluding(Set<String> excluded,
      {required bool shuffled}) {
    final entries =
        state.videos.isNotEmpty ? state.videos : state.offlineVideos;
    final ids = entries
        .map(playbackQueueId)
        .where((id) => !excluded.contains(id))
        .toList();
    if (shuffled) ids.shuffle();
    return ListQueue.of(ids);
  }

  void _generatePlayQueue(bool shuffled, {bool? musicQueueShuffled}) {
    final played = state.playedVideos.toSet();
    final currentId = state.currentQueueId;
    if (currentId != null) played.add(currentId);
    emit(state.copyWith(
        playQueue: _upcomingQueueExcluding(played, shuffled: shuffled),
        musicQueueShuffled: musicQueueShuffled ?? state.musicQueueShuffled));
  }

  void onOrientationChange({bool rotated = false}) {
    // Music has its own responsive artwork/queue layout. Video fullscreen
    // would hide those controls when the phone turns or expands in landscape.
    final musicAudio = state.isAudio &&
        (state.currentlyPlaying?.musicMetadata ??
                state.offlineCurrentlyPlaying?.musicMetadata) !=
            null;
    if (musicAudio ||
        isTv ||
        state.isClosing ||
        state.isHidden ||
        state.isPip ||
        state.isMini) {
      return;
    }
    if (state.orientation == Orientation.landscape) {
      if (getDeviceType() == DeviceType.phone &&
          settings.state.fullscreenOnRotate) {
        _applyFullScreen(FullScreenState.fullScreen);
      }
    } else if (rotated && !state.isAudio && !_requestedPortraitFullscreen) {
      _exitFullscreenIfNeeded();
    }
  }

  void sleep(SleepTimer sleepTimer,
      {bool finishSong = false, bool fadeOut = false}) {
    _retireSleepFade();
    _sleepAtEndQueueId = null;
    _sleepDeadline = DateTime.now().add(sleepTimer.duration);
    _sleepFadeEnabled = fadeOut && _hasMountedMusicTrack;
    if (_sleepFadeEnabled && !finishSong) {
      _scheduleTimedSleepFade(sleepTimer.duration);
    }
    emit(state.copyWith(hasTimer: true, sleepTracksRemaining: null));

    _debounce(
      'video-sleep-timer',
      sleepTimer.duration,
      () {
        if (finishSong &&
            state.isPlaying &&
            intendsPlayback &&
            !_hasPendingMusicHandoff &&
            canSleepAfterTracks &&
            playbackStatus != MediaState.error) {
          _armSleepAtEndOfTrack(state.currentQueueId!,
              fadeOut: _sleepFadeEnabled);
          return;
        }
        if (!finishSong && _sleepFadeEnabled && _hasMountedMusicTrack) {
          _stopSleepFadeClock();
          _sleepFadeEnabled = false;
          _sleepFadePause = Object();
          _sleepTimerGain.value = 0;
          _clearSleepTimer();
        } else {
          cancelSleep();
        }
        pause();
        if (sleepTimer.stopVideo && !isClosed) {
          hide();
        }
      },
    );
  }

  /// Muzza's alternate sleep mode is tied to a real item transition or end,
  /// rather than a timer derived from playback position.
  void sleepAtEndOfTrack({bool fadeOut = false}) {
    final occurrence = state.currentQueueId;
    if (isClosed ||
        _isDisposing ||
        _switchingProfile ||
        state.isClosing ||
        state.isHidden ||
        !state.isAudio ||
        state.mediaEvent.state == MediaState.completed ||
        occurrence == null) {
      return;
    }
    _armSleepAtEndOfTrack(occurrence, fadeOut: fadeOut);
  }

  void _armSleepAtEndOfTrack(String occurrence, {required bool fadeOut}) {
    _retireSleepFade();
    _sleepFadeEnabled = fadeOut && _hasMountedMusicTrack;
    if (_sleepFadeEnabled) _captureSleepTrackFadeStart();
    _timers.remove('video-sleep-timer')?.cancel();
    _sleepDeadline = null;
    _sleepAtEndQueueId = occurrence;
    emit(state.copyWith(hasTimer: true, sleepTracksRemaining: null));
  }

  bool _pauseForSleepTrackChange(String nextQueueId) {
    final occurrence = _sleepAtEndQueueId;
    // Recovering the same occurrence keeps the timer even if its URL changes.
    if (occurrence == null || occurrence == nextQueueId) return false;
    cancelSleep();
    pause();
    return true;
  }

  bool get _hasMountedMusicTrack =>
      state.isAudio &&
      _isMusicEntry(state.currentlyPlaying ?? state.offlineCurrentlyPlaying) &&
      state.currentlyPlaying?.liveNow != true;

  bool get canSleepAfterTracks =>
      !isClosed &&
      !_isDisposing &&
      !_switchingProfile &&
      !state.isClosing &&
      !state.isHidden &&
      state.currentQueueId != null &&
      playbackStatus != MediaState.completed &&
      _hasMountedMusicTrack;

  /// Count each playback that reaches EOF, including repeats of the same
  /// occurrence. Manual navigation leaves the countdown armed.
  void sleepAfterTracks(int tracks, {bool fadeOut = false}) {
    if (tracks <= 0 || !canSleepAfterTracks) return;
    _retireSleepFade();
    _sleepFadeEnabled = fadeOut;
    if (_sleepFadeEnabled && tracks == 1) _captureSleepTrackFadeStart();
    _timers.remove('video-sleep-timer')?.cancel();
    _sleepDeadline = null;
    _sleepAtEndQueueId = null;
    emit(state.copyWith(hasTimer: true, sleepTracksRemaining: tracks));
  }

  bool _countFinishedSleepTrack() {
    final remaining = state.sleepTracksRemaining;
    if (remaining == null ||
        !_hasMountedMusicTrack ||
        playbackStatus == MediaState.completed) {
      return false;
    }
    if (remaining == 1) return true;
    emit(state.copyWith(sleepTracksRemaining: remaining - 1));
    return false;
  }

  Duration? get sleepRemaining {
    final remaining = _sleepAtEndQueueId != null
        ? duration - state.position
        : _sleepDeadline?.difference(DateTime.now());
    return remaining?.isNegative == true ? Duration.zero : remaining;
  }

  void cancelSleep() {
    _retireSleepFade();
    _clearSleepTimer();
  }

  void _clearSleepTimer() {
    _sleepAtEndQueueId = null;
    _sleepDeadline = null;
    emit(state.copyWith(hasTimer: false, sleepTracksRemaining: null));
    _timers.remove('video-sleep-timer')?.cancel();
  }

  void _scheduleTimedSleepFade(Duration duration) {
    if (duration <= Duration.zero) return;
    final span = duration < _sleepFadeWindow ? duration : _sleepFadeWindow;
    _debounce('music-sleep-fade', duration - span, () {
      _sleepFadeTicker = Timer.periodic(_sleepFadeInterval, (timer) {
        final elapsed = _sleepFadeInterval.inMicroseconds * timer.tick;
        _sleepTimerGain.value =
            (1 - elapsed / span.inMicroseconds).clamp(0.0, 1.0);
      });
    });
  }

  void _captureSleepTrackFadeStart() {
    final remaining = duration - state.position;
    if (remaining > Duration.zero) _sleepTrackFadeInitialRemaining = remaining;
  }

  /// The final counted track and the end-of-song timer use decoder time.
  void updateSleepTrackFade(
      Duration position, Duration duration, double speed) {
    if (!_sleepFadeEnabled ||
        _sleepDeadline != null ||
        !_hasMountedMusicTrack ||
        (_sleepAtEndQueueId != state.currentQueueId &&
            state.sleepTracksRemaining != 1) ||
        duration <= Duration.zero) {
      return;
    }
    final initialRemaining = _sleepTrackFadeInitialRemaining ?? duration;
    final span = math.min(initialRemaining.inMicroseconds,
        _sleepFadeWindow.inMicroseconds * speed);
    final remaining = (duration - position).inMicroseconds;
    _sleepTimerGain.value = (remaining / span).clamp(0.0, 1.0);
  }

  /// Keep the decoder at zero until its pause has reached the platform.
  VoidCallback? get completeSleepFadePause {
    final pending = _sleepFadePause;
    if (pending == null) return null;
    return () {
      if (identical(pending, _sleepFadePause)) _retireSleepFade();
    };
  }

  void _stopSleepFadeClock() {
    _timers.remove('music-sleep-fade')?.cancel();
    _sleepFadeTicker?.cancel();
    _sleepFadeTicker = null;
  }

  void _retireSleepFade() {
    _stopSleepFadeClock();
    _sleepFadeEnabled = false;
    _sleepTrackFadeInitialRemaining = null;
    _sleepFadePause = null;
    _sleepTimerGain.value = 1;
  }

  void _debounce(String name, Duration delay, VoidCallback callback) {
    if (_isDisposing || isClosed) return;
    _timers.remove(name)?.cancel();
    _timers[name] = Timer(delay, () {
      _timers.remove(name);
      if (!_isDisposing && !isClosed) callback();
    });
  }
}

@freezed
sealed class PlayerState with _$PlayerState {
  const factory PlayerState(
      {
      // player display properties
      @Default(true) bool isMini,
      @Default(false) bool hasTimer,
      int? sleepTracksRemaining,
      double? top,
      @Default(false) bool isDragging,
      @Default(0) int selectedFullScreenIndex,
      @Default(true) bool isHidden,
      @Default(false) bool isClosing,
      @Default(0) double dragDistance,
      @Default(false) bool showMiniPlaceholder,
      @Default(true) bool dragStartMini,
      @Default(targetHeight) double height,
      @Default(FullScreenState.notFullScreen) FullScreenState fullScreenState,
      @Default(false) bool muted,
      @Default(16 / 9) double aspectRatio,

      // videos to play
      Video? currentlyPlaying,
      BackendPlayback? requestedBackend,
      BackendRecovery? backendRecovery,
      @Default(false) bool recoveringPlayback,
      DownloadedVideo? offlineCurrentlyPlaying,
      @Default([]) List<Video> videos,
      @Default([]) List<DownloadedVideo> offlineVideos,

      // playlist controls
      @Default([]) List<String> playedVideos,
      required ListQueue<String> playQueue,
      bool? musicQueueShuffled,
      @Default(false) bool isAudio,

      // playing video data
      @Default(false) bool isPip,
      @Default(Offset.zero) Offset offset,
      Duration? startAt,
      @Default(Duration.zero) Duration position,
      @Default(Duration.zero) Duration bufferedPosition,
      @Default(false) bool isPlaying,
      @Default(1.0) double speed,
      @Default(0) int pitchSemitones,

      // events
      // command we send down the stack, namely video / audio player
      MediaCommand? mediaCommand,

      // events we receive from bottom of stack
      @Default(MediaEvent(state: MediaState.idle)) MediaEvent mediaEvent,

      // sponsor block variables
      @Default([]) List<Pair<int>> sponsorSegments,
      @Default(Pair(0, 0)) Pair<int> nextSegment,

      // step in seconds when fast forawrd or fast rewind
      @Default(defaultStep) int forwardStep,
      @Default(defaultStep) rewindStep,
      @Default(0) int totalFastForward,
      @Default(0) totalRewind,
      @Default(Orientation.portrait) Orientation orientation}) = _PlayerState;

  bool get hasVideo =>
      currentlyPlaying != null || offlineCurrentlyPlaying != null;

  bool get hasEditedDownloadTimeline =>
      _hasEditedDownloadTimeline(currentlyPlaying, offlineCurrentlyPlaying);

  bool get hasQueue => offlineVideos.length > 1 || videos.length > 1;

  String? get currentQueueId {
    final video = currentlyPlaying ?? offlineCurrentlyPlaying;
    return video == null ? null : playbackQueueId(video);
  }

  const PlayerState._();

//
  static PlayerState init(List<Video>? videos) {
    return PlayerState(
        videos: assignPlaybackQueueIds(videos ?? []),
        playQueue: ListQueue.from([]));
  }
}
