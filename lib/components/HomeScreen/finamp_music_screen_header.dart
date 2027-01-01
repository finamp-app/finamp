import 'dart:async';
import 'dart:io';

import 'package:finamp/components/CastScreen/cast_button.dart';
import 'package:finamp/components/MusicScreen/item_wrapper.dart';
import 'package:finamp/components/finamp_app_bar_back_button.dart';
import 'package:finamp/components/finamp_icon.dart';
import 'package:finamp/extensions/color_extensions.dart';
import 'package:finamp/l10n/app_localizations.dart';
import 'package:finamp/menus/components/icon_button_with_semantics.dart';
import 'package:finamp/models/finamp_models.dart';
import 'package:finamp/models/music_models.dart';
import 'package:finamp/screens/downloads_screen.dart';
import 'package:finamp/screens/quick_settings_screen.dart';
import 'package:finamp/screens/settings_screen.dart';
import 'package:finamp/screens/tabs_settings_screen.dart';
import 'package:finamp/services/downloads_service.dart';
import 'package:finamp/services/feedback_helper.dart';
import 'package:finamp/services/finamp_settings_helper.dart';
import 'package:finamp/services/finamp_user_helper.dart';
import 'package:finamp/services/item_by_id_provider.dart';
import 'package:finamp/services/jellyfin_api_helper.dart';
import 'package:finamp/services/music_providers.dart';
import 'package:finamp/utils/platform_helper.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_tabler_icons/flutter_tabler_icons.dart';
import 'package:get_it/get_it.dart';
import 'package:package_info_plus/package_info_plus.dart';

import '../../extensions/localizations.dart';
import '../../menus/home_section_menu.dart';
import '../../screens/album_screen.dart';
import '../../screens/artist_screen.dart';
import '../../screens/genre_screen.dart';

class FinampMusicScreenHeader extends ConsumerWidget implements PreferredSizeWidget {
  final List<ContentType> sortedTabs;
  final TabController? tabController;
  final VoidCallback? onSearch;
  final VoidCallback? onStopSearch;
  final TextEditingController textEditingController;
  final bool isSearching;
  final void Function(String)? onUpdateSearchQuery;
  final void Function() refreshTab;
  final HomeScreenSectionConfiguration? singleTabConfig;

  FinampMusicScreenHeader({
    super.key,
    required this.sortedTabs,
    required this.tabController,
    required this.textEditingController,
    required this.isSearching,
    required this.refreshTab,
    this.onSearch,
    this.onStopSearch,
    this.onUpdateSearchQuery,
    this.singleTabConfig,
  });

  final finampUserHelper = GetIt.instance<FinampUserHelper>();
  final jellyfinApiHelper = GetIt.instance<JellyfinApiHelper>();

  double get _upperToolbarHeight => kToolbarHeight - 12;

  bool get backButtonInsteadOfTabs => singleTabConfig != null;

  @override
  Size get preferredSize => Size.fromHeight(
    _upperToolbarHeight +
        ((Platform.isLinux || Platform.isWindows || Platform.isMacOS) ? 12.0 : 0) +
        (backButtonInsteadOfTabs ? 0 : 42) +
        // We cannot make this reactive ourselves because it is the surrounding scaffold that needs to rebuild, not
        // the appbar.  So the music screen must watch this setting itself to keep the sizing correct.
        (FinampSettingsHelper.finampSettings.showQuickActionsBanner ? (isDesktop ? 44.0 : 50.0) : 0),
  ); // Standard height

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    Timer? debounce;

    final activeTabBackgroundColor = ColorScheme.of(context).primaryContainer;
    final inactiveTabBackgroundColor = ColorScheme.of(context).surface;
    Color activeTabTextColor = AtContrast.getContrastiveTintedTextColor(onBackground: activeTabBackgroundColor);
    Color inactiveTabTextColor = AtContrast.getContrastiveTintedTextColor(onBackground: inactiveTabBackgroundColor);

    final statusIcon = ref.watch(finampSettingsProvider.isOffline)
        ? TablerIcons.cloud_off
        : ref.watch(FinampUserHelper.finampCurrentUserProvider)?.isLocal ?? false
        ? TablerIcons.wifi
        : null; // hide icon by default (remote connection)

