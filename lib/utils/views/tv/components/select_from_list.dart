import 'package:auto_route/annotations.dart';
import 'package:flutter/material.dart';
import 'package:clipious/settings/views/tv/screens/settings.dart';
import 'package:clipious/utils/views/tv/components/tv_overscan.dart';

@RoutePage()
class TvSelectFromListScreen extends StatelessWidget {
  final List<String> options;
  final String title;
  final String selected;
  final Function(String selected) onSelect;

  const TvSelectFromListScreen(
      {super.key,
      required this.options,
      required this.selected,
      required this.onSelect,
      required this.title});

  @override
  Widget build(BuildContext context) {
    final index = options.indexOf(selected);
    final active = index < 0 ? 0 : index;
    // Keep short menus aligned to the top. In long menus build both ways
    // from the saved choice so wrapped labels need no fixed row height.
    final start = active < 3 ? 0 : active;
    const center = ValueKey('tv-options');
    Widget tile(int i) => SettingsTile(
          autofocus: i == active,
          leading: i == index ? const Icon(Icons.done) : null,
          title: options[i],
          onSelected: (context) {
            onSelect(options[i]);
            Navigator.of(context).pop();
          },
        );

    return Scaffold(
        body: TvOverscan(
      child: Column(
        children: [
          SettingsTitle(title: title),
          Expanded(
            child: CustomScrollView(
              center: center,
              anchor: start == 0 ? 0 : .5,
              semanticChildCount: options.length,
              slivers: [
                if (start > 0)
                  SliverList(
                      delegate: SliverChildBuilderDelegate(
                    (_, i) => tile(start - i - 1),
                    childCount: start,
                    semanticIndexCallback: (_, i) => start - i - 1,
                  )),
                SliverList(
                  key: center,
                  delegate: SliverChildBuilderDelegate(
                    (_, i) => tile(start + i),
                    childCount: options.length - start,
                    semanticIndexOffset: start,
                  ),
                ),
              ],
            ),
          ),
        ],
      ),
    ));
  }
}
