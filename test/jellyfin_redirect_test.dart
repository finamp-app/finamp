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

Future<chopper.Response<dynamic>> sendPost(http.Client mockClient) {
  final client = chopper.ChopperClient(
    client: mockClient,
    interceptors: [RedirectInterceptor()],
    authenticator: FullRedirector(),
  );

  return client.send<dynamic, dynamic>(
    chopper.Request(
      'POST',
      Uri.parse('http://gateway.test/initial'),
      Uri(),
      body: 'request-body',
      headers: {'authorization': 'MediaBrowser Token="test-token"'},
    ),
  );
}
