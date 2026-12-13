import 'dart:convert';

import 'package:crypto/crypto.dart';

import '../../network/network_proxy.dart';
import '../../player/models/playback_recovery.dart';
import '../../settings/models/db/server.dart';
import '../../utils/interfaces/db.dart';
import '../../utils/sembast_sqflite_database.dart';

/// Short-lived evidence for automatic Music suggestions and speculative reads.
/// A connection can lose access to a public recording that works elsewhere.
/// The table never authorizes playback or changes a saved recording.
class MusicAvailabilityHistory {
  static final _tables = Expando<Map<String, _AvailabilityTable>>();
  static final _id = RegExp(r'^[A-Za-z0-9_-]{11}$');
  static const maximumEntries = 256;
  static const failedLifetime = Duration(minutes: 15);
  static const playedLifetime = Duration(hours: 6);

  final IDbClient _owner;
  final _AvailabilityTable _table;
  final String _scope;
  final String _profile;
  final int _proxyRevision;
  final DateTime Function() _now;

  MusicAvailabilityHistory.forConnection(IDbClient database, Server server,
      {DateTime Function()? now})
      : _owner = database,
        _profile = database.profileId,
        _proxyRevision = NetworkProxy.instance.revision,
        _table = _forProfile(database),
        _now = now ?? DateTime.now,
        _scope = _connectionScope(database, server);

  static _AvailabilityTable _forProfile(IDbClient database) {
    final identity = database is SembastSqfDb ? database.db : database;
    return (_tables[identity] ??= {})
        .putIfAbsent(database.profileId, _AvailabilityTable.new);
  }

  static void forget(IDbClient database, {Set<String>? trackIds}) {
    final table = _forProfile(database);
    table.minimumCheck = ++table.sequence;
    table.rows
        .removeWhere((key, _) => trackIds == null || trackIds.contains(key.$2));
  }

  static String _connectionScope(IDbClient database, Server server) {
    final headers = server.customHeaders.entries.toList()
      ..sort((left, right) => left.key.compareTo(right.key));
    return sha256
        .convert(utf8.encode(jsonEncode([
          database.profileId,
          server.profileId,
          server.accountId,
          server.url,
          server.gatewayEnabled,
          server.authToken,
          server.sidCookie,
          for (final entry in headers) [entry.key, entry.value],
          server.backendSelector?.toJson(),
          server.mediaCompanionOrigins,
          NetworkProxy.instance.revision,
        ])))
        .toString();
  }

  bool get _current =>
      _profile == _owner.profileId &&
      !NetworkProxy.instance.isChanging &&
      _proxyRevision == NetworkProxy.instance.revision &&
      !_owner.musicHistoryRecordingPaused;

  int beginCheck() => ++_table.sequence;

  bool recentlyPlayed(String id) => _recent(id)?.played == true;
  bool recentlyMissing(String id) => _recent(id)?.played == false;

  _Observation? _recent(String id) {
    if (!_current) return null;
    final key = (_scope, id);
    final observation = _table.rows[key];
    if (observation == null) return null;
    final age = _now().difference(observation.time);
    if (age.isNegative ||
        age >= (observation.played ? playedLifetime : failedLifetime)) {
      _table.rows.remove(key);
      return null;
    }
    return observation;
  }

  void recordFailure(String id, Object error, {required int check}) {
    if (isUnavailableMusicVideo(error)) _record(id, false, check);
  }

  void recordPlayed(String id) => _record(id, true, beginCheck());

  void _record(String id, bool played, int check) {
    if (!_current || _id.stringMatch(id) != id || check < _table.minimumCheck) {
      return;
    }
    final key = (_scope, id);
    if ((_table.rows[key]?.sequence ?? 0) > check) return;
    _table.rows.remove(key);
    _table.rows[key] = (time: _now(), sequence: check, played: played);
    if (_table.rows.length > maximumEntries) {
      _table.rows.remove(_table.rows.keys.first);
    }
  }
}

typedef _Observation = ({DateTime time, int sequence, bool played});

class _AvailabilityTable {
  final rows = <(String, String), _Observation>{};
  int sequence = 0;
  int minimumCheck = 0;
}
