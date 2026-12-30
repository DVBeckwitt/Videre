import 'dart:async';
import 'dart:convert';
import 'dart:io';

import '../utils/request_cookies.dart';
import '../settings/models/db/server.dart';
import 'gateway_context.dart';
import 'gateway_session_bridge.dart';
import 'http_request_cancellation.dart';
import 'instance_redirect_refused.dart';
import 'media_companion.dart';
import 'nerdvpn_access.dart';
import 'reloadable_http_client.dart';

typedef GatewaySessionResolver = Future<GatewayResolvedSession> Function(
    String context, Uri url);
typedef GatewaySessionIngest = Future<void> Function(
    String context, Uri url, List<String> setCookies,
    {required int statusCode,
    String? contentType,
    String? location,
    int? revision});
typedef NerdVpnRecovery = Future<NerdVpnAccessStatus> Function(String context,
    {required String error,
    required int statusCode,
    String? retryAfter,
    String? failedKey,
    int? revision,
    int? failedIntent,
    bool retry});

typedef MusicResponseHeaderObserver = void Function(
    int status, Uri url, Map<String, String> headers);

/// Keeps gateway cookies in the native account jar, including for image caches
/// and streaming downloads that use dart:io rather than the API client.
/// The internal account marker is removed before any request can be written.
class GatewayHttpClient implements HttpClient {
  static final _manifestProbeKey = Object();
  static final _discoveryKey = Object();
  static final _downloadKey = Object();
  static final _connectionProbeKey = Object();
  static final _musicResponseHeadersKey = Object();

  /// Exposes a protected Music reply's status before gateway authentication
  /// completes. The final response still goes through session/key handling.
  static Future<T> withMusicResponseHeaders<T>(
          Future<T> Function() send, MusicResponseHeaderObserver observe) =>
      runZoned(send, zoneValues: {_musicResponseHeadersKey: observe});

  /// Read a single API endpoint with the given account and routing policy.
  /// A diagnostic response must not change the session or recover a key.
  static Future<T> withConnectionProbe<T>(
      Server server, Uri uri, Future<T> Function() send,
      {required void Function() checkCurrent,
      required bool keyOnly,
      String? proposedNerdVpnKey,
      void Function(int? revision)? checkNerdVpnRevision}) {
    final context = GatewayRequestContext.forAccount(
        server.profileId, server.accountId, server.url);
    if ((keyOnly || proposedNerdVpnKey != null) &&
        (!NerdVpnAccess.supports(server) || context?.allows(uri) != true)) {
      throw ArgumentError('Expected an API request on the NerdVPN account.');
    }
    return runZoned(send, zoneValues: {
      _connectionProbeKey: _ConnectionProbeScope(context?.key, uri,
          checkCurrent, keyOnly, proposedNerdVpnKey, checkNerdVpnRevision),
    });
  }

  /// Binds a download to this exact initial GET. Companion consent is looked
  /// up again for each connection and while delivering its response body.
  static Future<T> withDownloadMedia<T>(Server server, Uri source,
      bool Function(Uri) admitsCompanion, Future<T> Function() send,
      {bool promptForCompanion = false}) async {
    final scope = _DownloadMediaScope(
        server, source, admitsCompanion, promptForCompanion);
    scope.checkInitial('GET', source);
    return runZoned(send, zoneValues: {_downloadKey: scope});
  }

  /// Setup may inspect a media redirect without following it. The optional
  /// probe uses the current account without applying its response to the jar
  /// or the managed API key, just like the unsaved-proxy connection test.
  static Future<T> withCompanionDiscovery<T>(
      Server server, Uri uri, Future<T> Function() send) {
    final context = GatewayRequestContext.forAccount(
        server.profileId, server.accountId, server.url);
    if (context == null ||
        !isMediaCompanionEligibleServer(server) ||
        !context.allows(uri)) {
      throw ArgumentError('Expected a media URL on the selected HTTPS server.');
    }
    return runZoned(send, zoneValues: {_discoveryKey: (context.key, uri)});
  }

  /// Carry playback intent across package:http and dart:io without adding a
  /// header. Only the exact frontend GET and account may use this scope.
  static Future<T> withManifestProbe<T>(
      Server server, Uri uri, Future<T> Function() send) {
    if (!server.gatewayEnabled || server.mediaCompanionOrigins.isEmpty) {
      return send();
    }
    final context = GatewayRequestContext.forAccount(
        server.profileId, server.accountId, server.url);
    final origins = trustedMediaCompanionOrigins(server);
    if (context == null || !context.allows(uri) || origins.isEmpty) {
      return send();
    }
    return runZoned(send, zoneValues: {
      _manifestProbeKey: (account: context.key, uri: uri, origins: origins)
    });
  }

  static bool _isManifestHandoff(GatewayRequestContext context, Uri uri,
      String method, HttpClientResponse response, String? location) {
    final scope = Zone.current[_manifestProbeKey];
    if (scope is! ({String account, Uri uri, Set<String> origins}) ||
        scope.account != context.key ||
        scope.uri != uri ||
        method != 'GET' ||
        !response.isRedirect ||
        location == null ||
        location.trim().isEmpty) {
      return false;
    }
    final relative = Uri.tryParse(location);
    if (relative == null) return false;
    final target = uri.resolveUri(relative);
    if (target.scheme != 'https' ||
        target.host.isEmpty ||
        target.userInfo.isNotEmpty ||
        isMediaCompanionAccountRoute(target)) {
      return false;
    }
    return scope.origins.contains(target.origin) ||
        (context.allows(target) &&
            isMediaCompanionPlaybackRoute(uri) &&
            isMediaCompanionPlaybackRoute(target));
  }

