import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:clipious/globals.dart';
import 'package:clipious/settings/models/db/app_logs.dart';
import 'package:clipious/settings/states/app_logs.dart';
import 'package:clipious/utils/sembast_sqflite_database.dart';

void main() {
  setUp(() async {
    TestWidgetsFlutterBinding.ensureInitialized();
    db = await SembastSqfDb.createInMemory();
  });

  tearDown(() => db.close());
  test('log insertion returns the ID used to find that entry', () async {
    final entry =
        AppLog(level: 'INFO', logger: 'test', time: DateTime.utc(2026));
    await db.insertLogs(entry);
    expect(entry.uuid, db.getAppLogs().single.uuid);
  });

  test('log selection is idempotent and copies in chronological order',
      () async {
    for (int i = 0; i < 11; i++) {
      await db.insertLogs(AppLog(
          message: i.toString(),
          level: "info",
          logger: 'test_log',
          time: DateTime.now()));
    }

    var cubit = AppLogsCubit(AppLogsState.init());
    addTearDown(cubit.close);
    expect(cubit.state.logs.isEmpty, false);

    cubit.selectLog(cubit.state.logs[10].uuid, true);
    cubit.selectLog(cubit.state.logs[10].uuid, true);
    expect(cubit.state.selected.length, 1);
    cubit.selectLog(cubit.state.logs[10].uuid, false);
    expect(cubit.state.selected.length, 0);

    cubit.selectAll();
    expect(cubit.state.selected.length, cubit.state.logs.length);

    final messenger =
        TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
    String? copied;
    messenger.setMockMethodCallHandler(SystemChannels.platform, (call) async {
      if (call.method == 'Clipboard.setData') {
        copied = call.arguments['text'] as String;
      }
      return null;
    });
    addTearDown(() =>
        messenger.setMockMethodCallHandler(SystemChannels.platform, null));
    cubit.copySelectedLogsToClipboard();
    expect(cubit.state.selected, isEmpty);
    expect(copied!.split('\n').map((line) => line.split(' - ').last.trim()),
        [for (var i = 0; i < 11; i++) '$i']);
  });
}
