import 'dart:io';

import 'package:clipious/app/states/app.dart';
import 'package:clipious/downloads/models/downloaded_video.dart';
import 'package:clipious/globals.dart';
import 'package:clipious/l10n/generated/app_localizations.dart';
import 'package:clipious/settings/models/db/server.dart';
import 'package:clipious/settings/states/settings.dart';
import 'package:clipious/utils/motion.dart';
import 'package:clipious/utils/views/route_visibility.dart';
import 'package:clipious/videos/models/video.dart';
import 'package:clipious/videos/models/video_transcript.dart';
import 'package:clipious/videos/models/watch_video_selection.dart';
import 'package:clipious/videos/services/transcript_clipboard.dart';
import 'package:flutter/material.dart';
import 'package:flutter_bloc/flutter_bloc.dart';

class VideoMenuTranscriptAction extends StatefulWidget {
  final BuildContext _origin;
  final bool Function() _sessionCurrent;
  final Future<VideoTranscript?> Function(bool Function()) _load;

  const VideoMenuTranscriptAction._(
      this._origin, this._sessionCurrent, this._load);

  static bool supportsVideo(Video video) =>
      !video.filtered &&
      !video.filterHide &&
      video.isUpcoming != true &&
      !video.videoId.startsWith('device:') &&
      video.title != Video.privatePlaceholderTitle;

  static bool supportsDownload(DownloadedVideo video) =>
      video.downloadComplete &&
      !video.downloadFailed &&
      !video.storageFailed &&
      !video.authenticationRequired &&
      !video.audioOnly &&
      video.captionLabel?.isNotEmpty == true;

  factory VideoMenuTranscriptAction.online(BuildContext origin, Video video,
      {bool publicRecordingSource = false,
      Server? originatingAccount,
      Future<Video?> Function()? prepare}) {
    final api = service;
    final revision = api.sessionRevision;
    final sessionCurrent = _captureSession(origin);
    final account =
        originatingAccount ?? origin.read<AppCubit?>()?.state.server;
    final lastLabel = origin.read<SettingsCubit>().state.lastSubtitles;
    final languageCode = Localizations.localeOf(origin).languageCode;
    return VideoMenuTranscriptAction._(
      origin,
      () =>
          sessionCurrent() &&
          identical(service, api) &&
          api.sessionRevision == revision,
      (current) async {
        final entry = prepare == null ? video : await prepare();
        if (!current()) return null;
        if (entry == null || !supportsVideo(entry)) {
          throw StateError('The transcript source is unavailable.');
        }
        final selection = WatchVideoSelection.fromVideo(
          publicRecordingSource
              ? WatchVideoSelection.fromPublicListing(entry)
              : entry,
          originatingAccount: account,
        );
        return api.getVideoCardTranscript(entry, selection,
            lastSubtitleLabel: lastLabel,
            languageCode: languageCode,
            isCurrent: current);
      },
    );
  }

  factory VideoMenuTranscriptAction.offline(
      BuildContext origin, DownloadedVideo video) {
    final sessionCurrent = _captureSession(origin);
    bool currentDownload() {
      if (!sessionCurrent() || video.profileId != db.profileId) return false;
      final saved = db.getDownloadByVideoId(video.videoId);
      // A fresh database read reconstructs the descriptive chapter objects.
      return saved != null &&
          supportsDownload(saved) &&
          saved.hasSameChapterSource(video);
    }

    return VideoMenuTranscriptAction._(origin, currentDownload,
        (current) async {
      final path = await video.subtitlePath;
      if (!current()) return null;
      final captions = File(path);
      if (!await captions.exists() || !current()) return null;
      final vtt = await captions.readAsString();
      return current()
          ? VideoTranscript.fromWebVtt(vtt, label: video.captionLabel!)
          : null;
    });
  }

  static bool Function() _captureSession(BuildContext context) {
    final database = db;
    final profile = database.profileId;
    final app = context.read<AppCubit?>();
    final opened = app?.state;
    return () =>
        context.mounted &&
        identical(db, database) &&
        database.profileId == profile &&
        (app == null ||
            (!app.isClosed &&
                !app.state.globalLoading &&
                !app.state.sessionRecoveryRequired &&
                app.state.profileId == opened!.profileId &&
                app.state.sessionRevision == opened.sessionRevision &&
                app.state.server?.accountId == opened.server?.accountId &&
                app.state.server?.url == opened.server?.url));
  }

  @override
  State<VideoMenuTranscriptAction> createState() =>
      _VideoMenuTranscriptActionState();
}

class _VideoMenuTranscriptActionState extends State<VideoMenuTranscriptAction> {
  bool _loading = false;
  String? _message;

  Future<void> _copy() async {
    final route = ModalRoute.of(context);
    bool current() =>
        mounted &&
        route != null &&
        isRouteVisible(route) &&
        widget._sessionCurrent();
    if (_loading || !current()) return;

    final locals = AppLocalizations.of(context)!;
    final navigator = Navigator.of(context);
    final messenger = ScaffoldMessenger.maybeOf(widget._origin);
    setState(() {
      _loading = true;
      _message = null;
    });
    try {
      final transcript = await widget._load(current);
      if (!current()) return;
      final result = await copyTranscriptText(transcript?.plainText ?? '');
      if (!current()) return;
      if (result == TranscriptClipboardResult.copied) {
        navigator.pop();
        messenger?.hideCurrentSnackBar();
        messenger
            ?.showSnackBar(SnackBar(content: Text(locals.transcriptCopied)));
        return;
      }
      setState(() {
        _message = switch (result) {
          TranscriptClipboardResult.empty => locals.noTranscriptTextAvailable,
          TranscriptClipboardResult.tooLong =>
            locals.transcriptTooLongForClipboard,
          _ => locals.transcriptCopyFailed,
        };
      });
    } catch (_) {
      if (current()) setState(() => _message = locals.couldntLoadTranscript);
    } finally {
      if (mounted) setState(() => _loading = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final locals = AppLocalizations.of(context)!;
    final status = _loading ? locals.loadingTranscript : _message;
    return ListTile(
      enabled: !_loading,
      leading: _loading
          ? const SizedBox.square(
              dimension: 24,
              child: MotionLoadingIndicator(
                child: CircularProgressIndicator(strokeWidth: 2),
              ),
            )
          : const Icon(Icons.article_outlined),
      title: Text(locals.copyTranscript),
      subtitle: status == null
          ? null
          : Semantics(liveRegion: true, child: Text(status)),
      onTap: _loading ? null : _copy,
    );
  }
}
