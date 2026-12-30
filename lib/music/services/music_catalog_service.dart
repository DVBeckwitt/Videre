import 'dart:async';
import 'dart:collection';
import 'dart:io';

import 'package:clipious/music/models/music_album.dart';
import 'package:clipious/music/models/music_alternate_upload.dart';
import 'package:clipious/music/models/music_artist.dart';
import 'package:clipious/music/models/music_artist_page.dart';
import 'package:clipious/music/models/music_catalog_search.dart';
import 'package:clipious/music/models/music_collection.dart';
import 'package:clipious/music/models/music_library_entry.dart';
import 'package:clipious/music/models/music_playlist.dart';
import 'package:clipious/music/models/music_track.dart';
import 'package:clipious/music/services/invidious_music_catalog_service.dart';
import 'package:clipious/music/services/cached_music.dart';
import 'package:clipious/music/services/music_video_match.dart';
import 'package:clipious/network/gateway_session_bridge.dart';
import 'package:clipious/network/native_proxy_http_client.dart';
import 'package:clipious/network/nerdvpn_access.dart';
import 'package:clipious/player/models/playback_recovery.dart';
import 'package:clipious/service.dart' show VideoLoadObserver;
import 'package:clipious/settings/models/db/server.dart';
import 'package:clipious/settings/models/errors/invidious_service_error.dart';
import 'package:clipious/utils/interfaces/db.dart';
import 'package:clipious/videos/models/video.dart';
import 'package:clipious/videos/models/watch_video_selection.dart';

export '../models/music_explore_genres.dart';

MusicCatalogService musicCatalogService = InvidiousMusicCatalogService();

const musicGenreCollectionLimit = 50;
const musicPlaylistOverlapCandidateLimit = 6;

/// A single open genre owns its continuation. Never share it across routes.
/// [onReset] drops earlier previews if their catalog scope changes.
final class MusicGenreContinuation {
  MusicGenreContinuation(
      {this.onReset, this.isAdmissionCurrent, this.visiblePreview});

  final void Function()? onReset;

  /// Playback evidence can expire while a partial collection is suspended.
  final bool Function(MusicTrack)? isAdmissionCurrent;

  final MusicTrack? Function(String videoId)? visiblePreview;
}

final _versionRecordingId = RegExp(r'^[A-Za-z0-9_-]{11}$');

bool canFindMusicVersions(Video original) =>
    isKnownPublicRecording(original) &&
    CachedMusicPlayback.of(original) == null &&
    _versionRecordingId.hasMatch(original.videoId) &&
    MusicVideoRecording.fromSong(original, allowMissingDuration: true) != null;

bool canSelectMusicVersion(Video version, IDbClient owner) =>
    _versionRecordingId.hasMatch(version.videoId) &&
    isKnownPublicRecording(version) &&
    version.playbackConnection?.isAdmitted(owner) == true &&
    musicVideoAllowed(version);

final _publicMusicPlaylistId = RegExp(r'^PL[A-Za-z0-9_-]{1,126}$');

/// Ordinary YouTube playlists can be checked through the catalog's public
/// playlist endpoint. Dynamic mixes, releases and account lists stay out.
bool isMusicPlaylistOverlapCandidate(String id) =>
    _publicMusicPlaylistId.stringMatch(id) == id;

bool musicDiscoveryMustStop(Object error) =>
    error is InvidiousServiceError &&
    (error is MusicDiscoveryIncomplete ||
        error.isRateLimited ||
        error.retryAfterIsInvalid ||
        (error.retryAfter ?? Duration.zero) > Duration.zero ||
        error.isAuthenticationFailure ||
        error.isGatewayAccessFailure);

/// Only a missing public playlist or unsupported endpoint is optional.
/// Refusals and server cooldowns must stop the entire discovery request.
bool isMissingMusicPlaylist(InvidiousServiceError error) =>
    const {404, 405, 410, 501}.contains(error.statusCode) &&
    !error.blocksFurtherFeedRequests &&
    !error.isGatewayResponse &&
    !error.responseWasHtml &&
    error.retryAfter == null;

