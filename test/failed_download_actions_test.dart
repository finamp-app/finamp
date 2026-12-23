import 'dart:async';

import 'package:finamp/components/DownloadsScreen/downloads_overview.dart';
import 'package:finamp/l10n/app_localizations.dart';
import 'package:finamp/models/finamp_models.dart';
import 'package:finamp/models/jellyfin_models.dart';
import 'package:finamp/screens/active_downloads_screen.dart';
import 'package:finamp/services/downloads_service.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:get_it/get_it.dart';

DownloadStub _track(String id, String name) => DownloadStub.fromItem(
  type: DownloadItemType.track,
  item: BaseItemDto(id: BaseItemId(id), name: name, type: 'Audio'),
);

class _Downloads extends Fake implements DownloadsService {
  final directlyRequested = _track('direct', 'My missing track');
  final fromPlaylist = _track('incidental', 'A playlist track');
  final attempts = _track('active', 'Still downloading');
  final deletions = <DownloadStub>[];

  @override
  Map<DownloadItemState, int> get downloadStatuses => {DownloadItemState.failed: 1, DownloadItemState.syncFailed: 1};

  @override
  Stream<Map<DownloadItemState, int>> get downloadStatusesStream => const Stream.empty();

  @override
  Map<String, int> get downloadCounts => {};

  @override
  Stream<Map<String, int>> get downloadCountsStream => const Stream.empty();

  @override
  bool get serverMissingBlurhash => false;

  @override
  void updateDownloadCounts() {}

  @override
  void restartDownloads() {}

  @override
  Stream<List<DownloadStub>> getDownloadList(DownloadItemState state) => Stream.value(switch (state) {
    DownloadItemState.syncFailed => [directlyRequested],
    DownloadItemState.failed => [fromPlaylist],
    DownloadItemState.downloading => [attempts],
    _ => [],
  });

  @override
  late final statusProvider = Provider.family.autoDispose<DownloadItemStatus, (DownloadStub, int?)>(
    (ref, request) =>
        request.$1.id == fromPlaylist.id ? DownloadItemStatus.incidentalOutdated : DownloadItemStatus.requiredOutdated,
  );

  @override
  Future<void> deleteDownload({required DownloadStub stub}) {
    deletions.add(stub);
    // The deletion acknowledgment is outside the active downloads screen's responsibility.
    return Completer<void>().future;
  }
}

Widget _app(Widget home) => ProviderScope(
  child: MaterialApp(
    localizationsDelegates: AppLocalizations.localizationsDelegates,
    supportedLocales: AppLocalizations.supportedLocales,
    locale: const Locale('en'),
    routes: {ActiveDownloadsScreen.routeName: (context) => const ActiveDownloadsScreen()},
    home: home,
  ),
);

void main() {
  late _Downloads downloads;

  setUp(() {
    downloads = _Downloads();
    GetIt.instance.registerSingleton<DownloadsService>(downloads);
  });
  tearDown(() => GetIt.instance.reset());

  testWidgets('the failed count opens the list of affected downloads', (tester) async {
    await tester.pumpWidget(_app(const Scaffold(body: DownloadsOverview())));
    try {
      final failedCount = find.widgetWithText(TextButton, '2 failed');
      expect(failedCount, findsOneWidget);
      await tester.tap(failedCount);
      await tester.pumpAndSettle();
      expect(find.text('My missing track'), findsOneWidget);
      expect(find.text('A playlist track'), findsOneWidget);
    } finally {
      await tester.pumpWidget(const SizedBox());
      await tester.pump(const Duration(seconds: 4));
    }
  });

  testWidgets('only directly requested failures can be removed after confirmation', (tester) async {
    await tester.pumpWidget(_app(const ActiveDownloadsScreen()));
    await tester.pumpAndSettle();

    final delete = find.widgetWithIcon(IconButton, Icons.delete_outline);
    expect(delete, findsOneWidget);
    expect(find.ancestor(of: delete, matching: find.widgetWithText(ListTile, 'My missing track')), findsOneWidget);
    await tester.tap(delete);
    await tester.pumpAndSettle();
    expect(find.byType(AlertDialog), findsOneWidget);
    expect(downloads.deletions, isEmpty);

    await tester.tap(find.widgetWithText(TextButton, 'Delete from Device'));
    await tester.pumpAndSettle();
    expect(downloads.deletions.map((stub) => stub.id), [downloads.directlyRequested.id]);
  });
}
