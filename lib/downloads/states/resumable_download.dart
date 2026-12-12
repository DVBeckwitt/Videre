import 'dart:io';

import 'package:dio/dio.dart';

class DownloadSizeLimitExceeded extends FormatException {
  const DownloadSizeLimitExceeded()
      : super('The download exceeds the allowed size');
}

class UnexpectedDownloadMedia extends FormatException {
  final int? statusCode;
  final String mediaKind;

  UnexpectedDownloadMedia(this.statusCode, String? contentType)
      : mediaKind =
            switch (contentType?.split(';').first.trim().toLowerCase()) {
          null || '' => 'missing',
          'text/html' => 'html',
          'application/json' => 'json',
          'text/plain' => 'text',
          _ => 'other',
        },
        super('The download response is not supported media');
}

class InvalidDownloadRange extends FormatException {
  final int? statusCode, expected, received;

  const InvalidDownloadRange(this.statusCode, {this.expected, this.received})
      : super('Invalid download byte range');
}

class RejectedDownloadRange extends HttpException {
  const RejectedDownloadRange() : super('Server rejected the download range');
}

class IncompleteDownload extends HttpException {
  final int? statusCode, expected;
  final int received;

  const IncompleteDownload(this.statusCode, this.expected, this.received)
      : super('Incomplete download');
}

/// The validated size and offset for an upcoming response.
typedef DownloadTransferSize = ({
  int? totalBytes,
  int offset,
  int existingBytes,
  int? minimumWriteBytes,
});

Future<bool> _identityMatches(File marker, String identity) async =>
    await marker.exists() && await marker.readAsString() == identity;

Future<int> _fileBytes(File file) async {
  final stat = await file.stat();
  return stat.type == FileSystemEntityType.file ? stat.size : 0;
}

bool _canResume(int bytes, {int? expectedSize, int? maximumBytes}) =>
    (expectedSize == null || expectedSize <= 0 || bytes <= expectedSize) &&
    (maximumBytes == null || bytes <= maximumBytes);

final _byteRange =
    RegExp(r'^bytes (\d+)-(\d+)/(\d+|\*)$', caseSensitive: false);
final _unsatisfiedRange = RegExp(r'^bytes \*/(\d+)$', caseSensitive: false);

/// Reads the resumable length, optionally releasing an incompatible part.
Future<int> compatibleDownloadBytes(String path,
    {required String identity,
    int? expectedSize,
    int? maximumBytes,
    bool discardIncompatible = false}) async {
  final file = File(path);
  final bytes = await _fileBytes(file);
  if (bytes == 0) return 0;
  if (await _identityMatches(File('$path.identity'), identity) &&
      _canResume(bytes,
          expectedSize: expectedSize, maximumBytes: maximumBytes)) {
    return bytes;
  }
  if (discardIncompatible) await file.delete();
  return 0;
}

