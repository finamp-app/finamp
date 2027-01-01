import 'package:finamp/models/finamp_models.dart';
import 'package:finamp/models/jellyfin_models.dart';
import 'package:finamp/services/cast/cast_url_builder.dart';
import 'package:flutter_test/flutter_test.dart';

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

MediaStream videoStream(String codec) => MediaStream(
      type: "Video",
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

MediaSourceInfo audioSource(String codec) => mediaSource([audioStream(codec)]);

BaseItemDto makeItem({required String id, String? codec, List<MediaSourceInfo>? mediaSources}) {
  return BaseItemDto(
    id: BaseItemId(id),
    name: "Track $id",
    // BaseItemDto.mediaStreams is a getter over mediaSources — the stream
    // data rides in the source (jellyfin_models.dart:2145).
    mediaSources:
        mediaSources ??
        [
          if (codec != null) audioSource(codec),
        ],
  );
}

void main() {
  const builder = CastUrlBuilder(
    baseURL: "http://192.168.1.10:8096",
    accessToken: "test-token",
  );

  group("direct-play allowlist", () {
    test("flac is direct with ApiKey and no transcode params", () {
      final item = makeItem(id: "flac-1", codec: "flac");
      expect(builder.isDirectPlayable(item), isTrue);

      final uri = builder.buildTrackUri(item);
      expect(uri.path, "/Items/flac-1/File");
      expect(uri.queryParameters["ApiKey"], "test-token");
      expect(uri.queryParameters.containsKey("audioCodec"), isFalse);
      expect(builder.contentTypeFor(item), "audio/flac");
    });

    test("mp3, aac, alac and pcm are direct", () {
      for (final entry in {
        "mp3": "audio/mpeg",
        "aac": "audio/mp4",
        "alac": "audio/mp4",
        "pcm_s16le": "audio/wav",
      }.entries) {
        final item = makeItem(id: entry.key, codec: entry.key);
        expect(builder.isDirectPlayable(item), isTrue, reason: entry.key);
        expect(builder.contentTypeFor(item), entry.value, reason: entry.key);
        expect(builder.buildTrackUri(item).path, "/Items/${entry.key}/File");
      }
    });

    test("codec matching is case-insensitive", () {
      expect(builder.isDirectPlayable(makeItem(id: "x", codec: "FLAC")), isTrue);
      expect(builder.isDirectPlayable(makeItem(id: "x", codec: "Opus")), isFalse);
    });
  });

  group("transcode fallback", () {
    test("opus transcodes to forced AAC with full param set", () {
      final item = makeItem(id: "opus-1", codec: "opus");
      expect(builder.isDirectPlayable(item), isFalse);

      final uri = builder.buildTrackUri(item);
      expect(uri.path, "/Audio/opus-1/main.m3u8");
      expect(uri.queryParameters["ApiKey"], "test-token");
      expect(uri.queryParameters["audioCodec"], "aac");
      expect(uri.queryParameters["audioSampleRate"], "44100");
      expect(uri.queryParameters["segmentContainer"], "mp4");
      expect(uri.queryParameters["audioBitRate"], "320000");
      // Default setting is stereoDownmixLossy; cast transcodes are always
      // lossy AAC, so the downmix param is present.
      expect(uri.queryParameters["maxAudioChannels"], "2");
      // No playSessionId — cast reporting rides Finamp's own session.
      expect(uri.queryParameters.containsKey("playSessionId"), isFalse);
      expect(builder.contentTypeFor(item), "application/x-mpegURL");
    });

    test("missing media streams transcode (safe fallback)", () {
      final item = makeItem(id: "null-streams", mediaSources: null);
      expect(builder.isDirectPlayable(item), isFalse);
      expect(builder.buildTrackUri(item).path, "/Audio/null-streams/main.m3u8");
      expect(builder.contentTypeFor(item), "application/x-mpegURL");
    });

    test("empty media streams transcode", () {
      final item = makeItem(id: "empty", mediaSources: []);
      expect(builder.isDirectPlayable(item), isFalse);
    });

    test("video-only streams transcode", () {
      final item = makeItem(
        id: "video-only",
        mediaSources: [mediaSource([videoStream("h264")])],
      );
      expect(builder.isDirectPlayable(item), isFalse);
    });

    test("exotic codecs transcode", () {
      for (final codec in ["vorbis", "wma", "dsd", "truehd", "eac3", "unknown-codec"]) {
        final item = makeItem(id: codec, codec: codec);
        expect(builder.isDirectPlayable(item), isFalse, reason: codec);
      }
    });
  });

  group("downmix settings", () {
    test("stereoDownmixAll adds maxAudioChannels", () {
      const all = CastUrlBuilder(
        baseURL: "http://s:8096",
        accessToken: "t",
        multichannelHandling: MultichannelHandlingSetting.stereoDownmixAll,
      );
      final uri = all.buildTrackUri(makeItem(id: "x", codec: "opus"));
      expect(uri.queryParameters["maxAudioChannels"], "2");
    });

    test("fixedBitrate omits maxAudioChannels", () {
      const fixed = CastUrlBuilder(
        baseURL: "http://s:8096",
        accessToken: "t",
        multichannelHandling: MultichannelHandlingSetting.fixedBitrate,
      );
      final uri = fixed.buildTrackUri(makeItem(id: "x", codec: "opus"));
      expect(uri.queryParameters.containsKey("maxAudioChannels"), isFalse);
    });

    test("custom transcode bitrate is respected", () {
      const custom = CastUrlBuilder(
        baseURL: "http://s:8096",
        accessToken: "t",
        transcodeBitrate: 128000,
      );
      final uri = custom.buildTrackUri(makeItem(id: "x", codec: "opus"));
      expect(uri.queryParameters["audioBitRate"], "128000");
    });
  });

  group("base url handling", () {
    test("preserves path prefix, scheme, port and existing query params", () {
      const prefixed = CastUrlBuilder(
        baseURL: "https://example.com:443/jellyfin/?foo=bar",
        accessToken: "t",
      );
      final uri = prefixed.buildTrackUri(makeItem(id: "mp3-1", codec: "mp3"));
      expect(uri.scheme, "https");
      expect(uri.port, 443);
      expect(uri.path, "/jellyfin/Items/mp3-1/File");
      expect(uri.queryParameters["foo"], "bar");
      expect(uri.queryParameters["ApiKey"], "t");
    });
  });
}
