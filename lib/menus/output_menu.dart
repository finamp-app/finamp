import 'dart:async';
import 'dart:io';

import 'package:finamp/color_schemes.g.dart';
import 'package:finamp/components/Buttons/cta_medium.dart';
import 'package:finamp/components/album_image.dart';
import 'package:finamp/components/Shortcuts/global_shortcut_manager.dart';
import 'package:finamp/components/Shortcuts/music_control_shortcuts.dart';
import 'package:finamp/components/global_snackbar.dart';
import 'package:finamp/components/themed_bottom_sheet.dart';
import 'package:finamp/components/toggleable_list_tile.dart';
import 'package:finamp/l10n/app_localizations.dart';
import 'package:finamp/models/finamp_models.dart';
import 'package:finamp/models/jellyfin_models.dart';
import 'package:finamp/services/feedback_helper.dart';
import 'package:finamp/services/finamp_settings_helper.dart';
import 'package:finamp/services/jellyfin_api.dart' as jellyfin_api;
import 'package:finamp/services/jellyfin_api_helper.dart';
import 'package:finamp/services/music_player_background_task.dart';
import 'package:finamp/services/output_route_provider.dart';
import 'package:finamp/services/queue_service.dart';
import 'package:finamp/services/playon_service.dart';
import 'package:finamp/services/remote_session_service.dart';
import 'package:finamp/services/theme_provider.dart';
import 'package:finamp/utils/platform_helper.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_sticky_header/flutter_sticky_header.dart';
import 'package:flutter_tabler_icons/flutter_tabler_icons.dart';
import 'package:flutter_to_airplay/flutter_to_airplay.dart';
import 'package:get_it/get_it.dart';

const outputMenuRouteName = "/output-menu";

Future<void> showOutputMenu({required BuildContext context, bool usePlayerTheme = true}) async {
  final queueService = GetIt.instance<QueueService>();

  FeedbackHelper.feedback(FeedbackType.selection);

  await showThemedBottomSheet<void>(
    context: context,
    item: queueService.getCurrentTrack()?.baseItem,
    routeName: outputMenuRouteName,
    minDraggableHeight: 0.2,
    buildSlivers: (context) {
      final menuEntries = [
        // SongInfo.condensed(
        //   item: item,
        //   useThemeImage: usePlayerTheme,
        // ),
        Consumer(
          builder: (context, ref, child) {
            // While AirPlay is the active output route, audio is rendered by the
            // receiver and the per-app volume has no audible effect, so pin the
            // slider to 100% and disable it. Other platforms and output modes
            // (e.g. Bluetooth) keep the normal per-app volume control.
            final airPlayActive = ref.watch(airPlayActiveProvider).valueOrNull ?? false;
            final localVolume = (ref.watch(finampSettingsProvider.currentVolume) * 100).floor() / 100.0;
            // While connected to a remote session, the slider reflects and
            // controls the remote client's volume (if it reports one);
            // MusicPlayerBackgroundTask.setVolume routes to the remote.
            return StreamBuilder<SessionInfo?>(
              stream: GetIt.instance<RemoteSessionService>().getRemoteStateStream(),
              builder: (context, snapshot) {
                final remoteSession = GetIt.instance<RemoteSessionService>();
                // Some remote sessions never report a volume (e.g. Jellyfin's
                // DLNA plugin, when it fails to read the device's volume on
                // connect). Guessing 100% there is a real hazard on an
                // amplifier driving passive speakers, so treat an unknown
                // remote volume the same as AirPlay: disable the slider
                // instead of rendering -- and sending -- a fabricated level.
                final remoteVolumeUnknown = remoteSession.isRemote && remoteSession.remoteVolume == null;
                final volumeControlDisabled = airPlayActive || remoteVolumeUnknown;
                return Column(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    VolumeSlider(
                      // AirPlay pins to 100% because full scale is meaningful
                      // there (the receiver renders audio, so "100%" isn't a
                      // guess). An unknown remote volume isn't -- rendering it
                      // full reads as "this device is at maximum volume",
                      // which is actively misleading on an amplifier, so show
                      // empty instead.
                      initialValue: remoteVolumeUnknown
                          ? 0.0
                          : (airPlayActive
                                ? 1.0
                                : (remoteSession.isRemote ? remoteSession.remoteVolume! : localVolume)),
                      enabled: !volumeControlDisabled,
                      onChange: (double currentValue) async {
                        final audioHandler = GetIt.instance<MusicPlayerBackgroundTask>();
                        audioHandler.setVolume(currentValue);
                      },
                      forceLoading: true,
                    ),
                    if (volumeControlDisabled)
                      Padding(
                        padding: const EdgeInsets.symmetric(horizontal: 16.0, vertical: 4.0),
                        child: Text(
                          AppLocalizations.of(context)!.volumeControlDisabledCastingHint,
                          style: Theme.of(context).textTheme.bodySmall,
                          textAlign: TextAlign.center,
                        ),
                      ),
                  ],
                );
              },
            );
          },
        ),
        Consumer(
          builder: (context, ref, child) {
            final volumeControlDisabled = ref.watch(airPlayActiveProvider).valueOrNull ?? false;
            return isDesktop && !volumeControlDisabled
                ? Center(
                    child: Text(
                      AppLocalizations.of(context)!.volumeControlHint(
                        "${GlobalShortcuts.getDisplay(VolumeUpIntent)} / "
                        "${GlobalShortcuts.getDisplay(VolumeDownIntent)}",
                      ),
                      style: Theme.of(context).textTheme.bodySmall,
                      textAlign: TextAlign.center,
                    ),
                  )
                : SizedBox.shrink();
          },
        ),
        const SizedBox(height: 10),
      ];

      var menu = [
        SliverStickyHeader(
          header: const OutputMenuHeader(),
          sliver: SliverToBoxAdapter(child: SizedBox.shrink()),
        ),
        SliverStickyHeader(
          header: Padding(
            padding: const EdgeInsets.only(top: 10.0, bottom: 8.0, left: 16.0, right: 16.0),
            child: Text(
              AppLocalizations.of(context)!.outputMenuVolumeSectionTitle,
              // AppLocalizations.of(context)!.outputMenuVolumeSectionTitle,
              style: Theme.of(context).textTheme.titleMedium,
            ),
          ),
          sliver: MenuMask(
            height: OutputMenuHeader.defaultHeight,
            child: SliverList(delegate: SliverChildListDelegate.fixed(menuEntries)),
          ),
        ),
        // One combined device list: native audio outputs (Android) and remote
        // Jellyfin sessions this device can cast to / control (Play On /
        // Connect; not available in offline mode).
        if (Platform.isAndroid || !FinampSettingsHelper.finampSettings.isOffline)
          SliverStickyHeader(
            header: Padding(
              padding: const EdgeInsets.only(top: 10.0, bottom: 8.0, left: 16.0, right: 16.0),
              child: Text(
                AppLocalizations.of(context)!.outputMenuDevicesSectionTitle,
                style: Theme.of(context).textTheme.titleMedium,
              ),
            ),
            sliver: MenuMask(height: OutputMenuHeader.defaultHeight, child: OutputTargetList()),
          ),
      ];
      // TODO better estimate, how to deal with lag getting playlists?
      var stackHeight = MediaQuery.heightOf(context) * (Platform.isAndroid ? 0.75 : 0.55);
      return (stackHeight, menu);
    },
  );
}

