import 'dart:convert';
import 'dart:io';

import 'package:finamp/models/finamp_models.dart';
import 'package:finamp/services/client_certificate_installer.dart';
import 'package:finamp/services/server_http_client.dart';
import 'package:flutter_test/flutter_test.dart';

/// A self-signed certificate for localhost and its key, made for this test. The server
/// and the client both use it.
const _pem = '''
-----BEGIN CERTIFICATE-----
MIIBlTCCATugAwIBAgIUL4fsAvcUeRAybYZbvNfWUp3CmGAwCgYIKoZIzj0EAwIw
FDESMBAGA1UEAwwJbG9jYWxob3N0MCAXDTI2MTIyNTEwMjI0NloYDzIxMjYxMjAx
MTAyMjQ2WjAUMRIwEAYDVQQDDAlsb2NhbGhvc3QwWTATBgcqhkjOPQIBBggqhkjO
PQMBBwNCAAQuS6h22UAgAakPzmbjMYRy1R2uRRy9iPIrC0lNYin5ahjzvpNof4Gl
dsdIw+TaHATJ1YD03NITnaVYjyX+aBYto2kwZzAdBgNVHQ4EFgQUfdUcXTx5OAtK
50dM+D6GRNPqlA4wHwYDVR0jBBgwFoAUfdUcXTx5OAtK50dM+D6GRNPqlA4wDwYD
VR0TAQH/BAUwAwEB/zAUBgNVHREEDTALgglsb2NhbGhvc3QwCgYIKoZIzj0EAwID
SAAwRQIgHKH+MV8EUyUeqspL8VtpjcAkeEkoS0JNhHJsWacjY2ECIQCpNA8Aq5NU
dUTD4Z6cpyo/ptaOFPxKY+OJc7cXS3+5fg==
-----END CERTIFICATE-----
-----BEGIN PRIVATE KEY-----
MIGHAgEAMBMGByqGSM49AgEGCCqGSM49AwEHBG0wawIBAQQgk3fzJo2mKVX0BpIC
c0n1wUfHrkUbyrawA9sXrygBRPOhRANCAAQuS6h22UAgAakPzmbjMYRy1R2uRRy9
iPIrC0lNYin5ahjzvpNof4GldsdIw+TaHATJ1YD03NITnaVYjyX+aBYt
-----END PRIVATE KEY-----
''';

void main() {
  test('requests use a client certificate right after it is installed', () async {
    final pem = utf8.encode(_pem);
    final server = await HttpServer.bindSecure(
      'localhost',
      0,
      SecurityContext()
        ..useCertificateChainBytes(pem)
        ..usePrivateKeyBytes(pem)
        ..setTrustedCertificatesBytes(pem),
      requestClientCertificate: true,
    );
    addTearDown(() => server.close(force: true));
    server.listen((request) async {
      if (request.certificate == null) request.response.statusCode = HttpStatus.forbidden;
      await request.response.close();
    });
    final url = Uri.parse('https://localhost:${server.port}/');
    final context = SecurityContext.defaultContext..setTrustedCertificatesBytes(pem);

    expect((await ServerHttpClient.instance.get(url)).statusCode, 403);

    ClientCertificateInstaller().installCertificateInSecurityContext(
      ClientCertificate(data: pem, password: ''),
      context,
    );

    expect((await ServerHttpClient.instance.get(url)).statusCode, 200);
  });
}
