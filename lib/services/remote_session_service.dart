import 'dart:async';

import 'package:collection/collection.dart';
import 'package:finamp/components/global_snackbar.dart';
import 'package:finamp/l10n/app_localizations.dart';
import 'package:finamp/models/finamp_models.dart';
import 'package:finamp/models/jellyfin_models.dart';
import 'package:finamp/services/finamp_settings_helper.dart';
import 'package:finamp/services/jellyfin_api_helper.dart';
import 'package:finamp/services/music_player_background_task.dart';
import 'package:finamp/services/playon_service.dart';
import 'package:finamp/services/queue_service.dart';
import 'package:get_it/get_it.dart';
import 'package:logging/logging.dart';
import 'package:rxdart/rxdart.dart';

/// The subset of remote session state the player UI mirrors.
/// Derived from the remote [SessionInfo] so widgets don't re-derive tick math.
class RemotePlaybackState {
  final Duration position;
  final Duration? duration;
  final bool playing;

  const RemotePlaybackState({required this.position, required this.duration, required this.playing});
}

/// Outcome of [RemoteSessionService.adoptQueueFrom].
enum QueueAdoptionResult {
  /// The remote's full queue was resolved and adopted.
  queue,

  /// The remote reports no queue, so only its currently playing track (and
  /// position) was adopted.
  currentTrackOnly,

  /// Nothing was adopted.
  nothing,
}

/// Drives playback on another Jellyfin session ("Play On" / Connect controller
/// side). While connected:
///
/// - The remote session's state is monitored via the [PlayOnService]
///   websocket (server-pushed Sessions messages) and mirrored into
///   [MusicPlayerBackgroundTask]'s playbackState/mediaItem streams, so every
///   consumer (player screen, now playing bar, queue list, media notification,
///   and the PlayOn receiver when we're being controlled ourselves) reflects
///   remote playback without special-casing.
/// - Transport commands issued to the audio handler are routed here and
///   forwarded to the remote session as playstate commands.
/// - The local queue acts as a paused mirror of the remote queue and is the
///   source of truth while the remote plays content from it: local queue
///   changes are pushed to the remote (see [QueueService]), and remote
///   updates only move the mirrored current track. Only when the remote
///   plays something outside the local queue (another controller took over)
///   is its queue adopted locally, with the remoteClient queue source,
///   keeping queue persistence/restore working.
///
/// This is the inverse of [PlayOnService], which handles the controllee side
/// (receiving commands).
class RemoteSessionService {
  final _log = Logger("RemoteSessionService");
  final _jellyfinApiHelper = GetIt.instance<JellyfinApiHelper>();

  MusicPlayerBackgroundTask get _audioHandler => GetIt.instance<MusicPlayerBackgroundTask>();
  QueueService get _queueService => GetIt.instance<QueueService>();

  /// Jellyfin ticks are 100ns units, so 1 millisecond == 10000 ticks.
  static const int _ticksPerMillisecond = 10000;

  /// Maximum item ids per /Sessions/{id}/Playing request when adding tracks
  /// (PlayNext/PlayLast). Item ids are passed as a comma-separated query
  /// parameter (~33 chars per id), so large additions are split across
  /// requests to stay below common URI length limits (414 URI Too Long at
  /// ~250 items).
  static const int _maxItemsPerPlayRequest = 100;

  /// Maximum tracks per queue sent to a remote session (handoff, remove,
  /// reorder, skip), truncating any excess. Queues are sent as a single
  /// PlayNow request (it can't be split: appending would need PlayLast, which
  /// some clients mishandle), and remote clients broke on more anyway
  /// (Jellyfin Web capped at ~460 tracks with desyncs), so the cap is flat
  /// per review.
  static const int _maxTracksPerPlayNow = 150;

  String? _activeSessionId;
  StreamSubscription<List<SessionInfo>>? _sessionsSubscription;
  final _sessionStream = BehaviorSubject<SessionInfo?>.seeded(null);

  // mpv-shim reports PlayState.PositionTicks as null while paused / between
  // progress events, so we remember the last non-null position and fall back to
  // it. Reset on connect/disconnect and whenever the remote track changes.
  int? _lastKnownPositionTicks;
  String? _lastKnownItemId;

  // Server-pushed Sessions messages are event-driven (SessionEnded, playback
  // progress, ...), not periodic: if the remote dies without a clean websocket
  // close, no push ever reports it gone. After this long without a Sessions
  // message, fetch GET /Sessions once to confirm the session still exists.
  // Kept well above the ~10s playback-progress reporting cadence so it only
  // fires during genuine silence (e.g. a long pause), where the occasional
  // request is cheap.
  static const Duration _watchdogInterval = Duration(seconds: 30);
  Timer? _watchdogTimer;

  // After pushing a queue, the UI keeps presenting the optimistic pushed state
  // until a session update confirms it. Some setups send no Sessions push for
  // that (the remote's first report doesn't always trigger one), which left
  // the output menu without cover/volume until the watchdog fired. So while a
  // push settles, fetch GET /Sessions once per this interval, at most
  // [_settleRefreshMaxAttempts] times (the last one lands just past the 10s
  // settle deadline, so a remote that never reports the pushed queue still
  // gets its state shown); it stops as soon as the push settled.
  static const Duration _settleRefreshInterval = Duration(seconds: 3);
  static const int _settleRefreshMaxAttempts = 4;
  Timer? _settleRefreshTimer;

  // How long the websocket may stay down while controlling a remote before
  // we give up and disconnect. Covers brief drops, which PlayOnService's
  // reconnection loop recovers from (its first retries come after ~5s and
  // ~6.5s by default); beyond that the remote can't be monitored.
  static const Duration _socketLossGrace = Duration(seconds: 15);
  StreamSubscription<SocketState>? _socketStateSubscription;
  Timer? _socketLossTimer;

  /// Non-null between pushing a queue to the remote and the remote reporting
  /// playback of one of the pushed tracks: session updates during that window
  /// predate the push, so they are ignored and the pushed target state is
  /// presented optimistically instead (see [_toPlaybackState]). The deadline
  /// is a backstop for remotes that never report the pushed queue.
  DateTime? _settleDeadline;

  /// True while a pushed queue hasn't been confirmed playing by the remote
  /// yet (see [_settleDeadline]).
  bool get isSettling => _settleDeadline != null;

  // ---- queue sync bookkeeping ----

  /// A stopped remote may keep pushing updates reflecting its pre-stop state
  /// for a moment; those look like foreign content against the cleared local
  /// queue, so adoption is suppressed until this deadline (it would
  /// resurrect the just-stopped queue).
  DateTime _suppressAdoptUntil = DateTime.fromMillisecondsSinceEpoch(0);

  /// The ids of the last queue pushed to the remote, used to detect when the
  /// remote reports having applied the push (see [_reflectsPushedQueue]).
  List<String> _lastPushedQueueIds = [];

  /// The active session's supported commands, kept up to date independently
  /// of [_sessionStream] (which is briefly nulled while connecting) so
  /// [_playQueueFromIndex] can tell whether the remote can self-repeat even
  /// during the very first push of a migrate-connect.
  List<String>? _activeSupportedCommands;
  bool _adoptScheduled = false;
  bool _adoptInProgress = false;

