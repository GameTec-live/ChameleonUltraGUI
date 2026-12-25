import 'dart:async';
import 'dart:math';
import 'dart:typed_data';

import 'package:chameleonultragui/bridge/dfu.dart';
import 'package:chameleonultragui/connector/serial_abstract.dart';
import 'package:chameleonultragui/helpers/general.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:logger/logger.dart';

const objectSize = 4096;

/// Bootloader behind a BLE link: objects, running CRC and rollback on create.
class FakeBootloader extends AbstractSerial {
  FakeBootloader({
    required this.bleWriteLength,
    this.dropPacket,
    this.failWrite,
    this.silentOn,
  }) : super(log: Logger(level: Level.off));

  @override
  final int bleWriteLength;

  /// Index of a data packet that gets lost, or whose write throws.
  final int? dropPacket;
  final int? failWrite;

  /// Command that gets no reply the first time, see [lateReply].
  DFUCommand? silentOn;
  void Function()? lateReply;
  final List<int> commands = [];

  final List<int> executed = [];
  List<int> object = [];
  final List<int> packetSizes = [];

  /// Data packet sizes, with a -1 for every checksum request.
  final List<int> trace = [];

  @override
  bool isManualConnectionSupported() => false;

  @override
  Future<bool> connectSpecificDevice(dynamic devicePort) async => true;

  @override
  Future<List<Chameleon>> availableChameleons(bool onlyDFU) async => [];

  @override
  Future<bool> write(Uint8List command, {bool firmware = false}) async {
    if (firmware) {
      final index = packetSizes.length;
      packetSizes.add(command.length);
      trace.add(command.length);
      if (index == failWrite) throw Exception('write failed');
      if (index != dropPacket) object.addAll(command);
      return true;
    }

    commands.add(command[0]);
    final payload = BytesBuilder();
    void addUint32(int value) => payload.add(
      Uint8List(4)..buffer.asByteData().setUint32(0, value, Endian.little),
    );
    final received = [...executed, ...object];

    if (command[0] == DFUCommand.createObject.value) {
      object = [];
    } else if (command[0] == DFUCommand.execute.value) {
      executed.addAll(object);
      object = [];
    } else {
      if (command[0] == DFUCommand.readObject.value) {
        addUint32(objectSize);
      } else {
        trace.add(-1);
      }
      addUint32(received.length);
      addUint32(calculateCRC32(received, 0));
    }
    void reply() => messageCallback([
      DFUCommand.response.value,
      command[0],
      DFUResponseCode.success.value,
      ...payload.toBytes(),
    ]);
    if (command[0] == silentOn?.value) {
      silentOn = null;
      lateReply = reply;
    } else {
      reply();
    }
    return true;
  }
}

void main() {
  final random = Random(1);
  final image = Uint8List.fromList(
    List.generate(objectSize + 1000, (_) => random.nextInt(256)),
  );

  Future<void> flash(FakeBootloader bootloader) => DFUCommunicator(
    bootloader.log,
    port: bootloader,
    viaBLE: true,
  ).flashFirmware(0x02, image, (_) {});

  tearDown(() => debugDefaultTargetPlatformOverride = null);

  test('packets are whole words and fit the write length', () {
    expect(bleDfuPacketSize(20), 20);
    expect(bleDfuPacketSize(182), 180); // common on iOS
    expect(bleDfuPacketSize(244), 244);
  });

  test(
    'sends an object in as many packets as the bootloader has buffers',
    () async {
      final bootloader = FakeBootloader(bleWriteLength: 244);
      await flash(bootloader);

      expect(bootloader.executed, image);
      expect(bootloader.trace, [
        ...List.filled(16, 244), 192, -1, // 4096 bytes, 17 packets
        ...List.filled(4, 244), 24, -1, // 1000 bytes
      ]);
    },
  );

  test('keeps 20 byte packets on a link with the default MTU', () async {
    final bootloader = FakeBootloader(bleWriteLength: defaultBleWriteLength);
    await flash(bootloader);

    expect(bootloader.executed, image);
    expect(bootloader.packetSizes.reduce(max), 20);
  });

  for (final (name, bootloader) in [
    ('a lost packet', FakeBootloader(bleWriteLength: 244, dropPacket: 3)),
    ('a failed write', FakeBootloader(bleWriteLength: 244, failWrite: 3)),
  ]) {
    test(
      'resends the object and stays with 20 byte packets after $name',
      () async {
        await flash(bootloader);

        expect(bootloader.executed, image);
        final firstSmall = bootloader.packetSizes.indexOf(20);
        expect(firstSmall, lessThanOrEqualTo(17));
        expect(bootloader.packetSizes.skip(firstSmall).reduce(max), 20);
      },
    );
  }

  // The checksum is requested inside the resend loop, the others outside of it
  for (final command in [
    DFUCommand.createObject,
    DFUCommand.calcChecSum,
    DFUCommand.execute,
  ]) {
    testWidgets(
      'gives up without a resend when ${command.name} gets no reply',
      (tester) async {
        final bootloader = FakeBootloader(
          bleWriteLength: 244,
          silentOn: command,
        );
        Object? error;
        unawaited(flash(bootloader).catchError((Object e) => error = e));

        await tester.pump(dfuReplyTimeout - const Duration(seconds: 1));
        expect(error, isNull);
        await tester.pump(const Duration(seconds: 3));
        expect(error, isA<TimeoutException>());

        bootloader.lateReply!();
        await tester.pump(const Duration(minutes: 1));
        expect(bootloader.commands.last, command.value);
      },
    );
  }

  testWidgets('a missing MTU reply is an error, not the default MTU', (
    tester,
  ) async {
    final bootloader = FakeBootloader(
      bleWriteLength: 244,
      silentOn: DFUCommand.getSerialMTU,
    );
    final result = expectLater(
      DFUCommunicator(bootloader.log, port: bootloader, viaBLE: true).getMTU(),
      throwsA(isA<TimeoutException>()),
    );
    await tester.pump(dfuReplyTimeout);
    await result;
  });

  for (final platform in [TargetPlatform.iOS, TargetPlatform.macOS]) {
    test(
      'waits for the bootloader every few packets on ${platform.name}',
      () async {
        debugDefaultTargetPlatformOverride = platform;
        final bootloader = FakeBootloader(bleWriteLength: 182);
        await flash(bootloader);

        expect(bootloader.executed, image);
        var burst = 0;
        for (final entry in bootloader.trace) {
          burst = entry == -1 ? 0 : burst + 1;
          expect(burst, lessThanOrEqualTo(appleBleWindow));
          expect(entry, lessThanOrEqualTo(180));
        }
      },
    );
  }
}
