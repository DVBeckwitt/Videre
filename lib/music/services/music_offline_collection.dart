import 'dart:async';

import 'package:videre_proxy/videre_proxy.dart';

import '../../app/states/app.dart';
import '../../downloads/models/downloaded_video.dart';
import '../../downloads/services/download_playback_source.dart';
import '../../downloads/services/download_storage.dart';
import '../../downloads/services/explicit_music_download.dart';
import '../../player/models/backend_playback.dart';
import '../../player/models/local_music_playback.dart';
import '../../player/models/playback_queue.dart';
import '../../settings/models/db/server.dart';
import '../../utils/interfaces/db.dart';
import '../../videos/models/ided_video.dart';
import '../../videos/models/video.dart';
import '../../videos/models/watch_video_selection.dart';
import '../models/local_music_track.dart';
import 'cached_music.dart';
import 'local_music_library.dart';

// Android's storage worker uses a bounded queue shared with other file probes.
Future<void>? _pendingFileCheck;

Future<String?> _checkFile(
    DownloadedVideo file, bool Function() isCurrent) async {
  final preceding = _pendingFileCheck;
  final done = Completer<void>();
  _pendingFileCheck = done.future;
  try {
    if (preceding != null) await preceding;
    if (!isCurrent()) return null;
    return await DownloadStorage().musicFileProof(file, verifyCompletion: true);
  } finally {
    if (identical(_pendingFileCheck, done.future)) _pendingFileCheck = null;
    done.complete();
  }
}

/// Verifies the exact stored rendition and returns a pin for its current file.
/// An ordinary song supplies its playback metadata so an older download with
/// conflicting provenance cannot be used as this occurrence's rendition.
Future<String?> verifyOfflineMusicDownload({
  required IDbClient database,
  required AppState session,
  required String id,
  required String fingerprint,
  required Video? song,
  required String? pinnedFileProof,
  required bool Function() isCurrent,
  required Server? sourceAccount,
}) async {
  bool current() => database.profileId == session.profileId && isCurrent();
  if (!current()) return null;
  try {
    final file = readyMusicDownload(database, id, fingerprint: fingerprint);
    final provenance = file?.playbackProvenance;
    if (file == null ||
        (provenance != null &&
            (provenance.profileId != file.profileId ||
                provenance.accountId != file.accountId ||
                provenance.contentId != id ||
                !provenance.audioOnly ||
                provenance.container != file.container))) {
      return null;
    }
    BackendPlayback? route;
    if (song != null) {
      final server = sourceAccount;
      // Older and progressive downloads can be opened explicitly by their
      // fingerprint, but cannot establish a matching online rendition.
      if (server == null || provenance == null) return null;
      if (file.sponsorSegmentsRemoved) {
        // Offline-only lists pin the edited file explicitly. Never install it
        // as a replacement stream at a position on the uncut recording.
        if (!provenance.matchesScope(
            server: server, contentId: song.videoId, audioOnly: true)) {
          return null;
        }
        final conflicts = song.adaptiveFormats?.isNotEmpty == true
            ? matchingMusicDownloadAudio(song, server, provenance) == null
            : hasMusicDownloadTrackLabels(song, server);
        if (conflicts) {
          return null;
        }
        route = BackendPlayback(server);
      } else {
        final prepared = await prepareDownloadedPlaybackVideo(
          database: database,
          video: song,
          audioOnly: true,
          server: server,
          isCurrent: current,
          requireSelectedAccount: false,
        );
        final admitted = admittedMusicDownload(prepared);
        if (!current() ||
            admitted == null ||
            musicDownloadFingerprint(admitted) != fingerprint) {
          return null;
        }
        route = prepared!.playbackConnection;
      }
    }
    final proof = await _checkFile(file, current);
    if (!current() ||
        proof == null ||
        (pinnedFileProof != null && pinnedFileProof != proof)) {
      return null;
    }
    if (route != null && !_matchesSource(database, route)) return null;
    return current() &&
            readyMusicDownload(database, id, fingerprint: fingerprint) != null
        ? musicDownloadFileFingerprint(file, proof)
        : null;
  } catch (_) {
    return null;
  }
}

bool _matchesSource(IDbClient database, BackendPlayback route) {
  final saved = database.getAccount(route.preferredServer.accountId);
  return saved != null && route.matches(saved);
}

