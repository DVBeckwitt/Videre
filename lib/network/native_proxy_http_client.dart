import 'dart:async';
import 'dart:typed_data';

import 'package:flutter/services.dart';
import 'package:http/http.dart' as http;
import '../podcasts/services/podcast_url.dart';
import 'gateway_session_bridge.dart';
import 'http_request_cancellation.dart';
import 'nerdvpn_access.dart';
import 'youtube_privacy.dart';

final class NativeConnectionFailure extends http.ClientException {
  NativeConnectionFailure() : super('Could not connect to the instance.');
}

/// Bounded JSON/API transport for background engines. Android owns its routing
/// policy, so a stale worker cannot reset or bypass the foreground proxy.
class NativeProxyHttpClient extends http.BaseClient {
  static const maxBodyBytes = 4 * 1024 * 1024;
  static int _lastCancellationId = 0;
  final MethodChannel _channel;
  final bool _publisherFeed;
  bool _closed = false;

  NativeProxyHttpClient(
      {MethodChannel channel = const MethodChannel('videre/proxy')})
      : _channel = channel,
        _publisherFeed = false;

  /// Reads one RSS document or redirect at a time using the current Android
  /// proxy policy. The publisher bridge accepts only a URL.
  NativeProxyHttpClient.podcast(
      {MethodChannel channel = const MethodChannel('videre/proxy')})
      : _channel = channel,
        _publisherFeed = true;

  void _checkOpen(Uri url) {
    if (_closed) throw http.ClientException('HTTP client is closed.', url);
  }

  @override
  Future<http.StreamedResponse> send(http.BaseRequest request) =>
      _send(request);

  Future<http.StreamedResponse> sendWithinOrigin(http.BaseRequest request) =>
      _send(request, sameOriginOnly: true);

  Future<http.StreamedResponse> _send(http.BaseRequest request,
      {bool sameOriginOnly = false}) async {
    final url = request.url;
    final cancellation = !_publisherFeed && request.method == 'GET'
        ? HttpRequestCancellation.current
        : null;
    cancellation?.throwIfCancelled();
    _checkOpen(url);
    if (_publisherFeed) {
      PodcastUrlPolicy.validate(url);
      if (request.method != 'GET') {
        throw http.ClientException('Publisher feeds require GET.');
      }
    }
    if (isOfficialYoutubeUrl(url)) {
      throw http.ClientException(
          'Direct YouTube connections are disabled.', url);
    }
    if ((url.scheme != 'http' && url.scheme != 'https') ||
        !url.hasAuthority ||
        url.host.isEmpty) {
      throw http.ClientException(
          'Only HTTP and HTTPS URLs are supported.', url);
    }
    final builder = BytesBuilder(copy: false);
    await for (final chunk in request.finalize()) {
      if (chunk.length > maxBodyBytes - builder.length) {
        throw http.ClientException('Native proxy request exceeds 4 MiB.', url);
      }
      builder.add(chunk);
    }
    _checkOpen(url);
    cancellation?.throwIfCancelled();
    final id = cancellation == null ? null : ++_lastCancellationId;

    Object? value;
    void Function()? release;
    try {
      final pending = _publisherFeed
          ? _channel.invokeMethod<Object?>(
              'requestPodcastFeed', {'url': url.toString()})
          : _channel.invokeMethod<Object?>('request', {
              'method': request.method,
              'url': url.toString(),
              'headers': Map<String, String>.from(request.headers),
              'body': builder.takeBytes(),
              'followRedirects': request.followRedirects,
              'maxRedirects': request.maxRedirects,
              'sameOriginOnly': sameOriginOnly,
              if (id != null) 'cancellationId': id,
            });
      if (id != null) {
        release = cancellation!.onCancel(() => unawaited(_cancelRequest(id)));
      }
      value = await pending;
    } on PlatformException catch (error) {
      cancellation?.throwIfCancelled();
      if (!_publisherFeed && error.code == 'NATIVE_HTTP_CONNECT') {
        throw NativeConnectionFailure();
      }
      if (error.code == 'GATEWAY_AUTH_REQUIRED') {
        throw const GatewayAuthenticationRequired();
      }
      if (error.code == 'NERDVPN_ACCESS') {
        final details = error.details;
        throw NerdVpnAccessRequired(details is Map && details['state'] is String
            ? details['state'] as String
            : 'unavailable');
      }
      // Platform messages may include URLs or request headers. Keep them out of
      // exceptions logged by service callers and never retry through Dart IO.
      throw http.ClientException('Native proxy request failed.', url);
    } on MissingPluginException {
      throw http.ClientException('Native proxy transport is unavailable.', url);
    } finally {
      release?.call();
    }
    _checkOpen(url);

    if (value is! Map ||
        value['statusCode'] is! int ||
        value['statusCode'] < 100 ||
        value['statusCode'] > 599 ||
        value['headers'] is! Map ||
        value['body'] is! Uint8List) {
      throw http.ClientException('Invalid native proxy response.', url);
    }
    final body = value['body'] as Uint8List;
    if (body.length > maxBodyBytes) {
      throw http.ClientException('Native proxy response exceeds 4 MiB.', url);
    }
    final headers = <String, String>{};
    for (final entry in (value['headers'] as Map).entries) {
      if (entry.key is! String || entry.value is! String) {
        throw http.ClientException(
            'Invalid native proxy response headers.', url);
      }
      final name = (entry.key as String).toLowerCase();
      final header = entry.value as String;
      headers.update(name, (previous) => '$previous,$header',
          ifAbsent: () => header);
    }
    final status = value['statusCode'] as int;
    return http.StreamedResponse(Stream<List<int>>.value(body), status,
        contentLength: body.length,
        request: request,
        headers: headers,
        isRedirect: const [301, 302, 303, 307, 308].contains(status));
  }

  Future<void> _cancelRequest(int id) async {
    try {
      await _channel
          .invokeMethod<void>('cancelRequest', {'cancellationId': id});
    } on PlatformException {
      // The corresponding request may already have finished.
    } on MissingPluginException {
      // Older native hosts can still complete the request normally.
    }
  }

  @override
  void close() {
    _closed = true;
  }
}
