import 'dart:math' as math;
import 'package:finamp/components/PlayerScreen/queue_source_helper.dart';
import 'package:finamp/components/global_snackbar.dart';
import 'package:finamp/l10n/app_localizations.dart';
import 'package:finamp/menus/playlist_actions_menu.dart';
import 'package:finamp/models/finamp_models.dart';
import 'package:finamp/models/jellyfin_models.dart';
import 'package:finamp/services/favorite_provider.dart';
import 'package:finamp/services/feedback_helper.dart';
import 'package:finamp/services/finamp_settings_helper.dart';
import 'package:flutter/material.dart';
import 'package:flutter/semantics.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_tabler_icons/flutter_tabler_icons.dart';

class AddToPlaylistButton extends ConsumerWidget {
  const AddToPlaylistButton({super.key, required this.item, this.queueItem, this.color, this.size, this.visualDensity});

  final BaseItemDto? item;
  final FinampQueueItem? queueItem;
  final Color? color;
  final double? size;
  final VisualDensity? visualDensity;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    if (item == null) {
      return const SizedBox.shrink();
    }

    bool isFav = ref.watch(isFavoriteProvider(item));

    IconData favoriteOrPlaylistIcon = ref.watch(finampSettingsProvider.preferAddingToFavoritesOverPlaylists)
        ? Icons.favorite_outline
        : TablerIcons.playlist_add;

    void toggleFavourite() {
      FeedbackHelper.feedback(FeedbackType.selection);
      ref.read(isFavoriteProvider(item).notifier).updateFavorite(!isFav);
    }

    Future<void> openPlaylistActionsMenu() async {
      if (FinampSettingsHelper.finampSettings.isOffline) {
        return GlobalSnackbar.message((context) => AppLocalizations.of(context)!.notAvailableInOfflineMode);
      }

      bool inPlaylist = queueItemInPlaylist(queueItem);
      await showPlaylistActionsMenu(
        context: context,
        items: [item!],
        parentPlaylist: inPlaylist ? queueItem!.source.item : null,
      );
    }

    return Semantics.fromProperties(
      properties: SemanticsProperties(
        label: AppLocalizations.of(context)!.addToPlaylistTooltip,
        hint: AppLocalizations.of(context)!.playlistActionsMenuButtonTooltip,
        button: true,
      ),
      excludeSemantics: true,
      container: true,
      child: GestureDetector(
        onSecondaryTap: () async {
          if (FinampSettingsHelper.finampSettings.preferAddingToFavoritesOverPlaylists) {
            await openPlaylistActionsMenu();
          } else {
            toggleFavourite();
          }
        },
        child: IconButton(
          tooltip: AppLocalizations.of(context)!.addToPlaylistTooltip,
          icon: _PlaylistFavoriteIcon(
            itemId: item!.id,
            isFavorite: isFav,
            size: size ?? 24.0,
            icon: favoriteOrPlaylistIcon,
          ),
          color: color ?? IconTheme.of(context).color,
          disabledColor: (color ?? IconTheme.of(context).color)!.withValues(alpha: 0.3),
          visualDensity: visualDensity ?? VisualDensity.compact,
          onPressed: () async {
            if (FinampSettingsHelper.finampSettings.preferAddingToFavoritesOverPlaylists) {
              toggleFavourite();
            } else {
              await openPlaylistActionsMenu();
            }
          },
          onLongPress: () async {
            if (FinampSettingsHelper.finampSettings.preferAddingToFavoritesOverPlaylists) {
              await openPlaylistActionsMenu();
            } else {
              toggleFavourite();
            }
          },
        ),
      ),
    );
  }
}

/// Shows the "playlist add" icon while the item is not a favorite, and a heart once it is.
/// When the item becomes a favorite, the playlist icon morphs into a heart, which then
/// scales 0.8 → 1.4 → 1.0 along a logarithmic curve.
class _PlaylistFavoriteIcon extends StatefulWidget {
  const _PlaylistFavoriteIcon({required this.itemId, required this.isFavorite, required this.size, required this.icon});

  final BaseItemId itemId;
  final bool isFavorite;
  final double size;
  final IconData icon;

  @override
  State<_PlaylistFavoriteIcon> createState() => _PlaylistFavoriteIconState();
}

class _PlaylistFavoriteIconState extends State<_PlaylistFavoriteIcon> with SingleTickerProviderStateMixin {
  /// Fraction of the animation spent morphing the playlist icon into the heart.
  static const _morphEnd = 0.25;

  /// Fraction of the animation at which the heart reaches its peak scale.
  static const _peakEnd = 0.65;

  static const _morphCurve = Interval(0.0, _morphEnd, curve: Curves.easeInOut);

  static final _scaleTween = TweenSequence<double>([
    TweenSequenceItem(
      tween: Tween(begin: 1.0, end: 0.8).chain(CurveTween(curve: Curves.easeIn)),
      weight: _morphEnd,
    ),
    TweenSequenceItem(
      tween: Tween(begin: 0.8, end: 1.4).chain(CurveTween(curve: const _LogarithmicCurve())),
      weight: _peakEnd - _morphEnd,
    ),
    TweenSequenceItem(
      tween: Tween(begin: 1.4, end: 1.0).chain(CurveTween(curve: const _LogarithmicCurve())),
      weight: 1.0 - _peakEnd,
    ),
  ]);

  /// 0.0 shows the playlist icon, 1.0 shows the heart at rest.
  late final AnimationController _controller = AnimationController(
    vsync: this,
    duration: const Duration(milliseconds: 700),
    value: widget.isFavorite ? 1.0 : 0.0,
  );

  @override
  void didUpdateWidget(covariant _PlaylistFavoriteIcon oldWidget) {
    super.didUpdateWidget(oldWidget);
    final becameFavorite = widget.isFavorite && !oldWidget.isFavorite;
    // List tiles get reused for different items, so only animate changes to the same item.
    if (becameFavorite && widget.itemId == oldWidget.itemId && !MediaQuery.disableAnimationsOf(context)) {
      _controller.forward(from: 0.0);
    } else if (widget.isFavorite != oldWidget.isFavorite || widget.itemId != oldWidget.itemId) {
      _controller.value = widget.isFavorite ? 1.0 : 0.0;
    }
  }

  @override
  void dispose() {
    _controller.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    return AnimatedBuilder(
      animation: _controller,
      builder: (context, _) {
        final morph = _morphCurve.transform(_controller.value);
        return Transform.scale(
          scale: _scaleTween.transform(_controller.value),
          child: Stack(
            alignment: Alignment.center,
            children: [
              if (morph < 1.0)
                Opacity(
                  opacity: 1.0 - morph,
                  child: Icon(widget.icon, size: widget.size),
                ),
              if (morph > 0.0)
                Opacity(
                  opacity: morph,
                  child: Icon(Icons.favorite, size: widget.size),
                ),
            ],
          ),
        );
      },
    );
  }
}

/// Maps `t` to `log(1 + (base - 1) * t) / log(base)`: fast at the start, easing out
/// towards the end. A higher [base] makes the start steeper.
class _LogarithmicCurve extends Curve {
  const _LogarithmicCurve([this.base = 10.0]) : assert(base > 1.0);

  final double base;

  @override
  double transformInternal(double t) => math.log(1 + (base - 1) * t) / math.log(base);
}
