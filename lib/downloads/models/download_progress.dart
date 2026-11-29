import 'package:dio/dio.dart';
import 'package:intl/intl.dart';

import '../../l10n/generated/app_localizations.dart';
import '../../utils/pretty_bytes.dart';

enum DownloadPhase { preparing, transferring, finishing }

class DownloadProgress {
  final CancelToken cancelToken;
  final DateTime? retryAt;
  final DownloadPhase phase;
  final int? bytesPerSecond;
  final int count, total;

  DownloadProgress(this.cancelToken,
      {this.phase = DownloadPhase.transferring,
      this.retryAt,
      this.bytesPerSecond,
      this.count = 0,
      this.total = 0});

  double? get fraction => total > 0 ? (count / total).clamp(0.0, 1.0) : null;
  int? get percent => total > 0 ? (count * 100 ~/ total).clamp(0, 100) : null;

  String label(AppLocalizations locals) => downloadProgressText(locals, phase,
      percent: percent, receivedBytes: count, bytesPerSecond: bytesPerSecond);
}

String downloadProgressText(AppLocalizations locals, DownloadPhase phase,
    {int? percent, int? receivedBytes, int? bytesPerSecond}) {
  switch (phase) {
    case DownloadPhase.preparing:
      return locals.downloadPreparing;
    case DownloadPhase.finishing:
      return locals.downloadFinishing;
    case DownloadPhase.transferring:
      return [
        locals.downloadNotificationDownloading,
        if (percent != null)
          locals.downloadNotificationProgress(
              NumberFormat.decimalPattern(locals.localeName).format(percent))
        else if (receivedBytes != null && receivedBytes > 0)
          prettyBytes(receivedBytes.toDouble(), locale: locals.localeName),
        if (bytesPerSecond != null && bytesPerSecond > 0)
          locals.downloadNotificationRate(prettyBytes(bytesPerSecond.toDouble(),
              locale: locals.localeName)),
      ].join(' · ');
  }
}
