import 'dart:math';

import 'package:collection/collection.dart';
import 'package:finamp/components/global_snackbar.dart';
import 'package:finamp/extensions/localizations.dart';
import 'package:finamp/models/jellyfin_models.dart';
import 'package:finamp/services/radio_service_helper.dart';
import 'package:get_it/get_it.dart';
import 'package:logging/logging.dart';

import '../models/finamp_models.dart';
import '../models/jellyfin_models.dart' as jellyfin_models;
import 'downloads_service.dart';
import 'finamp_settings_helper.dart';
import 'finamp_user_helper.dart';
import 'jellyfin_api_helper.dart';
import 'queue_service.dart';

/// Just some functions to make talking to AudioService a bit neater.
class AudioServiceHelper {
  final _jellyfinApiHelper = GetIt.instance<JellyfinApiHelper>();
  final _queueService = GetIt.instance<QueueService>();
  final _isarDownloader = GetIt.instance<DownloadsService>();
  final _finampUserHelper = GetIt.instance<FinampUserHelper>();
  final audioServiceHelperLogger = Logger("AudioServiceHelper");

  /// Shuffles every track in the user's current view, or in all selected libraries
  /// if [FinampSettings.shuffleAllFromAllLibraries] is enabled.
  Future<void> shuffleAll({required bool onlyShowFavorites, BaseItemDto? genreFilter, int? itemCount}) async {
    List<jellyfin_models.BaseItemDto>? items = (await getShuffleAllTracks(
      onlyShowFavorites: onlyShowFavorites,
      library: FinampSettingsHelper.finampSettings.shuffleAllFromAllLibraries
          ? null
          : _finampUserHelper.currentUser!.currentView!,
      genreFilter: genreFilter,
      itemCount: itemCount,
    ))?.$1;

    if (items != null) {
      QueueItemSource source = (genreFilter != null)
          ? QueueItemSource(
              type: QueueItemSourceType.genre,
              name: QueueItemSourceName(
                type: QueueItemSourceNameType.preTranslated,
                pretranslatedName: genreFilter.name,
              ),
              id: genreFilter.id,
              item: genreFilter,
            )
          : QueueItemSource.rawId(
              type: onlyShowFavorites ? QueueItemSourceType.favorites : QueueItemSourceType.allTracks,
              name: QueueItemSourceName(
                type: onlyShowFavorites ? QueueItemSourceNameType.yourLikes : QueueItemSourceNameType.shuffleAll,
              ),
              id: "shuffleAll",
              // null tells the radio to refill from all selected libraries too.
              library: FinampSettingsHelper.finampSettings.shuffleAllFromAllLibraries
                  ? null
                  : _finampUserHelper.currentUser!.currentView!.id,
            );

      await _queueService.startPlayback(items: items, source: source, order: FinampPlaybackOrder.shuffled);
    }
  }

  /// Returns up to [itemCount] random tracks from [library], plus the total number of matching tracks.
  /// A null [library] means all libraries selected in Finamp (offline: all downloaded tracks).
  Future<(List<BaseItemDto>, int)?> getShuffleAllTracks({
    required bool onlyShowFavorites,
    required BaseItemDto? library,
    BaseItemDto? genreFilter,
    int? itemCount,
  }) async {
    if (FinampSettingsHelper.finampSettings.isOffline) {
      // If offline, get a shuffled list of tracks from _downloadsHelper.
      // This is a bit inefficient since we have to get all of the tracks and
      // shuffle them before making a sublist, but I couldn't think of a better
      // way.
      final items = (await _isarDownloader.getAllTracks(
        viewFilter: library?.id,
        genreFilter: genreFilter?.id,
        onlyFavorites: onlyShowFavorites,
        nullableViewFilters: FinampSettingsHelper.finampSettings.showDownloadsWithUnknownLibrary,
      )).map((e) => e.baseItem!).toList();
      items.shuffle();
      final count = itemCount ?? FinampSettingsHelper.finampSettings.trackShuffleItemCount;
      if (items.length > count) {
        return (items.sublist(0, count), items.length);
      }
      return (items, items.length);
    } else {
      // If online, get random audio items from the user's view, or from each selected library.
      // Jellyfin can't filter by several libraries in one request, and leaving out the parent
      // would include libraries the user didn't select in Finamp.
      final count = itemCount ?? FinampSettingsHelper.finampSettings.trackShuffleItemCount;
      final libraries = library != null
          ? [library]
          : _finampUserHelper.currentUser!.views.values.where((view) => view.collectionType == "music").toList();
      final records = (await Future.wait(
        libraries.map((view) async {
          try {
            return await _jellyfinApiHelper.getItemsWithTotalRecordCount(
              parentItem: view,
              includeItemTypes: "Audio",
              filters: onlyShowFavorites ? "IsFavorite" : null,
              limit: count,
              sortBy: "Random",
              genreFilter: genreFilter?.id,
            );
          } catch (e) {
            // With a single library, keep the previous behavior and let the error through.
            if (library != null) rethrow;
            audioServiceHelperLogger.warning("Skipping library ${view.name} in Shuffle All: $e");
            return null;
          }
        }),
      )).nonNulls.toList();
      if (library != null) {
        return (records.first.items ?? [], records.first.totalRecordCount);
      }
      // Each library fills a share of the queue proportional to its size,
      // so tracks are picked roughly evenly across libraries.
      final total = records.fold(0, (sum, record) => sum + record.totalRecordCount);
      final items = [
        for (final record in records)
          ...(record.items ?? []).take(total == 0 ? 0 : (count * record.totalRecordCount / total).ceil()),
      ]..shuffle();
      return (items.take(count).toList(), total);
    }
  }

