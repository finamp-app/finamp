import 'dart:io';

import 'package:logging/logging.dart';
import 'package:path_provider/path_provider.dart';

final _mediaItemArtUriHelperLogger = Logger("MediaItemArtUriHelper");

Future<Uri> resolveMediaItemArtUri(Uri artUri) async {
  if (!Platform.isLinux) {
    return artUri;
  }

  try {
    return resolveMediaItemArtUriForPlatform(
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
  return artUri;
}
