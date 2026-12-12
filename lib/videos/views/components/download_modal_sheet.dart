import 'package:clipious/player/views/components/player_modal_back_handler.dart';
import 'package:clipious/downloads/models/download_formats.dart';
import 'package:clipious/downloads/models/download_source_plan.dart';
import 'package:clipious/downloads/models/downloaded_video.dart';
import 'package:clipious/downloads/models/music_download_format.dart';
import 'package:clipious/downloads/models/music_offline_policy.dart';
import 'package:clipious/downloads/states/download_manager.dart';
import 'package:clipious/downloads/views/components/download_failure_label.dart';
import 'package:clipious/downloads/views/components/download_retry_time.dart';
import 'package:clipious/l10n/generated/app_localizations.dart';
import 'package:clipious/main.dart';
import 'package:clipious/globals.dart';
import 'package:clipious/settings/models/db/server.dart';
import 'package:clipious/utils.dart';
import 'package:clipious/utils/motion.dart';
import 'package:clipious/utils/pretty_bytes.dart';
import 'package:clipious/videos/models/video.dart';
import 'package:clipious/videos/models/sponsor_segment_types.dart';
import 'package:clipious/videos/states/download_modal_sheet.dart';
import 'package:flutter/material.dart';
import 'package:flutter_bloc/flutter_bloc.dart';

class PlaylistDownloadOptions {
  final bool audioOnly;
  final String quality;
  final DownloadContainer? container;
  final MusicOfflinePolicy musicPolicy;
  final DownloadSourcePlan? sourcePlan;

  const PlaylistDownloadOptions(
      {this.audioOnly = false,
      this.quality = '720p',
      this.container,
      this.musicPolicy = const MusicOfflinePolicy(),
      this.sourcePlan});
}

class DownloadModalSheet extends StatefulWidget {
  final Video video;
  final Function()? onDownload;
  final Function(bool isDownloadStarted)? onDownloadStarted;
  final DownloadSourcePlan? sourcePlan;
  final DownloadedVideo? formatChange;

  const DownloadModalSheet(
      {super.key,
      required this.video,
      this.onDownloadStarted,
      this.onDownload,
      this.sourcePlan,
      this.formatChange});

  static void showVideoModalSheet(BuildContext context, Video video,
      {bool inPlayer = false,
      DownloadSourcePlan? sourcePlan,
      DownloadedVideo? formatChange,
      Function(bool isDownloadStarted)? onDownloadStarted,
      Function()? onDownload}) {
    showSafeModalBottomSheet<void>(
        isScrollControlled: true,
        showDragHandle: true,
        context: context,
        builder: (_) {
          final sheet = DownloadModalSheet(
            video: video,
            sourcePlan: sourcePlan,
            formatChange: formatChange,
            onDownload: onDownload,
            onDownloadStarted: onDownloadStarted,
          );
          return inPlayer ? PlayerModalBackHandler(child: sheet) : sheet;
        });
  }

  static Future<PlaylistDownloadOptions?> showPlaylistOptions(
      BuildContext context,
      {bool musicAudioOnly = false,
      bool inPlayer = false,
      bool publicContent = false,
      Server? originatingAccount,
      DownloadSourcePlan? sourcePlan,
      bool existingMusicOnly = false,
      MusicOfflinePolicy initialMusicPolicy =
          const MusicOfflinePolicy()}) async {
    assert(!existingMusicOnly || musicAudioOnly && sourcePlan == null);
    final source = db;
    final profileId = db.profileId;
    final requiresSelected =
        sourcePlan == null && !publicContent && originatingAccount == null;
    final owner = source.forProfile(profileId);
    final plan = existingMusicOnly
        ? null
        : sourcePlan ??
            await DownloadSourcePlan.resolve(owner,
                publicContent: publicContent,
                originatingAccount: originatingAccount);
    if (!context.mounted ||
        !identical(source, db) ||
        profileId != db.profileId ||
        plan != null && plan.accountAt(owner, plan.startIndex) == null) {
      return null;
    }
    final options = await showSafeModalBottomSheet<PlaylistDownloadOptions>(
        isScrollControlled: true,
        showDragHandle: true,
        context: context,
        builder: (_) {
          final sheet = _PlaylistDownloadSheet(
              musicAudioOnly: musicAudioOnly,
              inPlayer: inPlayer,
              initialMusicPolicy: initialMusicPolicy);
          return inPlayer
              ? PlayerModalBackHandler(priority: 5, child: sheet)
              : sheet;
        });
    if (options == null ||
        !identical(source, db) ||
        profileId != db.profileId) {
      return null;
    }
    if (plan != null) {
      final current = plan.accountAt(owner, plan.startIndex);
      if (current == null || (requiresSelected && !current.inUse)) return null;
    }
    return PlaylistDownloadOptions(
        audioOnly: options.audioOnly,
        quality: options.quality,
        container: options.container,
        musicPolicy: options.musicPolicy,
        sourcePlan: plan);
  }

