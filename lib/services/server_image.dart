import 'dart:async';
import 'dart:collection';

import 'package:flutter/painting.dart';
import 'package:http/http.dart' as http;
import 'package:http_image_provider/http_image_provider.dart';

import 'server_http_client.dart';

/// Loads images over [ServerHttpClient], two at a time. A screen can request dozens of
/// images at once, and this always leaves a connection free for other requests.
class ServerImageClient extends http.BaseClient {
  ServerImageClient._();

  static final instance = ServerImageClient._();

  static const maxConcurrent = ServerHttpClient.mainIsolateConnections - 1;

  final _waiting = Queue<Completer<void>>();
  int _active = 0;

  /// Reads the whole response before returning it, so that the connection is released
  /// even if the caller ignores the body, as the cache manager does for errors.
  @override
  Future<http.StreamedResponse> send(http.BaseRequest request) async {
    if (_active < maxConcurrent) {
      _active++;
    } else {
      final turn = Completer<void>();
      _waiting.add(turn);
      await turn.future;
    }
    try {
      final response = await ServerHttpClient.instance.send(request);
      final body = await response.stream.toBytes();
      return http.StreamedResponse(
        http.ByteStream.fromBytes(body),
        response.statusCode,
        contentLength: body.length,
        request: response.request,
        headers: response.headers,
        isRedirect: response.isRedirect,
        persistentConnection: response.persistentConnection,
        reasonPhrase: response.reasonPhrase,
      );
    } finally {
      if (_waiting.isEmpty) {
        _active--;
      } else {
        _waiting.removeFirst().complete();
      }
    }
  }

  /// Does nothing, because all images share this client.
  @override
  void close() {}
}

/// Loads an image from the Jellyfin server using [ServerImageClient], so it reuses the
/// existing connections instead of opening new ones.
ImageProvider serverImage(Uri url) => HttpImageProvider(url, client: ServerImageClient.instance);
