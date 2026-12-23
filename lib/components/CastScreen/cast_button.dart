import 'package:finamp/components/CastScreen/cast_device_picker.dart';
import 'package:finamp/l10n/app_localizations.dart';
import 'package:finamp/services/cast/cast_service.dart';
import 'package:finamp/services/finamp_settings_helper.dart';
import 'package:flutter/material.dart';
import 'package:flutter_tabler_icons/flutter_tabler_icons.dart';
import 'package:get_it/get_it.dart';

/// Cast entry point for the player app bars, the now-playing bar, and the
/// playlist screen.
///
/// Hidden on desktop (the Cast plugin declares only android/ios) and in
/// offline mode (the receiver must be able to reach the Jellyfin server).
/// While casting, the icon takes the accent color and the tooltip names the
/// device — this Tabler version has no "cast_connected" glyph, so color
/// carries the state instead of a second icon.
class CastButton extends StatelessWidget {
  const CastButton({super.key, this.iconSize, this.visualDensity, this.color});

  /// Optional icon size (the now-playing bar uses compact buttons).
  final double? iconSize;

  /// Optional density override for compact surfaces.
  final VisualDensity? visualDensity;

  /// Base icon color for surfaces that theme their buttons (e.g. the
  /// now-playing bar). The accent color while casting wins over it.
  final Color? color;

  static bool get isVisible {
    if (!CastService.isSupported) return false;
    if (!GetIt.instance.isRegistered<CastService>()) return false;
    return !FinampSettingsHelper.finampSettings.isOffline;
  }

  @override
  Widget build(BuildContext context) {
    final castService = GetIt.instance<CastService>();
    return ValueListenableBuilder<bool>(
      valueListenable: castService.castModeActive,
      builder: (context, casting, _) {
        final connectedDevice = castService.connectedDevice.value;
        return IconButton(
          tooltip: casting && connectedDevice != null
              ? AppLocalizations.of(context)!.castingTo(connectedDevice.name)
              : AppLocalizations.of(context)!.cast,
          color: casting ? Theme.of(context).colorScheme.primary : color,
          iconSize: iconSize,
          visualDensity: visualDensity,
          icon: const Icon(TablerIcons.cast),
          onPressed: () => showCastDevicePicker(context),
        );
      },
    );
  }
}
