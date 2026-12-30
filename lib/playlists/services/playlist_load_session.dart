import 'dart:async';
import 'dart:convert';
import 'dart:math' show max;

import '../../globals.dart' as globals;
import '../../service.dart';
import '../../settings/models/db/server.dart';
import '../../settings/models/db/video_filter.dart';
import '../../settings/models/errors/no_server_selected.dart';
import '../../utils/interfaces/db.dart';
import '../../videos/models/video.dart';
import '../../videos/models/watch_video_selection.dart';
import '../models/playlist.dart';
import '../models/playlist_reference.dart';
import 'playlist_progress.dart';

class PlaylistLoadSnapshot {
  final Playlist playlist;
  final bool loading;
  final bool complete;
  final Object? error;

  const PlaylistLoadSnapshot(this.playlist,
      {required this.loading, required this.complete, this.error});
}

typedef ProgressivePlaylistFetch = Future<void> Function(
    void Function(Playlist, {required bool complete}) publish,
    bool Function() isCurrent);

/// Metadata paging belongs to the playlist playback session, not its screen.
/// The screen and player retain it independently so navigating away cannot
/// truncate the queue. Every page uses the account captured when it opened.
class PlaylistLoadSession {
  static const maximumPages = 1000;
  final IDbClient _database;
  final Service _service;
  final PlaylistProgressService? _progress;
  late bool Function() _ownerIsActive;
  final bool _refreshOnOpen;

  /// A generic restore cannot reconstruct the authorization of a live
  /// catalog queue, so those queues persist the locally admitted rows.
  final bool canReloadOnRestore;
  ProgressivePlaylistFetch? _fetchProgressively;
  bool Function()? _browserIsActive;
  Future<void>? _progressiveRequest;
  final _changes = StreamController<PlaylistLoadSnapshot>.broadcast();
  final _ready = Completer<void>();
  final _pageSignatures = <String>{};
  PlaylistReference? _reference;
  Server? _server;
  Playlist _playlist;
  bool _loading = false;
  bool _complete = false;
  Object? _error;
  int _retainers = 0;
  int _generation = 0;
  int _nextPage = 1;
  int _minimumFiltered = 0;
  int _consecutiveFiltered = 0;
  bool _started = false;
  bool _disposed = false;
  bool _hasFreshPage = false;
  bool _capturedSource = false;
  bool _sourceRestricted = false;

  PlaylistLoadSession({
    required Playlist playlist,
    required IDbClient database,
    PlaylistReference? reference,
    Service? playlistService,
    PlaylistProgressService? progress,
    bool Function()? ownerIsActive,
  })  : _database = database.forProfile(database.profileId),
        _progress = progress,
        _reference = reference,
        _refreshOnOpen = reference != null,
        _service = playlistService ?? globals.service,
        canReloadOnRestore = true,
        _playlist =
            playlist.copyWith(videos: assignPlaylistEntryIds(playlist.videos)) {
    final owner = _database.profileId;
    _ownerIsActive = ownerIsActive ?? (() => globals.db.profileId == owner);
  }

  /// Shares a catalog's validated cumulative snapshots with the player.
  /// The catalog remains responsible for pacing, filtering and source binding.
  PlaylistLoadSession.progressive({
    required Playlist playlist,
    required IDbClient database,
    required PlaylistReference reference,
    required ProgressivePlaylistFetch fetch,
    required bool Function() browserIsActive,
    required bool Function() ownerIsActive,
  })  : _database = database.forProfile(database.profileId),
        _progress = null,
        _reference = reference,
        _refreshOnOpen = false,
        _service = globals.service,
        canReloadOnRestore = false,
        _fetchProgressively = fetch,
        _browserIsActive = browserIsActive,
        _playlist = playlist {
    _ownerIsActive = ownerIsActive;
  }

  Future<void> get ready => _ready.future;
  PlaylistReference? get reference => _reference;
  Playlist get playlist => _playlist;
  List<Video> get videos => _playlist.videos;
  bool get loading => _loading;
  bool get complete => _complete;
  Object? get error => _error;
  bool get hasPlayableSnapshot => !_refreshOnOpen || _hasFreshPage;
  bool get hasWatchSource => _capturedSource;
  bool get isSourceRestricted => _sourceRestricted;
  Stream<PlaylistLoadSnapshot> get changes => _changes.stream;