  final HttpClient _delegate;
  final GatewaySessionResolver _resolve;
  final GatewaySessionResolver _resolveReadOnly;
  final GatewaySessionIngest _ingest;
  final NerdVpnRecovery _recover;
  final bool _updateSessionFromResponse;

  GatewayHttpClient(this._delegate,
      {GatewaySessionResolver? resolve,
      GatewaySessionIngest? ingest,
      NerdVpnRecovery? recover,
      bool updateSessionFromResponse = true})
      : _resolve = resolve ?? GatewaySessionBridge.instance.resolve,
        _resolveReadOnly = resolve ??
            ((context, url) => GatewaySessionBridge.instance
                .resolve(context, url, readOnly: true)),
        _ingest = ingest ?? GatewaySessionBridge.instance.ingest,
        _recover = recover ?? NerdVpnAccess.instance.recover,
        _updateSessionFromResponse = updateSessionFromResponse;

  Future<HttpClientRequest> _wrap(Future<HttpClientRequest> pending) async =>
      _GatewayRequest(this, await pending);

  @override
  Future<HttpClientRequest> open(
      String method, String host, int port, String path) {
    if (Zone.current[_downloadKey] != null ||
        method == 'GET' && HttpRequestCancellation.current != null) {
      return openUrl(
          method, Uri(scheme: 'http', host: host, port: port).resolve(path));
    }
    return _wrap(_delegate.open(method, host, port, path));
  }

  @override
  Future<HttpClientRequest> openUrl(String method, Uri url) async {
    final scope = Zone.current[_downloadKey] as _DownloadMediaScope?;
    scope?.checkInitial(method, url);
    final cancellation =
        method == 'GET' ? HttpRequestCancellation.current : null;
    final request = await _openUrl(method, url, cancellation);
    return _GatewayRequest(this, request, scope, cancellation);
  }

  Future<HttpClientRequest> _openUrl(
      String method, Uri url, HttpRequestCancellation? cancellation) {
    if (cancellation == null) return _delegate.openUrl(method, url);
    cancellation.throwIfCancelled();
    final pending = _delegate.openUrl(method, url);
    // dart:io may still be connecting before it exposes a request to abort.
    final opened = Completer<HttpClientRequest>();
    final release = cancellation.onCancel(() {
      if (!opened.isCompleted) {
        opened.completeError(const HttpRequestCancelled());
      }
    });
    unawaited(pending.then<void>((request) {
      if (cancellation.isCancelled) {
        unawaited(request.done
            .then<void>((_) {}, onError: (Object _, StackTrace __) {}));
        request.abort(const HttpRequestCancelled());
      } else {
        opened.complete(request);
      }
    }, onError: (Object error, StackTrace stack) {
      if (!opened.isCompleted) opened.completeError(error, stack);
    }));
    return opened.future.whenComplete(release);
  }

  @override
  Future<HttpClientRequest> get(String host, int port, String path) =>
      open('GET', host, port, path);
  @override
  Future<HttpClientRequest> getUrl(Uri url) => openUrl('GET', url);
  @override
  Future<HttpClientRequest> post(String host, int port, String path) =>
      open('POST', host, port, path);
  @override
  Future<HttpClientRequest> postUrl(Uri url) => openUrl('POST', url);
  @override
  Future<HttpClientRequest> put(String host, int port, String path) =>
      open('PUT', host, port, path);
  @override
  Future<HttpClientRequest> putUrl(Uri url) => openUrl('PUT', url);
  @override
  Future<HttpClientRequest> delete(String host, int port, String path) =>
      open('DELETE', host, port, path);
  @override
  Future<HttpClientRequest> deleteUrl(Uri url) => openUrl('DELETE', url);
  @override
  Future<HttpClientRequest> patch(String host, int port, String path) =>
      open('PATCH', host, port, path);
  @override
  Future<HttpClientRequest> patchUrl(Uri url) => openUrl('PATCH', url);
  @override
  Future<HttpClientRequest> head(String host, int port, String path) =>
      open('HEAD', host, port, path);
  @override
  Future<HttpClientRequest> headUrl(Uri url) => openUrl('HEAD', url);
  @override
  Duration get idleTimeout => _delegate.idleTimeout;
  @override
  set idleTimeout(Duration value) => _delegate.idleTimeout = value;
  @override
  Duration? get connectionTimeout => _delegate.connectionTimeout;
  @override
  set connectionTimeout(Duration? value) => _delegate.connectionTimeout = value;
  @override
  int? get maxConnectionsPerHost => _delegate.maxConnectionsPerHost;
  @override
  set maxConnectionsPerHost(int? value) =>
      _delegate.maxConnectionsPerHost = value;
  @override
  bool get autoUncompress => _delegate.autoUncompress;
  @override
  set autoUncompress(bool value) => _delegate.autoUncompress = value;
  @override
  String? get userAgent => _delegate.userAgent;
  @override
  set userAgent(String? value) => _delegate.userAgent = value;
  @override
  set authenticate(
          Future<bool> Function(Uri url, String scheme, String? realm)?
              value) =>
      _delegate.authenticate = value;
  @override
  void addCredentials(
          Uri url, String realm, HttpClientCredentials credentials) =>
      _delegate.addCredentials(url, realm, credentials);
  @override
  set connectionFactory(
          Future<ConnectionTask<Socket>> Function(
                  Uri url, String? proxyHost, int? proxyPort)?
              value) =>
      _delegate.connectionFactory = value;
  @override
  set findProxy(String Function(Uri url)? value) => _delegate.findProxy = value;
  @override
  set authenticateProxy(
          Future<bool> Function(
                  String host, int port, String scheme, String? realm)?
              value) =>
      _delegate.authenticateProxy = value;
  @override
  void addProxyCredentials(String host, int port, String realm,
          HttpClientCredentials credentials) =>
      _delegate.addProxyCredentials(host, port, realm, credentials);
  @override
  set badCertificateCallback(
          bool Function(X509Certificate cert, String host, int port)? value) =>
      _delegate.badCertificateCallback = value;
  @override
  set keyLog(Function(String line)? value) => _delegate.keyLog = value;
  @override
  void close({bool force = false}) => _delegate.close(force: force);
}

