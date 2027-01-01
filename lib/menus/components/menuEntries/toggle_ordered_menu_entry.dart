import 'dart:async';

import 'package:finamp/l10n/app_localizations.dart';
import 'package:finamp/menus/components/menuEntries/menu_entry.dart';
import 'package:finamp/models/jellyfin_models.dart';
import 'package:finamp/services/finamp_settings_helper.dart';
import 'package:finamp/services/ordered_containers.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_tabler_icons/flutter_tabler_icons.dart';

/// Marks or unmarks an album, playlist or collection to keep its track order in the ordered
/// shuffle modes.
class ToggleOrderedMenuEntry extends ConsumerWidget implements HideableMenuEntry {
  final BaseItemDto baseItem;

  const ToggleOrderedMenuEntry({super.key, required this.baseItem});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    if (!ref.watch(finampSettingsProvider.enableOrderedShuffle)) return const SizedBox.shrink();
    final ordered = ref.watch(isContainerOrderedProvider(baseItem.id));

    return MenuEntry(
      icon: ordered ? TablerIcons.list_check : TablerIcons.list_numbers,
      title: ordered ? AppLocalizations.of(context)!.unmarkAsOrdered : AppLocalizations.of(context)!.markAsOrdered,
      onTap: () {
        unawaited(OrderedContainers.setOrdered(baseItem, !ordered));
        Navigator.pop(context);
      },
    );
  }

  @override
  bool get isVisible => FinampSettingsHelper.finampSettings.enableOrderedShuffle;
}
