import 'package:chopper/chopper.dart' as chopper;
import 'package:finamp/services/jellyfin_api.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart' as http_testing;

void main() {
  group('Jellyfin API redirects', () {
    for (final statusCode in [307, 308]) {
      test('follows a $statusCode POST redirect without changing the request', () async {
        final isRelativeRedirect = statusCode == 307;
        final location = isRelativeRedirect ? '/redirected' : 'http://198.51.100.10:8096/redirected';
        final expectedTarget = isRelativeRedirect
            ? Uri.parse('http://gateway.test/redirected')
            : Uri.parse('http://198.51.100.10:8096/redirected');
        final requests = <http.Request>[];
        final mockClient = http_testing.MockClient((request) async {
          requests.add(request);
          if (requests.length == 1) {
            return http.Response('', statusCode, headers: {'location': location});
          }
          return http.Response('{}', 200, headers: {'content-type': 'application/json'});
        });

        final response = await sendPost(mockClient);

        expect(response.statusCode, 200);
        expect(requests, hasLength(2));
        expect(requests[1].method, 'POST');
        expect(requests[1].url, expectedTarget);
        expect(requests[1].body, 'request-body');
        expect(requests[1].headers['authorization'], 'MediaBrowser Token="test-token"');
      });
    }

    for (final statusCode in [301, 302]) {
      test('keeps the legacy method and body for a $statusCode POST redirect', () async {
        final requests = <http.Request>[];
        final mockClient = http_testing.MockClient((request) async {
          requests.add(request);
          if (requests.length == 1) {
            return http.Response('', statusCode, headers: {'location': '/redirected'});
          }
          return http.Response('{}', 200, headers: {'content-type': 'application/json'});
        });

        final response = await sendPost(mockClient);

        expect(response.statusCode, 200);
        expect(requests, hasLength(2));
        expect(requests[1].method, 'POST');
        expect(requests[1].url, Uri.parse('http://gateway.test/redirected'));
        expect(requests[1].body, 'request-body');
        expect(requests[1].headers['authorization'], 'MediaBrowser Token="test-token"');
      });
    }

    test('follows a 302 GET redirect without changing the method', () async {
      final requests = <http.Request>[];
      final mockClient = http_testing.MockClient((request) async {
        requests.add(request);
        if (requests.length == 1) {
          return http.Response('', 302, headers: {'location': '/redirected'});
        }
        return http.Response('{}', 200, headers: {'content-type': 'application/json'});
      });

      final response = await sendGet(mockClient);

      expect(response.statusCode, 200);
      expect(requests, hasLength(2));
      expect(requests[1].method, 'GET');
      expect(requests[1].url, Uri.parse('http://gateway.test/redirected'));
      expect(requests[1].body, isEmpty);
      expect(requests[1].headers['authorization'], 'MediaBrowser Token="test-token"');
    });

    test('converts a 303 POST redirect to GET and drops the body', () async {
      final requests = <http.Request>[];
      final mockClient = http_testing.MockClient((request) async {
        requests.add(request);
        if (requests.length == 1) {
          return http.Response('', 303, headers: {'location': '/redirected'});
        }
        return http.Response('{}', 200, headers: {'content-type': 'application/json'});
      });

      final response = await sendPost(mockClient, headers: {'content-type': 'text/plain'});

      expect(response.statusCode, 200);
      expect(requests, hasLength(2));
      expect(requests[1].method, 'GET');
      expect(requests[1].url, Uri.parse('http://gateway.test/redirected'));
      expect(requests[1].body, isEmpty);
      expect(requests[1].headers, isNot(contains('content-type')));
      expect(requests[1].headers['authorization'], 'MediaBrowser Token="test-token"');
    });

    test('uses only the query parameters encoded in the redirect location', () async {
      final requests = <http.Request>[];
      final mockClient = http_testing.MockClient((request) async {
        requests.add(request);
        if (requests.length == 1) {
          return http.Response('', 307, headers: {'location': '/redirected?new=1'});
        }
        return http.Response('{}', 200, headers: {'content-type': 'application/json'});
      });

      final response = await sendPost(mockClient, parameters: {'old': '1'});

      expect(response.statusCode, 200);
      expect(requests, hasLength(2));
      expect(requests[0].url, Uri.parse('http://gateway.test/initial?old=1'));
      expect(requests[1].url, Uri.parse('http://gateway.test/redirected?new=1'));
    });

    test('stops a redirect loop at the redirect limit', () async {
      var requestCount = 0;
      final mockClient = http_testing.MockClient((request) async {
        requestCount++;
        return http.Response('', 307, headers: {'location': '/loop'});
      });

      final response = await sendPost(mockClient);

      expect(response.statusCode, 307);
      expect(requestCount, 6);
    });

    test('leaves non-redirect responses unchanged', () async {
      var requestCount = 0;
      final mockClient = http_testing.MockClient((request) async {
        requestCount++;
        return http.Response('{}', 200, headers: {'content-type': 'application/json'});
      });

      final response = await sendPost(mockClient);

      expect(response.statusCode, 200);
      expect(requestCount, 1);
    });
  });
}

Future<chopper.Response<dynamic>> sendPost(
  http.Client mockClient, {
  Map<String, dynamic>? parameters,
  Map<String, String> headers = const {},
}) => sendRequest(mockClient, method: 'POST', body: 'request-body', parameters: parameters, headers: headers);

Future<chopper.Response<dynamic>> sendGet(http.Client mockClient) => sendRequest(mockClient, method: 'GET');

Future<chopper.Response<dynamic>> sendRequest(
  http.Client mockClient, {
  required String method,
  Object? body,
  Map<String, dynamic>? parameters,
  Map<String, String> headers = const {},
}) {
  final client = chopper.ChopperClient(client: mockClient, interceptors: [RedirectInterceptor()]);

  return client.send<dynamic, dynamic>(
    chopper.Request(
      method,
      Uri.parse('http://gateway.test/initial'),
      Uri(),
      body: body,
      parameters: parameters,
      headers: {'authorization': 'MediaBrowser Token="test-token"', ...headers},
    ),
  );
}