/// A bound recording keeps its saved account even when the Music primary changes.
Server? musicOfflineSource(IDbClient database, Video video, Server? primary) {
  final binding = CachedMusicPlayback.of(video)?.account ?? video.watchSource;
  return binding == null ? primary : binding.resolve(database);
}

/// Resolves each collection occurrence in place. Every admitted remote ID
/// carries an explicit local source so eviction or revocation cannot send the
/// filtered queue back to a streaming backend.
Future<List<Video?>> resolveOfflineMusicCollection({
  required IDbClient database,
  required AppState session,
  required List<Video> videos,
  required bool Function() isCurrent,
  required Server? sourceAccount,
  bool verifyDeviceFiles = false,
}) async {
  final resolved = List<Video?>.filled(videos.length, null);
  bool current() =>
      !session.globalLoading &&
      !session.sessionRecoveryRequired &&
      database.profileId == session.profileId &&
      isCurrent();

  if (!current() || videos.isEmpty) return resolved;
  final deviceIndices = <int>[];
  final cacheIndices = <Server, List<int>>{};
  final verifiedCache = <(Server, String, String, bool), bool>{};
  final verifiedDownloads = <(Video, String?, String, Server?), String?>{};
  for (final (index, video) in videos.indexed) {
    if (!current()) break;
    if (video.filtered ||
        video.filterHide ||
        video.isUpcoming == true ||
        video.liveNow == true) {
      continue;
    }
    if (isLocalMusicPlaybackId(video.videoId)) {
      deviceIndices.add(index);
      continue;
    }
    final pinned = video.explicitMusicDownload;
    final server = musicOfflineSource(database, video, sourceAccount);
    final cached = CachedMusicPlayback.of(video);
    if (cached != null) {
      if (pinned != null ||
          server == null ||
          cached.source(server, video.videoId) == null) {
        continue;
      }
      // The catalog lists one rendition per song. Playback opens the exact
      // rendition and may require bytes from the current range cache.
      final key =
          (server, video.videoId, cached.rendition, cached.currentRangesOnly);
      try {
        final complete = verifiedCache[key] ??=
            await PlaybackCache.musicOpening(
                    musicCacheOwnerDescriptor(server)!, video.videoId,
                    rendition: cached.rendition,
                    currentRangesOnly: cached.currentRangesOnly) ==
                MusicOpeningState.complete;
        if (complete &&
            current() &&
            _matchesSource(database, BackendPlayback(server))) {
          resolved[index] = video.copyWith(
              playbackSourceId: CachedMusicPlayback(
                  cached.owner, cached.rendition,
                  account: WatchVideoAccount.fromServer(server),
                  currentRangesOnly: cached.currentRangesOnly));
        }
      } on Exception {
        // Other queue entries may still be playable offline.
      }
      continue;
    }
    final file =
        readyMusicDownload(database, video.videoId, fingerprint: pinned);
    if (file != null && (file.playbackProvenance != null || pinned != null)) {
      final fingerprint = musicDownloadFingerprint(file);
      final descriptor = Video(
        videoId: video.videoId,
        liveNow: video.liveNow,
        adaptiveFormats: pinned == null ? video.adaptiveFormats : null,
        formatStreams: pinned == null ? video.formatStreams : null,
      );
      final key = (descriptor, pinned, fingerprint, server);
      if (!verifiedDownloads.containsKey(key)) {
        verifiedDownloads[key] = await verifyOfflineMusicDownload(
          database: database,
          session: session,
          id: video.videoId,
          fingerprint: fingerprint,
          song: pinned == null ? descriptor : null,
          pinnedFileProof:
              pinned == null ? null : pinnedMusicDownloadFileProof(pinned),
          isCurrent: current,
          sourceAccount: server,
        );
      }
      final pin = verifiedDownloads[key];
      if (pin != null) {
        resolved[index] = video.copyWith(
            explicitMusicDownload: pin,
            lengthSeconds: file.sponsorSegmentsRemoved
                ? file.lengthSeconds
                : video.lengthSeconds);
        continue;
      }
    }
    if (pinned == null && server != null) {
      (cacheIndices[server] ??= []).add(index);
    }
  }

  for (final MapEntry(key: server, value: indices) in cacheIndices.entries) {
    if (!current()) break;
    if (server.profileId != session.profileId) continue;
    final owner = cachedMusicOwner(server);
    if (owner != null) {
      try {
        final route = BackendPlayback(server);
        final matches = {
          for (final song in await listCachedMusicSongs(server))
            song.videoId: song.rendition,
        };
        if (matches.isNotEmpty &&
            current() &&
            _matchesSource(database, route)) {
          final account = WatchVideoAccount.fromServer(server);
          for (final index in indices) {
            final video = videos[index];
            final rendition = matches[video.videoId];
            if (rendition == null) continue;
            resolved[index] = video.copyWith(
                playbackSourceId:
                    CachedMusicPlayback(owner, rendition, account: account));
          }
        }
      } on Exception {
        // The cache is optional. Its absence does not hide other local sources.
      }
    }
  }

  if (current() && deviceIndices.isNotEmpty) {
    final library = LocalMusicLibrary.instance;
    try {
      await library.initialize();
      final selection = library.selectionId;
      if (current() && library.acceptsSessionSelection(selection)) {
        await library.revalidate();
        if (current() && library.acceptsSessionSelection(selection)) {
          await library.loadForPlayback(deviceIndices.map(
            (index) => localMusicTrackId(videos[index].videoId),
          ));
        }
      }
      if (current() && library.acceptsSessionSelection(selection)) {
        final readable = <LocalMusicTrack, bool>{};
        for (final index in deviceIndices) {
          final video = videos[index];
          final track = localMusicTrackForPlayback(video.videoId);
          if (track == null || library.approvedRootForTrack(track) == null) {
            continue;
          }
          if (verifyDeviceFiles) {
            // A provider may stream from the network, and a local file can
            // disappear while its root grant and indexed metadata survive.
            if (track.isDocumentProvider) continue;
            final verified = readable[track] ??=
                await library.readTrackAudioFormat(track) != null;
            if (!current() || !library.acceptsSessionSelection(selection)) {
              for (final index in deviceIndices) {
                resolved[index] = null;
              }
              break;
            }
            if (!verified) continue;
          }
          resolved[index] = video;
        }
      }
    } on Exception {
      // An unavailable device catalog does not hide owned downloads or caches.
    }
  }

  if (!current()) {
    resolved.fillRange(0, resolved.length, null);
  } else {
    // Other slots may have taken time to check. Retire a download whose
    // stored record changed after its probe, even in the same session.
    for (final (index, video) in resolved.indexed) {
      if (video?.explicitMusicDownload case final fingerprint?) {
        if (readyMusicDownload(database, video!.videoId,
                fingerprint: fingerprint) ==
            null) {
          resolved[index] = null;
        }
      }
    }
  }
  return resolved;
}