  /// The local queue as it was just before connecting, captured so a
  /// migrate-back (or stop-and-disconnect) can restore this device's own queue
  /// instead of keeping the adopted remote one. Null when there was no local
  /// queue.
  FinampStorableQueueInfo? _preConnectQueue;

  /// How the current session was connected: true if we pushed our queue to the
  /// remote (migrate), false if we attached to and adopted its queue. Only the
  /// adopt case restores the pre-connect local queue on disconnect; the migrate
  /// case keeps playing our own queue (with any progress made on the remote).
  bool _connectedViaMigrate = false;

  /// True while this service is applying a remote-initiated update to the
  /// local queue/player. QueueService uses this to avoid pushing those changes
  /// straight back to the remote.
  bool _applyingRemoteUpdate = false;
  bool get isApplyingRemoteUpdate => _applyingRemoteUpdate;

  /// Whether we are currently controlling a remote session.
  bool get isRemote => _activeSessionId != null;

  /// The id of the session we are controlling, or null if local.
  String? get activeSessionId => _activeSessionId;

  /// The most recently observed state of the remote session, or null.
  SessionInfo? get currentRemoteState => _sessionStream.valueOrNull;

  /// A stream of the remote session's state, updated on each poll / websocket
  /// message. Emits null when disconnected.
  Stream<SessionInfo?> getRemoteStateStream() => _sessionStream;

  /// The current derived playback state, or null if not connected / before the
  /// first update.
  RemotePlaybackState? get remotePlaybackState => _toPlaybackState(_sessionStream.valueOrNull);

  /// The remote session's volume (0.0 - 1.0), if it reports one. Falls back
  /// to the volume observed when connecting, so the value is available
  /// immediately instead of only after the first monitoring update.
  double? get remoteVolume {
    final level = _sessionStream.valueOrNull?.playState?.volumeLevel ?? _seededVolumeLevel;
    return level == null ? null : level / 100.0;
  }

  /// Volume level (0-100) taken from the SessionInfo passed to [connect],
  /// used until monitoring reports a live value.
  int? _seededVolumeLevel;

  RemotePlaybackState? _toPlaybackState(SessionInfo? session) {
    // While a pushed queue is settling, any session snapshot predates the
    // push: present the pushed target optimistically (the remote starts
    // playing it on arrival) instead of stale or missing state.
    if (isSettling) {
      return RemotePlaybackState(
        position: Duration(microseconds: (_lastKnownPositionTicks ?? 0) ~/ 10),
        duration: _queueService.getQueue().currentTrack?.item.duration,
        playing: true,
      );
    }
    if (session == null) return null;
    // Fall back to the last known position when the remote reports null (e.g.
    // while paused). The cache is updated in _applySessionUpdate before the
    // stream emits.
    final positionTicks = session.playState?.positionTicks ?? _lastKnownPositionTicks ?? 0;
    return RemotePlaybackState(
      position: Duration(microseconds: positionTicks ~/ 10),
      duration: session.nowPlayingItem?.runTimeTicksDuration(),
      playing: !(session.playState?.isPaused ?? true),
    );
  }

  /// Begins controlling [session]. If [migrateQueue] is true, the current
  /// local queue is handed off to the remote (overriding whatever it was
  /// playing); otherwise we attach to the remote's existing playback and adopt
  /// its queue locally.
  ///
  /// Returns the outcome of adopting the remote's queue when attaching (null
  /// when [migrateQueue] is true, since nothing is adopted then), so the
  /// caller can tell the user when the remote doesn't report a queue at all
  /// (see [QueueAdoptionResult]).
  Future<QueueAdoptionResult?> connect(SessionInfo session, {required bool migrateQueue}) async {
    final sessionId = session.id;
    if (sessionId == null) {
      _log.warning("Cannot connect to session without id");
      return null;
    }
    _log.info("Connecting to remote session $sessionId (migrateQueue: $migrateQueue)");

    // Without the websocket there are no live updates from the remote (only
    // the watchdog's occasional poll), so refuse to connect rather than
    // controlling it half-blind. Checked before touching any playback state.
    await GetIt.instance<PlayOnService>().ensureConnected();

    // Capture playback state before switching sessions (the getters follow
    // whichever session is active): when switching remote-to-remote this is
    // the previous remote's state, which the new session continues from.
    final wasPlaying = !_audioHandler.paused;
    final localPosition = _audioHandler.playbackPosition;

    // Pause whatever is currently audible so audio never plays on both ends:
    // the previous remote when switching remote-to-remote (the local player
    // is already a paused mirror then), the local player otherwise.
    if (isRemote) {
      try {
        await pause();
      } catch (e) {
        _log.warning("Failed to pause previous remote session $_activeSessionId: $e");
      }
    } else if (wasPlaying) {
      await _audioHandler.pause(disableFade: true, localOnly: true);
    }

    // Snapshot this device's own queue before it gets replaced/pushed, so a
    // stop-and-disconnect can restore it paused, and a migrate-back can restore
    // it when we adopted a foreign queue. Captured in both modes; whether it's
    // used on a plain disconnect is keyed on how we connected (see [disconnect]).
    _connectedViaMigrate = migrateQueue;
    _preConnectQueue = _queueService.captureQueueSnapshot();

    _activeSessionId = sessionId;
    _activeSupportedCommands = session.supportedCommands;
    _lastKnownPositionTicks = null;
    _lastKnownItemId = null;
    _settleDeadline = null;
    _suppressAdoptUntil = DateTime.fromMillisecondsSinceEpoch(0);
    // The session list the user connected from already contains the remote's
    // volume; seed it so the volume slider is correct right away.
    _seededVolumeLevel = session.playState?.volumeLevel;
    // Drop any retained state from a previous session: the BehaviorSubject
    // would otherwise replay the old SessionInfo.
    _sessionStream.add(null);

    QueueAdoptionResult? adoptionResult;
    try {
      if (migrateQueue) {
        // The PlayTo API has no way to hand a queue off without starting
        // playback, so the remote starts playing even if local was paused.
        await pushQueueToRemote(startPosition: localPosition);
      } else {
        // Attach to existing playback: adopt whatever the remote is playing.
        // Fall back to just its current track when it doesn't report a queue
        // at all, rather than silently leaving the stale local queue on
        // screen with nothing to do with what's actually playing.
        _sessionStream.add(session);
        adoptionResult = await _adoptRemoteQueue(allowCurrentTrackFallback: true);
      }
    } catch (e) {
      _log.severe("Connecting to remote session failed", e);
      _teardown();
      unawaited(_audioHandler.refreshPlaybackStateAndMediaNotification());
      rethrow;
    }

    _startMonitoring();
    unawaited(_audioHandler.refreshPlaybackStateAndMediaNotification());
    return adoptionResult;
  }

