import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import '../../../downloads/views/components/download_folder.dart';
import '../../../l10n/generated/app_localizations.dart';
import '../../../utils.dart' show selectKeys;
import '../../../utils/views/tv/components/tv_overscan.dart';
import '../../models/music_settings_group.dart';
import '../components/music_provider_settings.dart';
import '../components/music_settings_instance_links.dart';
import '../tv/screens/sponsor_block_settings.dart';
import 'sponsor_block_settings.dart';

final _selectShortcuts = <ShortcutActivator, Intent>{
  for (final key in selectKeys) SingleActivator(key): const ActivateIntent(),
};

bool get showsMusicDownloadFolder =>
    !kIsWeb && defaultTargetPlatform == TargetPlatform.android;

void openMusicSettings(BuildContext context, {required bool television}) {
  Navigator.of(context).push<void>(MaterialPageRoute(
    builder: (_) => MusicSettingsScreen(television: television),
  ));
}

class MusicSettingsScreen extends StatefulWidget {
  const MusicSettingsScreen({
    super.key,
    required this.television,
    this.initialGroup,
    this.focusedSetting,
    this.settingFocusNode,
  });

  final bool television;
  final MusicSettingsGroup? initialGroup;
  final String? focusedSetting;
  final FocusNode? settingFocusNode;

  @override
  State<MusicSettingsScreen> createState() => _MusicSettingsScreenState();
}

class _MusicSettingsScreenState extends State<MusicSettingsScreen> {
  late MusicSettingsGroup? _group = widget.initialGroup;
  final _groupFocus = {
    for (final group in MusicSettingsGroup.values) group: FocusNode(),
  };
  final _detailFocus = FocusNode();
  bool _focusSearchTarget = true;

  bool get _canReturnToGroups => _group != null && widget.initialGroup == null;

  @override
  void dispose() {
    for (final node in _groupFocus.values) {
      node.dispose();
    }
    _detailFocus.dispose();
    super.dispose();
  }

  void _focusAfterBuild(FocusNode node) {
    WidgetsBinding.instance.addPostFrameCallback((_) {
      final target = node.context;
      if (!mounted ||
          target == null ||
          ModalRoute.of(context)?.isCurrent != true) {
        return;
      }
      Scrollable.ensureVisible(target,
          alignmentPolicy: ScrollPositionAlignmentPolicy.keepVisibleAtEnd);
      node.requestFocus();
    });
  }

  void _selectGroup(MusicSettingsGroup group) {
    setState(() {
      _group = group;
      _focusSearchTarget = false;
    });
    _focusAfterBuild(_detailFocus);
  }

  void _returnToGroups() {
    final previous = _group!;
    setState(() => _group = null);
    _focusAfterBuild(_groupFocus[previous]!);
  }

  Widget _groups(AppLocalizations locals, {required bool wide}) {
    return FocusTraversalGroup(
      child: ListView(
        key: const PageStorageKey('music-settings-groups'),
        primary: false,
        padding: const EdgeInsets.symmetric(vertical: 8),
        children: [
          for (final group in MusicSettingsGroup.values)
            ListTile(
              key: ValueKey('music-settings-group-${group.name}'),
              focusNode: _groupFocus[group],
              autofocus: widget.television &&
                  _group == null &&
                  group == MusicSettingsGroup.playbackAndSound,
              selected: wide && _group == group,
              leading: Icon(switch (group) {
                MusicSettingsGroup.playbackAndSound => Icons.graphic_eq,
                MusicSettingsGroup.queueAndControls => Icons.queue_music,
                MusicSettingsGroup.playerAppearance => Icons.palette_outlined,
                MusicSettingsGroup.libraryAndPrivacy =>
                  Icons.library_music_outlined,
                MusicSettingsGroup.downloadsAndStorage => Icons.folder_open,
              }),
              title: Text(group.title(locals)),
              trailing: const Icon(Icons.chevron_right),
              onTap: () => _selectGroup(group),
            ),
        ],
      ),
    );
  }