/// Checks the actual source of each queue occurrence in a single collection
/// probe. Only full entries from the native cache catalog qualify as cached.
Future<Set<String>> verifiedOfflineMusicQueueIds({
  required IDbClient database,
  required AppState session,
  required List<IdedVideo> entries,
  required bool Function() isCurrent,
  required Server? sourceAccount,
}) async {
  final videos = <Video>[];
  for (final entry in entries) {
    if (entry is Video) {
      // A prepared download-only row represents its admitted rendition even
      // if a different file for this song has since been saved.
      if (entry.downloadPlaybackOnly && entry.explicitMusicDownload == null) {
        final file = admittedMusicDownload(entry);
        if (file != null) {
          videos.add(entry.copyWith(
              explicitMusicDownload: musicDownloadFingerprint(file)));
        }
      } else {
        videos.add(entry);
      }
    } else if (entry is DownloadedVideo &&
        entry.profileId == session.profileId &&
        entry.audioOnly) {
      final device = isLocalMusicPlaybackId(entry.videoId);
      if (!device &&
          (!entry.downloadComplete ||
              entry.downloadFailed ||
              entry.authenticationRequired ||
              entry.storageFailed)) {
        continue;
      }
      videos.add(Video(
          videoId: entry.videoId,
          queueEntryId: playbackQueueId(entry),
          explicitMusicDownload: device
              ? null
              : entry.explicitMusicDownload ??
                  musicDownloadFingerprint(entry)));
    }
  }
  final resolved = await resolveOfflineMusicCollection(
      database: database,
      session: session,
      videos: videos,
      isCurrent: isCurrent,
      verifyDeviceFiles: true,
      sourceAccount: sourceAccount);
  return resolved.nonNulls.map(playbackQueueId).toSet();
}