class _ConnectionProbeScope {
  final String? account;
  final Uri uri;
  final void Function() checkCurrent;
  final bool keyOnly;
  final String? proposedKey;
  final void Function(int? revision)? checkNerdVpnRevision;

  const _ConnectionProbeScope(this.account, this.uri, this.checkCurrent,
      this.keyOnly, this.proposedKey, this.checkNerdVpnRevision);
}

class _DownloadMediaScope {
  final Server server;
  final Uri source;
  final bool Function(Uri) admitsCompanion;
  final bool promptForCompanion;
  final Uri instance;
  final GatewayRequestContext? account;
  _DownloadMediaScope(
      this.server, this.source, this.admitsCompanion, this.promptForCompanion)
      : instance = Uri.parse(server.url),
        account = GatewayRequestContext.forAccount(
            server.profileId, server.accountId, server.url);

  bool isInstance(Uri uri) =>
      uri.userInfo.isEmpty &&
      const {'http', 'https'}.contains(uri.scheme) &&
      uri.host.isNotEmpty &&
      uri.origin == instance.origin;

  bool isCompanionCandidate(Uri uri) =>
      isMediaCompanionEligibleServer(server) &&
      uri.scheme == 'https' &&
      uri.host.isNotEmpty &&
      uri.userInfo.isEmpty &&
      !uri.hasFragment &&
      parseMediaCompanionOrigin(uri.origin) != null &&
      !isInstance(uri) &&
      !isMediaCompanionAccountRoute(uri);

  bool allowsCompanion(Uri uri) =>
      isCompanionCandidate(uri) && admitsCompanion(uri);

  Never refuseCompanion(Uri uri, {required bool eligible}) {
    if (promptForCompanion && eligible) {
      throw DownloadCompanionApprovalRequired(Uri.parse(uri.origin));
    }
    throw const InstanceRedirectRefused();
  }

  void checkInitial(String method, Uri uri) {
    if (method != 'GET' || uri != source) {
      throw const InstanceRedirectRefused();
    }
    if (!isInstance(uri) && !allowsCompanion(uri)) {
      refuseCompanion(uri, eligible: isCompanionCandidate(uri));
    }
  }

  bool isCompanionRedirect(Uri from, Uri target) =>
      !isMediaCompanionAccountRoute(from) &&
      (isInstance(from) || from.origin == target.origin) &&
      isCompanionCandidate(target);

  bool allowsRedirect(Uri from, Uri target) =>
      (isInstance(from) && isInstance(target)) ||
      (isCompanionRedirect(from, target) && admitsCompanion(target));

  bool isMediaHandoff(Uri from, String location) {
    final target = from.resolve(location);
    return isInstance(target)
        ? isMediaCompanionPlaybackRoute(from) &&
            isMediaCompanionPlaybackRoute(target)
        : isCompanionRedirect(from, target);
  }

  void checkCompanion(Uri uri) {
    if (!allowsCompanion(uri)) throw const InstanceRedirectRefused();
  }

  Stream<List<int>> checkedBody(Uri uri, HttpClientResponse response) {
    return response
        .transform(StreamTransformer.fromHandlers(handleData: (chunk, sink) {
      // The immutable URL was validated before opening this response.
      try {
        if (!admitsCompanion(uri)) throw const InstanceRedirectRefused();
        sink.add(chunk);
      } catch (error, stack) {
        sink.addError(error, stack);
        sink.close();
      }
    }));
  }
}

class _GatewayRequest implements HttpClientRequest {
  final GatewayHttpClient _client;
  final HttpClientRequest _delegate;
  final _DownloadMediaScope? _download;
  final HttpRequestCancellation? _cancellation;
  final _result = Completer<HttpClientResponse>();
  void Function()? _releaseCancellation;
  Future<void> _writes = Future.value();
  Future<void>? _preparing;
  _GatewayExchange? _exchange;
  int? _resolvedRevision;
  bool? _requestedRedirects;
  bool _closed = false;
  bool _aborted = false;
  bool _addingStream = false;
  bool _startedWriting = false;

