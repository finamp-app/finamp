/// Groups [indices] into contiguous `[start, end)` ranges, ordered from the back
/// of the list, so that removing them one after another does not shift the
/// indices of the ranges still to be removed.
///
/// [indices] may be in any order, as they are when playback is shuffled.
List<({int start, int end})> contiguousRangesFromBack(Iterable<int> indices) {
  final ranges = <({int start, int end})>[];
  for (final index in indices.toList()..sort((a, b) => b.compareTo(a))) {
    if (ranges.isNotEmpty && ranges.last.start == index + 1) {
      ranges.last = (start: index, end: ranges.last.end);
    } else {
      ranges.add((start: index, end: index + 1));
    }
  }
  return ranges;
}
