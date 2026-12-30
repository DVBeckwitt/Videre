import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';

import '../../../main.dart' show isTv;
import '../../../videos/models/video.dart';
import '../../models/music_song_selection.dart';
import 'music_song_selection_bar.dart';

/// Keeps one active selection across the independently rebuilt Home shelves.
class MusicDiscoverySelectionOwner extends ValueNotifier<Object?> {
  MusicDiscoverySelectionOwner() : super(null);

  bool _disposed = false;
  int _revision = 0;

  void claim(Object? owner) {
    if (_disposed || identical(value, owner)) return;
    _revision++;
    value = owner;
  }

  void release(Object owner) {
    if (identical(value, owner)) claim(null);
  }

  @override
  void dispose() {
    _disposed = true;
    super.dispose();
  }
}

class MusicDiscoverySelectionScope
    extends InheritedNotifier<MusicDiscoverySelectionOwner> {
  const MusicDiscoverySelectionScope({
    super.key,
    required MusicDiscoverySelectionOwner owner,
    required super.child,
  }) : super(notifier: owner);

  static MusicDiscoverySelectionOwner? maybeOf(BuildContext context) => context
      .dependOnInheritedWidgetOfExactType<MusicDiscoverySelectionScope>()
      ?.notifier;
}

class MusicDiscoverySelectionRows {
  const MusicDiscoverySelectionRows(
      this._selecting, this._selected, this._toggle, this.isCurrent);

  final bool _selecting;
  final bool Function() isCurrent;
  final bool Function(int) _selected;
  final void Function(int, Video?) _toggle;

  bool? selected(int index) => _selecting ? _selected(index) : null;
  VoidCallback toggle(int index) => () => _toggle(index, null);
  void selectResolved(int index, Video song) => _toggle(index, song);
}

typedef _RowId = (Object, int);
typedef MusicDiscoverySongLookup = ({
  List<Object> keys,
  Video? Function(int) direct,
  bool Function(int, Video) allowed,
});

class MusicDiscoverySongSelection extends StatefulWidget {
  const MusicDiscoverySongSelection({
    super.key,
    required this.source,
    required this.songs,
    required this.isCurrent,
    required this.builder,
    this.fill = false,
    this.sliver = false,
  })  : lookup = null,
        assert(!fill || !sliver);

  const MusicDiscoverySongSelection.withLookup({
    super.key,
    required this.source,
    required MusicDiscoverySongLookup this.lookup,
    required this.isCurrent,
    required this.builder,
    this.fill = false,
    this.sliver = false,
  })  : songs = const [],
        assert(!fill || !sliver);

  final MusicDiscoverySongLookup? lookup;
  final Object source;
  final List<Video> songs;
  final bool Function() isCurrent;
  final Widget Function(BuildContext, MusicDiscoverySelectionRows) builder;
  final bool fill;
  final bool sliver;

  @override
  State<MusicDiscoverySongSelection> createState() =>
      _MusicDiscoverySongSelectionState();
}

