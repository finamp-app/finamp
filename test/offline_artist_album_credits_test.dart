import 'dart:convert';
import 'dart:ffi';
import 'dart:io';

import 'package:background_downloader/background_downloader.dart';
import 'package:finamp/hive_registrar.g.dart';
import 'package:finamp/models/finamp_models.dart';
import 'package:finamp/models/jellyfin_models.dart';
import 'package:finamp/models/locale_adapter.dart';
import 'package:finamp/models/theme_mode_adapter.dart';
import 'package:finamp/services/downloads_service.dart';
import 'package:finamp/services/downloads_service_backend.dart';
import 'package:finamp/services/finamp_user_helper.dart';
import 'package:finamp/services/jellyfin_api_helper.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:get_it/get_it.dart';
import 'package:hive_ce_flutter/adapters.dart';
import 'package:isar/isar.dart';

import 'artist_screen_loading_test.dart' show settings;

class _User extends Fake implements FinampUserHelper {}

class _Api extends Fake implements JellyfinApiHelper {}

class _MemoryDownloadStorage extends Fake implements PersistentStorage {
  @override
  Future<void> initialize() async {}

  @override
  Future<void> removePausedTask(String? taskId) async {}

  @override
  Future<void> removeResumeData(String? taskId) async {}
}

const _artistId = BaseItemId('album-artist');
const _library = BaseItemId('selected-library');
final _artist = BaseItemDto(id: _artistId, name: 'Artist', type: 'MusicArtist');
final _albumCredit = NameIdPair(id: _artistId, name: 'Artist');
final _otherCredit = NameIdPair(id: const BaseItemId('other-artist'), name: 'Other artist');

DownloadItem _album(String id, {List<NameIdPair>? albumArtists, BaseItemId library = _library}) {
  final item = BaseItemDto(
    id: BaseItemId(id),
    type: 'MusicAlbum',
    albumArtists: albumArtists,
    // The same artist can still perform on an album credited to someone else.
    artistItems: [_albumCredit],
  );
  return DownloadStub.fromItem(type: DownloadItemType.collection, item: item).asItem(null)..viewId = library;
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  final abi = Abi.current();
  final nativePluginPath = switch (abi) {
    Abi.macosArm64 || Abi.macosX64 => 'macos/libisar.dylib',
    Abi.linuxX64 => 'linux/libisar.so',
    Abi.windowsX64 => 'windows/isar.dll',
    _ => null,
  };

  test('downloaded artist albums use stored album credits when their graph links are missing', () async {
    final packageConfig = File('.dart_tool/package_config.json').absolute;
    final configJson = jsonDecode(await packageConfig.readAsString()) as Map<String, dynamic>;
    final packages = (configJson['packages'] as List<dynamic>).cast<Map<String, dynamic>>();
    final isarPlugin = packages.singleWhere((package) => package['name'] == 'isar_flutter_libs');
    final pluginRoot = packageConfig.uri.resolve(isarPlugin['rootUri'] as String);
    await Isar.initializeIsarCore(libraries: {abi: pluginRoot.resolve(nativePluginPath!).toFilePath()});
    final temp = await Directory.systemTemp.createTemp('finamp-album-credits-');
    addTearDown(() => temp.delete(recursive: true));
    final isar = Isar.openSync([DownloadItemSchema, IsarTaskDataSchema], directory: temp.path);
    addTearDown(isar.close);

    Hive.init(temp.path);
    Hive.registerAdapters();
    Hive.registerAdapter(ThemeModeAdapter());
    Hive.registerAdapter(ColorAdapter());
    Hive.registerAdapter(LocaleAdapter());
    final config = await Hive.openBox<FinampSettings>('FinampSettings', bytes: Uint8List(0));
    addTearDown(Hive.close);
    await config.put('FinampSettings', settings(showTracks: false)..isOffline = true);

    debugDefaultTargetPlatformOverride = TargetPlatform.linux;
    addTearDown(() => debugDefaultTargetPlatformOverride = null);
    final downloader = FileDownloader(persistentStorage: _MemoryDownloadStorage());
    await downloader.ready;
    addTearDown(downloader.downloaderForTesting.destroy);
    GetIt.instance.registerSingleton<Isar>(isar);
    GetIt.instance.registerSingleton<FinampUserHelper>(_User());
    GetIt.instance.registerSingleton<JellyfinApiHelper>(_Api());
    addTearDown(() => GetIt.instance.reset());

    final artist = DownloadStub.fromItem(type: DownloadItemType.collection, item: _artist).asItem(null);
    final unlinked = _album('album-with-no-link', albumArtists: [_albumCredit]);
    final legacy = _album('album-with-only-a-link');
    final performing = _album('album-with-stale-link', albumArtists: [_otherCredit]);
    final otherLibrary = _album(
      'album-in-another-library',
      albumArtists: [_albumCredit],
      library: const BaseItemId('other'),
    );
    isar.writeTxnSync(() {
      isar.downloadItems.putAllSync([artist, unlinked, legacy, performing, otherLibrary]);
      for (final album in [legacy, performing]) {
        album.info.add(artist);
        album.info.saveSync();
      }
    });

    final albums = await DownloadsService().getAllCollections(
      relatedTo: _artist,
      artistType: ArtistType.albumArtist,
      includeItemTypes: [BaseItemDtoType.album],
      viewFilter: _library,
      nullableViewFilters: false,
    );

    expect(albums.map((album) => album.id), unorderedEquals([unlinked.id, legacy.id]));
  }, skip: nativePluginPath == null ? 'The bundled Isar library does not support $abi.' : false);
}