  /// Stops controlling the remote session and returns control to local
  /// playback. The remote is paused first so it doesn't keep playing on both
  /// ends, unless [pauseRemote] is false (e.g. the remote session already
  /// vanished).
  ///
  /// What plays here afterwards depends on how we connected:
  /// - Migrate (we pushed our own queue): keep playing our queue, continuing
  ///   from where the remote left off (with any changes made on the remote).
  /// - Adopt (we attached to a foreign queue): restore this device's own
  ///   pre-connect queue instead of carrying the remote's over, or clear the
  ///   queue if there was nothing playing here before connecting.
  ///
  /// If the remote was playing, local playback resumes; a paused (or vanished)
  /// remote stays paused locally, as does everything when [resumeLocally] is
  /// false (e.g. after losing the connection to the server).
  Future<void> disconnect({bool pauseRemote = true, bool resumeLocally = true}) async {
    _log.info("Disconnecting from remote session $_activeSessionId");
    // Continue locally from where the remote left off: remember the remote's
    // last-known track, position and playing state before tearing down state
    // (pause() below mutates the mirrored playing state).
    final lastItemId = _lastKnownItemId;
    final lastPosition = remotePlaybackState?.position;
    final wasPlaying = remotePlaybackState?.playing ?? false;
    final preConnectQueue = _preConnectQueue;
    final viaMigrate = _connectedViaMigrate;

    if (pauseRemote) {
      try {
        await pause();
      } catch (e) {
        _log.warning("Failed to pause remote before disconnecting: $e");
      }
    }

    _teardown();

    // Commands below must run after _teardown so they hit the local player, not
    // the (now gone) remote. When the remote vanished instead of being migrated
    // back (pauseRemote is false), stay paused - suddenly blasting audio locally
    // because a remote player died would be surprising.
    final resumeHere = resumeLocally && pauseRemote && wasPlaying;
    if (viaMigrate) {
      // We pushed our own queue: keep it and continue from where the remote
      // left off (with any changes made while controlling the remote).
      if (lastPosition != null) {
        await _syncLocalToRemote(lastItemId, lastPosition);
      }
      if (resumeHere) {
        await _audioHandler.play(disableFade: true);
      }
    } else if (preConnectQueue != null) {
      // We adopted a foreign queue: restore this device's own queue instead of
      // carrying the remote's over.
      await _queueService.loadSavedQueue(
        preConnectQueue,
        beginPlayingOverride: resumeHere,
        // It was this device's live queue moments ago, so restore all of it.
        oversizeHandling: OversizedSavedQueueHandling.loadFully,
      );
    } else {
      // Adopted a foreign queue with nothing playing here before: clear the
      // mirror rather than keeping the remote's queue on this device.
      await _queueService.stopAndClearQueue();
    }
    unawaited(_audioHandler.refreshPlaybackStateAndMediaNotification());
  }

  /// Stops the remote session's playback while staying connected: both ends
  /// end up stopped together, and the next queue started locally is handed
  /// off to the remote again. Used when the local queue is stopped while
  /// connected.
  Future<void> stopRemote() async {
    if (!isRemote) return;
    _log.info("Stopping playback on remote session $_activeSessionId (staying connected)");
    _lastKnownItemId = null;
    _lastKnownPositionTicks = null;
    _settleDeadline = null;
    _lastPushedQueueIds = [];
    // The remote may still push updates reflecting its pre-stop queue; don't
    // adopt those into the (now stopped) local queue.
    _suppressAdoptUntil = DateTime.now().add(const Duration(seconds: 10));
    // Present the stopped state immediately instead of the last mirrored one.
    _sessionStream.add(null);
    try {
      await stop();
    } catch (e) {
      _log.warning("Failed to stop remote session: $e");
    }
    unawaited(_audioHandler.refreshPlaybackStateAndMediaNotification());
  }

  /// Stops the remote session's playback entirely (clearing its queue) and
  /// returns control to local playback, without migrating the remote position
  /// back. When [restoreLocalQueue] is true (the "stop & disconnect" action),
  /// this device's own pre-connect queue is restored paused, or cleared if
  /// there was none, so the phone doesn't silently keep the orphaned mirror.
  /// Logout passes false: it clears the local queue itself right after.
  Future<void> stopAndDisconnect({bool restoreLocalQueue = false}) async {
    if (!isRemote) return;
    _log.info("Stopping remote session $_activeSessionId and disconnecting");
    final preConnectQueue = _preConnectQueue;
    try {
      await stop();
    } catch (e) {
      _log.warning("Failed to stop remote before disconnecting: $e");
    }
    _teardown();
    if (restoreLocalQueue) {
      if (preConnectQueue != null) {
        // Restore this device's own queue, paused (the remote was stopped, so
        // there's nothing to resume).
        await _queueService.loadSavedQueue(
          preConnectQueue,
          beginPlayingOverride: false,
          oversizeHandling: OversizedSavedQueueHandling.loadFully,
        );
      } else {
        // Nothing was playing here before: clear the mirror so playback fully
        // stops on this device too.
        await _queueService.stopAndClearQueue();
      }
    }
    unawaited(_audioHandler.refreshPlaybackStateAndMediaNotification());
  }

  void _teardown() {
    _stopMonitoring();
    _settleRefreshTimer?.cancel();
    _settleRefreshTimer = null;
    _activeSessionId = null;
    _lastKnownPositionTicks = null;
    _lastKnownItemId = null;
    _settleDeadline = null;
    _adoptScheduled = false;
    _lastPushedQueueIds = [];
    _activeSupportedCommands = null;
    _suppressAdoptUntil = DateTime.fromMillisecondsSinceEpoch(0);
    _seededVolumeLevel = null;
    _pendingVolumeLevel = null;
    _queuedVolumeLevel = null;
    _preConnectQueue = null;
    _connectedViaMigrate = false;
    _sessionStream.add(null);
  }

  // ---- monitoring ----

  void _startMonitoring() {
    _stopMonitoring();
    _log.info("Monitoring remote session via the PlayOn websocket");
    final playOnService = GetIt.instance<PlayOnService>();
    _sessionsSubscription = playOnService.startSessionUpdates().listen(_handleSessions);
    _socketStateSubscription = playOnService.socketStateStream.listen(_handleSocketState);
    _armWatchdog();
  }

  void _stopMonitoring() {
    _watchdogTimer?.cancel();
    _watchdogTimer = null;
    _socketLossTimer?.cancel();
    _socketLossTimer = null;
    unawaited(_socketStateSubscription?.cancel());
    _socketStateSubscription = null;
    if (_sessionsSubscription == null) return;
    unawaited(_sessionsSubscription?.cancel());
    _sessionsSubscription = null;
    GetIt.instance<PlayOnService>().stopSessionUpdates();
  }

  /// Disconnects when the websocket goes away for good: immediately when
  /// Play On was turned off or the app went offline (no reconnect is coming),
  /// otherwise after [_socketLossGrace] without a reconnect.
  void _handleSocketState(SocketState state) {
    if (state == SocketState.connected) {
      if (_socketLossTimer != null) _log.info("Websocket reconnected; still monitoring remote session");
      _socketLossTimer?.cancel();
      _socketLossTimer = null;
      return;
    }
    final settings = FinampSettingsHelper.finampSettings;
    if (!settings.enablePlayon || settings.isOffline) {
      _disconnectAfterSocketLoss("Play On disabled or offline mode enabled");
      return;
    }
    _socketLossTimer ??= Timer(
      _socketLossGrace,
      () => _disconnectAfterSocketLoss("websocket down for ${_socketLossGrace.inSeconds}s"),
    );
  }

