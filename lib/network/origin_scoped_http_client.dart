import 'package:http/http.dart' as http;

import 'media_companion.dart';
import 'native_proxy_http_client.dart';
import 'reloadable_http_client.dart';

/// No request was dispatched to the proposed redirect target.
class InstanceRedirectRefused extends http.ClientException {
  final bool videoEndpointUnavailable;

  InstanceRedirectRefused(super.message,
      {this.videoEndpointUnavailable = false});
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
    final policyRevision = ReloadableHttpClient.policyRevision;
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
      // A refused hop must reach the caller even if its body never ends.
      void discard() => response.stream.listen(null).cancel().ignore();
      if (redirects >= maxRedirects) {
        discard();
        throw http.ClientException('Maximum HTTP redirects exceeded.');
      }
      final parsed = Uri.tryParse(location);
      final target = parsed == null ? null : current.url.resolveUri(parsed);
      if (target == null ||
          !const {'http', 'https'}.contains(target.scheme) ||
          target.host.isEmpty ||
          target.userInfo.isNotEmpty) {
        discard();
        throw InstanceRedirectRefused('Invalid HTTP redirect.');
      }
      if (sameOriginOnly && target.origin != request.url.origin) {
        discard();
        // ChocolateMoo EU can permanently redirect the entire API to its main
        // homepage. Keep rejecting the hop. Only a saved playback route may
        // make a fresh request for the original public video ID.
        throw InstanceRedirectRefused(
            'Redirects must stay on the selected Invidious instance.',
            videoEndpointUnavailable: redirects == 0 &&
                status == 301 &&
                !response.headers.containsKey('retry-after') &&
                request.method == 'GET' &&
                request.url.origin == chocolateMooEuInstanceUrl &&
                request.url.path.startsWith('/api/v1/videos/') &&
                target.origin == chocolateMooInstanceUrl &&
                (target.path.isEmpty || target.path == '/') &&
                !target.hasQuery &&
                !target.hasFragment);
      }
      await response.stream.drain<void>();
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
      if (policyRevision != ReloadableHttpClient.policyRevision) {
        throw InstanceRedirectRefused(
            'Network policy changed during the request.');
      }
      current = next;
    }
  }

  @override
  void close() => _inner.close();
}
