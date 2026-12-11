import 'package:clipious/app/states/app.dart';
import 'package:clipious/globals.dart';
import 'package:clipious/l10n/generated/app_localizations.dart';
import 'package:clipious/player/states/player.dart';
import 'package:clipious/podcasts/models/podcast.dart';
import 'package:clipious/podcasts/services/podcast_downloads.dart';
import 'package:clipious/podcasts/services/podcast_library_service.dart';
import 'package:clipious/utils.dart' show selectKeys;
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_bloc/flutter_bloc.dart';
import 'package:intl/intl.dart';

import 'play_podcast_episode.dart';
import 'podcast_transcript_action.dart';

/// Local subscriptions, cached episodes, and each feed's update interval.
class PodcastLibraryPage extends StatefulWidget {
  final PodcastLibraryService? library;
  final PodcastDownloads? downloads;

  const PodcastLibraryPage({super.key, this.library, this.downloads});

  @override
  State<PodcastLibraryPage> createState() => _PodcastLibraryPageState();
}

class _PodcastLibraryPageState extends State<PodcastLibraryPage> {
  static final _selectShortcuts = <ShortcutActivator, Intent>{
    for (final key in selectKeys) SingleActivator(key): const ActivateIntent(),
  };
  late final AppCubit _app = context.read<AppCubit>();
  late final AppState _session = _app.state;
  late final String _profileId = db.profileId;
  late final _library =
      widget.library ?? PodcastLibraryService.forProfile(db, _profileId);
  late final _downloads =
      widget.downloads ?? PodcastDownloads.forProfile(db, _profileId);
  late final _changes = Listenable.merge([_library.changes, _downloads]);
  final _refreshing = <String>{};
  String? _feedId;
  bool _downloaded = false;

  bool get _current =>
      mounted &&
      !_app.isClosed &&
      !_app.state.globalLoading &&
      !_app.state.sessionRecoveryRequired &&
      db.profileId == _profileId &&
      _app.state.profileId == _session.profileId &&
      _app.state.sessionRevision == _session.sessionRevision;