bool isUnavailableArtistProfile(InvidiousServiceError error) =>
    !error.responseWasHtml &&
    error.errorCode?.trim().isNotEmpty == true &&
    error.retryAfter == null &&
    !error.blocksFurtherFeedRequests &&
    error is! MusicDiscoveryIncomplete &&
    const {404, 410, 500}.contains(error.statusCode);

bool isMusicRateLimit(Object error) =>
    error is InvidiousServiceError && error.isRateLimited ||
    error is NerdVpnAccessRequired && error.state == 'rateLimited';

bool isMusicGatewayAccessFailure(Object error) =>
    error is NerdVpnAccessRequired ||
    error is GatewayAuthenticationRequired ||
    error is GatewayTransportUnavailable;

bool isMusicBrowseConnectionFailure(Object? error) =>
    error is MusicCatalogConnectionFailure ||
    error is NativeConnectionFailure ||
    error is SocketException ||
    error is TimeoutException ||
    error is TlsException ||
    error is GatewayTransportUnavailable ||
    (error is InvidiousServiceError &&
        !error.isGatewayAccessFailure &&
        const {408, 502, 503, 504}.contains(error.statusCode));

class MusicCatalogException implements Exception {
  final String message;

  const MusicCatalogException(this.message);

  @override
  String toString() => message;
}

/// Discovery could not finish verifying candidates because the connection failed.
class MusicCatalogConnectionFailure extends MusicCatalogException {
  const MusicCatalogConnectionFailure(super.message);
}

/// Stop a batch after three consecutive metadata failures. A late response
/// from another in-flight read cannot reopen that batch.
final class MusicMetadataFailures {
  static const _limit = 3;
  int _count = 0;

  int get remaining => _limit - _count;
  bool get exhausted => remaining == 0;

  void record(bool failed) {
    if (!exhausted) _count = failed ? _count + 1 : 0;
  }
}

final class MusicDiscoveryIncomplete extends InvidiousServiceError {
  final List<MusicTrack> previews;

  MusicDiscoveryIncomplete({this.previews = const []})
      : super('The instance returned incomplete recording details.');
}

/// Local Discover backoff after repeated metadata timeouts. It never
/// authorizes a retry of an instance refusal or a user-initiated playback.
final class MusicDiscoveryBackoff extends InvidiousServiceError {
  MusicDiscoveryBackoff(Duration delay)
      : super('Music discovery is waiting for the connection to recover.',
            retryAfter: delay);
}

/// The current search admission lacks metadata and can be retried later.
final class MusicGenreAdmissionInconclusive
    extends UnmodifiableListView<MusicTrack> {
  MusicGenreAdmissionInconclusive() : super(const []);
}

class MusicCatalogUnsupported extends MusicCatalogException {
  const MusicCatalogUnsupported()
      : super('This catalog feature is not available through Invidious.');
}

/// The loaded playlist can no longer be displayed on this connection.
class MusicPlaylistAccessChanged extends MusicCatalogException {
  const MusicPlaylistAccessChanged()
      : super('The playlist access changed. Retry the request.');
}

class MusicChartIncomplete extends MusicCatalogException {
  final List<MusicTrack> tracks;

  const MusicChartIncomplete(this.tracks)
      : super('The chart could not finish loading. Retry the request.');
}

class MusicChartRecordingAmbiguous extends MusicCatalogException {
  const MusicChartRecordingAmbiguous()
      : super('Too many possible matches for this chart recording.');
}

/// Only this recording lookup skips missing or incomplete details from the
/// same connection. A new attempt can check those uploads again.
final class MusicChartSearchPage {
  final String baseQuery;
  final bool retry;
  final Duration Function()? timeRemaining;
  final bool Function()? isSelected;
  final Future<void>? firstSelection;
  final bool Function(MusicTrack track)? canRecheck;
  final bool Function(MusicTrack track)? onVerifiedMenuUpload;
  bool _rechecked = false;
  Object? _scope;
  List<Object?>? _rows;
  MusicChartChecks _checks = MusicChartChecks();

