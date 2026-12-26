import 'package:auto_route/annotations.dart';
import 'package:flutter/material.dart';
import 'package:flutter_bloc/flutter_bloc.dart';
import 'package:clipious/l10n/generated/app_localizations.dart';
import 'package:clipious/globals.dart';
import 'package:clipious/settings/models/search_history_control.dart';
import 'package:clipious/settings/states/settings.dart';
import 'package:clipious/settings/views/tv/screens/settings.dart';
import 'package:clipious/utils/views/tv/components/tv_overscan.dart';

import '../../../../utils.dart';
import '../../../../utils/views/tv/components/tv_button.dart';

@RoutePage()
class TvSearchHistorySettingsScreen extends StatelessWidget {
  final SearchHistoryControl? _target;
  final FocusNode? _targetFocus;

  const TvSearchHistorySettingsScreen({super.key})
      : _target = null,
        _targetFocus = null;

  const TvSearchHistorySettingsScreen.focused(
    SearchHistoryControl target,
    FocusNode focusNode, {
    super.key,
  })  : _target = target,
        _targetFocus = focusNode;

  void showClearHistoryDialog(BuildContext context) {
    var locals = AppLocalizations.of(context)!;
    final profile = db.profileId;
    final owner = db.forProfile(profile);

    showTvDialog(
        context: context,
        builder: (BuildContext context) => [
              Column(
                children: [
                  Text(locals.clearSearchHistory),
                  Padding(
                    padding: const EdgeInsets.only(top: 36),
                    child: Text(locals.irreversibleAction),
                  )
                ],
              ),
            ],
        actions: [
          TvButton(
            onPressed: (context) {
              Navigator.of(context).pop();
            },
            child: Padding(
              padding:
                  const EdgeInsets.symmetric(vertical: 8.0, horizontal: 16),
              child: Text(locals.cancel),
            ),
          ),
          TvButton(
            onPressed: (context) async {
              if (db.profileId != profile) return;
              await owner.clearSearchHistory();
              if (context.mounted &&
                  ModalRoute.of(context)?.isCurrent == true) {
                Navigator.of(context).pop();
              }
            },
            focusedColor: Colors.red,
            child: Padding(
              padding:
                  const EdgeInsets.symmetric(vertical: 8.0, horizontal: 16),
              child: Text(locals.ok),
            ),
          ),
        ]);
  }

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
                SettingsTitle(title: locals.searchHistoryDescription),
                SettingsTile(
                  key: ValueKey(SearchHistoryControl.enable.id),
                  focusNode: _target == SearchHistoryControl.enable
                      ? _targetFocus
                      : null,
                  title: locals.enableSearchHistory,
                  trailing: Switch(
                      onChanged: (value) {}, value: state.useSearchHistory),
                  onSelected: (ctx) =>
                      cubit.toggleSearchHistory(!state.useSearchHistory),
                ),
                AdjustmentSettingTile(
                  title: locals.searchHistoryLimit,
                  description: locals.searchHistoryLimitDescription,
                  value: state.searchHistoryLimit,
                  onAdjust: cubit.changeSearchHistoryLimit,
                ),
                SettingsTile(
                  key: ValueKey(SearchHistoryControl.clear.id),
                  focusNode: _target == SearchHistoryControl.clear
                      ? _targetFocus
                      : null,
                  title: locals.clearSearchHistory,
                  onSelected: (context) => showClearHistoryDialog(context),
                )
              ],
            ),
          );
        },
      ),
    );
  }
}
