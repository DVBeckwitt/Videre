import 'dart:typed_data';

import 'package:sqflite/sqflite.dart';

/// SQLite backs the same Sembast journal in Videre's UI and RSS engines.
class JournalSqliteFactory implements DatabaseFactory {
  final DatabaseFactory delegate;
  final bool independent;
  Database? connection;

  JournalSqliteFactory(this.delegate, {this.independent = false});

  @override
  Future<Database> openDatabase(String path,
      {OpenDatabaseOptions? options}) async {
    final config = options ?? OpenDatabaseOptions();
    if (independent) config.singleInstance = false;
    final configure = config.onConfigure;
    config.onConfigure = (db) async {
      await configure?.call(db);
      // Android sqflite queues both engines' statements on one native thread.
      // Leave that thread available for the writer that needs to commit.
      await db.rawQuery('PRAGMA busy_timeout = 50');
    };
    final raw = await delegate.openDatabase(path, options: config);
    connection = raw;
    return _JournalDatabase(raw);
  }

  @override
  Future<String> getDatabasesPath() => delegate.getDatabasesPath();
  @override
  Future<void> setDatabasesPath(String path) => delegate.setDatabasesPath(path);
  @override
  Future<bool> databaseExists(String path) => delegate.databaseExists(path);
  @override
  Future<void> deleteDatabase(String path) => delegate.deleteDatabase(path);
  @override
  Future<Uint8List> readDatabaseBytes(String path) =>
      delegate.readDatabaseBytes(path);
  @override
  Future<void> writeDatabaseBytes(String path, Uint8List bytes) =>
      delegate.writeDatabaseBytes(path, bytes);
}

class _JournalDatabase implements Database {
  final Database delegate;
  _JournalDatabase(this.delegate);

  @override
  Future<T> transaction<T>(Future<T> Function(Transaction txn) action,
      {bool? exclusive}) async {
    final elapsed = Stopwatch()..start();
    var delay = const Duration(milliseconds: 25);
    var entered = false;
    while (true) {
      try {
        return await delegate.transaction((txn) {
          entered = true;
          return action(txn);
        }, exclusive: exclusive);
      } on DatabaseException catch (error) {
        // A failed BEGIN has executed none of the transaction. Once entered,
        // propagate every error, including failures at COMMIT.
        final code = error.getResultCode();
        if (entered ||
            code == null ||
            (code & 0xff) != 5 ||
            elapsed.elapsed >= const Duration(seconds: 10)) {
          rethrow;
        }
        await Future<void>.delayed(delay);
        if (delay < const Duration(milliseconds: 200)) delay *= 2;
      }
    }
  }

  @override
  Future<T> readTransaction<T>(Future<T> Function(Transaction txn) action) =>
      delegate.readTransaction(action);
  @override
  Database get database => this;
  @override
  String get path => delegate.path;
  @override
  bool get isOpen => delegate.isOpen;
  @override
  Future<void> close() => delegate.close();
  @override
  Batch batch() => delegate.batch();
  @override
  Future<void> execute(String sql, [List<Object?>? arguments]) =>
      delegate.execute(sql, arguments);
  @override
  Future<int> rawInsert(String sql, [List<Object?>? arguments]) =>
      delegate.rawInsert(sql, arguments);
  @override
  Future<int> insert(String table, Map<String, Object?> values,
          {String? nullColumnHack, ConflictAlgorithm? conflictAlgorithm}) =>
      delegate.insert(table, values,
          nullColumnHack: nullColumnHack, conflictAlgorithm: conflictAlgorithm);
  @override
  Future<List<Map<String, Object?>>> query(String table,
          {bool? distinct,
          List<String>? columns,
          String? where,
          List<Object?>? whereArgs,
          String? groupBy,
          String? having,
          String? orderBy,
          int? limit,
          int? offset}) =>
      delegate.query(table,
          distinct: distinct,
          columns: columns,
          where: where,
          whereArgs: whereArgs,
          groupBy: groupBy,
          having: having,
          orderBy: orderBy,
          limit: limit,
          offset: offset);
  @override
  Future<List<Map<String, Object?>>> rawQuery(String sql,
          [List<Object?>? arguments]) =>
      delegate.rawQuery(sql, arguments);
  @override
  Future<QueryCursor> rawQueryCursor(String sql, List<Object?>? arguments,
          {int? bufferSize}) =>
      delegate.rawQueryCursor(sql, arguments, bufferSize: bufferSize);
  @override
  Future<QueryCursor> queryCursor(String table,
          {bool? distinct,
          List<String>? columns,
          String? where,
          List<Object?>? whereArgs,
          String? groupBy,
          String? having,
          String? orderBy,
          int? limit,
          int? offset,
          int? bufferSize}) =>
      delegate.queryCursor(table,
          distinct: distinct,
          columns: columns,
          where: where,
          whereArgs: whereArgs,
          groupBy: groupBy,
          having: having,
          orderBy: orderBy,
          limit: limit,
          offset: offset,
          bufferSize: bufferSize);
  @override
  Future<int> rawUpdate(String sql, [List<Object?>? arguments]) =>
      delegate.rawUpdate(sql, arguments);
  @override
  Future<int> update(String table, Map<String, Object?> values,
          {String? where,
          List<Object?>? whereArgs,
          ConflictAlgorithm? conflictAlgorithm}) =>
      delegate.update(table, values,
          where: where,
          whereArgs: whereArgs,
          conflictAlgorithm: conflictAlgorithm);
  @override
  Future<int> rawDelete(String sql, [List<Object?>? arguments]) =>
      delegate.rawDelete(sql, arguments);
  @override
  Future<int> delete(String table, {String? where, List<Object?>? whereArgs}) =>
      delegate.delete(table, where: where, whereArgs: whereArgs);
  @override
  @Deprecated('Dev only')
  Future<T> devInvokeMethod<T>(String method, [Object? arguments]) =>
      delegate.devInvokeMethod<T>(method, arguments);
  @override
  @Deprecated('Dev only')
  Future<T> devInvokeSqlMethod<T>(String method, String sql,
          [List<Object?>? arguments]) =>
      delegate.devInvokeSqlMethod<T>(method, sql, arguments);
}
