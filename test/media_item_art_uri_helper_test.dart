import 'dart:io';

import 'package:finamp/services/media_item_art_uri_helper.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:path/path.dart' as path_helper;
import 'package:path_provider_platform_interface/path_provider_platform_interface.dart';

class TestPathProvider extends PathProviderPlatform {
  TestPathProvider(this.rootPath);

  final String rootPath;

  Future<String> _getPath(String name) async {
    final directory = Directory(path_helper.join(rootPath, name));
    if (!directory.existsSync()) {
      await directory.create(recursive: true);
    }
    return directory.path;
  }

  @override
  Future<String?> getTemporaryPath() => _getPath('tmp');

  @override
  Future<String?> getApplicationSupportPath() => _getPath('support');

  @override
  Future<String?> getApplicationCachePath() => _getPath('cache');
}

void main() {
  late PathProviderPlatform originalPathProvider;
  late Directory rootDirectory;
  late Directory temporaryDirectory;
  late Directory cacheDirectory;
  late Directory supportDirectory;

  setUpAll(() {
    originalPathProvider = PathProviderPlatform.instance;
  });

  setUp(() async {
    rootDirectory = await Directory.systemTemp.createTemp('finamp-mpris-art-test-');
    PathProviderPlatform.instance = TestPathProvider(rootDirectory.path);
    temporaryDirectory = Directory(path_helper.join(rootDirectory.path, 'tmp'));
    cacheDirectory = Directory(path_helper.join(rootDirectory.path, 'cache'));
    supportDirectory = Directory(path_helper.join(rootDirectory.path, 'support'));
    await temporaryDirectory.create(recursive: true);
    await cacheDirectory.create(recursive: true);
    await supportDirectory.create(recursive: true);
  });

  tearDown(() async {
    PathProviderPlatform.instance = originalPathProvider;
    if (rootDirectory.existsSync()) {
      await rootDirectory.delete(recursive: true);
    }
  });

  String copiedArtPath(String fileName) => path_helper.join(cacheDirectory.path, 'mpris-cover-art', fileName);

  Future<File> writeSource(String path) async {
    final sourceFile = File(path);
    await sourceFile.create(recursive: true);
    await sourceFile.writeAsBytes(const [1, 2, 3, 4]);
    return sourceFile;
  }

  test('copies temporary artwork into the host-visible application cache', () async {
    final sourceFile = await writeSource(path_helper.join(temporaryDirectory.path, 'libCachedImageData', 'cover.jpg'));

    final result = await resolveLinuxMediaItemArtUri(Uri.file(sourceFile.path));

    expect(result.scheme, 'file');
    expect(result.path, copiedArtPath('cover.jpg'));
    expect(result.path, isNot(startsWith(temporaryDirectory.path)));
    expect(await File(result.path).readAsBytes(), const [1, 2, 3, 4]);
  });

  test('reuses an identical existing artwork copy without rewriting it', () async {
    final sourceFile = await writeSource(path_helper.join(temporaryDirectory.path, 'libCachedImageData', 'cover.jpg'));

    final firstResult = await resolveLinuxMediaItemArtUri(Uri.file(sourceFile.path));
    final targetFile = File(firstResult.path);
    final fixedModificationTime = DateTime.fromMillisecondsSinceEpoch(1000000000);
    await targetFile.setLastModified(fixedModificationTime);

    final secondResult = await resolveLinuxMediaItemArtUri(Uri.file(sourceFile.path));

    expect(secondResult, firstResult);
    expect((await targetFile.lastModified()).millisecondsSinceEpoch, fixedModificationTime.millisecondsSinceEpoch);
    cleanupLinuxMediaItemArtCache(secondResult);
    expect(targetFile.existsSync(), isTrue);
  });

  test('cleanup is synchronous and removes only superseded artwork copies', () async {
    final sourceFile = await writeSource(path_helper.join(temporaryDirectory.path, 'libCachedImageData', 'cover.jpg'));
    final result = await resolveLinuxMediaItemArtUri(Uri.file(sourceFile.path));
    final staleFile = File(copiedArtPath('stale-cover.png'));
    await staleFile.writeAsBytes(const [9]);

    expect(staleFile.existsSync(), isTrue);
    cleanupLinuxMediaItemArtCache(result);

    expect(File(result.path).existsSync(), isTrue);
    expect(staleFile.existsSync(), isFalse);
  });

  test('leaves downloaded artwork in the internal cache download location unchanged', () async {
    final sourceFile = await writeSource(path_helper.join(cacheDirectory.path, 'images', 'cover.image'));
    final sourceUri = Uri.file(sourceFile.path);

    final result = await resolveLinuxMediaItemArtUri(sourceUri);

    expect(result, sourceUri);
    expect(File(result.path).existsSync(), isTrue);
  });

  test('leaves downloaded artwork in the internal support download location unchanged', () async {
    final sourceFile = await writeSource(path_helper.join(supportDirectory.path, 'images', 'cover.image'));
    final sourceUri = Uri.file(sourceFile.path);

    final result = await resolveLinuxMediaItemArtUri(sourceUri);

    expect(result, sourceUri);
    expect(File(result.path).existsSync(), isTrue);
  });

  test('copies downloaded artwork from a custom external location into the host-visible cache', () async {
    final sourceFile = await writeSource(
      path_helper.join(rootDirectory.path, 'external', 'Finamp', 'images', 'cover.image'),
    );

    final result = await resolveLinuxMediaItemArtUri(Uri.file(sourceFile.path));

    expect(result.path, copiedArtPath('cover.image'));
    expect(await File(result.path).readAsBytes(), const [1, 2, 3, 4]);
  });

  test('leaves non-file artwork URIs unchanged', () async {
    final sourceUri = Uri.parse('https://example.com/cover.jpg');

    final result = await resolveLinuxMediaItemArtUri(sourceUri);

    expect(result, sourceUri);
  });

  test('leaves missing artwork files unchanged', () async {
    final sourceUri = Uri.file(path_helper.join(temporaryDirectory.path, 'libCachedImageData', 'missing.jpg'));

    final result = await resolveLinuxMediaItemArtUri(sourceUri);

    expect(result, sourceUri);
  });
}
