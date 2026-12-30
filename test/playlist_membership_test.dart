import 'dart:async';

import 'package:finamp/components/AddToPlaylistScreen/add_to_playlist_list.dart';
import 'package:finamp/components/global_snackbar.dart';
import 'package:finamp/l10n/app_localizations.dart';
import 'package:finamp/menus/playlist_actions_menu.dart';
import 'package:finamp/models/finamp_models.dart';
import 'package:finamp/models/jellyfin_models.dart';
import 'package:finamp/services/downloads_service.dart';
import 'package:finamp/services/finamp_settings_helper.dart';
import 'package:finamp/services/jellyfin_api_helper.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_tabler_icons/flutter_tabler_icons.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:get_it/get_it.dart';

final _track = BaseItemDto(id: const BaseItemId('track'), name: 'Track', type: 'Audio');
final _playlist = BaseItemDto(id: const BaseItemId('playlist'), name: 'Playlist', type: 'Playlist');

class _Downloads extends Fake implements DownloadsService {
  @override
  bool? checkIfInCollection(BaseItemDto collection, BaseItemDto item) => false;

  @override
  Future<void> resync(DownloadStub stub, BaseItemId? viewId, {bool keepSlow = false, bool forceSync = false}) async {}
}

class _PlaylistApi extends Fake implements JellyfinApiHelper {
  late final entries = Completer<List<BaseItemDto>>();
  Future<List<BaseItemDto>>? refreshedEntries;
  List<BaseItemDto>? entriesAfterAdd;
  int lookups = 0;
  final added = <BaseItemId>[];
  final removed = <String>[];

  @override
  Future<List<BaseItemDto>?> getItems({
    BaseItemDto? parentItem,
    BaseItemId? libraryFilter,
    String? includeItemTypes,
    String? sortBy,
    String? sortOrder,
    String? searchTerm,
    List<BaseItemId>? itemIds,
    List<BaseItemId>? albumIds,
    String? filters,
    String? fields,
    bool? recursive,
    ArtistType? artistType,
    BaseItemId? genreFilter,
    bool? isFavorite,
    String? nameStartsWith,
    String? nameStartsWithOrGreater,
    String? nameLessThan,
    int? startIndex,
    int? limit,
  }) {
    expect(parentItem?.id, _playlist.id);
    lookups++;
    if (added.isNotEmpty && entriesAfterAdd != null) return Future.value(entriesAfterAdd);
    return lookups == 1 ? entries.future : refreshedEntries ?? entries.future;
  }

  @override
  Future<void> addItemstoPlaylist({required BaseItemId playlistId, required List<BaseItemId> ids}) async {
    added.addAll(ids);
  }

  @override
  Future<void> removeItemsFromPlaylist({required BaseItemId playlistId, List<String>? entryIds}) async {
    expect(playlistId, _playlist.id);
    removed.addAll(entryIds!);
  }
}

Future<void> _pumpPlaylist(WidgetTester tester) async {
  final settings = FinampSettings(
    downloadLocations: [],
    downloadLocationsMap: {},
    tabSortBy: {},
    tabSortOrder: {},
    homeScreenConfiguration: const FinampHomeScreenConfiguration(actions: [], sections: []),
    gridImageSize: 160,
    homeScreenImageSize: 160,
    deviceId: 'test-device',
    isOffline: false,
  );
  final container = ProviderContainer(
    overrides: [finampSettingsProvider.overrideWith((ref) => Stream.value(settings))],
  );
  addTearDown(container.dispose);
  await container.read(finampSettingsProvider.future);
  await tester.pumpWidget(
    UncontrolledProviderScope(
      container: container,
      child: MaterialApp(
        // ignore: deprecated_member_use
        scaffoldMessengerKey: GlobalSnackbar.rawMaterialAppScaffoldKey,
        // ignore: deprecated_member_use
        navigatorKey: GlobalSnackbar.rawMaterialAppNavigatorKey,
        localizationsDelegates: AppLocalizations.localizationsDelegates,
        supportedLocales: AppLocalizations.supportedLocales,
        home: Scaffold(
          body: AddToPlaylistTile(playlist: _playlist, itemsToBeAdded: [_track]),
        ),
      ),
    ),
  );
}

