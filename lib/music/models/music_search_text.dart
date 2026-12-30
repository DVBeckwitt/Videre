import 'package:diacritic/diacritic.dart';

// Use the same mappings as the library, including multi-letter replacements.
final _latinFolds = List.generate(
    128, (i) => removeDiacritics(String.fromCharCode(128 + i)),
    growable: false);

String normalizeMusicSearchText(String text) {
  final lower = text.toLowerCase();
  StringBuffer? folded;
  var start = 0;
  for (var i = 0; i < lower.length; i++) {
    final code = lower.codeUnitAt(i);
    if (code < 128) continue;
    if (code > 255) return removeDiacritics(lower);
    folded ??= StringBuffer();
    folded.write(lower.substring(start, i));
    folded.write(_latinFolds[code - 128]);
    start = i + 1;
  }
  if (folded == null) return lower;
  folded.write(lower.substring(start));
  return folded.toString();
}

List<String> musicSearchTerms(String query) {
  final normalized = normalizeMusicSearchText(query.trim());
  return normalized.isEmpty ? const [] : normalized.split(RegExp(r'\s+'));
}

/// Manual searches only. Near spellings never authorize a recording or a queue.
final class MusicSongSearchMatcher {
  static final _word = RegExp(r'[\p{L}\p{N}]+', unicode: true);
  static final _apostrophe = RegExp("['’‘]");
  static final _number = RegExp(r'\p{N}', unicode: true);
  static const _noMatch = 4;
  static const _maxFieldLength = 512;
  static const _maxFieldWords = 64;
  static const _maxWords = 12;
  static const _maxQueryLength = 128;

  final List<String> _terms;

  MusicSongSearchMatcher(String query)
      : _terms = query.length > _maxQueryLength ||
                query.contains('://') ||
                query.contains('@')
            ? const []
            : tokens([query]);

  late final int _maxEdits =
      _terms.length >= 3 && _terms.join().length >= 12 ? 3 : 2;
  late final bool enabled = _terms.length <= _maxWords &&
      _terms.any((term) => term.length >= 4 && !_number.hasMatch(term));

  static List<String> tokens(Iterable<String?> fields) {
    final result = <String>[];
    for (final field in fields.nonNulls) {
      final value = field.length > _maxFieldLength
          ? field.substring(0, _maxFieldLength)
          : field;
      final text = normalizeMusicSearchText(value).replaceAll(_apostrophe, '');
      for (final match in _word.allMatches(text)) {
        result.add(match[0]!);
        if (result.length == _maxFieldWords) return result;
      }
    }
    return result;
  }

  bool matchesLoosely(Iterable<String?> fields) =>
      enabled && matchesTokens(tokens(fields));

  bool matchesTokens(Iterable<String> tokens) {
    if (!enabled) return false;
    final words = tokens is List<String> ? tokens : tokens.toList();
    if (words.length < _terms.length) return false;
    return _match(words) != null;
  }

  int? songDistance(String title, Iterable<String> artists) {
    if (!enabled) return null;
    final song = tokens([title]);
    final credits = tokens(artists);
    final words = [...song, ...credits];
    final matched = words.length >= _terms.length ? _match(words) : null;
    if (matched != null ||
        song.isEmpty ||
        credits.isEmpty ||
        _terms.length != words.length + 1 ||
        _terms[song.length] != 'by') {
      return matched;
    }
    final distance =
        _orderedDistance([...song, 'by', ...credits], _maxEdits + 1);
    return distance <= _maxEdits ? distance : null;
  }

  int? _match(List<String> words, {bool reverse = false}) {
    var remaining = _maxEdits;
    Set<int>? used;
    for (final term in reverse ? _terms.reversed : _terms) {
      var best = remaining + 1;
      var index = -1;
      for (var i = 0; i < words.length; i++) {
        if (used?.contains(i) == true) continue;
        final cost = _cost(term, words[i], best - 1);
        if (cost >= best) continue;
        best = cost;
        index = i;
        if (cost == 0) break;
      }
      if (index == -1) {
        // Similar words can compete for one token, as in “dream draem”.
        return !reverse && used != null ? _match(words, reverse: true) : null;
      }
      if (_terms.length > 1) (used ??= <int>{}).add(index);
      remaining -= best;
    }
    return _maxEdits - remaining;
  }

  int _orderedDistance(List<String> words, int limit) {
    var edits = 0;
    for (var i = 0; i < words.length && edits < limit; i++) {
      edits += _cost(_terms[i], words[i], limit - 1 - edits);
    }
    return edits;
  }

  /// Only use same-length phrases in the same word order for a second
  /// catalog query. A suggestion such as "song live" changes the edition.
  String? correction(Iterable<String> suggestions) {
    if (!enabled) return null;
    String? result;
    var best = _maxEdits + 1;
    for (final suggestion in suggestions.take(12)) {
      if (suggestion.length > _maxQueryLength ||
          suggestion.contains('://') ||
          suggestion.contains('@')) {
        continue;
      }
      final words = tokens([suggestion]);
      if (words.length != _terms.length) continue;
      final edits = _orderedDistance(words, best);
      if (edits == 0 || edits >= best) continue;
      best = edits;
      result = suggestion;
    }
    return result;
  }

  int _cost(String a, String b, int limit) {
    if (a == b) return 0;
    if (limit == 0 ||
        a.length < 4 ||
        (a.length - b.length).abs() > limit ||
        _number.hasMatch(a) ||
        _number.hasMatch(b)) {
      return _noMatch;
    }
    if (b.length < 4) {
      return _terms.length > 1 &&
              b.length == 3 &&
              a.length == 4 &&
              a.startsWith(b) &&
              a[2] == a[3]
          ? 1
          : _noMatch;
    }
    final budget = a.length >= 8 && b.length >= 8 && limit >= 2 ? 2 : 1;
    return _edits(a, b, 0, 0, budget);
  }

  // The edit budget bounds recursion. Common prefixes need no allocation.
  static int _edits(String a, String b, int i, int j, int budget) {
    while (i < a.length && j < b.length && a.codeUnitAt(i) == b.codeUnitAt(j)) {
      i++;
      j++;
    }
    final left = a.length - i;
    final right = b.length - j;
    if ((left - right).abs() > budget) return _noMatch;
    if (left == 0 || right == 0) return left + right;
    if (budget == 0) return _noMatch;
    var best = _noMatch;
    void tryEdit(int x, int y) {
      final cost = 1 + _edits(a, b, x, y, budget - 1);
      if (cost < best) best = cost;
    }

    if (left > 1 &&
        right > 1 &&
        a.codeUnitAt(i) == b.codeUnitAt(j + 1) &&
        a.codeUnitAt(i + 1) == b.codeUnitAt(j)) {
      tryEdit(i + 2, j + 2);
    }
    if (a.length > 4 && b.length > 4) tryEdit(i + 1, j + 1);
    if (left > right || budget > 1) tryEdit(i + 1, j);
    if (right > left || budget > 1) tryEdit(i, j + 1);
    return best;
  }
}
