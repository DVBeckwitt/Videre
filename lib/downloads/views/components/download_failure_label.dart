import 'package:clipious/downloads/models/downloaded_video.dart';
import 'package:clipious/l10n/generated/app_localizations.dart';

String downloadFailureMessage(
    AppLocalizations locals, DownloadFailureReason? reason, int? httpStatus) {
  final message = switch (reason) {
    DownloadFailureReason.metadata => locals.downloadFailureMetadata,
    DownloadFailureReason.formats => locals.downloadFailureFormats,
    DownloadFailureReason.transfer => locals.downloadFailureTransfer,
    DownloadFailureReason.unexpectedMedia =>
      locals.downloadFailureUnexpectedMedia,
    DownloadFailureReason.incompleteMedia =>
      locals.downloadFailureIncompleteMedia,
    DownloadFailureReason.invalidRange => locals.downloadFailureInvalidRange,
    DownloadFailureReason.connection => locals.downloadFailureConnection,
    DownloadFailureReason.origin => locals.downloadFailureOrigin,
    DownloadFailureReason.encoding => locals.downloadFailureEncoding,
    DownloadFailureReason.sponsorEdit => locals.downloadFailureSponsorEdit,
    DownloadFailureReason.save => locals.downloadFailureSave,
    null => locals.videoFailedDownloadRetry,
  };
  return httpStatus == null
      ? message
      : locals.downloadFailureWithHttpStatus(message, httpStatus);
}

String downloadFailureLabel(DownloadedVideo video, AppLocalizations locals) {
  if (video.authenticationRequired) return locals.downloadSignInRequired;
  if (video.storageFailed) return locals.downloadFolderError;
  return downloadFailureMessage(
      locals, video.downloadFailureReason, video.downloadFailureHttpStatus);
}
