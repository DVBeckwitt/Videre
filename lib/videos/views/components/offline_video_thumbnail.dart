import 'dart:async';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:clipious/downloads/models/downloaded_video.dart';
import 'package:clipious/music/views/components/music_playback_artwork.dart';

class OfflineVideoThumbnail extends StatefulWidget {
  final DownloadedVideo video;
  final double borderRadius;

  const OfflineVideoThumbnail(
      {super.key, required this.video, this.borderRadius = 10});

  @override
  State<OfflineVideoThumbnail> createState() => _OfflineVideoThumbnailState();
}

class _OfflineVideoThumbnailState extends State<OfflineVideoThumbnail> {
  File? _thumbnail;
  Timer? _retry;
  int _generation = 0;

  @override
  void initState() {
    super.initState();
    _startLookup();
  }

  @override
  void didUpdateWidget(OfflineVideoThumbnail oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (widget.video != oldWidget.video) _startLookup();
  }

  @override
  void dispose() {
    _retry?.cancel();
    super.dispose();
  }

  void _startLookup() {
    _retry?.cancel();
    _thumbnail = null;
    final generation = ++_generation;
    final video = widget.video;
    if (video.musicMetadata == null) unawaited(_load(video, generation));
  }

  Future<void> _load(DownloadedVideo video, int generation) async {
    try {
      final path = await video.thumbnailPath;
      if (mounted && generation == _generation) {
        await _probe(File(path), generation, attemptsLeft: 20);
      }
    } catch (_) {
      // A bad path or unavailable private directory leaves the placeholder.
    }
  }

  Future<void> _probe(File file, int generation,
      {required int attemptsLeft}) async {
    FileStat? stat;
    try {
      stat = await file.stat();
    } on FileSystemException {
      // The image may not have been written yet.
    }
    if (!mounted || generation != _generation) return;
    if (stat != null &&
        stat.type == FileSystemEntityType.file &&
        stat.size > 0) {
      setState(() => _thumbnail = file);
    } else if (attemptsLeft > 1) {
      _retry = Timer(const Duration(seconds: 1), () {
        unawaited(_probe(file, generation, attemptsLeft: attemptsLeft - 1));
      });
    }
  }

  @override
  Widget build(BuildContext context) {
    final video = widget.video;
    final music = video.musicMetadata;
    final radius = BorderRadius.circular(widget.borderRadius);
    if (music != null) {
      return Center(
        child: AspectRatio(
          aspectRatio: 1,
          child: ClipRRect(
            borderRadius: radius,
            child: MusicPlaybackArtwork(
                music: music, offline: video, placeholderSize: 30),
          ),
        ),
      );
    }
    final colors = Theme.of(context).colorScheme;
    final placeholder = DecoratedBox(
        decoration: BoxDecoration(
            color: colors.secondaryContainer, borderRadius: radius));
    final thumbnail = _thumbnail;
    return AspectRatio(
      aspectRatio: 16 / 9,
      child: thumbnail == null
          ? placeholder
          : ClipRRect(
              borderRadius: radius,
              child: Image.file(
                thumbnail,
                fit: BoxFit.contain,
                errorBuilder: (_, __, ___) => placeholder,
              )),
    );
  }
}
