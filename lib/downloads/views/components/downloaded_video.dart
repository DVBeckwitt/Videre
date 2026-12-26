import 'package:clipious/utils/motion.dart';
import 'package:clipious/utils.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_bloc/flutter_bloc.dart';
import 'package:clipious/l10n/generated/app_localizations.dart';
import 'package:clipious/downloads/models/downloaded_video.dart';
import 'package:clipious/downloads/states/download_manager.dart';
import 'package:clipious/downloads/services/download_mux.dart';
import 'package:clipious/downloads/services/download_space.dart';
import 'package:clipious/downloads/services/download_stop_pending.dart';
import 'package:clipious/music/views/components/music_library_actions.dart';
import 'package:clipious/music/views/components/music_song_hold.dart';
import 'package:clipious/player/states/player.dart';
import 'package:clipious/videos/models/music_metadata.dart';
import 'package:clipious/videos/models/video.dart';
import 'package:clipious/videos/views/components/download_modal_sheet.dart';
import 'package:clipious/videos/views/components/video_menu_transcript_action.dart';

import '../../../videos/views/components/compact_video.dart';
import 'download_failure_label.dart';
import 'download_retry_time.dart';

bool _canExportOriginal(DownloadedVideo video) =>
    video.storageUri == null || !video.storeAsMusic;

bool _canExportMusic(DownloadedVideo video) =>
    video.downloadComplete &&
    video.audioOnly &&
    video.musicMetadata != null &&
    (_canExportOriginal(video) || video.playbackSponsorSegments.isNotEmpty);

class DownloadedVideoView extends StatelessWidget {
  final DownloadedVideo video;

  const DownloadedVideoView({
    super.key,
    required this.video,
    this.selectionMode = false,
    this.selected = false,
    this.onSelect,
  });

  final bool selectionMode;
  final bool selected;
  final VoidCallback? onSelect;

  Future<bool> _canPlay(BuildContext context) async {
    try {
      return await context
          .read<DownloadManagerCubit>()
          .verifyPlaybackFile(video);
    } on PlatformException {
      if (context.mounted) {
        ScaffoldMessenger.of(context).showSnackBar(SnackBar(
            content: Text(AppLocalizations.of(context)!.downloadFolderError)));
      }
      return false;
    }
  }

  Future<void> _play(BuildContext context) async {
    final player = context.read<PlayerCubit>();
    if (!await _canPlay(context) || !context.mounted) return;
    await player.playOfflineVideos([video]);
  }

  Future<void> _openSongMenu(BuildContext context) async {
    if (video.downloadComplete) {
      if (!await _canPlay(context) || !context.mounted) {
        return;
      }
    }
    final metadata = video.musicMetadata ??
        MusicMetadata(title: video.title, artist: video.author ?? '');
    await MusicLibraryActions.showSongMenu(
      context,
      Video(
        videoId: video.videoId,
        title: metadata.title,
        author: metadata.artist,
        lengthSeconds: video.lengthSeconds,
        musicMetadata: metadata,
        videoThumbnails: metadata.thumbnails,
      ),
      downloads: [video],
      onSelectSong: onSelect,
      onPlay: () => _play(context),
    );
  }

  Widget _sourceTile(DownloadManagerCubit cubit, AppLocalizations locals,
      String fileAccountId) {
    String label(String id) =>
        cubit.sourceName(video, id) ?? locals.downloadSourceUnavailable;
    final attempts = video.attemptedSourceIds;
    final lastAttempt = attempts.lastOrNull;
    final failedElsewhere =
        (video.downloadFailed || video.authenticationRequired) &&
            lastAttempt != null &&
            lastAttempt != fileAccountId;
    final details = [
      if (failedElsewhere)
        Text(locals.downloadSavedDataSource(label(fileAccountId))),
      if (attempts.length > 1 || attempts.isNotEmpty && video.downloadFailed)
        Text(locals.downloadSourcesTried(attempts.map(label).join(', '))),
    ];
    return ListTile(
      leading: const Icon(Icons.dns_outlined),
      title: Text(failedElsewhere
          ? locals.downloadLastAttempt(label(lastAttempt))
          : locals.downloadSourceName(label(fileAccountId))),
      subtitle: details.isEmpty
          ? null
          : Column(
              crossAxisAlignment: CrossAxisAlignment.start, children: details),
    );
  }