  void _disconnectAfterSocketLoss(String reason) {
    if (!isRemote) return;
    _log.warning("Lost live connection to the server ($reason); disconnecting from remote session $_activeSessionId");
    GlobalSnackbar.message((context) => AppLocalizations.of(context)!.playOnLiveConnectionLost);
    // Pause the remote (best effort) so it isn't left playing out of our
    // control, but don't start blasting audio locally because of a network
    // problem.
    unawaited(disconnect(resumeLocally: false));
  }

  void _armWatchdog() {
    _watchdogTimer?.cancel();
    _watchdogTimer = Timer(_watchdogInterval, () => unawaited(_checkSessionAlive()));
  }

  /// Watchdog: no Sessions message for [_watchdogInterval]. Legitimate while
  /// the remote is paused (no events to push), but also what a silently
  /// pruned session looks like, so confirm via a one-shot GET /Sessions run
  /// through the same handler (which re-arms the watchdog or disconnects).
  /// Fetches the session list while a pushed queue settles (see
  /// [_settleRefreshInterval]); re-schedules itself until the push settled.
  void _scheduleSettleRefresh({int attempt = 1}) {
    _settleRefreshTimer?.cancel();
    _settleRefreshTimer = Timer(_settleRefreshInterval, () async {
      _settleRefreshTimer = null;
      if (!isRemote || _settleDeadline == null) return;
      _log.fine("Push not confirmed by a Sessions message yet; fetching GET /Sessions (attempt $attempt)");
      try {
        _handleSessions(await _jellyfinApiHelper.getSessions());
      } catch (e) {
        _log.warning("Post-push GET /Sessions failed: $e");
      }
      if (_settleDeadline != null && attempt < _settleRefreshMaxAttempts) {
        _scheduleSettleRefresh(attempt: attempt + 1);
      }
    });
  }

  Future<void> _checkSessionAlive() async {
    if (!isRemote) return;
    _log.fine("No Sessions message for ${_watchdogInterval.inSeconds}s; confirming session via GET /Sessions");
    List<SessionInfo> sessions;
    try {
      sessions = await _jellyfinApiHelper.getSessions();
    } catch (e) {
      // Can't reach the server; that says nothing about the remote session,
      // so stay connected and try again later.
      _log.warning("Watchdog GET /Sessions failed: $e");
      _armWatchdog();
      return;
    }
    _handleSessions(sessions);
  }

  void _handleSessions(List<SessionInfo> sessions) {
    final sessionId = _activeSessionId;
    if (sessionId == null) return;
    _armWatchdog();
    final session = sessions.where((s) => s.id == sessionId).firstOrNull;
    if (session == null) {
      // Every Sessions list (pushed or fetched) is the server's complete
      // session list, so a missing id is authoritative: the session is gone
      // (e.g. the remote player was stopped). Sessions pushes are event-driven,
      // so this message may be the only signal we ever get — fall back to
      // local immediately.
      final returned = sessions.map((s) => "${s.id} (${s.deviceName} / ${s.client})").join(", ");
      _log.info(
        "Remote session $sessionId not in sessions; falling back to local. Returned ${sessions.length}: [$returned]",
      );
      GlobalSnackbar.message((context) => AppLocalizations.of(context)!.playOnRemoteDeviceDisconnected);
      // The session is gone, so there's nothing left to pause.
      unawaited(disconnect(pauseRemote: false));
      return;
    }
    _applySessionUpdate(session);
  }

  void _applySessionUpdate(SessionInfo session) {
    _activeSupportedCommands = session.supportedCommands;
    final itemId = session.nowPlayingItem?.id.raw;

    // A pushed queue has settled once the remote reports playing it (or the
    // backstop deadline passes).
    if (_settleDeadline != null) {
      if (_reflectsPushedQueue(session) || DateTime.now().isAfter(_settleDeadline!)) {
        _settleDeadline = null;
      } else {
        // The remote hasn't applied the push yet, so this update reflects the
        // pre-push state: mirroring it would flap the UI back to the old
        // track, and its queue could get adopted over the just-pushed local
        // one. Keep presenting the optimistic pushed state instead; the
        // deadline caps how long updates are ignored, and session liveness
        // was already checked in _handleSessions.
        _log.finer("Ignoring pre-push remote update (item=${session.nowPlayingItem?.name})");
        return;
      }
    }

    // Maintain the last-known-position cache. Reset it when the remote track
    // changes so we don't carry a stale position into a new song; otherwise
    // remember any non-null position the remote reports.
    if (itemId != _lastKnownItemId) {
      _lastKnownItemId = itemId;
      _lastKnownPositionTicks = null;
    }
    final reportedTicks = session.playState?.positionTicks;
    if (reportedTicks != null) {
      _lastKnownPositionTicks = reportedTicks;
    }

    _log.finer(
      "Remote update: position=$reportedTicks (effective=$_lastKnownPositionTicks) "
      "isPaused=${session.playState?.isPaused} item=${session.nowPlayingItem?.name}",
    );
    _applyPendingVolume(session);
    _sessionStream.add(session);

    unawaited(_syncFromRemote(session));

    // Mirror the remote state into the audio handler's playbackState so all
    // playback UI (now playing bar, queue list, notification) updates.
    _audioHandler.refreshPlaybackStateAndMediaNotification();
  }

  // ---- remote -> local sync ----

  /// Keeps the local (paused) queue mirror in sync with the remote session
  /// following the ownership model: as long as the remote plays content from
  /// the local queue, the local queue is the source of truth and remote
  /// updates only move the mirrored current track. Only when the remote
  /// plays something outside the local queue — another controller pushed a
  /// queue to it — is the remote queue adopted.
  Future<void> _syncFromRemote(SessionInfo session) async {
    if (_adoptInProgress || _applyingRemoteUpdate) return;

    final itemId = session.nowPlayingItem?.id.raw;
    // Nothing playing: nothing to follow, and nothing to adopt (a stopped
    // remote may still report its old queue; adopting it would resurrect a
    // queue that was just cleared) -- but repeat may need to be driven
    // locally (see [_handleRemoteQueueEnded]).
    if (itemId == null) {
      await _handleRemoteQueueEnded(session);
      return;
    }

    final queueInfo = _queueService.getQueue();
    if (!_localQueueContains(queueInfo, itemId)) {
      // Foreign content: someone else took over the remote. Adopt its queue
      // instead of fighting over control, unless a stop we sent is still
      // propagating (pre-stop echoes look foreign against the cleared queue).
      if (DateTime.now().isBefore(_suppressAdoptUntil)) return;
      _scheduleAdopt();
      return;
    }

    // Our content: follow the remote's current track so mediaItem / queue
    // highlighting / metadata stay correct.
    final localCurrentId = queueInfo.currentTrack?.baseItemId.raw;
    if (localCurrentId == null || _normalizeId(itemId) != _normalizeId(localCurrentId)) {
      _applyingRemoteUpdate = true;
      try {
        await _skipLocalToItem(itemId);
      } finally {
        _applyingRemoteUpdate = false;
      }
    }

    _syncLoopModeFromRemote(session);
  }

