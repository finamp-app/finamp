import 'dart:collection';
import 'dart:math';

import 'package:collection/collection.dart';
import 'package:finamp/models/finamp_models.dart';

/// Shuffles the queue while keeping the tracks of each ordered container in order.
///
/// [trackIds] is the queue in linear order, and the result lists indices into it in
/// the order they should be played.
///
/// If [strict], the tracks of a container play back to back as one block.  Otherwise
/// only their relative order is kept, and other tracks may play in between.
///
/// When shuffling during playback, [currentIndex] is the current track, which is
/// directly followed by [nextUpLength] Next Up tracks.  [playedIndices] are the tracks
/// that came before it until now.  The result is then laid out as:
///
/// 1. played tracks which precede the current one in its container
/// 2. the current track and Next Up
/// 3. everything else, where [strict] first finishes the current track's container
///
/// Only the first part is skipped.  Tracks which precede the current one but haven't been
/// played are kept together and play later.
List<int> orderedShuffle({
  required List<String> trackIds,
  required Iterable<OrderedContainer> containers,
  required bool strict,
  int? currentIndex,
  int nextUpLength = 0,
  Set<int> playedIndices = const {},
  Random? random,
}) {
  random ??= Random();

  final pinned = [
    if (currentIndex != null)
      for (int offset = 0; offset <= nextUpLength; offset++) currentIndex + offset,
  ];
  final nextUp = pinned.skip(1);
  final groups = _groupByContainer(trackIds, containers, random, ignoredIndices: nextUp.toSet());

  var alreadyPlayed = const <int>[];
  var continuation = const <int>[];
  if (currentIndex != null) {
    (alreadyPlayed, continuation) = _takeCurrentGroup(groups, trackIds, currentIndex, playedIndices);
  }

  final placed = {...alreadyPlayed, ...pinned};
  final upcoming = [
    for (int index = 0; index < trackIds.length; index++)
      if (!placed.contains(index)) index,
  ];

  return [
    ...alreadyPlayed,
    ...pinned,
    if (strict)
      ..._shuffleAsBlocks(upcoming, groups, first: continuation, random: random)
    else
      ..._shuffleInterleaved(upcoming, [...groups, continuation], random: random),
  ];
}

/// Removes the current track's group from [groups].  Returns its tracks from before the
/// current one which were already played, and the ones after the current one.
///
/// Tracks from before the current one which weren't played are put back as their own group.
(List<int>, List<int>) _takeCurrentGroup(
  List<List<int>> groups,
  List<String> trackIds,
  int currentIndex,
  Set<int> playedIndices,
) {
  final slots = [
    for (final group in groups)
      for (final (position, index) in group.indexed)
        if (trackIds[index] == trackIds[currentIndex]) (group: group, position: position),
  ];
  final ownSlot = slots.firstWhereOrNull((slot) => slot.group[slot.position] == currentIndex);
  if (ownSlot == null) return (const [], const []);

  // The same track may be queued more than once, for example if it was added with "Play next"
  // while its album is still ahead.  Trade places with another copy if that keeps the
  // upcoming pass complete.
  final slot = [
    ownSlot,
    ...slots,
  ].firstWhere((slot) => slot.group.take(slot.position).every(playedIndices.contains), orElse: () => ownSlot);
  ownSlot.group[ownSlot.position] = slot.group[slot.position];
  slot.group[slot.position] = currentIndex;

  groups.remove(slot.group);
  final preceding = slot.group.take(slot.position).groupListsBy(playedIndices.contains);
  if (preceding[false] case final skipped?) groups.add(skipped);
  return (preceding[true] ?? const [], slot.group.sublist(slot.position + 1));
}

/// Returns [first], followed by all [groups] and ungrouped tracks in random order.
Iterable<int> _shuffleAsBlocks(
  List<int> indices,
  List<List<int>> groups, {
  required List<int> first,
  required Random random,
}) {
  final grouped = {...first, ...groups.flattened};
  final blocks = [
    ...groups,
    for (final index in indices)
      if (!grouped.contains(index)) [index],
  ]..shuffle(random);
  return first.followedBy(blocks.flattened);
}

