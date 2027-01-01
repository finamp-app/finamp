import 'dart:math';

import 'package:finamp/models/finamp_models.dart';
import 'package:finamp/services/ordered_shuffle.dart';
import 'package:flutter_test/flutter_test.dart';

/// A container whose track ids are the characters of [tracks], marked [age] days ago.
OrderedContainer container(String tracks, {int age = 0}) => OrderedContainer(
  markedAt: DateTime(2027).subtract(Duration(days: age)),
  trackIds: tracks.split(""),
);

/// Shuffles [queue], whose characters are track ids, with many different seeds.  Verifies that
/// every track plays exactly once, then passes the track ids in play order to [check].
void forAll(
  String queue,
  List<OrderedContainer> containers,
  void Function(String played) check, {
  required bool strict,
  int? currentIndex,
  int nextUpLength = 0,
  Set<int> playedIndices = const {},
}) {
  for (var seed = 0; seed < 200; seed++) {
    final indices = orderedShuffle(
      trackIds: queue.split(""),
      containers: containers,
      strict: strict,
      currentIndex: currentIndex,
      nextUpLength: nextUpLength,
      playedIndices: playedIndices,
      random: Random(seed),
    );
    expect(indices.toSet(), List.generate(queue.length, (i) => i).toSet());
    expect(indices, hasLength(queue.length));
    check(indices.map((i) => queue[i]).join());
  }
}

/// Whether the characters of [part] appear in [whole] in the same order, with or without gaps.
bool isSubsequence(String part, String whole) {
  var found = 0;
  for (final char in whole.split("")) {
    if (found < part.length && part[found] == char) found++;
  }
  return found == part.length;
}