  _GatewayRequest(this._client, this._delegate,
      [this._download, this._cancellation]) {
    // Observe connection failures immediately, even while session resolution is
    // pending. close()/done still expose the error to the caller.
    _delegate.done.then((response) async {
      _releaseCancellation?.call();
      try {
        final bound = _cancellableResponse(response, _cancellation);
        final exchange = _exchange;
        final result = exchange == null
            ? bound
            : await exchange.process(bound, _delegate.uri, _delegate.method,
                revision: _resolvedRevision);
        if (!_result.isCompleted) _result.complete(result);
      } catch (error, stack) {
        _fail(error, stack);
      }
    }, onError: _fail);
    // Synchronous IOSink writes may fail before callers attach to done.
    unawaited(_result.future
        .then<void>((_) {}, onError: (Object _, StackTrace __) {}));
    _releaseCancellation =
        _cancellation?.onCancel(() => abort(const HttpRequestCancelled()));
  }

  void _fail(Object error, [StackTrace? stack]) {
    _releaseCancellation?.call();
    if (!_result.isCompleted) _result.completeError(error, stack);
    _aborted = true;
    _exchange?.abortDownload(error, stack);
    _delegate.abort(error, stack);
  }

  Future<void> _prepare() => _preparing ??= () async {
        final markers = _delegate.headers[gatewayContextHeader];
        final origins = _delegate.headers[instanceOriginHeader];
        _delegate.headers.removeAll(gatewayContextHeader);
        _delegate.headers.removeAll(instanceOriginHeader);
        final download = _download;
        download?.checkInitial(method, uri);
        final companion = download != null && !download.isInstance(uri);
        final context = markers != null && markers.length == 1
            ? GatewayRequestContext.tryParse(markers.single)
            : null;
        final probe = Zone.current[GatewayHttpClient._connectionProbeKey]
            as _ConnectionProbeScope?;
        if (probe != null &&
            (context?.key != probe.account ||
                uri != probe.uri ||
                method != 'GET' ||
                followRedirects)) {
          throw const HttpException('Invalid connection probe request.');
        }
        if (markers == null && origins == null && download == null) {
          probe?.checkCurrent();
          return;
        }
        final origin = origins != null && origins.length == 1
            ? Uri.tryParse(origins.single)
            : null;
        if (!companion &&
            markers != null &&
            (context == null ||
                !context.allows(uri) ||
                (download != null && context.key != download.account?.key))) {
          throw const HttpException('Invalid gateway request context.');
        }
        if (!companion &&
            origins != null &&
            (origin == null ||
                !const {'http', 'https'}.contains(origin.scheme) ||
                origin.host.isEmpty ||
                origin.userInfo.isNotEmpty ||
                origin.hasQuery ||
                origin.hasFragment ||
                (origin.path.isNotEmpty && origin.path != '/') ||
                origin.origin != uri.origin)) {
          throw const HttpException('Invalid instance request origin.');
        }
        final original = <String, List<String>>{};
        headers.forEach((name, values) => original[name] = List.of(values));
        if (cookies.isNotEmpty) {
          original.putIfAbsent(HttpHeaders.cookieHeader, () => []).add(cookies
              .map((cookie) => '${cookie.name}=${cookie.value}')
              .join('; '));
          cookies.clear();
        }
        final exchange = _GatewayExchange(_client, companion ? null : context,
            original, followRedirects, maxRedirects, persistentConnection,
            origin: download?.instance ?? origin,
            download: download,
            probe: probe,
            cancellation: _cancellation);
        _exchange = exchange;
        _requestedRedirects = _delegate.followRedirects;
        _delegate.followRedirects = false;
        _resolvedRevision = await exchange.authenticate(_delegate);
        if (_aborted) throw const HttpException('Gateway request was aborted.');
      }();

  void _checkWriting() {
    if (_closed) throw StateError('The request is closed.');
    if (_addingStream) throw StateError('A stream is already being added.');
  }

  Future<void> _queue(FutureOr<void> Function() action) {
    if (_aborted) return Future.value();
    _writes = _writes.then((_) async {
      await _prepare();
      if (!_aborted) {
        _exchange?.probe?.checkCurrent();
        // Header mutation during the asynchronous native lookup must never
        // cause internal metadata to reach the wire.
        if (!_startedWriting) {
          if (_download != null && !_download.isInstance(uri)) {
            _exchange!.prepareCompanion(_delegate);
          }
          final marker = _delegate.headers[gatewayContextHeader];
          if (marker != null) {
            _delegate.headers.removeAll(gatewayContextHeader);
            if (_exchange == null) {
              throw const HttpException('Gateway context changed during send.');
            }
          }
        }
        _startedWriting = true;
        await action();
      }
    });
    unawaited(_writes.then<void>((_) {}, onError: _fail));
    return _writes;
  }

  @override
  void add(List<int> data) {
    _checkWriting();
    final copy = List<int>.of(data);
    _queue(() => _delegate.add(copy));
  }

  @override
  void write(Object? object) {
    _checkWriting();
    // Encode now so later encoding/header changes cannot alter queued bytes.
    add(encoding.encode(object.toString()));
  }