  void retain() {
    if (_disposed) throw StateError('Playlist loading session is closed');
    _retainers++;
    if (!_started ||
        (_fetchProgressively != null &&
            !_loading &&
            !_complete &&
            _error == null)) {
      unawaited(_startLoad());
    }
  }

  void release() {
    if (_disposed || _retainers == 0) return;
    if (--_retainers == 0 && canReloadOnRestore) {
      _disposed = true;
      _generation++;
      if (!_ready.isCompleted) _ready.complete();
      unawaited(_changes.close());
    }
  }

  bool _hasOwner(int generation) =>
      !_disposed &&
      generation == _generation &&
      (_retainers > 0 || _browserIsActive?.call() != false);

  bool _current(int generation) => _hasOwner(generation) && _ownerIsActive();

  void _publish() {
    if (!_disposed) {
      _changes.add(PlaylistLoadSnapshot(_playlist,
          loading: _loading, complete: _complete, error: _error));
    }
  }

  Future<void> _captureSource(int generation) async {
    if (_reference != null && !_reference!.matchesOwner(_database)) {
      throw StateError('This playlist belongs to another profile');
    }
    if (_playlist.isLocal) {
      _reference ??= PlaylistReference.forPlaylist(_playlist, _database);
      try {
        final server = await _database.getCurrentlySelectedServer();
        if (_current(generation)) _server = server;
      } on NoServerSelected {
        // Local device entries and explicit offline playback need no account.
      }
      return;
    }
    final reference = _reference;
    final server = reference?.kind == PlaylistSourceKind.account
        ? reference!.resolveServer(_database)
        : await _database.getCurrentlySelectedServer();
    if (!_current(generation)) return;
    if (server == null || server.profileId != _database.profileId) {
      throw StateError('The playlist account is unavailable');
    }
    _server = server;
    _reference ??=
        PlaylistReference.forPlaylist(_playlist, _database, server: server);
  }

  // Index only the part of this immutable page snapshot already visited.
  final _entryIndex = Expando<
      ({
        Iterator<Video> remaining,
        Map<(String, String?), Video> entries,
      })>();

  Video? currentEntry(Video video) {
    final index = _entryIndex[_playlist] ??= (
      remaining: videos.iterator,
      entries: <(String, String?), Video>{},
    );
    final key = (video.videoId, video.queueEntryId);
    final cached = index.entries[key];
    if (cached != null) return cached;
    while (index.remaining.moveNext()) {
      final row = index.remaining.current;
      final occurrence = (row.videoId, row.queueEntryId);
      index.entries[occurrence] ??= row;
      if (occurrence == key) return row;
    }
    return null;
  }

  Video watchEntry(Video video) {
    if (!canReloadOnRestore) return video;
    if (_sourceRestricted) return _bindWatchEntry(_playlist, video);
    if (video.queueEntryId != null) {
      final existing = currentEntry(video);
      if (existing != null) {
        return identical(existing, video)
            ? video
            : video.copyWith(
                watchSource: existing.watchSource, isListed: existing.isListed);
      }
    }
    return _bindWatchEntry(_playlist, video);
  }

  Video _bindWatchEntry(Playlist listing, Video video,
      {bool fromCapturedOrigin = false}) {
    if (video.videoId.startsWith('device:')) return video;
    final kind = _reference?.kind;
    if (kind == PlaylistSourceKind.local &&
        (video.watchSource != null || video.canRoutePublicly)) {
      return video;
    }
    // Public routing requires the recording's own visibility. A public
    // playlist response can omit collection visibility or include unlisted
    // recordings.
    if (!_sourceRestricted &&
        kind == PlaylistSourceKind.public &&
        listing.isListed != false &&
        listing.type != invidiousPlaylist) {
      if (video.watchSource != null || video.canRoutePublicly) return video;
      final server = _server;
      // A fresh page was requested by this load session on its captured
      // account. An older row without an origin cannot prove the same thing.
      if (fromCapturedOrigin && server != null) {
        return WatchVideoSelection.bindProvisionalPlaylistMember(video, server);
      }
    }
    return WatchVideoSelection.bind(video, _server);
  }