  Widget _detail(
    BuildContext context,
    MusicSettingsGroup group, {
    required bool wide,
  }) {
    final locals = AppLocalizations.of(context)!;
    final television = widget.television;
    final instanceLinks = MusicSettingsInstanceLinks.maybeOf(context);
    final openMusicInstance = instanceLinks?.openMusic;
    final openDownloadsInstance = instanceLinks?.openDownloads;
    final searching = _focusSearchTarget && widget.focusedSetting != null;
    final target = searching
        ? widget.focusedSetting
        : switch (group) {
            MusicSettingsGroup.playbackAndSound => openMusicInstance == null
                ? 'music-sponsorblock-settings'
                : 'music-instance-setting',
            MusicSettingsGroup.queueAndControls =>
              'music-song-tap-queue-setting',
            MusicSettingsGroup.playerAppearance =>
              'music-now-playing-style-setting',
            MusicSettingsGroup.libraryAndPrivacy =>
              'music-history-privacy-setting',
            MusicSettingsGroup.downloadsAndStorage =>
              'music-download-format-setting',
          };
    final node = searching ? widget.settingFocusNode : _detailFocus;

    Widget link(
      String id,
      String title,
      IconData icon,
      VoidCallback open, {
      String? description,
    }) =>
        ListTile(
          key: ValueKey(id),
          focusNode: target == id ? node : null,
          leading: Icon(icon),
          title: Text(title),
          subtitle: description == null ? null : Text(description),
          trailing: const Icon(Icons.chevron_right),
          onTap: open,
        );

    return FocusTraversalGroup(
      key: ValueKey(group),
      child: SingleChildScrollView(
        primary: false,
        padding: const EdgeInsets.symmetric(vertical: 8),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            if (wide)
              Padding(
                padding: const EdgeInsetsDirectional.fromSTEB(16, 8, 16, 12),
                child: Semantics(
                  header: true,
                  child: Text(group.title(locals),
                      style: Theme.of(context).textTheme.titleLarge),
                ),
              ),
            if (group == MusicSettingsGroup.playbackAndSound &&
                openMusicInstance != null)
              link('music-instance-setting', locals.musicSettingsInstance,
                  Icons.cloud_outlined, () {
                openMusicInstance(context, television: television);
              }),
            if (group == MusicSettingsGroup.playbackAndSound)
              link('music-sponsorblock-settings', 'SponsorBlock',
                  Icons.dangerous_outlined, () {
                Navigator.of(context).push<void>(MaterialPageRoute(
                  builder: (_) => television
                      ? const TvSponsorBlockSettingsScreen()
                      : const SponsorBlockSettingsScreen(),
                ));
              }, description: locals.sponsorBlockSharedCategories),
            MusicProviderSettings(
              group: group,
              television: television,
              focusedSetting: target,
              settingFocusNode: node,
            ),
            if (group == MusicSettingsGroup.downloadsAndStorage) ...[
              if (showsMusicDownloadFolder)
                link('music-download-folder-setting', locals.downloadFolder,
                    Icons.folder_outlined, () => showDownloadFolder(context),
                    description: locals.downloadFolderSummary),
              if (!television && openDownloadsInstance != null)
                link(
                    'music-downloads-instance-setting',
                    locals.musicSettingsDownloadsInstance,
                    Icons.cloud_outlined,
                    () =>
                        openDownloadsInstance(context, television: television)),
            ],
          ],
        ),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final locals = AppLocalizations.of(context)!;
    return PopScope<void>(
      canPop: !_canReturnToGroups,
      onPopInvokedWithResult: (didPop, _) {
        if (!didPop && _canReturnToGroups) _returnToGroups();
      },
      child: CallbackShortcuts(
        bindings: {
          const SingleActivator(LogicalKeyboardKey.escape): () =>
              Navigator.of(context).maybePop(),
        },
        child: Shortcuts(
          shortcuts: _selectShortcuts,
          child: LayoutBuilder(
            builder: (context, constraints) {
              final wide = constraints.maxWidth >=
                  720 + (widget.television ? 2 * TvOverscan.horizontal : 0);
              final group = _group;
              final detail =
                  group == null ? null : _detail(context, group, wide: wide);
              final body = SafeArea(
                child: wide
                    ? Row(
                        children: [
                          SizedBox(
                              width: 272, child: _groups(locals, wide: true)),
                          const VerticalDivider(width: 1),
                          Expanded(child: detail ?? const SizedBox.shrink()),
                        ],
                      )
                    : detail ?? _groups(locals, wide: false),
              );
              return Scaffold(
                appBar: AppBar(
                  leading: _canReturnToGroups
                      ? BackButton(onPressed: _returnToGroups)
                      : null,
                  title: Text(wide || group == null
                      ? locals.music
                      : group.title(locals)),
                ),
                body: widget.television ? TvOverscan(child: body) : body,
              );
            },
          ),
        ),
      ),
    );
  }
}