class OutputMenuHeader extends ConsumerWidget {
  const OutputMenuHeader({super.key});

  static MenuMaskHeight defaultHeight = MenuMaskHeight(36.0);

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    return Padding(
      padding: const EdgeInsets.only(top: 6.0, bottom: 16.0),
      child: Row(
        mainAxisAlignment: MainAxisAlignment.spaceBetween,
        children: [
          SizedBox(
            // just for justifying the remaining contents of the row
            width: 38,
          ),
          Center(
            child: Text(
              AppLocalizations.of(context)!.outputMenuTitle,
              // AppLocalizations.of(context)!.outputMenuTitle,
              style: TextStyle(
                color: Theme.of(context).textTheme.bodyLarge!.color!,
                fontSize: 18,
                fontWeight: FontWeight.w400,
              ),
            ),
          ),
          if (Platform.isIOS || Platform.isMacOS)
            Padding(
              padding: const EdgeInsets.symmetric(horizontal: 8.0),
              child: AnimatedSwitcher(
                duration: MediaQuery.disableAnimationsOf(context) ? Duration.zero : const Duration(milliseconds: 1000),
                switchOutCurve: const Threshold(0.0),
                child: Consumer(
                  builder: (context, ref, child) {
                    return AirPlayRoutePickerView(
                      key: ValueKey(ref.watch(localThemeProvider).primary),
                      tintColor: ref.watch(localThemeProvider).primary,
                      activeTintColor: jellyfinBlueColor,
                      onShowPickerView: () => FeedbackHelper.feedback(FeedbackType.selection),
                    );
                  },
                ),
              ),
            ),
          if (Platform.isAndroid)
            IconButton(
              icon: Icon(TablerIcons.cast),
              onPressed: () {
                final audioHandler = GetIt.instance<MusicPlayerBackgroundTask>();
                audioHandler.getRoutes();
                // audioHandler.setOutputToDeviceSpeaker();
                // audioHandler.setOutputToBluetoothDevice();
                audioHandler.showOutputSwitcherDialog();
              },
            ),
          if (!Platform.isAndroid && !Platform.isIOS && !Platform.isMacOS) SizedBox(width: 32, height: 8),
        ],
      ),
    );
  }
}

/// One combined list of playback targets: the device's native audio outputs
/// (Android output switcher routes) and the remote Jellyfin sessions this
/// device can hand playback off to / control (Play On / Connect), the latter
/// distinguished only by their cast icon. Local outputs and remote control
/// are mutually exclusive: while connected to a remote session the native
/// routes are replaced by a single synthetic "this device" tile that migrates
/// playback back; that tile also stands in on platforms without native
/// routes.
class OutputTargetList extends StatefulWidget {
  const OutputTargetList({super.key});

