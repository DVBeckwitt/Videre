import 'package:flutter/foundation.dart';

import '../../downloads/models/downloaded_video.dart';
import '../../downloads/services/download_storage.dart';
import '../../downloads/services/explicit_music_download.dart';
import '../../utils/interfaces/db.dart';
import '../../utils/sembast_sqflite_database.dart';
import '../models/local_music_track.dart';
import '../models/on_device_music_entry.dart';
import 'local_music_library.dart';

// A hint belongs to this exact indexed object. File details verifies the
// current download and native alias again before using either date.
final _downloadAliasHints = Expando<({String profile, String video})>();

bool _currentDownloadOwner(IDbClient? database, String profileId) =>
    database == null ||
    (database is! SembastSqfDb || database.isProfileAvailable) &&
        database.profileId == profileId;

/// Resolve chronology for an already verified file without reopening it.
/// An indexed alias can supply Android dates that the managed URI lacks.
Future<OnDeviceMusicEntry?> resolveMusicDownloadEntry(
    IDbClient? database, MusicFileProbe probe,
    {LocalMusicTrack? verifiedAlias, bool Function()? isCurrent}) async {
  final file = probe.download;
  bool current() =>
      _currentDownloadOwner(database, file.profileId) &&
      isCurrent?.call() != false;
  if (!current()) return null;
  final providerAdded = probe.dateAdded ??
      (verifiedAlias?.firstSeen == false ? verifiedAlias?.dateAdded : null);
  final modified = probe.dateModified ?? verifiedAlias?.dateModified;
  // A prior catalog or File details visit may have enriched the persisted
  // record while the download manager still holds its original snapshot.
  var exactAdded = file.completedAt ?? file.providerAddedAt;
  var estimate = file.estimatedAddedAt;
  if (database != null && file.completedAt == null) {
    final fingerprint = musicDownloadFingerprint(file);
    DownloadedVideo? saved() =>
        readyMusicDownload(database, file.videoId, fingerprint: fingerprint);
    final latest = saved();
    exactAdded = latest?.completedAt ?? latest?.providerAddedAt ?? exactAdded;
    estimate ??= latest?.estimatedAddedAt;
    final observed = providerAdded ?? (estimate == null ? modified : null);
    if (exactAdded == null && observed != null) {
      final DateTime? stored;
      try {
        stored = await database.backfillMusicDownloadDate(file, observed,
            fromProvider: providerAdded != null);
      } on StateError {
        if (!_currentDownloadOwner(database, file.profileId)) return null;
        rethrow;
      }
      if (!current()) return null;
      if (stored == null) {
        final concurrent = saved();
        if (concurrent == null) return null;
        exactAdded = concurrent.completedAt ?? concurrent.providerAddedAt;
        estimate = concurrent.estimatedAddedAt;
      } else if (providerAdded != null) {
        exactAdded = stored;
      } else {
        estimate = stored;
      }
    }
  }
  return OnDeviceMusicEntry.download(file, probe.identity,
      sizeBytes: probe.byteLength,
      verifiedAdded: exactAdded ?? providerAdded,
      estimatedAdded: estimate,
      dateModified: modified);
}

/// Look up a managed alias only when File details is opened for a device row.
Future<OnDeviceMusicEntry?> resolveIndexedMusicDetails(
    LocalMusicLibrary library, IDbClient database, LocalMusicTrack track,
    {required bool Function() isCurrent, DownloadStorage? storage}) async {
  if (database is SembastSqfDb && !database.isProfileAvailable) return null;
  final profile = database.profileId;
  final selection = library.selectionId;
  final selected = library.visibleCatalogTrack(track.playbackId);
  if (selected == null) return null;
  bool current() =>
      _currentDownloadOwner(database, profile) &&
      isCurrent() &&
      library.acceptsSessionSelection(selection) &&
      identical(library.visibleTrackById(track.playbackId), track) &&
      identical(library.visibleCatalogTrack(track.playbackId), selected) &&
      library.approvedRootForTrack(selected)?.isDocumentProvider == false;
  if (!current() || !library.loaded || library.scanning) return null;
  final files = storage ?? DownloadStorage();

  Future<MusicFileProbe?> match(List<MusicFileProbe> probes) async {
    if (!current() || probes.isEmpty) return null;
    final matches =
        await library.verifiedDownloadAliases(probes, isCurrent: current);
    if (!current() || matches == null) return null;
    return probes
        .where((probe) =>
            matches[probe.download.videoId]?.contains(selected) == true)
        .firstOrNull;
  }

  Future<OnDeviceMusicEntry?> inspect(DownloadedVideo candidate,
      {String? expectedProof}) async {
    final probes = await files.probeMusicFiles(profile, [candidate],
        includeFileDates: true);
    final probe = probes.singleOrNull;
    if (!current() || probe == null) return null;
    if (expectedProof == null) {
      if (await match([probe]) == null) return null;
    } else if (probe.identity != expectedProof) {
      return null;
    }
    if (!current() ||
        readyMusicDownload(database, candidate.videoId,
                fingerprint: musicDownloadFingerprint(candidate)) ==
            null) {
      return null;
    }
    final entry = await resolveMusicDownloadEntry(database, probe,
        verifiedAlias: selected, isCurrent: current);
    if (!current() || entry == null) return null;
    _downloadAliasHints[selected] =
        (profile: profile, video: candidate.videoId);
    return entry.indexedAlias(selected);
  }

  final hint = _downloadAliasHints[selected];
  String? tried;
  if (hint?.profile == profile) {
    final file = readyMusicDownload(database, hint!.video);
    if (file != null && file.storageUri != null) {
      tried = file.videoId;
      final entry = await inspect(file);
      if (entry != null || !current()) return entry;
      _downloadAliasHints[selected] = null;
    }
  }
  // Match file identities first. Only the matching owned file needs dates.
  final shared = database.getAllDownloads().where((file) =>
      file.profileId == profile &&
      file.videoId != tried &&
      file.storageUri != null &&
      file.audioOnly &&
      file.musicMetadata != null &&
      file.downloadComplete &&
      !file.downloadFailed &&
      !file.storageFailed &&
      !file.authenticationRequired);
  if (shared.isEmpty) return null;
  final matched = await match(await files.probeMusicFiles(profile, shared));
  if (matched == null || !current()) return null;
  return inspect(matched.download, expectedProof: matched.identity);
}

