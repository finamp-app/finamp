import 'dart:io';

import 'package:finamp/components/AudioServiceSettingsScreen/buffer_duration_list_tile.dart';
import 'package:finamp/components/AudioServiceSettingsScreen/load_queue_on_startup_selector.dart';
import 'package:finamp/components/AudioServiceSettingsScreen/stop_foreground_selector.dart';
import 'package:finamp/components/AudioServiceSettingsScreen/track_shuffle_item_count_editor.dart';
import 'package:finamp/components/SettingsScreen/finamp_settings_dropdown.dart';
import 'package:finamp/components/SettingsScreen/subtitle_with_more_info_dialog.dart';
import 'package:finamp/components/finamp_app_bar_back_button.dart';
import 'package:finamp/l10n/app_localizations.dart';
import 'package:finamp/models/finamp_models.dart';
import 'package:finamp/services/finamp_settings_helper.dart';
import 'package:finamp/services/music_player_background_task.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

class AudioServiceSettingsScreen extends StatefulWidget {
  const AudioServiceSettingsScreen({super.key});
  static const routeName = "/settings/audioservice";
  @override
  State<AudioServiceSettingsScreen> createState() => _AudioServiceSettingsScreenState();
}

class _AudioServiceSettingsScreenState extends State<AudioServiceSettingsScreen> {
  @override
  Widget build(BuildContext context) {
    return Scaffold(
      appBar: AppBar(
        title: Text(AppLocalizations.of(context)!.audioService),
        leading: FinampAppBarBackButton(),
        actions: [
          FinampSettingsHelper.makeSettingsResetButtonWithDialog(context, () {
            setState(() {
              FinampSettingsHelper.resetAudioServiceSettings();
            });
          }),
        ],
      ),
      body: ListView(
        padding: const EdgeInsets.only(bottom: 200.0),
        children: [
          if (Platform.isAndroid) const StopForegroundSelector(),
          if (Platform.isAndroid) const EnableDuckingOnInterruptionsToggle(),
          if (Platform.isAndroid) const ForceAudioOffloadingOnAndroidToggle(),
          const TrackShuffleItemCountEditor(),
          const AudioFadeInDurationListTile(),
          const AudioFadeOutDurationListTile(),
          if (Platform.isAndroid) const BufferSizeListTile(),
          const BufferDurationListTile(),
          const BufferDisableSizeConstraintsSelector(),
          const LoadQueueOnStartupSelector(),
          const AutoplayRestoredQueueToggle(),
          const AutoReloadQueueToggle(),
          Consumer(
            builder: (context, ref, child) => ref.watch(finampSettingsProvider.autoReloadQueue)
                ? const AutoReloadQueueMaxDroppedTracksPercentageSelector()
                : const SizedBox.shrink(),
          ),
          const ClearQueueOnStopToggle(),
          const MaxQueueSizeListTile(),
          const Divider(),
          const EnableOrderedShuffleToggle(),
          const OrderedShuffleModesDropdownListTile(),
          const ShuffleActionModeDropdownListTile(),
        ],
      ),
    );
  }
}

class BufferDisableSizeConstraintsSelector extends ConsumerWidget {
  const BufferDisableSizeConstraintsSelector({super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    return SwitchListTile.adaptive(
      title: Text(AppLocalizations.of(context)!.bufferDisableSizeConstraintsTitle),
      subtitle: Text(AppLocalizations.of(context)!.bufferDisableSizeConstraintsSubtitle),
      value: ref.watch(finampSettingsProvider.bufferDisableSizeConstraints),
      onChanged: FinampSetters.setBufferDisableSizeConstraints,
    );
  }
}

class BufferSizeListTile extends ConsumerStatefulWidget {
  const BufferSizeListTile({super.key});

  @override
  ConsumerState<BufferSizeListTile> createState() => _BufferSizeListTileState();
}

class _BufferSizeListTileState extends ConsumerState<BufferSizeListTile> {
  final _controller = TextEditingController();

  @override
  void initState() {
    ref.listenManual(finampSettingsProvider.bufferSizeMegabytes, (_, value) {
      var newText = value.toString();
      if (_controller.text != newText) {
        _controller.text = newText;
      }
    }, fireImmediately: true);
    super.initState();
  }

