import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:math';

import '../../network/gateway_context.dart';
import '../../network/network_proxy.dart';
import '../../network/tor_browser.dart';
import '../../network/youtube_privacy.dart';
import '../../videos/models/video.dart';
import '../media_source.dart';

enum WatchCastFailure implements Exception {
  unavailable,
  unsupportedVideo,
  unsupportedRoute,
  unsupportedReceiver,
  noProgress,
  connectionLost,
}

typedef WatchCastSource = ({
  Uri uri,
  String mime,
  Map<String, String> headers,
});

WatchCastSource selectWatchCastSource(Video video) {
  final server = (video.backendPlayback ?? video.playbackConnection)?.server;
  if (server == null ||
      server.gatewayEnabled ||
      TorBrowser.isOnionAddress(Uri.parse(server.url))) {
    throw WatchCastFailure.unsupportedRoute;
  }
  if (video.liveNow == true || video.isUpcoming == true) {
    throw WatchCastFailure.unsupportedVideo;
  }
  for (final format in (video.formatStreams ?? []).reversed) {
    if (format.isLegacyHd720) continue;
    final mime = format.type.split(';').first.trim().toLowerCase();
    if (mime != 'video/mp4') continue;
    final codecs = RegExp(r'codecs="([^"]+)"').firstMatch(format.type);
    if (codecs != null) {
      final values = codecs.group(1)!.split(',').map((value) => value.trim());
      if (!values.any((value) => value.startsWith('avc1')) ||
          !values.any((value) => value.startsWith('mp4a'))) {
        continue;
      }
    }
    final url = proxiedPlaybackMediaUrl(format.url, server);
    if (url == null || isOfficialYoutubeUrl(Uri.parse(url))) continue;
    return (
      uri: Uri.parse(url),
      mime: mime,
      headers: mediaHeaders(server, url) ?? const {},
    );
  }
  throw WatchCastFailure.unsupportedVideo;
}

bool isWatchCastLanAddress(InternetAddress address) {
  final octets = address.rawAddress;
  return address.type == InternetAddressType.IPv4
      ? octets[0] == 10 ||
          (octets[0] == 172 && octets[1] >= 16 && octets[1] <= 31) ||
          (octets[0] == 192 && octets[1] == 168)
      : octets[0] & 0xfe == 0xfc;
}

/// A short-lived HTTP relay bound to one LAN address and peer.
/// Only the chosen upstream can be fetched. The receiver gets a random path
/// to the relay and never sees upstream URLs, cookies, headers or redirects.
class WatchCastRelay {
  final HttpServer _server;
  final HttpClient _client;
  final Uri url;
  final String _prefix;
  final Map<String, WatchCastSource> _resources;
  final Map<String, ({String mime, String content})> _textResources;
  final InternetAddress _peer;
  final int _proxyRevision;
  late final Timer _expiry;
  int _openRequests = 0;
  bool _closed = false;
  bool hasServedMedia = false;

  WatchCastRelay._(this._server, this._client, this.url, this._prefix,
      this._resources, this._textResources, this._peer, this._proxyRevision) {
    _expiry = Timer(const Duration(hours: 8), () => unawaited(close()));
    NetworkProxy.instance.addBeforeApply(close);
    _server.listen((request) => unawaited(_serve(request)));
  }

  static Future<WatchCastRelay> start(
    WatchCastSource? source,
    InternetAddress local,
    InternetAddress peer, {
    String? manifest,
    Map<String, WatchCastSource> mediaResources = const {},
    Map<String, String> captionResources = const {},
  }) async {
    if (manifest == null && source == null) {
      throw WatchCastFailure.unsupportedVideo;
    }
    final resources = manifest == null
        ? {'source.mp4': source!}
        : Map<String, WatchCastSource>.unmodifiable(mediaResources);
    final texts = manifest == null
        ? const <String, ({String mime, String content})>{}
        : {
            'manifest.mpd': (mime: 'application/dash+xml', content: manifest),
            for (final caption in captionResources.entries)
              caption.key: (
                mime: 'text/vtt; charset=utf-8',
                content: caption.value
              ),
          };
    if (resources.isEmpty ||
        resources.values.any((item) => isOfficialYoutubeUrl(item.uri))) {
      throw WatchCastFailure.unsupportedVideo;
    }
    if ((!isWatchCastLanAddress(peer) && !peer.isLoopback) ||
        local.isLoopback != peer.isLoopback ||
        local == InternetAddress.anyIPv4 ||
        local == InternetAddress.anyIPv6 ||
        local.isLinkLocal ||
        peer.isLinkLocal ||
        local.type != peer.type) {
      throw WatchCastFailure.unsupportedReceiver;
    }
    final proxy = NetworkProxy.instance;
    final revision = proxy.revision;
    final server = await HttpServer.bind(local, 0, shared: false);
    if (revision != proxy.revision || proxy.isChanging) {
      await server.close(force: true);
      throw WatchCastFailure.unsupportedRoute;
    }
    final client = HttpClient()
      ..autoUncompress = false
      ..connectionTimeout = const Duration(seconds: 10);
    proxy.configureClient(client, requireValidCertificate: true,
        validateDestination: (uri) {
      if (!resources.values
          .any((resource) => sameMediaOrigin(uri, resource.uri))) {
        throw WatchCastFailure.unsupportedRoute;
      }
    });
    final random = Random.secure();
    final token =
        base64Url.encode(List<int>.generate(24, (_) => random.nextInt(256)));
    return WatchCastRelay._(
        server,
        client,
        Uri(
            scheme: 'http',
            host: local.address,
            port: server.port,
            path:
                '/$token/${manifest == null ? 'source.mp4' : 'manifest.mpd'}'),
        '/$token/',
        resources,
        texts,
        peer,
        revision);
  }

