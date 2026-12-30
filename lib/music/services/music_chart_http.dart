import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:http/http.dart' as http;
import 'package:http/io_client.dart';

import '../../network/http_request_cancellation.dart';
import '../../network/network_proxy.dart';
import '../models/ranked_music_chart.dart';

/// Public chart metadata uses its own empty request context. The application
/// HttpClient still applies Videre's proxy and transport policies.
final class MusicChartHttp {
  final Set<String> _origins;
  final http.Client Function() _createClient;
  final int _maxBytes;
  final Duration _timeout;

  MusicChartHttp({
    required Set<String> allowedOrigins,
    http.Client Function()? createClient,
    int maxBytes = 1024 * 1024,
    Duration timeout = const Duration(seconds: 8),
  })  : _origins = Set.unmodifiable(allowedOrigins),
        _createClient = createClient ?? _openClient,
        _maxBytes = maxBytes.clamp(1, 2 * 1024 * 1024),
        _timeout = timeout;

  static http.Client _openClient() => IOClient(HttpClient());

  bool _allowed(Uri uri) =>
      uri.scheme == 'https' &&
      uri.host.isNotEmpty &&
      uri.userInfo.isEmpty &&
      !uri.hasFragment &&
      _origins.contains(uri.origin);

  Future<String> read(
    Uri source, {
    required String accept,
    required Set<String> contentTypes,
    required bool Function() isCurrent,
  }) async {
    final result = await _request(source,
        accept: accept, contentTypes: contentTypes, isCurrent: isCurrent);
    try {
      return utf8.decode(result.bytes);
    } on FormatException {
      throw const MusicChartUnavailable(MusicChartFailure.invalidResponse);
    }
  }

  static Future<({Uint8List bytes, String type})> readCover(String url,
      {required bool Function() isCurrent,
      http.Client Function()? createClient}) {
    if (!MusicChartArtwork.isCoverUrl(url)) {
      throw const MusicChartUnavailable(MusicChartFailure.invalidResponse);
    }
    final uri = Uri.parse(url);
    return MusicChartHttp(
            allowedOrigins: {uri.origin}, createClient: createClient)
        ._request(uri,
            accept: 'image/jpeg, image/png, image/webp',
            contentTypes: const {'image/jpeg', 'image/png', 'image/webp'},
            isCurrent: isCurrent,
            allowRedirects: false);
  }

  Future<({Uint8List bytes, String type})> _request(
    Uri source, {
    required String accept,
    required Set<String> contentTypes,
    required bool Function() isCurrent,
    bool allowRedirects = true,
  }) async {
    if (!_allowed(source)) {
      throw const MusicChartUnavailable(MusicChartFailure.invalidResponse);
    }
    final proxy = NetworkProxy.instance;
    final revision = proxy.revision;
    final parent = HttpRequestCancellation.current;
    bool current() =>
        isCurrent() &&
        parent?.isCancelled != true &&
        !proxy.isChanging &&
        proxy.revision == revision;
    void check() {
      if (!current()) throw const HttpRequestCancelled();
    }

    check();
    final client = _createClient();
    final revoked = Completer<({Uint8List bytes, String type})>();
    void cancel() {
      if (revoked.isCompleted) return;
      revoked.completeError(const HttpRequestCancelled());
      client.close();
    }

    final release = parent?.onCancel(cancel);
    final monitor = Timer.periodic(const Duration(milliseconds: 100), (_) {
      if (!current()) cancel();
    });
    try {
      final result = await Future.any([
        revoked.future,
        _read(client, source,
            check: check,
            accept: accept,
            contentTypes: contentTypes,
            allowRedirects: allowRedirects),
      ]).timeout(_timeout);
      check();
      return result;
    } on HttpRequestCancelled {
      rethrow;
    } on MusicChartUnavailable {
      rethrow;
    } on Exception {
      check();
      throw const MusicChartUnavailable(MusicChartFailure.unavailable);
    } finally {
      monitor.cancel();
      release?.call();
      client.close();
    }
  }

  Future<({Uint8List bytes, String type})> _read(
    http.Client client,
    Uri uri, {
    required void Function() check,
    required bool allowRedirects,
    required String accept,
    required Set<String> contentTypes,
  }) async {
    final visited = <Uri>{};
    for (var hop = 0; hop <= 2; hop++) {
      check();
      if (!_allowed(uri) || !visited.add(uri)) {
        throw const MusicChartUnavailable(MusicChartFailure.invalidResponse);
      }
      final request = http.Request('GET', uri)
        ..followRedirects = false
        ..headers['accept'] = accept;
      final response = await client.send(request);
      check();
      if (const {301, 302, 303, 307, 308}.contains(response.statusCode)) {
        final location = response.headers['location'];
        if (!allowRedirects || location == null || location.length > 2048) {
          throw const MusicChartUnavailable(MusicChartFailure.invalidResponse);
        }
        await response.stream.listen(null).cancel();
        uri = uri.resolve(location);
        continue;
      }
      if (response.statusCode != HttpStatus.ok) {
        throw const MusicChartUnavailable(MusicChartFailure.unavailable);
      }
      final contentType = response.headers['content-type']
          ?.split(';')
          .first
          .trim()
          .toLowerCase();
      if (!contentTypes.contains(contentType) ||
          (response.contentLength ?? 0) > _maxBytes) {
        throw const MusicChartUnavailable(MusicChartFailure.invalidResponse);
      }
      final body = BytesBuilder(copy: false);
      await for (final chunk in response.stream) {
        check();
        if (chunk.length > _maxBytes - body.length) {
          throw const MusicChartUnavailable(MusicChartFailure.invalidResponse);
        }
        body.add(chunk);
      }
      return (bytes: body.takeBytes(), type: contentType!);
    }
    throw const MusicChartUnavailable(MusicChartFailure.invalidResponse);
  }
}
