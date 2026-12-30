import 'dart:io';

import 'package:clipious/globals.dart';
import 'network/gateway_http_client.dart';
import 'network/instance_certificates.dart';
import 'network/instance_redirect_refused.dart';
import 'network/network_proxy.dart';
import 'network/reloadable_http_client.dart';

class MyHttpOverrides extends HttpOverrides {
  // A separately installed test build can use the normal app request identity.
  // Release builds omit this define and keep their package-derived identity.
  static const _buildUserAgent = String.fromEnvironment('VIDERE_USER_AGENT');

  static String get userAgent => _buildUserAgent.isNotEmpty
      ? _buildUserAgent
      : 'Videre/${packageInfo?.version ?? '0.0.0'} (${packageInfo?.packageName ?? ''})';

  @override
  HttpClient createHttpClient(SecurityContext? context) {
    HttpClient create(SecurityContext? tls, {String? origin}) {
      final client = super.createHttpClient(tls)..userAgent = userAgent;
      NetworkProxy.instance.configureClient(client,
          context: tls,
          validateDestination: origin == null
              ? null
              : (uri) {
                  if (uri.scheme != 'https' ||
                      uri.userInfo.isNotEmpty ||
                      uri.origin != origin) {
                    throw const InstanceRedirectRefused();
                  }
                });
      return client;
    }

    HttpClient? forInstance(Uri uri) {
      final tls = InstanceCertificates.instance.contextFor(uri);
      return tls == null ? null : create(tls, origin: uri.origin);
    }

    // Gateway-approved media handoffs open a fresh request and select trust
    // again. Automatic dart:io redirects stay inside their original TLS pool.
    return GatewayHttpClient(ReloadableHttpClient(() => create(context),
        createScoped: context == null ? forInstance : null));
  }
}