  /// Start instant mix from item.
  Future<void> startInstantMixForItem(jellyfin_models.BaseItemDto item) async {
    List<jellyfin_models.BaseItemDto>? items;

    if (FinampSettingsHelper.finampSettings.isOffline) {
      GlobalSnackbar.message((scaffold) => scaffold.l10n.notAvailableInOfflineMode);
      return;
    }

    try {
      items = await _jellyfinApiHelper.getInstantMix(item);
      if (items != null) {
        await _queueService.startPlayback(
          items: items,
          source: QueueItemSource(
            type: switch (BaseItemDtoType.fromItem(item)) {
              BaseItemDtoType.track => QueueItemSourceType.trackMix,
              BaseItemDtoType.album => QueueItemSourceType.albumMix,
              BaseItemDtoType.artist => QueueItemSourceType.artistMix,
              BaseItemDtoType.genre => QueueItemSourceType.genreMix,
              BaseItemDtoType.collection => QueueItemSourceType.collectionMix,
              _ => QueueItemSourceType.unknown,
            },
            name: QueueItemSourceName(
              type: item.name != null ? QueueItemSourceNameType.mix : QueueItemSourceNameType.instantMix,
              localizationParameter: item.name ?? "",
            ),
            id: item.id,
            item: item,
          ),
          // instant mixes should have their order determined by the server
          order: FinampPlaybackOrder.linear,
        );
      }
    } catch (e) {
      audioServiceHelperLogger.severe(e);
      return Future.error(e);
    }
  }

  /// Start instant mix from a selection of artists.
  Future<void> startInstantMixForArtists(List<BaseItemDto> artists) async {
    List<jellyfin_models.BaseItemDto>? items;

    try {
      items = await _jellyfinApiHelper.getArtistMix(artists.map((e) => e.id).toList());
      if (items != null) {
        await _queueService.startPlayback(
          items: items,
          source: QueueItemSource(
            type: QueueItemSourceType.artistMix,
            name: QueueItemSourceName(
              type: QueueItemSourceNameType.mix,
              localizationParameter: artists.map((e) => e.name).join(" & "),
            ),
            id: artists.first.id,
            item: artists.first,
          ),
          order: FinampPlaybackOrder
              .linear, // instant mixes should have their order determined by the server, especially to make sure the first item is the one that the mix is based off of
        );
        _jellyfinApiHelper.clearArtistMixBuilderList();
      }
    } catch (e) {
      audioServiceHelperLogger.severe(e);
      return Future.error(e);
    }
  }

  /// Start instant mix from a selection of albums.
  Future<void> startInstantMixForAlbums(List<BaseItemDto> albums) async {
    List<jellyfin_models.BaseItemDto>? items;

    try {
      items = await _jellyfinApiHelper.getAlbumMix(albums.map((e) => e.id).toList());
      if (items != null) {
        await _queueService.startPlayback(
          items: items,
          source: QueueItemSource(
            type: QueueItemSourceType.albumMix,
            name: QueueItemSourceName(
              type: QueueItemSourceNameType.mix,
              localizationParameter: albums.map((e) => e.name).join(" & "),
            ),
            id: albums.first.id,
            item: albums.first,
          ),
          order: FinampPlaybackOrder
              .linear, // instant mixes should have their order determined by the server, especially to make sure the first item is the one that the mix is based off of
        );
        _jellyfinApiHelper.clearAlbumMixBuilderList();
      }
    } catch (e) {
      audioServiceHelperLogger.severe(e);
      return Future.error(e);
    }
  }

