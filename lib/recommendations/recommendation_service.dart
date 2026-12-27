import 'dart:async';
import 'dart:convert';

import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:logging/logging.dart';

import '../content_filter/community_filter.dart';
import '../globals.dart' as globals;
import '../music/models/music_track.dart';
import '../music/services/music_catalog_service.dart' show musicExploreGenres;
import '../music/services/music_online_recents.dart';
import '../music/services/music_video_match.dart';
import '../playlists/models/playlist_reference.dart';
import '../settings/models/db/settings.dart';
import '../settings/models/db/video_filter.dart';
import '../utils/interfaces/db.dart';
import '../videos/models/db/progress.dart' show musicHistoryPrivacyRevision;
import '../videos/models/video.dart';
import 'music_learning_replay.dart';
import 'music_playlist_recommendation_exclusions.dart';
import 'playback_checkpoint.dart';
import 'recommendation_models.dart';
import 'recommendation_snapshot.dart';

export 'playback_checkpoint.dart' show MusicPlaybackSource;
export 'music_learning_replay.dart'
    show IgnoredMusicSong, MusicLearningRecording;
export 'recommendation_models.dart';

part 'music_dismissal.dart';
part 'music_recommendation_learning.dart';
part 'recommendation_variety.dart';

typedef RecommendationBridge = Future<Map<String, dynamic>> Function(
    Map<String, Object?> request);
typedef UndoMusicDismissal = Future<bool> Function();

/// Dart owns durable state and every network operation. The native Flow cores
/// receive bounded metadata batches and return a new, network-free snapshot.
class RecommendationService extends ChangeNotifier {
  RecommendationService._(IDbClient database, this.profileId,
      {RecommendationBridge? bridge,
      DateTime Function()? clock,
      bool Function()? isCurrent})
      : _root = database,
        _database = database.forProfile(profileId),
        _bridge = bridge ?? _nativeEvaluate,
        _clock = clock ?? DateTime.now,
        _extraCurrent = isCurrent {
    try {
      _globalOwner = identical(database, globals.db) ? database : null;
    } on Error {
      // Unit tests may construct a private database before global app startup.
    }
  }

  static final _owners = Expando<Map<String, RecommendationService>>();
  static final _live = <RecommendationService>{};
  static int _sessionGeneration = 0;
  static const _channel = MethodChannel('videre/recommendations');
  static final _log = Logger('RecommendationService');

  factory RecommendationService.forProfile(
      IDbClient database, String profileId) {
    final service = (_owners[database] ??= {}).putIfAbsent(
        profileId, () => RecommendationService._(database, profileId));
    _live.add(service);
    return service;
  }

  factory RecommendationService.forCurrentProfile() =>
      RecommendationService.forProfile(globals.db, globals.db.profileId);

  @visibleForTesting
  factory RecommendationService.forTesting(IDbClient database,
      {required RecommendationBridge bridge,
      DateTime Function()? clock,
      bool Function()? isCurrent}) {
    final service = RecommendationService._(database, database.profileId,
        bridge: bridge, clock: clock, isCurrent: isCurrent);
    _live.add(service);
    return service;
  }

  final IDbClient _root;
  final IDbClient _database;
  final String profileId;
  final RecommendationBridge _bridge;
  final DateTime Function() _clock;
  final bool Function()? _extraCurrent;
  IDbClient? _globalOwner;
  Future<void>? _pending;
  final _generations = <RecommendationDomain, int>{};
  final _sessionContexts = <RecommendationDomain, Map<String, dynamic>>{};
  final _decoded = <RecommendationDomain, (String, RecommendationSnapshot)>{};
  bool _disposed = false;
  bool _restoring = false;
  int? _recoveredSession;
  int _feedbackSequence = 0;
  Object? _latestMusicDismissal;
  int _musicDismissalRevision = 0;
  int _videoFeedbackRevision = 0;
  int _passiveVideoRevision = 0;
  final _interestsRevisions = <RecommendationDomain, int>{};
  final _pendingLearningChanges = <RecommendationDomain, int>{};

  Listenable get changes => this;

  /// Lets a rendered shelf update eligibility without replacing its order.
  int get musicDismissalRevision => _musicDismissalRevision;

  /// Explicit video feedback can change which cards the native ranker admits.
  int get videoFeedbackRevision => _videoFeedbackRevision;

  /// Passive learning refreshes a warm rank without reordering visible cards.
  int get videoRankingRevision =>
      _videoFeedbackRevision + _passiveVideoRevision;

  int get videoInterestsRevision =>
      interestsRevision(RecommendationDomain.video);

  int interestsRevision(RecommendationDomain domain) =>
      _interestsRevisions[domain] ?? 0;

  void _musicLearningChanged() {
    _interestsRevisions[_music] = interestsRevision(_music) + 1;
    notifyListeners();
  }

  /// Call after finalizing the outgoing playback session. Already-running
  /// native calls may finish, but their old result can no longer be committed.
  static void invalidateSession() {
    _sessionGeneration++;
    for (final service in _live) {
      service._clearSession();
    }
  }

  void _clearSession() {
    _sessionContexts.clear();
    _decoded.clear();
  }

  static Future<void> flushPending() =>
      Future.wait(List.of(_live).map((service) => service._pending).nonNulls);

  /// Dispose the inactive person's owner before deleting their database stores.
  /// Pending bridge work observes disposal and cannot resurrect the profile.
  static void forgetProfile(IDbClient database, String profileId) {
    _owners[database]?.remove(profileId)?.dispose();
  }

  int generation(RecommendationDomain domain) =>
      (_sessionGeneration << 32) + (_generations[domain] ?? 0);

  bool get isCurrent => _current;

  bool get _searchHistoryAllowed =>
      _database.getSettings(useSearchHistorySettingName)?.value != 'false';

  Map<String, dynamic> _nativeState(
      RecommendationDomain domain, RecommendationSnapshot snapshot) {
    final state = {...snapshot.state, ...?_sessionContexts[domain]};
    if (domain == RecommendationDomain.music && !_searchHistoryAllowed) {
      state.remove(musicSearchEvidenceField);
    }
    return state;
  }

  Future<void> clearMusicSearchEvidence() => _serialized(() async {
        const domain = RecommendationDomain.music;
        final name = recommendationSettingName(domain);
        if (_disposed) return;
        try {
          final snapshot = RecommendationSnapshot.tryParse(
              _database.getSettings(name)?.value,
              domain: domain);
          if (snapshot == null) return;
          final state = {...snapshot.state}..remove(musicSearchEvidenceField);
          final replay = snapshot.musicReplay?.withoutSearchEvidence();
          final next = snapshot.copyWith(state: state, musicReplay: replay);
          if (next.encode() == snapshot.encode()) return;
          await _database.saveSetting(SettingsValue(
              name, next.copyWith(revision: snapshot.revision + 1).encode()));
          _decoded.remove(domain);
          if (_current) {
            _interestsRevisions[domain] = interestsRevision(domain) + 1;
            notifyListeners();
          }
        } on StateError {
          // The fixed profile can disappear while this clear waits to run.
          if (!_disposed) rethrow;
        }
      });

  bool get _current {
    if (_disposed || _restoring || _extraCurrent?.call() == false) return false;
    try {
      return _root.profileId == profileId &&
          _database.profileId == profileId &&
          (_globalOwner == null || identical(_globalOwner, globals.db));
    } on Object {
      return false;
    }
  }

  bool _valid(RecommendationDomain domain, int token) =>
      _current && generation(domain) == token;

  RecommendationSnapshot _read(RecommendationDomain domain) {
    if (!_current) return const RecommendationSnapshot(enabled: false);
    final raw = _database.getSettings(recommendationSettingName(domain))?.value;
    // A restore or another writer can replace the data at the same revision.
    final cached = _decoded[domain];
    if (cached != null && cached.$1 == raw) return cached.$2;
    final snapshot = RecommendationSnapshot.tryParse(raw, domain: domain);
    if (snapshot == null || raw == null) {
      _decoded.remove(domain);
    } else {
      _decoded[domain] = (raw, snapshot);
    }
    // A damaged snapshot must not silently re-enable learning.
    return snapshot ?? const RecommendationSnapshot(enabled: false);
  }

