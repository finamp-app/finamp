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

class _User extends Fake implements FinampUserHelper {}

class _Api extends Fake implements JellyfinApiHelper {}

class _Storage extends Fake implements PersistentStorage {
  @override
  Future<void> initialize() async {}
}

DownloadItem _track(
  String id, {
  String? requestedLocation,
  String? fileLocation,
  DownloadItemState state = DownloadItemState.notDownloaded,
}) {
  final item = DownloadStub.fromItem(
    item: BaseItemDto(id: BaseItemId(id), name: id, type: 'Audio'),
    type: DownloadItemType.track,
  ).asItem(null);
  item.userTranscodingProfile = requestedLocation == null
      ? null
      : DownloadProfile(downloadLocationId: requestedLocation);
  item.fileTranscodingProfile = fileLocation == null ? null : DownloadProfile(downloadLocationId: fileLocation);
  item.path = fileLocation == null ? null : '$id.mp3';
  item.state = state;
  return item;
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  test('only requests or remaining files in the selected location block its removal', () async {
    final configuration = File('.dart_tool/package_config.json').absolute;
    final decoded = jsonDecode(await configuration.readAsString()) as Map<String, dynamic>;
    final packages = (decoded['packages'] as List<dynamic>).cast<Map<String, dynamic>>();
    final isarPackage = packages.singleWhere((package) => package['name'] == 'isar_flutter_libs');
    final packageRoot = configuration.uri.resolve(isarPackage['rootUri'] as String);
    final library = Platform.isMacOS ? 'macos/libisar.dylib' : 'linux/libisar.so';
    await Isar.initializeIsarCore(libraries: {Abi.current(): packageRoot.resolve(library).toFilePath()});
    final directory = await Directory.systemTemp.createTemp('finamp-download-location-');
    addTearDown(() => directory.delete(recursive: true));

    debugDefaultTargetPlatformOverride = Platform.isMacOS ? TargetPlatform.macOS : TargetPlatform.linux;
    addTearDown(() => debugDefaultTargetPlatformOverride = null);
    FileDownloader(persistentStorage: _Storage());
    Hive.init(directory.path);
    Hive.registerAdapters();
    Hive.registerAdapter(ThemeModeAdapter());
    Hive.registerAdapter(ColorAdapter());
    Hive.registerAdapter(LocaleAdapter());
    addTearDown(Hive.close);
    final settings = await Hive.openBox<FinampSettings>('FinampSettings');
    final selected = DownloadLocation(
      name: 'Selected',
      relativePath: directory.path,
      id: 'selected',
      baseDirectory: DownloadLocationType.custom,
    );
    await selected.updateCurrentPath();
    await File.fromUri(directory.uri.resolve('selected-file.mp3')).writeAsString('fixture');
    await settings.put(
      'FinampSettings',
      FinampSettings(
        downloadLocations: [],
        downloadLocationsMap: {'selected': selected},
        tabSortBy: {},
        tabSortOrder: {},
        homeScreenConfiguration: const FinampHomeScreenConfiguration(actions: [], sections: []),
        gridImageSize: 160,
        homeScreenImageSize: 160,
        deviceId: 'download-location-test',
        isOffline: true,
      ),
    );

    final database = await Isar.open([DownloadItemSchema, IsarTaskDataSchema], directory: directory.path);
    addTearDown(database.close);
    GetIt.instance
      ..registerSingleton<Isar>(database)
      ..registerSingleton<FinampUserHelper>(_User())
      ..registerSingleton<JellyfinApiHelper>(_Api());
    addTearDown(GetIt.instance.reset);
    final service = DownloadsService();
    database.writeTxnSync(
      () => database.downloadItems.putAllSync([
        _track('selected-request', requestedLocation: 'selected'),
        _track('selected-file', fileLocation: 'selected', state: DownloadItemState.complete),
        _track('active-download', fileLocation: 'selected', state: DownloadItemState.downloading),
        _track('missing-file', fileLocation: 'selected', state: DownloadItemState.failed),
        _track('old-file-record', fileLocation: 'selected'),
        _track('other-file', fileLocation: 'other', state: DownloadItemState.complete),
        _track('metadata-only'),
      ]),
    );

    expect(service.getDownloadsForLocation('selected', false).map((item) => item.id), ['selected-request']);
    expect(
      service.getDownloadsForLocation('selected', true).map((item) => item.id),
      unorderedEquals(['selected-request', 'selected-file', 'active-download']),
    );
    expect(service.getDownloadsForLocation('empty', true), isEmpty);
  }, skip: !(Platform.isMacOS || (Platform.isLinux && Abi.current() == Abi.linuxX64)));
}