  @override
  Widget build(BuildContext context) {
    return ListTile(
      title: Text(AppLocalizations.of(context)!.bufferSizeTitle),
      subtitle: Text(AppLocalizations.of(context)!.bufferSizeSubtitle),
      trailing: SizedBox(
        width: MediaQuery.textScalerOf(context).scale(50),
        child: TextField(
          controller: _controller,
          textAlign: TextAlign.center,
          keyboardType: TextInputType.number,
          onChanged: (value) {
            var valueInt = int.tryParse(value);

            if (valueInt != null && !valueInt.isNegative) {
              // minimum buffer size is 60, if we go below that, the player will crash
              if (valueInt < 60) {
                _controller.text = "60";
                valueInt = 60;
              }
              FinampSetters.setBufferSizeMegabytes(valueInt);
            }
          },
        ),
      ),
    );
  }
}

class AudioFadeInDurationListTile extends ConsumerStatefulWidget {
  const AudioFadeInDurationListTile({super.key});

  @override
  ConsumerState<AudioFadeInDurationListTile> createState() => _AudioFadeInDurationListTileState();
}

class _AudioFadeInDurationListTileState extends ConsumerState<AudioFadeInDurationListTile> {
  final _controller = TextEditingController();

  @override
  void initState() {
    ref.listenManual(finampSettingsProvider.audioFadeInDuration, (_, value) {
      var newText = value.inMilliseconds.toString();
      if (_controller.text != newText) _controller.text = newText;
    }, fireImmediately: true);
    super.initState();
  }

  @override
  Widget build(BuildContext context) {
    return ListTile(
      title: Text(AppLocalizations.of(context)!.audioFadeInDurationSettingTitle),
      subtitle: Text(AppLocalizations.of(context)!.audioFadeInDurationSettingSubtitle),
      trailing: SizedBox(
        width: MediaQuery.textScalerOf(context).scale(50),
        child: TextField(
          controller: _controller,
          textAlign: TextAlign.center,
          keyboardType: TextInputType.number,
          onChanged: (value) {
            final valueInt = int.tryParse(value);

            if (valueInt != null && !valueInt.isNegative) {
              FinampSetters.setAudioFadeInDuration(Duration(milliseconds: valueInt));
            }
          },
        ),
      ),
    );
  }
}

class AudioFadeOutDurationListTile extends ConsumerStatefulWidget {
  const AudioFadeOutDurationListTile({super.key});

  @override
  ConsumerState<AudioFadeOutDurationListTile> createState() => _AudioFadeOutDurationListTileState();
}

class _AudioFadeOutDurationListTileState extends ConsumerState<AudioFadeOutDurationListTile> {
  final _controller = TextEditingController();

  @override
  void initState() {
    ref.listenManual(finampSettingsProvider.audioFadeOutDuration, (_, value) {
      var newText = value.inMilliseconds.toString();
      if (_controller.text != newText) _controller.text = newText;
    }, fireImmediately: true);
    super.initState();
  }

