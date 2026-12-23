import 'package:collection/collection.dart';
import 'package:get_it/get_it.dart';

import '../../models/finamp_models.dart';
import '../../models/jellyfin_models.dart';
import '../jellyfin_api_helper.dart';
import 'cast_backend.dart';
import 'cast_url_builder.dart';

/// Resolves a receiver-fetchable artwork URL for an item.
typedef CastImageUrlResolver = Uri? Function(BaseItemDto item);

/// Default: the app's image endpoint with the ApiKey query param — the
/// receiver can't use header-authenticated URLs (plan "URL strategy").
Uri? _defaultCastImageUrl(BaseItemDto item) => GetIt.instance<JellyfinApiHelper>().getImageUrl(
      item: item,
      maxWidth: 512,
      maxHeight: 512,
      includeApiKey: true,
    );

/// Turns Finamp queue items into [CastTrack]s for the receiver.
///
/// Pure apart from the (injectable) image-URL lookup, so it's unit-testable
/// without GetIt/Hive.
class CastMetadataBuilder {
  /// Pre-buffer hint for the receiver to smooth queue transitions on the
  /// default receiver. v1 accepts receiver-driven gaps; this value may need
  /// tuning.
  static const Duration defaultPreLoadTime = Duration(seconds: 15);

  static List<CastTrack> buildQueue(
    List<FinampQueueItem> queueItems, {
    required CastUrlBuilder urlBuilder,
    Duration? preLoadTime = defaultPreLoadTime,
    CastImageUrlResolver? imageUrlResolver,
  }) {
    return queueItems
        .map(
          (queueItem) => buildTrack(
            contentId: queueItem.id,
            item: queueItem.baseItem,
            urlBuilder: urlBuilder,
            preLoadTime: preLoadTime,
            imageUrlResolver: imageUrlResolver,
          ),
        )
        .toList();
  }

  static CastTrack buildTrack({
    required String contentId,
    required BaseItemDto item,
    required CastUrlBuilder urlBuilder,
    Duration? preLoadTime = defaultPreLoadTime,
    CastImageUrlResolver? imageUrlResolver,
  }) {
    final CastImageUrlResolver resolveImage = imageUrlResolver ?? _defaultCastImageUrl;
    return CastTrack(
      // The FinampQueueItem UUID — the receiver echoes it back in media
      // status, which is how the facade maps receiver state onto the queue.
      contentId: contentId,
      url: urlBuilder.buildTrackUri(item),
      contentType: urlBuilder.contentTypeFor(item),
      title: item.name,
      artist: item.artists?.firstOrNull,
      album: item.album,
      imageUrl: resolveImage(item),
      // Jellyfin reports run time in 100ns ticks.
      duration: item.runTimeTicks == null ? null : Duration(microseconds: item.runTimeTicks! ~/ 10),
      preLoadTime: preLoadTime,
      isHls: !urlBuilder.isDirectPlayable(item),
    );
  }
}
