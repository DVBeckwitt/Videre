import 'package:clipious/utils/motion.dart';
import 'package:flutter/material.dart';
import 'package:flutter_bloc/flutter_bloc.dart';
import 'package:clipious/l10n/generated/app_localizations.dart';
import 'package:clipious/globals.dart';
import 'package:clipious/playlists/states/playlist_list.dart';

import '../../../utils.dart';

class AddPlayListButton extends StatelessWidget {
  const AddPlayListButton({super.key});

  void addPlaylistDialog(BuildContext context) {
    var cubit = context.read<PlaylistListCubit>();
    showDialog<String>(
        animationStyle: AppMotion.dialogStyle(context),
        useRootNavigator: false,
        context: context,
        builder: (BuildContext context) => Dialog(
              child: AddPlayListForm(refreshLibrary: cubit.refreshPlaylists),
            ));
  }

  @override
  Widget build(BuildContext context) {
    return FloatingActionButton(
      onPressed: () => addPlaylistDialog(context),
      child: const Icon(Icons.add),
    );
  }
}

class AddPlayListForm extends StatefulWidget {
  final Future<void> Function(String playlistId)? afterAdd;
  final bool Function()? isCurrent;

  /// A committed creation changes the library even if the form was dismissed.
  final Future<void> Function()? refreshLibrary;

  const AddPlayListForm(
      {super.key, this.afterAdd, this.isCurrent, this.refreshLibrary});

  @override
  State<AddPlayListForm> createState() => _AddPlayListFormState();
}

class _AddPlayListFormState extends State<AddPlayListForm> {
  final TextEditingController nameController = TextEditingController(text: '');
  String privacyValue = 'local';
  bool isLoggedIn = false;
  bool saving = false;

  @override
  void initState() {
    super.initState();
    service.isLoggedIn().then((value) {
      if (mounted) setState(() => isLoggedIn = value);
    }).catchError((_) {});
  }

  @override
  void dispose() {
    nameController.dispose();
    super.dispose();
  }

  bool _canSave(ModalRoute<dynamic> route) {
    // The form can be current in a nested Navigator underneath a root dialog.
    ModalRoute<dynamic>? enclosing = route;
    while (enclosing != null) {
      if (!enclosing.isCurrent) return false;
      enclosing = ModalRoute.of(enclosing.navigator!.context);
    }
    if (widget.isCurrent?.call() != false) return true;
    route.navigator!.pop();
    return false;
  }

  Future<void> addPlaylist() async {
    final route = ModalRoute.of(context)!;
    if (saving || nameController.text.trim().isEmpty || !_canSave(route)) {
      return;
    }
    setState(() => saving = true);
    var locals = AppLocalizations.of(context)!;
    final refreshLibrary = widget.refreshLibrary;
    try {
      final id =
          await service.createPlayList(nameController.value.text, privacyValue);

      if (mounted && _canSave(route)) {
        final afterAdd = widget.afterAdd;
        route.navigator!.pop();
        if (id != null) await afterAdd?.call(id);
      } else if (mounted && route.isActive) {
        // A newer route covers the completed form. Retire only the form.
        route.navigator?.removeRoute(route);
      }
      if (id != null) await refreshLibrary?.call();
    } catch (err) {
      if (mounted && _canSave(route)) {
        showAlertDialog(context, locals.error, [Text(err.toString())]);
      }
    } finally {
      if (mounted) setState(() => saving = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    var locals = AppLocalizations.of(context)!;
    return SizedBox(
      width: 400,
      child: Padding(
        padding: const EdgeInsets.all(8.0),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          mainAxisAlignment: MainAxisAlignment.center,
          children: <Widget>[
            Text(locals.addPlayList),
            TextField(
              decoration: InputDecoration(hintText: locals.playListName),
              controller: nameController,
              autocorrect: false,
              enableSuggestions: false,
              enableIMEPersonalizedLearning: false,
            ),
            Padding(
              padding: const EdgeInsets.all(8.0),
              child: Row(
                children: [
                  Padding(
                    padding: const EdgeInsets.all(8.0),
                    child: Text('${locals.playlistVisibility}:'),
                  ),
                  Expanded(
                      child: DropdownButton(
                    isExpanded: true,
                    value: privacyValue,
                    items: [
                      DropdownMenuItem(
                          value: 'local', child: Text(locals.onDevice)),
                      if (isLoggedIn) ...[
                        DropdownMenuItem(
                            value: 'public',
                            child: Text(locals.publicPlaylist)),
                        DropdownMenuItem(
                            value: 'unlisted',
                            child: Text(locals.unlistedPlaylist)),
                        DropdownMenuItem(
                            value: 'private',
                            child: Text(locals.privatePlaylist)),
                      ],
                    ],
                    onChanged: (value) {
                      setState(() {
                        privacyValue = value ?? '';
                      });
                    },
                  )),
                ],
              ),
            ),
            Row(
              mainAxisAlignment: MainAxisAlignment.end,
              children: [
                TextButton(
                  onPressed: () {
                    Navigator.pop(context);
                  },
                  child: Text(locals.cancel),
                ),
                TextButton(
                  onPressed: saving ? null : addPlaylist,
                  child: Text(locals.add),
                ),
              ],
            ),
          ],
        ),
      ),
    );
  }
}
