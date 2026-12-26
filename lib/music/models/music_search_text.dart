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
