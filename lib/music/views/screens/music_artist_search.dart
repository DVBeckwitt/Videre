import 'dart:async';

import 'package:clipious/search/views/components/voice_search_field.dart';
import 'package:clipious/app/states/app.dart';
import 'package:clipious/content_filter/community_filter.dart';
import 'package:clipious/l10n/generated/app_localizations.dart';
import 'package:clipious/main.dart' show isTv;
import 'package:clipious/music/models/music_collection.dart';
import 'package:clipious/music/models/music_search_text.dart';
import 'package:clipious/music/models/music_track.dart';
import 'package:clipious/music/services/music_catalog_service.dart';
import 'package:clipious/music/views/components/music_library_actions.dart';
import 'package:clipious/music/views/components/music_offline_recovery.dart';
import 'package:clipious/music/views/components/music_pagination_boundary.dart';
import 'package:clipious/music/views/components/music_screen_privacy.dart';
import 'package:clipious/music/views/components/music_selection_row.dart';
import 'package:clipious/music/views/components/music_browse_preload.dart';
import 'package:clipious/music/views/components/music_track_results.dart';
import 'package:clipious/network/network_proxy.dart';
import 'package:clipious/settings/models/db/server.dart';
import 'package:clipious/settings/models/errors/invidious_service_error.dart';
import 'package:clipious/utils.dart' show selectKeyShortcuts;
import 'package:clipious/utils/views/tv/components/tv_overscan.dart';
import 'package:flutter/material.dart';
import 'package:flutter_bloc/flutter_bloc.dart';

bool artistSearchMatches(List<String> terms, Iterable<String?> fields) {
  final text = normalizeMusicSearchText(fields.nonNulls.join(' '));
  return terms.every(text.contains);
}

List<T> artistSongSearchResults<T>(
  String query,
  Iterable<T> songs,
  (String title, String? album) Function(T) fields,
) {
  final terms = musicSearchTerms(query);
  late final matcher = MusicSongSearchMatcher(query);
  final exact = <T>[];
  final close = <T>[];
  for (final song in songs) {
    final (title, album) = fields(song);
    if (artistSearchMatches(terms, [title, album])) {
      exact.add(song);
    } else if (matcher.matchesLoosely([title])) {
      close.add(song);
    }
  }
  return exact..addAll(close);
}

class MusicArtistSearchScaffold extends StatefulWidget {
  const MusicArtistSearchScaffold({
    super.key,
    required this.artistName,
    required this.results,
    this.isAvailable = true,
    this.onQueryChanged,
    this.onSearch,
  });

  final String artistName;
  final Widget Function(BuildContext, String) results;
  final bool isAvailable;
  final ValueChanged<String>? onQueryChanged;
  final ValueChanged<String>? onSearch;

  @override
  State<MusicArtistSearchScaffold> createState() =>
      _MusicArtistSearchScaffoldState();
}

class _MusicArtistSearchScaffoldState extends State<MusicArtistSearchScaffold> {
  final _query = TextEditingController();

  @override
  void dispose() {
    _query.dispose();
    super.dispose();
  }

  void _submit() {
    FocusScope.of(context).unfocus();
    widget.onSearch?.call(_query.text.trim());
  }

  @override
  Widget build(BuildContext context) => LayoutBuilder(builder: _buildPage);