  /// Start instant mix from a selection of genres.
  Future<void> startInstantMixForGenres(List<BaseItemDto> genres) async {
    List<jellyfin_models.BaseItemDto>? items;

    try {
      items = await _jellyfinApiHelper.getGenreMix(genres.map((e) => e.id).toList());
      if (items != null) {
        await _queueService.startPlayback(
          items: items,
          source: QueueItemSource(
            type: QueueItemSourceType.genreMix,
            name: QueueItemSourceName(
              type: QueueItemSourceNameType.mix,
              localizationParameter: genres.map((e) => e.name).join(" & "),
            ),
            id: genres.first.id,
            item: genres.first,
          ),
          order: FinampPlaybackOrder
              .linear, // instant mixes should have their order determined by the server, especially to make sure the first item is the one that the mix is based off of
        );
        _jellyfinApiHelper.clearAlbumMixBuilderList();
      }
    } catch (e) {
      audioServiceHelperLogger.severe(e);
      return Future.error(e);
    }
  }

  /// Start continuous radio with a random track
  Future<void> startSurpriseMeMix() async {
    //TODO handle offline mode (continuous radio not available, and offline request needed) - maybe just hide this?
    if (FinampSettingsHelper.finampSettings.isOffline) {
      GlobalSnackbar.message((context) => context.l10n.notAvailableInOfflineMode);
      return;
    }
    final randomTracks = await _jellyfinApiHelper.getItems(
      parentItem: _finampUserHelper.currentUser?.currentView,
      includeItemTypes: [BaseItemDtoType.track.jellyfinName].join(","),
      limit: 1,
      sortBy: SortBy.random.jellyfinName(ContentType.tracks),
    );
    if (randomTracks != null && randomTracks.isNotEmpty) {
      await GetIt.instance<QueueService>().startPlayback(
        items: randomTracks,
        source: QueueItemSource.fromBaseItem(randomTracks.first),
        skipRadioCacheInvalidation: false,
        order: FinampPlaybackOrder.linear,
      );
      FinampSetters.setRadioMode(RadioMode.continuous);
      toggleRadio(true);
    } else {
      GlobalSnackbar.message((context) => context.l10n.noTracksFound);
    }
  }

  Future<void> playRandomItem({
    bool favoritesOnly = false,
    Set<ContentType>? limitContentTypes,
    Map<ContentType, num>? contentWeights,
  }) async {
    assert(
      limitContentTypes == null || limitContentTypes.isNotEmpty,
      "limitContentTypes must not be empty if provided",
    );
    assert(
      limitContentTypes?.every((type) => type.isPlayableJellyfinType && type.itemType != null) ?? true,
      "limitContentTypes must only contain playable Jellyfin item types",
    );
    assert(
      contentWeights == null ||
          (limitContentTypes != null &&
              contentWeights.keys.toSet().intersection(limitContentTypes).length == limitContentTypes.length),
      "contentWeights must contain all allowed content Types if provided.",
    );

    limitContentTypes ??= {
      ContentType.tracks,
      ContentType.albums,
      ContentType.albumArtists,
      ContentType.performingArtists,
      ContentType.genres,
      ContentType.playlists,
    };
    contentWeights ??= await _generateRandomContentTypeWeights(favoritesOnly, limitContentTypes);
    contentWeights.removeWhere((key, val) => !limitContentTypes!.contains(key));

    final sum = contentWeights.values.sum;
    final randomValue = Random().nextDouble() * sum;
    var cumulativeWeight = 0.0;
    final contentType =
        contentWeights.entries.firstWhereOrNull((entry) {
          cumulativeWeight += entry.value;
          return randomValue < cumulativeWeight;
          // Fallback to last entry if selection fails due to rounding issues or whatnot.
        })?.key ??
        contentWeights.entries.last.key;

    audioServiceHelperLogger.info("Attempting to play random $contentType (favorite: $favoritesOnly)");

    // get random item (of the selected type)
    final randomItem = (await _jellyfinApiHelper.getItems(
      parentItem: contentType == ContentType.playlists ? null : _finampUserHelper.currentUser!.currentView,
      filters: favoritesOnly ? "IsFavorite" : null,
      // Jellyfin 10.10 and 10.11 use the [isFavorite] boolean filter instead of the list-based [filters] parameter for genres, so add that here
      // I guess part of the reason for this is that it's not possible to favorite a genre through the Jellyfin Web UI at all...
      // true = only favorites, false = exclude favorites, null = all items
      isFavorite: contentType == ContentType.genres && favoritesOnly ? true : null,
      includeItemTypes: contentType.itemType?.jellyfinName,
      artistType: switch (contentType) {
        ContentType.albumArtists => ArtistType.albumArtist,
        ContentType.performingArtists => ArtistType.artist,
        _ => null,
      },
      sortBy: SortBy.random.jellyfinName(null),
      limit: 1,
    ))?.firstOrNull;

    if (randomItem == null) {
      final additionalContentType = limitContentTypes.whereNot((x) => x == contentType).toSet();
      // If no results are found, we may have just chosen a bad contentType.  Recursively cycle through the others if they exist.
      if (additionalContentType.isNotEmpty) {
        return playRandomItem(
          favoritesOnly: favoritesOnly,
          limitContentTypes: additionalContentType,
          contentWeights: contentWeights,
        );
      } else {
        GlobalSnackbar.message((context) => context.l10n.nothingFoundToPlay);
        return;
      }
    }

    // if item is a collection, get its tracks, otherwise just play the item
    List<jellyfin_models.BaseItemDto> itemsToPlay;
    if (BaseItemDtoType.fromItem(randomItem) != BaseItemDtoType.track) {
      itemsToPlay =
          await _jellyfinApiHelper.getItems(
            parentItem: randomItem,
            includeItemTypes: [BaseItemDtoType.track].map((e) => e.jellyfinName).join(","),
            sortBy: switch (ContentType.fromItemType(randomItem.type)) {
              ContentType.albums || ContentType.playlists => SortBy.inAlbumOrPlaylist.jellyfinName(ContentType.tracks),
              _ => SortBy.defaultOrder.jellyfinName(ContentType.tracks),
            },
            sortOrder: SortOrder.ascending.name,
            limit: FinampSettingsHelper.finampSettings.trackShuffleItemCount,
          ) ??
          [];
    } else {
      itemsToPlay = [randomItem];
    }

    await _queueService.startPlayback(items: itemsToPlay, source: QueueItemSource.fromBaseItem(randomItem));
  }

