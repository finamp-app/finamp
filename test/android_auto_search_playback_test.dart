import 'dart:io';
import 'dart:typed_data';

import 'package:finamp/hive_registrar.g.dart';
import 'package:finamp/models/finamp_models.dart';
import 'package:finamp/models/jellyfin_models.dart';
import 'package:finamp/models/locale_adapter.dart';
import 'package:finamp/models/theme_mode_adapter.dart';
import 'package:finamp/services/android_auto_helper.dart';
import 'package:finamp/services/audio_service_helper.dart';
import 'package:finamp/services/downloads_service.dart';
import 'package:finamp/services/finamp_user_helper.dart';
import 'package:finamp/services/jellyfin_api_helper.dart';
import 'package:finamp/services/queue_service.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:get_it/get_it.dart';
import 'package:hive_ce_flutter/adapters.dart';

final _library = BaseItemDto(id: const BaseItemId('library'), name: 'Music', type: 'CollectionFolder');
final _selectedTrack = BaseItemDto(
  id: const BaseItemId('selected'),
  name: 'Selected song',
  type: 'Audio',
  parentId: const BaseItemId('album'),
);
final _unrelatedTrack = BaseItemDto(id: const BaseItemId('other-library-track'), name: 'Unrelated song', type: 'Audio');

class _User extends Fake implements FinampUserHelper {
  @override
  final currentUser = FinampUser(
    id: 'user',
    publicAddress: '',
    localAddress: '',
    preferLocalNetwork: false,
    isLocal: true,
    accessToken: '',
    serverId: 'server',
    currentViewId: _library.id,
    views: {_library.id: _library},
  );
}

class _Jellyfin extends Fake implements JellyfinApiHelper {
  @override
  Future<BaseItemDto> getItemById(BaseItemId itemId) async {
    expect(itemId, _selectedTrack.id);
    return _selectedTrack;
  }

  @override
  Future<List<BaseItemDto>?> getInstantMix(BaseItemDto parentItem, {int? limit}) async => [_unrelatedTrack];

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
  }) async {
    if (parentItem?.id == _library.id && searchTerm == _selectedTrack.name) return [_selectedTrack];
    return [];
  }
}

class _Downloads extends Fake implements DownloadsService {
  bool hasSelectedTrack = true;

  @override
  DownloadItem? getTrackDownload({BaseItemDto? item, BaseItemId? id}) =>
      hasSelectedTrack && id == _selectedTrack.id ? _DownloadedTrack() : null;

  @override
  Future<DownloadStub?> getCollectionInfo({BaseItemDto? item, BaseItemId? id}) async => null;
}

class _DownloadedTrack extends Fake implements DownloadItem {
  @override
  BaseItemDto get baseItem => _selectedTrack;
}

class _Queue extends Fake implements QueueService {
  List<BaseItemId>? queuedIds;
  QueueItemSourceType? sourceType;

  @override
  Future<void> startPlayback({
    required List<BaseItemDto> items,
    required QueueItemSource source,
    QueueItemSource? customTrackSource,
    FinampPlaybackOrder? order,
    int? startingIndex,
    bool skipRadioCacheInvalidation = false,
  }) async {
    queuedIds = items.map((item) => item.id).toList();
    sourceType = source.type;
  }
}

void main() {
  late Directory directory;
  late Box<FinampSettings> settingsBox;
  late _Downloads downloads;
  late _Queue queue;
  late AndroidAutoHelper helper;

  Future<void> setOffline({required bool offline}) => settingsBox.put(
    'FinampSettings',
    FinampSettings(
      downloadLocations: [],
      downloadLocationsMap: {},
      tabSortBy: {},
      tabSortOrder: {},
      homeScreenConfiguration: const FinampHomeScreenConfiguration(actions: [], sections: []),
      gridImageSize: 160,
      homeScreenImageSize: 160,
      deviceId: 'android-auto-search-test',
      isOffline: offline,
    ),
  );

  final songResult = MediaItemId(
    contentType: ContentType.tracks,
    parentType: MediaItemParentType.collection,
    itemId: _selectedTrack.id,
    parentId: _selectedTrack.parentId,
  );

  setUp(() async {
    directory = await Directory.systemTemp.createTemp('finamp-android-auto-search-');
    Hive.init(directory.path);
    if (!Hive.isAdapterRegistered(28)) {
      Hive.registerAdapters();
      Hive.registerAdapter(ThemeModeAdapter());
      Hive.registerAdapter(ColorAdapter());
      Hive.registerAdapter(LocaleAdapter());
    }
    settingsBox = await Hive.openBox<FinampSettings>('FinampSettings', bytes: Uint8List(0));
    await setOffline(offline: false);

    downloads = _Downloads();
    queue = _Queue();
    GetIt.instance
      ..registerSingleton<DownloadsService>(downloads)
      ..registerSingleton<FinampUserHelper>(_User())
      ..registerSingleton<JellyfinApiHelper>(_Jellyfin())
      ..registerSingleton<QueueService>(queue)
      ..registerSingleton<AudioServiceHelper>(AudioServiceHelper());
    helper = AndroidAutoHelper();
  });

  tearDown(() async {
    await GetIt.instance.reset();
    await Hive.close();
    await directory.delete(recursive: true);
  });

  test('tapping an online song result queues that exact song', () async {
    await helper.playFromMediaId(songResult);

    expect(queue.queuedIds, [_selectedTrack.id]);
    expect(queue.sourceType, QueueItemSourceType.track);
  });

  test('tapping an offline song result plays the download by ID', () async {
    await setOffline(offline: true);

    await helper.playFromMediaId(songResult);

    expect(queue.queuedIds, [_selectedTrack.id]);
    expect(queue.sourceType, QueueItemSourceType.track);
  });

  test('a removed offline download leaves the existing queue alone', () async {
    await setOffline(offline: true);
    downloads.hasSelectedTrack = false;
    queue.queuedIds = [_unrelatedTrack.id];

    await helper.playFromMediaId(songResult);

    expect(queue.queuedIds, [_unrelatedTrack.id]);
    expect(queue.sourceType, isNull);
  });

  test('a voice search queues the matching song from the active library', () async {
    await helper.playFromSearch(AndroidAutoSearchQuery(_selectedTrack.name!, null));

    expect(queue.queuedIds, [_selectedTrack.id]);
    expect(queue.sourceType, QueueItemSourceType.track);
  });

  test('an explicit online instant mix still queues the server mix', () async {
    await helper.playFromMediaId(
      MediaItemId(
        contentType: ContentType.tracks,
        parentType: MediaItemParentType.instantMix,
        itemId: _selectedTrack.id,
      ),
    );

    expect(queue.queuedIds, [_unrelatedTrack.id]);
    expect(queue.sourceType, QueueItemSourceType.trackMix);
  });
}
