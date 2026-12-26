/// For entries ordered by start, return the last one at or before [position].
/// Tied starts select the last entry. Before the first start this returns -1.
int activeTimelineIndex<T>(
    List<T> entries, int position, int Function(T) start) {
  var low = 0;
  var high = entries.length;
  while (low < high) {
    final middle = low + (high - low) ~/ 2;
    if (start(entries[middle]) <= position) {
      low = middle + 1;
    } else {
      high = middle;
    }
  }
  return low - 1;
}