  void openVideoSheet(BuildContext context) {
    final cubit = context.read<DownloadManagerCubit>();
    final locals = AppLocalizations.of(context)!;
    final current =
        video.downloadComplete ? null : cubit.captureDownloadControl(video);
    Future<void> changeDownload(
        Future<void> Function(DownloadedVideo) operation) async {
      try {
        if (current?.call() == true) await operation(video);
      } catch (error) {
        if (context.mounted) {
          ScaffoldMessenger.of(context).showSnackBar(SnackBar(
              content: Text(error is DownloadStopPending
                  ? locals.downloadStopPending
                  : locals.downloadFolderError)));
        }
      }
    }

    final delete = cubit.captureVideoDeletion(video);
    final formatSource =
        video.needsFormatChoice ? cubit.formatChoiceSource(video) : null;
    final transcriptAction = VideoMenuTranscriptAction.supportsDownload(video)
        ? VideoMenuTranscriptAction.offline(context, video)
        : null;
    showSafeModalBottomSheet<void>(
      enableDrag: true,
      showDragHandle: true,
      isScrollControlled: true,
      context: context,
      builder: (ctx) => SafeArea(
        child: SingleChildScrollView(
          child: Column(mainAxisSize: MainAxisSize.min, children: [
            if (transcriptAction != null) transcriptAction,
            if (video.accountId case final accountId?)
              _sourceTile(cubit, locals, accountId),
            if (!video.downloadComplete &&
                !video.downloadFailed &&
                !video.authenticationRequired)
              BlocBuilder<DownloadManagerCubit, DownloadManagerState>(
                  bloc: cubit,
                  builder: (context, state) {
                    final paused = state.pausedVideoIds.contains(video.videoId);
                    final pauseAction = DownloadRetryAvailability(
                      retryAt: paused ? cubit.retryAtFor(video) : null,
                      builder: (_, waitUntil) => ListTile(
                        enabled: waitUntil == null,
                        leading: Icon(paused ? Icons.play_arrow : Icons.pause),
                        title: Text(paused
                            ? locals.resumeDownload
                            : locals.pauseDownload),
                        subtitle: waitUntil == null
                            ? null
                            : Text(locals.downloadResumeAfter(waitUntil)),
                        onTap: waitUntil == null
                            ? () {
                                Navigator.of(ctx).pop();
                                changeDownload(paused
                                    ? cubit.retryDownload
                                    : cubit.pauseDownload);
                              }
                            : null,
                      ),
                    );
                    if (!state.waitingForSpaceFor(video)) return pauseAction;
                    return Column(
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        DownloadRetryAvailability(
                          retryAt: cubit.retryAtFor(video),
                          builder: (_, waitUntil) => ListTile(
                            enabled: waitUntil == null,
                            leading: const Icon(Icons.refresh),
                            title: Text(locals.downloadCheckSpace),
                            subtitle: Text(waitUntil == null
                                ? locals.downloadFreeSpaceToResume
                                : locals.downloadRetryAfter(waitUntil)),
                            onTap: waitUntil == null
                                ? () {
                                    Navigator.of(ctx).pop();
                                    changeDownload(cubit.retryDownload);
                                  }
                                : null,
                          ),
                        ),
                        pauseAction,
                      ],
                    );
                  }),
            if (video.downloadFailed || video.authenticationRequired)
              ListTile(
                leading: const Icon(Icons.refresh),
                title: Text(locals.retry),
                subtitle: Text(downloadFailureLabel(video, locals)),
                onTap: () {
                  Navigator.of(ctx).pop();
                  changeDownload(cubit.retryDownload);
                },
              ),
            if (formatSource != null)
              ListTile(
                leading: const Icon(Icons.tune),
                title: Text(locals.downloadChooseFormat),
                onTap: () {
                  Navigator.of(ctx).pop();
                  DownloadModalSheet.showVideoModalSheet(context,
                      Video(videoId: video.videoId, title: video.title),
                      sourcePlan: formatSource, formatChange: video);
                },
              ),
            if (video.canRetryWithoutSponsorBlock)
              DownloadRetryAvailability(
                retryAt: cubit.retryAtFor(video),
                builder: (_, waitUntil) => ListTile(
                  enabled: waitUntil == null,
                  leading: const Icon(Icons.audio_file_outlined),
                  title: Text(locals.downloadRetryWithoutSponsorBlock),
                  subtitle: waitUntil == null
                      ? null
                      : Text(locals.downloadRetryAfter(waitUntil)),
                  onTap: waitUntil == null
                      ? () {
                          Navigator.of(ctx).pop();
                          changeDownload(cubit.retryWithoutSponsorBlock);
                        }
                      : null,
                ),
              ),
            if (_canExportMusic(video))
              BlocProvider.value(
                value: cubit,
                child: MusicDownloadExportAction(video: video),
              )
            else if (video.downloadComplete && video.storageUri == null)
              ListTile(
                leading: const Icon(Icons.copy),
                title: Text(locals.copyToDownloadFolder),
                onTap: () async {
                  Navigator.of(ctx).pop();
                  var copied = false;
                  try {
                    copied = await cubit.copyToDownloadFolder(video);
                  } on Exception {
                    copied = false;
                  }
                  if (context.mounted) {
                    ScaffoldMessenger.of(context).showSnackBar(SnackBar(
                        content: Text(copied
                            ? locals.fileCopiedToDownloadFolder
                            : locals.downloadFolderError)));
                  }
                },
              ),
            ListTile(
              leading: const Icon(Icons.delete_outline),
              title: Text(locals.delete),
              onTap: () async {
                Navigator.of(ctx).pop();
                final bool removed;
                try {
                  removed = await delete();
                } catch (error) {
                  if (context.mounted) {
                    ScaffoldMessenger.of(context).showSnackBar(SnackBar(
                        content: Text(error is DownloadStopPending
                            ? locals.downloadStopPending
                            : locals.downloadFolderError)));
                  }
                  return;
                }
                if (context.mounted && removed) {
                  ScaffoldMessenger.of(context).showSnackBar(
                      SnackBar(content: Text(locals.videoDeleted)));
                } else if (context.mounted &&
                    video.audioOnly &&
                    cubit.isMusicDownloadRequiredByPlaylist(video.videoId)) {
                  ScaffoldMessenger.of(context).showSnackBar(SnackBar(
                      content: Text(locals.musicDownloadHeldByPlaylist)));
                } else if (context.mounted) {
                  ScaffoldMessenger.of(context).showSnackBar(
                      SnackBar(content: Text(locals.downloadsClearFailed)));
                }
              },
            ),
          ]),
        ),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final locals = AppLocalizations.of(context)!;
    final (
      progress,
      paused,
      retryAt,
      waitingForWifi,
      waitingForNetwork,
      waitingForSpace
    ) = context.select((DownloadManagerCubit cubit) {
      final state = cubit.state;
      final paused = state.pausedVideoIds.contains(video.videoId);
      return (
        state.downloadProgresses[video.videoId],
        paused,
        paused ? cubit.retryAtFor(video) : null,
        state.waitingForWifiFor(video),
        state.waitingForNetworkFor(video),
        state.waitingForSpaceFor(video),
      );
    });
    final pending = !video.downloadComplete && !video.downloadFailed;
    Widget label(String text) =>
        Text(text, style: Theme.of(context).textTheme.bodySmall);
    final Widget status;
    if (video.authenticationRequired ||
        video.storageFailed ||
        video.downloadFailed) {
      status = label(downloadFailureLabel(video, locals));
    } else if (paused) {
      status = DownloadRetryAvailability(
        retryAt: retryAt,
        builder: (context, waitUntil) => label(waitUntil == null
            ? locals.downloadPaused
            : locals.downloadResumeAfter(waitUntil)),
      );
    } else if (progress?.retryAt != null) {
      status = label(locals.downloadRetryWaiting);
    } else if (waitingForSpace) {
      status = label(locals.downloadsWaitingForSpace);
    } else if (waitingForWifi) {
      status = label(locals.downloadsWaitingForWifi);
    } else if (waitingForNetwork) {
      status = label(locals.downloadsWaitingForNetwork);
    } else if (progress == null) {
      status = label(locals.downloadQueued);
    } else {
      status = label(progress.label(locals));
    }
    final openSongMenu =
        !selectionMode && video.downloadComplete && video.audioOnly
            ? () => _openSongMenu(context)
            : null;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Semantics(
          selected: selectionMode && onSelect != null ? selected : null,
          child: MusicSongHold(
              key: ValueKey(video),
              onHold: openSongMenu,
              child: CompactVideo(
                offlineVideo: video,
                highlighted: selected,
                onTap: selectionMode
                    ? onSelect
                    : video.downloadComplete
                        ? () => _play(context)
                        : () => openVideoSheet(context),
                onLongPress: selectionMode ? null : openSongMenu ?? onSelect,
                trailing: [
                  if (selectionMode && onSelect != null)
                    Padding(
                      padding: const EdgeInsetsDirectional.only(end: 12),
                      child: Icon(
                        selected
                            ? Icons.check_box
                            : Icons.check_box_outline_blank,
                      ),
                    )
                  else if (!selectionMode && onSelect != null)
                    IconButton(
                      tooltip: locals.musicSongActions,
                      onPressed: () => _openSongMenu(context),
                      icon: const Icon(Icons.audiotrack),
                    )
                  else if (video.audioOnly)
                    const Icon(Icons.audiotrack),
                  if (pending &&
                      progress != null &&
                      progress.retryAt == null &&
                      !paused &&
                      !waitingForWifi &&
                      !waitingForNetwork &&
                      !waitingForSpace)
                    SizedBox(
                      width: 20,
                      height: 20,
                      child: ExcludeSemantics(
                        child: MotionLoadingIndicator(
                          child: CircularProgressIndicator(
                            strokeWidth: 2,
                            value: progress.fraction,
                          ),
                        ),
                      ),
                    ),
                  if (!selectionMode)
                    IconButton(
                      tooltip: locals.downloads,
                      onPressed: () => openVideoSheet(context),
                      icon: const Icon(Icons.more_vert),
                    ),
                ],
              )),
        ),
        if (!video.downloadComplete)
          Padding(
            padding: const EdgeInsets.only(bottom: 12),
            child: status,
          ),
      ],
    );
  }
}