  @override
  State<DownloadModalSheet> createState() => _DownloadModalSheetState();
}

class _DownloadModalSheetState extends State<DownloadModalSheet> {
  late var _audioPolicy =
      (widget.formatChange?.musicPolicy ?? const MusicOfflinePolicy())
          .withSponsorBlockAvailability(db);

  Future<void> _downloadVideo(
      BuildContext context, DownloadModalSheetState state) async {
    final manager = context.read<DownloadManagerCubit>();
    final locals = AppLocalizations.of(context)!;
    final cubit = context.read<DownloadModalSheetCubit>();
    if (!await cubit.canStartDownload() || !context.mounted) {
      return;
    }
    final plan = cubit.transferPlan;
    final container = cubit.resolvedContainer;
    final selection = cubit.renditionSelection;
    if (plan == null || container == null || selection == null) return;
    final video = widget.video;
    final videoId = video.videoId;
    final source = db;
    final owner = source.forProfile(source.profileId);
    final onDownloadStarted = widget.onDownloadStarted;
    final formatChange = widget.formatChange;
    widget.onDownload?.call();
    Navigator.of(context).pop();
    try {
      if (formatChange case final job?) {
        final changed = await manager.changeDownloadFormat(job,
            sourcePlan: plan,
            container: container,
            quality: state.quality,
            audioTrackId: state.audioTrackId,
            captionLabel: state.captionLabel,
            renditionSelection: selection);
        if (!changed &&
            identical(source, db) &&
            db.profileId == owner.profileId) {
          scaffoldKey.currentState?.showSnackBar(
              SnackBar(content: Text(locals.itemlistErrorGeneric)));
        }
        return;
      }
      final added = await manager.addDownload(videoId,
          audioOnly: state.audioOnly,
          musicPolicy: state.audioOnly ? _audioPolicy : null,
          quality: state.quality,
          container: container,
          audioTrackId: state.audioTrackId,
          captionLabel: state.captionLabel,
          video: video,
          sourcePlan: plan,
          renditionSelection: selection);
      if (identical(source, db) && db.profileId == owner.profileId) {
        final existing = owner.getDownloadByVideoId(videoId);
        final conflict = state.audioOnly &&
            existing?.conflictsWithSponsorChoice(
                    _audioPolicy.removeSponsorSegments) ==
                true;
        scaffoldKey.currentState?.showSnackBar(SnackBar(
            content: Text(conflict
                ? locals.downloadExistingSponsorChoice(1)
                : added
                    ? locals.videoDownloadStarted
                    : locals.videoAlreadyDownloaded)));
      }
      onDownloadStarted?.call(added);
    } catch (_) {
      scaffoldKey.currentState
          ?.showSnackBar(SnackBar(content: Text(locals.itemlistErrorGeneric)));
      onDownloadStarted?.call(false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final locals = AppLocalizations.of(context)!;
    return BlocProvider(
      create: (_) => DownloadModalSheetCubit(
          DownloadModalSheetState(
              audioOnly: widget.formatChange?.audioOnly ?? false),
          widget.video,
          sourcePlan: widget.sourcePlan,
          lockVideoOnly: widget.formatChange?.audioOnly == false),
      child: BlocBuilder<DownloadModalSheetCubit, DownloadModalSheetState>(
          builder: (context, state) {
        final cubit = context.read<DownloadModalSheetCubit>();
        void cancel() {
          cubit.cancel();
          Navigator.of(context).pop();
        }

        Widget sheet(List<Widget> children) => _SheetBody(children: children);

        if (state.loading) {
          if (state.retryAt != null) {
            return sheet([
              Text(locals.downloadRetryWaiting),
              TextButton(onPressed: cancel, child: Text(locals.cancel)),
            ]);
          }
          return sheet([
            const Padding(
                padding: EdgeInsets.all(24),
                child: Center(
                    heightFactor: 1,
                    child: MotionLoadingIndicator(
                        child: CircularProgressIndicator())))
          ]);
        }
        if (state.failed) {
          return sheet([
            DownloadRetryAvailability(
                retryAt: state.retryAt,
                builder: (context, waitUntil) => Column(
                        crossAxisAlignment: CrossAxisAlignment.stretch,
                        children: [
                          Text(waitUntil == null
                              ? downloadFailureMessage(
                                  locals,
                                  cubit.failure?.reason,
                                  cubit.failure?.httpStatus)
                              : locals.downloadRetryAfter(waitUntil)),
                          FilledButton.icon(
                              autofocus: true,
                              onPressed: waitUntil == null ? cubit.init : null,
                              icon: const Icon(Icons.refresh),
                              label: Text(locals.retry)),
                          if (state.retryAt != null)
                            TextButton(
                                onPressed: cancel, child: Text(locals.cancel)),
                        ]))
          ]);
        }
        return sheet([
          if (cubit.account case final account?)
            Text(locals.downloadSourceName(account.name.trim().isEmpty
                ? Uri.parse(account.url).host
                : account.name)),
          if (state.audioTrackDiscoveryFailed)
            Text(locals.downloadAudioLanguagesUnavailable),
          SwitchListTile(
              contentPadding: EdgeInsets.zero,
              title: Text(locals.videoDownloadAudioOnly),
              value: state.audioOnly,
              onChanged: !cubit.canSelectVideo || widget.formatChange != null
                  ? null
                  : cubit.setAudioOnly),
          if (state.audioOnly && widget.formatChange == null)
            _SponsorBlockDownloadChoice(
                policy: _audioPolicy,
                onChanged: (policy) => setState(() => _audioPolicy = policy)),
          _ContainerChoice(
              value: state.container,
              audioOnly: state.audioOnly,
              containers: state.availableContainers,
              onChanged: cubit.setContainer),
          if (!state.audioOnly)
            _Choice<String>(
                label: locals.quality,
                value: state.availableQualities
                    .where((f) => f.qualityLabel == state.quality)
                    .firstOrNull
                    ?.qualityLabel,
                onChanged: cubit.setQuality,
                items: state.availableQualities.map((format) {
                  final size = cubit.estimatedDownloadSize(format);
                  return DropdownMenuItem(
                      value: format.qualityLabel,
                      child: Text(size == null
                          ? format.qualityLabel!
                          : '${format.qualityLabel} (~${prettyBytes(size)})'));
                }).toList()),
          if (state.audioTracks.isNotEmpty)
            _Choice<String>(
                label: locals.downloadAudioTrack,
                value: state.audioTrackId ?? '',
                onChanged: (id) => cubit.setAudioTrack(id == '' ? null : id),
                items: [
                  DropdownMenuItem(
                      value: '', child: Text(locals.downloadDefaultAudio)),
                  for (final track in state.audioTracks)
                    DropdownMenuItem(
                        value: track.id, child: Text(track.displayName)),
                ]),
          if (!state.audioOnly && state.captions.isNotEmpty)
            _Choice<String>(
                label: locals.subtitles,
                value: state.captionLabel ?? '',
                onChanged: (label) =>
                    cubit.setCaption(label == '' ? null : label),
                items: [
                  DropdownMenuItem(
                      value: '', child: Text(locals.downloadNoSubtitles)),
                  for (final label
                      in state.captions.map((c) => c.label).toSet())
                    DropdownMenuItem(value: label, child: Text(label)),
                ]),
          if (state.captionLabel != null)
            Text(locals.downloadEmbeddedSubtitles),
          Align(
              alignment: Alignment.centerRight,
              child: IconButton.filledTonal(
                  tooltip: locals.download,
                  onPressed: () => _downloadVideo(context, state),
                  icon: const Icon(Icons.download))),
        ]);
      }),
    );
  }
}

class _SheetBody extends StatelessWidget {
  final List<Widget> children;
  final Widget? action;

  const _SheetBody({required this.children, this.action});

  @override
  Widget build(BuildContext context) => ConstrainedBox(
        constraints:
            BoxConstraints(maxHeight: MediaQuery.sizeOf(context).height * .8),
        child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              Flexible(
                  child: SingleChildScrollView(
                padding:
                    EdgeInsets.fromLTRB(24, 8, 24, action == null ? 24 : 0),
                child: Column(
                    mainAxisSize: MainAxisSize.min,
                    crossAxisAlignment: CrossAxisAlignment.stretch,
                    children: children),
              )),
              if (action != null)
                Padding(
                    padding: const EdgeInsets.fromLTRB(24, 12, 24, 16),
                    child: action),
            ]),
      );
}

