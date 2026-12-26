import 'package:auto_route/auto_route.dart';
import 'package:flutter/material.dart';
import 'package:flutter_bloc/flutter_bloc.dart';
import 'package:clipious/l10n/generated/app_localizations.dart';
import 'package:clipious/router.dart';
import 'package:clipious/settings/views/components/video_filter_channel.dart';

import '../../states/video_filter.dart';

@RoutePage()
class VideoFilterSettingsScreen extends StatelessWidget {
  const VideoFilterSettingsScreen({super.key});

  void createFilter(BuildContext context) {
    var cubit = context.read<VideoFilterCubit>();

    AutoRouter.of(context)
        .push(VideoFilterSetupRoute())
        .then((value) => cubit.refreshFilters());
  }

  @override
  Widget build(BuildContext context) {
    var locals = AppLocalizations.of(context)!;
    ColorScheme colors = Theme.of(context).colorScheme;
    return BlocProvider(
      create: (context) => VideoFilterCubit(),
      child: BlocBuilder<VideoFilterCubit, VideoFilterState>(
          builder: (context, state) {
        return Scaffold(
            appBar: AppBar(
              title: Text(locals.videoFilters),
            ),
            floatingActionButton: FloatingActionButton(
                onPressed: () => createFilter(context),
                backgroundColor: colors.primaryContainer,
                child: const Icon(Icons.add)),
            body: SafeArea(
              bottom: false,
              child: Column(
                children: [
                  Padding(
                    padding: const EdgeInsets.all(8.0),
                    child: Text(locals.videoFiltersExplanation),
                  ),
                  state.isNotEmpty
                      ? Expanded(
                          child: ListView.builder(
                            itemCount: state.length,
                            itemBuilder: (context, index) {
                              final group = state[index];
                              return VideoFilterChannel(
                                  key: ValueKey(group.key), group: group);
                            },
                          ),
                        )
                      : Padding(
                          padding: const EdgeInsets.all(16.0),
                          child: Text(locals.videoFilterNoFilters),
                        ),
                ],
              ),
            ));
      }),
    );
  }
}