  MusicChartSearchPage(this.baseQuery,
      {this.retry = false,
      this.timeRemaining,
      this.isSelected,
      this.firstSelection,
      this.canRecheck,
      this.onVerifiedMenuUpload});

  Duration? get selectedBudget =>
      isSelected?.call() == true ? timeRemaining?.call() : null;

  bool get hasIncompleteMetadata => _checks.incomplete.isNotEmpty;
  bool get repeatedlyIncomplete => _checks.failures.exhausted;

  String? get incompleteArtistUpload => _rechecked
      ? null
      : _checks.incompleteArtistUploads
          .where((track) => canRecheck?.call(track) == true)
          .firstOrNull
          ?.videoId;

  String? claimIncompleteArtistUpload() {
    final id = incompleteArtistUpload;
    if (id != null) _rechecked = true;
    return id;
  }

  Future<({List<Object?> rows, MusicChartChecks checks})> read(
      Object scope, String query, Future<List<Object?>> Function() load) async {
    if (_scope != scope) {
      _scope = scope;
      _rows = null;
      _checks = MusicChartChecks();
    }
    final checks = _checks;
    final cache = query == baseQuery;
    final rows = (cache ? _rows : null) ?? await load();
    if (cache && identical(checks, _checks)) _rows = rows;
    return (rows: rows, checks: checks);
  }
}

final class MusicChartChecks {
  final rejected = <String>{};
  final unverified = <(String, String?)>{};
  final incomplete = <String>{};
  final incompleteArtistUploads = <MusicTrack>[];
  final failures = MusicMetadataFailures();

  bool skip(String id) => rejected.contains(id) || incomplete.contains(id);
}

/// A ranked recording lookup stopped on an individual metadata failure. Only
/// the candidates whose full verification completed are available to admit.
class MusicChartCandidatesIncomplete extends MusicCatalogConnectionFailure {
  final List<MusicTrack> tracks;

  MusicChartCandidatesIncomplete(Iterable<MusicTrack> tracks)
      : tracks = List.unmodifiable(tracks),
        super('The chart recording lookup could not finish.');
}

enum MusicRecordingAvailability { available, missing }

/// Standard Invidious Music catalog contract with no network implementation. An
/// unsupported or forgotten override must fail without contacting another host.
/// Historical direct-catalog parsing fixtures live under test/, not in the app.
abstract class MusicCatalogService {
  static const artistMixSeedLimit = 3;

  /// Optional suggestions for a draft in Online Search.
  Future<List<String>> searchSuggestions(String query,
          {bool Function()? isCurrent}) async =>
      const [];

  Future<List<MusicTrack>> searchSongs(String query) async =>
      throw const MusicCatalogUnsupported();

  /// Voice playback chooses a recording before the listener sees a result.
  Future<List<Video>> searchAutomaticSongs(String query,
          {String artist = '', String title = ''}) async =>
      rankAutomaticMusicVideos(
          (await searchSongs(query)).map((track) => track.toVideo()),
          query: query,
          artist: artist,
          title: title);

  Future<List<MusicAlbum>> searchAlbums(String query) async =>
      throw const MusicCatalogUnsupported();

  Future<List<MusicArtist>> searchArtists(String query) async =>
      throw const MusicCatalogUnsupported();

  Future<List<MusicPlaylist>> searchPlaylists(String query) async =>
      throw const MusicCatalogUnsupported();

