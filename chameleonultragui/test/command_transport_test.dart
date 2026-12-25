import 'dart:async';
import 'dart:typed_data';

import 'package:chameleonultragui/bridge/chameleon.dart';
import 'package:chameleonultragui/connector/serial_emulator.dart';
import 'package:chameleonultragui/helpers/definitions.dart';
import 'package:chameleonultragui/main.dart';
import 'package:chameleonultragui/sharedprefsprovider.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:logger/logger.dart';

const _version = ChameleonCommand.getAppVersion;
const _chipId = ChameleonCommand.getDeviceChipID;

/// Records written frames; each test decides when and how replies arrive.
class _FakeSerial extends EmulatorSerial {
  _FakeSerial() : super(log: Logger(level: Level.off)) {
    connected = true;
  }

  final written = <Uint8List>[];
  Completer<void>? writeGate;
  void Function()? onWrite;

  @override
  Future<bool> write(Uint8List command, {bool firmware = false}) async {
    written.add(command);
    onWrite?.call();
    await writeGate?.future;
    return true;
  }

  Future<void> receive(List<int> bytes) async => messageCallback(bytes);
}

void main() {
  late _FakeSerial serial;
  late ChameleonCommunicator bridge;

  setUp(() {
    serial = _FakeSerial();
    bridge = ChameleonCommunicator(serial.log, port: serial);
  });

  Uint8List frame(ChameleonCommand command, List<int> data) =>
      bridge.makeDataFrameBytes(command, 0x68, Uint8List.fromList(data));

  Future<ChameleonMessage?> send(
    ChameleonCommand command, {
    Duration timeout = const Duration(milliseconds: 500),
  }) => bridge.sendCmd(command, timeout: timeout);

  test('reassembles a frame split at every position', () async {
    final reply = frame(_version, [0x11, 0xEF, 3]);
    for (var split = 1; split < reply.length; split++) {
      final pending = send(_version);
      await pumpEventQueue();
      await serial.receive(reply.sublist(0, split));
      await serial.receive(reply.sublist(split));
      final message = await pending;
      expect(message!.status, 0x68);
      expect(message.data, [0x11, 0xEF, 3]);
    }
  });

  test('delivers every frame in a chunk and keeps the partial tail', () async {
    final first = send(_version);
    final second = send(_chipId);
    final third = send(ChameleonCommand.getDeviceMode);
    await pumpEventQueue();
    final tail = frame(ChameleonCommand.getDeviceMode, [3]);
    await serial.receive([
      ...frame(_chipId, [2]),
      ...frame(_version, [1]),
      ...tail.sublist(0, 5),
    ]);
    expect((await first)!.data, [1]);
    expect((await second)!.data, [2]);
    await serial.receive(tail.sublist(5));
    expect((await third)!.data, [3]);
  });

  group('resynchronises after', () {
    final valid = ChameleonCommunicator(Logger(level: Level.off))
        .makeDataFrameBytes(_version, 0x68, Uint8List.fromList([7, 8]));
    Uint8List corrupt(int index) => Uint8List.fromList(valid)..[index] ^= 0x40;

    for (final (name, garbage) in [
      ('stray bytes', Uint8List.fromList([0, 0x11, 0x42])),
      ('a bad header', corrupt(3)),
      ('a bad payload', corrupt(9)),
      ('a lost payload byte', Uint8List.fromList([...valid]..removeAt(9))),
      (
        'an oversized length',
        Uint8List.fromList([0x11, 0xEF, 0, 1, 0, 0, 0xFF, 0xFF, 1]),
      ),
    ]) {
      test(name, () async {
        // Same chunk, then separate chunks.
        for (final chunks in [
          [
            [...garbage, ...valid],
          ],
          [garbage, valid],
        ]) {
          final pending = send(_version);
          await pumpEventQueue();
          for (final chunk in chunks) {
            // Connectors swallow parser errors, so they must not matter here.
            await serial.receive(chunk).catchError((_) {});
          }
          expect((await pending)!.data, [7, 8]);
        }
      });
    }
  });

  test('timed-out command stays blocked until its late reply', () async {
    await expectLater(
      send(_version, timeout: const Duration(milliseconds: 5)),
      throwsA(isA<TimeoutException>()),
    );
    await expectLater(send(_version), throwsStateError);

    // Other commands are unaffected, even when both replies share a chunk.
    final other = send(_chipId);
    await pumpEventQueue();
    await serial.receive([
      ...frame(_version, [1]),
      ...frame(_chipId, [2]),
    ]);
    expect((await other)!.data, [2]);

    final retry = send(_version);
    await pumpEventQueue();
    await serial.receive(frame(_version, [3]));
    expect((await retry)!.data, [3]);
  });

  test('timeout starts when the write finishes', () async {
    serial.writeGate = Completer();
    final pending = send(_version, timeout: const Duration(milliseconds: 100));
    await Future<void>.delayed(const Duration(milliseconds: 150));
    serial.writeGate!.complete();
    await pumpEventQueue();
    await serial.receive(frame(_version, [1]));
    expect((await pending)!.data, [1]);
  });

  test('accepts a reply that arrives before the write finishes', () async {
    serial.writeGate = Completer();
    final pending = send(_version);
    await pumpEventQueue();
    await serial.receive(frame(_version, [1]));
    serial.writeGate!.complete();
    expect((await pending)!.data, [1]);
  });

  test('queues the same command in order, sends others at once', () async {
    final replies = [for (var i = 0; i < 3; i++) send(_version)];
    final other = send(_chipId);
    await pumpEventQueue();
    expect(serial.written, hasLength(2));
    await serial.receive(frame(_chipId, [9]));
    expect((await other)!.data, [9]);

    for (var i = 0; i < 3; i++) {
      await serial.receive(frame(_version, [i]));
      expect((await replies[i])!.data, [i]);
      await Future<void>.delayed(const Duration(milliseconds: 10));
      expect(serial.written, hasLength(i < 2 ? i + 3 : 4));
    }
  });

  test('a queued command gives up after twice its timeout', () async {
    final first = send(_version);
    await expectLater(
      send(_version, timeout: const Duration(milliseconds: 10)),
      throwsA(isA<TimeoutException>()),
    );
    expect(serial.written, hasLength(1));
    // It never reached the device, so the command is not blocked.
    await serial.receive(frame(_version, [1]));
    expect((await first)!.data, [1]);
    final next = send(_version);
    await pumpEventQueue();
    await serial.receive(frame(_version, [2]));
    expect((await next)!.data, [2]);
  });

  test('skipReceive returns after the write and drops the reply', () async {
    expect(await bridge.sendCmd(_version, skipReceive: true), isNull);
    await serial.receive(frame(_version, [1]));
    final next = send(_version);
    await pumpEventQueue();
    await serial.receive(frame(_version, [2]));
    expect((await next)!.data, [2]);
  });

  test('disconnect fails pending commands at once', () async {
    final state = ChameleonGUIState(SharedPreferencesProvider())
      ..connector = serial
      ..communicator = bridge;
    serial.connectionStateCallback = state.onConnectorStateChanged;

    final waiting = expectLater(send(_version), throwsStateError);
    await pumpEventQueue();
    // Still inside write() when the device goes away.
    serial.writeGate = Completer();
    final writing = expectLater(send(_chipId), throwsStateError);
    await pumpEventQueue();

    await serial.performDisconnect();
    await waiting;
    serial.writeGate!.complete();
    await writing;
    expect(state.communicator, isNull);
  });

  test('log messages are only built when they are logged', () async {
    // Filtered events never reach the printer, which evaluates the closure.
    final messages = <Object?>[];
    void listener(LogEvent event) => messages.add(event.message);
    Logger.addLogListener(listener);
    addTearDown(() => Logger.removeLogListener(listener));

    final pending = send(_version);
    await pumpEventQueue();
    await serial.receive(frame(_version, [1]));
    await pending;
    expect(messages, hasLength(3));
    expect(messages, everyElement(isA<String Function()>()));
  });
}