  /// True if the local full queue (played history included) contains
  /// [itemId], i.e. the remote is playing content this queue owns.
  static bool _localQueueContains(FinampQueueInfo queueInfo, String itemId) {
    final normalized = _normalizeId(itemId);
    return queueInfo.fullQueue.any((e) => _normalizeId(e.baseItemId.raw) == normalized);
  }

  /// True once [session] shows the remote playing the queue we last pushed:
  /// it must report one of the pushed tracks, and any queue it reports must
  /// match the push. Playing a pushed track alone is not enough: a re-push of
  /// the same tracks in a new order (shuffle, remove, reorder) starts on the
  /// track that was already playing, so pre-push updates also report a pushed
  /// track — together with the outdated queue, which must keep being ignored
  /// or it would be adopted over the just-pushed local order.
  bool _reflectsPushedQueue(SessionInfo session) {
    final itemId = session.nowPlayingItem?.id.raw;
    if (itemId == null || !_lastPushedQueueIds.contains(_normalizeId(itemId))) return false;
    final queueIds = session.nowPlayingQueue?.map((e) => _normalizeId(e.id)).toList();
    // Not every client reports its queue; the playing track is the only
    // signal then.
    if (queueIds == null || queueIds.isEmpty) return true;
    return _isOwnPushEcho(queueIds);
  }

  /// Jellyfin ids appear both dashed (GUID) and undashed depending on the
  /// endpoint/client, so normalize before comparing.
  static String _normalizeId(String id) => id.replaceAll("-", "").toLowerCase();

  /// True if [remoteIds] looks like a partially-applied version of the queue
  /// we just pushed (a prefix, since chunks are appended with PlayLast).
  bool _isOwnPushEcho(List<String> remoteIds) {
    if (_lastPushedQueueIds.isEmpty || remoteIds.length > _lastPushedQueueIds.length) return false;
    for (var i = 0; i < remoteIds.length; i++) {
      if (remoteIds[i] != _lastPushedQueueIds[i]) return false;
    }
    return true;
  }

  /// Some clients (e.g. Jellyfin's DLNA plugin) can't repeat themselves: they
  /// don't implement SetRepeatMode (see [_syncLoopModeFromRemote]) and simply
  /// stop once they reach the end of the queue we handed off. Drive repeat
  /// locally instead, the same way shuffle order is already driven locally
  /// for these clients: re-push the whole queue from the start for
  /// repeat-all, or just re-send the track that ended for repeat-one (which
  /// will loop again the next time it ends).
  Future<void> _handleRemoteQueueEnded(SessionInfo session) async {
    if (session.supportedCommands?.contains("SetRepeatMode") ?? false) return;
    // A stop we just sent (e.g. stopRemote()) also reports nowPlayingItem as
    // null while it propagates; don't resurrect a queue the user just
    // stopped.
    if (DateTime.now().isBefore(_suppressAdoptUntil)) return;
    final loopMode = _queueService.loopMode;
    if (loopMode == FinampLoopMode.none) return;
    final queueInfo = _queueService.getQueue();
    if (queueInfo.fullQueue.isEmpty) return;
    final currentIndex = queueInfo.previousTracks.length;
    // A null item elsewhere (not at the last track) is an unrelated hiccup,
    // not a repeat case -- ignore it rather than restarting playback.
    if (currentIndex < queueInfo.fullQueue.length - 1) return;
    _log.info("Remote reached end of queue without repeating (loopMode=$loopMode); re-pushing locally");
    await _playQueueFromIndex(loopMode == FinampLoopMode.all ? 0 : currentIndex);
  }

  void _syncLoopModeFromRemote(SessionInfo session) {
    // Some clients (e.g. Jellyfin's DLNA plugin) don't implement
    // SetRepeatMode: the command we send is silently ignored, and the
    // session keeps reporting RepeatNone. Syncing from a session that can't
    // actually honor the setting would just clobber the user's choice back
    // to off; the local setting is the only truth there is on those clients.
    if (session.supportedCommands?.contains("SetRepeatMode") != true) return;
    final remoteRepeat = session.playState?.repeatMode;
    if (remoteRepeat == null) return;
    final mode = switch (remoteRepeat) {
      "RepeatAll" => FinampLoopMode.all,
      "RepeatOne" => FinampLoopMode.one,
      _ => FinampLoopMode.none,
    };
    if (mode != _queueService.loopMode) {
      _applyingRemoteUpdate = true;
      try {
        _queueService.loopMode = mode;
      } finally {
        _applyingRemoteUpdate = false;
      }
    }
  }

  /// Debounced adoption of the remote queue: remote queue changes can arrive
  /// as several rapid updates (e.g. while the remote client rebuilds its
  /// playlist), so wait for it to settle before rebuilding the local queue.
  void _scheduleAdopt() {
    if (_adoptScheduled) return;
    _adoptScheduled = true;
    Future<void>.delayed(const Duration(seconds: 2), () async {
      _adoptScheduled = false;
      if (!isRemote) return;
      await _adoptRemoteQueue();
    });
  }

  /// Resolves [session]'s NowPlayingQueue into concrete items plus the index of
  /// the track it is currently playing, fetching any items not already in the
  /// local queue. Returns null if nothing could be resolved.
  ///
  /// The current track is located by playlistItemId — unique per queue entry,
  /// so it survives a track that appears more than once — falling back to the
  /// item id when the client doesn't report playlist item ids. Matching by item
  /// id alone silently picked the first occurrence; and when the current track
  /// isn't listed in the queue at all (some clients report an up-next-only
  /// queue) it is prepended and kept current, rather than falling back to index
  /// 0 (the track after the one playing, which showed the next track).
  Future<(List<BaseItemDto>, int)?> _resolveRemoteQueue(SessionInfo session) async {
    final remoteQueue = session.nowPlayingQueue;
    if (remoteQueue == null || remoteQueue.isEmpty) return null;
    final remoteIds = remoteQueue.map((e) => e.id).toList();

    // Re-use items we already have locally, fetch only the missing ones.
    final idMap = <String, BaseItemDto>{
      for (final item in _queueService.getQueue().fullQueue) _normalizeId(item.baseItemId.raw): item.baseItem,
    };
    final missingIds = remoteIds
        .where((id) => !idMap.containsKey(_normalizeId(id)))
        .toSet()
        .map(BaseItemId.new)
        .toList();
    if (missingIds.isNotEmpty) {
      final fetched = await _jellyfinApiHelper.getItems(itemIds: missingIds) ?? [];
      for (final item in fetched) {
        idMap[_normalizeId(item.id.raw)] = item;
      }
    }

    final currentPlaylistItemId = session.playlistItemId;
    final currentItemId = session.nowPlayingItem?.id.raw;
    final items = <BaseItemDto>[];
    var startIndex = -1;
    var matchMode = "none";
    for (final queueItem in remoteQueue) {
      final item = idMap[_normalizeId(queueItem.id)];
      if (item == null) continue;
      if (startIndex == -1) {
        if (currentPlaylistItemId != null && queueItem.playlistItemId == currentPlaylistItemId) {
          startIndex = items.length;
          matchMode = "playlistItemId";
        } else if (currentPlaylistItemId == null &&
            currentItemId != null &&
            _normalizeId(queueItem.id) == _normalizeId(currentItemId)) {
          startIndex = items.length;
          matchMode = "itemId";
        }
      }
      items.add(item);
    }
    if (items.isEmpty) {
      _log.warning("Could not resolve any items of the remote queue");
      return null;
    }
    if (startIndex == -1) {
      final current = session.nowPlayingItem;
      if (current != null) {
        items.insert(0, current);
        matchMode = "prepended";
      } else {
        matchMode = "fallback0";
      }
      startIndex = 0;
    }

    // Diagnostic (bug #1 desync): confirms which match path ran on real
    // hardware. "prepended"/"fallback0" mean the queue didn't list the
    // playing track; "itemId" with duplicates in the queue is also suspect.
    _log.info(
      "Resolved remote queue: ${items.length} items, current index $startIndex "
      "(match=$matchMode, playlistItemId=$currentPlaylistItemId, itemId=$currentItemId, "
      "queueReportsPlaylistItemIds=${remoteQueue.any((e) => e.playlistItemId != null)})",
    );
    return (items, startIndex);
  }

