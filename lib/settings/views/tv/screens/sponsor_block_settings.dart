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
  final FocusNode? _serviceFocus;

  const TvSponsorBlockSettingsScreen({super.key}) : _serviceFocus = null;

  const TvSponsorBlockSettingsScreen.focused(FocusNode focusNode, {super.key})
      : _serviceFocus = focusNode;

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
                SettingsTile(
                  key: const ValueKey('use-sponsor-block'),
                  autofocus: true,
                  focusNode: _serviceFocus,
                  title: 'SponsorBlock',
                  description: locals.sponsorBlockDataDisclosure,
                  onSelected: (_) =>
                      cubit.setUseSponsorBlock(!state.useSponsorBlock),
                  trailing: ExcludeFocus(
                    child: Switch(
                      value: state.useSponsorBlock,
                      onChanged: cubit.setUseSponsorBlock,
                    ),
                  ),
                ),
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
                    enabled: state.useSponsorBlock,
                    trailing: ExcludeFocus(
                      child: Switch(
                        value: value,
                        onChanged: state.useSponsorBlock ? save : null,
                      ),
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
