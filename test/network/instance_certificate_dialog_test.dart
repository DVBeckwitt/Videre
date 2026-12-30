import 'dart:convert';
import 'dart:io';

import 'package:clipious/globals.dart';
import 'package:clipious/l10n/generated/app_localizations.dart';
import 'package:clipious/network/instance_certificates.dart';
import 'package:clipious/settings/states/add_server.dart';
import 'package:clipious/settings/views/components/instance_certificate_dialog.dart';
import 'package:clipious/settings/views/screens/add_server.dart';
import 'package:clipious/settings/views/tv/screens/add_server.dart';
import 'package:clipious/utils/sembast_sqflite_database.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_bloc/flutter_bloc.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  const proxy = MethodChannel('videre/proxy');
  const files = MethodChannel('videre/files');
  const origin = 'https://music-instance.example:8443';
  final pem =
      File('test/network/fixtures/instance-cert.pem').readAsStringSync();
  final certificates = InstanceCertificates.instance;
  final messenger =
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
  final saved = <String, String>{};
  late String clipboard;
  late bool failSave;

  setUp(() async {
    clipboard = pem;
    failSave = false;
    messenger.setMockMethodCallHandler(proxy, (call) async {
      if (call.method == 'getInstanceCertificates') return saved;
      if (call.method == 'validateInstanceCertificate') {
        expect(call.arguments['origin'], origin);
        expect(call.arguments['certificate'], isA<String>());
        return null;
      }
      if (call.method == 'setInstanceCertificate') {
        if (failSave) {
          throw PlatformException(code: 'write_error', message: pem);
        }
        final address = call.arguments['origin'] as String;
        final value = call.arguments['certificate'] as String?;
        if (value == null) {
          saved.remove(address);
        } else {
          saved[address] = value;
        }
        return saved;
      }
      throw MissingPluginException(call.method);
    });
    messenger.setMockMethodCallHandler(files, (call) async {
      expect(call.method, 'openCertificate');
      return utf8.encode(pem);
    });
    messenger.setMockMethodCallHandler(
        SystemChannels.platform,
        (call) async =>
            call.method == 'Clipboard.getData' ? {'text': clipboard} : null);
    await certificates.initialize();
  });

  tearDown(() async {
    saved.clear();
    await certificates.initialize();
    messenger.setMockMethodCallHandler(proxy, null);
    messenger.setMockMethodCallHandler(files, null);
    messenger.setMockMethodCallHandler(SystemChannels.platform, null);
  });

  Future<void> tap(WidgetTester tester, String label) async {
    final button = find.text(label);
    await tester.ensureVisible(button);
    await tester.tap(button);
    await tester.pumpAndSettle();
  }

  Future<AddServerCubit> showSetup(WidgetTester tester,
      {bool tv = false}) async {
    db = (await tester.runAsync(() => SembastSqfDb.createInMemory()))!;
    addTearDown(() => db.close());
    await tester.pumpWidget(MaterialApp(
      localizationsDelegates: AppLocalizations.localizationsDelegates,
      supportedLocales: AppLocalizations.supportedLocales,
      home: tv ? const TvAddServerScreen() : const AddServerScreen(),
    ));
    await tester.pumpAndSettle();
    return tester.element(find.byType(FilledButton)).read<AddServerCubit>();
  }

  Future<AddServerCubit> openCertificate(WidgetTester tester,
      {bool tv = false}) async {
    final cubit = await showSetup(tester, tv: tv);
    cubit.urlController.text = 'http://music-instance.example:8443';
    await tester.pumpAndSettle();
    await tap(tester, 'Advanced Configuration');
    expect(find.text('Instance certificate'), findsNothing);
    cubit.urlController.text = '$origin/invidious';
    await tester.pumpAndSettle();
    await tap(tester, 'Instance certificate');
    expect(
        find.descendant(
            of: find.byType(AlertDialog), matching: find.text(origin)),
        findsOneWidget);
    return cubit;
  }

  testWidgets(
      'setup confirms the certificate fingerprint and exact HTTPS origin before saving',
      (tester) async {
    await openCertificate(tester);
    await tap(tester, 'Choose certificate file');
    expect(find.text(InstanceCertificates.fingerprint(pem)), findsOneWidget);
    expect(find.textContaining('all profiles'), findsOneWidget);
    expect(saved, isEmpty);
    await tap(tester, 'Trust certificate');
    expect(saved.keys, [origin]);
    expect(certificates.fingerprintFor(origin),
        InstanceCertificates.fingerprint(pem));
    expect(find.byType(AlertDialog), findsNothing);
  });

  testWidgets('TV paste is explicit and cancel leaves trust unchanged',
      (tester) async {
    await openCertificate(tester, tv: true);
    await tester.sendKeyEvent(LogicalKeyboardKey.arrowDown);
    await tester.pumpAndSettle();
    await tester.sendKeyEvent(LogicalKeyboardKey.select);
    await tester.pumpAndSettle();
    expect(find.text('Trust certificate'), findsOneWidget);
    expect(find.text(InstanceCertificates.fingerprint(pem)), findsOneWidget);
    await tester.sendKeyEvent(LogicalKeyboardKey.select);
    await tester.pumpAndSettle();
    expect(saved, isEmpty);
    expect(find.byType(AlertDialog), findsNothing);
  });

  testWidgets(
      'replacement only updates the selected HTTPS port after confirmation',
      (tester) async {
    const neighbor = 'https://music-instance.example';
    final previous = File(
            'submodules/flutter/packages/flutter_tools/test/data/asset_test/tls_cert/dummy-cert.pem')
        .readAsStringSync();
    saved.addAll({origin: previous, neighbor: previous});
    await certificates.initialize();
    await openCertificate(tester);
    expect(
        find.text(InstanceCertificates.fingerprint(previous)), findsOneWidget);
    await tap(tester, 'Paste certificate');
    expect(find.text(InstanceCertificates.fingerprint(pem)), findsOneWidget);
    expect(saved[origin], previous);
    await tap(tester, 'Replace certificate');
    expect(certificates.fingerprintFor(origin),
        InstanceCertificates.fingerprint(pem));
    expect(saved[neighbor], previous);
  });

  testWidgets('certificate actions stay above the floating player',
      (tester) async {
    await tester.pumpWidget(MaterialApp(
      localizationsDelegates: AppLocalizations.localizationsDelegates,
      supportedLocales: AppLocalizations.supportedLocales,
      home: Stack(children: [
        Navigator(
            onGenerateRoute: (_) => MaterialPageRoute<void>(
                builder: (context) => Scaffold(
                    body: TextButton(
                        onPressed: () =>
                            showInstanceCertificate(context, origin),
                        child: const Text('Open'))))),
        const Positioned(
            bottom: 0,
            right: 0,
            width: 400,
            height: 180,
            child: AbsorbPointer()),
      ]),
    ));
    await tap(tester, 'Open');
    await tap(tester, 'Paste certificate');
    expect(find.text('Trust certificate').hitTestable(), findsOneWidget);
    await tap(tester, 'Trust certificate');
    expect(saved.keys, [origin]);
  });

  testWidgets('a stale setup dialog cannot save trust for an edited address',
      (tester) async {
    final cubit = await openCertificate(tester);
    await tap(tester, 'Paste certificate');
    cubit.urlController.text = 'https://other.example';
    await tester.pumpAndSettle();
    await tap(tester, 'Trust certificate');
    expect(saved, isEmpty);
    expect(find.textContaining('Reopen this dialog'), findsOneWidget);
  });

  testWidgets(
      'malformed input and failed saves keep private details out of the dialog',
      (tester) async {
    await openCertificate(tester);
    clipboard = 'private clipboard contents';
    await tap(tester, 'Paste certificate');
    expect(find.textContaining('Could not read a certificate'), findsOneWidget);
    expect(find.textContaining(clipboard), findsNothing);
    expect(find.text('Trust certificate'), findsNothing);
    clipboard = pem;
    await tap(tester, 'Paste certificate');
    failSave = true;
    await tap(tester, 'Trust certificate');
    expect(find.textContaining('Could not update the certificate'),
        findsOneWidget);
    expect(find.textContaining(pem), findsNothing);
    expect(saved, isEmpty);
  });

  testWidgets('removal requires confirmation and works without a saved account',
      (tester) async {
    saved[origin] = pem;
    await certificates.initialize();
    await showSetup(tester);
    await tap(tester, 'Advanced Configuration');
    await tap(tester, 'Instance certificates');
    await tap(tester, origin);
    await tap(tester, 'Paste certificate');
    expect(find.textContaining('already trusted'), findsOneWidget);
    await tap(tester, 'Remove certificate');
    expect(saved.keys, [origin]);
    expect(find.text(InstanceCertificates.fingerprint(pem)), findsOneWidget);
    await tap(tester, 'Remove certificate');
    expect(saved, isEmpty);
    expect(find.textContaining('No certificates added'), findsOneWidget);
  });
}
