import 'dart:async';

import 'package:finamp/components/global_snackbar.dart';
import 'package:flutter/foundation.dart';
import 'package:get_it/get_it.dart';
import 'package:logging/logging.dart';

import '../../models/finamp_models.dart';
import '../../utils/platform_helper.dart';
import '../music_player_background_task.dart';
import '../queue_service.dart';
import 'cast_backend.dart';
import 'cast_metadata_builder.dart';
import 'cast_url_builder.dart';
import 'flutter_chrome_cast_adapter.dart';

/// App-level cast coordination: discovery lifecycle, connect/disconnect,
/// queue hand-off, and cached state that the player facade and UI read
/// from.
///
/// Desktop: the plugin declares neither platform, so [CastService] runs
/// against a no-op backend and [isSupported] is false — UI should hide all
/// cast affordances there.
class CastService {
  final _logger = Logger("CastService");
  final CastBackend _backend;
  bool _initialized = false;
  bool _backendWired = false;

  /// Cached connection state for synchronous UI reads.
  final ValueNotifier<CastConnectionState> connectionState = ValueNotifier(CastConnectionState.disconnected);

  /// Cached connected device for synchronous UI reads.
  final ValueNotifier<CastDevice?> connectedDevice = ValueNotifier(null);

  /// Cached receiver playback state for synchronous UI reads.
  final ValueNotifier<CastSessionState?> sessionState = ValueNotifier(null);

  /// Latest REAL speaker (device) volume (0.0–1.0) observed from the cast
  /// session. Null until the first real reading. Never seeded from media
  /// status — its "volume" field is the stream (fade) volume, not the device
  /// volume.
  final ValueNotifier<double?> deviceVolume = ValueNotifier(null);

  /// True from the moment a cast session takes over the UI until it is
  /// released (user stops casting, or the receiver drops the session). While
  /// true, the player handler routes transport commands to the receiver and
  /// mirrors receiver state into its streams.
  final ValueNotifier<bool> castModeActive = ValueNotifier(false);

  /// The queue as pushed to the receiver — fixed at push time (v1 does not
  /// re-sync on queue edits, except for mid-cast appends pulled in at the
  /// extension boundary (radio top-ups; see [_syncSnapshotWith]). Removals and
  /// reorders are still not re-synced. Parallel to the pushed
  /// tracks; used to map the receiver's contentId back to Finamp queue items.
  List<FinampQueueItem> _castQueueItems = const [];

  /// contentId -> index in [_castQueueItems] (O(1) lookups on status events).
  Map<String, int> _castQueueIndexById = const {};

  /// Full-queue index one past the last item the receiver currently has.
  int _castQueueReceiverEnd = 0;
  bool _extensionInFlight = false;
  int? _lastExtendedFullIndex;

  /// The receiver (Default Media Receiver — a small web app on the speaker)
  /// ignores large QueueLoads entirely: a 334-item load produces zero media
  /// activity (hasMedia=false, then silence), while a 10-item load processes
  /// item by item. So the queue starts as a small window and grows via small
  /// inserts.
  static const int _castInitialWindowSize = 20;

  /// Items per extension insert. Inserts land *after the current item* (GMS
  /// has no positional insert), so they're only sent when the current item is
  /// the last one in the receiver's queue — then "after current" is exactly
  /// the end and play order stays exact.
  static const int _castExtensionChunkSize = 5;

  /// Full-queue index of the receiver's currently-active track, resolved
  /// from the contentId mirror — NOT from the receiver's own queueIndex,
  /// which is unreliable through the plugin (it maps to a constant 1 for
  /// every track, poisoning QueueService's current-track derivation and
  /// pinning the UI to one song while the speaker advanced).
  int? _castCurrentFullIndex;

  String? _lastCastContentId;
  CastPlayerState? _lastLoggedPlayerState;
  StreamSubscription<CastSessionState?>? _sessionSub;

  /// Whether casting can run on this platform. Instance field (not just the
  /// static getter) so tests on desktop hosts can exercise the real logic.
  final bool supported;

  CastService({CastBackend? backend, bool? supported})
      : supported = supported ?? !isDesktop,
        _backend = backend ?? (isDesktop ? _NoopCastBackend() : FlutterChromeCastAdapter());

  static bool get isSupported => !isDesktop;

