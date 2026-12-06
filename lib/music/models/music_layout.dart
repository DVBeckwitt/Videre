import 'dart:convert';

import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';

import '../../l10n/generated/app_localizations.dart';
import '../../playlists/models/playlist_reference.dart';

enum MusicDestination {
  home(Icons.home_outlined),
  search(Icons.search),
  library(Icons.library_music_outlined);

  const MusicDestination(this.icon);
  final IconData icon;

  String label(AppLocalizations locals) => switch (this) {
        home => locals.home,
        search => locals.search,
        library => locals.musicLibrary,
      };
}

enum MusicShortcut {
  search,
  library,
  likedSongs,
  charts,
  discover,
  recommendations;

  String label(AppLocalizations locals) => switch (this) {
        search => locals.search,
        library => locals.musicLibrary,
        likedSongs => locals.musicLikedSongs,
        charts => locals.musicTopCharts,
        discover => locals.musicDiscover,
        recommendations => locals.localRecommendations,
      };
}

enum MusicLibraryCategory {
  playlists,
  songs,
  onDevice,
  channels,
  downloads,
  podcasts,
  cachedSongs;

  String label(AppLocalizations locals) => switch (this) {
        playlists => locals.musicPlaylists,
        songs => locals.musicSongs,
        onDevice => locals.onDevice,
        channels => locals.channels,
        downloads => locals.downloads,
        podcasts => locals.podcasts,
        cachedSongs => locals.musicCachedSongs,
      };

  bool isAvailable({
    required bool tv,
    required bool deviceFolders,
    bool playbackCache = false,
  }) =>
      (this != onDevice || deviceFolders) &&
      (this != downloads || !tv) &&
      (this != cachedSongs || playbackCache);
}

enum MusicGridSize {
  small(96),
  medium(140),
  large(180);

  const MusicGridSize(this.minimumWidth);
  final double minimumWidth;
}

enum MusicSongTitleLines { automatic, one, two }

enum MusicHomeSectionKind { listenNow, discover, playlist }

class MusicHomeSection {
  final MusicHomeSectionKind kind;
  final PlaylistReference? playlistRef;

  const MusicHomeSection.listenNow()
      : kind = MusicHomeSectionKind.listenNow,
        playlistRef = null;
  const MusicHomeSection.discover()
      : kind = MusicHomeSectionKind.discover,
        playlistRef = null;
  const MusicHomeSection.playlist(PlaylistReference ref)
      : kind = MusicHomeSectionKind.playlist,
        playlistRef = ref;

  Object toJson() => playlistRef?.toJson() ?? kind.name;

  static MusicHomeSection? _parse(Object? raw) {
    if (raw == 'listenNow') return const MusicHomeSection.listenNow();
    if (raw == 'discover') return const MusicHomeSection.discover();
    final playlist = PlaylistReference.tryParse(raw);
    return playlist == null ? null : MusicHomeSection.playlist(playlist);
  }

  @override
  bool operator ==(Object other) =>
      other is MusicHomeSection &&
      kind == other.kind &&
      playlistRef == other.playlistRef;

  @override
  int get hashCode => Object.hash(kind, playlistRef);
}

class MusicLayout {
  static const _maxEncodedLength = 5 * 1024 * 1024;
  static const _defaultHome = [
    MusicHomeSection.listenNow(),
    MusicHomeSection.discover(),
  ];
  final List<MusicHomeSection> homeSections;
  final List<PlaylistReference> homePins;
  final List<MusicDestination> destinations;
  final List<MusicShortcut> shortcuts;
  final List<MusicLibraryCategory> libraryCategories;
  final Set<MusicLibraryCategory> hiddenLibraryCategories;
  final MusicGridSize gridSize;
  final MusicSongTitleLines songTitleLines;
  final bool compactRows;
  final bool slimNavigation;
  final bool showHomeShortcuts;
  final bool showRecentActivity;

  MusicLayout({
    required List<MusicDestination> destinations,
    required List<MusicShortcut> shortcuts,
    List<MusicHomeSection> homeSections = _defaultHome,
    List<PlaylistReference> homePins = const [],
    List<MusicLibraryCategory> libraryCategories = MusicLibraryCategory.values,
    Set<MusicLibraryCategory> hiddenLibraryCategories = const {},
    this.gridSize = MusicGridSize.medium,
    this.songTitleLines = MusicSongTitleLines.automatic,
    this.compactRows = false,
    this.slimNavigation = false,
    this.showHomeShortcuts = true,
    this.showRecentActivity = true,
  })  : homeSections = List.unmodifiable(homeSections),
        homePins = List.unmodifiable(homePins),
        destinations = List.unmodifiable(destinations),
        shortcuts = List.unmodifiable(shortcuts),
        libraryCategories = List.unmodifiable(libraryCategories),
        hiddenLibraryCategories = Set.unmodifiable(hiddenLibraryCategories) {
    if (homeSections.toSet().length != homeSections.length ||
        homePins.toSet().length != homePins.length ||
        destinations.length != MusicDestination.values.length ||
        destinations.toSet().length != destinations.length ||
        shortcuts.toSet().length != shortcuts.length ||
        libraryCategories.length != MusicLibraryCategory.values.length ||
        libraryCategories.toSet().length != libraryCategories.length) {
      throw ArgumentError('Invalid Music layout');
    }
  }

