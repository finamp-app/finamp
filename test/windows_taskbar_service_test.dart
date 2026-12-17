import 'dart:async';

import 'package:audio_service/audio_service.dart';
import 'package:finamp/services/media_state_stream.dart';
import 'package:finamp/services/music_player_background_task.dart';
import 'package:finamp/services/tray_service.dart';
import 'package:finamp/services/windows_taskbar_service.dart';
import 'package:flutter/services.dart';
import 'package:flutter/widgets.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  const channel = MethodChannel(WindowsTaskbarService.channelName);

  group('WindowsTaskbarService', () {
    late List<MethodCall> outgoingCalls;
    late StreamController<MediaState> stateController;

    Map<Object?, Object?> lastArgs() => outgoingCalls.last.arguments as Map<Object?, Object?>;

    setUp(() {
      outgoingCalls = <MethodCall>[];
      stateController = StreamController<MediaState>.broadcast();
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger.setMockMethodCallHandler(channel, (call) async {
        outgoingCalls.add(call);
        return null;
      });
    });

    tearDown(() async {
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger.setMockMethodCallHandler(channel, null);
      await stateController.close();
    });

    test('does nothing when platform is unsupported', () async {
      final service = WindowsTaskbarService(
        channel: channel,
        stateStream: stateController.stream,
        supportedOverride: false,
      );
      service.init(listenToLocale: false);
      await pumpEventQueue();

      expect(outgoingCalls, isEmpty);
      await service.dispose();
    });

    test('pushes initial disabled state, playback transitions, fade-out, and deduplicates ticks', () async {
      final service = WindowsTaskbarService(
        channel: channel,
        stateStream: stateController.stream,
        localizationsResolver: () => TrayService.resolveLocalizations(
          preferredLocale: const Locale('en'),
          systemLocales: const [Locale('en')],
        ),
        supportedOverride: true,
      );

      service.init(listenToLocale: false);
      await pumpEventQueue();

      expect(outgoingCalls, hasLength(1));
      expect(outgoingCalls.last.method, 'updateToolbar');
      expect(outgoingCalls.last.arguments, <String, Object>{
        'hasTrack': false,
        'isPlaying': false,
        'prevTooltip': 'Skip to beginning or to previous track',
        'playPauseTooltip': 'Toggle playback',
        'nextTooltip': 'Skip to next track',
      });

      const track = MediaItem(id: 'track-1', title: 'Test Song');

      // Track starts playing.
      stateController.add(MediaState(track, PlaybackState(playing: true), FadeDirection.none));
      await pumpEventQueue();

      expect(outgoingCalls, hasLength(2));
      expect(lastArgs()['hasTrack'], isTrue);
      expect(lastArgs()['isPlaying'], isTrue);

      // Position tick with identical effective state should be deduplicated.
      stateController.add(
        MediaState(
          track,
          PlaybackState(playing: true, updatePosition: const Duration(seconds: 5)),
          FadeDirection.none,
        ),
      );
      await pumpEventQueue();
      expect(outgoingCalls, hasLength(2));

      // Audio fade-out begins: icon should immediately flip back to Play (isPlaying: false).
      stateController.add(MediaState(track, PlaybackState(playing: true), FadeDirection.fadeOut));
      await pumpEventQueue();

      expect(outgoingCalls, hasLength(3));
      expect(lastArgs()['hasTrack'], isTrue);
      expect(lastArgs()['isPlaying'], isFalse);

      // Queue cleared.
      stateController.add(MediaState(null, PlaybackState(playing: false), FadeDirection.none));
      await pumpEventQueue();

      expect(outgoingCalls, hasLength(4));
      expect(lastArgs()['hasTrack'], isFalse);
      expect(lastArgs()['isPlaying'], isFalse);

      await service.dispose();
    });

    test('updates localized tooltips when locale changes', () async {
      Locale activeLocale = const Locale('en');
      final service = WindowsTaskbarService(
        channel: channel,
        stateStream: stateController.stream,
        localizationsResolver: () => TrayService.resolveLocalizations(
          preferredLocale: activeLocale,
          systemLocales: const [Locale('en')],
        ),
        supportedOverride: true,
      );

      service.init(listenToLocale: false);
      await pumpEventQueue();
      expect(outgoingCalls, hasLength(1));

      final enPlayPause = lastArgs()['playPauseTooltip'] as String;

      activeLocale = const Locale('it');
      await service.refreshToolbar(force: true);

      expect(outgoingCalls, hasLength(2));
      final itPlayPause = lastArgs()['playPauseTooltip'] as String;
      expect(itPlayPause, isNotEmpty);
      expect(itPlayPause, isNot(equals(enPlayPause)));

      await service.dispose();
    });

    test('routes native button clicks to playback actions', () async {
      int prevCount = 0;
      int toggleCount = 0;
      int nextCount = 0;

      final service = WindowsTaskbarService(
        channel: channel,
        stateStream: stateController.stream,
        onPrevious: () async => prevCount++,
        onTogglePlayback: () async => toggleCount++,
        onNext: () async => nextCount++,
        supportedOverride: true,
      );

      service.init(listenToLocale: false);
      await pumpEventQueue();

      Future<void> sendClick(String button) async {
        final ByteData? message = const StandardMethodCodec().encodeMethodCall(
          MethodCall('onButtonClicked', button),
        );
        await TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger.handlePlatformMessage(
          WindowsTaskbarService.channelName,
          message,
          (_) {},
        );
      }

      await sendClick('previous');
      expect(prevCount, 1);
      expect(toggleCount, 0);
      expect(nextCount, 0);

      await sendClick('togglePlayback');
      expect(prevCount, 1);
      expect(toggleCount, 1);
      expect(nextCount, 0);

      await sendClick('next');
      expect(prevCount, 1);
      expect(toggleCount, 1);
      expect(nextCount, 1);

      await service.dispose();
    });
  });
}