  Widget _buildPage(BuildContext context, BoxConstraints viewport) {
    final locals = AppLocalizations.of(context)!;
    final online = widget.onSearch != null;
    final keyboard = MediaQuery.viewInsetsOf(context).bottom;
    // Keep Back beside the query when a separate toolbar would crowd the
    // results. Scaffold still handles the keyboard inset.
    final compact = !isTv &&
        widget.isAvailable &&
        keyboard > 0 &&
        viewport.maxHeight - keyboard <
            2 * kToolbarHeight + 2 * kMinInteractiveDimension;
    final page = Scaffold(
      appBar: compact ? null : AppBar(title: Text(widget.artistName)),
      body: SafeArea(
        child: !widget.isAvailable
            ? Center(child: Text(locals.musicSourceUnavailable))
            : Column(children: [
                Padding(
                  padding: const EdgeInsets.fromLTRB(16, 4, 16, 8),
                  child: Row(children: [
                    if (compact) const BackButton(),
                    Expanded(
                      child: VoiceSearchField(
                        mode: online
                            ? VoiceSearchMode.online
                            : VoiceSearchMode.filter,
                        scope: widget.artistName,
                        fieldKey: const ValueKey('music-artist-search-query'),
                        controller: _query,
                        autofocus: true,
                        enableIMEPersonalizedLearning: online,
                        textInputAction: TextInputAction.search,
                        maxLength: online ? 200 : null,
                        onChanged: (query) {
                          setState(() {});
                          widget.onQueryChanged?.call(query.trim());
                        },
                        onSubmitted: (_) => _submit(),
                        decoration: InputDecoration(
                          labelText: compact
                              ? locals.musicSearchNamedArtist(widget.artistName)
                              : locals.musicSearchArtistCatalog,
                          prefixIcon: online ? null : const Icon(Icons.search),
                          counterText: '',
                          suffixIcon: _query.text.isEmpty
                              ? null
                              : IconButton(
                                  key: const ValueKey(
                                      'music-artist-search-clear'),
                                  tooltip: MaterialLocalizations.of(context)
                                      .clearButtonTooltip,
                                  icon: const Icon(Icons.clear),
                                  onPressed: () =>
                                      Navigator.of(context).maybePop(),
                                ),
                        ),
                      ),
                    ),
                    if (online)
                      IconButton(
                        key: const ValueKey('music-artist-search-submit'),
                        tooltip: locals.search,
                        onPressed: _query.text.trim().isEmpty ? null : _submit,
                        icon: const Icon(Icons.search),
                      ),
                  ]),
                ),
                Expanded(child: widget.results(context, _query.text.trim())),
              ]),
      ),
    );
    return MusicScreenPrivacySurface(
      child: Shortcuts(
        shortcuts: selectKeyShortcuts,
        child: isTv ? TvOverscan(child: page) : page,
      ),
    );
  }
}

class MusicCatalogArtistSearch extends StatefulWidget {
  const MusicCatalogArtistSearch({
    super.key,
    required this.artistId,
    required this.artistName,
    required this.server,
    required this.isSourceCurrent,
    required this.cachedSongs,
    required this.cachedReleases,
    required this.releaseContinuation,
    required this.needsFirstReleasePage,
    required this.onPlay,
    required this.onOpenRelease,
  });

  final String artistId;
  final String artistName;
  final Server? server;
  final bool Function() isSourceCurrent;
  final List<MusicTrack> cachedSongs;
  final List<MusicCollection> cachedReleases;
  final String? releaseContinuation;
  final bool needsFirstReleasePage;
  final Future<void> Function(BuildContext, MusicTrack, bool Function()) onPlay;
  final Future<void> Function(BuildContext, String) onOpenRelease;

  @override
  State<MusicCatalogArtistSearch> createState() =>
      _MusicCatalogArtistSearchState();
}

class _MusicCatalogArtistSearchState extends State<MusicCatalogArtistSearch> {
  static const _emptyPageLimit = 3;
  final _catalog = musicCatalogService;
  final _filters = communityFilters;
  final _proxy = NetworkProxy.instance;
  final _songs = <String, MusicTrack>{};
  final _songSourceIds = <String>{};
  final _releaseTokens = <String>{};
  final _releasePages = <String>{};
  late final _releases = {
    for (final release in widget.cachedReleases) release.id: release,
  };
  late var _needsFirstReleasePage = widget.needsFirstReleasePage;
  late var _releaseContinuation = widget.releaseContinuation;
  String _query = '';
  int _revision = 0;
  int _songPage = 1;
  int _emptySongPages = 0;
  int _emptyReleasePages = 0;
  bool _songsLoading = false;
  bool _moreSongs = false;
  Object? _songsFailure;
  bool _releasesLoading = false;
  Object? _releaseFailure;
  bool _sourceRetired = false;
  Timer? _cooldown;
  DateTime? _cooldownUntil;
  InvidiousServiceError? _cooldownError;

