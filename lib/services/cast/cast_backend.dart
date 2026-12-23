/// The seam between Finamp and the Chromecast sender plugin.
///
/// Nothing outside `lib/services/cast/` may import `flutter_chrome_cast`;
/// the plugin is confined to `flutter_chrome_cast_adapter.dart`. If that
/// plugin ever stalls, only the adapter needs replacing.
library;

import 'dart:async';

/// What the receiver is doing — the shape the player UI mirrors while casting.
enum CastPlayerState { unknown, idle, buffering, playing, paused }

enum CastConnectionState { disconnected, connecting, connected, disconnecting }

class CastBackendException implements Exception {
  final String message;

  CastBackendException(this.message);

  @override
  String toString() => "CastBackendException: $message";
}

/// A discovered Chromecast / Cast-enabled device.
class CastDevice {
  /// Receiver-unique id; stable for the device's lifetime.
  final String id;
  final String name;
  final String? modelName;

  const CastDevice({required this.id, required this.name, this.modelName});
}

/// One queue item handed to a Cast receiver.
///
/// [contentId] is Finamp's own queue-item id (`FinampQueueItem.id`): the
/// receiver echoes it back in media status, which is how cast playback state
/// gets mapped back onto the local queue.
class CastTrack {
  final String contentId;

  /// A URL the receiver can fetch on its own (auth lives in the query
  /// string).
  final Uri url;
  final String contentType;
  final String? title;
  final String? artist;
  final String? album;

  /// Album art the receiver can fetch on its own. Must carry its own auth
  /// (ApiKey query param) — header-authenticated URLs 401 on the receiver.
  final Uri? imageUrl;
  final Duration? duration;

  /// Receiver hint: pre-buffer this track this long before the previous one
  /// ends (smooths queue transitions on the default receiver).
  final Duration? preLoadTime;

  /// True for HLS transcode streams (`main.m3u8`) so the receiver picks the
  /// right demuxer/segment format.
  final bool isHls;

  const CastTrack({
    required this.contentId,
    required this.url,
    required this.contentType,
    this.title,
    this.artist,
    this.album,
    this.imageUrl,
    this.duration,
    this.preLoadTime,
    this.isHls = false,
  });
}

/// Snapshot of receiver state.
class CastSessionState {
  /// contentId of the currently active track (maps back to the local queue).
  final String? contentId;
  final CastPlayerState playerState;
  final Duration position;
  final Duration? duration;

  /// Speaker (device) volume, 0.0–1.0.
  final double? volume;
  final bool muted;

  /// Index into the pushed queue; null when unknown.
  final int? queueIndex;

  const CastSessionState({
    this.contentId,
    this.playerState = CastPlayerState.unknown,
    this.position = Duration.zero,
    this.duration,
    this.volume,
    this.muted = false,
    this.queueIndex,
  });

  // Value equality so ValueNotifier change detection and stream distinct()
  // actually dedupe (the adapter emits position-only refreshes).
  @override
  bool operator ==(Object other) =>
      identical(this, other) ||
      other is CastSessionState &&
          other.contentId == contentId &&
          other.playerState == playerState &&
          other.position == position &&
          other.duration == duration &&
          other.volume == volume &&
          other.muted == muted &&
          other.queueIndex == queueIndex;

  @override
  int get hashCode => Object.hash(contentId, playerState, position, duration, volume, muted, queueIndex);
}

/// What a Cast backend must provide. Implemented by
/// `FlutterChromeCastAdapter` (the only plugin-touching file) and by the
/// no-op backend `CastService` uses on desktop.
abstract class CastBackend {
  /// One-time platform setup (plugin options). Implementations guard against
  /// double initialization. Must be called before anything else.
  Future<void> initialize();

  /// Discovered devices. Implementations should also cache them by
  /// [CastDevice.id] so [connect] can resolve a device without plugin types
  /// crossing the seam.
  Stream<List<CastDevice>> get deviceStream;

  Stream<CastConnectionState> get connectionStateStream;

  /// The device currently connected, null when disconnected.
  Stream<CastDevice?> get connectedDeviceStream;

  /// Receiver playback state; null when nothing is loaded.
  Stream<CastSessionState?> get sessionStateStream;

  /// Start scanning for receivers. [activeScan] requests an active Android
  /// scan (finds receivers a passive scan misses); no-op on iOS.
  Future<void> startDiscovery({bool activeScan = false});

  Future<void> stopDiscovery();

  /// [device] must come from [deviceStream] (the adapter resolves it from
  /// its discovery cache).
  Future<void> connect(CastDevice device);

  Future<void> disconnect();

  /// Replace the receiver's whole queue. [startIndex]/[startPosition] pick
  /// where playback begins (the locally-playing track + position).
  /// [autoPlayFirst]: true starts the queue immediately (first item autoplay);
  /// false loads it loaded-but-paused and leaves starting it to the sender.
  Future<void> loadQueue(
    List<CastTrack> tracks, {
    required int startIndex,
    Duration startPosition = Duration.zero,
    bool autoPlayFirst = false,
  });

  /// Insert [tracks] after the receiver's currently-playing item. Callers
  /// must only do this when the current item is the LAST item of the existing
  /// queue — then "after current" is exactly the end and play order stays
  /// exact (GMS has no positional insert).
  Future<void> insertQueueItems(List<CastTrack> tracks);

  Future<void> play();
  Future<void> pause();
  Future<void> stop();
  Future<void> seek(Duration position);
  Future<void> skipToNext();
  Future<void> skipToPrevious();

  /// Volume of the Cast device (the speaker), 0.0–1.0.
  Future<void> setDeviceVolume(double volume);

  /// Real speaker (device) volume 0.0–1.0 observed from the cast session
  /// (snapshots at session-event time). Null until the first real reading.
  /// Never seed this from media status: its "volume" field is the stream
  /// (fade) volume, not the device volume.
  Stream<double?> get deviceVolumeStream;

  /// Reads the speaker's current device volume (0.0–1.0) on demand, or null
  /// when no session is connected. Unlike [deviceVolumeStream] (snapshots at
  /// session-event time) this is fresh — use it before every volume command.
  Future<double?> readDeviceVolume();
}