  /// One ordered search page. An adapter that only supplies typed results can
  /// still support page one of those types through the original methods.
  /// Artist searches may report growing snapshots of qualified hits before
  /// the page completes. A later verification can still fail the page.
  Future<MusicCatalogSearchPage> searchPage(
    String query,
    MusicCatalogSearchType type,
    int page, {
    bool Function()? isCurrent,
    void Function(List<MusicCatalogArtistHit>)? onArtistPreview,
  }) async {
    if (page < 1) throw ArgumentError.value(page, 'page');
    void check() {
      if (isCurrent?.call() == false) {
        throw const MusicCatalogException('The music request was cancelled.');
      }
    }

    check();
    final text = query.trim();
    if (text.isEmpty || page > 1) {
      return const MusicCatalogSearchPage(hits: [], rawKeys: []);
    }
    final List<MusicCatalogSearchHit> hits = switch (type) {
      MusicCatalogSearchType.all => throw const MusicCatalogUnsupported(),
      MusicCatalogSearchType.songs =>
        (await searchSongs(text)).map(MusicCatalogSongHit.new).toList(),
      MusicCatalogSearchType.albums =>
        (await searchAlbums(text)).map(MusicCatalogAlbumHit.new).toList(),
      MusicCatalogSearchType.artists =>
        (await searchArtists(text)).map(MusicCatalogArtistHit.new).toList(),
      MusicCatalogSearchType.playlists =>
        (await searchPlaylists(text)).map(MusicCatalogPlaylistHit.new).toList(),
    };
    check();
    final seen = <String>{};
    return MusicCatalogSearchPage(hits: [
      for (final hit in hits)
        if (seen.add(hit.key)) hit
    ], rawKeys: [
      for (final hit in hits) hit.key
    ]);
  }

  /// Reports admitted snapshots while the requested page is still loading.
  /// Only the completed page advances pagination. [onCached] can provide a
  /// prior public first-page snapshot while its fresh results are loading.
  Future<MusicCatalogSearchPage> searchPageProgressively(
    String query,
    MusicCatalogSearchType type,
    int page, {
    bool Function()? isCurrent,
    Server? backup,
    bool verifySongs = false,
    required void Function(MusicCatalogSearchPage) onProgress,
    void Function(MusicCatalogSearchPage, Duration validFor)? onCached,
    void Function(List<MusicCatalogArtistHit>)? onArtistPreview,
  }) {
    if (backup != null) {
      return searchPageOn(query, type, page, backup,
          isCurrent: isCurrent,
          verifySongs: verifySongs,
          onArtistPreview: onArtistPreview);
    }
    if (verifySongs) {
      return searchVerifiedSongsPage(query, page, isCurrent: isCurrent);
    }
    return searchPage(query, type, page,
        isCurrent: isCurrent, onArtistPreview: onArtistPreview);
  }

  /// One non-paginated batch of verified songs for a spelling suggestion.
  Future<MusicCatalogSearchPage> searchSuggestedSongs(String query,
          {required bool Function() isCurrent,
          required void Function(MusicCatalogSearchPage) onProgress}) =>
      searchPageProgressively(query, MusicCatalogSearchType.songs, 1,
          verifySongs: true, isCurrent: isCurrent, onProgress: onProgress);

  /// Saved same-profile alternatives offered only after a public search fails.
  Future<List<Server>> publicSearchBackups() async => const [];

  Future<MusicCatalogSearchPage> searchPageOn(
    String query,
    MusicCatalogSearchType type,
    int page,
    Server backup, {
    bool Function()? isCurrent,
    bool verifySongs = false,
    void Function(List<MusicCatalogArtistHit>)? onArtistPreview,
  }) async =>
      throw const MusicCatalogUnsupported();

  /// Online Songs search restricted to uploads categorized as Music.
  Future<MusicCatalogSearchPage> searchVerifiedSongsPage(String query, int page,
          {bool Function()? isCurrent}) async =>
      throw const MusicCatalogUnsupported();

  Future<List<MusicTrack>> searchChartRecordingCandidates(
      String query, bool Function() isCurrent,
      {MusicChartSearchPage? listings,
      required bool Function(MusicTrack) isPlausible}) async {
    final page = await searchVerifiedSongsPage(query, 1, isCurrent: isCurrent);
    return page.hits
        .whereType<MusicCatalogSongHit>()
        .map((hit) => hit.track)
        .toList();
  }

  Future<List<MusicTrack>> getTrendingSongs() async =>
      throw const MusicCatalogUnsupported();

