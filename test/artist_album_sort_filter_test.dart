import 'dart:io';
import 'dart:typed_data';

import 'package:finamp/components/MusicScreen/sort_and_filter_row.dart';
import 'package:finamp/hive_registrar.g.dart';
import 'package:finamp/l10n/app_localizations.dart';
import 'package:finamp/models/finamp_models.dart';
import 'package:finamp/models/locale_adapter.dart';
import 'package:finamp/models/theme_mode_adapter.dart';
import 'package:finamp/services/finamp_settings_helper.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:hive_ce_flutter/adapters.dart';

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
  late Directory directory;

  setUp(() async {
    directory = await Directory.systemTemp.createTemp('finamp-artist-album-filter-test-');
    Hive.init(directory.path);
    if (!Hive.isAdapterRegistered(28)) {
      Hive.registerAdapters();
      Hive.registerAdapter(ThemeModeAdapter());
      Hive.registerAdapter(ColorAdapter());
      Hive.registerAdapter(LocaleAdapter());
    }
    final box = await Hive.openBox<FinampSettings>('FinampSettings', bytes: Uint8List(0));
    await box.put('FinampSettings', fixtureSettings());
  });

  tearDown(() async {
    await Hive.close();
    await directory.delete(recursive: true);
  });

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

  testWidgets('an explicit artist album favorites filter stays local', (tester) async {
    tester.view.physicalSize = const Size(1000, 2000);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);

    final container = ProviderContainer();
    addTearDown(container.dispose);
    await container.read(finampSettingsProvider.future);
    final controller = SortAndFilterController.trackSettings(ContentType.inAlbumArtistAlbums);

    await tester.pumpWidget(
      UncontrolledProviderScope(
        container: container,
        child: MaterialApp(
          locale: const Locale('en'),
          localizationsDelegates: AppLocalizations.localizationsDelegates,
          supportedLocales: AppLocalizations.supportedLocales,
          home: Scaffold(
            body: SortAndFilterEmbeddedMenu(
              tabType: ContentType.inAlbumArtistAlbums,
              controller: controller,
              removeOnly: false,
            ),
          ),
        ),
      ),
    );
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 300));

    expect(container.read(resolveSortProvider(controller)).favoritesFilter, isFalse);
    await tester.tap(find.text('Favorites'));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 300));

    expect(container.read(resolveSortProvider(controller)).favoritesFilter, isTrue);
    expect(FinampSettingsHelper.finampSettings.onlyShowFavorites, isFalse);
  });
}
