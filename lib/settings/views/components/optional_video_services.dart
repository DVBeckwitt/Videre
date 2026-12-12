import 'package:clipious/l10n/generated/app_localizations.dart';
import 'package:clipious/settings/states/settings.dart';
import 'package:flutter/material.dart';
import 'package:flutter_bloc/flutter_bloc.dart';

Future<void> showOptionalVideoServices(BuildContext context) {
  final settings = context.read<SettingsCubit>();
  final locals = AppLocalizations.of(context)!;
  return showDialog<void>(
    context: context,
    builder: (context) => AlertDialog(
      title: Text(locals.optionalVideoServices),
      scrollable: true,
      content: BlocBuilder<SettingsCubit, SettingsState>(
        bloc: settings,
        builder: (context, state) => Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            SwitchListTile.adaptive(
              key: const ValueKey('welcome-sponsor-block'),
              contentPadding: EdgeInsets.zero,
              title: const Text('SponsorBlock'),
              subtitle: Text(locals.sponsorBlockDataDisclosure),
              value: state.useSponsorBlock,
              onChanged: settings.setUseSponsorBlock,
            ),
            SwitchListTile.adaptive(
              key: const ValueKey('welcome-return-youtube-dislike'),
              contentPadding: EdgeInsets.zero,
              title: const Text('Return YouTube Dislike'),
              subtitle: Text(locals.returnYoutubeDislikeDataDisclosure),
              value: state.useReturnYoutubeDislike,
              onChanged: settings.setUseReturnYoutubeDislike,
            ),
          ],
        ),
      ),
      actions: [
        TextButton(
          onPressed: () => Navigator.of(context).pop(),
          child: Text(locals.ok),
        ),
      ],
    ),
  );
}