void main() {
  test("strict keeps a container in one block, in container order", () {
    forAll("cxaybz", [container("abc")], (played) => expect(played, contains("abc")), strict: true);
  });

  test("loose keeps the relative order and allows tracks in between", () {
    var interrupted = false;
    forAll("cxaybz", [container("abc")], (played) {
      expect(isSubsequence("abc", played), isTrue);
      interrupted |= !played.contains("abc");
    }, strict: false);
    expect(interrupted, isTrue);
  });

  test("the container with the highest share of queued tracks wins", () {
    // "ab" is completely queued, the larger container only half.
    forAll("abcx", [container("cbdefa"), container("ab")], (played) {
      expect(played, contains("ab"));
    }, strict: true);
  });

  test("equal shares prefer the larger container, then the most recent one", () {
    forAll("abc", [container("ba", age: 0), container("abc", age: 5)], (played) {
      expect(played, "abc");
    }, strict: true);
    forAll("ab", [container("ab", age: 5), container("ba", age: 1)], (played) {
      expect(played, "ba");
    }, strict: true);
  });

  test("a losing container keeps its remaining tracks in order", () {
    forAll("abcdxy", [container("ab"), container("dbcz")], (played) {
      expect(played, contains("ab"));
      expect(played, contains("dc"));
    }, strict: true);
  });

  test("the current track's container continues after it and Next Up", () {
    for (final strict in [true, false]) {
      // Playing "c" with "n" as Next Up.
      forAll(
        "abcndex",
        [container("abcde")],
        (played) {
          expect(played, startsWith(strict ? "abcnde" : "abcn"));
          expect(isSubsequence("de", played), isTrue);
        },
        strict: strict,
        currentIndex: 2,
        nextUpLength: 1,
        playedIndices: {0, 1},
      );
    }
  });

  test("a track outside every container is pinned at the front", () {
    forAll("abx", [container("ab")], (played) => expect(played, "xab"), strict: true, currentIndex: 2);
  });

  test("tracks before the current one still play later if they were skipped", () {
    for (final strict in [true, false]) {
      forAll(
        "abcdx",
        [container("abcd")],
        (played) {
          expect(played, startsWith(strict ? "cd" : "c"));
          expect(isSubsequence("ab", played), isTrue);
          if (strict) expect(played, contains("ab"));
        },
        strict: strict,
        currentIndex: 2,
      );
    }
  });

  test("only the played part of the current track's container is skipped", () {
    // "b" is played, but "a" isn't.
    forAll(
      "abcdx",
      [container("abcd")],
      (played) => expect(played, startsWith("bcd")),
      strict: true,
      currentIndex: 2,
      playedIndices: {1},
    );
  });

  test("playing a copy of a track doesn't break up its upcoming container", () {
    // Playing the first "s", which was added with "Play next" while the album is still ahead.
    for (final strict in [true, false]) {
      forAll(
        "xspqrs",
        [container("pqrs")],
        (played) {
          expect(played, startsWith("s"));
          expect(strict ? played.contains("pqrs") : isSubsequence("pqrs", played.substring(1)), isTrue);
        },
        strict: strict,
        currentIndex: 1,
        playedIndices: {0},
      );
    }
  });

  test("a container queued twice plays as two passes", () {
    for (var seed = 0; seed < 200; seed++) {
      final indices = orderedShuffle(
        trackIds: "abab".split(""),
        containers: [container("ab")],
        strict: true,
        random: Random(seed),
      );
      expect(
        [indices.sublist(0, 2), indices.sublist(2)],
        unorderedEquals([
          [0, 1],
          [2, 3],
        ]),
      );
    }
  });

  test("containers sharing a track both stay complete if it is queued often enough", () {
    for (final (ageAB, ageBC) in [(0, 1), (1, 0)]) {
      forAll("abbc", [container("ab", age: ageAB), container("bc", age: ageBC)], (played) {
        expect(played, anyOf("abbc", "bcab"));
      }, strict: true);
    }
  });

  test("playlists may repeat tracks", () {
    forAll("aabx", [container("aba")], (played) => expect(played, contains("aba")), strict: true);
    // Repeated tracks count towards the size of the container.
    forAll("aab", [container("aab", age: 5), container("ba")], (played) => expect(played, "aab"), strict: true);
  });

  test("Next Up is kept out of the containers", () {
    forAll(
      "abcd",
      [container("dcba")],
      (played) => expect(played, "abcd".replaceRange(2, 4, "dc")),
      strict: true,
      currentIndex: 0,
      nextUpLength: 1,
    );
  });

  test("blocks and single tracks are shuffled", () {
    for (final strict in [true, false]) {
      final results = <String>{};
      forAll("abxy", [container("ab")], results.add, strict: strict);
      // Every possible outcome occurs: 3! block orders, or 4! / 2! interleaved ones.
      expect(results, hasLength(strict ? 6 : 12));
    }
  });

  test("the same seed gives the same result", () {
    // Both containers have the same priority, so this includes the random tie-break.
    final containers = [container("abc"), container("cba")];
    List<int> shuffle(int seed) =>
        orderedShuffle(trackIds: "abcxyz".split(""), containers: containers, strict: true, random: Random(seed));
    final results = <bool>{};
    for (var seed = 0; seed < 200; seed++) {
      expect(shuffle(seed), shuffle(seed));
      results.add(shuffle(seed).join().contains("012"));
    }
    expect(results, {true, false});
  });

  test("handles empty and single track queues", () {
    for (final strict in [true, false]) {
      final containers = [container("a"), OrderedContainer(markedAt: DateTime(2027), trackIds: [])];
      expect(orderedShuffle(trackIds: [], containers: containers, strict: strict), isEmpty);
      expect(orderedShuffle(trackIds: ["a"], containers: containers, strict: strict, currentIndex: 0), [0]);
    }
  });

  test("random queues keep all guarantees", () {
    for (var seed = 0; seed < 5000; seed++) {
      final random = Random(seed);
      String randomTracks(int maxLength) =>
          [for (var i = random.nextInt(maxLength + 1); i > 0; i--) "abcdefgh"[random.nextInt(8)]].join();

      final queue = randomTracks(12);
      final containers = [
        for (var i = random.nextInt(4); i > 0; i--) container(randomTracks(6), age: random.nextInt(3)),
      ];
      final currentIndex = queue.isEmpty || random.nextBool() ? null : random.nextInt(queue.length);
      final nextUpLength = currentIndex == null ? 0 : random.nextInt(queue.length - currentIndex);
      final playedIndices = {
        for (var i = 0; i < queue.length; i++)
          if (currentIndex != null && (i < currentIndex || i > currentIndex + nextUpLength) && random.nextBool()) i,
      };
      final indices = orderedShuffle(
        trackIds: queue.split(""),
        containers: containers,
        strict: random.nextBool(),
        currentIndex: currentIndex,
        nextUpLength: nextUpLength,
        playedIndices: playedIndices,
        random: random,
      );

      final reason = "seed $seed";
      expect([...indices]..sort(), List.generate(queue.length, (i) => i), reason: reason);
      if (currentIndex != null) {
        final position = indices.indexOf(currentIndex);
        expect(playedIndices, containsAll(indices.take(position)), reason: "$reason skips unplayed tracks");
        expect(
          indices.sublist(position, position + nextUpLength + 1),
          List.generate(nextUpLength + 1, (offset) => currentIndex + offset),
          reason: "$reason moves Next Up",
        );
      }
    }
  });

  test("containers without a loaded track list are ignored", () {
    final results = <String>{};
    forAll("ab", [OrderedContainer(markedAt: DateTime(2027))], results.add, strict: true);
    expect(results, {"ab", "ba"});
  });
}
