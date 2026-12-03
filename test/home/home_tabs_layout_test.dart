import 'dart:convert';

import 'package:clipious/home/models/home_tabs_layout.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  const available = [
    HomeTabsLayout.forYou,
    HomeTabsLayout.yourFeeds,
    'topic:music',
  ];

  test('new and legacy settings hide Continue watching without hiding tabs',
      () {
    final layout = HomeTabsLayout.decode(null);
    expect(layout.continueWatching, isFalse);
    expect(layout.orderedIds(available), available);
    expect(HomeTabsLayout.decode(layout.encode()).orderedIds(available),
        available);
  });

  test('explicit empty layout survives reopening and newly learned topics', () {
    final saved = HomeTabsLayout(enabledOrder: []);
    final restored = HomeTabsLayout.decode(saved.encode());
    expect(restored.enabledOrder, isEmpty);
    expect(restored.orderedIds([...available, 'topic:new']), isEmpty);
  });

  test(
      'custom order preserves temporarily unavailable topics and filters new ones',
      () {
    final saved = HomeTabsLayout(enabledOrder: [
      'topic:missing',
      HomeTabsLayout.yourFeeds,
      HomeTabsLayout.forYou,
      HomeTabsLayout.yourFeeds,
    ], continueWatching: true);
    final restored = HomeTabsLayout.decode(saved.encode());
    expect(restored.continueWatching, isTrue);
    expect(restored.orderedIds(available),
        [HomeTabsLayout.yourFeeds, HomeTabsLayout.forYou]);
    expect(restored.orderedIds(['topic:missing', ...available]),
        ['topic:missing', HomeTabsLayout.yourFeeds, HomeTabsLayout.forYou]);
    expect(restored.enabledOrder, hasLength(3));
  });

  test('legacy tabs merge at the first enabled position', () {
    const feeds = HomeTabsLayout.yourFeeds;
    const forYou = HomeTabsLayout.forYou;
    const topic = 'topic:unavailable';
    for (final (old, expected) in <(List<String>, List<String>)>[
      (['discover'], [forYou]),
      ([feeds, 'discover', topic, forYou], [feeds, forYou, topic]),
      ([topic, forYou, feeds, 'discover'], [topic, forYou, feeds]),
      ([topic, feeds], [topic, feeds]),
      ([], []),
    ]) {
      final layout = HomeTabsLayout.tryDecode(jsonEncode({
        'version': 1,
        'enabledOrder': old,
        'continueWatching': true,
      }))!;
      expect(layout.enabledOrder, expected);
      expect(layout.continueWatching, isTrue);
      expect(jsonDecode(layout.encode())['enabledOrder'], expected);
    }
    expect(HomeTabsLayout.fixedIds, [forYou, feeds]);
  });

  test('invalid imported settings are distinguishable from a valid empty order',
      () {
    for (final value in [
      '{',
      jsonEncode({'version': 2, 'enabledOrder': [], 'continueWatching': false}),
      jsonEncode(
          {'version': 1, 'enabledOrder': 'no', 'continueWatching': false}),
      jsonEncode({
        'version': 1,
        'enabledOrder': [4],
        'continueWatching': false
      }),
      jsonEncode({
        'version': 1,
        'enabledOrder': ['topic:'],
        'continueWatching': false
      }),
      jsonEncode(
          {'version': 1, 'enabledOrder': [], 'continueWatching': 'true'}),
    ]) {
      expect(HomeTabsLayout.tryDecode(value), isNull);
      expect(HomeTabsLayout.decode(value).enabledOrder, isNull);
    }
    expect(HomeTabsLayout.tryDecode(HomeTabsLayout(enabledOrder: []).encode()),
        isNotNull);
  });
}
