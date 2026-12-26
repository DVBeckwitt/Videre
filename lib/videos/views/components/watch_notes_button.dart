import 'package:flutter/material.dart';
import 'package:flutter_bloc/flutter_bloc.dart';

import '../../../app/states/app.dart';
import '../../../globals.dart';
import '../../../l10n/generated/app_localizations.dart';
import '../../../player/models/media_event.dart';
import '../../../player/states/player.dart';
import '../../../player/views/components/player_modal_back_handler.dart';
import '../../../utils.dart';
import '../../services/watch_notes.dart';

/// Opens locally stored notes for this video, even without Watch metadata.
class WatchNotesButton extends StatelessWidget {
  final String videoId;
  final bool labeled;
  final Future<void> Function(Duration)? onStartAt;
  final void Function(String title, Widget child, bool scrollable)? onOpenPanel;
  final VoidCallback? onClosePanel;

  const WatchNotesButton({
    super.key,
    required this.videoId,
    this.labeled = false,
    this.onStartAt,
    this.onOpenPanel,
    this.onClosePanel,
  });

  bool _canSeek(PlayerState state) {
    final video = state.currentlyPlaying;
    final download = state.offlineCurrentlyPlaying;
    return !state.isHidden &&
        !state.isClosing &&
        !state.isAudio &&
        (video?.videoId ?? download?.videoId) == videoId &&
        video?.liveNow != true &&
        (video?.lengthSeconds ?? download?.lengthSeconds ?? 0) > 0 &&
        state.mediaEvent.state != MediaState.error;
  }

  Future<void> _open(BuildContext context) async {
    final app = context.read<AppCubit>();
    final player = context.read<PlayerCubit>();
    final database = db;
    final profile = database.profileId;
    final revision = app.state.sessionRevision;

    bool isCurrent() =>
        !app.isClosed &&
        !player.isClosed &&
        identical(db, database) &&
        database.profileId == profile &&
        app.state.sessionRevision == revision &&
        !app.state.globalLoading &&
        !app.state.sessionRecoveryRequired;

    if (!isCurrent()) return;
    final notes = WatchNotes.forVideo(database, videoId);

    Future<void> goTo(Duration position) async {
      if (!isCurrent()) return;
      if (_canSeek(player.state) &&
          (onStartAt == null || player.canSeekCurrentMedia)) {
        player.seek(position);
        if (player.state.isMini) player.showBigPlayer();
      } else if (onStartAt case final start?) {
        await start(position);
      }
    }

    Widget buildNotes({
      required bool inline,
      required ValueChanged<Duration> onJump,
      VoidCallback? onClose,
    }) =>
        BlocBuilder<AppCubit, AppState>(
          bloc: app,
          builder: (context, _) => isCurrent()
              ? BlocSelector<PlayerCubit, PlayerState, bool>(
                  bloc: player,
                  selector: (state) => _canSeek(state) || onStartAt != null,
                  builder: (context, canSeek) => _WatchNotesEditor(
                    notes: notes,
                    isCurrent: isCurrent,
                    canSeek: canSeek,
                    inline: inline,
                    onJump: onJump,
                    onClose: onClose,
                    playhead: () {
                      final state = player.state;
                      return _canSeek(state) &&
                              state.mediaEvent.state != MediaState.loading &&
                              state.mediaEvent.state != MediaState.idle
                          ? state.position
                          : null;
                    },
                  ),
                )
              : const SizedBox.shrink(),
        );

    if (onOpenPanel case final present?) {
      present(
        AppLocalizations.of(context)!.watchNotes,
        buildNotes(
          inline: true,
          onJump: (position) async {
            onClosePanel?.call();
            await goTo(position);
          },
        ),
        false,
      );
      return;
    }

    final position = await showDialog<Duration>(
      context: context,
      builder: (context) => PlayerModalBackHandler(
        child: buildNotes(
          inline: false,
          onJump: (position) => Navigator.of(context).pop(position),
          onClose: () => Navigator.of(context).pop(),
        ),
      ),
    );
    if (position != null && context.mounted) {
      await goTo(position);
    }
  }

  @override
  Widget build(BuildContext context) {
    final label = AppLocalizations.of(context)!.watchNotes;
    final colors = Theme.of(context).colorScheme;
    const icon = Icon(Icons.sticky_note_2_outlined, size: 20);
    const key = ValueKey('watch-notes-open');
    return labeled
        ? FilledButton.tonalIcon(
            key: key,
            style: FilledButton.styleFrom(
              backgroundColor: colors.surfaceContainerHighest,
              foregroundColor: colors.onSurface,
              padding: const EdgeInsets.symmetric(horizontal: 14),
            ),
            onPressed: () => _open(context),
            icon: icon,
            label: Text(label),
          )
        : IconButton(
            key: key,
            onPressed: () => _open(context),
            icon: icon,
            tooltip: label,
          );
  }
}

class _WatchNotesEditor extends StatefulWidget {
  final WatchNotes notes;
  final bool Function() isCurrent;
  final bool canSeek;
  final bool inline;
  final ValueChanged<Duration> onJump;
  final VoidCallback? onClose;
  final Duration? Function() playhead;

  const _WatchNotesEditor({
    required this.notes,
    required this.isCurrent,
    required this.canSeek,
    required this.inline,
    required this.onJump,
    this.onClose,
    required this.playhead,
  });

  @override
  State<_WatchNotesEditor> createState() => _WatchNotesEditorState();
}

class _WatchNotesEditorState extends State<_WatchNotesEditor> {
  final _textFocus = FocusNode();
  WatchNote? _existing;
  String _text = '';
  Duration? _position;
  bool _editing = false;
  bool _includeTimestamp = false;
  bool _saving = false;
  bool _saveFailed = false;

