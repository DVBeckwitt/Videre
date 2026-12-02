import 'package:auto_route/auto_route.dart';
import 'package:flutter/material.dart';
import 'package:flutter_bloc/flutter_bloc.dart';
import 'package:clipious/player/views/components/minimize_on_swipe_down.dart';
import 'package:clipious/router.dart';
import 'package:clipious/settings/states/settings.dart';
import 'package:clipious/comments/views/components/comments_container.dart';

import '../../models/video.dart';

@RoutePage()
class CommentsTab extends StatelessWidget {
  final Video? video;
  const CommentsTab({super.key, this.video});

  @override
  Widget build(BuildContext context) {
    final hideComments = context
        .select((SettingsCubit cubit) => cubit.state.hideCommentsByDefault);
    final tabs = AutoTabsRouter.of(context, watch: hideComments);
    final video = this.video;
    if (video == null ||
        (hideComments && tabs.current.name != CommentsRoute.name)) {
      return const SizedBox.shrink();
    }
    return MinimizeOnSwipeDown.scrollablePanel(
      onSwipeDown: () {
        if (tabs.current.name != CommentsRoute.name) return;
        final infoIndex = tabs.stack
            .indexWhere((page) => page.routeData.name == VideoInfoRoute.name);
        if (infoIndex >= 0) tabs.setActiveIndex(infoIndex);
      },
      child: SingleChildScrollView(
        physics: const AlwaysScrollableScrollPhysics(),
        child: CommentsContainer(video: video),
      ),
    );
  }
}
