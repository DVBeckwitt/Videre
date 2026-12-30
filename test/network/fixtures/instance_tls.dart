import 'dart:io';

import 'package:clipious/network/instance_certificates.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';

const _certificate = 'test/network/fixtures/instance-cert.pem';

SecurityContext instanceTestTls() => SecurityContext()
  ..useCertificateChain(_certificate)
  ..usePrivateKey(
      'submodules/flutter/packages/flutter_tools/test/data/asset_test/tls_cert/dummy-key.pem');

Future<void> trustFixtureOrigin(Uri? uri) async {
  const channel = MethodChannel('videre/proxy');
  final messenger =
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
  if (uri != null) addTearDown(() => trustFixtureOrigin(null));
  messenger.setMockMethodCallHandler(channel, (call) async {
    expect(call.method, 'getInstanceCertificates');
    return {if (uri != null) uri.origin: File(_certificate).readAsStringSync()};
  });
  try {
    await InstanceCertificates.instance.initialize();
  } finally {
    messenger.setMockMethodCallHandler(channel, null);
  }
}