    void openMenu() async {
      final config = singleTabConfig;
      if (config != null) {
        FinampDisplayable playable = await GetIt.instance<ProviderContainer>().read(
          resolveSectionProvider(config).future,
        );
        if (!context.mounted) return;
        switch (playable) {
          case FinampPlayableDto itemPlayable:
            openItemMenu(context: context, item: itemPlayable.item);
          case _:
            await showModalHomeSectionMenu(context: context, section: config);
        }
      } else {
        FeedbackHelper.feedback(FeedbackType.light);
        Scaffold.of(context).openDrawer();
        //await showFinampMainMenu(context: context);
      }
    }

    return Column(
      spacing: 5.0,
      children: [
        SafeArea(
          child: Padding(
            padding: EdgeInsets.only(
              left: 14.0,
              right: 6.0,
              top: (Platform.isLinux || Platform.isWindows || Platform.isMacOS) ? 9.0 : 0.0,
            ),
            child: Row(
              crossAxisAlignment: CrossAxisAlignment.center,
              mainAxisAlignment: MainAxisAlignment.spaceBetween,
              mainAxisSize: MainAxisSize.max,
              children: [
                if (backButtonInsteadOfTabs)
                  SizedBox(width: _upperToolbarHeight + 6, height: _upperToolbarHeight, child: FinampAppBarBackButton())
                else
                  Material(
                    elevation: 3.0,
                    surfaceTintColor: Colors.transparent,
                    shadowColor: Theme.brightnessOf(context) == Brightness.dark
                        ? Colors.transparent
                        : Theme.of(context).colorScheme.shadow.withValues(alpha: 0.4),
                    color: Theme.brightnessOf(context) == Brightness.dark
                        ? Color.alphaBlend(
                            // only use primary accent if Finamp icon is guaranteed to look nice on it
                            // otherwise use a static dark blue background
                            ref.watch(finampSettingsProvider.useMonochromeIcon) ||
                                    (!ref.watch(finampSettingsProvider.useSystemAccentColor) &&
                                        ref.watch(finampSettingsProvider.accentColor) == null)
                                ? ColorScheme.of(context).primary.withValues(alpha: 0.1)
                                : Color(0xff000e2e),
                            ColorScheme.of(context).surface,
                          )
                        : Colors.white,
                    shape: RoundedRectangleBorder(
                      borderRadius: BorderRadiusGeometry.circular(12.0),
                      side: Theme.brightnessOf(context) == Brightness.dark
                          ? BorderSide(color: ColorScheme.of(context).outline.withValues(alpha: 0.3), width: 0.5)
                          : BorderSide.none,
                    ),
                    child: Padding(
                      padding: const EdgeInsets.only(left: 5.0, right: 3.0, top: 5.0, bottom: 3.0),
                      child: Semantics(
                        label: context.l10n.globalMenu,
                        button: true,
                        enabled: true,
                        onTap: openMenu,
                        excludeSemantics: true,
                        container: true,
                        child: GestureDetector(
                          onTap: openMenu,
                          onSecondaryTap: ref.watch(isDownloadingOrSyncingPollingProvider)
                              ? () {
                                  if (ref.read(isDownloadingOrSyncingPollingProvider)) {
                                    Navigator.of(context).pushNamed(DownloadsScreen.routeName);
                                  }
                                }
                              : null,
                          onLongPress: ref.watch(isDownloadingOrSyncingPollingProvider)
                              ? () {
                                  if (ref.read(isDownloadingOrSyncingPollingProvider)) {
                                    Navigator.of(context).pushNamed(DownloadsScreen.routeName);
                                  }
                                }
                              : null,
                          child: Stack(
                            clipBehavior: Clip.none,
                            children: [
                              FinampIcon(
                                35,
                                35,
                                overrideColor: ref.watch(finampSettingsProvider.isOffline)
                                    ? TextTheme.of(context).bodyMedium?.color?.withValues(alpha: 0.6)
                                    : null,
                              ),
                              Positioned(bottom: -4, right: -2, child: Icon(statusIcon, size: 16)),
                              if (ref.watch(isDownloadingOrSyncingPollingProvider))
                                Positioned(
                                  bottom: statusIcon != null ? -6 : 1,
                                  right: statusIcon != null ? -4 : 3,
                                  child: SizedBox.square(
                                    dimension: statusIcon != null ? 20.0 : 10.0,
                                    child: CircularProgressIndicator(
                                      strokeWidth: 1,
                                      valueColor: AlwaysStoppedAnimation<Color>(
                                        Theme.of(context).colorScheme.onSurface,
                                      ),
                                    ),
                                  ),
                                ),
                            ],
                          ),
                        ),
                      ),
                    ),
                  ),
                const SizedBox(width: 9.0),
                if (isSearching) ...[
                  Expanded(
                    child: TextField(
                      controller: textEditingController,
                      autocorrect: false, // avoid autocorrect
                      enableSuggestions: true, // keep suggestions which can be manually selected
                      autofocus: true,
                      keyboardType: TextInputType.text,
                      textInputAction: TextInputAction.search,
                      onChanged: (value) {
                        if (debounce?.isActive ?? false) debounce!.cancel();
                        debounce = Timer(const Duration(milliseconds: 400), () {
                          onUpdateSearchQuery?.call(value);
                        });
                      },
                      onSubmitted: (value) => onUpdateSearchQuery?.call(value),
                      decoration: InputDecoration(
                        border: InputBorder.none,
                        hintText: MaterialLocalizations.of(context).searchFieldLabel,
                        contentPadding: EdgeInsets.only(left: 4.0, top: 8.0, bottom: 8.0),
                        isDense: true,
                      ),
                    ),
                  ),
                  IconButtonWithSemantics(
                    icon: TablerIcons.x,
                    label: AppLocalizations.of(context)!.clear,
                    onPressed: () {
                      onStopSearch?.call();
                    },
                    visualDensity: VisualDensity(horizontal: 0, vertical: -4),
                  ),
                ] else ...[
                  Expanded(
                    child: GestureDetector(
                      onTap: openMenu,
                      child: FutureBuilder(
                        future: PackageInfo.fromPlatform(),
                        builder: (context, asyncSnapshot) {
                          final appName = asyncSnapshot.data?.appName ?? AppLocalizations.of(context)!.finamp;
                          return Text(
                            singleTabConfig?.getTitle(context.l10n) ??
                                finampUserHelper.currentUser?.currentView?.name ??
                                appName,
                            style: TextStyle(fontSize: 20),
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                          );
                        },
                      ),
                    ),
                  ),
                  // Cast entry point for the main page (top right, next to
                  // search). Single-tab screens keep their own, narrower cast
                  // rules (e.g. the album screen only offers it for
                  // playlists). Hidden on desktop and offline (isVisible).
                  // Compact density: the header's preferredSize math assumes
                  // the 43px custom icon button; a stock IconButton's 48dp
                  // minimum would overflow the row by 5px.
                  if (singleTabConfig == null && CastButton.isVisible)
                    const CastButton(iconSize: 28.0, visualDensity: VisualDensity.compact),
                  if (!Platform.isIOS && !Platform.isAndroid)
                    IconButtonWithSemantics(
                      label: context.l10n.refresh,
                      icon: TablerIcons.refresh,
                      iconSize: 28.0,
                      onPressed: () {
                        refreshTab();
                      },
                    ),
                  if (singleTabConfig == null || singleTabConfig?.base is TabsHomeSection)
                    IconButtonWithSemantics(
                      label: context.l10n.search,
                      icon: TablerIcons.search,
                      iconSize: 28.0,
                      onPressed: () {
                        if (onSearch != null) {
                          onSearch!();
                        }
                      },
                    ),
                  if (singleTabConfig?.base case CollectionHomeSection collection)
                    IconButtonWithSemantics(
                      label: singleTabConfig!.getTitle(context.l10n),
                      icon: TablerIcons.external_link,
                      iconSize: 28.0,
                      onPressed: () async {
                        final item = await ref.read(itemByIdProvider(collection.itemId).future);
                        if (item == null || !context.mounted) return;
                        if (BaseItemDtoType.fromItem(item) == BaseItemDtoType.track) {
                          return;
                        } else if (BaseItemDtoType.fromItem(item) == BaseItemDtoType.collection) {
                          // nop, we're already there
                          return;
                        }
                        await Navigator.pushNamed(context, switch (BaseItemDtoType.fromItem(item)) {
                          BaseItemDtoType.album => AlbumScreen.routeName,
                          BaseItemDtoType.playlist => AlbumScreen.routeName,
                          BaseItemDtoType.genre => GenreScreen.routeName,
                          BaseItemDtoType.artist => ArtistScreen.routeName,
                          _ => AlbumScreen.routeName,
                        }, arguments: item);
                      },
                    ),
                ],
                Builder(
                  builder: (context) => MediaQuery.widthOf(context) > 600
                      ? IconButtonWithSemantics(
                          label: context.l10n.settings,
                          icon: TablerIcons.settings,
                          iconSize: 28.0,
                          onPressed: () => Navigator.pushNamed(context, SettingsScreen.routeName),
                        )
                      : SizedBox.shrink(),
                ),
                if (singleTabConfig != null)
                  IconButtonWithSemantics(
                    label: context.l10n.globalMenu,
                    icon: TablerIcons.dots,
                    iconSize: 28.0,
                    onPressed: openMenu,
                    onLongPress: singleTabConfig != null
                        ? null
                        : () {
                            Navigator.pushNamed(context, SettingsScreen.routeName);
                          },
                  ),
              ],
            ),
          ),
        ),
        if (ref.watch(finampSettingsProvider.showQuickActionsBanner))
          SizedBox(
            height: isDesktop ? 34.0 : 40.0,
            child: Material(
              color: ColorScheme.of(context).primaryContainer,
              child: InkWell(
                onTap: () {
                  Navigator.of(context).pushNamed(QuickSettingsScreen.routeName);
                  // Permanently hide quick settings banner if it is clicked once
                  FinampSetters.setShowQuickActionsBanner(false);
                },
                child: Padding(
                  padding: const EdgeInsets.only(left: 8.0),
                  child: Row(
                    mainAxisAlignment: MainAxisAlignment.spaceBetween,
                    spacing: 8.0,
                    children: [
                      Icon(TablerIcons.bulb, size: 22.0, color: ColorScheme.of(context).onPrimaryContainer),
                      Expanded(
                        child: Text(
                          context.l10n.quickActionBanner,
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: TextStyle(color: ColorScheme.of(context).onPrimaryContainer),
                        ),
                      ),
                      IconButtonWithSemantics(
                        label: context.l10n.close,
                        icon: TablerIcons.x,
                        iconSize: 22.0,
                        color: ColorScheme.of(context).onPrimaryContainer,
                        onPressed: () {
                          FinampSetters.setShowQuickActionsBanner(false);
                        },
                        visualDensity: VisualDensity(horizontal: 0, vertical: -4),
                      ),
                    ],
                  ),
                ),
              ),
            ),
          ),
        if (!backButtonInsteadOfTabs)
          TabBar(
            controller: tabController,
            indicator: BoxDecoration(borderRadius: BorderRadius.circular(8.0), color: activeTabBackgroundColor),
            indicatorPadding: EdgeInsets.zero,
            splashBorderRadius: BorderRadius.circular(8.0),
            labelColor: activeTabTextColor,
            // unselectedLabelColor: Colors.red, //!!! the label color is specified below, along with the font
            labelPadding: EdgeInsets.symmetric(horizontal: 4.0),
            dividerHeight: 0.0,
            dividerColor: Colors.transparent,
            padding: EdgeInsets.only(top: 4.0, bottom: 0.0, left: 10.0, right: 6.0),
            tabs: sortedTabs.map((tabType) {
              final textStyle = tabController?.index == sortedTabs.indexOf(tabType)
                  ? null
                  : TextTheme.of(context).bodyMedium!.copyWith(color: inactiveTabTextColor);
              return Tab(
                height: 32.0,
                child: GestureDetector(
                  onLongPress: () {
                    Navigator.pushNamed(context, TabsSettingsScreen.routeName);
                  },
                  onSecondaryTap: () {
                    Navigator.pushNamed(context, TabsSettingsScreen.routeName);
                  },
                  child: Container(
                    /*decoration: ShapeDecoration(
                        shape: RoundedRectangleBorder(
                          borderRadius: BorderRadius.circular(8.0),
                          side: BorderSide(
                            color: tabController?.index == sortedTabs.indexOf(tabType)
                                ? Theme.of(context).colorScheme.primaryContainer
                                : ColorScheme.of(context).outlineVariant,
                            strokeAlign: 1.0,
                            width: 1.5,
                          ),
                        ),
                      ),*/
                    padding: tabType == ContentType.home
                        ? EdgeInsets.only(left: 4, right: 8, top: 3, bottom: 3)
                        : EdgeInsets.symmetric(horizontal: 8, vertical: 3),
                    constraints: const BoxConstraints(minWidth: 50),
                    alignment: Alignment.center,
                    child: tabType == ContentType.home
                        ? Row(
                            spacing: 4.0,
                            children: [
                              Consumer(
                                builder: (context, ref, _) {
                                  if (ref.watch(finampSettingsProvider.isOffline)) return SizedBox.shrink();
                                  final userInfo = ref.watch(UserInfoProviders.currentUserInfoProvider);
                                  if (userInfo.value != null && userInfo.value!.jellyfinUser?.primaryImageTag != null) {
                                    return Padding(
                                      padding: const EdgeInsets.all(1.5),
                                      child: ClipRRect(
                                        borderRadius: BorderRadius.circular(9999),
                                        child: Image.network(
                                          GetIt.instance<JellyfinApiHelper>()
                                              .getUserImageUrl(
                                                baseUrl: Uri.parse(finampUserHelper.currentUser!.baseURL),
                                                user: userInfo.value!.jellyfinUser!,
                                              )
                                              .toString(),
                                          fit: BoxFit.fitHeight,
                                        ),
                                      ),
                                    );
                                  }
                                  if (userInfo.value == null && userInfo.isLoading) {
                                    return SizedBox(
                                      width: 24,
                                      height: 24,
                                      child: CircularProgressIndicator(strokeWidth: 2, color: activeTabTextColor),
                                    );
                                  }
                                  return SizedBox.shrink();
                                },
                              ),
                              Text(tabType.toLocalisedString(context.l10n), style: textStyle),
                            ],
                          )
                        : Text(tabType.toLocalisedString(context.l10n), style: textStyle),
                  ),
                ),
              );
            }).toList(),
            isScrollable: true,
            tabAlignment: TabAlignment.start,
          ),
      ],
    );
  }
}

