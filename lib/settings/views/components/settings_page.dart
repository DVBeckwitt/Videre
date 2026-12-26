import 'package:flutter/material.dart';
import 'package:flutter_bloc/flutter_bloc.dart';
import 'package:settings_ui/settings_ui.dart';

import '../../states/settings.dart';
import '../screens/settings.dart' show settingsTheme;

Widget buildSettingsPage(
  BuildContext context, {
  required String title,
  required Widget Function(
          BuildContext, SettingsCubit, SettingsState, SettingsThemeData)
      body,
}) {
  final theme = settingsTheme(Theme.of(context).colorScheme);
  return Scaffold(
    appBar: AppBar(title: Text(title)),
    body: SafeArea(
        child: BlocBuilder<SettingsCubit, SettingsState>(
      builder: (context, state) =>
          body(context, context.read<SettingsCubit>(), state, theme),
    )),
  );
}