  bool get isCasting => connectionState.value == CastConnectionState.connected;

  /// Discovered devices — feed this to the device picker.
  Stream<List<CastDevice>> get devices => _backend.deviceStream;

  /// Initialize the backend and start mirroring its streams. Idempotent;
  /// called implicitly by [startDiscovery] and [connect].
  Future<void> ensureReady() async {
    if (_initialized || !supported) return;
    _initialized = true;
    try {
      await _backend.initialize();
      _wireBackend();
    } catch (e, st) {
      _initialized = false; // allow retry on next picker open
      _logger.severe("Cast backend initialization failed: $e", e, st);
    }
  }

  void _wireBackend() {
    if (_backendWired) return;
    _backendWired = true;
    _backend.connectionStateStream.listen(
      (state) {
        _logger.info("connectionState: ${connectionState.value} -> $state");
        connectionState.value = state;
        // Receiver dropped the session (stopped from Google Home, powered
        // off, ...): release cast mode so the handler stops routing to it.
        if (state == CastConnectionState.disconnected && castModeActive.value) {
          _logger.info("cast session dropped by receiver; releasing cast mode");
          castModeActive.value = false;
          _lastCastContentId = null;
          _watchdogStop();
        }
      },
      onError: (Object e) => _logger.warning("connectionStateStream error", e),
    );
    _backend.connectedDeviceStream.listen(
      (device) => connectedDevice.value = device,
      onError: (Object e) => _logger.warning("connectedDeviceStream error", e),
    );
    _backend.sessionStateStream.listen(
      (state) => sessionState.value = state,
      onError: (Object e) => _logger.warning("sessionStateStream error", e),
    );
    _backend.deviceVolumeStream.listen(
      (volume) {
        if (volume != null) deviceVolume.value = volume;
      },
      onError: (Object e) => _logger.warning("deviceVolumeStream error", e),
    );
  }

  /// Open the device picker: initialize if needed, then start scanning.
  /// [activeScan] requests an active Android scan; no-op on iOS.
  Future<void> startDiscovery({bool activeScan = true}) async {
    if (!supported) return;
    await ensureReady();
    try {
      await _backend.startDiscovery(activeScan: activeScan);
    } catch (e, st) {
      _logger.severe("startDiscovery failed", e, st);
    }
  }

  /// Close the device picker: stop scanning (battery).
  Future<void> stopDiscovery() async {
    if (!supported) return;
    try {
      await _backend.stopDiscovery();
    } catch (e, st) {
      _logger.severe("stopDiscovery failed", e, st);
    }
  }

  /// [device] must come from [devices] (the picker's source).
  Future<void> connect(CastDevice device) async {
    if (!supported) return;
    await ensureReady();
    try {
      await _backend.connect(device);
    } catch (e, st) {
      _logger.severe("connect to ${device.name} failed", e, st);
      rethrow; // UI shows a snackbar
    }
  }

  Future<void> disconnect() async {
    if (!supported) return;
    try {
      await _backend.disconnect();
    } catch (e, st) {
      _logger.severe("disconnect failed", e, st);
    }
  }