  void _edit([WatchNote? note]) {
    setState(() {
      _existing = note;
      _text = note?.text ?? '';
      _position = note?.position ?? widget.playhead();
      _includeTimestamp =
          note == null ? _position != null : note.position != null;
      _editing = true;
      _saveFailed = false;
    });
    _textFocus.requestFocus();
  }

  @override
  void dispose() {
    _textFocus.dispose();
    super.dispose();
  }

  Future<void> _save() async {
    if (_saving || _text.trim().isEmpty || !widget.isCurrent()) return;
    setState(() {
      _saving = true;
      _saveFailed = false;
    });
    try {
      await widget.notes.save(
        existing: _existing,
        text: _text,
        position: _includeTimestamp ? _position : null,
      );
      if (!mounted) return;
      setState(() {
        _saving = false;
        _editing = false;
      });
    } catch (_) {
      if (!mounted) return;
      setState(() {
        _saving = false;
        _saveFailed = true;
      });
    }
  }

  List<Widget> _editorFields(AppLocalizations locals) => [
        TextFormField(
          key: const ValueKey('watch-note-text'),
          focusNode: _textFocus,
          initialValue: _text,
          enabled: !_saving,
          minLines: widget.inline ? 1 : 3,
          maxLines: widget.inline ? 5 : 6,
          decoration: InputDecoration(labelText: locals.watchNoteText),
          onChanged: (value) => setState(() => _text = value),
        ),
        if (_position case final position?)
          CheckboxListTile(
            contentPadding: EdgeInsets.zero,
            dense: widget.inline,
            value: _includeTimestamp,
            onChanged: _saving
                ? null
                : (value) => setState(() => _includeTimestamp = value!),
            title: Text(locals.watchNoteIncludeTimestamp),
            subtitle: Text(prettyDurationCustom(position)),
          ),
        if (_saveFailed) Text(locals.watchNoteSaveFailed),
      ];

  List<Widget> _editorActions(
          AppLocalizations locals, MaterialLocalizations material) =>
      [
        TextButton(
          onPressed: _saving ? null : () => setState(() => _editing = false),
          child: Text(material.cancelButtonLabel),
        ),
        FilledButton(
          onPressed: _saving || _text.trim().isEmpty ? null : _save,
          child: Text(locals.save),
        ),
      ];

  Widget _noteTile(AppLocalizations locals, WatchNote note) {
    final position = note.position;
    final canJump = position != null && widget.canSeek;
    return ListTile(
      contentPadding: EdgeInsets.zero,
      onTap: () {
        if (!widget.isCurrent()) return;
        if (canJump) {
          widget.onJump(position);
        } else {
          _edit(note);
        }
      },
      leading: canJump ? const Icon(Icons.play_arrow_rounded) : null,
      title: Text(note.text, maxLines: 3, overflow: TextOverflow.ellipsis),
      subtitle: position == null ? null : Text(prettyDurationCustom(position)),
      trailing: IconButton(
        tooltip: locals.watchNoteEdit,
        icon: const Icon(Icons.edit_outlined),
        onPressed: () => _edit(note),
      ),
    );
  }

  Widget _addButton(AppLocalizations locals) => FilledButton.icon(
        autofocus: !widget.inline,
        onPressed: _edit,
        icon: const Icon(Icons.add),
        label: Text(locals.watchNoteAdd),
      );

  Widget _inline(AppLocalizations locals, MaterialLocalizations material) {
    const padding = EdgeInsets.fromLTRB(16, 4, 16, 12);
    if (_editing) {
      return ListView(
        key: const ValueKey('watch-note-inline-editor'),
        primary: false,
        padding: padding,
        children: [
          ..._editorFields(locals),
          Align(
            alignment: AlignmentDirectional.centerEnd,
            child: OverflowBar(
              spacing: 8,
              children: _editorActions(locals, material),
            ),
          ),
        ],
      );
    }
    final notes = widget.notes.list();
    return ListView.builder(
      key: const ValueKey('watch-note-inline-list'),
      primary: false,
      padding: padding,
      itemCount: notes.isEmpty ? 2 : notes.length + 1,
      itemBuilder: (context, index) => switch (index) {
        0 => Align(
            alignment: AlignmentDirectional.centerStart,
            child: _addButton(locals),
          ),
        _ when notes.isEmpty => Text(locals.watchNotesEmpty),
        _ => _noteTile(locals, notes[index - 1]),
      },
    );
  }

  @override
  Widget build(BuildContext context) {
    final locals = AppLocalizations.of(context)!;
    final material = MaterialLocalizations.of(context);
    if (widget.inline) return _inline(locals, material);
    if (_editing) {
      return AlertDialog(
        scrollable: true,
        title: Text(
          _existing == null ? locals.watchNoteAdd : locals.watchNoteEdit,
        ),
        content: SizedBox(
          width: 440,
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.start,
            children: _editorFields(locals),
          ),
        ),
        actions: _editorActions(locals, material),
      );
    }
    final notes = widget.notes.list();
    return AlertDialog(
      title: Text(locals.watchNotes),
      content: SizedBox(
        width: 440,
        child: notes.isEmpty
            ? Text(locals.watchNotesEmpty)
            : SizedBox(
                height: 280,
                child: ListView.builder(
                  padding: EdgeInsets.zero,
                  itemCount: notes.length,
                  itemBuilder: (context, index) =>
                      _noteTile(locals, notes[index]),
                ),
              ),
      ),
      actions: [
        TextButton(
          onPressed: widget.onClose,
          child: Text(material.closeButtonLabel),
        ),
        _addButton(locals),
      ],
    );
  }
}