  @override
  State<OutputTargetList> createState() => _OutputTargetListState();
}

class _OutputTargetListState extends State<OutputTargetList> {
  final audioHandler = GetIt.instance<MusicPlayerBackgroundTask>();
  final _remoteSessionService = GetIt.instance<RemoteSessionService>();

  // Native routes and remote sessions load independently, so the (fast,
  // local) routes can be shown immediately while the (slow, server
  // round-trip) session list is still loading. Null = still loading.
  List<FinampOutputRoute>? _routes;
  List<SessionInfo>? _sessions;

  /// Discards results of superseded loads (the list is reloaded on remote
  /// state changes and after switching routes).
  int _loadGeneration = 0;

  String? switchingToRoute;
  String? _connectingToSessionId;
  String? _adoptingSessionId;
  bool _disconnecting = false;
  bool _stoppingRemote = false;
  StreamSubscription<SessionInfo?>? _remoteStateSubscription;

  /// Server-pushed session lists while the menu is open, so devices that come
  /// online (or go away) and what they're playing show up without reopening
  /// the menu.
  StreamSubscription<List<SessionInfo>>? _liveSessionsSubscription;

  /// Set once a live session list arrived; a slower initial fetch must not
  /// overwrite it with older data.
  bool _haveLiveSessions = false;

  /// This device's Jellyfin device id, to leave this device out of the list.
  Future<String?>? _myDeviceId;

  @override
  void initState() {
    super.initState();
    _loadTargets();
    _startLiveSessions();
    // Reload when the connected session changes (e.g. auto-disconnect while
    // the menu is open): the list content depends on remote state (native
    // routes are hidden while remote).
    _remoteStateSubscription = _remoteSessionService.getRemoteStateStream().distinct((a, b) => a?.id == b?.id).listen((
      _,
    ) {
      if (mounted) {
        setState(_loadTargets);
      }
    });
  }

  @override
  void dispose() {
    _remoteStateSubscription?.cancel();
    if (_liveSessionsSubscription != null) {
      _liveSessionsSubscription!.cancel();
      GetIt.instance<PlayOnService>().stopSessionUpdates();
    }
    super.dispose();
  }

  bool get _canListSessions {
    final settings = FinampSettingsHelper.finampSettings;
    return !settings.isOffline && settings.enablePlayon;
  }

  void _startLiveSessions() {
    // Controlling other devices needs the Play On websocket, so there's
    // nothing to list while offline or with Play On disabled.
    if (!_canListSessions) return;
    _liveSessionsSubscription = GetIt.instance<PlayOnService>().startSessionUpdates().listen((sessions) async {
      final List<SessionInfo> controllable;
      try {
        controllable = await _controllableSessions(sessions);
      } catch (_) {
        // Keep the current list; the next push retries.
        _myDeviceId = null;
        return;
      }
      if (!mounted) return;
      _haveLiveSessions = true;
      setState(() => _sessions = controllable);
    });
  }

  /// Reloads the targets. Lists already shown stay on screen until the new
  /// ones arrive, so a reload (e.g. once a connection is confirmed) doesn't
  /// flash the menu back to a loading spinner.
  void _loadTargets() {
    final generation = ++_loadGeneration;
    if (!_canListSessions) _sessions = [];
    unawaited(
      audioHandler
          .getRoutes() // empty off-Android
          .then((routes) {
            if (mounted && generation == _loadGeneration) setState(() => _routes = routes);
          })
          .catchError((Object e) {
            GlobalSnackbar.error(e);
            if (mounted && generation == _loadGeneration) setState(() => _routes = []);
          }),
    );
    if (_canListSessions && !_haveLiveSessions) {
      unawaited(
        _loadSessions().then((sessions) {
          if (mounted && generation == _loadGeneration && !_haveLiveSessions) setState(() => _sessions = sessions);
        }),
      );
    }
  }

  Future<List<SessionInfo>> _controllableSessions(List<SessionInfo> sessions) async {
    _myDeviceId ??= jellyfin_api
        .getDeviceInfo(deviceId: FinampSettingsHelper.finampSettings.deviceId)
        .then((info) => info.id);
    final myDeviceId = await _myDeviceId;
    return sessions.where((s) => s.supportsRemoteControl && s.deviceId != myDeviceId).toList();
  }

  /// Orders the session list for display: the connected device (or the one
  /// being connected to, so it moves as soon as it's tapped instead of
  /// jumping once the connection is confirmed) comes first, the rest by
  /// name. The server orders by last activity, which changes with every
  /// progress report, so its order would reshuffle the live list constantly.
  List<SessionInfo> _ordered(List<SessionInfo> sessions) {
    final pinnedId =
        _connectingToSessionId ?? (_remoteSessionService.isRemote ? _remoteSessionService.activeSessionId : null);
    int rank(SessionInfo s) => s.id == pinnedId ? 0 : 1;
    String key(SessionInfo s) => _sessionDisplayName(s).toLowerCase();
    return [...sessions]..sort((a, b) {
      final byRank = rank(a).compareTo(rank(b));
      if (byRank != 0) return byRank;
      final byName = key(a).compareTo(key(b));
      if (byName != 0) return byName;
      return (a.id ?? "").compareTo(b.id ?? "");
    });
  }