  /// Start casting: connect, hand the current queue (in effective playback
  /// order) to the receiver, and flip the handler into cast mode.
  ///
  /// Order matters: capture index/position and pause the local player
  /// BEFORE [castModeActive] flips, so those calls still route locally.
  Future<void> startCasting(CastDevice device) async {
    if (!supported) return;
    if (castModeActive.value) await stopCasting();
    _castQueueReceiverEnd = 0;
    _lastExtendedFullIndex = null;
    _castCurrentFullIndex = null;
    _extensionInFlight = false;

    final handler = GetIt.instance<MusicPlayerBackgroundTask>();
    // Nothing loaded into the player = nothing to hand to the receiver; fail
    // before connecting so the user gets a clear snackbar instead of a dead
    // tap.
    if (handler.sequenceState.sequence.isEmpty) {
      _logger.warning("startCasting: player queue is empty");
      throw CastBackendException(GlobalSnackbar.requireL10n.castNothingToCast);
    }

    _logger.info("startCasting: ${device.name} (${device.id})");
    await ensureReady();
    await connect(device); // rethrows -> UI snackbar
    // The plugin's startSessionWithDevice resolves when the session object is
    // created, NOT when the connection is up. Pushing the queue in that window
    // loses the commands — queueLoad can complete before connectionState
    // reaches `connected` and the receiver ends up with no media. Wait for the
    // real state.
    final connected = await waitForConnected();
    if (!connected) {
      _logger.severe("startCasting: never reached 'connected' state");
      throw CastBackendException(GlobalSnackbar.requireL10n.castConnectFailed(device.name));
    }
    _logger.info("startCasting: connected to ${device.name}");

    // Playback-position index + position in the (still local) player's space.
    final startIndex = handler.queueIndex ?? 0;
    final startPosition = handler.playbackPosition;
    _logger.info("startCasting: startIndex=$startIndex startPosition=$startPosition");

    // Pause locally *before* the flag flips: handler.pause() still routes to
    // the local player at this point.
    await handler.pause();
    _logger.info("startCasting: local player paused");

    castModeActive.value = true;
    _subscribeSessionState();

    try {
      await _pushCurrentQueue(handler, startIndex: startIndex, startPosition: startPosition);
      _logger.info("startCasting: queue pushed");
      // Deliberately NO play() here: the queue is handed to the receiver
      // loaded-but-not-playing, and playback starts when the user presses
      // play (the phone's transport routes to the receiver in cast mode).
    } catch (e, st) {
      _logger.severe("queue push failed; releasing cast mode", e, st);
      castModeActive.value = false;
      rethrow;
    }
  }

  /// Release cast mode and end the session.
  ///
  /// [handOffPosition]: when true (user-initiated stop from the picker),
  /// position the phone at the receiver's current track + position instead of
  /// leaving it paused where casting started — but deliberately *without*
  /// starting playback. Stopping a cast must never make music start on its
  /// own; the user presses play to continue on the phone. Receiver-side
  /// disconnects never touch the local player — the user may have stopped for
  /// silence.
  Future<void> stopCasting({bool handOffPosition = false}) async {
    _logger.info("stopCasting (handOffPosition=$handOffPosition)");
    final resumeIndex = _castCurrentFullIndex;
    final resumePosition = sessionState.value?.position;

    castModeActive.value = false;
    _lastCastContentId = null;
    _castQueueItems = const [];
    _castQueueIndexById = const {};
    _castQueueReceiverEnd = 0;
    _lastExtendedFullIndex = null;
    _castCurrentFullIndex = null;
    _watchdogStop();
    await _sessionSub?.cancel();
    _sessionSub = null;
    await disconnect();

    if (handOffPosition && resumeIndex != null) {
      final handler = GetIt.instance<MusicPlayerBackgroundTask>();
      try {
        // Cast mode is already released, so these route locally. The local
        // queue was never torn down, so the index is still valid (unless the
        // queue was edited mid-cast — hence the catch). Seek only: the phone
        // waits paused for the user — no auto-play on stop.
        await handler.skipToIndex(resumeIndex);
        if (resumePosition != null && resumePosition > Duration.zero) {
          await handler.seek(resumePosition);
        }
      } catch (e, st) {
        _logger.severe("position hand-off on stop failed", e, st);
      }
    }
  }

  /// Full-queue index of the track the receiver is currently on (null until
  /// the first status resolves). The handler exposes this as its queueIndex
  /// while casting.
  int? get castCurrentFullIndex => _castCurrentFullIndex;

  /// Completes when [connectionState] reaches [CastConnectionState.connected],
  /// or fails fast on disconnect / times out (returns false).
  Future<bool> waitForConnected({Duration timeout = const Duration(seconds: 8)}) async {
    if (connectionState.value == CastConnectionState.connected) return true;
    final completer = Completer<bool>();
    void listener() {
      if (completer.isCompleted) return;
      switch (connectionState.value) {
        case CastConnectionState.connected:
          completer.complete(true);
        case CastConnectionState.disconnected:
        case CastConnectionState.disconnecting:
          completer.complete(false);
        case CastConnectionState.connecting:
          break;
      }
    }

    connectionState.addListener(listener);
    final timer = Timer(timeout, () {
      if (!completer.isCompleted) completer.complete(false);
    });
    final result = await completer.future;
    timer.cancel();
    connectionState.removeListener(listener);
    return result;
  }

