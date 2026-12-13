import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_bloc/flutter_bloc.dart';

import '../../../l10n/generated/app_localizations.dart';
import '../../models/downloaded_video.dart';
import '../../states/download_manager.dart';

/// Validate the files before sending a download selection to the player.
Future<List<DownloadedVideo>> playableDownloads(
    BuildContext context, Iterable<DownloadedVideo> requested,
    {required bool Function() isCurrent}) async {
  final manager = context.read<DownloadManagerCubit>();
  try {
    final ready = await manager.availableForPlayback(requested);
    if (context.mounted && isCurrent()) {
      if (ready.isEmpty && requested.isNotEmpty) {
        ScaffoldMessenger.of(context).showSnackBar(SnackBar(
            content:
                Text(AppLocalizations.of(context)!.videoFailedDownloadRetry)));
      }
      return ready;
    }
  } on PlatformException {
    if (context.mounted && isCurrent()) {
      ScaffoldMessenger.of(context).showSnackBar(SnackBar(
          content: Text(AppLocalizations.of(context)!.downloadFolderError)));
    }
  }
  return const [];
}
