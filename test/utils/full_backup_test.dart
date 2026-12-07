import 'dart:convert';

import 'package:clipious/settings/models/db/server.dart';
import 'package:clipious/utils/full_backup.dart';
import 'package:flutter_test/flutter_test.dart';

const _password = 'synthetic backup passphrase';
const _renewalToken = 'synthetic-renewal-token';
const _server = Server(
  url: 'https://backup.example',
  id: 'synthetic-account',
  authToken: 'synthetic-api-token',
  sidCookie: 'SID=synthetic-cookie',
  customHeaders: {'X-Test-Key': 'synthetic-header-value'},
);

FullBackup _fixture() => FullBackup.fromPayload({
      'activeProfileId': 'default',
      'profiles': [
        {
          'id': 'default',
          'name': 'Synthetic profile',
          'stores': {
            'settings': [],
            'serviers': [
              {'key': _server.accountId, 'value': _server.toJson()},
            ],
          },
        },
      ],
    });

void main() {
  test('full backup authenticates and encrypts saved credentials', () async {
    final archive = _fixture().withNativeSessions([
      {
        'profileId': _server.profileId,
        'accountId': _server.accountId,
        'serverUrl': _server.url,
        'session': {'nerdVpnToken': _renewalToken},
      },
    ]);
    final encrypted = await archive.encrypt(_password);
    expect(FullBackup.isEncrypted(encrypted), isTrue);
    expect(encrypted, isNot(contains(_server.url)));
    expect(encrypted, isNot(contains(_server.authToken!)));
    expect(encrypted, isNot(contains(_server.sidCookie!)));
    expect(encrypted, isNot(contains(_server.customHeaders.values.single)));
    expect(encrypted, isNot(contains(_renewalToken)));

    final restored = await FullBackup.decrypt(encrypted, _password);
    expect(restored.accounts.single, _server);
    expect(restored.activeProfileId, archive.activeProfileId);
    expect(
        restored.nativeSessions.single.session['nerdVpnToken'], _renewalToken);

    await expectLater(
      FullBackup.decrypt(encrypted, 'a different passphrase'),
      throwsA(FullBackupError.authentication),
    );
    final envelope = jsonDecode(encrypted) as Map<String, dynamic>;
    final ciphertext = envelope['ciphertext'] as String;
    envelope['ciphertext'] = '${ciphertext[0] == 'A' ? 'B' : 'A'}'
        '${ciphertext.substring(1)}';
    await expectLater(
      FullBackup.decrypt(jsonEncode(envelope), _password),
      throwsA(FullBackupError.authentication),
    );
  });

  test('native sessions must match an archived account and URL', () {
    final archive = _fixture();
    final session = {
      'profileId': _server.profileId,
      'accountId': _server.accountId,
      'serverUrl': _server.url,
      'session': {
        'gatewayCookies': ['SID=synthetic; Secure; Path=/']
      },
    };
    expect(archive.withNativeSessions([session]).nativeSessions.single.server,
        _server);
    expect(
      () => archive.withNativeSessions([
        {...session, 'serverUrl': 'https://other.example'},
      ]),
      throwsA(FullBackupError.invalid),
    );
    expect(
      () => archive.withNativeSessions([session, session]),
      throwsA(FullBackupError.invalid),
    );
  });
}