  Future<void> _pushCurrentQueue(
    MusicPlayerBackgroundTask handler, {
    required int startIndex,
    required Duration startPosition,
    bool autoPlayFirst = false,
  }) async {
    // Effective playback order: shuffle-aware ordering of the queue's tags.
    // shuffleIndices[k] is the sequence index played at position k (same
    // mapping _transformEvent uses for PlaybackState.queueIndex). Sequence
    // elements are IndexedAudioSources tagged with their FinampQueueItem
    // (same access as music_player_background_task.dart:513).
    final sequence = handler.sequenceState.sequence;
    FinampQueueItem? tagAt(int sequenceIndex) => sequence[sequenceIndex].tag as FinampQueueItem?;
    final ordered = handler.shuffleModeEnabled
        ? handler.shuffleIndices.map(tagAt)
        : sequence.map((source) => source.tag as FinampQueueItem?);
    _castQueueItems = ordered.whereType<FinampQueueItem>().toList();

    if (_castQueueItems.isEmpty) {
      _logger.warning("startCasting with an empty queue; releasing cast mode");
      castModeActive.value = false;
      return;
    }

    final tracks = CastMetadataBuilder.buildQueue(
      _castQueueItems,
      urlBuilder: CastUrlBuilder.fromCurrentSession(),
    );
    if (tracks.isNotEmpty) {
      // Redacted (no query params = no ApiKey in logs): proves which server
      // URL the receiver is being handed.
      final first = tracks.first.url;
      _logger.info("first cast URL: ${first.origin}${first.path}");
    }
    // Windowed push: the receiver ignores large QueueLoads (see
    // _castInitialWindowSize), so push a window and grow it via
    // [_maybeExtendReceiverQueue] as playback approaches the window end.
    final start = startIndex.clamp(0, tracks.length - 1);
    final windowEnd = (start + _castInitialWindowSize).clamp(0, tracks.length);
    final window = tracks.sublist(start, windowEnd);
    _castQueueReceiverEnd = windowEnd;
    _castQueueIndexById = {for (var i = 0; i < _castQueueItems.length; i++) _castQueueItems[i].id: i};
    final directCount = window.where((t) => t.contentType != "application/x-mpegURL").length;
    _logger.info(
      "pushing window of ${window.length} items ($directCount direct / ${window.length - directCount} transcode; "
      "shuffle=${handler.shuffleModeEnabled}; first titles: ${window.take(3).map((t) => t.title).join(", ")}); "
      "full queue has ${tracks.length}",
    );
    await pushQueue(
      window,
      startIndex: 0,
      startPosition: startPosition,
      autoPlayFirst: autoPlayFirst,
    );
    // Fresh content on the receiver: fresh grace period, and make sure the
    // stall watchdog is running.
    _watchdogResetWindow();
    _watchdogStart();
  }

  /// Grows the receiver's queue when playback reaches its last item.
  ///
  /// Triggered by contentId (not queueIndex — the receiver reports null
  /// queueIndex during track transitions), and only when
  /// the current item is the last one in the receiver's queue, so the
  /// after-current insert lands exactly at the end and order stays exact.
  ///
  /// A stale snapshot end is not treated as "queue finished": the local
  /// queue can grow mid-cast (radio top-ups append one track per track
  /// change), so the snapshot is refreshed from the live queue before giving
  /// up - otherwise the receiver goes idle at the end of a stale snapshot.
  Future<void> _maybeExtendReceiverQueue(CastSessionState state) async {
    if (!castModeActive.value || _extensionInFlight) return;
    final contentId = state.contentId;
    if (contentId == null) return;
    final fullIndex = _castQueueIndexById[contentId];
    if (fullIndex == null) return; // unknown track (queue edited mid-cast?)
    if (fullIndex != _castQueueReceiverEnd - 1) return; // not at the window end yet
    if (_lastExtendedFullIndex == fullIndex) return; // already extended for this position
    // Refresh a possibly-stale snapshot before declaring the queue pushed
    // out: mid-cast appends only reach the receiver through here. Read
    // lazily - only worth the sequence walk when actually at the end.
    _syncSnapshotWith(_liveQueueItems());
    if (_castQueueReceiverEnd >= _castQueueItems.length) return; // still nothing new

    _extensionInFlight = true;
    _lastExtendedFullIndex = fullIndex;
    try {
      final end = (_castQueueReceiverEnd + _castExtensionChunkSize).clamp(0, _castQueueItems.length);
      final chunk = _castQueueItems.sublist(_castQueueReceiverEnd, end);
      final chunkTracks = CastMetadataBuilder.buildQueue(
        chunk,
        urlBuilder: CastUrlBuilder.fromCurrentSession(),
      );
      await insertQueue(chunkTracks);
      _castQueueReceiverEnd = end;
      _logger.info(
        "extended receiver queue: +${chunk.length} (receiver holds $_castQueueReceiverEnd of ${_castQueueItems.length})",
      );
    } catch (e, st) {
      _logger.severe("receiver queue extension failed", e, st);
    } finally {
      _extensionInFlight = false;
    }
  }

