import 'dart:async';

import 'package:clipious/app/states/app.dart';
import 'package:clipious/l10n/generated/app_localizations.dart';
import 'package:clipious/music/models/music_library_entry.dart';
import 'package:clipious/music/models/music_playlist.dart';
import 'package:clipious/music/services/music_catalog_service.dart';
import 'package:clipious/music/views/components/music_catalog_cards.dart';
import 'package:clipious/music/views/components/music_library_actions.dart';
import 'package:clipious/network/http_request_cancellation.dart';
import 'package:clipious/videos/models/watch_video_selection.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter_bloc/flutter_bloc.dart';

class MusicPlaylistOverlapShelf extends StatefulWidget {
  final String playlistId;
  final WatchVideoAccount? catalogAccount;
  final ValueChanged<String> onOpen;

  const MusicPlaylistOverlapShelf({
    super.key,
    required this.playlistId,
    this.catalogAccount,
    required this.onOpen,
  });

  @override
  State<MusicPlaylistOverlapShelf> createState() =>
      _MusicPlaylistOverlapShelfState();
}

class _MusicPlaylistOverlapShelfState extends State<MusicPlaylistOverlapShelf> {
  late final MusicLibrarySession _session;
  List<String> _candidates = const [];
  HttpRequestCancellation? _request;
  List<MusicPlaylist> _matches = const [];

  @override
  void initState() {
    super.initState();
    _session = MusicLibrarySession(context.read<AppCubit>());
    _session.library.changes.addListener(_refresh);
    _refresh();
  }

  @override
  void dispose() {
    _session.library.changes.removeListener(_refresh);
    _request?.cancel();
    super.dispose();
  }

  void _refresh() {
    final library = _session.library;
    final candidates =
        library.restrictedPlaylistSource(widget.playlistId) != null
            ? <String>[]
            : library.entries
                .where((entry) =>
                    entry.kind == MusicLibraryKind.playlist &&
                    entry.isListed != false &&
                    library.restrictedPlaylistSource(entry.id) == null &&
                    entry.id != widget.playlistId &&
                    isMusicPlaylistOverlapCandidate(entry.id))
                .map((entry) => entry.id)
                .take(musicPlaylistOverlapCandidateLimit)
                .toList();
    if (listEquals(_candidates, candidates)) return;
    _request?.cancel();
    setState(() {
      _candidates = candidates;
      _matches = const [];
    });
    if (candidates.isNotEmpty && _session.isCurrent) {
      unawaited(_load(candidates));
    }
  }

  Future<void> _load(List<String> candidates) async {
    final request = _request = HttpRequestCancellation();
    bool current() =>
        mounted &&
        identical(_request, request) &&
        !request.isCancelled &&
        _session.isCurrent;
    void publish(List<MusicPlaylist> matches) {
      if (current()) setState(() => _matches = matches);
    }

    try {
      final matches = await request.run(() => musicCatalogService
          .findPlaylistsWithSongsInCommon(widget.playlistId, candidates,
              catalogAccount: widget.catalogAccount,
              onProgress: publish,
              isCurrent: current));
      publish(matches);
    } catch (_) {
      // A stale or inaccessible source must also withdraw its partial matches.
      publish(const []);
    } finally {
      if (identical(_request, request)) _request = null;
    }
  }

  @override
  Widget build(BuildContext context) {
    if (!_session.isCurrent || _matches.isEmpty) return const SizedBox.shrink();
    final matches = _matches;
    return Padding(
      padding: const EdgeInsets.only(top: 16),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Semantics(
            header: true,
            child: Text(
              AppLocalizations.of(context)!.musicPlaylistsWithSongsInCommon,
              style: Theme.of(context).textTheme.titleMedium,
            ),
          ),
          const SizedBox(height: 8),
          MusicCatalogShelf(
            itemCount: matches.length,
            itemBuilder: (context, index) {
              final playlist = matches[index];
              return MusicCatalogCard(
                key: ValueKey(('music-playlist-overlap', playlist.id)),
                title: playlist.title,
                subtitle: playlist.author,
                thumbnails: playlist.thumbnails,
                onOpen: () {
                  if (_session.isCurrent &&
                      _session.library
                          .contains(MusicLibraryKind.playlist, playlist.id)) {
                    widget.onOpen(playlist.id);
                  }
                },
              );
            },
          ),
        ],
      ),
    );
  }
}