  Future<void> _serve(HttpRequest request) async {
    final response = request.response;
    final ranges = request.headers[HttpHeaders.rangeHeader];
    final path = request.uri.path;
    final key = path.startsWith(_prefix) ? path.substring(_prefix.length) : '';
    final source = _resources[key];
    final text = _textResources[key];
    if (_closed ||
        NetworkProxy.instance.revision != _proxyRevision ||
        request.connectionInfo?.remoteAddress != _peer ||
        (source == null && text == null) ||
        request.uri.hasQuery ||
        !const {'GET', 'HEAD', 'OPTIONS'}.contains(request.method) ||
        (ranges != null &&
            (ranges.length != 1 ||
                !RegExp(r'^bytes=(?:\d+-\d*|-\d+)$')
                    .hasMatch(ranges.single)))) {
      response.statusCode = HttpStatus.notFound;
      await response.close();
      return;
    }
    if (request.method == 'OPTIONS') {
      response
        ..statusCode = HttpStatus.noContent
        ..headers.set('Access-Control-Allow-Origin', '*')
        ..headers.set('Access-Control-Allow-Methods', 'GET, HEAD')
        ..headers.set('Access-Control-Allow-Headers', 'Range')
        ..headers.set('Access-Control-Allow-Private-Network', 'true');
      await response.close();
      return;
    }
    if (source == null) {
      final bytes = utf8.encode(text!.content);
      response
        ..headers.set(HttpHeaders.contentTypeHeader, text.mime)
        ..headers.set(HttpHeaders.cacheControlHeader, 'no-store')
        ..headers.set('Access-Control-Allow-Origin', '*')
        ..contentLength = bytes.length;
      if (request.method == 'GET') response.add(bytes);
      await response.close();
      return;
    }
    if (_openRequests >= 6) {
      response.statusCode = HttpStatus.serviceUnavailable;
      await response.close();
      return;
    }
    _openRequests++;
    try {
      final upstream = await _client
          .openUrl(request.method, source.uri)
          .timeout(const Duration(seconds: 10));
      upstream.followRedirects = false;
      source.headers.forEach(upstream.headers.set);
      upstream.headers.removeAll(gatewayContextHeader);
      upstream.headers.removeAll(instanceOriginHeader);
      upstream.headers.removeAll(HttpHeaders.acceptEncodingHeader);
      if (ranges != null) {
        upstream.headers.set(HttpHeaders.rangeHeader, ranges.single);
      }
      final media = await upstream.close().timeout(const Duration(seconds: 15));
      if (!const {200, 206, 416}.contains(media.statusCode) ||
          (media.statusCode != 416 &&
              !{source.mime, 'application/octet-stream'}
                  .contains(media.headers.contentType?.mimeType))) {
        upstream.abort();
        response.statusCode = HttpStatus.badGateway;
      } else {
        response
          ..statusCode = media.statusCode
          ..headers.set(HttpHeaders.contentTypeHeader, source.mime)
          ..headers.set(HttpHeaders.cacheControlHeader, 'no-store')
          ..headers.set('Access-Control-Allow-Origin', '*')
          ..headers.set('Access-Control-Expose-Headers',
              'Content-Length, Content-Range, Accept-Ranges');
        for (final name in [
          HttpHeaders.contentLengthHeader,
          HttpHeaders.contentRangeHeader,
          HttpHeaders.acceptRangesHeader,
        ]) {
          final value = media.headers.value(name);
          if (value != null) response.headers.set(name, value);
        }
        await response
            .addStream(media.timeout(const Duration(seconds: 20)).map((bytes) {
          if (request.method == 'GET' &&
              media.statusCode != HttpStatus.requestedRangeNotSatisfiable &&
              bytes.isNotEmpty) {
            hasServedMedia = true;
          }
          return bytes;
        }));
      }
    } catch (_) {
      try {
        response.statusCode = HttpStatus.badGateway;
      } on StateError {
        // Headers may already have been sent.
      }
    } finally {
      _openRequests--;
      try {
        await response.close();
      } catch (_) {
        // The receiver may cancel a range while seeking.
      }
    }
  }

  Future<void> close() async {
    if (_closed) return;
    _closed = true;
    _expiry.cancel();
    NetworkProxy.instance.removeBeforeApply(close);
    _client.close(force: true);
    await _server.close(force: true);
  }
}
