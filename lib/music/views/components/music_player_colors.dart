import 'package:clipious/settings/models/theme_palette.dart';
import 'package:clipious/settings/states/settings.dart';
import 'package:clipious/utils.dart' show resolveThemeBrightness;
import 'package:flutter/material.dart';
import 'package:flutter_bloc/flutter_bloc.dart';

ColorScheme? musicPlayerColors(BuildContext context) {
  final palette =
      context.select((SettingsCubit cubit) => cubit.state.themePalette);
  switch (palette) {
    case ThemePalette.classicPurple:
      return ThemePalette.classicDark;
    case ThemePalette.gruvbox:
      final (mode, blackBackground) = context.select((SettingsCubit cubit) =>
          (cubit.state.themeMode, cubit.state.blackBackground));
      final brightness = resolveThemeBrightness(context, mode);
      final colors = palette.seededScheme(brightness);
      return brightness == Brightness.dark && blackBackground
          ? colors.copyWith(surface: Colors.black)
          : colors;
    case ThemePalette.neutral:
    case ThemePalette.dynamicColors:
      return null;
  }
}
