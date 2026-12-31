import 'package:auto_route/auto_route.dart';
import 'package:flutter/material.dart';

import '../home/models/db/home_layout.dart';
import '../l10n/generated/app_localizations.dart';
import '../router.dart';
import '../settings/states/settings.dart';
import '../utils/views/components/app_icon.dart';

List<HomeDataSource> desktopSections(SettingsState settings) {
  final sections = settings.appLayout.where((source) =>
      source.route != null &&
      (source != HomeDataSource.searchHistory || settings.useSearchHistory));
  return sections.isEmpty ? [HomeDataSource.home] : sections.toList();
}

class DesktopSidebar extends StatelessWidget {
  const DesktopSidebar({
    super.key,
    required this.sections,
    required this.current,
    required this.compact,
    required this.onSelect,
    required this.onSearch,
    required this.onProfiles,
    required this.onShortcuts,
    this.onToggle,
  });

  final List<HomeDataSource> sections;
  final String current;
  final bool compact;
  final ValueChanged<PageRouteInfo> onSelect;
  final VoidCallback onSearch;
  final VoidCallback onProfiles;
  final VoidCallback onShortcuts;
  final VoidCallback? onToggle;

  @override
  Widget build(BuildContext context) {
    final strings = AppLocalizations.of(context)!;
    final colors = Theme.of(context).colorScheme;
    final text = Theme.of(context).textTheme;
    final browse = sections.where((s) =>
        s == HomeDataSource.home ||
        s == HomeDataSource.trending ||
        s == HomeDataSource.popular);
    Widget entry(String name, IconData icon, String label, VoidCallback action,
        {bool selected = false, String? shortcut}) {
      final search = name == 'search';
      final color =
          selected ? colors.onPrimaryContainer : colors.onSurfaceVariant;
      return Padding(
        padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 2),
        child: Tooltip(
          message: shortcut == null ? label : '$label  $shortcut',
          child: Semantics(
            button: true,
            selected: selected,
            label: label,
            excludeSemantics: true,
            onTap: action,
            child: Material(
              color: selected
                  ? colors.primaryContainer
                  : search
                      ? colors.surfaceContainerHigh
                      : Colors.transparent,
              borderRadius: BorderRadius.circular(10),
              child: InkWell(
                key: ValueKey('desktop-$name'),
                onTap: action,
                borderRadius: BorderRadius.circular(10),
                child: SizedBox(
                  height: 42,
                  child: Row(
                    mainAxisAlignment: compact
                        ? MainAxisAlignment.center
                        : MainAxisAlignment.start,
                    children: [
                      if (!compact) const SizedBox(width: 14),
                      Icon(icon, size: 21, color: color),
                      if (!compact) ...[
                        const SizedBox(width: 12),
                        Expanded(
                            child: Text(label,
                                maxLines: 1,
                                overflow: TextOverflow.ellipsis,
                                style: text.labelLarge?.copyWith(
                                    color: color,
                                    fontWeight: selected
                                        ? FontWeight.w700
                                        : FontWeight.w500))),
                        if (search &&
                            shortcut != null &&
                            MediaQuery.textScalerOf(context).scale(14) <= 17)
                          DecoratedBox(
                            decoration: BoxDecoration(
                              color: colors.surfaceContainerLow,
                              border: Border.all(color: colors.outlineVariant),
                              borderRadius: BorderRadius.circular(5),
                            ),
                            child: Padding(
                              padding: const EdgeInsets.symmetric(
                                  horizontal: 6, vertical: 3),
                              child: Text(shortcut,
                                  style: text.labelSmall?.copyWith(
                                      color: colors.onSurfaceVariant)),
                            ),
                          ),
                        const SizedBox(width: 12),
                      ],
                    ],
                  ),
                ),
              ),
            ),
          ),
        ),
      );
    }

    Widget section(HomeDataSource source) => entry(
        source.name,
        source.getIcon(),
        source.getLabel(strings),
        () => onSelect(source.route!),
        selected: current == source.route!.routeName);
    Widget heading(String title) => compact
        ? const Divider(indent: 16, endIndent: 16, height: 22)
        : Padding(
            padding: const EdgeInsetsDirectional.fromSTEB(24, 18, 12, 6),
            child: Text(title,
                style: text.labelMedium?.copyWith(
                    fontWeight: FontWeight.w600,
                    color: colors.onSurfaceVariant)));

    return Material(
      color: colors.surfaceContainerLow,
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          SizedBox(
            height: 66,
            child: Row(
              mainAxisAlignment: MainAxisAlignment.center,
              children: [
                if (!compact || onToggle == null) const AppIcon(width: 52),
                if (!compact)
                  Expanded(
                      child: Text('Videre',
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: text.titleLarge?.copyWith(
                              fontWeight: FontWeight.w700,
                              letterSpacing: -0.6))),
                if (onToggle != null)
                  IconButton(
                    tooltip: compact
                        ? strings.desktopExpandSidebar
                        : strings.desktopCollapseSidebar,
                    icon: Icon(compact ? Icons.menu : Icons.menu_open),
                    onPressed: onToggle,
                  ),
                if (!compact) const SizedBox(width: 8),
              ],
            ),
          ),
          entry('search', Icons.search, strings.search, onSearch,
              selected: current == SearchRoute.name, shortcut: 'Ctrl+L'),
          Expanded(
            child: ListView(
              primary: false,
              padding: const EdgeInsets.only(bottom: 12),
              children: [
                heading(strings.desktopBrowse),
                for (final source in browse) section(source),
                entry('music', Icons.library_music_outlined, strings.music,
                    () => onSelect(const MainMusicRoute()),
                    selected: current == MainMusicRoute.name),
                heading(strings.desktopLibrary),
                for (final source in sections.where((s) => !browse.contains(s)))
                  section(source),
                if (!sections.contains(HomeDataSource.playlist))
                  entry('playlists', Icons.playlist_play, strings.playlists,
                      () => onSelect(const PlaylistLibraryRoute()),
                      selected: current == PlaylistLibraryRoute.name),
                if (!sections.contains(HomeDataSource.downloads))
                  entry('downloads', Icons.download_outlined, strings.downloads,
                      () => onSelect(const DownloadManagerRoute()),
                      selected: current == DownloadManagerRoute.name),
              ],
            ),
          ),
          const Divider(height: 1, indent: 16, endIndent: 16),
          entry('profiles', Icons.account_circle_outlined, strings.profiles,
              onProfiles),
          entry('settings', Icons.settings_outlined, strings.settings,
              () => onSelect(const SettingsRoute()),
              selected: current == SettingsRoute.name),
          entry('shortcuts', Icons.keyboard_outlined, strings.desktopShortcuts,
              onShortcuts,
              shortcut: 'Ctrl+/'),
          const SizedBox(height: 8),
        ],
      ),
    );
  }
}
