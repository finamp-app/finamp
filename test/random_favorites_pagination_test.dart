import 'dart:async';

import 'package:finamp/components/MusicScreen/sort_and_filter_row.dart';
import 'package:finamp/models/finamp_models.dart';
import 'package:finamp/models/jellyfin_models.dart';
import 'package:finamp/models/music_models.dart';
import 'package:finamp/services/finamp_settings_helper.dart';
import 'package:finamp/services/jellyfin_api_helper.dart';
import 'package:finamp/services/music_providers.dart';
import 'package:finamp/services/music_screen_provider.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:get_it/get_it.dart';
import 'package:infinite_scroll_pagination/infinite_scroll_pagination.dart';

class _FavoriteTracksApi extends Fake implements JellyfinApiHelper {
  final calls = <(int, int)>[];

  @override
  dynamic noSuchMethod(Invocation invocation) {
    if (invocation.memberName != #getItemsWithTotalRecordCount) return super.noSuchMethod(invocation);
    final offset = invocation.namedArguments[#startIndex] as int;
    final limit = invocation.namedArguments[#limit] as int;
    expect(invocation.namedArguments[#filters], 'IsFavorite');
    calls.add((offset, limit));

    // Each random query can return a new order, including items from an earlier page.
    final ids = calls.length == 1 ? [3, 1, 5, 4, 2] : [1, 3, 4, 5, 2];
    return Future.value(
      QueryResult_BaseItemDto(
        items: [
          for (final id in ids.skip(offset).take(limit)) BaseItemDto(id: BaseItemId('$id'), name: '$id', type: 'Audio'),
        ],
        totalRecordCount: ids.length,
        startIndex: offset,
      ),
    );
  }
}

void main() {
  test('random favorites expose each track once for browsing and playback', () async {
    final api = _FavoriteTracksApi();
    final settings = FinampSettings(
      downloadLocations: [],
      downloadLocationsMap: {},
      tabSortBy: {},
      tabSortOrder: {},
      homeScreenConfiguration: const FinampHomeScreenConfiguration(actions: [], sections: []),
      gridImageSize: 160,
      homeScreenImageSize: 160,
      deviceId: 'random-favorites-test',
      isOffline: false,
    );
    final container = ProviderContainer(
      overrides: [finampSettingsProvider.overrideWith((ref) => Stream.value(settings))],
    );
    GetIt.instance
      ..registerSingleton<JellyfinApiHelper>(api)
      ..registerSingleton<ProviderContainer>(container);
    addTearDown(GetIt.instance.reset);
    addTearDown(container.dispose);
    await container.read(finampSettingsProvider.future);

    final config = HomeScreenSectionConfiguration.fromPreset(HomeScreenSectionPresetType.favoriteTracks).sortConfig;
    final favorites = MusicScreenPlayable<Track>(
      tab: ContentType.tracks,
      library: allLibraryPlaceholder,
      source: const QueueItemSource.rawId(
        type: QueueItemSourceType.allTracks,
        name: QueueItemSourceName(type: QueueItemSourceNameType.preTranslated, pretranslatedName: 'Favorites'),
        id: 'favorites',
      ),
      sortConfig: ResolvedSortConfig.skipResolving(config),
    );
    final provider = pagedContentProvider(favorites);
    final keepAlive = container.listen(provider, (_, _) {});
    addTearDown(keepAlive.close);
    final pager = container.read(provider.notifier);

    Future<PagingState<int, FinampDisplayableOrPlayable>> loadPage(int size, int pageCount) async {
      final loaded = Completer<PagingState<int, FinampDisplayableOrPlayable>>();
      final subscription = container.listen(provider, (_, state) {
        if (!state.isLoading && state.pages?.length == pageCount && !loaded.isCompleted) loaded.complete(state);
      });
      try {
        pager.newPage(pageSize: size);
        return await loaded.future.timeout(const Duration(seconds: 3));
      } finally {
        subscription.close();
      }
    }

    final first = await loadPage(3, 1);
    expect(first.items!.map((item) => item.id), ['3', '1', '5']);
    final second = await loadPage(3, 2);
    expect(second.items!.map((item) => item.id), ['3', '1', '5', '4', '2']);
    expect(second.hasNextPage, isFalse);
    expect(api.calls, [(0, 3), (0, 6)]);

    final slice = await container.read(getPlayableSliceProvider(item: favorites, startingOffset: 0, limit: 8).future);
    expect((await slice.resolve()).items.map((item) => item.id.raw), ['3', '1', '5', '4', '2']);
  });
}
