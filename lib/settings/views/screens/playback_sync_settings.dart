import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter_bloc/flutter_bloc.dart';

import '../../../app/states/app.dart';
import '../../../globals.dart';
import '../../../l10n/generated/app_localizations.dart';
import '../../../playback_sync/checkpoint.dart';
import '../../../playback_sync/playback_sync.dart';
import '../../../playback_sync/webdav.dart';
import '../../../podcasts/services/podcast_library_service.dart';
import '../../../podcasts/services/podcast_progress_store.dart';

Future<void> openPlaybackSyncSettings(BuildContext context) async {
  final sync = PlaybackSync.forDatabase(db);
  if (sync == null ||
      kIsWeb ||
      (defaultTargetPlatform != TargetPlatform.android &&
          defaultTargetPlatform != TargetPlatform.linux)) {
    return;
  }
  final app = context.read<AppCubit>();
  await Navigator.of(context).push(MaterialPageRoute<void>(
      builder: (_) => PlaybackSyncSettings(sync: sync, app: app)));
}

class PlaybackSyncSettings extends StatefulWidget {
  final PlaybackSync sync;
  final AppCubit app;
  final FocusNode? searchFocus;
  const PlaybackSyncSettings(
      {super.key, required this.sync, required this.app, this.searchFocus});

  factory PlaybackSyncSettings.fromSearch(
          BuildContext context, FocusNode focus) =>
      PlaybackSyncSettings(
          sync: PlaybackSync.forDatabase(db)!,
          app: context.read<AppCubit>(),
          searchFocus: focus);

  @override
  State<PlaybackSyncSettings> createState() => _PlaybackSyncSettingsState();
}

class _PlaybackSyncSettingsState extends State<PlaybackSyncSettings> {
  final _url = TextEditingController();
  final _username = TextEditingController();
  final _password = TextEditingController();
  final _key = TextEditingController();
  final _newPairing = PlaybackPairing.create();
  late final StreamSubscription<bool> _syncChanges;
  bool _join = false;
  bool _busy = false;
  String? _message;

  PlaybackSync get _sync => widget.sync;
  AppLocalizations get _locals => AppLocalizations.of(context)!;

  @override
  void initState() {
    super.initState();
    _syncChanges = _sync.enabledChanges.listen((_) {
      if (mounted) setState(() {});
    });
    unawaited(_sync.configuration().catchError((Object _) => null));
  }

  @override
  void dispose() {
    unawaited(_syncChanges.cancel());
    _url.dispose();
    _username.dispose();
    _password.dispose();
    _key.dispose();
    super.dispose();
  }

  WebDavPlaybackConfig _form() => WebDavPlaybackConfig(
      _url.text,
      _username.text,
      _password.text,
      _join ? PlaybackPairing.parse(_key.text) : _newPairing);

  Future<void> _run(Future<void> Function() operation, String success,
      {bool requireEnabled = false}) async {
    if (_busy || widget.app.state.profileId != _sync.profileId) return;
    final locals = _locals;
    setState(() {
      _busy = true;
      _message = null;
    });
    try {
      await operation();
      _message = !requireEnabled || _sync.enabled ? success : null;
    } on FormatException {
      _message = locals.playbackSyncInvalidSetup;
    } on PlaybackSyncProblem catch (error) {
      _message = switch (error) {
        PlaybackSyncProblem.connection => locals.playbackSyncConnectionError,
        PlaybackSyncProblem.conditionalWrites =>
          locals.playbackSyncPreconditionsError,
        PlaybackSyncProblem.unreadable => locals.playbackSyncReadError,
        PlaybackSyncProblem.busy => locals.playbackSyncBusy,
      };
    } catch (_) {
      _message = locals.playbackSyncUnavailable;
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  Future<void> _showPairing() async {
    final config = await _sync.configuration();
    if (!mounted ||
        config == null ||
        widget.app.state.profileId != _sync.profileId) {
      return;
    }
    await showDialog<void>(
      context: context,
      builder: (context) => AlertDialog(
        title: Text(_locals.playbackSyncPairDevice),
        content: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text(_locals.playbackSyncPairHelp),
            const SizedBox(height: 12),
            SelectableText(config.directory.toString()),
            const SizedBox(height: 8),
            SelectableText(config.pairing.encode()),
          ],
        ),
        actions: [
          TextButton(
              onPressed: () => Navigator.pop(context),
              child: Text(MaterialLocalizations.of(context).closeButtonLabel)),
        ],
      ),
    );
  }

  String _mediaTitle(String id) {
    final mediaId = id.substring(id.indexOf(':') + 1);
    if (id.startsWith('watch:')) {
      return _sync.owner.getHistoryVideoByVideoId(mediaId)?.title ??
          _locals.playbackSyncVideoId(mediaId);
    }
    final library =
        PodcastLibraryService.forProfile(_sync.owner, _sync.profileId);
    for (final feed in library.feeds) {
      for (final episode in feed.episodes) {
        if (PodcastProgressStore.syncTimelineId(episode) == mediaId) {
          return episode.title;
        }
      }
    }
    return _locals.playbackSyncEpisodeId(mediaId);
  }