  Future<Map<ContentType, num>> _generateRandomContentTypeWeights(
    bool favoritesOnly,
    Set<ContentType> contentTypes,
  ) async {
    final Map<ContentType, num> contentWeights;

    if (favoritesOnly) {
      final Map<ContentType, num> contentCounts;
      if (FinampSettingsHelper.finampSettings.isOffline) {
        final downloadsService = GetIt.instance<DownloadsService>();
        contentCounts = Map.fromEntries(
          contentTypes.map(
            (x) => MapEntry(x, switch (x) {
              ContentType.performingArtists ||
              ContentType.albumArtists => (downloadsService.getFavoritesCount(baseItemType: x.itemType!) ?? 0) / 2.0,
              _ => downloadsService.getFavoritesCount(baseItemType: x.itemType!) ?? 0,
            }),
          ),
        );
      } else {
        final futures = contentTypes.map(
          (x) async => MapEntry(
            x,
            (await switch (x) {
              ContentType.genres => _jellyfinApiHelper.getItemsWithTotalRecordCount(
                parentItem: _finampUserHelper.currentUser!.currentView,
                libraryFilter: _finampUserHelper.currentUser!.currentView!.id,
                includeItemTypes: [BaseItemDtoType.genre.jellyfinName].join(","),
                // filters: "IsFavorite",
                isFavorite: true,
                // genres use a different filter
                limit: 1,
              ),
              _ => _jellyfinApiHelper.getItemsWithTotalRecordCount(
                parentItem: _finampUserHelper.currentUser!.currentView,
                libraryFilter: _finampUserHelper.currentUser!.currentView!.id,
                includeItemTypes: [x.itemType!.jellyfinName].join(","),
                filters: "IsFavorite",
                limit: 1,
              ),
            }).totalRecordCount,
          ),
        );
        contentCounts = Map.fromEntries(await Future.wait(futures));
      }

      // adjust how much we want to even out the selection of content types. 0.0 = completely even per type, 1.0 = completely even per individual item
      // the goal is to frequently pick *all* item types, but also avoid frequent repetition of items when a certain type only has a few favorites
      const weightingTuningAlpha = 0.6;

      contentWeights = contentCounts.map((key, val) => MapEntry(key, pow(val, weightingTuningAlpha)));
    } else {
      // Just assume that libraries have a reasonable balance between content types if favorite filter is not active
      contentWeights = Map.fromEntries(contentTypes.map((x) => MapEntry(x, 100.0)));
    }

    //
    return contentWeights;
  }
}
