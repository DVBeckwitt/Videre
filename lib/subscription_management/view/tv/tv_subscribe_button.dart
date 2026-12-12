import 'package:flutter/material.dart';

import '../components/subscribe_button.dart';

class TvSubscribeButton extends StatelessWidget {
  final String channelId;
  final String? channelName;
  final String subCount;
  final bool? autoFocus;
  final ValueChanged<bool>? onFocusChanged;

  const TvSubscribeButton({
    super.key,
    required this.channelId,
    this.channelName,
    required this.subCount,
    this.autoFocus,
    this.onFocusChanged,
  });

  @override
  Widget build(BuildContext context) => SubscriptionControl(
        channelId: channelId,
        channelName: channelName,
        subCount: subCount,
        tv: true,
        autofocus: autoFocus,
        onFocusChanged: onFocusChanged,
      );
}