  bool _unchanged(
      RecommendationDomain domain, RecommendationSnapshot expected) {
    final current = _read(domain);
    return identical(current, expected) ||
        current.encode() == expected.encode();
  }

  bool learningEnabled(RecommendationDomain domain) => _read(domain).enabled;

  /// An opt-out or reset stops using interest queries while its write waits.
  bool canDiscoverInterests(RecommendationDomain domain) =>
      !_pendingLearningChanges.containsKey(domain) && learningEnabled(domain);

  List<String> explicitInterests(RecommendationDomain domain) =>
      _read(domain).explicitInterests;

  List<String> subscriptionInterests(RecommendationDomain domain) =>
      _read(domain).subscriptionInterests;

  MusicDiscoveryVariety get musicDiscoveryVariety =>
      _read(_music).musicDiscoveryVariety;

  Future<void> setMusicDiscoveryVariety(MusicDiscoveryVariety value) {
    final token = generation(_music);
    return _serialized(() async {
      if (!_valid(_music, token)) return;
      final snapshot = _read(_music);
      if (snapshot.musicDiscoveryVariety == value) return;
      await _write(
          _music,
          snapshot.copyWith(
              musicDiscoveryVariety: value, revision: snapshot.revision + 1),
          token);
      if (_valid(_music, token)) _musicLearningChanged();
    });
  }

  static List<String> _normalizeInterests(List<String> terms) {
    final unique = <String, String>{};
    for (final term in terms) {
      final value = term.trim().replaceAll(RegExp(r'\s+'), ' ');
      if (value.isEmpty) continue;
      if (value.length > maximumRecommendationInterestLength) {
        throw ArgumentError('An interest is too long.');
      }
      unique.putIfAbsent(value.toLowerCase(), () => value);
      if (unique.length > maximumRecommendationInterests) {
        throw ArgumentError('Too many interests.');
      }
    }
    return unique.values.toList(growable: false);
  }

  Future<void> setInterests(
    RecommendationDomain domain, {
    List<String>? explicitInterests,
    List<String>? subscriptionInterests,
    int? expectedGeneration,
    int? expectedInterestsRevision,
  }) async {
    final token = expectedGeneration ?? generation(domain);
    final manual = explicitInterests == null
        ? null
        : _normalizeInterests(explicitInterests);
    final imported = subscriptionInterests == null
        ? null
        : _normalizeInterests(subscriptionInterests);
    await _serialized(() async {
      if (!_valid(domain, token) ||
          (expectedInterestsRevision != null &&
              expectedInterestsRevision != interestsRevision(domain))) {
        throw StateError('Recommendation interests have changed.');
      }
      final snapshot = _read(domain);
      final next = snapshot.copyWith(
        explicitInterests: manual,
        subscriptionInterests: imported,
        revision: snapshot.revision + 1,
      );
      if (listEquals(snapshot.explicitInterests, next.explicitInterests) &&
          listEquals(
              snapshot.subscriptionInterests, next.subscriptionInterests)) {
        return;
      }
      await _write(domain, next, token);
      if (!_valid(domain, token)) {
        throw StateError('The recommendation profile has changed.');
      }
      _interestsRevisions[domain] = interestsRevision(domain) + 1;
      if (domain == RecommendationDomain.video) _videoFeedbackRevision++;
      notifyListeners();
    });
  }

  int blockedCount(RecommendationDomain domain) {
    final snapshot = _read(domain);
    return {
          ...snapshot.blockedIds,
          if (domain == RecommendationDomain.video)
            ..._nativeVideoDismissals(snapshot).keys,
        }.length +
        snapshot.blockedCreators.length;
  }

  Map<String, dynamic> _nativeVideoDismissals(RecommendationSnapshot snapshot) {
    final ids = snapshot.state['suppressedVideoIds'];
    return ids is Map<String, dynamic> ? ids : const {};
  }

  bool _isBlockedId(RecommendationDomain domain,
          RecommendationSnapshot snapshot, String id) =>
      snapshot.blockedIds.contains(id) ||
      (domain == RecommendationDomain.video &&
          _nativeVideoDismissals(snapshot).containsKey(id));

  String _nativeBlockField(RecommendationDomain domain) =>
      domain == RecommendationDomain.video
          ? 'blockedChannels'
          : 'blockedArtists';

  Set<String> _nativeCreatorBlocks(
      RecommendationDomain domain, RecommendationSnapshot snapshot) {
    final keys = snapshot.state[_nativeBlockField(domain)];
    return keys is List ? keys.whereType<String>().toSet() : const {};
  }

  static bool _verifiedMusicUploader(Object? key) =>
      key is String &&
      key.startsWith('uploader:') &&
      normalizeChannelId(key.substring('uploader:'.length)) != null;

  static String? _creditedUploaderArtist(Object? key) =>
      _verifiedMusicUploader(key)
          ? 'artist:${(key as String).substring('uploader:'.length)}'
          : null;

  bool _isBlockedCreator(
      RecommendationDomain domain,
      RecommendationSnapshot snapshot,
      Set<String> blocked,
      Map<String, Object?> candidate) {
    final creator = candidate['artistKey'] ?? candidate['authorId'];
    if (blocked.contains(creator)) return true;
    if (domain != RecommendationDomain.music) return false;
    final authorId = candidate['authorId'];
    final uploader = authorId is String ? normalizeChannelId(authorId) : null;
    final uploaderKey = _verifiedMusicUploader(creator)
        ? creator
        : uploader == null
            ? null
            : 'uploader:$uploader';
    if (blocked.contains(uploaderKey) ||
        candidate['creditedArtist'] == true &&
            blocked.contains(_creditedUploaderArtist(creator))) {
      return true;
    }
    // Credits and a missing uploader may be recovered for this recording only.
    final id = candidate['id'];
    final nativeTracks = snapshot.state['trackMeta'];
    final track = nativeTracks is Map ? nativeTracks[id] : null;
    final knownCreator = track is Map ? track['artistKey'] : null;
    final knownUploader = track is Map && track['uploaderKey'] != null
        ? track['uploaderKey']
        : _verifiedMusicUploader(knownCreator)
            ? knownCreator
            : null;
    if (candidate['creditedArtist'] != true &&
        track is Map &&
        track['creditedArtist'] == true &&
        (uploaderKey == null || uploaderKey == knownUploader) &&
        (blocked.contains(knownCreator) ||
            blocked.contains(_creditedUploaderArtist(knownCreator)))) {
      return true;
    }
    return uploaderKey == null &&
        (blocked.contains(snapshot.blockedMusicRecordings[id]) ||
            blocked.contains(knownUploader));
  }

  List<({String key, String label})> blockedCreators(
      RecommendationDomain domain) {
    final snapshot = _read(domain);
    final creators = {
      ...snapshot.blockedCreators,
      ..._nativeCreatorBlocks(domain, snapshot),
    };
    final affinities = snapshot.state['artistAffinity'];
    String labelFor(String key) {
      final saved = snapshot.blockedCreatorLabels[key];
      if (saved != null && saved.isNotEmpty) return saved;
      final affinity = affinities is Map ? affinities[key] : null;
      final display = affinity is Map ? affinity['display'] : null;
      if (display is String && display.isNotEmpty) return display;
      return key.replaceFirst(RegExp(r'^(?:uploader|artist|name|track):'), '');
    }

    return [for (final key in creators) (key: key, label: labelFor(key))]
      ..sort((a, b) => a.label.toLowerCase().compareTo(b.label.toLowerCase()));
  }

