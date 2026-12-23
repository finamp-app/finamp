import 'dart:io';
import 'dart:typed_data';

import 'package:finamp/hive_registrar.g.dart';
import 'package:finamp/l10n/app_localizations.dart';
import 'package:finamp/l10n/app_localizations_en.dart';
import 'package:finamp/menus/components/speed_menu.dart';
import 'package:finamp/models/finamp_models.dart';
import 'package:finamp/models/locale_adapter.dart';
import 'package:finamp/models/theme_mode_adapter.dart';
import 'package:finamp/services/finamp_settings_helper.dart';
import 'package:finamp/services/queue_service.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:get_it/get_it.dart';
import 'package:hive_ce_flutter/adapters.dart';

class _QueueService extends Fake implements QueueService {}

void main() {
  late Directory directory;
  late ProviderContainer container;
  final pitchSyncLabel = AppLocalizationsEn().syncPlaybackSpeedAndPitchLabel;

  setUp(() async {
    directory = await Directory.systemTemp.createTemp('finamp-speed-menu-');
    Hive.init(directory.path);
    if (!Hive.isAdapterRegistered(28)) {
      Hive.registerAdapters();
      Hive.registerAdapter(ThemeModeAdapter());
      Hive.registerAdapter(ColorAdapter());
      Hive.registerAdapter(LocaleAdapter());
    }
    final box = await Hive.openBox<FinampSettings>('FinampSettings', bytes: Uint8List(0));
    await box.put(
      'FinampSettings',
      FinampSettings(
        downloadLocations: [],
        downloadLocationsMap: {},
        tabSortBy: {},
        tabSortOrder: {},
        homeScreenConfiguration: const FinampHomeScreenConfiguration(actions: [], sections: []),
        gridImageSize: 160,
        homeScreenImageSize: 160,
        deviceId: 'speed-menu-test',
        syncPlaybackSpeedAndPitch: true,
      ),
    );
    container = ProviderContainer();
    await container.read(finampSettingsProvider.future);
    GetIt.instance.registerSingleton<QueueService>(_QueueService());
  });

  tearDown(() async {
    container.dispose();
    await GetIt.instance.reset();
    await Hive.close();
    await directory.delete(recursive: true);
  });

  Future<void> pumpSpeedMenu(WidgetTester tester) async {
    await tester.pumpWidget(
      UncontrolledProviderScope(
        container: container,
        child: const MaterialApp(
          localizationsDelegates: AppLocalizations.localizationsDelegates,
          supportedLocales: AppLocalizations.supportedLocales,
          home: Scaffold(
            body: Center(
              child: SizedBox(width: 400, child: SpeedMenu(iconColor: Colors.blue)),
            ),
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();
  }

  testWidgets('offers speed adjustment without a pitch sync control on Darwin', (tester) async {
    await pumpSpeedMenu(tester);

    expect(find.byType(Slider), findsOneWidget);
    expect(find.text(pitchSyncLabel), findsNothing);
  }, variant: const TargetPlatformVariant({TargetPlatform.iOS, TargetPlatform.macOS}));

  testWidgets('offers pitch sync with speed adjustment on supported platforms', (tester) async {
    await pumpSpeedMenu(tester);

    expect(find.byType(Slider), findsOneWidget);
    expect(find.text(pitchSyncLabel), findsOneWidget);
  }, variant: const TargetPlatformVariant({TargetPlatform.android, TargetPlatform.linux, TargetPlatform.windows}));
}
