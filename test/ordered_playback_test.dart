import 'dart:typed_data';

import 'package:audio_service/audio_service.dart';
import 'package:finamp/hive_registrar.g.dart';
import 'package:finamp/models/finamp_models.dart';
import 'package:finamp/models/jellyfin_models.dart';
import 'package:finamp/models/locale_adapter.dart';
import 'package:finamp/models/theme_mode_adapter.dart';
import 'package:finamp/services/downloads_service.dart';
import 'package:finamp/services/finamp_settings_helper.dart';
import 'package:finamp/services/finamp_user_helper.dart';
import 'package:finamp/services/jellyfin_api_helper.dart';
import 'package:finamp/services/music_player_background_task.dart';
import 'package:finamp/services/music_screen_provider.dart';
import 'package:finamp/services/ordered_containers.dart';
import 'package:finamp/services/playback_history_service.dart';
import 'package:finamp/services/queue_service.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:get_it/get_it.dart';
import 'package:hive_ce_flutter/adapters.dart';
import 'package:just_audio/just_audio.dart';
import 'package:rxdart/rxdart.dart';

BaseItemDto track(String id) => BaseItemDto(id: BaseItemId(id), name: id, type: 'Audio');

final collection = BaseItemDto(id: const BaseItemId('collection'), name: 'Collection', type: 'BoxSet');

/// A player which takes a while to shuffle.
class FixtureAudio extends Fake implements MusicPlayerBackgroundTask {
  bool shuffling = false;
  List<FinampQueueItem> tracks = [];
  List<int> order = [];

  @override
  Future<void> shuffle() => Future.delayed(const Duration(milliseconds: 20));
  @override
  Future<void> setShuffleMode(AudioServiceShuffleMode shuffleMode) async =>
      shuffling = shuffleMode == AudioServiceShuffleMode.all;
  @override
  SequenceState get sequenceState => SequenceState(
    sequence: [for (final track in tracks) AudioSource.uri(Uri.parse('https://example.com'), tag: track)],
    currentIndex: 0,
    shuffleIndices: order,
    shuffleModeEnabled: shuffling,
    loopMode: LoopMode.off,
  );
  @override
  List<int> get shuffleIndices => order;
  @override
  List<AudioSource> get audioSources => [];
  @override
  int? get queueIndex => 0;
  @override
  bool get paused => true;
  @override
  final playbackState = BehaviorSubject<PlaybackState>.seeded(PlaybackState());
  @override
  final mediaItem = BehaviorSubject<MediaItem?>.seeded(null);
  @override
  final queue = BehaviorSubject<List<MediaItem>>.seeded([]);
  @override
  final queueTitle = BehaviorSubject<String>.seeded('');
  @override
  Future<void> refreshPlaybackStateAndMediaNotification() async {}
  @override
  Future<void> clearFinampQueueItems() async {}
  @override
  Future<Duration?> setQueueItems(
    List<FinampQueueItem> queueItems, {
    bool preload = true,
    int? initialIndex,
    Duration? initialPosition,
    ShuffleOrder? shuffleOrder,
  }) async => null;
  @override
  Future<void> play({bool disableFade = false}) async {}
  @override
  Future<void> setRepeatMode(AudioServiceRepeatMode repeatMode) async {}
  @override
  Future<void> setSpeed(double speed) async {}
}

class FixtureApi extends Fake implements JellyfinApiHelper {
  /// The result of the next requests for the tracks of a collection.
  List<BaseItemDto>? Function() loadTracks = () => throw UnimplementedError();

  List<BaseItemDto> albumTracks = [];