  /// The local queue in sequence order, tagged with their [FinampQueueItem]s.
  /// Mid-cast additions are always appended to the sequence (radio top-ups),
  /// so sequence order is the order new tracks should reach the receiver in.
  List<FinampQueueItem> _liveQueueItems() {
    final handler = GetIt.instance<MusicPlayerBackgroundTask>();
    return handler.sequenceState.sequence
        .map((source) => source.tag as FinampQueueItem?)
        .whereType<FinampQueueItem>()
        .toList();
  }

  /// Appends live-queue tracks the snapshot doesn't have to the snapshot (and
  /// the contentId map), so the windowed extension can insert them.
  ///
  /// Appends only - the snapshot is a prefix of the local sequence at push
  /// time and items are identified by queue-item id. Edits (removals,
  /// reorders) are deliberately not synced: v1 doesn't re-sync queue edits
  /// and the receiver keeps playing what it has. Duplicates within
  /// [liveItems] are added once.
  void _syncSnapshotWith(List<FinampQueueItem> liveItems) {
    final additions = <FinampQueueItem>[];
    final seenIds = <String>{};
    for (final item in liveItems) {
      if (_castQueueIndexById.containsKey(item.id)) continue; // receiver already has it
      if (!seenIds.add(item.id)) continue; // duplicate within this pass
      additions.add(item);
    }
    if (additions.isEmpty) return;

    final baseLength = _castQueueItems.length;
    _castQueueItems = [..._castQueueItems, ...additions];
    final map = Map<String, int>.from(_castQueueIndexById);
    for (var i = 0; i < additions.length; i++) {
      map[additions[i].id] = baseLength + i;
    }
    _castQueueIndexById = map;
    _logger.info(
      "synced receiver queue snapshot from live queue: +${additions.length} tracks (snapshot now ${_castQueueItems.length})",
    );
  }

  /// Test seam: refresh the snapshot from an explicit live queue (the
  /// production path reads it from the registered player handler).
  @visibleForTesting
  void debugSyncSnapshotFrom(List<FinampQueueItem> liveItems) => _syncSnapshotWith(liveItems);

  @visibleForTesting
  List<FinampQueueItem> get debugCastQueueItems => List.unmodifiable(_castQueueItems);

  @visibleForTesting
  Map<String, int> get debugCastQueueIndexById => Map.unmodifiable(_castQueueIndexById);

  // --- Stall watchdog ---
  //
  // The Default Media Receiver can accept a queue, start "playing" for a few
  // hundred milliseconds, then stall: buffering at position 0 with no status
  // events and no idle reason, forever (observed 2026-12-30, twice). Nothing
  // on the phone recovers from that on its own — the only escape was a manual
  // stop + re-cast. This watchdog polls the latest receiver state, detects
  // the stall, and runs a recovery ladder.

  /// Polling interval. A stalled receiver emits no status events, so
  /// detection can't be purely event-driven.
  static const Duration _watchdogTickInterval = Duration(seconds: 2);

  /// How long a suspicious state must persist before it's treated as a
  /// stall. Direct-play starts are 1–2s; the observed stalls lasted forever,
  /// so 10s has margin in both directions.
  static const Duration _stallDetectionWindow = Duration(seconds: 10);

  /// Receiver positions below this count as "never started" — a rebuffer
  /// mid-track has a real position and is left alone (re-pushing would
  /// restart the track and lose the listener's place).
  static const Duration _stallPositionThreshold = Duration(seconds: 2);

  /// Grace after each recovery step before re-checking the receiver.
  static const Duration _recoveryGrace = Duration(seconds: 5);

