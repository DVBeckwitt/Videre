import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';

import '../../l10n/generated/app_localizations.dart';
import '../../utils.dart' show selectKeys;
import '../models/podcast.dart';
import '../services/podcast_directory.dart';
import '../services/podcast_library_service.dart';
import '../services/podcast_opml.dart';

enum _Mode { menu, rss, search, opml }

enum _ImportStatus { ready, skipped, existing, added, failed, invalid }

class AddPodcastDialog extends StatefulWidget {
  final PodcastLibraryService library;
  final bool Function() isCurrent;
  final PodcastDirectory? directory;

  const AddPodcastDialog({
    super.key,
    required this.library,
    required this.isCurrent,
    this.directory,
  });

  @override
  State<AddPodcastDialog> createState() => _AddPodcastDialogState();
}

class _AddPodcastDialogState extends State<AddPodcastDialog> {
  static final _selectShortcuts = <ShortcutActivator, Intent>{
    for (final key in selectKeys) SingleActivator(key): const ActivateIntent(),
  };

  final _input = TextEditingController();
  _Mode _mode = _Mode.menu;
  bool _loading = false;
  bool _cancelled = false;
  String? _error;
  List<PodcastShow>? _shows;
  List<PodcastOpmlEntry> _entries = const [];
  List<_ImportStatus> _statuses = [];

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

  void _show(_Mode mode) {
    if (!_current || _loading) return;
    _input.clear();
    setState(() {
      _mode = mode;
      _error = null;
      _shows = null;
      _entries = const [];
      _statuses = [];
    });
  }

  Future<void> _run(Future<void> Function() action, String failure) async {
    if (!_current || _loading) return;
    final locals = AppLocalizations.of(context)!;
    setState(() {
      _loading = true;
      _error = null;
    });
    try {
      await action();
    } catch (_) {
      if (_active) setState(() => _error = failure);
    } finally {
      if (_active) {
        setState(() {
          _loading = false;
          if (!widget.isCurrent()) _error = locals.podcastProfileChanged;
        });
      }
    }
  }

  Future<void> _subscribe(String link) => _run(() async {
        final feed =
            await widget.library.subscribe(link, isCurrent: () => _current);
        if (_current) _close(feed);
      }, AppLocalizations.of(context)!.podcastAddFailed);

  Future<void> _search() => _run(() async {
        final term = _input.text;
        setState(() => _shows = null);
        final results =
            await (widget.directory ?? PodcastDirectory()).search(term);
        if (_current) setState(() => _shows = results);
      }, AppLocalizations.of(context)!.podcastSearchFailed);

  Future<void> _pick() async {
    _show(_Mode.opml);
    await _run(() async {
      final text = await pickPodcastOpml();
      if (!_current) return;
      if (text == null) {
        setState(() => _mode = _Mode.menu);
        return;
      }
      final entries = await compute(parsePodcastOpml, text);
      if (!_current) return;
      final subscribed =
          widget.library.feeds.map((feed) => feed.feedUrl).toSet();
      setState(() {
        _entries = entries;
        _statuses = [
          for (final entry in entries)
            switch (entry.feed) {
              null => _ImportStatus.invalid,
              final url when subscribed.contains(url.toString()) =>
                _ImportStatus.existing,
              _ => _ImportStatus.ready,
            },
        ];
      });
    }, AppLocalizations.of(context)!.podcastOpmlFailed);
  }

  Future<void> _import(Iterable<int> indices) => _run(() async {
        for (final index in indices) {
          if (!_current) return;
          final link = _entries[index].feed.toString();
          var status = _ImportStatus.added;
          try {
            if (widget.library.feeds.any((feed) => feed.feedUrl == link)) {
              status = _ImportStatus.existing;
            } else {
              await widget.library.subscribe(link, isCurrent: () => _current);
            }
          } catch (_) {
            status = _ImportStatus.failed;
          }
          if (!_current) return;
          setState(() => _statuses[index] = status);
        }
      }, AppLocalizations.of(context)!.podcastOpmlFailed);

  @override
  void dispose() {
    _input.dispose();
    super.dispose();
  }

  Widget _feedAddress(Uri feed) => Text(
        '${feed.origin}${feed.path}',
        maxLines: 2,
        overflow: TextOverflow.ellipsis,
      );

  Widget _previewList(int count, Widget Function(BuildContext, int) builder) =>
      SizedBox(
        height:
            (MediaQuery.sizeOf(context).height * .36).clamp(90, 280).toDouble(),
        child: ListView.builder(itemCount: count, itemBuilder: builder),
      );

  List<Widget> _menu(AppLocalizations locals) => [
        ListTile(
          autofocus: true,
          leading: const Icon(Icons.search),
          title: Text(locals.podcastSearchShows),
          onTap: () => _show(_Mode.search),
        ),
        ListTile(
          leading: const Icon(Icons.link),
          title: Text(locals.podcastPasteRss),
          onTap: () => _show(_Mode.rss),
        ),
        ListTile(
          leading: const Icon(Icons.file_open_outlined),
          title: Text(locals.podcastImportOpml),
          onTap: _pick,
        ),
      ];

