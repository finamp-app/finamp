import 'dart:isolate';

import 'package:background_downloader/background_downloader.dart';
import 'package:finamp/services/downloads_service_backend.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  test('download task options register the Flatpak certificate callback', () async {
    final options = finampDownloadTaskOptions();
    final beforeTaskStart = options.beforeTaskStartCallBack;

    expect(beforeTaskStart, isNotNull);
    expect(await beforeTaskStart!(DownloadTask(url: 'https://example.com/file')), isNull);
  });

  test('before-start callback resolves in a separate isolate', () async {
    final options = finampDownloadTaskOptions();

    final callbackCompleted = await Isolate.run(() async {
      final beforeTaskStart = options.beforeTaskStartCallBack;
      return beforeTaskStart != null && await beforeTaskStart(DownloadTask(url: 'https://example.com/file')) == null;
    });

    expect(callbackCompleted, isTrue);
  });
}