/// Combines current device catalog rows with readable downloads for one profile.
class OnDeviceMusicDownloads extends ChangeNotifier {
  OnDeviceMusicDownloads({DownloadStorage? storage})
      : _storage = storage ?? DownloadStorage();

  final DownloadStorage _storage;
  String? _profile;
  int _revision = 0;
  bool _disposed = false;
  Map<String, DownloadedVideo> _requested = const {};
  Map<String, OnDeviceMusicEntry> _available = const {};
  Map<LocalMusicTrack, String> _aliases = const {};
  List<LocalMusicTrack>? _checkedTracks;

  String? aliasProof(LocalMusicTrack track) => _aliases[track];

  List<OnDeviceMusicEntry> entries(
      LocalMusicLibrary library, String profileId) {
    final visible = library.visibleTracks;
    if (_profile != profileId || _available.isEmpty) {
      return [for (final track in visible) OnDeviceMusicEntry.device(track)];
    }

    final currentAliases = {
      for (final entry in _aliases.entries)
        if (identical(library.trackById(entry.key.playbackId), entry.key))
          entry.key: entry.value,
    };
    final hidden = library.hiddenDownloadProofs;
    final indexed = currentAliases.values.toSet();
    // Until the first scan and alias check finish, app-owned downloads may
    // already be readable. Private files cannot alias the device catalog.
    final hasLocalAliasSources = library.roots.any(
        (root) => !root.isDocumentProvider && !library.isRootUnavailable(root));
    final showShared = !hasLocalAliasSources ||
        library.error != null ||
        identical(_checkedTracks, library.tracks);
    bool requested(OnDeviceMusicEntry entry) =>
        _requested[entry.download!.videoId] == entry.download;
    final listed = <String>{};
    return [
      for (final track in visible)
        if (currentAliases[track] case final proof?) ...[
          if (!hidden.contains(proof) && listed.add(proof))
            if (_available[proof] case final entry? when requested(entry))
              entry.indexedAlias(track)
            else
              OnDeviceMusicEntry.device(track),
        ] else
          OnDeviceMusicEntry.device(track),
      for (final MapEntry(key: proof, value: entry) in _available.entries)
        if (requested(entry) &&
            (showShared || entry.download!.storageUri == null) &&
            !indexed.contains(proof) &&
            !hidden.contains(proof) &&
            listed.add(proof))
          entry,
    ];
  }

  Future<void> refresh(LocalMusicLibrary library, String profileId,
      Iterable<DownloadedVideo> downloads,
      {IDbClient? database, bool Function()? isCurrent}) async {
    if (_disposed ||
        !_currentDownloadOwner(database, profileId) ||
        isCurrent?.call() == false) {
      return;
    }
    final rev = ++_revision;
    bool current() =>
        !_disposed &&
        _revision == rev &&
        _currentDownloadOwner(database, profileId) &&
        isCurrent?.call() != false;
    if (_profile != profileId) {
      _profile = profileId;
      _available = const {};
      _aliases = const {};
      _checkedTracks = null;
    }
    final requested = {
      for (final file in downloads)
        if (file.profileId == profileId) file.videoId: file,
    };
    _requested = requested;
    final available = await _storage
        .probeMusicFiles(profileId, requested.values, includeFileDates: true);
    if (!current()) return;
    final selection = library.selectionId;
    final tracks = library.tracks;
    final loaded = library.loaded && !library.scanning;
    final matches =
        await library.verifiedDownloadAliases(available, isCurrent: current);
    if (!current()) return;
    final identities = {
      for (final file in available) file.download.videoId: file.identity,
    };
    final aliases = matches == null
        ? _aliases
        : {
            for (final entry in matches.entries)
              if (identities[entry.key] case final proof?)
                for (final track in entry.value) track: proof,
          };
    if (matches != null) {
      try {
        await library.rememberHiddenDownloadAliases(aliases,
            isCurrent: current);
      } catch (_) {
        // A saved decision may already belong to a profile that just closed.
      }
    }
    if (!current()) return;
    final entries = <String, OnDeviceMusicEntry>{};
    for (final probe in available) {
      if (requested[probe.download.videoId] != probe.download ||
          entries.containsKey(probe.identity)) {
        continue;
      }
      final tracks = matches?[probe.download.videoId];
      final indexed = tracks
              ?.where((track) => !track.firstSeen && track.dateAdded != null)
              .firstOrNull ??
          tracks?.firstOrNull;
      final entry = await resolveMusicDownloadEntry(database, probe,
          verifiedAlias: indexed, isCurrent: current);
      if (!current()) return;
      if (entry != null) {
        entries[probe.identity] = entry;
        for (final track in tracks ?? const <LocalMusicTrack>[]) {
          _downloadAliasHints[track] =
              (profile: profileId, video: probe.download.videoId);
        }
      }
    }
    _available = entries;
    _aliases = aliases;
    if (loaded &&
        library.acceptsSessionSelection(selection) &&
        identical(library.tracks, tracks)) {
      _checkedTracks = tracks;
    }
    notifyListeners();
  }

  @override
  void dispose() {
    _disposed = true;
    super.dispose();
  }
}