  /// Loads the remote sessions this device can control. A failure shouldn't
  /// take the native outputs down with it, so it surfaces as a snackbar and
  /// an empty list.
  Future<List<SessionInfo>> _loadSessions() async {
    try {
      return await _controllableSessions(await GetIt.instance<JellyfinApiHelper>().getSessions());
    } catch (e) {
      GlobalSnackbar.message((context) => AppLocalizations.of(context)!.playOnDeviceListError(e.toString()));
      return [];
    }
  }

  Future<void> _selectRoute(FinampOutputRoute route) async {
    setState(() {
      switchingToRoute = route.name;
    });
    try {
      // Route first, then bring playback back, so it doesn't briefly come
      // out of the previous output.
      await audioHandler.setOutputToRoute(route);
      if (_remoteSessionService.isRemote) {
        await _disconnect();
      }
    } finally {
      if (mounted) {
        setState(() {
          switchingToRoute = null;
          _loadTargets();
        });
      }
    }
  }

  @override
  Widget build(BuildContext context) {
    final routes = _routes;
    final sessions = _sessions;
    if (routes == null) {
      return SliverList(
        delegate: SliverChildListDelegate.fixed([
          const Center(child: CircularProgressIndicator.adaptive()),
          if (Platform.isAndroid) openOsOutputOptionsButton(context),
        ]),
      );
    }
    // The native outputs (Android: device speaker, connected Bluetooth
    // devices, ...) are listed also while a remote session is connected, so
    // headphones connected meanwhile show up and can be picked directly;
    // picking one migrates playback back to this device on that output.
    // None of them is selected then, since playback is on the remote. The
    // synthetic "this device" tile stands in when there are no native routes
    // (non-Android).
    final isRemote = _remoteSessionService.isRemote;
    final showRoutes = routes.isNotEmpty;
    final targets = <Widget>[
      if (!showRoutes) _thisDeviceTile(context),
      if (showRoutes)
        ...routes.map(
          (route) => OutputSelectorTile(
            routeInfo: route,
            isSelected: !isRemote && route.isSelected,
            isLoading: switchingToRoute == route.name,
            onSelect: () => _selectRoute(route),
          ),
        ),
      // Remote sessions get appended as soon as the server responds.
      if (sessions == null)
        const Center(
          child: Padding(padding: EdgeInsets.all(12.0), child: CircularProgressIndicator.adaptive()),
        )
      else
        ..._ordered(sessions).map((session) => _sessionTile(context, session)),
      if (!FinampSettingsHelper.finampSettings.isOffline && !FinampSettingsHelper.finampSettings.enablePlayon)
        Padding(
          padding: const EdgeInsets.all(12.0),
          child: Text(
            AppLocalizations.of(context)!.playOnControlRequiresPlayOn,
            textAlign: TextAlign.center,
            style: Theme.of(context).textTheme.bodySmall,
          ),
        ),
      if (Platform.isAndroid && !isRemote) openOsOutputOptionsButton(context),
    ];
    return SliverList(delegate: SliverChildListDelegate.fixed(targets));
  }

  Widget openOsOutputOptionsButton(BuildContext context) {
    return Padding(
      padding: const EdgeInsets.only(top: 16.0),
      child: Row(
        mainAxisAlignment: MainAxisAlignment.center,
        children: [
          CTAMedium(
            text: AppLocalizations.of(context)!.outputMenuOpenConnectionSettingsButtonTitle,
            icon: TablerIcons.cast,
            //accentColor: Theme.of(context).colorScheme.primary,
            onPressed: () async {
              final audioHandler = GetIt.instance<MusicPlayerBackgroundTask>();
              // await audioHandler.showOutputSwitcherDialog();
              await audioHandler.openBluetoothSettings();
            },
          ),
        ],
      ),
    );
  }

  String _sessionDisplayName(SessionInfo session) =>
      session.deviceName ?? session.client ?? AppLocalizations.of(context)!.playOnUnknownDevice;

