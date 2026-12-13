import 'dart:collection';
import 'dart:convert';

import 'package:crypto/crypto.dart';

import '../../recommendations/subscription_revision.dart';
import '../../settings/models/db/server.dart';
import '../../utils/interfaces/db.dart';
import '../models/subscription.dart';

/// Reuses the profile's existing recommendation membership record on upgrade.
abstract final class SubscriptionRosterCache {
  static const maximumAge = Duration(days: 1);
  static const _maxLength = 160000;
  static final _channelId = RegExp(r'^UC[A-Za-z0-9_-]{22}$');

  static String _connection(Server server) => sha256
      .convert(utf8.encode(jsonEncode([
        server.url,
        server.authToken,
        server.sidCookie,
        server.gatewayEnabled,
        SplayTreeMap<String, String>.of(server.customHeaders),
        server.backendSelector?.toJson(),
      ])))
      .toString();

  static ({
    Map<String, String> channels,
    bool complete,
    DateTime at,
    DateTime? expires
  })? read(IDbClient database, Server server) {
    try {
      final text =
          database.getSettings(subscriptionRecommendationCacheSetting)?.value;
      if (database.profileId != server.profileId ||
          subscriptionCredentialsChanging(database.profileId) ||
          text == null ||
          text.length > _maxLength) {
        return null;
      }
      final data = jsonDecode(text);
      if (data is! Map ||
          data['account'] != server.accountId ||
          data['origin'] != Uri.parse(server.url).origin ||
          data['at'] is! int ||
          data['channels'] is! Map) {
        return null;
      }
      // Older records were retired by the existing login and follow change
      // flows. New records also verify the complete saved connection directly.
      if (data.containsKey('connection') &&
          data['connection'] != _connection(server)) {
        return null;
      }
      final channels = <String, String>{};
      for (final entry in (data['channels'] as Map).entries) {
        if (entry.key is! String ||
            !_channelId.hasMatch(entry.key) ||
            entry.value is! String ||
            (entry.value as String).length > 320) {
          return null;
        }
        channels[entry.key] = entry.value;
      }
      return (
        channels: channels,
        complete: data['complete'] == true,
        at: DateTime.fromMillisecondsSinceEpoch(data['at']),
        expires: data['expires'] == null
            ? null
            : DateTime.fromMillisecondsSinceEpoch(data['expires'] as int),
      );
    } on Object {
      return null;
    }
  }

  static Map<String, String> channelNames(Iterable<Subscription> rows) => {
        for (final row in rows)
          if (_channelId.hasMatch(row.authorId))
            row.authorId:
                String.fromCharCodes(row.author.trim().runes.take(150)),
      };

  static Future<void> write(IDbClient database, Server server,
      Map<String, String> channels, DateTime at,
      {Duration? maxAge}) async {
    try {
      if (database.profileId != server.profileId ||
          subscriptionCredentialsChanging(database.profileId)) {
        return;
      }
      final text = jsonEncode({
        'account': server.accountId,
        'origin': Uri.parse(server.url).origin,
        'connection': _connection(server),
        'at': at.millisecondsSinceEpoch,
        if (maxAge != null) 'expires': at.add(maxAge).millisecondsSinceEpoch,
        'channels': channels,
        'complete': true,
      });
      if (text.length <= _maxLength) {
        await writeSubscriptionRecommendationCache(database, text);
      }
    } on Object {
      // A storage failure cannot hide a usable live follow list.
    }
  }
}