  bool get _available =>
      !_sourceRetired &&
      identical(_catalog, musicCatalogService) &&
      widget.isSourceCurrent();

  bool get _hasReleasePage =>
      _needsFirstReleasePage || _releaseContinuation != null;

  bool _current(int revision) =>
      mounted &&
      revision == _revision &&
      _available &&
      ModalRoute.of(context)?.isActive != false;

  @override
  void initState() {
    super.initState();
    _proxy.addBeforeApply(_retireSource);
    _filters.changes.addListener(_filtersChanged);
  }

  Future<void> _retireSource() async {
    if (mounted) setState(() => _sourceRetired = true);
  }

  void _filtersChanged() {
    setState(() {
      _revision++;
      _songsLoading = false;
      _emptySongPages = 0;
      _releasesLoading = false;
    });
  }

  void _respectCooldown(Object error) {
    if (error is! InvidiousServiceError) return;
    final delay = error.localRetryAfterFor(widget.server?.url);
    if (delay == null || delay <= Duration.zero) return;
    final until = DateTime.now().add(delay);
    if (_cooldownUntil?.isAfter(until) == true) return;
    _cooldownUntil = until;
    _cooldownError = error;
    _cooldown?.cancel();
    _cooldown = Timer(delay, () {
      setState(() {
        _cooldown = null;
        _cooldownUntil = null;
        _cooldownError = null;
      });
    });
  }

  @override
  void dispose() {
    _cooldown?.cancel();
    _filters.changes.removeListener(_filtersChanged);
    _proxy.removeBeforeApply(_retireSource);
    super.dispose();
  }

  void _reviseQuery(String query) {
    _revision++;
    _query = query;
    _songs.clear();
    _songSourceIds.clear();
    if (query.isNotEmpty) {
      final songs = artistSongSearchResults(
          query, widget.cachedSongs, (song) => (song.title, song.albumTitle));
      for (final song in songs) {
        _songs.putIfAbsent(song.videoId, () => song);
      }
    }
    _songPage = 1;
    _emptySongPages = 0;
    _emptyReleasePages = 0;
    _songsLoading = false;
    _songsFailure = _cooldownError;
    _moreSongs = query.isNotEmpty;
    _releasesLoading = false;
    _releaseFailure = null;
  }

  void _edit(String query) {
    if (query != _query) setState(() => _reviseQuery(''));
  }

  void _search(String query) {
    if (!_available || query.isEmpty) return;
    if (query == _query && _songsLoading && _songPage == 1) return;
    setState(() => _reviseQuery(query));
    unawaited(_loadSongs());
    if (_needsFirstReleasePage) unawaited(_loadReleases());
  }

  Future<void> _loadSongs(
      {bool automatic = false, bool Function()? canAppend}) async {
    if (_songsLoading ||
        !_moreSongs ||
        _cooldown != null ||
        (automatic &&
            (_songsFailure != null || _emptySongPages >= _emptyPageLimit))) {
      return;
    }
    final revision = _revision;
    bool current() => _current(revision);
    if (!current()) return;
    final route = ModalRoute.of(context);
    setState(() {
      _songsLoading = true;
      _songsFailure = null;
    });
    try {
      do {
        final page = await _catalog.searchArtistSongs(
          widget.artistId,
          _query,
          _songPage,
          expectedServer: widget.server,
          isCurrent: current,
        );
        if (!current() || canAppend?.call() == false) return;
        setState(() {
          final ids = page.sourceIds ?? page.songs.map((song) => song.videoId);
          final previousIds = _songSourceIds.length;
          _songSourceIds.addAll(ids);
          final repeated =
              ids.isNotEmpty && _songSourceIds.length == previousIds;
          final added = <MusicTrack>[];
          for (final song in page.songs) {
            if (_songs.containsKey(song.videoId)) continue;
            added.add(song);
            _songs[song.videoId] = song;
          }
          _emptySongPages =
              musicTrackResults(added, showHidden: false).visible.isEmpty
                  ? _emptySongPages + 1
                  : 0;
          _songPage++;
          _moreSongs = page.hasMore && !repeated;
        });
      } while (automatic &&
          _moreSongs &&
          _emptySongPages > 0 &&
          _emptySongPages < _emptyPageLimit &&
          _cooldown == null &&
          route?.isCurrent != false);
    } on MusicCatalogUnsupported {
      if (current()) {
        setState(() => _moreSongs = false);
      }
    } catch (error) {
      if (current()) {
        setState(() {
          _respectCooldown(error);
          _songsFailure = error;
        });
      }
    } finally {
      if (current()) setState(() => _songsLoading = false);
    }
  }