  @override
  void writeAll(Iterable objects, [String separator = '']) =>
      write(objects.map((object) => object.toString()).join(separator));
  @override
  void writeln([Object? object = '']) => write('$object\n');
  @override
  void writeCharCode(int charCode) => write(String.fromCharCode(charCode));
  @override
  void addError(Object error, [StackTrace? stackTrace]) {
    _checkWriting();
    _queue(() => _delegate.addError(error, stackTrace));
  }

  @override
  Future<void> addStream(Stream<List<int>> stream) {
    _checkWriting();
    _addingStream = true;
    return _queue(() => _delegate.addStream(stream))
        .whenComplete(() => _addingStream = false);
  }

  @override
  Future<void> flush() {
    _checkWriting();
    return _queue(() => _delegate.flush());
  }

  @override
  Future<HttpClientResponse> close() {
    if (!_closed) {
      _closed = true;
      _queue(() async {
        // The listener installed above performs cookie renewal and redirects.
        await _delegate.close();
      });
    }
    return done;
  }

  @override
  Future<HttpClientResponse> get done => _result.future;
  @override
  void abort([Object? exception, StackTrace? stackTrace]) {
    _aborted = true;
    _fail(exception ?? const HttpException('Gateway request was aborted.'),
        stackTrace);
  }

  @override
  Encoding get encoding => _delegate.encoding;
  @override
  set encoding(Encoding value) => _delegate.encoding = value;
  @override
  bool get persistentConnection => _delegate.persistentConnection;
  @override
  set persistentConnection(bool value) =>
      _delegate.persistentConnection = value;
  @override
  bool get followRedirects => _requestedRedirects ?? _delegate.followRedirects;
  @override
  set followRedirects(bool value) {
    if (_exchange == null) _delegate.followRedirects = value;
    _requestedRedirects = value;
  }

  @override
  int get maxRedirects => _delegate.maxRedirects;
  @override
  set maxRedirects(int value) => _delegate.maxRedirects = value;
  @override
  String get method => _delegate.method;
  @override
  Uri get uri => _delegate.uri;
  @override
  int get contentLength => _delegate.contentLength;
  @override
  set contentLength(int value) => _delegate.contentLength = value;
  @override
  bool get bufferOutput => _delegate.bufferOutput;
  @override
  set bufferOutput(bool value) => _delegate.bufferOutput = value;
  @override
  HttpHeaders get headers => _delegate.headers;
  @override
  List<Cookie> get cookies => _delegate.cookies;
  @override
  HttpConnectionInfo? get connectionInfo => _delegate.connectionInfo;
}

class _GatewayExchange {
  final _policyRevision = ReloadableHttpClient.policyRevision;
  final GatewayHttpClient client;
  final GatewayRequestContext? context;
  final Uri origin;
  final Map<String, List<String>> originalHeaders;
  final bool followRedirects;
  final int maxRedirects;
  final bool persistentConnection;
  final _DownloadMediaScope? download;
  final _ConnectionProbeScope? probe;
  final HttpRequestCancellation? cancellation;
  final redirects = <RedirectInfo>[];
  final visited = <Uri>{};
  HttpClientRequest? _downloadRedirect;
  bool _downloadAborted = false;
  String? _apiKey;
  int? _apiKeyRevision;
  int? _apiKeyIntent;
  bool _recoveredKey = false;

  bool get _isNerdVpn => context != null && isNerdVpnUrl(origin.toString());

  bool _allows(Uri target) =>
      const {'http', 'https'}.contains(target.scheme) &&
      target.userInfo.isEmpty &&
      target.origin == origin.origin;

  _GatewayExchange(this.client, this.context, this.originalHeaders,
      this.followRedirects, this.maxRedirects, this.persistentConnection,
      {Uri? origin, this.download, this.probe, this.cancellation})
      : origin = origin ?? context!.origin;

  void abortDownload(Object error, StackTrace? stack) {
    if (download == null) return;
    _downloadAborted = true;
    _downloadRedirect?.abort(error, stack);
  }

  void prepareCompanion(HttpClientRequest request) {
    final scope = download!;
    scope.checkCompanion(request.uri);
    final names = <String>[];
    request.headers.forEach((name, _) => names.add(name));
    for (final name in names) {
      request.headers.removeAll(name);
    }
    request.cookies.clear();
    request.headers.set(HttpHeaders.hostHeader, request.uri.authority);
    request.headers.set(HttpHeaders.userAgentHeader, 'Videre');
    request.headers.set(HttpHeaders.acceptEncodingHeader, 'identity');
    final suppliedRange = scope.server.customHeaders.entries
        .where((entry) => entry.key.toLowerCase() == HttpHeaders.rangeHeader)
        .map((entry) => entry.value);
    for (final entry in originalHeaders.entries) {
      if (entry.key.toLowerCase() == HttpHeaders.rangeHeader &&
          entry.value.length == 1) {
        final range = entry.value.single;
        if (RegExp(r'^bytes=[0-9]+-[0-9]*$').hasMatch(range) &&
            !suppliedRange.contains(range)) {
          request.headers.set(HttpHeaders.rangeHeader, range);
        }
      }
    }
  }