class _MusicDiscoverySongSelectionState
    extends State<MusicDiscoverySongSelection> {
  final _selection = MusicSongSelection<_RowId>();
  final _resolved = <_RowId, Video>{};
  final _owner = Object();
  final _closeFocus = FocusNode();
  MusicDiscoverySelectionOwner? _home;
  int _revision = 0;
  int _session = 0;

  Map<_RowId, Video> _rows() {
    if (widget.lookup case final lookup?) {
      if (!_selection.active) return const {};
      return {
        for (final (index, key) in lookup.keys.indexed)
          if (lookup.direct(index) ?? _resolved[(key, 0)] case final song?
              when lookup.allowed(index, song))
            (key, 0): song,
      };
    }
    final songs = widget.songs;
    final counts = <String, int>{};
    return {
      for (final song in songs)
        (
          song.videoId,
          counts.update(song.videoId, (count) => count + 1, ifAbsent: () => 0)
        ): song,
    };
  }

  void _retire() {
    _resolved.clear();
    _selection.clear();
    _session++;
    _revision++;
    final home = _home;
    if (home != null && identical(home.value, _owner)) {
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (!_selection.active) home.release(_owner);
      });
    }
  }

  void _close() {
    setState(() {
      _resolved.clear();
      _selection.clear();
      _session++;
      _revision++;
    });
    _home?.release(_owner);
  }

  @override
  void didUpdateWidget(MusicDiscoverySongSelection oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.source != widget.source) _retire();
  }

  @override
  void dispose() {
    _retire();
    _closeFocus.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    _home = MusicDiscoverySelectionScope.maybeOf(context);
    final home = _home;
    final enabled = TickerMode.of(context) && widget.isCurrent();
    if (!enabled || (home?.value != null && home?.value != _owner)) {
      if (_selection.active) _retire();
    }
    final rows = _rows();
    final keys = widget.lookup?.keys;
    final ids =
        keys == null ? rows.keys.toList() : [for (final key in keys) (key, 0)];
    _resolved.removeWhere((id, _) => !rows.containsKey(id));
    _selection.retain(rows.keys);
    final active = _selection.active;
    final source = widget.source;
    final revision = _revision;
    final chosen = ids.where(_selection.contains).toList();
    final selecting = enabled && (active || home?.value != null);

    bool current() =>
        mounted &&
        TickerMode.of(context) &&
        widget.isCurrent() &&
        widget.source == source &&
        _revision == revision &&
        (home == null || home.value == _owner) &&
        listEquals(chosen, _rows().keys.where(_selection.contains).toList());

    final ownership = home?._revision ?? 0;
    final session = _session;
    bool sameSelection() =>
        mounted &&
        widget.source == source &&
        session == _session &&
        (home == null ||
            home._revision == ownership ||
            selecting &&
                home._revision == ownership + 1 &&
                home.value == _owner);
    void toggle(int index, Video? resolved) {
      if (!mounted ||
          !TickerMode.of(context) ||
          !widget.isCurrent() ||
          widget.source != source) {
        return;
      }
      if (resolved != null) {
        final lookup = widget.lookup;
        if (!sameSelection() ||
            lookup == null ||
            lookup.keys.elementAtOrNull(index) != ids[index].$1 ||
            !lookup.allowed(index, resolved)) {
          return;
        }
        if (lookup.direct(index) == null) _resolved[ids[index]] = resolved;
      } else if (!_rows().containsKey(ids[index])) {
        return;
      }
      final entering = !_selection.active;
      setState(() {
        _revision++;
        _selection.toggle(ids[index]);
      });
      home?.claim(_owner);
      if (entering && isTv) _closeFocus.requestFocus();
    }

    final content = widget.builder(
        context,
        MusicDiscoverySelectionRows(selecting,
            (i) => _selection.contains(ids[i]), toggle, sameSelection));
    final bar = active
        ? MusicSongSelectionBar(
            selected: [for (final id in chosen) rows[id]!],
            allSelected: _selection.allSelected(ids),
            onToggleAll: ids.isEmpty || rows.length != ids.length
                ? null
                : () => setState(() {
                      _selection.toggleAll(ids);
                      _revision++;
                    }),
            onClose: _close,
            closeFocus: _closeFocus,
            isCurrent: current,
          )
        : null;
    return PopScope(
      canPop: !active,
      onPopInvokedWithResult: (didPop, _) {
        if (!didPop && _selection.active && TickerMode.of(context)) _close();
      },
      child: widget.sliver
          ? SliverMainAxisGroup(slivers: [
              if (bar != null) SliverToBoxAdapter(child: bar),
              content,
            ])
          : Column(
              mainAxisSize: widget.fill ? MainAxisSize.max : MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                if (bar != null) bar,
                if (widget.fill) Expanded(child: content) else content,
              ],
            ),
    );
  }
}
