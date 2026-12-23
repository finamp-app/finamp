import 'dart:async';
import 'dart:io';

// The ONLY file in the app allowed to import the Cast plugin. The umbrella
// import is deliberate: this file is the plugin's containment boundary, and
// selective imports would just spread the same surface across several files.
import 'package:flutter/services.dart';
import 'package:flutter_chrome_cast/flutter_chrome_cast.dart';
import 'package:logging/logging.dart';
import 'package:rxdart/rxdart.dart';

import 'cast_backend.dart';

/// [CastBackend] implemented on top of `flutter_chrome_cast` (which wraps the
/// official Google Cast SDKs for Android and iOS).
///
/// Must only be constructed on Android/iOS — `CastService` substitutes a
/// no-op backend on desktop (the plugin declares neither platform).
class FlutterChromeCastAdapter implements CastBackend {
  final _logger = Logger("FlutterChromeCastAdapter");

  bool _initialized = false;
  Duration _latestPosition = Duration.zero;
  GoggleCastMediaStatus? _lastStatus;

  /// id -> plugin device, filled from [deviceStream] so [connect] can accept
  /// a plain [CastDevice] without plugin types crossing the seam.
  final _devicesById = <String, GoogleCastDevice>{};

  // `.instance` returns the platform-interface type, not the facade class —
  // the facades exist only to pick the Android/iOS implementation.
  GoogleCastDiscoveryManagerPlatformInterface get _discovery => GoogleCastDiscoveryManager.instance;
  GoogleCastSessionManagerPlatformInterface get _sessions => GoogleCastSessionManager.instance;
  GoogleCastRemoteMediaClientPlatformInterface get _client => GoogleCastRemoteMediaClient.instance;

  @override
  Future<void> initialize() async {
    if (_initialized) return;
    _initialized = true;
    _logger.info("initializing cast context");

    if (Platform.isIOS) {
      await GoogleCastContext.instance.setSharedInstanceWithOptions(
        IOSGoogleCastOptions(
          GoogleCastDiscoveryCriteriaInitialize.initWithApplicationID(
            GoogleCastDiscoveryCriteria.kDefaultApplicationId,
          ),
          // Music must keep playing with the screen off.
          suspendSessionsWhenBackgrounded: false,
          // Discovery is driven by the device picker, not autostart (battery).
          disableDiscoveryAutostart: true,
        ),
      );
    } else if (Platform.isAndroid) {
      // NOTE: GoogleCastOptionsAndroid only exposes appId +
      // stopCastingOnAppTerminated; suspendSessionsWhenBackgrounded cannot be
      // set through its constructor (plugin limitation — the base default
      // `true` is what gets sent). Background playback on Android needs
      // verification; if sessions really do suspend there, the plugin needs
      // a patch or an upstream PR.
      await GoogleCastContext.instance.setSharedInstanceWithOptions(
        GoogleCastOptionsAndroid(
          appId: GoogleCastDiscoveryCriteria.kDefaultApplicationId,
          stopCastingOnAppTerminated: false,
        ),
      );
    }
    _logger.info("cast context initialized");
  }

  @override
  Stream<List<CastDevice>> get deviceStream => _discovery.devicesStream.map((devices) {
        for (final device in devices) {
          _devicesById[device.deviceID] = device;
        }
        return devices.map(_toCastDevice).toList();
      });

  @override
  Stream<CastConnectionState> get connectionStateStream => _sessions.currentSessionStream
      .map((session) => _mapConnectState(session?.connectionState));

  @override
  Stream<CastDevice?> get connectedDeviceStream => _sessions.currentSessionStream.map((session) {
        final device = session?.device;
        return device == null ? null : _toCastDevice(device);
      });