  void _keepRestrictedSource(Playlist listing) {
    if (_sourceRestricted ||
        listing.isLocal ||
        (_reference?.kind != PlaylistSourceKind.account &&
            listing.isListed != false &&
            listing.type != invidiousPlaylist)) {
      return;
    }
    _sourceRestricted = true;
    // Rows from earlier pages and retries belong to the same collection.
    _playlist = _playlist.copyWith(
        isListed: false,
        videos: _playlist.videos
            .map((video) => _bindWatchEntry(_playlist, video))
            .toList());
  }

  Future<Playlist> _fetchPage(int page) async {
    if (_playlist.isLocal) {
      final local = _service
          .getLocalPlaylists(database: _database)
          .firstWhere((item) => item.playlistId == _playlist.playlistId);
      return local.copyWith(
          videos: await VideoFilter.filterVideos(local.videos));
    }
    final server = _server!;
    final current = _database.getAccount(server.accountId);
    if (current == null || current.url != server.url) {
      throw StateError('The playlist account is unavailable');
    }
    if (_reference!.kind == PlaylistSourceKind.account) {
      return _service.getUserPlaylist(_playlist.playlistId,
          page: page, serverOverride: current);
    }
    return _service.getPublicPlaylists(_playlist.playlistId,
        page: page, serverOverride: current, enrichResults: false);
  }

  Future<void> retry() async {
    if (_disposed || _complete) return;
    await _startLoad();
  }

  Future<void> _startLoad() {
    if (canReloadOnRestore) return _load();
    return _progressiveRequest ??=
        _load().whenComplete(() => _progressiveRequest = null);
  }

  Future<void> refresh() async {
    if (_disposed || !canReloadOnRestore) return;
    _generation++;
    _loading = false;
    _complete = false;
    _nextPage = 1;
    _minimumFiltered = 0;
    _consecutiveFiltered = 0;
    _pageSignatures.clear();
    await _load();
  }