/// Keeps a partial file only while it still belongs to the same media stream.
///
/// [checkCapacity] runs after response validation and before writing or
/// replacing the part. The total can be unknown even when a byte range
/// provides the minimum amount this response will write.
Future<void> downloadResumable(Dio dio, String url, String path,
    {required CancelToken cancelToken,
    required String identity,
    int? expectedSize,
    int? maximumBytes,
    bool Function(String? contentType)? acceptsContentType,
    Map<String, dynamic>? headers,
    void Function()? beforeRequest,
    Future<void> Function(DownloadTransferSize size)? checkCapacity,
    void Function(int received, int total)? onProgress}) async {
  if (maximumBytes != null &&
      (maximumBytes <= 0 ||
          (expectedSize != null && expectedSize > maximumBytes))) {
    throw const DownloadSizeLimitExceeded();
  }
  final file = File(path);
  final marker = File('$path.identity');
  if (!await _identityMatches(marker, identity)) {
    if (await file.exists()) await file.delete();
    await marker.writeAsString(identity, flush: true);
  }
  var existingBytes = await _fileBytes(file);
  var offset = _canResume(existingBytes,
          expectedSize: expectedSize, maximumBytes: maximumBytes)
      ? existingBytes
      : 0;
  if (expectedSize != null && expectedSize > 0 && offset == expectedSize) {
    onProgress?.call(offset, expectedSize);
    return;
  }

  // A server may ignore Range, or reject a stale partial. Neither is a reason
  // to append a whole new file to the old one.
  var rejectedRanges = 0;
  var knownSize = expectedSize;
  while (true) {
    if (cancelToken.isCancelled) throw cancelToken.cancelError!;
    beforeRequest?.call();
    final response = await dio.get<ResponseBody>(url,
        cancelToken: cancelToken,
        options: Options(
            responseType: ResponseType.stream,
            validateStatus: (status) =>
                status == 200 || status == 206 || status == 416,
            headers: {
              ...?headers,
              HttpHeaders.acceptEncodingHeader: 'identity',
              if (offset > 0) HttpHeaders.rangeHeader: 'bytes=$offset-',
            }));
    final body = response.data!;
    if (response.statusCode != 416 &&
        acceptsContentType != null &&
        !acceptsContentType(
            response.headers.value(HttpHeaders.contentTypeHeader))) {
      await body.stream.listen(null).cancel();
      throw UnexpectedDownloadMedia(response.statusCode,
          response.headers.value(HttpHeaders.contentTypeHeader));
    }
    final range = response.headers.value(HttpHeaders.contentRangeHeader) ?? '';
    if (response.statusCode == 416) {
      await body.stream.listen(null).cancel();
      final match = _unsatisfiedRange.firstMatch(range);
      final total = match == null ? null : int.tryParse(match[1]!);
      if (total != null &&
          total > 0 &&
          offset == total &&
          (knownSize == null || knownSize == total)) {
        onProgress?.call(offset, total);
        return;
      }
      // Keep the old bytes until an accepted replacement passes preflight.
      offset = 0;
      if (++rejectedRanges >= 2) {
        throw const RejectedDownloadRange();
      }
      continue;
    }

    var total = knownSize ?? -1;
    int? responseEnd;
    if (response.statusCode == 206 || range.isNotEmpty) {
      final match = _byteRange.firstMatch(range);
      final start = match == null ? null : int.tryParse(match[1]!);
      final end = match == null ? null : int.tryParse(match[2]!);
      final size = match == null ? null : int.tryParse(match[3]!);
      // A 200 with Content-Range can replace the existing bytes only when
      // the range describes the entire recording.
      final wholeResponse = response.statusCode == 200;
      final wholeSize = knownSize ?? size;
      final writeOffset = wholeResponse ? 0 : offset;
      if (start != writeOffset ||
          end == null ||
          end < writeOffset ||
          (wholeResponse && (wholeSize == null || end != wholeSize - 1)) ||
          (match?[3] != '*' && size == null) ||
          (size != null && end >= size) ||
          (knownSize != null && end >= knownSize) ||
          (knownSize != null && size != null && knownSize != size)) {
        await body.stream.listen(null).cancel();
        if (!wholeResponse) await file.writeAsBytes([]);
        throw InvalidDownloadRange(response.statusCode,
            expected: knownSize, received: size);
      }
      offset = writeOffset;
      knownSize ??= size;
      total = knownSize ?? -1;
      responseEnd = end + 1;
    } else {
      offset = 0;
      total = knownSize ??
          int.tryParse(
              response.headers.value(HttpHeaders.contentLengthHeader) ?? '') ??
          -1;
    }

    if (maximumBytes != null && total > maximumBytes) {
      await body.stream.listen(null).cancel();
      throw const DownloadSizeLimitExceeded();
    }

    final RandomAccessFile output;
    try {
      if (checkCapacity != null) {
        final totalBytes = total > 0 ? total : null;
        final writeUntil = totalBytes ?? responseEnd;
        await checkCapacity((
          totalBytes: totalBytes,
          offset: offset,
          existingBytes: existingBytes,
          minimumWriteBytes: writeUntil == null ? null : writeUntil - offset,
        ));
      }
      if (cancelToken.isCancelled) throw cancelToken.cancelError!;
      output =
          await file.open(mode: offset > 0 ? FileMode.append : FileMode.write);
    } catch (_) {
      await body.stream.listen(null).cancel();
      rethrow;
    }
    var count = offset;
    try {
      await for (final chunk
          in body.stream.timeout(const Duration(seconds: 30))) {
        if (cancelToken.isCancelled) throw cancelToken.cancelError!;
        if (maximumBytes != null && count + chunk.length > maximumBytes) {
          await output.truncate(0);
          throw const DownloadSizeLimitExceeded();
        }
        if ((responseEnd != null && count + chunk.length > responseEnd) ||
            (total > 0 && count + chunk.length > total)) {
          // Do not let a malformed response become a reusable "complete" file.
          await output.truncate(offset);
          throw InvalidDownloadRange(response.statusCode,
              expected: responseEnd ?? total, received: count + chunk.length);
        }
        await output.writeFrom(chunk);
        count += chunk.length;
        onProgress?.call(count, total);
      }
      if (cancelToken.isCancelled) throw cancelToken.cancelError!;
      if (count == 0 ||
          (responseEnd != null
              ? count != responseEnd
              : total > 0 && count != total)) {
        throw IncompleteDownload(response.statusCode,
            responseEnd ?? (total > 0 ? total : null), count);
      }
      await output.flush();
    } finally {
      await output.close();
    }
    if (responseEnd == null || count == total) return;
    // A valid partial response can cover less than the requested suffix.
    // Continue from its end without spending a retry on a successful transfer.
    offset = count;
    existingBytes = count;
  }
}