  @override
  dynamic noSuchMethod(Invocation invocation) {
    if (invocation.memberName != #getItems) return super.noSuchMethod(invocation);
    final item = invocation.namedArguments[#parentItem] as BaseItemDto;
    return Future<List<BaseItemDto>?>.delayed(const Duration(milliseconds: 20), () {
      if (item.type == 'MusicAlbum') return albumTracks;
      return invocation.namedArguments[#recursive] == true ? loadTracks() : [];
    });
  }
}

class FixtureUser extends Fake implements FinampUserHelper {
  @override
  FinampUser? get currentUser => null;
}

class FixtureDownloads extends Fake implements DownloadsService {}

class FixtureHistory extends Fake implements PlaybackHistoryService {}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  late FixtureApi api;
  late FixtureAudio audio;
  late ProviderContainer providers;

  List<String>? storedTracks(String id) => Hive.box<OrderedContainer>(OrderedContainers.boxName).get(id)?.trackIds;

  setUp(() async {
    if (!Hive.isAdapterRegistered(28)) {
      Hive.registerAdapters();
      Hive.registerAdapter(ThemeModeAdapter());
      Hive.registerAdapter(ColorAdapter());
      Hive.registerAdapter(LocaleAdapter());
    }
    final settings = await Hive.openBox<FinampSettings>('FinampSettings', bytes: Uint8List(0));
    await settings.put(
      'FinampSettings',
      FinampSettings(
        downloadLocations: [],
        downloadLocationsMap: {},
        tabSortBy: {},
        tabSortOrder: {},
        homeScreenConfiguration: const FinampHomeScreenConfiguration(actions: [], sections: []),
        gridImageSize: 160,
        homeScreenImageSize: 160,
        deviceId: 'ordered-playback-fixture',
      ),
    );
    FinampSetters.setEnableOrderedShuffle(true);
    FinampSetters.setReportQueueToServer(false);
    FinampSetters.setEnablePlayon(false);
    FinampSetters.setAutoExpandPlayerScreen(false);
    await Hive.openBox<OrderedContainer>(OrderedContainers.boxName, bytes: Uint8List(0));
    await Hive.openBox<FinampStorableQueueInfo>('Queues', bytes: Uint8List(0));

    providers = ProviderContainer();
    // Like in the app, the settings are already loaded and stay alive.
    providers.listen(finampSettingsProvider, (_, _) {});
    await providers.read(finampSettingsProvider.future);
    GetIt.instance
      ..registerSingleton<ProviderContainer>(providers)
      ..registerSingleton<JellyfinApiHelper>(api = FixtureApi())
      ..registerSingleton<MusicPlayerBackgroundTask>(audio = FixtureAudio())
      ..registerSingleton<FinampUserHelper>(FixtureUser())
      ..registerSingleton<DownloadsService>(FixtureDownloads())
      ..registerSingleton<PlaybackHistoryService>(FixtureHistory());
  });

  tearDown(() async {
    await GetIt.instance.reset();
    providers.dispose();
    await Hive.close();
  });

  group("marked containers", () {
    test("loading a collection catches up if its tracks couldn't be loaded before", () async {
      await OrderedContainers.setOrdered(collection, true);
      expect(OrderedContainers.isOrdered(collection.id), isTrue);
      expect(storedTracks('collection'), isNull);

      api.loadTracks = () => [track('b'), track('a')];
      await providers.read(
        getJellyfinCollectionProvider(collection, SortAndFilterConfiguration.defaultForItem(collection)).future,
      );
      await Future<void>.delayed(const Duration(milliseconds: 50));
      expect(storedTracks('collection'), ['b', 'a']);
    });

    test("marking an album stores its tracks", () async {
      final album = BaseItemDto(id: const BaseItemId('album'), name: 'Album', type: 'MusicAlbum');
      api.albumTracks = [track('b'), track('a')];
      await OrderedContainers.setOrdered(album, true);
      expect(storedTracks('album'), ['b', 'a']);

      await OrderedContainers.setOrdered(album, false);
      expect(OrderedContainers.isOrdered(album.id), isFalse);
    });

    test("loading an unmarked collection doesn't request its tracks", () async {
      var requested = false;
      api.loadTracks = () {
        requested = true;
        return [];
      };
      OrderedContainers.refreshCollection(collection);
      await Future<void>.delayed(const Duration(milliseconds: 50));
      expect(requested, isFalse);
    });

    test("an empty track list doesn't replace a stored order", () async {
      api.loadTracks = () => [track('a')];
      await OrderedContainers.setOrdered(collection, true);
      await OrderedContainers.updateTracks(collection.id, []);
      expect(storedTracks('collection'), ['a']);
    });

    test("a stored order is kept while offline", () async {
      api.loadTracks = () => [track('a'), track('b')];
      await OrderedContainers.setOrdered(collection, true);
      FinampSetters.setIsOffline(true);
      await OrderedContainers.updateTracks(collection.id, [track('b')]);
      expect(storedTracks('collection'), ['a', 'b']);
    });
  });

  group("playback order", () {
    QueueService createQueueService() => GetIt.instance.registerSingleton<QueueService>(QueueService());

    Future<FinampPlaybackOrder> startShuffled(QueueService queueService, String sourceId) async {
      // The fixtures can't create playable items, but the order is still chosen and applied.
      await queueService.startPlayback(
        items: [track('a'), track('b')],
        source: QueueItemSource.rawId(
          type: QueueItemSourceType.album,
          name: const QueueItemSourceName(type: QueueItemSourceNameType.preTranslated, pretranslatedName: 'Source'),
          id: sourceId,
        ),
        order: FinampPlaybackOrder.shuffled,
      );
      return queueService.playbackOrder;
    }

    test("shuffling a marked item on its own uses normal shuffle", () async {
      final queueService = createQueueService();
      FinampSetters.setShuffleActionMode(ShuffleActionMode.strict);
      api.loadTracks = () => [track('a'), track('b')];
      await OrderedContainers.setOrdered(collection, true);

      expect(await startShuffled(queueService, 'collection'), FinampPlaybackOrder.shuffled);
      expect(await startShuffled(queueService, 'other'), FinampPlaybackOrder.strictOrdered);
    });

    test("the player follows the last of several quick changes", () async {
      final queueService = createQueueService();
      for (final taps in [1, 2, 3, 4, 5]) {
        await queueService.setPlaybackOrder(FinampPlaybackOrder.linear);
        await Future.wait([for (var i = 0; i < taps; i++) queueService.togglePlaybackOrder()]);
        expect(audio.shuffling, queueService.playbackOrder.isShuffled, reason: "after $taps taps");
      }
    });

    test("switching to an ordered mode only skips tracks that came before the current one", () async {
      final queueService = createQueueService();
      await Hive.box<OrderedContainer>(
        OrderedContainers.boxName,
      ).put('album', OrderedContainer(markedAt: DateTime(2027), trackIds: ['0', '1', '2', '3']));
      await queueService.setPlaybackOrder(FinampPlaybackOrder.strictOrdered);
      audio.tracks = [
        for (var i = 0; i < 4; i++)
          FinampQueueItem(
            item: MediaItem(id: '$i', title: '$i', extras: {'itemJson': track('$i').toJson()}),
            source: QueueItemSource.fromBaseItem(track('$i')),
          ),
      ];

      List<int> shuffle(List<int> previousOrder, {required bool wasShuffled}) {
        audio.shuffling = wasShuffled;
        final shuffleOrder = NextUpShuffleOrder(queueService: queueService)..indices = previousOrder;
        shuffleOrder.shuffle(initialIndex: 2);
        return shuffleOrder.indices;
      }

      expect(shuffle([0, 1, 2, 3], wasShuffled: false), [0, 1, 2, 3]);
      // Coming from normal shuffle, nothing has been played before the current track.
      expect(shuffle([2, 0, 3, 1], wasShuffled: true), [2, 3, 0, 1]);
      expect(shuffle([1, 2, 0, 3], wasShuffled: true), [1, 2, 3, 0]);
    });
  });
}
