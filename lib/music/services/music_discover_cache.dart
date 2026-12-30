import 'dart:convert';

import 'package:crypto/crypto.dart';
import 'package:flutter/foundation.dart';

import '../../content_filter/community_models.dart';
import '../../network/socks_proxy.dart';
import '../../settings/models/db/server.dart';
import '../../settings/models/db/settings.dart';
import '../../utils/interfaces/db.dart';
import '../../videos/models/watch_video_selection.dart';
import '../models/music_charts.dart';
import '../models/music_collection.dart';
import '../models/music_library_entry.dart';
import '../models/music_track.dart';
import '../models/song_artwork.dart';
import 'music_availability_history.dart';
import 'music_video_match.dart';

/// Warm catalog snapshots for Discover. Playback sources are resolved afresh
/// when a track is opened. Verified public metadata can seed another profile's
/// shelves until that profile's own instance answers.
class MusicDiscoverCache {
  static final _stores = Expando<Map<String, _DiscoverStore>>();
  static final _publicStores = Expando<_DiscoverStore>();
  static const _maximumGridSongs = 45;
  static const _maximumPreviewSongs = 20;
  static const maximumSearchPages = 15;
  static const _maximumChartTracks = 100;
  static const _maximumReleases = 20;

  factory MusicDiscoverCache.forProfile(IDbClient database, String profileId,
      {required Server source,
      required String country,
      required String filters,
      required SocksProxyConfig proxy}) {
    final account = WatchVideoAccount.fromServer(source);
    final headers = source.customHeaders.entries.toList()
      ..sort((left, right) => left.key.compareTo(right.key));
    // Session credentials only affect the fingerprint. Persisted rows hold
    // public metadata and, for charts, only the established account identity.
    final scope = _digest([
      account.toJson(),
      source.gatewayEnabled,
      source.authToken,
      source.sidCookie,
      for (final header in headers) [header.key, header.value],
      source.backendSelector?.toJson(),
      country,
      filters,
      if (proxy.enabled) proxy.toJson(),
    ]);
    final store = (_stores[database] ??= {}).putIfAbsent(
        profileId,
        () => _DiscoverStore(
            database.forProfile(profileId), musicDiscoverCacheSettingName));
    final publicStore = _publicStores[database] ??=
        _DiscoverStore(database, musicPublicDiscoverCacheSettingName);
    final publicScope = _digest([country, _publicFilterPolicy(filters)]);
    return MusicDiscoverCache._(
        store,
        publicStore,
        account,
        source.url,
        scope,
        publicScope,
        MusicAvailabilityHistory.forConnection(
            database.forProfile(profileId), source));
  }

  MusicDiscoverCache._(this._store, this._publicStore, this._account,
      this._instanceUrl, this._scope, this._publicScope, this.availability);

  final MusicAvailabilityHistory availability;

  final _DiscoverStore _store;
  final _DiscoverStore _publicStore;
  final WatchVideoAccount _account;
  final String _instanceUrl;
  final String _scope;
  final String _publicScope;
  late final String _origin = _digest(_account.toJson());

  static String _digest(Object? key) =>
      sha256.convert(utf8.encode(jsonEncode(key))).toString();

  static String filterFingerprint(IDbClient database) => jsonEncode([
        for (final filter in database.getAllFilters())
          [filter.uuid, filter.toJson()],
      ]);

  static Object _publicFilterPolicy(String filters) {
    try {
      final rules = jsonDecode(filters);
      if (rules is List &&
          rules.every(
              (row) => row is List && row.length == 2 && row[1] is Map)) {
        return [for (final row in rules) jsonEncode(row[1])]..sort();
      }
    } on FormatException {
      // Keep an unrecognized policy separate from verified policy matches.
    }
    return filters;
  }

  String _key(String shelf, String? selection) =>
      _digest([_scope, shelf, selection]);

  // Retain existing keys for general and saved-artist shelves. Interest
  // queries are private to this profile and never enter the public store.
  String _songKey(String? artist, String? interest) => interest == null
      ? _key('songs', artist)
      : _digest([_scope, 'interest-songs', artist, interest]);