  /// Flow's individual unblock removes the hard block and preserves affinity,
  /// past listens and temporary rejection/cooldown state.
  Future<void> unblockCreator(RecommendationDomain domain, String creatorKey) {
    final token = generation(domain);
    return _serialized(() async {
      if (!_valid(domain, token)) return;
      final snapshot = _read(domain);
      final local = {...snapshot.blockedCreators};
      final native = {..._nativeCreatorBlocks(domain, snapshot)};
      final removedLocal = local.remove(creatorKey);
      final removedNative = native.remove(creatorKey);
      if (!removedLocal && !removedNative) return;
      var next = snapshot.copyWith(
          state: {
            ...snapshot.state,
            if (removedNative) _nativeBlockField(domain): native.toList(),
          },
          blockedCreators: local,
          blockedCreatorLabels: {...snapshot.blockedCreatorLabels}
            ..remove(creatorKey),
          blockedMusicRecordings: {...snapshot.blockedMusicRecordings}
            ..removeWhere((_, owner) => owner == creatorKey),
          revision: snapshot.revision + 1);
      if (domain == RecommendationDomain.music && removedNative) {
        next = await _addMusicReplayStep(
            snapshot,
            next,
            MusicLearningStep(
                _clock().millisecondsSinceEpoch,
                _sessionContexts.containsKey(domain),
                {'type': 'unblockArtist', 'artistKey': creatorKey}),
            token);
        if (!_valid(domain, token) || !_unchanged(domain, snapshot)) return;
      }
      await _write(domain, next, token);
      if (_valid(domain, token)) {
        if (domain == RecommendationDomain.video) _videoFeedbackRevision++;
        notifyListeners();
      }
    });
  }

  bool _allowed(Video video,
      {required bool music,
      List<VideoFilter>? filters,
      bool playbackEvent = false,
      bool includeMasked = false,
      bool includeCommunityHidden = false}) {
    final showMask = includeMasked && video.filtered;
    return (!music || playbackEvent || automaticMusicCandidate(video)) &&
        !video.filterHide &&
        (!video.filtered || showMask) &&
        !(filters ?? _database.getAllFilters()).any((filter) =>
            (!showMask || filter.hideFromFeed) && filter.filterVideo(video)) &&
        (includeCommunityHidden ||
            !communityFilters
                .match(
                    authorId: video.authorId,
                    authorUrl: video.authorUrl,
                    music: music)
                .any((match) => match.action == CommunityAction.hide));
  }

  Iterable<(T, RecommendationCandidate)> _admitted<T>(
      RecommendationDomain domain,
      Iterable<T> values,
      Video Function(T) toVideo,
      {RecommendationSnapshot? snapshot,
      List<VideoFilter>? filters,
      bool includeCommunityHidden = false,
      Iterable<String> hiddenArtists = const [],
      bool includeMasked = false,
      bool allowUntitled = false,
      int limit = recommendationMaximumCandidates}) sync* {
    if (!_current || limit <= 0) return;
    final music = domain == RecommendationDomain.music;
    late final state = snapshot ?? _read(domain);
    late final rules = filters ?? _database.getAllFilters();
    // MusicBrain can escalate repeated dislikes without a host-side block.
    // Local shelves and fallback results must honor that exclusion too.
    late final blockedCreators = {
      ...state.blockedCreators,
      ..._nativeCreatorBlocks(domain, state),
      ...hiddenArtists,
    };
    final ids = <String>{};
    for (final value in values) {
      final video = toVideo(value);
      if (ids.contains(video.videoId)) continue;
      final candidate = music
          ? RecommendationCandidate.fromMusicVideo(video)
          : RecommendationCandidate.video(video);
      if (!(allowUntitled ? candidate.validId : candidate.valid) ||
          _isBlockedId(domain, state, candidate.id) ||
          _isBlockedCreator(domain, state, blockedCreators, candidate.data) ||
          !_allowed(video,
              music: music,
              filters: rules,
              includeMasked: includeMasked,
              includeCommunityHidden: includeCommunityHidden)) {
        continue;
      }
      ids.add(candidate.id);
      yield (value, candidate);
      if (ids.length == limit) break;
    }
  }

  /// Admission is useful even when native ranking is unavailable. Callers can
  /// show an honestly labeled unranked shelf without restoring excluded items.
  List<Video> eligibleVideos(Iterable<Video> videos,
          {bool includeCommunityHidden = false,
          bool includeMasked = false,
          int limit = recommendationMaximumCandidates}) =>
      _admitted(RecommendationDomain.video, videos, (video) => video,
              includeCommunityHidden: includeCommunityHidden,
              includeMasked: includeMasked,
              limit: limit)
          .map((entry) => entry.$1)
          .toList();

  List<Video> eligibleWatchQueue(Video current) => _admitted(
          RecommendationDomain.video,
          current.recommendedVideos.where((video) =>
              video.videoId != current.videoId && video.isUpcoming != true),
          (video) => video,
          allowUntitled: true,
          limit: current.recommendedVideos.length)
      .map((entry) => entry.$1)
      .toList();

  List<MusicTrack> eligibleMusic(Iterable<MusicTrack> tracks,
          {bool includeCommunityHidden = false,
          int limit = recommendationMaximumCandidates,
          Iterable<String> hiddenArtists = const []}) =>
      _admitted(RecommendationDomain.music, tracks, (track) => track.toVideo(),
              limit: limit,
              hiddenArtists: hiddenArtists,
              includeCommunityHidden: includeCommunityHidden)
          .map((entry) => entry.$1)
          .toList();

  List<Video> eligibleMusicVideos(Iterable<Video> videos) =>
      _admitted(RecommendationDomain.music, videos, (video) => video)
          .map((entry) => entry.$1)
          .toList();

  Future<T> _serialized<T>(Future<T> Function() action) {
    final completer = Completer<T>();
    final work = (_pending ?? Future<void>.value()).then((_) async {
      try {
        completer.complete(await action());
      } catch (error, stack) {
        completer.completeError(error, stack);
      }
    });
    _pending = work;
    unawaited(work.whenComplete(() {
      if (identical(_pending, work)) _pending = null;
    }));
    return completer.future;
  }

  static Future<Map<String, dynamic>> _nativeEvaluate(
      Map<String, Object?> request) async {
    final value = await _channel.invokeMethod<Object?>('evaluate', request);
    if (value is! Map) {
      throw const FormatException('Invalid recommendation response');
    }
    return jsonDecode(jsonEncode(value)) as Map<String, dynamic>;
  }

  Future<RecommendationResult<Video>> rankVideos(List<Video> videos,
      {String surface = 'home',
      Set<String> recentIds = const {},
      Set<String> onlineSubscriptionCreators = const {},
      Map<String, String>? subscriptionChannels,
      Map<String, VideoDiscoverySubject> discoverySubjects = const {},
      List<Video> homePrefix = const []}) async {
    final token = generation(RecommendationDomain.video);
    if (!_valid(RecommendationDomain.video, token)) {
      return const RecommendationResult.cancelled();
    }
    final subscriptions = <String, String>{
      for (final id in onlineSubscriptionCreators) id: '',
      ...?subscriptionChannels,
    };
    if (subscriptionChannels == null) {
      try {
        subscriptions.addEntries((await _database.getOfflineSubscriptions())
            .map((row) => MapEntry(row.channelId, row.channelName)));
      } on UnsupportedError {
        // Some isolated database adapters do not store subscriptions.
      }
    }
    if (!_valid(RecommendationDomain.video, token)) {
      return const RecommendationResult.cancelled();
    }
    var inputs = videos;
    List<String> tailIds = const [];
    if (surface == 'home' && homePrefix.isNotEmpty) {
      final visibleIds = homePrefix.map((v) => v.videoId).toSet();
      // The visible Home feed can exceed the native ranking batch. Flow
      // carries ten previous channels and two subjects into an append.
      final tail = eligibleVideos(homePrefix.reversed, limit: 10).reversed;
      tailIds = tail.map((v) => v.videoId).toList();
      inputs = [
        ...tail,
        ...videos.where((v) => !visibleIds.contains(v.videoId))
      ];
    }
    return _rank(RecommendationDomain.video, inputs, (v) => v.videoId,
        surface: surface,
        recentIds: recentIds,
        discoverySubjects: surface == 'home' ? discoverySubjects : const {},
        homePrefixIds: tailIds,
        subscriptionChannels: subscriptions,
        expectedGeneration: token,
        toVideo: (v) => v);
  }

  Future<RecommendationResult<MusicTrack>> rankMusic(List<MusicTrack> tracks,
          {String surface = 'quick_picks',
          Set<String> recentIds = const {},
          Map<String, String> subscriptionChannels = const {}}) =>
      _rank(RecommendationDomain.music, tracks, (track) => track.videoId,
          surface: surface,
          recentIds: recentIds,
          subscriptionChannels: subscriptionChannels,
          toVideo: (track) => track.toVideo());