  /// Rebuilds the local queue from the connected remote session's
  /// NowPlayingQueue, using the remoteClient queue source (we can't know the
  /// real source of a remote queue). Goes through the regular queue replacement
  /// path so the queue is persisted and restorable after an app restart.
  ///
  /// Some clients never populate NowPlayingQueue (e.g. Jellyfin's DLNA plugin,
  /// which keeps the pushed playlist internally and only ever exposes
  /// NowPlayingItem on the session). By default that means nothing to adopt;
  /// pass [allowCurrentTrackFallback] (from an explicit [connect] attach,
  /// where leaving the local queue mirror on a stale/unrelated queue would be
  /// actively misleading) to fall back to adopting just the current track, as
  /// [adoptQueueFrom] already does for its own explicit-adopt action.
  Future<QueueAdoptionResult> _adoptRemoteQueue({bool allowCurrentTrackFallback = false}) async {
    final session = _sessionStream.valueOrNull;
    if (session == null) {
      _log.fine("No remote session to adopt from");
      return QueueAdoptionResult.nothing;
    }
    final hasReportedQueue = session.nowPlayingQueue != null && session.nowPlayingQueue!.isNotEmpty;
    if (!hasReportedQueue && !allowCurrentTrackFallback) {
      _log.fine("No remote queue to adopt");
      return QueueAdoptionResult.nothing;
    }
    if (_adoptInProgress) return QueueAdoptionResult.nothing;
    _adoptInProgress = true;
    try {
      // The adoption was scheduled on a stale update; re-check ownership
      // against the latest state before replacing the local queue: if the
      // remote is (again) playing content from the local queue, the local
      // queue stays authoritative.
      final nowPlayingId = session.nowPlayingItem?.id.raw;
      if (nowPlayingId != null && _localQueueContains(_queueService.getQueue(), nowPlayingId)) {
        _log.fine("Remote is playing our content; skipping adoption");
        return QueueAdoptionResult.nothing;
      }
      if (DateTime.now().isBefore(_suppressAdoptUntil)) {
        _log.fine("Own stop still propagating; skipping adoption");
        return QueueAdoptionResult.nothing;
      }
      final resolved = hasReportedQueue ? await _resolveRemoteQueue(session) : null;
      final currentTrack = session.nowPlayingItem;
      if (resolved == null && !(allowCurrentTrackFallback && currentTrack != null)) return QueueAdoptionResult.nothing;
      // The session may have been disconnected (e.g. playback stopped) while
      // the missing items were being fetched; don't resurrect its queue.
      if (!isRemote) return QueueAdoptionResult.nothing;
      final List<BaseItemDto> items;
      final int startIndex;
      final QueueAdoptionResult result;
      if (resolved != null) {
        (items, startIndex) = resolved;
        result = QueueAdoptionResult.queue;
      } else {
        items = [currentTrack!];
        startIndex = 0;
        result = QueueAdoptionResult.currentTrackOnly;
      }
      final position = remotePlaybackState?.position;
      _applyingRemoteUpdate = true;
      try {
        await _queueService.replaceQueueFromRemote(items: items, startIndex: startIndex, startPosition: position);
      } finally {
        _applyingRemoteUpdate = false;
      }
      return result;
    } catch (e, stack) {
      _log.severe("Failed to adopt remote queue", e, stack);
      return QueueAdoptionResult.nothing;
    } finally {
      _adoptInProgress = false;
    }
  }

  /// Position [session] reports its current track at, if any.
  static Duration? _positionOf(SessionInfo session) {
    final positionTicks = session.playState?.positionTicks;
    return positionTicks != null ? Duration(microseconds: positionTicks ~/ 10) : null;
  }

  /// Pulls [session]'s current queue onto this device and plays it locally,
  /// starting from the track the remote is playing, without connecting to or
  /// controlling the remote session. Lets a user grab a queue from another
  /// device (e.g. a receive-only TV) without a connect + migrate-back round
  /// trip.
  Future<QueueAdoptionResult> adoptQueueFrom(SessionInfo session) async {
    if (isRemote) {
      _log.warning("Refusing to adopt a queue while controlling a remote session");
      return QueueAdoptionResult.nothing;
    }
    _log.info("Adopting queue from session ${session.id} without connecting");
    final resolved = await _resolveRemoteQueue(session);
    if (resolved != null) {
      final (items, startIndex) = resolved;
      await _queueService.replaceQueueFromRemote(
        items: items,
        startIndex: startIndex,
        startPosition: _positionOf(session),
        beginPlaying: true,
      );
      return QueueAdoptionResult.queue;
    }
    // The session doesn't report a queue -- some clients never populate
    // NowPlayingQueue (e.g. Jellyfin's DLNA plugin keeps the pushed playlist
    // internally, a NextTrack walks it, but the session only ever exposes
    // NowPlayingItem). The one thing such a session does report is what it's
    // currently playing, so fall back to adopting just that track rather than
    // silently adopting nothing.
    final current = session.nowPlayingItem;
    if (current == null) {
      _log.warning("Nothing to adopt from session ${session.id}");
      return QueueAdoptionResult.nothing;
    }
    await _queueService.replaceQueueFromRemote(
      items: [current],
      startIndex: 0,
      startPosition: _positionOf(session),
      beginPlaying: true,
    );
    return QueueAdoptionResult.currentTrackOnly;
  }

