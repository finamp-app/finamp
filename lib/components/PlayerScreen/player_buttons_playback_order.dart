import 'package:finamp/components/Shortcuts/global_shortcut_manager.dart';
import 'package:finamp/components/Shortcuts/music_control_shortcuts.dart';
import 'package:finamp/l10n/app_localizations.dart';
import 'package:finamp/services/feedback_helper.dart';
import 'package:finamp/services/finamp_settings_helper.dart';
import 'package:finamp/services/music_player_background_task.dart';
import 'package:finamp/services/queue_service.dart';
import 'package:finamp/utils/locale_helper.dart';
import 'package:finamp/utils/platform_helper.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:get_it/get_it.dart';

class PlayerButtonsPlaybackOrder extends ConsumerWidget {
  final audioHandler = GetIt.instance<MusicPlayerBackgroundTask>();
  final _queueService = GetIt.instance<QueueService>();

  PlayerButtonsPlaybackOrder({super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final orderedShuffleEnabled = ref.watch(finampSettingsProvider.enableOrderedShuffle);
    return StreamBuilder(
      stream: _queueService.getPlaybackOrderStream(),
      initialData: _queueService.playbackOrder,
      builder: (BuildContext context, snapshot) {
        final shortcutHint = GlobalShortcuts.getDisplay(TogglePlaybackOrderIntent);
        final playbackOrderHint = _queueService.playbackOrder.getButtonTooltip(
          AppLocalizations.of(context)!,
          orderedShuffleEnabled: orderedShuffleEnabled,
        );
        return IconButton(
          tooltip: getStringComponentsInLocaleOrder(context, [
            playbackOrderHint,
            if (isDesktop) "($shortcutHint)",
          ], separator: "\n"),
          onPressed: () async {
            FeedbackHelper.feedback(FeedbackType.light);
            await _queueService.togglePlaybackOrder();
          },
          icon: Icon(snapshot.data!.icon),
        );
      },
    );
  }
}
