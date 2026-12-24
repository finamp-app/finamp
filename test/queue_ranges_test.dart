import 'package:finamp/utils/queue_ranges.dart';
import 'package:flutter_test/flutter_test.dart';

/// Removes [indices] from a copy of [items] the way the queue service does.
List<String> remove(List<String> items, List<int> indices) {
  final result = List.of(items);
  for (final range in contiguousRangesFromBack(indices)) {
    result.removeRange(range.start, range.end);
  }
  return result;
}

void main() {
  test('nothing to remove', () {
    expect(contiguousRangesFromBack([]), isEmpty);
  });

  test('removes a single index', () {
    expect(remove(['a', 'R1'], [1]), ['a']);
  });

  test('removes neighbouring indices as one range', () {
    expect(contiguousRangesFromBack([1, 2, 3]), [(start: 1, end: 4)]);
  });

  test('keeps the items between separated indices', () {
    expect(remove(['R1', 'a', 'b', 'R2'], [0, 3]), ['a', 'b']);
  });

  test('accepts indices in shuffled order', () {
    expect(remove(['R1', 'a', 'R2', 'b', 'R3'], [4, 0, 2]), ['a', 'b']);
  });
}