  String _publicKey(String shelf, String? selection) =>
      _digest([_publicScope, shelf, selection]);

  String _chartAccessKey(String playlistId) =>
      _digest([_origin, 'chart-access', playlistId]);

  bool get discoveryChartDenied =>
      _store.chartDenied(_chartAccessKey(musicCharts.first.playlistId));

  ValueListenable<int> get discoveryChartAccess =>
      chartAccess(musicCharts.first.playlistId);

  List<dynamic>? _publicRows(String shelf, String? selection) {
    final key = _publicKey(shelf, selection);
    if (_publicStore.snapshotInvalidated(key)) return null;
    final rows = _publicStore.read(key);
    // A connection whose credentials changed must refresh its own results.
    if (rows?.firstOrNull case {'origin': final String origin}
        when origin != _origin) {
      return rows!.skip(1).toList();
    }
    return null;
  }

  Future<void> _writePublic(
      String shelf, String? selection, List<Map<String, Object?>> rows,
      {required bool Function() isCurrent,
      bool partial = false,
      bool allowEmpty = false}) {
    if (rows.isEmpty && !allowEmpty) return Future.value();
    return _publicStore.write(
        _publicKey(shelf, selection),
        [
          {'origin': _origin},
          ...rows
        ],
        isCurrent,
        partial: partial);
  }

  List<MusicTrack>? readSongs(String? artist) =>
      readOwnSongs(artist) ??
      (artist == null
          ? _readTracks(_publicRows('songs', null), _maximumPreviewSongs)
          : null);

  bool _canUseInterest(String? interest) =>
      interest == null || _store.allowInterests;

  List<dynamic>? _songRows(String? artist, String? interest) =>
      _canUseInterest(interest)
          ? _store.read(_songKey(artist, interest))
          : null;

  /// Display metadata in this profile's order, without another connection's
  /// portable preview. The caller must check current visibility and playback.
  List<MusicTrack>? readOwnSongs(String? artist, {String? interest}) =>
      _readTracks(_songRows(artist, interest), _maximumGridSongs,
          allowBound:
              artist == null && interest == null && !discoveryChartDenied);

  static int? _updatedAt(List<dynamic>? rows) {
    if (rows?.firstOrNull case {'updatedAt': final int milliseconds}
        when milliseconds > 0 && milliseconds <= 8640000000000000) {
      return milliseconds;
    }
    return null;
  }

  String? latestInterest(Iterable<String> interests) {
    if (!_store.allowInterests) return null;
    final active = {
      for (final interest in interests)
        if (interest.isNotEmpty) _songKey(null, interest): interest,
    };
    if (active.isEmpty) return null;
    final now = DateTime.now().millisecondsSinceEpoch;
    final candidates = [
      for (final (index, entry) in _store.completeSnapshots.indexed)
        if (active[entry.key] case final interest?)
          if (_updatedAt(entry.value) case final time? when time <= now)
            (interest: interest, time: time, index: index, rows: entry.value),
    ]..sort((a, b) => a.time == b.time
        ? b.index.compareTo(a.index)
        : b.time.compareTo(a.time));
    for (final candidate in candidates) {
      if (_tracks(candidate.rows, _maximumGridSongs, allowBound: false)
          .isNotEmpty) {
        return candidate.interest;
      }
    }
    return null;
  }

  /// Only a complete snapshot from this connection can defer a lookup.
  /// Portable previews and partial or older snapshots still need a refresh.
  DateTime? songsUpdatedAt(String? artist, {String? interest}) {
    final rows = _songRows(artist, interest);
    if (_updatedAt(rows) case final milliseconds?) {
      if (_tracks(rows, _maximumGridSongs,
              allowBound:
                  artist == null && interest == null && !discoveryChartDenied)
          .isNotEmpty) {
        return DateTime.fromMillisecondsSinceEpoch(milliseconds);
      }
    }
    return null;
  }

  int songRotation(String? artist, {String? interest}) {
    final rows = _songRows(artist, interest);
    if (rows?.firstOrNull case {'rotation': final int value} when value > 0) {
      return value;
    }
    return 0;
  }

