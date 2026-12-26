import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_bloc/flutter_bloc.dart';

import '../../../app/states/app.dart';
import '../../../globals.dart';
import '../../../l10n/generated/app_localizations.dart';
import '../../../network/gateway_session_bridge.dart';
import '../../../network/http_request_cancellation.dart';
import '../../../network/nerdvpn_access.dart';
import '../../../network/network_proxy.dart';
import '../../../settings/models/errors/invidious_service_error.dart';
import '../../../settings/models/instance_activity_preferences.dart';
import '../../../utils/views/components/external_link.dart';
import '../../models/music_track.dart';
import '../../services/music_catalog_service.dart';
import '../../services/music_recommendation_playability.dart';
import '../../services/playlist_export.dart';
import '../../services/playlist_import_matcher.dart';
import 'music_library_actions.dart';

Future<String?> showPlaylistExportImport(BuildContext context) {
  final session = MusicLibrarySession(context.read<AppCubit>());
  return session.showDialog<String>(context,
      (_) => Dialog.fullscreen(child: _ImportScreen(session: session)));
}

class _ImportScreen extends StatefulWidget {
  final MusicLibrarySession session;

  const _ImportScreen({required this.session});

  @override
  State<_ImportScreen> createState() => _ImportScreenState();
}

class _ImportScreenState extends State<_ImportScreen> {
  final _database = db;
  final _catalog = musicCatalogService;
  final _proxyRevision = NetworkProxy.instance.revision;
  final _musicRouteRevision = InstanceActivityPreferences.revision.value;
  final _requests = HttpRequestCancellation();
  final _repeated = <PlaylistExportTrack, PlaylistImportMatch>{};
  late final _proof =
      MusicRecommendationPlayability.forProfile(_database, _database.profileId);
  late int _probeRevision;
  Timer? _cooldown;
  late final _matcher = PlaylistImportMatcher(
    catalog: _catalog,
    database: _database,
    profileId: _database.profileId,
    isCurrent: () => _searchCurrent,
  );
  List<PlaylistExport> _playlists = const [];
  int _selected = 0;
  List<PlaylistImportMatch?>? _rows;
  bool _busy = false;
  bool _saving = false;
  bool _closed = false;
  int _progress = 0;
  String? _error;

  AppLocalizations get _locals => AppLocalizations.of(context)!;
  bool get _searchCurrent =>
      _current && _probeRevision == _proof.routeFailureRevision;
  bool get _canSearch => !_busy && _current && _cooldown == null;
  bool get _current =>
      mounted &&
      !_closed &&
      widget.session.isCurrent &&
      identical(_database, db) &&
      identical(_catalog, musicCatalogService) &&
      _proxyRevision == NetworkProxy.instance.revision &&
      _musicRouteRevision == InstanceActivityPreferences.revision.value;
  PlaylistExport get _playlist => _playlists[_selected];
  String get _playlistName =>
      _playlist.name.isEmpty ? _locals.playlistExportUntitled : _playlist.name;

  @override
  void initState() {
    super.initState();
    NetworkProxy.instance.changes.addListener(_routeChanged);
    InstanceActivityPreferences.revision.addListener(_routeChanged);
  }

  @override
  void dispose() {
    _cancel();
    NetworkProxy.instance.changes.removeListener(_routeChanged);
    InstanceActivityPreferences.revision.removeListener(_routeChanged);
    super.dispose();
  }

  void _routeChanged() {
    if (_current || !mounted || _closed) return;
    _cancel();
    setState(() => _error = _locals.playlistExportRouteChanged);
  }

  void _cancel() {
    _cooldown?.cancel();
    _requests.cancel();
  }

  void _close([String? id]) {
    final route = ModalRoute.of<String>(context);
    if (route == null || !route.isActive) return;
    _closed = true;
    _cancel();
    final navigator = Navigator.of(context);
    if (route.isCurrent) {
      navigator.pop(id);
    } else {
      navigator.removeRoute(route, id);
    }
  }

  Future<void> _pick() async {
    if (_busy || !_current) return;
    setState(() {
      _busy = true;
      _error = null;
    });
    try {
      final text = await const MethodChannel('videre/files')
          .invokeMethod<String>('openPlaylistExport');
      if (text == null || !_current) return;
      final playlists = await compute(PlaylistExport.parse, text);
      if (!_current) return;
      setState(() {
        _playlists = playlists;
        _selected = 0;
      });
    } catch (_) {
      if (_current) setState(() => _error = _locals.playlistExportReadFailed);
    } finally {
      if (_current) setState(() => _busy = false);
    }
  }