  Timer? _watchdogTimer;
  DateTime? _stallSince;
  bool _recoveryInFlight = false;
  bool _recoveryExhausted = false;
  int _recoveryAttempts = 0;

  /// Start the polling timer (idempotent). Called after every successful
  /// queue push.
  void _watchdogStart() {
    _watchdogTimer ??= Timer.periodic(_watchdogTickInterval, (_) => _watchdogTick());
  }

  void _watchdogStop() {
    _watchdogTimer?.cancel();
    _watchdogTimer = null;
    _stallSince = null;
    _recoveryExhausted = false;
  }

  /// Fresh content on the receiver: fresh grace period.
  void _watchdogResetWindow() {
    _stallSince = null;
    _recoveryExhausted = false;
  }

  /// One watchdog evaluation. [now] is injectable for tests.
  void _watchdogTick([DateTime? now]) {
    if (!castModeActive.value || _extensionInFlight) return;
    final t = now ?? DateTime.now();
    if (!_receiverNeedsRecovery()) {
      _stallSince = null;
      _recoveryExhausted = false;
      return;
    }
    _stallSince ??= t;
    if (_recoveryInFlight || _recoveryExhausted) return;
    if (t.difference(_stallSince!) >= _stallDetectionWindow) {
      unawaited(_attemptRecovery());
    }
  }

  /// Whether the current receiver state means "needs recovery":
  /// - buffering at (nearly) zero position: the receiver took the queue but
  ///   never started consuming it (the observed stall mode); or
  /// - idle while we still have queue items: the receiver ran out or bailed
  ///   (radio starvation / load failure).
  bool _receiverNeedsRecovery() {
    final s = sessionState.value;
    if (s == null) return false;
    if (s.playerState == CastPlayerState.buffering && s.position < _stallPositionThreshold) return true;
    if (s.playerState == CastPlayerState.idle && _castQueueItems.isNotEmpty) return true;
    return false;
  }

  /// The recovery ladder: ① re-push (cheap, and it pulls live tracks in via
  /// the snapshot sync), ② tear down and rebuild the session (the escape
  /// that worked every time it was done manually), ③ give up with a snackbar
  /// instead of silence.
  Future<void> _attemptRecovery() async {
    if (_recoveryInFlight) return;
    _recoveryInFlight = true;
    _recoveryAttempts++;
    final s = sessionState.value;
    _logger.warning(
      "cast watchdog: receiver stalled (${s?.playerState} at ${s?.position}); recovery attempt $_recoveryAttempts",
    );
    try {
      // ① Re-push. The receiver's own position is the truth here: the local
      // player is frozen and its index is stale.
      try {
        await repushCurrentQueue(startIndex: _castCurrentFullIndex ?? 0);
      } catch (e, st) {
        _logger.severe("watchdog recovery step 1 (re-push) failed", e, st);
      }
      if (await _waitAndRecheck()) return;

      // ② Rebuild the session from scratch.
      final device = connectedDevice.value;
      if (device != null) {
        try {
          await stopCasting(handOffPosition: true);
          await startCasting(device);
          // Let the receiver settle before commanding play: load → paused →
          // play is the sequence that has never failed; play-during-load is
          // the sequence that has.
          await _waitForSettledReceiver(const Duration(seconds: 4));
          await play();
        } catch (e, st) {
          _logger.severe("watchdog recovery step 2 (re-cast) failed", e, st);
        }
        if (await _waitAndRecheck()) return;
      }

      // ③ Nothing worked — say so instead of leaving silence.
      _recoveryExhausted = true;
      if (GlobalSnackbar.navigatorState?.mounted ?? false) {
        GlobalSnackbar.message((context) => GlobalSnackbar.requireL10n.castRecoveryFailed);
      }
      _logger.severe("cast watchdog: all recovery attempts failed; leaving the session as-is");
    } finally {
      _recoveryInFlight = false;
    }
  }

  /// Waits out the recovery grace, then reports whether the receiver is
  /// healthy again (true = recovered).
  Future<bool> _waitAndRecheck() async {
    await Future<void>.delayed(_recoveryGrace);
    return !_receiverNeedsRecovery();
  }

