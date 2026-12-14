import '../content_filter/community_filter.dart';
import '../globals.dart' as globals;
import '../music/models/music_library_entry.dart';
import '../music/models/music_track.dart';
import '../music/services/music_catalog_service.dart';
import '../music/services/music_library_service.dart';
import '../network/network_proxy.dart';
import '../player/models/backend_playback.dart';
import '../service.dart';
import '../settings/models/db/server.dart';
import '../settings/models/db/video_filter.dart';
import '../settings/models/errors/invidious_service_error.dart';
import '../settings/models/errors/no_server_selected.dart';
import '../subscription_management/services/account_feed_fallback.dart';
import '../subscription_management/services/subscription_account.dart';
import '../subscription_management/services/subscription_roster_cache.dart';
import '../utils/interfaces/db.dart';
import '../utils/video_post_processing.dart';
import '../videos/models/video.dart';
import 'candidate_sources.dart';
import 'recommendation_service.dart';
import 'subscription_interest_suggestions.dart';
import 'subscription_revision.dart';

const _maximumChannels = 200;
const _cacheAge = Duration(minutes: 5);
final _channelId = RegExp(r'^UC[A-Za-z0-9_-]{22}$');
final _videoId = RegExp(r'^[A-Za-z0-9_-]{11}$');

typedef RecommendationMembership = ({
  Map<String, String> channels,
  bool complete,
  bool Function() reusable,
});

typedef SubscriptionRecommendationBatch = ({
  RecommendationMembership membership,
  Map<String, String> channels,
  List<Video> videos,
  List<MusicTrack> music,
});

/// The visible recommendation surface owns this short request. Followed-channel
/// evidence is a reversible input, never appended to playback or like history.
class SubscriptionRecommendationSource {
  SubscriptionRecommendationSource(IDbClient database,
      {Service? api, MusicCatalogService? catalog, DateTime Function()? clock})
      : _owner = database,
        _database = database.forProfile(database.profileId),
        _api = api,
        _catalog = catalog,
        _clock = clock ?? DateTime.now;

  final IDbClient _owner;
  final IDbClient _database;
  final Service? _api;
  final MusicCatalogService? _catalog;
  final DateTime Function() _clock;

  static Future<T> duringAccountChange<T>(
          IDbClient database, Future<T> Function() change) =>
      duringSubscriptionCredentialChange(database, change);

  /// Builds a preview without writing interests or playback history.
  Future<List<String>> suggestVideoInterests({
    required bool Function() isCurrent,
  }) =>
      _suggestInterests(isCurrent: isCurrent, music: false);

  Future<List<String>> suggestMusicInterests({
    required bool Function() isCurrent,
  }) =>
      _suggestInterests(isCurrent: isCurrent, music: true);

  Future<List<String>> _suggestInterests({
    required bool Function() isCurrent,
    required bool music,
  }) async {
    final profile = _database.profileId;
    final follows = recommendationSubscriptionRevision.value;
    final accountRevision = SubscriptionAccount.revision.value;
    final proxy = NetworkProxy.instance.revision;
    bool current() =>
        isCurrent() &&
        _owner.profileId == profile &&
        !subscriptionCredentialsChanging(profile) &&
        recommendationSubscriptionRevision.value == follows &&
        SubscriptionAccount.revision.value == accountRevision &&
        !NetworkProxy.instance.isChanging &&
        NetworkProxy.instance.revision == proxy;
    if (!current()) throw const _SubscriptionReadCancelled();
    Server? server;
    try {
      server = await _database.getCurrentlySelectedServer();
    } on NoServerSelected {
      // Local follows still provide editable names without a playback server.
    }
    SubscriptionRecommendationBatch? last;
    Object? failure;
    final engine = RecommendationService.forProfile(_owner, profile);
    final localMusic = music
        ? engine.eligibleMusic(
            RecommendationCandidates(_owner, api: _api, isCurrent: current)
                .localMusic()
                .where((track) => track.watchSource == null))
        : const <MusicTrack>[];
    await for (final batch in warm(
      server: server,
      isCurrent: current,
      music: music,
      localMusic: localMusic,
      onReadError: (error) => failure = error,
    )) {
      last = batch;
    }
    if (!current() || failure is _SubscriptionReadCancelled) {
      throw const _SubscriptionReadCancelled();
    }
    final channels = engine.eligibleSubscriptionChannels(
        music ? RecommendationDomain.music : RecommendationDomain.video,
        last?.channels ?? {});
    final suggestions = music
        ? musicSubscriptionInterestSuggestions(
            channels, engine.eligibleMusic([...?last?.music, ...localMusic]))
        : videoSubscriptionInterestSuggestions(
            channels, engine.eligibleVideos(last?.videos ?? []));
    if (suggestions.isEmpty && failure != null) throw failure!;
    return suggestions;
  }

