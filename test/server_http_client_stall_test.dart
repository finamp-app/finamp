import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:finamp/services/server_http_client.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;

void main() {
  late HttpServer server;
  late Future<void> Function(HttpRequest request) handler;

  setUp(() async {
    server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
    server.listen((request) async {
      if (request.uri.path == '/ok') {
        request.response.write('ok');
        await request.response.close();
      } else {
        await handler(request);
      }
    });
  });

  tearDown(() => server.close(force: true));

  Uri uri(String path) => Uri.parse('http://127.0.0.1:${server.port}$path');

  Future<void> expectPoolUsable(ServerHttpClient client) async {
    final response = await client.get(uri('/ok')).timeout(const Duration(seconds: 20));
    expect(response.body, 'ok');
  }

  test('requests that are never answered fail and free their connections', () async {
    handler = (_) async {};
    final client = ServerHttpClient(stallTimeout: const Duration(seconds: 1));

    final stalled = [
      for (var i = 0; i < 3; i++) expectLater(client.get(uri('/$i')), throwsA(isA<http.ClientException>())),
    ];

    await expectPoolUsable(client);
    await Future.wait(stalled);
  });

  test('a response that stops halfway fails and frees its connection', () async {
    handler = (request) async {
      request.response
        ..contentLength = 100
        ..write('half');
      await request.response.flush();
    };
    final client = ServerHttpClient(maxConnectionsPerHost: 1, stallTimeout: const Duration(seconds: 1));

    await expectLater(client.get(uri('/half')), throwsA(isA<http.ClientException>()));
    await expectPoolUsable(client);
  });

  test('a response that nobody reads frees its connection', () async {
    handler = (request) async {
      request.response.write('x' * 1000000);
      await request.response.close();
    };
    final client = ServerHttpClient(maxConnectionsPerHost: 1, stallTimeout: const Duration(seconds: 1));

    await client.send(http.Request('GET', uri('/ignored')));

    await expectPoolUsable(client);
  });

  test('waiting for a free connection does not count as stalled', () async {
    handler = (request) async {
      await Future<void>.delayed(const Duration(seconds: 1));
      await request.response.close();
    };
    final client = ServerHttpClient(maxConnectionsPerHost: 1, stallTimeout: const Duration(seconds: 3));

    final responses = await Future.wait([for (var i = 0; i < 5; i++) client.get(uri('/$i'))]);

    expect(responses.map((r) => r.statusCode), everyElement(200));
  });

  test('a slow response is not cut off while data keeps arriving', () async {
    handler = (request) async {
      request.response.bufferOutput = false;
      for (var i = 0; i < 5; i++) {
        request.response.write('$i');
        await Future<void>.delayed(const Duration(seconds: 1));
      }
      await request.response.close();
    };
    final client = ServerHttpClient(stallTimeout: const Duration(seconds: 3));

    expect((await client.get(uri('/slow'))).body, '01234');
  });

  test('a paused reader does not count as stalled', () async {
    handler = (request) async {
      request.response.write('body');
      await request.response.close();
    };
    final client = ServerHttpClient(stallTimeout: const Duration(seconds: 1));

    final response = await client.send(http.Request('GET', uri('/paused')));
    final received = <int>[];
    final done = Completer<void>();
    final subscription = response.stream.listen(received.addAll, onError: done.completeError, onDone: done.complete)
      ..pause();
    await Future<void>.delayed(const Duration(seconds: 2));
    subscription.resume();
    await done.future;

    expect(utf8.decode(received), 'body');
  });

  test('uploads keep their headers and body', () async {
    handler = (request) async {
      final body = await utf8.decoder.bind(request).join();
      request.response.write('${request.headers.contentType?.mimeType} ${body.contains('content')}');
      await request.response.close();
    };
    final request = http.MultipartRequest('POST', uri('/upload'))
      ..files.add(http.MultipartFile.fromString('file', 'content'));

    final response = await http.Response.fromStream(await ServerHttpClient().send(request));

    expect(response.body, 'multipart/form-data true');
  });

  test('a caller abort trigger cancels the request and frees its connection', () async {
    handler = (_) async {};
    final client = ServerHttpClient(maxConnectionsPerHost: 1, stallTimeout: const Duration(seconds: 30));
    final abort = Completer<void>();
    final request = http.AbortableRequest('GET', uri('/abort'), abortTrigger: abort.future);

    final pending = client.send(request).timeout(const Duration(seconds: 3));
    await Future<void>.delayed(const Duration(milliseconds: 50));
    abort.complete();

    await expectLater(pending, throwsA(isA<http.RequestAbortedException>()));
    await expectPoolUsable(client);
  });
}
