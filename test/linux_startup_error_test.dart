import 'package:finamp/main.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  final missingLibmpv = Exception(
    'Cannot find libmpv at the usual places. '
    'On Debian or Ubuntu based systems, you can install it with: apt install libmpv-dev.',
  );

  testWidgets('Linux startup points users to the libmpv runtime packages', (tester) async {
    await tester.pumpWidget(FinampErrorApp(error: missingLibmpv));
    await tester.pumpAndSettle();

    expect(find.textContaining('apt install libmpv2', findRichText: true), findsOneWidget);
    expect(find.textContaining('apt install libmpv1', findRichText: true), findsOneWidget);
    expect(find.textContaining('apt install libmpv-dev', findRichText: true), findsNothing);
  }, variant: const TargetPlatformVariant({TargetPlatform.linux}));

  testWidgets('an unrelated Linux startup error retains its original diagnostic', (tester) async {
    await tester.pumpWidget(FinampErrorApp(error: Exception('Unable to run apt install libmpv-dev')));
    await tester.pumpAndSettle();

    expect(find.textContaining('Unable to run apt install libmpv-dev', findRichText: true), findsOneWidget);
  }, variant: const TargetPlatformVariant({TargetPlatform.linux}));
}
