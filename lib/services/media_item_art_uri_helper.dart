import 'dart:io';

import 'package:logging/logging.dart';
import 'package:path/path.dart' as path_helper;
import 'package:path_provider/path_provider.dart';

final _mediaItemArtUriHelperLogger = Logger("MediaItemArtUriHelper");

/// Flatpak gives Finamp a private /tmp, while the XDG cache directory is
/// bind-mounted at the same path inside the sandbox and on the host. Keep the
/// copied file names unique so MPRIS clients do not reuse artwork cached by URI.
const _coverArtDirectoryName = "mpris-cover-art";

Directory? _coverArtDirectory;
Future<dynamic> _artUriResolutionLock = Future.value();

Future<Uri> resolveLinuxMediaItemArtUri(Uri artUri) {
  final resolution = _artUriResolutionLock.then((_) => _resolveLinuxMediaItemArtUri(artUri));
  _artUriResolutionLock = resolution;
  return resolution;
}

Future<Uri> _resolveLinuxMediaItemArtUri(Uri artUri) async {
  try {
    if (artUri.scheme != "file") {
      return artUri;
    }

    final cacheDirectory = await getApplicationCacheDirectory();
    final supportDirectory = await getApplicationSupportDirectory();
    final temporaryDirectory = await getTemporaryDirectory();
    _coverArtDirectory = Directory(path_helper.join(cacheDirectory.path, _coverArtDirectoryName));

    final sourceFile = File(artUri.path);
    if (!sourceFile.existsSync()) {
      return artUri;
    }

    final sourcePath = path_helper.normalize(sourceFile.absolute.path);
    // Flatpak mounts a per-app host directory from
    // $XDG_RUNTIME_DIR/.flatpak/$FLATPAK_ID/tmp at the sandbox's /tmp.
    final flatpakId = Platform.environment["FLATPAK_ID"];
    final xdgRuntimeDirectory = Platform.environment["XDG_RUNTIME_DIR"];
    if (flatpakId != null &&
        xdgRuntimeDirectory != null &&
        path_helper.isWithin(path_helper.normalize(temporaryDirectory.absolute.path), sourcePath)) {
      final temporaryRelativePath = path_helper.relative(sourcePath, from: temporaryDirectory.absolute.path);
      return Uri.file(path_helper.join(xdgRuntimeDirectory, ".flatpak", flatpakId, "tmp", temporaryRelativePath));
    }

    final isAlreadyHostVisible =
        path_helper.isWithin(path_helper.normalize(cacheDirectory.absolute.path), sourcePath) ||
        path_helper.isWithin(path_helper.normalize(supportDirectory.absolute.path), sourcePath);
    if (isAlreadyHostVisible) {
      return artUri;
    }

    await _coverArtDirectory!.create(recursive: true);
    final targetFile = File(path_helper.join(_coverArtDirectory!.path, path_helper.basename(sourcePath)));
    final sourceBytes = await sourceFile.readAsBytes();
    final targetBytes = targetFile.existsSync() && await targetFile.length() == sourceBytes.length
        ? await targetFile.readAsBytes()
        : null;
    if (targetBytes == null || !_bytesEqual(sourceBytes, targetBytes)) {
      await targetFile.writeAsBytes(sourceBytes, flush: true);
    }
    return Uri.file(targetFile.path);
  } catch (error, stackTrace) {
    _mediaItemArtUriHelperLogger.warning("Failed to resolve Linux media item art URI", error, stackTrace);
    return artUri;
  }
}

bool _bytesEqual(List<int> left, List<int> right) {
  if (left.length != right.length) {
    return false;
  }
  for (var index = 0; index < left.length; index++) {
    if (left[index] != right[index]) {
      return false;
    }
  }
  return true;
}

/// Synchronously removes superseded cover copies. This must only be called
/// after the media item id has been validated, so a stale track update cannot
/// delete artwork for the current item.
void cleanupLinuxMediaItemArtCache(Uri currentArtUri) {
  final coverArtDirectory = _coverArtDirectory;
  if (coverArtDirectory == null || !coverArtDirectory.existsSync()) {
    return;
  }

  for (final entity in coverArtDirectory.listSync(followLinks: false)) {
    if (entity is! File || entity.path == currentArtUri.path) {
      continue;
    }
    try {
      entity.deleteSync();
    } catch (error, stackTrace) {
      _mediaItemArtUriHelperLogger.fine("Failed to delete stale media item artwork", error, stackTrace);
    }
  }
}