  const MusicLayout.defaults()
      : homeSections = _defaultHome,
        homePins = const [],
        destinations = MusicDestination.values,
        shortcuts = MusicShortcut.values,
        libraryCategories = MusicLibraryCategory.values,
        hiddenLibraryCategories = const {},
        gridSize = MusicGridSize.medium,
        songTitleLines = MusicSongTitleLines.automatic,
        compactRows = false,
        slimNavigation = false,
        showHomeShortcuts = true,
        showRecentActivity = true;

  Iterable<MusicLibraryCategory> get visibleLibraryCategories =>
      libraryCategories
          .where((item) => !hiddenLibraryCategories.contains(item));

  MusicLayout copyWith({
    List<MusicHomeSection>? homeSections,
    List<PlaylistReference>? homePins,
    List<MusicDestination>? destinations,
    List<MusicShortcut>? shortcuts,
    List<MusicLibraryCategory>? libraryCategories,
    Set<MusicLibraryCategory>? hiddenLibraryCategories,
    MusicGridSize? gridSize,
    MusicSongTitleLines? songTitleLines,
    bool? compactRows,
    bool? slimNavigation,
    bool? showHomeShortcuts,
    bool? showRecentActivity,
  }) =>
      MusicLayout(
        homeSections: homeSections ?? this.homeSections,
        homePins: homePins ?? this.homePins,
        destinations: destinations ?? this.destinations,
        shortcuts: shortcuts ?? this.shortcuts,
        libraryCategories: libraryCategories ?? this.libraryCategories,
        hiddenLibraryCategories:
            hiddenLibraryCategories ?? this.hiddenLibraryCategories,
        gridSize: gridSize ?? this.gridSize,
        songTitleLines: songTitleLines ?? this.songTitleLines,
        compactRows: compactRows ?? this.compactRows,
        slimNavigation: slimNavigation ?? this.slimNavigation,
        showHomeShortcuts: showHomeShortcuts ?? this.showHomeShortcuts,
        showRecentActivity: showRecentActivity ?? this.showRecentActivity,
      );

  int titleLines(int fallback) => explicitTitleLines ?? fallback;

  int? get explicitTitleLines => switch (songTitleLines) {
        MusicSongTitleLines.automatic => null,
        MusicSongTitleLines.one => 1,
        MusicSongTitleLines.two => 2,
      };

  String encode() {
    final value = jsonEncode({
      'version': 4,
      'homeSections': homeSections.map((section) => section.toJson()).toList(),
      'homePins': homePins.map((ref) => ref.toJson()).toList(),
      'destinations': destinations.map((item) => item.name).toList(),
      'shortcuts': shortcuts.map((item) => item.name).toList(),
      'libraryCategories': libraryCategories.map((item) => item.name).toList(),
      'hiddenLibraryCategories': [
        for (final item in libraryCategories)
          if (hiddenLibraryCategories.contains(item)) item.name,
      ],
      'gridSize': gridSize.name,
      'songTitleLines': songTitleLines.name,
      'compactRows': compactRows,
      'slimNavigation': slimNavigation,
      'showHomeShortcuts': showHomeShortcuts,
      'showRecentActivity': showRecentActivity,
    });
    if (value.length > _maxEncodedLength) {
      throw StateError('Music Home layout is too large.');
    }
    return value;
  }

  static MusicLayout decode(String? raw) =>
      tryDecode(raw) ?? const MusicLayout.defaults();