  void _message(String text) {
    if (_current) {
      ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text(text)));
    }
  }

  Future<void> _add() async {
    if (!_current) return;
    final added = await showDialog<PodcastFeed>(
        context: context,
        builder: (_) =>
            _AddPodcastDialog(library: _library, isCurrent: () => _current));
    if (_current && added != null) {
      setState(() {
        _feedId = added.id;
        _downloaded = false;
      });
    }
  }

  Future<void> _refresh(PodcastFeed feed) async {
    if (!_current || !_refreshing.add(feed.id)) return;
    final locals = AppLocalizations.of(context)!;
    setState(() {});
    try {
      await _library.refresh(feed.id, isCurrent: () => _current);
    } catch (_) {
      if (_current) {
        _message(locals.podcastRefreshFailed);
      }
    } finally {
      if (mounted) setState(() => _refreshing.remove(feed.id));
    }
  }

  String _intervalLabel(AppLocalizations locals, int minutes) {
    if (minutes == 0) return locals.podcastRefreshManual;
    return minutes < 60
        ? locals.podcastRefreshMinutes(minutes)
        : locals.podcastRefreshHours(minutes ~/ 60);
  }

  Future<void> _chooseInterval(PodcastFeed feed) async {
    if (!_current) return;
    final locals = AppLocalizations.of(context)!;
    final selected = await showDialog<int>(
      context: context,
      builder: (context) => Shortcuts(
        shortcuts: _selectShortcuts,
        child: SimpleDialog(
          title: Text(locals.podcastAutomaticUpdates),
          children: [
            for (final minutes in podcastRefreshIntervals)
              ListTile(
                selected: minutes == feed.refreshIntervalMinutes,
                autofocus: minutes == feed.refreshIntervalMinutes,
                title: Text(_intervalLabel(locals, minutes)),
                trailing: minutes == feed.refreshIntervalMinutes
                    ? const Icon(Icons.check)
                    : null,
                onTap: () => Navigator.pop(context, minutes),
              ),
            Align(
              alignment: AlignmentDirectional.centerEnd,
              child: TextButton(
                onPressed: () => Navigator.pop(context),
                child: Text(locals.cancel),
              ),
            ),
          ],
        ),
      ),
    );
    if (selected == null ||
        selected == feed.refreshIntervalMinutes ||
        !_current) {
      return;
    }
    try {
      await _library.setRefreshInterval(feed.id, selected,
          isCurrent: () => _current);
    } catch (_) {
      if (_current) _message(locals.podcastActionFailed);
    }
  }

  Future<void> _unsubscribe(PodcastFeed feed) async {
    if (!_current) return;
    final locals = AppLocalizations.of(context)!;
    try {
      await _library.remove(feed.id);
      if (_current) setState(() => _feedId = null);
    } catch (_) {
      if (_current) _message(locals.podcastActionFailed);
    }
  }

  Future<void> _play(PodcastEpisode episode, String feedTitle,
      {bool requireOffline = false}) async {
    if (!_current) return;
    await playPodcastEpisode(context,
        episode: episode,
        feedTitle: feedTitle,
        profileId: _profileId,
        downloads: _downloads,
        requireOffline: requireOffline);
  }

  Future<void> _download(PodcastFeed feed, PodcastEpisode episode) async {
    if (!_current) return;
    final locals = AppLocalizations.of(context)!;
    try {
      await _downloads.download(feed, episode);
    } catch (_) {
      if (_current) {
        _message(_downloads.errors[episode.id] ?? locals.podcastDownloadFailed);
      }
    }
  }

  Future<void> _removeDownload(String id) async {
    if (!_current) return;
    final locals = AppLocalizations.of(context)!;
    try {
      final player = context.read<PlayerCubit>().podcasts;
      if (player.active && player.offline && player.episode?.id == id) {
        await player.stop();
      }
      if (!_current) return;
      await _downloads.remove(id);
    } catch (_) {
      if (_current) _message(locals.podcastActionFailed);
    }
  }

  Widget? _descriptionPreview(String metadata, String description) {
    if (description.isEmpty) {
      return metadata.isEmpty
          ? null
          : Text(metadata, maxLines: 2, overflow: TextOverflow.ellipsis);
    }
    return Column(
      mainAxisSize: MainAxisSize.min,
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        if (metadata.isNotEmpty)
          Text(metadata, maxLines: 2, overflow: TextOverflow.ellipsis),
        Text(description, maxLines: 2, overflow: TextOverflow.ellipsis),
      ],
    );
  }

  Widget _descriptionButton(String title, String description) => IconButton(
        tooltip: AppLocalizations.of(context)!.podcastDescription,
        onPressed: () {
          if (!_current) return;
          showDialog<void>(
            context: context,
            builder: (_) =>
                _PodcastDescriptionDialog(title: title, text: description),
          );
        },
        icon: const Icon(Icons.description_outlined),
      );

  Widget _episode(PodcastEpisode episode, String feedTitle,
      {PodcastFeed? feed,
      bool requireOffline = false,
      String? fallbackDescription}) {
    final locals = AppLocalizations.of(context)!;
    final saved = _downloads.hasEpisode(episode);
    final busy = _downloads.activeId == episode.id;
    final progress = _downloads.progress[episode.id];
    final description = episode.description.isEmpty
        ? fallbackDescription ?? ''
        : episode.description;
    final details = <String>[
      if (requireOffline) feedTitle,
      if (episode.publishedAt != null)
        DateFormat.yMMMd(Localizations.localeOf(context).toLanguageTag())
            .format(episode.publishedAt!.toLocal()),
      if (episode.durationSeconds != null)
        locals.podcastMinutes(
            Duration(seconds: episode.durationSeconds!).inMinutes),
      if (saved) locals.onDevice,
    ];
    final downloadButton = IconButton(
      tooltip: busy
          ? locals.podcastCancelDownload
          : saved
              ? locals.podcastRemoveDownload
              : locals.download,
      icon: Icon(busy
          ? Icons.cancel_outlined
          : saved
              ? Icons.delete_outline
              : Icons.download_outlined),
      onPressed: busy
          ? () => _downloads.cancel(episode.id)
          : saved
              ? () => _removeDownload(episode.id)
              : feed == null || _downloads.activeId != null
                  ? null
                  : () => _download(feed, episode),
    );
    return Column(children: [
      ListTile(
        key: ValueKey('podcast-episode-${episode.id}'),
        leading: Icon(
            episode.isVideo ? Icons.ondemand_video : Icons.play_circle_outline),
        title:
            Text(episode.title, maxLines: 2, overflow: TextOverflow.ellipsis),
        subtitle: _descriptionPreview(details.join(' · '), description),
        onTap: () => _play(episode, feedTitle, requireOffline: requireOffline),
        trailing: description.isEmpty
            ? downloadButton
            : Row(mainAxisSize: MainAxisSize.min, children: [
                _descriptionButton(episode.title, description),
                downloadButton,
              ]),
      ),
      if (episode.transcripts.isNotEmpty)
        Align(
          alignment: AlignmentDirectional.centerStart,
          child: Padding(
            padding: const EdgeInsetsDirectional.only(start: 16, end: 16),
            child: PodcastTranscriptAction(
              episode: episode,
              profileId: _profileId,
              isCurrent: () => _current,
              showLabel: true,
            ),
          ),
        ),
      if (busy)
        LinearProgressIndicator(
            value: progress == null || progress.total <= 0
                ? null
                : (progress.received / progress.total).clamp(0.0, 1.0)),
      if (_downloads.errors.containsKey(episode.id))
        Padding(
            padding: const EdgeInsets.symmetric(horizontal: 16),
            child: Text(_downloads.errors[episode.id]!,
                style: TextStyle(color: Theme.of(context).colorScheme.error))),
    ]);
  }

  Map<(String, String), PodcastEpisode> _downloadMetadata(
      List<PodcastFeed> feeds, List<PodcastDownload> downloads) {
    final missing = <String, Set<String>>{};
    for (final download in downloads) {
      if (download.episode.description.isEmpty ||
          download.episode.transcripts.isEmpty) {
        (missing[download.feedId] ??= {}).add(download.episode.id);
      }
    }
    return {
      for (final feed in feeds)
        if (missing[feed.id] case final ids?)
          for (final episode in feed.episodes)
            if (ids.contains(episode.id)) (feed.id, episode.id): episode,
    };
  }

  Widget _empty(String message) => Center(
      child: Padding(
          padding: const EdgeInsets.all(24),
          child: Text(message, textAlign: TextAlign.center)));

  @override
  Widget build(BuildContext context) {
    final locals = AppLocalizations.of(context)!;
    return ListenableBuilder(
        listenable: _changes,
        builder: (context, _) {
          final feeds = _library.feeds;
          final feed = feeds.where((item) => item.id == _feedId).firstOrNull;
          final downloads = _downloads.entries;
          final downloadMetadata = feed == null && _downloaded
              ? _downloadMetadata(feeds, downloads)
              : const <(String, String), PodcastEpisode>{};
          return PopScope(
            canPop: feed == null || !TickerMode.of(context),
            onPopInvokedWithResult: (didPop, _) {
              if (!didPop && mounted) setState(() => _feedId = null);
            },
            child: Column(children: [
              if (feed != null)
                ListTile(
                  leading: IconButton(
                      tooltip:
                          MaterialLocalizations.of(context).backButtonTooltip,
                      onPressed: () => setState(() => _feedId = null),
                      icon: const Icon(Icons.arrow_back)),
                  title: Text(feed.title,
                      maxLines: 2, overflow: TextOverflow.ellipsis),
                  subtitle: _descriptionPreview(feed.author, feed.description),
                  trailing: Row(mainAxisSize: MainAxisSize.min, children: [
                    if (feed.description.isNotEmpty)
                      _descriptionButton(feed.title, feed.description),
                    IconButton(
                        tooltip: locals.refresh,
                        onPressed: _refreshing.contains(feed.id)
                            ? null
                            : () => _refresh(feed),
                        icon: const Icon(Icons.refresh)),
                  ]),
                )
              else
                Padding(
                  padding: const EdgeInsets.symmetric(horizontal: 16),
                  child: Wrap(
                      spacing: 12,
                      crossAxisAlignment: WrapCrossAlignment.center,
                      children: [
                        FilledButton.icon(
                            onPressed: _add,
                            icon: const Icon(Icons.add),
                            label: Text(locals.podcastAdd)),
                        FilterChip(
                            label: Text(locals.podcastDownloadedEpisodes),
                            selected: _downloaded,
                            onSelected: (value) =>
                                setState(() => _downloaded = value)),
                      ]),
                ),
              if (feed != null && _refreshing.contains(feed.id))
                const LinearProgressIndicator(),
              Expanded(
                  child: feed != null
                      ? CustomScrollView(slivers: [
                          SliverToBoxAdapter(
                            child: Shortcuts(
                              shortcuts: _selectShortcuts,
                              child: ListTile(
                                leading: const Icon(Icons.update),
                                title: Text(locals.podcastAutomaticUpdates),
                                subtitle: Text(_intervalLabel(
                                    locals, feed.refreshIntervalMinutes)),
                                trailing: const Icon(Icons.chevron_right),
                                onTap: () => _chooseInterval(feed),
                              ),
                            ),
                          ),
                          if (feed.episodes.isEmpty)
                            SliverFillRemaining(
                              hasScrollBody: false,
                              child: _empty(locals.podcastNoEpisodes),
                            )
                          else
                            SliverList.builder(
                                itemCount: feed.episodes.length,
                                itemBuilder: (_, index) => _episode(
                                    feed.episodes[index], feed.title,
                                    feed: feed)),
                        ])
                      : _downloaded
                          ? downloads.isEmpty
                              ? _empty(locals.podcastNoDownloads)
                              : ListView.builder(
                                  itemCount: downloads.length,
                                  itemBuilder: (_, index) {
                                    final download = downloads[index];
                                    final saved = download.episode;
                                    final metadata = downloadMetadata[(
                                      download.feedId,
                                      saved.id
                                    )];
                                    final episode = saved.transcripts.isEmpty &&
                                            metadata != null &&
                                            metadata.transcripts.isNotEmpty
                                        ? saved.withTranscripts(
                                            metadata.transcripts)
                                        : saved;
                                    return _episode(episode, download.feedTitle,
                                        requireOffline: true,
                                        fallbackDescription:
                                            metadata?.description);
                                  })
                          : feeds.isEmpty
                              ? _empty(locals.podcastEmpty)
                              : ListView.builder(
                                  itemCount: feeds.length,
                                  itemBuilder: (_, index) {
                                    final item = feeds[index];
                                    return ListTile(
                                      key: ValueKey('podcast-feed-${item.id}'),
                                      leading: const Icon(Icons.podcasts),
                                      title: Text(item.title,
                                          maxLines: 2,
                                          overflow: TextOverflow.ellipsis),
                                      subtitle: item.author.isEmpty
                                          ? null
                                          : Text(item.author,
                                              maxLines: 1,
                                              overflow: TextOverflow.ellipsis),
                                      onTap: () =>
                                          setState(() => _feedId = item.id),
                                      trailing: PopupMenuButton<String>(
                                          tooltip: locals.podcastActions,
                                          onSelected: (action) =>
                                              action == 'refresh'
                                                  ? _refresh(item)
                                                  : _unsubscribe(item),
                                          itemBuilder: (_) => [
                                                PopupMenuItem(
                                                    value: 'refresh',
                                                    child:
                                                        Text(locals.refresh)),
                                                PopupMenuItem(
                                                    value: 'remove',
                                                    child: Text(locals
                                                        .podcastUnsubscribe)),
                                              ]),
                                    );
                                  })),
            ]),
          );
        });
  }
}

