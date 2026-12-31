import 'dart:async';
import 'dart:io';

import 'package:http/http.dart' as http;
import 'package:http/io_client.dart';

/// Sends requests to the Jellyfin server and reuses a small number of connections.
class ServerHttpClient extends http.BaseClient {
  ServerHttpClient({this.maxConnectionsPerHost = mainIsolateConnections, this.stallTimeout = defaultStallTimeout})
    : _inner = _create(maxConnectionsPerHost);

  /// How many connections each isolate may open. Together they add up to five, which is
  /// how many new connections one strict network was seen to allow at once. The worker
  /// isolate only loads lists, so it gets fewer.
  static const mainIsolateConnections = 3;
  static const workerIsolateConnections = 2;

  /// How long an unused connection stays open. This is shorter than the timeouts of
  /// nginx (75 seconds) and Jellyfin (130 seconds), so the app closes the connection
  /// before the server does.
  static const idleTimeout = Duration(seconds: 60);

  /// How long to wait for a connection to open. This also keeps the server connection
  /// test short.
  static const connectionTimeout = Duration(seconds: 10);

  /// How long a connection may go without transferring data before its request fails.
  /// Without this, a few stalled requests would block all others. This matches the
  /// default timeout of nginx, so it does not affect servers behind a default nginx.
  static const defaultStallTimeout = Duration(seconds: 60);

  static ServerHttpClient? _instance;

  /// The client for the current isolate. Each isolate gets its own, because isolates do
  /// not share static fields.
  static ServerHttpClient get instance => _instance ??= ServerHttpClient();

  /// Use the worker isolate's lower connection limit. Call this before the isolate sends
  /// its first request.
  static void useWorkerPool() {
    assert(_instance == null, 'the worker pool must be chosen before the first request');
    _instance = ServerHttpClient(maxConnectionsPerHost: workerIsolateConnections);
  }

  final int maxConnectionsPerHost;

  final Duration stallTimeout;

  http.Client _inner;

  static http.Client _create(int maxConnectionsPerHost) => IOClient(
    HttpClient()
      ..maxConnectionsPerHost = maxConnectionsPerHost
      ..idleTimeout = idleTimeout
      ..connectionTimeout = connectionTimeout,
  );

  @override
  Future<http.StreamedResponse> send(http.BaseRequest request) async {
    final stalled = Completer<void>();
    final timer = _StallTimer(stallTimeout, () {
      if (!stalled.isCompleted) stalled.complete();
    });
    final callerAbort = request is http.Abortable ? request.abortTrigger : null;
    final abortTrigger = callerAbort == null ? stalled.future : Future.any([stalled.future, callerAbort]);
    final http.StreamedResponse response;
    try {
      response = await _inner.send(_WatchedRequest(request, abortTrigger, timer.restart));
    } on http.RequestAbortedException {
      if (stalled.isCompleted) throw _stallError(request.url);
      rethrow;
    } finally {
      timer.stop();
    }
    return http.StreamedResponse(
      _watchBody(response.stream, request.url),
      response.statusCode,
      contentLength: response.contentLength,
      request: request,
      headers: response.headers,
      isRedirect: response.isRedirect,
      persistentConnection: response.persistentConnection,
      reasonPhrase: response.reasonPhrase,
    );
  }

  http.ClientException _stallError(Uri url) =>
      http.ClientException('No data transferred for ${stallTimeout.inSeconds} seconds', url);

  /// Passes on [source], but closes its connection when it stalls. A body that nobody
  /// reads counts as stalled. A paused one does not, because the reader is just slow.
  Stream<List<int>> _watchBody(Stream<List<int>> source, Uri url) {
    StreamSubscription<List<int>>? subscription;
    late final StreamController<List<int>> body;
    final timer = _StallTimer(stallTimeout, () {
      // Canceling an unfinished response closes its connection.
      unawaited((subscription ?? source.listen(null, onError: (_, _) {})).cancel());
      body
        ..addError(_stallError(url))
        ..close();
    });
    body = StreamController(
      sync: true,
      onListen: () {
        if (body.isClosed) return;
        subscription = source.listen(
          (chunk) {
            timer.restart();
            body.add(chunk);
          },
          onError: body.addError,
          onDone: () {
            timer.stop();
            body.close();
          },
        );
      },
      onPause: () {
        timer.stop();
        subscription?.pause();
      },
      onResume: () {
        timer.restart();
        subscription?.resume();
      },
      onCancel: () {
        timer.stop();
        return subscription?.cancel();
      },
    );
    timer.restart();
    return body.stream;
  }

  /// Close all connections and cancel any requests in progress. Call this after the
  /// network changes, because existing connections still go through the old network.
  void reset() {
    final old = _inner;
    _inner = _create(maxConnectionsPerHost);
    old.close();
  }

  /// Does nothing. Other code uses this same client, so it must not be closed. Use
  /// [reset] to close its connections instead.
  @override
  void close() {}
}

class _StallTimer {
  _StallTimer(this._timeout, this._onStall);

  final Duration _timeout;
  final void Function() _onStall;
  Timer? _timer;

  void restart() {
    _timer?.cancel();
    _timer = Timer(_timeout, _onStall);
  }

  void stop() => _timer?.cancel();
}

/// Wraps a request so that it can be aborted. [_onActivity] is first called when the
/// request gets a connection, so time spent waiting for a free one does not count.
class _WatchedRequest extends http.BaseRequest with http.Abortable {
  _WatchedRequest(http.BaseRequest request, this.abortTrigger, this._onActivity)
    // Multipart requests only set their content type header when they are finalized.
    : _body = request.finalize(),
      super(request.method, request.url) {
    headers.addAll(request.headers);
    contentLength = request.contentLength;
    followRedirects = request.followRedirects;
    maxRedirects = request.maxRedirects;
    persistentConnection = request.persistentConnection;
  }

  @override
  final Future<void> abortTrigger;

  final http.ByteStream _body;
  final void Function() _onActivity;

  @override
  http.ByteStream finalize() {
    super.finalize();
    return http.ByteStream(_watch());
  }

  Stream<List<int>> _watch() async* {
    _onActivity();
    await for (final chunk in _body) {
      yield chunk;
      _onActivity();
    }
  }
}
