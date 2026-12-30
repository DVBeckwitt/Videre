/// Display freshness is independent of whether a stream can still be opened.
/// Check this when a shelf is revisited, never on a periodic timer.
const recommendationRefreshAge = Duration(hours: 6);

bool recommendationsDue(DateTime? lastRefresh, DateTime now) =>
    lastRefresh == null ||
    now.isBefore(lastRefresh) ||
    now.difference(lastRefresh) >= recommendationRefreshAge;

/// Both inputs must already satisfy the current profile and visibility rules.
/// Absence from a new ranking alone is not evidence that a card is ineligible.
/// Keep the latest metadata for matching IDs, and fill gaps before rotating.
List<T> stableRecommendations<T>({
  required Iterable<T> previous,
  required Iterable<T> incoming,
  required String Function(T) id,
  required int limit,
  bool rotate = false,
  int rotation = 0,
  Map<String, int>? generations,
}) {
  if (limit <= 0) return [];
  final kept = <String, T>{};
  for (final item in previous) {
    kept.putIfAbsent(id(item), () => item);
    if (kept.length == limit) break;
  }
  final ranked = <String, T>{};
  for (final item in incoming) {
    ranked.putIfAbsent(id(item), () => item);
  }
  final keys = kept.keys.toList();
  final newcomers = ranked.keys.where((key) => !kept.containsKey(key));
  final additions = newcomers.iterator;
  while (keys.length < limit && additions.moveNext()) {
    keys.add(additions.current);
  }
  if (rotate && kept.length == limit) {
    final preferred = ranked.keys.take(limit).toSet();
    // Favor the highest-ranked newcomers while leaving surviving cards in
    // their existing slots, including when a fresh page has no overlap.
    final budget = limit < 4 ? 1 : limit ~/ 4;
    final slots = [
      for (var i = 0; i < keys.length; i++)
        if (!preferred.contains(keys[i])) i,
    ];
    final count = slots.length < budget ? slots.length : budget;
    final List<int> selected;
    if (generations != null) {
      int age(int slot) => generations[keys[slot]] ?? 0;
      slots.sort((a, b) {
        final order = age(a).compareTo(age(b));
        return order == 0 ? b.compareTo(a) : order;
      });
      selected = slots.take(newcomers.take(count).length).toList()..sort();
    } else {
      // Shelves without insertion history rotate backwards from the tail.
      final first = slots.length - (rotation + 1) * count;
      selected = List.generate(count, (i) => slots[(first + i) % slots.length])
        ..sort();
    }
    for (final slot in selected) {
      if (!additions.moveNext()) break;
      keys[slot] = additions.current;
    }
  }
  final latest = {...kept, ...ranked};
  return [for (final key in keys) latest[key] as T];
}
