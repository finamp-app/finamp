import 'package:finamp/models/finamp_models.dart';

/// The playback orders which are available with the current settings.
class PlaybackOrderRotation {
  PlaybackOrderRotation({required bool orderedShuffleEnabled, required OrderedShuffleModes orderedModes})
    : orders = [
        FinampPlaybackOrder.linear,
        FinampPlaybackOrder.shuffled,
        if (orderedShuffleEnabled)
          ...[FinampPlaybackOrder.strictOrdered, FinampPlaybackOrder.looseOrdered].where(orderedModes.includes),
      ];

  PlaybackOrderRotation.fromSettings(FinampSettings settings)
    : this(orderedShuffleEnabled: settings.enableOrderedShuffle, orderedModes: settings.orderedShuffleModes);

  /// All available orders, in the sequence the shuffle button cycles through them.
  final List<FinampPlaybackOrder> orders;

  /// The order the shuffle button switches to from [current].  If [current] is no longer
  /// available, this is [FinampPlaybackOrder.linear].
  FinampPlaybackOrder next(FinampPlaybackOrder current) => orders[(orders.indexOf(current) + 1) % orders.length];

  /// Returns [preferred] if it is an available shuffle mode, and normal shuffle otherwise.
  FinampPlaybackOrder shuffleModeOrDefault(FinampPlaybackOrder? preferred) =>
      preferred != null && preferred.isShuffled && orders.contains(preferred)
      ? preferred
      : FinampPlaybackOrder.shuffled;
}
