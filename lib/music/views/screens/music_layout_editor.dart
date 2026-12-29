import 'package:flutter/material.dart';
import 'package:flutter_bloc/flutter_bloc.dart';
import 'package:videre_proxy/videre_proxy.dart';

import '../../../app/states/app.dart';
import '../../../globals.dart';
import '../../../l10n/generated/app_localizations.dart';
import '../../../main.dart' show isTv;
import '../../../playlists/models/playlist_reference.dart';
import '../../../recommendations/recommendation_service.dart';
import '../../../recommendations/views/recommendation_interests_editor.dart';
import '../../../settings/states/settings.dart';
import '../../../utils.dart' show DeviceType, getDeviceType;
import '../../models/music_layout.dart';
import '../components/local_music_folder.dart';
import '../components/music_button_order.dart';
import '../components/music_home_playlist_actions.dart';
import '../components/music_home_playlists.dart';
import '../components/music_starter_artists.dart';

class MusicHomeEditButton extends StatelessWidget {
  const MusicHomeEditButton({super.key});

  @override
  Widget build(BuildContext context) => IconButton(
        key: const ValueKey('music-home-edit'),
        tooltip: AppLocalizations.of(context)!.musicHomeEdit,
        onPressed: () => MusicLayoutEditor.openHome(context),
        icon: const Icon(Icons.tune_rounded),
      );
}

class MusicLayoutEditor extends StatefulWidget {
  final bool includeSearchShortcut;
  final bool libraryCategoriesOnly;
  final bool homeOnly;

  const MusicLayoutEditor({
    super.key,
    this.includeSearchShortcut = false,
    this.libraryCategoriesOnly = false,
    this.homeOnly = false,
  });

  static Future<void> open(
    BuildContext context, {
    bool includeSearchShortcut = false,
    bool libraryCategoriesOnly = false,
  }) =>
      Navigator.of(context).push(MaterialPageRoute<void>(
          builder: (_) => MusicLayoutEditor(
                includeSearchShortcut: includeSearchShortcut,
                libraryCategoriesOnly: libraryCategoriesOnly,
              )));

  static Future<void> openHome(BuildContext context) =>
      Navigator.of(context).push(MaterialPageRoute<void>(
          builder: (_) => const MusicLayoutEditor(homeOnly: true)));

  @override
  State<MusicLayoutEditor> createState() => _MusicLayoutEditorState();
}

class _MusicLayoutEditorState extends State<MusicLayoutEditor> {
  late final String _profile;
  late final int _session;
  int _editRevision = 0;
  MusicLayout? _pending;

  @override
  void initState() {
    super.initState();
    _profile = db.profileId;
    _session = context.read<AppCubit>().state.sessionRevision;
  }

  bool _current(AppState state) =>
      db.profileId == _profile &&
      state.sessionRevision == _session &&
      !state.globalLoading &&
      !state.sessionRecoveryRequired;

  Future<void> _save(MusicLayout Function(MusicLayout) update) async {
    if (!_current(context.read<AppCubit>().state)) return;
    final settings = context.read<SettingsCubit>();
    final revision = ++_editRevision;
    // Writes run in order. Keep the latest edit interactive while the database
    // catches up, including when moving several buttons with a TV remote.
    setState(() => _pending = update(_pending ?? settings.state.musicLayout));
    try {
      await settings.updateMusicLayout(update);
    } on Object {
      if (mounted &&
          revision == _editRevision &&
          _current(context.read<AppCubit>().state)) {
        ScaffoldMessenger.of(context).showSnackBar(SnackBar(
            content:
                Text(AppLocalizations.of(context)!.phoneNavigationSaveError)));
      }
    } finally {
      if (mounted && revision == _editRevision) {
        setState(() => _pending = null);
      }
    }
  }

  bool _shortcutAvailable(MusicShortcut item) =>
      widget.includeSearchShortcut || item != MusicShortcut.search;

  bool _categoryAvailable(MusicLibraryCategory item) => item.isAvailable(
        tv: isTv,
        deviceFolders: supportsLocalMusicFolders,
        playbackCache: PlaybackCache.supported,
      );

  List<T> _reorderAvailable<T>(
      List<T> current, List<T> reordered, bool Function(T) available) {
    var index = 0;
    return [
      for (final item in current)
        if (available(item)) reordered[index++] else item,
    ];
  }

