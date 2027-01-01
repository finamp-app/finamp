import 'dart:async';

import 'package:finamp/components/global_snackbar.dart';
import 'package:finamp/l10n/app_localizations.dart';
import 'package:finamp/services/cast/cast_backend.dart';
import 'package:finamp/services/cast/cast_service.dart';
import 'package:flutter/material.dart';
import 'package:flutter_tabler_icons/flutter_tabler_icons.dart';
import 'package:get_it/get_it.dart';

/// Opens the device picker: starts discovery, shows the sheet, and stops
/// discovery when the sheet closes (battery). An active cast session keeps
/// running after the sheet is dismissed — the app bar icon stays accented.
Future<void> showCastDevicePicker(BuildContext context) async {
  final castService = GetIt.instance<CastService>();
  await castService.startDiscovery();
  if (!context.mounted) return;
  await showModalBottomSheet<void>(
    context: context,
    showDragHandle: true,
    builder: (context) => _CastDevicePickerSheet(castService: castService),
  );
  await castService.stopDiscovery();
}

class _CastDevicePickerSheet extends StatefulWidget {
  const _CastDevicePickerSheet({required this.castService});

  final CastService castService;

  @override
  State<_CastDevicePickerSheet> createState() => _CastDevicePickerSheetState();
}

class _CastDevicePickerSheetState extends State<_CastDevicePickerSheet> {
  Timer? _emptyScanTimer;
  bool _scanTimedOut = false;

  @override
  void initState() {
    super.initState();
    // After a few seconds with no devices, say "nothing found" instead of
    // implying the scan is still working.
    _emptyScanTimer = Timer(const Duration(seconds: 5), () {
      if (mounted) setState(() => _scanTimedOut = true);
    });
  }

  @override
  void dispose() {
    _emptyScanTimer?.cancel();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final l10n = AppLocalizations.of(context)!;
    final castService = widget.castService;
    return SafeArea(
      child: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Padding(
            padding: const EdgeInsets.symmetric(horizontal: 24.0),
            child: ValueListenableBuilder<CastDevice?>(
              valueListenable: castService.connectedDevice,
              builder: (context, device, _) {
                final casting = castService.castModeActive.value;
                return Row(
                  children: [
                    Expanded(
                      child: Text(
                        casting && device != null ? l10n.castingTo(device.name) : l10n.castDevices,
                        style: Theme.of(context).textTheme.titleMedium,
                      ),
                    ),
                    if (device != null)
                      TextButton(
                        onPressed: () async {
                          Navigator.pop(context);
                          // User-initiated stop: hand the receiver's track +
                          // position back to the phone, paused — the user
                          // presses play to continue. Never auto-start.
                          await castService.stopCasting(handOffPosition: true);
                        },
                        child: Text(l10n.stopCasting),
                      ),
                  ],
                );
              },
            ),
          ),
          ValueListenableBuilder<CastConnectionState>(
            valueListenable: castService.connectionState,
            builder: (context, state, _) =>
                state == CastConnectionState.connecting ? const LinearProgressIndicator() : const SizedBox.shrink(),
          ),
          Flexible(
            child: StreamBuilder<List<CastDevice>>(
              stream: castService.devices,
              builder: (context, snapshot) {
                final devices = snapshot.data ?? const <CastDevice>[];
                if (devices.isEmpty) {
                  return Padding(
                    padding: const EdgeInsets.all(24.0),
                    child: Text(
                      _scanTimedOut ? l10n.noCastDevicesFound : l10n.scanningForCastDevices,
                      textAlign: TextAlign.center,
                    ),
                  );
                }
                return ListView(
                  shrinkWrap: true,
                  children: [
                    for (final device in devices) _DeviceTile(castService: castService, device: device),
                  ],
                );
              },
            ),
          ),
        ],
      ),
    );
  }
}

class _DeviceTile extends StatelessWidget {
  const _DeviceTile({required this.castService, required this.device});

  final CastService castService;
  final CastDevice device;

  @override
  Widget build(BuildContext context) {
    final isActive = castService.connectedDevice.value?.id == device.id;
    return ListTile(
      leading: Icon(TablerIcons.cast, color: isActive ? Theme.of(context).colorScheme.primary : null),
      title: Text(device.name),
      subtitle: device.modelName == null ? null : Text(device.modelName!),
      onTap: () async {
        debugPrint("[CastPicker] tapped ${device.name} (${device.id})");
        final navigator = Navigator.of(context);
        // Visible feedback even if the native session start is slow — the
        // plugin doesn't always emit a "connecting" state.
        GlobalSnackbar.message((context) => AppLocalizations.of(context)!.castConnectingTo(device.name));
        try {
          await castService.startCasting(device);
          debugPrint("[CastPicker] startCasting succeeded; closing picker");
          // Success: close the picker; the app bar icon shows the cast state.
          navigator.pop();
        } catch (e) {
          debugPrint("[CastPicker] startCasting failed: $e");
          // Keep the sheet open so the user can retry or pick another device.
          if (e is CastBackendException) {
            GlobalSnackbar.message((context) => e.message);
          } else {
            GlobalSnackbar.error(e);
          }
        }
      },
    );
  }
}
