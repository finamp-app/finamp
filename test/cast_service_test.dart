import 'dart:async';

import 'package:finamp/services/cast/cast_backend.dart';
import 'package:finamp/services/cast/cast_service.dart';
import 'package:flutter_test/flutter_test.dart';

class FakeCastBackend implements CastBackend {
  final _devices = StreamController<List<CastDevice>>.broadcast();
  final _connection = StreamController<CastConnectionState>.broadcast();
  final _connectedDevice = StreamController<CastDevice?>.broadcast();
  final _session = StreamController<CastSessionState?>.broadcast();

  final connected = <CastDevice>[];
  final inserted = <List<CastTrack>>[];
  var disconnectCalls = 0;
  var stopCalls = 0;

  @override
  Future<void> initialize() async {}
  @override
  Stream<List<CastDevice>> get deviceStream => _devices.stream;
  @override
  Stream<CastConnectionState> get connectionStateStream => _connection.stream;
  @override
  Stream<CastDevice?> get connectedDeviceStream => _connectedDevice.stream;
  @override
  Stream<CastSessionState?> get sessionStateStream => _session.stream;
  @override
  Future<void> startDiscovery({bool activeScan = false}) async {}
  @override
  Future<void> stopDiscovery() async {}
  @override
  Future<void> connect(CastDevice device) async {
    connected.add(device);
    _connection.add(CastConnectionState.connected);
    _connectedDevice.add(device);
  }
  @override
  Future<void> disconnect() async {
    disconnectCalls++;
    _connection.add(CastConnectionState.disconnected);
    _connectedDevice.add(null);
  }
  @override
  Future<void> loadQueue(
    List<CastTrack> tracks, {
    required int startIndex,
    Duration startPosition = Duration.zero,
    bool autoPlayFirst = false,
  }) async {}
  @override
  Future<void> insertQueueItems(List<CastTrack> tracks) async {
    inserted.add(tracks);
  }
  @override
  Future<void> play() async {}
  @override
  Future<void> pause() async {}
  @override
  Future<void> stop() async => stopCalls++;
  @override
  Future<void> seek(Duration position) async {}
  @override
  Future<void> skipToNext() async {}
  @override
  Future<void> skipToPrevious() async {}
  final List<double> volumeCalls = [];

  @override
  Future<void> setDeviceVolume(double volume) async => volumeCalls.add(volume);

  @override
  Stream<double?> get deviceVolumeStream => const Stream<double?>.empty();

  @override
  Future<double?> readDeviceVolume() async => null;

  void emitConnection(CastConnectionState state) => _connection.add(state);
}

/// Broadcast controllers deliver asynchronously; let microtasks run.
Future<void> settle() => Future<void>.delayed(Duration.zero);

void main() {
  const speaker = CastDevice(id: "d1", name: "Test Speaker");

  test("connection state mirrors into notifiers", () async {
    final backend = FakeCastBackend();
    final service = CastService(backend: backend, supported: true);
    await service.ensureReady();
    expect(service.connectionState.value, CastConnectionState.disconnected);
    expect(service.isCasting, isFalse);

    await service.connect(speaker);
    await settle();
    expect(backend.connected, [speaker]);
    expect(service.connectionState.value, CastConnectionState.connected);
    expect(service.connectedDevice.value, speaker);
    expect(service.isCasting, isTrue);
  });

  test("receiver-side disconnect releases cast mode", () async {
    final backend = FakeCastBackend();
    final service = CastService(backend: backend, supported: true);
    await service.ensureReady();
    await service.connect(speaker);
    await settle();
    // startCasting flips this after the local-player handoff, which needs
    // GetIt-registered player/queue — flip it directly here.
    service.castModeActive.value = true;

    backend.emitConnection(CastConnectionState.disconnected);
    await settle();
    expect(service.castModeActive.value, isFalse);
    expect(service.isCasting, isFalse);
  });

  test("stopCasting ends the session and clears cast mode", () async {
    final backend = FakeCastBackend();
    final service = CastService(backend: backend, supported: true);
    await service.ensureReady();
    await service.connect(speaker);
    await settle();
    service.castModeActive.value = true;

    await service.stopCasting();
    expect(service.castModeActive.value, isFalse);
    expect(backend.disconnectCalls, 1);
    expect(service.isCasting, isFalse);
  });

  test("transport commands are no-ops while not casting", () async {
    final backend = FakeCastBackend();
    final service = CastService(backend: backend, supported: true);
    await service.ensureReady();
    await service.stop(); // not connected -> no-op
    expect(backend.stopCalls, 0);
  });
}