  Map<String, String> eligibleSubscriptionChannels(
      RecommendationDomain domain, Map<String, String> channels) {
    if (!_current || channels.isEmpty) return const {};
    return _subscriptionInput(
        domain, _read(domain), channels, _database.getAllFilters());
  }

  Map<String, String> _subscriptionInput(
      RecommendationDomain domain,
      RecommendationSnapshot snapshot,
      Map<String, String> channels,
      List<VideoFilter> allFilters) {
    final music = domain == RecommendationDomain.music;
    final blocked = {
      ...snapshot.blockedCreators,
      ..._nativeCreatorBlocks(domain, snapshot)
    };
    final filters = allFilters.where(
        (filter) => filter.filterAll || filter.type == FilterType.channelName);
    final admitted = <String, String>{};
    for (final entry in channels.entries) {
      final id = entry.key.trim();
      final name = String.fromCharCodes(entry.value.trim().runes.take(150));
      if (!_channelId.hasMatch(id) ||
          blocked.contains(id) ||
          (music &&
              (blocked.contains('uploader:$id') ||
                  blocked.contains('name:${name.toLowerCase()}'))) ||
          filters.any((filter) => filter
              .filterVideo(Video(videoId: '', authorId: id, author: name))) ||
          communityFilters
              .match(authorId: id, music: music)
              .any((match) => match.action == CommunityAction.hide)) {
        continue;
      }
      admitted[id] = name;
      if (admitted.length == 200) break;
    }
    return admitted;
  }

  Future<RecommendationResult<T>> _rank<T>(
      RecommendationDomain domain, List<T> values, String Function(T) id,
      {required String surface,
      required Set<String> recentIds,
      required Map<String, String> subscriptionChannels,
      Map<String, VideoDiscoverySubject> discoverySubjects = const {},
      List<String> homePrefixIds = const [],
      int? expectedGeneration,
      required Video Function(T) toVideo}) {
    final token = expectedGeneration ?? generation(domain);
    return _serialized(() async {
      if (!_valid(domain, token)) {
        return RecommendationResult<T>.cancelled();
      }
      final snapshot = _read(domain);
      final filters = snapshot.enabled && subscriptionChannels.isNotEmpty
          ? _database.getAllFilters()
          : null;
      final subscriptions = filters == null
          ? const <String, String>{}
          : _subscriptionInput(domain, snapshot, subscriptionChannels, filters);
      final items = <String, T>{};
      final candidates = <Map<String, Object?>>[];
      for (final (item, candidate) in _admitted(domain, values, toVideo,
          snapshot: snapshot, filters: filters)) {
        items[candidate.id] = item;
        final subject = discoverySubjects[candidate.id];
        candidates.add({
          ...candidate.data,
          if (subject?.query case final query?) 'searchSubject': query,
          if (subject?.relatedSeedId case final seed?) 'relatedSubject': seed,
          if (domain == RecommendationDomain.video)
            'isSubscribed':
                subscriptions.containsKey(candidate.data['authorId']),
        });
      }
      try {
        final state = _nativeState(domain, snapshot);
        final now = _clock().millisecondsSinceEpoch;
        final response = await _bridge({
          'domain': domain.name,
          'state': state,
          'candidates': candidates,
          if (homePrefixIds.isNotEmpty)
            'homePrefixIds': homePrefixIds.where(items.containsKey).toList(),
          'events': <Object?>[],
          if (snapshot.enabled) ...{
            if (snapshot.explicitInterests.isNotEmpty)
              'explicitInterests': snapshot.explicitInterests,
            if (snapshot.subscriptionInterests.isNotEmpty)
              'subscriptionInterests': snapshot.subscriptionInterests,
          },
          if (subscriptions.isNotEmpty)
            'subscriptionChannels': [
              for (final entry in subscriptions.entries)
                {'id': entry.key, 'name': entry.value},
            ],
          'surface': surface,
          'nowMs': now,
          'seed': 0,
        });
        if (!_valid(domain, token) ||
            (state.containsKey(musicSearchEvidenceField) &&
                !_searchHistoryAllowed)) {
          return RecommendationResult<T>.cancelled();
        }
        final rows = response['ranked'];
        if (rows is! List || rows.length > recommendationMaximumCandidates) {
          throw const FormatException('Invalid recommendation ranking');
        }
        if (domain == RecommendationDomain.video &&
            (surface == 'home' || surface == 'home_topic')) {
          final saving = _saveInterestChips(response['state'], snapshot, token);
          if (saving != null) {
            await saving;
            if (!_valid(domain, token)) return RecommendationResult.cancelled();
          }
        }
        // Settings can change while the native ranker is working.
        final visible = rows.isEmpty
            ? const <String>{}
            : _admitted(domain, items.values, toVideo)
                .map((entry) => entry.$2.id)
                .toSet();
        final seen = <String>{};
        final ranked = <RecommendedItem<T>>[];
        for (final row in rows) {
          if (row is! Map || row['id'] is! String) continue;
          final key = row['id'] as String;
          final item = items[key];
          final score = row['score'];
          final reason = row['reason'];
          if (item == null ||
              !visible.contains(key) ||
              score is! num ||
              !score.isFinite ||
              reason is! String ||
              reason.length > 1000 ||
              !seen.add(key)) {
            continue;
          }
          ranked.add(
              RecommendedItem(item, score: score.toDouble(), reason: reason));
        }
        final summary = response['summary'];
        // Keep native spacing when appending to an existing Video page.
        final order = homePrefixIds.isEmpty &&
                const {'home', 'home_topic', 'discover', 'quick_picks'}
                    .contains(surface)
            ? _discoveryOrder(ranked, id, candidates, domain, snapshot,
                subscriptions, recentIds, now,
                hiddenArtists: summary is Map ? summary['hiddenArtists'] : null)
            : ranked;
        return RecommendationResult(
            items: List.unmodifiable(order),
            available: true,
            summary:
                summary is Map ? Map<String, dynamic>.from(summary) : const {});
      } on MissingPluginException {
        return RecommendationResult<T>.unavailable('unavailable');
      } on PlatformException {
        return RecommendationResult<T>.unavailable('failed');
      } on FormatException {
        return RecommendationResult<T>.unavailable('failed');
      }
    });
  }

  /// Flow keeps its last chosen chip set to stabilize chip labels and order.
  /// A failure to save this bookkeeping leaves the ranking usable.
  Future<void>? _saveInterestChips(
      Object? state, RecommendationSnapshot snapshot, int token) {
    const domain = RecommendationDomain.video;
    final chips = state is Map ? state['interestChips'] : null;
    final masses = chips is Map ? chips['masses'] : null;
    final previous = snapshot.state['interestChips'];
    final nextState = {
      'schemaVersion': 1,
      'domain': domain.name,
      'interestChips': chips,
    };
    if (masses is! Map ||
        (masses.isEmpty && previous == null) ||
        !validNativeSnapshot(nextState) ||
        jsonEncode(chips) == jsonEncode(previous) ||
        !_unchanged(domain, snapshot)) {
      return null;
    }
    return _write(domain,
            snapshot.copyWith(state: {...snapshot.state, ...nextState}), token)
        .catchError((Object _) {
      _log.fine('Could not save local recommendation interest chips');
    });
  }

  Future<void> recordPlayback(Video video,
      {required RecommendationDomain domain,
      Video? requestedMusicSong,
      required Duration played,
      required Duration duration,
      required String sessionId,
      bool skipped = false,
      bool completed = false,
      MusicPlaybackSource? musicSource,
      String? playlistKey,
      int? expectedGeneration}) {
    final event =
        _playbackEvent(video, domain, played, duration, sessionId, musicSource);
    if (event == null) return Future.value();
    final intentionalMusicSkip = domain == RecommendationDomain.music &&
        musicSource == MusicPlaybackSource.selected &&
        skipped &&
        !completed &&
        played >= const Duration(seconds: 1) &&
        played <= const Duration(seconds: 30) &&
        played.inMilliseconds * 100 < duration.inMilliseconds * 15;
    return _learn(
        domain,
        {
          ...event,
          if (intentionalMusicSkip) ...{
            'type': 'skip',
            'intentional': true,
          },
          'skipped': domain == RecommendationDomain.video
              ? skipped
              : intentionalMusicSkip,
          'completed': completed,
        },
        playbackVideo: video,
        requestedMusicSong: requestedMusicSong,
        playlistKey: playlistKey,
        relatedVideos: domain == RecommendationDomain.video
            ? video.recommendedVideos
            : const [],
        expectedGeneration: expectedGeneration);
  }