  /// Skips the local (paused) player to the remote's current track. Searches
  /// forward from the current track first: the remote plays the handed-off
  /// queue sequentially, so the first match at or after the current track is
  /// the right one even if a song appears twice.
  Future<void> _skipLocalToItem(String itemId) async {
    final queueInfo = _queueService.getQueue();
    if (queueInfo.currentTrack == null) return;
    final fullQueue = queueInfo.fullQueue;
    final currentIndex = queueInfo.previousTracks.length;
    final normalizedItemId = _normalizeId(itemId);
    var matchIndex = -1;
    for (var i = currentIndex; i < fullQueue.length; i++) {
      if (_normalizeId(fullQueue[i].baseItemId.raw) == normalizedItemId) {
        matchIndex = i;
        break;
      }
    }
    if (matchIndex == -1) {
      for (var i = currentIndex - 1; i >= 0; i--) {
        if (_normalizeId(fullQueue[i].baseItemId.raw) == normalizedItemId) {
          matchIndex = i;
          break;
        }
      }
    }
    if (matchIndex == -1) {
      _log.warning("Remote track $itemId not in local queue; scheduling queue adoption");
      _scheduleAdopt();
      return;
    }
    final offset = matchIndex - currentIndex;
    if (offset == 0) return;
    _log.info("Syncing local mirror to remote track $itemId (offset $offset)");
    // Bypass QueueService.skipByOffset, which routes to the remote while
    // connected: this call must move the local player.
    await _audioHandler.skipByOffset(offset);
  }

  /// Best-effort sync of local playback to where the remote left off, used at
  /// disconnect. Finds [itemId] in the local queue and skips to it at
  /// [position] in a single atomic player seek, so the player never passes
  /// through "new track at 0:00". just_audio's seek never starts playback, so
  /// local stays paused. If the remote was playing something outside the local
  /// queue, local playback is left untouched.
  Future<void> _syncLocalToRemote(String? itemId, Duration position) async {
    if (itemId == null) {
      // Remote item unknown (e.g. the remote went idle): the track can't have
      // changed under us, so just seek the current local track.
      await _audioHandler.seek(position);
      return;
    }
    final queueInfo = _queueService.getQueue();
    if (queueInfo.currentTrack == null) return;
    final normalizedItemId = _normalizeId(itemId);
    if (_normalizeId(queueInfo.currentTrack!.baseItemId.raw) == normalizedItemId) {
      // Continuous track sync keeps the mirror on the right track, so usually
      // only the position is stale.
      await _audioHandler.seek(position);
      return;
    }
    final fullQueue = queueInfo.fullQueue;
    final currentIndex = queueInfo.previousTracks.length;
    var matchIndex = -1;
    for (var i = currentIndex; i < fullQueue.length; i++) {
      if (_normalizeId(fullQueue[i].baseItemId.raw) == normalizedItemId) {
        matchIndex = i;
        break;
      }
    }
    if (matchIndex == -1) {
      for (var i = currentIndex - 1; i >= 0; i--) {
        if (_normalizeId(fullQueue[i].baseItemId.raw) == normalizedItemId) {
          matchIndex = i;
          break;
        }
      }
    }
    if (matchIndex == -1) {
      _log.warning("Remote track $itemId not in local queue; leaving local playback untouched");
      return;
    }
    final offset = matchIndex - currentIndex;
    _log.info("Syncing local playback to remote track $itemId (offset $offset, position $position)");
    await _audioHandler.skipByOffset(offset, position: position);
  }

  // ---- local -> remote sync ----

  /// Hands the local queue off to the remote session, continuing the current
  /// track from [startPosition] (see [_playQueueFromIndex]).
  Future<void> pushQueueToRemote({Duration? startPosition}) async {
    if (!isRemote) return;
    final currentIndex = _queueService.getQueue().previousTracks.length;
    await _playQueueFromIndex(currentIndex, startPosition: startPosition);
  }

  /// Serializes queue-addition requests to the remote: additions are sent
  /// fire-and-forget, and concurrent requests could be applied by the server
  /// out of order (scrambling e.g. a batch of radio tracks).
  Future<void> _additionSendChain = Future.value();

  /// Forwards items added to the local queue to the remote session's queue
  /// ([asNext]: play next vs. append at the end).
  Future<void> sendItemsToRemoteQueue(List<BaseItemId> itemIds, {required bool asNext}) {
    final sessionId = _activeSessionId;
    if (sessionId == null || itemIds.isEmpty) return Future.value();
    final send = _additionSendChain.then((_) async {
      for (final chunk in itemIds.slices(_maxItemsPerPlayRequest)) {
        await _jellyfinApiHelper.sendPlayToSession(
          sessionId: sessionId,
          itemIds: chunk,
          playCommand: asNext ? "PlayNext" : "PlayLast",
        );
      }
    });
    // Keep the chain usable after a failed send; the failure still propagates
    // to this call's awaiter.
    _additionSendChain = send.catchError((Object e) {
      _log.warning("Failed to send queue addition to remote session: $e");
    });
    return send;
  }

  /// Re-sends the queue to the remote, continuing the current track at the
  /// current position. Used for queue changes that have no incremental remote
  /// command (remove, reorder).
  Future<void> resyncQueueToRemote() async {
    if (!isRemote) return;
    final currentIndex = _queueService.getQueue().previousTracks.length;
    await _playQueueFromIndex(currentIndex, startPosition: remotePlaybackState?.position);
  }

  /// Jumps the remote to the queue item [offset] tracks away from the current
  /// one. Adjacent skips map to playstate commands; larger jumps re-send the
  /// queue with the target track as the start index.
  Future<void> skipByOffset(int offset) async {
    if (offset == 1) return next();
    if (offset == -1) return previous();
    final currentIndex = _queueService.getQueue().previousTracks.length;
    await _playQueueFromIndex(currentIndex + offset);
  }

  /// Makes the remote play the local queue from [targetIndex] (an index into
  /// the full queue, played history included) with a single PlayNow request.
  /// The queue is always sent from the target track onward (played history is
  /// dropped), capped flat at [_maxTracksPerPlayNow]: several remote clients
  /// ignore a nonzero StartIndex and would start at the first sent track, so
  /// the request never relies on it.
  ///
  /// Exception: with repeat-one active on a remote that can't self-repeat
  /// (see [_handleRemoteQueueEnded]), only the target track is sent. Queuing
  /// the tracks after it would let the remote advance to the next one on its
  /// own once the target ends, so [_handleRemoteQueueEnded] would never fire
  /// and repeat-one would have no effect; sending just the one track makes
  /// the remote's queue genuinely end after it, which re-triggers that path.
  Future<void> _playQueueFromIndex(int targetIndex, {Duration? startPosition}) async {
    final sessionId = _activeSessionId;
    if (sessionId == null) return;
    final fullQueue = _queueService.getQueue().fullQueue;
    if (fullQueue.isEmpty) return;
    final clampedTarget = targetIndex.clamp(0, fullQueue.length - 1);
    final driveRepeatOneLocally =
        _queueService.loopMode == FinampLoopMode.one && _activeSupportedCommands?.contains("SetRepeatMode") != true;
    final window = fullQueue.skip(clampedTarget).take(driveRepeatOneLocally ? 1 : _maxTracksPerPlayNow).toList();
    final itemIds = window.map((item) => item.baseItemId).toList();
    _lastPushedQueueIds = itemIds.map((id) => _normalizeId(id.raw)).toList();
    _settleDeadline = DateTime.now().add(const Duration(seconds: 10));
    // Seed the mirrored state with the pushed target: while the push settles,
    // the UI presents this expected state instead of the remote's stale one.
    _lastKnownItemId = window.first.baseItemId.raw;
    _lastKnownPositionTicks = (startPosition ?? Duration.zero).inMilliseconds * _ticksPerMillisecond;
    _log.info("Sending ${itemIds.length} queue items to remote session $sessionId, startPosition=$startPosition");
    try {
      await _jellyfinApiHelper.sendPlayToSession(
        sessionId: sessionId,
        itemIds: itemIds,
        startPositionTicks: startPosition == null ? null : startPosition.inMilliseconds * _ticksPerMillisecond,
      );
    } catch (e) {
      _settleDeadline = null;
      rethrow;
    }
    _scheduleSettleRefresh();
    // Present the optimistic post-push state right away instead of after the
    // next remote update.
    unawaited(_audioHandler.refreshPlaybackStateAndMediaNotification());
  }