  /// Higher generations joined this selection more recently. Legacy rows
  /// predate every known batch and share generation zero.
  Map<String, int> songAges(String? artist, {String? interest}) {
    final rows = _songRows(artist, interest);
    if (rows == null) return {};
    final allowBound =
        artist == null && interest == null && !discoveryChartDenied;
    return {
      for (final row in rows.take(_maximumGridSongs))
        if (_decodeTrack(row, allowBound: allowBound, chart: false)
            case final song? when !availability.recentlyMissing(song.videoId))
          song.videoId: _songAge(row['songAge']),
    };
  }

  // Keep generations exact even when a JSON reader uses double precision.
  static const _maximumGeneration = 0x1fffffffffffff;

  static int _songAge(Object? value) =>
      value is int && value >= 0 && value <= _maximumGeneration ? value : 0;

  static void _stampAges(
      List<Map<String, Object?>> rows, List<dynamic>? previous) {
    final ages = {
      for (final row in (previous ?? const []).take(_maximumGridSongs))
        if (row case {'song': {'id': final String id}})
          id: _songAge(row['songAge']),
    };
    final latest = ages.values.fold(0, (a, b) => a > b ? a : b);
    final next = latest == _maximumGeneration ? latest : latest + 1;
    for (final row in rows) {
      if (row['song'] case {'id': final String id}) {
        final age = ages[id] ?? next;
        if (age == 0) continue;
        row['songAge'] = age;
        if (!_DiscoverStore.fitsRow(row)) row.remove('songAge');
      }
    }
  }

  // The first response may have contributed only a couple of playable
  // recordings. Resume after the last page used to fill this profile's grid.
  int songsNextPage(String? artist, {String? interest}) {
    final rows = _songRows(artist, interest);
    if (rows?.firstOrNull case {'nextPage': final int page}
        when page >= 1 && page <= maximumSearchPages + 1) {
      return page;
    }
    return 2;
  }

  Future<void> writeSongs(String? artist, List<MusicTrack> songs,
          {required bool Function() isCurrent,
          String? interest,
          DateTime? updatedAt,
          int rotation = 0,
          int? nextPage,
          List<MusicTrack> publicCandidates = const []}) =>
      _saveSongs(artist, songs, publicCandidates, isCurrent,
          interest: interest,
          updatedAt: updatedAt ?? DateTime.now(),
          rotation: rotation,
          nextPage: nextPage);

  Future<void> writePartialSongs(String? artist, List<MusicTrack> verified,
          {List<MusicTrack>? publicCandidates,
          required bool Function() isCurrent}) =>
      _saveSongs(artist, verified, publicCandidates ?? verified, isCurrent);

  Future<void> _saveSongs(String? artist, List<MusicTrack> songs,
      List<MusicTrack> publicCandidates, bool Function() isCurrent,
      {String? interest,
      DateTime? updatedAt,
      int rotation = 0,
      int? nextPage}) async {
    if (!isCurrent() || !_canUseInterest(interest)) return;
    final partial = updatedAt == null;
    final general = artist == null && interest == null;
    final rows = _trackRows(songs, _maximumGridSongs, allowBound: general);
    while (updatedAt != null && rows.isNotEmpty) {
      rows.first['updatedAt'] = updatedAt.millisecondsSinceEpoch;
      if (artist == null) {
        rows.first['mainGrid'] = general ? 'general' : 'personal';
      }
      if (rotation > 0) rows.first['rotation'] = rotation;
      if (nextPage != null) {
        // A response can span the cache boundary. Resume on that page,
        // excluding the IDs we kept, so the remaining songs are not lost.
        rows.first['nextPage'] =
            songs.length > _maximumGridSongs && nextPage > 2
                ? nextPage - 1
                : nextPage;
      }
      if (_DiscoverStore.fitsRow(rows.first)) break;
      rows.removeAt(0);
    }
    // The metadata already belongs to this captured profile and connection,
    // even if the view changes while the write is queued.
    await Future.wait([
      _store.write(
          _songKey(artist, interest), rows, () => _canUseInterest(interest),
          partial: partial, trackSongAges: !partial),
      if (general)
        _writePublic('songs', null,
            _trackRows(publicCandidates, _maximumPreviewSongs, portable: true),
            isCurrent: () => true, partial: partial),
    ]);
  }

