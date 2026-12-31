import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:uuid/uuid.dart';
import 'package:xml/xml.dart';

import '../http_overrides.dart';
import '../podcasts/services/podcast_url.dart';
import 'http_request_cancellation.dart';
import 'media_companion.dart';
import 'network_proxy.dart';
import 'youtube_privacy.dart';

/// Keep instance URLs, authentication and the selected proxy in the Dart
/// transport. The decoder receives only an opaque loopback resource.
final class LinuxMediaRoute {
  static const _timeout = Duration(seconds: 15);
  static final _range = RegExp(r'^bytes=(?:\d+-\d*|-\d+)$');

  final Uri uri;
  final HttpServer _server;
  final HttpClient _client;
  final int _revision;
  final bool Function()? _isCurrent;
  final Map<String, String> _headers;
  final Map<String, Uri> _sources;
  final List<int>? _manifest;
  final bool _podcast;
  bool _closed = false;
  bool _transientFailure = false;
  bool _refused = false;

  LinuxMediaRoute._(
      this.uri,
      this._server,
      this._client,
      this._revision,
      this._isCurrent,
      this._headers,
      this._sources,
      this._manifest,
      this._podcast) {
    NetworkProxy.instance.addBeforeApply(close);
    _server.listen((request) => unawaited(_serve(request)));
  }

  bool isRetryableFailure() => _transientFailure && !_refused;

  static void _checkSource(Uri target, {bool manifest = false}) {
    final path = target.path.toLowerCase();
    if (!const {'http', 'https'}.contains(target.scheme) ||
        target.host.isEmpty ||
        target.userInfo.isNotEmpty ||
        isOfficialYoutubeUrl(target) ||
        isMediaCompanionAccountRoute(target) ||
        !manifest &&
            (path.contains('/api/manifest/') ||
                path.endsWith('.mpd') ||
                path.endsWith('.m3u8') ||
                path.endsWith('.m3u'))) {
      throw const FormatException('Unsupported media source.');
    }
  }

  static Future<LinuxMediaRoute> open({
    required Uri uri,
    required Map<String, String>? headers,
    bool Function()? isCurrent,
    String? inlineManifest,
    bool podcast = false,
  }) async {
    if (podcast) {
      if (inlineManifest != null || headers?.isNotEmpty == true) {
        throw const FormatException('Expected a public podcast enclosure.');
      }
      uri = PodcastUrlPolicy.validate(uri);
    }
    _checkSource(uri, manifest: inlineManifest != null);
    final proxy = NetworkProxy.instance;
    final revision = proxy.revision;
    bool current() =>
        !proxy.isChanging &&
        proxy.revision == revision &&
        (proxy.directConnectionReady || proxy.config.enabled) &&
        isCurrent?.call() != false;
    if (!current()) throw const HttpRequestCancelled();

    final root = '/${const Uuid().v4()}/';
    final sources = <String, Uri>{};
    final path = '$root${inlineManifest == null ? 'media' : 'manifest.mpd'}';
    List<int>? manifest;
    if (inlineManifest == null) {
      sources[path] = uri;
    } else {
      manifest = _localManifest(inlineManifest, uri, root, sources);
    }
    final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
    try {
      if (!current()) throw const HttpRequestCancelled();
      final client = MyHttpOverrides().createHttpClient(null)
        ..autoUncompress = false
        ..connectionTimeout = _timeout;
      return LinuxMediaRoute._(
          Uri(
              scheme: 'http',
              host: server.address.address,
              port: server.port,
              path: path),
          server,
          client,
          revision,
          isCurrent,
          Map.unmodifiable(headers ?? const {}),
          sources,
          manifest,
          podcast);
    } catch (_) {
      await server.close(force: true);
      rethrow;
    }
  }

  /// Videre's generated SegmentBase MPDs reference one complete media URL
  /// per representation. Never relay a published manifest or nested URLs.
  static List<int> _localManifest(
      String content, Uri base, String root, Map<String, Uri> sources) {
    const allowed = {
      'MPD': {
        'xmlns',
        'type',
        'profiles',
        'minBufferTime',
        'mediaPresentationDuration'
      },
      'Period': {'start'},
      'AdaptationSet': {'id', 'mimeType'},
      'Representation': {
        'id',
        'bandwidth',
        'codecs',
        'width',
        'height',
        'frameRate'
      },
      'BaseURL': <String>{},
      'SegmentBase': {'indexRange'},
      'Initialization': {'range'},
    };
    const invalid = FormatException('Unsupported playback manifest.');
    if (content.contains('<!')) throw invalid;
    final mpd = XmlDocument.parse(content).rootElement;
    if (mpd.name.qualified != 'MPD' || mpd.getAttribute('type') != 'static') {
      throw invalid;
    }
    for (final element in [mpd, ...mpd.descendantElements]) {
      final attributes = allowed[element.name.qualified];
      if (attributes == null ||
          element.attributes
              .any((a) => !attributes.contains(a.name.qualified))) {
        throw invalid;
      }
      if (element.name.qualified == 'BaseURL') {
        final track = Uri.parse(element.innerText);
        _checkSource(track);
        if (track.origin != base.origin ||
            !track.pathSegments.contains('videoplayback') ||
            element.parentElement?.name.qualified != 'Representation' ||
            element.childElements.isNotEmpty) {
          throw invalid;
        }
        final file = 'track-${sources.length}';
        sources['$root$file'] = track;
        element.innerText = file;
      }
    }
    if (sources.isEmpty) throw invalid;
    return utf8.encode(mpd.toXmlString());
  }

