import 'package:finamp/components/MusicScreen/item_card.dart';
import 'package:finamp/l10n/app_localizations.dart';
import 'package:finamp/models/finamp_models.dart';
import 'package:finamp/models/jellyfin_models.dart';
import 'package:finamp/services/finamp_settings_helper.dart';
import 'package:finamp/services/ordered_containers.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_tabler_icons/flutter_tabler_icons.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  testWidgets('album card exposes one button semantics node with album and artist', (tester) async {
    final container = ProviderContainer(
      overrides: [
        finampSettingsProvider.overrideWith(
          (ref) => Stream.value(
            FinampSettings(
              downloadLocations: [],
              downloadLocationsMap: {},
              tabSortBy: {},
              tabSortOrder: {},
              homeScreenConfiguration: const FinampHomeScreenConfiguration(actions: [], sections: []),
              gridImageSize: 160,
              homeScreenImageSize: 160,
              deviceId: 'item-card-semantics-fixture',
            ),
          ),
        ),
      ],
    );
    addTearDown(container.dispose);
    await container.read(finampSettingsProvider.future);

    final semanticsHandle = tester.ensureSemantics();

    final album = BaseItemDto(
      id: const BaseItemId('album'),
      type: 'MusicAlbum',
      name: 'Test Album',
      albumArtist: 'Test Artist',
    );

    var tapped = false;
    await tester.pumpWidget(
      UncontrolledProviderScope(
        container: container,
        child: MaterialApp(
          locale: const Locale('en'),
          localizationsDelegates: AppLocalizations.localizationsDelegates,
          supportedLocales: AppLocalizations.supportedLocales,
          home: Scaffold(
            body: Center(
              child: ItemCard(item: album, onTap: () => tapped = true),
            ),
          ),
        ),
      ),
    );
    await tester.pump();

    const expectedLabel = 'Test Album, Test Artist';
    final semanticsFinder = find.bySemanticsLabel(expectedLabel);
    expect(semanticsFinder, findsOneWidget);
    expect(
      tester.getSemantics(semanticsFinder),
      matchesSemantics(label: expectedLabel, isButton: true, hasTapAction: true),
    );
    tester.semantics.tap(find.semantics.byLabel(expectedLabel));
    expect(tapped, isTrue);
    semanticsHandle.dispose();
  });

  testWidgets('cards of items marked as ordered show and announce the mark', (tester) async {
    final album = BaseItemDto(
      id: const BaseItemId('album'),
      type: 'MusicAlbum',
      name: 'Test Album',
      albumArtist: 'Test Artist',
    );
    final container = ProviderContainer(
      overrides: [
        isContainerOrderedProvider(album.id).overrideWith((ref) => true),
        finampSettingsProvider.overrideWith(
          (ref) => Stream.value(
            FinampSettings(
              downloadLocations: [],
              downloadLocationsMap: {},
              tabSortBy: {},
              tabSortOrder: {},
              homeScreenConfiguration: const FinampHomeScreenConfiguration(actions: [], sections: []),
              gridImageSize: 160,
              homeScreenImageSize: 160,
              deviceId: 'item-card-semantics-fixture',
            )..enableOrderedShuffle = true,
          ),
        ),
      ],
    );
    addTearDown(container.dispose);
    await container.read(finampSettingsProvider.future);

    final semanticsHandle = tester.ensureSemantics();
    await tester.pumpWidget(
      UncontrolledProviderScope(
        container: container,
        child: MaterialApp(
          locale: const Locale('en'),
          localizationsDelegates: AppLocalizations.localizationsDelegates,
          supportedLocales: AppLocalizations.supportedLocales,
          home: Scaffold(
            body: Center(child: ItemCard(item: album)),
          ),
        ),
      ),
    );
    await tester.pump();

    expect(find.byIcon(TablerIcons.list_numbers), findsOneWidget);
    expect(find.bySemanticsLabel('Test Album, Test Artist, Marked as ordered'), findsOneWidget);
    semanticsHandle.dispose();
  });
}