  /// Revalidate a history ID or an exact artist upload. A failed batch
  /// must not send more requests to the same backend.
  Future<MusicTrack?> recheckChartRecording(
          String videoId, bool Function() isCurrent,
          {Duration? refreshBudget, bool alternateOnly = false}) async =>
      null;

  /// Rank before requesting details. Once [isPreferred] accepts a verified
  /// recording, slow additional copies need not delay opening it.
  Future<List<MusicTrack>> searchRankedChartCandidates(
          String query, bool Function() isCurrent,
          {required bool Function(MusicTrack) isPlausible,
          MusicChartSearchPage? listings,
          bool Function(MusicTrack)? isPreferred,
          required Comparator<MusicTrack> compare}) =>
      searchChartRecordingCandidates(query, isCurrent,
          listings: listings, isPlausible: isPlausible);

  /// Bounded discovery using verified-publisher listings, credited releases
  /// or a full Invidious category lookup for ambiguous results. An
  /// artist seed narrows the search and excludes the profile's saved songs.
  /// Already displayed [excludeVideoIds] do not consume verification slots.
  /// Callers can revoke the request when its screen or session is replaced.
  /// [onInstanceFailure] stops further batches while this one can still
  /// return recordings verified before the instance rejected a request.
  /// [onPartialResults] supplies immutable snapshots without granting playback.
  /// [includePlaybackWindow] supplies a larger initial candidate window
  /// so the caller has replacements when recordings are unavailable.
  /// For a paged grid, [gridSlotsNeeded] counts outstanding visible and
  /// look-ahead slots after applying the caller's current audio and visibility
  /// checks. Non-grid callers keep their smaller, fixed verification budget.
  Future<List<MusicTrack>> getDiscoverySongs(
          {String? artist,
          int Function(List<MusicTrack>)? gridSlotsNeeded,
          Set<String> excludeVideoIds = const {},
          bool includePlaybackWindow = false,
          bool Function()? isCurrent,
          void Function(InvidiousServiceError)? onInstanceFailure,
          void Function(List<MusicTrack>)? onPartialResults}) async =>
      throw const MusicCatalogUnsupported();

  /// Continue the same general, artist or interest search without switching
  /// feeds. [onNextPage] receives one at the end of the search.
  Future<List<MusicTrack>> getMoreDiscoverySongs(
          {String? artist,
          String? interest,
          required int page,
          int Function(List<MusicTrack>)? gridSlotsNeeded,
          required Set<String> excludeVideoIds,
          required bool Function() isCurrent,
          required void Function(int) onNextPage,
          required void Function(InvidiousServiceError) onInstanceFailure,
          required void Function(List<MusicTrack>) onPartialResults}) async =>
      throw const MusicCatalogUnsupported();

  /// Finds verified recordings on one page of a user-selected interest.
  /// [onNextPage] receives the following page when the source returned rows
  /// (including filtered rows), or one when the search reached its end.
  Future<List<MusicTrack>> getInterestSongs(String interest,
          {int page = 1,
          void Function(int)? onNextPage,
          int Function(List<MusicTrack>)? gridSlotsNeeded,
          Set<String> excludeVideoIds = const {},
          bool includePlaybackWindow = false,
          bool Function()? isCurrent,
          void Function(InvidiousServiceError)? onInstanceFailure,
          void Function(List<MusicTrack>)? onPartialResults}) async =>
      throw const MusicCatalogUnsupported();

  /// Finds verified recordings for one of the Music Home Explore genres.
  Future<List<MusicTrack>> getGenreSongs(String genre,
          {bool Function()? isCurrent,
          void Function(InvidiousServiceError)? onInstanceFailure}) async =>
      throw const MusicCatalogUnsupported();

  /// Public editorial playlist metadata for a selected genre, when supported.
  /// When opening a genre, await [hasEnoughRecordings] after each growing
  /// snapshot. Only admitted recordings count toward that caller's limit.
  /// [retainPageSpares] keeps up to one extra window of candidates from the
  /// same response for later verification if a slot reopens.
  Future<List<MusicTrack>> getEditorialGenreSongs(String genre,
          {required bool Function() isCurrent,
          bool retainPageSpares = false,
          Future<bool> Function(List<MusicTrack>)? hasEnoughRecordings,
          void Function(List<MusicTrack>)? onPartialResults}) async =>
      const [];

