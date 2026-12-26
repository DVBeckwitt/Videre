import 'package:clipious/app/states/app.dart';
import 'package:clipious/l10n/generated/app_localizations.dart';
import 'package:clipious/music/models/music_artist_identity.dart';
import 'package:clipious/music/models/music_library_entry.dart';
import 'package:clipious/player/views/components/player_modal_back_handler.dart';
import 'package:clipious/utils.dart' show selectKeyShortcuts;
import 'package:flutter/material.dart';
import 'package:flutter_bloc/flutter_bloc.dart';

enum MusicLabelField { artistAlias, songTitle }

Future<void> showMusicLabelEditor(
  BuildContext context, {
  required MusicLabelField field,
  required String original,
  required String? Function() readOverride,
  required bool useRootNavigator,
  required bool Function() isCurrent,
  required Future<bool> Function(String?) onSave,
}) {
  final app = context.read<AppCubit>();
  return showDialog<void>(
    context: context,
    useRootNavigator: useRootNavigator,
    builder: (_) => BlocListener<AppCubit, AppState>(
      bloc: app,
      listenWhen: (_, __) => !isCurrent(),
      listener: (context, _) {
        final route = ModalRoute.of(context);
        if (route != null && route.isActive) {
          route.navigator?.removeRoute(route);
        }
      },
      child: Shortcuts(
        shortcuts: selectKeyShortcuts,
        child: _LabelEditor(
          field: field,
          original: original,
          overrideLabel: readOverride(),
          onSave: onSave,
          handlePlayerBack: !useRootNavigator,
        ),
      ),
    ),
  );
}

class _LabelEditor extends StatefulWidget {
  final MusicLabelField field;
  final String original;
  final String? overrideLabel;
  final Future<bool> Function(String?) onSave;
  final bool handlePlayerBack;

  const _LabelEditor({
    required this.field,
    required this.original,
    required this.overrideLabel,
    required this.onSave,
    required this.handlePlayerBack,
  });

  @override
  State<_LabelEditor> createState() => _LabelEditorState();
}

class _LabelEditorState extends State<_LabelEditor> {
  bool get _artist => widget.field == MusicLabelField.artistAlias;
  late final _text =
      TextEditingController(text: widget.overrideLabel ?? widget.original);
  bool _saving = false;
  String? _error;

  @override
  void dispose() {
    _text.dispose();
    super.dispose();
  }

  void _dismiss() {
    if (!_saving) Navigator.of(context).pop();
  }

  void _submit() {
    if (_saving) return;
    final title = _artist
        ? normalizeMusicArtistAlias(_text.text)
        : normalizeSavedSongTitle(_text.text);
    if (title == null) {
      setState(() {
        final locals = AppLocalizations.of(context)!;
        _error = _artist
            ? locals.musicArtistAliasInvalid
            : locals.musicSavedSongTitleInvalid;
      });
      return;
    }
    _write(title);
  }

  Future<void> _write(String? title) async {
    if (_saving) return;
    final route = ModalRoute.of(context)!;
    setState(() {
      _saving = true;
      _error = null;
    });
    var applied = false;
    try {
      applied = await widget.onSave(title);
    } catch (_) {
      // Keep the current input available for retry when writing fails.
    }
    if (!mounted || !route.isActive) return;
    if (applied) {
      final navigator = Navigator.of(context);
      if (route.isCurrent) {
        navigator.pop();
      } else {
        navigator.removeRoute(route);
      }
      return;
    }
    setState(() {
      _saving = false;
      _error = AppLocalizations.of(context)!.musicLibraryActionError;
    });
  }

  @override
  Widget build(BuildContext context) {
    final locals = AppLocalizations.of(context)!;
    final dialog = AlertDialog(
      scrollable: true,
      title: Text(_artist
          ? locals.musicEditArtistAlias
          : locals.musicEditSavedSongTitle),
      content: TextField(
        key: _artist
            ? const ValueKey('music-artist-alias-input')
            : const ValueKey('music-saved-song-title-input'),
        controller: _text,
        enabled: !_saving,
        autofocus: true,
        textInputAction: TextInputAction.done,
        decoration: InputDecoration(
          labelText:
              _artist ? locals.musicArtistAlias : locals.musicSavedSongTitle,
          errorText: _error,
          errorMaxLines: 3,
        ),
        onChanged: (_) {
          if (_error != null) setState(() => _error = null);
        },
        onSubmitted: (_) => _submit(),
      ),
      actions: [
        if (widget.overrideLabel != null)
          TextButton(
            onPressed: _saving ? null : () => _write(null),
            child: Text(_artist
                ? locals.musicResetArtistAlias
                : locals.musicResetSavedSongTitle),
          ),
        TextButton(
          onPressed: _saving ? null : _dismiss,
          child: Text(locals.cancel),
        ),
        FilledButton(
          onPressed: _saving ? null : _submit,
          child: Text(locals.save),
        ),
      ],
    );
    return PopScope(
      canPop: !_saving,
      child: widget.handlePlayerBack
          ? PlayerModalBackHandler(priority: 5, onBack: _dismiss, child: dialog)
          : dialog,
    );
  }
}
