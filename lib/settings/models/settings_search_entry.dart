import 'package:diacritic/diacritic.dart';
import 'package:flutter/widgets.dart';

class SettingsSearchEntry {
  final String id;
  final String title;
  final String category;
  final String? description;
  final List<String> keywords;
  final Widget Function(BuildContext, FocusNode) destination;

  SettingsSearchEntry({
    required this.id,
    required this.title,
    required this.category,
    this.description,
    List<String> keywords = const [],
    required this.destination,
  }) : keywords = List.unmodifiable(keywords);

  late final _titleWords = _words(title);
  late final _title = _titleWords.join(' ');
  late final _keywords = keywords.expand(_words).join(' ');
  late final _description = _words(description ?? '').join(' ');
  late final _category = _words(category).join(' ');
}

final _wordSeparator = RegExp(r'[^\p{L}\p{M}\p{N}]+', unicode: true);

List<String> _words(String text) => removeDiacritics(text.toLowerCase())
    .split(_wordSeparator)
    .where((word) => word.isNotEmpty)
    .toList();

List<SettingsSearchEntry> searchSettings(
    String query, List<SettingsSearchEntry> entries) {
  final terms = _words(query).toSet();
  if (terms.isEmpty) return [];

  final matches = <({SettingsSearchEntry entry, int score, int index})>[];
  for (final (index, entry) in entries.indexed) {
    var score = 0;
    for (final term in terms) {
      final termScore = switch (term) {
        _ when entry._titleWords.contains(term) => 12,
        _ when entry._titleWords.any((word) => word.startsWith(term)) => 9,
        _ when entry._title.contains(term) => 7,
        _ when entry._keywords.contains(term) => 5,
        _ when entry._description.contains(term) => 3,
        _ when entry._category.contains(term) => 1,
        _ => 0,
      };
      if (termScore == 0) {
        score = 0;
        break;
      }
      score += termScore;
    }
    if (score > 0) matches.add((entry: entry, score: score, index: index));
  }
  matches.sort((a, b) {
    final byScore = b.score.compareTo(a.score);
    return byScore == 0 ? a.index.compareTo(b.index) : byScore;
  });
  return matches.map((match) => match.entry).toList();
}