  List<MusicTrack>? readGenre(String genre) =>
      readOwnGenre(genre) ??
      _readTracks(_publicRows('genre', genre), _maximumPreviewSongs);

  List<MusicTrack>? readOwnGenre(String genre) {
    final key = _key('genre', genre);
    final rows = _store.read(key);
    if (_store.snapshotInvalidated(key) || rows?.isEmpty == true) {
      return const [];
    }
    return _readTracks(rows, _maximumPreviewSongs);
  }

  Future<void> clearGenre(String genre, {required bool Function() isCurrent}) {
    if (!isCurrent()) return Future.value();
    return _store.invalidate(_key('genre', genre), keepEmpty: true);
  }

  Future<void> writeGenre(String genre, List<MusicTrack> songs,
      {required bool Function() isCurrent}) async {
    if (!isCurrent()) return;
    await Future.wait([
      _store.write(_key('genre', genre),
          _trackRows(songs, _maximumPreviewSongs), () => true),
      _writePublic('genre', genre,
          _trackRows(songs, _maximumPreviewSongs, portable: true),
          isCurrent: () => true),
    ]);
  }

  List<MusicTrack>? readChart(String playlistId) {
    if (_store.chartDenied(_chartAccessKey(playlistId))) return null;
    final key = _key('chart', playlistId);
    final rows = _store.read(key);
    // An empty snapshot still represents a known result for this connection.
    return _readTracks(
        rows ?? _publicRows('chart', playlistId), _maximumChartTracks,
        allowBound: rows != null, chart: true);
  }

  ValueListenable<int> chartAccess(String playlistId) =>
      _store.chartAccess(_chartAccessKey(playlistId));

  Future<void> writeChart(String playlistId, List<MusicTrack> songs,
      {required bool Function() isCurrent}) async {
    final accessKey = _chartAccessKey(playlistId);
    final access = _store.chartAccess(accessKey);
    final revision = access.value;
    bool current() => access.value == revision && isCurrent();
    if (!current()) return;
    final rows =
        _trackRows(songs, _maximumChartTracks, allowBound: true, chart: true);
    final public =
        _trackRows(songs, _maximumChartTracks, portable: true, chart: true);
    await Future.wait([
      _store.write(_key('chart', playlistId), rows, current,
          allowEmpty: songs.isEmpty, verifiedChart: accessKey),
      // The shared chart must preserve the ranking, including its first row.
      if (public.length == songs.length && public.every(_DiscoverStore.fitsRow))
        _writePublic('chart', playlistId, public,
            isCurrent: current, allowEmpty: true),
    ]);
  }

  Future<void> invalidateChart(String playlistId,
      {required bool Function() isCurrent}) async {
    if (!isCurrent()) return;
    await Future.wait([
      _store.denyChart(_chartAccessKey(playlistId), _key('chart', playlistId)),
      _publicStore.invalidate(_publicKey('chart', playlistId)),
    ]);
  }

  List<MusicCollection>? readReleases(String artistId) {
    final key = _key('releases', artistId);
    final rows = _store.read(key);
    // A confirmed empty page also supersedes the shared preview.
    if (_store.snapshotInvalidated(key) || rows?.isEmpty == true) {
      return const [];
    }
    return _readReleases(rows) ??
        _readReleases(_publicRows('releases', artistId), portable: true);
  }

  List<MusicCollection>? _readReleases(List<dynamic>? rows,
          {bool portable = false}) =>
      _nonEmpty([
        for (final row in (rows ?? const []).take(_maximumReleases))
          if (MusicLibraryEntry.tryParse(row) case final entry?
              when entry.kind == MusicLibraryKind.playlist &&
                  entry.isListed != false &&
                  (!portable || entry.isListed == true) &&
                  entry.watchSource == null)
            MusicCollection(
              id: entry.id,
              title: entry.title,
              artists: [if (entry.subtitle.isNotEmpty) entry.subtitle],
              thumbnails: entry.thumbnails,
              isListed: entry.isListed,
            ),
      ]);

