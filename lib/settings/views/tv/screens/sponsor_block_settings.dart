import 'package:auto_route/annotations.dart';
import 'package:flutter/material.dart';
import 'package:flutter_bloc/flutter_bloc.dart';
import 'package:clipious/l10n/generated/app_localizations.dart';
import 'package:clipious/settings/models/db/settings.dart';
import 'package:clipious/settings/states/settings.dart';
import 'package:clipious/settings/views/tv/screens/settings.dart';
import 'package:clipious/utils/views/tv/components/tv_overscan.dart';

import '../../../../videos/models/sponsor_segment_types.dart';

@RoutePage()
class TvSponsorBlockSettingsScreen extends StatelessWidget {
  final FocusNode? _firstCategoryFocus;

  const TvSponsorBlockSettingsScreen({super.key}) : _firstCategoryFocus = null;

  const TvSponsorBlockSettingsScreen.focused(FocusNode focusNode, {super.key})
      : _firstCategoryFocus = focusNode;

  @override
  Widget build(BuildContext context) {
    AppLocalizations locals = AppLocalizations.of(context)!;
    return Scaffold(
      body: BlocBuilder<SettingsCubit, SettingsState>(
        builder: (context, state) {
          var cubit = context.read<SettingsCubit>();
          return TvOverscan(
            child: ListView(
              children: [
                SettingsTitle(title: locals.sponsorBlockSharedCategories),
                ...SponsorSegmentType.values.map((t) {
                  bool value = t.isEnabled(
                    state.settings[t.settingsName()]?.value,
                  );
                  void save(bool enabled) => cubit.saveSetting(
                        SettingsValue(t.settingsName(), enabled.toString()),
                      );
                  return SettingsTile(
                    key: ValueKey(t.settingsName()),
                    autofocus: t == SponsorSegmentType.values.first,
                    focusNode: t == SponsorSegmentType.values.first
                        ? _firstCategoryFocus
                        : null,
                    trailing: ExcludeFocus(
                      child: Switch(value: value, onChanged: save),
                    ),
                    onSelected: (context) => save(!value),
                    title: SponsorSegmentType.getLabel(t, locals),
                    description: SponsorSegmentType.getDescription(t, locals),
                  );
                }),
              ],
            ),
          );
        },
      ),
    );
  }
}
