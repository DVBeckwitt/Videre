import 'dart:io';

import 'package:clipious/downloads/models/downloaded_video.dart';
import 'package:clipious/downloads/services/download_failure.dart';
import 'package:clipious/downloads/states/resumable_download.dart';
import 'package:clipious/network/instance_redirect_refused.dart';
import 'package:dio/dio.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  late Directory directory;
  late HttpServer server;
  late Dio dio;
  late String path, url;
  late Future<void> Function(HttpRequest) respond;
  final content = List<int>.generate(12, (index) => index);

  setUp(() async {
    directory = await Directory.systemTemp.createTemp('videre-download-test');
    path = '${directory.path}/media.part';
    server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
    url = 'http://${server.address.address}:${server.port}/media';
    dio = Dio();
    server.listen((request) async => await respond(request));
  });

  tearDown(() async {
    dio.close(force: true);
    await server.close(force: true);
    await directory.delete(recursive: true);
  });

  Future<void> partial(int count, {String identity = 'stream-1'}) async {
    await File(path).writeAsBytes(content.take(count).toList());
    await File('$path.identity').writeAsString(identity);
  }

  Future<void> download(
          {int? size = 12,
          String identity = 'stream-1',
          CancelToken? cancelToken,
          Future<void> Function(DownloadTransferSize)? checkCapacity,
          void Function(int, int)? onProgress}) =>
      downloadResumable(dio, url, path,
          identity: identity,
          cancelToken: cancelToken ?? CancelToken(),
          expectedSize: size,
          checkCapacity: checkCapacity,
          onProgress: onProgress);

  test(
      'connection diagnostics exclude credentials and preserve access failures',
      () {
    final request = RequestOptions(
        path: 'https://instance.invalid/secret?token=do-not-log',
        headers: {HttpHeaders.authorizationHeader: 'do-not-log'});
    final interrupted = DioException(
        requestOptions: request,
        type: DioExceptionType.connectionError,
        message: 'do-not-log',
        error: const SocketException('do-not-log',
            osError: OSError('do-not-log', 54)));
    final failure =
        describeDownloadFailure(interrupted, DownloadFailureReason.transfer);
    expect(failure.reason, DownloadFailureReason.connection);
    expect(failure.diagnostic,
        'cause=SocketException dio=connectionError http=none socketCode=54');
    expect(
        describeDownloadFailure(interrupted, DownloadFailureReason.metadata)
            .reason,
        DownloadFailureReason.metadata);
    final blocked = DioException(
        requestOptions: request, error: const InstanceRedirectRefused());
    expect(
        describeDownloadFailure(blocked, DownloadFailureReason.transfer).reason,
        DownloadFailureReason.origin);
    final denied = DioException(
        requestOptions: request,
        type: DioExceptionType.badResponse,
        response: Response(
            requestOptions: request, statusCode: 403, data: 'do-not-log'));
    expect(describeDownloadFailure(denied, DownloadFailureReason.transfer), (
      reason: DownloadFailureReason.transfer,
      httpStatus: 403,
      diagnostic: 'cause=DioException dio=badResponse http=403'
    ));
  });

  test('clearnet downloads retain working redirects', () async {
    var requests = 0;
    respond = (request) async {
      requests++;
      if (request.uri.path == '/media') {
        request.response.statusCode = 302;
        request.response.headers.set(HttpHeaders.locationHeader, '/file');
      } else {
        request.response.add(content);
      }
      await request.response.close();
    };
    await download();
    expect(requests, 2);
    expect(await File(path).readAsBytes(), content);
  });

  test('optional byte limit rejects an oversized declared response', () async {
    respond = (request) async {
      request.response.contentLength = content.length;
      request.response.add(content);
      await request.response.close();
    };
    await expectLater(
        downloadResumable(dio, url, path,
            identity: 'bounded', cancelToken: CancelToken(), maximumBytes: 4),
        throwsFormatException);
    expect(await File(path).exists(), isFalse);
  });

  test('optional byte limit rejects oversized chunked content and clears bytes',
      () async {
    respond = (request) async {
      request.response.add(content.take(4).toList());
      await request.response.flush();
      request.response.add(content.skip(4).toList());
      await request.response.close();
    };
    await expectLater(
        downloadResumable(dio, url, path,
            identity: 'bounded', cancelToken: CancelToken(), maximumBytes: 8),
        throwsFormatException);
    expect(await File(path).length(), 0);
  });

  test('optional content-type check rejects an error page before writing it',
      () async {
    respond = (request) async {
      request.response.headers.set(HttpHeaders.contentTypeHeader,
          'text/html; private-parameter=do-not-log');
      request.response.add(content);
      await request.response.close();
    };
    await expectLater(
        downloadResumable(dio, url, path,
            identity: 'media',
            cancelToken: CancelToken(),
            acceptsContentType: (type) => type?.startsWith('audio/') == true),
        throwsA(isA<UnexpectedDownloadMedia>().having(
            (error) =>
                describeDownloadFailure(error, DownloadFailureReason.transfer),
            'safe observed response',
            (
              reason: DownloadFailureReason.unexpectedMedia,
              httpStatus: null,
              diagnostic: 'cause=UnexpectedDownloadMedia http=200 content=html'
            ))));
    expect(await File(path).exists(), isFalse);
  });

  test('resumes a partial from the exact byte offset', () async {
    await partial(4);
    respond = (request) async {
      expect(request.headers.value(HttpHeaders.rangeHeader), 'bytes=4-');
      request.response.statusCode = 206;
      request.response.headers
          .set(HttpHeaders.contentRangeHeader, 'bytes 4-11/12');
      request.response.add(content.sublist(4));
      await request.response.close();
    };
    await download();
    expect(await File(path).readAsBytes(), content);
  });

  test('capacity rejection preserves a compatible partial for the next try',
      () async {
    await partial(4);
    respond = (request) async {
      expect(request.headers.value(HttpHeaders.rangeHeader), 'bytes=4-');
      request.response.statusCode = 206;
      request.response.headers
          .set(HttpHeaders.contentRangeHeader, 'bytes 4-11/12');
      request.response.add(content.sublist(4));
      await request.response.close();
    };
    final limited = StateError('No space');
    await expectLater(download(checkCapacity: (transfer) async {
      expect(transfer,
          (totalBytes: 12, offset: 4, existingBytes: 4, minimumWriteBytes: 8));
      throw limited;
    }), throwsA(same(limited)));
    expect(await File(path).readAsBytes(), content.sublist(0, 4));
    expect(await File('$path.identity').readAsString(), 'stream-1');
    await download();
    expect(await File(path).readAsBytes(), content);
  });

  test('checks a full restart before replacing previously saved bytes',
      () async {
    await partial(4);
    respond = (request) async {
      expect(request.headers.value(HttpHeaders.rangeHeader), 'bytes=4-');
      request.response.contentLength = content.length;
      request.response.add(content);
      await request.response.close();
    };
    final limited = StateError('No space');
    await expectLater(
        download(
            size: null,
            checkCapacity: (transfer) async {
              expect(transfer, (
                totalBytes: 12,
                offset: 0,
                existingBytes: 4,
                minimumWriteBytes: 12
              ));
              throw limited;
            }),
        throwsA(same(limited)));
    expect(await File(path).readAsBytes(), content.sublist(0, 4));
  });

  test('reports a range length even when the final size is unknown', () async {
    await partial(4);
    respond = (request) async {
      request.response.statusCode = 206;
      request.response.headers
          .set(HttpHeaders.contentRangeHeader, 'bytes 4-11/*');
      request.response.add(content.sublist(4));
      await request.response.close();
    };
    final limited = StateError('No space');
    await expectLater(
        download(
            size: null,
            checkCapacity: (transfer) async {
              expect(transfer, (
                totalBytes: null,
                offset: 4,
                existingBytes: 4,
                minimumWriteBytes: 8
              ));
              throw limited;
            }),
        throwsA(same(limited)));
    expect(await File(path).readAsBytes(), content.sublist(0, 4));
  });

  test('an unmeasurable response streams without inventing a required size',
      () async {
    respond = (request) async {
      request.response.add(content.sublist(0, 4));
      await request.response.flush();
      request.response.add(content.sublist(4));
      await request.response.close();
    };
    final measured = <DownloadTransferSize>[];
    await download(
        size: null, checkCapacity: (size) async => measured.add(size));
    expect(measured, [
      (totalBytes: null, offset: 0, existingBytes: 0, minimumWriteBytes: null)
    ]);
    expect(await File(path).readAsBytes(), content);
  });

  test('preflight only counts bytes that a transfer can resume', () async {
    await partial(4);
    expect(await compatibleDownloadBytes(path, identity: 'stream-1'), 4);
    expect(await compatibleDownloadBytes(path, identity: 'other-stream'), 0);
    expect(
        await compatibleDownloadBytes(path,
            identity: 'stream-1', expectedSize: 3),
        0);
    expect(await File(path).readAsBytes(), content.sublist(0, 4));
  });

  test('replaces the partial when the server ignores Range', () async {
    await partial(4);
    respond = (request) async {
      request.response.add(content);
      await request.response.close();
    };
    await download();
    expect(await File(path).readAsBytes(), content);
  });

  test('continues valid bounded ranges until the entire file is received',
      () async {
    await partial(4);
    final offsets = <int>[];
    respond = (request) async {
      final range = request.headers.value(HttpHeaders.rangeHeader)!;
      final offset = int.parse(range.substring(6, range.length - 1));
      offsets.add(offset);
      final end = offset + 4;
      request.response.statusCode = 206;
      request.response.headers
          .set(HttpHeaders.contentRangeHeader, 'bytes $offset-${end - 1}/12');
      request.response.add(content.sublist(offset, end));
      await request.response.close();
    };
    await download();
    expect(offsets, [4, 8]);
    expect(await File(path).readAsBytes(), content);
  });

  test('uses the expected size when a range omits its total', () async {
    await partial(4);
    respond = (request) async {
      expect(request.headers.value(HttpHeaders.rangeHeader), 'bytes=4-');
      request.response.statusCode = 206;
      request.response.headers
          .set(HttpHeaders.contentRangeHeader, 'bytes 4-11/*');
      request.response.add(content.sublist(4));
      await request.response.close();
    };
    await download();
    expect(await File(path).readAsBytes(), content);
  });

  test('requests the remaining suffix when neither source knows the total',
      () async {
    await partial(4);
    var requests = 0;
    respond = (request) async {
      if (requests++ == 0) {
        expect(request.headers.value(HttpHeaders.rangeHeader), 'bytes=4-');
        request.response.statusCode = 206;
        request.response.headers
            .set(HttpHeaders.contentRangeHeader, 'bytes 4-11/*');
        request.response.add(content.sublist(4));
      } else {
        expect(request.headers.value(HttpHeaders.rangeHeader), 'bytes=12-');
        request.response.statusCode = 416;
        request.response.headers
            .set(HttpHeaders.contentRangeHeader, 'bytes */12');
      }
      await request.response.close();
    };
    await download(size: null);
    expect(requests, 2);
    expect(await File(path).readAsBytes(), content);
  });

  test('rejects an interrupted bounded range while keeping received bytes',
      () async {
    await partial(4);
    respond = (request) async {
      request.response.statusCode = 206;
      request.response.headers
          .set(HttpHeaders.contentRangeHeader, 'bytes 4-7/12');
      request.response.add(content.sublist(4, 6));
      await request.response.close();
    };
    await expectLater(
        download(),
        throwsA(isA<IncompleteDownload>().having(
            (error) =>
                describeDownloadFailure(error, DownloadFailureReason.transfer),
            'safe observed response',
            (
              reason: DownloadFailureReason.incompleteMedia,
              httpStatus: null,
              diagnostic:
                  'cause=IncompleteDownload http=206 expectedBytes=8 receivedBytes=6'
            ))));
    expect(await File(path).readAsBytes(), content.take(6).toList());
  });

  test('fresh media identity never appends to the previous stream', () async {
    await partial(4, identity: 'old-stream');
    respond = (request) async {
      expect(request.headers.value(HttpHeaders.rangeHeader), isNull);
      request.response.add(content);
      await request.response.close();
    };
    await download();
    expect(await File(path).readAsBytes(), content);
  });

  test('416 only counts as complete when its length matches the file',
      () async {
    await partial(12);
    respond = (request) async {
      request.response.statusCode = 416;
      request.response.headers
          .set(HttpHeaders.contentRangeHeader, 'Bytes */12');
      await request.response.close();
    };
    await download(size: null);
    expect(await File(path).readAsBytes(), content);
  });

  test('a bare length on a 416 cannot mark a partial download complete',
      () async {
    await partial(4);
    var requests = 0;
    respond = (request) async {
      if (requests++ == 0) {
        request.response
          ..statusCode = 416
          ..headers.set(HttpHeaders.contentRangeHeader, '4');
      } else {
        expect(request.headers.value(HttpHeaders.rangeHeader), isNull);
        request.response.add(content);
      }
      await request.response.close();
    };
    await download(size: null);
    expect(await File(path).readAsBytes(), content);
    expect(requests, 2);
  });

  for (final whole in [false, true]) {
    test(
        'checks Content-Range before replacing a part with a 200 (whole=$whole)',
        () async {
      await partial(4);
      respond = (request) async {
        expect(request.headers.value(HttpHeaders.rangeHeader), 'bytes=4-');
        request.response
          ..headers.set(HttpHeaders.contentRangeHeader,
              whole ? 'Bytes 0-11/12' : 'bytes 4-11/12')
          ..add(whole ? content : content.sublist(4));
        await request.response.close();
      };
      if (whole) {
        await download(size: null);
        expect(await File(path).readAsBytes(), content);
      } else {
        await expectLater(
            download(size: null), throwsA(isA<InvalidDownloadRange>()));
        expect(await File(path).readAsBytes(), content.take(4));
      }
    });
  }

  test('repeated range rejections report the actual HTTP status', () async {
    respond = (request) async {
      request.response.statusCode = 416;
      await request.response.close();
    };
    await expectLater(
        download(),
        throwsA(isA<RejectedDownloadRange>().having(
            (error) =>
                describeDownloadFailure(error, DownloadFailureReason.transfer),
            'safe observed response',
            (
              reason: DownloadFailureReason.invalidRange,
              httpStatus: 416,
              diagnostic: 'cause=RejectedDownloadRange http=416'
            ))));
  });

  test('416 for a stale partial retries once without Range', () async {
    await partial(4);
    var requests = 0;
    respond = (request) async {
      if (requests++ == 0) {
        request.response.statusCode = 416;
        request.response.headers
            .set(HttpHeaders.contentRangeHeader, 'bytes */2');
      } else {
        expect(request.headers.value(HttpHeaders.rangeHeader), isNull);
        request.response.add(content);
      }
      await request.response.close();
    };
    await download();
    expect(requests, 2);
    expect(await File(path).readAsBytes(), content);
  });

  test(
      'a rejected range preserves the part until a replacement passes capacity',
      () async {
    await partial(4);
    var requests = 0;
    respond = (request) async {
      if (requests++ == 0) {
        expect(request.headers.value(HttpHeaders.rangeHeader), 'bytes=4-');
        request.response.statusCode = 416;
        request.response.headers
            .set(HttpHeaders.contentRangeHeader, 'bytes */2');
      } else {
        expect(request.headers.value(HttpHeaders.rangeHeader), isNull);
        request.response.add(content);
      }
      await request.response.close();
    };
    final limited = StateError('No space');
    await expectLater(download(checkCapacity: (transfer) async {
      expect(transfer.offset, 0);
      expect(transfer.existingBytes, 4);
      throw limited;
    }), throwsA(same(limited)));
    expect(requests, 2);
    expect(await File(path).readAsBytes(), content.sublist(0, 4));
  });

  test('rejects a server range that starts at the wrong offset', () async {
    await partial(4);
    respond = (request) async {
      request.response.statusCode = 206;
      request.response.headers
          .set(HttpHeaders.contentRangeHeader, 'bytes 0-11/12');
      request.response.add(content);
      await request.response.close();
    };
    await expectLater(
        download(),
        throwsA(isA<InvalidDownloadRange>().having(
            (error) =>
                describeDownloadFailure(error, DownloadFailureReason.transfer)
                    .reason,
            'reason',
            DownloadFailureReason.invalidRange)));
    expect(await File(path).length(), 0);
  });

  test('rejects bytes beyond the advertised range without keeping them',
      () async {
    await partial(4);
    respond = (request) async {
      request.response.statusCode = 206;
      request.response.headers
          .set(HttpHeaders.contentRangeHeader, 'bytes 4-7/12');
      request.response.add(content.sublist(4));
      await request.response.close();
    };
    await expectLater(download(), throwsFormatException);
    expect(await File(path).readAsBytes(), content.take(4).toList());
  });

  test('keeps bytes after a truncated transfer and resumes them next time',
      () async {
    respond = (request) async {
      request.response.add(content.take(4).toList());
      await request.response.close();
    };
    await expectLater(download(), throwsA(isA<HttpException>()));
    expect(await File(path).length(), 4);
    respond = (request) async {
      expect(request.headers.value(HttpHeaders.rangeHeader), 'bytes=4-');
      request.response.statusCode = 206;
      request.response.headers
          .set(HttpHeaders.contentRangeHeader, 'bytes 4-11/12');
      request.response.add(content.sublist(4));
      await request.response.close();
    };
    await download();
    expect(await File(path).readAsBytes(), content);
  });

  test('cancellation preserves the partial and never reports completion',
      () async {
    final token = CancelToken();
    respond = (request) async {
      request.response.add(content.take(4).toList());
      await request.response.flush();
      await Future<void>.delayed(const Duration(milliseconds: 50));
      await request.response.close();
    };
    await expectLater(
        download(
            cancelToken: token,
            onProgress: (count, total) {
              token.cancel();
            }),
        throwsA(isA<DioException>()));
    expect(await File(path).length(), 4);
  });

  test('a forbidden expired URL leaves partial bytes ready for a fresh URL',
      () async {
    await partial(4);
    respond = (request) async {
      request.response.statusCode = 403;
      await request.response.close();
    };
    await expectLater(download(), throwsA(isA<DioException>()));
    expect(await File(path).length(), 4);
  });
}