  Future<void> writeReleases(String artistId, List<MusicCollection> releases,
      {required bool Function() isCurrent}) async {
    if (!isCurrent()) return;
    final rows = [
      for (final release in releases.take(_maximumReleases))
        if (release.isListed != false && release.catalogAccount == null)
          if (MusicLibraryEntry.tryParse(
                  MusicLibraryEntry.collection(release, album: false).toJson())
              case final entry?)
            entry.toJson(),
    ];
    await Future.wait([
      _store.write(_key('releases', artistId), rows, () => true),
      _writePublic(
          'releases',
          artistId,
          [
            for (final row in rows)
              if (row['isListed'] == true) {...row, 'thumbnails': const []},
          ],
          isCurrent: () => true),
    ]);
  }

  Future<void> clearReleases(String artistId,
      {required bool Function() isCurrent}) async {
    if (!isCurrent()) return;
    await Future.wait([
      _store.invalidate(_key('releases', artistId), keepEmpty: true),
      _publicStore.invalidate(_publicKey('releases', artistId)),
    ]);
  }

  bool _canCacheTrack(bool? listed, WatchVideoAccount? source,
          {required bool allowBound}) =>
      (listed == true && source == null) ||
      // Built-in charts, including the general For You fallback, can omit
      // visibility. These rows retain their original account binding.
      (allowBound && listed == null && source?.asBound() == _account);

  static int? _chartIndex(Object? value) =>
      value is int && value >= 0 && value < _maximumChartTracks ? value : null;

  List<MusicTrack>? _readTracks(List<dynamic>? rows, int maximum,
          {bool allowBound = false, bool chart = false}) =>
      _nonEmpty(_tracks(rows, maximum, allowBound: allowBound, chart: chart)
          .toList());

  // A timestamp check needs only the first restorable track, not a second
  // decode of all five pages on the foreground path.
  Iterable<MusicTrack> _tracks(List<dynamic>? rows, int maximum,
      {required bool allowBound, bool chart = false}) sync* {
    for (final row in (rows ?? const []).take(maximum)) {
      if (_decodeTrack(row, allowBound: allowBound, chart: chart)
          case final track? when !availability.recentlyMissing(track.videoId)) {
        yield track;
      }
    }
  }

  List<Map<String, Object?>> _trackRows(List<MusicTrack> songs, int maximum,
      {bool allowBound = false, bool portable = false, bool chart = false}) {
    final seen = <String>{};
    return [
      for (final song in songs.take(maximum))
        if (song.playbackVideo == null &&
            (!portable || !song.discoveryPreview) &&
            automaticMusicCandidate(song.toVideo()) &&
            _canCacheTrack(song.isListed, song.watchSource,
                allowBound: allowBound) &&
            seen.add(song.videoId))
          if (_encodeSong(song, portable: portable) case final entry?)
            {
              'song': entry.toJson(),
              if (chart)
                if (_chartIndex(song.playlistIndex) case final index?)
                  'chartIndex': index,
              if (song.discoveryPreview) 'preview': true,
              if (normalizeChannelId(song.uploaderChannelId) case final id?)
                'authorId': id,
              if (channelHandleFromAuthorUrl(song.uploaderChannelUrl)
                  case final handle?)
                'handle': handle,
              if (_displayName(song.uploaderName) case final author?)
                'author': author,
            },
    ];
  }

  MusicLibraryEntry? _encodeSong(MusicTrack song, {required bool portable}) {
    final row = song.toVideo();
    final video = row.musicMetadata?.versionOrigin == null
        ? row
        : row.copyWith(
            musicMetadata: row.musicMetadata!.withVersionOrigin(null));
    if (!portable) {
      return MusicLibraryEntry.tryParse(MusicLibraryEntry.song(video).toJson());
    }
    final thumbnails = stockSongThumbnails(song.videoId, video.videoThumbnails,
        artTrack: song.isArtTrack, instanceUrl: _instanceUrl);
    return MusicLibraryEntry.tryParse(MusicLibraryEntry.song(video.copyWith(
      musicMetadata: video.musicMetadata?.withThumbnails(const []),
      videoThumbnails: thumbnails,
    )).toJson());
  }