  Future<int?> authenticate(HttpClientRequest request) async {
    if (download != null && !_allows(request.uri)) {
      prepareCompanion(request);
      return null;
    }
    request.headers.removeAll(gatewayContextHeader);
    request.headers.removeAll(instanceOriginHeader);
    final context = this.context;
    if (context == null) {
      final cookies = originalHeaders.entries
          .where((entry) => entry.key.toLowerCase() == HttpHeaders.cookieHeader)
          .expand((entry) => entry.value)
          .join('; ');
      request.headers.removeAll(HttpHeaders.cookieHeader);
      if (cookies.isNotEmpty) {
        request.headers.set(HttpHeaders.cookieHeader, cookies);
      }
      return null;
    }
    if (!context.allows(request.uri)) return null;
    probe?.checkCurrent();
    final resolve = probe == null ? client._resolve : client._resolveReadOnly;
    final session = await resolve(context.encoded, request.uri);
    cancellation?.throwIfCancelled();
    probe?.checkCurrent();
    final keyOnly = probe?.keyOnly == true;
    if (session.needsSignIn && !keyOnly) {
      throw const GatewayAuthenticationRequired();
    }
    if (_isNerdVpn) {
      probe?.checkNerdVpnRevision?.call(session.apiKeyRevision);
      if (_recoveredKey &&
          (session.apiKeyIntent == null ||
              session.apiKeyIntent != _apiKeyIntent)) {
        throw const NerdVpnAccessRequired('superseded');
      }
      final manualKey = request.headers.value('X-Invidious-Token');
      final manualAccess = manualKey?.isNotEmpty == true &&
          session.apiKeyRevision == 0 &&
          const {'missing', 'signInRequired'}.contains(session.accessError);
      final key = probe?.proposedKey ?? session.apiKey;
      if (keyOnly && key == null && !manualAccess) {
        throw NerdVpnAccessRequired(session.accessError ?? 'missing');
      }
      if (session.accessError != null &&
          !manualAccess &&
          (probe == null || key == null)) {
        throw NerdVpnAccessRequired(session.accessError!);
      }
      _apiKey = key ?? manualKey;
      _apiKeyRevision = session.apiKeyRevision;
      _apiKeyIntent = session.apiKeyIntent;
      if (key != null) {
        request.headers.set('X-Invidious-Token', key);
      }
    }
    final explicitCookies = originalHeaders.entries
        .where((entry) => entry.key.toLowerCase() == HttpHeaders.cookieHeader)
        .expand((entry) => entry.value)
        .join('; ');
    final headers = mergeRequestCookies({
      if (!keyOnly && session.cookies?.isNotEmpty == true)
        'Cookie': session.cookies!
    }, explicitCookies);
    request.headers.removeAll(HttpHeaders.cookieHeader);
    final cookies = headers['Cookie'];
    if (cookies != null) request.headers.set(HttpHeaders.cookieHeader, cookies);
    return session.revision;
  }

