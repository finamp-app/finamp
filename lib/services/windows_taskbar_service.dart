import 'dart:async';
import 'dart:io';

import 'package:finamp/l10n/app_localizations.dart';
import 'package:finamp/services/finamp_settings_helper.dart';
import 'package:finamp/services/media_state_stream.dart';
import 'package:finamp/services/music_player_background_task.dart';
import 'package:finamp/services/tray_service.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:get_it/get_it.dart';
import 'package:logging/logging.dart';

/// Synchronizes playback state and localized tooltips with the Windows Shell
/// Thumbnail Toolbar (`ITaskbarList3`) hosted by the native runner, and routes
/// button clicks back to [MusicPlayerBackgroundTask].
class WindowsTaskbarService {
  static final _logger = Logger("WindowsTaskbarService");

  static const channelName = "com.unicornsonlsd.finamp/windows_taskbar";

  static bool get isSupported => Platform.isWindows;

  WindowsTaskbarService({
    this.channel = const MethodChannel(channelName),
    this.stateStream,
    this.onPrevious,
    this.onTogglePlayback,
    this.onNext,
    this.localizationsResolver = TrayService.resolveLocalizations,
    this.supportedOverride,
  });

  @visibleForTesting
  final MethodChannel channel;

  @visibleForTesting
  final Stream<MediaState>? stateStream;

  @visibleForTesting
  final Future<void> Function()? onPrevious;

  @visibleForTesting
  final Future<void> Function()? onTogglePlayback;

  @visibleForTesting
  final Future<void> Function()? onNext;

  @visibleForTesting
  final AppLocalizations Function() localizationsResolver;

  @visibleForTesting
  final bool? supportedOverride;

  StreamSubscription<MediaState>? _mediaStateSubscription;
  bool _hasTrack = false;
  bool _isPlaying = false;
  String? _lastSignature;

  MusicPlayerBackgroundTask get _audioHandler => GetIt.instance<MusicPlayerBackgroundTask>();

  bool get _enabled => supportedOverride ?? isSupported;

  void init({bool listenToLocale = true}) {
    if (!_enabled) return;

    channel.setMethodCallHandler(_handleMethodCall);

    if (listenToLocale && GetIt.instance.isRegistered<ProviderContainer>()) {
      final container = GetIt.instance<ProviderContainer>();
      container.listen(finampSettingsProvider.locale, (_, _) {
        _lastSignature = null;
        unawaited(_pushToolbarState());
      });
    }

    final stream = stateStream ?? mediaStateStream;
    _mediaStateSubscription = stream.listen((state) {
      _hasTrack = state.mediaItem != null;
      _isPlaying = state.playbackState.playing && state.fadeDirection != FadeDirection.fadeOut;
      unawaited(_pushToolbarState());
    });

    unawaited(_pushToolbarState());
  }

  Future<void> dispose() async {
    await _mediaStateSubscription?.cancel();
    _mediaStateSubscription = null;
    channel.setMethodCallHandler(null);
  }

  Future<Object?> _handleMethodCall(MethodCall call) async {
    if (call.method != "onButtonClicked") return null;

    final button = call.arguments as String?;
    switch (button) {
      case "previous":
        await (onPrevious ?? _audioHandler.skipToPrevious)();
      case "togglePlayback":
        await (onTogglePlayback ?? _audioHandler.togglePlayback)();
      case "next":
        await (onNext ?? _audioHandler.skipToNext)();
      default:
        _logger.warning("Unknown taskbar toolbar button: $button");
    }
    return null;
  }

  /// Refreshes the toolbar state on the native side, forcing a resend even if
  /// the state signature has not changed when [force] is true.
  @visibleForTesting
  Future<void> refreshToolbar({bool force = false}) {
    if (force) {
      _lastSignature = null;
    }
    return _pushToolbarState();
  }

  Future<void> _pushToolbarState() async {
    final l10n = localizationsResolver();
    final signature = "${l10n.localeName}|$_hasTrack|$_isPlaying";
    if (signature == _lastSignature) return;
    _lastSignature = signature;

    try {
      await channel.invokeMethod<void>("updateToolbar", <String, Object>{
        "hasTrack": _hasTrack,
        "isPlaying": _isPlaying,
        "prevTooltip": l10n.skipToPreviousTrackButtonTooltip,
        "playPauseTooltip": l10n.togglePlaybackButtonTooltip,
        "nextTooltip": l10n.skipToNextTrackButtonTooltip,
      });
    } on MissingPluginException {
      // Expected in headless test environments without the native runner.
    } catch (e, stack) {
      _logger.warning("Failed to update Windows taskbar toolbar", e, stack);
    }
  }
}
