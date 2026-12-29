import 'package:flutter/material.dart';
import 'package:flutter_bloc/flutter_bloc.dart';

import '../../../l10n/generated/app_localizations.dart';
import '../../../music/models/song_transition.dart';
import '../../../player/states/player.dart';
import '../../../search/views/components/voice_search_field.dart';
import '../../../utils.dart' show selectKeyShortcuts;
import '../../../utils/views/tv/components/tv_overscan.dart';
import '../../../utils/views/tv/components/tv_text_field.dart';
import '../../models/general_settings_search_entries.dart';
import '../../models/music_settings_search_entries.dart';
import '../../models/settings_search_entry.dart';
import '../../states/settings.dart';
import 'music_settings.dart';

void openSettingsSearch(BuildContext context, {required bool television}) {
  Navigator.of(context).push<void>(MaterialPageRoute(
    builder: (_) => SettingsSearchScreen(television: television),
  ));
}

class SettingsSearchScreen extends StatefulWidget {
  final bool television;

  const SettingsSearchScreen({super.key, required this.television});

  @override
  State<SettingsSearchScreen> createState() => _SettingsSearchScreenState();
}

class _SettingsSearchScreenState extends State<SettingsSearchScreen> {
  final _query = TextEditingController();
  final _inputFocus = FocusNode();

  @override
  void dispose() {
    _inputFocus.dispose();
    _query.dispose();
    super.dispose();
  }

  void _clear() {
    _query.clear();
    _inputFocus.requestFocus();
  }

  Future<void> _openResult(SettingsSearchEntry entry) {
    if (!widget.television) _inputFocus.unfocus();
    return Navigator.of(context).push<void>(MaterialPageRoute(
      builder: (_) => _SettingsSearchDestination(entry: entry),
    ));
  }

  @override
  Widget build(BuildContext context) {
    final locals = AppLocalizations.of(context)!;
    final television = widget.television;
    final (showTransitionDuration, showVolumeRise) =
        context.select((SettingsCubit cubit) => (
              cubit.state.songTransitionMode != SongTransitionMode.seamless,
              cubit.state.musicPauseAtZeroVolume,
            ));
    // Build the localized index on the first query. A change to the settings
    // or dependencies above creates a new index even while a query is open.
    final direction = Directionality.of(context);
    final replayGain = context.select((PlayerCubit? player) =>
        player?.musicSound.replayGainSupported ?? false);
    late final entries = [
      ...musicSettingsSearchEntries(
        locals,
        television: television,
        direction: direction,
        showTransitionDuration: showTransitionDuration,
        showVolumeRise: showVolumeRise,
        showReplayGain: replayGain,
        showDownloadFolder: showsMusicDownloadFolder,
      ),
      ...generalSettingsSearchEntries(locals, television: television),
    ];
    return ValueListenableBuilder<TextEditingValue>(
      valueListenable: _query,
      builder: (_, value, __) {
        final query = value.text.trim();
        return _buildSearch(locals, query,
            query.isEmpty ? const [] : searchSettings(query, entries));
      },
    );
  }

  Widget _buildSearch(AppLocalizations locals, String query,
      List<SettingsSearchEntry> results) {
    final television = widget.television;
    final clear = _query.text.isEmpty
        ? null
        : IconButton(
            tooltip: locals.settingsSearchClear,
            onPressed: _clear,
            icon: const Icon(Icons.clear),
          );
    final input = television
        ? Row(
            children: [
              Expanded(
                child: TvTextField(
                  key: const ValueKey('settings-search-input'),
                  autofocus: true,
                  focusNode: _inputFocus,
                  controller: _query,
                  textInputAction: TextInputAction.search,
                  leading: const Icon(Icons.search),
                  decoration:
                      InputDecoration(label: Text(locals.settingsSearch)),
                ),
              ),
              VoiceSearchInput(
                controller: _query,
                focusNode: _inputFocus,
                builder: (_, mic) => mic ?? const SizedBox.shrink(),
              ),
              if (clear != null) clear,
            ],
          )
        : Padding(
            padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 8),
            child: VoiceSearchField(
              fieldKey: const ValueKey('settings-search-input'),
              autofocus: true,
              focusNode: _inputFocus,
              controller: _query,
              textInputAction: TextInputAction.search,
              decoration: InputDecoration(
                labelText: locals.settingsSearch,
                prefixIcon: const Icon(Icons.search),
                suffixIcon: clear,
                border: const OutlineInputBorder(),
              ),
            ),
          );
    final content = SafeArea(
      child: Column(
        children: [
          input,
          if (query.isNotEmpty && results.isEmpty)
            Padding(
              padding: const EdgeInsets.all(24),
              child: Text(locals.settingsSearchNoResults),
            ),
          if (results.isNotEmpty)
            Expanded(
              child: ListView.builder(
                keyboardDismissBehavior:
                    ScrollViewKeyboardDismissBehavior.onDrag,
                itemCount: results.length,
                itemBuilder: (context, index) {
                  final entry = results[index];
                  return _SettingsSearchResult(
                    key: ValueKey('settings-search-result-${entry.id}'),
                    entry: entry,
                    open: () => _openResult(entry),
                  );
                },
              ),
            ),
        ],
      ),
    );
    return Scaffold(
      appBar: AppBar(title: Text(locals.settingsSearch)),
      body: television
          ? TvOverscan(
              child: Shortcuts(shortcuts: selectKeyShortcuts, child: content))
          : content,
    );
  }
}

class _SettingsSearchResult extends StatefulWidget {
  final SettingsSearchEntry entry;
  final Future<void> Function() open;

  const _SettingsSearchResult({
    super.key,
    required this.entry,
    required this.open,
  });

  @override
  State<_SettingsSearchResult> createState() => _SettingsSearchResultState();
}

class _SettingsSearchResultState extends State<_SettingsSearchResult> {
  final _focusNode = FocusNode();

  @override
  void dispose() {
    _focusNode.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => ListTile(
        focusNode: _focusNode,
        title: Text(widget.entry.title),
        subtitle: Text(widget.entry.category),
        onTap: () async {
          await widget.open();
          if (context.mounted && ModalRoute.of(context)?.isCurrent == true) {
            _focusNode.requestFocus();
          }
        },
      );
}

class _SettingsSearchDestination extends StatefulWidget {
  final SettingsSearchEntry entry;

  const _SettingsSearchDestination({required this.entry});

  @override
  State<_SettingsSearchDestination> createState() =>
      _SettingsSearchDestinationState();
}

class _SettingsSearchDestinationState
    extends State<_SettingsSearchDestination> {
  final _target = FocusNode();

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted || !ModalRoute.of(context)!.isCurrent) return;
      final targetContext = _target.context;
      if (targetContext == null) return;
      Scrollable.ensureVisible(targetContext, alignment: 0.35);
      _target.requestFocus();
    });
  }

  @override
  void dispose() {
    _target.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => Shortcuts(
        shortcuts: selectKeyShortcuts,
        child: widget.entry.destination(context, _target),
      );
}