  Future<HttpClientResponse> process(
      HttpClientResponse response, Uri uri, String method,
      {bool? follow, int? revision}) async {
    cancellation?.throwIfCancelled();
    visited.add(uri);
    final scope = download;
    final companion = scope != null && !scope.isInstance(uri);
    if (companion) {
      try {
        scope.checkCompanion(uri);
      } catch (_) {
        await response.listen(null).cancel();
        rethrow;
      }
    }
    final context = this.context;
    final discovery = context != null &&
        method == 'GET' &&
        !(follow ?? followRedirects) &&
        Zone.current[GatewayHttpClient._discoveryKey] == (context.key, uri);
    final updateSession =
        client._updateSessionFromResponse && !discovery && probe == null;
    final status = response.statusCode;
    final nerdVpnResource = _isNerdVpn &&
        !const {'/api/v1/token', '/api/v1/auth/api_key'}.contains(uri.path);
    if (updateSession && context != null && context.allows(uri)) {
      try {
        if (method == 'GET' &&
            nerdVpnResource &&
            const {401, 403, 429, 503}.contains(status)) {
          final observe =
              Zone.current[GatewayHttpClient._musicResponseHeadersKey]
                  as MusicResponseHeaderObserver?;
          observe?.call(status, uri, {
            for (final name in const [
              HttpHeaders.contentTypeHeader,
              HttpHeaders.retryAfterHeader,
            ])
              if (response.headers[name] case final values?)
                name: values.join(','),
          });
        }
        final location = response.headers.value(HttpHeaders.locationHeader);
        // An HTML redirect body describes the handoff, not a login page.
        // Native ingestion still checks Location and applies every Set-Cookie.
        final handoff = (response.isRedirect &&
                location != null &&
                scope?.isMediaHandoff(uri, location) == true) ||
            !(follow ?? followRedirects) &&
                GatewayHttpClient._isManifestHandoff(
                    context, uri, method, response, location);
        await client._ingest(context.encoded, uri,
            response.headers[HttpHeaders.setCookieHeader] ?? const [],
            statusCode: response.statusCode,
            contentType: handoff
                ? null
                : response.headers.value(HttpHeaders.contentTypeHeader),
            location: location,
            revision: revision);
      } catch (_) {
        await response.listen(null).cancel();
        rethrow;
      }
    }
    cancellation?.throwIfCancelled();
    if (updateSession &&
        context != null &&
        nerdVpnResource &&
        context.allows(uri) &&
        const {401, 403, 503}.contains(status) &&
        (response.headers.value(HttpHeaders.contentTypeHeader) ?? '')
            .toLowerCase()
            .contains('json')) {
      final inspected = await _inspectBody(response);
      final bytes = inspected.bytes;
      String? error;
      if (bytes != null) {
        try {
          final value = jsonDecode(utf8.decode(bytes));
          if (value is Map && value['error'] is String) {
            error = value['error'] as String;
          }
        } on FormatException {
          // Preserve malformed or oversized responses for the original caller.
        }
      }
      if (const {
        'credentials_required',
        'invalid_credentials',
        'access_denied',
        'unavailable'
      }.contains(error)) {
        cancellation?.throwIfCancelled();
        final recovered = await client._recover(context.encoded,
            error: error!,
            statusCode: status,
            retryAfter: response.headers.value(HttpHeaders.retryAfterHeader),
            failedKey: _apiKey,
            revision: _apiKeyRevision,
            failedIntent: _apiKeyIntent,
            retry: !_recoveredKey);
        cancellation?.throwIfCancelled();
        if (recovered.state == 'rateLimited') {
          throw NerdVpnAccessRequired('rateLimited',
              retryAt: recovered.retryAt);
        }
        if (!_recoveredKey &&
            recovered.retryAllowed &&
            const {'credentials_required', 'invalid_credentials'}
                .contains(error) &&
            (method == 'GET' || method == 'HEAD')) {
          _recoveredKey = true;
          return _send(uri, method);
        }
      }
      return _GatewayResponse(response, this, uri, method,
          body: inspected.stream);
    }
    final canRedirect = method == 'GET' ||
        method == 'HEAD' ||
        (method == 'POST' && status == HttpStatus.seeOther);
    final location = response.headers.value(HttpHeaders.locationHeader);
    if ((follow ?? followRedirects) &&
        canRedirect &&
        const {301, 302, 303, 307, 308}.contains(status) &&
        location != null) {
      if (redirects.length >= maxRedirects) {
        await response.listen(null).cancel();
        throw RedirectException(
            'Maximum HTTP redirects exceeded.', List.of(redirects));
      }
      if (companion) {
        await response.listen(null).cancel();
      } else {
        await response.drain<void>();
      }
      return redirect(uri, method, status, uri.resolve(location), false);
    }
    return _GatewayResponse(response, this, uri, method,
        body: companion ? scope.checkedBody(uri, response) : null);
  }

  Future<HttpClientResponse> redirect(
      Uri from, String method, int status, Uri target, bool followLoops) async {
    if (!const {'https', 'http'}.contains(target.scheme) ||
        target.host.isEmpty ||
        target.userInfo.isNotEmpty) {
      throw const HttpException('Invalid HTTP redirect.');
    }
    final scope = download;
    if (scope != null && redirects.length >= maxRedirects) {
      throw RedirectException(
          'Maximum HTTP redirects exceeded.', List.of(redirects));
    }
    if (!followLoops && visited.contains(target)) {
      throw RedirectException('HTTP redirect loop.', List.of(redirects));
    }
    if (scope != null) {
      if (_downloadAborted) throw const HttpException('Download was aborted.');
      if (method != 'GET' || !scope.allowsRedirect(from, target)) {
        scope.refuseCompanion(target,
            eligible:
                method == 'GET' && scope.isCompanionRedirect(from, target));
      }
    } else if (!_allows(target)) {
      throw const InstanceRedirectRefused();
    }
    final nextMethod = method == 'POST' && status == 303 ? 'GET' : method;
    redirects.add(_GatewayRedirect(status, nextMethod, target));
    return _send(target, nextMethod);
  }

  Future<HttpClientResponse> _send(Uri target, String method) async {
    if (_downloadAborted) throw const HttpException('Download was aborted.');
    if (_policyRevision != ReloadableHttpClient.policyRevision) {
      throw const HttpException('Network policy changed during the request.');
    }
    final request = await client._openUrl(method, target, cancellation);
    // Authentication can abort before close() observes the request's error.
    unawaited(
        request.done.then<void>((_) {}, onError: (Object _, StackTrace __) {}));
    request.followRedirects = false;
    request.persistentConnection = persistentConnection;
    // No supplied headers leave the protected origin. Fresh transport defaults
    // (e.g. User-Agent and Accept-Encoding) remain the HTTP client's concern.
    if (_allows(target)) {
      for (final entry in originalHeaders.entries) {
        if (!const {
          'host',
          'content-length',
          'transfer-encoding',
          'connection',
          'cookie'
        }.contains(entry.key.toLowerCase())) {
          request.headers.set(entry.key, entry.value);
        }
      }
    }
    final release = cancellation
        ?.onCancel(() => request.abort(const HttpRequestCancelled()));
    try {
      cancellation?.throwIfCancelled();
      if (download != null) _downloadRedirect = request;
      if (_downloadAborted) throw const HttpException('Download was aborted.');
      final revision = await authenticate(request);
      if (_downloadAborted) throw const HttpException('Download was aborted.');
      final response = await request.close();
      final bound = _cancellableResponse(response, cancellation);
      return process(bound, target, method, revision: revision);
    } catch (error, stack) {
      request.abort(error, stack);
      rethrow;
    } finally {
      release?.call();
    }
  }
}

