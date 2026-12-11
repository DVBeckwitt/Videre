import 'package:clipious/l10n/generated/app_localizations.dart';
import 'package:flutter/material.dart';

enum ThemePalette {
  neutral,
  classicPurple,
  dynamicColors,
  gruvbox;

  String label(AppLocalizations locals) => switch (this) {
        neutral => locals.neutralPalette,
        classicPurple => locals.classicPurplePalette,
        dynamicColors => locals.useDynamicTheme,
        gruvbox => locals.gruvboxPalette,
      };

  ColorScheme seededScheme(Brightness brightness) => switch (this) {
        classicPurple => ColorScheme.fromSeed(
            seedColor: const Color(0xff4f0096),
            brightness: brightness,
          ),
        neutral || dynamicColors => ColorScheme.fromSeed(
            seedColor: const Color(0xff757575),
            brightness: brightness,
            dynamicSchemeVariant: DynamicSchemeVariant.monochrome,
          ),
        gruvbox =>
          brightness == Brightness.light ? _gruvboxLight : _gruvboxDark,
      };

  static final classicDark = classicPurple.seededScheme(Brightness.dark);
}

// The Gruvbox base colors come from morhetz/gruvbox. Accents are adjusted for
// contrast across Material surfaces and controls.
const _gruvboxCream = Color(0xfffbf1c7);
const _gruvboxInk = Color(0xff282828);
const _gruvboxLightAccent = Color(0xff8e3100);
const _gruvboxDarkAccent = Color(0xffffa756);

const _gruvboxLight = ColorScheme(
  brightness: Brightness.light,
  surface: _gruvboxCream,
  surfaceDim: Color(0xffebdbb2),
  surfaceBright: Color(0xfff9f5d7),
  surfaceContainerLowest: Color(0xfff9f5d7),
  surfaceContainerLow: Color(0xfff6ebbf),
  surfaceContainer: Color(0xfff2e5bc),
  surfaceContainerHigh: Color(0xffebdbb2),
  surfaceContainerHighest: Color(0xffd5c4a1),
  onSurface: _gruvboxInk,
  onSurfaceVariant: Color(0xff433d38),
  outline: Color(0xff75675c),
  outlineVariant: Color(0xffa89984),
  primary: _gruvboxLightAccent,
  onPrimary: _gruvboxCream,
  primaryContainer: Color(0xfff2c38e),
  onPrimaryContainer: Color(0xff512409),
  secondary: Color(0xff4e5000),
  onSecondary: _gruvboxCream,
  secondaryContainer: Color(0xffd7d39c),
  onSecondaryContainer: Color(0xff353600),
  tertiary: Color(0xff30574c),
  onTertiary: _gruvboxCream,
  tertiaryContainer: Color(0xffc0d5b1),
  onTertiaryContainer: Color(0xff193e31),
  error: Color(0xff9d0006),
  onError: _gruvboxCream,
  errorContainer: Color(0xffffd9c9),
  onErrorContainer: Color(0xff6f0e05),
  inversePrimary: _gruvboxDarkAccent,
);

const _gruvboxDark = ColorScheme(
  brightness: Brightness.dark,
  surface: _gruvboxInk,
  surfaceDim: Color(0xff1d2021),
  surfaceBright: Color(0xff504945),
  surfaceContainerLowest: Color(0xff1d2021),
  surfaceContainerLow: Color(0xff32302f),
  surfaceContainer: Color(0xff3c3836),
  surfaceContainerHigh: Color(0xff4a4036),
  surfaceContainerHighest: Color(0xff504945),
  onSurface: _gruvboxCream,
  onSurfaceVariant: Color(0xfff2e5bc),
  outline: Color(0xffa89984),
  outlineVariant: Color(0xff665c54),
  primary: _gruvboxDarkAccent,
  onPrimary: _gruvboxInk,
  primaryContainer: Color(0xff91420e),
  onPrimaryContainer: _gruvboxCream,
  secondary: Color(0xffc6ca3b),
  onSecondary: _gruvboxInk,
  secondaryContainer: Color(0xff343b24),
  onSecondaryContainer: Color(0xffebdbb2),
  tertiary: Color(0xff9ac989),
  onTertiary: _gruvboxInk,
  tertiaryContainer: Color(0xff354936),
  onTertiaryContainer: Color(0xffd5c4a1),
  error: Color(0xffffafa1),
  onError: _gruvboxInk,
  errorContainer: Color(0xff7e2820),
  onErrorContainer: Color(0xffffd9c9),
  inversePrimary: _gruvboxLightAccent,
);
