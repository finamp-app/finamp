import 'dart:io';
import 'dart:typed_data';

import 'package:audio_service/audio_service.dart';
import 'package:finamp/components/AlbumScreen/album_screen_content.dart';
import 'package:finamp/components/finamp_section_header.dart';
import 'package:finamp/hive_registrar.g.dart';
import 'package:finamp/l10n/app_localizations.dart';
import 'package:finamp/models/finamp_models.dart';
import 'package:finamp/models/jellyfin_models.dart';
import 'package:finamp/models/locale_adapter.dart';
import 'package:finamp/models/theme_mode_adapter.dart';
import 'package:finamp/services/album_screen_provider.dart';
import 'package:finamp/services/current_track_metadata_provider.dart';
import 'package:finamp/services/downloads_service.dart';
import 'package:finamp/services/finamp_settings_helper.dart';
import 'package:finamp/services/finamp_user_helper.dart';
import 'package:finamp/services/music_player_background_task.dart';
import 'package:finamp/services/queue_service.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_tabler_icons/flutter_tabler_icons.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:get_it/get_it.dart';
import 'package:hive_ce_flutter/adapters.dart';
import 'package:rxdart/rxdart.dart';

class FixtureQueue extends Fake implements QueueService {}

class FixtureUser extends Fake implements FinampUserHelper {
  @override
  final currentUser = FinampUser(
    id: 'user',
    publicAddress: '',
    localAddress: '',
    preferLocalNetwork: false,
    isLocal: true,
    accessToken: '',
    serverId: 'server',
    currentViewId: const BaseItemId('library'),
  );
}

class FixtureDownloads extends Fake implements DownloadsService {
  @override
  final stateProvider = StreamProvider.family.autoDispose<DownloadItemState?, DownloadStub>((ref, stub) {
    return Stream.value(null);
  });

  @override
  final statusProvider = Provider.family.autoDispose<DownloadItemStatus, (DownloadStub, int?)>(
    (ref, record) => DownloadItemStatus.notNeeded,
  );
}

class FixtureAudio extends Fake implements MusicPlayerBackgroundTask {
  @override
  final mediaItem = BehaviorSubject<MediaItem?>.seeded(null);
  @override
  final playbackState = BehaviorSubject<PlaybackState>.seeded(PlaybackState());
  @override
  final fadeState = BehaviorSubject<FadeState>.seeded(FadeState(fadeVolume: 1));

  Future<void> closeStreams() async {
    await mediaItem.close();
    await playbackState.close();
    await fadeState.close();
  }
}

UserItemDataDto favoriteState() =>
    UserItemDataDto(playbackPositionTicks: 0, playCount: 0, isFavorite: false, played: false);

void main() {
  late Directory directory;
  late FinampSettings settings;
  setUp(() async {
    directory = await Directory.systemTemp.createTemp('finamp-disc-navigation-');
    Hive.init(directory.path);
    Hive.registerAdapters();
    Hive.registerAdapter(ThemeModeAdapter());
    Hive.registerAdapter(ColorAdapter());
    Hive.registerAdapter(LocaleAdapter());
    settings = FinampSettings(
      downloadLocations: [],
      downloadLocationsMap: {},
      tabSortBy: {},
      tabSortOrder: {},
      homeScreenConfiguration: const FinampHomeScreenConfiguration(actions: [], sections: []),
      gridImageSize: 160,
      homeScreenImageSize: 160,
      deviceId: 'disc-navigation-test',
    );
    final box = await Hive.openBox<FinampSettings>('FinampSettings', bytes: Uint8List(0));
    await box.put('FinampSettings', settings);
  });
  tearDown(() async {
    await Hive.close();
    await directory.delete(recursive: true);
  });

  testWidgets('disc titles can jump across a long album in either direction', (tester) async {
    tester.view.devicePixelRatio = 1;
    tester.view.physicalSize = const Size(500, 800);
    addTearDown(tester.view.resetDevicePixelRatio);
    addTearDown(tester.view.resetPhysicalSize);

    final album = BaseItemDto(
      id: const BaseItemId('album'),
      name: 'Long album',
      type: 'MusicAlbum',
      userData: favoriteState(),
      childCount: 78,
    );
    final tracks = [
      for (var disc = 1; disc <= 3; disc++)
        for (var track = 1; track <= 26; track++)
          BaseItemDto(
            id: BaseItemId('disc-$disc-track-$track'),
            name: 'Disc $disc track $track',
            type: 'Audio',
            albumId: album.id,
            parentIndexNumber: disc,
            indexNumber: track,
            userData: favoriteState(),
          ),
    ];
    final container = ProviderContainer(
      overrides: [
        finampSettingsProvider.overrideWith((ref) => Stream.value(settings)),
        getAlbumOrPlaylistTracksProvider(album).overrideWith((ref) async => (tracks, tracks)),
        currentTrackProvider.overrideWith((ref) => Stream.value(null)),
        QueueService.queueProvider.overrideWithValue(null),
      ],
    );
    GetIt.instance
      ..registerSingleton<QueueService>(FixtureQueue())
      ..registerSingleton<FinampUserHelper>(FixtureUser())
      ..registerSingleton<DownloadsService>(FixtureDownloads())
      ..registerSingleton<MusicPlayerBackgroundTask>(
        FixtureAudio(),
        dispose: (audio) => (audio as FixtureAudio).closeStreams(),
      )
      ..registerSingleton<ProviderContainer>(container);
    addTearDown(() async {
      await tester.pumpWidget(const SizedBox.shrink());
      container.dispose();
      await GetIt.instance.reset();
    });
    await container.read(finampSettingsProvider.future);
    await tester.pumpWidget(
      UncontrolledProviderScope(
        container: container,
        child: MaterialApp(
          localizationsDelegates: AppLocalizations.localizationsDelegates,
          supportedLocales: AppLocalizations.supportedLocales,
          home: Scaffold(body: AlbumScreenContent(parent: album)),
        ),
      ),
    );
    await tester.pumpAndSettle();

    expect(
      find
          .descendant(of: find.byType(FinampSectionHeader), matching: find.byIcon(TablerIcons.chevron_down))
          .hitTestable(),
      findsOneWidget,
    );
    await tester.tap(find.text('Disc 1').hitTestable());
    await tester.pumpAndSettle();
    await tester.tap(find.widgetWithText(SimpleDialogOption, 'Disc 3'));
    await tester.pumpAndSettle();

    expect(find.text('Disc 3 track 1', findRichText: true).hitTestable(), findsOneWidget);
    expect(find.text('Disc 1 track 1', findRichText: true).hitTestable(), findsNothing);

    await tester.tap(find.text('Disc 3').hitTestable());
    await tester.pumpAndSettle();
    await tester.tap(find.widgetWithText(SimpleDialogOption, 'Disc 1'));
    await tester.pumpAndSettle();

    expect(find.text('Disc 1 track 1', findRichText: true).hitTestable(), findsOneWidget);
  });
}
