import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:clipious/network/instance_certificates.dart';
import 'package:clipious/network/nerdvpn_origin.dart';
import 'package:clipious/network/network_proxy.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  const channel = MethodChannel('videre/proxy');
  const files = MethodChannel('videre/files');
  const origin = 'https://private.example:8443';
  final pem =
      File('test/network/fixtures/instance-cert.pem').readAsStringSync();
  final expired = File(
          'submodules/flutter/packages/flutter_tools/test/data/asset_test/tls_cert/dummy-cert.pem')
      .readAsStringSync();
  final certificates = InstanceCertificates.instance;
  final proxy = NetworkProxy.instance;
  final messenger =
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
  final saved = <String, String>{};

  setUp(() async {
    saved.clear();
    messenger.setMockMethodCallHandler(channel, (call) async {
      if (call.method == 'getInstanceCertificates') return saved;
      if (call.method != 'validateInstanceCertificate' &&
          call.method != 'setInstanceCertificate') {
        throw MissingPluginException(call.method);
      }
      final key = call.arguments['origin'] as String;
      final value = call.arguments['certificate'] as String?;
      if (value != null &&
          InstanceCertificates.fingerprint(value) ==
              InstanceCertificates.fingerprint(expired)) {
        throw PlatformException(code: 'PROXY_CONFIGURATION');
      }
      if (call.method == 'validateInstanceCertificate') {
        expect(value, isNotNull);
        return null;
      }
      if (value == null) {
        saved.remove(key);
      } else {
        saved[key] = value;
      }
      return saved;
    });
    await certificates.initialize();
  });

  tearDown(() {
    messenger.setMockMethodCallHandler(channel, null);
    messenger.setMockMethodCallHandler(files, null);
  });

  test('only canonical HTTPS instance origins can receive private trust',
      () async {
    expect(
        InstanceCertificates.originFor('https://PRIVATE.Example:443/sub/path/'),
        'https://private.example');
    expect(InstanceCertificates.originFor('https://[::1]:8443/'),
        'https://[::1]:8443');
    for (final url in [
      'http://private.example',
      'https://private.example:0',
      'https://private.example:65536',
      'https://user@private.example',
      'https://private.example.',
      'https://private.example?query',
      'https://private.example#fragment',
      'https://invidious.nerdvpn.de',
      'https://$nerdVpnOnionHost',
      'https://m.youtube.com',
      'https://i.ytimg.com',
    ]) {
      expect(InstanceCertificates.originFor(url), isNull, reason: url);
      await expectLater(
          certificates.setCertificate(url, pem), throwsFormatException);
    }
    await expectLater(certificates.setCertificate('$origin/path', pem),
        throwsFormatException);
    expect(saved, isEmpty);
  });

  test('a DER file and pasted PEM have the same SHA-256 fingerprint', () async {
    final der = base64Decode(const LineSplitter()
        .convert(pem)
        .where((line) => !line.startsWith('-'))
        .join());
    messenger.setMockMethodCallHandler(files, (call) async => der);
    final picked = await certificates.pickCertificate();
    const expected =
        '38:B3:07:96:40:B0:81:DA:6F:E7:D1:49:25:4F:34:1D:C5:00:16:7E:A4:C4:2D:B1:EF:B1:E7:B0:51:96:46:97';
    expect(InstanceCertificates.fingerprint(picked!), expected);
    expect(InstanceCertificates.fingerprint(pem), expected);
    for (final invalid in [
      '',
      '-----BEGIN PRIVATE KEY-----',
      '$pem$pem',
      '$pem\nprivate key',
      '-----BEGIN CERTIFICATE-----\nMAA=\n-----END CERTIFICATE-----',
      'x' * 65537
    ]) {
      expect(() => InstanceCertificates.fingerprint(invalid),
          throwsFormatException);
      await expectLater(
          certificates.setCertificate(origin, invalid), throwsFormatException);
    }
    expect(saved, isEmpty);
  });

  test('Linux validates, persists and revokes trust only for the chosen origin',
      () async {
    const validation = MethodChannel('videre/instance_certificate');
    const paths = MethodChannel('plugins.flutter.io/path_provider');
    final directory = await Directory.systemTemp.createTemp('videre-cert-');
    debugDefaultTargetPlatformOverride = TargetPlatform.linux;
    addTearDown(() async {
      debugDefaultTargetPlatformOverride = null;
      messenger.setMockMethodCallHandler(validation, null);
      messenger.setMockMethodCallHandler(paths, null);
      await directory.delete(recursive: true);
    });
    messenger.setMockMethodCallHandler(paths, (call) async {
      expect(call.method, 'getApplicationSupportDirectory');
      return directory.path;
    });
    final der = base64Decode(const LineSplitter()
        .convert(pem)
        .where((line) => !line.startsWith('-'))
        .join());
    var validations = 0;
    messenger.setMockMethodCallHandler(validation, (call) async {
      expect(call.method, 'validate');
      validations++;
      return listEquals(call.arguments as Uint8List, der);
    });
    await certificates.initialize();
    expect(certificates.origins, isEmpty);
    await certificates.setCertificate(origin, pem);
    expect(validations, 1);
    expect(saved, isEmpty);
    await certificates.initialize();
    expect(validations, 2);
    expect(certificates.origins, [origin]);
    final trusted = certificates.contextFor(Uri.parse(origin));
    expect(trusted, isNotNull);
    expect(
        certificates.contextFor(Uri.parse('https://private.example')), isNull);
    final revision = proxy.revision;
    await expectLater(
        certificates.setCertificate(origin, expired), throwsFormatException);
    expect(proxy.revision, revision);
    expect(certificates.contextFor(Uri.parse(origin)), same(trusted));
    await certificates.setCertificate(origin, null);
    await certificates.initialize();
    expect(certificates.origins, isEmpty);
    expect(certificates.contextFor(Uri.parse(origin)), isNull);
  });

  test('startup isolates invalid entries and scopes trust to one host and port',
      () async {
    saved.addAll({
      origin: pem,
      'https://invalid.example': 'corrupt',
      'https://invidious.nerdvpn.de': pem
    });
    await certificates.initialize();
    expect(certificates.origins, [origin]);
    expect(certificates.contextFor(Uri.parse('$origin/videos?q=a')), isNotNull);
    for (final url in [
      'https://private.example',
      'https://sub.private.example:8443',
      'https://user@private.example:8443',
      'http://private.example:8443'
    ]) {
      expect(certificates.contextFor(Uri.parse(url)), isNull, reason: url);
    }
    await certificates.setCertificate(origin, null);
    expect(saved, isNot(contains(origin)));
    expect(certificates.contextFor(Uri.parse(origin)), isNull);
  });

  test('a trust change waits for consumers and serializes concurrent writes',
      () async {
    final stopping = Completer<void>();
    final stopped = Completer<void>();
    Future<void> stop() {
      stopping.complete();
      return stopped.future;
    }

    proxy.addBeforeApply(stop);
    addTearDown(() => proxy.removeBeforeApply(stop));
    final pending = certificates.setCertificate(origin, pem);
    await stopping.future;
    expect(proxy.isChanging, isTrue);
    expect(saved, isEmpty);
    await expectLater(
        certificates.setCertificate(origin, null), throwsStateError);
    stopped.complete();
    await pending;
    expect(saved, contains(origin));
    expect(proxy.isChanging, isFalse);
  });

  test('rejecting an expired replacement leaves playback and downloads active',
      () async {
    await certificates.setCertificate(origin, pem);
    final before = certificates.contextFor(Uri.parse(origin));
    final revision = proxy.revision;
    var stops = 0;
    Future<void> stop() async {
      stops++;
    }

    proxy.addBeforeApply(stop);
    addTearDown(() => proxy.removeBeforeApply(stop));

    await expectLater(certificates.setCertificate(origin, expired),
        throwsA(isA<PlatformException>()));
    expect(stops, 0);
    expect(proxy.revision, revision);
    expect(certificates.contextFor(Uri.parse(origin)), same(before));
  });

  test('pending validation cannot overwrite a newer network policy', () async {
    final validating = Completer<void>();
    final validated = Completer<void>();
    messenger.setMockMethodCallHandler(channel, (call) async {
      expect(call.method, 'validateInstanceCertificate');
      expect(call.arguments['origin'], origin);
      validating.complete();
      await validated.future;
      return null;
    });
    final pending = certificates.setCertificate(origin, pem);
    await validating.future;
    expect(proxy.isChanging, isFalse);
    await expectLater(
        certificates.setCertificate(origin, null), throwsStateError);
    await proxy.changeCertificates(() async {});
    validated.complete();
    await expectLater(pending, throwsStateError);
    expect(certificates.origins, isEmpty);
  });

  test('a lost save response never leaves stale trust after revocation',
      () async {
    await certificates.setCertificate(origin, pem);
    messenger.setMockMethodCallHandler(channel, (call) async {
      if (call.method == 'getInstanceCertificates') return <String, String>{};
      throw PlatformException(code: 'reply_lost');
    });
    await expectLater(certificates.setCertificate(origin, null),
        throwsA(isA<PlatformException>()));
    expect(certificates.origins, isEmpty);
    expect(proxy.isChanging, isFalse);
  });
}
