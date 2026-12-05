import 'dart:io';

import 'package:logging/logging.dart';
import 'package:path/path.dart' as path_helper;
import 'package:path_provider/path_provider.dart';

final _mediaItemArtUriHelperLogger = Logger("MediaItemArtUriHelper");

const _coverArtFilePrefix = "mpris-cover";

Future<void> _artUriResolutionLock = Future.value();

Future<Uri> resolveMediaItemArtUri(Uri artUri) async {
  if (!Platform.isLinux) {
    return artUri;
  }

  final resolution = _artUriResolutionLock.then((_) => _resolveMediaItemArtUri(artUri));
  _artUriResolutionLock = resolution.then((_) {});
  return resolution;
}

Future<Uri> _resolveMediaItemArtUri(Uri artUri) async {
  try {
    return await resolveMediaItemArtUriForPlatform(
      artUri: artUri,
      isLinux: Platform.isLinux,
      temporaryDirectory: await getTemporaryDirectory(),
      cacheDirectory: await getApplicationCacheDirectory(),
    );
  } catch (error, stackTrace) {
    _mediaItemArtUriHelperLogger.warning("Failed to resolve media item art URI", error, stackTrace);
    return artUri;
  }
}

Future<Uri> resolveMediaItemArtUriForPlatform({
  required Uri artUri,
  required bool isLinux,
  required Directory temporaryDirectory,
  required Directory cacheDirectory,
}) async {
  if (!isLinux || artUri.scheme != "file" || !path_helper.isWithin(temporaryDirectory.path, artUri.path)) {
    return artUri;
  }

  final sourceFile = File(artUri.path);
  if (!sourceFile.existsSync()) {
    return artUri;
  }

  await cacheDirectory.create(recursive: true);
  final targetFile = File(
    path_helper.join(cacheDirectory.path, "$_coverArtFilePrefix${path_helper.extension(artUri.path)}"),
  );
  await targetFile.writeAsBytes(await sourceFile.readAsBytes(), flush: true);

  await for (final entity in cacheDirectory.list(followLinks: false)) {
    if (entity is! File || entity.path == targetFile.path) {
      continue;
    }
    if (!path_helper.basename(entity.path).startsWith(_coverArtFilePrefix)) {
      continue;
    }
    try {
      await entity.delete();
    } catch (error, stackTrace) {
      _mediaItemArtUriHelperLogger.fine("Failed to delete stale media item artwork", error, stackTrace);
    }
  }

  return Uri.file(targetFile.path);
}
