import 'dart:async';

import 'package:collection/collection.dart';
import 'package:finamp/components/global_snackbar.dart';
import 'package:finamp/l10n/app_localizations.dart';
import 'package:finamp/models/finamp_models.dart';
import 'package:finamp/models/jellyfin_models.dart';
import 'package:finamp/services/album_screen_provider.dart';
import 'package:finamp/services/downloads_service.dart';
import 'package:finamp/services/finamp_settings_helper.dart';
import 'package:finamp/services/jellyfin_api_helper.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:get_it/get_it.dart';
import 'package:hive_ce/hive.dart';
import 'package:logging/logging.dart';
import 'package:riverpod_annotation/riverpod_annotation.dart';

part 'ordered_containers.g.dart';

final _logger = Logger("OrderedContainers");

/// Stores which albums, playlists and collections keep their track order in the ordered
/// shuffle modes, along with that order.
///
/// This is only stored on this device.  The box is held in memory, so that shuffling can
/// read it synchronously.
class OrderedContainers {
  static const boxName = "OrderedContainers";

  static Box<OrderedContainer> get _box => Hive.box<OrderedContainer>(boxName);

  static bool isOrdered(BaseItemId id) => _box.containsKey(id.raw);

  static Iterable<OrderedContainer> get all => _box.values;

  /// Marks or unmarks [item] as ordered.
  ///
  /// The mark is visible immediately, but only affects shuffling once the tracks have been
  /// loaded.  If that fails, the user is informed and [updateTracks] catches up the next
  /// time they are loaded.
  static Future<void> setOrdered(BaseItemDto item, bool ordered) async {
    if (!ordered) {
      await _box.delete(item.id.raw);
      return;
    }
    await _box.put(item.id.raw, OrderedContainer(markedAt: DateTime.now()));
    if (!await refresh(item)) {
      GlobalSnackbar.message((context) => AppLocalizations.of(context)!.orderedTracksNotLoaded);
    }
  }

  /// Updates the track order of [collection] in the background, if it is marked as ordered.
  ///
  /// Call this whenever the contents of a collection are loaded.  Usually that only loads
  /// its direct children, or uses a different sorting, so the order needs its own request.
  /// Albums and playlists don't need this, as they can pass their tracks to [updateTracks].
  static void refreshCollection(BaseItemDto collection) {
    if (isOrdered(collection.id)) unawaited(refresh(collection));
  }

  /// Loads the tracks of [item] and stores their order, if it is marked as ordered.
  /// Returns whether the tracks could be loaded.
  static Future<bool> refresh(BaseItemDto item) async {
    try {
      final tracks = await _loadTracks(item);
      // An empty list is fine, unless it means that nothing has been downloaded.
      if (tracks == null || (tracks.isEmpty && FinampSettingsHelper.finampSettings.isOffline)) return false;
      await updateTracks(item.id, tracks);
      return true;
    } catch (e) {
      _logger.warning("Failed to load tracks of ordered container ${item.id}: $e");
      return false;
    }
  }

  static Future<List<BaseItemDto>?> _loadTracks(BaseItemDto item) async {
    final type = BaseItemDtoType.fromItem(item);
    if (type == BaseItemDtoType.album || type == BaseItemDtoType.playlist) {
      final providers = GetIt.instance<ProviderContainer>();
      return (await providers.read(getAlbumOrPlaylistTracksProvider(item).future)).$1;
    }
    if (FinampSettingsHelper.finampSettings.isOffline) {
      return GetIt.instance<DownloadsService>().getCollectionTracks(item, playable: false);
    }
    // Omitting sortBy returns the tracks in the collection's own order.
    return GetIt.instance<JellyfinApiHelper>().getItems(
      parentItem: item,
      includeItemTypes: BaseItemDtoType.track.jellyfinName,
      recursive: true,
    );
  }

  /// Stores the track order of a container, if it is marked as ordered.
  ///
  /// Call this whenever the tracks of a container have been loaded.  [tracks] must be in the
  /// container's own order, without any filters or custom sorting.  While offline the list
  /// may be incomplete, so it is only used if no order has been stored yet.
  static Future<void> updateTracks(BaseItemId id, List<BaseItemDto> tracks) async {
    final entry = _box.get(id.raw);
    if (entry == null) return;
    // An empty list has no order to keep, and would count as already stored while offline.
    if (tracks.isEmpty) return;
    if (entry.trackIds != null && FinampSettingsHelper.finampSettings.isOffline) return;

    final trackIds = tracks.map((track) => track.id.raw).toList();
    if (const ListEquality<String>().equals(entry.trackIds, trackIds)) return;
    await _box.put(id.raw, OrderedContainer(markedAt: entry.markedAt, trackIds: trackIds));
  }
}

/// Whether the container with the given [id] is marked as ordered.
@riverpod
bool isContainerOrdered(Ref ref, BaseItemId id) {
  final subscription = OrderedContainers._box.watch(key: id.raw).listen((_) => ref.invalidateSelf());
  ref.onDispose(subscription.cancel);
  return OrderedContainers.isOrdered(id);
}