  Future<void> _connect(SessionInfo session) async {
    final queueService = GetIt.instance<QueueService>();
    final hasLocalQueue = queueService.getQueue().currentTrack != null;
    final remoteIsPlaying = session.nowPlayingItem != null;

    // If the target is already playing something, let the user choose between
    // just controlling that playback and migrating the local queue over
    // (overriding the remote queue).
    bool migrateQueue;
    if (remoteIsPlaying && hasLocalQueue) {
      final migrateChoice = await showDialog<bool>(
        context: context,
        builder: (context) => AlertDialog(
          title: Text(AppLocalizations.of(context)!.playOnSessionActivePromptTitle),
          content: Text(AppLocalizations.of(context)!.playOnSessionActivePromptBody(_sessionDisplayName(session))),
          actions: [
            TextButton(
              onPressed: () => Navigator.of(context).pop(),
              child: Text(MaterialLocalizations.of(context).cancelButtonLabel),
            ),
            TextButton(
              onPressed: () => Navigator.of(context).pop(false),
              child: Text(AppLocalizations.of(context)!.playOnAttachAction),
            ),
            TextButton(
              onPressed: () => Navigator.of(context).pop(true),
              child: Text(AppLocalizations.of(context)!.playOnMigrateAction),
            ),
          ],
        ),
      );
      if (migrateChoice == null) return; // cancelled
      migrateQueue = migrateChoice;
    } else {
      // Only one side has a queue (or neither): migrate ours if we have one,
      // otherwise attach to whatever the remote has.
      migrateQueue = hasLocalQueue;
    }

    setState(() {
      _connectingToSessionId = session.id;
    });
    try {
      final adoptionResult = await _remoteSessionService.connect(session, migrateQueue: migrateQueue);
      final deviceName = _sessionDisplayName(session);
      if (migrateQueue) {
        GlobalSnackbar.message((context) => AppLocalizations.of(context)!.playOnPlayingOnDevice(deviceName));
      } else if (adoptionResult == QueueAdoptionResult.currentTrackOnly) {
        // The device doesn't report a queue at all (e.g. Jellyfin's DLNA
        // plugin): say so, the same way the explicit adopt action does,
        // rather than leaving the impression the (unrelated) local queue on
        // screen is what's actually playing.
        GlobalSnackbar.message((context) => AppLocalizations.of(context)!.playOnTrackAdopted(deviceName));
      } else {
        GlobalSnackbar.message((context) => AppLocalizations.of(context)!.playOnConnectedTo(deviceName));
      }
    } on PlayOnUnavailableException catch (e) {
      GlobalSnackbar.message(
        (context) => switch (e.reason) {
          PlayOnUnavailableReason.disabled => AppLocalizations.of(context)!.playOnControlRequiresPlayOn,
          PlayOnUnavailableReason.offline ||
          PlayOnUnavailableReason.connectionFailed => AppLocalizations.of(context)!.playOnLiveConnectionFailed,
        },
      );
    } catch (e) {
      GlobalSnackbar.message((context) => AppLocalizations.of(context)!.playOnConnectFailed(e.toString()));
    } finally {
      if (mounted) {
        setState(() {
          _connectingToSessionId = null;
        });
      }
    }
  }

  Future<void> _disconnect() async {
    setState(() {
      _disconnecting = true;
    });
    try {
      await _remoteSessionService.disconnect();
      GlobalSnackbar.message((context) => AppLocalizations.of(context)!.playOnDisconnected);
    } finally {
      if (mounted) {
        setState(() {
          _disconnecting = false;
        });
      }
    }
  }

  /// Stops playback on the connected remote and fully disconnects, leaving this
  /// device's own queue restored but paused (or cleared if there was none).
  Future<void> _stopAndDisconnect() async {
    setState(() {
      _stoppingRemote = true;
    });
    try {
      await _remoteSessionService.stopAndDisconnect(restoreLocalQueue: true);
      GlobalSnackbar.message((context) => AppLocalizations.of(context)!.playOnStoppedAndDisconnected);
    } finally {
      if (mounted) {
        setState(() {
          _stoppingRemote = false;
        });
      }
    }
  }

  /// Pulls a remote device's queue onto this device and plays it here, without
  /// connecting to or controlling that device.
  Future<void> _adoptQueue(SessionInfo session) async {
    setState(() {
      _adoptingSessionId = session.id;
    });
    try {
      final result = await _remoteSessionService.adoptQueueFrom(session);
      final deviceName = _sessionDisplayName(session);
      switch (result) {
        case QueueAdoptionResult.queue:
          GlobalSnackbar.message((context) => AppLocalizations.of(context)!.playOnQueueAdopted(deviceName));
        case QueueAdoptionResult.currentTrackOnly:
          GlobalSnackbar.message((context) => AppLocalizations.of(context)!.playOnTrackAdopted(deviceName));
        case QueueAdoptionResult.nothing:
          GlobalSnackbar.message((context) => AppLocalizations.of(context)!.playOnNothingToAdopt(deviceName));
      }
    } catch (e) {
      GlobalSnackbar.error(e);
    } finally {
      if (mounted) {
        setState(() {
          _adoptingSessionId = null;
        });
      }
    }
  }

  /// The kind of device Finamp is running on, for the "This phone" /
  /// "This tablet" / "This computer" label of the local playback entry.
  String _thisDeviceType(BuildContext context) {
    if (isDesktop) return "computer";
    return MediaQuery.sizeOf(context).shortestSide >= 600 ? "tablet" : "phone";
  }