  static MusicLayout? tryDecode(String? raw) {
    if (raw == null || raw.length > _maxEncodedLength) return null;
    try {
      final data = jsonDecode(raw);
      if (data is! Map<String, dynamic> ||
          (data['version'] != 4 && raw.length > 2048)) {
        return null;
      }
      final sections = switch ((data['version'], data.length)) {
        (1, 3) => (categories: false, appearance: false),
        (2, 5) => (categories: true, appearance: false),
        (2, 9) => (categories: false, appearance: true),
        (3, 11) => (categories: true, appearance: true),
        (4, 13) => (categories: true, appearance: true),
        _ => null,
      };
      if (sections == null) return null;
      final destinations =
          _items(data['destinations'], MusicDestination.values);
      final shortcuts = _items(data['shortcuts'], MusicShortcut.values);
      if (destinations == null ||
          destinations.length != MusicDestination.values.length ||
          shortcuts == null) {
        return null;
      }
      var layout =
          MusicLayout(destinations: destinations, shortcuts: shortcuts);
      if (data['version'] == 4) {
        final homeSections =
            _uniqueItems(data['homeSections'], MusicHomeSection._parse);
        final pins = _uniqueItems(data['homePins'], PlaylistReference.tryParse);
        if (homeSections == null || pins == null) return null;
        layout = layout.copyWith(homeSections: homeSections, homePins: pins);
      }
      if (sections.categories) {
        final categories =
            _items(data['libraryCategories'], MusicLibraryCategory.values);
        final hidden = _items(
            data['hiddenLibraryCategories'], MusicLibraryCategory.values);
        if (categories == null || hidden == null) return null;
        const cache = MusicLibraryCategory.cachedSongs;
        if (categories.length == MusicLibraryCategory.values.length - 1 &&
            !categories.contains(cache) &&
            !hidden.contains(cache)) {
          categories.add(cache);
        }
        if (categories.length != MusicLibraryCategory.values.length) {
          return null;
        }
        layout = layout.copyWith(
          libraryCategories: categories,
          hiddenLibraryCategories: hidden.toSet(),
        );
      }
      if (!sections.appearance) return layout;

      final gridSize = MusicGridSize.values.asNameMap()[data['gridSize']];
      final songTitleLines =
          MusicSongTitleLines.values.asNameMap()[data['songTitleLines']];
      final compactRows = data['compactRows'];
      final slimNavigation = data['slimNavigation'];
      final showHomeShortcuts = data['showHomeShortcuts'];
      final showRecentActivity = data['showRecentActivity'];
      if (gridSize == null ||
          songTitleLines == null ||
          compactRows is! bool ||
          slimNavigation is! bool ||
          showHomeShortcuts is! bool ||
          showRecentActivity is! bool) {
        return null;
      }
      return layout.copyWith(
        gridSize: gridSize,
        songTitleLines: songTitleLines,
        compactRows: compactRows,
        slimNavigation: slimNavigation,
        showHomeShortcuts: showHomeShortcuts,
        showRecentActivity: showRecentActivity,
      );
    } on FormatException {
      return null;
    }
  }

  static List<T>? _items<T extends Enum>(Object? raw, List<T> values) {
    if (raw is! List || raw.length > values.length) return null;
    final byName = values.asNameMap();
    return _uniqueItems(raw, (name) => byName[name]);
  }

  static List<T>? _uniqueItems<T>(Object? raw, T? Function(Object?) parse) {
    if (raw is! List) return null;
    final result = <T>{};
    for (final value in raw) {
      final item = parse(value);
      if (item == null || !result.add(item)) return null;
    }
    return result.toList();
  }

  /// Backups carry local and public playlists to the recipient profile.
  /// Account-owned references stay on the device with their owning account.
  MusicLayout forPortableProfile(String profileId) {
    PlaylistReference rebind(PlaylistReference ref) => PlaylistReference(
        kind: ref.kind,
        playlistId: ref.playlistId,
        profileId: profileId,
        displayTitle: ref.displayTitle);
    final sections = <MusicHomeSection>{};
    for (final section in homeSections) {
      final ref = section.playlistRef;
      if (ref == null) {
        sections.add(section);
      } else if (ref.kind != PlaylistSourceKind.account) {
        sections.add(MusicHomeSection.playlist(rebind(ref)));
      }
    }
    return copyWith(
      homeSections: sections.toList(),
      homePins: homePins
          .where((ref) => ref.kind != PlaylistSourceKind.account)
          .map(rebind)
          .toSet()
          .toList(),
    );
  }

  @override
  bool operator ==(Object other) =>
      other is MusicLayout &&
      listEquals(homeSections, other.homeSections) &&
      listEquals(homePins, other.homePins) &&
      listEquals(destinations, other.destinations) &&
      listEquals(shortcuts, other.shortcuts) &&
      listEquals(libraryCategories, other.libraryCategories) &&
      setEquals(hiddenLibraryCategories, other.hiddenLibraryCategories) &&
      gridSize == other.gridSize &&
      songTitleLines == other.songTitleLines &&
      compactRows == other.compactRows &&
      slimNavigation == other.slimNavigation &&
      showHomeShortcuts == other.showHomeShortcuts &&
      showRecentActivity == other.showRecentActivity;

  @override
  int get hashCode => Object.hash(
        Object.hashAll(homeSections),
        Object.hashAll(homePins),
        Object.hashAll(destinations),
        Object.hashAll(shortcuts),
        Object.hashAll(libraryCategories),
        Object.hashAllUnordered(hiddenLibraryCategories),
        gridSize,
        songTitleLines,
        compactRows,
        slimNavigation,
        showHomeShortcuts,
        showRecentActivity,
      );
}