class _PodcastDescriptionDialog extends StatefulWidget {
  const _PodcastDescriptionDialog({required this.title, required this.text});

  final String title;
  final String text;

  @override
  State<_PodcastDescriptionDialog> createState() =>
      _PodcastDescriptionDialogState();
}

class _PodcastDescriptionDialogState extends State<_PodcastDescriptionDialog> {
  final _scroll = ScrollController();

  @override
  void dispose() {
    _scroll.dispose();
    super.dispose();
  }

  KeyEventResult _scrollWithRemote(FocusNode node, KeyEvent event) {
    if (!_scroll.hasClients || event is KeyUpEvent) {
      return KeyEventResult.ignored;
    }
    final step = switch (event.logicalKey) {
      LogicalKeyboardKey.arrowUp => -56.0,
      LogicalKeyboardKey.arrowDown => 56.0,
      _ => 0.0,
    };
    if (step == 0) return KeyEventResult.ignored;
    final position = _scroll.position;
    _scroll.jumpTo((position.pixels + step)
        .clamp(position.minScrollExtent, position.maxScrollExtent));
    return KeyEventResult.handled;
  }

  @override
  Widget build(BuildContext context) => Shortcuts(
        shortcuts: const {
          SingleActivator(LogicalKeyboardKey.select): ActivateIntent(),
        },
        child: Focus(
          skipTraversal: true,
          onKeyEvent: _scrollWithRemote,
          child: AlertDialog(
            title: Text(widget.title,
                maxLines: 2, overflow: TextOverflow.ellipsis),
            content: SizedBox(
              width: 440,
              child: Scrollbar(
                controller: _scroll,
                child: SingleChildScrollView(
                  controller: _scroll,
                  child: SelectionArea(child: Text(widget.text)),
                ),
              ),
            ),
            actions: [
              TextButton(
                autofocus: true,
                onPressed: () => Navigator.of(context).pop(),
                child: Text(MaterialLocalizations.of(context).closeButtonLabel),
              ),
            ],
          ),
        ),
      );
}

