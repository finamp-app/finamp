import 'dart:io';

import 'package:logging/logging.dart';
import 'package:path/path.dart' as path_helper;
import 'package:path_provider/path_provider.dart';

final _mediaItemArtUriHelperLogger = Logger("MediaItemArtUriHelper");

/// Flatpak gives Finamp a private /tmp, while the XDG cache directory is
/// bind-mounted at the same path inside the sandbox and on the host. Keep the
/// copied file names unique so MPRIS clients do not reuse artwork cached by URI,
/// and clean older copies after each track change.
const _coverArtDirectoryName = "mpris-cover-art";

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

  final targetDirectory = Directory(path_helper.join(cacheDirectory.path, _coverArtDirectoryName));
  await targetDirectory.create(recursive: true);
  final targetFile = File(path_helper.join(targetDirectory.path, path_helper.basename(artUri.path)));
  await targetFile.writeAsBytes(await sourceFile.readAsBytes(), flush: true);

  await for (final entity in targetDirectory.list(followLinks: false)) {
    if (entity is! File || entity.path == targetFile.path) {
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
