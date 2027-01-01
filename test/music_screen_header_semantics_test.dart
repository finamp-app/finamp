import 'dart:io';
import 'dart:typed_data';
import 'dart:ui' show SemanticsAction;

import 'package:finamp/components/HomeScreen/finamp_music_screen_header.dart';
import 'package:finamp/hive_registrar.g.dart';
import 'package:finamp/l10n/app_localizations.dart';
import 'package:finamp/models/finamp_models.dart';
import 'package:finamp/models/locale_adapter.dart';
import 'package:finamp/models/theme_mode_adapter.dart';
import 'package:finamp/services/finamp_settings_helper.dart';
import 'package:finamp/services/finamp_user_helper.dart';
import 'package:finamp/services/jellyfin_api_helper.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:get_it/get_it.dart';
import 'package:hive_ce_flutter/adapters.dart';

class FixtureUser extends Fake implements FinampUserHelper {
  @override
  FinampUser? get currentUser => null;
}

class FixtureApi extends Fake implements JellyfinApiHelper {}

class HeaderHarness extends StatefulWidget {
  const HeaderHarness({super.key});

  @override
  State<HeaderHarness> createState() => _HeaderHarnessState();
}

class _HeaderHarnessState extends State<HeaderHarness> with SingleTickerProviderStateMixin {
  late final TabController tabController = TabController(length: 1, vsync: this);
  final TextEditingController textEditingController = TextEditingController();

  @override
  void dispose() {
    tabController.dispose();
    textEditingController.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      appBar: FinampMusicScreenHeader(
        singleTabConfig: null,
        sortedTabs: const [ContentType.playlists],
        tabController: tabController,
        textEditingController: textEditingController,
        isSearching: false,
        refreshTab: () {},
      ),
      body: const SizedBox.shrink(),
    );
  }
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  late Directory directory;

  setUp(() async {
    directory = await Directory.systemTemp.createTemp('finamp-header-semantics-test-');
    Hive.init(directory.path);
    if (!Hive.isAdapterRegistered(28)) {
      Hive.registerAdapters();
      Hive.registerAdapter(ThemeModeAdapter());
      Hive.registerAdapter(ColorAdapter());
      Hive.registerAdapter(LocaleAdapter());
    }
    await Hive.openBox<FinampSettings>('FinampSettings', bytes: Uint8List(0));
    await GetIt.instance.reset();
    GetIt.instance.registerSingleton<FinampUserHelper>(FixtureUser());
    GetIt.instance.registerSingleton<JellyfinApiHelper>(FixtureApi());
  });

  tearDown(() async {
    await GetIt.instance.reset();
    await Hive.close();
    await directory.delete(recursive: true);
  });

  testWidgets('music screen header controls have accessible labels', (tester) async {
    tester.view.physicalSize = const Size(1000, 1600);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);

    final settings = FinampSettings(
      downloadLocations: [],
      downloadLocationsMap: {},
      tabSortBy: {},
      tabSortOrder: {},
      homeScreenConfiguration: const FinampHomeScreenConfiguration(actions: [], sections: []),
      gridImageSize: 160,
      homeScreenImageSize: 160,
      deviceId: 'music-header-semantics-test',
      isOffline: true,
      showQuickActionsBanner: true,
    );
    await Hive.box<FinampSettings>('FinampSettings').put('FinampSettings', settings);

    final container = ProviderContainer(
      overrides: [
        finampSettingsProvider.overrideWith((ref) => Stream.value(settings)),
        isDownloadingOrSyncingPollingProvider.overrideWith((ref) => false),
      ],
    );
    addTearDown(container.dispose);
    await container.read(finampSettingsProvider.future);

    await tester.pumpWidget(
      UncontrolledProviderScope(
        container: container,
        child: MaterialApp(
          locale: const Locale('en'),
          localizationsDelegates: AppLocalizations.localizationsDelegates,
          supportedLocales: AppLocalizations.supportedLocales,
          home: const HeaderHarness(),
        ),
      ),
    );
    await tester.pumpAndSettle();

    final menuButton = find.bySemanticsLabel('Menu');
    expect(menuButton, findsOneWidget);
    final menuSemantics = tester.getSemantics(menuButton).getSemanticsData();
    expect(menuSemantics.flagsCollection.isButton, isTrue);
    expect(menuSemantics.hasAction(SemanticsAction.tap), isTrue);
    expect(find.bySemanticsLabel('Close'), findsOneWidget);
  });
}
