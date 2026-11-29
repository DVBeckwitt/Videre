import 'dart:async';
import 'dart:io';

import 'package:dio/dio.dart';

import '../../network/instance_redirect_refused.dart';
import '../../settings/models/errors/invidious_service_error.dart';
import '../models/downloaded_video.dart';
import '../states/resumable_download.dart';
import 'download_mux.dart';

typedef DownloadFailureDetails = ({
  DownloadFailureReason reason,
  int? httpStatus,
  String diagnostic,
});

DownloadFailureDetails describeDownloadFailure(
    Object error, DownloadFailureReason stage) {
  final cause = error is DioException ? error.error ?? error : error;
  final connectionFailure = cause is SocketException ||
      cause is TimeoutException ||
      cause is TlsException ||
      cause is HttpException ||
      (error is DioException &&
          const {
            DioExceptionType.connectionTimeout,
            DioExceptionType.sendTimeout,
            DioExceptionType.receiveTimeout,
            DioExceptionType.connectionError,
            DioExceptionType.badCertificate,
          }.contains(error.type));
  final reason = switch (cause) {
    InstanceRedirectRefused() => DownloadFailureReason.origin,
    DownloadSponsorEditFailed() => DownloadFailureReason.sponsorEdit,
    FileSystemException() => DownloadFailureReason.save,
    UnexpectedDownloadMedia() => DownloadFailureReason.unexpectedMedia,
    InvalidDownloadRange() ||
    RejectedDownloadRange() =>
      DownloadFailureReason.invalidRange,
    IncompleteDownload() => DownloadFailureReason.incompleteMedia,
    _ when stage == DownloadFailureReason.transfer && connectionFailure =>
      DownloadFailureReason.connection,
    _ => stage,
  };
  final status = switch (cause) {
    InvidiousServiceError(:final statusCode) ||
    UnexpectedDownloadMedia(:final statusCode) ||
    InvalidDownloadRange(:final statusCode) ||
    IncompleteDownload(:final statusCode) =>
      statusCode,
    RejectedDownloadRange() => HttpStatus.requestedRangeNotSatisfiable,
    _ => error is DioException ? error.response?.statusCode : null,
  };
  // Messages, URLs and raw response headers may contain instance credentials.
  final details = [
    'cause=${cause.runtimeType}',
    if (error is DioException) 'dio=${error.type.name}',
    'http=${status ?? 'none'}',
    if (cause case UnexpectedDownloadMedia(:final mediaKind))
      'content=$mediaKind',
    if (cause
        case InvalidDownloadRange(:final expected?, :final received?) ||
            IncompleteDownload(:final expected?, :final received))
      'expectedBytes=$expected receivedBytes=$received',
    if (cause case SocketException(osError: OSError(:final errorCode)))
      'socketCode=$errorCode',
  ];
  return (
    reason: reason,
    httpStatus: downloadHttpStatus(status),
    diagnostic: details.join(' ')
  );
}