  /// Polls until the receiver reports a settled state (paused or playing),
  /// or [timeout] passes.
  Future<void> _waitForSettledReceiver(Duration timeout) async {
    final deadline = DateTime.now().add(timeout);
    while (DateTime.now().isBefore(deadline)) {
      final s = sessionState.value;
      if (s != null && (s.playerState == CastPlayerState.paused || s.playerState == CastPlayerState.playing)) return;
      await Future<void>.delayed(const Duration(milliseconds: 250));
    }
  }

  /// Test seam: run one watchdog evaluation with an injectable clock.
  @visibleForTesting
  void debugWatchdogTick([DateTime? now]) => _watchdogTick(now);

  /// Test seam: the watchdog's "needs recovery" condition on current state.
  @visibleForTesting
  bool debugReceiverNeedsRecovery() => _receiverNeedsRecovery();

  /// Test seam: whether the watchdog would trigger recovery right now.
  @visibleForTesting
  bool debugShouldTriggerRecovery(DateTime now) {
    if (!_receiverNeedsRecovery()) return false;
    final since = _stallSince;
    if (since == null || _recoveryInFlight || _recoveryExhausted) return false;
    return now.difference(since) >= _stallDetectionWindow;
  }

  /// Test seam: how many recovery attempts have run.
  @visibleForTesting
  int get debugRecoveryAttempts => _recoveryAttempts;

  Future<void> insertQueue(List<CastTrack> tracks) async {
    if (!supported || !castModeActive.value) return;
    await _backend.insertQueueItems(tracks);
  }

  void _subscribeSessionState() {
    _sessionSub ??= _backend.sessionStateStream.listen(
      (state) {
        if (!castModeActive.value || state == null) return;

        // Log track/state changes only (position ticks would be noise).
        if (state.contentId != _lastCastContentId || state.playerState != _lastLoggedPlayerState) {
          _lastLoggedPlayerState = state.playerState;
          _logger.info(
            "cast session state: contentId=${state.contentId} playerState=${state.playerState} "
            "pos=${state.position} queueIndex=${state.queueIndex}",
          );
        }

        // 1) Resolve the current track FIRST: the mirrored playbackState
        //    carries its full-queue index (the receiver's own queueIndex is
        //    unreliable — see _castCurrentFullIndex).
        if (state.contentId != null) {
          final index = _castQueueIndexById[state.contentId];
          if (index != null) _castCurrentFullIndex = index;
          // 2) On track change, mirror the current track into QueueService so
          //    the player screen / now playing bar / lyrics follow the cast.
          if (state.contentId != _lastCastContentId) {
            _lastCastContentId = state.contentId;
            GetIt.instance<QueueService>()
                .onCastCurrentTrackChanged(index == null ? null : _castQueueItems[index]);
          }
        }

        // 3) Mirror receiver playback state into the handler's playbackState
        //    stream (notification progress, UI progress bar, QueueService).
        GetIt.instance<MusicPlayerBackgroundTask>()
            .emitCastPlaybackState(state, queueIndex: _castCurrentFullIndex);

        // 4) Keep the receiver's queue topped up (see _maybeExtendReceiverQueue).
        unawaited(_maybeExtendReceiverQueue(state));
      },
      onError: (Object e) => _logger.warning("sessionStateStream error", e),
    );
  }

  /// Push the whole local queue to the receiver.
  ///
  /// TODO: build the [CastTrack] list from QueueService (codec
  /// allow-list + URL builder + ApiKey image URLs), and have the player
  /// facade pause the local player around this call.
  Future<void> pushQueue(
    List<CastTrack> tracks, {
    required int startIndex,
    Duration startPosition = Duration.zero,
    bool autoPlayFirst = false,
  }) async {
    // Gated on the explicit cast flag, not the mirrored connection state —
    // if the plugin's session stream fails to emit, commands must still route.
    if (!supported || !castModeActive.value) return;
    await _backend.loadQueue(
      tracks,
      startIndex: startIndex,
      startPosition: startPosition,
      autoPlayFirst: autoPlayFirst,
    );
  }