  bool _stopsSearch(Object error) =>
      error is InvidiousServiceError && error.blocksFurtherFeedRequests ||
      isMusicGatewayAccessFailure(error);

  void _pause(Object? error) {
    // A preflight can report a route failure without throwing to the caller.
    final guidance = switch (error) {
      InvidiousServiceError() => error.retryAfter,
      NerdVpnAccessRequired() => error.retryAt?.difference(DateTime.now()),
      _ => _searchCurrent ? null : _proof.routeFailureRetryAfter,
    };
    final delay = error is InvidiousServiceError
        ? error.localRetryAfterFor(InstanceActivityPreferences.resolvePrimary(
                _database,
                InstanceActivity.music,
                widget.session.app.state.server)
            ?.url)
        : guidance;
    final message = switch (error) {
      _ when guidance != null && guidance > Duration.zero =>
        _locals.instanceRetryAfterHelp((guidance.inMilliseconds / 1000).ceil()),
      InvidiousServiceError(isRateLimited: true) ||
      InvidiousServiceError(retryAfterIsInvalid: true) ||
      NerdVpnAccessRequired(state: 'rateLimited') =>
        _locals.instanceRateLimitedHelp,
      NerdVpnAccessRequired(state: 'waiting') ||
      InvidiousServiceError(errorCode: 'not_yet_eligible') =>
        _locals.nerdVpnAccessPendingShort,
      NerdVpnAccessRequired(state: 'disabled') => _locals.nerdVpnAccessDisabled,
      NerdVpnAccessRequired(state: 'denied') => _locals.nerdVpnAccessDenied,
      InvidiousServiceError(statusCode: 403) => _locals.instanceForbiddenHelp,
      InvidiousServiceError(statusCode: 401) ||
      GatewayAuthenticationRequired() ||
      NerdVpnAccessRequired(state: 'missing' || 'signInRequired') =>
        _locals.instanceUnauthorizedHelp,
      _ => _locals.instanceConnectionHelp,
    };
    _error = message;
    if (delay != null && delay > Duration.zero) {
      _cooldown = Timer(delay, () {
        if (!_current) return;
        setState(() {
          _cooldown = null;
          if (_error == message) _error = null;
        });
      });
    }
  }

  Future<void> _search(Future<void> Function() operation) async {
    if (!_canSearch) return;
    _probeRevision = _proof.routeFailureRevision;
    setState(() {
      _busy = true;
      _error = null;
    });
    try {
      await _requests.run(operation);
      if (_current && !_searchCurrent) _pause(null);
    } catch (error) {
      if (!_current) return;
      if (_stopsSearch(error) || !_searchCurrent) {
        _pause(error);
      } else {
        _error = _locals.playlistExportAlternateFailed;
      }
    } finally {
      if (_current) setState(() => _busy = false);
    }
  }

  Future<PlaylistImportMatch> _matchRow(PlaylistExportTrack track,
      {bool retry = false}) async {
    try {
      return await _matcher.match(track, retry: retry);
    } catch (error) {
      if (_stopsSearch(error)) rethrow;
      return (
        status: PlaylistMatchStatus.unavailable,
        selected: null,
        alternates: const <MusicTrack>[]
      );
    }
  }

  Future<void> _match() => _search(() async {
        final tracks = _playlist.tracks;
        final retryAt = _rows == null ? null : _progress;
        final rows =
            _rows ??= List<PlaylistImportMatch?>.filled(tracks.length, null);
        for (var index = _progress; index < tracks.length; index++) {
          final track = tracks[index];
          final match = _repeated[track] ??
              await _matchRow(track, retry: index == retryAt);
          if (!_searchCurrent) return;
          _repeated[track] = match;
          setState(() {
            rows[index] = match;
            _progress = index + 1;
          });
        }
        _repeated.clear();
      });

  Future<void> _retry(int index) => _search(() async {
        final result = await _matchRow(_playlist.tracks[index], retry: true);
        if (_searchCurrent) _rows![index] = result;
      });

