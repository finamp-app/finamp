import 'package:finamp/components/MusicScreen/sort_and_filter_row.dart';
import 'package:finamp/models/finamp_models.dart';
import 'package:finamp/services/finamp_settings_helper.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';

FinampSettings fixtureSettings({bool onlyShowFavorites = false}) => FinampSettings(
  downloadLocations: [],
  downloadLocationsMap: {},
  tabSortBy: {},
  tabSortOrder: {},
  homeScreenConfiguration: const FinampHomeScreenConfiguration(actions: [], sections: []),
  gridImageSize: 160,
  homeScreenImageSize: 160,
  deviceId: 'artist-album-sort-filter-test',
  onlyShowFavorites: onlyShowFavorites,
);

Future<ProviderContainer> fixtureContainer(FinampSettings settings) async {
  final container = ProviderContainer(
    overrides: [finampSettingsProvider.overrideWith((ref) => Stream.value(settings))],
  );
  addTearDown(container.dispose);
  await container.read(finampSettingsProvider.future);
  return container;
}

void main() {
  for (final contentType in [ContentType.inAlbumArtistAlbums, ContentType.inPerformingArtistAlbums]) {
    test('${contentType.name} does not inherit the list-level favorites filter', () async {
      final container = await fixtureContainer(fixtureSettings(onlyShowFavorites: true));
      final controller = SortAndFilterController.trackSettings(contentType);

      final config = container.read(resolveSortProvider(controller));

      expect(config.favoritesFilter, isFalse);
    });
  }

  test('top-level album lists still use the shared favorites filter', () async {
    final container = await fixtureContainer(fixtureSettings(onlyShowFavorites: true));
    final controller = SortAndFilterController.trackSettings(ContentType.albums);

    final config = container.read(resolveSortProvider(controller));

    expect(config.favoritesFilter, isTrue);
  });
}