class _AddPodcastDialog extends StatefulWidget {
  final PodcastLibraryService library;
  final bool Function() isCurrent;
  const _AddPodcastDialog({required this.library, required this.isCurrent});

  @override
  State<_AddPodcastDialog> createState() => _AddPodcastDialogState();
}

class _AddPodcastDialogState extends State<_AddPodcastDialog> {
  final _url = TextEditingController();
  bool _loading = false;
  bool _cancelled = false;
  String? _error;

  bool get _active =>
      mounted && !_cancelled && ModalRoute.of(context)?.isActive == true;

  bool get _current => _active && widget.isCurrent();

  void _close([PodcastFeed? feed]) {
    if (!_active) return;
    final route = ModalRoute.of<PodcastFeed>(context)!;
    final navigator = Navigator.of(context);
    _cancelled = true;
    if (route.isCurrent) {
      navigator.pop(feed);
    } else {
      navigator.removeRoute(route, feed);
    }
  }

  void _cancel() {
    _close();
  }

  @override
  void dispose() {
    _url.dispose();
    super.dispose();
  }

  Future<void> _submit() async {
    if (_loading || !_current) return;
    final locals = AppLocalizations.of(context)!;
    setState(() {
      _loading = true;
      _error = null;
    });
    try {
      final feed = await widget.library
          .subscribe(_url.text.trim(), isCurrent: () => _current);
      if (_current) _close(feed);
    } catch (_) {
      if (_active) {
        setState(() {
          _loading = false;
          _error = widget.isCurrent()
              ? locals.podcastAddFailed
              : locals.podcastProfileChanged;
        });
      }
    }
  }