  Map<String, Object?>? _playbackEvent(
      Video video,
      RecommendationDomain domain,
      Duration played,
      Duration duration,
      String sessionId,
      MusicPlaybackSource? musicSource) {
    if (played.inMilliseconds <= 0 ||
        duration <= Duration.zero ||
        sessionId.isEmpty ||
        sessionId.length > 180) {
      return null;
    }
    final candidate = domain == RecommendationDomain.music
        ? RecommendationCandidate.fromMusicVideo(video)
        : RecommendationCandidate.video(video);
    if (!candidate.valid) return null;
    return {
      'id': 'play:$sessionId',
      'type': 'listen',
      if (domain == RecommendationDomain.music && musicSource != null)
        'source': musicSource.name,
      'candidate': candidate.data,
      'playedMs':
          played.inMilliseconds.clamp(0, PlaybackCheckpoint.maxPlayedMs),
      'durationMs':
          duration.inMilliseconds.clamp(1, PlaybackCheckpoint.maxPlayedMs),
      'timeMs': _clock().millisecondsSinceEpoch,
    };
  }

  /// Persist cumulative confirmed time for this occurrence. A checkpoint does
  /// not apply any learning or notify recommendation shelves.
  Future<void> checkpointPlayback(Video video,
      {required RecommendationDomain domain,
      Video? requestedMusicSong,
      required Duration played,
      required Duration duration,
      required String sessionId,
      MusicPlaybackSource? musicSource,
      String? playlistKey,
      required int expectedGeneration}) {
    final event =
        _playbackEvent(video, domain, played, duration, sessionId, musicSource);
    if (event == null) return Future.value();
    return _serialized(() async {
      if (!_valid(domain, expectedGeneration)) return;
      final snapshot = _read(domain);
      final recording = domain == RecommendationDomain.music
          ? MusicLearningRecording.of(video, requested: requestedMusicSong)
          : null;
      if (!snapshot.enabled ||
          (domain == RecommendationDomain.music &&
              !canDiscoverInterests(domain)) ||
          snapshot.eventIds.contains(event['id']) ||
          _matchesIgnored(snapshot.ignoredMusicSongs, recording) ||
          !_admittedPlayback(domain, snapshot, video, event)) {
        return;
      }
      await _storeCheckpoint(domain, snapshot, event, expectedGeneration,
          recording: recording, playlistKey: playlistKey);
    });
  }

  bool _admittedPlayback(
      RecommendationDomain domain,
      RecommendationSnapshot snapshot,
      Video video,
      Map<String, Object?> event) {
    final candidate = event['candidate'] as Map<String, Object?>;
    return !_isBlockedId(domain, snapshot, video.videoId) &&
        !_isBlockedCreator(
            domain,
            snapshot,
            {
              ...snapshot.blockedCreators,
              ..._nativeCreatorBlocks(domain, snapshot)
            },
            candidate) &&
        _allowed(video,
            music: domain == RecommendationDomain.music, playbackEvent: true);
  }

  Future<void> _retirePlaybackCheckpoint(RecommendationDomain domain,
      RecommendationSnapshot snapshot, String eventId, int token) async {
    final pending =
        snapshot.pendingPlayback.where((entry) => entry.id != eventId).toList();
    if (pending.length == snapshot.pendingPlayback.length) return;
    await _write(domain, snapshot.copyWith(pendingPlayback: pending), token);
  }

  Future<RecommendationSnapshot> _storeCheckpoint(RecommendationDomain domain,
      RecommendationSnapshot snapshot, Map<String, Object?> event, int token,
      {MusicLearningRecording? recording, String? playlistKey}) async {
    final checkpoint = PlaybackCheckpoint.create(
        id: event['id'] as String,
        epoch: snapshot.learningEpoch,
        playedMs: event['playedMs'] as int,
        durationMs: event['durationMs'] as int,
        timeMs: event['timeMs'] as int,
        recording: recording,
        playlistKey: playlistKey,
        source: MusicPlaybackSource.values
            .where((item) => item.name == event['source'])
            .firstOrNull,
        candidate: event['candidate'] as Map<String, Object?>);
    if (PlaybackCheckpoint.tryParse(checkpoint.toJson()) == null) {
      return snapshot;
    }
    final previous = snapshot.pendingPlayback
        .where((entry) => entry.id == checkpoint.id)
        .firstOrNull;
    if (previous != null && previous.playedMs >= checkpoint.playedMs) {
      return snapshot;
    }
    final pending = [
      ...snapshot.pendingPlayback.where((entry) => entry.id != checkpoint.id),
      checkpoint,
    ];
    final next = snapshot.copyWith(
        pendingPlayback: pending.length > recommendationMaximumPending
            ? pending.sublist(pending.length - recommendationMaximumPending)
            : pending);
    await _write(domain, next, token);
    return next;
  }

  /// Called once per profile activation before new playback records can queue.
  /// Every recovered occurrence uses its saved time with no skip/completion.
  Future<void> recoverPlayback() async {
    if (!_current || _recoveredSession == _sessionGeneration) return;
    _recoveredSession = _sessionGeneration;
    final saved = [
      for (final domain in RecommendationDomain.values)
        for (final checkpoint in _read(domain).pendingPlayback)
          (domain, checkpoint, generation(domain)),
    ]..sort((a, b) => a.$2.timeMs.compareTo(b.$2.timeMs));
    await Future.wait([
      for (final (domain, checkpoint, token) in saved)
        _learn(
            domain,
            {
              ...checkpoint.event,
              if (domain == RecommendationDomain.music &&
                  checkpoint.source == null)
                'source': MusicPlaybackSource.autoplay.name,
            },
            recovery: checkpoint,
            expectedGeneration: token),
    ]);
  }

  /// The backup transaction owns this profile until its replacement is done.
  /// Drain old work and invalidate IDs held by a closing player first.
  Future<void> restoreBackup(Future<void> Function() restore) async {
    _restoring = true;
    for (final domain in RecommendationDomain.values) {
      _generations[domain] = (_generations[domain] ?? 0) + 1;
    }
    _clearSession();
    try {
      await _pending;
      await restore();
    } finally {
      _restoring = false;
      if (_current) notifyListeners();
    }
  }

  Future<void> recordSearch(String query, RecommendationDomain domain,
      {int? expectedGeneration}) {
    if (!_current ||
        _database.getSettings(useSearchHistorySettingName)?.value == 'false' ||
        (domain == RecommendationDomain.music &&
            (!canDiscoverInterests(domain) ||
                !MusicOnlineRecents.canSaveQuery(query)))) {
      return Future.value();
    }
    final text = String.fromCharCodes(query.trim().runes.take(200));
    if (text.isEmpty) return Future.value();
    return _learn(
        domain,
        {
          'id':
              'search:${_clock().microsecondsSinceEpoch}:${_feedbackSequence++}',
          'type': 'search',
          'query': text,
          'timeMs': _clock().millisecondsSinceEpoch,
        },
        expectedGeneration: expectedGeneration);
  }