  MusicTrack? _decodeTrack(Object? row,
      {required bool allowBound, required bool chart}) {
    if (row is! Map) return null;
    final entry = MusicLibraryEntry.tryParse(row['song']);
    if (entry == null ||
        entry.kind != MusicLibraryKind.song ||
        !_canCacheTrack(entry.isListed, entry.watchSource,
            allowBound: allowBound)) {
      return null;
    }
    final video = entry.toVideo();
    final handle = normalizeChannelHandle(_displayName(row['handle']));
    return MusicTrack(
      videoId: entry.id,
      title: entry.title,
      artists: [if (entry.subtitle.isNotEmpty) entry.subtitle],
      artistCredits: entry.artistCredits,
      uploaderChannelId: normalizeChannelId(_displayName(row['authorId'])),
      uploaderChannelUrl: handle == null
          ? null
          : Uri(pathSegments: ['', '@$handle']).toString(),
      uploaderName: _displayName(row['author']),
      albumPlaylistId: entry.albumPlaylistId,
      albumTitle: entry.album,
      durationSeconds: entry.durationSeconds,
      playlistIndex: chart ? _chartIndex(row['chartIndex']) : null,
      thumbnails: entry.coverThumbnails,
      videoThumbnails: video.videoThumbnails,
      isArtTrack: entry.isArtTrack,
      discoveryPreview: row['preview'] == true,
      isListed: entry.isListed,
      watchSource: entry.watchSource,
    );
  }

  static String? _displayName(Object? value) {
    if (value is! String || value.length > 1024) return null;
    final clean = value.replaceAll(RegExp(r'[\x00-\x1f\x7f-\x9f]'), ' ').trim();
    return clean.isEmpty ? null : clean;
  }

  static List<T>? _nonEmpty<T>(List<T> values) =>
      values.isEmpty ? null : List.unmodifiable(values);
}

class _DiscoverStore {
  static const _maximumSnapshots = 32;
  static const _maximumChartDenials = 64;
  static const _maximumCharacters = 768 * 1024;
  static const _maximumRowCharacters = 7000;
  static final _keyPattern = RegExp(r'^[a-f0-9]{64}$');

  _DiscoverStore(this.database, this.settingName);

  final IDbClient database;
  final String settingName;
  final _chartAccess = <String, WeakReference<ValueNotifier<int>>>{};
  final _pendingChartDenials = <String>{};
  final _invalidatedSnapshots = <String, _SnapshotInvalidation>{};
  String? _lastValue;
  Map<String, List<dynamic>> _snapshots = const {};
  Set<String> _deniedCharts = const {};
  Set<String> _partialSnapshots = const {};
  Future<void> _writes = Future.value();

  List<dynamic>? read(String key) => _load()[key];

  bool get allowInterests {
    try {
      return !database.musicHistoryRecordingPaused;
    } on Object {
      return false;
    }
  }

  Iterable<MapEntry<String, List<dynamic>>> get completeSnapshots =>
      _load().entries.where((entry) =>
          !_partialSnapshots.contains(entry.key) &&
          !snapshotInvalidated(entry.key));

  bool snapshotInvalidated(String key) =>
      _invalidatedSnapshots.containsKey(key);

  bool chartDenied(String key) {
    _load();
    return _pendingChartDenials.contains(key) || _deniedCharts.contains(key);
  }

  ValueNotifier<int> chartAccess(String key) {
    final current = _chartAccess[key]?.target;
    if (current != null) return current;
    _chartAccess.removeWhere((_, reference) => reference.target == null);
    final access = ValueNotifier<int>(0);
    _chartAccess[key] = WeakReference(access);
    return access;
  }

