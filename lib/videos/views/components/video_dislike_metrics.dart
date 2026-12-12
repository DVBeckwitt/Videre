import 'package:clipious/globals.dart';
import 'package:clipious/settings/states/settings.dart';
import 'package:clipious/videos/models/dislike.dart';
import 'package:clipious/videos/models/video.dart';
import 'package:flutter/material.dart';
import 'package:flutter_bloc/flutter_bloc.dart';

import 'video_metrics.dart';

class VideoDislikeMetrics extends StatefulWidget {
  final Video video;
  final TextStyle? style;
  final double iconSize;
  final Widget Function(BuildContext, Dislike?)? builder;

  const VideoDislikeMetrics({
    super.key,
    required this.video,
    this.style,
    this.iconSize = 15,
    this.builder,
  });

  @override
  State<VideoDislikeMetrics> createState() => _VideoDislikeMetricsState();
}

class _VideoDislikeMetricsState extends State<VideoDislikeMetrics> {
  final _database = db;
  final _profileId = db.profileId;
  (String, bool, String)? _requestKey;
  Future<Dislike>? _request;

  bool get _ownsDislikeRequests =>
      identical(db, _database) && db.profileId == _profileId;

  bool get _hasDislikeConsent =>
      _ownsDislikeRequests &&
      SettingsState.hasReturnYoutubeDislikeConsent(_database);

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    context.watch<SettingsCubit>();
    _updateRequest();
  }

  @override
  void didUpdateWidget(VideoDislikeMetrics oldWidget) {
    super.didUpdateWidget(oldWidget);
    _updateRequest();
  }

  void _updateRequest() {
    final settings = context.read<SettingsCubit>().state;
    final enabled = _hasDislikeConsent && settings.useReturnYoutubeDislike;
    final key = (
      widget.video.videoId,
      enabled,
      settings.returnYoutubeDislikeUrl,
    );
    if (_requestKey == key) return;
    _requestKey = key;
    _request = enabled ? service.getDislikes(widget.video.videoId) : null;
  }

  @override
  Widget build(BuildContext context) {
    return FutureBuilder<Dislike>(
      key: ValueKey(_requestKey),
      future: _request,
      builder: (context, snapshot) {
        final votes = _hasDislikeConsent ? snapshot.data : null;
        return widget.builder?.call(context, votes) ??
            VideoMetrics(
              video: widget.video,
              dislikes: votes?.dislikes,
              estimatedLikes: votes?.likes,
              style: widget.style,
              iconSize: widget.iconSize,
            );
      },
    );
  }
}