  /// Loads verified songs until the opened genre has 50 slots. [filterBatch]
  /// can require playback proof before a candidate is retained. For a single
  /// candidate, [MusicGenreAdmissionInconclusive] leaves it out of the result
  /// and preserves its metadata for the next attempt. [countSlots]
  /// can apply visibility and count equivalent recordings as a single slot.
  /// Results include all retained copies in catalog order, including copies
  /// sharing a slot. [onPartialResults] receives immutable snapshots.
  /// Reuse [continuation] on interruption or retry to finish the same page.
  Future<List<MusicTrack>> getGenreCollection(String genre,
          {required bool Function() isCurrent,
          MusicGenreContinuation? continuation,
          Future<List<MusicTrack>> Function(List<MusicTrack>)? filterBatch,
          int Function(Iterable<MusicTrack>)? countSlots,
          void Function(List<MusicTrack>)? onPartialResults}) async =>
      throw const MusicCatalogUnsupported();

  /// Fetches one batch related to up to three learned recordings. The catalog
  /// verifies each returned song against full metadata.
  Future<List<MusicTrack>> getRelatedSongs(Iterable<String> seedIds,
          {bool Function()? isCurrent}) async =>
      throw const MusicCatalogUnsupported();

  /// Keeps the playback origin of each seed from a Music shelf or playlist.
  /// Preflight consumers may request the full existing lookup window.
  Future<List<MusicTrack>> getRelatedToSongs(Iterable<Video> seeds,
          {required bool Function() isCurrent,
          bool includePlaybackWindow = false,
          void Function(List<MusicTrack>)? onPartialResults}) =>
      getRelatedSongs(seeds.map((song) => song.videoId), isCurrent: isCurrent);

  /// Song radio can keep a partial related batch when an instance rejects a
  /// request. Report that rejection so it cannot start a supplemental batch.
  Future<List<MusicTrack>> getSongRadioRelatedSongs(String seedId,
          {required bool Function() isCurrent,
          required void Function() onInstanceFailure}) =>
      getRelatedSongs([seedId], isCurrent: isCurrent);

  /// Catalogs can report a growing, metadata-verified prefix while reading
  /// the related lane. Consumers still need their own media admission.
  /// [onProgress] reports completed metadata work, even with no eligible row.
  Future<List<MusicTrack>> getRelatedToSong(Video seed,
          {required bool Function() isCurrent,
          bool includePlaybackWindow = false,
          Set<String> excludeVideoIds = const {},
          void Function()? onInstanceFailure,
          void Function(List<MusicTrack>)? onPartialResults,
          void Function()? onProgress}) =>
      onInstanceFailure == null
          ? getRelatedSongs([seed.videoId], isCurrent: isCurrent)
          : getSongRadioRelatedSongs(seed.videoId,
              isCurrent: isCurrent, onInstanceFailure: onInstanceFailure);

  /// Inspects a small followed-channel upload pool. Feed metadata alone does
  /// not establish that an upload is music or that its creator matches.
  Future<List<MusicTrack>> getSubscriptionSongs(Iterable<Video> uploads,
          {required Server expectedServer, bool Function()? isCurrent}) async =>
      throw const MusicCatalogUnsupported();

  Future<MusicTrack> getSong(String videoId,
          {VideoLoadObserver? loadObserver}) async =>
      throw const MusicCatalogUnsupported();

  /// A Music row can carry public proof or an exact account; a bare ID cannot.
  Future<MusicTrack> getSongForPlayback(Video entry,
          {required VideoLoadObserver loadObserver}) =>
      getSong(entry.videoId, loadObserver: loadObserver);

  /// Checks one catalog recording with fresh metadata. Only a definitive
  /// recording-level result is reported as missing. Indeterminate results throw.
  Future<MusicRecordingAvailability> checkRecordingAvailability(String videoId,
          {required bool Function() isCurrent}) async =>
      throw const MusicCatalogUnsupported();