  Map<String, List<dynamic>> _load({bool requireReadable = false}) {
    final String? value;
    try {
      value = database.getSettings(settingName)?.value;
    } on Object {
      if (requireReadable) rethrow;
      // An unavailable profile store must not block fresh discovery.
      return const {};
    }
    if (value == _lastValue) return _snapshots;
    _lastValue = value;
    _snapshots = const {};
    _deniedCharts = const {};
    _partialSnapshots = const {};
    if (value == null || value.length > _maximumCharacters) return _snapshots;
    try {
      final json = jsonDecode(value);
      if (json case {'version': 1, 'snapshots': final Map snapshots}) {
        _snapshots = {
          for (final entry in snapshots.entries.take(_maximumSnapshots))
            if (entry.key case final String key when _keyPattern.hasMatch(key))
              if (entry.value case final List rows) key: rows,
        };
        if (json case {'deniedCharts': final List denied}) {
          _deniedCharts = {
            for (final entry in denied.take(_maximumChartDenials))
              if (entry case final String key when _keyPattern.hasMatch(key))
                key,
          };
        }
        if (json case {'partialSnapshots': final List partials}) {
          _partialSnapshots = {
            for (final entry in partials.take(_maximumSnapshots))
              if (entry case final String key when _snapshots.containsKey(key))
                key,
          };
        }
      }
    } on FormatException {
      // A damaged cache is equivalent to a first visit.
    }
    return _snapshots;
  }

  Future<void> write(
      String key, List<Map<String, Object?>> rows, bool Function() isCurrent,
      {bool partial = false,
      bool allowEmpty = false,
      String? verifiedChart,
      bool trackSongAges = false}) {
    final bounded = rows.where(fitsRow).toList();
    if (bounded.isEmpty && !(allowEmpty && rows.isEmpty)) {
      if (verifiedChart == null) return Future.value();
      return _save(key, null, isCurrent,
          verifiedChart: verifiedChart, keepSnapshot: true);
    }
    return _save(key, bounded, isCurrent,
        partial: partial,
        trackSongAges: trackSongAges,
        verifiedChart: verifiedChart,
        replacedInvalidation: _invalidatedSnapshots[key]);
  }

  static bool fitsRow(Map<String, Object?> row) =>
      jsonEncode(row).length <= _maximumRowCharacters;

  Future<void> invalidate(String key, {bool keepEmpty = false}) {
    // A failed disk write must not make retired rows visible again.
    _invalidatedSnapshots.remove(key);
    _invalidatedSnapshots[key] = _SnapshotInvalidation(keepEmpty);
    if (_invalidatedSnapshots.length > _maximumChartDenials) {
      _invalidatedSnapshots.remove(_invalidatedSnapshots.keys.first);
    }
    return _save(key, null, () => true, replayOnly: true);
  }

  Future<void> denyChart(String accessKey, String snapshotKey) {
    _pendingChartDenials
      ..remove(accessKey)
      ..add(accessKey);
    _trimDenials(_pendingChartDenials);
    chartAccess(accessKey).value++;
    return _save(snapshotKey, null, () => true);
  }

  static void _trimDenials(Set<String> keys) {
    while (keys.length > _maximumChartDenials) {
      keys.remove(keys.first);
    }
  }

  String? _latestMainGrid(
      Map<String, List<dynamic>> snapshots, Set<String> partials) {
    if (settingName != musicDiscoverCacheSettingName) return null;
    final now = DateTime.now().millisecondsSinceEpoch;
    final personal = allowInterests;
    String? latest;
    var mostRecent = 0;
    for (final entry in snapshots.entries) {
      if (partials.contains(entry.key)) continue;
      if (entry.value.firstOrNull case {'mainGrid': final String kind}
          when kind == 'general' || kind == 'personal' && personal) {
        final time = MusicDiscoverCache._updatedAt(entry.value);
        if (time != null && time <= now && time >= mostRecent) {
          latest = entry.key;
          mostRecent = time;
        }
      }
    }
    return latest;
  }