  Future<void> _loadReleases([bool automatic = false]) async {
    if (_releasesLoading ||
        !_hasReleasePage ||
        _cooldown != null ||
        (automatic &&
            (_releaseFailure != null ||
                _emptyReleasePages >= _emptyPageLimit))) {
      return;
    }
    final revision = _revision;
    bool current() => _current(revision);
    if (!current()) return;
    final route = ModalRoute.of(context);
    setState(() {
      _releasesLoading = true;
      _releaseFailure = null;
    });
    try {
      do {
        final token = _releaseContinuation;
        final page = await _catalog.getArtistReleases(
          widget.artistId,
          continuation: token,
          expectedServer: widget.server,
          isCurrent: current,
        );
        if (!current()) return;
        setState(() {
          final signature = page.sourceSignature ??
              page.releases.map((release) => release.id).join('\n');
          final repeated =
              signature.isNotEmpty && !_releasePages.add(signature);
          final terms = musicSearchTerms(_query);
          var addedMatch = false;
          for (final release in page.releases) {
            if (!_releases.containsKey(release.id) &&
                artistSearchMatches(terms, [release.title])) {
              addedMatch = true;
            }
            _releases.putIfAbsent(release.id, () => release);
          }
          _emptyReleasePages = addedMatch ? 0 : _emptyReleasePages + 1;
          if (token != null) _releaseTokens.add(token);
          _releaseContinuation =
              repeated || _releaseTokens.contains(page.continuation)
                  ? null
                  : page.continuation;
          _needsFirstReleasePage = false;
        });
      } while (automatic &&
          _hasReleasePage &&
          _emptyReleasePages > 0 &&
          _emptyReleasePages < _emptyPageLimit &&
          _cooldown == null &&
          route?.isCurrent != false);
    } on MusicCatalogUnsupported {
      if (current()) {
        setState(() {
          _releaseContinuation = null;
          _needsFirstReleasePage = false;
        });
      }
    } catch (error) {
      if (current()) {
        setState(() {
          _respectCooldown(error);
          _releaseFailure = error;
        });
      }
    } finally {
      if (current()) setState(() => _releasesLoading = false);
    }
  }

