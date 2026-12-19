import 'dart:io';

import 'package:finamp/services/flatpak_system_certificates.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:path/path.dart' as path;

void main() {
  group('trustFlatpakSystemCertificates', () {
    late Directory directory;
    late File flatpakInfo;
    late File extractedArguments;
    late File fakeTrust;

    final certificateDirectory = Directory(path.join(Directory.current.path, 'test', 'fixtures', 'certificates'));
    final rootCertificate = File(path.join(certificateDirectory.path, 'root-ca.pem'));
    final serverCertificate = File(path.join(certificateDirectory.path, 'server.pem'));
    final serverKey = File(path.join(certificateDirectory.path, 'server.key'));

    setUp(() async {
      directory = await Directory.systemTemp.createTemp('finamp-flatpak-certificates-test-');
      flatpakInfo = File(path.join(directory.path, 'flatpak-info'))..writeAsStringSync('[Application]\n');
      extractedArguments = File(path.join(directory.path, 'trust-args'));
      fakeTrust = File(path.join(directory.path, 'trust'))
        ..writeAsStringSync('''#!/bin/sh
printf '%s\\n' "\$@" > '${extractedArguments.path}'
cp '${rootCertificate.path}' "\$5"
''');
      Process.runSync('chmod', ['755', fakeTrust.path]);
    });

    tearDown(() async {
      await directory.delete(recursive: true);
    });

    test('exported host CA anchors allow TLS connections signed by a host-trusted CA', () async {
      final serverContext = SecurityContext()
        ..useCertificateChain(serverCertificate.path)
        ..usePrivateKey(serverKey.path);
      final server = await HttpServer.bindSecure(InternetAddress.loopbackIPv4, 0, serverContext);
      server.listen((request) {
        request.response.write('ok');
        request.response.close();
      }, onError: (_) {});

      Future<int?> fetchStatus(SecurityContext context) async {
        final client = HttpClient(context: context);
        try {
          final request = await client.getUrl(Uri.parse('https://localhost:${server.port}/'));
          final response = await request.close();
          await response.drain<void>();
          return response.statusCode;
        } catch (_) {
          return null;
        } finally {
          client.close();
        }
      }

      final clientContext = SecurityContext();
      try {
        // This reproduces the original failure: Dart does not use the host CA
        // forwarded by Flatpak's p11-kit socket until the exported anchors are
        // explicitly added to its security context.
        expect(await fetchStatus(clientContext), isNull);

        final trusted = await trustFlatpakSystemCertificates(
          securityContext: clientContext,
          flatpakInfoPath: flatpakInfo.path,
          trustExecutable: fakeTrust.path,
        );

        expect(trusted, isTrue);
        final trustArguments = extractedArguments.readAsLinesSync();
        expect(trustArguments, hasLength(5));
        expect(trustArguments.sublist(0, 4), [
          'extract',
          '--format=pem-bundle',
          '--filter=ca-anchors',
          '--purpose=server-auth',
        ]);
        expect(path.basename(trustArguments.last), 'ca-certificates.pem');
        expect(await fetchStatus(clientContext), HttpStatus.ok);
      } finally {
        await server.close(force: true);
      }
    }, skip: Platform.isLinux ? false : 'Linux-only Flatpak test');

    test('does nothing outside a Flatpak sandbox', () async {
      final missingFlatpakInfo = path.join(directory.path, 'missing-flatpak-info');
      final trusted = await trustFlatpakSystemCertificates(
        securityContext: SecurityContext(),
        flatpakInfoPath: missingFlatpakInfo,
        trustExecutable: fakeTrust.path,
      );

      expect(trusted, isFalse);
      expect(extractedArguments.existsSync(), isFalse);
    }, skip: Platform.isLinux ? false : 'Linux-only Flatpak test');
  });
}
