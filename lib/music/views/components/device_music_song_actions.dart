import 'package:flutter/material.dart';
import 'package:flutter_bloc/flutter_bloc.dart';

import '../../../globals.dart';
import '../../../l10n/generated/app_localizations.dart';
import '../../../main.dart' show isTv;
import '../../../player/states/player.dart';
import '../../../recommendations/recommendation_service.dart';
import '../../../utils.dart' show selectKeys;
import '../../models/music_library_entry.dart';
import '../../models/device_playlist_track.dart';
import '../../models/local_music_track.dart';
import '../../models/on_device_music_entry.dart';
import '../../services/local_music_library.dart';
import '../../services/local_music_lyrics_authoring.dart';
import '../screens/music.dart';
import 'local_music_exclusions.dart';
import 'local_music_folder.dart' show renameLocalMusicTrack;
import 'local_music_tag_editor.dart';
import 'music_file_sharing.dart';
import 'music_library_actions.dart';
import 'music_ringtone.dart';
import 'music_track_details.dart';

Future<void> showOnDeviceSongMenu(
  BuildContext context,
  OnDeviceMusicEntry entry, {
  required LocalMusicLibrary library,
  required bool Function() isCurrent,
  Future<void> Function()? onPlay,
  VoidCallback? onSelectSong,
  Future<void> Function(LocalMusicTrack track)? onHide,
  OnDeviceMusicEntry? Function()? resolveEntry,
  Future<void> Function()? playSingleSong,
}) async {
  final selection = library.selectionId;
  final profile = library.visibilityProfile;
  final track = entry.deviceTrack;
  final locals = AppLocalizations.of(context)!;
  OnDeviceMusicEntry? liveEntry() {
    if (!context.mounted ||
        !isCurrent() ||
        library.visibilityProfile != profile) {
      return null;
    }
    if (track != null &&
        (!library.acceptsSessionSelection(selection) ||
            library.trackById(track.playbackId)?.uri != track.uri)) {
      return null;
    }
    final latest = resolveEntry == null ? entry : resolveEntry();
    return latest?.id == entry.id && latest?.deviceTrack?.uri == track?.uri
        ? latest
        : null;
  }

  bool currentSource() => liveEntry() != null;
  if (!currentSource()) return;
  Future<void> playSingle() =>
      playSingleSong?.call() ??
      MusicScreen.playOnDeviceTracks(context, [entry],
          isCurrent: currentSource);
  ({PlayerCubit player, int generation, String profile})? requestTarget;
  final download = entry.download;
  final recommendationSong = track != null
      ? devicePlaylistVideo(track)
      : download == null
          ? null
          : catalogMusicVideoForPlayback(download);
  final recommendations = RecommendationService.forCurrentProfile();
  final canSaveDevice = track != null && devicePlaylistVideo(track) != null;
  MusicRingtoneSource? ringtoneSource() {
    if (track != null) {
      return MusicRingtoneSource.local(library, track,
          isCurrent: currentSource);
    }
    final file = entry.download;
    return file == null
        ? null
        : MusicRingtoneSource.download(file,
            expectedIdentity: entry.downloadFileProof,
            isCurrent: currentSource);
  }

  Future<void> runAction(_TrackAction action) async {
    if (!currentSource()) return;
    try {
      switch (action) {
        case _TrackAction.play:
          await onPlay?.call();
        case _TrackAction.select:
          onSelectSong?.call();
        case _TrackAction.playNext:
          await enqueueDeviceSong(context, entry,
              next: true, isCurrent: currentSource, playSingle: playSingle);
        case _TrackAction.addToQueue:
          await enqueueDeviceSong(context, entry,
              next: false, isCurrent: currentSource, playSingle: playSingle);
        case _TrackAction.addToRequests:
          final target = requestTarget;
          final current = liveEntry();
          if (target == null ||
              current == null ||
              current.deviceTrack?.uri != track?.uri ||
              target.profile != db.profileId ||
              !identical(context.read<PlayerCubit?>(), target.player) ||
              target.player.isClosed ||
              target.player.playlistGeneration != target.generation ||
              !target.player.addDeviceMusicRequest(current)) {
            throw StateError('The active music queue changed.');
          }
          ScaffoldMessenger.of(context)
            ..removeCurrentSnackBar()
            ..showSnackBar(SnackBar(content: Text(locals.musicRequestAdded)));
        case _TrackAction.saveToPlaylist:
          if (track != null) {
            await MusicLibraryActions.saveDeviceTrack(context, library, track,
                isCurrent: currentSource);
          }
        case _TrackAction.managePlaylists:
          if (track != null) {
            await MusicLibraryActions.manageDeviceTrackPlaylists(
                context, library, track,
                isCurrent: currentSource);
          } else if (download != null) {
            await MusicLibraryActions.manageDownloadedTrackPlaylists(
                context, download,
                isCurrent: currentSource);
          }
        case _TrackAction.editTags:
          if (track != null) {
            await editLocalMusicTags(
              context,
              library,
              track,
              isCurrent: currentSource,
              authoring: LocalMusicLyricsAuthoring.forTrack(
                database: db,
                track: track,
                isCurrent: currentSource,
              ),
            );
          }
        case _TrackAction.rename:
          if (track != null) {
            await renameLocalMusicTrack(context, library, track,
                isCurrent: currentSource);
          }
        case _TrackAction.details:
          final latest = liveEntry();
          if (latest != null) {
            await showMusicTrackDetails(context,
                onDeviceEntry: latest, library: library);
          }
        case _TrackAction.shareFile:
          final current = liveEntry();
          if (current?.deviceTrack case final file?
              when file.uri == track?.uri) {
            await shareLocalMusicFile(context, library, file,
                isCurrent: currentSource);
          } else if (current?.download case final file?) {
            await shareDownloadedMusicFile(context, file,
                expectedIdentity: current?.downloadFileProof,
                isCurrent: currentSource);
          }
        case _TrackAction.setRingtone:
          await ringtoneSource()?.set(context);
        case _TrackAction.ignoreForRecommendations:
          if (recommendationSong != null) {
            await changeMusicSongLearning(
                context, recommendationSong, recommendations,
                isCurrent: currentSource);
          }
        case _TrackAction.hide:
          if (track != null) await onHide?.call(track);
        case _TrackAction.removeKeep:
          if (track != null) {
            await updateLocalMusicExclusions(context, library, profile,
                () => library.setExclusionOverride(track, false));
          }
      }
    } catch (_) {
      if (!context.mounted || !currentSource()) return;
      ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(content: Text(locals.musicLibraryActionError)));
    }
  }

  final player = context.read<PlayerCubit?>();
  requestTarget = currentSource() &&
          player != null &&
          !player.isClosed &&
          player.canAddDeviceMusicRequest(entry)
      ? (
          player: player,
          generation: player.playlistGeneration,
          profile: db.profileId,
        )
      : null;
  final items = <PopupMenuEntry<_TrackAction>>[
    if (recommendationSong != null)
      PopupMenuItem(
          value: _TrackAction.ignoreForRecommendations,
          child: Text(musicRecommendationLearningActionLabel(
              context, recommendationSong))),
    if (onPlay != null)
      PopupMenuItem(
          value: _TrackAction.play,
          child: _withSelectKeys(Text(locals.musicPlay))),
    PopupMenuItem(
        value: _TrackAction.playNext,
        child: _withSelectKeys(Text(locals.playNext))),
    PopupMenuItem(
        value: _TrackAction.addToQueue,
        child: _withSelectKeys(Text(locals.addToQueueList))),
    if (onSelectSong != null)
      PopupMenuItem(
          value: _TrackAction.select,
          child: _withSelectKeys(Text(locals.musicSelectSong))),
    if (requestTarget != null)
      PopupMenuItem(
          value: _TrackAction.addToRequests,
          child: _withSelectKeys(Text(locals.musicAddToRequests))),
    if (canSaveDevice)
      PopupMenuItem(
          value: _TrackAction.saveToPlaylist,
          child: _withSelectKeys(Text(locals.musicSaveToPlaylist))),
    if (canSaveDevice || download != null)
      PopupMenuItem(
          value: _TrackAction.managePlaylists,
          child: _withSelectKeys(Text(locals.musicManageSongPlaylists))),
    PopupMenuItem(
        value: _TrackAction.details,
        child: _withSelectKeys(Text(locals.musicTrackFileDetails))),
    if (track != null && track.canRename && track.fileName != null)
      PopupMenuItem(
          value: _TrackAction.rename,
          enabled: !library.busy,
          child: _withSelectKeys(Text(locals.localMusicRename))),
    if (track != null && currentSource() && library.canEditTags(track))
      PopupMenuItem(
          value: _TrackAction.editTags,
          enabled: !library.busy,
          child: _withSelectKeys(Text(locals.localMusicEditTags))),
    if (supportsMusicFileSharing && track?.isCueTrack != true)
      PopupMenuItem(
          value: _TrackAction.shareFile,
          enabled: track == null || !library.busy,
          child: _withSelectKeys(Text(locals.musicShareAudioFile))),
    if (ringtoneSource() case final ringtone?)
      MusicRingtoneMenuItem(source: ringtone, value: _TrackAction.setRingtone),
    if (track != null &&
        currentSource() &&
        onHide != null &&
        library.canHideTrack(track))
      PopupMenuItem(
          value: _TrackAction.hide,
          child: _withSelectKeys(Text(locals.localMusicHideFile))),
    if (track != null && currentSource() && library.hasExclusionOverride(track))
      PopupMenuItem(
          value: _TrackAction.removeKeep,
          child: _withSelectKeys(Text(locals.localMusicRemoveKeepOverride))),
  ];
  final action = await MusicLibraryActions.showSongPopup(context, items);
  if (action != null && context.mounted && currentSource()) {
    await runAction(action);
  }
}