final isDownloadingOrSyncingPollingProvider = Provider((Ref ref) {
  final downloadsService = GetIt.instance<DownloadsService>();
  // Schedule this provider to be re-polled in 4 seconds
  Timer(Duration(seconds: 4), ref.invalidateSelf);
  // TODO do we want to show downloading separate from syncing?
  return downloadsService.syncBuffer.isRunning ||
      downloadsService.deleteBuffer.isRunning ||
      downloadsService.downloadTaskQueue.isRunning;
});

// Potential drawer button shape.  Currently unused.
class DrawerOpenBorder extends ShapeBorder {
  const DrawerOpenBorder({required this.leftOffset});

  final double leftOffset;

  final double verticalOverdraw = 5.0;
  // TODO we only have this space on desktop
  final double leftEdgeHeight = 15.0;
  final double horizontalOverdraw = 5.0;
  final double curveTune1 = -6;
  double get curveTune2 => curveTune1 * leftEdgeHeight / 18.0;

  @override
  EdgeInsetsGeometry get dimensions => EdgeInsets.zero;

  @override
  Path getInnerPath(Rect rect, {TextDirection? textDirection}) => Path();

  @override
  Path getOuterPath(Rect rect, {TextDirection? textDirection}) {
    //return Path()
    //..addOval(rect.inflate(5))
    //..addRRect(RRect.fromRectAndRadius(rect.inflate(5), Radius.circular(10)))
    //..close();
    final r1 = Rect.fromLTRB(
      rect.left - leftOffset,
      rect.top - leftEdgeHeight,
      rect.left - leftOffset + leftEdgeHeight,
      rect.bottom + leftEdgeHeight,
    );
    final r2 = Rect.fromLTRB(
      rect.left - leftOffset,
      rect.top - verticalOverdraw,
      rect.left - leftOffset + leftEdgeHeight,
      rect.bottom + verticalOverdraw,
    );
    final r3 = Rect.fromLTRB(
      rect.center.dx + horizontalOverdraw,
      rect.top - verticalOverdraw,
      rect.right + horizontalOverdraw,
      rect.bottom + verticalOverdraw,
    );
    return Path()
      ..moveTo(r1.topLeft.dx, r1.topLeft.dy)
      ..cubicToPoints(r2.topLeft + Offset(0, curveTune2), r2.topLeft + Offset(-curveTune2, 0), r2.topRight)
      ..lineToPoint(r3.topLeft)
      ..cubicToPoints(r3.topRight + Offset(curveTune1, 0), r3.topRight + Offset(0, -curveTune1), r3.centerRight)
      ..cubicToPoints(r3.bottomRight + Offset(0, curveTune1), r3.bottomRight + Offset(curveTune1, 0), r3.bottomLeft)
      ..lineToPoint(r2.bottomRight)
      ..cubicToPoints(r2.bottomLeft + Offset(-curveTune2, 0), r2.bottomLeft + Offset(0, -curveTune2), r1.bottomLeft)
      ..close();
  }

  @override
  void paint(Canvas canvas, Rect rect, {TextDirection? textDirection}) {}

  @override
  ShapeBorder scale(double t) => this;
}

extension on Path {
  void cubicToPoints(Offset p1, Offset p2, Offset p3) => cubicTo(p1.dx, p1.dy, p2.dx, p2.dy, p3.dx, p3.dy);
  void lineToPoint(Offset p1) => lineTo(p1.dx, p1.dy);
}
