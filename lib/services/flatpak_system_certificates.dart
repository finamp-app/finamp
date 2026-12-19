import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:logging/logging.dart';
import 'package:meta/meta.dart';
import 'package:path/path.dart' as path;

final _logger = Logger('FlatpakSystemCertificates');

const _defaultFlatpakInfoPath = '/.flatpak-info';
const _defaultTrustExecutable = 'trust';
const _trustExtractionTimeout = Duration(seconds: 10);

/// Adds the host Linux trust store to [securityContext] when running inside a Flatpak.
///
/// Flatpak exposes host trust anchors through p11-kit, but Dart's TLS implementation
/// only reads PEM bundles from the sandbox's static `/etc/ssl` paths. The `trust`
/// executable provided by Freedesktop runtimes can export the forwarded host anchors
/// as a PEM bundle, which can then be added to Dart's security context.
Future<bool> trustFlatpakSystemCertificates({
  SecurityContext? securityContext,
  String flatpakInfoPath = _defaultFlatpakInfoPath,
  String trustExecutable = _defaultTrustExecutable,
}) async {
  if (!Platform.isLinux || !File(flatpakInfoPath).existsSync()) {
    return false;
  }

  try {
    final certificates = await extractFlatpakSystemCertificates(
      flatpakInfoPath: flatpakInfoPath,
      trustExecutable: trustExecutable,
    );
    if (certificates == null) {
      return false;
    }

    (securityContext ?? SecurityContext.defaultContext).setTrustedCertificatesBytes(certificates);
    _logger.info('Trusted Flatpak host system certificates');
    return true;
  } catch (error, stackTrace) {
    _logger.warning('Failed to trust Flatpak host system certificates', error, stackTrace);
    return false;
  }
}

@visibleForTesting
Future<Uint8List?> extractFlatpakSystemCertificates({
  String flatpakInfoPath = _defaultFlatpakInfoPath,
  String trustExecutable = _defaultTrustExecutable,
}) async {
  if (!File(flatpakInfoPath).existsSync()) {
    return null;
  }

  final outputDirectory = await Directory.systemTemp.createTemp('finamp-system-certificates-');
  try {
    final outputPath = path.join(outputDirectory.path, 'ca-certificates.pem');
    final result = await _runTrustExtract(trustExecutable, outputPath);
    if (result.exitCode != 0) {
      _logger.warning('trust extract failed with exit code ${result.exitCode}: ${result.stderr}');
      return null;
    }

    final certificates = await File(outputPath).readAsBytes();
    if (!_isPemCertificateBundle(certificates)) {
      _logger.warning('trust extract did not produce a PEM certificate bundle');
      return null;
    }
    return certificates;
  } on TimeoutException catch (error, stackTrace) {
    _logger.warning('Timed out extracting Flatpak host system certificates', error, stackTrace);
    return null;
  } catch (error, stackTrace) {
    _logger.warning('Failed to extract Flatpak host system certificates', error, stackTrace);
    return null;
  } finally {
    if (outputDirectory.existsSync()) {
      await outputDirectory.delete(recursive: true);
    }
  }
}

Future<({int exitCode, String stderr})> _runTrustExtract(String trustExecutable, String outputPath) async {
  final process = await Process.start(trustExecutable, [
    'extract',
    '--format=pem-bundle',
    '--filter=ca-anchors',
    '--purpose=server-auth',
    outputPath,
  ]);

  final stdoutDone = process.stdout.drain<void>();
  final stderrFuture = process.stderr.transform(utf8.decoder).join();
  int exitCode;
  try {
    exitCode = await process.exitCode.timeout(_trustExtractionTimeout);
  } on TimeoutException {
    process.kill();
    rethrow;
  }

  await stdoutDone;
  return (exitCode: exitCode, stderr: await stderrFuture);
}

bool _isPemCertificateBundle(Uint8List certificates) {
  return utf8.decode(certificates, allowMalformed: true).contains('-----BEGIN CERTIFICATE-----');
}