Future<void> enqueueDeviceSong(
  BuildContext context,
  OnDeviceMusicEntry entry, {
  required bool next,
  required bool Function() isCurrent,
  required Future<void> Function() playSingle,
}) async {
  final player = context.read<PlayerCubit?>();
  if (!context.mounted || !isCurrent()) return;
  if (player == null) {
    if (isTv) await playSingle();
    return;
  }
  bool currentSource() =>
      context.mounted &&
      !player.isClosed &&
      identical(context.read<PlayerCubit?>(), player) &&
      isCurrent();
  bool hasActiveMusic() =>
      !player.state.isHidden && !player.state.isClosing && player.isMusicAudio;
  final activeMusic = hasActiveMusic();
  if (activeMusic ||
      entry.download != null ||
      player.state.offlineVideos.isNotEmpty) {
    final tracks = [entry];
    if (player.canEnqueueOnDeviceMusic(tracks)) {
      final queued = await player.enqueueOnDeviceMusic(tracks,
          next: next, isCurrent: currentSource);
      if (queued || !currentSource()) return;
      throw StateError('The active music queue changed.');
    }
    if (activeMusic) {
      throw StateError('The active music queue is unavailable.');
    }
  }

  if (player.isOtherPlaybackSession) {
    final current = player.state.currentQueueId;
    final locals = AppLocalizations.of(context)!;
    final confirmed = await showDialog<bool>(
        context: context,
        builder: (context) => _withSelectKeys(AlertDialog(
              title: Text(locals.localMusicStartQueue),
              content: Text(locals.localMusicReplaceQueue),
              actions: [
                TextButton(
                    autofocus: isTv,
                    onPressed: () => Navigator.pop(context, false),
                    child: Text(locals.cancel)),
                FilledButton(
                    onPressed: () => Navigator.pop(context, true),
                    child: Text(locals.localMusicStartQueue)),
              ],
            )));
    if (confirmed != true ||
        !currentSource() ||
        hasActiveMusic() ||
        player.state.currentQueueId != current) {
      return;
    }
    await playSingle();
    return;
  }

  if (isTv && !player.isLocalMusicSession || entry.download != null) {
    await playSingle();
  } else if (entry.deviceTrack case final track?) {
    await player.enqueueLocalMusic(track, playNext: next);
  }
}

enum _TrackAction {
  ignoreForRecommendations,
  play,
  select,
  playNext,
  addToQueue,
  addToRequests,
  saveToPlaylist,
  details,
  shareFile,
  setRingtone,
  managePlaylists,
  rename,
  editTags,
  hide,
  removeKeep
}

Widget _withSelectKeys(Widget child) => Shortcuts(shortcuts: {
      for (final key in selectKeys)
        SingleActivator(key): const ActivateIntent(),
    }, child: child);
