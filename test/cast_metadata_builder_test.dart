import 'package:finamp/models/jellyfin_models.dart';
import 'package:finamp/services/cast/cast_metadata_builder.dart';
import 'package:finamp/services/cast/cast_url_builder.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  const urlBuilder = CastUrlBuilder(
    baseURL: "http://server:8096",
    accessToken: "tok",
  );

  MediaStream audioStream(String codec) => MediaStream(
        type: "Audio",
        codec: codec,
        index: 0,
        isInterlaced: false,
        isDefault: true,
        isForced: false,
        isExternal: false,
        isTextSubtitleStream: false,
        supportsExternalStream: false,
      );

  MediaSourceInfo mediaSource(List<MediaStream> streams) => MediaSourceInfo(
        protocol: "File",
        type: "Regular",
        isRemote: false,
        supportsTranscoding: true,
        supportsDirectStream: true,
        supportsDirectPlay: true,
        isInfiniteStream: false,
        requiresOpening: false,
        requiresClosing: false,
        requiresLooping: false,
        supportsProbing: false,
        mediaStreams: streams,
        readAtNativeFramerate: false,
        ignoreDts: false,
        ignoreIndex: false,
        genPtsInput: false,
      );

  test("buildTrack maps a direct-play queue item", () {
    final item = BaseItemDto(
      id: BaseItemId("song-1"),
      name: "Travelin' Band",
      artists: ["CCR"],
      album: "Bayou",
      runTimeTicks: 13000000, // 1.3s in 100ns ticks
      mediaSources: [mediaSource([audioStream("flac")])],
    );

    final track = CastMetadataBuilder.buildTrack(
      contentId: "queue-uuid-1",
      item: item,
      urlBuilder: urlBuilder,
      imageUrlResolver: (i) => Uri.parse("http://server:8096/Items/song-1/Images/Primary?ApiKey=tok"),
    );

    expect(track.contentId, "queue-uuid-1");
    expect(track.title, "Travelin' Band");
    expect(track.artist, "CCR");
    expect(track.album, "Bayou");
    expect(track.url.path, "/Items/song-1/File");
    expect(track.url.queryParameters["ApiKey"], "tok");
    expect(track.contentType, "audio/flac");
    expect(track.isHls, isFalse);
    expect(track.duration, const Duration(milliseconds: 1300));
    expect(track.imageUrl.toString(), contains("ApiKey=tok"));
    expect(track.preLoadTime, CastMetadataBuilder.defaultPreLoadTime);
  });

  test("transcoded track is flagged HLS and uses the transcode URL", () {
    final item = BaseItemDto(
      id: BaseItemId("song-2"),
      mediaSources: [mediaSource([audioStream("opus")])],
    );

    final track = CastMetadataBuilder.buildTrack(
      contentId: "q2",
      item: item,
      urlBuilder: urlBuilder,
      imageUrlResolver: (_) => null,
    );

    expect(track.isHls, isTrue);
    expect(track.url.path, "/Audio/song-2/main.m3u8");
    expect(track.url.queryParameters["audioCodec"], "aac");
    expect(track.contentType, "application/x-mpegURL");
    expect(track.imageUrl, isNull);
    expect(track.duration, isNull);
  });

  test("missing artists/streams don't crash", () {
    final item = BaseItemDto(id: BaseItemId("s3"), mediaSources: []);

    final track = CastMetadataBuilder.buildTrack(
      contentId: "q3",
      item: item,
      urlBuilder: urlBuilder,
      imageUrlResolver: (_) => null,
    );

    expect(track.artist, isNull);
    expect(track.title, isNull);
    // Empty streams -> not direct playable -> HLS fallback.
    expect(track.isHls, isTrue);
  });
}
