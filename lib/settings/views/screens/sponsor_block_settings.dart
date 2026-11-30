import 'package:auto_route/annotations.dart';
import 'package:flutter/material.dart';
import 'package:flutter_bloc/flutter_bloc.dart';
import 'package:clipious/l10n/generated/app_localizations.dart';
import 'package:clipious/settings/models/db/settings.dart';
import 'package:clipious/settings/states/settings.dart';
import 'package:clipious/videos/models/sponsor_segment_types.dart';
import 'package:settings_ui/settings_ui.dart';

import 'settings.dart';

@RoutePage()
class SponsorBlockSettingsScreen extends StatelessWidget {
  final FocusNode? _firstCategoryFocus;

  const SponsorBlockSettingsScreen({super.key}) : _firstCategoryFocus = null;

  const SponsorBlockSettingsScreen.focused(FocusNode focusNode, {super.key})
      : _firstCategoryFocus = focusNode;

  @override
  Widget build(BuildContext context) {
    var locals = AppLocalizations.of(context)!;
    ColorScheme colorScheme = Theme.of(context).colorScheme;
    SettingsThemeData theme = settingsTheme(colorScheme);

    return BlocBuilder<SettingsCubit, SettingsState>(
      builder: (context, state) {
        var cubit = context.read<SettingsCubit>();
        return Scaffold(
          appBar: AppBar(title: const Text('SponsorBlock')),
          backgroundColor: colorScheme.surface,
          body: SafeArea(
            bottom: false,
            child: SettingsList(
              lightTheme: theme,
              darkTheme: theme,
              sections: [
                SettingsSection(
                  title: Text(locals.sponsorBlockSharedCategories),
                  tiles: [
                    for (final type in SponsorSegmentType.values)
                      CustomSettingsTile(
                        child: SwitchListTile.adaptive(
                          key: ValueKey(type.settingsName()),
                          focusNode: type == SponsorSegmentType.values.first
                              ? _firstCategoryFocus
                              : null,
                          value: type.isEnabled(
                            state.settings[type.settingsName()]?.value,
                          ),
                          onChanged: (value) => cubit.saveSetting(
                            SettingsValue(
                              type.settingsName(),
                              value.toString(),
                            ),
                          ),
                          title: Text(
                            SponsorSegmentType.getLabel(type, locals),
                          ),
                          subtitle: Text(
                            SponsorSegmentType.getDescription(type, locals),
                          ),
                        ),
                      ),
                  ],
                ),
              ],
            ),
          ),
        );
      },
    );
  }
}