  Future<void> _load() async {
    if (_disposed || _loading) return;
    final generation = _generation;
    final retryPage = _error == null ? null : _nextPage;
    _started = true;
    _loading = true;
    _error = null;
    _publish();
    try {
      if (_reference != null &&
          (!_reference!.matchesOwner(_database) ||
              _reference!.playlistId != _playlist.playlistId)) {
        throw StateError('The playlist source no longer matches this screen');
      }
      if (_fetchProgressively case final fetch?) {
        if (!_ready.isCompleted) _ready.complete();
        void requireCurrentOwner() {
          if (_hasOwner(generation) && !_ownerIsActive()) {
            throw StateError('The playlist connection changed.');
          }
        }

        requireCurrentOwner();
        if (!_current(generation)) return;
        await fetch((playlist, {required complete}) {
          if (!_current(generation)) return;
          if (playlist.playlistId != _reference!.playlistId) {
            throw StateError('The catalog returned another playlist');
          }
          _playlist = playlist;
          _hasFreshPage = true;
          _sourceRestricted |= playlist.isListed == false;
          _complete = complete;
          _publish();
        }, () => _current(generation));
        requireCurrentOwner();
        if (_complete) {
          // A completed queue needs only its snapshots, not the browse route.
          _fetchProgressively = null;
          _browserIsActive = null;
          _ownerIsActive = () => true;
        }
        return;
      }
      if (!_capturedSource) {
        await _captureSource(generation);
        if (!_current(generation)) return;
        _capturedSource = true;
        // The account listing labels even public bookmarks as Invidious
        // playlists. Their first playable page supplies the actual visibility.
        final serverBookmark = _refreshOnOpen &&
            _reference?.kind == PlaylistSourceKind.public &&
            _playlist.type == invidiousPlaylist;
        if (!serverBookmark) _keepRestrictedSource(_playlist);
        _playlist = _playlist.copyWith(
            videos: _playlist.videos
                .map((video) => _bindWatchEntry(_playlist, video))
                .toList());
      }
      if (!_current(generation)) return;
      if (!_ready.isCompleted) _ready.complete();
      _publish();
      // After a refresh, even a full snapshot can predate an edit. Its
      // count cannot satisfy a retry of the failed first page.
      if (generation == 0 &&
          !_refreshOnOpen &&
          _nextPage == 1 &&
          _playlist.videos.length >= _playlist.videoCount) {
        _complete = true;
        return;
      }
      final saved = _playlist.isLocal ? null : _progress?.get(_reference!);
      final resumeIndex =
          saved == null ? null : saved.indexHint + (saved.completed ? 1 : 0);
      final entryIds = PlaylistEntryIds();
      if (_nextPage > 1) {
        for (final video in _playlist.videos) {
          entryIds.addFromPage(video);
        }
      }
      Future<Playlist>? ahead;
      while (_current(generation) && !_complete) {
        if (_nextPage > maximumPages) {
          throw StateError('The playlist exceeded the page limit');
        }
        // Finish each pair (or the failed page on retry) before starting
        // another. The second response may already contain a rate limit.
        final startPair = ahead == null && _nextPage != retryPage;
        final request = ahead ?? _fetchPage(_nextPage);
        ahead = null;
        // The saved index only guides fetching. Publish an ordered prefix so
        // duplicates, filters and the player's append-only queue stay correct.
        if (startPair &&
            resumeIndex != null &&
            _nextPage > 1 &&
            _nextPage < maximumPages) {
          final seen = _playlist.videos.length + _minimumFiltered;
          final pageSize = seen ~/ (_nextPage - 1);
          if (seen + pageSize <= resumeIndex &&
              seen + pageSize < _playlist.videoCount) {
            ahead = _fetchPage(_nextPage + 1);
            // A failed/obsolete earlier page can abandon this future. Awaiting
            // it on the next iteration still reports failures for retry.
            ahead.ignore();
          }
        }
        final page = await request;
        if (!_current(generation)) return;
        if (page.playlistId != _reference!.playlistId) {
          throw StateError('The server returned another playlist');
        }
        _keepRestrictedSource(page);
        final signature = jsonEncode([
          for (final video in page.videos)
            [video.videoId, video.indexId, video.index],
          page.removedByFilter,
        ]);
        if (page.videos.isNotEmpty && !_pageSignatures.add(signature)) {
          throw StateError('The server repeated a playlist page');
        }
        // Fully hidden pages have no IDs for the signature check. Bound a
        // run by the advertised size, leaving an empty terminal page valid.
        final consecutiveFiltered = page.videos.isEmpty
            ? _consecutiveFiltered + page.removedByFilter
            : 0;
        if (page.removedByFilter > 0 && consecutiveFiltered > page.videoCount) {
          throw StateError('The server did not advance the playlist');
        }
        final merged = _nextPage == 1 ? <Video>[] : [..._playlist.videos];
        for (final video in page.videos) {
          final entry = entryIds.addFromPage(video);
          if (entry != null) {
            merged.add(_bindWatchEntry(page, entry, fromCapturedOrigin: true));
          }
        }
        // A filtered window can contain only earlier visible occurrences.
        // The signature check above still rejects repeated pages.
        if (_nextPage > 1 &&
            merged.length == _playlist.videos.length &&
            page.videos.isNotEmpty &&
            _minimumFiltered == 0 &&
            page.removedByFilter == 0) {
          throw StateError('The server did not advance the playlist');
        }
        // Overlap can consist entirely of removed rows. Without their IDs
        // only the largest single-page count is guaranteed to be distinct.
        _consecutiveFiltered = consecutiveFiltered;
        _minimumFiltered = max(_minimumFiltered, page.removedByFilter);
        _playlist = page.copyWith(
            videos: merged,
            isListed: _sourceRestricted ? false : page.isListed);
        _hasFreshPage = true;
        _nextPage++;
        _complete = _playlist.isLocal ||
            merged.length + _minimumFiltered >= page.videoCount ||
            (page.videos.isEmpty && page.removedByFilter == 0);
        _publish();
      }
    } catch (error) {
      if (_fetchProgressively == null
          ? _current(generation)
          : _hasOwner(generation)) {
        _error = error;
      }
    } finally {
      if (!_ready.isCompleted && generation == _generation) _ready.complete();
      if (!_disposed && generation == _generation) {
        _loading = false;
        _publish();
      }
    }
  }
}