  /// Re-push the handler's current queue to the receiver, starting at
  /// [startIndex] — an index into the queue in *playback* order.
  ///
  /// Used when the local queue is replaced during a cast session (the user
  /// tapped a different song, or restored a saved queue): without this the
  /// receiver keeps playing the snapshot pushed at cast start. No-op when not
  /// casting.
  ///
  /// [startIndex] and [startPosition] come from the caller, not from the
  /// player: while casting the local player is frozen (QueueService sets its
  /// queue with `preload: false`), so just_audio never loads — and therefore
  /// never reports — the new currentIndex.
  ///
  /// [autoPlay] must mirror what the phone would do locally. A restored queue
  /// loaded with "Autoplay restored queue" off has to arrive loaded-but-paused;
  /// starting it here would make music begin on its own.
  Future<void> repushCurrentQueue({
    required int startIndex,
    Duration startPosition = Duration.zero,
    bool autoPlay = true,
  }) async {
    if (!supported || !castModeActive.value) return;
    final handler = GetIt.instance<MusicPlayerBackgroundTask>();
    if (handler.sequenceState.sequence.isEmpty) return;
    _logger.info(
      "repushCurrentQueue: local queue changed mid-cast; startIndex=$startIndex autoPlay=$autoPlay",
    );
    // Fresh window state — the previous window/index map belonged to the old queue.
    _castQueueReceiverEnd = 0;
    _lastExtendedFullIndex = null;
    _extensionInFlight = false;
    _castCurrentFullIndex = null;
    _lastCastContentId = null;
    await _pushCurrentQueue(
      handler,
      startIndex: startIndex,
      startPosition: startPosition,
      autoPlayFirst: autoPlay,
    );
  }

  // --- Transport pass-throughs (no-ops when not casting) ---

  Future<void> play() => _transport("play", () => _backend.play());

  Future<void> pause() => _transport("pause", () => _backend.pause());

  Future<void> stop() => _transport("stop", () => _backend.stop());

  Future<void> seek(Duration position) => _transport("seek", () => _backend.seek(position));

  Future<void> skipToNext() => _transport("skipToNext", () => _backend.skipToNext());

  Future<void> skipToPrevious() => _transport("skipToPrevious", () => _backend.skipToPrevious());

  /// Volume of the Cast device (the speaker), 0.0–1.0.
  Future<void> setDeviceVolume(double volume) => _transport("setVolume", () => _backend.setDeviceVolume(volume));

  /// Reads the speaker's current device volume on demand (fresh native read
  /// of `CastSession.getVolume()`). Null when no session is connected. The
  /// only number a volume command may be built from.
  Future<double?> readDeviceVolume() => _backend.readDeviceVolume();

  Future<void> _transport(String command, Future<void> Function() action) async {
    // Gated on the explicit cast flag (see pushQueue) — a missing connection
    // state event must not silently swallow user commands.
    if (!supported || !castModeActive.value) return;
    _logger.info("transport: $command");
    try {
      await action();
    } catch (e, st) {
      _logger.severe("cast transport command failed: $command", e, st);
    }
  }
}

/// Used on desktop (and in tests): empty streams, no-op commands.
class _NoopCastBackend implements CastBackend {
  const _NoopCastBackend();

  @override
  Future<void> initialize() async {}

  @override
  Stream<List<CastDevice>> get deviceStream => const Stream.empty();

  @override
  Stream<CastConnectionState> get connectionStateStream => const Stream.empty();

  @override
  Stream<CastDevice?> get connectedDeviceStream => const Stream.empty();

  @override
  Stream<CastSessionState?> get sessionStateStream => const Stream.empty();

  @override
  Future<void> startDiscovery({bool activeScan = false}) async {}

  @override
  Future<void> stopDiscovery() async {}

  @override
  Future<void> connect(CastDevice device) async {}

  @override
  Future<void> disconnect() async {}

  @override
  Future<void> loadQueue(
    List<CastTrack> tracks, {
    required int startIndex,
    Duration startPosition = Duration.zero,
    bool autoPlayFirst = false,
  }) async {}

  @override
  Future<void> insertQueueItems(List<CastTrack> tracks) async {}

  @override
  Future<void> play() async {}

  @override
  Future<void> pause() async {}

  @override
  Future<void> stop() async {}

  @override
  Future<void> seek(Duration position) async {}

  @override
  Future<void> skipToNext() async {}

  @override
  Future<void> skipToPrevious() async {}

  @override
  Future<void> setDeviceVolume(double volume) async {}

  @override
  Stream<double?> get deviceVolumeStream => const Stream<double?>.empty();

  @override
  Future<double?> readDeviceVolume() async => null;
}