  @override
  Widget build(BuildContext context) {
    return ListTile(
      title: Text(AppLocalizations.of(context)!.audioFadeOutDurationSettingTitle),
      subtitle: Text(AppLocalizations.of(context)!.audioFadeOutDurationSettingSubtitle),
      trailing: SizedBox(
        width: MediaQuery.textScalerOf(context).scale(50),
        child: TextField(
          controller: _controller,
          textAlign: TextAlign.center,
          keyboardType: TextInputType.number,
          onChanged: (value) {
            final valueInt = int.tryParse(value);

            if (valueInt != null && !valueInt.isNegative) {
              FinampSetters.setAudioFadeOutDuration(Duration(milliseconds: valueInt));
            }
          },
        ),
      ),
    );
  }
}

class AutoReloadQueueToggle extends ConsumerWidget {
  const AutoReloadQueueToggle({super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    return SwitchListTile.adaptive(
      title: Text(AppLocalizations.of(context)!.autoReloadQueueTitle),
      subtitle: Text(AppLocalizations.of(context)!.autoReloadQueueSubtitle),
      value: ref.watch(finampSettingsProvider.autoReloadQueue),
      onChanged: FinampSetters.setAutoReloadQueue,
    );
  }
}

class AutoReloadQueueMaxDroppedTracksPercentageSelector extends ConsumerWidget {
  const AutoReloadQueueMaxDroppedTracksPercentageSelector({super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final maximum = ref.watch(finampSettingsProvider.autoReloadQueueMaxDroppedTracksPercentage).clamp(0, 100).toInt();
    final l10n = AppLocalizations.of(context)!;
    return Column(
      children: [
        ListTile(
          title: Text(l10n.autoReloadQueueMaxDroppedTracksPercentageTitle),
          subtitle: Text(l10n.autoReloadQueueMaxDroppedTracksPercentageSubtitle),
        ),
        Slider(
          min: 0,
          max: 100,
          divisions: 100,
          value: maximum.toDouble(),
          label: l10n.autoReloadQueueMaxDroppedTracksPercentageLabel(maximum),
          onChanged: (value) => FinampSetters.setAutoReloadQueueMaxDroppedTracksPercentage(value.round()),
        ),
        Text(
          l10n.autoReloadQueueMaxDroppedTracksPercentageLabel(maximum),
          style: Theme.of(context).textTheme.titleMedium,
        ),
        SizedBox(height: 12),
      ],
    );
  }
}

class AutoplayRestoredQueueToggle extends ConsumerWidget {
  const AutoplayRestoredQueueToggle({super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    return SwitchListTile.adaptive(
      title: Text(AppLocalizations.of(context)!.autoplayRestoredQueueTitle),
      subtitle: Text(AppLocalizations.of(context)!.autoplayRestoredQueueSubtitle),
      value: ref.watch(finampSettingsProvider.autoplayRestoredQueue),
      onChanged: FinampSetters.setAutoplayRestoredQueue,
    );
  }
}

class ClearQueueOnStopToggle extends ConsumerWidget {
  const ClearQueueOnStopToggle({super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    return SwitchListTile.adaptive(
      title: Text(AppLocalizations.of(context)!.clearQueueOnStopEventTitle),
      subtitle: Text(AppLocalizations.of(context)!.clearQueueOnStopEventSubtitle),
      value: ref.watch(finampSettingsProvider.clearQueueOnStopEvent),
      onChanged: FinampSetters.setClearQueueOnStopEvent,
    );
  }
}

class EnableDuckingOnInterruptionsToggle extends ConsumerWidget {
  const EnableDuckingOnInterruptionsToggle({super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    return SwitchListTile.adaptive(
      title: Text(AppLocalizations.of(context)!.duckOnAudioInterruptionTitle),
      subtitle: Text(AppLocalizations.of(context)!.duckOnAudioInterruptionSubtitle),
      value: ref.watch(finampSettingsProvider.duckOnAudioInterruption),
      onChanged: (newValue) async {
        FinampSetters.setDuckOnAudioInterruption(newValue);
        await MusicPlayerBackgroundTask.configureAudioSession();
      },
    );
  }
}

class ForceAudioOffloadingOnAndroidToggle extends ConsumerWidget {
  const ForceAudioOffloadingOnAndroidToggle({super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    return SwitchListTile.adaptive(
      title: Text(AppLocalizations.of(context)!.forceAudioOffloadingOnAndroidTitle),
      subtitle: Text(AppLocalizations.of(context)!.forceAudioOffloadingOnAndroidSubtitle),
      value: ref.watch(finampSettingsProvider.forceAudioOffloadingOnAndroid),
      onChanged: (newValue) async {
        FinampSetters.setForceAudioOffloadingOnAndroid(newValue);
      },
    );
  }
}

class MaxQueueSizeListTile extends ConsumerStatefulWidget {
  const MaxQueueSizeListTile({super.key});

  @override
  ConsumerState<MaxQueueSizeListTile> createState() => _MaxQueueSizeListTileState();
}

class _MaxQueueSizeListTileState extends ConsumerState<MaxQueueSizeListTile> {
  final _controller = TextEditingController();

  @override
  void initState() {
    ref.listenManual(finampSettingsProvider.playerQueueLimit, (_, value) {
      var newText = (value ?? DefaultSettings.playerQueueLimit).toString();
      if (_controller.text != newText) {
        _controller.text = newText;
      }
    }, fireImmediately: true);
    super.initState();
  }