  Stream<SubscriptionRecommendationBatch> warm({
    required Server? server,
    required bool Function() isCurrent,
    bool music = false,
    bool includeUploads = true,
    bool forceRefresh = false,
    void Function(Object error)? onReadError,
    List<MusicTrack> localMusic = const [],
  }) async* {
    final profileId = _database.profileId;
    final revision = recommendationSubscriptionRevision.value;
    final proxy = NetworkProxy.instance.config;
    bool current() =>
        isCurrent() &&
        _owner.profileId == profileId &&
        revision == recommendationSubscriptionRevision.value &&
        !NetworkProxy.instance.isChanging &&
        identical(proxy, NetworkProxy.instance.config);
    if (!current()) return;

    final local = <String, String>{};
    try {
      final follows = await _database.getOfflineSubscriptions();
      for (final channel in follows) {
        _add(local, channel.channelId, channel.channelName);
        if (includeUploads && local.length >= _maximumChannels) break;
      }
    } on UnsupportedError {
      // Some storage adapters have no local subscriptions.
    }
    if (!current()) return;
    final playback = server != null &&
            server.profileId == profileId &&
            !subscriptionCredentialsChanging(profileId)
        ? server
        : null;
    final account = subscriptionCredentialsChanging(profileId)
        ? null
        : await SubscriptionAccount.resolve(_database);
    final playbackRoute = playback == null ? null : BackendPlayback(playback);
    final accountRoute = account == null ? null : BackendPlayback(account);
    Future<void> checkPlayback() async {
      if (!current() || playbackRoute == null) {
        throw const _SubscriptionReadCancelled();
      }
      final selected = await _database.getCurrentlySelectedServer();
      if (!current() || !playbackRoute.matchesConnection(selected)) {
        throw const _SubscriptionReadCancelled();
      }
    }

    Future<void> checkAccount() async {
      if (!current() || accountRoute == null) {
        throw const _SubscriptionReadCancelled();
      }
      final selected = await SubscriptionAccount.resolve(_database);
      if (!current() ||
          selected == null ||
          !accountRoute.matchesConnection(selected)) {
        throw const _SubscriptionReadCancelled();
      }
    }

    final followed = {...local};
    final knownMusic = <String>{
      if (music) ..._musicCreators(localMusic),
    };
    Iterable<MapEntry<String, String>> allowedFollows() {
      final filters = _database.getAllFilters().where((filter) =>
          filter.filterAll || filter.type == FilterType.channelName);
      return followed.entries.where(
          (entry) => _allowed(entry.key, entry.value, filters, music: music));
    }

    Map<String, String> channels() => includeUploads
        ? Map.fromEntries(allowedFollows()
            .where((entry) => !music || knownMusic.contains(entry.key))
            .take(_maximumChannels))
        : Map.unmodifiable(followed);
    var complete = !subscriptionCredentialsChanging(profileId);
    var deadline = _clock().add(_cacheAge);
    bool Function() retainMembership = () => true;
    bool reusable() =>
        complete && retainMembership() && _clock().isBefore(deadline);
    SubscriptionRecommendationBatch batch(
        {List<Video> videos = const [], List<MusicTrack> tracks = const []}) {
      final roster = channels();
      return (
        channels: roster,
        videos: videos,
        music: tracks,
        membership: (channels: roster, complete: complete, reusable: reusable),
      );
    }

    ({Map<String, String> channels, bool complete, DateTime expires})? cached;
    ({
      Map<String, String> channels,
      bool complete,
      DateTime expires
    })? lastKnown;
    if (account != null && (!forceRefresh || !includeUploads)) {
      try {
        await checkAccount();
        if (!forceRefresh) {
          cached = _readCache(account, requireComplete: !includeUploads);
        }
        if (!includeUploads && cached == null) {
          lastKnown =
              _readCache(account, requireComplete: true, asFallback: true);
        }
        if (cached != null) {
          followed.addAll(cached.channels);
          complete = cached.complete;
          deadline = cached.expires;
          final saved = _database
              .getSettings(subscriptionRecommendationCacheSetting)
              ?.value;
          retainMembership = () =>
              saved != null &&
              _database
                      .getSettings(subscriptionRecommendationCacheSetting)
                      ?.value ==
                  saved;
        }
      } on _SubscriptionReadCancelled catch (error) {
        onReadError?.call(error);
        return;
      } on NoServerSelected {
        // Local follows are still meaningful with no selected server.
      }
    }
    if (!current()) return;
    final initial = channels();
    if (includeUploads && initial.isNotEmpty) yield batch();
    if (!current()) return;
    if (account == null && (playback == null || local.isEmpty)) {
      if (!includeUploads) yield batch();
      return;
    }

    final api = _api ?? globals.service;
    try {
      final videos = <Video>[];
      var accountFeedAttempted = false;
      var playbackReadsAllowed = true;
      if (account != null) {
        try {
          await checkAccount();
          if (cached == null) {
            bool Function() retain = () => true;
            Duration? maxAge;
            void policy(bool Function() allowed, Duration? age) {
              retain = allowed;
              maxAge = age;
            }

            final roster = await api.getAccountFollows(
                server: account,
                beforeRequest: checkAccount,
                onCachePolicy: policy);
            final subscriptions = roster.follows;
            complete = roster.rawCount == subscriptions.length &&
                subscriptions.every((row) => _channelId.hasMatch(row.authorId));
            retainMembership = retain;
            final age = maxAge;
            if (age != null && age < _cacheAge) deadline = _clock().add(age);
            await checkAccount();
            final fetched = <String, String>{};
            for (final subscription in subscriptions) {
              _add(fetched, subscription.authorId, subscription.author);
            }
            // Enrich only the ranking sample. For You needs all account follows
            // from this same response when a later membership request fails.
            followed.addEntries(includeUploads
                ? fetched.entries.take(_maximumChannels)
                : fetched.entries);
            if (complete && retain()) {
              await SubscriptionRosterCache.write(
                  _database, account, fetched, _clock(),
                  maxAge: maxAge);
            }
            await checkAccount();
            if (includeUploads && !_sameChannels(initial, channels())) {
              yield batch();
            }
          }
          if (includeUploads && allowedFollows().isNotEmpty) {
            accountFeedAttempted = true;
            final uploads = await api.getVideoRecommendationCandidates(
                server: account, beforeRequest: checkAccount);
            await checkAccount();
            // Verifying a song reads its recording ID on the playback account.
            // Only a public listing can make that trip from another account.
            final samePlayback =
                playback != null && accountRoute!.matchesConnection(playback);
            videos.addAll(music && !samePlayback
                ? uploads.where((video) => video.canRoutePublicly)
                : uploads);
          }
        } on _SubscriptionReadCancelled catch (error) {
          onReadError?.call(error);
          return;
        } catch (error) {
          if (error is! Exception && error is! InvidiousServiceError) {
            rethrow;
          }
          onReadError?.call(error);
          if (!includeUploads) {
            complete = false;
            retainMembership = () => false;
            if (current() &&
                lastKnown != null &&
                (error is! InvidiousServiceError ||
                    error.allowsAlternateFeedEndpoint)) {
              await checkAccount();
              followed.addAll(lastKnown.channels);
              complete = lastKnown.complete;
            }
          }
          playbackReadsAllowed = canUseAccountFeedFallback(error) ||
              (playback != null &&
                  Uri.parse(playback.url).origin !=
                      Uri.parse(account.url).origin);
        }
      }

      if (!includeUploads) {
        if (current()) yield batch();
        return;
      }

      // One signed-in feed page and at most two local uploads, with a lower
      // limit when an account feed already ran. No generic discovery here.
      final eligibleFollows = {for (final entry in allowedFollows()) entry.key};
      if (eligibleFollows.isEmpty) return;
      if (playback != null && playbackReadsAllowed) {
        final represented = videos.map((video) => video.authorId).toSet();
        for (final channel in local.keys
            .where((id) =>
                eligibleFollows.contains(id) && !represented.contains(id))
            .take(accountFeedAttempted ? 1 : 2)) {
          await checkPlayback();
          try {
            final uploads = await api.getVideoRecommendationCandidates(
                channelId: channel,
                server: playback,
                beforeRequest: checkPlayback);
            await checkPlayback();
            videos.addAll(
                uploads.where((video) => video.authorId == channel).take(8));
          } catch (error) {
            // An unavailable channel cannot erase usable sibling uploads.
            if (!canUseAccountFeedFallback(error)) rethrow;
          }
        }
      }
      if (!current()) return;
      final filters = _database.getAllFilters();
      final seen = <String>{};
      final candidates = videos
          .where((video) =>
              eligibleFollows.contains(video.authorId) &&
              _videoId.hasMatch(video.videoId) &&
              video.title?.trim().isNotEmpty == true &&
              video.title != privateVideoString &&
              !video.filtered &&
              !video.filterHide &&
              video.isUpcoming != true &&
              (!music || video.liveNow != true) &&
              !filters.any((filter) => filter.filterVideo(video)) &&
              seen.add(video.videoId))
          .take(24)
          .toList(growable: false);
      if (!music) {
        if (candidates.isNotEmpty) yield batch(videos: candidates);
        return;
      }

      // Invidious's lightweight feed does not prove Music category. The
      // existing discovery verifier owns the small metadata read budget.
      if (playback == null || !playbackReadsAllowed) return;
      await checkPlayback();
      final knownUploads = {
        for (final video in candidates) video.videoId: video.authorId
      };
      final verified = await (_catalog ?? musicCatalogService)
          .getSubscriptionSongs(candidates,
              expectedServer: playback, isCurrent: current);
      await checkPlayback();
      final tracks = verified
          .where((track) =>
              track.uploaderChannelId != null &&
              track.uploaderChannelId == knownUploads[track.videoId])
          .take(6)
          .toList();
      knownMusic.addAll(
          tracks.map((track) => track.uploaderChannelId).whereType<String>());
      if (tracks.isNotEmpty) yield batch(tracks: tracks);
    } on _SubscriptionReadCancelled catch (error) {
      onReadError?.call(error);
      return;
    } on NoServerSelected {
      return;
    } on InvidiousServiceError catch (error) {
      // An unavailable account feed must leave local follows usable.
      onReadError?.call(error);
      return;
    } on Exception catch (error) {
      // Optional catalog enrichment cannot hide already emitted local seeds.
      onReadError?.call(error);
      return;
    } on StateError catch (error) {
      onReadError?.call(error);
      return;
    }
  }

