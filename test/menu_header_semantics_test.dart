import 'dart:ui' show SemanticsAction;

import 'package:finamp/l10n/app_localizations.dart';
import 'package:finamp/menus/components/menu_item_info_header.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  testWidgets('menu header open button has an accessible label', (tester) async {
    var opened = 0;

    await tester.pumpWidget(
      ProviderScope(
        child: MaterialApp(
          locale: const Locale('en'),
          localizationsDelegates: AppLocalizations.localizationsDelegates,
          supportedLocales: AppLocalizations.supportedLocales,
          home: Scaffold(
            body: CustomScrollView(
              slivers: [
                SliverPersistentHeader(
                  delegate: GenericMenuInfoSliverHeader.noArtwork(
                    features: const [MenuItemInfoHeaderFeatures.openItem],
                    onOpen: () => opened++,
                    child: const Text('Test album'),
                  ),
                ),
              ],
            ),
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();

    final openButton = find.byTooltip('Open page');
    expect(openButton, findsOneWidget);
    final semantics = tester.getSemantics(openButton).getSemanticsData();
    expect(semantics.tooltip, 'Open page');
    expect(semantics.flagsCollection.isButton, isTrue);
    expect(semantics.hasAction(SemanticsAction.tap), isTrue);

    await tester.tap(openButton);
    expect(opened, 1);
  });
}
