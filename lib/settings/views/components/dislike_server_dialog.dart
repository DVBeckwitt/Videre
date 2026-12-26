import 'package:flutter/material.dart';
import 'package:flutter_bloc/flutter_bloc.dart';

import '../../../l10n/generated/app_localizations.dart';
import '../../../utils.dart';
import '../../../utils/motion.dart';
import '../../../utils/views/tv/components/tv_button.dart';
import '../../states/settings.dart';

/// The service appends votes and its query to this base path.
String? _baseUrl(String? input) {
  final text = input?.trim() ?? '';
  if (text.isEmpty) return '';
  final uri = Uri.tryParse(text);
  if (uri == null ||
      !(uri.isScheme('http') || uri.isScheme('https')) ||
      uri.host.isEmpty ||
      uri.hasQuery ||
      uri.hasFragment ||
      text.contains(RegExp(r'\s'))) {
    return null;
  }
  return text.endsWith('/') ? text : '$text/';
}

Future<void> showDislikeServerDialog(BuildContext context,
    {bool television = false}) {
  final locals = AppLocalizations.of(context)!;
  final cubit = context.read<SettingsCubit>();
  final session = cubit.appCubit.state.sessionRevision;
  final key = GlobalKey<FormFieldState<String>>();
  final field = TextFormField(
    key: key,
    initialValue: cubit.state.returnYoutubeDislikeUrl,
    autofocus: television,
    textInputAction: TextInputAction.next,
    keyboardType: TextInputType.url,
    autocorrect: false,
    enableSuggestions: false,
    enableIMEPersonalizedLearning: false,
    decoration: const InputDecoration(errorMaxLines: 3),
    validator: (value) =>
        _baseUrl(value) == null ? locals.returnYoutubeUrlValidation : null,
  );

  void save(BuildContext dialog) {
    final form = key.currentState;
    if (form == null || !form.validate()) return;
    final url = _baseUrl(form.value)!;
    Navigator.pop(dialog);
    if (context.mounted &&
        !cubit.isClosed &&
        cubit.appCubit.state.sessionRevision == session) {
      cubit.setReturnYoutubeDislikeUrl(url);
    }
  }

  if (television) {
    return showTvDialog(
      title: 'URL',
      context: context,
      builder: (_) => [
        Padding(padding: const EdgeInsets.all(8), child: field),
      ],
      actions: [
        for (final cancel in [true, false])
          TvButton(
            onPressed: cancel ? (dialog) => Navigator.pop(dialog) : save,
            child: Padding(
              padding: const EdgeInsets.symmetric(vertical: 8, horizontal: 16),
              child: Text(cancel ? locals.cancel : locals.save),
            ),
          ),
      ],
    );
  }
  return showDialog<void>(
    animationStyle: AppMotion.dialogStyle(context),
    context: context,
    useRootNavigator: false,
    builder: (dialog) => AlertDialog(
      scrollable: true,
      title: const Text('URL'),
      content: SizedBox(
        width: 400,
        child: Column(mainAxisSize: MainAxisSize.min, children: [
          Text(locals.rydCustomInstanceDescription),
          field,
        ]),
      ),
      actions: [
        TextButton(
            onPressed: () => Navigator.pop(dialog), child: Text(locals.cancel)),
        TextButton(onPressed: () => save(dialog), child: Text(locals.add)),
      ],
    ),
  );
}
