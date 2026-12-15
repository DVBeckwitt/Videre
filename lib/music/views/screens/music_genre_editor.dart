import 'package:flutter/foundation.dart' show listEquals, setEquals;
import 'package:flutter/material.dart';

import '../../../l10n/generated/app_localizations.dart';
import '../../models/music_genre_preferences.dart';
import '../components/music_button_order.dart';

class MusicGenreEditor extends StatefulWidget {
  final MusicGenrePreferences preferences;
  final String Function(String id) label;
  final Future<void> Function(MusicGenrePreferences) onSave;

  const MusicGenreEditor({
    super.key,
    required this.preferences,
    required this.label,
    required this.onSave,
  });

  static Future<void> open(
    BuildContext context, {
    required MusicGenrePreferences preferences,
    required String Function(String id) label,
    required Future<void> Function(MusicGenrePreferences) onSave,
  }) =>
      Navigator.of(context).push<void>(MaterialPageRoute(
        builder: (_) => MusicGenreEditor(
          preferences: preferences,
          label: label,
          onSave: onSave,
        ),
      ));

  @override
  State<MusicGenreEditor> createState() => _MusicGenreEditorState();
}

class _MusicGenreEditorState extends State<MusicGenreEditor> {
  late MusicGenrePreferences _draft = widget.preferences;
  bool _saving = false;
  bool _failed = false;

  Future<void> _save() async {
    if (_saving) return;
    setState(() {
      _saving = true;
      _failed = false;
    });
    try {
      await widget.onSave(_draft);
    } catch (_) {
      if (mounted) {
        setState(() {
          _saving = false;
          _failed = true;
        });
      }
      return;
    }
    if (mounted) Navigator.of(context).pop();
  }

  @override
  Widget build(BuildContext context) {
    final locals = AppLocalizations.of(context)!;
    final changed = !listEquals(_draft.order, widget.preferences.order) ||
        !setEquals(_draft.hidden, widget.preferences.hidden);
    return PopScope(
      canPop: !_saving,
      child: Scaffold(
        appBar: AppBar(
          title: Text(locals.musicManageGenres),
          leading: IconButton(
            tooltip: locals.cancel,
            onPressed: _saving ? null : () => Navigator.of(context).pop(),
            icon: const Icon(Icons.close),
          ),
          actions: [
            TextButton(
              key: const ValueKey('music-genres-save'),
              onPressed: changed && !_saving ? _save : null,
              child: Text(locals.save),
            ),
          ],
        ),
        body: SafeArea(
          child: Column(children: [
            if (_saving) const LinearProgressIndicator(),
            if (_failed)
              Semantics(
                liveRegion: true,
                child: Padding(
                  padding: const EdgeInsets.all(12),
                  child: Text(locals.communitySettingsFailed),
                ),
              ),
            Expanded(
              child: MusicButtonOrder<String>(
                keyPrefix: 'music-genre',
                scrollable: true,
                enabled: !_saving,
                items: _draft.order,
                itemKey: (id) => id,
                label: widget.label,
                isChecked: (id) => !_draft.hidden.contains(id),
                onToggle: (id, show) =>
                    setState(() => _draft = _draft.withVisibility(id, show)),
                onChanged: (ids) =>
                    setState(() => _draft = _draft.withOrder(ids)),
              ),
            ),
          ]),
        ),
      ),
    );
  }
}
