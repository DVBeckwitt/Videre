import 'dart:convert';

import '../../settings/models/db/settings.dart';
import '../../utils/interfaces/db.dart';

/// A profile's Discover genres, including hidden genres in their saved positions.
class MusicGenrePreferences {
  static const settingName = 'music-discover-genre-layout-v1';

  final List<String> order;
  final Set<String> hidden;
  final bool hasCustomOrder;

  MusicGenrePreferences._(Iterable<String> order, Iterable<String> hidden,
      {required this.hasCustomOrder})
      : order = List.unmodifiable(order),
        hidden = Set.unmodifiable(hidden);

  factory MusicGenrePreferences.read(IDbClient owner, List<String> catalog) {
    final saved = owner.getSettings(settingName)?.value;
    Map<dynamic, dynamic> settings = const {};
    if (saved != null) {
      try {
        final decoded = jsonDecode(saved);
        if (decoded is Map) settings = decoded;
      } on FormatException {
        // A malformed optional layout falls back to the available catalog.
      }
    }
    final available = catalog.toSet();
    Iterable<String> known(String key) => switch (settings[key]) {
          final List values =>
            values.whereType<String>().where(available.contains),
          _ => const [],
        };
    final ordered = known('order').toSet();
    return MusicGenrePreferences._(
      {...ordered, ...available},
      known('hidden'),
      hasCustomOrder: ordered.isNotEmpty,
    );
  }

  List<String> get visible =>
      order.where((id) => !hidden.contains(id)).toList();

  MusicGenrePreferences withOrder(List<String> ids) =>
      MusicGenrePreferences._(ids, hidden, hasCustomOrder: true);

  MusicGenrePreferences withVisibility(String genre, bool show) {
    final next = Set.of(hidden);
    if (show) {
      next.remove(genre);
    } else {
      next.add(genre);
    }
    return MusicGenrePreferences._(order, next, hasCustomOrder: hasCustomOrder);
  }

  Future<void> save(IDbClient owner) => owner.saveSetting(SettingsValue(
        settingName,
        jsonEncode({
          if (hasCustomOrder) 'order': order,
          'hidden': hidden.toList(),
        }),
      ));
}