  @override
  Widget build(BuildContext context) {
    final locals = AppLocalizations.of(context)!;
    return PopScope<PodcastFeed>(
      onPopInvokedWithResult: (didPop, _) {
        if (didPop) _cancelled = true;
      },
      child: AlertDialog(
        scrollable: true,
        title: Text(locals.podcastAdd),
        content: SizedBox(
          width: 440,
          child: Column(mainAxisSize: MainAxisSize.min, children: [
            Text(locals.podcastPrivacy),
            const SizedBox(height: 16),
            TextField(
              controller: _url,
              autofocus: true,
              enabled: !_loading,
              autocorrect: false,
              enableSuggestions: false,
              keyboardType: TextInputType.url,
              textInputAction: TextInputAction.done,
              maxLength: 4096,
              decoration: InputDecoration(
                  labelText: locals.podcastFeedUrl,
                  hintText: 'https://example.com/feed.xml',
                  counterText: '',
                  errorText: _error,
                  errorMaxLines: 4),
              onSubmitted: (_) => _submit(),
            ),
            if (_loading) ...[
              const SizedBox(height: 12),
              const LinearProgressIndicator(),
            ],
          ]),
        ),
        actions: [
          TextButton(onPressed: _cancel, child: Text(locals.cancel)),
          FilledButton(
              onPressed: _loading ? null : _submit, child: Text(locals.add)),
        ],
      ),
    );
  }
}