HttpClientResponse _cancellableResponse(
    HttpClientResponse response, HttpRequestCancellation? cancellation) {
  if (cancellation == null) return response;
  final body = StreamController<List<int>>();
  StreamSubscription<List<int>>? input;
  var listening = false;
  Future<void>? stopInput() {
    final active = input;
    input = null;
    return active?.cancel();
  }

  final release = cancellation.onCancel(() {
    if (body.isClosed) return;
    body.addError(const HttpRequestCancelled());
    unawaited(body.close());
    // abort() stops a request until headers arrive. Once they arrive, stopping
    // this response's subscription closes the in-progress body instead.
    unawaited(listening
        ? stopInput()
        : response.listen(null, onError: (Object _) {}).cancel());
  });
  body
    ..onListen = () {
      if (cancellation.isCancelled) return;
      listening = true;
      final active = response.listen((chunk) {
        if (!body.isClosed) body.add(chunk);
      }, onError: (Object error, StackTrace stack) {
        if (!body.isClosed) body.addError(error, stack);
      }, onDone: () {
        release();
        unawaited(body.close());
      });
      // A synchronous onListen can cancel before it returns the subscription.
      if (body.isClosed) {
        unawaited(active.cancel());
      } else {
        input = active;
      }
    }
    ..onPause = () {
      input?.pause();
    }
    ..onResume = () {
      input?.resume();
    }
    ..onCancel = () {
      release();
      return stopInput();
    };
  return _GatewayResponse.withBody(response, body.stream);
}

/// Inspect at most 64 KiB, preserving every consumed chunk for callers when the
/// response is oversized. Error responses can use chunked transfer encoding.
Future<({List<int>? bytes, Stream<List<int>> stream})> _inspectBody(
    HttpClientResponse response) async {
  final iterator = StreamIterator(response);
  final chunks = <List<int>>[];
  var length = 0;
  try {
    while (await iterator.moveNext()) {
      final chunk = iterator.current;
      chunks.add(chunk);
      length += chunk.length;
      if (length > 65536) {
        Stream<List<int>> remaining() async* {
          try {
            yield* Stream.fromIterable(chunks);
            while (await iterator.moveNext()) {
              yield iterator.current;
            }
          } finally {
            await iterator.cancel();
          }
        }

        return (bytes: null, stream: remaining());
      }
    }
    final bytes = chunks.expand((chunk) => chunk).toList(growable: false);
    return (bytes: bytes, stream: Stream.value(bytes));
  } catch (_) {
    await iterator.cancel();
    rethrow;
  }
}

class _GatewayResponse extends Stream<List<int>> implements HttpClientResponse {
  final HttpClientResponse _delegate;
  final ({_GatewayExchange exchange, Uri uri, String method})? _context;
  final Stream<List<int>>? _body;
  _GatewayResponse(
      this._delegate, _GatewayExchange exchange, Uri uri, String method,
      {Stream<List<int>>? body})
      : _context = (exchange: exchange, uri: uri, method: method),
        _body = body;

  _GatewayResponse.withBody(this._delegate, this._body) : _context = null;

  @override
  StreamSubscription<List<int>> listen(void Function(List<int>)? onData,
          {Function? onError, void Function()? onDone, bool? cancelOnError}) =>
      (_body ?? _delegate).listen(onData,
          onError: onError, onDone: onDone, cancelOnError: cancelOnError);
  @override
  Future<HttpClientResponse> redirect(
      [String? method, Uri? url, bool? followLoops]) {
    final context = _context;
    if (context == null) return _delegate.redirect(method, url, followLoops);
    final location = headers.value(HttpHeaders.locationHeader);
    final target =
        url ?? (location == null ? null : context.uri.resolve(location));
    if (target == null) {
      throw const HttpException('Missing HTTP redirect target.');
    }
    return context.exchange.redirect(context.uri, method ?? context.method,
        statusCode, target, followLoops ?? false);
  }

  @override
  int get statusCode => _delegate.statusCode;
  @override
  String get reasonPhrase => _delegate.reasonPhrase;
  @override
  int get contentLength => _delegate.contentLength;
  @override
  HttpClientResponseCompressionState get compressionState =>
      _delegate.compressionState;
  @override
  bool get persistentConnection => _delegate.persistentConnection;
  @override
  bool get isRedirect => _delegate.isRedirect;
  @override
  List<RedirectInfo> get redirects {
    final context = _context;
    return context == null
        ? _delegate.redirects
        : List.unmodifiable(context.exchange.redirects);
  }

  @override
  HttpHeaders get headers => _delegate.headers;
  @override
  Future<Socket> detachSocket() => _delegate.detachSocket();
  @override
  List<Cookie> get cookies => _delegate.cookies;
  @override
  X509Certificate? get certificate => _delegate.certificate;
  @override
  HttpConnectionInfo? get connectionInfo => _delegate.connectionInfo;
}

class _GatewayRedirect implements RedirectInfo {
  @override
  final int statusCode;
  @override
  final String method;
  @override
  final Uri location;
  const _GatewayRedirect(this.statusCode, this.method, this.location);
}