  String _position(PlaybackCheckpoint checkpoint) {
    switch (checkpoint.intent) {
      case PlaybackIntent.completed:
        return _locals.playbackSyncCompleted;
      case PlaybackIntent.reset:
        return _locals.playbackSyncReset;
      case PlaybackIntent.position:
        final duration = Duration(milliseconds: checkpoint.positionMs);
        final minutes =
            duration.inMinutes.remainder(60).toString().padLeft(2, '0');
        final seconds =
            duration.inSeconds.remainder(60).toString().padLeft(2, '0');
        return duration.inHours == 0
            ? '${duration.inMinutes}:$seconds'
            : '${duration.inHours}:$minutes:$seconds';
    }
  }

  @override
  Widget build(BuildContext context) => BlocBuilder<AppCubit, AppState>(
        bloc: widget.app,
        buildWhen: (before, after) => before.profileId != after.profileId,
        builder: (context, app) {
          final current = app.profileId == _sync.profileId;
          final enabled = current && _sync.enabled;
          final conflicts = enabled
              ? _sync.conflicts()
              : const <String, List<PlaybackCheckpoint>>{};
          return Scaffold(
            appBar: AppBar(title: Text(_locals.playbackSyncTitle)),
            body: SafeArea(
              child: ListView(
                padding: const EdgeInsets.all(24),
                children: [
                  if (!current)
                    Text(_locals.playbackSyncWrongProfile)
                  else if (enabled) ...[
                    Text(_locals.playbackSyncEnabledHelp),
                    ListTile(
                      leading: const Icon(Icons.sync),
                      focusNode: widget.searchFocus,
                      title: Text(_locals.playbackSyncNow),
                      enabled: !_busy,
                      onTap: () => _run(
                          _sync.syncNow, _locals.playbackSyncSynced,
                          requireEnabled: true),
                    ),
                    ListTile(
                      leading: const Icon(Icons.devices),
                      title: Text(_locals.playbackSyncPairDevice),
                      enabled: !_busy,
                      onTap: () => _run(_showPairing, ''),
                    ),
                    ListTile(
                      leading: const Icon(Icons.link_off),
                      title: Text(_locals.playbackSyncDisconnect),
                      subtitle: Text(_locals.playbackSyncDisconnectHelp),
                      enabled: !_busy,
                      onTap: () =>
                          _run(_sync.disable, _locals.playbackSyncDisconnected),
                    ),
                    if (conflicts.isNotEmpty)
                      ListTile(
                        title: Text(_locals.playbackSyncConflict),
                        subtitle: Text(_locals.playbackSyncConflictHelp),
                      ),
                    for (final entry in conflicts.entries)
                      ExpansionTile(
                        title: Text(_mediaTitle(entry.key)),
                        children: [
                          for (final position in entry.value)
                            ListTile(
                              title: Text(_position(position)),
                              trailing: const Icon(Icons.check),
                              enabled: !_busy,
                              onTap: () => _run(
                                  () => _sync.resolve(
                                      entry.key, position, entry.value),
                                  _locals.playbackSyncResolved),
                            ),
                        ],
                      ),
                  ] else ...[
                    Text(_locals.playbackSyncSetupHelp),
                    SwitchListTile(
                      contentPadding: EdgeInsets.zero,
                      title: Text(_locals.playbackSyncJoin),
                      value: _join,
                      onChanged: _busy
                          ? null
                          : (value) => setState(() => _join = value),
                    ),
                    TextField(
                      controller: _url,
                      focusNode: widget.searchFocus,
                      enabled: !_busy,
                      keyboardType: TextInputType.url,
                      decoration:
                          InputDecoration(labelText: _locals.playbackSyncUrl),
                    ),
                    TextField(
                      controller: _username,
                      enabled: !_busy,
                      autocorrect: false,
                      decoration: InputDecoration(
                          labelText: _locals.playbackSyncUsername),
                    ),
                    TextField(
                      controller: _password,
                      enabled: !_busy,
                      autocorrect: false,
                      obscureText: true,
                      decoration: InputDecoration(
                          labelText: _locals.playbackSyncPassword),
                    ),
                    if (_join)
                      TextField(
                        controller: _key,
                        enabled: !_busy,
                        autocorrect: false,
                        obscureText: true,
                        decoration: InputDecoration(
                            labelText: _locals.playbackSyncPairingKey),
                      ),
                    const SizedBox(height: 16),
                    Wrap(
                      spacing: 8,
                      runSpacing: 8,
                      children: [
                        OutlinedButton(
                          onPressed: _busy
                              ? null
                              : () => _run(() => _sync.test(_form()),
                                  _locals.playbackSyncConnectionPassed),
                          child: Text(_locals.playbackSyncTestConnection),
                        ),
                        FilledButton(
                          onPressed: _busy
                              ? null
                              : () => _run(() async {
                                    await _sync.enable(_form(),
                                        isCurrent: () =>
                                            mounted &&
                                            widget.app.state.profileId ==
                                                _sync.profileId);
                                    if (mounted) {
                                      _password.clear();
                                      _key.clear();
                                    }
                                  }, _locals.playbackSyncEnabled),
                          child: Text(_locals.playbackSyncEnable),
                        ),
                      ],
                    ),
                  ],
                  if (_busy) const LinearProgressIndicator(),
                  if (_message case final message? when message.isNotEmpty)
                    Padding(
                      padding: const EdgeInsets.symmetric(vertical: 16),
                      child: Text(message, semanticsLabel: message),
                    ),
                ],
              ),
            ),
          );
        },
      );
}