  Widget _thisDeviceTile(BuildContext context) {
    final isLocal = !_remoteSessionService.isRemote;
    return ToggleableListTile(
      isLoading: _disconnecting,
      title: AppLocalizations.of(context)!.playOnThisDevice(_thisDeviceType(context)),
      subtitle: AppLocalizations.of(context)!.deviceType("speaker"),
      leading: Container(
        padding: const EdgeInsets.all(16.0),
        color: Theme.of(context).colorScheme.primary.withValues(alpha: 0.3),
        child: Icon(isDesktop ? TablerIcons.device_laptop : TablerIcons.device_mobile),
      ),
      icon: isLocal ? TablerIcons.device_speaker_filled : TablerIcons.device_speaker,
      state: isLocal,
      onToggle: (bool currentState) async {
        // Tapping the local device while connected pauses the remote and
        // migrates playback back to this device.
        if (!isLocal) {
          await _disconnect();
        }
      },
      confirmationFeedback: false,
      enabled: true,
    );
  }

  Widget _sessionTile(BuildContext context, SessionInfo session) {
    final isConnected = _remoteSessionService.isRemote && _remoteSessionService.activeSessionId == session.id;
    final nowPlayingItem = session.nowPlayingItem;
    final themeColor = Theme.of(context).colorScheme.primary;

    // While connected, offer an explicit "stop & disconnect" action that stops
    // the remote (clearing its queue) and returns to this device. For a device
    // that's playing but not connected, offer to pull its queue onto this
    // device and play it here, without connecting to (controlling) it.
    Widget? trailing;
    if (isConnected) {
      // Sized like the speaker icon it replaces, so it lines up with the
      // other tiles' icons. Without shrinkWrap, Material pads the button to
      // a 48 px tap target, which pushed the icon 6 px left of the others.
      trailing = IconButton(
        icon: const Icon(TablerIcons.player_stop_filled),
        iconSize: 36.0,
        padding: EdgeInsets.zero,
        constraints: const BoxConstraints.tightFor(width: 36.0, height: 36.0),
        style: const ButtonStyle(tapTargetSize: MaterialTapTargetSize.shrinkWrap),
        color: Theme.of(context).colorScheme.error,
        tooltip: AppLocalizations.of(context)!.playOnStopAndDisconnect,
        onPressed: _stoppingRemote ? null : _stopAndDisconnect,
      );
    } else if (nowPlayingItem != null) {
      trailing = Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          IconButton(
            icon: const Icon(TablerIcons.transfer_in),
            color: themeColor,
            tooltip: AppLocalizations.of(context)!.playOnAdoptQueue,
            onPressed: _adoptingSessionId == session.id ? null : () => _adoptQueue(session),
          ),
          Icon(TablerIcons.device_speaker, size: 36.0, color: themeColor),
        ],
      );
    }

    return ToggleableListTile(
      isLoading:
          _connectingToSessionId == session.id || _adoptingSessionId == session.id || (isConnected && _stoppingRemote),
      title: _sessionDisplayName(session),
      subtitle: session.client ?? AppLocalizations.of(context)!.deviceType("unknown"),
      // Surface what the device is currently playing (so the user knows what
      // they would take over) through its album art; a small cast badge keeps
      // the tile recognizable as a remote (cast) target. Idle devices keep
      // the plain cast icon.
      leading: nowPlayingItem != null
          ? Stack(
              children: [
                AlbumImage(item: nowPlayingItem),
                Positioned(
                  right: 2.0,
                  bottom: 2.0,
                  child: Container(
                    padding: const EdgeInsets.all(2.0),
                    decoration: BoxDecoration(color: Colors.black54, borderRadius: BorderRadius.circular(4.0)),
                    child: const Icon(TablerIcons.cast, size: 14.0, color: Colors.white),
                  ),
                ),
              ],
            )
          : Container(
              padding: const EdgeInsets.all(16.0),
              color: Theme.of(context).colorScheme.primary.withValues(alpha: 0.3),
              // The icon marks the tile as a remote (cast) target; the
              // connection state is conveyed by the tile's active state, not
              // the icon.
              child: Icon(TablerIcons.cast),
            ),
      icon: isConnected ? TablerIcons.device_speaker_filled : TablerIcons.device_speaker,
      trailing: trailing,
      // Keep the separator the other tiles show, also when the speaker icon is
      // replaced by actions.
      divider: true,
      state: isConnected,
      onToggle: (bool currentState) async {
        // Already connected to this session: nothing to do. Disconnecting is
        // done via the stop button, or by selecting another device (or the
        // local one).
        if (!isConnected) {
          await _connect(session);
        }
      },
      confirmationFeedback: false,
      enabled: true,
    );
  }
}

class OutputSelectorTile extends StatelessWidget {
  const OutputSelectorTile({
    super.key,
    required this.routeInfo,
    required this.isSelected,
    this.isLoading = false,
    required this.onSelect,
  });

  final FinampOutputRoute routeInfo;
  final bool isSelected;
  final bool isLoading;
  final Future<void> Function() onSelect;

