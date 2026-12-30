import 'dart:async';
import 'dart:math' as math;

import 'package:finamp/l10n/app_localizations.dart';
import 'package:finamp/models/jellyfin_models.dart';
import 'package:finamp/services/upcoming_releases_service.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_sticky_header/flutter_sticky_header.dart';
import 'package:intl/intl.dart';

/// Shows announced, not yet released albums/singles/audio dramas of an artist
/// with a live countdown. Tapping an entry shows its cover full screen.
/// Renders nothing if the artist has no MusicBrainz ID, nothing is announced,
/// or the data can't be loaded.
class UpcomingReleasesSection extends ConsumerStatefulWidget {
  const UpcomingReleasesSection({super.key, required this.artist});

  final BaseItemDto artist;

  @override
  ConsumerState<UpcomingReleasesSection> createState() => _UpcomingReleasesSectionState();
}

class _UpcomingReleasesSectionState extends ConsumerState<UpcomingReleasesSection> {
  bool _showItems = true;

  /// One clock for all countdowns of this section, ticking once per second.
  final ValueNotifier<DateTime> _clock = ValueNotifier(DateTime.now());
  Timer? _timer;

  @override
  void initState() {
    super.initState();
    _timer = Timer.periodic(const Duration(seconds: 1), (_) => _clock.value = DateTime.now());
  }

  @override
  void dispose() {
    _timer?.cancel();
    _clock.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final artistMbid = musicBrainzArtistId(widget.artist);
    if (artistMbid == null) return const SliverToBoxAdapter(child: SizedBox.shrink());

    final releases = ref.watch(upcomingReleasesForArtistProvider(artistMbid)).valueOrNull ?? const [];
    if (releases.isEmpty) return const SliverToBoxAdapter(child: SizedBox.shrink());

    final loc = AppLocalizations.of(context)!;

    return SliverStickyHeader(
      header: Container(
        padding: const EdgeInsets.fromLTRB(6, 0, 6, 0),
        color: Theme.of(context).colorScheme.surface,
        child: GestureDetector(
          onTap: () => setState(() => _showItems = !_showItems),
          child: Padding(
            padding: const EdgeInsets.symmetric(horizontal: 2, vertical: 12),
            child: Row(
              children: [
                Transform.rotate(
                  angle: _showItems ? 0 : -math.pi / 2,
                  child: const Icon(Icons.arrow_drop_down, size: 24),
                ),
                const SizedBox(width: 4),
                Expanded(
                  child: Text(loc.upcomingReleases, style: const TextStyle(fontSize: 18, fontWeight: FontWeight.w500)),
                ),
              ],
            ),
          ),
        ),
      ),
      sliver: _showItems
          ? SliverPadding(
              padding: const EdgeInsets.only(bottom: 14),
              sliver: SliverList.builder(
                itemCount: releases.length,
                itemBuilder: (BuildContext context, int index) =>
                    _UpcomingReleaseTile(release: releases[index], clock: _clock),
              ),
            )
          : const SliverToBoxAdapter(child: SizedBox.shrink()),
    );
  }
}

class _UpcomingReleaseTile extends StatelessWidget {
  const _UpcomingReleaseTile({required this.release, required this.clock});

  final UpcomingRelease release;
  final ValueListenable<DateTime> clock;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final date = DateFormat.yMMMd(Localizations.localeOf(context).toString()).format(release.releaseDate);
    final subtitle = [if (release.displayType != null) release.displayType!, date].join(" · ");
    final coverUrl = release.coverUrl();

    return InkWell(
      onTap: coverUrl == null ? null : () => _showCover(context, release),
      child: Padding(
        padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 8),
        child: Row(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Hero(
              tag: "upcoming-cover-${release.releaseGroupMbid}",
              child: ClipRRect(
                borderRadius: BorderRadius.circular(8),
                child: SizedBox.square(dimension: 76, child: _CoverImage(url: coverUrl)),
              ),
            ),
            const SizedBox(width: 14),
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(release.title, maxLines: 2, overflow: TextOverflow.ellipsis, style: theme.textTheme.titleMedium),
                  const SizedBox(height: 2),
                  Text(
                    subtitle,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: theme.textTheme.bodySmall?.copyWith(color: theme.colorScheme.onSurfaceVariant),
                  ),
                  const SizedBox(height: 8),
                  ValueListenableBuilder<DateTime>(
                    valueListenable: clock,
                    builder: (BuildContext context, DateTime now, _) =>
                        _Countdown(remaining: release.releaseMoment.difference(now)),
                  ),
                ],
              ),
            ),
          ],
        ),
      ),
    );
  }
}

/// "8 Days | 11 Hrs | 59 Min | 57 Sec", or a "Today" badge once the release day has come.
class _Countdown extends StatelessWidget {
  const _Countdown({required this.remaining});

  final Duration remaining;