  Future<void> _save(
      String key, List<Map<String, Object?>>? rows, bool Function() isCurrent,
      {bool partial = false,
      bool trackSongAges = false,
      String? verifiedChart,
      bool keepSnapshot = false,
      bool replayOnly = false,
      _SnapshotInvalidation? replacedInvalidation}) {
    return _writes = _writes.then((_) async {
      try {
        if (!isCurrent()) return;
        final snapshots = {..._load(requireReadable: true)};
        final partials = {..._partialSnapshots};
        final pendingInvalidations = {
          for (final entry in _invalidatedSnapshots.entries)
            if (!entry.value.persisted) entry.key: entry.value,
        };
        for (final entry in pendingInvalidations.entries) {
          snapshots.remove(entry.key);
          partials.remove(entry.key);
          if (entry.value.keepEmpty) snapshots[entry.key] = const [];
        }
        final invalidation = _invalidatedSnapshots[key];
        final existingRows = snapshots[key];
        final replaceSnapshot = !replayOnly &&
            (invalidation == null ||
                identical(invalidation, replacedInvalidation)) &&
            (!partial ||
                existingRows == null ||
                (partials.contains(key) &&
                    rows != null &&
                    rows.length > existingRows.length));
        final pendingDenials = {..._pendingChartDenials};
        final denials = {..._deniedCharts}
          ..removeAll(pendingDenials)
          ..addAll(pendingDenials);
        final clearedDenial = denials.remove(verifiedChart);
        final verifiedAccess =
            verifiedChart == null ? null : chartAccess(verifiedChart);
        final verifiedRevision = verifiedAccess?.value;
        _trimDenials(denials);
        final previous =
            replaceSnapshot && !keepSnapshot ? snapshots.remove(key) : null;
        if ((rows == null || !replaceSnapshot) &&
            previous == null &&
            pendingInvalidations.isEmpty &&
            pendingDenials.isEmpty &&
            !clearedDenial) {
          return;
        }
        if (replaceSnapshot && !keepSnapshot) {
          if (trackSongAges && rows != null) {
            // Pagination can enqueue a second save before the first commits.
            MusicDiscoverCache._stampAges(
                rows, partials.contains(key) ? null : previous);
          }
          partials.remove(key);
          // Insert updated entries last so pruning removes older entries first.
          if (rows != null) {
            snapshots[key] = rows;
            if (partial) partials.add(key);
          }
        }
        late final mainGrid = _latestMainGrid(snapshots, partials);
        void removeOldest() {
          final oldest = snapshots.keys.first;
          final keepFirst = snapshots.length > 1 && oldest == mainGrid;
          snapshots.remove(keepFirst ? snapshots.keys.elementAt(1) : oldest);
        }

        while (snapshots.length > _maximumSnapshots) {
          removeOldest();
        }
        String encode() {
          final retainedPartials =
              partials.where(snapshots.containsKey).toList();
          return jsonEncode({
            'version': 1,
            'snapshots': snapshots,
            if (denials.isNotEmpty) 'deniedCharts': denials.toList(),
            if (retainedPartials.isNotEmpty)
              'partialSnapshots': retainedPartials,
          });
        }

        var value = encode();
        while (value.length > _maximumCharacters && snapshots.isNotEmpty) {
          removeOldest();
          value = encode();
        }
        if (value.length <= _maximumCharacters) {
          await database.saveSetting(SettingsValue(settingName, value));
          for (final entry in pendingInvalidations.entries) {
            entry.value.persisted =
                !entry.value.keepEmpty || snapshots[entry.key]?.isEmpty == true;
          }
          if (replaceSnapshot &&
              rows != null &&
              snapshots.containsKey(key) &&
              replacedInvalidation != null &&
              identical(_invalidatedSnapshots[key], replacedInvalidation)) {
            _invalidatedSnapshots.remove(key);
          }
          _pendingChartDenials
              .removeAll(pendingDenials.where((key) => key != verifiedChart));
          if (verifiedChart != null &&
              verifiedAccess?.value == verifiedRevision) {
            _pendingChartDenials.remove(verifiedChart);
          }
        }
      } on Object {
        // Cache writes cannot turn a successful network refresh into a failure.
      }
    });
  }
}

class _SnapshotInvalidation {
  _SnapshotInvalidation(this.keepEmpty);

  final bool keepEmpty;
  bool persisted = false;
}