  @override
  Widget build(BuildContext context) {
    return ToggleableListTile(
      isLoading: isLoading,
      title: routeInfo.name,
      subtitle: (routeInfo.isDeviceSpeaker
          ? AppLocalizations.of(context)!.deviceType("speaker")
          : switch (routeInfo.deviceType) {
              1 => AppLocalizations.of(context)!.deviceType("tv"),
              3 => AppLocalizations.of(context)!.deviceType("bluetooth"),
              _ => AppLocalizations.of(context)!.deviceType("unknown"),
            }),
      // subtitle: AppLocalizations.of(context)!.songCount(childCount ?? 0),
      leading: Container(
        padding: const EdgeInsets.all(16.0),
        color: Theme.of(context).colorScheme.primary.withValues(alpha: 0.3),
        child: Icon(switch (routeInfo.deviceType) {
          1 => TablerIcons.device_tv,
          3 => TablerIcons.bluetooth,
          _ => TablerIcons.volume,
        }),
      ),
      icon: isSelected ? TablerIcons.device_speaker_filled : TablerIcons.device_speaker,
      state: isSelected,
      onToggle: (bool currentState) => onSelect(),
      confirmationFeedback: false,
      enabled: true,
    );
  }
}

class VolumeSlider extends ConsumerStatefulWidget {
  const VolumeSlider({
    super.key,
    required this.initialValue,
    required this.onChange,
    this.forceLoading = false,
    this.feedback = true,
    this.enabled = true,
  });

  final double initialValue;
  final bool forceLoading;
  final Future<void> Function(double currentValue) onChange;
  final bool feedback;
  final bool enabled;

  @override
  ConsumerState<VolumeSlider> createState() => _VolumeSliderState();
}

class _VolumeSliderState extends ConsumerState<VolumeSlider> {
  double currentValue = 0;
  Timer? debounce;

  /// While the user drags, the slider follows the finger only. Volume reports
  /// arriving meanwhile (a remote session reports about once a second) still
  /// carry an older level, since the latest one is debounced, and adopting
  /// them would make the slider jump back under the finger.
  bool _dragging = false;

  @override
  void initState() {
    super.initState();
    currentValue = widget.initialValue;
  }

  @override
  void didUpdateWidget(VolumeSlider oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (widget.forceLoading && !_dragging) {
      currentValue = widget.initialValue;
    }
  }

  @override
  void dispose() {
    debounce?.cancel();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final colorScheme = Theme.of(context).colorScheme;
    final themeColor = colorScheme.primary;
    const double sliderHeight = 56.0;
    final labelStyle = Theme.of(context).textTheme.bodyLarge?.copyWith(fontWeight: FontWeight.w600);
    final label = "${(currentValue * 100).round()}%";
    // The label is drawn twice, each copy clipped to one side of the fill
    // edge, so it stays readable on the (light) fill and on the track alike.
    Widget buildLabel(Color color) => IgnorePointer(
      child: Center(
        child: Text(label, style: labelStyle?.copyWith(color: color)),
      ),
    );
    return Padding(
      padding: const EdgeInsets.only(left: 12.0, right: 12.0, top: 4.0, bottom: 4.0),
      child: Opacity(
        opacity: widget.enabled ? 1.0 : 0.6,
        child: Container(
          decoration: ShapeDecoration(
            color: themeColor.withValues(alpha: 0.3),
            shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(12)),
          ),
          clipBehavior: Clip.antiAlias,
          padding: EdgeInsets.zero,
          child: Stack(
            children: [
              SizedBox(
                height: sliderHeight,
                width: double.infinity,
                child: SliderTheme(
                  data: SliderThemeData(
                    trackHeight: sliderHeight,
                    // Same as container height
                    padding: EdgeInsets.zero,

                    trackShape: RoundedRectangleTrackShape(),
                    thumbShape: VerticalSliderThumbShape(thumbWidth: 2.0, thumbHeight: 24.0, borderRadius: 8.0),
                    thumbColor: Colors.white,
                    activeTrackColor: themeColor,
                    inactiveTrackColor: themeColor.withValues(alpha: 0.3),
                    overlayShape: SliderComponentShape.noOverlay,
                  ),
                  child: Slider(
                    value: currentValue,
                    // A null callback disables the slider; used while AirPlay is
                    // active so the per-app volume stays pinned at 100%.
                    onChangeStart: !widget.enabled ? null : (_) => _dragging = true,
                    onChanged: !widget.enabled
                        ? null
                        : (value) {
                            setState(() {
                              currentValue = value;
                            });
                            if (debounce?.isActive ?? false) debounce!.cancel();
                            debounce = Timer(const Duration(milliseconds: 100), () {
                              widget.onChange(value);
                            });
                          },
                    onChangeEnd: (value) async {
                      _dragging = false;
                      // The final level is sent right away; a pending
                      // debounced send would only repeat (or precede) it.
                      debounce?.cancel();
                      unawaited(widget.onChange(value));
                      if (widget.feedback) {
                        FeedbackHelper.feedback(FeedbackType.selection);
                      }
                      setState(() {
                        currentValue = value;
                      });
                    },
                    autofocus: false,
                    focusNode: FocusNode(skipTraversal: true, canRequestFocus: false),
                  ),
                ),
              ),
              Positioned.fill(child: buildLabel(colorScheme.onSurface)),
              Positioned.fill(
                child: ClipRect(clipper: _FractionClipper(currentValue), child: buildLabel(colorScheme.onPrimary)),
              ),
            ],
          ),
        ),
      ),
    );
  }
}