  Widget _rss(AppLocalizations locals) => TextField(
        controller: _input,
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
        ),
        onSubmitted: _subscribe,
      );

  List<Widget> _directory(AppLocalizations locals) => [
        Text(locals.podcastDirectoryDisclosure),
        TextField(
          controller: _input,
          autofocus: true,
          enabled: !_loading,
          textInputAction: TextInputAction.search,
          maxLength: 200,
          decoration: InputDecoration(
            labelText: locals.podcastShowName,
            counterText: '',
            suffixIcon: IconButton(
              onPressed: _loading ? null : _search,
              icon: const Icon(Icons.search),
              tooltip: locals.podcastSearchShows,
            ),
          ),
          onSubmitted: (_) => _search(),
        ),
        if (_shows?.isEmpty == true) Text(locals.podcastSearchEmpty),
        if (_shows case final shows? when shows.isNotEmpty)
          _previewList(shows.length, (context, index) {
            final show = shows[index];
            return ListTile(
              title: Text(show.title),
              subtitle: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(show.publisher.isEmpty
                      ? locals.podcastUnknownPublisher
                      : show.publisher),
                  _feedAddress(show.feed),
                ],
              ),
              trailing: IconButton(
                icon: const Icon(Icons.add),
                tooltip: locals.add,
                onPressed:
                    _loading ? null : () => _subscribe(show.feed.toString()),
              ),
            );
          }),
      ];

  List<Widget> _preview(AppLocalizations locals) => [
        if (_entries.isEmpty && !_loading && _error == null)
          Text(locals.podcastOpmlEmpty),
        if (_entries.isNotEmpty)
          _previewList(_entries.length, (context, index) {
            final entry = _entries[index];
            final status = _statuses[index];
            final label = switch (status) {
              _ImportStatus.existing => locals.podcastAlreadySubscribed,
              _ImportStatus.added => locals.podcastImported,
              _ImportStatus.failed => locals.podcastAddFailed,
              _ImportStatus.invalid => locals.podcastInvalidLink,
              _ => null,
            };
            final title = Text(
                entry.title.isNotEmpty
                    ? entry.title
                    : entry.feed?.host ?? locals.podcastFeedUrl,
                maxLines: 2,
                overflow: TextOverflow.ellipsis);
            final details = Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                if (entry.feed case final url?) _feedAddress(url),
                if (label != null) Text(label),
              ],
            );
            if (status == _ImportStatus.ready ||
                status == _ImportStatus.skipped) {
              return CheckboxListTile(
                title: title,
                subtitle: details,
                value: status == _ImportStatus.ready,
                onChanged: _loading
                    ? null
                    : (checked) => setState(() {
                          _statuses[index] = checked == true
                              ? _ImportStatus.ready
                              : _ImportStatus.skipped;
                        }),
              );
            }
            return ListTile(
              title: title,
              subtitle: details,
              trailing: status == _ImportStatus.failed
                  ? IconButton(
                      tooltip: locals.podcastRetryFeed,
                      icon: const Icon(Icons.refresh),
                      onPressed: _loading ? null : () => _import([index]),
                    )
                  : null,
            );
          }),
      ];

  @override
  Widget build(BuildContext context) {
    final locals = AppLocalizations.of(context)!;
    final content = switch (_mode) {
      _Mode.menu => _menu(locals),
      _Mode.rss => [
          Text(locals.podcastPrivacy),
          const SizedBox(height: 16),
          _rss(locals)
        ],
      _Mode.search => _directory(locals),
      _Mode.opml => _preview(locals),
    };
    return PopScope<PodcastFeed>(
      onPopInvokedWithResult: (didPop, _) {
        if (didPop) _cancelled = true;
      },
      child: Shortcuts(
        shortcuts: _selectShortcuts,
        child: AlertDialog(
          scrollable: true,
          title: Text(switch (_mode) {
            _Mode.menu => locals.podcastAdd,
            _Mode.rss => locals.podcastPasteRss,
            _Mode.search => locals.podcastSearchShows,
            _Mode.opml => locals.podcastImportOpml,
          }),
          content: SizedBox(
            width: 440,
            child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                ...content,
                if (_error case final error?)
                  Text(error,
                      style: TextStyle(
                          color: Theme.of(context).colorScheme.error)),
                if (_loading) ...[
                  const SizedBox(height: 12),
                  const LinearProgressIndicator(),
                ],
              ],
            ),
          ),
          actions: [
            if (_mode != _Mode.menu && !_loading)
              TextButton(
                  onPressed: () => _show(_Mode.menu),
                  child: Text(
                      MaterialLocalizations.of(context).backButtonTooltip)),
            TextButton(onPressed: () => _close(), child: Text(locals.cancel)),
            if (_mode == _Mode.rss)
              FilledButton(
                  onPressed: _loading ? null : () => _subscribe(_input.text),
                  child: Text(locals.add)),
            if (_mode == _Mode.opml && _statuses.contains(_ImportStatus.ready))
              FilledButton(
                onPressed: _loading
                    ? null
                    : () => _import([
                          for (var i = 0; i < _statuses.length; i++)
                            if (_statuses[i] == _ImportStatus.ready) i,
                        ]),
                child: Text(locals.podcastImportSelected),
              ),
          ],
        ),
      ),
    );
  }
}
