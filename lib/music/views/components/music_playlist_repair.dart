import 'package:flutter/material.dart';
import 'package:flutter_bloc/flutter_bloc.dart';

import '../../../app/states/app.dart';
import '../../../globals.dart';
import '../../../l10n/generated/app_localizations.dart';
import '../../../network/http_request_cancellation.dart';
import '../../../playlists/models/playlist.dart';
import '../../../playlists/models/playlist_reference.dart';
import '../../../utils.dart' show selectKeyShortcuts;
import '../../../videos/models/video.dart';
import '../../models/music_collection.dart';
import '../../services/music_catalog_service.dart';
import '../../services/music_playlist_repair.dart';
import 'package:clipious/utils/media_duration.dart';
import 'music_library_actions.dart';

Future<void> showMusicPlaylistRepair(
  BuildContext context, {
  required PlaylistReference reference,
  required List<Video> songs,
  Playlist? local,
  MusicCollection? collection,
  required bool Function() isCurrent,
}) async {
  final session = MusicLibrarySession(context.read<AppCubit>());
  final playlists = service;
  final locals = AppLocalizations.of(context)!;
  final copy = collection == null
      ? null
      : locals.musicPlaylistRepairCopyName(collection.title);
  bool current() =>
      context.mounted &&
      session.isCurrent &&
      reference.matchesOwner(db) &&
      isCurrent();
  if (!current() || (local == null) == (collection == null)) return;
  final count = await session.showDialog<int>(
      context,
      (dialog) => Shortcuts(
            shortcuts: selectKeyShortcuts,
            child: _Review(
              reference: reference,
              songs: songs,
              session: session,
              isCurrent: current,
              collection: collection,
              save: (approved, canSave) async {
                if (copy != null) {
                  return await session.importPlaylist(
                          copy,
                          [
                            for (final (index, song) in songs.indexed)
                              approved[index] ?? song,
                          ],
                          canSave: canSave) !=
                      null;
                }
                final saved = await playlists.replaceLocalPlaylistMusicEntries(
                    reference,
                    expected: local!,
                    replacements: approved,
                    isCurrent: canSave);
                if (saved) session.library.notifyChanged();
                return saved;
              },
            ),
          ));
  if (count == null || !context.mounted || !session.isCurrent) return;
  ScaffoldMessenger.of(context).showSnackBar(SnackBar(
      content: Text(copy == null
          ? locals.musicPlaylistRepairSaved(count)
          : locals.musicPlaylistRepairCopySaved(copy))));
}

class _Review extends StatefulWidget {
  const _Review(
      {required this.reference,
      required this.songs,
      required this.collection,
      required this.session,
      required this.isCurrent,
      required this.save});

  final PlaylistReference reference;
  final List<Video> songs;
  final MusicCollection? collection;
  final MusicLibrarySession session;
  final bool Function() isCurrent;
  final Future<bool> Function(Map<int, Video>, bool Function()) save;

  @override
  State<_Review> createState() => _ReviewState();
}