class MusicDownloadExportAction extends StatefulWidget {
  const MusicDownloadExportAction({
    super.key,
    required this.video,
    this.compact = false,
  });

  final DownloadedVideo video;
  final bool compact;

  @override
  State<MusicDownloadExportAction> createState() =>
      _MusicDownloadExportActionState();
}

class _MusicDownloadExportActionState extends State<MusicDownloadExportAction> {
  bool _busy = false;

  Future<bool?> _chooseExport(AppLocalizations locals, bool originalAvailable) {
    // Focus and navigator updates can rebuild the dialog page.
    var edited = !originalAvailable;
    return showDialog<bool>(
      context: context,
      builder: (context) {
        return StatefulBuilder(builder: (context, setChoice) {
          return AlertDialog(
            scrollable: true,
            title: Text(locals.exportMusicDownload),
            content: originalAvailable
                ? RadioGroup<bool>(
                    groupValue: edited,
                    onChanged: (value) {
                      if (value != null) setChoice(() => edited = value);
                    },
                    child: Column(
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        RadioListTile<bool>(
                          value: false,
                          selected: !edited,
                          contentPadding: EdgeInsets.zero,
                          title: Text(locals.musicDownloadExportOriginal),
                        ),
                        RadioListTile<bool>(
                          value: true,
                          selected: edited,
                          contentPadding: EdgeInsets.zero,
                          title: Text(locals.musicDownloadExportEdited),
                          subtitle: Text(locals
                              .musicDownloadExportRemoveSponsorSegmentsHint),
                        ),
                      ],
                    ),
                  )
                : Text(locals.musicDownloadExportRemoveSponsorSegmentsHint),
            actions: [
              TextButton(
                onPressed: () => Navigator.of(context).pop(),
                child: Text(locals.cancel),
              ),
              FilledButton(
                onPressed: () => Navigator.of(context).pop(edited),
                child: Text(originalAvailable
                    ? locals.musicDownloadExportConfirm
                    : locals.musicDownloadExportEdited),
              ),
            ],
          );
        });
      },
    );
  }

  Future<bool> _offerOriginal(String message, AppLocalizations locals) async =>
      await showDialog<bool>(
        context: context,
        builder: (context) => AlertDialog(
          scrollable: true,
          title: Text(locals.musicDownloadExportEdited),
          content: Text(message),
          actions: [
            TextButton(
              onPressed: () => Navigator.of(context).pop(false),
              child: Text(locals.cancel),
            ),
            FilledButton(
              onPressed: () => Navigator.of(context).pop(true),
              child: Text(locals.musicDownloadExportOriginal),
            ),
          ],
        ),
      ) ??
      false;

  Future<void> _export() async {
    if (_busy) return;
    final video = widget.video;
    final manager = context.read<DownloadManagerCubit>();
    final locals = AppLocalizations.of(context)!;
    final messenger = ScaffoldMessenger.of(context);
    bool sameDownload() =>
        widget.video.videoId == video.videoId &&
        widget.video.profileId == video.profileId;
    setState(() => _busy = true);
    String? message;
    try {
      final originalAvailable = _canExportOriginal(video);
      final edited = video.playbackSponsorSegments.isEmpty
          ? false
          : await _chooseExport(locals, originalAvailable);
      if (edited == null || !mounted || !sameDownload()) return;
      if (edited) {
        String? editError;
        try {
          if (!await manager.exportMusicWithoutSponsorSegments(video)) return;
          message = locals.musicDownloadExportEditedSuccess;
        } on NoSponsorAudioSegments {
          editError = locals.musicDownloadExportNoSponsorSegments;
        } catch (error) {
          editError = isDownloadOutOfSpace(error)
              ? locals.downloadFreeSpaceToResume
              : locals.musicDownloadExportSponsorEditFailed;
        }
        if (editError != null) {
          if (!originalAvailable) {
            message = editError;
          } else if (!mounted ||
              !sameDownload() ||
              !await _offerOriginal(editError, locals)) {
            return;
          }
        }
      }
      if (message == null &&
          mounted &&
          sameDownload() &&
          await manager.exportMusic(video)) {
        message = locals.musicDownloadExported;
      }
    } catch (_) {
      message = locals.musicDownloadExportFailed;
    } finally {
      if (mounted) setState(() => _busy = false);
    }
    if (!mounted || !sameDownload()) return;
    if (!widget.compact && ModalRoute.of(context)?.isCurrent == true) {
      Navigator.of(context).pop();
    }
    if (message != null) {
      messenger.showSnackBar(SnackBar(content: Text(message)));
    }
  }

  @override
  Widget build(BuildContext context) {
    final video = widget.video;
    if (!_canExportMusic(video)) {
      return const SizedBox.shrink();
    }
    final locals = AppLocalizations.of(context)!;
    final label = _canExportOriginal(video)
        ? locals.exportMusicDownload
        : locals.musicDownloadExportEdited;
    final key = ValueKey('export-music-${video.videoId}');
    final icon = _busy
        ? const SizedBox.square(
            dimension: 20,
            child: MotionLoadingIndicator(
                child: CircularProgressIndicator(strokeWidth: 2)))
        : const Icon(Icons.file_copy_outlined);
    return widget.compact
        ? IconButton(
            key: key,
            tooltip: label,
            icon: icon,
            onPressed: _busy ? null : _export)
        : ListTile(
            key: key,
            leading: icon,
            title: Text(label),
            enabled: !_busy,
            onTap: _busy ? null : _export);
  }
}
