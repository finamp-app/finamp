import 'package:collection/collection.dart';
import 'package:get_it/get_it.dart';

import '../../models/finamp_models.dart';
import '../../models/jellyfin_models.dart';
import '../finamp_settings_helper.dart';
import '../finamp_user_helper.dart';

/// Builds Jellyfin stream URLs that a Chromecast receiver can fetch on its
/// own.
///
/// Mirrors `MusicPlayerBackgroundTask._trackUri`, but with cast-specific
/// codec rules: the default receiver decodes MP3/AAC/FLAC/WAV (+ HLS)
/// natively, so anything else is force-transcoded to AAC regardless of the
/// phone's transcode settings.
class CastUrlBuilder {
  /// Format used for every cast transcode — AAC in fragmented MP4 segments
  /// over HLS. This is the app's default transcode format; the default
  /// Chromecast receiver handles it fine (`ts` segments are the documented
  /// fallback).
  static const FinampTranscodingStreamingFormat castTranscodeFormat =
      FinampTranscodingStreamingFormat.aacFragmentedMp4;

  /// Codecs the default Chromecast receiver decodes directly. PCM (WAV) is
  /// allowed via [directPlayCodecPrefixes].
  static const Set<String> directPlayCodecs = {"flac", "mp3", "aac", "alac"};
  static const Set<String> directPlayCodecPrefixes = {"pcm"};

  final String baseURL;
  final String accessToken;
  final MultichannelHandlingSetting multichannelHandling;
  final int transcodeBitrate;

  const CastUrlBuilder({
    required this.baseURL,
    required this.accessToken,
    this.multichannelHandling = MultichannelHandlingSetting.stereoDownmixLossy,
    this.transcodeBitrate = DefaultSettings.transcodeBitrate,
  });

  /// Builds from the currently signed-in user and settings.
  factory CastUrlBuilder.fromCurrentSession() {
    final user = GetIt.instance<FinampUserHelper>().currentUser!;
    final settings = FinampSettingsHelper.finampSettings;
    return CastUrlBuilder(
      baseURL: user.baseURL,
      accessToken: user.accessToken,
      multichannelHandling: settings.multichannelHandlingSetting,
      transcodeBitrate: settings.transcodeBitrate,
    );
  }

  /// The item's audio stream, or null when unknown. Same selection as
  /// metadata_provider.dart:68.
  MediaStream? audioStreamOf(BaseItemDto item) =>
      item.mediaStreams?.firstWhereOrNull((stream) => stream.type == "Audio");

  /// Whether the default receiver can decode this track directly. Unknown or
  /// missing streams mean false — transcoding is the safe fallback.
  bool isDirectPlayable(BaseItemDto item) {
    final codec = audioStreamOf(item)?.codec?.toLowerCase();
    if (codec == null || codec.isEmpty) return false;
    return directPlayCodecs.contains(codec) || directPlayCodecPrefixes.any(codec.startsWith);
  }

  /// MIME type announced to the receiver. It mainly sniffs the stream
  /// itself; this is a demuxer-selection hint.
  String contentTypeFor(BaseItemDto item) {
    if (!isDirectPlayable(item)) return "application/x-mpegURL";
    final codec = audioStreamOf(item)!.codec!.toLowerCase();
    if (codec == "flac") return "audio/flac";
    if (codec == "mp3") return "audio/mpeg";
    if (codec == "aac" || codec == "alac") return "audio/mp4";
    return "audio/wav"; // pcm*
  }

  /// Stream URL for [item]: direct `/File` when the receiver can decode it,
  /// otherwise an AAC HLS transcode. Auth always rides in the query string —
  /// that's what makes these URLs castable (receivers can't send headers).
  Uri buildTrackUri(BaseItemDto item) {
    final parsedBaseUrl = Uri.parse(baseURL);
    // Drop empty segments: a baseURL with a trailing slash (".../jellyfin/")
    // would otherwise produce double slashes (".../jellyfin//Items/...").
    final builtPath = parsedBaseUrl.pathSegments.where((segment) => segment.isNotEmpty).toList();
    final queryParameters = Map<String, String>.from(parsedBaseUrl.queryParameters);

    // Mirrors _trackUri's ApiKey-in-query approach
    // (music_player_background_task.dart:1595).
    queryParameters["ApiKey"] = accessToken;

    if (isDirectPlayable(item)) {
      builtPath.addAll(["Items", item.id.raw, "File"]);
    } else {
      builtPath.addAll(["Audio", item.id.raw, "main.m3u8"]);
      queryParameters.addAll({
        "audioCodec": castTranscodeFormat.codec,
        "audioSampleRate": castTranscodeFormat.sampleRate.toString(),
        "segmentContainer": castTranscodeFormat.container,
      });
      if (!castTranscodeFormat.lossless) {
        queryParameters["audioBitRate"] = transcodeBitrate.toString();
      }
      // Mirrors _trackUri's downmix condition. Cast transcodes are always
      // lossy AAC, so stereoDownmixLossy behaves exactly like
      // stereoDownmixAll here (the `codec != "flac"` check is always true).
      if (multichannelHandling == MultichannelHandlingSetting.stereoDownmixAll ||
          (multichannelHandling == MultichannelHandlingSetting.stereoDownmixLossy &&
              castTranscodeFormat.codec != "flac")) {
        queryParameters["maxAudioChannels"] = "2";
      }
      // Deliberately no playSessionId: cast progress is reported on
      // Finamp's own session, not on the receiver's stream fetch.
    }

    return Uri(
      host: parsedBaseUrl.host,
      port: parsedBaseUrl.port,
      scheme: parsedBaseUrl.scheme,
      userInfo: parsedBaseUrl.userInfo,
      pathSegments: builtPath,
      queryParameters: queryParameters,
    );
  }
}