  bool get _current =>
      !_closed &&
      !_refused &&
      !NetworkProxy.instance.isChanging &&
      NetworkProxy.instance.revision == _revision &&
      _isCurrent?.call() != false;

  bool _rejectsFurtherRequests(HttpClientResponse media) =>
      media.headers[HttpHeaders.retryAfterHeader] != null ||
      media.headers[HttpHeaders.wwwAuthenticateHeader] != null ||
      media.headers[HttpHeaders.proxyAuthenticateHeader] != null ||
      const {401, 403, 407, 429, 451}.contains(media.statusCode);

  Future<HttpClientResponse> _fetch(
      Uri source, String method, String? range) async {
    var target = source;
    final visited = <Uri>{source};
    for (var redirects = 0;; redirects++) {
      if (!_current) throw const HttpRequestCancelled();
      final upstream = await _client.openUrl(method, target);
      upstream.followRedirects = false;
      try {
        if (!_current) throw const HttpRequestCancelled();
        _headers.forEach(upstream.headers.set);
        upstream.headers.set(HttpHeaders.acceptEncodingHeader, 'identity');
        if (range != null) upstream.headers.set(HttpHeaders.rangeHeader, range);
      } catch (_) {
        upstream.abort();
        rethrow;
      }
      final media = await upstream.close();
      _refused |= _rejectsFurtherRequests(media);
      if (_refused) return media;
      if (!media.isRedirect) return media;
      await media.listen(null).cancel();
      final location = media.headers.value(HttpHeaders.locationHeader);
      if (location == null || redirects >= upstream.maxRedirects) {
        throw const HttpException('Invalid media redirect.');
      }
      target = target.resolve(location);
      if (_podcast) target = PodcastUrlPolicy.validate(target);
      _checkSource(target);
      if (!_podcast && target.origin != source.origin || !visited.add(target)) {
        throw const FormatException('Unsupported media redirect.');
      }
    }
  }

  Future<void> _serve(HttpRequest request) async {
    final response = request.response;
    final cancellation = HttpRequestCancellation();
    try {
      final ranges = request.headers[HttpHeaders.rangeHeader];
      final data = request.uri.path == uri.path ? _manifest : null;
      final source = _sources[request.uri.path];
      if (!_current ||
          request.connectionInfo?.remoteAddress.isLoopback != true ||
          request.headers.value(HttpHeaders.hostHeader) != uri.authority ||
          request.uri.hasQuery ||
          request.uri.hasAuthority ||
          (data == null && source == null) ||
          !const {'GET', 'HEAD'}.contains(request.method) ||
          ranges != null &&
              (ranges.length != 1 || !_range.hasMatch(ranges.single))) {
        response.statusCode = HttpStatus.notFound;
        return;
      }
      response.headers.set(HttpHeaders.cacheControlHeader, 'no-store');
      if (data != null) {
        response
          ..headers.set(HttpHeaders.contentTypeHeader, 'application/dash+xml')
          ..contentLength = data.length;
        if (request.method == 'GET') response.add(data);
        return;
      }
      unawaited(response.done.then<void>((_) => cancellation.cancel(),
          onError: (Object _, StackTrace __) => cancellation.cancel()));
      final media = await cancellation
          .run(() => _fetch(source!, request.method, ranges?.single))
          .timeout(_timeout);
      final status = media.statusCode;
      final mime = media.headers.contentType?.mimeType;
      if (!_current ||
          status != 200 && status != 206 ||
          (media.headers.value(HttpHeaders.contentEncodingHeader) ?? 'identity')
                  .toLowerCase() !=
              'identity' ||
          !const {
            'audio/mp4',
            'audio/mpeg',
            'audio/webm',
            'audio/aac',
            'audio/x-m4a',
            'audio/ogg',
            'audio/wav',
            'audio/flac',
            'audio/x-flac',
            'audio/opus',
            'video/mp4',
            'video/webm',
            'application/ogg',
            'application/octet-stream',
          }.contains(mime)) {
        await media.listen(null).cancel();
        _transientFailure |= const {502, 503, 504}.contains(status);
        response.statusCode = status >= 400 ? status : HttpStatus.badGateway;
        final value = media.headers.value(HttpHeaders.contentRangeHeader);
        if (status == 416 && value != null) {
          response.headers.set(HttpHeaders.contentRangeHeader, value);
        }
        return;
      }
      response
        ..statusCode = status
        ..headers.set(HttpHeaders.contentTypeHeader, mime!);
      for (final name in const [
        HttpHeaders.contentLengthHeader,
        HttpHeaders.contentRangeHeader,
        HttpHeaders.acceptRangesHeader
      ]) {
        final value = media.headers.value(name);
        if (value != null) response.headers.set(name, value);
      }
      await response.addStream(media.timeout(_timeout).map((chunk) {
        if (!_current) throw const HttpRequestCancelled();
        return chunk;
      }));
    } catch (error) {
      if (!cancellation.isCancelled && !_closed) {
        _refused |= error is FormatException;
        _transientFailure |= error is TimeoutException ||
            error is SocketException && error.osError != null;
        try {
          response.statusCode = HttpStatus.badGateway;
        } on StateError {
          // A partial media response has already sent its status.
        }
      }
    } finally {
      cancellation.cancel();
      try {
        await response.close();
      } on Object {
        // A seek or a disposed player may have closed the range stream.
      }
    }
  }

  Future<void> close() async {
    if (_closed) return;
    _closed = true;
    NetworkProxy.instance.removeBeforeApply(close);
    _client.close(force: true);
    await _server.close(force: true);
  }
}
