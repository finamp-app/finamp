import 'dart:io';

import 'package:finamp/main.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  final missingLibmpv = Exception(
    'Cannot find libmpv at the usual places. '
    'On Debian or Ubuntu based systems, you can install it with: apt install libmpv-dev.',
  );

  testWidgets('the missing libmpv diagnostic follows the host OS and not the Flutter theme', (tester) async {
    await tester.pumpWidget(FinampErrorApp(error: missingLibmpv));
    await tester.pumpAndSettle();

    expect(
      find.textContaining('apt install libmpv2', findRichText: true),
      Platform.isLinux ? findsOneWidget : findsNothing,
    );
    expect(
      find.textContaining('apt install libmpv1', findRichText: true),
      Platform.isLinux ? findsOneWidget : findsNothing,
    );
    expect(
      find.textContaining('apt install libmpv-dev', findRichText: true),
      Platform.isLinux ? findsNothing : findsOneWidget,
    );
  }, variant: const TargetPlatformVariant({TargetPlatform.linux, TargetPlatform.android}));

  testWidgets('an unrelated startup error retains its original diagnostic', (tester) async {
    await tester.pumpWidget(FinampErrorApp(error: Exception('Unable to run apt install libmpv-dev')));
    await tester.pumpAndSettle();

    expect(find.textContaining('Unable to run apt install libmpv-dev', findRichText: true), findsOneWidget);
  });
}
