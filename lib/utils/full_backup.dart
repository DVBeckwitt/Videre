import 'dart:convert';
import 'dart:isolate';
import 'dart:math';

import 'package:cryptography/cryptography.dart';

import '../settings/models/db/server.dart';
import 'backup.dart';

typedef FullBackupRestoreResult = ({
  String activeProfileId,
  Map<String, String> profileIds,
});

enum FullBackupError implements Exception {
  invalid,
  unsupported,
  authentication,
  tooLarge,
}

/// An authenticated local archive. Only the encrypted envelope goes to the
/// file picker. Instance credentials and native login material stay in memory
/// until written to the owning account's store.
class FullBackup {
  static const _format = 'videre-full-backup';
  static const _version = 1;
  static const _aad = 'videre-full-backup-v1';
  static const minimumPasswordLength = 12;
  static const maximumPasswordLength = 256;
  static const _maximumAccounts = 10000;
  static final _profileId = RegExp(r'^[a-zA-Z0-9_-]{1,128}$');

  final Map<String, Object?> payload;
  final String activeProfileId;
  final List<Server> accounts;

  FullBackup._(this.payload, this.activeProfileId, this.accounts);

  factory FullBackup.fromPayload(Map<String, Object?> payload) {
    try {
      final active = payload['activeProfileId'] as String;
      final profiles = payload['profiles'] as List;
      if (profiles.isEmpty || profiles.length > 1000) {
        throw FullBackupError.invalid;
      }

      final ids = <String>{};
      final accounts = <Server>[];
      for (final profile in profiles) {
        final id = (profile as Map)['id'] as String;
        if (!_profileId.hasMatch(id) || !ids.add(id)) {
          throw FullBackupError.invalid;
        }
        if (profile['name'] is! String ||
            (profile['name'] as String).trim().isEmpty) {
          throw FullBackupError.invalid;
        }
        final stores = profile['stores'] as Map;
        final rows = stores['serviers'] as List? ?? const [];
        if (accounts.length + rows.length > _maximumAccounts) {
          throw FullBackupError.invalid;
        }
        final accountIds = <String>{};
        for (final row in rows) {
          final record = row as Map;
          final server = Server.fromJson(
              Map<String, Object?>.from(record['value'] as Map));
          if (server.profileId != id ||
              server.accountId != record['key'] ||
              !accountIds.add(server.accountId)) {
            throw FullBackupError.invalid;
          }
          accounts.add(server);
        }
      }
      if (!ids.contains(active)) throw FullBackupError.invalid;
      final backup = FullBackup._(Map<String, Object?>.unmodifiable(payload),
          active, List<Server>.unmodifiable(accounts));
      // Validate bindings before any account or profile is written.
      backup.nativeSessions;
      return backup;
    } catch (_) {
      // Parsing errors can contain the source JSON, including credentials.
      throw FullBackupError.invalid;
    }
  }

  int get profileCount => (payload['profiles'] as List).length;

  List<({Server server, Map<String, Object?> session})> get nativeSessions {
    final rows = payload['gatewaySessions'] as List? ?? const [];
    if (rows.length > accounts.length) throw FullBackupError.invalid;
    final owners = {
      for (final account in accounts)
        (account.profileId, account.accountId, account.url): account
    };
    return [
      for (final row in rows)
        (
          server: owners.remove((
                (row as Map)['profileId'],
                row['accountId'],
                row['serverUrl']
              )) ??
              (throw FullBackupError.invalid),
          session: Map<String, Object?>.from(row['session'] as Map),
        ),
    ];
  }

  FullBackup withNativeSessions(List<Map<String, Object?>> sessions) =>
      FullBackup.fromPayload({...payload, 'gatewaySessions': sessions});

  static bool isEncrypted(String text) {
    if (text.length > UserBackup.maxBytes) return false;
    try {
      final format = jsonDecode(text);
      return format is Map && format['format'] == _format;
    } on FormatException {
      return false;
    }
  }

  Future<String> encrypt(String password) =>
      Isolate.run(() => _encrypt(payload, password));

  static Future<FullBackup> decrypt(String text, String password) =>
      Isolate.run(() => _decrypt(text, password));

  static Future<SecretKey> _key(String password, List<int> salt) =>
      Pbkdf2.hmacSha256(iterations: 600000, bits: 256)
          .deriveKeyFromPassword(password: password, nonce: salt);

  static Future<String> _encrypt(
      Map<String, Object?> payload, String password) async {
    if (password.length < minimumPasswordLength ||
        password.length > maximumPasswordLength) {
      throw FullBackupError.authentication;
    }
    final plaintext = utf8.encode(jsonEncode(payload));
    // Leave room for the Base64 expansion, nonce, tag and envelope fields.
    if (plaintext.length > UserBackup.maxBytes * 3 ~/ 4 - 512) {
      throw FullBackupError.tooLarge;
    }
    final random = Random.secure();
    final salt = List<int>.generate(16, (_) => random.nextInt(256));
    final cipher = AesGcm.with256bits();
    final box = await cipher.encrypt(
      plaintext,
      secretKey: await _key(password, salt),
      nonce: cipher.newNonce(),
      aad: utf8.encode(_aad),
    );
    return jsonEncode({
      'format': _format,
      'version': _version,
      'salt': base64Encode(salt),
      'nonce': base64Encode(box.nonce),
      'ciphertext': base64Encode(box.cipherText),
      'tag': base64Encode(box.mac.bytes),
    });
  }

  static Future<FullBackup> _decrypt(String text, String password) async {
    if (text.length > UserBackup.maxBytes) throw FullBackupError.tooLarge;
    if (password.length > maximumPasswordLength) {
      throw FullBackupError.authentication;
    }
    late final List<int> salt;
    late final SecretBox box;
    try {
      final data = jsonDecode(text) as Map;
      if (data['format'] != _format) throw FullBackupError.invalid;
      if (data['version'] != _version) throw FullBackupError.unsupported;
      List<int> bytes(String field, int length) {
        final encoded = data[field] as String;
        if (encoded.length != ((length + 2) ~/ 3) * 4) {
          throw FullBackupError.invalid;
        }
        final value = base64Decode(encoded);
        if (value.length != length) throw FullBackupError.invalid;
        return value;
      }

      salt = bytes('salt', 16);
      box = SecretBox(
        base64Decode(data['ciphertext'] as String),
        nonce: bytes('nonce', 12),
        mac: Mac(bytes('tag', 16)),
      );
    } on FullBackupError {
      rethrow;
    } catch (_) {
      throw FullBackupError.invalid;
    }
    final List<int> plaintext;
    try {
      plaintext = await AesGcm.with256bits().decrypt(
        box,
        secretKey: await _key(password, salt),
        aad: utf8.encode(_aad),
      );
    } on SecretBoxAuthenticationError {
      throw FullBackupError.authentication;
    }
    try {
      return FullBackup.fromPayload(
          Map<String, Object?>.from(jsonDecode(utf8.decode(plaintext)) as Map));
    } catch (_) {
      throw FullBackupError.invalid;
    }
  }
}
