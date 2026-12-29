import 'dart:convert';

import 'package:clipious/music/models/music_layout.dart';
import 'package:clipious/playlists/models/playlist_reference.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  const personal = PlaylistReference(
      kind: PlaylistSourceKind.local,
      playlistId: 'local:workout',
      profileId: 'active',
      displayTitle: 'Workout');
  const public = PlaylistReference(
      kind: PlaylistSourceKind.public,
      playlistId: 'PLtrip',
      profileId: 'active',
      displayTitle: 'Road trip');
  const homeDefaults = [
    MusicHomeSection.listenNow(),
    MusicHomeSection.discover(),
  ];

  test('Home sections and pins retain independent order and titles', () {
    final sections = [
      const MusicHomeSection.playlist(public),
      const MusicHomeSection.listenNow(),
    ];
    final pins = [personal, public];
    final saved = const MusicLayout.defaults()
        .copyWith(homeSections: sections, homePins: pins);
    sections.clear();
    pins.clear();
    final restored = MusicLayout.tryDecode(saved.encode());
    expect(restored, saved);
    expect(restored?.hashCode, saved.hashCode);
    expect(restored?.homeSections.first.playlistRef?.displayTitle, 'Road trip');
    expect(restored?.homePins.first.displayTitle, 'Workout');
    expect(restored?.homeSections, hasLength(2));
    expect(restored?.homePins, [personal, public]);
    final hidden = saved.copyWith(homeSections: []);
    expect(MusicLayout.decode(hidden.encode()).homeSections, isEmpty);
  });

  test('phone defaults prioritize songs and respect saved home layouts', () {
    const defaults = MusicLayout.defaults();
    const shortcut = MusicHomeSection.shortcuts();
    const songs = MusicHomeSection.forYou();
    const listen = MusicHomeSection.listenNow();
    const discover = MusicHomeSection.discover();
    expect(defaults.phoneHomeSections.take(5), const [
      listen,
      MusicHomeSection.familiar(),
      discover,
      MusicHomeSection.quickPicks(),
      songs,
    ]);
    expect(defaults.phoneHomeSections,
        unorderedEquals(defaults.orderedHomeSections));
    final reordered = defaults.reorderHomeSections([
      shortcut,
      ...defaults.phoneHomeSections.where((section) => section != shortcut)
    ]);
    expect(MusicLayout.decode(reordered.encode()).phoneHomeSections.first,
        shortcut);
    for (final sections in [
      [discover, listen],
      [listen],
      [discover],
      [const MusicHomeSection.playlist(public), listen],
    ]) {
      final saved = defaults.copyWith(homeSections: sections);
      expect(saved.phoneHomeSections, saved.orderedHomeSections);
    }
  });

  test('actual Home order migrates defaults and retains unavailable sections',
      () {
    const listen = MusicHomeSection.listenNow();
    const discover = MusicHomeSection.discover();
    const podcasts = MusicHomeSection.podcasts();
    const charts = MusicHomeSection.charts();
    const playlist = MusicHomeSection.playlist(public);
    final legacy = const MusicLayout.defaults();
    final defaults = [
      listen,
      const MusicHomeSection.pins(),
      const MusicHomeSection.shortcuts(),
      podcasts,
      const MusicHomeSection.familiar(),
      discover,
      const MusicHomeSection.quickPicks(),
      const MusicHomeSection.forYou(),
      const MusicHomeSection.genres(),
      const MusicHomeSection.releases(),
      charts,
    ];
    expect(MusicLayout.decode(legacy.encode()).orderedHomeSections, defaults);
    final order = [...defaults]..remove(charts);
    order.insert(0, charts);
    final reordered = legacy.reorderHomeSections(order);
    final restored = MusicLayout.decode(reordered.encode());
    expect(restored, reordered);
    expect(restored.orderedHomeSections, order);
    final hidden = restored.copyWith(homeSections: [discover]);
    expect(hidden.orderedHomeSections, [...order]..remove(listen));
    final movedOrder = [...hidden.orderedHomeSections]..remove(podcasts);
    movedOrder.insert(0, podcasts);
    final moved = hidden.reorderHomeSections(movedOrder);
    final expected = [...movedOrder]..insert(1, listen);
    expect(
        moved.copyWith(
            homeSections: [listen, discover, playlist]).orderedHomeSections,
        [...expected, playlist]);
  });

  test('v3 layout keeps its preferences and gains the two default sections',
      () {
    final old = const MusicLayout.defaults()
        .copyWith(shortcuts: [MusicShortcut.charts], showRecentActivity: false);
    final data = jsonDecode(old.encode()) as Map<String, dynamic>;
    data
      ..['version'] = 3
      ..remove('homeSections')
      ..remove('homePins');
    final restored = MusicLayout.tryDecode(jsonEncode(data));
    expect(restored, old);
    expect(restored?.homeSections, homeDefaults);
    expect(restored?.homePins, isEmpty);
  });

  test('a personal shortcut collection can exceed the legacy setting size', () {
    final pins = [
      for (var i = 0; i < 40; i++)
        PlaylistReference(
            kind: PlaylistSourceKind.local,
            playlistId: 'local:playlist-$i',
            profileId: 'person',
            displayTitle: 'Playlist number $i'),
    ];
    final layout = const MusicLayout.defaults().copyWith(homePins: pins);
    expect(layout.encode().length, greaterThan(2048));
    expect(MusicLayout.tryDecode(layout.encode())?.homePins, pins);
  });

  test('rejects duplicate Home sections and malformed playlist shortcuts', () {
    final data = jsonDecode(const MusicLayout.defaults().encode())
        as Map<String, dynamic>;
    final repeated = [...data['homeSections'] as List, 'listenNow'];
    for (final invalid in [
      {...data, 'homeSections': repeated},
      {
        ...data,
        'homeSections': ['unspecified']
      },
      {
        ...data,
        'homePins': ['not a playlist']
      },
      {
        ...data,
        'homePins': [personal.toJson(), personal.toJson()]
      },
    ]) {
      expect(MusicLayout.tryDecode(jsonEncode(invalid)), isNull);
    }
  });

  test('profiles without a saved layout use the default Music order', () {
    final layout = MusicLayout.decode(null);
    expect(layout.homeSections, homeDefaults);
    expect(layout.homePins, isEmpty);
    expect(layout.destinations, [
      MusicDestination.home,
      MusicDestination.search,
      MusicDestination.library,
    ]);
    expect(layout.shortcuts, [
      MusicShortcut.search,
      MusicShortcut.library,
      MusicShortcut.likedSongs,
      MusicShortcut.charts,
      MusicShortcut.discover,
      MusicShortcut.recommendations,
    ]);
    expect(layout.visibleLibraryCategories, [
      MusicLibraryCategory.playlists,
      MusicLibraryCategory.songs,
      MusicLibraryCategory.onDevice,
      MusicLibraryCategory.channels,
      MusicLibraryCategory.downloads,
      MusicLibraryCategory.podcasts,
      MusicLibraryCategory.cachedSongs,
    ]);
  });

  test('version 1 keeps customized navigation and gets default categories', () {
    final layout = MusicLayout.tryDecode(jsonEncode({
      'version': 1,
      'destinations': ['library', 'home', 'search'],
      'shortcuts': ['charts', 'library'],
    }));
    expect(layout?.destinations, [
      MusicDestination.library,
      MusicDestination.home,
      MusicDestination.search,
    ]);
    expect(layout?.shortcuts, [MusicShortcut.charts, MusicShortcut.library]);
    expect(layout?.visibleLibraryCategories, MusicLibraryCategory.values);
  });

  test('hidden categories keep their order and can all be hidden', () {
    final order = MusicLibraryCategory.values.reversed.toList();
    final layout = const MusicLayout.defaults().copyWith(
      libraryCategories: order,
      hiddenLibraryCategories: {
        MusicLibraryCategory.songs,
        MusicLibraryCategory.downloads,
      },
    );
    final restored = MusicLayout.decode(layout.encode());
    expect(restored, layout);
    expect(restored.hashCode, layout.hashCode);
    expect(restored.visibleLibraryCategories, [
      MusicLibraryCategory.cachedSongs,
      MusicLibraryCategory.podcasts,
      MusicLibraryCategory.channels,
      MusicLibraryCategory.onDevice,
      MusicLibraryCategory.playlists,
    ]);
    expect(
        restored.copyWith(hiddenLibraryCategories: {}).visibleLibraryCategories,
        order);
    final allHidden = restored.copyWith(hiddenLibraryCategories: order.toSet());
    expect(MusicLayout.tryDecode(allHidden.encode())?.visibleLibraryCategories,
        isEmpty);
  });

  test('saved section order is independent of shortcut order and visibility',
      () {
    final destinations = [
      MusicDestination.library,
      MusicDestination.home,
      MusicDestination.search,
    ];
    for (final shortcuts in [
      [MusicShortcut.charts, MusicShortcut.library],
      <MusicShortcut>[],
    ]) {
      final saved = MusicLayout(
          destinations: destinations,
          shortcuts: shortcuts,
          gridSize: MusicGridSize.small,
          songTitleLines: MusicSongTitleLines.two,
          compactRows: true,
          slimNavigation: true,
          showHomeShortcuts: false,
          showRecentActivity: false);
      final restored = MusicLayout.tryDecode(saved.encode());
      expect(restored, saved);
      expect(restored?.titleLines(1), 2);
    }
  });

  test('both version 2 layout formats migrate without dropping preferences',
      () {
    const navigation = {
      'version': 2,
      'destinations': ['library', 'search', 'home'],
      'shortcuts': ['charts'],
    };
    const cache = MusicLibraryCategory.cachedSongs;
    final categoryOrder = [
      ...MusicLibraryCategory.values.reversed.where((item) => item != cache),
    ];
    final categories = MusicLayout.tryDecode(jsonEncode({
      ...navigation,
      'libraryCategories': categoryOrder.map((item) => item.name).toList(),
      'hiddenLibraryCategories': ['downloads'],
    }));
    expect(categories?.libraryCategories, [...categoryOrder, cache]);
    expect(
        categories?.hiddenLibraryCategories, {MusicLibraryCategory.downloads});
    expect(categories?.gridSize, MusicGridSize.medium);

    final appearance = MusicLayout.tryDecode(jsonEncode({
      ...navigation,
      'gridSize': 'large',
      'songTitleLines': 'two',
      'compactRows': true,
      'slimNavigation': true,
      'showHomeShortcuts': false,
      'showRecentActivity': false,
    }));
    expect(appearance?.libraryCategories, MusicLibraryCategory.values);
    expect(appearance?.gridSize, MusicGridSize.large);
    expect(appearance?.showHomeShortcuts, isFalse);

    final combined = categories!.copyWith(
      gridSize: appearance!.gridSize,
      showHomeShortcuts: appearance.showHomeShortcuts,
    );
    expect(MusicLayout.tryDecode(combined.encode()), combined);
    final beforeCache = jsonDecode(combined.encode()) as Map<String, dynamic>;
    beforeCache['libraryCategories'] =
        categoryOrder.map((item) => item.name).toList();
    expect(MusicLayout.tryDecode(jsonEncode(beforeCache)), combined);
  });

  test('version one keeps customized order and gains presentation defaults',
      () {
    final layout = MusicLayout.tryDecode(jsonEncode({
      'version': 1,
      'destinations': ['library', 'home', 'search'],
      'shortcuts': ['charts'],
    }));
    expect(
        layout,
        const MusicLayout.defaults().copyWith(destinations: [
          MusicDestination.library,
          MusicDestination.home,
          MusicDestination.search,
        ], shortcuts: [
          MusicShortcut.charts,
        ]));
    expect(layout?.titleLines(1), 1);
  });

  test(
      'malformed imports are distinguishable from intentionally hidden shortcuts',
      () {
    final valid = jsonDecode(const MusicLayout.defaults().encode())
        as Map<String, dynamic>;
    for (final raw in [
      '{',
      jsonEncode({...valid, 'version': 20}),
      jsonEncode({...valid, 'gridSize': 'huge'}),
      jsonEncode({...valid, 'compactRows': 1}),
      jsonEncode({...valid, 'shortcuts': 'charts'}),
      jsonEncode({
        ...valid,
        'shortcuts': ['unknown']
      }),
      jsonEncode({
        ...valid,
        'shortcuts': ['library', 'library']
      }),
      jsonEncode({
        ...valid,
        'destinations': ['library', 'search']
      }),
      jsonEncode({
        ...valid,
        'destinations': ['search', 'search', 'library']
      }),
      jsonEncode({...valid, 'libraryCategories': []}),
      jsonEncode({
        ...valid,
        'libraryCategories': List.filled(6, 'songs'),
      }),
      jsonEncode({
        ...valid,
        'hiddenLibraryCategories': ['songs', 'songs'],
      }),
      jsonEncode({
        ...valid,
        'hiddenLibraryCategories': ['unknown'],
      }),
    ]) {
      expect(MusicLayout.tryDecode(raw), isNull);
      expect(MusicLayout.decode(raw).destinations,
          const MusicLayout.defaults().destinations);
    }
  });
}