  Future<void> _alternate(int index, List<MusicTrack> tracks) async {
    if (!_canSearch) return;
    final selected = await widget.session.showDialog<MusicTrack>(
        context,
        (context) => SimpleDialog(
              title: Text(_locals.playlistExportChooseAlternate),
              children: [
                for (final track in tracks)
                  SimpleDialogOption(
                    onPressed: () => Navigator.of(context).pop(track),
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Text(track.title),
                        Text([
                          if (track.artists.isNotEmpty)
                            track.artists.join(', ')
                          else if (track.uploaderName case final uploader?)
                            uploader,
                          if (track.albumTitle case final album?) album,
                          if (track.durationSeconds case final seconds?)
                            _duration(seconds),
                        ].join(' · ')),
                      ],
                    ),
                  ),
              ],
            ));
    if (selected == null) return;
    await _search(() async {
      final video = await _matcher.choose(selected);
      if (!_searchCurrent) return;
      if (video == null) {
        _error = _locals.playlistExportAlternateFailed;
      } else {
        _rows![index] = (
          status: PlaylistMatchStatus.matched,
          selected: video,
          alternates: tracks
        );
      }
    });
  }

  Future<void> _save() async {
    if (_busy || !_current) return;
    final rows = _rows!;
    if (rows.any((row) =>
        row?.status != PlaylistMatchStatus.matched &&
        row?.status != PlaylistMatchStatus.skipped)) {
      return;
    }
    final videos = [
      for (final row in rows)
        if (row?.selected case final video?) video
    ];
    if (videos.isEmpty) return;
    setState(() {
      _busy = true;
      _saving = true;
      _error = null;
    });
    try {
      final id = await widget.session
          .importPlaylist(_playlistName, videos, canSave: () => _current);
      if (!mounted || _closed) return;
      if (id != null) {
        _close(id);
      } else {
        setState(() => _error = _locals.playlistExportRouteChanged);
      }
    } catch (_) {
      if (mounted && !_closed) {
        setState(() => _error = _locals.playlistExportSaveFailed);
      }
    } finally {
      if (mounted && !_closed) {
        setState(() {
          _busy = false;
          _saving = false;
        });
      }
    }
  }

  String _duration(int seconds) =>
      '${seconds ~/ 60}:${(seconds % 60).toString().padLeft(2, '0')}';

  String _status(PlaylistMatchStatus status) => switch (status) {
        PlaylistMatchStatus.matched => _locals.playlistExportMatched,
        PlaylistMatchStatus.review => _locals.playlistExportNeedsReview,
        PlaylistMatchStatus.unavailable => _locals.playlistExportUnavailable,
        PlaylistMatchStatus.skipped => _locals.playlistExportSkipped,
      };

  Widget _row(
      int index, PlaylistExportTrack track, PlaylistImportMatch? match) {
    final selected = match?.selected;
    return ListTile(
      title: Text(track.title ?? _locals.playlistExportUnknownTrack),
      subtitle: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text([
            if (track.artist case final artist?) artist,
            if (track.album case final album?) album,
            if (track.durationSeconds case final seconds?) _duration(seconds),
            if (match != null) _status(match.status),
          ].join(' · ')),
          if (selected?.musicMetadata case final recording?)
            Text(_locals.playlistExportSelected(
                recording.title, recording.artist)),
        ],
      ),
      trailing: match == null
          ? null
          : PopupMenuButton<VoidCallback>(
              enabled: !_busy && _current && _progress == _rows!.length,
              onSelected: (action) {
                if (!_busy && _current) action();
              },
              itemBuilder: (_) => [
                if (match.alternates.isNotEmpty)
                  PopupMenuItem(
                    enabled: _canSearch,
                    value: () {
                      _alternate(index, match.alternates);
                    },
                    child: Text(_locals.playlistExportChooseAlternate),
                  ),
                if (selected == null)
                  PopupMenuItem(
                    enabled: _canSearch,
                    value: () {
                      _retry(index);
                    },
                    child: Text(_locals.playlistExportRetry),
                  ),
                if (match.status != PlaylistMatchStatus.skipped)
                  PopupMenuItem(
                    value: () => setState(() {
                      _rows![index] = (
                        status: PlaylistMatchStatus.skipped,
                        selected: null,
                        alternates: match.alternates
                      );
                    }),
                    child: Text(_locals.playlistExportSkip),
                  ),
              ],
            ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final rows = _rows;
    int count(PlaylistMatchStatus status) =>
        rows?.where((row) => row?.status == status).length ?? 0;
    final matched = count(PlaylistMatchStatus.matched);
    final skipped = count(PlaylistMatchStatus.skipped);
    final canAct = !_busy && _current;
    return PopScope<String>(
      canPop: !_saving,
      onPopInvokedWithResult: (didPop, _) {
        if (didPop) {
          _closed = true;
          _cancel();
        }
      },
      child: Scaffold(
        appBar: AppBar(
          title: Text(_locals.playlistExportImport),
          leading: CloseButton(onPressed: () {
            if (!_saving) _close();
          }),
        ),
        body: SafeArea(
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              if (_busy && _current && rows == null)
                const LinearProgressIndicator(),
              if (_error case final error?)
                Padding(
                  padding: const EdgeInsets.all(16),
                  child: Text(error,
                      style: TextStyle(
                          color: Theme.of(context).colorScheme.error)),
                ),
              if (rows == null)
                Expanded(
                  child: ListView(
                    padding: const EdgeInsets.all(16),
                    children: [
                      Text(_locals.playlistExportSpotifyHelp),
                      Align(
                        alignment: AlignmentDirectional.centerStart,
                        child: TextButton(
                          onPressed: () => openExternalLink(
                              context,
                              Uri.https('support.spotify.com',
                                  '/us/article/understanding-your-data/')),
                          child: Text(_locals.playlistExportSpotifyGuide),
                        ),
                      ),
                      Text(_locals.playlistExportAppleHelp),
                      Align(
                        alignment: AlignmentDirectional.centerStart,
                        child: TextButton(
                          onPressed: () => openExternalLink(
                              context,
                              Uri.https('support.apple.com',
                                  '/guide/music/mus27cd5060f/mac')),
                          child: Text(_locals.playlistExportAppleGuide),
                        ),
                      ),
                      const SizedBox(height: 12),
                      OutlinedButton(
                        onPressed: canAct ? _pick : null,
                        child: Text(_locals.playlistExportPick),
                      ),
                      if (_playlists.isNotEmpty) ...[
                        DropdownButtonFormField<int>(
                          key: ObjectKey(_playlists),
                          initialValue: _selected,
                          isExpanded: true,
                          decoration: InputDecoration(
                              labelText: _locals.playlistExportSourcePlaylist),
                          items: [
                            for (var index = 0;
                                index < _playlists.length;
                                index++)
                              DropdownMenuItem(
                                value: index,
                                child: Text(
                                    _playlists[index].name.isEmpty
                                        ? _locals.playlistExportUntitled
                                        : _playlists[index].name,
                                    overflow: TextOverflow.ellipsis),
                              ),
                          ],
                          onChanged: canAct
                              ? (index) => setState(() => _selected = index!)
                              : null,
                        ),
                        Text(_locals
                            .playlistExportTrackCount(_playlist.tracks.length)),
                        const SizedBox(height: 8),
                        FilledButton(
                            onPressed: canAct && _playlist.tracks.isNotEmpty
                                ? _match
                                : null,
                            child: Text(_locals.playlistExportFindMatches)),
                      ],
                    ],
                  ),
                )
              else ...[
                Padding(
                  padding: const EdgeInsets.all(16),
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(_playlistName,
                          style: Theme.of(context).textTheme.titleLarge),
                      Text(_locals.playlistExportCounts(
                          matched,
                          count(PlaylistMatchStatus.review),
                          count(PlaylistMatchStatus.unavailable),
                          skipped)),
                      if (_progress < rows.length) ...[
                        Text(_locals.playlistExportProgress(
                            _progress, rows.length)),
                        LinearProgressIndicator(value: _progress / rows.length),
                      ] else if (_busy && _current)
                        const LinearProgressIndicator(),
                    ],
                  ),
                ),
                Expanded(
                  child: ListView.builder(
                    itemCount: rows.length,
                    itemBuilder: (_, index) =>
                        _row(index, _playlist.tracks[index], rows[index]),
                  ),
                ),
                Padding(
                  padding: const EdgeInsets.all(16),
                  child: _progress < rows.length && !_busy && _current
                      ? FilledButton(
                          onPressed: _canSearch ? _match : null,
                          child: Text(_locals.playlistExportRetry),
                        )
                      : FilledButton(
                          onPressed: canAct &&
                                  matched > 0 &&
                                  matched + skipped == rows.length
                              ? _save
                              : null,
                          child: Text(_locals.playlistExportSave),
                        ),
                ),
              ],
            ],
          ),
        ),
      ),
    );
  }
}