/// Clips to the leading [fraction] of the child's width.
class _FractionClipper extends CustomClipper<Rect> {
  _FractionClipper(this.fraction);

  final double fraction;

  @override
  Rect getClip(Size size) => Rect.fromLTRB(0, 0, size.width * fraction.clamp(0.0, 1.0), size.height);

  @override
  bool shouldReclip(_FractionClipper oldClipper) => oldClipper.fraction != fraction;
}

/// Full-size track whose fill ends exactly at the slider value, so the fill
/// edge sits under the finger and 50% is the middle of the bar.
class RoundedRectangleTrackShape extends RoundedRectSliderTrackShape {
  /// Not "rounded" as far as [Slider] is concerned: a rounded track makes it
  /// keep the thumb half a track height away from both ends, which shifted
  /// the thumb off its value (and touch position) by up to 28 px.
  @override
  bool get isRounded => false;

  @override
  Rect getPreferredRect({
    required RenderBox parentBox,
    Offset offset = Offset.zero,
    required SliderThemeData sliderTheme,
    bool isEnabled = false,
    bool isDiscrete = false,
  }) {
    final double trackHeight = sliderTheme.trackHeight ?? 0;
    final double trackLeft = offset.dx;
    final double trackTop = offset.dy + (parentBox.size.height - trackHeight) / 2;
    final double trackWidth = parentBox.size.width;

    return Rect.fromLTWH(trackLeft, trackTop, trackWidth, trackHeight);
  }

  @override
  void paint(
    PaintingContext context,
    Offset offset, {
    required RenderBox parentBox,
    required SliderThemeData sliderTheme,
    required Animation<double> enableAnimation,
    required TextDirection textDirection,
    required Offset thumbCenter,
    Offset? secondaryOffset,
    bool isDiscrete = false,
    bool isEnabled = false,
    double additionalActiveTrackHeight = 0,
  }) {
    final Canvas canvas = context.canvas;
    final Rect trackRect = getPreferredRect(
      parentBox: parentBox,
      offset: offset,
      sliderTheme: sliderTheme,
      isEnabled: isEnabled,
      isDiscrete: isDiscrete,
    );

    final activeRect = Rect.fromLTRB(trackRect.left, trackRect.top, thumbCenter.dx, trackRect.bottom);

    final Paint activePaint = Paint()..color = sliderTheme.activeTrackColor!;
    final Paint inactivePaint = Paint()..color = sliderTheme.inactiveTrackColor!;

    const radius = Radius.circular(12.0);

    canvas.drawRRect(RRect.fromRectAndRadius(trackRect, radius), inactivePaint);

    if (activeRect.width > 0) {
      canvas.drawRRect(RRect.fromRectAndRadius(activeRect, radius), activePaint);
    }
  }
}

/// A short vertical bar drawn just inside the end of the fill. Near the ends
/// of the track it's kept [inset] away from the edge, so it stays visible
/// (and shows where to grab) at 0% and 100%.
class VerticalSliderThumbShape extends SliderComponentShape {
  final double thumbWidth;
  final double thumbHeight;
  final double borderRadius;
  final double inset;

  VerticalSliderThumbShape({
    this.thumbWidth = 4.0,
    this.thumbHeight = 40.0,
    this.borderRadius = 8.0,
    this.inset = 10.0,
  });

  @override
  Size getPreferredSize(bool isEnabled, bool isDiscrete) {
    return Size(thumbWidth, thumbHeight);
  }

  @override
  void paint(
    PaintingContext context,
    Offset center, {
    required Animation<double> activationAnimation,
    required Animation<double> enableAnimation,
    required bool isDiscrete,
    required TextPainter labelPainter,
    required RenderBox parentBox,
    required SliderThemeData sliderTheme,
    required TextDirection textDirection,
    required double value,
    required double textScaleFactor,
    required Size sizeWithOverflow,
  }) {
    final Paint paint = Paint()
      ..color = sliderTheme.thumbColor!
      ..style = PaintingStyle.fill;

    final double minX = inset;
    final double maxX = parentBox.size.width - inset;
    final double x = maxX > minX ? (center.dx - inset).clamp(minX, maxX) : center.dx;

    final Rect thumbRect = Rect.fromCenter(center: Offset(x, center.dy), width: thumbWidth, height: thumbHeight);

    context.canvas.drawRRect(RRect.fromRectAndRadius(thumbRect, Radius.circular(borderRadius)), paint);
  }
}