void main() {
  late _PlaylistApi api;

  setUp(() {
    api = _PlaylistApi();
    GetIt.instance.registerSingleton<JellyfinApiHelper>(api);
    GetIt.instance.registerSingleton<DownloadsService>(_Downloads());
  });
  tearDown(() => GetIt.instance.reset());

  testWidgets('marks a server playlist that already contains the track despite stale download metadata', (
    tester,
  ) async {
    api.entries.complete([BaseItemDto(id: _track.id, type: 'Audio', playlistItemId: 'playlist-entry')]);
    await _pumpPlaylist(tester);
    await tester.pumpAndSettle();

    expect(find.byIcon(TablerIcons.circle_check_filled), findsOneWidget);
    expect(find.byIcon(TablerIcons.circle_plus), findsNothing);
    await tester.tap(find.text('Playlist'));
    await tester.pumpAndSettle();
    expect(api.removed, ['playlist-entry']);
    expect(api.added, isEmpty);
  });

  testWidgets('waits for server membership before enabling add', (tester) async {
    await _pumpPlaylist(tester);
    await tester.pump();
    expect(find.byType(CircularProgressIndicator), findsOneWidget);
    expect(find.byIcon(TablerIcons.circle_plus), findsNothing);
    await tester.tap(find.text('Playlist'));
    expect(api.added, isEmpty);

    api.entries.complete([]);
    await tester.pumpAndSettle();
    expect(find.byIcon(TablerIcons.circle_plus), findsOneWidget);
    expect(find.byIcon(TablerIcons.circle_check_filled), findsNothing);
  });

  testWidgets('keeps the check after removing one of two entries for the same track', (tester) async {
    api.entries.complete([
      BaseItemDto(id: _track.id, type: 'Audio', playlistItemId: 'first-entry'),
      BaseItemDto(id: _track.id, type: 'Audio', playlistItemId: 'second-entry'),
    ]);
    await _pumpPlaylist(tester);
    await tester.pumpAndSettle();
    await tester.tap(find.text('Playlist'));
    await tester.pumpAndSettle();

    expect(api.removed, ['first-entry']);
    expect(find.byIcon(TablerIcons.circle_check_filled), findsOneWidget);
  });

  testWidgets('an entry without a removal ID still counts as present', (tester) async {
    api.entries.complete([_track]);
    await _pumpPlaylist(tester);
    await tester.pumpAndSettle();
    await tester.tap(find.text('Playlist'));
    await tester.pumpAndSettle();

    expect(api.added, isEmpty);
    expect(api.removed, isEmpty);
    expect(find.byIcon(TablerIcons.circle_check_filled), findsOneWidget);
  });

  testWidgets('a failed lookup retries before an existing track can be added twice', (tester) async {
    api.refreshedEntries = Future.value([BaseItemDto(id: _track.id, type: 'Audio', playlistItemId: 'existing-entry')]);
    await _pumpPlaylist(tester);
    api.entries.completeError(StateError('Server temporarily unavailable'));
    await tester.pumpAndSettle();
    expect(find.byIcon(TablerIcons.circle_dashed_plus), findsOneWidget);
    await tester.tap(find.text('Playlist'));
    await tester.pumpAndSettle();

    expect(api.lookups, 2);
    expect(api.added, isEmpty);
    expect(api.removed, isEmpty);
    expect(find.byIcon(TablerIcons.circle_check_filled), findsOneWidget);
  });

  testWidgets('rechecks an absent track before adding it', (tester) async {
    api.entries.complete([]);
    api.refreshedEntries = Future.value([BaseItemDto(id: _track.id, type: 'Audio', playlistItemId: 'external-entry')]);
    await _pumpPlaylist(tester);
    await tester.pumpAndSettle();
    expect(find.byIcon(TablerIcons.circle_plus), findsOneWidget);

    await tester.tap(find.text('Playlist'));
    await tester.pumpAndSettle();

    expect(api.added, isEmpty);
    expect(api.removed, isEmpty);
    expect(find.byIcon(TablerIcons.circle_check_filled), findsOneWidget);
  });

  testWidgets('adds the track when the fresh lookup still finds it absent', (tester) async {
    api.entries.complete([]);
    api.entriesAfterAdd = [BaseItemDto(id: _track.id, type: 'Audio', playlistItemId: 'new-entry')];
    await _pumpPlaylist(tester);
    await tester.pumpAndSettle();

    await tester.tap(find.text('Playlist'));
    await tester.pumpAndSettle();

    expect(api.lookups, 3);
    expect(api.added, [_track.id]);
    expect(find.byIcon(TablerIcons.circle_check_filled), findsOneWidget);
  });

  testWidgets('completing a pending toggle after dismissing the picker is safe', (tester) async {
    final toggle = Completer<bool>();
    await tester.pumpWidget(
      ProviderScope(
        child: MaterialApp(
          home: Scaffold(
            body: PlaylistActionsPlaylistListTile(
              title: 'Playlist',
              leading: const SizedBox(),
              negativeIcon: TablerIcons.circle_plus,
              positiveIcon: TablerIcons.circle_check_filled,
              initialState: false,
              onToggle: (_) => toggle.future,
            ),
          ),
        ),
      ),
    );
    await tester.tap(find.text('Playlist'));
    await tester.pump();
    expect(find.byType(CircularProgressIndicator), findsOneWidget);

    await tester.pumpWidget(const SizedBox());
    toggle.complete(true);
    await tester.pump();
    expect(tester.takeException(), isNull);
  });
}