  Future<MusicRecordingAvailability> checkRecordingSource(Video entry,
          {required bool Function() isCurrent}) =>
      checkRecordingAvailability(entry.videoId, isCurrent: isCurrent);

  /// Resolve up to three similar public recordings on the current Music route.
  Future<List<Video>> findSimilarRadioSongs(Video anchor,
          {required Iterable<Video> known,
          required Set<String> excludeVideoIds,
          Set<String> hiddenArtists = const {},
          required bool Function() isCurrent,
          void Function(List<Video>)? onPartialResults}) async =>
      const [];

  /// A visual counterpart for the active online recording, if its selected
  /// instance supplies one. Local files and downloaded recordings stay local.
  Future<Video?> findMusicVideo(Video song,
          {required bool Function() isCurrent}) async =>
      null;

  /// Playable versions of the selected song for explicit user choice.
  /// Each snapshot keeps search order and may arrive before earlier rows.
  Future<List<Video>> findMusicVersions(Video original,
          {required bool Function() isCurrent,
          void Function(List<Video>)? onPartialResults}) async =>
      throw const MusicCatalogUnsupported();

  /// Prepares an alternate transport for this occurrence. This does not open
  /// a decoder, advance the queue, or modify the stored recording.
  Future<MusicAlternateUploadResult> prepareAlternateUpload(Video original,
          {required bool Function() isCurrent, Server? expectedServer}) async =>
      const MusicAlternateUploadResult(MusicAlternateUploadStatus.exhausted);

  /// A rendition failure can justify another copy of the requested recording.
  /// The player verifies sameRecording before switching sources.
  Future<MusicAlternateUploadResult> prepareSameRecordingUpload(Video original,
          {required bool Function() isCurrent,
          required Server expectedServer}) =>
      prepareAlternateUpload(original,
          expectedServer: expectedServer, isCurrent: isCurrent);

  /// A fresh, same-recording transport for a saved Music row. Keep the
  /// row's identity and any explicit recording choice in local storage.
  Future<MusicAlternateUploadResult> prepareSavedSong(Video original,
          {required Server expectedServer,
          required bool Function() isCurrent}) async =>
      const MusicAlternateUploadResult(MusicAlternateUploadStatus.exhausted);

  /// Explicit request from a skipped playlist row. A user may compare possible
  /// recordings even when the playlist omitted the original duration.
  Future<MusicAlternateUploadResult> findAlternateUploads(Video original,
          {required bool Function() isCurrent}) =>
      prepareAlternateUpload(original, isCurrent: isCurrent);

  /// Loads display details for explicitly selected saved IDs. Reports null
  /// for an unavailable recording and stops on connection-wide failures.
  Future<void> loadSavedSongDetails(Iterable<String> ids,
          {required bool Function() isCurrent,
          required Future<void> Function(String id, MusicLibraryEntry? details)
              onResult}) async =>
      throw const MusicCatalogUnsupported();

  /// Verified music from the selected channels and their related recordings.
  Future<List<MusicTrack>> getArtistMixSongs(Iterable<String> artistIds,
          {bool Function()? isCurrent}) async =>
      throw const MusicCatalogUnsupported();

  /// A radio refill keeps the seed's origin and skips queued recordings before
  /// spending the adapter's metadata inspection budget. Partial results grow
  /// in catalog order as the direct and related lanes are verified.
  Future<List<MusicTrack>> getSongRadioArtistSongs(String artistId,
          {required Video seed,
          required Set<String> excludeVideoIds,
          required bool Function() isCurrent,
          required void Function() onInstanceFailure,
          void Function(List<MusicTrack>)? onPartialResults,
          void Function()? onProgress}) =>
      getArtistMixSongs([artistId], isCurrent: isCurrent);

  Future<MusicArtistPage> getArtist(String id) async =>
      throw const MusicCatalogUnsupported();

  /// Loads the channel before its uploads when supported. The display name can
  /// help the provider check whether an unavailable Topic channel has a match.
  Future<MusicArtistPage> getArtistOverview(String id,
          {String? artistName, Server? expectedServer}) =>
      getArtist(id);