  @override
  Widget build(BuildContext context) {
    return ListTile(
      title: Text(AppLocalizations.of(context)!.queueSizeLimitTitle),
      subtitle: Text(AppLocalizations.of(context)!.queueSizeLimitSubtitle),
      trailing: SizedBox(
        width: 50 * MediaQuery.textScaleFactorOf(context),
        child: TextField(
          controller: _controller,
          textAlign: TextAlign.center,
          keyboardType: TextInputType.number,
          onChanged: (value) {
            var valueInt = int.tryParse(value);

            if (valueInt != null && valueInt > 0) {
              FinampSetters.setPlayerQueueLimit(valueInt);
            }
          },
        ),
      ),
    );
  }
}

class EnableOrderedShuffleToggle extends ConsumerWidget {
  const EnableOrderedShuffleToggle({super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final l10n = AppLocalizations.of(context)!;
    return SwitchListTile.adaptive(
      title: Text(l10n.enableOrderedShuffleTitle),
      subtitle: SubtitleWithMoreInfoDialog(
        subtitle: l10n.enableOrderedShuffleSubtitle,
        dialogTitle: l10n.enableOrderedShuffleTitle,
        dialogContent: l10n.enableOrderedShuffleDescription(
          l10n.markAsOrdered,
          l10n.playbackOrderLinearButtonLabel,
          l10n.shuffleActionModeNormal,
          l10n.playbackOrderStrictOrderedLabel,
          l10n.playbackOrderLooseOrderedLabel,
        ),
      ),
      value: ref.watch(finampSettingsProvider.enableOrderedShuffle),
      onChanged: FinampSetters.setEnableOrderedShuffle,
    );
  }
}

class OrderedShuffleModesDropdownListTile extends ConsumerWidget {
  const OrderedShuffleModesDropdownListTile({super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final l10n = AppLocalizations.of(context)!;
    return _OrderedShuffleDropdownListTile<OrderedShuffleModes>(
      title: l10n.orderedShuffleModesTitle,
      subtitle: l10n.orderedShuffleModesSubtitle,
      description: l10n.orderedShuffleModesDescription,
      options: OrderedShuffleModes.values,
      getLabel: (modes) => modes.toLocalisedString(l10n),
      selected: ref.watch(finampSettingsProvider.orderedShuffleModes),
      onSelected: FinampSetters.setOrderedShuffleModes,
    );
  }
}

class ShuffleActionModeDropdownListTile extends ConsumerWidget {
  const ShuffleActionModeDropdownListTile({super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final l10n = AppLocalizations.of(context)!;
    final availableModes = ref.watch(finampSettingsProvider.orderedShuffleModes);
    final selected = ref.watch(finampSettingsProvider.shuffleActionMode);

    bool isAvailable(ShuffleActionMode mode) {
      final order = mode.playbackOrder;
      return order == null || availableModes.includes(order);
    }

    return _OrderedShuffleDropdownListTile<ShuffleActionMode>(
      title: l10n.shuffleActionModeTitle,
      subtitle: l10n.shuffleActionModeSubtitle,
      description: l10n.shuffleActionModeDescription(
        l10n.shuffleActionModeLastUsed,
        l10n.shuffleActionModeNormal,
        l10n.playbackOrderStrictOrderedLabel,
        l10n.playbackOrderLooseOrderedLabel,
      ),
      options: ShuffleActionMode.values.where(isAvailable),
      getLabel: (mode) => mode.toLocalisedString(l10n),
      // Show the mode that is actually used if the selected one is unavailable.
      selected: isAvailable(selected) ? selected : ShuffleActionMode.normal,
      onSelected: FinampSetters.setShuffleActionMode,
    );
  }
}

/// A dropdown setting which is grayed out while ordered shuffle is disabled.
class _OrderedShuffleDropdownListTile<T extends Object> extends ConsumerWidget {
  const _OrderedShuffleDropdownListTile({
    required this.title,
    required this.subtitle,
    required this.description,
    required this.options,
    required this.getLabel,
    required this.selected,
    required this.onSelected,
  });

  final String title;
  final String subtitle;

  /// Shown in the "more info" dialog.
  final String description;
  final Iterable<T> options;
  final String Function(T) getLabel;
  final T selected;
  final void Function(T) onSelected;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final enabled = ref.watch(finampSettingsProvider.enableOrderedShuffle);
    return ListTile(
      enabled: enabled,
      title: Text(title),
      subtitle: Column(
        spacing: 4.0,
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          SubtitleWithMoreInfoDialog(
            enabled: enabled,
            subtitle: subtitle,
            dialogTitle: title,
            dialogContent: description,
          ),
          FinampSettingsDropdown<T>(
            enabled: enabled,
            dropdownItems: [for (final option in options) DropdownMenuEntry<T>(value: option, label: getLabel(option))],
            selectedValue: selected,
            onSelected: onSelected.ifNonNull,
          ),
        ],
      ),
    );
  }
}
