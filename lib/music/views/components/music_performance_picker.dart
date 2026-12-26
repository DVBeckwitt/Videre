import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_bloc/flutter_bloc.dart';

import '../../../app/states/app.dart';
import '../../../globals.dart';
import '../../../l10n/generated/app_localizations.dart';
import '../../../network/network_proxy.dart';
import '../../../player/states/player.dart';
import '../../../player/views/components/player_modal_back_handler.dart';
import '../../../settings/models/errors/invidious_service_error.dart';
import '../../../settings/models/instance_activity_preferences.dart';
import '../../../videos/models/video.dart';
import '../../models/music_alternate_upload.dart';
import '../../services/music_catalog_service.dart';
import 'package:clipious/utils/media_duration.dart';

Future<void> showMusicPerformances(
    BuildContext context, PlayerCubit player, Video original) async {
  final occurrence = player.state.currentQueueId;
  if (occurrence == null || !player.canBrowseMusicPerformances(original)) {
    return;
  }
  final soundingId = musicTimelineId(original);
  final database = db;
  final profile = database.profileId;
  final proxy = NetworkProxy.instance.revision;
  final instance = InstanceActivityPreferences.revision.value;
  final app = context.read<AppCubit?>();
  final session = app?.state.sessionRevision;
  final appProfile = app?.state.profileId;
  final server = app?.state.server;
  final queue = player.playlistGeneration;
  final selection = player.musicSelectionRequestRevision;
  bool current() {
    final active = player.state.currentlyPlaying;
    return context.mounted &&
        !player.isClosed &&
        !player.state.isClosing &&
        identical(db, database) &&
        database.profileId == profile &&
        app?.state.sessionRevision == session &&
        app?.state.profileId == appProfile &&
        app?.state.server == server &&
        app?.state.globalLoading != true &&
        app?.state.sessionRecoveryRequired != true &&
        NetworkProxy.instance.revision == proxy &&
        !NetworkProxy.instance.isChanging &&
        InstanceActivityPreferences.revision.value == instance &&
        player.playlistGeneration == queue &&
        player.musicSelectionRequestRevision == selection &&
        player.state.currentQueueId == occurrence &&
        active != null &&
        active.videoId == original.videoId &&
        musicTimelineId(active) == soundingId &&
        player.canBrowseMusicPerformances(active);
  }

  if (!current()) return;
  final choice = await showDialog<Video>(
      context: context,
      builder: (_) => _MusicPerformanceDialog(
          song: original, player: player, app: app, isCurrent: current));
  if (choice == null || !context.mounted || !current()) return;
  final messenger = ScaffoldMessenger.maybeOf(context);
  final error = AppLocalizations.of(context)!.musicPlaybackError;
  try {
    if (await player.playMusicPerformance(original, choice,
        occurrenceId: occurrence)) {
      return;
    }
  } catch (_) {
    // The current route reports the failed selection below.
  }
  if (context.mounted &&
      messenger?.mounted == true &&
      identical(db, database) &&
      db.profileId == profile &&
      !player.isClosed &&
      player.state.currentQueueId == occurrence) {
    messenger!.showSnackBar(SnackBar(content: Text(error)));
  }
}

class _MusicPerformanceDialog extends StatefulWidget {
  const _MusicPerformanceDialog(
      {required this.song,
      required this.player,
      required this.app,
      required this.isCurrent});

  final Video song;
  final PlayerCubit player;
  final AppCubit? app;
  final bool Function() isCurrent;

  @override
  State<_MusicPerformanceDialog> createState() =>
      _MusicPerformanceDialogState();
}

