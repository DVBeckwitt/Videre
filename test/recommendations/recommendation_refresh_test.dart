import 'package:clipious/recommendations/recommendation_refresh.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  test(
      'recommendations age on a visit after six hours, tolerating clock rollback',
      () {
    final loaded = DateTime.utc(2026, 1, 3);
    expect(recommendationsDue(null, loaded), isTrue);
    expect(
        recommendationsDue(
            loaded, loaded.add(const Duration(hours: 5, minutes: 59))),
        isFalse);
    expect(recommendationsDue(loaded, loaded.add(const Duration(hours: 6))),
        isTrue);
    expect(recommendationsDue(loaded, loaded.subtract(const Duration(days: 1))),
        isTrue);
  });

  test(
      'fresh survivors keep their slots, update metadata and fill gaps without duplicates',
      () {
    final result = stableRecommendations(
        previous: const [('a', 1), ('c', 1), ('a', 1)],
        incoming: const [('d', 1), ('c', 2), ('d', 2), ('e', 1)],
        id: (item) => item.$1,
        limit: 4);
    expect(result, [('a', 1), ('c', 2), ('d', 1), ('e', 1)]);
  });

  test('a stale page with completely different results still keeps most cards',
      () {
    for (final count in [2, 3, 4, 6, 8, 20]) {
      final previous = List.generate(count, (i) => 'old$i');
      final next = List.generate(count, (i) => 'new$i');
      List<String> refresh(Iterable<String> incoming) => stableRecommendations(
          previous: previous,
          incoming: incoming,
          id: (key) => key,
          limit: count,
          rotate: true);
      final result = refresh(next);
      expect(result.length, count);
      final changes = [
        for (var i = 0; i < count; i++)
          if (result[i] != previous[i]) result[i]
      ];
      expect(changes, next.take(count < 4 ? 1 : count ~/ 4));
      expect(refresh(previous.reversed), previous);
      expect(refresh([]), previous);
    }
  });

  test('one newcomer replaces only the oldest eligible song', () {
    const previous = ['a', 'b', 'c', 'd', 'e', 'f', 'g', 'h'];
    final generations = {for (final id in previous) id: 3, 'b': 2, 'f': 1};
    List<String> update(List<String> incoming) => stableRecommendations(
        previous: previous,
        incoming: incoming,
        id: (id) => id,
        limit: previous.length,
        generations: generations,
        rotate: true);

    expect(update(['new', 'new']), ['a', 'b', 'c', 'd', 'e', 'new', 'g', 'h']);
    expect(update(['f', 'new']), ['a', 'new', 'c', 'd', 'e', 'f', 'g', 'h']);
    expect(update(['f', 'b']), previous);
  });

  test('rotation favors new candidates that displaced a previous item', () {
    expect(
        stableRecommendations(
            previous: const ['a', 'b', 'c', 'd'],
            incoming: const ['c', 'd', 'a', 'e'],
            id: (key) => key,
            limit: 4,
            rotate: true),
        ['a', 'e', 'c', 'd']);
  });

  test('successive disjoint pages rotate through the shelf without shuffling',
      () {
    for (final count in [4, 6, 8, 11]) {
      var page = List.generate(count, (i) => 'old$i');
      for (var turn = 0; turn < count; turn++) {
        final previous = page;
        page = stableRecommendations(
            previous: previous,
            incoming: List.generate(count, (i) => 'new$turn-$i'),
            id: (key) => key,
            limit: count,
            rotate: true,
            rotation: turn);
        final changes = [
          for (var i = 0; i < count; i++)
            if (page[i] != previous[i]) page[i]
        ];
        expect(changes, List.generate(count ~/ 4, (i) => 'new$turn-$i'));
      }
      expect(page.where((id) => id.startsWith('old')), isEmpty);
    }
  });
}