  @override
  Stream<CastSessionState?> get sessionStateStream {
    // Media status carries no position — playerPositionStream is the position
    // source. Merge both so UI progress keeps moving between status events;
    // CastSessionState's == makes distinct() dedupe meaningfully.
    CastSessionState? combine(GoggleCastMediaStatus? status, Duration position) {
      if (status == null) return null;
      return CastSessionState(
        contentId: status.mediaInformation?.contentId,
        playerState: _mapPlayerState(status.playerState),
        position: position,
        // NOTE: NOT the speaker's device volume — this is
        // MediaStatus.getStreamVolume(), the stream (fade) volume, which
        // stays 1.0 unless a fade is applied. Treating it as the device
        // volume would send the speaker to 100%. The real device volume
        // comes from [deviceVolumeStream] / [readDeviceVolume] below.
        volume: status.volume.toDouble(),
        muted: status.isMuted,
        queueIndex: _queueIndexOf(status.currentItemId),
      );
    }

    final statusEvents = _client.mediaStatusStream.map((status) {
      _lastStatus = status;
      // Raw receiver events — proves whether media status is flowing at all.
      _logger.info(
        "mediaStatus: contentId=${status?.mediaInformation?.contentId} state=${status?.playerState} "
        "idleReason=${status?.idleReason} hasMedia=${status?.mediaInformation != null} vol=${status?.volume}",
      );
      return combine(status, _latestPosition);
    }).handleError((Object e) => _logger.warning("mediaStatusStream error", e));
    final positionEvents = _client.playerPositionStream.map((position) {
      _latestPosition = position;
      return combine(_lastStatus, position);
    }).handleError((Object e) => _logger.warning("playerPositionStream error", e));
    return Rx.merge([statusEvents, positionEvents]).distinct();
  }

  @override
  Future<void> startDiscovery({bool activeScan = false}) => _discovery.startDiscovery(activeScan: activeScan);

  @override
  Future<void> stopDiscovery() => _discovery.stopDiscovery();

  @override
  Future<void> connect(CastDevice device) async {
    final pluginDevice = _devicesById[device.id];
    if (pluginDevice == null) {
      throw CastBackendException(
        "'${device.name}' is no longer in the discovery cache — reopen the device picker and retry.",
      );
    }
    _logger.info("starting session with ${device.name}");
    await _sessions.startSessionWithDevice(pluginDevice);
    _logger.info("session started with ${device.name}");
  }

  @override
  Future<void> disconnect() => _sessions.endSessionAndStopCasting();

  @override
  Future<void> loadQueue(
    List<CastTrack> tracks, {
    required int startIndex,
    Duration startPosition = Duration.zero,
    bool autoPlayFirst = false,
  }) async {
    // Unless the caller wants immediate playback, mark the first item
    // autoplay=false so the receiver loads loaded-but-paused and the sender
    // decides when to play. See _toQueueItems / _AutoPlayAwareQueueItem.
    final items = _toQueueItems(tracks, suppressAutoplayOnFirst: !autoPlayFirst);
    _logger.info(
      "queueLoadItems: ${items.length} items, startIndex=$startIndex, startPosition=$startPosition, autoPlayFirst=$autoPlayFirst",
    );
    await _client.queueLoadItems(
      items,
      options: GoogleCastQueueLoadOptions(
        startIndex: startIndex,
        playPosition: startPosition,
        // TODO: map Finamp's playback order (shuffle/repeat) here.
        repeatMode: GoogleCastMediaRepeatMode.off,
      ),
    );
    _logger.info("queueLoadItems completed");
  }

  @override
  Future<void> insertQueueItems(List<CastTrack> tracks) async {
    _logger.info("queueInsertItems: ${tracks.length} items");
    await _client.queueInsertItems(_toQueueItems(tracks));
    _logger.info("queueInsertItems completed");
  }

  /// Converts [tracks] into plugin queue items.
  ///
  /// [suppressAutoplayOnFirst] marks the first item `autoplay=false` so the
  /// receiver loads the queue without auto-starting playback — the user
  /// presses play to begin. Only the first item is marked: per the Cast SDK,
  /// the first item's autoplay decides whether a queue load begins playing,
  /// while later items keep `autoplay=true` so the queue still auto-advances
  /// between tracks. Inserted extension chunks never suppress (all future).
  List<GoogleCastQueueItem> _toQueueItems(
    List<CastTrack> tracks, {
    bool suppressAutoplayOnFirst = false,
  }) =>
      tracks.asMap().entries.map((entry) {
        final track = entry.value;
        return _AutoPlayAwareQueueItem(
          mediaInformation: GoogleCastMediaInformation(
            // Finamp's queue-item id — echoed back in media status so
            // receiver state maps onto the local queue.
            contentId: track.contentId,
            streamType: CastMediaStreamType.buffered,
            contentType: track.contentType,
            // The actual stream URL; contentId stays ours.
            contentUrl: track.url,
            duration: track.duration,
            metadata: GoogleCastMusicMediaMetadata(
              title: track.title,
              artist: track.artist,
              albumName: track.album,
              images: track.imageUrl == null ? null : [GoogleCastImage(url: track.imageUrl!)],
            ),
            hlsSegmentFormat: track.isHls ? CastHlsSegmentFormat.fmp4 : null,
          ),
          autoPlay: !(suppressAutoplayOnFirst && entry.key == 0),
          // Pre-buffer hint for smoother transitions on the default receiver.
          preLoadTime: track.preLoadTime,
        );
      }).toList();

