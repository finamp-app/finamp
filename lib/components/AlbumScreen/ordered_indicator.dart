import 'package:finamp/extensions/localizations.dart';
import 'package:finamp/models/jellyfin_models.dart';
import 'package:finamp/services/finamp_settings_helper.dart';
import 'package:finamp/services/ordered_containers.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_tabler_icons/flutter_tabler_icons.dart';

/// Shows that an album, playlist or collection is marked as ordered.  Empty for unmarked items,
/// or if ordered shuffle is disabled.
class OrderedIndicator extends ConsumerWidget {
  const OrderedIndicator({super.key, required this.item, this.size});

  final BaseItemDto item;
  final double? size;

  bool isVisible(WidgetRef ref) =>
      ref.watch(finampSettingsProvider.enableOrderedShuffle) && ref.watch(isContainerOrderedProvider(item.id));

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    if (!isVisible(ref)) return const SizedBox.shrink();
    return Icon(TablerIcons.list_numbers, size: size, semanticLabel: context.l10n.orderedIndicatorLabel);
  }
}