class _Choice<T> extends StatelessWidget {
  final String label;
  final T? value;
  final List<DropdownMenuItem<T>> items;
  final ValueChanged<T?> onChanged;

  const _Choice(
      {required this.label,
      required this.value,
      required this.items,
      required this.onChanged});

  @override
  Widget build(BuildContext context) => Padding(
        padding: const EdgeInsets.symmetric(vertical: 8),
        child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            mainAxisSize: MainAxisSize.min,
            children: [
              Text(label, style: Theme.of(context).textTheme.labelLarge),
              DropdownButton<T>(
                  isExpanded: true,
                  value: value,
                  items: items,
                  onChanged: onChanged),
            ]),
      );
}

Widget _downloadOptionLabel(BuildContext context, Widget child,
    {required bool inPlayer}) {
  if (!inPlayer) return child;
  final sheetRoute = ModalRoute.of(context);
  // DropdownButton renders the label in both routes. Back closes the popup
  // first, even when the sheet was opened from the player queue.
  return Builder(
      builder: (itemContext) => ModalRoute.of(itemContext) == sheetRoute
          ? child
          : PlayerModalBackHandler(priority: 6, child: child));
}

class _SponsorBlockDownloadChoice extends StatelessWidget {
  final MusicOfflinePolicy policy;
  final ValueChanged<MusicOfflinePolicy> onChanged;