  /// May show an admitted public overview while the network verifies it.
  Future<MusicArtistPage> getArtistOverviewWithPreview(String id,
          {String? artistName,
          bool fromSong = false,
          Server? expectedServer,
          required bool Function() isCurrent,
          required void Function(MusicArtistPage, Duration validFor)
              onPreview}) =>
      getArtistOverview(id,
          artistName: artistName, expectedServer: expectedServer);

  Future<List<MusicTrack>> getArtistUploads(
    String id, {
    bool Function()? isCurrent,
  }) async =>
      throw const MusicCatalogUnsupported();

  Future<MusicArtistUploads> getArtistUploadsPage(String id,
          {String? continuation,
          Server? expectedServer,
          List<MusicTrack>? topicRecentUploads,
          String? songArtist,
          bool Function()? isCurrent}) async =>
      continuation == null
          ? MusicArtistUploads(
              songs: await getArtistUploads(id, isCurrent: isCurrent))
          : const MusicArtistUploads();

  /// Searches one artist channel at the connection that opened the catalog.
  Future<MusicArtistSongSearchPage> searchArtistSongs(
    String artistId,
    String query,
    int page, {
    Server? expectedServer,
    bool Function()? isCurrent,
  }) async =>
      throw const MusicCatalogUnsupported();

  Future<MusicArtistReleases> getArtistReleases(String id,
          {String? continuation,
          Server? expectedServer,
          bool Function()? isCurrent}) async =>
      throw const MusicCatalogUnsupported();

  /// Finds overlap among the profile's saved public playlist IDs. Adapters
  /// that cannot verify public track membership can leave the shelf empty.
  Future<List<MusicPlaylist>> findPlaylistsWithSongsInCommon(
          String playlistId, List<String> savedPlaylistIds,
          {WatchVideoAccount? catalogAccount,
          void Function(List<MusicPlaylist>)? onProgress,
          required bool Function() isCurrent}) async =>
      const [];

  /// Published genre playlists supported by this catalog in this market.
  Map<String, String> genreChartsForMarket(String market) => const {};

  bool hasGenreList(String market, String genre) =>
      genreChartsForMarket(market).containsKey(genre);

  /// Reads a known chart, publishing ranked songs as its public pages arrive.
  Future<List<MusicTrack>> getChartSongs(String playlistId,
          {bool Function()? isCurrent,
          void Function(List<MusicTrack>)? onPartialResults}) async =>
      throw const MusicCatalogUnsupported();

  Future<MusicCollection> getPlaylist(String id) async =>
      throw const MusicCatalogUnsupported();

  /// Publishes ordered snapshots as validated playlist pages arrive.
  Future<MusicCollection> getPlaylistProgressively(String id,
          {required void Function(MusicCollection) onProgress,
          required bool Function() isCurrent}) =>
      getPlaylist(id);

  /// Opens a saved playlist, which may publish its last complete snapshot first.
  /// Opens a playlist whose ID came from a public Music catalog result.
  Future<MusicCollection> getPublicPlaylistProgressively(String id,
          {required void Function(MusicCollection) onProgress,
          required bool Function() isCurrent}) =>
      getPlaylistProgressively(id,
          onProgress: onProgress, isCurrent: isCurrent);

  /// The preview is display-only while the normal public load runs.
  Future<MusicCollection> getPublicPlaylistWithPreview(String id,
          {required void Function(MusicCollection, Duration validFor) onPreview,
          required void Function(MusicCollection) onProgress,
          required bool Function() isCurrent}) =>
      getPublicPlaylistProgressively(id,
          onProgress: onProgress, isCurrent: isCurrent);

  Future<MusicCollection> getSavedPlaylistProgressively(String id,
          {required void Function(MusicCollection) onProgress,
          required bool Function() isCurrent,
          bool forceRefresh = false}) =>
      getPlaylistProgressively(id,
          onProgress: onProgress, isCurrent: isCurrent);
}