  Future<List<String>> preferredMusicGenres() {
    const domain = RecommendationDomain.music;
    if (!canPrioritizeMusicGenres) return SynchronousFuture(const []);
    final snapshot = _read(domain);
    final tagged = snapshot.state['taggedGenres'];
    final affinity = snapshot.state['genreAffinity'];
    if ((tagged is! Map || tagged.isEmpty) &&
        (affinity is! Map || affinity.isEmpty)) {
      return SynchronousFuture(const []);
    }
    final now = _clock();
    final key = (
      jsonEncode([tagged, affinity]),
      generation(domain),
      musicHistoryPrivacyRevision.value,
      now.millisecondsSinceEpoch ~/ Duration.millisecondsPerDay
    );
    final cached = _musicGenreRanking;
    if (cached != null && cached.$1 == key) return cached.$2;
    final ranking = rankMusic(const [], surface: 'genre').then((result) {
      final genres = result.summary['genrePreferences'];
      if (!canPrioritizeMusicGenres ||
          generation(domain) != key.$2 ||
          genres is! List) {
        return const <String>[];
      }
      return List<String>.unmodifiable(genres
          .whereType<String>()
          .where(musicExploreGenres.contains)
          .toSet());
    });
    _musicGenreRanking = (key, ranking);
    return ranking;
  }

  ((String, int, int, int), Future<List<String>>)? _musicGenreRanking;

  bool get canPrioritizeMusicGenres =>
      canDiscoverInterests(RecommendationDomain.music) &&
      !_database.musicHistoryRecordingPaused;

  Future<void> recordDeviceMusicGenre(String genre,
      {required Duration played,
      required Duration duration,
      required MusicPlaybackSource? source,
      required String sessionId,
      required int expectedGeneration,
      required int historyPrivacyRevision,
      String? recordingId,
      String? playlistKey}) {
    const domain = RecommendationDomain.music;
    if (!musicExploreGenres.contains(genre) ||
        duration.inMilliseconds <= 0 ||
        played.inMilliseconds < (duration.inMilliseconds / 2).ceil() ||
        sessionId.isEmpty ||
        sessionId.length > 180 ||
        _database.musicHistoryRecordingPaused ||
        !canDiscoverInterests(domain)) {
      return Future.value();
    }
    return _learn(
        domain,
        {
          'id': 'genre:$sessionId',
          'type': 'genreListen',
          'genre': genre,
          if (source != null) 'source': source.name,
          'playedMs': played.inMilliseconds,
          'durationMs': duration.inMilliseconds,
          'timeMs': _clock().millisecondsSinceEpoch,
        },
        deviceRecording:
            recordingId == null ? null : MusicLearningRecording(recordingId),
        playlistKey: playlistKey,
        expectedGeneration: expectedGeneration,
        canLearn: () =>
            historyPrivacyRevision == musicHistoryPrivacyRevision.value &&
            !_database.musicHistoryRecordingPaused);
  }

  Future<void> recordMusicCollectionAction(Video video,
      {PlaylistReference? source,
      String? sourceKey,
      PlaylistReference? destination,
      required int expectedGeneration}) {
    const domain = RecommendationDomain.music;
    bool allowed() =>
        canDiscoverInterests(domain) &&
        (sourceKey == null ||
            !isMusicPlaylistRecommendationExcluded(_database, sourceKey)) &&
        [source, destination].nonNulls.every((reference) =>
            reference.matchesOwner(_database) &&
            !isMusicPlaylistRecommendationExcluded(
                _database, musicPlaylistRecommendationKey(reference)));
    final candidate = RecommendationCandidate.fromMusicVideo(video);
    if (video.musicMetadata == null || !candidate.valid || !allowed()) {
      return Future.value();
    }
    return _learn(
        domain,
        {
          'id':
              '${destination == null ? 'save' : 'playlistAdd'}:${_clock().microsecondsSinceEpoch}:${_feedbackSequence++}',
          'type': destination == null ? 'save' : 'playlistAdd',
          'candidate': candidate.data,
          'timeMs': _clock().millisecondsSinceEpoch,
        },
        passiveVideo: video,
        expectedGeneration: expectedGeneration,
        canLearn: allowed);
  }

  /// Retain only recording IDs and display times from the visible Music shelf.
  /// No notification is sent: recording a view must not replace its own row.
  Future<void> recordMusicImpressions(Iterable<MusicTrack> tracks,
      {int? expectedGeneration, bool Function()? isCurrent}) {
    final token = expectedGeneration ?? generation(_music);
    final privacy = musicHistoryPrivacyRevision.value;
    final time = _clock().millisecondsSinceEpoch;
    bool active() =>
        _valid(_music, token) &&
        privacy == musicHistoryPrivacyRevision.value &&
        !_pendingLearningChanges.containsKey(_music) &&
        !_database.musicHistoryRecordingPaused &&
        isCurrent?.call() != false;
    return _serialized(() async {
      try {
        if (!active()) return;
        final snapshot = _read(_music);
        if (!snapshot.enabled) return;
        final admitted = eligibleMusic(tracks).where((track) =>
            snapshot.ignoredMusicSongs.isEmpty ||
            !_matchesIgnored(snapshot.ignoredMusicSongs,
                MusicLearningRecording.of(track.toVideo())));
        final updated =
            _musicExposureHistory(snapshot, admitted.take(24), time);
        if (updated == null || !active()) return;
        await _write(
            _music,
            snapshot.copyWith(
                musicImpressions: updated, revision: snapshot.revision + 1),
            token);
      } on Object {
        _log.fine('Could not record local music impressions');
      }
    });
  }

  /// Only the owning viewport supplies cards it has actually shown.
  /// Impressions affect the next ranking without reranking an active scroll.
  Future<void> recordVideoImpressions(List<Video> videos,
      {int? expectedGeneration, bool Function()? isCurrent}) {
    const domain = RecommendationDomain.video;
    final token = expectedGeneration ?? generation(domain);
    final seenAt = _clock();
    bool active() => _valid(domain, token) && isCurrent?.call() != false;
    return _serialized(() async {
      try {
        if (!active()) return;
        final snapshot = _read(domain);
        if (!snapshot.enabled) return;
        final admitted = eligibleVideos(videos).take(24).toList();
        if (admitted.isEmpty) return;
        final result = await _evaluateLearning(domain, snapshot, [
          for (final video in admitted)
            {
              'id':
                  'impression:${video.videoId}:${seenAt.microsecondsSinceEpoch}:${_feedbackSequence++}',
              'type': 'impression',
              'candidate': {'id': video.videoId},
              'timeMs': seenAt.millisecondsSinceEpoch,
            },
        ]);
        // The native Flow window rejects a repeated sighting within 30 minutes.
        if (!active() || result.applied == 0 || !_unchanged(domain, snapshot)) {
          return;
        }
        await _write(
            domain,
            snapshot.copyWith(
                state: result.state, revision: snapshot.revision + 1),
            token);
        if (_valid(domain, token)) _sessionContexts[domain] = result.session;
      } on Object {
        // Optional exposure learning cannot interrupt a feed. Avoid recording
        // errors that may contain full settings values or candidate metadata.
        _log.fine('Could not record local video impressions');
      }
    });
  }

  Future<void> recordVideoClick(Video video,
      {required String occurrenceId, int? expectedGeneration}) {
    final candidate = RecommendationCandidate.video(video);
    if (!candidate.valid || occurrenceId.isEmpty || occurrenceId.length > 180) {
      return Future.value();
    }
    return _learn(
        RecommendationDomain.video,
        {
          'id': 'click:$occurrenceId',
          'type': 'click',
          'candidate': candidate.data,
          'timeMs': _clock().millisecondsSinceEpoch,
        },
        passiveVideo: video,
        expectedGeneration: expectedGeneration);
  }

  Future<void> feedback(Video video, RecommendationDomain domain,
          RecommendationFeedback feedback, {int? expectedGeneration}) =>
      _recordFeedback(video, domain, feedback,
          expectedGeneration: expectedGeneration);