  Widget _sectionStatus({
    required String section,
    required bool loading,
    required bool more,
    required Object? error,
    required Future<void> Function(bool automatic) load,
    required bool autoPaused,
  }) {
    final locals = AppLocalizations.of(context)!;
    if (loading) {
      return Padding(
        padding: const EdgeInsets.all(16),
        child: LinearProgressIndicator(semanticsLabel: section),
      );
    }
    final revision = _revision;
    return MusicPaginationBoundary(
      onNearEnd: more && error == null && _cooldown == null && !autoPaused
          ? () {
              if (_current(revision)) unawaited(load(true));
            }
          : null,
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          if (error != null)
            Padding(
              padding: const EdgeInsets.symmetric(horizontal: 16),
              child: Text(locals.musicCatalogError),
            ),
          if (more || error != null)
            Padding(
              padding: const EdgeInsets.symmetric(horizontal: 8),
              child: Semantics(
                label: section,
                child: TextButton(
                  onPressed:
                      _cooldown == null ? () => unawaited(load(false)) : null,
                  child: Text(error != null ? locals.retry : locals.loadMore),
                ),
              ),
            ),
          if (isMusicBrowseConnectionFailure(error))
            const Padding(
              padding: EdgeInsets.symmetric(horizontal: 16),
              child: BrowseOfflineMusicButton(),
            ),
        ],
      ),
    );
  }

  Widget _results(BuildContext context, String draft) {
    if (_query.isEmpty || draft != _query) return const SizedBox.shrink();
    final locals = AppLocalizations.of(context)!;
    final terms = musicSearchTerms(_query);
    final visible =
        musicTrackResults(_songs.values.toList(), showHidden: false).visible;
    final releases = _releases.values
        .where((release) => artistSearchMatches(terms, [release.title]));
    final showSongs = visible.isNotEmpty ||
        _songsLoading ||
        _moreSongs ||
        _songsFailure != null;
    final showReleases = releases.isNotEmpty ||
        _releasesLoading ||
        _hasReleasePage ||
        _releaseFailure != null;
    if (!showSongs && !showReleases) {
      return Center(child: Text(locals.musicNoResults));
    }
    final revision = _revision;
    MusicSelectionOccurrence occurrence(MusicTrack song) =>
        MusicSelectionOccurrence(
            source: (this, revision), id: song.videoId, title: song.title);
    Future<void> play(MusicTrack song) => selectMusicRow(context,
        occurrence(song), (current) => widget.onPlay(context, song, current),
        isCurrent: () => _current(revision));
    return ListView(
      key: ValueKey(_query),
      keyboardDismissBehavior: ScrollViewKeyboardDismissBehavior.onDrag,
      children: [
        if (showSongs) ...[
          ListTile(title: Text(locals.musicSongs)),
          for (final (index, (song, _)) in visible.indexed)
            MusicBrowsePreload(
                song: song.toVideo(),
                index: index,
                occurrence: occurrence(song),
                isCurrent: () => _current(revision),
                child: ListTile(
                  key: ValueKey('music-artist-search-song-${song.videoId}'),
                  leading: MusicSelectionRowIndicator(
                      occurrence: occurrence(song),
                      child: const Icon(Icons.audiotrack_outlined)),
                  title: Text(song.title),
                  subtitle:
                      song.albumTitle == null ? null : Text(song.albumTitle!),
                  trailing: MusicLibraryActions(
                      videos: [song.toVideo()], onPlay: () => play(song)),
                  onTap: () => play(song),
                )),
          Builder(
            builder: (footer) => _sectionStatus(
              section: locals.musicSongs,
              loading: _songsLoading,
              more: _moreSongs,
              error: _songsFailure,
              load: (automatic) => _loadSongs(
                automatic: automatic,
                canAppend: showReleases
                    ? MusicPaginationBoundary.guardSectionAppend(footer)
                    : null,
              ),
              autoPaused: _emptySongPages >= _emptyPageLimit,
            ),
          ),
        ],
        if (showReleases) ...[
          ListTile(title: Text(locals.musicArtistReleases)),
          for (final release in releases)
            ListTile(
              key: ValueKey('music-artist-search-release-${release.id}'),
              leading: const Icon(Icons.album_outlined),
              title: Text(release.title),
              trailing: const Icon(Icons.chevron_right),
              onTap: () {
                if (_current(revision)) {
                  unawaited(widget.onOpenRelease(context, release.id));
                }
              },
            ),
          _sectionStatus(
            section: locals.musicArtistReleases,
            loading: _releasesLoading,
            more: _hasReleasePage,
            error: _releaseFailure,
            load: _loadReleases,
            autoPaused: _emptyReleasePages >= _emptyPageLimit,
          ),
        ],
      ],
    );
  }

  @override
  Widget build(BuildContext context) {
    context.watch<AppCubit>();
    return MusicArtistSearchScaffold(
      artistName: widget.artistName,
      isAvailable: _available,
      onQueryChanged: _edit,
      onSearch: _search,
      results: (context, draft) =>
          MusicPaginationScrollRegion(child: _results(context, draft)),
    );
  }
}
