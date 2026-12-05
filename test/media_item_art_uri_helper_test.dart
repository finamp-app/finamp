import 'dart:io';

import 'package:finamp/services/media_item_art_uri_helper.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:path/path.dart' as path_helper;

void main() {
  late Directory rootDirectory;
  late Directory temporaryDirectory;
  late Directory cacheDirectory;

  setUp(() async {
    rootDirectory = await Directory.systemTemp.createTemp('finamp-mpris-art-test-');
    temporaryDirectory = Directory(path_helper.join(rootDirectory.path, 'tmp'));
    cacheDirectory = Directory(path_helper.join(rootDirectory.path, 'app-cache'));
    await temporaryDirectory.create(recursive: true);
    await cacheDirectory.create(recursive: true);
  });

  tearDown(() async {
    if (rootDirectory.existsSync()) {
      await rootDirectory.delete(recursive: true);
    }
  });

  Future<Uri> resolve(Uri artUri, {required bool isLinux}) {
    return resolveMediaItemArtUriForPlatform(
      artUri: artUri,
      isLinux: isLinux,
      temporaryDirectory: temporaryDirectory,
      cacheDirectory: cacheDirectory,
    );
  }

  test('copies Linux temporary artwork into the host-visible application cache', () async {
    final sourceFile = File(path_helper.join(temporaryDirectory.path, 'libCachedImageData', 'cover.jpg'));
    await sourceFile.create(recursive: true);
    await sourceFile.writeAsBytes(const [1, 2, 3, 4]);

    final result = await resolve(Uri.file(sourceFile.path), isLinux: true);

    final expectedPath = path_helper.join(cacheDirectory.path, 'mpris-cover-art', 'cover.jpg');
    expect(result.scheme, 'file');
    expect(result.path, expectedPath);
    expect(result.path, isNot(startsWith(temporaryDirectory.path)));
    expect(await File(result.path).readAsBytes(), const [1, 2, 3, 4]);
  });

  test('overwrites reused Linux artwork cache files and removes stale variants', () async {
    final targetDirectory = Directory(path_helper.join(cacheDirectory.path, 'mpris-cover-art'));
    await targetDirectory.create(recursive: true);
    final staleFile = File(path_helper.join(targetDirectory.path, 'stale-cover.png'));
    await staleFile.writeAsBytes(const [9]);
    final oldTargetFile = File(path_helper.join(targetDirectory.path, 'cover.jpg'));
    await oldTargetFile.writeAsBytes(const [8]);
    final sourceFile = File(path_helper.join(temporaryDirectory.path, 'libCachedImageData', 'cover.jpg'));
    await sourceFile.create(recursive: true);
    await sourceFile.writeAsBytes(const [1, 2, 3, 4]);

    final result = await resolve(Uri.file(sourceFile.path), isLinux: true);

    expect(result.path, oldTargetFile.path);
    expect(await oldTargetFile.readAsBytes(), const [1, 2, 3, 4]);
    expect(staleFile.existsSync(), isFalse);
  });

  test('leaves Linux artwork outside the temporary directory unchanged', () async {
    final sourceFile = File(path_helper.join(rootDirectory.path, 'downloads', 'cover.jpg'));
    await sourceFile.create(recursive: true);
    final sourceUri = Uri.file(sourceFile.path);

    final result = await resolve(sourceUri, isLinux: true);

    expect(result, sourceUri);
  });

  test('leaves artwork unchanged on other platforms', () async {
    final sourceFile = File(path_helper.join(temporaryDirectory.path, 'libCachedImageData', 'cover.jpg'));
    await sourceFile.create(recursive: true);
    final sourceUri = Uri.file(sourceFile.path);

    final result = await resolve(sourceUri, isLinux: false);

    expect(result, sourceUri);
    expect(Directory(path_helper.join(cacheDirectory.path, 'mpris-cover-art')).existsSync(), isFalse);
  });
}