  /// Records a dismissal and returns an action for the latest dismissal in
  /// the current profile session. A stale or already excluded item has no undo.
  Future<UndoMusicDismissal?> dismissMusicRecommendation(
      MusicTrack track, RecommendationFeedback feedback) async {
    if (feedback != RecommendationFeedback.notInterested &&
        feedback != RecommendationFeedback.block) {
      throw ArgumentError.value(feedback, 'feedback');
    }
    const domain = RecommendationDomain.music;
    final token = generation(domain);
    final identity = Object();
    UndoMusicDismissal? undo;
    await _recordFeedback(track.toVideo(), domain, feedback,
        expectedGeneration: token, onDismissed: (dismissal) {
      _latestMusicDismissal = identity;
      _musicDismissalRevision++;
      undo = () => _serialized(() async {
            if (!_valid(domain, token) ||
                !identical(_latestMusicDismissal, identity)) {
              return false;
            }
            final snapshot = _read(domain);
            var restored = dismissal.restore(snapshot);
            if (restored == null) return false;
            Map<String, Object?>? session;
            final replay = snapshot.musicReplay;
            if (replay != null) {
              final steps = replay.steps
                  .where((step) => step.event['id'] != dismissal.eventId)
                  .toList();
              if (steps.length != replay.steps.length) {
                final state = await _replayMusic(
                    replay.baseline, steps, snapshot.ignoredMusicSongs, token);
                final anchor = state.remove('sessionAnchor');
                if (restored.state['blockedArtists'] is List &&
                    !state.containsKey('blockedArtists')) {
                  state['blockedArtists'] = <String>[];
                }
                if (_sessionContexts.containsKey(domain)) {
                  session = {if (anchor != null) 'sessionAnchor': anchor};
                }
                restored = restored.copyWith(
                    state: state,
                    musicReplay: MusicLearningReplay(
                        replay.earliestMs, replay.baseline, steps));
              } else if (dismissal.before.state != dismissal.after.state) {
                restored = _rebaseMusicReplay(
                    restored, _clock().millisecondsSinceEpoch);
              }
            }
            if (!_valid(domain, token) || !_unchanged(domain, snapshot)) {
              return false;
            }
            await _write(domain, restored, token);
            if (!_valid(domain, token)) return false;
            _latestMusicDismissal = null;
            if (session != null) {
              _sessionContexts[domain] = Map<String, dynamic>.from(session);
            }
            _musicDismissalRevision++;
            notifyListeners();
            return true;
          });
    });
    return undo;
  }

  Future<void> _recordFeedback(
      Video video, RecommendationDomain domain, RecommendationFeedback feedback,
      {int? expectedGeneration, ValueChanged<_MusicDismissal>? onDismissed}) {
    final candidate = domain == RecommendationDomain.music
        ? RecommendationCandidate.fromMusicVideo(video)
        : RecommendationCandidate.video(video);
    return _learn(
        domain,
        {
          'id':
              'feedback:${_clock().microsecondsSinceEpoch}:${_feedbackSequence++}',
          'type': feedback.name,
          'candidate': candidate.data,
          'timeMs': _clock().millisecondsSinceEpoch,
        },
        explicit: true,
        candidate: candidate,
        feedback: feedback,
        relatedVideos: domain == RecommendationDomain.video &&
                (feedback == RecommendationFeedback.like ||
                    feedback == RecommendationFeedback.save)
            ? video.recommendedVideos
            : const [],
        expectedGeneration: expectedGeneration,
        onDismissed: onDismissed);
  }

  Future<void> _learn(RecommendationDomain domain, Map<String, Object?> event,
      {int? expectedGeneration,
      bool explicit = false,
      RecommendationCandidate? candidate,
      RecommendationFeedback? feedback,
      Video? passiveVideo,
      Video? playbackVideo,
      Video? requestedMusicSong,
      PlaybackCheckpoint? recovery,
      MusicLearningRecording? deviceRecording,
      String? playlistKey,
      List<Video> relatedVideos = const [],
      bool Function()? canLearn,
      ValueChanged<_MusicDismissal>? onDismissed}) {
    final token = expectedGeneration ?? generation(domain);
    bool searchAllowed() =>
        event['type'] != 'search' ||
        _database.getSettings(useSearchHistorySettingName)?.value != 'false';
    bool learningAllowed() =>
        searchAllowed() &&
        canLearn?.call() != false &&
        (domain != RecommendationDomain.music ||
            explicit ||
            canDiscoverInterests(domain));
    return _serialized(() async {
      if (!_valid(domain, token) || !learningAllowed()) return;
      var snapshot = _read(domain);
      final videoDismissal = domain == RecommendationDomain.video &&
          feedback == RecommendationFeedback.notInterested;
      if (videoDismissal &&
          (candidate == null ||
              !candidate.valid ||
              _isBlockedId(domain, snapshot, candidate.id))) {
        return;
      }
      if (onDismissed != null &&
          (!candidate!.valid ||
              snapshot.blockedIds.contains(candidate.id) ||
              _isBlockedCreator(
                  domain,
                  snapshot,
                  {
                    ...snapshot.blockedCreators,
                    ..._nativeCreatorBlocks(domain, snapshot)
                  },
                  candidate.data))) {
        return;
      }
      if (!explicit && !snapshot.enabled) return;
      if (passiveVideo != null &&
          !_admittedPlayback(domain, snapshot, passiveVideo, event)) {
        return;
      }
      final eventId = event['id'] as String;
      if (recovery != null &&
          (recovery.epoch != snapshot.learningEpoch ||
              !snapshot.pendingPlayback.any((entry) => entry.id == eventId))) {
        return;
      }
      final playback = playbackVideo ?? recovery?.video;
      final recording = domain != RecommendationDomain.music
          ? null
          : playback != null
              ? recovery?.recording ??
                  MusicLearningRecording.of(playback,
                      requested: requestedMusicSong)
              : deviceRecording;
      if (snapshot.eventIds.contains(eventId) ||
          _matchesIgnored(snapshot.ignoredMusicSongs, recording) ||
          (playback != null &&
              !_admittedPlayback(domain, snapshot, playback, event))) {
        if (playback != null) {
          await _retirePlaybackCheckpoint(domain, snapshot, eventId, token);
        }
        return;
      }
      if (playbackVideo != null) {
        try {
          snapshot = await _storeCheckpoint(domain, snapshot, event, token,
              recording: recording, playlistKey: playlistKey);
        } on FormatException {
          // A large model can still accept an event without extra journal data.
        }
        if (!_valid(domain, token)) return;
      }
      final relatedChannels = <String>{};
      if (snapshot.enabled && relatedVideos.isNotEmpty) {
        // The source already came from Videre's admitted playback metadata.
        // Never supplement a missing related list with a hidden network lookup.
        for (final video in eligibleVideos(relatedVideos.take(100))) {
          final channel = video.authorId;
          if (channel != null && _channelId.hasMatch(channel)) {
            relatedChannels.add(channel);
          }
          if (relatedChannels.length == 10) break;
        }
      }
      final ids = {...snapshot.blockedIds};
      final creators = {...snapshot.blockedCreators};
      final creatorLabels = {...snapshot.blockedCreatorLabels};
      final musicRecordings = {...snapshot.blockedMusicRecordings};
      if (candidate != null && candidate.valid) {
        switch (feedback) {
          case RecommendationFeedback.notInterested:
          case RecommendationFeedback.dislike:
            ids.add(candidate.id);
          case RecommendationFeedback.block:
            if (candidate.creatorKey.isNotEmpty &&
                candidate.creatorKey.length <= 400) {
              final added = creators.add(candidate.creatorKey);
              if (added &&
                  domain == RecommendationDomain.music &&
                  _verifiedMusicUploader(candidate.creatorKey)) {
                musicRecordings[candidate.id] = candidate.creatorKey;
              }
              final display =
                  candidate.data['artist'] ?? candidate.data['author'];
              if (display is String && display.isNotEmpty) {
                creatorLabels[candidate.creatorKey] =
                    String.fromCharCodes(display.trim().runes.take(160));
              }
            } else {
              ids.add(candidate.id);
            }
          case RecommendationFeedback.unblock:
            ids.remove(candidate.id);
            creators.remove(candidate.creatorKey);
            creatorLabels.remove(candidate.creatorKey);
          case RecommendationFeedback.like:
            ids.remove(candidate.id);
          default:
            break;
        }
      }
      // Retain a newly dismissed Video even when its local history is full.
      final boundedIds = domain == RecommendationDomain.video &&
              ids.length > recommendationMaximumLocalExclusions
          ? ids.skip(ids.length - recommendationMaximumLocalExclusions).toSet()
          : ids.take(recommendationMaximumLocalExclusions).toSet();
      final boundedCreators =
          creators.take(recommendationMaximumLocalExclusions).toSet();
      var next = snapshot.copyWith(
          blockedIds: boundedIds,
          blockedCreators: boundedCreators,
          blockedMusicRecordings: {
            for (final entry in musicRecordings.entries)
              if (boundedCreators.contains(entry.value)) entry.key: entry.value,
          },
          blockedCreatorLabels: {
            for (final entry in creatorLabels.entries)
              if (boundedCreators.contains(entry.key)) entry.key: entry.value,
          });
      if (onDismissed != null &&
          !next.blockedIds.contains(candidate!.id) &&
          !next.blockedCreators.contains(candidate.creatorKey)) {
        throw const FormatException('Recommendation exclusions are full');
      }
      final restoredVideo = domain == RecommendationDomain.video &&
              candidate?.valid == true &&
              (feedback == RecommendationFeedback.like ||
                  feedback == RecommendationFeedback.unblock)
          ? candidate?.id
          : null;
      // Manual exclusions work even if native ranking is temporarily absent.
      final exclusionsChanged = !setEquals(boundedIds, snapshot.blockedIds) ||
          !setEquals(boundedCreators, snapshot.blockedCreators) ||
          (restoredVideo != null &&
              _nativeVideoDismissals(snapshot).containsKey(restoredVideo));
      Map<String, dynamic>? nextSession;
      if (!videoDismissal || snapshot.enabled) {
        try {
          final nowMs = _clock().millisecondsSinceEpoch;
          final continueSession = _sessionContexts.containsKey(domain);
          final result = await _evaluateLearning(
              domain,
              snapshot,
              [
                {
                  ...event,
                  if (relatedChannels.isNotEmpty)
                    'relatedChannels': relatedChannels.toList(),
                },
              ],
              nowMs: nowMs);
          if (!_valid(domain, token)) return;
          nextSession = result.session;
          next = next.copyWith(state: result.state);
          if (domain == RecommendationDomain.music) {
            final replayEvent = {...event}..remove('query');
            if (result.searchKey case final key?) {
              replayEvent['queryHash'] = key;
            }
            final step = MusicLearningStep(nowMs, continueSession, replayEvent,
                recording: recording,
                playlistKey: recovery?.playlistKey ?? playlistKey);
            next = MusicLearningStep.tryParse(step.toJson()) == null
                ? _rebaseMusicReplay(next, nowMs)
                : await _addMusicReplayStep(snapshot, next, step, token);
          }
        } on MissingPluginException {
          if (!exclusionsChanged) {
            if (explicit) rethrow;
            return;
          }
        } on PlatformException {
          if (!exclusionsChanged) {
            if (explicit) rethrow;
            return;
          }
        } on FormatException {
          if (!exclusionsChanged) {
            if (explicit) rethrow;
            return;
          }
        }
      }
      if (restoredVideo != null &&
          _nativeVideoDismissals(next).containsKey(restoredVideo)) {
        next = next.copyWith(state: {
          ...next.state,
          'suppressedVideoIds': {..._nativeVideoDismissals(next)}
            ..remove(restoredVideo),
        });
      }
      if (!_valid(domain, token) || !learningAllowed()) return;
      // An import/restore can replace settings without using this service.
      // Never overwrite that newer choice with a late native snapshot.
      if (!_unchanged(domain, snapshot)) return;
      if (playback != null &&
          !_admittedPlayback(domain, snapshot, playback, event)) {
        await _retirePlaybackCheckpoint(domain, snapshot, eventId, token);
        return;
      }
      final events = [...snapshot.eventIds, eventId];
      next = next.copyWith(
          revision: snapshot.revision + 1,
          pendingPlayback: snapshot.pendingPlayback
              .where((entry) => entry.id != eventId)
              .toList(),
          eventIds: events.length > recommendationMaximumEvents
              ? events.sublist(events.length - recommendationMaximumEvents)
              : events);
      await _write(domain, next, token);
      if (_valid(domain, token)) {
        if (nextSession != null) _sessionContexts[domain] = nextSession;
        if (domain == RecommendationDomain.video) {
          if (explicit) {
            _videoFeedbackRevision++;
          } else {
            _passiveVideoRevision++;
          }
        }
        if (onDismissed != null) {
          onDismissed(_MusicDismissal(candidate!, eventId, snapshot, next));
        }
        notifyListeners();
      }
    });
  }