class _MusicPerformanceDialogState extends State<_MusicPerformanceDialog>
    with WidgetsBindingObserver {
  var _choices = const <Video>[];
  bool _loading = true;
  bool _failed = false;
  int _request = 0;
  Timer? _cooldown;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    WidgetsBinding.instance.addPostFrameCallback((_) => _find());
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state == AppLifecycleState.resumed || !_loading) return;
    _request++;
    setState(() {
      _loading = false;
      _failed = true;
    });
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    _cooldown?.cancel();
    super.dispose();
  }

  bool get _active =>
      mounted &&
      widget.isCurrent() &&
      (WidgetsBinding.instance.lifecycleState == null ||
          WidgetsBinding.instance.lifecycleState ==
              AppLifecycleState.resumed) &&
      ModalRoute.isCurrentOf(context) != false;

  Future<void> _find() async {
    if (!_active || _cooldown != null) return;
    final request = ++_request;
    bool current() => request == _request && _active;
    setState(() {
      _loading = true;
      _failed = false;
    });
    try {
      final result = await musicCatalogService.findMusicVersions(widget.song,
          isCurrent: current, onPartialResults: (choices) {
        if (current()) setState(() => _choices = choices);
      });
      if (!current()) return;
      setState(() {
        _choices = result;
        _loading = false;
      });
    } catch (error) {
      if (!current()) return;
      if (error is InvidiousServiceError) {
        final delay = error.localRetryAfterFor(
            widget.song.playbackConnection?.preferredServer.url);
        if (delay != null && delay > Duration.zero) {
          _cooldown = Timer(delay, () {
            if (mounted) setState(() => _cooldown = null);
          });
        }
      }
      setState(() {
        _loading = false;
        _failed = true;
      });
    }
  }

  Widget _dialog(BuildContext context) {
    final locals = AppLocalizations.of(context)!;
    final current = widget.isCurrent();
    Widget notice(String text) => Padding(
        padding: const EdgeInsets.symmetric(horizontal: 24, vertical: 8),
        child: Text(text));
    return PlayerModalBackHandler(
        child: SimpleDialog(
      title: Text(locals.musicOtherPerformances),
      children: [
        if (current) ...[
          for (final song in _choices)
            ListTile(
                key: ValueKey('music-performance-${song.videoId}'),
                autofocus: identical(song, _choices.first),
                title: Text(
                    song.musicMetadata?.title ?? song.title ?? song.videoId),
                subtitle: Text([
                  song.musicMetadata?.artist ?? song.author ?? '',
                  if (song.musicMetadata?.album case final album?) album,
                  if (song.lengthSeconds case final seconds? when seconds > 0)
                    formatMediaDuration(seconds),
                ].where((part) => part.trim().isNotEmpty).join(' · ')),
                onTap: () {
                  if (_active && _choices.contains(song)) {
                    Navigator.of(context).pop(song);
                  }
                }),
          if (_loading)
            notice(locals.musicDiscoverLoading)
          else if (_failed) ...[
            notice(locals.musicCatalogError),
            SimpleDialogOption(
                onPressed: _cooldown == null ? _find : null,
                child: Text(locals.retry)),
          ] else if (_choices.isEmpty)
            notice(locals.musicNoOtherVersion),
        ] else
          notice(locals.musicSourceUnavailable),
        SimpleDialogOption(
            onPressed: () => Navigator.of(context).pop(),
            child: Text(locals.cancel)),
      ],
    ));
  }

  @override
  Widget build(BuildContext context) {
    Widget body() => ListenableBuilder(
        listenable: Listenable.merge([
          NetworkProxy.instance.changes,
          InstanceActivityPreferences.revision,
          widget.player.playlistLoadingRevision,
        ]),
        builder: (context, _) => BlocBuilder<PlayerCubit, PlayerState>(
            bloc: widget.player,
            buildWhen: (before, after) =>
                before.currentQueueId != after.currentQueueId ||
                before.currentlyPlaying != after.currentlyPlaying ||
                before.isClosing != after.isClosing,
            builder: (context, _) => _dialog(context)));
    final app = widget.app;
    return app == null
        ? body()
        : BlocBuilder<AppCubit, AppState>(
            bloc: app,
            buildWhen: (before, after) =>
                before.sessionRevision != after.sessionRevision ||
                before.profileId != after.profileId ||
                before.server != after.server ||
                before.globalLoading != after.globalLoading ||
                before.sessionRecoveryRequired != after.sessionRecoveryRequired,
            builder: (context, _) => body());
  }
}