  @override
  Widget build(BuildContext context) {
    final loc = AppLocalizations.of(context)!;
    final theme = Theme.of(context);
    final soon = remaining.inDays < 7;
    final background = soon ? theme.colorScheme.primaryContainer : theme.colorScheme.surfaceContainerHighest;
    final foreground = soon ? theme.colorScheme.onPrimaryContainer : theme.colorScheme.onSurfaceVariant;

    if (remaining <= Duration.zero) {
      return Container(
        padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 6),
        decoration: BoxDecoration(color: background, borderRadius: BorderRadius.circular(10)),
        child: Text(
          loc.upcomingReleaseCountdown(0),
          style: theme.textTheme.titleSmall?.copyWith(color: foreground, fontWeight: FontWeight.w700),
        ),
      );
    }

    final days = remaining.inDays;
    final segments = [
      (days, loc.upcomingCountdownDays(days)),
      (remaining.inHours % 24, loc.upcomingCountdownHours),
      (remaining.inMinutes % 60, loc.upcomingCountdownMinutes),
      (remaining.inSeconds % 60, loc.upcomingCountdownSeconds),
    ];

    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 4, vertical: 6),
      decoration: BoxDecoration(color: background, borderRadius: BorderRadius.circular(10)),
      child: IntrinsicHeight(
        child: Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            for (final (index, (value, label)) in segments.indexed) ...[
              if (index > 0) VerticalDivider(width: 1, thickness: 1, color: foreground.withValues(alpha: 0.25)),
              SizedBox(
                width: 52,
                child: Column(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    Text(
                      index == 0 ? "$value" : value.toString().padLeft(2, "0"),
                      style: theme.textTheme.titleLarge?.copyWith(
                        color: foreground,
                        fontWeight: FontWeight.w700,
                        height: 1.1,
                        fontFeatures: const [FontFeature.tabularFigures()],
                      ),
                    ),
                    Text(
                      label,
                      maxLines: 1,
                      overflow: TextOverflow.fade,
                      softWrap: false,
                      style: theme.textTheme.labelSmall?.copyWith(color: foreground),
                    ),
                  ],
                ),
              ),
            ],
          ],
        ),
      ),
    );
  }
}

/// Full-screen cover, zoomable with two fingers; a tap anywhere closes it.
void _showCover(BuildContext context, UpcomingRelease release) {
  Navigator.of(context).push(
    PageRouteBuilder<void>(
      opaque: false,
      barrierDismissible: true,
      barrierColor: Colors.black.withValues(alpha: 0.9),
      pageBuilder: (BuildContext context, _, _) => GestureDetector(
        onTap: () => Navigator.of(context).pop(),
        child: SafeArea(
          child: Padding(
            padding: const EdgeInsets.all(24),
            child: Column(
              mainAxisAlignment: MainAxisAlignment.center,
              children: [
                Flexible(
                  child: InteractiveViewer(
                    maxScale: 4,
                    child: Hero(
                      tag: "upcoming-cover-${release.releaseGroupMbid}",
                      child: ClipRRect(
                        borderRadius: BorderRadius.circular(12),
                        child: _CoverImage(
                          url: release.coverUrl(size: 1200),
                          // Show the already loaded small cover while the big one loads.
                          loadingFallbackUrl: release.coverUrl(),
                          fit: BoxFit.contain,
                        ),
                      ),
                    ),
                  ),
                ),
                const SizedBox(height: 16),
                Text(
                  release.title,
                  textAlign: TextAlign.center,
                  style: Theme.of(context).textTheme.titleMedium?.copyWith(color: Colors.white),
                ),
              ],
            ),
          ),
        ),
      ),
      transitionsBuilder: (BuildContext context, Animation<double> animation, _, Widget child) =>
          FadeTransition(opacity: animation, child: child),
    ),
  );
}

class _CoverImage extends StatelessWidget {
  const _CoverImage({required this.url, this.loadingFallbackUrl, this.fit = BoxFit.cover});

  final Uri? url;
  final Uri? loadingFallbackUrl;
  final BoxFit fit;

  @override
  Widget build(BuildContext context) {
    final placeholder = ColoredBox(
      color: Theme.of(context).colorScheme.surfaceContainerHighest,
      child: Center(child: Icon(Icons.album, color: Theme.of(context).colorScheme.onSurfaceVariant)),
    );
    final whileLoading = loadingFallbackUrl == null ? placeholder : _CoverImage(url: loadingFallbackUrl, fit: fit);
    if (url == null) return placeholder;
    return Image.network(
      url.toString(),
      fit: fit,
      errorBuilder: (BuildContext context, Object error, StackTrace? stackTrace) => whileLoading,
      loadingBuilder: (BuildContext context, Widget child, ImageChunkEvent? progress) =>
          progress == null ? child : whileLoading,
    );
  }
}
