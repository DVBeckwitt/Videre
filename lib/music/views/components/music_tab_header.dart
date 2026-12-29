import 'dart:math' as math;

import 'package:auto_route/auto_route.dart';
import 'package:flutter/material.dart';

import '../../../l10n/generated/app_localizations.dart';
import '../../../player/views/components/mini_player_aware.dart';
import '../../../router.dart';
import '../../../settings/views/components/app_updates.dart';

class MusicSectionTabs extends StatelessWidget {
  const MusicSectionTabs(
      {super.key, required this.bar, required this.count, this.below});

  final Widget bar;
  final int count;
  final Widget? below;

  Widget withActions(List<Widget> actions) => Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          if (actions.isEmpty)
            bar
          else
            Row(children: [Expanded(child: bar), ...actions]),
          if (below case final controls?) controls,
        ],
      );

  @override
  Widget build(BuildContext context) => withActions(const []);
}

class MusicTabHeader extends StatelessWidget {
  const MusicTabHeader({
    super.key,
    required this.title,
    required this.actions,
    this.sectionTabs,
    this.showBack = false,
  });

  final String title;
  final List<Widget> actions;
  final MusicSectionTabs? sectionTabs;
  final bool showBack;

  static bool compactLandscape(BuildContext context) =>
      MediaQuery.orientationOf(context) == Orientation.landscape &&
      usesCompactMusicNavigation(context);

  @override
  Widget build(BuildContext context) {
    final tabs = sectionTabs;
    final compact = tabs != null && !showBack && compactLandscape(context);
    final text = Theme.of(context).textTheme;
    final style = compact ? text.titleMedium : text.titleLarge;
    final titleHeight =
        MediaQuery.textScalerOf(context).scale(style?.fontSize ?? 22) *
            (style?.height ?? 1.2);
    final header = AppBar(
      primary: false,
      automaticallyImplyLeading: showBack,
      toolbarHeight: compact
          ? kMinInteractiveDimension
          : math.max(kMinInteractiveDimension, titleHeight + 8),
      titleSpacing: 16,
      title: Text(title,
          style: compact ? style : null,
          maxLines: 1,
          overflow: TextOverflow.ellipsis),
      actions: actions,
    );
    if (tabs == null) return header;
    final stacked =
        Column(mainAxisSize: MainAxisSize.min, children: [header, tabs]);
    if (!compact) return stacked;
    return LayoutBuilder(builder: (context, bounds) {
      if (bounds.maxWidth <
          (tabs.count + actions.length) * kMinInteractiveDimension) {
        return stacked;
      }
      return tabs.withActions(actions);
    });
  }
}

class MusicSettingsButton extends StatelessWidget {
  const MusicSettingsButton({super.key});

  @override
  Widget build(BuildContext context) {
    if (context
            .dependOnInheritedWidgetOfExactType<MusicSettingsPlacement>()
            ?.inPage ==
        false) {
      return const SizedBox(width: kMinInteractiveDimension);
    }
    return IconButton(
      tooltip: AppLocalizations.of(context)!.settings,
      onPressed: () => AutoRouter.of(context).push(const SettingsRoute()),
      icon: const SettingsUpdateIcon(),
    );
  }
}

class MusicSettingsPlacement extends InheritedWidget {
  const MusicSettingsPlacement({
    super.key,
    required this.inPage,
    required super.child,
  });

  final bool inPage;

  @override
  bool updateShouldNotify(MusicSettingsPlacement oldWidget) =>
      inPage != oldWidget.inPage;
}
