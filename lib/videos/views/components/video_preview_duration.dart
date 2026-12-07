import 'package:clipious/app/states/app.dart';
import 'package:clipious/globals.dart';
import 'package:clipious/network/network_proxy.dart';
import 'package:clipious/service.dart';
import 'package:clipious/settings/models/db/server.dart';
import 'package:flutter/material.dart';
import 'package:flutter_bloc/flutter_bloc.dart';

import '../../models/video.dart';

/// Identifies the channel Shorts listing, where a minute can be a placeholder.
class ShortsPreviewScope extends InheritedWidget {
  const ShortsPreviewScope({super.key, required super.child});

  @override
  bool updateShouldNotify(ShortsPreviewScope oldWidget) => false;
}

class VideoPreviewDuration extends StatelessWidget {
  final Video video;
  final Widget Function(BuildContext, int?) builder;

  const VideoPreviewDuration({
    super.key,
    required this.video,
    required this.builder,
  });

  @override
  Widget build(BuildContext context) {
    final duration = video.lengthSeconds;
    if (context.dependOnInheritedWidgetOfExactType<ShortsPreviewScope>() ==
        null) {
      return builder(context, duration);
    }
    if (video.liveNow == true || video.isUpcoming == true) {
      return builder(context, null);
    }
    // The Shorts listing can supply a guessed 60 seconds. Use exact details
    // for that value and for omitted durations while keeping known lengths.
    if (duration != null && duration > 0 && duration != 60) {
      return builder(context, duration);
    }
    if (!TickerMode.of(context) || !(ModalRoute.isCurrentOf(context) ?? true)) {
      return builder(context, null);
    }

    final app = context.watch<AppCubit?>()?.state;
    if (app?.globalLoading == true || app?.sessionRecoveryRequired == true) {
      return builder(context, null);
    }
    final api = service;
    return _ShortDurationLookup(
      key: ValueKey((
        api,
        db.profileId,
        app?.sessionRevision,
        api.sessionRevision,
        NetworkProxy.instance.revision,
        video.videoId
      )),
      videoId: video.videoId,
      api: api,
      server: app?.server,
      builder: builder,
    );
  }
}

class _ShortDurationLookup extends StatefulWidget {
  final String videoId;
  final Service api;
  final Server? server;
  final Widget Function(BuildContext, int?) builder;

  const _ShortDurationLookup({
    super.key,
    required this.videoId,
    required this.api,
    required this.server,
    required this.builder,
  });

  @override
  State<_ShortDurationLookup> createState() => _ShortDurationLookupState();
}

class _ShortDurationLookupState extends State<_ShortDurationLookup> {
  late Future<int?> _duration;
  int _revision = 0;

  @override
  void initState() {
    super.initState();
    _lookup();
  }

  @override
  void didUpdateWidget(_ShortDurationLookup oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (widget.server != oldWidget.server) _lookup();
  }

  void _lookup() {
    final revision = ++_revision;
    _duration = widget.api.getShortPreviewDuration(widget.videoId,
        expectedServer: widget.server,
        isCurrent: () => mounted && revision == _revision);
  }

  @override
  Widget build(BuildContext context) => FutureBuilder<int?>(
        future: _duration,
        builder: (context, snapshot) => widget.builder(
            context,
            snapshot.connectionState == ConnectionState.done
                ? snapshot.data
                : null),
      );
}
