import 'dart:async';
import 'dart:convert';

import '../utils/linux_secret_store.dart';
import 'gateway_context.dart';
import 'gateway_session_bridge.dart';
import 'nerdvpn_access.dart';

/// Manual keys only. The context key binds the profile, account and origin.
/// Serialize updates so a delayed verification cannot undo a later sign-out.
abstract final class LinuxNerdVpnAccess {
  static const _store = LinuxSecretStore.gateway;
  static final _pending = <String, Future<void>>{};

  static Future<T> _withRecord<T>(GatewayRequestContext context,
      FutureOr<T> Function(_Record record) action) async {
    if (!NerdVpnAccess.supportsUrl(context.origin.origin)) {
      throw const NerdVpnAccessRequired('unavailable');
    }
    final previous = _pending[context.key];
    final gate = Completer<void>();
    _pending[context.key] = gate.future;
    try {
      if (previous != null) await previous;
      final data = await _store.read(context.key, context.origin.origin);
      final record = data == null ? const _Record() : _Record.decode(data);
      return await action(record);
    } finally {
      gate.complete();
      if (identical(_pending[context.key], gate.future)) {
        _pending.remove(context.key);
      }
    }
  }

  static Future<GatewayResolvedSession> resolve(
      GatewayRequestContext context, Uri target,
      {required bool readOnly}) async {
    if (!context.allows(target) ||
        !isNerdVpnUrl(target.toString()) ||
        const {'/api/v1/token', '/api/v1/auth/api_key'}.contains(target.path)) {
      return const GatewayResolvedSession(enabled: false, needsSignIn: false);
    }
    return _withRecord(context, (record) {
      final key = readOnly || record.state == 'ready' ? record.key : null;
      return GatewayResolvedSession(
          enabled: false,
          needsSignIn: false,
          apiKey: key,
          apiKeyRevision: record.revision,
          apiKeyIntent: record.intent,
          accessError: key == null ? record.state : null);
    });
  }

  static Future<NerdVpnAccessStatus> call(
      String method, Map<String, dynamic> arguments) async {
    final context =
        GatewayRequestContext.tryParse(arguments['context'] as String);
    if (context == null) throw const NerdVpnAccessRequired('unavailable');
    return _withRecord(context, (old) async {
      if (arguments['expectedRevision'] != null &&
              arguments['expectedRevision'] != old.revision ||
          arguments['expectedAuthIntent'] != null &&
              arguments['expectedAuthIntent'] != old.intent) {
        throw const NerdVpnAccessRequired('superseded');
      }

      Future<NerdVpnAccessStatus> save(String state, String? key,
          {bool changed = false}) async {
        final next = _Record(
            state: state,
            key: key,
            revision: old.revision + 1,
            intent: old.intent + (changed ? 1 : 0));
        await _store.write(context.key, context.origin.origin, next.encode());
        return next.status();
      }

      switch (method) {
        case 'status':
        case 'check':
          return old.status();
        case 'setKey':
        case 'replaceKey':
          final key = arguments['key'];
          if (key is! String || !NerdVpnAccess.isValidKey(key)) {
            throw const NerdVpnAccessRequired('unavailable');
          }
          return save('ready', key.trim(), changed: true);
        case 'markKeyChecked':
          if (old.key == null) throw const NerdVpnAccessRequired('superseded');
          if (old.state == 'ready') return old.status();
          return save('ready', old.key);
        case 'clear':
          // Retain the revision only, preventing stale legacy headers and
          // delayed restore operations from reinstating a revoked key.
          return save('missing', null, changed: true);
        case 'recover':
          if (old.key == null ||
              arguments['revision'] != old.revision ||
              arguments['failedIntent'] != old.intent ||
              arguments['failedKey'] != old.key) {
            return old.status();
          }
          final error = arguments['error'];
          final status = arguments['statusCode'];
          if (status == 401 &&
              const {'credentials_required', 'invalid_credentials'}
                  .contains(error)) {
            return save('signInRequired', null, changed: true);
          }
          if (status == 403 && error == 'access_denied') {
            return save('denied', old.key);
          }
          if (status == 503 && error == 'unavailable') {
            return old.status(state: 'unavailable');
          }
          return old.status();
        default:
          throw const NerdVpnAccessRequired('unavailable');
      }
    });
  }
}

class _Record {
  final String state;
  final String? key;
  final int revision;
  final int intent;

  const _Record({
    this.state = 'missing',
    this.key,
    this.revision = 0,
    this.intent = 0,
  });

  factory _Record.decode(String data) {
    try {
      if (jsonDecode(data)
          case {
            'state': String state,
            'revision': int revision,
            'intent': int intent,
            'key': final key,
          }) {
        if (revision > 0 && intent > 0 && intent <= revision) {
          if (const {'missing', 'signInRequired'}.contains(state) &&
              key == null) {
            return _Record(state: state, revision: revision, intent: intent);
          }
          if (const {'ready', 'denied'}.contains(state) &&
              key is String &&
              key == key.trim() &&
              NerdVpnAccess.isValidKey(key)) {
            return _Record(
                state: state, key: key, revision: revision, intent: intent);
          }
        }
      }
    } on FormatException {
      throw const NerdVpnAccessRequired('unavailable');
    }
    throw const NerdVpnAccessRequired('unavailable');
  }

  String encode() => jsonEncode({
        'state': state,
        'key': key,
        'revision': revision,
        'intent': intent,
      });

  NerdVpnAccessStatus status({String? state}) =>
      NerdVpnAccessStatus(state ?? this.state,
          revision: revision,
          apiKeyIntent: intent,
          authIntent: intent,
          hasKey: key != null);
}