  const _SponsorBlockDownloadChoice(
      {required this.policy, required this.onChanged});

  @override
  Widget build(BuildContext context) {
    final locals = AppLocalizations.of(context)!;
    final enabled = SponsorSegmentType.serviceEnabled(db);
    return CheckboxListTile(
      contentPadding: EdgeInsets.zero,
      title: Text(locals.musicDownloadExportRemoveSponsorSegments),
      subtitle: Text(enabled
          ? locals.downloadRemoveSponsorSegmentsHint
          : locals.downloadSponsorBlockDisabled),
      value: enabled && policy.removeSponsorSegments,
      onChanged: enabled
          ? (value) {
              if (value == null) return;
              onChanged(policy.copyWith(removeSponsorSegments: value));
            }
          : null,
    );
  }
}

class MusicOfflinePolicyFields extends StatelessWidget {
  final MusicOfflinePolicy policy;
  final ValueChanged<MusicOfflinePolicy> onChanged;
  final bool inPlayer;

  const MusicOfflinePolicyFields(
      {super.key,
      required this.policy,
      required this.onChanged,
      this.inPlayer = false});

  @override
  Widget build(BuildContext context) {
    final locals = AppLocalizations.of(context)!;
    return Column(
      mainAxisSize: MainAxisSize.min,
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        _Choice<MusicOfflineQuality>(
            label: locals.musicOfflineQuality,
            value: policy.quality,
            onChanged: (quality) {
              if (quality == null) return;
              onChanged(policy.copyWith(quality: quality));
            },
            items: [
              DropdownMenuItem(
                  value: MusicOfflineQuality.highest,
                  child: _downloadOptionLabel(
                      context, Text(locals.musicDownloadHighestQuality),
                      inPlayer: inPlayer)),
              DropdownMenuItem(
                  value: MusicOfflineQuality.balanced,
                  child: Text(locals.musicOfflineQualityBalanced)),
              DropdownMenuItem(
                  value: MusicOfflineQuality.dataSaver,
                  child: Text(locals.musicAudioQualityDataSaver)),
            ]),
        SwitchListTile(
            contentPadding: EdgeInsets.zero,
            title: Text(locals.downloadsWifiOnly),
            subtitle: Text(locals.musicOfflineWifiHelp),
            value: policy.wifiOnly,
            onChanged: (wifiOnly) =>
                onChanged(policy.copyWith(wifiOnly: wifiOnly))),
        _SponsorBlockDownloadChoice(policy: policy, onChanged: onChanged),
      ],
    );
  }
}

class _ContainerChoice extends StatelessWidget {
  final DownloadContainer? value;
  final bool audioOnly;
  final bool musicAudioOnly;
  final bool inPlayer;
  final List<DownloadContainer> containers;
  final ValueChanged<DownloadContainer?> onChanged;

