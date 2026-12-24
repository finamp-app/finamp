import 'package:finamp/components/DownloadsScreen/downloaded_items_list.dart';
import 'package:finamp/components/album_image.dart';
import 'package:finamp/l10n/app_localizations.dart';
import 'package:finamp/models/finamp_models.dart';
import 'package:finamp/models/jellyfin_models.dart';
import 'package:finamp/services/album_image_provider.dart';
import 'package:finamp/services/downloads_service.dart';
import 'package:finamp/services/finamp_settings_helper.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:get_it/get_it.dart';

final _album = BaseItemDto(
  id: const BaseItemId('album'),
  name: 'Album',
  type: 'MusicAlbum',
  imageTags: {'Primary': 'album-art'},
);
final _missingAlbum = BaseItemDto(
  id: const BaseItemId('missing-album'),
  type: 'MusicAlbum',
  imageTags: {'Primary': 'missing-art'},
);
final _playlist = DownloadStub.fromItem(
  type: DownloadItemType.collection,
  item: BaseItemDto(id: const BaseItemId('playlist'), name: 'Playlist', type: 'Playlist'),
);

DownloadStub _track(String name, BaseItemId? albumId, {Map<String, String>? tags, String? parentImageId}) =>
    DownloadStub.fromItem(
      type: DownloadItemType.track,
      item: BaseItemDto(
        id: BaseItemId(name),
        name: name,
        type: 'Audio',
        albumId: albumId,
        imageTags: tags,
        parentPrimaryImageItemId: parentImageId,
      ),
    );

final _coverless = _track('Coverless track', _album.id);
final _anotherCoverless = _track('Another coverless track', _album.id);
final _primary = _track('Track with primary artwork', _album.id, tags: {'Primary': 'track-art'});
final _inherited = _track('Track with inherited artwork', _album.id, parentImageId: 'jellyfin-parent');
final _missing = _track('Track with unavailable album art', _missingAlbum.id);

class _Downloads extends Fake implements DownloadsService {
  final requestedAlbums = <BaseItemId>[];

  @override
  late final userDownloadedItemsProvider = Provider.family.autoDispose<List<DownloadStub>, DownloadsScreenCategory>(
    (ref, category) => switch (category) {
      DownloadsScreenCategory.tracks => [_coverless, _anotherCoverless, _primary, _inherited, _missing],
      DownloadsScreenCategory.playlists => [_playlist],
      _ => [],
    },
  );

  @override
  final itemProvider = StreamProvider.family.autoDispose<DownloadItem?, DownloadStub>(
    (ref, stub) => Stream.value(null),
  );

  @override
  late final statusProvider = Provider.family.autoDispose<DownloadItemStatus, (DownloadStub, int?)>(
    (ref, request) => DownloadItemStatus.required,
  );

  @override
  List<DownloadStub> getVisibleChildren(DownloadStub stub) => [_coverless, _primary];

  @override
  Future<DownloadStub?> getCollectionInfo({BaseItemDto? item, BaseItemId? id}) async {
    requestedAlbums.add(id!);
    final album = id == _album.id ? _album : _missingAlbum;
    return DownloadStub.fromItem(type: DownloadItemType.collection, item: album);
  }

  @override
  DownloadItem? getImageDownload({BaseItemDto? item, String? blurHash}) =>
      item?.id == _album.id ? DownloadStub.fromItem(type: DownloadItemType.image, item: _album).asItem(null) : null;
}

Future<void> _pumpDownloads(WidgetTester tester, DownloadsScreenCategory category) async {
  final settings = FinampSettings(
    downloadLocations: [],
    downloadLocationsMap: {},
    tabSortBy: {},
    tabSortOrder: {},
    homeScreenConfiguration: const FinampHomeScreenConfiguration(actions: [], sections: []),
    gridImageSize: 160,
    homeScreenImageSize: 160,
    deviceId: 'test-device',
    isOffline: true,
  );
  final container = ProviderContainer(
    overrides: [
      finampSettingsProvider.overrideWith((ref) => Stream.value(settings)),
      albumImageProvider.overrideWith((ref, request) => AlbumImageInfo.empty(request)),
    ],
  );
  addTearDown(container.dispose);
  await container.read(finampSettingsProvider.future);
  await tester.pumpWidget(
    UncontrolledProviderScope(
      container: container,
      child: MaterialApp(
        localizationsDelegates: AppLocalizations.localizationsDelegates,
        supportedLocales: AppLocalizations.supportedLocales,
        home: Scaffold(
          body: CustomScrollView(slivers: [DownloadedItemsList(type: category)]),
        ),
      ),
    ),
  );
  await tester.pumpAndSettle();
}

String? _artworkFor(WidgetTester tester, String trackName) {
  final artwork = find.descendant(of: find.widgetWithText(ListTile, trackName), matching: find.byType(AlbumImage));
  return tester.widget<AlbumImage>(artwork).item?.imageId;
}

void main() {
  late _Downloads downloads;

  setUp(() {
    downloads = _Downloads();
    GetIt.instance.registerSingleton<DownloadsService>(downloads);
  });
  tearDown(() => GetIt.instance.reset());

  testWidgets('downloaded tracks use the album only when Jellyfin supplies no image ID', (tester) async {
    await _pumpDownloads(tester, DownloadsScreenCategory.tracks);

    expect(_artworkFor(tester, _coverless.name), _album.id.raw);
    expect(_artworkFor(tester, _anotherCoverless.name), _album.id.raw);
    expect(_artworkFor(tester, _primary.name), _primary.id);
    expect(_artworkFor(tester, _inherited.name), 'jellyfin-parent');
    expect(_artworkFor(tester, _missing.name), isNull);
    expect(downloads.requestedAlbums, unorderedEquals([_album.id, _missingAlbum.id]));
  });

  testWidgets('the album cover is also used inside an expanded downloaded playlist', (tester) async {
    await _pumpDownloads(tester, DownloadsScreenCategory.playlists);
    await tester.tap(find.text('Playlist'));
    await tester.pumpAndSettle();

    expect(_artworkFor(tester, _coverless.name), _album.id.raw);
    expect(_artworkFor(tester, _primary.name), _primary.id);
  });
}
