import 'package:auto_route/annotations.dart';
import 'package:flutter/material.dart';
import 'package:clipious/channels/views/components/info.dart';
import 'package:clipious/utils/motion.dart';
import 'package:flutter_bloc/flutter_bloc.dart';

import '../../models/channel.dart';
import '../../states/channel.dart';
import '../components/channel_load_error.dart';

@RoutePage()
class ChannelInfoTab extends StatelessWidget {
  final Channel? channel;
  const ChannelInfoTab({
    super.key,
    this.channel,
  });

  @override
  Widget build(BuildContext context) {
    final profile =
        channel ?? context.select((ChannelCubit c) => c.state.channel);
    if (profile != null) return ChannelInfo(channel: profile);
    if (context.select((ChannelCubit c) => c.state.hasError)) {
      return ChannelLoadError(onRetry: context.read<ChannelCubit>().onReady);
    }
    return const Center(
      child: MotionLoadingIndicator(child: CircularProgressIndicator()),
    );
  }
}