  /// Sets the repeat mode on the remote session.
  Future<void> setRemoteRepeatMode(FinampLoopMode mode) async {
    final repeatMode = switch (mode) {
      FinampLoopMode.all => "RepeatAll",
      FinampLoopMode.one => "RepeatOne",
      FinampLoopMode.none => "RepeatNone",
    };
    await _sendGeneralCommand("SetRepeatMode", arguments: {"RepeatMode": repeatMode});
  }

  /// Sets the remote session's volume ([volume] is 0.0 - 1.0).
  Future<void> setVolume(double volume) {
    final level = (volume.clamp(0.0, 1.0) * 100).round();
    // Optimistically update the mirrored state so the slider doesn't snap back
    // while waiting for the next session update.
    _sessionStream.valueOrNull?.playState?.volumeLevel = level;
    _seededVolumeLevel = level;
    _pendingVolumeLevel = level;
    _pendingVolumeUntil = DateTime.now().add(_volumeHoldDuration);
    _queuedVolumeLevel = level;
    return _flushVolume();
  }

  /// Latest volume level the user set that the remote hasn't confirmed yet.
  /// Session updates still carrying an older level (in flight before the
  /// command arrived, or reported before the remote applied it) would
  /// otherwise make the slider and the system volume panel jump back, and a
  /// held volume key would then step on from the stale level.
  int? _pendingVolumeLevel;
  DateTime _pendingVolumeUntil = DateTime.fromMillisecondsSinceEpoch(0);

  /// Caps how long [_pendingVolumeLevel] overrides reported levels, in case
  /// the remote never reports exactly the requested level (e.g. it clamps).
  static const _volumeHoldDuration = Duration(seconds: 3);

  /// Level waiting to be sent while a SetVolume command is in flight.
  int? _queuedVolumeLevel;
  bool _volumeSendInFlight = false;

  /// Sends volume commands one at a time, skipping levels superseded while
  /// the previous command was in flight. Dragging the slider or holding a
  /// volume key produces many levels per second; sent concurrently they can
  /// reach the remote out of order and leave it at an older level.
  Future<void> _flushVolume() async {
    if (_volumeSendInFlight) return;
    _volumeSendInFlight = true;
    try {
      while (_queuedVolumeLevel != null) {
        final level = _queuedVolumeLevel!;
        _queuedVolumeLevel = null;
        await _sendGeneralCommand("SetVolume", arguments: {"Volume": level.toString()});
        if (_pendingVolumeLevel != null) {
          _pendingVolumeUntil = DateTime.now().add(_volumeHoldDuration);
        }
      }
    } finally {
      _volumeSendInFlight = false;
    }
  }

  /// Keeps presenting the volume the user just set until the remote reports
  /// it (or [_volumeHoldDuration] passes).
  void _applyPendingVolume(SessionInfo session) {
    final pending = _pendingVolumeLevel;
    final playState = session.playState;
    if (pending == null || playState == null) return;
    if (playState.volumeLevel == pending || DateTime.now().isAfter(_pendingVolumeUntil)) {
      _pendingVolumeLevel = null;
    } else {
      playState.volumeLevel = pending;
    }
  }

  Future<void> _sendGeneralCommand(String name, {Map<String, String>? arguments}) async {
    final sessionId = _activeSessionId;
    if (sessionId == null) {
      _log.warning("Ignoring general command '$name': no active remote session");
      return;
    }
    _log.info("Sending general command '$name' ($arguments) to remote session $sessionId");
    await _jellyfinApiHelper.sendGeneralCommandToSession(sessionId: sessionId, name: name, arguments: arguments);
  }

  // ---- transport commands ----

  Future<void> _sendCommand(String command, {int? seekPositionTicks}) async {
    final sessionId = _activeSessionId;
    if (sessionId == null) {
      _log.warning("Ignoring '$command': no active remote session");
      return;
    }
    _log.info("Sending '$command' to remote session $sessionId");
    await _jellyfinApiHelper.sendPlaystateCommand(
      sessionId: sessionId,
      command: command,
      seekPositionTicks: seekPositionTicks,
    );
  }

  /// Optimistically updates the mirrored playing state so UI toggles react
  /// immediately instead of after the next remote update.
  void _presentPlaying(bool playing) {
    final session = _sessionStream.valueOrNull;
    if (session?.playState == null) return;
    session!.playState!.isPaused = !playing;
    _sessionStream.add(session);
    _audioHandler.refreshPlaybackStateAndMediaNotification();
  }

  Future<void> playPause() {
    final playing = remotePlaybackState?.playing;
    if (playing != null) _presentPlaying(!playing);
    return _sendCommand("PlayPause");
  }

  Future<void> pause() {
    _presentPlaying(false);
    return _sendCommand("Pause");
  }

  Future<void> unpause() {
    // An idle remote (e.g. stopped while staying connected) has nothing to
    // resume; hand the local queue off again instead.
    if (!isSettling && currentRemoteState?.nowPlayingItem == null && _queueService.getQueue().currentTrack != null) {
      return pushQueueToRemote(startPosition: _audioHandler.playbackPosition);
    }
    _presentPlaying(true);
    return _sendCommand("Unpause");
  }

  Future<void> next() => _sendCommand("NextTrack");
  Future<void> previous() => _sendCommand("PreviousTrack");
  Future<void> stop() => _sendCommand("Stop");

  Future<void> seek(Duration position) {
    // Optimistically move the mirrored position so the progress bar doesn't
    // jump back until the next remote update confirms the seek.
    _lastKnownPositionTicks = position.inMilliseconds * _ticksPerMillisecond;
    final session = _sessionStream.valueOrNull;
    if (session?.playState != null) {
      session!.playState!.positionTicks = _lastKnownPositionTicks;
      _sessionStream.add(session);
      _audioHandler.refreshPlaybackStateAndMediaNotification();
    }
    return _sendCommand("Seek", seekPositionTicks: position.inMilliseconds * _ticksPerMillisecond);
  }
}