class _ReviewState extends State<_Review> {
  late final _repair = MusicPlaylistRepair(
    widget.reference,
    widget.songs,
    isCurrent: () => mounted && _route?.isCurrent == true && widget.isCurrent(),
    hasOfflineSource: widget.session.hasOfflineSource,
  );
  ModalRoute<int>? _route;
  final _requests = HttpRequestCancellation();
  final _approved = <int, Video>{};
  List<MapEntry<int, Video?>>? _results;
  int _checked = 0;
  int _total = 0;
  bool _saving = false;
  String? _error;
  AppLocalizations get _locals => AppLocalizations.of(context)!;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted) _scan();
    });
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    _route = ModalRoute.of(context);
  }

  @override
  void dispose() {
    _requests.cancel();
    super.dispose();
  }

  void _failed(Object error) {
    if (!mounted) return;
    setState(() {
      _saving = false;
      _error = error is MusicPlaylistAccessChanged || !_repair.current
          ? _locals.musicPlaylistRepairChanged
          : _locals.musicPlaylistRepairFailed;
    });
  }

  Future<void> _scan() async {
    try {
      final results = await _requests.run(() => _repair.scan((checked, total) {
            if (mounted) {
              setState(() {
                _checked = checked;
                _total = total;
              });
            }
          }));
      if (mounted) setState(() => _results = results.entries.toList());
    } catch (error) {
      _failed(error);
    }
  }

  Future<void> _apply() async {
    if (_saving || _approved.isEmpty) return;
    setState(() => _saving = true);
    try {
      final changes = await _requests.run(() => _repair.recheck(_approved));
      if (widget.collection case final collection?) {
        await _requests.run(() => _repair.verifyCollection(collection));
      }
      bool canSave() => _repair.canSave(changes);
      if (!canSave() || !await widget.save(changes, canSave)) {
        throw const MusicPlaylistAccessChanged();
      }
      final route = _route;
      if (!mounted || route == null || !route.isActive) return;
      if (route.isCurrent) {
        route.navigator!.pop(changes.length);
      } else {
        route.navigator!.removeRoute(route, changes.length);
      }
    } catch (error) {
      _failed(error);
    }
  }

  String _label(Video video, {bool upload = false}) => [
        if (upload && video.author?.trim().isNotEmpty == true)
          video.author!
        else
          video.musicMetadata!.artist,
        if (video.musicMetadata!.album case final album?) album,
        if (video.lengthSeconds case final seconds? when seconds > 0)
          formatMediaDuration(seconds),
      ].where((part) => part.isNotEmpty).join(' · ');

  Widget _row(MapEntry<int, Video?> result) {
    final index = result.key;
    final original = widget.songs[index];
    final candidate = result.value;
    final title = Text(_locals.musicPlaylistRepairPosition(
        index + 1, original.musicMetadata!.title));
    final details = _label(original);
    if (candidate == null) {
      return ListTile(
          title: title,
          subtitle: Text([
            if (details.isNotEmpty) details,
            _locals.musicNoOtherVersion
          ].join('\n')));
    }
    return CheckboxListTile(
      key: ValueKey('music-playlist-repair-$index'),
      controlAffinity: ListTileControlAffinity.leading,
      title: title,
      subtitle: Text([
        if (details.isNotEmpty) details,
        '→ ${candidate.title ?? candidate.musicMetadata!.title}',
        _label(candidate, upload: true),
      ].join('\n')),
      value: _approved.containsKey(index),
      onChanged: (checked) => setState(() {
        if (checked == true) {
          _approved[index] = candidate;
        } else {
          _approved.remove(index);
        }
      }),
    );
  }

  String _status() {
    if (_error case final message?) return message;
    if (_saving) return _locals.musicPlaylistRepairSaving;
    final results = _results;
    if (results == null) {
      return _locals.musicPlaylistRepairScanning(_checked, _total);
    }
    if (results.isEmpty) return _locals.musicPlaylistRepairNone;
    return widget.collection == null
        ? _locals.musicPlaylistRepairReview
        : _locals.musicPlaylistRepairCopyReview;
  }

  @override
  Widget build(BuildContext context) {
    final locals = _locals;
    final results = _results;
    final review =
        results != null && results.isNotEmpty && _error == null && !_saving;
    final copy = widget.collection != null;
    return Dialog.fullscreen(
      child: Scaffold(
        appBar: AppBar(
          leading: const CloseButton(),
          title: Text(locals.musicPlaylistRepair),
        ),
        body: SafeArea(
          child: Column(children: [
            if (_saving || results == null && _error == null)
              LinearProgressIndicator(
                  value: _saving || _total == 0 ? null : _checked / _total),
            Padding(
                padding: const EdgeInsets.all(16),
                child: Semantics(liveRegion: true, child: Text(_status()))),
            if (review) ...[
              Expanded(
                  child: ListView.builder(
                itemCount: results.length,
                itemBuilder: (_, i) => _row(results[i]),
              )),
              Padding(
                  padding: const EdgeInsets.all(16),
                  child: FilledButton(
                    key: const ValueKey('music-playlist-repair-apply'),
                    onPressed: _approved.isEmpty ? null : _apply,
                    child: Text(copy
                        ? locals.musicPlaylistRepairCopy(_approved.length)
                        : locals.musicPlaylistRepairApply(_approved.length)),
                  )),
            ]
          ]),
        ),
      ),
    );
  }
}