  Future<void> _addPlaylist({required bool asSection}) async {
    if (!_current(context.read<AppCubit>().state)) return;
    final selected = await pickMusicHomePlaylist(context, asSection: asSection);
    if (selected == null ||
        !mounted ||
        !_current(context.read<AppCubit>().state) ||
        !musicHomePlaylistChoices(db).contains(selected)) {
      return;
    }
    await _save((layout) {
      if (asSection) {
        final section = MusicHomeSection.playlist(selected);
        if (layout.homeSections.contains(section)) return layout;
        return layout.copyWith(homeSections: [...layout.homeSections, section]);
      }
      return addMusicHomePin(layout, selected);
    });
  }

  Widget _homeEditor(MusicLayout layout, bool enabled) {
    final locals = AppLocalizations.of(context)!;
    final heading = Theme.of(context).textTheme.titleMedium;
    final phone = getDeviceType() == DeviceType.phone;
    List<MusicHomeSection> sections(MusicLayout layout) =>
        phone ? layout.phoneHomeSections : layout.orderedHomeSections;
    const listenNow = MusicHomeSection.listenNow();
    const discover = MusicHomeSection.discover();
    final titles = {
      if (enabled)
        for (final playlist in musicHomePlaylistChoices(db))
          playlist: playlist.displayTitle ?? playlist.playlistId,
    };
    String title(PlaylistReference playlist) =>
        titles[playlist] ?? playlist.displayTitle ?? playlist.playlistId;
    return Scaffold(
      appBar: AppBar(title: Text(locals.musicHomeEdit)),
      body: SafeArea(
        child: !enabled
            ? const SizedBox.shrink()
            : MusicButtonOrder<MusicHomeSection>(
                header: Text(locals.musicHomeSections, style: heading),
                padding: const EdgeInsets.all(16),
                scrollable: true,
                keyPrefix: 'music-home-section',
                items: sections(layout),
                itemKey: (item) => item.playlistRef?.key ?? item.kind.name,
                label: (item) => switch (item.kind) {
                  MusicHomeSectionKind.listenNow => locals.musicHomeListenNow,
                  MusicHomeSectionKind.discover => locals.musicHomeDiscover,
                  MusicHomeSectionKind.playlist => title(item.playlistRef!),
                  MusicHomeSectionKind.podcasts => locals.podcasts,
                  MusicHomeSectionKind.charts => locals.musicTopCharts,
                  MusicHomeSectionKind.pins => locals.musicHomePinnedPlaylists,
                  MusicHomeSectionKind.shortcuts => locals.musicLayoutShortcuts,
                  MusicHomeSectionKind.familiar => locals.musicHomeFamiliar,
                  MusicHomeSectionKind.quickPicks => locals.musicQuickPicks,
                  MusicHomeSectionKind.forYou => locals.musicHomeForYou,
                  MusicHomeSectionKind.genres => locals.musicHomeGenres,
                  MusicHomeSectionKind.releases =>
                    locals.musicSavedArtistReleases,
                },
                enabled: enabled,
                canToggle: layout.homeSections.contains,
                onToggle: (item, _) => _save((layout) => layout.copyWith(
                    homeContentOrder: <MusicHomeSection>{
                      ...layout.homeContentOrder,
                      ...sections(layout),
                    }.toList(),
                    homeSections: [...layout.homeSections]..remove(item))),
                onChanged: (items) =>
                    _save((layout) => layout.reorderHomeSections(items)),
                footer: Column(
                  mainAxisSize: MainAxisSize.min,
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [
                    Align(
                      alignment: AlignmentDirectional.centerStart,
                      child: MenuAnchor(
                        menuChildren: [
                          for (final (section, label) in [
                            (listenNow, locals.musicHomeListenNow),
                            (discover, locals.musicHomeDiscover),
                          ])
                            if (!layout.homeSections.contains(section))
                              MenuItemButton(
                                onPressed: () => _save((layout) =>
                                    layout.homeSections.contains(section)
                                        ? layout
                                        : layout.copyWith(homeSections: [
                                            ...layout.homeSections,
                                            section
                                          ])),
                                child: Text(label),
                              ),
                          MenuItemButton(
                            onPressed: () => _addPlaylist(asSection: true),
                            child: Text(locals.musicHomePlaylistSection),
                          ),
                        ],
                        builder: (context, controller, child) =>
                            TextButton.icon(
                          key: const ValueKey('music-home-add-section'),
                          onPressed: controller.isOpen
                              ? controller.close
                              : controller.open,
                          icon: const Icon(Icons.add),
                          label: Text(locals.musicHomeAddSection),
                        ),
                      ),
                    ),
                    if (phone && layout.homeSections.contains(discover)) ...[
                      const Divider(),
                      ListTile(
                        key: const ValueKey('music-home-edit-interests'),
                        contentPadding: EdgeInsets.zero,
                        leading: const Icon(Icons.tune),
                        title: Text(locals.recommendationInterests),
                        onTap: () => showRecommendationInterestsEditor(context,
                            service:
                                RecommendationService.forProfile(db, _profile),
                            domain: RecommendationDomain.music),
                      ),
                      const MusicStarterArtistsSection.settings(),
                    ],
                    const Divider(),
                    Text(locals.musicHomePinnedPlaylists, style: heading),
                    MusicButtonOrder<PlaylistReference>(
                      keyPrefix: 'music-home-pin',
                      items: layout.homePins,
                      itemKey: (item) => item.key,
                      label: title,
                      enabled: enabled,
                      onToggle: (item, _) => _save((layout) => layout.copyWith(
                          homePins: [...layout.homePins]..remove(item))),
                      onChanged: (items) =>
                          _save((layout) => layout.copyWith(homePins: items)),
                    ),
                    Align(
                      alignment: AlignmentDirectional.centerStart,
                      child: TextButton.icon(
                        key: const ValueKey('music-home-add-shortcut'),
                        onPressed: () => _addPlaylist(asSection: false),
                        icon: const Icon(Icons.add),
                        label: Text(locals.musicHomeAddShortcut),
                      ),
                    ),
                  ],
                ),
              ),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final locals = AppLocalizations.of(context)!;
    final current = _current(context.watch<AppCubit>().state);
    final saved =
        context.select((SettingsCubit cubit) => cubit.state.musicLayout);
    final layout = _pending ?? saved;
    if (widget.homeOnly) return _homeEditor(layout, current);
    final onlyCategories = widget.libraryCategoriesOnly;
    final visible = layout.shortcuts.where(_shortcutAvailable).toList();
    final hidden = MusicShortcut.values
        .where((item) => _shortcutAvailable(item) && !visible.contains(item));
    final categories = layout.libraryCategories.where(_categoryAvailable);
    final heading = Theme.of(context).textTheme.titleMedium;

    void toggle(MusicShortcut item, bool show) {
      _save((value) {
        final shortcuts = List.of(value.shortcuts)..remove(item);
        if (show) shortcuts.add(item);
        return value.copyWith(shortcuts: shortcuts);
      });
    }

    return Scaffold(
      appBar: AppBar(
          title: Text(onlyCategories
              ? locals.musicLayoutLibraryCategories
              : locals.customizeMusicLayout)),
      body: SafeArea(
        child: ListView(padding: const EdgeInsets.all(16), children: [
          if (!onlyCategories) ...[
            Text(locals.musicLayoutHelp),
            ListTile(
              leading: const Icon(Icons.home_outlined),
              title: Text(locals.musicHomeEdit),
              trailing: const Icon(Icons.chevron_right),
              onTap: current ? () => MusicLayoutEditor.openHome(context) : null,
            ),
            const SizedBox(height: 16),
            Text(locals.musicLayoutDestinations, style: heading),
            MusicButtonOrder<MusicDestination>(
              keyPrefix: 'music-destination',
              items: layout.destinations,
              itemKey: (item) => item.name,
              label: (item) => item.label(locals),
              enabled: current,
              onChanged: (items) =>
                  _save((value) => value.copyWith(destinations: items)),
            ),
            const Divider(),
            Text(locals.musicLayoutShortcuts, style: heading),
            MusicButtonOrder<MusicShortcut>(
              keyPrefix: 'music-shortcut',
              items: visible,
              itemKey: (item) => item.name,
              label: (item) => item.label(locals),
              enabled: current,
              onToggle: toggle,
              onChanged: (items) {
                // Keep the TV-only Search shortcut in its slot on touch devices.
                final reordered = _reorderAvailable(
                    layout.shortcuts, items, _shortcutAvailable);
                _save((value) => value.copyWith(shortcuts: reordered));
              },
            ),
            if (hidden.isNotEmpty) ...[
              Text(locals.phoneNavigationHidden, style: heading),
              for (final item in hidden)
                SwitchListTile(
                  key: ValueKey('music-shortcut-${item.name}-toggle'),
                  title: Text(item.label(locals)),
                  value: false,
                  onChanged: current ? (show) => toggle(item, show) : null,
                ),
            ],
            const Divider(),
            Text(locals.musicLayoutLibraryCategories, style: heading),
          ],
          Text(locals.musicLayoutLibraryCategoriesHelp),
          MusicButtonOrder<MusicLibraryCategory>(
            keyPrefix: 'music-library-category',
            items: categories.toList(),
            itemKey: (item) => item.name,
            label: (item) => item.label(locals),
            enabled: current,
            isChecked: (item) => !layout.hiddenLibraryCategories.contains(item),
            onToggle: (item, show) => _save((value) {
              final hidden = Set.of(value.hiddenLibraryCategories);
              if (show) {
                hidden.remove(item);
              } else {
                hidden.add(item);
              }
              return value.copyWith(hiddenLibraryCategories: hidden);
            }),
            onChanged: (items) {
              final reordered = _reorderAvailable(
                  layout.libraryCategories, items, _categoryAvailable);
              _save((value) => value.copyWith(libraryCategories: reordered));
            },
          ),
          if (!onlyCategories) ...[
            const Divider(),
            Text(locals.musicLayoutPresentation, style: heading),
            ListTile(
              title: Text(locals.musicLayoutGridSize),
              subtitle: DropdownButton<MusicGridSize>(
                key: const ValueKey('music-layout-grid-size'),
                isExpanded: true,
                value: layout.gridSize,
                onChanged: current
                    ? (size) {
                        if (size == null) return;
                        _save((current) => current.copyWith(gridSize: size));
                      }
                    : null,
                items: [
                  for (final size in MusicGridSize.values)
                    DropdownMenuItem(
                      value: size,
                      child: Text(switch (size) {
                        MusicGridSize.small => locals.musicLayoutGridSmall,
                        MusicGridSize.medium => locals.musicLayoutGridMedium,
                        MusicGridSize.large => locals.musicLayoutGridLarge,
                      }),
                    ),
                ],
              ),
            ),
            ListTile(
              title: Text(locals.musicLayoutSongTitles),
              subtitle: DropdownButton<MusicSongTitleLines>(
                key: const ValueKey('music-layout-title-lines'),
                isExpanded: true,
                value: layout.songTitleLines,
                onChanged: current
                    ? (lines) {
                        if (lines == null) return;
                        _save((current) =>
                            current.copyWith(songTitleLines: lines));
                      }
                    : null,
                items: [
                  for (final lines in MusicSongTitleLines.values)
                    DropdownMenuItem(
                      value: lines,
                      child: Text(switch (lines) {
                        MusicSongTitleLines.automatic =>
                          locals.musicLayoutTitleAutomatic,
                        MusicSongTitleLines.one =>
                          locals.musicLayoutTitleOneLine,
                        MusicSongTitleLines.two =>
                          locals.musicLayoutTitleTwoLines,
                      }),
                    ),
                ],
              ),
            ),
            SwitchListTile(
              key: const ValueKey('music-layout-compact-rows'),
              title: Text(locals.musicLayoutCompactRows),
              value: layout.compactRows,
              onChanged: current
                  ? (value) =>
                      _save((current) => current.copyWith(compactRows: value))
                  : null,
            ),
            if (!widget.includeSearchShortcut)
              SwitchListTile(
                key: const ValueKey('music-layout-slim-navigation'),
                title: Text(locals.musicLayoutSlimNavigation),
                value: layout.slimNavigation,
                onChanged: current
                    ? (value) => _save(
                        (current) => current.copyWith(slimNavigation: value))
                    : null,
              ),
            SwitchListTile(
              key: const ValueKey('music-layout-show-home-shortcuts'),
              title: Text(locals.musicLayoutShowHomeShortcuts),
              value: layout.showHomeShortcuts,
              onChanged: current
                  ? (value) => _save(
                      (current) => current.copyWith(showHomeShortcuts: value))
                  : null,
            ),
            SwitchListTile(
              key: const ValueKey('music-layout-show-recent-activity'),
              title: Text(locals.musicLayoutShowRecentActivity),
              value: layout.showRecentActivity,
              onChanged: current
                  ? (value) => _save(
                      (current) => current.copyWith(showRecentActivity: value))
                  : null,
            ),
          ],
          Align(
            alignment: AlignmentDirectional.centerStart,
            child: TextButton(
              key: const ValueKey('music-layout-reset'),
              onPressed: !current
                  ? null
                  : () => _save((value) => onlyCategories
                      ? value.copyWith(
                          libraryCategories: MusicLibraryCategory.values,
                          hiddenLibraryCategories: const {},
                        )
                      : const MusicLayout.defaults()),
              child: Text(onlyCategories
                  ? locals.musicLayoutLibraryCategoriesReset
                  : locals.musicLayoutReset),
            ),
          ),
        ]),
      ),
    );
  }
}
