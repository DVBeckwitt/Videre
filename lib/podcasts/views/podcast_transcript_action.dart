import 'package:flutter/material.dart';
import 'package:flutter_bloc/flutter_bloc.dart';

import '../../app/states/app.dart';
import '../../globals.dart';
import '../../l10n/generated/app_localizations.dart';
import '../../utils.dart' show selectKeys;
import '../../utils/motion.dart';
import '../../videos/services/transcript_clipboard.dart';
import '../models/podcast.dart';
import '../services/podcast_transcript_service.dart';

Object? _latestCopyRequest;

class PodcastTranscriptAction extends StatefulWidget {
  final PodcastEpisode episode;
  final String? profileId;
  final bool Function()? isCurrent;
  final bool showLabel;
  final PodcastTranscriptService? service;

  const PodcastTranscriptAction({
    super.key,
    required this.episode,
    this.profileId,
    this.isCurrent,
    this.showLabel = false,
    this.service,
  });

  @override
  State<PodcastTranscriptAction> createState() =>
      _PodcastTranscriptActionState();
}

class _PodcastTranscriptActionState extends State<PodcastTranscriptAction> {
  Object? _request;
  String? _message;

  @override
  void didUpdateWidget(covariant PodcastTranscriptAction oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (widget.profileId != oldWidget.profileId ||
        !_sameSource(widget.episode, oldWidget.episode)) {
      _request = null;
      _message = null;
    }
  }

  bool _sameSource(PodcastEpisode before, PodcastEpisode after) {
    if (before.id != after.id) return false;
    final left = before.transcripts;
    final right = after.transcripts;
    return identical(left, right) ||
        (left.length == right.length &&
            left.indexed.every((entry) {
              final (index, source) = entry;
              final other = right[index];
              return source.url == other.url &&
                  source.mimeType == other.mimeType &&
                  source.language == other.language;
            }));
  }

  Future<void> _copy() async {
    if (_request != null || widget.episode.transcripts.isEmpty) return;
    final database = db;
    final profile = widget.profileId ?? database.profileId;
    final app = context.read<AppCubit?>();
    final routeRevision = app?.state.routeRevision;
    final route = ModalRoute.of(context);
    final request = Object();
    bool sessionCurrent() =>
        mounted &&
        (route?.isCurrent ?? true) &&
        identical(database, db) &&
        database.profileId == profile &&
        (app == null ||
            (!app.isClosed &&
                app.state.profileId == profile &&
                app.state.routeRevision == routeRevision &&
                !app.state.globalLoading &&
                !app.state.sessionRecoveryRequired)) &&
        widget.isCurrent?.call() != false;
    bool current() =>
        identical(_request, request) &&
        identical(_latestCopyRequest, request) &&
        sessionCurrent();
    if (!sessionCurrent()) return;

    final episode = widget.episode;
    final locals = AppLocalizations.of(context)!;
    final languageCode = Localizations.localeOf(context).toLanguageTag();
    final messenger = ScaffoldMessenger.maybeOf(context);
    setState(() {
      _request = request;
      _latestCopyRequest = request;
      _message = null;
    });
    void show(String message) {
      if (!current()) return;
      if (widget.showLabel) {
        setState(() => _message = message);
      } else if (messenger?.mounted == true) {
        messenger!
          ..hideCurrentSnackBar()
          ..showSnackBar(SnackBar(content: Text(message)));
      }
    }

    try {
      final text = await (widget.service ?? PodcastTranscriptService())
          .load(episode, languageCode: languageCode, isCurrent: current);
      if (!current()) return;
      final result = await copyTranscriptText(text ?? '');
      show(switch (result) {
        TranscriptClipboardResult.copied => locals.transcriptCopied,
        TranscriptClipboardResult.empty => locals.noTranscriptTextAvailable,
        TranscriptClipboardResult.tooLong =>
          locals.transcriptTooLongForClipboard,
        TranscriptClipboardResult.failed => locals.transcriptCopyFailed,
      });
    } catch (_) {
      show(locals.couldntLoadTranscript);
    } finally {
      if (identical(_latestCopyRequest, request)) _latestCopyRequest = null;
      if (mounted && identical(_request, request)) {
        setState(() => _request = null);
      }
    }
  }

  @override
  Widget build(BuildContext context) {
    final locals = AppLocalizations.of(context)!;
    final loading = _request != null;
    final label = loading ? locals.loadingTranscript : locals.copyTranscript;
    final icon = loading
        ? SizedBox.square(
            dimension: 20,
            child: MotionLoadingIndicator(
              child: CircularProgressIndicator(strokeWidth: 2),
            ),
          )
        : const Icon(Icons.article_outlined);
    return Shortcuts(
      shortcuts: {
        for (final key in selectKeys)
          SingleActivator(key): const ActivateIntent(),
      },
      child: widget.showLabel
          ? Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                TextButton.icon(
                  onPressed: loading ? null : _copy,
                  icon: icon,
                  label: Text(label, textAlign: TextAlign.center),
                ),
                if (_message case final message?)
                  Semantics(
                    liveRegion: true,
                    child: Text(message, textAlign: TextAlign.center),
                  ),
              ],
            )
          : IconButton(
              tooltip: label,
              onPressed: loading ? null : _copy,
              icon: icon,
            ),
    );
  }
}
