import 'package:finamp/models/finamp_models.dart';
import 'package:finamp/services/playback_order_rotation.dart';
import 'package:flutter_test/flutter_test.dart';

const linear = FinampPlaybackOrder.linear;
const shuffled = FinampPlaybackOrder.shuffled;
const strict = FinampPlaybackOrder.strictOrdered;
const loose = FinampPlaybackOrder.looseOrdered;

void main() {
  PlaybackOrderRotation rotation({bool enabled = true, OrderedShuffleModes modes = OrderedShuffleModes.both}) =>
      PlaybackOrderRotation(orderedShuffleEnabled: enabled, orderedModes: modes);

  test("only contains the enabled modes", () {
    expect(rotation(enabled: false).orders, [linear, shuffled]);
    expect(rotation().orders, [linear, shuffled, strict, loose]);
    expect(rotation(modes: OrderedShuffleModes.strictOnly).orders, [linear, shuffled, strict]);
    expect(rotation(modes: OrderedShuffleModes.looseOnly).orders, [linear, shuffled, loose]);
  });

  test("cycles through all modes and back to linear", () {
    expect(rotation().next(linear), shuffled);
    expect(rotation().next(shuffled), strict);
    expect(rotation().next(strict), loose);
    expect(rotation().next(loose), linear);
  });

  test("continues with linear if the current mode has been disabled", () {
    expect(rotation(enabled: false).next(strict), linear);
  });

  test("falls back to normal shuffle if the preferred mode can't be used", () {
    expect(rotation().shuffleModeOrDefault(loose), loose);
    expect(rotation(modes: OrderedShuffleModes.strictOnly).shuffleModeOrDefault(loose), shuffled);
    expect(rotation(enabled: false).shuffleModeOrDefault(strict), shuffled);
    expect(rotation().shuffleModeOrDefault(linear), shuffled);
    expect(rotation().shuffleModeOrDefault(null), shuffled);
  });

  test("shuffle actions use the selected mode", () {
    FinampPlaybackOrder orderFor(ShuffleActionMode mode) =>
        rotation().shuffleModeOrDefault(mode.playbackOrder ?? loose);

    expect(orderFor(ShuffleActionMode.normal), shuffled);
    expect(orderFor(ShuffleActionMode.strict), strict);
    expect(orderFor(ShuffleActionMode.loose), loose);
    expect(orderFor(ShuffleActionMode.lastUsed), loose);
  });
}