  Future<
          ({
            Map<String, dynamic> state,
            Map<String, dynamic> session,
            int? applied,
            String? searchKey,
          })>
      _evaluateLearning(RecommendationDomain domain,
          RecommendationSnapshot snapshot, List<Map<String, Object?>> events,
          {int? nowMs, Map<String, dynamic>? replayState}) async {
    final response = await _bridge({
      'domain': domain.name,
      'state': replayState ?? _nativeState(domain, snapshot),
      'candidates': <Object?>[],
      'events': events,
      'nowMs': nowMs ?? _clock().millisecondsSinceEpoch,
      'seed': 0,
    });
    final state = response['state'];
    if (state is! Map ||
        !validNativeSnapshot(state) ||
        (state['domain'] != null && state['domain'] != domain.name)) {
      throw const FormatException('Invalid recommendation snapshot');
    }
    final durable = Map<String, dynamic>.from(state);
    final key =
        domain == RecommendationDomain.music ? 'sessionAnchor' : 'session';
    final ephemeral = durable.remove(key);
    final summary = response['summary'];
    final applied = summary is Map ? summary['appliedEvents'] : null;
    final searchKey = summary is Map ? summary['searchKey'] : null;
    return (
      state: durable,
      session: {if (ephemeral != null) key: ephemeral},
      applied: applied is int ? applied : null,
      searchKey: searchKey is String ? searchKey : null,
    );
  }

  static final _channelId = RegExp(r'^UC[A-Za-z0-9_-]{22}$');

  Future<void> _write(RecommendationDomain domain,
      RecommendationSnapshot snapshot, int token) async {
    if (!_valid(domain, token)) return;
    final text = snapshot.encode();
    if (utf8.encode(text).length > recommendationMaximumBytes) {
      throw const FormatException('Recommendation state is too large');
    }
    await _database
        .saveSetting(SettingsValue(recommendationSettingName(domain), text));
    _decoded.remove(domain);
  }

  Future<void> setLearningEnabled(RecommendationDomain domain, bool value) =>
      _changeLearning(
          domain,
          (snapshot) => snapshot.copyWith(
              enabled: value,
              revision: snapshot.revision + 1,
              learningEpoch: _nextEpoch(snapshot),
              pendingPlayback: const []));

  Future<void> reset(RecommendationDomain domain) => _changeLearning(
      domain,
      (snapshot) => RecommendationSnapshot(
          enabled: snapshot.enabled,
          revision: snapshot.revision + 1,
          learningEpoch: _nextEpoch(snapshot)));

  Future<void> _changeLearning(RecommendationDomain domain,
      RecommendationSnapshot Function(RecommendationSnapshot) change) {
    final session = _sessionGeneration;
    _generations[domain] = (_generations[domain] ?? 0) + 1;
    _sessionContexts.remove(domain);
    final token = generation(domain);
    _pendingLearningChanges[domain] = token;
    final write = _serialized(() async {
      try {
        // Generations retire earlier ranking work immediately. The queued
        // privacy changes still compose in order for their original session.
        if (_sessionGeneration != session || !_current) return;
        await _write(domain, change(_read(domain)), generation(domain));
        if (domain == RecommendationDomain.video &&
            _database.getSettings(videoForYouCacheSettingName) != null) {
          await _database.deleteSetting(videoForYouCacheSettingName);
        }
      } finally {
        if (_pendingLearningChanges[domain] == token) {
          _pendingLearningChanges.remove(domain);
          _interestsRevisions[domain] = interestsRevision(domain) + 1;
          if (_current) notifyListeners();
        }
      }
    });
    if (_current) notifyListeners();
    return write;
  }

  static int _nextEpoch(RecommendationSnapshot snapshot) =>
      snapshot.learningEpoch == PlaybackCheckpoint.maxEpoch
          ? 1
          : snapshot.learningEpoch + 1;

  @override
  void dispose() {
    _disposed = true;
    _clearSession();
    _live.remove(this);
    super.dispose();
  }
}