  Set<String> _musicCreators(List<MusicTrack> tracks) => {
        for (final entry
            in MusicLibraryService.forProfile(_owner, _database.profileId)
                .entries)
          if (entry.kind == MusicLibraryKind.artist &&
              _channelId.hasMatch(entry.id))
            entry.id,
        for (final track in tracks)
          if (track.uploaderChannelId case final id?
              when _channelId.hasMatch(id))
            id,
      };

  bool _allowed(String id, String name, Iterable<VideoFilter> filters,
      {required bool music}) {
    final channel = Video(videoId: '', authorId: id, author: name);
    return !filters.any((filter) => filter.filterVideo(channel)) &&
        !communityFilters
            .match(authorId: id, music: music)
            .any((match) => match.action == CommunityAction.hide);
  }

  ({Map<String, String> channels, bool complete, DateTime expires})? _readCache(
      Server server,
      {required bool requireComplete,
      bool asFallback = false}) {
    final record = SubscriptionRosterCache.read(_database, server);
    if (record == null) return null;
    final now = _clock();
    final age = now.difference(record.at);
    if (age.isNegative ||
        age >= SubscriptionRosterCache.maximumAge ||
        (record.expires != null && !now.isBefore(record.expires!)) ||
        (!asFallback && age >= _cacheAge)) {
      return null;
    }
    if (requireComplete &&
        !asFallback &&
        !record.complete &&
        record.channels.length >= _maximumChannels) {
      return null;
    }
    final limit = record.at.add(_cacheAge);
    final expires = record.expires;
    return (
      channels: requireComplete
          ? record.channels
          : Map.fromEntries(record.channels.entries.take(_maximumChannels)),
      complete: record.complete || record.channels.length < _maximumChannels,
      expires: expires != null && expires.isBefore(limit) ? expires : limit,
    );
  }

  static void _add(Map<String, String> channels, String id, String name) {
    if (_channelId.hasMatch(id)) {
      channels.putIfAbsent(
          id, () => String.fromCharCodes(name.trim().runes.take(150)));
    }
  }

  static bool _sameChannels(Map<String, String> lhs, Map<String, String> rhs) =>
      lhs.length == rhs.length &&
      lhs.entries.every((entry) => rhs[entry.key] == entry.value);
}

class _SubscriptionReadCancelled implements Exception {
  const _SubscriptionReadCancelled();
}
