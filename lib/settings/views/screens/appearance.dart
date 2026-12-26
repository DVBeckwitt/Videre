import 'package:auto_route/annotations.dart';
import 'package:flutter/material.dart';
import 'package:flutter_bloc/flutter_bloc.dart';
import 'package:clipious/l10n/generated/app_localizations.dart';
import 'package:clipious/settings/states/settings.dart';
import 'package:clipious/settings/views/components/settings_page.dart';
import 'package:settings_ui/settings_ui.dart';

import '../../../utils/views/components/select_list_dialog.dart';
import '../../../utils/motion.dart';
import '../../models/theme_palette.dart';

@RoutePage()
class AppearanceSettingsScreen extends StatelessWidget {
  const AppearanceSettingsScreen({super.key});

  void selectTheme(BuildContext context, SettingsState state) {
    var cubit = context.read<SettingsCubit>();
    var locals = AppLocalizations.of(context)!;
    showDialog(
        animationStyle: AppMotion.dialogStyle(context),
        context: context,
        useRootNavigator: false,
        useSafeArea: true,
        builder: (ctx) => SizedBox(
              height: 200,
              child: RadioGroup<ThemeMode>(
                groupValue: state.themeMode,
                onChanged: (mode) {
                  Navigator.of(ctx).pop();
                  cubit.setThemeMode(mode);
                },
                child: SimpleDialog(
                  title: Text(locals.themeBrightness),
                  children: [
                    for (final mode in ThemeMode.values)
                      RadioListTile<ThemeMode>(
                        title: Text(cubit.getThemeLabel(locals, mode)),
                        value: mode,
                      ),
                  ],
                ),
              ),
            ));
  }

  String getNavigationLabelText(
      BuildContext context, NavigationDestinationLabelBehavior behavior) {
    var locals = AppLocalizations.of(context)!;
    return switch (behavior) {
      NavigationDestinationLabelBehavior.alwaysHide =>
        locals.navigationBarLabelNeverShow,
      NavigationDestinationLabelBehavior.alwaysShow =>
        locals.navigationBarLabelAlwaysShowing,
      NavigationDestinationLabelBehavior.onlyShowSelected =>
        locals.navigationBarLabelShowOnSelect,
    };
  }

  customizeNavigationLabel(BuildContext context) {
    var locals = AppLocalizations.of(context)!;
    var settings = context.read<SettingsCubit>();
    var colors = Theme.of(context).colorScheme;
    var textTheme = Theme.of(context).textTheme;

    SelectList.show<NavigationDestinationLabelBehavior>(context,
        values: NavigationDestinationLabelBehavior.values,
        value: settings.state.navigationBarLabelBehavior,
        itemBuilder: (value, selected) => Text(
              getNavigationLabelText(context, value),
              style: textTheme.bodyLarge
                  ?.copyWith(color: selected ? colors.primary : null),
            ),
        onSelect: settings.setNavigationBarLabelBehavior,
        title: locals.navigationBarStyle);
  }

  void selectMotion(BuildContext context) {
    final locals = AppLocalizations.of(context)!;
    final settings = context.read<SettingsCubit>();
    SelectList.show<MotionPreference>(context,
        values: MotionPreference.values,
        value: settings.state.motionPreference,
        itemBuilder: (value, selected) => ListTile(
            selected: selected,
            title: Text(value.label(locals)),
            trailing: selected ? const Icon(Icons.check) : null),
        onSelect: settings.setMotionPreference,
        title: locals.animations);
  }

  void selectPalette(BuildContext context) {
    final locals = AppLocalizations.of(context)!;
    final settings = context.read<SettingsCubit>();
    SelectList.show<ThemePalette>(context,
        values: ThemePalette.values,
        value: settings.state.themePalette,
        itemBuilder: (value, selected) => ListTile(
            selected: selected,
            title: Text(value.label(locals)),
            subtitle: value == ThemePalette.dynamicColors
                ? Text(locals.useDynamicThemeDescription)
                : null,
            trailing: selected ? const Icon(Icons.check) : null),
        onSelect: settings.setThemePalette,
        title: locals.themePalette);
  }

  @override
  Widget build(BuildContext context) {
    var locals = AppLocalizations.of(context)!;
    return buildSettingsPage(context,
        title: locals.appearance,
        body: (context, cubit, state, theme) => SettingsList(
              lightTheme: theme,
              darkTheme: theme,
              sections: [
                SettingsSection(
                  tiles: [
                    SettingsTile(
                      leading: const Icon(Icons.palette),
                      title: Text(locals.themePalette),
                      value: Text(state.themePalette.label(locals)),
                      onPressed: selectPalette,
                    ),
                    SettingsTile(
                      leading: const Icon(Icons.brightness_4_outlined),
                      title: Text(locals.themeBrightness),
                      value: Text(cubit.getThemeLabel(locals, state.themeMode)),
                      onPressed: (ctx) => selectTheme(ctx, state),
                    ),
                    SettingsTile.switchTile(
                      leading: const Icon(Icons.contrast),
                      initialValue: state.blackBackground,
                      onToggle: cubit.toggleBlackBackground,
                      title: Text(locals.blackBackground),
                      description: Text(locals.blackBackgroundDescription),
                    ),
                    SettingsTile(
                      leading: const Icon(Icons.animation),
                      title: Text(locals.animations),
                      value: Text(
                          '${state.motionPreference.label(locals)}\n${locals.animationsDescription}'),
                      onPressed: selectMotion,
                    ),
                    SettingsTile(
                      leading: const Icon(Icons.label),
                      title: Text(locals.navigationBarStyle),
                      value: Text(getNavigationLabelText(
                          context, state.navigationBarLabelBehavior)),
                      onPressed: (ctx) => customizeNavigationLabel(ctx),
                    ),
                    SettingsTile.switchTile(
                      leading: const Icon(Icons.tv),
                      initialValue: state.forceTvUi,
                      onToggle: cubit.setForceTvUi,
                      title: Text(locals.forceTvUi),
                      description: Text(locals.forceTvUiExplanation),
                    ),
                  ],
                ),
              ],
            ));
  }
}
