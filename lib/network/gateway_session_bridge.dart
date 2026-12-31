import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';

import '../settings/models/db/server.dart';
import '../utils/app_storage.dart';
import 'gateway_context.dart';
import 'linux_nerdvpn_access.dart';
import 'nerdvpn_access.dart';

class GatewayAuthenticationRequired implements Exception {
  const GatewayAuthenticationRequired();

  @override
  String toString() => 'Sign in again to the protected server.';
}

class GatewayTransportUnavailable implements Exception {
  const GatewayTransportUnavailable();

  @override
  String toString() => 'The protected server session is unavailable.';
}

class GatewayResolvedSession {
  final bool enabled;
  final bool needsSignIn;
  final String? cookies;
  final int? revision;
  final String? apiKey;
  final String? accessError;
  final int? apiKeyRevision;
  final int? apiKeyIntent;

  const GatewayResolvedSession(
      {required this.enabled,
      required this.needsSignIn,
      this.cookies,
      this.revision,
      this.apiKey,
      this.accessError,
      this.apiKeyRevision,
      this.apiKeyIntent});
}

/// Cookies are request-scoped copies. The native profile store is authoritative.
class GatewaySessionBridge {
  static final instance = GatewaySessionBridge();
  final MethodChannel channel;

  GatewaySessionBridge(
      {this.channel = const MethodChannel('videre/gateway_sessions')});

  GatewayRequestContext? _backupContext(Server server) {
    if (kIsWeb ||
        defaultTargetPlatform != TargetPlatform.android &&
            !(usesLinuxStorage && NerdVpnAccess.supports(server))) {
      return null;
    }
    return GatewayRequestContext.forAccount(
        server.profileId, server.accountId, server.url);
  }

  /// For the password-encrypted backup only. The account's native store
  /// remains authoritative and no cookies are read from external browsers.
  Future<Map<String, Object?>> exportBackup(Server server) async {
    final context = _backupContext(server);
    if (context == null) return const {};
    if (usesLinuxStorage) {
      final session = await resolve(context.encoded, context.origin);
      return {if (session.apiKey != null) 'nerdVpnKey': session.apiKey};
    }
    final data =
        await channel.invokeMapMethod<String, Object?>('exportBackup', {
      'context': context.encoded,
      'serverUrl': server.url,
    });
    return data ?? const {};
  }

  Future<bool> restoreBackup(
      Server server, Map<String, Object?> session) async {
    if (session.isEmpty) return true;
    final context = _backupContext(server);
    if (context == null) return false;
    try {
      if (usesLinuxStorage) {
        final key = session['nerdVpnKey'];
        if (key is! String || !NerdVpnAccess.isValidKey(key)) return false;
        await NerdVpnAccess.instance.setKey(server, key, expectedRevision: 0);
        return session.length == 1;
      }
      return await channel.invokeMethod<bool>('restoreBackup', {
            'context': context.encoded,
            if (session.containsKey('gatewayCookies'))
              'gatewayCookies': session['gatewayCookies'],
            if (session.containsKey('nerdVpnKey'))
              'nerdVpnKey': session['nerdVpnKey'],
            if (session.containsKey('nerdVpnToken'))
              'nerdVpnToken': session['nerdVpnToken'],
          }) ==
          true;
    } on NerdVpnAccessRequired {
      return false;
    } on PlatformException {
      return false;
    } on MissingPluginException {
      return false;
    }
  }

  Future<GatewayResolvedSession> resolve(String encodedContext, Uri url,
      {bool readOnly = false}) async {
    final context = GatewayRequestContext.tryParse(encodedContext);
    if (context == null) throw const GatewayTransportUnavailable();
    if (usesLinuxStorage) {
      try {
        return await LinuxNerdVpnAccess.resolve(context, url,
            readOnly: readOnly);
      } on PlatformException {
        throw const GatewayTransportUnavailable();
      } on NerdVpnAccessRequired {
        throw const GatewayTransportUnavailable();
      }
    }
    if (!context.allows(url) ||
        kIsWeb ||
        defaultTargetPlatform != TargetPlatform.android) {
      return const GatewayResolvedSession(enabled: false, needsSignIn: false);
    }
    try {
      final value = await channel.invokeMapMethod<String, dynamic>('resolve', {
        'context': encodedContext,
        'url': url.toString(),
        if (readOnly) 'readOnly': true,
      });
      if (value == null) throw const GatewayTransportUnavailable();
      try {
        return GatewayResolvedSession(
            enabled: value['enabled'] as bool,
            needsSignIn: value['needsSignIn'] as bool,
            cookies: value['cookies'] as String?,
            revision: value['revision'] as int?,
            apiKey: value['apiKey'] as String?,
            accessError: value['accessError'] as String?,
            apiKeyRevision: value['apiKeyRevision'] as int?,
            apiKeyIntent: value['apiKeyIntent'] as int?);
      } on TypeError {
        throw const GatewayTransportUnavailable();
      }
    } on PlatformException {
      throw const GatewayTransportUnavailable();
    } on MissingPluginException {
      throw const GatewayTransportUnavailable();
    }
  }

  Future<void> ingest(String encodedContext, Uri url, List<String> setCookies,
      {required int statusCode,
      String? contentType,
      String? location,
      int? revision}) async {
    final context = GatewayRequestContext.tryParse(encodedContext);
    if (context == null) throw const GatewayTransportUnavailable();
    // Android ignores responses without a cookie jar revision.
    if (revision == null ||
        !context.allows(url) ||
        kIsWeb ||
        defaultTargetPlatform != TargetPlatform.android) {
      return;
    }
    try {
      final required = await channel.invokeMethod<bool>('ingest', {
        'context': encodedContext,
        'url': url.toString(),
        'setCookies': setCookies,
        'statusCode': statusCode,
        'contentType': contentType,
        'location': location,
        'revision': revision,
      });
      if (required == true) throw const GatewayAuthenticationRequired();
    } on PlatformException catch (error) {
      if (error.code == 'GATEWAY_AUTH_REQUIRED') {
        throw const GatewayAuthenticationRequired();
      }
      throw const GatewayTransportUnavailable();
    } on MissingPluginException {
      throw const GatewayTransportUnavailable();
    }
  }
}