  @override
  Future<void> play() => _client.play();

  @override
  Future<void> pause() => _client.pause();

  @override
  Future<void> stop() => _client.stop();

  @override
  Future<void> seek(Duration position) => _client.seek(GoogleCastMediaSeekOption(position: position));

  @override
  Future<void> skipToNext() => _client.queueNextItem();

  @override
  Future<void> skipToPrevious() => _client.queuePrevItem();

  @override
  Future<void> setDeviceVolume(double volume) async {
    // Plugin interface declares this void (fire-and-forget to the native side).
    // This DOES move the speaker: unsafe blasts come from the number fed to
    // it, not from this call.
    _sessions.setDeviceVolume(volume);
  }

  /// Finamp's own native channel (not the plugin's): reads
  /// `CastSession.getVolume()` — the real device volume, on demand. The
  /// plugin exposes no fresh device-volume read; its media-status "volume"
  /// field is the stream (fade) volume, not this.
  static const MethodChannel _castVolumeChannel =
      MethodChannel('com.unicornsonlsd.finamp/cast_volume');

  @override
  Stream<double?> get deviceVolumeStream =>
      _sessions.currentSessionStream.map((session) => session?.currentDeviceVolume);

  @override
  Future<double?> readDeviceVolume() =>
      _castVolumeChannel.invokeMethod<double?>('getCastDeviceVolume');

  int? _queueIndexOf(int? itemId) {
    if (itemId == null) return null;
    final index = _client.queueItems.indexWhere((item) => item.itemId == itemId);
    return index < 0 ? null : index;
  }

  CastDevice _toCastDevice(GoogleCastDevice device) => CastDevice(
        id: device.deviceID,
        name: device.friendlyName,
        modelName: device.modelName,
      );

  CastConnectionState _mapConnectState(GoogleCastConnectState? state) => switch (state) {
        GoogleCastConnectState.connected => CastConnectionState.connected,
        GoogleCastConnectState.connecting => CastConnectionState.connecting,
        GoogleCastConnectState.disconnecting => CastConnectionState.disconnecting,
        _ => CastConnectionState.disconnected,
      };

  CastPlayerState _mapPlayerState(CastMediaPlayerState state) => switch (state) {
        CastMediaPlayerState.playing => CastPlayerState.playing,
        CastMediaPlayerState.paused => CastPlayerState.paused,
        CastMediaPlayerState.buffering || CastMediaPlayerState.loading => CastPlayerState.buffering,
        CastMediaPlayerState.idle => CastPlayerState.idle,
        _ => CastPlayerState.unknown,
      };
}

/// A [GoogleCastQueueItem] whose [autoPlay] flag reaches the native side on
/// both platforms.
///
/// Plugin bug (flutter_chrome_cast 2.0.0): `GoogleCastQueueItem.toMap()`
/// serializes the flag only under the key `autoplay`. iOS reads `autoplay`
/// (correct), but the Android native side (`QueueItemsExtensions.kt`) reads
/// `map["autoPlay"]` — a key that is never present — so Android always falls
/// back to `setAutoplay(true)` and the receiver auto-plays every loaded queue
/// even when the app asked it not to. This subclass adds the `autoPlay` key
/// Android reads while keeping `autoplay` for iOS.
class _AutoPlayAwareQueueItem extends GoogleCastQueueItem {
  _AutoPlayAwareQueueItem({
    required super.mediaInformation,
    super.autoPlay,
    super.preLoadTime,
  });

  @override
  Map<String, dynamic> toMap() {
    final map = super.toMap(); // 'autoplay' — read by the iOS native side
    map['autoPlay'] = autoPlay; // 'autoPlay' — read by the Android native side
    return map;
  }
}