/// Shuffles all [indices], then puts the tracks of each group back in order, using only
/// the slots which that group landed in.
List<int> _shuffleInterleaved(List<int> indices, List<List<int>> groups, {required Random random}) {
  final shuffled = [...indices]..shuffle(random);
  final slotOf = {for (final (slot, index) in shuffled.indexed) index: slot};
  for (final group in groups) {
    final slots = [for (final index in group) slotOf[index]!]..sort();
    for (final (i, slot) in slots.indexed) {
      shuffled[slot] = group[i];
    }
  }
  return shuffled;
}

/// Groups the queue indices by the ordered container they belong to, each group sorted
/// in container order.  Tracks without a container and [ignoredIndices] are left out.
///
/// Every index ends up in at most one group.  If containers compete for a track, the one
/// with the highest priority claims it, see [_ContainerMatch.compareTo].  The others keep
/// their remaining tracks.
///
/// Each container only claims one pass at a time.  This way containers which share a track
/// all stay complete if it is queued often enough, and a container which is queued twice
/// plays as two passes.
List<List<int>> _groupByContainer(
  List<String> trackIds,
  Iterable<OrderedContainer> containers,
  Random random, {
  required Set<int> ignoredIndices,
}) {
  final queuedIds = trackIds.toSet();
  final matches = [
    for (final container in containers)
      if (container.trackIds?.any(queuedIds.contains) ?? false)
        _ContainerMatch(container, queuedIds, tieBreaker: random.nextDouble()),
  ]..sort();

  final unclaimed = <String, Queue<int>>{};
  for (final (index, trackId) in trackIds.indexed) {
    if (!ignoredIndices.contains(index)) (unclaimed[trackId] ??= Queue()).add(index);
  }

  final groups = <List<int>>[];
  var foundPass = true;
  while (foundPass) {
    foundPass = false;
    for (final match in matches) {
      final pass = match.claimPass(unclaimed);
      if (pass.isEmpty) continue;
      groups.add(pass);
      foundPass = true;
    }
  }
  return groups;
}

/// An ordered container with at least one track in the queue.
class _ContainerMatch implements Comparable<_ContainerMatch> {
  _ContainerMatch(OrderedContainer container, Set<String> queuedIds, {required this.tieBreaker})
    : markedAt = container.markedAt,
      trackCount = container.trackIds!.length,
      _claimableIds = [...container.trackIds!] {
    final distinctIds = container.trackIds!.toSet();
    queuedShare = distinctIds.where(queuedIds.contains).length / distinctIds.length;
  }

  final DateTime markedAt;
  final int trackCount;
  final double tieBreaker;

  /// The share of the container's distinct tracks which are queued.
  late final double queuedShare;

  /// The container's tracks in order, without those that have no unclaimed copies left.
  final List<String> _claimableIds;

  /// Sorts by descending priority: the largest queued share, then the most tracks, then
  /// the most recently marked, and finally at random.
  @override
  int compareTo(_ContainerMatch other) {
    var result = other.queuedShare.compareTo(queuedShare);
    if (result == 0) result = other.trackCount.compareTo(trackCount);
    if (result == 0) result = other.markedAt.compareTo(markedAt);
    if (result == 0) result = tieBreaker.compareTo(other.tieBreaker);
    return result;
  }

  /// Takes the container's tracks out of [unclaimed] once, and returns them in container
  /// order.  Tracks which aren't available are left out.
  List<int> claimPass(Map<String, Queue<int>> unclaimed) {
    bool isAvailable(String trackId) => unclaimed[trackId]?.isNotEmpty ?? false;
    _claimableIds.retainWhere(isAvailable);
    return [
      for (final trackId in _claimableIds)
        // Playlists may repeat tracks, so a track can run out during the pass.
        if (isAvailable(trackId)) unclaimed[trackId]!.removeFirst(),
    ];
  }
}
