import 'package:finamp/models/finamp_models.dart';
import 'package:finamp/models/jellyfin_models.dart';
import 'package:finamp/models/music_models.dart';
import 'package:finamp/services/album_screen_provider.dart';
import 'package:finamp/services/downloads_service.dart';
import 'package:finamp/services/finamp_settings_helper.dart';
import 'package:finamp/services/jellyfin_api_helper.dart';
import 'package:finamp/services/music_providers.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:get_it/get_it.dart';

final playlist = BaseItemDto(id: const BaseItemId('playlist'), name: 'Mixed playlist', type: 'Playlist');
final firstSong = BaseItemDto(
  id: const BaseItemId('first-song'),
  name: 'First song',
  type: 'Audio',
  playlistItemId: 'entry-1',
);
final secondSong = BaseItemDto(
  id: const BaseItemId('second-song'),
  name: 'Second song',
  type: 'Audio',
  playlistItemId: 'entry-3',
);
final video = BaseItemDto(id: const BaseItemId('video'), name: 'Movie', type: 'Movie', playlistItemId: 'entry-2');

class PlaylistApi extends Fake implements JellyfinApiHelper {
  PlaylistApi(this.items);

  final List<BaseItemDto> items;

  @override
  dynamic noSuchMethod(Invocation invocation) {
    if (invocation.memberName == #getItems) return Future<List<BaseItemDto>?>.value(items);
    return super.noSuchMethod(invocation);
  }
}

class PlaylistDownloads extends Fake implements DownloadsService {
  @override
  Future<List<BaseItemDto>> getCollectionTracks(
    BaseItemDto item, {
    bool playable = true,
    BaseItemId? genreFilter,
    bool onlyFavorites = false,
  }) async => playable ? [video, secondSong] : [firstSong, video, secondSong];
}

Future<ProviderContainer> playlistContainer(List<BaseItemDto> items, {bool offline = false}) async {
  GetIt.instance
    ..registerSingleton<JellyfinApiHelper>(PlaylistApi(items))
    ..registerSingleton<DownloadsService>(PlaylistDownloads());
  final settings = FinampSettings(
    downloadLocations: [],
    downloadLocationsMap: {},
    tabSortBy: {},
    tabSortOrder: {},
    homeScreenConfiguration: const FinampHomeScreenConfiguration(actions: [], sections: []),
    gridImageSize: 160,
    homeScreenImageSize: 160,
    deviceId: 'mixed-playlist-test',
    isOffline: offline,
  );
  final container = ProviderContainer(
    overrides: [finampSettingsProvider.overrideWith((ref) => Stream.value(settings))],
  );
  GetIt.instance.registerSingleton<ProviderContainer>(container);
  addTearDown(container.dispose);
  await container.read(finampSettingsProvider.future);
  return container;
}

void main() {
  tearDown(() => GetIt.instance.reset());

  test('mixed playlist playback keeps audio order, repeated tracks, and selected offset', () async {
    final repeatedSong = BaseItemDto(id: firstSong.id, name: firstSong.name, type: 'Audio', playlistItemId: 'entry-4');
    final entries = [firstSong, video, secondSong, repeatedSong];
    final container = await playlistContainer(entries);

    final (allEntries, _) = await container.read(getAlbumOrPlaylistTracksProvider(playlist).future);
    expect(allEntries, entries);

    final slice = await container.read(
      getPlayableSliceProvider(item: Playlist.fromItem(playlist), startingOffset: 1).future,
    );
    final resolved = await slice.resolve();
    expect(resolved.items.map((item) => item.playlistItemId), ['entry-1', 'entry-3', 'entry-4']);
    expect(resolved.items[resolved.startingIndex], secondSong);
  });

  test('a video-only playlist supplies no replacement tracks', () async {
    final container = await playlistContainer([video]);
    final slice = await container.read(
      getPlayableSliceProvider(item: Playlist.fromItem(playlist), startingOffset: 0).future,
    );
    expect((await slice.resolve()).items, isEmpty);
  });

  test('offline playback still requires the audio entry to be downloaded', () async {
    final container = await playlistContainer([], offline: true);
    final (allEntries, playableEntries) = await container.read(getAlbumOrPlaylistTracksProvider(playlist).future);
    expect(allEntries, [firstSong, video, secondSong]);
    expect(playableEntries, [secondSong]);
  });
}