  const _ContainerChoice(
      {required this.value,
      required this.audioOnly,
      this.musicAudioOnly = false,
      this.inPlayer = false,
      required this.containers,
      required this.onChanged});

  @override
  Widget build(BuildContext context) {
    final locals = AppLocalizations.of(context)!;
    return _Choice<int>(
        label: musicAudioOnly
            ? locals.musicDownloadSourceFormat
            : locals.downloadFileFormat,
        value: value?.index ?? -1,
        onChanged: (index) => onChanged(index == null || index < 0
            ? null
            : DownloadContainer.values[index]),
        items: [
          DropdownMenuItem(
              value: -1,
              child: _downloadOptionLabel(
                  context, Text(locals.downloadAutomatic),
                  inPlayer: inPlayer)),
          for (final container in containers)
            DropdownMenuItem(
                value: container.index,
                child: Text(container == DownloadContainer.mp4
                    ? audioOnly
                        ? 'M4A (AAC)'
                        : 'MP4 (H.264 / AAC)'
                    : audioOnly
                        ? locals.downloadWebmAudio
                        : 'WebM (VP9 / Opus)')),
        ]);
  }
}

class _PlaylistDownloadSheet extends StatefulWidget {
  final bool musicAudioOnly;
  final bool inPlayer;
  final MusicOfflinePolicy initialMusicPolicy;

  const _PlaylistDownloadSheet(
      {required this.musicAudioOnly,
      required this.inPlayer,
      required this.initialMusicPolicy});

  @override
  State<_PlaylistDownloadSheet> createState() => _PlaylistDownloadSheetState();
}

class _PlaylistDownloadSheetState extends State<_PlaylistDownloadSheet> {
  late bool _audioOnly = widget.musicAudioOnly;
  String _quality = '720p';
  DownloadContainer? _container;
  late MusicOfflinePolicy _musicPolicy =
      widget.initialMusicPolicy.withSponsorBlockAvailability(db);

  @override
  Widget build(BuildContext context) {
    final locals = AppLocalizations.of(context)!;
    return _SheetBody(
        action: FilledButton.icon(
            onPressed: () => Navigator.of(context).pop(PlaylistDownloadOptions(
                audioOnly: _audioOnly,
                quality: _quality,
                container: _container,
                musicPolicy: _musicPolicy)),
            icon: const Icon(Icons.download),
            label: Text(locals.download)),
        children: [
          Text(
              widget.musicAudioOnly
                  ? locals.musicDownloadAudio
                  : locals.downloadPlaylist,
              style: Theme.of(context).textTheme.titleLarge),
          if (widget.musicAudioOnly) ...[
            Text(locals.musicDownloadOutput(
                MusicDownloadFormat.forDatabase(db).label)),
            MusicOfflinePolicyFields(
                policy: _musicPolicy,
                onChanged: (policy) => setState(() => _musicPolicy = policy),
                inPlayer: widget.inPlayer),
          ] else ...[
            SwitchListTile(
                contentPadding: EdgeInsets.zero,
                title: Text(locals.videoDownloadAudioOnly),
                value: _audioOnly,
                onChanged: (value) => setState(() => _audioOnly = value)),
            if (_audioOnly)
              _SponsorBlockDownloadChoice(
                  policy: _musicPolicy,
                  onChanged: (policy) => setState(() => _musicPolicy = policy)),
          ],
          _ContainerChoice(
              value: _container,
              audioOnly: _audioOnly,
              musicAudioOnly: widget.musicAudioOnly,
              inPlayer: widget.inPlayer,
              containers: DownloadContainer.values,
              onChanged: (value) => setState(() => _container = value)),
          if (!_audioOnly)
            _Choice<String>(
                label: locals.quality,
                value: _quality,
                onChanged: (value) =>
                    setState(() => _quality = value ?? _quality),
                items: [
                  for (final quality in [
                    '144p',
                    '240p',
                    '360p',
                    '480p',
                    '720p',
                    '1080p',
                    '1440p',
                    '2160p'
                  ])
                    DropdownMenuItem(value: quality, child: Text(quality)),
                ]),
          Text(widget.musicAudioOnly
              ? locals.musicDownloadQualityHelp
              : locals.downloadPlaylistQualityHelp),
        ]);
  }
}
