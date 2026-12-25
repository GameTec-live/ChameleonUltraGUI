import 'dart:async';

import 'package:chameleonultragui/connector/serial_abstract.dart';
import 'package:chameleonultragui/connector/serial_ble.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter_reactive_ble/flutter_reactive_ble.dart' hide Logger;
import 'package:flutter_test/flutter_test.dart';
import 'package:logger/logger.dart';

const id = 'device';

class FakeBle implements FlutterReactiveBle {
  FakeBle({required this.mtu, this.priority});

  final Future<int> Function() mtu;
  final Future<void> Function()? priority;
  final connection = StreamController<ConnectionStateUpdate>();
  int? requestedMtu;
  final List<ConnectionPriority> priorities = [];

  void emit(DeviceConnectionState state) => connection.add(
    ConnectionStateUpdate(deviceId: id, connectionState: state, failure: null),
  );

  @override
  Stream<ConnectionStateUpdate> connectToAdvertisingDevice({
    required String id,
    required List<Uuid> withServices,
    required Duration prescanDuration,
    Map<Uuid, List<Uuid>>? servicesWithCharacteristicsToDiscover,
    Duration? connectionTimeout,
  }) => connection.stream;

  @override
  Future<int> requestMtu({required String deviceId, required int mtu}) {
    requestedMtu = mtu;
    return this.mtu();
  }

  @override
  Future<void> requestConnectionPriority({
    required String deviceId,
    required ConnectionPriority priority,
  }) async {
    priorities.add(priority);
    await this.priority?.call();
  }

  @override
  Stream<List<int>> subscribeToCharacteristic(
    QualifiedCharacteristic characteristic,
  ) => const Stream.empty();

  @override
  Future<void> writeCharacteristicWithResponse(
    QualifiedCharacteristic characteristic, {
    required List<int> value,
  }) async {}

  @override
  Object? noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

void main() {
  BLESerial serialFor(FakeBle ble, {bool dfu = false}) =>
      BLESerial(
          log: Logger(level: Level.off),
          ble: ble,
        )
        ..chameleonMap[id] = Chameleon(
          port: id,
          device: ChameleonDevice.ultra,
          type: ConnectionType.ble,
          dfu: dfu,
        );

  tearDown(() => debugDefaultTargetPlatformOverride = null);

  test('write length never exceeds the MTU or the bootloader buffer', () {
    expect(bleWriteLengthFromMtu(247, includesHeader: true), 244);
    expect(bleWriteLengthFromMtu(185, includesHeader: true), 182);
    expect(bleWriteLengthFromMtu(182, includesHeader: false), 182);
    expect(bleWriteLengthFromMtu(23, includesHeader: true), 20);
    expect(bleWriteLengthFromMtu(517, includesHeader: true), 244);
    expect(bleWriteLengthFromMtu(512, includesHeader: false), 244);
    // The plugin's value for a failed request
    expect(bleWriteLengthFromMtu(0, includesHeader: true), 20);
  });

  test('uses the negotiated MTU until the disconnect', () async {
    debugDefaultTargetPlatformOverride = TargetPlatform.android;
    final ble = FakeBle(mtu: () async => 247);
    final serial = serialFor(ble);
    ble.emit(DeviceConnectionState.connected);

    expect(await serial.connectSpecificInternal(id), isTrue);
    expect(ble.requestedMtu, 247);
    expect(serial.bleWriteLength, 244);
    // The application firmware rejects the interval of high priority
    expect(ble.priorities, isEmpty);

    await serial.performDisconnect();
    expect(serial.bleWriteLength, defaultBleWriteLength);
  });

  test('requests high priority only for DFU on Android', () async {
    for (final (platform, expected) in [
      (TargetPlatform.android, [ConnectionPriority.highPerformance]),
      (TargetPlatform.iOS, <ConnectionPriority>[]),
    ]) {
      debugDefaultTargetPlatformOverride = platform;
      final ble = FakeBle(mtu: () async => 247);
      ble.emit(DeviceConnectionState.connected);

      expect(await serialFor(ble, dfu: true).connectSpecificInternal(id), true);
      expect(ble.priorities, expected);
    }
  });

  test('connects with small packets when both requests fail', () async {
    debugDefaultTargetPlatformOverride = TargetPlatform.android;
    for (final dfu in [false, true]) {
      final ble = FakeBle(
        mtu: () async => throw Exception('no MTU'),
        priority: () async => throw Exception('no priority'),
      );
      final serial = serialFor(ble, dfu: dfu);
      ble.emit(DeviceConnectionState.connected);

      expect(await serial.connectSpecificInternal(id), isTrue);
      expect(serial.connected, isTrue);
      expect(serial.bleWriteLength, defaultBleWriteLength);
    }
  });

  test('a disconnect during the MTU request fails the connection', () async {
    final mtu = Completer<int>();
    final ble = FakeBle(mtu: () => mtu.future);
    final serial = serialFor(ble, dfu: true);
    final result = serial.connectSpecificInternal(id);
    ble.emit(DeviceConnectionState.connected);
    ble.emit(DeviceConnectionState.disconnected);

    expect(await result, isFalse);
    mtu.complete(247);
    await pumpEventQueue();
    expect(serial.connected, isFalse);
    expect(serial.bleWriteLength, defaultBleWriteLength);
  });

  test('repeated connection errors fail the connection once', () async {
    final ble = FakeBle(mtu: () async => 247);
    ble.connection
      ..addError(Exception('first'))
      ..addError(Exception('second'));

    expect(await serialFor(ble).connectSpecificInternal(id), isFalse);
    await pumpEventQueue();
  });
}
