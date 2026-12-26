import 'package:auto_route/auto_route.dart';
import 'package:flutter/material.dart';
import 'package:flutter_bloc/flutter_bloc.dart';
import 'package:clipious/l10n/generated/app_localizations.dart';
import 'package:clipious/router.dart';
import 'package:clipious/settings/states/video_filter.dart';
import 'package:clipious/settings/views/tv/screens/settings.dart';
import 'package:clipious/utils/views/tv/components/tv_overscan.dart';

import '../../components/video_filter_channel.dart';

@RoutePage()
class TvFilterListSettingsScreen extends StatelessWidget {
  const TvFilterListSettingsScreen({super.key});

  @override
  Widget build(BuildContext context) {
    AppLocalizations locals = AppLocalizations.of(context)!;
    return Scaffold(
      body: BlocProvider(
        create: (context) => VideoFilterCubit(),
        child: BlocBuilder<VideoFilterCubit, VideoFilterState>(
          builder: (context, state) {
            var cubit = context.read<VideoFilterCubit>();

            return TvOverscan(
              child: ListView(
                children: [
                  SettingsTitle(title: locals.videoFiltersExplanation),
                  for (final group in state)
                    VideoFilterChannel(
                        key: ValueKey(group.key),
                        group: group,
                        television: true),
                  SettingsTile(
                    title: locals.addVideoFilter,
                    leading: const Icon(Icons.add),
                    onSelected: (context) => AutoRouter.of(context)
                        .push(TvFilterEditSettingsRoute())
                        .then((value) => cubit.refreshFilters()),
                  ),
                ],
              ),
            );
          },
        ),
      ),
    );
  }
}
