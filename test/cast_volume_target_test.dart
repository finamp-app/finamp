import 'package:finamp/services/music_player_background_task.dart';
import 'package:flutter_test/flutter_test.dart';

/// Unit tests for the cast volume safety cap — the rule that makes blasting a
/// quiet speaker impossible.
void main() {
  group('capAboveGenuine', () {
    // The cap is written against an arbitrary step count, so these use a small
    // scale to keep the numbers readable; production runs 100 steps (1% each).
    test('passes requests at or below one step above the genuine volume', () {
      // Speaker really at 5% (index 1 of 20): requests 0, 1 and 2 are legal.
      expect(MusicPlayerBackgroundTask.capAboveGenuine(0, 1, 20), 0);
      expect(MusicPlayerBackgroundTask.capAboveGenuine(1, 1, 20), 1);
      expect(MusicPlayerBackgroundTask.capAboveGenuine(2, 1, 20), 2);
    });

    test('caps requests above one step above the genuine volume', () {
      // The incident: a phantom "100%" index requesting max while the speaker
      // was really at 5% (index 1) must only ever reach index 2 (10%).
      expect(MusicPlayerBackgroundTask.capAboveGenuine(20, 1, 20), 2);
      expect(MusicPlayerBackgroundTask.capAboveGenuine(20, 0, 20), 1);
      // At the top of the scale, max stays legal.
      expect(MusicPlayerBackgroundTask.capAboveGenuine(20, 19, 20), 20);
      expect(MusicPlayerBackgroundTask.capAboveGenuine(20, 20, 20), 20);
    });

    test('clamps to the scale bounds', () {
      expect(MusicPlayerBackgroundTask.capAboveGenuine(25, 24, 20), 20);
      expect(MusicPlayerBackgroundTask.capAboveGenuine(-3, 1, 20), 0);
    });

    test('a full-scale phantom request from a low speaker stays near the bottom', () {
      // Worst case from the incident: requested=max, genuine=5%.
      final target = MusicPlayerBackgroundTask.capAboveGenuine(20, 1, 20);
      expect(target / 20, lessThanOrEqualTo(0.10 + 1e-9)); // at most 10%
    });

    test('on the production 100-step scale one step is one percent', () {
      // One step above a speaker at 5% is 6%, not 10%.
      expect(MusicPlayerBackgroundTask.capAboveGenuine(100, 5, 100), 6);
      expect(MusicPlayerBackgroundTask.capAboveGenuine(100, 0, 100), 1);
      expect(MusicPlayerBackgroundTask.capAboveGenuine(3, 5, 100), 3);
    });
  });
}