import 'package:http/http.dart' as http;

import 'native_proxy_http_client.dart';

/// No request was dispatched to the proposed redirect target.
class InstanceRedirectRefused extends http.ClientException {
  InstanceRedirectRefused(super.message);
}

/// Instance access controls may use arbitrary header names. Keep all supplied
/// headers on their original origin instead of relying on the transport's list
/// of standard credentials to strip during redirects. Instance requests also
/// refuse redirects that would leave the original origin.
class OriginScopedHttpClient extends http.BaseClient {
  final http.Client _inner;
  final bool sameOriginOnly;
  final Future<void> Function()? beforeRedirect;

  OriginScopedHttpClient(this._inner,
      {this.sameOriginOnly = false, this.beforeRedirect});

  @override
  Future<http.StreamedResponse> send(http.BaseRequest request) async {
    final inner = _inner;
    if (sameOriginOnly &&
        beforeRedirect == null &&
        inner is NativeProxyHttpClient) {
      // Preserve the native worker's single timeout for the entire chain.
      return inner.sendWithinOrigin(request);
    }
    final followRedirects = request.followRedirects;
    final maxRedirects = request.maxRedirects;
    var current = request;
    for (var redirects = 0;; redirects++) {
      current.followRedirects = false;
      final response = await _inner.send(current);
      final location = response.headers['location'];
      final status = response.statusCode;
      final canRedirect = current.method == 'GET' ||
          current.method == 'HEAD' ||
          (current.method == 'POST' && status == 303);
      if (!followRedirects ||
          !canRedirect ||
          !const {301, 302, 303, 307, 308}.contains(status) ||
          location == null) {
        return response;
      }
      // Finish each response before reusing the connection. Never replay the
      // original request body, including credentials posted to a login form.
      await response.stream.drain<void>();
      if (redirects >= maxRedirects) {
        throw http.ClientException('Maximum HTTP redirects exceeded.');
      }
      final target = current.url.resolve(location);
      if (!const {'http', 'https'}.contains(target.scheme) ||
          target.host.isEmpty ||
          target.userInfo.isNotEmpty) {
        throw InstanceRedirectRefused('Invalid HTTP redirect.');
      }
      if (sameOriginOnly && target.origin != request.url.origin) {
        throw InstanceRedirectRefused(
            'Redirects must stay on the selected Invidious instance.');
      }
      final next = http.Request(
          current.method == 'POST' ? 'GET' : current.method, target)
        ..persistentConnection = current.persistentConnection;
      if (target.origin == current.url.origin) {
        next.headers.addAll(current.headers);
        next.headers.removeWhere((name, _) => const {
              'content-length',
              'transfer-encoding',
              'host',
            }.contains(name.toLowerCase()));
      }
      // A response can arrive after the account or proxy has changed. Recheck
      // before giving the next hop the original request headers.
      if (beforeRedirect != null) await beforeRedirect!();
      current = next;
    }
  }

  @override
  void close() => _inner.close();
}
